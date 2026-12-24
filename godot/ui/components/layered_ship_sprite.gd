class_name LayeredShipSprite
extends Control
## 共用 8 向分層船模組件（G16 — 嚴格依 1024×1024 Holdout 同畫布原點疊放與純整數錨點對位）。
##
## 由下而上圖層順序：
##   1. stern_wake（水墨 V 型尾跡，長度正比於 sail_hp，停泊態可關閉）
##   2. bow_wave（Naval_FX_BowWave_01/02 交替破浪，停泊態可關閉）
##   3. hull（船體層）
##   4. sail_full / sail_furled（帆層；航行／海戰顯示滿帆＋帆損 Shader，停泊顯示收帆，支援 0.45s 啟收帆過渡）
##   5. flag_top（陣營燕尾旗）
##   6. fx_layer（發砲砲口火光與硝煙，由指定側舷 cannon_ports_* 錨點觸發）

const UIMotion = preload("res://ui/services/ui_motion.gd")

const CANVAS_PX: float = 1024.0
const FURL_TRANSITION_SEC: float = 0.45
const BOB_AMPLITUDE_PX: float = 2.5
const TILT_AMPLITUDE_RAD: float = 0.021  # ~1.2 deg
const BOW_WAVE_SCALE: float = 0.15
const FLAG_BASE_SIZE: float = 0.10
const FX_FLASH_SIZE: float = 0.11
const FX_SMOKE_SIZE: float = 0.16

const SAIL_TIER_INTACT_MIN: int = 75
const SAIL_TIER_LIGHT_MIN: int = 50
const SAIL_TIER_MEDIUM_MIN: int = 25

const FACTION_FLAG_KEYS: Dictionary = {
	"player": "Naval_Flag_Player",
	"merchant": "Naval_Flag_Merchant",
	"pirate": "Naval_Flag_Pirate",
}

const SAIL_DAMAGE_SHADER_CODE: String = (
	"shader_type canvas_item;\n"
	+ "uniform sampler2D damage_mask : source_color;\n"
	+ "uniform float damage_level = 0.0;\n"
	+ "void fragment() {\n"
	+ "\tvec4 base = texture(TEXTURE, UV);\n"
	+ "\tif (base.a < 0.01) {\n"
	+ "\t\tdiscard;\n"
	+ "\t}\n"
	+ "\tif (damage_level <= 0.001) {\n"
	+ "\t\tCOLOR = base * COLOR;\n"
	+ "\t} else {\n"
	+ "\t\tfloat m = texture(damage_mask, UV).r;\n"
	+ "\t\tfloat hole_thr = damage_level;\n"
	+ "\t\tfloat edge_thr = damage_level + 0.08;\n"
	+ "\t\tif (m < hole_thr) {\n"
	+ "\t\t\tdiscard;\n"
	+ "\t\t} else if (m < edge_thr) {\n"
	+ "\t\t\tvec3 scorch = mix(vec3(0.18, 0.12, 0.08), base.rgb, (m - hole_thr) / 0.08);\n"
	+ "\t\t\tCOLOR = vec4(scorch, base.a) * COLOR;\n"
	+ "\t\t} else {\n"
	+ "\t\t\tCOLOR = base * COLOR;\n"
	+ "\t\t}\n"
	+ "\t}\n"
	+ "}\n"
)

var _assets: Object = null
var _ship_type_id: String = "fuchuan"
var _dir_code: String = "SE"
var _faction: String = "player"
var _display_size: float = 160.0
var _sail_hp: int = 100
var _moored: bool = false
var _show_wake: bool = true
var _anchors: Dictionary = {}
var _phase_offset: float = 0.0
var _anim_time: float = 0.0
var _bow_toggle_accum: float = 0.0
var _bow_frame_idx: int = 0
var _highlight_active: bool = false
var _highlight_color: Color = Color(0.95, 0.78, 0.36, 0.90)

var _body_pivot: Control = null
var _wake_node: Node2D = null
var _bow_rect: TextureRect = null
var _hull_rect: TextureRect = null
var _sail_full_rect: TextureRect = null
var _sail_furled_rect: TextureRect = null
var _flag_rect: TextureRect = null
var _fx_layer: Control = null
var _sail_shader_mat: ShaderMaterial = null
var _furl_tween: Tween = null
var _fx_nodes: Array[Dictionary] = []

