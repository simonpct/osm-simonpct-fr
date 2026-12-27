----------------------------------------------------------------------
-- helper/crossing_marking.sql
--
-- Single source of truth: does a crossing have markings, and which ones?
--
-- crossing_marking_style(crossing, crossing:markings, crossing_ref, crossing:signals)
-- returns one of
--   'zebra' | 'ladder' | 'pictograms' | 'dots' | 'dashed' | 'solid' | 'double_solid'
--                       marked crossing, value = marking style / stroke
--   'no'                explicitly or implicitly unmarked
--   'surface'           crossing:markings=surface (coloured surface, no lines)
--   NULL                no indication at all (= unmarked)
--
-- p_default (France): the style of a real crossing (highway=crossing node or *=crossing way)
-- whose style is not specified: 'zebra', or 'pictograms' on a cycleway (crossing_default_style).
-- It covers a missing or "yes" crossing:markings, uncontrolled, marked and signalised crossings.
-- crossing:markings=no, crossing=unmarked/informal/no still mean unmarked. NULL (the default,
-- for objects that are not crossings) keeps the upstream rules below.
--
-- Precedence:
--   1. crossing:markings decides on its own. "yes" (or an unknown value) means marked
--      with unspecified style: zebra if crossing/crossing_ref say zebra, else dashed.
--   2. Without crossing:markings (deprecated fallbacks):
--      crossing=unmarked -> no; crossing=zebra* / crossing_ref=zebra* -> zebra;
--      crossing=marked -> dashed.
--   3. Signal-controlled implies markings: crossing:signals=yes/separate,
--      crossing=traffic_signals or a signalised crossing_ref (pelican, toucan,
--      puffin, pegasus) -> dashed.
--   4. Anything else (e.g. crossing=uncontrolled, informal) -> NULL (unmarked).
--
-- crossing_has_markings(...) = style is a real marking (not no/surface/NULL).
-- Both are IMMUTABLE SQL functions and get inlined by the planner.
----------------------------------------------------------------------

CREATE OR REPLACE FUNCTION crossing_default_style(p_highway text)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
AS $$
    SELECT CASE WHEN p_highway = 'cycleway' THEN 'pictograms' ELSE 'zebra' END
$$;

CREATE OR REPLACE FUNCTION crossing_marking_style(
    p_crossing text,
    p_markings text,
    p_crossing_ref text,
    p_signals text,
    p_default text DEFAULT NULL
)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
AS $$
    SELECT CASE
        -- 1. crossing:markings
        WHEN m IS NOT NULL THEN
            CASE
                WHEN m = 'no' THEN 'no'
                WHEN m = 'surface' THEN 'surface'
                WHEN m LIKE 'zebra%' THEN 'zebra'
                WHEN m LIKE 'ladder%' THEN 'ladder'
                WHEN m LIKE 'pictograms%' THEN 'pictograms'
                WHEN m = 'dots' THEN 'dots'
                WHEN m = 'dashes' THEN 'dashed'
                WHEN m = 'lines' THEN 'solid'
                WHEN m = 'lines:paired' THEN 'double_solid'
                WHEN c LIKE 'zebra%' OR r LIKE 'zebra%' THEN 'zebra'
                ELSE COALESCE(p_default, 'dashed')
            END
        -- 2. deprecated crossing=marked/unmarked/zebra, crossing_ref=zebra
        WHEN c = 'unmarked' THEN 'no'
        WHEN c LIKE 'zebra%' OR r LIKE 'zebra%' THEN 'zebra'
        WHEN c IN ('informal', 'no') THEN NULL
        WHEN p_default IS NOT NULL THEN p_default
        WHEN c = 'marked' THEN 'dashed'
        -- 3. signal-controlled crossings
        WHEN s IN ('yes', 'separate')
          OR c = 'traffic_signals'
          OR r IN ('pelican', 'toucan', 'puffin', 'pegasus')
        THEN 'dashed'
        ELSE NULL
    END
    FROM (
        SELECT
            NULLIF(btrim(p_crossing), '') AS c,
            NULLIF(btrim(p_markings), '') AS m,
            NULLIF(btrim(p_crossing_ref), '') AS r,
            NULLIF(btrim(p_signals), '') AS s
    ) t
$$;

CREATE OR REPLACE FUNCTION crossing_has_markings(
    p_crossing text,
    p_markings text,
    p_crossing_ref text,
    p_signals text,
    p_default text DEFAULT NULL
)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
AS $$
    SELECT COALESCE(
        crossing_marking_style(p_crossing, p_markings, p_crossing_ref, p_signals, p_default)
            NOT IN ('no', 'surface'),
        false
    )
$$;
