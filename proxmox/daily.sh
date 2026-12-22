#!/bin/bash
# Lancé chaque nuit par osm-nancy.timer dans le conteneur Proxmox : mise à jour du dépôt,
# reconstruction de l'image si besoin, puis rendu complet de Nancy avec les données du jour.
set -euo pipefail
REPO=${REPO:-/opt/osm-simonpct-fr}
WORK=${WORK:-/var/lib/osm-nancy}
mkdir -p "$WORK"
git -C "$REPO" pull --ff-only || echo "avertissement : git pull impossible, on garde la version locale"
docker build -q -t osm-nancy "$REPO/proxmox"
docker rm -f osm-nancy >/dev/null 2>&1 || true   # reste d'un lancement interrompu
exec docker run --rm --name osm-nancy --env-file /etc/osm-nancy.env \
  -v "$REPO":/repo -v "$WORK":/work --shm-size=1g osm-nancy
