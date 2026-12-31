class_name CelestialBody2D
extends RigidBody2D

@export_group("Identity")
@export var body_id: String = ""
@export var body_display_name: String = "Celestial Body"

@export_group("Gravity Well")
@export var gravity_source_enabled: bool = false
@export var gravity_well: Area2D
@export var gravity_well_shape: CollisionShape2D
@export_range(10.0, 2000.0, 1.0) var gravity_well_radius_m: float = 180.0
@export_range(0.0, 100000.0, 10.0) var gravitational_constant_game: float = 4000.0
@export_range(0.1, 10.0, 0.05) var gravity_force_multiplier: float = 1.0
@export_range(1.0, 100.0, 0.5) var minimum_gravity_distance_m: float = 16.0
@export_range(10.0, 100000.0, 10.0) var maximum_gravity_force: float = 2500.0
@export_range(10.0, 10000.0, 10.0) var maximum_gravity_acceleration: float = 600.0
@export_range(10.0, 2000.0, 10.0) var maximum_linear_speed: float = 350.0
@export_flags_2d_physics var gravity_enabled_target_mask: int = 1

@export_group("Shield & Eclipse")
@export_range(0.0, 500.0, 1.0) var shield_max: float = 100.0
@export_range(0.0, 500.0, 1.0) var shield_points: float = 100.0
@export_range(0.0, 50.0, 0.5) var shield_regeneration_per_s: float = 0.0
@export var is_eclipse_occluder: bool = true

var _bodies_in_well: Array[RigidBody2D] = []
var _is_captured: bool = false


func _ready() -> void:
	gravity_scale = 0.0
	shield_points = clampf(shield_points, 0.0, maxf(shield_max, 0.0))

	if gravity_well == null:
		gravity_well = get_node_or_null("GravityWell") as Area2D
	if gravity_well != null:
		if gravity_well_shape == null:
			gravity_well_shape = gravity_well.get_node_or_null("CollisionShape2D") as CollisionShape2D
		gravity_well.monitoring = gravity_source_enabled
		gravity_well.collision_mask = gravity_enabled_target_mask
		if gravity_well_shape != null and gravity_well_shape.shape is CircleShape2D:
			var circle: CircleShape2D = gravity_well_shape.shape as CircleShape2D
			circle.radius = maxf(gravity_well_radius_m, 1.0)
		if not gravity_well.body_entered.is_connected(_on_well_body_entered):
			gravity_well.body_entered.connect(_on_well_body_entered)
		if not gravity_well.body_exited.is_connected(_on_well_body_exited):
			gravity_well.body_exited.connect(_on_well_body_exited)


func _physics_process(delta: float) -> void:
	if _is_captured:
		return

	# Optional shield regeneration.
	if shield_regeneration_per_s > 0.0 and shield_points < shield_max:
		shield_points = minf(shield_max, shield_points + shield_regeneration_per_s * delta)

	# Clamp speed to prevent slingshot instability.
	var max_spd: float = maxf(maximum_linear_speed, 1.0)
	if linear_velocity.length_squared() > max_spd * max_spd:
		linear_velocity = linear_velocity.normalized() * max_spd

	if not gravity_source_enabled:
		return

	var min_dist: float = maxf(minimum_gravity_distance_m, 1.0)
	var max_f: float = maxf(maximum_gravity_force, 1.0)
	var max_a: float = maxf(maximum_gravity_acceleration, 1.0)
	var g_eff: float = maxf(gravitational_constant_game, 0.0)
	var mult: float = maxf(gravity_force_multiplier, 0.0)

	for i: int in range(_bodies_in_well.size() - 1, -1, -1):
		var target: RigidBody2D = _bodies_in_well[i]
		if target == null or not is_instance_valid(target) or target == self or target.freeze:
			if target == null or not is_instance_valid(target):
				_bodies_in_well.remove_at(i)
			continue

		var to_self: Vector2 = global_position - target.global_position
		var dist: float = to_self.length()
		if dist <= 0.0001:
			continue

		var r_eff: float = maxf(dist, min_dist)
		var target_mass: float = maxf(target.mass, 0.001)
		var self_mass: float = maxf(mass, 0.001)
		var force_mag: float = (g_eff * self_mass * target_mass) / (r_eff * r_eff)
		force_mag *= mult
		force_mag = minf(force_mag, max_f)
		force_mag = minf(force_mag, max_a * target_mass)

		var force_vec: Vector2 = (to_self / dist) * force_mag
		target.apply_central_force(force_vec)


func set_gravity_well_enabled(enabled: bool) -> void:
	gravity_source_enabled = enabled
	if gravity_well != null:
		gravity_well.monitoring = enabled


func drain_shield(amount: float) -> void:
	if amount <= 0.0 or _is_captured:
		return
	shield_points = maxf(0.0, shield_points - amount)


func freeze_as_captured() -> void:
	_is_captured = true
	gravity_source_enabled = false
	linear_velocity = Vector2.ZERO
	angular_velocity = 0.0
	freeze = true
	if gravity_well != null:
		gravity_well.monitoring = false


func _on_well_body_entered(body: Node2D) -> void:
	if body == self or not (body is RigidBody2D):
		return
	var rb: RigidBody2D = body as RigidBody2D
	if not _bodies_in_well.has(rb):
		_bodies_in_well.append(rb)


func _on_well_body_exited(body: Node2D) -> void:
	if body is RigidBody2D:
		_bodies_in_well.erase(body as RigidBody2D)
