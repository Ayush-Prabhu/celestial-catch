extends Node2D

signal target_captured(body_id: String)
signal moon_deployed(moon: CelestialBody2D)
signal eclipse_activated
signal eclipse_deactivated
signal resonance_activated
signal resonance_deactivated

enum BattleState {
	WAITING_FOR_DEPLOYMENT,
	MOON_DEPLOYED,
	ECLIPSE_ACTIVE,
	RESONANCE_ACTIVE,
	CAPTURE_IN_PROGRESS,
	CAPTURED,
}

@export_group("Scene References")
@export var moon_scene: PackedScene
@export var player_deploy_origin: Node2D
@export var earth_body: CelestialBody2D
@export var wild_target: CelestialBody2D
@export var sun_node: Node2D
@export var shadow_ray: RayCast2D
@export var resonance_center: Node2D

@export_group("Deployment")
@export var deploy_action: StringName = &"deploy_moon"
@export var moon_spawn_offset: Vector2 = Vector2.ZERO
@export var initial_moon_velocity: Vector2 = Vector2(0.0, -90.0)
@export var allow_redeploy: bool = false
@export_range(0.0, 10.0, 0.1) var deployment_cooldown_s: float = 0.5

@export_group("Eclipse")
@export var eclipse_enabled: bool = true
@export_range(0.1, 30.0, 0.1) var eclipse_alignment_tolerance_deg: float = 2.0
@export_range(1.0, 200.0, 1.0) var eclipse_alignment_tolerance_m: float = 28.0
@export_range(0.0, 10.0, 0.05) var eclipse_velocity_drag_per_s: float = 1.5
@export_range(0.0, 100.0, 1.0) var eclipse_shield_drain_per_s: float = 20.0

@export_group("Orbital Resonance")
@export var resonance_enabled: bool = true
@export_range(1.0, 5.0, 0.1) var resonance_period_ratio: float = 2.0
@export_range(0.01, 0.5, 0.01) var resonance_ratio_tolerance: float = 0.08
@export_range(0.02, 1.0, 0.02) var resonance_check_interval_s: float = 0.1
@export_range(0.0, 5.0, 0.05) var resonance_confirm_duration_s: float = 0.4
@export_range(1.0, 5.0, 0.05) var resonance_gravity_multiplier: float = 1.8

@export_group("Capture Condition")
@export var target_body_id: String = "mars"
@export_range(10.0, 300.0, 1.0) var capture_radius_m: float = 60.0
@export_range(0.5, 15.0, 0.1) var capture_hold_duration_s: float = 4.0

@export_group("UI References")
@export var status_label: Label
@export var hint_label: Label
@export var capture_progress: ProgressBar

var current_state: BattleState = BattleState.WAITING_FOR_DEPLOYMENT

var _deployed_moon: CelestialBody2D
var _resonance_timer: Timer
var _capture_timer: Timer
var _gravity_hum_sfx: AudioStreamPlayer
var _eclipse_lock_sfx: AudioStreamPlayer
var _capture_success_sfx: AudioStreamPlayer
var _ui_click_sfx: AudioStreamPlayer

var _is_eclipse_active: bool = false
var _is_resonance_active: bool = false
var _is_capture_in_progress: bool = false
var _is_captured: bool = false
var _resonance_hold_time: float = 0.0
var _deploy_cooldown_left: float = 0.0
var _base_moon_multiplier: float = 1.0


func _ready() -> void:
	_resolve_default_nodes()
	_setup_timers()
	if capture_progress != null:
		capture_progress.min_value = 0.0
		capture_progress.max_value = 1.0
		capture_progress.value = 0.0
	_update_ui("Deploy Moon to begin capture.", "Press deploy action or Space to launch.")


