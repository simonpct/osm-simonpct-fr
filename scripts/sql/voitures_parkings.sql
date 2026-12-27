-- Voitures sur les places de stationnement cartographiées (amenity=parking_space).
--
-- Le pipeline d'amont ne dessine des voitures que le long des lignes de stationnement
-- sur rue. Ce script ajoute des points à street_parking_point (même style, même palette)
-- au centre d'une partie des places, orientés selon leur grand côté.
--
-- À lancer après la préparation d'amont, depuis pipeline/data (pour params.sql).
-- Le tirage (place occupée, sens, modèle, couleur) ne dépend que de l'identifiant OSM :
-- il ne change pas d'un rendu à l'autre.

\i 'processing/sql/params/params.sql'

CREATE OR REPLACE FUNCTION pg_temp.tirage(cle text) RETURNS double precision
LANGUAGE sql IMMUTABLE AS $$
    SELECT (abs(hashtext(cle)::bigint) % 1000000) / 1000000.0;
$$;

-- même mélange avec la couleur de la chaussée que les voitures sur rue
CREATE OR REPLACE FUNCTION pg_temp.fondre(a text, b text, t double precision) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    SELECT '#' || upper(string_agg(lpad(to_hex(round(
               get_byte(decode(ltrim(a, '#'), 'hex'), i) * (1 - t)
             + get_byte(decode(ltrim(b, '#'), 'hex'), i) * t)::int), 2, '0'), '' ORDER BY i))
    FROM generate_series(0, 2) AS i;
$$;

WITH palette AS (   -- une ligne par unité de poids
    SELECT row_number() OVER (ORDER BY c.ord, g) - 1 AS rang, c.hex, count(*) OVER () AS total
    FROM unnest(string_to_array(:'street_parking_point_colours', ','),
                string_to_array(:'street_parking_point_colour_weights', ',')::int[])
             WITH ORDINALITY AS c(hex, poids, ord)
    CROSS JOIN LATERAL generate_series(1, c.poids) AS g
),
places AS (
    SELECT osm_type || '/' || osm_id AS id, COALESCE(class, '') AS genre, layer,
           ST_PointOnSurface(geom) AS centre,
           ST_ExteriorRing(ST_OrientedEnvelope(geom)) AS cadre,
           geom
    FROM highway_area
    WHERE "area:highway" = 'parking_space'
      AND ST_GeometryType(geom) = 'ST_Polygon'
      AND COALESCE(layer, 0) >= 0
      AND COALESCE(class, '') NOT IN ('bus', 'parent')
),
cotes AS (          -- les deux côtés du rectangle englobant : longueur, largeur, axe
    SELECT p.*,
           ST_Distance(ST_PointN(cadre, 1), ST_PointN(cadre, 2)) AS c1,
           ST_Distance(ST_PointN(cadre, 2), ST_PointN(cadre, 3)) AS c2
    FROM places p
    WHERE ST_NPoints(cadre) = 5
),
mesurees AS (
    SELECT c.*,
           greatest(c1, c2) / metres(1) AS longueur,
           least(c1, c2) / metres(1) AS largeur,
           degrees(CASE WHEN c1 >= c2 THEN ST_Azimuth(ST_PointN(cadre, 1), ST_PointN(cadre, 2))
                        ELSE ST_Azimuth(ST_PointN(cadre, 2), ST_PointN(cadre, 3)) END) AS axe
    FROM cotes c
),
occupees AS (
    SELECT m.*
    FROM mesurees m
    -- une voiture seulement là où elle tient (écarte motos, cars et rangées dessinées d'un bloc)
    WHERE longueur BETWEEN 3.8 AND 7.5
      AND largeur BETWEEN 1.7 AND 4.5
      -- part des places occupées
      AND pg_temp.tirage(id || '|occupee') < CASE
              WHEN genre LIKE '%disabled%' THEN 0.25
              WHEN genre IN ('charging', 'ambulance', 'firefighters') THEN 0.4
              ELSE 0.65
          END
      -- place le long d'une rue : elle a déjà sa voiture
      AND NOT EXISTS (SELECT 1 FROM street_parking_point s
                      WHERE ST_DWithin(s.geom, m.geom, metres(1)))
),
fin AS (SELECT COALESCE(max(tid), 0) AS tid FROM street_parking_point)
INSERT INTO street_parking_point (source_id, type, colour, angle, layer, geom, tid)
SELECT o.id,
       CASE
           WHEN o.genre IN ('ambulance', 'firefighters') THEN 'emergency'
           WHEN o.genre = 'taxi' THEN 'taxi'
           WHEN pg_temp.tirage(o.id || '|modele') < 0.5 THEN 'motor_vehicle01'
           ELSE 'motor_vehicle02'
       END,
       pg_temp.fondre(
           CASE
               WHEN o.genre IN ('ambulance', 'firefighters') THEN :'street_parking_point_colour_emergency'
               WHEN o.genre = 'taxi' THEN :'street_parking_point_colour_taxi'
               ELSE (SELECT hex FROM palette
                     WHERE rang = abs(hashtext(o.id || '|couleur')::bigint) % total)
           END,
           :'street_parking_point_colour_road',
           :'street_parking_point_colour_mix'::double precision),
       -- en marche avant ou en marche arrière
       mod(round(o.axe + CASE WHEN pg_temp.tirage(o.id || '|sens') < 0.5 THEN 0 ELSE 180 END)::int, 360),
       o.layer,
       o.centre,
       fin.tid + row_number() OVER (ORDER BY o.id)
FROM occupees o CROSS JOIN fin;

ANALYZE street_parking_point;

SELECT count(*) || ' voitures sur des places de stationnement'
FROM street_parking_point p
WHERE EXISTS (SELECT 1 FROM highway_area h
              WHERE h."area:highway" = 'parking_space' AND p.source_id = h.osm_type || '/' || h.osm_id);
