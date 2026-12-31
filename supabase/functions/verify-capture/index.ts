import { createClient } from "npm:@supabase/supabase-js@2";

// ============================================================
// CONFIGURATION
// ============================================================

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";

const MAX_SPEED_KMH = 150.0;
const MAX_CLOCK_SKEW_SECONDS = 86400.0; // 24-hour offline-walk flush window
const MAX_FUTURE_SKEW_SECONDS = 120.0; // Tight future-time rejection
const HORIZON_MIN_ALTITUDE_DEG = -2.0;

const EARTH_RADIUS_KM = 6371.0088;
const J2000_JD = 2451545.0;

const SUPPORTED_BODIES = [
  "moon",
  "venus",
  "mars",
  "jupiter",
  "saturn",
] as const;

type BodyId = typeof SUPPORTED_BODIES[number];

type PlayerRecord = {
  id: string;
  last_lat: number | null;
  last_lon: number | null;
  last_action_at: string | null;
};

type Vec3 = {
  x: number;
  y: number;
  z: number;
};

type OrbitalElements = {
  a: number;
  a_rate: number;
  e: number;
  e_rate: number;
  i: number;
  i_rate: number;
  L: number;
  L_rate: number;
  peri: number;
  peri_rate: number;
  node: number;
  node_rate: number;
};

// ============================================================
// CORS
// ============================================================

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(
  data: Record<string, unknown>,
  status = 200,
): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": "application/json",
    },
  });
}

function reject(reason: string, status = 400): Response {
  return jsonResponse({
    approved: false,
    reason,
  }, status);
}

// ============================================================
// SUPABASE CLIENT
// ============================================================

function getPublishableKey(): string {
  // Current Supabase Edge Function environment.
  const keysJson = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");

  if (keysJson) {
    try {
      const keys = JSON.parse(keysJson);
      const key = keys.default ?? Object.values(keys)[0];

      if (typeof key === "string" && key.length > 0) {
        return key;
      }
    } catch {
      // Try compatibility environment variables below.
    }
  }

  return (
    Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ??
    Deno.env.get("SUPABASE_ANON_KEY") ??
    ""
  );
}

function createAuthenticatedClient(authHeader: string) {
  const publishableKey = getPublishableKey();

  if (!SUPABASE_URL || !publishableKey) {
    throw new Error("Missing Supabase configuration");
  }

  return createClient(SUPABASE_URL, publishableKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
      detectSessionInUrl: false,
    },
    global: {
      headers: {
        Authorization: authHeader,
      },
    },
  });
}

// ============================================================
// MATHEMATICAL HELPERS
// ============================================================

function toRad(deg: number): number {
  return deg * Math.PI / 180.0;
}

function toDeg(rad: number): number {
  return rad * 180.0 / Math.PI;
}

function normalizeDeg(deg: number): number {
  return ((deg % 360.0) + 360.0) % 360.0;
}

function wrap180(deg: number): number {
  return normalizeDeg(deg + 180.0) - 180.0;
}

function clamp(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, value));
}

// ============================================================
// HAVERSINE DISTANCE
// ============================================================

function haversineKm(
  lat1: number,
  lon1: number,
  lat2: number,
  lon2: number,
): number {
  const phi1 = toRad(lat1);
  const phi2 = toRad(lat2);

  const dPhi = toRad(lat2 - lat1);
  const dLambda = toRad(wrap180(lon2 - lon1));

  const a =
    Math.sin(dPhi / 2) ** 2 +
    Math.cos(phi1) *
    Math.cos(phi2) *
    Math.sin(dLambda / 2) ** 2;

  const safeA = clamp(a, 0.0, 1.0);

  return 2.0 * EARTH_RADIUS_KM *
    Math.atan2(
      Math.sqrt(safeA),
      Math.sqrt(1.0 - safeA),
    );
}

// ============================================================
// JULIAN DATE AND SIDEREAL TIME
// ============================================================

function unixToJulianDate(unixUtc: number): number {
  return unixUtc / 86400.0 + 2440587.5;
}

function getGmstDeg(jd: number): number {
  const T = (jd - J2000_JD) / 36525.0;

  const gmst =
    280.46061837 +
    360.98564736629 * (jd - J2000_JD) +
    0.000387933 * T * T -
    T * T * T / 38710000.0;

  return normalizeDeg(gmst);
}

