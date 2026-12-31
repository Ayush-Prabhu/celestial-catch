extends Node

signal star_catalog_shifted(target_id: String, shifted_stars: Array, home_beacon_ra_dec: Vector2)

const MAG_FACTOR: float = 2.171472409516259
const SUN_ABS_MAG: float = 4.83
const TEN_PARSECS_LY: float = 32.61563777167433
const SELF_STAR_EPS_LY: float = 0.0001
const SOLAR_SYSTEM_CUTOFF_LY: float = 0.001
const DEFAULT_FALLBACK_DIST_LY: float = 1000.0

var _active_shift_tasks: Array[int] = []

@export var debug_key_speed_deg: float = 60.0
@export var debug_mouse_sensitivity: float = 0.25

const SOLAR_SYSTEM_ELEMENTS: Dictionary = {
	"mercury": {
		"a": 0.38709927, "a_rate": 0.00000037,
		"e": 0.20563593, "e_rate": 0.00001906,
		"i": 7.00497902, "i_rate": -0.00594749,
		"L": 252.25032350, "L_rate": 149472.67411175,
		"long_peri": 77.45779628, "long_peri_rate": 0.16047689,
		"long_node": 48.33076593, "long_node_rate": -0.12534081,
	},
	"venus": {
		"a": 0.72333566, "a_rate": 0.00000390,
		"e": 0.00677672, "e_rate": -0.00004107,
		"i": 3.39467605, "i_rate": -0.00078890,
		"L": 181.97909950, "L_rate": 58517.81538729,
		"long_peri": 131.60246718, "long_peri_rate": 0.00268329,
		"long_node": 76.67984255, "long_node_rate": -0.27769418,
	},
	"earth": {
		"a": 1.00000261, "a_rate": 0.00000562,
		"e": 0.01671123, "e_rate": -0.00004392,
		"i": -0.00001531, "i_rate": -0.01294668,
		"L": 100.46457166, "L_rate": 35999.37244981,
		"long_peri": 102.93768193, "long_peri_rate": 0.32327364,
		"long_node": 0.0, "long_node_rate": 0.0,
	},
	"mars": {
		"a": 1.52371034, "a_rate": 0.00001847,
		"e": 0.09339410, "e_rate": 0.00007882,
		"i": 1.84969142, "i_rate": -0.00813131,
		"L": -4.55343205, "L_rate": 19140.30268499,
		"long_peri": -23.94362959, "long_peri_rate": 0.44441088,
		"long_node": 49.55953891, "long_node_rate": -0.29257343,
	},
	"jupiter": {
		"a": 5.20288700, "a_rate": -0.00011607,
		"e": 0.04838624, "e_rate": -0.00013253,
		"i": 1.30439695, "i_rate": -0.00183714,
		"L": 34.39644051, "L_rate": 3034.74612775,
		"long_peri": 14.72847983, "long_peri_rate": 0.21252668,
		"long_node": 100.47390909, "long_node_rate": 0.20469106,
	},
	"saturn": {
		"a": 9.53667594, "a_rate": -0.00125060,
		"e": 0.05386179, "e_rate": -0.00050991,
		"i": 2.48599187, "i_rate": 0.00193609,
		"L": 49.95424423, "L_rate": 1222.49362201,
		"long_peri": 92.59887831, "long_peri_rate": -0.41897216,
		"long_node": 113.66242448, "long_node_rate": -0.28867794,
	},
}

var _last_mouse_pos: Vector2 = Vector2.ZERO
var _mouse_dragging: bool = false


func _ready() -> void:
	if GameState.DEBUG_MODE:
		run_sanity_test()


func _input(event: InputEvent) -> void:
	if not GameState.DEBUG_MODE:
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_mouse_dragging = mb.pressed
			_last_mouse_pos = mb.position


