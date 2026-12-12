-- Founder Flow Add-on, Dec 2026 · Phase 2:
--   B1 Answer cards: one per player per Pre-Flight day, post first then see the crew, react, +2 bonus.
--   B2 Quest 1 without a call night (finale), Quest 2 for at-home crews.
--   B3 Crown ties: pending until the Captain confirms the live rock-paper-scissors winner.
BEGIN;
\ir ../_helpers.psql
SELECT plan(72);

SELECT tests.create_user(h, 30) FROM unnest(ARRAY['cap', 'a', 'b', 'c', 'out', 'solo']) h;
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p $$;
GRANT EXECUTE ON FUNCTION pg_temp.id(text) TO PUBLIC;
CREATE FUNCTION pg_temp.setup(p_room text, p_mode text, p_start int, p_extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'room', p_room, 'playMode', p_mode, 'name', 'QA Phase 2', 'destination', 'Lisbon, Portugal',
    'country', 'PT', 'city', 'Lisbon', 'startDate', current_date + p_start, 'endDate', current_date + p_start + 3,
    'vibe', 'chill', 'homeTz', 'UTC', 'tripTz', 'UTC',
    'crowningAt', ((current_date + p_start + 3) + time '12:00') AT TIME ZONE 'UTC', 'crowningPlace', 'Home') || p_extra
$$;
GRANT EXECUTE ON FUNCTION pg_temp.setup(text, text, int, jsonb) TO PUBLIC;
-- Today's Answer card of a player in a trip.
CREATE FUNCTION pg_temp.card(p_trip text, p_user text) RETURNS uuid LANGUAGE sql AS $$
  SELECT id FROM public.trip_schedule WHERE trip_id = pg_temp.id(p_trip) AND kind = 'answer_card'
    AND user_id = tests.user_id(p_user) AND day = current_date
$$;
GRANT EXECUTE ON FUNCTION pg_temp.card(text, text) TO PUBLIC;
CREATE FUNCTION pg_temp.answer(p_trip text, p_user text) RETURNS uuid LANGUAGE sql AS $$
  SELECT id FROM public.answer_card_answers WHERE trip_id = pg_temp.id(p_trip) AND user_id = tests.user_id(p_user) AND day = current_date
$$;
GRANT EXECUTE ON FUNCTION pg_temp.answer(text, text) TO PUBLIC;
CREATE FUNCTION pg_temp.pts(p_trip text, p_user text, p_source text) RETURNS int LANGUAGE sql AS $$
  SELECT coalesce(sum(points), 0)::int FROM public.points_ledger
  WHERE trip_id = pg_temp.id(p_trip) AND user_id = tests.user_id(p_user) AND source = p_source AND status = 'approved'
$$;
GRANT EXECUTE ON FUNCTION pg_temp.pts(text, text, text) TO PUBLIC;

-- A crew whose 3-day Pre-Flight is running (today is the middle day).
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'pre', public.create_trip_v2(pg_temp.setup('trip', 'crew', 2, '{"preflightDays": 3}'));
SELECT tests.clear_authentication();
SELECT tests.add_member(pg_temp.id('pre'), tests.user_id(u)) FROM unnest(ARRAY['a', 'b', 'c']) u;
SELECT trip_private.plan_trip(pg_temp.id('pre'));

-- ---------------------------------------------------------------- B1 · schedule and prompts
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('pre') AND kind = 'answer_card'), 12,
          'an Answer card per player per Pre-Flight day (4 × 3)');
SELECT is((SELECT count(DISTINCT content_item_id)::int FROM public.trip_schedule
           WHERE trip_id = pg_temp.id('pre') AND kind = 'answer_card' AND day = current_date), 4,
          'the crew gets different prompts while the pool lasts');
SELECT ok((SELECT bool_and(points = 1 AND tailored_text IS NOT NULL) FROM public.trip_schedule
           WHERE trip_id = pg_temp.id('pre') AND kind = 'answer_card' AND closes_at > now()), 'each open card is a filled prompt worth 1 point');
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('pre') AND kind = 'learn_card'), 3,
          'Phase 1 Learn cards are still there');
