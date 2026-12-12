-- Founder Flow Add-on, Dec 2026 (Phase 1, A2): a Learn card every Pre-Flight day. A fact or phrase
-- about the place, "Got it", 1 point (provisional default until the founder sets the value).
--
-- - New schedule kind learn_card: one crew item per Pre-Flight day (user_id NULL, like Daily
--   Discovery and Daily Card), slot = the date. Skip means no Pre-Flight days, so no Learn cards.
-- - Its content is a Daily Discovery fact (content kind daily_discovery without choices), dealt by
--   the same pick_content pipeline. 16 starter facts are added (10 for trip / Window Seat, 6 for the
--   at-home culture rooms); the library had 2 travel facts.
-- - The Daily Discovery quiz stays on question days (every other day from day 1). The fact-only
--   Discovery the other Pre-Flight days used to show is now that day's Learn card. Trip Season is
--   unchanged. Items that already opened stay (plan_trip only removes unopened ones), so answers and
--   points already given are kept.
-- - "Got it" goes through answer_daily: one daily_answers row per player and card (primary key) and
--   one ledger row per player and card (award_points), so retries and double taps award once. Points
--   follow award_points: none in rooms without points, offline play or sandboxes. Pre-Flight only,
--   so they count toward the Early Bird crown.
-- - Trips whose Pre-Flight is still running or ahead are planned again, so they get Learn cards now.
--
-- Rollback: re-run trip_private.desired_schedule_core, fill_schedule_content and pick_content from
-- the baseline, answer_daily from 20261030120000_m3_daily_play.sql and content_kinds from
-- 20261031100000_m3_journal_guide.sql; DELETE FROM trip_schedule WHERE kind = 'learn_card';
-- DELETE FROM points_ledger WHERE source = 'learn_card'; DELETE FROM points_rules WHERE source =
-- 'learn_card'; restore trip_schedule_kind_check without 'learn_card'; DELETE FROM content_items
-- WHERE source = 'starter' AND source_ref LIKE 'learn-%'.

ALTER TABLE public.trip_schedule DROP CONSTRAINT trip_schedule_kind_check;
ALTER TABLE public.trip_schedule ADD CONSTRAINT trip_schedule_kind_check CHECK (kind = ANY (ARRAY[
  'phase', 'call_night', 'crowning', 'daily_discovery', 'daily_card', 'sealed_quest', 'showcase',
  'airport_mission', 'home_mission', 'surprise_drop', 'trip_quest', 'ws_quest', 'journal_prompt',
  'learn_card']));

INSERT INTO public.points_rules (source, season, points_min, points_max, cap_group, cap_per_trip, per_day, label)
VALUES ('learn_card', 'preflight', 1, 1, NULL, NULL, 1, 'Learn card')
ON CONFLICT (source) DO NOTHING;

-- A Learn card is dealt from the Daily Discovery facts.
CREATE OR REPLACE FUNCTION trip_private.content_kinds(p_kind text, p_variant text) RETURNS text[]
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  SELECT CASE p_kind
    WHEN 'surprise_drop' THEN ARRAY['drop_' || p_variant]
    WHEN 'trip_quest' THEN ARRAY['trip_quest', 'ws_quest', 'sealed_quest']
    WHEN 'ws_quest' THEN ARRAY['ws_quest', 'trip_quest']
    WHEN 'learn_card' THEN ARRAY['daily_discovery']
    ELSE ARRAY[p_kind] END
$$;

-- Unchanged except that a Learn card only takes facts (no answer choices).
CREATE OR REPLACE FUNCTION trip_private.pick_content(p_trip uuid, p_kind text, p_variant text, p_seed text) RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  SELECT c.id
  FROM public.trips t
  JOIN public.content_items c ON c.kind = ANY (trip_private.content_kinds(p_kind, p_variant)) AND trip_private.content_fits(c, t)
  WHERE t.id = p_trip
    AND (p_kind <> 'daily_discovery' OR (p_variant = 'question') = (cardinality(c.choices) > 0))
    AND (p_kind <> 'learn_card' OR coalesce(cardinality(c.choices), 0) = 0)
    AND (p_kind <> 'surprise_drop' OR p_variant IN ('speed', 'photo') OR cardinality(c.items) > 0)
  ORDER BY (SELECT count(*) FROM public.trip_schedule s WHERE s.trip_id = p_trip AND s.content_item_id = c.id),
           -- A solo player's traveler type first (R-351, R-352: foodie, explorer, chill…)
           (c.vibe IS NOT NULL AND c.vibe = ANY (t.traveler_types)) DESC,
           (c.vibe IS NOT NULL AND c.vibe = t.vibe) DESC,
           (c.focus IS NOT NULL AND c.focus = ANY (t.focuses)) DESC,
           (c.culture IS NOT NULL) DESC,
           trip_private.schedule_hash(p_seed || c.id::text)
  LIMIT 1
$$;

