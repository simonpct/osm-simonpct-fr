"""Applique les personnalisations de Nancy au projet QGIS d'amont (Straßenraumkarte), qui reste intact.

Usage : personnaliser.py pipeline/style/strassenraumkarte.qgz pipeline/style/nancy.qgz
La sortie doit rester à côté de l'entrée (symboles en @project_folder). PostGIS doit être préparée.
Toute retouche du style se fait ici ; une couche ou une règle introuvable arrête le script.
Les symboles sont dans scripts/style/nancy-symboles.xml.
"""
import itertools
import os
import re
import sys

from qgis.core import (
    Qgis, QgsApplication, QgsDataSourceUri, QgsFontMarkerSymbolLayer, QgsMarkerSymbol, QgsProject,
    QgsProperty, QgsReadWriteContext, QgsSingleSymbolRenderer, QgsSvgMarkerSymbolLayer, QgsSymbolLayer,
    QgsSymbolLayerUtils, QgsVectorLayer,
)
from qgis.PyQt.QtGui import QColor
from qgis.PyQt.QtXml import QDomDocument

SYMBOLES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "style", "nancy-symboles.xml")
NIVEAUX = {
    "layer >= 3": '"layer" >= 3', "layer = 2": '"layer" = 2', "layer = 1": '"layer" = 1',
    "layer = 0": '"layer" = 0 OR "layer" IS NULL', "layer = -1": '"layer" = -1', "layer <= -2": '"layer" <= -2',
}


def charger_symboles():
    doc = QDomDocument()
    with open(SYMBOLES, encoding="utf-8") as f:
        doc.setContent(f.read())
    symboles = {}
    e = doc.documentElement().firstChildElement("symbol")
    while not e.isNull():
        symboles[e.attribute("name")] = QgsSymbolLayerUtils.loadSymbol(e, QgsReadWriteContext())
        e = e.nextSiblingElement("symbol")
    return symboles


def couches(project, nom):
    trouvees = project.mapLayersByName(nom)
    if not trouvees:
        sys.exit(f"ERREUR : couche « {nom} » introuvable (renommée en amont ?)")
    return trouvees


def regle(couche, libelle):
    for r in couche.renderer().rootRule().descendants():
        if r.label() == libelle:
            return r
    sys.exit(f"ERREUR : règle « {libelle} » introuvable dans « {couche.name()} » (modifiée en amont ?)")


def symbole_de_regle(project, couche, libelle, symbole):
    for c in couches(project, couche):
        regle(c, libelle).setSymbol(symbole.clone())


def symbole_de_couche(project, couche, symbole):
    for c in couches(project, couche):
        c.renderer().setSymbol(symbole.clone())


def mobilier(project, s):
    nom = "feature_node (middleground)"
    symbole_de_regle(project, nom, "bicycle/two wheeled parking (symbol)", s["poteaux_velo"])
    symbole_de_regle(project, nom, "waste_basket", s["corbeille"])
    for c in couches(project, nom):
        # les distributeurs de titres de transport et les valideurs ont leurs propres icônes
        base = regle(c, "vending_machine")
        base.setSymbol(s["distributeur"].clone())
        base.setFilterExpression(
            '"class" = \'vending_machine\' AND coalesce("subclass",\'\') <> \'public_transport_tickets\'')
        for libelle, filtre, cle in (
            ("ticket_validator", '"class" = \'ticket_validator\'', "valideur"),
            ("ticket_machine (public transport)",
             '"class" = \'vending_machine\' AND "subclass" = \'public_transport_tickets\'', "distributeur_tickets"),
        ):
            nouvelle = base.clone()   # mêmes échelles que la règle des distributeurs
            nouvelle.setSymbol(s[cle].clone())
            nouvelle.setFilterExpression(filtre)
            nouvelle.setLabel(libelle)
            base.parent().appendChild(nouvelle)


def arceaux(project):
    """Arceaux vélo posés un à un par scripts/sql/arceaux.sql (class = bicycle_stand)."""
    dessin = os.path.join(os.path.dirname(SYMBOLES), "arceau.svg")
    for c in couches(project, "feature_node (middleground)"):
        base = regle(c, "waste_basket")
        calque = QgsSvgMarkerSymbolLayer(dessin, 1)
        calque.setSizeUnit(Qgis.RenderUnit.MapUnits)
        calque.setDataDefinedProperty(QgsSymbolLayer.Property.Size, QgsProperty.fromExpression("@mercator_scale"))
        calque.setDataDefinedProperty(QgsSymbolLayer.Property.Angle, QgsProperty.fromExpression('"direction"'))
        nouvelle = base.clone()
        nouvelle.setSymbol(QgsMarkerSymbol([calque]))
        nouvelle.setFilterExpression('"class" = \'bicycle_stand\'')
        nouvelle.setLabel("bicycle_stand")
        base.parent().appendChild(nouvelle)


