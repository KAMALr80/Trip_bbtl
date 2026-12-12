-- Flow add-on Phase 3, C4 (Dec 2026): AI content generation for the schedule engine.
--
-- The founder PDF (page 8, "For the AI generator: inputs and rules") asks for content written per room from the
-- room, destination or culture, trip or at home, phase and day, focuses or traveler type, vibe, under-18s, group
-- size and what each player already got; pulled from every layer of the culture; nobody getting the same kind
-- of task twice; no cooking or supplies in trip rooms; at-home tasks doable at home or a local store.
--
-- What this adds:
--   * content_items.layer (the culture layer) and content_items.task_type (the kind of task), both optional and
--     editable by admins. pick_content uses them for variety: a task type this player (or the crew, for shared
--     cards) hasn't had yet in that kind of card, and the culture layer the trip has seen least.
--   * trip_private.content_gen_runs: one row per generation request, keyed by the caller's request id (admin) or
--     trip + kind + 6-hour window (top-up). Claiming the row happens BEFORE the AI call is reserved, so a retry or
--     a second concurrent top-up can't reserve or save twice.
--   * Service-only functions (granted to service_role, never to players or admins in the browser):
--     content_gen_needs (the trip's context and which pools are low), content_gen_begin / content_gen_end (the
--     run claim), save_generated_content (re-validates and saves the drafts).
--   * Generated rows are always source 'ai', active = false, reviewed = false: a pending draft is never dealt
--     (content_fits needs active). An admin approves a draft (reviewed and active) in the Content admin and from
--     then on pick_content can deal it. Identical drafts collapse on (source, source_ref).
--   * Never 21+ or alcohol: the schedule engine deals shared cards to the whole crew and content_fits already
--     refuses min_age 21 and alcohol, so a generated 21+ card could never be dealt (provisional, decision 004).

-- ---------------------------------------------------------------- metadata for variety
ALTER TABLE public.content_items
  ADD COLUMN layer text CHECK (layer = ANY (ARRAY['food', 'music', 'dance', 'art', 'language', 'history', 'traditions',
    'etiquette', 'sports', 'landmarks', 'pop_culture', 'people', 'money', 'fashion', 'nature', 'daily_life'])),
  ADD COLUMN task_type text CHECK (task_type = ANY (ARRAY['photo', 'find', 'spot', 'taste', 'make', 'learn', 'ask',
    'share', 'play', 'move', 'listen', 'reflect']));

COMMENT ON COLUMN public.content_items.layer IS 'Culture layer (founder PDF p.8): food, music, dance, art, language, history, traditions, etiquette, sports, landmarks, pop_culture, people, money, fashion, nature, daily_life.';
COMMENT ON COLUMN public.content_items.task_type IS 'Kind of task, so nobody gets the same kind twice (founder PDF p.8).';

