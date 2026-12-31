CREATE OR REPLACE FUNCTION public.commit_verified_capture(
    p_body_id TEXT,
    p_lat DOUBLE PRECISION,
    p_lon DOUBLE PRECISION,
    p_action_at TIMESTAMPTZ
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_player_id UUID := auth.uid();
BEGIN
    IF v_player_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    -- Insert capture or update its timestamp without resetting existing scan progress.
    INSERT INTO public.captures (
        player_id,
        body_id,
        captured_at
    )
    VALUES (
        v_player_id,
        p_body_id,
        p_action_at
    )
    ON CONFLICT (player_id, body_id)
    DO UPDATE SET
        captured_at = LEAST(public.captures.captured_at, EXCLUDED.captured_at);

    -- Update player's last verified position.
    UPDATE public.players
    SET
        last_lat = p_lat,
        last_lon = p_lon,
        last_action_at = p_action_at
    WHERE id = v_player_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Player profile not found';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.commit_verified_capture(
    TEXT, DOUBLE PRECISION, DOUBLE PRECISION, TIMESTAMPTZ
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.commit_verified_capture(
    TEXT, DOUBLE PRECISION, DOUBLE PRECISION, TIMESTAMPTZ
) TO authenticated;
