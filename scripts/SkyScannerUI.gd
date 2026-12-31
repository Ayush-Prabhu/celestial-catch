extends Control

signal target_locked(body_id: String)

@export var lock_angle_deg: float = 6.0
@export var scan_hold_seconds: float = 1.5
@export var camera_path: NodePath
@export var occlusion_checker_path: NodePath
@export var observer_lat_deg: float = 13.3409
@export var observer_lon_deg: float = 74.7421
@export var target_bodies: Array[String] = ["mercury", "venus", "mars", "jupiter", "saturn"]

@export var reticle_color_idle: Color = Color(0.55, 0.78, 0.95, 0.75)
@export var reticle_color_locking: Color = Color(1.0, 0.75, 0.25, 0.95)
@export var reticle_color_blocked: Color = Color(0.95, 0.35, 0.30, 0.95)
@export var reticle_radius: float = 44.0

var _camera: Camera3D
var _occlusion_checker: Node

var _signal_label: Label
var _hint_label: Label
var _progress_bar: ProgressBar
var _ping_sfx: AudioStreamPlayer

var _active_target_id: String = ""
var _lock_progress: float = 0.0
var _signal_emitted: bool = false
var _distortion_timer: float = 0.0
var _is_blocked: bool = false
var _blocked_hint: String = ""

const _GLITCH_CHARS: String = "#%&*!?/\\~^"


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	if not camera_path.is_empty():
		_camera = get_node_or_null(camera_path) as Camera3D
	if _camera == null:
		_camera = get_viewport().get_camera_3d()

	if not occlusion_checker_path.is_empty():
		_occlusion_checker = get_node_or_null(occlusion_checker_path)

	_setup_hud()


func _setup_hud() -> void:
	_signal_label = Label.new()
	_signal_label.name = "SignalLabel"
	_signal_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_signal_label.anchors_preset = Control.PRESET_CENTER
	_signal_label.position = Vector2(-140.0, reticle_radius + 14.0)
	_signal_label.size = Vector2(280.0, 28.0)
	_signal_label.text = ""
	add_child(_signal_label)

	_progress_bar = ProgressBar.new()
	_progress_bar.name = "ScanProgressBar"
	_progress_bar.min_value = 0.0
	_progress_bar.max_value = 1.0
	_progress_bar.value = 0.0
	_progress_bar.show_percentage = false
	_progress_bar.anchors_preset = Control.PRESET_CENTER
	_progress_bar.position = Vector2(-80.0, reticle_radius + 46.0)
	_progress_bar.size = Vector2(160.0, 8.0)
	_progress_bar.visible = false
	add_child(_progress_bar)

	_hint_label = Label.new()
	_hint_label.name = "OcclusionHintLabel"
	_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint_label.anchors_preset = Control.PRESET_CENTER
	_hint_label.position = Vector2(-180.0, reticle_radius + 62.0)
	_hint_label.size = Vector2(360.0, 32.0)
	_hint_label.modulate = reticle_color_blocked
	_hint_label.text = ""
	add_child(_hint_label)

	_ping_sfx = AudioStreamPlayer.new()
	_ping_sfx.name = "PingSFX"
	if ResourceLoader.exists("res://assets/audio/ping.wav"):
		_ping_sfx.stream = load("res://assets/audio/ping.wav") as AudioStream
	add_child(_ping_sfx)