-- Unchanged except for the Pre-Flight loop: Learn card every day, quiz on question days.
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

  IF v_home THEN RETURN; END IF;

  -- Surprise Drops (R-342, Q27): about one every 2–3 days (4-day trip ≈ 2, 10-day ≈ 4–5) on
  -- stored random days after arrival day, opening at a random time 9–11 AM trip time for 24h.
  -- The four games take turns so two drops in a row are different.
  v_drops := least(greatest(cardinality(v_days) - 1, 0), round((t.end_date - t.start_date + 1) * 0.45)::int);
  SELECT array_agg(g ORDER BY trip_private.schedule_hash(v_seed || g)) INTO v_types
  FROM unnest(ARRAY['bingo', 'scavenger', 'speed', 'photo']) g;
  RETURN QUERY
    WITH picked AS (
      SELECT d, row_number() OVER (ORDER BY d) AS n
      FROM (SELECT d FROM unnest(v_days[2:]) d ORDER BY trip_private.schedule_hash(v_seed || d::text) LIMIT v_drops) x
    )
    SELECT 'surprise_drop'::text, d::text, NULL::uuid, d,
           (d + time '09:00' + make_interval(mins => (trip_private.schedule_hash(v_seed || 'open' || d::text) % 121)::int)) AT TIME ZONE ssn.tz,
           (d + time '09:00' + make_interval(mins => (trip_private.schedule_hash(v_seed || 'open' || d::text) % 121)::int)) AT TIME ZONE ssn.tz + interval '24 hours',
           NULL::uuid, v_types[((n - 1) % 4) + 1], NULL::int
    FROM picked;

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

