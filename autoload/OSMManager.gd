extends Node

signal osm_zone_ready(grid_key: String, parsed_data: Dictionary)
signal osm_data_received(data: Dictionary)
signal osm_request_failed(error_msg: String)

const EARTH_RADIUS: float = 6378137.0
const GRID_SIZE: float = 100.0
const MAX_MERCATOR_LAT: float = 85.05112878
const CACHE_DIR: String = "user://map_cache/"
const CACHE_VERSION: int = 1
const RATE_LIMIT_COOLDOWN_SEC: float = 30.0

@export var overpass_endpoint: String = "https://overpass-api.de/api/interpreter"
@export var user_agent: String = "SpaceRun/1.0 (contact: dev@example.com)"
@export var search_radius_m: int = 250
@export var server_timeout_sec: int = 15
@export var client_timeout_sec: float = 20.0
@export var cache_ttl_seconds: float = 86400.0
@export var default_building_height_m: float = 9.0
@export var meters_per_level: float = 3.0

var _http: HTTPRequest
var _request_in_flight: bool = false
var _active_grid_key: String = ""
var _active_fallback_cache: Dictionary = {}
var _rate_limited_until: float = 0.0


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.name = "OverpassHTTPRequest"
	_http.timeout = client_timeout_sec
	_http.request_completed.connect(_on_request_completed)
	add_child(_http)
	DirAccess.make_dir_recursive_absolute(CACHE_DIR)


static func gps_to_grid(lat: float, lon: float) -> Dictionary:
	var safe_lat: float = clampf(lat, -MAX_MERCATOR_LAT, MAX_MERCATOR_LAT)
	var safe_lon: float = fposmod(lon + 180.0, 360.0) - 180.0
	var phi: float = deg_to_rad(safe_lat)
	var x: float = EARTH_RADIUS * deg_to_rad(safe_lon)
	var y: float = EARTH_RADIUS * log(tan(PI * 0.25 + phi * 0.5))
	var grid_x: int = floori(x / GRID_SIZE)
	var grid_y: int = floori(y / GRID_SIZE)

	var center_x: float = (float(grid_x) + 0.5) * GRID_SIZE
	var center_y: float = (float(grid_y) + 0.5) * GRID_SIZE
	var center_lon: float = rad_to_deg(center_x / EARTH_RADIUS)
	var center_lat: float = rad_to_deg(
		2.0 * atan(exp(center_y / EARTH_RADIUS)) - PI * 0.5
	)
	var key: String = "v%d_%d_%d" % [CACHE_VERSION, grid_x, grid_y]
	return {
		"key": key,
		"center_lat": center_lat,
		"center_lon": center_lon,
	}


func get_grid_key(lat: float, lon: float) -> String:
	var grid: Dictionary = gps_to_grid(lat, lon)
	return str(grid["key"])


func build_overpass_query(lat: float, lon: float) -> String:
	return (
		"[out:json][timeout:%d];"
		+ "("
		+ "way(around:%d,%.6f,%.6f)[\"highway\"];"
		+ "way(around:%d,%.6f,%.6f)[\"leisure\"=\"park\"];"
		+ "relation(around:%d,%.6f,%.6f)[\"leisure\"=\"park\"];"
		+ "way(around:%d,%.6f,%.6f)[\"building\"];"
		+ "relation(around:%d,%.6f,%.6f)[\"building\"];"
		+ ");"
		+ "out geom;"
	) % [
		server_timeout_sec,
		search_radius_m, lat, lon,
		search_radius_m, lat, lon,
		search_radius_m, lat, lon,
		search_radius_m, lat, lon,
		search_radius_m, lat, lon,
	]


func request_zone_data(lat: float, lon: float) -> void:
	fetch_osm_data(lat, lon)


