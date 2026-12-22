#!/usr/bin/env python3
"""Outils pour le rendu incrémental des tuiles.

  tuiles_outils.py vers-dossier ARCHIVE.pmtiles DOSSIER
      écrit toutes les tuiles d'un PMTiles en DOSSIER/z/x/y.webp (la référence du rendu précédent)
  tuiles_outils.py garder-changees DOSSIER_RENDU DOSSIER_REFERENCE
      supprime de DOSSIER_RENDU les tuiles identiques (pixel pour pixel) à celles de la référence
      (repris de update/update.py de la Straßenraumkarte, Apache-2.0)
  tuiles_outils.py restreindre DOSSIER LISTE.txt
      supprime de DOSSIER les tuiles qui ne sont pas dans LISTE.txt (z/x/y par ligne) : les métatuiles
      débordent de la commune, on ne garde que les tuiles voulues
"""
import sys
from pathlib import Path


def vers_dossier(archive: str, dossier: str) -> None:
    from pmtiles.reader import MmapSource, all_tiles
    n = 0
    with open(archive, "rb") as f:
        for (z, x, y), data in all_tiles(MmapSource(f)):
            p = Path(dossier) / str(z) / str(x) / f"{y}.webp"
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
            n += 1
    print(f"{n} tuiles lues dans {archive}")


def garder_changees(rendu: str, reference: str) -> None:
    from PIL import Image, ImageChops
    staging, ref_dir = Path(rendu), Path(reference)
    tuiles = [p for p in staging.rglob("*.webp")]
    identiques = 0
    for tuile in tuiles:
        ref = ref_dir / tuile.relative_to(staging)
        if not ref.is_file():
            continue
        pareil = tuile.read_bytes() == ref.read_bytes()
        if not pareil:
            try:
                with Image.open(tuile) as a, Image.open(ref) as b:
                    a, b = a.convert("RGBA"), b.convert("RGBA")
                    pareil = a.size == b.size and ImageChops.difference(a, b).getbbox(alpha_only=False) is None
            except OSError:
                pareil = False
        if pareil:
            tuile.unlink()
            identiques += 1
    print(f"{len(tuiles)} tuiles rendues : {len(tuiles) - identiques} différentes de la référence, {identiques} identiques")


def restreindre(dossier: str, liste: str) -> None:
    voulues = {l.strip() for l in open(liste) if l.strip()}
    base, supprimees = Path(dossier), 0
    for p in list(base.rglob("*.webp")):
        if p.relative_to(base).with_suffix("").as_posix() not in voulues:
            p.unlink()
            supprimees += 1
    print(f"{supprimees} tuiles hors liste supprimées de {dossier}")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "vers-dossier":
        vers_dossier(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 4 and sys.argv[1] == "garder-changees":
        garder_changees(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 4 and sys.argv[1] == "restreindre":
        restreindre(sys.argv[2], sys.argv[3])
    else:
        sys.exit(__doc__)
