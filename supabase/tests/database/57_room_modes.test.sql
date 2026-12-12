-- Dec 2026 room table (content guide, physical PDF page 3; Q39): who can play in each room. New trips
-- and mode changes follow room_rules.modes; trips saved earlier in a mode their room no longer offers
-- keep it through unrelated Captain edits; crew sizes hold on the join path (pending players count).
BEGIN;
\ir ../_helpers.psql
SELECT plan(34);

SELECT tests.create_user('cap', 30);
SELECT tests.create_user('p' || n, 25) FROM generate_series(1, 12) n;
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION pg_temp.id(text) TO PUBLIC;
-- A setup like the wizard's: trips 20 days ahead with 3 Pre-Flight days; Game Night tonight.
CREATE FUNCTION pg_temp.setup(p_room text, p_mode text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'room', p_room, 'playMode', p_mode, 'name', 'QA room modes',
    'destination', CASE WHEN p_room IN ('explore_culture', 'show_culture') THEN 'Japan' ELSE 'Lisbon, Portugal' END,
    'country', CASE WHEN p_room IN ('explore_culture', 'show_culture') THEN 'JP' ELSE 'PT' END,
    'startDate', current_date + CASE WHEN p_room = 'game_night' THEN 0 ELSE 20 END,
    'endDate', current_date + CASE WHEN p_room = 'game_night' THEN 0 ELSE 23 END,
    'vibe', 'chill', 'homeTz', 'UTC', 'tripTz', 'UTC',
    'preflightDays', CASE WHEN p_room = 'game_night' THEN 0 ELSE 3 END,
    'crowningAt', CASE WHEN p_room = 'game_night' THEN NULL ELSE ((current_date + 23) + time '12:00') AT TIME ZONE 'UTC' END,
    'crowningPlace', 'The terrace',
    -- the wizard sends the picked country as the culture (toSetupPayload)
    'cultures', CASE WHEN p_room IN ('explore_culture', 'show_culture') THEN '["JP"]'::jsonb ELSE '["PT"]'::jsonb END,
    'travelerTypes', CASE WHEN p_mode = 'solo' THEN '["foodie"]'::jsonb ELSE '[]'::jsonb END)
$$;
GRANT EXECUTE ON FUNCTION pg_temp.setup(text, text) TO PUBLIC;
-- A player joins with the trip code, as the app's Join room does.
CREATE FUNCTION pg_temp.join(p_handle text, p_k text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v_code text := tests.join_code(pg_temp.id(p_k)); v uuid;
BEGIN
  PERFORM tests.authenticate_as(tests.user_id(p_handle));
  v := public.join_trip(v_code);
  PERFORM tests.clear_authentication();
  RETURN v;
END $$;

-- ---------------------------------------------------------------- new trips: the room table
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT lives_ok($$INSERT INTO ids SELECT 'trip', public.create_trip_v2(pg_temp.setup('trip', 'crew'))$$,
                'Going on a Trip: a crew on the app');
SELECT lives_ok($$INSERT INTO ids SELECT 'ws_solo', public.create_trip_v2(pg_temp.setup('window_seat', 'solo'))$$,
                'Window Seat: solo');
SELECT lives_ok($$INSERT INTO ids SELECT 'ws_crew', public.create_trip_v2(pg_temp.setup('window_seat', 'crew'))$$,
                'Window Seat: a crew on the app');
SELECT lives_ok($$INSERT INTO ids SELECT 'ws_off', public.create_trip_v2(pg_temp.setup('window_seat', 'offline'))$$,
                'Window Seat: friends off the app (p.3 "Off-app friends: Yes")');
SELECT lives_ok($$INSERT INTO ids SELECT 'explore', public.create_trip_v2(pg_temp.setup('explore_culture', 'crew'))$$,
                'Explore a Culture: a crew on the app');
SELECT lives_ok($$INSERT INTO ids SELECT 'show_solo', public.create_trip_v2(pg_temp.setup('show_culture', 'solo'))$$,
                'Show Your Culture: just me');
SELECT lives_ok($$INSERT INTO ids SELECT 'show_crew', public.create_trip_v2(pg_temp.setup('show_culture', 'crew'))$$,
                'Show Your Culture: a crew');
SELECT lives_ok($$INSERT INTO ids SELECT 'gn_crew', public.create_trip_v2(pg_temp.setup('game_night', 'crew'))$$,
                'Game Night: everyone on their own phone');
SELECT lives_ok($$INSERT INTO ids SELECT 'gn_off', public.create_trip_v2(pg_temp.setup('game_night', 'offline'))$$,
                'Game Night: one phone, friends off the app');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('trip', 'solo'))$$, 'Choose who''s playing',
                   'Going on a Trip has no "Just me"');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('trip', 'offline'))$$, 'Choose who''s playing',
                   'Going on a Trip has no off-app friends');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('explore_culture', 'solo'))$$, 'Choose who''s playing',
                   'Explore a Culture has no "Just me"');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('explore_culture', 'offline'))$$, 'Choose who''s playing',
                   'Explore a Culture has no off-app friends');
SELECT throws_like($$SELECT public.create_trip_v2(pg_temp.setup('show_culture', 'offline'))$$, 'Choose who''s playing',
                   'Show Your Culture has no off-app friends');
