-- Founder Flow Add-on, Dec 2026 · Phase 1 (A1, A2, A3, A5; A4 is app-only):
--   A1 Pre-Flight 1–7 days or Skip; a new call night needs 2+ Pre-Flight days; legacy trips keep theirs.
--   A2 A Learn card every Pre-Flight day, "Got it" = 1 point once; the quiz stays on question days.
--   A3 A Window Seat crew keeps up to 2 traveler types, and content follows them.
--   A5 Room questions in the wrap-up for new trips; existing trips keep theirs.
BEGIN;
\ir ../_helpers.psql
SELECT plan(40);

SELECT tests.create_user('cap', 30);
SELECT tests.create_user('pl', 30);
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p $$;
GRANT EXECUTE ON FUNCTION pg_temp.id(text) TO PUBLIC;
-- A setup for create_trip_v2: a trip starting in p_start days, home time UTC.
CREATE FUNCTION pg_temp.setup(p_room text, p_mode text, p_start int, p_extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'room', p_room, 'playMode', p_mode, 'name', 'QA Phase 1', 'destination', 'Lisbon, Portugal',
    'country', 'PT', 'city', 'Lisbon', 'startDate', current_date + p_start, 'endDate', current_date + p_start + 3,
    'vibe', 'chill', 'homeTz', 'UTC', 'tripTz', 'UTC',
    'crowningAt', ((current_date + p_start + 3) + time '12:00') AT TIME ZONE 'UTC',
    'crowningPlace', 'The terrace') || p_extra
$$;
GRANT EXECUTE ON FUNCTION pg_temp.setup(text, text, int, jsonb) TO PUBLIC;
-- A call night on the evening before the trip (inside a 1+ day Pre-Flight).
CREATE FUNCTION pg_temp.night(p_start int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_array(jsonb_build_object('startsAt', ((current_date + p_start - 1) + time '19:00') AT TIME ZONE 'UTC'))
$$;
GRANT EXECUTE ON FUNCTION pg_temp.night(int) TO PUBLIC;

-- ---------------------------------------------------------------- A1 · Pre-Flight length
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'skip', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 0, "preflightSkipped": true}'));
INSERT INTO ids SELECT 'one', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 1}'));
INSERT INTO ids SELECT 'two', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 2}'));
INSERT INTO ids SELECT 'seven', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 7}'));
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 8}'))$$,
                   'Pre-Flight can be 1 to 7 days, or Skip', 'a new trip can''t have 8 Pre-Flight days');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 10}'))$$,
                   'Pre-Flight can be 1 to 7 days, or Skip', 'or 10');
SELECT is((SELECT array_agg(preflight_days ORDER BY preflight_days) FROM public.trips
           WHERE id IN (pg_temp.id('skip'), pg_temp.id('one'), pg_temp.id('two'), pg_temp.id('seven'))),
          ARRAY[0, 1, 2, 7]::smallint[], 'Skip (0), 1, 2 and 7 days are saved');
SELECT ok((SELECT preflight_skipped FROM public.trips WHERE id = pg_temp.id('skip')), 'Skip stays Skip');

-- Call nights: refused on Skip and 1 day, fine on 2.
SELECT throws_like($$SELECT public.set_call_nights(pg_temp.id('skip'), pg_temp.night(20))$$,
                   'Call night%', 'no call night when Pre-Flight is skipped');
SELECT throws_like($$SELECT public.set_call_nights(pg_temp.id('one'), pg_temp.night(20))$$,
                   'Call nights need at least 2 Pre-Flight days%', 'no new call night on a 1-day Pre-Flight');
SELECT is(public.set_call_nights(pg_temp.id('two'), pg_temp.night(20)), 1, 'a call night on a 2-day Pre-Flight');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, jsonb_build_object('preflightDays', 1, 'callNights', pg_temp.night(20))))$$,
                   'Call nights need at least 2 Pre-Flight days%', 'setup refuses a call night on 1 day too');
-- Shortening below 2 days while a call night is ahead: a clear error, nothing changes.
SELECT throws_like($$SELECT public.set_preflight(pg_temp.id('two'), 1, false)$$,
                   'Call nights need at least 2 Pre-Flight days. Remove the call nights first%',
                   'can''t shorten Pre-Flight under a call night');
SELECT is((SELECT preflight_days FROM public.trips WHERE id = pg_temp.id('two')), 2::smallint, 'the length is unchanged');
SELECT lives_ok($$SELECT public.set_call_nights(pg_temp.id('two'), pg_temp.night(20))$$,
                'saving the same call night again is fine (kept, not re-added)');
SELECT tests.clear_authentication();

