class_name CityLifeLayer
extends RefCounted
## G35A 城內景動態生命力模組：
## 1. 純 Shader 水墨動態水面（city_ink_water.gdshader）＋ 拍岸白沫 ＋ 停泊船底同心波紋；
## 2. 真實 Y-Sort 建築／城牆／樹木深度層（Sprite2D 物件池，相容 1×1 靜態與 4×1 原位烘焙微動態長條圖）＋ 微風擺動 Shader；
## 3. 12 組 4×4 雙軸四向生態層（全程 flip_h = false，依港階 1..5 動態解鎖）：
##    - 基礎平民（港階 1..5）：平民／挑夫／村婦／行商
##    - 市鎮繁榮（港階 >= 2）：掌櫃／市井婦人／手推貨車
##    - 商港士紳（港階 >= 3）：撐傘仕女
##    - 名城巨埠（港階 >= 4）：錦衣巨賈／四人抬轎
##    - 水面與高空（港階 1..5）：搖櫓舢舨（避開大船泊位）／高空海鳥群
## 4. 緩移雲影（City_Ming_VFX_CloudShadow）與四季落花飛葉（City_Ming_VFX_PetalsLeaves_Sheet）；
## 5. 雙朝向窯爐／灶火建築煙囪淡煙粒子池（掛點偏移統一讀自純整數 city_interior_vfx.json）。

const StrictJson = preload("res://core/io/strict_json.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const VFX_CONFIG_PATH: String = "res://ui/config/city_interior_vfx.json"
const WATER_SHADER_PATH: String = "res://ui/shaders/city_ink_water.gdshader"
const BREEZE_SHADER_PATH: String = "res://ui/shaders/city_breeze_sway.gdshader"

const WORLD_W: float = 3200.0
const WORLD_H: float = 2400.0
const DEFAULT_MONTH: int = 3
const DEFAULT_PORT_TIER: int = 1
const MIN_PORT_TIER: int = 1
const MAX_PORT_TIER: int = 5
const DEFAULT_CELL_PX: int = 256
const SHEET_FRAMES_PER_AXIS: int = 4
const CLOUD_INSTANT_POS: Vector2 = Vector2(1420.0, 1080.0)
const SAMPAN_MOORED_CLEARANCE_PX: float = 135.0
const ANIM_STRIP_SUFFIX: String = "_anim_4x1"

const CITIZEN_ROLE_ORDER: Array[String] = [
	"commoner",
	"porter",
	"woman",
	"merchant",
	"shopkeeper",
	"townswoman",
	"lady",
	"tycoon",
]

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

var _port_tier: int = DEFAULT_PORT_TIER
var _life_sheets_loaded_count: int = 0

var _bldg_pool: Array[Sprite2D] = []
var _bldg_item_ids: Array[String] = []
var _bldg_start_frames: PackedInt32Array = PackedInt32Array()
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
var _cloth_key_set: Dictionary = {}
var _cloth_asset_key: String = ""
var _smoke_emitters_cfg: Dictionary = {}

var _smoke_pool: Array[CPUParticles2D] = []
var _smoke_tex: ImageTexture = null
var _active_smoke_count: int = 0
var _smoke_hidden_idle_count: int = 0
var _smoke_total_particles_active: int = 0
var _smoke_particle_budget: int = 250
var _smoke_cull_margin_px: float = 240.0
var _smoke_wind_dir: Vector2 = Vector2(22.0, -10.0)
var _smoke_spread_deg: float = 20.0
var _smoke_profile_defs: Dictionary = {} # profile_name -> { priority, amount, lifetime, rise_v, sc_min, sc_max, grad }
var _smoke_entries: Array[Dictionary] = [] # active-slot metadata for budget/culling/idle control
var _smoke_active_slots: int = 0

# G38 W1-B: v3 building sockets, animated props/workers pools & runtime workshop states
const DEFAULT_V3_SOCKETS_PATH: String = "res://ui/config/city_v3_meta/all_52_buildings_v3_sockets.json"
const DEFAULT_SMOKE_BUDGET: int = 250
const DEFAULT_SMOKE_POOL_INIT: int = 48

var _cloth_enabled: bool = false
var _v3_sockets_loaded: bool = false
var _v3_socket_def_total: int = 0
var _v3_smoke_def_total: int = 0
var _v3_facings_by_key: Dictionary = {} # "<base>_<SW|SE>" -> { base, facing, south_anchor_px, ground_center_px, sockets, smoke_emitters }

var _v3_prop_hframes: int = SHEET_FRAMES_PER_AXIS
var _v3_prop_vframes: int = 1
var _v3_prop_frame_px: int = DEFAULT_CELL_PX
var _v3_prop_fps: float = 4.2
var _v3_prop_kind_map: Dictionary = {}
var _v3_prop_overrides: Dictionary = {}
var _v3_prop_fit_rules: Dictionary = {}
var _v3_prop_pool: Array[Sprite2D] = []
var _v3_prop_entries: Array[Dictionary] = []
var _v3_prop_active_slots: int = 0
var _v3_prop_time_accum: float = 0.0

var _v3_worker_hframes: int = SHEET_FRAMES_PER_AXIS
var _v3_worker_vframes: int = 1
var _v3_worker_frame_px: int = DEFAULT_CELL_PX
var _v3_worker_feet_y_px: float = 245.0
var _v3_worker_fps: float = 5.0
var _v3_worker_target_h_px: float = 145.0
var _v3_workers_by_base: Dictionary = {}
var _v3_worker_pool: Array[Sprite2D] = []
var _v3_worker_entries: Array[Dictionary] = []
var _v3_worker_active_slots: int = 0
var _v3_worker_hidden_idle_count: int = 0
var _v3_worker_time_accum: float = 0.0

var _bldg_child_entries: Dictionary = {} # bldg_pool_idx -> Array of entry dicts
var _workshop_states: Dictionary = {} # bldg_id -> { active_workers, is_mothballed, is_starved, is_operating }
var _v3_park_root: Node2D = null

# 4×4 行走市民共用物件池（涵蓋 8 種人類角色貼圖）
# 每筆 def: { role, tex, cell_px, half_w, feet_y, row_feet_y: [4], scale_base, min_tier }
var _citizen_role_defs: Array[Dictionary] = []
var _citizen_role_idx_by_id: Dictionary = {}
var _citizen_pool: Array[Sprite2D] = []
var _cit_pos: PackedVector2Array = PackedVector2Array()
var _cit_target: PackedVector2Array = PackedVector2Array()
var _cit_cur_cell: PackedInt32Array = PackedInt32Array()
var _cit_prev_cell: PackedInt32Array = PackedInt32Array()
var _cit_target_cell: PackedInt32Array = PackedInt32Array()
var _cit_speed: PackedFloat32Array = PackedFloat32Array()
var _cit_role: PackedInt32Array = PackedInt32Array()
var _cit_dir_row: PackedInt32Array = PackedInt32Array()
var _cit_phase: PackedFloat32Array = PackedFloat32Array()
var _cit_active: int = 0
var _cit_anim_fps: float = 6.0
var _cit_time_accum: float = 0.0
var _cit_rng_state: int = 20260423
var _last_g_scale: float = 0.625

# 4×4 道路手推貨車／四人抬轎物件池（港階 1 關閉、港階 >= 2 啟用手推貨車、港階 >= 4 分流四人抬轎）
var _veh_defs: Dictionary = {} # "handcart" / "sedan_chair" -> def Dictionary
var _veh_pool: Array[Sprite2D] = []
var _veh_pos: PackedVector2Array = PackedVector2Array()
var _veh_target: PackedVector2Array = PackedVector2Array()
var _veh_cur_cell: PackedInt32Array = PackedInt32Array()
var _veh_prev_cell: PackedInt32Array = PackedInt32Array()
var _veh_target_cell: PackedInt32Array = PackedInt32Array()
var _veh_speed: PackedFloat32Array = PackedFloat32Array()
var _veh_speed_is_sedan: PackedByteArray = PackedByteArray()
var _veh_kind: Array[String] = []
var _veh_dir_row: PackedInt32Array = PackedInt32Array()
var _veh_phase: PackedFloat32Array = PackedFloat32Array()
var _veh_active: int = 0
var _handcart_active: int = 0
var _sedan_active: int = 0
var _veh_anim_fps: float = 6.0
var _veh_spd_min: float = 26.0
var _veh_spd_max: float = 42.0
var _sedan_spd_min: float = 20.0
var _sedan_spd_max: float = 30.0

# 4×4 港灣搖櫓舢舨物件池（避開大船泊位）
var _sampan_tex: Texture2D = null
var _sampan_hf: int = SHEET_FRAMES_PER_AXIS
var _sampan_vf: int = SHEET_FRAMES_PER_AXIS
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

# 4×4 高空海鳥群物件池
var _bird_tex: Texture2D = null
var _bird_hf: int = SHEET_FRAMES_PER_AXIS
var _bird_vf: int = SHEET_FRAMES_PER_AXIS
var _bird_pool: Array[Sprite2D] = []
var _bird_pos: PackedVector2Array = PackedVector2Array()
var _bird_vel: PackedVector2Array = PackedVector2Array()
var _bird_phase: PackedFloat32Array = PackedFloat32Array()
var _bird_active: int = 0
var _bird_fps: float = 6.0

# 雲影與四季落花飛葉
var _cloud_shadow_sprite: Sprite2D = null
var _cloud_pos: Vector2 = CLOUD_INSTANT_POS
var _cloud_speed: Vector2 = Vector2(20.0, 8.0)
var _petal_frames: Array = []
var _petal_particles: CPUParticles2D = null
var _petals_enabled: bool = false
var _season_frame_by_month: Dictionary = {}
var _current_month: int = DEFAULT_MONTH
var _current_season_frame: int = 0

var _cell_world_pos: PackedVector2Array = PackedVector2Array()
var _cell_sort_y: PackedFloat32Array = PackedFloat32Array()
var _cell_ranks: PackedInt32Array = PackedInt32Array()
var _cell_key_to_idx: Dictionary = {}
var _cell_neighbors: Array = [] # Array of PackedInt32Array
var _connected_cell_indices: PackedInt32Array = PackedInt32Array()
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


static func _direction_row_for_vec(d: Vector2) -> int:
	## 依實測 12 張 4×4 精靈圖像素朝向（與 city_v2_manifest.json 之 SE／SW 標籤順序對調，實機以視覺方向為準）：
	##   r0 = 朝螢幕左下（d.x < 0, d.y >= 0，視覺 SW）
	##   r1 = 朝螢幕右下（d.x >= 0, d.y >= 0，視覺 SE）
	##   r2 = 朝螢幕左上（d.x < 0, d.y < 0，視覺 NW）
	##   r3 = 朝螢幕右上（d.x >= 0, d.y < 0，視覺 NE）
	if d.y >= 0.0:
		return 0 if d.x < 0.0 else 1
	return 2 if d.x < 0.0 else 3


static func _strip_anim_suffix(k: String) -> String:
	if k.ends_with(ANIM_STRIP_SUFFIX):
		return k.substr(0, k.length() - ANIM_STRIP_SUFFIX.length())
	return k


static func _strip_facing_suffix(k: String) -> String:
	if k.ends_with("_SW") or k.ends_with("_SE") or k.ends_with("_NW") or k.ends_with("_NE"):
		return k.substr(0, k.length() - 3)
	return k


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
	_cloth_enabled = bool(breeze_cfg.get("cloth_enabled", false))
	_cloth_asset_key = String(breeze_cfg.get("cloth_asset_key", "City_Ming_Wks_T2_Cloth_2x2"))
	_cloth_key_set.clear()
	for ck_v in (breeze_cfg.get("cloth_asset_keys", []) as Array):
		_cloth_key_set[String(ck_v)] = true
	if not _cloth_asset_key.is_empty():
		_cloth_key_set[_cloth_asset_key] = true

	_foliage_key_set.clear()
	for fk_v in (breeze_cfg.get("foliage_asset_keys", []) as Array):
		_foliage_key_set[String(fk_v)] = true

	var smoke_cfg: Dictionary = _cfg.get("smoke", {}) as Dictionary
	_smoke_emitters_cfg = smoke_cfg.get("emitters_by_asset_key", {}) as Dictionary

	var vp_cfg: Dictionary = _cfg.get("v3_props", {}) as Dictionary
	_v3_prop_hframes = maxi(1, int(vp_cfg.get("strip_hframes", SHEET_FRAMES_PER_AXIS)))
	_v3_prop_vframes = maxi(1, int(vp_cfg.get("strip_vframes", 1)))
	_v3_prop_frame_px = maxi(1, int(vp_cfg.get("frame_px", DEFAULT_CELL_PX)))
	_v3_prop_fps = maxf(0.1, float(int(vp_cfg.get("anim_fps_tenths", 42))) / 10.0)
	_v3_prop_kind_map = (vp_cfg.get("prop_kind_map", {}) as Dictionary).duplicate()
	_v3_prop_overrides = (vp_cfg.get("building_prop_overrides", {}) as Dictionary).duplicate(true)
	_v3_prop_fit_rules = (vp_cfg.get("fit_rules_by_kind", {}) as Dictionary).duplicate(true)

	var vw_cfg: Dictionary = _cfg.get("v3_workers", {}) as Dictionary
	_v3_worker_hframes = maxi(1, int(vw_cfg.get("strip_hframes", SHEET_FRAMES_PER_AXIS)))
	_v3_worker_vframes = maxi(1, int(vw_cfg.get("strip_vframes", 1)))
	_v3_worker_frame_px = maxi(1, int(vw_cfg.get("frame_px", DEFAULT_CELL_PX)))
	_v3_worker_feet_y_px = float(clampi(int(vw_cfg.get("feet_y_px", 245)), 1, _v3_worker_frame_px))
	_v3_worker_fps = maxf(0.1, float(int(vw_cfg.get("anim_fps_tenths", 50))) / 10.0)
	_v3_worker_target_h_px = float(maxi(16, int(vw_cfg.get("target_draw_height_px", 145))))
	_v3_workers_by_base = (vw_cfg.get("by_building_base", {}) as Dictionary).duplicate(true)

	var vs_cfg: Dictionary = _cfg.get("v3_smoke", {}) as Dictionary
	_smoke_particle_budget = maxi(1, int(vs_cfg.get("max_total_active_particles", DEFAULT_SMOKE_BUDGET)))
	_smoke_cull_margin_px = float(maxi(0, int(vs_cfg.get("cull_margin_px", 240))))
	_smoke_wind_dir = Vector2(float(int(vs_cfg.get("wind_dir_x", 22))), float(int(vs_cfg.get("wind_dir_y", -10))))
	_smoke_spread_deg = float(maxi(1, int(vs_cfg.get("spread_deg", 20))))

	var sock_path: String = String(_cfg.get("v3_sockets_path", DEFAULT_V3_SOCKETS_PATH))
	_load_v3_sockets(sock_path)


func _load_v3_sockets(sock_path: String) -> void:
	_v3_sockets_loaded = false
	_v3_socket_def_total = 0
	_v3_smoke_def_total = 0
	_v3_facings_by_key.clear()
	if sock_path.is_empty():
		return
	var sf: FileAccess = FileAccess.open(sock_path, FileAccess.READ)
	if sf == null:
		push_warning("CityLifeLayer: 無法開啟 %s" % sock_path)
		return
	var stxt: String = sf.get_as_text()
	sf.close()
	var sparsed: Dictionary = StrictJson.parse(stxt, false)
	if not bool(sparsed.get("ok", false)) or not (sparsed.get("value", null) is Dictionary):
		push_warning("CityLifeLayer: 解析 %s 失敗" % sock_path)
		return
	var root_d: Dictionary = sparsed["value"] as Dictionary
	var bldgs_d: Dictionary = root_d.get("buildings", {}) as Dictionary
	for bk_v in bldgs_d.keys():
		var bk: String = String(bk_v)
		var b_entry: Dictionary = bldgs_d[bk_v] as Dictionary
		var sa: Array = b_entry.get("south_anchor_px", [512, 837]) as Array
		var gc: Array = b_entry.get("ground_center_px", [512, 656]) as Array
		var facings_d: Dictionary = b_entry.get("facings", {}) as Dictionary
		for fk_v in facings_d.keys():
			var fk: String = String(fk_v).to_upper()
			var fv: Dictionary = facings_d[fk_v] as Dictionary
			var socks: Array = fv.get("sockets", []) as Array
			var smks: Array = fv.get("smoke_emitters", []) as Array
			_v3_socket_def_total += socks.size()
			_v3_smoke_def_total += smks.size()
			var full_key: String = "%s_%s" % [bk, fk]
			_v3_facings_by_key[full_key] = {
				"base": bk,
				"facing": fk,
				"south_anchor_px": sa,
				"ground_center_px": gc,
				"sockets": socks,
				"smoke_emitters": smks,
			}
	_v3_sockets_loaded = not _v3_facings_by_key.is_empty()


func _load_shaders() -> void:
	if ResourceLoader.exists(WATER_SHADER_PATH):
		_water_shader = load(WATER_SHADER_PATH) as Shader
	if ResourceLoader.exists(BREEZE_SHADER_PATH):
		_breeze_shader = load(BREEZE_SHADER_PATH) as Shader


func setup(p_assets: AssetProvider, water_parent: Node, ysort_parent: Node, smoke_parent: Node, sampan_parent: Node = null) -> void:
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

	# 1b. 港灣搖櫓舢舨層（優先掛載於浪沫之上之 sampan_parent，避免被駁岸與浪沫壓住）
	_sampan_root = Node2D.new()
	_sampan_root.name = "CitySampanLayer"
	_sampan_root.add_to_group("ui_decorative")
	if sampan_parent != null:
		sampan_parent.add_child(_sampan_root)
	else:
		water_parent.add_child(_sampan_root)

	# 2. 真實 Y-Sort 建築／城牆／樹木／行走市民共用圖層
	_ysort_root = Node2D.new()
	_ysort_root.name = "CityYSortLayer"
	_ysort_root.y_sort_enabled = true
	_ysort_root.add_to_group("ui_decorative")
	ysort_parent.add_child(_ysort_root)

	# 2b. 隱藏停泊節點（集中保管閒置之 v3 道具／工人物件池節點，避免重複建毀）
	_v3_park_root = Node2D.new()
	_v3_park_root.name = "CityV3PoolPark"
	_v3_park_root.visible = false
	_v3_park_root.add_to_group("ui_decorative")
	ysort_parent.add_child(_v3_park_root)

	# 3. 獨立淡煙圖層（位於屋脊之上、避免半切煙頭）
	_smoke_root = Node2D.new()
	_smoke_root.name = "CitySmokeLayer"
	_smoke_root.add_to_group("ui_decorative")
	smoke_parent.add_child(_smoke_root)

	# 3b. 高空海鳥／雲影／四季落花飛葉層（位於屋脊與淡煙之上）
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

	_life_sheets_loaded_count = 0
	_init_smoke_pool()
	_init_citizen_pool()
	_init_vehicle_pool()
	_init_sampan_pool()
	_init_birds_pool()
	_init_cloud_shadow()
	_init_petals_leaves()


func set_port_tier(tier: int) -> void:
	## 依港階（1..5）原地切換市民各階層比重、手推貨車／四人抬轎解鎖與舢舨／海鳥數量（絕不重建節點）。
	var new_tier: int = clampi(tier, MIN_PORT_TIER, MAX_PORT_TIER)
	if new_tier == _port_tier and not _last_tpl.is_empty():
		return
	_port_tier = new_tier
	if _cit_active > 0:
		_assign_citizen_roles_for_tier(_cit_active)
		_refresh_citizen_visuals()
	if not _last_tpl.is_empty():
		var has_cells: bool = not _cell_world_pos.is_empty()
		_sync_vehicles(_last_population, _last_g_scale, has_cells)
		_sync_sampans(_last_tpl, _last_ship_centers, _last_population)
		_sync_birds(_last_population)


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
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, a))
	return ImageTexture.create_from_image(img)


