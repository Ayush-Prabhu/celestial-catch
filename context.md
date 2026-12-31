# CONTEXT.md — Project Celestial Catch (Master Architecture & AI Contract)

> **Usage:** Keep this file at your Godot project root (`CONTEXT.md`). Paste it verbatim into **Google AI Studio → System Instructions**, and prepend it to every **Claude**, **ChatGPT**, and **Google Antigravity** prompt so no tool wastes quota asking clarifying questions.

---

## 1. Game Concept & Core Loop
A real-world exploration RPG that turns Earth’s night sky and OpenStreetMap street grids into an alien universe. Players start with only **the Moon** captured.

1. **Scouting (Earth Phase):** AR/sensor sky dome overlaid with real star/planet coordinates. Uncaptured bodies appear as distorted "unidentified signals" with no lore/description. OSM building heights (`building:levels`) occlude low-horizon targets and guide players toward clear `leisure=park` or wide road polygons.
2. **Capturing (2D Physics Phase):** Real-time top-down `RigidBody2D` orbital sandbox using captured bodies:
   - **Gravity Well (Basic):** Bend a target's trajectory into a stable capture orbit.
   - **Eclipse (Special):** Align two captured bodies between the target and the Sun to cast a shadow and weaken velocity/shield.
   - **Orbital Resonance (Special):** Match orbital period (e.g., 2:1) to amplify gravitational tugs and destabilize the target.
3. **Mapping ("Seeing All Faces"):** Real-world GPS walking distance (tracked via OSM) rotates tidally locked or slow-rotating targets in the scanner, or requires multi-night observation.
4. **Planetary Shift (Alien World Phase):** Once fully scanned, the player travels to the captured world. Their local OSM grid reskins via a Compatibility-safe GLSL shader (keeping real-world roads clearly visible for safety — solving the "Locked In" problem). The sky dome shifts via a 3D parallax offset from Earth to the target's coordinates while keeping the **Sun** visible as a persistent **Home Beacon**.

*(Daytime playability: Daytime walks gather energy/telemetry data used at night to decrypt scouted signals.)*

---

## 2. Hard Constraints
- **Budget:** $0 MVP (permanent free tiers only; zero paid APIs, zero rented VMs, zero credit card dependencies).
- **Engine & Renderer:** **Godot 4.x** using the **Compatibility (OpenGL ES 3.0)** renderer. Must run smoothly on a **non-GPU laptop** and mid-range Android devices.
- **Platform:** Android APK first (exported cleanly from Godot IDE; hosted on Itch.io for field testing).
- **Networking:** Stateless **HTTPS REST** only (`HTTPRequest` node). **No WebSockets.**
- **Local Caching:** All fetched OSM/Overpass JSONs and static assets cached under `user://map_cache/` and `user://data_cache/`.

---

## 3. $0 Tech Stack & Client/Server Load Split

| Layer | Service / Tool | Free Limit | Role |
| :--- | :--- | :--- | :--- |
| **Client Engine** | Godot 4 (Compatibility) | Free / Open Source | Sky math (VSOP87/Keplerian), 9,000-star rendering, 2D physics battles, OSM parsing/occlusion, local caching |
| **Static Assets & Catalogs** | **GitHub + Cloudflare Pages** *(replaces R2)* | Free static hosting / unlimited bandwidth | Hosts `stars.json`, `planets.json`, small audio/texture updates (no APK bloat) |
| **Live Backend & Auth** | **Supabase** (PostgreSQL + PostGIS + Edge Functions) | 500 MB DB / 50k MAU | Player auth, captured planets, scan progress, RLS policies, anti-cheat horizon & speed-lock validation |
| **Base Map Tiles** | **OpenFreeMap** (`https://openfreemap.org`) | Unlimited (Fair Use) | Base Z/X/Y vector map tiles (`.pbf`/`.mvt` via parser or CartoDB Dark Matter raster fallback for quick tests) |
| **Occlusion & Parks** | **Overpass API** | Public Fair Use | On-demand JSON queries (200–250m radius) for `highway`, `leisure=park`, `building:levels` |
| **Star Catalog** | **Yale Bright Star Catalog** (~9,000 stars) | Public Domain | Lean RA/Dec/Magnitude/Parallax dataset (~1.5 MB JSON) |

*(Optional later phase: Upstash Redis free tier for expiring world events/rate limiting; MongoDB Atlas M0 only if nested lore outgrows static JSON on Cloudflare Pages.)*

---

## 4. Exact Godot Project Structure
```text
res://
├── project.godot                 # Compatibility renderer, Autoloads registered
├── CONTEXT.md                    # This contract file
├── autoload/
│   ├── GameState.gd              # Global state: current_world_id, captured_bodies, energy, DEBUG_MODE
│   ├── CelestialMath.gd          # RA/Dec + Lat/Lon + UTC -> Az/Alt, Keplerian planets, 3D parallax shift
│   ├── OSMManager.gd             # Overpass QL fetcher, 100m grid snap, WorkerThreadPool parser, user://map_cache/
│   └── SupabaseClient.gd         # REST auth, cloud saves, offline JSON queue under user://save_queue.json
├── scenes/
│   ├── MainSky.tscn              # Primary AR/sensor sky scouting scene + HUD + reticle
│   ├── CaptureBattle.tscn        # 2D top-down orbital/gravity/eclipse physics arena
│   ├── MapOverlay.tscn           # Local OSM map + alien biome reskin + occlusion vector prompt
│   └── SensorTest.tscn           # Day 1 hardware sensor verification scene
├── scripts/
│   ├── StarDome.gd               # MultiMeshInstance3D renderer for stars.json + Home Beacon (Sun)
│   ├── SkyScannerUI.gd           # Reticle alignment check + distorted "Unknown Signal" overlay
│   ├── OcclusionChecker.gd       # Building shadow altitude angle vs. target altitude; returns clear-path vector
│   ├── CaptureBattle.gd          # Arena controller, resonance timer, victory/loss triggers
│   └── CelestialBody2D.gd        # RigidBody2D gravity well, orbital trail, eclipse raycast target
├── shaders/
│   └── alien_biome.gdshader      # Compatibility-safe CanvasItem shader (roads always high-contrast for safety)
├── data/
│   ├── stars.json                # Local fallback copy (latest pulled from Cloudflare Pages)
│   └── planets.json              # Moon, Mars, Venus, Jupiter, Saturn, Alpha Centauri configs
└── assets/
    └── audio/                    # jsfxr .wav files: ping, gravity_hum, eclipse_lock, capture_success, ui_click
```

