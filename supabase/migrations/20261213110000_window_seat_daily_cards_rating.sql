-- Founder Flow Add-on, Dec 2026 (Phase 3, C2): Window Seat trip days, 1 main card + 2 quick cards
-- and a 1–5 rating.
--   PDF (Window Seat): "Trip days: 1 main card + 2 quick ones each morning. Photo + short note + 1-5
--   rating. Like Polarsteps: each day becomes a journal stop." Examples: Main "Try a dish locals eat
--   for breakfast"; Quick "Learn one local slang word", "Spot something you've never seen before".
--   Setup: "pick up to 2 traveler types so cards fit you".
--
-- - The main card is the existing ws_quest (photo and/or a short note as its proof, 5 points, Crew
--   Check in a crew, self-honoured solo). The PDF doesn't say where the rating goes, so it sits on the
--   main card (provisional, Q36): ws_day_ratings, one 1–5 rating per player per day, set or changed
--   through rate_ws_day until noon the next day (like the journal). Ratings earn no points.
-- - Two quick cards (schedule kind ws_quick, slots '<day>#1' and '<day>#2') per player per day, in
--   solo and crew alike, opening with the main card. A quick card is a tap ("Done") through
--   answer_daily, kept in daily_answers like the Learn card; no points (provisional, Q36).
-- - Content: pick_content already puts the trip's traveler types first; this adds starter main and
--   quick cards for each traveler type plus generic quick cards, so every trip has a fit and a
--   fallback. No cooking or supplies (travel rooms).
-- - The trip guide shows each day's ratings (kind 'rating') next to the journal and photos, with the
--   same privacy as journal entries: names only for players who opted in on the public page.
-- - Existing quests, proofs, journal entries and points are untouched; days rated before this have no
--   rating and render as before. scrub_deleted_account removes a deleted player's ratings; the table
--   has the archive guard.
--
-- Rollback: re-run desired_schedule_core and scrub_deleted_account from
-- 20261213100000_trip_season_bingo_hunt_all_rooms.sql and 20261212100000_preflight_answer_card.sql,
-- answer_daily from 20261211110000_preflight_learn_card.sql and guide_items from the
-- files before; DROP the rating functions and ws_day_ratings; DELETE FROM trip_schedule WHERE kind =
-- 'ws_quick'; restore both kind checks; DELETE FROM content_items WHERE source = 'starter' AND
-- source_ref LIKE 'ws-%'.

ALTER TABLE public.content_items DROP CONSTRAINT content_items_kind_check;
ALTER TABLE public.content_items ADD CONSTRAINT content_items_kind_check CHECK (kind = ANY (ARRAY[
  'daily_discovery', 'daily_card', 'sealed_quest', 'showcase', 'airport_mission', 'home_mission', 'drop_bingo',
  'drop_scavenger', 'drop_speed', 'drop_photo', 'trip_quest', 'ws_quest', 'journal_prompt', 'wrapup_question',
  'flight_game', 'answer_card', 'ws_quick']));
ALTER TABLE public.trip_schedule DROP CONSTRAINT trip_schedule_kind_check;
ALTER TABLE public.trip_schedule ADD CONSTRAINT trip_schedule_kind_check CHECK (kind = ANY (ARRAY[
  'phase', 'call_night', 'crowning', 'daily_discovery', 'daily_card', 'sealed_quest', 'showcase',
  'airport_mission', 'home_mission', 'surprise_drop', 'trip_quest', 'ws_quest', 'journal_prompt',
  'learn_card', 'answer_card', 'ws_quick']));

-- Unchanged except for the two Window Seat quick cards a day.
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