-- A small pool: two prompts for four players means shared prompts, each player still has their own card.
UPDATE public.content_items SET active = false
WHERE kind = 'answer_card' AND 'trip' = ANY (rooms) AND source_ref NOT IN ('answer-t-01', 'answer-t-02');
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'small', public.create_trip_v2(pg_temp.setup('trip', 'crew', 2, '{"preflightDays": 3}'));
SELECT tests.clear_authentication();
SELECT tests.add_member(pg_temp.id('small'), tests.user_id(u)) FROM unnest(ARRAY['a', 'b', 'c']) u;
SELECT trip_private.plan_trip(pg_temp.id('small'));
UPDATE public.content_items SET active = true WHERE kind = 'answer_card';
SELECT is((SELECT count(*)::text || '/' || count(DISTINCT content_item_id) FROM public.trip_schedule
           WHERE trip_id = pg_temp.id('small') AND kind = 'answer_card' AND day = current_date AND content_item_id IS NOT NULL),
          '4/2', 'a small pool shares prompts, one card each');

-- ---------------------------------------------------------------- B1 · post first, then see
SELECT tests.authenticate_as(tests.user_id('b'));
SELECT is(public.post_answer_card(pg_temp.card('pre', 'b'), '  Pastel de nata at sunrise  '), 1, 'posting earns 1 point');
SELECT tests.clear_authentication();
INSERT INTO ids SELECT 'ans_b', id FROM public.answer_card_answers WHERE trip_id = pg_temp.id('pre') AND user_id = tests.user_id('b');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT is((SELECT count(*)::int FROM public.answer_board(pg_temp.id('pre'), current_date)), 0,
          'before posting, a member sees no answers');
SELECT throws_ok($$SELECT * FROM public.answer_card_answers$$, '42501', NULL, 'and can''t read the table directly');
SELECT throws_ok($$SELECT * FROM public.answer_card_reactions$$, '42501', NULL, 'or the reactions');
SELECT throws_like($$SELECT public.react_answer(pg_temp.id('ans_b'), 'heart')$$, 'Post your own answer first',
                   'nor react before posting');
SELECT throws_like($$SELECT public.post_answer_card(pg_temp.card('pre', 'a'), repeat('x', 281))$$, 'Write 1 to 280 characters',
                   'answers are at most 280 characters');
SELECT throws_like($$SELECT public.post_answer_card(pg_temp.card('pre', 'a'), '   ')$$, 'Write 1 to 280 characters', 'and not blank');
SELECT throws_like($$SELECT public.post_answer_card(pg_temp.card('pre', 'b'), 'mine now')$$, '%Answer cards', 'only your own card');
SELECT is(public.post_answer_card(pg_temp.card('pre', 'a'), 'Fado night'), 1, 'a posts');
SELECT tests.clear_authentication();
INSERT INTO ids SELECT 'ans_a', id FROM public.answer_card_answers WHERE trip_id = pg_temp.id('pre') AND user_id = tests.user_id('a');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT is((SELECT string_agg(author_id::text || ':' || body, ',' ORDER BY mine DESC, body) FROM public.answer_board(pg_temp.id('pre'), current_date)),
          tests.user_id('a') || ':Fado night,' || tests.user_id('b') || ':Pastel de nata at sunrise',
          'after posting: the crew''s answers that day, trimmed, mine first');
SELECT ok((SELECT bool_and(prompt IS NOT NULL) FROM public.answer_board(pg_temp.id('pre'), current_date)), 'with their prompts');
SELECT is((SELECT count(*)::int FROM public.answer_board(pg_temp.id('pre'), current_date + 1)), 0, 'not another day''s');
SELECT throws_like($$SELECT public.post_answer_card(pg_temp.card('pre', 'a'), 'again')$$, '%already answered%', 'once only');
SELECT is(pg_temp.pts('pre', 'a', 'answer_card'), 1, 'one point in the ledger');
SELECT tests.authenticate_as(tests.user_id('out'));
SELECT throws_like($$SELECT * FROM public.answer_board(pg_temp.id('pre'), current_date)$$, 'Join this trip first', 'outsiders see nothing');
SELECT throws_like($$SELECT public.react_answer(pg_temp.id('ans_a'), 'heart')$$, '%isn''t in your trip', 'or react');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT is((SELECT count(*)::int FROM public.answer_board(pg_temp.id('small'), current_date)), 0,
          'posting in one trip shows nothing in another');

-- ---------------------------------------------------------------- B1 · reactions
SELECT throws_like($$SELECT public.react_answer(pg_temp.id('ans_a'), 'heart')$$, '%own answer', 'no reacting to your own');
SELECT throws_like($$SELECT public.react_answer(pg_temp.id('ans_b'), 'thumbs')$$, 'Pick a heart or a laugh', 'heart or laugh only');
SELECT lives_ok($$SELECT public.react_answer(pg_temp.id('ans_b'), 'heart'); SELECT public.react_answer(pg_temp.id('ans_b'), 'heart')$$,
                'a heart, twice, is safe');
