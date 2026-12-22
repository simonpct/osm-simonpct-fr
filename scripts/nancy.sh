#!/bin/bash
# Rendu complet de Nancy (commune 54395), zooms 15 à 20, à partir de données OSM du jour.
# Tourne dans l'image proxmox/Dockerfile (PostGIS, QGIS, osm2pgsql, pmtiles, rclone) avec :
#   /repo = ce dépôt, /work = dossier de travail persistant (extrait Geofabrik, tuiles, PMTiles).
# Variables : COMMUNE ZMIN ZMAX JOBS DATA ; envoi dans R2 si R2_ACCOUNT_ID, R2_ACCESS_KEY_ID,
# R2_SECRET_ACCESS_KEY sont définies (bucket R2_BUCKET, objet R2_OBJECT).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-/work}
COMMUNE=${COMMUNE:-54395} ZMIN=${ZMIN:-15} ZMAX=${ZMAX:-20} JOBS=${JOBS:-1}
DATA=${DATA:-https://download.geofabrik.de/europe/france/lorraine-latest.osm.pbf}
R2_BUCKET=${R2_BUCKET:-osm-simonpct-fr-tuiles} R2_OBJECT=${R2_OBJECT:-nancy.pmtiles}
log() { echo "$(date +'%F %T')  [nancy] $*"; }
mkdir -p "$WORK"

# 1. PostgreSQL local au conteneur, port 5433 (utilisé par run.sh et par le rendu QGIS)
if ! pg_isready -q -h localhost -p 5433; then
  conf=$(dirname "$(ls /etc/postgresql/*/main/postgresql.conf)")
  sed -i 's/^port = .*/port = 5433/' "$conf/postgresql.conf"
  printf 'local all all trust\nhost all all 127.0.0.1/32 trust\nhost all all ::1/128 trust\n' > "$conf/pg_hba.conf"
  pg_ctlcluster "$(basename "$(dirname "$conf")")" main start
  until pg_isready -q -h localhost -p 5433; do sleep 1; done
fi
echo "localhost:5433:*:postgres:x" > "$HOME/.pgpass"; chmod 600 "$HOME/.pgpass"

# 2. Emprise et liste de tuiles de la commune
python3 "$ROOT/scripts/tuiles_commune.py" "$COMMUNE" "$ZMIN" "$ZMAX" "$WORK/tuiles.txt" | tee "$WORK/commune.txt"
BBOX=$(sed -n 's/^BBOX=//p' "$WORK/commune.txt")
NB=$(wc -l < "$WORK/tuiles.txt")

# 3. Données du jour : on retélécharge l'extrait Geofabrik (régénéré chaque nuit)
log "téléchargement de $DATA"
curl -fSL --retry 3 -o "$WORK/source.osm.pbf.part" "$DATA"
mv "$WORK/source.osm.pbf.part" "$WORK/source.osm.pbf"
log "données du $(osmium fileinfo -g header.option.timestamp "$WORK/source.osm.pbf" 2>/dev/null || echo '?')"

# 4. Import et préparation SQL (base recréée à chaque fois), puis rendu dans un dossier neuf
log "import et préparation"
bash "$ROOT/pipeline/run.sh" --setup-db --data "$WORK/source.osm.pbf" --bbox "$BBOX" --refresh --skip-render
rm -rf "$WORK/tiles"
log "rendu : $NB tuiles, zooms $ZMIN-$ZMAX, $JOBS processus"
export QT_QPA_PLATFORM=offscreen
bash "$ROOT/pipeline/render/render_tiles.sh" --bbox "$BBOX" --zmin "$ZMIN" --zmax "$ZMAX" \
  --tile-list "$WORK/tuiles.txt" --jobs "$JOBS" --out "$WORK/tiles"

# 5. Contrôle : on n'envoie rien si le rendu est incomplet
OK=$(find "$WORK/tiles" -name '*.webp' | wc -l)
log "$OK tuiles rendues sur $NB attendues"
[ "$OK" -ge $((NB * 95 / 100)) ] || { log "ERREUR : rendu incomplet, rien n'est envoyé"; exit 1; }

# 6. PMTiles
python3 "$ROOT/scripts/tuiles_vers_pmtiles.py" "$WORK/tiles" "$WORK/nancy.pmtiles" --nom "Nancy" --bounds "$BBOX"

# 7. Envoi dans R2
if [ -n "${R2_ACCESS_KEY_ID:-}" ]; then
  export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
         RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
         RCLONE_CONFIG_R2_ENDPOINT="https://${R2_ACCOUNT_ID:?R2_ACCOUNT_ID manquant}.r2.cloudflarestorage.com"
  log "envoi vers r2:$R2_BUCKET/$R2_OBJECT"
  rclone copyto "$WORK/nancy.pmtiles" "r2:$R2_BUCKET/$R2_OBJECT" --s3-no-check-bucket --s3-upload-concurrency 4
else
  log "pas de clés R2 : fichier laissé dans $WORK/nancy.pmtiles"
fi
log "terminé"