-- Legacy: a trip saved with 9 Pre-Flight days and a call night on a 1-day Pre-Flight, under the old rule.
ALTER TABLE public.trips DISABLE TRIGGER trips_room_rules;
UPDATE public.trips SET preflight_days = 9 WHERE id = pg_temp.id('seven');
UPDATE public.trips SET preflight_days = 1 WHERE id = pg_temp.id('two');
ALTER TABLE public.trips ENABLE TRIGGER trips_room_rules;
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT lives_ok($$UPDATE public.trips SET end_date = end_date + 1 WHERE id = pg_temp.id('seven')$$,
                'a 9-day Pre-Flight trip still takes unrelated edits');
SELECT is((SELECT preflight_days FROM public.trips WHERE id = pg_temp.id('seven')), 9::smallint, 'and keeps its 9 days');
SELECT throws_like($$SELECT public.set_preflight(pg_temp.id('seven'), 10, false)$$,
                   'Pre-Flight can be 1 to 7 days, or Skip', 'changing it applies the new limit');
SELECT lives_ok($$SELECT public.set_preflight(pg_temp.id('seven'), 6, false)$$, 'and 6 is fine');
SELECT lives_ok($$SELECT public.set_call_nights(pg_temp.id('two'), pg_temp.night(20))$$,
                'a call night saved on a 1-day Pre-Flight can be saved again as it is');
SELECT throws_like($$SELECT public.set_call_nights(pg_temp.id('two'), pg_temp.night(20) || jsonb_build_array(jsonb_build_object('startsAt', ((current_date + 19) + time '20:00') AT TIME ZONE 'UTC')))$$,
                   'Call nights need at least 2 Pre-Flight days%', 'but it can''t get a new one');
SELECT tests.clear_authentication();

-- ---------------------------------------------------------------- A2 · Learn card
-- Pre-Flight is running: 3 days, today is the middle one.
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'pre', public.create_trip_v2(pg_temp.setup('trip', 'crew', 2, '{"preflightDays": 3}'));
INSERT INTO ids SELECT 'off', public.create_trip_v2(pg_temp.setup('window_seat', 'offline', 2, '{"preflightDays": 3}'));
SELECT tests.clear_authentication();
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('pre') AND kind = 'learn_card'), 3,
          'a Learn card every Pre-Flight day');
SELECT is((SELECT array_agg(variant ORDER BY day) FROM public.trip_schedule s
           JOIN trip_private.trip_phase_windows(pg_temp.id('pre')) w ON w.phase = 'preflight'
           WHERE s.trip_id = pg_temp.id('pre') AND s.kind = 'daily_discovery' AND s.opens_at < w.ends_at),
          ARRAY['question', 'question'], 'the Discovery quiz stays on question days (1 and 3)');
SELECT ok((SELECT bool_and(s.points = 1 AND coalesce(cardinality(c.choices), 0) = 0 AND s.tailored_text IS NOT NULL)
           FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('pre') AND s.kind = 'learn_card'),
          'each Learn card is a fact worth 1 point');
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('skip') AND kind = 'learn_card'), 0,
          'Skip has no Learn cards');
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('pre') AND kind = 'learn_card'
           AND day = (SELECT day FROM public.trip_schedule WHERE trip_id = pg_temp.id('pre') AND kind = 'daily_discovery' ORDER BY day LIMIT 1)), 1,
          'a quiz day has its Learn card too');
INSERT INTO ids SELECT 'learn', id FROM public.trip_schedule
WHERE trip_id = pg_temp.id('pre') AND kind = 'learn_card' AND opens_at <= now() AND closes_at > now();
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT is((SELECT points FROM public.answer_daily(pg_temp.id('learn'), NULL)), 1, '"Got it" gives 1 point');
SELECT throws_like($$SELECT * FROM public.answer_daily(pg_temp.id('learn'), NULL)$$, '%already played%', 'only once');
SELECT tests.clear_authentication();
SELECT is((SELECT count(*)::int || ':' || min(points) || ':' || min(season) FROM public.points_ledger
           WHERE trip_id = pg_temp.id('pre') AND source = 'learn_card'), '1:1:preflight',
          'one ledger row, 1 point, toward the Early Bird crown');
SELECT lives_ok($$SELECT trip_private.plan_trip(pg_temp.id('pre')); SELECT trip_private.plan_trip(pg_temp.id('pre'))$$,
                'planning again');
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('pre') AND kind = 'learn_card'), 3,
          'doesn''t add Learn cards twice');
INSERT INTO ids SELECT 'learn_off', id FROM public.trip_schedule
WHERE trip_id = pg_temp.id('off') AND kind = 'learn_card' AND opens_at <= now() AND closes_at > now();
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT is((SELECT points FROM public.answer_daily(pg_temp.id('learn_off'), NULL)), 0,
          'off-app play has Learn cards but no points');
SELECT tests.clear_authentication();

