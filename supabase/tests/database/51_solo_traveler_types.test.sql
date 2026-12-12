-- Founder review (slide 12): solo setup asks "What kind of traveler are you?" (R-351). Solo trips keep up
-- to 2 traveler types, crews keep none, and pick_content prefers content tagged with one (R-352).
BEGIN;
\ir ../_helpers.psql
SELECT plan(8);

SELECT tests.create_user('cap', 30);
CREATE FUNCTION pg_temp.setup(p_mode text, p_extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    -- Solo is a Window Seat since the Dec 2026 room table (Q39); a crew is a Going on a Trip.
    'room', CASE WHEN p_mode = 'solo' THEN 'window_seat' ELSE 'trip' END, 'playMode', p_mode, 'name', 'Lisbon Solo', 'destination', 'Lisbon, Portugal',
    'country', 'PT', 'city', 'Lisbon', 'startDate', current_date + 20, 'endDate', current_date + 23,
    'preflightDays', 0, 'vibe', 'chill', 'homeTz', 'UTC', 'tripTz', 'Europe/Lisbon',
    'crowningAt', ((current_date + 23) + time '12:00') AT TIME ZONE 'Europe/Lisbon',
    'crowningPlace', 'The terrace') || p_extra
$$;
GRANT EXECUTE ON FUNCTION pg_temp.setup(text, jsonb) TO PUBLIC;
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p $$;
GRANT EXECUTE ON FUNCTION pg_temp.id(text) TO PUBLIC;

SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'solo', public.create_trip_v2(pg_temp.setup('solo', '{"travelerTypes": ["foodie", "explorer"]}'));
INSERT INTO ids SELECT 'crew', public.create_trip_v2(pg_temp.setup('crew', '{"travelerTypes": ["foodie"]}'));
INSERT INTO ids SELECT 'none', public.create_trip_v2(pg_temp.setup('solo'));
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('solo', '{"travelerTypes": ["foodie", "explorer", "chill"]}'))$$,
                   'Pick up to 2 traveler types', 'at most 2 traveler types');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('solo', '{"travelerTypes": ["astronaut"]}'))$$,
                   'Pick up to 2 traveler types', 'only the listed traveler types');
SELECT tests.clear_authentication();

SELECT ok((SELECT traveler_types @> ARRAY['foodie', 'explorer'] AND cardinality(traveler_types) = 2
           FROM public.trips WHERE id = pg_temp.id('solo')), 'a solo trip keeps its traveler types');
SELECT is((SELECT traveler_types FROM public.trips WHERE id = pg_temp.id('crew')), '{}'::text[],
          'a crew trip has none (the question is solo only)');
SELECT is((SELECT traveler_types FROM public.trips WHERE id = pg_temp.id('none')), '{}'::text[],
          'skipping it is allowed on the server (older apps)');
SELECT throws_ok($$UPDATE public.trips SET traveler_types = ARRAY['astronaut'] WHERE id = pg_temp.id('solo')$$,
                 '23514', NULL, 'the table refuses an unknown type');

-- A fresh journal prompt for foodies and one for night owls: a foodie's trip gets a foodie prompt.
INSERT INTO public.content_items (kind, rooms, modes, vibe, body)
VALUES ('journal_prompt', '{trip,window_seat}', '{solo,trip}', 'foodie', 'Rate today''s best bite from 1 to 10.'),
       ('journal_prompt', '{trip,window_seat}', '{solo,trip}', 'night_owl', 'Where did the night take you?');
UPDATE public.trips SET traveler_types = ARRAY['foodie'] WHERE id = pg_temp.id('solo');
SELECT is((SELECT vibe FROM public.content_items
           WHERE id = trip_private.pick_content(pg_temp.id('solo'), 'journal_prompt', NULL, 'seed-1')),
          'foodie', 'a foodie''s journal prompt follows their traveler type (R-352)');
UPDATE public.trips SET traveler_types = ARRAY['night_owl'] WHERE id = pg_temp.id('solo');
SELECT is((SELECT vibe FROM public.content_items
           WHERE id = trip_private.pick_content(pg_temp.id('solo'), 'journal_prompt', NULL, 'seed-1')),
          'night_owl', 'and changes with it');

SELECT * FROM finish();
ROLLBACK;
