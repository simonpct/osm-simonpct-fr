-- Generate trees along natural=tree_row lines.
-- A tree row is only a line in OSM: nothing else puts trees on it. Points are spread at a
-- regular spacing along each line and inserted into the shared "tree" table
-- (source = tree_row_generated). Positions where an OSM tree already stands are skipped.

-- Parameters: processing/sql/params/params.sql

\i 'processing/sql/params/params.sql'

BEGIN;

DELETE FROM tree WHERE source = 'tree_row_generated';

INSERT INTO tree (
    osm_type, osm_id, "natural", leaf_type, ref, diameter_crown, height, circumference, genus, source, layer, geom
)
SELECT
    'F',  -- synthetic; not an OSM object type (N/W/R)
    -(1 + abs(hashtextextended(encode(ST_AsEWKB(p.geom), 'hex'), 0)) % 1000000000000000),
    'tree',
    'broadleaved',
    NULL,
    p.crown,
    ROUND((p.crown / 0.6)::numeric, 1),
    ROUND((p.crown / 7.6)::numeric, 1),
    NULL,
    'tree_row_generated',
    COALESCE(p.layer, 0),
    p.geom
FROM (
    SELECT
        pt.geom,
        w.layer,
        -- stable ±15 % variation derived from the position
        ROUND((:'tree_row_crown_m'::double precision
               * (0.85 + 0.3 * (abs(hashtextextended(encode(ST_AsEWKB(pt.geom), 'hex'), 1)) % 1000) / 1000.0))::numeric, 1) AS crown
    FROM landscape_way w
    CROSS JOIN LATERAL (
        SELECT GREATEST(1, ROUND(ST_Length(w.geom) / metres(:'tree_row_spacing_m'::double precision))::integer) AS n
    ) c
    CROSS JOIN LATERAL (
        -- centred positions: (i + 0.5) / n along the line
        SELECT ST_LineInterpolatePoint(w.geom, (i + 0.5) / c.n) AS geom
        FROM generate_series(0, c.n - 1) AS i
    ) pt
    WHERE w.class = 'tree_row'
) p
WHERE NOT EXISTS (
    SELECT 1 FROM tree t
    WHERE t.source = 'osm_feature'
      AND t."natural" = 'tree'
      AND ST_DWithin(t.geom, p.geom, metres(:'tree_row_osm_tree_dist_m'::double precision))
);

COMMIT;
