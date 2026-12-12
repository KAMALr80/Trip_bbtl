-- Founder Flow Add-on, Dec 2026 · Phase 1–3 audit fix (decision 004, "Audit", DEF-05).
--   PDF p.6/p.7 (Explore a Culture / Show Your Culture): Trip Season Surprise Drops at home are Bingo
--   and Scavenger Hunt "done at home, in your neighborhood or at a local store".
--
-- - The at-home Bingo and Scavenger Hunt cards added in Phase 3 (C1) name the culture in their
--   squares ("a snack from {culture}"). The card's title, text and tip were tailored to the trip, but
--   the squares were sent as written, so players saw "{culture}" in the app, the Crew Check list
--   showed it next to the photo, and the AI photo check was asked about "{culture}".
-- - The squares (and quiz choices) now go through the same tailor_text as the rest of the card in all
--   three places: my_schedule, crew_check and proof_challenge. Content without placeholders reads the
--   same as before; nothing is stored differently and no plan changes.
--
-- Rollback: re-run trip_private.my_schedule from 20261030150000_m3_reveal_drops.sql, crew_check from
-- 20261105110000_m3_drop_present_live.sql and proof_challenge from 20261104130000_m6_moderation.sql;
-- DROP FUNCTION trip_private.tailor_items(text[], public.trips).

-- The squares of a Bingo / Scavenger card (or a quiz's choices), tailored like its text, in order.
CREATE FUNCTION trip_private.tailor_items(p_items text[], t public.trips) RETURNS text[]
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  SELECT CASE WHEN p_items IS NULL THEN NULL
              ELSE ARRAY(SELECT trip_private.tailor_text(x, t) FROM unnest(p_items) WITH ORDINALITY AS u(x, n) ORDER BY n) END
$$;
REVOKE ALL ON FUNCTION trip_private.tailor_items(text[], public.trips) FROM PUBLIC, anon, authenticated;

-- Unchanged except that choices and items are tailored.
CREATE OR REPLACE FUNCTION trip_private.my_schedule(p_trip uuid, p_at timestamptz DEFAULT NULL)
RETURNS TABLE(id uuid, kind text, slot text, user_id uuid, day date, opens_at timestamptz, closes_at timestamptz,
              ref_id uuid, variant text, points int, is_open boolean, title text, body text, insight text,
              choices text[], items text[])
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.trips; v_at timestamptz := coalesce(p_at, now());
BEGIN
  IF NOT trip_private.is_trip_member(p_trip, auth.uid()) THEN RAISE EXCEPTION 'Join this trip first'; END IF;
  IF v_at > now() + interval '1 minute' AND NOT trip_private.is_leader(p_trip) THEN v_at := now(); END IF;
  SELECT * INTO t FROM public.trips WHERE trips.id = p_trip;
  RETURN QUERY
    WITH visible AS (
      SELECT s.*, s.opens_at <= v_at
               AND (s.kind NOT IN ('sealed_quest', 'airport_mission', 'home_mission', 'trip_quest') OR s.revealed_at IS NOT NULL) AS shown
      FROM public.trip_schedule s
      WHERE s.trip_id = p_trip
        AND (s.user_id IS NULL OR s.user_id = auth.uid() OR (s.kind = 'trip_quest' AND s.shared))
    )
    SELECT s.id, s.kind, s.slot, s.user_id, s.day, s.opens_at, s.closes_at, s.ref_id, s.variant, s.points,
           s.opens_at <= v_at,
           CASE WHEN s.shown THEN trip_private.tailor_text(c.title, t) END,
           CASE WHEN s.shown THEN s.tailored_text END,
           CASE WHEN s.shown THEN trip_private.tailor_text(c.insight, t) END,
           CASE WHEN s.shown THEN trip_private.tailor_items(c.choices, t) END,
           CASE WHEN s.shown THEN trip_private.tailor_items(c.items, t) END
    FROM visible s
    LEFT JOIN public.content_items c ON c.id = s.content_item_id
    ORDER BY s.opens_at, s.kind, s.slot;
END
$$;

-- Unchanged except that the square named after the title is tailored.
CREATE OR REPLACE FUNCTION trip_private.crew_check(p_trip uuid)
RETURNS TABLE(id uuid, user_id uuid, schedule_id uuid, kind text, title text, photo_path text, body text,
              ai_status text, expires_at timestamptz, created_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT trip_private.is_trip_member(p_trip, auth.uid()) THEN RAISE EXCEPTION 'Join this trip first'; END IF;
  RETURN QUERY
    SELECT p.id, p.user_id, p.schedule_id, s.kind,
           trip_private.tailor_text(c.title, t)
             || CASE WHEN s.kind = 'surprise_drop' AND cardinality(c.items) > p.part AND s.variant IN ('bingo', 'scavenger')
                     THEN ' · ' || trip_private.tailor_text(c.items[p.part + 1], t) ELSE '' END,
           CASE WHEN trip_private.proof_photo_ok(p.id, auth.uid()) THEN p.photo_path END,
           p.body, p.ai_status, p.expires_at, p.created_at
    FROM public.proofs p
    JOIN public.trip_schedule s ON s.id = p.schedule_id
    JOIN public.trips t ON t.id = p.trip_id
    LEFT JOIN public.content_items c ON c.id = s.content_item_id
    WHERE p.trip_id = p_trip AND p.user_id <> auth.uid() AND NOT p.live
      AND ((p.crew_status = 'waiting' AND p.expires_at > now())
           OR (s.kind = 'surprise_drop' AND s.variant = 'photo' AND s.closes_at > now()
               AND NOT EXISTS (SELECT 1 FROM public.proof_votes v WHERE v.proof_id = p.id AND v.voter_id = auth.uid())))
    ORDER BY p.created_at;
END
$$;

-- Unchanged except that the square the AI checks a photo against is tailored.
CREATE OR REPLACE FUNCTION trip_private.proof_challenge(p_proof uuid) RETURNS TABLE(challenge text, needs_verdict boolean, trip_id uuid, user_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(CASE WHEN s.variant IN ('bingo', 'scavenger') AND cardinality(c.items) > p.part
                       THEN trip_private.tailor_text(c.items[p.part + 1], t) END,
                  s.tailored_text, c.title, ''),
         p.ai_status = 'pending', p.trip_id, p.user_id
  FROM public.proofs p
  JOIN public.trip_schedule s ON s.id = p.schedule_id
  JOIN public.trips t ON t.id = p.trip_id
  LEFT JOIN public.content_items c ON c.id = s.content_item_id
  WHERE p.id = p_proof
$$;
