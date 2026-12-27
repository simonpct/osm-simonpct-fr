#!/usr/bin/env python3
"""Collecte des contributions OSM d'un compte.

Historique (créations, modifications, suppressions) : changesets de l'API OSM.
Géométrie et état actuel : Overpass.

Lancement : python3 scripts/contributions.py (relançable, les changesets sont mis en cache)

Sorties dans contributions/data/ (non versionnées) :
  changesets.json    métadonnées des changesets
  osc/<id>.osc       contenu de chaque changeset (cache)
  changesets.geojson emprise et statistiques de chaque changeset
  elements.geojson   objets touchés (chemins, relations, nœuds tagués)
"""
import json
import pathlib
import re
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from collections import Counter

UID = 12876655
API = "https://api.openstreetmap.org/api/0.6"
OVERPASS = "https://overpass.osm.simonpct.fr/api/interpreter"
DATA = pathlib.Path(__file__).resolve().parent.parent / "contributions" / "data"


def http(url, data=None):
    req = urllib.request.Request(url, data=data, headers={"User-Agent": "osm-contrib-collect/1.0"})
    for essai in range(5):
        try:
            with urllib.request.urlopen(req, timeout=600) as r:
                return r.read()
        except Exception:
            if essai == 4:
                raise
            time.sleep(5 * 2**essai)


def liste_changesets():
    vus, borne = {}, None
    while True:
        params = {"user": UID, "limit": 100}
        if borne:
            params["time"] = f"2005-01-01T00:00:00Z,{borne}"
        lot = json.loads(http(f"{API}/changesets.json?{urllib.parse.urlencode(params)}"))["changesets"]
        nouveaux = [c for c in lot if c["id"] not in vus]
        if not nouveaux:
            return sorted(vus.values(), key=lambda c: c["created_at"])
        vus.update((c["id"], c) for c in nouveaux)
        borne = min(c["created_at"] for c in lot)


def telecharge_osc(changesets):
    (DATA / "osc").mkdir(exist_ok=True)
    for i, c in enumerate(changesets, 1):
        f = DATA / "osc" / f"{c['id']}.osc"
        if f.exists() and not c["open"]:
            continue
        f.write_bytes(http(f"{API}/changeset/{c['id']}/download"))
        if i % 50 == 0:
            print(f"  {i}/{len(changesets)}", flush=True)
        time.sleep(0.2)


def lit_historique(changesets):
    """{(type, id): historique} et statistiques par changeset."""
    objets, stats = {}, {}
    for c in changesets:
        n = Counter()
        for bloc in ET.parse(DATA / "osc" / f"{c['id']}.osc").getroot():
            for e in bloc:
                action = bloc.tag  # create, modify, delete
                n[f"{action}_{e.tag}"] += 1
                o = objets.setdefault((e.tag, int(e.get("id"))), {"actions": [], "changesets": [], "tags": {}})
                o["actions"].append(action)
                o["changesets"].append(c["id"])
                o["date_debut"] = o.get("date_debut", e.get("timestamp"))
                o["date_fin"] = e.get("timestamp")
                o["version"] = int(e.get("version"))
                if action != "delete":
                    o["tags"] = {t.get("k"): t.get("v") for t in e.findall("tag")}
                if e.get("lat"):
                    o["point"] = [float(e.get("lon")), float(e.get("lat"))]
        stats[c["id"]] = n
    return objets, stats


def interroge(type_, ids):
    """Un lot par Overpass ; s'il est refusé, on le coupe en deux."""
    q = f"[out:json][timeout:90];{type_}(id:{','.join(map(str, ids))});out meta geom;"
    for essai in range(4):
        brut = http(OVERPASS, urllib.parse.urlencode({"data": q}).encode())
        try:
            rep = json.loads(brut)
            erreur = rep.get("remark")
        except json.JSONDecodeError:
            page = brut.decode(errors="replace").partition("ODbL.</p>")[2]
            erreur = re.sub(r"<[^>]+>|\s+", " ", page).strip()[:400] or "réponse vide"
        if not erreur:
            return rep["elements"]
        time.sleep(15 * (essai + 1))
    print(f"  Overpass : lot de {len(ids)} {type_} refusé : {erreur}", flush=True)
    if len(ids) < 100:
        raise RuntimeError(erreur)
    m = len(ids) // 2
    return interroge(type_, ids[:m]) + interroge(type_, ids[m:])


