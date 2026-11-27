-- Founder review (slide 12): solo setup never asked "What kind of traveler are you?". On a solo trip
-- the player's own style picks their daily quest and journal prompt (R-351, R-352), but new trips only
-- stored the trip vibe (family / chill / party), which is a content setting (party and drink cards,
-- 21+), not a traveler type. Solo trips now store up to 2 traveler types, the same list the older
-- culture hub asks (foodie, explorer, culture buff, chill, photographer, night owl, shopper). Night
-- owl needs no extra age check: every Captain is 21+. pick_content prefers content tagged with one of
-- them, ahead of the trip vibe; crews and older trips have none, so nothing changes for them.
--
-- Rollback: re-run create_trip_v2 and pick_content from the baseline;
-- DROP FUNCTION trip_private.traveler_types(); ALTER TABLE public.trips DROP COLUMN traveler_types.

CREATE FUNCTION trip_private.traveler_types() RETURNS text[]
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$ SELECT ARRAY['foodie', 'explorer', 'culture', 'chill', 'photographer', 'night_owl', 'shopper'] $$;
REVOKE ALL ON FUNCTION trip_private.traveler_types() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION trip_private.traveler_types() TO authenticated, service_role;

ALTER TABLE public.trips ADD COLUMN traveler_types text[] DEFAULT '{}'::text[] NOT NULL;
ALTER TABLE public.trips ADD CONSTRAINT trips_traveler_types_check
  CHECK (cardinality(traveler_types) <= 2 AND traveler_types <@ trip_private.traveler_types());
COMMENT ON COLUMN public.trips.traveler_types IS 'Solo trips: the player''s traveler types (R-351), up to 2. Empty for crews.';

