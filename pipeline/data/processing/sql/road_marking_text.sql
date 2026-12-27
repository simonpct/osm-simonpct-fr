-- road_marking_text.sql — inscriptions peintes (BUS…)
--
-- 1) les nœuds OSM road_marking=text + inscription=*, à leur position exacte (et 1b : les chemins, au milieu) ;
-- 2) sur les voies de bus sans nœud « BUS » ni marquage cartographié (ligne,
--    symbole, flèche), un texte tous les 30 m environ,
--    uniquement là où il ne touche ni ligne, ni flèche, ni passage piéton.
--
-- angle : degrés, sens horaire depuis le nord = sens de lecture du conducteur.

\i 'processing/sql/helper/metres.sql'

ALTER TABLE road_marking_node ADD COLUMN IF NOT EXISTS inscription text;

DROP TABLE IF EXISTS road_marking_text;
CREATE TABLE road_marking_text (
    tid serial PRIMARY KEY,
    inscription text NOT NULL,
    angle real NOT NULL,
    layer integer,
    source text NOT NULL,
    geom geometry(Point, 3857) NOT NULL
);

-- 1) nœuds cartographiés
INSERT INTO road_marking_text (inscription, angle, layer, source, geom)
SELECT n.inscription,
       COALESCE(n.direction::real, lane.angle, 0),
       COALESCE(n.layer, lane.layer),
       'osm', n.geom
FROM road_marking_node AS n
LEFT JOIN LATERAL (
    SELECT l.layer,
           degrees(ST_Azimuth(
               ST_LineInterpolatePoint(l.geom, GREATEST(ST_LineLocatePoint(l.geom, n.geom) - 0.01, 0)),
               ST_LineInterpolatePoint(l.geom, LEAST(ST_LineLocatePoint(l.geom, n.geom) + 0.01, 1))
           ))::real + CASE WHEN l.direction = 'backward' THEN 180 ELSE 0 END AS angle
    FROM lanes_clipped AS l
    WHERE ST_DWithin(l.geom, n.geom, metres(4))
    ORDER BY ST_Distance(l.geom, n.geom)
    LIMIT 1
) AS lane ON true
WHERE n.road_marking = 'text' AND n.inscription IS NOT NULL;

-- 1b) chemins OSM road_marking=text + inscription=* : le chemin suit la ligne de base du mot,
--     du début à la fin du texte ; le mot est centré au milieu du chemin.
--     angle = sens du chemin - 90° (le haut des lettres pointe à gauche du sens de lecture).
INSERT INTO road_marking_text (inscription, angle, layer, source, geom)
SELECT w.inscription,
       (mod((degrees(ST_Azimuth(ST_StartPoint(w.geom), ST_EndPoint(w.geom)))::numeric - 90 + 360), 360))::real,
       COALESCE(w.layer, 0),
       'osm',
       ST_LineInterpolatePoint(w.geom, 0.5)
FROM road_marking_way AS w
WHERE w.road_marking = 'text'
  AND w.inscription IS NOT NULL
  AND GeometryType(w.geom) = 'LINESTRING'
  AND ST_Length(w.geom) > 0;