static var _shared_sail_shader: Shader = null


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_layers()


func _build_layers() -> void:
	if _body_pivot != null:
		return
	_body_pivot = Control.new()
	_body_pivot.name = "BodyPivot"
	_body_pivot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_body_pivot)

	_wake_node = Node2D.new()
	_wake_node.name = "SternWake"
	_wake_node.draw.connect(_on_draw_wake)
	_body_pivot.add_child(_wake_node)

	_bow_rect = _make_tex_rect("BowWave")
	_body_pivot.add_child(_bow_rect)

	_hull_rect = _make_tex_rect("HullLayer")
	_body_pivot.add_child(_hull_rect)

	_sail_full_rect = _make_tex_rect("SailFullLayer")
	if _shared_sail_shader == null:
		_shared_sail_shader = Shader.new()
		_shared_sail_shader.code = SAIL_DAMAGE_SHADER_CODE
	_sail_shader_mat = ShaderMaterial.new()
	_sail_shader_mat.shader = _shared_sail_shader
	_sail_shader_mat.set_shader_parameter("damage_level", 0.0)
	_sail_full_rect.material = _sail_shader_mat
	_body_pivot.add_child(_sail_full_rect)

	_sail_furled_rect = _make_tex_rect("SailFurledLayer")
	_body_pivot.add_child(_sail_furled_rect)

	_flag_rect = _make_tex_rect("FactionFlag")
	_body_pivot.add_child(_flag_rect)

	_fx_layer = Control.new()
	_fx_layer.name = "CannonFxLayer"
	_fx_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_body_pivot.add_child(_fx_layer)


func _make_tex_rect(node_name: String) -> TextureRect:
	var tr := TextureRect.new()
	tr.name = node_name
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	return tr


func configure(
		assets: Object,
		ship_type_id: String,
		dir_code: String,
		faction: String,
		display_size: float,
		moored: bool = false,
		phase_seed: float = 0.0) -> void:
	_build_layers()
	_assets = assets
	_ship_type_id = ship_type_id if not ship_type_id.is_empty() else "fuchuan"
	_dir_code = dir_code.to_upper()
	_faction = faction if FACTION_FLAG_KEYS.has(faction) else "player"
	_display_size = maxf(24.0, display_size)
	_moored = moored
	_show_wake = not moored
	_phase_offset = phase_seed

	custom_minimum_size = Vector2(_display_size, _display_size)
	size = Vector2(_display_size, _display_size)
	_body_pivot.position = Vector2.ZERO
	_body_pivot.size = Vector2(_display_size, _display_size)
	_body_pivot.pivot_offset = Vector2(_display_size * 0.5, _display_size * 0.62)

	for r in [_hull_rect, _sail_full_rect, _sail_furled_rect]:
		r.position = Vector2.ZERO
		r.size = Vector2(_display_size, _display_size)
	_fx_layer.position = Vector2.ZERO
	_fx_layer.size = Vector2(_display_size, _display_size)

	if _assets != null and _sail_shader_mat != null:
		var mask_tex: Texture2D = _assets.call("get_texture", "Naval_FX_SailDamage_Mask") as Texture2D
		if mask_tex != null:
			_sail_shader_mat.set_shader_parameter("damage_mask", mask_tex)

	_refresh_textures_and_anchors()
	_apply_sail_state(false)
	_apply_sail_damage_shader()
	_apply_static_or_anim_pose()


func set_direction(dir_code: String) -> void:
	var dc: String = dir_code.to_upper()
	if dc == _dir_code and not _anchors.is_empty():
		return
	_dir_code = dc
	_refresh_textures_and_anchors()


func set_display_size(display_size: float) -> void:
	var ns: float = maxf(24.0, display_size)
	if absf(ns - _display_size) < 0.5:
		return
	_display_size = ns
	custom_minimum_size = Vector2(_display_size, _display_size)
	size = Vector2(_display_size, _display_size)
	if _body_pivot != null:
		_body_pivot.size = Vector2(_display_size, _display_size)
		_body_pivot.pivot_offset = Vector2(_display_size * 0.5, _display_size * 0.62)
		for r in [_hull_rect, _sail_full_rect, _sail_furled_rect]:
			r.size = Vector2(_display_size, _display_size)
		_fx_layer.size = Vector2(_display_size, _display_size)
		_layout_anchor_children()
		if _wake_node != null:
			_wake_node.queue_redraw()


