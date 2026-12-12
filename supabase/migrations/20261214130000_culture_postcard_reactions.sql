-- A published Show Your Culture postcard link can receive a heart from a signed-in recipient.
-- The link grants access only to that person's reaction. Opening the postcard is still public.
CREATE TABLE trip_private.culture_postcard_hearts (
  trip_id uuid NOT NULL REFERENCES public.trip_guides(trip_id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  PRIMARY KEY (trip_id, user_id)
);
ALTER TABLE trip_private.culture_postcard_hearts ENABLE ROW LEVEL SECURITY;
CREATE INDEX culture_postcard_hearts_user_idx ON trip_private.culture_postcard_hearts (user_id);

CREATE FUNCTION trip_private.my_culture_postcard_heart(p_token text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.trip_guides g
    JOIN public.trips t ON t.id = g.trip_id
    JOIN trip_private.culture_postcard_hearts h ON h.trip_id = t.id
    WHERE g.token = p_token AND g.published_at IS NOT NULL
      AND t.rules_version = 2 AND t.room = 'show_culture'
      AND h.user_id = auth.uid()
  )
$$;

CREATE FUNCTION trip_private.heart_culture_postcard(p_token text, p_heart boolean) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_user uuid := auth.uid(); v_trip uuid;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  SELECT g.trip_id INTO v_trip
  FROM public.trip_guides g JOIN public.trips t ON t.id = g.trip_id
  WHERE g.token = p_token AND g.published_at IS NOT NULL
    AND t.rules_version = 2 AND t.room = 'show_culture'
  FOR SHARE OF g, t;
  IF NOT FOUND THEN RAISE EXCEPTION 'This postcard is not shared right now'; END IF;

  IF p_heart THEN
    INSERT INTO trip_private.culture_postcard_hearts (trip_id, user_id)
    VALUES (v_trip, v_user) ON CONFLICT DO NOTHING;
    RETURN true;
  END IF;
  DELETE FROM trip_private.culture_postcard_hearts WHERE trip_id = v_trip AND user_id = v_user;
  RETURN false;
END
$$;

CREATE FUNCTION public.my_culture_postcard_heart(p_token text) RETURNS boolean
LANGUAGE sql STABLE SET search_path TO ''
AS $$ SELECT trip_private.my_culture_postcard_heart(p_token) $$;

CREATE FUNCTION public.heart_culture_postcard(p_token text, p_heart boolean) RETURNS boolean
LANGUAGE sql SET search_path TO ''
AS $$ SELECT trip_private.heart_culture_postcard(p_token, p_heart) $$;

REVOKE ALL ON FUNCTION
  trip_private.my_culture_postcard_heart(text), trip_private.heart_culture_postcard(text, boolean),
  public.my_culture_postcard_heart(text), public.heart_culture_postcard(text, boolean)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  trip_private.my_culture_postcard_heart(text), trip_private.heart_culture_postcard(text, boolean),
  public.my_culture_postcard_heart(text), public.heart_culture_postcard(text, boolean)
  TO authenticated;
