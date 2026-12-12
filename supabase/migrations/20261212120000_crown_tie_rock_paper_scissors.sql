-- Founder Flow Add-on, Dec 2026 (Phase 2, B3): crown ties are played out live.
--   PDF: "Crown tie-breaker: Rock, paper, scissors, best of three, done live at the game night. The
--   Captain taps the winner in the app."
--
-- - crown_season (crews): when two or more players share the top points (raw points; this now comes
--   before the older Showcase / earliest-finish tie-break, provisional), no crown is given; a pending
--   crown_ties row lists the contenders. A clear winner is crowned as before. The decision row in
--   trip_crownings is still written, so the jobs never crown that season again: the tie stays pending
--   through repeated runs until the Captain confirms. Solo goal crowns are unchanged.
-- - confirm_crown_tie(trip, season, winner): the Captain only (even when tied themselves, provisional),
--   a contender who is still in the crew, before the trip locks (the postcard and stamps read crowns at
--   the lock). The row is locked, so two confirmations can't both win: the same winner again is a
--   no-op, a different one is refused. It writes the crown like any other.
-- - Members read crown_ties (like trip_crowns); nobody writes it directly. Archive guard as usual.
-- - Open for the founder: Co-Captain confirming, a timeout / fallback for a tie nobody confirms, and
--   whether 3+ way ties need more than the Captain recording the live winner.
-- - Crowns already given are untouched.
--
-- Rollback: re-run crown_season(uuid, text, text) from 20261212100000_preflight_answer_card.sql; DROP
-- FUNCTION public.confirm_crown_tie(uuid, text, uuid), trip_private.confirm_crown_tie(uuid, text, uuid);
-- DROP TABLE public.crown_ties.

CREATE TABLE public.crown_ties (
  trip_id uuid NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  season text NOT NULL CHECK (season IN ('preflight', 'trip_season')),
  contenders uuid[] NOT NULL CHECK (cardinality(contenders) >= 2),
  points integer NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  winner_id uuid,
  decided_by uuid,
  decided_at timestamptz,
  PRIMARY KEY (trip_id, season),
  CHECK (winner_id IS NULL OR winner_id = ANY (contenders))
);
ALTER TABLE public.crown_ties ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.crown_ties FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.crown_ties TO authenticated;
GRANT ALL ON public.crown_ties TO service_role;
CREATE POLICY "members read crown ties" ON public.crown_ties FOR SELECT TO authenticated
  USING (trip_private.is_trip_member(trip_id, auth.uid()));
CREATE TRIGGER crown_ties_archive_guard BEFORE INSERT OR UPDATE ON public.crown_ties
  FOR EACH ROW EXECUTE FUNCTION trip_private.guard_archived_trip();

-- Unchanged except that a shared top score becomes a pending tie.
CREATE OR REPLACE FUNCTION trip_private.crown_season(p_trip uuid, p_season text, p_how text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t public.trips; v_goal int; v_top int; v_tied uuid[];
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip FOR UPDATE;
  IF EXISTS (SELECT 1 FROM public.trip_crownings WHERE trip_id = p_trip AND season = p_season) THEN RETURN; END IF;
  -- The last Pre-Flight day's Answer card bonus counts toward Early Bird.
  IF p_season = 'preflight' THEN PERFORM trip_private.settle_answer_cards(p_trip); END IF;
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
    SELECT max(s.points) INTO v_top FROM trip_private.ranked_standings(p_trip, p_season, false) s;
    IF coalesce(v_top, 0) <= 0 THEN RETURN; END IF;
    SELECT array_agg(s.user_id ORDER BY s.user_id) INTO v_tied
    FROM trip_private.ranked_standings(p_trip, p_season, false) s WHERE s.points = v_top;
    IF cardinality(v_tied) > 1 THEN
      -- Rock, paper, scissors at the game night; the Captain taps the winner (confirm_crown_tie).
      INSERT INTO public.crown_ties (trip_id, season, contenders, points) VALUES (p_trip, p_season, v_tied, v_top)
      ON CONFLICT (trip_id, season) DO NOTHING;
      RETURN;
    END IF;
    INSERT INTO public.trip_crowns (trip_id, season, user_id, points) VALUES (p_trip, p_season, v_tied[1], v_top)
    ON CONFLICT DO NOTHING;
  END IF;
END
$$;

CREATE FUNCTION trip_private.confirm_crown_tie(p_trip uuid, p_season text, p_winner uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE c public.crown_ties;
BEGIN
  IF NOT trip_private.is_captain(p_trip) THEN RAISE EXCEPTION 'Only the Captain taps the winner'; END IF;
  SELECT * INTO c FROM public.crown_ties WHERE trip_id = p_trip AND season = p_season FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'There''s no tie to settle for this crown'; END IF;
  IF c.winner_id IS NOT NULL THEN
    IF c.winner_id = p_winner THEN RETURN; END IF;
    RAISE EXCEPTION 'The winner has already been confirmed';
  END IF;
  IF p_winner IS NULL OR NOT (p_winner = ANY (c.contenders)) OR NOT trip_private.is_trip_member(p_trip, p_winner) THEN
    RAISE EXCEPTION 'Pick one of the tied players';
  END IF;
  IF EXISTS (SELECT 1 FROM public.trips WHERE id = p_trip AND locked_at IS NOT NULL) THEN
    RAISE EXCEPTION 'This trip has locked, so its crowns can''t change';
  END IF;
  UPDATE public.crown_ties SET winner_id = p_winner, decided_by = auth.uid(), decided_at = now()
  WHERE trip_id = p_trip AND season = p_season;
  INSERT INTO public.trip_crowns (trip_id, season, user_id, points) VALUES (p_trip, p_season, p_winner, c.points)
  ON CONFLICT DO NOTHING;
END $$;
REVOKE ALL ON FUNCTION trip_private.confirm_crown_tie(uuid, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION trip_private.confirm_crown_tie(uuid, text, uuid) TO authenticated, service_role;

CREATE FUNCTION public.confirm_crown_tie(p_trip uuid, p_season text, p_winner uuid) RETURNS void
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.confirm_crown_tie(p_trip, p_season, p_winner) $$;
REVOKE ALL ON FUNCTION public.confirm_crown_tie(uuid, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_crown_tie(uuid, text, uuid) TO authenticated, service_role;
