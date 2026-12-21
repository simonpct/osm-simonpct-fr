#!/usr/bin/env python3
"""Convertit un dossier de tuiles z/x/y.webp en un fichier PMTiles unique.

Usage : tuiles_vers_pmtiles.py DOSSIER_TUILES SORTIE.pmtiles [--nom NOM]
Passe par un MBTiles temporaire (y inversé, schéma TMS) puis appelle `pmtiles convert`.
"""
import argparse, os, sqlite3, subprocess, sys, tempfile

ap = argparse.ArgumentParser()
ap.add_argument("dossier"); ap.add_argument("sortie"); ap.add_argument("--nom", default="Straßenraumkarte")
ap.add_argument("--bounds", help="ouest,sud,est,nord en degrés (ex. 6.0739,48.6046,6.2934,48.7417)")
a = ap.parse_args()

tuiles = []
for z in os.listdir(a.dossier):
    if not z.isdigit(): continue
    for x in os.listdir(os.path.join(a.dossier, z)):
        if not x.isdigit(): continue
        for f in os.listdir(os.path.join(a.dossier, z, x)):
            y, ext = os.path.splitext(f)
            if ext == ".webp" and y.isdigit():
                tuiles.append((int(z), int(x), int(y)))
if not tuiles:
    sys.exit("aucune tuile .webp trouvée")
zmin, zmax = min(t[0] for t in tuiles), max(t[0] for t in tuiles)

with tempfile.TemporaryDirectory() as tmp:
    mb = os.path.join(tmp, "tuiles.mbtiles")
    db = sqlite3.connect(mb)
    db.executescript("""
        CREATE TABLE metadata (name TEXT, value TEXT);
        CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);
        CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row);""")
    db.executemany("INSERT INTO metadata VALUES (?,?)", [
        ("name", a.nom), ("format", "webp"), ("type", "baselayer"), ("version", "1"),
        ("minzoom", str(zmin)), ("maxzoom", str(zmax))])
    if a.bounds:
        o, s_, e, n = (float(v) for v in a.bounds.split(","))
        db.executemany("INSERT INTO metadata VALUES (?,?)", [
            ("bounds", a.bounds), ("center", f"{(o+e)/2:.5f},{(s_+n)/2:.5f},{zmin}")])
    for i, (z, x, y) in enumerate(tuiles, 1):
        with open(os.path.join(a.dossier, str(z), str(x), f"{y}.webp"), "rb") as fh:
            db.execute("INSERT INTO tiles VALUES (?,?,?,?)", (z, x, 2 ** z - 1 - y, fh.read()))
        if i % 20000 == 0: db.commit(); print(f"  {i}/{len(tuiles)}", flush=True)
    db.commit(); db.close()
    if os.path.exists(a.sortie): os.remove(a.sortie)
    subprocess.run(["pmtiles", "convert", mb, a.sortie], check=True)
print(f"{len(tuiles)} tuiles, zooms {zmin}-{zmax}, {os.path.getsize(a.sortie)/1e6:.1f} Mo -> {a.sortie}")