SELECT lives_ok($$SELECT public.react_answer(pg_temp.id('ans_b'), 'laugh')$$, 'and can become a laugh');
SELECT is((SELECT hearts || '/' || laughs || '/' || my_reaction FROM public.answer_board(pg_temp.id('pre'), current_date)
           WHERE author_id = tests.user_id('b')), '0/1/laugh', 'one reaction per person per answer');
SELECT lives_ok($$SELECT public.react_answer(pg_temp.id('ans_b'), NULL)$$, 'and can be removed');
SELECT is((SELECT count(*)::int FROM public.answer_board(pg_temp.id('pre'), current_date) WHERE my_reaction IS NOT NULL), 0, 'gone');
SELECT public.react_answer(pg_temp.id('ans_b'), 'heart');
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT public.post_answer_card(pg_temp.card('pre', 'cap'), 'Tram 28');
SELECT public.react_answer(pg_temp.id('ans_b'), 'laugh');
SELECT public.react_answer(pg_temp.id('ans_a'), 'heart');
SELECT tests.clear_authentication();

-- ---------------------------------------------------------------- B1 · settlement
-- Yesterday, closed: cap and a each got one reaction (a tie), b posted with none.
INSERT INTO public.answer_card_answers (trip_id, schedule_id, user_id, day, prompt, body)
SELECT trip_id, id, user_id, day, 'p', 'yesterday' FROM public.trip_schedule
WHERE trip_id = pg_temp.id('pre') AND kind = 'answer_card' AND day = current_date - 1 AND user_id IN (tests.user_id('cap'), tests.user_id('a'), tests.user_id('b'));
INSERT INTO public.answer_card_reactions (answer_id, trip_id, user_id, emoji)
SELECT a.id, a.trip_id, tests.user_id('c'), 'heart' FROM public.answer_card_answers a
WHERE a.trip_id = pg_temp.id('pre') AND a.day = current_date - 1 AND a.user_id IN (tests.user_id('cap'), tests.user_id('a'));
SELECT is(trip_private.settle_answer_cards(pg_temp.id('pre')), 1, 'the closed day settles (today stays open)');
SELECT is(pg_temp.pts('pre', 'cap', 'answer_card_bonus') || ',' || pg_temp.pts('pre', 'a', 'answer_card_bonus') || ',' || pg_temp.pts('pre', 'b', 'answer_card_bonus'),
          '2,2,0', 'a tie at the top gives each +2; no reactions, no bonus');
SELECT is(trip_private.settle_answer_cards(pg_temp.id('pre')) + trip_private.live_and_crowns_due() * 0, 0, 'settling again does nothing');
SELECT is((SELECT count(*)::int FROM public.points_ledger WHERE trip_id = pg_temp.id('pre') AND source = 'answer_card_bonus'), 2, 'no duplicate bonus');
SELECT is(trip_private.settle_answer_cards(pg_temp.id('small')) || ':' ||
          (SELECT count(*) FROM public.trip_schedule WHERE trip_id = pg_temp.id('small') AND kind = 'answer_card'
           AND day = current_date - 1 AND settled_at IS NOT NULL) || ':' ||
          (SELECT count(*) FROM public.points_ledger WHERE trip_id = pg_temp.id('small') AND source = 'answer_card_bonus'),
          '0:4:0', 'a day nobody answered was settled by the crowning job, with no bonus');
-- A prompt already answered stays when the schedule is reconciled.
CREATE TEMP TABLE kept AS SELECT id, content_item_id FROM public.trip_schedule WHERE trip_id = pg_temp.id('pre') AND kind = 'answer_card' AND day = current_date;
SELECT trip_private.plan_trip(pg_temp.id('pre'));
SELECT is((SELECT count(*)::int FROM kept k JOIN public.trip_schedule s USING (id, content_item_id)), 4,
          'reconciling keeps today''s cards and prompts');