func _rgb_arr_to_color(raw: Variant, fallback: Array) -> Color:
	var arr: Array = raw as Array if raw is Array and (raw as Array).size() >= 3 else fallback
	return Color(
		clampf(float(int(arr[0])) / 255.0, 0.0, 1.0),
		clampf(float(int(arr[1])) / 255.0, 0.0, 1.0),
		clampf(float(int(arr[2])) / 255.0, 0.0, 1.0),
		1.0
	)


func _build_smoke_gradient(c_start: Color, c_mid: Color, c_end: Color, alpha_v: float) -> Gradient:
	var grad := Gradient.new()
	grad.set_color(0, Color(c_start.r, c_start.g, c_start.b, 0.0))
	grad.add_point(0.16, Color(c_start.r, c_start.g, c_start.b, alpha_v))
	grad.add_point(0.58, Color(c_mid.r, c_mid.g, c_mid.b, alpha_v * 0.56))
	grad.set_color(grad.get_point_count() - 1, Color(c_end.r, c_end.g, c_end.b, 0.0))
	return grad


func _make_smoke_particle_node(idx: int) -> CPUParticles2D:
	var cp := CPUParticles2D.new()
	cp.name = "ChimneySmoke_%d" % idx
	cp.texture = _smoke_tex
	cp.amount = 4
	cp.lifetime = 3.0
	cp.preprocess = 2.2
	cp.local_coords = true
	cp.emitting = false
	cp.visible = false
	cp.direction = _smoke_wind_dir.normalized() if _smoke_wind_dir.length_squared() > 0.001 else Vector2(0.9, -0.4).normalized()
	cp.spread = _smoke_spread_deg
	cp.gravity = Vector2(_smoke_wind_dir.x * 0.45, _smoke_wind_dir.y * 0.35 - 4.0)
	cp.initial_velocity_min = 14.0
	cp.initial_velocity_max = 26.0
	cp.scale_amount_min = 0.8
	cp.scale_amount_max = 1.6
	cp.add_to_group("ui_decorative")
	if _smoke_root != null:
		_smoke_root.add_child(cp)
	return cp


func _ensure_smoke_pool_size(needed: int) -> void:
	while _smoke_pool.size() < needed:
		var cp: CPUParticles2D = _make_smoke_particle_node(_smoke_pool.size())
		_smoke_pool.append(cp)


