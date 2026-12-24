shader_type canvas_item;

// G23 明代淡墨青綠水面著色器（OpenGL3 / Mesa 軟體渲染相容，純程序波紋、零額外貼圖）
uniform vec2 world_size = vec2(3200.0, 2400.0);
uniform float time_override = -1.0;
uniform float ripple_alpha = 0.24;
uniform float foam_alpha = 0.34;
uniform float ship_ring_alpha = 0.28;
uniform float ship_ring_radius = 74.0;
uniform float foam_band_px = 56.0;
// 岸線距離：dot(world_pos - shore_point, shore_normal) > 0 代表向海側
uniform vec2 shore_point = vec2(1200.0, 1800.0);
uniform vec2 shore_normal = vec2(-0.4472, 0.8944);
uniform int ship_count = 0;
uniform vec2 ship_centers[8];

varying vec2 v_world_pos;

void vertex() {
	v_world_pos = VERTEX;
}

void fragment() {
	float t = (time_override >= 0.0) ? time_override : TIME;
	vec2 wp = v_world_pos;

	// 岸線方向距海距離（負值表示極接近或略越過岸線，柔和淡出）
	float sd = dot(wp - shore_point, normalize(shore_normal));
	float water_mask = smoothstep(-6.0, 18.0, sd);
	if (water_mask <= 0.005) {
		discard;
	}

	// 低頻水墨青綠波紋流動
	float u = wp.x * 0.016 + wp.y * 0.022;
	float v = wp.y * 0.032 - wp.x * 0.010;
	float wave1 = sin(u + t * 0.72 + sin(v * 0.7 - t * 0.35) * 1.4);
	float wave2 = cos(v * 1.25 - t * 0.56 + sin(u * 0.85 + t * 0.42) * 1.1);
	float crest = smoothstep(0.42, 0.96, (wave1 + wave2) * 0.5);

	// 柔和淡墨色調（不刺眼、不覆蓋手繪海面層次）
	vec3 ink_jade = vec3(0.30, 0.42, 0.46);
	vec3 ink_light = vec3(0.84, 0.88, 0.86);
	vec3 col = mix(ink_jade, ink_light, crest * 0.75);
	float alpha = (0.04 + crest * ripple_alpha) * water_mask;

	// 沿駁岸線緩慢拍岸白沫
	float shore_wave = sin(wp.x * 0.035 + wp.y * 0.035 - t * 1.25) * 0.5 + 0.5;
	float dist_edge = abs(sd - (10.0 + shore_wave * 10.0));
	float foam_primary = smoothstep(16.0, 0.0, dist_edge);
	float foam_secondary = smoothstep(foam_band_px, 0.0, sd) * smoothstep(0.55, 0.95, sin(sd * 0.22 - t * 1.3 + wp.x * 0.018));
	float foam = clamp(foam_primary * 0.65 + foam_secondary * 0.45, 0.0, 1.0) * water_mask;
	col = mix(col, vec3(0.93, 0.92, 0.86), foam * 0.82);
	alpha = max(alpha, foam * foam_alpha);

	// 停泊船隻船底低對比同心水波暈紋（最多 8 席）
	float ring_sum = 0.0;
	for (int i = 0; i < 8; i++) {
		if (i >= ship_count) {
			break;
		}
		vec2 dvec = wp - ship_centers[i];
		// 2:1 等角橢圓貼合水面透視
		dvec.y *= 1.85;
		float dist = length(dvec);
		if (dist < ship_ring_radius && dist > 12.0) {
			float fade = (1.0 - dist / ship_ring_radius) * smoothstep(12.0, 22.0, dist);
			float rwave = sin(dist * 0.34 - t * 1.7 + float(i) * 1.3);
			float ring = smoothstep(0.52, 0.96, rwave) * fade;
			ring_sum = max(ring_sum, ring);
		}
	}
	if (ring_sum > 0.005) {
		col = mix(col, vec3(0.94, 0.92, 0.85), ring_sum * 0.78);
		alpha = max(alpha, ring_sum * ship_ring_alpha * water_mask);
	}

	COLOR = vec4(col, clamp(alpha, 0.0, 0.58));
}
