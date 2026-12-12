-- Founder Flow Add-on, Dec 2026 (Phase 2, B2): Quest 1 without a call night, Quest 2 for at-home crews.
--   PDF: "Call night: needs at least 2 Pre-Flight days ... With 1 day there's no call, and Quest 1 is
--   presented at the finale." Content guide: Explore a Culture "Quest 2 (finale): Bigger, presented
--   at the game night. Can cook, make or perform"; Show your culture "Quest 2 / Showcase: presented at
--   the game night"; trip rooms: "No cooking or supplies".
--
-- - Quest 1 for the finale: a trip with a Pre-Flight (not skipped) and no call night in it gets one
--   sealed quest per player (slot 'finale'), opening with Pre-Flight and closing after the crowning /
--   finale night. Solo players (Window Seat solo included) finish it with a proof (self-honored, as
--   before). Trips with a call night keep the call-night Quest 1 unchanged. Skip: none (provisional).
--   Adding a call night later replaces a finale Quest 1 that hasn't opened; one already open stays.
-- - Presenting: the crowning night's first 👍 now counts both Quest 2 and the finale Quest 1, as two
--   separate quests (each its own proof). Quest 1 points are Pre-Flight points: once the Early Bird
--   crown is decided they are no longer added (live or by proof), so a decided crown never changes;
--   the night's "showed up and presented" 20 still counts in Trip Season (provisional).
-- - Quest 2 for at-home crews: Explore a Culture and Show your culture crews get a Trip Season quest
--   per player (10 points), presented at the finale like a trip's. 9 starter at-home quests (cook,
--   dance, craft, game, family story); pick_content prefers Quest 2 content for Quest 2. They are
--   tagged at_home only, so trip rooms never get cooking quests. Window Seat and solo culture rooms
--   are unchanged.
--
-- Rollback: re-run desired_schedule_core, pick_content, live_present and submit_proof from the files
-- before this one; DELETE FROM trip_schedule WHERE (kind = 'sealed_quest' AND slot = 'finale') OR
-- (kind = 'trip_quest' AND trip_id IN (SELECT id FROM trips WHERE room IN ('explore_culture',
-- 'show_culture'))); DELETE FROM content_items WHERE source = 'starter' AND source_ref LIKE 'quest2-%'.

-- Unchanged except for the finale Quest 1 and the at-home Quest 2.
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

  -- At-home crews (Explore a Culture, Show your culture) also get Quest 2 for the finale night
  -- (Dec 2026 add-on, Phase 2): it can be cooked, made or performed at home.
  IF v_home AND t.play_mode = 'crew' AND t.room IN ('explore_culture', 'show_culture') THEN
    RETURN QUERY SELECT 'trip_quest'::text, ''::text, p.uid, v_days[1], ssn.starts_at,
      greatest(coalesce(t.crowning_at + interval '4 hours', ssn.ends_at), ssn.ends_at), NULL::uuid, NULL::text, 10
      FROM unnest(v_players) p(uid);
  END IF;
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