func fetch_osm_data(lat: float, lon: float) -> void:
	var grid: Dictionary = gps_to_grid(lat, lon)
	var key: String = str(grid["key"])
	var cached: Dictionary = load_from_cache(key)

	if is_cache_valid(cached):
		_dispatch_parse_async(key, cached)
		return

	var now: float = Time.get_unix_time_from_system()
	if _request_in_flight:
		if key == _active_grid_key:
			return
		osm_request_failed.emit("Another Overpass request is already in flight.")
		return

	if now < _rate_limited_until:
		if not cached.is_empty():
			_dispatch_parse_async(key, cached)
		else:
			osm_request_failed.emit("Overpass rate-limited; retry after cooldown.")
		return

	_request_in_flight = true
	_active_grid_key = key
	_active_fallback_cache = cached

	var query: String = build_overpass_query(float(grid["center_lat"]), float(grid["center_lon"]))
	var body: String = "data=" + query.uri_encode()
	var headers: PackedStringArray = PackedStringArray([
		"Content-Type: application/x-www-form-urlencoded",
		"User-Agent: " + user_agent,
	])

	var err: Error = _http.request(overpass_endpoint, headers, HTTPClient.METHOD_POST, body)
	if err != OK:
		_request_in_flight = false
		_active_grid_key = ""
		if not cached.is_empty():
			_dispatch_parse_async(key, cached)
		else:
			osm_request_failed.emit("Failed to start Overpass HTTPRequest (err=%d)." % err)


func _on_request_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	var key: String = _active_grid_key
	var fallback: Dictionary = _active_fallback_cache
	_request_in_flight = false
	_active_grid_key = ""
	_active_fallback_cache = {}

	if result != HTTPRequest.RESULT_SUCCESS:
		_handle_failure(key, fallback, "Overpass network error (result=%d)." % result)
		return

	if response_code == 429:
		_rate_limited_until = Time.get_unix_time_from_system() + RATE_LIMIT_COOLDOWN_SEC
		_handle_failure(key, fallback, "Overpass rate limit hit (HTTP 429).")
		return

	if response_code == 504:
		_handle_failure(key, fallback, "Overpass gateway timeout (HTTP 504).")
		return

	if response_code != 200:
		_handle_failure(key, fallback, "Overpass HTTP error (%d)." % response_code)
		return

	var raw_text: String = body.get_string_from_utf8()
	var parsed_variant: Variant = JSON.parse_string(raw_text)
	if typeof(parsed_variant) != TYPE_DICTIONARY:
		_handle_failure(key, fallback, "Invalid JSON received from Overpass.")
		return

	var raw_json: Dictionary = parsed_variant
	var elements: Variant = raw_json.get("elements", null)
	if typeof(elements) != TYPE_ARRAY:
		_handle_failure(key, fallback, "Overpass JSON missing elements array.")
		return

	var cache_payload: Dictionary = {
		"cache_version": CACHE_VERSION,
		"fetched_at": int(Time.get_unix_time_from_system()),
		"grid_key": key,
		"elements": elements,
	}
	save_to_cache(key, cache_payload)
	_dispatch_parse_async(key, cache_payload)


func _handle_failure(key: String, fallback: Dictionary, error_msg: String) -> void:
	if not fallback.is_empty():
		_dispatch_parse_async(key, fallback)
	osm_request_failed.emit(error_msg)


func _dispatch_parse_async(key: String, cache_payload: Dictionary) -> void:
	WorkerThreadPool.add_task(_parse_worker.bind(key, cache_payload))


func _parse_worker(key: String, cache_payload: Dictionary) -> void:
	var parsed: Dictionary = parse_osm_response(cache_payload)
	call_deferred("_emit_parsed_zone", key, parsed)


func _emit_parsed_zone(key: String, parsed: Dictionary) -> void:
	osm_zone_ready.emit(key, parsed)
	osm_data_received.emit(parsed)


