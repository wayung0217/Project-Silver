shader_type canvas_item;

// G23 植被與懸掛晾布微風擺動著色器（OpenGL3 / Mesa 軟體渲染相容，底座釘死不漂移）
uniform int region_mode = 0; // 0 = 樹冠上部隨風擺動, 1 = 僅晾布中段局部輕晃
uniform float sway_amplitude = 0.024;
uniform float sway_speed = 1.35;
uniform float phase_offset = 0.0;
uniform float root_pin_y = 0.86;
uniform vec2 cloth_x_range = vec2(0.38, 0.71);
uniform vec2 cloth_y_range = vec2(0.41, 0.57);
uniform float time_override = -1.0;

void fragment() {
	float t = (time_override >= 0.0) ? time_override : TIME;
	vec2 uv = UV;
	float weight = 0.0;

	if (region_mode == 0) {
		// 底座完全鎖死地面，越往樹冠頂端擺幅越柔順
		weight = clamp((root_pin_y - uv.y) / max(0.05, root_pin_y), 0.0, 1.0);
		weight = weight * weight;
		float wave = sin(t * sway_speed + phase_offset + uv.y * 4.2);
		float gust = sin(t * sway_speed * 0.43 + phase_offset * 1.7) * 0.35 + 0.65;
		uv.x -= wave * gust * sway_amplitude * weight;
	} else {
		// 僅針對織布坊簷下懸掛布匹區域做水平輕微拂動，屋脊與基座完全不動
		float mx = smoothstep(cloth_x_range.x, cloth_x_range.x + 0.03, uv.x) * (1.0 - smoothstep(cloth_x_range.y - 0.03, cloth_x_range.y, uv.x));
		float my = smoothstep(cloth_y_range.x, cloth_y_range.x + 0.025, uv.y) * (1.0 - smoothstep(cloth_y_range.y - 0.025, cloth_y_range.y, uv.y));
		float hang = clamp((uv.y - cloth_y_range.x) / max(0.02, cloth_y_range.y - cloth_y_range.x), 0.0, 1.0);
		weight = mx * my * hang;
		float flutter = sin(t * sway_speed + phase_offset + uv.x * 16.0);
		uv.x -= flutter * sway_amplitude * weight;
	}

	vec4 tex = texture(TEXTURE, clamp(uv, vec2(0.001), vec2(0.999)));
	COLOR = tex * COLOR;
}