-- 2) placement automatique sur les voies de bus restantes
-- Tables temporaires indexées : en CTE, la recherche des voies déjà marquées comparait
-- chaque voie de bus à toutes les autres et à tous les marquages (13 s au lieu de moins d'une).
DROP TABLE IF EXISTS _bus, _bus_mapped;
CREATE TEMP TABLE _bus AS
    SELECT row_number() OVER () AS lane_id, l.*, ST_Length(l.geom) AS len
    FROM lanes_clipped AS l
    WHERE l.type = 'bus' AND GeometryType(l.geom) = 'LINESTRING';
CREATE INDEX ON _bus (osm_id);
-- marquages cartographiés dans OSM : la rue est alors décrite à la main
CREATE TEMP TABLE _bus_mapped AS
    SELECT geom FROM road_marking_way WHERE source LIKE 'osm_feature%'
    UNION ALL
    SELECT geom FROM road_marking_polygon WHERE source LIKE 'osm_feature%'
    UNION ALL
    SELECT geom FROM road_marking_node WHERE source LIKE 'osm_feature%' AND road_marking IN ('arrow', 'symbol');
CREATE INDEX ON _bus_mapped USING GIST (geom);
ANALYZE _bus;
ANALYZE _bus_mapped;

WITH free_lanes AS (
    SELECT b.* FROM _bus AS b
    WHERE NOT EXISTS (
        SELECT 1 FROM _bus AS s
        JOIN _bus_mapped AS m ON ST_DWithin(s.geom, m.geom, metres(1.5))
        WHERE s.osm_id = b.osm_id
    )
    AND NOT EXISTS (
        SELECT 1 FROM _bus AS s
        JOIN road_marking_text AS t
          ON t.source = 'osm' AND upper(t.inscription) = 'BUS' AND ST_DWithin(s.geom, t.geom, metres(2))
        WHERE s.osm_id = b.osm_id AND s.lane_index = b.lane_index
    )
), candidates AS (
    SELECT f.lane_id, f.layer, d.d,
           floor(d.d / metres(30)) AS slot,
           ST_LineInterpolatePoint(f.geom, d.d / f.len) AS geom,
           ST_Azimuth(
               ST_LineInterpolatePoint(f.geom, GREATEST(d.d - metres(1), 0) / f.len),
               ST_LineInterpolatePoint(f.geom, LEAST(d.d + metres(1), f.len) / f.len)
           ) + CASE WHEN f.direction = 'backward' THEN pi() ELSE 0 END AS az
    FROM free_lanes AS f
    CROSS JOIN LATERAL generate_series(metres(4)::numeric, (f.len - metres(4))::numeric, metres(1)::numeric) AS g(x)
    CROSS JOIN LATERAL (SELECT g.x::double precision AS d) AS d
), shaped AS (
    -- emprise du mot : 2,5 m en travers de la voie, 1,6 m dans la longueur
    SELECT c.*,
           ST_Buffer(ST_MakeLine(
               ST_Translate(c.geom, -metres(1.25) * cos(c.az),  metres(1.25) * sin(c.az)),
               ST_Translate(c.geom,  metres(1.25) * cos(c.az), -metres(1.25) * sin(c.az))
           ), metres(0.8), 'endcap=flat') AS footprint
    FROM candidates AS c
), clear AS (
    SELECT s.* FROM shaped AS s
    WHERE NOT EXISTS (
        SELECT 1 FROM road_marking_way AS w
        WHERE w.geom && ST_Expand(s.footprint, metres(8))  -- préfiltre par l'index ; le test exact suit
          AND ST_DWithin(w.geom, s.footprint,
                         metres(CASE WHEN w.road_marking IN ('crossing', 'crossing_edge', 'stop_line')
                                     THEN 2.0 ELSE 0 END)
                         + metres(COALESCE(substring(w.width::text FROM '^[0-9.]+')::double precision, 0.15) / 2))
    )
    AND NOT EXISTS (
        SELECT 1 FROM road_marking_polygon AS p
        WHERE p.road_marking <> 'surface_colour'
          AND ST_DWithin(p.geom, s.footprint, metres(1.5))
    )
    AND NOT EXISTS (
        SELECT 1 FROM road_marking_node AS n
        WHERE n.road_marking <> 'text' AND ST_DWithin(n.geom, s.geom, metres(4.5))
    )
), picked AS (
    -- une position par tranche de 30 m, la plus proche de son premier tiers
    SELECT DISTINCT ON (lane_id, slot) *
    FROM clear
    ORDER BY lane_id, slot, abs(d - (slot * metres(30) + metres(10)))
)
INSERT INTO road_marking_text (inscription, angle, layer, source, geom)
SELECT 'BUS', degrees(az)::real, layer, 'auto', geom FROM picked;

CREATE INDEX road_marking_text_geom_idx ON road_marking_text USING GIST (geom);
ANALYZE road_marking_text;

-- The inscription ways (road_marking=text) only give the position and direction of the word:
-- drop them so that the word is drawn without its baseline.
DELETE FROM road_marking_way WHERE road_marking = 'text';