func _resolve_default_nodes() -> void:
	if player_deploy_origin == null:
		player_deploy_origin = get_node_or_null("Player/DeployPoint") as Node2D
	if earth_body == null:
		earth_body = get_node_or_null("World/Earth") as CelestialBody2D
	if wild_target == null:
		wild_target = get_node_or_null("World/WildTarget") as CelestialBody2D
	if sun_node == null:
		sun_node = get_node_or_null("World/Sun") as Node2D
	if shadow_ray == null:
		shadow_ray = get_node_or_null("ShadowRay") as RayCast2D
	if resonance_center == null:
		resonance_center = earth_body
	if status_label == null:
		status_label = get_node_or_null("UI/StatusLabel") as Label
	if hint_label == null:
		hint_label = get_node_or_null("UI/HintLabel") as Label
	if capture_progress == null:
		capture_progress = get_node_or_null("UI/CaptureProgress") as ProgressBar
	_gravity_hum_sfx = get_node_or_null("GravityHumSFX") as AudioStreamPlayer
	_eclipse_lock_sfx = get_node_or_null("EclipseLockSFX") as AudioStreamPlayer
	_capture_success_sfx = get_node_or_null("CaptureSuccessSFX") as AudioStreamPlayer
	_ui_click_sfx = get_node_or_null("UIClickSFX") as AudioStreamPlayer


func _setup_timers() -> void:
	_resonance_timer = get_node_or_null("ResonanceTimer") as Timer
	if _resonance_timer == null:
		_resonance_timer = Timer.new()
		_resonance_timer.name = "ResonanceTimer"
		add_child(_resonance_timer)
	_resonance_timer.wait_time = maxf(resonance_check_interval_s, 0.02)
	_resonance_timer.one_shot = false
	if not _resonance_timer.timeout.is_connected(_on_resonance_timer_timeout):
		_resonance_timer.timeout.connect(_on_resonance_timer_timeout)
	_resonance_timer.start()

	_capture_timer = get_node_or_null("CaptureTimer") as Timer
	if _capture_timer == null:
		_capture_timer = Timer.new()
		_capture_timer.name = "CaptureTimer"
		add_child(_capture_timer)
	_capture_timer.wait_time = maxf(capture_hold_duration_s, 0.5)
	_capture_timer.one_shot = true
	if not _capture_timer.timeout.is_connected(_on_capture_timer_timeout):
		_capture_timer.timeout.connect(_on_capture_timer_timeout)


func _unhandled_input(event: InputEvent) -> void:
	if _is_captured:
		return
	var triggered: bool = false
	if InputMap.has_action(deploy_action) and event.is_action_pressed(deploy_action):
		triggered = true
	elif event is InputEventKey:
		var key_ev: InputEventKey = event
		if key_ev.pressed and not key_ev.echo and key_ev.keycode == KEY_SPACE:
			triggered = true

	if triggered:
		deploy_moon()


func deploy_moon() -> bool:
	if _is_captured or _deploy_cooldown_left > 0.0:
		return false
	if _deployed_moon != null and not allow_redeploy:
		return false
	if moon_scene == null:
		_update_ui("Moon scene not assigned.", "Assign moon_scene in the Inspector.")
		return false

	if _deployed_moon != null and is_instance_valid(_deployed_moon):
		_deployed_moon.queue_free()
		_deployed_moon = null

	var instance: Node = moon_scene.instantiate()
	var moon: CelestialBody2D = instance as CelestialBody2D
	if moon == null:
		instance.queue_free()
		_update_ui("Invalid Moon scene.", "Root node must extend CelestialBody2D.")
		return false

	var world_node: Node = get_node_or_null("World")
	if world_node != null:
		world_node.add_child(moon)
	else:
		add_child(moon)

	var spawn_pos: Vector2 = global_position + moon_spawn_offset
	if player_deploy_origin != null:
		spawn_pos = player_deploy_origin.global_position + moon_spawn_offset
	moon.global_position = spawn_pos
	moon.linear_velocity = initial_moon_velocity
	moon.set_gravity_well_enabled(true)

	_deployed_moon = moon
	_base_moon_multiplier = maxf(moon.gravity_force_multiplier, 0.1)
	_deploy_cooldown_left = maxf(deployment_cooldown_s, 0.0)
	_refresh_battle_state()
	if _gravity_hum_sfx != null and _gravity_hum_sfx.stream != null:
		_gravity_hum_sfx.play()
	moon_deployed.emit(moon)
	_update_ui("Moon deployed.", "Hold target inside capture orbit for %.1fs." % capture_hold_duration_s)
	return true


