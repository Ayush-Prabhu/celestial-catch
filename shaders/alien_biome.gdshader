shader_type canvas_item;

uniform vec4 ground_color : source_color = vec4(0.56, 0.25, 0.16, 1.0);
uniform vec4 road_safe_color : source_color = vec4(0.96, 0.83, 0.63, 1.0);
uniform vec4 water_color : source_color = vec4(0.23, 0.14, 0.11, 1.0);
uniform vec4 park_color : source_color = vec4(0.72, 0.36, 0.22, 1.0);
uniform vec4 building_color : source_color = vec4(0.36, 0.16, 0.12, 1.0);
uniform float terrain_noise_scale = 12.0;
uniform float scanline_intensity = 0.08;
uniform float road_safety_boost = 1.35;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

void fragment() {
	vec4 src = texture(TEXTURE, UV);
	float n = hash21(floor(UV * terrain_noise_scale));
	float terrain_mod = 0.92 + n * 0.16;

	// Use source vertex/texture color brightness & channel dominance to tint biome layers.
	float luma = dot(src.rgb, vec3(0.299, 0.587, 0.114));
	vec3 col = ground_color.rgb * terrain_mod;

	// Parks (green dominant in debug map)
	float is_park = step(src.r + 0.05, src.g) * step(src.b + 0.05, src.g);
	// Water (blue dominant in debug map)
	float is_water = step(src.r + 0.05, src.b) * step(src.g + 0.05, src.b);
	// Roads (high-luminance strokes)
	float is_road = smoothstep(0.68, 0.82, luma);
	// Buildings (mid-dark neutral blocks)
	float is_building = (1.0 - is_park) * (1.0 - is_water) * (1.0 - is_road) * smoothstep(0.25, 0.52, luma);

	col = mix(col, park_color.rgb * terrain_mod, is_park);
	col = mix(col, water_color.rgb, is_water);
	col = mix(col, building_color.rgb, is_building);

	// Keep real-world roads unmistakably bright/readable for pedestrian safety.
	vec3 safe_road = clamp(road_safe_color.rgb * road_safety_boost, vec3(0.0), vec3(1.0));
	col = mix(col, safe_road, is_road);

	// Subtle scanline overlay (reduced on roads so readability stays high).
	float scan = sin(UV.y * 240.0) * 0.5 + 0.5;
	float scan_strength = scanline_intensity * (1.0 - is_road * 0.85);
	col *= 1.0 - scan * scan_strength;

	COLOR = vec4(col, src.a * COLOR.a);
}