func _init_smoke_pool() -> void:
	var sc: Dictionary = _cfg.get("smoke", {}) as Dictionary
	var vs: Dictionary = _cfg.get("v3_smoke", {}) as Dictionary
	var tex_px: int = int(vs.get("texture_px", sc.get("texture_px", 32)))
	_smoke_tex = _make_soft_smoke_texture(tex_px)

	# 建置 5 檔（三大視覺分級）統一海風煙霧配置
	_smoke_profile_defs.clear()
	var profiles_cfg: Dictionary = vs.get("profiles", {}) as Dictionary
	var def_wind: Vector2 = _smoke_wind_dir if _smoke_wind_dir.length_squared() > 0.001 else Vector2(22.0, -10.0)
	for pk_v in profiles_cfg.keys():
		var pk: String = String(pk_v)
		var pd: Dictionary = profiles_cfg[pk_v] as Dictionary
		var a_v: float = float(int(pd.get("alpha_permille", 500))) / 1000.0
		var c0: Color = _rgb_arr_to_color(pd.get("color_start_rgb", null), [44, 40, 38])
		var c1: Color = _rgb_arr_to_color(pd.get("color_mid_rgb", null), [68, 64, 60])
		var c2: Color = _rgb_arr_to_color(pd.get("color_end_rgb", null), [96, 92, 86])
		var rise_v: float = float(int(pd.get("rise_px_per_sec", 20)))
		var dir_vec: Vector2 = Vector2(def_wind.x, -rise_v + def_wind.y * 0.4).normalized()
		_smoke_profile_defs[pk] = {
			"name": pk,
			"tier": int(pd.get("tier", 1)),
			"priority": int(pd.get("priority", 1)),
			"amount": maxi(1, int(pd.get("amount", 4))),
			"lifetime": maxf(0.4, float(int(pd.get("lifetime_ms", 2800))) / 1000.0),
			"vel_min": rise_v * 0.72,
			"vel_max": rise_v * 1.18,
			"sc_min": float(int(pd.get("scale_min_permille", 650))) / 1000.0,
			"sc_max": float(int(pd.get("scale_max_permille", 1450))) / 1000.0,
			"dir": dir_vec,
			"gravity": Vector2(def_wind.x * 0.45, def_wind.y * 0.35 - 4.0),
			"grad": _build_smoke_gradient(c0, c1, c2, a_v),
		}

	# 保留舊版 fallback 煙霧預設檔（僅當 v3 sockets JSON 無該建築鍵時使用）
	var fb_alpha: float = (float(int(sc["alpha_permille"])) / 1000.0) if sc.has("alpha_permille") else (float(int(sc.get("alpha_pct", 62))) / 100.0)
	var fb_rise: float = float(int(sc.get("rise_px_per_sec", 24)))
	_smoke_profile_defs["__legacy_default__"] = {
		"name": "__legacy_default__",
		"tier": 3,
		"priority": 4,
		"amount": maxi(1, mini(6, int(sc.get("particle_amount", 6)))),
		"lifetime": float(int(sc.get("lifetime_ms", 3200))) / 1000.0,
		"vel_min": fb_rise * 0.72,
		"vel_max": fb_rise * 1.15,
		"sc_min": float(int(sc.get("scale_min_permille", 850))) / 1000.0,
		"sc_max": float(int(sc.get("scale_max_permille", 1850))) / 1000.0,
		"dir": Vector2(def_wind.x, -fb_rise + def_wind.y * 0.4).normalized(),
		"gravity": Vector2(def_wind.x * 0.45, def_wind.y * 0.35 - 4.0),
		"grad": _build_smoke_gradient(
			_rgb_arr_to_color(sc.get("color_start_rgb", null), [44, 40, 38]),
			_rgb_arr_to_color(sc.get("color_mid_rgb", null), [68, 64, 60]),
			_rgb_arr_to_color(sc.get("color_end_rgb", null), [96, 92, 86]),
			fb_alpha
		),
	}

	_smoke_pool.clear()
	var init_pool: int = maxi(DEFAULT_SMOKE_POOL_INIT, int(sc.get("max_emitters", 14)))
	_ensure_smoke_pool_size(init_pool)


func _build_sprite_def(sheet_key: String, meta: Dictionary) -> Dictionary:
	var tex: Texture2D = _assets.get_texture(sheet_key) if _assets != null else null
	if tex == null:
		return {}
	_life_sheets_loaded_count += 1
	var hf: int = maxi(1, int(meta.get("hframes", SHEET_FRAMES_PER_AXIS)))
	var vf: int = maxi(1, int(meta.get("vframes", SHEET_FRAMES_PER_AXIS)))
	var cell_px: int = maxi(1, int(meta.get("cell_px", DEFAULT_CELL_PX)))
	var feet_y: int = clampi(int(meta.get("feet_y_px", cell_px - 20)), 1, cell_px)
	var row_feet_raw: Array = meta.get("row_feet_y_px", []) as Array
	var row_feet := PackedInt32Array()
	row_feet.resize(vf)
	for r in range(vf):
		row_feet[r] = clampi(int(row_feet_raw[r]), 1, cell_px) if r < row_feet_raw.size() else feet_y
	var draw_h: float = float(maxi(1, int(meta.get("draw_height_base_px", 56))))
	return {
		"key": sheet_key,
		"role": String(meta.get("role", "")),
		"category": String(meta.get("category", "")),
		"min_tier": clampi(int(meta.get("min_port_tier", MIN_PORT_TIER)), MIN_PORT_TIER, MAX_PORT_TIER),
		"tex": tex,
		"hframes": hf,
		"vframes": vf,
		"cell_px": cell_px,
		"half_w": -float(cell_px) * 0.5,
		"feet_y": feet_y,
		"row_feet_y": row_feet,
		"scale_base": draw_h / maxf(1.0, float(feet_y)),
	}


func _init_citizen_pool() -> void:
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var ls: Dictionary = _cfg.get("life_sprites", {}) as Dictionary
	var pool_max: int = maxi(1, int(cc.get("pool_max", 60)))
	var spd_min: float = float(int(cc.get("speed_world_px_per_sec_min", 22)))
	var spd_max: float = float(int(cc.get("speed_world_px_per_sec_max", 36)))
	_cit_anim_fps = float(maxi(1, int(cc.get("anim_fps", 6))))

	_citizen_role_defs.clear()
	_citizen_role_idx_by_id.clear()
	var key_by_role: Dictionary = {}
	for sk_v in ls.keys():
		var sk: String = String(sk_v)
		var meta: Dictionary = ls[sk] as Dictionary
		if String(meta.get("category", "")) == "citizen":
			key_by_role[String(meta.get("role", ""))] = sk

	for role_id in CITIZEN_ROLE_ORDER:
		if not key_by_role.has(role_id):
			continue
		var sk_c: String = String(key_by_role[role_id])
		var def: Dictionary = _build_sprite_def(sk_c, ls[sk_c] as Dictionary)
		if def.is_empty():
			continue
		_citizen_role_idx_by_id[role_id] = _citizen_role_defs.size()
		_citizen_role_defs.append(def)

	_cit_pos.resize(pool_max)
	_cit_target.resize(pool_max)
	_cit_cur_cell.resize(pool_max)
	_cit_prev_cell.resize(pool_max)
	_cit_target_cell.resize(pool_max)
	_cit_speed.resize(pool_max)
	_cit_role.resize(pool_max)
	_cit_dir_row.resize(pool_max)
	_cit_phase.resize(pool_max)
	_citizen_pool.clear()

	var spd_span: float = maxf(1.0, spd_max - spd_min)
	for i in range(pool_max):
		var sp := Sprite2D.new()
		sp.name = "CitizenWalker_%d" % i
		sp.centered = false
		sp.flip_h = false
		sp.hframes = SHEET_FRAMES_PER_AXIS
		sp.vframes = SHEET_FRAMES_PER_AXIS
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		_ysort_root.add_child(sp)
		_citizen_pool.append(sp)
		_cit_role[i] = 0
		_cit_dir_row[i] = 0
		_cit_speed[i] = spd_min + float((i * 37) % 100) / 100.0 * spd_span
		_cit_phase[i] = float(i) * 0.618
		_cit_cur_cell[i] = -1
		_cit_prev_cell[i] = -1
		_cit_target_cell[i] = -1

	_assign_citizen_roles_for_tier(pool_max)


func _assign_citizen_roles_for_tier(active_count: int) -> void:
	if _citizen_role_defs.is_empty():
		return
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var tier_weights_map: Dictionary = cc.get("tier_role_weights", {}) as Dictionary
	var w_dict: Dictionary = tier_weights_map.get(str(_port_tier), tier_weights_map.get("1", {})) as Dictionary

	# 建立確定性加權表（總權重 100），使任意啟用人數皆精準貼近該港階社會階層比例
	var role_indices: Array[int] = []
	var weights: Array[int] = []
	var total_w: int = 0
	for def_i in range(_citizen_role_defs.size()):
		var def: Dictionary = _citizen_role_defs[def_i]
		if int(def["min_tier"]) > _port_tier:
			continue
		var rid: String = String(def["role"])
		var w: int = maxi(0, int(w_dict.get(rid, 0)))
		if w > 0:
			role_indices.append(def_i)
			weights.append(w)
			total_w += w
	if total_w <= 0:
		for i in range(_citizen_pool.size()):
			_cit_role[i] = 0
		return

	# 以黃金步長分散打散角色索引，避免畫面左上角清一色平民
	var n_active: int = clampi(active_count, 0, _citizen_pool.size())
	var counts: Array[int] = []
	counts.resize(role_indices.size())
	var assigned: int = 0
	for k in range(role_indices.size()):
		var c: int = int(floor(float(n_active * weights[k]) / float(total_w)))
		counts[k] = c
		assigned += c
	# 將整除餘數依權重由大到小補齊
	var rem: int = n_active - assigned
	var order: Array[int] = []
	for k in range(role_indices.size()):
		order.append(k)
	order.sort_custom(func(a: int, b: int) -> bool:
		var fa: int = (n_active * weights[a]) % total_w
		var fb: int = (n_active * weights[b]) % total_w
		if fa != fb:
			return fa > fb
		return weights[a] > weights[b]
	)
	for r_i in range(rem):
		counts[order[r_i % order.size()]] += 1

	var bag: Array[int] = []
	for k in range(role_indices.size()):
		for _j in range(counts[k]):
			bag.append(role_indices[k])
	var bag_len: int = bag.size()
	var stride: int = 1
	if bag_len > 1:
		for cand in [7, 11, 13, 17, 19, 23, 29, 31, 37]:
			if _gcd(cand, bag_len) == 1:
				stride = cand
				break
	for i in range(n_active):
		var pick: int = (i * stride + 3) % bag_len if bag_len > 0 else 0
		_cit_role[i] = bag[pick] if bag_len > 0 else 0
	for i in range(n_active, _citizen_pool.size()):
		_cit_role[i] = role_indices[i % role_indices.size()]


static func _gcd(a: int, b: int) -> int:
	var x: int = absi(a)
	var y: int = absi(b)
	while y != 0:
		var t: int = x % y
		x = y
		y = t
	return x


func _apply_citizen_sprite_frame(ci: int, is_instant: bool) -> void:
	var sp: Sprite2D = _citizen_pool[ci]
	if _citizen_role_defs.is_empty():
		sp.visible = false
		return
	var r_idx: int = clampi(_cit_role[ci], 0, _citizen_role_defs.size() - 1)
	var def: Dictionary = _citizen_role_defs[r_idx]
	var tex: Texture2D = def["tex"] as Texture2D
	if tex == null:
		sp.visible = false
		return
	var hf: int = int(def["hframes"])
	var vf: int = int(def["vframes"])
	var sc: float = maxf(0.001, float(def["scale_base"]) * _last_g_scale)
	var dir_row: int = clampi(_cit_dir_row[ci], 0, vf - 1)
	var row_feet: PackedInt32Array = def["row_feet_y"] as PackedInt32Array
	var feet_y: float = float(row_feet[dir_row]) if dir_row < row_feet.size() else float(def["feet_y"])
	var pos_c: Vector2 = _cit_pos[ci]
	var cell_cnt: int = _cell_sort_y.size()
	var cit_sort_y: float = pos_c.y
	var cur_i: int = _cit_cur_cell[ci]
	var tgt_i: int = _cit_target_cell[ci]
	if cur_i >= 0 and cur_i < cell_cnt:
		cit_sort_y = _cell_sort_y[cur_i]
		if tgt_i >= 0 and tgt_i < cell_cnt:
			cit_sort_y = maxf(cit_sort_y, _cell_sort_y[tgt_i])
	var dy_c: float = cit_sort_y - pos_c.y
	var anim_col: int = 0 if is_instant else (int(floorf(_cit_phase[ci])) % hf)
	sp.texture = tex
	sp.hframes = hf
	sp.vframes = vf
	sp.flip_h = false
	sp.frame_coords = Vector2i(anim_col, dir_row)
	sp.scale = Vector2(sc, sc)
	sp.position = Vector2(pos_c.x, cit_sort_y)
	sp.offset = Vector2(float(def["half_w"]), -feet_y - dy_c / sc)


