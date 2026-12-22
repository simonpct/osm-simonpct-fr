-- Generate tactile paving lines along kerbs and paths

BEGIN;

-- Step A: Select kerb nodes with tactile_paving and intersecting kerb ways (ways with barrier=kerb are used to render the tectile pavings)
CREATE TEMP TABLE kerb_nodes AS
SELECT DISTINCT barrier_node.geom
FROM barrier_node
JOIN barrier_way
ON ST_Intersects(barrier_node.geom, barrier_way.geom)
WHERE
    barrier_node.barrier = 'kerb'
    AND barrier_node.tactile_paving = 'yes'
    AND barrier_way.barrier = 'kerb'
    -- exclude kerb segments that are tagged with tactile_paving itself
    AND barrier_way.tactile_paving IS NULL;

-- Step B: Transfer width attributes from intersecting crossing ways
-- (for example, with 4 meter wide crossing markings, it can be assumed that tactile paving is also installed along 4 meters of the edge)
ALTER TABLE kerb_nodes ADD COLUMN width NUMERIC;

UPDATE kerb_nodes
SET width = COALESCE(
    (
        SELECT MAX(highway.width)
        FROM highway
        WHERE
            highway.class = 'crossing'
            AND ST_Intersects(highway.geom, kerb_nodes.geom)
    ),
    5  -- default 5 meter (assume 5 meter of tactile paving along the kerb at a crossing)
);

CREATE INDEX kerb_nodes_geom_idx ON kerb_nodes USING GIST (geom);

-- Step C: Buffer selected kerb nodes by the crossing width (or the default value)
CREATE TEMP TABLE kerb_buffer AS
SELECT ST_Buffer(geom, metres(width) / 2) AS geom
FROM kerb_nodes;

CREATE INDEX kerb_buffer_geom_idx ON kerb_buffer USING GIST (geom);

-- Step D: Extract kerb segments inside the buffer circle
CREATE TEMP TABLE kerb_segments AS
SELECT DISTINCT barrier_way.layer, barrier_way.geom
FROM barrier_way
-- only extract the segments that intersect with the tactile paving kerb node
JOIN kerb_nodes
ON ST_Intersects(barrier_way.geom, kerb_nodes.geom)
-- and only segments without having tactile paving tags themself
WHERE
    barrier_way.barrier = 'kerb'
    AND barrier_way.tactile_paving IS NULL;

CREATE INDEX kerb_segments_geom_idx ON kerb_segments USING GIST (geom);

DROP TABLE IF EXISTS tactile_paving;

CREATE TABLE tactile_paving AS
SELECT
    -- add a "class" attribute to distinguish segments with tactile paving oriented at kerb or highway lines for rendering later
    'kerb' AS class,
    kerb_segments.layer,
    ST_Intersection(kerb_segments.geom, kerb_buffer.geom) AS geom
FROM kerb_segments
JOIN kerb_buffer
ON ST_Intersects(kerb_segments.geom, kerb_buffer.geom)

-- Step E: Add kerb ways tagged with tactile paving themself and highway lines with tactile paving along the way
UNION

SELECT
    'kerb' AS class,
    barrier_way.layer,
    barrier_way.geom
FROM barrier_way
WHERE barrier_way.barrier = 'kerb' AND barrier_way.tactile_paving = 'yes'

UNION

-- kerb nodes with tactile paving but no kerb way (kerbs mapped as nodes only, common in France):
-- draw the paving as a segment across the crossing, centred on the node, as wide as the crossing
SELECT
    'kerb' AS class,
    COALESCE(c.layer, 0) AS layer,
    ST_MakeLine(
        ST_Translate(n.geom,  metres(c.width / 2) * cos(c.az), -metres(c.width / 2) * sin(c.az)),
        ST_Translate(n.geom, -metres(c.width / 2) * cos(c.az),  metres(c.width / 2) * sin(c.az))
    ) AS geom
FROM barrier_node AS n
CROSS JOIN LATERAL (
    SELECT h.layer,
           COALESCE(substring(h.width::text FROM '^[0-9.]+')::double precision, 3) AS width,
           ST_Azimuth(
               ST_LineInterpolatePoint(h.geom, GREATEST(ST_LineLocatePoint(h.geom, n.geom) - 0.02, 0)),
               ST_LineInterpolatePoint(h.geom, LEAST(ST_LineLocatePoint(h.geom, n.geom) + 0.02, 1))
           ) AS az
    FROM highway AS h
    WHERE h.class = 'crossing' AND GeometryType(h.geom) = 'LINESTRING'
      AND ST_DWithin(h.geom, n.geom, metres(1.5))
    ORDER BY ST_Distance(h.geom, n.geom)
    LIMIT 1
) AS c
WHERE n.barrier = 'kerb' AND n.tactile_paving = 'yes'
  AND NOT EXISTS (SELECT 1 FROM barrier_way AS w WHERE w.barrier = 'kerb' AND ST_Intersects(w.geom, n.geom))

UNION

-- crossing nodes (highway=crossing) with tactile_paving=yes: the paving is at both ends of the crossing way.
-- Ends already covered by a tactile kerb node (above) are skipped.
SELECT
    'kerb' AS class,
    COALESCE(e.layer, 0) AS layer,
    ST_MakeLine(
        ST_Translate(e.pt,  metres(e.width / 2) * cos(e.az), -metres(e.width / 2) * sin(e.az)),
        ST_Translate(e.pt, -metres(e.width / 2) * cos(e.az),  metres(e.width / 2) * sin(e.az))
    ) AS geom
FROM (
    SELECT DISTINCT ON (h.osm_id, ends.k)
        h.layer,
        COALESCE(substring(h.width::text FROM '^[0-9.]+')::double precision, 3) AS width,
        ends.pt,
        -- the strip runs across the crossing: perpendicular to the way's direction at this end
        ST_Azimuth(ST_LineInterpolatePoint(h.geom, 0.5), ends.pt) AS az
    FROM crossing AS c
    JOIN highway AS h
      ON h.class = 'crossing' AND GeometryType(h.geom) = 'LINESTRING' AND ST_DWithin(h.geom, c.geom, metres(1.5))
    CROSS JOIN LATERAL (VALUES (1, ST_StartPoint(h.geom)), (2, ST_EndPoint(h.geom))) AS ends(k, pt)
    WHERE c.tactile_paving = 'yes'
) AS e
WHERE NOT EXISTS (
    SELECT 1 FROM barrier_node AS n
    WHERE n.barrier = 'kerb' AND n.tactile_paving = 'yes' AND ST_DWithin(n.geom, e.pt, metres(3))
)

UNION

SELECT
    'highway' AS class,
    highway.layer,
    highway.geom
FROM highway
WHERE
    highway.tactile_paving = 'yes'
    AND highway.highway IN ('footway', 'path')
    -- exclude crossings, because "tactile_paving" doesn't mean that tactile paving is _along_ the way, but at its edges
    -- (footway=*/path=* live in highway.class after the schema refactor)
    AND (highway.class IS DISTINCT FROM 'crossing');

END;

CREATE INDEX tactile_paving_geom_idx ON tactile_paving USING GIST (geom);