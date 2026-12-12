-- Explicit-PDF follow-up (Dec 2026): the public guide names the saved destination ("Your guide to
-- [place]", physical PDF page 5, Q43(b)), and the AI generator gets the history of the kind it
-- writes for every player in the trip (physical PDF page 8, "what each player already got").
BEGIN;
\ir ../_helpers.psql
SELECT plan(31);

SELECT tests.create_user('cap', 30);
SELECT tests.create_user('p' || n, 25) FROM generate_series(1, 11) n;
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION pg_temp.id(text) TO PUBLIC;

-- ---------------------------------------------------------------- generator history (p.8)
-- A full Going on a Trip crew in Pre-Flight (3 days, the middle one today), as the wizard makes it.
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'trip', public.create_trip_v2(jsonb_build_object(
  'room', 'trip', 'playMode', 'crew', 'name', 'QA generator', 'destination', 'Lisbon, Portugal', 'country', 'PT',
  'cultures', '["PT"]'::jsonb, 'startDate', current_date + 2, 'endDate', current_date + 8, 'vibe', 'chill',
  'homeTz', 'UTC', 'tripTz', 'UTC', 'preflightDays', 3,
  'crowningAt', ((current_date + 8) + time '12:00') AT TIME ZONE 'UTC', 'crowningPlace', 'The terrace'));
SELECT tests.clear_authentication();
SELECT tests.add_member(pg_temp.id('trip'), tests.user_id('p' || n)) FROM generate_series(1, 11) n;
-- p1 answers today's Answer card: a player's own words must never reach the generator.
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT public.post_answer_card((SELECT id FROM public.trip_schedule WHERE trip_id = pg_temp.id('trip') AND kind = 'answer_card'
                                  AND user_id = tests.user_id('p1') AND opens_at <= now() AND closes_at > now()),
                               'QA-PRIVATE pastel de nata at sunrise');
SELECT tests.clear_authentication();
CREATE TEMP TABLE needs AS SELECT trip_private.content_gen_needs(pg_temp.id('trip')) AS n;
SELECT is((SELECT count(*)::int FROM needs, jsonb_array_elements(n->'recent') r WHERE r->>'kind' = 'answer_card'),
          (SELECT count(DISTINCT (left(coalesce(s.tailored_text, c.body), 220), c.layer, c.task_type))::int
           FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('trip') AND c.kind = 'answer_card'),
          'the Answer cards every player was dealt reach the generator, though other kinds open later');
SELECT ok((SELECT count(*) > 0 FROM needs, jsonb_array_elements(n->'recent') r WHERE r->>'kind' = 'answer_card'),
          'so "No repeats of" is not empty for the kind written first');
SELECT ok((SELECT bool_and(EXISTS (
             SELECT 1 FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
             WHERE s.trip_id = pg_temp.id('trip') AND c.kind = r->>'kind'
               AND left(coalesce(s.tailored_text, c.body), 220) = r->>'text'
          )) FROM needs, jsonb_array_elements(n->'recent') r), 'history sends the prompt body as dealt, without its title');
SELECT ok((SELECT n::text NOT LIKE '%QA-PRIVATE%' FROM needs), 'library text only: no player answers');
SELECT ok((SELECT bool_and(r ?& ARRAY['kind', 'text', 'layer', 'task_type']) FROM needs, jsonb_array_elements(n->'recent') r),
          'each item keeps its kind, text, layer and task type');

-- ---------------------------------------------------------------- public guide place (p.5)
-- A Window Seat in Trip Season with tonight's journal written, saved the way the wizard saves it.
INSERT INTO ids SELECT 'ws', tests.create_trip(tests.user_id('cap'), -2, 5, 'a2c', 'UTC', 'Europe/Lisbon');
UPDATE public.trips SET room = 'window_seat', play_mode = 'solo', arrived_at = now() - interval '2 days',
  destination = 'Lisbon, Portugal', cultures = '{PT}' WHERE id = pg_temp.id('ws');
-- A solo Show Your Culture in its experience days (the showcase page).
INSERT INTO ids SELECT 'show', tests.create_trip(tests.user_id('cap'), -1, 3, 'a2c', 'UTC', NULL);
UPDATE public.trips SET room = 'show_culture', play_mode = 'solo', destination = 'Mexico', cultures = '{MX}'
WHERE id = pg_temp.id('show');
-- Tonight's prompt is out (days already past when the fixture moved the dates have no content).
UPDATE public.trip_schedule SET opens_at = now() - interval '1 hour', closes_at = now() + interval '1 day'
WHERE trip_id IN (pg_temp.id('ws'), pg_temp.id('show')) AND kind = 'journal_prompt' AND day = current_date;
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT public.write_journal(s.id, 'A quiet morning by the river.') FROM public.trip_schedule s
WHERE s.trip_id IN (pg_temp.id('ws'), pg_temp.id('show')) AND s.kind = 'journal_prompt' AND s.opens_at <= now() AND s.closes_at > now();
CREATE TEMP TABLE tok AS SELECT k, public.publish_guide(pg_temp.id(k), true) AS t FROM (VALUES ('ws'), ('show')) v(k);
GRANT SELECT ON tok TO PUBLIC;
SELECT tests.clear_authentication();
SELECT is((SELECT DISTINCT place FROM public.public_guide((SELECT t FROM tok WHERE k = 'ws'))), 'Lisbon, Portugal',
          'a Window Seat guide names the saved destination, not the culture code');
SELECT is((SELECT DISTINCT place FROM public.public_guide((SELECT t FROM tok WHERE k = 'show'))), 'MX',
          'a showcase page keeps its culture, as before');
SELECT is((SELECT DISTINCT title FROM public.public_guide((SELECT t FROM tok WHERE k = 'ws'))), 'Test Trip',
          'the trip name still comes with it');

-- A published postcard can be read by its recipient through the service-backed public route.
SELECT ok(EXISTS (SELECT 1 FROM public.public_guide((SELECT t FROM tok WHERE k = 'show')) WHERE body = 'A quiet morning by the river.'),
          'the published culture postcard contains its saved note');
SELECT tests.authenticate_as_anon();
SELECT throws_like($$SELECT public.heart_culture_postcard((SELECT t FROM tok WHERE k = 'show'), true)$$,
                   '%permission denied%', 'a signed-out recipient cannot write a reaction');
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT ok(NOT public.my_culture_postcard_heart((SELECT t FROM tok WHERE k = 'show')), 'a nonmember starts with no heart');
SELECT ok(public.heart_culture_postcard((SELECT t FROM tok WHERE k = 'show'), true), 'a signed-in nonmember with the link hearts the postcard');
SELECT ok(public.heart_culture_postcard((SELECT t FROM tok WHERE k = 'show'), true), 'the same request can be retried');
SELECT ok(public.my_culture_postcard_heart((SELECT t FROM tok WHERE k = 'show')), 'the same viewer reads the saved heart');
SELECT throws_like($$SELECT public.heart_culture_postcard((SELECT t FROM tok WHERE k = 'ws'), true)$$,
                   '%not shared%', 'a Window Seat guide cannot receive a postcard heart');
SELECT throws_like($$SELECT public.heart_culture_postcard(repeat('a', 24), true)$$,
                   '%not shared%', 'an unknown link cannot receive a heart');
SELECT tests.authenticate_as(tests.user_id('p2'));
SELECT ok(NOT public.my_culture_postcard_heart((SELECT t FROM tok WHERE k = 'show')), 'a different viewer cannot read the first viewer’s reaction');
SELECT tests.clear_authentication();
SELECT is((SELECT count(*)::int FROM trip_private.culture_postcard_hearts), 1, 'retry writes only one heart');
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT public.publish_guide(pg_temp.id('show'), false);
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT throws_like($$SELECT public.heart_culture_postcard((SELECT t FROM tok WHERE k = 'show'), false)$$,
                   '%not shared%', 'unpublishing also closes reactions on the old link');
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT public.publish_guide(pg_temp.id('show'), true);
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT ok(NOT public.heart_culture_postcard((SELECT t FROM tok WHERE k = 'show'), false), 'the recipient can remove their heart');
SELECT ok(NOT public.my_culture_postcard_heart((SELECT t FROM tok WHERE k = 'show')), 'removal persists too');

-- Existing 21+ access remains separate from the shared schedule's clean deck.
SELECT tests.clear_authentication();
UPDATE public.trips SET vibe = 'party' WHERE id = pg_temp.id('trip');
UPDATE public.player_private SET dob = (current_date - interval '20 years 1 month')::date
WHERE user_id = tests.user_id('p2');
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT ok(NOT trip_private.is_approved_adult(pg_temp.id('trip'), auth.uid()), 'a player aged 21+ needs Captain approval in Party');
SELECT throws_like($$SELECT trip_private.approve_adult_player(pg_temp.id('trip'), auth.uid(), true)$$,
                   '%Captain only%', 'a player cannot approve themselves');
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT throws_like($$SELECT trip_private.approve_adult_player(pg_temp.id('trip'), tests.user_id('p2'), true)$$,
                   '%21 or older%', 'the Captain cannot approve an under-21 player');
SELECT lives_ok($$SELECT trip_private.approve_adult_player(pg_temp.id('trip'), tests.user_id('p1'), true)$$,
                'the Captain can approve an eligible player');
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT ok(trip_private.is_approved_adult(pg_temp.id('trip'), auth.uid()), 'the approved 21+ member can access existing Party content');
SELECT ok(NOT trip_private.is_approved_adult(pg_temp.id('trip'), tests.user_id('p2')), 'another player’s approval cannot be queried');
SELECT tests.clear_authentication();
SELECT ok(NOT trip_private.content_fits(jsonb_populate_record(NULL::public.content_items,
            '{"active":true,"rooms":["trip"],"modes":["trip"],"alcohol":true,"min_age":21}'), t),
          'Party keeps 21+ drinking cards out of the shared schedule') FROM public.trips t WHERE id = pg_temp.id('trip');
UPDATE public.player_private SET no_alcohol = true WHERE user_id = tests.user_id('p1');
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT ok(NOT trip_private.is_approved_adult(pg_temp.id('trip'), auth.uid()), 'opting out removes access to adult content');
SELECT tests.clear_authentication();
UPDATE public.player_private SET no_alcohol = false WHERE user_id = tests.user_id('p1');
UPDATE public.trips SET vibe = 'family' WHERE id = pg_temp.id('trip');
SELECT ok(NOT trip_private.content_fits(jsonb_populate_record(NULL::public.content_items,
            '{"active":true,"rooms":["trip"],"modes":["trip"],"alcohol":true,"min_age":18}'), t),
          'Family schedule does not deal drinking cards') FROM public.trips t WHERE id = pg_temp.id('trip');
SELECT tests.authenticate_as(tests.user_id('p1'));
SELECT ok(NOT trip_private.is_approved_adult(pg_temp.id('trip'), auth.uid()), 'Family keeps an approved adult out of the 21+ path');

SELECT * FROM finish();
ROLLBACK;
