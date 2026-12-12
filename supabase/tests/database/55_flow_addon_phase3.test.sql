-- Founder Flow Add-on, Dec 2026 · Phase 3 (decision 004):
--   C1 Bingo and Scavenger Hunt drops in all four Trip Season rooms (at home: those two only).
--   C2 Window Seat: one main card + two quick cards a day, a 1–5 rating of the day on the main card.
--   C3 Show Your Culture "Teach it": the player writes the Learn card's fact.
--   C4 AI drafts for the schedule engine: pending until approved, then dealt; runs are idempotent.
BEGIN;
\ir ../_helpers.psql
SELECT plan(75);

SELECT tests.create_user(h, 30) FROM unnest(ARRAY['cap', 'a', 'b', 'out', 'solo', 'admin']) h;
INSERT INTO public.app_admins (user_id) VALUES (tests.user_id('admin'));
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p $$;
GRANT EXECUTE ON FUNCTION pg_temp.id(text) TO PUBLIC;
-- A trip of p_days days starting p_start days from today.
CREATE FUNCTION pg_temp.setup(p_room text, p_mode text, p_start int, p_days int, p_extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'room', p_room, 'playMode', p_mode, 'name', 'QA Phase 3', 'destination', 'Lisbon, Portugal',
    'country', 'PT', 'city', 'Lisbon', 'startDate', current_date + p_start, 'endDate', current_date + p_start + p_days - 1,
    'vibe', 'chill', 'homeTz', 'UTC', 'tripTz', 'UTC', 'preflightDays', 2,
    'crowningAt', ((current_date + p_start + p_days - 1) + time '12:00') AT TIME ZONE 'UTC', 'crowningPlace', 'Home') || p_extra
$$;
GRANT EXECUTE ON FUNCTION pg_temp.setup(text, text, int, int, jsonb) TO PUBLIC;
CREATE FUNCTION pg_temp.make(p_key text, p_owner text, p_cfg jsonb, p_members text[] DEFAULT '{}') RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM tests.authenticate_as(tests.user_id(p_owner));
  INSERT INTO ids SELECT p_key, public.create_trip_v2(p_cfg);
  PERFORM tests.clear_authentication();
  PERFORM tests.add_member(pg_temp.id(p_key), tests.user_id(m)) FROM unnest(p_members) m;
  PERFORM trip_private.plan_trip(pg_temp.id(p_key));
END $$;
CREATE FUNCTION pg_temp.drops(p_key text) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(variant, ',' ORDER BY variant) FROM public.trip_schedule WHERE trip_id = pg_temp.id(p_key) AND kind = 'surprise_drop'
$$;
CREATE FUNCTION pg_temp.n(p_key text, p_kind text) RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id(p_key) AND kind = p_kind
$$;

-- ---------------------------------------------------------------- C1 · drops in every Trip Season room
SELECT pg_temp.make('trip6', 'cap', pg_temp.setup('trip', 'crew', 20, 6), ARRAY['a', 'b']);
SELECT pg_temp.make('ws6', 'cap', pg_temp.setup('window_seat', 'crew', 20, 6), ARRAY['a']);
SELECT pg_temp.make('exp6', 'cap', pg_temp.setup('explore_culture', 'crew', 20, 6, '{"destination": "Kyoto, Japan"}'), ARRAY['a', 'b']);
SELECT pg_temp.make('show6', 'cap', pg_temp.setup('show_culture', 'crew', 20, 6, '{"destination": "Mexico"}'), ARRAY['a', 'b']);
SELECT is((SELECT string_agg(pg_temp.n(k, 'surprise_drop')::text, ',' ORDER BY k) FROM unnest(ARRAY['exp6', 'show6', 'trip6', 'ws6']) k),
          '3,3,3,3', 'a 6-day Trip Season has three drops in all four rooms (same cadence as before, not daily)');
SELECT ok((SELECT bool_and(pg_temp.drops(k) LIKE '%bingo%' AND pg_temp.drops(k) LIKE '%scavenger%')
           FROM unnest(ARRAY['exp6', 'show6', 'trip6', 'ws6']) k), 'each has a Bingo and a Scavenger Hunt');