-- Final day and Early Bird: today closes; its bonus (b: a heart + a laugh) is settled before the crown.
UPDATE public.trip_schedule SET closes_at = now() - interval '1 minute' WHERE trip_id = pg_temp.id('pre') AND kind = 'answer_card' AND day = current_date;
SELECT trip_private.crown_season(pg_temp.id('pre'), 'preflight', 'preflight_close');
SELECT is(pg_temp.pts('pre', 'b', 'answer_card_bonus'), 2, 'the last day''s bonus is settled inside the Early Bird crowning');
SELECT is((SELECT season FROM public.points_ledger WHERE trip_id = pg_temp.id('pre') AND user_id = tests.user_id('b') AND source = 'answer_card_bonus'),
          'preflight', 'and counts toward Early Bird');
-- Points now: cap 1+2, a 1+2, b 1+2, c 0 → a three-way tie: pending, nobody crowned yet.
SELECT is((SELECT count(*)::int FROM public.trip_crowns WHERE trip_id = pg_temp.id('pre') AND season = 'preflight'), 0, 'a tied Early Bird isn''t crowned');
SELECT is((SELECT cardinality(contenders) FROM public.crown_ties WHERE trip_id = pg_temp.id('pre') AND season = 'preflight'), 3,
          'it waits for the live rock-paper-scissors, three contenders');

-- ---------------------------------------------------------------- B1 · solo
SELECT tests.authenticate_as(tests.user_id('solo'));
INSERT INTO ids SELECT 'solo', public.create_trip_v2(pg_temp.setup('window_seat', 'solo', 2, '{"preflightDays": 3, "travelerTypes": ["foodie"]}'));
SELECT is(public.post_answer_card(pg_temp.card('solo', 'solo'), 'The tiles'), 1, 'a solo player answers');
SELECT is((SELECT count(*)::text || ':' || bool_and(mine) || ':' || bool_and(NOT reactions_open) FROM public.answer_board(pg_temp.id('solo'), current_date)),
          '1:true:true', 'and reviews just their own answer, no reactions');
SELECT tests.clear_authentication();

-- ---------------------------------------------------------------- B2 · Quest 1 without a call night
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'one', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 1}'));
INSERT INTO ids SELECT 'three', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 3}'));
INSERT INTO ids SELECT 'call', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, jsonb_build_object('preflightDays', 3,
  'callNights', jsonb_build_array(jsonb_build_object('startsAt', ((current_date + 19) + time '19:00') AT TIME ZONE 'UTC')))));
INSERT INTO ids SELECT 'skip', public.create_trip_v2(pg_temp.setup('trip', 'crew', 20, '{"preflightDays": 0, "preflightSkipped": true}'));
INSERT INTO ids SELECT 'home', public.create_trip_v2(pg_temp.setup('explore_culture', 'crew', 20, '{"preflightDays": 2, "destination": "Kyoto, Japan"}'));
SELECT tests.clear_authentication();
CREATE FUNCTION pg_temp.quests(p text) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(kind || ':' || CASE WHEN slot ~ '^[0-9a-f-]{36}$' THEN 'night' ELSE slot END, ',' ORDER BY kind, slot), '-')
  FROM public.trip_schedule WHERE trip_id = pg_temp.id(p) AND kind IN ('sealed_quest', 'trip_quest')
$$;
SELECT is(pg_temp.quests('one'), 'sealed_quest:finale,trip_quest:', '1-day Pre-Flight: Quest 1 kept for the finale, plus Quest 2');
SELECT is(pg_temp.quests('three'), 'sealed_quest:finale,trip_quest:', '3 days without a call night: the same');
SELECT is(pg_temp.quests('call'), 'sealed_quest:night,trip_quest:', 'with a call night: the call-night Quest 1 as before');
SELECT is(pg_temp.quests('skip'), 'trip_quest:', 'Skip: no Quest 1 (provisional)');
SELECT ok((SELECT closes_at > (SELECT crowning_at FROM public.trips WHERE id = pg_temp.id('one')) AND opens_at < (SELECT crowning_at FROM public.trips WHERE id = pg_temp.id('one'))
           FROM public.trip_schedule WHERE trip_id = pg_temp.id('one') AND slot = 'finale'), 'it stays open through the finale night');
-- Adding and removing a call night swaps the unopened Quest 1.
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT public.set_call_nights(pg_temp.id('three'), jsonb_build_array(jsonb_build_object('startsAt', ((current_date + 19) + time '19:00') AT TIME ZONE 'UTC')));
SELECT is(pg_temp.quests('three'), 'sealed_quest:night,trip_quest:', 'adding a call night moves Quest 1 to it');
SELECT public.set_call_nights(pg_temp.id('three'), '[]');
SELECT tests.clear_authentication();
SELECT is(pg_temp.quests('three'), 'sealed_quest:finale,trip_quest:', 'removing it brings the finale Quest 1 back');
SELECT is(pg_temp.quests('solo'), 'sealed_quest:finale', 'Window Seat solo gets a Quest 1 too (and no Quest 2)');
SELECT is((SELECT array_agg(DISTINCT c.kind) FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('home') AND s.kind = 'trip_quest'), ARRAY['trip_quest'],
          'an Explore a Culture crew gets Quest 2, from the at-home Quest 2 content');