-- ---------------------------------------------------------------- A3 · Window Seat crew traveler types
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'ws', public.create_trip_v2(pg_temp.setup('window_seat', 'crew', 20, '{"preflightDays": 2, "travelerTypes": ["foodie", "explorer"]}'));
INSERT INTO ids SELECT 'ws0', public.create_trip_v2(pg_temp.setup('window_seat', 'crew', 20, '{"preflightDays": 2}'));
INSERT INTO ids SELECT 'crew', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 2, "travelerTypes": ["foodie"]}'));
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('window_seat', 'crew', 20, '{"preflightDays": 2, "travelerTypes": ["foodie", "explorer", "chill"]}'))$$,
                   'Pick up to 2 traveler types', 'a Window Seat crew picks at most 2');
SELECT tests.clear_authentication();
SELECT ok((SELECT traveler_types @> ARRAY['foodie', 'explorer'] AND cardinality(traveler_types) = 2 FROM public.trips WHERE id = pg_temp.id('ws')),
          'a Window Seat crew keeps its traveler types');
SELECT is((SELECT traveler_types FROM public.trips WHERE id = pg_temp.id('ws0')), '{}'::text[], 'or none');
SELECT is((SELECT traveler_types FROM public.trips WHERE id = pg_temp.id('crew')), '{}'::text[],
          'other crews still keep none');
INSERT INTO public.content_items (kind, rooms, modes, vibe, body)
VALUES ('journal_prompt', '{window_seat}', '{solo,trip}', 'foodie', 'QA: rate today''s best bite.'),
       ('journal_prompt', '{window_seat}', '{solo,trip}', 'night_owl', 'QA: where did the night go?');
UPDATE public.trips SET traveler_types = ARRAY['night_owl'] WHERE id = pg_temp.id('ws');
SELECT is((SELECT vibe FROM public.content_items WHERE id = trip_private.pick_content(pg_temp.id('ws'), 'journal_prompt', NULL, 'seed-1')),
          'night_owl', 'the crew''s journal prompts follow its traveler type');
SELECT isnt(trip_private.pick_content(pg_temp.id('ws0'), 'journal_prompt', NULL, 'seed-1'), NULL::uuid,
            'a crew with none still gets prompts');

-- ---------------------------------------------------------------- A5 · Wrap-up questions
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'culture', public.create_trip_v2(pg_temp.setup('explore_culture', 'crew', 20, '{"preflightDays": 2, "destination": "Kyoto, Japan"}'));
INSERT INTO ids SELECT 'show', public.create_trip_v2(pg_temp.setup('show_culture', 'crew', 20, '{"preflightDays": 2, "destination": "Mexico"}'));
SELECT tests.clear_authentication();
SELECT ok((SELECT array_agg(key) <@ ARRAY['never_forget', 'fav_learned', 'dish_again', 'visit_for_real']
           AND count(DISTINCT key) = 3 FROM trip_private.wrapup_questions(pg_temp.id('culture'))),
          'an Explore a Culture trip asks its own questions, three different ones');
SELECT ok((SELECT bool_or(question = 'Would you visit Japan for real?') OR NOT bool_or(key = 'visit_for_real')
           FROM trip_private.wrapup_questions(pg_temp.id('culture'))), 'naming the place');
SELECT ok((SELECT array_agg(key) <@ ARRAY['never_forget', 'know_about', 'try_at_home', 'taste_of_home']
           FROM trip_private.wrapup_questions(pg_temp.id('show'))), 'Show your culture has its own too');
SELECT ok((SELECT array_agg(key) <@ ARRAY['never_forget', 'emojis', 'best_bite', 'song', 'learned', 'funniest', 'again']
           FROM trip_private.wrapup_questions(pg_temp.id('pre'))), 'a trip room keeps the general questions');
-- A trip made before (opted out) keeps its questions and its saved answers.
UPDATE public.trips SET wrapup_by_room = false WHERE id = pg_temp.id('culture');
INSERT INTO public.wrapup_answers (trip_id, user_id, question_key, answer)
SELECT pg_temp.id('culture'), tests.user_id('cap'), key, 'saved before' FROM trip_private.wrapup_questions(pg_temp.id('culture')) WHERE idx = 1;
SELECT ok((SELECT array_agg(key) <@ ARRAY['never_forget', 'emojis', 'best_bite', 'song', 'learned', 'funniest', 'again']
           FROM trip_private.wrapup_questions(pg_temp.id('culture'))), 'an older culture trip keeps the general questions');
SELECT ok(EXISTS (SELECT 1 FROM public.wrapup_answers a JOIN trip_private.wrapup_questions(pg_temp.id('culture')) q ON q.key = a.question_key
                  WHERE a.trip_id = pg_temp.id('culture')), 'and its saved answer still matches a question');

SELECT * FROM finish();
ROLLBACK;
