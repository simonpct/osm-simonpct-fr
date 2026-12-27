"""Exporte les calques vectoriels de la carte (POI, arrêts, entrées) de PostGIS vers un PMTiles.

    python3 scripts/calques.py sortie.pmtiles
Connexion : variables PGHOST, PGPORT, PGDATABASE, PGUSER (défaut : base de rendu locale).
"""
import os
import sys

from osgeo import gdal, ogr, osr

gdal.UseExceptions()

CALQUES = {
    "poi": (ogr.wkbPoint, "SELECT category, name, opening_hours, wheelchair, geom FROM poi"),
    # un arrêt par stop_position avec ses lignes, plus les quais qui n'en ont pas
    "arrets": (ogr.wkbPoint, """
        SELECT l.name, COALESCE((SELECT json_agg(json_build_array(s.ref, s.colour, s.text_colour) ORDER BY s.rank)
                                 FROM bus_stop_line s WHERE s.osm_id = l.osm_id), '[]')::text AS lignes, l.geom
        FROM bus_stop_label l
        UNION ALL
        SELECT name, '[]', geom FROM bus_stop_sign"""),
    # tracés : un trait par chemin et par ligne, décalé pour que les lignes d'une même rue restent visibles
    "lignes": (ogr.wkbUnknown, """
        WITH chemin AS (
            SELECT osm_id, ST_LineMerge(ST_Collect(geom)) AS geom FROM highway
            WHERE osm_id IN (SELECT way_id FROM pt_route_member) GROUP BY osm_id
        ), ligne AS (
            SELECT DISTINCT ON (way_id, ref) way_id, ref, COALESCE(NULLIF(colour, ''), '#6b6b6b') AS colour
            FROM pt_route_member WHERE way_id IS NOT NULL
            ORDER BY way_id, ref, colour NULLS LAST
        )
        SELECT ref, colour,
            (row_number() OVER (PARTITION BY way_id ORDER BY ref)
             - (count(*) OVER (PARTITION BY way_id) + 1) / 2.0)::real AS decalage,
            -- tous les chemins dans le même sens, sinon le décalage change de côté
            CASE WHEN ST_X(ST_StartPoint(ST_GeometryN(geom, 1))) > ST_X(ST_EndPoint(ST_GeometryN(geom, 1)))
                 THEN ST_Reverse(geom) ELSE geom END AS geom
        FROM ligne JOIN chemin ON chemin.osm_id = ligne.way_id"""),
    "entrees": (ogr.wkbPoint, """
        SELECT CASE WHEN subclass = 'main' THEN 1 ELSE 0 END AS principale, geom FROM feature_node
        WHERE class = 'entrance' AND subclass IS DISTINCT FROM 'parking_entrance'"""),
}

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
    rows = source.ExecuteSQL(sql)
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