SELECT ok((SELECT bool_and('at_home' = ANY (c.modes)) FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('home') AND s.kind = 'trip_quest'), 'at-home quests (cooking allowed there)');
SELECT ok((SELECT bool_and(NOT ('at_home' = ANY (c.modes)) OR 'trip' = ANY (c.modes)) FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('one') AND s.kind = 'trip_quest'), 'a trip''s Quest 2 never gets an at-home-only quest');

-- Solo: the finale Quest 1 finishes with a proof (self-honored), Pre-Flight points while Early Bird is open.
UPDATE public.trip_schedule SET revealed_at = now() WHERE trip_id = pg_temp.id('solo') AND slot = 'finale';
SELECT tests.authenticate_as(tests.user_id('solo'));
SELECT lives_ok($$SELECT public.submit_proof((SELECT id FROM public.trip_schedule WHERE trip_id = pg_temp.id('solo') AND slot = 'finale'), NULL, 'Done!')$$,
                'a solo player finishes Quest 1 with a proof');
SELECT tests.clear_authentication();
SELECT ok(pg_temp.pts('solo', 'solo', 'sealed_quest') > 0, 'worth Pre-Flight points while Early Bird is open');

-- The finale night: Quest 1 and Quest 2 presented as two quests; Quest 1 points don't change a decided Early Bird.
UPDATE public.trips SET start_date = current_date - 1, end_date = current_date + 1, crowning_at = now() + interval '1 hour'
WHERE id = pg_temp.id('home');
SELECT tests.add_member(pg_temp.id('home'), tests.user_id('a'));
SELECT trip_private.plan_trip(pg_temp.id('home'));
SELECT trip_private.crown_season(pg_temp.id('home'), 'preflight', 'preflight_close');
SELECT tests.authenticate_as(tests.user_id('cap'));
INSERT INTO ids SELECT 'live', public.open_live(pg_temp.id('home'), NULL, true);
SELECT public.live_present(pg_temp.id('live'), tests.user_id('a'));
SELECT tests.clear_authentication();
SELECT is((SELECT string_agg(s.kind || ':' || p.crew_status, ',' ORDER BY s.kind) FROM public.proofs p JOIN public.trip_schedule s ON s.id = p.schedule_id
           WHERE p.trip_id = pg_temp.id('home') AND p.user_id = tests.user_id('a')),
          'sealed_quest:approved,trip_quest:approved', 'the first 👍 counts both quests, separately');
SELECT is(pg_temp.pts('home', 'a', 'trip_quest') || ',' || pg_temp.pts('home', 'a', 'sealed_quest') || ',' || pg_temp.pts('home', 'a', 'game_night_present'),
          '10,0,20', 'Quest 2 and presenting score in Trip Season; Quest 1 adds nothing to a decided Early Bird');

-- ---------------------------------------------------------------- B3 · crown ties
-- Trip Season on 'pre': a clear winner, then a two-way tie, both on fresh trips.
CREATE FUNCTION pg_temp.trip_with(p_key text, p_points int[]) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v uuid := tests.create_trip(tests.user_id('cap'), 2, 3); u text; i int := 0;
BEGIN
  INSERT INTO ids VALUES (p_key, v);
  PERFORM tests.add_member(v, tests.user_id(x)) FROM unnest(ARRAY['a', 'b', 'c']) x;
  FOREACH u IN ARRAY ARRAY['cap', 'a', 'b', 'c'] LOOP
    i := i + 1;
    IF p_points[i] > 0 THEN
      PERFORM trip_private.award_points(v, tests.user_id(u), 'trip_season', 'trip_quest', NULL, p_points[i]);
    END IF;
  END LOOP;
