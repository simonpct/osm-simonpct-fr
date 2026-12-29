-- Recentre passages piétons et inscriptions « BUS » sur la chaussée dessinée.
--
-- L'amont les place d'après l'axe OSM de la rue et des largeurs de voie par défaut. Quand la chaussée est
-- cartographiée en surface (area:highway), elle n'est pas forcément centrée sur cet axe ni de la même largeur :
-- zébras décalés vers un trottoir, « BUS » collé à la ligne médiane.
--
-- À lancer après la préparation d'amont, avant les autres retouches de road_marking_polygon.

BEGIN;

CREATE TEMP TABLE chaussee ON COMMIT DROP AS
SELECT (ST_Dump(ST_Union(geom))).geom AS geom FROM highway_area WHERE type = 'road' AND COALESCE(layer, 0) = 0;
CREATE INDEX ON chaussee USING GIST (geom);

CREATE TEMP TABLE axe ON COMMIT DROP AS
SELECT geom FROM highway WHERE type = 'road' AND GeometryType(geom) = 'LINESTRING';
CREATE INDEX ON axe USING GIST (geom);

-- Distances aux deux bords de la chaussée, perpendiculairement à la rue la plus proche du point.
-- droite/gauche : par rapport au cap ; NULL hors chaussée ou sans bord à moins de 12 m.
CREATE FUNCTION pg_temp.bords(p geometry, cap double precision, OUT droite double precision, OUT gauche double precision,
                              OUT k double precision) AS $$
    SELECT max(d) FILTER (WHERE sens = 1), max(d) FILTER (WHERE sens = -1), max(u)
    FROM chaussee AS c
    CROSS JOIN (SELECT 1 / cos(radians(ST_Y(ST_Transform(p, 4326)))) AS u) AS m   -- unités Mercator par mètre
    CROSS JOIN (VALUES (1), (-1)) AS s(sens)
    CROSS JOIN LATERAL (SELECT ST_Distance(p, ST_Intersection(ST_Boundary(c.geom), ST_MakeLine(p,
        ST_Translate(p, sens * 12 * u * cos(cap), -sens * 12 * u * sin(cap))))) / u AS d) AS r
    WHERE ST_Intersects(c.geom, p)
$$ LANGUAGE sql;

CREATE FUNCTION pg_temp.cap(p geometry) RETURNS double precision AS $$
    SELECT ST_Azimuth(ST_LineInterpolatePoint(a.geom, GREATEST(t - 0.5 / ST_Length(a.geom), 0)),
                      ST_LineInterpolatePoint(a.geom, LEAST(t + 0.5 / ST_Length(a.geom), 1)))
    FROM (SELECT geom FROM axe ORDER BY geom <-> p LIMIT 1) AS a, LATERAL (SELECT ST_LineLocatePoint(a.geom, p) AS t) AS l
$$ LANGUAGE sql;

-- Zébras : translation en travers jusqu'au milieu de la chaussée (au plus 1,5 m, sinon on ne touche à rien).
WITH z AS (
    SELECT tid, geom, ST_Centroid(geom) AS centre FROM road_marking_polygon
    WHERE source = 'crossing_way' AND road_marking = 'zebra_stripe' AND COALESCE(layer, 0) = 0
), m AS (
    SELECT z.tid, c.cap, b.*
    FROM z, LATERAL (SELECT pg_temp.cap(z.centre) AS cap) AS c, LATERAL pg_temp.bords(z.centre, c.cap) AS b
), d AS (
    SELECT tid, cap, (droite - gauche) / 2 AS ecart, k FROM m
    WHERE droite + gauche BETWEEN 4 AND 15 AND abs(droite - gauche) / 2 <= 1.5
)
UPDATE road_marking_polygon AS r
SET geom = ST_Translate(r.geom, d.ecart * d.k * cos(d.cap), -d.ecart * d.k * sin(d.cap))
FROM d WHERE r.tid = d.tid;

-- « BUS » automatiques sur une voie de rive : au milieu entre la ligne de voie et le bord de la chaussée.
WITH t AS (
    SELECT t.tid, t.geom, c.cap, v.*
    FROM road_marking_text AS t
    CROSS JOIN LATERAL (SELECT pg_temp.cap(t.geom) AS cap) AS c
    CROSS JOIN LATERAL (
        SELECT l.width, l.osm_id, l.lane_index FROM lanes_clipped AS l
        WHERE l.type = 'bus' AND ST_DWithin(l.geom, t.geom, 0.1) LIMIT 1
    ) AS v
    WHERE t.source = 'auto' AND upper(t.inscription) = 'BUS'
), voisines AS (
    SELECT t.tid, sign(sin(ST_Azimuth(t.geom, ST_ClosestPoint(l.geom, t.geom)) - t.cap)) AS cote
    FROM t JOIN lanes_clipped AS l ON l.osm_id = t.osm_id AND l.lane_index <> t.lane_index
                                   AND ST_DWithin(l.geom, t.geom, 15)
), rive AS (   -- +1 : voie la plus à droite du cap ; -1 : la plus à gauche
    SELECT t.*, CASE
            WHEN NOT EXISTS (SELECT 1 FROM voisines WHERE voisines.tid = t.tid AND cote > 0) THEN 1
            WHEN NOT EXISTS (SELECT 1 FROM voisines WHERE voisines.tid = t.tid AND cote < 0) THEN -1
        END AS sens
    FROM t
), d AS (
    SELECT r.tid, r.cap, b.k,
           r.sens * ((CASE WHEN r.sens = 1 THEN b.droite ELSE b.gauche END) - r.width / 2) / 2 AS ecart
    FROM rive AS r, LATERAL pg_temp.bords(r.geom, r.cap) AS b
    WHERE r.sens IS NOT NULL
)
UPDATE road_marking_text AS r
SET geom = ST_Translate(r.geom, d.ecart * d.k * cos(d.cap), -d.ecart * d.k * sin(d.cap))
FROM d WHERE r.tid = d.tid AND abs(d.ecart) <= 1.5;

COMMIT;
