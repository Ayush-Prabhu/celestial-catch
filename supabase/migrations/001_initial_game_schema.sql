BEGIN;

-- ============================================================
-- 1. EXTENSIONS
-- ============================================================
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS postgis WITH SCHEMA extensions;

-- ============================================================
-- 2. PLAYERS
-- One profile per Supabase Auth user.
-- ============================================================
CREATE TABLE IF NOT EXISTS public.players (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    current_world_id TEXT NOT NULL DEFAULT 'earth',
    energy INTEGER NOT NULL DEFAULT 0,
    last_lat DOUBLE PRECISION,
    last_lon DOUBLE PRECISION,
    last_action_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT players_energy_nonnegative CHECK (energy >= 0),
    CONSTRAINT players_lat_range CHECK (last_lat IS NULL OR last_lat BETWEEN -90 AND 90),
    CONSTRAINT players_lon_range CHECK (last_lon IS NULL OR last_lon BETWEEN -180 AND 180),
    CONSTRAINT players_coordinates_paired CHECK ((last_lat IS NULL) = (last_lon IS NULL))
);

-- ============================================================
-- 3. CAPTURES
-- One unique capture record per player and celestial body.
-- ============================================================
CREATE TABLE IF NOT EXISTS public.captures (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    player_id UUID NOT NULL REFERENCES public.players(id) ON DELETE CASCADE,
    body_id TEXT NOT NULL,
    faces_scanned INTEGER NOT NULL DEFAULT 0,
    total_faces INTEGER NOT NULL DEFAULT 4,
    captured_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT captures_player_body_unique UNIQUE (player_id, body_id),
    CONSTRAINT captures_faces_nonnegative CHECK (faces_scanned >= 0),
    CONSTRAINT captures_total_faces_positive CHECK (total_faces > 0),
    CONSTRAINT captures_faces_valid CHECK (faces_scanned <= total_faces),
    CONSTRAINT captures_body_id_nonempty CHECK (length(trim(body_id)) > 0)
);

-- ============================================================
-- 4. WORLD ANOMALIES
-- Publicly readable shared discoveries.
-- ============================================================
CREATE TABLE IF NOT EXISTS public.world_anomalies (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    body_id TEXT NOT NULL,
    location extensions.geography(Point, 4326) NOT NULL,
    discovered_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ============================================================
-- 5. INDEXES
-- ============================================================
CREATE INDEX IF NOT EXISTS world_anomalies_location_gix
    ON public.world_anomalies USING GIST (location);
CREATE INDEX IF NOT EXISTS world_anomalies_discovered_by_idx
    ON public.world_anomalies (discovered_by);
CREATE INDEX IF NOT EXISTS world_anomalies_body_id_idx
    ON public.world_anomalies (body_id);

-- ============================================================
-- 6. AUTOMATIC PLAYER PROFILE CREATION
-- Creates players row immediately after Auth registration.
-- ============================================================
CREATE OR REPLACE FUNCTION public.handle_new_auth_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    INSERT INTO public.players (id)
    VALUES (NEW.id)
    ON CONFLICT (id) DO NOTHING;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created_create_player ON auth.users;
CREATE TRIGGER on_auth_user_created_create_player
    AFTER INSERT ON auth.users
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_new_auth_user();

-- ============================================================
-- 7. ENABLE ROW LEVEL SECURITY
-- ============================================================
ALTER TABLE public.players ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.captures ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.world_anomalies ENABLE ROW LEVEL SECURITY;

-- ============================================================
-- 8. PLAYERS RLS POLICIES
-- A player can access only their own profile.
-- ============================================================
DROP POLICY IF EXISTS players_select_own ON public.players;
CREATE POLICY players_select_own
    ON public.players FOR SELECT TO authenticated
    USING (id = (SELECT auth.uid()));

DROP POLICY IF EXISTS players_insert_own ON public.players;
CREATE POLICY players_insert_own
    ON public.players FOR INSERT TO authenticated
    WITH CHECK (id = (SELECT auth.uid()));

DROP POLICY IF EXISTS players_update_own ON public.players;
CREATE POLICY players_update_own
    ON public.players FOR UPDATE TO authenticated
    USING (id = (SELECT auth.uid()))
    WITH CHECK (id = (SELECT auth.uid()));

DROP POLICY IF EXISTS players_delete_own ON public.players;
CREATE POLICY players_delete_own
    ON public.players FOR DELETE TO authenticated
    USING (id = (SELECT auth.uid()));

-- ============================================================
-- 9. CAPTURES RLS POLICIES
-- A player can access only their own captures.
-- ============================================================
DROP POLICY IF EXISTS captures_select_own ON public.captures;
CREATE POLICY captures_select_own
    ON public.captures FOR SELECT TO authenticated
    USING (player_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS captures_insert_own ON public.captures;
CREATE POLICY captures_insert_own
    ON public.captures FOR INSERT TO authenticated
    WITH CHECK (player_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS captures_update_own ON public.captures;
CREATE POLICY captures_update_own
    ON public.captures FOR UPDATE TO authenticated
    USING (player_id = (SELECT auth.uid()))
    WITH CHECK (player_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS captures_delete_own ON public.captures;
CREATE POLICY captures_delete_own
    ON public.captures FOR DELETE TO authenticated
    USING (player_id = (SELECT auth.uid()));

-- ============================================================
-- 10. WORLD ANOMALIES RLS POLICIES
-- Everyone can read. Authenticated users can modify only their own.
-- ============================================================
DROP POLICY IF EXISTS anomalies_public_read ON public.world_anomalies;
CREATE POLICY anomalies_public_read
    ON public.world_anomalies FOR SELECT TO anon, authenticated
    USING (true);

DROP POLICY IF EXISTS anomalies_insert_own ON public.world_anomalies;
CREATE POLICY anomalies_insert_own
    ON public.world_anomalies FOR INSERT TO authenticated
    WITH CHECK (discovered_by = (SELECT auth.uid()));

DROP POLICY IF EXISTS anomalies_update_own ON public.world_anomalies;
CREATE POLICY anomalies_update_own
    ON public.world_anomalies FOR UPDATE TO authenticated
    USING (discovered_by = (SELECT auth.uid()))
    WITH CHECK (discovered_by = (SELECT auth.uid()));

DROP POLICY IF EXISTS anomalies_delete_own ON public.world_anomalies;
CREATE POLICY anomalies_delete_own
    ON public.world_anomalies FOR DELETE TO authenticated
    USING (discovered_by = (SELECT auth.uid()));

-- ============================================================
-- 11. EXPLICIT DATA API PRIVILEGES
-- ============================================================
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

REVOKE ALL ON TABLE public.players FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.captures FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.world_anomalies FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.players TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.captures TO authenticated;
GRANT SELECT ON TABLE public.world_anomalies TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON TABLE public.world_anomalies TO authenticated;

GRANT ALL ON TABLE public.players TO service_role;
GRANT ALL ON TABLE public.captures TO service_role;
GRANT ALL ON TABLE public.world_anomalies TO service_role;

COMMIT;