func _refresh_citizen_visuals() -> void:
	if _cell_world_pos.is_empty():
		return
	var is_instant: bool = UIMotion.is_instant()
	for ci in range(_citizen_pool.size()):
		if ci >= _cit_active:
			_citizen_pool[ci].visible = false
			continue
		_apply_citizen_sprite_frame(ci, is_instant)
		_citizen_pool[ci].visible = true


func _init_vehicle_pool() -> void:
	var vc: Dictionary = _cfg.get("vehicles", {}) as Dictionary
	var ls: Dictionary = _cfg.get("life_sprites", {}) as Dictionary
	var pool_max: int = maxi(1, int(vc.get("pool_max", vc.get("max_active", 8))))
	_veh_anim_fps = float(maxi(1, int(vc.get("anim_fps", 6))))
	_veh_spd_min = float(int(vc.get("speed_world_px_per_sec_min", 26)))
	_veh_spd_max = float(int(vc.get("speed_world_px_per_sec_max", 42)))
	_sedan_spd_min = float(int(vc.get("sedan_speed_world_px_per_sec_min", 20)))
	_sedan_spd_max = float(int(vc.get("sedan_speed_world_px_per_sec_max", 30)))

	_veh_defs.clear()
	for sk_v in ls.keys():
		var sk: String = String(sk_v)
		var meta: Dictionary = ls[sk] as Dictionary
		if String(meta.get("category", "")) == "vehicle":
			var def: Dictionary = _build_sprite_def(sk, meta)
			if not def.is_empty():
				_veh_defs[String(def["role"])] = def

	_veh_pool.clear()
	_veh_pos.resize(pool_max)
	_veh_target.resize(pool_max)
	_veh_cur_cell.resize(pool_max)
	_veh_prev_cell.resize(pool_max)
	_veh_target_cell.resize(pool_max)
	_veh_speed.resize(pool_max)
	_veh_speed_is_sedan.resize(pool_max)
	_veh_kind.resize(pool_max)
	_veh_dir_row.resize(pool_max)
	_veh_phase.resize(pool_max)

	var spd_span: float = maxf(1.0, _veh_spd_max - _veh_spd_min)
	for i in range(pool_max):
		var sp := Sprite2D.new()
		sp.name = "RoadVehicle_%d" % i
		sp.centered = false
		sp.flip_h = false
		sp.hframes = SHEET_FRAMES_PER_AXIS
		sp.vframes = SHEET_FRAMES_PER_AXIS
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		_ysort_root.add_child(sp)
		_veh_pool.append(sp)
		_veh_kind[i] = "handcart"
		_veh_speed_is_sedan[i] = 0
		_veh_speed[i] = _veh_spd_min + float((i * 43 + 7) % 100) / 100.0 * spd_span
		_veh_dir_row[i] = 0
		_veh_phase[i] = float(i) * 0.83
		_veh_cur_cell[i] = -1
		_veh_prev_cell[i] = -1
		_veh_target_cell[i] = -1


func _init_sampan_pool() -> void:
	var sc: Dictionary = _cfg.get("sampans", {}) as Dictionary
	var ls: Dictionary = _cfg.get("life_sprites", {}) as Dictionary
	var sheet_key: String = String(sc.get("sheet_key", "Sprite_Ming_Water_Sampan_4x4"))
	var meta: Dictionary = ls.get(sheet_key, {}) as Dictionary
	_sampan_hf = maxi(1, int(sc.get("hframes", meta.get("hframes", SHEET_FRAMES_PER_AXIS))))
	_sampan_vf = maxi(1, int(sc.get("vframes", meta.get("vframes", SHEET_FRAMES_PER_AXIS))))
	var pool_max: int = maxi(1, int(sc.get("max_active", 5)))
	_sampan_fps = float(maxi(1, int(sc.get("anim_fps", 4))))
	_sampan_draw_px = float(int(sc.get("draw_px", meta.get("draw_px", 74))))
	_sampan_bob_amp = float(int(sc.get("bob_amp_tenths_px", 22))) / 10.0
	_sampan_bob_spd = float(int(sc.get("bob_speed_permille", 1700))) / 1000.0
	var spd_min: float = float(int(sc.get("speed_world_px_per_sec_min", 14)))
	var spd_max: float = float(int(sc.get("speed_world_px_per_sec_max", 24)))
	var spd_span: float = maxf(1.0, spd_max - spd_min)

	_sampan_tex = _assets.get_texture(sheet_key) if _assets != null else null
	if _sampan_tex != null:
		_life_sheets_loaded_count += 1
	var cell_w: float = float(maxi(1, int(meta.get("cell_px", DEFAULT_CELL_PX))))
	if _sampan_tex != null:
		cell_w = maxf(1.0, float(_sampan_tex.get_width()) / float(_sampan_hf))
	var s_sc: float = _sampan_draw_px / cell_w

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
		sp.flip_h = false
		sp.scale = Vector2(s_sc, s_sc)
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		if _sampan_tex != null:
			sp.texture = _sampan_tex
			sp.hframes = _sampan_hf
			sp.vframes = _sampan_vf
			sp.frame_coords = Vector2i(0, 0)
		_sampan_root.add_child(sp)
		_sampan_pool.append(sp)
		_sampan_speed[i] = spd_min + float((i * 31 + 5) % 100) / 100.0 * spd_span
		_sampan_phase[i] = float(i) * 1.31
		_sampan_dir_sign[i] = 1.0 if (i % 2 == 0) else -1.0
		_sampan_dist[i] = 0.0
		_sampan_span[i] = 240.0


func _init_birds_pool() -> void:
	var bc: Dictionary = _cfg.get("birds", {}) as Dictionary
	var ls: Dictionary = _cfg.get("life_sprites", {}) as Dictionary
	var sheet_key: String = String(bc.get("sheet_key", "Sprite_Ming_Sky_Seabird_4x4"))
	var meta: Dictionary = ls.get(sheet_key, {}) as Dictionary
	_bird_hf = maxi(1, int(bc.get("hframes", meta.get("hframes", SHEET_FRAMES_PER_AXIS))))
	_bird_vf = maxi(1, int(bc.get("vframes", meta.get("vframes", SHEET_FRAMES_PER_AXIS))))
	var max_flocks: int = maxi(1, int(bc.get("max_flocks", 3)))
	_bird_fps = float(maxi(1, int(bc.get("anim_fps", 6))))
	var draw_px: float = float(int(bc.get("draw_px", meta.get("draw_px", 64))))
	var alpha_v: float = float(int(bc.get("alpha_permille", 760))) / 1000.0
	var spd_min: float = float(int(bc.get("speed_world_px_per_sec_min", 42)))
	var spd_max: float = float(int(bc.get("speed_world_px_per_sec_max", 68)))
	var spd_span: float = maxf(1.0, spd_max - spd_min)

	_bird_tex = _assets.get_texture(sheet_key) if _assets != null else null
	if _bird_tex != null:
		_life_sheets_loaded_count += 1
	var cell_w: float = float(maxi(1, int(meta.get("cell_px", DEFAULT_CELL_PX))))
	if _bird_tex != null:
		cell_w = maxf(1.0, float(_bird_tex.get_width()) / float(_bird_hf))
	var b_sc: float = draw_px / cell_w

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
	var seeded_dirs: Array[Vector2] = [
		Vector2(1.0, -0.32).normalized(),
		Vector2(-1.0, 0.28).normalized(),
		Vector2(1.0, 0.34).normalized(),
	]
	for i in range(max_flocks):
		var sp := Sprite2D.new()
		sp.name = "BirdFlock_%d" % i
		sp.centered = true
		sp.flip_h = false
		sp.scale = Vector2(b_sc, b_sc)
		sp.modulate = Color(1.0, 1.0, 1.0, alpha_v)
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		var spd: float = spd_min + float((i * 47 + 13) % 100) / 100.0 * spd_span
		var dir_v: Vector2 = seeded_dirs[i % seeded_dirs.size()]
		_bird_vel[i] = dir_v * spd
		_bird_pos[i] = seeded_pts[i % seeded_pts.size()]
		_bird_phase[i] = float(i) * 1.15
		sp.position = _bird_pos[i]
		if _bird_tex != null:
			sp.texture = _bird_tex
			sp.hframes = _bird_hf
			sp.vframes = _bird_vf
			sp.frame_coords = Vector2i(0, _direction_row_for_vec(_bird_vel[i]))
		_atmosphere_root.add_child(sp)
		_bird_pool.append(sp)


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
	var raw_amount: int = int(pc.get("particle_amount", 0))
	_petals_enabled = bool(pc.get("enabled", true)) and raw_amount > 0
	var amount: int = maxi(1, raw_amount)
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
	if not _petals_enabled:
		_petal_particles.emitting = false
		_petal_particles.visible = false
		_petal_particles.speed_scale = 0.0
		_petal_particles.process_mode = Node.PROCESS_MODE_DISABLED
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
			if not _petals_enabled or UIMotion.is_instant():
				_petal_particles.speed_scale = 0.0
				_petal_particles.emitting = false
				if not _petals_enabled:
					_petal_particles.visible = false
			else:
				_petal_particles.visible = true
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
	var clean_key: String = _strip_anim_suffix(asset_key)
	var base_no_face: String = _strip_facing_suffix(clean_key)
	var bc: Dictionary = _cfg.get("breeze", {}) as Dictionary
	var is_instant: bool = UIMotion.is_instant()
	var t_ovr: float = 1.4 if is_instant else -1.0
	if _foliage_key_set.has(clean_key) or _foliage_key_set.has(base_no_face):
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
	if _cloth_enabled:
		var is_cloth: bool = _cloth_key_set.has(clean_key) or _cloth_key_set.has(base_no_face)
		if not is_cloth and not _cloth_asset_key.is_empty():
			is_cloth = clean_key == _cloth_asset_key or clean_key.begins_with(_cloth_asset_key + "_")
		if is_cloth:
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


func _resolve_smoke_offsets(item: Dictionary, key: String) -> Array:
	var candidates: Array[String] = []
	var base_k: String = String(item.get("base_key", ""))
	if not base_k.is_empty():
		candidates.append(base_k)
	var no_anim: String = _strip_anim_suffix(key)
	if not candidates.has(no_anim):
		candidates.append(no_anim)
	if not candidates.has(key):
		candidates.append(key)
	var base_no_face: String = _strip_facing_suffix(no_anim)
	if not candidates.has(base_no_face):
		candidates.append(base_no_face)
	for ck in candidates:
		if _smoke_emitters_cfg.has(ck):
			return _smoke_emitters_cfg[ck] as Array
	return []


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


func _resolve_v3_facing_entry(item: Dictionary, key: String, lookup_key: String) -> Dictionary:
	var cands: Array[String] = []
	var lk_clean: String = _strip_anim_suffix(lookup_key)
	var k_clean: String = _strip_anim_suffix(key)
	if not lk_clean.is_empty():
		cands.append(lk_clean)
	if not k_clean.is_empty() and not cands.has(k_clean):
		cands.append(k_clean)
	var facing_i: String = String(item.get("facing", "")).strip_edges().to_upper()
	if not facing_i.is_empty():
		var base_l: String = _strip_facing_suffix(lk_clean)
		var comb: String = "%s_%s" % [base_l, facing_i]
		if not cands.has(comb):
			cands.append(comb)
	for ck in cands:
		if _v3_facings_by_key.has(ck):
			return _v3_facings_by_key[ck] as Dictionary
	return {}


func _is_item_operating(item: Dictionary, bid: String) -> bool:
	if String(item.get("kind", "")) != "workshop":
		return true
	var ws: Dictionary = {}
	if not bid.is_empty() and _workshop_states.has(bid):
		ws = _workshop_states[bid] as Dictionary
	if bool(ws.get("is_mothballed", false)) or bool(item.get("is_mothballed", false)):
		return false
	if bool(ws.get("is_starved", false)) or bool(ws.get("material_shortage", false)) or bool(item.get("is_starved", false)):
		return false
	if ws.has("is_operating") and not bool(ws["is_operating"]):
		return false
	if item.has("is_operating") and not bool(item["is_operating"]):
		return false
	if ws.has("active_workers") and int(ws["active_workers"]) <= 0:
		return false
	if item.has("active_workers") and int(item["active_workers"]) <= 0:
		return false
	return true


