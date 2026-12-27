#!/usr/bin/env python3
"""Lignes de stationnement sur rue, tirées des tags OSM, pour dessiner les voitures garées.

Lance street_parking.py (SupaplexOSM, GPL-3.0, version fixée ci-dessous, téléchargée à
la demande) sans interface QGIS et écrit les lignes là où le pipeline les attend
(pipeline/data/parking/street_parking_lines.geojson).

Usage : stationnement.py EXTRAIT.osm.pbf --bbox ouest,sud,est,nord [--out fichier] [--travail dossier]
À lancer avec un python3 qui sait importer qgis.core ; nécessite osmium (osmium-tool).
"""
import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import time
import types
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest.mock import MagicMock

COMMIT = "4a16ac9ecd81872ec28eaa9dfc71d2afeb51a5e8"
SOURCE = f"https://raw.githubusercontent.com/SupaplexOSM/street_parking.py/{COMMIT}/"
STYLES = ["buffer_bus_stop", "buffer_dashed", "buffer_dashed_left", "buffer_dashed_right",
          "kerb_intersections", "parking_chain", "parking_lanes", "parking_lanes_no", "street_simple"]
CRS_METRIQUE = "EPSG:2154"   # Lambert-93 ; le script d'origine est réglé pour Berlin
ROOT = Path(__file__).resolve().parent.parent
SORTIE = ROOT / "pipeline/data/parking/street_parking_lines.geojson"

# Seulement ce que street_parking.py exploite : avec toute la donnée (trottoirs, sentiers,
# parkings en ouvrage…) il est beaucoup plus lent sur une commune entière.
FILTRES = [
    "w/highway=primary,primary_link,secondary,secondary_link,tertiary,tertiary_link,"
    "residential,unclassified,living_street,pedestrian,road,service",
    "n/highway=crossing,bus_stop,traffic_signals,turning_circle,turning_loop",
    "nw/amenity=parking,parking_space,bicycle_parking,motorcycle_parking,bicycle_rental,"
    "small_electric_vehicle_parking",
    "nw/area:highway",
    "nw/leisure=parklet",
]
# amenity=parking hors voirie (souterrain, en ouvrage, en surface) : sinon ils ressortent
# comme des lignes de stationnement le long des rues
SUR_RUE = {"lane", "street_side", "on_kerb", "half_on_kerb", "shoulder"}
# Noms des champs que street_parking.py calcule : un tag OSM du même nom (« distance » sur les
# bornes kilométriques) créerait un champ texte à leur place, et le calcul échouerait.
CHAMPS_CALCULES = {"distance", "distance_median", "connecting_angle", "proc_line_angle", "HubName", "HubDist"}


def vers_geojson(osm, sortie):
    """Convertit le .osm filtré au format attendu (celui d'un export Overpass Turbo)."""
    coords, entites = {}, []
    for _, e in ET.iterparse(osm):
        if e.tag not in ("node", "way", "relation"):
            continue
        tags = {t.get("k"): t.get("v") for t in e.findall("tag") if t.get("k") not in CHAMPS_CALCULES}
        if e.tag == "node":
            coords[e.get("id")] = [float(e.get("lon")), float(e.get("lat"))]
        hors_voirie = tags.get("amenity") == "parking" and tags.get("parking") not in SUR_RUE
        if tags and e.tag != "relation" and not hors_voirie:
            tags["id"] = tags["@id"] = f"{e.tag}/{e.get('id')}"
            geom = None
            if e.tag == "node":
                geom = {"type": "Point", "coordinates": coords[e.get("id")]}
            else:
                c = [coords[n.get("ref")] for n in e.findall("nd") if n.get("ref") in coords]
                if len(c) > 3 and c[0] == c[-1] and ("highway" not in tags or tags.get("area") == "yes"):
                    geom = {"type": "Polygon", "coordinates": [c]}
                elif len(c) > 1:
                    geom = {"type": "LineString", "coordinates": c}
            if geom:
                entites.append({"type": "Feature", "properties": tags, "geometry": geom})
        e.clear()
    sortie.write_text(json.dumps({"type": "FeatureCollection", "features": entites}))
    return len(entites)


