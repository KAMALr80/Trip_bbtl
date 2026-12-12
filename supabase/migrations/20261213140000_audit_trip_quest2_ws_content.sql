-- Founder Flow Add-on, Dec 2026 · Phase 1–3 audit fixes (decision 004, "Audit" section).
--   PDF p.4 (Going on a Trip) "Quest 2 (finale): done during the trip, presented at the crowning
--   night. No cooking or supplies." p.8 "trip rooms: no cooking or supplies". p.5 (Window Seat)
--   "Airport Missions: same quick missions as other trips. Window-seat photo at takeoff · Write your
--   3 goals for the trip"; "Learn card: same as other rooms, tailored to traveler type. Foodie: 'The
--   breakfast locals eat in [place]' · Explorer: 'A hidden spot most tourists miss'".
--
-- - Going on a Trip had no Quest 2 content of its own, so pick_content fell back to the Quest 1 pool,
--   which includes cooking and craft quests (e.g. "Cook One Signature Dish"). This adds 12 travel
--   Quest 2 challenges (no cooking, nothing to buy or bring), which pick_content already prefers, and
--   re-deals Quest 2 cards that haven't opened and hold another kind's content. Opened ones stay.
-- - Window Seat planned three airport missions per player but every airport mission was tagged for
--   Going on a Trip only, so they were dealt nothing (empty cards). Window Seat now shares the airport
--   missions (the seed builder tags them both rooms) plus two from its own page, and the empty
--   cards that haven't closed are dealt now.
-- - Learn cards: two per traveler type for Window Seat (vibe = the type), which pick_content puts
--   first for a trip with that type; untyped trips still get the general ones. Night owl ones are 18+.
-- - The AI generator may now write Going on a Trip Quest 2 (travel brief) and Window Seat airport
--   missions (gen_kind_rooms; src/lib/content-gen.ts KIND_INFO matches).
--
-- Rollback: UPDATE content_items SET rooms = ARRAY['trip'] WHERE kind = 'airport_mission' AND source
-- LIKE 'candidate:%'; UPDATE content_items SET active = false WHERE source = 'starter' AND source_ref
-- LIKE ANY (ARRAY['quest2-t-%', 'learn-ws-%', 'airport-ws-%']); re-run gen_kind_rooms from
-- 20261213130000_ai_content_generation.sql. Dealt cards keep their content.

