----------------------------------------------------------------------
-- helper/geos_safe.sql
--
-- GEOS-error-tolerant wrappers for predicates and overlays.
--
-- GEOS 3.12 (old relate engine) can raise a TopologyException ("side
-- location conflict") on valid but nearly degenerate input: lines with
-- nanometre-length segments or polygons with vertices nanometres apart,
-- as left behind by ST_Difference / ST_Intersection / ST_UnaryUnion.
-- One such error aborts the whole pipeline (ON_ERROR_STOP), so call sites
-- that feed overlay output into predicates use these wrappers.
--
-- On a GEOS error the operation is repeated with both inputs snapped to
-- a 1 mm grid (ST_ReducePrecision / OverlayNG snap-rounding); only if
-- that also fails a neutral fallback is returned (predicates: FALSE,
-- difference: the unchanged input, split: the unsplit input).
-- Without an error the result is exactly that of the plain function.
--
-- STRICT: NULL input gives NULL, like the wrapped PostGIS functions.
-- PARALLEL UNSAFE: the EXCEPTION handlers start subtransactions.
----------------------------------------------------------------------

\i 'processing/sql/helper/metres.sql'

-- Named predicate: op = intersects | contains | within | covers |
-- coveredby | touches | crosses | overlaps | equals.
CREATE OR REPLACE FUNCTION geos_safe_pred(op text, a geometry, b geometry)
RETURNS boolean
LANGUAGE plpgsql
STABLE
STRICT
PARALLEL UNSAFE
AS $$
DECLARE
    grid double precision;
BEGIN
    BEGIN
        RETURN CASE op
            WHEN 'intersects' THEN ST_Intersects(a, b)
            WHEN 'contains' THEN ST_Contains(a, b)
            WHEN 'within' THEN ST_Within(a, b)
            WHEN 'covers' THEN ST_Covers(a, b)
            WHEN 'coveredby' THEN ST_CoveredBy(a, b)
            WHEN 'touches' THEN ST_Touches(a, b)
            WHEN 'crosses' THEN ST_Crosses(a, b)
            WHEN 'overlaps' THEN ST_Overlaps(a, b)
            WHEN 'equals' THEN ST_Equals(a, b)
        END;
    EXCEPTION WHEN internal_error THEN
        NULL;
    END;
    grid := metres(0.001);
    a := ST_ReducePrecision(a, grid);
    b := ST_ReducePrecision(b, grid);
    BEGIN
        RETURN CASE op
            WHEN 'intersects' THEN ST_Intersects(a, b)
            WHEN 'contains' THEN ST_Contains(a, b)
            WHEN 'within' THEN ST_Within(a, b)
            WHEN 'covers' THEN ST_Covers(a, b)
            WHEN 'coveredby' THEN ST_CoveredBy(a, b)
            WHEN 'touches' THEN ST_Touches(a, b)
            WHEN 'crosses' THEN ST_Crosses(a, b)
            WHEN 'overlaps' THEN ST_Overlaps(a, b)
            WHEN 'equals' THEN ST_Equals(a, b)
        END;
    EXCEPTION WHEN internal_error THEN
        RETURN FALSE;
    END;
END;
$$;

-- DE-9IM pattern match (ST_Relate(a, b, pattern)).
CREATE OR REPLACE FUNCTION geos_safe_relate(a geometry, b geometry, pattern text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
STRICT
PARALLEL UNSAFE
AS $$
DECLARE
    grid double precision;
BEGIN
    BEGIN
        RETURN ST_Relate(a, b, pattern);
    EXCEPTION WHEN internal_error THEN
        NULL;
    END;
    grid := metres(0.001);
    BEGIN
        RETURN ST_Relate(ST_ReducePrecision(a, grid), ST_ReducePrecision(b, grid), pattern);
    EXCEPTION WHEN internal_error THEN
        RETURN FALSE;
    END;
END;
$$;

-- a minus b; retried with OverlayNG snap-rounding on a 1 mm grid.
CREATE OR REPLACE FUNCTION geos_safe_difference(a geometry, b geometry)
RETURNS geometry
LANGUAGE plpgsql
STABLE
STRICT
PARALLEL UNSAFE
AS $$
BEGIN
    BEGIN
        RETURN ST_Difference(a, b);
    EXCEPTION WHEN internal_error THEN
        NULL;
    END;
    BEGIN
        RETURN ST_Difference(a, b, metres(0.001));
    EXCEPTION WHEN internal_error THEN
        RETURN a;
    END;
END;
$$;

-- ST_Split of a line. A blade that partly runs along the line raises
-- "Splitter line has linear intersection with input": retry with the
-- shared parts removed from the blade, else return the line unsplit
-- (as a collection, like ST_Split).
-- PostGIS reports GEOS / liblwgeom errors as SQLSTATE XX000 (internal_error).
CREATE OR REPLACE FUNCTION geos_safe_split(g geometry, blade geometry)
RETURNS geometry
LANGUAGE plpgsql
STABLE
STRICT
PARALLEL UNSAFE
AS $$
BEGIN
    BEGIN
        RETURN ST_Split(g, blade);
    EXCEPTION WHEN internal_error THEN
        NULL;
    END;
    BEGIN
        RETURN ST_Split(g, ST_Difference(blade, g));
    EXCEPTION WHEN internal_error THEN
        RETURN ST_ForceCollection(g);
    END;
END;
$$;

-- Union of a geometry collection (ST_UnaryUnion). On a GEOS error: retried on a
-- 1 mm grid, then with every part repaired (ST_MakeValid) on a 1 mm and a 1 cm
-- grid. There is no neutral fallback for a union: the last attempt may abort.
CREATE OR REPLACE FUNCTION geos_safe_union(g geometry)
RETURNS geometry
LANGUAGE plpgsql
STABLE
STRICT
PARALLEL UNSAFE
AS $$
DECLARE
    valid geometry;
BEGIN
    BEGIN
        RETURN ST_UnaryUnion(g);
    EXCEPTION WHEN internal_error THEN
        NULL;
    END;
    BEGIN
        RETURN ST_UnaryUnion(g, metres(0.001));
    EXCEPTION WHEN internal_error THEN
        NULL;
    END;
    SELECT ST_Collect(ST_MakeValid(d.geom)) INTO valid FROM ST_Dump(g) AS d;
    BEGIN
        RETURN ST_UnaryUnion(valid, metres(0.001));
    EXCEPTION WHEN internal_error THEN
        RAISE NOTICE 'geos_safe_union: retrying on a 1 cm grid';
    END;
    RETURN ST_UnaryUnion(valid, metres(0.01));
END;
$$;
