# osm-simonpct-fr

Site de présentation de projets OpenStreetMap (`public/`), sans étape de build.

    python3 -m http.server 8765 -d public

## Mise à jour automatique (`.github/workflows/deploy.yml`)

À chaque push sur `main`, les deux cibles sont désactivées par défaut.

**Cloudflare Pages** (rend le site public) : créer le projet Pages `osm-simonpct-fr`,
ajouter les secrets `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID`,
puis la variable `CLOUDFLARE_ENABLED=true`.

**Proxmox** : installer dans une VM ou un LXC un runner GitHub auto-hébergé avec
le label `proxmox` (Settings → Actions → Runners), avec `rsync`,
puis la variable `PROXMOX_ENABLED=true`. La copie arrive dans `~/osm-simonpct-fr`.
Garder le dépôt privé tant que ce runner existe.

Le pipeline de rendu (Straßenraumkarte) n'est pas encore dans ce dépôt.

Données © les contributeurs OpenStreetMap (ODbL).