func _get_time_terms(unix_utc: float) -> Dictionary:
	var jd: float = unix_utc / 86400.0 + 2440587.5
	var d: float = jd - 2451545.0
	var t: float = d / 36525.0
	var gmst_deg: float = fposmod(
		280.46061837 + 360.98564736629 * d + 0.000387933 * t * t - (t * t * t) / 38710000.0,
		360.0
	)
	var eps_deg: float = 23.4392911 - 0.0130042 * t - 0.00000016 * t * t
	return {
		"jd": jd,
		"d": d,
		"t": t,
		"gmst_deg": gmst_deg,
		"eps_deg": eps_deg,
	}


func ra_dec_to_alt_az(
	ra_deg: float,
	dec_deg: float,
	lat_deg: float,
	lon_deg: float,
	unix_utc: float
) -> Vector2:
	var time_terms: Dictionary = _get_time_terms(unix_utc)
	var lst_deg: float = fposmod(float(time_terms["gmst_deg"]) + lon_deg, 360.0)
	var ha_deg: float = fposmod(lst_deg - ra_deg + 180.0, 360.0) - 180.0

	var ha: float = deg_to_rad(ha_deg)
	var dec: float = deg_to_rad(dec_deg)
	var lat: float = deg_to_rad(lat_deg)

	var sin_alt: float = sin(dec) * sin(lat) + cos(dec) * cos(lat) * cos(ha)
	var alt_deg: float = rad_to_deg(asin(clampf(sin_alt, -1.0, 1.0)))

	var az_x: float = sin(dec) * cos(lat) - cos(dec) * sin(lat) * cos(ha)
	var az_y: float = -cos(dec) * sin(ha)
	var az_deg: float = fposmod(rad_to_deg(atan2(az_y, az_x)), 360.0)

	return Vector2(az_deg, alt_deg)


func get_planet_ra_dec(body_id: String, unix_utc: float) -> Vector2:
	var id: String = body_id.to_lower()
	var time_terms: Dictionary = _get_time_terms(unix_utc)
	var d: float = float(time_terms["d"])
	var t: float = float(time_terms["t"])
	var eps_deg: float = float(time_terms["eps_deg"])

	if id == "sun":
		return _get_sun_ra_dec_of_date(t, eps_deg)

	if id == "moon":
		return _get_moon_ra_dec(d, t, eps_deg)

	if not SOLAR_SYSTEM_ELEMENTS.has(id):
		return Vector2.ZERO

	var earth_xyz: Vector3 = _kepler_to_ecliptic_xyz(SOLAR_SYSTEM_ELEMENTS["earth"], t)
	var target_xyz: Vector3 = _kepler_to_ecliptic_xyz(SOLAR_SYSTEM_ELEMENTS[id], t)
	var geo_xyz: Vector3 = target_xyz - earth_xyz
	geo_xyz = _precess_ecliptic_j2000_to_date(geo_xyz, t)
	return _ecliptic_xyz_to_ra_dec(geo_xyz, eps_deg)


func _exit_tree() -> void:
	for tid: int in _active_shift_tasks:
		if not WorkerThreadPool.is_task_completed(tid):
			WorkerThreadPool.wait_for_task_completion(tid)
	_active_shift_tasks.clear()


func equatorial_to_cartesian_ly(ra_deg: float, dec_deg: float, dist_ly: float) -> Vector3:
	var ra: float = deg_to_rad(ra_deg)
	var dec: float = deg_to_rad(dec_deg)
	var cos_dec: float = cos(dec)
	return Vector3(
		dist_ly * cos_dec * cos(ra),
		dist_ly * cos_dec * sin(ra),
		dist_ly * sin(dec)
	)


func get_home_beacon_ra_dec(
	target_ra_deg: float,
	target_dec_deg: float,
	target_dist_ly: float = 4.37
) -> Dictionary:
	var inv_ra: float = fposmod(target_ra_deg + 180.0, 360.0)
	var inv_dec: float = -target_dec_deg
	var d_ly: float = maxf(target_dist_ly, SELF_STAR_EPS_LY)
	var apparent_mag: float = SUN_ABS_MAG + MAG_FACTOR * log(d_ly / TEN_PARSECS_LY)
	return {
		"ra": inv_ra,
		"dec": inv_dec,
		"dist_ly": d_ly,
		"mag": apparent_mag,
	}