-- ---------------------------------------------------------------- dealing with variety
DROP FUNCTION trip_private.pick_content(uuid, text, text, text);
CREATE FUNCTION trip_private.pick_content(p_trip uuid, p_kind text, p_variant text, p_seed text, p_user uuid DEFAULT NULL)
RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  SELECT c.id
  FROM public.trips t
  JOIN public.content_items c ON c.kind = ANY (trip_private.content_kinds(p_kind, p_variant)) AND trip_private.content_fits(c, t)
  WHERE t.id = p_trip
    AND (p_kind <> 'daily_discovery' OR (p_variant = 'question') = (cardinality(c.choices) > 0))
    AND (p_kind <> 'learn_card' OR coalesce(cardinality(c.choices), 0) = 0)
    AND (p_kind <> 'surprise_drop' OR p_variant IN ('speed', 'photo') OR cardinality(c.items) > 0)
  -- Quest 2 prefers real Quest 2 content (the at-home cook / make / perform ones) over the other
  -- quest kinds it may fall back to (Dec 2026 add-on).
  ORDER BY (p_kind = 'trip_quest' AND c.kind = 'trip_quest') DESC,
           -- Answer cards: a prompt not yet dealt that day first, so a crew gets different ones (variant = day).
           (SELECT count(*) FROM public.trip_schedule s WHERE p_kind = 'answer_card' AND s.trip_id = p_trip AND s.kind = 'answer_card'
              AND s.variant = p_variant AND s.content_item_id = c.id),
           (SELECT count(*) FROM public.trip_schedule s WHERE s.trip_id = p_trip AND s.content_item_id = c.id),
           -- Founder PDF p.8: nobody gets the same kind of task twice. A task type this player (or the crew, for a
           -- shared card) hasn't had in this kind of card yet. Untagged content counts as new.
           (SELECT count(*) FROM public.trip_schedule s JOIN public.content_items u ON u.id = s.content_item_id
              WHERE c.task_type IS NOT NULL AND s.trip_id = p_trip AND s.kind = p_kind
                AND s.user_id IS NOT DISTINCT FROM p_user AND u.task_type = c.task_type),
           -- A solo player's traveler type first (R-351, R-352: foodie, explorer, chill…)
           (c.vibe IS NOT NULL AND c.vibe = ANY (t.traveler_types)) DESC,
           (c.vibe IS NOT NULL AND c.vibe = t.vibe) DESC,
           (c.focus IS NOT NULL AND c.focus = ANY (t.focuses)) DESC,
           -- …and from every layer of the culture: the layer this trip has seen least (PDF p.8).
           (SELECT count(*) FROM public.trip_schedule s JOIN public.content_items u ON u.id = s.content_item_id
              WHERE c.layer IS NOT NULL AND s.trip_id = p_trip AND u.layer = c.layer),
           (c.culture IS NOT NULL) DESC,
           trip_private.schedule_hash(p_seed || c.id::text)
  LIMIT 1
$$;
REVOKE ALL ON FUNCTION trip_private.pick_content(uuid, text, text, text, uuid) FROM PUBLIC;

