-- Crowns go to players whose accounts still exist (review of 20261201100000_qa_retest_fixes.sql).
--
-- F-01 kept a deleted account's approved points on the board ("Former player"), but standings also
-- feeds crown_season, so a deleted account could win the crown and push the crew's top player off
-- it. Both now read one ranking, trip_private.ranked_standings: the board (standings) includes
-- deleted accounts, the crown ranks only the approved crew. The board's places are unchanged.
--
-- Rollback: re-run trip_private.standings from 20261201100000_qa_retest_fixes.sql and
-- trip_private.crown_season(uuid, text, text) from the baseline before this file, then
-- DROP FUNCTION trip_private.ranked_standings(uuid, text, boolean).

-- One ranking for the board and the crown. p_former adds deleted accounts' approved points.
-- Invoker: only the definer functions below call it.
CREATE FUNCTION trip_private.ranked_standings(p_trip uuid, p_season text, p_former boolean)
RETURNS TABLE(user_id uuid, points int, rank int, showcase_points int, last_earned_at timestamptz)
LANGUAGE sql STABLE SET search_path = '' AS $$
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
    WHERE p_former AND l.trip_id = p_trip AND l.season = p_season AND l.status = 'approved'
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
REVOKE ALL ON FUNCTION trip_private.ranked_standings(uuid, text, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION trip_private.ranked_standings(uuid, text, boolean) TO service_role;

-- The board: the crew plus deleted accounts' points.
CREATE OR REPLACE FUNCTION trip_private.standings(p_trip uuid, p_season text)
RETURNS TABLE(user_id uuid, points int, rank int, showcase_points int, last_earned_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT * FROM trip_private.ranked_standings(p_trip, p_season, true)
$$;
REVOKE ALL ON FUNCTION trip_private.standings(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION trip_private.standings(uuid, text) TO service_role;

-- The crown: unchanged except that it ranks the crew only.
CREATE OR REPLACE FUNCTION trip_private.crown_season(p_trip uuid, p_season text, p_how text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t public.trips; v_goal int;
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip FOR UPDATE;
  IF EXISTS (SELECT 1 FROM public.trip_crownings WHERE trip_id = p_trip AND season = p_season) THEN RETURN; END IF;
  INSERT INTO public.trip_crownings (trip_id, season, how)
  VALUES (p_trip, p_season, CASE WHEN t.play_mode = 'solo' THEN 'solo_goal' ELSE p_how END);
  IF NOT coalesce((trip_private.room_rules(t.room)->>'pointsEnabled')::boolean, false) OR t.play_mode = 'offline' OR t.is_sandbox
     OR (p_season = 'preflight' AND (t.preflight_skipped OR t.preflight_days = 0)) THEN
    RETURN;
  END IF;
  IF t.play_mode = 'solo' THEN
    v_goal := trip_private.solo_goal(p_trip, p_season);
    INSERT INTO public.trip_crowns (trip_id, season, user_id, points, solo_goal)
    SELECT p_trip, p_season, s.user_id, s.points, v_goal FROM trip_private.ranked_standings(p_trip, p_season, false) s
    WHERE v_goal > 0 AND s.points >= v_goal;
  ELSE
    INSERT INTO public.trip_crowns (trip_id, season, user_id, points)
    SELECT p_trip, p_season, s.user_id, s.points FROM trip_private.ranked_standings(p_trip, p_season, false) s
    WHERE s.rank = 1 AND s.points > 0;
  END IF;
END
$$;
REVOKE ALL ON FUNCTION trip_private.crown_season(uuid, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION trip_private.crown_season(uuid, text, text) TO service_role;