def bancs_arc_en_ciel(project):
    """Bancs colour=rainbow (sous-classe posée par scripts/sql/arc_en_ciel.sql) : même symbole en plus grand, lattes colorées."""
    dossier = os.path.dirname(SYMBOLES).replace("'", "''")
    for c in couches(project, "feature_node (middleground)"):
        symbole = regle(c, "bench").symbol().clone()
        for calque in symbole.symbolLayers():
            nom = calque.dataDefinedProperties().property(QgsSymbolLayer.Property.Name).expressionString()
            calque.setDataDefinedProperty(QgsSymbolLayer.Property.Name, QgsProperty.fromExpression(
                f"""if("subclass" ~ 'rainbow', '{dossier}/banc_arc_en_ciel'
                 || if("subclass" ~ 'backrest_no', '_sans_dossier', '') || '.svg', {nom})"""))
            # une fois et demie plus grand : à la taille normale, les six rayures ne se distinguent pas
            taille = calque.dataDefinedProperties().property(QgsSymbolLayer.Property.Size).expressionString()
            calque.setDataDefinedProperty(QgsSymbolLayer.Property.Size, QgsProperty.fromExpression(
                f"""if("subclass" ~ 'rainbow', 1.5, 1) * ({taille})"""))
        regle(c, "bench").setSymbol(symbole)


def composer_fleche(parties, amont):
    """SVG superposant les flèches d'amont `parties`, alignées sur l'axe de la hampe (milieu de la viewBox)."""
    calques, boite = [], None
    for partie in parties:
        with open(os.path.join(amont, partie + ".svg"), encoding="utf-8") as f:
            texte = f.read()
        x, y, largeur, hauteur = map(float, re.search(r'viewBox="([^"]+)"', texte).group(1).split())
        boite = boite or (x, y, largeur, hauteur)
        contenu = texte[texte.index(">", texte.index("<svg")) + 1:texte.rindex("</svg>")]
        calques.append(f'<g transform="translate({boite[0] + boite[2] / 2 - x - largeur / 2:g},0)">{contenu}</g>')
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="150" height="500" viewBox="%g %g %g %g">\n' % boite
            + "\n".join(calques) + "\n</svg>\n")


def fleches(project, sortie):
    """Flèches de voie dont l'amont n'a pas le symbole (QGIS dessinerait un « ? »).

    Toute combinaison présente dans la base est composée à partir des flèches simples ;
    un dessin fait à la main dans scripts/style/fleches/ passe avant.
    """
    base = os.path.dirname(os.path.abspath(sortie))
    amont = os.path.join(base, "symbols", "traffic_signs", "arrows")
    dossier = os.path.join(base, "nancy_fleches")
    os.makedirs(dossier, exist_ok=True)
    a_la_main = os.path.join(os.path.dirname(SYMBOLES), "fleches")
    couches_fleches = couches(project, "road_marking_node")
    valeurs = set()
    for c in couches_fleches:
        valeurs |= {v for v in c.uniqueValues(c.fields().indexOf("arrow")) if isinstance(v, str)}
    ajoutees = {}
    for valeur in sorted(valeurs):
        if os.path.exists(os.path.join(amont, valeur + ".svg")):
            continue
        dessin = os.path.join(a_la_main, valeur + ".svg")
        if not os.path.exists(dessin):
            parties = list(dict.fromkeys(p for p in valeur.split(";") if p not in ("", "none")))
            # combinée à une autre direction, une flèche de rabattement se dessine comme une flèche « slight »
            if len(parties) > 1:
                parties = list(dict.fromkeys(p.replace("merge_to_", "slight_") for p in parties))
            if not parties or not all(os.path.exists(os.path.join(amont, p + ".svg")) for p in parties):
                print(f"ATTENTION : pas de symbole pour la flèche « {valeur} »")
                continue
            # un dessin d'amont pour les mêmes directions, dans un ordre ou l'autre, vaut mieux qu'une superposition
            existants = [os.path.join(d, ";".join(o) + ".svg")
                         for o in itertools.permutations(parties) for d in (amont, a_la_main)]
            dessin = next((c for c in existants if os.path.exists(c)), None)
            if dessin is None:
                dessin = os.path.join(dossier, valeur + ".svg")
                with open(dessin, "w", encoding="utf-8") as f:
                    f.write(composer_fleche(parties, amont))
        ajoutees[valeur] = dessin
    if not ajoutees:
        return
    cas = " ".join("WHEN \"arrow\" = '{}' THEN '{}'".format(v.replace("'", "''"), d.replace("'", "''"))
                   for v, d in ajoutees.items())
    for c in couches_fleches:
        symbole = regle(c, "arrow").symbol().clone()
        for calque in symbole.symbolLayers():
            nom = calque.dataDefinedProperties().property(QgsSymbolLayer.Property.Name).expressionString()
            calque.setDataDefinedProperty(QgsSymbolLayer.Property.Name, QgsProperty.fromExpression(
                f"CASE {cas} ELSE {nom} END"))
        regle(c, "arrow").setSymbol(symbole)


