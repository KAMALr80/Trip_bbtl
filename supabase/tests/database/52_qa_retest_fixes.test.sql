-- QA retest (2026-11-30): a deleted account's points stay on the board (F-01) but never win the
-- crown, the Photo Wall shows the new engine's approved quest photos (R-03, R-04, R-05, D-04), and
-- the Test Lab can move day tags forward without a duplicate key (P-14, TL-03).
BEGIN;
\ir ../_helpers.psql
SELECT plan(13);

SELECT tests.create_user('cap', 30);
SELECT tests.create_user('pl', 30);
SELECT tests.create_user('gone', 30);
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p $$;
INSERT INTO ids SELECT 'trip', tests.create_trip(tests.user_id('cap'), -1, 5, 'a2c', 'UTC', 'UTC');
INSERT INTO ids VALUES ('cap', tests.user_id('cap')), ('pl', tests.user_id('pl')), ('gone', tests.user_id('gone'));
SELECT tests.add_member(pg_temp.id('trip'), pg_temp.id('pl'));
SELECT tests.add_member(pg_temp.id('trip'), pg_temp.id('gone'));

-- F-01 ----------------------------------------------------------------------------------------
INSERT INTO public.points_ledger (trip_id, user_id, season, source, points, status, source_ref) VALUES
  (pg_temp.id('trip'), pg_temp.id('gone'), 'trip_season', 'daily_card', 20, 'approved', NULL),
  (pg_temp.id('trip'), pg_temp.id('gone'), 'trip_season', 'sealed_quest', 2, 'pending', NULL),
  (pg_temp.id('trip'), pg_temp.id('pl'), 'trip_season', 'daily_card', 2, 'approved', NULL);
DELETE FROM auth.users WHERE id = pg_temp.id('gone');

SELECT is((SELECT count(*)::int FROM public.trip_members WHERE trip_id = pg_temp.id('trip') AND user_id = pg_temp.id('gone')), 0,
          'the deleted player has left the crew');
SELECT is((SELECT points FROM trip_private.standings(pg_temp.id('trip'), 'trip_season') WHERE user_id = pg_temp.id('gone')), 20,
          'their approved points stay on the board (pending ones do not count)');
SELECT is((SELECT rank FROM trip_private.standings(pg_temp.id('trip'), 'trip_season') WHERE user_id = pg_temp.id('gone')), 1,
          'and still rank');
SELECT is((SELECT count(*)::int FROM trip_private.standings(pg_temp.id('trip'), 'trip_season')), 3,
          'next to every crew member, each once');
SELECT is((SELECT count(*)::int FROM trip_private.standings(pg_temp.id('trip'), 'preflight') WHERE user_id = pg_temp.id('gone')), 0,
          'only in the season they scored in');
SELECT trip_private.crown_season(pg_temp.id('trip'), 'trip_season', 'fallback');
SELECT is((SELECT array_agg(user_id) FROM public.trip_crowns WHERE trip_id = pg_temp.id('trip') AND season = 'trip_season'),
          ARRAY[pg_temp.id('pl')], 'the crown goes to the top crew member, not the deleted account');

-- Photo Wall ----------------------------------------------------------------------------------
INSERT INTO ids SELECT x.k, gen_random_uuid() FROM (VALUES ('s1'), ('s2'), ('s3'), ('s4'), ('p_ok'), ('p_wait'), ('p_flag'), ('p_hidden')) x(k);
INSERT INTO public.trip_schedule (id, trip_id, kind, slot, user_id, day, opens_at, points)
SELECT pg_temp.id(k), pg_temp.id('trip'), 'sealed_quest', 'qa-' || k, pg_temp.id('pl'), current_date, now() - interval '1 day', 10
FROM unnest(ARRAY['s1', 's2', 's3', 's4']) k;
INSERT INTO public.proofs (id, trip_id, user_id, schedule_id, source, photo_path, crew_status, expires_at) VALUES
  (pg_temp.id('p_ok'), pg_temp.id('trip'), pg_temp.id('pl'), pg_temp.id('s1'), 'sealed_quest', pg_temp.id('trip') || '/pl/ok.jpg', 'approved', now() + interval '1 day'),
  (pg_temp.id('p_wait'), pg_temp.id('trip'), pg_temp.id('pl'), pg_temp.id('s2'), 'sealed_quest', pg_temp.id('trip') || '/pl/wait.jpg', 'waiting', now() + interval '1 day'),
  (pg_temp.id('p_flag'), pg_temp.id('trip'), pg_temp.id('pl'), pg_temp.id('s3'), 'sealed_quest', pg_temp.id('trip') || '/pl/flag.jpg', 'approved', now() + interval '1 day'),
  (pg_temp.id('p_hidden'), pg_temp.id('trip'), pg_temp.id('pl'), pg_temp.id('s4'), 'sealed_quest', pg_temp.id('trip') || '/pl/hidden.jpg', 'approved', now() + interval '1 day');
INSERT INTO public.photo_moderation (proof_id, trip_id, uploader_id, status)
VALUES (pg_temp.id('p_flag'), pg_temp.id('trip'), pg_temp.id('pl'), 'flagged');
INSERT INTO public.photo_removed (trip_id, photo_path, removed_by)
VALUES (pg_temp.id('trip'), pg_temp.id('trip') || '/pl/hidden.jpg', pg_temp.id('cap'));

SELECT tests.authenticate_as(pg_temp.id('cap'));
SELECT is((SELECT array_agg(proof_id) FROM public.trip_photos(pg_temp.id('trip')) WHERE source = 'proof'),
          ARRAY[pg_temp.id('p_ok')],
          'the Captain sees the approved quest photo, not the waiting, flagged or hidden ones');
SELECT is((SELECT day_date FROM public.trip_photos(pg_temp.id('trip')) WHERE proof_id = pg_temp.id('p_ok')), current_date,
          'filed under the day it was played');
SELECT tests.authenticate_as(pg_temp.id('pl'));
SELECT is((SELECT count(*)::int FROM public.trip_photos(pg_temp.id('trip')) WHERE source = 'proof'), 2,
          'the uploader also sees their own flagged photo (as everywhere else)');
SELECT tests.authenticate_as(pg_temp.id('cap'));
SELECT lives_ok($$ SELECT public.report_proof_photo(pg_temp.id('p_ok'), 'qa') $$,
                'a crew member can report a wall photo by its proof id');
SELECT tests.clear_authentication();
SELECT tests.create_user('outsider', 30);
SELECT tests.authenticate_as(tests.user_id('outsider'));
SELECT throws_ok($$ SELECT * FROM public.trip_photos(pg_temp.id('trip')) $$, 'Join this trip first',
                 'outsiders see no wall');
SELECT tests.clear_authentication();

-- Test Lab: moving day tags forward -------------------------------------------------------------
INSERT INTO public.trip_day_tags (trip_id, day_date, tag)
SELECT pg_temp.id('trip'), t.start_date + n, 'Explore' FROM public.trips t, generate_series(0, 4) n WHERE t.id = pg_temp.id('trip');
SELECT lives_ok($$ SELECT trip_private.lab_move_itinerary(pg_temp.id('trip'), 2) $$,
                'tags move forward onto dates that other tags still hold');
SELECT is((SELECT array_agg(day_date - t.start_date ORDER BY day_date) FROM public.trip_day_tags d JOIN public.trips t ON t.id = d.trip_id
           WHERE d.trip_id = pg_temp.id('trip')),
          ARRAY[2, 3, 4, 5, 6], 'every tag moved by two days, none lost');

SELECT * FROM finish();
ROLLBACK;
