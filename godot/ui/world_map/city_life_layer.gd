class_name CityLifeLayer
extends RefCounted
## G23/G32B 城內景動態生命力模組：
## 1. 純 Shader 水墨動態水面（city_ink_water.gdshader）＋ 拍岸白沫 ＋ 停泊船底同心波紋；
## 2. 真實 Y-Sort 建築／城牆／樹木深度層（Sprite2D 物件池）＋ 微風擺動 Shader（city_breeze_sway.gdshader）；
## 3. 行走市民物件池（25～60 位）＋ 撐傘雅士／對語商賈／叫賣小販（City_Ming_Anim_Citizens_Rich_Sheet）；
## 4. 道路雙向車夫／獨輪車／挑夫（City_Ming_Anim_Vehicles_Sheet）；
## 5. 港灣搖櫓舢舨（City_Ming_Anim_Sampan_Sheet，避開大船泊位）；
## 6. 高空飛鳥群（City_Ming_Anim_Birds_Sheet）、緩移雲影（City_Ming_VFX_CloudShadow）與四季落花飛葉（City_Ming_VFX_PetalsLeaves_Sheet）；
## 7. 窯爐／灶火建築煙囪淡煙粒子池（掛點偏移統一讀自純整數 city_interior_vfx.json）。

const StrictJson = preload("res://core/io/strict_json.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const VFX_CONFIG_PATH: String = "res://ui/config/city_interior_vfx.json"
const WATER_SHADER_PATH: String = "res://ui/shaders/city_ink_water.gdshader"
const BREEZE_SHADER_PATH: String = "res://ui/shaders/city_breeze_sway.gdshader"

const WORLD_W: float = 3200.0
const WORLD_H: float = 2400.0
const DEFAULT_MONTH: int = 3
const CLOUD_INSTANT_POS: Vector2 = Vector2(1420.0, 1080.0)
const SAMPAN_MOORED_CLEARANCE_PX: float = 135.0
const RICH_ROW_FEET_Y: Array = [307, 304, 301]
const VEHICLE_ROW_FEET_Y: Array = [308, 305, 293]

var _cfg: Dictionary = {}
var _assets: AssetProvider = null
var _water_shader: Shader = null
var _breeze_shader: Shader = null
var _water_poly: Polygon2D = null
var _water_mat: ShaderMaterial = null
var _sampan_root: Node2D = null
var _ysort_root: Node2D = null
var _smoke_root: Node2D = null
var _atmosphere_root: Node2D = null
var _flag_breeze_mat: ShaderMaterial = null

var _bldg_pool: Array[Sprite2D] = []
var _bldg_item_ids: Array[String] = []
var _bldg_anchors: PackedVector2Array = PackedVector2Array()
var _bldg_scales: PackedFloat32Array = PackedFloat32Array()
var _bldg_ax: PackedFloat32Array = PackedFloat32Array()
var _bldg_ay: PackedFloat32Array = PackedFloat32Array()
var _bldg_subs: PackedInt32Array = PackedInt32Array()
var _bldg_sort_y: PackedFloat32Array = PackedFloat32Array()
var _bldg_ranks: PackedInt32Array = PackedInt32Array()
var _cached_draw_items: Array = []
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
var _citizen_half_w: float = -128.0
var _citizen_scale_base: float = 0.21
var _cur_cit_scale: float = 0.13125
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

# G32B 士商行人／對語商賈／小販物件池
var _rich_frames: Array = [] # [0]=parasol walker, [1]=chat pair, [2]=peddler
var _rich_cell_w: float = 256.0
var _rich_cell_h: float = 341.0
var _rich_scale_base: float = 0.17
var _cur_rich_scale: float = 0.10625
var _rich_anim_fps: float = 5.0
var _rich_walker_ratio_pct: int = 28
var _rich_walker_pool: Array[Sprite2D] = []
var _rich_w_pos: PackedVector2Array = PackedVector2Array()
var _rich_w_target: PackedVector2Array = PackedVector2Array()
var _rich_w_cur_cell: PackedInt32Array = PackedInt32Array()
var _rich_w_prev_cell: PackedInt32Array = PackedInt32Array()
var _rich_w_target_cell: PackedInt32Array = PackedInt32Array()
var _rich_w_speed: PackedFloat32Array = PackedFloat32Array()
var _rich_w_phase: PackedFloat32Array = PackedFloat32Array()
var _rich_w_active: int = 0
var _chat_pool: Array[Sprite2D] = []
var _chat_cell: PackedInt32Array = PackedInt32Array()
var _chat_phase: PackedFloat32Array = PackedFloat32Array()
var _chat_active: int = 0
var _peddler_pool: Array[Sprite2D] = []
var _peddler_cell: PackedInt32Array = PackedInt32Array()
var _peddler_phase: PackedFloat32Array = PackedFloat32Array()
var _peddler_active: int = 0

# G32B 道路車夫／獨輪車／挑夫物件池
var _veh_frames: Array = [] # [row][frame_idx] -> AtlasTexture
var _veh_cell_w: float = 256.0
var _veh_cell_h: float = 341.0
var _veh_scale_base: float = 0.193
var _cur_veh_scale: float = 0.12
var _veh_anim_fps: float = 6.0
var _veh_pool: Array[Sprite2D] = []
var _veh_pos: PackedVector2Array = PackedVector2Array()
var _veh_target: PackedVector2Array = PackedVector2Array()
var _veh_cur_cell: PackedInt32Array = PackedInt32Array()
var _veh_prev_cell: PackedInt32Array = PackedInt32Array()
var _veh_target_cell: PackedInt32Array = PackedInt32Array()
var _veh_speed: PackedFloat32Array = PackedFloat32Array()
var _veh_role: PackedInt32Array = PackedInt32Array()
var _veh_phase: PackedFloat32Array = PackedFloat32Array()
var _veh_active: int = 0

# G32B 港灣舢舨物件池
var _sampan_frames: Array = []
var _sampan_pool: Array[Sprite2D] = []
var _sampan_base_pos: PackedVector2Array = PackedVector2Array()
var _sampan_origin: PackedVector2Array = PackedVector2Array()
var _sampan_dir: PackedVector2Array = PackedVector2Array()
var _sampan_dist: PackedFloat32Array = PackedFloat32Array()
var _sampan_span: PackedFloat32Array = PackedFloat32Array()
var _sampan_dir_sign: PackedFloat32Array = PackedFloat32Array()
var _sampan_speed: PackedFloat32Array = PackedFloat32Array()
var _sampan_phase: PackedFloat32Array = PackedFloat32Array()
var _sampan_active: int = 0
var _sampan_fps: float = 4.0
var _sampan_bob_amp: float = 2.2
var _sampan_bob_spd: float = 1.7
var _sampan_draw_px: float = 74.0

# G32B 高空飛鳥、雲影與四季粒子
var _bird_frames: Array = []
var _bird_pool: Array[Sprite2D] = []
var _bird_pos: PackedVector2Array = PackedVector2Array()
var _bird_vel: PackedVector2Array = PackedVector2Array()
var _bird_phase: PackedFloat32Array = PackedFloat32Array()
var _bird_active: int = 0
var _bird_fps: float = 6.0
var _cloud_shadow_sprite: Sprite2D = null
var _cloud_pos: Vector2 = CLOUD_INSTANT_POS
var _cloud_speed: Vector2 = Vector2(20.0, 8.0)
var _petal_frames: Array = []
var _petal_particles: CPUParticles2D = null
var _season_frame_by_month: Dictionary = {}
var _current_month: int = DEFAULT_MONTH
var _current_season_frame: int = 0

var _cell_world_pos: PackedVector2Array = PackedVector2Array()
var _cell_sort_y: PackedFloat32Array = PackedFloat32Array()
var _cell_ranks: PackedInt32Array = PackedInt32Array()
var _cell_key_to_idx: Dictionary = {}
var _cell_neighbors: Array = [] # Array of PackedInt32Array
var _road_cell_indices: PackedInt32Array = PackedInt32Array()
var _road_neighbors: Array = [] # Array of PackedInt32Array indexed by _cell_key_to_idx index
var _last_tpl: Dictionary = {}
var _last_ship_centers: Array = []
var _last_population: int = 1200
var _cur_sprite_scale: float = 0.625
var _last_origin_y: float = -488.0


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

	# 1b. 港灣搖櫓舢舨層（位於水墨水面之上、駁岸與建築之下）
	_sampan_root = Node2D.new()
	_sampan_root.name = "CitySampanLayer"
	_sampan_root.add_to_group("ui_decorative")
	water_parent.add_child(_sampan_root)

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

	# 3b. 高空飛鳥／雲影／四季落花飛葉層（位於屋脊與淡煙之上）
	_atmosphere_root = Node2D.new()
	_atmosphere_root.name = "CityAtmosphereLayer"
	_atmosphere_root.add_to_group("ui_decorative")
	smoke_parent.add_child(_atmosphere_root)

	# 4. 船隊旗幟共用微風材質
	if _breeze_shader != null:
		var bc: Dictionary = _cfg.get("breeze", {}) as Dictionary
		_flag_breeze_mat = ShaderMaterial.new()
		_flag_breeze_mat.shader = _breeze_shader
		_flag_breeze_mat.set_shader_parameter("region_mode", 0)
		_flag_breeze_mat.set_shader_parameter("sway_amplitude", float(int(bc.get("cloth_amplitude_permille", 32))) / 1000.0)
		_flag_breeze_mat.set_shader_parameter("sway_speed", float(int(bc.get("cloth_speed_permille", 1650))) / 1000.0)
		_flag_breeze_mat.set_shader_parameter("root_pin_y", 0.92)
		_flag_breeze_mat.set_shader_parameter("time_override", 1.4 if UIMotion.is_instant() else -1.0)

	_init_smoke_pool()
	_init_citizen_pool()
	_init_rich_citizen_pools()
	_init_vehicle_pool()
	_init_sampan_pool()
	_init_birds_pool()
	_init_cloud_shadow()
	_init_petals_leaves()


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
	var amount: int = int(sc.get("particle_amount", 14))
	var life_sec: float = float(int(sc.get("lifetime_ms", 3200))) / 1000.0
	var rise_v: float = float(int(sc.get("rise_px_per_sec", 24)))
	var drift_x: float = float(int(sc.get("drift_x_px_per_sec", 9)))
	var sc_min: float = float(int(sc.get("scale_min_permille", 900))) / 1000.0
	var sc_max: float = float(int(sc.get("scale_max_permille", 2000))) / 1000.0
	var alpha_v: float = (float(int(sc["alpha_permille"])) / 1000.0) if sc.has("alpha_permille") else (float(int(sc.get("alpha_pct", 52))) / 100.0)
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
		cp.add_to_group("ui_decorative")
		_smoke_root.add_child(cp)
		_smoke_pool.append(cp)


func _init_citizen_pool() -> void:
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var pool_max: int = int(cc.get("pool_max", 60))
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
	_citizen_half_w = -float(frame_w) * 0.5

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
		sp.add_to_group("ui_decorative")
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


func _slice_uniform_sheet(sheet_key: String, hframes: int, vframes: int) -> Dictionary:
	var out: Dictionary = {"rows": [], "cell_w": 0, "cell_h": 0}
	if _assets == null or hframes <= 0 or vframes <= 0:
		return out
	var tex: Texture2D = _assets.get_texture(sheet_key)
	if tex == null:
		return out
	var cw: int = int(tex.get_width() / hframes)
	var ch: int = int(tex.get_height() / vframes)
	var rows: Array = []
	for r in range(vframes):
		var row_arr: Array = []
		for c in range(hframes):
			var at := AtlasTexture.new()
			at.atlas = tex
			at.region = Rect2(float(c * cw), float(r * ch), float(cw), float(ch))
			row_arr.append(at)
		rows.append(row_arr)
	out["rows"] = rows
	out["cell_w"] = cw
	out["cell_h"] = ch
	return out


func _init_rich_citizen_pools() -> void:
	var rc: Dictionary = _cfg.get("citizens_rich", {}) as Dictionary
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var sheet_key: String = String(rc.get("sheet_key", "City_Ming_Anim_Citizens_Rich_Sheet"))
	var hf: int = maxi(1, int(rc.get("hframes", 4)))
	var vf: int = maxi(1, int(rc.get("vframes", 3)))
	_rich_anim_fps = float(maxi(1, int(rc.get("anim_fps", 5))))
	_rich_walker_ratio_pct = clampi(int(rc.get("walker_ratio_pct", 28)), 0, 100)
	var base_h: float = float(int(rc.get("sprite_draw_height_base_px", 58)))
	var sliced: Dictionary = _slice_uniform_sheet(sheet_key, hf, vf)
	_rich_frames = sliced["rows"] as Array
	_rich_cell_w = float(maxi(1, int(sliced["cell_w"]))) if int(sliced["cell_w"]) > 0 else 256.0
	_rich_cell_h = float(maxi(1, int(sliced["cell_h"]))) if int(sliced["cell_h"]) > 0 else 341.0
	_rich_scale_base = base_h / maxf(1.0, float(RICH_ROW_FEET_Y[0]))

	var max_cit: int = int(cc.get("max_active", 60))
	var walker_pool_max: int = maxi(2, int(ceil(float(max_cit * _rich_walker_ratio_pct) / 100.0)))
	var spd_min: float = float(int(cc.get("speed_world_px_per_sec_min", 22))) * 0.90
	var spd_max: float = float(int(cc.get("speed_world_px_per_sec_max", 36))) * 0.85
	var spd_span: float = maxf(1.0, spd_max - spd_min)

	_rich_walker_pool.clear()
	_rich_w_pos.resize(walker_pool_max)
	_rich_w_target.resize(walker_pool_max)
	_rich_w_cur_cell.resize(walker_pool_max)
	_rich_w_prev_cell.resize(walker_pool_max)
	_rich_w_target_cell.resize(walker_pool_max)
	_rich_w_speed.resize(walker_pool_max)
	_rich_w_phase.resize(walker_pool_max)
	for i in range(walker_pool_max):
		var sp := Sprite2D.new()
		sp.name = "RichCitizenWalker_%d" % i
		sp.centered = false
		sp.offset = Vector2(-_rich_cell_w * 0.5, -float(RICH_ROW_FEET_Y[0]))
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		_ysort_root.add_child(sp)
		_rich_walker_pool.append(sp)
		_rich_w_speed[i] = spd_min + float((i * 29 + 11) % 100) / 100.0 * spd_span
		_rich_w_phase[i] = float(i) * 0.75
		_rich_w_cur_cell[i] = -1
		_rich_w_prev_cell[i] = -1
		_rich_w_target_cell[i] = -1

	var chat_max: int = maxi(0, int(rc.get("static_chat_pairs_max", 6)))
	_chat_pool.clear()
	_chat_cell.resize(chat_max)
	_chat_phase.resize(chat_max)
	for ci in range(chat_max):
		var csp := Sprite2D.new()
		csp.name = "ChatMerchantPair_%d" % ci
		csp.centered = false
		csp.offset = Vector2(-_rich_cell_w * 0.5, -float(RICH_ROW_FEET_Y[1]))
		csp.visible = false
		csp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		csp.add_to_group("ui_decorative")
		_ysort_root.add_child(csp)
		_chat_pool.append(csp)
		_chat_cell[ci] = -1
		_chat_phase[ci] = float(ci) * 0.91

	var ped_max: int = maxi(0, int(rc.get("peddler_spots_max", 4)))
	_peddler_pool.clear()
	_peddler_cell.resize(ped_max)
	_peddler_phase.resize(ped_max)
	for pi in range(ped_max):
		var psp := Sprite2D.new()
		psp.name = "StreetPeddler_%d" % pi
		psp.centered = false
		psp.offset = Vector2(-_rich_cell_w * 0.5, -float(RICH_ROW_FEET_Y[2]))
		psp.visible = false
		psp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		psp.add_to_group("ui_decorative")
		_ysort_root.add_child(psp)
		_peddler_pool.append(psp)
		_peddler_cell[pi] = -1
		_peddler_phase[pi] = float(pi) * 1.13


func _init_vehicle_pool() -> void:
	var vc: Dictionary = _cfg.get("vehicles", {}) as Dictionary
	var sheet_key: String = String(vc.get("sheet_key", "City_Ming_Anim_Vehicles_Sheet"))
	var hf: int = maxi(1, int(vc.get("hframes", 4)))
	var vf: int = maxi(1, int(vc.get("vframes", 3)))
	var pool_max: int = maxi(1, int(vc.get("max_active", 8)))
	_veh_anim_fps = float(maxi(1, int(vc.get("anim_fps", 6))))
	var base_h: float = float(int(vc.get("sprite_draw_height_base_px", 66)))
	var spd_min: float = float(int(vc.get("speed_world_px_per_sec_min", 28)))
	var spd_max: float = float(int(vc.get("speed_world_px_per_sec_max", 44)))
	var spd_span: float = maxf(1.0, spd_max - spd_min)

	var sliced: Dictionary = _slice_uniform_sheet(sheet_key, hf, vf)
	_veh_frames = sliced["rows"] as Array
	_veh_cell_w = float(maxi(1, int(sliced["cell_w"]))) if int(sliced["cell_w"]) > 0 else 256.0
	_veh_cell_h = float(maxi(1, int(sliced["cell_h"]))) if int(sliced["cell_h"]) > 0 else 341.0
	_veh_scale_base = base_h / maxf(1.0, float(VEHICLE_ROW_FEET_Y[0]))

	_veh_pool.clear()
	_veh_pos.resize(pool_max)
	_veh_target.resize(pool_max)
	_veh_cur_cell.resize(pool_max)
	_veh_prev_cell.resize(pool_max)
	_veh_target_cell.resize(pool_max)
	_veh_speed.resize(pool_max)
	_veh_role.resize(pool_max)
	_veh_phase.resize(pool_max)
	for i in range(pool_max):
		var role_idx: int = i % VEHICLE_ROW_FEET_Y.size()
		var sp := Sprite2D.new()
		sp.name = "RoadVehicle_%d" % i
		sp.centered = false
		sp.offset = Vector2(-_veh_cell_w * 0.5, -float(VEHICLE_ROW_FEET_Y[role_idx]))
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		_ysort_root.add_child(sp)
		_veh_pool.append(sp)
		_veh_role[i] = role_idx
		_veh_speed[i] = spd_min + float((i * 43 + 7) % 100) / 100.0 * spd_span
		_veh_phase[i] = float(i) * 0.83
		_veh_cur_cell[i] = -1
		_veh_prev_cell[i] = -1
		_veh_target_cell[i] = -1


func _init_sampan_pool() -> void:
	var sc: Dictionary = _cfg.get("sampans", {}) as Dictionary
	var sheet_key: String = String(sc.get("sheet_key", "City_Ming_Anim_Sampan_Sheet"))
	var hf: int = maxi(1, int(sc.get("hframes", 2)))
	var vf: int = maxi(1, int(sc.get("vframes", 2)))
	var pool_max: int = maxi(1, int(sc.get("max_active", 5)))
	_sampan_fps = float(maxi(1, int(sc.get("anim_fps", 4))))
	_sampan_draw_px = float(int(sc.get("draw_px", 74)))
	_sampan_bob_amp = float(int(sc.get("bob_amp_tenths_px", 22))) / 10.0
	_sampan_bob_spd = float(int(sc.get("bob_speed_permille", 1700))) / 1000.0
	var spd_min: float = float(int(sc.get("speed_world_px_per_sec_min", 14)))
	var spd_max: float = float(int(sc.get("speed_world_px_per_sec_max", 24)))
	var spd_span: float = maxf(1.0, spd_max - spd_min)

	var sliced: Dictionary = _slice_uniform_sheet(sheet_key, hf, vf)
	var rows: Array = sliced["rows"] as Array
	_sampan_frames.clear()
	for r_arr in rows:
		for t in (r_arr as Array):
			_sampan_frames.append(t)
	var cw: float = float(maxi(1, int(sliced["cell_w"]))) if int(sliced["cell_w"]) > 0 else 512.0
	var s_sc: float = _sampan_draw_px / cw

	_sampan_pool.clear()
	_sampan_base_pos.resize(pool_max)
	_sampan_origin.resize(pool_max)
	_sampan_dir.resize(pool_max)
	_sampan_dist.resize(pool_max)
	_sampan_span.resize(pool_max)
	_sampan_dir_sign.resize(pool_max)
	_sampan_speed.resize(pool_max)
	_sampan_phase.resize(pool_max)
	if _sampan_root == null:
		return
	for i in range(pool_max):
		var sp := Sprite2D.new()
		sp.name = "HarborSampan_%d" % i
		sp.centered = true
		sp.scale = Vector2(s_sc, s_sc)
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		if not _sampan_frames.is_empty():
			sp.texture = _sampan_frames[0] as Texture2D
		_sampan_root.add_child(sp)
		_sampan_pool.append(sp)
		_sampan_speed[i] = spd_min + float((i * 31 + 5) % 100) / 100.0 * spd_span
		_sampan_phase[i] = float(i) * 1.31
		_sampan_dir_sign[i] = 1.0 if (i % 2 == 0) else -1.0
		_sampan_dist[i] = 0.0
		_sampan_span[i] = 240.0


func _init_birds_pool() -> void:
	var bc: Dictionary = _cfg.get("birds", {}) as Dictionary
	var sheet_key: String = String(bc.get("sheet_key", "City_Ming_Anim_Birds_Sheet"))
	var hf: int = maxi(1, int(bc.get("hframes", 2)))
	var vf: int = maxi(1, int(bc.get("vframes", 2)))
	var max_flocks: int = maxi(1, int(bc.get("max_flocks", 3)))
	_bird_fps = float(maxi(1, int(bc.get("anim_fps", 6))))
	var draw_px: float = float(int(bc.get("draw_px", 64)))
	var alpha_v: float = float(int(bc.get("alpha_permille", 760))) / 1000.0
	var spd_min: float = float(int(bc.get("speed_world_px_per_sec_min", 42)))
	var spd_max: float = float(int(bc.get("speed_world_px_per_sec_max", 68)))
	var spd_span: float = maxf(1.0, spd_max - spd_min)

	var sliced: Dictionary = _slice_uniform_sheet(sheet_key, hf, vf)
	var rows: Array = sliced["rows"] as Array
	_bird_frames.clear()
	for r_arr in rows:
		for t in (r_arr as Array):
			_bird_frames.append(t)
	var cw: float = float(maxi(1, int(sliced["cell_w"]))) if int(sliced["cell_w"]) > 0 else 512.0
	var b_sc: float = draw_px / cw

	_bird_pool.clear()
	_bird_pos.resize(max_flocks)
	_bird_vel.resize(max_flocks)
	_bird_phase.resize(max_flocks)
	if _atmosphere_root == null:
		return
	var seeded_pts: Array[Vector2] = [
		Vector2(980.0, 680.0),
		Vector2(2040.0, 960.0),
		Vector2(1540.0, 1520.0),
	]
	for i in range(max_flocks):
		var sp := Sprite2D.new()
		sp.name = "BirdFlock_%d" % i
		sp.centered = true
		sp.scale = Vector2(b_sc, b_sc)
		sp.modulate = Color(1.0, 1.0, 1.0, alpha_v)
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		if not _bird_frames.is_empty():
			sp.texture = _bird_frames[0] as Texture2D
		_atmosphere_root.add_child(sp)
		_bird_pool.append(sp)
		var spd: float = spd_min + float((i * 47 + 13) % 100) / 100.0 * spd_span
		var dir_v := Vector2(1.0, -0.32 if (i % 2 == 0) else 0.28).normalized()
		_bird_vel[i] = dir_v * spd
		_bird_pos[i] = seeded_pts[i % seeded_pts.size()]
		_bird_phase[i] = float(i) * 1.15
		sp.position = _bird_pos[i]
		sp.flip_h = (_bird_vel[i].x < 0.0)


func _init_cloud_shadow() -> void:
	if _atmosphere_root == null:
		return
	var cc: Dictionary = _cfg.get("cloud_shadow", {}) as Dictionary
	var key: String = String(cc.get("texture_key", "City_Ming_VFX_CloudShadow"))
	var alpha_v: float = float(int(cc.get("alpha_permille", 140))) / 1000.0
	var sx: float = float(int(cc.get("speed_x_px_per_sec", 20)))
	var sy: float = float(int(cc.get("speed_y_px_per_sec", 8)))
	var sc: float = float(int(cc.get("scale_permille", 1650))) / 1000.0
	_cloud_speed = Vector2(sx, sy)
	_cloud_pos = CLOUD_INSTANT_POS

	var tex: Texture2D = _assets.get_texture(key) if _assets != null else null
	if tex == null:
		return
	_cloud_shadow_sprite = Sprite2D.new()
	_cloud_shadow_sprite.name = "CityCloudShadow"
	_cloud_shadow_sprite.texture = tex
	_cloud_shadow_sprite.centered = true
	_cloud_shadow_sprite.scale = Vector2(sc, sc)
	_cloud_shadow_sprite.position = _cloud_pos
	_cloud_shadow_sprite.modulate = Color(1.0, 1.0, 1.0, alpha_v)
	_cloud_shadow_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	_cloud_shadow_sprite.add_to_group("ui_decorative")
	_atmosphere_root.add_child(_cloud_shadow_sprite)


func _init_petals_leaves() -> void:
	if _atmosphere_root == null:
		return
	var pc: Dictionary = _cfg.get("petals_leaves", {}) as Dictionary
	var sheet_key: String = String(pc.get("sheet_key", "City_Ming_VFX_PetalsLeaves_Sheet"))
	var hf: int = maxi(1, int(pc.get("hframes", 2)))
	var vf: int = maxi(1, int(pc.get("vframes", 2)))
	var amount: int = maxi(1, int(pc.get("particle_amount", 16)))
	var alpha_v: float = float(int(pc.get("alpha_permille", 620))) / 1000.0
	var drift_x: float = float(int(pc.get("drift_x_px_per_sec", 22)))
	var fall_y: float = float(int(pc.get("fall_y_px_per_sec", 18)))
	var life_sec: float = float(maxi(500, int(pc.get("lifetime_ms", 5500)))) / 1000.0
	_season_frame_by_month = (pc.get("season_frame_by_month", {}) as Dictionary).duplicate()

	var sliced: Dictionary = _slice_uniform_sheet(sheet_key, hf, vf)
	var rows: Array = sliced["rows"] as Array
	_petal_frames.clear()
	for r_arr in rows:
		for t in (r_arr as Array):
			_petal_frames.append(t)

	_petal_particles = CPUParticles2D.new()
	_petal_particles.name = "CitySeasonalPetalsLeaves"
	_petal_particles.position = Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
	_petal_particles.amount = amount
	_petal_particles.lifetime = life_sec
	_petal_particles.preprocess = 2.5
	_petal_particles.emission_shape = CPUParticles2D.EMISSION_SHAPE_RECTANGLE
	_petal_particles.emission_rect_extents = Vector2(WORLD_W * 0.44, WORLD_H * 0.42)
	_petal_particles.direction = Vector2(drift_x, fall_y).normalized()
	_petal_particles.spread = 28.0
	_petal_particles.gravity = Vector2(drift_x * 0.18, fall_y * 0.25)
	_petal_particles.initial_velocity_min = 16.0
	_petal_particles.initial_velocity_max = 36.0
	_petal_particles.angular_velocity_min = -18.0
	_petal_particles.angular_velocity_max = 18.0
	_petal_particles.scale_amount_min = 0.08
	_petal_particles.scale_amount_max = 0.14
	var grad := Gradient.new()
	grad.set_color(0, Color(1.0, 1.0, 1.0, 0.0))
	grad.add_point(0.16, Color(1.0, 1.0, 1.0, alpha_v))
	grad.add_point(0.82, Color(1.0, 1.0, 1.0, alpha_v * 0.85))
	grad.set_color(grad.get_point_count() - 1, Color(1.0, 1.0, 1.0, 0.0))
	_petal_particles.color_ramp = grad
	_petal_particles.add_to_group("ui_decorative")
	_atmosphere_root.add_child(_petal_particles)
	set_month(DEFAULT_MONTH)


func set_month(month: int) -> void:
	_current_month = clampi(month, 1, 12)
	var m_key: String = str(_current_month)
	var f_idx: int = int(_season_frame_by_month.get(m_key, 0))
	if not _petal_frames.is_empty():
		f_idx = clampi(f_idx, 0, _petal_frames.size() - 1)
		_current_season_frame = f_idx
		if _petal_particles != null:
			_petal_particles.texture = _petal_frames[f_idx] as Texture2D
			if UIMotion.is_instant():
				_petal_particles.speed_scale = 0.0
				_petal_particles.emitting = false
			else:
				_petal_particles.speed_scale = 1.0
				_petal_particles.emitting = true
	else:
		_current_season_frame = 0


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

	_last_tpl = tpl
	_last_ship_centers = ship_centers.duplicate()
	_water_poly.polygon = PackedVector2Array([p0, p1, p2, p3])
	if _water_mat != null:
		var edge_dir: Vector2 = (p1 - p0).normalized() if w_axis == "gy" else (p3 - p0).normalized()
		var n_vec: Vector2 = (sea_sample - edge_dir * sea_sample.dot(edge_dir)).normalized()
		_water_mat.set_shader_parameter("shore_point", p0)
		_water_mat.set_shader_parameter("shore_normal", n_vec)
		_water_mat.set_shader_parameter("time_override", 1.8 if UIMotion.is_instant() else -1.0)
		update_water_ship_ripples(ship_centers)
	_sync_sampans(tpl, ship_centers, _last_population)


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
			sm.set_shader_parameter("sway_amplitude", float(int(bc.get("foliage_amplitude_permille", 48))) / 1000.0)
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
			csm.set_shader_parameter("sway_amplitude", float(int(bc.get("cloth_amplitude_permille", 32))) / 1000.0)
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


static func compute_kahn_dag_sort_ranks(static_rects: Array, cell_rects: Array) -> Dictionary:
	## 為所有靜態建築/城牆/景觀與可步行格建立螢幕水平投影重疊的嚴格遮擋 DAG，
	## 以確定性 Kahn 拓撲排序計算整數層級 topo_rank（僅於進城/變更時執行一次）。
	var n_stat: int = static_rects.size()
	var n_cell: int = cell_rects.size()
	var total: int = n_stat + n_cell
	var x0 := PackedInt32Array()
	var y0 := PackedInt32Array()
	var x1 := PackedInt32Array()
	var y1 := PackedInt32Array()
	var u0 := PackedInt32Array()
	var u1 := PackedInt32Array()
	var depth_key := PackedInt32Array()
	x0.resize(total)
	y0.resize(total)
	x1.resize(total)
	y1.resize(total)
	u0.resize(total)
	u1.resize(total)
	depth_key.resize(total)

	for i in range(n_stat):
		var r: Array = static_rects[i] as Array
		var ax0: int = int(r[0])
		var ay0: int = int(r[1])
		var ax1: int = int(r[2])
		var ay1: int = int(r[3])
		x0[i] = ax0
		y0[i] = ay0
		x1[i] = ax1
		y1[i] = ay1
		u0[i] = ax0 - ay1
		u1[i] = ax1 - ay0
		depth_key[i] = ax1 + ay1
	for j in range(n_cell):
		var idx: int = n_stat + j
		var cr: Array = cell_rects[j] as Array
		var cx0: int = int(cr[0])
		var cy0: int = int(cr[1])
		var cx1: int = int(cr[2])
		var cy1: int = int(cr[3])
		x0[idx] = cx0
		y0[idx] = cy0
		x1[idx] = cx1
		y1[idx] = cy1
		u0[idx] = cx0 - cy1
		u1[idx] = cx1 - cy0
		depth_key[idx] = cx1 + cy1

	# 依螢幕水平投影左界 u0 升冪排序，將遮擋偏序掃描從 O(N^2) 壓至局部掃描
	var order: Array[int] = []
	order.resize(total)
	for i in range(total):
		order[i] = i
	order.sort_custom(func(a: int, b: int) -> bool:
		if u0[a] != u0[b]:
			return u0[a] < u0[b]
		if depth_key[a] != depth_key[b]:
			return depth_key[a] < depth_key[b]
		return a < b
	)

	var adj: Array = []
	adj.resize(total)
	for i in range(total):
		adj[i] = PackedInt32Array()
	var indeg := PackedInt32Array()
	indeg.resize(total)

	for p in range(total):
		var a: int = order[p]
		var au1: int = u1[a]
		var ax0: int = x0[a]
		var ay0: int = y0[a]
		var ax1: int = x1[a]
		var ay1: int = y1[a]
		for q in range(p + 1, total):
			var b: int = order[q]
			if u0[b] >= au1:
				break
			var bx0: int = x0[b]
			var by0: int = y0[b]
			var bx1: int = x1[b]
			var by1: int = y1[b]
			# 矩形重疊時不建邊（如城門覆蓋 pass_cells）確保無環
			if (ax1 <= bx0 and ay0 < by1) or (ay1 <= by0 and ax0 < bx1):
				var la: PackedInt32Array = adj[a] as PackedInt32Array
				la.append(b)
				adj[a] = la
				indeg[b] += 1
			elif (bx1 <= ax0 and by0 < ay1) or (by1 <= ay0 and bx0 < ax1):
				var lb: PackedInt32Array = adj[b] as PackedInt32Array
				lb.append(a)
				adj[b] = lb
				indeg[a] += 1

	# 確定性 Kahn 拓撲排序（同批以 depth_key、節點索引穩定破平）
	var ranks := PackedInt32Array()
	ranks.resize(total)
	var ready: Array[int] = []
	for i in range(total):
		if indeg[i] == 0:
			ready.append(i)
	var visited := PackedByteArray()
	visited.resize(total)
	var cur_rank: int = 0
	var placed: int = 0
	var head: int = 0
	while head < ready.size():
		var batch_end: int = ready.size()
		var batch: Array[int] = []
		for bi in range(head, batch_end):
			batch.append(ready[bi])
		head = batch_end
		batch.sort_custom(func(a: int, b: int) -> bool:
			if depth_key[a] != depth_key[b]:
				return depth_key[a] < depth_key[b]
			return a < b
		)
		for u in batch:
			if visited[u] != 0:
				continue
			visited[u] = 1
			ranks[u] = cur_rank
			cur_rank += 1
			placed += 1
			var nbrs: PackedInt32Array = adj[u] as PackedInt32Array
			for v in nbrs:
				indeg[v] -= 1
				if indeg[v] == 0:
					ready.append(v)

	# 極端循環防呆：若有未訪節點，按等角 depth_key 穩定補齊
	if placed < total:
		var rem: Array[int] = []
		for i in range(total):
			if visited[i] == 0:
				rem.append(i)
		rem.sort_custom(func(a: int, b: int) -> bool:
			if depth_key[a] != depth_key[b]:
				return depth_key[a] < depth_key[b]
			return a < b
		)
		for u in rem:
			ranks[u] = cur_rank
			cur_rank += 1

	var static_ranks := PackedInt32Array()
	static_ranks.resize(n_stat)
	for i in range(n_stat):
		static_ranks[i] = ranks[i]
	var cell_ranks := PackedInt32Array()
	cell_ranks.resize(n_cell)
	for j in range(n_cell):
		cell_ranks[j] = ranks[n_stat + j]
	return {
		"static_ranks": static_ranks,
		"cell_ranks": cell_ranks,
		"had_cycle": placed < total,
	}


func sync_draw_items(draw_items: Array, sprite_scale_permille: int, hovered_bldg_id: String) -> void:
	if _ysort_root == null or _assets == null:
		return
	var g_scale: float = float(sprite_scale_permille) / 1000.0
	_cur_sprite_scale = g_scale
	_cached_draw_items = draw_items
	var needed: int = draw_items.size()
	while _bldg_pool.size() < needed:
		var sp := Sprite2D.new()
		sp.name = "YSortItem_%d" % _bldg_pool.size()
		sp.centered = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		_ysort_root.add_child(sp)
		_bldg_pool.append(sp)
		_bldg_item_ids.append("")

	_bldg_anchors.resize(needed)
	_bldg_scales.resize(needed)
	_bldg_ax.resize(needed)
	_bldg_ay.resize(needed)
	_bldg_subs.resize(needed)
	_bldg_sort_y.resize(needed)
	_bldg_ranks.resize(needed)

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
			_bldg_scales[i] = 0.0
			continue
		var cfg: Dictionary = item["cfg"] as Dictionary
		var sc: float = (float(cfg["scale_num"]) / float(cfg["scale_den"])) * g_scale
		var ax: float = float(cfg["anchor_x"])
		var ay: float = float(cfg["anchor_y"])
		var flip_h: bool = bool(item["flip_h"])
		var anchor: Vector2 = item["anchor"] as Vector2
		var sub_ord: int = int(item.get("sub", 10))
		var bid: String = String(item.get("bldg_id", ""))

		_bldg_anchors[i] = anchor
		_bldg_scales[i] = sc
		_bldg_ax[i] = ax
		_bldg_ay[i] = ay
		_bldg_subs[i] = sub_ord
		_bldg_sort_y[i] = anchor.y + float(sub_ord) * 0.01
		_bldg_ranks[i] = i

		sp.texture = t
		sp.offset = Vector2(-ax, -ay)
		sp.position = Vector2(anchor.x, anchor.y + float(sub_ord) * 0.01)
		sp.scale = Vector2(-sc if flip_h else sc, sc)
		sp.modulate = Color(1.06, 1.04, 0.96, 1.0) if (not bid.is_empty() and bid == hovered_bldg_id) else Color(1.0, 1.0, 1.0, 1.0)
		sp.material = _breeze_material_for(key, anchor.x * 0.013 + anchor.y * 0.017)
		sp.visible = true
		_bldg_item_ids[i] = bid

		# 掛載窯爐／灶火建築煙囪淡煙（嚴格錨定真實世界座標 anchor，不受 Y-Sort 偏移影響）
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


func _apply_static_sort_y(i: int, sort_y: float) -> void:
	var sp: Sprite2D = _bldg_pool[i]
	if i >= _bldg_scales.size():
		return
	var sc: float = _bldg_scales[i]
	if sc <= 0.0001:
		return
	var anchor: Vector2 = _bldg_anchors[i]
	var ax: float = _bldg_ax[i]
	var ay: float = _bldg_ay[i]
	var delta_y: float = sort_y - anchor.y
	sp.position = Vector2(anchor.x, sort_y)
	sp.offset = Vector2(-ax, -ay - delta_y / sc)
	_bldg_sort_y[i] = sort_y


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
	_last_tpl = tpl
	_last_population = population
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var min_act: int = int(cc.get("min_active", 25))
	var max_act: int = int(cc.get("max_active", 60))
	var pop_per: int = maxi(1, int(cc.get("pop_per_citizen", 65)))
	var desired: int = clampi(int(population / pop_per), min_act, mini(max_act, _citizen_pool.size()))
	_cit_active = desired
	_last_origin_y = float(tpl.get("origin_y", -488))

	# 建置可步行路網圖（道路＋廣場＋駁岸；G25 排除古井／松柳等 1×1 實體景觀格）
	var walkable: Dictionary = {}
	var plaza_map: Dictionary = tpl.get("plaza_reserved", {}) as Dictionary
	var quay_map: Dictionary = tpl.get("quay_cells", {}) as Dictionary
	for rk_v in road_map.keys():
		walkable[int(rk_v)] = true
	for pk_v in plaza_map.keys():
		walkable[int(pk_v)] = true
	for qk_v in quay_map.keys():
		walkable[int(qk_v)] = true
	# 排除廣場與道路上之實體景觀物件格（避免市民穿過古井或樹幹）
	for pp_v in (tpl.get("plaza_props", []) as Array):
		var pp: Dictionary = pp_v
		var px0: int = int(pp.get("gx", 0))
		var py0: int = int(pp.get("gy", 0))
		var pw: int = int(pp.get("w", 1))
		var ph: int = int(pp.get("h", 1))
		for dy in range(ph):
			for dx in range(pw):
				walkable.erase(((py0 + dy) << 16) | ((px0 + dx) & 0xFFFF))
	for item_v in _cached_draw_items:
		var it: Dictionary = item_v
		var ikind: String = String(it.get("kind", ""))
		if ikind == "prop" or ikind == "foliage":
			var gx0_p: int = int(it.get("gx0", 0))
			var gy0_p: int = int(it.get("gy0", 0))
			var gx1_p: int = int(it.get("gx1", gx0_p + 1))
			var gy1_p: int = int(it.get("gy1", gy0_p + 1))
			for cy_p in range(gy0_p, gy1_p):
				for cx_p in range(gx0_p, gx1_p):
					walkable.erase((cy_p << 16) | (cx_p & 0xFFFF))

	var keys: Array = walkable.keys()
	keys.sort()
	_cell_key_to_idx.clear()
	var cell_cnt: int = keys.size()
	_cell_world_pos.resize(cell_cnt)
	_cell_sort_y.resize(cell_cnt)
	_cell_ranks.resize(cell_cnt)
	_cell_neighbors.clear()
	_cell_neighbors.resize(cell_cnt)
	_road_neighbors.clear()
	_road_neighbors.resize(cell_cnt)
	var cell_rects: Array = []
	cell_rects.resize(cell_cnt)
	for i in range(cell_cnt):
		var k: int = int(keys[i])
		_cell_key_to_idx[k] = i
		var gx: int = k & 0xFFFF
		var gy: int = k >> 16
		_cell_world_pos[i] = _grid_to_world_tpl(tpl, float(gx) + 0.5, float(gy) + 0.5)
		cell_rects[i] = [gx, gy, gx + 1, gy + 1]

	# G25：靜態建築/城牆/景觀與所有步行格一次性 Kahn DAG 拓撲排序＋零像素位移補償
	var stat_rects: Array = []
	var n_stat: int = _cached_draw_items.size()
	stat_rects.resize(n_stat)
	for si in range(n_stat):
		var sit: Dictionary = _cached_draw_items[si] as Dictionary
		if sit.has("gx0") and sit.has("gx1"):
			stat_rects[si] = [int(sit["gx0"]), int(sit["gy0"]), int(sit["gx1"]), int(sit["gy1"])]
		else:
			var gx_f: int = int(sit.get("gx", 0))
			var gy_f: int = int(sit.get("gy", 0))
			stat_rects[si] = [gx_f - 1, gy_f - 1, gx_f, gy_f]
	var dag: Dictionary = compute_kahn_dag_sort_ranks(stat_rects, cell_rects)
	var s_ranks: PackedInt32Array = dag["static_ranks"] as PackedInt32Array
	var c_ranks: PackedInt32Array = dag["cell_ranks"] as PackedInt32Array
	_bldg_ranks = s_ranks
	_cell_ranks = c_ranks
	for si in range(mini(n_stat, _bldg_pool.size())):
		var tie_sub: int = _bldg_subs[si] if si < _bldg_subs.size() else 10
		var sy: float = _last_origin_y + float(s_ranks[si]) * 4.0 + float(tie_sub) * 0.01
		_apply_static_sort_y(si, sy)
	for ci_r in range(cell_cnt):
		_cell_sort_y[ci_r] = _last_origin_y + float(c_ranks[ci_r]) * 4.0 + 0.50

	var road_only_list := PackedInt32Array()
	for i in range(cell_cnt):
		var k2: int = int(keys[i])
		var gx2: int = k2 & 0xFFFF
		var gy2: int = k2 >> 16
		var is_road_cell: bool = road_map.has(k2)
		if is_road_cell:
			road_only_list.append(i)
		var nbrs := PackedInt32Array()
		var rnbrs := PackedInt32Array()
		var offs: Array = [[0, -1], [1, 0], [0, 1], [-1, 0]]
		for ov in offs:
			var nx: int = gx2 + int(ov[0])
			var ny: int = gy2 + int(ov[1])
			var nk: int = (ny << 16) | (nx & 0xFFFF)
			if _cell_key_to_idx.has(nk):
				var n_idx: int = int(_cell_key_to_idx[nk])
				nbrs.append(n_idx)
				if road_map.has(nk):
					rnbrs.append(n_idx)
		_cell_neighbors[i] = nbrs
		_road_neighbors[i] = rnbrs
	_road_cell_indices = road_only_list

	var g_scale: float = float(sprite_scale_permille) / 1000.0
	var c_sc: float = _citizen_scale_base * g_scale
	_cur_cit_scale = maxf(0.001, c_sc)
	_cur_rich_scale = maxf(0.001, _rich_scale_base * g_scale)
	_cur_veh_scale = maxf(0.001, _veh_scale_base * g_scale)

	if cell_cnt == 0:
		for ci in range(_citizen_pool.size()):
			_citizen_pool[ci].visible = false
		_sync_rich_citizens(g_scale, false)
		_sync_vehicles(population, g_scale, false)
		_sync_sampans(tpl, _last_ship_centers, population)
		_sync_birds(population)
		return

	var is_instant: bool = UIMotion.is_instant()
	# 確定性散佈初始化（物件池原地復用）
	for ci in range(_citizen_pool.size()):
		var sp: Sprite2D = _citizen_pool[ci]
		if ci >= _cit_active:
			sp.visible = false
			continue
		var start_idx: int = (ci * 17 + 5) % cell_cnt
		var cur_i: int = _cit_cur_cell[ci]
		if is_instant or cur_i < 0 or cur_i >= cell_cnt:
			cur_i = start_idx
			_cit_cur_cell[ci] = cur_i
			_cit_prev_cell[ci] = -1
			_cit_pos[ci] = _cell_world_pos[cur_i]
			var next_i: int = _pick_next_cell(cur_i, -1)
			_cit_target_cell[ci] = next_i
			_cit_target[ci] = _cell_world_pos[next_i]
		sp.scale = Vector2(_cur_cit_scale, _cur_cit_scale)
		var tgt_i: int = _cit_target_cell[ci]
		var cit_sort_y: float = _cell_sort_y[cur_i]
		if tgt_i >= 0 and tgt_i < cell_cnt:
			cit_sort_y = maxf(cit_sort_y, _cell_sort_y[tgt_i])
		var pos_c: Vector2 = _cit_pos[ci]
		var dy_c: float = cit_sort_y - pos_c.y
		sp.position = Vector2(pos_c.x, cit_sort_y)
		sp.offset = Vector2(_citizen_half_w, _citizen_feet_offset_y - dy_c / _cur_cit_scale)
		var target_dx: float = _cit_target[ci].x - pos_c.x
		sp.flip_h = (target_dx < -0.1)
		if not _citizen_frames.is_empty():
			var role_arr: Array = _citizen_frames[_cit_role[ci]] as Array
			var frame_idx: int = 0 if is_instant else (int(floorf(_cit_phase[ci] * 4.0)) % role_arr.size())
			sp.texture = role_arr[frame_idx] as Texture2D
		sp.visible = true

	_sync_rich_citizens(g_scale, true)
	_sync_vehicles(population, g_scale, true)
	_sync_sampans(tpl, _last_ship_centers, population)
	_sync_birds(population)
	if _cloud_shadow_sprite != null and is_instant:
		_cloud_pos = CLOUD_INSTANT_POS
		_cloud_shadow_sprite.position = _cloud_pos
	set_month(_current_month)


func _collect_landmark_adjacent_cells(target_kinds: Array, occupied: Dictionary) -> Array[int]:
	var preferred: Array[int] = []
	for it_v in _cached_draw_items:
		var it: Dictionary = it_v as Dictionary
		var kind: String = String(it.get("kind", ""))
		if not target_kinds.has(kind):
			continue
		var gx0: int = int(it.get("gx0", 0))
		var gy0: int = int(it.get("gy0", 0))
		var gx1: int = int(it.get("gx1", gx0 + 1))
		var gy1: int = int(it.get("gy1", gy0 + 1))
		for gy in range(gy0 - 2, gy1 + 2):
			for gx in range(gx0 - 2, gx1 + 2):
				if gx >= gx0 and gx < gx1 and gy >= gy0 and gy < gy1:
					continue
				var ck: int = (gy << 16) | (gx & 0xFFFF)
				if _cell_key_to_idx.has(ck):
					var idx: int = int(_cell_key_to_idx[ck])
					if not occupied.has(idx) and not preferred.has(idx):
						preferred.append(idx)
	return preferred


func _sync_rich_citizens(_g_scale: float, has_cells: bool) -> void:
	var cell_cnt: int = _cell_world_pos.size()
	if not has_cells or cell_cnt == 0 or _rich_frames.is_empty():
		_rich_w_active = 0
		_chat_active = 0
		_peddler_active = 0
		for sp in _rich_walker_pool:
			sp.visible = false
		for csp in _chat_pool:
			csp.visible = false
		for psp in _peddler_pool:
			psp.visible = false
		return

	var is_instant: bool = UIMotion.is_instant()
	var inv_sc: float = 1.0 / _cur_rich_scale

	# Row 0: parasol walkers
	var desired_w: int = clampi(int(round(float(_cit_active * _rich_walker_ratio_pct) / 100.0)), 2, _rich_walker_pool.size())
	_rich_w_active = desired_w
	var walker_row: Array = _rich_frames[0] as Array
	for i in range(_rich_walker_pool.size()):
		var sp: Sprite2D = _rich_walker_pool[i]
		if i >= _rich_w_active:
			sp.visible = false
			continue
		var cur_i: int = _rich_w_cur_cell[i]
		if is_instant or cur_i < 0 or cur_i >= cell_cnt:
			cur_i = (i * 23 + 9) % cell_cnt
			_rich_w_cur_cell[i] = cur_i
			_rich_w_prev_cell[i] = -1
			_rich_w_pos[i] = _cell_world_pos[cur_i]
			var nxt_i: int = _pick_next_cell(cur_i, -1)
			_rich_w_target_cell[i] = nxt_i
			_rich_w_target[i] = _cell_world_pos[nxt_i]
		var tgt_i: int = _rich_w_target_cell[i]
		var sort_y: float = _cell_sort_y[cur_i]
		if tgt_i >= 0 and tgt_i < cell_cnt:
			sort_y = maxf(sort_y, _cell_sort_y[tgt_i])
		var pos_w: Vector2 = _rich_w_pos[i]
		sp.scale = Vector2(_cur_rich_scale, _cur_rich_scale)
		sp.position = Vector2(pos_w.x, sort_y)
		sp.offset = Vector2(-_rich_cell_w * 0.5, -float(RICH_ROW_FEET_Y[0]) - (sort_y - pos_w.y) * inv_sc)
		sp.flip_h = (_rich_w_target[i].x - pos_w.x < -0.1)
		sp.texture = walker_row[0 if is_instant else (int(_rich_w_phase[i]) % walker_row.size())] as Texture2D
		sp.visible = true

	var occupied: Dictionary = {}
	var market_spots: Array[int] = _collect_landmark_adjacent_cells(["market", "tavern", "broker"], occupied)

	# Row 1: static chatting merchant pairs
	_chat_active = 0
	if _rich_frames.size() >= 2:
		var chat_row: Array = _rich_frames[1] as Array
		var target_chat: int = mini(_chat_pool.size(), mini(cell_cnt, maxi(2, int(_cit_active / 8))))
		for ci in range(_chat_pool.size()):
			var csp: Sprite2D = _chat_pool[ci]
			if ci >= target_chat:
				csp.visible = false
				continue
			var chosen: int = -1
			if not market_spots.is_empty():
				var m_idx: int = (ci * 5 + 2) % market_spots.size()
				for step in range(market_spots.size()):
					var cand: int = market_spots[(m_idx + step) % market_spots.size()]
					if not occupied.has(cand):
						chosen = cand
						break
			if chosen < 0:
				var f_idx: int = (ci * 31 + 13) % cell_cnt
				for step2 in range(cell_cnt):
					var cand2: int = (f_idx + step2) % cell_cnt
					if not occupied.has(cand2):
						chosen = cand2
						break
			if chosen < 0:
				csp.visible = false
				continue
			occupied[chosen] = true
			_chat_cell[ci] = chosen
			var cp: Vector2 = _cell_world_pos[chosen]
			var csy: float = _cell_sort_y[chosen]
			csp.scale = Vector2(_cur_rich_scale, _cur_rich_scale)
			csp.position = Vector2(cp.x, csy)
			csp.offset = Vector2(-_rich_cell_w * 0.5, -float(RICH_ROW_FEET_Y[1]) - (csy - cp.y) * inv_sc)
			csp.flip_h = (ci % 2 == 1)
			csp.texture = chat_row[0 if is_instant else (int(_chat_phase[ci]) % chat_row.size())] as Texture2D
			csp.visible = true
			_chat_active += 1

	# Row 2: static peddlers near market/tavern
	_peddler_active = 0
	if _rich_frames.size() >= 3:
		var ped_row: Array = _rich_frames[2] as Array
		var target_ped: int = mini(_peddler_pool.size(), mini(cell_cnt, maxi(2, int(_cit_active / 10))))
		for pi in range(_peddler_pool.size()):
			var psp: Sprite2D = _peddler_pool[pi]
			if pi >= target_ped:
				psp.visible = false
				continue
			var chosen_p: int = -1
			if not market_spots.is_empty():
				var p_idx: int = (pi * 7 + 1) % market_spots.size()
				for step_p in range(market_spots.size()):
					var cand_p: int = market_spots[(p_idx + step_p) % market_spots.size()]
					if not occupied.has(cand_p):
						chosen_p = cand_p
						break
			if chosen_p < 0:
				var pf_idx: int = (pi * 41 + 19) % cell_cnt
				for step_p2 in range(cell_cnt):
					var cand_p2: int = (pf_idx + step_p2) % cell_cnt
					if not occupied.has(cand_p2):
						chosen_p = cand_p2
						break
			if chosen_p < 0:
				psp.visible = false
				continue
			occupied[chosen_p] = true
			_peddler_cell[pi] = chosen_p
			var pp_pos: Vector2 = _cell_world_pos[chosen_p]
			var psy: float = _cell_sort_y[chosen_p]
			psp.scale = Vector2(_cur_rich_scale, _cur_rich_scale)
			psp.position = Vector2(pp_pos.x, psy)
			psp.offset = Vector2(-_rich_cell_w * 0.5, -float(RICH_ROW_FEET_Y[2]) - (psy - pp_pos.y) * inv_sc)
			psp.flip_h = (pi % 2 == 1)
			psp.texture = ped_row[0 if is_instant else (int(_peddler_phase[pi]) % ped_row.size())] as Texture2D
			psp.visible = true
			_peddler_active += 1


func _pick_next_road_cell(cur_idx: int, prev_idx: int) -> int:
	if cur_idx < 0 or cur_idx >= _road_neighbors.size():
		return _pick_next_cell(cur_idx, prev_idx)
	var rnbrs: PackedInt32Array = _road_neighbors[cur_idx] as PackedInt32Array
	if rnbrs.is_empty():
		return _pick_next_cell(cur_idx, prev_idx)
	if rnbrs.size() == 1:
		return rnbrs[0]
	_cit_rng_state = (_cit_rng_state * 1103515245 + 12345) & 0x7FFFFFFF
	var start: int = _cit_rng_state % rnbrs.size()
	for off in range(rnbrs.size()):
		var cand: int = rnbrs[(start + off) % rnbrs.size()]
		if cand != prev_idx:
			return cand
	return rnbrs[0]


func _sync_vehicles(population: int, _g_scale: float, has_cells: bool) -> void:
	var cell_cnt: int = _cell_world_pos.size()
	if not has_cells or cell_cnt == 0 or _veh_frames.is_empty():
		_veh_active = 0
		for sp in _veh_pool:
			sp.visible = false
		return
	var vc: Dictionary = _cfg.get("vehicles", {}) as Dictionary
	var min_v: int = int(vc.get("min_active", 3))
	var max_v: int = int(vc.get("max_active", 8))
	var pop_per_v: int = maxi(1, int(vc.get("pop_per_vehicle", 180)))
	_veh_active = clampi(int(population / pop_per_v), min_v, mini(max_v, _veh_pool.size()))

	var use_roads: bool = not _road_cell_indices.is_empty()
	var pool_cnt: int = _road_cell_indices.size() if use_roads else cell_cnt
	var is_instant: bool = UIMotion.is_instant()
	var inv_sc: float = 1.0 / _cur_veh_scale
	for i in range(_veh_pool.size()):
		var sp: Sprite2D = _veh_pool[i]
		if i >= _veh_active:
			sp.visible = false
			continue
		var cur_i: int = _veh_cur_cell[i]
		if is_instant or cur_i < 0 or cur_i >= cell_cnt:
			var pick_slot: int = (i * 19 + 3) % pool_cnt
			cur_i = _road_cell_indices[pick_slot] if use_roads else pick_slot
			_veh_cur_cell[i] = cur_i
			_veh_prev_cell[i] = -1
			_veh_pos[i] = _cell_world_pos[cur_i]
			var nxt_i: int = _pick_next_road_cell(cur_i, -1) if use_roads else _pick_next_cell(cur_i, -1)
			_veh_target_cell[i] = nxt_i
			_veh_target[i] = _cell_world_pos[nxt_i]
		var tgt_i: int = _veh_target_cell[i]
		var sort_y: float = _cell_sort_y[cur_i]
		if tgt_i >= 0 and tgt_i < cell_cnt:
			sort_y = maxf(sort_y, _cell_sort_y[tgt_i])
		var pos_v: Vector2 = _veh_pos[i]
		var r_idx: int = _veh_role[i] % _veh_frames.size()
		var feet_y: float = float(VEHICLE_ROW_FEET_Y[r_idx % VEHICLE_ROW_FEET_Y.size()])
		sp.scale = Vector2(_cur_veh_scale, _cur_veh_scale)
		sp.position = Vector2(pos_v.x, sort_y)
		sp.offset = Vector2(-_veh_cell_w * 0.5, -feet_y - (sort_y - pos_v.y) * inv_sc)
		sp.flip_h = (_veh_target[i].x - pos_v.x < -0.1)
		var r_arr: Array = _veh_frames[r_idx] as Array
		sp.texture = r_arr[0 if is_instant else (int(_veh_phase[i]) % r_arr.size())] as Texture2D
		sp.visible = true


func _sync_sampans(tpl: Dictionary, ship_centers: Array, population: int) -> void:
	if _sampan_root == null or tpl.is_empty() or _sampan_frames.is_empty():
		_sampan_active = 0
		for sp in _sampan_pool:
			sp.visible = false
		return
	var sc: Dictionary = _cfg.get("sampans", {}) as Dictionary
	var min_s: int = int(sc.get("min_active", 2))
	var max_s: int = int(sc.get("max_active", 5))
	_sampan_active = clampi(min_s + int(population / 1200), min_s, mini(max_s, _sampan_pool.size()))

	var cols: int = int(tpl.get("cols", 74))
	var rows: int = int(tpl.get("rows", 74))
	var w_axis: String = String(tpl.get("water_axis", "gy"))
	var w_min: float = float(tpl.get("water_min_index", 62))
	var is_instant: bool = UIMotion.is_instant()

	for i in range(_sampan_pool.size()):
		var sp: Sprite2D = _sampan_pool[i]
		if i >= _sampan_active:
			sp.visible = false
			continue
		var lane_depth: float = w_min + 4.5 + float(i % 3) * 3.2
		var p_a: Vector2
		var p_b: Vector2
		if w_axis == "gx":
			p_a = _grid_to_world_tpl(tpl, lane_depth, 10.0 + float(i * 9 % 28))
			p_b = _grid_to_world_tpl(tpl, lane_depth, minf(float(rows - 4), 34.0 + float(i * 11 % 26)))
		else:
			p_a = _grid_to_world_tpl(tpl, 10.0 + float(i * 9 % 28), lane_depth)
			p_b = _grid_to_world_tpl(tpl, minf(float(cols - 4), 34.0 + float(i * 11 % 26)), lane_depth)
		var seg_vec: Vector2 = p_b - p_a
		var seg_len: float = maxf(160.0, seg_vec.length())
		var seg_dir: Vector2 = seg_vec.normalized()
		# 若起點靠近停泊大船泊位，順航線外推避開
		var origin: Vector2 = p_a
		var test_pt: Vector2 = origin + seg_dir * (seg_len * (0.20 + float(i) * 0.14))
		for _try in range(6):
			var blocked: bool = false
			for sc_v in ship_centers:
				if test_pt.distance_to(sc_v as Vector2) < SAMPAN_MOORED_CLEARANCE_PX:
					blocked = true
					break
			if not blocked:
				break
			test_pt += Vector2(seg_dir.y, -seg_dir.x).abs() * 38.0
			origin += Vector2(seg_dir.y, -seg_dir.x).abs() * 38.0
		_sampan_origin[i] = origin
		_sampan_dir[i] = seg_dir
		_sampan_span[i] = seg_len
		if is_instant or _sampan_dist[i] <= 0.0:
			_sampan_dist[i] = clampf(seg_len * (0.18 + float(i) * 0.16), 0.0, seg_len)
		_sampan_base_pos[i] = origin + seg_dir * _sampan_dist[i]
		sp.position = _sampan_base_pos[i]
		sp.flip_h = (seg_dir.x * _sampan_dir_sign[i] < 0.0)
		sp.texture = _sampan_frames[0 if is_instant else (int(_sampan_phase[i]) % _sampan_frames.size())] as Texture2D
		sp.visible = true


func _sync_birds(population: int) -> void:
	if _atmosphere_root == null or _bird_frames.is_empty():
		_bird_active = 0
		for sp in _bird_pool:
			sp.visible = false
		return
	var bc: Dictionary = _cfg.get("birds", {}) as Dictionary
	var min_f: int = int(bc.get("min_flocks", 2))
	var max_f: int = int(bc.get("max_flocks", 3))
	_bird_active = clampi(max_f if population >= 1800 else min_f, min_f, mini(max_f, _bird_pool.size()))
	var is_instant: bool = UIMotion.is_instant()
	var seeded_pts: Array[Vector2] = [
		Vector2(980.0, 680.0),
		Vector2(2040.0, 960.0),
		Vector2(1540.0, 1520.0),
	]
	for i in range(_bird_pool.size()):
		var sp: Sprite2D = _bird_pool[i]
		if i >= _bird_active:
			sp.visible = false
			continue
		if is_instant:
			_bird_pos[i] = seeded_pts[i % seeded_pts.size()]
		sp.position = _bird_pos[i]
		sp.flip_h = (_bird_vel[i].x < 0.0)
		sp.texture = _bird_frames[0 if is_instant else (int(_bird_phase[i]) % _bird_frames.size())] as Texture2D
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
	if UIMotion.is_instant():
		# 確定性定格：所有精靈圖鎖定於 frame 0，雲影與季節粒子停在靜止態
		if _petal_particles != null:
			_petal_particles.speed_scale = 0.0
			_petal_particles.emitting = false
		return
	var dt: float = minf(delta, 0.08)
	_cit_time_accum += dt

	# 1. 一般行走市民
	if _cit_active > 0 and not _cell_world_pos.is_empty() and not _citizen_frames.is_empty():
		var frame_step: float = _cit_anim_fps * dt
		var cell_cnt: int = _cell_sort_y.size()
		var inv_c_sc: float = 1.0 / _cur_cit_scale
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
			var ci_now: int = _cit_cur_cell[i]
			var ci_tgt: int = _cit_target_cell[i]
			var cit_sort_y: float = pos.y
			if ci_now >= 0 and ci_now < cell_cnt:
				cit_sort_y = _cell_sort_y[ci_now]
				if ci_tgt >= 0 and ci_tgt < cell_cnt:
					cit_sort_y = maxf(cit_sort_y, _cell_sort_y[ci_tgt])
			var delta_y: float = cit_sort_y - pos.y
			sp.position = Vector2(pos.x, cit_sort_y)
			sp.offset = Vector2(_citizen_half_w, _citizen_feet_offset_y - delta_y * inv_c_sc)
			var ph: float = _cit_phase[i] + frame_step
			_cit_phase[i] = ph
			var role_arr: Array = _citizen_frames[_cit_role[i]] as Array
			sp.texture = role_arr[int(ph) % role_arr.size()] as Texture2D

	# 2. 撐傘雅士／對語商賈／叫賣小販
	if not _rich_frames.is_empty():
		var r_step: float = _rich_anim_fps * dt
		var r_cell_cnt: int = _cell_sort_y.size()
		var inv_r_sc: float = 1.0 / _cur_rich_scale
		var w_row: Array = _rich_frames[0] as Array
		for wi in range(_rich_w_active):
			var wsp: Sprite2D = _rich_walker_pool[wi]
			if not wsp.visible:
				continue
			var wp: Vector2 = _rich_w_pos[wi]
			var wt: Vector2 = _rich_w_target[wi]
			var wdx: float = wt.x - wp.x
			var wdy: float = wt.y - wp.y
			var wd2: float = wdx * wdx + wdy * wdy
			var w_sd: float = _rich_w_speed[wi] * dt
			if wd2 <= w_sd * w_sd:
				wp = wt
				var wprev: int = _rich_w_cur_cell[wi]
				var wcur: int = _rich_w_target_cell[wi]
				var wnxt: int = _pick_next_cell(wcur, wprev)
				_rich_w_prev_cell[wi] = wprev
				_rich_w_cur_cell[wi] = wcur
				_rich_w_target_cell[wi] = wnxt
				wt = _cell_world_pos[wnxt]
				_rich_w_target[wi] = wt
				wdx = wt.x - wp.x
			else:
				var inv_wd: float = 1.0 / sqrt(wd2)
				wp.x += wdx * inv_wd * w_sd
				wp.y += wdy * inv_wd * w_sd
			_rich_w_pos[wi] = wp
			wsp.flip_h = (wdx < -0.1)
			var w_sy: float = wp.y
			var wc_now: int = _rich_w_cur_cell[wi]
			var wc_tgt: int = _rich_w_target_cell[wi]
			if wc_now >= 0 and wc_now < r_cell_cnt:
				w_sy = _cell_sort_y[wc_now]
				if wc_tgt >= 0 and wc_tgt < r_cell_cnt:
					w_sy = maxf(w_sy, _cell_sort_y[wc_tgt])
			wsp.position = Vector2(wp.x, w_sy)
			wsp.offset = Vector2(-_rich_cell_w * 0.5, -float(RICH_ROW_FEET_Y[0]) - (w_sy - wp.y) * inv_r_sc)
			var wph: float = _rich_w_phase[wi] + r_step
			_rich_w_phase[wi] = wph
			wsp.texture = w_row[int(wph) % w_row.size()] as Texture2D

		if _rich_frames.size() >= 2:
			var c_row: Array = _rich_frames[1] as Array
			for ci in range(_chat_active):
				var csp: Sprite2D = _chat_pool[ci]
				if csp.visible:
					var cph: float = _chat_phase[ci] + r_step * 0.55
					_chat_phase[ci] = cph
					csp.texture = c_row[int(cph) % c_row.size()] as Texture2D
		if _rich_frames.size() >= 3:
			var p_row: Array = _rich_frames[2] as Array
			for pi in range(_peddler_active):
				var psp: Sprite2D = _peddler_pool[pi]
				if psp.visible:
					var pph: float = _peddler_phase[pi] + r_step * 0.70
					_peddler_phase[pi] = pph
					psp.texture = p_row[int(pph) % p_row.size()] as Texture2D

	# 3. 道路雙向車馬／獨輪車／挑夫
	if _veh_active > 0 and not _cell_world_pos.is_empty() and not _veh_frames.is_empty():
		var v_step: float = _veh_anim_fps * dt
		var v_cell_cnt: int = _cell_sort_y.size()
		var inv_v_sc: float = 1.0 / _cur_veh_scale
		var has_roads: bool = not _road_cell_indices.is_empty()
		for vi in range(_veh_active):
			var vsp: Sprite2D = _veh_pool[vi]
			if not vsp.visible:
				continue
			var vp: Vector2 = _veh_pos[vi]
			var vt: Vector2 = _veh_target[vi]
			var vdx: float = vt.x - vp.x
			var vdy: float = vt.y - vp.y
			var vd2: float = vdx * vdx + vdy * vdy
			var v_sd: float = _veh_speed[vi] * dt
			if vd2 <= v_sd * v_sd:
				vp = vt
				var vprev: int = _veh_cur_cell[vi]
				var vcur: int = _veh_target_cell[vi]
				var vnxt: int = _pick_next_road_cell(vcur, vprev) if has_roads else _pick_next_cell(vcur, vprev)
				_veh_prev_cell[vi] = vprev
				_veh_cur_cell[vi] = vcur
				_veh_target_cell[vi] = vnxt
				vt = _cell_world_pos[vnxt]
				_veh_target[vi] = vt
				vdx = vt.x - vp.x
			else:
				var inv_vd: float = 1.0 / sqrt(vd2)
				vp.x += vdx * inv_vd * v_sd
				vp.y += vdy * inv_vd * v_sd
			_veh_pos[vi] = vp
			vsp.flip_h = (vdx < -0.1)
			var v_sy: float = vp.y
			var vc_now: int = _veh_cur_cell[vi]
			var vc_tgt: int = _veh_target_cell[vi]
			if vc_now >= 0 and vc_now < v_cell_cnt:
				v_sy = _cell_sort_y[vc_now]
				if vc_tgt >= 0 and vc_tgt < v_cell_cnt:
					v_sy = maxf(v_sy, _cell_sort_y[vc_tgt])
			var r_idx: int = _veh_role[vi] % _veh_frames.size()
			var v_feet: float = float(VEHICLE_ROW_FEET_Y[r_idx % VEHICLE_ROW_FEET_Y.size()])
			vsp.position = Vector2(vp.x, v_sy)
			vsp.offset = Vector2(-_veh_cell_w * 0.5, -v_feet - (v_sy - vp.y) * inv_v_sc)
			var vph: float = _veh_phase[vi] + v_step
			_veh_phase[vi] = vph
			var v_arr: Array = _veh_frames[r_idx] as Array
			vsp.texture = v_arr[int(vph) % v_arr.size()] as Texture2D

	# 4. 港灣搖櫓舢舨
	if _sampan_active > 0 and not _sampan_frames.is_empty():
		var s_step: float = _sampan_fps * dt
		for si in range(_sampan_active):
			var ssp: Sprite2D = _sampan_pool[si]
			if not ssp.visible:
				continue
			var d_now: float = _sampan_dist[si] + _sampan_dir_sign[si] * _sampan_speed[si] * dt
			var sp_len: float = _sampan_span[si]
			if d_now >= sp_len:
				d_now = sp_len
				_sampan_dir_sign[si] = -1.0
			elif d_now <= 0.0:
				d_now = 0.0
				_sampan_dir_sign[si] = 1.0
			_sampan_dist[si] = d_now
			var bp: Vector2 = _sampan_origin[si] + _sampan_dir[si] * d_now
			var bob_y: float = sin(_cit_time_accum * _sampan_bob_spd + float(si) * 1.7) * _sampan_bob_amp
			ssp.position = Vector2(bp.x, bp.y + bob_y)
			ssp.flip_h = (_sampan_dir[si].x * _sampan_dir_sign[si] < 0.0)
			var sph: float = _sampan_phase[si] + s_step
			_sampan_phase[si] = sph
			ssp.texture = _sampan_frames[int(sph) % _sampan_frames.size()] as Texture2D

	# 5. 高空飛鳥群
	if _bird_active > 0 and not _bird_frames.is_empty():
		var b_step: float = _bird_fps * dt
		for bi in range(_bird_active):
			var bsp: Sprite2D = _bird_pool[bi]
			if not bsp.visible:
				continue
			var bpos: Vector2 = _bird_pos[bi] + _bird_vel[bi] * dt
			if bpos.x > WORLD_W + 120.0:
				bpos.x = -100.0
			elif bpos.x < -120.0:
				bpos.x = WORLD_W + 100.0
			if bpos.y > WORLD_H + 120.0:
				bpos.y = -100.0
			elif bpos.y < -120.0:
				bpos.y = WORLD_H + 100.0
			_bird_pos[bi] = bpos
			bsp.position = bpos
			var bph: float = _bird_phase[bi] + b_step
			_bird_phase[bi] = bph
			bsp.texture = _bird_frames[int(bph) % _bird_frames.size()] as Texture2D

	# 6. 雲影與四季粒子
	if _cloud_shadow_sprite != null:
		_cloud_pos += _cloud_speed * dt
		if _cloud_pos.x > WORLD_W + 640.0:
			_cloud_pos.x = -640.0
		if _cloud_pos.y > WORLD_H + 480.0:
			_cloud_pos.y = -480.0
		_cloud_shadow_sprite.position = _cloud_pos
	if _petal_particles != null and not _petal_frames.is_empty():
		_petal_particles.speed_scale = 1.0
		if not _petal_particles.emitting:
			_petal_particles.emitting = true


func get_ysort_root() -> Node2D:
	return _ysort_root


func get_bldg_pool_count() -> int:
	return mini(_bldg_pool.size(), _cached_draw_items.size())


func get_bldg_sprite_at(idx: int) -> Sprite2D:
	if idx < 0 or idx >= _bldg_pool.size():
		return null
	return _bldg_pool[idx]


func get_bldg_item_at(idx: int) -> Dictionary:
	if idx < 0 or idx >= _cached_draw_items.size():
		return {}
	return _cached_draw_items[idx] as Dictionary


func get_bldg_scale_at(idx: int) -> float:
	if idx < 0 or idx >= _bldg_scales.size():
		return 0.0
	return _bldg_scales[idx]


func get_cell_sort_y(gx: int, gy: int) -> float:
	var ck: int = (gy << 16) | (gx & 0xFFFF)
	if not _cell_key_to_idx.has(ck):
		return NAN
	var idx: int = int(_cell_key_to_idx[ck])
	return _cell_sort_y[idx] if idx >= 0 and idx < _cell_sort_y.size() else NAN


func is_cell_walkable(gx: int, gy: int) -> bool:
	return _cell_key_to_idx.has((gy << 16) | (gx & 0xFFFF))


func get_bldg_sort_info(bldg_id: String) -> Dictionary:
	for i in range(mini(_bldg_item_ids.size(), _bldg_pool.size())):
		if _bldg_item_ids[i] == bldg_id and _bldg_pool[i].visible:
			var sp: Sprite2D = _bldg_pool[i]
			var anchor: Vector2 = _bldg_anchors[i]
			var sc: float = _bldg_scales[i]
			var ax: float = _bldg_ax[i]
			var ay: float = _bldg_ay[i]
			var rendered_anchor_y: float = sp.position.y + (ay + sp.offset.y) * sc
			return {
				"sort_y": sp.position.y,
				"anchor_y": anchor.y,
				"rendered_anchor_y": rendered_anchor_y,
				"pixel_err_y": absf(rendered_anchor_y - anchor.y),
				"rank": _bldg_ranks[i] if i < _bldg_ranks.size() else -1,
				"ax": ax,
				"sc": sc,
			}
	return {}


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
		"rich_walker_active_count": _rich_w_active,
		"chat_pair_active_count": _chat_active,
		"peddler_active_count": _peddler_active,
		"vehicle_pool_size": _veh_pool.size(),
		"vehicle_active_count": _veh_active,
		"sampan_pool_size": _sampan_pool.size(),
		"sampan_active_count": _sampan_active,
		"bird_flock_pool_size": _bird_pool.size(),
		"bird_flock_active_count": _bird_active,
		"cloud_shadow_ready": _cloud_shadow_sprite != null,
		"petals_ready": _petal_particles != null and not _petal_frames.is_empty(),
		"petals_month": _current_month,
		"petals_season_frame": _current_season_frame,
		"smoke_pool_size": _smoke_pool.size(),
		"smoke_active_count": _active_smoke_count,
		"bldg_pool_size": _bldg_pool.size(),
		"walkable_cell_count": _cell_world_pos.size(),
		"water_shader_ready": _water_shader != null and _water_mat != null,
		"breeze_shader_ready": _breeze_shader != null,
	}