// ============================================================
// JPL APPROXIMATE ORBITAL ELEMENTS
//
// Format: J2000 values + rates per Julian century.
//
// Reference:
// https://ssd.jpl.nasa.gov/planets/approx_pos.html
//
// Validity of this table: approximately 1800-2050.
// ============================================================

const ELEMENTS: Record<string, OrbitalElements> = {
  earth: {
    a: 1.00000261,
    a_rate: 0.00000562,
    e: 0.01671123,
    e_rate: -0.00004392,
    i: -0.00001531,
    i_rate: -0.01294668,
    L: 100.46457166,
    L_rate: 35999.37244981,
    peri: 102.93768193,
    peri_rate: 0.32327364,
    node: 0.0,
    node_rate: 0.0,
  },

  venus: {
    a: 0.72333566,
    a_rate: 0.00000390,
    e: 0.00677672,
    e_rate: -0.00004107,
    i: 3.39467605,
    i_rate: -0.00078890,
    L: 181.97909950,
    L_rate: 58517.81538729,
    peri: 131.60246718,
    peri_rate: 0.00268329,
    node: 76.67984255,
    node_rate: -0.27769418,
  },

  mars: {
    a: 1.52371034,
    a_rate: 0.00001847,
    e: 0.09339410,
    e_rate: 0.00007882,
    i: 1.84969142,
    i_rate: -0.00813131,
    L: -4.55343205,
    L_rate: 19140.30268499,
    peri: -23.94362959,
    peri_rate: 0.44441088,
    node: 49.55953891,
    node_rate: -0.29257343,
  },

  jupiter: {
    a: 5.20288700,
    a_rate: -0.00011607,
    e: 0.04838624,
    e_rate: -0.00013253,
    i: 1.30439695,
    i_rate: -0.00183714,
    L: 34.39644051,
    L_rate: 3034.74612775,
    peri: 14.72847983,
    peri_rate: 0.21252668,
    node: 100.47390909,
    node_rate: 0.20469106,
  },

  saturn: {
    a: 9.53667594,
    a_rate: -0.00125060,
    e: 0.05386179,
    e_rate: -0.00050991,
    i: 2.48599187,
    i_rate: 0.00193609,
    L: 49.95424423,
    L_rate: 1222.49362201,
    peri: 92.59887831,
    peri_rate: -0.41897216,
    node: 113.66242448,
    node_rate: -0.28867794,
  },
};

// ============================================================
// KEPLER EQUATION
//
// M = E - e * sin(E)
// Newton iteration.
// ============================================================

function solveKepler(M: number, eccentricity: number): number {
  let E = M + eccentricity * Math.sin(M);

  for (let i = 0; i < 12; i++) {
    const delta =
      (E - eccentricity * Math.sin(E) - M) /
      (1.0 - eccentricity * Math.cos(E));

    E -= delta;

    if (Math.abs(delta) < 1e-12) {
      break;
    }
  }

  return E;
}

// ============================================================
// HELIOCENTRIC PLANET POSITION
//
// Returns ecliptic J2000 coordinates in AU.
// ============================================================

function getHeliocentricPosition(
  elements: OrbitalElements,
  jd: number,
): Vec3 {
  const T = (jd - J2000_JD) / 36525.0;

  const a = elements.a + elements.a_rate * T;

  const e = elements.e + elements.e_rate * T;

  const inclination = toRad(
    elements.i + elements.i_rate * T,
  );

  const L = normalizeDeg(
    elements.L + elements.L_rate * T,
  );

  const peri = normalizeDeg(
    elements.peri + elements.peri_rate * T,
  );

  const node = normalizeDeg(
    elements.node + elements.node_rate * T,
  );

  const omega = peri - node;

  const M = toRad(wrap180(L - peri));

  const E = solveKepler(M, e);

  // Coordinates in orbital plane.
  const xp = a * (Math.cos(E) - e);

  const yp = a * Math.sqrt(1.0 - e * e) * Math.sin(E);

  // Rotate orbital plane into J2000 ecliptic coordinates.
  const w = toRad(omega);
  const O = toRad(node);
  const I = inclination;

  const cW = Math.cos(w);
  const sW = Math.sin(w);
  const cO = Math.cos(O);
  const sO = Math.sin(O);
  const cI = Math.cos(I);
  const sI = Math.sin(I);

  return {
    x:
      (cW * cO - sW * sO * cI) * xp +
      (-sW * cO - cW * sO * cI) * yp,

    y:
      (cW * sO + sW * cO * cI) * xp +
      (-sW * sO + cW * cO * cI) * yp,

    z:
      sW * sI * xp +
      cW * sI * yp,
  };
}