CREATE OR REPLACE FUNCTION trip_private.fill_schedule_content(p_trip uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  t public.trips;
  s record;
  v_item uuid;
  c public.content_items;
BEGIN
  SELECT * INTO t FROM public.trips WHERE id = p_trip;
  FOR s IN
    SELECT * FROM public.trip_schedule x
    WHERE x.trip_id = p_trip AND x.content_item_id IS NULL AND x.kind NOT IN ('phase', 'call_night', 'crowning')
      AND (x.closes_at IS NULL OR x.closes_at > now())
    ORDER BY x.opens_at, x.kind, x.slot, x.user_id
  LOOP
    v_item := trip_private.pick_content(p_trip, s.kind, s.variant,
                                        p_trip::text || s.kind || s.slot || coalesce(s.user_id::text, ''), s.user_id);
    CONTINUE WHEN v_item IS NULL;
    SELECT * INTO c FROM public.content_items WHERE id = v_item;
    UPDATE public.trip_schedule
    SET content_item_id = v_item,
        tailored_text = trip_private.tailor_text(c.body, t),
        points = CASE
          WHEN s.kind = 'learn_card' THEN 1
          WHEN s.kind = 'answer_card' THEN 1
          WHEN s.kind = 'daily_discovery' AND s.variant = 'fact' THEN NULL
          WHEN s.kind IN ('daily_discovery', 'daily_card') THEN CASE WHEN c.answer IS NOT NULL THEN 2 ELSE 1 END
          WHEN s.kind = 'sealed_quest' THEN CASE coalesce(c.difficulty, 'medium') WHEN 'easy' THEN 5 WHEN 'hard' THEN 15 ELSE 10 END
          ELSE s.points END,
        updated_at = now()
    WHERE id = s.id;
  END LOOP;
END
$$;
REVOKE ALL ON FUNCTION trip_private.fill_schedule_content(uuid) FROM PUBLIC;

-- ---------------------------------------------------------------- admin review: the new fields, and "ai" finds the drafts
CREATE OR REPLACE FUNCTION trip_private.admin_content_items(p_kind text, p_query text, p_reviewed boolean, p_offset integer)
RETURNS SETOF public.content_items
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE q text := '%' || replace(replace(btrim(coalesce(p_query, '')), '%', ''), '_', '') || '%';
BEGIN
  IF NOT trip_private.is_app_admin() THEN RAISE EXCEPTION 'Admins only'; END IF;
  RETURN QUERY
    SELECT c.* FROM public.content_items c
    WHERE (p_kind IS NULL OR c.kind = p_kind)
      AND (p_reviewed IS NULL OR c.reviewed = p_reviewed)
      AND (q = '%%' OR c.title ILIKE q OR c.body ILIKE q OR c.insight ILIKE q OR c.source_ref = btrim(p_query)
           OR c.source = btrim(p_query))
    ORDER BY c.kind, c.reviewed, c.created_at, c.id
    LIMIT 50 OFFSET greatest(coalesce(p_offset, 0), 0);
END
$$;

CREATE OR REPLACE FUNCTION trip_private.admin_save_content_item(p_id uuid, p_patch jsonb) RETURNS public.content_items
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE c public.content_items; n public.content_items; v_bad text; v_keys text;
BEGIN
  IF NOT trip_private.is_app_admin() THEN RAISE EXCEPTION 'Admins only'; END IF;
  IF p_patch IS NULL OR jsonb_typeof(p_patch) <> 'object' OR p_patch = '{}'::jsonb THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  SELECT string_agg(k, ', ' ORDER BY k) INTO v_bad FROM jsonb_object_keys(p_patch) k
  WHERE k NOT IN ('title', 'body', 'insight', 'items', 'choices', 'answer', 'rooms', 'modes', 'focus', 'culture', 'vibe',
                  'difficulty', 'min_age', 'alcohol', 'reviewed', 'review_note', 'active', 'layer', 'task_type');
  IF v_bad IS NOT NULL THEN RAISE EXCEPTION 'These can''t be edited here: %', v_bad; END IF;
  SELECT * INTO c FROM public.content_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That item doesn''t exist'; END IF;
  n := jsonb_populate_record(c, p_patch);
  UPDATE public.content_items
  SET title = n.title, body = n.body, insight = n.insight, items = n.items, choices = n.choices, answer = n.answer,
      rooms = n.rooms, modes = n.modes, focus = n.focus, culture = n.culture, vibe = n.vibe, difficulty = n.difficulty,
      min_age = n.min_age, alcohol = n.alcohol, reviewed = n.reviewed, review_note = n.review_note, active = n.active,
      layer = n.layer, task_type = n.task_type, updated_at = now()
  WHERE id = p_id
  RETURNING * INTO n;
  SELECT string_agg(k, ', ' ORDER BY k) INTO v_keys FROM jsonb_object_keys(p_patch) k;
  INSERT INTO public.admin_actions (actor, action, target_content, note) VALUES (auth.uid(), 'edit_content', p_id, left(v_keys, 500));
  RETURN n;
END
$$;

-- ---------------------------------------------------------------- generation runs (idempotency and the top-up claim)
CREATE TABLE trip_private.content_gen_runs (
  key text PRIMARY KEY CHECK (length(key) BETWEEN 8 AND 200),
  kind text NOT NULL,
  trip_id uuid REFERENCES public.trips(id) ON DELETE CASCADE,
  requested_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'done', 'fallback')),
  reason text CHECK (reason IN ('unavailable', 'budget', 'timeout', 'error', 'invalid', 'archived')),
  usage_id uuid,
  added int NOT NULL DEFAULT 0,
  duplicates int NOT NULL DEFAULT 0,
  rejected int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz
);
CREATE INDEX content_gen_runs_trip_idx ON trip_private.content_gen_runs (trip_id, kind, created_at);
COMMENT ON TABLE trip_private.content_gen_runs IS 'One row per AI content generation request (C4). The key makes retries and concurrent top-ups no-ops; holds no player text.';
REVOKE ALL ON trip_private.content_gen_runs FROM PUBLIC, anon, authenticated;

