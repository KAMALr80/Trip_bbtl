-- Founder Flow Add-on, Dec 2026 (Phase 2, B1): the Pre-Flight Answer card.
--   PDF: "a question of the day. If it's not too complicated, each person gets a different question.
--   You see the crew's answers only after you post yours, then react (heart, laugh). Answering earns
--   the points; the most-reacted answer of the day gets a small bonus (about +2)." Fallback allowed:
--   "everyone gets the same question and the post-first rule keeps it fair."
--
-- - Schedule kind answer_card: one item per player per Pre-Flight day (not for off-app play), dealt
--   from content kind answer_card by pick_content. Items are filled least-used first, so a crew gets
--   different prompts while the pool lasts and shares them after; a dealt prompt is kept (plan_trip
--   only re-deals items that haven't opened), so reconciling never changes one already answered.
-- - Answers and reactions live in tables clients can't read or write directly (RLS on, no policies,
--   no grants; not in the realtime publication). Everything goes through:
--     post_answer_card(item, body)  your own item, open, 1–280 characters, the content guard;
--                                   once only; 1 point (Pre-Flight season, provisional).
--     answer_board(trip, day)       nothing until you've posted that day; then that day's answers
--                                   of the crew (just yours in a solo trip), with prompts, names and
--                                   reaction counts.
--     react_answer(answer, emoji)   heart or laugh, not on your own, only after posting that day,
--                                   until the day closes; one reaction per person per answer, which
--                                   can be changed or removed (NULL). Repeats are safe.
-- - Settlement: when a day closes, the answers with the most reactions from other crew members (at
--   least one) each get +2 (answer_card_bonus, provisional). settle_answer_cards runs from the
--   5-minute crowning job and again inside crown_season before the Early Bird crown, so the last
--   day's bonus is in before the crown. Idempotent: an advisory lock, trip_schedule.settled_at and the
--   ledger's (trip, user, source, ref) key. Solo trips and off-app play get no bonus.
-- - {culture} in content now reads as the destination's country ("Japan"), not the stored code ("JP");
--   items already dealt keep their text.
-- - scrub_deleted_account removes a deleted player's answers and reactions; both tables have the
--   archive guard.
--
-- Rollback: re-run desired_schedule_core, fill_schedule_content, tailor_text, scrub_deleted_account,
-- crown_season(uuid, text, text) and live_and_crowns_due from the files before this one; DROP the
-- public and trip_private functions below and both tables; DELETE FROM trip_schedule WHERE kind =
-- 'answer_card'; DELETE FROM points_ledger WHERE source IN ('answer_card', 'answer_card_bonus');
-- DELETE FROM points_rules likewise; restore both kind checks; DELETE FROM content_items WHERE source =
-- 'starter' AND source_ref LIKE 'answer-%'.

ALTER TABLE public.content_items DROP CONSTRAINT content_items_kind_check;
ALTER TABLE public.content_items ADD CONSTRAINT content_items_kind_check CHECK (kind = ANY (ARRAY[
  'daily_discovery', 'daily_card', 'sealed_quest', 'showcase', 'airport_mission', 'home_mission', 'drop_bingo',
  'drop_scavenger', 'drop_speed', 'drop_photo', 'trip_quest', 'ws_quest', 'journal_prompt', 'wrapup_question',
  'flight_game', 'answer_card']));
ALTER TABLE public.trip_schedule DROP CONSTRAINT trip_schedule_kind_check;
ALTER TABLE public.trip_schedule ADD CONSTRAINT trip_schedule_kind_check CHECK (kind = ANY (ARRAY[
  'phase', 'call_night', 'crowning', 'daily_discovery', 'daily_card', 'sealed_quest', 'showcase',
  'airport_mission', 'home_mission', 'surprise_drop', 'trip_quest', 'ws_quest', 'journal_prompt',
  'learn_card', 'answer_card']));
-- The crowning job looks for closed, unsettled Answer card days.
CREATE INDEX trip_schedule_answer_unsettled ON public.trip_schedule (closes_at)
  WHERE kind = 'answer_card' AND settled_at IS NULL;

