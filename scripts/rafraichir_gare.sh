#!/bin/bash
# Reconstruit la base « gare » (édition du style dans QGIS) avec les données de l'Overpass local.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK="$ROOT/metropole"
OVERPASS_URL=${OVERPASS_URL:-http://localhost:12345/api/interpreter}
BBOX=6.172814,48.687717,6.178973,48.690082
export PATH="$WORK/bin:/opt/homebrew/opt/libpq/bin:/opt/homebrew/bin:$PATH" DB_NAME=strassenraumkarte_gare

# marge autour de la zone : (sud,ouest,nord,est) ; >; et <; complètent les géométries et relations
curl -fsS -m 300 "$OVERPASS_URL" -o "$WORK/gare-overpass.osm" --data-urlencode \
  'data=[out:xml][timeout:240];(node(48.6857,6.1708,48.6921,6.1810);<;>;);out meta;'
osmium sort "$WORK/gare-overpass.osm" -o "$WORK/gare-overpass.osm.pbf" --overwrite
echo "données Overpass : $(grep -m1 -oE 'osm_base="[^"]+"' "$WORK/gare-overpass.osm")"
bash "$ROOT/pipeline/run.sh" --setup-db --data "$WORK/gare-overpass.osm.pbf" --bbox "$BBOX" --refresh --skip-render
