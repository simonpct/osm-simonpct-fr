#!/usr/bin/env python3
"""Contour de la zone (commune ou métropole, geo.api.gouv.fr), liste des tuiles qui le touchent et découpe.

Usage : tuiles_commune.py CODE ZMIN ZMAX SORTIE.txt DECOUPE.sql
CODE : code INSEE d'une commune (54395) ou code SIREN d'une intercommunalité (245400676).
La liste des tuiles et la découpe viennent du même contour : le bord est le même à tous les zooms.
Affiche aussi l'emprise « ouest,sud,est,nord » (ligne BBOX=...) pour run.sh et le fichier PMTiles.
"""
import json, math, sys, urllib.request

from osgeo import ogr

ogr.UseExceptions()
code, zmin, zmax, out, sql = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5]
chemin = f"epcis/{code}/communes" if len(code) == 9 else f"communes/{code}"
URL = f"https://geo.api.gouv.fr/{chemin}?format=geojson&geometry=contour"
data = json.load(urllib.request.urlopen(URL, timeout=60))
parties = ogr.Geometry(ogr.wkbMultiPolygon)
for f in data.get("features", [data]):
    g = ogr.CreateGeometryFromJson(json.dumps(f["geometry"]))
    for p in [g] if g.GetGeometryType() == ogr.wkbPolygon else [g.GetGeometryRef(i) for i in range(g.GetGeometryCount())]:
        parties.AddGeometry(p)
# union des communes ; dilatation puis érosion d'environ 3 m pour fermer les fentes entre voisines
union = parties.UnionCascaded().Buffer(0.00003).Buffer(-0.00003)
union = json.loads(union.ExportToJson())
anneaux = [union["coordinates"]] if union["type"] == "Polygon" else union["coordinates"]
polys = [[p[0]] for p in anneaux]  # sans les trous : aucun vide à l'intérieur de la zone

def merc(lon, lat, z):
    n = 2 ** z
    return (lon + 180) / 360 * n, (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n

tiles = set()
for z in range(zmin, zmax + 1):
    for poly in polys:
        ring = [merc(p[0], p[1], z) for p in poly[0]]
        edges = list(zip(ring, ring[1:]))
        for (ax, ay), (bx, by) in edges:  # tuiles traversées par le contour
            steps = int(max(abs(bx - ax), abs(by - ay)) * 4) + 1
            for i in range(steps + 1):
                tiles.add((z, int(ax + (bx - ax) * i / steps), int(ay + (by - ay) * i / steps)))
        for y in range(int(min(p[1] for p in ring)), int(max(p[1] for p in ring)) + 1):  # intérieur
            cy = y + 0.5
            xs = sorted(a[0] + (cy - a[1]) * (b[0] - a[0]) / (b[1] - a[1]) for a, b in edges if (a[1] > cy) != (b[1] > cy))
            for x0, x1 in zip(xs[::2], xs[1::2]):
                tiles.update((z, x, y) for x in range(math.ceil(x0 - 0.5), math.floor(x1 - 0.5) + 1))
with open(out, "w") as fh:
    fh.writelines(f"{z}/{x}/{y}\n" for z, x, y in sorted(tiles))
contour = json.dumps({"type": "MultiPolygon", "coordinates": polys})
with open(sql, "w") as fh:  # joué par data_preparation.sh avant render_clip.sql (variable CLIP_SQL)
    fh.write("DELETE FROM public.boundary WHERE osm_id = -1;\n"
             "INSERT INTO public.boundary (osm_id, name, geom)\n"
             f"SELECT -1, 'zone {code}', ST_Multi(ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON('{contour}'), 4326),\n"
             "       Find_SRID('public', 'boundary', 'geom')));\n")
pts = [p for poly in polys for ring in poly for p in ring]
print(len(tiles), "tuiles")
print("BBOX={:.6f},{:.6f},{:.6f},{:.6f}".format(min(p[0] for p in pts), min(p[1] for p in pts),
                                                max(p[0] for p in pts), max(p[1] for p in pts)))