SELECT ok((SELECT bool_and(pg_temp.drops(k) ~ '(speed|photo)') FROM unnest(ARRAY['trip6', 'ws6']) k),
          'travel rooms keep a Speed or Photo drop when there is a third slot');
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id IN (pg_temp.id('exp6'), pg_temp.id('show6'))
           AND kind = 'surprise_drop' AND variant NOT IN ('bingo', 'scavenger')), 0, 'at home: Bingo and Scavenger only');
SELECT is((SELECT count(*)::int FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id IN (pg_temp.id('exp6'), pg_temp.id('show6')) AND s.kind = 'surprise_drop'
             AND 'at_home' = ANY (c.modes) AND cardinality(c.items) > 0 AND s.tailored_text NOT LIKE '%{%'), 6,
          'every at-home drop is dealt at-home content with its squares, the culture filled in');
SELECT is((SELECT count(*)::int FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id IN (pg_temp.id('trip6'), pg_temp.id('ws6')) AND s.kind = 'surprise_drop' AND NOT ('trip' = ANY (c.modes))), 0,
          'travel drops get travel content');
SELECT ok(pg_temp.n('exp6', 'trip_quest') > 0 AND pg_temp.n('show6', 'trip_quest') > 0, 'the at-home crew still has Quest 2');
SELECT ok((SELECT bool_and(s.day > t.start_date) FROM public.trip_schedule s JOIN public.trips t ON t.id = s.trip_id
           WHERE s.kind = 'surprise_drop' AND s.trip_id IN (SELECT id FROM ids)), 'never on the first day');

-- Short trips: four days fit both games; three days fit one, the same one every time.
SELECT pg_temp.make('home4', 'cap', pg_temp.setup('explore_culture', 'crew', 20, 4, '{"destination": "Kyoto, Japan"}'), ARRAY['a']);
SELECT pg_temp.make('home3', 'cap', pg_temp.setup('explore_culture', 'crew', 20, 3, '{"destination": "Kyoto, Japan"}'), ARRAY['a']);
SELECT is(pg_temp.drops('home4'), 'bingo,scavenger', 'a 4-day room gets both');
CREATE TEMP TABLE h3 AS SELECT pg_temp.drops('home3') AS v;
SELECT ok((SELECT v IN ('bingo', 'scavenger') FROM h3), 'a 3-day room gets one of them');
SELECT trip_private.plan_trip(pg_temp.id('home3'));
SELECT is(pg_temp.drops('home3'), (SELECT v FROM h3), 'and planning again picks the same one');

-- Off-app rooms still get none; season_scoring = false rooms still play.
SELECT pg_temp.make('homeoff', 'cap', pg_temp.setup('explore_culture', 'crew', 20, 6, '{"destination": "Kyoto, Japan"}'));
SELECT tests.set_legacy_mode(pg_temp.id('homeoff'), 'offline');  -- an off-app Explore a Culture saved before Q39
SELECT is(pg_temp.n('homeoff', 'surprise_drop'), 0, 'off-app rooms get no drops (R-006)');
UPDATE public.trips SET season_scoring = false WHERE id = pg_temp.id('exp6');
SELECT trip_private.plan_trip(pg_temp.id('exp6'));
SELECT is(pg_temp.n('exp6', 'surprise_drop'), 3, 'a room with season_scoring off still has its drops');

-- A solo at-home player plays a drop today: honor system, no Crew Check.
SELECT pg_temp.make('solo', 'solo', pg_temp.setup('show_culture', 'solo', 20, 6, '{"destination": "Mexico"}'));
-- Trip Season started yesterday.
UPDATE public.trips SET start_date = current_date - 1, end_date = current_date + 4,
  crowning_at = ((current_date + 4) + time '12:00') AT TIME ZONE 'UTC' WHERE id = pg_temp.id('solo');
