extends Node3D

@export var dome_radius: float = 100.0
@export var base_star_size: float = 0.25
@export var min_star_scale: float = 0.35
@export var max_star_scale: float = 2.6
@export var home_beacon_size: float = 2.2
@export var home_beacon_color: Color = Color(1.0, 0.92, 0.65, 1.0)
@export var stars_res_path: String = AssetUpdater.get_data_path("stars.json")
@export var stars_cache_path: String = "user://data_cache/stars.json"

var _star_multimesh_instance: MultiMeshInstance3D
var _star_multimesh: MultiMesh
var _home_beacon: MeshInstance3D

var _raw_stars: Array = []
var _last_world_id: String = ""
var _last_lat: float = 0.0
var _last_lon: float = 0.0
var _last_unix_utc: float = 0.0
var _has_sky_params: bool = false
var _is_loading: bool = false
var _is_updating: bool = false
var _pending_refresh: bool = false


func _ready() -> void:
	_setup_multimesh()
	_setup_home_beacon()
	_load_stars_async()


func _setup_multimesh() -> void:
	var quad: QuadMesh = QuadMesh.new()
	quad.size = Vector2(base_star_size, base_star_size)

	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	mat.billboard_keep_scale = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	quad.material = mat

	_star_multimesh = MultiMesh.new()
	_star_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_star_multimesh.use_colors = true
	_star_multimesh.mesh = quad
	_star_multimesh.instance_count = 0

	_star_multimesh_instance = MultiMeshInstance3D.new()
	_star_multimesh_instance.name = "StarsMultiMesh"
	_star_multimesh_instance.multimesh = _star_multimesh
	add_child(_star_multimesh_instance)


func _setup_home_beacon() -> void:
	var sphere: SphereMesh = SphereMesh.new()
	sphere.radius = home_beacon_size * 0.5
	sphere.height = home_beacon_size
	sphere.radial_segments = 16
	sphere.rings = 8

	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = home_beacon_color
	mat.disable_fog = true
	sphere.material = mat

	_home_beacon = MeshInstance3D.new()
	_home_beacon.name = "HomeBeaconSun"
	_home_beacon.mesh = sphere
	add_child(_home_beacon)


func _load_stars_async() -> void:
	if _is_loading:
		return
	_is_loading = true
	WorkerThreadPool.add_task(_load_stars_worker)


func _load_stars_worker() -> void:
	var path_to_read: String = ""
	if FileAccess.file_exists(stars_res_path):
		path_to_read = stars_res_path
	elif FileAccess.file_exists(stars_cache_path):
		path_to_read = stars_cache_path

	var parsed_stars: Array = []
	if not path_to_read.is_empty():
		var file: FileAccess = FileAccess.open(path_to_read, FileAccess.READ)
		if file != null:
			var content: String = file.get_as_text()
			file.close()
			var json_data: Variant = JSON.parse_string(content)
			if typeof(json_data) == TYPE_ARRAY:
				parsed_stars = json_data

	call_deferred("_on_stars_loaded", parsed_stars)


func _on_stars_loaded(stars: Array) -> void:
	_is_loading = false
	_raw_stars = stars
	if _has_sky_params:
		refresh_sky(_last_lat, _last_lon, _last_unix_utc, _last_world_id)


func refresh_sky(lat: float, lon: float, unix_utc: float, world_id: String) -> void:
	var world_changed: bool = (world_id != _last_world_id)
	_last_lat = lat
	_last_lon = lon
	_last_unix_utc = unix_utc
	_last_world_id = world_id
	_has_sky_params = true

	_update_home_beacon(world_id, lat, lon, unix_utc)

	if _raw_stars.is_empty():
		return

	if not world_changed and _star_multimesh.instance_count == _raw_stars.size():
		return

	if _is_updating:
		_pending_refresh = true
		return

	_is_updating = true
	WorkerThreadPool.add_task(
		_recompute_stars_worker.bind(_raw_stars, lat, lon, unix_utc, world_id)
	)