INSERT INTO public.points_rules (source, season, points_min, points_max, cap_group, cap_per_trip, per_day, label) VALUES
  ('answer_card', 'preflight', 1, 1, NULL, NULL, 1, 'Answer card'),
  ('answer_card_bonus', 'preflight', 2, 2, NULL, NULL, NULL, 'Most-reacted answer')
ON CONFLICT (source) DO NOTHING;

-- {culture}: trips.cultures holds country codes ("JP"); show the destination's country name instead.
CREATE OR REPLACE FUNCTION trip_private.tailor_text(p_text text, t public.trips) RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  SELECT replace(replace(replace(replace(p_text,
    '{destination}', coalesce(nullif(t.passport_city, ''), nullif(split_part(t.destination, ',', 1), ''), 'your destination')),
    '{city}', coalesce(nullif(t.passport_city, ''), nullif(split_part(t.destination, ',', 1), ''), 'your city')),
    '{country}', coalesce(nullif(btrim(reverse(split_part(reverse(t.destination), ',', 1))), ''), 'the country')),
    '{culture}', coalesce(nullif(btrim(reverse(split_part(reverse(t.destination), ',', 1))), ''), t.cultures[1], 'this culture'))
$$;

-- Unchanged except for the Answer cards in the Pre-Flight loop.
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

-- Unchanged except for the Answer card's 1 point.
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
          WHEN s.kind = 'answer_card' THEN 1
          WHEN s.kind = 'daily_discovery' AND s.variant = 'fact' THEN NULL
          WHEN s.kind IN ('daily_discovery', 'daily_card') THEN CASE WHEN c.answer IS NOT NULL THEN 2 ELSE 1 END
          WHEN s.kind = 'sealed_quest' THEN CASE coalesce(c.difficulty, 'medium') WHEN 'easy' THEN 5 WHEN 'hard' THEN 15 ELSE 10 END
          ELSE s.points END,
        updated_at = now()
    WHERE id = s.id;
  END LOOP;
END
$$;

-- Unchanged except that an Answer card prefers a prompt nobody has that day.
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
  -- Answer cards: a prompt not yet dealt that day first, so a crew gets different ones (variant = day).
  ORDER BY (SELECT count(*) FROM public.trip_schedule s WHERE p_kind = 'answer_card' AND s.trip_id = p_trip AND s.kind = 'answer_card'
              AND s.variant = p_variant AND s.content_item_id = c.id),
           (SELECT count(*) FROM public.trip_schedule s WHERE s.trip_id = p_trip AND s.content_item_id = c.id),
           -- A solo player's traveler type first (R-351, R-352: foodie, explorer, chill…)
           (c.vibe IS NOT NULL AND c.vibe = ANY (t.traveler_types)) DESC,
           (c.vibe IS NOT NULL AND c.vibe = t.vibe) DESC,
           (c.focus IS NOT NULL AND c.focus = ANY (t.focuses)) DESC,
           (c.culture IS NOT NULL) DESC,
           trip_private.schedule_hash(p_seed || c.id::text)
  LIMIT 1
$$;

-- ---------------------------------------------------------------- answers and reactions
CREATE TABLE public.answer_card_answers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trip_id uuid NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  schedule_id uuid NOT NULL UNIQUE REFERENCES public.trip_schedule(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  day date NOT NULL,
  prompt text NOT NULL,
  body text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 280),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX answer_card_answers_day ON public.answer_card_answers (trip_id, day);
