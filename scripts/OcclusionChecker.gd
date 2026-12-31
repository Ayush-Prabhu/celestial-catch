extends Node

const EARTH_RADIUS_M: float = 6371000.0
const EYE_HEIGHT_M: float = 1.6
const MAX_ANALYSIS_DISTANCE_M: float = 250.0
const DEFAULT_BUILDING_HEIGHT_M: float = 9.0
const METERS_PER_LEVEL: float = 3.2
const ANGLE_TOLERANCE_DEG: float = 0.1

const _ROAD_WIDTH_PRIORITY: Dictionary = {
	"motorway": 100,
	"trunk": 90,
	"primary": 80,
	"secondary": 70,
	"tertiary": 60,
	"unclassified": 50,
	"residential": 45,
	"living_street": 40,
	"service": 30,
	"pedestrian": 25,
	"cycleway": 20,
	"footway": 15,
	"path": 10,
	"steps": 5,
}

@export var player_lat_deg: float = 13.3409
@export var player_lon_deg: float = 74.7421

var _osm_data: Dictionary = {"buildings": [], "parks": [], "roads": []}


func set_osm_data(data: Dictionary) -> void:
	_osm_data = data


func check_occlusion(azimuth_deg: float, altitude_deg: float) -> Dictionary:
	var result: Dictionary = evaluate(
		player_lat_deg,
		player_lon_deg,
		azimuth_deg,
		altitude_deg,
		_osm_data.get("buildings", []),
		_osm_data.get("parks", []),
		_osm_data.get("roads", [])
	)
	return {
		"blocked": bool(result["is_occluded"]),
		"hint": str(result["hint_text"]),
		"is_occluded": bool(result["is_occluded"]),
		"blocking_id": str(result["blocking_id"]),
		"clear_bearing_deg": float(result["clear_bearing_deg"]),
		"distance_m": float(result["distance_m"]),
		"hint_text": str(result["hint_text"]),
	}