func _resolve_v3_prop_asset_key(bldg_base: String, facing: String, prop_kind: String) -> String:
	var tmpl: String = ""
	if _v3_prop_overrides.has(bldg_base):
		var ov_d: Dictionary = _v3_prop_overrides[bldg_base] as Dictionary
		if ov_d.has(prop_kind):
			tmpl = String(ov_d[prop_kind])
	if tmpl.is_empty() and _v3_prop_kind_map.has(prop_kind):
		tmpl = String(_v3_prop_kind_map[prop_kind])
	if tmpl.is_empty():
		return ""
	var dir_tag: String = "SE" if facing == "SE" else "SW"
	return tmpl.replace("{DIR}", dir_tag)


func _compute_v3_prop_scale(prop_kind: String, bbox_h_px: int) -> float:
	var rule: Dictionary = _v3_prop_fit_rules.get(prop_kind, {}) as Dictionary
	var frame_den: float = maxf(1.0, float(_v3_prop_frame_px))
	if rule.is_empty():
		return clampf(float(maxi(24, bbox_h_px)), 24.0, 256.0) / frame_den
	var min_px: float = float(int(rule.get("min_px", 24)))
	var max_px: float = float(int(rule.get("max_px", 240)))
	var scale_pm: float = float(int(rule.get("bbox_scale_permille", 1000))) / 1000.0
	var target_h: float = clampf(float(maxi(1, bbox_h_px)) * scale_pm, min_px, max_px)
	return target_h / frame_den


func _attach_pooled_sprite(node: Sprite2D, target_parent: Node) -> void:
	var cur_p: Node = node.get_parent()
	if cur_p == target_parent:
		return
	if cur_p != null:
		cur_p.remove_child(node)
	target_parent.add_child(node)


func _ensure_v3_prop_sprite(slot_idx: int) -> Sprite2D:
	while _v3_prop_pool.size() <= slot_idx:
		var sp := Sprite2D.new()
		sp.name = "V3Prop_%d" % _v3_prop_pool.size()
		sp.centered = true
		sp.z_index = 0
		sp.hframes = _v3_prop_hframes
		sp.vframes = _v3_prop_vframes
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		if _v3_park_root != null:
			_v3_park_root.add_child(sp)
		elif _ysort_root != null:
			_ysort_root.add_child(sp)
		_v3_prop_pool.append(sp)
	return _v3_prop_pool[slot_idx]


func _ensure_v3_worker_sprite(slot_idx: int) -> Sprite2D:
	while _v3_worker_pool.size() <= slot_idx:
		var sp := Sprite2D.new()
		sp.name = "V3Worker_%d" % _v3_worker_pool.size()
		sp.centered = false
		sp.z_index = 0
		sp.hframes = _v3_worker_hframes
		sp.vframes = _v3_worker_vframes
		sp.offset = Vector2(-float(_v3_worker_frame_px) * 0.5, -_v3_worker_feet_y_px)
		sp.visible = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		sp.add_to_group("ui_decorative")
		if _v3_park_root != null:
			_v3_park_root.add_child(sp)
		elif _ysort_root != null:
			_ysort_root.add_child(sp)
		_v3_worker_pool.append(sp)
	return _v3_worker_pool[slot_idx]


func _sync_bldg_children_local_pos(bldg_idx: int) -> void:
	if not _bldg_child_entries.has(bldg_idx):
		return
	if bldg_idx < 0 or bldg_idx >= _bldg_pool.size():
		return
	var parent_sp: Sprite2D = _bldg_pool[bldg_idx]
	var off: Vector2 = parent_sp.offset
	var arr: Array = _bldg_child_entries[bldg_idx] as Array
	for e_v in arr:
		var ed: Dictionary = e_v as Dictionary
		var child_sp: Sprite2D = ed["sprite"] as Sprite2D
		if child_sp != null and is_instance_valid(child_sp):
			child_sp.position = Vector2(float(ed["px"]) + off.x, float(ed["py"]) + off.y)


func _apply_smoke_profile_to_node(cp: CPUParticles2D, prof_name: String) -> Dictionary:
	var pdef: Dictionary = _smoke_profile_defs.get(prof_name, _smoke_profile_defs.get("__legacy_default__", {})) as Dictionary
	if pdef.is_empty():
		return pdef
	var resolved_name: String = String(pdef.get("name", ""))
	if String(cp.get_meta("smoke_profile", "")) != resolved_name:
		cp.amount = int(pdef.get("amount", 4))
		cp.lifetime = float(pdef.get("lifetime", 2.8))
		cp.direction = pdef.get("dir", Vector2(0.9, -0.4).normalized()) as Vector2
		cp.spread = _smoke_spread_deg
		cp.gravity = pdef.get("gravity", Vector2(10.0, -7.5)) as Vector2
		cp.initial_velocity_min = float(pdef.get("vel_min", 14.0))
		cp.initial_velocity_max = float(pdef.get("vel_max", 24.0))
		cp.scale_amount_min = float(pdef.get("sc_min", 0.7))
		cp.scale_amount_max = float(pdef.get("sc_max", 1.5))
		cp.color_ramp = pdef.get("grad", null) as Gradient
		cp.set_meta("smoke_profile", resolved_name)
	return pdef


func _apply_smoke_budget() -> void:
	_active_smoke_count = 0
	_smoke_hidden_idle_count = 0
	_smoke_total_particles_active = 0
	var active_cands: Array[int] = []
	for idx in range(_smoke_active_slots):
		var ed: Dictionary = _smoke_entries[idx]
		var cp: CPUParticles2D = ed["cp"] as CPUParticles2D
		if cp == null or not is_instance_valid(cp):
			continue
		if not bool(ed["is_operating"]):
			cp.emitting = false
			cp.visible = false
			_smoke_hidden_idle_count += 1
			continue
		if bool(ed["is_culled"]):
			cp.emitting = false
			cp.visible = false
			continue
		active_cands.append(idx)

	# 依煙霧優先序（重窯 5 > 鐵爐 4 > 工坊蒸氣 3 > 酒肆炊煙 2 > 民居淡煙 1）配置硬上限 250 粒子預算
	active_cands.sort_custom(func(a: int, b: int) -> bool:
		var pa: int = int(_smoke_entries[a]["priority"])
		var pb: int = int(_smoke_entries[b]["priority"])
		if pa != pb:
			return pa > pb
		return a < b
	)
	for idx in active_cands:
		var ed2: Dictionary = _smoke_entries[idx]
		var cp2: CPUParticles2D = ed2["cp"] as CPUParticles2D
		var amt: int = maxi(1, int(ed2["amount"]))
		if _smoke_total_particles_active + amt <= _smoke_particle_budget:
			cp2.visible = true
			if not cp2.emitting:
				cp2.emitting = true
			_active_smoke_count += 1
			_smoke_total_particles_active += amt
		else:
			cp2.emitting = false
			cp2.visible = false


func _resolve_worker_anchor_px(v3_entry: Dictionary, w_cfg: Dictionary, facing: String) -> Vector2:
	var fallback_arr: Array = (w_cfg.get("anchor_se", [512, 656]) if facing == "SE" else w_cfg.get("anchor_sw", [512, 656])) as Array
	var fb_pos := Vector2(float(int(fallback_arr[0])), float(int(fallback_arr[1])))
	var mode: String = String(w_cfg.get("anchor_mode", "explicit"))
	var sock_id: String = String(w_cfg.get("anchor_socket", ""))
	if mode == "bbox_bottom_center" and not sock_id.is_empty():
		var socks: Array = v3_entry.get("sockets", []) as Array
		for s_v in socks:
			var sd: Dictionary = s_v as Dictionary
			if String(sd.get("socket_id", "")) == sock_id:
				var bx: float = float(int(sd.get("bbox_x_px", 0)))
				var by: float = float(int(sd.get("bbox_y_px", 0)))
				var bw: float = float(int(sd.get("bbox_w_px", 0)))
				var bh: float = float(int(sd.get("bbox_h_px", 0)))
				if bw > 0.0 and bh > 0.0:
					return Vector2(bx + bw * 0.5, by + bh)
				return Vector2(float(int(sd.get("anchor_x_px", int(fb_pos.x)))), float(int(sd.get("anchor_y_px", int(fb_pos.y)))))
	return fb_pos


func set_workshop_runtime_states(states: Dictionary) -> void:
	## 動態同步工坊開工／停工／缺料／封存狀態：停工工坊隱藏 courtyard 工人精靈並熄滅煙囪粒子。
	_workshop_states = states.duplicate(true)
	var is_instant: bool = UIMotion.is_instant()
	_v3_worker_hidden_idle_count = 0
	for i in range(_v3_worker_active_slots):
		var we: Dictionary = _v3_worker_entries[i]
		var sp: Sprite2D = we["sprite"] as Sprite2D
		var op: bool = _is_item_operating(we["item"] as Dictionary, String(we["bldg_id"]))
		we["is_operating"] = op
		if sp != null and is_instance_valid(sp):
			sp.visible = op
			if op:
				sp.frame = 0 if is_instant else ((int(we["start_frame"]) + int(floorf(_v3_worker_time_accum * _v3_worker_fps))) % _v3_worker_hframes)
		if not op:
			_v3_worker_hidden_idle_count += 1
	for j in range(_smoke_active_slots):
		var se: Dictionary = _smoke_entries[j]
		se["is_operating"] = _is_item_operating(se["item"] as Dictionary, String(se["bldg_id"]))
	_apply_smoke_budget()