CREATE TABLE public.answer_card_reactions (
  answer_id uuid NOT NULL REFERENCES public.answer_card_answers(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  emoji text NOT NULL CHECK (emoji IN ('heart', 'laugh')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (answer_id, user_id)
);
ALTER TABLE public.answer_card_answers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.answer_card_reactions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.answer_card_answers, public.answer_card_reactions FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.answer_card_answers, public.answer_card_reactions TO service_role;
CREATE TRIGGER answer_card_answers_archive_guard BEFORE INSERT OR UPDATE ON public.answer_card_answers
  FOR EACH ROW EXECUTE FUNCTION trip_private.guard_archived_trip();
CREATE TRIGGER answer_card_reactions_archive_guard BEFORE INSERT OR UPDATE ON public.answer_card_reactions
  FOR EACH ROW EXECUTE FUNCTION trip_private.guard_archived_trip();

-- Post your answer to your own open Answer card. Returns the points it earned (1, or 0 where the
-- room or mode has no points).
CREATE FUNCTION trip_private.post_answer_card(p_item uuid, p_body text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE s public.trip_schedule; v_body text := trip_private.trim_answer(p_body); v_id uuid; v_points int := 0; v_phase text;
BEGIN
  SELECT * INTO s FROM public.trip_schedule WHERE id = p_item;
  IF NOT FOUND OR s.kind <> 'answer_card' OR s.user_id IS DISTINCT FROM auth.uid()
     OR NOT trip_private.is_trip_member(s.trip_id, auth.uid()) THEN
    RAISE EXCEPTION 'That isn''t one of your Answer cards';
  END IF;
  IF now() < s.opens_at THEN RAISE EXCEPTION 'That card hasn''t opened yet'; END IF;
  IF s.closes_at IS NOT NULL AND now() >= s.closes_at THEN RAISE EXCEPTION 'That card has closed for the day'; END IF;
  IF s.content_item_id IS NULL OR s.tailored_text IS NULL THEN RAISE EXCEPTION 'This card isn''t ready yet'; END IF;
  IF char_length(v_body) NOT BETWEEN 1 AND 280 THEN RAISE EXCEPTION 'Write 1 to 280 characters'; END IF;
  IF NOT trip_private.content_text_safe(v_body) THEN RAISE EXCEPTION 'Please reword that'; END IF;
  INSERT INTO public.answer_card_answers (trip_id, schedule_id, user_id, day, prompt, body)
  VALUES (s.trip_id, s.id, auth.uid(), s.day, s.tailored_text, v_body)
  ON CONFLICT (schedule_id) DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'You''ve already answered this one'; END IF;
  SELECT phase INTO v_phase FROM trip_private.trip_phase(s.trip_id, now());
  IF s.points IS NOT NULL AND v_phase = 'preflight'
     AND trip_private.award_points(s.trip_id, auth.uid(), 'preflight', 'answer_card', s.id, s.points, 'approved', now(), auth.uid()) IS NOT NULL THEN
    v_points := s.points;
  END IF;
  RETURN v_points;
END $$;

-- A day's answers. Empty until the caller has posted that day (the post-first rule); then the
-- crew's answers that day (only the caller's own in a solo trip).
CREATE FUNCTION trip_private.answer_board(p_trip uuid, p_day date)
RETURNS TABLE(answer_id uuid, author_id uuid, author_name text, prompt text, body text, posted_at timestamptz,
              hearts integer, laughs integer, my_reaction text, mine boolean, reactions_open boolean)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t public.trips;
BEGIN
  IF NOT trip_private.is_trip_member(p_trip, auth.uid()) THEN RAISE EXCEPTION 'Join this trip first'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.answer_card_answers WHERE trip_id = p_trip AND day = p_day AND user_id = auth.uid()) THEN
    RETURN;
  END IF;
  SELECT * INTO t FROM public.trips WHERE id = p_trip;
  RETURN QUERY
    SELECT a.id, a.user_id, coalesce(pc.game_name, pp.game_name, 'Traveler'), a.prompt, a.body, a.created_at,
           (SELECT count(*)::int FROM public.answer_card_reactions r WHERE r.answer_id = a.id AND r.emoji = 'heart'),
           (SELECT count(*)::int FROM public.answer_card_reactions r WHERE r.answer_id = a.id AND r.emoji = 'laugh'),
           (SELECT r.emoji FROM public.answer_card_reactions r WHERE r.answer_id = a.id AND r.user_id = auth.uid()),
           a.user_id = auth.uid(),
           now() < s.closes_at AND s.settled_at IS NULL AND a.user_id <> auth.uid() AND t.play_mode <> 'solo'
    FROM public.answer_card_answers a
    JOIN public.trip_schedule s ON s.id = a.schedule_id
    LEFT JOIN public.trip_player_cards pc ON pc.trip_id = a.trip_id AND pc.user_id = a.user_id
    LEFT JOIN public.player_profiles pp ON pp.user_id = a.user_id
    WHERE a.trip_id = p_trip AND a.day = p_day
      AND (a.user_id = auth.uid() OR (t.play_mode <> 'solo' AND trip_private.is_trip_member(p_trip, a.user_id)))
    ORDER BY a.user_id = auth.uid() DESC, a.created_at;
END $$;

-- Heart or laugh a crew mate's answer; NULL removes yours. One per person per answer.
CREATE FUNCTION trip_private.react_answer(p_answer uuid, p_emoji text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE a public.answer_card_answers; s public.trip_schedule;
BEGIN
  SELECT * INTO a FROM public.answer_card_answers WHERE id = p_answer;
  IF NOT FOUND OR NOT trip_private.is_trip_member(a.trip_id, auth.uid()) THEN RAISE EXCEPTION 'That answer isn''t in your trip'; END IF;
  IF a.user_id = auth.uid() THEN RAISE EXCEPTION 'You can''t react to your own answer'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.answer_card_answers m WHERE m.trip_id = a.trip_id AND m.day = a.day AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Post your own answer first';
  END IF;
  SELECT * INTO s FROM public.trip_schedule WHERE id = a.schedule_id;
  IF now() >= s.closes_at OR s.settled_at IS NOT NULL THEN RAISE EXCEPTION 'Reactions for this day have closed'; END IF;
  IF p_emoji IS NULL THEN
    DELETE FROM public.answer_card_reactions WHERE answer_id = p_answer AND user_id = auth.uid();
    RETURN;
  END IF;
  IF p_emoji NOT IN ('heart', 'laugh') THEN RAISE EXCEPTION 'Pick a heart or a laugh'; END IF;
  INSERT INTO public.answer_card_reactions (answer_id, trip_id, user_id, emoji) VALUES (p_answer, a.trip_id, auth.uid(), p_emoji)
  ON CONFLICT (answer_id, user_id) DO UPDATE SET emoji = excluded.emoji, updated_at = now()
    WHERE public.answer_card_reactions.emoji IS DISTINCT FROM excluded.emoji;
END $$;

-- Closed days get their most-reacted bonus once. Returns how many days it settled.
CREATE FUNCTION trip_private.settle_answer_cards(p_trip uuid) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t public.trips; d record; w record; n int := 0;
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip;
  IF NOT FOUND THEN RETURN 0; END IF;
  FOR d IN
    SELECT s.day, max(s.closes_at) AS closes FROM public.trip_schedule s
    WHERE s.trip_id = p_trip AND s.kind = 'answer_card' AND s.settled_at IS NULL
    GROUP BY s.day HAVING max(s.closes_at) <= now() ORDER BY s.day
  LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended('answer_card_settle:' || p_trip::text || ':' || d.day::text, 0));
    CONTINUE WHEN NOT EXISTS (SELECT 1 FROM public.trip_schedule s WHERE s.trip_id = p_trip AND s.kind = 'answer_card'
                              AND s.day = d.day AND s.settled_at IS NULL);
    IF t.play_mode NOT IN ('solo', 'offline') THEN
      FOR w IN
        WITH counts AS (
          SELECT a.user_id, a.schedule_id,
                 (SELECT count(*) FROM public.answer_card_reactions r
                  WHERE r.answer_id = a.id AND r.user_id <> a.user_id AND trip_private.is_trip_member(p_trip, r.user_id)) AS c
          FROM public.answer_card_answers a
          WHERE a.trip_id = p_trip AND a.day = d.day AND trip_private.is_trip_member(p_trip, a.user_id))
        SELECT c.user_id, c.schedule_id FROM counts c
        WHERE c.c >= 1 AND c.c = (SELECT max(x.c) FROM counts x)
      LOOP
        PERFORM trip_private.award_points(p_trip, w.user_id, 'preflight', 'answer_card_bonus', w.schedule_id, 2,
                                          'approved', d.closes - interval '1 second', NULL);
      END LOOP;
    END IF;
    UPDATE public.trip_schedule SET settled_at = now()
    WHERE trip_id = p_trip AND kind = 'answer_card' AND day = d.day AND settled_at IS NULL;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION trip_private.post_answer_card(uuid, text), trip_private.answer_board(uuid, date),
  trip_private.react_answer(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION trip_private.post_answer_card(uuid, text), trip_private.answer_board(uuid, date),
  trip_private.react_answer(uuid, text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION trip_private.settle_answer_cards(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION trip_private.settle_answer_cards(uuid) TO service_role;

CREATE FUNCTION public.post_answer_card(p_item uuid, p_body text) RETURNS integer
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.post_answer_card(p_item, p_body) $$;
CREATE FUNCTION public.answer_board(p_trip uuid, p_day date)
RETURNS TABLE(answer_id uuid, author_id uuid, author_name text, prompt text, body text, posted_at timestamptz,
              hearts integer, laughs integer, my_reaction text, mine boolean, reactions_open boolean)
    LANGUAGE sql STABLE SET search_path TO '' AS $$ SELECT * FROM trip_private.answer_board(p_trip, p_day) $$;
CREATE FUNCTION public.react_answer(p_answer uuid, p_emoji text) RETURNS void
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.react_answer(p_answer, p_emoji) $$;
REVOKE ALL ON FUNCTION public.post_answer_card(uuid, text), public.answer_board(uuid, date),
  public.react_answer(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_answer_card(uuid, text), public.answer_board(uuid, date),
  public.react_answer(uuid, text) TO authenticated, service_role;

-- ---------------------------------------------------------------- settlement before crowns
-- Unchanged except that Answer card days are settled first, and the Early Bird crown settles the
-- trip's own days before it reads the standings.
CREATE OR REPLACE FUNCTION trip_private.live_and_crowns_due() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT DISTINCT s.trip_id FROM public.trip_schedule s
           WHERE s.kind = 'answer_card' AND s.settled_at IS NULL AND s.closes_at <= now() LOOP
    n := n + trip_private.settle_answer_cards(r.trip_id);
  END LOOP;
  FOR r IN SELECT id FROM public.live_sessions WHERE status = 'open' AND auto_close_at <= now() LOOP
    PERFORM trip_private.close_live_session(r.id, true); n := n + 1;
  END LOOP;
  FOR r IN
    SELECT t.id FROM public.trips t
    JOIN trip_private.trip_phase_windows(t.id) w ON w.phase = 'preflight'
    WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL AND w.ends_at <= now()
      AND t.end_date >= current_date - 30
      AND NOT EXISTS (SELECT 1 FROM public.trip_crownings c WHERE c.trip_id = t.id AND c.season = 'preflight')
  LOOP
    PERFORM trip_private.crown_season(r.id, 'preflight', 'preflight_close'); n := n + 1;
  END LOOP;
  FOR r IN
    SELECT t.id FROM public.trips t
    WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL AND t.end_date >= current_date - 30
      AND now() >= coalesce(t.crowning_at + interval '4 hours',
            (t.end_date + time '21:00') AT TIME ZONE CASE WHEN (trip_private.room_rules(t.room)->>'atHome')::boolean
              THEN t.home_timezone ELSE coalesce(t.trip_timezone, t.home_timezone) END)
      AND NOT EXISTS (SELECT 1 FROM public.trip_crownings c WHERE c.trip_id = t.id AND c.season = 'trip_season')
      AND NOT EXISTS (SELECT 1 FROM public.live_sessions l WHERE l.trip_id = t.id AND l.status = 'open')
  LOOP
    PERFORM trip_private.crown_season(r.id, 'trip_season', 'fallback'); n := n + 1;
  END LOOP;
  RETURN n;
END
$$;

CREATE OR REPLACE FUNCTION trip_private.crown_season(p_trip uuid, p_season text, p_how text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t public.trips; v_goal int;
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip FOR UPDATE;
  IF EXISTS (SELECT 1 FROM public.trip_crownings WHERE trip_id = p_trip AND season = p_season) THEN RETURN; END IF;
  -- The last Pre-Flight day's Answer card bonus counts toward Early Bird.
  IF p_season = 'preflight' THEN PERFORM trip_private.settle_answer_cards(p_trip); END IF;
  INSERT INTO public.trip_crownings (trip_id, season, how)
  VALUES (p_trip, p_season, CASE WHEN t.play_mode = 'solo' THEN 'solo_goal' ELSE p_how END);
  IF NOT coalesce((trip_private.room_rules(t.room)->>'pointsEnabled')::boolean, false) OR t.play_mode = 'offline' OR t.is_sandbox
     OR (p_season = 'preflight' AND (t.preflight_skipped OR t.preflight_days = 0)) THEN
    RETURN;
  END IF;
  IF t.play_mode = 'solo' THEN
    v_goal := trip_private.solo_goal(p_trip, p_season);
    INSERT INTO public.trip_crowns (trip_id, season, user_id, points, solo_goal)
    SELECT p_trip, p_season, s.user_id, s.points, v_goal FROM trip_private.ranked_standings(p_trip, p_season, false) s
    WHERE v_goal > 0 AND s.points >= v_goal;
  ELSE
    INSERT INTO public.trip_crowns (trip_id, season, user_id, points)
    SELECT p_trip, p_season, s.user_id, s.points FROM trip_private.ranked_standings(p_trip, p_season, false) s
    WHERE s.rank = 1 AND s.points > 0;
  END IF;
END
$$;

-- Unchanged except for the deleted player's Answer cards.
CREATE OR REPLACE FUNCTION trip_private.scrub_deleted_account() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  v_user uuid := OLD.id;
  v_proof record;
BEGIN
  -- The delete screen has already left each trip. Other paths may not have. A Captain's row stays,
  -- because removing it would leave the trip with no leader.
  DELETE FROM public.trip_members WHERE user_id = v_user AND role <> 'captain';
  DELETE FROM public.trip_player_cards WHERE user_id = v_user;

  -- A proof still waiting for the crew would expire later and notify a user who no longer exists.
  -- That insert fails its foreign key and stops expire_proofs for every trip. Expire it now, with
  -- the same points rule expire_proofs uses. Only pending points change, so nothing here can refuse
  -- the delete.
  FOR v_proof IN
    UPDATE public.proofs SET crew_status = 'expired'
    WHERE user_id = v_user AND crew_status = 'waiting'
    RETURNING trip_id, source, schedule_id
  LOOP
    IF v_proof.source <> 'surprise_drop' THEN
      UPDATE public.points_ledger SET status = 'rejected', updated_at = now()
      WHERE trip_id = v_proof.trip_id AND user_id = v_user AND source = v_proof.source
        AND source_ref IS NOT DISTINCT FROM v_proof.schedule_id AND status = 'pending';
    END IF;
  END LOOP;

  -- Free text. Nothing references these rows, and answers already on a locked postcard carry no name.
  DELETE FROM public.wrapup_answers WHERE user_id = v_user;
  DELETE FROM public.journal_entries WHERE user_id = v_user;
  -- Answer cards (Dec 2026): their answers go (reactions on them cascade), and so do their reactions.
  DELETE FROM public.answer_card_answers WHERE user_id = v_user;
  DELETE FROM public.answer_card_reactions WHERE user_id = v_user;
  DELETE FROM public.window_guide_items WHERE author_id = v_user;
  DELETE FROM public.at_home_answers WHERE user_id = v_user;
  DELETE FROM public.weekly_answers WHERE user_id = v_user;
  DELETE FROM public.cost_notes WHERE user_id = v_user;
  DELETE FROM public.checkin_responses WHERE user_id = v_user;
  DELETE FROM public.trip_drafts WHERE user_id = v_user;
  DELETE FROM public.bug_reports WHERE user_id = v_user;
  UPDATE public.cost_shares SET report_note = NULL WHERE user_id = v_user AND report_note IS NOT NULL;
  UPDATE public.solo_quests SET story = NULL, budget_note = NULL
  WHERE user_id = v_user AND (story IS NOT NULL OR budget_note IS NOT NULL);
  UPDATE public.trip_feedback SET change_text = NULL, squad_message = NULL
  WHERE user_id = v_user AND (change_text IS NOT NULL OR squad_message IS NOT NULL);

  -- proofs_check needs a photo path or a body, so a text-only proof keeps an empty body.
  UPDATE public.proofs
  SET body = CASE WHEN photo_path IS NULL THEN '' END,
      ai_reason = NULL,
      photo_removed_at = CASE WHEN photo_path IS NOT NULL THEN coalesce(photo_removed_at, now()) END
  WHERE user_id = v_user;

  -- This player's own schedule rows. A row with a proof stays: deleting it would cascade to the
  -- proof, its crew votes and photo_moderation. Points are unaffected either way, because
  -- points_ledger has no foreign key to the schedule.
  DELETE FROM public.trip_schedule s
  WHERE s.user_id = v_user
    AND NOT EXISTS (SELECT 1 FROM public.proofs p WHERE p.schedule_id = s.id)
    AND NOT EXISTS (SELECT 1 FROM public.daily_answers d WHERE d.schedule_id = s.id AND d.user_id <> v_user)
    AND NOT EXISTS (SELECT 1 FROM public.journal_entries j WHERE j.schedule_id = s.id AND j.user_id <> v_user);
  UPDATE public.trip_schedule SET tailored_text = NULL WHERE user_id = v_user AND tailored_text IS NOT NULL;

  DELETE FROM public.passport_stamps WHERE user_id = v_user;

  -- The postcard stays for the crew: other photos, nameless answers, the crown with no identity.
  -- This player's photos come out because their files are deleted.
  UPDATE public.trip_postcards pc
  SET photos = (SELECT coalesce(jsonb_agg(x.ph ORDER BY x.ord), '[]')
                FROM jsonb_array_elements(pc.photos) WITH ORDINALITY x(ph, ord)
                WHERE x.ph->>'user_id' IS DISTINCT FROM v_user::text),
      crowns = (SELECT coalesce(jsonb_agg(
                         CASE WHEN x.c->>'user_id' = v_user::text
                              THEN x.c || jsonb_build_object('user_id', NULL, 'name', 'Former player')
                              ELSE x.c END ORDER BY x.ord), '[]')
                FROM jsonb_array_elements(pc.crowns) WITH ORDINALITY x(c, ord))
  WHERE pc.photos @> jsonb_build_array(jsonb_build_object('user_id', v_user))
     OR pc.crowns @> jsonb_build_array(jsonb_build_object('user_id', v_user));

  -- The photo wall hides these the way a Captain's removal does; the game rows stay.
  INSERT INTO public.photo_removed (trip_id, photo_path, removed_by)
  SELECT x.trip_id, x.photo_path, v_user FROM (
    SELECT trip_id, photo_path FROM public.bingo_marks WHERE user_id = v_user AND photo_path IS NOT NULL
    UNION SELECT trip_id, photo_path FROM public.quest_posts WHERE user_id = v_user AND photo_path IS NOT NULL
    UNION SELECT trip_id, photo_path FROM public.photo_posts WHERE user_id = v_user
    UNION SELECT trip_id, photo_path FROM public.airport_claims WHERE user_id = v_user AND photo_path IS NOT NULL
  ) x
  ON CONFLICT (trip_id, photo_path) DO NOTHING;

  -- waitlist.user_id is SET NULL on delete, so the row must go before the user does. It can also
  -- predate the account, so match the email, but only one this user proved they own.
  DELETE FROM public.waitlist w
  WHERE w.user_id = v_user
     OR (OLD.email_confirmed_at IS NOT NULL AND lower(w.email) = lower(OLD.email));

  RETURN OLD;
END
$$;

-- Starter Answer card prompts (also in supabase/seed/content_starter.csv): travel, Window Seat,
-- Explore a Culture and nostalgic Show your culture ones. Rows already there are left as they are.
INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title,
                                  body, insight, choices, answer, items, source, source_ref, reviewed, review_note) VALUES
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'One must-do', 'What''s the one thing you refuse to leave {destination} without doing?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-01', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'food', NULL, NULL, NULL, 13, false, 'Brave bite', 'Which food in {destination} are you most scared to try, and why?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-02', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'First stop', 'What''s the first thing you''ll do when you get to {destination}?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-03', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Always packed', 'What''s one thing you always pack, wherever you go?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-04', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'music', NULL, NULL, NULL, 13, false, 'Soundtrack', 'Which song should be the soundtrack of this trip?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-05', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Surprise me', 'What do you think will surprise you most about {destination}?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-06', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Perfect day', 'Describe your perfect day in {destination} in one sentence.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-07', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Best memory', 'What''s your best travel memory so far, in a few words?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-08', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Early or late', 'Morning person or night owl on this trip? Make your case.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-09', true, NULL),
  ('answer_card', ARRAY['trip', 'window_seat']::text[], ARRAY['trip']::text[], 'language', NULL, NULL, NULL, 13, false, 'One word', 'What''s one local word you want to learn before you go?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-t-10', true, NULL),
  ('answer_card', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Most excited', 'What are you most excited to see?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-w-01', true, NULL),
  ('answer_card', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'The feeling', 'What do you want this trip to feel like?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-w-02', true, NULL),
  ('answer_card', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Next time', 'Who would you bring with you next time?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-w-03', true, NULL),
  ('answer_card', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Take-home', 'What do you hope to bring home, besides souvenirs?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-w-04', true, NULL),
  ('answer_card', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'One city', 'If you could visit one city in {culture}, which one and why?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-e-01', true, NULL),
  ('answer_card', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'First taste', 'Which {culture} food would you try first?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-e-02', true, NULL),
  ('answer_card', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Before this week', 'What did you think {culture} was like before this week?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-e-03', true, NULL),
  ('answer_card', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Try at home', 'Which {culture} tradition would you like to try at home?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-e-04', true, NULL),
  ('answer_card', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'A phrase', 'What''s one {culture} word or phrase you''d love to learn?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-e-05', true, NULL),
  ('answer_card', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Theme song', 'If this week had a theme song from {culture}, what would it be?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-e-06', true, NULL),
  ('answer_card', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Childhood plate', 'What dish takes you straight back to childhood?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-s-01', true, NULL),
  ('answer_card', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Set it straight', 'What''s a tradition outsiders get wrong about {culture}?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-s-02', true, NULL),
  ('answer_card', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Who taught you', 'Which elder taught you the most about {culture}?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-s-03', true, NULL),
  ('answer_card', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Smell of home', 'What''s a smell that reminds you of home?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-s-04', true, NULL),
  ('answer_card', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Family saying', 'Which family saying do you still use today?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-s-05', true, NULL),
  ('answer_card', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'A holiday', 'What''s a holiday memory you''ll never forget?', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'answer-s-06', true, NULL)
ON CONFLICT (source, source_ref) DO NOTHING;

-- Trips whose Pre-Flight hasn't ended get their Answer cards now.
SELECT trip_private.plan_trip(t.id)
FROM public.trips t
WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL
  AND EXISTS (SELECT 1 FROM trip_private.trip_phase_windows(t.id) w
              WHERE w.phase = 'preflight' AND w.ends_at > w.starts_at AND w.ends_at > now());