func _physics_process(delta: float) -> void:
	if _deploy_cooldown_left > 0.0:
		_deploy_cooldown_left = maxf(0.0, _deploy_cooldown_left - delta)

	if _is_captured or wild_target == null:
		return

	_update_eclipse(delta)
	_update_capture_check()
	_refresh_battle_state()


func _update_eclipse(delta: float) -> void:
	if not eclipse_enabled or sun_node == null or earth_body == null or _deployed_moon == null:
		_set_eclipse_active(false)
		return

	var aligned: bool = _check_eclipse_alignment(
		sun_node.global_position,
		wild_target.global_position,
		earth_body.global_position,
		_deployed_moon.global_position
	)
	var ray_hit: bool = _check_shadow_ray(sun_node.global_position, wild_target.global_position)
	var active_now: bool = aligned and ray_hit
	_set_eclipse_active(active_now)

	if active_now:
		# Exponential velocity damping: v_new = v_old * exp(-k * dt)
		var damp: float = exp(-maxf(eclipse_velocity_drag_per_s, 0.0) * delta)
		wild_target.linear_velocity *= damp
		wild_target.drain_shield(maxf(eclipse_shield_drain_per_s, 0.0) * delta)


func _check_eclipse_alignment(
	sun_pos: Vector2,
	target_pos: Vector2,
	earth_pos: Vector2,
	moon_pos: Vector2
) -> bool:
	var seg: Vector2 = target_pos - sun_pos
	var seg_len: float = seg.length()
	if seg_len < 1.0:
		return false
	var dir: Vector2 = seg / seg_len
	var angle_tol_rad: float = deg_to_rad(eclipse_alignment_tolerance_deg)

	return (
		_is_body_between_and_aligned(sun_pos, dir, seg_len, earth_pos, angle_tol_rad)
		and _is_body_between_and_aligned(sun_pos, dir, seg_len, moon_pos, angle_tol_rad)
	)


func _is_body_between_and_aligned(
	sun_pos: Vector2,
	dir: Vector2,
	seg_len: float,
	body_pos: Vector2,
	angle_tol_rad: float
) -> bool:
	var rel: Vector2 = body_pos - sun_pos
	var proj: float = rel.dot(dir)
	if proj <= 0.0 or proj >= seg_len:
		return false
	var perp: float = absf(dir.x * rel.y - dir.y * rel.x)
	if perp <= eclipse_alignment_tolerance_m:
		return true
	var angle: float = atan2(perp, maxf(proj, 0.001))
	return angle <= angle_tol_rad


func _check_shadow_ray(sun_pos: Vector2, target_pos: Vector2) -> bool:
	if shadow_ray == null:
		return true
	shadow_ray.global_position = target_pos
	shadow_ray.target_position = shadow_ray.to_local(sun_pos)
	shadow_ray.clear_exceptions()
	if wild_target != null:
		shadow_ray.add_exception(wild_target)
	shadow_ray.force_raycast_update()
	if not shadow_ray.is_colliding():
		return false
	var collider: Object = shadow_ray.get_collider()
	return collider == earth_body or collider == _deployed_moon


func _set_eclipse_active(active: bool) -> void:
	if active == _is_eclipse_active:
		return
	_is_eclipse_active = active
	if active:
		if _eclipse_lock_sfx != null and _eclipse_lock_sfx.stream != null:
			_eclipse_lock_sfx.play()
		eclipse_activated.emit()
	else:
		eclipse_deactivated.emit()


func _on_resonance_timer_timeout() -> void:
	if _is_captured or not resonance_enabled or _deployed_moon == null or wild_target == null:
		_resonance_hold_time = 0.0
		_set_resonance_active(false)
		return

	var ref_pos: Vector2 = resonance_center.global_position if resonance_center != null else Vector2.ZERO
	var ref_vel: Vector2 = Vector2.ZERO
	if resonance_center is RigidBody2D:
		ref_vel = (resonance_center as RigidBody2D).linear_velocity

	var t_moon: float = _orbital_period(_deployed_moon.global_position - ref_pos, _deployed_moon.linear_velocity - ref_vel)
	var t_target: float = _orbital_period(wild_target.global_position - ref_pos, wild_target.linear_velocity - ref_vel)

	if t_moon <= 0.0 or t_target <= 0.0:
		_resonance_hold_time = 0.0
		_set_resonance_active(false)
		return

	var ratio: float = maxf(t_moon, t_target) / minf(t_moon, t_target)
	if absf(ratio - resonance_period_ratio) <= resonance_ratio_tolerance:
		_resonance_hold_time += _resonance_timer.wait_time
		if _resonance_hold_time >= resonance_confirm_duration_s:
			_set_resonance_active(true)
	else:
		_resonance_hold_time = 0.0
		_set_resonance_active(false)