def revetements_et_quais(project, s):
    for libelle in ("cycleway", "footway", "road", "road_calmed", "service", "sidewalk", "track"):
        symbole_de_regle(project, "highway_area colour", libelle, s[f"sol_{libelle}"])
    symbole_de_regle(project, "feature_polygon (background)", "mobility_hub (area)", s["velostan_surface"])
    symbole_de_regle(project, "feature_polygon (background)", "mobility_hub (symbol)", s["velostan_symbole"])
    symbole_de_couche(project, "bus stop platform (way)", s["arret_quai"])
    symbole_de_couche(project, "platform tactile paving", s["quai_tactile"])
    symbole_de_couche(project, "tactile_paving", s["tactile"])


def retraits(project):
    for c in couches(project, "entrance"):
        r = regle(c, "generic entrance")
        r.parent().removeChild(r)
    for c in couches(project, "highway_oneway"):
        project.layerTreeRoot().findLayer(c.id()).setItemVisibilityChecked(False)
    project.removeMapLayers([c.id() for c in couches(project, "bus stop sign")])


def inscriptions_au_sol(project):
    """Couches des inscriptions peintes (table road_marking_text), une par niveau."""
    carte = project.layerTreeRoot().findGroup("map (layered)")
    base = QgsDataSourceUri(couches(project, "road_marking_node")[0].source())
    for groupe, sql in NIVEAUX.items():
        uri = QgsDataSourceUri()
        uri.setConnection(base.host(), base.port(), base.database(), base.username(), "")
        uri.setDataSource("public", "road_marking_text", "geom", sql, "tid")
        uri.setWkbType(Qgis.WkbType.Point)
        uri.setSrid("3857")
        couche = QgsVectorLayer(uri.uri(False), "road_marking_text", "postgres")
        if not couche.isValid():
            sys.exit(f"ERREUR : table road_marking_text illisible ({groupe})")
        texte = QgsFontMarkerSymbolLayer("Arial", "B", 1.2, QColor(255, 255, 255, 200))
        texte.setFontStyle("Bold")
        texte.setSizeUnit(Qgis.RenderUnit.MapUnits)
        for prop, expression in (
            (QgsSymbolLayer.Property.Character, '"inscription"'),
            (QgsSymbolLayer.Property.Size, "1.2 * @mercator_scale"),
            (QgsSymbolLayer.Property.Angle, '"angle"'),
        ):
            texte.setDataDefinedProperty(prop, QgsProperty.fromExpression(expression))
        couche.setRenderer(QgsSingleSymbolRenderer(QgsMarkerSymbol([texte])))
        niveau = carte and carte.findGroup(groupe)
        voirie = niveau and niveau.findGroup("highway")
        if voirie is None:
            sys.exit(f"ERREUR : groupe « map (layered)/{groupe}/highway » introuvable")
        project.addMapLayer(couche, False)
        voirie.insertLayer(0, couche)


def main(entree, sortie):
    app = QgsApplication([], False)
    app.initQgis()
    project = QgsProject.instance()
    if not project.read(entree):
        sys.exit(f"ERREUR : lecture de {entree} impossible")
    symboles = charger_symboles()
    mobilier(project, symboles)
    arceaux(project)
    bancs_arc_en_ciel(project)
    fleches(project, sortie)
    revetements_et_quais(project, symboles)
    retraits(project)
    inscriptions_au_sol(project)
    if not project.write(sortie):
        sys.exit(f"ERREUR : écriture de {sortie} impossible")
    print(f"projet Nancy écrit : {sortie}")


if __name__ == "__main__":
    main(*sys.argv[1:3])
