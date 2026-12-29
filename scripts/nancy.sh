#!/bin/bash
# Rendu de la métropole du Grand Nancy (ou de Nancy seule), zooms 11 à 20, à partir de données OSM du jour.
# La carte est découpée au contour de la zone, avec un bord net identique à tous les zooms.
# Tourne dans l'image docker/Dockerfile (PostGIS, QGIS, osm2pgsql, pmtiles, rclone) avec :
#   /repo = ce dépôt, /work = dossier de travail persistant (extrait Geofabrik, tuiles, PMTiles).
#
# Usage : nancy.sh [phase...]      sans argument : toutes les phases, dans l'ordre
#   donnees   contour de la zone, liste des tuiles, découpe + données OSM du jour (Overpass, repli Geofabrik)
#   etat      récupère dans R2 l'état du rendu précédent (PMTiles + copie des tables de rendu) :
#             rendu INCRÉMENTAL ; sans état, ou si le style/le code a changé, ou si COMPLET=1 : rendu complet
#   sql       import dans PostGIS et préparation SQL (base recréée ; l'état est dans un schéma à part)
#   diff      copie des tables préparées, comparaison avec l'état précédent, liste des tuiles touchées
#   figer     prépare le nouvel état (etat.sql.gz, etat.json), envoyé plus tard par « envoi »
#   tuiles    rendu QGIS (tout, ou seulement les tuiles touchées) puis « assembler »
#   pmtiles   conversion en nancy.pmtiles
#   envoi     envoi dans R2 (PMTiles puis nouvel état) si R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY sont définies
# Rendu réparti sur plusieurs machines (workflow) :
#   exporter  nombre de parts (RUNNERS au plus) dans nb_parts, et copie de la base dans base.dump
#   importer  recrée la base depuis base.dump
#   rendre    rendu de la part PART=i/N (sans PART : tout) dans rendu/
#   assembler réunit rendu/ (fusion avec le rendu précédent en incrémental) dans tiles/ + contrôle du nombre
# Pour enchaîner les phases dans des appels séparés (étapes d'un workflow), la base PostgreSQL
# doit survivre entre les appels : monter /var/lib/postgresql sur un volume.
# Variables : ZONE=metropole (défaut) | nancy, ou COMMUNE=code ; ZMIN ZMAX JOBS PART RUNNERS COMPLET
# R2_BUCKET R2_OBJECT, et pour les données :
#   SOURCE=overpass (défaut, avec replis) | perso (seulement overpass.osm.simonpct.fr, échec sinon) | geofabrik ;
#   OVERPASS_URLS (instances essayées dans l'ordre, séparées par des espaces) ; DATA (extrait Geofabrik, dernier recours).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-/work}
ZONE=${ZONE:-metropole}
case "$ZONE" in metropole) code_zone=245400676;; nancy) code_zone=54395;; *) echo "zone inconnue : $ZONE" >&2; exit 2;; esac
COMMUNE=${COMMUNE:-$code_zone} ZMIN=${ZMIN:-11} ZMAX=${ZMAX:-20} JOBS=${JOBS:-1}
PART=${PART:-1/1} RUNNERS=${RUNNERS:-8}
SOURCE=${SOURCE:-overpass}
OVERPASS_URLS=${OVERPASS_URLS:-https://overpass.osm.simonpct.fr/api/interpreter https://overpass-api.de/api/interpreter}
DATA=${DATA:-https://download.geofabrik.de/europe/france/lorraine-latest.osm.pbf}
R2_BUCKET=${R2_BUCKET:-osm-simonpct-fr-tuiles} R2_OBJECT=${R2_OBJECT:-nancy.pmtiles}
COMPLET=${COMPLET:-}
ETAT_SQL=etat/nancy-etat.sql.gz ETAT_META=etat/nancy-etat.json   # dans le bucket R2
AREA=nancy
PHASES=("$@"); [ ${#PHASES[@]} -gt 0 ] || PHASES=(donnees etat sql diff figer tuiles pmtiles envoi)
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
  local essai ok=0 delai=120
  [ ${#COMMUNE} -ne 9 ] || delai=300   # à 600, notre Overpass refuse la requête (504)
  for essai in 1 2 3 4 5 6; do
    # texte différent à chaque essai (sinon « duplicate_query » tant que l'essai précédent tourne) et délai court (120 s pour une commune, 300 s pour une métropole)
    q="[out:xml][timeout:$delai];/* essai $essai, $(date +%s) */(node($box);way($box);)->.a;rel(bw.a)[type=multipolygon]->.r;(.a;.r;>>;)->.full;rel(bn.a)[type=route][route~'^(bus|trolleybus)\$']->.t1;rel(bw.a)[type=route][route~'^(bus|trolleybus)\$']->.t2;(.full;.t1;.t2;);out meta;"
    if curl -fS --max-time "$((delai + 180))" -A "osm-simonpct-fr-render (+https://github.com/simonpct/osm-simonpct-fr)" \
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
  python3 "$ROOT/scripts/tuiles_commune.py" "$COMMUNE" "$ZMIN" "$ZMAX" "$WORK/tuiles.txt" "$WORK/decoupe.sql" | tee "$WORK/commune.txt"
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
  git -C "$ROOT" rev-parse HEAD:pipeline HEAD:scripts/personnaliser.py HEAD:scripts/style HEAD:scripts/sql HEAD:scripts/tuiles_commune.py HEAD:scripts/stationnement.py 2>/dev/null | paste -sd- - || echo inconnue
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
  local decoupe=""; [ ! -f "$WORK/decoupe.sql" ] || decoupe="$WORK/decoupe.sql"
  CLIP_SQL="$decoupe" PARKING_ATTENTE="$temoin" bash "$ROOT/pipeline/run.sh" --setup-db --data "$WORK/source.osm.pbf" --bbox "$BBOX" --refresh --skip-render \
    || { cat "$journal"; exit 1; }
  wait "$pid"
  cat "$journal"
  log "voitures sur les places de stationnement cartographiées"
  ( cd "$ROOT/pipeline/data" && psql -q -At -U postgres -h localhost -p 5433 -d strassenraumkarte \
      -v ON_ERROR_STOP=1 -f "$ROOT/scripts/sql/voitures_parkings.sql" )
  log "bancs et voies arc-en-ciel (colour=rainbow)"
  local bancs
  bancs=$(osmium tags-filter -R "$WORK/source.osm.pbf" n/colour=rainbow -f opl | sed -n 's/^n\([0-9]*\) .*/\1/p' | paste -sd, -)
  ( cd "$ROOT/pipeline/data" && psql -q -At -U postgres -h localhost -p 5433 -d strassenraumkarte \
      -v ON_ERROR_STOP=1 -v bancs="{$bancs}" -f "$ROOT/scripts/sql/arc_en_ciel.sql" )
  log "zébras et « BUS » centrés sur la chaussée cartographiée ; arceaux vélo"
  local retouche
  for retouche in recentrer arceaux; do
    ( cd "$ROOT/pipeline/data" && psql -q -At -U postgres -h localhost -p 5433 -d strassenraumkarte \
        -v ON_ERROR_STOP=1 -f "$ROOT/scripts/sql/$retouche.sql" )
  done
  log "triangles sur les rampes des plateaux (traffic_calming=table)"
  local tables
  tables=$(osmium tags-filter -R "$WORK/source.osm.pbf" w/traffic_calming=table -f opl | sed -n 's/^w\([0-9]*\) .*/\1/p' | paste -sd, -)
  ( cd "$ROOT/pipeline/data" && psql -q -At -U postgres -h localhost -p 5433 -d strassenraumkarte \
      -v ON_ERROR_STOP=1 -v tables="{$tables}" -f "$ROOT/scripts/sql/dents_plateaux.sql" )
  log "bordures des îlots et chaussée sous les zones interdites peintes"
  osmium tags-filter "$WORK/source.osm.pbf" a/area:highway=traffic_island -o "$WORK/ilots.osm.pbf" --overwrite
  osmium export "$WORK/ilots.osm.pbf" --geometry-types=polygon -a type,id -f geojsonseq -x print_record_separator=false \
    -o "$WORK/ilots.geojsonseq" --overwrite
  psql -q -At -U postgres -h localhost -p 5433 -d strassenraumkarte \
    -v ON_ERROR_STOP=1 -v fichier="$WORK/ilots.geojsonseq" -f "$ROOT/scripts/sql/ilots.sql"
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
phase_figer() {   # nouvel état : préparé ici, envoyé seulement une fois les tuiles en ligne
  demarrer_postgres; emprise
  render_diff promote --area "$AREA"
  pg_dump -U postgres -h localhost -p 5433 -d strassenraumkarte -n srk_update -T srk_update.diff_rows --no-owner | gzip -6 > "$WORK/etat.sql.gz"
  python3 - "$WORK/etat.json" "$(cat "$WORK/osm_timestamp" 2>/dev/null)" "$(empreinte_pipeline)" "$(reglages)" "$NB" <<'PY'
import json, sys, datetime
json.dump({"osm_timestamp": sys.argv[2], "pipeline": sys.argv[3], "reglages": sys.argv[4], "tuiles": int(sys.argv[5]),
           "date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")}, open(sys.argv[1], "w"))
PY
}
a_rendre() {   # fichier listant les tuiles à rendre
  if [ "$(cat "$WORK/mode" 2>/dev/null || echo complet)" = complet ]; then echo "$WORK/tuiles.txt"; else echo "$WORK/tuiles_changees.txt"; fi
}
phase_exporter() {
  demarrer_postgres
  local n parts
  n=$(wc -l < "$(a_rendre)")
  parts=$(((n + 11999) / 12000))   # environ 12 000 tuiles par machine au moins
  [ "$parts" -le "$RUNNERS" ] || parts=$RUNNERS
  [ "$parts" -ge 1 ] || parts=1
  echo "$parts" > "$WORK/nb_parts"
  pg_dump -U postgres -h localhost -p 5433 -d strassenraumkarte -N srk_update -Fc -Z 3 -f "$WORK/base.dump"
  log "$n tuiles à rendre sur $parts machine(s) ; base exportée ($(du -h "$WORK/base.dump" | cut -f1))"
}
phase_importer() {
  PG_PREPARATION=1 demarrer_postgres   # base jetable : pas de synchronisation disque
  createdb -U postgres -h localhost -p 5433 strassenraumkarte
  pg_restore -U postgres -h localhost -p 5433 -d strassenraumkarte -j 4 --exit-on-error "$WORK/base.dump"
  log "base restaurée"
}
phase_rendre() {
  demarrer_postgres; emprise
  export QT_QPA_PLATFORM=offscreen
  rm -rf "$WORK/rendu"; mkdir -p "$WORK/rendu"
  local liste="$WORK/part.txt" entieres=()
  python3 "$ROOT/scripts/tuiles_outils.py" repartir "$(a_rendre)" "${PART%/*}" "${PART#*/}" "$liste"
  [ "$(cat "$WORK/mode" 2>/dev/null || echo complet)" = complet ] || entieres=(--whole-metatiles)
  if [ ! -s "$liste" ]; then log "aucune tuile à refaire"; return 0; fi
  local projet="$ROOT/pipeline/style/nancy.qgz"   # projet d'amont + personnalisations de Nancy (généré)
  python3 "$ROOT/scripts/personnaliser.py" "$ROOT/pipeline/style/strassenraumkarte.qgz" "$projet"
  log "rendu de $(wc -l < "$liste") tuiles (part $PART), zooms $ZMIN-$ZMAX, $JOBS processus"
  bash "$ROOT/pipeline/render/render_tiles.sh" --project "$projet" --bbox "$BBOX" --zmin "$ZMIN" --zmax "$ZMAX" \
    --tile-list "$liste" "${entieres[@]}" --jobs "$JOBS" --out "$WORK/rendu"
}
phase_assembler() {
  emprise
  local mode; mode=$(cat "$WORK/mode" 2>/dev/null || echo complet)
  rm -rf "$WORK/tiles" "$WORK/base_tiles"; mkdir -p "$WORK/tiles" "$WORK/rendu"
  if [ "$mode" = complet ]; then
    rsync -a "$WORK/rendu/" "$WORK/tiles/"
    echo "$NB" > "$WORK/n_changees"
  else
    python3 "$ROOT/scripts/tuiles_outils.py" vers-dossier "$WORK/base.pmtiles" "$WORK/base_tiles"
    rsync -a "$WORK/base_tiles/" "$WORK/tiles/"
    python3 "$ROOT/scripts/tuiles_outils.py" garder-changees "$WORK/rendu" "$WORK/base_tiles"
    python3 "$ROOT/scripts/tuiles_outils.py" restreindre "$WORK/rendu" "$WORK/tuiles.txt"   # les métatuiles débordent de la zone
    rsync -a "$WORK/rendu/" "$WORK/tiles/"
    find "$WORK/rendu" -name '*.webp' | wc -l > "$WORK/n_changees"
    python3 "$ROOT/scripts/tuiles_outils.py" restreindre "$WORK/tiles" "$WORK/tuiles.txt"   # retire aussi d'éventuelles tuiles en trop héritées de l'état précédent
    log "$(cat "$WORK/n_changees") tuiles réellement différentes de l'état précédent"
  fi
  local ok; ok=$(find "$WORK/tiles" -name '*.webp' | wc -l)
  log "$ok tuiles au total sur $NB attendues"
  [ "$ok" -ge $((NB * 99 / 100)) ] || { log "ERREUR : jeu de tuiles incomplet"; exit 1; }
}
phase_tuiles() { phase_rendre; phase_assembler; }
phase_pmtiles() {
  emprise
  python3 "$ROOT/scripts/tuiles_vers_pmtiles.py" "$WORK/tiles" "$WORK/nancy.pmtiles" --nom "Nancy" --bounds "$BBOX"
}
phase_envoi() {
  r2_pret || { log "pas de clés R2 : fichier laissé dans $WORK/nancy.pmtiles, état non enregistré"; return 0; }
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
  rclone copyto "$WORK/etat.sql.gz" "r2:$R2_BUCKET/$ETAT_SQL" --s3-no-check-bucket
  rclone copyto "$WORK/etat.json" "r2:$R2_BUCKET/$ETAT_META" --s3-no-check-bucket
  log "état enregistré ($(du -h "$WORK/etat.sql.gz" | cut -f1))"
}

for p in "${PHASES[@]}"; do
  case "$p" in donnees|etat|sql|diff|figer|exporter|importer|rendre|assembler|tuiles|pmtiles|envoi) ;; *) echo "phase inconnue : $p" >&2; exit 2;; esac
  log "=== phase $p ==="; "phase_$p"
done
log "terminé"
