-- Bordures des îlots (area:highway=traffic_island).
--
-- Le pipeline d'amont découpe les îlots dans la chaussée puis oublie leur polygone : sans barrier=kerb
-- cartographié autour, il ne reste qu'un vide sans contour. Ce script ajoute leur contour à barrier_way
-- comme une bordure ordinaire (même style, avec ombre).
--
-- À lancer après la préparation d'amont. :fichier = polygones en GeoJSON, un par ligne
-- (osmium export -f geojsonseq -a type,id).

CREATE TEMP TABLE _ilot (ligne text);
\set copie '\\copy _ilot from ' :'fichier' ' with (format csv, delimiter e''\\x02'', quote e''\\x01'')'
:copie

WITH objets AS (
    SELECT ligne::jsonb AS j FROM _ilot
),
polygones AS (
    SELECT CASE j->'properties'->>'@type' WHEN 'relation' THEN 'R' ELSE 'W' END AS osm_type,
           (j->'properties'->>'@id')::bigint AS osm_id,
           substring(j->'properties'->>'layer' FROM '^-?[0-9]{1,2}$')::int AS layer,
           (ST_Dump(ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON(j->'geometry'), 4326), 3857))).geom AS geom
    FROM objets
),
contours AS (
    SELECT p.osm_type, p.osm_id, p.layer, ST_ExteriorRing(p.geom) AS geom
    FROM polygones p
    -- déjà cartographié comme bordure : rien à ajouter
    WHERE NOT EXISTS (SELECT 1 FROM barrier_way b WHERE b.osm_type = p.osm_type AND b.osm_id = p.osm_id)
),
fin AS (SELECT COALESCE(max(tid), 0) AS tid FROM barrier_way)
INSERT INTO barrier_way (osm_type, osm_id, barrier, layer, geom, tid)
SELECT c.osm_type, c.osm_id, 'kerb', c.layer, c.geom,
       fin.tid + row_number() OVER (ORDER BY c.osm_type, c.osm_id)
FROM contours c CROSS JOIN fin;

-- Chaussée sous les zones interdites peintes (road_marking=restriction).
--
-- La peinture est sur l'enrobé, mais la pointe d'un îlot n'est souvent couverte par aucune aire
-- area:highway : le marquage blanc se dessine alors sur le fond clair. La partie non couverte reçoit
-- le revêtement de l'aire de chaussée voisine (la plus longue limite commune).

WITH marquages AS (
    SELECT osm_type, osm_id, COALESCE(layer, 0) AS niveau, ST_MakeValid(geom) AS geom
    FROM road_marking_polygon
    WHERE road_marking = 'restriction' AND source = 'osm_feature'
),
voisines AS (
    SELECT DISTINCT ON (m.osm_type, m.osm_id) m.osm_type, m.osm_id, m.geom, h.tid AS modele
    FROM marquages m
    JOIN highway_area h
      ON h.type IN ('road', 'motorway')
     AND COALESCE(h.layer, 0) = m.niveau
     AND ST_DWithin(h.geom, m.geom, 0.05)
    ORDER BY m.osm_type, m.osm_id,
             ST_Length(ST_Intersection(ST_Boundary(h.geom), ST_Buffer(m.geom, 0.05))) DESC, h.tid
),
manques AS (
    SELECT v.osm_type, v.osm_id, v.modele,
           (ST_Dump(ST_CollectionExtract(ST_Difference(
               v.geom,
               COALESCE((SELECT ST_Union(h.geom) FROM highway_area h
                         WHERE h.geom && v.geom AND ST_Intersects(h.geom, v.geom)
                           AND COALESCE(h.layer, 0) = COALESCE((SELECT layer FROM highway_area WHERE tid = v.modele), 0)),
                        ST_GeomFromText('POLYGON EMPTY', 3857))
           ), 3))).geom AS geom
    FROM voisines v
),
fin AS (SELECT max(tid) AS tid FROM highway_area)
INSERT INTO highway_area (osm_type, osm_id, source, "area:highway", surface, "surface:colour", "sett:length",
                          type, class, hierarchy, layer, geom, tid)
SELECT m.osm_type, m.osm_id, h.source, h."area:highway", h.surface, h."surface:colour", h."sett:length",
       h.type, h.class, h.hierarchy, h.layer, m.geom,
       fin.tid + row_number() OVER (ORDER BY m.osm_type, m.osm_id, ST_AsBinary(m.geom))
FROM manques m
JOIN highway_area h ON h.tid = m.modele
CROSS JOIN fin
WHERE ST_Area(m.geom) >= 0.1;
