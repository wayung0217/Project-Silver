extends RefCounted
## M6 遊戲會話核心橋接器：
## 1. 透過 WorldBuilder.load_and_build_world 搭配 player_start（香港、50,000 兩、1 艘福船）開局；
## 2. 所有金錢、貨量、大明嘉靖曆法、節點距離與港口 Lv1–Lv5 棘輪計算一律採純整數／IntFrac，零 float 商業運算；
## 3. 提供不卡幀速度排程器（每幀最多 1 tick）與每日帳本滾動封存。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const AIAuditLogger = preload("res://ui/services/ai_audit_logger.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Construction = preload("res://core/economy/construction.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")
const BrokerMacroStats = preload("res://core/shipping/broker_macro_stats.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const CityGrid = preload("res://core/world/city_grid.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const NavalCombatMod = preload("res://core/world/naval_combat.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const MarketShare = preload("res://core/economy/market_share.gd")
const NpcNamePool = preload("res://core/world/npc_name_pool.gd")
const NavalTacticalReadout = preload("res://ui/world_map/naval_tactical_readout.gd")
const LivelihoodUIHelper = preload("res://ui/services/livelihood_ui_helper.gd")

const DEFAULTS_PATH: String = "res://ui/config/new_game_defaults.json"
const PORT_TIERS_PATH: String = "res://ui/config/port_tier_rules.json"
const MAP_LAYOUT_PATH: String = "res://ui/config/sea_map_layout.json"
const NPC_MERCHANT_NAME_POOL_PATH: String = "res://ui/config/npc_merchant_name_pool.json"

const NPC_NAME_LCG_MUL: int = 1103515245
const NPC_NAME_LCG_INC: int = 12345
const NPC_NAME_LCG_MASK: int = 2147483647
const NPC_NAME_LCG_WARMUP: int = 3
const NPC_NAME_SEED_XOR: int = 73856093

const DEFAULT_NPC_MERCHANT_NAMES: PackedStringArray = [
	"汪氏義和號", "林記通洋行", "范氏順風號", "陳記福海行", "何氏萬順號",
	"程記寶源號", "許氏廣利行", "沈記協和號", "吳氏永泰號", "鄭記靖海行",
	"黃氏德順號", "蔡記振遠行", "葉氏裕豐號", "周記海安行", "謝氏隆興號",
	"蘇記瑞祥號", "羅氏恆昌行", "徐記大通號", "郭氏信義行", "張記泰來號",
	"施氏興隆行", "潘記同德號",
]

const DEFAULT_DEFAULTS: Dictionary = {
	"player_id": "player_1",
	"player_display_name": "大明海商",
	"home_port_id": "hongkong",
	"starting_silver": "50000",
	"initial_fleet_id": "player_fleet_1",
	"initial_ship_id": "player_ship_1",
	"initial_ship_type_id": "fuchuan",
	"default_seed": 42,
	"start_era_name": "嘉靖",
	"start_era_year": 1,
	"ticks_per_day": 24,
	"days_per_year": 360,
	"days_per_month": 30,
	"months_per_year": 12,
	"solar_terms_per_year": 24,
	"days_per_solar_term": 15,
	"ledger_retain_days": 30,
	"city_expansion_max_events": 500,
	"allowed_starting_ship_roles": ["trade"],
	"starting_silver_min": "10000",
	"starting_silver_max": "200000",
	"starting_silver_step": "5000",
	"firm_name_max_chars": 16,
	"seed_min": 1,
	"seed_max": 2147483647,
	"save_dir_default": "user://saves",
	"autosave_slot_count": 3,
	"manual_slot_count": 10,
	"autosave_interval_days": 30,
	"autosave_slot_prefix": "auto_",
	"manual_slot_prefix": "slot_",
	"autosave_index_filename": "autosave_index.json",
	"save_file_suffix": ".sav.json",
	"meta_file_suffix": ".meta.json",
	"temp_file_suffix": ".tmp",
	"save_label_max_chars": 28,
	"speed_step_intervals_ms": {"0": 0, "1": 600, "2": 250, "3": 90},
	"naval_combat_speed_intervals_ms": {"0": 0, "1": 1200, "2": 600, "3": 250},
	"dev_tools": {
		"enabled_outside_release": true,
		"default_silver_grant_taels": 1000000,
		"quick_step_days_short": 1,
		"quick_step_days_long": 10,
	},
}

const MONTH_NAMES: PackedStringArray = [
	"正月", "二月", "三月", "四月", "五月", "六月",
	"七月", "八月", "九月", "十月", "冬月", "臘月",
]

const DAY_NAMES: PackedStringArray = [
	"初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
	"十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
	"廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十",
]

const SOLAR_TERMS: PackedStringArray = [
	"立春", "雨水", "驚蟄", "春分", "清明", "穀雨",
	"立夏", "小滿", "芒種", "夏至", "小暑", "大暑",
	"立秋", "處暑", "白露", "秋分", "寒露", "霜降",
	"立冬", "小雪", "大雪", "冬至", "小寒", "大寒",
]

const SHICHEN_NAMES: PackedStringArray = [
	"子時", "丑時", "寅時", "卯時", "辰時", "巳時",
	"午時", "未時", "申時", "酉時", "戌時", "亥時",
]

const TICKS_PER_SHICHEN: int = 2
const MONEY_COMMA_GROUP: int = 3
const DISPLAY_DECIMALS: int = 1
const MIDPOINT_FACTOR: int = 2
const MAX_SIM_SPEED: int = 3
const MIN_PORT_TIER: int = 1
const MAX_PORT_TIER: int = 5
const WORKSHOP_T2_MIN: int = 2
const CHANNEL_MARKET_SHIP: String = "market_ship"
const CHANNEL_MARKET_WH: String = "market_wh"
const CHANNEL_WH_SHIP: String = "wh_ship"
const PRICE_HISTORY_MAX_DAYS: int = 30
const VISIBILITY_TIER_LIVE: int = 1
const VISIBILITY_TIER_KNOWN: int = 2
const VISIBILITY_TIER_UNKNOWN: int = 3

const TRADE_CIRCLE_NAMES_ZH: Dictionary = {
	"circle_ming": "大明市舶圈",
	"circle_japan": "日本朱印圈",
	"circle_east_sea": "東海諸邦圈",
	"circle_nanyang": "南洋諸邦圈",
	"circle_western": "泰西商館圈",
}
const STANDING_TIER_NAMES_ZH: PackedStringArray = [
	"無階", "商引一階", "商引二階", "商引三階",
]

var _defaults: Dictionary = {}
var _tier_rules: Dictionary = {}
var _layout: Dictionary = {}
var _default_layout_nodes: Dictionary = {}
var _npc_name_pool_entries: Array = []
var _npc_name_pool_dict: Dictionary = {}

var _built: Dictionary = {}
var _world: World = null
var _ledger: Ledger = null
var _bundle: Dictionary = {}
var _zone_scores: Dictionary = {}
var _node_meta_by_id: Dictionary = {}
var _gov_name_by_id: Dictionary = {}
var _city_gov_id: Dictionary = {}
var _city_polity_label: Dictionary = {}
var _city_trade_circle_id: Dictionary = {}
var _city_governor_title: Dictionary = {}
var _city_specialty_ids: Dictionary = {}
var _lane_meta_by_pair: Dictionary = {}
var _goods_meta_by_id: Dictionary = {}
var _ships_meta_by_id: Dictionary = {}
var _active_goods_list: Array = []
var _trader_archetypes_by_id: Dictionary = {}
var _npc_trader_name_seed: int = 0
var _npc_trader_name_map: Dictionary = {}
const FLEET_CUSTOM_NAME_MAX_CHARS: int = 10
var _fleet_custom_names: Dictionary = {}

var _player_id: String = "player_1"
var _player_display_name: String = "大明海商"
var _player_account_idx: int = -1
var _player_account_ref: Array = []
var _player_home_port_id: String = "hongkong"
var _player_initial_fleet_id: String = "player_fleet_1"
var _next_player_fleet_seq: int = 2
var _initial_ship_type_id: String = "fuchuan"
var _rival_count: int = 8
var _rival_starting_preset_id: String = "humble"
var _rival_aggression: String = "standard"
var _mirror_player_start: bool = true
var _rival_difficulty_preset: String = "standard"
var _rival_trade_fleet_profile: String = "standard"
var _rival_industry_profile: String = "steady"
var _rival_politics_profile: String = "pragmatic"
var _effective_seed: int = 42
var _starting_silver_str: String = "50000"
var _city_expansion_max_events: int = 500
var _port_tier_ratchet: Dictionary = {}
var _price_history_by_city: Dictionary = {}
var _price_history_copied_by_city: Dictionary = {}
var _last_price_history_day: int = -1
var _visited_port_ids: Dictionary = {}

var _sim_speed: int = 1
var _accum_ms: int = 0
const FIVE_YEAR_REVIEW_DAY: int = 1800  # 五年商戰結算回顧彈窗觸發日（單位：日；來源：G43-P4 規格已定）
var _founding_booklet_state: Dictionary = {}
var _milestone_review_flags: Dictionary = {"day_1800_shown": false}
var _booklet_first_foreign_profit_flag: bool = false
var _booklet_last_new_achieved_ids: Array[String] = []
var _ai_audit_logger: AIAuditLogger = AIAuditLogger.new()
var _ai_audit_enabled_override: int = -1 # -1: 依 user://settings.json，0: 強制關，1: 強制開
var _last_error: String = ""
var _selected_fleet_id_hint: String = ""
var _focused_port_id_hint: String = ""
var _camera_save_state: Dictionary = {}


func _init() -> void:
	_load_configs()


func _parse_json_file(path: String) -> Dictionary:
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "無法開啟 %s" % path}
	var txt: String = f.get_as_text()
	f.close()
	return StrictJson.parse(txt, false)


func _load_configs() -> void:
	var def_res: Dictionary = _parse_json_file(DEFAULTS_PATH)
	_defaults = (def_res["value"] as Dictionary) if bool(def_res.get("ok", false)) else DEFAULT_DEFAULTS.duplicate(true)

	var tier_res: Dictionary = _parse_json_file(PORT_TIERS_PATH)
	_tier_rules = (tier_res["value"] as Dictionary) if bool(tier_res.get("ok", false)) else {}

	var lay_res: Dictionary = _parse_json_file(MAP_LAYOUT_PATH)
	_layout = (lay_res["value"] as Dictionary) if bool(lay_res.get("ok", false)) else {"map_width": 3200, "map_height": 2400, "nodes": {}}
	_default_layout_nodes = (_layout.get("nodes", {}) as Dictionary).duplicate(true)

	var pool_res: Dictionary = _parse_json_file(NPC_MERCHANT_NAME_POOL_PATH)
	_npc_name_pool_entries.clear()
	_npc_name_pool_dict = {}
	if bool(pool_res.get("ok", false)) and (pool_res.get("value", null) is Dictionary):
		var p_dict: Dictionary = pool_res["value"] as Dictionary
		_npc_name_pool_dict = p_dict.duplicate(true)
		var entries_v: Variant = p_dict.get("entries", [])
		if entries_v is Array:
			_npc_name_pool_entries = (entries_v as Array).duplicate(true)


func is_ready() -> bool:
	return _world != null


func last_error() -> String:
	return _last_error


func defaults() -> Dictionary:
	return _defaults


func tier_rules() -> Dictionary:
	return _tier_rules


func layout() -> Dictionary:
	return _layout


func world() -> World:
	return _world


func ledger() -> Ledger:
	return _ledger


func bundle() -> Dictionary:
	return _bundle


func built_payload() -> Dictionary:
	return _built


func player_id() -> String:
	return _player_id


func player_home_port_id() -> String:
	return _player_home_port_id


func player_initial_fleet_id() -> String:
	return _player_initial_fleet_id


func sim_speed() -> int:
	return _sim_speed


func set_sim_speed(speed_level: int) -> void:
	_sim_speed = clampi(speed_level, 0, MAX_SIM_SPEED)
	_accum_ms = 0


func toggle_pause() -> int:
	if _sim_speed > 0:
		_sim_speed = 0
	else:
		_sim_speed = 1
	_accum_ms = 0
	return _sim_speed


func player_display_name() -> String:
	return _player_display_name


func starting_silver_str() -> String:
	return _starting_silver_str


func effective_seed() -> int:
	return _effective_seed


func initial_ship_type_id() -> String:
	return _initial_ship_type_id


func rival_count() -> int:
	return _rival_count


func rival_starting_preset_id() -> String:
	return _rival_starting_preset_id


func rival_aggression() -> String:
	return _rival_aggression


func mirror_player_start() -> bool:
	return _mirror_player_start


func rival_difficulty_preset() -> String:
	return _rival_difficulty_preset


func rival_trade_fleet_profile() -> String:
	return _rival_trade_fleet_profile


func rival_industry_profile() -> String:
	return _rival_industry_profile


func rival_politics_profile() -> String:
	return _rival_politics_profile


func get_rival_setup_summary() -> String:
	var labels: Dictionary = _defaults.get("rival_difficulty_labels", {}) as Dictionary
	var d_zh: String = String(labels.get(_rival_difficulty_preset, ""))
	if d_zh.is_empty():
		match _rival_difficulty_preset:
			"relaxed": d_zh = "寬裕試航"
			"cutthroat": d_zh = "群雄逐鹿"
			"custom": d_zh = "自訂格局"
			_: d_zh = "標準商戰"
	var cnt_zh: String = ""
	match _rival_count:
		4: cnt_zh = "四家"
		6: cnt_zh = "六家"
		8: cnt_zh = "八家"
		12: cnt_zh = "十二家"
		_: cnt_zh = "%d家" % _rival_count
	return "宿敵：%s（%s）" % [d_zh, cnt_zh]


func get_allowed_starting_ship_types(ship_types_source: Variant = null) -> Array:
	var raw_list: Variant = ship_types_source
	if raw_list == null:
		if _bundle.has("ship_types"):
			raw_list = _bundle["ship_types"]
		else:
			var load_res: Dictionary = WorldDataLoader.load_world_data("")
			if not bool(load_res.get("ok", false)):
				return []
			raw_list = (load_res["bundle"] as Dictionary).get("ship_types", [])
	var allowed_roles: Array = _defaults.get("allowed_starting_ship_roles", ["trade"])
	var out: Array = []
	for st_v in (raw_list as Array):
		var st: Dictionary = st_v
		if bool(st.get("buildable", false)) and allowed_roles.has(String(st.get("ship_role", ""))):
			out.append(st)
	return out


func _format_trimmed_big_frac(bf: Array, max_decimals: int = 2) -> String:
	var txt: String = Accounting.PureFormat.format_big_frac_decimal(bf, max_decimals)
	if txt.contains("."):
		while txt.ends_with("0"):
			txt = txt.left(txt.length() - 1)
		if txt.ends_with("."):
			txt = txt.left(txt.length() - 1)
	return txt


func get_setup_catalog() -> Dictionary:
	var cat_bundle: Dictionary = _bundle
	if cat_bundle.is_empty() or not cat_bundle.has("world_map") or not cat_bundle.has("rules"):
		var load_res: Dictionary = WorldDataLoader.load_world_data("")
		if not bool(load_res.get("ok", false)):
			return {"ok": false, "error": String(load_res.get("error", "載入開局資料失敗"))}
		cat_bundle = load_res["bundle"] as Dictionary

	var wm: Dictionary = cat_bundle["world_map"] as Dictionary
	var rules: Dictionary = cat_bundle["rules"] as Dictionary
	var gov_names: Dictionary = {}
	for gv in (wm.get("governments", []) as Array):
		var g: Dictionary = gv
		gov_names[String(g["gov_id"])] = String(g["name_zh_tw"])

	var all_goods_by_id: Dictionary = {}
	var active_goods_by_id: Dictionary = {}
	for g_v in (cat_bundle.get("goods", []) as Array):
		var gd: Dictionary = g_v
		var gid: String = String(gd["good_id"])
		all_goods_by_id[gid] = gd
		if bool(gd.get("active_in_simulation", false)):
			active_goods_by_id[gid] = gd

	var recipe_output_tier: Dictionary = {}
	for r_v in (cat_bundle.get("recipes", []) as Array):
		var rec: Dictionary = r_v
		var ogid: String = String(rec["output_good_id"])
		var g_tier: int = int((all_goods_by_id.get(ogid, {}) as Dictionary).get("tier", 1))
		recipe_output_tier[String(rec["recipe_id"])] = g_tier

	var ce_rules: Dictionary = rules.get("city_expansion", {}) as Dictionary
	var zone_scores: Dictionary = ce_rules.get("housing_zone_scores", {}) as Dictionary
	var outer_score: int = int(zone_scores.get("city_outer", 60))
	var suburb_score: int = int(zone_scores.get("suburb", 40))
	var lv3_sys: Array = _tier_rules.get("lv3_qualifying_shipyard_tiers", ["medium", "large"])
	var lv5_sys: Array = _tier_rules.get("lv5_qualifying_shipyard_tiers", ["large"])
	var lv5_bld: int = int(_tier_rules.get("lv5_min_total_buildings", 180))
	var lv5_outer: int = int(_tier_rules.get("lv5_min_outer_ring_housing", 30))
	var lv5_suburb: int = int(_tier_rules.get("lv5_min_suburb_housing", 1))
	var lv4_bld: int = int(_tier_rules.get("lv4_min_total_buildings", 130))
	var lv4_outer: int = int(_tier_rules.get("lv4_min_outer_ring_housing", 1))
	var lv3_bld: int = int(_tier_rules.get("lv3_min_total_buildings", 90))
	var lv3_ws: int = int(_tier_rules.get("lv3_min_t2_t3_workshops", 1))
	var lv2_bld: int = int(_tier_rules.get("lv2_min_total_buildings", 50))
	var tier_labels: Dictionary = _tier_rules.get("tier_labels", {}) as Dictionary

	var ports_out: Array = []
	for c_v in (wm.get("cities", []) as Array):
		var c: Dictionary = c_v
		var cid: String = String(c["city_id"])
		var cname: String = String(c["name_zh_tw"])
		var gov_id: String = String(c["gov_id"])
		var hdepth: String = String(c.get("harbor_depth", "deep"))
		var tax_bf: Array = c["trade_tax_rate"] as Array
		var tax_pct_bf: Array = BigFrac.mul(tax_bf, BigFrac.from_int(100))
		var tax_pct_text: String = "%s%%" % _format_trimmed_big_frac(tax_pct_bf, 2)

		var init_pop: int = 0
		var pops_d: Dictionary = c.get("initial_populations", {}) as Dictionary
		for pk in pops_d:
			init_pop += int(pops_d[pk])

		var houses: Array = c.get("housing_buildings", []) as Array
		var ws_list: Array = c.get("workshops", []) as Array
		var outer_h: int = 0
		var suburb_h: int = 0
		for hb_v in houses:
			var lscore: int = int((hb_v as Dictionary).get("location_score", 0))
			if lscore == outer_score:
				outer_h += 1
			elif lscore == suburb_score:
				suburb_h += 1
		var t2_t3_ws: int = 0
		for ws_v in ws_list:
			var rid: String = String((ws_v as Dictionary).get("recipe_id", ""))
			if int(recipe_output_tier.get(rid, 1)) >= WORKSHOP_T2_MIN:
				t2_t3_ws += 1
		var raw_syt: Variant = c.get("shipyard_tier", null)
		var sy_tier: String = String(raw_syt) if raw_syt != null else "small"
		var tot_bld: int = houses.size() + ws_list.size()
		var p_tier: int = MIN_PORT_TIER
		if tot_bld >= lv5_bld and (outer_h >= lv5_outer or suburb_h >= lv5_suburb or lv5_sys.has(sy_tier)):
			p_tier = 5
		elif tot_bld >= lv4_bld and outer_h >= lv4_outer:
			p_tier = 4
		elif tot_bld >= lv3_bld and (t2_t3_ws >= lv3_ws or lv3_sys.has(sy_tier)):
			p_tier = 3
		elif tot_bld >= lv2_bld:
			p_tier = 2

		var spec_list: Array = []
		for sg_v in (c.get("specialty_goods", []) as Array):
			var sg_id: String = String(sg_v)
			if active_goods_by_id.has(sg_id):
				spec_list.append({
					"good_id": sg_id,
					"name_zh": String((active_goods_by_id[sg_id] as Dictionary)["name_zh_tw"]),
				})

		var local_polity: String = String(c.get("local_polity_label", gov_names.get(gov_id, gov_id)))
		var circle_id: String = String(c.get("trade_circle_id", gov_id))
		var circle_zh: String = String(TRADE_CIRCLE_NAMES_ZH.get(circle_id, gov_names.get(gov_id, circle_id)))
		var gov_title: String = String(c.get("governor_title", "特許商首"))
		ports_out.append({
			"city_id": cid,
			"name_zh": cname,
			"gov_id": gov_id,
			"gov_name_zh": local_polity,
			"local_polity_label": local_polity,
			"trade_circle_id": circle_id,
			"trade_circle_name_zh": circle_zh,
			"governor_title_zh": gov_title,
			"harbor_depth": hdepth,
			"harbor_depth_zh": "深水良港" if hdepth == "deep" else "淺水泊港",
			"trade_tax_pct_text": tax_pct_text,
			"specialty_goods": spec_list,
			"initial_tier": p_tier,
			"tier_label": String(tier_labels.get(str(p_tier), "商港")),
			"initial_population": init_pop,
			"shipyard_tier": sy_tier,
		})

	var tpd: int = maxi(1, int(rules.get("ticks_per_day", _defaults.get("ticks_per_day", 24))))
	var ships_out: Array = []
	for st_v in get_allowed_starting_ship_types(cat_bundle.get("ship_types", [])):
		var st: Dictionary = st_v
		var draft_c: String = String(st.get("draft_class", "deep"))
		var spd_tick_bf: Array = st.get("speed_cells_per_tick", BigFrac.zero()) as Array
		var spd_day_bf: Array = BigFrac.mul(spd_tick_bf, BigFrac.from_int(tpd))
		var cap_bf: Array = st.get("cargo_capacity", BigFrac.zero()) as Array
		var det_v: Variant = st.get("deterrence_rating", BigFrac.zero())
		var det_int: int = BigFrac.floor_int(det_v as Array) if det_v is Array else 0
		ships_out.append({
			"ship_type_id": String(st["ship_type_id"]),
			"name_zh": strip_ship_name_parens(String(st["name_zh_tw"])),
			"name_zh_full": String(st["name_zh_tw"]),
			"cargo_capacity_text": _format_trimmed_big_frac(cap_bf, 0),
			"speed_per_day_text": _format_trimmed_big_frac(spd_day_bf, 1),
			"standard_crew": int(st.get("standard_crew", 0)),
			"cannons": int(st.get("cannons", 0)),
			"deterrence_int": det_int,
			"draft_class": draft_c,
			"draft_zh": "深吃水" if draft_c == "deep" else "淺吃水",
			"ship_role": String(st.get("ship_role", "")),
		})

	var hl_rules: Dictionary = rules.get("harbor_lighterage", {}) as Dictionary
	var extra_ticks: int = int(hl_rules.get("extra_stay_ticks", 8))
	var fee_bf: Array = hl_rules.get("fee_per_deep_cargo_capacity", BigFrac.zero()) as Array
	var fee_text: String = _format_trimmed_big_frac(fee_bf, 2)

	return {
		"ok": true,
		"ports": ports_out,
		"ships": ships_out,
		"lighterage_extra_ticks": extra_ticks,
		"lighterage_fee_text": fee_text,
		"defaults": _defaults.duplicate(true),
	}


func start_new_game(seed_override: int = -1, player_start_overrides: Dictionary = {}) -> Dictionary:
	_last_error = ""
	var use_seed: int = int(_defaults.get("default_seed", 42)) if seed_override < 0 else seed_override
	var cand_pid: String = String(player_start_overrides.get("player_id", _defaults.get("player_id", "player_1"))).strip_edges()
	var cand_home: String = String(player_start_overrides.get("home_port_id", _defaults.get("home_port_id", "hongkong"))).strip_edges()
	var cand_cash: String = String(player_start_overrides.get("starting_cash", player_start_overrides.get("starting_silver", _defaults.get("starting_silver", "50000")))).strip_edges()
	var cand_fid: String = String(player_start_overrides.get("fleet_id", _defaults.get("initial_fleet_id", "player_fleet_1"))).strip_edges()
	var cand_sid: String = String(player_start_overrides.get("ship_id", _defaults.get("initial_ship_id", "player_ship_1"))).strip_edges()
	var cand_stype: String = String(player_start_overrides.get("ship_type_id", _defaults.get("initial_ship_type_id", "fuchuan"))).strip_edges()
	var default_firm: String = String(_defaults.get("player_display_name", "大明海商"))
	var raw_firm: String = String(player_start_overrides.get("player_display_name", player_start_overrides.get("firm_name", default_firm))).strip_edges()
	var max_firm_chars: int = maxi(1, int(_defaults.get("firm_name_max_chars", 16)))
	if raw_firm.length() > max_firm_chars:
		raw_firm = raw_firm.substr(0, max_firm_chars)
	if raw_firm.is_empty():
		raw_firm = default_firm

	Int128Math.clear_error()
	var cash_bf: Array = BigFrac.from_variant(cand_cash)
	if cash_bf.is_empty() or BigFrac.sign_of(cash_bf) < 0:
		_last_error = "起手銀兩格式或數值無效"
		return {"ok": false, "error": _last_error}
	if bool(player_start_overrides.get("enforce_setup_bounds", false)):
		var min_cash_bf: Array = BigFrac.from_variant(String(_defaults.get("starting_silver_min", "10000")))
		var max_cash_bf: Array = BigFrac.from_variant(String(_defaults.get("starting_silver_max", "200000")))
		if BigFrac.cmp(cash_bf, min_cash_bf) < 0 or BigFrac.cmp(cash_bf, max_cash_bf) > 0:
			_last_error = "起手銀兩超出開局允許範圍"
			return {"ok": false, "error": _last_error}
		var min_seed: int = int(_defaults.get("seed_min", 1))
		var max_seed: int = int(_defaults.get("seed_max", 2147483647))
		if use_seed < min_seed or use_seed > max_seed:
			_last_error = "世界種子超出開局允許範圍"
			return {"ok": false, "error": _last_error}

	var load_res: Dictionary = WorldDataLoader.load_world_data("")
	if not bool(load_res.get("ok", false)):
		_last_error = String(load_res.get("error", "載入世界資料失敗"))
		return load_res
	var pre_bundle: Dictionary = load_res["bundle"]
	var allowed_ships: Array = get_allowed_starting_ship_types(pre_bundle.get("ship_types", []))
	var ship_allowed: bool = false
	for ast_v in allowed_ships:
		if String((ast_v as Dictionary).get("ship_type_id", "")) == cand_stype:
			ship_allowed = true
			break
	if not ship_allowed:
		_last_error = "開局起始船型僅限純商船（拒絕 '%s'）" % cand_stype
		return {"ok": false, "error": _last_error}

	var max_ce_ev: int = int(_defaults.get("city_expansion_max_events", 500))
	var p_start: Dictionary = {
		"player_id": cand_pid,
		"home_port_id": cand_home,
		"starting_cash": cand_cash,
		"fleet_id": cand_fid,
		"ship_id": cand_sid,
		"ship_type_id": cand_stype,
		"create_home_warehouse": bool(player_start_overrides.get("create_home_warehouse", true)),
	}
	var req_r_cnt: int = int(player_start_overrides.get("rival_count", _defaults.get("default_rival_count", 8)))
	var has_explicit_r_preset: bool = player_start_overrides.has("rival_starting_preset_id")
	var req_r_preset: String = String(player_start_overrides.get("rival_starting_preset_id", _defaults.get("default_rival_starting_preset_id", "humble"))).strip_edges()
	var req_r_agg: String = String(player_start_overrides.get("rival_aggression", _defaults.get("default_rival_aggression", "standard"))).strip_edges()
	var req_mirror: bool = bool(player_start_overrides.get("mirror_player_start", (false if has_explicit_r_preset else _defaults.get("mirror_player_start", true))))
	var req_r_diff: String = String(player_start_overrides.get("rival_difficulty_preset", _defaults.get("default_rival_difficulty", "standard"))).strip_edges()
	var req_r_tf: String = String(player_start_overrides.get("rival_trade_fleet_profile", "")).strip_edges()
	var req_r_ind: String = String(player_start_overrides.get("rival_industry_profile", "")).strip_edges()
	var req_r_pol: String = String(player_start_overrides.get("rival_politics_profile", "")).strip_edges()
	var overrides: Dictionary = {
		"seed_override": use_seed,
		"city_expansion_max_events": max_ce_ev,
		"player_start": p_start,
		"rival_count": req_r_cnt,
		"rival_starting_preset_id": req_r_preset,
		"rival_aggression": req_r_agg,
		"mirror_player_start": req_mirror,
		"player_starting_silver": cand_cash,
		"player_starting_ship_type_id": cand_stype,
		"rival_difficulty_preset": req_r_diff,
	}
	if not req_r_tf.is_empty():
		overrides["rival_trade_fleet_profile"] = req_r_tf
	if not req_r_ind.is_empty():
		overrides["rival_industry_profile"] = req_r_ind
	if not req_r_pol.is_empty():
		overrides["rival_politics_profile"] = req_r_pol
	if player_start_overrides.has("port_projects_config") and player_start_overrides["port_projects_config"] != null:
		overrides["port_projects_config"] = player_start_overrides["port_projects_config"]
	var res: Dictionary = WorldBuilder.build_world_from_data(pre_bundle, overrides)
	if not bool(res.get("ok", false)):
		_last_error = String(res.get("error", "建立世界失敗"))
		return res

	_built = res["built"]
	_world = _built["world"]
	_ledger = _built["ledger"]
	_bundle = _built["bundle"]
	_zone_scores = ((_built.get("city_expansion_config", {}) as Dictionary).get("housing_zone_scores", {}) as Dictionary)
	_player_id = cand_pid
	_player_display_name = raw_firm
	_player_home_port_id = cand_home
	_player_initial_fleet_id = String(_built.get("player_initial_fleet_id", cand_fid))
	_next_player_fleet_seq = _compute_min_next_player_fleet_seq()
	_initial_ship_type_id = cand_stype
	_rival_count = int(_built.get("rival_count", req_r_cnt))
	_rival_starting_preset_id = String(_built.get("rival_starting_preset_id", req_r_preset))
	_rival_aggression = String(_built.get("rival_aggression", req_r_agg))
	_mirror_player_start = bool(_built.get("mirror_player_start", req_mirror))
	_rival_difficulty_preset = String(_built.get("rival_difficulty_preset", req_r_diff))
	_rival_trade_fleet_profile = String(_built.get("rival_trade_fleet_profile", "standard"))
	_rival_industry_profile = String(_built.get("rival_industry_profile", "steady"))
	_rival_politics_profile = String(_built.get("rival_politics_profile", "pragmatic"))
	_effective_seed = use_seed
	_starting_silver_str = cand_cash
	_city_expansion_max_events = max_ce_ev
	_player_account_idx = _ledger.find_account(Ledger.AccountType.PLAYER, _player_id)
	var pa_raw: Variant = _built.get("player_account", null)
	if pa_raw is Array:
		_player_account_ref = (pa_raw as Array).duplicate()
	else:
		_player_account_ref = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]
	_trader_archetypes_by_id = (_built.get("trader_archetypes", {}) as Dictionary).duplicate()
	var npc_name_seed: int = int(player_start_overrides["npc_name_seed"]) if player_start_overrides.has("npc_name_seed") else use_seed
	_assign_npc_trader_names(npc_name_seed)
	_index_metadata()
	_port_tier_ratchet.clear()
	_refresh_port_tiers()
	_price_history_by_city.clear()
	_price_history_copied_by_city.clear()
	_last_price_history_day = -1
	_visited_port_ids.clear()
	_fleet_custom_names.clear()
	_port_pop_records.clear()
	_refresh_visited_ports()
	_seed_initial_port_pop_records()
	_notice_restore_state(null)
	_init_founding_booklet_state(null)
	evaluate_founding_booklet(true)
	_warmup_initial_30day_price_history()
	record_daily_price_snapshot()
	_ai_audit_logger.attach_session(_resolve_ai_audit_enabled(), _world, _ledger, _build_ai_audit_meta(), 0)
	_sim_speed = 1
	_accum_ms = 0
	_selected_fleet_id_hint = _player_initial_fleet_id
	_focused_port_id_hint = _player_home_port_id
	_camera_save_state.clear()
	return {"ok": true}


func _index_metadata() -> void:
	_node_meta_by_id.clear()
	_goods_meta_by_id.clear()
	_ships_meta_by_id.clear()
	_active_goods_list.clear()
	_gov_name_by_id.clear()
	_city_gov_id.clear()
	_city_polity_label.clear()
	_city_trade_circle_id.clear()
	_city_governor_title.clear()
	_city_specialty_ids.clear()
	_lane_meta_by_pair.clear()
	var wm: Dictionary = _bundle.get("world_map", {})
	for gov_v in wm.get("governments", []):
		var gov: Dictionary = gov_v
		_gov_name_by_id[String(gov.get("gov_id", ""))] = String(gov.get("name_zh_tw", ""))
	for c_v in wm.get("cities", []):
		var c: Dictionary = c_v
		var cid_m: String = String(c.get("city_id", ""))
		var gid_m: String = String(c.get("gov_id", ""))
		_city_gov_id[cid_m] = gid_m
		_city_polity_label[cid_m] = String(c.get("local_polity_label", _gov_name_by_id.get(gid_m, "自由港")))
		_city_trade_circle_id[cid_m] = String(c.get("trade_circle_id", gid_m))
		_city_governor_title[cid_m] = String(c.get("governor_title", "特許商首"))
		var sp_arr: Array = []
		for sg_v in (c.get("specialty_goods", []) as Array):
			sp_arr.append(String(sg_v))
		_city_specialty_ids[cid_m] = sp_arr
	for l_v in wm.get("lanes", []):
		var l: Dictionary = l_v
		var u: String = String(l.get("from_node_id", ""))
		var v: String = String(l.get("to_node_id", ""))
		var pair_k: String = "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
		var pts: Array = l.get("track_points", []) as Array
		_lane_meta_by_pair[pair_k] = {
			"from": u,
			"to": v,
			"lane_id": String(l.get("lane_id", "")),
			"lane_category": String(l.get("lane_category", "coastal")),
			"track_points": pts,
		}
	for n_v in wm.get("nodes", []):
		var n: Dictionary = n_v
		_node_meta_by_id[String(n["node_id"])] = n
	for g_v in _bundle.get("goods", []):
		var g: Dictionary = g_v
		_goods_meta_by_id[String(g["good_id"])] = g
		if bool(g.get("active_in_simulation", false)):
			_active_goods_list.append(g)
	for s_v in _bundle.get("ship_types", []):
		var s: Dictionary = s_v
		_ships_meta_by_id[String(s["ship_type_id"])] = s


func node_name_zh(node_id: String) -> String:
	var n: Dictionary = _node_meta_by_id.get(node_id, {})
	return String(n.get("name_zh_tw", node_id))


func is_port_node(node_id: String) -> bool:
	var n: Dictionary = _node_meta_by_id.get(node_id, {})
	return String(n.get("node_type", "")) == "port"


func good_name_zh(good_id: String) -> String:
	var g: Dictionary = _goods_meta_by_id.get(good_id, {})
	return String(g.get("name_zh_tw", good_id))


static func strip_ship_name_parens(raw_name: String) -> String:
	var s: String = raw_name.strip_edges()
	var idx_fw: int = s.find("（")
	var idx_hw: int = s.find("(")
	var cut: int = -1
	if idx_fw >= 0 and idx_hw >= 0:
		cut = mini(idx_fw, idx_hw)
	elif idx_fw >= 0:
		cut = idx_fw
	elif idx_hw >= 0:
		cut = idx_hw
	if cut > 0:
		return s.substr(0, cut).strip_edges()
	return s


func ship_name_zh(ship_type_id: String) -> String:
	var s: Dictionary = _ships_meta_by_id.get(ship_type_id, {})
	return strip_ship_name_parens(String(s.get("name_zh_tw", ship_type_id)))


func ship_name_tooltip_zh(ship_type_id: String) -> String:
	var s: Dictionary = _ships_meta_by_id.get(ship_type_id, {})
	return String(s.get("name_zh_tw", ship_type_id))


func node_pixel_pos(node_id: String) -> Vector2:
	var nodes_d: Dictionary = _layout.get("nodes", {})
	if nodes_d.has(node_id):
		var nd: Dictionary = nodes_d[node_id]
		return Vector2(float(int(nd["x"])), float(int(nd["y"])))
	return Vector2(1600.0, 1200.0)


func reset_layout_to_defaults() -> void:
	_layout["nodes"] = _default_layout_nodes.duplicate(true)


func save_sea_map_layout(positions_by_id: Dictionary) -> Dictionary:
	var max_w: int = int(_layout.get("map_width", 3200))
	var max_h: int = int(_layout.get("map_height", 2400))
	var nodes_d: Dictionary = (_layout.get("nodes", {}) as Dictionary).duplicate(true)
	for nid_v in positions_by_id:
		var nid: String = String(nid_v)
		var pos_v: Variant = positions_by_id[nid_v]
		if pos_v is Vector2:
			var pv: Vector2 = pos_v
			nodes_d[nid] = {
				"x": clampi(int(round(pv.x)), 0, max_w),
				"y": clampi(int(round(pv.y)), 0, max_h),
			}
	_layout["nodes"] = nodes_d
	var abs_path: String = ProjectSettings.globalize_path(MAP_LAYOUT_PATH)
	var f: FileAccess = FileAccess.open(abs_path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "無法寫入座標檔：%s" % abs_path}
	f.store_string(JSON.stringify(_layout, "  ") + "\n")
	f.close()
	return {"ok": true, "path": abs_path}


func update_scheduler(delta_ms: int) -> Dictionary:
	if _world == null or _sim_speed <= 0:
		return {"advanced": false}
	var speed_map: Dictionary = _defaults.get("speed_step_intervals_ms", {})
	var interval_ms: int = int(speed_map.get(str(_sim_speed), 0))
	if interval_ms <= 0:
		return {"advanced": false}
	_accum_ms += maxi(0, delta_ms)
	if _accum_ms < interval_ms:
		return {"advanced": false}
	# 每幀最多推進 1 tick，避免高倍速造成主執行緒掉幀卡頓
	_accum_ms = mini(_accum_ms - interval_ms, interval_ms)
	return step_tick()


func step_tick() -> Dictionary:
	if _world == null:
		return {"ok": false, "advanced": false, "error": "世界尚未初始化"}
	var res: Dictionary = _world.advance_tick()
	if not bool(res.get("ok", false)):
		_last_error = String(res.get("error", "推進失敗"))
		set_sim_speed(0)
		_push_notice(
			NOTICE_KIND_ENGINE_PAUSED,
			"模擬異常暫停",
			"推進異常已自動暫停：%s" % _last_error,
			"system",
			"",
			true,
			true
		)
		return {"ok": false, "advanced": false, "auto_paused": true, "error": _last_error}
	var day_done: bool = res.get("daily_settlement", null) != null
	var completed_day: int = int(_world.current_day())
	_refresh_visited_ports()
	if day_done:
		_on_day_finished(completed_day, res.get("daily_settlement", null))
	elif _ai_audit_logger.is_enabled():
		_ai_audit_logger.drain_ledger(_world, _ledger, _built.get("broker_intel", null), completed_day, _world.current_tick(), ticks_per_day(), qty_scale())
	var new_notice_count: int = _poll_notices()
	return {
		"ok": true,
		"advanced": true,
		"new_notice_count": new_notice_count,
		"day_completed": day_done,
		"completed_day_index": completed_day if day_done else -1,
		"tick_report": res,
	}


func _resolve_ai_audit_enabled() -> bool:
	if _ai_audit_enabled_override == 1:
		return true
	if _ai_audit_enabled_override == 0:
		return false
	return AIAuditLogger.load_enabled_setting()


func _build_ai_audit_meta() -> Dictionary:
	var rival_meta_map: Dictionary = {}
	var r_meta_raw: Variant = _built.get("rival_meta", null)
	if r_meta_raw is Dictionary:
		rival_meta_map = (r_meta_raw as Dictionary).duplicate(true)
	for tid_v in _npc_trader_name_map:
		var tid: String = String(tid_v)
		if not rival_meta_map.has(tid):
			rival_meta_map[tid] = {"firm_name": String(_npc_trader_name_map[tid_v])}
	return {
		"world_seed": _effective_seed,
		"money_scale": money_scale(),
		"qty_scale": qty_scale(),
		"player_id": _player_id,
		"difficulty_preset": _rival_difficulty_preset,
		"trade_fleet_profile": _rival_trade_fleet_profile,
		"industry_profile": _rival_industry_profile,
		"politics_profile": _rival_politics_profile,
		"player_home_port": _player_home_port_id,
		"rival_meta_by_id": rival_meta_map,
	}


func ai_audit_logger() -> AIAuditLogger:
	return _ai_audit_logger


func is_ai_audit_logger_enabled() -> bool:
	return _ai_audit_logger.is_enabled()


func set_ai_audit_logger_enabled(enabled: bool, persist_setting: bool = true) -> void:
	_ai_audit_enabled_override = 1 if enabled else 0
	if persist_setting:
		AIAuditLogger.save_enabled_setting(enabled)
	if _world != null and _world.has_method("set_audit_capture_enabled"):
		_world.set_audit_capture_enabled(enabled)
	if enabled:
		if _world != null and _ledger != null:
			_ai_audit_logger.enable_mid_session(_world, _ledger, _build_ai_audit_meta())
		else:
			_ai_audit_logger.set_enabled(true)
	else:
		_ai_audit_logger.disable_mid_session()


func flush_ai_audit_logger() -> void:
	_ai_audit_logger.flush()


func get_ai_audit_log_path() -> String:
	if _ai_audit_logger != null:
		return _ai_audit_logger.get_display_log_path()
	return AIAuditLogger.get_log_dir_display_path()


func _estimate_player_daily_upkeep_raw() -> int:
	if _world == null:
		return 0
	var total_raw: int = 0
	var m_scale: int = money_scale()
	for fl_v in all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl == null:
			continue
		for sp_v in fl.ships:
			var sh: Dictionary = sp_v as Dictionary
			var crew_cnt: int = int(sh.get("crew_count", 0))
			var wage_raw: int = int(sh.get("crew_daily_wage_raw", 0))
			if wage_raw <= 0:
				var w_cfg: Dictionary = _world.config()
				var def_w_if: PackedInt64Array = w_cfg.get("crew_daily_wage_per_sailor", PackedInt64Array()) as PackedInt64Array
				if def_w_if.size() >= 2 and def_w_if[1] > 0:
					wage_raw = (def_w_if[0] * m_scale) / def_w_if[1]
			total_raw += crew_cnt * wage_raw
	return total_raw


func get_financial_crisis_status(city_id: String = "") -> Dictionary:
	if _world == null or _ledger == null or _player_account_idx < 0:
		return {
			"in_crisis": false,
			"is_negative_cash": false,
			"cash_raw": 0,
			"cash_text": "0.00 兩",
			"ship_count": 0,
			"daily_upkeep_est_raw": 0,
			"daily_upkeep_est_text": "0.00 兩",
			"low_cash_threshold_raw": 0,
			"low_cash_threshold_text": "0.00 兩",
			"can_claim_cash": false,
			"can_claim_permit": false,
			"relief": {},
		}
	var st: Dictionary = _world.get_emergency_relief_status(_player_account_ref, city_id)
	var cash_raw: int = int(st.get("cash_raw", 0))
	var upkeep_raw: int = _estimate_player_daily_upkeep_raw()
	var low_thr_raw: int = int(st.get("low_cash_threshold_raw", 0))
	var payout_raw: int = int(st.get("estimated_payout_raw", 0))
	var pool_raw: int = int(st.get("available_pool_raw", 0))
	var stipend_raw: int = int(st.get("relief_stipend_raw", 0))
	var rel_copy: Dictionary = st.duplicate(true)
	rel_copy["estimated_payout_text"] = format_money_raw(payout_raw, HUD_SILVER_DECIMALS) + " 兩"
	rel_copy["available_pool_text"] = format_money_raw(pool_raw, HUD_SILVER_DECIMALS) + " 兩"
	rel_copy["relief_stipend_text"] = format_money_raw(stipend_raw, HUD_SILVER_DECIMALS) + " 兩"
	return {
		"in_crisis": bool(st.get("in_crisis", false)),
		"is_negative_cash": bool(st.get("is_negative_cash", false)),
		"cash_raw": cash_raw,
		"cash_text": format_signed_money_raw(cash_raw, HUD_SILVER_DECIMALS) + " 兩",
		"ship_count": int(st.get("ship_count", 0)),
		"daily_upkeep_est_raw": upkeep_raw,
		"daily_upkeep_est_text": format_money_raw(upkeep_raw, HUD_SILVER_DECIMALS) + " 兩",
		"low_cash_threshold_raw": low_thr_raw,
		"low_cash_threshold_text": format_money_raw(low_thr_raw, HUD_SILVER_DECIMALS) + " 兩",
		"can_claim_cash": bool(st.get("can_claim_cash", false)),
		"can_claim_permit": bool(st.get("can_claim_permit", false)),
		"relief": rel_copy,
	}


func execute_emergency_cash_relief(city_id: String = "") -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "not_ready", "message": "世界尚未初始化"}
	var res: Dictionary = _world.execute_emergency_cash_relief(_player_account_ref, city_id)
	if bool(res.get("ok", false)):
		var paid_txt: String = format_money_raw(int(res.get("paid_raw", 0)), HUD_SILVER_DECIMALS)
		res["message"] = "已獲官府撥付急難週轉銀 %s 兩（自既有公庫雙邊過帳）" % paid_txt
		_push_notice(
			NOTICE_KIND_BANKRUPTCY_PROTECTION,
			"急難週轉已撥付",
			String(res["message"]),
			"financial_crisis",
			city_id
		)
	return res


func execute_emergency_permit_relief(city_id: String = "") -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "not_ready", "message": "世界尚未初始化"}
	var res: Dictionary = _world.execute_emergency_permit_relief(_player_account_ref, city_id)
	if bool(res.get("ok", false)):
		var pts: int = int(res.get("granted_points", 0))
		res["message"] = "已完成緊急官運護航委任，獲頒商引聲望 %d 點" % pts
		_push_notice(
			NOTICE_KIND_BANKRUPTCY_PROTECTION,
			"緊急商引救濟完成",
			String(res["message"]),
			"financial_crisis",
			city_id
		)
	return res


func _player_standing_pts_for_city(city_id: String) -> int:
	if not _ai_audit_logger.is_enabled() or _world == null:
		return 0
	var pg: Variant = _world.polity_governance() if _world.has_method("polity_governance") else null
	if pg == null or not (pg is Object) or not (pg as Object).has_method("circle_of_city"):
		return 0
	var circle_id: String = String((pg as Object).call("circle_of_city", city_id))
	if circle_id.is_empty():
		return 0
	return int((pg as Object).call("standing_points", player_account_ref(), circle_id))


func _log_player_trade_from_market_rcpt(
		city_id: String,
		good_id: String,
		action: String,
		channel: String,
		rcpt: Dictionary,
		standing_before_pts: int) -> void:
	if not _ai_audit_logger.is_enabled() or _world == null:
		return
	var q: Dictionary = rcpt.get("quote", {}) as Dictionary
	var qty_r: int = int(q.get("qty_raw", 0))
	var tot_s: int = int(q.get("trade_amount_raw", 0))
	var c_tax: int = int(q.get("city_tax_raw", 0))
	var g_tax: int = int(q.get("gov_tax_raw", 0))
	var tax_r: int = c_tax + g_tax
	var qs: int = maxi(1, qty_scale())
	var up_r: int = int((tot_s * qs + int(qty_r / 2)) / qty_r) if qty_r > 0 else 0
	var seller_cogs: int = int(rcpt.get("seller_accounting_cogs_raw", 0))
	var pnl_r: int = 0 if action == "buy" else (tot_s - tax_r - seller_cogs)
	var age_d: int = maxi(0, port_intel_age_days(city_id))
	var s_delta: int = _player_standing_pts_for_city(city_id) - standing_before_pts
	_ai_audit_logger.record_player_trade(
		int(_world.current_day()) + 1,
		int(_world.current_tick()),
		city_id,
		good_id,
		action,
		channel,
		qty_r,
		up_r,
		tot_s,
		tax_r,
		pnl_r,
		age_d,
		s_delta
	)


func _log_player_trade_from_bo_res(
		city_id: String,
		good_id: String,
		channel: String,
		bo_res: Dictionary,
		standing_before_pts: int) -> void:
	if not _ai_audit_logger.is_enabled() or _world == null:
		return
	var q: Dictionary = bo_res.get("quote", {}) as Dictionary
	var qty_r: int = int(q.get("qty_raw", 0))
	var tot_s: int = int(q.get("gross_amount_raw", 0))
	var tax_r: int = int(q.get("city_tax_raw", 0)) + int(q.get("gov_tax_raw", 0))
	var qs: int = maxi(1, qty_scale())
	var up_r: int = int((tot_s * qs + int(qty_r / 2)) / qty_r) if qty_r > 0 else 0
	var seller_cogs: int = int(bo_res.get("seller_ex_tax_cogs_raw", bo_res.get("seller_accounting_cogs_raw", 0)))
	if seller_cogs == 0:
		for ev_v in (bo_res.get("accounting_events", []) as Array):
			if ev_v is Dictionary and (ev_v as Dictionary).has("seller_cogs_raw"):
				seller_cogs += int((ev_v as Dictionary)["seller_cogs_raw"])
	var pnl_r: int = tot_s - tax_r - seller_cogs
	var age_d: int = maxi(0, port_intel_age_days(city_id))
	var s_delta: int = _player_standing_pts_for_city(city_id) - standing_before_pts
	_ai_audit_logger.record_player_trade(
		int(_world.current_day()) + 1,
		int(_world.current_tick()),
		city_id,
		good_id,
		"sell",
		channel,
		qty_r,
		up_r,
		tot_s,
		tax_r,
		pnl_r,
		age_d,
		s_delta
	)


func _log_player_action(
		action_type: String,
		port_id: String,
		target_id: String,
		silver_cost_raw: int) -> void:
	if not _ai_audit_logger.is_enabled() or _world == null:
		return
	_ai_audit_logger.record_player_action(
		int(_world.current_day()) + 1,
		int(_world.current_tick()),
		action_type,
		port_id,
		target_id,
		silver_cost_raw
	)


func _on_day_finished(completed_day_index: int, daily_settlement: Variant = null) -> void:
	_refresh_port_tiers()
	_record_merchant_ring_and_port_pops()
	record_daily_price_snapshot()
	_poll_daily_steward_notices(completed_day_index, daily_settlement)
	if _ai_audit_logger.is_enabled():
		_ai_audit_logger.on_day_finished(_world, _ledger, _built.get("broker_intel", null), completed_day_index, _world.current_tick(), ticks_per_day(), qty_scale(), daily_settlement)
	var retain_days: int = int(_defaults.get("ledger_retain_days", 30))
	if _bundle != null and _bundle.get("rules", null) is Dictionary:
		var sr_v: Variant = (_bundle["rules"] as Dictionary).get("save_retention", null)
		if sr_v is Dictionary and (sr_v as Dictionary).has("ledger_retain_days"):
			retain_days = int((sr_v as Dictionary)["ledger_retain_days"])
	if completed_day_index > retain_days and _ledger != null:
		var prune_up_to: int = completed_day_index - retain_days
		var cur_seq: int = _ledger.total_entry_count()
		_ledger.archive_entries(cur_seq, prune_up_to)


func _refresh_visited_ports() -> void:
	if _world == null:
		return
	if not _player_home_port_id.is_empty():
		_visited_port_ids[_player_home_port_id] = true
	for fl_v in all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			var pid: String = String(fl.current_port_id)
			if not pid.is_empty():
				_visited_port_ids[pid] = true
	for cid_v in _world.list_city_ids():
		var cid: String = String(cid_v)
		if _world.get_player_warehouse(cid, _player_id) != null:
			_visited_port_ids[cid] = true


func has_docked_player_fleet_at(port_id: String) -> bool:
	if port_id.is_empty() or _world == null:
		return false
	return not docked_player_fleets_at(port_id).is_empty()


func has_live_port_access(port_id: String) -> bool:
	if port_id.is_empty() or _world == null:
		return false
	if has_docked_player_fleet_at(port_id):
		return true
	return _world.get_player_warehouse(port_id, _player_id) != null


func player_has_warehouse_at(port_id: String) -> bool:
	if port_id.is_empty() or _world == null:
		return false
	return _world.get_player_warehouse(port_id, _player_id) != null


func is_player_mayor_at(port_id: String) -> bool:
	if port_id.is_empty() or _world == null:
		return false
	var sim = _world.get_city(port_id)
	if sim == null:
		return false
	var gov_holder: Variant = _world.polity_governance().call("governor_of_city", port_id) if is_polity_governance_active() else sim.governor_account()
	if gov_holder is Array:
		var ga: Array = gov_holder as Array
		return ga.size() >= 2 and String(ga[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and String(ga[1]) == _player_id
	return false


func _format_snapshot_freshness_label(is_live: bool, obs_tick: int, cur_tick: int, tpd: int) -> String:
	if is_live:
		return "即時"
	var eff_tpd: int = maxi(1, tpd)
	if obs_tick == 0:
		var base_age: int = maxi(0, cur_tick) / eff_tpd
		if base_age >= 1:
			return "舊錄（%d 日前）" % base_age
		return "市舶舊錄"
	if obs_tick > 0:
		var age_days: int = maxi(0, cur_tick - obs_tick) / eff_tpd
		if age_days <= 0:
			return "今日"
		return "%d 日前" % age_days
	return "市舶舊錄"


func _get_best_broker_intel_snapshot(city_id: String, observer_port_id: String = "") -> Dictionary:
	var has_wh: bool = (_world != null and _world.get_player_warehouse(city_id, _player_id) != null)
	var is_live: bool = has_live_port_access(city_id)
	var cur_tick: int = _world.current_tick() if _world != null else 0
	var tpd: int = maxi(1, ticks_per_day())
	if is_live:
		return {
			"has_snap": true,
			"snap": null,
			"obs_tick": cur_tick,
			"source": "live",
			"source_label": "私棧即時" if has_wh else "駐船即時",
			"is_live": true,
			"is_baseline": false,
			"age_days": 0,
			"freshness_text": "即時",
		}
	var bi_v: Variant = _built.get("broker_intel", null)
	var o_snap: TraderIntel.CityMarketIntel = null
	var p_snap: TraderIntel.CityMarketIntel = null
	if bi_v is BrokerIntel:
		var bi: BrokerIntel = bi_v as BrokerIntel
		var os_map: Dictionary = bi.owner_ledger_snapshot(_player_account_ref)
		o_snap = os_map.get(city_id, null) as TraderIntel.CityMarketIntel
		if not observer_port_id.is_empty():
			var ps_map: Dictionary = bi.port_ledger_snapshot(observer_port_id)
			p_snap = ps_map.get(city_id, null) as TraderIntel.CityMarketIntel
	var chosen: TraderIntel.CityMarketIntel = null
	var src: String = "none"
	var src_lbl: String = "市舶舊錄"
	if o_snap != null and (p_snap == null or o_snap.observed_tick >= p_snap.observed_tick):
		chosen = o_snap
		src = "owner_ledger"
		src_lbl = "市舶舊錄" if o_snap.observed_tick == 0 else "私簿郵袋"
	elif p_snap != null:
		chosen = p_snap
		src = "port_ledger"
		src_lbl = "市舶舊錄" if p_snap.observed_tick == 0 else "本所公簿"
	if chosen == null:
		return {
			"has_snap": false,
			"snap": null,
			"obs_tick": -1,
			"source": "none",
			"source_label": "市舶舊錄",
			"is_live": false,
			"is_baseline": true,
			"age_days": maxi(0, cur_tick) / tpd,
			"freshness_text": _format_snapshot_freshness_label(false, 0, cur_tick, tpd),
		}
	var ot: int = chosen.observed_tick
	var age_d: int = maxi(0, cur_tick - ot) / tpd
	return {
		"has_snap": true,
		"snap": chosen,
		"obs_tick": ot,
		"source": src,
		"source_label": src_lbl,
		"is_live": false,
		"is_baseline": (ot == 0),
		"age_days": age_d,
		"freshness_text": _format_snapshot_freshness_label(false, ot, cur_tick, tpd),
	}


func has_real_broker_intel(port_id: String) -> bool:
	if port_id.is_empty() or _world == null:
		return false
	var bi_v: Variant = _built.get("broker_intel", null)
	if bi_v == null or not (bi_v is BrokerIntel):
		return false
	var owner_snaps: Dictionary = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref)
	var snap: TraderIntel.CityMarketIntel = owner_snaps.get(port_id, null) as TraderIntel.CityMarketIntel
	return snap != null and snap.observed_tick >= 0


func has_known_port_intel(port_id: String) -> bool:
	if port_id.is_empty() or _world == null:
		return false
	if has_live_port_access(port_id):
		return true
	if _visited_port_ids.has(port_id):
		return true
	if has_real_broker_intel(port_id):
		return true
	return _world.get_city(port_id) != null


func port_visibility_tier(port_id: String) -> int:
	if has_live_port_access(port_id):
		return VISIBILITY_TIER_LIVE
	if has_known_port_intel(port_id):
		return VISIBILITY_TIER_KNOWN
	return VISIBILITY_TIER_UNKNOWN


func port_intel_age_days(port_id: String) -> int:
	if has_live_port_access(port_id):
		return 0
	if _world == null:
		return -1
	var bi_v: Variant = _built.get("broker_intel", null)
	if bi_v != null and (bi_v is BrokerIntel):
		var owner_snaps: Dictionary = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref)
		var snap: TraderIntel.CityMarketIntel = owner_snaps.get(port_id, null) as TraderIntel.CityMarketIntel
		if snap != null and snap.observed_tick >= 0:
			var tpd: int = maxi(1, ticks_per_day())
			return maxi(0, _world.current_tick() - snap.observed_tick) / tpd
	if _visited_port_ids.has(port_id):
		return 0
	return maxi(0, _world.current_tick()) / maxi(1, ticks_per_day())


func refresh_port_tiers() -> void:
	_refresh_port_tiers()


func _refresh_port_tiers() -> void:
	if _world == null:
		return
	var ratchet: bool = bool(_tier_rules.get("ratchet_up_only", true))
	for cid_s in _world.list_city_ids():
		var cid: String = String(cid_s)
		var computed: int = _compute_port_tier(cid)
		var prev: int = int(_port_tier_ratchet.get(cid, MIN_PORT_TIER))
		_port_tier_ratchet[cid] = maxi(prev, computed) if ratchet else computed


func _compute_port_tier(city_id: String) -> int:
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return MIN_PORT_TIER
	var houses: Array = sim.housing_buildings()
	var ws_list: Array = sim.workshops()
	var total_buildings: int = houses.size() + ws_list.size()

	var t2_t3_ws: int = 0
	for ws_v in ws_list:
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.tier >= WORKSHOP_T2_MIN:
			t2_t3_ws += 1

	var outer_ring_id: String = String(_tier_rules.get("outer_ring_id", "city_outer"))
	var suburb_ring_id: String = String(_tier_rules.get("suburb_ring_id", "suburb"))
	var outer_h: int = 0
	var suburb_h: int = 0
	for h_v in houses:
		var hb: SingleCitySimulation.HousingBuildingSpec = h_v
		var ring: String = SingleCitySimulation.resolve_housing_zone_ring(hb, _zone_scores)
		if ring == outer_ring_id:
			outer_h += 1
		elif ring == suburb_ring_id:
			suburb_h += 1

	var sy_info: Dictionary = _world.inspect_shipyard(city_id)
	var sy_snap: Dictionary = sy_info.get("snapshot", {}) if bool(sy_info.get("ok", false)) else {}
	var sy_tier: String = String(sy_snap.get("tier", "small"))
	var lv3_sys: Array = _tier_rules.get("lv3_qualifying_shipyard_tiers", ["medium", "large"])
	var lv5_sys: Array = _tier_rules.get("lv5_qualifying_shipyard_tiers", ["large"])

	var lv5_bld: int = int(_tier_rules.get("lv5_min_total_buildings", 100))
	var lv5_outer: int = int(_tier_rules.get("lv5_min_outer_ring_housing", 30))
	var lv5_suburb: int = int(_tier_rules.get("lv5_min_suburb_housing", 1))
	if total_buildings >= lv5_bld and (outer_h >= lv5_outer or suburb_h >= lv5_suburb or lv5_sys.has(sy_tier)):
		return 5

	var lv4_bld: int = int(_tier_rules.get("lv4_min_total_buildings", 130))
	var lv4_outer: int = int(_tier_rules.get("lv4_min_outer_ring_housing", 1))
	if total_buildings >= lv4_bld and outer_h >= lv4_outer:
		return 4

	var lv3_bld: int = int(_tier_rules.get("lv3_min_total_buildings", 90))
	var lv3_ws: int = int(_tier_rules.get("lv3_min_t2_t3_workshops", 1))
	if total_buildings >= lv3_bld and (t2_t3_ws >= lv3_ws or lv3_sys.has(sy_tier)):
		return 3

	var lv2_bld: int = int(_tier_rules.get("lv2_min_total_buildings", 50))
	if total_buildings >= lv2_bld:
		return 2

	return MIN_PORT_TIER


func get_port_tier(city_id: String) -> int:
	return int(_port_tier_ratchet.get(city_id, MIN_PORT_TIER))


func get_port_summary(city_id: String) -> Dictionary:
	if _world == null:
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var sy_info: Dictionary = _world.inspect_shipyard(city_id)
	var sy_snap: Dictionary = sy_info.get("snapshot", {}) if bool(sy_info.get("ok", false)) else {}
	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"tier": get_port_tier(city_id),
		"tier_label": String((_tier_rules.get("tier_labels", {}) as Dictionary).get(str(get_port_tier(city_id)), "商港")),
		"population": sim.total_population(),
		"beds": sim.total_beds(),
		"housing_count": sim.housing_buildings().size(),
		"workshop_count": sim.workshops().size(),
		"harbor_depth": String(_world.world_ctx().get("harbor_depths", {}).get(city_id, "shallow")),
		"shipyard_tier": String(sy_snap.get("tier", "small")),
		"shipyard_snap": sy_snap,
		"trade_tax_rate": sim.market().trade_tax_rate,
		"buy_order_count": sim.buy_order_book().list_active_orders().size(),
	}


func format_jiajing_datetime() -> String:
	if _world == null:
		return "嘉靖元年 正月初一（立春）子時"
	var tick: int = _world.current_tick()
	var tpd: int = int(_defaults.get("ticks_per_day", 24))
	var dpy: int = int(_defaults.get("days_per_year", 360))
	var dpm: int = int(_defaults.get("days_per_month", 30))
	var dpst: int = int(_defaults.get("days_per_solar_term", 15))
	var start_yr: int = int(_defaults.get("start_era_year", 1))
	var era_name: String = String(_defaults.get("start_era_name", "嘉靖"))

	var day_zero: int = maxi(0, tick) / tpd
	var tick_in_day: int = maxi(0, tick) % tpd
	var year_num: int = start_yr + day_zero / dpy
	var day_of_year: int = day_zero % dpy
	var month_idx: int = (day_of_year / dpm) % MONTH_NAMES.size()
	var day_idx: int = (day_of_year % dpm) % DAY_NAMES.size()
	var term_idx: int = (day_of_year / dpst) % SOLAR_TERMS.size()
	var shichen_idx: int = (tick_in_day / TICKS_PER_SHICHEN) % SHICHEN_NAMES.size()

	var yr_str: String = "元" if year_num == 1 else str(year_num)
	return "%s%s年 %s%s（%s）%s · 第%d日" % [
		era_name,
		yr_str,
		MONTH_NAMES[month_idx],
		DAY_NAMES[day_idx],
		SOLAR_TERMS[term_idx],
		SHICHEN_NAMES[shichen_idx],
		day_zero + 1,
	]


func player_silver_raw() -> int:
	if _ledger == null or _player_account_idx < 0:
		return 0
	return _ledger.balance_of(_player_account_idx)


func format_player_silver() -> String:
	if _world == null or _ledger == null or _player_account_idx < 0:
		return "0.00 兩"
	var m_scale: int = int(_world.config().get("money_scale", 10000))
	var raw_val: int = _ledger.balance_of(_player_account_idx)
	return _fmt_money_comma(raw_val, m_scale, DISPLAY_DECIMALS) + " 兩"


static func _fmt_money_comma(raw_val: int, money_scale: int, decimals: int) -> String:
	var base: String = Accounting.PureFormat.format_money_raw(raw_val, money_scale, decimals)
	var neg: bool = base.begins_with("-")
	var body: String = base.substr(1) if neg else base
	var dot: int = body.find(".")
	var whole: String = body.substr(0, dot) if dot >= 0 else body
	var frac: String = body.substr(dot) if dot >= 0 else ""
	var out_whole: String = ""
	var n: int = whole.length()
	for i in range(n):
		if i > 0 and (n - i) % MONEY_COMMA_GROUP == 0:
			out_whole += ","
		out_whole += whole[i]
	return ("-" if neg else "") + out_whole + frac


func player_fleet_counts() -> Dictionary:
	var total: int = 0
	var sailing: int = 0
	if _world != null:
		var player_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
		for fl_v in _world.fleet_registry().list_fleets():
			var fl: Fleet.FleetInstance = fl_v
			if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) == player_t:
				total += 1
				if fl.status == Fleet.STATUS_SAILING:
					sailing += 1
	return {"total": total, "sailing": sailing, "docked": total - sailing}


func fleets_by_discrete_node() -> Dictionary:
	var grouped: Dictionary = {}
	if _world == null:
		return grouped
	var player_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]

	for fl_v in _world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		var nid: String = _resolve_discrete_node_for_fleet(fl)
		if nid.is_empty():
			continue
		if not grouped.has(nid):
			grouped[nid] = {
				"player_fleets": [],
				"merchant_fleets": [],
				"hostile_fleets": [],
			}
		var bucket: Dictionary = grouped[nid]
		var owner_t: String = String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS])
		if owner_t == player_t:
			(bucket["player_fleets"] as Array).append(fl)
		elif owner_t == trader_t:
			(bucket["merchant_fleets"] as Array).append(fl)
		else:
			(bucket["hostile_fleets"] as Array).append(fl)
	return grouped


func docked_fleets_by_node() -> Dictionary:
	var grouped: Dictionary = {}
	if _world == null:
		return grouped
	var player_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for fl_v in _world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
			continue
		var nid: String = String(fl.current_port_id)
		if nid.is_empty():
			continue
		if not grouped.has(nid):
			grouped[nid] = {
				"player_fleets": [],
				"merchant_fleets": [],
				"hostile_fleets": [],
			}
		var bucket: Dictionary = grouped[nid]
		var owner_t: String = String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS])
		if owner_t == player_t:
			(bucket["player_fleets"] as Array).append(fl)
		elif owner_t == trader_t:
			(bucket["merchant_fleets"] as Array).append(fl)
		else:
			(bucket["hostile_fleets"] as Array).append(fl)
	return grouped


func _resolve_discrete_node_for_fleet(fl: Fleet.FleetInstance) -> String:
	if fl.status == Fleet.STATUS_DOCKED:
		return String(fl.current_port_id) if fl.current_port_id != null else ""
	var voy_v: Variant = fl.voyage
	if not (voy_v is Dictionary):
		return String(fl.current_port_id) if fl.current_port_id != null else ""
	var voy: Dictionary = voy_v
	var route: Dictionary = voy.get("route", {})
	var segs: Array = route.get("segments", [])
	if segs.is_empty():
		return String(route.get("destination", ""))
	var seg_idx: int = clampi(int(voy.get("seg_idx", 0)), 0, segs.size() - 1)
	var seg: Dictionary = segs[seg_idx]
	var seg_dist: PackedInt64Array = seg["dist"]
	var rem_seg: PackedInt64Array = voy.get("remaining_seg", seg_dist)
	var doubled_rem: PackedInt64Array = IntFrac.mul(rem_seg, IntFrac.from_int(MIDPOINT_FACTOR))
	if not IntFrac.is_valid(doubled_rem) or not IntFrac.is_valid(seg_dist):
		return String(seg["from"])
	# 剩餘距離超過半段時歸於起點節點，否則歸於本段終點節點（純整數分數比對）
	if IntFrac.cmp(doubled_rem, seg_dist) > 0:
		return String(seg["from"])
	return String(seg["to"])


func player_account_ref() -> Array:
	if _player_account_ref.is_empty():
		return [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]
	return _player_account_ref.duplicate()


func _npc_pool_unique_names() -> PackedStringArray:
	var out := PackedStringArray()
	var seen: Dictionary = {}
	for entry_v in _npc_name_pool_entries:
		if not (entry_v is Dictionary):
			continue
		var nm: String = String((entry_v as Dictionary).get("name", "")).strip_edges()
		if not nm.is_empty() and not seen.has(nm):
			seen[nm] = true
			out.append(nm)
	if out.is_empty():
		for def_nm in DEFAULT_NPC_MERCHANT_NAMES:
			if not seen.has(def_nm):
				seen[def_nm] = true
				out.append(def_nm)
	return out


func _collect_sorted_trader_ids() -> PackedStringArray:
	var seen: Dictionary = {}
	var ids: Array[String] = []
	for tid_v in _trader_archetypes_by_id.keys():
		var tid: String = String(tid_v)
		if not tid.is_empty() and not seen.has(tid):
			seen[tid] = true
			ids.append(tid)
	if _ledger != null:
		for idx_v in _ledger.sorted_indices():
			var idx: int = int(idx_v)
			if _ledger.account_type_of(idx) != Ledger.AccountType.TRADER:
				continue
			var tid_l: String = _ledger.account_entity_of(idx)
			if not tid_l.is_empty() and not seen.has(tid_l):
				seen[tid_l] = true
				ids.append(tid_l)
	ids.sort()
	return PackedStringArray(ids)


func _lcg_next_npc(state_val: int) -> int:
	return (state_val * NPC_NAME_LCG_MUL + NPC_NAME_LCG_INC) & NPC_NAME_LCG_MASK


func _assign_npc_trader_names(name_seed: int, preserve_existing: bool = false) -> void:
	var trader_ids: PackedStringArray = _collect_sorted_trader_ids()
	var official_ids: Dictionary = {}
	if _world != null and _world.has_method("official_staple_trader_ids_map"):
		var off_v: Variant = _world.official_staple_trader_ids_map()
		if off_v is Dictionary:
			official_ids = (off_v as Dictionary).duplicate()
	var pool_dict: Dictionary = _npc_name_pool_dict
	if pool_dict.is_empty():
		pool_dict = NpcNamePool.load_default_pool()
	var tid_arr: Array = []
	for tid_s in trader_ids:
		tid_arr.append(String(tid_s))
	var split_assigned: Dictionary = NpcNamePool.assign_split_pool_names(
		pool_dict, tid_arr, official_ids, name_seed
	)
	var used_names: Dictionary = {}
	var next_map: Dictionary = {}

	if preserve_existing:
		for tid_k in _npc_trader_name_map.keys():
			var k_s: String = String(tid_k)
			var v_s: String = String(_npc_trader_name_map[tid_k]).strip_edges()
			if not k_s.is_empty() and not v_s.is_empty() and not v_s.begins_with("海商字號"):
				next_map[k_s] = v_s
				used_names[v_s] = true

	var unused_fallback: Array[String] = []
	for tid_u in split_assigned.keys():
		var cand: String = String(split_assigned[tid_u]).strip_edges()
		if not cand.is_empty() and not cand.begins_with("海商字號") and not used_names.has(cand):
			unused_fallback.append(cand)
	var fb_cursor: int = 0
	for tid in trader_ids:
		if next_map.has(tid):
			continue
		var pick: String = String(split_assigned.get(tid, "")).strip_edges()
		if not pick.is_empty() and not pick.begins_with("海商字號") and not used_names.has(pick):
			next_map[tid] = pick
			used_names[pick] = true
		elif fb_cursor < unused_fallback.size():
			var alt_pick: String = unused_fallback[fb_cursor]
			fb_cursor += 1
			next_map[tid] = alt_pick
			used_names[alt_pick] = true
		else:
			next_map[tid] = "官運商號" if official_ids.has(tid) else "外港商號"

	_npc_trader_name_seed = name_seed
	_npc_trader_name_map = next_map


func npc_trader_name_seed() -> int:
	return _npc_trader_name_seed


func npc_trader_name_map() -> Dictionary:
	return _npc_trader_name_map.duplicate(true)


func npc_merchant_name_pool_size() -> int:
	return _npc_pool_unique_names().size()


func trader_short_name(trader_id: String) -> String:
	if trader_id == _player_id:
		return _player_display_name
	if _world != null and _world.has_method("trader_display_name"):
		var w_disp: String = String(_world.trader_display_name(trader_id)).strip_edges()
		if not w_disp.is_empty() and w_disp != trader_id and not w_disp.begins_with("海商字號"):
			return w_disp
	if _npc_trader_name_map.has(trader_id):
		var mapped: String = String(_npc_trader_name_map[trader_id]).strip_edges()
		if not mapped.is_empty() and not mapped.begins_with("海商字號"):
			return mapped
	if _world != null and _world.has_method("is_official_staple_trader") and bool(_world.is_official_staple_trader(trader_id)):
		return "官運商號"
	if trader_id.begins_with("official_"):
		return "官運商號"
	if trader_id.begins_with("trader_") or trader_id.begins_with("rival_"):
		return "外港商號"
	return trader_id


func format_trader_display_name(trader_id: String, include_archetype: bool = true) -> String:
	var short_nm: String = trader_short_name(trader_id)
	if not include_archetype:
		return short_nm
	return "%s（%s）" % [short_nm, trader_archetype_label(trader_id)]


func trader_archetype_label(trader_id: String) -> String:
	var arch: String = String(_trader_archetypes_by_id.get(trader_id, ""))
	match arch:
		TraderAdvisor.ARCHETYPE_REGIONAL_STAPLE:
			return "近洋糧商"
		TraderAdvisor.ARCHETYPE_TRUNK_MERCHANT:
			return "幹線大賈"
		TraderAdvisor.ARCHETYPE_VENTURE_ARBITRAGEUR:
			return "遠洋套利"
		_:
			return "商號"


func trader_display_name(trader_id: String) -> String:
	return format_trader_display_name(trader_id, true)


func active_goods_list() -> Array:
	return _active_goods_list


func money_scale() -> int:
	if _world == null:
		return 10000
	return int(_world.config().get("money_scale", 10000))


func qty_scale() -> int:
	if _world == null:
		return 100
	return int(_world.config().get("qty_scale", 100))


func ticks_per_day() -> int:
	if _world == null:
		return int(_defaults.get("ticks_per_day", 24))
	return int(_world.config().get("ticks_per_day", 24))


func port_min_stay_ticks() -> int:
	if _world == null:
		return 4
	return int(_world.config().get("port_min_stay_ticks", 4))


static func _insert_commas(base: String) -> String:
	var neg: bool = base.begins_with("-")
	var body: String = base.substr(1) if neg else base
	var dot: int = body.find(".")
	var whole: String = body.substr(0, dot) if dot >= 0 else body
	var frac: String = body.substr(dot) if dot >= 0 else ""
	var out_whole: String = ""
	var n: int = whole.length()
	for i in range(n):
		if i > 0 and (n - i) % MONEY_COMMA_GROUP == 0:
			out_whole += ","
		out_whole += whole[i]
	return ("-" if neg else "") + out_whole + frac


static func _strip_negative_zero(txt: String) -> String:
	if not txt.begins_with("-"):
		return txt
	for i in range(1, txt.length()):
		var ch: String = txt[i]
		if ch != "0" and ch != "." and ch != ",":
			return txt
	return txt.substr(1)


func format_money_raw(raw_val: int, decimals: int = DISPLAY_DECIMALS) -> String:
	if raw_val == 0:
		return _insert_commas(Accounting.PureFormat.format_money_raw(0, money_scale(), decimals))
	return _strip_negative_zero(_insert_commas(Accounting.PureFormat.format_money_raw(raw_val, money_scale(), decimals)))


func format_signed_money_raw(raw_val: int, decimals: int = DISPLAY_DECIMALS) -> String:
	var formatted: String = format_money_raw(raw_val, decimals)
	if raw_val > 0:
		return "+" + formatted
	return formatted


func format_qty_raw(qty_raw_val: int, decimals: int = -1) -> String:
	var qs: int = qty_scale()
	var dec: int = decimals
	if dec < 0:
		dec = 0 if (qty_raw_val % qs) == 0 else Accounting.DEFAULT_FORMAT_DECIMALS
	var bf: Array = BigFrac.make_ints(qty_raw_val, qs)
	return _strip_negative_zero(_insert_commas(Accounting.PureFormat.format_big_frac_decimal(bf, dec)))


func format_frac_decimal(frac_v: Variant, decimals: int = DISPLAY_DECIMALS) -> String:
	var txt: String = Accounting.PureFormat.format_big_frac_decimal(frac_v, decimals)
	if txt == "-":
		return txt
	return _strip_negative_zero(_insert_commas(txt))


func format_frac_pct(frac_v: Variant, decimals: int = DISPLAY_DECIMALS) -> String:
	return Accounting.PureFormat.format_big_frac_pct(frac_v, decimals)


func _format_hull_pct(hull_bf: Array) -> String:
	var s0: String = format_frac_pct(hull_bf, 0)
	if s0 == "100%" and BigFrac.cmp(hull_bf, BigFrac.one()) < 0:
		return format_frac_pct(hull_bf, 1)
	return s0


func format_ticks_duration(ticks: int) -> String:
	if ticks <= 0:
		return "即時"
	var tpd: int = maxi(1, ticks_per_day())
	var days: int = ticks / tpd
	var rem_t: int = ticks % tpd
	var parts: PackedStringArray = []
	if days > 0:
		parts.append("%d日" % days)
	if rem_t > 0 or parts.is_empty():
		parts.append("%d小時" % rem_t)
	return "".join(parts)


func all_city_ids_sorted() -> Array:
	if _world == null:
		return []
	var out: Array = []
	for cid_s in _world.list_city_ids():
		out.append(String(cid_s))
	out.sort()
	return out


func all_player_fleets() -> Array:
	var out: Array = []
	if _world == null:
		return out
	var player_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	for fl_v in _world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) == player_t:
			out.append(fl)
	return out


func docked_player_fleets_at(city_id: String) -> Array:
	var out: Array = []
	if _world == null:
		return out
	var player_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	for fl_v in _world.fleet_registry().docked_fleets_at_port(city_id):
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) == player_t:
			out.append(fl)
	return out


## G23：查詢當前真實停泊於指定港口的 NPC 商船隊（嚴守三級戰爭迷霧：無駐船且未設本號商棧之外港回傳空陣列）。
## 依抵達時間由早到晚、再依總艙容由大到小排序，僅作碼頭泊位展示之用，絕不憑空造假船。
func docked_npc_fleets_at(city_id: String) -> Array:
	var out: Array = []
	if _world == null or city_id.is_empty():
		return out
	var is_live: bool = (not docked_player_fleets_at(city_id).is_empty()) or _world.has_player_warehouse(city_id, _player_id)
	if not is_live:
		return out
	var trader_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for fl_v in _world.fleet_registry().docked_fleets_at_port(city_id):
		var fl: Fleet.FleetInstance = fl_v
		if fl == null:
			continue
		if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) == trader_t:
			out.append(fl)
	out.sort_custom(func(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
		if a.arrived_tick != b.arrived_tick:
			return a.arrived_tick < b.arrived_tick
		var cap_cmp: int = IntFrac.cmp(a.total_cargo_capacity, b.total_cargo_capacity)
		if cap_cmp != 0:
			return cap_cmp > 0
		return a.fleet_id < b.fleet_id
	)
	return out


## G23：三級迷霧合規之停泊 NPC 商船公開摘要（僅含商號名、旗艦淨船名、艦數與泊靠狀態；嚴禁外洩貨艙明細、成本或庫銀）。
func public_npc_fleet_summary(fl: Fleet.FleetInstance) -> Dictionary:
	if fl == null or _world == null:
		return {}
	var trader_id: String = String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])
	var lead_type: String = String((fl.ships[0] as Dictionary).get("ship_type_id", "fuchuan")) if not fl.ships.is_empty() else "fuchuan"
	var now_t: int = _world.current_tick()
	var status_zh: String = "船塢修繕中" if fl.is_repairing(now_t) else "靠港停泊"
	return {
		"fleet_id": fl.fleet_id,
		"is_npc": true,
		"trader_name_zh": trader_display_name(trader_id),
		"flagship_name_zh": ship_name_zh(lead_type),
		"lead_ship_type_id": lead_type,
		"ship_count": fl.ships.size(),
		"status_label_zh": status_zh,
	}


func good_cargo_space(good_id: String) -> PackedInt64Array:
	if _world == null:
		return IntFrac.one()
	var cfg: Dictionary = _world.config()
	var sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(
		good_id, cfg.get("per_good_cargo_spaces", null), cfg.get("default_good_cargo_space", [1, 1])
	)
	if sp.is_empty():
		Int128Math.clear_error()
		return IntFrac.one()
	return sp


func fleet_remaining_cargo_space_big(fl: Fleet.FleetInstance) -> Array:
	if _world == null or fl == null:
		return BigFrac.zero()
	var cfg: Dictionary = _world.config()
	var rem: Array = fl.remaining_cargo_space_big(
		cfg.get("per_good_cargo_spaces", null), cfg.get("default_good_cargo_space", [1, 1])
	)
	if rem.is_empty():
		Int128Math.clear_error()
		return BigFrac.zero()
	return rem


func fleet_used_cargo_space_big(fl: Fleet.FleetInstance) -> Array:
	if _world == null or fl == null:
		return BigFrac.zero()
	var cfg: Dictionary = _world.config()
	var used: Array = fl.cargo_hold.used_cargo_space_big(
		cfg.get("per_good_cargo_spaces", null), cfg.get("default_good_cargo_space", [1, 1])
	)
	if used.is_empty():
		Int128Math.clear_error()
		return BigFrac.zero()
	return used


func max_fleet_buy_units_by_space(fl: Fleet.FleetInstance, good_id: String) -> int:
	if fl == null:
		return 0
	var rem_bf: Array = fleet_remaining_cargo_space_big(fl)
	if BigFrac.sign_of(rem_bf) <= 0:
		return 0
	var unit_sp: PackedInt64Array = good_cargo_space(good_id)
	if IntFrac.sign(unit_sp) <= 0:
		return 0
	var units_bf: Array = BigFrac.div(rem_bf, BigFrac.from_int_frac(unit_sp))
	var q_bi: PackedInt64Array = BigInt.floor_div(units_bf[0], units_bf[1])
	if BigInt.sign_of(q_bi) <= 0:
		return 0
	return maxi(0, BigInt.to_int(q_bi))


func max_fleet_units_for_transfer(fl: Fleet.FleetInstance, good_id: String, wh_qty_raw: int) -> int:
	var qs: int = qty_scale()
	var by_wh: int = maxi(0, wh_qty_raw) / qs
	var by_space: int = max_fleet_buy_units_by_space(fl, good_id)
	return mini(by_wh, by_space)


func player_warehouse_goods(city_id: String) -> Array:
	var out: Array = []
	if _world == null:
		return out
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	if wh == null:
		return out
	for gid_s in wh.list_goods():
		var gid: String = String(gid_s)
		var q_raw: int = wh.quantity_of(gid)
		if q_raw <= 0:
			continue
		out.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
			"qty_raw": q_raw,
			"total_cost_raw": wh.total_cost_of(gid),
			"avg_cost_if": wh.avg_unit_cost_of(gid),
		})
	return out


func get_port_trade_rows(city_id: String, fleet_or_null: Variant = null) -> Array:
	var rows: Array = []
	if _world == null:
		return rows
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return rows
	var mkt: Market = sim.market()
	var pa_ref: Array = player_account_ref()
	var fl: Fleet.FleetInstance = fleet_or_null as Fleet.FleetInstance if fleet_or_null is Fleet.FleetInstance else null
	Int128Math.clear_error()
	for g_v in _active_goods_list:
		var g: Dictionary = g_v
		var gid: String = String(g["good_id"])
		var stock_raw: int = mkt.max_buyable_quantity(gid)
		var band: int = mkt.current_band(gid)
		var normal_if: PackedInt64Array = mkt.current_price(gid)
		var disp_res: Dictionary = _world.get_port_market_sell_display(city_id, gid, pa_ref)
		var urgent_qty_raw: int = 0
		var urgent_px: Variant = null
		if bool(disp_res.get("ok", false)):
			var snap: Dictionary = disp_res["snapshot"]
			urgent_qty_raw = int(snap.get("urgent_remaining_qty_raw", 0))
			urgent_px = snap.get("urgent_top_unit_price", null)
		var held_raw: int = 0
		var held_cost_raw: int = 0
		var avg_cost_if: PackedInt64Array = IntFrac.zero()
		if fl != null:
			held_raw = fl.cargo_hold.quantity_of(gid)
			held_cost_raw = fl.cargo_hold.total_cost_of(gid)
			avg_cost_if = fl.cargo_hold.avg_unit_cost_of(gid)
		rows.append({
			"good_id": gid,
			"name_zh": String(g.get("name_zh_tw", gid)),
			"tier": int(g.get("tier", 1)),
			"cargo_space": good_cargo_space(gid),
			"is_specialty": mkt.is_specialty(gid),
			"stock_raw": stock_raw,
			"band": band,
			"normal_price_if": normal_if,
			"urgent_qty_raw": urgent_qty_raw,
			"urgent_top_price": urgent_px,
			"held_qty_raw": held_raw,
			"held_cost_raw": held_cost_raw,
			"held_avg_cost_if": avg_cost_if,
		})
	Int128Math.clear_error()
	return rows


func compute_max_buy_units(fl: Fleet.FleetInstance, city_id: String, good_id: String) -> int:
	if _world == null or fl == null:
		return 0
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return 0
	var qs: int = qty_scale()
	var mkt: Market = sim.market()
	var stock_units: int = maxi(0, mkt.max_buyable_quantity(good_id)) / qs
	var space_units: int = max_fleet_buy_units_by_space(fl, good_id)
	var hi: int = mini(stock_units, space_units)
	if hi <= 0:
		return 0
	var silver_raw: int = maxi(0, player_silver_raw())
	if silver_raw <= 0:
		return 0
	Int128Math.clear_error()
	var lo: int = 0
	while lo < hi:
		var mid: int = lo + ((hi - lo + 1) >> 1)
		var q: Dictionary = mkt.quote_buy(good_id, mid * qs, player_account_ref())
		if q.is_empty():
			Int128Math.clear_error()
			hi = mid - 1
			continue
		var total_pay_raw: int = -int(q["net_cash_delta_raw"])
		if total_pay_raw <= silver_raw:
			lo = mid
		else:
			hi = mid - 1
	Int128Math.clear_error()
	return maxi(0, lo)


func preview_buy(city_id: String, good_id: String, units: int) -> Dictionary:
	if _world == null or units <= 0:
		return {"ok": false, "error": "買入數量須大於 0"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "error": "找不到指定港口"}
	Int128Math.clear_error()
	var qty_raw_v: int = units * qty_scale()
	var q: Dictionary = sim.market().quote_buy(good_id, qty_raw_v, player_account_ref())
	if q.is_empty():
		var err_s: String = Int128Math.take_error()
		return {"ok": false, "error": "庫存不足或報價無效（%s）" % err_s}
	Int128Math.clear_error()
	return {
		"ok": true,
		"qty_raw": qty_raw_v,
		"trade_amount_raw": int(q["trade_amount_raw"]),
		"tax_amount_raw": int(q["tax_amount_raw"]),
		"total_cost_raw": -int(q["net_cash_delta_raw"]),
	}


func preview_unified_sell(city_id: String, fl: Fleet.FleetInstance, good_id: String, qty_raw_val: int) -> Dictionary:
	if _world == null or fl == null or qty_raw_val <= 0:
		return {"ok": false, "error": "賣出數量須大於 0"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "error": "找不到指定港口"}
	var held_raw: int = fl.cargo_hold.quantity_of(good_id)
	var sell_qty_raw: int = mini(qty_raw_val, held_raw)
	if sell_qty_raw <= 0:
		return {"ok": false, "error": "船艙未持有該貨物"}
	Int128Math.clear_error()
	var mkt: Market = sim.market()
	var bo_book: BuyOrders = sim.buy_order_book()
	var m_scale: int = money_scale()
	var rem_raw: int = sell_qty_raw
	var urgent_qty_raw: int = 0
	var market_qty_raw: int = 0
	var total_gross_raw: int = 0
	var total_tax_raw: int = 0
	var total_net_raw: int = 0

	var stock_before: int = mkt.max_buyable_quantity(good_id)
	var cur_stock: int = stock_before
	var ref_rate: PackedInt64Array = mkt.pricing_reference_rate.get(good_id, IntFrac.zero())
	var is_spec: bool = mkt.is_specialty(good_id)
	var orders: Array = bo_book.active_orders_for_good(good_id, mkt, fl.owner_account_ref) if not bo_book.is_empty() else []
	var order_idx: int = 0

	while rem_raw > 0:
		var top_ord: Variant = null
		var top_px: Array = BigFrac.from_int(-1)
		if order_idx < orders.size():
			top_ord = orders[order_idx]
			top_px = BuyOrders.effective_buy_order_unit_price(top_ord as Dictionary, mkt)
			if top_px.is_empty():
				Int128Math.clear_error()
				return {"ok": false, "error": "急單試算失敗"}
		var cur_mkt_px: Array = mkt.price_model.price_at_big(good_id, cur_stock, ref_rate, is_spec)
		if cur_mkt_px.is_empty():
			Int128Math.clear_error()
			return {"ok": false, "error": "市價試算失敗"}
		if top_ord == null or BigFrac.cmp(cur_mkt_px, top_px) > 0:
			var mkt_chunk: int = rem_raw
			if top_ord != null:
				if cur_stock == stock_before:
					mkt_chunk = AutoRoute.max_sell_qty_within_price_limit(mkt, good_id, top_px, rem_raw)
				else:
					var lo: int = 0
					var hi: int = rem_raw
					while lo < hi:
						var mid: int = lo + ((hi - lo + 1) >> 1)
						var p_mid: Array = mkt.price_model.price_at_big(good_id, cur_stock + mid - 1, ref_rate, is_spec)
						if not p_mid.is_empty() and BigFrac.cmp(p_mid, top_px) >= 0:
							lo = mid
						else:
							hi = mid - 1
					mkt_chunk = lo
				if mkt_chunk < 0:
					mkt_chunk = 0
			if mkt_chunk > 0:
				var area: Array = mkt.price_model.trade_value_big(good_id, cur_stock, cur_stock + mkt_chunk, ref_rate, is_spec)
				if area.is_empty():
					Int128Math.clear_error()
					return {"ok": false, "error": "市場試算失敗"}
				var trade_raw: int = Pricing.big_frac_to_money_raw(area, m_scale, FixedPoint.MoneyRounding.CITY_PAYS)
				var tax_parts: Array = mkt.compute_trade_tax(trade_raw, fl.owner_account_ref)
				if tax_parts.is_empty():
					Int128Math.clear_error()
					return {"ok": false, "error": "稅率試算失敗"}
				var tax_raw: int = int(tax_parts[0])
				market_qty_raw += mkt_chunk
				total_gross_raw += trade_raw
				total_tax_raw += tax_raw
				total_net_raw += trade_raw - tax_raw
				cur_stock += mkt_chunk
				rem_raw -= mkt_chunk
				continue
			if top_ord == null:
				break
		if top_ord == null:
			break
		var ord_d: Dictionary = top_ord as Dictionary
		var take_raw: int = mini(rem_raw, int(ord_d["remaining_qty_raw"]))
		if take_raw > 0:
			var dq: Dictionary = bo_book.quote_delivery(String(ord_d["order_id"]), take_raw, mkt, fl.owner_account_ref)
			if dq.is_empty():
				Int128Math.clear_error()
				return {"ok": false, "error": "急單試算失敗"}
			urgent_qty_raw += take_raw
			total_gross_raw += int(dq["gross_amount_raw"])
			total_tax_raw += int(dq["tax_amount_raw"])
			total_net_raw += int(dq["seller_net_cash_delta_raw"])
			rem_raw -= take_raw
		order_idx += 1

	Int128Math.clear_error()
	var held_cost_raw: int = fl.cargo_hold.total_cost_of(good_id)
	var cogs_est_raw: int = held_cost_raw if sell_qty_raw == held_raw else Int128Math.mul_div_floor(held_cost_raw, sell_qty_raw, held_raw)
	return {
		"ok": true,
		"qty_raw": sell_qty_raw,
		"urgent_qty_raw": urgent_qty_raw,
		"market_qty_raw": market_qty_raw,
		"gross_amount_raw": total_gross_raw,
		"tax_amount_raw": total_tax_raw,
		"net_cash_raw": total_net_raw,
		"cogs_est_raw": cogs_est_raw,
		"est_profit_raw": total_net_raw - cogs_est_raw,
	}


func preview_dispatch(fl: Fleet.FleetInstance, dest_port_id: String) -> Dictionary:
	if _world == null or fl == null:
		return {"ok": false, "error": "無效船隊"}
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return {"ok": false, "error": "船隊非停泊狀態"}
	var origin: String = String(fl.current_port_id)
	if origin == dest_port_id:
		return {"ok": false, "error": "起點與目的港相同"}
	Int128Math.clear_error()
	var r_res: Dictionary = _world.sea_chart().shortest_route(origin, dest_port_id)
	if not bool(r_res.get("ok", false)):
		return {"ok": false, "error": "無法規劃航線"}
	var route: Dictionary = r_res["route"]
	var eff_speed: PackedInt64Array = _world.fleet_effective_speed(fl)
	var min_voy_t: int = int(_world.config().get("min_voyage_ticks", 1))
	var vt_res: Dictionary = SeaChart.compute_voyage_ticks(route["total"], eff_speed, min_voy_t)
	if not bool(vt_res.get("ok", false)):
		return {"ok": false, "error": "航時試算失敗"}
	var voyage_ticks: int = int(vt_res["value"])
	var now_tick: int = _world.current_tick()
	var is_repairing: bool = fl.is_repairing(now_tick)
	var repair_rem_ticks: int = maxi(0, fl.repair_complete_tick - now_tick) if is_repairing else 0
	var requires_repair: bool = _world.fleet_requires_mandatory_repair(fl)
	var earliest_dep: int = fl.earliest_departure_tick(port_min_stay_ticks())
	var wait_ticks: int = maxi(0, earliest_dep - now_tick)

	var light_extra_ticks: int = 0
	var light_fee_raw: int = 0
	var hlm: HarborLighterage = _world.harbor_lighterage_manager()
	if hlm != null:
		var pen: Dictionary = hlm.estimate_arrival_penalty(
			fl.has_deep_draft_ship, fl.deep_draft_cargo_capacity, dest_port_id
		)
		light_extra_ticks = int(pen.get("extra_ticks", 0))
		light_fee_raw = int(pen.get("fee_raw", 0))

	var block_reason: String = ""
	if is_repairing:
		block_reason = "正在船塢維修，尚餘 %s" % format_ticks_duration(repair_rem_ticks)
	elif requires_repair:
		block_reason = "船體耐久低於 20% 紅線，須先修船才可出航"
	elif wait_ticks > 0:
		block_reason = "未滿最短停泊時間，尚餘 %s" % format_ticks_duration(wait_ticks)

	Int128Math.clear_error()
	return {
		"ok": true,
		"origin": origin,
		"destination": dest_port_id,
		"route": route,
		"node_path": route["node_path"],
		"total_distance_if": route["total"],
		"voyage_ticks": voyage_ticks,
		"wait_ticks": wait_ticks,
		"is_repairing": is_repairing,
		"repair_rem_ticks": repair_rem_ticks,
		"requires_mandatory_repair": requires_repair,
		"lighterage_extra_ticks": light_extra_ticks,
		"lighterage_fee_raw": light_fee_raw,
		"can_depart_now": block_reason.is_empty(),
		"block_reason": block_reason,
	}


func step_day() -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "世界尚未初始化"}
	var res: Dictionary = _world.advance_day()
	if not bool(res.get("ok", false)):
		_last_error = String(res.get("error", "推進失敗"))
		return res
	_on_day_finished(int(_world.current_day()), res.get("settlement", null))
	_poll_notices()
	return res


func format_pair_value(pair_v: Variant, decimals: int = DISPLAY_DECIMALS, suffix: String = "") -> String:
	if pair_v == null:
		return "-"
	if pair_v is Array and (pair_v as Array).is_empty():
		return "-"
	var txt: String = format_frac_decimal(pair_v, decimals)
	if txt == "-":
		return txt
	return txt + suffix


func _compose_fleet_ships_short(fl: Fleet.FleetInstance) -> String:
	var counts: Dictionary = {}
	var order: Array = []
	for sh_v in fl.ships:
		var stid: String = String((sh_v as Dictionary)["ship_type_id"])
		if not counts.has(stid):
			order.append(stid)
		counts[stid] = int(counts.get(stid, 0)) + 1
	var parts: PackedStringArray = []
	for stid_v in order:
		var stid: String = String(stid_v)
		parts.append("%s（%d）" % [ship_name_zh(stid), int(counts[stid])])
	return "、".join(parts)


func build_accounting_report_data() -> Dictionary:
	if _world == null or _ledger == null:
		return {}
	var acct_eng: Accounting = _world.accounting_engine()
	if acct_eng == null:
		return {}

	var ctx: Dictionary = _world.to_accounting_ctx()
	var m_scale: int = money_scale()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(ctx)

	var ship_type_names: Dictionary = {}
	for st_id_v in _ships_meta_by_id:
		var st_id: String = String(st_id_v)
		ship_type_names[st_id] = strip_ship_name_parens(String((_ships_meta_by_id[st_id] as Dictionary).get("name_zh_tw", st_id)))

	var fleet_mandate_roles: Dictionary = {}
	var tai: Variant = _built.get("trader_ai", null)
	if tai != null and (tai as Object).has_method("mandates_snapshot"):
		var m_snap: Dictionary = (tai as Object).call("mandates_snapshot")
		for fid_v in m_snap:
			var md: Variant = m_snap[fid_v]
			if md is Dictionary:
				fleet_mandate_roles[String(fid_v)] = String((md as Dictionary).get("role", "unassigned"))

	var summary: Dictionary = acct_eng.export_exact_summary(ctx, {
		"trader_archetypes": _trader_archetypes_by_id,
		"ship_type_names": ship_type_names,
		"fleet_mandate_roles": fleet_mandate_roles,
	})

	var pa_ref: Array = player_account_ref()
	var player_key: String = "%s:%s" % [String(pa_ref[0]), String(pa_ref[1])]
	var opening_cash_raw: int = _ledger.initial_balance_of(_player_account_idx) if _player_account_idx >= 0 else 0
	var ending_cash_raw: int = _ledger.balance_of(_player_account_idx) if _player_account_idx >= 0 else 0

	var cargo_inv_raw: int = 0
	var player_fleets: Array = all_player_fleets()
	for fl_v in player_fleets:
		var fl: Fleet.FleetInstance = fl_v
		cargo_inv_raw += fl.cargo_hold.total_ex_tax_inventory_value_raw()

	var wh_inv_raw: int = 0
	var city_ids: Array = all_city_ids_sorted()
	for cid_v in city_ids:
		var wh: Warehouse = _world.get_player_warehouse(String(cid_v), _player_id)
		if wh != null:
			wh_inv_raw += wh.total_accounting_inventory_value_raw()

	var p_cash_diff_raw: int = 0
	for cr_v in cash_recon.get("records", []):
		var cr: Dictionary = cr_v
		if String(cr.get("account_key", "")) == player_key:
			p_cash_diff_raw = int(cr.get("diff_raw", 0))
			break

	var p_fleet_diff_raw: int = 0
	for fr_v in fleet_recon.get("records", []):
		var fr: Dictionary = fr_v
		if String(fr.get("owner_key", "")) == player_key:
			p_fleet_diff_raw = int(fr.get("max_abs_diff_raw", 0))
			break

	var owner_bucket_obj: Accounting.PnLBucket = acct_eng.account_bucket_of(pa_ref)
	var owner_bucket_d: Dictionary = owner_bucket_obj.to_exact_dict(m_scale, true)
	var sum_bucket_obj: Accounting.PnLBucket = Accounting.PnLBucket.new()
	var player_rows: Array = []

	for fl_v in player_fleets:
		var fl: Fleet.FleetInstance = fl_v
		var fb: Accounting.PnLBucket = acct_eng.fleet_bucket_of(fl.fleet_id)
		sum_bucket_obj.add_from(fb)
		var st_zh: String = "在途航行"
		if fl.status == Fleet.STATUS_DOCKED:
			var p_str: String = node_name_zh(String(fl.current_port_id))
			st_zh = "停泊 %s（修船中）" % p_str if fl.is_repairing(_world.current_tick()) else "停泊 %s" % p_str
		player_rows.append({
			"row_kind": "active_fleet",
			"label": fl.fleet_id,
			"sublabel": "%s（%s）" % [_compose_fleet_ships_short(fl), st_zh],
			"has_activity": fb.has_any_activity(),
			"bucket": fb.to_exact_dict(m_scale, true),
		})

	var retired_b: Accounting.PnLBucket = acct_eng.retired_fleet_bucket_of(pa_ref)
	sum_bucket_obj.add_from(retired_b)
	player_rows.append({
		"row_kind": "retired_fleets",
		"label": "退役歸檔船隊合計",
		"sublabel": "已重組歸檔" if retired_b.has_any_activity() else "尚無重組歸檔",
		"has_activity": retired_b.has_any_activity(),
		"bucket": retired_b.to_exact_dict(m_scale, true),
	})

	var nf_b: Accounting.PnLBucket = acct_eng.owner_non_fleet_bucket_of(pa_ref)
	sum_bucket_obj.add_from(nf_b)
	player_rows.append({
		"row_kind": "non_fleet",
		"label": "商棧、造船與非船隊",
		"sublabel": "未歸屬單船隊之商務損益",
		"has_activity": nf_b.has_any_activity(),
		"bucket": nf_b.to_exact_dict(m_scale, true),
	})

	var total_vs_owner_diff_raw: int = maxi(
		maxi(
			absi(owner_bucket_obj.total_revenue_raw() - sum_bucket_obj.total_revenue_raw()),
			absi(owner_bucket_obj.cogs_raw - sum_bucket_obj.cogs_raw)
		),
		maxi(
			maxi(
				absi(owner_bucket_obj.total_opex_raw() - sum_bucket_obj.total_opex_raw()),
				absi(owner_bucket_obj.operating_net_profit_raw() - sum_bucket_obj.operating_net_profit_raw())
			),
			maxi(
				absi(owner_bucket_obj.total_capex_raw() - sum_bucket_obj.total_capex_raw()),
				absi(owner_bucket_obj.non_operating_expense_raw - sum_bucket_obj.non_operating_expense_raw)
			)
		)
	)

	var cl_by_city: Dictionary = summary.get("city_lord_by_city", {})
	var ct_by_city: Dictionary = summary.get("city_treasury_by_city", {})
	var cities_rows: Array = []
	var tot_cl_cash_raw: int = 0
	var tot_cl_min_raw: int = 0
	var has_cl_min: bool = false
	var tot_ws_rev: int = 0
	var tot_ws_cogs: int = 0
	var tot_ws_wages: int = 0
	var tot_ws_lr: int = 0
	var tot_ws_net: int = 0
	var tot_ws_capex: int = 0
	var tot_h_rent: int = 0
	var tot_h_lr: int = 0
	var tot_h_net: int = 0
	var tot_h_capex: int = 0
	var tot_cl_net: int = 0
	var tot_ct_lr: int = 0
	var tot_ct_tax: int = 0
	var tot_ct_cash: int = 0

	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var ps: Dictionary = get_port_summary(cid)
		var clr: Dictionary = cl_by_city.get(cid, {})
		var ctr: Dictionary = ct_by_city.get(cid, {})
		var ws_div: Dictionary = clr.get("workshop_div", {})
		var h_div: Dictionary = clr.get("housing_div", {})
		var cl_cash: int = int(clr.get("cash_end_raw", 0))
		var cl_min: int = int(clr.get("min_cash_raw", 0))
		if not has_cl_min or cl_min < tot_cl_min_raw:
			tot_cl_min_raw = cl_min
			has_cl_min = true

		var ws_rev: int = int(ws_div.get("total_revenue_raw", 0))
		var ws_cogs: int = int(ws_div.get("cogs_raw", 0))
		var ws_wages: int = int(ws_div.get("workshop_wages_raw", 0))
		var ws_lr: int = int(ws_div.get("land_rent_raw", 0))
		var ws_net: int = int(ws_div.get("operating_net_profit_raw", 0))
		var ws_capex: int = int(ws_div.get("capex_workshop_raw", ws_div.get("total_capex_raw", 0)))

		var h_rent: int = int(h_div.get("rent_income_raw", 0))
		var h_lr: int = int(h_div.get("land_rent_raw", 0))
		var h_net: int = int(h_div.get("operating_net_profit_raw", 0))
		var h_capex: int = int(h_div.get("capex_housing_raw", h_div.get("total_capex_raw", 0)))

		var cl_combined: int = ws_net + h_net
		var ct_lr: int = int(ctr.get("land_rent_income_raw", 0))
		var ct_tax: int = int(ctr.get("trade_tax_income_raw", 0))
		var ct_cash: int = int(ctr.get("cash_end_raw", 0))

		tot_cl_cash_raw += cl_cash
		tot_ws_rev += ws_rev
		tot_ws_cogs += ws_cogs
		tot_ws_wages += ws_wages
		tot_ws_lr += ws_lr
		tot_ws_net += ws_net
		tot_ws_capex += ws_capex
		tot_h_rent += h_rent
		tot_h_lr += h_lr
		tot_h_net += h_net
		tot_h_capex += h_capex
		tot_cl_net += cl_combined
		tot_ct_lr += ct_lr
		tot_ct_tax += ct_tax
		tot_ct_cash += ct_cash

		cities_rows.append({
			"city_id": cid,
			"name_zh": String(ps.get("name_zh", cid)),
			"tier": int(ps.get("tier", 1)),
			"tier_label": String(ps.get("tier_label", "商港")),
			"total_buildings": int(ps.get("housing_count", 0)) + int(ps.get("workshop_count", 0)),
			"population": int(ps.get("population", 0)),
			"cl_cash_end_raw": cl_cash,
			"cl_min_cash_raw": cl_min,
			"ws_rev_raw": ws_rev,
			"ws_cogs_raw": ws_cogs,
			"ws_wages_raw": ws_wages,
			"ws_lr_raw": ws_lr,
			"ws_net_raw": ws_net,
			"ws_capex_raw": ws_capex,
			"h_rent_raw": h_rent,
			"h_lr_raw": h_lr,
			"h_net_raw": h_net,
			"h_capex_raw": h_capex,
			"cl_combined_net_raw": cl_combined,
			"ct_land_rent_raw": ct_lr,
			"ct_trade_tax_raw": ct_tax,
			"ct_cash_end_raw": ct_cash,
		})

	var cities_totals: Dictionary = {
		"city_count": cities_rows.size(),
		"cl_cash_end_raw": tot_cl_cash_raw,
		"cl_min_cash_raw": tot_cl_min_raw,
		"ws_rev_raw": tot_ws_rev,
		"ws_cogs_raw": tot_ws_cogs,
		"ws_wages_raw": tot_ws_wages,
		"ws_lr_raw": tot_ws_lr,
		"ws_net_raw": tot_ws_net,
		"ws_capex_raw": tot_ws_capex,
		"h_rent_raw": tot_h_rent,
		"h_lr_raw": tot_h_lr,
		"h_net_raw": tot_h_net,
		"h_capex_raw": tot_h_capex,
		"cl_combined_net_raw": tot_cl_net,
		"ct_land_rent_raw": tot_ct_lr,
		"ct_trade_tax_raw": tot_ct_tax,
		"ct_cash_end_raw": tot_ct_cash,
	}

	var fleet_cnt_by_trader: Dictionary = {}
	var ship_cnt_by_trader: Dictionary = {}
	var fleet_cnt_by_arch: Dictionary = {}
	var ship_cnt_by_arch: Dictionary = {}
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for fl_v in _world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) != trader_type:
			continue
		var tid: String = String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])
		fleet_cnt_by_trader[tid] = int(fleet_cnt_by_trader.get(tid, 0)) + 1
		ship_cnt_by_trader[tid] = int(ship_cnt_by_trader.get(tid, 0)) + fl.ships.size()
		var ak: String = String(_trader_archetypes_by_id.get(tid, "trunk_merchant"))
		fleet_cnt_by_arch[ak] = int(fleet_cnt_by_arch.get(ak, 0)) + 1
		ship_cnt_by_arch[ak] = int(ship_cnt_by_arch.get(ak, 0)) + fl.ships.size()

	var trader_cnt_by_arch: Dictionary = {}
	var trader_rankings: Array = []
	for idx_v in _ledger.sorted_indices():
		var idx: int = int(idx_v)
		if _ledger.account_type_of(idx) != Ledger.AccountType.TRADER:
			continue
		var tid: String = _ledger.account_entity_of(idx)
		var ak: String = String(_trader_archetypes_by_id.get(tid, "trunk_merchant"))
		trader_cnt_by_arch[ak] = int(trader_cnt_by_arch.get(ak, 0)) + 1
		var tb_d: Dictionary = acct_eng.account_bucket_of([trader_type, tid]).to_exact_dict(m_scale)
		trader_rankings.append({
			"trader_id": tid,
			"display_name": trader_short_name(tid),
			"full_display_name": format_trader_display_name(tid, true),
			"archetype": ak,
			"archetype_label": trader_archetype_label(tid),
			"cash_end_raw": _ledger.balance_of(idx),
			"fleet_count": int(fleet_cnt_by_trader.get(tid, 0)),
			"ship_count": int(ship_cnt_by_trader.get(tid, 0)),
			"bucket": tb_d,
		})

	trader_rankings.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var na: int = int((a["bucket"] as Dictionary).get("operating_net_profit_raw", 0))
		var nb: int = int((b["bucket"] as Dictionary).get("operating_net_profit_raw", 0))
		if na != nb:
			return na > nb
		var ca: int = int(a["cash_end_raw"])
		var cb: int = int(b["cash_end_raw"])
		if ca != cb:
			return ca > cb
		return String(a["trader_id"]) < String(b["trader_id"]))

	var traders_by_arch: Dictionary = summary.get("traders_by_archetype", {})
	var archetype_rows: Array = []
	for ak_v in TraderAdvisor.ALL_ARCHETYPES:
		var ak_s: String = String(ak_v)
		if not traders_by_arch.has(ak_s) and int(trader_cnt_by_arch.get(ak_s, 0)) == 0:
			continue
		var lbl_s: String = "幹線大賈"
		if ak_s == TraderAdvisor.ARCHETYPE_REGIONAL_STAPLE:
			lbl_s = "近洋糧商"
		elif ak_s == TraderAdvisor.ARCHETYPE_VENTURE_ARBITRAGEUR:
			lbl_s = "遠洋套利"
		archetype_rows.append({
			"archetype": ak_s,
			"label": lbl_s,
			"trader_count": int(trader_cnt_by_arch.get(ak_s, 0)),
			"fleet_count": int(fleet_cnt_by_arch.get(ak_s, 0)),
			"ship_count": int(ship_cnt_by_arch.get(ak_s, 0)),
			"bucket": traders_by_arch.get(ak_s, Accounting.PnLBucket.new().to_exact_dict(m_scale)),
		})

	var player_net_raw: int = owner_bucket_obj.operating_net_profit_raw()
	var p_rank: int = 1
	for tr_v in trader_rankings:
		var tr_d: Dictionary = tr_v
		var t_net: int = int((tr_d["bucket"] as Dictionary).get("operating_net_profit_raw", 0))
		if t_net > player_net_raw:
			p_rank += 1

	var player_ship_count: int = 0
	var player_total_cap_bf: Array = BigFrac.zero()
	for fl_v2 in player_fleets:
		var fl2: Fleet.FleetInstance = fl_v2
		player_ship_count += fl2.ships.size()
		player_total_cap_bf = BigFrac.add(player_total_cap_bf, BigFrac.from_int_frac(fl2.total_cargo_capacity))
	var player_wh_count: int = 0
	var player_housing_count: int = 0
	var player_workshop_count: int = 0
	for cid_v2 in city_ids:
		var cid2: String = String(cid_v2)
		if _world.get_player_warehouse(cid2, _player_id) != null:
			player_wh_count += 1
		var csim2: SingleCitySimulation = _world.get_city(cid2)
		if csim2 != null:
			for hb_v in csim2.housing_buildings():
				var hb: SingleCitySimulation.HousingBuildingSpec = hb_v
				if _is_player_owner_acct(hb.owner_account):
					player_housing_count += 1
			for ws_v in csim2.workshops():
				var ws: SingleCitySimulation.WorkshopState = ws_v
				if _is_player_owner_acct(ws.owner_account):
					player_workshop_count += 1
	var prestige_lbl: String = String(get_player_prestige_ui_data().get("display_label", "初涉海貿"))
	var p_wealth_raw: int = ending_cash_raw + cargo_inv_raw + wh_inv_raw
	var p_liquid_raw: int = p_wealth_raw
	var p_cip_raw: int = 0
	var p_fixed_raw: int = 0
	var rank_snap: Dictionary = build_merchant_ranking_data(MERCHANT_PERIOD_ALL, MERCHANT_SORT_WEALTH)
	for rr_v in (rank_snap.get("rows", []) as Array):
		if rr_v is Dictionary and bool((rr_v as Dictionary).get("is_player", false)):
			var prd: Dictionary = rr_v as Dictionary
			p_wealth_raw = int(prd.get("wealth_raw", p_wealth_raw))
			p_liquid_raw = int(prd.get("wealth_liquid_raw", p_liquid_raw))
			p_cip_raw = int(prd.get("wealth_cip_raw", 0))
			p_fixed_raw = int(prd.get("wealth_fixed_raw", 0))
			break
	if _world.accounting_engine() != null:
		var nw_auth: Dictionary = _world.accounting_engine().compute_account_net_worth_snapshot(_world, player_account_ref())
		if not nw_auth.is_empty():
			var auth_total: int = int(nw_auth.get("total_net_worth_raw", p_wealth_raw))
			p_wealth_raw = auth_total
			p_liquid_raw = int(nw_auth.get("cash_raw", 0)) + int(nw_auth.get("cargo_inv_raw", 0)) + int(nw_auth.get("warehouse_inv_raw", 0))
			p_cip_raw = int(nw_auth.get("shipbuild_prepaid_raw", 0)) + int(nw_auth.get("construction_cip_raw", 0))
			p_fixed_raw = auth_total - p_liquid_raw - p_cip_raw

	return {
		"redlines": {
			"cash_max_diff_raw": int(cash_recon.get("max_abs_diff_raw", 0)),
			"fleet_max_diff_raw": int(fleet_recon.get("max_abs_diff_raw", 0)),
			"lord_div_max_diff_raw": int(lord_recon.get("max_abs_diff_raw", 0)),
		},
		"player_ledger": {
			"opening_cash_raw": opening_cash_raw,
			"ending_cash_raw": ending_cash_raw,
			"cargo_inventory_raw": cargo_inv_raw,
			"warehouse_inventory_raw": wh_inv_raw,
			"total_inventory_raw": cargo_inv_raw + wh_inv_raw,
			"wealth_raw": p_wealth_raw,
			"wealth_liquid_raw": p_liquid_raw,
			"wealth_cip_raw": p_cip_raw,
			"wealth_fixed_raw": p_fixed_raw,
			"fleet_count": player_fleets.size(),
			"ship_count": player_ship_count,
			"total_cargo_cap_int": BigFrac.floor_int(player_total_cap_bf),
			"warehouse_count": player_wh_count,
			"housing_count": player_housing_count,
			"workshop_count": player_workshop_count,
			"prestige_label": prestige_lbl,
			"owner_bucket": owner_bucket_d,
			"cash_recon_diff_raw": p_cash_diff_raw,
			"fleet_recon_diff_raw": p_fleet_diff_raw,
			"rows": player_rows,
			"total_row_bucket": sum_bucket_obj.to_exact_dict(m_scale, true),
			"total_vs_owner_diff_raw": total_vs_owner_diff_raw,
		},
		"cities_rows": cities_rows,
		"cities_totals": cities_totals,
		"macro_benchmarks": {
			"three_track": summary.get("three_track_benchmarks", {}),
			"archetype_rows": archetype_rows,
			"traders_total": summary.get("traders_total", {}),
			"total_traders": trader_rankings.size(),
			"total_trader_fleets": int(fleet_cnt_by_arch.get(TraderAdvisor.ARCHETYPE_REGIONAL_STAPLE, 0)) + int(fleet_cnt_by_arch.get(TraderAdvisor.ARCHETYPE_TRUNK_MERCHANT, 0)) + int(fleet_cnt_by_arch.get(TraderAdvisor.ARCHETYPE_VENTURE_ARBITRAGEUR, 0)),
			"total_trader_ships": int(ship_cnt_by_arch.get(TraderAdvisor.ARCHETYPE_REGIONAL_STAPLE, 0)) + int(ship_cnt_by_arch.get(TraderAdvisor.ARCHETYPE_TRUNK_MERCHANT, 0)) + int(ship_cnt_by_arch.get(TraderAdvisor.ARCHETYPE_VENTURE_ARBITRAGEUR, 0)),
			"trader_rankings": trader_rankings,
			"player_rank_info": {
				"rank": p_rank,
				"out_of": trader_rankings.size() + 1,
				"ending_cash_raw": ending_cash_raw,
				"operating_net_profit_raw": player_net_raw,
			},
		},
	}


const HUD_SILVER_DECIMALS: int = 2
const HUD_PCT_DECIMALS: int = 1
const HULL_GREEN_NUM: int = 6
const HULL_AMBER_NUM: int = 2
const HULL_ZONE_DEN: int = 10
const ZH_FLEET_NUMERALS: PackedStringArray = [
	"零", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十",
]


func format_hud_datetime() -> String:
	if _world == null:
		return "嘉靖元年 正月初一（立春）· 第1日 00:00"
	var tick: int = _world.current_tick()
	var tpd: int = maxi(1, int(_defaults.get("ticks_per_day", 24)))
	var dpy: int = maxi(1, int(_defaults.get("days_per_year", 360)))
	var dpm: int = maxi(1, int(_defaults.get("days_per_month", 30)))
	var dpst: int = maxi(1, int(_defaults.get("days_per_solar_term", 15)))
	var start_yr: int = int(_defaults.get("start_era_year", 1))
	var era_name: String = String(_defaults.get("start_era_name", "嘉靖"))

	var day_zero: int = maxi(0, int(_world.current_day()))
	var tick_in_day: int = maxi(0, tick) % tpd
	var year_num: int = start_yr + day_zero / dpy
	var day_of_year: int = day_zero % dpy
	var month_idx: int = (day_of_year / dpm) % MONTH_NAMES.size()
	var day_idx: int = (day_of_year % dpm) % DAY_NAMES.size()
	var term_idx: int = (day_of_year / dpst) % SOLAR_TERMS.size()
	var yr_str: String = "元" if year_num == 1 else str(year_num)
	return "%s%s年 %s%s（%s）· 第%d日 %02d:00" % [
		era_name,
		yr_str,
		MONTH_NAMES[month_idx],
		DAY_NAMES[day_idx],
		SOLAR_TERMS[term_idx],
		day_zero + 1,
		tick_in_day,
	]


func format_era_date_short() -> String:
	if _world == null:
		return "嘉靖元年正月初一"
	var tick: int = _world.current_tick()
	var tpd: int = maxi(1, int(_defaults.get("ticks_per_day", 24)))
	var dpy: int = maxi(1, int(_defaults.get("days_per_year", 360)))
	var dpm: int = maxi(1, int(_defaults.get("days_per_month", 30)))
	var start_yr: int = int(_defaults.get("start_era_year", 1))
	var era_name: String = String(_defaults.get("start_era_name", "嘉靖"))
	var day_zero: int = maxi(0, tick) / tpd
	var year_num: int = start_yr + day_zero / dpy
	var day_of_year: int = day_zero % dpy
	var month_idx: int = (day_of_year / dpm) % MONTH_NAMES.size()
	var day_idx: int = (day_of_year % dpm) % DAY_NAMES.size()
	var yr_str: String = "元" if year_num == 1 else str(year_num)
	return "%s%s年%s%s" % [era_name, yr_str, MONTH_NAMES[month_idx], DAY_NAMES[day_idx]]


func format_player_silver_2dp() -> String:
	if _world == null or _ledger == null or _player_account_idx < 0:
		return "0.00 兩"
	return format_money_raw(player_silver_raw(), HUD_SILVER_DECIMALS) + " 兩"


func fleet_default_display_name(fl: Fleet.FleetInstance) -> String:
	if fl == null:
		return "未知船隊"
	var fid: String = fl.fleet_id
	if fid.begins_with("player_fleet_"):
		var suf: String = fid.substr("player_fleet_".length())
		if suf.is_valid_int():
			var num: int = int(suf)
			if num >= 1 and num < ZH_FLEET_NUMERALS.size():
				return "第%s船隊" % ZH_FLEET_NUMERALS[num]
			return "第%d船隊" % num
	if fl.owner_account_ref is Array and (fl.owner_account_ref as Array).size() >= 2:
		var owner_t: String = String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS])
		var owner_e: String = String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])
		if owner_t == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
			return "%s商隊" % trader_short_name(owner_e)
	return fid


func fleet_custom_name(fleet_id: String) -> String:
	return String(_fleet_custom_names.get(fleet_id, "")).strip_edges()


func set_fleet_custom_name(fleet_id: String, raw_name: String) -> String:
	var fid: String = fleet_id.strip_edges()
	if fid.is_empty():
		return ""
	var cleaned: String = raw_name.strip_edges()
	if cleaned.length() > FLEET_CUSTOM_NAME_MAX_CHARS:
		cleaned = cleaned.substr(0, FLEET_CUSTOM_NAME_MAX_CHARS)
	if cleaned.is_empty():
		_fleet_custom_names.erase(fid)
		return ""
	_fleet_custom_names[fid] = cleaned
	return cleaned


func fleet_display_name(fl: Fleet.FleetInstance) -> String:
	if fl == null:
		return "未知船隊"
	var custom: String = fleet_custom_name(fl.fleet_id)
	if not custom.is_empty():
		return custom
	return fleet_default_display_name(fl)


func fleet_dock_stay_state(fl: Fleet.FleetInstance) -> Dictionary:
	if fl == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null or _world == null:
		return {"state_key": "ready", "label": "", "status_text": "", "tooltip": "", "remaining_hours": 0}
	var now_t: int = _world.current_tick()
	if fl.is_repairing(now_t):
		var rep_h: int = maxi(1, fl.repair_complete_tick - now_t)
		var rep_dur: String = ("%d 日" % (rep_h / 24)) if (rep_h >= 24 and rep_h % 24 == 0) else ("%d 小時" % rep_h)
		return {
			"state_key": "repair",
			"label": "船塢修繕",
			"status_text": "船塢修繕（尚餘 %d 小時）" % rep_h,
			"tooltip": "船塢修繕船體中，預計 %s 後出塢" % rep_dur,
			"remaining_hours": rep_h,
		}
	var min_stay: int = port_min_stay_ticks()
	var earliest_t: int = fl.earliest_departure_tick(min_stay)
	if now_t < earliest_t:
		var rem_h: int = maxi(1, earliest_t - now_t)
		var pid: String = String(fl.current_port_id)
		var is_shallow_port: bool = city_harbor_depth(pid) == "shallow"
		var is_lighterage: bool = (
			is_shallow_port
			and fl.has_deep_draft_ship
			and fl.min_depart_tick_floor > fl.arrived_tick + min_stay
			and now_t < fl.min_depart_tick_floor
		)
		if is_lighterage:
			return {
				"state_key": "lighterage",
				"label": "駁船轉運",
				"status_text": "駁船轉運（尚餘 %d 小時）" % rem_h,
				"tooltip": "深船淺港駁船轉運中，預計 %d 小時後完成裝卸" % rem_h,
				"remaining_hours": rem_h,
			}
		return {
			"state_key": "loading",
			"label": "靠港裝卸",
			"status_text": "靠港裝卸（尚餘 %d 小時）" % rem_h,
			"tooltip": "碼頭裝卸補給中，預計 %d 小時後拔錨續航" % rem_h,
			"remaining_hours": rem_h,
		}
	return {"state_key": "ready", "label": "", "status_text": "", "tooltip": "可隨時拔錨出航", "remaining_hours": 0}


func fleet_overall_hull_big(fl: Fleet.FleetInstance) -> Array:
	if fl == null or fl.ships.is_empty():
		return BigFrac.one()
	var cur_sum: int = 0
	var max_sum: int = 0
	for sh_v in fl.ships:
		var sh: Dictionary = sh_v
		cur_sum += int(sh.get("current_hull_raw", 0))
		max_sum += int(sh.get("max_hull_raw", 0))
	if max_sum <= 0:
		return BigFrac.one()
	return BigFrac.make_ints(cur_sum, max_sum)


func fleet_hull_zone(hull_bf: Array) -> String:
	var green_min: Array = BigFrac.make_ints(HULL_GREEN_NUM, HULL_ZONE_DEN)
	var amber_min: Array = BigFrac.make_ints(HULL_AMBER_NUM, HULL_ZONE_DEN)
	if BigFrac.cmp(hull_bf, green_min) > 0:
		return "green"
	if BigFrac.cmp(hull_bf, amber_min) > 0:
		return "amber"
	return "red"


const CHINESE_TIERS: PackedStringArray = [
	"", "一階", "二階", "三階", "四階", "五階", "六階", "七階", "八階", "九階", "十階",
]


func format_chinese_tier(level: int) -> String:
	if level >= 1 and level < CHINESE_TIERS.size():
		return CHINESE_TIERS[level]
	return "第%d階" % maxi(1, level)


func format_speed_per_day(speed_if: PackedInt64Array) -> String:
	var tpd: int = maxi(1, int(_world.config().get("ticks_per_day", 24))) if _world != null else 24
	var bf: Array = BigFrac.mul(BigFrac.from_int_frac(speed_if), BigFrac.from_int(tpd))
	return "日航 %s 格" % _format_trimmed_big_frac(bf, 1)


func fleet_status_badge(fl: Fleet.FleetInstance) -> Dictionary:
	if fl == null:
		return {"kind": "docked", "seal": "泊", "label": "停泊", "color_key": "bronze_gold", "icon_key": "UI_Icon_Fleet_Docked"}
	# 嚴格優先序：1. 海戰（預留）> 2. 整修中 > 3. 危船警戒 > 4. 自動航線 > 5. 航行 / 停泊
	if fl.in_combat:
		return {"kind": "combat", "seal": "戰", "label": "海戰", "color_key": "vermilion_red", "icon_key": "UI_Icon_Fleet_Combat"}
	if _world != null and fl.status == Fleet.STATUS_DOCKED and fl.is_repairing(_world.current_tick()):
		return {"kind": "repairing", "seal": "修", "label": "整修", "color_key": "bronze_gold", "icon_key": "UI_Icon_Fleet_Repairing"}
	if fleet_hull_zone(fleet_overall_hull_big(fl)) == "red":
		return {"kind": "damaged", "seal": "危", "label": "危船", "color_key": "vermilion_red", "icon_key": "UI_Icon_Fleet_Damaged"}
	var ar_ctrl: AutoRoute.RouteController = _world.get_player_auto_route(fl.fleet_id) if _world != null else null
	if ar_ctrl != null and ar_ctrl.enabled():
		return {"kind": "auto", "seal": "自", "label": "自動", "color_key": "profit_green", "icon_key": "UI_Icon_Fleet_AutoRoute"}
	if fl.status == Fleet.STATUS_SAILING:
		return {"kind": "sailing", "seal": "航", "label": "航行", "color_key": "bronze_gold", "icon_key": "UI_Icon_Fleet_Sailing"}
	return {"kind": "docked", "seal": "泊", "label": "停泊", "color_key": "secondary_ink", "icon_key": "UI_Icon_Fleet_Docked"}


func fleet_remaining_voyage_ticks(fl: Fleet.FleetInstance) -> int:
	if _world == null or fl == null or fl.status != Fleet.STATUS_SAILING or not (fl.voyage is Dictionary):
		return 0
	var voy: Dictionary = fl.voyage as Dictionary
	var rem_total: PackedInt64Array = voy.get("remaining_total", IntFrac.zero())
	if IntFrac.sign(rem_total) <= 0:
		return 0
	var eff_spd: PackedInt64Array = _world.fleet_effective_speed(fl)
	if not IntFrac.is_valid(eff_spd) or IntFrac.sign(eff_spd) <= 0:
		return int(voy.get("eta", 0))
	var min_vt: int = int(_world.config().get("min_voyage_ticks", 1))
	var eta_r: Dictionary = SeaChart.compute_voyage_ticks(rem_total, eff_spd, maxi(1, min_vt))
	if bool(eta_r.get("ok", false)):
		return int(eta_r["value"])
	return int(voy.get("eta", 0))


func _economy_hull_rules() -> Dictionary:
	var rules: Dictionary = _bundle.get("economy_rules", {})
	return rules.get("hull_wear_repair", {})


func is_fleet_auto_route_running(fleet_id: String) -> bool:
	if _world == null or fleet_id.is_empty():
		return false
	var ar_v: Variant = _world.get_player_auto_route(fleet_id)
	if ar_v == null:
		return false
	var ctrl: AutoRoute.RouteController = ar_v as AutoRoute.RouteController
	return ctrl != null and ctrl.enabled()


func fleet_repair_action_spec(fl: Fleet.FleetInstance) -> Dictionary:
	if _world == null or fl == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return {
			"mode": "not_docked",
			"visible": false,
			"enabled": false,
			"is_danger": false,
			"label": "",
			"cost_raw": 0,
			"remaining_ticks": 0,
			"target_ratio": null,
			"auto_route_running": false,
			"tooltip_text": "",
		}
	var cur_tick: int = _world.current_tick()
	if fl.is_repairing(cur_tick):
		var rem_ticks: int = maxi(1, fl.repair_complete_tick - cur_tick)
		return {
			"mode": "repairing",
			"visible": true,
			"enabled": false,
			"is_danger": false,
			"label": "維修中 (剩 %dh)" % rem_ticks,
			"cost_raw": 0,
			"remaining_ticks": rem_ticks,
			"target_ratio": null,
			"auto_route_running": false,
			"tooltip_text": "船隊正在船塢維修中，尚餘 %d 小時" % rem_ticks,
		}
	if is_fleet_auto_route_running(fl.fleet_id):
		return {
			"mode": "auto_route_running",
			"visible": true,
			"enabled": false,
			"is_danger": false,
			"label": "巡航中",
			"cost_raw": 0,
			"remaining_ticks": 0,
			"target_ratio": null,
			"auto_route_running": true,
			"tooltip_text": "自動貿易運行中，請先暫停後手動整補",
		}

	var rq: Dictionary = _world.quote_fleet_repair(fl.fleet_id)
	if not bool(rq.get("ok", false)):
		return {
			"mode": "full",
			"visible": true,
			"enabled": false,
			"is_danger": false,
			"label": "滿耐久",
			"cost_raw": 0,
			"remaining_ticks": 0,
			"target_ratio": null,
		}
	var q_full: Dictionary = rq["quote"]
	var repaired_cnt: int = int(q_full.get("repaired_ship_count", 0))
	if repaired_cnt <= 0:
		return {
			"mode": "full",
			"visible": true,
			"enabled": false,
			"is_danger": false,
			"label": "滿耐久",
			"cost_raw": 0,
			"remaining_ticks": 0,
			"target_ratio": null,
		}

	var full_cost_raw: int = int(q_full.get("total_cost", 0))
	var cash_raw: int = player_silver_raw()
	var hull_rules: Dictionary = _economy_hull_rules()
	var allow_overdraft: bool = bool(hull_rules.get("allow_manual_negative_repair_overdraft", false))
	if allow_overdraft or cash_raw >= full_cost_raw:
		return {
			"mode": "routine",
			"visible": true,
			"enabled": true,
			"is_danger": false,
			"label": "修滿（%s 兩）" % format_money_raw(full_cost_raw, HUD_SILVER_DECIMALS),
			"cost_raw": full_cost_raw,
			"remaining_ticks": int(q_full.get("fleet_repair_ticks", 0)),
			"target_ratio": null,
		}

	if _world.fleet_requires_mandatory_repair(fl):
		var em_ratio: Variant = hull_rules.get("emergency_repair_target_ratio", null)
		var em_q: Dictionary = _world.quote_fleet_repair(fl.fleet_id, em_ratio)
		if bool(em_q.get("ok", false)):
			var em_cost_raw: int = int((em_q["quote"] as Dictionary).get("total_cost", 0))
			if cash_raw >= em_cost_raw:
				return {
					"mode": "cash_red_40",
					"visible": true,
					"enabled": true,
					"is_danger": false,
					"label": "修至40%%（%s 兩）" % format_money_raw(em_cost_raw, HUD_SILVER_DECIMALS),
					"cost_raw": em_cost_raw,
					"remaining_ticks": int((em_q["quote"] as Dictionary).get("fleet_repair_ticks", 0)),
					"target_ratio": em_ratio,
				}
			return {
				"mode": "emergency",
				"visible": true,
				"enabled": true,
				"is_danger": true,
				"label": "緊急賒修（%s 兩）" % format_money_raw(em_cost_raw, HUD_SILVER_DECIMALS),
				"cost_raw": em_cost_raw,
				"remaining_ticks": int((em_q["quote"] as Dictionary).get("fleet_repair_ticks", 0)),
				"target_ratio": em_ratio,
			}

	return {
		"mode": "insufficient_funds",
		"visible": true,
		"enabled": false,
		"is_danger": false,
		"label": "銀兩不足（%s 兩）" % format_money_raw(full_cost_raw, HUD_SILVER_DECIMALS),
		"cost_raw": full_cost_raw,
		"remaining_ticks": 0,
		"target_ratio": null,
	}


func execute_fleet_sidebar_repair(fleet_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return {"ok": false, "error": "找不到指定船隊"}
	var spec: Dictionary = fleet_repair_action_spec(fl)
	var mode: String = String(spec.get("mode", "not_docked"))
	if mode == "routine":
		return _world.player_repair_fleet(fleet_id)
	if mode == "cash_red_40":
		return _world.player_repair_fleet(fleet_id, spec.get("target_ratio", null))
	if mode == "emergency":
		return _world.player_emergency_repair_fleet(fleet_id)
	if mode == "auto_route_running":
		return {"ok": false, "error": "自動貿易運行中，請先暫停後手動整補", "message": "自動貿易運行中，請先暫停後手動整補"}
	return {"ok": false, "error": String(spec.get("label", "目前不可修船"))}


func _fleet_crew_summary(fl: Fleet.FleetInstance) -> Dictionary:
	var cur_c: int = 0
	var max_c: int = 0
	var min_c: int = 0
	var tot_cannons: int = 0
	var tot_det_bf: Array = BigFrac.zero()
	for sh_v in fl.ships:
		var sh: Dictionary = sh_v
		var st: Dictionary = sh.get("ship_type", _ships_meta_by_id.get(String(sh.get("ship_type_id", "")), {}))
		cur_c += int(sh.get("crew_count", 0))
		max_c += int(st.get("max_crew", 0))
		min_c += int(st.get("min_crew", 0))
		tot_cannons += int(st.get("cannons", 0))
		var det_v: Variant = st.get("deterrence_rating", IntFrac.zero())
		tot_det_bf = BigFrac.add(tot_det_bf, BigFrac.from_int_frac(det_v as PackedInt64Array))
	var ship_cnt: int = maxi(1, fl.ships.size())
	var avg_cannons_bf: Array = BigFrac.make_ints(tot_cannons, ship_cnt)
	return {
		"cur_crew": cur_c,
		"max_crew": max_c,
		"min_crew": min_c,
		"total_cannons": tot_cannons,
		"avg_cannons_bf": avg_cannons_bf,
		"total_deterrence_bf": tot_det_bf,
	}


func build_fleet_sidebar_card_data(fl: Fleet.FleetInstance) -> Dictionary:
	var hull_bf: Array = fleet_overall_hull_big(fl)
	var zone: String = fleet_hull_zone(hull_bf)
	var badge: Dictionary = fleet_status_badge(fl)
	var used_bf: Array = fleet_used_cargo_space_big(fl)
	var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
	var fill_bf: Array = BigFrac.div(used_bf, cap_bf) if BigFrac.sign_of(cap_bf) > 0 else BigFrac.zero()
	var crew_sum: Dictionary = _fleet_crew_summary(fl)

	var loc_text: String = "在途"
	var cooldown_status_text: String = ""
	var cooldown_tooltip: String = ""
	var cooldown_state_key: String = "ready"
	var rem_ticks: int = 0
	if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
		loc_text = node_name_zh(String(fl.current_port_id))
		var dst: Dictionary = fleet_dock_stay_state(fl)
		cooldown_state_key = String(dst.get("state_key", "ready"))
		cooldown_tooltip = String(dst.get("tooltip", ""))
		if cooldown_state_key != "ready":
			cooldown_status_text = String(dst.get("status_text", ""))
			loc_text = "%s　%s" % [loc_text, cooldown_status_text]
	elif fl.voyage is Dictionary:
		var voy: Dictionary = fl.voyage as Dictionary
		var route: Dictionary = voy.get("route", {})
		var dest_id: String = String(route.get("destination", ""))
		rem_ticks = fleet_remaining_voyage_ticks(fl)
		loc_text = "航往 %s（剩 %s）" % [node_name_zh(dest_id), format_ticks_duration(rem_ticks)]

	return {
		"fleet_id": fl.fleet_id,
		"display_name": fleet_display_name(fl),
		"status": fl.status,
		"current_port_id": String(fl.current_port_id) if (fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null) else "",
		"badge": badge,
		"location_text": loc_text,
		"cooldown_status_text": cooldown_status_text,
		"cooldown_tooltip": cooldown_tooltip,
		"cooldown_state_key": cooldown_state_key,
		"remaining_voyage_ticks": rem_ticks,
		"ship_count": fl.ships.size(),
		"hull_bf": hull_bf,
		"hull_pct_text": _format_hull_pct(hull_bf),
		"hull_zone": zone,
		"cargo_used_bf": used_bf,
		"cargo_cap_bf": cap_bf,
		"cargo_used_int": BigFrac.ceil_int(used_bf),
		"cargo_cap_int": BigFrac.floor_int(cap_bf),
		"cargo_used_exact_text": format_frac_decimal(used_bf, 2),
		"cargo_fill_bf": fill_bf,
		"cargo_fill_text": format_frac_pct(fill_bf, 0),
		"cur_crew": int(crew_sum["cur_crew"]),
		"max_crew": int(crew_sum["max_crew"]),
		"armory_pts": fl.armory_pts,
		"armory_cap": fl.armory_pts_cap,
		"in_combat": fl.in_combat,
		"battle_id": battle_id_for_player_fleet(fl.fleet_id) if fl.in_combat else "",
	}


func build_fleet_status_detail(fl: Fleet.FleetInstance) -> Dictionary:
	if _world == null or fl == null:
		return {}
	var card: Dictionary = build_fleet_sidebar_card_data(fl)
	var crew_sum: Dictionary = _fleet_crew_summary(fl)
	var m_scale: int = money_scale()
	var qs: int = qty_scale()
	var eff_spd: PackedInt64Array = _world.fleet_effective_speed(fl)
	var repair_spec: Dictionary = fleet_repair_action_spec(fl)

	var ship_rows: Array = []
	for sh_v in fl.ships:
		var sh: Dictionary = sh_v
		var stid: String = String(sh.get("ship_type_id", ""))
		var st: Dictionary = sh.get("ship_type", _ships_meta_by_id.get(stid, {}))
		var sh_hull: PackedInt64Array = sh.get("hull_ratio", IntFrac.one())
		var sh_hull_bf: Array = BigFrac.from_int_frac(sh_hull)
		var sh_hull_pct_int: int = clampi(BigFrac.round_half_up_int(BigFrac.mul(sh_hull_bf, BigFrac.from_int(100))), 0, 100)
		var sh_det_int: int = BigFrac.floor_int(BigFrac.from_int_frac(st.get("deterrence_rating", IntFrac.zero()) as PackedInt64Array))
		var sh_cannons: int = int(st.get("cannons", 0))
		ship_rows.append({
			"ship_id": String(sh.get("ship_id", "")),
			"ship_type_id": stid,
			"type_name_zh": ship_name_zh(stid),
			"type_name_tooltip_zh": String(st.get("name_zh_tw", ship_name_zh(stid))),
			"crew_count": int(sh.get("crew_count", 0)),
			"max_crew": int(st.get("max_crew", 0)),
			"cannons": sh_cannons,
			"cannons_text": "%d 門" % sh_cannons,
			"speed_text": format_speed_per_day(st.get("speed_cells_per_tick", IntFrac.one()) as PackedInt64Array),
			"deterrence_int": sh_det_int,
			"deterrence_text": "%d" % sh_det_int,
			"hull_pct_int": sh_hull_pct_int,
			"hull_pct_text": _format_hull_pct(sh_hull_bf),
			"hull_zone": fleet_hull_zone(sh_hull_bf),
		})

	var cargo_rows: Array = []
	for gid_s in fl.cargo_hold.list_active_goods():
		var gid: String = String(gid_s)
		var q_raw: int = fl.cargo_hold.quantity_of(gid)
		if q_raw <= 0:
			continue
		var tot_c_raw: int = fl.cargo_hold.total_cost_of(gid)
		var avg_bf: Array = BigFrac.div(BigFrac.make_ints(tot_c_raw, m_scale), BigFrac.make_ints(q_raw, qs))
		cargo_rows.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
			"qty_raw": q_raw,
			"qty_text": format_qty_raw(q_raw, 0),
			"avg_cost_text": format_frac_decimal(avg_bf, HUD_SILVER_DECIMALS) + " 兩",
			"space_cells": cargo_stack_cells_raw(gid, q_raw),
			"space_text": "",
			"unit_space_text": "",
		})

	var acct_eng: Accounting = _world.accounting_engine()
	var fb: Accounting.PnLBucket = acct_eng.fleet_bucket_of(fl.fleet_id) if acct_eng != null else Accounting.PnLBucket.new()
	var f_dict: Dictionary = fb.to_exact_dict(m_scale, true)
	var exp_lines: PackedStringArray = PackedStringArray()
	if fb.trade_tax_raw != 0:
		exp_lines.append("貿易港稅：%s 兩" % format_money_raw(fb.trade_tax_raw, HUD_SILVER_DECIMALS))
	if fb.crew_wages_raw != 0:
		exp_lines.append("水手薪資：%s 兩" % format_money_raw(fb.crew_wages_raw, HUD_SILVER_DECIMALS))
	if fb.ship_repair_raw != 0:
		exp_lines.append("船塢修繕：%s 兩" % format_money_raw(fb.ship_repair_raw, HUD_SILVER_DECIMALS))
	if fb.lighterage_fee_raw != 0:
		exp_lines.append("淺港駁船：%s 兩" % format_money_raw(fb.lighterage_fee_raw, HUD_SILVER_DECIMALS))
	if fb.workshop_wages_raw != 0:
		exp_lines.append("工坊工資：%s 兩" % format_money_raw(fb.workshop_wages_raw, HUD_SILVER_DECIMALS))
	if fb.land_rent_raw != 0:
		exp_lines.append("定額地租：%s 兩" % format_money_raw(fb.land_rent_raw, HUD_SILVER_DECIMALS))
	var exp_tip: String = "\n".join(exp_lines) if not exp_lines.is_empty() else "尚無已結算營業費用"
	var rev_raw: int = fb.total_revenue_raw()
	var cogs_raw: int = fb.cogs_raw
	var gp_raw: int = fb.gross_profit_raw()
	var opex_raw: int = fb.total_opex_raw()
	var np_raw: int = fb.operating_net_profit_raw()
	var fin_stmt: Dictionary = {
		"revenue_text": "%s 兩" % format_money_raw(rev_raw, HUD_SILVER_DECIMALS),
		"cogs_text": "%s 兩" % format_money_raw(cogs_raw, HUD_SILVER_DECIMALS),
		"gross_profit_text": "%s 兩" % format_signed_money_raw(gp_raw, HUD_SILVER_DECIMALS),
		"gross_profit_sign": 1 if gp_raw > 0 else (-1 if gp_raw < 0 else 0),
		"expenses_text": "%s 兩" % format_money_raw(opex_raw, HUD_SILVER_DECIMALS),
		"expenses_tooltip": exp_tip,
		"net_profit_text": "%s 兩" % format_signed_money_raw(np_raw, HUD_SILVER_DECIMALS),
		"net_profit_sign": 1 if np_raw > 0 else (-1 if np_raw < 0 else 0),
	}
	var ar_insp: Dictionary = _world.inspect_player_auto_route(fl.fleet_id)
	var auto_route_configured: bool = bool(ar_insp.get("ok", false)) and bool(ar_insp.get("has_route", false))
	var auto_route_enabled: bool = false
	var auto_route_name: String = "尚未設定自動路線"
	var auto_active_days: int = 0
	var auto_activated_day: int = AutoRoute.UNSET_ACTIVATED_DAY
	var auto_chain_text: String = "—"
	var auto_target_port_id: String = ""
	var auto_target_text: String = "—"
	var auto_status_text: String = "未設定"
	var auto_recent_logs: Array = []
	if auto_route_configured and (ar_insp.get("auto_route", null) is Dictionary):
		var ar_d: Dictionary = ar_insp["auto_route"] as Dictionary
		auto_route_enabled = bool(ar_d.get("enabled", false))
		auto_route_name = String(ar_d.get("route_name", "")).strip_edges()
		if auto_route_name.is_empty():
			auto_route_name = "自訂自動航線"
		auto_activated_day = int(ar_d.get("activated_day", AutoRoute.UNSET_ACTIVATED_DAY))
		if auto_activated_day > 0:
			auto_active_days = maxi(0, _world.active_round_index() - auto_activated_day)
		auto_target_port_id = String(ar_d.get("current_target_port_id", ""))
		auto_target_text = node_name_zh(auto_target_port_id) if not auto_target_port_id.is_empty() else "—"
		auto_status_text = "運行中" if auto_route_enabled else "已暫停"
		var stop_names: PackedStringArray = PackedStringArray()
		for st_v in (ar_d.get("stops", []) as Array):
			var st: Dictionary = st_v
			var pid_s: String = String(st.get("port_id", ""))
			if not pid_s.is_empty():
				stop_names.append(node_name_zh(pid_s))
		if not stop_names.is_empty():
			auto_chain_text = " → ".join(stop_names)
		auto_recent_logs = format_auto_route_recent_logs(ar_d.get("recent_logs", []) as Array)

	var cargo_used_int: int = BigFrac.ceil_int(card["cargo_used_bf"] as Array)
	var cargo_cap_int: int = BigFrac.floor_int(card["cargo_cap_bf"] as Array)
	var cargo_used_exact_txt: String = format_frac_decimal(card["cargo_used_bf"] as Array, 2)
	var tot_det_int: int = BigFrac.floor_int(crew_sum["total_deterrence_bf"] as Array)

	return {
		"card": card,
		"repair_spec": repair_spec,
		"cargo_used_int": cargo_used_int,
		"cargo_cap_int": cargo_cap_int,
		"cargo_used_exact_text": cargo_used_exact_txt,
		"cargo_used_text": str(cargo_used_int),
		"cargo_cap_text": str(cargo_cap_int),
		"cur_crew": int(crew_sum["cur_crew"]),
		"max_crew": int(crew_sum["max_crew"]),
		"avg_cannons_text": format_frac_decimal(crew_sum["avg_cannons_bf"], 1),
		"total_cannons": int(crew_sum["total_cannons"]),
		"speed_text": format_speed_per_day(eff_spd),
		"deterrence_int": tot_det_int,
		"deterrence_text": str(tot_det_int),
		"captain_text": "尚未指派",
		"crew_daily_wage_text": format_frac_decimal(BigFrac.from_int_frac(fl.crew_wage_per_day), HUD_SILVER_DECIMALS) + " 兩（每日）",
		"ship_rows": ship_rows,
		"cargo_rows": cargo_rows,
		"auto_route_configured": auto_route_configured,
		"auto_route_enabled": auto_route_enabled,
		"auto_route_name": auto_route_name,
		"auto_active_days": auto_active_days,
		"auto_route_activated_day": auto_activated_day,
		"auto_route_chain_text": auto_chain_text,
		"auto_route_target_port_id": auto_target_port_id,
		"auto_route_target_text": auto_target_text,
		"auto_route_status_text": auto_status_text,
		"auto_route_recent_logs": auto_recent_logs,
		"finance_bucket": f_dict,
		"finance_income_statement": fin_stmt,
	}


func city_government_name_zh(city_id: String) -> String:
	if _city_polity_label.has(city_id):
		var lbl: String = String(_city_polity_label[city_id])
		if not lbl.is_empty():
			return lbl
	var gid: String = String(_city_gov_id.get(city_id, ""))
	if gid.is_empty():
		return "自由港"
	return String(_gov_name_by_id.get(gid, "自由港"))


func city_local_polity_label(city_id: String) -> String:
	if _city_polity_label.has(city_id) and not String(_city_polity_label[city_id]).is_empty():
		return String(_city_polity_label[city_id])
	return city_government_name_zh(city_id)


func city_trade_circle_id(city_id: String) -> String:
	if _city_trade_circle_id.has(city_id):
		return String(_city_trade_circle_id[city_id])
	return String(_city_gov_id.get(city_id, ""))


func city_trade_circle_name_zh(city_id: String) -> String:
	var cid_c: String = city_trade_circle_id(city_id)
	if TRADE_CIRCLE_NAMES_ZH.has(cid_c):
		return String(TRADE_CIRCLE_NAMES_ZH[cid_c])
	return String(_gov_name_by_id.get(cid_c, city_government_name_zh(city_id)))


func city_governor_title_zh(city_id: String) -> String:
	if _world != null and _world.polity_governance() != null and _world.polity_governance().enabled():
		var t_s: String = _world.polity_governance().governor_title(city_id)
		if not t_s.is_empty():
			return t_s
	return String(_city_governor_title.get(city_id, "特許商首"))


func city_specialty_goods_summary(city_id: String) -> Array:
	var out: Array = []
	var sp_ids: Array = _city_specialty_ids.get(city_id, []) as Array
	for gid_v in sp_ids:
		var gid: String = String(gid_v)
		var gmeta: Dictionary = _goods_meta_by_id.get(gid, {}) as Dictionary
		if not bool(gmeta.get("active_in_simulation", false)):
			continue
		out.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
		})
	return out


func is_polity_governance_active() -> bool:
	return _world != null and _world.polity_governance() != null and _world.polity_governance().enabled()


func _int_tier_to_zh(tier_val: int) -> String:
	match tier_val:
		1:
			return "一"
		2:
			return "二"
		3:
			return "三"
		_:
			return str(tier_val)


func _format_standing_weight_text(raw_v: Variant, fallback: String) -> String:
	var bf: Array = []
	if raw_v is Array and BigFrac.is_valid(raw_v as Array):
		bf = raw_v as Array
	elif raw_v is String and not String(raw_v).is_empty():
		bf = BigFrac.from_variant(String(raw_v))
	elif typeof(raw_v) == TYPE_INT:
		bf = BigFrac.from_int(int(raw_v))
	if bf.is_empty():
		return fallback
	return _format_trimmed_big_frac(bf, 1)


func player_circle_standing_info(city_id: String) -> Dictionary:
	var circle_id: String = city_trade_circle_id(city_id)
	var circle_zh: String = city_trade_circle_name_zh(city_id)
	var gov_title: String = city_governor_title_zh(city_id)
	var base_tax_txt: String = city_trade_tax_text(city_id)
	if _world == null or not is_polity_governance_active():
		return {
			"enabled": false,
			"circle_id": circle_id,
			"circle_name_zh": circle_zh,
			"tier": 0,
			"tier_name_zh": "無階",
			"reputation_points": 0,
			"next_tier_points": -1,
			"points_to_next": 0,
			"base_tax_pct_text": base_tax_txt,
			"effective_tax_pct_text": base_tax_txt,
			"tax_discount_zh": "原稅",
			"is_governor": false,
			"governor_title_zh": gov_title,
			"port_contribution_points": 0,
		}
	var pg: RefCounted = _world.polity_governance()
	var pa_ref: Array = player_account_ref()
	var tier: int = int(pg.call("standing_tier", pa_ref, circle_id))
	var pts: int = int(pg.call("standing_points", pa_ref, circle_id))
	var contrib_pts: int = int(pg.call("port_contribution_points", pa_ref, city_id))
	var cfg: Dictionary = pg.call("config") as Dictionary
	var thresh: Dictionary = cfg.get("tier_thresholds_points", {"0": 0, "1": 50, "2": 350, "3": 700}) as Dictionary
	var t0_pts: int = int(thresh.get(0, thresh.get("0", 0)))
	var t1_pts: int = int(thresh.get(1, thresh.get("1", 50)))
	var t2_pts: int = int(thresh.get(2, thresh.get("2", 350)))
	var t3_pts: int = int(thresh.get(3, thresh.get("3", 700)))
	var next_pts: int = -1
	if tier < 3:
		next_pts = int(thresh.get(tier + 1, thresh.get(str(tier + 1), -1)))
	var pts_to_next: int = maxi(0, next_pts - pts) if next_pts >= 0 else 0
	var gov_holder: Variant = pg.call("governor_of_city", city_id)
	var is_gov: bool = false
	if gov_holder is Array and (gov_holder as Array).size() >= 2:
		is_gov = String((gov_holder as Array)[0]) == String(pa_ref[0]) and String((gov_holder as Array)[1]) == String(pa_ref[1])
	var sim: SingleCitySimulation = _world.get_city(city_id)
	var eff_tax_txt: String = base_tax_txt
	var disc_zh: String = "原稅"
	var base_tax_bf: Array = BigFrac.zero()
	if sim != null:
		if sim.market() != null:
			var btr_if: PackedInt64Array = sim.market().trade_tax_rate
			if btr_if.size() >= 2:
				base_tax_bf = BigFrac.from_int_frac(btr_if)
		var eff_bf: Array = pg.call("effective_trade_tax_rate", city_id, pa_ref) as Array
		if not eff_bf.is_empty():
			var eff_pct_bf: Array = BigFrac.mul(eff_bf, BigFrac.from_int(100))
			eff_tax_txt = "%s%%" % _format_trimmed_big_frac(eff_pct_bf, 2)
		var mult_bf: Array = pg.call("tax_multiplier", city_id, pa_ref) as Array
		if not mult_bf.is_empty():
			var mult_pct: int = BigFrac.floor_int(BigFrac.mul(mult_bf, BigFrac.from_int(100)))
			if mult_pct <= 10:
				disc_zh = "一折"
			elif mult_pct <= 30:
				disc_zh = "三折"
			elif mult_pct <= 50:
				disc_zh = "五折"
			elif mult_pct <= 80:
				disc_zh = "八折"
			else:
				disc_zh = "原稅"
	var div_bf: Array = cfg.get("standing_points_divisor_taels", []) as Array
	if div_bf.is_empty():
		div_bf = BigFrac.make_ints(int(pg.call("divisor_raw")), maxi(1, money_scale()))
	var div_txt: String = _format_trimmed_big_frac(div_bf, 2)
	var taels_per_pt: int = 0
	if BigFrac.sign_of(base_tax_bf) > 0 and BigFrac.sign_of(div_bf) > 0:
		taels_per_pt = BigFrac.round_half_to_even_int(BigFrac.div(div_bf, base_tax_bf))
	var cw_cfg: Dictionary = cfg.get("contribution_weights", {}) as Dictionary
	var w_cs_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_city_or_ship", null), "1.5")
	var w_or_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_routine", null), "2")
	var w_oe_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_emergency", null), "4")
	var short_tier_names: Array[String] = ["無階", "一階", "二階", "三階"]
	var t_idx: int = clampi(tier, 0, STANDING_TIER_NAMES_ZH.size() - 1)
	var short_tier_zh: String = short_tier_names[t_idx]
	var progress_txt: String = ("%s（%s 晉階 %s）" % [short_tier_zh, format_int_comma(pts), format_int_comma(next_pts)]) if next_pts >= 0 else ("%s（%s）" % [short_tier_zh, format_int_comma(pts)])
	var prop_tier: int = int(cfg.get("min_tier_for_property", 2))
	var gov_tier: int = int(cfg.get("min_tier_for_governor", 3))
	var tip_lines: PackedStringArray = PackedStringArray()
	tip_lines.append("%s商引：%s（%s 點）" % [circle_zh, STANDING_TIER_NAMES_ZH[t_idx], format_int_comma(pts)])
	tip_lines.append("本港實質港稅：%s（基礎 %s，%s）" % [eff_tax_txt, base_tax_txt, disc_zh])
	if next_pts >= 0:
		tip_lines.append("距離下一階（%s 點）尚差 %s 點" % [format_int_comma(next_pts), format_int_comma(pts_to_next)])
	else:
		tip_lines.append("已達本商圈最高商引階級")
	tip_lines.append("權限門檻：%s階（%s 點）購地建工坊與民居、產權收購、訂造戰艦；%s階（%s 點）競選特許商首" % [
		_int_tier_to_zh(prop_tier),
		format_int_comma(t2_pts),
		_int_tier_to_zh(gov_tier),
		format_int_comma(t3_pts),
	])
	if taels_per_pt > 0:
		tip_lines.append("獲取換算：本港市集每買賣約 %s 兩獲 +1 點（基準除數 %s 兩）" % [format_int_comma(taels_per_pt), div_txt])
	else:
		tip_lines.append("獲取換算：依本港基礎港稅折算（基準除數 %s 兩獲 +1 點）" % div_txt)
	tip_lines.append("急單加成：城建與船塢急單 %s 倍、官府常規採辦 %s 倍、官府救荒急單 %s 倍" % [w_cs_txt, w_or_txt, w_oe_txt])
	return {
		"enabled": true,
		"circle_id": circle_id,
		"circle_name_zh": circle_zh,
		"tier": tier,
		"tier_name_zh": STANDING_TIER_NAMES_ZH[t_idx],
		"short_tier_name_zh": short_tier_zh,
		"reputation_points": pts,
		"next_tier_points": next_pts,
		"points_to_next": pts_to_next,
		"progress_text": progress_txt,
		"tier_thresholds_points": {"0": t0_pts, "1": t1_pts, "2": t2_pts, "3": t3_pts},
		"standing_points_divisor_taels_text": div_txt,
		"trade_taels_per_point_int": taels_per_pt,
		"contribution_weights_text": {
			"buy_order_city_or_ship": w_cs_txt,
			"buy_order_official_routine": w_or_txt,
			"buy_order_official_emergency": w_oe_txt,
		},
		"standing_formula_tooltip": "\n".join(tip_lines),
		"base_tax_pct_text": base_tax_txt,
		"effective_tax_pct_text": eff_tax_txt,
		"tax_discount_zh": disc_zh,
		"is_governor": is_gov,
		"governor_title_zh": gov_title,
		"port_contribution_points": contrib_pts,
	}


func get_focused_polity_standing_summary(focus_city_id: String = "") -> Dictionary:
	var target_cid: String = focus_city_id.strip_edges()
	if target_cid.is_empty():
		target_cid = _focused_port_id_hint if not _focused_port_id_hint.is_empty() else _player_home_port_id
	if target_cid.is_empty() and _world != null:
		var all_ids: PackedStringArray = all_city_ids_sorted()
		if all_ids.size() > 0:
			target_cid = all_ids[0]
	var cur_info: Dictionary = player_circle_standing_info(target_cid) if not target_cid.is_empty() else {}
	var c_zh: String = String(cur_info.get("circle_name_zh", "商圈"))
	var t_zh: String = String(cur_info.get("short_tier_name_zh", String(cur_info.get("tier_name_zh", "無階"))))
	var pts: int = int(cur_info.get("reputation_points", 0))
	var nxt: int = int(cur_info.get("next_tier_points", -1))
	var disp_txt: String = (
		"%s商引：%s（%s 晉階 %s）" % [c_zh, t_zh, format_int_comma(pts), format_int_comma(nxt)]
		if nxt >= 0
		else "%s商引：%s（%s 點）" % [c_zh, t_zh, format_int_comma(pts)]
	)
	var lines: PackedStringArray = PackedStringArray()
	lines.append("五大通商圈商引與減稅一覽：")
	var circles_order: Array[String] = ["circle_ming", "circle_japan", "circle_east_sea", "circle_nanyang", "circle_western"]
	var rep_city_by_circle: Dictionary = {}
	if _world != null:
		for cid_v in all_city_ids_sorted():
			var cid_s: String = String(cid_v)
			var cc: String = city_trade_circle_id(cid_s)
			if not rep_city_by_circle.has(cc):
				rep_city_by_circle[cc] = cid_s
	for cc_id in circles_order:
		var sample_cid: String = String(rep_city_by_circle.get(cc_id, ""))
		if sample_cid.is_empty():
			continue
		var ci: Dictionary = player_circle_standing_info(sample_cid)
		var ci_name: String = String(ci.get("circle_name_zh", cc_id))
		var ci_tier: String = String(ci.get("short_tier_name_zh", "無階"))
		var ci_pts: int = int(ci.get("reputation_points", 0))
		var ci_nxt: int = int(ci.get("next_tier_points", -1))
		var ci_disc: String = String(ci.get("tax_discount_zh", "原稅"))
		var ci_prog: String = ("%s 晉階 %s" % [format_int_comma(ci_pts), format_int_comma(ci_nxt)]) if ci_nxt >= 0 else ("%s 點" % format_int_comma(ci_pts))
		var gov_holder_txt: String = "官府直轄"
		if _world != null and is_polity_governance_active():
			var pg_ref: RefCounted = _world.polity_governance()
			var gh_v: Variant = pg_ref.call("governor_of_city", sample_cid)
			if gh_v is Array and (gh_v as Array).size() >= 2:
				var ga: Array = gh_v as Array
				if String(ga[0]) == _player_type_str() and String(ga[1]) == _player_id:
					gov_holder_txt = "本號執政"
				else:
					var mdisp: String = _municipal_account_display_name(ga)
					if not mdisp.is_empty():
						gov_holder_txt = mdisp
		lines.append("%s：%s（%s），稅賦%s，%s代表：%s" % [
			ci_name, ci_tier, ci_prog, ci_disc, node_name_zh(sample_cid), gov_holder_txt
		])
	var pr: Dictionary = get_player_prestige_ui_data()
	lines.append("")
	lines.append("商號總聲望：%s（累計 %s 點）" % [
		String(pr.get("display_label", "初涉海貿 · 一階")),
		format_int_comma(int(pr.get("total_points", 0))),
	])
	return {
		"display_text": disp_txt,
		"tooltip_text": "\n".join(lines),
		"circle_id": String(cur_info.get("circle_id", "")),
		"circle_name_zh": c_zh,
		"tier": int(cur_info.get("tier", 0)),
		"reputation_points": pts,
		"next_tier_points": nxt,
	}


func get_lane_track_points(u: String, v: String) -> Array:
	if _world != null and _world.maritime_network() != null:
		var mn_pts: Array = _world.maritime_network().lane_track_points(u, v)
		if not mn_pts.is_empty():
			return mn_pts
	var pair_k: String = "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
	if _lane_meta_by_pair.has(pair_k):
		var meta: Dictionary = _lane_meta_by_pair[pair_k]
		var pts: Array = meta.get("track_points", []) as Array
		if String(meta.get("from", "")) == v:
			var rev: Array = pts.duplicate()
			rev.reverse()
			return rev
		return pts
	return []


func get_lane_category(u: String, v: String) -> String:
	var pair_k: String = "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
	if _lane_meta_by_pair.has(pair_k):
		return String((_lane_meta_by_pair[pair_k] as Dictionary).get("lane_category", "coastal"))
	return "coastal"


func sailing_fleets_track_positions() -> Array:
	var out: Array = []
	if _world == null or not is_ready():
		return out
	var p_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var known_pirate_nodes: Dictionary = {}
	for pp_v in visible_pirate_patrols():
		known_pirate_nodes[String((pp_v as Dictionary).get("node_id", ""))] = true
	for fl_v in _world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl == null or fl.status != Fleet.STATUS_SAILING or not (fl.voyage is Dictionary):
			continue
		var voy: Dictionary = fl.voyage as Dictionary
		var route: Dictionary = voy.get("route", {}) as Dictionary
		var segs: Array = route.get("segments", []) as Array
		var owner_t: String = String(fl.owner_account_ref[0]) if fl.owner_account_ref.size() >= 1 else ""
		var is_p: bool = (owner_t == p_type)
		var is_h: bool = (owner_t == "pirate" or owner_t == "hostile")
		if segs.is_empty():
			var dest_fallback: String = String(route.get("destination", route.get("origin", "")))
			if dest_fallback.is_empty():
				continue
			if is_h and not known_pirate_nodes.has(dest_fallback):
				continue
			out.append({
				"fleet": fl,
				"fleet_id": fl.fleet_id,
				"is_player": is_p,
				"is_hostile": is_h,
				"ship_type_id": String(fl.ships[0]["ship_type_id"]) if not fl.ships.is_empty() else "fuchuan",
				"pos": node_pixel_pos(dest_fallback),
				"from_node_id": dest_fallback,
				"to_node_id": dest_fallback,
				"dot_idx": 0,
				"bucket_id": 0,
				"node_path": route.get("node_path", []) as Array,
			})
			continue
		var seg_idx: int = clampi(int(voy.get("seg_idx", 0)), 0, segs.size() - 1)
		var seg: Dictionary = segs[seg_idx] as Dictionary
		var u: String = String(seg.get("from", seg.get("from_node_id", "")))
		var v: String = String(seg.get("to", seg.get("to_node_id", "")))
		if is_h and not known_pirate_nodes.has(u) and not known_pirate_nodes.has(v):
			continue
		var pos: Vector2 = node_pixel_pos(u)
		var dot_idx: int = int(voy.get("dot_idx", 0))
		var b_id: int = int(voy.get("current_bucket_id", 0))
		var pts: Array = get_lane_track_points(u, v)
		var dir_vec := Vector2.ZERO
		if not pts.is_empty():
			var idx_c: int = clampi(dot_idx, 0, pts.size() - 1)
			var pt_v: Variant = pts[idx_c]
			if pt_v is Array and (pt_v as Array).size() >= 2:
				pos = Vector2(float((pt_v as Array)[0]), float((pt_v as Array)[1]))
			var i_prev: int = maxi(0, idx_c - 1)
			var i_next: int = mini(pts.size() - 1, idx_c + 1)
			if i_next > i_prev and (pts[i_prev] is Array) and (pts[i_next] is Array):
				var pp0: Array = pts[i_prev] as Array
				var pp1: Array = pts[i_next] as Array
				if pp0.size() >= 2 and pp1.size() >= 2:
					dir_vec = Vector2(float(pp1[0]) - float(pp0[0]), float(pp1[1]) - float(pp0[1]))
		elif _node_meta_by_id.has(u) and _node_meta_by_id.has(v):
			var pu: Vector2 = node_pixel_pos(u)
			var pv: Vector2 = node_pixel_pos(v)
			dir_vec = pv - pu
			var seg_dist_v: Variant = seg.get("dist", null)
			var rem_seg_v: Variant = voy.get("remaining_seg", null)
			var t_ratio: float = 0.0
			if seg_dist_v is PackedInt64Array and rem_seg_v is PackedInt64Array:
				var sd: PackedInt64Array = seg_dist_v as PackedInt64Array
				var rs: PackedInt64Array = rem_seg_v as PackedInt64Array
				if IntFrac.is_valid(sd) and IntFrac.is_valid(rs) and sd[0] > 0:
					var tr_if: PackedInt64Array = IntFrac.sub(sd, rs)
					if IntFrac.is_valid(tr_if) and tr_if[0] > 0:
						var ratio_if: PackedInt64Array = IntFrac.div(tr_if, sd)
						if IntFrac.is_valid(ratio_if) and ratio_if[1] > 0:
							t_ratio = clampf(float(ratio_if[0]) / float(ratio_if[1]), 0.0, 1.0)
			pos = pu.lerp(pv, t_ratio)
		if dir_vec.length_squared() < 0.01 and _node_meta_by_id.has(u) and _node_meta_by_id.has(v):
			dir_vec = node_pixel_pos(v) - node_pixel_pos(u)
		var heading_dir: String = "SE"
		if dir_vec.length_squared() >= 0.01:
			var deg: float = rad_to_deg(atan2(dir_vec.y, dir_vec.x))
			if deg >= -22.5 and deg < 22.5:
				heading_dir = "E"
			elif deg >= 22.5 and deg < 67.5:
				heading_dir = "SE"
			elif deg >= 67.5 and deg < 112.5:
				heading_dir = "S"
			elif deg >= 112.5 and deg < 157.5:
				heading_dir = "SW"
			elif deg >= 157.5 or deg < -157.5:
				heading_dir = "W"
			elif deg >= -157.5 and deg < -112.5:
				heading_dir = "NW"
			elif deg >= -112.5 and deg < -67.5:
				heading_dir = "N"
			else:
				heading_dir = "NE"
		out.append({
			"fleet": fl,
			"fleet_id": fl.fleet_id,
			"is_player": is_p,
			"is_hostile": is_h,
			"ship_type_id": String(fl.ships[0]["ship_type_id"]) if not fl.ships.is_empty() else "fuchuan",
			"pos": pos,
			"heading_dir": heading_dir,
			"from_node_id": u,
			"to_node_id": v,
			"dot_idx": dot_idx,
			"bucket_id": b_id,
			"node_path": route.get("node_path", []) as Array,
		})
	return out


func preview_route_nodes(origin_port_id: String, dest_port_id: String, waypoints: Array = []) -> PackedStringArray:
	if _world == null or origin_port_id.is_empty() or dest_port_id.is_empty():
		return PackedStringArray()
	var mn: RefCounted = _world.maritime_network()
	if mn != null:
		var r_res: Dictionary = (
			mn.call("route_via_waypoints", origin_port_id, dest_port_id, waypoints) as Dictionary
			if not waypoints.is_empty()
			else mn.call("shortest_route_fast", origin_port_id, dest_port_id) as Dictionary
		)
		if bool(r_res.get("ok", false)):
			var np: Array = (r_res.get("route", {}) as Dictionary).get("node_path", []) as Array
			return PackedStringArray(np)
	var fallback: Dictionary = _world.sea_chart().shortest_route(origin_port_id, dest_port_id)
	if bool(fallback.get("ok", false)):
		return PackedStringArray((fallback.get("route", {}) as Dictionary).get("node_path", []) as Array)
	return PackedStringArray()


func player_depart_fleet_with_waypoints(fleet_id: String, destination_port_id: String, waypoints: Array = []) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	return _world.player_depart_fleet(fleet_id, destination_port_id, waypoints)


func format_int_comma(val: int) -> String:
	var prefix: String = "-" if val < 0 else ""
	return prefix + _insert_commas(str(absi(val)))


func format_tax_rate_pct_bf(rate_bf: Array) -> String:
	if rate_bf.is_empty():
		return "0%"
	var bf: Array = BigFrac.mul(rate_bf, BigFrac.from_int(100))
	if bf.is_empty():
		return "0%"
	if BigInt.eq(bf[BigFrac.DEN], BigInt.from_int(1)):
		return "%s%%" % BigInt.to_text(bf[BigFrac.NUM])
	var dec_str: String = Accounting.PureFormat.format_big_frac_decimal(bf, 2)
	if dec_str.contains("."):
		while dec_str.ends_with("0"):
			dec_str = dec_str.left(dec_str.length() - 1)
		if dec_str.ends_with("."):
			dec_str = dec_str.left(dec_str.length() - 1)
	return "%s%%" % dec_str


func format_tax_rate_pct(rate_if: PackedInt64Array) -> String:
	return format_tax_rate_pct_bf(BigFrac.from_int_frac(rate_if))


func _snapshot_base_trade_tax_bf(city_id: String, observer_port_id: String = "") -> Array:
	if _world == null:
		return BigFrac.zero()
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return BigFrac.zero()
	if has_live_port_access(city_id):
		return BigFrac.from_int_frac(sim.market().trade_tax_rate)
	var intel: Dictionary = _get_best_broker_intel_snapshot(city_id, observer_port_id)
	var snap: TraderIntel.CityMarketIntel = intel.get("snap", null) as TraderIntel.CityMarketIntel
	if snap != null and snap.trade_tax_rate.size() >= 2:
		return snap.trade_tax_rate
	return BigFrac.from_int_frac(sim.market().trade_tax_rate)


func _snapshot_effective_trade_tax_bf(city_id: String, observer_port_id: String = "") -> Array:
	if _world == null:
		return BigFrac.zero()
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return BigFrac.zero()
	if has_live_port_access(city_id):
		return BigFrac.from_int_frac(sim.market().effective_trade_tax_rate(_player_account_ref))
	var base_bf: Array = _snapshot_base_trade_tax_bf(city_id, observer_port_id)
	if is_polity_governance_active():
		var pg: RefCounted = _world.polity_governance()
		if pg != null and bool(pg.call("enabled")):
			var mult_bf: Array = pg.call("tax_multiplier", city_id, _player_account_ref) as Array
			if mult_bf.size() >= 2:
				return BigFrac.mul(base_bf, mult_bf)
	return base_bf


func _snapshot_effective_trade_tax_bps(city_id: String, observer_port_id: String = "") -> int:
	var eff_bf: Array = _snapshot_effective_trade_tax_bf(city_id, observer_port_id)
	if eff_bf.size() < 2:
		return 0
	return BigFrac.round_half_to_even_int(BigFrac.mul(eff_bf, BigFrac.from_int(BASIS_POINTS_DEN)))


func city_trade_tax_text(city_id: String) -> String:
	if _world == null:
		return "0%"
	if _world.get_city(city_id) == null:
		return "0%"
	return format_tax_rate_pct_bf(_snapshot_base_trade_tax_bf(city_id))


func city_effective_trade_tax_text(city_id: String) -> String:
	if _world == null:
		return "0%"
	if _world.get_city(city_id) == null:
		return "0%"
	return format_tax_rate_pct_bf(_snapshot_effective_trade_tax_bf(city_id))


func city_trade_tax_tooltip(city_id: String) -> String:
	var base_txt: String = city_trade_tax_text(city_id)
	var eff_txt: String = city_effective_trade_tax_text(city_id)
	if base_txt == eff_txt:
		return "本港貿易稅率 %s（無折扣）" % eff_txt
	var st_info: Dictionary = player_circle_standing_info(city_id)
	var tier_zh: String = String(st_info.get("tier_name_zh", "商引"))
	return "基礎 %s，%s實質 %s" % [base_txt, tier_zh, eff_txt]


func format_port_tax_summary(city_id: String) -> Dictionary:
	var base_txt: String = city_trade_tax_text(city_id)
	var eff_txt: String = city_effective_trade_tax_text(city_id)
	var st_info: Dictionary = player_circle_standing_info(city_id)
	var disc_zh: String = String(st_info.get("tax_discount_zh", "原稅"))
	var short_tier_zh: String = String(st_info.get("short_tier_name_zh", "無階"))
	var circle_zh: String = String(st_info.get("circle_name_zh", city_trade_circle_name_zh(city_id)))
	var short_txt: String = (
		"實質 %s（基 %s・%s）" % [eff_txt, base_txt, disc_zh]
		if disc_zh != "原稅" and base_txt != eff_txt
		else "實質 %s（原稅）" % eff_txt
	)
	var tip_txt: String = (
		"本港現行基礎港稅 %s（商首核定或預設 2%%），本號於%s商圈達%s商引享%s，實質買賣港稅 %s" % [base_txt, circle_zh, short_tier_zh, disc_zh, eff_txt]
		if disc_zh != "原稅" and base_txt != eff_txt
		else "本港現行基礎港稅 %s（商首核定或預設 2%%），目前無商引折扣，實質買賣港稅 %s" % [base_txt, eff_txt]
	)
	return {
		"short_text": short_txt,
		"tooltip_text": tip_txt,
		"effective_pct_text": eff_txt,
		"base_pct_text": base_txt,
		"discount_text": disc_zh,
	}


func city_harbor_depth(city_id: String) -> String:
	if _world == null:
		return "shallow"
	return String(_world.world_ctx().get("harbor_depths", {}).get(city_id, "shallow"))


func port_has_active_buy_orders(city_id: String) -> bool:
	if _world == null:
		return false
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return false
	var bo_book: BuyOrders = sim.buy_order_book()
	if bo_book == null or bo_book.is_empty():
		return false
	for o_v in bo_book.list_active_orders():
		var o: Dictionary = o_v
		if int(o.get("remaining_qty_raw", 0)) > 0:
			return true
	return false


func _classify_urgent_order_meta(o: Dictionary, w_cs_txt: String, w_or_txt: String, w_oe_txt: String) -> Dictionary:
	var purpose: String = String(o.get("purpose", ""))
	var owner_v: Variant = o.get("owner_account", [])
	var owner_type: String = ""
	if owner_v is Array and (owner_v as Array).size() >= 1:
		owner_type = String((owner_v as Array)[0])
	var issuer: String = "官府"
	var mult_label: String = ""
	var rank: int = 0
	if purpose == BuyOrders.PURPOSE_CONSTRUCTION:
		if owner_type == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]:
			issuer = "公庫城建"
		elif owner_type == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
			issuer = "商號營建"
		elif owner_type == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
			issuer = "本號營建"
		else:
			issuer = "城建"
		mult_label = "商引 %s 倍" % w_cs_txt
		rank = 1
	elif purpose == BuyOrders.PURPOSE_SHIPBUILDING:
		issuer = "造船"
		mult_label = "商引 %s 倍" % w_cs_txt
		rank = 1
	elif purpose == BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT:
		var pk_str: String = String(o.get("procurement_kind", "")) if o.get("procurement_kind", null) != null else ""
		if pk_str == "disaster_relief" or pk_str == "defense_mobilization":
			issuer = "官府救荒" if pk_str == "disaster_relief" else "官府防務"
			mult_label = "救荒商引 %s 倍" % w_oe_txt
			rank = 3
		else:
			issuer = "官府採辦"
			mult_label = "商引 %s 倍" % w_or_txt
			rank = 2
	elif purpose == BuyOrders.PURPOSE_DEFENSE or purpose == BuyOrders.PURPOSE_RELIEF:
		issuer = "官府救荒" if purpose == BuyOrders.PURPOSE_RELIEF else "官府防務"
		mult_label = "救荒商引 %s 倍" % w_oe_txt
		rank = 3
	elif purpose == BuyOrders.PURPOSE_PLAYER_ORDER:
		issuer = "本號委託"
	return {"issuer": issuer, "mult_label": mult_label, "rank": rank}


func port_active_buy_orders_summary(city_id: String) -> Array:
	var out: Array = []
	if _world == null:
		return out
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return out
	var bo_book: BuyOrders = sim.buy_order_book()
	if bo_book == null or bo_book.is_empty():
		return out
	var cw_cfg: Dictionary = {}
	if is_polity_governance_active():
		var pg_cfg: Dictionary = _world.polity_governance().call("config") as Dictionary
		cw_cfg = pg_cfg.get("contribution_weights", {}) as Dictionary
	var w_cs_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_city_or_ship", null), "1.5")
	var w_or_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_routine", null), "2")
	var w_oe_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_emergency", null), "4")
	var mkt: Market = sim.market()
	var agg_by_good: Dictionary = {}
	var ordered_gids: Array = []
	Int128Math.clear_error()
	for o_v in bo_book.list_active_orders():
		var o: Dictionary = o_v
		var rem_raw: int = int(o.get("remaining_qty_raw", 0))
		if rem_raw <= 0:
			continue
		var gid: String = String(o.get("good_id", ""))
		var eff_bf: Array = BuyOrders.effective_buy_order_unit_price(o, mkt)
		if eff_bf.is_empty():
			eff_bf = BigFrac.from_int_frac(mkt.current_price(gid))
		var meta: Dictionary = _classify_urgent_order_meta(o, w_cs_txt, w_or_txt, w_oe_txt)
		if not agg_by_good.has(gid):
			agg_by_good[gid] = {
				"good_id": gid,
				"remaining_qty_raw": rem_raw,
				"unit_price_bf": eff_bf,
				"standing_mult_text": String(meta["mult_label"]),
				"mult_rank": int(meta["rank"]),
			}
			ordered_gids.append(gid)
		else:
			var rec: Dictionary = agg_by_good[gid]
			rec["remaining_qty_raw"] = int(rec["remaining_qty_raw"]) + rem_raw
			if BigFrac.cmp(eff_bf, rec["unit_price_bf"] as Array) > 0:
				rec["unit_price_bf"] = eff_bf
			if int(meta["rank"]) > int(rec["mult_rank"]):
				rec["mult_rank"] = int(meta["rank"])
				rec["standing_mult_text"] = String(meta["mult_label"])
	Int128Math.clear_error()
	for gid_v in ordered_gids:
		var gid: String = String(gid_v)
		var rec: Dictionary = agg_by_good[gid]
		var nm_zh: String = good_name_zh(gid)
		var q_txt: String = format_qty_raw(int(rec["remaining_qty_raw"]), 0)
		var px_bf: Array = rec["unit_price_bf"]
		var px_txt: String = format_frac_decimal(px_bf, HUD_SILVER_DECIMALS)
		var mult_txt: String = String(rec.get("standing_mult_text", ""))
		out.append({
			"good_id": gid,
			"name_zh": nm_zh,
			"remaining_qty_raw": int(rec["remaining_qty_raw"]),
			"qty_text": q_txt,
			"unit_price_bf": px_bf,
			"unit_price_text": px_txt,
			"standing_mult_text": mult_txt,
			"display_text": "%s（%s）· %s 兩" % [nm_zh, q_txt, px_txt],
		})
	return out


## G27：是否啟用全圖公開急單即時廣播（與 AI 商船 BrokerIntelConfig.global_broadcast_buy_orders 保持 100% 對稱）。
func _is_global_broadcast_buy_orders_enabled() -> bool:
	var bi_v: Variant = _built.get("broker_intel", null)
	if bi_v is BrokerIntel:
		return bool((bi_v as BrokerIntel).config().get("global_broadcast_buy_orders", true))
	return true


## G12／G27：大海圖急單符號懸停小卡資料；公開急單啟用全圖廣播時，免駐留亦即時顯示缺貨明細（一般市場仍守三級迷霧）。
func port_urgent_hover_card_data(city_id: String) -> Dictionary:
	var out: Dictionary = {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"live": false,
		"rows": [],
	}
	if _world == null:
		return out
	if not _is_global_broadcast_buy_orders_enabled() and not has_live_port_access(city_id):
		return out
	out["live"] = true
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return out
	var bo_book: BuyOrders = sim.buy_order_book()
	if bo_book == null or bo_book.is_empty():
		return out
	var mkt: Market = sim.market()
	var cur_day: int = int(_world.current_day())
	var cw_cfg: Dictionary = {}
	if is_polity_governance_active():
		var pg_cfg: Dictionary = _world.polity_governance().call("config") as Dictionary
		cw_cfg = pg_cfg.get("contribution_weights", {}) as Dictionary
	var w_cs_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_city_or_ship", null), "1.5")
	var w_or_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_routine", null), "2")
	var w_oe_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_emergency", null), "4")
	var rows: Array = []
	Int128Math.clear_error()
	for o_v in bo_book.list_active_orders():
		var o: Dictionary = o_v
		var rem_raw: int = int(o.get("remaining_qty_raw", 0))
		if rem_raw <= 0:
			continue
		var gid: String = String(o.get("good_id", ""))
		var eff_bf: Array = BuyOrders.effective_buy_order_unit_price(o, mkt)
		if eff_bf.is_empty():
			eff_bf = BigFrac.from_int_frac(mkt.current_price(gid))
		var meta: Dictionary = _classify_urgent_order_meta(o, w_cs_txt, w_or_txt, w_oe_txt)
		var exp_v: Variant = o.get("expires_day", null)
		var days_text: String = "長期"
		if exp_v != null:
			days_text = "剩 %d 日" % maxi(0, int(exp_v) - cur_day)
		rows.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
			"unit_price_text": "每件 %s 兩" % format_frac_decimal(eff_bf, HUD_SILVER_DECIMALS),
			"qty_text": "尚缺 %s 件" % format_qty_raw(rem_raw, 0),
			"issuer_text": String(meta["issuer"]),
			"standing_mult_text": String(meta["mult_label"]),
			"days_text": days_text,
		})
	Int128Math.clear_error()
	out["rows"] = rows
	return out


# ---- G12：天下商號榜（純介面層）----
const MERCHANT_RING_DAYS: int = 360
const MERCHANT_SORT_WEALTH: String = "wealth"
const MERCHANT_SORT_REVENUE: String = "revenue"
const MERCHANT_SORT_NET: String = "net"
const MERCHANT_SORT_FLEET: String = "fleet"
const MERCHANT_SORT_ASSETS: String = "assets"
const MERCHANT_PERIOD_YEAR: String = "year"
const MERCHANT_PERIOD_ALL: String = "all"
const GAZETTE_SORT_POP: String = "pop"
const GAZETTE_SORT_POP_TOTAL: String = "pop_total"
const GAZETTE_SORT_POP_POOR: String = "pop_poor"
const GAZETTE_SORT_POP_MIDDLE: String = "pop_middle"
const GAZETTE_SORT_POP_RICH: String = "pop_rich"
const GAZETTE_SORT_RICH: String = "rich"
const GAZETTE_SORT_TAX: String = "tax"
const GAZETTE_SORT_TAX_ASC: String = "tax_asc"
const GAZETTE_SORT_NAME: String = "name"
const UNKNOWN_PORT_LABEL: String = "市舶舊錄"
const NO_VALUE_DASH: String = "—"

var _merchant_ring: Array = []
var _merchant_cache_key: String = ""
var _merchant_cache: Dictionary = {}
var _port_pop_records: Dictionary = {}


func _record_merchant_ring_and_port_pops() -> void:
	if _world == null or _ledger == null:
		return
	var acct_eng: Accounting = _world.accounting_engine()
	if acct_eng == null:
		return
	var snap: Dictionary = {}
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for idx_v in _ledger.sorted_indices():
		var idx: int = int(idx_v)
		if _ledger.account_type_of(idx) != Ledger.AccountType.TRADER:
			continue
		var tid: String = _ledger.account_entity_of(idx)
		var b: Accounting.PnLBucket = acct_eng.account_bucket_of([trader_type, tid])
		snap[tid] = [b.total_revenue_raw(), b.operating_net_profit_raw()]
	var pb: Accounting.PnLBucket = acct_eng.account_bucket_of(player_account_ref())
	snap[_player_id] = [pb.total_revenue_raw(), pb.operating_net_profit_raw()]
	_merchant_ring.append({"day": _world.current_day(), "data": snap})
	while _merchant_ring.size() > MERCHANT_RING_DAYS + 1:
		_merchant_ring.remove_at(0)
	for cid_v in _world.list_city_ids():
		var cid: String = String(cid_v)
		if has_live_port_access(cid):
			_record_port_population(cid)


func _port_class_pops(sim: SingleCitySimulation) -> Array:
	var pops: Dictionary = sim.populations()
	var out: Array = []
	for cls in RESIDENT_CLASS_DISPLAY_ORDER:
		out.append(int(pops.get(cls, 0)))
	return out


func _read_initial_pop_classes(ip: Dictionary) -> Array[int]:
	var str_keys: PackedStringArray = ["poor", "middle", "elite", "rich"]
	var out: Array[int] = [0, 0, 0, 0]
	for i in range(4):
		var enum_k: int = RESIDENT_CLASS_DISPLAY_ORDER[i]
		var str_k: String = str_keys[i]
		if ip.has(enum_k):
			out[i] = maxi(0, int(ip[enum_k]))
		elif ip.has(str_k):
			out[i] = maxi(0, int(ip[str_k]))
	return out


func _seed_initial_port_pop_records() -> void:
	if _world == null:
		return
	var wm: Dictionary = _bundle.get("world_map", {}) as Dictionary
	var cities_arr: Array = wm.get("cities", []) as Array
	var init_by_cid: Dictionary = {}
	for c_v in cities_arr:
		if not (c_v is Dictionary):
			continue
		var c: Dictionary = c_v as Dictionary
		var cid_s: String = String(c.get("city_id", ""))
		var ip_v: Variant = c.get("initial_populations", null)
		if not cid_s.is_empty() and ip_v is Dictionary:
			init_by_cid[cid_s] = ip_v as Dictionary
	var cur_day: int = _world.current_day()
	for cid_v in _world.list_city_ids():
		var cid: String = String(cid_v)
		if has_live_port_access(cid):
			_record_port_population(cid)
			continue
		if _port_pop_records.has(cid):
			continue
		var ip: Dictionary = init_by_cid.get(cid, {}) as Dictionary
		if not ip.is_empty():
			var cls_arr: Array[int] = _read_initial_pop_classes(ip)
			var p_poor: int = cls_arr[0]
			var p_mid: int = cls_arr[1]
			var p_elite: int = cls_arr[2]
			var p_rich: int = cls_arr[3]
			_port_pop_records[cid] = {
				"day": cur_day,
				"is_baseline": true,
				"total": p_poor + p_mid + p_elite + p_rich,
				"classes": [p_poor, p_mid, p_elite, p_rich],
			}


static func _largest_remainder_scale(weights: Array, target_total: int) -> Array:
	var n: int = weights.size()
	var out: Array = []
	out.resize(n)
	for i in range(n):
		out[i] = 0
	if n == 0 or target_total <= 0:
		return out
	var w_sum: int = 0
	for w in weights:
		w_sum += maxi(0, int(w))
	if w_sum <= 0:
		out[0] = target_total
		return out
	var rems: Array = []
	var assigned: int = 0
	for i in range(n):
		var num: int = maxi(0, int(weights[i])) * target_total
		var q: int = num / w_sum
		var r: int = num % w_sum
		out[i] = q
		assigned += q
		rems.append({"idx": i, "rem": r})
	var leftover: int = target_total - assigned
	if leftover > 0:
		rems.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a["rem"]) != int(b["rem"]):
				return int(a["rem"]) > int(b["rem"])
			return int(a["idx"]) < int(b["idx"]))
		for k in range(mini(leftover, n)):
			var idx: int = int((rems[k] as Dictionary)["idx"])
			out[idx] = int(out[idx]) + 1
	return out


## G39-W1B 契約 4：統一港口階層人口快照（在場取即時，非在場取 broker_intel／已記錄或市舶舊錄，絕不洩漏非在場港即時人口變化）。
func build_port_demographics_snapshot(city_id: String, observer_port_id: String = "") -> Dictionary:
	var empty_out: Dictionary = {
		"city_id": city_id,
		"pop_total": 0,
		"pop_poor": 0,
		"pop_middle": 0,
		"pop_elite": 0,
		"pop_rich": 0,
		"pop_rich_only": 0,
		"pop_classes": [0, 0, 0, 0],
		"pop_poor_pct": 0,
		"pop_middle_pct": 0,
		"pop_mid_pct": 0,
		"pop_rich_pct": 0,
		"pop_rich_only_pct": 0,
		"pop_elite_pct": 0,
		"pop_breakdown_short_zh": "貧 0　中 0　精 0　富 0",
		"is_live": false,
		"is_baseline": true,
		"freshness_text": "市舶舊錄",
	}
	if _world == null or city_id.is_empty():
		return empty_out
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return empty_out
	var intel: Dictionary = _get_best_broker_intel_snapshot(city_id, observer_port_id)
	var is_live: bool = bool(intel.get("is_live", false))
	var cls4: Array = [0, 0, 0, 0]
	var pop_total: int = 0
	if is_live:
		cls4 = _port_class_pops(sim)
		pop_total = int(cls4[0]) + int(cls4[1]) + int(cls4[2]) + int(cls4[3])
	else:
		var rec: Dictionary = _port_pop_records.get(city_id, {}) as Dictionary
		var rec_is_base: bool = bool(rec.get("is_baseline", false))
		var rec_obs_tick: int = int(rec.get("obs_tick", int(rec.get("day", 0)) * maxi(1, ticks_per_day())))
		if rec.has("classes") and (rec["classes"] as Array).size() >= 4:
			var rc: Array = rec["classes"] as Array
			cls4 = [maxi(0, int(rc[0])), maxi(0, int(rc[1])), maxi(0, int(rc[2])), maxi(0, int(rc[3]))]
		else:
			var wm: Dictionary = _bundle.get("world_map", {}) as Dictionary
			for c_v in (wm.get("cities", []) as Array):
				if c_v is Dictionary and String((c_v as Dictionary).get("city_id", "")) == city_id:
					var ip: Dictionary = (c_v as Dictionary).get("initial_populations", {}) as Dictionary
					var cls_fb: Array[int] = _read_initial_pop_classes(ip)
					cls4 = [cls_fb[0], cls_fb[1], cls_fb[2], cls_fb[3]]
					break
		var snap_obj: TraderIntel.CityMarketIntel = intel.get("snap", null) as TraderIntel.CityMarketIntel
		var cls_sum: int = int(cls4[0]) + int(cls4[1]) + int(cls4[2]) + int(cls4[3])
		if not rec_is_base and rec.has("total") and int(rec["total"]) > 0 and (snap_obj == null or snap_obj.observed_tick <= rec_obs_tick):
			pop_total = maxi(0, int(rec["total"]))
			if pop_total != cls_sum and pop_total > 0:
				cls4 = _largest_remainder_scale(cls4, pop_total)
		elif snap_obj != null and snap_obj.total_population != null:
			pop_total = maxi(0, int(snap_obj.total_population))
			if pop_total != cls_sum and pop_total > 0:
				cls4 = _largest_remainder_scale(cls4, pop_total)
		else:
			pop_total = cls_sum
	var p_poor: int = int(cls4[0])
	var p_mid: int = int(cls4[1])
	var p_elite: int = int(cls4[2])
	var p_rich_only: int = int(cls4[3])
	var p_rich: int = p_elite + p_rich_only
	var pcts4: Array = _largest_remainder_scale([p_poor, p_mid, p_elite, p_rich_only], 100) if pop_total > 0 else [0, 0, 0, 0]
	var pp_pct: int = int(pcts4[0])
	var pm_pct: int = int(pcts4[1])
	var pe_pct: int = int(pcts4[2])
	var pro_pct: int = int(pcts4[3])
	# 若精英人口 > 0 但四捨五入為 0%，自最大階層（>= 2%）借 1% 呈現真實存在，四階總和仍嚴守 100%
	if p_elite > 0 and pe_pct == 0:
		var donor_idx: int = -1
		var donor_val: int = 1
		var tmp4: Array[int] = [pp_pct, pm_pct, pe_pct, pro_pct]
		for di in [0, 1, 3]:
			if tmp4[di] > donor_val:
				donor_val = tmp4[di]
				donor_idx = di
		if donor_idx >= 0:
			tmp4[donor_idx] -= 1
			pp_pct = tmp4[0]
			pm_pct = tmp4[1]
			pe_pct = 1
			pro_pct = tmp4[3]
	return {
		"city_id": city_id,
		"pop_total": pop_total,
		"pop_poor": p_poor,
		"pop_middle": p_mid,
		"pop_elite": p_elite,
		"pop_rich": p_rich,
		"pop_rich_only": p_rich_only,
		"pop_classes": [p_poor, p_mid, p_elite, p_rich_only],
		"pop_poor_pct": pp_pct,
		"pop_middle_pct": pm_pct,
		"pop_mid_pct": pm_pct,
		"pop_rich_pct": pro_pct + pe_pct,
		"pop_rich_only_pct": pro_pct,
		"pop_elite_pct": pe_pct,
		"pop_breakdown_short_zh": "貧 %s　中 %s　精 %s　富 %s" % [format_int_comma(p_poor), format_int_comma(p_mid), format_int_comma(p_elite), format_int_comma(p_rich_only)],
		"is_live": is_live,
		"is_baseline": bool(intel.get("is_baseline", false)),
		"freshness_text": String(intel.get("freshness_text", "市舶舊錄")),
	}


## G39-W1B 契約 4.2：大海圖懸停港口統一橋接資料（含快照港稅與完整三階層人口）。
func build_sea_map_port_hover_data(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var depth: String = city_harbor_depth(city_id)
	var is_deep: bool = (depth == "deep")
	var base_tax_txt: String = city_trade_tax_text(city_id)
	var eff_tax_txt: String = city_effective_trade_tax_text(city_id)
	var tax_bps: int = _snapshot_effective_trade_tax_bps(city_id)
	var demo: Dictionary = build_port_demographics_snapshot(city_id)
	var intel: Dictionary = _get_best_broker_intel_snapshot(city_id)
	var spec_names: PackedStringArray = PackedStringArray()
	for sp_v in city_specialty_goods_summary(city_id):
		spec_names.append(String((sp_v as Dictionary).get("name_zh", "")))
	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"depth_text": "深水" if is_deep else "淺水",
		"harbor_depth": depth,
		"known": true,
		"is_known": true,
		"is_live": bool(intel.get("is_live", false)),
		"freshness_text": String(intel.get("freshness_text", "市舶舊錄")),
		"base_tax_text": base_tax_txt,
		"effective_tax_text": eff_tax_txt,
		"tax_text": "稅 %s" % eff_tax_txt,
		"tax_rate_bps": tax_bps,
		"specialty_text_zh": "・".join(spec_names) if not spec_names.is_empty() else "無",
		"pop_total": int(demo["pop_total"]),
		"pop_poor": int(demo["pop_poor"]),
		"pop_middle": int(demo["pop_middle"]),
		"pop_elite": int(demo["pop_elite"]),
		"pop_rich": int(demo["pop_rich"]),
		"pop_rich_only": int(demo["pop_rich_only"]),
		"pop_poor_pct": int(demo["pop_poor_pct"]),
		"pop_middle_pct": int(demo["pop_middle_pct"]),
		"pop_mid_pct": int(demo["pop_mid_pct"]),
		"pop_rich_pct": int(demo["pop_rich_pct"]),
		"pop_rich_only_pct": int(demo["pop_rich_only_pct"]),
		"pop_elite_pct": int(demo["pop_elite_pct"]),
		"pop_breakdown_short_zh": String(demo["pop_breakdown_short_zh"]),
	}


func _record_port_population(city_id: String) -> void:
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return
	_port_pop_records[city_id] = {
		"day": _world.current_day(),
		"is_baseline": false,
		"total": sim.total_population(),
		"classes": _port_class_pops(sim),
	}


func merchant_ranking_period_is_full_year() -> bool:
	return _merchant_ring.size() > MERCHANT_RING_DAYS


func _calc_materials_base_value_raw(mats_v: Variant, base_prices: Dictionary, m_scale: int, q_scale: int) -> int:
	if m_scale <= 0 or q_scale <= 0:
		return 0
	var total_bf: Array = BigFrac.zero()
	if mats_v is Array:
		for pair_v in (mats_v as Array):
			if not (pair_v is Array) or (pair_v as Array).size() < 2:
				continue
			var gid: String = String((pair_v as Array)[0])
			var q_raw: int = int((pair_v as Array)[1])
			if q_raw <= 0 or not base_prices.has(gid):
				continue
			var bp_v: Variant = base_prices[gid]
			var bp_bf: Array = BigFrac.from_int_frac(bp_v as PackedInt64Array) if (bp_v is PackedInt64Array) else BigFrac.from_variant(bp_v)
			if bp_bf.is_empty():
				continue
			total_bf = BigFrac.add(total_bf, BigFrac.mul(BigFrac.make_ints(q_raw, q_scale), bp_bf))
	elif mats_v is Dictionary:
		for gid_v in (mats_v as Dictionary).keys():
			var gid2: String = String(gid_v)
			var q_raw2: int = int((mats_v as Dictionary)[gid_v])
			if q_raw2 <= 0 or not base_prices.has(gid2):
				continue
			var bp_v2: Variant = base_prices[gid2]
			var bp_bf2: Array = BigFrac.from_int_frac(bp_v2 as PackedInt64Array) if (bp_v2 is PackedInt64Array) else BigFrac.from_variant(bp_v2)
			if bp_bf2.is_empty():
				continue
			total_bf = BigFrac.add(total_bf, BigFrac.mul(BigFrac.make_ints(q_raw2, q_scale), bp_bf2))
	if BigFrac.sign_of(total_bf) <= 0:
		return 0
	return BigFrac.round_half_to_even_int(BigFrac.mul(total_bf, BigFrac.from_int(m_scale)))


func build_merchant_ranking_data(period_id: String = MERCHANT_PERIOD_YEAR, sort_key: String = MERCHANT_SORT_WEALTH) -> Dictionary:
	if _world == null or _ledger == null or _world.accounting_engine() == null:
		return {"rows": [], "player_rank": 0, "total": 0}
	var cache_key: String = "%d|%s|%s" % [_world.current_tick(), period_id, sort_key]
	if cache_key == _merchant_cache_key and not _merchant_cache.is_empty():
		return _merchant_cache
	var acct_eng: Accounting = _world.accounting_engine()
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var use_year: bool = (period_id == MERCHANT_PERIOD_YEAR)
	var full_year: bool = merchant_ring_has_full_year()
	var base_data: Dictionary = {}
	if use_year and full_year:
		base_data = (_merchant_ring[0] as Dictionary).get("data", {})

	var m_scale: int = maxi(1, money_scale())
	var q_scale: int = maxi(1, qty_scale())
	var build_cat: Dictionary = _world.player_build_catalog()
	var base_prices: Dictionary = build_cat.get("base_prices", {}) as Dictionary
	var h_std_cost_raw: int = int(build_cat.get("housing_cash_cost_raw", 0)) + _calc_materials_base_value_raw(build_cat.get("housing_required_materials_raw", {}), base_prices, m_scale, q_scale)
	var ws_cash_by_tier: Dictionary = build_cat.get("workshop_cash_cost_by_tier_raw", {}) as Dictionary
	var ws_mats_by_tier: Dictionary = build_cat.get("workshop_required_materials_by_tier_raw", {}) as Dictionary
	var ws_std_cost_by_tier: Dictionary = {}
	for t_k in ws_cash_by_tier.keys():
		var t_i: int = int(t_k)
		ws_std_cost_by_tier[t_i] = int(ws_cash_by_tier[t_k]) + _calc_materials_base_value_raw(ws_mats_by_tier.get(t_i, ws_mats_by_tier.get(str(t_i), {})), base_prices, m_scale, q_scale)
	var ind_rules: Dictionary = _world.player_industry_rules()
	var wh_est_fee_raw: int = int(ind_rules.get("outport_warehouse_establish_fee_taels", 0)) * m_scale

	var ship_price_raw_by_type: Dictionary = {}
	var sb_mgr: Shipbuilding = _world.shipbuilding_manager()
	if sb_mgr != null:
		var st_map: Dictionary = sb_mgr.ship_types()
		for st_id_v in st_map.keys():
			var st_spec: Variant = st_map[st_id_v]
			if st_spec is Dictionary and (st_spec as Dictionary).has("effective_reference_price"):
				var eff_if: Variant = (st_spec as Dictionary)["effective_reference_price"]
				var eff_bf: Array = BigFrac.from_int_frac(eff_if as PackedInt64Array) if (eff_if is PackedInt64Array) else BigFrac.from_variant(eff_if)
				if not eff_bf.is_empty():
					ship_price_raw_by_type[String(st_id_v)] = BigFrac.round_half_to_even_int(BigFrac.mul(eff_bf, BigFrac.from_int(m_scale)))

	# 分組：艦隊、艙容、船艦基準造價
	var fleets_by: Dictionary = {}
	for fl_v in _world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		var ok_key: String = "%s:%s" % [String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]), String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])]
		if not fleets_by.has(ok_key):
			fleets_by[ok_key] = {"ships": 0, "cap": 0, "inv": 0, "ship_val": 0, "home": ""}
		var fe: Dictionary = fleets_by[ok_key]
		fe["ships"] = int(fe["ships"]) + fl.ships.size()
		fe["cap"] = int(fe["cap"]) + BigFrac.round_half_to_even_int(BigFrac.from_int_frac(fl.total_cargo_capacity))
		fe["inv"] = int(fe["inv"]) + fl.cargo_hold.total_ex_tax_inventory_value_raw()
		var s_val_add: int = 0
		for sh_v in fl.ships:
			if sh_v is Dictionary:
				s_val_add += int(ship_price_raw_by_type.get(String((sh_v as Dictionary).get("ship_type_id", "")), 0))
		fe["ship_val"] = int(fe["ship_val"]) + s_val_add
		if String(fe["home"]).is_empty() and fl.home_port_id != null:
			fe["home"] = String(fl.home_port_id)

	# 分組：未結案造船訂單預付訂金（在建與預付資本）
	var sb_prepaid_by: Dictionary = {}
	for od_v in _world.list_shipbuilding_orders():
		if not (od_v is Dictionary):
			continue
		var od: Dictionary = od_v as Dictionary
		var ost: String = String(od.get("status", ""))
		if ost != Shipbuilding.STATUS_PENDING \
				and ost != Shipbuilding.STATUS_GATHERING_MATERIALS \
				and ost != Shipbuilding.STATUS_WAITING_SLIPWAY \
				and ost != Shipbuilding.STATUS_BUILDING \
				and ost != Shipbuilding.STATUS_READY_FOR_PICKUP:
			continue
		var buyer_v: Variant = od.get("buyer_account", null)
		if buyer_v is Array and (buyer_v as Array).size() >= 2:
			var bk: String = "%s:%s" % [String((buyer_v as Array)[0]), String((buyer_v as Array)[1])]
			sb_prepaid_by[bk] = int(sb_prepaid_by.get(bk, 0)) + int(od.get("prepaid_price_raw", 0))

	var housing_by: Dictionary = {}
	var workshop_by: Dictionary = {}
	var prop_fixed_by: Dictionary = {}
	var constr_cip_by: Dictionary = {}
	var wh_by: Dictionary = {}
	var wh_inv_by: Dictionary = {}
	var gov_titles_by: Dictionary = {}
	var owner_ids: Array = []
	for tid_r in _trader_archetypes_by_id.keys():
		var tid_s: String = String(tid_r)
		if _world.has_method("is_official_staple_trader") and bool(_world.is_official_staple_trader(tid_s)):
			continue
		owner_ids.append(tid_s)
	owner_ids.sort()
	owner_ids.append(_player_id)
	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		var csim: SingleCitySimulation = _world.get_city(cid)
		if csim == null:
			continue
		for hb_v in csim.housing_buildings():
			var hb: SingleCitySimulation.HousingBuildingSpec = hb_v
			if hb.owner_account.size() >= 2:
				var hk: String = "%s:%s" % [String(hb.owner_account[0]), String(hb.owner_account[1])]
				housing_by[hk] = int(housing_by.get(hk, 0)) + 1
				prop_fixed_by[hk] = int(prop_fixed_by.get(hk, 0)) + h_std_cost_raw
		for ws_v in csim.workshops():
			var ws: SingleCitySimulation.WorkshopState = ws_v
			if ws.owner_account.size() >= 2:
				var wk: String = "%s:%s" % [String(ws.owner_account[0]), String(ws.owner_account[1])]
				workshop_by[wk] = int(workshop_by.get(wk, 0)) + 1
				prop_fixed_by[wk] = int(prop_fixed_by.get(wk, 0)) + int(ws_std_cost_by_tier.get(ws.tier, ws_std_cost_by_tier.get(1, 0)))
		var cm: RefCounted = csim.construction_manager() if csim.has_method("construction_manager") else null
		if cm != null and cm.has_method("list_projects"):
			for proj_v in cm.list_projects():
				var p_st: String = ""
				var p_owner: Variant = null
				var p_cash: int = 0
				var p_deliv: Variant = []
				if proj_v is Dictionary:
					var pd: Dictionary = proj_v as Dictionary
					p_st = String(pd.get("status", ""))
					p_owner = pd.get("owner_account", null)
					p_cash = int(pd.get("cash_cost_raw", 0))
					p_deliv = pd.get("delivered_materials", [])
				elif proj_v is Object:
					var po: Object = proj_v as Object
					p_st = String(po.get("status"))
					p_owner = po.get("owner_account")
					p_cash = int(po.get("cash_cost_raw"))
					p_deliv = po.get("delivered_materials")
				if p_st == Construction.STATUS_COMPLETED:
					continue
				if p_owner is Array and (p_owner as Array).size() >= 2:
					var ck: String = "%s:%s" % [String((p_owner as Array)[0]), String((p_owner as Array)[1])]
					var mat_val: int = _calc_materials_base_value_raw(p_deliv, base_prices, m_scale, q_scale)
					constr_cip_by[ck] = int(constr_cip_by.get(ck, 0)) + p_cash + mat_val
		for oid_v in owner_ids:
			var oid: String = String(oid_v)
			var is_p_wh: bool = (oid == _player_id)
			var wh: Warehouse = _world.get_merchant_warehouse(
				Warehouse.OwnerType.PLAYER if is_p_wh else Warehouse.OwnerType.TRADER, cid, oid
			)
			if wh != null:
				var wkey: String = ("%s:%s" % [String(player_account_ref()[0]), oid]) if is_p_wh else ("%s:%s" % [trader_type, oid])
				wh_by[wkey] = int(wh_by.get(wkey, 0)) + 1
				wh_inv_by[wkey] = int(wh_inv_by.get(wkey, 0)) + wh.total_accounting_inventory_value_raw()
		if is_polity_governance_active():
			var gh: Variant = _world.polity_governance().call("governor_of_city", cid)
			if gh is Array and (gh as Array).size() >= 2:
				var gk: String = "%s:%s" % [String((gh as Array)[0]), String((gh as Array)[1])]
				if not gov_titles_by.has(gk):
					gov_titles_by[gk] = []
				(gov_titles_by[gk] as Array).append(city_governor_title_zh(cid))
	var rows: Array = []
	for oid_v2 in owner_ids:
		var oid2: String = String(oid_v2)
		var is_player: bool = (oid2 == _player_id)
		var acct_ref: Array = player_account_ref() if is_player else [trader_type, oid2]
		var okey: String = "%s:%s" % [String(acct_ref[0]), String(acct_ref[1])]
		var oidx2: int = _player_account_idx if is_player else _ledger.find_account(Ledger.AccountType.TRADER, oid2)
		var cash_raw: int = _ledger.balance_of(oidx2) if oidx2 >= 0 else 0
		var fe2: Dictionary = fleets_by.get(okey, {"ships": 0, "cap": 0, "inv": 0, "ship_val": 0, "home": ""})
		var bucket: Accounting.PnLBucket = acct_eng.account_bucket_of(acct_ref)
		var rev_raw: int = bucket.total_revenue_raw()
		var net_raw: int = bucket.operating_net_profit_raw()
		if use_year and full_year:
			var bd: Array = base_data.get(oid2, [0, 0])
			rev_raw -= int(bd[0])
			net_raw -= int(bd[1])
		var wh_cnt: int = int(wh_by.get(okey, 0))
		var hs_cnt: int = int(housing_by.get(okey, 0))
		var ws_cnt: int = int(workshop_by.get(okey, 0))
		var wealth_liquid_raw: int = cash_raw + int(fe2["inv"]) + int(wh_inv_by.get(okey, 0))
		var wealth_cip_raw: int = int(sb_prepaid_by.get(okey, 0)) + int(constr_cip_by.get(okey, 0))
		var outport_wh_cap_raw: int = maxi(0, wh_cnt - 1) * wh_est_fee_raw
		var wealth_fixed_raw: int = int(fe2["ship_val"]) + outport_wh_cap_raw + int(prop_fixed_by.get(okey, 0))
		var wealth_raw: int = wealth_liquid_raw + wealth_cip_raw + wealth_fixed_raw
		var home_pid: String = _player_home_port_id if is_player else String(fe2["home"])
		var title_txt: String = NO_VALUE_DASH
		if is_player:
			title_txt = String(get_player_prestige_ui_data().get("title_zh", NO_VALUE_DASH))
		elif gov_titles_by.has(okey):
			title_txt = "、".join(PackedStringArray(gov_titles_by[okey] as Array))
		rows.append({
			"owner_id": oid2,
			"is_player": is_player,
			"name_zh": player_display_name() if is_player else trader_short_name(oid2),
			"home_port_zh": node_name_zh(home_pid) if not home_pid.is_empty() else NO_VALUE_DASH,
			"circle_zh": city_trade_circle_name_zh(home_pid) if not home_pid.is_empty() else NO_VALUE_DASH,
			"home_zh": ("%s（%s）" % [node_name_zh(home_pid), city_trade_circle_name_zh(home_pid)]) if not home_pid.is_empty() else NO_VALUE_DASH,
			"wealth_raw": wealth_raw,
			"wealth_liquid_raw": wealth_liquid_raw,
			"wealth_cip_raw": wealth_cip_raw,
			"wealth_fixed_raw": wealth_fixed_raw,
			"revenue_raw": rev_raw,
			"net_raw": net_raw,
			"ships": int(fe2["ships"]),
			"capacity": int(fe2["cap"]),
			"warehouses": wh_cnt,
			"workshops": ws_cnt,
			"housings": hs_cnt,
			"assets_count": wh_cnt + ws_cnt + hs_cnt,
			"title_text": title_txt,
		})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ka: int = _merchant_sort_value(a, sort_key)
		var kb: int = _merchant_sort_value(b, sort_key)
		if ka != kb:
			return ka > kb
		if int(a["wealth_raw"]) != int(b["wealth_raw"]):
			return int(a["wealth_raw"]) > int(b["wealth_raw"])
		return String(a["owner_id"]) < String(b["owner_id"]))
	var p_rank: int = 0
	for i in range(rows.size()):
		var rd: Dictionary = rows[i]
		rd["rank"] = i + 1
		rd["wealth_text"] = format_money_raw(int(rd["wealth_raw"]), HUD_SILVER_DECIMALS)
		rd["revenue_text"] = format_money_raw(int(rd["revenue_raw"]), HUD_SILVER_DECIMALS)
		rd["net_text"] = format_signed_money_raw(int(rd["net_raw"]), HUD_SILVER_DECIMALS)
		rd["ship_count_text"] = format_int_comma(int(rd["ships"]))
		rd["capacity_text"] = format_int_comma(int(rd["capacity"]))
		rd["fleet_text"] = "%s艘 %s格" % [format_int_comma(int(rd["ships"])), format_int_comma(int(rd["capacity"]))]
		rd["assets_text"] = "棧 %s 坊 %s 居 %s" % [str(rd["warehouses"]), str(rd["workshops"]), str(rd["housings"])]
		if bool(rd["is_player"]):
			p_rank = i + 1
	var note: String = ""
	if use_year and not full_year:
		note = "未滿一年，依開局至今計算"
	_merchant_cache = {
		"rows": rows,
		"player_rank": p_rank,
		"total": rows.size(),
		"period_id": period_id,
		"sort_key": sort_key,
		"period_note": note,
		"rank_text": "本號位列：第 %d 名（共 %d 家）" % [p_rank, rows.size()],
	}
	_merchant_cache_key = cache_key
	return _merchant_cache


func merchant_ring_has_full_year() -> bool:
	return _merchant_ring.size() > MERCHANT_RING_DAYS


func merchant_ring_size() -> int:
	return _merchant_ring.size()


func _merchant_sort_value(row: Dictionary, sort_key: String) -> int:
	match sort_key:
		MERCHANT_SORT_REVENUE:
			return int(row["revenue_raw"])
		MERCHANT_SORT_NET:
			return int(row["net_raw"])
		MERCHANT_SORT_FLEET:
			return int(row["capacity"])
		MERCHANT_SORT_ASSETS:
			return int(row["assets_count"])
	return int(row["wealth_raw"])


# ---- G12／G39-W1B：海疆港誌（開局基準快照＋三階層人口＋實質港稅）----
func build_port_gazetteer_data(sort_key: String = GAZETTE_SORT_POP) -> Dictionary:
	var rows: Array = []
	if _world == null:
		return {"rows": rows, "sort_key": sort_key}
	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		var intel: Dictionary = _get_best_broker_intel_snapshot(cid)
		var is_live: bool = bool(intel.get("is_live", false))
		var tier: int = VISIBILITY_TIER_LIVE if is_live else VISIBILITY_TIER_KNOWN
		var is_deep_p: bool = (city_harbor_depth(cid) == "deep")
		var depth_zh: String = "深水港" if is_deep_p else "淺水港"
		var depth_short: String = "深水" if is_deep_p else "淺水"
		var spec_list: Array = city_specialty_goods_summary(cid)
		var specs: PackedStringArray = PackedStringArray()
		for sp_v in spec_list:
			specs.append(String((sp_v as Dictionary).get("name_zh", "")))
		var sy_insp: Dictionary = _world.inspect_shipyard(cid)
		var sy_snap: Dictionary = sy_insp.get("snapshot", {}) if bool(sy_insp.get("ok", false)) else {}
		var sy_tier: String = String(sy_snap.get("tier", "small"))
		var sy_full_lbl: String = String(SHIPYARD_TIER_SHORT_LABELS.get(sy_tier, "小型船塢"))
		var sy_short_lbl: String = "無"
		if sy_tier == "large":
			sy_short_lbl = "大型"
		elif sy_tier == "medium":
			sy_short_lbl = "中型"
		elif sy_tier == "small":
			sy_short_lbl = "小型"
		var demo: Dictionary = build_port_demographics_snapshot(cid)
		var tax_bps: int = _snapshot_effective_trade_tax_bps(cid)
		var tax_txt: String = city_effective_trade_tax_text(cid)
		var age_txt: String = String(intel.get("freshness_text", "市舶舊錄"))
		var row: Dictionary = {
			"city_id": cid,
			"name_zh": node_name_zh(cid),
			"circle_zh": city_trade_circle_name_zh(cid),
			"tier": tier,
			"known": true,
			"is_known": true,
			"is_live": is_live,
			"is_baseline": bool(intel.get("is_baseline", false)),
			"depth_zh": depth_zh,
			"depth_short": depth_short,
			"shipyard_short": sy_short_lbl,
			"specialty_goods": spec_list,
			"specialty_text": "、".join(specs) if not specs.is_empty() else NO_VALUE_DASH,
			"has_warehouse": _world.get_player_warehouse(cid, _player_id) != null,
			"has_housing": false,
			"has_workshop": false,
			"pop_total": int(demo["pop_total"]),
			"pop_poor": int(demo["pop_poor"]),
			"pop_middle": int(demo["pop_middle"]),
			"pop_elite": int(demo["pop_elite"]),
			"pop_rich": int(demo["pop_rich"]),
			"pop_classes": demo["pop_classes"],
			"pop_poor_pct": int(demo["pop_poor_pct"]),
			"pop_middle_pct": int(demo["pop_middle_pct"]),
			"pop_rich_pct": int(demo["pop_rich_pct"]),
			"pop_breakdown_short_zh": String(demo["pop_breakdown_short_zh"]),
			"rich_count": int(demo["pop_rich"]),
			"tax_rate_bps": tax_bps,
			"tax_raw_sort": tax_bps,
			"tax_text": tax_txt,
			"facility_text": "%s　%s" % [depth_zh, sy_full_lbl],
			"age_text": age_txt,
			"freshness_text": age_txt,
			"pop_text": format_int_comma(int(demo["pop_total"])),
		}
		for hb_v in sim.housing_buildings():
			if _is_player_owner_acct((hb_v as SingleCitySimulation.HousingBuildingSpec).owner_account):
				row["has_housing"] = true
		for ws_v in sim.workshops():
			if _is_player_owner_acct((ws_v as SingleCitySimulation.WorkshopState).owner_account):
				row["has_workshop"] = true
		rows.append(row)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if sort_key == GAZETTE_SORT_NAME:
			return String(a["name_zh"]) < String(b["name_zh"])
		if sort_key == GAZETTE_SORT_TAX_ASC:
			var ta: int = int(a["tax_rate_bps"])
			var tb: int = int(b["tax_rate_bps"])
			if ta != tb:
				return ta < tb
			return String(a["city_id"]) < String(b["city_id"])
		var ka: int = _gazette_sort_value(a, sort_key)
		var kb: int = _gazette_sort_value(b, sort_key)
		if ka != kb:
			return ka > kb
		return String(a["city_id"]) < String(b["city_id"]))
	return {"rows": rows, "sort_key": sort_key}


func _gazette_sort_value(row: Dictionary, sort_key: String) -> int:
	match sort_key:
		GAZETTE_SORT_POP_POOR:
			return int(row.get("pop_poor", 0))
		GAZETTE_SORT_POP_MIDDLE:
			return int(row.get("pop_middle", 0))
		GAZETTE_SORT_POP_RICH, GAZETTE_SORT_RICH:
			return int(row.get("pop_rich", row.get("rich_count", 0)))
		GAZETTE_SORT_TAX, GAZETTE_SORT_TAX_ASC:
			return int(row.get("tax_rate_bps", row.get("tax_raw_sort", 0)))
		GAZETTE_SORT_POP_TOTAL, GAZETTE_SORT_POP:
			return int(row.get("pop_total", 0))
	return int(row.get("pop_total", 0))


func build_port_info_popup_data(city_id: String) -> Dictionary:
	if _world == null:
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var depth: String = city_harbor_depth(city_id)
	var is_deep: bool = (depth == "deep")
	var sy_insp: Dictionary = _world.inspect_shipyard(city_id)
	var sy_snap: Dictionary = sy_insp.get("snapshot", {}) if bool(sy_insp.get("ok", false)) else {}
	var sy_tier: String = String(sy_snap.get("tier", "small"))
	var intel: Dictionary = _get_best_broker_intel_snapshot(city_id)
	var is_live: bool = bool(intel.get("is_live", false))
	var tier: int = VISIBILITY_TIER_LIVE if is_live else VISIBILITY_TIER_KNOWN
	var can_enter: bool = is_live
	var age_days: int = int(intel.get("age_days", 0))
	var freshness_txt: String = String(intel.get("freshness_text", "市舶舊錄"))
	var intel_status_text: String = "" if is_live else freshness_txt

	var demo: Dictionary = build_port_demographics_snapshot(city_id)
	var pop: int = int(demo["pop_total"])
	var pop_text: String = "%s 人" % format_int_comma(pop) if is_live else "%s 人（%s）" % [format_int_comma(pop), freshness_txt]
	var base_tax_txt: String = city_trade_tax_text(city_id)
	var eff_tax_txt: String = city_effective_trade_tax_text(city_id)
	var tax_bps: int = _snapshot_effective_trade_tax_bps(city_id)
	var urgent: Array = []
	var p_fleets: Array = []
	var m_cnt: int = -1
	var is_p_mayor: bool = false
	var gov_holder: Variant = _world.polity_governance().call("governor_of_city", city_id) if is_polity_governance_active() else sim.governor_account()
	var gov_disp: String = "待親訪確認"
	if _is_global_broadcast_buy_orders_enabled():
		urgent = port_active_buy_orders_summary(city_id)
	if can_enter:
		if not _is_global_broadcast_buy_orders_enabled():
			urgent = port_active_buy_orders_summary(city_id)
		var grp: Dictionary = fleets_by_discrete_node().get(city_id, {"player_fleets": [], "merchant_fleets": [], "hostile_fleets": []})
		for fl_v in grp.get("player_fleets", []):
			var fl: Fleet.FleetInstance = fl_v
			if fl != null and fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == city_id:
				p_fleets.append({
					"fleet_id": fl.fleet_id,
					"display_name": fleet_display_name(fl),
				})
		m_cnt = 0
		for mfl_v in grp.get("merchant_fleets", []):
			var mfl: Fleet.FleetInstance = mfl_v
			if mfl != null and mfl.status == Fleet.STATUS_DOCKED and String(mfl.current_port_id) == city_id:
				m_cnt += 1
		if gov_holder is Array:
			var ga: Array = gov_holder as Array
			if ga.size() >= 2 and String(ga[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and String(ga[1]) == _player_id:
				is_p_mayor = true
		gov_disp = _municipal_account_display_name(gov_holder)

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"gov_name_zh": city_government_name_zh(city_id),
		"local_polity_label": city_local_polity_label(city_id),
		"trade_circle_id": city_trade_circle_id(city_id),
		"trade_circle_name_zh": city_trade_circle_name_zh(city_id),
		"governor_title_zh": city_governor_title_zh(city_id),
		"specialty_goods": city_specialty_goods_summary(city_id),
		"governor_display_name": gov_disp,
		"is_player_mayor": is_p_mayor,
		"is_player_governor": is_p_mayor,
		"harbor_depth": depth,
		"depth_label": "深水港" if is_deep else "淺水港",
		"depth_short": "港：深" if is_deep else "港：淺",
		"shipyard_tier": sy_tier,
		"shipyard_tier_zh": String(SHIPYARD_TIER_SHORT_LABELS.get(sy_tier, "小型船塢")),
		"tax_text": base_tax_txt,
		"base_tax_text": base_tax_txt,
		"effective_tax_text": eff_tax_txt,
		"tax_rate_bps": tax_bps,
		"population": pop,
		"pop_total": pop,
		"pop_poor": int(demo["pop_poor"]),
		"pop_middle": int(demo["pop_middle"]),
		"pop_elite": int(demo["pop_elite"]),
		"pop_rich": int(demo["pop_rich"]),
		"pop_rich_only": int(demo["pop_rich_only"]),
		"pop_poor_pct": int(demo["pop_poor_pct"]),
		"pop_middle_pct": int(demo["pop_middle_pct"]),
		"pop_mid_pct": int(demo["pop_mid_pct"]),
		"pop_rich_pct": int(demo["pop_rich_pct"]),
		"pop_rich_only_pct": int(demo["pop_rich_only_pct"]),
		"pop_elite_pct": int(demo["pop_elite_pct"]),
		"pop_breakdown_short_zh": String(demo["pop_breakdown_short_zh"]),
		"population_text": pop_text,
		"urgent_orders": urgent,
		"has_urgent": not urgent.is_empty(),
		"docked_player_fleets": p_fleets,
		"docked_merchant_count": m_cnt,
		"has_player_warehouse": _world.get_player_warehouse(city_id, _player_id) != null,
		"known": true,
		"is_known": true,
		"is_live": is_live,
		"is_baseline": bool(intel.get("is_baseline", false)),
		"visibility_tier": tier,
		"can_enter_city": can_enter,
		"intel_age_days": age_days,
		"freshness_text": freshness_txt,
		"intel_status_text": intel_status_text,
	}


func fleet_active_route_node_path(fl: Fleet.FleetInstance) -> Array:
	if fl == null or fl.status != Fleet.STATUS_SAILING or not (fl.voyage is Dictionary):
		return []
	var voy: Dictionary = fl.voyage as Dictionary
	var route: Dictionary = voy.get("route", {})
	var np_v: Variant = route.get("node_path", [])
	if np_v is Array:
		return (np_v as Array).duplicate()
	return []


const BAND_DISPLAY_LABELS: PackedStringArray = [
	"貨源極缺", "供需偏緊", "供需均衡", "貨源寬裕", "貨源充裕",
]


static func _fnv1a_31(s: String, seed_val: int) -> int:
	var h: int = (2166136261 ^ (seed_val & 0x7FFFFFFF)) & 0x7FFFFFFF
	var bs: PackedByteArray = s.to_utf8_buffer()
	for b in bs:
		h = ((h ^ int(b)) * 16777619) & 0x7FFFFFFF
	h = ((h ^ (h >> 15)) * 2246822519) & 0x7FFFFFFF
	h = ((h ^ (h >> 13)) * 3266489917) & 0x7FFFFFFF
	h = (h ^ (h >> 16)) & 0x7FFFFFFF
	return h


func _warmup_initial_30day_price_history() -> void:
	if _world == null:
		return
	var max_pre_days: int = maxi(1, PRICE_HISTORY_MAX_DAYS - 1)
	var m_scale: int = money_scale()
	var seed_v: int = _effective_seed
	for cid_s in _world.list_city_ids():
		var cid: String = String(cid_s)
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		var mkt: Market = sim.market()
		var city_hist: Dictionary = {}
		for g_v in _active_goods_list:
			var gid: String = String((g_v as Dictionary)["good_id"])
			var mkt_bf: Array = BigFrac.from_int_frac(mkt.current_price(gid))
			var day0_raw: int = maxi(1, BigFrac.round_half_to_even_int(BigFrac.mul(mkt_bf, BigFrac.from_int(m_scale))))
			var amp_bp: int = 400 + (_fnv1a_31("%s:%s:amp" % [cid, gid], seed_v) % 801)
			var max_dev_raw: int = maxi(1, (day0_raw * amp_bp) / 10000)
			var lo_raw: int = maxi(1, day0_raw - max_dev_raw)
			var hi_raw: int = day0_raw + max_dev_raw
			var step_cap: int = maxi(1, (max_dev_raw * 35) / 100)
			var rev_pts: Array = []
			var cur_raw: int = day0_raw
			for back_step in range(1, max_pre_days + 1):
				var day_idx: int = -back_step
				var h_val: int = _fnv1a_31("%s:%s:%d" % [cid, gid, day_idx], seed_v)
				var delta: int = (h_val % (step_cap * 2 + 1)) - step_cap
				if cur_raw > day0_raw + (max_dev_raw / 2) and delta > 0:
					delta = -delta
				elif cur_raw < day0_raw - (max_dev_raw / 2) and delta < 0:
					delta = -delta
				cur_raw = clampi(cur_raw + delta, lo_raw, hi_raw)
				rev_pts.append({
					"day": day_idx,
					"market_price_raw": cur_raw,
					"owner_price_raw": -1,
				})
			rev_pts.reverse()
			city_hist[gid] = rev_pts
		_price_history_by_city[cid] = city_hist


func record_daily_price_snapshot() -> void:
	if _world == null:
		return
	var cur_day: int = _world.current_day()
	if cur_day == _last_price_history_day:
		return
	_last_price_history_day = cur_day
	var max_days: int = PRICE_HISTORY_MAX_DAYS
	var m_scale: int = money_scale()
	var bi_v: Variant = _built.get("broker_intel", null)
	var own_snap_map: Dictionary = {}
	if bi_v != null and (bi_v is BrokerIntel):
		own_snap_map = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref)

	for cid_s in _world.list_city_ids():
		var cid: String = String(cid_s)
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		var mkt: Market = sim.market()
		var is_live: bool = has_live_port_access(cid)
		var own_intel: TraderIntel.CityMarketIntel = own_snap_map.get(cid, null) as TraderIntel.CityMarketIntel
		if not _price_history_by_city.has(cid):
			_price_history_by_city[cid] = {}
		var city_hist: Dictionary = _price_history_by_city[cid]
		for g_v in _active_goods_list:
			var gid: String = String((g_v as Dictionary)["good_id"])
			var mkt_bf: Array = BigFrac.from_int_frac(mkt.current_price(gid))
			var mkt_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(mkt_bf, BigFrac.from_int(m_scale)))
			var own_raw: int = -1
			if own_intel != null:
				var own_bf: Array = own_intel.current_price_big(gid)
				if not own_bf.is_empty():
					own_raw = BigFrac.round_half_to_even_int(BigFrac.mul(own_bf, BigFrac.from_int(m_scale)))
			if not city_hist.has(gid):
				city_hist[gid] = []
			var pts: Array = city_hist[gid]
			pts.append({
				"day": cur_day,
				"market_price_raw": mkt_raw,
				"owner_price_raw": own_raw,
			})
			while pts.size() > max_days:
				pts.remove_at(0)
		# G37 REQ-37.3：嚴格解耦寫入與讀取——僅在擁有即時駐守/商棧權限時同步玩家已抄錄副本
		if is_live:
			_price_history_copied_by_city[cid] = city_hist.duplicate(true)


func get_price_history(city_id: String, good_id: String) -> Array:
	if _world != null and _world.current_day() != _last_price_history_day:
		record_daily_price_snapshot()
	if has_live_port_access(city_id):
		var live_city_hist: Dictionary = _price_history_by_city.get(city_id, {})
		if not live_city_hist.is_empty():
			_price_history_copied_by_city[city_id] = live_city_hist.duplicate(true)
			var live_pts: Array = live_city_hist.get(good_id, [])
			return live_pts.duplicate(true)
		return []
	var copied_hist: Dictionary = _price_history_copied_by_city.get(city_id, {})
	if copied_hist.is_empty():
		return []
	var copied_pts: Array = copied_hist.get(good_id, [])
	return copied_pts.duplicate(true)


func good_base_price_bf(good_id: String) -> Array:
	var g: Dictionary = _goods_meta_by_id.get(good_id, {})
	if g.is_empty() or not g.has("base_price"):
		return BigFrac.zero()
	return BigFrac.from_variant(g["base_price"])


func compute_max_warehouse_buy_units(city_id: String, good_id: String) -> int:
	if _world == null:
		return 0
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return 0
	var qs: int = qty_scale()
	var mkt: Market = sim.market()
	var hi: int = maxi(0, mkt.max_buyable_quantity(good_id)) / qs
	if hi <= 0:
		return 0
	var silver_raw: int = maxi(0, player_silver_raw())
	if silver_raw <= 0:
		return 0
	Int128Math.clear_error()
	var lo: int = 0
	while lo < hi:
		var mid: int = lo + ((hi - lo + 1) >> 1)
		var q: Dictionary = mkt.quote_buy(good_id, mid * qs, player_account_ref())
		if q.is_empty():
			Int128Math.clear_error()
			hi = mid - 1
			continue
		var total_pay_raw: int = -int(q["net_cash_delta_raw"])
		if total_pay_raw <= silver_raw:
			lo = mid
		else:
			hi = mid - 1
	Int128Math.clear_error()
	return maxi(0, lo)


func preview_warehouse_sell(city_id: String, good_id: String, units: int) -> Dictionary:
	if _world == null or units <= 0:
		return {"ok": false, "error": "賣出數量須大於 0"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "error": "找不到指定港口"}
	Int128Math.clear_error()
	var qty_raw_v: int = units * qty_scale()
	var q: Dictionary = sim.market().quote_sell(good_id, qty_raw_v, player_account_ref())
	if q.is_empty():
		var err_s: String = Int128Math.take_error()
		return {"ok": false, "error": "商棧賣出試算失敗（%s）" % err_s}
	Int128Math.clear_error()
	return {
		"ok": true,
		"qty_raw": qty_raw_v,
		"trade_amount_raw": int(q["trade_amount_raw"]),
		"tax_amount_raw": int(q["tax_amount_raw"]),
		"net_cash_raw": int(q["net_cash_delta_raw"]),
	}


func execute_warehouse_buy(city_id: String, good_id: String, units: int) -> Dictionary:
	if _world == null or units <= 0 or _player_account_idx < 0:
		return {"ok": false, "error": "無效商棧買入參數"}
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	if wh == null:
		return {"ok": false, "error": "本港尚未設立本號商棧"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "error": "找不到指定港口"}
	var st_before_wb: int = _player_standing_pts_for_city(city_id)
	Int128Math.clear_error()
	var rcpt: Dictionary = sim.market().buy_from_city(
		_world.active_round_index(),
		_player_account_idx,
		good_id,
		units * qty_scale(),
		wh,
		null
	)
	if rcpt.is_empty() or Int128Math.last_error != "":
		var err_s: String = Int128Math.take_error()
		return {"ok": false, "error": "商棧直購失敗（%s）" % err_s}
	var acc_r: Dictionary = _world.accounting_engine().consume_events(rcpt.get("accounting_events", []))
	if not bool(acc_r.get("ok", false)):
		return acc_r
	_log_player_trade_from_market_rcpt(city_id, good_id, "buy", "warehouse", rcpt, st_before_wb)
	check_trade_circle_tier_ups(false)
	return {"ok": true, "receipt": rcpt}


func execute_warehouse_sell(city_id: String, good_id: String, units: int) -> Dictionary:
	if _world == null or units <= 0 or _player_account_idx < 0:
		return {"ok": false, "error": "無效商棧賣出參數"}
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	if wh == null:
		return {"ok": false, "error": "本港尚未設立本號商棧"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "error": "找不到指定港口"}
	var qty_raw_v: int = units * qty_scale()
	if wh.quantity_of(good_id) < qty_raw_v:
		return {"ok": false, "error": "商棧存貨不足"}
	var gp_before: int = _player_port_gross_profit_raw(city_id)
	var st_before_ws: int = _player_standing_pts_for_city(city_id)
	Int128Math.clear_error()
	var rcpt: Dictionary = sim.market().sell_to_city(
		_world.active_round_index(),
		_player_account_idx,
		good_id,
		qty_raw_v,
		wh,
		false
	)
	if rcpt.is_empty() or Int128Math.last_error != "":
		var err_s: String = Int128Math.take_error()
		return {"ok": false, "error": "商棧直售失敗（%s）" % err_s}
	var acc_r: Dictionary = _world.accounting_engine().consume_events(rcpt.get("accounting_events", []))
	if not bool(acc_r.get("ok", false)):
		return acc_r
	_record_foreign_sell_profit_check(city_id, gp_before)
	_log_player_trade_from_market_rcpt(city_id, good_id, "sell", "warehouse", rcpt, st_before_ws)
	check_trade_circle_tier_ups(false)
	return {"ok": true, "receipt": rcpt}


func compute_effective_channel_quotes(
		city_id: String,
		fleet_or_null: Variant,
		channel: String,
		good_id: String,
		batch_size: int) -> Dictionary:
	var qs: int = qty_scale()
	var m_scale: int = money_scale()
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id) if _world != null else null
	var fl: Fleet.FleetInstance = fleet_or_null as Fleet.FleetInstance if (fleet_or_null is Fleet.FleetInstance) else null
	var fl_ok: bool = (fl != null and fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == city_id)

	var left_max: int = 0
	var left_eff: int = 0
	var left_tot: int = 0
	var left_top: String = "買入：暫不可買"
	var left_sub: String = "—"
	var left_disable_reason: String = ""

	var right_max: int = 0
	var right_eff: int = 0
	var right_tot: int = 0
	var right_top: String = "賣出：無持貨"
	var right_sub: String = "—"
	var right_disable_reason: String = ""

	var sim: SingleCitySimulation = _world.get_city(city_id) if _world != null else null
	var mkt_stock_units: int = 0
	if sim != null:
		mkt_stock_units = maxi(0, sim.market().max_buyable_quantity(good_id)) / maxi(1, qs)

	if channel == CHANNEL_MARKET_SHIP:
		if fl_ok:
			left_max = compute_max_buy_units(fl, city_id, good_id)
			left_eff = left_max if batch_size <= 0 else mini(batch_size, left_max)
		if left_eff > 0:
			var bpv: Dictionary = preview_buy(city_id, good_id, left_eff)
			if bool(bpv.get("ok", false)):
				left_tot = int(bpv["total_cost_raw"])
				var bu_bf: Array = BigFrac.div(BigFrac.make_ints(left_tot, m_scale), BigFrac.from_int(left_eff))
				left_top = "買入：%s 兩" % format_money_raw(left_tot, HUD_SILVER_DECIMALS)
				left_sub = "單價 %s 兩（%d 件）" % [format_frac_decimal(bu_bf, HUD_SILVER_DECIMALS), left_eff]
			else:
				left_eff = 0
		if left_eff <= 0:
			if not fl_ok:
				left_disable_reason = "本港暫無停泊我方船隊"
			elif mkt_stock_units <= 0:
				left_disable_reason = "本港目前無現貨"
			elif _fleet_free_units_for_good(fl, good_id) <= 0:
				left_disable_reason = "船艙剩餘空間不足"
			else:
				left_disable_reason = "本號銀兩不足"
			left_top = "買入：暫不可買"
			left_sub = left_disable_reason

		if fl_ok:
			right_max = maxi(0, fl.cargo_hold.quantity_of(good_id)) / qs
			right_eff = right_max if batch_size <= 0 else mini(batch_size, right_max)
		if right_eff > 0:
			var spv: Dictionary = preview_unified_sell(city_id, fl, good_id, right_eff * qs)
			if bool(spv.get("ok", false)):
				right_tot = int(spv.get("net_cash_raw", 0))
				var su_bf: Array = BigFrac.div(BigFrac.make_ints(right_tot, m_scale), BigFrac.from_int(right_eff))
				right_top = "賣出：%s 兩" % format_money_raw(right_tot, HUD_SILVER_DECIMALS)
				right_sub = "單價 %s 兩（%d 件）" % [format_frac_decimal(su_bf, HUD_SILVER_DECIMALS), right_eff]
			else:
				right_eff = 0
		if right_eff <= 0:
			if not fl_ok:
				right_disable_reason = "本港暫無停泊我方船隊"
			else:
				right_disable_reason = "船艙未持有此貨"
			right_top = "賣出：暫不可售"
			right_sub = right_disable_reason

	elif channel == CHANNEL_MARKET_WH:
		if wh != null:
			left_max = compute_max_warehouse_buy_units(city_id, good_id)
			left_eff = left_max if batch_size <= 0 else mini(batch_size, left_max)
		if left_eff > 0:
			var wbpv: Dictionary = preview_buy(city_id, good_id, left_eff)
			if bool(wbpv.get("ok", false)):
				left_tot = int(wbpv["total_cost_raw"])
				var wbu_bf: Array = BigFrac.div(BigFrac.make_ints(left_tot, m_scale), BigFrac.from_int(left_eff))
				left_top = "買入：%s 兩" % format_money_raw(left_tot, HUD_SILVER_DECIMALS)
				left_sub = "單價 %s 兩（%d 件）" % [format_frac_decimal(wbu_bf, HUD_SILVER_DECIMALS), left_eff]
			else:
				left_eff = 0
		if left_eff <= 0:
			if wh == null:
				left_disable_reason = "本港尚未設立本號商棧"
			elif mkt_stock_units <= 0:
				left_disable_reason = "本港目前無現貨"
			else:
				left_disable_reason = "本號銀兩不足"
			left_top = "買入：暫不可買"
			left_sub = left_disable_reason

		if wh != null:
			right_max = maxi(0, wh.quantity_of(good_id)) / qs
			right_eff = right_max if batch_size <= 0 else mini(batch_size, right_max)
		if right_eff > 0:
			var wspv: Dictionary = preview_warehouse_sell(city_id, good_id, right_eff)
			if bool(wspv.get("ok", false)):
				right_tot = int(wspv.get("net_cash_raw", 0))
				var wsu_bf: Array = BigFrac.div(BigFrac.make_ints(right_tot, m_scale), BigFrac.from_int(right_eff))
				right_top = "賣出：%s 兩" % format_money_raw(right_tot, HUD_SILVER_DECIMALS)
				right_sub = "單價 %s 兩（%d 件）" % [format_frac_decimal(wsu_bf, HUD_SILVER_DECIMALS), right_eff]
			else:
				right_eff = 0
		if right_eff <= 0:
			if wh == null:
				right_disable_reason = "本港尚未設立本號商棧"
			else:
				right_disable_reason = "商棧未持有此貨"
			right_top = "賣出：暫不可售"
			right_sub = right_disable_reason

	elif channel == CHANNEL_WH_SHIP:
		var wh_units: int = maxi(0, wh.quantity_of(good_id)) / qs if wh != null else 0
		if fl_ok and wh != null:
			left_max = max_fleet_units_for_transfer(fl, good_id, wh.quantity_of(good_id))
			left_eff = left_max if batch_size <= 0 else mini(batch_size, left_max)
		if left_eff > 0:
			left_top = "裝載上船 →"
			left_sub = "%d 件（免稅）" % left_eff
		else:
			if not fl_ok:
				left_disable_reason = "本港暫無停泊我方船隊"
			elif wh == null:
				left_disable_reason = "本港尚未設立本號商棧"
			elif wh_units <= 0:
				left_disable_reason = "商棧目前無存貨"
			else:
				left_disable_reason = "船艙剩餘空間不足"
			left_top = "裝載上船 →"
			left_sub = left_disable_reason

		if fl_ok and wh != null:
			right_max = maxi(0, fl.cargo_hold.quantity_of(good_id)) / qs
			right_eff = right_max if batch_size <= 0 else mini(batch_size, right_max)
		if right_eff > 0:
			right_top = "← 卸入商棧"
			right_sub = "%d 件（免稅）" % right_eff
		else:
			if not fl_ok:
				right_disable_reason = "本港暫無停泊我方船隊"
			elif wh == null:
				right_disable_reason = "本港尚未設立本號商棧"
			else:
				right_disable_reason = "船艙未持有此貨"
			right_top = "← 卸入商棧"
			right_sub = right_disable_reason

	return {
		"left_max_units": left_max,
		"left_eff_units": left_eff,
		"left_total_raw": left_tot,
		"left_top_text": left_top,
		"left_sub_text": left_sub,
		"left_disable_reason": left_disable_reason,
		"left_enabled": left_eff > 0,
		"right_max_units": right_max,
		"right_eff_units": right_eff,
		"right_total_raw": right_tot,
		"right_top_text": right_top,
		"right_sub_text": right_sub,
		"right_disable_reason": right_disable_reason,
		"right_enabled": right_eff > 0,
	}


func _fleet_free_units_for_good(fl: Fleet.FleetInstance, good_id: String) -> int:
	if fl == null:
		return 0
	var used_bf: Array = fleet_used_cargo_space_big(fl)
	var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
	var rem_bf: Array = BigFrac.sub(cap_bf, used_bf)
	if BigFrac.sign_of(rem_bf) <= 0:
		return 0
	var unit_sp_bf: Array = BigFrac.from_int_frac(good_cargo_space(good_id))
	if BigFrac.sign_of(unit_sp_bf) <= 0:
		return 999999
	return maxi(0, BigFrac.floor_int(BigFrac.div(rem_bf, unit_sp_bf)))


func _partial_fill_reason(city_id: String, fl: Fleet.FleetInstance, channel: String, good_id: String, is_left: bool) -> String:
	var qs: int = maxi(1, qty_scale())
	if channel == CHANNEL_MARKET_SHIP:
		if is_left:
			var sim: SingleCitySimulation = _world.get_city(city_id)
			var mkt_rem: int = maxi(0, sim.market().max_buyable_quantity(good_id)) / qs if sim != null else 0
			if mkt_rem <= 0:
				return "港存已空"
			if _fleet_free_units_for_good(fl, good_id) <= 0:
				return "船艙已滿"
			return "餘銀已盡"
		return "船艙已空"
	elif channel == CHANNEL_MARKET_WH:
		if is_left:
			var sim2: SingleCitySimulation = _world.get_city(city_id)
			var mkt_rem2: int = maxi(0, sim2.market().max_buyable_quantity(good_id)) / qs if sim2 != null else 0
			if mkt_rem2 <= 0:
				return "港存已空"
			return "餘銀已盡"
		return "商棧已空"
	else:
		if is_left:
			var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
			var wh_rem: int = maxi(0, wh.quantity_of(good_id)) / qs if wh != null else 0
			if wh_rem <= 0:
				return "商棧已空"
			return "船艙已滿"
		return "船艙已空"


func execute_market_channel_action(
		city_id: String,
		fleet_id: String,
		channel: String,
		good_id: String,
		is_left_action: bool,
		batch_size: int) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id) if not fleet_id.is_empty() else null
	var q: Dictionary = compute_effective_channel_quotes(city_id, fl, channel, good_id, batch_size)
	var eff_units: int = int(q["left_eff_units"]) if is_left_action else int(q["right_eff_units"])
	if eff_units <= 0:
		var reason_s: String = String(q["left_disable_reason"] if is_left_action else q["right_disable_reason"])
		return {"ok": false, "error": reason_s if not reason_s.is_empty() else "無可執行數量"}
	var qs: int = qty_scale()
	var cash_before: int = player_silver_raw()
	var res: Dictionary = {"ok": false, "error": "未知通道"}
	var g_zh: String = good_name_zh(good_id)
	var is_partial: bool = (batch_size > 0 and eff_units < batch_size)
	var partial_reason: String = ""

	if channel == CHANNEL_MARKET_SHIP:
		if is_left_action:
			var st_before_sb: int = _player_standing_pts_for_city(city_id)
			res = _world.player_buy_for_fleet(fleet_id, good_id, eff_units * qs)
			if bool(res.get("ok", false)):
				if _ai_audit_logger.is_enabled() and res.get("receipt", null) is Dictionary:
					_log_player_trade_from_market_rcpt(city_id, good_id, "buy", "ship", res["receipt"] as Dictionary, st_before_sb)
				var paid_s: String = format_money_raw(cash_before - player_silver_raw(), HUD_SILVER_DECIMALS)
				if is_partial:
					partial_reason = _partial_fill_reason(city_id, fl, channel, good_id, true)
					res["message"] = "實買 %s %d 件（%s，實付 %s 兩）" % [g_zh, eff_units, partial_reason, paid_s]
				else:
					res["message"] = "已買入 %s（%d 件）上船（實付 %s 兩）" % [g_zh, eff_units, paid_s]
		else:
			var gp_before_fs: int = _player_port_gross_profit_raw(city_id)
			var st_before_ss: int = _player_standing_pts_for_city(city_id)
			res = _world.sell_fleet_cargo_at_port(fleet_id, good_id, eff_units * qs)
			if bool(res.get("ok", false)):
				_record_foreign_sell_profit_check(city_id, gp_before_fs)
				if _ai_audit_logger.is_enabled():
					var s_delta_cur: int = _player_standing_pts_for_city(city_id) - st_before_ss
					var m_rcpts: Array = res.get("market_receipts", []) as Array
					var b_rcpts: Array = res.get("buy_order_receipts", []) as Array
					var total_legs: int = m_rcpts.size() + b_rcpts.size()
					var leg_idx: int = 0
					for mr_v in m_rcpts:
						if mr_v is Dictionary:
							leg_idx += 1
							_log_player_trade_from_market_rcpt(city_id, good_id, "sell", "ship", mr_v as Dictionary, st_before_ss + (0 if leg_idx == total_legs else s_delta_cur))
					for br_v in b_rcpts:
						if br_v is Dictionary:
							leg_idx += 1
							_log_player_trade_from_bo_res(city_id, good_id, "urgent_order", br_v as Dictionary, st_before_ss + (0 if leg_idx == total_legs else s_delta_cur))
				var recv_s: String = format_money_raw(player_silver_raw() - cash_before, HUD_SILVER_DECIMALS)
				if is_partial:
					partial_reason = _partial_fill_reason(city_id, fl, channel, good_id, false)
					res["message"] = "實售 %s %d 件（%s，實收 %s 兩）" % [g_zh, eff_units, partial_reason, recv_s]
				else:
					res["message"] = "已售出船艙 %s（%d 件）（實收 %s 兩）" % [g_zh, eff_units, recv_s]
	elif channel == CHANNEL_MARKET_WH:
		if is_left_action:
			res = execute_warehouse_buy(city_id, good_id, eff_units)
			if bool(res.get("ok", false)):
				var paid_s2: String = format_money_raw(cash_before - player_silver_raw(), HUD_SILVER_DECIMALS)
				if is_partial:
					partial_reason = _partial_fill_reason(city_id, fl, channel, good_id, true)
					res["message"] = "實買 %s %d 件入商棧（%s，實付 %s 兩）" % [g_zh, eff_units, partial_reason, paid_s2]
				else:
					res["message"] = "已直購 %s（%d 件）入商棧（實付 %s 兩）" % [g_zh, eff_units, paid_s2]
		else:
			res = execute_warehouse_sell(city_id, good_id, eff_units)
			if bool(res.get("ok", false)):
				var recv_s2: String = format_money_raw(player_silver_raw() - cash_before, HUD_SILVER_DECIMALS)
				if is_partial:
					partial_reason = _partial_fill_reason(city_id, fl, channel, good_id, false)
					res["message"] = "實售商棧 %s %d 件（%s，實收 %s 兩）" % [g_zh, eff_units, partial_reason, recv_s2]
				else:
					res["message"] = "已自商棧直售 %s（%d 件）（實收 %s 兩）" % [g_zh, eff_units, recv_s2]
	elif channel == CHANNEL_WH_SHIP:
		if is_left_action:
			res = _world.player_load_from_warehouse(fleet_id, good_id, eff_units * qs)
			if bool(res.get("ok", false)):
				if is_partial:
					partial_reason = _partial_fill_reason(city_id, fl, channel, good_id, true)
					res["message"] = "實裝 %s %d 件上船（%s，免稅）" % [g_zh, eff_units, partial_reason]
				else:
					res["message"] = "已自商棧裝載 %s（%d 件）上船（免稅）" % [g_zh, eff_units]
		else:
			res = _world.player_unload_to_warehouse(fleet_id, good_id, eff_units * qs)
			if bool(res.get("ok", false)):
				if is_partial:
					partial_reason = _partial_fill_reason(city_id, fl, channel, good_id, false)
					res["message"] = "實卸 %s %d 件入商棧（%s，免稅）" % [g_zh, eff_units, partial_reason]
				else:
					res["message"] = "已卸載 %s（%d 件）入商棧（免稅）" % [g_zh, eff_units]

	if not bool(res.get("ok", false)):
		return res
	res["executed_units"] = eff_units
	res["requested_units"] = batch_size
	res["partial_fill"] = is_partial
	res["partial_reason"] = partial_reason
	res["cash_delta_raw"] = player_silver_raw() - cash_before
	return res


func build_market_counter_rows(
		city_id: String,
		fleet_or_null: Variant,
		channel: String,
		batch_size: int) -> Array:
	var rows: Array = []
	if _world == null:
		return rows
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return rows
	var qs: int = qty_scale()
	var mkt: Market = sim.market()
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var fl: Fleet.FleetInstance = fleet_or_null as Fleet.FleetInstance if (fleet_or_null is Fleet.FleetInstance) else null
	var fl_ok: bool = (fl != null and fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == city_id)

	var urgent_map: Dictionary = {}
	for u_v in port_active_buy_orders_summary(city_id):
		var u: Dictionary = u_v
		urgent_map[String(u["good_id"])] = u

	Int128Math.clear_error()
	for g_v in _active_goods_list:
		var g: Dictionary = g_v
		var gid: String = String(g["good_id"])
		var mkt_stock_raw: int = mkt.max_buyable_quantity(gid)
		var band: int = mkt.current_band(gid)
		var is_spec: bool = mkt.is_specialty(gid)
		var u_rec: Dictionary = urgent_map.get(gid, {})
		var has_urgent: bool = not u_rec.is_empty()
		var urgent_badge_txt: String = ""
		if has_urgent:
			urgent_badge_txt = "急單 %s 兩 (剩%s)" % [String(u_rec["unit_price_text"]), String(u_rec["qty_text"])]

		var wh_qty_raw: int = wh.quantity_of(gid) if wh != null else 0
		var wh_avg_if: PackedInt64Array = wh.avg_unit_cost_of(gid) if (wh != null and wh_qty_raw > 0) else IntFrac.zero()
		var fl_qty_raw: int = fl.cargo_hold.quantity_of(gid) if fl_ok else 0
		var fl_avg_if: PackedInt64Array = fl.cargo_hold.avg_unit_cost_of(gid) if (fl_ok and fl_qty_raw > 0) else IntFrac.zero()

		var left_raw: int = wh_qty_raw if channel == CHANNEL_WH_SHIP else mkt_stock_raw
		var right_raw: int = wh_qty_raw if channel == CHANNEL_MARKET_WH else fl_qty_raw
		var right_avg_if: PackedInt64Array = wh_avg_if if channel == CHANNEL_MARKET_WH else fl_avg_if

		var left_units: int = maxi(0, left_raw) / qs
		var right_units: int = maxi(0, right_raw) / qs
		var q: Dictionary = compute_effective_channel_quotes(city_id, fl, channel, gid, batch_size)

		var has_player_stock: bool = (wh_qty_raw > 0) or (fl_qty_raw > 0)
		var r_avg_txt: String = "均價 —"
		var r_avg_only: String = ""
		if right_raw > 0:
			r_avg_txt = "均價 %s 兩" % format_frac_decimal(right_avg_if, HUD_SILVER_DECIMALS)
			r_avg_only = "均價 %s" % format_frac_decimal(right_avg_if, HUD_SILVER_DECIMALS)

		# G12：單件現價 vs 批量均價（買高／砸低 >= 5% 標硃砂）
		var left_spot_txt: String = ""
		var right_spot_txt: String = ""
		var left_impact: bool = false
		var right_impact: bool = false
		if channel != CHANNEL_WH_SHIP:
			var spot_d: Dictionary = _market_single_unit_spot_raw(city_id, gid)
			var sb_raw: int = int(spot_d.get("buy_raw", 0))
			var ss_raw: int = int(spot_d.get("sell_raw", 0))
			if sb_raw > 0:
				left_spot_txt = "單件 %s" % format_money_raw(sb_raw, HUD_SILVER_DECIMALS)
				var l_eff_n: int = int(q.get("left_eff_units", 0))
				if l_eff_n > 1:
					var l_avg_raw: int = int(q.get("left_total_raw", 0)) / l_eff_n
					left_impact = ((l_avg_raw - sb_raw) * 100) >= (BATCH_PRICE_IMPACT_WARN_PCT * sb_raw)
			if ss_raw > 0:
				right_spot_txt = "單件 %s" % format_money_raw(ss_raw, HUD_SILVER_DECIMALS)
				var r_eff_n: int = int(q.get("right_eff_units", 0))
				if r_eff_n > 1:
					var r_avg_raw: int = int(q.get("right_total_raw", 0)) / r_eff_n
					right_impact = ((ss_raw - r_avg_raw) * 100) >= (BATCH_PRICE_IMPACT_WARN_PCT * ss_raw)

		var c_prof: Dictionary = build_good_consumer_profile(gid)
		rows.append({
			"good_id": gid,
			"name_zh": String(g.get("name_zh_tw", gid)),
			"is_specialty": is_spec,
			"band": band,
			"has_urgent": has_urgent,
			"urgent_qty_raw": int(u_rec.get("remaining_qty_raw", 0)),
			"urgent_badge_text": urgent_badge_txt,
			"left_stock_units": left_units,
			"left_stock_text": "%s 件" % format_int_comma(left_units),
			"right_stock_units": right_units,
			"right_stock_text": "%s 件" % format_int_comma(right_units),
			"right_avg_cost_text": r_avg_txt,
			"right_avg_price_text": r_avg_only,
			"unit_space_text": format_cargo_space_per_unit_text(gid),
			"left_spot_text": left_spot_txt,
			"right_spot_text": right_spot_txt,
			"left_impact": left_impact,
			"right_impact": right_impact,
			"has_player_stock": has_player_stock,
			"consumer_profile": c_prof,
			"consumer_summary_zh": String(c_prof["consumer_summary_zh"]),
			"target_port_hint_zh": String(c_prof["target_port_hint_zh"]),
			"consumer_role_tags": c_prof["consumer_role_tags"],
			"is_workshop_input_only": bool(c_prof["is_workshop_input_only"]),
			"quotes": q,
		})
	Int128Math.clear_error()
	return rows


## G12：單件現價（買入含稅實付／賣出稅後實得，raw）；不可得者回 0。
func _market_single_unit_spot_raw(city_id: String, good_id: String) -> Dictionary:
	var out: Dictionary = {"buy_raw": 0, "sell_raw": 0}
	if _world == null:
		return out
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return out
	var b1: Dictionary = preview_buy(city_id, good_id, 1)
	if bool(b1.get("ok", false)):
		out["buy_raw"] = int(b1.get("total_cost_raw", 0))
	var s1_q: Dictionary = sim.market().quote_sell(good_id, maxi(1, qty_scale()), player_account_ref())
	if not s1_q.is_empty():
		out["sell_raw"] = int(s1_q.get("net_cash_delta_raw", 0))
	else:
		Int128Math.clear_error()
	return out


func _format_intel_age_text(age_days: int) -> String:
	if age_days <= 0:
		return "今日"
	return "%d 日前" % age_days


func _player_global_good_holdings(good_id: String) -> Dictionary:
	var tot_qty_raw: int = 0
	var tot_cost_raw: int = 0
	if _world != null:
		for fl_v in all_player_fleets():
			var fl: Fleet.FleetInstance = fl_v
			var fq: int = fl.cargo_hold.quantity_of(good_id)
			if fq > 0:
				tot_qty_raw += fq
				tot_cost_raw += fl.cargo_hold.total_cost_of(good_id)
		for cid_s in _world.list_city_ids():
			var wh: Warehouse = _world.get_player_warehouse(String(cid_s), _player_id)
			if wh != null:
				var wq: int = wh.quantity_of(good_id)
				if wq > 0:
					tot_qty_raw += wq
					tot_cost_raw += wh.total_cost_of(good_id)
	var m_scale: int = money_scale()
	var qs: int = qty_scale()
	var avg_bf: Array = BigFrac.zero()
	var avg_raw: int = -1
	var avg_txt: String = "—"
	if tot_qty_raw > 0:
		avg_bf = BigFrac.div(BigFrac.make_ints(tot_cost_raw, m_scale), BigFrac.make_ints(tot_qty_raw, qs))
		avg_raw = BigFrac.round_half_to_even_int(BigFrac.mul(avg_bf, BigFrac.from_int(m_scale)))
		avg_txt = "%s 兩" % format_frac_decimal(avg_bf, HUD_SILVER_DECIMALS)
	return {
		"total_held_raw": tot_qty_raw,
		"total_held_units": tot_qty_raw / maxi(1, qs),
		"total_held_text": "%s 件" % format_qty_raw(tot_qty_raw, 0),
		"weighted_avg_bf": avg_bf,
		"weighted_avg_raw": avg_raw,
		"weighted_avg_text": avg_txt,
	}


func build_market_good_intel(port_id: String, good_id: String) -> Dictionary:
	if _world == null or good_id.is_empty():
		return {}
	var sim: SingleCitySimulation = _world.get_city(port_id)
	if sim == null:
		return {}
	var mkt: Market = sim.market()
	var m_scale: int = money_scale()
	var cur_tick: int = _world.current_tick()
	var tpd: int = maxi(1, ticks_per_day())
	var is_spec: bool = mkt.is_specialty(good_id)
	var band: int = clampi(mkt.current_band(good_id), 0, BAND_DISPLAY_LABELS.size() - 1)
	var spot_if: PackedInt64Array = mkt.current_price(good_id)
	var spot_bf: Array = BigFrac.from_int_frac(spot_if)
	var base_bf: Array = good_base_price_bf(good_id)

	var hist_pts: Array = get_price_history(port_id, good_id)
	var min_raw: int = -1
	var max_raw: int = -1
	var latest_mkt_raw: int = -1
	var latest_own_raw: int = -1
	for pt_v in hist_pts:
		var pt: Dictionary = pt_v
		var mp: int = int(pt["market_price_raw"])
		if mp >= 0:
			if min_raw < 0 or mp < min_raw:
				min_raw = mp
			if max_raw < 0 or mp > max_raw:
				max_raw = mp
			latest_mkt_raw = mp
		var op: int = int(pt["owner_price_raw"])
		if op >= 0:
			if min_raw < 0 or op < min_raw:
				min_raw = op
			if max_raw < 0 or op > max_raw:
				max_raw = op
			latest_own_raw = op

	var holdings: Dictionary = _player_global_good_holdings(good_id)

	# 卡片 3：[A1/G39-W1B] 讀在場即時或 broker_intel 快照（含第 0 天開局基準快照，嚴禁偷讀非在場港即時價／需求）
	var bi_v: Variant = _built.get("broker_intel", null)
	var global_broadcast_orders: bool = true
	if bi_v != null and (bi_v is BrokerIntel):
		global_broadcast_orders = bool((bi_v as BrokerIntel).config().get("global_broadcast_buy_orders", true))
	var qs_i: int = maxi(1, qty_scale())

	# G9C/G39-W1B 右下卡：嚴格排除當前所在本港；優先推薦「有本地實需」之高價賣出港，絕不把零需求天花板價港推為首選
	var ext_rows: Array = []
	for cid_v in _world.list_city_ids():
		var cid: String = String(cid_v)
		if cid == port_id:
			continue
		var intel_e: Dictionary = _get_best_broker_intel_snapshot(cid, port_id)
		var is_live_e: bool = bool(intel_e.get("is_live", false))
		var is_base_e: bool = bool(intel_e.get("is_baseline", false))
		var e_px_bf: Array = []
		var e_dem_bf: Array = BigFrac.zero()
		var e_stock_raw: int = 0
		var e_age_days: int = int(intel_e.get("age_days", 0))
		var e_age_text: String = String(intel_e.get("freshness_text", "市舶舊錄"))
		if is_live_e:
			var e_sim: SingleCitySimulation = _world.get_city(cid)
			if e_sim != null:
				e_px_bf = BigFrac.from_int_frac(e_sim.market().current_price(good_id))
				e_stock_raw = e_sim.market().max_buyable_quantity(good_id)
				var dc_v: Variant = e_sim.market().daily_consumption.get(good_id, null)
				if dc_v is PackedInt64Array:
					e_dem_bf = BigFrac.from_int_frac(dc_v as PackedInt64Array)
			e_age_days = 0
			e_age_text = "即時"
		else:
			var snap_e: TraderIntel.CityMarketIntel = intel_e.get("snap", null) as TraderIntel.CityMarketIntel
			if snap_e == null:
				continue
			e_px_bf = snap_e.current_price_big(good_id)
			e_stock_raw = snap_e.stock_of(good_id)
			e_dem_bf = snap_e.true_consumption_of(good_id)
		if e_px_bf.is_empty():
			continue
		var dem_info_e: Dictionary = _classify_demand_metrics(e_dem_bf, qs_i)
		var has_urg: bool = false
		var urg_px_txt: String = ""
		var eff_sell_bf: Array = e_px_bf
		if global_broadcast_orders and is_live_e:
			var ec_sim: SingleCitySimulation = _world.get_city(cid)
			if ec_sim != null and not ec_sim.buy_order_book().is_empty():
				var u_ords: Array = ec_sim.buy_order_book().active_orders_for_good(good_id, ec_sim.market(), _player_account_ref)
				if not u_ords.is_empty():
					var u_bf: Array = BuyOrders.effective_buy_order_unit_price(u_ords[0] as Dictionary, ec_sim.market())
					if not u_bf.is_empty():
						has_urg = true
						urg_px_txt = "%s 兩" % format_frac_decimal(u_bf, HUD_SILVER_DECIMALS)
						if BigFrac.cmp(u_bf, eff_sell_bf) > 0:
							eff_sell_bf = u_bf
		ext_rows.append({
			"city_id": cid,
			"name_zh": node_name_zh(cid),
			"known": true,
			"is_known": true,
			"is_baseline": is_base_e,
			"source_label": String(intel_e.get("source_label", "市舶舊錄")),
			"price_bf": e_px_bf,
			"price_text": "%s 兩" % format_frac_decimal(e_px_bf, HUD_SILVER_DECIMALS),
			"eff_sell_bf": eff_sell_bf,
			"eff_sell_text": "%s 兩" % format_frac_decimal(eff_sell_bf, HUD_SILVER_DECIMALS),
			"stock_raw": e_stock_raw,
			"stock_units": e_stock_raw / qs_i,
			"age_days": e_age_days,
			"age_text": e_age_text,
			"freshness_text": e_age_text,
			"is_live": is_live_e,
			"has_urgent": has_urg,
			"urgent_price_text": urg_px_txt,
			"est_daily_demand_raw": int(dem_info_e["est_daily_demand_raw"]),
			"est_daily_demand_units": int(dem_info_e["est_daily_demand_units"]),
			"has_real_demand": bool(dem_info_e["has_real_demand"]),
			"demand_status_zh": String(dem_info_e["demand_status_zh"]),
		})

	var sell_sorted: Array = ext_rows.duplicate()
	sell_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ad: bool = bool(a.get("has_real_demand", false))
		var bd: bool = bool(b.get("has_real_demand", false))
		if ad != bd:
			return ad
		var c: int = BigFrac.cmp(a["eff_sell_bf"] as Array, b["eff_sell_bf"] as Array)
		if c != 0:
			return c > 0
		var da: int = int(a.get("est_daily_demand_raw", 0))
		var db: int = int(b.get("est_daily_demand_raw", 0))
		if da != db:
			return da > db
		return String(a["city_id"]) < String(b["city_id"]))
	var real_demand_sells: Array = []
	for sr_v in sell_sorted:
		if bool((sr_v as Dictionary).get("has_real_demand", false)):
			real_demand_sells.append(sr_v)
	var has_real_demand_sell_port: bool = not real_demand_sells.is_empty()
	var sell_rec_note_zh: String = "" if has_real_demand_sell_port else "各外港暫無本地需求"
	var broker_top_sell: Array = (
		real_demand_sells.slice(0, mini(3, real_demand_sells.size()))
		if has_real_demand_sell_port
		else sell_sorted.slice(0, mini(3, sell_sorted.size()))
	)

	var buy_sorted: Array = ext_rows.duplicate()
	buy_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var a_stk: bool = int(a.get("stock_raw", 0)) > 0
		var b_stk: bool = int(b.get("stock_raw", 0)) > 0
		if a_stk != b_stk:
			return a_stk
		var c: int = BigFrac.cmp(a["price_bf"] as Array, b["price_bf"] as Array)
		if c != 0:
			return c < 0
		return String(a["city_id"]) < String(b["city_id"]))
	var broker_top_buy: Array = buy_sorted.slice(0, mini(3, buy_sorted.size()))
	var has_outer_intel: bool = not ext_rows.is_empty()

	# 本港基本面（日產、日耗、港存可撐天數與本港活躍急單）
	var loc_prod_map: Dictionary = sim.active_daily_production_by_good()
	var loc_prod_raw: int = 0
	if loc_prod_map.has(good_id):
		var lpv: Variant = loc_prod_map[good_id]
		if lpv is Array:
			loc_prod_raw = BigFrac.round_half_to_even_int(BigFrac.mul(lpv as Array, BigFrac.from_int(qs_i)))
		elif lpv is PackedInt64Array:
			loc_prod_raw = BigFrac.round_half_to_even_int(BigFrac.mul(BigFrac.from_int_frac(lpv as PackedInt64Array), BigFrac.from_int(qs_i)))
	var loc_cons_if: PackedInt64Array = mkt.daily_consumption.get(good_id, IntFrac.zero()) as PackedInt64Array
	var loc_cons_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(BigFrac.from_int_frac(loc_cons_if), BigFrac.from_int(qs_i)))
	var loc_stock_raw: int = sim.city_warehouse().quantity_of(good_id)
	var loc_no_cons: bool = (loc_cons_raw <= 0)
	var loc_dos_days: int = 0 if loc_no_cons else (loc_stock_raw / loc_cons_raw)
	var loc_urgent_text: String = ""
	if not sim.buy_order_book().is_empty():
		var loc_u_ords: Array = sim.buy_order_book().active_orders_for_good(good_id, mkt)
		if not loc_u_ords.is_empty():
			var top_u: Dictionary = loc_u_ords[0] as Dictionary
			var tot_rem: int = 0
			for uo_v in loc_u_ords:
				tot_rem += int((uo_v as Dictionary).get("remaining_qty_raw", 0))
			var u_px_bf: Array = BuyOrders.effective_buy_order_unit_price(top_u, mkt)
			var u_px_txt: String = format_frac_decimal(u_px_bf, HUD_SILVER_DECIMALS) if not u_px_bf.is_empty() else format_frac_decimal(spot_bf, HUD_SILVER_DECIMALS)
			loc_urgent_text = "本港急單：%s 兩（尚缺 %s 件）" % [u_px_txt, format_qty_raw(tot_rem, 0)]

	var liv_cons: Dictionary = LivelihoodUIHelper.compute_local_good_consumption_breakdown(
		sim, _bundle, good_id, qs_i, loc_stock_raw, loc_no_cons, loc_dos_days
	)
	var liv_res_raw: int = int(liv_cons.get("resident_daily_raw", 0))
	var liv_ws_raw: int = int(liv_cons.get("workshop_daily_raw", 0))
	var urg_liv_txt: String = String(liv_cons.get("urgent_livelihood_text", ""))

	var base_price_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(base_bf, BigFrac.from_int(m_scale)))
	var spec_origins: Array = public_specialty_origin_ports(good_id)
	var spec_origin_names: PackedStringArray = PackedStringArray()
	for sp_v in spec_origins:
		spec_origin_names.append(String((sp_v as Dictionary).get("name_zh", "")))

	var ws_consumer_names: PackedStringArray = PackedStringArray()
	var ws_consumer_seen: Dictionary = {}
	if liv_ws_raw > 0:
		for ws_v in sim.workshops():
			if ws_v == null or bool(ws_v.get("is_mothballed")):
				continue
			if int(ws_v.get("active_workers")) <= 0:
				continue
			var in_dem_v: Variant = ws_v.get("full_input_demands")
			var uses_it: bool = false
			if in_dem_v is Array:
				for pair_v in (in_dem_v as Array):
					if pair_v is Array and (pair_v as Array).size() >= 2 and String((pair_v as Array)[0]) == good_id and int((pair_v as Array)[1]) > 0:
						uses_it = true
						break
			elif in_dem_v is Dictionary and int((in_dem_v as Dictionary).get(good_id, 0)) > 0:
				uses_it = true
			if uses_it:
				var out_gid_c: String = String(ws_v.get("output_good_id"))
				if not out_gid_c.is_empty() and not ws_consumer_seen.has(out_gid_c):
					ws_consumer_seen[out_gid_c] = true
					ws_consumer_names.append(good_name_zh(out_gid_c))
	var full_role_txt: String = good_industry_role_text(good_id)
	var concise_role_txt: String = full_role_txt.split("（")[0]
	var c_prof: Dictionary = build_good_consumer_profile(good_id)

	return {
		"port_id": port_id,
		"good_id": good_id,
		"name_zh": good_name_zh(good_id),
		"is_specialty": is_spec,
		"cargo_space_text": format_cargo_space_text(good_id),
		"unit_space_text": "",
		"industry_role_text": full_role_txt,
		"concise_role_text": concise_role_txt,
		"consumer_profile": c_prof,
		"consumer_summary_zh": String(c_prof["consumer_summary_zh"]),
		"target_port_hint_zh": String(c_prof["target_port_hint_zh"]),
		"consumer_role_tags": c_prof["consumer_role_tags"],
		"necessity_classes": c_prof["necessity_classes"],
		"bonus_classes": c_prof["bonus_classes"],
		"consumer_classes": c_prof["consumer_classes"],
		"is_shipbuilding_material": bool(c_prof["is_shipbuilding_material"]),
		"consuming_workshop_names_zh": c_prof["consuming_workshop_names_zh"],
		"is_workshop_input_only": bool(c_prof["is_workshop_input_only"]),
		"workshop_consumers_text": "、".join(ws_consumer_names),
		"base_price_raw": base_price_raw,
		"base_price_text": "%s 兩" % format_frac_decimal(base_bf, HUD_SILVER_DECIMALS),
		"spot_price_text": "%s 兩" % format_frac_decimal(spot_bf, HUD_SILVER_DECIMALS),
		"band": band,
		"band_label": BAND_DISPLAY_LABELS[band],
		"local_daily_prod_raw": loc_prod_raw,
		"local_daily_cons_raw": loc_cons_raw,
		"local_daily_prod_text": format_qty_raw(loc_prod_raw, 0),
		"local_daily_cons_text": format_qty_raw(loc_cons_raw, 0),
		"local_resident_cons_raw": liv_res_raw,
		"local_workshop_cons_raw": liv_ws_raw,
		"local_resident_cons_text": format_qty_raw(liv_res_raw, 0),
		"local_workshop_cons_text": format_qty_raw(liv_ws_raw, 0),
		"urgent_livelihood_text": urg_liv_txt,
		"local_stock_raw": loc_stock_raw,
		"local_no_consumption": loc_no_cons,
		"local_days_of_supply": loc_dos_days,
		"local_urgent_text": loc_urgent_text,
		"history_points": hist_pts,
		"money_scale": m_scale,
		"min_price_text": "%s 兩" % format_money_raw(min_raw, HUD_SILVER_DECIMALS) if min_raw >= 0 else "—",
		"max_price_text": "%s 兩" % format_money_raw(max_raw, HUD_SILVER_DECIMALS) if max_raw >= 0 else "—",
		"latest_market_text": "%s 兩" % format_money_raw(latest_mkt_raw, HUD_SILVER_DECIMALS) if latest_mkt_raw >= 0 else "—",
		"latest_owner_text": "%s 兩" % format_money_raw(latest_own_raw, HUD_SILVER_DECIMALS) if latest_own_raw >= 0 else "—",
		"player_weighted_avg_raw": int(holdings["weighted_avg_raw"]),
		"broker_top_sell": broker_top_sell,
		"broker_top_buy": broker_top_buy,
		"external_port_rows": sell_sorted,
		"has_real_demand_sell_port": has_real_demand_sell_port,
		"sell_recommendation_note_zh": sell_rec_note_zh,
		"has_outer_intel": has_outer_intel,
		"broker_source_tag": "owner_external_rank_no_self",
		"owner_highest": broker_top_sell[0] if not broker_top_sell.is_empty() else {},
		"owner_lowest": broker_top_buy[0] if not broker_top_buy.is_empty() else {},
		"holdings": holdings,
		"specialty_origin_ports": spec_origins,
		"specialty_origin_text": "、".join(spec_origin_names) if not spec_origin_names.is_empty() else "各港工坊加工品",
		"owner_source_tag": "owner_ledger_snapshot",
	}


const BASIS_POINTS_DEN: int = 10000
const DEFAULT_HOUSING_BEDS: int = 40
const DEFAULT_WORKSHOP_WORKERS: int = 30
const WORKER_CLASS_NAMES: Dictionary = {
	Settlement.ResidentClass.POOR: "貧民",
	Settlement.ResidentClass.MIDDLE: "中產",
	Settlement.ResidentClass.ELITE: "精英",
	Settlement.ResidentClass.RICH: "富戶",
}
const RESIDENT_CLASS_DISPLAY_ORDER: Array[int] = [
	Settlement.ResidentClass.POOR,
	Settlement.ResidentClass.MIDDLE,
	Settlement.ResidentClass.ELITE,
	Settlement.ResidentClass.RICH,
]
const RESIDENT_CLASS_COLOR_KEYS: Dictionary = {
	Settlement.ResidentClass.POOR: "class_poor",
	Settlement.ResidentClass.MIDDLE: "class_middle",
	Settlement.ResidentClass.ELITE: "class_elite",
	Settlement.ResidentClass.RICH: "class_rich",
}
const ZONE_RING_LABELS: Dictionary = {
	Construction.RING_INNER_CORE: "內城",
	Construction.RING_CITY_OUTER: "外城",
	Construction.RING_SUBURB: "郊區",
}
const WORKSHOP_TIER_LABELS: Dictionary = {
	1: "初階",
	2: "中階",
	3: "高階",
}
const SHIPYARD_TIER_LABELS: Dictionary = {
	"small": "小型船廠",
	"medium": "中型船廠",
	"large": "大型船廠",
}


func _is_player_owner_acct(acct: Array) -> bool:
	if acct.size() < 2:
		return false
	return String(acct[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and String(acct[1]) == _player_id


func _city_active_specialties_snapshot(city_id: String, mkt: Market, is_live: bool = true, intel_snap: TraderIntel.CityMarketIntel = null, freshness_text: String = "市舶舊錄") -> Array:
	var out: Array = []
	for g_v in _active_goods_list:
		var g: Dictionary = g_v
		var gid: String = String(g["good_id"])
		var is_sp: bool = false
		var band: int = 2
		var band_lbl: String = BAND_DISPLAY_LABELS[2]
		var spot_bf: Array = []
		if is_live:
			is_sp = mkt.is_specialty(gid)
			if not is_sp:
				continue
			band = clampi(mkt.current_band(gid), 0, BAND_DISPLAY_LABELS.size() - 1)
			band_lbl = BAND_DISPLAY_LABELS[band]
			spot_bf = BigFrac.from_int_frac(mkt.current_price(gid))
		else:
			if intel_snap != null:
				is_sp = intel_snap.is_specialty(gid)
				if not is_sp:
					continue
				spot_bf = intel_snap.current_price_big(gid)
			else:
				is_sp = mkt.is_specialty(gid)
				if not is_sp:
					continue
				spot_bf = good_base_price_bf(gid)
			band_lbl = freshness_text
		out.append({
			"good_id": gid,
			"name_zh": String(g.get("name_zh_tw", gid)),
			"spot_price_text": "%s 兩" % format_frac_decimal(spot_bf, HUD_SILVER_DECIMALS),
			"band": band,
			"band_label": band_lbl,
			"city_id": city_id,
		})
	return out


func build_city_info_data(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var mkt: Market = sim.market()
	var intel: Dictionary = _get_best_broker_intel_snapshot(city_id)
	var is_live: bool = bool(intel.get("is_live", false))
	var fog_tier: int = 1 if is_live else 2
	var intel_snap: TraderIntel.CityMarketIntel = intel.get("snap", null) as TraderIntel.CityMarketIntel
	var owner_snaps_all: Dictionary = {}
	var age_days: int = int(intel.get("age_days", 0))
	var bi_v: Variant = _built.get("broker_intel", null)
	if bi_v is BrokerIntel:
		owner_snaps_all = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref)
	var tpd_info: int = maxi(1, int(_world.config().get("ticks_per_day", 24)))
	var demo: Dictionary = build_port_demographics_snapshot(city_id)
	var demo_cls4: Array = demo.get("pop_classes", [0, 0, 0, 0]) as Array
	var total_pop: int = int(demo["pop_total"])

	var liv: Dictionary = LivelihoodUIHelper.build_class_livelihood_rows(
		self, sim, _bundle, fog_tier, intel_snap, age_days, qty_scale(), demo_cls4
	)
	liv["pop_total"] = total_pop
	liv["pop_poor"] = int(demo["pop_poor"])
	liv["pop_middle"] = int(demo["pop_middle"])
	liv["pop_elite"] = int(demo["pop_elite"])
	liv["pop_rich"] = int(demo["pop_rich"])
	liv["pop_poor_pct"] = int(demo["pop_poor_pct"])
	liv["pop_middle_pct"] = int(demo["pop_middle_pct"])
	liv["pop_mid_pct"] = int(demo["pop_mid_pct"])
	liv["pop_rich_pct"] = int(demo["pop_rich_pct"])
	liv["pop_rich_only_pct"] = int(demo["pop_rich_only_pct"])
	liv["pop_elite_pct"] = int(demo["pop_elite_pct"])
	liv["pop_rich_only"] = int(demo["pop_rich_only"])
	liv["pop_breakdown_short_zh"] = String(demo["pop_breakdown_short_zh"])
	# 共用頂部四階最大餘數法百分比，確保 city_info_modal 細卡與頂條 100% 一致
	var shared_pct_by_key: Dictionary = {
		"poor": int(demo["pop_poor_pct"]),
		"middle": int(demo["pop_middle_pct"]),
		"elite": int(demo["pop_elite_pct"]),
		"rich": int(demo["pop_rich_only_pct"]),
	}
	var liv_rows_sync: Array = liv.get("class_rows", []) as Array
	for lr_v in liv_rows_sync:
		if lr_v is Dictionary:
			var lr_d: Dictionary = lr_v as Dictionary
			var lck: String = String(lr_d.get("class_key", ""))
			if shared_pct_by_key.has(lck):
				lr_d["pct_int"] = int(shared_pct_by_key[lck])
	var growth_guide: Dictionary = LivelihoodUIHelper.build_city_growth_action_guide(
		self, sim, _bundle, liv, city_id, qty_scale(), owner_snaps_all, _world.current_tick(), tpd_info
	)
	var eff_pop: int = int(liv.get("total_pop", total_pop))
	var eff_beds: int = int(liv.get("total_beds", sim.total_beds()))
	var eff_vacant: int = int(liv.get("vacant_beds", maxi(0, eff_beds - eff_pop)))
	var eff_full: bool = bool(liv.get("is_full", false))

	var class_rows: Array = []
	for idx_c in range(RESIDENT_CLASS_DISPLAY_ORDER.size()):
		var cls_i: int = RESIDENT_CLASS_DISPLAY_ORDER[idx_c]
		var cnt: int = int(demo_cls4[idx_c]) if idx_c < demo_cls4.size() else 0
		var pct_bf: Array = BigFrac.make_ints(cnt, eff_pop) if eff_pop > 0 else BigFrac.zero()
		var ratio_bp: int = (cnt * BASIS_POINTS_DEN) / eff_pop if eff_pop > 0 else 0
		class_rows.append({
			"class_id": cls_i,
			"name_zh": String(WORKER_CLASS_NAMES.get(cls_i, "居民")),
			"color_key": String(RESIDENT_CLASS_COLOR_KEYS.get(cls_i, "class_poor")),
			"count": cnt,
			"count_text": "%s 人" % format_int_comma(cnt),
			"pct_bf": pct_bf,
			"pct_text": format_frac_pct(pct_bf, 1),
			"ratio_bp": ratio_bp,
		})

	var sy_insp: Dictionary = _world.inspect_shipyard(city_id)
	var sy_snap: Dictionary = sy_insp.get("snapshot", {}) if bool(sy_insp.get("ok", false)) else {}
	var sy_tier: String = String(sy_snap.get("tier", "small"))
	var sy_tier_zh: String = String(SHIPYARD_TIER_LABELS.get(sy_tier, "小型船廠"))
	var has_player_wh: bool = _world.get_player_warehouse(city_id, _player_id) != null
	var wh_cnt: int = 0
	for wh_v in sim.warehouse_registry().list_warehouses():
		if wh_v != null:
			wh_cnt += 1
	if wh_cnt <= 0:
		wh_cnt = 1 + (1 if has_player_wh else 0)
	var depth: String = city_harbor_depth(city_id)

	var p_tier: int = get_port_tier(city_id)
	var p_tier_lbl: String = String((_tier_rules.get("tier_labels", {}) as Dictionary).get(str(p_tier), "商港"))
	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"port_tier": p_tier,
		"port_tier_label": p_tier_lbl,
		"gov_name_zh": city_government_name_zh(city_id),
		"harbor_depth": depth,
		"depth_label_zh": "深水良港" if depth == HarborLighterage.DEPTH_DEEP else "淺水泊港",
		"tax_text": city_trade_tax_text(city_id),
		"effective_tax_text": city_effective_trade_tax_text(city_id),
		"tax_rate_bps": _snapshot_effective_trade_tax_bps(city_id),
		"known": true,
		"is_known": true,
		"fog_tier": fog_tier,
		"is_live": is_live,
		"is_baseline": bool(intel.get("is_baseline", false)),
		"freshness_text": String(intel.get("freshness_text", "市舶舊錄")),
		"age_days": age_days,
		"total_population": eff_pop,
		"pop_total": eff_pop,
		"pop_poor": int(demo["pop_poor"]),
		"pop_middle": int(demo["pop_middle"]),
		"pop_elite": int(demo["pop_elite"]),
		"pop_rich": int(demo["pop_rich"]),
		"pop_rich_only": int(demo["pop_rich_only"]),
		"pop_poor_pct": int(demo["pop_poor_pct"]),
		"pop_middle_pct": int(demo["pop_middle_pct"]),
		"pop_mid_pct": int(demo["pop_mid_pct"]),
		"pop_rich_pct": int(demo["pop_rich_pct"]),
		"pop_rich_only_pct": int(demo["pop_rich_only_pct"]),
		"pop_elite_pct": int(demo["pop_elite_pct"]),
		"pop_breakdown_short_zh": String(demo["pop_breakdown_short_zh"]),
		"total_population_text": "%s 人" % format_int_comma(eff_pop),
		"total_beds": eff_beds,
		"vacant_beds": eff_vacant,
		"is_full": eff_full,
		"livelihood": liv,
		"growth_guide": growth_guide,
		"class_rows": class_rows,
		"specialties": _city_active_specialties_snapshot(city_id, mkt, is_live, intel_snap, String(intel.get("freshness_text", "市舶舊錄"))),
		"building_counts": {
			"housing": sim.housing_buildings().size(),
			"workshop": sim.workshops().size(),
			"warehouse": wh_cnt,
			"player_warehouse": 1 if has_player_wh else 0,
			"shipyard": 1,
			"shipyard_tier": sy_tier,
			"shipyard_tier_zh": sy_tier_zh,
			"market": 1,
			"broker_guild": 1,
		},
	}


func build_player_housing_data(city_id: String, buildings_override: Variant = null) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var cfg: Dictionary = sim.config()
	var m_scale: int = money_scale()
	var zone_scores: Dictionary = cfg.get("housing_zone_scores", _zone_scores)
	var rents_by_class: Dictionary = cfg.get("rents_by_class", {})
	var h_lr_map: Dictionary = cfg.get("housing_land_rent_by_zone", {})
	var lr_enabled: bool = bool(cfg.get("land_rent_enabled", true))
	var std_beds_v: Variant = cfg.get("housing_standard_beds", DEFAULT_HOUSING_BEDS)
	var std_beds: int = int(std_beds_v) if std_beds_v != null else DEFAULT_HOUSING_BEDS
	var pops: Dictionary = sim.populations()

	var city_total_beds: int = sim.total_beds()
	var city_total_pop: int = sim.total_population()
	var city_occ: int = mini(city_total_pop, city_total_beds)
	var city_occ_bf: Array = BigFrac.make_ints(city_occ, city_total_beds) if city_total_beds > 0 else BigFrac.zero()

	var all_b: Array = []
	for hb_v in sim.housing_buildings():
		all_b.append(hb_v)
	if buildings_override is Array:
		for ov_v in (buildings_override as Array):
			if ov_v is SingleCitySimulation.HousingBuildingSpec:
				all_b.append(ov_v)
	all_b.sort_custom(func(a: SingleCitySimulation.HousingBuildingSpec, b: SingleCitySimulation.HousingBuildingSpec) -> bool:
		if a.location_score != b.location_score:
			return a.location_score > b.location_score
		return a.building_id < b.building_id)

	var occ_by_bid: Dictionary = {}
	for b_v in all_b:
		var hb: SingleCitySimulation.HousingBuildingSpec = b_v
		occ_by_bid[hb.building_id] = {}

	if not all_b.is_empty():
		var b_idx: int = 0
		var cur_b: SingleCitySimulation.HousingBuildingSpec = all_b[0]
		var avail: int = cur_b.beds
		for cls_i in Settlement.RESIDENT_SUPPLY_PRIORITY:
			if b_idx >= all_b.size():
				break
			var rem: int = int(pops.get(cls_i, 0))
			while rem > 0:
				while avail <= 0:
					b_idx += 1
					if b_idx >= all_b.size():
						break
					cur_b = all_b[b_idx]
					avail = cur_b.beds
				if b_idx >= all_b.size():
					break
				var seated: int = mini(rem, avail)
				var b_map: Dictionary = occ_by_bid[cur_b.building_id]
				b_map[cls_i] = int(b_map.get(cls_i, 0)) + seated
				rem -= seated
				avail -= seated

	var owned_buildings: Array = []
	var tot_beds: int = 0
	var tot_occ: int = 0
	var tot_gross_raw: int = 0
	var tot_lr_raw: int = 0
	var summary_cls_counts: Dictionary = {}

	for hb_v2 in all_b:
		var hb2: SingleCitySimulation.HousingBuildingSpec = hb_v2
		if not _is_player_owner_acct(hb2.owner_account):
			continue
		var zr: String = SingleCitySimulation.resolve_housing_zone_ring(hb2, zone_scores)
		var b_occ_map: Dictionary = occ_by_bid.get(hb2.building_id, {})
		var b_occ_tot: int = 0
		var b_rent_bf: Array = BigFrac.zero()
		var cls_breakdown: Array = []
		for cls_i in RESIDENT_CLASS_DISPLAY_ORDER:
			var c_cnt: int = int(b_occ_map.get(cls_i, 0))
			b_occ_tot += c_cnt
			summary_cls_counts[cls_i] = int(summary_cls_counts.get(cls_i, 0)) + c_cnt
			var r_bf: Array = rents_by_class.get(cls_i, BigFrac.zero())
			var sub_bf: Array = BigFrac.mul(BigFrac.from_int(c_cnt), r_bf)
			b_rent_bf = BigFrac.add(b_rent_bf, sub_bf)
			cls_breakdown.append({
				"class_id": cls_i,
				"name_zh": String(WORKER_CLASS_NAMES.get(cls_i, "居民")),
				"color_key": String(RESIDENT_CLASS_COLOR_KEYS.get(cls_i, "class_poor")),
				"rate_text": "%s 兩" % format_frac_decimal(r_bf, HUD_SILVER_DECIMALS),
				"count": c_cnt,
				"subtotal_text": "%s 兩" % format_frac_decimal(sub_bf, HUD_SILVER_DECIMALS),
			})
		var gross_raw: int = Pricing.big_frac_to_money_raw(b_rent_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES) if b_occ_tot > 0 else 0
		var eq_units: Array = BigFrac.make_ints(hb2.beds, std_beds) if std_beds > 0 else BigFrac.from_int(1)
		var unit_lr_bf: Array = h_lr_map.get(zr, BigFrac.zero())
		var lr_raw: int = Pricing.big_frac_to_money_raw(BigFrac.mul(eq_units, unit_lr_bf), m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES) if lr_enabled else 0
		var noi_raw: int = gross_raw - lr_raw
		var occ_bf: Array = BigFrac.make_ints(b_occ_tot, hb2.beds) if hb2.beds > 0 else BigFrac.zero()
		var occ_bp: int = (b_occ_tot * BASIS_POINTS_DEN) / hb2.beds if hb2.beds > 0 else 0

		tot_beds += hb2.beds
		tot_occ += b_occ_tot
		tot_gross_raw += gross_raw
		tot_lr_raw += lr_raw

		owned_buildings.append({
			"building_id": hb2.building_id,
			"zone_ring": zr,
			"zone_label_zh": String(ZONE_RING_LABELS.get(zr, zr)),
			"location_score": hb2.location_score,
			"beds": hb2.beds,
			"occupied": b_occ_tot,
			"occupancy_ratio_bp": occ_bp,
			"occupancy_pct_text": format_frac_pct(occ_bf, 1),
			"class_breakdown": cls_breakdown,
			"gross_rent_raw": gross_raw,
			"gross_rent_text": "%s 兩" % format_money_raw(gross_raw, HUD_SILVER_DECIMALS),
			"land_rent_raw": lr_raw,
			"land_rent_text": "-%s 兩" % format_money_raw(lr_raw, HUD_SILVER_DECIMALS),
			"net_noi_raw": noi_raw,
			"net_noi_text": "%s 兩" % format_signed_money_raw(noi_raw, HUD_SILVER_DECIMALS),
		})

	var summary_breakdown: Array = []
	for cls_i in RESIDENT_CLASS_DISPLAY_ORDER:
		var s_cnt: int = int(summary_cls_counts.get(cls_i, 0))
		var r_bf2: Array = rents_by_class.get(cls_i, BigFrac.zero())
		var s_sub_bf: Array = BigFrac.mul(BigFrac.from_int(s_cnt), r_bf2)
		summary_breakdown.append({
			"class_id": cls_i,
			"name_zh": String(WORKER_CLASS_NAMES.get(cls_i, "居民")),
			"color_key": String(RESIDENT_CLASS_COLOR_KEYS.get(cls_i, "class_poor")),
			"rate_text": "%s 兩" % format_frac_decimal(r_bf2, HUD_SILVER_DECIMALS),
			"count": s_cnt,
			"subtotal_text": "%s 兩" % format_frac_decimal(s_sub_bf, HUD_SILVER_DECIMALS),
		})

	var tot_occ_bf: Array = BigFrac.make_ints(tot_occ, tot_beds) if tot_beds > 0 else BigFrac.zero()
	var tot_occ_bp: int = (tot_occ * BASIS_POINTS_DEN) / tot_beds if tot_beds > 0 else 0
	var tot_noi_raw: int = tot_gross_raw - tot_lr_raw

	var zone_quota_rows: Array = []
	var quota_v: Variant = sim.housing_zone_quota()
	for zr_key in [Construction.RING_INNER_CORE, Construction.RING_CITY_OUTER, Construction.RING_SUBURB]:
		var lr_unit_bf: Array = h_lr_map.get(zr_key, BigFrac.zero())
		var used_b: int = 0
		var cap_b_v: Variant = null
		var rem_b_v: Variant = null
		if quota_v is Construction.HousingZoneQuota:
			var q_obj: Construction.HousingZoneQuota = quota_v as Construction.HousingZoneQuota
			used_b = q_obj.used_beds(zr_key)
			if zr_key == Construction.RING_INNER_CORE:
				cap_b_v = q_obj.inner_core_bed_capacity
			elif zr_key == Construction.RING_CITY_OUTER:
				cap_b_v = q_obj.city_outer_bed_capacity
			rem_b_v = q_obj.remaining_beds(zr_key)
		var rem_txt: String = "∞（不限）" if rem_b_v == null else ("%s 床" % format_int_comma(int(rem_b_v)))
		var cap_txt: String = "不限" if cap_b_v == null else ("%s 床" % format_int_comma(int(cap_b_v)))
		zone_quota_rows.append({
			"zone_ring": zr_key,
			"zone_label_zh": String(ZONE_RING_LABELS.get(zr_key, zr_key)),
			"used_beds": used_b,
			"used_text": "%s 床" % format_int_comma(used_b),
			"capacity_text": cap_txt,
			"remaining_beds_text": rem_txt,
			"land_rent_text": "每棟每日 %s 兩" % format_frac_decimal(lr_unit_bf, HUD_SILVER_DECIMALS),
		})

	var rent_schedule: Array = []
	for cls_i in RESIDENT_CLASS_DISPLAY_ORDER:
		rent_schedule.append({
			"name_zh": String(WORKER_CLASS_NAMES.get(cls_i, "居民")),
			"color_key": String(RESIDENT_CLASS_COLOR_KEYS.get(cls_i, "class_poor")),
			"rate_text": "每人每日 %s 兩" % format_frac_decimal(rents_by_class.get(cls_i, BigFrac.zero()), HUD_SILVER_DECIMALS),
		})

	var ring_counts: Dictionary = {
		Construction.RING_INNER_CORE: 0,
		Construction.RING_CITY_OUTER: 0,
		Construction.RING_SUBURB: 0,
	}
	for ob_v in owned_buildings:
		var ob: Dictionary = ob_v
		var r_key: String = String(ob.get("zone_ring", ""))
		if ring_counts.has(r_key):
			ring_counts[r_key] = int(ring_counts[r_key]) + 1

	var has_wh: bool = _world.get_player_warehouse(city_id, _player_id) != null
	var p_cash_raw: int = player_silver_raw()
	var build_quote: Dictionary = _build_housing_quote_view(city_id)
	var h_sites: Array = _build_enriched_construction_sites(city_id, Construction.KIND_HOUSING)
	var docked_f: Array = _build_docked_supply_fleets(city_id)

	var liv_h: Dictionary = LivelihoodUIHelper.build_class_livelihood_rows(
		self, sim, _bundle, 1, null, 0, qty_scale()
	)
	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"has_warehouse": has_wh,
		"player_silver_raw": p_cash_raw,
		"player_silver_text": "%s 兩" % format_money_raw(p_cash_raw, HUD_SILVER_DECIMALS),
		"owned_count": owned_buildings.size(),
		"building_count": h_sites.size(),
		"total_beds": tot_beds,
		"total_occupied": tot_occ,
		"occupancy_ratio_bp": tot_occ_bp,
		"occupancy_pct_text": format_frac_pct(tot_occ_bf, 1),
		"total_gross_rent_raw": tot_gross_raw,
		"total_gross_rent_text": "%s 兩" % format_money_raw(tot_gross_raw, HUD_SILVER_DECIMALS),
		"total_land_rent_raw": tot_lr_raw,
		"total_land_rent_text": "-%s 兩" % format_money_raw(tot_lr_raw, HUD_SILVER_DECIMALS),
		"total_net_noi_raw": tot_noi_raw,
		"total_net_noi_text": "每日 %s 兩" % format_signed_money_raw(tot_noi_raw, HUD_SILVER_DECIMALS),
		"buildings": owned_buildings,
		"ring_counts": ring_counts,
		"summary_by_class": summary_breakdown,
		"zone_quota_rows": zone_quota_rows,
		"rent_schedule": rent_schedule,
		"build_quote": build_quote,
		"construction_sites": h_sites,
		"docked_fleets": docked_f,
		"city_total_buildings": sim.housing_buildings().size(),
		"city_total_population": city_total_pop,
		"city_total_beds": city_total_beds,
		"city_occupied_beds": city_occ,
		"city_vacant_beds": maxi(0, city_total_beds - city_total_pop),
		"city_occupancy_pct_text": format_frac_pct(city_occ_bf, 1),
		"poor_sat_int": int(liv_h.get("poor_sat_int", 0)),
		"housing_migration_note": String(liv_h.get("housing_migration_note", "—")),
	}


func build_player_workshop_data(city_id: String, workshops_override: Variant = null) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var mkt: Market = sim.market()
	var cfg: Dictionary = sim.config()
	var m_scale: int = money_scale()
	var q_scale: int = qty_scale()
	var wages_by_class: Dictionary = cfg.get("wages_by_class", {})
	var w_lr_map: Dictionary = cfg.get("workshop_land_rent_by_tier", {})
	var lr_enabled: bool = bool(cfg.get("land_rent_enabled", true))

	var src_ws: Array = []
	if workshops_override is Array:
		for ov_v in (workshops_override as Array):
			if ov_v is SingleCitySimulation.WorkshopState:
				var ws_ov: SingleCitySimulation.WorkshopState = ov_v
				if _is_player_owner_acct(ws_ov.owner_account):
					src_ws.append(ws_ov)
	else:
		for ws_v in sim.workshops():
			var ws_c: SingleCitySimulation.WorkshopState = ws_v
			if _is_player_owner_acct(ws_c.owner_account):
				src_ws.append(ws_c)

	var ws_rows: Array = []
	var tot_active_w: int = 0
	var tot_eff_max_w: int = 0
	var tot_missing_w: int = 0
	var tot_mat_raw: int = 0
	var tot_wage_raw: int = 0
	var tot_lr_raw: int = 0
	var tot_cost_raw: int = 0
	var tot_margin_raw: int = 0

	for ws_v2 in src_ws:
		var ws: SingleCitySimulation.WorkshopState = ws_v2
		var eff_max: int = ws.effective_max_workers()
		var missing: int = maxi(0, eff_max - ws.active_workers)
		var is_stopped: bool = ws.is_mothballed or eff_max <= 0
		var status_kind: String = "mothballed" if is_stopped else ("full" if missing == 0 else "shortage")
		var status_text: String = "封存停工" if is_stopped else ("已聘滿" if missing == 0 else ("缺 %d 人" % missing))
		var hire_bp: int = (ws.active_workers * BASIS_POINTS_DEN) / eff_max if eff_max > 0 else 0

		var out_qty_bf: Array = BigFrac.zero()
		if not is_stopped and ws.active_workers > 0:
			out_qty_bf = BigFrac.mul(
				BigFrac.make_ints(ws.full_output_qty_raw, q_scale),
				BigFrac.make_ints(ws.active_workers, ws.max_workers)
			)

		var mat_cost_bf: Array = BigFrac.zero()
		var in_parts: PackedStringArray = PackedStringArray()
		for row_v in ws.full_input_demands:
			var row: Array = row_v
			var in_gid: String = String(row[0])
			var full_in_raw: int = int(row[1])
			var active_in_bf: Array = BigFrac.zero()
			if not is_stopped and ws.active_workers > 0:
				active_in_bf = BigFrac.mul(
					BigFrac.make_ints(full_in_raw, q_scale),
					BigFrac.make_ints(ws.active_workers, ws.max_workers)
				)
				var in_px_bf: Array = BigFrac.from_int_frac(mkt.current_price(in_gid))
				mat_cost_bf = BigFrac.add(mat_cost_bf, BigFrac.mul(active_in_bf, in_px_bf))
			else:
				active_in_bf = BigFrac.make_ints(full_in_raw, q_scale)
			in_parts.append("%s（%s）" % [good_name_zh(in_gid), _format_trimmed_big_frac(active_in_bf, 1)])
		var input_summary: String = "無（基礎採集）" if in_parts.is_empty() else ("、".join(in_parts))
		var mat_cost_raw: int = Pricing.big_frac_to_money_raw(mat_cost_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES) if not BigFrac.is_zero(mat_cost_bf) else 0

		var w_rate_bf: Array = wages_by_class.get(ws.worker_class, BigFrac.zero())
		var wage_bf: Array = BigFrac.mul(BigFrac.from_int(ws.active_workers), w_rate_bf) if (not is_stopped and ws.active_workers > 0) else BigFrac.zero()
		var wage_raw: int = Pricing.big_frac_to_money_raw(wage_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES) if not BigFrac.is_zero(wage_bf) else 0

		var lr_bf: Array = w_lr_map.get(ws.tier, BigFrac.zero()) if lr_enabled else BigFrac.zero()
		var lr_raw: int = Pricing.big_frac_to_money_raw(lr_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES) if lr_enabled else 0

		var total_cost_bf: Array = BigFrac.add(BigFrac.add(mat_cost_bf, wage_bf), lr_bf)
		var total_cost_raw: int = mat_cost_raw + wage_raw + lr_raw

		var unit_cost_text: String = "停產無產出"
		var out_qty_text: String = "日產 0 件"
		if not BigFrac.is_zero(out_qty_bf):
			var uc_bf: Array = BigFrac.div(total_cost_bf, out_qty_bf)
			unit_cost_text = "每件 %s 兩" % format_frac_decimal(uc_bf, HUD_SILVER_DECIMALS)
			out_qty_text = "日產 %s 件" % _format_trimmed_big_frac(out_qty_bf, 1)

		var out_px_bf: Array = BigFrac.from_int_frac(mkt.current_price(ws.output_good_id))
		var est_rev_bf: Array = BigFrac.mul(out_qty_bf, out_px_bf)
		var est_rev_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(est_rev_bf, BigFrac.from_int(m_scale)))
		var est_margin_raw: int = est_rev_raw - total_cost_raw

		tot_active_w += ws.active_workers
		tot_eff_max_w += eff_max
		tot_missing_w += missing
		tot_mat_raw += mat_cost_raw
		tot_wage_raw += wage_raw
		tot_lr_raw += lr_raw
		tot_cost_raw += total_cost_raw
		tot_margin_raw += est_margin_raw

		ws_rows.append({
			"workshop_id": ws.workshop_id,
			"output_good_id": ws.output_good_id,
			"output_good_name_zh": good_name_zh(ws.output_good_id),
			"tier": ws.tier,
			"tier_label": String(WORKSHOP_TIER_LABELS.get(ws.tier, "初階")),
			"worker_class": ws.worker_class,
			"worker_class_name_zh": String(WORKER_CLASS_NAMES.get(ws.worker_class, "貧民")),
			"active_workers": ws.active_workers,
			"effective_max_workers": eff_max,
			"missing_workers": missing,
			"hire_ratio_bp": hire_bp,
			"status_kind": status_kind,
			"status_text": status_text,
			"out_qty_text": out_qty_text,
			"input_summary": input_summary,
			"mat_cost_raw": mat_cost_raw,
			"mat_cost_text": "%s 兩" % format_money_raw(mat_cost_raw, HUD_SILVER_DECIMALS),
			"wage_raw": wage_raw,
			"wage_text": "%s 兩" % format_money_raw(wage_raw, HUD_SILVER_DECIMALS),
			"land_rent_raw": lr_raw,
			"land_rent_text": "%s 兩" % format_money_raw(lr_raw, HUD_SILVER_DECIMALS),
			"total_cost_raw": total_cost_raw,
			"total_cost_text": "%s 兩" % format_money_raw(total_cost_raw, HUD_SILVER_DECIMALS),
			"unit_cost_text": unit_cost_text,
			"est_margin_raw": est_margin_raw,
			"est_margin_text": "%s 兩" % format_signed_money_raw(est_margin_raw, HUD_SILVER_DECIMALS),
		})

	var tot_hire_bp: int = (tot_active_w * BASIS_POINTS_DEN) / tot_eff_max_w if tot_eff_max_w > 0 else 0
	var tier_lr_refs: Array = []
	for t_i in [1, 2, 3]:
		var tlr_bf: Array = w_lr_map.get(t_i, BigFrac.zero())
		tier_lr_refs.append({
			"tier": t_i,
			"tier_label": "%s工坊" % String(WORKSHOP_TIER_LABELS.get(t_i, "初階")),
			"land_rent_text": "每日 %s 兩" % format_frac_decimal(tlr_bf, HUD_SILVER_DECIMALS),
		})

	var pir: Dictionary = _world.player_industry_rules()
	var cap_tiers: Array = (pir.get("player_workshop_capacity_tiers_pct", [100, 80, 60, 40, 20, 0]) as Array).duplicate()
	var has_wh: bool = _world.get_player_warehouse(city_id, _player_id) != null
	var p_cash_raw: int = player_silver_raw()
	var buildable_ws: Array = _build_buildable_workshops_view(city_id)
	var ws_sites: Array = _build_enriched_construction_sites(city_id, Construction.KIND_WORKSHOP)
	var docked_f: Array = _build_docked_supply_fleets(city_id)
	var ws_groups: Array = _build_workshop_groups_view(city_id, sim) if not (workshops_override is Array) else []

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"has_warehouse": has_wh,
		"is_override_mode": workshops_override is Array,
		"player_silver_raw": p_cash_raw,
		"player_silver_text": "%s 兩" % format_money_raw(p_cash_raw, HUD_SILVER_DECIMALS),
		"owned_count": ws_rows.size(),
		"building_count": ws_sites.size(),
		"total_active_workers": tot_active_w,
		"total_effective_max_workers": tot_eff_max_w,
		"total_missing_workers": tot_missing_w,
		"hire_ratio_bp": tot_hire_bp,
		"hire_summary_text": "全數聘滿" if (ws_rows.size() > 0 and tot_missing_w == 0) else ("尚缺 %d 名匠人" % tot_missing_w),
		"total_daily_cost_raw": tot_cost_raw,
		"total_daily_cost_text": "每日 %s 兩" % format_money_raw(tot_cost_raw, HUD_SILVER_DECIMALS),
		"total_est_margin_raw": tot_margin_raw,
		"total_est_margin_text": "每日 %s 兩" % format_signed_money_raw(tot_margin_raw, HUD_SILVER_DECIMALS),
		"workshops": ws_rows,
		"workshop_groups": ws_groups,
		"capacity_tiers_pct": cap_tiers,
		"buildable_workshops": buildable_ws,
		"construction_sites": ws_sites,
		"docked_fleets": docked_f,
		"specialties": _city_active_specialties_snapshot(city_id, mkt),
		"tier_land_rents": tier_lr_refs,
		"standard_max_workers": DEFAULT_WORKSHOP_WORKERS,
	}


# ---------------------------------------------------------------- M7-2 商棧、住宅與工坊純整數門面

const WORKSHOP_RUNWAY_SHORTAGE_DAYS: int = 3


func _format_material_requirements_text(mat_rows: Array, wh: Warehouse) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for mr_v in mat_rows:
		var mr: Dictionary = mr_v
		var gid: String = String(mr.get("good_id", ""))
		var req_q: int = int(mr.get("required_raw", 0))
		var wh_q: int = wh.quantity_of(gid) if wh != null else int(mr.get("warehouse_stock_raw", 0))
		parts.append("%s（%s，棧存 %s）" % [
			good_name_zh(gid),
			format_qty_raw(req_q, 0),
			format_qty_raw(wh_q, 0),
		])
	return "無" if parts.is_empty() else ("、".join(parts))


func _format_recipe_inputs_text(full_input_demands: Array, q_scale: int) -> String:
	if full_input_demands.is_empty():
		return "無原料需求（採集直出）"
	var parts: PackedStringArray = PackedStringArray()
	for row_v in full_input_demands:
		var row: Array = row_v
		var gid: String = String(row[0])
		var q_raw: int = int(row[1])
		var bf: Array = BigFrac.make_ints(q_raw, maxi(1, q_scale))
		parts.append("%s 日耗 %s" % [good_name_zh(gid), _format_trimmed_big_frac(bf, 2)])
	return "、".join(parts)


func _build_docked_supply_fleets(city_id: String) -> Array:
	var out: Array = []
	if _world == null or city_id.is_empty():
		return out
	var docked: Array = docked_player_fleets_at(city_id)
	var cur_tick: int = _world.current_tick()
	for fl_v in docked:
		var fl: Fleet.FleetInstance = fl_v
		var is_rep: bool = fl.is_repairing(cur_tick)
		var rep_h: int = maxi(0, fl.repair_complete_tick - cur_tick) if is_rep else 0
		var used_bf: Array = fleet_used_cargo_space_big(fl)
		var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
		var rem_bf: Array = fleet_remaining_cargo_space_big(fl)
		out.append({
			"fleet_id": fl.fleet_id,
			"display_name": fleet_display_name(fl),
			"ships_short": _compose_fleet_ships_short(fl),
			"is_repairing": is_rep,
			"repair_rem_hours": rep_h,
			"can_transfer": not is_rep,
			"used_space_text": format_int_comma(BigFrac.ceil_int(used_bf)),
			"total_capacity_text": format_frac_decimal(cap_bf, 0),
			"remaining_space_text": format_int_comma(BigFrac.floor_int(rem_bf)),
		})
	return out


func _build_enriched_construction_sites(city_id: String, kind_filter: String) -> Array:
	var out: Array = []
	if _world == null or city_id.is_empty():
		return out
	var res: Dictionary = _world.list_player_construction_sites(player_account_ref(), city_id)
	if not bool(res.get("ok", false)):
		return out
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var docked: Array = docked_player_fleets_at(city_id)
	var cur_tick: int = _world.current_tick()
	var sites_raw: Array = res.get("sites", []) as Array

	for s_v in sites_raw:
		var s: Dictionary = s_v
		if String(s.get("kind", "")) != kind_filter:
			continue
		var st_s: String = String(s.get("status", Construction.STATUS_GATHERING_MATERIALS))
		var tot_days: int = maxi(1, int(s.get("total_build_days", 1)))
		var rem_days: int = maxi(0, int(s.get("remaining_build_days", 0)))
		var title_zh: String = ""
		var sub_zh: String = ""
		if kind_filter == Construction.KIND_HOUSING:
			var hs: Variant = s.get("housing_spec", {})
			var h_d: Dictionary = hs as Dictionary if (hs is Dictionary) else {}
			var beds: int = int(h_d.get("beds", DEFAULT_HOUSING_BEDS))
			var zr: String = String(h_d.get("zone_ring", ""))
			var zr_lbl: String = String(ZONE_RING_LABELS.get(zr, zr))
			title_zh = "新建標準住宅（%d 床）" % beds
			sub_zh = zr_lbl if not zr_lbl.is_empty() else "待分配地段"
		else:
			var ws: Variant = s.get("workshop_spec", {})
			var w_d: Dictionary = ws as Dictionary if (ws is Dictionary) else {}
			var ogid: String = String(w_d.get("output_good_id", ""))
			var tier_i: int = int(w_d.get("tier", 1))
			title_zh = "新建%s工坊（%s）" % [good_name_zh(ogid), String(WORKSHOP_TIER_LABELS.get(tier_i, "初階"))]
			sub_zh = "滿編 %d 人" % int(w_d.get("max_workers", DEFAULT_WORKSHOP_WORKERS))

		var mat_rows: Array = []
		var wh_supplyable_raw: int = 0
		var tot_req_raw: int = 0
		var tot_deliv_raw: int = 0
		for mr_v in (s.get("materials", []) as Array):
			var mr: Dictionary = mr_v
			var gid: String = String(mr.get("good_id", ""))
			var req_q: int = int(mr.get("required_raw", 0))
			var deliv_q: int = int(mr.get("delivered_raw", 0))
			var short_q: int = int(mr.get("shortfall_raw", 0))
			var bo_rem: int = int(mr.get("buy_order_remaining_raw", 0))
			var bo_px: int = int(mr.get("buy_order_effective_price_raw", 0))
			var wh_stk: int = wh.quantity_of(gid) if wh != null else 0
			var wh_sup: int = mini(short_q, wh_stk)
			wh_supplyable_raw += wh_sup
			tot_req_raw += req_q
			tot_deliv_raw += deliv_q
			var bo_txt: String = "已齊"
			if short_q > 0:
				if bo_rem > 0:
					bo_txt = "急單收購 %s 件 (%s 兩)" % [
						format_qty_raw(bo_rem, 0),
						format_money_raw(bo_px, HUD_SILVER_DECIMALS),
					]
				else:
					bo_txt = "待補 %s 件" % format_qty_raw(short_q, 0)
			mat_rows.append({
				"good_id": gid,
				"name_zh": good_name_zh(gid),
				"required_raw": req_q,
				"delivered_raw": deliv_q,
				"shortfall_raw": short_q,
				"progress_text": "%s（需 %s）" % [format_qty_raw(deliv_q, 0), format_qty_raw(req_q, 0)],
				"warehouse_stock_raw": wh_stk,
				"warehouse_stock_text": format_qty_raw(wh_stk, 0),
				"buy_order_remaining_raw": bo_rem,
				"buy_order_status_text": bo_txt,
			})

		var fleet_supply_map: Dictionary = {}
		var fleet_supplyable_raw: Dictionary = {}
		for fl_v in docked:
			var fl: Fleet.FleetInstance = fl_v
			var fid: String = fl.fleet_id
			var is_rep: bool = fl.is_repairing(cur_tick)
			var sup_sum: int = 0
			if not is_rep and st_s == Construction.STATUS_GATHERING_MATERIALS:
				for mr2_v in mat_rows:
					var mr2: Dictionary = mr2_v
					var sq2: int = int(mr2["shortfall_raw"])
					if sq2 <= 0:
						continue
					sup_sum += mini(sq2, fl.cargo_hold.quantity_of(String(mr2["good_id"])))
			fleet_supply_map[fid] = (not is_rep) and sup_sum > 0
			fleet_supplyable_raw[fid] = sup_sum

		var status_lbl: String = "籌料中"
		if st_s == Construction.STATUS_BUILDING:
			status_lbl = "施工中 · 剩 %d 天（共 %d 天）" % [rem_days, tot_days]

		out.append({
			"project_id": String(s.get("project_id", "")),
			"city_id": city_id,
			"kind": kind_filter,
			"status": st_s,
			"status_label": status_lbl,
			"title_zh": title_zh,
			"subtitle_zh": sub_zh,
			"total_build_days": tot_days,
			"remaining_build_days": rem_days,
			"materials": mat_rows,
			"total_required_raw": tot_req_raw,
			"total_delivered_raw": tot_deliv_raw,
			"can_supply_from_warehouse": (wh != null and wh_supplyable_raw > 0 and st_s == Construction.STATUS_GATHERING_MATERIALS),
			"warehouse_supplyable_raw": wh_supplyable_raw,
			"fleet_supply_map": fleet_supply_map,
			"fleet_supplyable_raw": fleet_supplyable_raw,
		})
	return out


func _build_housing_quote_view(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var q: Dictionary = _world.quote_player_housing_construction(player_account_ref(), city_id)
	if not bool(q.get("ok", false)):
		return q
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var zr: String = String(q.get("zone_ring", ""))
	var cash_raw: int = int(q.get("cash_cost_raw", 0))
	var lr_raw: int = int(q.get("daily_land_rent_raw", 0))
	var m_rows_in: Array = q.get("material_rows", []) as Array
	var m_rows_out: Array = []
	for mr_v in m_rows_in:
		var mr: Dictionary = mr_v
		var gid: String = String(mr.get("good_id", ""))
		var req_q: int = int(mr.get("required_raw", 0))
		var wh_q: int = int(mr.get("warehouse_stock_raw", 0))
		m_rows_out.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
			"required_raw": req_q,
			"required_text": format_qty_raw(req_q, 0),
			"warehouse_stock_raw": wh_q,
			"warehouse_stock_text": format_qty_raw(wh_q, 0),
			"market_stock_raw": int(mr.get("market_stock_raw", 0)),
		})
	var has_wh_h: bool = bool(q.get("has_warehouse", false))
	var can_b_h: bool = bool(q.get("can_build", false))
	var rsn_h: String = String(q.get("reason", ""))
	if is_polity_governance_active():
		var pg_h: RefCounted = _world.polity_governance()
		var gate_h: Dictionary = pg_h.call("can_build_property", city_id, player_account_ref(), has_wh_h) as Dictionary
		if not bool(gate_h.get("ok", false)):
			can_b_h = false
			var req_t_h: int = int((pg_h.call("config") as Dictionary).get("min_tier_for_property", 2))
			rsn_h = "須先於本港設立商棧" if not has_wh_h else ("須於「%s」達%s以上方可購地興建民宅" % [city_trade_circle_name_zh(city_id), STANDING_TIER_NAMES_ZH[clampi(req_t_h, 0, STANDING_TIER_NAMES_ZH.size() - 1)]])
	return {
		"ok": true,
		"city_id": city_id,
		"has_warehouse": has_wh_h,
		"beds": int(q.get("beds", DEFAULT_HOUSING_BEDS)),
		"build_days": int(q.get("build_days", 10)),
		"zone_ring": zr,
		"zone_label_zh": String(ZONE_RING_LABELS.get(zr, zr)),
		"cash_cost_raw": cash_raw,
		"cash_cost_text": "%s 兩" % format_money_raw(cash_raw, HUD_SILVER_DECIMALS),
		"daily_land_rent_raw": lr_raw,
		"daily_land_rent_text": "每日 %s 兩" % format_money_raw(lr_raw, HUD_SILVER_DECIMALS),
		"material_rows": m_rows_out,
		"materials_summary_text": _format_material_requirements_text(m_rows_out, wh),
		"can_build": can_b_h,
		"reason": rsn_h,
	}


func _build_buildable_workshops_view(city_id: String) -> Array:
	var out: Array = []
	if _world == null or city_id.is_empty():
		return out
	var res: Dictionary = _world.list_player_buildable_workshops(player_account_ref(), city_id)
	if not bool(res.get("ok", false)):
		return out
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var has_wh_w: bool = wh != null
	var pg_w_ok: bool = true
	var pg_w_rsn: String = ""
	if is_polity_governance_active():
		var pg_w: RefCounted = _world.polity_governance()
		var gate_w: Dictionary = pg_w.call("can_build_property", city_id, player_account_ref(), has_wh_w) as Dictionary
		if not bool(gate_w.get("ok", false)):
			pg_w_ok = false
			var req_t_w: int = int((pg_w.call("config") as Dictionary).get("min_tier_for_property", 2))
			pg_w_rsn = "須先於本港設立商棧" if not has_wh_w else ("須於「%s」達%s以上方可興建工坊" % [city_trade_circle_name_zh(city_id), STANDING_TIER_NAMES_ZH[clampi(req_t_w, 0, STANDING_TIER_NAMES_ZH.size() - 1)]])
	var qs: int = qty_scale()
	for opt_v in (res.get("options", []) as Array):
		var q: Dictionary = opt_v
		var gid: String = String(q.get("output_good_id", ""))
		var tier_i: int = int(q.get("tier", 1))
		var wcls: int = int(q.get("worker_class", Settlement.ResidentClass.POOR))
		var cash_raw: int = int(q.get("cash_cost_raw", 0))
		var lr_raw: int = int(q.get("daily_land_rent_raw", 0))
		var out_raw: int = int(q.get("full_output_qty_raw", 0))
		var out_bf: Array = BigFrac.make_ints(out_raw, maxi(1, qs))
		var m_rows_in: Array = q.get("material_rows", []) as Array
		var m_rows_out: Array = []
		for mr_v in m_rows_in:
			var mr: Dictionary = mr_v
			var mgid: String = String(mr.get("good_id", ""))
			var req_q: int = int(mr.get("required_raw", 0))
			var wh_q: int = int(mr.get("warehouse_stock_raw", 0))
			m_rows_out.append({
				"good_id": mgid,
				"name_zh": good_name_zh(mgid),
				"required_raw": req_q,
				"required_text": format_qty_raw(req_q, 0),
				"warehouse_stock_raw": wh_q,
				"warehouse_stock_text": format_qty_raw(wh_q, 0),
			})
		var can_b_opt: bool = bool(q.get("can_build", false)) and pg_w_ok
		var rsn_opt: String = String(q.get("reason", "")) if pg_w_ok else pg_w_rsn
		out.append({
			"output_good_id": gid,
			"output_good_name_zh": good_name_zh(gid),
			"recipe_id": String(q.get("recipe_id", "")),
			"tier": tier_i,
			"tier_label": String(WORKSHOP_TIER_LABELS.get(tier_i, "初階")),
			"worker_class": wcls,
			"worker_class_name_zh": String(WORKER_CLASS_NAMES.get(wcls, "貧民")),
			"max_workers": int(q.get("max_workers", DEFAULT_WORKSHOP_WORKERS)),
			"full_output_qty_raw": out_raw,
			"full_output_text": "日產 %s 件" % _format_trimmed_big_frac(out_bf, 2),
			"inputs_summary_text": _format_recipe_inputs_text(q.get("full_input_demands", []) as Array, qs),
			"build_days": int(q.get("build_days", 14)),
			"cash_cost_raw": cash_raw,
			"cash_cost_text": "%s 兩" % format_money_raw(cash_raw, HUD_SILVER_DECIMALS),
			"daily_land_rent_raw": lr_raw,
			"daily_land_rent_text": "每日 %s 兩" % format_money_raw(lr_raw, HUD_SILVER_DECIMALS),
			"material_rows": m_rows_out,
			"materials_summary_text": _format_material_requirements_text(m_rows_out, wh),
			"can_build": can_b_opt,
			"reason": rsn_opt,
		})
	return out


func _build_workshop_groups_view(city_id: String, sim: SingleCitySimulation) -> Array:
	var out: Array = []
	if _world == null or sim == null:
		return out
	var pa_ref: Array = player_account_ref()
	var insp: Dictionary = _world.inspect_player_workshop_groups(pa_ref, city_id)
	if not bool(insp.get("ok", false)):
		return out
	var groups_raw: Array = insp.get("groups", []) as Array
	if groups_raw.is_empty():
		return out

	var qs: int = qty_scale()
	var mkt: Market = sim.market()
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var player_key: String = "%s:%s" % [String(pa_ref[0]), String(pa_ref[1])]

	var ws_by_good: Dictionary = {}
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if not _is_player_owner_acct(ws.owner_account):
			continue
		if not ws_by_good.has(ws.output_good_id):
			ws_by_good[ws.output_good_id] = []
		(ws_by_good[ws.output_good_id] as Array).append(ws)

	var acct_by_good: Dictionary = {}
	var acct_eng: Accounting = _world.accounting_engine()
	if acct_eng != null:
		var g_buckets: Dictionary = acct_eng.workshop_group_buckets()
		for gb_v in g_buckets.values():
			var gb: Accounting.WorkshopGroupPnLBucket = gb_v
			if gb.owner_key != player_key or gb.city_id != city_id:
				continue
			var gid_k: String = gb.output_good_id
			var cur_a: Dictionary = acct_by_good.get(gid_k, {
				"wages_raw": 0,
				"land_rent_raw": 0,
				"input_cost_raw": 0,
				"output_value_raw": 0,
				"output_qty_raw": 0,
			})
			cur_a["wages_raw"] = int(cur_a["wages_raw"]) + gb.wages_paid_raw
			cur_a["land_rent_raw"] = int(cur_a["land_rent_raw"]) + gb.land_rent_raw
			cur_a["input_cost_raw"] = int(cur_a["input_cost_raw"]) + gb.internal_input_cost_raw
			cur_a["output_value_raw"] = int(cur_a["output_value_raw"]) + gb.internal_output_value_raw
			cur_a["output_qty_raw"] = int(cur_a["output_qty_raw"]) + gb.output_qty_raw
			acct_by_good[gid_k] = cur_a

	for g_v in groups_raw:
		var g: Dictionary = g_v
		var gid: String = String(g.get("output_good_id", ""))
		var tier_i: int = int(g.get("tier", 1))
		var wcls: int = int(g.get("worker_class", Settlement.ResidentClass.POOR))
		var ws_cnt: int = int(g.get("workshop_count", 0))
		var moth_cnt: int = int(g.get("mothballed_count", 0))
		var cap_pct: int = int(g.get("capacity_pct", 100))
		var is_moth: bool = (cap_pct <= 0) or (ws_cnt > 0 and moth_cnt >= ws_cnt)
		var act_w: int = int(g.get("active_workers_sum", 0))
		var eff_w: int = int(g.get("effective_max_workers_sum", 0))
		var max_w: int = int(g.get("max_workers_sum", 0))
		var lr_raw: int = int(g.get("daily_land_rent_raw", 0))
		var out_stk_raw: int = int(g.get("warehouse_output_stock_raw", 0))

		var list_ws: Array = ws_by_good.get(gid, []) as Array
		var est_out_bf: Array = BigFrac.zero()
		var demand_bf_by_good: Dictionary = {}
		var full_demand_bf_by_good: Dictionary = {}
		var demand_order: Array = []

		for ws2_v in list_ws:
			var ws2: SingleCitySimulation.WorkshopState = ws2_v
			var ref_w: int = ws2.active_workers if ws2.active_workers > 0 else ws2.effective_max_workers()
			if not ws2.is_mothballed and ref_w > 0:
				var w_out_bf: Array = BigFrac.mul(
					BigFrac.make_ints(ws2.full_output_qty_raw, maxi(1, qs)),
					BigFrac.make_ints(ref_w, maxi(1, ws2.max_workers))
				)
				est_out_bf = BigFrac.add(est_out_bf, w_out_bf)
			for row_v in ws2.full_input_demands:
				var row: Array = row_v
				var in_gid: String = String(row[0])
				var full_in_raw: int = int(row[1])
				if not demand_order.has(in_gid):
					demand_order.append(in_gid)
				var f_in_bf: Array = BigFrac.make_ints(full_in_raw, maxi(1, qs))
				var prev_f: Array = full_demand_bf_by_good.get(in_gid, BigFrac.zero())
				full_demand_bf_by_good[in_gid] = BigFrac.add(prev_f, f_in_bf)
				if not ws2.is_mothballed and ref_w > 0:
					var act_in_bf: Array = BigFrac.mul(f_in_bf, BigFrac.make_ints(ref_w, maxi(1, ws2.max_workers)))
					var prev_d: Array = demand_bf_by_good.get(in_gid, BigFrac.zero())
					demand_bf_by_good[in_gid] = BigFrac.add(prev_d, act_in_bf)

		var inputs_detail: Array = []
		var in_parts: PackedStringArray = PackedStringArray()
		var has_min_runway: bool = false
		var min_runway_bf: Array = BigFrac.zero()
		var any_zero_stock: bool = false
		for in_gid_v in demand_order:
			var in_gid: String = String(in_gid_v)
			var stk_raw: int = wh.quantity_of(in_gid) if wh != null else 0
			var stk_bf: Array = BigFrac.make_ints(stk_raw, maxi(1, qs))
			var d_bf: Array = demand_bf_by_good.get(in_gid, BigFrac.zero())
			var f_bf: Array = full_demand_bf_by_good.get(in_gid, BigFrac.zero())
			var show_bf: Array = f_bf if is_moth else d_bf
			in_parts.append("%s 日耗 %s（棧存 %s）" % [
				good_name_zh(in_gid),
				_format_trimmed_big_frac(show_bf, 2),
				format_qty_raw(stk_raw, 0),
			])
			var r_bf: Array = BigFrac.zero()
			if not is_moth and BigFrac.sign_of(d_bf) > 0:
				r_bf = BigFrac.div(stk_bf, d_bf)
				if stk_raw <= 0:
					any_zero_stock = true
				if not has_min_runway or BigFrac.cmp(r_bf, min_runway_bf) < 0:
					min_runway_bf = r_bf
					has_min_runway = true
			inputs_detail.append({
				"good_id": in_gid,
				"name_zh": good_name_zh(in_gid),
				"daily_demand_bf": d_bf,
				"daily_demand_text": "日耗 %s" % _format_trimmed_big_frac(show_bf, 2),
				"warehouse_stock_raw": stk_raw,
				"warehouse_stock_text": format_qty_raw(stk_raw, 0),
			})

		var inputs_summary_txt: String = "無原料需求（採集直出）" if demand_order.is_empty() else ("、".join(in_parts))
		var supply_days_txt: String = "無須備料"
		var is_mat_shortage: bool = false
		if not demand_order.is_empty():
			if is_moth:
				supply_days_txt = "已封存停產"
			elif any_zero_stock or (has_min_runway and BigFrac.is_zero(min_runway_bf)):
				supply_days_txt = "原料短缺（可撐 0 天）"
				is_mat_shortage = true
			elif has_min_runway:
				supply_days_txt = "本棧原料可撐 %s 天" % _format_trimmed_big_frac(min_runway_bf, 1)
				if BigFrac.cmp(min_runway_bf, BigFrac.from_int(WORKSHOP_RUNWAY_SHORTAGE_DAYS)) < 0:
					is_mat_shortage = true

		var ac: Dictionary = acct_by_good.get(gid, {}) as Dictionary
		var ac_wages: int = int(ac.get("wages_raw", 0))
		var ac_lr: int = int(ac.get("land_rent_raw", 0))
		var ac_in: int = int(ac.get("input_cost_raw", 0))
		var ac_out_val: int = int(ac.get("output_value_raw", 0))
		var ac_out_qty: int = int(ac.get("output_qty_raw", 0))
		var ac_tot_cost: int = ac_in + ac_wages + ac_lr

		var status_lbl: String = "封存停工"
		if not is_moth:
			if is_mat_shortage:
				status_lbl = "%d%% 運轉（缺料）" % cap_pct
			elif act_w < eff_w:
				status_lbl = "%d%% 運轉（待招 %d 人）" % [cap_pct, eff_w - act_w]
			else:
				status_lbl = "%d%% 運轉" % cap_pct

		var spot_bf: Array = BigFrac.from_int_frac(mkt.current_price(gid))
		out.append({
			"city_id": city_id,
			"output_good_id": gid,
			"output_good_name_zh": good_name_zh(gid),
			"recipe_id": String(g.get("recipe_id", "")),
			"tier": tier_i,
			"tier_label": String(WORKSHOP_TIER_LABELS.get(tier_i, "初階")),
			"worker_class": wcls,
			"worker_class_name_zh": String(WORKER_CLASS_NAMES.get(wcls, "貧民")),
			"workshop_count": ws_cnt,
			"mothballed_count": moth_cnt,
			"is_mothballed": is_moth,
			"capacity_pct": cap_pct,
			"status_label": status_lbl,
			"active_workers_sum": act_w,
			"effective_max_workers_sum": eff_w,
			"max_workers_sum": max_w,
			"daily_land_rent_raw": lr_raw,
			"daily_land_rent_text": "每日 %s 兩" % format_money_raw(lr_raw, HUD_SILVER_DECIMALS),
			"warehouse_output_stock_raw": out_stk_raw,
			"warehouse_output_stock_text": "%s 件" % format_qty_raw(out_stk_raw, 0),
			"est_daily_output_text": "日產 %s 件" % _format_trimmed_big_frac(est_out_bf, 1) if not is_moth else "日產 0 件",
			"spot_price_text": "%s 兩" % format_frac_decimal(spot_bf, HUD_SILVER_DECIMALS),
			"inputs_detail": inputs_detail,
			"inputs_summary_text": inputs_summary_txt,
			"supply_days_text": supply_days_txt,
			"is_material_shortage": is_mat_shortage,
			"acct_wages_paid_raw": ac_wages,
			"acct_wages_paid_text": "%s 兩" % format_money_raw(ac_wages, HUD_SILVER_DECIMALS),
			"acct_land_rent_raw": ac_lr,
			"acct_land_rent_text": "%s 兩" % format_money_raw(ac_lr, HUD_SILVER_DECIMALS),
			"acct_input_cost_raw": ac_in,
			"acct_input_cost_text": "%s 兩" % format_money_raw(ac_in, HUD_SILVER_DECIMALS),
			"acct_output_value_raw": ac_out_val,
			"acct_output_value_text": "%s 兩" % format_money_raw(ac_out_val, HUD_SILVER_DECIMALS),
			"acct_total_production_cost_raw": ac_tot_cost,
			"acct_total_production_cost_text": "%s 兩" % format_money_raw(ac_tot_cost, HUD_SILVER_DECIMALS),
			"acct_output_qty_raw": ac_out_qty,
			"acct_output_qty_text": "%s 件" % format_qty_raw(ac_out_qty, 0),
		})
	return out


func build_warehouse_modal_data(city_id: String, selected_fleet_id: String = "") -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var pa_ref: Array = player_account_ref()
	var q_est: Dictionary = _world.quote_establish_player_warehouse(pa_ref, city_id)
	if not bool(q_est.get("ok", false)):
		return {}
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var has_wh: bool = wh != null
	var qs: int = qty_scale()
	var m_scale: int = money_scale()

	var net_flow_by_good: Dictionary = {}
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if not _is_player_owner_acct(ws.owner_account) or ws.is_mothballed:
			continue
		var ref_w: int = ws.active_workers if ws.active_workers > 0 else ws.effective_max_workers()
		if ref_w <= 0:
			continue
		var scale_bf: Array = BigFrac.make_ints(ref_w, maxi(1, ws.max_workers))
		var out_bf: Array = BigFrac.mul(BigFrac.make_ints(ws.full_output_qty_raw, maxi(1, qs)), scale_bf)
		var prev_out: Array = net_flow_by_good.get(ws.output_good_id, BigFrac.zero())
		net_flow_by_good[ws.output_good_id] = BigFrac.add(prev_out, out_bf)
		for row_v in ws.full_input_demands:
			var row: Array = row_v
			var in_gid: String = String(row[0])
			var in_bf: Array = BigFrac.mul(BigFrac.make_ints(int(row[1]), maxi(1, qs)), scale_bf)
			var prev_in: Array = net_flow_by_good.get(in_gid, BigFrac.zero())
			net_flow_by_good[in_gid] = BigFrac.sub(prev_in, in_bf)

	var good_rows: Array = []
	var local_total_qty_raw: int = 0
	var local_total_book_raw: int = 0
	var local_total_acct_raw: int = 0
	for g_v in _active_goods_list:
		var g: Dictionary = g_v
		var gid: String = String(g["good_id"])
		var slot: PackedInt64Array = wh.slot_of(gid) if wh != null else PackedInt64Array([0, 0, 0])
		var q_raw: int = int(slot[Warehouse.SLOT_QTY])
		var cost_raw: int = int(slot[Warehouse.SLOT_COST])
		var acct_raw: int = int(slot[Warehouse.SLOT_ACCT])
		local_total_qty_raw += q_raw
		local_total_book_raw += cost_raw
		local_total_acct_raw += acct_raw

		var avg_txt: String = "—"
		if q_raw > 0:
			var avg_bf: Array = BigFrac.div(BigFrac.make_ints(cost_raw, m_scale), BigFrac.make_ints(q_raw, qs))
			avg_txt = "%s 兩" % format_frac_decimal(avg_bf, HUD_SILVER_DECIMALS)

		var flow_bf: Array = net_flow_by_good.get(gid, BigFrac.zero())
		var flow_sign: int = BigFrac.sign_of(flow_bf)
		var flow_txt: String = "—"
		if flow_sign > 0:
			flow_txt = "日產 +%s" % _format_trimmed_big_frac(flow_bf, 2)
		elif flow_sign < 0:
			flow_txt = "日耗 %s" % _format_trimmed_big_frac(flow_bf, 2)

		var qty_txt: String = format_qty_raw(q_raw, 0)
		good_rows.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
			"qty_raw": q_raw,
			"qty_units": q_raw / qs,
			"qty_text": qty_txt,
			"avg_cost_text": avg_txt,
			"book_value_raw": cost_raw,
			"book_value_text": "%s 兩" % format_money_raw(cost_raw, HUD_SILVER_DECIMALS),
			"accounting_value_raw": acct_raw,
			"accounting_value_text": "%s 兩" % format_money_raw(acct_raw, HUD_SILVER_DECIMALS),
			"ws_flow_sign": flow_sign,
			"ws_flow_text": flow_txt,
			"has_stock": q_raw > 0,
			"has_workshop_flow": flow_sign != 0,
			"is_relevant": (q_raw > 0) or (flow_sign != 0),
		})

	var docked_raw: Array = docked_player_fleets_at(city_id)
	var docked_fleets: Array = _build_docked_supply_fleets(city_id)
	var fl_by_id: Dictionary = {}
	for fl_v in docked_raw:
		var fl: Fleet.FleetInstance = fl_v
		fl_by_id[fl.fleet_id] = fl
	for df_v in docked_fleets:
		var df: Dictionary = df_v
		var fid: String = String(df["fleet_id"])
		var fl_obj: Fleet.FleetInstance = fl_by_id.get(fid, null)
		var is_rep: bool = bool(df.get("is_repairing", false))
		var cargo_by_good: Dictionary = {}
		if fl_obj != null:
			for g_v2 in _active_goods_list:
				var gid2: String = String((g_v2 as Dictionary)["good_id"])
				var fq_raw: int = fl_obj.cargo_hold.quantity_of(gid2)
				var fc_raw: int = fl_obj.cargo_hold.total_cost_of(gid2)
				var f_avg_txt: String = "—"
				if fq_raw > 0:
					var f_avg_bf: Array = BigFrac.div(BigFrac.make_ints(fc_raw, m_scale), BigFrac.make_ints(fq_raw, qs))
					f_avg_txt = "%s 兩" % format_frac_decimal(f_avg_bf, HUD_SILVER_DECIMALS)
				var wh_q_raw: int = wh.quantity_of(gid2) if wh != null else 0
				var max_ld: int = max_fleet_units_for_transfer(fl_obj, gid2, wh_q_raw) if (wh != null and not is_rep) else 0
				var max_un: int = (maxi(0, fq_raw) / qs) if (wh != null and not is_rep) else 0
				cargo_by_good[gid2] = {
					"qty_raw": fq_raw,
					"qty_units": fq_raw / qs,
					"qty_text": format_qty_raw(fq_raw, 0),
					"avg_cost_text": f_avg_txt,
					"max_load_units": max_ld,
					"max_unload_units": max_un,
				}
		df["cargo_by_good"] = cargo_by_good

	var active_fid: String = ""
	for df_v2 in docked_fleets:
		if String((df_v2 as Dictionary)["fleet_id"]) == selected_fleet_id:
			active_fid = selected_fleet_id
			break
	if active_fid.is_empty() and not docked_fleets.is_empty():
		active_fid = String((docked_fleets[0] as Dictionary)["fleet_id"])

	var wh_sum: Dictionary = _world.list_player_warehouses_summary(pa_ref)
	var all_sites_res: Dictionary = _world.list_player_construction_sites(pa_ref, "")
	var bld_h_by_city: Dictionary = {}
	var bld_w_by_city: Dictionary = {}
	if bool(all_sites_res.get("ok", false)):
		for s_v in (all_sites_res.get("sites", []) as Array):
			var sd: Dictionary = s_v
			var s_cid: String = String(sd.get("city_id", ""))
			if String(sd.get("kind", "")) == Construction.KIND_HOUSING:
				bld_h_by_city[s_cid] = int(bld_h_by_city.get(s_cid, 0)) + 1
			elif String(sd.get("kind", "")) == Construction.KIND_WORKSHOP:
				bld_w_by_city[s_cid] = int(bld_w_by_city.get(s_cid, 0)) + 1

	var overview_rows: Array = []
	for p_v in (wh_sum.get("ports", []) as Array):
		var p: Dictionary = p_v
		var cid_p: String = String(p.get("city_id", ""))
		var p_has_wh: bool = bool(p.get("has_warehouse", false))
		var p_has_docked: bool = has_docked_player_fleet_at(cid_p)
		var is_home: bool = (cid_p == _player_home_port_id)
		var st_zh: String = "母港" if is_home else ("已設棧" if p_has_wh else "未設棧")
		var stk_sum_raw: int = 0
		for sr_v in (p.get("stock_rows", []) as Array):
			stk_sum_raw += int((sr_v as Dictionary).get("qty_raw", 0))
		var val_raw: int = int(p.get("total_accounting_value_raw", 0))
		var h_done: int = int(p.get("player_housing_count", 0))
		var h_bld: int = int(bld_h_by_city.get(cid_p, 0))
		var w_done: int = int(p.get("player_workshop_count", 0))
		var w_bld: int = int(bld_w_by_city.get(cid_p, 0))
		overview_rows.append({
			"city_id": cid_p,
			"name_zh": node_name_zh(cid_p),
			"is_home_port": is_home,
			"has_warehouse": p_has_wh,
			"has_docked_fleet": p_has_docked,
			"can_access": p_has_wh or p_has_docked,
			"status_text": st_zh,
			"total_stock_raw": stk_sum_raw,
			"total_stock_text": format_qty_raw(stk_sum_raw, 0) if p_has_wh else "—",
			"total_value_raw": val_raw,
			"total_value_text": ("%s 兩" % format_money_raw(val_raw, HUD_SILVER_DECIMALS)) if p_has_wh else "—",
			"housing_done_count": h_done,
			"housing_building_count": h_bld,
			"housing_text": "%d（共 %d）" % [h_done, h_bld],
			"workshop_done_count": w_done,
			"workshop_building_count": w_bld,
			"workshop_text": "%d（共 %d）" % [w_done, w_bld],
			"keeper_active_count": int(_world.warehouse_keeper().call("active_rule_count", cid_p)) if (_world != null and _world.warehouse_keeper() != null) else 0,
		})

	var has_docked_local: bool = not docked_fleets.is_empty()
	var can_est: bool = bool(q_est.get("can_establish", false))
	var est_reason: String = String(q_est.get("reason", ""))
	if not has_wh and not has_docked_local:
		can_est = false
		est_reason = "須派本號船隊停泊當地，方可開立分棧"
	elif not has_wh and is_polity_governance_active():
		var pg_wh: RefCounted = _world.polity_governance()
		var gate_wh: Dictionary = pg_wh.call("can_build_warehouse", city_id, player_account_ref(), has_docked_local) as Dictionary
		if not bool(gate_wh.get("ok", false)):
			can_est = false
			var req_t_wh: int = int((pg_wh.call("config") as Dictionary).get("min_tier_for_warehouse", 1))
			est_reason = "須於「%s」達%s以上並有船隊停泊，方可設立商棧" % [
				city_trade_circle_name_zh(city_id),
				STANDING_TIER_NAMES_ZH[clampi(req_t_wh, 0, STANDING_TIER_NAMES_ZH.size() - 1)],
			]

	var est_fee_raw: int = int(q_est.get("establish_fee_raw", 0))
	var p_bal_raw: int = int(q_est.get("player_balance_raw", player_silver_raw()))
	var tot_all_val_raw: int = int(wh_sum.get("total_accounting_value_raw", 0))
	var status_label: String = "母港商棧" if city_id == _player_home_port_id else ("已設分號" if has_wh else "尚未設棧")

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"is_home_port": city_id == _player_home_port_id,
		"has_warehouse": has_wh,
		"has_docked_fleet": has_docked_local,
		"status_label": status_label,
		"establish_fee_raw": est_fee_raw,
		"establish_fee_text": "%s 兩" % format_money_raw(est_fee_raw, HUD_SILVER_DECIMALS),
		"can_establish": can_est,
		"establish_reason": est_reason,
		"player_silver_raw": p_bal_raw,
		"player_silver_text": "%s 兩" % format_money_raw(p_bal_raw, HUD_SILVER_DECIMALS),
		"local_total_qty_raw": local_total_qty_raw,
		"local_total_qty_text": "%s 件" % format_qty_raw(local_total_qty_raw, 0),
		"local_total_book_raw": local_total_book_raw,
		"local_total_book_text": "%s 兩" % format_money_raw(local_total_book_raw, HUD_SILVER_DECIMALS),
		"local_total_acct_raw": local_total_acct_raw,
		"local_total_acct_text": "%s 兩" % format_money_raw(local_total_acct_raw, HUD_SILVER_DECIMALS),
		"good_rows": good_rows,
		"docked_fleets": docked_fleets,
		"selected_fleet_id": active_fid,
		"all_ports_overview": overview_rows,
		"established_count": int(wh_sum.get("established_count", 0)),
		"total_ports": int(wh_sum.get("total_ports", _world.list_city_ids().size())),
		"total_all_ports_value_raw": tot_all_val_raw,
		"total_all_ports_value_text": "%s 兩" % format_money_raw(tot_all_val_raw, HUD_SILVER_DECIMALS),
	}


func execute_establish_player_warehouse(city_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	# [A6] 必須當下有我方船隊停泊於當地港口，方可開立新分棧
	var has_docked: bool = has_docked_player_fleet_at(city_id)
	if not has_docked:
		return {
			"ok": false,
			"error": "FogOfWarError",
			"message": "須派本號船隊停泊當地，方可開立分棧",
		}
	if is_polity_governance_active():
		var pg_wh: RefCounted = _world.polity_governance()
		var gate_wh: Dictionary = pg_wh.call("can_build_warehouse", city_id, player_account_ref(), has_docked) as Dictionary
		if not bool(gate_wh.get("ok", false)):
			var req_t_wh: int = int((pg_wh.call("config") as Dictionary).get("min_tier_for_warehouse", 1))
			return {
				"ok": false,
				"error": "PolityStandingError",
				"message": "須於「%s」達%s以上並有船隊停泊，方可設立商棧" % [
					city_trade_circle_name_zh(city_id),
					STANDING_TIER_NAMES_ZH[clampi(req_t_wh, 0, STANDING_TIER_NAMES_ZH.size() - 1)],
				],
			}
	var res: Dictionary = _world.player_establish_warehouse(player_account_ref(), city_id)
	if not bool(res.get("ok", false)):
		res["message"] = String(res.get("message", _translate_shipyard_err(String(res.get("error", "")), "開立本號商棧失敗")))
		return res
	_refresh_visited_ports()
	refresh_port_tiers()
	var fee_raw: int = int(res.get("establish_fee_raw", 0))
	_log_player_action("establish_warehouse", city_id, city_id, fee_raw)
	res["message"] = "已於%s設立本號商棧分號（開辦規費 %s 兩）" % [
		node_name_zh(city_id),
		format_money_raw(fee_raw, HUD_SILVER_DECIMALS),
	]
	return res


func execute_warehouse_fleet_transfer(
		city_id: String,
		fleet_id: String,
		good_id: String,
		qty: int,
		to_fleet: bool) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	if wh == null:
		return {"ok": false, "error": "KeyError", "message": "本港尚未設立本號商棧"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id) if not fleet_id.is_empty() else null
	if fl == null or fl.status != Fleet.STATUS_DOCKED or String(fl.current_port_id) != city_id:
		return {"ok": false, "error": "FleetNotDockedError", "message": "目標船隊未停泊於本港"}
	if fl.is_repairing(_world.current_tick()):
		return {"ok": false, "error": Fleet.ERR_REPAIR_IN_PROGRESS, "message": "目標船隊正在船塢維修中，暫不可裝卸貨物"}

	var qs: int = qty_scale()
	var g_zh: String = good_name_zh(good_id)
	var transfer_raw: int = 0
	var eff_units: int = 0
	if to_fleet:
		var max_u: int = max_fleet_units_for_transfer(fl, good_id, wh.quantity_of(good_id))
		if max_u <= 0:
			return {"ok": false, "error": "ValueError", "message": "商棧無存貨或船艙剩餘空間不足"}
		eff_units = max_u if qty <= 0 else mini(qty, max_u)
		transfer_raw = eff_units * qs
		var res_ld: Dictionary = _world.player_load_from_warehouse(fleet_id, good_id, transfer_raw)
		if not bool(res_ld.get("ok", false)):
			res_ld["message"] = String(res_ld.get("message", _translate_shipyard_err(String(res_ld.get("error", "")), "裝船失敗")))
			return res_ld
		res_ld["executed_units"] = eff_units
		res_ld["executed_raw"] = transfer_raw
		res_ld["message"] = "已自商棧免稅裝載 %s（%d 件）上 %s" % [g_zh, eff_units, fleet_display_name(fl)]
		return res_ld

	var held_raw: int = fl.cargo_hold.quantity_of(good_id)
	if held_raw <= 0:
		return {"ok": false, "error": "InsufficientStockError", "message": "船艙未持有 %s" % g_zh}
	var max_un: int = held_raw / qs
	if qty <= 0:
		transfer_raw = held_raw
		eff_units = max_un
	else:
		if max_un <= 0:
			return {"ok": false, "error": "InsufficientStockError", "message": "船艙不足 1 整件 %s" % g_zh}
		eff_units = mini(qty, max_un)
		transfer_raw = eff_units * qs
	var res_un: Dictionary = _world.player_unload_to_warehouse(fleet_id, good_id, transfer_raw)
	if not bool(res_un.get("ok", false)):
		res_un["message"] = String(res_un.get("message", _translate_shipyard_err(String(res_un.get("error", "")), "卸棧失敗")))
		return res_un
	res_un["executed_units"] = eff_units
	res_un["executed_raw"] = transfer_raw
	res_un["message"] = "已將 %s（%s 件）免稅卸入%s商棧" % [
		g_zh,
		format_qty_raw(transfer_raw, 0 if (transfer_raw % qs) == 0 else 1),
		node_name_zh(city_id),
	]
	return res_un


func execute_build_player_housing(city_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	if is_polity_governance_active():
		var pg_h: RefCounted = _world.polity_governance()
		var has_wh_h: bool = _world.get_player_warehouse(city_id, _player_id) != null
		var gate_h: Dictionary = pg_h.call("can_build_property", city_id, player_account_ref(), has_wh_h) as Dictionary
		if not bool(gate_h.get("ok", false)):
			var req_t_h: int = int((pg_h.call("config") as Dictionary).get("min_tier_for_property", 2))
			return {
				"ok": false,
				"error": "PolityStandingError",
				"message": "須先於本港設立商棧" if not has_wh_h else ("須於「%s」達%s以上方可購地興建民宅" % [city_trade_circle_name_zh(city_id), STANDING_TIER_NAMES_ZH[clampi(req_t_h, 0, STANDING_TIER_NAMES_ZH.size() - 1)]]),
			}
	var res: Dictionary = _world.player_build_housing(player_account_ref(), city_id)
	if not bool(res.get("ok", false)):
		res["message"] = String(res.get("message", _translate_shipyard_err(String(res.get("error", "")), "立項興建住宅失敗")))
		return res
	refresh_port_tiers()
	var proj: Dictionary = res.get("project", {}) as Dictionary
	var q: Dictionary = res.get("quote", {}) as Dictionary
	res["project_id"] = String(proj.get("project_id", ""))
	_log_player_action("build_housing", city_id, String(res["project_id"]), int(q.get("cash_cost_raw", 0)))
	res["message"] = "已於%s立項興建住宅（預付規費 %s 兩，可自商棧或船艙直投建材）" % [
		node_name_zh(city_id),
		format_money_raw(int(q.get("cash_cost_raw", 0)), HUD_SILVER_DECIMALS),
	]
	return res


func execute_build_player_workshop(city_id: String, good_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	if is_polity_governance_active():
		var pg_w: RefCounted = _world.polity_governance()
		var has_wh_w: bool = _world.get_player_warehouse(city_id, _player_id) != null
		var gate_w: Dictionary = pg_w.call("can_build_property", city_id, player_account_ref(), has_wh_w) as Dictionary
		if not bool(gate_w.get("ok", false)):
			var req_t_w: int = int((pg_w.call("config") as Dictionary).get("min_tier_for_property", 2))
			return {
				"ok": false,
				"error": "PolityStandingError",
				"message": "須先於本港設立商棧" if not has_wh_w else ("須於「%s」達%s以上方可興建工坊" % [city_trade_circle_name_zh(city_id), STANDING_TIER_NAMES_ZH[clampi(req_t_w, 0, STANDING_TIER_NAMES_ZH.size() - 1)]]),
			}
	var res: Dictionary = _world.player_build_workshop(player_account_ref(), city_id, good_id)
	if not bool(res.get("ok", false)):
		res["message"] = String(res.get("message", _translate_shipyard_err(String(res.get("error", "")), "立項興建工坊失敗")))
		return res
	refresh_port_tiers()
	_auto_enable_keeper_for_workshop(city_id, good_id)
	var proj: Dictionary = res.get("project", {}) as Dictionary
	var q: Dictionary = res.get("quote", {}) as Dictionary
	res["project_id"] = String(proj.get("project_id", ""))
	_log_player_action("build_workshop", city_id, good_id, int(q.get("cash_cost_raw", 0)))
	res["message"] = "已於%s立項興建「%s工坊」（預付規費 %s 兩，可直投建材）" % [
		node_name_zh(city_id),
		good_name_zh(good_id),
		format_money_raw(int(q.get("cash_cost_raw", 0)), HUD_SILVER_DECIMALS),
	]
	return res


func execute_supply_construction_site(
		city_id: String,
		site_id: String,
		from_fleet: bool,
		fleet_id: String = "") -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var pa_ref: Array = player_account_ref()
	var list_r: Dictionary = _world.list_player_construction_sites(pa_ref, city_id)
	if not bool(list_r.get("ok", false)):
		return list_r
	var target_site: Dictionary = {}
	for s_v in (list_r.get("sites", []) as Array):
		var sd: Dictionary = s_v
		if String(sd.get("project_id", "")) == site_id:
			target_site = sd
			break
	if target_site.is_empty():
		return {"ok": false, "error": "KeyError", "message": "找不到指定工地"}
	if String(target_site.get("status", "")) != Construction.STATUS_GATHERING_MATERIALS:
		return {"ok": false, "error": "ValueError", "message": "該工地建材已籌齊，正進行施工"}

	var wh: Warehouse = null
	var fl: Fleet.FleetInstance = null
	if from_fleet:
		fl = _world.fleet_registry().get_fleet(fleet_id) if not fleet_id.is_empty() else null
		if fl == null or fl.status != Fleet.STATUS_DOCKED or String(fl.current_port_id) != city_id:
			return {"ok": false, "error": "FleetNotDockedError", "message": "指定船隊未停泊於本港"}
		if fl.is_repairing(_world.current_tick()):
			return {"ok": false, "error": Fleet.ERR_REPAIR_IN_PROGRESS, "message": "船隊正在船塢維修中，暫不可投料"}
	else:
		wh = _world.get_player_warehouse(city_id, _player_id)
		if wh == null:
			return {"ok": false, "error": "KeyError", "message": "%s未設本號商棧" % node_name_zh(city_id)}

	var tot_sup: int = 0
	var done_mat: bool = false
	var parts: PackedStringArray = PackedStringArray()
	for mr_v in (target_site.get("materials", []) as Array):
		var mr: Dictionary = mr_v
		var gid: String = String(mr.get("good_id", ""))
		var short_q: int = int(mr.get("shortfall_raw", 0))
		if short_q <= 0:
			continue
		var avail_q: int = fl.cargo_hold.quantity_of(gid) if from_fleet else wh.quantity_of(gid)
		var want_q: int = mini(short_q, avail_q)
		if want_q <= 0:
			continue
		var src_kind: String = World.SUPPLY_SOURCE_FLEET if from_fleet else World.SUPPLY_SOURCE_WAREHOUSE
		var src_id: String = fleet_id if from_fleet else ""
		var r_s: Dictionary = _world.player_supply_construction_site_material(
			pa_ref, city_id, site_id, src_kind, src_id, gid, want_q
		)
		if not bool(r_s.get("ok", false)):
			if tot_sup > 0:
				break
			r_s["message"] = String(r_s.get("message", _translate_shipyard_err(String(r_s.get("error", "")), "工地投料失敗")))
			return r_s
		var sq: int = int(r_s.get("supplied_qty_raw", 0))
		tot_sup += sq
		parts.append("%s（%s）" % [good_name_zh(gid), format_qty_raw(sq, 0)])
		if bool(r_s.get("material_completed", false)):
			done_mat = true
			break

	if tot_sup <= 0:
		var empty_src: String = fleet_display_name(fl) if fl != null else ("%s商棧" % node_name_zh(city_id))
		return {"ok": false, "error": "InsufficientStockError", "message": "%s內暫無工地所缺建材" % empty_src}

	refresh_port_tiers()
	var src_lbl: String = fleet_display_name(fl) if fl != null else ("%s商棧" % node_name_zh(city_id))
	var msg: String = "已自 %s 免稅直投工地：%s" % [src_lbl, "、".join(parts)]
	if done_mat:
		msg += "（建材全數籌齊，正式動工）"
	return {
		"ok": true,
		"total_supplied_raw": tot_sup,
		"materials_complete": done_mat,
		"message": msg,
	}


func execute_set_player_workshop_capacity(city_id: String, good_id: String, ratio_pct: int) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var res: Dictionary = _world.player_set_workshop_capacity(player_account_ref(), city_id, good_id, ratio_pct)
	if not bool(res.get("ok", false)):
		res["message"] = String(res.get("message", _translate_shipyard_err(String(res.get("error", "")), "調整工坊產能失敗")))
		return res
	var g_zh: String = good_name_zh(good_id)
	if ratio_pct <= 0:
		res["message"] = "%s%s工坊群組已封存停工（0%%，地租照常計繳）" % [node_name_zh(city_id), g_zh]
	else:
		res["message"] = "%s%s工坊群組產能已調整為 %d%%" % [node_name_zh(city_id), g_zh, ratio_pct]
	return res


func execute_toggle_player_workshop_mothball(city_id: String, good_id: String, mothball: bool) -> Dictionary:
	return execute_set_player_workshop_capacity(city_id, good_id, 0 if mothball else 100)


# ── G38 W2A：自有工坊原地改建薄橋接 ──

func _translate_rebuild_err(err_code: String) -> String:
	match err_code:
		"rebuild_disabled":
			return "目前未開放工坊原地改建"
		"unknown_city":
			return "找不到指定港口"
		"invalid_owner_type":
			return "無效的業主帳戶"
		"workshop_not_found":
			return "找不到指定工坊"
		"not_owner":
			return "非本號所屬工坊"
		"no_warehouse":
			return "須先於本港設立商棧"
		"standing_tier_too_low":
			return "本商圈商引階位不足，暫無法改建"
		"same_output_good":
			return "目標特產與原工坊相同"
		"not_specialty_good":
			return "目標貨物非本港核准特產"
		"recipe_not_found":
			return "查無對應生產配方"
		"zone_disallowed":
			return "此地段受城規限制，無法改建為該類工坊"
		"insufficient_funds":
			return "本號庫銀不足"
		_:
			return _translate_shipyard_err(err_code, "工坊改建條件未符")


func preview_player_workshop_rebuild(city_id: String, old_workshop_id: String, target_good_id: String) -> Dictionary:
	if _world == null:
		return {
			"ok": false,
			"can_rebuild": false,
			"error": "RuntimeError",
			"error_zh": "世界尚未初始化",
			"message": "世界尚未初始化",
		}
	var q: Dictionary = _world.quote_workshop_rebuild(player_account_ref(), city_id, old_workshop_id, target_good_id)
	var out: Dictionary = q.duplicate(true)
	var city_zh: String = node_name_zh(city_id)
	var old_gid: String = String(q.get("old_output_good_id", ""))
	var old_g_zh: String = good_name_zh(old_gid) if not old_gid.is_empty() else ""
	var tgt_g_zh: String = good_name_zh(target_good_id) if not target_good_id.is_empty() else ""
	out["city_name_zh"] = _sanitize_no_slash_pipe(city_zh)
	out["old_good_name_zh"] = _sanitize_no_slash_pipe(old_g_zh)
	out["target_good_name_zh"] = _sanitize_no_slash_pipe(tgt_g_zh)

	var cash_raw: int = int(q.get("cash_cost_raw", 0))
	var bal_raw: int = int(q.get("balance_raw", 0))
	out["cash_cost_display"] = "%s 兩" % format_money_raw(cash_raw, HUD_SILVER_DECIMALS)
	out["balance_display"] = "%s 兩" % format_money_raw(bal_raw, HUD_SILVER_DECIMALS)

	var req_mats_list: Array = []
	var missing_mats_zh: Array = []
	var req_mats_v: Variant = q.get("required_materials", null)
	if req_mats_v is Dictionary:
		var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
		var qs: int = maxi(1, qty_scale())
		var mat_keys: Array = (req_mats_v as Dictionary).keys()
		mat_keys.sort()
		for mk_v in mat_keys:
			var mgid: String = String(mk_v)
			var req_raw: int = int((req_mats_v as Dictionary)[mk_v])
			if req_raw <= 0:
				continue
			var wh_raw: int = int(wh.quantity_of(mgid)) if wh != null else 0
			var req_units: int = (req_raw + qs - 1) / qs
			var wh_units: int = wh_raw / qs
			var short_raw: int = maxi(0, req_raw - wh_raw)
			var short_units: int = ((short_raw + qs - 1) / qs) if short_raw > 0 else 0
			var mg_zh: String = _sanitize_no_slash_pipe(good_name_zh(mgid))
			req_mats_list.append({
				"good_id": mgid,
				"good_name_zh": mg_zh,
				"req_raw": req_raw,
				"req_units": req_units,
				"wh_units": wh_units,
				"short_units": short_units,
			})
			if short_units > 0:
				missing_mats_zh.append("%s %d 件" % [mg_zh, short_units])
	out["required_materials_list"] = req_mats_list
	out["missing_materials_zh"] = missing_mats_zh

	var ok_b: bool = bool(out.get("ok", false))
	var can_b: bool = bool(out.get("can_rebuild", false))
	var err_code: String = String(out.get("error", ""))
	if ok_b and can_b:
		out["error_zh"] = ""
		out["message"] = "可於%s原地改建為「%s工坊」（預付規費 %s）" % [
			out["city_name_zh"],
			out["target_good_name_zh"],
			out["cash_cost_display"],
		]
	else:
		var err_zh: String = _sanitize_no_slash_pipe(_translate_rebuild_err(err_code))
		out["error_zh"] = err_zh
		out["message"] = err_zh
	return out


func execute_player_workshop_rebuild(city_id: String, old_workshop_id: String, target_good_id: String) -> Dictionary:
	if _world == null:
		return {
			"ok": false,
			"error": "RuntimeError",
			"error_zh": "世界尚未初始化",
			"message": "世界尚未初始化",
		}
	var res: Dictionary = _world.rebuild_workshop(player_account_ref(), city_id, old_workshop_id, target_good_id)
	if not bool(res.get("ok", false)):
		var err_zh: String = _sanitize_no_slash_pipe(_translate_rebuild_err(String(res.get("error", ""))))
		res["error_zh"] = err_zh
		res["message"] = err_zh
		return res
	refresh_port_tiers()
	_auto_enable_keeper_for_workshop(city_id, target_good_id)
	var cash_raw: int = int(res.get("cash_cost_raw", 0))
	res["cash_cost_display"] = "%s 兩" % format_money_raw(cash_raw, HUD_SILVER_DECIMALS)
	res["message"] = "已於%s將舊工坊原地改建為「%s工坊」（預付規費 %s，可直投建材）" % [
		_sanitize_no_slash_pipe(node_name_zh(city_id)),
		_sanitize_no_slash_pipe(good_name_zh(target_good_id)),
		res["cash_cost_display"],
	]
	return res


# ── G38 W2A：貨殖市佔 3 層迷霧視圖與代表稱號 ──

static func _sanitize_no_slash_pipe(raw: String) -> String:
	return raw.replace("/", " ").replace("／", " ").replace("|", " ").replace("｜", " ").strip_edges()


static func _seal_key_for_monopoly_tier(tier: String) -> String:
	match tier:
		"city":
			return "UI_Seal_Monopoly_City"
		"circle":
			return "UI_Seal_Monopoly_Circle"
		"world":
			return "UI_Seal_Monopoly_World"
		_:
			return ""


static func _monopoly_tier_rank(tier: String) -> int:
	match tier:
		"world":
			return 3
		"circle":
			return 2
		"city":
			return 1
		_:
			return 0


func _owner_display_name_zh(owner_key: String) -> String:
	if owner_key.is_empty():
		return ""
	var sep: int = owner_key.find(":")
	if sep <= 0 or sep >= owner_key.length() - 1:
		return "外港商號"
	var acct_t: String = owner_key.substr(0, sep)
	var ent_id: String = owner_key.substr(sep + 1)
	if acct_t == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and ent_id == _player_id:
		return _sanitize_no_slash_pipe(player_display_name())
	if acct_t == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
		return _sanitize_no_slash_pipe(trader_short_name(ent_id))
	if acct_t == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_LORD] or acct_t == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY] or acct_t == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]:
		return _sanitize_no_slash_pipe("%s公庫" % node_name_zh(ent_id))
	if acct_t == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV]:
		return _sanitize_no_slash_pipe(String(_gov_name_by_id.get(ent_id, "官府")))
	return "外港商號"


func _explored_port_ids_list() -> Array:
	var out: Array = []
	if _world == null:
		return out
	for cid_v in _world.list_city_ids():
		var cid: String = String(cid_v)
		if _visited_port_ids.has(cid):
			out.append(cid)
	out.sort()
	return out


func _circle_display_name_zh(circle_id: String) -> String:
	if TRADE_CIRCLE_NAMES_ZH.has(circle_id):
		return _sanitize_no_slash_pipe(String(TRADE_CIRCLE_NAMES_ZH[circle_id]))
	if _gov_name_by_id.has(circle_id):
		return _sanitize_no_slash_pipe(String(_gov_name_by_id[circle_id]))
	return "海貿圈"


static func _owner_share_bps_from_rec(rec: Dictionary, owner_key: String) -> int:
	if owner_key.is_empty():
		return 0
	var ranks_v: Variant = rec.get("rankings", null)
	if ranks_v is Array:
		for r_v in (ranks_v as Array):
			if r_v is Dictionary and String((r_v as Dictionary).get("owner_key", "")) == owner_key:
				return int((r_v as Dictionary).get("share_bps", 0))
	return 0


func _leader_display_from_rec(rec: Dictionary) -> String:
	if bool(rec.get("is_tied_top", false)):
		return "並列第一"
	var top_ok: String = String(rec.get("top_owner_key", ""))
	if top_ok.is_empty():
		return ""
	return _owner_display_name_zh(top_ok)


func player_representative_monopoly_title() -> Dictionary:
	var default_title: String = "行商字號"
	if _world == null:
		return {
			"has_title": false,
			"tier": "",
			"title_zh": default_title,
			"good_id": "",
			"good_name_zh": "",
			"scope_name_zh": "",
			"share_bps": 0,
			"seal_asset_key": "",
			"all_titles": [],
		}
	var owner_key: String = MarketShare.canonical_owner_key(player_account_ref())
	var summary: Dictionary = _world.get_merchant_title_summary(owner_key)
	var eng: Variant = _world.market_share_engine()
	if eng != null and eng is Object:
		var cfg_d: Dictionary = (eng as Object).call("config") as Dictionary
		var cfg_def: String = _sanitize_no_slash_pipe(String(cfg_d.get("default_merchant_title", "")))
		if not cfg_def.is_empty():
			default_title = cfg_def
	var raw_tier: String = String(summary.get("highest_tier", "none"))
	var tier: String = "" if (raw_tier.is_empty() or raw_tier == "none") else raw_tier
	var all_titles: Array = []
	for bucket_pair in [
		["world", summary.get("world_titles", [])],
		["circle", summary.get("circle_titles", [])],
		["city", summary.get("city_titles", [])],
	]:
		var lvl: String = String(bucket_pair[0])
		var arr_v: Variant = bucket_pair[1]
		if not (arr_v is Array):
			continue
		for item_v in (arr_v as Array):
			if not (item_v is Dictionary):
				continue
			var it: Dictionary = item_v as Dictionary
			var gid: String = String(it.get("good_id", ""))
			var scope_id: String = String(it.get("scope_id", ""))
			var scope_zh: String = "天下"
			if lvl == "circle":
				scope_zh = _circle_display_name_zh(String(it.get("circle_id", scope_id)))
			elif lvl == "city":
				scope_zh = _sanitize_no_slash_pipe(node_name_zh(String(it.get("city_id", scope_id))))
			all_titles.append({
				"tier": lvl,
				"title_zh": _sanitize_no_slash_pipe(String(it.get("title", ""))),
				"good_id": gid,
				"good_name_zh": _sanitize_no_slash_pipe(good_name_zh(gid)),
				"scope_id": scope_id,
				"scope_name_zh": scope_zh,
				"share_bps": int(it.get("share_bps", 0)),
				"seal_asset_key": _seal_key_for_monopoly_tier(lvl),
			})
	var has_title: bool = (not tier.is_empty()) and (not all_titles.is_empty())
	var disp_title: String = _sanitize_no_slash_pipe(String(summary.get("display_title", default_title)))
	if disp_title.is_empty():
		disp_title = default_title
	if not has_title:
		return {
			"has_title": false,
			"tier": "",
			"title_zh": default_title,
			"good_id": "",
			"good_name_zh": "",
			"scope_name_zh": "",
			"share_bps": 0,
			"seal_asset_key": "",
			"all_titles": [],
		}
	var top_item: Dictionary = all_titles[0] as Dictionary
	return {
		"has_title": true,
		"tier": tier,
		"title_zh": disp_title,
		"good_id": String(top_item["good_id"]),
		"good_name_zh": String(top_item["good_name_zh"]),
		"scope_name_zh": String(top_item["scope_name_zh"]),
		"share_bps": int(top_item["share_bps"]),
		"seal_asset_key": _seal_key_for_monopoly_tier(tier),
		"all_titles": all_titles,
	}


func _build_readonly_market_share_snapshot() -> Dictionary:
	var rules: Dictionary = _bundle.get("rules", {}) as Dictionary
	var ms_cfg_v: Variant = rules.get("market_share_titles", null)
	if not (ms_cfg_v is Dictionary):
		return {}
	var ms_good_tiers: Dictionary = {}
	var ms_good_names: Dictionary = {}
	for g_v in _active_goods_list:
		var gd: Dictionary = g_v as Dictionary
		var g_id: String = String(gd["good_id"])
		ms_good_tiers[g_id] = int(gd.get("tier", 1))
		ms_good_names[g_id] = String(gd.get("name_zh_tw", g_id))
	var wm: Dictionary = _bundle.get("world_map", {}) as Dictionary
	var ms_circle_ports: Dictionary = {}
	var ms_city_names: Dictionary = {}
	for c_ms_v in (wm.get("cities", []) as Array):
		if not (c_ms_v is Dictionary):
			continue
		var cd_ms: Dictionary = c_ms_v as Dictionary
		var c_id: String = String(cd_ms.get("city_id", ""))
		ms_city_names[c_id] = String(cd_ms.get("name_zh_tw", c_id))
		var cir_id: String = city_trade_circle_id(c_id)
		if not cir_id.is_empty():
			if not ms_circle_ports.has(cir_id):
				ms_circle_ports[cir_id] = []
			(ms_circle_ports[cir_id] as Array).append(c_id)
	var ms_circle_names: Dictionary = {}
	for g_ms_v in (wm.get("governments", []) as Array):
		if g_ms_v is Dictionary:
			var gv_ms: Dictionary = g_ms_v as Dictionary
			ms_circle_names[String(gv_ms.get("gov_id", ""))] = String(gv_ms.get("name_zh_tw", ""))
	var off_routes: Dictionary = _built.get("official_routes", {}) as Dictionary
	var tmp_eng: MarketShare = MarketShare.new(
		ms_cfg_v as Dictionary,
		ms_good_tiers,
		ms_good_names,
		_city_trade_circle_id,
		ms_circle_ports,
		ms_circle_names,
		ms_city_names,
		off_routes.keys()
	)
	tmp_eng.recompute(_world, int(_world.current_day()))
	return tmp_eng.snapshot()


func build_market_share_ui_data() -> Dictionary:
	var owner_key: String = MarketShare.canonical_owner_key(player_account_ref())
	if _world == null:
		return {
			"ok": false,
			"day": 0,
			"player_owner_key": owner_key,
			"representative_title": player_representative_monopoly_title(),
			"world_revealed": false,
			"explored_port_count": 0,
			"total_port_count": 0,
			"goods_rows": [],
			"has_any_player_production": false,
		}
	var snap: Dictionary = _world.get_market_share_snapshot()
	if int(snap.get("last_computed_day", -1)) < 0:
		var day0_snap: Dictionary = _build_readonly_market_share_snapshot()
		if not day0_snap.is_empty():
			snap = day0_snap
	var eng: Variant = _world.market_share_engine()
	var all_city_ids: Array = []
	for cid_v in _world.list_city_ids():
		all_city_ids.append(String(cid_v))
	all_city_ids.sort()
	# G40-P1: 開局即公開全圖產能基準市佔與領跑者，不再以「海圖未明」遮蔽。
	var explored_ports: Array = all_city_ids
	var explored_set: Dictionary = {}
	for ep_v in explored_ports:
		explored_set[String(ep_v)] = true
	var world_rev: bool = true
	if eng != null and eng is Object and (eng as Object).has_method("is_world_revealed"):
		world_rev = bool((eng as Object).call("is_world_revealed", explored_ports))

	var city_tables: Dictionary = snap.get("city_tables", {}) as Dictionary if (snap.get("city_tables", null) is Dictionary) else {}
	var circle_tables: Dictionary = snap.get("circle_tables", {}) as Dictionary if (snap.get("circle_tables", null) is Dictionary) else {}
	var world_tables: Dictionary = snap.get("world_tables", {}) as Dictionary if (snap.get("world_tables", null) is Dictionary) else {}

	var circle_ids_set: Dictionary = {}
	for cir_k in circle_tables.keys():
		circle_ids_set[String(cir_k)] = true
	for cid_c in all_city_ids:
		var cid_cir: String = city_trade_circle_id(cid_c)
		if not cid_cir.is_empty():
			circle_ids_set[cid_cir] = true
	var circle_ids_sorted: Array = circle_ids_set.keys()
	circle_ids_sorted.sort()
	var circle_revealed_map: Dictionary = {}
	for cir_id in circle_ids_sorted:
		var cir_rev: bool = true
		if eng != null and eng is Object and (eng as Object).has_method("is_circle_revealed"):
			cir_rev = bool((eng as Object).call("is_circle_revealed", explored_ports, cir_id))
		circle_revealed_map[cir_id] = cir_rev

	# 統計玩家目前在各城／各圈／各貨之實際在產工坊
	var player_ws_by_good: Dictionary = {}
	var player_ws_good_circles: Dictionary = {}
	var has_any_prod: bool = false
	for cid_s in all_city_ids:
		var sim: SingleCitySimulation = _world.get_city(cid_s)
		if sim == null:
			continue
		var cir_of_city: String = city_trade_circle_id(cid_s)
		for ws in sim.workshops():
			if bool(ws.is_mothballed) or int(ws.full_output_qty_raw) <= 0:
				continue
			if MarketShare.canonical_owner_key(ws.owner_account) != owner_key:
				continue
			has_any_prod = true
			var wg: String = String(ws.output_good_id)
			player_ws_by_good[wg] = true
			if not cir_of_city.is_empty():
				if not player_ws_good_circles.has(wg):
					player_ws_good_circles[wg] = {}
				(player_ws_good_circles[wg] as Dictionary)[cir_of_city] = true

	var rep_title: Dictionary = player_representative_monopoly_title()
	var best_title_by_good: Dictionary = {}
	for t_v in (rep_title.get("all_titles", []) as Array):
		if not (t_v is Dictionary):
			continue
		var td: Dictionary = t_v as Dictionary
		var t_gid: String = String(td.get("good_id", ""))
		var t_lvl: String = String(td.get("tier", ""))
		var prev_rank: int = _monopoly_tier_rank(String((best_title_by_good.get(t_gid, {}) as Dictionary).get("tier", "")))
		if _monopoly_tier_rank(t_lvl) > prev_rank:
			best_title_by_good[t_gid] = td

	var goods_rows: Array = []
	for g_v in _active_goods_list:
		var g_meta: Dictionary = g_v as Dictionary
		var gid: String = String(g_meta.get("good_id", ""))
		var g_zh: String = _sanitize_no_slash_pipe(String(g_meta.get("name_zh_tw", good_name_zh(gid))))

		var player_city_shares: Array = []
		for ep_c in explored_ports:
			var cid_e: String = String(ep_c)
			var c_map_v: Variant = city_tables.get(cid_e, null)
			if not (c_map_v is Dictionary):
				continue
			var c_rec_v: Variant = (c_map_v as Dictionary).get(gid, null)
			if not (c_rec_v is Dictionary):
				continue
			var c_rec: Dictionary = c_rec_v as Dictionary
			var p_c_bps: int = _owner_share_bps_from_rec(c_rec, owner_key)
			if p_c_bps <= 0:
				continue
			var c_zh: String = _sanitize_no_slash_pipe(node_name_zh(cid_e))
			var c_win: bool = (String(c_rec.get("winner_owner_key", "")) == owner_key)
			player_city_shares.append({
				"city_id": cid_e,
				"city_name_zh": c_zh,
				"share_bps": p_c_bps,
				"revealed": true,
				"is_winner": c_win,
				"is_tied_top": bool(c_rec.get("is_tied_top", false)),
				"leader_name_zh": _leader_display_from_rec(c_rec),
				"leader_share_bps": int(c_rec.get("top_share_bps", 0)),
				"title_zh": ("%s%s獨佔" % [c_zh, g_zh]) if c_win else "",
			})

		var player_circle_shares: Array = []
		var ws_cirs_for_g: Dictionary = player_ws_good_circles.get(gid, {}) as Dictionary if player_ws_good_circles.has(gid) else {}
		for cir_id in circle_ids_sorted:
			var cir_rev_b: bool = bool(circle_revealed_map.get(cir_id, false))
			var cir_zh: String = _circle_display_name_zh(cir_id)
			if not cir_rev_b:
				if ws_cirs_for_g.has(cir_id):
					player_circle_shares.append({
						"circle_id": cir_id,
						"circle_name_zh": cir_zh,
						"share_bps": 0,
						"revealed": false,
						"is_winner": false,
						"is_tied_top": false,
						"leader_name_zh": "",
						"leader_share_bps": 0,
						"title_zh": "",
					})
				continue
			var cir_map_v: Variant = circle_tables.get(cir_id, null)
			if not (cir_map_v is Dictionary):
				continue
			var cir_rec_v: Variant = (cir_map_v as Dictionary).get(gid, null)
			if not (cir_rec_v is Dictionary):
				continue
			var cir_rec: Dictionary = cir_rec_v as Dictionary
			var p_cir_bps: int = _owner_share_bps_from_rec(cir_rec, owner_key)
			if p_cir_bps <= 0:
				continue
			var cir_win: bool = (String(cir_rec.get("winner_owner_key", "")) == owner_key)
			var cir_short: String = cir_zh.substr(0, cir_zh.length() - 1) if (cir_zh.ends_with("圈") and cir_zh.length() > 1) else cir_zh
			player_circle_shares.append({
				"circle_id": cir_id,
				"circle_name_zh": cir_zh,
				"share_bps": p_cir_bps,
				"revealed": true,
				"is_winner": cir_win,
				"is_tied_top": bool(cir_rec.get("is_tied_top", false)),
				"leader_name_zh": _leader_display_from_rec(cir_rec),
				"leader_share_bps": int(cir_rec.get("top_share_bps", 0)),
				"title_zh": ("%s%s霸主" % [cir_short, g_zh]) if cir_win else "",
			})

		var p_world_bps: int = 0
		var w_leader_zh: String = ""
		var w_leader_bps: int = 0
		if world_rev and world_tables.has(gid) and (world_tables[gid] is Dictionary):
			var w_rec: Dictionary = world_tables[gid] as Dictionary
			p_world_bps = _owner_share_bps_from_rec(w_rec, owner_key)
			w_leader_zh = _leader_display_from_rec(w_rec)
			w_leader_bps = int(w_rec.get("top_share_bps", 0))

		var best_td: Dictionary = best_title_by_good.get(gid, {}) as Dictionary if best_title_by_good.has(gid) else {}
		var row_tier: String = String(best_td.get("tier", ""))
		var row_title_zh: String = String(best_td.get("title_zh", ""))
		var row_seal_key: String = _seal_key_for_monopoly_tier(row_tier)
		var has_share_row: bool = (
			p_world_bps > 0
			or (not player_city_shares.is_empty())
			or player_ws_by_good.has(gid)
		)
		if not has_share_row:
			for cs_v in player_circle_shares:
				if (cs_v is Dictionary) and int((cs_v as Dictionary).get("share_bps", 0)) > 0:
					has_share_row = true
					break
		if has_share_row:
			has_any_prod = true

		goods_rows.append({
			"good_id": gid,
			"good_name_zh": g_zh,
			"player_city_shares": player_city_shares,
			"player_circle_shares": player_circle_shares,
			"player_world_share_bps": p_world_bps,
			"highest_tier": row_tier,
			"highest_title_zh": row_title_zh,
			"seal_asset_key": row_seal_key,
			"has_any_share": has_share_row,
			"world_revealed": world_rev,
			"leader_name_zh": w_leader_zh,
			"leader_share_bps": w_leader_bps,
		})

	var day_out: int = int(snap.get("last_computed_day", -1))
	if day_out < 0:
		day_out = int(_world.current_day())
	return {
		"ok": true,
		"day": day_out,
		"player_owner_key": owner_key,
		"representative_title": rep_title,
		"world_revealed": world_rev,
		"explored_port_count": explored_ports.size(),
		"total_port_count": all_city_ids.size(),
		"goods_rows": goods_rows,
		"has_any_player_production": has_any_prod,
	}


func view_state_hints() -> Dictionary:
	return {
		"selected_fleet_id": _selected_fleet_id_hint,
		"focused_port_id": _focused_port_id_hint,
		"camera": _camera_save_state.duplicate(true),
	}


func _export_active_fleet_custom_names() -> Dictionary:
	var out: Dictionary = {}
	if _world == null:
		return out
	var reg: Fleet.FleetRegistry = _world.fleet_registry()
	for fid_v in _fleet_custom_names.keys():
		var fid: String = String(fid_v)
		if reg.get_fleet(fid) == null:
			continue
		var nm: String = String(_fleet_custom_names[fid_v]).strip_edges()
		if not nm.is_empty():
			out[fid] = nm
	return out


func ui_session_save_state(ui_view_state: Dictionary = {}) -> Dictionary:
	var sel_fid: String = String(ui_view_state.get("selected_fleet_id", _selected_fleet_id_hint))
	var foc_pid: String = String(ui_view_state.get("focused_port_id", _focused_port_id_hint))
	var cam_v: Variant = ui_view_state.get("camera", _camera_save_state)
	var cam_d: Dictionary = (cam_v as Dictionary).duplicate(true) if cam_v is Dictionary else {}
	return {
		"player_id": _player_id,
		"player_display_name": _player_display_name,
		"player_home_port_id": _player_home_port_id,
		"player_initial_fleet_id": _player_initial_fleet_id,
		"next_player_fleet_seq": maxi(_next_player_fleet_seq, _compute_min_next_player_fleet_seq()),
		"initial_ship_type_id": _initial_ship_type_id,
		"rival_count": _rival_count,
		"rival_starting_preset_id": _rival_starting_preset_id,
		"rival_aggression": _rival_aggression,
		"mirror_player_start": _mirror_player_start,
		"rival_difficulty_preset": _rival_difficulty_preset,
		"rival_trade_fleet_profile": _rival_trade_fleet_profile,
		"rival_industry_profile": _rival_industry_profile,
		"rival_politics_profile": _rival_politics_profile,
		"effective_seed": _effective_seed,
		"starting_silver_str": _starting_silver_str,
		"city_expansion_max_events": _city_expansion_max_events,
		"port_tier_ratchet": _port_tier_ratchet.duplicate(true),
		"price_history_by_city": _price_history_by_city.duplicate(true),
		"price_history_copied_by_city": _price_history_copied_by_city.duplicate(true),
		"last_price_history_day": _last_price_history_day,
		"sim_speed": _sim_speed,
		"accum_ms": _accum_ms,
		"selected_fleet_id": sel_fid,
		"focused_port_id": foc_pid,
		"camera": cam_d,
		"npc_trader_name_seed": _npc_trader_name_seed,
		"npc_trader_name_map": _npc_trader_name_map.duplicate(true),
		"fleet_custom_names": _export_active_fleet_custom_names(),
		"visited_port_ids": _visited_port_ids.keys(),
		"stage2_notice_state": _notice_save_state(),
		"founding_booklet_state": _founding_booklet_save_state(),
		"milestone_review_flags": _milestone_review_flags.duplicate(true),
	}


func prepare_session_save_snapshot(
		save_label: String = "",
		ui_view_state: Dictionary = {},
		saved_unix_sec: int = 0,
		save_kind: String = "manual",
		data_dir: String = "") -> Dictionary:
	if _world == null or _built.is_empty():
		return {"ok": false, "error": "尚無進行中的遊戲可存檔"}
	_ai_audit_logger.flush()
	var meta: Dictionary = {
		"save_label": save_label,
		"save_kind": save_kind,
		"saved_unix_sec": saved_unix_sec,
		"player_id": _player_id,
		"firm_name": _player_display_name,
		"home_port_id": _player_home_port_id,
		"seed": _effective_seed,
		"city_expansion_max_events": _city_expansion_max_events,
		"initial_fleet_id": _player_initial_fleet_id,
		"initial_ship_type_id": _initial_ship_type_id,
		"rival_count": _rival_count,
		"rival_starting_preset_id": _rival_starting_preset_id,
		"rival_aggression": _rival_aggression,
		"mirror_player_start": _mirror_player_start,
		"rival_difficulty_preset": _rival_difficulty_preset,
		"rival_trade_fleet_profile": _rival_trade_fleet_profile,
		"rival_industry_profile": _rival_industry_profile,
		"rival_politics_profile": _rival_politics_profile,
	}
	return WorldSave.prepare_world_save_snapshot(_built, meta, ui_session_save_state(ui_view_state), data_dir)


func export_session_save_dict(
		save_label: String = "",
		ui_view_state: Dictionary = {},
		saved_unix_sec: int = 0,
		save_kind: String = "manual",
		data_dir: String = "") -> Dictionary:
	var snap: Dictionary = prepare_session_save_snapshot(save_label, ui_view_state, saved_unix_sec, save_kind, data_dir)
	if not bool(snap.get("ok", false)):
		return snap
	return WorldSave.finalize_world_save_bundle(snap)


func load_session_from_save_dict(save_dict: Dictionary, data_dir: String = "") -> Dictionary:
	_last_error = ""
	var load_res: Dictionary = WorldSave.load_world_from_save_dict(save_dict, data_dir)
	if not bool(load_res.get("ok", false)):
		_last_error = String(load_res.get("error", "讀取存檔失敗"))
		return load_res

	var new_built: Dictionary = load_res["built"]
	var new_world: World = new_built["world"]
	var new_ledger: Ledger = new_built["ledger"]
	var hdr: Dictionary = load_res["header"]
	var ui_st: Dictionary = load_res.get("ui_session_state", {}) as Dictionary

	var p_id: String = String(ui_st.get("player_id", hdr.get("player_id", _defaults.get("player_id", "player_1"))))
	var p_idx: int = new_ledger.find_account(Ledger.AccountType.PLAYER, p_id)
	if p_idx < 0:
		_last_error = "存檔缺少玩家帳戶 %s" % p_id
		return {"ok": false, "error": _last_error}

	_built = new_built
	_world = new_world
	_ledger = new_ledger
	_bundle = _built["bundle"]
	_zone_scores = ((_built.get("city_expansion_config", {}) as Dictionary).get("housing_zone_scores", {}) as Dictionary)
	_player_id = p_id
	_player_display_name = String(ui_st.get("player_display_name", hdr.get("firm_name", _defaults.get("player_display_name", "大明海商"))))
	_player_home_port_id = String(ui_st.get("player_home_port_id", hdr.get("home_port_id", "hongkong")))
	_player_initial_fleet_id = String(ui_st.get("player_initial_fleet_id", hdr.get("initial_fleet_id", "player_fleet_1")))
	var min_fleet_seq: int = _compute_min_next_player_fleet_seq()
	if ui_st.has("next_player_fleet_seq") and ui_st["next_player_fleet_seq"] != null:
		_next_player_fleet_seq = maxi(min_fleet_seq, int(ui_st["next_player_fleet_seq"]))
	else:
		_next_player_fleet_seq = min_fleet_seq
	_initial_ship_type_id = String(ui_st.get("initial_ship_type_id", hdr.get("initial_ship_type_id", "fuchuan")))
	_rival_count = int(ui_st.get("rival_count", hdr.get("rival_count", _built.get("rival_count", 8))))
	_rival_starting_preset_id = String(ui_st.get("rival_starting_preset_id", hdr.get("rival_starting_preset_id", _built.get("rival_starting_preset_id", "humble"))))
	_rival_aggression = String(ui_st.get("rival_aggression", hdr.get("rival_aggression", _built.get("rival_aggression", "standard"))))
	_mirror_player_start = bool(ui_st.get("mirror_player_start", hdr.get("mirror_player_start", _built.get("mirror_player_start", false))))
	_rival_difficulty_preset = String(ui_st.get("rival_difficulty_preset", hdr.get("rival_difficulty_preset", _built.get("rival_difficulty_preset", "standard"))))
	_rival_trade_fleet_profile = String(ui_st.get("rival_trade_fleet_profile", hdr.get("rival_trade_fleet_profile", _built.get("rival_trade_fleet_profile", "standard"))))
	_rival_industry_profile = String(ui_st.get("rival_industry_profile", hdr.get("rival_industry_profile", _built.get("rival_industry_profile", "steady"))))
	_rival_politics_profile = String(ui_st.get("rival_politics_profile", hdr.get("rival_politics_profile", _built.get("rival_politics_profile", "pragmatic"))))
	_effective_seed = int(ui_st.get("effective_seed", hdr.get("seed", 42)))
	_starting_silver_str = String(ui_st.get("starting_silver_str", _defaults.get("starting_silver", "50000")))
	_city_expansion_max_events = int(ui_st.get("city_expansion_max_events", hdr.get("city_expansion_max_events", 500)))
	_player_account_idx = p_idx
	_player_account_ref = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]
	_trader_archetypes_by_id = (_built.get("trader_archetypes", {}) as Dictionary).duplicate()
	var saved_nseed: int = int(ui_st.get("npc_trader_name_seed", _effective_seed))
	var saved_nmap_v: Variant = ui_st.get("npc_trader_name_map", null)
	if saved_nmap_v is Dictionary and not (saved_nmap_v as Dictionary).is_empty():
		_npc_trader_name_seed = saved_nseed
		_npc_trader_name_map.clear()
		for k_v in (saved_nmap_v as Dictionary).keys():
			var k_s: String = String(k_v)
			var v_s: String = String((saved_nmap_v as Dictionary)[k_v]).strip_edges()
			if not k_s.is_empty() and not v_s.is_empty():
				_npc_trader_name_map[k_s] = v_s
		_assign_npc_trader_names(saved_nseed, true)
	else:
		_assign_npc_trader_names(saved_nseed, false)
	_index_metadata()

	_visited_port_ids.clear()
	_fleet_custom_names.clear()
	var saved_fcn_v: Variant = ui_st.get("fleet_custom_names", null)
	if saved_fcn_v is Dictionary:
		for f_k in (saved_fcn_v as Dictionary).keys():
			var fid_k: String = String(f_k).strip_edges()
			if fid_k.is_empty() or new_world.fleet_registry().get_fleet(fid_k) == null:
				continue
			var fn_v: String = String((saved_fcn_v as Dictionary)[f_k]).strip_edges()
			if not fn_v.is_empty():
				if fn_v.length() > FLEET_CUSTOM_NAME_MAX_CHARS:
					fn_v = fn_v.substr(0, FLEET_CUSTOM_NAME_MAX_CHARS)
				_fleet_custom_names[fid_k] = fn_v
	var saved_visited_v: Variant = ui_st.get("visited_port_ids", null)
	if saved_visited_v is Array:
		for vp_v in (saved_visited_v as Array):
			var vp_s: String = String(vp_v)
			if not vp_s.is_empty():
				_visited_port_ids[vp_s] = true
	_refresh_visited_ports()
	_port_pop_records.clear()
	_seed_initial_port_pop_records()
	_notice_restore_state(ui_st.get("stage2_notice_state", null))
	_init_founding_booklet_state(ui_st.get("founding_booklet_state", null))
	var mr_v: Variant = ui_st.get("milestone_review_flags", null)
	if mr_v is Dictionary:
		_milestone_review_flags = {"day_1800_shown": bool((mr_v as Dictionary).get("day_1800_shown", false))}
	else:
		_milestone_review_flags = {"day_1800_shown": false}
	evaluate_founding_booklet(true)

	_port_tier_ratchet = (ui_st.get("port_tier_ratchet", {}) as Dictionary).duplicate(true)
	_refresh_port_tiers()
	_price_history_by_city = (ui_st.get("price_history_by_city", {}) as Dictionary).duplicate(true)
	var copied_v: Variant = ui_st.get("price_history_copied_by_city", null)
	if copied_v is Dictionary:
		_price_history_copied_by_city = (copied_v as Dictionary).duplicate(true)
	else:
		_price_history_copied_by_city.clear()
		for cid_c in _world.list_city_ids():
			var cid_s: String = String(cid_c)
			if has_live_port_access(cid_s) and _price_history_by_city.has(cid_s):
				_price_history_copied_by_city[cid_s] = (_price_history_by_city[cid_s] as Dictionary).duplicate(true)
	_last_price_history_day = int(ui_st.get("last_price_history_day", _world.current_day()))
	_sim_speed = clampi(int(ui_st.get("sim_speed", 1)), 0, MAX_SIM_SPEED)
	_accum_ms = maxi(0, int(ui_st.get("accum_ms", 0)))
	_selected_fleet_id_hint = String(ui_st.get("selected_fleet_id", _player_initial_fleet_id))
	_focused_port_id_hint = String(ui_st.get("focused_port_id", _player_home_port_id))
	var cam_v: Variant = ui_st.get("camera", {})
	_camera_save_state = (cam_v as Dictionary).duplicate(true) if cam_v is Dictionary else {}
	_ai_audit_logger.attach_session(_resolve_ai_audit_enabled(), _world, _ledger, _build_ai_audit_meta(), _world.current_day() + 1)
	return {
		"ok": true,
		"header": hdr,
		"redlines": load_res["redlines"],
		"integrity_ok": bool(load_res.get("integrity_ok", true)),
		"integrity_warning_zh": String(load_res.get("integrity_warning_zh", "")),
		"ui_view_state": view_state_hints(),
	}


func load_session_from_json(json_text: String, data_dir: String = "") -> Dictionary:
	var pr: Dictionary = WorldSave.parse_save_json(json_text)
	if not bool(pr.get("ok", false)):
		_last_error = String(pr.get("error", ""))
		return pr
	return load_session_from_save_dict(pr["save_dict"] as Dictionary, data_dir)


# ================================================================ M7-1 造船塢、艦隊編組與港務工程

const MIN_REORG_SHIPS: int = 2
const SHIPYARD_TIER_SHORT_LABELS: Dictionary = {
	"small": "小型船塢",
	"medium": "中型船塢",
	"large": "大型船塢",
}
const SHIP_ROLE_LABELS: Dictionary = {
	"trade": "純商船",
	"armed_trade": "武裝商船",
	"warship": "純戰艦",
	"pirate_exclusive": "海盜專用",
}
const SHIP_ORDER_STATUS_LABELS: Dictionary = {
	Shipbuilding.STATUS_PENDING: "排隊待啟動",
	Shipbuilding.STATUS_GATHERING_MATERIALS: "掛單籌料中",
	Shipbuilding.STATUS_WAITING_SLIPWAY: "齊料候船台",
	Shipbuilding.STATUS_BUILDING: "船台建造中",
	Shipbuilding.STATUS_READY_FOR_PICKUP: "已竣工待領",
	Shipbuilding.STATUS_CLAIMED: "已領取",
	Shipbuilding.STATUS_CANCELLED: "已退單",
}
const PORT_PROJECT_STATUS_LABELS: Dictionary = {
	PortProjects.STATUS_AVAILABLE: "可捐資立項",
	PortProjects.STATUS_LOCKED_PREREQ: "前置條件未滿",
	PortProjects.STATUS_GATHERING_MATERIALS: "籌集建材中",
	PortProjects.STATUS_BUILDING: "工地施工中",
	PortProjects.STATUS_COMPLETED: "已竣工生效",
}


func _ports_for_shipyard_region(region_id: String) -> PackedStringArray:
	var names: Array = []
	if region_id.is_empty():
		return PackedStringArray(names)
	var wm: Dictionary = _bundle.get("world_map", {}) as Dictionary
	for c_v in (wm.get("cities", []) as Array):
		var c: Dictionary = c_v
		var regs: Array = c.get("shipyard_regions", []) as Array
		if regs.has(region_id):
			names.append(String(c.get("name_zh_tw", c.get("city_id", ""))))
	return PackedStringArray(names)


func _format_ship_ineligible_reason(st: Dictionary, rejection_reason: Variant, city_id: String) -> String:
	var rsn: String = String(rejection_reason) if rejection_reason != null else ""
	var orig_reg: String = String(st.get("origin_region", ""))
	if rsn == Shipbuilding.REASON_SHALLOW_FORBIDS_DEEP:
		var msg: String = "淺水港禁造深吃水船（疏浚航道後解鎖）"
		if String(st.get("ship_role", "")) == "warship" and _world != null and _world.shipbuilding_manager() != null:
			var fac: Dictionary = _world.shipbuilding_manager().facility_of(city_id)
			var reg_set: Dictionary = fac.get("shipyard_regions_set", {}) as Dictionary
			if not reg_set.has(orig_reg):
				var reg_ports: PackedStringArray = _ports_for_shipyard_region(orig_reg)
				if not reg_ports.is_empty():
					msg += "；另限%s船塢建造" % "、".join(reg_ports)
		return msg
	if rsn == Shipbuilding.REASON_WARSHIP_REGION or rsn == Shipbuilding.REASON_TRADE_REGION:
		var reg_ports2: PackedStringArray = _ports_for_shipyard_region(orig_reg)
		if not reg_ports2.is_empty():
			return "地域限制：僅限%s船塢建造" % "、".join(reg_ports2)
		return "地域限制：本港不具此船型建造資格"
	if rsn == Shipbuilding.REASON_NOT_BUILDABLE:
		return "此船型不可於官辦船塢建造"
	if not rsn.is_empty():
		return rsn
	return "目前不可建造"


func _compute_min_next_player_fleet_seq() -> int:
	var max_num: int = 0
	if _world != null:
		var reg: Fleet.FleetRegistry = _world.fleet_registry()
		for fid_v in reg.list_fleet_ids():
			var fid_s: String = String(fid_v)
			if fid_s.begins_with("player_fleet_"):
				var sfx: String = fid_s.substr(13)
				if sfx.is_valid_int():
					var n: int = int(sfx)
					if n > max_num:
						max_num = n
	if _player_initial_fleet_id.begins_with("player_fleet_"):
		var init_sfx: String = _player_initial_fleet_id.substr(13)
		if init_sfx.is_valid_int():
			max_num = maxi(max_num, int(init_sfx))
	return max_num + 1


func _next_player_fleet_id() -> String:
	if _world == null:
		var fb_seq: int = maxi(2, _next_player_fleet_seq)
		_next_player_fleet_seq = fb_seq + 1
		return "player_fleet_%d" % fb_seq
	var reg: Fleet.FleetRegistry = _world.fleet_registry()
	var seq: int = maxi(1, _next_player_fleet_seq)
	while reg.get_fleet("player_fleet_%d" % seq) != null:
		seq += 1
	_next_player_fleet_seq = seq + 1
	return "player_fleet_%d" % seq


func _translate_shipyard_err(err_code: String, fallback: String) -> String:
	match err_code:
		Shipbuilding.ERR_CAPACITY_FULL:
			return "本港船塢活躍訂單槽位已滿"
		Shipbuilding.ERR_ELIGIBILITY:
			return "本港不具此船型建造資格"
		Shipbuilding.ERR_CANCELLATION:
			return "訂單已進船台或非可退狀態，無法取消"
		Shipbuilding.ERR_INSUFFICIENT_FUNDS:
			return "本號庫銀不足"
		Shipbuilding.ERR_REPAIR_IN_PROGRESS:
			return "目標船隊正在船塢維修中"
		Shipbuilding.ERR_NOT_DOCKED, Shipbuilding.ERR_NOT_DOCKED_AT_PORT:
			return "目標船隊未停泊於本港"
		Shipbuilding.ERR_OWNERSHIP:
			return "非本號所屬訂單或船隊"
		Fleet.ERR_CARGO_CAPACITY:
			return "目標船隊貨艙容量不足"
		"ValueError":
			return "訂單狀態不符或編組參數無效，請重新整理船塢"
		"KeyError":
			return "找不到對應訂單、船隊或商號帳冊"
		"RuntimeError":
			return "船塢系統尚未就緒，請稍後再試"
		"PermissionError":
			return "無權執行此項船塢操作"
		_:
			return fallback if not fallback.is_empty() else err_code


func shipyard_tier_specs_summary() -> Dictionary:
	var tiers_out: Dictionary = {}
	if _world != null and _world.shipbuilding_manager() != null:
		var sb_cfg: Dictionary = _world.shipbuilding_manager().config()
		var tiers_src: Dictionary = sb_cfg.get("shipyard_tiers", {}) as Dictionary
		for tk in [Shipbuilding.TIER_SMALL, Shipbuilding.TIER_MEDIUM, Shipbuilding.TIER_LARGE]:
			var td: Dictionary = tiers_src.get(tk, {}) as Dictionary
			tiers_out[tk] = {
				"tier": tk,
				"label_zh": String(SHIPYARD_TIER_SHORT_LABELS.get(tk, tk)),
				"slipways": int(td.get("slipways", 1)),
				"max_active_orders": int(td.get("max_active_orders", 2)),
			}
	var rules: Dictionary = _bundle.get("rules", {}) as Dictionary
	var hl_rules: Dictionary = rules.get("harbor_lighterage", {}) as Dictionary
	var hl_extra: int = int(hl_rules.get("extra_stay_ticks", 8))
	var hl_fee_bf: Array = BigFrac.from_variant(hl_rules.get("fee_per_deep_cargo_capacity", "0.25"))
	if hl_fee_bf.is_empty():
		Int128Math.clear_error()
		hl_fee_bf = BigFrac.zero()
	return {
		"tiers": tiers_out,
		"lighterage_extra_hours": hl_extra,
		"lighterage_fee_text": "每格 %s 兩" % format_frac_decimal(hl_fee_bf, HUD_SILVER_DECIMALS),
	}


func build_shipyard_overview_data(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var sy_insp: Dictionary = _world.inspect_shipyard(city_id)
	if not bool(sy_insp.get("ok", false)):
		return {}
	var snap: Dictionary = sy_insp["snapshot"] as Dictionary
	var sy_tier: String = String(snap.get("tier", Shipbuilding.TIER_SMALL))
	var depth: String = city_harbor_depth(city_id)
	var is_deep: bool = (depth == HarborLighterage.DEPTH_DEEP)
	var free_slots: int = int(snap.get("free_order_slots", 0))
	var active_slots: int = int(snap.get("active_order_count", 0))
	var max_slots: int = int(snap.get("max_active_orders", 2))
	var slipways: int = int(snap.get("slipways", 1))
	var building_cnt: int = int(snap.get("building_count", 0))
	var cur_cash_raw: int = player_silver_raw()
	var tpd: int = ticks_per_day()
	var m_scale: int = money_scale()

	Int128Math.clear_error()
	var is_p_gov_sy: bool = false
	var gov_sy_disc_pct: int = 100
	if is_polity_governance_active():
		var pg_sy: RefCounted = _world.polity_governance()
		var sy_terms: Dictionary = pg_sy.call("governor_shipyard_terms", city_id, player_account_ref()) as Dictionary
		is_p_gov_sy = bool(sy_terms.get("is_governor_priority", false))
		if is_p_gov_sy:
			var sy_mult_bf: Array = sy_terms.get("cash_fee_multiplier", BigFrac.one()) as Array
			gov_sy_disc_pct = BigFrac.floor_int(BigFrac.mul(sy_mult_bf, BigFrac.from_int(100)))
	var mkt_pre: Market = sim.market()
	var catalog_rows: Array = []
	for st_v in (_bundle.get("ship_types", []) as Array):
		var st: Dictionary = st_v
		if not bool(st.get("buildable", false)):
			continue
		var stid: String = String(st.get("ship_type_id", ""))
		var q_res: Dictionary = _world.quote_shipbuilding_order(city_id, stid, player_account_ref())
		var q: Dictionary = q_res.get("quote", {}) as Dictionary if bool(q_res.get("ok", false)) else {}
		var elig: bool = bool(q.get("eligible", false))
		var prepaid_raw: int = int(q.get("prepaid_price_raw", 0))
		var total_days: int = int(q.get("total_build_days", int(st.get("build_days", 0))))
		var can_afford: bool = cur_cash_raw >= prepaid_raw
		var role_chk: String = String(st.get("ship_role", "trade"))
		var warship_pg_ok: bool = true
		var warship_pg_rsn: String = ""
		if role_chk == "warship" and is_polity_governance_active():
			var pg_ws: RefCounted = _world.polity_governance()
			var gate_ws: Dictionary = pg_ws.call("can_commission_warship", city_id, player_account_ref()) as Dictionary
			if not bool(gate_ws.get("ok", false)):
				warship_pg_ok = false
				var req_t_ws: int = int((pg_ws.call("config") as Dictionary).get("min_tier_for_warship", 2))
				warship_pg_rsn = "訂造專屬戰艦須於「%s」達%s以上" % [
					city_trade_circle_name_zh(city_id),
					STANDING_TIER_NAMES_ZH[clampi(req_t_ws, 0, STANDING_TIER_NAMES_ZH.size() - 1)],
				]
		var can_order: bool = elig and warship_pg_ok and free_slots > 0 and can_afford
		var block_reason: String = ""
		if not elig:
			block_reason = _format_ship_ineligible_reason(st, q.get("rejection_reason", null), city_id)
		elif not warship_pg_ok:
			block_reason = warship_pg_rsn
		elif free_slots <= 0:
			block_reason = "本港訂單槽位已滿（%d 座，限 %d），擴建船塢或待竣工後再試" % [active_slots, max_slots]
		elif not can_afford:
			block_reason = "庫銀不足，訂造須預付 %s 兩" % format_money_raw(prepaid_raw, HUD_SILVER_DECIMALS)

		var mat_list: Array = []
		var mat_parts: PackedStringArray = PackedStringArray()
		var shortage_parts: PackedStringArray = PackedStringArray()
		var local_wh_pre: Warehouse = _world.get_player_warehouse(city_id, _player_id)
		for mp_v in (q.get("physical_materials", []) as Array):
			var mp: Array = mp_v
			var gid: String = String(mp[0])
			var q_raw: int = int(mp[1])
			var gname: String = good_name_zh(gid)
			var qtxt: String = format_qty_raw(q_raw, 0)
			var mkt_stock_raw: int = mkt_pre.max_buyable_quantity(gid) if mkt_pre != null else 0
			var wh_stock_raw: int = local_wh_pre.quantity_of(gid) if local_wh_pre != null else 0
			var short_raw: int = maxi(0, q_raw - mkt_stock_raw)
			mat_list.append({
				"good_id": gid,
				"name_zh": gname,
				"qty_raw": q_raw,
				"qty_text": qtxt,
				"market_stock_raw": mkt_stock_raw,
				"warehouse_stock_raw": wh_stock_raw,
				"shortage_raw": short_raw,
				"shortage_text": format_qty_raw(short_raw, 0),
			})
			mat_parts.append("%s（%s）" % [gname, qtxt])
			if short_raw > 0:
				shortage_parts.append("%s缺 %s 件" % [gname, format_qty_raw(short_raw, 0)])
		var has_shortage: bool = not shortage_parts.is_empty()
		var shortage_warn_txt: String = ("本港缺料：%s，下單後將先待料" % "、".join(shortage_parts)) if has_shortage else ""
		var ordnance_raw: int = int(q.get("estimated_ordnance_outsource_cost_raw", 0))
		if ordnance_raw > 0:
			mat_parts.append("軍械外包 %s 兩" % format_money_raw(ordnance_raw, HUD_SILVER_DECIMALS))

		var cap_bf: Array = BigFrac.from_variant(st.get("cargo_capacity", "0"))
		var spd_tick_bf: Array = BigFrac.from_variant(st.get("speed_cells_per_tick", "0"))
		var spd_day_bf: Array = BigFrac.mul(spd_tick_bf, BigFrac.from_int(tpd))
		var hull_bf: Array = BigFrac.from_variant(st.get("max_hull", "0"))
		var draft_c: String = String(st.get("draft_class", "deep"))
		var role_id: String = String(st.get("ship_role", "trade"))

		catalog_rows.append({
			"ship_type_id": stid,
			"name_zh": strip_ship_name_parens(String(st.get("name_zh_tw", stid))),
			"name_zh_full": String(st.get("name_zh_tw", stid)),
			"ship_role": role_id,
			"role_zh": String(SHIP_ROLE_LABELS.get(role_id, "商船")),
			"draft_class": draft_c,
			"draft_zh": "深吃水" if draft_c == Fleet.DRAFT_DEEP else "淺吃水",
			"cargo_cap_text": format_frac_decimal(cap_bf, 0),
			"speed_text": "日航 %s 格" % _format_trimmed_big_frac(spd_day_bf, 1),
			"min_crew": int(st.get("min_crew", 0)),
			"max_crew": int(st.get("max_crew", 0)),
			"cannons": int(st.get("cannons", 0)),
			"max_hull_text": format_frac_decimal(hull_bf, 0),
			"total_build_days": total_days,
			"prepaid_price_raw": prepaid_raw,
			"prepaid_price_text": "%s 兩" % format_money_raw(prepaid_raw, HUD_SILVER_DECIMALS),
			"is_governor_discount": is_p_gov_sy,
			"governor_shipyard_discount_pct": gov_sy_disc_pct,
			"can_afford": can_afford,
			"eligible": elig,
			"can_order": can_order,
			"block_reason": block_reason,
			"materials": mat_list,
			"materials_summary": "、".join(mat_parts) if not mat_parts.is_empty() else "無實體建材",
			"has_shortage": has_shortage,
			"shortage_warning_text": shortage_warn_txt,
		})

	var mkt: Market = sim.market()
	var bo_book: BuyOrders = sim.buy_order_book()
	var cur_tick_sy: int = _world.current_tick()
	var local_wh_sy: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var docked_ok_fleets_sy: Array = []
	for fl_v_sy in docked_player_fleets_at(city_id):
		var fl_sy: Fleet.FleetInstance = fl_v_sy
		if not fl_sy.is_repairing(cur_tick_sy):
			docked_ok_fleets_sy.append(fl_sy)
	var player_orders: Array = []
	var other_orders_cnt: int = 0
	for o_v in _world.list_shipbuilding_orders(city_id, null, null):
		var o: Dictionary = o_v
		var st_s: String = String(o.get("status", ""))
		var buyer: Array = o.get("buyer_account", []) as Array
		if not _is_player_owner_acct(buyer):
			if Shipbuilding.ACTIVE_SLOT_STATUSES.find(st_s) >= 0:
				other_orders_cnt += 1
			continue
		if Shipbuilding.OPEN_ORDER_STATUSES.find(st_s) < 0:
			continue
		var req_map: Dictionary = o.get("physical_required_raw", {}) as Dictionary
		var rec_map: Dictionary = o.get("physical_received_raw", {}) as Dictionary
		var bo_ids: Dictionary = o.get("buy_order_ids_by_good", {}) as Dictionary
		var mat_keys: Array = req_map.keys()
		mat_keys.sort()
		var mat_rows: Array = []
		var tot_req_raw: int = 0
		var tot_rec_raw: int = 0
		var can_supply_local_o: bool = false
		for gid_v in mat_keys:
			var gid: String = String(gid_v)
			var rq: int = int(req_map[gid])
			var rc: int = int(rec_map.get(gid, 0))
			var rem_q: int = maxi(0, rq - rc)
			tot_req_raw += rq
			tot_rec_raw += rc
			var bo_id_str: String = ""
			var bo_px_txt: String = "—"
			var bo_rem_raw: int = 0
			if bo_ids.has(gid):
				var bo_id: String = String(bo_ids[gid])
				if bo_book != null and bo_book.has_order(bo_id):
					var bo: Dictionary = bo_book.get_order(bo_id)
					bo_id_str = bo_id
					bo_rem_raw = int(bo.get("remaining_qty_raw", 0))
					var eff_bf: Array = BuyOrders.effective_buy_order_unit_price(bo, mkt)
					if not eff_bf.is_empty():
						bo_px_txt = "%s 兩" % format_frac_decimal(eff_bf, HUD_SILVER_DECIMALS)
			var local_fl_q: int = 0
			for fl_sy_v in docked_ok_fleets_sy:
				var fl_sy2: Fleet.FleetInstance = fl_sy_v
				local_fl_q += fl_sy2.cargo_hold.quantity_of(gid)
			var local_wh_q: int = local_wh_sy.quantity_of(gid) if local_wh_sy != null else 0
			var local_avail_q: int = local_fl_q + local_wh_q
			if st_s == Shipbuilding.STATUS_GATHERING_MATERIALS and rem_q > 0 and bo_rem_raw > 0 and local_avail_q > 0:
				can_supply_local_o = true
			var sp_ports: PackedStringArray = _specialty_ports_for_good(gid, city_id)
			var bp_val: int = (rc * BASIS_POINTS_DEN) / rq if rq > 0 else BASIS_POINTS_DEN
			mat_rows.append({
				"good_id": gid,
				"name_zh": good_name_zh(gid),
				"required_raw": rq,
				"received_raw": rc,
				"remaining_raw": rem_q,
				"required_text": format_qty_raw(rq, 0),
				"received_text": format_qty_raw(rc, 0),
				"ratio_bp": bp_val,
				"buy_order_id": bo_id_str,
				"buy_order_price_text": bo_px_txt,
				"specialty_ports_text": "、".join(sp_ports),
				"local_fleet_qty_raw": local_fl_q,
				"local_warehouse_qty_raw": local_wh_q,
				"local_available_qty_raw": local_avail_q,
				"local_available_text": format_qty_raw(local_avail_q, 0),
			})
		var prepaid_o_raw: int = int(o.get("prepaid_price_raw", 0))
		var spent_o_raw: int = int(o.get("spent_material_cost_raw", 0))
		var refund_o_raw: int = maxi(0, prepaid_o_raw - spent_o_raw)
		var can_cancel: bool = Shipbuilding.CANCELLABLE_STATUSES.find(st_s) >= 0
		var cancel_block_reason: String = ""
		if st_s == Shipbuilding.STATUS_BUILDING:
			cancel_block_reason = "已登船台開工建造，依規定不可撤單"
		elif st_s == Shipbuilding.STATUS_READY_FOR_PICKUP:
			cancel_block_reason = "新船已竣工待領"
		var tot_days_o: int = maxi(1, int(o.get("total_build_days", 1)))
		var rem_days_o: int = maxi(0, int(o.get("remaining_build_days", 0)))
		var bld_bp: int = ((tot_days_o - rem_days_o) * BASIS_POINTS_DEN) / tot_days_o if st_s == Shipbuilding.STATUS_BUILDING else (BASIS_POINTS_DEN if st_s == Shipbuilding.STATUS_READY_FOR_PICKUP else 0)

		player_orders.append({
			"order_id": String(o.get("order_id", "")),
			"ship_type_id": String(o.get("ship_type_id", "")),
			"ship_type_name_zh": ship_name_zh(String(o.get("ship_type_id", ""))),
			"status": st_s,
			"status_label": String(SHIP_ORDER_STATUS_LABELS.get(st_s, st_s)),
			"total_build_days": tot_days_o,
			"remaining_build_days": rem_days_o,
			"build_progress_bp": bld_bp,
			"prepaid_price_raw": prepaid_o_raw,
			"prepaid_price_text": "%s 兩" % format_money_raw(prepaid_o_raw, HUD_SILVER_DECIMALS),
			"spent_material_cost_raw": spent_o_raw,
			"spent_material_cost_text": "%s 兩" % format_money_raw(spent_o_raw, HUD_SILVER_DECIMALS),
			"refund_est_raw": refund_o_raw,
			"refund_est_text": "%s 兩" % format_money_raw(refund_o_raw, HUD_SILVER_DECIMALS),
			"has_escalated": bool(o.get("has_escalated_buy_order", false)),
			"can_cancel": can_cancel,
			"cancel_block_reason": cancel_block_reason,
			"can_claim": st_s == Shipbuilding.STATUS_READY_FOR_PICKUP,
			"can_supply_local": can_supply_local_o,
			"material_rows": mat_rows,
			"total_mat_bp": (tot_rec_raw * BASIS_POINTS_DEN) / tot_req_raw if tot_req_raw > 0 else BASIS_POINTS_DEN,
		})

	var cur_tick: int = _world.current_tick()
	var claim_targets: Array = []
	for fl_v in docked_player_fleets_at(city_id):
		var fl: Fleet.FleetInstance = fl_v
		if fl.is_repairing(cur_tick):
			continue
		claim_targets.append({
			"fleet_id": fl.fleet_id,
			"display_name": fleet_display_name(fl),
			"ship_count": fl.ships.size(),
		})
	Int128Math.clear_error()

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"harbor_depth": depth,
		"depth_label": "深水良港" if is_deep else "淺水泊港",
		"shipyard_tier": sy_tier,
		"shipyard_tier_zh": String(SHIPYARD_TIER_SHORT_LABELS.get(sy_tier, "小型船塢")),
		"slipways": slipways,
		"building_count": building_cnt,
		"max_active_orders": max_slots,
		"active_order_count": active_slots,
		"free_order_slots": free_slots,
		"other_active_orders_count": other_orders_cnt,
		"player_silver_raw": cur_cash_raw,
		"player_silver_text": "%s 兩" % format_money_raw(cur_cash_raw, HUD_SILVER_DECIMALS),
		"money_scale": m_scale,
		"is_player_governor": is_p_gov_sy,
		"governor_shipyard_discount_pct": gov_sy_disc_pct,
		"governor_shipyard_badge_text": ("本號現任本港%s：工料費 %d 折、船台優先插隊" % [city_governor_title_zh(city_id), gov_sy_disc_pct]) if is_p_gov_sy else "",
		"catalog_rows": catalog_rows,
		"player_orders": player_orders,
		"claim_target_fleets": claim_targets,
	}


func execute_shipyard_order_ship(city_id: String, ship_type_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var st_meta: Dictionary = _ships_meta_by_id.get(ship_type_id, {}) as Dictionary
	if String(st_meta.get("ship_role", "trade")) == "warship" and is_polity_governance_active():
		var pg_ws: RefCounted = _world.polity_governance()
		var gate_ws: Dictionary = pg_ws.call("can_commission_warship", city_id, player_account_ref()) as Dictionary
		if not bool(gate_ws.get("ok", false)):
			var req_t_ws: int = int((pg_ws.call("config") as Dictionary).get("min_tier_for_warship", 2))
			return {
				"ok": false,
				"error": "PolityStandingError",
				"message": "訂造專屬戰艦須於「%s」達%s以上" % [
					city_trade_circle_name_zh(city_id),
					STANDING_TIER_NAMES_ZH[clampi(req_t_ws, 0, STANDING_TIER_NAMES_ZH.size() - 1)],
				],
			}
	var pre_q: Dictionary = _world.quote_shipbuilding_order(city_id, ship_type_id, player_account_ref())
	var pre_cost: int = int((pre_q.get("quote", {}) as Dictionary).get("prepaid_price_raw", 0)) if bool(pre_q.get("ok", false)) else 0
	if pre_cost > player_silver_raw():
		return {
			"ok": false,
			"error": Shipbuilding.ERR_INSUFFICIENT_FUNDS,
			"message": "庫銀不足，訂造須預付 %s 兩" % format_money_raw(pre_cost, HUD_SILVER_DECIMALS),
		}
	var res: Dictionary = _world.player_order_ship(player_account_ref(), city_id, ship_type_id, null)
	if not bool(res.get("ok", false)):
		var err_c: String = String(res.get("error", ""))
		res["message"] = String(res.get("message", _translate_shipyard_err(err_c, "下單訂造失敗")))
		return res
	var oid: String = String((res.get("order", {}) as Dictionary).get("order_id", ""))
	res["order_id"] = oid
	_log_player_action("order_ship", city_id, ship_type_id, pre_cost)
	res["message"] = "已於%s下單訂造「%s」（預付 %s 兩）" % [
		node_name_zh(city_id),
		ship_name_zh(ship_type_id),
		format_money_raw(pre_cost, HUD_SILVER_DECIMALS),
	]
	return res


func execute_shipyard_cancel_order(order_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var res: Dictionary = _world.player_cancel_shipbuilding_order(player_account_ref(), order_id)
	if not bool(res.get("ok", false)):
		var err_c: String = String(res.get("error", ""))
		res["message"] = String(res.get("message", _translate_shipyard_err(err_c, "取消造船訂單失敗")))
		return res
	var rcpt: Dictionary = res.get("receipt", {}) as Dictionary
	var ref_raw: int = int(rcpt.get("refund_amount_raw", 0))
	var sunk_raw: int = int(rcpt.get("sunk_loss_amount_raw", 0))
	if sunk_raw > 0:
		res["message"] = "已取消訂單 %s，退還訂金 %s 兩（扣除已購料損 %s 兩）" % [
			order_id,
			format_money_raw(ref_raw, HUD_SILVER_DECIMALS),
			format_money_raw(sunk_raw, HUD_SILVER_DECIMALS),
		]
	else:
		res["message"] = "已取消訂單 %s，全額退還訂金 %s 兩" % [order_id, format_money_raw(ref_raw, HUD_SILVER_DECIMALS)]
	return res


func execute_shipyard_claim_order(order_id: String, target_fleet_id: Variant = null) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var use_target: Variant = null
	var use_new_fid: Variant = null
	if target_fleet_id != null:
		var tfid_s: String = String(target_fleet_id).strip_edges()
		if tfid_s.is_empty():
			return {"ok": false, "error": "NoTargetFleet", "message": "目前無停泊本港且非維修中的船隊可供併入"}
		use_target = tfid_s
	else:
		use_new_fid = _next_player_fleet_id()
	var res: Dictionary = _world.player_claim_shipbuilding_order(
		player_account_ref(), order_id, use_target, use_new_fid
	)
	if not bool(res.get("ok", false)):
		var err_c: String = String(res.get("error", ""))
		res["message"] = String(res.get("message", _translate_shipyard_err(err_c, "領取新船失敗（請確認船隊停泊本港且未在維修中）")))
		return res
	var rcpt: Dictionary = res.get("receipt", {}) as Dictionary
	var assigned_fid: String = String(rcpt.get("fleet_id", ""))
	var st_id: String = String(rcpt.get("ship_type_id", ""))
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(assigned_fid)
	var f_name: String = fleet_display_name(fl) if fl != null else assigned_fid
	res["fleet_id"] = assigned_fid
	if bool(rcpt.get("created_new_fleet", false)):
		res["message"] = "新船「%s」已竣工下水，獨立編組為 %s" % [ship_name_zh(st_id), f_name]
	else:
		res["message"] = "新船「%s」已竣工領取，併入 %s" % [ship_name_zh(st_id), f_name]
	return res


func _specialty_ports_for_good(good_id: String, exclude_city_id: String = "") -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	if good_id.is_empty():
		return out
	var cands: Array = []
	for cid_v in _city_specialty_ids.keys():
		var cid: String = String(cid_v)
		if cid == exclude_city_id:
			continue
		var sp_arr: Array = _city_specialty_ids[cid] as Array
		if not sp_arr.has(good_id):
			continue
		var dist_i: int = 999999
		if _world != null and not exclude_city_id.is_empty():
			var rt: Dictionary = _world.sea_chart().shortest_route(exclude_city_id, cid)
			if not rt.is_empty() and rt.has("total_distance"):
				var di_v: Variant = rt.get("total_distance")
				if di_v is PackedInt64Array and IntFrac.is_valid(di_v as PackedInt64Array):
					dist_i = IntFrac.floor_int(di_v as PackedInt64Array)
		var intel_snap: Dictionary = _get_best_broker_intel_snapshot(cid)
		var freshness: String = ""
		if bool(intel_snap.get("is_live", false)):
			freshness = "即時"
		elif bool(intel_snap.get("has_snap", false)) and int(intel_snap.get("obs_tick", 0)) > 0:
			freshness = "%d日前" % int(intel_snap.get("age_days", 0))
		var label_s: String = node_name_zh(cid)
		if not freshness.is_empty():
			label_s += "（%s）" % freshness
		cands.append({"dist": dist_i, "cid": cid, "label": label_s})
	cands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["dist"]) != int(b["dist"]):
			return int(a["dist"]) < int(b["dist"])
		return String(a["cid"]) < String(b["cid"])
	)
	for c_item in cands:
		out.append(String((c_item as Dictionary)["label"]))
	return out


func execute_shipyard_supply_order_materials(city_id: String, order_id: String) -> Dictionary:
	if _world == null or city_id.is_empty() or order_id.is_empty():
		return {"ok": false, "error": "ValueError", "message": "無效交料參數"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "error": "KeyError", "message": "找不到指定港口"}
	var mkt: Market = sim.market()
	var bo_book: BuyOrders = sim.buy_order_book()
	if mkt == null or bo_book == null:
		return {"ok": false, "error": "RuntimeError", "message": "本港市場尚未初始化"}

	var target_order: Dictionary = {}
	for o_v in _world.list_shipbuilding_orders(city_id, null, null):
		var od: Dictionary = o_v
		if String(od.get("order_id", "")) == order_id:
			target_order = od
			break
	if target_order.is_empty():
		return {"ok": false, "error": "KeyError", "message": "找不到指定造船訂單"}
	if not _is_player_owner_acct(target_order.get("buyer_account", []) as Array):
		return {"ok": false, "error": "ValueError", "message": "僅可為本號造船訂單交料"}
	if String(target_order.get("status", "")) != Shipbuilding.STATUS_GATHERING_MATERIALS:
		return {"ok": false, "error": "ValueError", "message": "該訂單非備料中狀態"}

	var cur_tick: int = _world.current_tick()
	var round_idx: int = _world.active_round_index()
	var req_map: Dictionary = target_order.get("physical_required_raw", {}) as Dictionary
	var rec_map: Dictionary = target_order.get("physical_received_raw", {}) as Dictionary
	var bo_ids: Dictionary = target_order.get("buy_order_ids_by_good", {}) as Dictionary
	var mat_keys: Array = req_map.keys()
	mat_keys.sort()

	var docked_fleets: Array = []
	for fl_v in docked_player_fleets_at(city_id):
		var fl: Fleet.FleetInstance = fl_v
		if not fl.is_repairing(cur_tick):
			docked_fleets.append(fl)
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var pa_ref: Array = player_account_ref()
	var seller_idx: int = mkt.ledger.find_account(Ledger.AccountType.PLAYER, _player_id)

	var total_delivered_raw: int = 0
	var total_proceeds_raw: int = 0
	var delivered_parts: PackedStringArray = PackedStringArray()

	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		var rem_need: int = maxi(0, int(req_map[gid]) - int(rec_map.get(gid, 0)))
		if rem_need <= 0 or not bo_ids.has(gid):
			continue
		var bo_id: String = String(bo_ids[gid])
		if not bo_book.has_order(bo_id):
			continue
		var bo_info: Dictionary = bo_book.get_order(bo_id)
		var bo_rem: int = int(bo_info.get("remaining_qty_raw", 0))
		var left_raw: int = mini(rem_need, bo_rem)
		if left_raw <= 0:
			continue
		var delivered_good_raw: int = 0

		# 1. 優先由停泊本港且未維修中之我方船艙交貨（直接走模擬核心原子交貨流程）
		for fl_v2 in docked_fleets:
			if left_raw <= 0:
				break
			var fl2: Fleet.FleetInstance = fl_v2
			var avail_fl: int = fl2.cargo_hold.quantity_of(gid)
			var send_q: int = mini(left_raw, avail_fl)
			if send_q <= 0:
				continue
			var st_before_bo: int = _player_standing_pts_for_city(city_id)
			Int128Math.clear_error()
			var d_res: Dictionary = sim.deliver_fleet_to_buy_order(fl2, bo_id, send_q, round_idx)
			if not bool(d_res.get("ok", false)):
				Int128Math.take_error()
				continue
			_log_player_trade_from_bo_res(city_id, gid, "urgent_order", d_res, st_before_bo)
			var q_d: Dictionary = d_res.get("quote", {}) as Dictionary
			var actual_q: int = int(q_d.get("qty_raw", send_q))
			var gross_r: int = int(q_d.get("gross_amount_raw", 0))
			var tax_r: int = int(q_d.get("city_tax_raw", 0)) + int(q_d.get("gov_tax_raw", 0))
			delivered_good_raw += actual_q
			total_delivered_raw += actual_q
			total_proceeds_raw += (gross_r - tax_r)
			left_raw -= actual_q

		# 2. 餘缺由本港本號商棧現貨賣入同一張船塢收購單（嚴守金錢、貨物與會計 0 raw 守恆）
		if left_raw > 0 and wh != null and seller_idx >= 0 and bo_book.has_order(bo_id):
			var avail_wh: int = wh.quantity_of(gid)
			var wh_q: int = mini(left_raw, avail_wh)
			if wh_q > 0:
				var cur_bo: Dictionary = bo_book.get_order(bo_id)
				var buyer_ref: Array = cur_bo.get("owner_account", []) as Array
				var buyer_type: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(buyer_ref[0])) if buyer_ref.size() == 2 else -1
				var buyer_idx: int = mkt.ledger.find_account(buyer_type, String(buyer_ref[1])) if buyer_type >= 0 else -1
				if buyer_idx >= 0 and not (buyer_ref[0] == pa_ref[0] and buyer_ref[1] == pa_ref[1]):
					Int128Math.clear_error()
					var quote_w: Dictionary = bo_book.quote_delivery(bo_id, wh_q, mkt, pa_ref)
					if not quote_w.is_empty() and Int128Math.last_error == "":
						var gross_w: int = int(quote_w.get("gross_amount_raw", 0))
						var city_tax_w: int = int(quote_w.get("city_tax_raw", 0))
						var gov_tax_w: int = int(quote_w.get("gov_tax_raw", 0))
						var specs: Array = []
						if gross_w > 0:
							specs.append(Ledger.make_spec(
								Ledger.MoneyFlowCategory.MARKET_TRADE,
								buyer_idx,
								seller_idx,
								gross_w,
								Ledger.ExpenseNature.PASSIVE,
								BuyOrders.MEMO_BUY_ORDER + bo_id + BuyOrders.MEMO_SEP + gid
							))
						if city_tax_w > 0:
							specs.append(Ledger.make_spec(
								Ledger.MoneyFlowCategory.TRADE_TAX,
								seller_idx,
								mkt.city_tax_idx,
								city_tax_w,
								Ledger.ExpenseNature.PASSIVE,
								BuyOrders.MEMO_CITY_TAX + bo_id + BuyOrders.MEMO_SEP + gid
							))
						if gov_tax_w > 0:
							specs.append(Ledger.make_spec(
								Ledger.MoneyFlowCategory.TRADE_TAX,
								seller_idx,
								mkt.gov_idx,
								gov_tax_w,
								Ledger.ExpenseNature.PASSIVE,
								BuyOrders.MEMO_GOV_TAX + bo_id + BuyOrders.MEMO_SEP + gid
							))
						mkt.ledger.transfer_atomic(round_idx, specs)
						if Int128Math.last_error == "":
							var wd: Array = wh.withdraw_with_accounting(gid, wh_q)
							if not wd.is_empty() and Int128Math.last_error == "":
								var seller_cogs_w: int = int(wd[1])
								var s_res: Dictionary = _world._on_shipbuilding_buy_order_delivery(order_id, gid, wh_q, gross_w)
								if Int128Math.last_error == "":
									sim.record_shipbuilding_consumed(gid, wh_q)
									bo_book.reduce_order(bo_id, wh_q)
									var pg_v: Variant = mkt.polity_governance()
									if pg_v != null and bool((pg_v as Object).call("enabled")):
										var base_tax_eq: int = FixedPoint.money_apply_rate(
											gross_w,
											mkt.trade_tax_rate[0],
											mkt.trade_tax_rate[1],
											FixedPoint.MoneyRounding.CITY_RECEIVES
										)
										if Int128Math.last_error != "":
											Int128Math.take_error()
										elif base_tax_eq > 0:
											(pg_v as Object).call("record_contribution", city_id, pa_ref, base_tax_eq, "buy_order_city_or_ship")
									var all_ev: Array = []
									if s_res.has("accounting_events"):
										all_ev.append_array(s_res["accounting_events"] as Array)
									all_ev.append({
										"kind": BuyOrders.EVENT_BUY_ORDER_DELIVERY,
										"order_purpose_is_construction": false,
										"order_purpose_is_shipbuilding": true,
										"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
										"seller_account": [String(pa_ref[0]), String(pa_ref[1])],
										"fleet_id": null,
										"city_account": [Ledger.ACCOUNT_TYPE_VALUES[mkt.ledger.account_type_of(mkt.city_tax_idx)], mkt.ledger.account_entity_of(mkt.city_tax_idx)],
										"gov_account": [Ledger.ACCOUNT_TYPE_VALUES[mkt.ledger.account_type_of(mkt.gov_idx)], mkt.ledger.account_entity_of(mkt.gov_idx)],
										"gross_amount_raw": gross_w,
										"city_tax_raw": city_tax_w,
										"gov_tax_raw": gov_tax_w,
										"seller_cogs_raw": seller_cogs_w,
										"construction_kind": null,
									})
									_world.accounting_engine().consume_events(all_ev)
									mkt.ledger.assert_conservation()
									delivered_good_raw += wh_q
									total_delivered_raw += wh_q
									total_proceeds_raw += (gross_w - city_tax_w - gov_tax_w)
						else:
							Int128Math.take_error()
					else:
						Int128Math.take_error()

		if delivered_good_raw > 0:
			delivered_parts.append("%s（%s）" % [good_name_zh(gid), format_qty_raw(delivered_good_raw, 0)])

	if total_delivered_raw <= 0:
		return {
			"ok": false,
			"delivered_qty_raw": 0,
			"total_proceeds_raw": 0,
			"message": "本港停泊船艙與商棧內暫無此造船單所需缺料",
		}
	return {
		"ok": true,
		"delivered_qty_raw": total_delivered_raw,
		"total_proceeds_raw": total_proceeds_raw,
		"message": "已交付船塢收購單：%s，實收淨額 %s 兩" % [
			"、".join(delivered_parts),
			format_money_raw(total_proceeds_raw, HUD_SILVER_DECIMALS),
		],
	}


func build_shipyard_fleet_ops_data(city_id: String, selected_fleet_id: String = "") -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var docked: Array = docked_player_fleets_at(city_id)
	var cur_tick: int = _world.current_tick()
	var min_stay: int = port_min_stay_ticks()
	var active_fid: String = ""
	for fl_v in docked:
		var fl: Fleet.FleetInstance = fl_v
		if fl.fleet_id == selected_fleet_id:
			active_fid = fl.fleet_id
			break
	if active_fid.is_empty() and not docked.is_empty():
		active_fid = (docked[0] as Fleet.FleetInstance).fleet_id

	var fleet_list: Array = []
	var selected_detail: Dictionary = {}
	var other_targets: Array = []

	for fl_v in docked:
		var fl: Fleet.FleetInstance = fl_v
		var card: Dictionary = build_fleet_sidebar_card_data(fl)
		var is_rep: bool = fl.is_repairing(cur_tick)
		var rep_rem_h: int = maxi(0, fl.repair_complete_tick - cur_tick) if is_rep else 0
		var earliest_dep: int = fl.earliest_departure_tick(min_stay)
		var stay_rem_h: int = maxi(0, earliest_dep - cur_tick)
		var dst_ops: Dictionary = fleet_dock_stay_state(fl)
		var cool_txt: String = "可隨時拔錨出航"
		if String(dst_ops.get("state_key", "ready")) != "ready":
			cool_txt = String(dst_ops.get("status_text", ""))

		var entry_sum: Dictionary = {
			"fleet_id": fl.fleet_id,
			"display_name": String(card["display_name"]),
			"ship_count": fl.ships.size(),
			"hull_pct_text": String(card["hull_pct_text"]),
			"hull_zone": String(card["hull_zone"]),
			"cargo_fill_text": String(card["cargo_fill_text"]),
			"is_repairing": is_rep,
			"can_reorganize": not is_rep,
			"cooldown_text": cool_txt,
		}
		fleet_list.append(entry_sum)

		if fl.fleet_id == active_fid:
			var ship_rows: Array = []
			for sh_v in fl.ships:
				var sh: Dictionary = sh_v
				var stid: String = String(sh.get("ship_type_id", ""))
				var st: Dictionary = sh.get("ship_type", _ships_meta_by_id.get(stid, {})) as Dictionary
				var sh_hull_bf: Array = BigFrac.from_int_frac(sh.get("hull_ratio", IntFrac.one()) as PackedInt64Array)
				var cap_bf: Array = BigFrac.from_int_frac(st.get("cargo_capacity", IntFrac.zero()) as PackedInt64Array)
				var draft_c: String = String(st.get("draft_class", "deep"))
				ship_rows.append({
					"ship_id": String(sh.get("ship_id", "")),
					"ship_type_id": stid,
					"type_name_zh": ship_name_zh(stid),
			"type_name_tooltip_zh": String(st.get("name_zh_tw", ship_name_zh(stid))),
					"draft_class": draft_c,
					"draft_zh": "深吃水" if draft_c == Fleet.DRAFT_DEEP else "淺吃水",
					"cargo_cap_text": format_frac_decimal(cap_bf, 0),
					"hull_bf": sh_hull_bf,
					"hull_pct_text": _format_hull_pct(sh_hull_bf),
					"hull_zone": fleet_hull_zone(sh_hull_bf),
					"crew_count": int(sh.get("crew_count", 0)),
					"max_crew": int(st.get("max_crew", 0)),
					"cannons": int(st.get("cannons", 0)),
				})
			var used_bf: Array = card["cargo_used_bf"] as Array
			var cap_tot_bf: Array = card["cargo_cap_bf"] as Array
			selected_detail = {
				"fleet_id": fl.fleet_id,
				"display_name": String(card["display_name"]),
				"ship_count": fl.ships.size(),
				"hull_pct_text": String(card["hull_pct_text"]),
				"hull_zone": String(card["hull_zone"]),
				"cargo_used_text": format_int_comma(BigFrac.ceil_int(used_bf)),
				"cargo_cap_text": format_frac_decimal(cap_tot_bf, 0),
				"cargo_fill_text": String(card["cargo_fill_text"]),
				"is_repairing": is_rep,
				"repair_rem_hours": rep_rem_h,
				"stay_rem_hours": stay_rem_h,
				"cooldown_text": cool_txt,
				"can_reorganize": not is_rep,
				"can_split": (not is_rep) and fl.ships.size() >= MIN_REORG_SHIPS,
				"repair_spec": fleet_repair_action_spec(fl),
				"ships": ship_rows,
			}
		else:
			var rem_sp_bf: Array = fleet_remaining_cargo_space_big(fl)
			other_targets.append({
				"fleet_id": fl.fleet_id,
				"display_name": String(card["display_name"]),
				"ship_count": fl.ships.size(),
				"is_repairing": is_rep,
				"can_receive": not is_rep,
				"remaining_cargo_space_text": format_frac_decimal(rem_sp_bf, 0),
			})

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"docked_fleets": fleet_list,
		"selected_fleet_id": active_fid,
		"selected_fleet": selected_detail,
		"other_docked_targets": other_targets,
	}


func execute_shipyard_repair_fleet(fleet_id: String) -> Dictionary:
	var res: Dictionary = execute_fleet_sidebar_repair(fleet_id)
	if not bool(res.get("ok", false)):
		return res
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id) if _world != null else null
	var fname: String = fleet_display_name(fl) if fl != null else fleet_id
	res["message"] = "%s 進塢維修已啟動" % fname
	return res


func execute_shipyard_split_ship(source_fleet_id: String, ship_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var src: Fleet.FleetInstance = _world.fleet_registry().get_fleet(source_fleet_id)
	if src == null:
		return {"ok": false, "error": "KeyError", "message": "找不到來源船隊"}
	if src.ships.size() < MIN_REORG_SHIPS:
		return {"ok": false, "error": "ValueError", "message": "船隊僅餘一艦，無法再行拆隊"}
	if src.is_repairing(_world.current_tick()):
		return {"ok": false, "error": Shipbuilding.ERR_REPAIR_IN_PROGRESS, "message": "船隊正在船塢維修中，暫不可調艦"}

	var kept_cap: Array = BigFrac.zero()
	var moved_cap: Array = BigFrac.zero()
	var found_ship: bool = false
	for sh_v in src.ships:
		var sh: Dictionary = sh_v
		var sh_cap_bf: Array = BigFrac.from_int_frac((sh["ship_type"] as Dictionary)["cargo_capacity"] as PackedInt64Array)
		if String(sh["ship_id"]) == ship_id:
			found_ship = true
			moved_cap = BigFrac.add(moved_cap, sh_cap_bf)
		else:
			kept_cap = BigFrac.add(kept_cap, sh_cap_bf)
	if not found_ship:
		return {"ok": false, "error": "KeyError", "message": "找不到指定船隻"}

	var cfg: Dictionary = _world.config()
	var per_sp: Variant = cfg.get("per_good_cargo_spaces", null)
	var def_sp: Variant = cfg.get("default_good_cargo_space", [1, 1])
	var qs: int = qty_scale()
	var qs_bf: Array = BigFrac.from_int(qs)
	var kept_used: Array = src.cargo_hold.used_cargo_space_big(per_sp, def_sp)
	var moved_used: Array = BigFrac.zero()
	var cargo_transfers: Dictionary = {}

	if BigFrac.cmp(kept_used, kept_cap) > 0:
		var excess_bf: Array = BigFrac.sub(kept_used, kept_cap)
		if BigFrac.cmp(excess_bf, moved_cap) > 0:
			return {
				"ok": false,
				"error": Fleet.ERR_CARGO_CAPACITY,
				"message": "拆出此艦後原隊貨艙超載，且單艦艙容不足以承接溢出貨物，請先卸貨",
			}
		for gid_s in src.cargo_hold.list_active_goods():
			if BigFrac.cmp(kept_used, kept_cap) <= 0:
				break
			var avail_q: int = src.cargo_hold.quantity_of(gid_s)
			if avail_q <= 0:
				continue
			var sp_if: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid_s, per_sp, def_sp)
			var sp_bf: Array = BigFrac.from_int_frac(sp_if)
			if BigFrac.is_zero(sp_bf):
				continue
			var still_excess: Array = BigFrac.sub(kept_used, kept_cap)
			var still_free: Array = BigFrac.sub(moved_cap, moved_used)
			var need_raw: int = BigFrac.ceil_int(BigFrac.mul(BigFrac.div(still_excess, sp_bf), qs_bf))
			var fit_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(still_free, sp_bf), qs_bf))
			var mv_q: int = mini(avail_q, mini(need_raw, fit_raw))
			if mv_q <= 0:
				continue
			cargo_transfers[gid_s] = mv_q
			var d_sp: Array = BigFrac.mul(BigFrac.make_ints(mv_q, qs), sp_bf)
			kept_used = BigFrac.sub(kept_used, d_sp)
			moved_used = BigFrac.add(moved_used, d_sp)
		if BigFrac.cmp(kept_used, kept_cap) > 0 or BigFrac.cmp(moved_used, moved_cap) > 0:
			return {
				"ok": false,
				"error": Fleet.ERR_CARGO_CAPACITY,
				"message": "貨物整數件數無法於兩隊間無超載配平，請先卸貨後再拆隊",
			}

	var new_fid: String = _next_player_fleet_id()
	var res: Dictionary = _world.player_split_fleet(source_fleet_id, new_fid, [ship_id], cargo_transfers)
	if not bool(res.get("ok", false)):
		res["message"] = String(res.get("message", _translate_shipyard_err(String(res.get("error", "")), "拆出新隊失敗")))
		return res
	var new_fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(new_fid)
	var new_name: String = fleet_display_name(new_fl) if new_fl != null else new_fid
	res["new_fleet_id"] = new_fid
	res["moved_cargo_raw"] = cargo_transfers
	res["message"] = "已從 %s 拆出 %s" % [fleet_display_name(src), new_name]
	if not cargo_transfers.is_empty():
		res["message"] = String(res["message"]) + "（已自動隨艦轉移防超載貨物）"
	return res


func execute_shipyard_transfer_ship(
		source_fleet_id: String,
		target_fleet_id: String,
		ship_id: String,
		cargo_transfers: Dictionary = {}) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var src_fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(source_fleet_id)
	var tgt_fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(target_fleet_id)
	var src_name: String = fleet_display_name(src_fl) if src_fl != null else source_fleet_id
	var tgt_name: String = fleet_display_name(tgt_fl) if tgt_fl != null else target_fleet_id
	var res: Dictionary = _world.player_transfer_ship_between_fleets(
		source_fleet_id, target_fleet_id, ship_id, cargo_transfers
	)
	if not bool(res.get("ok", false)):
		var err_c: String = String(res.get("error", ""))
		res["message"] = String(res.get("message", _translate_shipyard_err(err_c, "單艦調撥失敗")))
		return res
	var mv_cargo: Dictionary = res.get("moved_cargo_raw", {}) as Dictionary
	var retired: bool = bool(res.get("source_retired", false))
	var msg: String = "已將艦隻由 %s 調撥至 %s" % [src_name, tgt_name]
	if retired:
		msg += "（原隊最後一艦已併隊歸檔）"
	elif not mv_cargo.is_empty():
		msg += "（隨艦配平轉貨 %d 項）" % mv_cargo.size()
	res["message"] = msg
	return res


func execute_shipyard_merge_fleets(source_fleet_id: String, target_fleet_id: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var src_fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(source_fleet_id)
	var tgt_fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(target_fleet_id)
	var src_name: String = fleet_display_name(src_fl) if src_fl != null else source_fleet_id
	var tgt_name: String = fleet_display_name(tgt_fl) if tgt_fl != null else target_fleet_id
	# 注意：核心 player_merge_fleets 參數順序為 (target_fleet_id, source_fleet_id)
	var res: Dictionary = _world.player_merge_fleets(target_fleet_id, source_fleet_id)
	if not bool(res.get("ok", false)):
		var err_c: String = String(res.get("error", ""))
		res["message"] = String(res.get("message", _translate_shipyard_err(err_c, "合併船隊失敗")))
		return res
	res["target_fleet_id"] = target_fleet_id
	res["message"] = "已將 %s 全體船艦與貨物併入 %s（原隊損益已歸檔）" % [src_name, tgt_name]
	return res


func _project_benefit_summary(project_type: String, specs_sum: Dictionary) -> String:
	var tiers: Dictionary = specs_sum.get("tiers", {}) as Dictionary
	var sm: Dictionary = tiers.get(Shipbuilding.TIER_SMALL, {}) as Dictionary
	var md: Dictionary = tiers.get(Shipbuilding.TIER_MEDIUM, {}) as Dictionary
	var lg: Dictionary = tiers.get(Shipbuilding.TIER_LARGE, {}) as Dictionary
	if project_type == PortProjects.TYPE_HARBOR_DREDGE:
		return "消除深吃水船 +%dh 與 %s 駁船負擔；解鎖深水大船造船與大型船塢前置" % [
			int(specs_sum.get("lighterage_extra_hours", 8)),
			String(specs_sum.get("lighterage_fee_text", "每格 0.25 兩")),
		]
	if project_type == PortProjects.TYPE_SHIPYARD_TO_MEDIUM:
		return "船台 %d→%d 座、活躍訂單上限 %d→%d 單；解鎖大型船塢擴建前置" % [
			int(sm.get("slipways", 1)),
			int(md.get("slipways", 2)),
			int(sm.get("max_active_orders", 2)),
			int(md.get("max_active_orders", 3)),
		]
	if project_type == PortProjects.TYPE_SHIPYARD_TO_LARGE:
		return "船台 %d→%d 座、活躍訂單上限 %d→%d 單；滿足 5 級大都會地標條件" % [
			int(md.get("slipways", 2)),
			int(lg.get("slipways", 3)),
			int(md.get("max_active_orders", 3)),
			int(lg.get("max_active_orders", 5)),
		]
	if project_type == PortProjects.TYPE_WALL_TO_INNER:
		return "修築內城牆與青石城門，城內甲區全面升格百分配宅，黃土路鋪換青石"
	if project_type == PortProjects.TYPE_WALL_TO_OUTER:
		return "保留舊內城並外擴雙重城垣，乙區外城升格六十分地段，全面升級青石官道"
	return ""


func build_port_projects_ui_data(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var insp: Dictionary = _world.inspect_port_projects(city_id)
	if not bool(insp.get("ok", false)):
		return {}
	var specs_sum: Dictionary = shipyard_tier_specs_summary()
	var depth: String = String(insp.get("harbor_depth", city_harbor_depth(city_id)))
	var is_deep: bool = (depth == HarborLighterage.DEPTH_DEEP)
	var sy_tier: String = String(insp.get("shipyard_tier", Shipbuilding.TIER_SMALL))
	var cur_cash_raw: int = player_silver_raw()
	var cur_tick: int = _world.current_tick()

	var player_wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var docked: Array = docked_player_fleets_at(city_id)

	var cards: Array = []
	for q_v in (insp.get("projects", []) as Array):
		var q: Dictionary = q_v
		var pt: String = String(q.get("project_type", ""))
		var st_s: String = String(q.get("status", PortProjects.STATUS_AVAILABLE))
		var fee_raw: int = int(q.get("cash_fee_raw", 0))
		var b_days: int = maxi(1, int(q.get("build_days", 1)))
		var rem_days: int = maxi(0, int(q.get("remaining_build_days", 0)))
		var bld_bp: int = 0
		if st_s == PortProjects.STATUS_BUILDING:
			bld_bp = ((b_days - rem_days) * BASIS_POINTS_DEN) / b_days
		elif st_s == PortProjects.STATUS_COMPLETED:
			bld_bp = BASIS_POINTS_DEN

		var mat_rows: Array = []
		var wh_total_sup_raw: int = 0
		for m_v in (q.get("materials", []) as Array):
			var m: Dictionary = m_v
			var gid: String = String(m.get("good_id", ""))
			var req_q: int = int(m.get("required_raw", 0))
			var rec_q: int = int(m.get("received_raw", 0))
			var rem_q: int = int(m.get("remaining_raw", 0))
			var bo_px_raw: int = int(m.get("buy_order_effective_price_raw", 0))
			var wh_avail: int = player_wh.quantity_of(gid) if player_wh != null else 0
			var wh_sup: int = mini(rem_q, wh_avail)
			wh_total_sup_raw += wh_sup
			mat_rows.append({
				"good_id": gid,
				"name_zh": good_name_zh(gid),
				"required_raw": req_q,
				"received_raw": rec_q,
				"remaining_raw": rem_q,
				"required_text": format_qty_raw(req_q, 0),
				"received_text": format_qty_raw(rec_q, 0),
				"remaining_text": format_qty_raw(rem_q, 0),
				"ratio_bp": (rec_q * BASIS_POINTS_DEN) / req_q if req_q > 0 else BASIS_POINTS_DEN,
				"buy_order_price_text": "%s 兩" % format_money_raw(bo_px_raw, HUD_SILVER_DECIMALS),
				"warehouse_avail_raw": wh_avail,
				"warehouse_supplyable_raw": wh_sup,
			})

		var sponsor_acct: Array = (q.get("sponsor_account", []) as Array).duplicate()
		var is_treasury_funded: bool = (
			sponsor_acct.size() >= 2
			and String(sponsor_acct[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]
		)
		var sponsor_label: String = ""
		if is_treasury_funded:
			sponsor_label = "市政公庫撥款"
		elif sponsor_acct.size() >= 2 and String(sponsor_acct[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
			sponsor_label = "本號捐資"

		var wh_dis_reason: String = ""
		if is_treasury_funded:
			wh_dis_reason = "公庫工程禁私人免稅直投，請走公開市場急單"
		elif player_wh == null:
			wh_dis_reason = "本港未設本號商棧"
		elif wh_total_sup_raw <= 0:
			wh_dis_reason = "商棧暫無工地所缺建材"

		var fleet_opts: Array = []
		for fl_v in docked:
			var fl: Fleet.FleetInstance = fl_v
			var is_rep: bool = fl.is_repairing(cur_tick)
			var tot_sup: int = 0
			var by_g: Dictionary = {}
			for mr_v in mat_rows:
				var mr: Dictionary = mr_v
				var gid2: String = String(mr["good_id"])
				var rem2: int = int(mr["remaining_raw"])
				var fl_avail: int = fl.cargo_hold.quantity_of(gid2)
				var sup2: int = mini(rem2, fl_avail) if (not is_rep and not is_treasury_funded) else 0
				by_g[gid2] = sup2
				tot_sup += sup2
			fleet_opts.append({
				"fleet_id": fl.fleet_id,
				"display_name": fleet_display_name(fl),
				"is_repairing": is_rep,
				"can_supply": (not is_treasury_funded) and (not is_rep) and tot_sup > 0,
				"total_supplyable_raw": tot_sup,
				"supplyable_text": "公庫工程限公開採購" if is_treasury_funded else ("%s 件可投" % format_qty_raw(tot_sup, 0)),
				"supplyable_by_good_raw": by_g,
			})

		var tot_req: int = int(q.get("total_required_raw", 0))
		var tot_rec: int = int(q.get("total_received_raw", 0))
		cards.append({
			"project_id": String(q.get("project_id", "")),
			"project_type": pt,
			"display_name_zh": String(q.get("display_name_zh", pt)),
			"status": st_s,
			"status_label": String(PORT_PROJECT_STATUS_LABELS.get(st_s, st_s)),
			"locked_reason": String(q.get("locked_reason", "")),
			"benefit_summary": _project_benefit_summary(pt, specs_sum),
			"sponsor_account": sponsor_acct,
			"is_treasury_funded": is_treasury_funded,
			"sponsor_label": sponsor_label,
			"cash_fee_raw": fee_raw,
			"cash_fee_text": "%s 兩" % format_money_raw(fee_raw, HUD_SILVER_DECIMALS),
			"can_afford_fee": cur_cash_raw >= fee_raw,
			"can_start": st_s == PortProjects.STATUS_AVAILABLE and cur_cash_raw >= fee_raw,
			"build_days": b_days,
			"remaining_build_days": rem_days,
			"build_progress_bp": bld_bp,
			"materials": mat_rows,
			"total_required_raw": tot_req,
			"total_received_raw": tot_rec,
			"materials_progress_bp": (tot_rec * BASIS_POINTS_DEN) / tot_req if tot_req > 0 else BASIS_POINTS_DEN,
			"warehouse_has_warehouse": player_wh != null,
			"warehouse_total_supplyable_raw": 0 if is_treasury_funded else wh_total_sup_raw,
			"warehouse_supplyable_text": "公庫工程限公開採購" if is_treasury_funded else ("%s 件可投" % format_qty_raw(wh_total_sup_raw, 0)),
			"warehouse_can_supply": (not is_treasury_funded) and player_wh != null and wh_total_sup_raw > 0 and st_s == PortProjects.STATUS_GATHERING_MATERIALS,
			"warehouse_supply_disabled_reason": wh_dis_reason,
			"fleet_supply_options": fleet_opts,
		})

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"harbor_depth": depth,
		"depth_label": "深水良港" if is_deep else "淺水泊港",
		"shipyard_tier": sy_tier,
		"shipyard_tier_zh": String(SHIPYARD_TIER_SHORT_LABELS.get(sy_tier, "小型船塢")),
		"specs_summary": specs_sum,
		"player_silver_raw": cur_cash_raw,
		"projects": cards,
	}


func execute_start_port_project(city_id: String, project_type: String) -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var res: Dictionary = _world.start_port_project(player_account_ref(), city_id, project_type)
	if not bool(res.get("ok", false)):
		return res
	refresh_port_tiers()
	var proj: Dictionary = res.get("project", {}) as Dictionary
	res["project_id"] = String(proj.get("project_id", ""))
	res["message"] = "已捐資立項「%s」，工地急單已於%s同步掛出" % [
		String(proj.get("display_name_zh", project_type)),
		node_name_zh(city_id),
	]
	return res


func execute_supply_port_project_from_fleet(
		city_id: String,
		project_id: String,
		fleet_id: String,
		good_id: String = "") -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var pm: PortProjects = _world.port_project_manager()
	if pm == null:
		return {"ok": false, "error": "RuntimeError", "message": "港務工程管理員未就緒"}
	var proj: Dictionary = pm.get_project(project_id)
	if proj.is_empty():
		return {"ok": false, "error": "KeyError", "message": "找不到港務工程"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return {"ok": false, "error": "KeyError", "message": "找不到停泊船隊"}

	if not good_id.is_empty():
		var req_g: int = int((proj["required_raw"] as Dictionary).get(good_id, 0))
		var rec_g: int = int((proj["received_raw"] as Dictionary).get(good_id, 0))
		var rem_g: int = maxi(0, req_g - rec_g)
		if rem_g <= 0:
			return {"ok": false, "error": "ValueError", "message": "工地無須再補入 %s" % good_name_zh(good_id)}
		var res_one: Dictionary = _world.supply_port_project_from_fleet(fleet_id, project_id, good_id, rem_g)
		refresh_port_tiers()
		if bool(res_one.get("ok", false)):
			res_one["total_supplied_raw"] = int(res_one.get("supplied_qty_raw", 0))
			res_one["message"] = "已從 %s 免稅投料 %s（%s）入工地" % [
				fleet_display_name(fl),
				good_name_zh(good_id),
				format_qty_raw(int(res_one.get("supplied_qty_raw", 0)), 0),
			]
		return res_one

	var tot_sup: int = 0
	var supplied_parts: PackedStringArray = PackedStringArray()
	var mat_keys: Array = (proj["required_raw"] as Dictionary).keys()
	mat_keys.sort()
	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		var cur_p: Dictionary = pm.get_project(project_id)
		if String(cur_p.get("status", "")) != PortProjects.STATUS_GATHERING_MATERIALS:
			break
		var rem_q: int = maxi(0, int((cur_p["required_raw"] as Dictionary).get(gid, 0)) - int((cur_p["received_raw"] as Dictionary).get(gid, 0)))
		var avail_q: int = fl.cargo_hold.quantity_of(gid)
		var want_q: int = mini(rem_q, avail_q)
		if want_q <= 0:
			continue
		var r_s: Dictionary = _world.supply_port_project_from_fleet(fleet_id, project_id, gid, want_q)
		if not bool(r_s.get("ok", false)):
			if tot_sup > 0:
				break
			return r_s
		var sq: int = int(r_s.get("supplied_qty_raw", 0))
		tot_sup += sq
		supplied_parts.append("%s（%s）" % [good_name_zh(gid), format_qty_raw(sq, 0)])

	if tot_sup <= 0:
		return {"ok": false, "error": "InsufficientStockError", "message": "%s 船艙內暫無%s工地所缺建材" % [fleet_display_name(fl), node_name_zh(city_id)]}
	refresh_port_tiers()
	var post_p: Dictionary = pm.get_project(project_id)
	var done_mat: bool = String(post_p.get("status", "")) == PortProjects.STATUS_BUILDING
	var msg: String = "已從 %s 免稅直投工地：%s" % [fleet_display_name(fl), "、".join(supplied_parts)]
	if done_mat:
		msg += "（建材全數籌齊，明日開工倒數）"
	return {
		"ok": true,
		"total_supplied_raw": tot_sup,
		"materials_complete": done_mat,
		"project": post_p,
		"message": msg,
	}


func execute_supply_port_project_from_warehouse(
		city_id: String,
		project_id: String,
		good_id: String = "") -> Dictionary:
	if _world == null:
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var pm: PortProjects = _world.port_project_manager()
	if pm == null:
		return {"ok": false, "error": "RuntimeError", "message": "港務工程管理員未就緒"}
	var proj: Dictionary = pm.get_project(project_id)
	if proj.is_empty():
		return {"ok": false, "error": "KeyError", "message": "找不到港務工程"}
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	if wh == null:
		return {"ok": false, "error": "KeyError", "message": "%s未設本號商棧" % node_name_zh(city_id)}

	if not good_id.is_empty():
		var req_g: int = int((proj["required_raw"] as Dictionary).get(good_id, 0))
		var rec_g: int = int((proj["received_raw"] as Dictionary).get(good_id, 0))
		var rem_g: int = maxi(0, req_g - rec_g)
		if rem_g <= 0:
			return {"ok": false, "error": "ValueError", "message": "工地無須再補入 %s" % good_name_zh(good_id)}
		var res_one: Dictionary = _world.supply_port_project_from_warehouse(player_account_ref(), project_id, good_id, rem_g)
		refresh_port_tiers()
		if bool(res_one.get("ok", false)):
			res_one["total_supplied_raw"] = int(res_one.get("supplied_qty_raw", 0))
			res_one["message"] = "已從%s商棧免稅投料 %s（%s）入工地" % [
				node_name_zh(city_id),
				good_name_zh(good_id),
				format_qty_raw(int(res_one.get("supplied_qty_raw", 0)), 0),
			]
		return res_one

	var tot_sup: int = 0
	var supplied_parts: PackedStringArray = PackedStringArray()
	var mat_keys: Array = (proj["required_raw"] as Dictionary).keys()
	mat_keys.sort()
	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		var cur_p: Dictionary = pm.get_project(project_id)
		if String(cur_p.get("status", "")) != PortProjects.STATUS_GATHERING_MATERIALS:
			break
		var rem_q: int = maxi(0, int((cur_p["required_raw"] as Dictionary).get(gid, 0)) - int((cur_p["received_raw"] as Dictionary).get(gid, 0)))
		var avail_q: int = wh.quantity_of(gid)
		var want_q: int = mini(rem_q, avail_q)
		if want_q <= 0:
			continue
		var r_s: Dictionary = _world.supply_port_project_from_warehouse(player_account_ref(), project_id, gid, want_q)
		if not bool(r_s.get("ok", false)):
			if tot_sup > 0:
				break
			return r_s
		var sq: int = int(r_s.get("supplied_qty_raw", 0))
		tot_sup += sq
		supplied_parts.append("%s（%s）" % [good_name_zh(gid), format_qty_raw(sq, 0)])

	if tot_sup <= 0:
		return {"ok": false, "error": "InsufficientStockError", "message": "%s商棧內暫無工地所缺建材" % node_name_zh(city_id)}
	refresh_port_tiers()
	var post_p: Dictionary = pm.get_project(project_id)
	var done_mat: bool = String(post_p.get("status", "")) == PortProjects.STATUS_BUILDING
	var msg: String = "已從%s商棧免稅直投工地：%s" % [node_name_zh(city_id), "、".join(supplied_parts)]
	if done_mat:
		msg += "（建材全數籌齊，明日開工倒數）"
	return {
		"ok": true,
		"total_supplied_raw": tot_sup,
		"materials_complete": done_mat,
		"project": post_p,
		"message": msg,
	}


func dev_tools_config() -> Dictionary:
	var fallback: Dictionary = DEFAULT_DEFAULTS.get("dev_tools", {}) as Dictionary
	var raw_v: Variant = _defaults.get("dev_tools", fallback)
	if not (raw_v is Dictionary):
		return fallback.duplicate(true)
	var raw_d: Dictionary = raw_v as Dictionary
	return {
		"enabled_outside_release": bool(raw_d.get("enabled_outside_release", fallback.get("enabled_outside_release", true))),
		"default_silver_grant_taels": maxi(1, int(raw_d.get("default_silver_grant_taels", fallback.get("default_silver_grant_taels", 1000000)))),
		"quick_step_days_short": maxi(1, int(raw_d.get("quick_step_days_short", fallback.get("quick_step_days_short", 1)))),
		"quick_step_days_long": maxi(1, int(raw_d.get("quick_step_days_long", fallback.get("quick_step_days_long", 10)))),
	}


func is_dev_console_allowed() -> bool:
	var cfg: Dictionary = dev_tools_config()
	if not bool(cfg.get("enabled_outside_release", true)):
		return false
	return OS.has_feature("editor") or not OS.has_feature("template_release")


func execute_dev_grant_player_silver(taels: int = -1) -> Dictionary:
	if not is_dev_console_allowed():
		return {"ok": false, "error": "PermissionError", "message": "目前執行環境未開放開發者測試工具"}
	if _world == null or not is_ready():
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var cfg: Dictionary = dev_tools_config()
	var use_taels: int = int(cfg.get("default_silver_grant_taels", 1000000)) if taels <= 0 else taels
	var res: Dictionary = _world.execute_dev_grant_player_silver(player_account_ref(), use_taels)
	if not bool(res.get("ok", false)):
		return res
	var integrity: Dictionary = WorldSave.verify_world_integrity(_world)
	if not bool(integrity.get("ok", false)):
		return {
			"ok": false,
			"error": String(integrity.get("error", "ConservationError")),
			"message": "股東注資後五項守恆驗算異常",
			"redlines": integrity.get("redlines", {}),
		}
	var redlines: Dictionary = integrity.get("redlines", {}) as Dictionary
	var bal_raw: int = player_silver_raw()
	return {
		"ok": true,
		"taels": use_taels,
		"amount_raw": int(res.get("amount_raw", 0)),
		"new_balance_raw": bal_raw,
		"new_balance_text": "%s 兩" % format_money_raw(bal_raw),
		"redlines": redlines,
		"message": "已合規股東注資 +%s 兩（當前庫銀 %s 兩，五大紅線全 0）" % [
			format_int_comma(use_taels),
			format_money_raw(bal_raw),
		],
	}


# ── Stage 2 海戰沙盒（僅開發者測試面板；不改正式玩法規則）──────────────────

## 沙盒海寇預設編隊：{預設代碼: [[船型代碼, 艘數], ...]}（開發者測試用，非正式遊戲數值）。
const DEV_BATTLE_PRESETS: Dictionary = {
	"light": [["lancaran", 1]],
	"medium": [["lancaran", 1], ["sekibune", 1]],
	"heavy": [["lancaran", 2], ["sekibune", 2]],
}
const DEV_BATTLE_BAND_ID: String = "dev_sandbox_band"
const DEV_BATTLE_BAND_NAME: String = "測試海寇"
const DEV_BATTLE_LOCATION_SUFFIX: String = "測試海域"
const DEV_SHIP_ID_PREFIX: String = "dev_ship_"
## 船號撞號時之最大重試次數（開發者測試用）。
const DEV_SHIP_ID_RETRY_MAX: int = 256
const DEV_PIRATE_SHIP_ID_PREFIX: String = "dev_pir_"
const DEV_ARMORY_PTS_PER_CREW: int = 100
const DEV_DEFAULT_CIRCLE_GOV_ID: String = "circle_ming"
var _dev_ship_seq: int = 0
var _dev_battle_seq: int = 0


## 沙盒：本號全部船隊摘要列（艦數／上限、水手、軍械）。
func dev_naval_fleet_rows() -> Array:
	var rows: Array = []
	if _world == null:
		return rows
	for fl_v in all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		rows.append(dev_naval_fleet_summary(fl.fleet_id))
	return rows


func dev_naval_fleet_summary(fleet_id: String) -> Dictionary:
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null or _world == null or _world.naval_combat() == null:
		return {"ok": false}
	var max_ships: int = int(_world.naval_combat().config().get("max_ships_per_fleet", 0))
	return {
		"ok": true,
		"fleet_id": fleet_id,
		"display_name": fleet_display_name(fl),
		"ship_count": fl.ships.size(),
		"max_ships": max_ships,
		"crew": fl.total_crew,
		"max_crew": fl.total_max_crew,
		"armory_pts": fl.armory_pts,
		"armory_cap": fl.armory_pts_cap,
		"in_combat": fl.in_combat,
		"docked": fl.status == Fleet.STATUS_DOCKED,
	}


## 沙盒：資料檔全部船型選項 [{id,name}]（依 ships.json 順序）。
func dev_naval_ship_type_options() -> Array:
	var out: Array = []
	for st_v in (_bundle.get("ship_types", []) as Array):
		var st: Dictionary = st_v
		out.append({"id": String(st.get("ship_type_id", "")), "name": strip_ship_name_parens(String(st.get("name_zh_tw", ""))), "tooltip": String(st.get("name_zh_tw", ""))})
	return out


func _dev_ship_type_spec(ship_type_id: String) -> Dictionary:
	var sb = _world.shipbuilding_manager()
	if sb == null:
		return {}
	var spec_v: Variant = sb.ship_types().get(ship_type_id, null)
	return spec_v as Dictionary if spec_v is Dictionary else {}


func _dev_fleet_hull_scale(fl: Fleet.FleetInstance) -> int:
	return int((fl.ships[0] as Dictionary)["hull_scale"])


## 沙盒：向停泊中之本號船隊直接加入 1 艘滿耐久、滿 max_crew 新船（免費、不動帳本；僅限艦數未達上限）。
func execute_dev_add_ship_to_fleet(fleet_id: String, ship_type_id: String) -> Dictionary:
	if not is_dev_console_allowed():
		return {"ok": false, "message": "目前執行環境未開放開發者測試工具"}
	if _world == null or not is_ready():
		return {"ok": false, "message": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null:
		return {"ok": false, "message": "找不到本號船隊"}
	if fl.in_combat:
		return {"ok": false, "message": "船隊交戰中，無法加船"}
	if fl.status != Fleet.STATUS_DOCKED:
		return {"ok": false, "message": "船隊須停泊於港口才能加船"}
	var max_ships: int = int(_world.naval_combat().config().get("max_ships_per_fleet", 0))
	if fl.ships.size() >= max_ships:
		return {"ok": false, "message": "艦隊已滿（%d 艦，限 %d）" % [fl.ships.size(), max_ships]}
	var spec: Dictionary = _dev_ship_type_spec(ship_type_id)
	if spec.is_empty():
		return {"ok": false, "message": "未知船型"}
	var reg: Fleet.FleetRegistry = _world.fleet_registry()
	var hull_scale: int = _dev_fleet_hull_scale(fl)
	var added: bool = false
	for _try in range(DEV_SHIP_ID_RETRY_MAX):
		_dev_ship_seq += 1
		var mk: Dictionary = Fleet.make_ship("%s%d" % [DEV_SHIP_ID_PREFIX, _dev_ship_seq], spec, int(spec["max_crew"]), hull_scale)
		if not bool(mk.get("ok", false)):
			return {"ok": false, "message": "造船失敗"}
		if bool(reg.add_ship_to_fleet(fleet_id, mk["ship"]).get("ok", false)):
			added = true
			break
	if not added:
		return {"ok": false, "message": "加船失敗"}
	var integrity: Dictionary = WorldSave.verify_world_integrity(_world)
	if not bool(integrity.get("ok", false)):
		return {"ok": false, "message": "加船後守恆驗算異常", "redlines": integrity.get("redlines", {})}
	return {"ok": true, "message": "已加入 %s（艦數 %d，限 %d）" % [strip_ship_name_parens(String(spec.get("name_zh_tw", ship_type_id))), fl.ships.size(), max_ships]}


## 沙盒：一鍵補滿所選船隊全船水手至 max_crew、軍械點數至上限（免扣銀兩）。
func execute_dev_fill_fleet_crew_armory(fleet_id: String) -> Dictionary:
	if not is_dev_console_allowed():
		return {"ok": false, "message": "目前執行環境未開放開發者測試工具"}
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null:
		return {"ok": false, "message": "找不到本號船隊"}
	if fl.in_combat:
		return {"ok": false, "message": "船隊交戰中，無法補滿"}
	var next_ships: Array = []
	for sh_v in fl.ships:
		var sh: Dictionary = sh_v
		var st: Dictionary = sh["ship_type"] as Dictionary
		var mk: Dictionary = Fleet.make_ship(String(sh["ship_id"]), st, int(st["max_crew"]), sh["hull_scale"], sh["current_hull_raw"])
		if not bool(mk.get("ok", false)):
			return {"ok": false, "message": "補員失敗"}
		next_ships.append(mk["ship"])
	if not fl.replace_ships(next_ships):
		return {"ok": false, "message": "補員失敗"}
	fl.set_armory_pts(fl.armory_pts_cap)
	var integrity: Dictionary = WorldSave.verify_world_integrity(_world)
	if not bool(integrity.get("ok", false)):
		return {"ok": false, "message": "補滿後守恆驗算異常", "redlines": integrity.get("redlines", {})}
	return {"ok": true, "message": "已補滿水手 %d 人與軍械 %d 點" % [fl.total_crew, fl.armory_pts]}


## 沙盒：對所選船隊以真實 NavalCombat.start_battle 發起海寇海戰（preset：light／medium／heavy）。
## 該隊已在交戰中則直接回傳既有戰鬥編號。
func execute_dev_trigger_pirate_battle(fleet_id: String, preset: String) -> Dictionary:
	if not is_dev_console_allowed():
		return {"ok": false, "message": "目前執行環境未開放開發者測試工具"}
	if _world == null or not is_ready() or _world.naval_combat() == null:
		return {"ok": false, "message": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null:
		return {"ok": false, "message": "找不到本號船隊"}
	var existing: String = battle_id_for_player_fleet(fleet_id)
	if not existing.is_empty():
		return {"ok": true, "battle_id": existing, "message": "該隊已在交戰中，聚焦既有戰鬥"}
	if not DEV_BATTLE_PRESETS.has(preset):
		return {"ok": false, "message": "未知海戰預設"}
	var hull_scale: int = _dev_fleet_hull_scale(fl)
	var pir: Array = []
	var crew_sum: int = 0
	_dev_battle_seq += 1
	for row_v in (DEV_BATTLE_PRESETS[preset] as Array):
		var row: Array = row_v
		var spec: Dictionary = _dev_ship_type_spec(String(row[0]))
		if spec.is_empty():
			return {"ok": false, "message": "海寇船型缺失"}
		for _i in range(int(row[1])):
			var psid: String = "%s%d_%d" % [DEV_PIRATE_SHIP_ID_PREFIX, _dev_battle_seq, pir.size()]
			var mk: Dictionary = Fleet.make_ship(psid, spec, int(spec["max_crew"]), hull_scale)
			if not bool(mk.get("ok", false)):
				return {"ok": false, "message": "海寇造船失敗"}
			pir.append(mk["ship"])
			crew_sum += int(spec["max_crew"])
	var circle_id: String = ""
	var pg: RefCounted = _world.polity_governance()
	var home_cid: String = ""
	if fl.current_port_id != null:
		home_cid = String(fl.current_port_id)
	elif fl.voyage != null:
		home_cid = String((fl.voyage as Dictionary)["route"]["origin"])
	if pg != null and not home_cid.is_empty():
		circle_id = String(pg.call("circle_of_city", home_cid))
	if circle_id.is_empty():
		circle_id = DEV_DEFAULT_CIRCLE_GOV_ID
	var loc: String = "%s%s" % [node_name_zh(home_cid) if not home_cid.is_empty() else "", DEV_BATTLE_LOCATION_SUFFIX]
	var bucket: int = int(_world.maritime_network().fleet_bucket_id(fleet_id)) if _world.maritime_network() != null else 0
	var b: Object = _world.naval_combat().start_battle(
		fl, DEV_BATTLE_BAND_ID, DEV_BATTLE_BAND_NAME, pir, crew_sum * DEV_ARMORY_PTS_PER_CREW,
		circle_id, loc, bucket, _world.current_tick(), false)
	var bid: String = String(b.battle_id)
	set_combat_focus_battle(bid)
	return {"ok": true, "battle_id": bid, "message": "已觸發海戰：%s（海寇 %d 艘）" % [loc, pir.size()]}


func build_dev_console_status() -> Dictionary:
	var cfg: Dictionary = dev_tools_config()
	var grant_taels: int = int(cfg.get("default_silver_grant_taels", 1000000))
	var short_days: int = int(cfg.get("quick_step_days_short", 1))
	var long_days: int = int(cfg.get("quick_step_days_long", 10))
	var tpd: int = ticks_per_day()
	var cur_tick: int = _world.current_tick() if _world != null else 0
	var cur_day: int = _world.current_day() if _world != null else 0
	var tick_in_day: int = (maxi(0, cur_tick) % tpd) if tpd > 0 else 0
	var bal_raw: int = player_silver_raw()
	var init_raw: int = _ledger.initial_balance_of(_player_account_idx) if (_ledger != null and _player_account_idx >= 0) else 0
	var integrity: Dictionary = WorldSave.verify_world_integrity(_world) if is_ready() else {"ok": false, "redlines": {}}
	var redlines: Dictionary = integrity.get("redlines", {}) as Dictionary
	return {
		"allowed": is_dev_console_allowed(),
		"ready": is_ready(),
		"date_text": format_jiajing_datetime(),
		"day": cur_day,
		"tick": cur_tick,
		"tick_in_day": tick_in_day,
		"ticks_per_day": tpd,
		"silver_raw": bal_raw,
		"silver_text": "%s 兩" % format_money_raw(bal_raw),
		"opening_silver_raw": init_raw,
		"opening_silver_text": "%s 兩" % format_money_raw(init_raw),
		"grant_taels": grant_taels,
		"grant_taels_text": format_int_comma(grant_taels),
		"step_short_days": short_days,
		"step_long_days": long_days,
		"integrity_ok": bool(integrity.get("ok", false)),
		"redlines": redlines,
	}


const AUTOROUTE_PRICE_MAX_DECIMALS: int = 2
const AUTOROUTE_PRICE_MAX_DIGITS: int = 15
const AUTOROUTE_DECIMAL_BASE: int = 10
const AUTOROUTE_PCT_WHOLE: int = 100
const AUTOROUTE_DEFAULT_THR_PCT: int = 60
const AUTOROUTE_DEFAULT_TGT_PCT: int = 100


func parse_price_limit_text_to_big_frac(raw_text: String) -> Dictionary:
	var s: String = raw_text.strip_edges().replace(",", "")
	if s.is_empty():
		return {"ok": true, "is_null": true, "big_frac": null, "canonical_text": ""}
	if s.contains("-") or s.contains("+"):
		return {"ok": false, "error": "限價不可為負數或含正負號"}
	var dot_parts: PackedStringArray = s.split(".")
	if dot_parts.size() > 2:
		return {"ok": false, "error": "限價格式錯誤：最多只能有一個小數點"}
	var int_part: String = dot_parts[0]
	var frac_part: String = dot_parts[1] if dot_parts.size() == 2 else ""
	if dot_parts.size() == 2 and frac_part.is_empty():
		return {"ok": false, "error": "限價小數點後請輸入數字，或移除小數點"}
	if int_part.is_empty() and frac_part.is_empty():
		return {"ok": false, "error": "限價格式無效"}
	if frac_part.length() > AUTOROUTE_PRICE_MAX_DECIMALS:
		return {"ok": false, "error": "限價精確至分（小數點後最多兩位）"}
	if int_part.is_empty():
		int_part = "0"
	for ch_i in range(int_part.length()):
		var c: String = int_part.substr(ch_i, 1)
		if c < "0" or c > "9":
			return {"ok": false, "error": "限價只能包含數字與小數點"}
	for ch_f in range(frac_part.length()):
		var cf: String = frac_part.substr(ch_f, 1)
		if cf < "0" or cf > "9":
			return {"ok": false, "error": "限價小數部分只能包含數字"}
	var combined: String = int_part + frac_part
	while combined.length() > 1 and combined.begins_with("0"):
		combined = combined.substr(1)
	if combined.length() > AUTOROUTE_PRICE_MAX_DIGITS:
		return {"ok": false, "error": "限價金額過大"}
	var num_val: int = 0
	for k in range(combined.length()):
		num_val = num_val * AUTOROUTE_DECIMAL_BASE + (combined.unicode_at(k) - "0".unicode_at(0))
	var den_val: int = 1
	for _p in range(frac_part.length()):
		den_val *= AUTOROUTE_DECIMAL_BASE
	if num_val <= 0:
		return {"ok": false, "error": "限價必須大於 0，或留空表示不限價"}
	var bf: Array = BigFrac.make_ints(num_val, den_val)
	if bf.is_empty():
		return {"ok": false, "error": "限價解析失敗"}
	return {
		"ok": true,
		"is_null": false,
		"big_frac": bf,
		"canonical_text": _format_trimmed_big_frac(bf, AUTOROUTE_PRICE_MAX_DECIMALS),
	}


func format_auto_route_price_limit(price_limit_v: Variant) -> String:
	if price_limit_v == null:
		return ""
	var bf: Array = []
	if price_limit_v is Array and BigFrac.is_valid(price_limit_v):
		bf = price_limit_v as Array
	else:
		bf = BigFrac.from_variant(price_limit_v)
	if bf.is_empty():
		return ""
	return _format_trimmed_big_frac(bf, AUTOROUTE_PRICE_MAX_DECIMALS)


func _auto_route_action_label_zh(action_type: String) -> String:
	match action_type:
		AutoRoute.ACTION_SELL_TO_MARKET:
			return "市場賣出"
		AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
			return "卸入商棧"
		AutoRoute.ACTION_BUY_FROM_MARKET:
			return "市場買入"
		AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
			return "商棧裝船"
	return action_type


func format_auto_route_recent_logs(logs: Array) -> Array:
	var out: Array = []
	var tpd: int = maxi(1, ticks_per_day())
	for idx in range(logs.size() - 1, -1, -1):
		var entry_v: Variant = logs[idx]
		if not (entry_v is Dictionary):
			continue
		var entry: Dictionary = entry_v as Dictionary
		var tick_i: int = maxi(0, int(entry.get("tick_index", 0)))
		var day_i: int = int(entry.get("day_index", 0))
		if day_i <= 0:
			day_i = (tick_i / tpd) + 1
		var t_in_day: int = tick_i % tpd
		var shichen_idx: int = (t_in_day / TICKS_PER_SHICHEN) % SHICHEN_NAMES.size()
		var time_lbl: String = "第%d日 %s" % [day_i, SHICHEN_NAMES[shichen_idx]]
		var ev: String = String(entry.get("event", ""))
		var summary: String = ""
		var delta_raw: int = 0
		if ev == World.AUTO_ROUTE_LOG_ACTION:
			var pid: String = String(entry.get("port_id", ""))
			var gid: String = String(entry.get("good_id", ""))
			var atype: String = String(entry.get("action_type", ""))
			var qty_r: int = int(entry.get("qty_raw", entry.get("executed_qty_raw", 0)))
			delta_raw = int(entry.get("net_cash_delta_raw", 0))
			var cash_txt: String = "免稅移倉"
			if delta_raw != 0:
				cash_txt = "%s 兩" % format_signed_money_raw(delta_raw, HUD_SILVER_DECIMALS)
			summary = "[%s] %s · %s %s（%s 件）（%s）" % [
				time_lbl,
				node_name_zh(pid),
				_auto_route_action_label_zh(atype),
				good_name_zh(gid),
				format_qty_raw(qty_r, 0),
				cash_txt,
			]
		elif ev == World.AUTO_ROUTE_LOG_REPAIR:
			var r_pid: String = String(entry.get("port_id", ""))
			var paid_raw: int = int(entry.get("net_paid_raw", 0))
			delta_raw = -paid_raw
			var r_cash_txt: String = "-%s 兩" % format_money_raw(paid_raw, HUD_SILVER_DECIMALS) if paid_raw > 0 else "0.00 兩"
			summary = "[%s] %s · 自動進塢修船（%s）" % [time_lbl, node_name_zh(r_pid), r_cash_txt]
		elif ev == World.AUTO_ROUTE_LOG_DEPART:
			var from_id: String = String(entry.get("from_port_id", ""))
			var to_id: String = String(entry.get("to_port_id", ""))
			summary = "[%s] 自 %s 啟航前往 %s" % [time_lbl, node_name_zh(from_id), node_name_zh(to_id)]
		else:
			summary = "[%s] 航行記事" % time_lbl
		out.append({
			"day_index": day_i,
			"tick_index": tick_i,
			"event": ev,
			"summary_text": summary,
			"cash_delta_raw": delta_raw,
		})
	return out


func _auto_route_ratio_to_pct(ratio_v: Variant, fallback_pct: int) -> int:
	if ratio_v is PackedInt64Array and IntFrac.is_valid(ratio_v):
		var bf: Array = BigFrac.mul(BigFrac.from_int_frac(ratio_v as PackedInt64Array), BigFrac.from_int(AUTOROUTE_PCT_WHOLE))
		return clampi(BigFrac.round_half_to_even_int(bf), 1, AUTOROUTE_PCT_WHOLE)
	return fallback_pct


func _auto_route_default_name(fl: Fleet.FleetInstance) -> String:
	var rules: Dictionary = _world.player_industry_rules() if _world != null else {}
	var ar_cfg: Dictionary = rules.get("auto_route", {}) as Dictionary
	var tpl: String = String(ar_cfg.get("default_name_template", "自動航線 #{index}"))
	var idx_str: String = "1"
	if fl != null and fl.fleet_id.begins_with("player_fleet_"):
		var suf: String = fl.fleet_id.substr("player_fleet_".length())
		if suf.is_valid_int():
			idx_str = suf
	return tpl.replace("{index}", idx_str)


func _resolve_player_fleet_for_autoroute(fleet_id: String) -> Fleet.FleetInstance:
	if _world == null:
		return null
	var p_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if not fleet_id.is_empty():
		var cand: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id)
		if cand != null and String(cand.owner_account_ref[Fleet.ACCT_TYPE_POS]) == p_type:
			return cand
	var fleets: Array = all_player_fleets()
	if fleets.is_empty():
		return null
	return fleets[0] as Fleet.FleetInstance


func auto_route_quote_reference(port_id: String, good_id: String) -> Dictionary:
	var base_bf: Array = good_base_price_bf(good_id)
	var m_scale_bf: Array = BigFrac.from_int(money_scale())
	var base_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(base_bf, m_scale_bf))
	var base_txt: String = format_money_raw(base_raw, HUD_SILVER_DECIMALS)
	if _world == null or port_id.is_empty():
		return {
			"tier": "fog",
			"has_bead": false,
			"bead_pct": 50,
			"price_raw": 0,
			"base_raw": base_raw,
			"base_text": base_txt,
			"label": "暫無快照（基準 %s）" % base_txt,
		}
	var sim: SingleCitySimulation = _world.get_city(port_id)
	if sim == null:
		return {
			"tier": "fog",
			"has_bead": false,
			"bead_pct": 50,
			"price_raw": 0,
			"base_raw": base_raw,
			"base_text": base_txt,
			"label": "暫無快照（基準 %s）" % base_txt,
		}
	if has_live_port_access(port_id):
		var cur_bf: Array = BigFrac.from_int_frac(sim.market().current_price(good_id))
		var cur_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(cur_bf, m_scale_bf))
		var cur_txt: String = format_money_raw(cur_raw, HUD_SILVER_DECIMALS)
		var ratio_pct: int = 50
		if base_raw > 0:
			var r_bf: Array = BigFrac.mul(BigFrac.div(cur_bf, base_bf), BigFrac.from_int(100))
			ratio_pct = clampi(BigFrac.floor_int(r_bf) - 50, 0, 100)
		return {
			"tier": "live",
			"has_bead": true,
			"bead_pct": ratio_pct,
			"price_raw": cur_raw,
			"base_raw": base_raw,
			"price_text": cur_txt,
			"base_text": base_txt,
			"label": "現價 %s 兩（基準 %s）" % [cur_txt, base_txt],
		}
	var bi_v: Variant = _built.get("broker_intel", null)
	if bi_v is BrokerIntel:
		var owner_snaps: Dictionary = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref)
		var o_snap: TraderIntel.CityMarketIntel = owner_snaps.get(port_id, null) as TraderIntel.CityMarketIntel
		if o_snap != null and o_snap.observed_tick >= 0:
			var tpd: int = maxi(1, ticks_per_day())
			var age_days: int = maxi(0, _world.current_tick() - o_snap.observed_tick) / tpd
			var is_base: bool = (o_snap.observed_tick == 0)
			if o_snap.stocks_by_good.has(good_id):
				var old_bf: Array = o_snap.current_price_big(good_id)
				if not old_bf.is_empty():
					var old_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(old_bf, m_scale_bf))
					var old_txt: String = format_money_raw(old_raw, HUD_SILVER_DECIMALS)
					var lbl_txt: String = ""
					if is_base:
						lbl_txt = ("市舶舊錄 %s 兩（基準 %s）" % [old_txt, base_txt]) if age_days <= 0 else ("舊錄 %s 兩（%d 日前　基準 %s）" % [old_txt, age_days, base_txt])
					else:
						lbl_txt = ("舊情 %s 兩（當日 · 基準 %s）" % [old_txt, base_txt]) if age_days <= 0 else ("舊情 %s 兩（%d 日前 · 基準 %s）" % [old_txt, age_days, base_txt])
					return {
						"tier": "baseline" if is_base else "delayed",
						"is_baseline": is_base,
						"has_bead": false,
						"bead_pct": 50,
						"age_days": age_days,
						"price_raw": old_raw,
						"base_raw": base_raw,
						"price_text": old_txt,
						"base_text": base_txt,
						"label": lbl_txt,
					}
	return {
		"tier": "fog",
		"has_bead": false,
		"bead_pct": 50,
		"price_raw": 0,
		"base_raw": base_raw,
		"base_text": base_txt,
		"label": "暫無快照（基準 %s）" % base_txt,
	}


func _estimate_leg_voyage_ticks(fl: Fleet.FleetInstance, from_pid: String, to_pid: String) -> int:
	if _world == null or from_pid.is_empty() or to_pid.is_empty() or from_pid == to_pid:
		return 0
	var sc: SeaChart = _world.sea_chart()
	var rt_r: Dictionary = sc.shortest_route(from_pid, to_pid)
	if not bool(rt_r.get("ok", false)):
		return 0
	var rt_d: Dictionary = rt_r["route"] as Dictionary
	var dist_bf: Array = BigFrac.from_int_frac(rt_d["total"] as PackedInt64Array)
	var spd_if: PackedInt64Array = fl.effective_speed_cells_per_tick()
	var spd_bf: Array = BigFrac.from_int_frac(spd_if) if spd_if[0] > 0 else BigFrac.make_ints(1, 2)
	var min_v: int = int(_world.config().get("min_voyage_ticks", 1))
	return maxi(min_v, BigFrac.ceil_int(BigFrac.div(dist_bf, spd_bf)))


func compute_auto_route_loop_metrics(fleet_id: String, stop_port_ids: Array) -> Dictionary:
	var out: Dictionary = {
		"loop_total_days": -1,
		"loop_total_ticks": 0,
		"loop_sailor_wages_raw": 0,
		"loop_lighterage_fee_raw": 0,
		"has_lighterage_delay": false,
		"lighterage_extra_ticks": 0,
		"leg_days_by_stop": [],
	}
	if _world == null or stop_port_ids.is_empty():
		return out
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return out
	var tpd: int = maxi(1, ticks_per_day())
	var stay_ticks: int = int(_world.config().get("port_min_stay_ticks", 8))
	var lt_mgr: HarborLighterage = _world.harbor_lighterage_manager()
	var deep_cap: PackedInt64Array = IntFrac.zero()
	var has_deep: bool = false
	for sh_v in fl.ships:
		var sh: Dictionary = sh_v as Dictionary
		var st_d: Dictionary = sh.get("ship_type", {}) as Dictionary
		if String(st_d.get("draft_class", sh.get("draft_class", ""))) == HarborLighterage.DEPTH_DEEP:
			has_deep = true
			var cap_v: Variant = st_d.get("cargo_capacity", sh.get("cargo_capacity", IntFrac.zero()))
			deep_cap = IntFrac.add(deep_cap, cap_v as PackedInt64Array)
	var leg_days: Array = []
	var total_ticks: int = 0
	var total_lt_raw: int = 0
	var total_lt_extra_ticks: int = 0
	var n: int = stop_port_ids.size()
	for i in range(n):
		var cur_pid: String = String(stop_port_ids[i])
		var prev_pid: String = String(stop_port_ids[(i - 1 + n) % n])
		var v_ticks: int = _estimate_leg_voyage_ticks(fl, prev_pid, cur_pid) if n >= 2 else 0
		leg_days.append(maxi(1, (v_ticks + tpd - 1) / tpd) if v_ticks > 0 else 0)
		if n >= 2:
			var lt_extra_ticks: int = 0
			if lt_mgr != null and lt_mgr.is_enabled() and has_deep and city_harbor_depth(cur_pid) == "shallow":
				var lt_est: Dictionary = lt_mgr.estimate_arrival_penalty(true, deep_cap, cur_pid)
				if not lt_est.has("error"):
					total_lt_raw += int(lt_est.get("fee_raw", 0))
					lt_extra_ticks = int(lt_est.get("extra_ticks", 0))
					total_lt_extra_ticks += lt_extra_ticks
			total_ticks += v_ticks + maxi(stay_ticks, lt_extra_ticks)
	out["leg_days_by_stop"] = leg_days
	out["has_lighterage_delay"] = total_lt_extra_ticks > 0
	out["lighterage_extra_ticks"] = total_lt_extra_ticks
	if n >= 2:
		var total_days: int = maxi(1, (total_ticks + tpd - 1) / tpd)
		var daily_wage_bf: Array = BigFrac.from_int_frac(fl.crew_wage_per_day)
		var daily_wage_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(daily_wage_bf, BigFrac.from_int(money_scale())))
		out["loop_total_days"] = total_days
		out["loop_total_ticks"] = total_ticks
		out["loop_sailor_wages_raw"] = maxi(0, daily_wage_raw * total_days)
		out["loop_lighterage_fee_raw"] = maxi(0, total_lt_raw)
	return out


func list_auto_route_templates(exclude_fleet_id: String = "") -> Array:
	var out: Array = []
	for t_v in _saved_auto_route_templates:
		if t_v is Dictionary:
			var dup: Dictionary = (t_v as Dictionary).duplicate(true)
			var spec_v: Variant = dup.get("spec", null)
			if spec_v is Dictionary and (spec_v as Dictionary).has("templates"):
				(spec_v as Dictionary).erase("templates")
			out.append(dup)
	if _world != null:
		for pf_v in all_player_fleets():
			var pf: Fleet.FleetInstance = pf_v
			if pf.fleet_id == exclude_fleet_id:
				continue
			var insp: Dictionary = _world.inspect_player_auto_route(pf.fleet_id)
			if bool(insp.get("ok", false)) and bool(insp.get("has_route", false)):
				var ar_d: Dictionary = insp["auto_route"] as Dictionary
				var st_names: PackedStringArray = PackedStringArray()
				for s_v in (ar_d.get("stops", []) as Array):
					st_names.append(node_name_zh(String((s_v as Dictionary).get("port_id", ""))))
				out.append({
					"template_id": "fleet:%s" % pf.fleet_id,
					"source": "fleet",
					"name": "複製他隊：%s（%s）" % [fleet_display_name(pf), " → ".join(st_names)],
					"fleet_id": pf.fleet_id,
					"spec": build_fleet_auto_route_ui_data(pf.fleet_id, false),
				})
	return out


func save_auto_route_template(tpl_name: String, draft_spec: Dictionary) -> Dictionary:
	var nm: String = tpl_name.strip_edges()
	if nm.is_empty():
		return {"ok": false, "error": "範本名稱不可為空"}
	var stops: Array = draft_spec.get("stops", []) as Array
	if stops.size() < AutoRoute.MIN_ROUTE_STOPS:
		return {"ok": false, "error": "至少需要 %d 個停靠站才可儲存範本" % AutoRoute.MIN_ROUTE_STOPS}
	_auto_route_template_seq += 1
	var tid: String = "tpl_%d" % _auto_route_template_seq
	var entry: Dictionary = {
		"template_id": tid,
		"source": "saved",
		"name": nm,
		"spec": {
			"route_name": nm,
			"auto_repair_enabled": bool(draft_spec.get("auto_repair_enabled", true)),
			"auto_repair_threshold_pct": int(draft_spec.get("auto_repair_threshold_pct", 70)),
			"auto_repair_target_pct": int(draft_spec.get("auto_repair_target_pct", 100)),
			"crew_refill_mode": String(draft_spec.get("crew_refill_mode", AutoRoute.CREW_REFILL_MIN)),
			"auto_refill_armory": bool(draft_spec.get("auto_refill_armory", false)),
			"armory_max_price_text": String(draft_spec.get("armory_max_price_text", "90.00")),
			"account_cash_reserve_floor_text": String(draft_spec.get("account_cash_reserve_floor_text", "0.00")),
			"auto_pause_on_empty_loops": bool(draft_spec.get("auto_pause_on_empty_loops", default_auto_pause_on_empty_loops())),
			"empty_loop_pause_threshold": int(draft_spec.get("empty_loop_pause_threshold", 2)),
			"stalled_loops_stop_loss_threshold": maxi(0, int(draft_spec.get("stalled_loops_stop_loss_threshold", 0))),
			"stalled_loops_action": String(draft_spec.get("stalled_loops_action", AutoRoute.DEFAULT_STALLED_ACTION)),
			"combat_doctrine": String(draft_spec.get("combat_doctrine", AutoRoute.DEFAULT_COMBAT_DOCTRINE)),
			"stops": stops.duplicate(true),
		},
	}
	_saved_auto_route_templates.append(entry)
	return {"ok": true, "template_id": tid, "message": "已儲存航線範本「%s」" % nm}


func delete_auto_route_template(tpl_id: String) -> Dictionary:
	for i in range(_saved_auto_route_templates.size()):
		if String((_saved_auto_route_templates[i] as Dictionary).get("template_id", "")) == tpl_id:
			_saved_auto_route_templates.remove_at(i)
			return {"ok": true}
	return {"ok": false, "error": "找不到指定範本"}


func execute_reset_auto_route_pnl(fleet_id: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var res: Dictionary = _world.reset_player_auto_route_pnl(fleet_id)
	if not bool(res.get("ok", false)):
		return {"ok": false, "error": "尚無自動航線統計可重置"}
	return {"ok": true, "message": "已重置本航線累計損益統計"}


const AUTO_ROUTE_DEFAULT_BUY_MARKUP_PCT: int = 115
const AUTO_ROUTE_DEFAULT_BUY_QTY_MIN: int = 15
const AUTO_ROUTE_DEFAULT_BUY_QTY_MAX: int = 30
const AUTO_ROUTE_DEFAULT_BUY_CAP_DIVISOR: int = 10


func known_market_price_raw_for_port(port_id: String, good_id: String) -> int:
	if _world == null or port_id.is_empty() or good_id.is_empty():
		return -1
	var ref_d: Dictionary = auto_route_quote_reference(port_id, good_id)
	var tier: String = String(ref_d.get("tier", "fog"))
	if tier == "fog":
		return -1
	var px_raw: int = int(ref_d.get("price_raw", -1))
	return px_raw if px_raw > 0 else -1


func suggest_auto_route_buy_limit_text(port_id: String, good_id: String) -> String:
	var m_scale: int = maxi(1, money_scale())
	var ref_raw: int = known_market_price_raw_for_port(port_id, good_id)
	if ref_raw <= 0:
		ref_raw = BigFrac.round_half_to_even_int(BigFrac.mul(good_base_price_bf(good_id), BigFrac.from_int(m_scale)))
	if ref_raw <= 0:
		ref_raw = 10 * m_scale
	var sug_raw: int = maxi(1, (ref_raw * AUTO_ROUTE_DEFAULT_BUY_MARKUP_PCT + 99) / 100)
	return format_money_raw(sug_raw, HUD_SILVER_DECIMALS)


func default_auto_route_buy_qty_units(fleet_id: String) -> int:
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return clampi(20, AUTO_ROUTE_DEFAULT_BUY_QTY_MIN, AUTO_ROUTE_DEFAULT_BUY_QTY_MAX)
	var cap_int: int = BigFrac.floor_int(BigFrac.from_int_frac(fl.total_cargo_capacity))
	var q: int = cap_int / maxi(1, AUTO_ROUTE_DEFAULT_BUY_CAP_DIVISOR)
	return clampi(q, AUTO_ROUTE_DEFAULT_BUY_QTY_MIN, AUTO_ROUTE_DEFAULT_BUY_QTY_MAX)


const AUTO_ROUTE_SMART_QTY_MIN_UNITS: int = 5
const AUTO_ROUTE_SMART_KNOWN_SINGLE_GOOD_CAP_PCT: int = 50
const AUTO_ROUTE_SMART_FOG_CAP_PCT: int = 18
const AUTO_ROUTE_SMART_FALLBACK_LOOP_DAYS: int = 7
const AUTO_ROUTE_SPECIALTY_FILL_SAFE_PCT: int = 90
const AUTO_ROUTE_WORKSHOP_RAW_RESERVE_DAYS: int = 10


## G13／G39-W1B：讀取港口商品已知日耗（在場取即時，非在場取 broker_intel 快照含第 0 天基準快照，嚴禁偷窺非在場港即時日耗）。
func known_port_daily_consumption_bf(port_id: String, good_id: String) -> Dictionary:
	if _world == null or port_id.is_empty() or good_id.is_empty():
		return {"known": false, "tier": "fog", "daily_bf": BigFrac.zero(), "age_days": -1}
	if has_live_port_access(port_id):
		var sim: SingleCitySimulation = _world.get_city(port_id)
		if sim != null:
			var dc_v: Variant = sim.market().daily_consumption.get(good_id, null)
			var daily_bf: Array = BigFrac.from_int_frac(dc_v as PackedInt64Array) if (dc_v is PackedInt64Array) else BigFrac.zero()
			return {"known": true, "tier": "live", "daily_bf": daily_bf, "age_days": 0, "is_baseline": false}
	var bi_v: Variant = _built.get("broker_intel", null)
	if bi_v is BrokerIntel:
		var owner_snaps: Dictionary = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref)
		var snap: TraderIntel.CityMarketIntel = owner_snaps.get(port_id, null) as TraderIntel.CityMarketIntel
		if snap != null and snap.observed_tick >= 0:
			var tpd: int = maxi(1, ticks_per_day())
			var age_days: int = maxi(0, _world.current_tick() - snap.observed_tick) / tpd
			var bf_val: Array = snap.true_consumption_of(good_id)
			if bf_val.is_empty():
				bf_val = snap.consumption_of(good_id)
			return {
				"known": true,
				"tier": "baseline" if snap.observed_tick == 0 else "delayed",
				"daily_bf": bf_val,
				"age_days": age_days,
				"is_baseline": (snap.observed_tick == 0),
			}
	return {"known": false, "tier": "fog", "daily_bf": BigFrac.zero(), "age_days": -1, "is_baseline": false}


## G13／G39-W1B：買入「智能配額」純整數計算（依即時或牙行／市舶舊錄日耗與往返天數計算，無本地需求者提示保守試探）。
func suggest_auto_route_smart_buy_qty(fleet_id: String, stops: Array, stop_idx: int, good_id: String) -> Dictionary:
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null or good_id.is_empty():
		return {"ok": false, "qty_units": AUTO_ROUTE_SMART_QTY_MIN_UNITS, "tier": "fog", "message": "無法計算配額"}
	var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
	var sp_if: PackedInt64Array = good_cargo_space(good_id)
	var unit_sp_bf: Array = BigFrac.from_int_frac(sp_if) if (sp_if.size() >= 2 and int(sp_if[0]) > 0) else BigFrac.from_int(1)
	var max_hold_units: int = maxi(AUTO_ROUTE_SMART_QTY_MIN_UNITS, BigFrac.floor_int(BigFrac.div(cap_bf, unit_sp_bf)))

	var stop_pids: Array = []
	for s_v in stops:
		stop_pids.append(String((s_v as Dictionary).get("port_id", "")))
	var loop_days: int = AUTO_ROUTE_SMART_FALLBACK_LOOP_DAYS
	if stop_pids.size() >= 2:
		var lm: Dictionary = compute_auto_route_loop_metrics(fl.fleet_id, stop_pids)
		var d_val: int = int(lm.get("loop_total_days", -1))
		if d_val > 0:
			loop_days = d_val

	var n: int = stops.size()
	var target_pid: String = ""
	var target_info: Dictionary = {}
	if n >= 2:
		# 優先序 1：後續站點中有賣出／卸棧此貨且具快照
		for step in range(1, n):
			var idx: int = (stop_idx + step) % n
			var st: Dictionary = stops[idx] as Dictionary
			var pid: String = String(st.get("port_id", ""))
			var handles_good: bool = false
			for a_v in (st.get("actions", []) as Array):
				var act: Dictionary = a_v as Dictionary
				var atype: String = String(act.get("action_type", ""))
				if (atype == AutoRoute.ACTION_SELL_TO_MARKET or atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE) and String(act.get("good_id", "")) == good_id:
					handles_good = true
					break
			if handles_good:
				var info1: Dictionary = known_port_daily_consumption_bf(pid, good_id)
				if bool(info1.get("known", false)):
					target_pid = pid
					target_info = info1
					break
		# 優先序 2：緊鄰下一站具快照
		if target_pid.is_empty():
			var next_pid: String = String((stops[(stop_idx + 1) % n] as Dictionary).get("port_id", ""))
			var info2: Dictionary = known_port_daily_consumption_bf(next_pid, good_id)
			if bool(info2.get("known", false)):
				target_pid = next_pid
				target_info = info2
		# 優先序 3：其餘後續站點任一具快照
		if target_pid.is_empty():
			for step in range(2, n):
				var idx3: int = (stop_idx + step) % n
				var pid3: String = String((stops[idx3] as Dictionary).get("port_id", ""))
				var info3: Dictionary = known_port_daily_consumption_bf(pid3, good_id)
				if bool(info3.get("known", false)):
					target_pid = pid3
					target_info = info3
					break

	if not target_pid.is_empty() and bool(target_info.get("known", false)):
		var daily_bf: Array = target_info.get("daily_bf", BigFrac.zero()) as Array
		var demand_units: int = BigFrac.floor_int(BigFrac.mul(daily_bf, BigFrac.from_int(loop_days)))
		var safe_cap_bf: Array = BigFrac.mul(cap_bf, BigFrac.make_ints(AUTO_ROUTE_SMART_KNOWN_SINGLE_GOOD_CAP_PCT, 100))
		var cap_limit: int = maxi(1, BigFrac.floor_int(BigFrac.div(safe_cap_bf, unit_sp_bf)))
		var qty: int = clampi(mini(demand_units, cap_limit), AUTO_ROUTE_SMART_QTY_MIN_UNITS, max_hold_units)
		var tier_s: String = String(target_info.get("tier", "live"))
		var age_d: int = int(target_info.get("age_days", 0))
		var tier_zh: String = "即時"
		if tier_s == "baseline":
			tier_zh = "市舶舊錄" if age_d <= 0 else ("舊錄（%d 日前）" % age_d)
		elif tier_s != "live":
			tier_zh = "當日快照" if age_d <= 0 else ("%d 日前舊情" % age_d)
		return {
			"ok": true,
			"qty_units": qty,
			"tier": tier_s,
			"target_port_id": target_pid,
			"loop_days": loop_days,
			"demand_units": demand_units,
			"cap_limit_units": cap_limit,
			"message": "已依%s（%s）日耗與 %d 日往返試算配額：%d 件" % [node_name_zh(target_pid), tier_zh, loop_days, qty],
		}

	var fog_cap_bf: Array = BigFrac.mul(cap_bf, BigFrac.make_ints(AUTO_ROUTE_SMART_FOG_CAP_PCT, 100))
	var fog_units: int = BigFrac.floor_int(BigFrac.div(fog_cap_bf, unit_sp_bf))
	var qty_fog: int = clampi(fog_units, AUTO_ROUTE_SMART_QTY_MIN_UNITS, max_hold_units)
	return {
		"ok": true,
		"qty_units": qty_fog,
		"tier": "fog",
		"target_port_id": "",
		"loop_days": loop_days,
		"message": "目標港暫無日耗快照，已採保守艙容配額：%d 件" % qty_fog,
	}


## G13：計算本城自家工坊對指定原料之每日需求量與 10 日保留底線（無條件進位純整數）。
func player_workshop_raw_material_daily_demand(city_id: String, good_id: String) -> Dictionary:
	var zero_out: Dictionary = {
		"has_demand": false,
		"daily_bf": BigFrac.zero(),
		"daily_text": "0",
		"reserve_days": AUTO_ROUTE_WORKSHOP_RAW_RESERVE_DAYS,
		"reserve_units": 0,
	}
	if _world == null or city_id.is_empty() or good_id.is_empty():
		return zero_out
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return zero_out
	var q_scale: int = maxi(1, qty_scale())
	var total_bf: Array = BigFrac.zero()
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if not _is_player_owner_acct(ws.owner_account):
			continue
		var eff_max: int = ws.effective_max_workers()
		if ws.is_mothballed or eff_max <= 0 or ws.max_workers <= 0:
			continue
		var w_cnt: int = ws.active_workers if ws.active_workers > 0 else eff_max
		for row_v in ws.full_input_demands:
			var row: Array = row_v as Array
			if row.size() < 2 or String(row[0]) != good_id:
				continue
			var full_raw: int = int(row[1])
			var req_bf: Array = BigFrac.mul(
				BigFrac.make_ints(full_raw, q_scale),
				BigFrac.make_ints(w_cnt, ws.max_workers)
			)
			total_bf = BigFrac.add(total_bf, req_bf)
	if BigFrac.is_zero(total_bf):
		return zero_out
	var reserve_units: int = maxi(1, BigFrac.ceil_int(BigFrac.mul(total_bf, BigFrac.from_int(AUTO_ROUTE_WORKSHOP_RAW_RESERVE_DAYS))))
	return {
		"has_demand": true,
		"daily_bf": total_bf,
		"daily_text": _format_trimmed_big_frac(total_bf, 1),
		"reserve_days": AUTO_ROUTE_WORKSHOP_RAW_RESERVE_DAYS,
		"reserve_units": reserve_units,
	}


## G13：一鍵買入當地特產時，依船隊總艙容安全比例與各特產單件體積均分合理件數（確保總佔艙絕不超載）。
func suggest_auto_route_specialty_split_qtys(fleet_id: String, specialty_good_ids: Array) -> Dictionary:
	var out: Dictionary = {}
	if specialty_good_ids.is_empty():
		return out
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return out
	var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
	var cap_int: int = maxi(1, BigFrac.floor_int(cap_bf))
	var safe_bf: Array = BigFrac.mul(cap_bf, BigFrac.make_ints(AUTO_ROUTE_SPECIALTY_FILL_SAFE_PCT, 100))
	var cnt: int = specialty_good_ids.size()
	var share_bf: Array = BigFrac.div(safe_bf, BigFrac.from_int(cnt))
	var total_cells: int = 0
	for g_v in specialty_good_ids:
		var gid: String = String(g_v)
		var sp_if: PackedInt64Array = good_cargo_space(gid)
		var unit_sp_bf: Array = BigFrac.from_int_frac(sp_if) if (sp_if.size() >= 2 and int(sp_if[0]) > 0) else BigFrac.from_int(1)
		var q: int = maxi(1, BigFrac.floor_int(BigFrac.div(share_bf, unit_sp_bf)))
		out[gid] = q
		total_cells += cargo_stack_cells_units(gid, q)
	# 防呆收斂：因無條件進位若總格數略超總艙容，逐輪從件數最多者扣減 1 件
	var guard: int = 0
	while total_cells > cap_int and guard < 2000:
		guard += 1
		var max_gid: String = ""
		var max_q: int = 1
		for g_v in specialty_good_ids:
			var gid2: String = String(g_v)
			var q2: int = int(out.get(gid2, 1))
			if q2 > max_q:
				max_q = q2
				max_gid = gid2
		if max_gid.is_empty():
			break
		var old_c: int = cargo_stack_cells_units(max_gid, max_q)
		var new_q: int = max_q - 1
		out[max_gid] = new_q
		var new_c: int = cargo_stack_cells_units(max_gid, new_q)
		total_cells -= (old_c - new_c)
	return out


## G13：自動航線互動縮小海圖用之 18 港靜態座標與水深／設棧清單。
func sea_map_port_nodes_for_autoroute() -> Array:
	var out: Array = []
	if _world == null:
		return out
	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		out.append({
			"city_id": cid,
			"name_zh": node_name_zh(cid),
			"pixel_pos": node_pixel_pos(cid),
			"harbor_depth": city_harbor_depth(cid),
			"has_warehouse": _world.get_player_warehouse(cid, _player_id) != null,
		})
	return out


func describe_auto_route_pause_reason(fl: Fleet.FleetInstance, ar_d: Dictionary) -> String:
	var reason_s: String = String(ar_d.get("last_pause_reason", "")).strip_edges()
	if reason_s.is_empty():
		return ""
	if reason_s == AutoRoute.PAUSE_REASON_STUCK_CREW:
		return "水手不足且無法募齊，請於酒館補員後再啟航"
	if reason_s == AutoRoute.PAUSE_REASON_STUCK_HULL:
		return "船體損壞過重待修，請先入塢修繕後再啟航"
	if reason_s == AutoRoute.PAUSE_REASON_EMPTY_LOOPS:
		var stops: Array = ar_d.get("stops", []) as Array
		var m_scale: int = maxi(1, money_scale())
		for st_v in stops:
			var st: Dictionary = st_v as Dictionary
			var pid: String = String(st.get("port_id", ""))
			var p_zh: String = node_name_zh(pid)
			var sim: SingleCitySimulation = _world.get_city(pid) if _world != null else null
			for a_v in (st.get("actions", []) as Array):
				var act: Dictionary = a_v as Dictionary
				var atype: String = String(act.get("action_type", ""))
				var gid: String = String(act.get("good_id", ""))
				var g_zh: String = good_name_zh(gid)
				if atype == AutoRoute.ACTION_BUY_FROM_MARKET:
					var lim_v: Variant = act.get("price_limit", null)
					var spot_r: int = known_market_price_raw_for_port(pid, gid)
					if lim_v != null and spot_r > 0:
						var lim_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(BigFrac.from_variant(lim_v), BigFrac.from_int(m_scale)))
						if lim_raw < spot_r:
							return "%s買入「%s」限價 %s 低於市價 %s" % [
								p_zh, g_zh,
								format_money_raw(lim_raw, HUD_SILVER_DECIMALS),
								format_money_raw(spot_r, HUD_SILVER_DECIMALS),
							]
					if sim != null and sim.market().max_buyable_quantity(gid) <= 0:
						return "%s「%s」港內無貨可買" % [p_zh, g_zh]
				elif atype == AutoRoute.ACTION_SELL_TO_MARKET and bool(act.get("protect_cost_basis", false)):
					if fl != null and fl.cargo_hold.quantity_of(gid) > 0:
						return "%s賣出「%s」疑被保本保護擋住" % [p_zh, g_zh]
		return "連續空跑未成交，請調整限價或出清壓艙餘貨"
	var low_r: String = reason_s.to_lower()
	if low_r.begins_with("auto_route error") or low_r.begins_with("auto_route depart error"):
		if "hull" in low_r:
			return "船體損壞過重無法離港，請先入塢修繕"
		if "crew" in low_r:
			return "水手不足無法離港，請先至酒館補員"
		if "valueerror" in low_r:
			return "排程數量零頭不足 1 整件或參數異常，請重新儲存航線"
		return "排程執行遇到異常，請檢視各站買賣設定與船艙餘貨後重新啟用"
	return reason_s


func build_auto_route_diagnostic_zh(fleet_id: String = "") -> String:
	if _world == null or not is_ready():
		return "尚未進入航海世界，無法進行航線診斷。"
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return "找不到指定船隊，請先於右側船隊欄選取船隊。"
	var insp: Dictionary = _world.inspect_player_auto_route(fl.fleet_id)
	if not bool(insp.get("ok", false)) or not bool(insp.get("has_route", false)):
		return "此船隊尚未建立自動航線：請先加入至少 2 座停靠港並排入買進與賣出或卸棧動作。"
	var ar_d: Dictionary = insp.get("auto_route", {}) as Dictionary
	var lines: PackedStringArray = PackedStringArray()
	var pause_zh: String = describe_auto_route_pause_reason(fl, ar_d)
	if not pause_zh.is_empty():
		lines.append("停航原因：%s" % pause_zh)
	var stops: Array = ar_d.get("stops", []) as Array
	var scheduled_goods: Dictionary = _auto_route_exit_goods_set(ar_d)
	var has_sell_or_unload: bool = not scheduled_goods.is_empty()
	for i in range(stops.size()):
		var st: Dictionary = stops[i] as Dictionary
		var p_zh: String = node_name_zh(String(st.get("port_id", "")))
		var acts: Array = st.get("actions", []) as Array
		if acts.is_empty():
			lines.append("第 %d 站「%s」未設定任何買賣或裝卸動作，建議補齊排程。" % [i + 1, p_zh])
	if not has_sell_or_unload:
		lines.append("整條航線未設定任何賣出或卸棧動作，船艙裝滿後將無限空轉，請於目的港新增賣出或卸棧。")
	var non_route_names: PackedStringArray = PackedStringArray()
	for gid_k in fl.cargo_hold.list_active_goods():
		var gs: String = String(gid_k)
		if int(fl.cargo_hold.quantity_of(gs)) > 0 and not scheduled_goods.has(gs):
			non_route_names.append(good_name_zh(gs))
	if not non_route_names.is_empty():
		lines.append("船艙尚有非排程餘貨（%s），可能佔滿艙容導致無法採買；建議先卸入商棧或市價出清。" % "、".join(non_route_names))
	var e_loops: int = int(ar_d.get("consecutive_empty_loops", 0))
	if e_loops >= empty_loop_warn_threshold():
		lines.append("已連續 %d 圈未成交，建議放寬限價、檢查港內庫存或出清壓艙餘貨。" % e_loops)
	if lines.is_empty():
		lines.append("目前航線結構正常，未發現明顯缺漏或阻塞。")
	return "；".join(lines)


func _format_effective_tax_pct_text(port_id: String) -> String:
	if _world == null:
		return "0.00%"
	var sim: SingleCitySimulation = _world.get_city(port_id)
	if sim == null:
		return "0.00%"
	var tax_if: PackedInt64Array = sim.market().effective_trade_tax_rate(_player_account_ref)
	var pct_bf: Array = BigFrac.mul(BigFrac.from_int_frac(tax_if), BigFrac.from_int(10000))
	var bps_int: int = BigFrac.round_half_to_even_int(pct_bf)
	return "%d.%02d%%" % [bps_int / 100, absi(bps_int % 100)]


func build_fleet_auto_route_ui_data(fleet_id: String = "", include_templates: bool = true) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "error": "本號目前無可用船隊"}

	var rules: Dictionary = _world.player_industry_rules()
	var ar_cfg: Dictionary = rules.get("auto_route", {}) as Dictionary
	var def_thr: int = int(ar_cfg.get("default_repair_threshold_pct", 70))
	var def_tgt: int = int(ar_cfg.get("default_repair_target_pct", 100))
	var def_crew_mode: String = String(ar_cfg.get("default_crew_refill_mode", AutoRoute.CREW_REFILL_MIN))
	var def_armory_en: bool = bool(ar_cfg.get("default_auto_refill_armory", false))
	var def_armory_px_raw: int = int(ar_cfg.get("default_armory_max_price_raw", AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW))
	var def_empty_thr: int = int(ar_cfg.get("default_empty_loop_pause_threshold", AutoRoute.DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD))
	var def_auto_pause_empty: bool = bool(ar_cfg.get("default_auto_pause_on_empty_loops", false))
	var def_doctrine: String = String(ar_cfg.get("default_combat_doctrine", AutoRoute.DEFAULT_COMBAT_DOCTRINE))
	var def_cash_floor_raw: int = int(ar_cfg.get("default_account_cash_reserve_floor_raw", 0))
	var def_min_margin_bps: int = int(ar_cfg.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS))

	var card: Dictionary = build_fleet_sidebar_card_data(fl)
	var detail: Dictionary = build_fleet_status_detail(fl)
	var insp: Dictionary = _world.inspect_player_auto_route(fl.fleet_id)
	var has_route: bool = bool(insp.get("ok", false)) and bool(insp.get("has_route", false))
	var qs: int = maxi(1, qty_scale())

	var route_name: String = _auto_route_default_name(fl)
	var enabled: bool = false
	var activated_day: int = AutoRoute.UNSET_ACTIVATED_DAY
	var active_days: int = 0
	var cur_stop_idx: int = 0
	var cur_target_port_id: String = ""
	var cur_target_port_zh: String = "—"
	var auto_repair_enabled: bool = true
	var thr_pct: int = def_thr
	var tgt_pct: int = def_tgt
	var crew_refill_mode: String = def_crew_mode
	var auto_refill_armory: bool = def_armory_en
	var armory_max_price_raw: int = def_armory_px_raw
	var account_cash_reserve_floor_raw: int = def_cash_floor_raw
	var auto_pause_on_empty_loops: bool = def_auto_pause_empty
	var empty_loop_pause_threshold: int = def_empty_thr
	var def_stalled_thr: int = int(ar_cfg.get("default_stalled_loops_stop_loss_threshold", AutoRoute.DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD))
	var stalled_loops_stop_loss_threshold: int = def_stalled_thr
	var stalled_loops_action: String = AutoRoute.DEFAULT_STALLED_ACTION
	var consecutive_stalled_sell_loops: int = 0
	var stop_loss_active: bool = false
	var combat_doctrine: String = def_doctrine
	var smart_hold_reserve: bool = true
	var consecutive_empty_loops: int = 0
	var last_pause_reason: String = ""
	var pnl_bucket: Dictionary = AutoRoute.empty_route_pnl_bucket()
	var ui_stops: Array = []
	var recent_logs: Array = []

	if has_route and (insp.get("auto_route", null) is Dictionary):
		var ar_d: Dictionary = insp["auto_route"] as Dictionary
		var raw_nm: String = String(ar_d.get("route_name", "")).strip_edges()
		if not raw_nm.is_empty():
			route_name = raw_nm
		enabled = bool(ar_d.get("enabled", false))
		activated_day = int(ar_d.get("activated_day", AutoRoute.UNSET_ACTIVATED_DAY))
		if activated_day > 0:
			active_days = maxi(0, _world.active_round_index() - activated_day)
		cur_stop_idx = int(ar_d.get("current_stop_index", 0))
		cur_target_port_id = String(ar_d.get("current_target_port_id", ""))
		cur_target_port_zh = node_name_zh(cur_target_port_id) if not cur_target_port_id.is_empty() else "—"
		auto_repair_enabled = bool(ar_d.get("auto_repair_enabled", true))
		thr_pct = _auto_route_ratio_to_pct(ar_d.get("auto_repair_threshold_ratio", null), def_thr)
		tgt_pct = _auto_route_ratio_to_pct(ar_d.get("auto_repair_target_ratio", null), def_tgt)
		crew_refill_mode = String(ar_d.get("crew_refill_mode", def_crew_mode))
		auto_refill_armory = bool(ar_d.get("auto_refill_armory", def_armory_en))
		armory_max_price_raw = int(ar_d.get("armory_max_price_raw", def_armory_px_raw))
		account_cash_reserve_floor_raw = int(ar_d.get("account_cash_reserve_floor_raw", def_cash_floor_raw))
		auto_pause_on_empty_loops = bool(ar_d.get("auto_pause_on_empty_loops", def_auto_pause_empty))
		empty_loop_pause_threshold = maxi(1, int(ar_d.get("empty_loop_pause_threshold", def_empty_thr)))
		stalled_loops_stop_loss_threshold = maxi(0, int(ar_d.get("stalled_loops_stop_loss_threshold", def_stalled_thr)))
		stalled_loops_action = String(ar_d.get("stalled_loops_action", AutoRoute.DEFAULT_STALLED_ACTION))
		consecutive_stalled_sell_loops = int(ar_d.get("consecutive_stalled_sell_loops", 0))
		stop_loss_active = bool(ar_d.get("stop_loss_active", false))
		combat_doctrine = String(ar_d.get("combat_doctrine", def_doctrine))
		smart_hold_reserve = bool(ar_d.get("smart_hold_reserve", true))
		consecutive_empty_loops = int(ar_d.get("consecutive_empty_loops", 0))
		last_pause_reason = String(ar_d.get("last_pause_reason", ""))
		if ar_d.get("route_pnl_bucket", null) is Dictionary:
			pnl_bucket = (ar_d["route_pnl_bucket"] as Dictionary).duplicate(true)
		recent_logs = format_auto_route_recent_logs(ar_d.get("recent_logs", []) as Array)

		var raw_stops: Array = ar_d.get("stops", []) as Array
		for s_idx in range(raw_stops.size()):
			var st: Dictionary = raw_stops[s_idx] as Dictionary
			var pid: String = String(st.get("port_id", ""))
			var depth: String = city_harbor_depth(pid)
			var ui_actions: Array = []
			for a_v in (st.get("actions", []) as Array):
				var act: Dictionary = a_v as Dictionary
				var gid: String = String(act.get("good_id", ""))
				var q_raw_v: Variant = act.get("quantity_raw", null)
				var fq_raw_v: Variant = act.get("fixed_qty_raw", null)
				var raw_mode: String = String(act.get("mode", AutoRoute.ACTION_MODE_LEGACY))
				var fill_v: Variant = act.get("fill_up_to_qty_raw", null)
				var keep_v: Variant = act.get("keep_floor_qty_raw", null)
				var eff_mode: String = raw_mode
				if eff_mode.is_empty():
					if fill_v != null:
						eff_mode = AutoRoute.ACTION_MODE_AUTO
					elif q_raw_v == null:
						eff_mode = AutoRoute.ACTION_MODE_FULL
					else:
						eff_mode = AutoRoute.ACTION_MODE_FIXED
				var is_unlim: bool = (eff_mode == AutoRoute.ACTION_MODE_FULL)
				var eff_q_raw: Variant = fq_raw_v if fq_raw_v != null else q_raw_v
				var q_units: int = 0 if (eff_q_raw == null or eff_mode == AutoRoute.ACTION_MODE_FULL) else maxi(1, int(eff_q_raw) / qs)
				var tgt_raw_i: int = int(act.get("target_stock_raw", 0))
				if tgt_raw_i <= 0 and fill_v != null:
					tgt_raw_i = int(fill_v)
				ui_actions.append({
					"action_type": String(act.get("action_type", AutoRoute.ACTION_BUY_FROM_MARKET)),
					"good_id": gid,
					"good_name_zh": good_name_zh(gid),
					"mode": eff_mode,
					"unlimited_qty": is_unlim,
					"qty_units": q_units,
					"safety_days": int(act.get("safety_days", 0)),
					"target_stock_units": maxi(0, tgt_raw_i / qs),
					"price_limit_text": format_auto_route_price_limit(act.get("price_limit", null)),
					"fill_up_enabled": fill_v != null,
					"fill_up_to_units": 0 if fill_v == null else maxi(0, int(fill_v) / qs),
					"keep_floor_enabled": keep_v != null,
					"keep_floor_units": 0 if keep_v == null else maxi(0, int(keep_v) / qs),
					"protect_cost_basis": bool(act.get("protect_cost_basis", false)),
					"min_margin_bps": int(act.get("min_margin_bps", def_min_margin_bps)),
				})
			var st_specs: Array = city_specialty_goods_summary(pid)
			var st_spec_ids: Array[String] = []
			var st_spec_names: Array[String] = []
			var st_spec_names_psa: PackedStringArray = PackedStringArray()
			for ss_v in st_specs:
				var ss_d: Dictionary = ss_v as Dictionary
				var sg_id: String = String(ss_d.get("good_id", ""))
				var sg_nm: String = String(ss_d.get("name_zh", ""))
				if not sg_id.is_empty():
					st_spec_ids.append(sg_id)
				if not sg_nm.is_empty():
					st_spec_names.append(sg_nm)
					st_spec_names_psa.append(sg_nm)
			var st_demo: Dictionary = build_port_demographics_snapshot(pid)
			ui_stops.append({
				"stop_index": s_idx,
				"port_id": pid,
				"port_name_zh": node_name_zh(pid),
				"harbor_depth": depth,
				"depth_short": "深" if depth == "deep" else "淺",
				"has_warehouse": _world.get_player_warehouse(pid, _player_id) != null,
				"lighterage_warn": fl.has_deep_draft_ship and depth == "shallow",
				"effective_tax_text": _format_effective_tax_pct_text(pid),
				"tax_rate_bps": _snapshot_effective_trade_tax_bps(pid),
				"pop_total": int(st_demo["pop_total"]),
				"pop_poor": int(st_demo["pop_poor"]),
				"pop_middle": int(st_demo["pop_middle"]),
				"pop_rich": int(st_demo["pop_rich"]),
				"pop_breakdown_short_zh": String(st_demo["pop_breakdown_short_zh"]),
				"specialty_goods": st_specs,
				"specialty_good_ids": st_spec_ids,
				"specialty_names_zh": st_spec_names,
				"specialty_text_zh": "・".join(st_spec_names_psa) if not st_spec_names_psa.is_empty() else "無",
				"specialty_names_text": "、".join(st_spec_names_psa) if not st_spec_names_psa.is_empty() else "—",
				"actions": ui_actions,
			})

	var stop_pids: Array = []
	for s_v in ui_stops:
		stop_pids.append(String((s_v as Dictionary)["port_id"]))
	var loop_metrics: Dictionary = compute_auto_route_loop_metrics(fl.fleet_id, stop_pids)
	var leg_days_arr: Array = loop_metrics.get("leg_days_by_stop", []) as Array
	for i in range(ui_stops.size()):
		(ui_stops[i] as Dictionary)["leg_days_from_prev"] = int(leg_days_arr[i]) if i < leg_days_arr.size() else 0

	var last_pid: String = stop_pids[stop_pids.size() - 1] if not stop_pids.is_empty() else (String(card["current_port_id"]) if not String(card["current_port_id"]).is_empty() else _player_home_port_id)
	var port_opts: Array = []
	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		var c_depth: String = city_harbor_depth(cid)
		var c_specs: Array = city_specialty_goods_summary(cid)
		var c_spec_ids: Array[String] = []
		var c_spec_names: Array[String] = []
		var c_spec_names_psa: PackedStringArray = PackedStringArray()
		for cs_v in c_specs:
			var cs_d: Dictionary = cs_v as Dictionary
			var cg_id: String = String(cs_d.get("good_id", ""))
			var cg_nm: String = String(cs_d.get("name_zh", ""))
			if not cg_id.is_empty():
				c_spec_ids.append(cg_id)
			if not cg_nm.is_empty():
				c_spec_names.append(cg_nm)
				c_spec_names_psa.append(cg_nm)
		var c_demo: Dictionary = build_port_demographics_snapshot(cid)
		var v_ticks: int = _estimate_leg_voyage_ticks(fl, last_pid, cid)
		var tpd: int = maxi(1, ticks_per_day())
		port_opts.append({
			"city_id": cid,
			"name_zh": node_name_zh(cid),
			"depth_short": "深" if c_depth == "deep" else "淺",
			"has_warehouse": _world.get_player_warehouse(cid, _player_id) != null,
			"lighterage_warn": fl.has_deep_draft_ship and c_depth == "shallow",
			"effective_tax_text": _format_effective_tax_pct_text(cid),
			"tax_rate_bps": _snapshot_effective_trade_tax_bps(cid),
			"pop_total": int(c_demo["pop_total"]),
			"pop_poor": int(c_demo["pop_poor"]),
			"pop_middle": int(c_demo["pop_middle"]),
			"pop_rich": int(c_demo["pop_rich"]),
			"pop_breakdown_short_zh": String(c_demo["pop_breakdown_short_zh"]),
			"leg_days_from_prev": maxi(1, (v_ticks + tpd - 1) / tpd) if v_ticks > 0 else 0,
			"specialty_goods": c_specs,
			"specialty_good_ids": c_spec_ids,
			"specialty_names_zh": c_spec_names,
			"specialty_text_zh": "・".join(c_spec_names_psa) if not c_spec_names_psa.is_empty() else "無",
			"specialty_names_text": "、".join(c_spec_names_psa) if not c_spec_names_psa.is_empty() else "—",
		})

	port_opts.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da: int = int(a.get("leg_days_from_prev", 0))
		var db: int = int(b.get("leg_days_from_prev", 0))
		if da != db:
			return da < db
		return String(a.get("name_zh", "")) < String(b.get("name_zh", "")))

	var good_opts: Array = []
	for g_v in _active_goods_list:
		var g: Dictionary = g_v as Dictionary
		var gid_s: String = String(g["good_id"])
		var b_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(good_base_price_bf(gid_s), BigFrac.from_int(money_scale())))
		good_opts.append({
			"good_id": gid_s,
			"name_zh": good_name_zh(gid_s),
			"base_price_text": format_money_raw(b_raw, HUD_SILVER_DECIMALS),
		})

	var action_opts: Array = [
		{"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "label": "卸入商棧", "uses_price": false, "needs_warehouse": true},
		{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "label": "市場賣出", "uses_price": true, "needs_warehouse": false},
		{"action_type": AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "label": "商棧裝船", "uses_price": false, "needs_warehouse": true},
		{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "label": "市場買入", "uses_price": true, "needs_warehouse": false},
	]

	var fleet_list: Array = []
	for pf_v in all_player_fleets():
		var pf: Fleet.FleetInstance = pf_v
		fleet_list.append({
			"fleet_id": pf.fleet_id,
			"display_name": fleet_display_name(pf),
			"badge": fleet_status_badge(pf),
		})

	var total_cannons: int = 0
	for sh_v in fl.ships:
		total_cannons += int(((sh_v as Dictionary)["ship_type"] as Dictionary).get("cannons", 0))
	var det_int: int = BigFrac.floor_int(BigFrac.from_int_frac(fl.total_deterrence_rating))

	var c_used_bf: Array = card["cargo_used_bf"] as Array
	var c_cap_bf: Array = card["cargo_cap_bf"] as Array
	var c_used_int: int = maxi(0, BigFrac.ceil_int(c_used_bf))
	var c_cap_int: int = maxi(1, BigFrac.floor_int(c_cap_bf))
	var h_pct_int: int = clampi(int(card.get("hull_pct_int", card.get("min_hull_pct_int", 100))), 0, 100)
	return {
		"ok": true,
		"fleet_id": fl.fleet_id,
		"fleet_name": fleet_display_name(fl),
		"fleet_status": fl.status,
		"status_badge": card["badge"],
		"location_text": String(card["location_text"]),
		"hull_pct_text": String(card["hull_pct_text"]),
		"hull_pct_int": h_pct_int,
		"cargo_used_int": c_used_int,
		"cargo_cap_int": c_cap_int,
		"cargo_used_exact_text": _format_trimmed_big_frac(c_used_bf, 2),
		"cargo_text": "%d 格（限 %d）" % [c_used_int, c_cap_int],
		"crew_count": fl.total_crew,
		"min_crew": fl.total_min_crew,
		"max_crew": fl.total_max_crew,
		"cannon_count": total_cannons,
		"deterrence_int": det_int,
		"armory_pts": fl.armory_pts,
		"armory_cap": fl.armory_pts_cap,
		"has_deep_draft_ship": fl.has_deep_draft_ship,
		"has_route": has_route,
		"route_name": route_name,
		"enabled": enabled,
		"status_text": String(detail.get("auto_route_status_text", "未設定")),
		"activated_day": activated_day,
		"active_days": active_days,
		"current_stop_index": cur_stop_idx,
		"current_target_port_id": cur_target_port_id,
		"current_target_port_zh": cur_target_port_zh,
		"auto_repair_enabled": auto_repair_enabled,
		"auto_repair_threshold_pct": thr_pct,
		"auto_repair_target_pct": tgt_pct,
		"crew_refill_mode": crew_refill_mode,
		"auto_refill_armory": auto_refill_armory,
		"armory_max_price_raw": armory_max_price_raw,
		"armory_max_price_text": format_money_raw(armory_max_price_raw, HUD_SILVER_DECIMALS),
		"account_cash_reserve_floor_raw": account_cash_reserve_floor_raw,
		"account_cash_reserve_floor_text": format_money_raw(account_cash_reserve_floor_raw, HUD_SILVER_DECIMALS),
		"auto_pause_on_empty_loops": auto_pause_on_empty_loops,
		"empty_loop_pause_threshold": empty_loop_pause_threshold,
		"stalled_loops_stop_loss_threshold": stalled_loops_stop_loss_threshold,
		"stalled_loops_action": stalled_loops_action,
		"consecutive_stalled_sell_loops": consecutive_stalled_sell_loops,
		"stop_loss_active": stop_loss_active,
		"combat_doctrine": combat_doctrine,
		"smart_hold_reserve": smart_hold_reserve,
		"consecutive_empty_loops": consecutive_empty_loops,
		"last_pause_reason": last_pause_reason,
		"route_pnl_bucket": pnl_bucket,
		"loop_metrics": loop_metrics,
		"default_min_margin_bps": def_min_margin_bps,
		"templates": list_auto_route_templates(fl.fleet_id) if include_templates else [],
		"stops": ui_stops,
		"recent_logs": recent_logs,
		"port_options": port_opts,
		"good_options": good_opts,
		"action_options": action_opts,
		"fleet_list": fleet_list,
		"default_port_id": String(card["current_port_id"]) if not String(card["current_port_id"]).is_empty() else _player_home_port_id,
	}


## G15：唯讀預估單站各規則動態配額、智慧留艙百分比與一行白話拆解（直接複用核心 compute_stop_plan）。
func estimate_auto_route_stop_plan(fleet_id: String, draft_spec: Dictionary, stop_idx: int) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "action_plans": [], "smart_hold_active": false, "other_hold_share_pct": 0}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "action_plans": [], "smart_hold_active": false, "other_hold_share_pct": 0}
	var ui_stops: Array = draft_spec.get("stops", []) as Array
	if ui_stops.size() < AutoRoute.MIN_ROUTE_STOPS or stop_idx < 0 or stop_idx >= ui_stops.size():
		return {"ok": false, "action_plans": [], "smart_hold_active": false, "other_hold_share_pct": 0}
	var qs: int = maxi(1, qty_scale())
	var core_stops: Array = []
	for s_v in ui_stops:
		var st_d: Dictionary = s_v as Dictionary
		var pid: String = String(st_d.get("port_id", ""))
		if pid.is_empty() or _world.get_city(pid) == null:
			return {"ok": false, "action_plans": [], "smart_hold_active": false, "other_hold_share_pct": 0}
		var acts_out: Array = []
		for a_v in (st_d.get("actions", []) as Array):
			var a_d: Dictionary = a_v as Dictionary
			var at: String = String(a_d.get("action_type", ""))
			var gid: String = String(a_d.get("good_id", ""))
			if not AutoRoute.VALID_ACTION_TYPES.has(at) or gid.is_empty():
				continue
			var raw_mode: String = String(a_d.get("mode", "")).strip_edges().to_upper()
			var eff_mode: String = raw_mode
			if eff_mode != AutoRoute.ACTION_MODE_AUTO and eff_mode != AutoRoute.ACTION_MODE_FIXED and eff_mode != AutoRoute.ACTION_MODE_FULL:
				eff_mode = AutoRoute.ACTION_MODE_FULL if bool(a_d.get("unlimited_qty", false)) else AutoRoute.ACTION_MODE_FIXED
			var fq_raw: Variant = null
			var q_raw: Variant = null
			if eff_mode == AutoRoute.ACTION_MODE_FIXED:
				var qu: int = maxi(0, int(a_d.get("qty_units", 0)))
				fq_raw = qu * qs
				q_raw = qu * qs if qu > 0 else null
			var px_v: Variant = null
			if at == AutoRoute.ACTION_BUY_FROM_MARKET or at == AutoRoute.ACTION_SELL_TO_MARKET:
				var p_res: Dictionary = parse_price_limit_text_to_big_frac(String(a_d.get("price_limit_text", "")))
				if bool(p_res.get("ok", false)):
					px_v = p_res.get("big_frac", null)
			var tgt_raw: int = maxi(0, int(a_d.get("target_stock_units", 0))) * qs
			if tgt_raw <= 0 and bool(a_d.get("fill_up_enabled", false)):
				tgt_raw = maxi(0, int(a_d.get("fill_up_to_units", 0))) * qs
			var kf_raw: Variant = null
			if at == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE and bool(a_d.get("keep_floor_enabled", false)):
				kf_raw = maxi(0, int(a_d.get("keep_floor_units", 0))) * qs
			var act_d: Dictionary = AutoRoute.make_action(
				at, gid, q_raw, px_v, null, kf_raw,
				bool(a_d.get("protect_cost_basis", false)),
				int(a_d.get("min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS)),
				eff_mode, fq_raw,
				maxi(0, int(a_d.get("safety_days", 0))),
				tgt_raw
			)
			if not act_d.is_empty():
				acts_out.append(act_d)
		core_stops.append(AutoRoute.make_stop(pid, acts_out))
	# 若存在相鄰同港則略過動態預估避免建立控制器失敗
	for i in range(core_stops.size()):
		var nx: int = (i + 1) % core_stops.size()
		if String((core_stops[i] as Dictionary)["port_id"]) == String((core_stops[nx] as Dictionary)["port_id"]):
			return {"ok": false, "action_plans": [], "smart_hold_active": false, "other_hold_share_pct": 0}
	var ctrl_v: Variant = AutoRoute.create_route(
		core_stops, _world.sea_chart(), stop_idx, true, true, null, null, "", -1, 1,
		AutoRoute.CREW_REFILL_NONE, false, AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW, 0, false,
		AutoRoute.DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD, AutoRoute.DEFAULT_COMBAT_DOCTRINE,
		bool(draft_spec.get("smart_hold_reserve", true))
	)
	if ctrl_v == null:
		return {"ok": false, "action_plans": [], "smart_hold_active": false, "other_hold_share_pct": 0}
	var cur_pid: String = String((core_stops[stop_idx] as Dictionary)["port_id"])
	var city_sim: SingleCitySimulation = _world.get_city(cur_pid)
	var cur_mkt: Market = city_sim.market() if city_sim != null else null
	var cur_wh: Warehouse = _world.get_player_warehouse(cur_pid, _player_id)
	var cfg: Dictionary = _world.config()
	var plan: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl_v as AutoRoute.RouteController, stop_idx, cur_mkt, cur_wh,
		cfg.get("per_good_cargo_spaces", null), cfg.get("default_good_cargo_space", [1, 1]), _world
	)
	var raw_plans: Array = plan.get("action_plans", []) as Array
	var other_pct: int = int(plan.get("other_hold_share_pct", 0))
	var tot_slots_i: int = int(plan.get("total_slots", 0))
	var cap_slots_i: int = maxi(1, tot_slots_i)
	var cur_tick_i: int = _world.current_tick()
	var tpd_i: int = maxi(1, int(cfg.get("ticks_per_day", 24)))
	var ms_i: int = maxi(1, money_scale())

	var has_fog_stops: bool = false
	var hook: Object = _world.intel_sync_hook() as Object
	var snaps_d: Dictionary = {}
	if hook != null and hook.has_method("owner_ledger_snapshot"):
		var p_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]
		var sv: Variant = hook.call("owner_ledger_snapshot", p_ref)
		if sv is Dictionary:
			snaps_d = sv as Dictionary
	for cs_v in core_stops:
		var cpid: String = String((cs_v as Dictionary)["port_id"])
		if not AutoRoute._has_live_player_presence(_world, cur_pid, cpid, _player_id):
			var snap_v: Variant = snaps_d.get(cpid, null)
			if not (snap_v is Object and int((snap_v as Object).get("observed_tick")) >= 0):
				has_fog_stops = true
				break

	var est_load_cells: int = 0
	var ui_plans: Array = []
	for p_v in raw_plans:
		var pd: Dictionary = p_v as Dictionary
		var at_p: String = String(pd.get("action_type", ""))
		var mode_p: String = String(pd.get("mode", AutoRoute.ACTION_MODE_AUTO))
		var est_slots_p: int = int(pd.get("est_slots", 0))
		if at_p == AutoRoute.ACTION_BUY_FROM_MARKET or at_p == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
			est_load_cells += est_slots_p
		var fog_t: String = String(pd.get("fog_tier", "live"))
		if fog_t == "fog":
			has_fog_stops = true
		var tgt_pid: String = String(pd.get("target_port_id", ""))
		var tgt_name: String = node_name_zh(tgt_pid) if not tgt_pid.is_empty() else ""
		var tgt_obs: int = int(pd.get("target_obs_tick", 0))
		var usp_v: Variant = pd.get("unit_slot_profit_bf", null)
		var usp_txt: String = ""
		if usp_v is Array and BigFrac.is_valid(usp_v as Array):
			var usp_raw: int = BigFrac.floor_int(BigFrac.mul(usp_v as Array, BigFrac.from_int(ms_i)))
			usp_txt = format_money_raw(usp_raw, 2)
		var hold_pid: String = String(pd.get("hold_for_port_id", ""))
		var hold_name: String = node_name_zh(hold_pid) if not hold_pid.is_empty() else ""
		var hold_pct: int = int(pd.get("hold_gain_pct", 0))
		var prio_t: int = int(pd.get("priority_tier", 9))

		var tip: String = String(pd.get("reason_zh", ""))
		if mode_p == AutoRoute.ACTION_MODE_AUTO and at_p == AutoRoute.ACTION_BUY_FROM_MARKET:
			if prio_t == 0:
				tip = "優先保留自家工坊原料缺口：%s" % tip
			elif not tgt_name.is_empty() and not usp_txt.is_empty():
				var intel_zh: String = _format_snapshot_freshness_label(fog_t == "live", tgt_obs, cur_tick_i, tpd_i)
				tip = "每格預估淨利 %s 兩，預計運往【%s】出售（情報：%s）" % [usp_txt, tgt_name, intel_zh]
			elif fog_t == "fog":
				tip = "下游暫以市舶舊錄與保守試探量裝船，親訪或收牙行情報後自動更新"
		elif mode_p == AutoRoute.ACTION_MODE_AUTO and at_p == AutoRoute.ACTION_SELL_TO_MARKET:
			if not hold_name.is_empty():
				tip = "本港暫緩出售，留待【%s】高價變現（預估多賺 %d%%）" % [hold_name, hold_pct]
		ui_plans.append({
			"estimated_qty": int(pd.get("est_qty_units", 0)),
			"estimated_slots": est_slots_p,
			"stop_hold_share_pct": other_pct,
			"reason_tooltip": tip,
			"fog_tier": fog_t,
			"mode": mode_p,
			"target_port_name_zh": tgt_name,
			"unit_slot_profit_text": usp_txt,
			"hold_for_port_name_zh": hold_name,
			"hold_gain_pct_int": hold_pct,
		})
	var fill_pct: int = clampi((est_load_cells * 100) / cap_slots_i, 0, 100)
	return {
		"ok": true,
		"smart_hold_active": bool(plan.get("smart_hold_active", false)),
		"other_hold_share_pct": other_pct,
		"usable_slots": int(plan.get("usable_slots", 0)),
		"total_slots": tot_slots_i,
		"est_load_fill_pct_int": fill_pct,
		"has_fog_stops": has_fog_stops,
		"effective_reserve_slots": int(plan.get("effective_reserve_slots", 0)),
		"action_plans": ui_plans,
	}


func build_auto_route_shuttle_template(
		port_a_id: String,
		port_b_id: String,
		good_ab_id: String = "",
		good_ba_id: String = "") -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var pa: String = port_a_id.strip_edges()
	var pb: String = port_b_id.strip_edges()
	if pa.is_empty():
		pa = _player_home_port_id
	if pb.is_empty() or pb == pa:
		for cid_v in all_city_ids_sorted():
			var cid: String = String(cid_v)
			if cid != pa:
				pb = cid
				break
	if _world.get_city(pa) == null or _world.get_city(pb) == null:
		return {"ok": false, "error": "往復範本港口無效"}
	if pa == pb:
		return {"ok": false, "error": "往返兩座港口不可相同，請選擇不同港口"}

	var default_g1: String = String((_active_goods_list[0] as Dictionary)["good_id"]) if not _active_goods_list.is_empty() else ""
	var g_ab: String = good_ab_id if not good_ab_id.is_empty() else default_g1
	var g_ba: String = good_ba_id

	var stop_a_actions: Array = []
	var stop_b_actions: Array = []
	if not g_ba.is_empty() and g_ba != g_ab:
		stop_a_actions.append({
			"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
			"good_id": g_ba,
			"good_name_zh": good_name_zh(g_ba),
			"mode": AutoRoute.ACTION_MODE_AUTO,
			"unlimited_qty": false,
			"qty_units": 0,
			"price_limit_text": "",
		})
	stop_a_actions.append({
		"action_type": AutoRoute.ACTION_BUY_FROM_MARKET,
		"good_id": g_ab,
		"good_name_zh": good_name_zh(g_ab),
		"mode": AutoRoute.ACTION_MODE_AUTO,
		"unlimited_qty": false,
		"qty_units": 0,
		"price_limit_text": "",
	})
	stop_b_actions.append({
		"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
		"good_id": g_ab,
		"good_name_zh": good_name_zh(g_ab),
		"mode": AutoRoute.ACTION_MODE_AUTO,
		"unlimited_qty": false,
		"qty_units": 0,
		"price_limit_text": "",
	})
	if not g_ba.is_empty() and g_ba != g_ab:
		stop_b_actions.append({
			"action_type": AutoRoute.ACTION_BUY_FROM_MARKET,
			"good_id": g_ba,
			"good_name_zh": good_name_zh(g_ba),
			"mode": AutoRoute.ACTION_MODE_AUTO,
			"unlimited_qty": false,
			"qty_units": 0,
			"price_limit_text": "",
		})

	var stops: Array = [
		{
			"stop_index": 0,
			"port_id": pa,
			"port_name_zh": node_name_zh(pa),
			"harbor_depth": city_harbor_depth(pa),
			"depth_short": "深" if city_harbor_depth(pa) == "deep" else "淺",
			"has_warehouse": _world.get_player_warehouse(pa, _player_id) != null,
			"lighterage_warn": false,
			"actions": stop_a_actions,
		},
		{
			"stop_index": 1,
			"port_id": pb,
			"port_name_zh": node_name_zh(pb),
			"harbor_depth": city_harbor_depth(pb),
			"depth_short": "深" if city_harbor_depth(pb) == "deep" else "淺",
			"has_warehouse": _world.get_player_warehouse(pb, _player_id) != null,
			"lighterage_warn": false,
			"actions": stop_b_actions,
		},
	]
	return {
		"ok": true,
		"stops": stops,
		"route_name_suggestion": "%s—%s" % [node_name_zh(pa), node_name_zh(pb)],
	}


func execute_save_player_auto_route(fleet_id: String, ui_spec: Dictionary) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "error": "找不到指定船隊"}

	var rules: Dictionary = _world.player_industry_rules()
	var ar_cfg: Dictionary = rules.get("auto_route", {}) as Dictionary
	var def_thr: int = int(ar_cfg.get("default_repair_threshold_pct", AUTOROUTE_DEFAULT_THR_PCT))
	var def_tgt: int = int(ar_cfg.get("default_repair_target_pct", AUTOROUTE_DEFAULT_TGT_PCT))

	var route_name: String = String(ui_spec.get("route_name", "")).strip_edges()
	if route_name.is_empty():
		route_name = _auto_route_default_name(fl)
	var enabled: bool = bool(ui_spec.get("enabled", false))
	var auto_rep_en: bool = bool(ui_spec.get("auto_repair_enabled", true))
	var thr_pct: int = int(ui_spec.get("auto_repair_threshold_pct", def_thr))
	var tgt_pct: int = int(ui_spec.get("auto_repair_target_pct", def_tgt))
	if thr_pct <= 0 or thr_pct > AUTOROUTE_PCT_WHOLE or tgt_pct <= 0 or tgt_pct > AUTOROUTE_PCT_WHOLE:
		return {"ok": false, "error": "自動修船耐久百分比必須介於 1%% 至 100%%"}
	if thr_pct > tgt_pct:
		return {"ok": false, "error": "自動修船觸發線（%d%%）不可高於目標（%d%%）" % [thr_pct, tgt_pct]}

	var ui_stops_v: Variant = ui_spec.get("stops", [])
	if not (ui_stops_v is Array):
		return {"ok": false, "error": "停靠港列表格式錯誤"}
	var ui_stops: Array = ui_stops_v as Array
	if ui_stops.size() < AutoRoute.MIN_ROUTE_STOPS:
		return {"ok": false, "error": "自動循環航線至少需設定 %d 個停靠港" % AutoRoute.MIN_ROUTE_STOPS}

	var n_stops: int = ui_stops.size()
	var pid_list: PackedStringArray = PackedStringArray()
	for s_v in ui_stops:
		if not (s_v is Dictionary):
			return {"ok": false, "error": "停靠港項目格式錯誤"}
		var pid: String = String((s_v as Dictionary).get("port_id", "")).strip_edges()
		if pid.is_empty() or _world.get_city(pid) == null:
			return {"ok": false, "error": "存在無效的停靠港代碼：%s" % pid}
		pid_list.append(pid)

	for i in range(n_stops):
		var next_i: int = (i + 1) % n_stops
		if pid_list[i] == pid_list[next_i]:
			return {"ok": false, "error": "相鄰停靠港（含末站返首站）不可為同一港口：%s" % node_name_zh(pid_list[i])}

	var qs: int = maxi(1, qty_scale())
	var core_stops: Array = []
	for i in range(n_stops):
		var st_d: Dictionary = ui_stops[i] as Dictionary
		var pid: String = pid_list[i]
		var ui_acts: Array = st_d.get("actions", []) as Array
		var core_acts: Array = []
		for a_idx in range(ui_acts.size()):
			var a_d: Dictionary = ui_acts[a_idx] as Dictionary
			var act_type: String = String(a_d.get("action_type", ""))
			if not AutoRoute.VALID_ACTION_TYPES.has(act_type):
				return {"ok": false, "error": "第 %d 站存在未知交易指令" % (i + 1)}
			var gid: String = String(a_d.get("good_id", "")).strip_edges()
			if not _goods_meta_by_id.has(gid) or not bool((_goods_meta_by_id[gid] as Dictionary).get("active_in_simulation", false)):
				return {"ok": false, "error": "第 %d 站選擇的商品未啟用或無效：%s" % [i + 1, gid]}
			var raw_mode: String = String(a_d.get("mode", "")).strip_edges().to_upper()
			var has_explicit_mode: bool = (raw_mode == AutoRoute.ACTION_MODE_AUTO or raw_mode == AutoRoute.ACTION_MODE_FIXED or raw_mode == AutoRoute.ACTION_MODE_FULL)
			var is_unlim: bool = bool(a_d.get("unlimited_qty", false))
			var q_units: int = int(a_d.get("qty_units", 0))
			var eff_mode: String = raw_mode if has_explicit_mode else (AutoRoute.ACTION_MODE_FULL if is_unlim else AutoRoute.ACTION_MODE_FIXED)
			var q_raw_v: Variant = null
			var fixed_raw_v: Variant = null
			if eff_mode == AutoRoute.ACTION_MODE_FIXED:
				if q_units <= 0:
					return {"ok": false, "error": "第 %d 站 %s 件數須大於 0，或切換為「自動」" % [i + 1, good_name_zh(gid)]}
				q_raw_v = q_units * qs
				fixed_raw_v = q_units * qs
			var px_limit_v: Variant = null
			if act_type == AutoRoute.ACTION_BUY_FROM_MARKET or act_type == AutoRoute.ACTION_SELL_TO_MARKET:
				var p_res: Dictionary = parse_price_limit_text_to_big_frac(String(a_d.get("price_limit_text", "")))
				if not bool(p_res.get("ok", false)):
					return {"ok": false, "error": "第 %d 站第 %d 筆（%s）：%s" % [i + 1, a_idx + 1, good_name_zh(gid), String(p_res.get("error", "限價錯誤"))]}
				px_limit_v = p_res.get("big_frac", null)
			var fill_up_raw_v: Variant = null
			if act_type == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE and bool(a_d.get("fill_up_enabled", false)):
				fill_up_raw_v = maxi(0, int(a_d.get("fill_up_to_units", 0))) * qs
			var keep_floor_raw_v: Variant = null
			if act_type == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE and bool(a_d.get("keep_floor_enabled", false)):
				keep_floor_raw_v = maxi(0, int(a_d.get("keep_floor_units", 0))) * qs
			var tgt_stock_raw: int = maxi(0, int(a_d.get("target_stock_units", 0))) * qs
			if tgt_stock_raw <= 0 and fill_up_raw_v != null:
				tgt_stock_raw = int(fill_up_raw_v)
			var def_margin_bps: int = int(ar_cfg.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS))
			core_acts.append({
				"action_type": act_type,
				"good_id": gid,
				"quantity_raw": q_raw_v,
				"price_limit": px_limit_v,
				"fill_up_to_qty_raw": fill_up_raw_v,
				"keep_floor_qty_raw": keep_floor_raw_v,
				"protect_cost_basis": bool(a_d.get("protect_cost_basis", false)) if act_type == AutoRoute.ACTION_SELL_TO_MARKET else false,
				"min_margin_bps": int(a_d.get("min_margin_bps", def_margin_bps)),
				"mode": eff_mode if has_explicit_mode else AutoRoute.ACTION_MODE_LEGACY,
				"fixed_qty_raw": fixed_raw_v,
				"safety_days": maxi(0, int(a_d.get("safety_days", 0))),
				"target_stock_raw": tgt_stock_raw,
			})
		core_stops.append({"port_id": pid, "actions": core_acts})

	var start_idx: int = 0
	var preserve_act_day: int = AutoRoute.UNSET_ACTIVATED_DAY
	var existing_ctrl: AutoRoute.RouteController = _world.get_player_auto_route(fl.fleet_id)
	if existing_ctrl != null:
		preserve_act_day = existing_ctrl.activated_day()
		var old_idx: int = existing_ctrl.current_stop_index()
		if old_idx >= 0 and old_idx < core_stops.size():
			start_idx = old_idx
		if (not existing_ctrl.enabled()) and enabled and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			var dock_pid_re: String = String(fl.current_port_id)
			for kr in range(pid_list.size()):
				if pid_list[kr] == dock_pid_re:
					start_idx = kr
					break
	elif fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
		var dock_pid: String = String(fl.current_port_id)
		for k in range(pid_list.size()):
			if pid_list[k] == dock_pid:
				start_idx = k
				break

	var def_crew_mode: String = String(ar_cfg.get("default_crew_refill_mode", AutoRoute.CREW_REFILL_MIN))
	var def_armory_en: bool = bool(ar_cfg.get("default_auto_refill_armory", false))
	var def_armory_px_raw: int = int(ar_cfg.get("default_armory_max_price_raw", AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW))
	var def_cash_floor_raw: int = int(ar_cfg.get("default_account_cash_reserve_floor_raw", 0))
	var def_empty_thr: int = int(ar_cfg.get("default_empty_loop_pause_threshold", AutoRoute.DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD))
	var def_doctrine: String = String(ar_cfg.get("default_combat_doctrine", AutoRoute.DEFAULT_COMBAT_DOCTRINE))
	var m_scale_bf: Array = BigFrac.from_int(money_scale())

	var armory_px_raw: int = int(ui_spec.get("armory_max_price_raw", def_armory_px_raw))
	if ui_spec.has("armory_max_price_text"):
		var ap_s: String = String(ui_spec.get("armory_max_price_text", "")).strip_edges()
		if not ap_s.is_empty():
			var ap_r: Dictionary = parse_price_limit_text_to_big_frac(ap_s)
			if not bool(ap_r.get("ok", false)) or ap_r.get("big_frac", null) == null:
				return {"ok": false, "error": "軍械市場買入單價上限格式錯誤"}
			armory_px_raw = maxi(0, BigFrac.round_half_to_even_int(BigFrac.mul(ap_r["big_frac"] as Array, m_scale_bf)))

	var cash_floor_raw: int = int(ui_spec.get("account_cash_reserve_floor_raw", def_cash_floor_raw))
	if ui_spec.has("account_cash_reserve_floor_text"):
		var cf_s: String = String(ui_spec.get("account_cash_reserve_floor_text", "")).strip_edges()
		if cf_s.is_empty() or cf_s == "0" or cf_s == "0.0" or cf_s == "0.00":
			cash_floor_raw = 0
		else:
			var cf_r: Dictionary = parse_price_limit_text_to_big_frac(cf_s)
			if not bool(cf_r.get("ok", false)) or cf_r.get("big_frac", null) == null:
				return {"ok": false, "error": "保命保留底金格式錯誤"}
			cash_floor_raw = maxi(0, BigFrac.round_half_to_even_int(BigFrac.mul(cf_r["big_frac"] as Array, m_scale_bf)))

	var core_spec: Dictionary = {
		"route_name": route_name,
		"enabled": enabled,
		"start_stop_index": start_idx,
		"auto_repair_enabled": auto_rep_en,
		"auto_repair_threshold_pct": thr_pct,
		"auto_repair_target_pct": tgt_pct,
		"crew_refill_mode": String(ui_spec.get("crew_refill_mode", def_crew_mode)),
		"auto_refill_armory": bool(ui_spec.get("auto_refill_armory", def_armory_en)),
		"armory_max_price_raw": armory_px_raw,
		"account_cash_reserve_floor_raw": cash_floor_raw,
		"auto_pause_on_empty_loops": bool(ui_spec.get("auto_pause_on_empty_loops", default_auto_pause_on_empty_loops())),
		"empty_loop_pause_threshold": maxi(1, int(ui_spec.get("empty_loop_pause_threshold", def_empty_thr))),
		"stalled_loops_stop_loss_threshold": maxi(0, int(ui_spec.get("stalled_loops_stop_loss_threshold", 0))),
		"stalled_loops_action": String(ui_spec.get("stalled_loops_action", AutoRoute.DEFAULT_STALLED_ACTION)),
		"combat_doctrine": String(ui_spec.get("combat_doctrine", def_doctrine)),
		"smart_hold_reserve": bool(ui_spec.get("smart_hold_reserve", true)),
		"preserve_pnl": bool(ui_spec.get("preserve_pnl", true)),
		"stops": core_stops,
	}
	if preserve_act_day > 0:
		core_spec["activated_day"] = preserve_act_day

	var cfg_res: Dictionary = _world.configure_player_auto_route(fl.fleet_id, core_spec)
	if not bool(cfg_res.get("ok", false)):
		return {
			"ok": false,
			"error": "航線設定失敗：%s" % String(cfg_res.get("error", "參數驗證未通過")),
		}
	var start_port_s: String = String((core_stops[start_idx] as Dictionary).get("port_id", "")) if (not core_stops.is_empty() and start_idx >= 0 and start_idx < core_stops.size()) else ""
	_log_player_action("set_auto_route", start_port_s, fl.fleet_id, 0)
	return {
		"ok": true,
		"fleet_id": fl.fleet_id,
		"auto_route": cfg_res.get("auto_route", {}),
		"message": "已儲存自動航線「%s」（%s）" % [route_name, ("運行中" if enabled else "已暫停")],
	}


func execute_toggle_player_auto_route(fleet_id: String, target_enabled: Variant = null) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "error": "找不到指定船隊"}
	var insp: Dictionary = _world.inspect_player_auto_route(fl.fleet_id)
	if not bool(insp.get("ok", false)) or not bool(insp.get("has_route", false)):
		return {"ok": false, "error": "此船隊尚未設定自動航線，請先設定並儲存"}
	var ar_d: Dictionary = insp["auto_route"] as Dictionary
	var cur_en: bool = bool(ar_d.get("enabled", false))
	var want_en: bool = (not cur_en) if target_enabled == null else bool(target_enabled)
	var res: Dictionary = _world.resume_player_auto_route(fl.fleet_id) if want_en else _world.pause_player_auto_route(fl.fleet_id)
	if not bool(res.get("ok", false)):
		return {"ok": false, "error": "切換航線狀態失敗：%s" % String(res.get("error", ""))}
	return {
		"ok": true,
		"fleet_id": fl.fleet_id,
		"enabled": want_en,
		"message": "已啟用「%s」自動巡航" % fleet_display_name(fl) if want_en else "已暫停「%s」自動巡航" % fleet_display_name(fl),
	}


func execute_clear_player_auto_route(fleet_id: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "error": "找不到指定船隊"}
	_world.clear_player_auto_route(fl.fleet_id)
	return {
		"ok": true,
		"fleet_id": fl.fleet_id,
		"message": "已清空「%s」的自動循環航線" % fleet_display_name(fl),
	}


func _auto_route_exit_goods_set(ar_d: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for st_v in (ar_d.get("stops", []) as Array):
		if not (st_v is Dictionary):
			continue
		for act_v in ((st_v as Dictionary).get("actions", []) as Array):
			if not (act_v is Dictionary):
				continue
			var act: Dictionary = act_v as Dictionary
			var atype: String = String(act.get("action_type", ""))
			if atype == AutoRoute.ACTION_SELL_TO_MARKET or atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
				var gid_s: String = String(act.get("good_id", ""))
				if not gid_s.is_empty():
					out[gid_s] = true
	return out


func execute_unload_non_route_cargo_to_warehouse(fleet_id: String, port_id: String = "") -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "error": "找不到指定船隊"}
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return {"ok": false, "error": "船隊未停泊於港口，無法卸貨入棧"}
	var cid: String = String(fl.current_port_id) if port_id.is_empty() else port_id
	if String(fl.current_port_id) != cid:
		return {"ok": false, "error": "船隊未停泊於指定港口"}
	if _world.get_player_warehouse(cid, _player_id) == null:
		return {"ok": false, "error": "本港尚未設立本號商棧"}
	if fl.is_repairing(_world.current_tick()):
		return {"ok": false, "error": "船隊正在船塢維修中，暫不可裝卸貨物"}

	var scheduled_goods: Dictionary = {}
	var insp: Dictionary = _world.inspect_player_auto_route(fl.fleet_id)
	if bool(insp.get("ok", false)) and bool(insp.get("has_route", false)):
		scheduled_goods = _auto_route_exit_goods_set(insp.get("auto_route", {}) as Dictionary)

	var held_goods: Array = []
	for gid_k in fl.cargo_hold.list_active_goods():
		var gs: String = String(gid_k)
		if int(fl.cargo_hold.quantity_of(gs)) > 0 and not scheduled_goods.has(gs):
			held_goods.append(gs)
	held_goods.sort()

	if held_goods.is_empty():
		return {
			"ok": true,
			"did_transfer": false,
			"unloaded_goods": [],
			"total_raw": 0,
			"message": "船艙內無非排程壓艙雜貨可卸",
		}

	var unloaded: Array = []
	var total_raw: int = 0
	var qs: int = qty_scale()
	for gs_v in held_goods:
		var gs: String = String(gs_v)
		var q_raw: int = int(fl.cargo_hold.quantity_of(gs))
		if q_raw <= 0:
			continue
		var res_un: Dictionary = _world.player_unload_to_warehouse(fl.fleet_id, gs, q_raw)
		if bool(res_un.get("ok", false)):
			total_raw += q_raw
			unloaded.append({"good_id": gs, "name_zh": good_name_zh(gs), "qty_raw": q_raw})

	if unloaded.is_empty():
		return {"ok": false, "error": "卸貨入棧失敗"}
	var parts: Array = []
	for u in unloaded:
		var ud: Dictionary = u as Dictionary
		var ur: int = int(ud["qty_raw"])
		parts.append("%s（%s）" % [String(ud["name_zh"]), format_qty_raw(ur, 0 if (ur % qs) == 0 else 1)])
	return {
		"ok": true,
		"did_transfer": true,
		"unloaded_goods": unloaded,
		"total_raw": total_raw,
		"message": "已將 %s 免稅卸入%s商棧" % ["、".join(parts), node_name_zh(cid)],
	}


func execute_sell_non_route_cargo_at_port(fleet_id: String, port_id: String = "") -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "error": "找不到指定船隊"}
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return {"ok": false, "error": "船隊未停泊於港口，無法市價出清餘貨"}
	var cid: String = String(fl.current_port_id) if port_id.is_empty() else port_id
	if String(fl.current_port_id) != cid:
		return {"ok": false, "error": "船隊未停泊於指定港口"}
	if fl.is_repairing(_world.current_tick()):
		return {"ok": false, "error": "船隊正在船塢維修中，暫不可交易貨物"}

	var scheduled_goods: Dictionary = {}
	var insp: Dictionary = _world.inspect_player_auto_route(fl.fleet_id)
	if bool(insp.get("ok", false)) and bool(insp.get("has_route", false)):
		scheduled_goods = _auto_route_exit_goods_set(insp.get("auto_route", {}) as Dictionary)

	var held_goods: Array = []
	for gid_k in fl.cargo_hold.list_active_goods():
		var gs: String = String(gid_k)
		if int(fl.cargo_hold.quantity_of(gs)) > 0 and not scheduled_goods.has(gs):
			held_goods.append(gs)
	held_goods.sort()
	if held_goods.is_empty():
		return {"ok": true, "did_transfer": false, "sold_goods": [], "total_raw": 0, "net_cash_raw": 0, "message": "船艙內無非排程餘貨可出售"}

	var sold: Array = []
	var total_raw: int = 0
	var total_net_raw: int = 0
	var qs: int = qty_scale()
	for gs_v in held_goods:
		var gs: String = String(gs_v)
		var q_raw: int = int(fl.cargo_hold.quantity_of(gs))
		if q_raw <= 0:
			continue
		var gp_before_nr: int = _player_port_gross_profit_raw(cid)
		var st_before_nr: int = _player_standing_pts_for_city(cid)
		var res_s: Dictionary = _world.sell_fleet_cargo_at_port(fl.fleet_id, gs, q_raw, null)
		if bool(res_s.get("ok", false)):
			_record_foreign_sell_profit_check(cid, gp_before_nr)
			if _ai_audit_logger.is_enabled():
				var s_delta_nr: int = _player_standing_pts_for_city(cid) - st_before_nr
				var m_nr: Array = res_s.get("market_receipts", []) as Array
				var b_nr: Array = res_s.get("buy_order_receipts", []) as Array
				var tot_nr: int = m_nr.size() + b_nr.size()
				var idx_nr: int = 0
				for mr_nr in m_nr:
					if mr_nr is Dictionary:
						idx_nr += 1
						_log_player_trade_from_market_rcpt(cid, gs, "sell", "ship", mr_nr as Dictionary, st_before_nr + (0 if idx_nr == tot_nr else s_delta_nr))
				for br_nr in b_nr:
					if br_nr is Dictionary:
						idx_nr += 1
						_log_player_trade_from_bo_res(cid, gs, "urgent_order", br_nr as Dictionary, st_before_nr + (0 if idx_nr == tot_nr else s_delta_nr))
			var exec_q: int = int(res_s.get("total_sold_qty_raw", 0))
			var net_c: int = int(res_s.get("total_net_cash_delta_raw", 0))
			if exec_q > 0:
				total_raw += exec_q
				total_net_raw += net_c
				sold.append({"good_id": gs, "name_zh": good_name_zh(gs), "qty_raw": exec_q, "net_cash_raw": net_c})

	if sold.is_empty():
		return {"ok": false, "error": "市價出清餘貨失敗，請確認本港市集狀態"}
	var parts: Array = []
	for s_item in sold:
		var sd: Dictionary = s_item as Dictionary
		var sr: int = int(sd["qty_raw"])
		parts.append("%s（%s）" % [String(sd["name_zh"]), format_qty_raw(sr, 0 if (sr % qs) == 0 else 1)])
	return {
		"ok": true,
		"did_transfer": true,
		"sold_goods": sold,
		"total_raw": total_raw,
		"net_cash_raw": total_net_raw,
		"message": "已於%s市價出清 %s，實收 %s 兩" % [node_name_zh(cid), "、".join(parts), format_money_raw(total_net_raw, HUD_SILVER_DECIMALS)],
	}



func fleet_auto_route_loop_paths(fleet_id: String) -> Dictionary:
	if _world == null or not is_ready() or fleet_id.is_empty():
		return {"ok": false, "has_route": false, "enabled": false, "legs": [], "stop_port_ids": PackedStringArray()}
	var insp: Dictionary = _world.inspect_player_auto_route(fleet_id)
	if not bool(insp.get("ok", false)) or not bool(insp.get("has_route", false)):
		return {"ok": false, "has_route": false, "enabled": false, "legs": [], "stop_port_ids": PackedStringArray()}
	var ar_d: Dictionary = insp["auto_route"] as Dictionary
	var stops: Array = ar_d.get("stops", []) as Array
	if stops.size() < AutoRoute.MIN_ROUTE_STOPS:
		return {"ok": false, "has_route": false, "enabled": false, "legs": [], "stop_port_ids": PackedStringArray()}
	var chart: SeaChart = _world.sea_chart()
	var stop_pids: PackedStringArray = PackedStringArray()
	for s_v in stops:
		stop_pids.append(String((s_v as Dictionary).get("port_id", "")))
	var legs: Array = []
	for i in range(stop_pids.size()):
		var a_id: String = stop_pids[i]
		var b_id: String = stop_pids[(i + 1) % stop_pids.size()]
		var sr: Dictionary = chart.shortest_route(a_id, b_id)
		if bool(sr.get("ok", false)):
			var np: PackedStringArray = PackedStringArray()
			for nid_v in ((sr["route"] as Dictionary).get("node_path", []) as Array):
				np.append(String(nid_v))
			if np.size() >= 2:
				legs.append(np)
	return {
		"ok": true,
		"has_route": true,
		"enabled": bool(ar_d.get("enabled", false)),
		"legs": legs,
		"stop_port_ids": stop_pids,
	}


# ---------------------------------------------------------------- M7-3 市舶司、市政公庫、聲望與市長施政介面資料與執行

func _municipal_account_display_name(acct_v: Variant) -> String:
	if not (acct_v is Array):
		return "懸缺"
	var arr: Array = acct_v as Array
	if arr.size() < 2:
		return "懸缺"
	var t_s: String = String(arr[0])
	var e_s: String = String(arr[1])
	if t_s == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return "%s（本號）" % player_display_name()
	if t_s == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
		return trader_display_name(e_s)
	if t_s.is_empty() or e_s.is_empty():
		return "懸缺"
	return "%s:%s" % [t_s, e_s]


func _read_ledger_account_balance_raw(acct_ref: Array) -> int:
	if _world == null or acct_ref.size() < 2:
		return 0
	var led: Ledger = _world.ledger()
	if led == null:
		return 0
	var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(acct_ref[0]))
	if t_int < 0:
		return 0
	var idx: int = led.find_account(t_int, String(acct_ref[1]))
	if idx < 0:
		return 0
	return led.balance_of(idx)


func format_day_date_zh(day_zero: int) -> String:
	var dz: int = maxi(0, day_zero)
	var dpy: int = maxi(1, int(_defaults.get("days_per_year", 360)))
	var dpm: int = maxi(1, int(_defaults.get("days_per_month", 30)))
	var start_yr: int = int(_defaults.get("start_era_year", 1))
	var era_name: String = String(_defaults.get("start_era_name", "嘉靖"))
	var year_num: int = start_yr + dz / dpy
	var day_of_year: int = dz % dpy
	var month_idx: int = (day_of_year / dpm) % MONTH_NAMES.size()
	var day_idx: int = (day_of_year % dpm) % DAY_NAMES.size()
	var yr_str: String = "元" if year_num == 1 else str(year_num)
	return "%s%s年 %s%s（第%d日）" % [
		era_name,
		yr_str,
		MONTH_NAMES[month_idx],
		DAY_NAMES[day_idx],
		dz + 1,
	]


func get_player_prestige_ui_data() -> Dictionary:
	if _world == null or not is_ready():
		return {
			"ok": false,
			"total_points": 0,
			"level": 1,
			"title_zh": "初涉海貿",
			"display_label": "初涉海貿 · 一階",
			"next_level_points": -1,
			"points_to_next": 0,
			"mayor_cities": [],
			"mayor_cities_zh": PackedStringArray(),
			"mayor_bonus_points": 0,
			"tooltip_text": "商號聲望尚未初始化",
		}
	var pr: Dictionary = _world.inspect_player_prestige(player_account_ref())
	if pr.has("ok") and not bool(pr["ok"]):
		return {
			"ok": false,
			"total_points": 0,
			"level": 1,
			"title_zh": "初涉海貿",
			"display_label": "初涉海貿 · 一階",
			"next_level_points": -1,
			"points_to_next": 0,
			"mayor_cities": [],
			"mayor_cities_zh": PackedStringArray(),
			"mayor_bonus_points": 0,
			"tooltip_text": String(pr.get("message", pr.get("error", "聲望查詢失敗"))),
		}
	var total_pts: int = int(pr.get("total_points", 0))
	var level_i: int = int(pr.get("level", 1))
	var title_zh: String = String(pr.get("title_zh", "初涉海貿"))
	var next_pts: int = int(pr.get("next_level_points", -1))
	var pts_to_next: int = maxi(0, next_pts - total_pts) if next_pts >= 0 else 0
	var mayor_cids: Array = pr.get("mayor_cities", []) as Array
	var mayor_zh: PackedStringArray = PackedStringArray()
	for cid_v in mayor_cids:
		mayor_zh.append(node_name_zh(String(cid_v)))
	var disp_lbl: String = "%s · %s" % [title_zh, format_chinese_tier(level_i)]
	var mayor_bonus: int = int(pr.get("mayor_bonus_points", 0))
	var next_line: String = (
		"距離下一階尚差 %s 點（門檻 %s 點）" % [format_int_comma(pts_to_next), format_int_comma(next_pts)]
		if next_pts >= 0 else "已達商號最高名望階位"
	)
	var mayor_line: String = (
		"現任商首港口：%s（+%s 點名望加成）" % ["、".join(mayor_zh), format_int_comma(mayor_bonus)]
		if not mayor_zh.is_empty() else "現任商首港口：尚無"
	)
	var tip: String = "商號總聲望：%s（累計 %s 點）\n%s\n%s" % [
		disp_lbl,
		format_int_comma(total_pts),
		next_line,
		mayor_line,
	]
	return {
		"ok": true,
		"total_points": total_pts,
		"level": int(pr.get("level", 1)),
		"title_zh": String(pr.get("title_zh", "初涉海貿")),
		"display_label": disp_lbl,
		"next_level_points": next_pts,
		"points_to_next": pts_to_next,
		"mayor_cities": mayor_cids,
		"mayor_cities_zh": mayor_zh,
		"mayor_bonus_points": mayor_bonus,
		"tooltip_text": tip,
		"by_city": pr.get("by_city", {}),
	}


func _build_polity_yamen_treasury_ui_data(city_id: String) -> Dictionary:
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var pg: RefCounted = _world.polity_governance()
	var op: RefCounted = _world.official_procurement_engine()
	var pg_cfg: Dictionary = pg.call("config") as Dictionary
	var m_scale: int = money_scale()
	var cur_cash_raw: int = player_silver_raw()
	var cur_day: int = _world.current_day()
	var has_wh: bool = _world.get_player_warehouse(city_id, _player_id) != null
	var pa_ref: Array = player_account_ref()
	var standing: Dictionary = player_circle_standing_info(city_id)
	var circle_id: String = String(standing["circle_id"])
	var circle_zh: String = String(standing["circle_name_zh"])
	var gov_title: String = String(standing["governor_title_zh"])
	var local_polity: String = city_local_polity_label(city_id)
	var is_p_gov: bool = bool(standing["is_governor"])
	var gov_holder: Variant = pg.call("governor_of_city", city_id)
	var gov_disp: String = _municipal_account_display_name(gov_holder)

	var city_acct_bal_raw: int = _read_ledger_account_balance_raw(sim.city_account())
	var lord_acct_bal_raw: int = _read_ledger_account_balance_raw(sim.city_lord_account())
	var treas_bal_raw: int = _read_ledger_account_balance_raw(sim.municipal_treasury_account())
	var gov_acct_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV], circle_id]
	var gov_bal_raw: int = _read_ledger_account_balance_raw(gov_acct_ref)

	var acc_eng: Accounting = _world.accounting_engine()
	var tb: Accounting.PnLBucket = (
		acc_eng.account_bucket_of(sim.municipal_treasury_account())
		if acc_eng != null else Accounting.PnLBucket.new()
	)
	var treas_capex_raw: int = tb.capex_construction_cash_raw + tb.capex_construction_materials_raw

	var op_cfg: Dictionary = (op.call("config") as Dictionary) if op != null else {}
	var trib_interval_d: int = maxi(1, int(op_cfg.get("interval_days", 90)))
	var trib_floor_bf: Array = op_cfg.get("treasury_reserve_floor", BigFrac.from_int(50000)) as Array
	var trib_floor_raw: int = Pricing.big_frac_to_money_raw(trib_floor_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES) if not trib_floor_bf.is_empty() else 50000 * m_scale
	var trib_ratio_bf: Array = op_cfg.get("surplus_tribute_ratio", BigFrac.make_ints(22, 100)) as Array
	var trib_pct: int = BigFrac.floor_int(BigFrac.mul(trib_ratio_bf, BigFrac.from_int(100))) if not trib_ratio_bf.is_empty() else 22
	var rem_mod: int = cur_day % trib_interval_d
	var days_until_trib: int = trib_interval_d if rem_mod == 0 else (trib_interval_d - rem_mod)
	var surplus_raw: int = maxi(0, treas_bal_raw - trib_floor_raw)
	var est_trib_raw: int = (surplus_raw * trib_pct) / 100

	var trib_logs_ui: Array = []
	var total_city_trib: int = 0
	var total_gov_trib: int = 0
	if op != null:
		var hist: Array = op.call("tribute_history") as Array
		for ti in range(hist.size() - 1, -1, -1):
			var tl: Dictionary = hist[ti] as Dictionary
			var t_amt: int = int(tl.get("amount_raw", 0))
			if String(tl.get("circle_id", "")) == circle_id:
				total_gov_trib += t_amt
			if String(tl.get("city_id", "")) == city_id:
				total_city_trib += t_amt
				var d_idx: int = int(tl.get("day_index", 0))
				trib_logs_ui.append({
					"day_index": d_idx,
					"date_text": format_day_date_zh(d_idx),
					"gov_name_zh": circle_zh,
					"treasury_before_raw": int(tl.get("treasury_before_raw", 0)),
					"treasury_before_text": "%s 兩" % format_money_raw(int(tl.get("treasury_before_raw", 0)), HUD_SILVER_DECIMALS),
					"tribute_raw": t_amt,
					"tribute_text": "%s 兩" % format_money_raw(t_amt, HUD_SILVER_DECIMALS),
					"treasury_after_raw": int(tl.get("treasury_after_raw", 0)),
					"treasury_after_text": "%s 兩" % format_money_raw(int(tl.get("treasury_after_raw", 0)), HUD_SILVER_DECIMALS),
				})

	var rev_interval_d: int = maxi(1, int(pg_cfg.get("governor_review_interval_days", 180)))
	var rev_rem: int = cur_day % rev_interval_d
	var days_until_rev: int = rev_interval_d if rev_rem == 0 else (rev_interval_d - rev_rem)
	var min_gov_tier: int = int(pg_cfg.get("min_tier_for_governor", 3))
	var div_raw: int = maxi(1, int(pg.call("divisor_raw")))

	var lb_rows: Array = []
	var cands: Array = pg.call("port_candidates", _world.world_ctx(), city_id) as Array
	var gov_key_s: String = "%s:%s" % [String(gov_holder[0]), String(gov_holder[1])] if (gov_holder is Array and (gov_holder as Array).size() >= 2) else ""
	for idx in range(cands.size()):
		var r: Dictionary = cands[idx] as Dictionary
		var acct_v: Array = r.get("account", []) as Array
		var ak: String = "%s:%s" % [String(acct_v[0]), String(acct_v[1])] if acct_v.size() >= 2 else ""
		var is_p: bool = (acct_v.size() >= 2 and String(acct_v[0]) == String(pa_ref[0]) and String(acct_v[1]) == _player_id)
		var c_pts: int = int(r.get("contribution_raw", 0)) / div_raw
		lb_rows.append({
			"rank": idx + 1,
			"account_key": ak,
			"display_name": _municipal_account_display_name(acct_v),
			"is_player": is_p,
			"is_incumbent": (not gov_key_s.is_empty() and ak == gov_key_s),
			"total_points": c_pts,
			"tier": int(r.get("tier", 0)),
			"donation_points": 0,
			"tax_points": c_pts,
			"land_rent_points": 0,
			"building_points": 0,
			"project_points": 0,
			"donations_raw": 0,
			"donations_text": "0.00 兩",
			"trade_tax_raw": int(r.get("contribution_raw", 0)),
			"trade_tax_text": "%s 兩" % format_money_raw(int(r.get("contribution_raw", 0)), HUD_SILVER_DECIMALS),
			"land_rent_raw": 0,
			"land_rent_text": "0.00 兩",
			"owned_houses": 0,
			"owned_workshops": 0,
		})

	var elec_logs_ui: Array = []
	var rev_hist: Array = pg.call("review_history") as Array
	for ei in range(rev_hist.size() - 1, -1, -1):
		var ev: Dictionary = rev_hist[ei] as Dictionary
		if String(ev.get("city_id", "")) != city_id:
			continue
		var d_idx_e: int = int(ev.get("day_index", 0))
		var win_acct: Variant = ev.get("appointed_governor", ev.get("new_governor", []))
		var win_raw: int = int(ev.get("winning_contribution_raw", ev.get("top_contribution_raw", 0)))
		elec_logs_ui.append({
			"day_index": d_idx_e,
			"date_text": format_day_date_zh(d_idx_e),
			"winner_name": _municipal_account_display_name(win_acct),
			"winner_key": "",
			"winner_points": win_raw / div_raw,
			"candidate_count": int(ev.get("candidate_count", 0)),
			"is_term_renewal": false,
		})

	var pp_ui: Dictionary = build_port_projects_ui_data(city_id)
	var pg_active_proj: Variant = pg.call("active_port_project", city_id)
	var pg_done_projs: Array = pg.call("completed_port_projects", city_id) as Array
	var done_ids: Dictionary = {}
	for dp_v in pg_done_projs:
		var dp: Dictionary = dp_v as Dictionary
		done_ids[String(dp.get("project_id", ""))] = true

	var treasury_projects: Array = []
	var proj_floor_taels: int = trib_floor_raw / maxi(1, m_scale)
	var spendable_raw: int = maxi(0, treas_bal_raw - trib_floor_raw)
	var raw_specs: Dictionary = pg_cfg.get("port_projects", {}) as Dictionary
	var proj_keys: Array = raw_specs.keys()
	proj_keys.sort()
	for pk_v in proj_keys:
		var pid: String = String(pk_v)
		var sp: Dictionary = raw_specs[pid] as Dictionary
		var cash_bf: Array = sp.get("cash_fee", sp.get("cash_cost", BigFrac.zero())) as Array
		var fee_raw: int = Pricing.big_frac_to_money_raw(cash_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES) if not cash_bf.is_empty() else 0
		var post_bal_raw: int = treas_bal_raw - fee_raw
		var meets_floor: bool = post_bal_raw >= 0
		var cur_depth: String = city_harbor_depth(city_id)
		var cur_sy_tier: String = String(pp_ui.get("shipyard_tier", "small"))
		var status_s: String = PortProjects.STATUS_AVAILABLE
		if done_ids.has(pid):
			status_s = PortProjects.STATUS_COMPLETED
		elif pg_active_proj is Dictionary and String((pg_active_proj as Dictionary).get("project_id", "")) == pid:
			status_s = PortProjects.STATUS_GATHERING_MATERIALS
		var prereq_ok: bool = true
		var tr_dis: String = ""
		if sp.get("required_current_shipyard_tier", null) != null and cur_sy_tier != String(sp["required_current_shipyard_tier"]):
			prereq_ok = false
			tr_dis = "本港船廠等級不符前置條件"
		if bool(sp.get("require_deep_harbor", false)) and cur_depth != HarborLighterage.DEPTH_DEEP:
			prereq_ok = false
			tr_dis = "須先完成深水航道疏浚"
		if sp.get("required_current_harbor_depth", null) != null and cur_depth != String(sp["required_current_harbor_depth"]):
			prereq_ok = false
			tr_dis = "本港水深無須此項疏浚工程"
		var can_start_tr: bool = (status_s == PortProjects.STATUS_AVAILABLE) and prereq_ok and is_p_gov and (pg_active_proj == null) and meets_floor
		if status_s == PortProjects.STATUS_AVAILABLE and tr_dis.is_empty():
			if not is_p_gov:
				tr_dis = "須獲委任為本港「%s」方可授權動用公庫" % gov_title
			elif pg_active_proj != null:
				tr_dis = "本港尚有進行中之公庫工程"
			elif not meets_floor:
				tr_dis = "市政公庫現銀不足支付工程規費"
		treasury_projects.append({
			"project_type": pid,
			"project_id": pid,
			"display_name_zh": String(sp.get("display_name_zh", pid)),
			"status": status_s,
			"status_label_zh": "可立項" if status_s == PortProjects.STATUS_AVAILABLE else ("已竣工" if status_s == PortProjects.STATUS_COMPLETED else "興建中"),
			"cash_fee_raw": fee_raw,
			"cash_fee_text": "%s 兩" % format_money_raw(fee_raw, HUD_SILVER_DECIMALS),
			"build_days": int(sp.get("build_days", 14)),
			"post_fee_balance_raw": post_bal_raw,
			"post_fee_balance_text": "%s 兩" % format_money_raw(post_bal_raw, HUD_SILVER_DECIMALS),
			"meets_reserve_floor": meets_floor,
			"can_start_treasury": can_start_tr,
			"treasury_disabled_reason": tr_dis,
		})

	# G28 商首四大特權與施政政令（純整數／BigFrac 計算）
	var cur_tax_bp: int = int(BigFrac.floor_int(BigFrac.mul(BigFrac.from_int_frac(sim.market().trade_tax_rate), BigFrac.from_int(10000))))
	var cur_tax_pct: int = int(cur_tax_bp / 100)
	var cur_ws_mult_bf: Array = sim.non_governor_workshop_land_rent_mult()
	var cur_ws_mult_pct: int = int(BigFrac.floor_int(BigFrac.mul(cur_ws_mult_bf, BigFrac.from_int(100))))
	var div_rate_bf: Array = pg_cfg.get("governor_dividend_rate", BigFrac.make_ints(12, 100)) as Array
	var div_rate_pct: int = int(BigFrac.floor_int(BigFrac.mul(div_rate_bf, BigFrac.from_int(100))))
	var sy_mult_bf: Array = pg_cfg.get("governor_shipyard_fee_multiplier", BigFrac.make_ints(85, 100)) as Array
	var sy_disc_pct: int = int(BigFrac.floor_int(BigFrac.mul(sy_mult_bf, BigFrac.from_int(100))))
	var self_lr_bf: Array = pg_cfg.get("governor_self_land_rent_multiplier", BigFrac.make_ints(50, 100)) as Array
	var self_lr_pct: int = int(BigFrac.floor_int(BigFrac.mul(self_lr_bf, BigFrac.from_int(100))))
	var pol_cd_days: int = maxi(1, int(pg_cfg.get("governor_policy_review_interval_days", 15)))
	var pol_cd_rem: int = int(pg.call("policy_cooldown_remaining_days", city_id, cur_day))
	var div_stats: Dictionary = pg.call("governor_dividend_stats", city_id, pa_ref) as Dictionary
	var term_div_raw: int = int(div_stats.get("term_dividend_raw", 0))
	var city_tot_div_raw: int = int(div_stats.get("city_total_dividend_raw", 0))
	var last_div_raw: int = int(div_stats.get("last_day_dividend_raw", 0))

	var base_lr_map: Dictionary = sim.merchant_base_land_rent_breakdown()
	var non_gov_ws_count: int = 0
	var non_gov_ws_base_raw: int = 0
	for bl_ak_v in base_lr_map:
		var bl_ak: String = String(bl_ak_v)
		if not gov_key_s.is_empty() and bl_ak == gov_key_s:
			continue
		var bl_e: Dictionary = base_lr_map[bl_ak_v] as Dictionary
		non_gov_ws_count += int(bl_e.get("ws_count", 0))
		non_gov_ws_base_raw += int(bl_e.get("ws_base_raw", 0))
	var est_daily_ws_rent_raw: int = int((non_gov_ws_base_raw * cur_ws_mult_pct) / 100)

	var tariff_opts_raw: Array = pg_cfg.get("governor_tariff_options", []) as Array
	var tariff_opts_ui: Array = []
	for ti in range(tariff_opts_raw.size()):
		var tbf: Array = tariff_opts_raw[ti] as Array
		var t_bp: int = int(BigFrac.floor_int(BigFrac.mul(tbf, BigFrac.from_int(10000))))
		var t_pct: int = int(t_bp / 100)
		var t_lbl: String = ("寬關 %d%%" if ti == 0 else ("重關 %d%%" if ti == tariff_opts_raw.size() - 1 else "常例 %d%%")) % t_pct
		var is_cur_t: bool = (t_bp == cur_tax_bp)
		var can_app_t: bool = is_p_gov and (pol_cd_rem <= 0) and (not is_cur_t)
		var dis_t: String = ""
		if not is_p_gov:
			dis_t = "僅現任%s可核定" % gov_title
		elif pol_cd_rem > 0 and not is_cur_t:
			dis_t = "施政冷卻尚餘 %d 日" % pol_cd_rem
		tariff_opts_ui.append({
			"rate_bp": t_bp,
			"rate_pct": t_pct,
			"label_zh": t_lbl,
			"is_current": is_cur_t,
			"can_apply": can_app_t,
			"disabled_reason": dis_t,
		})

	var ws_opts_raw: Array = pg_cfg.get("governor_workshop_land_rent_options", []) as Array
	var ws_opts_ui: Array = []
	for wi in range(ws_opts_raw.size()):
		var wbf: Array = ws_opts_raw[wi] as Array
		var w_pct: int = int(BigFrac.floor_int(BigFrac.mul(wbf, BigFrac.from_int(100))))
		var w_mult_s: String = ("%d 倍" % int(w_pct / 100)) if (w_pct % 100 == 0) else ("%d.%d 倍" % [int(w_pct / 100), int((w_pct % 100) / 10)])
		var w_lbl: String = ("寬政 %s" if wi == 0 else ("重課 %s" if wi == ws_opts_raw.size() - 1 else "平徵 %s")) % w_mult_s
		var is_cur_w: bool = (w_pct == cur_ws_mult_pct)
		var can_app_w: bool = is_p_gov and (pol_cd_rem <= 0) and (not is_cur_w)
		var dis_w: String = ""
		if not is_p_gov:
			dis_w = "僅現任%s可核定" % gov_title
		elif pol_cd_rem > 0 and not is_cur_w:
			dis_w = "施政冷卻尚餘 %d 日" % pol_cd_rem
		ws_opts_ui.append({
			"mult_pct": w_pct,
			"mult_text": w_mult_s,
			"label_zh": w_lbl,
			"is_current": is_cur_w,
			"can_apply": can_app_w,
			"disabled_reason": dis_w,
		})

	var cur_ws_mult_txt: String = ("%d 倍" % int(cur_ws_mult_pct / 100)) if (cur_ws_mult_pct % 100 == 0) else ("%d.%d 倍" % [int(cur_ws_mult_pct / 100), int((cur_ws_mult_pct % 100) / 10)])
	var is_hostile_policy: bool = (not is_p_gov) and (gov_holder != null) and (cur_ws_mult_pct > 100 or cur_tax_bp > 200)
	return {
		"ok": true,
		"enabled": true,
		"governance_mode": "polity_governance",
		"separate_city_treasury_enabled": sim.separate_city_treasury_enabled(),
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"gov_id": circle_id,
		"gov_name_zh": local_polity,
		"local_polity_label": local_polity,
		"trade_circle_id": circle_id,
		"trade_circle_name_zh": circle_zh,
		"governor_title_zh": gov_title,
		"standing": standing,
		"has_warehouse": has_wh,
		"player_silver_raw": cur_cash_raw,
		"player_silver_text": format_player_silver_2dp(),
		"harbor_depth": String(pp_ui.get("harbor_depth", city_harbor_depth(city_id))),
		"depth_label": String(pp_ui.get("depth_label", "淺水泊港")),
		"shipyard_tier_zh": String(pp_ui.get("shipyard_tier_zh", "小型船塢")),
		"trade_tax_rate_bp": cur_tax_bp,
		"trade_tax_text": String(standing["effective_tax_pct_text"]),
		"base_trade_tax_text": String(standing["base_tax_pct_text"]),
		"current_tariff_bp": cur_tax_bp,
		"current_tariff_pct": cur_tax_pct,
		"current_tariff_pct_text": "%d%%" % cur_tax_pct,
		"current_non_gov_ws_mult_pct": cur_ws_mult_pct,
		"current_non_gov_ws_mult_text": cur_ws_mult_txt,
		"tax_cooldown_days": pol_cd_days,
		"tax_cooldown_remaining_days": pol_cd_rem,
		"policy_cooldown_days": pol_cd_days,
		"policy_cooldown_remaining_days": pol_cd_rem,
		"dividend_rate_pct": div_rate_pct,
		"shipyard_discount_pct": sy_disc_pct,
		"self_land_rent_discount_pct": self_lr_pct,
		"term_dividend_raw": term_div_raw,
		"term_dividend_text": "%s 兩" % format_money_raw(term_div_raw, HUD_SILVER_DECIMALS),
		"city_total_dividend_raw": city_tot_div_raw,
		"city_total_dividend_text": "%s 兩" % format_money_raw(city_tot_div_raw, HUD_SILVER_DECIMALS),
		"last_day_dividend_raw": last_div_raw,
		"last_day_dividend_text": "%s 兩" % format_money_raw(last_div_raw, HUD_SILVER_DECIMALS),
		"non_gov_workshop_count": non_gov_ws_count,
		"non_gov_workshop_base_rent_raw": non_gov_ws_base_raw,
		"est_daily_non_gov_ws_rent_raw": est_daily_ws_rent_raw,
		"est_daily_non_gov_ws_rent_text": "%s 兩" % format_money_raw(est_daily_ws_rent_raw, HUD_SILVER_DECIMALS),
		"is_player_under_hostile_policy": is_hostile_policy,
		"city_balance_raw": city_acct_bal_raw,
		"city_balance_text": "%s 兩" % format_money_raw(city_acct_bal_raw, HUD_SILVER_DECIMALS),
		"city_lord_balance_raw": lord_acct_bal_raw,
		"city_lord_balance_text": "%s 兩" % format_money_raw(lord_acct_bal_raw, HUD_SILVER_DECIMALS),
		"treasury_balance_raw": treas_bal_raw,
		"treasury_balance_text": "%s 兩" % format_money_raw(treas_bal_raw, HUD_SILVER_DECIMALS),
		"gov_balance_raw": gov_bal_raw,
		"gov_balance_text": "%s 兩" % format_money_raw(gov_bal_raw, HUD_SILVER_DECIMALS),
		"treasury_tax_income_raw": tb.city_tax_income_raw,
		"treasury_tax_income_text": "%s 兩" % format_money_raw(tb.city_tax_income_raw, HUD_SILVER_DECIMALS),
		"treasury_land_rent_income_raw": tb.land_rent_income_raw,
		"treasury_land_rent_income_text": "%s 兩" % format_money_raw(tb.land_rent_income_raw, HUD_SILVER_DECIMALS),
		"treasury_capex_raw": treas_capex_raw,
		"treasury_capex_text": "%s 兩" % format_money_raw(treas_capex_raw, HUD_SILVER_DECIMALS),
		"treasury_non_op_net_raw": tb.non_operating_net_raw,
		"treasury_non_op_net_text": "%s 兩" % format_signed_money_raw(tb.non_operating_net_raw, HUD_SILVER_DECIMALS),
		"donation_options": [],
		"tribute_interval_days": trib_interval_d,
		"tribute_reserve_floor_taels": proj_floor_taels,
		"tribute_reserve_floor_raw": trib_floor_raw,
		"tribute_reserve_floor_text": "%s 兩" % format_money_raw(trib_floor_raw, HUD_SILVER_DECIMALS),
		"tribute_surplus_pct": trib_pct,
		"days_until_next_tribute": days_until_trib,
		"total_city_tribute_raw": total_city_trib,
		"total_city_tribute_text": "%s 兩" % format_money_raw(total_city_trib, HUD_SILVER_DECIMALS),
		"total_gov_tribute_raw": total_gov_trib,
		"total_gov_tribute_text": "%s 兩" % format_money_raw(total_gov_trib, HUD_SILVER_DECIMALS),
		"next_estimated_tribute_raw": est_trib_raw,
		"next_estimated_tribute_text": "%s 兩" % format_money_raw(est_trib_raw, HUD_SILVER_DECIMALS),
		"recent_tribute_logs": trib_logs_ui,
		"governor_account": gov_holder,
		"governor_display_name": gov_disp,
		"is_player_mayor": is_p_gov,
		"is_player_governor": is_p_gov,
		"review_interval_days": rev_interval_d,
		"days_until_review": days_until_rev,
		"min_governor_tier": min_gov_tier,
		"mayor_term": {"remaining_days": days_until_rev},
		"election": {"is_open": false, "remaining_days": days_until_rev},
		"min_election_points": int((pg_cfg.get("tier_thresholds_points", {}) as Dictionary).get(str(min_gov_tier), 700)),
		"vacant_election_days": rev_interval_d,
		"challenge_election_days": rev_interval_d,
		"mayor_term_days": rev_interval_d,
		"can_register_mayor": false,
		"register_disabled_reason": "本港實行每 %d 日「%s」委任制（須達%s並設棧）" % [rev_interval_d, gov_title, STANDING_TIER_NAMES_ZH[clampi(min_gov_tier, 0, STANDING_TIER_NAMES_ZH.size() - 1)]],
		"player_contribution": {
			"total_points": int(standing["port_contribution_points"]),
			"standing_points": int(standing["reputation_points"]),
			"donation_points": 0,
			"tax_points": int(standing["port_contribution_points"]),
			"land_rent_points": 0,
			"building_points": 0,
			"project_points": 0,
		},
		"leaderboard": lb_rows,
		"recent_election_logs": elec_logs_ui,
		"prestige": get_player_prestige_ui_data(),
		"tax_options": [],
		"tariff_options": tariff_opts_ui,
		"workshop_land_rent_options": ws_opts_ui,
		"project_reserve_floor_taels": proj_floor_taels,
		"project_reserve_floor_raw": trib_floor_raw,
		"project_reserve_floor_text": "%s 兩" % format_money_raw(trib_floor_raw, HUD_SILVER_DECIMALS),
		"treasury_spendable_headroom_raw": spendable_raw,
		"treasury_spendable_headroom_text": "%s 兩" % format_money_raw(spendable_raw, HUD_SILVER_DECIMALS),
		"treasury_projects": treasury_projects,
	}


func build_city_yamen_treasury_ui_data(city_id: String) -> Dictionary:
	if _world == null or not is_ready() or city_id.is_empty():
		return {}
	if is_polity_governance_active():
		return _build_polity_yamen_treasury_ui_data(city_id)
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var gov_insp: Dictionary = _world.inspect_city_municipal_governance(player_account_ref(), city_id)
	if not bool(gov_insp.get("ok", false)):
		return {}

	var enabled: bool = bool(gov_insp.get("enabled", false))
	var sep_treasury: bool = sim.separate_city_treasury_enabled()
	var has_wh: bool = bool(gov_insp.get("has_warehouse", false))
	var m_scale: int = money_scale()
	var cur_cash_raw: int = player_silver_raw()
	var cur_day: int = _world.current_day()
	var rules: Dictionary = gov_insp.get("rules", {}) as Dictionary

	var city_acct_bal_raw: int = _read_ledger_account_balance_raw(sim.city_account())
	var lord_acct_bal_raw: int = _read_ledger_account_balance_raw(sim.city_lord_account())
	var treas_bal_raw: int = int(gov_insp.get("treasury_balance_raw", 0))
	var gov_bal_raw: int = int(gov_insp.get("gov_balance_raw", 0))

	var acc_eng: Accounting = _world.accounting_engine()
	var tb: Accounting.PnLBucket = (
		acc_eng.account_bucket_of(sim.municipal_treasury_account())
		if acc_eng != null else Accounting.PnLBucket.new()
	)
	var treas_capex_raw: int = tb.capex_construction_cash_raw + tb.capex_construction_materials_raw

	var cw: Dictionary = rules.get("contribution_weights", {}) as Dictionary
	var per_don_taels: int = maxi(1, int(cw.get("per_donation_taels", 100)))
	var don_pts_w: int = int(cw.get("donation_points", 1))
	var donation_options: Array = []
	for tier_v in (rules.get("donation_tiers_taels", []) as Array):
		var taels: int = int(tier_v)
		var amt_raw: int = taels * m_scale
		var est_pts: int = (taels / per_don_taels) * don_pts_w
		var can_don: bool = enabled and has_wh and cur_cash_raw >= amt_raw
		var dis_r: String = ""
		if not enabled:
			dis_r = "市政治理模組尚未啟用"
		elif not has_wh:
			dis_r = "須先於%s設立本號商棧，方可捐輸公庫" % node_name_zh(city_id)
		elif cur_cash_raw < amt_raw:
			dis_r = "本號庫銀不足 %s 兩" % format_money_raw(amt_raw, HUD_SILVER_DECIMALS)
		donation_options.append({
			"amount_taels": taels,
			"amount_raw": amt_raw,
			"amount_text": "%s 兩" % format_money_raw(amt_raw, HUD_SILVER_DECIMALS),
			"est_points": est_pts,
			"can_donate": can_don,
			"disabled_reason": dis_r,
		})

	var mt_cfg: Dictionary = rules.get("monthly_tribute", {}) as Dictionary
	var trib_interval_d: int = maxi(1, int(mt_cfg.get("interval_days", 30)))
	var trib_floor_taels: int = int(mt_cfg.get("treasury_reserve_floor_taels", 50000))
	var trib_floor_raw: int = trib_floor_taels * m_scale
	var trib_pct: int = int(mt_cfg.get("surplus_tribute_pct", 10))
	var rem_mod: int = cur_day % trib_interval_d
	var days_until_trib: int = trib_interval_d if rem_mod == 0 else (trib_interval_d - rem_mod)

	var trib_logs_ui: Array = []
	var raw_t_logs: Array = gov_insp.get("recent_tribute_logs", []) as Array
	for ti in range(raw_t_logs.size() - 1, -1, -1):
		var tl: Dictionary = raw_t_logs[ti] as Dictionary
		var d_idx: int = int(tl.get("day_index", 0))
		var g_id: String = String(tl.get("gov_id", ""))
		var g_zh: String = String(_gov_name_by_id.get(g_id, city_government_name_zh(city_id)))
		trib_logs_ui.append({
			"day_index": d_idx,
			"date_text": format_day_date_zh(d_idx),
			"gov_name_zh": g_zh,
			"treasury_before_raw": int(tl.get("treasury_before_raw", 0)),
			"treasury_before_text": "%s 兩" % format_money_raw(int(tl.get("treasury_before_raw", 0)), HUD_SILVER_DECIMALS),
			"tribute_raw": int(tl.get("tribute_raw", 0)),
			"tribute_text": "%s 兩" % format_money_raw(int(tl.get("tribute_raw", 0)), HUD_SILVER_DECIMALS),
			"treasury_after_raw": int(tl.get("treasury_after_raw", 0)),
			"treasury_after_text": "%s 兩" % format_money_raw(int(tl.get("treasury_after_raw", 0)), HUD_SILVER_DECIMALS),
		})

	var is_player_mayor: bool = bool(gov_insp.get("is_player_mayor", false))
	var gov_holder: Variant = gov_insp.get("governor_account", null)
	var gov_key: String = String(gov_insp.get("governor_key", ""))
	var mayor_term: Dictionary = (gov_insp.get("mayor_term", {}) as Dictionary).duplicate(true)
	var term_end_d: int = int(mayor_term.get("term_end_day", -1))
	if term_end_d >= 0:
		mayor_term["remaining_days"] = maxi(0, term_end_d - cur_day)
		mayor_term["elected_date_text"] = format_day_date_zh(int(mayor_term.get("elected_day", 0)))
		mayor_term["term_end_date_text"] = format_day_date_zh(term_end_d)

	var me_cfg: Dictionary = rules.get("mayor_election", {}) as Dictionary
	var min_cp: int = int(me_cfg.get("min_city_contribution_points", 50))
	var vacant_days: int = int(me_cfg.get("vacant_election_days", 7))
	var challenge_days: int = int(me_cfg.get("challenge_election_days", 14))
	var term_days: int = int(me_cfg.get("term_days", 360))

	var elec: Dictionary = (gov_insp.get("election", {}) as Dictionary).duplicate(true)
	var p_contrib: Dictionary = (gov_insp.get("player_contribution", {}) as Dictionary).duplicate(true)
	var p_pts: int = int(p_contrib.get("total_points", 0))

	var can_reg: bool = enabled and has_wh and (not is_player_mayor) and p_pts >= min_cp
	var reg_dis: String = ""
	if not enabled:
		reg_dis = "市政治理模組尚未啟用"
	elif not has_wh:
		reg_dis = "須先於%s設立本號商棧" % node_name_zh(city_id)
	elif is_player_mayor:
		reg_dis = "本號已為%s現任市長" % node_name_zh(city_id)
	elif bool(elec.get("is_open", false)) and bool(elec.get("player_registered", false)):
		can_reg = false
		reg_dis = "本號已登記參選，尚餘 %d 天評選揭曉" % int(elec.get("remaining_days", 0))
	elif p_pts < min_cp:
		can_reg = false
		reg_dis = "本港貢獻 %s 點，尚差 %s 點（滿 %s 點可參選）" % [
			format_int_comma(p_pts),
			format_int_comma(min_cp - p_pts),
			format_int_comma(min_cp),
		]

	var lb_rows: Array = []
	var raw_lb: Array = gov_insp.get("leaderboard", []) as Array
	for idx in range(raw_lb.size()):
		var r: Dictionary = raw_lb[idx] as Dictionary
		var acct_v: Variant = r.get("account", [])
		var ak: String = String(r.get("account_key", ""))
		var is_p: bool = false
		if acct_v is Array and (acct_v as Array).size() >= 2:
			is_p = (
				String((acct_v as Array)[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
				and String((acct_v as Array)[1]) == _player_id
			)
		lb_rows.append({
			"rank": idx + 1,
			"account_key": ak,
			"display_name": _municipal_account_display_name(acct_v),
			"is_player": is_p,
			"is_incumbent": (not gov_key.is_empty() and ak == gov_key),
			"total_points": int(r.get("total_points", 0)),
			"donation_points": int(r.get("donation_points", 0)),
			"tax_points": int(r.get("tax_points", 0)),
			"land_rent_points": int(r.get("land_rent_points", 0)),
			"building_points": int(r.get("building_points", 0)),
			"project_points": int(r.get("project_points", 0)),
			"donations_raw": int(r.get("donations_raw", 0)),
			"donations_text": "%s 兩" % format_money_raw(int(r.get("donations_raw", 0)), HUD_SILVER_DECIMALS),
			"trade_tax_raw": int(r.get("trade_tax_raw", 0)),
			"trade_tax_text": "%s 兩" % format_money_raw(int(r.get("trade_tax_raw", 0)), HUD_SILVER_DECIMALS),
			"land_rent_raw": int(r.get("land_rent_raw", 0)),
			"land_rent_text": "%s 兩" % format_money_raw(int(r.get("land_rent_raw", 0)), HUD_SILVER_DECIMALS),
			"owned_houses": int(r.get("owned_houses", 0)),
			"owned_workshops": int(r.get("owned_workshops", 0)),
		})

	var elec_logs_ui: Array = []
	var raw_e_logs: Array = gov_insp.get("recent_election_logs", []) as Array
	for ei in range(raw_e_logs.size() - 1, -1, -1):
		var el: Dictionary = raw_e_logs[ei] as Dictionary
		var d_idx_e: int = int(el.get("day_index", 0))
		elec_logs_ui.append({
			"day_index": d_idx_e,
			"date_text": format_day_date_zh(d_idx_e),
			"winner_name": _municipal_account_display_name(el.get("winner_account", [])),
			"winner_key": String(el.get("winner_key", "")),
			"winner_points": int(el.get("winner_points", 0)),
			"candidate_count": int(el.get("candidate_count", 0)),
			"is_term_renewal": bool(el.get("is_term_renewal", false)),
		})

	var mp_cfg: Dictionary = rules.get("mayor_powers", {}) as Dictionary
	var allowed_rates: Array = mp_cfg.get("allowed_trade_tax_rates_pct", [0, 1, 2, 3, 4, 5]) as Array
	var tax_cd_days: int = int(mp_cfg.get("tax_rate_cooldown_days", 30))
	var tax_cd_rem: int = int(gov_insp.get("tax_cooldown_remaining_days", 0))
	var cur_tax_bp: int = int(gov_insp.get("trade_tax_rate_bp", 0))

	var tax_options: Array = []
	for pct_v in allowed_rates:
		var pct: int = int(pct_v)
		var is_cur_tax: bool = (pct * 100 == cur_tax_bp)
		var can_apply_tax: bool = enabled and is_player_mayor and tax_cd_rem <= 0 and (not is_cur_tax)
		var tax_dis: String = ""
		if not enabled:
			tax_dis = "市政治理模組尚未啟用"
		elif not is_player_mayor:
			tax_dis = "唯有本港現任玩家市長方可調整港稅"
		elif is_cur_tax:
			tax_dis = "目前即為 %d%% 稅率" % pct
		elif tax_cd_rem > 0:
			tax_dis = "調稅冷卻中，尚餘 %d 天" % tax_cd_rem
		tax_options.append({
			"rate_pct": pct,
			"label": "%d%%" % pct,
			"is_current": is_cur_tax,
			"can_apply": can_apply_tax,
			"disabled_reason": tax_dis,
		})

	var proj_floor_taels: int = int(mp_cfg.get("port_project_post_fee_reserve_floor_taels", 20000))
	var proj_floor_raw: int = proj_floor_taels * m_scale
	var spendable_raw: int = maxi(0, treas_bal_raw - proj_floor_raw)
	var pp_ui: Dictionary = build_port_projects_ui_data(city_id)
	var treasury_projects: Array = []
	for p_v in (pp_ui.get("projects", []) as Array):
		var p: Dictionary = (p_v as Dictionary).duplicate(true)
		var fee_raw: int = int(p.get("cash_fee_raw", 0))
		var post_bal_raw: int = treas_bal_raw - fee_raw
		var meets_floor: bool = post_bal_raw >= proj_floor_raw
		var st_s: String = String(p.get("status", ""))
		var can_start_tr: bool = (
			enabled
			and sep_treasury
			and is_player_mayor
			and st_s == PortProjects.STATUS_AVAILABLE
			and meets_floor
		)
		var tr_dis: String = ""
		if st_s == PortProjects.STATUS_AVAILABLE:
			if not enabled:
				tr_dis = "市政治理模組尚未啟用"
			elif not sep_treasury:
				tr_dis = "本港尚未啟用獨立市政公庫"
			elif not is_player_mayor:
				tr_dis = "須當選本港市長方可代公庫立項"
			elif not meets_floor:
				tr_dis = "扣費後公庫餘額（%s 兩）低於 %s 兩安全底線" % [
					format_money_raw(post_bal_raw, HUD_SILVER_DECIMALS),
					format_money_raw(proj_floor_raw, HUD_SILVER_DECIMALS),
				]
		p["post_fee_balance_raw"] = post_bal_raw
		p["post_fee_balance_text"] = "%s 兩" % format_money_raw(post_bal_raw, HUD_SILVER_DECIMALS)
		p["meets_reserve_floor"] = meets_floor
		p["can_start_treasury"] = can_start_tr
		p["treasury_disabled_reason"] = tr_dis
		treasury_projects.append(p)

	return {
		"ok": true,
		"enabled": enabled,
		"separate_city_treasury_enabled": sep_treasury,
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"gov_id": String(gov_insp.get("gov_entity_id", "")),
		"gov_name_zh": city_government_name_zh(city_id),
		"has_warehouse": has_wh,
		"player_silver_raw": cur_cash_raw,
		"player_silver_text": format_player_silver_2dp(),
		"harbor_depth": String(pp_ui.get("harbor_depth", city_harbor_depth(city_id))),
		"depth_label": String(pp_ui.get("depth_label", "淺水泊港")),
		"shipyard_tier_zh": String(pp_ui.get("shipyard_tier_zh", "小型船塢")),
		"trade_tax_rate_bp": cur_tax_bp,
		"trade_tax_text": city_trade_tax_text(city_id),
		"tax_cooldown_days": tax_cd_days,
		"tax_cooldown_remaining_days": tax_cd_rem,
		"city_balance_raw": city_acct_bal_raw,
		"city_balance_text": "%s 兩" % format_money_raw(city_acct_bal_raw, HUD_SILVER_DECIMALS),
		"city_lord_balance_raw": lord_acct_bal_raw,
		"city_lord_balance_text": "%s 兩" % format_money_raw(lord_acct_bal_raw, HUD_SILVER_DECIMALS),
		"treasury_balance_raw": treas_bal_raw,
		"treasury_balance_text": "%s 兩" % format_money_raw(treas_bal_raw, HUD_SILVER_DECIMALS),
		"gov_balance_raw": gov_bal_raw,
		"gov_balance_text": "%s 兩" % format_money_raw(gov_bal_raw, HUD_SILVER_DECIMALS),
		"treasury_tax_income_raw": tb.city_tax_income_raw,
		"treasury_tax_income_text": "%s 兩" % format_money_raw(tb.city_tax_income_raw, HUD_SILVER_DECIMALS),
		"treasury_land_rent_income_raw": tb.land_rent_income_raw,
		"treasury_land_rent_income_text": "%s 兩" % format_money_raw(tb.land_rent_income_raw, HUD_SILVER_DECIMALS),
		"treasury_capex_raw": treas_capex_raw,
		"treasury_capex_text": "%s 兩" % format_money_raw(treas_capex_raw, HUD_SILVER_DECIMALS),
		"treasury_non_op_net_raw": tb.non_operating_net_raw,
		"treasury_non_op_net_text": "%s 兩" % format_signed_money_raw(tb.non_operating_net_raw, HUD_SILVER_DECIMALS),
		"donation_options": donation_options,
		"tribute_interval_days": trib_interval_d,
		"tribute_reserve_floor_taels": trib_floor_taels,
		"tribute_reserve_floor_raw": trib_floor_raw,
		"tribute_reserve_floor_text": "%s 兩" % format_money_raw(trib_floor_raw, HUD_SILVER_DECIMALS),
		"tribute_surplus_pct": trib_pct,
		"days_until_next_tribute": days_until_trib,
		"total_city_tribute_raw": int(gov_insp.get("total_city_tribute_raw", 0)),
		"total_city_tribute_text": "%s 兩" % format_money_raw(int(gov_insp.get("total_city_tribute_raw", 0)), HUD_SILVER_DECIMALS),
		"total_gov_tribute_raw": int(gov_insp.get("total_gov_tribute_raw", 0)),
		"total_gov_tribute_text": "%s 兩" % format_money_raw(int(gov_insp.get("total_gov_tribute_raw", 0)), HUD_SILVER_DECIMALS),
		"next_estimated_tribute_raw": int(gov_insp.get("next_estimated_tribute_raw", 0)),
		"next_estimated_tribute_text": "%s 兩" % format_money_raw(int(gov_insp.get("next_estimated_tribute_raw", 0)), HUD_SILVER_DECIMALS),
		"recent_tribute_logs": trib_logs_ui,
		"governor_account": gov_holder,
		"governor_display_name": _municipal_account_display_name(gov_holder),
		"is_player_mayor": is_player_mayor,
		"mayor_term": mayor_term,
		"election": elec,
		"min_election_points": min_cp,
		"vacant_election_days": vacant_days,
		"challenge_election_days": challenge_days,
		"mayor_term_days": term_days,
		"can_register_mayor": can_reg,
		"register_disabled_reason": reg_dis,
		"player_contribution": p_contrib,
		"leaderboard": lb_rows,
		"recent_election_logs": elec_logs_ui,
		"prestige": get_player_prestige_ui_data(),
		"tax_options": tax_options,
		"project_reserve_floor_taels": proj_floor_taels,
		"project_reserve_floor_raw": proj_floor_raw,
		"project_reserve_floor_text": "%s 兩" % format_money_raw(proj_floor_raw, HUD_SILVER_DECIMALS),
		"treasury_spendable_headroom_raw": spendable_raw,
		"treasury_spendable_headroom_text": "%s 兩" % format_money_raw(spendable_raw, HUD_SILVER_DECIMALS),
		"treasury_projects": treasury_projects,
	}


func execute_donate_to_city_treasury(city_id: String, amount_taels: int) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var res: Dictionary = _world.player_donate_to_city_treasury(player_account_ref(), city_id, amount_taels)
	if not bool(res.get("ok", false)):
		return res
	res["message"] = "已自本號庫銀捐輸 %s 兩予%s市政公庫" % [
		format_money_raw(amount_taels * money_scale(), HUD_SILVER_DECIMALS),
		node_name_zh(city_id),
	]
	return res


func execute_register_mayor_election(city_id: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var res: Dictionary = _world.player_register_mayor_candidacy(player_account_ref(), city_id)
	if not bool(res.get("ok", false)):
		return res
	var elec: Dictionary = res.get("election", {}) as Dictionary
	var rem_d: int = maxi(0, int(elec.get("resolve_day", _world.current_day())) - _world.current_day())
	res["message"] = "已於%s市舶司登記參選市長（預計 %d 日後評選揭曉）" % [
		node_name_zh(city_id),
		rem_d,
	]
	return res


func execute_mayor_set_trade_tax_rate(city_id: String, rate_pct: int) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	var res: Dictionary = _world.mayor_set_city_trade_tax_rate(player_account_ref(), city_id, rate_pct)
	if not bool(res.get("ok", false)):
		return res
	res["message"] = "已將%s貿易港稅調整為 %d%%" % [
		node_name_zh(city_id),
		rate_pct,
	]
	return res


func execute_governor_set_port_policy(city_id: String, tariff_bp: int, non_gov_ws_mult_pct: int) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	if not is_polity_governance_active():
		return {"ok": false, "error": "Disabled", "message": "本局未啟用商首施政制度"}
	var tariff_bf: Array = BigFrac.make_ints(tariff_bp, 10000)
	var ws_mult_bf: Array = BigFrac.make_ints(non_gov_ws_mult_pct, 100)
	var res: Dictionary = _world.set_governor_port_policy(player_account_ref(), city_id, tariff_bf, ws_mult_bf)
	if not bool(res.get("ok", false)):
		var cd_r: int = int(res.get("cooldown_remaining_days", 0))
		if cd_r > 0:
			res["message"] = "施政冷卻中，尚餘 %d 日方可再度核定" % cd_r
		elif String(res.get("error", "")) == "PermissionError":
			res["message"] = "僅現任本港%s可核定轄港政令" % city_governor_title_zh(city_id)
		else:
			res["message"] = "核定轄港政令失敗"
		return res
	var t_pct: int = int(tariff_bp / 100)
	var m_txt: String = "%d.%dx" % [int(non_gov_ws_mult_pct / 100), int((non_gov_ws_mult_pct % 100) / 10)]
	res["message"] = "已核定%s政令：外商關稅 %d%%、外商工坊地租 %s" % [node_name_zh(city_id), t_pct, m_txt]
	return res


func execute_authorize_governor_port_project(city_id: String, project_id: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	if not is_polity_governance_active():
		return execute_mayor_start_port_project(city_id, project_id)
	var pg: RefCounted = _world.polity_governance()
	var res: Dictionary = pg.call(
		"authorize_governor_port_project",
		_world.world_ctx(),
		city_id,
		player_account_ref(),
		project_id,
		_world.active_round_index()
	) as Dictionary
	if not bool(res.get("ok", false)):
		res["message"] = String(res.get("message", "授權公庫造港工程失敗（須為在任%s且公庫餘額充足）" % city_governor_title_zh(city_id)))
		return res
	refresh_port_tiers()
	var proj: Dictionary = res.get("project", {}) as Dictionary
	res["project_id"] = String(proj.get("project_id", project_id))
	res["message"] = "已代%s市政公庫授權立項「%s」，公開市場急單已同步掛出" % [
		node_name_zh(city_id),
		String(proj.get("display_name_zh", project_id)),
	]
	return res


func execute_mayor_start_port_project(city_id: String, project_type: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "RuntimeError", "message": "世界尚未初始化"}
	if is_polity_governance_active():
		return execute_authorize_governor_port_project(city_id, project_type)
	var res: Dictionary = _world.mayor_start_port_project(player_account_ref(), city_id, project_type)
	if not bool(res.get("ok", false)):
		return res
	refresh_port_tiers()
	var proj: Dictionary = res.get("project", {}) as Dictionary
	res["project_id"] = String(proj.get("project_id", ""))
	res["message"] = "已代%s市政公庫立項「%s」，公開市場急單已同步掛出" % [
		node_name_zh(city_id),
		String(proj.get("display_name_zh", project_type)),
	]
	return res


# ==============================================================================
# M7-3 Batch 3：7. 牙行與商會情報（純整數 / BigFrac，3A 真實 F2 情報鮮度）
# ==============================================================================

func _base_trade_ship_speed_bf() -> Array:
	var sum_bf: Array = BigFrac.zero()
	var cnt: int = 0
	for st_v in (_bundle.get("ship_types", []) as Array):
		var st: Dictionary = st_v
		if bool(st.get("buildable", false)) and String(st.get("ship_role", "")) == "trade":
			var sp_s: Variant = st.get("speed_cells_per_tick", null)
			if sp_s != null:
				var sp_bf: Array = BigFrac.from_variant(sp_s)
				if not sp_bf.is_empty() and BigFrac.sign_of(sp_bf) > 0:
					sum_bf = BigFrac.add(sum_bf, sp_bf)
					cnt += 1
	if cnt <= 0:
		return BigFrac.one()
	return BigFrac.div(sum_bf, BigFrac.from_int(cnt))


func _buy_order_source_label(ord: Dictionary) -> String:
	var purpose: String = String(ord.get("purpose", ""))
	var ckind: String = String(ord.get("construction_kind", "")) if ord.get("construction_kind", null) != null else ""
	var target_id: String = String(ord.get("target_id", ""))
	var owner_v: Variant = ord.get("owner_account", [])
	var owner_type: String = ""
	if owner_v is Array and (owner_v as Array).size() >= 1:
		owner_type = String((owner_v as Array)[0])
	if purpose == BuyOrders.PURPOSE_SHIPBUILDING:
		return "造船急單"
	if purpose == BuyOrders.PURPOSE_DEFENSE:
		return "城防急單"
	if purpose == BuyOrders.PURPOSE_RELIEF:
		return "賑災急單"
	if purpose == BuyOrders.PURPOSE_PLAYER_ORDER:
		return "本號委託"
	if purpose == BuyOrders.PURPOSE_CONSTRUCTION:
		if owner_type == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]:
			return "公庫城建"
		if owner_type == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
			return "商號營建"
		if owner_type == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
			return "本號營建"
		if target_id.begins_with("proj_") or ckind.is_empty():
			return "港務工程急單"
		if ckind == "housing":
			return "住宅城建急單"
		if ckind == "workshop":
			return "工坊城建急單"
		return "城建急單"
	return "公開急單"


func _player_docked_port_set() -> Dictionary:
	var out: Dictionary = {}
	if _world == null:
		return out
	for fl_v in all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			var pid: String = String(fl.current_port_id)
			if not pid.is_empty():
				out[pid] = true
	return out


func _player_fleet_total_cargo_by_good() -> Dictionary:
	var out: Dictionary = {}
	if _world == null:
		return out
	for fl_v in all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl == null:
			continue
		for g_v in _active_goods_list:
			var gid: String = String((g_v as Dictionary).get("good_id", ""))
			if gid.is_empty():
				continue
			var q_raw: int = fl.cargo_hold.quantity_of(gid)
			if q_raw > 0:
				out[gid] = int(out.get(gid, 0)) + q_raw
	return out


func _guild_intel_freshness_label(vis_tier: int, age_days: int, is_baseline: bool = false) -> String:
	if vis_tier == VISIBILITY_TIER_LIVE:
		return "即時"
	if is_baseline:
		if age_days >= 1:
			return "舊錄（%d 日前）" % age_days
		return "市舶舊錄"
	if age_days <= 0:
		return "今日"
	return "%d 日前" % age_days


func _guild_supply_status_label(sim: SingleCitySimulation, good_id: String, stock_raw: int, is_live: bool) -> String:
	if is_live and sim != null:
		var band: int = clampi(sim.market().current_band(good_id), 0, BAND_DISPLAY_LABELS.size() - 1)
		return String(BAND_DISPLAY_LABELS[band])
	if stock_raw <= 0:
		return "缺貨"
	return "快照估量"


func build_broker_guild_ui_data(
		selected_good_id: String = "",
		only_live_arbitrage: bool = false,
		buy_order_good_filter: String = "") -> Dictionary:
	var goods_list: Array = active_goods_list()
	if _world == null or not is_ready():
		return {
			"ok": false,
			"active_goods": goods_list,
			"price_rows": [],
			"arbitrage_rows": [],
			"buy_order_rows": [],
			"buy_order_filter_goods": [],
			"overview_rows": [],
			"live_port_count": 0,
			"known_port_count": 0,
			"total_port_count": 0,
			"active_buy_order_count": 0,
		}

	var cur_tick: int = _world.current_tick()
	var tpd: int = maxi(1, int(_defaults.get("ticks_per_day", 24)))
	var m_scale: int = money_scale()
	var q_scale: int = maxi(1, qty_scale())
	var m_scale_bf: Array = BigFrac.from_int(m_scale)
	var one_bf: Array = BigFrac.one()

	var eff_good_id: String = selected_good_id
	if eff_good_id.is_empty() and not goods_list.is_empty():
		eff_good_id = String((goods_list[0] as Dictionary).get("good_id", ""))
	var good_valid: bool = false
	for g_v in goods_list:
		if String((g_v as Dictionary).get("good_id", "")) == eff_good_id:
			good_valid = true
			break
	if not good_valid and not goods_list.is_empty():
		eff_good_id = String((goods_list[0] as Dictionary).get("good_id", ""))

	var bi_v: Variant = _built.get("broker_intel", null)
	var owner_snaps: Dictionary = {}
	var global_broadcast_orders: bool = true
	if bi_v != null and (bi_v is BrokerIntel):
		var bi: BrokerIntel = bi_v as BrokerIntel
		owner_snaps = bi.owner_ledger_snapshot(_player_account_ref)
		global_broadcast_orders = bool(bi.config().get("global_broadcast_buy_orders", true))

	var docked_ports: Dictionary = _player_docked_port_set()
	var fleet_cargo_by_good: Dictionary = _player_fleet_total_cargo_by_good()
	var city_ids: Array = _world.list_city_ids()
	var player_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var home_pid: String = player_home_port_id()

	# [A2/G39-W1B] 預先整理 18 港視野與鮮度（使用 broker_intel 第 0 天基準快照，絕不偷讀非在場港即時價／稅）
	var port_meta: Dictionary = {}
	var live_port_count: int = 0
	var known_port_count: int = 0
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		var wh: Warehouse = _world.get_player_warehouse(cid, _player_id)
		var has_wh: bool = (wh != null)
		var has_docked: bool = docked_ports.has(cid)
		var is_live: bool = has_wh or has_docked
		var raw_snap: TraderIntel.CityMarketIntel = owner_snaps.get(cid, null) as TraderIntel.CityMarketIntel
		var has_snap: bool = (not is_live and raw_snap != null and raw_snap.observed_tick >= 0)
		var is_baseline: bool = (has_snap and raw_snap.observed_tick == 0)
		var vis_tier: int = VISIBILITY_TIER_LIVE if is_live else VISIBILITY_TIER_KNOWN
		var snap: TraderIntel.CityMarketIntel = raw_snap if has_snap else null
		if is_live:
			live_port_count += 1
		known_port_count += 1
		var age_days: int = 0
		if not is_live:
			if has_snap:
				age_days = maxi(0, cur_tick - snap.observed_tick) / tpd
			else:
				age_days = maxi(0, cur_tick) / tpd
				is_baseline = true
		var freshness: String = "live" if is_live else ("baseline" if is_baseline else "snapshot")
		var freshness_label: String = _guild_intel_freshness_label(vis_tier, age_days, is_baseline)
		var tax_bf: Array = _snapshot_base_trade_tax_bf(cid)
		var buy_mult_bf: Array = BigFrac.add(one_bf, tax_bf)
		var sell_mult_bf: Array = BigFrac.sub(one_bf, tax_bf)
		if BigFrac.sign_of(sell_mult_bf) < 0:
			sell_mult_bf = BigFrac.zero()
		port_meta[cid] = {
			"sim": sim,
			"wh": wh,
			"has_wh": has_wh,
			"has_docked": has_docked,
			"is_live": is_live,
			"is_baseline": is_baseline,
			"vis_tier": vis_tier,
			"snap": snap,
			"has_snap": has_snap,
			"age_days": age_days,
			"freshness": freshness,
			"freshness_label": freshness_label,
			"buy_mult_bf": buy_mult_bf,
			"sell_mult_bf": sell_mult_bf,
		}

	# ---------- 分頁一左：單貨 18 港比價表（開局基準快照＋實需狀態） ----------
	var price_rows: Array = []
	var best_buy_raw: int = -1
	var best_sell_raw: int = -1
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		if not port_meta.has(cid):
			continue
		var pm: Dictionary = port_meta[cid]
		var sim: SingleCitySimulation = pm["sim"] as SingleCitySimulation
		var wh: Warehouse = pm["wh"] as Warehouse
		var snap: TraderIntel.CityMarketIntel = pm["snap"] as TraderIntel.CityMarketIntel
		var is_live: bool = bool(pm["is_live"])
		var has_snap: bool = bool(pm["has_snap"])
		var vis_tier: int = int(pm["vis_tier"])
		var buy_mult_bf: Array = pm["buy_mult_bf"] as Array
		var sell_mult_bf: Array = pm["sell_mult_bf"] as Array

		var spot_bf: Array = []
		var stock_raw: int = 0
		var dem_bf: Array = BigFrac.zero()
		var is_spec: bool = sim.market().is_specialty(eff_good_id)
		var known: bool = false
		if is_live:
			spot_bf = BigFrac.from_int_frac(sim.market().current_price(eff_good_id))
			stock_raw = sim.market().max_buyable_quantity(eff_good_id)
			var dc_v: Variant = sim.market().daily_consumption.get(eff_good_id, null)
			if dc_v is PackedInt64Array:
				dem_bf = BigFrac.from_int_frac(dc_v as PackedInt64Array)
			known = not spot_bf.is_empty()
		elif has_snap:
			spot_bf = snap.current_price_big(eff_good_id)
			stock_raw = snap.stock_of(eff_good_id)
			is_spec = snap.is_specialty(eff_good_id)
			dem_bf = snap.true_consumption_of(eff_good_id)
			known = not spot_bf.is_empty()

		var dem_info: Dictionary = _classify_demand_metrics(dem_bf, q_scale)
		var buy_ref_raw: int = -1
		var sell_ref_raw: int = -1
		var buy_ref_text: String = "暫無報價"
		var sell_ref_text: String = "暫無報價"
		var stock_units: int = -1
		var stock_text: String = "—"
		var supply_text: String = String(dem_info["demand_status_zh"])
		if known:
			var buy_bf: Array = BigFrac.mul(spot_bf, buy_mult_bf)
			var sell_bf: Array = BigFrac.mul(spot_bf, sell_mult_bf)
			buy_ref_raw = BigFrac.round_half_to_even_int(BigFrac.mul(buy_bf, m_scale_bf))
			sell_ref_raw = BigFrac.round_half_to_even_int(BigFrac.mul(sell_bf, m_scale_bf))
			buy_ref_text = format_money_raw(buy_ref_raw, HUD_SILVER_DECIMALS)
			sell_ref_text = format_money_raw(sell_ref_raw, HUD_SILVER_DECIMALS)
			stock_units = stock_raw / q_scale
			stock_text = format_int_comma(stock_units)
			supply_text = _guild_supply_status_label(sim, eff_good_id, stock_raw, is_live)
			if stock_raw > 0 and (best_buy_raw < 0 or buy_ref_raw < best_buy_raw):
				best_buy_raw = buy_ref_raw
			if bool(dem_info["has_real_demand"]) and (best_sell_raw < 0 or sell_ref_raw > best_sell_raw):
				best_sell_raw = sell_ref_raw

		var wh_units: int = (wh.quantity_of(eff_good_id) / q_scale) if wh != null else 0
		price_rows.append({
			"city_id": cid,
			"name_zh": node_name_zh(cid),
			"known": known,
			"is_known": known,
			"is_live": is_live,
			"is_baseline": bool(pm["is_baseline"]),
			"visibility_tier": vis_tier,
			"freshness": String(pm["freshness"]),
			"freshness_label": String(pm["freshness_label"]),
			"age_days": int(pm["age_days"]),
			"buy_ref_raw": buy_ref_raw,
			"buy_ref_text": buy_ref_text,
			"sell_ref_raw": sell_ref_raw,
			"sell_ref_text": sell_ref_text,
			"stock_raw": stock_raw,
			"stock_units": stock_units,
			"stock_text": stock_text,
			"supply_status_text": supply_text,
			"est_daily_demand_raw": int(dem_info["est_daily_demand_raw"]),
			"est_daily_demand_units": int(dem_info["est_daily_demand_units"]),
			"has_real_demand": bool(dem_info["has_real_demand"]),
			"demand_status_zh": String(dem_info["demand_status_zh"]),
			"player_wh_units": wh_units,
			"player_wh_text": format_int_comma(wh_units) if wh != null else "—",
			"has_warehouse": wh != null,
			"is_specialty": is_spec,
			"is_best_buy": false,
			"is_best_sell": false,
		})

	for pr_v in price_rows:
		var pr: Dictionary = pr_v
		if bool(pr["known"]):
			if best_buy_raw >= 0 and int(pr["stock_raw"]) > 0 and int(pr["buy_ref_raw"]) == best_buy_raw:
				pr["is_best_buy"] = true
			if best_sell_raw >= 0 and bool(pr["has_real_demand"]) and int(pr["sell_ref_raw"]) == best_sell_raw:
				pr["is_best_sell"] = true

	price_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ak: bool = bool(a["known"])
		var bk: bool = bool(b["known"])
		if ak != bk:
			return ak
		if ak:
			var ab: int = int(a["buy_ref_raw"])
			var bb: int = int(b["buy_ref_raw"])
			if ab != bb:
				return ab < bb
		return String(a["city_id"]) < String(b["city_id"]))

	# ---------- 分頁一右：跨港套利排行（實需優先） ----------
	var avg_speed_bf: Array = _base_trade_ship_speed_bf()
	var chart: SeaChart = _world.sea_chart()
	var arbitrage_rows: Array = []
	for g_v in goods_list:
		var g_meta: Dictionary = g_v
		var gid: String = String(g_meta.get("good_id", ""))
		if gid.is_empty():
			continue
		var best_buy_cid: String = ""
		var best_buy_bf: Array = []
		var best_buy_live: bool = false
		var best_buy_fresh_lbl: String = ""
		var best_sell_cid: String = ""
		var best_sell_bf: Array = []
		var best_sell_live: bool = false
		var best_sell_fresh_lbl: String = ""
		var best_sell_has_demand: bool = false
		for cid_v in city_ids:
			var cid: String = String(cid_v)
			if not port_meta.has(cid):
				continue
			var pm: Dictionary = port_meta[cid]
			var is_live: bool = bool(pm["is_live"])
			var vis_tier: int = int(pm["vis_tier"])
			if vis_tier == VISIBILITY_TIER_UNKNOWN:
				continue
			if only_live_arbitrage and not is_live:
				continue
			var sim: SingleCitySimulation = pm["sim"] as SingleCitySimulation
			var snap: TraderIntel.CityMarketIntel = pm["snap"] as TraderIntel.CityMarketIntel
			var spot_bf: Array = []
			var stock_raw: int = 0
			var dem_bf: Array = BigFrac.zero()
			if is_live:
				spot_bf = BigFrac.from_int_frac(sim.market().current_price(gid))
				stock_raw = sim.market().max_buyable_quantity(gid)
				var dc_v: Variant = sim.market().daily_consumption.get(gid, null)
				if dc_v is PackedInt64Array:
					dem_bf = BigFrac.from_int_frac(dc_v as PackedInt64Array)
			elif bool(pm["has_snap"]):
				spot_bf = snap.current_price_big(gid)
				stock_raw = snap.stock_of(gid)
				dem_bf = snap.true_consumption_of(gid)
			if spot_bf.is_empty():
				continue
			var b_bf: Array = BigFrac.mul(spot_bf, pm["buy_mult_bf"] as Array)
			var s_bf: Array = BigFrac.mul(spot_bf, pm["sell_mult_bf"] as Array)
			var has_dem: bool = (BigFrac.sign_of(dem_bf) > 0)
			if stock_raw > 0:
				if best_buy_cid.is_empty() or BigFrac.cmp(b_bf, best_buy_bf) < 0:
					best_buy_cid = cid
					best_buy_bf = b_bf
					best_buy_live = is_live
					best_buy_fresh_lbl = String(pm["freshness_label"])
			var take_sell: bool = false
			if best_sell_cid.is_empty():
				take_sell = true
			elif has_dem != best_sell_has_demand:
				take_sell = has_dem
			elif BigFrac.cmp(s_bf, best_sell_bf) > 0:
				take_sell = true
			if take_sell:
				best_sell_cid = cid
				best_sell_bf = s_bf
				best_sell_live = is_live
				best_sell_fresh_lbl = String(pm["freshness_label"])
				best_sell_has_demand = has_dem
		if best_buy_cid.is_empty() or best_sell_cid.is_empty() or best_buy_cid == best_sell_cid:
			continue
		var spread_bf: Array = BigFrac.sub(best_sell_bf, best_buy_bf)
		if BigFrac.sign_of(spread_bf) <= 0:
			continue
		var dist_bf: Array = BigFrac.zero()
		var voyage_hours: int = 1
		if chart != null:
			var r_res: Dictionary = chart.shortest_route(best_buy_cid, best_sell_cid)
			if bool(r_res.get("ok", false)):
				var rt: Dictionary = r_res["route"]
				dist_bf = BigFrac.from_int_frac(rt["total"])
				var hrs_bf: Array = BigFrac.div(dist_bf, avg_speed_bf)
				voyage_hours = maxi(1, BigFrac.ceil_int(hrs_bf))
		var spread_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(spread_bf, m_scale_bf))
		var profit_per_hr_bf: Array = BigFrac.div(spread_bf, BigFrac.from_int(voyage_hours))
		var pph_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(profit_per_hr_bf, m_scale_bf))
		var fresh_pair: String = "雙港即時" if (best_buy_live and best_sell_live) else (
			"買 %s · 賣 %s" % [best_buy_fresh_lbl, best_sell_fresh_lbl]
		)
		var v_days: int = voyage_hours / tpd
		var v_rem_h: int = voyage_hours % tpd
		var voyage_text: String = ("%d日%d時" % [v_days, v_rem_h]) if v_days > 0 else ("%d時" % v_rem_h)
		arbitrage_rows.append({
			"good_id": gid,
			"good_name_zh": good_name_zh(gid),
			"buy_city_id": best_buy_cid,
			"buy_city_name": node_name_zh(best_buy_cid),
			"sell_city_id": best_sell_cid,
			"sell_city_name": node_name_zh(best_sell_cid),
			"buy_ref_text": format_frac_decimal(best_buy_bf, HUD_SILVER_DECIMALS),
			"sell_ref_text": format_frac_decimal(best_sell_bf, HUD_SILVER_DECIMALS),
			"spread_raw": spread_raw,
			"spread_bf": spread_bf,
			"spread_text": "+%s 兩" % format_money_raw(spread_raw, HUD_SILVER_DECIMALS),
			"distance_text": format_frac_decimal(dist_bf, 0),
			"voyage_hours": voyage_hours,
			"voyage_text": voyage_text,
			"profit_per_hr_bf": profit_per_hr_bf,
			"profit_per_hr_raw": pph_raw,
			"profit_per_hr_text": format_money_raw(pph_raw, HUD_SILVER_DECIMALS),
			"both_live": (best_buy_live and best_sell_live),
			"has_real_demand": best_sell_has_demand,
			"freshness_text": fresh_pair,
		})

	arbitrage_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ad: bool = bool(a.get("has_real_demand", false))
		var bd: bool = bool(b.get("has_real_demand", false))
		if ad != bd:
			return ad
		var c: int = BigFrac.cmp(a["profit_per_hr_bf"] as Array, b["profit_per_hr_bf"] as Array)
		if c != 0:
			return c > 0
		var c2: int = int(b["spread_raw"]) - int(a["spread_raw"])
		if c2 != 0:
			return c2 > 0
		return String(a["good_id"]) < String(b["good_id"]))

	# ---------- 分頁二：[A2] 僅顯示本號駐留／設棧（Tier 1）港口活躍急單 ----------
	var all_orders_raw: Array = []
	var order_goods_set: Dictionary = {}
	if global_broadcast_orders:
		Int128Math.clear_error()
		for cid_v in city_ids:
			var cid: String = String(cid_v)
			if not port_meta.has(cid):
				continue
			var pm: Dictionary = port_meta[cid]
			if not bool(pm["is_live"]):
				continue
			var sim: SingleCitySimulation = pm["sim"] as SingleCitySimulation
			var bo_book: BuyOrders = sim.buy_order_book()
			if bo_book == null or bo_book.is_empty():
				continue
			var mkt: Market = sim.market()
			var wh: Warehouse = pm["wh"] as Warehouse
			for o_v in bo_book.list_active_orders():
				var ord: Dictionary = o_v
				var rem_raw: int = int(ord.get("remaining_qty_raw", 0))
				if rem_raw <= 0:
					continue
				var gid: String = String(ord.get("good_id", ""))
				order_goods_set[gid] = true
				var eff_bf: Array = BuyOrders.effective_buy_order_unit_price(ord, mkt)
				if eff_bf.is_empty():
					eff_bf = BigFrac.from_int_frac(mkt.current_price(gid))
				var eff_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(eff_bf, m_scale_bf))
				var wh_units: int = (wh.quantity_of(gid) / q_scale) if wh != null else 0
				var ship_units: int = int(fleet_cargo_by_good.get(gid, 0)) / q_scale
				all_orders_raw.append({
					"order_id": String(ord.get("order_id", "")),
					"city_id": cid,
					"city_name_zh": node_name_zh(cid),
					"good_id": gid,
					"good_name_zh": good_name_zh(gid),
					"unit_price_raw": eff_raw,
					"unit_price_bf": eff_bf,
					"unit_price_text": "%s 兩" % format_money_raw(eff_raw, HUD_SILVER_DECIMALS),
					"remaining_qty_raw": rem_raw,
					"remaining_units": rem_raw / q_scale,
					"remaining_text": "%s 件" % format_qty_raw(rem_raw, 0),
					"source_label": _buy_order_source_label(ord),
					"created_day": int(ord.get("created_day", 1)),
					"player_wh_units": wh_units,
					"player_wh_text": format_int_comma(wh_units) if wh != null else "未設棧",
					"player_ship_units": ship_units,
					"player_ship_text": format_int_comma(ship_units),
					"has_warehouse": wh != null,
				})
		Int128Math.clear_error()

	var order_filter_goods: Array = [{"good_id": "", "name_zh": "全部建材與貨物"}]
	var og_keys: Array = order_goods_set.keys()
	og_keys.sort()
	for og_v in og_keys:
		var ogid: String = String(og_v)
		order_filter_goods.append({"good_id": ogid, "name_zh": good_name_zh(ogid)})

	var buy_order_rows: Array = []
	for or_v in all_orders_raw:
		var orow: Dictionary = or_v
		if not buy_order_good_filter.is_empty() and String(orow["good_id"]) != buy_order_good_filter:
			continue
		buy_order_rows.append(orow)

	buy_order_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var c: int = int(b["unit_price_raw"]) - int(a["unit_price_raw"])
		if c != 0:
			return c > 0
		if String(a["city_id"]) != String(b["city_id"]):
			return String(a["city_id"]) < String(b["city_id"])
		return String(a["order_id"]) < String(b["order_id"]))

	# ---------- 分頁三：十八港商情總覽（開局基準快照＋三階層人口） ----------
	var overview_rows: Array = []
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		if not port_meta.has(cid):
			continue
		var pm: Dictionary = port_meta[cid]
		var sim: SingleCitySimulation = pm["sim"] as SingleCitySimulation
		var has_wh: bool = bool(pm["has_wh"])
		var is_live: bool = bool(pm["is_live"])
		var vis_tier: int = int(pm["vis_tier"])
		var depth: String = city_harbor_depth(cid)
		var is_deep: bool = (depth == "deep")
		var sy_insp: Dictionary = _world.inspect_shipyard(cid)
		var sy_snap: Dictionary = sy_insp.get("snapshot", {}) if bool(sy_insp.get("ok", false)) else {}
		var sy_tier: String = String(sy_snap.get("tier", "small"))
		var wh_lbl: String = "母港" if cid == home_pid else ("已設" if has_wh else "未設")

		var pub_spec_names: PackedStringArray = PackedStringArray()
		for sg_v in sim.market().specialty_goods:
			pub_spec_names.append(good_name_zh(String(sg_v)))
		var spec_txt: String = "、".join(pub_spec_names) if not pub_spec_names.is_empty() else "—"
		var demo: Dictionary = build_port_demographics_snapshot(cid)
		var pop: int = int(demo["pop_total"])
		var pop_txt: String = "%s 人" % format_int_comma(pop)
		var mayor_lbl: String = "待親訪確認"
		var is_p_mayor: bool = false
		if vis_tier == VISIBILITY_TIER_LIVE:
			var gov_holder: Variant = _world.polity_governance().call("governor_of_city", cid) if is_polity_governance_active() else sim.governor_account()
			if gov_holder is Array:
				var ga: Array = gov_holder as Array
				if ga.size() >= 2 and String(ga[0]) == player_t and String(ga[1]) == _player_id:
					is_p_mayor = true
			mayor_lbl = "本號執政" if is_p_mayor else _municipal_account_display_name(gov_holder)

		overview_rows.append({
			"city_id": cid,
			"name_zh": node_name_zh(cid),
			"regime_label": city_government_name_zh(cid),
			"depth_label": "深水" if is_deep else "淺水",
			"is_deep": is_deep,
			"shipyard_tier_label": String(SHIPYARD_TIER_SHORT_LABELS.get(sy_tier, "小型船塢")),
			"tax_rate_text": city_effective_trade_tax_text(cid),
			"tax_rate_bps": _snapshot_effective_trade_tax_bps(cid),
			"specialties_text": spec_txt,
			"population": pop,
			"pop_total": pop,
			"pop_poor": int(demo["pop_poor"]),
			"pop_middle": int(demo["pop_middle"]),
			"pop_elite": int(demo["pop_elite"]),
			"pop_rich": int(demo["pop_rich"]),
			"pop_rich_only": int(demo["pop_rich_only"]),
			"pop_poor_pct": int(demo["pop_poor_pct"]),
			"pop_middle_pct": int(demo["pop_middle_pct"]),
			"pop_mid_pct": int(demo["pop_mid_pct"]),
			"pop_rich_pct": int(demo["pop_rich_pct"]),
			"pop_rich_only_pct": int(demo["pop_rich_only_pct"]),
			"pop_elite_pct": int(demo["pop_elite_pct"]),
			"pop_breakdown_short_zh": String(demo["pop_breakdown_short_zh"]),
			"population_text": pop_txt,
			"warehouse_status_label": wh_lbl,
			"has_warehouse": has_wh,
			"mayor_label": mayor_lbl,
			"is_player_mayor": is_p_mayor,
			"known": true,
			"is_known": true,
			"is_live": is_live,
			"is_baseline": bool(pm["is_baseline"]),
			"visibility_tier": vis_tier,
			"freshness": String(pm["freshness"]),
			"freshness_label": String(pm["freshness_label"]),
		})

	return {
		"ok": true,
		"selected_good_id": eff_good_id,
		"selected_good_name_zh": good_name_zh(eff_good_id),
		"only_live_arbitrage": only_live_arbitrage,
		"buy_order_good_filter": buy_order_good_filter,
		"global_broadcast_orders": global_broadcast_orders,
		"active_goods": goods_list,
		"price_rows": price_rows,
		"arbitrage_rows": arbitrage_rows,
		"buy_order_rows": buy_order_rows,
		"buy_order_filter_goods": order_filter_goods,
		"overview_rows": overview_rows,
		"live_port_count": live_port_count,
		"known_port_count": known_port_count,
		"total_port_count": city_ids.size(),
		"active_buy_order_count": all_orders_raw.size(),
		"player_silver_text": format_player_silver_2dp(),
	}


# ═══════════════════════════════════════════════════════════════════════════
# G9B Stage 2 Batch 3：海戰／酒館／軍械／商行訊息匣門面（純整數／BigFrac，零浮點）
# ═══════════════════════════════════════════════════════════════════════════

## 訊息匣最多保留筆數（UI 表現層上限；超過時丟棄最舊已讀者，否則最舊者）。
## 戰報內部船艦代號（含底線之英數字串）樣式與顯示用詞。
const SHIP_ID_TOKEN_PATTERN: String = "[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)+"
const SHIP_ID_MINE_PREFIX: String = "player_"
const NOTICE_SHIP_MINE_LABEL: String = "我方船艦"
const NOTICE_SHIP_ENEMY_LABEL: String = "海寇船艦"
const NOTICE_QUEUE_MAX: int = 80
## 酒館招募單次按鈕人數預設（UI 預設值，待定可調）。
const TAVERN_RECRUIT_STEP_DEFAULT: int = 5
## 自動補軍械單價上限調整步進（占預設上限之百分比，整數；UI 偏好）。
const ARMORY_CAP_STEP_PCT: int = 25
## 霰彈可用最大距離來源鍵（取 NavalCombat 設定 mid_cannon_range）。
const GRAPE_RANGE_CFG_KEY: String = "mid_cannon_range"
## 百分比分母（整數換算）。
const PCT_DEN: int = 100
## 訊息類型代碼。
const NOTICE_KIND_BATTLE_START: String = "battle_start"
const NOTICE_KIND_BATTLE_END: String = "battle_end"
const NOTICE_KIND_PROCUREMENT: String = "procurement"
const NOTICE_KIND_GOVERNOR: String = "governor"
const NOTICE_KIND_SHIP_READY: String = "ship_ready"
const NOTICE_KIND_MONTHLY_REPORT: String = "monthly_report"
const NOTICE_KIND_WORKSHOP_STARVE: String = "workshop_starve"
const NOTICE_KIND_BREAKEVEN_HOLD: String = "breakeven_hold"
const NOTICE_KIND_BUILD_STARTED: String = "build_started"
const NOTICE_KIND_AUTO_ROUTE_EMPTY_WARN: String = "auto_route_empty_warn"
const NOTICE_KIND_FLEET_SUNK: String = "fleet_sunk"
const NOTICE_KIND_PROJECT_COMPLETED: String = "project_completed"
const NOTICE_KIND_BANKRUPTCY_PROTECTION: String = "bankruptcy_protection"
const NOTICE_KIND_ENGINE_PAUSED: String = "engine_paused"
const NOTICE_KIND_STOCK_CAP: String = "stock_cap"
const NOTICE_KIND_PERMIT_TIER_UP: String = "permit_tier_up"
const NOTICE_BACKUP_TEMPLATE_TAG: String = "備料前原線"
## 戰報結果中文（對應 NavalCombat 報表 outcome 代碼）。
const BATTLE_OUTCOME_LABELS: Dictionary = {
	"victory": "大捷擊潰海寇",
	"breakout": "斷後突圍逃離",
	"defeat": "全隊覆沒",
	"disengaged": "脫離戰場",
	"ransomed": "破財議和",
}

var _notices: Array = []
var _notice_seq: int = 0
var _notice_seen_battle_end: Dictionary = {}
var _notice_seen_battle_start: Dictionary = {}
var _notice_seen_orders: Dictionary = {}
var _notice_seen_governor: Dictionary = {}
var _notice_seen_ship_ready: Dictionary = {}
var _notice_seen_auto_route_pause: Dictionary = {}
var _notice_seen_build_started: Dictionary = {}
var _notice_seen_empty_warn: Dictionary = {}
var _notice_muted_categories: Dictionary = {}
var _ws_starve_streak: Dictionary = {}
var _industry_alert_last_day: Dictionary = {}
var _last_monthly_report_day: int = 0
var _monthly_prev_fleet_net_raw: int = 0
var _monthly_prev_industry_net_raw: int = 0
var _monthly_prev_total_net_raw: int = 0
var _monthly_prev_snapshot_valid: bool = false
var _guide_dismissed: bool = false
var _steward_comms_cfg: Dictionary = {}
var _steward_comms_loaded: bool = false
var _saved_auto_route_templates: Array = []
var _auto_route_template_seq: int = 0
var _notice_seeded: bool = false
var _notice_last_crisis_day: int = -999
var _notified_circle_tiers: Dictionary = {}
var _circle_tiers_synced: bool = false
var _combat_collapsed: bool = false
var _combat_focus_battle_id: String = ""


func _player_type_str() -> String:
	return String(Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER])


func _battle_is_player(b: Object) -> bool:
	return b != null and String(b.get("merchant_owner_type")) == _player_type_str() \
		and String(b.get("merchant_owner_id")) == _player_id


func _report_is_player(rep: Dictionary) -> bool:
	return String(rep.get("merchant_owner_type", "")) == _player_type_str() \
		and String(rep.get("merchant_owner_id", "")) == _player_id


func _combat_cfg_int(key: String, fallback: int) -> int:
	if _world == null or _world.naval_combat() == null:
		return fallback
	return int((_world.naval_combat().config() as Dictionary).get(key, fallback))


# ── 海戰查詢 ────────────────────────────────────────────────────────────────

func player_active_battle_ids() -> Array:
	var out: Array = []
	if _world == null or _world.naval_combat() == null:
		return out
	for b_v in _world.naval_combat().active_battles():
		if _battle_is_player(b_v):
			out.append(String(b_v.battle_id))
	return out


func combat_collapsed() -> bool:
	return _combat_collapsed


func set_combat_collapsed(v: bool) -> void:
	_combat_collapsed = v


func combat_focus_battle_id() -> String:
	var ids: Array = player_active_battle_ids()
	if ids.is_empty():
		return ""
	if ids.has(_combat_focus_battle_id):
		return _combat_focus_battle_id
	return String(ids[0])


func set_combat_focus_battle(battle_id: String) -> void:
	_combat_focus_battle_id = battle_id


func battle_id_for_player_fleet(fleet_id: String) -> String:
	if _world == null or _world.naval_combat() == null:
		return ""
	var b: Object = _world.naval_combat().get_battle_for_fleet(fleet_id)
	if b != null and _battle_is_player(b):
		return String(b.battle_id)
	return ""


func _combat_ship_x_int(s: Object) -> int:
	return BigFrac.round_half_up_int(s.x as Array)


func naval_combat_speed_intervals_ms() -> Dictionary:
	var raw: Variant = _defaults.get("naval_combat_speed_intervals_ms", {"0": 0, "1": 1200, "2": 600, "3": 250})
	if raw is Dictionary:
		return (raw as Dictionary).duplicate()
	return {"0": 0, "1": 1200, "2": 600, "3": 250}


func step_combat_tick(battle_id: String) -> Dictionary:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return {"ok": false, "resolved": false}
	var rep: Variant = _world.naval_combat().step_battle_round(battle_id, _world, int(_world.current_tick()))
	var new_notice_count: int = _poll_notices()
	return {
		"ok": true,
		"resolved": rep != null,
		"report": rep,
		"new_notice_count": new_notice_count,
	}


func _combat_ship_view(s: Object, idx: int, fleet_armory_share: int, resolved_target_id: String = "") -> Dictionary:
	var h_scale: int = maxi(1, int(s.hull_scale))
	var max_h_raw: int = maxi(1, int(s.max_hull_raw))
	var cur_h_raw: int = maxi(0, int(s.hull_raw))
	var hull_pct: int = clampi((cur_h_raw * PCT_DEN) / max_h_raw, 0, PCT_DEN)
	var hull_max_i: int = maxi(1, (max_h_raw + h_scale - 1) / h_scale)
	var hull_cur_i: int = 0 if cur_h_raw <= 0 else maxi(1, (cur_h_raw + h_scale - 1) / h_scale)
	hull_cur_i = mini(hull_cur_i, hull_max_i)
	var st_dict: Dictionary = s.ship_type as Dictionary if s.ship_type is Dictionary else {}
	var cannons_max: int = int(st_dict.get("cannons", 0))
	var max_crew_i: int = maxi(1, int(st_dict.get("max_crew", maxi(1, int(s.start_crew)))))
	var sail_max_i: int = PCT_DEN
	var sail_cur_i: int = clampi(int(s.sail_hp), 0, sail_max_i)
	var st_code: String = String(s.status)
	var is_surr: bool = (st_code == NavalCombatMod.SHIP_SURRENDERED)
	var is_derelict: bool = (st_code == NavalCombatMod.SHIP_DERELICT)
	return {
		"ship_id": String(s.ship_id),
		"ship_type_id": String(s.ship_type_id),
		"name_zh": "%s 第%d艘" % [ship_name_zh(String(s.ship_type_id)), idx + 1],
		"x": _combat_ship_x_int(s),
		"hull_pct": hull_pct,
		"hull_text": "%d%%" % hull_pct,
		"hull_cur": hull_cur_i,
		"hull_max": hull_max_i,
		"sail_pct": sail_cur_i,
		"sail_text": "%d%%" % sail_cur_i,
		"sail_cur": sail_cur_i,
		"sail_max": sail_max_i,
		"crew": int(s.crew),
		"max_crew": max_crew_i,
		"cannons": cannons_max,
		"max_cannons": cannons_max,
		"armory_share": fleet_armory_share,
		"status": st_code,
		"is_surrendered": is_surr,
		"is_derelict": is_derelict,
		"order": String(s.order),
		"ammo": String(s.ammo),
		"manual_target_id": String(s.manual_target_id),
		"resolved_target_id": resolved_target_id,
		"targetable": bool(s.targetable) and not is_surr and not is_derelict,
		"melee_partner_id": String(s.melee_partner_id),
		"disengage_fail_streak": int(s.disengage_fail_streak),
		"reboard_immune_ticks": int(s.reboard_immune_ticks),
		"pinned_by_count": (s.pinned_by_ids as Dictionary).size() if s.pinned_by_ids is Dictionary else 0,
	}


## 戰況視圖（供海戰面板；不含任何跨城情報）。距離 D＝我方在場艦與海寇在場艦之最近整數距離。
## G24：已投降敵艦（白旗）與失控漂流我艦保留於戰場視圖陣列中，但不納入軍械平攤與測距目標。
func naval_combat_view(battle_id: String) -> Dictionary:
	if _world == null or _world.naval_combat() == null:
		return {"ok": false}
	var b: Object = _world.naval_combat().get_battle(battle_id)
	if b == null or not _battle_is_player(b):
		return {"ok": false}
	var nc = _world.naval_combat()
	var cfg: Dictionary = nc.config()
	var active_p: Array = []
	var escaped_p: Array = []
	var active_e: Array = []
	var active_p_objs: Array = []
	var active_e_objs: Array = []
	var name_map: Dictionary = {}
	var surrendered_cnt: int = 0
	var derelict_cnt: int = 0
	var cap_pts: int = 0
	var fl_o: Fleet.FleetInstance = _world.fleet_registry().get_fleet(String(b.merchant_fleet_id)) \
		if _world.fleet_registry().has_fleet(String(b.merchant_fleet_id)) else null
	if fl_o != null:
		cap_pts = fl_o.armory_pts_cap
	for s_v in b.merchant_ships:
		if String(s_v.status) == NavalCombatMod.SHIP_ACTIVE:
			active_p_objs.append(s_v)
	for s_v in b.pirate_ships:
		if String(s_v.status) == NavalCombatMod.SHIP_ACTIVE:
			active_e_objs.append(s_v)
	var act_cnt: int = active_p_objs.size()
	var share: int = int(b.merchant_armory_pts) / maxi(1, act_cnt)
	var idx: int = 0
	var short_name_map: Dictionary = {}
	var hull_scale_map: Dictionary = {}
	for s_v in b.merchant_ships:
		var res_t_id: String = ""
		if String(s_v.status) == NavalCombatMod.SHIP_ACTIVE and not active_e_objs.is_empty():
			var rt_obj: Object = nc._resolve_target(s_v, active_e_objs)
			if rt_obj != null:
				res_t_id = String(rt_obj.ship_id)
		var v: Dictionary = _combat_ship_view(s_v, idx, share if String(s_v.status) == NavalCombatMod.SHIP_ACTIVE else 0, res_t_id)
		var full_n: String = String(v["name_zh"])
		name_map[String(s_v.ship_id)] = full_n
		var base_n: String = ship_name_zh(String(s_v.ship_type_id))
		var p_idx_zh: int = base_n.find("（")
		short_name_map[String(s_v.ship_id)] = "%s %d號" % [base_n.substr(0, p_idx_zh) if p_idx_zh > 0 else base_n, idx + 1]
		hull_scale_map[String(s_v.ship_id)] = maxi(1, int(s_v.hull_scale))
		idx += 1
		var s_st: String = String(s_v.status)
		if s_st == NavalCombatMod.SHIP_ACTIVE:
			active_p.append(v)
		elif s_st == NavalCombatMod.SHIP_DERELICT:
			derelict_cnt += 1
			active_p.append(v)
		elif s_st == NavalCombatMod.SHIP_ESCAPED:
			escaped_p.append(v)
	idx = 0
	for s_v in b.pirate_ships:
		var res_et_id: String = ""
		if String(s_v.status) == NavalCombatMod.SHIP_ACTIVE and not active_p_objs.is_empty():
			var ret_obj: Object = nc._resolve_target(s_v, active_p_objs)
			if ret_obj != null:
				res_et_id = String(ret_obj.ship_id)
		var v2: Dictionary = _combat_ship_view(s_v, idx, 0, res_et_id)
		name_map[String(s_v.ship_id)] = String(v2["name_zh"])
		var base_ne: String = ship_name_zh(String(s_v.ship_type_id))
		var pe_idx_zh: int = base_ne.find("（")
		short_name_map[String(s_v.ship_id)] = "%s %d號" % [base_ne.substr(0, pe_idx_zh) if pe_idx_zh > 0 else base_ne, idx + 1]
		hull_scale_map[String(s_v.ship_id)] = maxi(1, int(s_v.hull_scale))
		idx += 1
		var e_st: String = String(s_v.status)
		if e_st == NavalCombatMod.SHIP_ACTIVE:
			active_e.append(v2)
		elif e_st == NavalCombatMod.SHIP_SURRENDERED:
			surrendered_cnt += 1
			active_e.append(v2)
	var nearest: int = -1
	for pv_obj in active_p_objs:
		var px_i: int = _combat_ship_x_int(pv_obj)
		for ev_obj in active_e_objs:
			var d: int = absi(px_i - _combat_ship_x_int(ev_obj))
			if nearest < 0 or d < nearest:
				nearest = d
	var events_out: Array = []
	for ev_raw in (b.round_events as Array):
		if ev_raw is Dictionary:
			var ev_c: Dictionary = (ev_raw as Dictionary).duplicate()
			var aid: String = String(ev_c.get("actor_id", ""))
			var tid: String = String(ev_c.get("target_id", ""))
			if short_name_map.has(aid):
				ev_c["actor_name_zh"] = String(short_name_map[aid])
			elif name_map.has(aid):
				ev_c["actor_name_zh"] = String(name_map[aid])
			if short_name_map.has(tid):
				ev_c["target_name_zh"] = String(short_name_map[tid])
			elif name_map.has(tid):
				ev_c["target_name_zh"] = String(name_map[tid])
			var raw_hd: int = int(ev_c.get("hull_dmg", 0))
			var t_hs: int = int(hull_scale_map.get(tid, 100))
			ev_c["hull_dmg_display"] = 0 if raw_hd <= 0 else maxi(1, (raw_hd + t_hs - 1) / t_hs)
			events_out.append(ev_c)
	var grape_rng: int = int(cfg.get(GRAPE_RANGE_CFG_KEY, 0))
	var b_axis_limit: int = int(b.axis_limit)
	var raw_view: Dictionary = {
		"ok": true,
		"battle_id": String(b.battle_id),
		"location_label": String(b.location_label),
		"pirate_name": String(b.pirate_name_zh),
		"rounds": int(b.rounds_elapsed),
		"max_rounds": int(cfg.get("max_battle_ticks", 96)),
		"auto_delegate": bool(b.auto_delegate),
		"ransom_pending": bool(b.pending_ransom),
		"open_dist": int(b.open_dist),
		"axis_limit": b_axis_limit,
		"axis_min": -b_axis_limit,
		"axis_max": b_axis_limit,
		"band_boarding": int(cfg.get("boarding_range", 0)),
		"band_mid": int(cfg.get("mid_cannon_range", 0)),
		"band_long": int(cfg.get("long_cannon_range", 0)),
		"nearest_distance": nearest,
		"grape_allowed": true,
		"grape_range": grape_rng,
		"armory_pts": int(b.merchant_armory_pts),
		"armory_cap": cap_pts,
		"surrendered_count": surrendered_cnt,
		"derelict_count": derelict_cnt,
		"player_ships": active_p,
		"escaped_ships": escaped_p,
		"enemy_ships": active_e,
		"round_events": events_out,
	}
	return NavalTacticalReadout.enrich_view(raw_view, _world, battle_id)


func naval_combat_set_ship_order(battle_id: String, ship_id: String, order: String) -> bool:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return false
	return _world.naval_combat().set_ship_order(battle_id, ship_id, order)


func naval_combat_set_ship_ammo(battle_id: String, ship_id: String, ammo: String) -> bool:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return false
	return _world.naval_combat().set_ship_ammo(battle_id, ship_id, ammo)


func naval_combat_set_ship_target(battle_id: String, ship_id: String, target_ship_id: String) -> bool:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return false
	return _world.naval_combat().set_ship_target(battle_id, ship_id, target_ship_id)


func naval_combat_set_fleet_order(battle_id: String, order: String) -> int:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return 0
	return _world.naval_combat().set_fleet_order(battle_id, order)


func naval_combat_set_fleet_ammo(battle_id: String, ammo: String) -> int:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return 0
	return _world.naval_combat().set_fleet_ammo(battle_id, ammo)


func naval_combat_set_auto_delegate(battle_id: String, on: bool) -> bool:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return false
	return _world.naval_combat().set_auto_delegate(battle_id, on)


func naval_combat_request_ransom(battle_id: String) -> bool:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return false
	return _world.naval_combat().request_ransom(battle_id)


func estimate_naval_combat_ransom(battle_id: String) -> Dictionary:
	if _world == null or _world.naval_combat() == null or not _battle_owned(battle_id):
		return {"ok": false, "cash_raw": 0, "cash_text": "0.00 兩", "cargo_lines": [], "cargo_share_pct": 0}
	var nc = _world.naval_combat()
	var b = nc.get_battle(battle_id)
	if b == null:
		return {"ok": false, "cash_raw": 0, "cash_text": "0.00 兩", "cargo_lines": [], "cargo_share_pct": 0}
	var cfg: Dictionary = nc.config()
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(b.fleet_id)
	if fl == null:
		return {"ok": false, "cash_raw": 0, "cash_text": "0.00 兩", "cargo_lines": [], "cargo_share_pct": 0}
	var total_cap: Array = BigFrac.zero()
	var lost_cap: Array = BigFrac.zero()
	var active_cap: Array = BigFrac.zero()
	for s_v in (b.merchant_ships as Array):
		var s = s_v
		total_cap = BigFrac.add(total_cap, s.cargo_capacity)
		if s.status == NavalCombatMod.SHIP_SUNK or s.status == NavalCombatMod.SHIP_DERELICT:
			lost_cap = BigFrac.add(lost_cap, s.cargo_capacity)
		elif s.status == NavalCombatMod.SHIP_ACTIVE:
			active_cap = BigFrac.add(active_cap, s.cargo_capacity)
	var ransom_share: Array = cfg.get("ransom_cargo_share", BigFrac.make_ints(2, 5)) as Array
	var cargo_share: Array = ransom_share
	if BigFrac.sign_of(total_cap) > 0:
		cargo_share = BigFrac.min_val(
			BigFrac.one(),
			BigFrac.div(BigFrac.add(lost_cap, BigFrac.mul(ransom_share, active_cap)), total_cap)
		)
	var qs: int = maxi(1, qty_scale())
	var m_scale: int = maxi(1, money_scale())
	var lost_cost_raw: int = 0
	var cargo_lines: PackedStringArray = PackedStringArray()
	var hold_goods: Array = fl.cargo_hold.list_goods()
	hold_goods.sort()
	for gv in hold_goods:
		var gid: String = String(gv)
		var q_raw: int = fl.cargo_hold.quantity_of(gid)
		if q_raw <= 0:
			continue
		var drop_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(q_raw), cargo_share))
		if drop_raw <= 0:
			continue
		var ex_tax_bf: Array = fl.cargo_hold.avg_ex_tax_cost_per_unit(gid)
		if not ex_tax_bf.is_empty():
			lost_cost_raw += BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(drop_raw), ex_tax_bf))
		var drop_u: int = maxi(1, (drop_raw + qs - 1) / qs)
		cargo_lines.append("%s %d 件" % [good_name_zh(gid), drop_u])
	var cash_ratio: Array = cfg.get("ransom_cash_ratio_of_cargo_value", BigFrac.make_ints(1, 4)) as Array
	var raw_est: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(lost_cost_raw), cash_ratio))
	var min_r: int = BigFrac.floor_int(BigFrac.mul(cfg.get("ransom_cash_min_taels", BigFrac.from_int(200)) as Array, BigFrac.from_int(m_scale)))
	var max_r: int = BigFrac.floor_int(BigFrac.mul(cfg.get("ransom_cash_max_taels", BigFrac.from_int(5000)) as Array, BigFrac.from_int(m_scale)))
	var want_cash: int = maxi(min_r, mini(max_r, raw_est))
	var avail_cash: int = maxi(0, player_silver_raw())
	var est_cash: int = mini(avail_cash, want_cash)
	var share_pct: int = BigFrac.floor_int(BigFrac.mul(cargo_share, BigFrac.from_int(100)))
	return {
		"ok": true,
		"cash_raw": est_cash,
		"want_cash_raw": want_cash,
		"cash_text": "%s 兩" % format_money_raw(est_cash, HUD_SILVER_DECIMALS),
		"cargo_share_pct": share_pct,
		"cargo_lines": cargo_lines,
		"cargo_summary_text": "、".join(cargo_lines) if not cargo_lines.is_empty() else "無貨物損失",
	}


func _battle_owned(battle_id: String) -> bool:
	return _battle_is_player(_world.naval_combat().get_battle(battle_id))


## 單筆戰報（僅限我方）之展示資料：件數採全形「性質（數字）」，金額固定兩位小數。
## 戰報摘要去內部代號：我方沉沒船艦 id 顯示為「我方船艦」，其餘內部船 id 顯示為「海寇船艦」。
func _sanitize_summary_lines(rep: Dictionary) -> Array:
	var mine: Dictionary = {}
	for k in ["merchant_ships_sunk", "merchant_ships_rescued", "merchant_ships_lost_derelict"]:
		for sid_v in (rep.get(k, []) as Array):
			mine[String(sid_v)] = true
	var rx := RegEx.new()
	rx.compile(SHIP_ID_TOKEN_PATTERN)
	var out: Array = []
	for ln_v in (rep.get("summary_lines", []) as Array):
		var ln: String = String(ln_v)
		var parts: Array = []
		for m in rx.search_all(ln):
			parts.append(m)
		for i in range(parts.size() - 1, -1, -1):
			var m2: RegExMatch = parts[i]
			var tok: String = m2.get_string()
			var repl: String = NOTICE_SHIP_MINE_LABEL if (mine.has(tok) or tok.begins_with(SHIP_ID_MINE_PREFIX)) else NOTICE_SHIP_ENEMY_LABEL
			ln = ln.substr(0, m2.get_start()) + repl + ln.substr(m2.get_end())
		out.append(ln)
	return out


func battle_report_view(battle_id: String) -> Dictionary:
	if _world == null or _world.naval_combat() == null:
		return {"ok": false}
	for rep_v in _world.naval_combat().battle_reports():
		var rep: Dictionary = rep_v
		if String(rep.get("battle_id", "")) != battle_id:
			continue
		if not _report_is_player(rep):
			return {"ok": false}
		var loss_rows: Array = []
		var lost_d: Dictionary = rep.get("cargo_lost_raw_by_good", {}) as Dictionary
		var gkeys: Array = lost_d.keys()
		gkeys.sort()
		for g_v in gkeys:
			loss_rows.append("%s（%s）" % [good_name_zh(String(g_v)), format_qty_raw(int(lost_d[g_v]), 0)])
		var out_code: String = String(rep.get("outcome", ""))
		var rescued_cnt: int = (rep.get("merchant_ships_rescued", []) as Array).size()
		var lost_derelict_cnt: int = (rep.get("merchant_ships_lost_derelict", []) as Array).size()
		return {
			"ok": true,
			"battle_id": battle_id,
			"outcome_code": out_code,
			"outcome_zh": String(BATTLE_OUTCOME_LABELS.get(out_code, out_code)),
			"location_label": String(rep.get("location_label", "")),
			"pirate_name": String(rep.get("pirate_name_zh", "")),
			"rounds": int(rep.get("rounds_elapsed", 0)),
			"ended_tick": int(rep.get("ended_tick", 0)),
			"rescued_count": rescued_cnt,
			"lost_derelict_count": lost_derelict_cnt,
			"count_rows": [
				"擊沉（%d）" % (rep.get("pirate_ships_sunk", []) as Array).size(),
				"生擒（%d）" % (rep.get("pirate_ships_captured", []) as Array).size(),
				"我方沉沒（%d）" % (rep.get("merchant_ships_sunk", []) as Array).size(),
				"救回（%d）" % rescued_cnt,
				"失控遺失（%d）" % lost_derelict_cnt,
			],
			"merchant_crew_lost": int(rep.get("merchant_crew_lost", 0)),
			"pirate_crew_lost": int(rep.get("pirate_crew_lost", 0)),
			"captured_crew_joined": int(rep.get("captured_crew_joined", 0)),
			"armory_spent_pts": int(rep.get("armory_spent_pts", 0)),
			"loot_rows": loss_rows,
			"bounty_text": "%s 兩" % format_money_raw(int(rep.get("bounty_paid_raw", 0)), 2),
			"ransom_text": "%s 兩" % format_money_raw(int(rep.get("ransom_cash_raw", 0)), 2),
			"cargo_lost_text": "%s 兩" % format_money_raw(int(rep.get("cargo_lost_cost_raw", 0)), 2),
			"ransom_paid": int(rep.get("ransom_cash_raw", 0)) > 0,
			"standing_points": int(rep.get("standing_points_awarded", 0)),
			"summary_lines": _sanitize_summary_lines(rep),
		}
	return {"ok": false}


func latest_player_battle_report_id() -> String:
	if _world == null or _world.naval_combat() == null:
		return ""
	var reps: Array = _world.naval_combat().battle_reports()
	for i in range(reps.size() - 1, -1, -1):
		if _report_is_player(reps[i] as Dictionary):
			return String((reps[i] as Dictionary).get("battle_id", ""))
	return ""


# ── 酒館／軍械 ──────────────────────────────────────────────────────────────

func armory_cap_default_raw() -> int:
	if _world == null or _world.tavern_manager() == null:
		return 0
	var cfg: Dictionary = _world.tavern_manager().config()
	var bf: Array = cfg.get("default_auto_armory_max_unit_price", BigFrac.zero()) as Array
	return BigFrac.floor_int(BigFrac.mul(bf, BigFrac.from_int(money_scale())))


func tavern_view(port_id: String) -> Dictionary:
	if _world == null or _world.tavern_manager() == null or not has_live_port_access(port_id):
		return {"ok": false}
	var tv = _world.tavern_manager()
	var pool_v: Variant = tv.get_pool(port_id)
	var pool: Dictionary = pool_v as Dictionary if pool_v is Dictionary else {"available": 0, "cap": 0, "daily_regen": 0}
	var fleets: Array = []
	for fl_v in docked_player_fleets_at(port_id):
		var fl: Fleet.FleetInstance = fl_v
		var cap_raw: int = fl.auto_armory_max_unit_price_raw if fl.auto_armory_max_unit_price_raw > 0 else armory_cap_default_raw()
		fleets.append({
			"fleet_id": fl.fleet_id,
			"display_name": fleet_display_name(fl),
			"cur_crew": fl.total_crew,
			"max_crew": fl.total_max_crew,
			"min_crew": fl.total_min_crew,
			"armory_pts": fl.armory_pts,
			"armory_cap": fl.armory_pts_cap,
			"auto_recruit_mode": fl.auto_recruit_mode,
			"auto_armory": fl.auto_armory_enabled,
			"armory_price_cap_raw": cap_raw,
			"armory_price_cap_text": "%s 兩" % format_money_raw(cap_raw, 2),
			"in_combat": fl.in_combat,
			"auto_route_running": is_fleet_auto_route_running(fl.fleet_id),
		})
	var rumors: Array = []
	var rumor_src: Array = tv.pirate_rumors_for_port(_world, port_id) if not fleets.is_empty() else []
	for r_v in rumor_src:
		var r: Dictionary = r_v
		rumors.append({
			"band_id": String(r["band_id"]),
			"text": "%s 出沒於%s" % [String(r["name_zh_tw"]), String(r["chokepoint_name_zh"])],
			"hops": int(r["hops"]),
			"ship_count": int(r["ship_count"]),
			"deterrence": int(r["deterrence"]),
		})
	return {
		"ok": true,
		"port_id": port_id,
		"city_name": node_name_zh(port_id),
		"pool_available": int(pool.get("available", 0)),
		"pool_cap": int(pool.get("cap", 0)),
		"pool_regen": int(pool.get("daily_regen", 0)),
		"fee_one_raw": tv.recruit_fee_raw_for(1),
		"fee_one_text": "%s 兩" % format_money_raw(tv.recruit_fee_raw_for(1), 2),
		"pts_per_weapon": int(tv.config().get("armory_pts_per_weapon_unit", 0)),
		"fleets": fleets,
		"rumors": rumors,
	}


func tavern_recruit(fleet_id: String, count: int) -> Dictionary:
	if _world == null or _world.tavern_manager() == null:
		return {"ok": false, "message": "尚無進行中的遊戲"}
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null:
		return {"ok": false, "message": "找不到本號船隊"}
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null or not has_docked_player_fleet_at(String(fl.current_port_id)):
		return {"ok": false, "message": "船隊須停泊於港口才能招募"}
	if is_fleet_auto_route_running(fleet_id):
		return {"ok": false, "message": "自動貿易運行中，請先暫停後手動整補"}
	return _world.tavern_manager().recruit_sailors(_world, fleet_id, count, "", _world.current_tick())


func tavern_resupply_armory(fleet_id: String) -> Dictionary:
	if _world == null or _world.tavern_manager() == null:
		return {"ok": false, "message": "尚無進行中的遊戲"}
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null:
		return {"ok": false, "message": "找不到本號船隊"}
	var cap_raw: int = fl.auto_armory_max_unit_price_raw if fl.auto_armory_max_unit_price_raw > 0 else armory_cap_default_raw()
	return _world.tavern_manager().supply_fleet_armory(_world, fleet_id, 0, cap_raw, _world.current_tick())


func tavern_set_auto_recruit(fleet_id: String, mode: String) -> bool:
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	return fl != null and fl.set_auto_recruit_mode(mode)


func tavern_set_auto_armory(fleet_id: String, enabled: bool, cap_raw: int = -1) -> bool:
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null:
		return false
	var use_cap: int = cap_raw if cap_raw > 0 else (fl.auto_armory_max_unit_price_raw if fl.auto_armory_max_unit_price_raw > 0 else armory_cap_default_raw())
	fl.set_auto_armory(enabled, use_cap)
	return true


## 調整自動補軍械單價上限（direction：+1 / -1），下限為一個步進。
func tavern_step_armory_cap(fleet_id: String, direction: int) -> int:
	var fl: Fleet.FleetInstance = _player_fleet_or_null(fleet_id)
	if fl == null:
		return 0
	var cur: int = fl.auto_armory_max_unit_price_raw if fl.auto_armory_max_unit_price_raw > 0 else armory_cap_default_raw()
	var step: int = maxi(1, (armory_cap_default_raw() * ARMORY_CAP_STEP_PCT) / PCT_DEN)
	var nxt: int = maxi(step, cur + step * direction)
	fl.set_auto_armory(fl.auto_armory_enabled, nxt)
	return nxt


func _player_fleet_or_null(fleet_id: String) -> Fleet.FleetInstance:
	for fl_v in all_player_fleets():
		if (fl_v as Fleet.FleetInstance).fleet_id == fleet_id:
			return fl_v
	return null


## 大海圖海寇出沒標記：僅限本號有停泊船隊之港口鄰近風聲所涵蓋之海寇（戰爭迷霧），回傳 [{band_id,node_id,name,ship_count}]。
func visible_pirate_patrols() -> Array:
	var out: Array = []
	if _world == null or _world.tavern_manager() == null:
		return out
	var seen: Dictionary = {}
	for fl_v in all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
			continue
		for r_v in _world.tavern_manager().pirate_rumors_for_port(_world, String(fl.current_port_id)):
			var r: Dictionary = r_v
			var bid: String = String(r["band_id"])
			if seen.has(bid):
				continue
			seen[bid] = true
			out.append({
				"band_id": bid,
				"node_id": String(r["chokepoint_id"]),
				"name": String(r["name_zh_tw"]),
				"ship_count": int(r["ship_count"]),
			})
	return out


# ── 商行訊息匣（NotificationCenter）───────────────────────────────────────────

const NOTICE_AUTO_EXPIRE_DAYS: int = 15


func _steward_comms_config() -> Dictionary:
	if _steward_comms_loaded:
		return _steward_comms_cfg
	_steward_comms_loaded = true
	var rules_path: String = preload("res://core/io/repo_paths.gd").resolve("data/economy_rules.json")
	var parsed: Dictionary = _parse_json_file(rules_path)
	if bool(parsed.get("ok", false)) and parsed.get("value", null) is Dictionary:
		var raw_rules: Dictionary = parsed["value"] as Dictionary
		if raw_rules.get("steward_comms", null) is Dictionary:
			_steward_comms_cfg = (raw_rules["steward_comms"] as Dictionary).duplicate(true)
	return _steward_comms_cfg


func normal_message_auto_archive_days() -> int:
	return maxi(1, int(_steward_comms_config().get("normal_message_auto_archive_days", NOTICE_AUTO_EXPIRE_DAYS)))


func monthly_report_interval_days() -> int:
	return maxi(1, int(_steward_comms_config().get("monthly_report_interval_days", 30)))


func workshop_starve_alert_days() -> int:
	return maxi(1, int(_steward_comms_config().get("workshop_starve_alert_days", 3)))


func industry_alert_cooldown_days() -> int:
	return maxi(1, int(_steward_comms_config().get("industry_alert_cooldown_days", 15)))


func empty_loop_warn_threshold() -> int:
	return maxi(1, int(_steward_comms_config().get("empty_loop_warn_threshold", 2)))


func default_auto_pause_on_empty_loops() -> bool:
	if _world != null:
		var rules: Dictionary = _world.player_industry_rules()
		var ar_cfg: Dictionary = rules.get("auto_route", {}) as Dictionary
		if ar_cfg.has("default_auto_pause_on_empty_loops"):
			return bool(ar_cfg["default_auto_pause_on_empty_loops"])
	return false


func get_guide_dismissed() -> bool:
	return _guide_dismissed


func set_guide_dismissed(val: bool) -> void:
	_guide_dismissed = val


func dismiss_first_voyage_guide() -> void:
	set_guide_dismissed(true)


func should_auto_dismiss_first_voyage_guide() -> bool:
	if _guide_dismissed:
		return true
	if _world == null or not is_ready():
		return false
	var acct_eng: Accounting = _world.accounting_engine()
	if acct_eng != null:
		var owner_b: Accounting.PnLBucket = acct_eng.account_bucket_of(player_account_ref())
		if owner_b != null and (owner_b.capex_housing_raw > 0 or owner_b.capex_workshop_raw > 0):
			return true
	var pg: RefCounted = _world.polity_governance()
	var prop_tier: int = int((pg.call("config") as Dictionary).get("min_tier_for_property", 2)) if pg != null else 2
	var gov_active: bool = is_polity_governance_active()
	var checked_circles: Dictionary = {}
	for cid_v in _world.list_city_ids():
		var cid: String = String(cid_v)
		if gov_active:
			var circle_id: String = city_trade_circle_id(cid)
			if not checked_circles.has(circle_id):
				checked_circles[circle_id] = true
				var standing: Dictionary = player_circle_standing_info(cid)
				if int(standing.get("tier", 0)) >= prop_tier:
					return true
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		for ws_v in sim.workshops():
			if ws_v is SingleCitySimulation.WorkshopState and _is_player_owner_acct((ws_v as SingleCitySimulation.WorkshopState).owner_account):
				return true
		for hb_v in sim.housing_buildings():
			if hb_v is SingleCitySimulation.HousingBuildingSpec and _is_player_owner_acct((hb_v as SingleCitySimulation.HousingBuildingSpec).owner_account):
				return true
		var cm: RefCounted = sim.construction_manager() if sim.has_method("construction_manager") else null
		if cm != null and cm.has_method("list_projects"):
			for proj_v in cm.list_projects():
				var kind_s: String = ""
				var st_s: String = ""
				var owner_v: Variant = null
				if proj_v is Dictionary:
					var pd: Dictionary = proj_v as Dictionary
					kind_s = String(pd.get("kind", ""))
					st_s = String(pd.get("status", ""))
					owner_v = pd.get("owner_account", null)
				elif proj_v is Object:
					var po: Object = proj_v as Object
					kind_s = String(po.get("kind"))
					st_s = String(po.get("status"))
					owner_v = po.get("owner_account")
				if (kind_s == Construction.KIND_HOUSING or kind_s == Construction.KIND_WORKSHOP) \
						and (st_s == Construction.STATUS_GATHERING_MATERIALS or st_s == Construction.STATUS_BUILDING) \
						and owner_v is Array and _is_player_owner_acct(owner_v as Array):
					return true
	return false


func _notice_is_auto_pinned(kind: String) -> bool:
	match kind:
		NOTICE_KIND_FLEET_SUNK, NOTICE_KIND_BATTLE_START, NOTICE_KIND_SHIP_READY, NOTICE_KIND_PROJECT_COMPLETED, NOTICE_KIND_GOVERNOR, NOTICE_KIND_BANKRUPTCY_PROTECTION, NOTICE_KIND_ENGINE_PAUSED:
			return true
	return false


func has_urgent_red_ring() -> bool:
	for nt_v in _notices:
		var nt: Dictionary = nt_v as Dictionary
		if not bool(nt.get("read", false)) and bool(nt.get("urgent_red_ring", false)):
			return true
	return false


func _notice_category_of_kind(kind: String) -> String:
	var k: String = kind.strip_edges().to_lower()
	match k:
		"battle_start", "battle_end", "fleet_sunk", "naval", "battle", "combat":
			return "combat"
		"monthly_report", "monthly", "accounting":
			return "monthly"
		"auto_route", "auto_route_pause", "auto_route_empty_warn", "route":
			return "route"
		"ship_ready", "shipbuilding", "workshop_starve", "breakeven_hold", "build_started", "project_completed", "stock_cap", "warehouse", "workshop", "housing", "shipyard", "industry":
			return "industry"
		"procurement", "urgent", "urgent_order", "polity", "governor", "bankruptcy_protection", "engine_paused", "permit_tier_up", "civic":
			return "civic"
	return "civic"


func is_notice_category_muted(cat: String) -> bool:
	var c: String = cat.strip_edges().to_lower()
	if c.is_empty() or c == "all":
		return false
	return bool(_notice_muted_categories.get(c, false))


func set_notice_category_muted(cat: String, muted: bool) -> void:
	var c: String = cat.strip_edges().to_lower()
	if c.is_empty() or c == "all":
		return
	if muted:
		_notice_muted_categories[c] = true
	else:
		_notice_muted_categories.erase(c)


func _expire_stale_notices() -> void:
	if _world == null:
		return
	var now_t: int = _world.current_tick()
	var max_age_t: int = normal_message_auto_archive_days() * maxi(1, ticks_per_day())
	for nt_v in _notices:
		var nt: Dictionary = nt_v
		if bool(nt.get("pinned", false)):
			continue
		if not bool(nt.get("read", false)) and (now_t - int(nt.get("tick", now_t))) >= max_age_t:
			nt["read"] = true


func _normalize_notice_entry_view(nt: Dictionary) -> Dictionary:
	var tpd: int = maxi(1, ticks_per_day())
	var tk: int = int(nt.get("tick", 0))
	var day_num: int = maxi(1, int(tk / tpd) + 1)
	var kind_s: String = String(nt.get("kind", ""))
	var cat_s: String = _notice_category_of_kind(kind_s)
	var nid_i: int = int(nt.get("nid", 0))
	var body_s: String = String(nt.get("body", ""))
	var tgt_k: String = String(nt.get("target_kind", ""))
	var tgt_id: String = String(nt.get("target_id", ""))
	var out: Dictionary = nt.duplicate(true)
	var is_pinned: bool = bool(nt.get("pinned", false))
	out["id"] = nid_i
	out["day"] = day_num
	out["category"] = cat_s
	out["summary"] = body_s
	out["action_kind"] = tgt_k
	out["action_payload"] = tgt_id
	out["pinned"] = is_pinned
	out["repeat_count"] = maxi(1, int(nt.get("repeat_count", 1)))
	out["priority"] = 3 if (is_pinned or cat_s == "combat") else (1 if cat_s == "monthly" or cat_s == "route" else 0)
	return out


func notices_all() -> Array:
	_expire_stale_notices()
	return _notices


func list_notices() -> Array:
	_expire_stale_notices()
	var out: Array = []
	for nt_v in _notices:
		if nt_v is Dictionary:
			out.append(_normalize_notice_entry_view(nt_v as Dictionary))
	return out


func notices_unread_count() -> int:
	_expire_stale_notices()
	var n: int = 0
	for nt_v in _notices:
		if not bool((nt_v as Dictionary).get("read", false)):
			n += 1
	return n


func unread_notice_count() -> int:
	return notices_unread_count()


func notice_mark_read(nid: int) -> void:
	for nt_v in _notices:
		var nt: Dictionary = nt_v
		if int(nt.get("nid", -1)) == nid:
			nt["read"] = true


func mark_notice_read(nid: int) -> void:
	notice_mark_read(nid)


func dismiss_notice(nid: int) -> void:
	notice_mark_read(nid)


func notices_mark_all_read() -> void:
	for nt_v in _notices:
		(nt_v as Dictionary)["read"] = true


func mark_all_notices_read() -> void:
	notices_mark_all_read()


func notice_by_id(nid: int) -> Dictionary:
	for nt_v in _notices:
		if int((nt_v as Dictionary).get("nid", -1)) == nid:
			return nt_v
	return {}


func _notice_is_foldable(kind: String) -> bool:
	match kind:
		"auto_route_pause", NOTICE_KIND_AUTO_ROUTE_EMPTY_WARN, NOTICE_KIND_BREAKEVEN_HOLD, NOTICE_KIND_WORKSHOP_STARVE, NOTICE_KIND_STOCK_CAP, NOTICE_KIND_PROCUREMENT:
			return true
	return false


func _strip_notice_repeat_suffix(body: String) -> String:
	const PREFIX: String = "（累計 "
	const SUFFIX: String = " 次）"
	if not body.ends_with(SUFFIX):
		return body
	var p_idx: int = body.rfind(PREFIX)
	if p_idx < 0:
		return body
	var num_s: String = body.substr(p_idx + PREFIX.length(), body.length() - p_idx - PREFIX.length() - SUFFIX.length())
	if num_s.is_valid_int():
		return body.substr(0, p_idx)
	return body


func _push_notice(
		kind: String,
		title: String,
		body: String,
		target_kind: String,
		target_id: String,
		pinned: bool = false,
		urgent_red_ring: bool = false) -> void:
	var now_t: int = _world.current_tick() if _world != null else 0
	var is_pinned: bool = pinned or _notice_is_auto_pinned(kind)
	var is_red_ring: bool = urgent_red_ring or (kind == NOTICE_KIND_FLEET_SUNK)
	if _notice_is_foldable(kind):
		var base_body: String = _strip_notice_repeat_suffix(body)
		for nt_v in _notices:
			var nt: Dictionary = nt_v
			if not bool(nt.get("read", false)) and String(nt.get("kind", "")) == kind and String(nt.get("target_id", "")) == target_id:
				var rep: int = int(nt.get("repeat_count", 1)) + 1
				nt["repeat_count"] = rep
				nt["tick"] = now_t
				nt["title"] = title
				nt["body"] = "%s（累計 %d 次）" % [base_body, rep]
				return
	_notice_seq += 1
	_notices.append({
		"nid": _notice_seq,
		"tick": now_t,
		"kind": kind,
		"category": _notice_category_of_kind(kind),
		"title": title,
		"body": body,
		"target_kind": target_kind,
		"target_id": target_id,
		"repeat_count": 1,
		"read": false,
		"pinned": is_pinned,
		"urgent_red_ring": is_red_ring,
	})
	while _notices.size() > NOTICE_QUEUE_MAX:
		var drop_i: int = -1
		for i in range(_notices.size()):
			var d_ent: Dictionary = _notices[i] as Dictionary
			if bool(d_ent.get("read", false)) and not bool(d_ent.get("pinned", false)):
				drop_i = i
				break
		if drop_i < 0:
			for i in range(_notices.size()):
				var d_ent_r: Dictionary = _notices[i] as Dictionary
				if bool(d_ent_r.get("read", false)):
					drop_i = i
					break
		if drop_i < 0:
			for i in range(_notices.size()):
				var d_ent_lp: Dictionary = _notices[i] as Dictionary
				if not bool(d_ent_lp.get("pinned", false)):
					var d_cat: String = String(d_ent_lp.get("category", ""))
					if d_cat == "monthly" or d_cat == "industry" or d_cat == "civic":
						drop_i = i
						break
		if drop_i < 0:
			for i in range(_notices.size()):
				var d_ent2: Dictionary = _notices[i] as Dictionary
				if not bool(d_ent2.get("pinned", false)):
					drop_i = i
					break
		if drop_i < 0:
			drop_i = 0
		_notices.remove_at(drop_i)


func _has_backup_route_template() -> bool:
	for tpl_v in _saved_auto_route_templates:
		if tpl_v is Dictionary and NOTICE_BACKUP_TEMPLATE_TAG in String((tpl_v as Dictionary).get("name", "")):
			return true
	return false


func _player_fleet_and_industry_net_raw() -> Dictionary:
	var fleet_net: int = 0
	var industry_net: int = 0
	var total_net: int = 0
	if _world == null or _world.accounting_engine() == null:
		return {"fleet": 0, "industry": 0, "total": 0}
	var acct_eng: Accounting = _world.accounting_engine()
	var pa_ref: Array = player_account_ref()
	var owner_b: Accounting.PnLBucket = acct_eng.account_bucket_of(pa_ref)
	if owner_b != null:
		total_net = owner_b.operating_net_profit_raw()
	for pf_v in all_player_fleets():
		var pf: Fleet.FleetInstance = pf_v
		if pf != null:
			var fb: Accounting.PnLBucket = acct_eng.fleet_bucket_of(pf.fleet_id)
			if fb != null:
				fleet_net += fb.operating_net_profit_raw()
	industry_net = total_net - fleet_net
	return {"fleet": fleet_net, "industry": industry_net, "total": total_net}


func _can_send_industry_alert(key: String, day_index: int) -> bool:
	var cd: int = industry_alert_cooldown_days()
	if not _industry_alert_last_day.has(key):
		return true
	return (day_index - int(_industry_alert_last_day[key])) >= cd


func _poll_daily_steward_notices(completed_day_index: int, daily_settlement: Variant = null) -> void:
	if _world == null or not _notice_seeded:
		return
	var day_num: int = maxi(1, completed_day_index)
	var starve_days: int = workshop_starve_alert_days()
	var qs: int = maxi(1, qty_scale())

	# 1. 工坊斷料預警（連續 >= N 日產出為 0，同港同類型 15 日冷卻）
	if daily_settlement is Dictionary and (daily_settlement as Dictionary).get("city_reports", null) is Dictionary:
		var city_reports: Dictionary = (daily_settlement as Dictionary)["city_reports"] as Dictionary
		var p_type: String = _player_type_str()
		for cid_v in city_reports.keys():
			var cid: String = String(cid_v)
			var crep_v: Variant = city_reports[cid_v]
			if not (crep_v is Dictionary):
				continue
			var ws_recs: Array = (crep_v as Dictionary).get("workshop_records", []) as Array
			for wr_v in ws_recs:
				if not (wr_v is Dictionary):
					continue
				var wr: Dictionary = wr_v as Dictionary
				var owner_v: Variant = wr.get("owner_account", null)
				var is_p: bool = false
				if owner_v is Array and (owner_v as Array).size() >= 2:
					is_p = (String((owner_v as Array)[0]) == p_type and String((owner_v as Array)[1]) == _player_id)
				if not is_p:
					continue
				var ws_id: String = String(wr.get("workshop_id", ""))
				if ws_id.is_empty():
					continue
				var active_w: int = int(wr.get("locked_workers", 0))
				var is_moth: bool = bool(wr.get("is_mothballed", false))
				var out_q: int = int(wr.get("output_quantity", 0))
				if is_moth or active_w <= 0:
					_ws_starve_streak[ws_id] = 0
					continue
				if out_q <= 0:
					var st: int = int(_ws_starve_streak.get(ws_id, 0)) + 1
					_ws_starve_streak[ws_id] = st
					var cd_key: String = "starve:%s" % cid
					if st >= starve_days and _can_send_industry_alert(cd_key, day_num):
						_industry_alert_last_day[cd_key] = day_num
						var gname: String = good_name_zh(String(wr.get("output_good_id", "")))
						_push_notice(
							NOTICE_KIND_WORKSHOP_STARVE,
							"工坊斷料",
							"%s「%s工坊」已連續缺料停產 %d 日（照付工資地租），請檢查商棧補料或派船運補。" % [node_name_zh(cid), gname, st],
							"warehouse",
							cid
						)
				else:
					_ws_starve_streak[ws_id] = 0

	# 2. 低於保本暫存預警（商棧開啟自動保本賣出且庫存 >= 2 日產量，同港同類型 15 日冷卻）
	var wk: RefCounted = _world.warehouse_keeper() if _world.has_method("warehouse_keeper") else null
	if wk != null and bool(wk.call("enabled")):
		for cid_v in _world.list_city_ids():
			var cid2: String = String(cid_v)
			if _world.get_player_warehouse(cid2, _player_id) == null:
				continue
			var cd_be: String = "breakeven:%s" % cid2
			if not _can_send_industry_alert(cd_be, day_num):
				continue
			var wk_ui: Dictionary = build_warehouse_keeper_ui_data(cid2, true)
			if not bool(wk_ui.get("ok", false)):
				continue
			for r_v in (wk_ui.get("rows", []) as Array):
				if not (r_v is Dictionary):
					continue
				var rd: Dictionary = r_v as Dictionary
				if not bool(rd.get("below_breakeven_hold", false)):
					continue
				var stock_raw: int = int(rd.get("stock_raw", 0))
				var d_out_raw: int = int(rd.get("daily_output_raw", 0))
				var hold_threshold: int = d_out_raw * 2 if d_out_raw > 0 else (qs * 2)
				if stock_raw >= hold_threshold and stock_raw > 0:
					_industry_alert_last_day[cd_be] = day_num
					var units_i: int = (stock_raw + qs - 1) / qs
					_push_notice(
						NOTICE_KIND_BREAKEVEN_HOLD,
						"低於保本暫存",
						"%s商棧「%s」現價低於保本線，已暫存 %d 件，建議派船外銷或調降產能。" % [node_name_zh(cid2), String(rd.get("good_name_zh", "")), units_i],
						"warehouse",
						cid2
					)
					break

	if wk != null and wk.has_method("consume_stock_cap_notifications"):
		var cap_notes: Array = wk.call("consume_stock_cap_notifications") as Array
		for cn_v in cap_notes:
			if cn_v is Dictionary:
				var cn: Dictionary = cn_v as Dictionary
				var cn_cid: String = String(cn.get("city_id", ""))
				var cn_gid: String = String(cn.get("good_id", ""))
				var cn_have: int = int(cn.get("have_units", 0))
				var cn_cap: int = int(cn.get("cap_units", 0))
				_push_notice(
					NOTICE_KIND_STOCK_CAP,
					"囤倉已達上限",
					"%s商棧「%s」庫存已達上限（%d 件，限 %d 件），掌櫃暫停自動補貨。" % [node_name_zh(cn_cid), good_name_zh(cn_gid), cn_have, cn_cap],
					"warehouse",
					cn_cid
				)

	# 3. 每 30 日月結財報簡報
	var interval: int = monthly_report_interval_days()
	if day_num >= interval and (day_num % interval == 0) and day_num != _last_monthly_report_day:
		_last_monthly_report_day = day_num
		var snap: Dictionary = _player_fleet_and_industry_net_raw()
		var cur_f: int = int(snap["fleet"])
		var cur_i: int = int(snap["industry"])
		var cur_t: int = int(snap["total"])
		var d_f: int = cur_f - (_monthly_prev_fleet_net_raw if _monthly_prev_snapshot_valid else 0)
		var d_i: int = cur_i - (_monthly_prev_industry_net_raw if _monthly_prev_snapshot_valid else 0)
		var d_t: int = cur_t - (_monthly_prev_total_net_raw if _monthly_prev_snapshot_valid else 0)
		_monthly_prev_fleet_net_raw = cur_f
		_monthly_prev_industry_net_raw = cur_i
		_monthly_prev_total_net_raw = cur_t
		_monthly_prev_snapshot_valid = true
		var month_no: int = int(day_num / interval)
		var rank_d: Dictionary = build_merchant_ranking_data(MERCHANT_PERIOD_ALL, MERCHANT_SORT_WEALTH)
		var p_rank: int = int(rank_d.get("player_rank", 0))
		var p_wealth_raw: int = 0
		for rr_v in (rank_d.get("rows", []) as Array):
			if rr_v is Dictionary and bool((rr_v as Dictionary).get("is_player", false)):
				p_wealth_raw = int((rr_v as Dictionary).get("wealth_raw", 0))
				break
		var cash_now_raw: int = _ledger.balance_of(_player_account_idx) if (_ledger != null and _player_account_idx >= 0) else 0
		_push_notice(
			NOTICE_KIND_MONTHLY_REPORT,
			"第 %d 月結財報" % month_no,
			"近 %d 日淨利 %s 兩（船隊 %s、實業 %s），期末庫銀 %s 兩，總身家 %s 兩（天下榜第 %d 名）。" % [
				interval,
				format_signed_money_raw(d_t, HUD_SILVER_DECIMALS),
				format_signed_money_raw(d_f, HUD_SILVER_DECIMALS),
				format_signed_money_raw(d_i, HUD_SILVER_DECIMALS),
				format_money_raw(cash_now_raw, HUD_SILVER_DECIMALS),
				format_money_raw(p_wealth_raw, HUD_SILVER_DECIMALS),
				p_rank,
			],
			"accounting",
			"overview"
		)


func ready_player_ship_orders() -> Array:
	var out: Array = []
	if _world == null:
		return out
	for od_v in _world.list_shipbuilding_orders(null, _player_account_ref, Shipbuilding.STATUS_READY_FOR_PICKUP):
		var od: Dictionary = od_v as Dictionary
		var oid: String = String(od.get("order_id", ""))
		if oid.is_empty():
			continue
		var pid: String = String(od.get("port_id", ""))
		var stid: String = String(od.get("ship_type_id", ""))
		out.append({
			"order_id": oid,
			"port_id": pid,
			"port_name_zh": node_name_zh(pid),
			"ship_type_id": stid,
			"ship_type_name_zh": ship_name_zh(stid),
		})
	return out


## 每刻輪詢：海戰起訖、官府急單（同港同刻合併播報）、首次受封特許商、新船竣工待領、造船與工地開工、航線暫停與連空預警。僅推送訊息，不強制彈窗。
func _poll_notices() -> int:
	if _world == null:
		return 0
	var before: int = _notice_seq
	var seed_only: bool = not _notice_seeded
	var has_backup_tpl: bool = _has_backup_route_template()
	var backup_hint: String = "（可將備料船隊切回「%s」範本）" % NOTICE_BACKUP_TEMPLATE_TAG if has_backup_tpl else ""
	if _world.naval_combat() != null:
		for b_v in _world.naval_combat().active_battles():
			if not _battle_is_player(b_v):
				continue
			var bid: String = String(b_v.battle_id)
			if not _notice_seen_battle_start.has(bid):
				_notice_seen_battle_start[bid] = true
				if not seed_only:
					_push_notice(NOTICE_KIND_BATTLE_START, "海上遇襲",
						"%s 於%s遭遇交戰，可開戰況面板指揮。" % [String(b_v.pirate_name_zh), String(b_v.location_label)],
						"battle_live", bid)
		for rep_v in _world.naval_combat().battle_reports():
			var rep: Dictionary = rep_v
			var rid: String = String(rep.get("battle_id", ""))
			if _notice_seen_battle_end.has(rid):
				continue
			_notice_seen_battle_end[rid] = true
			if seed_only or not _report_is_player(rep):
				continue
			var oc: String = String(rep.get("outcome", ""))
			if oc == "defeat":
				var loc_lbl: String = String(rep.get("location_label", "未知海域"))
				var p_nm: String = String(rep.get("pirate_name_zh", "海寇"))
				var sunk_cnt: int = (rep.get("merchant_ships_sunk", []) as Array).size()
				var der_cnt: int = (rep.get("merchant_ships_lost_derelict", []) as Array).size()
				var crew_lost: int = int(rep.get("merchant_crew_lost", 0))
				var loss_cost_raw: int = int(rep.get("cargo_lost_cost_raw", 0))
				var detail_parts: PackedStringArray = PackedStringArray()
				detail_parts.append("死因：與%s交戰耐久耗盡" % p_nm)
				detail_parts.append("地點：%s" % loc_lbl)
				var loss_parts: PackedStringArray = PackedStringArray()
				if sunk_cnt > 0:
					loss_parts.append("沉沒 %d 艘" % sunk_cnt)
				if der_cnt > 0:
					loss_parts.append("失控遺失 %d 艘" % der_cnt)
				if crew_lost > 0:
					loss_parts.append("折損水手 %d 人" % crew_lost)
				var lost_map: Dictionary = rep.get("cargo_lost_raw_by_good", {}) as Dictionary
				if not lost_map.is_empty():
					var g_keys: Array = lost_map.keys()
					g_keys.sort()
					var g_sum: PackedStringArray = PackedStringArray()
					for gi in range(mini(2, g_keys.size())):
						var ggid: String = String(g_keys[gi])
						g_sum.append("%s %s 件" % [good_name_zh(ggid), format_qty_raw(int(lost_map[ggid]), 0)])
					if g_keys.size() > 2:
						g_sum.append("等 %d 種貨物" % g_keys.size())
					loss_parts.append("失貨 " + "、".join(g_sum))
				if loss_cost_raw > 0:
					loss_parts.append("貨損約 %s 兩" % format_money_raw(loss_cost_raw, HUD_SILVER_DECIMALS))
				if not loss_parts.is_empty():
					detail_parts.append("損失：" + "、".join(loss_parts))
				_push_notice(NOTICE_KIND_FLEET_SUNK, "船隊覆沒",
					"%s（請立即查閱戰報）" % "，".join(detail_parts),
					"battle_report", rid, true, true)
			else:
				_push_notice(NOTICE_KIND_BATTLE_END, "海戰戰報",
					"%s：%s" % [String(rep.get("location_label", "")), String(BATTLE_OUTCOME_LABELS.get(oc, oc))],
					"battle_report", rid)
	for cid_v in _world.list_city_ids():
		var cid: String = String(cid_v)
		if port_visibility_tier(cid) != VISIBILITY_TIER_LIVE:
			continue
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		var bo_book: BuyOrders = sim.buy_order_book()
		if bo_book != null and not bo_book.is_empty():
			var new_proc_goods: Array[String] = []
			var max_proc_px_raw: int = 0
			for o_v in bo_book.list_active_orders():
				var o: Dictionary = o_v
				if String(o.get("purpose", "")) != BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT:
					continue
				var oid: String = String(o.get("order_id", ""))
				if oid.is_empty() or _notice_seen_orders.has(oid):
					continue
				_notice_seen_orders[oid] = true
				if not seed_only:
					var g_zh: String = good_name_zh(String(o.get("good_id", "")))
					if not new_proc_goods.has(g_zh):
						new_proc_goods.append(g_zh)
					var px_raw: int = int(o.get("unit_price_cap_raw", o.get("max_price_raw", o.get("price_raw", 0))))
					if px_raw > max_proc_px_raw:
						max_proc_px_raw = px_raw
			if not seed_only and not new_proc_goods.is_empty():
				var g_summary: String = ""
				if new_proc_goods.size() == 1:
					g_summary = new_proc_goods[0]
				elif new_proc_goods.size() == 2:
					g_summary = "%s、%s" % [new_proc_goods[0], new_proc_goods[1]]
				else:
					g_summary = "%s、%s等" % [new_proc_goods[0], new_proc_goods[1]]
				var px_suffix: String = ("，最高收購價 %s 兩" % format_money_raw(max_proc_px_raw, HUD_SILVER_DECIMALS)) if max_proc_px_raw > 0 else ""
				_push_notice(
					NOTICE_KIND_PROCUREMENT,
					"官府急單",
					"%s張貼 %d 項官府急單（%s%s・商引 2 倍）。" % [node_name_zh(cid), new_proc_goods.size(), g_summary, px_suffix],
					"port",
					cid
				)
		# 本港自家工地建材收齊轉入施工（BUILDING）
		var cm: RefCounted = sim.construction_manager() if sim.has_method("construction_manager") else null
		if cm != null and cm.has_method("list_projects"):
			var p_type_s: String = _player_type_str()
			for proj_v in cm.list_projects():
				var st_s: String = ""
				var pid_s: String = ""
				var owner_v: Variant = null
				var kind_s: String = ""
				if proj_v is Dictionary:
					var pd: Dictionary = proj_v as Dictionary
					st_s = String(pd.get("status", ""))
					pid_s = String(pd.get("project_id", ""))
					owner_v = pd.get("owner_account", null)
					kind_s = String(pd.get("kind", ""))
				elif proj_v is Object:
					var po: Object = proj_v as Object
					st_s = String(po.get("status"))
					pid_s = String(po.get("project_id"))
					owner_v = po.get("owner_account")
					kind_s = String(po.get("kind"))
				if st_s != Construction.STATUS_BUILDING or pid_s.is_empty():
					continue
				var is_mine: bool = (owner_v is Array and (owner_v as Array).size() >= 2 and String((owner_v as Array)[0]) == p_type_s and String((owner_v as Array)[1]) == _player_id)
				if not is_mine:
					continue
				var bkey: String = "proj:%s" % pid_s
				if _notice_seen_build_started.has(bkey):
					continue
				_notice_seen_build_started[bkey] = true
				if not seed_only:
					var kind_zh: String = "民居" if kind_s == Construction.KIND_HOUSING else "工坊"
					_push_notice(
						NOTICE_KIND_BUILD_STARTED,
						"工程開工",
						"%s本號%s工地建材收齊，已轉入施工%s。" % [node_name_zh(cid), kind_zh, backup_hint],
						"housing" if kind_s == Construction.KIND_HOUSING else "workshop",
						cid
					)
		if _world.polity_governance() != null and not _notice_seen_governor.has(cid):
			var gv: Variant = _world.polity_governance().governor_of_city(cid)
			if gv is Array and (gv as Array).size() >= 2 and String((gv as Array)[0]) == _player_type_str() and String((gv as Array)[1]) == _player_id:
				_notice_seen_governor[cid] = true
				if not seed_only:
					_push_notice(NOTICE_KIND_GOVERNOR, "受封特許商",
						"本號受封為%s特許商。" % node_name_zh(cid), "yamen", cid)
	for od_v in _world.list_shipbuilding_orders(null, _player_account_ref, Shipbuilding.STATUS_BUILDING):
		var od_b: Dictionary = od_v
		var sid_b: String = String(od_b.get("order_id", ""))
		var sb_key: String = "sb:%s" % sid_b
		if sid_b.is_empty() or _notice_seen_build_started.has(sb_key):
			continue
		_notice_seen_build_started[sb_key] = true
		if not seed_only:
			_push_notice(
				NOTICE_KIND_BUILD_STARTED,
				"新船開工",
				"%s%s造船單建材收齊，已轉入施工%s。" % [node_name_zh(String(od_b.get("port_id", ""))), ship_name_zh(String(od_b.get("ship_type_id", ""))), backup_hint],
				"shipyard",
				String(od_b.get("port_id", ""))
			)
	for od_v in _world.list_shipbuilding_orders(null, _player_account_ref, Shipbuilding.STATUS_READY_FOR_PICKUP):
		var od: Dictionary = od_v
		var sid: String = String(od.get("order_id", ""))
		if sid.is_empty() or _notice_seen_ship_ready.has(sid):
			continue
		_notice_seen_ship_ready[sid] = true
		if not seed_only:
			var sr_pid: String = String(od.get("port_id", ""))
			_push_notice(NOTICE_KIND_SHIP_READY, "新船竣工",
				"%s的「%s」已竣工，請至船塢領船。" % [node_name_zh(sr_pid), ship_name_zh(String(od.get("ship_type_id", "")))],
				"shipyard", sr_pid)
	var warn_empty_thr: int = empty_loop_warn_threshold()
	for pf_v in all_player_fleets():
		var pf: Fleet.FleetInstance = pf_v
		var ar_v: Variant = _world.get_player_auto_route(pf.fleet_id)
		if ar_v == null:
			continue
		var ar_ctrl: AutoRoute.RouteController = ar_v as AutoRoute.RouteController
		var ar_d: Dictionary = ar_ctrl.to_dict() if ar_ctrl.has_method("to_dict") else {}
		if bool(ar_d.get("enabled", false)):
			var e_loops: int = int(ar_d.get("consecutive_empty_loops", 0))
			if e_loops >= warn_empty_thr:
				var e_key: String = "%s:%d" % [pf.fleet_id, e_loops]
				if not _notice_seen_empty_warn.has(e_key):
					_notice_seen_empty_warn[e_key] = true
					if not seed_only:
						_push_notice(
							NOTICE_KIND_AUTO_ROUTE_EMPTY_WARN,
							"航線連空",
							"%s已連續 %d 圈未成交，可能因限價過嚴或壓艙佔滿，建議調整排程。" % [fleet_display_name(pf), e_loops],
							"auto_route",
							pf.fleet_id
						)
			elif e_loops == 0:
				var clear_prefix: String = "%s:" % pf.fleet_id
				for ek_v in _notice_seen_empty_warn.keys():
					if String(ek_v).begins_with(clear_prefix):
						_notice_seen_empty_warn.erase(ek_v)
		for al_v in ar_ctrl.pause_alerts():
			var al: Dictionary = al_v as Dictionary
			var al_key: String = "%s:%d" % [pf.fleet_id, int(al.get("seq", 0))]
			if _notice_seen_auto_route_pause.has(al_key):
				continue
			_notice_seen_auto_route_pause[al_key] = true
			if not seed_only:
				var reason_s: String = String(al.get("reason", ""))
				var port_zh: String = node_name_zh(String(al.get("port_id", "")))
				var title_s: String = "自動航線已暫停"
				var body_s: String = "%s於%s自動停航，請查閱航線設定。" % [fleet_display_name(pf), port_zh]
				if reason_s == AutoRoute.PAUSE_REASON_EMPTY_LOOPS:
					title_s = "航線空跑止血"
					var detail_why: String = describe_auto_route_pause_reason(pf, ar_d if not ar_d.is_empty() else {"last_pause_reason": reason_s})
					body_s = "%s於%s已自動暫停：%s。" % [fleet_display_name(pf), port_zh, detail_why]
				elif reason_s == AutoRoute.PAUSE_REASON_STUCK_CREW:
					title_s = "航線缺員卡港"
					body_s = "%s於%s水手不足且無法募齊，已自動暫停。" % [fleet_display_name(pf), port_zh]
				elif reason_s == AutoRoute.PAUSE_REASON_STUCK_HULL:
					title_s = "航線危船卡港"
					body_s = "%s於%s船體損壞過重待修，已自動暫停。" % [fleet_display_name(pf), port_zh]
				_push_notice("auto_route_pause", title_s, body_s, "auto_route", pf.fleet_id)
	if not seed_only and _ledger != null and _player_account_idx >= 0:
		var fc: Dictionary = get_financial_crisis_status("")
		var cur_d: int = _world.current_day()
		if bool(fc.get("in_crisis", false)):
			if cur_d - _notice_last_crisis_day >= 15:
				_notice_last_crisis_day = cur_d
				var is_neg: bool = bool(fc.get("is_negative_cash", false))
				var title_c: String = "庫銀告急" if is_neg else "財政危機告警"
				var body_c: String = "目前庫銀 %s，船隻（%d），預估日耗維持費 %s，請點擊危機徽章檢視救濟途徑。" % [
					String(fc.get("cash_text", "0.00 兩")),
					int(fc.get("ship_count", 0)),
					String(fc.get("daily_upkeep_est_text", "0.00 兩")),
				]
				_push_notice(NOTICE_KIND_BANKRUPTCY_PROTECTION, title_c, body_c, "financial_crisis", "", true, is_neg)
		elif _notice_last_crisis_day >= 0:
			_notice_last_crisis_day = -999
	_notice_seeded = true
	check_trade_circle_tier_ups(seed_only)
	if not seed_only:
		evaluate_founding_booklet(false)
	return _notice_seq - before


func _sync_notified_circle_tiers_silently() -> void:
	_notified_circle_tiers.clear()
	if _world == null or not is_polity_governance_active():
		_circle_tiers_synced = true
		return
	var pg: RefCounted = _world.polity_governance()
	for cid_v in TRADE_CIRCLE_NAMES_ZH.keys():
		var cid_c: String = String(cid_v)
		_notified_circle_tiers[cid_c] = int(pg.call("standing_tier", _player_account_ref, cid_c))
	_circle_tiers_synced = true


func check_trade_circle_tier_ups(seed_only: bool = false) -> int:
	if _world == null or not is_polity_governance_active():
		return 0
	if seed_only or not _circle_tiers_synced:
		_sync_notified_circle_tiers_silently()
		return 0
	var pg: RefCounted = _world.polity_governance()
	var cfg: Dictionary = pg.call("config") as Dictionary
	var min_wh: int = int(cfg.get("min_tier_for_warehouse", 1))
	var min_prop: int = int(cfg.get("min_tier_for_property", 2))
	var min_gov: int = int(cfg.get("min_tier_for_governor", 3))
	var pushed: int = 0
	var circle_keys: Array = TRADE_CIRCLE_NAMES_ZH.keys()
	circle_keys.sort()
	for cid_v in circle_keys:
		var cid_c: String = String(cid_v)
		var cur_tier: int = int(pg.call("standing_tier", _player_account_ref, cid_c))
		var prev_tier: int = int(_notified_circle_tiers.get(cid_c, 0))
		if cur_tier <= prev_tier:
			continue
		_notified_circle_tiers[cid_c] = cur_tier
		var circle_zh: String = String(TRADE_CIRCLE_NAMES_ZH.get(cid_c, cid_c))
		var tier_zh: String = G9C_REPUTATION_TIERS_ZH[clampi(cur_tier, 0, G9C_REPUTATION_TIERS_ZH.size() - 1)]
		var first_city: String = ""
		for p_v in _world.list_city_ids():
			var pid: String = String(p_v)
			if city_trade_circle_id(pid) == cid_c:
				first_city = pid
				break
		var tax_note: String = ""
		if not first_city.is_empty():
			var tm_bf: Array = pg.call("tax_multiplier", first_city, _player_account_ref) as Array
			tax_note = "貿易港稅倍率調整為 %s 倍" % format_frac_decimal(tm_bf, 2)
		var unlocks: PackedStringArray = PackedStringArray()
		if not tax_note.is_empty():
			unlocks.append(tax_note)
		if cur_tier >= min_wh and prev_tier < min_wh:
			unlocks.append("獲准於該圈轄港設立商棧")
		if cur_tier >= min_prop and prev_tier < min_prop:
			unlocks.append("獲准購地興建民居與特產工坊、收購產業與訂造戰艦")
		if cur_tier >= min_gov and prev_tier < min_gov:
			unlocks.append("獲准競逐轄港特許商首")
		var detail_txt: String = "、".join(unlocks) if not unlocks.is_empty() else "享進階通商資格與商號聲望加成"
		var body_txt: String = "本號於「%s」晉升為「%s」（第 %d 階），%s。" % [circle_zh, tier_zh, cur_tier, detail_txt]
		_push_notice(
			NOTICE_KIND_PERMIT_TIER_UP,
			"商引晉階・%s" % circle_zh,
			body_txt,
			"yamen",
			first_city
		)
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		pushed += 1
	return pushed


func _notice_save_state() -> Dictionary:
	return {
		"notices": _notices.duplicate(true),
		"notice_seq": _notice_seq,
		"seen_battle_end": _notice_seen_battle_end.keys(),
		"seen_battle_start": _notice_seen_battle_start.keys(),
		"seen_orders": _notice_seen_orders.keys(),
		"seen_governor": _notice_seen_governor.keys(),
		"seen_ship_ready": _notice_seen_ship_ready.keys(),
		"seen_auto_route_pause": _notice_seen_auto_route_pause.keys(),
		"seen_build_started": _notice_seen_build_started.keys(),
		"seen_empty_warn": _notice_seen_empty_warn.keys(),
		"muted_categories": _notice_muted_categories.keys(),
		"ws_starve_streak": _ws_starve_streak.duplicate(true),
		"industry_alert_last_day": _industry_alert_last_day.duplicate(true),
		"last_monthly_report_day": _last_monthly_report_day,
		"monthly_prev_fleet_net_raw": _monthly_prev_fleet_net_raw,
		"monthly_prev_industry_net_raw": _monthly_prev_industry_net_raw,
		"monthly_prev_total_net_raw": _monthly_prev_total_net_raw,
		"monthly_prev_snapshot_valid": _monthly_prev_snapshot_valid,
		"guide_dismissed": _guide_dismissed,
		"saved_auto_route_templates": _saved_auto_route_templates.duplicate(true),
		"auto_route_template_seq": _auto_route_template_seq,
		"combat_collapsed": _combat_collapsed,
		"combat_focus_battle_id": _combat_focus_battle_id,
		"notified_circle_tiers": _notified_circle_tiers.duplicate(true),
	}


func _notice_restore_state(st_v: Variant) -> void:
	_notices = []
	_notice_seq = 0
	_notice_seen_battle_end = {}
	_notice_seen_battle_start = {}
	_notice_seen_orders = {}
	_notice_seen_governor = {}
	_notice_seen_ship_ready = {}
	_notice_seen_auto_route_pause = {}
	_notice_seen_build_started = {}
	_notice_seen_empty_warn = {}
	_notice_muted_categories = {}
	_ws_starve_streak = {}
	_industry_alert_last_day = {}
	_last_monthly_report_day = 0
	_monthly_prev_fleet_net_raw = 0
	_monthly_prev_industry_net_raw = 0
	_monthly_prev_total_net_raw = 0
	_monthly_prev_snapshot_valid = false
	_guide_dismissed = false
	_saved_auto_route_templates = []
	_auto_route_template_seq = 0
	_combat_collapsed = false
	_combat_focus_battle_id = ""
	_notified_circle_tiers = {}
	_circle_tiers_synced = false
	_notice_seeded = false
	if not (st_v is Dictionary):
		return
	var st: Dictionary = st_v
	for nt_v in (st.get("notices", []) as Array):
		var nt: Dictionary = nt_v as Dictionary
		var kind_s: String = String(nt.get("kind", ""))
		_notices.append({
			"nid": int(nt.get("nid", 0)),
			"tick": int(nt.get("tick", 0)),
			"kind": kind_s,
			"category": String(nt.get("category", _notice_category_of_kind(kind_s))),
			"title": String(nt.get("title", "")),
			"body": String(nt.get("body", "")),
			"target_kind": String(nt.get("target_kind", "")),
			"target_id": String(nt.get("target_id", "")),
			"repeat_count": maxi(1, int(nt.get("repeat_count", 1))),
			"read": bool(nt.get("read", false)),
			"pinned": bool(nt.get("pinned", false)),
			"urgent_red_ring": bool(nt.get("urgent_red_ring", false)),
		})
	_notice_seq = int(st.get("notice_seq", _notices.size()))
	for k in (st.get("seen_battle_end", []) as Array):
		_notice_seen_battle_end[String(k)] = true
	for k in (st.get("seen_battle_start", []) as Array):
		_notice_seen_battle_start[String(k)] = true
	for k in (st.get("seen_orders", []) as Array):
		_notice_seen_orders[String(k)] = true
	for k in (st.get("seen_governor", []) as Array):
		_notice_seen_governor[String(k)] = true
	for k in (st.get("seen_ship_ready", []) as Array):
		_notice_seen_ship_ready[String(k)] = true
	for k in (st.get("seen_auto_route_pause", []) as Array):
		_notice_seen_auto_route_pause[String(k)] = true
	for k in (st.get("seen_build_started", []) as Array):
		_notice_seen_build_started[String(k)] = true
	for k in (st.get("seen_empty_warn", []) as Array):
		_notice_seen_empty_warn[String(k)] = true
	for k in (st.get("muted_categories", []) as Array):
		_notice_muted_categories[String(k)] = true
	if st.get("ws_starve_streak", null) is Dictionary:
		for wk_v in (st["ws_starve_streak"] as Dictionary).keys():
			_ws_starve_streak[String(wk_v)] = int((st["ws_starve_streak"] as Dictionary)[wk_v])
	if st.get("industry_alert_last_day", null) is Dictionary:
		for ik_v in (st["industry_alert_last_day"] as Dictionary).keys():
			_industry_alert_last_day[String(ik_v)] = int((st["industry_alert_last_day"] as Dictionary)[ik_v])
	_last_monthly_report_day = int(st.get("last_monthly_report_day", 0))
	_monthly_prev_fleet_net_raw = int(st.get("monthly_prev_fleet_net_raw", 0))
	_monthly_prev_industry_net_raw = int(st.get("monthly_prev_industry_net_raw", 0))
	_monthly_prev_total_net_raw = int(st.get("monthly_prev_total_net_raw", 0))
	_monthly_prev_snapshot_valid = bool(st.get("monthly_prev_snapshot_valid", false))
	_guide_dismissed = bool(st.get("guide_dismissed", false))
	var tpls_in: Variant = st.get("saved_auto_route_templates", [])
	if tpls_in is Array:
		_saved_auto_route_templates = (tpls_in as Array).duplicate(true)
	_auto_route_template_seq = maxi(0, int(st.get("auto_route_template_seq", _saved_auto_route_templates.size())))
	_combat_collapsed = bool(st.get("combat_collapsed", false))
	_combat_focus_battle_id = String(st.get("combat_focus_battle_id", ""))
	if st.has("notified_circle_tiers") and st.get("notified_circle_tiers", null) is Dictionary:
		var nct_in: Dictionary = st["notified_circle_tiers"] as Dictionary
		for ck_v in nct_in.keys():
			_notified_circle_tiers[String(ck_v)] = int(nct_in[ck_v])
		_circle_tiers_synced = true
	else:
		_sync_notified_circle_tiers_silently()
	_notice_seeded = st.has("notices")


# ================================================================
# G9C Stage 3：雙簿宏觀統計、公開特產常識、牙行三頁、市場精確試算、
# 十三要衝非全知海寇風聞錄與五大通商圈總覽
# ================================================================

const G9C_INK_DARK := Color("#2B2623")
const G9C_INK_SUB := Color("#5C4938")
const G9C_INK_POS := Color("#1F5E46")
const G9C_INK_NEG := Color("#8E261E")
const G9C_INK_STALE := Color("#6E4E34")
const G9C_INK_BRONZE := Color("#6E5229")

const G9C_STALE_DAYS_FALLBACK: int = 15
const G9C_REPUTATION_TIERS_ZH: PackedStringArray = [
	"無階商戶",
	"准市商賈",
	"牙行通商",
	"特許大商",
]


## G12：單件體積文字（例：`1.4 格/件`；整數 `1 格/件`，嚴禁 `.0`）。
func format_cargo_space_per_unit_text(good_id: String) -> String:
	return "每件 %s" % format_cargo_space_text(good_id)


## G12：堆疊實際佔艙格數（無條件進位純整數）；`qty_raw` 為內部精度數量。
func cargo_stack_cells_raw(good_id: String, qty_raw: int) -> int:
	if qty_raw <= 0:
		return 0
	var sp: PackedInt64Array = good_cargo_space(good_id)
	var sp_num: int = int(sp[0]) if sp.size() >= 2 else 1
	var sp_den: int = int(sp[1]) if (sp.size() >= 2 and int(sp[1]) > 0) else 1
	var den: int = sp_den * maxi(1, qty_scale())
	var num_bf: Array = BigFrac.make_ints(sp_num * qty_raw, den)
	return maxi(0, BigFrac.ceil_int(num_bf))


## G12：以「件」為單位之堆疊佔艙格數（無條件進位純整數）。
func cargo_stack_cells_units(good_id: String, units: int) -> int:
	return cargo_stack_cells_raw(good_id, units * maxi(1, qty_scale()))


func format_cargo_space_text(good_id: String) -> String:
	var sp: PackedInt64Array = good_cargo_space(good_id)
	if sp.size() < 2 or int(sp[1]) <= 0:
		return "1 格"
	var num: int = int(sp[0])
	var den: int = int(sp[1])
	var whole: int = num / den
	var rem: int = num % den
	if rem == 0:
		return "%d 格" % whole
	var bf: Array = BigFrac.make_ints(num, den)
	var dec: String = format_frac_decimal(bf, 2)
	while dec.contains(".") and dec.ends_with("0"):
		dec = dec.substr(0, dec.length() - 1)
	if dec.ends_with("."):
		dec = dec.substr(0, dec.length() - 1)
	return "%s 格" % dec


const DEMAND_STATUS_LOW_THRESHOLD_UNITS: int = 3
const DEMAND_STATUS_HIGH_THRESHOLD_UNITS: int = 10


func _classify_demand_metrics(dem_bf: Array, qs_i: int) -> Dictionary:
	var eff_qs: int = maxi(1, qs_i)
	var dem_raw: int = 0
	if not dem_bf.is_empty() and BigFrac.sign_of(dem_bf) > 0:
		dem_raw = maxi(0, BigFrac.round_half_to_even_int(BigFrac.mul(dem_bf, BigFrac.from_int(eff_qs))))
	var dem_units: int = 0
	var has_real: bool = (dem_raw > 0)
	if has_real:
		dem_units = (dem_raw + eff_qs / 2) / eff_qs
		if dem_units <= 0:
			dem_units = 1
	var status_zh: String = "無本地需求"
	if has_real:
		if dem_units < DEMAND_STATUS_LOW_THRESHOLD_UNITS:
			status_zh = "需求偏低"
		elif dem_units < DEMAND_STATUS_HIGH_THRESHOLD_UNITS:
			status_zh = "需求平穩"
		else:
			status_zh = "需求旺盛"
	return {
		"est_daily_demand_raw": dem_raw,
		"est_daily_demand_units": dem_units,
		"has_real_demand": has_real,
		"demand_status_zh": status_zh,
	}


## G39-W1B 契約 2：由核心經濟資料（consumption、recipes、ship_types）動態推導商品消費階層與用途定位，嚴禁寫死 20 種商品。
func build_good_consumer_profile(good_id: String) -> Dictionary:
	var cons_root: Dictionary = _bundle.get("consumption", {}) as Dictionary
	var per_cap: Dictionary = cons_root.get("per_capita_daily", {}) as Dictionary
	var nec_map: Dictionary = cons_root.get("necessity_shortage_penalties", {}) as Dictionary
	var bon_map: Dictionary = cons_root.get("consumer_good_bonuses", {}) as Dictionary

	var cls_enum_order: Array[int] = [
		Settlement.ResidentClass.POOR,
		Settlement.ResidentClass.MIDDLE,
		Settlement.ResidentClass.ELITE,
		Settlement.ResidentClass.RICH,
	]
	var cls_key_by_enum: Dictionary = {
		Settlement.ResidentClass.POOR: "poor",
		Settlement.ResidentClass.MIDDLE: "middle",
		Settlement.ResidentClass.ELITE: "elite",
		Settlement.ResidentClass.RICH: "rich",
	}
	var cls_short_zh: Dictionary = {
		"poor": "貧民",
		"middle": "中產",
		"elite": "精英",
		"rich": "富戶",
	}
	var cls_bon_tag_zh: Dictionary = {
		"poor": "貧民日用",
		"middle": "中產日用",
		"elite": "精英雅玩",
		"rich": "富戶雅玩",
	}

	var consumer_classes: Array[String] = []
	var role_tags: Array[String] = []
	var nec_classes: Array[String] = []
	var bon_classes: Array[String] = []
	for cls_i in cls_enum_order:
		var ck: String = String(cls_key_by_enum[cls_i])
		var pc_d: Dictionary = LivelihoodUIHelper._class_table(per_cap, cls_i)
		var rate_bf: Array = LivelihoodUIHelper._parse_raw_rate(pc_d.get(good_id, null))
		if not rate_bf.is_empty() and BigFrac.sign_of(rate_bf) > 0:
			consumer_classes.append(ck)
		var nec_d: Dictionary = LivelihoodUIHelper._class_table(nec_map, cls_i)
		var bon_d: Dictionary = LivelihoodUIHelper._class_table(bon_map, cls_i)
		if nec_d.has(good_id):
			nec_classes.append(ck)
			role_tags.append("%s必需" % String(cls_short_zh[ck]))
		elif bon_d.has(good_id):
			bon_classes.append(ck)
			role_tags.append(String(cls_bon_tag_zh[ck]))

	if nec_classes.is_empty() and bon_classes.is_empty() and not consumer_classes.is_empty():
		role_tags.append("日常修繕")

	var ws_seen: Dictionary = {}
	var consuming_ws_names: Array[String] = []
	var recipes_v: Variant = _bundle.get("recipes", [])
	if recipes_v is Array:
		for r_v in (recipes_v as Array):
			if not (r_v is Dictionary):
				continue
			var r: Dictionary = r_v as Dictionary
			var in_map: Dictionary = r.get("inputs_per_worker_per_day", {}) as Dictionary
			if not in_map.has(good_id):
				continue
			var in_bf: Array = LivelihoodUIHelper._parse_raw_rate(in_map.get(good_id, null))
			if in_bf.is_empty() or BigFrac.sign_of(in_bf) <= 0:
				continue
			var out_gid: String = String(r.get("output_good_id", ""))
			if not out_gid.is_empty() and not ws_seen.has(out_gid):
				ws_seen[out_gid] = true
				consuming_ws_names.append("%s工坊" % good_name_zh(out_gid))
	consuming_ws_names.sort()

	var is_ship_mat: bool = false
	var ships_v: Variant = _bundle.get("ship_types", [])
	if ships_v is Array:
		for s_v in (ships_v as Array):
			if not (s_v is Dictionary):
				continue
			var bm: Dictionary = (s_v as Dictionary).get("build_materials", {}) as Dictionary
			if bm.has(good_id):
				var qty_bf: Array = LivelihoodUIHelper._parse_raw_rate(bm.get(good_id, null))
				if not qty_bf.is_empty() and BigFrac.sign_of(qty_bf) > 0:
					is_ship_mat = true
					break

	if not consuming_ws_names.is_empty():
		role_tags.append("工坊原料")
	if is_ship_mat:
		role_tags.append("造船建材")

	var is_ws_only: bool = consumer_classes.is_empty() and (not consuming_ws_names.is_empty() or is_ship_mat)

	var summary_parts: PackedStringArray = PackedStringArray()
	if is_ws_only:
		var ws_join: String = ""
		if consuming_ws_names.size() == 1 and not is_ship_mat:
			ws_join = "%s原料（無居民直耗）" % consuming_ws_names[0]
		elif not consuming_ws_names.is_empty() and is_ship_mat:
			ws_join = "工坊原料・造船建材（無居民直耗）"
		elif not consuming_ws_names.is_empty():
			ws_join = "%s原料（無居民直耗）" % "・".join(consuming_ws_names.slice(0, mini(2, consuming_ws_names.size())))
		else:
			ws_join = "造船建材（無居民直耗）"
		summary_parts = PackedStringArray([ws_join])
	else:
		if nec_classes.size() == cls_enum_order.size():
			summary_parts.append("全階層必需品")
		else:
			var added: int = 0
			for tg in role_tags:
				if tg == "工坊原料" or tg == "造船建材":
					continue
				summary_parts.append(tg)
				added += 1
				if added >= 3:
					break
		if not consuming_ws_names.is_empty():
			summary_parts.append("兼工坊原料")
		elif is_ship_mat:
			summary_parts.append("兼造船建材")

	var consumer_summary_zh: String = "・".join(summary_parts) if not summary_parts.is_empty() else "一般商貨"

	var target_port_hint_zh: String = "宜銷人口密集之港"
	if is_ws_only:
		if consuming_ws_names.size() == 1 and not is_ship_mat:
			target_port_hint_zh = "宜銷設有%s之港" % consuming_ws_names[0]
		elif not consuming_ws_names.is_empty() and is_ship_mat:
			target_port_hint_zh = "宜銷大中型船塢與相關工坊港"
		elif not consuming_ws_names.is_empty():
			target_port_hint_zh = "宜銷設有%s等工坊之港" % "、".join(consuming_ws_names.slice(0, mini(2, consuming_ws_names.size())))
		elif is_ship_mat:
			target_port_hint_zh = "宜銷大中型船塢港"
	elif nec_classes.size() == cls_enum_order.size():
		target_port_hint_zh = "宜銷總人口密集之港"
	elif consumer_classes.has("poor") and consumer_classes.has("middle"):
		target_port_hint_zh = "宜銷貧民與中產密集港"
	elif consumer_classes.has("elite") or consumer_classes.has("rich"):
		if consumer_classes.has("middle"):
			target_port_hint_zh = "宜銷中產與富戶密集港"
		else:
			target_port_hint_zh = "宜銷精英與富戶密集港"
	elif consumer_classes.has("middle"):
		target_port_hint_zh = "宜銷中產密集港"

	return {
		"good_id": good_id,
		"consumer_role_tags": role_tags,
		"consumer_classes": consumer_classes,
		"necessity_classes": nec_classes,
		"bonus_classes": bon_classes,
		"is_workshop_input_only": is_ws_only,
		"is_shipbuilding_material": is_ship_mat,
		"consuming_workshop_names_zh": consuming_ws_names,
		"consumer_summary_zh": consumer_summary_zh,
		"target_port_hint_zh": target_port_hint_zh,
	}


func good_industry_role_text(good_id: String) -> String:
	return LivelihoodUIHelper.good_industry_role_text(_bundle, self, good_id)


func public_specialty_origin_ports(good_id: String) -> Array:
	var out: Array = []
	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		var sp_ids: Array = _city_specialty_ids.get(cid, []) as Array
		if sp_ids.has(good_id):
			out.append({
				"city_id": cid,
				"name_zh": node_name_zh(cid),
			})
	return out


func _format_space_units_text(good_id: String, units: int) -> String:
	if units <= 0:
		return "0 格"
	var sp: PackedInt64Array = good_cargo_space(good_id)
	var num: int = int(sp[0]) * units if sp.size() >= 2 else units
	var den: int = int(sp[1]) if (sp.size() >= 2 and int(sp[1]) > 0) else 1
	var whole: int = num / den
	var rem: int = num % den
	if rem == 0:
		return "%d 格" % whole
	var bf: Array = BigFrac.make_ints(num, den)
	var dec: String = format_frac_decimal(bf, 2)
	while dec.contains(".") and dec.ends_with("0"):
		dec = dec.substr(0, dec.length() - 1)
	if dec.ends_with("."):
		dec = dec.substr(0, dec.length() - 1)
	return "%s 格" % dec


func _calc_withdrawal_cost_raw(held_qty_raw: int, total_cost_raw: int, out_qty_raw: int) -> int:
	if held_qty_raw <= 0 or out_qty_raw <= 0 or total_cost_raw <= 0:
		return 0
	if out_qty_raw >= held_qty_raw:
		return total_cost_raw
	var num_bi: PackedInt64Array = BigInt.mul_i64(total_cost_raw, out_qty_raw)
	return BigInt.to_int(BigInt.floor_div(num_bi, BigInt.from_int(held_qty_raw)))


const BATCH_PRICE_IMPACT_WARN_PCT: int = 5


func build_market_batch_preview(
		port_id: String,
		fleet_or_null: Variant,
		channel: String,
		good_id: String,
		batch_size: int) -> Dictionary:
	var qs: int = maxi(1, qty_scale())
	var m_scale: int = maxi(1, money_scale())
	var fl: Fleet.FleetInstance = fleet_or_null as Fleet.FleetInstance if (fleet_or_null is Fleet.FleetInstance) else null
	var fl_ok: bool = (fl != null and fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == port_id)
	var wh: Warehouse = _world.get_player_warehouse(port_id, _player_id) if _world != null else null

	var ship_qty_raw: int = fl.cargo_hold.quantity_of(good_id) if fl_ok else 0
	var ship_cost_raw: int = fl.cargo_hold.total_cost_of(good_id) if fl_ok else 0
	var ship_units: int = ship_qty_raw / qs
	var ship_avg_raw: int = _calc_withdrawal_cost_raw(ship_qty_raw, ship_cost_raw, qs) if ship_qty_raw > 0 else -1

	var wh_qty_raw: int = wh.quantity_of(good_id) if wh != null else 0
	var wh_cost_raw: int = wh.total_cost_of(good_id) if wh != null else 0
	var wh_units: int = wh_qty_raw / qs
	var wh_avg_raw: int = _calc_withdrawal_cost_raw(wh_qty_raw, wh_cost_raw, qs) if wh_qty_raw > 0 else -1

	var quotes: Dictionary = compute_effective_channel_quotes(port_id, fl, channel, good_id, batch_size)
	var b_eff: int = int(quotes.get("left_eff_units", 0))
	var b_cost_raw: int = int(quotes.get("left_total_raw", 0))
	var s_eff: int = int(quotes.get("right_eff_units", 0))
	var s_rev_raw: int = int(quotes.get("right_total_raw", 0))

	var b_unit_raw: int = 0
	if b_eff > 0:
		var bu_bf: Array = BigFrac.div(BigFrac.make_ints(b_cost_raw, m_scale), BigFrac.from_int(b_eff))
		b_unit_raw = BigFrac.round_half_to_even_int(BigFrac.mul(bu_bf, BigFrac.from_int(m_scale)))

	var s_unit_raw: int = 0
	if s_eff > 0:
		var su_bf: Array = BigFrac.div(BigFrac.make_ints(s_rev_raw, m_scale), BigFrac.from_int(s_eff))
		s_unit_raw = BigFrac.round_half_to_even_int(BigFrac.mul(su_bf, BigFrac.from_int(m_scale)))

	# 單件現價對照（與批量均價同口徑：買入含稅／賣出稅後）
	var spot_buy_1_raw: int = 0
	var spot_sell_1_raw: int = 0
	var sim_pv: SingleCitySimulation = _world.get_city(port_id) if _world != null else null
	if sim_pv != null:
		var b1: Dictionary = preview_buy(port_id, good_id, 1)
		if bool(b1.get("ok", false)):
			spot_buy_1_raw = int(b1.get("total_cost_raw", 0))
		var s1_q: Dictionary = sim_pv.market().quote_sell(good_id, qs, player_account_ref())
		if not s1_q.is_empty():
			spot_sell_1_raw = int(s1_q.get("net_cash_delta_raw", 0))
		else:
			Int128Math.clear_error()

	var spot_vs_batch_txt: String = ""
	var buy_dev_pct: int = 0
	var sell_dev_pct: int = 0
	var impact_warn_txt: String = ""
	if channel != CHANNEL_WH_SHIP:
		var parts_sv: PackedStringArray = PackedStringArray()
		if spot_buy_1_raw > 0:
			var b_cmp: String = "（單件 %s" % format_money_raw(spot_buy_1_raw, HUD_SILVER_DECIMALS)
			if b_eff > 0:
				b_cmp += "　均價 %s" % format_money_raw(b_unit_raw, HUD_SILVER_DECIMALS)
				buy_dev_pct = ((b_unit_raw - spot_buy_1_raw) * 100) / maxi(1, spot_buy_1_raw)
			b_cmp += "）"
			parts_sv.append("買" + b_cmp)
		if spot_sell_1_raw > 0:
			var s_cmp: String = "（單件 %s" % format_money_raw(spot_sell_1_raw, HUD_SILVER_DECIMALS)
			if s_eff > 0:
				s_cmp += "　均價 %s" % format_money_raw(s_unit_raw, HUD_SILVER_DECIMALS)
				sell_dev_pct = ((spot_sell_1_raw - s_unit_raw) * 100) / maxi(1, spot_sell_1_raw)
			s_cmp += "）"
			parts_sv.append("賣" + s_cmp)
		spot_vs_batch_txt = "單件與批量均價：" + "　".join(parts_sv) if not parts_sv.is_empty() else ""

		var warn_parts: PackedStringArray = PackedStringArray()
		if buy_dev_pct >= BATCH_PRICE_IMPACT_WARN_PCT and b_eff > 1:
			warn_parts.append("買入均價較單件現價偏高 %d%%" % buy_dev_pct)
		if sell_dev_pct >= BATCH_PRICE_IMPACT_WARN_PCT and s_eff > 1:
			warn_parts.append("賣出均價較單件現價偏低 %d%%" % sell_dev_pct)
		if not warn_parts.is_empty():
			impact_warn_txt = "批量較大，%s，分批或少量交易更划算" % "且".join(warn_parts)

	var s_cogs_raw: int = 0
	if s_eff > 0:
		if channel == CHANNEL_MARKET_SHIP:
			s_cogs_raw = _calc_withdrawal_cost_raw(ship_qty_raw, ship_cost_raw, s_eff * qs)
		elif channel == CHANNEL_MARKET_WH:
			s_cogs_raw = _calc_withdrawal_cost_raw(wh_qty_raw, wh_cost_raw, s_eff * qs)
	var s_profit_raw: int = s_rev_raw - s_cogs_raw

	var sign_prefix: String = "+" if s_profit_raw >= 0 else ""
	var buy_line: String = ""
	var sell_line: String = ""
	var transfer_line: String = ""
	if channel == CHANNEL_WH_SHIP:
		var tr_units: int = b_eff if b_eff > 0 else s_eff
		var tr_dir: String = "商棧往船艙" if b_eff > 0 else "船艙往商棧"
		transfer_line = "移倉 %d 件：%s" % [
			tr_units if tr_units > 0 else maxi(1, batch_size),
			tr_dir,
		]
	else:
		if b_eff > 0:
			buy_line = "買入（批量 %d）：含稅實付 %s 兩（均價 %s）" % [
				b_eff,
				format_money_raw(b_cost_raw, HUD_SILVER_DECIMALS),
				format_money_raw(b_unit_raw, HUD_SILVER_DECIMALS),
			]
		else:
			buy_line = "買入：%s" % String(quotes.get("left_disable_reason", "當前無可購量"))

		if s_eff > 0:
			sell_line = "賣出（批量 %d）：稅後實得 %s 兩（淨利 %s%s 兩）" % [
				s_eff,
				format_money_raw(s_rev_raw, HUD_SILVER_DECIMALS),
				sign_prefix,
				format_money_raw(s_profit_raw, HUD_SILVER_DECIMALS),
			]
		else:
			sell_line = "賣出：%s" % String(quotes.get("right_disable_reason", "尚待備貨"))

	var space_text: String = ""
	var sell_space_text: String = ""

	return {
		"channel": channel,
		"batch_size": batch_size,
		"unit_space_text": "",
		"buy_space_text": space_text,
		"sell_space_text": sell_space_text,
		"has_docked_fleet": fl_ok,
		"has_warehouse": wh != null,
		"ship_units": ship_units,
		"ship_avg_raw": ship_avg_raw,
		"ship_text": ("%d 件（含稅均價 %s 兩）" % [ship_units, format_money_raw(ship_avg_raw, HUD_SILVER_DECIMALS)]) if ship_units > 0 else "0 件",
		"wh_units": wh_units,
		"wh_avg_raw": wh_avg_raw,
		"wh_text": "未設商棧" if wh == null else (("%d 件（均價 %s 兩）" % [wh_units, format_money_raw(wh_avg_raw, HUD_SILVER_DECIMALS)]) if wh_units > 0 else "0 件"),
		"buy_eff_units": b_eff,
		"buy_total_raw": b_cost_raw,
		"buy_unit_raw": b_unit_raw,
		"buy_dev_pct": buy_dev_pct,
		"spot_buy_1_raw": spot_buy_1_raw,
		"spot_sell_1_raw": spot_sell_1_raw,
		"sell_unit_raw": s_unit_raw,
		"sell_dev_pct": sell_dev_pct,
		"spot_vs_batch_text": spot_vs_batch_txt,
		"price_impact_warning_text": impact_warn_txt,
		"buy_line_text": buy_line,
		"sell_eff_units": s_eff,
		"sell_net_cash_raw": s_rev_raw,
		"sell_cogs_raw": s_cogs_raw,
		"sell_profit_raw": s_profit_raw,
		"sell_line_text": sell_line,
		"transfer_line_text": transfer_line,
	}


## G33：雙價市場即時買賣精算與預估本筆盈虧（全程 BigFrac／BigInt 整數運算，嚴禁浮點計銀兩）。
## 賣出成本採當前船艙 ex_tax_cost_raw_of 或商棧 accounting_cost_raw_of 之加權平均會計單位成本。
func compute_trade_pnl_preview(
		port_id: String,
		fleet_or_null: Variant,
		channel: String,
		good_id: String,
		batch_size: int) -> Dictionary:
	var qs: int = maxi(1, qty_scale())
	var m_scale: int = maxi(1, money_scale())
	var fl: Fleet.FleetInstance = fleet_or_null as Fleet.FleetInstance if (fleet_or_null is Fleet.FleetInstance) else null
	var fl_ok: bool = (fl != null and fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == port_id)
	var wh: Warehouse = _world.get_player_warehouse(port_id, _player_id) if _world != null else null

	var held_qty_raw: int = 0
	var held_total_cost_raw: int = 0
	var held_acct_cost_raw: int = 0
	if channel == CHANNEL_MARKET_SHIP and fl_ok:
		held_qty_raw = fl.cargo_hold.quantity_of(good_id)
		held_total_cost_raw = fl.cargo_hold.total_cost_of(good_id)
		held_acct_cost_raw = fl.cargo_hold.ex_tax_cost_raw_of(good_id)
	elif channel == CHANNEL_MARKET_WH and wh != null:
		held_qty_raw = wh.quantity_of(good_id)
		held_total_cost_raw = wh.total_cost_of(good_id)
		held_acct_cost_raw = wh.accounting_cost_raw_of(good_id)

	var quotes: Dictionary = compute_effective_channel_quotes(port_id, fl, channel, good_id, batch_size)
	var b_eff: int = int(quotes.get("left_eff_units", 0))
	var b_total_raw: int = int(quotes.get("left_total_raw", 0))
	var s_eff: int = int(quotes.get("right_eff_units", 0))
	var s_net_rev_raw: int = int(quotes.get("right_total_raw", 0))

	var b_tax_raw: int = 0
	var s_tax_raw: int = 0
	var b_price_before_text: String = ""
	var b_price_after_text: String = ""
	var s_price_before_text: String = ""
	var s_price_after_text: String = ""
	var sim: SingleCitySimulation = _world.get_city(port_id) if _world != null else null
	if sim != null and channel != CHANNEL_WH_SHIP:
		var acct_ref: Variant = player_account_ref()
		if b_eff > 0:
			var bq: Dictionary = sim.market().quote_buy(good_id, b_eff * qs, acct_ref)
			if not bq.is_empty():
				b_tax_raw = int(bq.get("tax_amount_raw", 0))
				b_price_before_text = format_frac_decimal(BigFrac.from_int_frac(bq["price_before"]), HUD_SILVER_DECIMALS)
				b_price_after_text = format_frac_decimal(BigFrac.from_int_frac(bq["price_after"]), HUD_SILVER_DECIMALS)
			else:
				Int128Math.clear_error()
		if s_eff > 0:
			var sq: Dictionary = sim.market().quote_sell(good_id, s_eff * qs, acct_ref)
			if not sq.is_empty():
				s_tax_raw = int(sq.get("tax_amount_raw", 0))
				s_price_before_text = format_frac_decimal(BigFrac.from_int_frac(sq["price_before"]), HUD_SILVER_DECIMALS)
				s_price_after_text = format_frac_decimal(BigFrac.from_int_frac(sq["price_after"]), HUD_SILVER_DECIMALS)
			else:
				Int128Math.clear_error()

	# 買入精算（含稅總支出、折合含稅單價、較基準價偏差%、買入後含稅持倉均價）
	var b_unit_raw: int = 0
	var b_unit_text: String = "0.00"
	var b_vs_base_pct: int = 0
	var b_vs_base_pct_text: String = "0%"
	var post_buy_avg_raw: int = 0
	var post_buy_avg_text: String = "0.00"
	var base_bf: Array = good_base_price_bf(good_id)
	if b_eff > 0:
		var b_unit_bf: Array = BigFrac.div(BigFrac.make_ints(b_total_raw, m_scale), BigFrac.from_int(b_eff))
		b_unit_raw = BigFrac.round_half_to_even_int(BigFrac.mul(b_unit_bf, BigFrac.from_int(m_scale)))
		b_unit_text = format_frac_decimal(b_unit_bf, HUD_SILVER_DECIMALS)
		if BigFrac.sign_of(base_bf) > 0:
			var diff_bf: Array = BigFrac.sub(b_unit_bf, base_bf)
			var pct_bf: Array = BigFrac.mul(BigFrac.div(diff_bf, base_bf), BigFrac.from_int(100))
			b_vs_base_pct = BigFrac.round_half_to_even_int(pct_bf)
			b_vs_base_pct_text = _signed_pct_text(b_vs_base_pct)
		var new_qty_raw: int = held_qty_raw + b_eff * qs
		var new_tot_cost_raw: int = held_total_cost_raw + b_total_raw
		if new_qty_raw > 0:
			var post_avg_bf: Array = BigFrac.div(BigFrac.make_ints(new_tot_cost_raw, m_scale), BigFrac.make_ints(new_qty_raw, qs))
			post_buy_avg_raw = BigFrac.round_half_to_even_int(BigFrac.mul(post_avg_bf, BigFrac.from_int(m_scale)))
			post_buy_avg_text = format_frac_decimal(post_avg_bf, HUD_SILVER_DECIMALS)

	# 賣出精算（扣稅實收 − 加權平均會計單位成本 × 賣出量；含買稅總成本併存供提示參考）
	var sell_acct_cogs_raw: int = 0
	var sell_total_cogs_raw: int = 0
	var sell_pnl_raw: int = 0
	var sell_pnl_pct_text: String = "—"
	var sell_pnl_pct_tenths: int = 0
	var sell_has_cost: bool = false
	var held_acct_unit_raw: int = 0
	if held_qty_raw > 0:
		held_acct_unit_raw = _calc_withdrawal_cost_raw(held_qty_raw, held_acct_cost_raw, qs)
	if s_eff > 0 and held_qty_raw > 0:
		sell_acct_cogs_raw = _calc_withdrawal_cost_raw(held_qty_raw, held_acct_cost_raw, s_eff * qs)
		sell_total_cogs_raw = _calc_withdrawal_cost_raw(held_qty_raw, held_total_cost_raw, s_eff * qs)
		sell_pnl_raw = s_net_rev_raw - sell_acct_cogs_raw
		if sell_acct_cogs_raw > 0:
			sell_has_cost = true
			var spct_bf: Array = BigFrac.mul(
				BigFrac.div(BigFrac.make_ints(sell_pnl_raw, m_scale), BigFrac.make_ints(sell_acct_cogs_raw, m_scale)),
				BigFrac.from_int(100)
			)
			sell_pnl_pct_tenths = BigFrac.round_half_to_even_int(BigFrac.mul(spct_bf, BigFrac.from_int(10)))
			var s_sign: String = "+" if sell_pnl_pct_tenths >= 0 else "-"
			var abs_t: int = absi(sell_pnl_pct_tenths)
			sell_pnl_pct_text = "%s%d.%d%%" % [s_sign, abs_t / 10, abs_t % 10]
	elif s_eff > 0:
		sell_pnl_raw = s_net_rev_raw

	return {
		"channel": channel,
		"held_qty_raw": held_qty_raw,
		"held_total_cost_raw": held_total_cost_raw,
		"held_acct_cost_raw": held_acct_cost_raw,
		"held_acct_unit_raw": held_acct_unit_raw,
		"buy_eff_units": b_eff,
		"buy_total_raw": b_total_raw,
		"buy_tax_raw": b_tax_raw,
		"buy_unit_raw": b_unit_raw,
		"buy_unit_text": b_unit_text,
		"buy_vs_base_pct": b_vs_base_pct,
		"buy_vs_base_pct_text": b_vs_base_pct_text,
		"post_buy_avg_raw": post_buy_avg_raw,
		"post_buy_avg_text": post_buy_avg_text,
		"buy_price_before_text": b_price_before_text,
		"buy_price_after_text": b_price_after_text,
		"buy_disable_reason": String(quotes.get("left_disable_reason", "當前無可購量")),
		"sell_eff_units": s_eff,
		"sell_net_rev_raw": s_net_rev_raw,
		"sell_tax_raw": s_tax_raw,
		"sell_acct_cogs_raw": sell_acct_cogs_raw,
		"sell_total_cogs_raw": sell_total_cogs_raw,
		"sell_pnl_raw": sell_pnl_raw,
		"sell_pnl_pct_tenths": sell_pnl_pct_tenths,
		"sell_pnl_pct_text": sell_pnl_pct_text,
		"sell_has_cost": sell_has_cost,
		"sell_price_before_text": s_price_before_text,
		"sell_price_after_text": s_price_after_text,
		"sell_disable_reason": String(quotes.get("right_disable_reason", "尚待備貨")),
	}


func _signed_pct_text(pct_val: int) -> String:
	if pct_val > 0:
		return "+%d%%" % pct_val
	return "%d%%" % pct_val


func _freshness_color(is_live: bool, age_days: int) -> Color:
	if is_live:
		return G9C_INK_POS
	var stale_thr: int = G9C_STALE_DAYS_FALLBACK
	if _world != null and _world.broker_macro_stats() != null:
		stale_thr = _world.broker_macro_stats().stale_age_days()
	if age_days >= stale_thr:
		return G9C_INK_STALE
	return G9C_INK_DARK


func build_macro_stats_ui_data(
		scope_id: String,
		city_id: String,
		period_id: String = BrokerMacroStats.PERIOD_DAYS_30,
		selected_good_id: String = "rice") -> Dictionary:
	if _world == null or _world.broker_macro_stats() == null:
		return {"coverage_text": "商訊引擎未啟用", "hint_text": "", "rows": [], "port_rows": []}
	var bms: BrokerMacroStats = _world.broker_macro_stats()
	var eff_cid: String = city_id if not city_id.is_empty() else player_home_port_id()
	var total_ports: int = bms.city_ids().size()
	var qs: int = maxi(1, qty_scale())
	var active_goods: PackedStringArray = bms.active_goods()
	var eff_gid: String = selected_good_id
	if eff_gid.is_empty() or not active_goods.has(eff_gid):
		eff_gid = "rice" if active_goods.has("rice") else (String(active_goods[0]) if not active_goods.is_empty() else "rice")

	var eff_period: String = period_id
	if eff_period == BrokerMacroStats.PERIOD_CURRENT:
		eff_period = BrokerMacroStats.PERIOD_DAYS_30

	var p_book_id: String = BrokerMacroStats.port_book_id(eff_cid)
	var port_sum: Dictionary = bms.build_book_summary(_world, p_book_id, eff_period)
	var player_sum: Dictionary = bms.build_book_summary(_world, BrokerMacroStats.PLAYER_BOOK_ID, eff_period)
	var port_cur: Dictionary = bms.build_book_summary(_world, p_book_id, BrokerMacroStats.PERIOD_CURRENT)
	var player_cur: Dictionary = bms.build_book_summary(_world, BrokerMacroStats.PLAYER_BOOK_ID, BrokerMacroStats.PERIOD_CURRENT)
	var p_cov: Dictionary = port_sum["coverage"] as Dictionary
	var pl_cov: Dictionary = player_sum["coverage"] as Dictionary

	var use_player: bool = (scope_id == "player")
	var is_diff: bool = (scope_id == "diff")
	var cov_text: String = ""
	var hint_text: String = ""
	if use_player:
		cov_text = "私簿親歷：已知 %d 港（共 %d 港，即時據點 %d 港・親訪留存 %d 港）" % [
			int(pl_cov["known_ports"]),
			total_ports,
			int(pl_cov["live_ports"]),
			int(pl_cov["mailbag_ports"]),
		]
		hint_text = "本號私簿僅錄自家商棧駐守與船隊親訪之一手實帳，絕不混入外人轉述舊聞；未曾親歷之海港皆留白待拓。"
	else:
		cov_text = "公簿收錄：已知 %d 港（共 %d 港，船訊平均延遲 %d 日）" % [
			int(p_cov["known_ports"]),
			total_ports,
			int(p_cov["avg_age_days"]),
		]
		if is_diff:
			cov_text += "　私簿親歷：已知 %d 港（共 %d 港）" % [int(pl_cov["known_ports"]), total_ports]
		hint_text = "牙行公簿所載，悉數彙自往來抵港商船所攜之各埠行情快照；海路迢遞，外港商訊或有數日延遲，惟本號親訪或設棧者可得即時真帳。"

	# ── 20 項活躍貨品選擇器清單 ──
	var goods_list: Array = []
	for g_v in active_goods:
		var gid_s: String = String(g_v)
		goods_list.append({
			"good_id": gid_s,
			"name_zh": good_name_zh(gid_s),
		})

	# ── 單一貨品明細（18 港溯源與可驗算合計）──
	var p_det: Dictionary = bms.build_good_port_details(_world, p_book_id, eff_gid)
	var pl_det: Dictionary = bms.build_good_port_details(_world, BrokerMacroStats.PLAYER_BOOK_ID, eff_gid)
	var primary_det: Dictionary = pl_det if use_player else p_det
	var base_px_raw: int = int(primary_det["base_price_raw"])

	var p_ports_by_id: Dictionary = {}
	for pr_v in (p_det["ports"] as Array):
		var pr_d: Dictionary = pr_v as Dictionary
		p_ports_by_id[String(pr_d["port_id"])] = pr_d
	var pl_ports_by_id: Dictionary = {}
	for plr_v in (pl_det["ports"] as Array):
		var plr_d: Dictionary = plr_v as Dictionary
		pl_ports_by_id[String(plr_d["port_id"])] = plr_d

	var spec_port_set: Dictionary = {}
	for sp_v in public_specialty_origin_ports(eff_gid):
		if sp_v is Dictionary:
			spec_port_set[String((sp_v as Dictionary).get("port_id", ""))] = true
		else:
			spec_port_set[String(sp_v)] = true
	var port_rows: Array = []
	for pr_v in (primary_det["ports"] as Array):
		var pr: Dictionary = pr_v as Dictionary
		var pid: String = String(pr["port_id"])
		var p_known: bool = bool((p_ports_by_id.get(pid, {}) as Dictionary).get("is_known", false))
		var pl_known: bool = bool((pl_ports_by_id.get(pid, {}) as Dictionary).get("is_known", false))
		var is_known: bool = bool(pr["is_known"])
		var is_spec: bool = spec_port_set.has(pid)
		var port_disp: String = ("%s［特產］" % node_name_zh(pid)) if is_spec else node_name_zh(pid)
		var src_kind: String = String(pr["source_kind"])
		var age_days: int = int(pr["age_days"])

		var px_txt: String = "—"
		var px_col: Color = G9C_INK_SUB
		var pc_txt: String = "—"
		var net_col: Color = G9C_INK_SUB
		var urg_txt: String = "—"
		var urg_col: Color = G9C_INK_SUB
		var src_txt: String = "本號未訪" if use_player else "尚無船訊"
		var src_col: Color = G9C_INK_SUB
		var sort_price: int = -1
		var sort_net: int = -999999999
		var sort_age: int = 999999

		if is_diff:
			var p_rec: Dictionary = p_ports_by_id.get(pid, {}) as Dictionary
			var pl_rec: Dictionary = pl_ports_by_id.get(pid, {}) as Dictionary
			if p_known or pl_known:
				var p_ps: String = ("%s" % format_money_raw(int(p_rec["price_raw"]), HUD_SILVER_DECIMALS)) if p_known else "—"
				var pl_ps: String = ("%s" % format_money_raw(int(pl_rec["price_raw"]), HUD_SILVER_DECIMALS)) if pl_known else "—"
				px_txt = "公 %s　私 %s 兩" % [p_ps, pl_ps]
				px_col = G9C_INK_DARK
				sort_price = int(p_rec["price_raw"]) if p_known else int(pl_rec["price_raw"])
		elif is_known:
			var px_r: int = int(pr["price_raw"])
			sort_price = px_r
			var dev_p: int = 0
			if base_px_raw > 0:
				dev_p = BrokerMacroStats._div_half_up_i64((px_r - base_px_raw) * 100, base_px_raw)
			px_txt = "%s 兩（%s）" % [format_money_raw(px_r, HUD_SILVER_DECIMALS), _signed_pct_text(dev_p)]
			px_col = G9C_INK_NEG if dev_p > 10 else (G9C_INK_POS if dev_p < -10 else G9C_INK_DARK)

		if is_known:
			var d_prod: int = int(pr["daily_prod_raw"]) / qs
			var d_cons: int = int(pr["daily_cons_raw"]) / qs
			var d_net: int = d_prod - d_cons
			sort_net = d_net
			pc_txt = "產 %d 耗 %d（淨 %s%d）" % [d_prod, d_cons, "+" if d_net > 0 else "", d_net]
			net_col = G9C_INK_POS if d_net >= 0 else G9C_INK_NEG
			var u_qty: int = int(pr["urgent_shortfall_raw"]) / qs
			urg_txt = ("%d 件" % u_qty) if u_qty > 0 else "無"
			urg_col = G9C_INK_NEG if u_qty > 0 else G9C_INK_SUB
			sort_age = age_days
			if src_kind == "live":
				src_txt = "即時（本港與商棧）"
				src_col = G9C_INK_POS
			elif src_kind == "visited":
				src_txt = "%d 日前（本號親訪）" % age_days
				src_col = G9C_INK_STALE if age_days >= bms.stale_age_days() else G9C_INK_BRONZE
			else:
				src_txt = "%d 日前（抵港船訊）" % age_days
				src_col = G9C_INK_STALE if age_days >= bms.stale_age_days() else G9C_INK_DARK
		elif is_diff and pl_known:
			var pl_rec2: Dictionary = pl_ports_by_id.get(pid, {}) as Dictionary
			var d_prod2: int = int(pl_rec2["daily_prod_raw"]) / qs
			var d_cons2: int = int(pl_rec2["daily_cons_raw"]) / qs
			var d_net2: int = d_prod2 - d_cons2
			sort_net = d_net2
			pc_txt = "產 %d 耗 %d（淨 %s%d）" % [d_prod2, d_cons2, "+" if d_net2 > 0 else "", d_net2]
			net_col = G9C_INK_POS if d_net2 >= 0 else G9C_INK_NEG
			src_txt = "僅私簿有錄"
			src_col = G9C_INK_BRONZE
			sort_age = int(pl_rec2.get("age_days", 0))

		port_rows.append({
			"port_id": pid,
			"is_known": is_known,
			"is_specialty": is_spec,
			"source_kind": src_kind,
			"age_days": age_days,
			"port_text": port_disp,
			"price_text": px_txt,
			"price_color": px_col,
			"prod_cons_text": pc_txt,
			"prod_cons_color": net_col,
			"urgent_text": urg_txt,
			"urgent_color": urg_col,
			"source_text": src_txt,
			"source_color": src_col,
			"sort_age": sort_age,
			"sort_price": sort_price,
			"sort_net": sort_net,
		})

	# ── 彙總規格卡（左上方 2×2）與可驗算合計列 ──
	var known_cnt: int = int(primary_det["known_port_count"])
	var sum_prod_u: int = int(primary_det["sum_daily_prod_raw"]) / qs
	var sum_cons_u: int = int(primary_det["sum_daily_cons_raw"]) / qs
	var sum_net_u: int = sum_prod_u - sum_cons_u
	var sum_urg_u: int = int(primary_det["sum_urgent_shortfall_raw"]) / qs
	var m_scale_i: int = maxi(1, money_scale())

	var oldest_age_days: int = 0
	var age_sum_days: int = 0
	var eff_price_sum: int = 0
	var eff_price_cnt: int = 0
	var all_price_sum: int = 0
	var all_price_cnt: int = 0
	var port_age_by_id: Dictionary = {}
	for pr_chk_v in (primary_det["ports"] as Array):
		var pr_chk: Dictionary = pr_chk_v as Dictionary
		if not bool(pr_chk.get("is_known", false)):
			continue
		var chk_pid: String = String(pr_chk["port_id"])
		var chk_age: int = maxi(0, int(pr_chk.get("age_days", 0)))
		port_age_by_id[chk_pid] = chk_age
		if chk_age > oldest_age_days:
			oldest_age_days = chk_age
		age_sum_days += chk_age
		var chk_px_r: int = int(pr_chk.get("price_raw", -1))
		if chk_px_r >= 0:
			all_price_sum += chk_px_r
			all_price_cnt += 1
			var chk_prod: int = int(pr_chk.get("daily_prod_raw", 0))
			var chk_cons: int = int(pr_chk.get("daily_cons_raw", 0))
			var is_zero_activity: bool = (chk_prod <= 0 and chk_cons <= 0)
			var is_at_floor: bool = false
			if is_zero_activity and _world != null:
				var chk_sim: SingleCitySimulation = _world.get_city(chk_pid)
				if chk_sim != null:
					var f_bf: Array = chk_sim.market().price_model.floor_price_big(eff_gid, chk_sim.market().is_specialty(eff_gid))
					var floor_raw: int = BigFrac.floor_int(BigFrac.mul(f_bf, BigFrac.from_int(m_scale_i)))
					if chk_px_r <= floor_raw:
						is_at_floor = true
			if not (is_zero_activity and is_at_floor):
				eff_price_sum += chk_px_r
				eff_price_cnt += 1

	var avg_age_disp: int = BrokerMacroStats._div_half_up_i64(age_sum_days, known_cnt) if known_cnt > 0 else 0
	var used_effective_avg: bool = eff_price_cnt > 0
	var cur_avg_raw: int = int(primary_det["avg_price_raw"])
	var avg_basis_note: String = "有效產銷港算術均價"
	if used_effective_avg:
		cur_avg_raw = BrokerMacroStats._div_half_up_i64(eff_price_sum, eff_price_cnt)
		if eff_price_cnt < all_price_cnt:
			avg_basis_note = "有效產銷港算術均價（%d 港，已剔除 %d 空港）" % [eff_price_cnt, all_price_cnt - eff_price_cnt]
		else:
			avg_basis_note = "有效產銷港算術均價（%d 港）" % eff_price_cnt
	elif all_price_cnt > 0:
		cur_avg_raw = BrokerMacroStats._div_half_up_i64(all_price_sum, all_price_cnt)
		avg_basis_note = "全已知港算術均價（無產銷港）"
	else:
		avg_basis_note = "尚無有效商訊"

	var cur_avg_txt: String = "尚無商訊"
	var cur_avg_col: Color = G9C_INK_SUB
	if known_cnt > 0 and cur_avg_raw >= 0:
		var dev_cur: int = BrokerMacroStats._div_half_up_i64((cur_avg_raw - base_px_raw) * 100, maxi(1, base_px_raw))
		cur_avg_txt = "%s 兩（%s）" % [format_money_raw(cur_avg_raw, HUD_SILVER_DECIMALS), _signed_pct_text(dev_cur)]
		cur_avg_col = G9C_INK_NEG if dev_cur > 10 else (G9C_INK_POS if dev_cur < -10 else G9C_INK_DARK)

	var p_good_cur: Dictionary = ((port_cur["goods_by_id"] as Dictionary).get(eff_gid, {}) as Dictionary)
	var pl_good_cur: Dictionary = ((player_cur["goods_by_id"] as Dictionary).get(eff_gid, {}) as Dictionary)
	var primary_good_cur: Dictionary = pl_good_cur if use_player else p_good_cur

	var arb_txt: String = "急單缺口 %d 件" % sum_urg_u if sum_urg_u > 0 else "暫無急單"
	var arb_sub: String = "依記錄市價估算，未計航程、商稅與批量價格衝擊"
	if bool(primary_good_cur.get("has_arbitrage", false)):
		var buy_pid: String = String(primary_good_cur["min_buy_port_id"])
		var sell_pid: String = String(primary_good_cur["max_sell_port_id"])
		var buy_age_s: String = _format_intel_age_text(int(port_age_by_id.get(buy_pid, 0)))
		var sell_age_s: String = _format_intel_age_text(int(port_age_by_id.get(sell_pid, 0)))
		# G12：價差另起一行並使用「兩/格」，避免卡片窄寬時「兩/格」被拆斷成兩行
		arb_txt = "%s（%s）→ %s（%s）\n每格 %s 兩" % [
			node_name_zh(buy_pid),
			buy_age_s,
			node_name_zh(sell_pid),
			sell_age_s,
			format_money_raw(int(primary_good_cur["profit_per_space_raw"]), HUD_SILVER_DECIMALS),
		]

	var is_full_map: bool = (known_cnt >= total_ports and total_ports > 0)
	var oldest_txt: String = "皆為今日" if oldest_age_days <= 0 else ("最舊 %d 日" % oldest_age_days)
	var cov_cell_sub: String = "覆蓋 %d 港（共 %d 港）　延遲 %d 日（%s）" % [known_cnt, total_ports, avg_age_disp, oldest_txt]
	var cell2_lbl: String = "全海圖已知總產耗" if is_full_map else ("已知 %d 港產耗" % known_cnt)
	var cell3_lbl: String = "全圖有效均價" if is_full_map else "已知港有效均價"

	var summary_card: Dictionary = {
		"cell1_label": "貨品與基準價",
		"cell1_value": "%s（基準 %s 兩）" % [good_name_zh(eff_gid), format_money_raw(base_px_raw, HUD_SILVER_DECIMALS)],
		"cell2_label": cell2_lbl,
		"cell2_value": ("產 %d 耗 %d（淨 %s%d）" % [sum_prod_u, sum_cons_u, "+" if sum_net_u > 0 else "", sum_net_u]) if known_cnt > 0 else "尚無商訊",
		"cell2_sub": cov_cell_sub,
		"cell3_label": cell3_lbl,
		"cell3_value": cur_avg_txt,
		"cell3_sub": avg_basis_note,
		"cell3_color": cur_avg_col,
		"cell4_label": "急單缺口與最佳價差",
		"cell4_value": arb_txt,
		"cell4_sub": arb_sub,
	}
	if is_diff:
		var pl_cnt: int = int(pl_det["known_port_count"])
		var pl_prod_u: int = int(pl_det["sum_daily_prod_raw"]) / qs
		var pl_cons_u: int = int(pl_det["sum_daily_cons_raw"]) / qs
		summary_card["cell2_value"] = "公產 %d 耗 %d　私產 %d 耗 %d" % [sum_prod_u, sum_cons_u, pl_prod_u, pl_cons_u]
		summary_card["cell2_sub"] = "公簿 %d 港（共 %d 港，%s）· 私簿 %d 港" % [known_cnt, total_ports, oldest_txt, pl_cnt]
		var pl_avg_r: int = int(pl_det["avg_price_raw"])
		var pl_avg_s: String = ("%s 兩" % format_money_raw(pl_avg_r, HUD_SILVER_DECIMALS)) if pl_cnt > 0 and pl_avg_r >= 0 else "—"
		var p_avg_s: String = ("%s 兩" % format_money_raw(cur_avg_raw, HUD_SILVER_DECIMALS)) if known_cnt > 0 and cur_avg_raw >= 0 else "—"
		summary_card["cell3_label"] = "公簿與私簿均價"
		summary_card["cell3_value"] = "公 %s　私 %s" % [p_avg_s, pl_avg_s]

	var footer_avg_s: String = ("%s 兩" % format_money_raw(cur_avg_raw, HUD_SILVER_DECIMALS)) if known_cnt > 0 and cur_avg_raw >= 0 else "—"
	var footer_scope_lbl: String = "全圖有效均價" if is_full_map else "已知港均價"
	var reconcile_footer: String = "已知 %d 港（共 %d 港）合計：日產 %d 日耗 %d（淨 %s%d）　%s %s（%s）" % [
		known_cnt,
		total_ports,
		sum_prod_u,
		sum_cons_u,
		"+" if sum_net_u > 0 else "",
		sum_net_u,
		footer_scope_lbl,
		footer_avg_s,
		oldest_txt,
	]

	# ── 折線圖資料（近 30 日 / 近 1 年 / 開局至今）──
	var p_pts: Array = bms.query_series_points(p_book_id, eff_gid, eff_period)
	var pl_pts: Array = bms.query_series_points(BrokerMacroStats.PLAYER_BOOK_ID, eff_gid, eff_period)
	var chart_points: Array = []
	var max_len: int = maxi(p_pts.size(), pl_pts.size())
	var src_main: Array = pl_pts if use_player else p_pts
	for i in range(max_len if is_diff else src_main.size()):
		if is_diff:
			var dp: Dictionary = (p_pts[i] as Dictionary) if i < p_pts.size() else {}
			var dpl: Dictionary = (pl_pts[i] as Dictionary) if i < pl_pts.size() else {}
			var d_num: int = int(dp.get("day", dpl.get("day", i)))
			chart_points.append({
				"day": maxi(0, d_num - 1),
				"market_price_raw": int(dp.get("price_raw", -1)),
				"owner_price_raw": int(dpl.get("price_raw", -1)),
			})
		else:
			var d_one: Dictionary = src_main[i] as Dictionary
			chart_points.append({
				"day": maxi(0, int(d_one.get("day", i)) - 1),
				"market_price_raw": int(d_one.get("price_raw", -1)),
				"owner_price_raw": -1,
			})
	var ser_ref: BrokerMacroStats.GoodRingSeries = bms.query_ring_series(
		BrokerMacroStats.PLAYER_BOOK_ID if use_player else p_book_id,
		eff_gid
	)
	var recorded_days: int = ser_ref.recorded_days if ser_ref != null else chart_points.size()

	return {
		"scope_id": scope_id,
		"period_id": eff_period,
		"city_id": eff_cid,
		"selected_good_id": eff_gid,
		"coverage_text": cov_text,
		"hint_text": hint_text,
		"port_known_ports": int(p_cov["known_ports"]),
		"player_known_ports": int(pl_cov["known_ports"]),
		"player_live_ports": int(pl_cov["live_ports"]),
		"player_visited_ports": int(pl_cov["mailbag_ports"]),
		"total_ports": total_ports,
		"active_goods": goods_list,
		"summary_card": summary_card,
		"port_rows": port_rows,
		"reconcile_footer": reconcile_footer,
		"reconcile_sum_prod_raw": int(primary_det["sum_daily_prod_raw"]),
		"reconcile_sum_cons_raw": int(primary_det["sum_daily_cons_raw"]),
		"reconcile_avg_price_raw": cur_avg_raw,
		"reconcile_known_ports": known_cnt,
		"chart_points": chart_points,
		"chart_recorded_days": recorded_days,
		"chart_base_price_raw": base_px_raw,
		"chart_is_dual": is_diff,
		"money_scale": money_scale(),
		"rows": port_rows,
	}


func build_broker_guild_v2_prices_by_good(good_id: String, observer_port_id: String) -> Array:
	if _world == null:
		return []
	var cur_tick: int = _world.current_tick()
	var tpd: int = maxi(1, ticks_per_day())
	var q_scale: int = maxi(1, qty_scale())
	var m_scale_bf: Array = BigFrac.from_int(money_scale())
	var out: Array = []

	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		var intel: Dictionary = _get_best_broker_intel_snapshot(cid, observer_port_id)
		var is_live: bool = bool(intel.get("is_live", false))
		var is_baseline: bool = bool(intel.get("is_baseline", false))
		var age_days: int = int(intel.get("age_days", 0))
		var src_lbl: String = String(intel.get("source_label", "市舶舊錄"))
		var fresh_txt: String = String(intel.get("freshness_text", _format_snapshot_freshness_label(is_live, 0, cur_tick, tpd)))
		var depth_zh: String = "深水" if city_harbor_depth(cid) == "deep" else "淺水"
		var is_spec: bool = sim.market().is_specialty(good_id)

		var known: bool = false
		var spot_bf: Array = []
		var stock_raw: int = 0
		var dem_bf: Array = BigFrac.zero()
		if is_live:
			known = true
			spot_bf = BigFrac.from_int_frac(sim.market().current_price(good_id))
			stock_raw = sim.market().max_buyable_quantity(good_id)
			var dc_v: Variant = sim.market().daily_consumption.get(good_id, null)
			if dc_v is PackedInt64Array:
				dem_bf = BigFrac.from_int_frac(dc_v as PackedInt64Array)
		else:
			var chosen_snap: TraderIntel.CityMarketIntel = intel.get("snap", null) as TraderIntel.CityMarketIntel
			if chosen_snap != null:
				known = true
				is_spec = chosen_snap.is_specialty(good_id)
				spot_bf = chosen_snap.current_price_big(good_id)
				stock_raw = chosen_snap.stock_of(good_id)
				dem_bf = chosen_snap.true_consumption_of(good_id)

		var px_raw: int = -1
		var px_txt: String = "暫無報價"
		var stk_txt: String = "暫無報價"
		if known and not spot_bf.is_empty():
			px_raw = BigFrac.round_half_to_even_int(BigFrac.mul(spot_bf, m_scale_bf))
			px_txt = "%s 兩" % format_money_raw(px_raw, HUD_SILVER_DECIMALS)
			stk_txt = "%d 件" % (stock_raw / q_scale)
		var dem_info: Dictionary = _classify_demand_metrics(dem_bf, q_scale)

		out.append({
			"city_id": cid,
			"name_zh": node_name_zh(cid),
			"depth_label": depth_zh,
			"is_specialty": is_spec,
			"known": known,
			"is_known": known,
			"is_live": is_live,
			"is_baseline": is_baseline,
			"source_label": src_lbl,
			"price_raw": px_raw,
			"price_text": px_txt,
			"stock_text": stk_txt,
			"age_days": age_days,
			"freshness_text": fresh_txt,
			"freshness_color": _freshness_color(is_live, age_days) if known else G9C_INK_SUB,
			"est_daily_demand_raw": int(dem_info["est_daily_demand_raw"]),
			"est_daily_demand_units": int(dem_info["est_daily_demand_units"]),
			"has_real_demand": bool(dem_info["has_real_demand"]),
			"demand_status_zh": String(dem_info["demand_status_zh"]),
		})

	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ak: bool = bool(a["known"])
		var bk: bool = bool(b["known"])
		if ak != bk:
			return ak
		if ak and int(a["price_raw"]) != int(b["price_raw"]):
			return int(a["price_raw"]) < int(b["price_raw"])
		return String(a["city_id"]) < String(b["city_id"]))
	return out


func build_broker_guild_v2_port_detail(city_id: String, observer_port_id: String) -> Dictionary:
	if _world == null:
		return {}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {}
	var specs: Array = city_specialty_goods_summary(city_id)
	var spec_names: PackedStringArray = PackedStringArray()
	var spec_set: Dictionary = {}
	for sg_v in specs:
		var sg: Dictionary = sg_v as Dictionary
		spec_set[String(sg["good_id"])] = true
		spec_names.append(String(sg["name_zh"]))
	var base_tax_txt: String = city_trade_tax_text(city_id)
	var eff_tax_txt: String = city_effective_trade_tax_text(city_id)
	var depth_zh: String = "深水良港" if city_harbor_depth(city_id) == "deep" else "淺水泊港"

	var intel: Dictionary = _get_best_broker_intel_snapshot(city_id, observer_port_id)
	var is_live: bool = bool(intel.get("is_live", false))
	var chosen_snap: TraderIntel.CityMarketIntel = intel.get("snap", null) as TraderIntel.CityMarketIntel
	var known: bool = is_live or (chosen_snap != null)
	var src_lbl: String = String(intel.get("source_label", "市舶舊錄"))
	if is_live:
		src_lbl = "即時市況"
	var age_days: int = int(intel.get("age_days", 0))
	var fresh_hdr: String = String(intel.get("freshness_text", "市舶舊錄"))
	var demo: Dictionary = build_port_demographics_snapshot(city_id, observer_port_id)

	var m_scale_bf: Array = BigFrac.from_int(money_scale())
	var q_scale: int = maxi(1, qty_scale())
	var rows: Array = []
	for g_v in _active_goods_list:
		var gid: String = String((g_v as Dictionary)["good_id"])
		var base_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(good_base_price_bf(gid), m_scale_bf))
		var is_spec: bool = spec_set.has(gid)
		var px_txt: String = "暫無報價"
		var stk_txt: String = "暫無報價"
		var fresh_txt: String = fresh_hdr
		if is_live:
			var l_px: Array = BigFrac.from_int_frac(sim.market().current_price(gid))
			var l_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(l_px, m_scale_bf))
			px_txt = "%s 兩" % format_money_raw(l_raw, HUD_SILVER_DECIMALS)
			stk_txt = "%d 件" % (sim.market().max_buyable_quantity(gid) / q_scale)
			fresh_txt = "即時"
		elif chosen_snap != null:
			var s_px: Array = chosen_snap.current_price_big(gid)
			var s_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(s_px, m_scale_bf))
			px_txt = "%s 兩" % format_money_raw(s_raw, HUD_SILVER_DECIMALS)
			stk_txt = "%d 件" % (chosen_snap.stock_of(gid) / q_scale)
			fresh_txt = fresh_hdr
		rows.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
			"is_specialty": is_spec,
			"base_price_text": "%s 兩" % format_money_raw(base_raw, HUD_SILVER_DECIMALS),
			"price_text": px_txt,
			"stock_text": stk_txt,
			"freshness_text": fresh_txt,
			"freshness_color": _freshness_color(is_live, age_days) if known else G9C_INK_SUB,
		})

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"polity_circle_text": "%s · %s" % [city_local_polity_label(city_id), city_trade_circle_name_zh(city_id)],
		"depth_text": depth_zh,
		"tax_text": "%s（本號實質 %s）" % [base_tax_txt, eff_tax_txt],
		"tax_rate_bps": _snapshot_effective_trade_tax_bps(city_id, observer_port_id),
		"specialties_text": "、".join(spec_names) if not spec_names.is_empty() else "—",
		"pop_total": int(demo["pop_total"]),
		"pop_poor": int(demo["pop_poor"]),
		"pop_middle": int(demo["pop_middle"]),
		"pop_elite": int(demo["pop_elite"]),
		"pop_rich": int(demo["pop_rich"]),
		"pop_rich_only": int(demo["pop_rich_only"]),
		"pop_poor_pct": int(demo["pop_poor_pct"]),
		"pop_middle_pct": int(demo["pop_middle_pct"]),
		"pop_mid_pct": int(demo["pop_mid_pct"]),
		"pop_rich_pct": int(demo["pop_rich_pct"]),
		"pop_rich_only_pct": int(demo["pop_rich_only_pct"]),
		"pop_elite_pct": int(demo["pop_elite_pct"]),
		"pop_breakdown_short_zh": String(demo["pop_breakdown_short_zh"]),
		"known": known,
		"is_known": known,
		"is_live": is_live,
		"is_baseline": bool(intel.get("is_baseline", false)),
		"freshness_text": fresh_hdr,
		"source_label": src_lbl,
		"rows": rows,
	}


func _broker_eta_daily_speed_bf(origin_port_id: String, tpd: int) -> Array:
	if _world != null:
		var chosen: Fleet.FleetInstance = null
		for fl_v in _world.fleet_registry().list_fleets():
			var fl: Fleet.FleetInstance = fl_v
			if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) != _player_type_str():
				continue
			if String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS]) != _player_id:
				continue
			if fl.current_port_id != null and String(fl.current_port_id) == origin_port_id:
				chosen = fl
				break
			if chosen == null:
				chosen = fl
		if chosen != null:
			var eff_spd_if: PackedInt64Array = chosen.effective_speed_cells_per_tick()
			if eff_spd_if[0] > 0:
				return BigFrac.mul(BigFrac.from_int_frac(eff_spd_if), BigFrac.from_int(maxi(1, tpd)))
	var rules: Dictionary = _world.player_industry_rules() if _world != null else {}
	var bg_cfg: Dictionary = rules.get("broker_guild", {}) as Dictionary
	var fb_grids: int = maxi(1, int(bg_cfg.get("fallback_daily_speed_grids", 12)))
	return BigFrac.from_int(fb_grids)


func build_broker_guild_v2_buy_orders(origin_port_id: String, good_filter: String = "") -> Array:
	if _world == null:
		return []
	var origin: String = origin_port_id if not origin_port_id.is_empty() else player_home_port_id()
	var origin_sim: SingleCitySimulation = _world.get_city(origin)
	var m_scale_bf: Array = BigFrac.from_int(money_scale())
	var q_scale: int = maxi(1, qty_scale())
	var tpd: int = maxi(1, ticks_per_day())
	var cur_tick: int = _world.current_tick()
	var pg: RefCounted = _world.polity_governance() if is_polity_governance_active() else null
	var sc: SeaChart = _world.sea_chart()
	var bi_v: Variant = _built.get("broker_intel", null)
	var owner_snaps: Dictionary = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref) if bi_v is BrokerIntel else {}
	var out: Array = []

	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = _world.get_city(cid)
		if sim == null:
			continue
		var is_live: bool = has_live_port_access(cid)
		var tier_here: int = int(pg.call("standing_tier_for_city", _player_account_ref, cid)) if pg != null else 0
		var o_snap: TraderIntel.CityMarketIntel = owner_snaps.get(cid, null) as TraderIntel.CityMarketIntel
		var has_snap: bool = (o_snap != null and o_snap.observed_tick >= 0)
		var age_days: int = 0 if is_live else (maxi(0, cur_tick - o_snap.observed_tick) / tpd if has_snap else -1)
		if not is_live and not has_snap and tier_here < 1:
			continue

		var mkt: Market = sim.market()
		var bo_book: BuyOrders = sim.buy_order_book()
		if bo_book == null or bo_book.is_empty():
			continue
		var voyage_days: int = 0
		if cid != origin and sc != null:
			var dist_r: Dictionary = sc.shortest_route(origin, cid)
			if bool(dist_r.get("ok", false)):
				var rt_d: Dictionary = dist_r["route"] as Dictionary
				var dist_bf: Array = BigFrac.from_int_frac(rt_d["total"] as PackedInt64Array)
				var spd_day_bf: Array = _broker_eta_daily_speed_bf(origin, tpd)
				if BigFrac.sign_of(spd_day_bf) > 0:
					voyage_days = maxi(1, BigFrac.ceil_int(BigFrac.div(dist_bf, spd_day_bf)))
				else:
					voyage_days = 1
		for o_v in bo_book.list_active_orders():
			var ord: Dictionary = o_v as Dictionary
			var purpose: String = String(ord.get("purpose", ""))
			if not is_live and not has_snap and purpose != BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT:
				continue
			var rem_raw: int = int(ord.get("remaining_qty_raw", 0))
			if rem_raw <= 0:
				continue
			var gid: String = String(ord.get("good_id", ""))
			if not good_filter.is_empty() and gid != good_filter:
				continue
			var eff_bf: Array = BuyOrders.effective_buy_order_unit_price(ord, mkt)
			if eff_bf.is_empty():
				eff_bf = BigFrac.from_int_frac(mkt.current_price(gid))
			var eff_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(eff_bf, m_scale_bf))
			var margin_raw: int = 0
			if origin_sim != null:
				var o_px_bf: Array = BigFrac.from_int_frac(origin_sim.market().current_price(gid))
				var o_tax_bf: Array = BigFrac.from_int_frac(origin_sim.market().effective_trade_tax_rate(_player_account_ref))
				var buy_taxed_bf: Array = BigFrac.mul(o_px_bf, BigFrac.add(BigFrac.one(), o_tax_bf))
				var buy_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(buy_taxed_bf, m_scale_bf))
				margin_raw = eff_raw - buy_raw
			var kind_zh: String = "城建"
			if purpose == BuyOrders.PURPOSE_SHIPBUILDING:
				kind_zh = "造船"
			elif purpose == BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT:
				kind_zh = "官辦"
			var fresh_txt: String = "即時" if is_live else ("官府通報" if not has_snap else ("%d 日前" % age_days))
			out.append({
				"order_id": String(ord.get("order_id", "")),
				"city_id": cid,
				"city_name_zh": node_name_zh(cid),
				"good_id": gid,
				"good_label": "%s（%d）" % [good_name_zh(gid), rem_raw / q_scale],
				"kind_label": kind_zh,
				"unit_price_raw": eff_raw,
				"unit_price_text": "%s 兩" % format_money_raw(eff_raw, HUD_SILVER_DECIMALS),
				"margin_raw": margin_raw,
				"margin_text": "%s%s 兩" % ["+" if margin_raw >= 0 else "", format_money_raw(margin_raw, HUD_SILVER_DECIMALS)],
				"voyage_days": voyage_days,
				"voyage_text": "本港" if cid == origin else ("%d 日" % voyage_days),
				"freshness_text": fresh_txt,
				"freshness_color": _freshness_color(is_live, maxi(0, age_days)),
			})

	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(b["margin_raw"]) != int(a["margin_raw"]):
			return int(b["margin_raw"]) > int(a["margin_raw"])
		return int(b["unit_price_raw"]) > int(a["unit_price_raw"]))
	return out


func build_broker_guild_chokepoint_rumors(observer_port_id: String) -> Array:
	if _world == null:
		return []
	var sc: SeaChart = _world.sea_chart()
	var tv: RefCounted = _world.tavern_manager()
	var nc: NavalCombatMod = _world.naval_combat()
	var cur_tick: int = _world.current_tick()
	var tpd: int = maxi(1, ticks_per_day())

	# 1. 收集我方駐船／已設棧港口 2 跳酒館傳聞（嚴格禁止偷讀 PirateDirector 未探明全圖座標）
	var rumor_by_cp: Dictionary = {}
	var live_ports: Dictionary = _player_docked_port_set()
	for cid_v in all_city_ids_sorted():
		var cid: String = String(cid_v)
		if _world.get_player_warehouse(cid, _player_id) != null:
			live_ports[cid] = true
	if not observer_port_id.is_empty():
		live_ports[observer_port_id] = true

	if tv != null and bool(tv.call("enabled")):
		for pid_v in live_ports:
			var r_list: Array = tv.call("pirate_rumors_for_port", _world, String(pid_v)) as Array
			for r_v in r_list:
				var r: Dictionary = r_v as Dictionary
				var cp_id: String = String(r.get("chokepoint_id", ""))
				if cp_id.is_empty():
					continue
				if not rumor_by_cp.has(cp_id):
					rumor_by_cp[cp_id] = {
						"state": "rumor",
						"text": "鄰近風聞：海寇出沒（%s）" % String(r.get("name_zh_tw", "海寇")),
						"color": G9C_INK_NEG,
					}

	# 2. 整合我方親眼交戰與歷史戰報目擊紀錄
	if nc != null:
		for rep_v in nc.battle_reports():
			var rep: Dictionary = rep_v as Dictionary
			var loc_id: String = String(rep.get("location_node_id", rep.get("chokepoint_id", "")))
			if loc_id.is_empty() or not _node_meta_by_id.has(loc_id):
				continue
			var end_tick: int = int(rep.get("ended_tick", cur_tick))
			var age_d: int = maxi(0, cur_tick - end_tick) / tpd
			var age_s: String = "今日" if age_d == 0 else ("%d 日前" % age_d)
			rumor_by_cp[loc_id] = {
				"state": "sighted",
				"text": "曾有交戰：%s（%s）" % [String(rep.get("enemy_name_zh", "海寇")), age_s],
				"color": G9C_INK_POS if bool(rep.get("player_won", false)) else G9C_INK_NEG,
			}

	var cp_ids: Array = []
	for nid_v in _node_meta_by_id:
		var nd: Dictionary = _node_meta_by_id[nid_v] as Dictionary
		if String(nd.get("node_type", "port")) != "port":
			cp_ids.append(String(nid_v))
	cp_ids.sort()

	var out: Array = []
	for cp_id_v in cp_ids:
		var cp_id: String = String(cp_id_v)
		var nbr_names: PackedStringArray = PackedStringArray()
		if sc != null:
			for ln_v in sc.neighbors(cp_id):
				var to_id: String = String((ln_v as Dictionary).get("to", ""))
				nbr_names.append(node_name_zh(to_id))
		var status_txt: String = "未有風聞"
		var status_col: Color = G9C_INK_SUB
		if rumor_by_cp.has(cp_id):
			var rm: Dictionary = rumor_by_cp[cp_id] as Dictionary
			status_txt = String(rm["text"])
			status_col = rm["color"] as Color
		out.append({
			"node_id": cp_id,
			"name_zh": node_name_zh(cp_id),
			"neighbors_text": "、".join(nbr_names) if not nbr_names.is_empty() else "外洋航線",
			"status_text": status_txt,
			"status_color": status_col,
			"has_intel": rumor_by_cp.has(cp_id),
		})
	return out


func build_broker_guild_trade_circles() -> Array:
	if _world == null:
		return []
	var pg: RefCounted = _world.polity_governance() if is_polity_governance_active() else null
	var circle_order: Array[String] = [
		"circle_ming",
		"circle_japan",
		"circle_east_sea",
		"circle_nanyang",
		"circle_western",
	]
	var thresh: Dictionary = {"0": 0, "1": 50, "2": 350, "3": 1200}
	if pg != null:
		var cfg: Dictionary = pg.call("config") as Dictionary
		if cfg.has("tier_thresholds_points"):
			thresh = cfg["tier_thresholds_points"] as Dictionary

	var out: Array = []
	for cid_c in circle_order:
		var members: Array = []
		var wh_count: int = 0
		var first_city: String = ""
		for p_v in all_city_ids_sorted():
			var pid: String = String(p_v)
			if city_trade_circle_id(pid) != cid_c:
				continue
			if first_city.is_empty():
				first_city = pid
			var has_wh: bool = (_world.get_player_warehouse(pid, _player_id) != null)
			if has_wh:
				wh_count += 1
			var is_live: bool = has_live_port_access(pid)
			var head_txt: String = "待親訪確認"
			if is_live:
				var sim: SingleCitySimulation = _world.get_city(pid)
				var holder: Variant = pg.call("governor_of_city", pid) if pg != null else (sim.governor_account() if sim != null else null)
				if holder == null:
					head_txt = "官府直轄"
				elif holder is Array:
					var ha: Array = holder as Array
					if ha.size() >= 2 and String(ha[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and String(ha[1]) == _player_id:
						head_txt = "本號執政"
					else:
						var disp: String = _municipal_account_display_name(holder)
						head_txt = disp if not disp.is_empty() else "官府直轄"
				else:
					head_txt = "官府直轄"
			members.append({
				"city_id": pid,
				"name_zh": node_name_zh(pid),
				"head_text": head_txt,
				"is_live": is_live,
			})

		var tier: int = int(pg.call("standing_tier", _player_account_ref, cid_c)) if pg != null else 0
		var pts: int = int(pg.call("standing_points", _player_account_ref, cid_c)) if pg != null else 0
		var next_t: int = mini(3, tier + 1)
		var next_pts: int = int(thresh.get(next_t, thresh.get(str(next_t), 1200)))
		var cur_floor: int = int(thresh.get(tier, thresh.get(str(tier), 0)))
		var pct: int = 100 if tier >= 3 else clampi(((pts - cur_floor) * 100) / maxi(1, next_pts - cur_floor), 0, 100)
		var is_max_t: bool = (tier >= 3)
		var tax_mult_txt: String = "1.00 倍"
		var tax_disc_zh: String = "原稅"
		if pg != null and not first_city.is_empty():
			var tm_bf: Array = pg.call("tax_multiplier", first_city, _player_account_ref) as Array
			tax_mult_txt = "%s 倍" % format_frac_decimal(tm_bf, 2)
			var mult_pct: int = BigFrac.floor_int(BigFrac.mul(tm_bf, BigFrac.from_int(100)))
			if mult_pct <= 10:
				tax_disc_zh = "一折"
			elif mult_pct <= 30:
				tax_disc_zh = "三折"
			elif mult_pct <= 50:
				tax_disc_zh = "五折"
			elif mult_pct <= 80:
				tax_disc_zh = "八折"
		var min_wh_t: int = int((pg.call("config") as Dictionary).get("min_tier_for_warehouse", 1)) if pg != null else 1
		var min_prop_t: int = int((pg.call("config") as Dictionary).get("min_tier_for_property", 2)) if pg != null else 2
		var min_gov_t: int = int((pg.call("config") as Dictionary).get("min_tier_for_governor", 3)) if pg != null else 3
		var priv_parts: PackedStringArray = PackedStringArray()
		if tier >= min_wh_t:
			priv_parts.append("可設商棧")
		if tier >= min_prop_t:
			priv_parts.append("可置產與造艦")
		if tier >= min_gov_t:
			priv_parts.append("可競特許商首")
		var priv_txt: String = "、".join(priv_parts) if not priv_parts.is_empty() else "基礎通商"
		var next_thr_txt: String = ("現有 %s 點　已臻頂階" % format_int_comma(pts)) if is_max_t else ("現有 %s 點　晉階 %s 點" % [format_int_comma(pts), format_int_comma(next_pts)])
		out.append({
			"circle_id": cid_c,
			"name_zh": String(TRADE_CIRCLE_NAMES_ZH.get(cid_c, cid_c)),
			"tier": tier,
			"tier_name_zh": G9C_REPUTATION_TIERS_ZH[clampi(tier, 0, G9C_REPUTATION_TIERS_ZH.size() - 1)],
			"points": pts,
			"next_points": next_pts,
			"is_max_tier": is_max_t,
			"progress_pct": pct,
			"tax_multiplier_text": tax_mult_txt,
			"tax_discount_zh": tax_disc_zh,
			"privileges_text": priv_txt,
			"next_threshold_text": next_thr_txt,
			"warehouse_count": wh_count,
			"warehouse_count_text": "已設棧（%d）" % wh_count,
			"port_count_text": "轄港（%d）" % members.size(),
			"members": members,
		})
	return out


func build_trade_circle_rules_summary() -> Dictionary:
	var cfg: Dictionary = {}
	var pg: RefCounted = _world.polity_governance() if (_world != null and is_polity_governance_active()) else null
	if pg != null:
		cfg = pg.call("config") as Dictionary
	var thresh: Dictionary = cfg.get("tier_thresholds_points", {"0": 0, "1": 50, "2": 350, "3": 1200}) as Dictionary
	var t0_pts: int = int(thresh.get(0, thresh.get("0", 0)))
	var t1_pts: int = int(thresh.get(1, thresh.get("1", 50)))
	var t2_pts: int = int(thresh.get(2, thresh.get("2", 350)))
	var t3_pts: int = int(thresh.get(3, thresh.get("3", 1200)))
	var div_bf: Array = cfg.get("standing_points_divisor_taels", []) as Array
	if div_bf.is_empty() and pg != null:
		div_bf = BigFrac.make_ints(int(pg.call("divisor_raw")), maxi(1, money_scale()))
	var div_txt: String = _format_trimmed_big_frac(div_bf, 2) if not div_bf.is_empty() else "300"
	var cw_cfg: Dictionary = cfg.get("contribution_weights", {}) as Dictionary
	var w_cs_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_city_or_ship", null), "1.5")
	var w_or_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_routine", null), "2")
	var w_oe_txt: String = _format_standing_weight_text(cw_cfg.get("buy_order_official_emergency", null), "4")
	var min_wh: int = int(cfg.get("min_tier_for_warehouse", 1))
	var min_prop: int = int(cfg.get("min_tier_for_property", 2))
	var min_gov: int = int(cfg.get("min_tier_for_governor", 3))
	var tip_lines: PackedStringArray = PackedStringArray()
	tip_lines.append("基礎換算：每繳交貿易港稅滿 %s 兩，積 1 點所屬商圈聲望" % div_txt)
	tip_lines.append("急單加成：城建與船塢急單 %s 倍、官府常規採辦 %s 倍、官府救荒急單 %s 倍" % [w_cs_txt, w_or_txt, w_oe_txt])
	tip_lines.append("晉階門檻：一階 %s 點　二階 %s 點　三階 %s 點" % [format_int_comma(t1_pts), format_int_comma(t2_pts), format_int_comma(t3_pts)])
	tip_lines.append("特權解鎖：%s階可設商棧　%s階可購地建業、產權收購與訂造戰艦　%s階可競逐特許商首" % [
		_int_tier_to_zh(min_wh),
		_int_tier_to_zh(min_prop),
		_int_tier_to_zh(min_gov),
	])
	return {
		"divisor_taels_text": div_txt,
		"w_city_ship_text": w_cs_txt,
		"w_official_routine_text": w_or_txt,
		"w_official_emergency_text": w_oe_txt,
		"tier_thresholds_points": {"0": t0_pts, "1": t1_pts, "2": t2_pts, "3": t3_pts},
		"min_tier_for_warehouse": min_wh,
		"min_tier_for_property": min_prop,
		"min_tier_for_governor": min_gov,
		"full_tooltip": "\n".join(tip_lines),
	}


# ================================================================ G17A 實體棋盤與三階段築城 UI 查詢門面

func city_wall_stage(city_id: String) -> int:
	if _world == null or city_id.is_empty():
		return 0
	return _world.city_wall_stage_of(city_id)


const CITY_GRID_ERROR_ZH: Dictionary = {
	"out_of_bounds": "超出城區範圍",
	"water": "水域禁建",
	"quay": "泊岸碼頭區",
	"plaza_reserved": "官街廣場保留",
	"wall_corridor": "城垣預留走廊",
	"road": "已有道路",
	"occupied": "已有建築",
	"workshop_zone_policy_denied": "工坊區限",
	"not_specialty": "本港不產此料",
	"already_exists": "本港已設商棧",
	"no_warehouse": "須先於本港設商棧",
	"insufficient_funds": "庫銀不足",
	"standing_locked": "商望未達門檻",
	"fog_locked": "無駐船或商棧",
	"missing_city_grid": "此港棋盤未就緒",
	"world_not_ready": "世界尚未初始化",
}


func city_wall_stage_label_zh(wall_stage: int) -> String:
	if wall_stage >= 2:
		return "雙重城垣"
	if wall_stage == 1:
		return "單重內城"
	return "無牆聚落"


func city_zone_label_zh(zone: String) -> String:
	if zone == "zone_a":
		return "內城"
	if zone == "zone_b":
		return "外城"
	return "鄉郊"


func city_grid_error_zh(err_code: String) -> String:
	return String(CITY_GRID_ERROR_ZH.get(err_code, err_code))


func city_workshop_policy_label_zh(city_id: String) -> String:
	if _world == null or city_id.is_empty():
		return "工坊：城內外皆可"
	var g = _world.city_grid_of(city_id)
	if g == null:
		return "工坊：城內外皆可"
	var pol: String = String(g.rules.get("workshop_zone_policy", "all_zones"))
	if pol == "split_by_industry":
		return "工坊：輕工入城、重工郊外"
	if pol == "outside_walls_only":
		return "工坊：限城外興建"
	return "工坊：城內外皆可"


func active_wall_project_for_city(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var pp = _world.port_project_manager()
	if pp == null:
		return {}
	var plist: Array = pp.list_projects(city_id, null)
	for p_v in plist:
		var p: Dictionary = p_v
		var pt: String = String(p.get("project_type", ""))
		if pt != "wall_to_inner" and pt != "wall_to_outer":
			continue
		var st: String = String(p.get("status", ""))
		if st == "GATHERING_MATERIALS" or st == "BUILDING":
			return p.duplicate(true)
	return {}


## G23：將進行中城牆工程換算為純整數千分比進度（0..1000），供城景表現層逐段顯示已完工城牆＋竹棚架前鋒。
## 備料階段佔 0..350‰（依實際運抵建材佔比）；施工階段佔 350..999‰（依已施工天數佔比）。
## 純唯讀視覺換算，絕不改動核心城防數值與生效時機。
static func compute_wall_project_progress_permille(proj: Dictionary) -> int:
	if proj.is_empty():
		return 0
	var st: String = String(proj.get("status", ""))
	if st == "COMPLETED":
		return 1000
	var gather_cap: int = 350
	var build_span: int = 650
	if st == "GATHERING_MATERIALS":
		var req_map: Dictionary = proj.get("required_raw", {}) as Dictionary
		var rec_map: Dictionary = proj.get("received_raw", {}) as Dictionary
		var tot_req: int = 0
		var tot_rec: int = 0
		for gk_v in req_map.keys():
			var req_v: int = maxi(0, int(req_map[gk_v]))
			tot_req += req_v
			tot_rec += clampi(int(rec_map.get(gk_v, 0)), 0, req_v)
		if tot_req <= 0:
			return 0
		return clampi((tot_rec * gather_cap) / tot_req, 0, gather_cap)
	if st == "BUILDING":
		var b_days: int = maxi(1, int(proj.get("build_days", 1)))
		var rem_days: int = clampi(int(proj.get("remaining_build_days", b_days)), 0, b_days)
		var elapsed: int = b_days - rem_days
		return clampi(gather_cap + (elapsed * build_span) / b_days, gather_cap, 999)
	return 0


func city_grid_snapshot(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	_world.sync_city_grid_from_sim(city_id)
	var g = _world.city_grid_of(city_id)
	if g == null:
		return {}
	var is_live: bool = (not docked_player_fleets_at(city_id).is_empty()) or _world.has_player_warehouse(city_id, _player_id)
	var active_wall: Dictionary = active_wall_project_for_city(city_id)
	var wall_progress_permille: int = compute_wall_project_progress_permille(active_wall)
	var pwh_owner_tag: String = "pwh_%s_%s" % [city_id, _player_id]
	var b_list: Array = []
	var bkeys: Array = g.buildings.keys()
	bkeys.sort()
	for bk_v in bkeys:
		var b: Dictionary = (g.buildings[bk_v] as Dictionary).duplicate(true)
		var oid: String = String(b.get("owner_id", "city"))
		var is_mine: bool = (oid == _player_id) or (oid == pwh_owner_tag)
		# 三級戰爭迷霧：無駐船／無商棧之外港僅保留公開外觀與歸屬類別，不外露內部工地細節與私密代號
		if not is_live and not is_mine:
			b["owner_label_zh"] = "地方坊肆"
			b["fog_masked"] = true
		else:
			if is_mine:
				b["owner_label_zh"] = "本號產業"
			elif oid == "city":
				b["owner_label_zh"] = "官府公署"
			elif _trader_archetypes_by_id.has(oid):
				b["owner_label_zh"] = trader_short_name(oid)
			else:
				b["owner_label_zh"] = "地方坊肆"
			b["fog_masked"] = false
		b_list.append(b)
	var r_list: Array = []
	var rkeys: Array = g.roads.keys()
	rkeys.sort()
	for rk_v in rkeys:
		var rk: int = int(rk_v)
		r_list.append({
			"gx": rk & 0xFFFF,
			"gy": rk >> 16,
			"style": String(g.roads[rk]),
		})
	return {
		"city_id": city_id,
		"template": g.template,
		"wall_stage": g.wall_stage,
		"wall_stage_label_zh": city_wall_stage_label_zh(g.wall_stage),
		"wall_progress_permille": wall_progress_permille,
		"workshop_policy": String(g.rules.get("workshop_zone_policy", "all_zones")),
		"workshop_policy_label_zh": city_workshop_policy_label_zh(city_id),
		"is_live": is_live,
		"active_wall_project": active_wall,
		"buildings": b_list,
		"roads": r_list,
		"walled_fill_pct": g.walled_buildable_fill_pct(),
	}


func _preview_asset_key_for(g, kind: String, good_id: String, location_score: int) -> String:
	if kind == "warehouse":
		return "City_Ming_Core_Warehouse_2x2"
	if kind == "workshop":
		var tpl_assets: Dictionary = (g.template.get("workshop_asset_by_good", {}) as Dictionary) if g != null else {}
		var w_key: String = String(tpl_assets.get(good_id, ""))
		return w_key if not w_key.is_empty() else "City_Ming_Core_Construct_Med_2x2"
	if location_score >= 100:
		return "City_Ming_Res_Inner_v1_2x2"
	if location_score >= 60:
		return "City_Ming_Res_Outer_v1_2x2"
	return "City_Ming_Res_Suburb_v1_2x2"


func _format_material_rows_for_preview(mat_raw_map: Dictionary) -> Array:
	var out: Array = []
	var keys: Array = mat_raw_map.keys()
	keys.sort()
	for gid_v in keys:
		var gid: String = String(gid_v)
		var q_raw: int = int(mat_raw_map[gid_v])
		if q_raw <= 0:
			continue
		out.append({
			"good_id": gid,
			"name_zh": good_name_zh(gid),
			"required_raw": q_raw,
			"qty_text": format_qty_raw(q_raw, 0),
		})
	return out


func city_build_catalog_for_port(city_id: String) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {}
	var g = _world.city_grid_of(city_id)
	var tpl_assets: Dictionary = (g.template.get("workshop_asset_by_good", {}) as Dictionary) if g != null else {}
	var light_goods: Dictionary = (g.template.get("light_industry_goods", {}) as Dictionary) if g != null else {}
	var wh_q: Dictionary = _world.quote_establish_player_warehouse(player_account_ref(), city_id)
	var has_wh: bool = bool(wh_q.get("already_exists", false)) or (_world.get_player_warehouse(city_id, _player_id) != null)
	var wh_fee_raw: int = int(wh_q.get("establish_fee_raw", 0))
	var wh_can: bool = (not has_wh) and bool(wh_q.get("can_establish", false))
	var wh_reason: String = String(wh_q.get("reason", ""))
	if has_wh:
		wh_reason = "已設棧，點擊定位"
	else:
		var wh_gate: Dictionary = _check_city_building_placement_gate(city_id, "warehouse", "")
		if not bool(wh_gate.get("ok", false)):
			wh_can = false
			wh_reason = String(wh_gate.get("message", wh_reason))

	var h_q: Dictionary = _world.quote_player_housing_construction(player_account_ref(), city_id)
	var h_fee_raw: int = int(h_q.get("cash_cost_raw", 0))
	var h_mats: Array = _format_material_rows_for_preview(h_q.get("required_materials_raw", {}) as Dictionary)

	var ws_list_r: Dictionary = _world.list_player_buildable_workshops(player_account_ref(), city_id)
	var ws_items: Array = []
	for o_v in (ws_list_r.get("options", []) as Array):
		var o: Dictionary = o_v
		var gid: String = String(o.get("output_good_id", ""))
		var fee_raw: int = int(o.get("cash_cost_raw", 0))
		ws_items.append({
			"good_id": gid,
			"name_zh": "%s工坊" % good_name_zh(gid),
			"good_name_zh": good_name_zh(gid),
			"asset_key": String(tpl_assets.get(gid, "City_Ming_Core_Construct_Med_2x2")),
			"tier": int(o.get("tier", 1)),
			"cash_cost_raw": fee_raw,
			"cash_cost_text": "%s 兩" % format_money_raw(fee_raw, HUD_SILVER_DECIMALS),
			"build_days": int(o.get("build_days", 10)),
			"material_rows": _format_material_rows_for_preview(o.get("required_materials_raw", {}) as Dictionary),
			"can_build": bool(o.get("can_build", false)),
			"reason": String(o.get("reason", "")),
			"is_light_industry": light_goods.has(gid),
		})

	return {
		"city_id": city_id,
		"name_zh": node_name_zh(city_id),
		"wall_stage": g.wall_stage if g != null else 0,
		"wall_stage_label_zh": city_wall_stage_label_zh(g.wall_stage if g != null else 0),
		"policy_label_zh": city_workshop_policy_label_zh(city_id),
		"has_warehouse": has_wh,
		"warehouse": {
			"kind": "warehouse",
			"name_zh": "本號商棧",
			"asset_key": "City_Ming_Core_Warehouse_2x2",
			"already_exists": has_wh,
			"cash_cost_raw": wh_fee_raw,
			"cash_cost_text": "%s 兩" % format_money_raw(wh_fee_raw, HUD_SILVER_DECIMALS),
			"can_build": wh_can,
			"reason": wh_reason,
		},
		"housing": {
			"kind": "housing",
			"name_zh": "本號民居",
			"asset_key": _preview_asset_key_for(g, "housing", "", 100),
			"cash_cost_raw": h_fee_raw,
			"cash_cost_text": "%s 兩" % format_money_raw(h_fee_raw, HUD_SILVER_DECIMALS),
			"build_days": int(h_q.get("build_days", 10)),
			"material_rows": h_mats,
			"can_build": bool(h_q.get("can_build", false)),
			"reason": String(h_q.get("reason", "")),
		},
		"workshops": ws_items,
	}


func _check_city_building_placement_gate(city_id: String, kind: String, sub_id: String = "") -> Dictionary:
	if _world == null or city_id.is_empty():
		return {"ok": false, "error": "world_not_ready", "message": city_grid_error_zh("world_not_ready")}
	if not has_live_port_access(city_id):
		return {"ok": false, "error": "fog_locked", "message": "須有本號船隊停泊或已設商棧，方可於本港營建"}
	var cur_cash_raw: int = player_silver_raw()
	if kind == "warehouse":
		var wq: Dictionary = _world.quote_establish_player_warehouse(player_account_ref(), city_id)
		if bool(wq.get("already_exists", false)) or (_world.get_player_warehouse(city_id, _player_id) != null):
			return {"ok": false, "error": "already_exists", "message": city_grid_error_zh("already_exists")}
		if is_polity_governance_active():
			var pg_wh: RefCounted = _world.polity_governance()
			var has_dk: bool = not docked_player_fleets_at(city_id).is_empty()
			var gate_wh: Dictionary = pg_wh.call("can_build_warehouse", city_id, player_account_ref(), has_dk) as Dictionary
			if not bool(gate_wh.get("ok", false)):
				var req_t_wh: int = int((pg_wh.call("config") as Dictionary).get("min_tier_for_warehouse", 1))
				var req_lbl_wh: String = STANDING_TIER_NAMES_ZH[clampi(req_t_wh, 0, STANDING_TIER_NAMES_ZH.size() - 1)]
				var circle_nm_wh: String = city_trade_circle_name_zh(city_id)
				var wh_msg: String = "須於「%s」達%s以上並有船隊停泊，方可設立商棧" % [circle_nm_wh, req_lbl_wh]
				if not has_dk:
					wh_msg = "須有本號船隊停泊本港，方可設立商棧"
				return {
					"ok": false,
					"error": "PolityStandingError",
					"message": wh_msg,
				}
		var wh_fee_raw: int = int(wq.get("establish_fee_raw", 0))
		if wh_fee_raw > 0 and cur_cash_raw < wh_fee_raw:
			return {
				"ok": false,
				"error": "insufficient_funds",
				"message": "庫銀不足，設立本號商棧須規費 %s 兩" % format_money_raw(wh_fee_raw, HUD_SILVER_DECIMALS),
			}
		return {"ok": true, "error": "", "message": ""}
	if kind == "housing" or kind == "workshop":
		if is_polity_governance_active():
			var pg_p: RefCounted = _world.polity_governance()
			var has_wh_p: bool = _world.get_player_warehouse(city_id, _player_id) != null
			var gate_p: Dictionary = pg_p.call("can_build_property", city_id, player_account_ref(), has_wh_p) as Dictionary
			if not bool(gate_p.get("ok", false)):
				var req_t_p: int = int((pg_p.call("config") as Dictionary).get("min_tier_for_property", 2))
				return {
					"ok": false,
					"error": "PolityStandingError",
					"message": "須先於本港設立商棧" if not has_wh_p else ("須於「%s」達%s以上方可興建產業" % [city_trade_circle_name_zh(city_id), STANDING_TIER_NAMES_ZH[clampi(req_t_p, 0, STANDING_TIER_NAMES_ZH.size() - 1)]]),
				}
		if kind == "workshop":
			var sim_w = _world.get_city(city_id)
			var is_spec: bool = sim_w != null and sim_w.specialty_goods().has(sub_id)
			if not is_spec:
				return {"ok": false, "error": "not_specialty", "message": city_grid_error_zh("not_specialty")}
			var wsq_g: Dictionary = _world.quote_player_workshop_construction(player_account_ref(), city_id, sub_id)
			var ws_fee_raw: int = int(wsq_g.get("cash_cost_raw", 0))
			if bool(wsq_g.get("ok", false)) and ws_fee_raw > 0 and cur_cash_raw < ws_fee_raw:
				return {
					"ok": false,
					"error": "insufficient_funds",
					"message": "庫銀不足，興建%s工坊須規費 %s 兩" % [good_name_zh(sub_id), format_money_raw(ws_fee_raw, HUD_SILVER_DECIMALS)],
				}
		else:
			var hq_g: Dictionary = _world.quote_player_housing_construction(player_account_ref(), city_id)
			var h_fee_raw: int = int(hq_g.get("cash_cost_raw", 0))
			if h_fee_raw > 0 and cur_cash_raw < h_fee_raw:
				return {
					"ok": false,
					"error": "insufficient_funds",
					"message": "庫銀不足，興建本號民居須規費 %s 兩" % format_money_raw(h_fee_raw, HUD_SILVER_DECIMALS),
				}
		return {"ok": true, "error": "", "message": ""}
	return {"ok": false, "error": "ValueError", "message": "不支援的營建類別"}


func plan_city_building_placement(
		city_id: String,
		kind: String,
		sub_id: String,
		gx: int,
		gy: int,
		w: int = 2,
		h: int = 2,
		good_id: String = "",
		policy_override: String = "",
		facing: String = "") -> Dictionary:
	if _world == null or city_id.is_empty():
		return {"ok": false, "error": "world_not_ready", "error_zh": city_grid_error_zh("world_not_ready")}
	var eff_good: String = good_id if not good_id.is_empty() else (sub_id if kind == "workshop" else "")
	var plan: Dictionary = _world.plan_city_building_placement(city_id, kind, sub_id, gx, gy, w, h, eff_good, policy_override, facing)
	var g = _world.city_grid_of(city_id)
	var lscore: int = int(plan.get("location_score", 40))
	var zone_s: String = String(plan.get("zone", "zone_c"))
	var err_s: String = String(plan.get("error", ""))
	var err_zh_override: String = ""
	var cash_raw: int = 0
	var mat_rows: Array = []
	var b_name: String = "建築"

	if kind == "warehouse":
		b_name = "本號商棧"
		var wq: Dictionary = _world.quote_establish_player_warehouse(player_account_ref(), city_id)
		cash_raw = int(wq.get("establish_fee_raw", 0))
	elif kind == "housing":
		b_name = "內城大院" if lscore >= 100 else ("外城商宅" if lscore >= 60 else "鄉郊瓦舍")
		var hq: Dictionary = _world.quote_player_housing_construction(player_account_ref(), city_id)
		cash_raw = int(hq.get("cash_cost_raw", 0))
		mat_rows = _format_material_rows_for_preview(hq.get("required_materials_raw", {}) as Dictionary)
	elif kind == "workshop":
		b_name = "%s工坊" % good_name_zh(eff_good)
		var wsq: Dictionary = _world.quote_player_workshop_construction(player_account_ref(), city_id, eff_good)
		if bool(wsq.get("ok", false)):
			cash_raw = int(wsq.get("cash_cost_raw", 0))
			mat_rows = _format_material_rows_for_preview(wsq.get("required_materials_raw", {}) as Dictionary)

	if bool(plan.get("ok", false)):
		var gate: Dictionary = _check_city_building_placement_gate(city_id, kind, eff_good)
		if not bool(gate.get("ok", false)):
			plan["ok"] = false
			err_s = String(gate.get("error", ""))
			err_zh_override = String(gate.get("message", ""))

	var roads_arr: Array = plan.get("auto_road_cells", []) as Array
	plan["error"] = err_s
	plan["error_zh"] = err_zh_override if not err_zh_override.is_empty() else (city_grid_error_zh(err_s) if not err_s.is_empty() else "")
	plan["zone_label_zh"] = city_zone_label_zh(zone_s)
	plan["building_name_zh"] = b_name
	plan["asset_key"] = _preview_asset_key_for(g, kind, eff_good, lscore)
	plan["cash_cost_raw"] = cash_raw
	plan["cash_cost_text"] = "%s 兩" % format_money_raw(cash_raw, HUD_SILVER_DECIMALS)
	plan["material_rows"] = mat_rows
	plan["auto_road_count"] = roads_arr.size()
	return plan


func place_city_building_at(
		city_id: String,
		kind: String,
		sub_id: String,
		gx: int,
		gy: int,
		facing: String = "") -> Dictionary:
	var eff_sub: String = sub_id
	var gate: Dictionary = _check_city_building_placement_gate(city_id, kind, eff_sub)
	if not bool(gate.get("ok", false)):
		return {"ok": false, "error": String(gate.get("error", "")), "message": String(gate.get("message", ""))}
	if kind == "warehouse":
		var res_wh: Dictionary = _world.place_city_building_at(player_account_ref(), city_id, "warehouse", sub_id, gx, gy, facing)
		if not bool(res_wh.get("ok", false)):
			var err_w: String = String(res_wh.get("error", ""))
			res_wh["message"] = String(res_wh.get("message", city_grid_error_zh(err_w)))
			return res_wh
		_refresh_visited_ports()
		refresh_port_tiers()
		var rcnt_wh: int = (res_wh.get("auto_road_cells", []) as Array).size()
		res_wh["message"] = "已於%s落位設立本號商棧（規費 %s 兩，道路免費延伸 %d 格）" % [
			node_name_zh(city_id),
			format_money_raw(int(res_wh.get("establish_fee_raw", 0)), HUD_SILVER_DECIMALS),
			rcnt_wh,
		]
		return res_wh

	if kind == "housing" or kind == "workshop":
		var res_p: Dictionary = _world.place_city_building_at(player_account_ref(), city_id, kind, sub_id, gx, gy, facing)
		if not bool(res_p.get("ok", false)):
			var err_p: String = String(res_p.get("error", ""))
			res_p["message"] = String(res_p.get("message", city_grid_error_zh(err_p)))
			return res_p
		refresh_port_tiers()
		if kind == "workshop":
			_auto_enable_keeper_for_workshop(city_id, sub_id)
		var proj: Dictionary = res_p.get("project", {}) as Dictionary
		var q_p: Dictionary = res_p.get("quote", {}) as Dictionary
		var rcnt_p: int = (res_p.get("auto_road_cells", []) as Array).size()
		var title_p: String = "民居" if kind == "housing" else ("%s工坊" % good_name_zh(sub_id))
		res_p["project_id"] = String(proj.get("project_id", ""))
		res_p["message"] = "已於%s定點立項興建%s（規費 %s 兩，免費延伸 %d 格道路，點擊竹棚可直投建材）" % [
			node_name_zh(city_id),
			title_p,
			format_money_raw(int(q_p.get("cash_cost_raw", 0)), HUD_SILVER_DECIMALS),
			rcnt_p,
		]
		return res_p
	return {"ok": false, "error": "ValueError", "message": "不支援的營建類別"}


func _pick_best_supply_fleet_at(port_id: String, needed_goods: Array, preferred_fleet_id: String = "") -> Fleet.FleetInstance:
	var docked: Array = docked_player_fleets_at(port_id)
	var cur_tick: int = _world.current_tick() if _world != null else 0
	if not preferred_fleet_id.is_empty():
		for fl_v in docked:
			var fl_p: Fleet.FleetInstance = fl_v
			if fl_p.fleet_id == preferred_fleet_id and not fl_p.is_repairing(cur_tick):
				return fl_p
	var first_ok: Fleet.FleetInstance = null
	for fl_v in docked:
		var fl: Fleet.FleetInstance = fl_v
		if fl.is_repairing(cur_tick):
			continue
		if first_ok == null:
			first_ok = fl
		for gid_v in needed_goods:
			if fl.cargo_hold.quantity_of(String(gid_v)) > 0:
				return fl
	return first_ok


func inspect_city_construction_site(port_id: String, site_id: String) -> Dictionary:
	if _world == null or port_id.is_empty() or site_id.is_empty():
		return {"ok": false, "error": "ValueError", "message": "無效工地查詢"}
	var is_live: bool = has_live_port_access(port_id)
	var wh: Warehouse = _world.get_player_warehouse(port_id, _player_id)
	var cur_tick: int = _world.current_tick()

	# 1. 優先比對進行中的城牆築城工地（wall_gate_inner / wall_gate_outer 或 pp_xxxx）
	var aw: Dictionary = active_wall_project_for_city(port_id)
	var wall_match: bool = false
	if not aw.is_empty():
		var aw_pid: String = String(aw.get("project_id", ""))
		var aw_pt: String = String(aw.get("project_type", ""))
		if site_id == aw_pid or site_id == "site_%s" % aw_pid or site_id == "wall_gate_inner" and aw_pt == "wall_to_inner" or site_id == "wall_gate_outer" and aw_pt == "wall_to_outer":
			wall_match = true
	if wall_match:
		var wp_pid: String = String(aw.get("project_id", ""))
		var wp_st: String = String(aw.get("status", PortProjects.STATUS_GATHERING_MATERIALS))
		var sp_acct: Array = aw.get("sponsor_account", []) as Array
		var is_treasury: bool = (sp_acct.size() >= 2 and String(sp_acct[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY])
		var req_map: Dictionary = aw.get("required_raw", {}) as Dictionary
		var rec_map: Dictionary = aw.get("received_raw", {}) as Dictionary
		var needed_goods: Array = []
		var mat_keys: Array = req_map.keys()
		mat_keys.sort()
		for gid_v in mat_keys:
			var gid_n: String = String(gid_v)
			if int(req_map[gid_v]) > int(rec_map.get(gid_n, 0)):
				needed_goods.append(gid_n)
		var best_fl: Fleet.FleetInstance = _pick_best_supply_fleet_at(port_id, needed_goods)
		var mat_rows: Array = []
		var wh_sup_tot: int = 0
		var fl_sup_tot: int = 0
		for gid_v in mat_keys:
			var gid: String = String(gid_v)
			var rq: int = int(req_map[gid])
			var dq: int = int(rec_map.get(gid, 0))
			var sq: int = maxi(0, rq - dq)
			var wh_av: int = wh.quantity_of(gid) if wh != null else 0
			var fl_av: int = best_fl.cargo_hold.quantity_of(gid) if best_fl != null else 0
			wh_sup_tot += mini(sq, wh_av)
			fl_sup_tot += mini(sq, fl_av)
			mat_rows.append({
				"good_id": gid,
				"name_zh": good_name_zh(gid),
				"required_raw": rq,
				"delivered_raw": dq,
				"shortfall_raw": sq,
				"ratio_bp": (dq * BASIS_POINTS_DEN) / rq if rq > 0 else BASIS_POINTS_DEN,
				"warehouse_avail_raw": wh_av,
				"fleet_avail_raw": fl_av,
				"progress_text": "%s（需 %s）" % [format_qty_raw(dq, 0), format_qty_raw(rq, 0)],
			})
		var is_gathering: bool = (wp_st == PortProjects.STATUS_GATHERING_MATERIALS)
		var can_wh: bool = is_live and is_gathering and (not is_treasury) and wh != null and wh_sup_tot > 0
		var can_fl: bool = is_live and is_gathering and (not is_treasury) and best_fl != null and (not best_fl.is_repairing(cur_tick)) and fl_sup_tot > 0
		var wh_dis: String = "公庫工程限公開採購" if is_treasury else ("本港未設商棧" if wh == null else ("料已籌齊" if not is_gathering else ("暫無缺口建材" if wh_sup_tot <= 0 else "")))
		var fl_dis: String = "公庫工程限公開採購" if is_treasury else ("本港無停泊船隊" if best_fl == null else ("料已籌齊" if not is_gathering else ("暫無缺口建材" if fl_sup_tot <= 0 else "")))
		return {
			"ok": true,
			"port_id": port_id,
			"site_id": site_id,
			"project_id": wp_pid,
			"is_wall_project": true,
			"is_player_owned": (not is_treasury),
			"fog_masked": not is_live,
			"title_zh": String(aw.get("display_name_zh", "城防築城工程")),
			"owner_label_zh": "市政公庫撥款" if is_treasury else "本號捐資築城",
			"status": wp_st,
			"status_label_zh": String(PORT_PROJECT_STATUS_LABELS.get(wp_st, "籌料施工中")),
			"remaining_days": int(aw.get("remaining_build_days", 0)),
			"total_days": int(aw.get("build_days", 1)),
			"materials": mat_rows,
			"can_supply_warehouse": can_wh,
			"can_supply_fleet": can_fl,
			"supply_fleet_id": best_fl.fleet_id if best_fl != null else "",
			"supply_fleet_name_zh": fleet_display_name(best_fl) if best_fl != null else "",
			"warehouse_disabled_reason": wh_dis,
			"fleet_disabled_reason": fl_dis,
		}

	# 2. 比對一般城內竹棚工地（住宅／工坊）
	var clean_pid: String = site_id.trim_prefix("site_")
	var sim = _world.get_city(port_id)
	if sim == null or sim.construction_manager() == null:
		return {"ok": false, "error": "KeyError", "message": "找不到指定工地"}
	var cm: Construction = sim.construction_manager() as Construction
	var proj: Dictionary = cm.get_project(clean_pid)
	if proj.is_empty():
		return {"ok": false, "error": "KeyError", "message": "此工地已完工或不存在"}
	var p_owner: Array = proj.get("owner_account", []) as Array
	var is_mine: bool = (p_owner.size() >= 2 and String(p_owner[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and String(p_owner[1]) == _player_id)
	var p_kind: String = String(proj.get("kind", "housing"))
	var p_title: String = "民居營建工地"
	if p_kind == Construction.KIND_WORKSHOP:
		var ws_sp: Variant = proj.get("workshop_spec", null)
		var g_id: String = String((ws_sp as Dictionary).get("output_good_id", "")) if ws_sp is Dictionary else ""
		p_title = "%s工坊工地" % good_name_zh(g_id) if not g_id.is_empty() else "工坊營建工地"
	var p_st: String = String(proj.get("status", Construction.STATUS_GATHERING_MATERIALS))
	var p_gathering: bool = (p_st == Construction.STATUS_GATHERING_MATERIALS)

	var needed_g2: Array = []
	for rp_v in (proj.get("required_materials", []) as Array):
		var rp: Array = rp_v
		var gid_r: String = String(rp[0])
		if int(rp[1]) > Construction.project_delivered_of(proj, gid_r):
			needed_g2.append(gid_r)
	var fl2: Fleet.FleetInstance = _pick_best_supply_fleet_at(port_id, needed_g2) if (is_mine and is_live) else null
	var mats_out: Array = []
	var wh_sup2: int = 0
	var fl_sup2: int = 0
	for rp_v in (proj.get("required_materials", []) as Array):
		var rp: Array = rp_v
		var gid2: String = String(rp[0])
		var rq2: int = int(rp[1])
		var dq2: int = Construction.project_delivered_of(proj, gid2)
		var sq2: int = maxi(0, rq2 - dq2)
		var wh_av2: int = wh.quantity_of(gid2) if (wh != null and is_mine and is_live) else 0
		var fl_av2: int = fl2.cargo_hold.quantity_of(gid2) if (fl2 != null and is_mine and is_live) else 0
		wh_sup2 += mini(sq2, wh_av2)
		fl_sup2 += mini(sq2, fl_av2)
		mats_out.append({
			"good_id": gid2,
			"name_zh": good_name_zh(gid2),
			"required_raw": rq2,
			"delivered_raw": dq2,
			"shortfall_raw": sq2,
			"ratio_bp": (dq2 * BASIS_POINTS_DEN) / rq2 if rq2 > 0 else BASIS_POINTS_DEN,
			"warehouse_avail_raw": wh_av2,
			"fleet_avail_raw": fl_av2,
			"progress_text": "%s（需 %s）" % [format_qty_raw(dq2, 0), format_qty_raw(rq2, 0)],
		})

	var can_wh2: bool = is_live and is_mine and p_gathering and wh != null and wh_sup2 > 0
	var can_fl2: bool = is_live and is_mine and p_gathering and fl2 != null and (not fl2.is_repairing(cur_tick)) and fl_sup2 > 0
	var wh_dis2: String = "非本號產業工地" if not is_mine else ("料已籌齊" if not p_gathering else ("本港未設商棧" if wh == null else ("暫無缺口建材" if wh_sup2 <= 0 else "")))
	var fl_dis2: String = "非本號產業工地" if not is_mine else ("料已籌齊" if not p_gathering else ("本港無停泊船隊" if fl2 == null else ("暫無缺口建材" if fl_sup2 <= 0 else "")))
	var st_lbl2: String = "籌料備建中" if p_gathering else ("施工倒數中" if p_st == Construction.STATUS_BUILDING else "已完工")
	var site_owner_lbl: String = "地方坊肆"
	if is_mine:
		site_owner_lbl = "本號產業"
	elif p_owner.size() >= 2 and String(p_owner[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
		site_owner_lbl = trader_short_name(String(p_owner[1]))
	return {
		"ok": true,
		"port_id": port_id,
		"site_id": "site_%s" % clean_pid,
		"project_id": clean_pid,
		"is_wall_project": false,
		"is_player_owned": is_mine,
		"fog_masked": (not is_live and not is_mine),
		"title_zh": p_title,
		"owner_label_zh": site_owner_lbl,
		"status": p_st,
		"status_label_zh": st_lbl2,
		"remaining_days": int(proj.get("remaining_build_days", 0)),
		"total_days": int(proj.get("total_build_days", 1)),
		"materials": mats_out,
		"can_supply_warehouse": can_wh2,
		"can_supply_fleet": can_fl2,
		"supply_fleet_id": fl2.fleet_id if fl2 != null else "",
		"supply_fleet_name_zh": fleet_display_name(fl2) if fl2 != null else "",
		"warehouse_disabled_reason": wh_dis2,
		"fleet_disabled_reason": fl_dis2,
	}


func supply_city_construction_site(
		port_id: String,
		site_id: String,
		source: String,
		fleet_id: String = "") -> Dictionary:
	var info: Dictionary = inspect_city_construction_site(port_id, site_id)
	if not bool(info.get("ok", false)):
		return info
	var pid: String = String(info.get("project_id", ""))
	var is_wall: bool = bool(info.get("is_wall_project", false))
	var from_fleet: bool = (source == "fleet")
	var eff_fid: String = fleet_id if not fleet_id.is_empty() else String(info.get("supply_fleet_id", ""))
	if is_wall:
		return supply_city_wall_project(port_id, pid, source, eff_fid)
	return execute_supply_construction_site(port_id, pid, from_fleet, eff_fid)


func inspect_city_wall_projects(port_id: String) -> Dictionary:
	if _world == null or port_id.is_empty():
		return {"ok": false, "projects": [], "wall_stage": 0, "wall_stage_label_zh": "無牆聚落"}
	var insp: Dictionary = _world.inspect_port_projects(port_id, true)
	if not bool(insp.get("ok", false)):
		return {"ok": false, "projects": [], "wall_stage": _world.city_wall_stage_of(port_id), "wall_stage_label_zh": city_wall_stage_label_zh(_world.city_wall_stage_of(port_id))}
	var cur_cash_raw: int = player_silver_raw()
	var cur_tick: int = _world.current_tick()
	var player_wh: Warehouse = _world.get_player_warehouse(port_id, _player_id)
	var docked: Array = docked_player_fleets_at(port_id)
	var wall_stage: int = _world.city_wall_stage_of(port_id)
	var cards: Array = []
	for q_v in (insp.get("projects", []) as Array):
		var q: Dictionary = q_v
		var pt: String = String(q.get("project_type", ""))
		if pt != PortProjects.TYPE_WALL_TO_INNER and pt != PortProjects.TYPE_WALL_TO_OUTER:
			continue
		var st_s: String = String(q.get("status", PortProjects.STATUS_AVAILABLE))
		var fee_raw: int = int(q.get("cash_fee_raw", 0))
		var sponsor_acct: Array = (q.get("sponsor_account", []) as Array).duplicate()
		var is_treasury_funded: bool = (
			sponsor_acct.size() >= 2
			and String(sponsor_acct[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]
		)
		var mat_rows: Array = []
		var needed_g: Array = []
		var wh_sup_tot: int = 0
		for m_v in (q.get("materials", []) as Array):
			var m: Dictionary = m_v
			var gid: String = String(m.get("good_id", ""))
			var rq: int = int(m.get("required_raw", 0))
			var dq: int = int(m.get("received_raw", 0))
			var rem: int = int(m.get("remaining_raw", 0))
			if rem > 0:
				needed_g.append(gid)
			var wh_av: int = player_wh.quantity_of(gid) if player_wh != null else 0
			wh_sup_tot += mini(rem, wh_av)
			mat_rows.append({
				"good_id": gid,
				"name_zh": good_name_zh(gid),
				"required_raw": rq,
				"received_raw": dq,
				"remaining_raw": rem,
				"progress_text": "%s（需 %s）" % [format_qty_raw(dq, 0), format_qty_raw(rq, 0)],
				"ratio_bp": (dq * BASIS_POINTS_DEN) / rq if rq > 0 else BASIS_POINTS_DEN,
			})
		var best_fl: Fleet.FleetInstance = _pick_best_supply_fleet_at(port_id, needed_g)
		var fl_sup_tot: int = 0
		if best_fl != null and not best_fl.is_repairing(cur_tick):
			for mr_v in mat_rows:
				var mr: Dictionary = mr_v
				fl_sup_tot += mini(int(mr["remaining_raw"]), best_fl.cargo_hold.quantity_of(String(mr["good_id"])))
		var is_gathering: bool = (st_s == PortProjects.STATUS_GATHERING_MATERIALS)
		cards.append({
			"project_id": String(q.get("project_id", "")),
			"project_type": pt,
			"display_name_zh": String(q.get("display_name_zh", pt)),
			"status": st_s,
			"status_label_zh": String(PORT_PROJECT_STATUS_LABELS.get(st_s, st_s)),
			"locked_reason": String(q.get("locked_reason", "")),
			"benefit_summary": _project_benefit_summary(pt, {}),
			"is_treasury_funded": is_treasury_funded,
			"sponsor_label_zh": "市政公庫撥款" if is_treasury_funded else ("本號捐資" if not sponsor_acct.is_empty() else ""),
			"cash_fee_raw": fee_raw,
			"cash_fee_text": "%s 兩" % format_money_raw(fee_raw, HUD_SILVER_DECIMALS),
			"can_start": st_s == PortProjects.STATUS_AVAILABLE and cur_cash_raw >= fee_raw,
			"start_disabled_reason": String(q.get("locked_reason", "")) if st_s != PortProjects.STATUS_AVAILABLE else ("庫銀不足" if cur_cash_raw < fee_raw else ""),
			"build_days": int(q.get("build_days", 1)),
			"remaining_build_days": int(q.get("remaining_build_days", 0)),
			"materials": mat_rows,
			"total_required_raw": int(q.get("total_required_raw", 0)),
			"total_received_raw": int(q.get("total_received_raw", 0)),
			"can_supply_warehouse": is_gathering and (not is_treasury_funded) and player_wh != null and wh_sup_tot > 0,
			"can_supply_fleet": is_gathering and (not is_treasury_funded) and best_fl != null and fl_sup_tot > 0,
			"supply_fleet_id": best_fl.fleet_id if best_fl != null else "",
			"supply_fleet_name_zh": fleet_display_name(best_fl) if best_fl != null else "",
			"warehouse_disabled_reason": "公庫工程限公開採購" if is_treasury_funded else ("本港未設商棧" if player_wh == null else ("暫無缺口建材" if wh_sup_tot <= 0 else "")),
			"fleet_disabled_reason": "公庫工程限公開採購" if is_treasury_funded else ("本港無停泊船隊" if best_fl == null else ("暫無缺口建材" if fl_sup_tot <= 0 else "")),
		})
	return {
		"ok": true,
		"port_id": port_id,
		"wall_stage": wall_stage,
		"wall_stage_label_zh": city_wall_stage_label_zh(wall_stage),
		"projects": cards,
		"has_docked_fleet": not docked.is_empty(),
	}


func start_city_wall_project(port_id: String, project_type: String, sponsor_is_treasury: bool = false) -> Dictionary:
	return start_wall_project(port_id, project_type, sponsor_is_treasury)


func supply_city_wall_project(port_id: String, project_id: String, source: String, fleet_id: String = "") -> Dictionary:
	if source == "fleet":
		var eff_fid: String = fleet_id
		if eff_fid.is_empty():
			var fl: Fleet.FleetInstance = _pick_best_supply_fleet_at(port_id, ["timber", "bricks", "tools"])
			eff_fid = fl.fleet_id if fl != null else ""
		if eff_fid.is_empty():
			return {"ok": false, "error": "FleetNotDockedError", "message": "本港目前無可調用船隊"}
		return execute_supply_port_project_from_fleet(port_id, project_id, eff_fid)
	return execute_supply_port_project_from_warehouse(port_id, project_id)


func start_wall_project(city_id: String, project_type: String, sponsor_is_treasury: bool = true) -> Dictionary:
	if _world == null or city_id.is_empty():
		return {"ok": false, "error": "world_not_ready", "message": "世界尚未初始化"}
	if project_type != "wall_to_inner" and project_type != "wall_to_outer":
		return {"ok": false, "error": "invalid_wall_project_type", "message": "未知城防工程"}
	if sponsor_is_treasury:
		var sim = _world.get_city(city_id)
		if sim == null:
			return {"ok": false, "error": "city_not_found", "message": "找不到指定港口"}
		var res_t: Dictionary = _world.start_port_project(sim.municipal_treasury_account(), city_id, project_type)
		if bool(res_t.get("ok", false)):
			refresh_port_tiers()
			res_t["message"] = "已由市政公庫立項築城工程"
		return res_t
	return execute_start_port_project(city_id, project_type)


const ACQ_ZONE_LABEL_ZH: Dictionary = {
	"inner_core": "內城核心 1.50 倍",
	"city_outer": "外城坊廂 1.25 倍",
	"suburb": "近郊 1.10 倍",
}

const ACQ_TIER_ZH: Dictionary = {
	1: "一階",
	2: "二階",
	3: "三階",
}


func _acq_reject_reason_zh(code: String, cooldown_days: int) -> String:
	match code:
		"protection_cooldown":
			return "產權保護期（剩 %d 日）" % maxi(1, cooldown_days)
		"governor_asset_protected":
			return "現任商首轄港產業受保護"
		"standing_tier_too_low":
			return "須先設本號商棧並達二階商引"
		"buyer_warehouse_missing":
			return "須先設本號商棧並達二階商引"
		"insufficient_funds":
			return "本號銀兩不足"
		"self_acquisition":
			return "本號已持有此產業"
		"target_owned_by_player":
			return "不可收購本號產業"
		"target_not_found":
			return "找不到指定產業"
		"invalid_buyer":
			return "買方帳戶不符資格"
		_:
			return "暫不符合收購條件"


func _acq_owner_label_and_public(owner_acct: Array) -> Dictionary:
	if owner_acct.size() < 2:
		return {"label": "民間坊廂產籍", "is_public": true, "is_player": false}
	var ot: String = String(owner_acct[0])
	var oid: String = String(owner_acct[1])
	if ot == "player" and oid == _player_id:
		return {"label": "本號產業", "is_public": false, "is_player": true}
	if ot == "city" or ot == "city_lord" or ot == "city_treasury":
		return {"label": "民間坊廂產籍", "is_public": true, "is_player": false}
	if ot == "trader":
		return {"label": trader_short_name(oid), "is_public": false, "is_player": false}
	return {"label": "民間坊廂產籍", "is_public": true, "is_player": false}


func _format_acq_quote_dict(
		city_id: String,
		property_kind: String,
		target_id: String,
		q: Dictionary,
		sim: Object,
		has_live_access: bool) -> Dictionary:
	var owner_acct: Array = q.get("seller_account", []) as Array if q.get("seller_account", null) is Array else []
	var owner_info: Dictionary = _acq_owner_label_and_public(owner_acct)
	var is_pub: bool = bool(owner_info["is_public"])
	var is_mine: bool = bool(owner_info["is_player"])
	var zone_ring: String = String(q.get("zone_ring", "city_outer"))
	var zone_lbl: String = String(ACQ_ZONE_LABEL_ZH.get(zone_ring, "外城坊廂 1.25 倍"))
	var basis: String = String(q.get("valuation_basis", "nav_floor"))
	var is_distressed: bool = (basis == "nav_floor")
	var basis_badge: String = "地價抄底" if is_distressed else "收益估值"
	var nav_raw: int = int(q.get("nav_value_raw", 0))
	var earn_raw: int = int(q.get("earnings_value_raw", 0))
	var ann_raw: int = int(q.get("annualized_profit_raw", 0))
	var final_raw: int = int(q.get("final_price_raw", 0))
	var rec_days: int = int(q.get("recorded_days", 0))
	var cd_rem: int = int(q.get("cooldown_remaining_days", 0))

	var title_zh: String = "坊廂產業"
	var status_lbl: String = ""
	var act_w: int = 0
	var max_w: int = 0
	var is_moth: bool = false
	var beds: int = 0
	var good_id: String = ""
	var tier: int = 1
	var earn_lbl: String = "近30日年化營業利益（1 年）" if property_kind == "workshop" else "近30日年化淨房租（3 年）"

	if property_kind == "workshop":
		for ws_v in (sim.call("workshops") as Array):
			var ws: Object = ws_v as Object
			if ws != null and String(ws.get("workshop_id")) == target_id:
				good_id = String(ws.get("output_good_id"))
				tier = int(ws.get("tier"))
				act_w = int(ws.get("active_workers"))
				max_w = int(ws.get("max_workers"))
				is_moth = bool(ws.get("is_mothballed"))
				break
		var tier_zh: String = String(ACQ_TIER_ZH.get(tier, "一階"))
		title_zh = "%s工坊（%s）" % [good_name_zh(good_id), tier_zh]
		status_lbl = "停工封存" if is_moth else ("在職熟工 %d 人（編制 %d 人）" % [act_w, max_w])
	else:
		for hb_v in (sim.call("housing_buildings") as Array):
			var hb: Object = hb_v as Object
			if hb != null and String(hb.get("building_id")) == target_id:
				beds = int(hb.get("beds"))
				break
		var house_kind_zh: String = "內城大院" if zone_ring == "inner_core" else ("外城青瓦民居" if zone_ring == "city_outer" else "鄉郊草堂瓦舍")
		title_zh = "%s（%d 床）" % [house_kind_zh, beds]
		status_lbl = "核定床位 %d 床" % beds

	var can_acq: bool = bool(q.get("can_acquire", false))
	var rej_code: String = String(q.get("reject_reason", ""))
	var rej_zh: String = "" if can_acq else _acq_reject_reason_zh(rej_code, cd_rem)
	if not has_live_access and not is_mine:
		can_acq = false
		rej_code = "no_live_presence"
		rej_zh = "須先有本號船隊駐港或已設商棧"

	return {
		"ok": true,
		"property_kind": property_kind,
		"city_id": city_id,
		"target_id": target_id,
		"title_zh": title_zh,
		"good_id": good_id,
		"tier": tier,
		"beds": beds,
		"active_workers": act_w,
		"max_workers": max_w,
		"is_mothballed": is_moth,
		"owner_label_zh": String(owner_info["label"]),
		"is_public_owner": is_pub,
		"is_player_owned": is_mine,
		"zone_ring": zone_ring,
		"zone_label_zh": zone_lbl,
		"status_label_zh": status_lbl,
		"nav_value_raw": nav_raw,
		"nav_value_text": "%s 兩" % format_money_raw(nav_raw, HUD_SILVER_DECIMALS),
		"earnings_value_raw": earn_raw,
		"earnings_value_text": "%s 兩" % format_money_raw(earn_raw, HUD_SILVER_DECIMALS),
		"annualized_profit_raw": ann_raw,
		"annualized_profit_text": "%s 兩" % format_money_raw(ann_raw, HUD_SILVER_DECIMALS),
		"earnings_label_zh": earn_lbl,
		"recorded_days": rec_days,
		"valuation_basis": basis,
		"valuation_badge_zh": basis_badge,
		"is_distressed": is_distressed,
		"premium_label_zh": "公允價（1.00 倍）" if is_pub else "敵意併購（+30%）",
		"final_price_raw": final_raw,
		"final_price_text": "%s 兩" % format_money_raw(final_raw, HUD_SILVER_DECIMALS),
		"can_acquire": can_acq,
		"reject_reason": rej_code,
		"reject_reason_zh": rej_zh,
		"cooldown_remaining_days": cd_rem,
		"fog_masked": not has_live_access,
	}


func inspect_property_acquisition(city_id: String, property_kind: String, target_id: String) -> Dictionary:
	if _world == null or city_id.is_empty() or target_id.is_empty():
		return {"ok": false, "error": "world_not_ready", "message": "世界尚未初始化"}
	var sim: Object = _world.get_city(city_id) as Object
	if sim == null:
		return {"ok": false, "error": "city_not_found", "message": "找不到指定港口"}
	var buyer_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]
	var has_wh: bool = _world.has_player_warehouse(city_id, _player_id)
	var has_docked: bool = not docked_player_fleets_at(city_id).is_empty()
	var has_live: bool = has_wh or has_docked
	var q: Dictionary = (
		_world.quote_workshop_acquisition(buyer_ref, city_id, target_id)
		if property_kind == "workshop"
		else _world.quote_housing_acquisition(buyer_ref, city_id, target_id)
	)
	if q.is_empty() or String(q.get("reject_reason", "")) == "target_not_found":
		return {"ok": false, "error": "target_not_found", "message": "找不到指定產業"}
	return _format_acq_quote_dict(city_id, property_kind, target_id, q, sim, has_live)


func list_acquirable_properties(city_id: String, property_kind: String) -> Array:
	var out: Array = []
	if _world == null or city_id.is_empty():
		return out
	var sim: Object = _world.get_city(city_id) as Object
	if sim == null:
		return out
	var has_wh: bool = _world.has_player_warehouse(city_id, _player_id)
	var has_docked: bool = not docked_player_fleets_at(city_id).is_empty()
	var has_live: bool = has_wh or has_docked
	if not has_live:
		return out
	var buyer_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]
	if property_kind == "workshop":
		for ws_v in (sim.call("workshops") as Array):
			var ws: Object = ws_v as Object
			if ws == null:
				continue
			var oa: Array = ws.get("owner_account") as Array
			if oa.size() >= 2 and String(oa[0]) == "player" and String(oa[1]) == _player_id:
				continue
			var wid: String = String(ws.get("workshop_id"))
			var q: Dictionary = _world.quote_workshop_acquisition(buyer_ref, city_id, wid)
			out.append(_format_acq_quote_dict(city_id, "workshop", wid, q, sim, has_live))
	else:
		for hb_v in (sim.call("housing_buildings") as Array):
			var hb: Object = hb_v as Object
			if hb == null:
				continue
			var hoa: Array = hb.get("owner_account") as Array
			if hoa.size() >= 2 and String(hoa[0]) == "player" and String(hoa[1]) == _player_id:
				continue
			var bid: String = String(hb.get("building_id"))
			var qh: Dictionary = _world.quote_housing_acquisition(buyer_ref, city_id, bid)
			out.append(_format_acq_quote_dict(city_id, "housing", bid, qh, sim, has_live))
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da: bool = bool(a.get("is_distressed", false))
		var db: bool = bool(b.get("is_distressed", false))
		if da != db:
			return da
		var pa: bool = bool(a.get("is_public_owner", false))
		var pb: bool = bool(b.get("is_public_owner", false))
		if pa != pb:
			return pa
		var pr_a: int = int(a.get("final_price_raw", 0))
		var pr_b: int = int(b.get("final_price_raw", 0))
		if pr_a != pr_b:
			return pr_a < pr_b
		return String(a.get("target_id", "")) < String(b.get("target_id", ""))
	)
	return out


func execute_property_acquisition(city_id: String, property_kind: String, target_id: String) -> Dictionary:
	var preview: Dictionary = inspect_property_acquisition(city_id, property_kind, target_id)
	if not bool(preview.get("ok", false)):
		return preview
	if not bool(preview.get("can_acquire", false)):
		return {
			"ok": false,
			"error": String(preview.get("reject_reason", "cannot_acquire")),
			"message": String(preview.get("reject_reason_zh", "暫不符合收購條件")),
			"quote": preview,
		}
	var buyer_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]
	var res: Dictionary = (
		_world.execute_workshop_acquisition(buyer_ref, city_id, target_id)
		if property_kind == "workshop"
		else _world.execute_housing_acquisition(buyer_ref, city_id, target_id)
	)
	if bool(res.get("ok", false)):
		if property_kind == "workshop":
			_auto_enable_keeper_for_workshop(city_id, String(preview.get("good_id", "")))
		var price_txt: String = "%s 兩" % format_money_raw(int(res.get("final_price_raw", 0)), HUD_SILVER_DECIMALS)
		res["message"] = "已斥資 %s 完成過戶：%s" % [price_txt, String(preview.get("title_zh", "產業"))]
		res["title_zh"] = String(preview.get("title_zh", "產業"))
		res["final_price_text"] = price_txt
	else:
		var err_c: String = String(res.get("error", ""))
		res["message"] = _acq_reject_reason_zh(err_c, int(preview.get("cooldown_remaining_days", 0)))
	return res


# =============================================================================
# G31A：大航海家式商棧掌櫃託管、一鍵派船採購缺料、工坊損益預覽與可建地高亮
# =============================================================================

func _keeper_recipe_input_goods(city_id: String, output_good_id: String) -> Array:
	var out: Array = []
	if _world == null or output_good_id.is_empty():
		return out
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return out
	var sim_cfg: Dictionary = sim.config()
	var recipes: Array = sim_cfg.get("recipes", []) as Array
	var seen: Dictionary = {}
	for r_v in recipes:
		var rd: Dictionary = r_v if (r_v is Dictionary) else {}
		if rd.is_empty():
			continue
		if String(rd.get("output_good_id", "")) != output_good_id:
			continue
		var inputs: Variant = rd.get("inputs", {})
		if inputs is Dictionary:
			for ig_v in (inputs as Dictionary):
				var ig: String = String(ig_v)
				if not ig.is_empty() and not seen.has(ig):
					seen[ig] = true
					out.append(ig)
		elif inputs is Array:
			for pair_v in (inputs as Array):
				if pair_v is Array and (pair_v as Array).size() >= 1:
					var ig2: String = String((pair_v as Array)[0])
					if not ig2.is_empty() and not seen.has(ig2):
						seen[ig2] = true
						out.append(ig2)
	if out.is_empty():
		var build_opts: Dictionary = _world.list_player_buildable_workshops(player_account_ref(), city_id)
		if bool(build_opts.get("ok", false)):
			for opt_v in (build_opts.get("options", []) as Array):
				var od: Dictionary = opt_v
				if String(od.get("output_good_id", "")) == output_good_id:
					for pair_v2 in (od.get("full_input_demands", []) as Array):
						if pair_v2 is Array and (pair_v2 as Array).size() >= 1:
							var ig3: String = String((pair_v2 as Array)[0])
							if not ig3.is_empty() and not seen.has(ig3):
								seen[ig3] = true
								out.append(ig3)
	out.sort()
	return out


func _auto_enable_keeper_for_workshop(city_id: String, output_good_id: String) -> void:
	if _world == null or city_id.is_empty() or output_good_id.is_empty():
		return
	var wk: Variant = _world.warehouse_keeper()
	if wk == null:
		return
	var in_goods: Array = _keeper_recipe_input_goods(city_id, output_good_id)
	(wk as Object).call("on_player_workshop_acquired_or_started", _world, city_id, in_goods, output_good_id)


func _parse_taels_text_to_raw(raw_text: String) -> Dictionary:
	var cleaned: String = raw_text.strip_edges().replace(",", "").replace("，", "").replace("兩", "").strip_edges()
	if cleaned.is_empty():
		return {"ok": true, "raw": 0}
	var p_res: Dictionary = parse_price_limit_text_to_big_frac(cleaned)
	if not bool(p_res.get("ok", false)):
		return {"ok": false, "error": String(p_res.get("error", "金額格式不正確"))}
	var bf_v: Variant = p_res.get("big_frac", null)
	if bf_v == null:
		return {"ok": true, "raw": 0}
	var bf: Array = bf_v as Array
	var m_scale: int = maxi(1, money_scale())
	var raw_val: int = Pricing.big_frac_to_money_raw(bf, m_scale, FixedPoint.MoneyRounding.CITY_PAYS)
	if raw_val < 0:
		return {"ok": false, "error": "金額不可為負數"}
	return {"ok": true, "raw": raw_val}


func build_warehouse_keeper_ui_data(city_id: String, only_relevant: bool = false) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var wk: Variant = _world.warehouse_keeper()
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if wk == null or sim == null:
		return {"ok": false, "error": "商棧掌櫃尚未初始化或找不到指定港口"}
	var wk_obj: Object = wk as Object
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var has_wh: bool = (wh != null)
	var qs: int = maxi(1, qty_scale())
	var m_scale: int = maxi(1, money_scale())
	var pa_ref: Array = player_account_ref()
	var cash_raw: int = _read_ledger_account_balance_raw(pa_ref)
	var floor_raw: int = int(wk_obj.call("cash_reserve_floor_raw"))
	var cfg: Dictionary = wk_obj.call("config") as Dictionary
	var buf_days: int = int(cfg.get("auto_input_buffer_days", 2))
	var wk_enabled: bool = bool(wk_obj.call("enabled"))

	var active_ws_count: int = 0
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.owner_account == pa_ref and (not ws.is_mothballed) and ws.active_workers > 0 and ws.effective_max_workers() > 0:
			active_ws_count += 1

	var shortfall_good_count: int = 0
	var rows: Array = []
	for g_v in _active_goods_list:
		var gm: Dictionary = g_v
		var gid: String = String(gm.get("good_id", ""))
		if gid.is_empty():
			continue
		var rule: Dictionary = wk_obj.call("get_rule", city_id, gid) as Dictionary
		var metrics: Dictionary = wk_obj.call("compute_city_good_metrics", _world, city_id, gid) as Dictionary
		var stock_raw: int = int(metrics.get("stock_raw", 0))
		var d_in_raw: int = int(metrics.get("daily_input_raw", 0))
		var d_out_raw: int = int(metrics.get("daily_output_raw", 0))
		var sf_raw: int = int(metrics.get("build_shortfall_raw", 0))
		if sf_raw > 0:
			shortfall_good_count += 1
		var buy_en: bool = bool(rule.get("buy_enabled", false))
		var sell_en: bool = bool(rule.get("sell_enabled", false))
		var is_rel: bool = (stock_raw > 0 or d_in_raw > 0 or d_out_raw > 0 or sf_raw > 0 or buy_en or sell_en)
		if only_relevant and not is_rel:
			continue

		var mkt_px_raw: int = int(metrics.get("market_price_raw", 0))
		var auto_tgt_raw: int = int(metrics.get("auto_target_buy_raw", 0))
		var auto_keep_raw: int = int(metrics.get("auto_keep_sell_raw", 0))
		var auto_buy_max_raw: int = int(metrics.get("auto_max_buy_price_raw", 0))
		var auto_sell_min_raw: int = int(metrics.get("auto_min_sell_price_raw", 0))
		var buy_q_mode: String = String(rule.get("buy_qty_mode", "auto"))
		var buy_p_mode: String = String(rule.get("buy_price_mode", "auto"))
		var sell_k_mode: String = String(rule.get("sell_keep_mode", "auto"))
		var sell_p_mode: String = String(rule.get("sell_price_mode", "auto"))
		var buy_custom_tgt_raw: int = int(rule.get("buy_custom_target_raw", 0))
		var buy_custom_px_raw: int = int(rule.get("buy_custom_max_price_raw", 0))
		var sell_custom_keep_raw: int = int(rule.get("sell_custom_keep_raw", 0))
		var sell_custom_px_raw: int = int(rule.get("sell_custom_min_price_raw", 0))
		var eff_min_sell_raw: int = sell_custom_px_raw if sell_p_mode == "custom" else auto_sell_min_raw
		var below_be_hold: bool = sell_en and (
			(sell_p_mode == "auto" and auto_sell_min_raw <= 0 and d_out_raw <= 0 and stock_raw > 0)
			or (eff_min_sell_raw > 0 and mkt_px_raw < eff_min_sell_raw)
		)

		rows.append({
			"good_id": gid,
			"good_name_zh": good_name_zh(gid),
			"stock_raw": stock_raw,
			"stock_units": stock_raw / qs,
			"daily_input_raw": d_in_raw,
			"daily_input_text": format_qty_raw(d_in_raw, 0),
			"daily_output_raw": d_out_raw,
			"daily_output_text": format_qty_raw(d_out_raw, 0),
			"build_shortfall_raw": sf_raw,
			"build_shortfall_text": format_qty_raw((sf_raw + qs - 1) / qs * qs, 0) if sf_raw > 0 else "0",
			"is_relevant": is_rel,
			"market_price_raw": mkt_px_raw,
			"market_price_text": format_money_raw(mkt_px_raw, HUD_SILVER_DECIMALS),
			"buy_enabled": buy_en,
			"buy_qty_mode": buy_q_mode,
			"buy_custom_target_units": buy_custom_tgt_raw / qs,
			"auto_target_buy_units": (auto_tgt_raw + qs - 1) / qs if auto_tgt_raw > 0 else 0,
			"buy_price_mode": buy_p_mode,
			"buy_custom_max_price_text": format_money_raw(buy_custom_px_raw, HUD_SILVER_DECIMALS),
			"auto_max_buy_price_text": format_money_raw(auto_buy_max_raw, HUD_SILVER_DECIMALS),
			"auto_max_buy_price_raw": auto_buy_max_raw,
			"sell_enabled": sell_en,
			"sell_keep_mode": sell_k_mode,
			"sell_custom_keep_units": sell_custom_keep_raw / qs,
			"auto_keep_sell_units": (auto_keep_raw + qs - 1) / qs if auto_keep_raw > 0 else 0,
			"sell_price_mode": sell_p_mode,
			"sell_custom_min_price_text": format_money_raw(sell_custom_px_raw, HUD_SILVER_DECIMALS),
			"auto_min_sell_price_text": format_money_raw(auto_sell_min_raw, HUD_SILVER_DECIMALS),
			"auto_min_sell_price_raw": auto_sell_min_raw,
			"below_breakeven_hold": below_be_hold,
			"user_touched": bool(rule.get("user_touched", false)),
		})

	return {
		"ok": true,
		"city_id": city_id,
		"city_name_zh": node_name_zh(city_id),
		"has_warehouse": has_wh,
		"enabled": wk_enabled,
		"active_workshop_count": active_ws_count,
		"shortfall_good_count": shortfall_good_count,
		"cash_raw": cash_raw,
		"cash_text": format_money_raw(cash_raw, HUD_SILVER_DECIMALS),
		"cash_reserve_floor_raw": floor_raw,
		"cash_reserve_floor_text": format_money_raw(floor_raw, HUD_SILVER_DECIMALS),
		"buffer_days": buf_days,
		"money_scale": m_scale,
		"rows": rows,
	}


func set_warehouse_keeper_rule(city_id: String, good_id: String, patch: Dictionary) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化", "message": "世界尚未初始化"}
	var wk: Variant = _world.warehouse_keeper()
	if wk == null:
		return {"ok": false, "error": "商棧掌櫃尚未初始化", "message": "商棧掌櫃尚未初始化"}
	var qs: int = maxi(1, qty_scale())
	var core_patch: Dictionary = {}
	if patch.has("buy_enabled"):
		core_patch["buy_enabled"] = bool(patch["buy_enabled"])
	if patch.has("buy_qty_mode"):
		var bqm: String = String(patch["buy_qty_mode"])
		core_patch["buy_qty_mode"] = "custom" if bqm == "custom" else "auto"
	if patch.has("buy_custom_target_units"):
		core_patch["buy_custom_target_raw"] = maxi(0, int(patch["buy_custom_target_units"])) * qs
	if patch.has("buy_price_mode"):
		var bpm: String = String(patch["buy_price_mode"])
		core_patch["buy_price_mode"] = "custom" if bpm == "custom" else "auto"
	if patch.has("buy_custom_max_price_text"):
		var bp_res: Dictionary = _parse_taels_text_to_raw(String(patch["buy_custom_max_price_text"]))
		if not bool(bp_res.get("ok", false)):
			var err_b: String = String(bp_res.get("error", "買價上限格式錯誤"))
			return {"ok": false, "error": err_b, "message": err_b}
		core_patch["buy_custom_max_price_raw"] = int(bp_res["raw"])
	if patch.has("sell_enabled"):
		core_patch["sell_enabled"] = bool(patch["sell_enabled"])
	if patch.has("sell_keep_mode"):
		var skm: String = String(patch["sell_keep_mode"])
		core_patch["sell_keep_mode"] = "custom" if skm == "custom" else "auto"
	if patch.has("sell_custom_keep_units"):
		core_patch["sell_custom_keep_raw"] = maxi(0, int(patch["sell_custom_keep_units"])) * qs
	if patch.has("sell_price_mode"):
		var spm: String = String(patch["sell_price_mode"])
		core_patch["sell_price_mode"] = "custom" if spm == "custom" else "auto"
	if patch.has("sell_custom_min_price_text"):
		var sp_res: Dictionary = _parse_taels_text_to_raw(String(patch["sell_custom_min_price_text"]))
		if not bool(sp_res.get("ok", false)):
			var err_s: String = String(sp_res.get("error", "賣價下限格式錯誤"))
			return {"ok": false, "error": err_s, "message": err_s}
		core_patch["sell_custom_min_price_raw"] = int(sp_res["raw"])
	if patch.has("max_stock_cap"):
		core_patch["max_stock_cap"] = maxi(0, int(patch["max_stock_cap"]))
	var cur_rule: Dictionary = (wk as Object).call("get_rule", city_id, good_id) as Dictionary
	var eff_buy_on: bool = bool(core_patch.get("buy_enabled", cur_rule.get("buy_enabled", false)))
	var eff_buy_mode: String = String(core_patch.get("buy_qty_mode", cur_rule.get("buy_qty_mode", "auto")))
	var eff_buy_target: int = int(core_patch.get("buy_custom_target_raw", cur_rule.get("buy_custom_target_raw", 0)))
	var eff_keep_mode: String = String(core_patch.get("sell_keep_mode", cur_rule.get("sell_keep_mode", "auto")))
	var eff_keep_raw: int = int(core_patch.get("sell_custom_keep_raw", cur_rule.get("sell_custom_keep_raw", 0)))
	var aligned_units: int = -1
	if eff_buy_on and eff_buy_mode == "custom" and eff_keep_mode == "custom" and eff_buy_target < eff_keep_raw:
		core_patch["buy_custom_target_raw"] = eff_keep_raw
		aligned_units = eff_keep_raw / qs
	(wk as Object).call("set_rule", city_id, good_id, core_patch, true)
	var msg: String = (
		"自動補貨目標低於本棧鎖倉底線，已自動對齊為 %d 件" % aligned_units
		if aligned_units >= 0
		else ("已更新%s「%s」掌櫃託管規則" % [node_name_zh(city_id), good_name_zh(good_id)])
	)
	return {"ok": true, "error": "", "message": msg}


func get_warehouse_keeper_max_stock_cap(city_id: String, good_id: String) -> int:
	if _world == null or not is_ready():
		return 0
	var wk: Variant = _world.warehouse_keeper()
	if wk == null or not (wk as Object).has_method("get_good_max_stock_cap"):
		return 0
	return int((wk as Object).call("get_good_max_stock_cap", city_id, good_id))


func set_warehouse_keeper_max_stock_cap(city_id: String, good_id: String, cap_units: int) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化", "message": "世界尚未初始化"}
	var wk: Variant = _world.warehouse_keeper()
	if wk == null or not (wk as Object).has_method("set_good_max_stock_cap"):
		return {"ok": false, "error": "商棧掌櫃尚未支援囤倉上限", "message": "商棧掌櫃尚未支援囤倉上限"}
	var res_v: Variant = (wk as Object).call("set_good_max_stock_cap", city_id, good_id, maxi(0, cap_units))
	if res_v is Dictionary:
		return res_v as Dictionary
	return {"ok": true, "error": "", "cap_units": maxi(0, cap_units)}


func get_shipyard_order_missing_materials(city_id: String, order_id: String) -> Dictionary:
	var out: Dictionary = {}
	if _world == null or not is_ready() or city_id.is_empty() or order_id.is_empty():
		return out
	var orders: Array = _world.list_shipbuilding_orders(city_id, _player_account_ref)
	var target: Dictionary = {}
	for od_v in orders:
		var od: Dictionary = od_v as Dictionary
		if String(od.get("order_id", "")) == order_id:
			target = od
			break
	if target.is_empty():
		return out
	var st_s: String = String(target.get("status", ""))
	if st_s != Shipbuilding.STATUS_PENDING and st_s != Shipbuilding.STATUS_GATHERING_MATERIALS:
		return out
	var wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	var qs: int = maxi(1, qty_scale())
	var req_d: Dictionary = target.get("physical_required_raw", target.get("required_materials_raw", target.get("required_materials", {}))) as Dictionary
	var del_d: Dictionary = target.get("physical_received_raw", target.get("delivered_materials_raw", target.get("delivered_materials", {}))) as Dictionary
	for gid_k in req_d.keys():
		var gid: String = String(gid_k)
		var req_raw: int = int(req_d[gid_k])
		var del_raw: int = int(del_d.get(gid_k, 0))
		var rem_raw: int = maxi(0, req_raw - del_raw)
		if rem_raw <= 0:
			continue
		var wh_raw: int = wh.quantity_of(gid) if wh != null else 0
		var net_raw: int = maxi(0, rem_raw - wh_raw)
		if net_raw > 0:
			out[gid] = (net_raw + qs - 1) / qs
	return out


func get_workshop_cross_port_preview(city_id: String, good_id: String) -> Dictionary:
	if _world == null or not is_ready() or city_id.is_empty() or good_id.is_empty():
		return {"ok": false, "reason_zh": "暫無外港報價"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "reason_zh": "暫無外港報價"}
	var res_opts: Dictionary = _world.list_player_buildable_workshops(player_account_ref(), city_id)
	var opt: Dictionary = {}
	if bool(res_opts.get("ok", false)):
		for ov in (res_opts.get("options", []) as Array):
			var od: Dictionary = ov
			if String(od.get("output_good_id", "")) == good_id:
				opt = od
				break
	if opt.is_empty():
		return {"ok": false, "reason_zh": "查無對應工坊配方"}
	var mkt: Market = sim.market()
	var pa_ref: Array = player_account_ref()
	var m_scale: int = maxi(1, money_scale())
	var qs: int = maxi(1, qty_scale())
	var out_raw: int = int(opt.get("full_output_qty_raw", 0))
	var wcls: int = int(opt.get("worker_class", Settlement.ResidentClass.POOR))
	var req_workers: int = int(opt.get("max_workers", DEFAULT_WORKSHOP_WORKERS))
	var lr_raw: int = int(opt.get("daily_land_rent_raw", 0))
	var t_eff_if: PackedInt64Array = mkt.effective_trade_tax_rate(pa_ref)
	var t_eff_bf: Array = BigFrac.from_int_frac(t_eff_if) if not t_eff_if.is_empty() else BigFrac.zero()

	var bi_v: Variant = _built.get("broker_intel", null)
	var owner_snaps: Dictionary = (bi_v as BrokerIntel).owner_ledger_snapshot(_player_account_ref) if bi_v is BrokerIntel else {}
	var best_port_id: String = ""
	var best_port_px_bf: Array = []
	var best_has_demand: bool = false
	for ocid_v in _world.list_city_ids():
		var ocid: String = String(ocid_v)
		if ocid == city_id:
			continue
		var is_live_o: bool = has_live_port_access(ocid)
		var px_bf: Array = []
		var dem_bf: Array = BigFrac.zero()
		if is_live_o:
			var osim: SingleCitySimulation = _world.get_city(ocid)
			if osim != null:
				var opx_if: PackedInt64Array = osim.market().current_price(good_id)
				if not opx_if.is_empty():
					px_bf = BigFrac.from_int_frac(opx_if)
				var dc_v: Variant = osim.market().daily_consumption.get(good_id, null)
				if dc_v is PackedInt64Array:
					dem_bf = BigFrac.from_int_frac(dc_v as PackedInt64Array)
		else:
			var osnap: TraderIntel.CityMarketIntel = owner_snaps.get(ocid, null) as TraderIntel.CityMarketIntel
			if osnap != null and osnap.observed_tick >= 0:
				px_bf = osnap.current_price_big(good_id)
				dem_bf = osnap.true_consumption_of(good_id)
		if not px_bf.is_empty():
			var has_dem: bool = (BigFrac.sign_of(dem_bf) > 0)
			var is_better: bool = false
			if best_port_px_bf.is_empty():
				is_better = true
			elif has_dem != best_has_demand:
				is_better = has_dem
			elif BigFrac.cmp(px_bf, best_port_px_bf) > 0:
				is_better = true
			if is_better:
				best_port_px_bf = px_bf
				best_port_id = ocid
				best_has_demand = has_dem
	if best_port_id.is_empty():
		return {"ok": false, "reason_zh": "暫無外港市價快照"}

	var rev_bf: Array = BigFrac.mul(BigFrac.make_ints(out_raw, qs), best_port_px_bf)
	var inp_cost_bf: Array = BigFrac.zero()
	var local_wh: Warehouse = _world.get_player_warehouse(city_id, _player_id)
	for pair_v in (opt.get("full_input_demands", []) as Array):
		if pair_v is Array and (pair_v as Array).size() >= 2:
			var ig: String = String((pair_v as Array)[0])
			var iq_raw: int = int((pair_v as Array)[1])
			var have_raw: int = local_wh.quantity_of(ig) if local_wh != null else 0
			var ig_px_bf: Array = BigFrac.zero()
			if have_raw >= iq_raw and local_wh != null:
				var avg_if: PackedInt64Array = local_wh.avg_unit_cost_of(ig) if local_wh.has_method("avg_unit_cost_of") else PackedInt64Array()
				if not avg_if.is_empty():
					ig_px_bf = BigFrac.from_int_frac(avg_if)
			if ig_px_bf.is_empty() or BigFrac.sign_of(ig_px_bf) <= 0:
				var ig_px_if: PackedInt64Array = mkt.current_price(ig)
				ig_px_bf = BigFrac.from_int_frac(ig_px_if) if not ig_px_if.is_empty() else BigFrac.zero()
			inp_cost_bf = BigFrac.add(inp_cost_bf, BigFrac.mul(BigFrac.make_ints(iq_raw, qs), ig_px_bf))
	var inp_taxed_bf: Array = BigFrac.mul(inp_cost_bf, BigFrac.add(BigFrac.one(), t_eff_bf))
	var sim_cfg: Dictionary = sim.config()
	var wages_map: Dictionary = sim_cfg.get("wages_by_class", {}) as Dictionary
	var w_unit_v: Variant = wages_map.get(wcls, wages_map.get(str(wcls), null))
	var w_unit_bf: Array = BigFrac.zero()
	if w_unit_v is Array and (w_unit_v as Array).size() == 2:
		w_unit_bf = w_unit_v as Array
	elif w_unit_v is PackedInt64Array and not (w_unit_v as PackedInt64Array).is_empty():
		w_unit_bf = BigFrac.from_int_frac(w_unit_v as PackedInt64Array)
	elif w_unit_v is int:
		w_unit_bf = BigFrac.make_ints(int(w_unit_v), m_scale)
	var wage_bf: Array = BigFrac.mul(BigFrac.from_int(req_workers), w_unit_bf)
	var rent_bf: Array = BigFrac.make_ints(lr_raw, m_scale)
	var net_bf: Array = BigFrac.sub(BigFrac.sub(BigFrac.sub(rev_bf, inp_taxed_bf), wage_bf), rent_bf)
	var net_raw: int = Pricing.big_frac_to_money_raw(net_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	var abs_txt: String = format_money_raw(absi(net_raw), HUD_SILVER_DECIMALS)
	var signed_txt: String = ("+" if net_raw >= 0 else "-") + abs_txt
	return {
		"ok": true,
		"daily_profit_raw": net_raw,
		"cross_port_daily_profit_raw": net_raw,
		"cross_port_est_profit_str": "每日 %s 兩" % signed_txt,
		"best_export_port_id": best_port_id,
		"best_export_port_name": node_name_zh(best_port_id),
		"target_port_name_zh": node_name_zh(best_port_id),
	}


func set_warehouse_keeper_cash_floor(floor_taels_text: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化", "message": "世界尚未初始化"}
	var wk: Variant = _world.warehouse_keeper()
	if wk == null:
		return {"ok": false, "error": "商棧掌櫃尚未初始化", "message": "商棧掌櫃尚未初始化"}
	var p_res: Dictionary = _parse_taels_text_to_raw(floor_taels_text)
	if not bool(p_res.get("ok", false)):
		var err_m: String = String(p_res.get("error", "庫銀底線格式錯誤"))
		return {"ok": false, "error": err_m, "message": err_m}
	var raw_v: int = maxi(0, int(p_res["raw"]))
	(wk as Object).call("set_cash_reserve_floor_raw", raw_v)
	var txt: String = format_money_raw(raw_v, HUD_SILVER_DECIMALS)
	return {"ok": true, "error": "", "cash_reserve_floor_raw": raw_v, "cash_reserve_floor_text": txt, "message": "已將全局庫銀保護底線設為 %s 兩" % txt}


func apply_warehouse_keeper_workshop_defaults(city_id: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化", "message": "世界尚未初始化", "updated_count": 0}
	var wk: Variant = _world.warehouse_keeper()
	if wk == null:
		return {"ok": false, "error": "商棧掌櫃尚未初始化", "message": "商棧掌櫃尚未初始化", "updated_count": 0}
	var cnt: int = int((wk as Object).call("apply_workshop_defaults_for_city", _world, city_id, true))
	var msg: String = (
		"已依%s在職工坊套用預設託管（更新 %d 項）" % [node_name_zh(city_id), cnt]
		if cnt > 0
		else "%s目前無在職工坊可套用預設託管" % node_name_zh(city_id)
	)
	return {"ok": true, "error": "", "updated_count": cnt, "message": msg}


func _shortest_route_total_frac(origin: String, destination: String) -> PackedInt64Array:
	if _world == null or origin.is_empty() or destination.is_empty() or origin == destination:
		return PackedInt64Array()
	var sc: SeaChart = _world.sea_chart()
	var sr: Dictionary = sc.shortest_route(origin, destination)
	if not bool(sr.get("ok", false)):
		return PackedInt64Array()
	var rt_v: Variant = sr.get("route", null)
	if not (rt_v is Dictionary):
		return PackedInt64Array()
	var tot_v: Variant = (rt_v as Dictionary).get("total", null)
	if tot_v is PackedInt64Array:
		return tot_v as PackedInt64Array
	return PackedInt64Array()


func _find_best_specialty_source_port(target_city_id: String, good_id: String) -> String:
	if _world == null or good_id.is_empty():
		return ""
	var sc: SeaChart = _world.sea_chart()
	var best_pid: String = ""
	var best_dist: PackedInt64Array = PackedInt64Array()
	var port_ids: Array = sc.list_port_ids()
	port_ids.sort()
	for pid_v in port_ids:
		var pid: String = String(pid_v)
		if pid == target_city_id:
			continue
		var sp_ids: Array = _city_specialty_ids.get(pid, []) as Array
		if not sp_ids.has(good_id):
			continue
		var dist_if: PackedInt64Array = _shortest_route_total_frac(target_city_id, pid)
		if dist_if.is_empty():
			continue
		if best_pid.is_empty() or IntFrac.cmp(dist_if, best_dist) < 0:
			best_dist = dist_if
			best_pid = pid
	return best_pid


func _build_procurement_source_plan(target_city_id: String, needed_materials_units: Dictionary) -> Array:
	var plan: Array = []
	if _world == null or needed_materials_units.is_empty():
		return plan
	var gids: Array = needed_materials_units.keys()
	gids.sort()
	for gid_v in gids:
		var gid: String = String(gid_v)
		var qty_u: int = int(needed_materials_units[gid_v])
		if qty_u <= 0:
			continue
		var src_pid: String = _find_best_specialty_source_port(target_city_id, gid)
		if src_pid.is_empty():
			continue
		var dist_if: PackedInt64Array = _shortest_route_total_frac(target_city_id, src_pid)
		var dist_num: int = int(dist_if[0]) if not dist_if.is_empty() else 999999
		var dist_den: int = int(dist_if[1]) if dist_if.size() >= 2 else 1
		plan.append({
			"city_id": src_pid,
			"city_name_zh": node_name_zh(src_pid),
			"good_id": gid,
			"good_name_zh": good_name_zh(gid),
			"qty_units": qty_u,
			"dist_if": dist_if,
			"dist": dist_num / maxi(1, dist_den),
		})
	plan.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da: PackedInt64Array = a.get("dist_if", PackedInt64Array()) as PackedInt64Array
		var db: PackedInt64Array = b.get("dist_if", PackedInt64Array()) as PackedInt64Array
		if not da.is_empty() and not db.is_empty():
			var c: int = IntFrac.cmp(da, db)
			if c != 0:
				return c < 0
		var ca: String = String(a.get("city_id", ""))
		var cb: String = String(b.get("city_id", ""))
		if ca != cb:
			return ca < cb
		return String(a.get("good_id", "")) < String(b.get("good_id", ""))
	)
	return plan


func list_procurement_dispatch_options(target_city_id: String, needed_materials_units: Dictionary) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化"}
	var has_wh: bool = _world.has_player_warehouse(target_city_id, _player_id)
	var parts: Array = []
	var gids: Array = needed_materials_units.keys()
	gids.sort()
	for gid_v in gids:
		var qu: int = int(needed_materials_units[gid_v])
		if qu > 0:
			parts.append("%s（%d）" % [good_name_zh(String(gid_v)), qu])
	var src_plan: Array = _build_procurement_source_plan(target_city_id, needed_materials_units)
	var cur_tick: int = _world.current_tick()
	var fleets_out: Array = []
	for fl_v in _world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.owner_account_ref != player_account_ref():
			continue
		var loc_txt: String = "航行中"
		if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			loc_txt = "%s（停泊）" % node_name_zh(String(fl.current_port_id))
		elif fl.destination_port_id != null:
			loc_txt = "駛往%s" % node_name_zh(String(fl.destination_port_id))
		var ar_v: Variant = _world.get_player_auto_route(fl.fleet_id)
		var has_ar: bool = (ar_v != null)
		var ar_name: String = ""
		if has_ar:
			var ar_info: Dictionary = _world.inspect_player_auto_route(fl.fleet_id)
			ar_name = String(ar_info.get("route_name", ""))
		var can_assign: bool = true
		var rsn: String = ""
		if fl.is_repairing(cur_tick):
			can_assign = false
			rsn = "船隊維修中"
		elif not IntFrac.is_valid(fl.total_cargo_capacity) or IntFrac.cmp(fl.total_cargo_capacity, IntFrac.zero()) <= 0:
			can_assign = false
			rsn = "無可用貨艙"
		elif src_plan.is_empty():
			can_assign = false
			rsn = "查無可用特產採購港"
		fleets_out.append({
			"fleet_id": fl.fleet_id,
			"display_name": fleet_display_name(fl),
			"location_text": loc_txt,
			"current_route_name": ar_name,
			"has_active_route": has_ar,
			"can_assign": can_assign,
			"reason": rsn,
		})
	var has_assignable: bool = false
	var repair_cnt: int = 0
	var no_cargo_cnt: int = 0
	for fl_item in fleets_out:
		var fd: Dictionary = fl_item as Dictionary
		if bool(fd.get("can_assign", false)):
			has_assignable = true
		elif String(fd.get("reason", "")) == "船隊維修中":
			repair_cnt += 1
		elif String(fd.get("reason", "")) == "無可用貨艙":
			no_cargo_cnt += 1
	var block_reason: String = ""
	if src_plan.is_empty():
		block_reason = "查無可用特產採購港（請先確認缺料項目或港口情報）"
	elif fleets_out.is_empty():
		block_reason = "本號暫無任何船隊，請先於船塢購船後再指派採購"
	elif not has_assignable:
		if repair_cnt == fleets_out.size():
			block_reason = "所有船隊皆在船塢維修中，暫無法指派採購"
		elif no_cargo_cnt == fleets_out.size():
			block_reason = "所有船隊皆無可用貨艙容量，暫無法指派採購"
		else:
			block_reason = "目前所有船隊皆無法指派採購（維修中或無貨艙）"
	var wh_note: String = ""
	if not has_wh:
		wh_note = "提示：%s尚未設本號商棧，返港後將改售入本港急單市集" % node_name_zh(target_city_id)
	return {
		"ok": true,
		"target_city_id": target_city_id,
		"target_city_name_zh": node_name_zh(target_city_id),
		"target_has_warehouse": has_wh,
		"has_assignable_fleet": has_assignable,
		"block_reason": block_reason,
		"warehouse_note": wh_note,
		"needed_summary_text": "、".join(parts) if not parts.is_empty() else "無缺料",
		"source_plan": src_plan,
		"fleets": fleets_out,
	}


func assign_fleet_procurement_route(
		fleet_id: String,
		target_city_id: String,
		needed_materials_units: Dictionary,
		purpose_label: String = "營建備料") -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "世界尚未初始化", "message": "世界尚未初始化"}
	var fl: Fleet.FleetInstance = _resolve_player_fleet_for_autoroute(fleet_id)
	if fl == null:
		return {"ok": false, "error": "找不到指定船隊", "message": "找不到指定船隊"}
	var src_plan: Array = _build_procurement_source_plan(target_city_id, needed_materials_units)
	if src_plan.is_empty():
		return {"ok": false, "error": "查無可用特產採購港", "message": "查無可用特產採購港"}

	# Backup existing route into saved templates without losing player setup
	var backup_tpl_name: String = ""
	var prev_ar: Variant = _world.get_player_auto_route(fleet_id)
	if prev_ar != null:
		var prev_spec: Dictionary = build_fleet_auto_route_ui_data(fleet_id, false)
		var prev_stops: Array = prev_spec.get("stops", []) as Array
		if prev_stops.size() >= AutoRoute.MIN_ROUTE_STOPS:
			backup_tpl_name = "備料前原線・%s" % fleet_display_name(fl)
			save_auto_route_template(backup_tpl_name, prev_spec)

	# Group actions by source port preserving shortest-distance visit order
	var stop_order: Array = []
	var actions_by_port: Dictionary = {}
	for entry_v in src_plan:
		var entry: Dictionary = entry_v
		var pid: String = String(entry["city_id"])
		var gid: String = String(entry["good_id"])
		var qu: int = int(entry["qty_units"])
		if not actions_by_port.has(pid):
			actions_by_port[pid] = []
			stop_order.append(pid)
		(actions_by_port[pid] as Array).append({
			"action_type": AutoRoute.ACTION_BUY_FROM_MARKET,
			"good_id": gid,
			"mode": AutoRoute.ACTION_MODE_FIXED,
			"qty_units": qu,
			"price_limit_text": "",
		})

	var ui_stops: Array = []
	var stop_names: Array = []
	var target_has_wh: bool = _world.has_player_warehouse(target_city_id, _player_id)
	for pid_v in stop_order:
		var pid_s: String = String(pid_v)
		ui_stops.append({
			"port_id": pid_s,
			"actions": actions_by_port[pid_s],
		})
		stop_names.append(node_name_zh(pid_s))

	var return_actions: Array = []
	var gids_ret: Array = needed_materials_units.keys()
	gids_ret.sort()
	for gid_r_v in gids_ret:
		var gid_r: String = String(gid_r_v)
		var qu_r: int = int(needed_materials_units[gid_r_v])
		if qu_r <= 0:
			continue
		if target_has_wh:
			return_actions.append({
				"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE,
				"good_id": gid_r,
				"mode": AutoRoute.ACTION_MODE_FULL,
				"unlimited_qty": true,
			})
		else:
			return_actions.append({
				"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
				"good_id": gid_r,
				"mode": AutoRoute.ACTION_MODE_FULL,
				"unlimited_qty": true,
				"price_limit_text": "",
			})

	ui_stops.append({
		"port_id": target_city_id,
		"actions": return_actions,
	})
	var route_spec: Dictionary = {
		"route_name": "%s・%s" % [purpose_label, node_name_zh(target_city_id)],
		"enabled": true,
		"auto_repair_enabled": true,
		"stops": ui_stops,
	}
	var save_res: Dictionary = execute_save_player_auto_route(fleet_id, route_spec)
	if not bool(save_res.get("ok", false)):
		return save_res

	var src_txt: String = "、".join(stop_names)
	var msg: String = ""
	if not backup_tpl_name.is_empty():
		msg = "已自動備份原航線至範本並派往%s採購缺料；貨卸%s商棧後工地與船塢將每日自動領料" % [src_txt, node_name_zh(target_city_id)]
	else:
		msg = "已指派%s前往%s採購缺料；貨卸%s商棧後工地與船塢將每日自動領料" % [fleet_display_name(fl), src_txt, node_name_zh(target_city_id)]
	if not target_has_wh:
		msg = msg.replace("貨卸%s商棧後工地與船塢將每日自動領料" % node_name_zh(target_city_id), "返抵%s後將自動賣入急單市集" % node_name_zh(target_city_id))
	return {
		"ok": true,
		"error": "",
		"message": msg,
		"backup_template_name": backup_tpl_name,
		"stop_names": stop_names,
	}


func estimate_workshop_build_profitability(city_id: String, good_id: String) -> Dictionary:
	if _world == null or not is_ready() or city_id.is_empty() or good_id.is_empty():
		return {"ok": false, "error": "世界尚未初始化"}
	var sim: SingleCitySimulation = _world.get_city(city_id)
	if sim == null:
		return {"ok": false, "error": "找不到指定港口"}
	var res_opts: Dictionary = _world.list_player_buildable_workshops(player_account_ref(), city_id)
	var opt: Dictionary = {}
	if bool(res_opts.get("ok", false)):
		for ov in (res_opts.get("options", []) as Array):
			var od: Dictionary = ov
			if String(od.get("output_good_id", "")) == good_id:
				opt = od
				break
	if opt.is_empty():
		return {"ok": false, "error": "查無對應工坊配方"}

	var mkt: Market = sim.market()
	var pa_ref: Array = player_account_ref()
	var m_scale: int = maxi(1, money_scale())
	var qs: int = maxi(1, qty_scale())
	var out_raw: int = int(opt.get("full_output_qty_raw", 0))
	var wcls: int = int(opt.get("worker_class", Settlement.ResidentClass.POOR))
	var req_workers: int = int(opt.get("max_workers", DEFAULT_WORKSHOP_WORKERS))
	var lr_raw: int = int(opt.get("daily_land_rent_raw", 0))

	var t_eff_if: PackedInt64Array = mkt.effective_trade_tax_rate(pa_ref)
	var t_eff_bf: Array = BigFrac.from_int_frac(t_eff_if) if not t_eff_if.is_empty() else BigFrac.zero()
	var out_px_if: PackedInt64Array = mkt.current_price(good_id)
	var out_px_bf: Array = BigFrac.from_int_frac(out_px_if) if not out_px_if.is_empty() else BigFrac.zero()
	var rev_bf: Array = BigFrac.mul(BigFrac.make_ints(out_raw, qs), out_px_bf)

	var inp_cost_bf: Array = BigFrac.zero()
	for pair_v in (opt.get("full_input_demands", []) as Array):
		if pair_v is Array and (pair_v as Array).size() >= 2:
			var ig: String = String((pair_v as Array)[0])
			var iq_raw: int = int((pair_v as Array)[1])
			var ig_px_if: PackedInt64Array = mkt.current_price(ig)
			var ig_px_bf: Array = BigFrac.from_int_frac(ig_px_if) if not ig_px_if.is_empty() else BigFrac.zero()
			inp_cost_bf = BigFrac.add(inp_cost_bf, BigFrac.mul(BigFrac.make_ints(iq_raw, qs), ig_px_bf))
	var inp_taxed_bf: Array = BigFrac.mul(inp_cost_bf, BigFrac.add(BigFrac.one(), t_eff_bf))

	var sim_cfg: Dictionary = sim.config()
	var wages_map: Dictionary = sim_cfg.get("wages_by_class", {}) as Dictionary
	var w_unit_v: Variant = wages_map.get(wcls, wages_map.get(str(wcls), null))
	var w_unit_bf: Array = BigFrac.zero()
	if w_unit_v is Array and (w_unit_v as Array).size() == 2:
		w_unit_bf = w_unit_v as Array
	elif w_unit_v is PackedInt64Array and not (w_unit_v as PackedInt64Array).is_empty():
		w_unit_bf = BigFrac.from_int_frac(w_unit_v as PackedInt64Array)
	elif w_unit_v is int:
		w_unit_bf = BigFrac.make_ints(int(w_unit_v), m_scale)
	var wage_bf: Array = BigFrac.mul(BigFrac.from_int(req_workers), w_unit_bf)
	var rent_bf: Array = BigFrac.make_ints(lr_raw, m_scale)
	var net_bf: Array = BigFrac.sub(BigFrac.sub(BigFrac.sub(rev_bf, inp_taxed_bf), wage_bf), rent_bf)
	var net_raw: int = Pricing.big_frac_to_money_raw(net_bf, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	var is_prof: bool = (net_raw >= 0)
	var abs_txt: String = format_money_raw(absi(net_raw), HUD_SILVER_DECIMALS)

	# Compute unified employable labor pool (poor + middle + elite; rich do not work)
	var pops: Dictionary = sim.populations()
	var l_per_res: int = maxi(1, int(sim_cfg.get("labor_per_employable_resident", 1)))
	var employable: int = (
		int(pops.get(Settlement.ResidentClass.POOR, 0))
		+ int(pops.get(Settlement.ResidentClass.MIDDLE, 0))
		+ int(pops.get(Settlement.ResidentClass.ELITE, 0))
	) * l_per_res
	var used_labor: int = 0
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if not ws.is_mothballed:
			used_labor += ws.active_workers
	var idle_w: int = maxi(0, employable - used_labor)
	var wcls_zh: String = String(WORKER_CLASS_NAMES.get(wcls, "貧民"))
	var has_enough: bool = (idle_w >= req_workers)
	var sum_txt: String = (
		"本地現價日淨利：約每日 +%s 兩" % abs_txt
		if is_prof
		else "本地現價日虧 -%s 兩（須外運或待漲）" % abs_txt
	)
	var labor_txt: String = (
		"需工匠 %d 人（本港待業市民 %d 人）" % [req_workers, idle_w]
		if has_enough
		else "待業市民不足（需 %d 人，現有 %d 人），宜增建民居並備足糧鹽吸納流民" % [req_workers, idle_w]
	)
	return {
		"ok": true,
		"daily_net_raw": net_raw,
		"daily_net_text": ("+" if is_prof else "-") + abs_txt,
		"is_profitable": is_prof,
		"worker_class": str(wcls),
		"worker_class_zh": wcls_zh,
		"required_workers": req_workers,
		"idle_workers": idle_w,
		"has_enough_workers": has_enough,
		"summary_text": sum_txt,
		"labor_text": labor_txt,
	}


func list_valid_build_placements(
		city_id: String,
		kind: String,
		sub_id: String = "",
		_facing: String = "sw") -> Array:
	var out: Array = []
	if _world == null or not is_ready() or city_id.is_empty() or kind.is_empty():
		return out
	var g: Variant = _world.city_grid_of(city_id)
	if g == null:
		return out
	var grid: CityGrid.PortCityGridState = g as CityGrid.PortCityGridState
	if grid == null:
		return out
	var eff_good: String = sub_id if kind == "workshop" else ""
	if kind == "warehouse":
		var wq: Dictionary = _world.quote_establish_player_warehouse(player_account_ref(), city_id)
		if bool(wq.get("already_exists", false)):
			return out
	elif kind == "workshop":
		var sim_w: SingleCitySimulation = _world.get_city(city_id)
		if sim_w == null or not sim_w.specialty_goods().has(eff_good):
			return out

	var tpl: Dictionary = grid.template
	var cols: int = int(tpl.get("cols", 0))
	var rows: int = int(tpl.get("rows", 0))
	var rules_d: Dictionary = grid.rules
	var policy: String = String(rules_d.get("workshop_zone_policy", "all_zones"))
	var light_goods: Dictionary = tpl.get("light_industry_goods", {}) as Dictionary
	var ws_stage: int = grid.wall_stage
	var w: int = 2
	var h: int = 2
	for gy in range(rows - h + 1):
		for gx in range(cols - w + 1):
			var valid: bool = true
			for dy in range(h):
				for dx in range(w):
					if not grid.is_cell_blocked_for_building(gx + dx, gy + dy).is_empty():
						valid = false
						break
					var cz: String = CityGrid.zone_of_cell(tpl, gx + dx, gy + dy)
					if not CityGrid.is_workshop_allowed_in_zone(kind, eff_good, cz, ws_stage, policy, light_goods):
						valid = false
						break
				if not valid:
					break
			if valid:
				out.append({"gx": gx, "gy": gy, "w": w, "h": h})
	return out


# ---------------------------------------------------------------- G34A 海運機動與大帳房／商情薄門面

func is_chokepoint_node(node_id: String) -> bool:
	if _world == null or node_id.is_empty():
		return false
	var sc: SeaChart = _world.sea_chart()
	if sc == null:
		return false
	return sc.is_chokepoint(node_id)


func queue_player_fleet_departure(fleet_id: String, destination_id: String, waypoints: Array = []) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "world_not_ready"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return {"ok": false, "error": "fleet_not_found"}
	var p_ref: Array = player_account_ref()
	if fl.owner_account_ref.size() < 2 or String(fl.owner_account_ref[0]) != String(p_ref[0]) or String(fl.owner_account_ref[1]) != String(p_ref[1]):
		return {"ok": false, "error": "ownership_mismatch"}
	return _world.queue_fleet_departure(fleet_id, destination_id, waypoints)


func cancel_player_fleet_queued_departure(fleet_id: String) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "world_not_ready"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return {"ok": false, "error": "fleet_not_found"}
	var p_ref: Array = player_account_ref()
	if fl.owner_account_ref.size() < 2 or String(fl.owner_account_ref[0]) != String(p_ref[0]) or String(fl.owner_account_ref[1]) != String(p_ref[1]):
		return {"ok": false, "error": "ownership_mismatch"}
	return _world.clear_queued_fleet_departure(fleet_id)


func preview_player_fleet_reroute(fleet_id: String, target_node_id: String, waypoints: Array = []) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "world_not_ready"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return {"ok": false, "error": "fleet_not_found"}
	var p_ref: Array = player_account_ref()
	if fl.owner_account_ref.size() < 2 or String(fl.owner_account_ref[0]) != String(p_ref[0]) or String(fl.owner_account_ref[1]) != String(p_ref[1]):
		return {"ok": false, "error": "ownership_mismatch"}
	return _world.preview_mid_voyage_reroute(fleet_id, target_node_id, waypoints)


func reroute_player_sailing_fleet(fleet_id: String, target_node_id: String, waypoints: Array = []) -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "world_not_ready"}
	var fl: Fleet.FleetInstance = _world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return {"ok": false, "error": "fleet_not_found"}
	var p_ref: Array = player_account_ref()
	if fl.owner_account_ref.size() < 2 or String(fl.owner_account_ref[0]) != String(p_ref[0]) or String(fl.owner_account_ref[1]) != String(p_ref[1]):
		return {"ok": false, "error": "ownership_mismatch"}
	return _world.reroute_sailing_fleet(fleet_id, target_node_id, waypoints)


func build_player_finance_2_data(period_id: String = "days_30", history_metric_id: String = "total_net_worth_raw") -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "world_not_ready"}
	var acct: Accounting = _world.accounting_engine()
	if acct == null:
		return {"ok": false, "error": "accounting_unavailable"}
	var p_ref: Array = player_account_ref()
	var div_pnl: Dictionary = acct.query_player_division_pnl(period_id)
	var reg_pnl: Dictionary = acct.query_player_regional_pnl(period_id)
	var hist: Dictionary = acct.query_player_history_series(history_metric_id, period_id)
	if history_metric_id == "total_net_worth_raw":
		var nw_live_snap: Dictionary = acct.compute_account_net_worth_snapshot(_world, p_ref)
		if not nw_live_snap.is_empty():
			var live_val: int = int(nw_live_snap.get("total_net_worth_raw", 0))
			var live_day: int = _world.current_day()
			var pts_live: Array = (hist.get("points", []) as Array).duplicate(true)
			if not pts_live.is_empty() and int((pts_live[pts_live.size() - 1] as Dictionary).get("day", -1)) == live_day:
				pts_live[pts_live.size() - 1] = {"day": live_day, "value": live_val}
			else:
				pts_live.append({"day": live_day, "value": live_val})
			hist = hist.duplicate(true)
			hist["points"] = pts_live
			if pts_live.size() >= 1:
				var s_v: int = int((pts_live[0] as Dictionary).get("value", live_val))
				hist["start_value"] = s_v
				hist["end_value"] = live_val
				hist["delta_value"] = live_val - s_v
	var fleets: Array = acct.query_player_fleet_performance(period_id, p_ref)
	var workshops: Array = acct.query_player_workshop_groups(period_id, p_ref)
	var housings: Array = acct.query_player_housing_summary(_world, p_ref, period_id)
	return {
		"ok": true,
		"period_id": period_id,
		"history_metric_id": history_metric_id,
		"history_series": hist,
		"total_pnl": div_pnl.get("total", {}),
		"divisions": div_pnl.get("divisions", {}),
		"fleet_details": fleets,
		"workshop_details": workshops,
		"housing_details": housings,
		"regional_ports": reg_pnl.get("ports", {}),
		"cross_sea_shared": reg_pnl.get("cross_sea_shared", {}),
		"division_reconcile": acct.verify_player_division_reconciliation(p_ref, period_id),
		"regional_reconcile": acct.verify_player_regional_reconciliation(p_ref, period_id),
	}


func has_shown_five_year_review() -> bool:
	return bool(_milestone_review_flags.get("day_1800_shown", false))


func mark_five_year_review_shown() -> void:
	_milestone_review_flags["day_1800_shown"] = true


func build_five_year_review_summary() -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false}
	var acct: Accounting = _world.accounting_engine()
	var nw_raw: int = 0
	var cash_raw: int = 0
	if acct != null:
		var nw_snap: Dictionary = acct.compute_account_net_worth_snapshot(_world, player_account_ref())
		nw_raw = int(nw_snap.get("total_net_worth_raw", 0))
		cash_raw = int(nw_snap.get("cash_raw", 0))
	var rank_snap: Dictionary = build_merchant_ranking_data(MERCHANT_PERIOD_ALL, MERCHANT_SORT_WEALTH)
	var player_rank: int = 0
	var total_firms: int = (rank_snap.get("rows", []) as Array).size()
	for rr_v in (rank_snap.get("rows", []) as Array):
		if rr_v is Dictionary and bool((rr_v as Dictionary).get("is_player", false)):
			player_rank = int((rr_v as Dictionary).get("rank", 0))
			break
	var rep_d: Dictionary = build_accounting_report_data()
	var pl: Dictionary = rep_d.get("player_ledger", {}) as Dictionary
	return {
		"ok": true,
		"day": _world.current_day(),
		"firm_name": _player_display_name,
		"net_worth_text": "%s 兩" % format_money_raw(nw_raw, 2),
		"cash_text": "%s 兩" % format_money_raw(cash_raw, 2),
		"rank": player_rank,
		"total_firms": total_firms,
		"fleet_count": int(pl.get("fleet_count", 0)),
		"ship_count": int(pl.get("ship_count", 0)),
		"warehouse_count": int(pl.get("warehouse_count", 0)),
		"workshop_count": int(pl.get("workshop_count", 0)),
		"housing_count": int(pl.get("housing_count", 0)),
	}


func build_filtered_private_intel_view(good_id: String, selected_port_ids: Array = [], period_id: String = "days_30") -> Dictionary:
	if _world == null or not is_ready():
		return {"ok": false, "error": "world_not_ready"}
	var bms: BrokerMacroStats = _world.broker_macro_stats()
	if bms == null:
		return {"ok": false, "error": "broker_macro_stats_unavailable"}
	var eff_ports: Array = selected_port_ids.duplicate()
	if eff_ports.is_empty():
		for cid_v in _world.list_city_ids():
			eff_ports.append(String(cid_v))
	var summary: Dictionary = bms.query_filtered_player_summary(_world, good_id, eff_ports, period_id).duplicate(true)
	var bi_v: Variant = _built.get("broker_intel", null)
	if bi_v is BrokerIntel and int(summary.get("valid_port_count", 0)) < eff_ports.size():
		var m_scale_i: int = maxi(1, money_scale())
		var q_scale_i: int = maxi(1, qty_scale())
		var cur_tick_i: int = _world.current_tick()
		var tpd_i: int = maxi(1, ticks_per_day())
		var valid_cnt: int = 0
		var sum_px: int = 0
		var prod_sum: int = 0
		var cons_sum: int = 0
		var min_pid: String = ""
		var min_px: int = -1
		var max_pid: String = ""
		var max_px: int = -1
		var oldest_age: int = -1
		var ref_px: int = int(summary.get("ref_price_raw", 0))
		for cid_v in eff_ports:
			var cid: String = String(cid_v)
			var sim: SingleCitySimulation = _world.get_city(cid)
			if sim == null:
				continue
			var intel: Dictionary = _get_best_broker_intel_snapshot(cid)
			var px_bf: Array = []
			var p_raw: int = 0
			var c_raw: int = 0
			var age_d: int = 0
			if bool(intel.get("is_live", false)):
				px_bf = BigFrac.from_int_frac(sim.market().current_price(good_id))
				var lp_map: Dictionary = sim.active_daily_production_by_good()
				if lp_map.has(good_id):
					var lpv: Variant = lp_map[good_id]
					if lpv is Array:
						p_raw = BigFrac.round_half_to_even_int(BigFrac.mul(lpv as Array, BigFrac.from_int(q_scale_i)))
					elif lpv is PackedInt64Array:
						p_raw = BigFrac.round_half_to_even_int(BigFrac.mul(BigFrac.from_int_frac(lpv as PackedInt64Array), BigFrac.from_int(q_scale_i)))
				var dc_v: Variant = sim.market().daily_consumption.get(good_id, null)
				if dc_v is PackedInt64Array:
					c_raw = BigFrac.round_half_to_even_int(BigFrac.mul(BigFrac.from_int_frac(dc_v as PackedInt64Array), BigFrac.from_int(q_scale_i)))
			else:
				var snap: TraderIntel.CityMarketIntel = intel.get("snap", null) as TraderIntel.CityMarketIntel
				if snap == null:
					continue
				px_bf = snap.current_price_big(good_id)
				var lp_bf: Array = snap.local_production_of(good_id)
				if not lp_bf.is_empty():
					p_raw = BigFrac.round_half_to_even_int(BigFrac.mul(lp_bf, BigFrac.from_int(q_scale_i)))
				var tc_bf: Array = snap.true_consumption_of(good_id)
				if not tc_bf.is_empty():
					c_raw = BigFrac.round_half_to_even_int(BigFrac.mul(tc_bf, BigFrac.from_int(q_scale_i)))
				age_d = maxi(0, cur_tick_i - snap.observed_tick) / tpd_i
			if px_bf.is_empty():
				continue
			var px_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(px_bf, BigFrac.from_int(m_scale_i)))
			if px_raw < 0:
				continue
			valid_cnt += 1
			sum_px += px_raw
			prod_sum += p_raw
			cons_sum += c_raw
			if min_pid.is_empty() or px_raw < min_px:
				min_pid = cid
				min_px = px_raw
			if max_pid.is_empty() or px_raw > max_px:
				max_pid = cid
				max_px = px_raw
			if oldest_age < 0 or age_d > oldest_age:
				oldest_age = age_d
		if valid_cnt > 0:
			var avg_px: int = (sum_px + valid_cnt / 2) / valid_cnt
			var has_sp: bool = (valid_cnt >= 2 and not min_pid.is_empty() and not max_pid.is_empty() and max_pid != min_pid and max_px > min_px)
			var spread_raw: int = (max_px - min_px) if has_sp else 0
			var spread_cell: int = 0
			if has_sp:
				var sp_if: PackedInt64Array = good_cargo_space(good_id)
				if sp_if.size() >= 2 and int(sp_if[0]) > 0:
					spread_cell = (spread_raw * int(sp_if[1]) + int(sp_if[0]) / 2) / int(sp_if[0])
			summary["selected_port_count"] = eff_ports.size()
			summary["valid_port_count"] = valid_cnt
			summary["avg_price_raw"] = avg_px
			summary["avg_vs_ref_pct"] = (((avg_px - ref_px) * 100 + ref_px / 2) / ref_px) if ref_px > 0 else 0
			summary["daily_prod_sum_raw"] = prod_sum
			summary["daily_cons_sum_raw"] = cons_sum
			summary["daily_net_balance_raw"] = prod_sum - cons_sum
			summary["has_spread"] = has_sp
			summary["min_port_id"] = min_pid if has_sp else ""
			summary["min_price_raw"] = min_px if has_sp else -1
			summary["max_port_id"] = max_pid if has_sp else ""
			summary["max_price_raw"] = max_px if has_sp else -1
			summary["spread_raw"] = spread_raw
			summary["spread_per_cell_raw"] = spread_cell
			summary["oldest_intel_age_days"] = oldest_age
			summary["uses_baseline_snapshot"] = true
	return {
		"ok": true,
		"good_id": good_id,
		"period_id": period_id,
		"selected_port_ids": eff_ports,
		"series": bms.query_filtered_player_series(good_id, eff_ports, period_id),
		"summary": summary,
	}


# =============================================================================
# G40-P1 《商號立業手帖》兩冊八印里程碑狀態機（純整數／零白銀獎勵／自動回溯補印）
# =============================================================================

const BOOKLET_VOL1_IDS: PackedStringArray = [
	"first_foreign_profit",
	"net_worth_35k",
	"second_ship_or_route",
	"foreign_warehouse",
]
const BOOKLET_VOL2_IDS: PackedStringArray = [
	"first_workshop",
	"three_fleets",
	"first_monopoly_title",
	"top3_merchant",
]


func _founding_booklet_rules() -> Dictionary:
	var r: Variant = _defaults.get("founding_booklet_rules", null)
	if r is Dictionary:
		return r as Dictionary
	return {
		"net_worth_growth_target_taels": 15000,
		"ship_count_target": 2,
		"auto_route_count_target": 1,
		"foreign_warehouse_target": 1,
		"workshop_count_target": 1,
		"fleet_count_target": 3,
		"market_share_title_target": 1,
		"merchant_rank_target": 3,
	}


func _empty_booklet_record() -> Dictionary:
	return {
		"achieved": false,
		"achieved_day": -1,
		"achieved_tick": -1,
		"achieved_era_date": "",
	}


func _init_founding_booklet_state(saved_v: Variant) -> void:
	_booklet_first_foreign_profit_flag = false
	_booklet_last_new_achieved_ids.clear()
	var recs: Dictionary = {}
	for mid in BOOKLET_VOL1_IDS:
		recs[mid] = _empty_booklet_record()
	for mid in BOOKLET_VOL2_IDS:
		recs[mid] = _empty_booklet_record()
	var init_nw_raw: int = _current_player_net_worth_raw()
	_founding_booklet_state = {
		"collapsed": false,
		"active_volume": 1,
		"volume2_unlocked": false,
		"initial_net_worth_raw": init_nw_raw,
		"records": recs,
	}
	if not (saved_v is Dictionary):
		return
	var sd: Dictionary = saved_v as Dictionary
	_founding_booklet_state["collapsed"] = bool(sd.get("collapsed", false))
	_founding_booklet_state["volume2_unlocked"] = bool(sd.get("volume2_unlocked", false))
	if sd.has("initial_net_worth_raw"):
		_founding_booklet_state["initial_net_worth_raw"] = int(sd.get("initial_net_worth_raw", init_nw_raw))
	var av: int = int(sd.get("active_volume", 1))
	_founding_booklet_state["active_volume"] = 2 if (av == 2 and bool(_founding_booklet_state["volume2_unlocked"])) else 1
	_booklet_first_foreign_profit_flag = bool(sd.get("first_foreign_profit_flag", false))
	var s_recs_v: Variant = sd.get("records", null)
	if s_recs_v is Dictionary:
		var s_recs: Dictionary = s_recs_v as Dictionary
		for mid_k in recs.keys():
			var item_v: Variant = s_recs.get(mid_k, null)
			if item_v is Dictionary:
				var it: Dictionary = item_v as Dictionary
				recs[mid_k] = {
					"achieved": bool(it.get("achieved", false)),
					"achieved_day": int(it.get("achieved_day", -1)),
					"achieved_tick": int(it.get("achieved_tick", -1)),
					"achieved_era_date": String(it.get("achieved_era_date", "")),
				}


func _founding_booklet_save_state() -> Dictionary:
	if _founding_booklet_state.is_empty():
		_init_founding_booklet_state(null)
	var out: Dictionary = _founding_booklet_state.duplicate(true)
	out["first_foreign_profit_flag"] = _booklet_first_foreign_profit_flag
	return out


func set_founding_booklet_collapsed(val: bool) -> void:
	if _founding_booklet_state.is_empty():
		_init_founding_booklet_state(null)
	_founding_booklet_state["collapsed"] = val


func set_founding_booklet_active_volume(vol: int) -> bool:
	if _founding_booklet_state.is_empty():
		_init_founding_booklet_state(null)
	if vol == 2 and not bool(_founding_booklet_state.get("volume2_unlocked", false)):
		return false
	_founding_booklet_state["active_volume"] = 2 if vol == 2 else 1
	return true


func get_founding_booklet_state_summary() -> Dictionary:
	if _founding_booklet_state.is_empty():
		_init_founding_booklet_state(null)
	return _founding_booklet_state.duplicate(true)


func _player_port_gross_profit_raw(city_id: String) -> int:
	if _world == null or city_id.is_empty():
		return 0
	var acc: Accounting = _world.accounting_engine()
	if acc == null:
		return 0
	var reg: Dictionary = acc.query_player_regional_pnl(Accounting.PERIOD_ALL_TIME)
	var ports: Dictionary = reg.get("ports", {}) as Dictionary if (reg.get("ports", null) is Dictionary) else {}
	var pb_v: Variant = ports.get(city_id, null)
	if pb_v is Dictionary:
		return int((pb_v as Dictionary).get("gross_profit_raw", 0))
	return 0


func _record_foreign_sell_profit_check(city_id: String, gp_before_raw: int) -> void:
	if city_id.is_empty() or city_id == _player_home_port_id:
		return
	var gp_after: int = _player_port_gross_profit_raw(city_id)
	if gp_after > gp_before_raw:
		_booklet_first_foreign_profit_flag = true


func _booklet_has_foreign_profit() -> bool:
	if _booklet_first_foreign_profit_flag:
		return true
	if _world == null or _world.accounting_engine() == null:
		return false
	var reg: Dictionary = _world.accounting_engine().query_player_regional_pnl(Accounting.PERIOD_ALL_TIME)
	var ports: Dictionary = reg.get("ports", {}) as Dictionary if (reg.get("ports", null) is Dictionary) else {}
	for cid_v in ports.keys():
		var cid: String = String(cid_v)
		if cid == _player_home_port_id:
			continue
		var pb: Dictionary = ports[cid_v] as Dictionary
		if int(pb.get("sales_revenue_raw", 0)) > 0 and int(pb.get("gross_profit_raw", 0)) > 0:
			_booklet_first_foreign_profit_flag = true
			return true
	return false


func _current_player_net_worth_raw() -> int:
	if _world == null or _world.accounting_engine() == null:
		return 0
	var nw_snap: Dictionary = _world.accounting_engine().compute_account_net_worth_snapshot(_world, player_account_ref())
	return int(nw_snap.get("total_net_worth_raw", 0))


func _booklet_milestone_catalog(rules: Dictionary, nw_target_raw: int = -1) -> Dictionary:
	var growth_taels: int = int(rules.get("net_worth_growth_target_taels", 15000))
	var m_scale: int = maxi(1, money_scale())
	var eff_target_raw: int = nw_target_raw if nw_target_raw >= 0 else growth_taels * m_scale
	var ship_target: int = int(rules.get("ship_count_target", 2))
	var fleet_target: int = int(rules.get("fleet_count_target", 3))
	var rank_target: int = int(rules.get("merchant_rank_target", 3))
	return {
		"first_foreign_profit": {
			"volume": 1,
			"title": "首開利市",
			"desc": "於非母港完成首筆獲利成交",
		},
		"net_worth_35k": {
			"volume": 1,
			"title": "初積本錢",
			"desc": "商號淨資產達 %s 兩（較開局成長 %s.00 兩）" % [
				format_money_raw(eff_target_raw, HUD_SILVER_DECIMALS),
				format_int_comma(growth_taels),
			],
		},
		"second_ship_or_route": {
			"volume": 1,
			"title": "舟楫成行",
			"desc": "擁有第 %d 艘船或建立首條自動航線" % ship_target,
		},
		"foreign_warehouse": {
			"volume": 1,
			"title": "異港立棧",
			"desc": "於母港以外港口開設首座自有商棧",
		},
		"first_workshop": {
			"volume": 2,
			"title": "開坊置產",
			"desc": "落成首座自有工坊",
		},
		"three_fleets": {
			"volume": 2,
			"title": "商隊成軍",
			"desc": "同時營運 %d 支以上船隊" % fleet_target,
		},
		"first_monopoly_title": {
			"volume": 2,
			"title": "初登貨殖",
			"desc": "奪得首枚貨殖尊號（單城、商圈或天下任一）",
		},
		"top3_merchant": {
			"volume": 2,
			"title": "名震海疆",
			"desc": "躋身天下商號榜前 %d 名" % rank_target,
		},
	}


func evaluate_founding_booklet(silent_backfill: bool = false) -> Dictionary:
	if _founding_booklet_state.is_empty():
		_init_founding_booklet_state(null)
	var rules: Dictionary = _founding_booklet_rules()
	var recs: Dictionary = _founding_booklet_state["records"] as Dictionary
	var newly_achieved: Array[String] = []
	var vol2_just_unlocked: bool = false

	var m_scale: int = maxi(1, money_scale())
	var growth_target_raw: int = int(rules.get("net_worth_growth_target_taels", 15000)) * m_scale
	var init_nw_raw: int = int(_founding_booklet_state.get("initial_net_worth_raw", 0))
	if init_nw_raw <= 0 and _world != null and is_ready():
		init_nw_raw = _current_player_net_worth_raw()
		_founding_booklet_state["initial_net_worth_raw"] = init_nw_raw
	var nw_target_raw: int = init_nw_raw + growth_target_raw
	var catalog: Dictionary = _booklet_milestone_catalog(rules, nw_target_raw)
	var ship_target: int = int(rules.get("ship_count_target", 2))
	var route_target: int = int(rules.get("auto_route_count_target", 1))
	var wh_target: int = int(rules.get("foreign_warehouse_target", 1))
	var ws_target: int = int(rules.get("workshop_count_target", 1))
	var fleet_target: int = int(rules.get("fleet_count_target", 3))
	var rank_target: int = int(rules.get("merchant_rank_target", 3))

	var cur_nw_raw: int = 0
	var total_rev_raw: int = 0
	var ship_cnt: int = 0
	var fleet_cnt: int = 0
	var ws_cnt: int = 0
	var auto_route_cnt: int = 0
	var foreign_wh_cnt: int = 0
	var has_title: bool = false
	var title_text: String = "暫無尊號"
	var player_rank: int = 0
	var has_foreign_profit: bool = false

	if _world != null and is_ready():
		var acc: Accounting = _world.accounting_engine()
		if acc != null:
			var nw_snap: Dictionary = acc.compute_account_net_worth_snapshot(_world, player_account_ref())
			cur_nw_raw = int(nw_snap.get("total_net_worth_raw", 0))
			ship_cnt = int(nw_snap.get("ship_count", 0))
			fleet_cnt = int(nw_snap.get("fleet_count", 0))
			ws_cnt = int(nw_snap.get("workshop_count", 0))
			var pb: Accounting.PnLBucket = acc.account_bucket_of(player_account_ref())
			if pb != null:
				total_rev_raw = pb.total_revenue_raw()
		for fl_v in all_player_fleets():
			var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
			if fl != null and _world.get_player_auto_route(fl.fleet_id) != null:
				auto_route_cnt += 1
		for cid_v in _world.list_city_ids():
			var cid: String = String(cid_v)
			if cid != _player_home_port_id and player_has_warehouse_at(cid):
				foreign_wh_cnt += 1
		has_foreign_profit = _booklet_has_foreign_profit()
		var owner_key: String = MarketShare.canonical_owner_key(player_account_ref())
		var t_summ: Dictionary = _world.get_merchant_title_summary(owner_key)
		var h_tier: String = String(t_summ.get("highest_tier", "none"))
		if h_tier in ["city", "circle", "world"]:
			has_title = true
			title_text = _sanitize_no_slash_pipe(String(t_summ.get("display_title", "已獲尊號")))
		var rank_d: Dictionary = build_merchant_ranking_data(MERCHANT_PERIOD_YEAR, MERCHANT_SORT_WEALTH)
		player_rank = int(rank_d.get("player_rank", 0))

	var cur_day: int = int(_world.current_day()) if _world != null else 0
	var cur_tick: int = int(_world.current_tick()) if _world != null else 0
	var cur_era: String = format_era_date_short() if _world != null else ""
	var nw_gap_raw: int = maxi(0, nw_target_raw - cur_nw_raw)
	var v2_unlocked_now: bool = bool(_founding_booklet_state.get("volume2_unlocked", false))
	var top3_eligible: bool = v2_unlocked_now and cur_day >= 1 and total_rev_raw > 0

	var met_map: Dictionary = {
		"first_foreign_profit": has_foreign_profit,
		"net_worth_35k": cur_nw_raw >= nw_target_raw,
		"second_ship_or_route": (ship_cnt >= ship_target) or (auto_route_cnt >= route_target),
		"foreign_warehouse": foreign_wh_cnt >= wh_target,
		"first_workshop": ws_cnt >= ws_target,
		"three_fleets": fleet_cnt >= fleet_target,
		"first_monopoly_title": has_title,
		"top3_merchant": top3_eligible and (player_rank >= 1 and player_rank <= rank_target),
	}
	var prog_map: Dictionary = {
		"first_foreign_profit": "已完成首筆異港獲利" if has_foreign_profit else "尚未完成異港獲利賣出",
		"net_worth_35k": (
			"目前淨資產 %s 兩" % format_money_raw(cur_nw_raw, HUD_SILVER_DECIMALS)
			if cur_nw_raw >= nw_target_raw
			else "目前淨資產 %s 兩（尚差 %s 兩）" % [
				format_money_raw(cur_nw_raw, HUD_SILVER_DECIMALS),
				format_money_raw(nw_gap_raw, HUD_SILVER_DECIMALS),
			]
		),
		"second_ship_or_route": "目前船隻（%d）　航線（%d）" % [ship_cnt, auto_route_cnt],
		"foreign_warehouse": "外港商棧（%d）" % foreign_wh_cnt,
		"first_workshop": "已落成工坊（%d）" % ws_cnt,
		"three_fleets": "現役船隊（%d）" % fleet_cnt,
		"first_monopoly_title": title_text if has_title else "尚無貨殖尊號",
		"top3_merchant": (
			("目前名次：第 %d 名" % player_rank) if (player_rank > 0 and top3_eligible)
			else ("目前名次：第 %d 名（須先啟封下冊並有貿易營收）" % player_rank if player_rank > 0 else "尚未登榜")
		),
	}

	var all_ids: Array[String] = []
	for id1 in BOOKLET_VOL1_IDS:
		all_ids.append(id1)
	for id2 in BOOKLET_VOL2_IDS:
		all_ids.append(id2)

	for mid in all_ids:
		var rec: Dictionary = recs.get(mid, _empty_booklet_record()) as Dictionary
		if not bool(rec.get("achieved", false)) and bool(met_map.get(mid, false)):
			rec["achieved"] = true
			rec["achieved_day"] = cur_day
			rec["achieved_tick"] = cur_tick
			rec["achieved_era_date"] = cur_era
			recs[mid] = rec
			newly_achieved.append(mid)
			if not silent_backfill:
				var meta: Dictionary = catalog[mid] as Dictionary
				_push_notice(
					"civic",
					"立業新印・%s" % String(meta["title"]),
					"商號達成「%s」：%s（已落朱印留痕）。" % [String(meta["title"]), String(meta["desc"])],
					"founding_booklet",
					mid,
					true,
					false
				)

	var v1_done: int = 0
	for id1 in BOOKLET_VOL1_IDS:
		if bool((recs.get(id1, {}) as Dictionary).get("achieved", false)):
			v1_done += 1
	var v2_done: int = 0
	for id2 in BOOKLET_VOL2_IDS:
		if bool((recs.get(id2, {}) as Dictionary).get("achieved", false)):
			v2_done += 1

	var was_v2_unlocked: bool = bool(_founding_booklet_state.get("volume2_unlocked", false))
	if v1_done >= BOOKLET_VOL1_IDS.size() and not was_v2_unlocked:
		_founding_booklet_state["volume2_unlocked"] = true
		_founding_booklet_state["active_volume"] = 2
		vol2_just_unlocked = true
		if not silent_backfill:
			_push_notice(
				"civic",
				"立業手帖・下冊啟封",
				"上冊《開張立業》四印齊全，下冊《貨殖興業》已自動啟封翻頁。",
				"founding_booklet",
				"volume_2",
				true,
				false
			)

	_booklet_last_new_achieved_ids = newly_achieved.duplicate()

	var vol1_rows: Array = []
	for id1 in BOOKLET_VOL1_IDS:
		var rec1: Dictionary = recs.get(id1, _empty_booklet_record()) as Dictionary
		var m1: Dictionary = catalog[id1] as Dictionary
		vol1_rows.append({
			"id": id1,
			"title": String(m1["title"]),
			"desc": String(m1["desc"]),
			"achieved": bool(rec1.get("achieved", false)),
			"achieved_day": int(rec1.get("achieved_day", -1)),
			"achieved_era_date": String(rec1.get("achieved_era_date", "")),
			"progress_text": String(prog_map.get(id1, "")),
			"is_new": (not silent_backfill) and newly_achieved.has(id1),
		})
	var vol2_rows: Array = []
	for id2 in BOOKLET_VOL2_IDS:
		var rec2: Dictionary = recs.get(id2, _empty_booklet_record()) as Dictionary
		var m2: Dictionary = catalog[id2] as Dictionary
		vol2_rows.append({
			"id": id2,
			"title": String(m2["title"]),
			"desc": String(m2["desc"]),
			"achieved": bool(rec2.get("achieved", false)),
			"achieved_day": int(rec2.get("achieved_day", -1)),
			"achieved_era_date": String(rec2.get("achieved_era_date", "")),
			"progress_text": String(prog_map.get(id2, "")),
			"is_new": (not silent_backfill) and newly_achieved.has(id2),
		})

	var all_done: bool = (v1_done >= BOOKLET_VOL1_IDS.size()) and (v2_done >= BOOKLET_VOL2_IDS.size())
	var v2_unlocked: bool = bool(_founding_booklet_state.get("volume2_unlocked", false))
	var active_vol: int = 2 if (int(_founding_booklet_state.get("active_volume", 1)) == 2 and v2_unlocked) else 1
	return {
		"collapsed": bool(_founding_booklet_state.get("collapsed", false)),
		"active_volume": active_vol,
		"volume2_unlocked": v2_unlocked,
		"volume2_just_unlocked": vol2_just_unlocked,
		"vol1_done": v1_done,
		"vol1_total": BOOKLET_VOL1_IDS.size(),
		"vol2_done": v2_done,
		"vol2_total": BOOKLET_VOL2_IDS.size(),
		"total_done": v1_done + v2_done,
		"total_count": BOOKLET_VOL1_IDS.size() + BOOKLET_VOL2_IDS.size(),
		"all_done": all_done,
		"vol1_rows": vol1_rows,
		"vol2_rows": vol2_rows,
		"newly_achieved_ids": newly_achieved,
		"summary_badge_text": (
			"立業手帖（大業初成）"
			if all_done
			else (
				"貨殖手帖（%d 之 %d）" % [v2_done, BOOKLET_VOL2_IDS.size()]
				if active_vol == 2
				else "立業手帖（%d 之 %d）" % [v1_done, BOOKLET_VOL1_IDS.size()]
			)
		),
	}


func build_founding_booklet_ui_data() -> Dictionary:
	return evaluate_founding_booklet(true)


