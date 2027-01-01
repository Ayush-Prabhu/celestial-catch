extends Node3D

@export var observer_lat_deg: float = 13.3409
@export var observer_lon_deg: float = 74.7421
@export var sensor_smoothing: float = 6.0
@export var touch_look_sensitivity: float = 0.2
@export var show_debug_hud: bool = true

@onready var _camera: Camera3D = $Camera3D
@onready var _star_dome: Node3D = $StarDome
@onready var _scanner_ui: Control = $SkyScannerUI
@onready var _occlusion_checker: Node = $OcclusionChecker
@onready var _ui_click_sfx: AudioStreamPlayer = get_node_or_null("UIClickSFX") as AudioStreamPlayer

var _cam_rot_deg: Vector2 = Vector2(180.0, 20.0)
var _dragging: bool = false
var _sensor_basis_ready: bool = false
var _filtered_accel: Vector3 = Vector3.ZERO
var _filtered_mag: Vector3 = Vector3.ZERO

var _sensor_mode: String = "INIT"
var _log_lines: Array[String] = []
var _debug_label: Label
var _hud_timer: float = 0.0


func _ready() -> void:
	if show_debug_hud:
		_create_debug_hud()

	_log_event("MainSky ready | DEBUG_MODE=%s | OS=%s" % [str(GameState.DEBUG_MODE), OS.get_name()])

	if OS.get_name() == "Android":
		var ok: bool = OS.request_permissions()
		_log_event("OS.request_permissions() -> %s" % str(ok))

	if _scanner_ui.has_signal("target_locked"):
		_scanner_ui.connect("target_locked", _on_target_locked)

	OSMManager.osm_zone_ready.connect(_on_osm_zone_ready)
	if OSMManager.has_signal("osm_request_failed"):
		OSMManager.osm_request_failed.connect(_on_osm_request_failed)

	if has_node("/root/AssetUpdater"):
		var updater: Node = get_node("/root/AssetUpdater")
		if updater.has_signal("asset_updated"):
			updater.connect("asset_updated", _on_asset_updated)

	if has_node("/root/SupabaseClient"):
		SupabaseClient.save_synced.connect(_on_save_synced)
		SupabaseClient.capture_verified.connect(_on_capture_verified)
		if not SupabaseClient.is_online_configured():
			_log_event("WARN: Supabase config.cfg missing -> offline mode")

	GameState.world_shifted.connect(_on_world_shifted)
	GameState.body_captured.connect(_on_body_captured)
	_occlusion_checker.set("player_lat_deg", observer_lat_deg)
	_occlusion_checker.set("player_lon_deg", observer_lon_deg)

	if _star_dome.has_method("refresh_sky"):
		var unix_utc: float = Time.get_unix_time_from_system()
		_star_dome.call("refresh_sky", observer_lat_deg, observer_lon_deg, unix_utc, GameState.current_world_id)
		_log_event("StarDome refreshed for '%s'" % GameState.current_world_id)
	else:
		_log_event("ERR: StarDome missing refresh_sky()")


func _unhandled_input(event: InputEvent) -> void:
	if GameState.DEBUG_MODE:
		return
	if event is InputEventScreenTouch:
		_dragging = event.pressed
	elif event is InputEventScreenDrag and _dragging:
		_sensor_mode = "TOUCH_DRAG"
		_cam_rot_deg.x = fposmod(_cam_rot_deg.x + event.relative.x * touch_look_sensitivity, 360.0)
		_cam_rot_deg.y = clampf(_cam_rot_deg.y + event.relative.y * touch_look_sensitivity, -89.0, 89.0)


func _process(delta: float) -> void:
	if GameState.DEBUG_MODE:
		_sensor_mode = "DEBUG_KEYS"
		_cam_rot_deg = CelestialMath.get_debug_orientation(delta, _cam_rot_deg)
		_camera.rotation_degrees = Vector3(_cam_rot_deg.y, -_cam_rot_deg.x, 0.0)
	else:
		_update_mobile_sensors(delta)
		_camera.rotation_degrees = Vector3(_cam_rot_deg.y, -_cam_rot_deg.x, 0.0)

	if show_debug_hud and _debug_label != null:
		_hud_timer += delta
		if _hud_timer >= 0.2:
			_hud_timer = 0.0
			_refresh_debug_hud()


