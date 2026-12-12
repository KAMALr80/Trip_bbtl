-- Founder Flow Add-on, Dec 2026 (Phase 3, C1): Bingo and Scavenger Hunt in every Trip Season room.
--   PDF: "Every room gets Bingo, Scavenger Hunt and the other Trip Season games, not just real
--   trips. Tasks change by where people are. Trip: out exploring. At home: home versions, e.g. Bingo
--   squares like 'use a Japanese ingredient' or 'watch an anime episode'; a hunt around the house or
--   a local Asian grocery (find a snack, a sauce, a tea) with photo proof." Room pages: Window Seat
--   "solo-friendly (beat your own score)"; show your culture "Around your home and neighborhood".
--
-- - Cadence (provisional, Q35): the Surprise Drop pattern, now in Going on a Trip, Window Seat,
--   Explore a Culture and Show your culture alike: about one drop every 2–3 days on stored random days
--   after the first Trip Season day, opening 9–11 AM local time for 24 hours (unchanged count). Not
--   daily: the PDF doesn't ask for that.
-- - Which games: Bingo and the Scavenger Hunt come first (their order is a stable hash of the trip),
--   so any trip with two or more drops gets both; then Speed and Photo on travel rooms; then round
--   again. Two drops in a row are never the same game. At-home rooms play only Bingo and the Hunt
--   (home versions). A one-drop trip gets one of the two by the same stable hash.
-- - Reconciliation: a drop that has opened keeps its game (and its content, proofs and points);
--   drops that haven't opened follow the new order and are dealt again if their game changes. The
--   rest of plan_trip is unchanged, so repeated planning adds nothing and awards nothing.
-- - Points, proofs, Crew Check, the AI check, solo self-honour, "present live" and settle_drops are
--   the existing drop rules, unchanged. Off-app play still gets no drops.
-- - Content: home Bingo / Hunt for Explore a Culture (ingredient, show, a local store: snack, sauce,
--   tea) and Show your culture (family, home, neighbourhood), tagged at_home only, so travel rooms
--   never get them; two more travel ones from the Window Seat page. Travel squares need no cooking or
--   supplies.
--
-- Rollback: re-run desired_schedule_core from 20261212110000_quest1_finale_quest2_at_home.sql;
-- DELETE FROM trip_schedule WHERE kind = 'surprise_drop' AND opens_at > now() AND trip_id IN (SELECT id
-- FROM trips WHERE room IN ('explore_culture', 'show_culture')); DELETE FROM content_items WHERE source
-- = 'starter' AND source_ref IN (the keys below).

