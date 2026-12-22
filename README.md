# osm-simonpct-fr

Site de présentation de projets OpenStreetMap (`public/`) et pipeline de rendu (`pipeline/`).

    python3 -m http.server 8765 -d public

## Tuiles de Nancy (rendu sur le Proxmox)

Les tuiles de la commune de Nancy (INSEE 54395), zooms 15 à 20, sont rendues **chaque nuit à 04:30**
dans le conteneur LXC `110 osm-nancy` du Proxmox (192.168.1.6). Le principe, de bout en bout :

1. `proxmox/daily.sh` met le dépôt à jour, reconstruit l'image Docker (`proxmox/Dockerfile` : QGIS 4.4, PostGIS, osm2pgsql, pmtiles, rclone) et lance `scripts/nancy.sh` ;
2. `scripts/nancy.sh` télécharge l'extrait Lorraine de Geofabrik du jour, importe et prépare la base, rend les 32 236 tuiles de la commune (`scripts/tuiles_commune.py` calcule la liste et l'emprise), convertit en `nancy.pmtiles` (`scripts/tuiles_vers_pmtiles.py`) puis l'envoie dans le bucket R2 `osm-simonpct-fr-tuiles` ;
3. `public/carte.html` lit https://tuiles.osm.simonpct.fr/nancy.pmtiles par requêtes partielles (au-delà du zoom 20, la tuile du zoom 20 est agrandie).

Rien n'est envoyé si moins de 95 % des tuiles attendues sont rendues.

Installation (en root sur l'hôte Proxmox, une fois) :

    R2_ACCOUNT_ID=… R2_ACCESS_KEY_ID=… R2_SECRET_ACCESS_KEY=… bash proxmox/install.sh

Exploitation, depuis l'hôte :

    pct exec 110 -- systemctl start osm-nancy.service     # lancer un rendu tout de suite
    pct exec 110 -- journalctl -fu osm-nancy               # suivre le rendu
    pct exec 110 -- systemctl list-timers osm-nancy.timer  # prochain passage

Les clés R2 sont dans `/etc/osm-nancy.env` du conteneur (droits 600), jamais dans Git. Les fichiers de travail
(extrait OSM, tuiles, PMTiles) sont dans `/var/lib/osm-nancy` du conteneur. Pour un rendu sans envoi, ne pas
créer ce fichier : le PMTiles reste dans le dossier de travail. Réglages possibles par variables d'environnement :
`COMMUNE`, `ZMIN`, `ZMAX`, `JOBS` (processus de rendu, 1 par défaut : environ 7 Go de mémoire chacun), `DATA`.

## GitHub Actions (`.github/workflows/deploy.yml`)

À chaque push sur `main` : publication du site (Worker de fichiers statiques sur `osm.simonpct.fr`, voir `wrangler.jsonc`).
Elle s'active avec les secrets `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID` et la variable `CLOUDFLARE_ENABLED=true`.
Le rendu des tuiles ne tourne plus sur GitHub.

Les tuiles ne sont pas versionnées. Données © les contributeurs OpenStreetMap (ODbL).

## Point d'étape

Voir [docs/POINT-ETAPE-2026-12-22.md](docs/POINT-ETAPE-2026-12-22.md) (état au 22 décembre, avant le passage à Nancy seule : la gare et la métropole y sont décrites mais n'existent plus).