func get_home_beacon_alt_az(
	target_id: String,
	lat_deg: float,
	lon_deg: float,
	unix_utc: float
) -> Vector2:
	if target_id == "earth":
		return Vector2(0.0, -90.0)
	var ra_dec: Vector2
	var star_meta: Dictionary = _lookup_star_system(target_id)
	if not star_meta.is_empty():
		var beacon: Dictionary = get_home_beacon_ra_dec(
			float(star_meta["ra"]),
			float(star_meta["dec"]),
			float(star_meta["dist_ly"])
		)
		ra_dec = Vector2(float(beacon["ra"]), float(beacon["dec"]))
	else:
		ra_dec = get_planet_ra_dec("sun", unix_utc)
	return ra_dec_to_alt_az(ra_dec.x, ra_dec.y, lat_deg, lon_deg, unix_utc)


func shift_star_catalog(
	stars: Array,
	target_ra_deg: float,
	target_dec_deg: float,
	target_dist_ly: float
) -> Array:
	var shifted: Array[Dictionary] = []
	var total: int = stars.size()
	if total == 0:
		return shifted

	if target_dist_ly <= SOLAR_SYSTEM_CUTOFF_LY:
		shifted.resize(total)
		for i: int in total:
			shifted[i] = (stars[i] as Dictionary).duplicate()
		return shifted

	var o_ra: float = deg_to_rad(target_ra_deg)
	var o_dec: float = deg_to_rad(target_dec_deg)
	var o_cos_dec: float = cos(o_dec)
	var ox: float = target_dist_ly * o_cos_dec * cos(o_ra)
	var oy: float = target_dist_ly * o_cos_dec * sin(o_ra)
	var oz: float = target_dist_ly * sin(o_dec)

	shifted.resize(total + 1)
	var out_idx: int = 0

	for i: int in total:
		var s: Dictionary = stars[i] as Dictionary
		var s_ra_deg: float = float(s.get("ra", 0.0))
		var s_dec_deg: float = float(s.get("dec", 0.0))
		var s_mag: float = float(s.get("mag", 6.0))
		var raw_dist: Variant = s.get("dist_ly", DEFAULT_FALLBACK_DIST_LY)
		var s_dist: float = float(raw_dist) if raw_dist != null and float(raw_dist) > 0.0 else DEFAULT_FALLBACK_DIST_LY

		var s_ra: float = deg_to_rad(s_ra_deg)
		var s_dec: float = deg_to_rad(s_dec_deg)
		var s_cos_dec: float = cos(s_dec)
		var dx: float = s_dist * s_cos_dec * cos(s_ra) - ox
		var dy: float = s_dist * s_cos_dec * sin(s_ra) - oy
		var dz: float = s_dist * sin(s_dec) - oz

		var rho_sq: float = dx * dx + dy * dy
		var new_dist: float = sqrt(rho_sq + dz * dz)
		if new_dist < SELF_STAR_EPS_LY:
			continue

		var new_ra_deg: float = fposmod(rad_to_deg(atan2(dy, dx)), 360.0)
		var new_dec_deg: float = rad_to_deg(atan2(dz, sqrt(rho_sq)))
		var new_mag: float = s_mag + MAG_FACTOR * log(new_dist / s_dist)

		shifted[out_idx] = {
			"id": s.get("id", -1),
			"name": s.get("name", ""),
			"ra": new_ra_deg,
			"dec": new_dec_deg,
			"mag": new_mag,
			"dist_ly": new_dist,
			"bv": float(s.get("bv", 0.0)),
		}
		out_idx += 1

	var sun_beacon: Dictionary = get_home_beacon_ra_dec(target_ra_deg, target_dec_deg, target_dist_ly)
	shifted[out_idx] = {
		"id": 0,
		"name": "Sol (Home Beacon)",
		"ra": sun_beacon["ra"],
		"dec": sun_beacon["dec"],
		"mag": sun_beacon["mag"],
		"dist_ly": sun_beacon["dist_ly"],
		"bv": 0.65,
		"is_home_beacon": true,
	}
	out_idx += 1

	shifted.resize(out_idx)
	return shifted


