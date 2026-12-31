extends Node3D

@export var observer_lat_deg: float = 13.3409
@export var observer_lon_deg: float = 74.7421

@onready var _camera: Camera3D = $Camera3D
@onready var _star_dome: Node3D = $StarDome
@onready var _scanner_ui: Control = $SkyScannerUI
@onready var _occlusion_checker: Node = $OcclusionChecker
@onready var _ui_click_sfx: AudioStreamPlayer = get_node_or_null("UIClickSFX") as AudioStreamPlayer

var _cam_rot_deg: Vector2 = Vector2(180.0, 20.0)


func _ready() -> void:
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


func _process(delta: float) -> void:
	if GameState.DEBUG_MODE:
		_cam_rot_deg = CelestialMath.get_debug_orientation(delta, _cam_rot_deg)
		_camera.rotation_degrees = Vector3(_cam_rot_deg.y, -_cam_rot_deg.x, 0.0)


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
