-- Arceaux vélo : un par paire de places, à la place du pictogramme « 22x » des nœuds
-- amenity=bicycle_parking + bicycle_parking=stands avec capacity.
--
-- Leur position n'est pas cartographiée : on les suppose alignés autour du nœud, tous les mètres,
-- parallèlement au bâtiment ou à la rue la plus proche (20 m), chaque arceau en travers de la rangée.
--
-- À lancer après la préparation d'amont. Ajoute des feature_node class = 'bicycle_stand',
-- direction = axe de l'arceau (degrés depuis le nord), dessinés par scripts/personnaliser.py.

BEGIN;

CREATE TEMP TABLE bords ON COMMIT DROP AS
SELECT (ST_DumpSegments(ST_Boundary(geom))).geom AS geom FROM building
UNION ALL
SELECT (ST_DumpSegments(geom)).geom FROM highway WHERE type = 'road' AND GeometryType(geom) = 'LINESTRING';
CREATE INDEX ON bords USING GIST (geom);

CREATE TEMP TABLE rangees ON COMMIT DROP AS
SELECT f.*, LEAST(f.capacity / 2, 30) AS n, 1 / cos(radians(ST_Y(ST_Transform(f.geom, 4326)))) AS k,
       COALESCE((SELECT ST_Azimuth(ST_StartPoint(b.geom), ST_EndPoint(b.geom)) FROM bords AS b
                 WHERE ST_DWithin(b.geom, f.geom, 30) AND ST_Length(b.geom) > 3
                 ORDER BY b.geom <-> f.geom LIMIT 1), pi() / 2) AS cap
FROM feature_node AS f
WHERE f.class = 'bicycle_parking' AND f.subclass LIKE 'stands%' AND f.capacity >= 2 AND COALESCE(f.layer, 0) = 0;

DELETE FROM feature_node AS f USING rangees AS r WHERE f.tid = r.tid;

INSERT INTO feature_node (osm_type, osm_id, class, subclass, access, direction, layer, geom, tid)
SELECT r.osm_type, r.osm_id, 'bicycle_stand', r.subclass, r.access,
       mod((degrees(r.cap) + 90)::numeric, 180), r.layer,
       ST_Translate(r.geom, d * sin(r.cap), d * cos(r.cap)),
       (SELECT COALESCE(max(tid), 0) FROM feature_node) + row_number() OVER (ORDER BY r.osm_id, i)
FROM rangees AS r
CROSS JOIN LATERAL generate_series(0, r.n - 1) AS i
CROSS JOIN LATERAL (SELECT (i - (r.n - 1) / 2.0) * 1.0 * r.k AS d) AS p;

COMMIT;
