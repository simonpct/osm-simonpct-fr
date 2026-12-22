#!/bin/bash
# À lancer EN ROOT SUR L'HÔTE PROXMOX : crée (ou réutilise) le conteneur 110 « osm-nancy »,
# y installe Docker et le dépôt, puis active le minuteur quotidien.
#   bash install.sh [git-url]     R2_ACCOUNT_ID / R2_ACCESS_KEY_ID / R2_SECRET_ACCESS_KEY dans l'environnement
set -euo pipefail
CT=${CT:-110} IP=${IP:-192.168.1.6/24} GW=${GW:-192.168.1.254}
REPO_URL=${1:-https://github.com/simonpct/osm-simonpct-fr.git}
TEMPLATE=${TEMPLATE:-local:vztmpl/debian-13-standard_13.1-2_amd64.tar.zst}
if ! pct status "$CT" >/dev/null 2>&1; then
  pct create "$CT" "$TEMPLATE" --hostname osm-nancy --cores 3 --memory 6144 --swap 4096 \
    --rootfs hdd:40 --net0 "name=eth0,bridge=vmbr0,gw=$GW,ip=$IP" --nameserver 192.168.1.4 \
    --features nesting=1,keyctl=1 --unprivileged 1 --onboot 1 --timezone Europe/Paris --tags osm
fi
pct status "$CT" | grep -q running || pct start "$CT"
sleep 5
pct exec "$CT" -- bash -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io git curl ca-certificates'
pct exec "$CT" -- bash -c "test -d /opt/osm-simonpct-fr/.git || git clone '$REPO_URL' /opt/osm-simonpct-fr"
if [ -n "${R2_ACCESS_KEY_ID:-}" ]; then
  pct exec "$CT" -- bash -c "umask 077; printf 'R2_ACCOUNT_ID=%s\nR2_ACCESS_KEY_ID=%s\nR2_SECRET_ACCESS_KEY=%s\n' '$R2_ACCOUNT_ID' '$R2_ACCESS_KEY_ID' '$R2_SECRET_ACCESS_KEY' > /etc/osm-nancy.env"
fi
pct exec "$CT" -- bash -c 'cp /opt/osm-simonpct-fr/proxmox/osm-nancy.{service,timer} /etc/systemd/system/ && systemctl daemon-reload && systemctl enable --now osm-nancy.timer && systemctl list-timers osm-nancy.timer --no-pager'
echo "Premier rendu à la main : pct exec $CT -- systemctl start osm-nancy.service   (suivi : journalctl -fu osm-nancy)"
