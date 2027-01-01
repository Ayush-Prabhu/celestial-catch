extends Node

var DEBUG_MODE: bool = OS.has_feature("editor")

var current_world_id: String = "earth"
var captured_bodies: Dictionary = {
	"moon": {"faces_scanned": 1.0, "total_faces": 1.0}
}
var energy: int = 0

var _has_last_gps: bool = false
var _last_gps_lat: float = 0.0
var _last_gps_lon: float = 0.0
var _walk_meters_by_body: Dictionary = {}
var _planets_cache: Dictionary = {}

signal world_shifted(new_world_id: String)
signal body_captured(body_id: String)
signal face_scan_updated(body_id: String, progress: float)


func update_gps_position(lat: float, lon: float, active_body_id: String = "") -> void:
	if not _has_last_gps:
		_has_last_gps = true
		_last_gps_lat = lat
		_last_gps_lon = lon
		return

	var step_m: float = _haversine_m(_last_gps_lat, _last_gps_lon, lat, lon)
	_last_gps_lat = lat
	_last_gps_lon = lon

	# Ignore tiny GPS jitter and unrealistic teleport jumps.
	if step_m < 1.0 or step_m > 100.0:
		return

	var target_id: String = active_body_id if not active_body_id.is_empty() else current_world_id
	if target_id == "earth":
		return

	var meters_per_face: float = _get_walk_meters_per_face(target_id)
	var prev_m: float = float(_walk_meters_by_body.get(target_id, 0.0))
	var new_m: float = prev_m + step_m
	_walk_meters_by_body[target_id] = new_m

	var progress: float = clampf(new_m / maxf(meters_per_face, 1.0), 0.0, 1.0)
	if captured_bodies.has(target_id):
		var entry: Dictionary = captured_bodies[target_id]
		entry["faces_scanned"] = progress * float(entry.get("total_faces", 1.0))
	face_scan_updated.emit(target_id, progress)


func _get_walk_meters_per_face(body_id: String) -> float:
	var planets_path: String = AssetUpdater.get_data_path("planets.json")
	if _planets_cache.is_empty() and FileAccess.file_exists(planets_path):
		var file: FileAccess = FileAccess.open(planets_path, FileAccess.READ)
		if file != null:
			var parsed: Variant = JSON.parse_string(file.get_as_text())
			file.close()
			if typeof(parsed) == TYPE_DICTIONARY:
				_planets_cache = parsed
	if _planets_cache.has(body_id):
		var cfg: Dictionary = _planets_cache[body_id]
		return float(cfg.get("walk_meters_per_face", 250.0))
	return 250.0


func fade_to_scene(scene_path: String, duration: float = 0.35) -> void:
	var layer: CanvasLayer = CanvasLayer.new()
	layer.layer = 128
	var rect: ColorRect = ColorRect.new()
	rect.color = Color(0.0, 0.0, 0.0, 0.0)
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(rect)
	get_tree().root.add_child(layer)

	var half: float = maxf(duration * 0.5, 0.05)
	var tween_out: Tween = create_tween()
	tween_out.tween_property(rect, "color:a", 1.0, half)
	tween_out.tween_callback(func() -> void:
		get_tree().change_scene_to_file(scene_path)
		var tween_in: Tween = create_tween()
		tween_in.tween_property(rect, "color:a", 0.0, half)
		tween_in.tween_callback(layer.queue_free)
	)


func _haversine_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
	var r: float = 6371000.0
	var phi1: float = deg_to_rad(lat1)
	var phi2: float = deg_to_rad(lat2)
	var d_phi: float = phi2 - phi1
	var d_lam: float = wrapf(deg_to_rad(lon2 - lon1), -PI, PI)
	var s1: float = sin(d_phi * 0.5)
	var s2: float = sin(d_lam * 0.5)
	var a: float = clampf(s1 * s1 + cos(phi1) * cos(phi2) * s2 * s2, 0.0, 1.0)
	return 2.0 * r * atan2(sqrt(a), sqrt(1.0 - a))
