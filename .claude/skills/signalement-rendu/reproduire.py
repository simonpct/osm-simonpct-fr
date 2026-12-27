#!/usr/bin/env python3
"""Reproduit en local un signalement de rendu (issue GitHub « signalement »).

  reproduire.py preparer [N]          issue N (défaut : la dernière ouverte), captures, données Overpass, conteneur
  reproduire.py rendre N NOM [--ref REV]   pipeline + rendu de l'emprise -> NOM.jpg
                                      (code de travail, ou celui de la révision REV, ex. HEAD pour « avant »)
  reproduire.py psql N "SQL"          requête dans la base du conteneur
  reproduire.py arreter N             supprime le conteneur

Tout est écrit dans --travail (défaut : $TMPDIR/signalements/N), jamais dans le dépôt ni dans la base locale.
"""
import argparse
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

DEPOT = Path(__file__).resolve().parents[3]
OVERPASS = "https://overpass.osm.simonpct.fr/api/interpreter"
CAPTURES = "https://tuiles.osm.simonpct.fr/signalements/"
AGENT = "osm-simonpct-fr-signalement"
MARGE = 0.004   # degrés autour de l'emprise, comme scripts/nancy.sh autour de la commune

# exécuté DANS le conteneur : assemble les tuiles et recadre sur l'emprise exacte
ASSEMBLER = r'''
import glob, json, math, sys
from PIL import Image
e = json.load(open("/work/emprise.json")); z = e["zoom"]; w, s, est, n = e["bbox"]
def px(lon, lat):
    k = 2 ** z
    return (lon + 180) / 360 * k, (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * k
(x0, y0), (x1, y1) = px(w, n), px(est, s)
fichiers = glob.glob(f"/work/tiles/{z}/*/*.webp")
t = Image.open(fichiers[0]).size[0]
im = Image.new("RGB", ((int(x1) - int(x0) + 1) * t, (int(y1) - int(y0) + 1) * t), "#ededed")
for f in fichiers:
    x, y = int(f.split("/")[-2]), int(f.split("/")[-1].split(".")[0])
    tuile = Image.open(f).convert("RGBA")
    im.paste(tuile, ((x - int(x0)) * t, (y - int(y0)) * t), tuile)
im = im.crop(tuple(round(v * t) for v in (x0 - int(x0), y0 - int(y0), x1 - int(x0), y1 - int(y0))))
largeur = e.get("largeur") or im.width
im.resize((largeur, round(largeur * im.height / im.width)), Image.LANCZOS).save(f"/work/{sys.argv[1]}.jpg", quality=92)
'''


def run(*cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)


def sortie(*cmd):
    return run(*cmd, capture_output=True, text=True, cwd=DEPOT).stdout


def conteneur(n):
    return f"srk-signalement-{n}"


def telecharger(url, cible, data=None):
    requete = urllib.request.Request(url, data=data, headers={"User-Agent": AGENT})
    with urllib.request.urlopen(requete, timeout=200) as r:
        cible.write_bytes(r.read())


def tuiles(bbox, z):
    w, s, e, n = bbox
    k = 2 ** z
    x = lambda lon: int((lon + 180) / 360 * k)
    y = lambda lat: int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * k)
    return [f"{z}/{i}/{j}" for i in range(x(w), x(e) + 1) for j in range(y(n), y(s) + 1)]