func _process(delta: float) -> void:
	if _camera == null:
		_camera = get_viewport().get_camera_3d()
		if _camera == null:
			return

	var cam_alt_az: Vector2 = _get_camera_az_alt()
	var unix_utc: float = Time.get_unix_time_from_system()

	var best_body: String = ""
	var best_angle: float = lock_angle_deg
	var best_target_alt_az: Vector2 = Vector2.ZERO

	for body_id: String in target_bodies:
		if GameState.captured_bodies.has(body_id):
			continue
		var ra_dec: Vector2 = CelestialMath.get_planet_ra_dec(body_id, unix_utc)
		var target_az_alt: Vector2 = CelestialMath.ra_dec_to_alt_az(
			ra_dec.x, ra_dec.y, observer_lat_deg, observer_lon_deg, unix_utc
		)
		var angle_deg: float = _angular_separation_deg(cam_alt_az, target_az_alt)
		if angle_deg <= best_angle:
			best_angle = angle_deg
			best_body = body_id
			best_target_alt_az = target_az_alt

	if best_body.is_empty():
		_active_target_id = ""
		_lock_progress = maxf(0.0, _lock_progress - delta * 2.0)
		_signal_emitted = false
		_is_blocked = false
		_blocked_hint = ""
		_signal_label.text = ""
		_hint_label.text = ""
		_progress_bar.visible = false
		_progress_bar.value = 0.0
		queue_redraw()
		return

	if best_body != _active_target_id:
		_active_target_id = best_body
		_lock_progress = 0.0
		_signal_emitted = false
		if _ping_sfx != null and _ping_sfx.stream != null:
			_ping_sfx.play()

	_check_occlusion(best_target_alt_az)

	_distortion_timer += delta
	_signal_label.text = _distort_text("UNIDENTIFIED SIGNAL", _distortion_timer)

	if _is_blocked:
		_lock_progress = maxf(0.0, _lock_progress - delta * 1.5)
		_hint_label.text = _blocked_hint
		_signal_label.modulate = reticle_color_blocked
	else:
		_lock_progress = minf(1.0, _lock_progress + delta / maxf(scan_hold_seconds, 0.05))
		_hint_label.text = ""
		_signal_label.modulate = reticle_color_locking

	_progress_bar.visible = true
	_progress_bar.value = _lock_progress
	queue_redraw()

	if _lock_progress >= 1.0 and not _signal_emitted:
		_signal_emitted = true
		target_locked.emit(_active_target_id)


func _draw() -> void:
	var center: Vector2 = size * 0.5
	var col: Color = reticle_color_idle
	if not _active_target_id.is_empty():
		col = reticle_color_blocked if _is_blocked else reticle_color_locking

	var pulse: float = 0.0
	if not _active_target_id.is_empty() and not _is_blocked:
		pulse = sin(_distortion_timer * 10.0) * 3.0

	var r: float = reticle_radius + pulse
	draw_arc(center, r, 0.0, TAU, 48, col, 2.0, true)

	# Crosshair ticks
	draw_line(center + Vector2(-r - 8.0, 0.0), center + Vector2(-r + 6.0, 0.0), col, 2.0)
	draw_line(center + Vector2(r - 6.0, 0.0), center + Vector2(r + 8.0, 0.0), col, 2.0)
	draw_line(center + Vector2(0.0, -r - 8.0), center + Vector2(0.0, -r + 6.0), col, 2.0)
	draw_line(center + Vector2(0.0, r - 6.0), center + Vector2(0.0, r + 8.0), col, 2.0)

	# Lock progress arc
	if _lock_progress > 0.0:
		var end_angle: float = -PI * 0.5 + TAU * _lock_progress
		draw_arc(center, r + 6.0, -PI * 0.5, end_angle, 48, col, 4.0, true)


func _check_occlusion(target_az_alt: Vector2) -> void:
	_is_blocked = false
	_blocked_hint = ""
	if _occlusion_checker == null:
		return
	if _occlusion_checker.has_method("check_occlusion"):
		var result: Variant = _occlusion_checker.call("check_occlusion", target_az_alt.x, target_az_alt.y)
		if typeof(result) == TYPE_DICTIONARY:
			var dict: Dictionary = result
			_is_blocked = bool(dict.get("blocked", false))
			_blocked_hint = str(dict.get("hint", "Signal obstructed — move to clearer ground."))


func _get_camera_az_alt() -> Vector2:
	var forward: Vector3 = -_camera.global_transform.basis.z
	forward = forward.normalized()
	var alt_deg: float = rad_to_deg(asin(clampf(forward.y, -1.0, 1.0)))
	var az_deg: float = fposmod(rad_to_deg(atan2(forward.x, -forward.z)), 360.0)
	return Vector2(az_deg, alt_deg)


func _angular_separation_deg(a_az_alt: Vector2, b_az_alt: Vector2) -> float:
	var a_alt: float = deg_to_rad(a_az_alt.y)
	var b_alt: float = deg_to_rad(b_az_alt.y)
	var d_az: float = deg_to_rad(a_az_alt.x - b_az_alt.x)
	var cos_sep: float = sin(a_alt) * sin(b_alt) + cos(a_alt) * cos(b_alt) * cos(d_az)
	return rad_to_deg(acos(clampf(cos_sep, -1.0, 1.0)))


func _distort_text(source: String, time_s: float) -> String:
	var out: String = ""
	var seed_val: int = int(floor(time_s * 8.0))
	for i: int in range(source.length()):
		var ch: String = source[i]
		if ch == " ":
			out += " "
		elif ((seed_val * 31 + i * 17) % 13) == 0:
			out += _GLITCH_CHARS[(seed_val + i) % _GLITCH_CHARS.length()]
		else:
			out += ch
	return out