-- The kinds the generator writes for the schedule engine, and where each may be dealt.
CREATE FUNCTION trip_private.gen_kind_rooms(p_kind text) RETURNS text[]
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  SELECT CASE p_kind
    WHEN 'daily_discovery' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'answer_card' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'sealed_quest' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'drop_bingo' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'drop_scavenger' THEN ARRAY['trip', 'window_seat', 'explore_culture', 'show_culture']
    WHEN 'trip_quest' THEN ARRAY['explore_culture', 'show_culture']
    WHEN 'home_mission' THEN ARRAY['explore_culture', 'show_culture']
    WHEN 'airport_mission' THEN ARRAY['trip']
    WHEN 'ws_quest' THEN ARRAY['window_seat']
    WHEN 'ws_quick' THEN ARRAY['window_seat']
  END
$$;

-- The trip's context for a top-up and which pools are low. Room, mode, phase, day, destination and cultures,
-- focuses, traveler types, vibe, under-18s, group size, and the library content already dealt (never a player's
-- own answers, notes or photos).
CREATE FUNCTION trip_private.content_gen_needs(p_trip uuid) RETURNS jsonb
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
  SELECT coalesce(jsonb_agg(r ORDER BY r->>'opens'), '[]'::jsonb) INTO v_recent FROM (
    SELECT jsonb_build_object('kind', c.kind, 'text', left(coalesce(c.title || ': ', '') || c.body, 140),
                              'layer', c.layer, 'task_type', c.task_type, 'opens', max(s.opens_at)) r
    FROM public.trip_schedule s JOIN public.content_items c ON c.id = s.content_item_id
    WHERE s.trip_id = p_trip
    GROUP BY c.id
    ORDER BY max(s.opens_at) DESC
    LIMIT 30
  ) x;
  RETURN jsonb_build_object(
    'room', t.room, 'at_home', v_home, 'play_mode', t.play_mode, 'phase', v_phase, 'day', v_day,
    'destination', t.destination, 'cultures', to_jsonb(coalesce(t.cultures, '{}')), 'focuses', to_jsonb(coalesce(t.focuses, '{}')),
    'traveler_types', to_jsonb(coalesce(t.traveler_types, '{}')), 'vibe', t.vibe, 'has_minors', t.has_minors,
    'group_size', (SELECT count(*) FROM public.trip_members m WHERE m.trip_id = p_trip AND m.status = 'approved'),
    'archived', t.rules_version = 1, 'sandbox', coalesce(t.is_sandbox, false), 'needs', v_needs, 'recent', v_recent);
END $$;

