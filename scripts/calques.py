"""Exporte les calques vectoriels de la carte (POI, arrêts, entrées) de PostGIS vers un PMTiles.

    python3 scripts/calques.py sortie.pmtiles
Connexion : variables PGHOST, PGPORT, PGDATABASE, PGUSER (défaut : base de rendu locale).
"""
import os
import sys

from osgeo import gdal, ogr, osr

gdal.UseExceptions()

# Quais (positions d'arrêt et poteaux) regroupés en stations : même nom (sans tenir compte des accents,
# tirets et majuscules), à moins de 250 m.
STATIONS = """
    WITH quai AS (
        SELECT l.osm_id, l.name, l.geom FROM bus_stop_label l
        UNION ALL
        SELECT NULL, name, geom FROM bus_stop_sign
    ), groupe AS (
        SELECT *, regexp_replace(translate(lower(COALESCE(name, '')), 'àâäçéèêëîïôöùûü', 'aaaceeeeiioouuu'),
                                 '[–—[:space:]-]+', ' ', 'g') AS cle FROM quai
    ), station AS (
        SELECT *, ST_ClusterDBSCAN(geom, 250 * 1.5, 1) OVER (PARTITION BY cle) AS amas FROM groupe
    ), desserte AS (
        SELECT DISTINCT ON (q.cle, q.amas, s.ref) q.cle, q.amas, s.ref, s.colour, s.text_colour
        FROM station q JOIN bus_stop_line s ON s.osm_id = q.osm_id
    ), infos AS (
        SELECT q.cle, q.amas, mode() WITHIN GROUP (ORDER BY q.name) AS name, ST_Centroid(ST_Collect(q.geom)) AS centre,
            COALESCE((SELECT json_agg(json_build_array(d.ref, d.colour, d.text_colour)
                                      ORDER BY regexp_replace(d.ref, '[0-9].*$', ''),
                                               NULLIF(regexp_replace(d.ref, '[^0-9]', '', 'g'), '')::int, d.ref)
                      FROM desserte d WHERE d.cle = q.cle AND d.amas = q.amas), '[]')::text AS lignes
        FROM station q GROUP BY q.cle, q.amas
    )
"""

CALQUES = {
    "poi": (ogr.wkbPoint,
            "SELECT category, name, opening_hours, wheelchair, osm_type, osm_id, geom FROM poi"),
    # un panneau par station, et un point par quai
    "arrets": (ogr.wkbPoint, STATIONS + """
        SELECT name, lignes, json_array_length(lignes::json) AS nombre, centre AS geom FROM infos
        WHERE name IS NOT NULL"""),
    "quais": (ogr.wkbPoint, STATIONS + """
        SELECT i.name, i.lignes, q.geom FROM station q JOIN infos i USING (cle, amas)"""),
    # tracés : un ruban par ligne, décalé pour que les lignes d'une même rue restent côte à côte
    "lignes": (ogr.wkbUnknown, """
        WITH chemin AS (
            SELECT osm_id, ST_GeometryN(ST_LineMerge(ST_Collect(geom)), 1) AS geom FROM highway
            WHERE osm_id IN (SELECT way_id FROM pt_route_member) GROUP BY osm_id
        ), oriente AS (
            -- tous les chemins d'ouest en est, sinon le décalage change de côté
            SELECT osm_id, CASE WHEN ST_X(ST_StartPoint(geom)) > ST_X(ST_EndPoint(geom))
                                THEN ST_Reverse(geom) ELSE geom END AS geom FROM chemin
        ), ligne AS (
            SELECT DISTINCT ON (way_id, ref) way_id, ref, COALESCE(NULLIF(colour, ''), '#6b6b6b') AS colour
            FROM pt_route_member WHERE way_id IS NOT NULL
            ORDER BY way_id, ref, colour NULLS LAST
        ), rang AS (
            SELECT way_id, ref, colour, (row_number() OVER (PARTITION BY way_id ORDER BY ref)
                - (count(*) OVER (PARTITION BY way_id) + 1) / 2.0)::real AS decalage
            FROM ligne
        )
        SELECT ref, colour, decalage, (ST_Dump(ST_LineMerge(ST_Collect(geom), true))).geom AS geom
        FROM rang JOIN oriente ON oriente.osm_id = rang.way_id
        GROUP BY ref, colour, decalage"""),
    "entrees": (ogr.wkbPoint, """
        SELECT CASE WHEN subclass = 'main' THEN 1 ELSE 0 END AS principale, geom FROM feature_node
        WHERE class = 'entrance' AND subclass IS DISTINCT FROM 'parking_entrance'"""),
}

# Découpe de la zone (public.render_clip, vide sans découpe) : rien n'est affiché hors du contour.
DANS_LA_ZONE = """SELECT s.* FROM ({sql}) AS s
    WHERE NOT EXISTS (SELECT 1 FROM public.render_clip)
       OR EXISTS (SELECT 1 FROM public.render_clip c WHERE ST_Intersects(c.boundary, s.geom))"""
LIGNES_DANS_LA_ZONE = """SELECT s.ref, s.colour, s.decalage, (ST_Dump(COALESCE(
        (SELECT ST_Intersection(s.geom, c.boundary) FROM public.render_clip c), s.geom))).geom AS geom
    FROM ({sql}) AS s"""


def decouper(nom: str, sql: str) -> str:
    return (LIGNES_DANS_LA_ZONE if nom == "lignes" else DANS_LA_ZONE).format(sql=sql)

pg = " ".join(f"{key}={os.environ.get(var, default)}" for key, var, default in (
    ("host", "PGHOST", "localhost"), ("port", "PGPORT", "5433"),
    ("dbname", "PGDATABASE", "strassenraumkarte"), ("user", "PGUSER", "postgres")))
source = ogr.Open(f"PG:{pg}")

path = sys.argv[1]
if os.path.exists(path):
    os.remove(path)
target = ogr.GetDriverByName("PMTiles").CreateDataSource(path, options=["MINZOOM=14", "MAXZOOM=16", "NAME=calques"])
mercator = osr.SpatialReference()
mercator.ImportFromEPSG(3857)
for name, (kind, sql) in CALQUES.items():
    rows = source.ExecuteSQL(decouper(name, sql))
    layer = target.CreateLayer(name, mercator, kind)
    definition = rows.GetLayerDefn()
    for i in range(definition.GetFieldCount()):
        layer.CreateField(definition.GetFieldDefn(i))
    count = 0
    for row in rows:
        feature = ogr.Feature(layer.GetLayerDefn())
        feature.SetFrom(row)
        layer.CreateFeature(feature)
        count += 1
    source.ReleaseResultSet(rows)
    print(f"calque {name} : {count} objets")
target = None