def etat_actuel(objets):
    """État actuel et géométrie, par lots, des chemins, relations et nœuds tagués non supprimés."""
    actuel = {}
    for type_ in ("node", "way", "relation"):
        ids = [i for (t, i), o in objets.items()
               if t == type_ and o["actions"][-1] != "delete" and (t != "node" or o["tags"])]
        for k in range(0, len(ids), 2000):
            for e in interroge(type_, ids[k:k + 2000]):
                actuel[e["type"], e["id"]] = e
    return actuel


def geometrie(e, o):
    if e is None:
        return {"type": "Point", "coordinates": o["point"]} if "point" in o else None
    if e["type"] == "node":
        return {"type": "Point", "coordinates": [e["lon"], e["lat"]]}

    def ligne(g):
        return [[p["lon"], p["lat"]] for p in g if p]

    if e["type"] == "way":
        c = ligne(e.get("geometry", []))
        return {"type": "LineString", "coordinates": c} if len(c) > 1 else None
    lignes = [ligne(m["geometry"]) for m in e.get("members", []) if m.get("geometry")]
    lignes = [l for l in lignes if len(l) > 1]
    return {"type": "MultiLineString", "coordinates": lignes} if lignes else None


def ecrit(nom, features):
    (DATA / nom).write_text(json.dumps({"type": "FeatureCollection", "features": features}, ensure_ascii=False))


def main():
    DATA.mkdir(exist_ok=True)
    changesets = liste_changesets()
    (DATA / "changesets.json").write_text(json.dumps(changesets, ensure_ascii=False, indent=1))
    print(f"{len(changesets)} changesets")
    telecharge_osc(changesets)
    objets, stats = lit_historique(changesets)
    print(f"{len(objets)} objets distincts touchés")
    actuel = etat_actuel(objets)

    feats = []
    for (t, i), o in objets.items():
        if t == "node" and not o["tags"]:
            continue
        e = actuel.get((t, i))
        supprime = o["actions"][-1] == "delete"
        feats.append({
            "type": "Feature",
            "geometry": geometrie(e, o),
            "properties": {
                "type": t,
                "id": i,
                "statut": "supprimé" if supprime else "créé" if "create" in o["actions"] else "modifié",
                "cree_par_moi": "create" in o["actions"],
                "dernier_editeur_moi": bool(e) and e.get("version") == o["version"],
                "nb_editions": len(o["actions"]),
                "changesets": sorted(set(o["changesets"])),
                "premiere": o["date_debut"],
                "derniere": o["date_fin"],
                "tags": e.get("tags", {}) if e else o["tags"],
            },
        })
    ecrit("elements.geojson", feats)

    cs = []
    for c in changesets:
        geom = None
        if "min_lon" in c:
            o, s, e, n = c["min_lon"], c["min_lat"], c["max_lon"], c["max_lat"]
            geom = {"type": "Polygon", "coordinates": [[[o, s], [e, s], [e, n], [o, n], [o, s]]]}
        cs.append({"type": "Feature", "geometry": geom, "properties": {
            "id": c["id"],
            "date": c["created_at"],
            "commentaire": c.get("tags", {}).get("comment", ""),
            "source": c.get("tags", {}).get("source", ""),
            "editeur": c.get("tags", {}).get("created_by", ""),
            "changements": c["changes_count"],
            **stats[c["id"]],
        }})
    ecrit("changesets.geojson", cs)

    print("statuts :", dict(Counter(f["properties"]["statut"] for f in feats)))
    print("sans géométrie :", sum(f["geometry"] is None for f in feats))


if __name__ == "__main__":
    main()