// ============================================================
// J2000 EQUATORIAL CONVERSION
// ============================================================

function eclipticToEquatorialJ2000(v: Vec3): Vec3 {
  const epsilon = toRad(23.43928);

  return {
    x: v.x,
    y: v.y * Math.cos(epsilon) - v.z * Math.sin(epsilon),
    z: v.y * Math.sin(epsilon) + v.z * Math.cos(epsilon),
  };
}

function vectorToRaDec(v: Vec3): { ra: number; dec: number } {
  const ra = normalizeDeg(toDeg(Math.atan2(v.y, v.x)));

  const dec = toDeg(
    Math.atan2(
      v.z,
      Math.sqrt(v.x * v.x + v.y * v.y),
    ),
  );

  return { ra, dec };
}

// ============================================================
// PRECESSION: J2000 -> MEAN EQUATOR OF DATE
//
// IAU 1976 approximation.
// ============================================================

function precessJ2000ToDate(
  raDeg: number,
  decDeg: number,
  jd: number,
): { ra: number; dec: number } {
  const T = (jd - J2000_JD) / 36525.0;

  const zeta = toRad(
    (2306.2181 * T +
      0.30188 * T * T +
      0.017998 * T * T * T) / 3600.0,
  );

  const z = toRad(
    (2306.2181 * T +
      1.09468 * T * T +
      0.018203 * T * T * T) / 3600.0,
  );

  const theta = toRad(
    (2004.3109 * T -
      0.42665 * T * T -
      0.041833 * T * T * T) / 3600.0,
  );

  const ra = toRad(raDeg);
  const dec = toRad(decDeg);

  const A = Math.cos(dec) * Math.sin(ra + zeta);

  const B =
    Math.cos(theta) * Math.cos(dec) *
      Math.cos(ra + zeta) -
    Math.sin(theta) * Math.sin(dec);

  const C =
    Math.sin(theta) * Math.cos(dec) *
      Math.cos(ra + zeta) +
    Math.cos(theta) * Math.sin(dec);

  return {
    ra: normalizeDeg(toDeg(Math.atan2(A, B)) + toDeg(z)),
    dec: toDeg(Math.asin(clamp(C, -1, 1))),
  };
}

// ============================================================
// EQUATORIAL COORDINATES -> LOCAL ALTITUDE
// ============================================================

function calculateAltitude(
  raDeg: number,
  decDeg: number,
  latDeg: number,
  lonDeg: number,
  jd: number,
): number {
  const gmst = getGmstDeg(jd);

  const localSiderealTime = normalizeDeg(gmst + lonDeg);

  const hourAngle = toRad(
    wrap180(localSiderealTime - raDeg),
  );

  const lat = toRad(latDeg);
  const dec = toRad(decDeg);

  const sinAltitude =
    Math.sin(lat) * Math.sin(dec) +
    Math.cos(lat) * Math.cos(dec) * Math.cos(hourAngle);

  return toDeg(
    Math.asin(clamp(sinAltitude, -1.0, 1.0)),
  );
}

// ============================================================
// MOON POSITION
//
// Schlyter-style lunar orbital elements plus leading
// periodic longitude and latitude perturbations.
//
// Lunar position is corrected for observer parallax.
// ============================================================

