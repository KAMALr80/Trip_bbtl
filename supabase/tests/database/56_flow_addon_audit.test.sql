-- Founder Flow Add-on, Dec 2026 · Phase 1–3 audit fixes (decision 004, "Audit"):
--   Going on a Trip Quest 2 has its own content (PDF p.4: no cooking or supplies), Window Seat
--   airport missions are dealt (p.5: same missions as other trips), Window Seat Learn cards lean to
--   the traveler type (p.5), the generator may write those kinds, and at-home Bingo / Scavenger squares
--   name the culture instead of showing "{culture}" (DEF-05).
BEGIN;
\ir ../_helpers.psql
SELECT plan(16);

SELECT tests.create_user(h, 30) FROM unnest(ARRAY['cap', 'a', 'b', 'c']) h;
CREATE TEMP TABLE ids (k text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO PUBLIC;
CREATE FUNCTION pg_temp.id(p text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM ids WHERE k = p $$;
CREATE FUNCTION pg_temp.make(p_key text, p_room text, p_mode text, p_extra jsonb, p_members text[]) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM tests.authenticate_as(tests.user_id('cap'));
  INSERT INTO ids SELECT p_key, public.create_trip_v2(jsonb_build_object(
    'room', p_room, 'playMode', p_mode, 'name', 'Audit', 'destination', 'Lisbon, Portugal', 'country', 'PT', 'city', 'Lisbon',
    'startDate', current_date + 20, 'endDate', current_date + 25, 'vibe', 'chill', 'homeTz', 'UTC', 'tripTz', 'UTC',
    'preflightDays', 3, 'crowningAt', ((current_date + 25) + time '19:00') AT TIME ZONE 'UTC', 'crowningPlace', 'Home') || p_extra);
  PERFORM tests.clear_authentication();
  PERFORM tests.add_member(pg_temp.id(p_key), tests.user_id(m)) FROM unnest(p_members) m;
  PERFORM trip_private.plan_trip(pg_temp.id(p_key));
END $$;
CREATE FUNCTION pg_temp.dealt(p_key text, p_kind text) RETURNS TABLE(user_id uuid, ckind text, vibe text, body text) LANGUAGE sql AS $$
  SELECT s.user_id, c.kind, c.vibe, coalesce(c.title, '') || ' ' || c.body FROM public.trip_schedule s
  LEFT JOIN public.content_items c ON c.id = s.content_item_id WHERE s.trip_id = pg_temp.id(p_key) AND s.kind = p_kind
$$;

-- ---------------------------------------------------------------- Going on a Trip Quest 2
SELECT pg_temp.make('trip', 'trip', 'crew', '{}', ARRAY['a', 'b', 'c']);
SELECT is((SELECT count(*)::int FROM pg_temp.dealt('trip', 'trip_quest') WHERE ckind = 'trip_quest'), 4,
          'every player''s Quest 2 is real Quest 2 content, not a Quest 1 fallback');
SELECT is((SELECT count(DISTINCT body)::int FROM pg_temp.dealt('trip', 'trip_quest')), 4, 'different for each player');
SELECT is((SELECT count(*)::int FROM pg_temp.dealt('trip', 'trip_quest')
           WHERE body ~* '\m(cook|bake|recipe|craft|supplies|ingredients?|glue|scissors)'), 0, 'with no cooking or supplies (PDF p.4)');
SELECT is((SELECT count(*)::int FROM public.content_items WHERE kind = 'trip_quest' AND active AND 'trip' = ANY (rooms)
           AND (title || ' ' || body) ~* '\m(cook|bake|recipe|craft|supplies|ingredients?|glue|scissors)'), 0,
          'and no active travel Quest 2 in the library asks for them');
SELECT ok((SELECT count(*) >= 12 FROM public.content_items WHERE kind = 'trip_quest' AND active AND 'trip' = ANY (rooms) AND min_age = 13),
          'enough for a full crew of 12, minors included');

-- ---------------------------------------------------------------- Window Seat airport missions
SELECT pg_temp.make('wsolo', 'window_seat', 'solo', '{"travelerTypes": ["foodie"]}', '{}');
SELECT pg_temp.make('wcrew', 'window_seat', 'crew', '{}', ARRAY['a', 'b']);
SELECT is((SELECT count(*)::int FROM pg_temp.dealt('wsolo', 'airport_mission') WHERE ckind IS NULL)
          + (SELECT count(*)::int FROM pg_temp.dealt('wcrew', 'airport_mission') WHERE ckind IS NULL), 0,
          'Window Seat airport missions are dealt (they were empty)');
SELECT is((SELECT count(*)::int FROM pg_temp.dealt('wcrew', 'airport_mission')), 9, 'three for each of the three players');
SELECT is((SELECT count(*)::int FROM (SELECT user_id FROM pg_temp.dealt('wcrew', 'airport_mission') GROUP BY 1 HAVING count(DISTINCT body) = 3) x), 3,
          'three different missions each');

-- ---------------------------------------------------------------- Window Seat Learn cards by traveler type
SELECT is((SELECT count(*)::int FROM pg_temp.dealt('wsolo', 'learn_card') WHERE vibe = 'foodie'), 2,
          'a foodie gets both foodie Learn cards first (PDF p.5: tailored to traveler type)');
SELECT is((SELECT count(*)::int FROM pg_temp.dealt('wsolo', 'learn_card') WHERE ckind IS NULL), 0, 'then the general ones');
SELECT is((SELECT count(*)::int FROM public.content_items c JOIN public.trips t ON t.id = pg_temp.id('wcrew')
           WHERE c.kind = 'daily_discovery' AND c.vibe = 'night_owl' AND trip_private.content_fits(c, (SELECT x FROM public.trips x WHERE x.id = t.id))), 2,
          'Night owl Learn cards fit an adult trip');
UPDATE public.trips SET has_minors = true, vibe = 'family' WHERE id = pg_temp.id('wcrew');
SELECT is((SELECT count(*)::int FROM public.content_items c
           WHERE c.kind = 'daily_discovery' AND c.vibe = 'night_owl' AND trip_private.content_fits(c, (SELECT x FROM public.trips x WHERE x.id = pg_temp.id('wcrew')))), 0,
          'but not a trip with players under 18');

-- ---------------------------------------------------------------- at-home drop squares are tailored (DEF-05)
SELECT pg_temp.make('home', 'explore_culture', 'crew', '{"destination": "Japan", "country": "JP", "city": null}', ARRAY['a', 'b']);
INSERT INTO ids SELECT 'hunt', id FROM public.trip_schedule WHERE trip_id = pg_temp.id('home') AND kind = 'surprise_drop' ORDER BY day LIMIT 1;
UPDATE public.trip_schedule SET variant = 'scavenger', opens_at = now() - interval '1 hour', closes_at = now() + interval '20 hours',
       content_item_id = (SELECT id FROM public.content_items WHERE source = 'starter' AND source_ref = 'drop-scav-e-01')
WHERE id = pg_temp.id('hunt');
SELECT tests.authenticate_as(tests.user_id('a'));
SELECT is((SELECT count(*)::int FROM public.my_schedule(pg_temp.id('home')) m, unnest(m.items) x WHERE m.id = pg_temp.id('hunt') AND x LIKE '%{%'), 0,
          'a player never sees "{culture}" in a Scavenger Hunt square');
SELECT is((SELECT m.items[1] FROM public.my_schedule(pg_temp.id('home')) m WHERE m.id = pg_temp.id('hunt')), 'a snack from Japan',
          'the squares name the culture, like the title and text');
SELECT tests.clear_authentication();
INSERT INTO public.proofs (trip_id, user_id, schedule_id, source, part, body, crew_status, expires_at)
VALUES (pg_temp.id('home'), tests.user_id('a'), pg_temp.id('hunt'), 'surprise_drop', 0, 'found it', 'waiting', now() + interval '24 hours');
SELECT tests.authenticate_as(tests.user_id('b'));
SELECT is((SELECT c.title FROM public.crew_check(pg_temp.id('home')) c WHERE c.schedule_id = pg_temp.id('hunt')), 'Local store hunt · a snack from Japan',
          'Crew Check names the tailored square');
SELECT tests.clear_authentication();
SELECT is((SELECT ch.challenge FROM public.proofs p, trip_private.proof_challenge(p.id) ch WHERE p.schedule_id = pg_temp.id('hunt')), 'a snack from Japan',
          'and the AI photo check is asked about the real square');

SELECT * FROM finish();
ROLLBACK;