def preparer(a):
    if a.numero is None:
        liste = json.loads(sortie("gh", "issue", "list", "--label", "signalement", "--state", "open",
                                  "--limit", "1", "--json", "number"))
        if not liste:
            sys.exit("aucun signalement ouvert")
        a.numero = liste[0]["number"]
    issue = json.loads(sortie("gh", "issue", "view", str(a.numero), "--json", "number,title,body"))
    corps = issue["body"]
    # issue publique : on n'en tire que des nombres et des images de notre propre domaine
    nombre = r"(-?\d+(?:\.\d+)?)"
    m = re.search(r"\*\*Emprise\*\*[^`]*`" + ",".join([nombre] * 4) + "`", corps)
    if not m:
        sys.exit("emprise introuvable dans l'issue")
    bbox = [float(v) for v in m.groups()]
    w, s, e, n = bbox
    if not (-180 < w < e < 180 and -85 < s < n < 85 and e - w < 0.02 and n - s < 0.02):
        sys.exit(f"emprise invalide ou trop grande : {bbox}")

    d = travail(a)
    (d / "repo").mkdir(parents=True, exist_ok=True)
    print(corps)
    for nom in ("rendu", "ortho"):
        url = re.search(re.escape(CAPTURES) + r"[\w-]+/" + nom + r"\.jpg", corps)
        if url:
            telecharger(url.group(0), d / f"{nom}.jpg")

    boite = [w - MARGE, s - MARGE, e + MARGE, n + MARGE]
    box = "%.6f,%.6f,%.6f,%.6f" % (boite[1] - 0.002, boite[0] - 0.002, boite[3] + 0.002, boite[2] + 0.002)
    requete = (f"[out:xml][timeout:120];/* {int(time.time())} */(node({box});way({box});)->.a;"
               "rel(bw.a)[type=multipolygon]->.r;(.a;.r;>>;)->.full;"
               "rel(bn.a)[type=route][route~'^(bus|trolleybus)$']->.t1;"
               "rel(bw.a)[type=route][route~'^(bus|trolleybus)$']->.t2;(.full;.t1;.t2;);out meta;")
    telecharger(OVERPASS, d / "source.osm", urllib.parse.urlencode({"data": requete}).encode())
    brut = (d / "source.osm").read_text(encoding="utf-8")
    if "<node " not in brut:
        sys.exit(f"Overpass n'a renvoyé aucune donnée, voir {d / 'source.osm'}")
    run("osmium", "sort", str(d / "source.osm"), "-o", str(d / "source.osm.pbf"), "--overwrite")
    (d / "osm_timestamp").write_text(re.search(r'osm_base="([^"]+)"', brut).group(1) + "\n")
    (d / "commune.txt").write_text("BBOX=%.6f,%.6f,%.6f,%.6f\n" % tuple(boite))

    zoom = next(z for z in (20, 19, 18) if len(tuiles(bbox, z)) <= 400)
    (d / "tuiles.txt").write_text("\n".join(tuiles(bbox, zoom)) + "\n")
    largeur = None
    if (d / "rendu.jpg").exists():   # même largeur que la capture, pour comparer pixel à pixel
        infos = subprocess.run(["sips", "-g", "pixelWidth", str(d / "rendu.jpg")], capture_output=True, text=True) \
            if shutil.which("sips") else None
        trouve = infos and re.search(r"pixelWidth: (\d+)", infos.stdout)
        largeur = int(trouve.group(1)) if trouve else 1600
    (d / "emprise.json").write_text(json.dumps({"bbox": bbox, "zoom": zoom, "largeur": largeur}))
    (d / "assembler.py").write_text(ASSEMBLER)

    images = [i for i in ("osm-nancy", "osm-nancy-profil")
              if subprocess.run(["docker", "image", "inspect", i], capture_output=True).returncode == 0]
    if not images:
        run("docker", "build", "--platform", "linux/amd64", "-t", "osm-nancy", str(DEPOT / "docker"))
        images = ["osm-nancy"]
    subprocess.run(["docker", "rm", "-f", conteneur(a.numero)], capture_output=True)
    run("docker", "run", "-d", "--platform", "linux/amd64", "--name", conteneur(a.numero), "--shm-size=1g",
        "-v", f"{d / 'repo'}:/repo", "-v", f"{d}:/work", "--entrypoint", "sleep", images[0], "infinity",
        capture_output=True)
    print(f"\nprêt : issue #{a.numero}, données OSM du {(d / 'osm_timestamp').read_text().strip()}, dossier {d}")


def copier_code(d, ref):
    repo = d / "repo"
    for enfant in repo.iterdir():   # le dossier lui-même est monté dans le conteneur : on le vide seulement
        shutil.rmtree(enfant) if enfant.is_dir() and not enfant.is_symlink() else enfant.unlink()
    if ref:
        archive = subprocess.Popen(["git", "archive", ref], cwd=DEPOT, stdout=subprocess.PIPE)
        run("tar", "-x", "-C", str(repo), stdin=archive.stdout)
        if archive.wait():
            sys.exit(f"révision inconnue : {ref}")
        return
    for nom in sortie("git", "ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0"):
        if nom and not nom.startswith(".claude/") and (DEPOT / nom).is_file():
            (repo / nom).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(DEPOT / nom, repo / nom)


def rendre(a):
    d = travail(a)
    if not re.fullmatch(r"[\w-]+", a.nom) or a.nom in ("rendu", "ortho"):
        sys.exit("nom d'image invalide (rendu et ortho sont les captures de l'issue)")
    copier_code(d, a.ref)
    e = json.loads((d / "emprise.json").read_text())
    bbox = ",".join(str(v) for v in e["bbox"])
    script = f"""set -e
export QT_QPA_PLATFORM=offscreen
bash /repo/scripts/nancy.sh sql
python3 /repo/scripts/personnaliser.py /repo/pipeline/style/strassenraumkarte.qgz /repo/pipeline/style/nancy.qgz
rm -rf /work/tiles
bash /repo/pipeline/render/render_tiles.sh --project /repo/pipeline/style/nancy.qgz --bbox {bbox} \
  --zmin {e['zoom']} --zmax {e['zoom']} --tile-list /work/tuiles.txt --jobs 1 --out /work/tiles
python3 /work/assembler.py {a.nom}
"""
    journal = d / f"{a.nom}.log"
    with journal.open("w") as f:
        r = subprocess.run(["docker", "exec", conteneur(a.numero), "bash", "-c", script], stdout=f, stderr=f)
    if r.returncode:
        print(journal.read_text()[-4000:])
        sys.exit(f"échec, journal : {journal}")
    print(d / f"{a.nom}.jpg")


def psql(a):
    run("docker", "exec", conteneur(a.numero), "psql", "-U", "postgres", "-h", "localhost", "-p", "5433",
        "-d", "strassenraumkarte", "-c", a.sql)


def arreter(a):
    run("docker", "rm", "-f", conteneur(a.numero))


def travail(a):
    return Path(a.travail or Path(tempfile.gettempdir()) / "signalements" / str(a.numero)).resolve()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--travail", help="dossier de travail")
    s = p.add_subparsers(required=True)
    for nom, fonction, args in (("preparer", preparer, []), ("rendre", rendre, ["nom"]),
                                ("psql", psql, ["sql"]), ("arreter", arreter, [])):
        c = s.add_parser(nom)
        c.add_argument("numero", type=int, nargs="?" if nom == "preparer" else None)
        for arg in args:
            c.add_argument(arg)
        if nom == "rendre":
            c.add_argument("--ref")
        c.set_defaults(fonction=fonction)
    a = p.parse_args()
    a.fonction(a)


if __name__ == "__main__":
    main()
