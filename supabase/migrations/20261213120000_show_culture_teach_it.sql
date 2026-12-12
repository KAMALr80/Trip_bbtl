-- Founder Flow Add-on, Dec 2026 (Phase 3, C3): Show your culture's Learn card "teach it".
--   PDF (Explore a Culture: show your culture): "Learn card: Flips to 'teach it': you add the fact.
--   ... one fact or phrase each day, tap through, small points." Examples: "Share a saying your
--   family uses and what it means", "Teach us a word only people from [culture] would know".
--   "Just me" and "My crew" are both Show your culture modes; "My crew" scoring is still open.
--
-- - Show your culture trips (Just me and My crew; not off-app play) get the Pre-Flight Learn card as
--   variant 'teach': a prompt from content kind teach_prompt, and the player writes the fact, phrase
--   or explanation (1–280 characters, the content guard) through post_teach_it. Other rooms keep the
--   regular Learn card. A Learn card that has opened keeps what it was when the plan is reconciled.
-- - Points: the Learn card's existing point (learn_card, 1, Pre-Flight) the first time a player posts
--   on that card, once per card through the ledger key; editing it later earns nothing. The post also
--   writes the Learn card's daily_answers row, so Learn history is the same. A teach card can't be
--   tapped through with answer_daily. My crew scoring stays the same as every room (Q30 still open).
-- - Visibility (provisional, Q37): Just me — only the author reads it. My crew — once posted, the
--   trip's approved players read it through teach_it_board (no "post first" rule, no reactions: those
--   stay Answer card rules). Not in the trip guide, postcards or any public page.
-- - teach_it_entries has no client grants and the archive guard; scrub_deleted_account removes a
--   deleted player's entries.
--
-- Rollback: re-run desired_schedule_core, answer_daily, scrub_deleted_account and content_kinds from
-- 20261213110000_window_seat_daily_cards_rating.sql / 20261211110000_preflight_learn_card.sql; DROP the
-- teach-it functions and teach_it_entries; UPDATE trip_schedule SET variant = 'fact', content_item_id =
-- NULL WHERE kind = 'learn_card' AND variant = 'teach' AND opens_at > now(); restore the content kind
-- check; DELETE FROM content_items WHERE source = 'starter' AND source_ref LIKE 'teach-%'.

ALTER TABLE public.content_items DROP CONSTRAINT content_items_kind_check;
ALTER TABLE public.content_items ADD CONSTRAINT content_items_kind_check CHECK (kind = ANY (ARRAY[
  'daily_discovery', 'daily_card', 'sealed_quest', 'showcase', 'airport_mission', 'home_mission', 'drop_bingo',
  'drop_scavenger', 'drop_speed', 'drop_photo', 'trip_quest', 'ws_quest', 'journal_prompt', 'wrapup_question',
  'flight_game', 'answer_card', 'ws_quick', 'teach_prompt']));

-- Unchanged except that a "teach it" Learn card deals a teach prompt.
CREATE OR REPLACE FUNCTION trip_private.content_kinds(p_kind text, p_variant text) RETURNS text[]
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  SELECT CASE p_kind
    WHEN 'surprise_drop' THEN ARRAY['drop_' || p_variant]
    WHEN 'trip_quest' THEN ARRAY['trip_quest', 'ws_quest', 'sealed_quest']
    WHEN 'ws_quest' THEN ARRAY['ws_quest', 'trip_quest']
    WHEN 'learn_card' THEN CASE WHEN p_variant = 'teach' THEN ARRAY['teach_prompt'] ELSE ARRAY['daily_discovery'] END
    ELSE ARRAY[p_kind] END
$$;

