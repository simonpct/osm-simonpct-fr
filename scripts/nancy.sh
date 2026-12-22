#!/bin/bash
# Rendu complet de Nancy (commune 54395), zooms 15 à 20, à partir de données OSM du jour.
# Tourne dans l'image docker/Dockerfile (PostGIS, QGIS, osm2pgsql, pmtiles, rclone) avec :
#   /repo = ce dépôt, /work = dossier de travail persistant (extrait Geofabrik, tuiles, PMTiles).
#
# Usage : nancy.sh [phase...]      sans argument : toutes les phases, dans l'ordre
#   donnees   liste des tuiles de la commune + extrait Geofabrik du jour
#   sql       import dans PostGIS et préparation SQL (base recréée)
#   tuiles    rendu QGIS des tuiles + contrôle du nombre de tuiles
#   pmtiles   conversion en nancy.pmtiles
#   envoi     envoi dans R2 (si R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY sont définies)
# Pour enchaîner les phases dans des appels séparés (étapes d'un workflow), la base PostgreSQL
# doit survivre entre les appels : monter /var/lib/postgresql sur un volume.
# Variables : COMMUNE ZMIN ZMAX JOBS R2_BUCKET R2_OBJECT, et pour les données :
#   SOURCE=overpass (défaut, avec replis) | perso (seulement overpass.osm.simonpct.fr, échec sinon) | geofabrik ; OVERPASS_URLS (instances essayées dans l'ordre, séparées par des espaces) ;
#   DATA (extrait Geofabrik, dernier recours). Ordre par défaut : overpass.osm.simonpct.fr, overpass-api.de, Geofabrik.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-/work}
COMMUNE=${COMMUNE:-54395} ZMIN=${ZMIN:-15} ZMAX=${ZMAX:-20} JOBS=${JOBS:-1}
SOURCE=${SOURCE:-overpass}
OVERPASS_URLS=${OVERPASS_URLS:-https://overpass.osm.simonpct.fr/api/interpreter https://overpass-api.de/api/interpreter}
DATA=${DATA:-https://download.geofabrik.de/europe/france/lorraine-latest.osm.pbf}
R2_BUCKET=${R2_BUCKET:-osm-simonpct-fr-tuiles} R2_OBJECT=${R2_OBJECT:-nancy.pmtiles}
PHASES=("$@"); [ ${#PHASES[@]} -gt 0 ] || PHASES=(donnees sql tuiles pmtiles envoi)
log() { echo "$(date +'%F %T')  [nancy] $*"; }
mkdir -p "$WORK"

demarrer_postgres() {   # PostgreSQL local au conteneur, port 5433 (run.sh et le rendu QGIS)
  if ! pg_isready -q -h localhost -p 5433; then
    local conf; conf=$(dirname "$(ls /etc/postgresql/*/main/postgresql.conf)")
    sed -i 's/^port = .*/port = 5433/' "$conf/postgresql.conf"
    printf 'local all all trust\nhost all all 127.0.0.1/32 trust\nhost all all ::1/128 trust\n' > "$conf/pg_hba.conf"
    pg_ctlcluster "$(basename "$(dirname "$conf")")" main start
    until pg_isready -q -h localhost -p 5433; do sleep 1; done
  fi
  echo "localhost:5433:*:postgres:x" > "$HOME/.pgpass"; chmod 600 "$HOME/.pgpass"
}
emprise() { BBOX=$(sed -n 's/^BBOX=//p' "$WORK/commune.txt"); NB=$(wc -l < "$WORK/tuiles.txt"); }

telecharger_overpass() {   # $1 = instance ; nœuds, chemins et multipolygones de la commune (+ marge), triés pour osm2pgsql
  local url=$1 w s e n m=0.004
  IFS=, read -r w s e n < <(sed -n 's/^BBOX=//p' "$WORK/commune.txt")
  local box; box=$(python3 -c "print(','.join('%.6f' % v for v in ($s-$m, $w-$m, $n+$m, $e+$m)))")
  # seules les relations multipolygon sont lues par osm_import.lua : pas de frontières ni d'itinéraires
  local q="[out:xml][timeout:900];(node($box);way($box);)->.a;rel(bw.a)[type=multipolygon]->.r;(.a;.r;>>;);out meta;"
  log "requête Overpass sur $url ($box)"
  rm -f "$WORK/source.osm"
  # Un Overpass « froid » peut dépasser le délai de son proxy (504 après 15 s) alors qu'il continue
  # de travailler : on réessaie plusieurs fois, en laissant le temps au serveur de chauffer.
  local essai ok=0
  for essai in 1 2 3 4 5; do
    if curl -fS --max-time 1200 -A "osm-simonpct-fr-render (+https://github.com/simonpct/osm-simonpct-fr)" \
         "$url" --data-urlencode "data=$q" -o "$WORK/source.osm"; then ok=1; break; fi
    log "essai $essai/5 échoué sur $url"
    [ "$essai" -lt 5 ] && sleep 45
  done
  [ "$ok" = 1 ] || return 1
  grep -q '<node ' "$WORK/source.osm" || { log "réponse Overpass sans données ($(head -c 120 "$WORK/source.osm" | tr '\n' ' '))"; return 1; }
  [ "$(stat -c %s "$WORK/source.osm")" -gt 100000 ] || { log "réponse Overpass trop petite"; return 1; }
  osmium sort "$WORK/source.osm" -o "$WORK/source.osm.pbf" --overwrite || return 1
  log "données Overpass du $(grep -m1 -oE 'timestamp_osm_base="[^"]+"' "$WORK/source.osm" || echo '?')"
}
telecharger_geofabrik() {
  log "téléchargement de $DATA"   # Geofabrik régénère l'extrait chaque nuit
  curl -fSL --retry 3 -o "$WORK/source.osm.pbf.part" "$DATA"
  mv "$WORK/source.osm.pbf.part" "$WORK/source.osm.pbf"
  log "données Geofabrik du $(osmium fileinfo -g header.option.timestamp "$WORK/source.osm.pbf" 2>/dev/null || echo '?')"
}
phase_donnees() {
  python3 "$ROOT/scripts/tuiles_commune.py" "$COMMUNE" "$ZMIN" "$ZMAX" "$WORK/tuiles.txt" | tee "$WORK/commune.txt"
  rm -f "$WORK/source.osm.pbf" "$WORK/source.osm"
  if [ "$SOURCE" = perso ]; then
    telecharger_overpass "${OVERPASS_URLS%% *}" || { log "ERREUR : l'Overpass perso n'a pas fourni les données (SOURCE=perso : pas de repli)"; exit 1; }
    return 0
  fi
  if [ "$SOURCE" = overpass ]; then
    local u
    for u in $OVERPASS_URLS; do
      if telecharger_overpass "$u"; then return 0; fi
      log "AVERTISSEMENT : $u n'a pas fourni les données, instance suivante"
    done
    log "AVERTISSEMENT : aucune instance Overpass disponible, repli sur l'extrait Geofabrik (données du jour précédent)"
  fi
  telecharger_geofabrik
}
phase_sql() {
  demarrer_postgres; emprise
  log "import et préparation SQL"
  bash "$ROOT/pipeline/run.sh" --setup-db --data "$WORK/source.osm.pbf" --bbox "$BBOX" --refresh --skip-render
}
phase_tuiles() {
  demarrer_postgres; emprise
  rm -rf "$WORK/tiles"
  log "rendu : $NB tuiles, zooms $ZMIN-$ZMAX, $JOBS processus"
  export QT_QPA_PLATFORM=offscreen
  bash "$ROOT/pipeline/render/render_tiles.sh" --bbox "$BBOX" --zmin "$ZMIN" --zmax "$ZMAX" \
    --tile-list "$WORK/tuiles.txt" --jobs "$JOBS" --out "$WORK/tiles"
  local ok; ok=$(find "$WORK/tiles" -name '*.webp' | wc -l)
  log "$ok tuiles rendues sur $NB attendues"
  [ "$ok" -ge $((NB * 95 / 100)) ] || { log "ERREUR : rendu incomplet"; exit 1; }
}
phase_pmtiles() {
  emprise
  python3 "$ROOT/scripts/tuiles_vers_pmtiles.py" "$WORK/tiles" "$WORK/nancy.pmtiles" --nom "Nancy" --bounds "$BBOX"
}
phase_envoi() {
  if [ -z "${R2_ACCESS_KEY_ID:-}" ]; then log "pas de clés R2 : fichier laissé dans $WORK/nancy.pmtiles"; return; fi
  export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
         RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
         RCLONE_CONFIG_R2_ENDPOINT="https://${R2_ACCOUNT_ID:?R2_ACCOUNT_ID manquant}.r2.cloudflarestorage.com"
  log "envoi vers r2:$R2_BUCKET/$R2_OBJECT"
  rclone copyto "$WORK/nancy.pmtiles" "r2:$R2_BUCKET/$R2_OBJECT" --s3-no-check-bucket --s3-upload-concurrency 4
}

for p in "${PHASES[@]}"; do
  case "$p" in donnees|sql|tuiles|pmtiles|envoi) ;; *) echo "phase inconnue : $p" >&2; exit 2;; esac
  log "=== phase $p ==="; "phase_$p"
done
log "terminé"
