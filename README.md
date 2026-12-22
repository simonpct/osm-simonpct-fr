# osm-simonpct-fr

Site de présentation de projets OpenStreetMap (`public/`) et pipeline de rendu (`pipeline/`).

    python3 -m http.server 8765 -d public

## Tuiles de Nancy (rendu sur GitHub Actions)

Les tuiles de la commune de Nancy (INSEE 54395), zooms 15 à 20 (32 236 tuiles), sont rendues
**une fois par semaine** (lundi, 03:17 UTC) par le workflow `.github/workflows/render-nancy.yml`,
ou à la demande (onglet Actions, « Run workflow »). Une étape par phase de `scripts/nancy.sh`,
dans l'image `docker/Dockerfile` (QGIS 4.4, PostGIS, osm2pgsql, pmtiles, rclone) :

1. **Données** : liste des tuiles de la commune (`scripts/tuiles_commune.py`) et extrait Lorraine de Geofabrik du jour ;
2. **SQL** : import dans PostGIS et préparation (base recréée à chaque fois) ;
3. **Tuiles** : rendu QGIS, puis contrôle (rien n'est envoyé si moins de 95 % des tuiles sont rendues) ;
4. **PMTiles** : conversion en `nancy.pmtiles` (`scripts/tuiles_vers_pmtiles.py`) ;
5. **Envoi** : copie dans le bucket R2 `osm-simonpct-fr-tuiles`, lu par `public/carte.html` via https://tuiles.osm.simonpct.fr/nancy.pmtiles (au-delà du zoom 20, la tuile du zoom 20 est agrandie).

L'étape 5 s'active avec les secrets `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` et la variable
`R2_ENABLED=true` ; sans elle, `nancy.pmtiles` reste en artefact pendant 3 jours (ou cocher « publier » au lancement manuel).

Le même script tourne sur n'importe quelle machine Docker :

    docker build -t osm-nancy docker
    docker run --rm --shm-size=1g -v "$PWD":/repo -v /chemin/travail:/work osm-nancy            # toutes les phases
    docker run --rm -v "$PWD":/repo -v /chemin/travail:/work osm-nancy donnees                   # ou une seule phase

Réglages par variables d'environnement : `COMMUNE`, `ZMIN`, `ZMAX`, `JOBS` (1 par défaut : environ 7 Go de mémoire par processus), `DATA`.
Le quota gratuit d'un dépôt privé est de 2 000 minutes par mois : un rendu par semaine y tient largement.

## GitHub Actions (`.github/workflows/deploy.yml`)

À chaque push sur `main` qui touche `public/` ou `wrangler.jsonc` : publication du site (Worker de fichiers statiques sur `osm.simonpct.fr`, voir `wrangler.jsonc`).
Elle s'active avec les secrets `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID` et la variable `CLOUDFLARE_ENABLED=true`.

Les tuiles ne sont pas versionnées. Données © les contributeurs OpenStreetMap (ODbL).

## Point d'étape

Voir [docs/POINT-ETAPE-2026-12-22.md](docs/POINT-ETAPE-2026-12-22.md) (état au 22 décembre, avant le passage à Nancy seule sur GitHub Actions : la gare et la métropole y sont décrites mais n'existent plus).