func shift_star_catalog_async(
	target_id: String,
	stars: Array,
	target_ra_deg: float,
	target_dec_deg: float,
	target_dist_ly: float
) -> void:
	var stars_snapshot: Array = stars.duplicate(false)
	var task_id: int = WorkerThreadPool.add_task(func() -> void:
		var result: Array = shift_star_catalog(stars_snapshot, target_ra_deg, target_dec_deg, target_dist_ly)
		var beacon: Dictionary = get_home_beacon_ra_dec(target_ra_deg, target_dec_deg, target_dist_ly)
		var beacon_vec: Vector2 = Vector2(float(beacon["ra"]), float(beacon["dec"]))
		call_deferred("_on_shift_task_done", target_id, result, beacon_vec)
	)
	_active_shift_tasks.append(task_id)


func _on_shift_task_done(target_id: String, shifted_stars: Array, beacon_ra_dec: Vector2) -> void:
	_reap_completed_tasks()
	star_catalog_shifted.emit(target_id, shifted_stars, beacon_ra_dec)


func _reap_completed_tasks() -> void:
	var i: int = _active_shift_tasks.size() - 1
	while i >= 0:
		var tid: int = _active_shift_tasks[i]
		if WorkerThreadPool.is_task_completed(tid):
			WorkerThreadPool.wait_for_task_completion(tid)
			_active_shift_tasks.remove_at(i)
		i -= 1


func _lookup_star_system(target_id: String) -> Dictionary:
	var catalog: Dictionary = {
		"alpha_centauri": {"ra": 219.902, "dec": -60.834, "dist_ly": 4.37}
	}
	return catalog.get(target_id, {}) as Dictionary


func get_debug_orientation(delta: float, current_rot: Vector2) -> Vector2:
	if not GameState.DEBUG_MODE:
		return current_rot

	var rot: Vector2 = current_rot
	var yaw_input: float = 0.0
	var pitch_input: float = 0.0

	if Input.is_key_pressed(KEY_RIGHT) or Input.is_key_pressed(KEY_D):
		yaw_input += 1.0
	if Input.is_key_pressed(KEY_LEFT) or Input.is_key_pressed(KEY_A):
		yaw_input -= 1.0
	if Input.is_key_pressed(KEY_UP) or Input.is_key_pressed(KEY_W):
		pitch_input += 1.0
	if Input.is_key_pressed(KEY_DOWN) or Input.is_key_pressed(KEY_S):
		pitch_input -= 1.0

	rot.x = fposmod(rot.x + yaw_input * debug_key_speed_deg * delta, 360.0)
	rot.y = clampf(rot.y + pitch_input * debug_key_speed_deg * delta, -90.0, 90.0)

	if _mouse_dragging:
		var mouse_pos: Vector2 = get_viewport().get_mouse_position()
		var mouse_delta: Vector2 = mouse_pos - _last_mouse_pos
		_last_mouse_pos = mouse_pos
		rot.x = fposmod(rot.x - mouse_delta.x * debug_mouse_sensitivity, 360.0)
		rot.y = clampf(rot.y + mouse_delta.y * debug_mouse_sensitivity, -90.0, 90.0)

	return rot