-- ---------------------------------------------------------------- content
INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title,
                                  body, insight, choices, answer, items, source, source_ref, reviewed, review_note) VALUES
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], 'language', NULL, NULL, NULL, 13, false, 'Phrase from a local',
   'Learn a phrase from someone who lives in {destination}, use it for real, and tell the crew how it went at the crowning night.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-01', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], 'food', NULL, NULL, NULL, 13, false, 'The dish nobody can say',
   'Order a dish none of you can pronounce, taste it, and give it a 30-second review at the crowning night.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-02', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], 'history', NULL, NULL, NULL, 13, false, 'The story behind it',
   'Find the story behind a place you visited in {destination} and tell it to the crew in under a minute.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-03', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Best free view',
   'Find the best free view in {destination}. Show your photo at the crowning night and pitch why it wins.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-04', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], 'music', NULL, NULL, NULL, 13, false, 'Sound of the street',
   'Record ten seconds of the sound that says {destination} to you. Play it at the crowning night and explain your pick.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-05', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Strangest thing for sale',
   'At a market in {destination}, find the strangest thing for sale (no need to buy it). Show a photo and let the crew guess what it is for.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-06', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'The local tip',
   'Ask someone who works in {destination} (a shopkeeper, guide or host) for their favourite spot, go there, and report back.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-07', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Street show host',
   'Film a 30-second tour of one street in {destination} as if you were hosting a travel show.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-08', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], 'language', NULL, NULL, NULL, 13, false, 'Sign reader',
   'Photograph three signs in the local language. At the crowning night, the crew guesses what they say before you reveal it.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-09', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], 'history', NULL, NULL, NULL, 13, false, 'Then and now',
   'Find a spot in {destination} that looks different in old photos, take today''s photo from the same angle, and show both.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-10', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], 'food', NULL, NULL, NULL, 13, false, 'Snack ranking',
   'Try three local snacks in {destination}, rank them, and defend your number one at the crowning night.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-11', true, NULL),
  ('trip_quest', ARRAY['trip']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Postcard pitch',
   'Take the photo you would put on a postcard of {destination} and pitch it to the crew in 30 seconds.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'quest2-t-12', true, NULL),

  ('airport_mission', ARRAY['window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Window-seat photo',
   'Take a photo out of the window at takeoff.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'airport-ws-01', true, NULL),
  ('airport_mission', ARRAY['window_seat']::text[], ARRAY['trip']::text[], NULL, NULL, NULL, NULL, 13, false, 'Three goals',
   'Write your three goals for this trip before you land.', NULL, '{}'::text[], NULL, '{}'::text[], 'starter', 'airport-ws-02', true, NULL),

  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], 'food', NULL, 'foodie', NULL, 13, false, 'Local breakfast',
   'Find out what people in {destination} usually eat for breakfast, and where locals get it.', 'Breakfast is the most local meal of the day: few places cook it for tourists.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-foodie-1', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], 'food', NULL, 'foodie', NULL, 13, false, 'Order like a local',
   'Learn the local name of one street food in {destination}, so you can order it by name.', 'Asking by name usually gets you the real version.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-foodie-2', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'explorer', NULL, 13, false, 'A hidden spot',
   'Look up one spot in {destination} most tourists miss, and why locals like it.', 'The best finds are often one street away from the famous ones.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-explorer-1', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'explorer', NULL, 13, false, 'The walking neighbourhood',
   'Find out which neighbourhood of {destination} locals call the best for a long walk.', 'Walking is the fastest way to learn a city''s layout.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-explorer-2', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], 'history', NULL, 'culture', NULL, 13, false, 'One building, one story',
   'Find one building or monument in {destination} and the story of why it was built.', 'Knowing the story changes how a place looks when you stand in front of it.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-culture-1', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], 'manners', NULL, 'culture', NULL, 13, false, 'Visiting etiquette',
   'Learn one custom for visiting a museum, temple or church in {destination}.', 'Small courtesies are noticed and appreciated.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-culture-2', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'chill', NULL, 13, false, 'Where locals slow down',
   'Find out where people in {destination} go to slow down: a park, a waterfront or a quiet café street.', 'Every city has a place where its people take a breath.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-chill-1', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'chill', NULL, 13, false, 'The quiet hour',
   'Look up the quietest time of day at the most popular sight in {destination}.', 'Going early or late turns a crowd into a moment.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-chill-2', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'photographer', NULL, 13, false, 'Golden hour',
   'Find out when golden hour is in {destination} today and one spot people shoot it from.', 'Soft light an hour after sunrise or before sunset flatters almost any view.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-photographer-1', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], 'manners', NULL, 'photographer', NULL, 13, false, 'Photo manners',
   'Learn the local rules for taking photos in {destination}: at markets, in places of worship, and always ask before photographing people.', 'Asking first is polite everywhere, and some places don''t allow photos at all.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-photographer-2', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'night_owl', NULL, 18, false, 'When the night starts',
   'Find out what time people in {destination} usually have dinner, and how late the streets stay busy.', 'Dinner at six is early in some cities and normal in others.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-night_owl-1', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'night_owl', NULL, 18, false, 'After dark',
   'Look up one night market, late show or evening walk in {destination}.', 'Some places only show their best side after sunset.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-night_owl-2', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], NULL, NULL, 'shopper', NULL, 13, false, 'The famous market',
   'Find out which market in {destination} is best known and what it sells.', 'Markets show what a place makes, grows and loves.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-shopper-1', true, NULL),
  ('daily_discovery', ARRAY['window_seat']::text[], ARRAY['trip', 'solo']::text[], 'manners', NULL, 'shopper', NULL, 13, false, 'To bargain or not',
   'Learn whether bargaining is expected in {destination}, and where it would be rude.', 'Getting this right keeps shopping friendly on both sides.', '{}'::text[], NULL, '{}'::text[], 'starter', 'learn-ws-shopper-2', true, NULL)
ON CONFLICT (source, source_ref) DO NOTHING;

-- Window Seat plays the same airport missions as Going on a Trip (the seed builder now tags them both).
UPDATE public.content_items
SET rooms = ARRAY['trip', 'window_seat']::text[], updated_at = now()
WHERE kind = 'airport_mission' AND source LIKE 'candidate:%' AND rooms = ARRAY['trip']::text[];

-- ---------------------------------------------------------------- the generator
-- Unchanged except Going on a Trip Quest 2 and Window Seat airport missions.
CREATE OR REPLACE FUNCTION trip_private.gen_kind_rooms(p_kind text) RETURNS text[]
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  SELECT CASE p_kind
    WHEN 'daily_discovery' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'answer_card' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'sealed_quest' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'drop_bingo' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'drop_scavenger' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'trip_quest' THEN ARRAY['trip', 'explore_culture', 'show_culture']
    WHEN 'home_mission' THEN ARRAY['explore_culture', 'show_culture']
    WHEN 'airport_mission' THEN ARRAY['trip', 'window_seat']
    WHEN 'ws_quest' THEN ARRAY['window_seat']
    WHEN 'ws_quick' THEN ARRAY['window_seat']
  END
$$;

-- ---------------------------------------------------------------- deal again
-- Going on a Trip Quest 2 cards that haven't opened and hold another kind's content (a Quest 1
-- fallback) get a real Quest 2; opened cards, proofs and points stay. Archived trips are read-only.
UPDATE public.trip_schedule s
SET content_item_id = NULL, tailored_text = NULL, updated_at = now()
FROM public.trips t, public.content_items c
WHERE t.id = s.trip_id AND c.id = s.content_item_id
  AND s.kind = 'trip_quest' AND t.room = 'trip' AND c.kind <> 'trip_quest'
  AND s.opens_at > now() AND t.rules_version = 2;

-- Then every live trip of the two rooms deals what is still empty and open (the Window Seat
-- airport missions above too).
SELECT trip_private.fill_schedule_content(t.id)
FROM public.trips t
WHERE t.rules_version = 2 AND t.room IN ('trip', 'window_seat') AND t.setup_completed_at IS NOT NULL
  AND t.end_date >= current_date - 1;