SELECT trip_private.plan_trip(pg_temp.id('solo'));
INSERT INTO ids SELECT 'sdrop', id FROM public.trip_schedule WHERE trip_id = pg_temp.id('solo') AND kind = 'surprise_drop' ORDER BY day LIMIT 1;
UPDATE public.trip_schedule SET opens_at = now() - interval '1 hour', closes_at = now() + interval '23 hours' WHERE id = pg_temp.id('sdrop');
SELECT trip_private.fill_schedule_content(pg_temp.id('solo'));
INSERT INTO storage.objects (bucket_id, name, owner)
VALUES ('quest-proofs', pg_temp.id('solo') || '/' || tests.user_id('solo') || '/' || pg_temp.id('sdrop') || '/0.jpg', tests.user_id('solo'));
SELECT tests.authenticate_as(tests.user_id('solo'));
SELECT ok(public.submit_drop_proof(pg_temp.id('sdrop'), 0,
          pg_temp.id('solo') || '/' || tests.user_id('solo') || '/' || pg_temp.id('sdrop') || '/0.jpg', NULL) IS NOT NULL,
          'a solo player sends a square');
SELECT tests.clear_authentication();
SELECT is((SELECT crew_status FROM public.proofs WHERE schedule_id = pg_temp.id('sdrop')), 'not_needed', 'and it needs no crew');

-- Reconciling keeps a started drop: its game, its content and its proofs.
CREATE TEMP TABLE before AS
  SELECT id, variant, content_item_id FROM public.trip_schedule WHERE id = pg_temp.id('sdrop');
SELECT trip_private.plan_trip(pg_temp.id('solo'));
SELECT is((SELECT count(*)::int FROM public.trip_schedule s JOIN before b USING (id)
           WHERE s.variant = b.variant AND s.content_item_id = b.content_item_id), 1, 'planning again keeps a started drop as it was');
SELECT is((SELECT count(*)::int FROM public.proofs WHERE schedule_id = pg_temp.id('sdrop')), 1, 'with its proof');
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('solo') AND kind = 'surprise_drop'),
          (SELECT count(DISTINCT slot)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('solo') AND kind = 'surprise_drop'),
          'and never duplicates a drop');

-- ---------------------------------------------------------------- C2 · Window Seat main + quick cards
SELECT pg_temp.make('ws', 'a', pg_temp.setup('window_seat', 'crew', 20, 4, '{"travelerTypes": ["foodie"]}'), ARRAY['b']);
SELECT pg_temp.make('wsolo', 'solo', pg_temp.setup('window_seat', 'solo', 20, 4));
CREATE FUNCTION pg_temp.ws_days(p_key text) RETURNS int LANGUAGE sql AS $$
  SELECT count(DISTINCT day)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id(p_key) AND kind = 'ws_quest'
$$;
SELECT ok(pg_temp.ws_days('ws') >= 3, 'Window Seat has a card every Trip Season day');
SELECT is(pg_temp.n('ws', 'ws_quest'), 2 * pg_temp.ws_days('ws'), 'one main card per player per day, in a crew');
SELECT is(pg_temp.n('ws', 'ws_quick'), 2 * 2 * pg_temp.ws_days('ws'), 'next to two quick cards each');
SELECT is(pg_temp.n('wsolo', 'ws_quick'), 2 * pg_temp.ws_days('wsolo'), 'and solo');
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id IN (pg_temp.id('ws'), pg_temp.id('wsolo')) AND kind = 'ws_quick'
           AND (content_item_id IS NULL OR points IS NOT NULL)), 0, 'every quick card has content and no points');
SELECT is((SELECT count(*)::int FROM (SELECT user_id, day FROM public.trip_schedule WHERE trip_id = pg_temp.id('ws') AND kind = 'ws_quick'
           GROUP BY 1, 2 HAVING count(DISTINCT content_item_id) = 2) x), 2 * pg_temp.ws_days('ws'), 'the two cards of a day differ');
-- Traveler type first (least-used still wins, so a crew shares them out): every foodie main card is dealt.
SELECT is((SELECT count(DISTINCT c.id)::int FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('ws') AND s.kind = 'ws_quest' AND c.vibe = 'foodie'),
          (SELECT count(*)::int FROM public.content_items WHERE kind = 'ws_quest' AND vibe = 'foodie' AND active),
          'a foodie crew gets every foodie main card');