func sync_draw_items(draw_items: Array, sprite_scale_permille: int, hovered_bldg_id: String, workshop_states: Dictionary = {}) -> void:
	if _ysort_root == null or _assets == null:
		return
	if not workshop_states.is_empty():
		_workshop_states = workshop_states.duplicate(true)
	var g_scale: float = float(sprite_scale_permille) / 1000.0
	_cur_sprite_scale = g_scale
	_cached_draw_items = draw_items
	var needed: int = draw_items.size()
	var is_instant: bool = UIMotion.is_instant()
	while _bldg_pool.size() < needed:
		var sp := Sprite2D.new()
		sp.name = "YSortItem_%d" % _bldg_pool.size()
		sp.centered = false
		sp.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		_ysort_root.add_child(sp)
		_bldg_pool.append(sp)
		_bldg_item_ids.append("")

	_bldg_start_frames.resize(needed)
	_bldg_anchors.resize(needed)
	_bldg_scales.resize(needed)
	_bldg_ax.resize(needed)
	_bldg_ay.resize(needed)
	_bldg_subs.resize(needed)
	_bldg_sort_y.resize(needed)
	_bldg_ranks.resize(needed)

	_bldg_child_entries.clear()
	_v3_prop_entries.clear()
	_v3_worker_entries.clear()
	_smoke_entries.clear()
	var prop_idx: int = 0
	var worker_idx: int = 0
	var smoke_idx: int = 0
	_v3_worker_hidden_idle_count = 0

	for i in range(needed):
		var item: Dictionary = draw_items[i] as Dictionary
		var key: String = String(item["key"])
		var base_key: String = String(item.get("base_key", ""))
		var lookup_key: String = base_key if not base_key.is_empty() else _strip_anim_suffix(key)
		var t: Texture2D = _assets.get_texture(key)
		var sp: Sprite2D = _bldg_pool[i]
		if t == null:
			sp.visible = false
			sp.hframes = 1
			sp.vframes = 1
			sp.frame = 0
			_bldg_item_ids[i] = ""
			_bldg_start_frames[i] = 0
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
		var hf: int = maxi(1, int(item.get("hframes", 1)))
		var vf: int = maxi(1, int(item.get("vframes", 1)))
		var total_f: int = maxi(1, hf * vf)
		var frame_val: int = clampi(int(item.get("frame", 0)), 0, total_f - 1)
		var tx: int = int(item.get("gx0", item.get("gx", 0)))
		var ty: int = int(item.get("gy0", item.get("gy", 0)))
		var start_f: int = frame_val if item.has("frame") else ((((tx * 73856093) ^ (ty * 19349663)) & 3) % total_f)

		_bldg_start_frames[i] = start_f
		_bldg_anchors[i] = anchor
		_bldg_scales[i] = sc
		_bldg_ax[i] = ax
		_bldg_ay[i] = ay
		_bldg_subs[i] = sub_ord
		_bldg_sort_y[i] = anchor.y + float(sub_ord) * 0.01
		_bldg_ranks[i] = i

		sp.texture = t
		sp.hframes = hf
		sp.vframes = vf
		sp.frame = frame_val
		sp.offset = Vector2(-ax, -ay)
		sp.position = Vector2(anchor.x, anchor.y + float(sub_ord) * 0.01)
		sp.scale = Vector2(-sc if flip_h else sc, sc)
		sp.modulate = Color(1.06, 1.04, 0.96, 1.0) if (not bid.is_empty() and bid == hovered_bldg_id) else Color(1.0, 1.0, 1.0, 1.0)
		sp.material = _breeze_material_for(lookup_key, anchor.x * 0.013 + anchor.y * 0.017)
		sp.visible = true
		_bldg_item_ids[i] = bid

		# G38 W1-B Layer 2: 依 all_52_buildings_v3_sockets.json 掛載子建築動態道具與工坊工人精靈
		var v3_entry: Dictionary = _resolve_v3_facing_entry(item, key, lookup_key)
		var is_operating: bool = _is_item_operating(item, bid)
		if not v3_entry.is_empty():
			var bldg_base: String = String(v3_entry["base"])
			var bldg_facing: String = String(v3_entry["facing"])
			var pending_children: Array[Dictionary] = []

			var raw_socks: Array = v3_entry.get("sockets", []) as Array
			for s_i in range(raw_socks.size()):
				var sd: Dictionary = raw_socks[s_i] as Dictionary
				var p_kind: String = String(sd.get("prop_kind", ""))
				var prop_key: String = _resolve_v3_prop_asset_key(bldg_base, bldg_facing, p_kind)
				if prop_key.is_empty():
					continue
				var ptex: Texture2D = _assets.get_texture(prop_key)
				if ptex == null:
					continue
				pending_children.append({
					"type": "prop",
					"z_hint": int(sd.get("z_order_hint", 10)),
					"orig_idx": s_i,
					"asset_key": prop_key,
					"tex": ptex,
					"prop_kind": p_kind,
					"px": float(int(sd.get("anchor_x_px", 512))),
					"py": float(int(sd.get("anchor_y_px", 512))),
					"bbox_h_px": int(sd.get("bbox_h_px", 64)),
				})

			if _v3_workers_by_base.has(bldg_base):
				var w_cfg: Dictionary = _v3_workers_by_base[bldg_base] as Dictionary
				var w_tmpl: String = String(w_cfg.get("asset_template", ""))
				var w_dir: String = "SE" if bldg_facing == "SE" else "SW"
				var w_key: String = w_tmpl.replace("{DIR}", w_dir)
				var w_tex: Texture2D = _assets.get_texture(w_key) if not w_key.is_empty() else null
				if w_tex != null:
					var w_pos: Vector2 = _resolve_worker_anchor_px(v3_entry, w_cfg, w_dir)
					pending_children.append({
						"type": "worker",
						"z_hint": int(w_cfg.get("z_order_hint", 25)),
						"orig_idx": 9000,
						"asset_key": w_key,
						"tex": w_tex,
						"px": w_pos.x,
						"py": w_pos.y,
					})

			pending_children.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var za: int = int(a["z_hint"])
				var zb: int = int(b["z_hint"])
				if za != zb:
					return za < zb
				return int(a["orig_idx"]) < int(b["orig_idx"])
			)

			var bldg_child_list: Array = []
			for c_i in range(pending_children.size()):
				var cd: Dictionary = pending_children[c_i]
				var st_f: int = ((((tx * 73856093) ^ (ty * 19349663) ^ ((c_i + 1) * 83492791)) & 0x7FFFFFFF) % SHEET_FRAMES_PER_AXIS)
				if String(cd["type"]) == "prop":
					var psp: Sprite2D = _ensure_v3_prop_sprite(prop_idx)
					_attach_pooled_sprite(psp, sp)
					var psc: float = _compute_v3_prop_scale(String(cd["prop_kind"]), int(cd["bbox_h_px"]))
					psp.texture = cd["tex"] as Texture2D
					psp.hframes = _v3_prop_hframes
					psp.vframes = _v3_prop_vframes
					psp.frame = 0 if is_instant else ((st_f + int(floorf(_v3_prop_time_accum * _v3_prop_fps))) % _v3_prop_hframes)
					psp.scale = Vector2(psc, psc)
					psp.position = Vector2(float(cd["px"]) + sp.offset.x, float(cd["py"]) + sp.offset.y)
					psp.set_meta("bldg_id", bid)
					psp.set_meta("asset_key", String(cd["asset_key"]))
					psp.set_meta("prop_kind", String(cd["prop_kind"]))
					psp.visible = true
					sp.move_child(psp, sp.get_child_count() - 1)
					var pe: Dictionary = {
						"sprite": psp,
						"bldg_idx": i,
						"bldg_id": bid,
						"px": float(cd["px"]),
						"py": float(cd["py"]),
						"start_frame": st_f % _v3_prop_hframes,
					}
					_v3_prop_entries.append(pe)
					bldg_child_list.append(pe)
					prop_idx += 1
				else:
					var wsp: Sprite2D = _ensure_v3_worker_sprite(worker_idx)
					_attach_pooled_sprite(wsp, sp)
					var wsc: float = _v3_worker_target_h_px / maxf(1.0, _v3_worker_feet_y_px)
					wsp.texture = cd["tex"] as Texture2D
					wsp.hframes = _v3_worker_hframes
					wsp.vframes = _v3_worker_vframes
					wsp.offset = Vector2(-float(_v3_worker_frame_px) * 0.5, -_v3_worker_feet_y_px)
					wsp.frame = 0 if is_instant else ((st_f + int(floorf(_v3_worker_time_accum * _v3_worker_fps))) % _v3_worker_hframes)
					wsp.scale = Vector2(wsc, wsc)
					wsp.position = Vector2(float(cd["px"]) + sp.offset.x, float(cd["py"]) + sp.offset.y)
					wsp.set_meta("bldg_id", bid)
					wsp.set_meta("asset_key", String(cd["asset_key"]))
					wsp.visible = is_operating
					if not is_operating:
						_v3_worker_hidden_idle_count += 1
					sp.move_child(wsp, sp.get_child_count() - 1)
					var we: Dictionary = {
						"sprite": wsp,
						"bldg_idx": i,
						"bldg_id": bid,
						"item": item,
						"px": float(cd["px"]),
						"py": float(cd["py"]),
						"start_frame": st_f % _v3_worker_hframes,
						"is_operating": is_operating,
					}
					_v3_worker_entries.append(we)
					bldg_child_list.append(we)
					worker_idx += 1
			if not bldg_child_list.is_empty():
				_bldg_child_entries[i] = bldg_child_list

			# G38 W1-B Layer 3: 優先採用 all_52_buildings_v3_sockets.json 之 36 組煙囪掛點與分級海風煙霧
			var v3_smokes: Array = v3_entry.get("smoke_emitters", []) as Array
			for sm_v in v3_smokes:
				var smd: Dictionary = sm_v as Dictionary
				var sx_px: float = float(int(smd.get("x_px", 512)))
				var sy_px: float = float(int(smd.get("y_px", 360)))
				var prof_name: String = String(smd.get("smoke_profile", "residential_hearth_smoke"))
				_ensure_smoke_pool_size(smoke_idx + 1)
				var cp: CPUParticles2D = _smoke_pool[smoke_idx]
				var pdef: Dictionary = _apply_smoke_profile_to_node(cp, prof_name)
				var w_dx: float = (-1.0 if flip_h else 1.0) * (sx_px - ax) * sc
				var w_dy: float = (sy_px - ay) * sc
				var w_pos := Vector2(anchor.x + w_dx, anchor.y + w_dy)
				cp.position = w_pos
				cp.scale = Vector2(g_scale, g_scale)
				cp.set_meta("bldg_id", bid)
				cp.set_meta("smoke_profile_req", prof_name)
				_smoke_entries.append({
					"cp": cp,
					"bldg_id": bid,
					"item": item,
					"profile": prof_name,
					"priority": int(pdef.get("priority", 1)),
					"amount": maxi(1, int(pdef.get("amount", 4))),
					"world_pos": w_pos,
					"is_operating": is_operating,
					"is_culled": false,
				})
				smoke_idx += 1
		else:
			# Fallback：僅當 v3 sockets JSON 完全無此建築時沿用舊掛點
			var offsets: Array = _resolve_smoke_offsets(item, key)
			for off_v in offsets:
				var off_arr: Array = off_v as Array
				var dx_px: float = float(int(off_arr[0]))
				var dy_px: float = float(int(off_arr[1]))
				var world_dx: float = (-dx_px if flip_h else dx_px) * sc
				var world_dy: float = dy_px * sc
				_ensure_smoke_pool_size(smoke_idx + 1)
				var cp_fb: CPUParticles2D = _smoke_pool[smoke_idx]
				var fb_def: Dictionary = _apply_smoke_profile_to_node(cp_fb, "__legacy_default__")
				var fb_pos := Vector2(anchor.x + world_dx, anchor.y + world_dy)
				cp_fb.position = fb_pos
				cp_fb.scale = Vector2(g_scale, g_scale)
				cp_fb.set_meta("bldg_id", bid)
				_smoke_entries.append({
					"cp": cp_fb,
					"bldg_id": bid,
					"item": item,
					"profile": "__legacy_default__",
					"priority": int(fb_def.get("priority", 4)),
					"amount": maxi(1, int(fb_def.get("amount", 6))),
					"world_pos": fb_pos,
					"is_operating": is_operating,
					"is_culled": false,
				})
				smoke_idx += 1

	for j in range(needed, _bldg_pool.size()):
		var sp_off: Sprite2D = _bldg_pool[j]
		sp_off.visible = false
		sp_off.hframes = 1
		sp_off.vframes = 1
		sp_off.frame = 0
		_bldg_item_ids[j] = ""

	_v3_prop_active_slots = prop_idx
	for p_off in range(prop_idx, _v3_prop_pool.size()):
		var psp_off: Sprite2D = _v3_prop_pool[p_off]
		psp_off.visible = false
		psp_off.set_meta("bldg_id", "")
		if _v3_park_root != null:
			_attach_pooled_sprite(psp_off, _v3_park_root)

	_v3_worker_active_slots = worker_idx
	for w_off in range(worker_idx, _v3_worker_pool.size()):
		var wsp_off: Sprite2D = _v3_worker_pool[w_off]
		wsp_off.visible = false
		wsp_off.set_meta("bldg_id", "")
		if _v3_park_root != null:
			_attach_pooled_sprite(wsp_off, _v3_park_root)

	_smoke_active_slots = smoke_idx
	for s_i in range(smoke_idx, _smoke_pool.size()):
		var cp_off: CPUParticles2D = _smoke_pool[s_i]
		cp_off.emitting = false
		cp_off.visible = false
		cp_off.set_meta("bldg_id", "")

	_apply_smoke_budget()