SELECT tests.clear_authentication();
SELECT is((SELECT string_agg(i.k || '=' || t.room || '/' || t.play_mode, ',' ORDER BY i.k) FROM ids i JOIN public.trips t ON t.id = i.id),
          'explore=explore_culture/crew,gn_crew=game_night/crew,gn_off=game_night/offline,show_crew=show_culture/crew,'
          || 'show_solo=show_culture/solo,trip=trip/crew,ws_crew=window_seat/crew,ws_off=window_seat/offline,ws_solo=window_seat/solo',
          'each trip is saved in the room and mode picked');
SELECT is((SELECT cultures FROM public.trips WHERE id = pg_temp.id('show_crew')), ARRAY['JP'],
          'a Show Your Culture crew plays the one culture picked at setup');

-- Past the RPC: the trips trigger holds the same table.
SELECT throws_like($$INSERT INTO public.trips (name, destination, start_date, end_date, home_timezone, join_code, room, play_mode)
                     VALUES ('x', 'Lisbon', current_date + 20, current_date + 23, 'UTC', public.new_trip_code(), 'trip', 'solo')$$,
                   'That way of playing isn''t available%', 'a direct insert can''t make a solo Going on a Trip');
SELECT throws_like($$INSERT INTO public.trips (name, destination, start_date, end_date, home_timezone, join_code, room, play_mode)
                     VALUES ('x', 'Japan', current_date + 20, current_date + 23, 'UTC', public.new_trip_code(), 'show_culture', 'offline')$$,
                   'That way of playing isn''t available%', 'nor an off-app Show Your Culture');
SELECT throws_like($$UPDATE public.trips SET play_mode = 'solo' WHERE id = pg_temp.id('trip')$$,
                   'That way of playing isn''t available%', 'changing the mode follows the table');
SELECT throws_like($$UPDATE public.trips SET room = 'trip' WHERE id = pg_temp.id('ws_solo')$$,
                   'That way of playing isn''t available%', 'so does changing the room');

-- ---------------------------------------------------------------- trips saved before the table
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'old_solo', public.create_trip_v2(pg_temp.setup('trip', 'crew'));
INSERT INTO ids SELECT 'old_off', public.create_trip_v2(pg_temp.setup('explore_culture', 'crew'));
SELECT tests.clear_authentication();
SELECT tests.set_legacy_mode(pg_temp.id('old_solo'), 'solo');
SELECT tests.set_legacy_mode(pg_temp.id('old_off'), 'offline');
SELECT lives_ok($$UPDATE public.trips SET end_date = end_date + 1 WHERE id = pg_temp.id('old_solo')$$,
                'a solo Going on a Trip saved earlier can still change its dates');
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT lives_ok($$SELECT public.set_preflight(pg_temp.id('old_solo'), 4, false)$$, 'and its Pre-Flight (Captain Tools)');
SELECT lives_ok($$SELECT public.set_crowning_night(pg_temp.id('old_solo'), ((current_date + 24) + time '18:00') AT TIME ZONE 'UTC', 'The rooftop', NULL)$$,
                'and its crowning night (Captain Tools)');
SELECT lives_ok($$SELECT public.set_preflight(pg_temp.id('old_off'), 5, false)$$, 'an off-app Explore a Culture saved earlier can still change its Pre-Flight');
SELECT tests.clear_authentication();
SELECT lives_ok($$UPDATE public.trips SET focuses = '{food}' WHERE id = pg_temp.id('old_off')$$, 'and its focuses');
SELECT is((SELECT string_agg(room || '/' || play_mode || '/' || preflight_days, ',' ORDER BY room) FROM public.trips
           WHERE id IN (pg_temp.id('old_solo'), pg_temp.id('old_off'))),
          'explore_culture/offline/5,trip/solo/4', 'both keep their saved mode; nothing is converted');
SELECT ok((SELECT count(*) > 0 FROM public.trip_schedule WHERE trip_id = pg_temp.id('old_solo') AND kind = 'learn_card'),
          'and the old trip is still planned after the edits');

-- ---------------------------------------------------------------- crew sizes on the join path
SELECT pg_temp.join('p' || n, 'trip') FROM generate_series(1, 11) n;
SELECT is((SELECT count(*)::int FROM public.trip_members WHERE trip_id = pg_temp.id('trip')), 12,
          'Going on a Trip: 12 with the Captain (joiners wait for approval and still count)');
SELECT throws_like($$SELECT pg_temp.join('p12', 'trip')$$, '%full (12 players max)%', 'a 13th player is refused');
SELECT pg_temp.join('p' || n, 'ws_crew') FROM generate_series(1, 3) n;
SELECT is((SELECT count(*)::int FROM public.trip_members WHERE trip_id = pg_temp.id('ws_crew')), 4,
          'Window Seat: 4 in all, the creator included');
SELECT throws_like($$SELECT pg_temp.join('p4', 'ws_crew')$$, '%full (4 players max)%', 'a 5th player is refused');
SELECT throws_like($$SELECT pg_temp.join('p5', 'ws_off')$$, '%join code is turned off%',
                   'an off-app Window Seat has no trip code (friends stay on the creator''s phone)');
SELECT throws_like($$SELECT tests.add_member(pg_temp.id('ws_off'), tests.user_id('p5'))$$, 'This room is played on one phone%',
                   'and no other account, even through an invite');
SELECT throws_like($$SELECT tests.add_member(pg_temp.id('ws_solo'), tests.user_id('p5'))$$, 'This room is played %',
                   'a solo Window Seat is just the creator');

SELECT * FROM finish();
ROLLBACK;
