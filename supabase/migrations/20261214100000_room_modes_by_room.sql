-- Founder Flow Add-on, Dec 2026 (content guide, physical PDF page 3 "What changes from room to room",
-- pages 4–8; Q39): who can play in each room, for new trips.
--
-- - room_rules.modes (same table as src/features/trip/rooms.ts and supabase/tests/fixtures/rooms.json,
--   13_room_rules):
--     Going on a Trip        crew                   (was solo, crew, offline) "Crew on the app (up to 12)"
--     Window Seat            solo, crew, offline    (was solo, crew)          "Solo or up to 4 total", off-app yes
--     Explore a Culture      crew                   (was solo, crew, offline) "Crew on the app"
--     Show Your Culture      solo, crew             (was solo, crew, offline) "Just me, or a crew of the same culture"
--     Game Night             crew, offline          (unchanged)               "Anyone, one phone", off-app yes
--   Crew sizes are unchanged (12; Window Seat 4, the creator included). A Window Seat "offline" room
--   is the existing off-app mode: the creator is the only account (check_crew_size, seat_cap), friends'
--   first names stay on the creator's phone (R-006) and nothing scores for them.
-- - check_trip_rules checks the mode only on a new trip or when the mode or the room changes. Trips
--   saved earlier in a mode a room no longer offers (a solo Going on a Trip, an off-app Explore a
--   Culture…) keep it, and other edits to them (dates, Pre-Flight, focuses, crowning) still work. They
--   are not migrated, deleted or converted.
-- - create_trip_v2 and lab_engine_create already refuse a mode the room doesn't list ("Choose who's
--   playing"), so they follow the new table with no change.
--
-- Rollback: re-run trip_private.room_rules and trip_private.check_trip_rules from
-- 20261211100000_preflight_one_to_seven_call_night_min.sql.

CREATE OR REPLACE FUNCTION trip_private.room_rules(p_room text) RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  SELECT CASE p_room
    WHEN 'trip' THEN '{"atHome":false,"maxCrew":12,"mainDays":{"min":1,"max":14},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"airport_missions","tripSeasonStart":"arrival_button","crowningLabel":"Crowning night","photosKept":{"group":6,"solo":10},"postcardPicksPerPlayer":2,"dailyQuest":false,"journal":false,"maxFocuses":0,"pointsEnabled":true,"id":"trip","modes":["crew"],"contentTags":["trip"]}'::jsonb
    WHEN 'window_seat' THEN '{"atHome":false,"maxCrew":4,"mainDays":{"min":1,"max":14},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"airport_missions","tripSeasonStart":"arrival_button","crowningLabel":"Crowning night","photosKept":{"group":10,"solo":10},"postcardPicksPerPlayer":5,"dailyQuest":true,"journal":true,"maxFocuses":0,"pointsEnabled":true,"id":"window_seat","modes":["solo","crew","offline"],"contentTags":["trip","solo"]}'::jsonb
    WHEN 'explore_culture' THEN '{"atHome":true,"maxCrew":12,"mainDays":{"min":1,"max":7},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"home_missions","tripSeasonStart":"first_experience_day","crowningLabel":"Finale night","photosKept":{"group":6,"solo":10},"postcardPicksPerPlayer":2,"dailyQuest":false,"journal":false,"maxFocuses":2,"pointsEnabled":true,"id":"explore_culture","modes":["crew"],"contentTags":["at_home"]}'::jsonb
    WHEN 'show_culture' THEN '{"atHome":true,"maxCrew":12,"mainDays":{"min":1,"max":7},"preFlightDays":{"min":1,"max":7,"skippable":true},"maxCallNights":4,"callNightMinPreFlightDays":2,"takeoff":"home_missions","tripSeasonStart":"first_experience_day","crowningLabel":"Finale night","photosKept":{"group":6,"solo":10},"postcardPicksPerPlayer":2,"dailyQuest":false,"journal":false,"maxFocuses":0,"pointsEnabled":true,"id":"show_culture","modes":["solo","crew"],"contentTags":["at_home"]}'::jsonb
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
  -- Who's playing (Dec 2026 room table, Q39): checked on a new trip and when the mode or the room
  -- changes, so a trip saved in a mode its room no longer offers keeps it through unrelated edits.
  IF (TG_OP = 'INSERT' OR NEW.room IS DISTINCT FROM OLD.room OR NEW.play_mode IS DISTINCT FROM OLD.play_mode)
     AND NOT (r->'modes') ? NEW.play_mode THEN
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
