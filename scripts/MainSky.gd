extends Node3D

@export var observer_lat_deg: float = 13.3409
@export var observer_lon_deg: float = 74.7421
@export var sensor_smoothing: float = 6.0
@export var touch_look_sensitivity: float = 0.2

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


func _ready() -> void:
	if OS.get_name() == "Android":
		OS.request_permissions()

	if _scanner_ui.has_signal("target_locked"):
		_scanner_ui.connect("target_locked", _on_target_locked)

	OSMManager.osm_zone_ready.connect(_on_osm_zone_ready)
	GameState.world_shifted.connect(_on_world_shifted)
	GameState.body_captured.connect(_on_body_captured)
	_occlusion_checker.set("player_lat_deg", observer_lat_deg)
	_occlusion_checker.set("player_lon_deg", observer_lon_deg)

	if _star_dome.has_method("refresh_sky"):
		var unix_utc: float = Time.get_unix_time_from_system()
		_star_dome.call("refresh_sky", observer_lat_deg, observer_lon_deg, unix_utc, GameState.current_world_id)


func _unhandled_input(event: InputEvent) -> void:
	if GameState.DEBUG_MODE:
		return
	# Optional touch-drag fallback so users can still pan manually indoors.
	if event is InputEventScreenTouch:
		_dragging = event.pressed
	elif event is InputEventScreenDrag and _dragging:
		_cam_rot_deg.x = fposmod(_cam_rot_deg.x + event.relative.x * touch_look_sensitivity, 360.0)
		_cam_rot_deg.y = clampf(_cam_rot_deg.y + event.relative.y * touch_look_sensitivity, -89.0, 89.0)


func _process(delta: float) -> void:
	if GameState.DEBUG_MODE:
		_cam_rot_deg = CelestialMath.get_debug_orientation(delta, _cam_rot_deg)
		_camera.rotation_degrees = Vector3(_cam_rot_deg.y, -_cam_rot_deg.x, 0.0)
		return

	_update_mobile_sensors(delta)
	_camera.rotation_degrees = Vector3(_cam_rot_deg.y, -_cam_rot_deg.x, 0.0)


func _update_mobile_sensors(delta: float) -> void:
	var accel: Vector3 = Input.get_accelerometer()
	var mag: Vector3 = Input.get_magnetometer()
	var gyro: Vector3 = Input.get_gyroscope()

	# If accelerometer + magnetometer are available, compute tilt-compensated azimuth & altitude.
	if accel.length_squared() > 0.1 and mag.length_squared() > 0.1:
		var t: float = clampf(delta * sensor_smoothing, 0.0, 1.0)
		if not _sensor_basis_ready:
			_filtered_accel = accel
			_filtered_mag = mag
			_sensor_basis_ready = true
		else:
			_filtered_accel = _filtered_accel.lerp(accel, t)
			_filtered_mag = _filtered_mag.lerp(mag, t)

		var down: Vector3 = _filtered_accel.normalized()
		var up: Vector3 = -down
		var east: Vector3 = _filtered_mag.cross(down).normalized()
		if east.length_squared() > 0.01:
			var north: Vector3 = down.cross(east).normalized()
			# Device forward vector when holding phone upright facing the sky is -Z.
			var forward_world: Vector3 = Vector3(
				-east.z,
				-up.z,
				-north.z
			)
			var target_alt: float = clampf(rad_to_deg(asin(clampf(forward_world.y, -1.0, 1.0))), -89.0, 89.0)
			var target_az: float = fposmod(rad_to_deg(atan2(forward_world.x, forward_world.z)), 360.0)
			_cam_rot_deg.x = rad_to_deg(lerp_angle(deg_to_rad(_cam_rot_deg.x), deg_to_rad(target_az), t))
			_cam_rot_deg.y = lerpf(_cam_rot_deg.y, target_alt, t)
			return

	# Fallback to gyroscope integration if magnetometer is absent.
	if gyro.length_squared() > 0.0001 and not _dragging:
		_cam_rot_deg.x = fposmod(_cam_rot_deg.x - rad_to_deg(gyro.y) * delta, 360.0)
		_cam_rot_deg.y = clampf(_cam_rot_deg.y + rad_to_deg(gyro.x) * delta, -89.0, 89.0)


func _on_world_shifted(new_world_id: String) -> void:
	if _ui_click_sfx != null and _ui_click_sfx.stream != null:
		_ui_click_sfx.play()
	if _star_dome.has_method("refresh_sky"):
		var unix_utc: float = Time.get_unix_time_from_system()
		_star_dome.call("refresh_sky", observer_lat_deg, observer_lon_deg, unix_utc, new_world_id)


func _on_body_captured(body_id: String) -> void:
	print("[MainSky] Planetary Shift unlocked for: %s" % body_id)


func _on_osm_zone_ready(_grid_key: String, parsed_data: Dictionary) -> void:
	if _occlusion_checker.has_method("set_osm_data"):
		_occlusion_checker.call("set_osm_data", parsed_data)


func _on_target_locked(body_id: String) -> void:
	print("[MainSky] Target locked: %s -> launching CaptureBattle.tscn" % body_id)
	if _ui_click_sfx != null and _ui_click_sfx.stream != null:
		_ui_click_sfx.play()
	GameState.fade_to_scene("res://scenes/CaptureBattle.tscn")