SELECT ok((SELECT count(*) > 0 AND bool_and(s.content_item_id IS NOT NULL) FROM public.trip_schedule s
           WHERE s.trip_id = pg_temp.id('wsolo') AND s.kind = 'ws_quest'), 'no traveler type falls back to the generic cards');

INSERT INTO ids SELECT 'wsa', id FROM public.trip_schedule WHERE trip_id = pg_temp.id('ws') AND kind = 'ws_quest' AND user_id = tests.user_id('a') ORDER BY day LIMIT 1;
INSERT INTO ids SELECT 'wsb', id FROM public.trip_schedule WHERE trip_id = pg_temp.id('ws') AND kind = 'ws_quest' AND user_id = tests.user_id('b') ORDER BY day LIMIT 1;
INSERT INTO ids SELECT 'qa', id FROM public.trip_schedule WHERE trip_id = pg_temp.id('ws') AND kind = 'ws_quick' AND user_id = tests.user_id('a') ORDER BY day, slot LIMIT 1;
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT throws_like($$SELECT public.rate_ws_day(pg_temp.id('wsa'), 4)$$, 'That day hasn''t started yet', 'no rating before the day');
SELECT tests.clear_authentication();
UPDATE public.trip_schedule SET opens_at = now() - interval '2 hours' WHERE id IN (pg_temp.id('wsa'), pg_temp.id('wsb'), pg_temp.id('qa'));
SELECT trip_private.fill_schedule_content(pg_temp.id('ws'));
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT is(public.rate_ws_day(pg_temp.id('wsa'), 4), 4, 'a rates the day 4');
SELECT is(public.rate_ws_day(pg_temp.id('wsa'), 5), 5, 'and changes it to 5');
SELECT is((SELECT string_agg(rating::text, ',') FROM public.my_ws_ratings(pg_temp.id('ws'))), '5', 'one rating per day, kept on the server');
SELECT throws_like($$SELECT public.rate_ws_day(pg_temp.id('wsa'), 6)$$, 'Rate the day from 1 to 5', '1 to 5 only');
SELECT throws_like($$SELECT public.rate_ws_day(pg_temp.id('wsb'), 3)$$, 'That isn''t one of your Window Seat days', 'not someone else''s day');
SELECT throws_ok($$SELECT * FROM public.ws_day_ratings$$, '42501', NULL, 'no direct reads of ratings');
SELECT is((SELECT coalesce(points, 0) FROM public.answer_daily(pg_temp.id('qa'), NULL)), 0, 'a quick card is one tap and no points');
SELECT throws_like($$SELECT public.answer_daily(pg_temp.id('qa'), NULL)$$, 'You''ve already played this one', 'once');
SELECT tests.authenticate_as(tests.user_id('b'));
SELECT public.rate_ws_day(pg_temp.id('wsb'), 3);
SELECT is((SELECT string_agg(rating::text, ',') FROM public.my_ws_ratings(pg_temp.id('ws'))), '3', 'b sees only their own rating');
SELECT tests.authenticate_as(tests.user_id('out'));
SELECT throws_like($$SELECT * FROM public.my_ws_ratings(pg_temp.id('ws'))$$, 'Join this trip first', 'outsiders get nothing');
SELECT tests.clear_authentication();
SELECT is((SELECT count(*)::int FROM public.points_ledger WHERE trip_id = pg_temp.id('ws')), 0, 'ratings and quick cards wrote no points');
SELECT is((SELECT count(*)::int FROM trip_private.guide_items(pg_temp.id('ws'), false) WHERE kind = 'rating' AND body = '5'), 1,
          'the crew guide shows the rating');
SELECT is((SELECT count(*)::text || '/' || count(author) FROM trip_private.guide_items(pg_temp.id('ws'), true) WHERE kind = 'rating'), '2/0',
          'the public guide shows it without a name until the player opts in');
UPDATE public.trips SET rules_version = 1 WHERE id = pg_temp.id('ws');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT throws_like($$SELECT public.rate_ws_day(pg_temp.id('wsa'), 2)$$, 'TRIP_ARCHIVED%', 'an archived trip keeps its ratings as they are');
SELECT tests.clear_authentication();
UPDATE public.trips SET rules_version = 2 WHERE id = pg_temp.id('ws');

