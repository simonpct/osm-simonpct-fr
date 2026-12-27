-- Met les bandes tactiles de bordure côté trottoir. Le style les dessine à gauche de
-- la ligne (0,05 à 0,95 m) : on retourne le segment si ce côté est sur la chaussée et
-- pas l'autre. Les bandes posées en pleine chaussée des deux côtés (passage découpé
-- au milieu de la route) sont retirées, sauf sur une bordure cartographiée.
--
-- Après highway_area (surfaces de chaussée).

\i 'processing/sql/helper/metres.sql'

BEGIN;

CREATE TEMP TABLE roadway ON COMMIT DROP AS
SELECT COALESCE(layer, 0) AS layer, geom FROM highway_area
WHERE "area:highway" IN ('motorway', 'trunk', 'primary', 'secondary', 'tertiary',
                         'unclassified', 'residential', 'service', 'busway');
CREATE INDEX ON roadway USING GIST (geom);

CREATE TEMP TABLE tactile_side ON COMMIT DROP AS
WITH part AS (
    SELECT class, layer, (ST_Dump(geom)).geom AS geom FROM tactile_paving
), mid AS (
    SELECT *,
        ST_LineInterpolatePoint(geom, 0.5) AS p,
        ST_Azimuth(ST_LineInterpolatePoint(geom, 0.45), ST_LineInterpolatePoint(geom, 0.55)) AS az
    FROM part
    WHERE GeometryType(geom) = 'LINESTRING' AND ST_Length(geom) > 0
)
SELECT class, layer, geom,
    class = 'kerb' AND EXISTS (SELECT 1 FROM roadway r WHERE r.layer = COALESCE(mid.layer, 0)
        AND ST_Contains(r.geom, ST_Translate(p, -metres(0.6) * cos(az),  metres(0.6) * sin(az)))) AS left_road,
    class = 'kerb' AND EXISTS (SELECT 1 FROM roadway r WHERE r.layer = COALESCE(mid.layer, 0)
        AND ST_Contains(r.geom, ST_Translate(p,  metres(0.6) * cos(az), -metres(0.6) * sin(az)))) AS right_road
FROM mid;

-- Bandes déduites d'un nœud : posées en travers de la traversée, elles sont de biais
-- quand celle-ci l'est. On les recale sur le bord de chaussée le plus proche (à moins
-- de 2,5 m), sur la même longueur : parallèles au trottoir.
CREATE TEMP TABLE tactile_snapped ON COMMIT DROP AS
WITH synthetic AS (
    SELECT t.ctid AS id, t.layer, ST_LineInterpolatePoint(t.geom, 0.5) AS c, ST_Length(t.geom) AS len
    FROM tactile_side t
    WHERE t.class = 'kerb'
      AND NOT EXISTS (SELECT 1 FROM barrier_way w WHERE w.barrier = 'kerb' AND ST_DWithin(w.geom, t.geom, metres(0.1)))
), area AS (
    SELECT s.*, u.geom AS road
    FROM synthetic s
    CROSS JOIN LATERAL (
        -- fermeture de 5 cm : pas de faux bord entre deux surfaces jointives
        SELECT ST_Buffer(ST_Union(ST_Buffer(r.geom, metres(0.05))), -metres(0.05)) AS geom
        FROM roadway r
        WHERE r.layer = COALESCE(s.layer, 0) AND ST_DWithin(r.geom, s.c, s.len + metres(3))
    ) u
    WHERE u.geom IS NOT NULL
), edge AS (
    SELECT a.id, a.len, a.road, e.ring, ST_LineLocatePoint(e.ring, a.c) AS at
    FROM area a
    CROSS JOIN LATERAL (
        SELECT d.geom AS ring FROM ST_Dump(ST_Boundary(a.road)) d
        WHERE ST_DWithin(d.geom, a.c, metres(2.5))
        ORDER BY ST_Distance(d.geom, a.c) LIMIT 1
    ) e
), cut AS (
    SELECT id, road, ST_LineSubstring(ring,
        GREATEST(at - len / 2 / ST_Length(ring), 0),
        LEAST(at + len / 2 / ST_Length(ring), 1)) AS geom
    FROM edge
), oriented AS (
    SELECT id, road, geom,
        ST_LineInterpolatePoint(geom, 0.5) AS p,
        ST_Azimuth(ST_LineInterpolatePoint(geom, 0.45), ST_LineInterpolatePoint(geom, 0.55)) AS az
    FROM cut WHERE GeometryType(geom) = 'LINESTRING' AND ST_Length(geom) > 0
)
-- la chaussée à droite de la ligne : la bande, à gauche, tombe sur le trottoir
SELECT id, CASE WHEN ST_Contains(road, ST_Translate(p, -metres(0.3) * cos(az), metres(0.3) * sin(az)))
                THEN ST_Reverse(geom) ELSE geom END AS geom
FROM oriented;

UPDATE tactile_side t SET geom = s.geom, left_road = false, right_road = true
FROM tactile_snapped s WHERE t.ctid = s.id;

TRUNCATE tactile_paving;

INSERT INTO tactile_paving (class, layer, geom)
SELECT class, layer, CASE WHEN left_road AND NOT right_road THEN ST_Reverse(geom) ELSE geom END
FROM tactile_side
WHERE NOT (left_road AND right_road)
   OR EXISTS (SELECT 1 FROM barrier_way w WHERE w.barrier = 'kerb' AND ST_DWithin(w.geom, tactile_side.geom, metres(0.1)));

END;
