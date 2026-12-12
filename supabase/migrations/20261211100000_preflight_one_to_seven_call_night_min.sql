-- Founder Flow Add-on, Dec 2026 (Phase 1, A1): Pre-Flight is 1 to 7 days or Skip (was 0 to 10), and a
-- call night needs at least 2 Pre-Flight days so the crew can prepare Quest 1.
--
-- - room_rules: preFlightDays {min 1, max 7, skippable} for the four rooms with a Pre-Flight, and the
--   new callNightMinPreFlightDays (2; 0 for Game Night). Same table as src/features/trip/rooms.ts and
--   supabase/tests/fixtures/rooms.json (13_room_rules).
-- - Skip keeps its stored form: preflight_skipped, with 0 days. 0 days on its own still means no
--   Pre-Flight, as before, so older trips and helpers that never set a length keep working.
-- - check_trip_rules checks the Pre-Flight length only on a new trip or when the length or the room
--   changes. Trips saved with 8–10 days keep them, and other edits to them (dates, mode, focuses)
--   still work. Shortening or skipping Pre-Flight below 2 days while a call night is still ahead is
--   refused with a clear message.
-- - check_call_nights refuses a NEW call night when Pre-Flight is skipped or shorter than 2 days.
--   set_call_nights no longer deletes and re-adds the nights it keeps (it updates their links), so a
--   call night saved earlier on a 1-day Pre-Flight stays, and only new ones meet the new rule. Kept
--   nights also keep their id, so their sealed quests are no longer dealt again on every save.
--
-- Rollback: re-run trip_private.room_rules and trip_private.check_trip_rules from
-- 20261026140000_m2_game_night_no_points.sql, trip_private.check_call_nights from
-- 20261026110000_m2_limits_co_captain.sql and trip_private.set_call_nights from
-- 20261026120000_m2_setup_call_nights_schedule.sql.

CREATE OR REPLACE FUNCTION trip_private.room_rules(p_room text) RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  SELECT CASE p_room
    WHEN 'trip' THEN '{"atHome":false,"maxCrew":12,"mainDays":{"min":1,"max":14},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"airport_missions","tripSeasonStart":"arrival_button","crowningLabel":"Crowning night","photosKept":{"group":6,"solo":10},"postcardPicksPerPlayer":2,"dailyQuest":false,"journal":false,"maxFocuses":0,"pointsEnabled":true,"id":"trip","modes":["solo","crew","offline"],"contentTags":["trip"]}'::jsonb
    WHEN 'window_seat' THEN '{"atHome":false,"maxCrew":4,"mainDays":{"min":1,"max":14},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"airport_missions","tripSeasonStart":"arrival_button","crowningLabel":"Crowning night","photosKept":{"group":10,"solo":10},"postcardPicksPerPlayer":5,"dailyQuest":true,"journal":true,"maxFocuses":0,"pointsEnabled":true,"id":"window_seat","modes":["solo","crew"],"contentTags":["trip","solo"]}'::jsonb
    WHEN 'explore_culture' THEN '{"atHome":true,"maxCrew":12,"mainDays":{"min":1,"max":7},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"home_missions","tripSeasonStart":"first_experience_day","crowningLabel":"Finale night","photosKept":{"group":6,"solo":10},"postcardPicksPerPlayer":2,"dailyQuest":false,"journal":false,"maxFocuses":2,"pointsEnabled":true,"id":"explore_culture","modes":["solo","crew","offline"],"contentTags":["at_home"]}'::jsonb
    WHEN 'show_culture' THEN '{"atHome":true,"maxCrew":12,"mainDays":{"min":1,"max":7},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"home_missions","tripSeasonStart":"first_experience_day","crowningLabel":"Finale night","photosKept":{"group":6,"solo":10},"postcardPicksPerPlayer":2,"dailyQuest":false,"journal":false,"maxFocuses":0,"pointsEnabled":true,"id":"show_culture","modes":["solo","crew","offline"],"contentTags":["at_home"]}'::jsonb
    WHEN 'game_night' THEN '{"atHome":true,"maxCrew":12,"mainDays":{"min":1,"max":1},"preFlightDays":{"min":0,"max":0,"skippable":false},"maxCallNights":0,"callNightMinPreFlightDays":0,"takeoff":"none","tripSeasonStart":"first_experience_day","crowningLabel":"Game night","photosKept":{"group":0,"solo":0},"postcardPicksPerPlayer":0,"dailyQuest":false,"journal":false,"maxFocuses":0,"pointsEnabled":false,"id":"game_night","modes":["crew","offline"],"contentTags":["at_home","trip"]}'::jsonb
  END
