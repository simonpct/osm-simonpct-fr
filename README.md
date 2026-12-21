# osm-simonpct-fr

Site de présentation de projets OpenStreetMap (`public/`) et pipeline de rendu (`pipeline/`).

    python3 -m http.server 8765 -d public

## GitHub Actions (`.github/workflows/deploy.yml`)

À chaque push sur `main` et tous les jours : import de l'extrait Lorraine, rendu des
tuiles de la gare de Nancy (zooms 15 à 21), archive `site` conservée 3 jours.

La publication (Worker de fichiers statiques sur `osm.simonpct.fr`, voir `wrangler.jsonc`)
s'active avec les secrets `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID`
et la variable `CLOUDFLARE_ENABLED=true`.

Les tuiles ne sont pas versionnées. Données © les contributeurs OpenStreetMap (ODbL).

## Point d'étape

Voir [docs/POINT-ETAPE-2026-12-22.md](docs/POINT-ETAPE-2026-12-22.md) : état du projet, emplacements des fichiers, méthodes et suite.
