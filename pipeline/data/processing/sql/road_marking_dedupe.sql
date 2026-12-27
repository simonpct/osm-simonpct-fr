-- road_marking_dedupe.sql — le cartographié remplace le généré, par rue et par type :
-- des lignes tracées dans OSM coupent les lignes automatiques de la rue,
-- des flèches placées dans OSM coupent ses flèches automatiques.

\i 'processing/sql/helper/metres.sql'

-- lignes automatiques : retirées si une ligne cartographiée, à peu près parallèle,
-- longe la même voie (moins de 8 m, sur plus de 5 m)
DELETE FROM road_marking_way AS a
WHERE a.source = 'highway_attributes' AND a.road_marking = 'lane_divider'
  AND EXISTS (
      SELECT 1 FROM road_marking_way AS m
      WHERE m.source LIKE 'osm_feature%' AND m.road_marking = 'lane_divider'
        AND ST_DWithin(a.geom, m.geom, metres(8))
        AND ST_Length(ST_Intersection(m.geom, ST_Buffer(a.geom, metres(8), 'endcap=flat'))) > metres(5)
        AND abs(((degrees(ST_Azimuth(ST_StartPoint(a.geom), ST_EndPoint(a.geom)))
                - degrees(ST_Azimuth(ST_StartPoint(m.geom), ST_EndPoint(m.geom)))
                + 540)::numeric % 180) - 90) > 70
  );

-- flèches automatiques : retirées si une flèche cartographiée de même type et
-- de même sens se trouve à moins de 10 m
DELETE FROM road_marking_node AS a
WHERE a.source = 'highway_turn_arrow'
  AND EXISTS (
      SELECT 1 FROM road_marking_node AS m
      WHERE m.source LIKE 'osm_feature%' AND m.road_marking = 'arrow'
        AND m.arrow IS NOT DISTINCT FROM a.arrow
        AND ST_DWithin(a.geom, m.geom, metres(10))
        AND abs(((a.direction - m.direction + 540)::numeric % 360) - 180) < 25
  );

-- Surfaces cyclables générées depuis l'axe : retirées là où un trottoir
-- (area:highway=footway cartographié) existe au même niveau.
CREATE TEMP TABLE footway_mapped AS
SELECT coalesce(layer, 0) AS layer, ST_MakeValid(geom) AS geom
FROM highway_area
WHERE "area:highway" = 'footway' AND source = 'osm_feature';
CREATE INDEX ON footway_mapped USING GIST (geom);

-- une découpe peut donner plusieurs morceaux : une ligne par polygone
CREATE TEMP TABLE cycle_cut AS
SELECT c.ctid AS old_id, c.*, d.geom AS new_geom
FROM highway_area AS c
JOIN LATERAL (
    SELECT ST_Union(f.geom) AS geom
    FROM footway_mapped AS f
    WHERE f.layer = coalesce(c.layer, 0) AND ST_Intersects(f.geom, c.geom)
) AS f ON f.geom IS NOT NULL
CROSS JOIN LATERAL ST_Dump(ST_CollectionExtract(ST_Difference(ST_MakeValid(c.geom), f.geom), 3)) AS d
WHERE c."area:highway" = 'cycleway' AND c.source = 'centerline';

DELETE FROM highway_area AS c
WHERE c."area:highway" = 'cycleway' AND c.source = 'centerline'
  AND EXISTS (SELECT 1 FROM footway_mapped AS f
              WHERE f.layer = coalesce(c.layer, 0) AND ST_Intersects(f.geom, c.geom));

UPDATE cycle_cut SET geom = ST_SetSRID(new_geom, 3857);
DELETE FROM cycle_cut WHERE ST_Area(geom) < metres(1) * metres(1);
ALTER TABLE cycle_cut DROP COLUMN old_id, DROP COLUMN new_geom;

-- tid n'existe qu'après un premier passage de render_prepare
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = 'public' AND table_name = 'highway_area' AND column_name = 'tid') THEN
        UPDATE cycle_cut SET tid = n.tid
        FROM (SELECT ctid AS id, (SELECT coalesce(max(tid), 0) FROM highway_area) + row_number() OVER () AS tid
              FROM cycle_cut) AS n
        WHERE cycle_cut.ctid = n.id;
    END IF;
END $$;

INSERT INTO highway_area SELECT * FROM cycle_cut;

DROP TABLE cycle_cut;
DROP TABLE footway_mapped;
