-- Founder Flow Add-on, Dec 2026 (content guide, physical PDF page 8, "For the AI generator"): the
-- inputs include "what each player already got", and the rules say "nobody gets the same kind of task
-- twice, nothing repeats day to day".
--
-- content_gen_needs sent the trip's 30 latest-opening schedule items across every kind. In a full
-- crew the far-ahead Airport Missions, Trip Season quests and Discoveries filled those 30, so the
-- kind actually being written (e.g. Answer cards, which the top-up asks for first) went to the model
-- with an empty "No repeats of" list although the trip had already been dealt ten of them (local
-- probe, 12 players, 7 days). The generator can use the distinct prompts from every player's
-- schedule for the kind being written. Compare the body as dealt, without the title, so renaming
-- a prompt cannot bypass duplicate detection. No player answers, notes, photos or names.
--
-- Rollback: re-run trip_private.content_gen_needs from 20261213130000_ai_content_generation.sql.

CREATE OR REPLACE FUNCTION trip_private.content_gen_needs(p_trip uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE t public.trips; v_home boolean; v_phase text; v_day int; v_needs jsonb; v_recent jsonb;
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip;
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_home := coalesce((trip_private.room_rules(t.room)->>'atHome')::boolean, false);
  SELECT p.phase, p.day_index INTO v_phase, v_day FROM trip_private.trip_phase(p_trip, now()) p;
  SELECT coalesce(jsonb_agg(jsonb_build_object('kind', g.kind, 'left', g.left_n, 'unfilled', g.unfilled, 'pending', g.pending)
                            ORDER BY g.unfilled DESC, g.left_n, g.kind), '[]'::jsonb)
  INTO v_needs
  FROM (
    SELECT k.kind,
      (SELECT count(*) FROM public.content_items c
        WHERE c.kind = k.kind AND trip_private.content_fits(c, t)
          AND NOT EXISTS (SELECT 1 FROM public.trip_schedule x WHERE x.trip_id = p_trip AND x.content_item_id = c.id)) AS left_n,
      (SELECT count(*) FROM public.trip_schedule x
        WHERE x.trip_id = p_trip AND x.content_item_id IS NULL AND (x.closes_at IS NULL OR x.closes_at > now())
          AND x.kind NOT IN ('phase', 'call_night', 'crowning') AND k.kind = ANY (trip_private.content_kinds(x.kind, x.variant))) AS unfilled,
      (SELECT count(*) FROM public.content_items c
        WHERE c.kind = k.kind AND c.source = 'ai' AND NOT c.active AND NOT c.reviewed
          AND trip_private.content_fits(jsonb_populate_record(c, '{"active": true}'::jsonb), t)) AS pending
    FROM (SELECT DISTINCT ck AS kind
          FROM public.trip_schedule s, unnest(trip_private.content_kinds(s.kind, s.variant)) ck
          WHERE s.trip_id = p_trip AND s.kind NOT IN ('phase', 'call_night', 'crowning')
            AND (s.closes_at IS NULL OR s.closes_at > now())
            AND t.room = ANY (trip_private.gen_kind_rooms(ck))) k
  ) g;
  -- Identical prompts dealt to multiple players are listed once, newest first.
  SELECT coalesce(jsonb_agg(jsonb_build_object('kind', x.kind, 'text', x.text, 'layer', x.layer,
                                               'task_type', x.task_type, 'opens', x.opens)
                            ORDER BY x.opens DESC, x.kind, x.text), '[]'::jsonb)
  INTO v_recent
  FROM (
    SELECT c.kind, left(coalesce(s.tailored_text, c.body), 220) AS text, c.layer, c.task_type,
           max(s.opens_at) AS opens
    FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
    WHERE s.trip_id = p_trip
    GROUP BY c.kind, text, c.layer, c.task_type
  ) x;
  RETURN jsonb_build_object(
    'room', t.room, 'at_home', v_home, 'play_mode', t.play_mode, 'phase', v_phase, 'day', v_day,
    'destination', t.destination, 'cultures', to_jsonb(coalesce(t.cultures, '{}')), 'focuses', to_jsonb(coalesce(t.focuses, '{}')),
    'traveler_types', to_jsonb(coalesce(t.traveler_types, '{}')), 'vibe', t.vibe, 'has_minors', t.has_minors,
    'group_size', (SELECT count(*) FROM public.trip_members m WHERE m.trip_id = p_trip AND m.status = 'approved'),
    'archived', t.rules_version = 1, 'sandbox', coalesce(t.is_sandbox, false), 'needs', v_needs, 'recent', v_recent);
END $$;