function calculateMoonAltitude(
  jd: number,
  latDeg: number,
  lonDeg: number,
): number {
  const d = jd - 2451543.5;

  // Lunar orbital elements.
  const N = toRad(normalizeDeg(
    125.1228 - 0.0529538083 * d,
  ));

  const inclination = toRad(5.1454);

  const w = toRad(normalizeDeg(
    318.0634 + 0.1643573223 * d,
  ));

  const a = 60.2666; // Earth equatorial radii.

  const e = 0.054900;

  const Mdeg = normalizeDeg(
    115.3654 + 13.0649929509 * d,
  );

  const M = toRad(Mdeg);

  const E = solveKepler(M, e);

  const xp = a * (Math.cos(E) - e);

  const yp = a * Math.sqrt(1.0 - e * e) * Math.sin(E);

  const u = w + Math.atan2(yp, xp);

  const r = Math.sqrt(xp * xp + yp * yp);

  // Position in geocentric ecliptic coordinates.
  const x =
    r * (
      Math.cos(N) * Math.cos(u) -
      Math.sin(N) * Math.sin(u) * Math.cos(inclination)
    );

  const y =
    r * (
      Math.sin(N) * Math.cos(u) +
      Math.cos(N) * Math.sin(u) * Math.cos(inclination)
    );

  const z = r * Math.sin(u) * Math.sin(inclination);

  // Initial ecliptic longitude and latitude.
  let longitude = Math.atan2(y, x);

  let latitude = Math.asin(clamp(z / r, -1.0, 1.0));

  // Solar mean anomaly and longitude.
  const Ms = toRad(normalizeDeg(
    356.0470 + 0.9856002585 * d,
  ));

  const ws = toRad(normalizeDeg(
    282.9404 + 4.70935e-5 * d,
  ));

  const Ls = Ms + ws;

  // Mean lunar longitude.
  const Lm = N + w + M;

  // Mean elongation and argument of latitude.
  const D = Lm - Ls;

  const F = Lm - N;

  // Leading lunar longitude perturbations (degrees).
  const longitudeCorrection =
    -1.274 * Math.sin(M - 2.0 * D) +
    0.658 * Math.sin(2.0 * D) -
    0.186 * Math.sin(Ms) -
    0.059 * Math.sin(2.0 * M - 2.0 * D) -
    0.057 * Math.sin(M - 2.0 * D + Ms) +
    0.053 * Math.sin(M + 2.0 * D) +
    0.046 * Math.sin(2.0 * D - Ms) +
    0.041 * Math.sin(M - Ms) -
    0.035 * Math.sin(D) -
    0.031 * Math.sin(M + Ms) -
    0.015 * Math.sin(2.0 * F - 2.0 * D) +
    0.011 * Math.sin(M - 4.0 * D);

  // Leading lunar latitude perturbations (degrees).
  const latitudeCorrection =
    -0.173 * Math.sin(F - 2.0 * D) -
    0.055 * Math.sin(M - F - 2.0 * D) -
    0.046 * Math.sin(M + F - 2.0 * D) +
    0.033 * Math.sin(F + 2.0 * D) +
    0.017 * Math.sin(2.0 * M + F);

  longitude += toRad(longitudeCorrection);
  latitude += toRad(latitudeCorrection);

  // Convert corrected lunar coordinates into equatorial
  // coordinates of date, still in Earth radii.
  const epsilon = toRad(23.4393 - 3.563e-7 * d);

  const cosLat = Math.cos(latitude);

  const moonX = r * cosLat * Math.cos(longitude);

  const moonY =
    r * (
      cosLat * Math.sin(longitude) * Math.cos(epsilon) -
      Math.sin(latitude) * Math.sin(epsilon)
    );

  const moonZ =
    r * (
      cosLat * Math.sin(longitude) * Math.sin(epsilon) +
      Math.sin(latitude) * Math.cos(epsilon)
    );

  // Local sidereal angle.
  const localSidereal = toRad(
    normalizeDeg(getGmstDeg(jd) + lonDeg),
  );

  // Approximate observer position in Earth radii.
  // Spherical Earth approximation.
  const phi = toRad(latDeg);

  const observerX = Math.cos(phi) * Math.cos(localSidereal);
  const observerY = Math.cos(phi) * Math.sin(localSidereal);
  const observerZ = Math.sin(phi);

  // Topocentric Moon vector.
  const topX = moonX - observerX;
  const topY = moonY - observerY;
  const topZ = moonZ - observerZ;

  const magnitude = Math.sqrt(
    topX * topX +
    topY * topY +
    topZ * topZ,
  );

  // Local up vector in equatorial coordinates.
  const upX = Math.cos(phi) * Math.cos(localSidereal);
  const upY = Math.cos(phi) * Math.sin(localSidereal);
  const upZ = Math.sin(phi);

  const sinAltitude =
    (topX * upX + topY * upY + topZ * upZ) /
    magnitude;

  return toDeg(
    Math.asin(clamp(sinAltitude, -1.0, 1.0)),
  );
}

// ============================================================
// BODY ALTITUDE DISPATCH
// ============================================================