-- Unchanged except that Quest 2 prefers Quest 2 content.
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
  -- Quest 2 prefers real Quest 2 content (the at-home cook / make / perform ones) over the other
  -- quest kinds it may fall back to (Dec 2026 add-on).
  ORDER BY (p_kind = 'trip_quest' AND c.kind = 'trip_quest') DESC,
           -- Answer cards: a prompt not yet dealt that day first, so a crew gets different ones (variant = day).
           (SELECT count(*) FROM public.trip_schedule s WHERE p_kind = 'answer_card' AND s.trip_id = p_trip AND s.kind = 'answer_card'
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

-- Unchanged except that the finale night also counts the finale Quest 1, and Quest 1 points stop
-- once Early Bird is decided.
CREATE OR REPLACE FUNCTION trip_private.live_present(p_session uuid, p_presenter uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE l public.live_sessions; s public.trip_schedule; v_first boolean; d record;
BEGIN
  SELECT * INTO l FROM public.live_sessions WHERE id = p_session FOR UPDATE;
  IF NOT FOUND OR NOT trip_private.is_trip_member(l.trip_id, auth.uid()) THEN RAISE EXCEPTION 'Join this trip first'; END IF;
  IF l.status <> 'open' THEN RAISE EXCEPTION 'This Game Night has closed'; END IF;
  IF p_presenter = auth.uid() THEN RAISE EXCEPTION 'You can''t tap your own avatar'; END IF;
  IF NOT trip_private.is_trip_member(l.trip_id, p_presenter) THEN RAISE EXCEPTION 'They aren''t in this trip'; END IF;
  v_first := NOT EXISTS (SELECT 1 FROM public.live_presents WHERE session_id = p_session AND presenter_id = p_presenter);
  INSERT INTO public.live_presents (session_id, presenter_id, voter_id) VALUES (p_session, p_presenter, auth.uid())
  ON CONFLICT DO NOTHING;

  FOR d IN UPDATE public.proofs SET crew_status = 'approved', approved_by = auth.uid(), approved_at = now()
           WHERE trip_id = l.trip_id AND user_id = p_presenter AND live AND crew_status = 'waiting'
           RETURNING schedule_id LOOP
    PERFORM trip_private.award_points(l.trip_id, p_presenter, 'trip_season', 'surprise_drop', d.schedule_id, 10,
                                      'approved', now(), auth.uid());
  END LOOP;
  IF NOT v_first THEN RETURN false; END IF;

  PERFORM trip_private.award_points(l.trip_id, p_presenter, l.season, 'game_night_present', l.id, 20, 'approved', now(), auth.uid());
  -- A call night counts that night's Quest 1. The crowning / finale night counts Quest 2 and, when
  -- there was no call night, the Quest 1 kept for the finale (Dec 2026 add-on): two separate quests.
  FOR s IN SELECT * FROM public.trip_schedule
    WHERE trip_id = l.trip_id AND user_id = p_presenter AND opens_at <= now()
      AND ((NOT l.is_crowning AND kind = 'sealed_quest' AND ref_id = l.call_night_id)
           OR (l.is_crowning AND (kind = 'trip_quest' OR (kind = 'sealed_quest' AND slot = 'finale'))))
  LOOP
    INSERT INTO public.proofs (trip_id, user_id, schedule_id, source, body, crew_status, approved_by, approved_at, expires_at)
    VALUES (l.trip_id, p_presenter, s.id, CASE s.kind WHEN 'trip_quest' THEN 'trip_quest' ELSE 'sealed_quest' END,
            'Presented live', 'approved', auth.uid(), now(), now())
    ON CONFLICT (schedule_id, user_id, part) DO UPDATE
      SET crew_status = 'approved', approved_by = excluded.approved_by, approved_at = now()
      WHERE public.proofs.crew_status = 'waiting';
    -- Quest 1 points belong to Pre-Flight: none once the Early Bird crown is decided (the finale
    -- presentation still earns the night's "showed up and presented" points above).
    IF s.points IS NOT NULL AND NOT (s.kind = 'sealed_quest' AND EXISTS (
         SELECT 1 FROM public.trip_crownings c WHERE c.trip_id = l.trip_id AND c.season = 'preflight')) THEN
      IF trip_private.award_points(l.trip_id, p_presenter, CASE s.kind WHEN 'trip_quest' THEN 'trip_season' ELSE 'preflight' END,
                                   CASE s.kind WHEN 'trip_quest' THEN 'trip_quest' ELSE 'sealed_quest' END, s.id, s.points,
                                   'approved', now(), auth.uid()) IS NOT NULL THEN
        PERFORM trip_private.set_points_status(l.trip_id, p_presenter, CASE s.kind WHEN 'trip_quest' THEN 'trip_quest' ELSE 'sealed_quest' END,
                                               s.id, 'approved');
      END IF;
    END IF;
  END LOOP;
  RETURN true;
END
$$;

-- Unchanged except that Pre-Flight points stop once Early Bird is decided.
CREATE OR REPLACE FUNCTION trip_private.submit_proof(p_item uuid, p_photo_path text, p_body text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  s public.trip_schedule;
  t public.trips;
  k record;
  v_season text;
  v_solo boolean;
  v_id uuid;
  v_status text;
BEGIN
  SELECT * INTO s FROM public.trip_schedule WHERE id = p_item;
  IF NOT FOUND OR NOT trip_private.is_trip_member(s.trip_id, auth.uid()) OR (s.user_id IS NOT NULL AND s.user_id <> auth.uid()) THEN
    RAISE EXCEPTION 'That isn''t one of your quests';
  END IF;
  SELECT * INTO k FROM trip_private.proof_kind(s.kind);
  IF NOT FOUND THEN RAISE EXCEPTION 'That card doesn''t take a proof'; END IF;
  IF now() < s.opens_at THEN RAISE EXCEPTION 'That quest hasn''t opened yet'; END IF;
  IF s.kind IN ('sealed_quest', 'airport_mission', 'home_mission', 'trip_quest') AND s.revealed_at IS NULL THEN
    RAISE EXCEPTION 'Open it first';
  END IF;
  IF s.closes_at IS NOT NULL AND now() >= s.closes_at THEN RAISE EXCEPTION 'The time for this one has run out'; END IF;
  p_body := nullif(btrim(p_body), '');
  IF p_photo_path IS NULL AND p_body IS NULL THEN RAISE EXCEPTION 'Add a photo or a few words'; END IF;
  IF p_body IS NOT NULL AND NOT trip_private.content_text_safe(p_body) THEN RAISE EXCEPTION 'Please reword that'; END IF;
  IF p_photo_path IS NOT NULL AND (split_part(p_photo_path, '/', 1) <> s.trip_id::text OR split_part(p_photo_path, '/', 2) <> auth.uid()::text
     OR split_part(p_photo_path, '/', 3) <> s.id::text
     OR NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'quest-proofs' AND o.name = p_photo_path)) THEN
    RAISE EXCEPTION 'Upload your photo first';
  END IF;

  SELECT * INTO t FROM public.trips WHERE id = s.trip_id;
  v_season := k.season;
  IF v_season = 'phase' THEN
    SELECT CASE phase WHEN 'preflight' THEN 'preflight' ELSE 'trip_season' END INTO v_season
    FROM trip_private.trip_phase(s.trip_id, now());
  END IF;
  v_solo := t.play_mode = 'solo'
    OR (SELECT count(*) FROM public.trip_members m WHERE m.trip_id = s.trip_id AND m.status = 'approved') < 2;

  SELECT id, crew_status INTO v_id, v_status FROM public.proofs WHERE schedule_id = p_item AND user_id = auth.uid() AND part = 0;
  IF v_status IN ('approved', 'not_needed') THEN RETURN v_id; END IF;
  IF v_status = 'expired' THEN RAISE EXCEPTION 'The crew didn''t check this one in time'; END IF;
  INSERT INTO public.proofs (trip_id, user_id, schedule_id, source, photo_path, body, crew_status, approved_at, expires_at)
  VALUES (s.trip_id, auth.uid(), p_item, k.source, p_photo_path, p_body,
          CASE WHEN v_solo THEN 'not_needed' ELSE 'waiting' END, CASE WHEN v_solo THEN now() END, now() + interval '24 hours')
  ON CONFLICT (schedule_id, user_id, part) DO UPDATE
    SET photo_path = excluded.photo_path, body = excluded.body, ai_status = 'not_needed', ai_reason = NULL, ai_flags = NULL
  RETURNING id INTO v_id;

  -- Pre-Flight points only while the Early Bird crown is open: a Quest 1 kept for the finale and
  -- finished later still counts as done, without changing a decided crown (Dec 2026 add-on).
  IF s.points IS NOT NULL AND NOT (v_season = 'preflight' AND EXISTS (
       SELECT 1 FROM public.trip_crownings c WHERE c.trip_id = s.trip_id AND c.season = 'preflight')) THEN
    PERFORM trip_private.award_points(s.trip_id, auth.uid(), v_season, k.source, s.id, s.points,
                                      CASE WHEN v_solo THEN 'approved' ELSE 'pending' END, now(), auth.uid());
  END IF;
  RETURN v_id;
END
$$;

-- Starter at-home Quest 2 (also in supabase/seed/content_starter.csv).
INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title,
                                  body, insight, choices, answer, items, source, source_ref, reviewed, review_note) VALUES
  ('trip_quest', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Cook for the crew', 'Cook a {culture} dish and show the crew what you made at the finale.', 'Tell us one thing that surprised you while cooking.', '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-e-01', true, NULL),
  ('trip_quest', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Learn a dance', 'Learn a short dance from {culture} and perform a bit of it at the finale.', 'A few steps are enough; have fun with it.', '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-e-02', true, NULL),
  ('trip_quest', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Make it', 'Make a small craft inspired by {culture} and show it at the finale.', 'Paper, fabric or whatever you have at home works.', '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-e-03', true, NULL),
  ('trip_quest', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Teach a game', 'Teach the crew a game from {culture} at the finale.', 'Keep the rules short enough to play on the call.', '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-e-04', true, NULL),
  ('trip_quest', ARRAY['explore_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Sing it', 'Learn a song from {culture} and sing or play a bit of it at the finale.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-e-05', true, NULL),
  ('trip_quest', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Family dish', 'Cook your family''s version of a dish and tell its story at the finale.', 'Who taught you to make it?', '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-s-01', true, NULL),
  ('trip_quest', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Teach a tradition', 'Teach the crew a tradition from {culture} at the finale.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-s-02', true, NULL),
  ('trip_quest', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Elders'' story', 'Tell a story you heard from your elders at the finale.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-s-03', true, NULL),
  ('trip_quest', ARRAY['show_culture']::text[], ARRAY['at_home']::text[], NULL, NULL, NULL, NULL, 13, false, 'Recipe to share', 'Make a family recipe and show the crew how it turned out at the finale.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-s-04', true, NULL)
ON CONFLICT (source, source_ref) DO NOTHING;

-- Trips that haven't ended get the new quests now (nothing already opened changes).
SELECT trip_private.plan_trip(t.id)
FROM public.trips t
WHERE t.rules_version = 2 AND t.setup_completed_at IS NOT NULL AND t.end_date >= current_date;
