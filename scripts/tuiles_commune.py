#!/usr/bin/env python3
"""Liste z/x/y des tuiles qui touchent une commune (contour officiel, geo.api.gouv.fr).

Usage : tuiles_commune.py CODE_INSEE ZMIN ZMAX SORTIE.txt
Affiche aussi l'emprise « ouest,sud,est,nord » (ligne BBOX=...) pour run.sh et le fichier PMTiles.
"""
import json, math, sys, urllib.request

code, zmin, zmax, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
URL = f"https://geo.api.gouv.fr/communes/{code}?format=geojson&geometry=contour"
polys = []
data = json.load(urllib.request.urlopen(URL, timeout=60))
for f in data.get("features", [data]):
    g = f["geometry"]
    polys += [g["coordinates"]] if g["type"] == "Polygon" else g["coordinates"]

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
pts = [p for poly in polys for ring in poly for p in ring]
print(len(tiles), "tuiles")
print("BBOX={:.6f},{:.6f},{:.6f},{:.6f}".format(min(p[0] for p in pts), min(p[1] for p in pts),
                                                max(p[0] for p in pts), max(p[1] for p in pts)))