func _orbital_period(r: Vector2, v: Vector2) -> float:
	var r_sq: float = r.length_squared()
	if r_sq < 1.0:
		return 0.0
	var omega: float = (r.x * v.y - r.y * v.x) / r_sq
	if absf(omega) < 1e-5:
		return 0.0
	return TAU / absf(omega)


func _set_resonance_active(active: bool) -> void:
	if active == _is_resonance_active:
		return
	_is_resonance_active = active
	if _deployed_moon != null and is_instance_valid(_deployed_moon):
		if active:
			_deployed_moon.gravity_force_multiplier = _base_moon_multiplier * resonance_gravity_multiplier
		else:
			_deployed_moon.gravity_force_multiplier = _base_moon_multiplier
	if active:
		resonance_activated.emit()
	else:
		resonance_deactivated.emit()


func _update_capture_check() -> void:
	if _deployed_moon == null:
		return
	var dist: float = wild_target.global_position.distance_to(_deployed_moon.global_position)
	if dist <= capture_radius_m:
		if not _is_capture_in_progress:
			_is_capture_in_progress = true
			_capture_timer.wait_time = maxf(capture_hold_duration_s, 0.5)
			_capture_timer.start()
		var elapsed: float = _capture_timer.wait_time - _capture_timer.time_left
		if capture_progress != null:
			capture_progress.value = clampf(elapsed / _capture_timer.wait_time, 0.0, 1.0)
	else:
		if _is_capture_in_progress:
			_is_capture_in_progress = false
			_capture_timer.stop()
		if capture_progress != null:
			capture_progress.value = 0.0


func _on_capture_timer_timeout() -> void:
	if _is_captured:
		return
	_is_captured = true
	_is_capture_in_progress = false
	current_state = BattleState.CAPTURED
	if wild_target != null:
		wild_target.freeze_as_captured()
	if capture_progress != null:
		capture_progress.value = 1.0

	var resolved_id: String = target_body_id
	if resolved_id.is_empty() and wild_target != null:
		resolved_id = wild_target.body_id if not wild_target.body_id.is_empty() else wild_target.name

	_update_ui("TARGET CAPTURED: %s" % resolved_id.to_upper(), "Returning to sky scanner...")
	if _capture_success_sfx != null and _capture_success_sfx.stream != null:
		_capture_success_sfx.play()
	if not GameState.captured_bodies.has(resolved_id):
		GameState.captured_bodies[resolved_id] = {"faces_scanned": 0.0, "total_faces": 4.0}
	target_captured.emit(resolved_id)
	GameState.body_captured.emit(resolved_id)
	get_tree().create_timer(1.5).timeout.connect(func() -> void:
		GameState.fade_to_scene("res://scenes/MainSky.tscn")
	)


func _refresh_battle_state() -> void:
	if _is_captured:
		current_state = BattleState.CAPTURED
	elif _deployed_moon == null:
		current_state = BattleState.WAITING_FOR_DEPLOYMENT
	elif _is_capture_in_progress:
		current_state = BattleState.CAPTURE_IN_PROGRESS
	elif _is_eclipse_active:
		current_state = BattleState.ECLIPSE_ACTIVE
	elif _is_resonance_active:
		current_state = BattleState.RESONANCE_ACTIVE
	else:
		current_state = BattleState.MOON_DEPLOYED

	var tags: Array[String] = []
	if _is_eclipse_active:
		tags.append("ECLIPSE")
	if _is_resonance_active:
		tags.append("RESONANCE 1.8x")
	if _is_capture_in_progress:
		tags.append("CAPTURING")
	if not tags.is_empty():
		_update_ui(" | ".join(tags), "Maintain capture orbit until bar fills.")


func _update_ui(status: String, hint: String) -> void:
	if status_label != null:
		status_label.text = status
	if hint_label != null:
		hint_label.text = hint
