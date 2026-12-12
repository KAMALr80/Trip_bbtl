-- Founder Flow Add-on / Content guide, Dec 2026 (Phase 1, A5): Baggage Claim's wrap-up asks
-- room-fitting questions. Still one fixed question ("Moment you'll never forget") plus two more,
-- all different. The two come from the room's own list when it has one, else the general list:
--   Explore a Culture: favorite thing you learned · a dish you'd make again · would you visit
--   [place] for real
--   Show your culture: what you want people to know about [culture] · one thing to try at home ·
--   the dish that tastes like home
-- [place] / [culture] is the last part of the trip's destination (the country), or a readable
-- sentence without it.
--
-- Answers are saved by question key and the pick is a stable hash of the trip, so changing the pick
-- for a trip that has started its wrap-up would orphan its answers. New trips opt in with
-- trips.wrapup_by_room (default true for new rows); every trip that exists now keeps false and its
-- current questions, the same opt-in pattern as season_rule. Locked postcards already hold their
-- questions as text and don't change.
--
-- Rollback: re-run trip_private.wrapup_questions from 20261102100000_m5_postcards.sql;
-- ALTER TABLE public.trips DROP COLUMN wrapup_by_room.

-- Existing trips get false (no rewrite of their rows' triggers); new trips default to true.
ALTER TABLE public.trips ADD COLUMN wrapup_by_room boolean NOT NULL DEFAULT false;
ALTER TABLE public.trips ALTER COLUMN wrapup_by_room SET DEFAULT true;
COMMENT ON COLUMN public.trips.wrapup_by_room IS
  'Wrap-up asks the room''s own questions (Dec 2026). False for trips made before, so their saved answers keep their questions.';

CREATE OR REPLACE FUNCTION trip_private.wrapup_questions(p_trip uuid) RETURNS TABLE(idx integer, key text, question text, emoji boolean)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  WITH t AS (
    SELECT tr.room, tr.wrapup_by_room,
           nullif(btrim(reverse(split_part(reverse(tr.destination), ',', 1))), '') AS place
    FROM public.trips tr WHERE tr.id = p_trip
  ),
  general (key, question) AS (
    VALUES ('emojis', 'Your trip in 3 emojis'), ('best_bite', 'Best bite'), ('song', 'Song of the trip'),
           ('learned', 'Something new you learned'), ('funniest', 'Funniest moment in 5 words'),
           ('again', 'One thing you''d do again tomorrow')
  ),
  by_room (room, key, question) AS (
    SELECT 'explore_culture', 'fav_learned', 'Favorite thing you learned' FROM t
    UNION ALL SELECT 'explore_culture', 'dish_again', 'A dish you''d make again' FROM t
    UNION ALL SELECT 'explore_culture', 'visit_for_real',
                     CASE WHEN t.place IS NULL THEN 'Would you visit for real one day?'
                          ELSE format('Would you visit %s for real?', t.place) END FROM t
    UNION ALL SELECT 'show_culture', 'know_about',
                     CASE WHEN t.place IS NULL THEN 'What do you want people to know about your culture?'
                          ELSE format('What do you want people to know about %s?', t.place) END FROM t
    UNION ALL SELECT 'show_culture', 'try_at_home', 'One thing to try at home' FROM t
    UNION ALL SELECT 'show_culture', 'taste_of_home', 'The dish that tastes like home' FROM t
  ),
  pool AS (
    -- The room's own questions when the trip opted in; otherwise (and for rooms without a list)
    -- the general ones, exactly as before.
    SELECT b.key, b.question FROM by_room b, t WHERE t.wrapup_by_room AND b.room = t.room
    UNION ALL
    SELECT g.key, g.question FROM general g, t
    WHERE NOT (t.wrapup_by_room AND EXISTS (SELECT 1 FROM by_room b WHERE b.room = t.room))
  )
  SELECT 0, 'never_forget', 'Moment you''ll never forget', false
  UNION ALL
  SELECT * FROM (
    SELECT (row_number() OVER (ORDER BY trip_private.schedule_hash(p_trip::text || q.key)))::int, q.key, q.question, q.key = 'emojis'
    FROM pool q
    ORDER BY 1 LIMIT 2) picked
  ORDER BY 1
$$;