-- Unchanged except for the Trip Season drops (every room, Bingo and the Hunt first).
CREATE OR REPLACE FUNCTION trip_private.desired_schedule_core(p_trip uuid) RETURNS TABLE(kind text, slot text, user_id uuid, day date, opens_at timestamp with time zone, closes_at timestamp with time zone, ref_id uuid, variant text, points integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  t public.trips;
  r jsonb;
  v_home boolean;
  pre record; tko record; ssn record;
  v_seed text := p_trip::text;
  v_players uuid[];
  v_d date;
  v_i int;
  v_days date[];
  v_drops int;
  v_types text[];
  v_last_night timestamptz;
  v_used jsonb;
  v_prev text;
  v_game text;
  v_open timestamptz;
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip;
  IF NOT FOUND THEN RETURN; END IF;
  r := trip_private.room_rules(t.room);
  v_home := (r->>'atHome')::boolean;

  -- Phase markers, call nights and the crowning night (M2-12).
  RETURN QUERY
    SELECT 'phase'::text, w.phase, NULL::uuid, (w.starts_at AT TIME ZONE w.tz)::date, w.starts_at, w.ends_at,
           NULL::uuid, NULL::text, NULL::int
    FROM trip_private.trip_phase_windows(p_trip) w WHERE w.ends_at > w.starts_at;
  RETURN QUERY
    SELECT 'call_night'::text, c.id::text, NULL::uuid, (c.starts_at AT TIME ZONE t.home_timezone)::date, c.starts_at,
           c.starts_at + interval '3 hours', c.id, NULL::text, NULL::int
    FROM public.call_nights c WHERE c.trip_id = p_trip;
  IF t.crowning_at IS NOT NULL THEN
    RETURN QUERY SELECT 'crowning'::text, ''::text, NULL::uuid,
      (t.crowning_at AT TIME ZONE CASE WHEN v_home THEN t.home_timezone ELSE coalesce(t.trip_timezone, t.home_timezone) END)::date,
      t.crowning_at, t.crowning_at + interval '4 hours', NULL::uuid, NULL::text, NULL::int;
  END IF;

  IF t.room = 'game_night' THEN RETURN; END IF;

  SELECT * INTO pre FROM trip_private.trip_phase_windows(p_trip) w WHERE w.phase = 'preflight';
  SELECT * INTO tko FROM trip_private.trip_phase_windows(p_trip) w WHERE w.phase = 'takeoff';
  SELECT * INTO ssn FROM trip_private.trip_phase_windows(p_trip) w WHERE w.phase = 'trip_season';
  SELECT coalesce(array_agg(m.user_id ORDER BY m.user_id), '{}') INTO v_players
  FROM public.trip_members m WHERE m.trip_id = p_trip AND m.status = 'approved';

  -- Pre-Flight: a Learn card (Home) and Daily Card (Play) every day; a Daily Discovery quiz every
  -- other day from day 1 (Q22). Sealed quests 3 days before each call night (R-321); one Showcase each.
  IF pre.ends_at > pre.starts_at THEN
    v_i := 0;
    FOR v_d IN SELECT generate_series((pre.starts_at AT TIME ZONE pre.tz)::date, (pre.ends_at AT TIME ZONE pre.tz)::date - 1, interval '1 day')::date LOOP
      -- Question days keep their Daily Discovery quiz. Every day also has a Learn card (Dec 2026
      -- add-on), which replaces the fact-only Discovery those other days had.
      IF v_i % 2 = 0 THEN
        RETURN QUERY SELECT 'daily_discovery'::text, v_d::text, NULL::uuid, v_d, v_d::timestamp AT TIME ZONE pre.tz,
          (v_d + 1)::timestamp AT TIME ZONE pre.tz, NULL::uuid, 'question'::text, NULL::int;
      END IF;
      RETURN QUERY SELECT 'learn_card'::text, v_d::text, NULL::uuid, v_d, v_d::timestamp AT TIME ZONE pre.tz,
        (v_d + 1)::timestamp AT TIME ZONE pre.tz, NULL::uuid, 'fact'::text, NULL::int;
      -- Answer card (Dec 2026 add-on, Phase 2): one per player per day, their own prompt.
      IF t.play_mode <> 'offline' THEN
        RETURN QUERY SELECT 'answer_card'::text, v_d::text, p.uid, v_d, v_d::timestamp AT TIME ZONE pre.tz,
          (v_d + 1)::timestamp AT TIME ZONE pre.tz, NULL::uuid, v_d::text, NULL::int
          FROM unnest(v_players) p(uid);
      END IF;
      RETURN QUERY SELECT 'daily_card'::text, v_d::text, NULL::uuid, v_d, v_d::timestamp AT TIME ZONE pre.tz,
        (v_d + 1)::timestamp AT TIME ZONE pre.tz, NULL::uuid, NULL::text, NULL::int;
      v_i := v_i + 1;
    END LOOP;
    IF t.play_mode <> 'offline' THEN
      RETURN QUERY
        SELECT 'sealed_quest'::text, c.id::text, p.uid, (greatest(c.starts_at - interval '3 days', pre.starts_at) AT TIME ZONE pre.tz)::date,
               greatest(c.starts_at - interval '3 days', pre.starts_at), c.starts_at + interval '3 hours', c.id, NULL::text, NULL::int
        FROM public.call_nights c CROSS JOIN unnest(v_players) p(uid)
        WHERE c.trip_id = p_trip AND c.starts_at >= pre.starts_at AND c.starts_at < pre.ends_at;
      -- No call night in Pre-Flight (Dec 2026 add-on, Phase 2): Quest 1 is still dealt, opens with
      -- Pre-Flight and is presented at the crowning / finale night (solo players finish it with a proof).
      IF NOT EXISTS (SELECT 1 FROM public.call_nights c
                     WHERE c.trip_id = p_trip AND c.starts_at >= pre.starts_at AND c.starts_at < pre.ends_at) THEN
        RETURN QUERY
          SELECT 'sealed_quest'::text, 'finale'::text, p.uid, (pre.starts_at AT TIME ZONE pre.tz)::date, pre.starts_at,
                 greatest(coalesce(t.crowning_at + interval '4 hours', ssn.ends_at), pre.ends_at), NULL::uuid, NULL::text, NULL::int
          FROM unnest(v_players) p(uid);
      END IF;
      SELECT max(c.starts_at) + interval '3 hours' INTO v_last_night FROM public.call_nights c WHERE c.trip_id = p_trip;
      RETURN QUERY
        SELECT 'showcase'::text, ''::text, p.uid, (pre.starts_at AT TIME ZONE pre.tz)::date, pre.starts_at,
               greatest(coalesce(v_last_night, pre.ends_at), pre.ends_at), NULL::uuid, NULL::text, 20
        FROM unnest(v_players) p(uid);
    END IF;
  END IF;

  IF t.play_mode = 'offline' THEN RETURN; END IF;

  -- Takeoff: 3 Airport Missions (Home Missions at home), 4 points each, proof until Trip Season
  -- starts; 12 in all (R-331 – R-333).
  IF tko.ends_at > tko.starts_at AND r->>'takeoff' <> 'none' THEN
    RETURN QUERY
      SELECT CASE WHEN v_home THEN 'home_mission' ELSE 'airport_mission' END, n::text, p.uid,
             (tko.starts_at AT TIME ZONE tko.tz)::date, tko.starts_at, ssn.starts_at, NULL::uuid, n::text, 4
      FROM unnest(v_players) p(uid) CROSS JOIN generate_series(1, 3) n;
  END IF;

  IF NOT (ssn.ends_at > ssn.starts_at) THEN RETURN; END IF;
  SELECT array_agg(d::date ORDER BY d) INTO v_days
  FROM generate_series((ssn.starts_at AT TIME ZONE ssn.tz)::date, (ssn.ends_at AT TIME ZONE ssn.tz)::date - 1, interval '1 day') d;

  -- Trip Season: Daily Discovery every day (R-341), question days every other day from day 1.
  FOR v_i IN 1..coalesce(cardinality(v_days), 0) LOOP
    v_d := v_days[v_i];
    RETURN QUERY SELECT 'daily_discovery'::text, v_d::text, NULL::uuid, v_d,
      greatest(v_d::timestamp AT TIME ZONE ssn.tz, ssn.starts_at), (v_d + 1)::timestamp AT TIME ZONE ssn.tz,
      NULL::uuid, CASE WHEN v_i % 2 = 1 THEN 'question' ELSE 'fact' END, NULL::int;
  END LOOP;

  -- Surprise Drops in every Trip Season room (R-342, Q27; Dec 2026 add-on, Phase 3): about one every
  -- 2–3 days (4-day trip ≈ 2, 10-day ≈ 4–5) on stored random days after the first day, opening at a
  -- random time 9–11 AM local time for 24h. Bingo and the Scavenger Hunt come first, so two drops
  -- are one of each; travel rooms then add Speed and Photo; at home it's Bingo and the Hunt only.
  -- Two drops in a row are different. A drop that has opened keeps its game when the plan changes.
  v_drops := least(greatest(cardinality(v_days) - 1, 0), round((t.end_date - t.start_date + 1) * 0.45)::int);
  SELECT array_agg(x.g ORDER BY x.grp, trip_private.schedule_hash(v_seed || x.g)) INTO v_types
  FROM (VALUES ('bingo', 1), ('scavenger', 1), ('speed', 2), ('photo', 2)) x(g, grp)
  WHERE x.grp = 1 OR NOT v_home;
  v_used := '{}'::jsonb;
  v_prev := NULL;
  FOR v_d IN
    SELECT x.d FROM (SELECT d FROM unnest(v_days[2:]) d ORDER BY trip_private.schedule_hash(v_seed || d::text) LIMIT v_drops) x
    ORDER BY x.d
  LOOP
    v_open := (v_d + time '09:00' + make_interval(mins => (trip_private.schedule_hash(v_seed || 'open' || v_d::text) % 121)::int)) AT TIME ZONE ssn.tz;
    SELECT s.variant INTO v_game FROM public.trip_schedule s
    WHERE s.trip_id = p_trip AND s.kind = 'surprise_drop' AND s.slot = v_d::text AND s.user_id IS NULL AND s.opens_at <= now();
    IF v_game IS NULL THEN
      SELECT u.g INTO v_game FROM unnest(v_types) WITH ORDINALITY u(g, o)
      ORDER BY coalesce((v_used->>u.g)::int, 0), u.g IS NOT DISTINCT FROM v_prev, u.o
      LIMIT 1;
    END IF;
    v_used := jsonb_set(v_used, ARRAY[v_game], to_jsonb(coalesce((v_used->>v_game)::int, 0) + 1));
    v_prev := v_game;
    RETURN QUERY SELECT 'surprise_drop'::text, v_d::text, NULL::uuid, v_d, v_open, v_open + interval '24 hours',
      NULL::uuid, v_game, NULL::int;
  END LOOP;

  -- At-home crews (Explore a Culture, Show your culture) also get Quest 2 for the finale night
  -- (Dec 2026 add-on, Phase 2): it can be cooked, made or performed at home.
  IF v_home AND t.play_mode = 'crew' AND t.room IN ('explore_culture', 'show_culture') THEN
    RETURN QUERY SELECT 'trip_quest'::text, ''::text, p.uid, v_days[1], ssn.starts_at,
      greatest(coalesce(t.crowning_at + interval '4 hours', ssn.ends_at), ssn.ends_at), NULL::uuid, NULL::text, 10
      FROM unnest(v_players) p(uid);
  END IF;
  IF v_home THEN RETURN; END IF;

  -- Trip quest per player when Trip Season opens, presented at the crowning night (R-344, Q25).
  IF t.room = 'trip' THEN
    RETURN QUERY SELECT 'trip_quest'::text, ''::text, p.uid, v_days[1], ssn.starts_at,
      greatest(coalesce(t.crowning_at + interval '4 hours', ssn.ends_at), ssn.ends_at), NULL::uuid, NULL::text, 10
      FROM unnest(v_players) p(uid);
  END IF;

  -- Window Seat: a quest every day (5 pts) and an evening journal prompt (2 pts), per player (R-351).
  IF t.room = 'window_seat' THEN
    RETURN QUERY
      SELECT 'ws_quest'::text, d::text, p.uid, d, greatest((d + time '08:00') AT TIME ZONE ssn.tz, ssn.starts_at),
             (d + 1)::timestamp AT TIME ZONE ssn.tz, NULL::uuid, NULL::text, 5
      FROM unnest(v_days) d CROSS JOIN unnest(v_players) p(uid);
    RETURN QUERY
      SELECT 'journal_prompt'::text, d::text, p.uid, d, greatest((d + time '17:00') AT TIME ZONE ssn.tz, ssn.starts_at),
             (d + 1 + time '12:00') AT TIME ZONE ssn.tz, NULL::uuid, NULL::text, 2
      FROM unnest(v_days) d CROSS JOIN unnest(v_players) p(uid);
  END IF;
END
$$;

-- Starter home Bingo / Hunt and two more travel ones (also in supabase/seed/content_starter.csv).
INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title,
                                  body, insight, choices, answer, items, source, source_ref, reviewed, review_note) VALUES
  ('drop_bingo', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Taste of home bingo',
   'Bring {culture} into your day at home. Photo for each square.', NULL, '{}'::text[], NULL,
   ARRAY['use a {culture} ingredient', 'watch an episode of a show from {culture}', 'find something at home made in {culture}', 'say a {culture} phrase to someone', 'play a song from {culture}', 'try a snack from {culture}', 'write a word in a {culture} language', 'find {culture} on a map', 'set a table the way people in {culture} do']::text[],
   'starter', 'drop-bingo-e-01', true, NULL),
  ('drop_bingo', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Living room bingo',
   'Turn your living room into {culture} for a day. Photo for each square.', NULL, '{}'::text[], NULL,
   ARRAY['a photo of a place in {culture} on your screen', 'a word from {culture} on a sticky note', 'a dish from {culture} on your plate', 'a craft or pattern inspired by {culture}', 'a film or cartoon from {culture}', 'a game people play in {culture}', 'a greeting from {culture} said out loud', 'a holiday {culture} celebrates, explained on paper', 'a drawing of a {culture} landscape']::text[],
   'starter', 'drop-bingo-e-02', true, NULL),
  ('drop_scavenger', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Local store hunt',
   'Find these from {culture} at a local grocery or market. One photo per find.', 'Ask before photographing people, and never hold up the line.', '{}'::text[], NULL,
   ARRAY['a snack from {culture}', 'a sauce from {culture}', 'a tea or soft drink from {culture}', 'a label in a {culture} language', 'a noodle, rice or bread used in {culture}', 'a sweet from {culture}', 'a fresh ingredient used in {culture} cooking']::text[],
   'starter', 'drop-scav-e-01', true, NULL),
  ('drop_scavenger', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Around the house hunt',
   'Hunt your home for links to {culture}. One photo per find.', NULL, '{}'::text[], NULL,
   ARRAY['something made in {culture}', 'a spice used in {culture}', 'a book, film or game linked to {culture}', 'a colour from the {culture} flag', 'a map that shows {culture}', 'something you could gift a friend from {culture}', 'a photo of a {culture} dish on a package or screen']::text[],
   'starter', 'drop-scav-e-02', true, NULL),
  ('drop_bingo', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Family bingo',
   'Show us your {culture} at home. Photo for each square.', NULL, '{}'::text[], NULL,
   ARRAY['something handed down in your family', 'a spice you always have', 'a photo of a family gathering', 'a dish your family makes on holidays', 'a word only your family uses', 'a song your family plays', 'something from your grandparents', 'the way your family sets the table', 'a tradition you still keep']::text[],
   'starter', 'drop-bingo-s-01', true, NULL),
  ('drop_bingo', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Neighbourhood bingo',
   'Find your {culture} around home and the neighbourhood. Photo for each square.', 'Ask before photographing people.', '{}'::text[], NULL,
   ARRAY['a store that feels like home', 'a sign in your family''s language', 'a snack from your childhood', 'a place you celebrate', 'something that smells like home', 'a craft from {culture}', 'a market stall you love', 'a recipe written by hand', 'a game you played as a kid']::text[],
   'starter', 'drop-bingo-s-02', true, NULL),
  ('drop_scavenger', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Feels like home hunt',
   'Find these around your home and neighbourhood. One photo per find.', NULL, '{}'::text[], NULL,
   ARRAY['a store or spot that feels like home', 'something your grandparents would recognise', 'a sweet from your childhood', 'a dish your family makes for holidays', 'an object that tells your family''s story', 'a word on a label you grew up with', 'a song that means {culture} to you']::text[],
   'starter', 'drop-scav-s-01', true, NULL),
  ('drop_scavenger', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Pantry hunt',
   'Open the cupboards and find your {culture}. One photo per find.', NULL, '{}'::text[], NULL,
   ARRAY['a spice your family always has', 'a tea or drink from your childhood', 'a pot or tool your family cooks with', 'an ingredient outsiders don''t know', 'a snack you share with friends', 'a label in your family''s language', 'something you bring back from family visits']::text[],
   'starter', 'drop-scav-s-02', true, NULL),
  ('drop_bingo', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Window seat bingo',
   'Spot these around {destination} today. Photo for each square.', NULL, '{}'::text[], NULL,
   ARRAY['a local breakfast', 'a view worth a postcard', 'a word you can''t pronounce', 'a street musician', 'a door painted a wild colour', 'someone wearing a team jersey', 'a local market', 'a hand-written menu', 'a bridge or a river']::text[],
   'starter', 'drop-bingo-05', true, NULL),
  ('drop_scavenger', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Old and handmade hunt',
   'Find and photograph as many as you can in {destination} before the drop closes.', NULL, '{}'::text[], NULL,
   ARRAY['the oldest building on the street', 'a handmade souvenir', 'a snack under one dollar', 'a hand-written sign', 'the best view in town', 'a public clock', 'a local newspaper']::text[],
   'starter', 'drop-scav-05', true, NULL)
ON CONFLICT (source, source_ref) DO NOTHING;

-- Trips that haven't ended get their Trip Season drops now (drops that have opened stay as they are).
SELECT trip_private.plan_trip(t.id)
FROM public.trips t
WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL AND t.end_date >= current_date;