-- ---------------------------------------------------------------- C3 · Teach it
SELECT pg_temp.make('teach', 'cap', pg_temp.setup('show_culture', 'crew', 2, 4, '{"destination": "Mexico", "preflightDays": 3}'), ARRAY['a', 'b']);
SELECT pg_temp.make('tsolo', 'solo', pg_temp.setup('show_culture', 'solo', 2, 4, '{"destination": "Mexico", "preflightDays": 3}'));
SELECT pg_temp.make('texp', 'cap', pg_temp.setup('explore_culture', 'crew', 2, 4, '{"destination": "Kyoto, Japan", "preflightDays": 3}'), ARRAY['a']);
-- An off-app Show Your Culture saved before Q39, planned before any Learn card opened.
SELECT pg_temp.make('toff', 'cap', pg_temp.setup('show_culture', 'crew', 20, 4, '{"destination": "Mexico", "preflightDays": 3}'));
SELECT tests.set_legacy_mode(pg_temp.id('toff'), 'offline');
SELECT is((SELECT string_agg(DISTINCT s.variant || ':' || c.kind, ',') FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('teach') AND s.kind = 'learn_card'), 'teach:teach_prompt', 'Show Your Culture''s Learn card is Teach it');
SELECT is((SELECT string_agg(DISTINCT variant, ',') FROM public.trip_schedule WHERE trip_id IN (pg_temp.id('texp'), pg_temp.id('toff')) AND kind = 'learn_card'),
          'fact', 'Explore a Culture and off-app rooms keep the fact card');
UPDATE public.trip_schedule SET opens_at = now() - interval '1 hour'
WHERE trip_id IN (pg_temp.id('teach'), pg_temp.id('tsolo')) AND kind = 'learn_card' AND day = current_date;
INSERT INTO ids SELECT 'tcard', id FROM public.trip_schedule WHERE trip_id = pg_temp.id('teach') AND kind = 'learn_card' AND day = current_date;
INSERT INTO ids SELECT 'tsolocard', id FROM public.trip_schedule WHERE trip_id = pg_temp.id('tsolo') AND kind = 'learn_card' AND day = current_date;
SELECT tests.authenticate_as(tests.user_id('out'));
SELECT throws_like($$SELECT public.post_teach_it(pg_temp.id('tcard'), 'Tamales are wrapped in corn husks.')$$, '%', 'an outsider can''t post');
SELECT throws_like($$SELECT * FROM public.teach_it_board(pg_temp.id('teach'), current_date)$$, 'Join this trip first', 'or read the board');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT throws_like($$SELECT public.post_teach_it(pg_temp.id('tcard'), repeat('x', 281))$$, '%280%', 'at most 280 characters');
SELECT throws_like($$SELECT public.post_teach_it(pg_temp.id('tcard'), '   ')$$, '%280%', 'and not empty');
SELECT throws_like($$SELECT public.answer_daily(pg_temp.id('tcard'), NULL)$$, 'Write your fact to finish this card', 'a tap doesn''t finish Teach it');
SELECT is(public.post_teach_it(pg_temp.id('tcard'), '  Tamales are wrapped in corn husks before steaming.  '), 1, 'a writes a fact: the Learn point');
SELECT is(public.post_teach_it(pg_temp.id('tcard'), 'Tamales are steamed in corn husks or banana leaves.'), 0, 'editing it scores nothing more');
SELECT tests.authenticate_as(tests.user_id('b'));
SELECT is((SELECT string_agg(body, '|') FROM public.teach_it_board(pg_temp.id('teach'), current_date)),
          'Tamales are steamed in corn husks or banana leaves.', 'the crew reads a''s posted fact (edited, trimmed)');
SELECT is(public.post_teach_it(pg_temp.id('tcard'), 'Alebrijes are bright folk-art creatures.'), 1, 'b teaches one too');
SELECT is((SELECT string_agg(mine::text, ',') FROM public.teach_it_board(pg_temp.id('teach'), current_date)), 'true,false',
          'the board shows my fact first, then the crew''s');