func set_sail_hp(sail_hp: int) -> void:
	var c: int = clampi(sail_hp, 0, 100)
	if c == _sail_hp:
		return
	_sail_hp = c
	_apply_sail_damage_shader()
	if _wake_node != null:
		_wake_node.queue_redraw()


func set_moored(moored: bool, animated: bool = true) -> void:
	if _moored == moored:
		return
	_moored = moored
	_show_wake = not moored
	_apply_sail_state(animated and not UIMotion.is_instant())
	_layout_anchor_children()
	if _wake_node != null:
		_wake_node.visible = _show_wake
		_wake_node.queue_redraw()


func set_show_wake(show_wake: bool) -> void:
	_show_wake = show_wake
	if _wake_node != null:
		_wake_node.visible = _show_wake
		_wake_node.queue_redraw()
	if _bow_rect != null:
		_bow_rect.visible = _show_wake


func set_target_highlight(active: bool, col: Color = Color(0.95, 0.78, 0.36, 0.92)) -> void:
	_highlight_active = active
	_highlight_color = col
	queue_redraw()


func set_ship_modulate(col: Color) -> void:
	if _body_pivot != null:
		_body_pivot.modulate = col


func set_flag_material(mat: Material) -> void:
	if _flag_rect != null:
		_flag_rect.material = mat


func _refresh_textures_and_anchors() -> void:
	if _assets == null:
		return
	_anchors = _assets.call("get_ship_anchors", _ship_type_id, _dir_code) as Dictionary
	var hull_info: Dictionary = _assets.call("get_ship_layer_info", _ship_type_id, _dir_code, "hull") as Dictionary
	var full_info: Dictionary = _assets.call("get_ship_layer_info", _ship_type_id, _dir_code, "sail_full") as Dictionary
	var furled_info: Dictionary = _assets.call("get_ship_layer_info", _ship_type_id, _dir_code, "sail_furled") as Dictionary

	_hull_rect.texture = hull_info.get("texture", null) as Texture2D
	_hull_rect.flip_h = bool(hull_info.get("flip_h", false))
	_sail_full_rect.texture = full_info.get("texture", null) as Texture2D
	_sail_full_rect.flip_h = bool(full_info.get("flip_h", false))
	_sail_furled_rect.texture = furled_info.get("texture", null) as Texture2D
	_sail_furled_rect.flip_h = bool(furled_info.get("flip_h", false))

	var flag_key: String = String(FACTION_FLAG_KEYS.get(_faction, "Naval_Flag_Player"))
	_flag_rect.texture = _assets.call("get_texture", flag_key) as Texture2D
	_update_bow_wave_tex()
	_layout_anchor_children()
	if _wake_node != null:
		_wake_node.visible = _show_wake
		_wake_node.queue_redraw()


func _update_bow_wave_tex() -> void:
	if _assets == null or _bow_rect == null:
		return
	var bkey: String = "Naval_FX_BowWave_01" if _bow_frame_idx == 0 else "Naval_FX_BowWave_02"
	_bow_rect.texture = _assets.call("get_texture", bkey) as Texture2D


func _layout_anchor_children() -> void:
	if _anchors.is_empty():
		return
	var bow_pos: Vector2 = get_anchor_local("bow_wave")
	var bw_sz: float = _display_size * BOW_WAVE_SCALE
	_bow_rect.size = Vector2(bw_sz, bw_sz)
	_bow_rect.position = bow_pos - Vector2(bw_sz * 0.5, bw_sz * 0.5)
	_bow_rect.visible = _show_wake and not _moored
	_bow_rect.modulate = Color(1.0, 1.0, 1.0, 0.56)

	var flag_pos: Vector2 = get_flag_anchor_local()
	var fl_sz: float = maxf(10.0, _display_size * FLAG_BASE_SIZE)
	_flag_rect.size = Vector2(fl_sz, fl_sz)
	_flag_rect.position = flag_pos - Vector2(fl_sz * 0.12, fl_sz * 0.72)


func get_anchor_local(anchor_name: String) -> Vector2:
	var raw_v: Variant = _anchors.get(anchor_name, null)
	if raw_v is Array and (raw_v as Array).size() >= 2:
		var arr: Array = raw_v as Array
		var s: float = _display_size / CANVAS_PX
		return Vector2(float(arr[0]) * s, float(arr[1]) * s)
	return Vector2(_display_size * 0.5, _display_size * 0.5)


