-- Founder Flow Add-on, Dec 2026 · Phase 1–3 audit fix (decision 004, "Audit", DEF-06).
--
-- - answer_daily (Learn card, Daily card, Discovery and Window Seat quick cards) checked for an earlier
--   answer and then inserted. When the same card was tapped on two devices at the same instant, both
--   passed the check and the second insert hit the primary key, so that player saw a raw
--   "duplicate key value violates unique constraint" error (HTTP 409). Points were never doubled
--   (the ledger key stops that) and the first answer stayed. The insert now skips a duplicate and the
--   late tap gets the usual "You've already played this one".
-- - Found by the Phase 1–3 concurrency check (qa/phase1-3/scripts/concurrency.mjs, CC-01).
--
-- Rollback: re-run trip_private.answer_daily from 20261213120000_show_culture_teach_it.sql.

-- Unchanged except that a duplicate answer is refused with the usual message.
CREATE OR REPLACE FUNCTION trip_private.answer_daily(p_item uuid, p_choice integer) RETURNS TABLE(points integer, correct boolean, answer integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  s public.trip_schedule;
  c public.content_items;
  v_phase text;
  v_season text;
  v_correct boolean;
  v_points int := 0;
  v_choice int := p_choice;
BEGIN
  SELECT * INTO s FROM public.trip_schedule WHERE id = p_item;
  IF NOT FOUND OR s.kind NOT IN ('daily_discovery', 'daily_card', 'learn_card', 'ws_quick') OR NOT trip_private.is_trip_member(s.trip_id, auth.uid())
     OR (s.user_id IS NOT NULL AND s.user_id <> auth.uid()) THEN
    RAISE EXCEPTION 'That card isn''t in your trip';
  END IF;
  IF s.kind = 'learn_card' AND s.variant = 'teach' THEN RAISE EXCEPTION 'Write your fact to finish this card'; END IF;
  IF now() < s.opens_at THEN RAISE EXCEPTION 'That card hasn''t opened yet'; END IF;
  IF s.closes_at IS NOT NULL AND now() >= s.closes_at THEN RAISE EXCEPTION 'That card has closed for the day'; END IF;
  IF EXISTS (SELECT 1 FROM public.daily_answers WHERE schedule_id = p_item AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You''ve already played this one';
  END IF;
  SELECT * INTO c FROM public.content_items WHERE id = s.content_item_id;
  IF s.kind IN ('learn_card', 'ws_quick') THEN
    v_choice := NULL;
  ELSIF cardinality(c.choices) > 0 AND (p_choice IS NULL OR p_choice < 0 OR p_choice >= cardinality(c.choices)) THEN
    RAISE EXCEPTION 'Pick one of the answers';
  END IF;
  v_correct := CASE WHEN s.kind NOT IN ('learn_card', 'ws_quick') AND c.answer IS NOT NULL THEN v_choice = c.answer END;
  IF s.points IS NOT NULL THEN
    SELECT phase INTO v_phase FROM trip_private.trip_phase(s.trip_id, now());
    v_season := CASE v_phase WHEN 'preflight' THEN 'preflight' WHEN 'trip_season' THEN 'trip_season' END;
    IF v_season IS NOT NULL AND (s.kind = 'daily_discovery' OR v_season = 'preflight') THEN
      v_points := 1 + CASE WHEN v_correct THEN 1 ELSE 0 END;
      IF trip_private.award_points(s.trip_id, auth.uid(), v_season, s.kind, s.id, v_points, 'approved', now(), auth.uid()) IS NULL THEN
        v_points := 0;
      END IF;
    END IF;
  END IF;
  INSERT INTO public.daily_answers (schedule_id, trip_id, user_id, choice, correct, points)
  VALUES (p_item, s.trip_id, auth.uid(), v_choice, v_correct, v_points)
  ON CONFLICT (schedule_id, user_id) DO NOTHING;
  -- The same tap from two devices at once: the first one counts, this one changes nothing.
  IF NOT FOUND THEN RAISE EXCEPTION 'You''ve already played this one'; END IF;
  RETURN QUERY SELECT v_points, v_correct, CASE WHEN s.kind IN ('learn_card', 'ws_quick') THEN NULL::int ELSE c.answer END;
END
$$;
