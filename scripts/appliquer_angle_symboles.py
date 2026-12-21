import os, sys
from qgis.core import *
QgsApplication.setPrefixPath(os.environ['QGIS_PREFIX_PATH'], True); app=QgsApplication([],False); app.initQgis()
p=QgsProject.instance(); path=sys.argv[1]
assert p.read(path), "lecture impossible"
n=0
for l in p.mapLayers().values():
    if l.name()!='road_marking_node' or not hasattr(l.renderer(),'rootRule'): continue
    for r in l.renderer().rootRule().descendants():
        f=r.filterExpression() or ''
        if r.symbol() and "'bicycle'" in f and "'wheelchair'" in f:
            for sl in r.symbol().symbolLayers():
                a=sl.dataDefinedProperties().property(QgsSymbolLayer.Property.Angle)
                if a and a.isActive() and a.asExpression()=='"direction" + 180':
                    sl.setDataDefinedProperty(QgsSymbolLayer.Property.Angle, QgsProperty.fromExpression('"direction"')); n+=1
print("modifiés:", n)
assert p.write(path) if n else True
print("écrit" if n else "rien à faire")