func get_flag_anchor_local() -> Vector2:
	return get_anchor_local("flag_top")


func get_port_positions_local(side_key: String) -> Array:
	var field_name: String = "cannon_ports_starboard" if side_key == "starboard" else "cannon_ports_port"
	var raw_v: Variant = _anchors.get(field_name, [])
	var out: Array = []
	var s: float = _display_size / CANVAS_PX
	if raw_v is Array:
		for pt_v in (raw_v as Array):
			if pt_v is Array and (pt_v as Array).size() >= 2:
				var pt: Array = pt_v as Array
				out.append(Vector2(float(pt[0]) * s, float(pt[1]) * s))
	if out.is_empty():
		out.append(Vector2(_display_size * 0.5, _display_size * 0.62))
	return out


func _apply_sail_state(animated: bool) -> void:
	if _furl_tween != null and _furl_tween.is_valid():
		_furl_tween.kill()
		_furl_tween = null
	var target_full: float = 0.0 if _moored else 1.0
	var target_furled: float = 1.0 if _moored else 0.0
	if not animated:
		_sail_full_rect.modulate.a = target_full
		_sail_full_rect.visible = not _moored
		_sail_furled_rect.modulate.a = target_furled
		_sail_furled_rect.visible = _moored
		return
	_sail_full_rect.visible = true
	_sail_furled_rect.visible = true
	_furl_tween = create_tween()
	_furl_tween.set_parallel(true)
	_furl_tween.tween_property(_sail_full_rect, "modulate:a", target_full, FURL_TRANSITION_SEC).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_furl_tween.tween_property(_sail_furled_rect, "modulate:a", target_furled, FURL_TRANSITION_SEC).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_furl_tween.chain().tween_callback(func() -> void:
		_sail_full_rect.visible = not _moored
		_sail_furled_rect.visible = _moored
	)


func _apply_sail_damage_shader() -> void:
	if _sail_shader_mat == null:
		return
	var lvl: float = 0.0
	if _sail_hp >= SAIL_TIER_INTACT_MIN:
		lvl = 0.0
	elif _sail_hp >= SAIL_TIER_LIGHT_MIN:
		lvl = 0.22
	elif _sail_hp >= SAIL_TIER_MEDIUM_MIN:
		lvl = 0.44
	else:
		lvl = 0.64
	_sail_shader_mat.set_shader_parameter("damage_level", lvl)


func trigger_broadside(side_key: String, dir_to_target: Vector2) -> void:
	if _assets == null or _fx_layer == null:
		return
	var ports: Array = get_port_positions_local(side_key)
	var flash_tex: Texture2D = _assets.call("get_texture", "Naval_FX_MuzzleFlash") as Texture2D
	var smoke_tex: Texture2D = _assets.call("get_texture", "Naval_FX_GunSmoke") as Texture2D
	var norm_dir: Vector2 = dir_to_target.normalized() if dir_to_target.length_squared() > 0.01 else Vector2(1.0, -0.5).normalized()
	var flash_sz: float = maxf(14.0, _display_size * FX_FLASH_SIZE)
	var smoke_sz: float = maxf(20.0, _display_size * FX_SMOKE_SIZE)
	var count: int = mini(3, ports.size())
	var is_inst: bool = UIMotion.is_instant()
	for i in range(count):
		var pt: Vector2 = ports[i] as Vector2
		if flash_tex != null:
			var fl := TextureRect.new()
			fl.texture = flash_tex
			fl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			fl.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			fl.stretch_mode = TextureRect.STRETCH_SCALE
			fl.size = Vector2(flash_sz, flash_sz)
			fl.position = pt - Vector2(flash_sz * 0.5, flash_sz * 0.5)
			fl.rotation = norm_dir.angle()
			_fx_layer.add_child(fl)
			if is_inst:
				fl.modulate.a = 0.85
				_fx_nodes.append({"node": fl, "ttl": 0.25})
			else:
				var tw := fl.create_tween()
				tw.tween_property(fl, "modulate:a", 0.0, 0.26).set_delay(float(i) * 0.04)
				tw.tween_callback(fl.queue_free)
		if smoke_tex != null:
			var sm := TextureRect.new()
			sm.texture = smoke_tex
			sm.mouse_filter = Control.MOUSE_FILTER_IGNORE
			sm.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			sm.stretch_mode = TextureRect.STRETCH_SCALE
			sm.size = Vector2(smoke_sz, smoke_sz)
			sm.position = pt - Vector2(smoke_sz * 0.5, smoke_sz * 0.5) + norm_dir * (smoke_sz * 0.25)
			sm.modulate = Color(1.0, 1.0, 1.0, 0.72)
			_fx_layer.add_child(sm)
			if is_inst:
				_fx_nodes.append({"node": sm, "ttl": 0.5})
			else:
				var tw2 := sm.create_tween()
				tw2.set_parallel(true)
				tw2.tween_property(sm, "position", sm.position + norm_dir * (smoke_sz * 0.9), 0.72).set_delay(float(i) * 0.05)
				tw2.tween_property(sm, "modulate:a", 0.0, 0.75).set_delay(float(i) * 0.05)
				tw2.chain().tween_callback(sm.queue_free)


