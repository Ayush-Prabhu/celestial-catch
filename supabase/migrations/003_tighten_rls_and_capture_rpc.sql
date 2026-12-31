BEGIN;

-- ============================================================
-- 1. HARDEN commit_verified_capture RPC
-- SECURITY DEFINER with explicit search_path and auth.uid() guard.
-- Sets total_faces explicitly and keeps last_action_at monotonic.
-- ============================================================
CREATE OR REPLACE FUNCTION public.commit_verified_capture(
    p_body_id TEXT,
    p_lat DOUBLE PRECISION,
    p_lon DOUBLE PRECISION,
    p_action_at TIMESTAMPTZ
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_player_id UUID := (SELECT auth.uid());
    v_total_faces INTEGER := CASE WHEN p_body_id = 'moon' THEN 1 ELSE 4 END;
BEGIN
    IF v_player_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    INSERT INTO public.captures (
        player_id,
        body_id,
        total_faces,
        captured_at
    )
    VALUES (
        v_player_id,
        p_body_id,
        v_total_faces,
        p_action_at
    )
    ON CONFLICT (player_id, body_id)
    DO UPDATE SET
        captured_at = LEAST(public.captures.captured_at, EXCLUDED.captured_at);

    -- Keep player's last verified action timestamp monotonic.
    UPDATE public.players
    SET
        last_lat = CASE
            WHEN last_action_at IS NULL OR p_action_at >= last_action_at THEN p_lat
            ELSE last_lat
        END,
        last_lon = CASE
            WHEN last_action_at IS NULL OR p_action_at >= last_action_at THEN p_lon
            ELSE last_lon
        END,
        last_action_at = CASE
            WHEN last_action_at IS NULL OR p_action_at >= last_action_at THEN p_action_at
            ELSE last_action_at
        END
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

-- ============================================================
-- 2. TIGHTEN TABLE GRANTS
-- Prevent direct client writes to captures and spoofable player columns.
-- ============================================================
REVOKE INSERT, UPDATE, DELETE ON TABLE public.captures FROM authenticated;
GRANT SELECT ON TABLE public.captures TO authenticated;

REVOKE UPDATE ON TABLE public.players FROM authenticated;
GRANT UPDATE (current_world_id, energy) ON TABLE public.players TO authenticated;

COMMIT;
