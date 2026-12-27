#!/bin/bash
# Rendu complet de Nancy (commune 54395), zooms 15 à 20, à partir de données OSM du jour.
# Tourne dans l'image docker/Dockerfile (PostGIS, QGIS, osm2pgsql, pmtiles, rclone) avec :
#   /repo = ce dépôt, /work = dossier de travail persistant (extrait Geofabrik, tuiles, PMTiles).
#
# Usage : nancy.sh [phase...]      sans argument : toutes les phases, dans l'ordre
#   donnees   liste des tuiles de la commune + données OSM du jour (Overpass, repli Geofabrik)
#   etat      récupère dans R2 l'état du rendu précédent (PMTiles + copie des tables de rendu) :
#             rendu INCRÉMENTAL ; sans état, ou si le style/le code a changé, ou si COMPLET=1 : rendu complet
#   sql       import dans PostGIS et préparation SQL (base recréée ; l'état est dans un schéma à part)
#   diff      copie des tables préparées, comparaison avec l'état précédent, liste des tuiles touchées
#   tuiles    rendu QGIS (tout, ou seulement les tuiles touchées) + contrôle du nombre de tuiles
#   pmtiles   conversion en nancy.pmtiles
#   envoi     envoi dans R2 (PMTiles puis nouvel état) si R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY sont définies
# Pour enchaîner les phases dans des appels séparés (étapes d'un workflow), la base PostgreSQL
# doit survivre entre les appels : monter /var/lib/postgresql sur un volume.
# Variables : COMMUNE ZMIN ZMAX JOBS COMPLET R2_BUCKET R2_OBJECT, et pour les données :
#   SOURCE=overpass (défaut, avec replis) | perso (seulement overpass.osm.simonpct.fr, échec sinon) | geofabrik ;
#   OVERPASS_URLS (instances essayées dans l'ordre, séparées par des espaces) ; DATA (extrait Geofabrik, dernier recours).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-/work}
COMMUNE=${COMMUNE:-54395} ZMIN=${ZMIN:-15} ZMAX=${ZMAX:-20} JOBS=${JOBS:-1}
SOURCE=${SOURCE:-overpass}
OVERPASS_URLS=${OVERPASS_URLS:-https://overpass.osm.simonpct.fr/api/interpreter https://overpass-api.de/api/interpreter}
DATA=${DATA:-https://download.geofabrik.de/europe/france/lorraine-latest.osm.pbf}
R2_BUCKET=${R2_BUCKET:-osm-simonpct-fr-tuiles} R2_OBJECT=${R2_OBJECT:-nancy.pmtiles}
COMPLET=${COMPLET:-}
ETAT_SQL=etat/nancy-etat.sql.gz ETAT_META=etat/nancy-etat.json   # dans le bucket R2
AREA=nancy
PHASES=("$@"); [ ${#PHASES[@]} -gt 0 ] || PHASES=(donnees etat sql diff tuiles pmtiles envoi)
log() { echo "$(date +'%F %T')  [nancy] $*"; }
mkdir -p "$WORK"

demarrer_postgres() {   # PostgreSQL local au conteneur, port 5433 (run.sh et le rendu QGIS)
  if ! pg_isready -q -h localhost -p 5433; then
    local conf; conf=$(dirname "$(ls /etc/postgresql/*/main/postgresql.conf)")
    sed -i 's/^port = .*/port = 5433/' "$conf/postgresql.conf"
    printf 'local all all trust\nhost all all 127.0.0.1/32 trust\nhost all all ::1/128 trust\n' > "$conf/pg_hba.conf"
    # phase sql seulement (le rendu garde les réglages par défaut) : base jetable, reconstruite
    # à chaque rendu, donc pas de synchronisation disque, et plus de cache
    [ -z "${PG_PREPARATION:-}" ] ||
      printf 'fsync = off\nsynchronous_commit = off\nshared_buffers = 1GB\nmax_wal_size = 4GB\n' >> "$conf/postgresql.conf"
    pg_ctlcluster "$(basename "$(dirname "$conf")")" main start
    until pg_isready -q -h localhost -p 5433; do sleep 1; done
  fi
  echo "localhost:5433:*:postgres:x" > "$HOME/.pgpass"; chmod 600 "$HOME/.pgpass"
}
emprise() { BBOX=$(sed -n 's/^BBOX=//p' "$WORK/commune.txt"); NB=$(wc -l < "$WORK/tuiles.txt"); }

telecharger_overpass() {   # $1 = instance ; nœuds, chemins, multipolygones et lignes de bus de la commune (+ marge), triés pour osm2pgsql
  local url=$1 w s e n m=0.004
  IFS=, read -r w s e n < <(sed -n 's/^BBOX=//p' "$WORK/commune.txt")
  local box; box=$(python3 -c "print(','.join('%.6f' % v for v in ($s-$m, $w-$m, $n+$m, $e+$m)))")
  # seules les relations multipolygon sont lues par osm_import.lua : pas de frontières ni d'itinéraires
  local q
  log "requête Overpass sur $url ($box)"
  rm -f "$WORK/source.osm"
  # Un proxy peut couper la réponse (504) alors que l'Overpass continue la requête ; il refuse alors la même
  # requête (« duplicate_query ») tant que la première n'est pas finie. On réessaie donc plusieurs fois,
  # en attendant, et une réponse sans données (page d'erreur en 200) compte comme un échec.
  local essai ok=0
  for essai in 1 2 3 4 5 6; do
    # texte différent à chaque essai (sinon « duplicate_query » tant que l'essai précédent tourne) et délai court (120 s)
    q="[out:xml][timeout:120];/* essai $essai, $(date +%s) */(node($box);way($box);)->.a;rel(bw.a)[type=multipolygon]->.r;(.a;.r;>>;)->.full;rel(bn.a)[type=route][route~'^(bus|trolleybus)\$']->.t1;rel(bw.a)[type=route][route~'^(bus|trolleybus)\$']->.t2;(.full;.t1;.t2;);out meta;"
    if curl -fS --max-time 300 -A "osm-simonpct-fr-render (+https://github.com/simonpct/osm-simonpct-fr)" \
         "$url" --data-urlencode "data=$q" -o "$WORK/source.osm" && grep -q '<node ' "$WORK/source.osm"; then ok=1; break; fi
    log "essai $essai/6 sans données sur $url : $(grep -o 'Error</strong>[^<]*' "$WORK/source.osm" 2>/dev/null | head -1 | cut -c1-150)"
    [ "$essai" -lt 6 ] && sleep 40
  done
  [ "$ok" = 1 ] || return 1
  [ "$(stat -c %s "$WORK/source.osm")" -gt 100000 ] || { log "réponse Overpass trop petite"; return 1; }
  osmium sort "$WORK/source.osm" -o "$WORK/source.osm.pbf" --overwrite || return 1
  grep -m1 -oE 'osm_base="[^"]+"' "$WORK/source.osm" | cut -d'"' -f2 > "$WORK/osm_timestamp" || true
  log "données Overpass du $(cat "$WORK/osm_timestamp" 2>/dev/null)"
}
telecharger_geofabrik() {
  log "téléchargement de $DATA"   # Geofabrik régénère l'extrait chaque nuit
  curl -fSL --retry 3 -o "$WORK/source.osm.pbf.part" "$DATA"
  mv "$WORK/source.osm.pbf.part" "$WORK/source.osm.pbf"
  osmium fileinfo -g header.option.timestamp "$WORK/source.osm.pbf" > "$WORK/osm_timestamp" 2>/dev/null || true
  log "données Geofabrik du $(cat "$WORK/osm_timestamp" 2>/dev/null)"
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
r2_pret() {   # configure rclone pour R2 ; échoue sans clés
  [ -n "${R2_ACCESS_KEY_ID:-}" ] || return 1
  export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
         RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
         RCLONE_CONFIG_R2_ENDPOINT="https://${R2_ACCOUNT_ID:?R2_ACCOUNT_ID manquant}.r2.cloudflarestorage.com"
}
empreinte_pipeline() {   # empreinte de pipeline/ (SQL, Lua, style, rendu) et des ajouts de Nancy : si elle change, tout est rendu à nouveau
  git config --global --add safe.directory "$ROOT" 2>/dev/null || true
  git -C "$ROOT" rev-parse HEAD:pipeline HEAD:scripts/personnaliser.py HEAD:scripts/style HEAD:scripts/sql HEAD:scripts/stationnement.py 2>/dev/null | paste -sd- - || echo inconnue
}
reglages() { echo "$COMMUNE/$ZMIN-$ZMAX"; }
render_diff() { python3 "$ROOT/pipeline/update/render_diff.py" "$@"; }

phase_etat() {
  demarrer_postgres
  bash "$ROOT/pipeline/run.sh" --setup-db   # crée la base et PostGIS si besoin
  echo complet > "$WORK/mode"; rm -rf "$WORK/base_tiles"
  [ -z "$COMPLET" ] || { log "rendu complet demandé"; return 0; }
  r2_pret || { log "pas de clés R2 : pas d'état précédent, rendu complet"; return 0; }
  rm -f "$WORK/etat.json" "$WORK/etat.sql.gz" "$WORK/base.pmtiles"
  rclone copyto "r2:$R2_BUCKET/$ETAT_META" "$WORK/etat.json" --s3-no-check-bucket 2>/dev/null || true
  [ -s "$WORK/etat.json" ] || { log "pas d'état précédent dans R2 : rendu complet (il servira de référence)"; return 0; }   # rclone renvoie 0 si le fichier manque
  local pipe_avant reglages_avant
  pipe_avant=$(python3 -c "import json;print(json.load(open('$WORK/etat.json')).get('pipeline',''))")
  reglages_avant=$(python3 -c "import json;print(json.load(open('$WORK/etat.json')).get('reglages',''))")
  [ "$pipe_avant" = "$(empreinte_pipeline)" ] || { log "le pipeline/style a changé depuis le dernier rendu : rendu complet"; return 0; }
  [ "$reglages_avant" = "$(reglages)" ] || { log "commune ou zooms changés : rendu complet"; return 0; }
  rclone copyto "r2:$R2_BUCKET/$ETAT_SQL" "$WORK/etat.sql.gz" --s3-no-check-bucket || true
  rclone copyto "r2:$R2_BUCKET/$R2_OBJECT" "$WORK/base.pmtiles" --s3-no-check-bucket || true
  [ -s "$WORK/etat.sql.gz" ] && [ -s "$WORK/base.pmtiles" ] || { log "état ou PMTiles précédent introuvable : rendu complet"; return 0; }
  gunzip -c "$WORK/etat.sql.gz" | psql -q -U postgres -h localhost -p 5433 -d strassenraumkarte -v ON_ERROR_STOP=1 >/dev/null
  python3 "$ROOT/scripts/tuiles_outils.py" vers-dossier "$WORK/base.pmtiles" "$WORK/base_tiles"
  echo incremental > "$WORK/mode"
  log "état précédent chargé (données du $(python3 -c "import json;print(json.load(open('$WORK/etat.json')).get('osm_timestamp',''))")) : rendu incrémental"
}
phase_sql() {
  PG_PREPARATION=1 demarrer_postgres; emprise
  # stationnement et SQL en même temps (un cœur chacun) : le SQL n'a besoin des lignes qu'à l'import
  # du stationnement, où data_preparation.sh attend le témoin PARKING_ATTENTE (code de retour)
  local temoin="$WORK/stationnement.fini" journal="$WORK/stationnement.log" pid
  rm -f "$temoin"
  log "stationnement sur rue (tags OSM, pour les voitures garées), en parallèle"
  ( rc=0; python3 "$ROOT/scripts/stationnement.py" "$WORK/source.osm.pbf" --bbox "$BBOX" --travail "$WORK/stationnement" \
      > "$journal" 2>&1 || rc=$?; echo "$rc" > "$temoin" ) &
  pid=$!
  log "import et préparation SQL"
  PARKING_ATTENTE="$temoin" bash "$ROOT/pipeline/run.sh" --setup-db --data "$WORK/source.osm.pbf" --bbox "$BBOX" --refresh --skip-render \
    || { cat "$journal"; exit 1; }
  wait "$pid"
  cat "$journal"
  log "voitures sur les places de stationnement cartographiées"
  ( cd "$ROOT/pipeline/data" && psql -q -At -U postgres -h localhost -p 5433 -d strassenraumkarte \
      -v ON_ERROR_STOP=1 -f "$ROOT/scripts/sql/voitures_parkings.sql" )
  python3 "$ROOT/scripts/calques.py" "$WORK/nancy-calques.pmtiles"   # POI, arrêts, entrées : affichés par la page
}
phase_diff() {
  demarrer_postgres; emprise
  local ts; ts=$(cat "$WORK/osm_timestamp" 2>/dev/null || true)
  render_diff snapshot --area "$AREA" --slot new ${ts:+--osm-timestamp "$ts"}
  : > "$WORK/tuiles_changees.txt"
  [ "$(cat "$WORK/mode" 2>/dev/null)" = incremental ] || { log "rendu complet : pas de comparaison"; return 0; }
  render_diff diff --area "$AREA" --out "$WORK/changes.geojson"
  python3 "$ROOT/pipeline/update/tile_list.py" --changes "$WORK/changes.geojson" --bbox "$BBOX" --zmin "$ZMIN" --zmax "$ZMAX" \
    --buffer-m 15 --buffer-px 32 --out "$WORK/tuiles_touchees.txt" --summary "$WORK/summary.json"
  grep -Fxf "$WORK/tuiles.txt" "$WORK/tuiles_touchees.txt" > "$WORK/tuiles_changees.txt" || true   # seulement les tuiles de la commune
  log "tuiles touchées par les changements : $(wc -l < "$WORK/tuiles_changees.txt") sur $NB"
}
phase_tuiles() {
  demarrer_postgres; emprise
  local mode; mode=$(cat "$WORK/mode" 2>/dev/null || echo complet)
  export QT_QPA_PLATFORM=offscreen
  rm -rf "$WORK/tiles" "$WORK/staging"
  local projet="$ROOT/pipeline/style/nancy.qgz"   # projet d'amont + personnalisations de Nancy (généré)
  python3 "$ROOT/scripts/personnaliser.py" "$ROOT/pipeline/style/strassenraumkarte.qgz" "$projet"
  if [ "$mode" = complet ]; then
    log "rendu complet : $NB tuiles, zooms $ZMIN-$ZMAX, $JOBS processus"
    bash "$ROOT/pipeline/render/render_tiles.sh" --project "$projet" --bbox "$BBOX" --zmin "$ZMIN" --zmax "$ZMAX" \
      --tile-list "$WORK/tuiles.txt" --jobs "$JOBS" --out "$WORK/tiles"
    echo "$NB" > "$WORK/n_changees"
  else
    local n; n=$(wc -l < "$WORK/tuiles_changees.txt")
    mkdir -p "$WORK/tiles"; rsync -a "$WORK/base_tiles/" "$WORK/tiles/"
    echo 0 > "$WORK/n_changees"
    if [ "$n" -gt 0 ]; then
      log "rendu incrémental : $n tuiles touchées (métatuiles entières), $JOBS processus"
      bash "$ROOT/pipeline/render/render_tiles.sh" --project "$projet" --bbox "$BBOX" --zmin "$ZMIN" --zmax "$ZMAX" \
        --tile-list "$WORK/tuiles_changees.txt" --whole-metatiles --jobs "$JOBS" --out "$WORK/staging"
      python3 "$ROOT/scripts/tuiles_outils.py" garder-changees "$WORK/staging" "$WORK/base_tiles"
      python3 "$ROOT/scripts/tuiles_outils.py" restreindre "$WORK/staging" "$WORK/tuiles.txt"   # les métatuiles débordent de la commune
      rsync -a "$WORK/staging/" "$WORK/tiles/"
      find "$WORK/staging" -name '*.webp' | wc -l > "$WORK/n_changees"
    else
      log "aucune tuile à refaire"
    fi
    python3 "$ROOT/scripts/tuiles_outils.py" restreindre "$WORK/tiles" "$WORK/tuiles.txt"   # retire aussi d'éventuelles tuiles en trop héritées de l'état précédent
    log "$(cat "$WORK/n_changees") tuiles réellement différentes de l'état précédent"
  fi
  local ok; ok=$(find "$WORK/tiles" -name '*.webp' | wc -l)
  log "$ok tuiles au total sur $NB attendues"
  [ "$ok" -ge $((NB * 95 / 100)) ] || { log "ERREUR : jeu de tuiles incomplet"; exit 1; }
}
phase_pmtiles() {
  emprise
  python3 "$ROOT/scripts/tuiles_vers_pmtiles.py" "$WORK/tiles" "$WORK/nancy.pmtiles" --nom "Nancy" --bounds "$BBOX"
}
phase_envoi() {
  r2_pret || { log "pas de clés R2 : fichier laissé dans $WORK/nancy.pmtiles, état non enregistré"; return 0; }
  demarrer_postgres; emprise
  local mode n; mode=$(cat "$WORK/mode" 2>/dev/null || echo complet); n=$(cat "$WORK/n_changees" 2>/dev/null || echo 0)
  # les calques changent indépendamment des tuiles : envoyés à chaque fois
  rclone copyto "$WORK/nancy-calques.pmtiles" "r2:$R2_BUCKET/nancy-calques.pmtiles" --s3-no-check-bucket
  if [ "$mode" = complet ] || [ "$n" -gt 0 ]; then
    log "envoi vers r2:$R2_BUCKET/$R2_OBJECT"
    rclone copyto "$WORK/nancy.pmtiles" "r2:$R2_BUCKET/$R2_OBJECT" --s3-no-check-bucket --s3-upload-concurrency 4
  else
    log "aucune tuile changée : nancy.pmtiles reste tel quel dans R2"
  fi
  # date affichée par la page : celle des données OSM, même si aucune tuile n'a changé
  local maj; maj=$(cat "$WORK/osm_timestamp" 2>/dev/null || true)
  printf '{"osm":"%s"}\n' "${maj:-$(date -u +%FT%TZ)}" > "$WORK/nancy-maj.json"
  rclone copyto "$WORK/nancy-maj.json" "r2:$R2_BUCKET/nancy-maj.json" --s3-no-check-bucket
  # nouvel état : seulement une fois les tuiles en ligne (le fichier de réglages en dernier)
  render_diff promote --area "$AREA"
  pg_dump -U postgres -h localhost -p 5433 -d strassenraumkarte -n srk_update -T srk_update.diff_rows --no-owner | gzip -6 > "$WORK/etat.sql.gz"
  python3 - "$WORK/etat.json" "$(cat "$WORK/osm_timestamp" 2>/dev/null)" "$(empreinte_pipeline)" "$(reglages)" "$NB" <<'PY'
import json, sys, datetime
json.dump({"osm_timestamp": sys.argv[2], "pipeline": sys.argv[3], "reglages": sys.argv[4], "tuiles": int(sys.argv[5]),
           "date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")}, open(sys.argv[1], "w"))
PY
  rclone copyto "$WORK/etat.sql.gz" "r2:$R2_BUCKET/$ETAT_SQL" --s3-no-check-bucket
  rclone copyto "$WORK/etat.json" "r2:$R2_BUCKET/$ETAT_META" --s3-no-check-bucket
  log "état enregistré ($(du -h "$WORK/etat.sql.gz" | cut -f1))"
}

for p in "${PHASES[@]}"; do
  case "$p" in donnees|etat|sql|diff|tuiles|pmtiles|envoi) ;; *) echo "phase inconnue : $p" >&2; exit 2;; esac
  log "=== phase $p ==="; "phase_$p"
done
log "terminé"
