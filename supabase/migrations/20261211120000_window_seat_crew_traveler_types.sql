-- Founder Flow Add-on, Dec 2026 (Phase 1, A3): a Window Seat crew can keep up to 2 traveler types too
-- (foodie, explorer, …), picked by the Captain in setup for the whole trip. Until now only solo trips
-- stored them. pick_content already prefers content tagged with a trip's traveler types (R-352), so
-- the crew's daily quests and journal prompts lean toward them; with none, content is dealt as before.
-- Solo is unchanged (1–2 asked in the app). Other crews still keep none.
--
-- Rollback: re-run trip_private.create_trip_v2 from 20261128100000_solo_traveler_types.sql and its
-- column comment.

COMMENT ON COLUMN public.trips.traveler_types IS 'Solo trips and Window Seat crews: traveler types (R-351), up to 2. Empty for other crews.';

-- Unchanged except for which trips keep traveler types.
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
  -- "What kind of traveler?" (R-351): solo players, and a Window Seat crew's Captain for the trip
  -- (Dec 2026 add-on); up to 2. Other crews don't have one.
  v_types text[] := CASE WHEN coalesce(s->>'playMode', 'crew') = 'solo'
                           OR (s->>'room' = 'window_seat' AND coalesce(s->>'playMode', 'crew') = 'crew')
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
