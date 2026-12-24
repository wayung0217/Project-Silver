class_name CityLifeLayer
extends RefCounted
## G23 城內景動態生命力模組：
## 1. 純 Shader 水墨動態水面（city_ink_water.gdshader）＋ 拍岸白沫 ＋ 停泊船底同心波紋；
## 2. 真實 Y-Sort 建築／城牆／樹木深度層（Sprite2D 物件池）＋ 微風擺動 Shader（city_breeze_sway.gdshader）；
## 3. 行走市民物件池（CTY_063 1024×1024 精靈圖 4×3 依實測腳底基線裁切，15～40 位沿路巡遊，_process 零配置）；
## 4. 窯爐／灶火建築煙囪淡煙粒子池（掛點偏移統一讀自純整數 city_interior_vfx.json）。

const StrictJson = preload("res://core/io/strict_json.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const VFX_CONFIG_PATH: String = "res://ui/config/city_interior_vfx.json"
const WATER_SHADER_PATH: String = "res://ui/shaders/city_ink_water.gdshader"
const BREEZE_SHADER_PATH: String = "res://ui/shaders/city_breeze_sway.gdshader"

const WORLD_W: float = 3200.0
const WORLD_H: float = 2400.0

var _cfg: Dictionary = {}
var _assets: AssetProvider = null
var _water_shader: Shader = null
var _breeze_shader: Shader = null
var _water_poly: Polygon2D = null
var _water_mat: ShaderMaterial = null
var _ysort_root: Node2D = null
var _smoke_root: Node2D = null
var _flag_breeze_mat: ShaderMaterial = null

var _bldg_pool: Array[Sprite2D] = []
var _bldg_item_ids: Array[String] = []
var _foliage_mats: Dictionary = {}
var _cloth_mats: Dictionary = {}
var _foliage_key_set: Dictionary = {}
var _cloth_asset_key: String = ""
var _smoke_emitters_cfg: Dictionary = {}

var _smoke_pool: Array[CPUParticles2D] = []
var _smoke_tex: ImageTexture = null
var _active_smoke_count: int = 0

var _citizen_pool: Array[Sprite2D] = []
var _citizen_frames: Array = [] # [role][frame_idx] -> AtlasTexture
var _citizen_feet_offset_y: float = -260.0
var _citizen_scale_base: float = 0.21
var _cit_pos: PackedVector2Array = PackedVector2Array()
var _cit_target: PackedVector2Array = PackedVector2Array()
var _cit_cur_cell: PackedInt32Array = PackedInt32Array()
var _cit_prev_cell: PackedInt32Array = PackedInt32Array()
var _cit_target_cell: PackedInt32Array = PackedInt32Array()
var _cit_speed: PackedFloat32Array = PackedFloat32Array()
var _cit_role: PackedInt32Array = PackedInt32Array()
var _cit_phase: PackedFloat32Array = PackedFloat32Array()
var _cit_active: int = 0
var _cit_anim_fps: float = 6.0
var _cit_time_accum: float = 0.0
var _cit_rng_state: int = 20260423

var _cell_world_pos: PackedVector2Array = PackedVector2Array()
var _cell_neighbors: Array = [] # Array of PackedInt32Array
var _cur_sprite_scale: float = 0.625


func _init() -> void:
	_load_config()
	_load_shaders()


func _load_config() -> void:
	var f: FileAccess = FileAccess.open(VFX_CONFIG_PATH, FileAccess.READ)
	if f == null:
		push_warning("CityLifeLayer: 無法開啟 %s" % VFX_CONFIG_PATH)
		return
	var txt: String = f.get_as_text()
	f.close()
	var parsed: Dictionary = StrictJson.parse(txt, false)
	if bool(parsed.get("ok", false)) and parsed.get("value", null) is Dictionary:
		_cfg = parsed["value"] as Dictionary
	else:
		push_warning("CityLifeLayer: 解析 %s 失敗" % VFX_CONFIG_PATH)

	var breeze_cfg: Dictionary = _cfg.get("breeze", {}) as Dictionary
	_cloth_asset_key = String(breeze_cfg.get("cloth_asset_key", "City_Ming_Wks_T2_Cloth_2x2"))
	_foliage_key_set.clear()
	for fk_v in (breeze_cfg.get("foliage_asset_keys", []) as Array):
		_foliage_key_set[String(fk_v)] = true

	var smoke_cfg: Dictionary = _cfg.get("smoke", {}) as Dictionary
	_smoke_emitters_cfg = smoke_cfg.get("emitters_by_asset_key", {}) as Dictionary


func _load_shaders() -> void:
	if ResourceLoader.exists(WATER_SHADER_PATH):
		_water_shader = load(WATER_SHADER_PATH) as Shader
	if ResourceLoader.exists(BREEZE_SHADER_PATH):
		_breeze_shader = load(BREEZE_SHADER_PATH) as Shader


func setup(p_assets: AssetProvider, water_parent: Node, ysort_parent: Node, smoke_parent: Node) -> void:
	_assets = p_assets

	# 1. 水墨水面 Shader 圖層（位於底圖之上、駁岸與船隊之下）
	_water_poly = Polygon2D.new()
	_water_poly.name = "CityWaterShaderOverlay"
	_water_poly.color = Color(1.0, 1.0, 1.0, 1.0)
	_water_poly.add_to_group("ui_decorative")
	if _water_shader != null:
		_water_mat = ShaderMaterial.new()
		_water_mat.shader = _water_shader
		var wcfg: Dictionary = _cfg.get("water", {}) as Dictionary
		_water_mat.set_shader_parameter("world_size", Vector2(WORLD_W, WORLD_H))
		_water_mat.set_shader_parameter("ripple_alpha", float(int(wcfg.get("ripple_alpha_pct", 24))) / 100.0)
		_water_mat.set_shader_parameter("foam_alpha", float(int(wcfg.get("foam_alpha_pct", 34))) / 100.0)
		_water_mat.set_shader_parameter("ship_ring_alpha", float(int(wcfg.get("ship_ring_alpha_pct", 28))) / 100.0)
		_water_mat.set_shader_parameter("ship_ring_radius", float(int(wcfg.get("ship_ring_radius_px", 74))))
		_water_mat.set_shader_parameter("foam_band_px", float(int(wcfg.get("foam_band_px", 56))))
		_water_mat.set_shader_parameter("time_override", 1.8 if UIMotion.is_instant() else -1.0)
		_water_poly.material = _water_mat
	water_parent.add_child(_water_poly)

	# 2. 真實 Y-Sort 建築／城牆／樹木／行走市民共用圖層
	_ysort_root = Node2D.new()
	_ysort_root.name = "CityYSortLayer"
	_ysort_root.y_sort_enabled = true
	_ysort_root.add_to_group("ui_decorative")
	ysort_parent.add_child(_ysort_root)

	# 3. 獨立淡煙圖層（位於屋脊之上、避免半切煙頭）
	_smoke_root = Node2D.new()
	_smoke_root.name = "CitySmokeLayer"
	_smoke_root.add_to_group("ui_decorative")
	smoke_parent.add_child(_smoke_root)

	# 4. 船隊旗幟共用微風材質
	if _breeze_shader != null:
		var bc: Dictionary = _cfg.get("breeze", {}) as Dictionary
		_flag_breeze_mat = ShaderMaterial.new()
		_flag_breeze_mat.shader = _breeze_shader
		_flag_breeze_mat.set_shader_parameter("region_mode", 0)
		_flag_breeze_mat.set_shader_parameter("sway_amplitude", float(int(bc.get("cloth_amplitude_permille", 16))) / 1000.0)
		_flag_breeze_mat.set_shader_parameter("sway_speed", float(int(bc.get("cloth_speed_permille", 1650))) / 1000.0)
		_flag_breeze_mat.set_shader_parameter("root_pin_y", 0.92)
		_flag_breeze_mat.set_shader_parameter("time_override", 1.4 if UIMotion.is_instant() else -1.0)

	_init_smoke_pool()
	_init_citizen_pool()


func _make_soft_smoke_texture(px: int) -> ImageTexture:
	var s: int = maxi(8, px)
	var img: Image = Image.create(s, s, false, Image.FORMAT_RGBA8)
	var ctr: float = float(s - 1) * 0.5
	var inv_r: float = 1.0 / maxf(1.0, ctr)
	for y in range(s):
		for x in range(s):
			var dx: float = (float(x) - ctr) * inv_r
			var dy: float = (float(y) - ctr) * inv_r
			var d: float = sqrt(dx * dx + dy * dy)
			var a: float = clampf(1.0 - d, 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			img.set_pixel(x, y, Color(0.84, 0.83, 0.79, a))
	return ImageTexture.create_from_image(img)


func _init_smoke_pool() -> void:
	var sc: Dictionary = _cfg.get("smoke", {}) as Dictionary
	var max_emit: int = int(sc.get("max_emitters", 24))
	var amount: int = int(sc.get("particle_amount", 8))
	var life_sec: float = float(int(sc.get("lifetime_ms", 2800))) / 1000.0
	var rise_v: float = float(int(sc.get("rise_px_per_sec", 18)))
	var drift_x: float = float(int(sc.get("drift_x_px_per_sec", 6)))
	var sc_min: float = float(int(sc.get("scale_min_permille", 650))) / 1000.0
	var sc_max: float = float(int(sc.get("scale_max_permille", 1450))) / 1000.0
	var alpha_v: float = float(int(sc.get("alpha_pct", 30))) / 100.0
	var tex_px: int = int(sc.get("texture_px", 32))

	_smoke_tex = _make_soft_smoke_texture(tex_px)
	var grad := Gradient.new()
	grad.set_color(0, Color(0.56, 0.54, 0.50, 0.0))
	grad.add_point(0.18, Color(0.54, 0.52, 0.48, alpha_v))
	grad.add_point(0.62, Color(0.66, 0.64, 0.60, alpha_v * 0.58))
	grad.set_color(grad.get_point_count() - 1, Color(0.82, 0.80, 0.76, 0.0))

	_smoke_pool.clear()
	for i in range(max_emit):
		var cp := CPUParticles2D.new()
		cp.name = "ChimneySmoke_%d" % i
		cp.texture = _smoke_tex
		cp.amount = amount
		cp.lifetime = life_sec
		cp.preprocess = 2.2
		cp.local_coords = true
		cp.emitting = false
		cp.visible = false
		cp.direction = Vector2(drift_x, -rise_v).normalized()
		cp.spread = 22.0
		cp.gravity = Vector2(drift_x * 0.65, -4.0)
		cp.initial_velocity_min = rise_v * 0.72
		cp.initial_velocity_max = rise_v * 1.15
		cp.scale_amount_min = sc_min
		cp.scale_amount_max = sc_max
		cp.color_ramp = grad
		_smoke_root.add_child(cp)
		_smoke_pool.append(cp)


func _init_citizen_pool() -> void:
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var pool_max: int = int(cc.get("pool_max", 40))
	var sheet_key: String = String(cc.get("sheet_key", "City_Ming_Anim_Citizens_Sheet"))
	var frame_w: int = int(cc.get("frame_width", 256))
	var crop_h: int = int(cc.get("row_crop_height", 272))
	var col_cnt: int = int(cc.get("col_count", 4))
	var base_h: float = float(int(cc.get("sprite_draw_height_base_px", 56)))
	var spd_min: float = float(int(cc.get("speed_world_px_per_sec_min", 22)))
	var spd_max: float = float(int(cc.get("speed_world_px_per_sec_max", 36)))
	_cit_anim_fps = float(maxi(1, int(cc.get("anim_fps", 6))))
	_citizen_scale_base = base_h / maxf(1.0, float(crop_h))
	_citizen_feet_offset_y = -float(crop_h) * 0.96

	_citizen_frames.clear()
	var sheet_tex: Texture2D = _assets.get_texture(sheet_key) if _assets != null else null
	var row_defs: Array = cc.get("row_defs", []) as Array
	if sheet_tex != null:
		for r_v in row_defs:
			var rd: Dictionary = r_v
			var y_top: int = int(rd.get("y_top", 0))
			var row_arr: Array = []
			for c in range(col_cnt):
				var at := AtlasTexture.new()
				at.atlas = sheet_tex
				at.region = Rect2(float(c * frame_w), float(y_top), float(frame_w), float(crop_h))
				row_arr.append(at)
			_citizen_frames.append(row_arr)

	_cit_pos.resize(pool_max)
	_cit_target.resize(pool_max)
	_cit_cur_cell.resize(pool_max)
	_cit_prev_cell.resize(pool_max)
	_cit_target_cell.resize(pool_max)
	_cit_speed.resize(pool_max)
	_cit_role.resize(pool_max)
	_cit_phase.resize(pool_max)
	_citizen_pool.clear()

	var spd_span: float = maxf(1.0, spd_max - spd_min)
	for i in range(pool_max):
		var sp := Sprite2D.new()
		sp.name = "CitizenWalker_%d" % i
		sp.centered = false
		sp.offset = Vector2(-float(frame_w) * 0.5, _citizen_feet_offset_y)
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		_ysort_root.add_child(sp)
		_citizen_pool.append(sp)
		# 依權重決定角色列（平民 50 / 商賈 30 / 挑夫 20）
		var role_mod: int = i % 10
		var role_idx: int = 0
		if role_mod >= 8:
			role_idx = 2
		elif role_mod >= 5:
			role_idx = 1
		if not _citizen_frames.is_empty():
			role_idx = role_idx % _citizen_frames.size()
		_cit_role[i] = role_idx
		_cit_speed[i] = spd_min + float((i * 37) % 100) / 100.0 * spd_span
		_cit_phase[i] = float(i) * 0.618
		_cit_cur_cell[i] = -1
		_cit_prev_cell[i] = -1
		_cit_target_cell[i] = -1


func _grid_to_world_tpl(tpl: Dictionary, gx: float, gy: float) -> Vector2:
	var ox: float = float(tpl.get("origin_x", 1600))
	var oy: float = float(tpl.get("origin_y", -488))
	var sx: float = float(tpl.get("iso_step_x", 40))
	var sy: float = float(tpl.get("iso_step_y", 20))
	return Vector2(ox + (gx - gy) * sx, oy + (gx + gy) * sy)


func sync_water(tpl: Dictionary, ship_centers: Array) -> void:
	if _water_poly == null or tpl.is_empty():
		return
	var cols: int = int(tpl.get("cols", 74))
	var rows: int = int(tpl.get("rows", 74))
	var w_axis: String = String(tpl.get("water_axis", "gy"))
	var w_min: float = float(tpl.get("water_min_index", 62))

	var p0: Vector2
	var p1: Vector2
	var p2: Vector2
	var p3: Vector2
	var sea_sample: Vector2
	if w_axis == "gx":
		p0 = _grid_to_world_tpl(tpl, w_min, -12.0)
		p1 = _grid_to_world_tpl(tpl, float(cols + 18), -12.0)
		p2 = _grid_to_world_tpl(tpl, float(cols + 18), float(rows + 18))
		p3 = _grid_to_world_tpl(tpl, w_min, float(rows + 18))
		sea_sample = _grid_to_world_tpl(tpl, w_min + 1.0, 0.0) - _grid_to_world_tpl(tpl, w_min, 0.0)
	else:
		p0 = _grid_to_world_tpl(tpl, -12.0, w_min)
		p1 = _grid_to_world_tpl(tpl, float(cols + 18), w_min)
		p2 = _grid_to_world_tpl(tpl, float(cols + 18), float(rows + 18))
		p3 = _grid_to_world_tpl(tpl, -12.0, float(rows + 18))
		sea_sample = _grid_to_world_tpl(tpl, 0.0, w_min + 1.0) - _grid_to_world_tpl(tpl, 0.0, w_min)

	_water_poly.polygon = PackedVector2Array([p0, p1, p2, p3])
	if _water_mat != null:
		var edge_dir: Vector2 = (p1 - p0).normalized() if w_axis == "gy" else (p3 - p0).normalized()
		var n_vec: Vector2 = (sea_sample - edge_dir * sea_sample.dot(edge_dir)).normalized()
		_water_mat.set_shader_parameter("shore_point", p0)
		_water_mat.set_shader_parameter("shore_normal", n_vec)
		_water_mat.set_shader_parameter("time_override", 1.8 if UIMotion.is_instant() else -1.0)
		update_water_ship_ripples(ship_centers)


func update_water_ship_ripples(ship_centers: Array) -> void:
	if _water_mat == null:
		return
	var max_r: int = int((_cfg.get("water", {}) as Dictionary).get("max_ship_ripples", 8))
	var cnt: int = mini(ship_centers.size(), mini(max_r, 8))
	var arr: Array[Vector2] = []
	arr.resize(8)
	for i in range(8):
		if i < cnt:
			arr[i] = ship_centers[i] as Vector2
		else:
			arr[i] = Vector2(-9999.0, -9999.0)
	_water_mat.set_shader_parameter("ship_count", cnt)
	_water_mat.set_shader_parameter("ship_centers", arr)


func _breeze_material_for(asset_key: String, phase_seed: float) -> ShaderMaterial:
	if _breeze_shader == null:
		return null
	var bc: Dictionary = _cfg.get("breeze", {}) as Dictionary
	var is_instant: bool = UIMotion.is_instant()
	var t_ovr: float = 1.4 if is_instant else -1.0
	if _foliage_key_set.has(asset_key):
		var bucket: int = int(absf(phase_seed * 10.0)) % 6
		var mkey: String = "f_%d_%s" % [bucket, "i" if is_instant else "l"]
		if not _foliage_mats.has(mkey):
			var sm := ShaderMaterial.new()
			sm.shader = _breeze_shader
			sm.set_shader_parameter("region_mode", 0)
			sm.set_shader_parameter("sway_amplitude", float(int(bc.get("foliage_amplitude_permille", 24))) / 1000.0)
			sm.set_shader_parameter("sway_speed", float(int(bc.get("foliage_speed_permille", 1350))) / 1000.0)
			sm.set_shader_parameter("root_pin_y", float(int(bc.get("foliage_root_pin_permille", 860))) / 1000.0)
			sm.set_shader_parameter("phase_offset", float(bucket) * 1.047)
			sm.set_shader_parameter("time_override", t_ovr)
			_foliage_mats[mkey] = sm
		return _foliage_mats[mkey] as ShaderMaterial
	if asset_key == _cloth_asset_key:
		var cb: int = int(absf(phase_seed * 10.0)) % 4
		var ckey: String = "c_%d_%s" % [cb, "i" if is_instant else "l"]
		if not _cloth_mats.has(ckey):
			var csm := ShaderMaterial.new()
			csm.shader = _breeze_shader
			csm.set_shader_parameter("region_mode", 1)
			csm.set_shader_parameter("sway_amplitude", float(int(bc.get("cloth_amplitude_permille", 16))) / 1000.0)
			csm.set_shader_parameter("sway_speed", float(int(bc.get("cloth_speed_permille", 1650))) / 1000.0)
			csm.set_shader_parameter("cloth_x_range", Vector2(
				float(int(bc.get("cloth_region_x_min_permille", 380))) / 1000.0,
				float(int(bc.get("cloth_region_x_max_permille", 710))) / 1000.0
			))
			csm.set_shader_parameter("cloth_y_range", Vector2(
				float(int(bc.get("cloth_region_y_min_permille", 410))) / 1000.0,
				float(int(bc.get("cloth_region_y_max_permille", 570))) / 1000.0
			))
			csm.set_shader_parameter("phase_offset", float(cb) * 1.37)
			csm.set_shader_parameter("time_override", t_ovr)
			_cloth_mats[ckey] = csm
		return _cloth_mats[ckey] as ShaderMaterial
	return null


func sync_draw_items(draw_items: Array, sprite_scale_permille: int, hovered_bldg_id: String) -> void:
	if _ysort_root == null or _assets == null:
		return
	var g_scale: float = float(sprite_scale_permille) / 1000.0
	_cur_sprite_scale = g_scale
	var needed: int = draw_items.size()
	while _bldg_pool.size() < needed:
		var sp := Sprite2D.new()
		sp.name = "YSortItem_%d" % _bldg_pool.size()
		sp.centered = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		_ysort_root.add_child(sp)
		_bldg_pool.append(sp)
		_bldg_item_ids.append("")

	var smoke_idx: int = 0
	var max_smoke: int = _smoke_pool.size()

	for i in range(needed):
		var item: Dictionary = draw_items[i] as Dictionary
		var key: String = String(item["key"])
		var t: Texture2D = _assets.get_texture(key)
		var sp: Sprite2D = _bldg_pool[i]
		if t == null:
			sp.visible = false
			_bldg_item_ids[i] = ""
			continue
		var cfg: Dictionary = item["cfg"] as Dictionary
		var sc: float = (float(cfg["scale_num"]) / float(cfg["scale_den"])) * g_scale
		var ax: float = float(cfg["anchor_x"])
		var ay: float = float(cfg["anchor_y"])
		var flip_h: bool = bool(item["flip_h"])
		var anchor: Vector2 = item["anchor"] as Vector2
		var sub_ord: int = int(item.get("sub", 10))
		var bid: String = String(item.get("bldg_id", ""))

		sp.texture = t
		sp.offset = Vector2(-ax, -ay)
		sp.position = Vector2(anchor.x, anchor.y + float(sub_ord) * 0.01)
		sp.scale = Vector2(-sc if flip_h else sc, sc)
		sp.modulate = Color(1.06, 1.04, 0.96, 1.0) if (not bid.is_empty() and bid == hovered_bldg_id) else Color(1.0, 1.0, 1.0, 1.0)
		sp.material = _breeze_material_for(key, anchor.x * 0.013 + anchor.y * 0.017)
		sp.visible = true
		_bldg_item_ids[i] = bid

		# 掛載窯爐／灶火建築煙囪淡煙（取自純整數 city_interior_vfx.json）
		if smoke_idx < max_smoke and _smoke_emitters_cfg.has(key):
			var offsets: Array = _smoke_emitters_cfg[key] as Array
			for off_v in offsets:
				if smoke_idx >= max_smoke:
					break
				var off_arr: Array = off_v as Array
				var dx_px: float = float(int(off_arr[0]))
				var dy_px: float = float(int(off_arr[1]))
				var world_dx: float = (-dx_px if flip_h else dx_px) * sc
				var world_dy: float = dy_px * sc
				var cp: CPUParticles2D = _smoke_pool[smoke_idx]
				cp.position = Vector2(anchor.x + world_dx, anchor.y + world_dy)
				cp.scale = Vector2(g_scale, g_scale)
				cp.visible = true
				if not cp.emitting:
					cp.emitting = true
				smoke_idx += 1

	for j in range(needed, _bldg_pool.size()):
		_bldg_pool[j].visible = false
		_bldg_item_ids[j] = ""

	_active_smoke_count = smoke_idx
	for s_i in range(smoke_idx, max_smoke):
		var cp_off: CPUParticles2D = _smoke_pool[s_i]
		cp_off.emitting = false
		cp_off.visible = false


func update_hovered_building(hovered_bldg_id: String) -> void:
	for i in range(_bldg_pool.size()):
		var sp: Sprite2D = _bldg_pool[i]
		if not sp.visible:
			continue
		var bid: String = _bldg_item_ids[i]
		sp.modulate = Color(1.06, 1.04, 0.96, 1.0) if (not bid.is_empty() and bid == hovered_bldg_id) else Color(1.0, 1.0, 1.0, 1.0)


func sync_citizens(tpl: Dictionary, road_map: Dictionary, population: int, sprite_scale_permille: int) -> void:
	if _ysort_root == null or tpl.is_empty():
		return
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var min_act: int = int(cc.get("min_active", 15))
	var max_act: int = int(cc.get("max_active", 40))
	var pop_per: int = maxi(1, int(cc.get("pop_per_citizen", 80)))
	var desired: int = clampi(int(population / pop_per), min_act, mini(max_act, _citizen_pool.size()))
	_cit_active = desired

	# 建置可步行路網圖（道路＋廣場＋駁岸）
	var walkable: Dictionary = {}
	var plaza_map: Dictionary = tpl.get("plaza_reserved", {}) as Dictionary
	var quay_map: Dictionary = tpl.get("quay_cells", {}) as Dictionary
	for rk_v in road_map.keys():
		walkable[int(rk_v)] = true
	for pk_v in plaza_map.keys():
		walkable[int(pk_v)] = true
	for qk_v in quay_map.keys():
		walkable[int(qk_v)] = true

	var keys: Array = walkable.keys()
	keys.sort()
	var key_to_idx: Dictionary = {}
	var cell_cnt: int = keys.size()
	_cell_world_pos.resize(cell_cnt)
	_cell_neighbors.clear()
	_cell_neighbors.resize(cell_cnt)
	for i in range(cell_cnt):
		var k: int = int(keys[i])
		key_to_idx[k] = i
		var gx: int = k & 0xFFFF
		var gy: int = k >> 16
		_cell_world_pos[i] = _grid_to_world_tpl(tpl, float(gx) + 0.5, float(gy) + 0.5)

	for i in range(cell_cnt):
		var k2: int = int(keys[i])
		var gx2: int = k2 & 0xFFFF
		var gy2: int = k2 >> 16
		var nbrs := PackedInt32Array()
		var offs: Array = [[0, -1], [1, 0], [0, 1], [-1, 0]]
		for ov in offs:
			var nx: int = gx2 + int(ov[0])
			var ny: int = gy2 + int(ov[1])
			var nk: int = (ny << 16) | (nx & 0xFFFF)
			if key_to_idx.has(nk):
				nbrs.append(int(key_to_idx[nk]))
		_cell_neighbors[i] = nbrs

	var c_sc: float = _citizen_scale_base * (float(sprite_scale_permille) / 1000.0)
	if cell_cnt == 0:
		for ci in range(_citizen_pool.size()):
			_citizen_pool[ci].visible = false
		return

	# 確定性散佈初始化（物件池原地復用）
	for ci in range(_citizen_pool.size()):
		var sp: Sprite2D = _citizen_pool[ci]
		if ci >= _cit_active:
			sp.visible = false
			continue
		var start_idx: int = (ci * 17 + 5) % cell_cnt
		var cur_i: int = _cit_cur_cell[ci]
		if cur_i < 0 or cur_i >= cell_cnt:
			cur_i = start_idx
			_cit_cur_cell[ci] = cur_i
			_cit_prev_cell[ci] = -1
			_cit_pos[ci] = _cell_world_pos[cur_i]
			var next_i: int = _pick_next_cell(cur_i, -1)
			_cit_target_cell[ci] = next_i
			_cit_target[ci] = _cell_world_pos[next_i]
		sp.scale = Vector2(c_sc, c_sc)
		sp.position = _cit_pos[ci]
		var target_dx: float = _cit_target[ci].x - _cit_pos[ci].x
		sp.flip_h = (target_dx < -0.1)
		if not _citizen_frames.is_empty():
			var role_arr: Array = _citizen_frames[_cit_role[ci]] as Array
			var frame_idx: int = int(floorf(_cit_phase[ci] * 4.0)) % role_arr.size()
			sp.texture = role_arr[frame_idx] as Texture2D
		sp.visible = true


func _pick_next_cell(cur_idx: int, prev_idx: int) -> int:
	if cur_idx < 0 or cur_idx >= _cell_neighbors.size():
		return 0
	var nbrs: PackedInt32Array = _cell_neighbors[cur_idx] as PackedInt32Array
	var n_len: int = nbrs.size()
	if n_len == 0:
		return cur_idx
	if n_len == 1:
		return nbrs[0]
	_cit_rng_state = (_cit_rng_state * 1103515245 + 12345) & 0x7FFFFFFF
	var start: int = _cit_rng_state % n_len
	for off in range(n_len):
		var cand: int = nbrs[(start + off) % n_len]
		if cand != prev_idx:
			return cand
	return nbrs[0]


func update_citizens(delta: float) -> void:
	if _cit_active <= 0 or _cell_world_pos.is_empty() or _citizen_frames.is_empty():
		return
	var dt: float = minf(delta, 0.08)
	_cit_time_accum += dt
	var frame_step: float = _cit_anim_fps * dt
	for i in range(_cit_active):
		var sp: Sprite2D = _citizen_pool[i]
		if not sp.visible:
			continue
		var pos: Vector2 = _cit_pos[i]
		var tgt: Vector2 = _cit_target[i]
		var dx: float = tgt.x - pos.x
		var dy: float = tgt.y - pos.y
		var dist_sq: float = dx * dx + dy * dy
		var step_dist: float = _cit_speed[i] * dt
		if dist_sq <= step_dist * step_dist:
			pos = tgt
			var prev_c: int = _cit_cur_cell[i]
			var cur_c: int = _cit_target_cell[i]
			var nxt_c: int = _pick_next_cell(cur_c, prev_c)
			_cit_prev_cell[i] = prev_c
			_cit_cur_cell[i] = cur_c
			_cit_target_cell[i] = nxt_c
			tgt = _cell_world_pos[nxt_c]
			_cit_target[i] = tgt
			dx = tgt.x - pos.x
			sp.flip_h = (dx < -0.1)
		else:
			var inv_d: float = 1.0 / sqrt(dist_sq)
			pos.x += dx * inv_d * step_dist
			pos.y += dy * inv_d * step_dist
			sp.flip_h = (dx < -0.1)
		_cit_pos[i] = pos
		sp.position = pos
		var ph: float = _cit_phase[i] + frame_step
		_cit_phase[i] = ph
		var role_arr: Array = _citizen_frames[_cit_role[i]] as Array
		sp.texture = role_arr[int(ph) % role_arr.size()] as Texture2D


func flag_breeze_material() -> ShaderMaterial:
	return _flag_breeze_mat


func get_water_shader_material() -> ShaderMaterial:
	return _water_mat


func get_breeze_shader() -> Shader:
	return _breeze_shader


func get_vfx_config() -> Dictionary:
	return _cfg


func get_stats() -> Dictionary:
	return {
		"citizen_pool_size": _citizen_pool.size(),
		"citizen_active_count": _cit_active,
		"citizen_frame_rows": _citizen_frames.size(),
		"smoke_pool_size": _smoke_pool.size(),
		"smoke_active_count": _active_smoke_count,
		"bldg_pool_size": _bldg_pool.size(),
		"water_shader_ready": _water_shader != null and _water_mat != null,
		"breeze_shader_ready": _breeze_shader != null,
	}