def reculer_bord_de_zone(entites, objets):
    """Met au fond de la place (côté trottoir) les lignes tirées des zones amenity=parking.

    street_parking.py garde les côtés du polygone orientés comme la rue : selon le sens de
    tracé du polygone, c'est le bord côté trottoir ou le bord côté chaussée. Le SQL d'amont
    suppose le premier et décale les voitures vers la chaussée ; avec le second, elles
    roulent donc au milieu de la rue. Ces lignes-là sont translatées sur le bord opposé.
    """
    from qgis.core import (QgsCoordinateReferenceSystem, QgsCoordinateTransform, QgsGeometry,
                           QgsPointXY, QgsProject, QgsSpatialIndex)
    vers_m = QgsCoordinateTransform(QgsCoordinateReferenceSystem("EPSG:4326"),
                                    QgsCoordinateReferenceSystem(CRS_METRIQUE), QgsProject.instance())

    def geometrie(points):
        g = QgsGeometry.fromPolylineXY([QgsPointXY(*p[:2]) for p in points])
        g.transform(vers_m)
        return g

    zones, rues = {}, []
    for o in objets:
        tags, geom = o["properties"], o["geometry"]
        if geom["type"] == "Polygon" and tags.get("amenity") == "parking":
            zones[tags["id"]] = geometrie(geom["coordinates"][0])
        elif geom["type"] == "LineString" and "highway" in tags:
            rues.append(geometrie(geom["coordinates"]))

    index = QgsSpatialIndex()
    for i, rue in enumerate(rues):
        index.addFeature(i, rue.boundingBox())

    reculees = 0
    for f in entites:
        props = f["properties"]
        zone = zones.get(props.get("osm_id"))
        # on_kerb, half_on_kerb, shoulder : l'amont les place autrement, rien à changer
        if props.get("parking") not in ("street_side", "lane") or props.get("parking_source") != "separate_area" \
                or zone is None or f["geometry"]["type"] != "LineString":
            continue
        points = f["geometry"]["coordinates"]
        (x1, y1), (x2, y2) = points[0][:2], points[-1][:2]
        longueur = math.hypot(x2 - x1, y2 - y1)
        if not longueur:
            continue
        nx, ny = (y1 - y2) / longueur, (x2 - x1) / longueur   # normale à la ligne
        milieu = QgsGeometry.fromPolylineXY([QgsPointXY(*p[:2]) for p in points]).interpolate(longueur / 2).asPoint()
        anneau = QgsGeometry.fromPolygonXY([zone.asPolyline()])
        centre = anneau.centroid().asPoint()
        profondeur = (centre.x() - milieu.x()) * nx + (centre.y() - milieu.y()) * ny   # ligne -> axe de la zone
        # la rue : la plus proche de la zone parmi celles qui sont parallèles à la ligne
        proches = sorted((rues[i] for i in index.nearestNeighbor(centre, 40)), key=lambda r: r.distance(anneau.centroid()))
        for rue in proches:
            _, _, apres, _ = rue.closestSegmentWithContext(centre)
            a, b = rue.vertexAt(apres - 1), rue.vertexAt(apres)
            troncon = math.hypot(b.x() - a.x(), b.y() - a.y())
            if troncon and abs((b.x() - a.x()) * nx + (b.y() - a.y()) * ny) / troncon < 0.5:   # < 30°
                break
        else:
            continue
        au_milieu = QgsGeometry.fromPointXY(milieu)
        au_centre = anneau.centroid()
        if rue.distance(au_milieu) < rue.distance(au_centre):   # ligne sur le bord côté chaussée
            dx, dy = 2 * profondeur * nx, 2 * profondeur * ny
            f["geometry"]["coordinates"] = [[p[0] + dx, p[1] + dy] for p in points]
            reculees += 1
    return reculees