func run_sanity_test() -> void:
	# Test 1: Sirius at Udupi, India (2026-12-31T15:30:00Z, 9:00 PM IST)
	var sirius_alt_az: Vector2 = ra_dec_to_alt_az(101.287, -16.716, 13.3409, 74.7421, 1798731000.0)
	print(
		"[CelestialMath] Sanity Test 1 (Udupi Sirius): Az=%.2f deg (expected ~117.89), Alt=%.2f deg (expected ~28.80)"
		% [sirius_alt_az.x, sirius_alt_az.y]
	)

	# Test 2: Sun near June solstice noon at Greenwich, UK (2026-06-21T12:00:00Z)
	var sun_alt_az: Vector2 = get_home_beacon_alt_az("earth", 51.4779, 0.0, 1782043200.0)
	print(
		"[CelestialMath] Sanity Test 2 (Greenwich Sun): Az=%.2f deg (expected ~179.10), Alt=%.2f deg (expected ~61.96)"
		% [sun_alt_az.x, sun_alt_az.y]
	)


func _get_sun_ra_dec_of_date(t: float, eps_deg: float) -> Vector2:
	var l0: float = fposmod(280.46646 + 36000.76983 * t + 0.0003032 * t * t, 360.0)
	var m_sun: float = fposmod(357.52911 + 35999.05029 * t - 0.0001537 * t * t, 360.0)
	var c_sun: float = (
		(1.914602 - 0.004817 * t) * sin(deg_to_rad(m_sun))
		+ (0.019993 - 0.000101 * t) * sin(deg_to_rad(2.0 * m_sun))
		+ 0.000289 * sin(deg_to_rad(3.0 * m_sun))
	)
	var lon_sun: float = deg_to_rad(fposmod(l0 + c_sun, 360.0))
	var eps: float = deg_to_rad(eps_deg)
	var ra_deg: float = fposmod(rad_to_deg(atan2(cos(eps) * sin(lon_sun), cos(lon_sun))), 360.0)
	var dec_deg: float = rad_to_deg(asin(clampf(sin(eps) * sin(lon_sun), -1.0, 1.0)))
	return Vector2(ra_deg, dec_deg)


func _get_moon_ra_dec(d: float, t: float, eps_deg: float) -> Vector2:
	var n_m: float = fposmod(125.0434 - 0.0529538083 * d, 360.0)
	var i_m: float = 5.1454
	var w_m: float = fposmod(318.3099 + 0.1643573223 * d, 360.0)
	var a_m: float = 60.2666
	var e_m: float = 0.054900
	var m_m: float = fposmod(134.9629 + 13.0649929509 * d, 360.0)

	var w: float = deg_to_rad(w_m)
	var o: float = deg_to_rad(n_m)
	var inc: float = deg_to_rad(i_m)
	var m_rad: float = deg_to_rad(fposmod(m_m + 180.0, 360.0) - 180.0)

	var ecl_xyz: Vector3 = _solve_orbital_xyz(a_m, e_m, w, o, inc, m_rad)
	var r_m: float = ecl_xyz.length()
	var lon_m: float = rad_to_deg(atan2(ecl_xyz.y, ecl_xyz.x))
	var lat_m: float = rad_to_deg(asin(clampf(ecl_xyz.z / maxf(r_m, 0.0001), -1.0, 1.0)))

	# Leading lunar perturbations (evection, variation, annual equation)
	var l_s: float = fposmod(280.46646 + 0.98564736 * d, 360.0)
	var m_s: float = fposmod(357.52911 + 0.98560028 * d, 360.0)
	var l_m: float = fposmod(n_m + w_m + m_m, 360.0)
	var d_el: float = fposmod(l_m - l_s, 360.0)
	var dlon: float = (
		-1.274 * sin(deg_to_rad(m_m - 2.0 * d_el))
		+ 0.658 * sin(deg_to_rad(2.0 * d_el))
		- 0.186 * sin(deg_to_rad(m_s))
	)
	lon_m = fposmod(lon_m + dlon + 1.39697 * t, 360.0)

	var lon_rad: float = deg_to_rad(lon_m)
	var lat_rad: float = deg_to_rad(lat_m)
	var geo_xyz: Vector3 = Vector3(
		r_m * cos(lat_rad) * cos(lon_rad),
		r_m * cos(lat_rad) * sin(lon_rad),
		r_m * sin(lat_rad)
	)
	return _ecliptic_xyz_to_ra_dec(geo_xyz, eps_deg)


