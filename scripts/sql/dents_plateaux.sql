-- Triangles blancs sur les rampes des plateaux surélevés (traffic_calming=table sur une rue).
--
-- Ils ne sont pas cartographiés un à un (road_marking=*) : leur place se déduit de l'étendue du plateau.
-- Une rampe est une extrémité d'un chemin « table » qui ne touche aucun autre chemin « table » (sinon on
-- est encore sur le plateau) et après laquelle la chaussée continue. Une rangée par voie de circulation
-- (ni bande cyclable ni stationnement), pointes vers le plateau.
--
-- À lancer après la préparation d'amont. :tables = identifiants des chemins traffic_calming=table.

WITH chaussees AS (
    SELECT osm_id, ST_LineMerge(ST_Collect(geom)) AS geom
    FROM highway
    WHERE highway IN ('primary', 'primary_link', 'secondary', 'secondary_link', 'tertiary', 'tertiary_link',
                      'unclassified', 'residential', 'living_street', 'service')
    GROUP BY osm_id
),
plateaux AS (
    SELECT osm_id, geom FROM chaussees
    WHERE osm_id = ANY (:'tables'::bigint[]) AND GeometryType(geom) = 'LINESTRING' AND NOT ST_IsClosed(geom)
),
bouts AS (   -- extrémité, et un point à environ 1 m vers l'intérieur du plateau
    SELECT p.osm_id, ST_StartPoint(p.geom) AS bout,
           ST_LineInterpolatePoint(p.geom, LEAST(1, 1.5 / ST_Length(p.geom))) AS dedans
    FROM plateaux p
    UNION ALL
    SELECT p.osm_id, ST_EndPoint(p.geom),
           ST_LineInterpolatePoint(p.geom, GREATEST(0, 1 - 1.5 / ST_Length(p.geom)))
    FROM plateaux p
),
rampes AS (
    SELECT b.osm_id, b.bout, ST_Azimuth(b.bout, b.dedans) AS cap,
           1 / cos(radians(ST_Y(ST_Transform(b.bout, 4326)))) AS k   -- unités Mercator par mètre
    FROM bouts b
    WHERE NOT EXISTS (SELECT 1 FROM plateaux p WHERE p.osm_id <> b.osm_id AND ST_DWithin(p.geom, b.bout, 0.05))
      AND EXISTS (SELECT 1 FROM chaussees c WHERE c.osm_id <> b.osm_id AND ST_DWithin(c.geom, b.bout, 0.05))
      -- déjà cartographiés : rien à ajouter
      AND NOT EXISTS (SELECT 1 FROM road_marking_way m WHERE m.stroke = 'sharks_teeth' AND ST_DWithin(m.geom, b.bout, 5))
),
voies AS (   -- décalage de chaque voie par rapport à l'axe du chemin, positif à droite du cap
    SELECT DISTINCT ON (r.osm_id, r.bout, l.lane_index)
           r.*, l.width AS largeur, l.layer,
           ST_Distance(r.bout, l.geom) * sign(sin(ST_Azimuth(r.bout, ST_ClosestPoint(l.geom, r.bout)) - r.cap)) AS decalage
    FROM rampes r
    JOIN lanes l ON l.osm_id = r.osm_id AND l.type IN ('vehicle', 'bus')
                AND ST_DWithin(l.geom, r.bout, 15 * r.k)
    ORDER BY r.osm_id, r.bout, l.lane_index, ST_Distance(r.bout, l.geom)
),
dents AS (
    SELECT v.*, v.largeur / n AS pas,
           COALESCE(v.decalage, 0) + (-v.largeur / 2 + (i + 0.5) * v.largeur / n) * v.k AS travers
    FROM voies v
    CROSS JOIN LATERAL (SELECT GREATEST(1, round(v.largeur / 0.7))::int AS n) AS c
    CROSS JOIN LATERAL generate_series(0, n - 1) AS i
),
triangles AS (   -- 1,2 m de long, à cheval sur l'extrémité du chemin ; base côté approche
    SELECT d.osm_id, d.layer,
           ST_MakePolygon(ST_MakeLine(ARRAY[
               ST_Translate(o, -ax * 0.6 * d.k - dx * demi, -ay * 0.6 * d.k - dy * demi),
               ST_Translate(o, -ax * 0.6 * d.k + dx * demi, -ay * 0.6 * d.k + dy * demi),
               ST_Translate(o, ax * 0.6 * d.k, ay * 0.6 * d.k),
               ST_Translate(o, -ax * 0.6 * d.k - dx * demi, -ay * 0.6 * d.k - dy * demi)])) AS geom
    FROM dents d
    CROSS JOIN LATERAL (SELECT sin(d.cap) AS ax, cos(d.cap) AS ay, cos(d.cap) AS dx, -sin(d.cap) AS dy,
                               0.42 * d.pas * d.k AS demi) AS u
    CROSS JOIN LATERAL (SELECT ST_Translate(d.bout, dx * d.travers, dy * d.travers) AS o) AS p
),
fin AS (SELECT COALESCE(max(tid), 0) AS tid FROM road_marking_polygon)
INSERT INTO road_marking_polygon (osm_type, osm_id, source, road_marking, colour, layer, geom, tid)
SELECT 'W', t.osm_id, 'table_ramp', 'zebra_stripe', 'white', t.layer, t.geom,
       fin.tid + row_number() OVER (ORDER BY t.osm_id, ST_X(ST_Centroid(t.geom)), ST_Y(ST_Centroid(t.geom)))
FROM triangles t CROSS JOIN fin;