-- Unchanged except for the Show your culture "teach it" Learn card.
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
      -- Show your culture flips it to "teach it" (Dec 2026 add-on, Phase 3): the player adds the fact.
      -- A Learn card that has opened keeps what it was.
      RETURN QUERY SELECT 'learn_card'::text, v_d::text, NULL::uuid, v_d, v_d::timestamp AT TIME ZONE pre.tz,
        (v_d + 1)::timestamp AT TIME ZONE pre.tz, NULL::uuid,
        coalesce((SELECT s.variant FROM public.trip_schedule s WHERE s.trip_id = p_trip AND s.kind = 'learn_card'
                    AND s.slot = v_d::text AND s.user_id IS NULL AND s.opens_at <= now()),
                 CASE WHEN t.room = 'show_culture' AND t.play_mode <> 'offline' THEN 'teach' ELSE 'fact' END), NULL::int;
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

  -- Window Seat: a main card every day (5 pts; photo, note and a 1–5 rating) and an evening journal
  -- prompt (2 pts), per player (R-351); since Dec 2026 also 2 quick cards each morning (a tap, no points).
  IF t.room = 'window_seat' THEN
    RETURN QUERY
      SELECT 'ws_quest'::text, d::text, p.uid, d, greatest((d + time '08:00') AT TIME ZONE ssn.tz, ssn.starts_at),
             (d + 1)::timestamp AT TIME ZONE ssn.tz, NULL::uuid, NULL::text, 5
      FROM unnest(v_days) d CROSS JOIN unnest(v_players) p(uid);
    RETURN QUERY
      SELECT 'ws_quick'::text, d::text || '#' || n, p.uid, d, greatest((d + time '08:00') AT TIME ZONE ssn.tz, ssn.starts_at),
             (d + 1)::timestamp AT TIME ZONE ssn.tz, NULL::uuid, NULL::text, NULL::int
      FROM unnest(v_days) d CROSS JOIN unnest(v_players) p(uid) CROSS JOIN generate_series(1, 2) n;
    RETURN QUERY
      SELECT 'journal_prompt'::text, d::text, p.uid, d, greatest((d + time '17:00') AT TIME ZONE ssn.tz, ssn.starts_at),
             (d + 1 + time '12:00') AT TIME ZONE ssn.tz, NULL::uuid, NULL::text, 2
      FROM unnest(v_days) d CROSS JOIN unnest(v_players) p(uid);
  END IF;
END
$$;


-- ---------------------------------------------------------------- the entries
CREATE TABLE public.teach_it_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trip_id uuid NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  schedule_id uuid NOT NULL REFERENCES public.trip_schedule(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  day date NOT NULL,
  prompt text NOT NULL,
  body text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 280),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (schedule_id, user_id)
);
CREATE INDEX teach_it_entries_day ON public.teach_it_entries (trip_id, day);
ALTER TABLE public.teach_it_entries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.teach_it_entries FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.teach_it_entries TO service_role;
CREATE TRIGGER teach_it_entries_archive_guard BEFORE INSERT OR UPDATE ON public.teach_it_entries
  FOR EACH ROW EXECUTE FUNCTION trip_private.guard_archived_trip();

