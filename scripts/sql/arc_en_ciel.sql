-- Arc-en-ciel : colour=rainbow n'est pas une couleur lisible par le style (repli en vert uni).
-- Variable : bancs = tableau des identifiants des nœuds colour=rainbow, ex. {1,2}.

-- Bancs : la table n'a pas la couleur, on la note dans la sous-classe (symbole choisi par personnaliser.py)
UPDATE feature_node SET subclass = concat_ws(';', subclass, 'rainbow')
WHERE class = 'bench' AND osm_type = 'N' AND osm_id = ANY(:'bancs'::bigint[]);

-- Voies peintes : la surface colorée est remplacée par six bandes dans le sens de la voie (1 m au total,
-- au centre, comme la peinture réelle ; OSM ne donne pas la largeur), rouge au nord.
-- Chaque tronçon est orienté d'ouest en est pour que les couleurs se suivent d'un chemin OSM au suivant.
BEGIN;
CREATE TEMP TABLE _arc AS
SELECT * FROM road_marking_polygon
WHERE source = 'lane_colour' AND road_marking = 'surface_colour' AND colour = 'rainbow';

DELETE FROM road_marking_polygon
WHERE source = 'lane_colour' AND road_marking = 'surface_colour' AND colour = 'rainbow';

INSERT INTO road_marking_polygon
    (source, road_marking, osm_type, osm_id, width, colour, type, class, layer, geom, tid)
SELECT a.source, a.road_marking, a.osm_type, a.osm_id, 1.0 / 6, bande.colour, a.type, a.class, a.layer, part.geom,
       (SELECT COALESCE(max(tid), 0) FROM road_marking_polygon)
       + row_number() OVER (ORDER BY a.osm_id, bande.rang, part.geom)
FROM (SELECT DISTINCT osm_id, layer, source, road_marking, osm_type, width, type, class FROM _arc) a
JOIN lanes_clipped l ON l.osm_id = a.osm_id AND l.colour = 'rainbow' AND l.width = a.width
    AND l.layer IS NOT DISTINCT FROM a.layer
CROSS JOIN LATERAL (
    SELECT CASE WHEN ST_X(ST_StartPoint(l.geom)) > ST_X(ST_EndPoint(l.geom))
                THEN ST_Reverse(l.geom) ELSE l.geom END AS geom
) ligne
-- rang : de la gauche vers la droite de la ligne
CROSS JOIN (VALUES (0, '#e40303'), (1, '#ff8c00'), (2, '#ffed00'),
                   (3, '#008026'), (4, '#004dff'), (5, '#750787')) AS bande(rang, colour)
-- découpée dans la surface d'origine : bords et interruptions (passages piétons) conservés
CROSS JOIN LATERAL ST_Dump(ST_CollectionExtract(ST_Intersection(
    ST_Buffer(
        ST_OffsetCurve(ligne.geom, metres((2.5 - bande.rang) / 6)),
        metres(1.0 / 12), 'endcap=flat join=round'),
    (SELECT ST_Union(o.geom) FROM _arc o WHERE o.osm_id = a.osm_id)), 3)) AS part
WHERE ST_Area(part.geom) > 0.01;
COMMIT;