SELECT throws_ok($$SELECT * FROM public.teach_it_entries$$, '42501', NULL, 'never from the table directly');
SELECT tests.clear_authentication();
SELECT is((SELECT count(*)::int FROM public.points_ledger WHERE trip_id = pg_temp.id('teach') AND source = 'learn_card' AND user_id = tests.user_id('a')), 1,
          'one Learn point for a, once');
SELECT is((SELECT count(*)::int FROM public.daily_answers WHERE schedule_id = pg_temp.id('tcard')), 2, 'and each poster''s card counts as played');
SELECT tests.authenticate_as(tests.user_id('solo'));
SELECT is(public.post_teach_it(pg_temp.id('tsolocard'), 'Papel picado is cut tissue paper for celebrations.'), 1, 'a solo player writes theirs');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT throws_like($$SELECT public.post_teach_it(pg_temp.id('tsolocard'), 'Not my trip.')$$, '%', 'nobody else posts on a solo card');
SELECT tests.clear_authentication();
SELECT is((SELECT count(*)::int FROM trip_private.guide_items(pg_temp.id('teach'), true))
          + (SELECT count(*)::int FROM trip_private.guide_items(pg_temp.id('tsolo'), true)), 0, 'Teach it stays out of public guides');

-- ---------------------------------------------------------------- C4 · AI drafts
SELECT tests.authenticate_as(tests.user_id('admin'));
SELECT throws_ok($$SELECT public.content_gen_begin('admin:qa-0001', 'answer_card', NULL, NULL)$$, '42501', NULL,
                 'the browser (even an admin) can''t claim a run');
SELECT throws_ok($$SELECT public.save_generated_content('admin:qa-0001', '[]')$$, '42501', NULL, 'or save drafts');
SELECT tests.clear_authentication();
SET LOCAL ROLE service_role;
SELECT is(public.content_gen_begin('admin:qa-0001', 'answer_card', NULL, tests.user_id('admin'))->>'state', 'claimed', 'the server claims a run');
SELECT is(public.content_gen_begin('admin:qa-0001', 'answer_card', NULL, tests.user_id('admin'))->>'state', 'running',
          'a second request with the same key waits instead of calling the model again');
SELECT is(public.save_generated_content('admin:qa-0001', $$[
  {"kind": "answer_card", "rooms": ["explore_culture"], "modes": ["at_home"], "culture": "Japan", "focus": "food", "min_age": 18,
   "body": "QA: which Japanese breakfast would you try first, and why?", "layer": "food", "task_type": "share"},
  {"kind": "answer_card", "rooms": ["explore_culture"], "modes": ["at_home"], "culture": "Japan",
   "body": "QA: which Japanese breakfast would you try first, and why?", "layer": "food", "task_type": "share"},
  {"kind": "answer_card", "rooms": ["explore_culture"], "modes": ["at_home"], "body": "QA: which sake would you pick at a tasting?", "layer": "food", "task_type": "share"},
  {"kind": "answer_card", "rooms": ["game_night"], "modes": ["at_home"], "body": "QA: a card for the wrong room here.", "layer": "food", "task_type": "share"},
  {"kind": "answer_card", "rooms": ["explore_culture"], "modes": ["at_home"], "body": "QA: an adults-only card for this room.", "min_age": 21, "layer": "food", "task_type": "share"}
]$$::jsonb), '{"added": 1, "rejected": 3, "duplicates": 1}'::jsonb, 'one draft saved; the copy, the drink, the wrong room and the 21+ card are not');
SELECT public.content_gen_end('admin:qa-0001', 'done', NULL, NULL, 0);
SELECT throws_like($$SELECT public.save_generated_content('admin:qa-0001', '[]')$$, 'That generation run isn''t open', 'a finished run can''t save again');
SELECT is(public.content_gen_begin('admin:qa-0001', 'answer_card', NULL, NULL)->>'added', '1', 'a retry gets the stored result');
RESET ROLE;
INSERT INTO ids SELECT 'draft', id FROM public.content_items WHERE source = 'ai' AND body LIKE 'QA: which Japanese breakfast%';
SELECT is((SELECT active::text || reviewed::text || alcohol::text || min_age FROM public.content_items WHERE id = pg_temp.id('draft')),
          'falsefalsefalse18', 'the draft waits: off, not reviewed');
