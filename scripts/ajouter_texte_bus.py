"""Ajoute les inscriptions peintes (table road_marking_text) au projet ouvert dans QGIS.

À exécuter dans la console Python de QGIS. Relançable : les anciennes couches sont remplacées.
"""
from qgis.core import (
    Qgis, QgsDataSourceUri, QgsFontMarkerSymbolLayer, QgsMarkerSymbol, QgsProject, QgsProperty,
    QgsSingleSymbolRenderer, QgsSymbolLayer, QgsVectorLayer,
)
from qgis.PyQt.QtGui import QColor

NAME = "road_marking_text"
FILTERS = {
    "layer >= 3": '"layer" >= 3', "layer = 2": '"layer" = 2', "layer = 1": '"layer" = 1',
    "layer = 0": '"layer" = 0 OR "layer" IS NULL', "layer = -1": '"layer" = -1', "layer <= -2": '"layer" <= -2',
}

project = QgsProject.instance()
layered = project.layerTreeRoot().findGroup("map (layered)")
# connexion reprise d'une couche existante (même base, même port)
base = QgsDataSourceUri(next(
    l for l in project.mapLayers().values() if l.name() == "road_marking_node").source())

for old_name in (NAME, "bus_lane_text"):
    for old in project.mapLayersByName(old_name):
        project.removeMapLayer(old.id())

for group_name, sql in FILTERS.items():
    uri = QgsDataSourceUri()
    uri.setConnection(base.host(), base.port(), base.database(), base.username(), "")
    uri.setDataSource("public", "road_marking_text", "geom", sql, "tid")
    uri.setWkbType(Qgis.WkbType.Point)
    uri.setSrid("3857")
    layer = QgsVectorLayer(uri.uri(False), NAME, "postgres")
    if not layer.isValid():
        raise RuntimeError(f"couche invalide : {group_name}")

    text = QgsFontMarkerSymbolLayer("Arial", "B", 1.2, QColor(255, 255, 255, 200))
    text.setFontStyle("Bold")
    text.setSizeUnit(Qgis.RenderUnit.MapUnits)
    for prop, expression in (
        (QgsSymbolLayer.Property.Character, '"inscription"'),
        (QgsSymbolLayer.Property.Size, "1.2 * @mercator_scale"),
        (QgsSymbolLayer.Property.Angle, '"angle"'),
    ):
        text.setDataDefinedProperty(prop, QgsProperty.fromExpression(expression))
    layer.setRenderer(QgsSingleSymbolRenderer(QgsMarkerSymbol([text])))

    project.addMapLayer(layer, False)
    layered.findGroup(group_name).findGroup("highway").insertLayer(0, layer)

print("inscriptions ajoutées")