function getBodyAltitude(
  bodyId: BodyId,
  unixUtc: number,
  lat: number,
  lon: number,
): number {
  const jd = unixToJulianDate(unixUtc);

  if (bodyId === "moon") {
    return calculateMoonAltitude(jd, lat, lon);
  }

  const targetElements = ELEMENTS[bodyId];

  const earthElements = ELEMENTS.earth;

  if (!targetElements || !earthElements) {
    throw new Error("Missing orbital elements");
  }

  // Geocentric position = target heliocentric position
  // minus Earth's heliocentric position.
  const target = getHeliocentricPosition(targetElements, jd);

  // JPL Earth-Moon barycentre approximation is used
  // for Earth's heliocentric position.
  const earth = getHeliocentricPosition(earthElements, jd);

  const geocentricEcliptic: Vec3 = {
    x: target.x - earth.x,
    y: target.y - earth.y,
    z: target.z - earth.z,
  };

  // Convert to J2000 equatorial coordinates.
  const equatorial = eclipticToEquatorialJ2000(
    geocentricEcliptic,
  );

  const j2000 = vectorToRaDec(equatorial);

  // Precess to the observation date.
  const apparentFrame = precessJ2000ToDate(
    j2000.ra,
    j2000.dec,
    jd,
  );

  return calculateAltitude(
    apparentFrame.ra,
    apparentFrame.dec,
    lat,
    lon,
    jd,
  );
}

// ============================================================
// REQUEST VALIDATION
// ============================================================

function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

function isSupportedBody(bodyId: string): bodyId is BodyId {
  return SUPPORTED_BODIES.includes(bodyId as BodyId);
}

// ============================================================
// MAIN EDGE FUNCTION
// ============================================================