func _kepler_to_ecliptic_xyz(el: Dictionary, t: float) -> Vector3:
	var a: float = float(el["a"]) + float(el["a_rate"]) * t
	var e: float = float(el["e"]) + float(el["e_rate"]) * t
	var i_deg: float = float(el["i"]) + float(el["i_rate"]) * t
	var l_deg: float = float(el["L"]) + float(el["L_rate"]) * t
	var long_peri: float = float(el["long_peri"]) + float(el["long_peri_rate"]) * t
	var long_node: float = float(el["long_node"]) + float(el["long_node_rate"]) * t

	var w: float = deg_to_rad(fposmod(long_peri - long_node, 360.0))
	var o: float = deg_to_rad(fposmod(long_node, 360.0))
	var inc: float = deg_to_rad(i_deg)
	var m_rad: float = deg_to_rad(fposmod(l_deg - long_peri + 180.0, 360.0) - 180.0)

	return _solve_orbital_xyz(a, e, w, o, inc, m_rad)


func _solve_orbital_xyz(
	a: float,
	e: float,
	w: float,
	o: float,
	inc: float,
	m_rad: float
) -> Vector3:
	var e_anom: float = m_rad
	for _iter: int in range(6):
		e_anom -= (e_anom - e * sin(e_anom) - m_rad) / (1.0 - e * cos(e_anom))

	var x_p: float = a * (cos(e_anom) - e)
	var y_p: float = a * sqrt(1.0 - e * e) * sin(e_anom)

	var cw: float = cos(w)
	var sw: float = sin(w)
	var co: float = cos(o)
	var so: float = sin(o)
	var ci: float = cos(inc)
	var si: float = sin(inc)

	var x_ecl: float = (cw * co - sw * so * ci) * x_p + (-sw * co - cw * so * ci) * y_p
	var y_ecl: float = (cw * so + sw * co * ci) * x_p + (-sw * so + cw * co * ci) * y_p
	var z_ecl: float = (sw * si) * x_p + (cw * si) * y_p
	return Vector3(x_ecl, y_ecl, z_ecl)


func _precess_ecliptic_j2000_to_date(xyz: Vector3, t: float) -> Vector3:
	var d_lon: float = deg_to_rad(1.39697 * t)
	var c: float = cos(d_lon)
	var s: float = sin(d_lon)
	return Vector3(
		xyz.x * c - xyz.y * s,
		xyz.x * s + xyz.y * c,
		xyz.z
	)


func _ecliptic_xyz_to_ra_dec(xyz: Vector3, eps_deg: float) -> Vector2:
	var eps: float = deg_to_rad(eps_deg)
	var x_eq: float = xyz.x
	var y_eq: float = xyz.y * cos(eps) - xyz.z * sin(eps)
	var z_eq: float = xyz.y * sin(eps) + xyz.z * cos(eps)
	var ra_deg: float = fposmod(rad_to_deg(atan2(y_eq, x_eq)), 360.0)
	var dec_deg: float = rad_to_deg(atan2(z_eq, sqrt(x_eq * x_eq + y_eq * y_eq)))
	return Vector2(ra_deg, dec_deg)


func _ra_dec_dist_to_xyz(ra_deg: float, dec_deg: float, dist_ly: float) -> Vector3:
	var ra: float = deg_to_rad(ra_deg)
	var dec: float = deg_to_rad(dec_deg)
	var cos_dec: float = cos(dec)
	return Vector3(
		dist_ly * cos_dec * cos(ra),
		dist_ly * cos_dec * sin(ra),
		dist_ly * sin(dec)
	)
