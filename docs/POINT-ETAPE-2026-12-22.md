# Point d'étape — 22 décembre 2026

> **Mis à jour le 22 décembre, plus tard :** la gare et la métropole ont été supprimées (tuiles, scripts, bases, PMTiles dans R2). Il ne reste que Nancy, zooms 15 à 20, rendue chaque nuit sur le Proxmox (conteneur 110) : voir le README. Les sections 1 à 7 ci-dessous décrivent l'état d'avant.

Ce document résume ce qui a été fait, où tout est stocké sur le Mac, comment les choses ont été faites et ce qui reste.
Il ne contient aucun secret : les clés R2 sont dans `.env` (ignoré par Git).

## 1. Ce qui est en ligne

| Élément | Adresse | Détail |
|---|---|---|
| Site de présentation | https://osm.simonpct.fr | Worker Cloudflare `osm-simonpct-fr`, fichiers de `public/`, déployé avec `npx wrangler deploy` |
| Carte | https://osm.simonpct.fr/carte | Leaflet + PMTiles : métropole (zooms 15 à 20) + gare au zoom 21 |
| Tuiles | https://tuiles.osm.simonpct.fr/metropole.pmtiles | Bucket R2 `osm-simonpct-fr-tuiles`, 1,30 Go, lu par requêtes partielles |
| Dépôt | github.com/simonpct/osm-simonpct-fr | privé, branche `main` |
| Supervision | http://192.168.1.5:8090 | Beszel (CT 102 du Proxmox), documenté dans le dépôt `homelab` |

Le fichier `test/gare-test.pmtiles` (6 Mo) traîne encore dans le bucket : il peut être supprimé.

## 2. Où tout est stocké sur le Mac

Dépôt : `/Users/simon/DEV/OSM-JOSM/osm-simonpct-fr`

| Chemin | Contenu | Dans Git |
|---|---|---|
| `public/` | site (`index.html`, `carte.html`, `style.css`) et tuiles de la gare `public/tiles/` | oui, sauf `tiles/` |
| `pipeline/` | copie modifiée de la Straßenraumkarte (osmberlin, Apache-2.0) : Lua, SQL, rendu, projet QGIS | oui |
| `pipeline/style/strassenraumkarte.qgz` | projet QGIS principal, sert au rendu | oui |
| `pipeline/style/strassenraumkarte-gare.qgz` | copie pour éditer le style sur la gare (base `strassenraumkarte_gare`) | non |
| `scripts/` | scripts de la session (voir §4) | oui |
| `metropole/` | tout ce qui est généré, voir ci-dessous | non |
| `.env` | clés S3 R2 (`R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`), droits 600 | non |
| `.github/workflows/deploy.yml` | rendu quotidien de la gare et construction du site | oui |

Dans `metropole/` :
- `lorraine.osm.pbf` : extrait Geofabrik du 19 décembre, source du rendu de la métropole ;
- `gare-source.osm.pbf`, `gare-overpass.osm(.pbf)` : sources de la base de la gare ;
- `tiles/` : 301 865 tuiles `.webp` (2,0 Go) ; `metropole.pmtiles` : l'archive envoyée dans R2 (1,30 Go) ;
- `rendu.log`, `gare.log`, `pmtiles.log`, `envoi-r2.log` : journaux (le suivi en direct : `tail -n +1 -f metropole/rendu.log | tr '\r' '\n'`) ;
- `bin/python3` : lanceur qui appelle le Python embarqué dans QGIS 4.4 ;
- `strassenraumkarte.avant-bus.qgz`, `gare.avant-angle.qgz` : sauvegardes avant modifications ;
- `tuiles.txt` : liste des z/x/y qui touchent les 20 communes.

Bases et services (conteneurs OrbStack) :
- PostGIS `srk-postgis`, `localhost:5433`, utilisateur `postgres` (mot de passe dans `~/.pgpass`) ; bases `strassenraumkarte` (métropole) et `strassenraumkarte_gare` ;
- Overpass local sur `localhost:12345` (données du 21 décembre à 20 h 32 lors de la reconstruction de la gare) ;
- l'original `/Users/simon/DEV/OSM-JOSM/strassenraumkarte/` n'a jamais été modifié.

## 3. Ce qui a été fait, dans l'ordre