END $$;
SELECT pg_temp.trip_with('clear', ARRAY[0, 10, 10, 0]);
SELECT trip_private.award_points(pg_temp.id('clear'), tests.user_id('a'), 'trip_season', 'airport_mission', NULL, 4);
SELECT pg_temp.trip_with('two', ARRAY[0, 10, 10, 0]);
SELECT trip_private.crown_season(pg_temp.id(k), 'trip_season', 'crowning_night') FROM unnest(ARRAY['clear', 'two']) k;
SELECT is((SELECT string_agg(user_id::text, ',') FROM public.trip_crowns WHERE trip_id = pg_temp.id('clear')), tests.user_id('a')::text,
          'a clear winner is crowned at once');
SELECT is((SELECT count(*)::int FROM public.crown_ties WHERE trip_id = pg_temp.id('clear')), 0, 'with no tie');
SELECT is((SELECT contenders FROM public.crown_ties WHERE trip_id = pg_temp.id('two')),
          (SELECT array_agg(x ORDER BY x) FROM unnest(ARRAY[tests.user_id('a'), tests.user_id('b')]) x), 'equal top points: a pending tie');
SELECT trip_private.crown_season(pg_temp.id('two'), 'trip_season', 'fallback');
SELECT trip_private.live_and_crowns_due();
SELECT is((SELECT count(*)::text || ':' || (SELECT count(*) FROM public.crown_ties WHERE trip_id = pg_temp.id('two') AND winner_id IS NULL)
           FROM public.trip_crowns WHERE trip_id = pg_temp.id('two')), '0:1', 'it stays pending through repeated jobs');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT throws_like($$SELECT public.confirm_crown_tie(pg_temp.id('two'), 'trip_season', tests.user_id('a'))$$, 'Only the Captain%',
                   'a player can''t confirm (not even for themselves)');
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT throws_like($$SELECT public.confirm_crown_tie(pg_temp.id('two'), 'trip_season', tests.user_id('c'))$$, 'Pick one of the tied players',
                   'only a contender can win');
SELECT throws_like($$SELECT public.confirm_crown_tie(pg_temp.id('clear'), 'trip_season', tests.user_id('a'))$$, 'There''s no tie%',
                   'nothing to confirm without a tie');
SELECT lives_ok($$SELECT public.confirm_crown_tie(pg_temp.id('two'), 'trip_season', tests.user_id('b'))$$, 'the Captain taps the winner');
SELECT lives_ok($$SELECT public.confirm_crown_tie(pg_temp.id('two'), 'trip_season', tests.user_id('b'))$$, 'the same tap again is harmless');
SELECT throws_like($$SELECT public.confirm_crown_tie(pg_temp.id('two'), 'trip_season', tests.user_id('a'))$$, '%already been confirmed',
                   'a second, different winner is refused');
SELECT tests.clear_authentication();
SELECT is((SELECT string_agg(user_id::text, ',') FROM public.trip_crowns WHERE trip_id = pg_temp.id('two')), tests.user_id('b')::text,
          'one crown, to the confirmed winner');
SELECT trip_private.crown_season(pg_temp.id('two'), 'trip_season', 'fallback');
SELECT is((SELECT count(*)::int FROM public.trip_crowns WHERE trip_id = pg_temp.id('two')), 1, 'later jobs don''t add another');
-- Early Bird three-way tie on 'pre' (from the Answer cards above): the Co-Captain can't confirm; the Captain can.
SELECT tests.add_member(pg_temp.id('pre'), tests.user_id('out'), 'co_captain');
SELECT tests.authenticate_as(tests.user_id('out'));
SELECT throws_like($$SELECT public.confirm_crown_tie(pg_temp.id('pre'), 'preflight', tests.user_id('a'))$$, 'Only the Captain%',
                   'the Co-Captain can''t (provisional)');
SELECT tests.authenticate_as(tests.user_id('cap'));
SELECT lives_ok($$SELECT public.confirm_crown_tie(pg_temp.id('pre'), 'preflight', tests.user_id('cap'))$$,
                'a tied Captain records the live winner, here themselves');
SELECT tests.clear_authentication();
SELECT is((SELECT user_id FROM public.trip_crowns WHERE trip_id = pg_temp.id('pre') AND season = 'preflight'), tests.user_id('cap'),
          'Early Bird goes to them');
SELECT tests.authenticate_as(tests.user_id('out'));
SELECT throws_ok($$INSERT INTO public.crown_ties (trip_id, season, contenders, points) VALUES (pg_temp.id('pre'), 'trip_season', ARRAY[auth.uid(), auth.uid()], 1)$$,
                 '42501', NULL, 'nobody writes a tie directly');
SELECT tests.clear_authentication();

SELECT * FROM finish();
ROLLBACK;