func update_vfx(delta: float, view_world_rect: Rect2 = Rect2()) -> void:
	## 驅動 v3 子建築動態道具、工坊工人長條圖影格，並執行視窗外煙霧剔除與 250 粒子硬上限重分配。
	var is_instant: bool = UIMotion.is_instant()
	if is_instant:
		for p_i in range(_v3_prop_active_slots):
			var pe: Dictionary = _v3_prop_entries[p_i]
			var psp: Sprite2D = pe["sprite"] as Sprite2D
			if psp != null and is_instance_valid(psp):
				psp.frame = 0
		for w_i in range(_v3_worker_active_slots):
			var we: Dictionary = _v3_worker_entries[w_i]
			var wsp: Sprite2D = we["sprite"] as Sprite2D
			if wsp != null and is_instance_valid(wsp):
				wsp.frame = 0
		return

	var dt: float = minf(delta, 0.08)
	_v3_prop_time_accum += dt
	_v3_worker_time_accum += dt

	var p_adv: int = int(floorf(_v3_prop_time_accum * _v3_prop_fps))
	for p_i in range(_v3_prop_active_slots):
		var pe: Dictionary = _v3_prop_entries[p_i]
		var psp: Sprite2D = pe["sprite"] as Sprite2D
		if psp != null and is_instance_valid(psp) and psp.visible:
			psp.frame = (int(pe["start_frame"]) + p_adv) % _v3_prop_hframes

	var w_adv: int = int(floorf(_v3_worker_time_accum * _v3_worker_fps))
	for w_i in range(_v3_worker_active_slots):
		var we: Dictionary = _v3_worker_entries[w_i]
		var wsp: Sprite2D = we["sprite"] as Sprite2D
		if wsp != null and is_instance_valid(wsp) and wsp.visible:
			wsp.frame = (int(we["start_frame"]) + w_adv) % _v3_worker_hframes

	if view_world_rect.size.x > 0.0 and view_world_rect.size.y > 0.0:
		var cull_rect: Rect2 = view_world_rect.grow(_smoke_cull_margin_px)
		var cull_changed: bool = false
		for s_i in range(_smoke_active_slots):
			var se: Dictionary = _smoke_entries[s_i]
			var want_cull: bool = not cull_rect.has_point(se["world_pos"] as Vector2)
			if bool(se["is_culled"]) != want_cull:
				se["is_culled"] = want_cull
				cull_changed = true
		if cull_changed:
			_apply_smoke_budget()


func get_v3_prop_sprites() -> Array:
	var out: Array = []
	for i in range(_v3_prop_active_slots):
		var sp: Sprite2D = _v3_prop_entries[i]["sprite"] as Sprite2D
		if sp != null and is_instance_valid(sp):
			out.append(sp)
	return out


func get_v3_worker_sprites() -> Array:
	var out: Array = []
	for i in range(_v3_worker_active_slots):
		var sp: Sprite2D = _v3_worker_entries[i]["sprite"] as Sprite2D
		if sp != null and is_instance_valid(sp):
			out.append(sp)
	return out


func get_v3_smoke_emitters() -> Array:
	var out: Array = []
	for i in range(_smoke_active_slots):
		var cp: CPUParticles2D = _smoke_entries[i]["cp"] as CPUParticles2D
		if cp != null and is_instance_valid(cp):
			out.append(cp)
	return out


func get_anim_building_sprites() -> Array:
	## 供 S1 BuildingOverlayController 驅動 4×1 原位烘焙建築微動態長條圖影格。
	var out: Array = []
	var cnt: int = mini(_bldg_pool.size(), _cached_draw_items.size())
	for i in range(cnt):
		var sp: Sprite2D = _bldg_pool[i]
		if sp == null or not is_instance_valid(sp):
			continue
		if sp.visible and sp.hframes == SHEET_FRAMES_PER_AXIS:
			var sf: int = _bldg_start_frames[i] if i < _bldg_start_frames.size() else 0
			var bid: String = _bldg_item_ids[i] if i < _bldg_item_ids.size() else ""
			out.append({
				"sprite": sp,
				"start_frame": sf,
				"bldg_id": bid,
			})
	return out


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
	_sync_bldg_children_local_pos(i)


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
	var g_scale: float = float(sprite_scale_permille) / 1000.0
	_last_g_scale = g_scale
	var cc: Dictionary = _cfg.get("citizens", {}) as Dictionary
	var min_act: int = int(cc.get("min_active", 25))
	var max_act: int = int(cc.get("max_active", 60))
	var pop_per: int = maxi(1, int(cc.get("pop_per_citizen", 65)))
	var desired: int = clampi(int(population / pop_per), min_act, mini(max_act, _citizen_pool.size()))
	_cit_active = desired
	_assign_citizen_roles_for_tier(_cit_active)
	_last_origin_y = float(tpl.get("origin_y", -488))

	# 建置可步行路網圖（道路＋廣場＋駁岸；排除古井／松柳等 1×1 實體景觀格）
	var walkable: Dictionary = {}
	var plaza_map: Dictionary = tpl.get("plaza_reserved", {}) as Dictionary
	var quay_map: Dictionary = tpl.get("quay_cells", {}) as Dictionary
	for rk_v in road_map.keys():
		walkable[int(rk_v)] = true
	for pk_v in plaza_map.keys():
		walkable[int(pk_v)] = true
	for qk_v in quay_map.keys():
		walkable[int(qk_v)] = true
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
		var gx0_p: int = int(it.get("gx0", int(it.get("gx", 1)) - 1))
		var gy0_p: int = int(it.get("gy0", int(it.get("gy", 1)) - 1))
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

	# 靜態建築/城牆/景觀與所有步行格一次性 Kahn DAG 拓撲排序＋零像素位移補償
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
	var connected_list := PackedInt32Array()
	for i in range(cell_cnt):
		var k2: int = int(keys[i])
		var gx2: int = k2 & 0xFFFF
		var gy2: int = k2 >> 16
		var is_road_cell: bool = road_map.has(k2)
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
		if not nbrs.is_empty():
			connected_list.append(i)
			if is_road_cell and not rnbrs.is_empty():
				road_only_list.append(i)
	_connected_cell_indices = connected_list
	_road_cell_indices = road_only_list

	var conn_cnt: int = _connected_cell_indices.size()
	if cell_cnt == 0 or conn_cnt == 0:
		for ci in range(_citizen_pool.size()):
			_citizen_pool[ci].visible = false
		_sync_vehicles(population, g_scale, false)
		_sync_sampans(tpl, _last_ship_centers, population)
		_sync_birds(population)
		return

	var is_instant: bool = UIMotion.is_instant()
	# 確定性散佈初始化（物件池原地復用；僅自至少有一相鄰格之連通可走格取起點）
	for ci in range(_citizen_pool.size()):
		var sp: Sprite2D = _citizen_pool[ci]
		if ci >= _cit_active:
			sp.visible = false
			continue
		var start_idx: int = _connected_cell_indices[(ci * 17 + 5) % conn_cnt]
		var cur_i: int = _cit_cur_cell[ci]
		var cur_isolated: bool = (cur_i < 0 or cur_i >= cell_cnt or (_cell_neighbors[cur_i] as PackedInt32Array).is_empty())
		if is_instant or cur_isolated:
			cur_i = start_idx
			_cit_cur_cell[ci] = cur_i
			_cit_prev_cell[ci] = -1
			_cit_pos[ci] = _cell_world_pos[cur_i]
			var next_i: int = _pick_next_cell(cur_i, -1)
			_cit_target_cell[ci] = next_i
			_cit_target[ci] = _cell_world_pos[next_i]
		_cit_dir_row[ci] = _direction_row_for_vec(_cit_target[ci] - _cit_pos[ci])
		_apply_citizen_sprite_frame(ci, is_instant)
		sp.visible = true

	_sync_vehicles(population, g_scale, true)
	_sync_sampans(tpl, _last_ship_centers, population)
	_sync_birds(population)
	if _cloud_shadow_sprite != null and is_instant:
		_cloud_pos = CLOUD_INSTANT_POS
		_cloud_shadow_sprite.position = _cloud_pos
	set_month(_current_month)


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


func _apply_vehicle_sprite_frame(vi: int, is_instant: bool) -> void:
	var sp: Sprite2D = _veh_pool[vi]
	var kind: String = _veh_kind[vi]
	var def: Dictionary = _veh_defs.get(kind, _veh_defs.get("handcart", {})) as Dictionary
	if def.is_empty():
		sp.visible = false
		return
	var tex: Texture2D = def["tex"] as Texture2D
	if tex == null:
		sp.visible = false
		return
	var hf: int = int(def["hframes"])
	var vf: int = int(def["vframes"])
	var sc: float = maxf(0.001, float(def["scale_base"]) * _last_g_scale)
	var dir_row: int = clampi(_veh_dir_row[vi], 0, vf - 1)
	var row_feet: PackedInt32Array = def["row_feet_y"] as PackedInt32Array
	var feet_y: float = float(row_feet[dir_row]) if dir_row < row_feet.size() else float(def["feet_y"])
	var pos_v: Vector2 = _veh_pos[vi]
	var cell_cnt: int = _cell_sort_y.size()
	var sort_y: float = pos_v.y
	var cur_i: int = _veh_cur_cell[vi]
	var tgt_i: int = _veh_target_cell[vi]
	if cur_i >= 0 and cur_i < cell_cnt:
		sort_y = _cell_sort_y[cur_i]
		if tgt_i >= 0 and tgt_i < cell_cnt:
			sort_y = maxf(sort_y, _cell_sort_y[tgt_i])
	var anim_col: int = 0 if is_instant else (int(floorf(_veh_phase[vi])) % hf)
	sp.texture = tex
	sp.hframes = hf
	sp.vframes = vf
	sp.flip_h = false
	sp.frame_coords = Vector2i(anim_col, dir_row)
	sp.scale = Vector2(sc, sc)
	sp.position = Vector2(pos_v.x, sort_y)
	sp.offset = Vector2(float(def["half_w"]), -feet_y - (sort_y - pos_v.y) / sc)


func _sync_vehicles(population: int, _g_scale: float, has_cells: bool) -> void:
	var cell_cnt: int = _cell_world_pos.size()
	if not has_cells or cell_cnt == 0 or _veh_defs.is_empty():
		_veh_active = 0
		_handcart_active = 0
		_sedan_active = 0
		for sp in _veh_pool:
			sp.visible = false
		return

	var vc: Dictionary = _cfg.get("vehicles", {}) as Dictionary
	var tier_map: Dictionary = vc.get("tier_config", {}) as Dictionary
	var t_cfg: Dictionary = tier_map.get(str(_port_tier), {}) as Dictionary
	var min_v: int = int(t_cfg.get("min_active", vc.get("min_active", 3)))
	var max_v: int = int(t_cfg.get("max_active", vc.get("max_active", 8)))
	var pop_per_v: int = maxi(1, int(vc.get("pop_per_vehicle", 180)))
	if max_v <= 0 or _port_tier < 2:
		_veh_active = 0
		_handcart_active = 0
		_sedan_active = 0
		for sp in _veh_pool:
			sp.visible = false
		return

	_veh_active = clampi(int(population / pop_per_v), min_v, mini(max_v, _veh_pool.size()))
	var has_sedan: bool = _veh_defs.has("sedan_chair") and _port_tier >= 4
	var desired_sedan: int = mini(int(t_cfg.get("sedan_count", 0)), _veh_active) if has_sedan else 0
	var sedan_span: float = maxf(1.0, _sedan_spd_max - _sedan_spd_min)
	var cart_span: float = maxf(1.0, _veh_spd_max - _veh_spd_min)

	var use_roads: bool = not _road_cell_indices.is_empty()
	var pool_cnt: int = _road_cell_indices.size() if use_roads else _connected_cell_indices.size()
	if pool_cnt == 0:
		_veh_active = 0
		_handcart_active = 0
		_sedan_active = 0
		for sp_h in _veh_pool:
			sp_h.visible = false
		return
	var is_instant: bool = UIMotion.is_instant()

	_handcart_active = 0
	_sedan_active = 0
	for i in range(_veh_pool.size()):
		var sp: Sprite2D = _veh_pool[i]
		if i >= _veh_active:
			sp.visible = false
			continue
		var want_sedan: bool = has_sedan and (i < desired_sedan)
		_veh_kind[i] = "sedan_chair" if want_sedan else "handcart"
		if want_sedan:
			_sedan_active += 1
			if _veh_speed_is_sedan[i] == 0:
				_veh_speed[i] = _sedan_spd_min + float((i * 29 + 11) % 100) / 100.0 * sedan_span
				_veh_speed_is_sedan[i] = 1
		else:
			_handcart_active += 1
			if _veh_speed_is_sedan[i] == 1:
				_veh_speed[i] = _veh_spd_min + float((i * 43 + 7) % 100) / 100.0 * cart_span
				_veh_speed_is_sedan[i] = 0

		var cur_i: int = _veh_cur_cell[i]
		var cur_isolated_v: bool = (cur_i < 0 or cur_i >= cell_cnt or (_cell_neighbors[cur_i] as PackedInt32Array).is_empty())
		if is_instant or cur_isolated_v:
			var pick_slot: int = (i * 19 + 3) % pool_cnt
			cur_i = _road_cell_indices[pick_slot] if use_roads else _connected_cell_indices[pick_slot]
			_veh_cur_cell[i] = cur_i
			_veh_prev_cell[i] = -1
			_veh_pos[i] = _cell_world_pos[cur_i]
			var nxt_i: int = _pick_next_road_cell(cur_i, -1) if use_roads else _pick_next_cell(cur_i, -1)
			_veh_target_cell[i] = nxt_i
			_veh_target[i] = _cell_world_pos[nxt_i]
		_veh_dir_row[i] = _direction_row_for_vec(_veh_target[i] - _veh_pos[i])
		_apply_vehicle_sprite_frame(i, is_instant)
		sp.visible = true


