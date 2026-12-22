# Image de rendu : QGIS 4.4 + PostGIS + outils OSM (même base que l'ancien rendu GitHub Actions).
FROM qgis/qgis:4.4-trixie
RUN apt-get update && apt-get install -y --no-install-recommends \
      postgresql postgresql-postgis osm2pgsql osmium-tool python3-pil python3-psycopg2 \
      curl ca-certificates jq fonts-open-sans rsync qt6-image-formats-plugins rclone git python3-pip \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir --break-system-packages pmtiles
# pmtiles : dernière version publiée de go-pmtiles
RUN v=$(curl -fsSL https://api.github.com/repos/protomaps/go-pmtiles/releases/latest | jq -r .tag_name | tr -d v) \
 && curl -fsSL "https://github.com/protomaps/go-pmtiles/releases/download/v${v}/go-pmtiles_${v}_Linux_x86_64.tar.gz" | tar -xz -C /usr/local/bin pmtiles \
 && pmtiles version
WORKDIR /repo
ENTRYPOINT ["bash", "/repo/scripts/nancy.sh"]
