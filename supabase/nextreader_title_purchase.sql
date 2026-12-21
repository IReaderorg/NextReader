-- Optional operator migration for the existing IReader Auth project.
-- Prerequisites: 001_profile_gamification.sql and 008_security_hardening.sql.
-- Run only after reviewing any accounts with several active titles. The
-- unique index deliberately stops the migration rather than choosing for them.
BEGIN;

CREATE UNIQUE INDEX IF NOT EXISTS nextreader_one_active_title
    ON public.user_titles (user_id) WHERE is_active IS TRUE;

-- Leave IReader's functions and role grants in place. This entry point adds
-- per-account serialization, an ownership check and fixed server-side prices.
-- It runs with the caller's existing grants and never accepts a user ID.
CREATE OR REPLACE FUNCTION public.nextreader_title_purchase(
    p_title_id text, p_cost integer, p_confirm boolean DEFAULT false
) RETURNS jsonb
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    owner_id uuid := auth.uid();
    price integer;
    outcome jsonb;
BEGIN
    IF owner_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
    END IF;
    IF p_confirm IS NOT TRUE THEN
        RETURN pg_catalog.jsonb_build_object('version', 1, 'user_id', owner_id);
    END IF;
    price := CASE p_title_id
        WHEN 'title_bookworm' THEN 100
        WHEN 'title_night_owl' THEN 150
        WHEN 'title_speed_reader' THEN 300
        WHEN 'title_literary_legend' THEN 500
        WHEN 'title_reading_deity' THEN 1000
        WHEN 'title_streak_master' THEN 200
        WHEN 'title_chapter_hunter' THEN 50
        WHEN 'title_genre_explorer' THEN 75
    END;
    IF price IS NULL OR price IS DISTINCT FROM p_cost THEN
        RETURN pg_catalog.jsonb_build_object('ok', false, 'reason', 'INVALID_ITEM');
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('nextreader:title:' || owner_id::text, 0)
    );
    IF EXISTS (
        SELECT 1 FROM public.user_titles
        WHERE user_id = owner_id AND title_id = p_title_id
    ) THEN
        RETURN pg_catalog.jsonb_build_object('ok', false, 'reason', 'ALREADY_OWNED');
    END IF;
    outcome := public.spend_stones('TITLE'::text, p_title_id, price)::jsonb;
    IF outcome->>'ok' = 'true' AND NOT EXISTS (
        SELECT 1 FROM public.user_titles
        WHERE user_id = owner_id AND title_id = p_title_id
    ) THEN
        RAISE EXCEPTION 'Missing title after debit';
    END IF;
    RETURN outcome;
END;
$$;

REVOKE ALL ON FUNCTION public.nextreader_title_purchase(text, integer, boolean)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.nextreader_title_purchase(text, integer, boolean)
    TO authenticated;
COMMIT;