static func evaluate(
	obs_lat: float,
	obs_lon: float,
	azimuth_deg: float,
	altitude_deg: float,
	buildings: Array,
	parks: Array = [],
	roads: Array = []
) -> Dictionary:
	var hit: Dictionary = _find_nearest_blocker(obs_lat, obs_lon, azimuth_deg, altitude_deg, buildings)
	if not bool(hit["is_occluded"]):
		return {
			"is_occluded": false,
			"blocking_id": "",
			"clear_bearing_deg": 0.0,
			"distance_m": 0.0,
			"hint_text": "Clear line of sight.",
		}

	var blocking_id: String = str(hit["blocking_id"])

	# 1. Preferred destination: nearest unobstructed park center within 250 m.
	var best_park: Dictionary = {}
	var best_park_dist: float = INF
	var best_park_bearing: float = 0.0
	var best_park_name: String = ""

	for p_item: Variant in parks:
		if typeof(p_item) != TYPE_DICTIONARY:
			continue
		var park: Dictionary = p_item
		var center: Variant = park.get("center", null)
		if typeof(center) != TYPE_ARRAY or center.size() < 2:
			continue
		var p_lat: float = float(center[0])
		var p_lon: float = float(center[1])
		var dist: float = haversine_distance_m(obs_lat, obs_lon, p_lat, p_lon)
		if dist > MAX_ANALYSIS_DISTANCE_M:
			continue
		var p_check: Dictionary = _find_nearest_blocker(p_lat, p_lon, azimuth_deg, altitude_deg, buildings)
		if bool(p_check["is_occluded"]):
			continue

		var p_name: String = str(park.get("name", "Park"))
		var is_better: bool = dist < best_park_dist - 0.001
		if not is_better and absf(dist - best_park_dist) <= 0.001:
			is_better = p_name < best_park_name
		if is_better:
			best_park = park
			best_park_dist = dist
			best_park_bearing = initial_bearing_deg(obs_lat, obs_lon, p_lat, p_lon)
			best_park_name = p_name

	if not best_park.is_empty():
		var dir_text: String = bearing_to_compass(best_park_bearing)
		return {
			"is_occluded": true,
			"blocking_id": blocking_id,
			"clear_bearing_deg": best_park_bearing,
			"distance_m": best_park_dist,
			"hint_text": "Signal blocked by structure. Move %dm %s toward %s." % [
				roundi(best_park_dist), dir_text, best_park_name
			],
		}

	# 2. Secondary fallback: widest nearby road center if clear.
	var best_road_dist: float = INF
	var best_road_bearing: float = 0.0
	var best_road_score: int = -1
	for r_item: Variant in roads:
		if typeof(r_item) != TYPE_DICTIONARY:
			continue
		var road: Dictionary = r_item
		var pts: Variant = road.get("points", null)
		if typeof(pts) != TYPE_ARRAY or pts.is_empty():
			continue
		var mid_idx: int = pts.size() / 2
		var mid_pt: Variant = pts[mid_idx]
		if typeof(mid_pt) != TYPE_ARRAY or mid_pt.size() < 2:
			continue
		var r_lat: float = float(mid_pt[0])
		var r_lon: float = float(mid_pt[1])
		var dist: float = haversine_distance_m(obs_lat, obs_lon, r_lat, r_lon)
		if dist > MAX_ANALYSIS_DISTANCE_M:
			continue
		var hw: String = str(road.get("highway", "")).to_lower()
		var score: int = int(_ROAD_WIDTH_PRIORITY.get(hw, 10))
		if score > best_road_score or (score == best_road_score and dist < best_road_dist):
			best_road_score = score
			best_road_dist = dist
			best_road_bearing = initial_bearing_deg(obs_lat, obs_lon, r_lat, r_lon)

	if best_road_score >= 0:
		var road_dir: String = bearing_to_compass(best_road_bearing)
		return {
			"is_occluded": true,
			"blocking_id": blocking_id,
			"clear_bearing_deg": best_road_bearing,
			"distance_m": best_road_dist,
			"hint_text": "Signal blocked by structure. Move %dm %s toward wider road." % [
				roundi(best_road_dist), road_dir
			],
		}

	# 3. Retreat vector opposite target azimuth.
	var retreat_bearing: float = fposmod(azimuth_deg + 180.0, 360.0)
	var retreat_dist: float = 25.0
	if altitude_deg > 0.1:
		var tan_alt: float = tan(deg_to_rad(altitude_deg))
		var max_r: float = 0.0
		var hits: Array = hit["all_hits"]
		for h_item: Variant in hits:
			var h: Dictionary = h_item
			var r_i: float = (float(h["height_m"]) - EYE_HEIGHT_M) / maxf(tan_alt, 0.001) - float(h["dist_m"])
			if r_i > max_r:
				max_r = r_i
		retreat_dist = minf(MAX_ANALYSIS_DISTANCE_M, maxf(25.0, max_r + 10.0))

	var retreat_dir: String = bearing_to_compass(retreat_bearing)
	return {
		"is_occluded": true,
		"blocking_id": blocking_id,
		"clear_bearing_deg": retreat_bearing,
		"distance_m": retreat_dist,
		"hint_text": "Signal blocked by structure. Try moving %dm %s." % [
			roundi(retreat_dist), retreat_dir
		],
	}


static func _find_nearest_blocker(
	obs_lat: float,
	obs_lon: float,
	azimuth_deg: float,
	altitude_deg: float,
	buildings: Array
) -> Dictionary:
	var theta: float = deg_to_rad(azimuth_deg)
	var ray_dir: Vector2 = Vector2(sin(theta), cos(theta))

	var nearest_dist: float = INF
	var nearest_id: String = ""
	var all_hits: Array = []

	for b_item: Variant in buildings:
		if typeof(b_item) != TYPE_DICTIONARY:
			continue
		var building: Dictionary = b_item
		var poly_raw: Variant = building.get("polygon", null)
		if typeof(poly_raw) != TYPE_ARRAY or poly_raw.size() < 3:
			continue

		var local_poly: PackedVector2Array = PackedVector2Array()
		for pt: Variant in poly_raw:
			if typeof(pt) == TYPE_ARRAY and pt.size() >= 2:
				local_poly.append(to_local_en(obs_lat, obs_lon, float(pt[0]), float(pt[1])))
		if local_poly.size() < 3:
			continue

		var hit_dist: float = _ray_polygon_min_dist(ray_dir, local_poly)
		if hit_dist < 0.0 or hit_dist > MAX_ANALYSIS_DISTANCE_M:
			continue

		var height_m: float = resolve_building_height_m(building)
		var elev_deg: float = rad_to_deg(atan2(height_m - EYE_HEIGHT_M, maxf(hit_dist, 0.01)))
		if elev_deg + ANGLE_TOLERANCE_DEG >= altitude_deg:
			all_hits.append({"dist_m": hit_dist, "height_m": height_m})
			if hit_dist < nearest_dist:
				nearest_dist = hit_dist
				var tags_var: Variant = building.get("tags", null)
				if typeof(tags_var) == TYPE_DICTIONARY and tags_var.has("name"):
					nearest_id = str(tags_var["name"])
				else:
					nearest_id = str(building.get("id", "unknown"))

	return {
		"is_occluded": not all_hits.is_empty(),
		"blocking_id": nearest_id,
		"dist_m": nearest_dist,
		"all_hits": all_hits,
	}