func parse_osm_response(raw_json: Dictionary) -> Dictionary:
	var buildings: Array[Dictionary] = []
	var parks: Array[Dictionary] = []
	var roads: Array[Dictionary] = []

	var elements_variant: Variant = raw_json.get("elements", [])
	if typeof(elements_variant) != TYPE_ARRAY:
		return {"buildings": buildings, "parks": parks, "roads": roads}

	var elements: Array = elements_variant
	for item: Variant in elements:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var el: Dictionary = item
		var category: String = classify_osm_element(el)
		var tags: Dictionary = el.get("tags", {}) if typeof(el.get("tags", null)) == TYPE_DICTIONARY else {}
		var points: Array = _extract_geometry_points(el)
		var center: Array = _compute_center(points)

		if category == "road":
			roads.append({
				"id": el.get("id", 0),
				"highway": str(tags.get("highway", "")),
				"points": points,
				"tags": tags,
			})
		elif category == "park":
			parks.append({
				"id": el.get("id", 0),
				"name": str(tags.get("name", "Park")),
				"center": center,
				"polygon": points,
				"tags": tags,
			})
		elif category == "building":
			var levels: Variant = tags.get("building:levels", null)
			var height: Variant = tags.get("height", null)
			buildings.append({
				"id": el.get("id", 0),
				"height_m": _compute_building_height_m(height, levels),
				"levels": levels,
				"height": height,
				"center": center,
				"polygon": points,
				"tags": tags,
			})

	return {
		"buildings": buildings,
		"parks": parks,
		"roads": roads,
	}


func classify_osm_element(element: Dictionary) -> String:
	var tags_variant: Variant = element.get("tags", null)
	if typeof(tags_variant) != TYPE_DICTIONARY:
		return "unknown"
	var tags: Dictionary = tags_variant
	if tags.has("highway"):
		return "road"
	if str(tags.get("leisure", "")) == "park":
		return "park"
	if tags.has("building"):
		return "building"
	return "unknown"


func save_to_cache(key: String, data: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(CACHE_DIR)
	var path: String = CACHE_DIR + key + ".json"
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(data))
	file.close()


func load_from_cache(key: String) -> Dictionary:
	var path: String = CACHE_DIR + key + ".json"
	if not FileAccess.file_exists(path):
		return {}
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var text: String = file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	return parsed


func is_cache_valid(data: Dictionary) -> bool:
	if data.is_empty():
		return false
	if int(data.get("cache_version", 0)) != CACHE_VERSION:
		return false
	var fetched_at: float = float(data.get("fetched_at", 0.0))
	if fetched_at <= 0.0:
		return false
	return (Time.get_unix_time_from_system() - fetched_at) < cache_ttl_seconds


func _extract_geometry_points(el: Dictionary) -> Array:
	var points: Array = []
	var geom: Variant = el.get("geometry", null)
	if typeof(geom) == TYPE_ARRAY:
		for pt: Variant in geom:
			if typeof(pt) == TYPE_DICTIONARY:
				var p: Dictionary = pt
				points.append([float(p.get("lat", 0.0)), float(p.get("lon", 0.0))])
		return points

	# For relations, inspect member geometry if top-level geometry is absent.
	var members: Variant = el.get("members", null)
	if typeof(members) == TYPE_ARRAY:
		for m: Variant in members:
			if typeof(m) != TYPE_DICTIONARY:
				continue
			var member: Dictionary = m
			var role: String = str(member.get("role", ""))
			if role != "" and role != "outer":
				continue
			var m_geom: Variant = member.get("geometry", null)
			if typeof(m_geom) == TYPE_ARRAY:
				for pt: Variant in m_geom:
					if typeof(pt) == TYPE_DICTIONARY:
						var p: Dictionary = pt
						points.append([float(p.get("lat", 0.0)), float(p.get("lon", 0.0))])
	return points


func _compute_center(points: Array) -> Array:
	if points.is_empty():
		return [0.0, 0.0]
	var sum_lat: float = 0.0
	var sum_lon: float = 0.0
	for pt: Variant in points:
		if typeof(pt) == TYPE_ARRAY and pt.size() >= 2:
			sum_lat += float(pt[0])
			sum_lon += float(pt[1])
	var inv: float = 1.0 / float(points.size())
	return [sum_lat * inv, sum_lon * inv]


func _compute_building_height_m(height_tag: Variant, levels_tag: Variant) -> float:
	if height_tag != null:
		var cleaned: String = str(height_tag).to_lower().replace("m", "").strip_edges()
		if cleaned.is_valid_float():
			return maxf(cleaned.to_float(), 1.0)
	if levels_tag != null:
		var lvl_str: String = str(levels_tag).strip_edges()
		if lvl_str.is_valid_float():
			return maxf(lvl_str.to_float() * meters_per_level, 1.0)
	return default_building_height_m
