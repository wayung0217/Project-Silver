shader_type canvas_item;

// G32B 東亞古海圖淡墨水紋與洋流微光著色器（OpenGL3 / Mesa 軟體渲染相容）
// 直接掛載於使用 Sea_Map_EastAsia_Base 之 Sprite2D/TextureRect，依底圖冷暖色自動辨識海域，
// 僅於海面疊加透明淡墨波紋與柔和洋流光澤，不壓暗陸地宣紙底紋。
uniform float u_time = 0.0;
uniform float u_max_alpha = 0.18;
uniform float u_wave_speed = 0.26;
uniform float u_flow_speed = 0.19;
uniform vec2 u_map_size = vec2(3200.0, 2400.0);

void fragment() {
	vec4 base = texture(TEXTURE, UV);
	// 海域為偏冷青灰（G>=R 且 B 較接近 R）；陸地宣紙偏暖赭（R/G 明顯高於 B）。
	float cool_score = (base.b - base.r) + (base.g - base.r) * 0.55;
	float water_mask = smoothstep(-0.14, 0.015, cool_score);
	if (water_mask <= 0.005) {
		discard;
	}

	vec2 wp = UV * u_map_size;
	float t_wave = u_time * u_wave_speed;
	float t_flow = u_time * u_flow_speed;

	// 兩層低頻水墨漣漪
	float u1 = wp.x * 0.0085 + wp.y * 0.0055;
	float v1 = wp.y * 0.0110 - wp.x * 0.0040;
	float wave_a = sin(u1 + t_wave * 2.1 + sin(v1 * 0.65 - t_wave * 1.3) * 1.2);
	float wave_b = cos(v1 * 1.15 - t_wave * 1.7 + sin(u1 * 0.78 + t_wave * 1.1) * 1.0);
	float crest = smoothstep(0.46, 0.96, (wave_a + wave_b) * 0.5);

	// 斜向柔和洋流絲帶（呼應黑潮與季風航流）
	float flow_coord = wp.x * 0.0038 - wp.y * 0.0052;
	float ribbon = smoothstep(0.62, 0.97, sin(flow_coord - t_flow * 2.4 + sin(wp.y * 0.0045 + t_flow) * 1.6));

	vec3 ink_jade = vec3(0.44, 0.57, 0.58);
	vec3 ink_ivory = vec3(0.95, 0.92, 0.84);
	vec3 col = mix(ink_jade, ink_ivory, clamp(crest * 0.55 + ribbon * 0.65, 0.0, 1.0));

	float wave_alpha = crest * 0.58 + ribbon * 0.42;
	float alpha = clamp(wave_alpha * u_max_alpha * water_mask, 0.0, u_max_alpha);
	if (alpha <= 0.003) {
		discard;
	}
	COLOR = vec4(col, alpha);
}