def telecharger(dossier):
    for nom in ["street_parking.py"] + [f"styles/{s}.qml" for s in STYLES]:
        cible = dossier / nom
        if not cible.exists():
            cible.parent.mkdir(parents=True, exist_ok=True)
            for essai in range(1, 6):   # raw.githubusercontent.com répond parfois 503
                try:
                    partiel = cible.with_name(cible.name + ".part")   # jamais de fichier tronqué
                    urllib.request.urlretrieve(SOURCE + nom, partiel)
                    partiel.replace(cible)
                    break
                except OSError as erreur:
                    if essai == 5:
                        raise
                    print(f"stationnement : {nom} : {erreur}, nouvel essai dans {essai * 15} s")
                    time.sleep(essai * 15)


def lancer(script):
    """Exécute street_parking.py, écrit pour la console Python de QGIS, sans interface."""
    os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
    import qgis.core
    from qgis.PyQt.QtCore import QMetaType

    app = qgis.core.QgsApplication([], False)
    app.initQgis()
    sys.path.append(os.path.join(qgis.core.QgsApplication.pkgDataPath(), "python", "plugins"))
    from processing.core.Processing import Processing
    Processing.initialize()

    # le script lit son propre dossier dans l'éditeur de la console QGIS
    console = MagicMock()
    console._console.console.tabEditorWidget.currentWidget.return_value.path = str(script)
    sys.modules["console"] = types.ModuleType("console")
    sys.modules["console.console"] = console

    code = script.read_text(encoding="utf-8")
    for avant, apres in [
        ('crs_to = "EPSG:25833"', f'crs_to = "{CRS_METRIQUE}"'),
        ("create_point_chain          = True", "create_point_chain          = False"),  # points faits en SQL
    ]:
        assert avant in code, f"réglage introuvable dans street_parking.py : {avant}"
        code = code.replace(avant, apres)
    # QGIS 4 (Qt 6) : QVariant.String n'existe plus, et « qgis » n'est pas importé par le script
    types_qt = types.SimpleNamespace(String=QMetaType.Type.QString, Int=QMetaType.Type.Int,
                                     Double=QMetaType.Type.Double, Bool=QMetaType.Type.Bool)
    exec(compile(code, str(script), "exec"),
         {"__name__": "__main__", "iface": MagicMock(), "qgis": qgis, "QVariant": types_qt})


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("pbf", type=Path)
    p.add_argument("--bbox", required=True, help="ouest,sud,est,nord")
    p.add_argument("--out", type=Path, default=SORTIE)
    p.add_argument("--travail", type=Path, default=Path("/tmp/stationnement"))
    a = p.parse_args()
    sys.stdout.reconfigure(line_buffering=True)   # pour suivre les étapes dans un journal

    d = a.travail.resolve()
    shutil.rmtree(d / "data", ignore_errors=True)
    (d / "data/output").mkdir(parents=True)
    a.out.unlink(missing_ok=True)   # jamais de lignes d'un rendu précédent

    extrait, filtre = d / "data/extrait.osm.pbf", d / "data/filtre.osm"
    subprocess.run(["osmium", "extract", "-s", "smart", "-b", a.bbox, str(a.pbf), "-o", str(extrait)], check=True)
    subprocess.run(["osmium", "tags-filter", str(extrait), *FILTRES, "-o", str(filtre)], check=True)
    print(f"stationnement : {vers_geojson(filtre, d / 'data/input.geojson')} objets OSM")

    telecharger(d)
    lancer(d / "street_parking.py")

    lignes = d / "data/output/street_parking_lines.geojson"
    collection = json.loads(lignes.read_text())
    entites = collection["features"]
    if not entites:
        sys.exit("stationnement : aucune ligne produite")
    n = reculer_bord_de_zone(entites, json.loads((d / "data/input.geojson").read_text())["features"])
    print(f"stationnement : {n} lignes de zones remises côté trottoir")
    a.out.parent.mkdir(parents=True, exist_ok=True)
    a.out.write_text(json.dumps(collection))
    places = sum(float(f["properties"].get("capacity") or 0) for f in entites)
    print(f"stationnement : {len(entites)} lignes, {places:.0f} places -> {a.out}")
    sys.stdout.flush()
    os._exit(0)   # QGIS plante parfois à la fermeture, une fois les fichiers écrits


if __name__ == "__main__":
    main()