static func resolve_building_height_m(building: Dictionary) -> float:
	var h_val: Variant = building.get("height_m", null)
	if h_val != null and float(h_val) > 0.0:
		return float(h_val)

	var tags_var: Variant = building.get("tags", null)
	if typeof(tags_var) == TYPE_DICTIONARY:
		var lvl_var: Variant = tags_var.get("building:levels", null)
		if lvl_var != null:
			var lvl_str: String = str(lvl_var).strip_edges()
			if lvl_str.is_valid_float() and lvl_str.to_float() > 0.0:
				return lvl_str.to_float() * METERS_PER_LEVEL

	return DEFAULT_BUILDING_HEIGHT_M


static func _ray_polygon_min_dist(ray_dir: Vector2, poly: PackedVector2Array) -> float:
	if Geometry2D.is_point_in_polygon(Vector2.ZERO, poly):
		return 0.0

	var min_t: float = INF
	var n: int = poly.size()
	for i: int in range(n):
		var a: Vector2 = poly[i]
		var b: Vector2 = poly[(i + 1) % n]
		var v: Vector2 = b - a
		var denom: float = _cross_2d(ray_dir, v)
		if absf(denom) < 1e-8:
			continue
		var t: float = _cross_2d(a, v) / denom
		var lam: float = _cross_2d(a, ray_dir) / denom
		if t >= 0.0 and lam >= 0.0 and lam <= 1.0 and t < min_t:
			min_t = t

	return min_t if min_t < INF else -1.0


static func _cross_2d(a: Vector2, b: Vector2) -> float:
	return a.x * b.y - a.y * b.x


static func haversine_distance_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
	var phi1: float = deg_to_rad(lat1)
	var phi2: float = deg_to_rad(lat2)
	var d_phi: float = phi2 - phi1
	var d_lam: float = wrapf(deg_to_rad(lon2 - lon1), -PI, PI)
	var s1: float = sin(d_phi * 0.5)
	var s2: float = sin(d_lam * 0.5)
	var a: float = s1 * s1 + cos(phi1) * cos(phi2) * s2 * s2
	a = clampf(a, 0.0, 1.0)
	return 2.0 * EARTH_RADIUS_M * atan2(sqrt(a), sqrt(1.0 - a))


static func initial_bearing_deg(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
	var phi1: float = deg_to_rad(lat1)
	var phi2: float = deg_to_rad(lat2)
	var d_lam: float = wrapf(deg_to_rad(lon2 - lon1), -PI, PI)
	var y: float = sin(d_lam) * cos(phi2)
	var x: float = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(d_lam)
	return fposmod(rad_to_deg(atan2(y, x)) + 360.0, 360.0)


static func to_local_en(obs_lat: float, obs_lon: float, pt_lat: float, pt_lon: float) -> Vector2:
	var d: float = haversine_distance_m(obs_lat, obs_lon, pt_lat, pt_lon)
	var theta: float = deg_to_rad(initial_bearing_deg(obs_lat, obs_lon, pt_lat, pt_lon))
	return Vector2(d * sin(theta), d * cos(theta))


static func bearing_to_compass(bearing_deg: float) -> String:
	var b: float = fposmod(bearing_deg, 360.0)
	if b >= 337.5 or b < 22.5:
		return "North"
	if b < 67.5:
		return "North-East"
	if b < 112.5:
		return "East"
	if b < 157.5:
		return "South-East"
	if b < 202.5:
		return "South"
	if b < 247.5:
		return "South-West"
	if b < 292.5:
		return "West"
	return "North-West"
