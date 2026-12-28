# osm-simonpct-fr

Site de présentation de projets OpenStreetMap (`public/`) et pipeline de rendu (`pipeline/`).

    python3 -m http.server 8765 -d public

## Signaler un problème de rendu

Sur la carte, « Signaler un problème » capture le rendu et l'orthophoto de la zone affichée et demande une description.
Le Worker (`src/worker.js`) range les deux images dans R2 (`signalements/<id>/`) et ouvre une issue **publique** avec le
libellé `signalement` : texte, emprise (ouest, sud, est, nord), liens OSM et JOSM, images.

    gh issue list --label signalement --json number,title,body

Il lui faut le secret `GITHUB_TOKEN` (jeton « fine-grained » limité à ce dépôt, droit « Issues : read and write »),
à poser une fois, après le premier déploiement du Worker, avec `npx wrangler secret put GITHUB_TOKEN`. Au plus 3 envois par minute et par adresse IP.

## Tuiles de la métropole du Grand Nancy (rendu sur GitHub Actions)

Les tuiles de la métropole du Grand Nancy (20 communes, zooms 11 à 20, environ 302 000 tuiles) sont rendues **chaque lundi**
(03:17 UTC) par le workflow `.github/workflows/render-grand-nancy.yml`, et à la demande : onglet Actions,
« Grand Nancy · rendu de la carte », « Run workflow » (choix de la zone, métropole ou Nancy seule, de la source de données, du nombre de machines et de processus de rendu, et de l'envoi dans R2).
Le workflow a trois jobs : préparation (étapes 1 à 4, puis copie de la base), rendu réparti sur plusieurs machines
(une pour environ 12 000 tuiles, 8 au plus, chacune sa part des métatuiles), et assemblage (étapes 6 et 7).
Une étape par phase de `scripts/nancy.sh`, dans l'image `docker/Dockerfile` (QGIS 4.4, PostGIS, osm2pgsql, pmtiles, rclone) :

1. **Données** : contour de la zone (geo.api.gouv.fr), liste de ses tuiles et découpe (`scripts/tuiles_commune.py`), et données OSM du jour (nœuds, chemins et multipolygones de
   l'emprise, marge de 400 m), demandées dans l'ordre à `https://overpass.osm.simonpct.fr`, puis à l'instance publique `overpass-api.de`,
   puis, en dernier recours, à l'extrait Lorraine quotidien de Geofabrik. Chaque basculement est signalé par un avertissement dans le journal. Au lancement manuel, la source `perso` n'utilise que ton Overpass et échoue plutôt que de se replier sur des données plus anciennes ;
2. **État** : lecture dans R2 de l'état du rendu précédent (`etat/nancy-etat.json`, `etat/nancy-etat.sql.gz` et `nancy.pmtiles`) ;
3. **SQL** : import dans PostGIS et préparation (base recréée à chaque fois) ;
4. **Changements** : copie des tables préparées et comparaison avec celles du rendu précédent (`pipeline/update/render_diff.py`, venu de la Straßenraumkarte),
   puis liste des tuiles touchées (`pipeline/update/tile_list.py`) ;
5. **Tuiles** : rendu QGIS, puis contrôle du nombre de tuiles (rien n'est envoyé s'il en manque plus de 1 %) ;
6. **PMTiles** : conversion en `nancy.pmtiles` (`scripts/tuiles_vers_pmtiles.py`) ;
7. **Envoi** : copie dans le bucket R2 `osm-simonpct-fr-tuiles` (lu par `public/carte.html` via https://tuiles.osm.simonpct.fr/nancy.pmtiles ; au-delà du zoom 20, la tuile du zoom 20 est agrandie), puis enregistrement du nouvel état.

**Bords.** La carte est découpée au contour officiel de la zone, sans fondu : le bord est au même endroit à tous les zooms,
et les calques vectoriels s'arrêtent au même contour. Les fichiers gardent le nom `nancy.pmtiles`.

**Calques vectoriels.** Les POI, les arrêts, les lignes de bus et de trolleybus et les entrées des bâtiments ne sont pas
dans les images : `scripts/calques.py` les exporte de PostGIS vers `nancy-calques.pmtiles` (à la fin de l'étape 3, envoyé à
chaque publication), et `public/calques.js` les affiche dans MapLibre (cases à cocher, fiche au clic).

**Voitures garées.** `scripts/stationnement.py` tire les lignes de stationnement des tags OSM `parking:*` (avec
[street_parking.py](https://github.com/SupaplexOSM/street_parking.py)) ; le pipeline y place les véhicules. Une rue sans ces tags reste vide.
La page affiche la date des données du dernier rendu publié (`nancy-maj.json`).

**Rendu incrémental.** Quand un état précédent existe, seules les métatuiles touchées par un changement sont rendues ; les tuiles dont les pixels
ne changent pas sont écartées, et les autres remplacent les anciennes dans le PMTiles (le reste vient de l'ancien fichier). Le rendu est **complet**
sans état précédent, si le dossier `pipeline/` (SQL, Lua, style, rendu), les retouches de style (`scripts/`) ou la zone ou les zooms ont changé depuis, ou si « complet » est coché au lancement manuel.
Les tuiles proches d'un changement peuvent différer légèrement d'un rendu complet (étiquettes, ombres, découpes) : un rendu complet de temps en temps remet tout à plat.

L'étape 7 s'active avec les secrets `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` et la variable `R2_ENABLED=true`
(ou en cochant « publier »). Sinon `nancy.pmtiles` reste en artefact 3 jours, et le workflow « Grand Nancy · publication dans R2 » peut le reprendre.
Ce dernier se lance seul à la fin d'un rendu réussi et ne renvoie rien si le fichier est déjà en ligne.

Le même script tourne sur n'importe quelle machine Docker :

    docker build -t osm-nancy docker
    docker run --rm --shm-size=1g -v "$PWD":/repo -v /chemin/travail:/work osm-nancy            # toutes les phases
    docker run --rm -v "$PWD":/repo -v /chemin/travail:/work osm-nancy donnees                   # ou une seule phase

Réglages par variables d'environnement : `ZONE` (`metropole` par défaut, ou `nancy`), `COMMUNE`, `ZMIN`, `ZMAX`, `JOBS` (1 par défaut ; environ 4 Go de mémoire par processus),
`SOURCE` (`overpass`, `perso` ou `geofabrik`), `OVERPASS_URLS`, `DATA`. Pour Nancy seule (32 236 tuiles), un rendu complet des tuiles prend 7 à 9 minutes avec 3 processus sur un runner GitHub.

## Suivre la Straßenraumkarte (amont)

`pipeline/` est un `git subtree` de https://github.com/osmberlin/strassenraumkarte. Pour le mettre à jour :

    git remote add amont https://github.com/osmberlin/strassenraumkarte.git   # une seule fois
    git fetch amont
    git subtree pull --prefix=pipeline amont main --squash

Le projet QGIS d'amont (`pipeline/style/strassenraumkarte.qgz`) n'est pas modifié : en cas de conflit, prendre leur version.
Les retouches de style de Nancy sont dans `scripts/personnaliser.py` (symboles : `scripts/style/`), qui génère
`pipeline/style/nancy.qgz` au début de l'étape « tuiles ». Une retouche faite à la souris dans ce fichier généré est perdue.

## GitHub Actions (`.github/workflows/deploy.yml`)

À chaque push sur `main` qui touche `public/` ou `wrangler.jsonc` : publication du site (Worker de fichiers statiques sur `osm.simonpct.fr`, voir `wrangler.jsonc`).
Elle s'active avec les secrets `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID` et la variable `CLOUDFLARE_ENABLED=true`.

Les tuiles ne sont pas versionnées. Données © les contributeurs OpenStreetMap (ODbL).

## Licences

`pipeline/` est une copie modifiée de la [Straßenraumkarte](https://github.com/osmberlin/strassenraumkarte) d'osmberlin (Apache-2.0, voir `pipeline/LICENSE.md` et `pipeline/NOTICE.md`).
