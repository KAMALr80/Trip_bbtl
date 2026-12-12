-- Founder Flow Add-on, Dec 2026 (content guide, physical PDF page 5, Window Seat "Showcase / wrap"; Q43(b)):
-- the shared guide is "Your guide to [place]".
--
-- public_guide's place was coalesce(cultures[1], destination). The setup wizard saves the picked
-- country code as a travel trip's culture (["PT"]), so a Window Seat guide read "PT" where the
-- saved destination ("Lisbon, Portugal") belongs. Travel rooms now return the saved destination;
-- at-home rooms (the showcase page) keep their culture first, as before. Same columns, same access:
-- published guides only, names and photos only for players who opted in (guide_items).
--
-- Rollback: re-run trip_private.public_guide from 20261031100000_m3_journal_guide.sql (or the
-- baseline before this file).

CREATE OR REPLACE FUNCTION trip_private.public_guide(p_token text) RETURNS TABLE(title text, place text, start_date date, end_date date, room text, day date, kind text, author text, prompt text, body text, photo_path text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  SELECT t.name,
         CASE WHEN coalesce((trip_private.room_rules(t.room)->>'atHome')::boolean, false)
              THEN coalesce(t.cultures[1], t.destination) ELSE t.destination END,
         t.start_date, t.end_date, t.room,
         i.day, i.kind, i.author, i.prompt, i.body, i.photo_path
  FROM public.trip_guides g
  JOIN public.trips t ON t.id = g.trip_id
  CROSS JOIN LATERAL trip_private.guide_items(t.id, true) i
  WHERE g.token = p_token AND g.published_at IS NOT NULL AND t.rules_version = 2
$$;