---

## 5. Autoloads & Signal Contracts
### `GameState` (`res://autoload/GameState.gd`)
- **Constants/Exports:** `const DEBUG_MODE: bool = true` (toggle false for Android release builds).
- **Vars:** `current_world_id: String = "earth"`, `captured_bodies: Dictionary = {"moon": {"faces_scanned": 1.0, "total_faces": 1.0}}`, `energy: int = 0`.
- **Signals:**
  - `signal world_shifted(new_world_id: String)`
  - `signal body_captured(body_id: String)`
  - `signal face_scan_updated(body_id: String, progress: float)`

### `CelestialMath` (`res://autoload/CelestialMath.gd`)
- **Methods:**
  - `func ra_dec_to_alt_az(ra_deg: float, dec_deg: float, lat_deg: float, lon_deg: float, unix_utc: float) -> Vector2` *(returns `Vector2(azimuth_deg, altitude_deg)`)*
  - `func get_planet_ra_dec(body_id: String, unix_utc: float) -> Vector2`
  - `func shift_star_catalog(stars: Array, target_ra_deg: float, target_dec_deg: float, target_dist_ly: float) -> Array`
  - `func get_home_beacon_alt_az(target_id: String, lat_deg: float, lon_deg: float, unix_utc: float) -> Vector2`

### `OSMManager` (`res://autoload/OSMManager.gd`)
- **Methods:**
  - `func get_grid_key(lat: float, lon: float) -> String` *(snaps to ~100m grid cell: `lat * 1000` rounded)*
  - `func request_zone_data(lat: float, lon: float) -> void` *(checks `user://map_cache/{grid_key}.json` first; parses on `WorkerThreadPool`)*
- **Signals:**
  - `signal osm_zone_ready(grid_key: String, parsed_data: Dictionary)`
  - `signal osm_request_failed(error_msg: String)`

### `SupabaseClient` (`res://autoload/SupabaseClient.gd`)
- **Methods:**
  - `func submit_capture(body_id: String, lat: float, lon: float, unix_utc: float) -> void` *(queues locally in `user://save_queue.json` if offline)*
  - `func flush_offline_queue() -> void`
  - `func sync_player_save() -> void`
- **Signals:**
  - `signal save_synced(success: bool)`
  - `signal capture_verified(body_id: String, approved: bool)`

---

## 6. Data Schemas
### `stars.json` (lean array of objects, ~1.5 MB max)
```json
[
  { "id": 1, "name": "Sirius", "ra": 101.287, "dec": -16.716, "mag": -1.46, "dist_ly": 8.6, "bv": 0.00 }
]
```

### `planets.json`
```json
{
  "mars": {
    "display_name": "Mars",
    "type": "planet",
    "mass_earth": 0.107,
    "gravity_g": 0.38,
    "orbital_period_days": 686.98,
    "walk_meters_per_face": 250,
    "faces_required": 4,
    "unlock_lore": "...",
    "biome_palette": {
      "ground": "#8f3f2a",
      "road_safe": "#f4d3a1",
      "water": "#3b231d",
      "park": "#b85c38",
      "building": "#5c2a1e"
    }
  }
}
```

### `parsed_data` from `OSMManager`
```json
{
  "buildings": [{ "id": 123, "height_m": 12.0, "center": [13.34, 74.74], "polygon": [] }],
  "parks": [{ "id": 456, "name": "Local Park", "center": [13.341, 74.742], "polygon": [] }],
  "roads": [{ "id": 789, "highway": "primary", "points": [] }]
}
```

---

## 7. Non-Negotiable Coding Rules
1. Use **typed GDScript 4** (`float`, `Vector2`, `Dictionary`, `Array[Dictionary]`).
2. Expose tunable values (gravity strength, reticle lock angle, shader colors, cache TTL) via **`@export`** so they can be tweaked live in the Godot IDE Inspector.
3. Never parse large JSON files or compute full 9,000-star shifts on the main thread — use **`WorkerThreadPool.add_task()`** and `call_deferred()` for scene updates.
4. Keep shaders **OpenGL ES 3.0 / Compatibility-safe** (no compute shaders, no Vulkan-only features). Always keep real-world road lines high-contrast in alien biomes for pedestrian safety.
5. Do **not** hardcode API keys or Supabase URLs directly inside committed scripts; read them from `res://config.cfg` (gitignored) or environment placeholders.
6. Every script that reads mobile sensors (`Input.get_gyroscope()`, `get_magnetometer()`, `get_accelerometer()`) must include a keyboard/mouse fallback controlled by `GameState.DEBUG_MODE`.