-- ---------------------------------------------------------------- the day's rating
CREATE TABLE public.ws_day_ratings (
  schedule_id uuid PRIMARY KEY REFERENCES public.trip_schedule(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  day date NOT NULL,
  rating smallint NOT NULL CHECK (rating BETWEEN 1 AND 5),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ws_day_ratings_trip ON public.ws_day_ratings (trip_id, user_id);
ALTER TABLE public.ws_day_ratings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ws_day_ratings FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.ws_day_ratings TO service_role;
CREATE TRIGGER ws_day_ratings_archive_guard BEFORE INSERT OR UPDATE ON public.ws_day_ratings
  FOR EACH ROW EXECUTE FUNCTION trip_private.guard_archived_trip();

-- Rate your own Window Seat day 1–5 (set or change it) from when its main card opens until noon the
-- next day. Repeats are safe. Returns the rating.
CREATE FUNCTION trip_private.rate_ws_day(p_item uuid, p_rating integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE s public.trip_schedule;
BEGIN
  SELECT * INTO s FROM public.trip_schedule WHERE id = p_item;
  IF NOT FOUND OR s.kind <> 'ws_quest' OR s.user_id IS DISTINCT FROM auth.uid()
     OR NOT trip_private.is_trip_member(s.trip_id, auth.uid()) THEN
    RAISE EXCEPTION 'That isn''t one of your Window Seat days';
  END IF;
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Rate the day from 1 to 5'; END IF;
  IF now() < s.opens_at THEN RAISE EXCEPTION 'That day hasn''t started yet'; END IF;
  IF s.closes_at IS NOT NULL AND now() >= s.closes_at + interval '12 hours' THEN RAISE EXCEPTION 'That day has closed'; END IF;
  INSERT INTO public.ws_day_ratings (schedule_id, trip_id, user_id, day, rating)
  VALUES (s.id, s.trip_id, auth.uid(), s.day, p_rating)
  ON CONFLICT (schedule_id) DO UPDATE SET rating = excluded.rating, updated_at = now()
    WHERE public.ws_day_ratings.rating IS DISTINCT FROM excluded.rating;
  RETURN p_rating;
END $$;

-- My own ratings in a trip.
CREATE FUNCTION trip_private.my_ws_ratings(p_trip uuid) RETURNS TABLE(schedule_id uuid, day date, rating integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN
  IF NOT trip_private.is_trip_member(p_trip, auth.uid()) THEN RAISE EXCEPTION 'Join this trip first'; END IF;
  RETURN QUERY SELECT r.schedule_id, r.day, r.rating::int FROM public.ws_day_ratings r
    WHERE r.trip_id = p_trip AND r.user_id = auth.uid() ORDER BY r.day;
END $$;

REVOKE ALL ON FUNCTION trip_private.rate_ws_day(uuid, integer), trip_private.my_ws_ratings(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION trip_private.rate_ws_day(uuid, integer), trip_private.my_ws_ratings(uuid) TO authenticated, service_role;
CREATE FUNCTION public.rate_ws_day(p_item uuid, p_rating integer) RETURNS integer
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.rate_ws_day(p_item, p_rating) $$;
CREATE FUNCTION public.my_ws_ratings(p_trip uuid) RETURNS TABLE(schedule_id uuid, day date, rating integer)
    LANGUAGE sql STABLE SET search_path TO '' AS $$ SELECT * FROM trip_private.my_ws_ratings(p_trip) $$;
REVOKE ALL ON FUNCTION public.rate_ws_day(uuid, integer), public.my_ws_ratings(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rate_ws_day(uuid, integer), public.my_ws_ratings(uuid) TO authenticated, service_role;

-- ---------------------------------------------------------------- quick cards: a tap
-- Unchanged except that a Window Seat quick card is tapped done here too (your own card, no points).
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

-- ---------------------------------------------------------------- the guide shows the ratings
-- Unchanged except for the day's ratings (kind 'rating', body = 1–5), named like journal entries.
CREATE OR REPLACE FUNCTION trip_private.guide_items(p_trip uuid, p_public boolean) RETURNS TABLE(day date, kind text, user_id uuid, author text, prompt text, body text, photo_path text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  WITH t AS (SELECT * FROM public.trips WHERE id = p_trip),
  names AS (
    SELECT m.user_id, coalesce(c.game_name, pp.game_name, 'Traveler') AS name,
           coalesce(g.show_name, false) AS show_name, coalesce(g.share_photos, false) AS share_photos
    FROM public.trip_members m
    LEFT JOIN public.trip_player_cards c ON c.trip_id = m.trip_id AND c.user_id = m.user_id
    LEFT JOIN public.player_profiles pp ON pp.user_id = m.user_id
    LEFT JOIN public.guide_prefs g ON g.trip_id = m.trip_id AND g.user_id = m.user_id
    WHERE m.trip_id = p_trip AND m.status = 'approved'
  )
  SELECT j.day, 'journal', CASE WHEN p_public THEN NULL ELSE j.user_id END,
         CASE WHEN NOT p_public OR n.show_name THEN n.name END, j.prompt, j.body, NULL::text
  FROM public.journal_entries j JOIN names n ON n.user_id = j.user_id
  WHERE j.trip_id = p_trip
  UNION ALL
  SELECT r.day, 'rating', CASE WHEN p_public THEN NULL ELSE r.user_id END,
         CASE WHEN NOT p_public OR n.show_name THEN n.name END, NULL, r.rating::text, NULL::text
  FROM public.ws_day_ratings r JOIN names n ON n.user_id = r.user_id
  WHERE r.trip_id = p_trip
  UNION ALL
  SELECT s.day, 'photo', CASE WHEN p_public THEN NULL ELSE p.user_id END,
         CASE WHEN NOT p_public OR n.show_name THEN n.name END, NULL, p.body, p.photo_path
  FROM public.proofs p
  JOIN public.trip_schedule s ON s.id = p.schedule_id
  JOIN names n ON n.user_id = p.user_id
  CROSS JOIN t
  WHERE p.trip_id = p_trip AND p.photo_path IS NOT NULL AND p.photo_removed_at IS NULL AND NOT trip_private.photo_hidden(p.id)
    AND p.crew_status IN ('approved', 'not_needed')
    AND s.kind IN ('ws_quest', 'home_mission', 'airport_mission', 'surprise_drop', 'trip_quest')
    AND (NOT p_public OR (n.share_photos AND NOT t.has_minors))
  ORDER BY 1, 2 DESC
$$;

-- Unchanged except that a deleted player's Window Seat ratings go too.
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


-- ---------------------------------------------------------------- content
-- Starter main cards per traveler type and quick cards (also in supabase/seed/content_starter.csv).
INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title,
                                  body, insight, choices, answer, items, source, source_ref, reviewed, review_note) VALUES
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'foodie', NULL, 13, false, 'Breakfast like a local', 'Try a dish locals eat for breakfast in {destination}. Photo it and say what''s in it.', 'Breakfast says a lot about how a place starts its day.', '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-foodie-01', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'foodie', NULL, 13, false, 'Market tasting', 'Find a food market in {destination} and try one thing you''ve never tasted. Photo it and rate the bite.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-foodie-02', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'explorer', NULL, 13, false, 'Hidden corner', 'Find a spot in {destination} most tourists walk past. Photo it and say how you found it.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-explorer-01', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'explorer', NULL, 13, false, 'Off the plan', 'Take a street you didn''t plan to and follow it for 15 minutes. Photo the best thing you found.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-explorer-02', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'culture', NULL, 13, false, 'Story of a place', 'Find the story behind a building, statue or street name in {destination}. Photo it and tell the story in two lines.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-culture-01', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'culture', NULL, 13, false, 'A tradition still kept', 'Find a tradition people in {destination} still keep. Photo a sign of it and explain it.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-culture-02', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'chill', NULL, 13, false, 'Slow hour', 'Find a calm spot in {destination}, stay an hour and photo the view.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-chill-01', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'chill', NULL, 13, false, 'Park life', 'Spend time in a park or garden locals love. Photo your favourite corner.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-chill-02', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'photographer', NULL, 13, false, 'Golden hour', 'Catch golden hour in {destination}. Photo the light on something ordinary.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-photographer-01', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'photographer', NULL, 13, false, 'Frame within a frame', 'Shoot {destination} through a doorway, window or arch.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-photographer-02', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'night_owl', NULL, 18, false, 'After dark', 'Explore a lively, safe area of {destination} after sunset. Photo the lights.', 'Stay where it''s busy and well lit.', '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-night_owl-01', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'night_owl', NULL, 18, false, 'City lights', 'Find a view of {destination} lit up at night and photo it.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-night_owl-02', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'shopper', NULL, 13, false, 'Made here', 'Find something made by hand in {destination}. Photo it (buying is optional).', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-shopper-01', true, NULL),
  ('ws_quest', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'shopper', NULL, 13, false, 'How prices work', 'Visit a market in {destination} and find out how prices work there. Photo a stall you liked.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-main-shopper-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Local slang', 'Learn one local slang word.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Never seen before', 'Spot something you''ve never seen before.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Say thank you', 'Say thank you in the local language to someone today.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-03', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Unwritten rule', 'Notice one rule locals follow without thinking.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-04', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Colour of the day', 'Pick the colour you saw most today.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-05', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Languages around you', 'Count how many languages you hear today.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-06', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Ask a local', 'Ask someone for their favourite free thing to do here.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-07', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, NULL, NULL, 13, false, 'Three words', 'Sum up today in three words.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-08', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'foodie', NULL, 13, false, 'Best bite', 'Name today''s best bite.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-foodie-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'foodie', NULL, 13, false, 'New fruit', 'Try a fruit or a juice you can''t find at home.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-foodie-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'explorer', NULL, 13, false, 'Another way back', 'Take a different way back than you came.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-explorer-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'explorer', NULL, 13, false, 'Up high', 'Find the highest point you can reach today.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-explorer-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'culture', NULL, 13, false, 'Read the plaque', 'Read one plaque or sign about the past.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-culture-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'culture', NULL, 13, false, 'One custom', 'Learn one local custom and try it.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-culture-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'chill', NULL, 13, false, 'Five quiet minutes', 'Sit for five minutes and just watch the street.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-chill-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'chill', NULL, 13, false, 'Bench with a view', 'Find a bench with a view.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-chill-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'photographer', NULL, 13, false, 'Low angle', 'Take one photo from very low down.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-photographer-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'photographer', NULL, 13, false, 'Only here', 'Photo something you could only see here.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-photographer-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'night_owl', NULL, 18, false, 'Lights on', 'Spot the first street lights come on.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-night_owl-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'night_owl', NULL, 18, false, 'Night sounds', 'Notice one sound you only hear here at night.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-night_owl-02', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'shopper', NULL, 13, false, 'Price check', 'Find a price that surprises you.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-shopper-01', true, NULL),
  ('ws_quick', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'shopper', NULL, 13, false, 'Best shop sign', 'Spot the shop sign you like best.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'ws-quick-shopper-02', true, NULL)
ON CONFLICT (source, source_ref) DO NOTHING;

-- Window Seat trips that haven't ended get their quick cards now (nothing already opened changes).
SELECT trip_private.plan_trip(t.id)
FROM public.trips t
WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL AND t.end_date >= current_date AND t.room = 'window_seat';