1. **Site et publication.** Page de présentation et carte Leaflet de la gare, déployées par un Worker Cloudflare avec domaine personnalisé. Rendu de la gare chaque jour par GitHub Actions (conteneur `qgis/qgis:4.4-trixie`). La publication automatique est prête mais désactivée : elle attend les secrets `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` et la variable `CLOUDFLARE_ENABLED=true`.
2. **Supervision.** Beszel installé sur le Proxmox (hub dans CT 102, agents sur l'hôte, CT 100 et CT 105).
3. **Style QGIS.** Symboles de sens unique retirés, orthophoto décochée par défaut, surfaces « highway areas » rétablies.
4. **Base de la gare** pour éditer le style en direct dans QGIS, sans toucher à la grosse base.
5. **Textes « BUS »** (`road_marking_text.sql`) : nœuds OSM `road_marking=text` + `inscription=*` d'abord, puis génération automatique sur les voies de bus, tous les 30 m, sans chevaucher lignes, passages piétons ni marquages ponctuels ; aucune génération sur une voie qui a déjà des marquages cartographiés. Couches QGIS ajoutées par `scripts/ajouter_texte_bus.py`.
6. **Doublons** (`road_marking_dedupe.sql`) : une ligne ou une flèche automatique est retirée quand une ligne parallèle (moins de 8 m, sur plus de 5 m) ou une flèche de même type et de même sens (moins de 10 m) est cartographiée.
7. **Bandes cyclables** : les surfaces cyclables générées à partir de l'axe sont découpées là où un trottoir cartographié (`area:highway=footway`) existe.
8. **Traversées cyclables** : sans précision, elles sont désormais en pictogrammes de vélo au lieu des tirets (défaut allemand), dans `road_marking_crossing.sql`.
9. **Correction du rendu des toits** (`roof_shape.sql`) : une exception GEOS de topologie faisait échouer la préparation de la métropole.
10. **Rendu de la métropole** (`scripts/render_metropole.sh`) : zooms 15 à 20, liste de tuiles limitée aux 20 communes. 301 865 tuiles en 1 h 37 (zoom 20 : 53 min, 14 ms/tuile).
11. **Hébergement des tuiles** : conversion en PMTiles (`scripts/tuiles_vers_pmtiles.py`), envoi dans R2 par `rclone` (multipart), sous-domaine `tuiles.osm.simonpct.fr`, règles CORS pour `osm.simonpct.fr`.

## 4. Scripts

| Script | Rôle |
|---|---|
| `scripts/render_metropole.sh` | préparation des données et rendu de la métropole (`PBF=… bash scripts/render_metropole.sh`, `RESUME=1` pour reprendre) |
| `scripts/tuiles_metropole.py` | liste les z/x/y des 20 communes (API geo.api.gouv.fr, EPCI 245400676) |
| `scripts/rafraichir_gare.sh` | reconstruit la base de la gare depuis l'Overpass local |
| `scripts/ajouter_texte_bus.py` | ajoute les couches d'inscriptions au projet ouvert dans QGIS |
| `scripts/appliquer_angle_symboles.py` | retire le `+ 180` de l'angle des symboles vélo, piéton, fauteuil, `footway` dans un fichier `.qgz` |
| `scripts/tuiles_vers_pmtiles.py` | dossier de tuiles → fichier PMTiles (`--bounds` pour l'emprise) |

## 5. Décisions et chiffres à retenir

- **R2 + PMTiles** plutôt que des fichiers un par un : 301 865 objets auraient consommé 30 % du million d'écritures gratuites du mois, et les mises à jour quotidiennes le reste. Un seul fichier ne coûte que quelques opérations. Cloudflare Pages et Workers sont limités à environ 25 Mo par fichier, GitHub à 100 Mo.
- **Pas de GPU** : QGIS et PostGIS travaillent sur le processeur. Un gain ne viendrait que de plus de cœurs et de mémoire (instance 64 vCPU, environ 3 $/h, estimation non vérifiée). Le Mac est limité par la mémoire : chaque processus de rendu prend environ 7 Go, d'où 2 à 3 processus sur 12 cœurs.
- **Tuiles vectorielles** écartées pour l'instant : seule la partie rendu (1 h 40 sur 2 h 15) serait évitée, et le style QGIS (350 couches, textures, ombres, SVG orientés) ne se traduit pas fidèlement en MapLibre.
- **Répartition des tuiles** : zoom 20 = 225 707 tuiles (75 %), zoom 19 = 56 825, zooms 15 à 18 = 19 333. Nancy seule en 15-20 = 32 236 tuiles.

## 6. Limites connues

- Les tuiles en ligne ont été rendues **avant** plusieurs corrections (traversées cyclables en tirets, vélos non vérifiés) et avec des données du **19 décembre**.
- L'orientation des symboles vélo : le style appliquait `direction + 180`. Le retrait du décalage n'est fait **que dans la copie de la gare** ; il n'est pas encore dans `strassenraumkarte.qgz`, en attente de validation visuelle. Le wiki OSM dit seulement que `direction` indique « vers où le marquage est orienté ».
- Les critères de suppression des doublons sont larges : une ligne ou une flèche que personne n'a tracée peut manquer sur une rue partiellement cartographiée.
- L'affichage de QGIS s'est bloqué après un rechargement de projet pendant la session (la base était pourtant remplie) : fermer et rouvrir QGIS.
- Orthophoto : vérifier la licence avant de cartographier à partir d'elle.
- Une règle de cache Cloudflare pour `tuiles.osm.simonpct.fr` reste à ajouter (statut actuel : DYNAMIC).

## 7. Reste à faire

1. Valider les vélos et les « BUS » dans QGIS (gare), puis `python scripts/appliquer_angle_symboles.py` sur le projet principal.
2. Rafraîchir les données depuis Overpass sur l'emprise de la métropole, refaire la préparation complète (environ 35 min) et le rendu (environ 1 h 40), reconvertir et renvoyer le PMTiles.
3. Mises à jour quotidiennes incrémentales sur le Proxmox (conteneur dédié avec agent Beszel, service systemd), en lisant le sommaire d'exécution dans Beszel.
4. Secrets GitHub pour la publication automatique ; supprimer `test/gare-test.pmtiles` du bucket ; relire les descriptions de projets dans `index.html`.