-- Claim a run. Returns {"state":"claimed"} for the first caller with this key; anyone after gets the stored run
-- (running, done or fallback) and must not call the model. An archived trip is never topped up.
CREATE FUNCTION trip_private.content_gen_begin(p_key text, p_kind text, p_trip uuid, p_user uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE r trip_private.content_gen_runs; v_new boolean;
BEGIN
  IF trip_private.gen_kind_rooms(p_kind) IS NULL THEN RAISE EXCEPTION 'The generator doesn''t write %', p_kind; END IF;
  IF p_trip IS NOT NULL AND EXISTS (SELECT 1 FROM public.trips WHERE id = p_trip AND rules_version = 1) THEN
    RETURN jsonb_build_object('state', 'fallback', 'reason', 'archived', 'added', 0);
  END IF;
  INSERT INTO trip_private.content_gen_runs (key, kind, trip_id, requested_by)
  VALUES (p_key, p_kind, p_trip, p_user)
  ON CONFLICT (key) DO NOTHING
  RETURNING true INTO v_new;
  IF v_new THEN RETURN jsonb_build_object('state', 'claimed'); END IF;
  SELECT * INTO r FROM trip_private.content_gen_runs WHERE key = p_key;
  RETURN jsonb_build_object('state', r.status, 'reason', r.reason, 'added', r.added, 'duplicates', r.duplicates, 'rejected', r.rejected);
END $$;

CREATE FUNCTION trip_private.content_gen_end(p_key text, p_status text, p_reason text, p_usage uuid, p_rejected int) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
BEGIN
  UPDATE trip_private.content_gen_runs
  SET status = p_status, reason = p_reason, usage_id = coalesce(p_usage, usage_id),
      rejected = rejected + greatest(coalesce(p_rejected, 0), 0), finished_at = now()
  WHERE key = p_key AND status = 'running';
END $$;

-- Saves validated drafts for a claimed run. Checks every item again (kind and rooms, modes, lengths, the safety
-- CHECK, no alcohol, never 21+) and forces it pending: source 'ai', inactive, unreviewed. The same text for the same
-- kind is saved once, whichever run or retry writes it.
CREATE FUNCTION trip_private.save_generated_content(p_key text, p_items jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
  r trip_private.content_gen_runs;
  it jsonb;
  v_body text; v_title text; v_insight text; v_items text[]; v_rooms text[]; v_modes text[];
  v_ref text; v_id uuid; v_added int := 0; v_dup int := 0; v_bad int := 0;
BEGIN
  SELECT * INTO r FROM trip_private.content_gen_runs WHERE key = p_key FOR UPDATE;
  IF NOT FOUND OR r.status <> 'running' THEN RAISE EXCEPTION 'That generation run isn''t open'; END IF;
  IF jsonb_typeof(p_items) <> 'array' THEN RAISE EXCEPTION 'Expected a list of items'; END IF;
  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    BEGIN
      v_body := btrim(it->>'body');
      v_title := nullif(btrim(it->>'title'), '');
      v_insight := nullif(btrim(it->>'insight'), '');
      v_items := coalesce(ARRAY(SELECT btrim(x) FROM jsonb_array_elements_text(coalesce(it->'items', '[]'::jsonb)) x), '{}');
      v_rooms := ARRAY(SELECT jsonb_array_elements_text(it->'rooms'));
      v_modes := ARRAY(SELECT jsonb_array_elements_text(it->'modes'));
      IF (it->>'kind') IS DISTINCT FROM r.kind
         OR v_body IS NULL OR length(v_body) NOT BETWEEN 8 AND 240
         OR length(coalesce(v_title, '')) > 80 OR length(coalesce(v_insight, '')) > 300
         OR cardinality(v_rooms) = 0 OR NOT v_rooms <@ trip_private.gen_kind_rooms(r.kind)
         OR cardinality(v_modes) = 0
         OR (r.kind = 'drop_bingo' AND cardinality(v_items) <> 9)
         OR (r.kind = 'drop_scavenger' AND cardinality(v_items) NOT BETWEEN 5 AND 8)
         OR (r.kind NOT IN ('drop_bingo', 'drop_scavenger') AND cardinality(v_items) > 0)
         OR EXISTS (SELECT 1 FROM unnest(v_items) x WHERE length(x) NOT BETWEEN 2 AND 80)
         OR coalesce((it->>'min_age')::int, 13) NOT IN (13, 18)
         OR coalesce((it->>'alcohol')::boolean, false)
         OR NOT trip_private.content_text_safe(concat_ws(' ', v_title, v_body, v_insight, array_to_string(v_items, ' ')))
         -- The schedule deals shared cards, so no drinks at all (content_fits refuses alcohol too).
         OR concat_ws(' ', v_title, v_body, v_insight, array_to_string(v_items, ' '))
              ~* '\m(beers?|wines?|cocktails?|margaritas?|vodka|tequila|whiske?y|rum|liquor|booze|tipsy|brewery|breweries|pub crawl|bar crawl|happy hour|soju)\M|\msake\M(?!\s+of)'
         -- No unfilled template placeholders like [dish] or {city}.
         OR concat_ws(' ', v_title, v_body, v_insight, array_to_string(v_items, ' ')) ~ '[\[\]{}<>]'
      THEN
        v_bad := v_bad + 1;
        CONTINUE;
      END IF;
      v_ref := 'ai-' || md5(r.kind || '|' || lower(regexp_replace(v_body, '\s+', ' ', 'g')));
      -- Already in the library under any source (curated, starter or an earlier draft)?
      IF EXISTS (SELECT 1 FROM public.content_items c WHERE c.kind = r.kind
                   AND lower(regexp_replace(btrim(c.body), '\s+', ' ', 'g')) = lower(regexp_replace(v_body, '\s+', ' ', 'g'))) THEN
        v_dup := v_dup + 1;
        CONTINUE;
      END IF;
      INSERT INTO public.content_items (kind, rooms, modes, focus, culture, vibe, difficulty, min_age, alcohol, title, body,
                                        insight, items, layer, task_type, locale, source, source_ref, reviewed, review_note, active)
      VALUES (r.kind, v_rooms, v_modes, nullif(it->>'focus', ''), nullif(left(btrim(it->>'culture'), 80), ''),
              nullif(it->>'vibe', ''), nullif(it->>'difficulty', ''), coalesce((it->>'min_age')::int, 13), false,
              v_title, v_body, v_insight, v_items, nullif(it->>'layer', ''), nullif(it->>'task_type', ''), 'en',
              'ai', v_ref, false, left('AI draft · ' || p_key, 200), false)
      ON CONFLICT (source, source_ref) DO NOTHING
      RETURNING id INTO v_id;
      IF v_id IS NULL THEN v_dup := v_dup + 1; ELSE v_added := v_added + 1; END IF;
      v_id := NULL;
    EXCEPTION WHEN check_violation OR invalid_text_representation OR not_null_violation OR invalid_parameter_value THEN
      v_bad := v_bad + 1;
    END;
  END LOOP;
  UPDATE trip_private.content_gen_runs
  SET added = added + v_added, duplicates = duplicates + v_dup, rejected = rejected + v_bad
  WHERE key = p_key;
  RETURN jsonb_build_object('added', v_added, 'duplicates', v_dup, 'rejected', v_bad);
END $$;

REVOKE ALL ON FUNCTION trip_private.gen_kind_rooms(text), trip_private.content_gen_needs(uuid),
  trip_private.content_gen_begin(text, text, uuid, uuid), trip_private.content_gen_end(text, text, text, uuid, int),
  trip_private.save_generated_content(text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION trip_private.content_gen_needs(uuid), trip_private.content_gen_begin(text, text, uuid, uuid),
  trip_private.content_gen_end(text, text, text, uuid, int), trip_private.save_generated_content(text, jsonb) TO service_role;

-- Invoker wrappers for the server (service role only; a player or an admin in the browser can't call them).
CREATE FUNCTION public.content_gen_needs(p_trip uuid) RETURNS jsonb
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.content_gen_needs(p_trip) $$;
CREATE FUNCTION public.content_gen_begin(p_key text, p_kind text, p_trip uuid, p_user uuid) RETURNS jsonb
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.content_gen_begin(p_key, p_kind, p_trip, p_user) $$;
CREATE FUNCTION public.content_gen_end(p_key text, p_status text, p_reason text, p_usage uuid, p_rejected integer) RETURNS void
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.content_gen_end(p_key, p_status, p_reason, p_usage, p_rejected) $$;
CREATE FUNCTION public.save_generated_content(p_key text, p_items jsonb) RETURNS jsonb
    LANGUAGE sql SET search_path TO '' AS $$ SELECT trip_private.save_generated_content(p_key, p_items) $$;
REVOKE ALL ON FUNCTION public.content_gen_needs(uuid), public.content_gen_begin(text, text, uuid, uuid),
  public.content_gen_end(text, text, text, uuid, integer), public.save_generated_content(text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.content_gen_needs(uuid), public.content_gen_begin(text, text, uuid, uuid),
  public.content_gen_end(text, text, text, uuid, integer), public.save_generated_content(text, jsonb) TO service_role;
