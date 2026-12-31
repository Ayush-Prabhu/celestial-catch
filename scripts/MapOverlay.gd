extends Control

@export var center_lat_deg: float = 13.3409
@export var center_lon_deg: float = 74.7421
@export var pixels_per_meter: float = 1.5
@export var park_color: Color = Color(0.22, 0.65, 0.35, 0.55)
@export var building_color: Color = Color(0.45, 0.45, 0.55, 0.85)
@export var road_color: Color = Color(0.95, 0.85, 0.62, 0.95)
@export var background_color: Color = Color(0.08, 0.10, 0.14, 1.0)

const _EARTH_RADIUS_M: float = 6371000.0

var _osm_data: Dictionary = {"buildings": [], "parks": [], "roads": []}
var _biome_mat: ShaderMaterial
var _planets_data: Dictionary = {}


func _ready() -> void:
	_load_planets_data()
	_setup_biome_shader()
	OSMManager.osm_zone_ready.connect(_on_osm_zone_ready)
	GameState.world_shifted.connect(_on_world_shifted)
	var cached: Dictionary = OSMManager.load_from_cache(OSMManager.get_grid_key(center_lat_deg, center_lon_deg))
	if not cached.is_empty():
		_osm_data = OSMManager.parse_osm_response(cached)
		queue_redraw()


func _load_planets_data() -> void:
	if not FileAccess.file_exists("res://data/planets.json"):
		return
	var file: FileAccess = FileAccess.open("res://data/planets.json", FileAccess.READ)
	if file == null:
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) == TYPE_DICTIONARY:
		_planets_data = parsed


func _setup_biome_shader() -> void:
	var overlay: ColorRect = get_node_or_null("BiomeShaderOverlay") as ColorRect
	if overlay != null and overlay.material is ShaderMaterial:
		_biome_mat = overlay.material as ShaderMaterial
		_apply_biome_palette(GameState.current_world_id)


func _on_world_shifted(new_world_id: String) -> void:
	_apply_biome_palette(new_world_id)


func _apply_biome_palette(world_id: String) -> void:
	if _biome_mat == null or not _planets_data.has(world_id):
		return
	var cfg: Dictionary = _planets_data[world_id]
	var palette: Dictionary = cfg.get("biome_palette", {})
	if palette.is_empty():
		return
	_biome_mat.set_shader_parameter("ground_color", Color.html(str(palette.get("ground", "#8f3f2a"))))
	_biome_mat.set_shader_parameter("road_safe_color", Color.html(str(palette.get("road_safe", "#f4d3a1"))))
	_biome_mat.set_shader_parameter("water_color", Color.html(str(palette.get("water", "#3b231d"))))
	_biome_mat.set_shader_parameter("park_color", Color.html(str(palette.get("park", "#b85c38"))))
	_biome_mat.set_shader_parameter("building_color", Color.html(str(palette.get("building", "#5c2a1e"))))


func _on_osm_zone_ready(_grid_key: String, parsed_data: Dictionary) -> void:
	_osm_data = parsed_data
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), background_color)
	var origin: Vector2 = size * 0.5

	# Draw parks first.
	for p_item: Variant in _osm_data.get("parks", []):
		if typeof(p_item) != TYPE_DICTIONARY:
			continue
		var poly: PackedVector2Array = _project_points(p_item.get("polygon", []), origin)
		if poly.size() >= 3:
			draw_colored_polygon(poly, park_color)

	# Draw roads high-contrast.
	for r_item: Variant in _osm_data.get("roads", []):
		if typeof(r_item) != TYPE_DICTIONARY:
			continue
		var pts: PackedVector2Array = _project_points(r_item.get("points", []), origin)
		if pts.size() >= 2:
			draw_polyline(pts, road_color, 2.5, true)

	# Draw buildings on top.
	for b_item: Variant in _osm_data.get("buildings", []):
		if typeof(b_item) != TYPE_DICTIONARY:
			continue
		var poly: PackedVector2Array = _project_points(b_item.get("polygon", []), origin)
		if poly.size() >= 3:
			draw_colored_polygon(poly, building_color)

	# Player center marker.
	draw_circle(origin, 5.0, Color(0.2, 0.85, 1.0, 1.0))


func _project_points(raw_pts: Variant, origin: Vector2) -> PackedVector2Array:
	var out: PackedVector2Array = PackedVector2Array()
	if typeof(raw_pts) != TYPE_ARRAY:
		return out
	var cos_lat: float = cos(deg_to_rad(center_lat_deg))
	for pt: Variant in raw_pts:
		if typeof(pt) == TYPE_ARRAY and pt.size() >= 2:
			var lat: float = float(pt[0])
			var lon: float = float(pt[1])
			var dx_m: float = deg_to_rad(lon - center_lon_deg) * _EARTH_RADIUS_M * cos_lat
			var dy_m: float = deg_to_rad(lat - center_lat_deg) * _EARTH_RADIUS_M
			out.append(origin + Vector2(dx_m * pixels_per_meter, -dy_m * pixels_per_meter))
	return out