-- Write (or rewrite) your fact on today's "teach it" Learn card. Returns the points this call earned:
-- the Learn card's point the first time, 0 after that or where the room has no points.
CREATE FUNCTION trip_private.post_teach_it(p_item uuid, p_body text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  s public.trip_schedule;
  t public.trips;
  v_body text := trip_private.trim_answer(p_body);
  v_new boolean;
  v_points int := 0;
  v_phase text;
BEGIN
  SELECT * INTO s FROM public.trip_schedule WHERE id = p_item;
  IF NOT FOUND OR s.kind <> 'learn_card' OR s.variant IS DISTINCT FROM 'teach'
     OR NOT trip_private.is_trip_member(s.trip_id, auth.uid()) THEN
    RAISE EXCEPTION 'That isn''t a Teach it card in your trip';
  END IF;
  SELECT * INTO t FROM public.trips WHERE id = s.trip_id;
  IF t.room <> 'show_culture' OR t.play_mode NOT IN ('solo', 'crew') THEN
    RAISE EXCEPTION 'Teach it cards are for Show your culture';
  END IF;
  IF now() < s.opens_at THEN RAISE EXCEPTION 'That card hasn''t opened yet'; END IF;
  IF s.closes_at IS NOT NULL AND now() >= s.closes_at THEN RAISE EXCEPTION 'That card has closed for the day'; END IF;
  IF s.content_item_id IS NULL OR s.tailored_text IS NULL THEN RAISE EXCEPTION 'This card isn''t ready yet'; END IF;
  IF char_length(coalesce(v_body, '')) NOT BETWEEN 1 AND 280 THEN RAISE EXCEPTION 'Write 1 to 280 characters'; END IF;
  IF NOT trip_private.content_text_safe(v_body) THEN RAISE EXCEPTION 'Please reword that'; END IF;
  INSERT INTO public.teach_it_entries (trip_id, schedule_id, user_id, day, prompt, body)
  VALUES (s.trip_id, s.id, auth.uid(), s.day, s.tailored_text, v_body)
  ON CONFLICT (schedule_id, user_id) DO UPDATE SET body = excluded.body, updated_at = now()
  RETURNING (xmax = 0) INTO v_new;
  IF v_new THEN
    -- The Learn card's point, Pre-Flight only (Phase 1 rule); the ledger key keeps it to one.
    SELECT phase INTO v_phase FROM trip_private.trip_phase(s.trip_id, now());
    IF s.points IS NOT NULL AND v_phase = 'preflight'
       AND trip_private.award_points(s.trip_id, auth.uid(), 'preflight', 'learn_card', s.id, s.points, 'approved', now(), auth.uid()) IS NOT NULL THEN
      v_points := s.points;
    END IF;
    INSERT INTO public.daily_answers (schedule_id, trip_id, user_id, choice, correct, points)
    VALUES (s.id, s.trip_id, auth.uid(), NULL, NULL, v_points)
    ON CONFLICT (schedule_id, user_id) DO NOTHING;
  END IF;
  RETURN v_points;
END $$;

-- A day's Teach it entries: always your own; in a My crew trip also the crew's, once posted.
CREATE FUNCTION trip_private.teach_it_board(p_trip uuid, p_day date)
RETURNS TABLE(entry_id uuid, author_id uuid, author_name text, prompt text, body text, posted_at timestamptz,
              edited_at timestamptz, mine boolean)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t public.trips;
BEGIN
  IF NOT trip_private.is_trip_member(p_trip, auth.uid()) THEN RAISE EXCEPTION 'Join this trip first'; END IF;
  SELECT * INTO t FROM public.trips WHERE id = p_trip;
  RETURN QUERY
    SELECT e.id, e.user_id, coalesce(pc.game_name, pp.game_name, 'Traveler'), e.prompt, e.body, e.created_at,
           CASE WHEN e.updated_at > e.created_at THEN e.updated_at END, e.user_id = auth.uid()
    FROM public.teach_it_entries e
    LEFT JOIN public.trip_player_cards pc ON pc.trip_id = e.trip_id AND pc.user_id = e.user_id
    LEFT JOIN public.player_profiles pp ON pp.user_id = e.user_id
    WHERE e.trip_id = p_trip AND e.day = p_day
      AND (e.user_id = auth.uid() OR (t.play_mode = 'crew' AND trip_private.is_trip_member(p_trip, e.user_id)))
    ORDER BY e.user_id = auth.uid() DESC, e.created_at;
END $$;

REVOKE ALL ON FUNCTION trip_private.post_teach_it(uuid, text), trip_private.teach_it_board(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION trip_private.post_teach_it(uuid, text), trip_private.teach_it_board(uuid, date) TO authenticated, service_role;
CREATE FUNCTION public.post_teach_it(p_item uuid, p_body text) RETURNS integer
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.post_teach_it(p_item, p_body) $$;
CREATE FUNCTION public.teach_it_board(p_trip uuid, p_day date)
RETURNS TABLE(entry_id uuid, author_id uuid, author_name text, prompt text, body text, posted_at timestamptz,
              edited_at timestamptz, mine boolean)
    LANGUAGE sql STABLE SET search_path TO '' AS $$ SELECT * FROM trip_private.teach_it_board(p_trip, p_day) $$;
REVOKE ALL ON FUNCTION public.post_teach_it(uuid, text), public.teach_it_board(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_teach_it(uuid, text), public.teach_it_board(uuid, date) TO authenticated, service_role;

-- Unchanged except that a "teach it" card is finished by writing the fact, not by a tap.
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
  IF NOT FOUND OR s.kind NOT IN ('daily_discovery', 'daily_card', 'learn_card', 'ws_quick') OR NOT trip_private.is_trip_member(s.trip_id, auth.uid())
     OR (s.user_id IS NOT NULL AND s.user_id <> auth.uid()) THEN
    RAISE EXCEPTION 'That card isn''t in your trip';
  END IF;
  IF s.kind = 'learn_card' AND s.variant = 'teach' THEN RAISE EXCEPTION 'Write your fact to finish this card'; END IF;
  IF now() < s.opens_at THEN RAISE EXCEPTION 'That card hasn''t opened yet'; END IF;
  IF s.closes_at IS NOT NULL AND now() >= s.closes_at THEN RAISE EXCEPTION 'That card has closed for the day'; END IF;
  IF EXISTS (SELECT 1 FROM public.daily_answers WHERE schedule_id = p_item AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You''ve already played this one';
  END IF;
  SELECT * INTO c FROM public.content_items WHERE id = s.content_item_id;
  IF s.kind IN ('learn_card', 'ws_quick') THEN
    v_choice := NULL;
  ELSIF cardinality(c.choices) > 0 AND (p_choice IS NULL OR p_choice < 0 OR p_choice >= cardinality(c.choices)) THEN
    RAISE EXCEPTION 'Pick one of the answers';
  END IF;
  v_correct := CASE WHEN s.kind NOT IN ('learn_card', 'ws_quick') AND c.answer IS NOT NULL THEN v_choice = c.answer END;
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
  RETURN QUERY SELECT v_points, v_correct, CASE WHEN s.kind IN ('learn_card', 'ws_quick') THEN NULL::int ELSE c.answer END;
END
$$;


-- Unchanged except that a deleted player's Teach it entries go too.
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
  -- Window Seat day ratings (Dec 2026, Phase 3).
  DELETE FROM public.ws_day_ratings WHERE user_id = v_user;
  -- Show your culture Teach it entries (Dec 2026, Phase 3).
  DELETE FROM public.teach_it_entries WHERE user_id = v_user;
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


-- ---------------------------------------------------------------- prompts
-- Starter Teach it prompts (also in supabase/seed/content_starter.csv).
INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title,
                                  body, insight, choices, answer, items, source, source_ref, reviewed, review_note) VALUES
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'A family saying', 'Share a saying your family uses and what it means.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-01', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Insider word', 'Teach us a word only people from {culture} would know.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-02', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Hello, our way', 'Teach us how your family says hello, and when you use it.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-03', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Table manners', 'Explain one table manner from {culture} and why it matters.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-04', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Holiday in a line', 'Teach us one holiday {culture} celebrates and how your family marks it.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-05', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Kitchen secret', 'Share one cooking tip your family swears by.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-06', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Lucky or not', 'Teach us something people from {culture} think brings luck, and why.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-07', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Name story', 'Explain a name, nickname or title used in your family and what it means.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-08', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Showing respect', 'Teach us one way people in {culture} show respect to elders.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-09', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Song line', 'Share a line from a song your family sings and what it''s about.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-10', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'What''s really true', 'Share one thing outsiders get wrong about {culture} and what''s really true.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-11', true, NULL),
  ('teach_prompt', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Phrase for today', 'Teach us a phrase you''d use with family today and how to say it.', 'One or two sentences is plenty.', '{}'::text[], NULL, '{}'::text[], 'starter', 'teach-12', true, NULL)
ON CONFLICT (source, source_ref) DO NOTHING;

-- Show your culture trips whose Pre-Flight hasn't ended flip their unopened Learn cards now.
SELECT trip_private.plan_trip(t.id)
FROM public.trips t
WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL AND t.room = 'show_culture'
  AND t.end_date >= current_date;