$$;

CREATE OR REPLACE FUNCTION trip_private.check_trip_rules() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
DECLARE r jsonb := trip_private.room_rules(NEW.room); v_days int := NEW.end_date - NEW.start_date + 1;
        v_pre_changed boolean; v_pre int; v_call_min int;
BEGIN
  IF NEW.rules_version = 1 THEN RETURN NEW; END IF;
  IF v_days > (r#>>'{mainDays,max}')::int AND (r#>>'{mainDays,max}')::int = 14 THEN
    RAISE EXCEPTION 'Trips can be up to 14 days. For a longer trip, start a second one.' USING ERRCODE = '22023';
  END IF;
  IF v_days < (r#>>'{mainDays,min}')::int OR v_days > (r#>>'{mainDays,max}')::int THEN
    RAISE EXCEPTION 'This room runs % to % days', r#>>'{mainDays,min}', r#>>'{mainDays,max}' USING ERRCODE = '22023';
  END IF;
  IF NOT (r->'modes') ? NEW.play_mode THEN
    RAISE EXCEPTION 'That way of playing isn''t available in this room' USING ERRCODE = '22023';
  END IF;
  -- Pre-Flight length: checked on a new trip and when the length or room changes, so a trip saved
  -- with 8–10 days under the old rule keeps its length through unrelated edits. 0 days = none / Skip.
  v_pre_changed := TG_OP = 'INSERT' OR NEW.room IS DISTINCT FROM OLD.room
                   OR NEW.preflight_days IS DISTINCT FROM OLD.preflight_days
                   OR NEW.preflight_skipped IS DISTINCT FROM OLD.preflight_skipped;
  IF v_pre_changed AND NEW.preflight_days > 0 THEN
    IF (r#>>'{preFlightDays,max}')::int = 0 THEN
      RAISE EXCEPTION 'This room has no Pre-Flight' USING ERRCODE = '22023';
    END IF;
    IF NEW.preflight_days < (r#>>'{preFlightDays,min}')::int OR NEW.preflight_days > (r#>>'{preFlightDays,max}')::int THEN
      RAISE EXCEPTION 'Pre-Flight can be % to % days, or Skip', r#>>'{preFlightDays,min}', r#>>'{preFlightDays,max}'
        USING ERRCODE = '22023';
    END IF;
  END IF;
  IF NEW.preflight_skipped AND NOT (r#>>'{preFlightDays,skippable}')::boolean THEN
    RAISE EXCEPTION 'This room has no Pre-Flight to skip' USING ERRCODE = '22023';
  END IF;
  -- A call night still ahead needs the Pre-Flight it was planned for.
  IF TG_OP = 'UPDATE' AND v_pre_changed THEN
    v_pre := CASE WHEN NEW.preflight_skipped THEN 0 ELSE NEW.preflight_days END;
    v_call_min := coalesce((r->>'callNightMinPreFlightDays')::int, 0);
    IF v_pre < v_call_min
       AND EXISTS (SELECT 1 FROM public.call_nights c WHERE c.trip_id = NEW.id AND c.starts_at > now()) THEN
      RAISE EXCEPTION 'Call nights need at least % Pre-Flight days. Remove the call nights first, then shorten or skip Pre-Flight.', v_call_min
        USING ERRCODE = '22023';
    END IF;
  END IF;
  IF cardinality(NEW.focuses) > (r->>'maxFocuses')::int THEN
    RAISE EXCEPTION 'Pick up to % focuses', r->>'maxFocuses' USING ERRCODE = '22023';
  END IF;
  IF NOT (r->>'pointsEnabled')::boolean THEN NEW.season_scoring := false; END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION trip_private.check_call_nights() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t record; r jsonb; v_max int; v_count int; v_min int; v_pre int;
BEGIN
  SELECT room, preflight_days, preflight_skipped INTO t FROM public.trips WHERE id = NEW.trip_id FOR UPDATE;
  r := trip_private.room_rules(t.room);
  v_max := (r->>'maxCallNights')::int;
  SELECT count(*) INTO v_count FROM public.call_nights WHERE trip_id = NEW.trip_id AND id <> NEW.id;
  IF v_count >= coalesce(v_max, 0) THEN
    RAISE EXCEPTION 'Up to % call nights per trip', coalesce(v_max, 0) USING ERRCODE = '22023';
  END IF;
  -- A new call night needs at least 2 Pre-Flight days (Dec 2026 add-on); Skip counts as 0.
  v_min := coalesce((r->>'callNightMinPreFlightDays')::int, 0);
  v_pre := CASE WHEN t.preflight_skipped THEN 0 ELSE coalesce(t.preflight_days, 0) END;
  IF v_pre < v_min THEN
    RAISE EXCEPTION 'Call nights need at least % Pre-Flight days, so the crew can prepare Quest 1', v_min
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION trip_private.set_call_nights(p_trip uuid, p_nights jsonb) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE n jsonb; v_at timestamptz; w record; v_count int := 0; v_keep timestamptz[] := '{}';
BEGIN
  IF NOT trip_private.is_leader(p_trip) THEN RAISE EXCEPTION 'Only the Captain or Co-Captain can set call nights'; END IF;
  IF jsonb_typeof(coalesce(p_nights, '[]')) <> 'array' THEN RAISE EXCEPTION 'Check the call nights'; END IF;
  SELECT * INTO w FROM trip_private.trip_phase_windows(p_trip) x WHERE x.phase = 'preflight';
  FOR n IN SELECT * FROM jsonb_array_elements(coalesce(p_nights, '[]')) LOOP
    BEGIN
      v_at := (n->>'startsAt')::timestamptz;
    EXCEPTION WHEN others THEN RAISE EXCEPTION 'Pick a date and time for each call night';
    END;
    IF v_at IS NULL THEN RAISE EXCEPTION 'Pick a date and time for each call night'; END IF;
    v_keep := v_keep || v_at;
  END LOOP;
  -- Upcoming nights that aren't in the list go; the ones that stay are updated in place, not added
  -- again, so a night saved earlier isn't checked as a new one (and keeps its id).
  DELETE FROM public.call_nights WHERE trip_id = p_trip AND starts_at > now() AND NOT (starts_at = ANY (v_keep));
  FOR n IN SELECT * FROM jsonb_array_elements(coalesce(p_nights, '[]')) LOOP
    v_at := (n->>'startsAt')::timestamptz;
    CONTINUE WHEN v_at <= now() AND EXISTS (SELECT 1 FROM public.call_nights WHERE trip_id = p_trip AND starts_at = v_at);
    IF v_at <= now() THEN RAISE EXCEPTION 'Call nights need to be in the future'; END IF;
    IF w.ends_at <= w.starts_at OR v_at < w.starts_at OR v_at >= w.ends_at THEN
      RAISE EXCEPTION 'Call nights happen during Pre-Flight, before takeoff day' USING ERRCODE = '22023';
    END IF;
    UPDATE public.call_nights
    SET call_link = nullif(btrim(n->>'callLink'), ''), second_link = nullif(btrim(n->>'secondLink'), '')
    WHERE trip_id = p_trip AND starts_at = v_at;
    IF NOT FOUND THEN
      INSERT INTO public.call_nights (trip_id, starts_at, call_link, second_link, created_by)
      VALUES (p_trip, v_at, nullif(btrim(n->>'callLink'), ''), nullif(btrim(n->>'secondLink'), ''), auth.uid());
    END IF;
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;