func _update_mobile_sensors(delta: float) -> void:
	var accel: Vector3 = Input.get_accelerometer()
	var mag: Vector3 = Input.get_magnetometer()
	var gyro: Vector3 = Input.get_gyroscope()

	if accel.length_squared() > 0.1 and mag.length_squared() > 0.1:
		var t: float = clampf(delta * sensor_smoothing, 0.0, 1.0)
		if not _sensor_basis_ready:
			_filtered_accel = accel
			_filtered_mag = mag
			_sensor_basis_ready = true
			_log_event("Sensors locked: ACCEL+MAG active")
		else:
			_filtered_accel = _filtered_accel.lerp(accel, t)
			_filtered_mag = _filtered_mag.lerp(mag, t)

		var down: Vector3 = _filtered_accel.normalized()
		var up: Vector3 = -down
		var east: Vector3 = _filtered_mag.cross(down).normalized()
		if east.length_squared() > 0.01:
			var north: Vector3 = down.cross(east).normalized()
			var forward_world: Vector3 = Vector3(-east.z, -up.z, -north.z)
			var target_alt: float = clampf(rad_to_deg(asin(clampf(forward_world.y, -1.0, 1.0))), -89.0, 89.0)
			var target_az: float = fposmod(rad_to_deg(atan2(forward_world.x, forward_world.z)), 360.0)
			_cam_rot_deg.x = rad_to_deg(lerp_angle(deg_to_rad(_cam_rot_deg.x), deg_to_rad(target_az), t))
			_cam_rot_deg.y = lerpf(_cam_rot_deg.y, target_alt, t)
			_sensor_mode = "ACCEL+MAG"
			return

	if gyro.length_squared() > 0.0001 and not _dragging:
		_cam_rot_deg.x = fposmod(_cam_rot_deg.x - rad_to_deg(gyro.y) * delta, 360.0)
		_cam_rot_deg.y = clampf(_cam_rot_deg.y + rad_to_deg(gyro.x) * delta, -89.0, 89.0)
		_sensor_mode = "GYRO_ONLY"
		return

	if not _dragging:
		_sensor_mode = "NO_SENSOR_DATA"


func _create_debug_hud() -> void:
	var layer: CanvasLayer = CanvasLayer.new()
	layer.layer = 100
	add_child(layer)

	var bg: ColorRect = ColorRect.new()
	bg.color = Color(0.0, 0.0, 0.0, 0.55)
	bg.anchor_right = 1.0
	bg.offset_left = 12.0
	bg.offset_top = 12.0
	bg.offset_right = -12.0
	bg.offset_bottom = 220.0
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(bg)

	_debug_label = Label.new()
	_debug_label.position = Vector2(10.0, 8.0)
	_debug_label.add_theme_font_size_override("font_size", 18)
	_debug_label.add_theme_color_override("font_color", Color(0.75, 1.0, 0.75))
	_debug_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.add_child(_debug_label)


func _refresh_debug_hud() -> void:
	var accel: Vector3 = Input.get_accelerometer()
	var mag: Vector3 = Input.get_magnetometer()
	var gyro: Vector3 = Input.get_gyroscope()
	var lines: String = "MODE: %s | AZ: %.1f  ALT: %.1f\n" % [_sensor_mode, _cam_rot_deg.x, _cam_rot_deg.y]
	lines += "A:%.1f  M:%.1f  G:%.2f | World: %s\n" % [accel.length(), mag.length(), gyro.length(), GameState.current_world_id]
	for entry: String in _log_lines:
		lines += "• %s\n" % entry
	_debug_label.text = lines


func _log_event(msg: String) -> void:
	print("[MainSky] %s" % msg)
	_log_lines.append(msg)
	if _log_lines.size() > 5:
		_log_lines.pop_front()


func _on_world_shifted(new_world_id: String) -> void:
	_log_event("World shifted -> %s" % new_world_id)
	if _ui_click_sfx != null and _ui_click_sfx.stream != null:
		_ui_click_sfx.play()
	if _star_dome.has_method("refresh_sky"):
		var unix_utc: float = Time.get_unix_time_from_system()
		_star_dome.call("refresh_sky", observer_lat_deg, observer_lon_deg, unix_utc, new_world_id)


func _on_body_captured(body_id: String) -> void:
	_log_event("Captured: %s" % body_id)


func _on_osm_zone_ready(grid_key: String, parsed_data: Dictionary) -> void:
	_log_event("OSM ready (%s): %d bldg" % [grid_key, (parsed_data.get("buildings", []) as Array).size()])
	if _occlusion_checker.has_method("set_osm_data"):
		_occlusion_checker.call("set_osm_data", parsed_data)


func _on_osm_request_failed(error_msg: String) -> void:
	_log_event("OSM FAIL: %s" % error_msg)


func _on_asset_updated(filename: String, source: String) -> void:
	_log_event("Asset %s <- %s" % [filename, source])


func _on_save_synced(success: bool) -> void:
	_log_event("Save sync: %s" % ("OK" if success else "FAIL"))


func _on_capture_verified(body_id: String, approved: bool) -> void:
	_log_event("Verify %s: %s" % [body_id, "APPROVED" if approved else "REJECTED"])


func _on_target_locked(body_id: String) -> void:
	_log_event("Locked: %s -> CaptureBattle" % body_id)
	if _ui_click_sfx != null and _ui_click_sfx.stream != null:
		_ui_click_sfx.play()
	GameState.fade_to_scene("res://scenes/CaptureBattle.tscn")