-- Unchanged except for the Learn card's 1 point.
CREATE OR REPLACE FUNCTION trip_private.fill_schedule_content(p_trip uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  t public.trips;
  s record;
  v_item uuid;
  c public.content_items;
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip;
  FOR s IN
    SELECT * FROM public.trip_schedule x
    WHERE x.trip_id = p_trip AND x.content_item_id IS NULL AND x.kind NOT IN ('phase', 'call_night', 'crowning')
      AND (x.closes_at IS NULL OR x.closes_at > now())
    ORDER BY x.opens_at, x.kind, x.slot, x.user_id
  LOOP
    v_item := trip_private.pick_content(p_trip, s.kind, s.variant,
                                        p_trip::text || s.kind || s.slot || coalesce(s.user_id::text, ''));
    CONTINUE WHEN v_item IS NULL;
    SELECT * INTO c FROM public.content_items WHERE id = v_item;
    UPDATE public.trip_schedule
    SET content_item_id = v_item,
        tailored_text = trip_private.tailor_text(c.body, t),
        points = CASE
          WHEN s.kind = 'learn_card' THEN 1
          WHEN s.kind = 'daily_discovery' AND s.variant = 'fact' THEN NULL
          WHEN s.kind IN ('daily_discovery', 'daily_card') THEN CASE WHEN c.answer IS NOT NULL THEN 2 ELSE 1 END
          WHEN s.kind = 'sealed_quest' THEN CASE coalesce(c.difficulty, 'medium') WHEN 'easy' THEN 5 WHEN 'hard' THEN 15 ELSE 10 END
          ELSE s.points END,
        updated_at = now()
    WHERE id = s.id;
  END LOOP;
END
$$;

-- Unchanged except that a Learn card can be played too ("Got it": no choice, 1 point).
CREATE OR REPLACE FUNCTION trip_private.answer_daily(p_item uuid, p_choice integer) RETURNS TABLE(points integer, correct boolean, answer integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  s public.trip_schedule;
  c public.content_items;
  v_phase text;
  v_season text;
  v_correct boolean;
  v_points int := 0;
  v_choice int := p_choice;
BEGIN
  SELECT * INTO s FROM public.trip_schedule WHERE id = p_item;
  IF NOT FOUND OR s.kind NOT IN ('daily_discovery', 'daily_card', 'learn_card') OR NOT trip_private.is_trip_member(s.trip_id, auth.uid()) THEN
    RAISE EXCEPTION 'That card isn''t in your trip';
  END IF;
  IF now() < s.opens_at THEN RAISE EXCEPTION 'That card hasn''t opened yet'; END IF;
  IF s.closes_at IS NOT NULL AND now() >= s.closes_at THEN RAISE EXCEPTION 'That card has closed for the day'; END IF;
  IF EXISTS (SELECT 1 FROM public.daily_answers WHERE schedule_id = p_item AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You''ve already played this one';
  END IF;
  SELECT * INTO c FROM public.content_items WHERE id = s.content_item_id;
  IF s.kind = 'learn_card' THEN
    v_choice := NULL;
  ELSIF cardinality(c.choices) > 0 AND (p_choice IS NULL OR p_choice < 0 OR p_choice >= cardinality(c.choices)) THEN
    RAISE EXCEPTION 'Pick one of the answers';
  END IF;
  v_correct := CASE WHEN s.kind <> 'learn_card' AND c.answer IS NOT NULL THEN v_choice = c.answer END;
  IF s.points IS NOT NULL THEN
    SELECT phase INTO v_phase FROM trip_private.trip_phase(s.trip_id, now());
    v_season := CASE v_phase WHEN 'preflight' THEN 'preflight' WHEN 'trip_season' THEN 'trip_season' END;
    IF v_season IS NOT NULL AND (s.kind = 'daily_discovery' OR v_season = 'preflight') THEN
      v_points := 1 + CASE WHEN v_correct THEN 1 ELSE 0 END;
      IF trip_private.award_points(s.trip_id, auth.uid(), v_season, s.kind, s.id, v_points, 'approved', now(), auth.uid()) IS NULL THEN
        v_points := 0;
      END IF;
    END IF;
  END IF;
  INSERT INTO public.daily_answers (schedule_id, trip_id, user_id, choice, correct, points)
  VALUES (p_item, s.trip_id, auth.uid(), v_choice, v_correct, v_points);
  RETURN QUERY SELECT v_points, v_correct, CASE WHEN s.kind = 'learn_card' THEN NULL::int ELSE c.answer END;
END
$$;

-- Starter Learn cards (also in supabase/seed/content_starter.csv). Rows already there are left as
-- they are, so edits made in Content admin aren't overwritten.
INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title,
                                  body, insight, choices, answer, items, source, source_ref, reviewed, review_note) VALUES
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'language', NULL, NULL, NULL, 13, false, 'Say thank you', 'Learn how to say thank you in the main language of {destination}, and use it once today.', 'A thank-you in the local language opens a lot of doors.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-01', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'manners', NULL, NULL, NULL, 13, false, 'Tipping', 'Find out how tipping works in {destination}: at a café, in a taxi and at a hotel.', 'Tipping rules change a lot from one place to the next.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-02', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'food', NULL, NULL, NULL, 13, false, 'The famous dish', 'Look up the dish {destination} is best known for and why people love it.', 'One dish can tell a whole story about a place.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-03', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Getting around', 'Find out how people usually get around {destination}: on foot, by bus, by train or by bike.', 'Moving like a local saves time and shows you more.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-04', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'language', NULL, NULL, NULL, 13, false, 'Please and excuse me', 'Learn how to say please and excuse me in the main language of {destination}.', 'Two small words make every queue and crowd easier.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-05', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'food', NULL, NULL, NULL, 13, false, 'Local mealtimes', 'Find out when people in {destination} usually eat lunch and dinner.', 'Eating on local time means livelier streets and fuller kitchens.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-06', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'manners', NULL, NULL, NULL, 13, false, 'One custom to know', 'Look up one custom visitors to {destination} are asked to respect.', 'Knowing one custom before you land makes you a better guest.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-07', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'language', NULL, NULL, NULL, 13, false, 'Count to five', 'Learn to count from one to five in the main language of {destination}.', 'Numbers help with prices, tables and tickets.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-08', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'holidays', NULL, NULL, NULL, 13, false, 'A local celebration', 'Find out about a festival or holiday celebrated in {destination} and when it happens.', 'Celebrations show what a place cares about most.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-09', true, NULL),
  ('daily_discovery', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'music', NULL, NULL, NULL, 13, false, 'The sound of the place', 'Listen to one song from {country} today and find out who sings it.', 'Music is the fastest way to feel a place before you get there.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-t-10', true, NULL),
  ('daily_discovery', ARRAY['explore_culture', 'show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Hello and thank you', 'Learn how to say hello and thank you in a language of {culture}.', 'Two words are enough to start a conversation.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-h-01', true, NULL),
  ('daily_discovery', ARRAY['explore_culture', 'show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'A dish for home', 'Look up a dish from {culture} that is easy to make at home.', 'Cooking is one of the easiest ways into a culture.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-h-02', true, NULL),
  ('daily_discovery', ARRAY['explore_culture', 'show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'A holiday', 'Find out about a holiday {culture} celebrates and how families mark it.', 'Holidays show what people hold on to.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-h-03', true, NULL),
  ('daily_discovery', ARRAY['explore_culture', 'show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'A song', 'Listen to one song from {culture} today and find out what it''s about.', 'A song carries the mood of a place.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-h-04', true, NULL),
  ('daily_discovery', ARRAY['explore_culture', 'show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'At the table', 'Find out one thing guests are expected to do at a meal in {culture}.', 'Table manners are a small window into how people treat each other.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-h-05', true, NULL),
  ('daily_discovery', ARRAY['explore_culture', 'show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Game time', 'Look up a game or sport that is popular in {culture}.', 'Games show how people like to spend time together.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-h-06', true, NULL)
ON CONFLICT (source, source_ref) DO NOTHING;

-- Trips whose Pre-Flight hasn't ended get their Learn cards now.
SELECT trip_private.plan_trip(t.id)
FROM public.trips t
WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL
  AND EXISTS (SELECT 1 FROM trip_private.trip_phase_windows(t.id) w
              WHERE w.phase = 'preflight' AND w.ends_at > w.starts_at AND w.ends_at > now());