func _sync_sampans(tpl: Dictionary, ship_centers: Array, population: int) -> void:
	if _sampan_root == null or tpl.is_empty() or _sampan_tex == null:
		_sampan_active = 0
		for sp in _sampan_pool:
			sp.visible = false
		return
	var sc: Dictionary = _cfg.get("sampans", {}) as Dictionary
	var tier_mins: Dictionary = sc.get("tier_min_active", {}) as Dictionary
	var tier_maxs: Dictionary = sc.get("tier_max_active", {}) as Dictionary
	var min_s: int = int(tier_mins.get(str(_port_tier), sc.get("min_active", 2)))
	var max_s: int = int(tier_maxs.get(str(_port_tier), sc.get("max_active", 5)))
	_sampan_active = clampi(min_s + int(population / 1800), min_s, mini(max_s, _sampan_pool.size()))

	var cols: int = int(tpl.get("cols", 74))
	var rows: int = int(tpl.get("rows", 74))
	var w_axis: String = String(tpl.get("water_axis", "gy"))
	var w_min: float = float(tpl.get("water_min_index", 62))
	var is_instant: bool = UIMotion.is_instant()
	# 校準舢舨比例乘上城圖 g_scale（避免小舢舨與遠洋大船幾乎一樣大）
	var sampan_g_scale: float = clampf(float(tpl.get("sprite_scale_permille", 625)) / 1000.0, 0.45, 1.25)
	var sampan_cell_w: float = maxf(1.0, float(_sampan_tex.get_width()) / float(_sampan_hf))
	var sampan_scaled: float = (_sampan_draw_px * sampan_g_scale) / sampan_cell_w

	for i in range(_sampan_pool.size()):
		var sp: Sprite2D = _sampan_pool[i]
		if i >= _sampan_active:
			sp.visible = false
			continue
		sp.scale = Vector2(sampan_scaled, sampan_scaled)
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
		sp.flip_h = false
		var heading: Vector2 = seg_dir * _sampan_dir_sign[i]
		var dir_row: int = _direction_row_for_vec(heading)
		var anim_col: int = 0 if is_instant else (int(floorf(_sampan_phase[i])) % _sampan_hf)
		sp.texture = _sampan_tex
		sp.hframes = _sampan_hf
		sp.vframes = _sampan_vf
		sp.frame_coords = Vector2i(anim_col, dir_row)
		sp.visible = true


func _sync_birds(population: int) -> void:
	if _atmosphere_root == null or _bird_tex == null:
		_bird_active = 0
		for sp in _bird_pool:
			sp.visible = false
		return
	var bc: Dictionary = _cfg.get("birds", {}) as Dictionary
	var tier_flocks: Dictionary = bc.get("tier_flocks", {}) as Dictionary
	var min_f: int = int(bc.get("min_flocks", 2))
	var max_f: int = int(bc.get("max_flocks", 3))
	var base_f: int = int(tier_flocks.get(str(_port_tier), min_f))
	if _port_tier >= 3 and population >= 1800:
		base_f = maxi(base_f, max_f)
	_bird_active = clampi(base_f, min_f, mini(max_f, _bird_pool.size()))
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
		sp.flip_h = false
		var dir_row: int = _direction_row_for_vec(_bird_vel[i])
		var anim_col: int = 0 if is_instant else (int(floorf(_bird_phase[i])) % _bird_hf)
		sp.texture = _bird_tex
		sp.hframes = _bird_hf
		sp.vframes = _bird_vf
		sp.frame_coords = Vector2i(anim_col, dir_row)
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
		# 確定性定格：所有精靈圖鎖定於初始幀，雲影與季節粒子停在靜止態
		if _petal_particles != null:
			_petal_particles.speed_scale = 0.0
			_petal_particles.emitting = false
		return
	var dt: float = minf(delta, 0.08)
	_cit_time_accum += dt

	# 1. 四向行走市民（8 種角色貼圖，全程 flip_h = false）
	if _cit_active > 0 and not _cell_world_pos.is_empty() and not _citizen_role_defs.is_empty():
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
				_cit_dir_row[i] = _direction_row_for_vec(tgt - pos)
			else:
				var inv_d: float = 1.0 / sqrt(dist_sq)
				pos.x += dx * inv_d * step_dist
				pos.y += dy * inv_d * step_dist
				_cit_dir_row[i] = _direction_row_for_vec(Vector2(dx, dy))
			_cit_pos[i] = pos
			_cit_phase[i] = _cit_phase[i] + frame_step
			_apply_citizen_sprite_frame(i, false)

	# 2. 道路手推貨車／四人抬轎（港階 >= 2／>= 4，全程 flip_h = false）
	if _veh_active > 0 and not _cell_world_pos.is_empty() and not _veh_defs.is_empty():
		var v_step: float = _veh_anim_fps * dt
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
				_veh_dir_row[vi] = _direction_row_for_vec(vt - vp)
			else:
				var inv_vd: float = 1.0 / sqrt(vd2)
				vp.x += vdx * inv_vd * v_sd
				vp.y += vdy * inv_vd * v_sd
				_veh_dir_row[vi] = _direction_row_for_vec(Vector2(vdx, vdy))
			_veh_pos[vi] = vp
			_veh_phase[vi] = _veh_phase[vi] + v_step
			_apply_vehicle_sprite_frame(vi, false)

	# 3. 港灣搖櫓舢舨（四向切換，全程 flip_h = false）
	if _sampan_active > 0 and _sampan_tex != null:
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
			ssp.flip_h = false
			var heading: Vector2 = _sampan_dir[si] * _sampan_dir_sign[si]
			var s_row: int = _direction_row_for_vec(heading)
			var sph: float = _sampan_phase[si] + s_step
			_sampan_phase[si] = sph
			ssp.frame_coords = Vector2i(int(floorf(sph)) % _sampan_hf, s_row)

	# 4. 高空海鳥群（四向切換，全程 flip_h = false）
	if _bird_active > 0 and _bird_tex != null:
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
			bsp.flip_h = false
			var b_row: int = _direction_row_for_vec(_bird_vel[bi])
			var bph: float = _bird_phase[bi] + b_step
			_bird_phase[bi] = bph
			bsp.frame_coords = Vector2i(int(floorf(bph)) % _bird_hf, b_row)

	# 5. 雲影與四季粒子
	if _cloud_shadow_sprite != null:
		_cloud_pos += _cloud_speed * dt
		if _cloud_pos.x > WORLD_W + 640.0:
			_cloud_pos.x = -640.0
		if _cloud_pos.y > WORLD_H + 480.0:
			_cloud_pos.y = -480.0
		_cloud_shadow_sprite.position = _cloud_pos
	if _petals_enabled and _petal_particles != null and not _petal_frames.is_empty():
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
	var role_counts: Dictionary = {}
	var rich_cnt: int = 0
	for i in range(_cit_active):
		if i >= _citizen_pool.size() or not _citizen_pool[i].visible:
			continue
		var r_idx: int = clampi(_cit_role[i], 0, maxi(0, _citizen_role_defs.size() - 1))
		if r_idx < _citizen_role_defs.size():
			var rid: String = String(_citizen_role_defs[r_idx]["role"])
			role_counts[rid] = int(role_counts.get(rid, 0)) + 1
			if rid == "lady" or rid == "tycoon":
				rich_cnt += 1
	var prop_vis_cnt: int = 0
	for p_i in range(_v3_prop_active_slots):
		var psp_s: Sprite2D = _v3_prop_entries[p_i]["sprite"] as Sprite2D
		if psp_s != null and is_instance_valid(psp_s) and psp_s.visible:
			prop_vis_cnt += 1
	var worker_vis_cnt: int = 0
	for w_i in range(_v3_worker_active_slots):
		var wsp_s: Sprite2D = _v3_worker_entries[w_i]["sprite"] as Sprite2D
		if wsp_s != null and is_instance_valid(wsp_s) and wsp_s.visible:
			worker_vis_cnt += 1
	var anim_bldg_cnt: int = get_anim_building_sprites().size()
	return {
		"port_tier": _port_tier,
		"life_sprite_sheet_count": _life_sheets_loaded_count,
		"citizen_pool_size": _citizen_pool.size(),
		"citizen_active_count": _cit_active,
		"citizen_frame_rows": _citizen_role_defs.size(),
		"citizen_role_counts": role_counts,
		"rich_walker_active_count": rich_cnt,
		"chat_pair_active_count": 0,
		"peddler_active_count": 0,
		"vehicle_pool_size": _veh_pool.size(),
		"vehicle_active_count": _veh_active,
		"handcart_active_count": _handcart_active,
		"sedan_chair_active_count": _sedan_active,
		"sampan_pool_size": _sampan_pool.size(),
		"sampan_active_count": _sampan_active,
		"bird_flock_pool_size": _bird_pool.size(),
		"bird_flock_active_count": _bird_active,
		"cloud_shadow_ready": _cloud_shadow_sprite != null,
		"petals_enabled": _petals_enabled,
		"petals_ready": _petal_particles != null and not _petal_frames.is_empty(),
		"petals_month": _current_month,
		"petals_season_frame": _current_season_frame,
		"v3_sockets_loaded": _v3_sockets_loaded,
		"socket_def_total": _v3_socket_def_total,
		"smoke_def_total": _v3_smoke_def_total,
		"socket_prop_pool_size": _v3_prop_pool.size(),
		"socket_prop_active_count": prop_vis_cnt,
		"socket_worker_pool_size": _v3_worker_pool.size(),
		"socket_worker_active_count": worker_vis_cnt,
		"socket_worker_hidden_idle_count": _v3_worker_hidden_idle_count,
		"smoke_pool_size": _smoke_pool.size(),
		"smoke_active_count": _active_smoke_count,
		"smoke_hidden_idle_count": _smoke_hidden_idle_count,
		"smoke_total_particles_active": _smoke_total_particles_active,
		"smoke_particle_budget": _smoke_particle_budget,
		"bldg_pool_size": _bldg_pool.size(),
		"anim_building_count": anim_bldg_cnt,
		"walkable_cell_count": _cell_world_pos.size(),
		"water_shader_ready": _water_shader != null and _water_mat != null,
		"breeze_shader_ready": _breeze_shader != null,
	}