CREATE OR REPLACE FUNCTION trip_private.create_trip_v2(p_setup jsonb) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  s jsonb := coalesce(p_setup, '{}');
  v_room text := s->>'room';
  r jsonb := trip_private.room_rules(s->>'room');
  v_mode text := coalesce(s->>'playMode', 'crew');
  v_home text := btrim(coalesce(s->>'homeTz', ''));
  v_trip_tz text;
  v_start date;
  v_end date;
  v_today date;
  v_crowning timestamptz;
  v_vibe text := coalesce(s->>'vibe', 'chill');
  v_minors boolean := coalesce((s->>'hasMinors')::boolean, false);
  -- Solo: "What kind of traveler are you?" (R-351); up to 2, crews don't have one.
  v_types text[] := CASE WHEN coalesce(s->>'playMode', 'crew') = 'solo'
                         THEN coalesce(ARRAY(SELECT DISTINCT jsonb_array_elements_text(
                                CASE WHEN jsonb_typeof(s->'travelerTypes') = 'array' THEN s->'travelerTypes' ELSE '[]' END)), '{}')
                         ELSE '{}' END;
  v_id uuid;
  v_season record;
  v_zone text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  IF coalesce(trip_private.age_of(auth.uid()), 0) < 21 THEN RAISE EXCEPTION 'Captains are 21+. Ask your crew''s Captain to invite you.'; END IF;
  IF NOT trip_private.has_beta_access() THEN RAISE EXCEPTION 'TripJunkies is invite-only during the private beta'; END IF;
  IF r IS NULL THEN RAISE EXCEPTION 'Choose a room'; END IF;
  IF NOT (r->'modes') ? v_mode THEN RAISE EXCEPTION 'Choose who''s playing'; END IF;
  IF length(btrim(coalesce(s->>'name', ''))) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Give your trip a name'; END IF;
  IF length(btrim(coalesce(s->>'destination', ''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Choose where you''re going'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_home) THEN RAISE EXCEPTION 'Check your home time zone'; END IF;
  v_trip_tz := CASE WHEN (r->>'atHome')::boolean THEN v_home ELSE coalesce(nullif(btrim(s->>'tripTz'), ''), v_home) END;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_trip_tz) THEN RAISE EXCEPTION 'Check the trip time zone'; END IF;
  BEGIN
    v_start := (s->>'startDate')::date;
    v_end := (s->>'endDate')::date;
    v_crowning := (s->>'crowningAt')::timestamptz;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Check your dates';
  END;
  IF v_start IS NULL OR v_end IS NULL OR v_end < v_start THEN RAISE EXCEPTION 'Tap your first and last day'; END IF;
  v_today := (now() AT TIME ZONE v_home)::date;
  IF v_end < v_today OR v_start > v_today + 365 THEN RAISE EXCEPTION 'Choose dates that are still ahead of you (within a year)'; END IF;
  -- At home, Home Missions are the day before, so the room is made at least a day ahead; same-day
  -- plans use the one-night Game Night (R-110).
  IF (r->>'takeoff') = 'home_missions' AND v_start <= v_today THEN
    RAISE EXCEPTION 'At-home experiences start tomorrow at the earliest. For tonight, start a Game Night.';
  END IF;
  IF v_vibe NOT IN ('family', 'chill', 'party') THEN RAISE EXCEPTION 'Choose a vibe'; END IF;
  IF v_minors AND v_vibe = 'party' THEN RAISE EXCEPTION 'Trips with players under 18 can''t use the party vibe'; END IF;
  IF cardinality(v_types) > 2 OR NOT v_types <@ trip_private.traveler_types() THEN
    RAISE EXCEPTION 'Pick up to 2 traveler types';
  END IF;
  IF (r->>'pointsEnabled')::boolean AND v_crowning IS NULL THEN
    RAISE EXCEPTION 'Pick the % (date and time)', lower(r->>'crowningLabel');
  END IF;

  INSERT INTO public.trips (
    name, destination, start_date, end_date, home_timezone, trip_timezone, join_code,
    room, play_mode, preflight_days, preflight_skipped, cultures, focuses,
    passport_country, passport_state, passport_city, dest_lat, dest_lng, dest_place_id,
    vibe, traveler_types, has_minors, crowning_at, crowning_place, crowning_call_link, max_squad,
    join_code_enabled, setup_completed_at,
    -- read by the screens that predate the engine (replaced in M2-09 / M3)
    kind, play_arrangement, season_rule)
  VALUES (
    btrim(s->>'name'), btrim(s->>'destination'), v_start, v_end, v_home, v_trip_tz, public.new_trip_code(),
    v_room, v_mode, coalesce((s->>'preflightDays')::int, 0), coalesce((s->>'preflightSkipped')::boolean, false),
    coalesce(ARRAY(SELECT jsonb_array_elements_text(s->'cultures')), '{}'),
    coalesce(ARRAY(SELECT jsonb_array_elements_text(s->'focuses')), '{}'),
    nullif(upper(btrim(s->>'country')), ''), nullif(btrim(s->>'state'), ''), nullif(btrim(s->>'city'), ''),
    (s->>'lat')::double precision, (s->>'lng')::double precision, nullif(btrim(s->>'placeId'), ''),
    v_vibe, v_types, v_minors, v_crowning, nullif(btrim(s->>'crowningPlace'), ''), nullif(btrim(s->>'crowningCallLink'), ''),
    greatest(2, (r->>'maxCrew')::int), v_mode = 'crew', NULL,
    CASE WHEN (r->>'atHome')::boolean THEN 'at_home' ELSE 'trip' END,
    CASE v_mode WHEN 'crew' THEN 'online' ELSE v_mode END, 'a2c')
  RETURNING id INTO v_id;
  INSERT INTO public.trip_members (trip_id, user_id, role, status, approved_at)
  VALUES (v_id, auth.uid(), 'captain', 'approved', now());

  -- The crowning / finale night falls inside Trip Season's days (R-205).
  IF v_crowning IS NOT NULL THEN
    SELECT * INTO v_season FROM trip_private.trip_phase_windows(v_id) x WHERE x.phase = 'trip_season';
    v_zone := v_season.tz;
    IF (v_crowning AT TIME ZONE v_zone)::date NOT BETWEEN v_start AND v_end THEN
      RAISE EXCEPTION 'The % has to be on one of the trip days', lower(r->>'crowningLabel');
    END IF;
  END IF;

  IF jsonb_array_length(coalesce(s->'callNights', '[]')) > 0 THEN
    PERFORM trip_private.set_call_nights(v_id, s->'callNights');
  END IF;
  UPDATE public.trips SET setup_completed_at = now() WHERE id = v_id;  -- plans the schedule
  DELETE FROM public.trip_drafts WHERE user_id = auth.uid();
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION trip_private.pick_content(p_trip uuid, p_kind text, p_variant text, p_seed text) RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  SELECT c.id
  FROM public.trips t
  JOIN public.content_items c ON c.kind = ANY (trip_private.content_kinds(p_kind, p_variant)) AND trip_private.content_fits(c, t)
  WHERE t.id = p_trip
    AND (p_kind <> 'daily_discovery' OR (p_variant = 'question') = (cardinality(c.choices) > 0))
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