func _recompute_stars_worker(
	stars: Array,
	lat: float,
	lon: float,
	unix_utc: float,
	world_id: String
) -> void:
	var active_stars: Array = stars
	if world_id != "earth":
		active_stars = CelestialMath.shift_star_catalog(stars, 0.0, 0.0, 0.0)

	var count: int = active_stars.size()
	var transforms: Array[Transform3D] = []
	var colors: Array[Color] = []
	transforms.resize(count)
	colors.resize(count)

	for i: int in range(count):
		var star: Variant = active_stars[i]
		if typeof(star) != TYPE_DICTIONARY:
			transforms[i] = Transform3D.IDENTITY
			colors[i] = Color(1.0, 1.0, 1.0, 0.0)
			continue

		var star_dict: Dictionary = star
		var ra: float = float(star_dict.get("ra", 0.0))
		var dec: float = float(star_dict.get("dec", 0.0))
		var mag: float = float(star_dict.get("mag", 6.5))
		var bv: float = float(star_dict.get("bv", 0.0))

		var alt_az: Vector2 = CelestialMath.ra_dec_to_alt_az(ra, dec, lat, lon, unix_utc)
		var pos: Vector3
		if alt_az == Vector2.ZERO:
			# Fallback directly to equatorial RA/Dec dome position when CelestialMath is still stubbed.
			pos = _spherical_to_cartesian(dec, ra, dome_radius)
		else:
			pos = _spherical_to_cartesian(alt_az.y, alt_az.x, dome_radius)

		var mag_t: float = clampf((6.5 - mag) / 8.0, 0.0, 1.0)
		var star_scale: float = lerpf(min_star_scale, max_star_scale, mag_t)
		var basis: Basis = Basis.IDENTITY.scaled(Vector3.ONE * star_scale)
		transforms[i] = Transform3D(basis, pos)

		var brightness: float = lerpf(0.45, 1.0, mag_t)
		var c: Color = _bv_to_color(bv)
		colors[i] = Color(c.r * brightness, c.g * brightness, c.b * brightness, brightness)

	call_deferred("_apply_star_buffers", transforms, colors)


func _apply_star_buffers(transforms: Array[Transform3D], colors: Array[Color]) -> void:
	var count: int = transforms.size()
	if _star_multimesh.instance_count != count:
		_star_multimesh.instance_count = count

	for i: int in range(count):
		_star_multimesh.set_instance_transform(i, transforms[i])
		_star_multimesh.set_instance_color(i, colors[i])

	_is_updating = false
	if _pending_refresh:
		_pending_refresh = false
		refresh_sky(_last_lat, _last_lon, _last_unix_utc, _last_world_id)


func _update_home_beacon(world_id: String, lat: float, lon: float, unix_utc: float) -> void:
	if _home_beacon == null:
		return
	var alt_az: Vector2 = CelestialMath.get_home_beacon_alt_az(world_id, lat, lon, unix_utc)
	_home_beacon.position = _spherical_to_cartesian(alt_az.y, alt_az.x, dome_radius * 0.98)


func _spherical_to_cartesian(alt_deg: float, az_deg: float, radius: float) -> Vector3:
	var alt_rad: float = deg_to_rad(alt_deg)
	var az_rad: float = deg_to_rad(az_deg)
	var cos_alt: float = cos(alt_rad)
	return Vector3(
		radius * cos_alt * sin(az_rad),
		radius * sin(alt_rad),
		-radius * cos_alt * cos(az_rad)
	)


func _bv_to_color(bv: float) -> Color:
	var t: float = clampf(bv, -0.4, 2.0)
	if t < 0.0:
		return Color(0.68, 0.78, 1.0).lerp(Color(0.92, 0.95, 1.0), (t + 0.4) / 0.4)
	if t < 0.5:
		return Color(0.92, 0.95, 1.0).lerp(Color(1.0, 0.98, 0.90), t / 0.5)
	if t < 1.2:
		return Color(1.0, 0.98, 0.90).lerp(Color(1.0, 0.85, 0.65), (t - 0.5) / 0.7)
	return Color(1.0, 0.85, 0.65).lerp(Color(1.0, 0.65, 0.45), (t - 1.2) / 0.8)
