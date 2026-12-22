# osm-simonpct-fr

Site de présentation de projets OpenStreetMap (`public/`) et pipeline de rendu (`pipeline/`).

    python3 -m http.server 8765 -d public

## Tuiles de Nancy (rendu sur GitHub Actions)

Les tuiles de la commune de Nancy (INSEE 54395), zooms 15 à 20 (32 236 tuiles), sont rendues **chaque lundi**
(03:17 UTC) par le workflow `.github/workflows/render-nancy.yml`, et à la demande : onglet Actions,
« rendu de Nancy », « Run workflow » (choix de la source de données, du nombre de processus de rendu, et de l'envoi dans R2).
Une étape par phase de `scripts/nancy.sh`, dans l'image `docker/Dockerfile` (QGIS 4.4, PostGIS, osm2pgsql, pmtiles, rclone) :

1. **Données** : liste des tuiles de la commune (`scripts/tuiles_commune.py`) et données OSM du jour (nœuds, chemins et multipolygones de la
   commune, marge de 400 m), demandées dans l'ordre à `https://overpass.osm.simonpct.fr`, puis à l'instance publique `overpass-api.de`,
   puis, en dernier recours, à l'extrait Lorraine quotidien de Geofabrik. Chaque basculement est signalé par un avertissement dans le journal. Au lancement manuel, la source `perso` n'utilise que ton Overpass et échoue plutôt que de se replier sur des données plus anciennes ;
2. **SQL** : import dans PostGIS et préparation (base recréée à chaque fois) ;
3. **Tuiles** : rendu QGIS, puis contrôle (rien n'est envoyé si moins de 95 % des tuiles sont rendues) ;
4. **PMTiles** : conversion en `nancy.pmtiles` (`scripts/tuiles_vers_pmtiles.py`) ;
5. **Envoi** : copie dans le bucket R2 `osm-simonpct-fr-tuiles`, lu par `public/carte.html` via https://tuiles.osm.simonpct.fr/nancy.pmtiles (au-delà du zoom 20, la tuile du zoom 20 est agrandie).

L'étape 5 s'active avec les secrets `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` et la variable `R2_ENABLED=true`
(ou en cochant « publier »). Sinon `nancy.pmtiles` reste en artefact 3 jours, et le workflow « publier Nancy dans R2 » peut le reprendre.
Ce dernier se lance seul à la fin d'un rendu réussi et ne renvoie rien si le fichier est déjà en ligne.

Le même script tourne sur n'importe quelle machine Docker :

    docker build -t osm-nancy docker
    docker run --rm --shm-size=1g -v "$PWD":/repo -v /chemin/travail:/work osm-nancy            # toutes les phases
    docker run --rm -v "$PWD":/repo -v /chemin/travail:/work osm-nancy donnees                   # ou une seule phase

Réglages par variables d'environnement : `COMMUNE`, `ZMIN`, `ZMAX`, `JOBS` (1 par défaut ; environ 4 Go de mémoire par processus),
`SOURCE` (`overpass`, `perso` ou `geofabrik`), `OVERPASS_URLS`, `DATA`. Un rendu complet prend environ une heure avec un seul processus.

## GitHub Actions (`.github/workflows/deploy.yml`)

À chaque push sur `main` qui touche `public/` ou `wrangler.jsonc` : publication du site (Worker de fichiers statiques sur `osm.simonpct.fr`, voir `wrangler.jsonc`).
Elle s'active avec les secrets `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID` et la variable `CLOUDFLARE_ENABLED=true`.

Les tuiles ne sont pas versionnées. Données © les contributeurs OpenStreetMap (ODbL).

## Licences

`pipeline/` est une copie modifiée de la [Straßenraumkarte](https://github.com/osmberlin/strassenraumkarte) d'osmberlin (Apache-2.0, voir `pipeline/LICENSE.md` et `pipeline/NOTICE.md`).
