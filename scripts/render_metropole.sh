#!/bin/bash
# Premier rendu complet de la métropole du Grand Nancy sur macOS (QGIS.app + PostGIS local sur 5433).
# Relancer la même commande avec RESUME=1 pour reprendre un rendu interrompu.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
QGIS="/Applications/QGIS 4.4.0.app/Contents"
WORK="$ROOT/metropole"
BBOX=6.0739,48.6046,6.2934,48.7417
ZMIN=${ZMIN:-15} ZMAX=${ZMAX:-20}

mkdir -p "$WORK/bin"
cat > "$WORK/bin/python3" <<PY
#!/bin/sh
export PYTHONHOME="$QGIS/Frameworks"
export PYTHONPATH="$QGIS/Resources/python3.12/site-packages"
export PROJ_DATA="$QGIS/Resources/qgis/proj" GDAL_DATA="$QGIS/Resources/qgis/gdal"
export QGIS_PREFIX_PATH="/Applications/QGIS 4.4.0.app"
exec "$QGIS/MacOS/python3.12" "\$@"
PY
chmod +x "$WORK/bin/python3"
export PATH="$WORK/bin:/opt/homebrew/opt/libpq/bin:/opt/homebrew/bin:$PATH"

"$WORK/bin/python3" "$ROOT/scripts/tuiles_metropole.py" "$ZMIN" "$ZMAX" "$WORK/tuiles.txt"
if [[ -z "${RESUME:-}" ]]; then
  bash "$ROOT/pipeline/run.sh" --data "${PBF:?indiquer PBF=chemin-vers-extrait}" --bbox "$BBOX" --refresh --skip-render
fi
bash "$ROOT/pipeline/render/render_tiles.sh" --bbox "$BBOX" --zmin "$ZMIN" --zmax "$ZMAX" \
  --tile-list "$WORK/tuiles.txt" --out "$WORK/tiles" ${RESUME:+--resume}