Deno.serve(async (req: Request): Promise<Response> => {
  // Handle CORS preflight.
  if (req.method === "OPTIONS") {
    return new Response("ok", {
      headers: CORS_HEADERS,
    });
  }

  if (req.method !== "POST") {
    return reject("Only POST requests are supported", 405);
  }

  // ----------------------------------------------------------
  // 1. AUTHENTICATION
  // ----------------------------------------------------------

  const authHeader = req.headers.get("Authorization");

  const match = authHeader?.match(/^Bearer\s+(.+)$/i);

  if (!match) {
    return reject("Missing or invalid Authorization header", 401);
  }

  const token = match[1].trim();

  if (!token) {
    return reject("Missing user JWT", 401);
  }

  let supabase;

  try {
    supabase = createAuthenticatedClient(authHeader!);
  } catch (error) {
    console.error("Supabase configuration error:", error);

    return reject("Server configuration error", 500);
  }

  // Verify JWT against Supabase Auth.
  const {
    data: authData,
    error: authError,
  } = await supabase.auth.getUser(token);

  if (authError || !authData.user) {
    return reject("Invalid or expired authentication token", 401);
  }

  const playerId = authData.user.id;

  // ----------------------------------------------------------
  // 2. PARSE REQUEST BODY
  // ----------------------------------------------------------

  let payload: Record<string, unknown>;

  try {
    const parsed = await req.json();

    if (
      typeof parsed !== "object" ||
      parsed === null ||
      Array.isArray(parsed)
    ) {
      return reject("Request body must be a JSON object");
    }

    payload = parsed as Record<string, unknown>;
  } catch {
    return reject("Invalid JSON request body");
  }

  const rawBodyId = payload.body_id;

  if (
    typeof rawBodyId !== "string" ||
    rawBodyId.trim().length === 0 ||
    rawBodyId.length > 64
  ) {
    return reject("Invalid body_id");
  }

  const bodyId = rawBodyId.trim().toLowerCase();

  if (!isSupportedBody(bodyId)) {
    return reject(
      "Unsupported celestial body. Supported: " +
      SUPPORTED_BODIES.join(", "),
    );
  }

  const lat = payload.lat;
  const lon = payload.lon;
  const unixUtc = payload.unix_utc;

  if (
    !isFiniteNumber(lat) ||
    !isFiniteNumber(lon) ||
    !isFiniteNumber(unixUtc)
  ) {
    return reject(
      "lat, lon and unix_utc must be finite numbers",
    );
  }

  if (lat < -90 || lat > 90) {
    return reject("Latitude must be between -90 and 90");
  }

  if (lon < -180 || lon > 180) {
    return reject("Longitude must be between -180 and 180");
  }

  // Unix timestamps are seconds, not milliseconds.
  const requestDate = new Date(unixUtc * 1000);

  if (!Number.isFinite(requestDate.getTime())) {
    return reject("Invalid unix_utc timestamp");
  }

  // The supported planetary-element model is valid
  // approximately between 1800 and 2050.
  const year = requestDate.getUTCFullYear();

  if (year < 1800 || year > 2050) {
    return reject(
      "Ephemeris supports dates from 1800 through 2050",
    );
  }

  // ----------------------------------------------------------
  // 3. SERVER TIME / REPLAY SANITY CHECK
  // ----------------------------------------------------------

  const serverNowMs = Date.now();

  const requestTimeSeconds = unixUtc;

  const serverTimeSeconds = serverNowMs / 1000.0;

  if (requestTimeSeconds > serverTimeSeconds + MAX_FUTURE_SKEW_SECONDS) {
    return reject(
      "Client timestamp is in the future",
    );
  }

  if (serverTimeSeconds - requestTimeSeconds > MAX_CLOCK_SKEW_SECONDS) {
    return reject(
      "Client timestamp exceeds the 24-hour offline window",
    );
  }

  // ----------------------------------------------------------
  // 4. LOAD PLAYER HISTORY
  // ----------------------------------------------------------

  const {
    data: player,
    error: playerError,
  } = await supabase
    .from("players")
    .select("id,last_lat,last_lon,last_action_at")
    .eq("id", playerId)
    .maybeSingle();

  if (playerError) {
    console.error("Player query failed:", playerError);

    return reject("Unable to retrieve player profile", 500);
  }

  if (!player) {
    return reject(
      "Player profile not found. Complete signup first.",
      409,
    );
  }

  const previous = player as PlayerRecord;

  // ----------------------------------------------------------
  // 5. HORIZON CHECK
  // ----------------------------------------------------------

  let altitudeDeg: number;

  try {
    altitudeDeg = getBodyAltitude(
      bodyId,
      unixUtc,
      lat,
      lon,
    );
  } catch (error) {
    console.error("Ephemeris calculation failed:", error);

    return reject("Unable to calculate celestial position", 500);
  }

  if (!Number.isFinite(altitudeDeg)) {
    return reject("Invalid calculated celestial altitude", 500);
  }

  // Reject targets below the permitted horizon.
  if (altitudeDeg < HORIZON_MIN_ALTITUDE_DEG) {
    return reject(
      `Body is below the permitted horizon ` +
      `(${altitudeDeg.toFixed(2)} degrees)`,
    );
  }

  // ----------------------------------------------------------
  // 6. SPEED-LOCK CHECK
  // ----------------------------------------------------------

  const hasPreviousPosition =
    previous.last_lat !== null &&
    previous.last_lon !== null;

  if (hasPreviousPosition) {
    if (
      !isFiniteNumber(previous.last_lat) ||
      !isFiniteNumber(previous.last_lon) ||
      !previous.last_action_at
    ) {
      console.error("Inconsistent player location history");

      return reject("Player location history is inconsistent", 500);
    }

    const previousActionMs = Date.parse(
      previous.last_action_at,
    );

    if (!Number.isFinite(previousActionMs)) {
      return reject("Invalid stored player action timestamp", 500);
    }

    // Use validated client capture timestamp so back-to-back offline flushes
    // do not trigger false speed-lock violations.
    const previousActionSeconds = previousActionMs / 1000.0;
    const elapsedSeconds = requestTimeSeconds - previousActionSeconds;

    if (elapsedSeconds <= 0) {
      return reject("Non-monotonic player action time");
    }

    const distanceKm = haversineKm(
      previous.last_lat,
      previous.last_lon,
      lat,
      lon,
    );

    const elapsedHours = elapsedSeconds / 3600.0;

    const speedKmh = distanceKm / elapsedHours;

    if (speedKmh > MAX_SPEED_KMH) {
      return reject(
        `Speed-lock violation: implied travel speed ` +
        `${speedKmh.toFixed(1)} km/h exceeds ` +
        `${MAX_SPEED_KMH} km/h`,
      );
    }
  }

  // ----------------------------------------------------------
  // 7. COMMIT VERIFIED CAPTURE ATOMICALLY
  // ----------------------------------------------------------

  const actionAt = new Date(requestTimeSeconds * 1000).toISOString();

  const {
    error: commitError,
  } = await supabase.rpc("commit_verified_capture", {
    p_body_id: bodyId,
    p_lat: lat,
    p_lon: lon,
    p_action_at: actionAt,
  });

  if (commitError) {
    console.error("Capture transaction failed:", commitError);

    return reject("Unable to commit verified capture", 500);
  }

  // ----------------------------------------------------------
  // 8. SUCCESS
  // ----------------------------------------------------------

  return jsonResponse({
    approved: true,
    body_id: bodyId,
    altitude_deg: Number(altitudeDeg.toFixed(3)),
  });
});
