-- QA retest on staging (2026-11-30, qa/RETEST_FAILED_SKIPPED.txt): three server bugs.
--
-- 1. F-01: a deleted account's points vanished from the board. scrub_deleted_account keeps
--    points_ledger (founder decision 2026-11-08: "Former player") but removes the trip_members row,
--    and standings only counted members. Standings now also count the approved points of accounts
--    that no longer exist; the app already names an unknown player "Former player". Players who
--    simply left a trip still drop off, as before.
-- 2. R-03, R-04, R-05, D-04: the Photo Wall only read the older game tables (bingo, quest posts,
--    photo challenge, airport). Every photo of the new engine is a proof in quest-proofs, so the wall
--    stayed empty. trip_photos now adds the approved proof photos the viewer may see
--    (proof_photo_ok: minors' trips, AI flags and moderation removals), and returns proof_id so the
--    app can report them through report_proof_photo. Captain hides still go through photo_removed.
-- 3. P-14 / TL-03: Test Lab "Jump to Pre-Flight" failed with a duplicate key on trip_day_tags.
--    lab_move_itinerary deleted and re-inserted the tags in one statement (a data-modifying CTE), so
--    a moved tag could land on a date whose old row wasn't deleted yet. It now reads, deletes, then
--    inserts in separate statements.
--
-- Rollback: re-run trip_private.standings from 20261030100000_m3_points_ledger.sql and
-- lab_move_itinerary from 20261124100000_lab_jump_keeps_itinerary.sql; drop both trip_photos and
-- re-create them from the baseline (without proof_id).

-- 1. Standings ------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trip_private.standings(p_trip uuid, p_season text)
RETURNS TABLE(user_id uuid, points int, rank int, showcase_points int, last_earned_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH totals AS (
    SELECT m.user_id,
           coalesce(sum(l.points), 0)::int AS points,
           coalesce(sum(l.points) FILTER (WHERE l.source = 'showcase'), 0)::int AS showcase_points,
           max(l.earned_at) AS last_earned_at
    FROM public.trip_members m
    LEFT JOIN public.points_ledger l
      ON l.trip_id = m.trip_id AND l.user_id = m.user_id AND l.season = p_season AND l.status = 'approved'
    WHERE m.trip_id = p_trip AND m.status = 'approved'
    GROUP BY m.user_id
    UNION ALL
    -- Deleted accounts: their earned points stay on the board (the app shows "Former player").
    SELECT l.user_id,
           sum(l.points)::int,
           coalesce(sum(l.points) FILTER (WHERE l.source = 'showcase'), 0)::int,
           max(l.earned_at)
    FROM public.points_ledger l
    WHERE l.trip_id = p_trip AND l.season = p_season AND l.status = 'approved'
      AND NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = l.user_id)
      AND NOT EXISTS (SELECT 1 FROM public.trip_members m
                      WHERE m.trip_id = l.trip_id AND m.user_id = l.user_id AND m.status = 'approved')
    GROUP BY l.user_id
  )
  SELECT t.user_id, t.points,
         (rank() OVER (ORDER BY t.points DESC, t.showcase_points DESC, t.last_earned_at ASC NULLS LAST))::int,
         t.showcase_points, t.last_earned_at
  FROM totals t
  ORDER BY 3, t.user_id
$$;
REVOKE ALL ON FUNCTION trip_private.standings(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION trip_private.standings(uuid, text) TO service_role;

-- 2. Photo Wall -----------------------------------------------------------------------------------
-- The return type gains proof_id, so both functions are re-created.
DROP FUNCTION public.trip_photos(uuid);
DROP FUNCTION trip_private.trip_photos(uuid);

CREATE FUNCTION trip_private.trip_photos(p_trip uuid)
RETURNS TABLE(photo_path text, user_id uuid, source text, day_date date, created_at timestamptz, proof_id uuid)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT trip_private.is_trip_member(p_trip, auth.uid()) THEN RAISE EXCEPTION 'Join this trip first'; END IF;
  RETURN QUERY
  SELECT x.photo_path, x.user_id, x.source, x.day_date, x.created_at, x.proof_id FROM (
    SELECT b.photo_path, b.user_id, 'bingo'::text AS source, b.day_date, b.created_at, NULL::uuid AS proof_id
    FROM public.bingo_marks b WHERE b.trip_id = p_trip AND b.photo_path IS NOT NULL
    UNION ALL
    SELECT q.photo_path, q.user_id, 'quest', q.day_date, q.created_at, NULL
    FROM public.quest_posts q WHERE q.trip_id = p_trip
    UNION ALL
    SELECT ph.photo_path, ph.user_id, 'challenge', ph.day_date, ph.created_at, NULL
    FROM public.photo_posts ph WHERE ph.trip_id = p_trip
    UNION ALL
    SELECT a.photo_path, a.user_id, 'airport', a.day_date, a.created_at, NULL
    FROM public.airport_claims a WHERE a.trip_id = p_trip AND a.photo_path IS NOT NULL
    UNION ALL
    -- New engine: approved proof photos (quest-proofs bucket) this viewer may see.
    SELECT p.photo_path, p.user_id, 'proof',
           coalesce(s.day, (p.created_at AT TIME ZONE coalesce(t.trip_timezone, t.home_timezone))::date),
           p.created_at, p.id
    FROM public.proofs p
    JOIN public.trips t ON t.id = p.trip_id
    LEFT JOIN public.trip_schedule s ON s.id = p.schedule_id
    WHERE p.trip_id = p_trip AND p.photo_path IS NOT NULL AND p.photo_removed_at IS NULL AND NOT p.live
      AND p.crew_status IN ('approved', 'not_needed')
      AND trip_private.proof_photo_ok(p.id, auth.uid())
  ) x
  WHERE NOT EXISTS (SELECT 1 FROM public.photo_removed r WHERE r.trip_id = p_trip AND r.photo_path = x.photo_path)
  ORDER BY x.created_at DESC;
END
$$;
REVOKE ALL ON FUNCTION trip_private.trip_photos(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION trip_private.trip_photos(uuid) TO authenticated, service_role;

CREATE FUNCTION public.trip_photos(p_trip uuid)
RETURNS TABLE(photo_path text, user_id uuid, source text, day_date date, created_at timestamptz, proof_id uuid)
LANGUAGE sql STABLE SET search_path = '' AS $$ SELECT * FROM trip_private.trip_photos(p_trip) $$;
REVOKE ALL ON FUNCTION public.trip_photos(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.trip_photos(uuid) TO authenticated, service_role;

-- 3. Test Lab: move day tags in separate statements -------------------------------------------
CREATE OR REPLACE FUNCTION trip_private.lab_move_itinerary(p_trip uuid, p_days integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE v_tags jsonb;
BEGIN
  IF p_days = 0 THEN RETURN; END IF;
  -- Every day's date and every flight's date move with the trip.
  UPDATE public.trip_itineraries i
  SET days = coalesce((
    SELECT jsonb_agg(
             CASE WHEN jsonb_typeof(d) <> 'object' THEN d ELSE
               trip_private.lab_shift_date(d, p_days)
               || CASE WHEN jsonb_typeof(d->'flights') = 'array' THEN jsonb_build_object('flights', (
                    SELECT coalesce(jsonb_agg(trip_private.lab_shift_date(f, p_days) ORDER BY fo), '[]'::jsonb)
                    FROM jsonb_array_elements(d->'flights') WITH ORDINALITY x(f, fo)))
                  ELSE '{}'::jsonb END
             END ORDER BY n)
    FROM jsonb_array_elements(i.days) WITH ORDINALITY e(d, n)), '[]'::jsonb)
  WHERE i.trip_id = p_trip;
  -- Day tags are keyed by date. Take them all out first, then put them back on the moved dates, so
  -- a moved tag never meets an old row that is still there.
  SELECT coalesce(jsonb_agg(jsonb_build_object('d', day_date, 't', tag, 'c', created_at)), '[]'::jsonb)
  INTO v_tags FROM public.trip_day_tags WHERE trip_id = p_trip;
  DELETE FROM public.trip_day_tags WHERE trip_id = p_trip;
  INSERT INTO public.trip_day_tags (trip_id, day_date, tag, created_at)
  SELECT p_trip, (x->>'d')::date + p_days, x->>'t', (x->>'c')::timestamptz
  FROM jsonb_array_elements(v_tags) x;
END
$$;
REVOKE ALL ON FUNCTION trip_private.lab_move_itinerary(uuid, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION trip_private.lab_move_itinerary(uuid, integer) TO service_role;