-- Only the draft could fit: switch the other Explore a Culture answer cards off for this check.
UPDATE public.content_items SET active = false WHERE kind = 'answer_card' AND 'explore_culture' = ANY (rooms) AND source <> 'ai';
SELECT pg_temp.make('gen1', 'cap', pg_temp.setup('explore_culture', 'crew', 3, 4, '{"destination": "Kyoto, Japan"}'));
SELECT is((SELECT count(*)::int FROM public.trip_schedule WHERE trip_id = pg_temp.id('gen1') AND kind = 'answer_card' AND content_item_id IS NOT NULL), 0,
          'a pending draft is never dealt');
SELECT is((public.content_gen_needs(pg_temp.id('gen1'))->'needs') @> '[{"kind": "answer_card", "pending": 1}]', true,
          'the top-up sees the pool is empty and a draft already waits for review');
SELECT tests.authenticate_as(tests.user_id('admin'));
SELECT is((public.admin_save_content_item(pg_temp.id('draft'), '{"reviewed": true, "active": true}')).reviewed, true, 'an admin approves it');
SELECT ok(EXISTS (SELECT 1 FROM public.admin_content_items('answer_card', 'ai', NULL, 0) WHERE id = pg_temp.id('draft')), '"ai" lists the drafts');
SELECT tests.clear_authentication();
SELECT pg_temp.make('gen2', 'cap', pg_temp.setup('explore_culture', 'crew', 3, 4, '{"destination": "Kyoto, Japan"}'));
SELECT ok((SELECT count(*) > 0 AND bool_and(content_item_id = pg_temp.id('draft')) FROM public.trip_schedule
           WHERE trip_id = pg_temp.id('gen2') AND kind = 'answer_card'), 'once approved, pick_content deals it');
UPDATE public.content_items SET active = true WHERE kind = 'answer_card' AND source <> 'ai';
-- Variety: a player's two quick cards of a day are different kinds of task.
UPDATE public.content_items SET active = false WHERE kind = 'ws_quick';
INSERT INTO public.content_items (kind, rooms, modes, body, task_type, layer, source, source_ref) VALUES
  ('ws_quick', '{window_seat}', '{trip,solo}', 'QA: snap a blue door.', 'photo', 'art', 'curated', 'qa-v1'),
  ('ws_quick', '{window_seat}', '{trip,solo}', 'QA: snap a red bike.', 'photo', 'daily_life', 'curated', 'qa-v2'),
  ('ws_quick', '{window_seat}', '{trip,solo}', 'QA: ask how to say hello.', 'ask', 'language', 'curated', 'qa-v3');
SELECT pg_temp.make('var', 'solo', pg_temp.setup('window_seat', 'solo', 20, 3));
SELECT is((SELECT count(DISTINCT c.task_type)::int FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
           WHERE s.trip_id = pg_temp.id('var') AND s.kind = 'ws_quick'
             AND s.day = (SELECT min(day) FROM public.trip_schedule WHERE trip_id = pg_temp.id('var') AND kind = 'ws_quick')), 2,
          'nobody gets the same kind of task twice in a day while the pool allows (PDF p.8)');

-- ---------------------------------------------------------------- account deletion
SELECT is((SELECT count(*)::int FROM public.ws_day_ratings WHERE user_id = tests.user_id('b'))
          + (SELECT count(*)::int FROM public.teach_it_entries WHERE user_id = tests.user_id('b')), 2, 'b has a rating and a fact');
DELETE FROM auth.users WHERE id = tests.user_id('b');
SELECT is((SELECT count(*)::int FROM public.ws_day_ratings WHERE user_id = tests.user_id('b'))
          + (SELECT count(*)::int FROM public.teach_it_entries WHERE user_id = tests.user_id('b')), 0,
          'deleting an account removes their ratings and Teach it facts');

SELECT * FROM finish();
ROLLBACK;