func clear_fx() -> void:
	for entry in _fx_nodes:
		var n: Node = entry.get("node", null) as Node
		if n != null and is_instance_valid(n):
			n.queue_free()
	_fx_nodes.clear()


func _apply_static_or_anim_pose() -> void:
	if _body_pivot == null:
		return
	if UIMotion.is_instant():
		_body_pivot.position = Vector2.ZERO
		_body_pivot.rotation = 0.0
		return
	var bob_y: float = sin(_anim_time * 1.9 + _phase_offset) * BOB_AMPLITUDE_PX
	var tilt_r: float = sin(_anim_time * 1.3 + _phase_offset * 1.7) * TILT_AMPLITUDE_RAD
	_body_pivot.position = Vector2(0.0, bob_y)
	_body_pivot.rotation = tilt_r


func _process(delta: float) -> void:
	if UIMotion.is_instant():
		_apply_static_or_anim_pose()
		return
	_anim_time += delta
	_apply_static_or_anim_pose()
	if _show_wake and not _moored:
		_bow_toggle_accum += delta
		if _bow_toggle_accum >= 0.36:
			_bow_toggle_accum = 0.0
			_bow_frame_idx = 1 - _bow_frame_idx
			_update_bow_wave_tex()


func _on_draw_wake() -> void:
	if not _show_wake or _moored or _anchors.is_empty():
		return
	var stern: Vector2 = get_anchor_local("stern_wake")
	var bow: Vector2 = get_anchor_local("bow_wave")
	var fwd: Vector2 = bow - stern
	if fwd.length_squared() < 1.0:
		fwd = Vector2(1.0, 0.5)
	var back_dir: Vector2 = -fwd.normalized()
	var perp: Vector2 = Vector2(-back_dir.y, back_dir.x)
	var len_ratio: float = 0.35 + 0.65 * (float(_sail_hp) / 100.0)
	var wake_len: float = _display_size * 0.42 * len_ratio
	var spread: float = _display_size * 0.16 * len_ratio
	var p1: Vector2 = stern + back_dir * wake_len + perp * spread
	var p2: Vector2 = stern + back_dir * wake_len - perp * spread
	var wake_col := Color(0.92, 0.96, 0.95, 0.42)
	var inner_col := Color(0.86, 0.93, 0.92, 0.24)
	_wake_node.draw_line(stern + perp * (_display_size * 0.04), p1, wake_col, maxf(1.5, _display_size * 0.015), true)
	_wake_node.draw_line(stern - perp * (_display_size * 0.04), p2, wake_col, maxf(1.5, _display_size * 0.015), true)
	_wake_node.draw_colored_polygon(PackedVector2Array([stern, p1, p2]), inner_col)


func _draw() -> void:
	if not _highlight_active:
		return
	var center := Vector2(_display_size * 0.5, _display_size * 0.66)
	var rx: float = _display_size * 0.36
	var ry: float = _display_size * 0.15
	var pts := PackedVector2Array()
	var segs: int = 36
	for i in range(segs + 1):
		var a: float = TAU * float(i) / float(segs)
		pts.append(center + Vector2(cos(a) * rx, sin(a) * ry))
	draw_polyline(pts, _highlight_color, 3.0, true)
	draw_polyline(pts, Color(1.0, 0.95, 0.80, 0.55), 1.2, true)
