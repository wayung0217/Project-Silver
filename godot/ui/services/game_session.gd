extends RefCounted
## M6 遊戲會話核心橋接器：
## 1. 透過 WorldBuilder.load_and_build_world 搭配 player_start（香港、50,000 兩、1 艘福船）開局；
## 2. 所有金錢、貨量、大明嘉靖曆法、節點距離與港口 Lv1–Lv5 棘輪計算一律採純整數／IntFrac，零 float 商業運算；
## 3. 提供不卡幀速度排程器（每幀最多 1 tick）與每日帳本滾動封存。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const World = preload("res://core/world/world.gd")

const DEFAULTS_PATH: String = "res://ui/config/new_game_defaults.json"
const PORT_TIERS_PATH: String = "res://ui/config/port_tier_rules.json"
const MAP_LAYOUT_PATH: String = "res://ui/config/sea_map_layout.json"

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
	"speed_step_intervals_ms": {"0": 0, "1": 600, "2": 250, "3": 90},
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

var _defaults: Dictionary = {}
var _tier_rules: Dictionary = {}
var _layout: Dictionary = {}
var _default_layout_nodes: Dictionary = {}

var _built: Dictionary = {}
var _world: World = null
var _ledger: Ledger = null
var _bundle: Dictionary = {}
var _zone_scores: Dictionary = {}
var _node_meta_by_id: Dictionary = {}
var _goods_meta_by_id: Dictionary = {}
var _ships_meta_by_id: Dictionary = {}

var _player_id: String = "player_1"
var _player_account_idx: int = -1
var _player_home_port_id: String = "hongkong"
var _player_initial_fleet_id: String = "player_fleet_1"
var _port_tier_ratchet: Dictionary = {}

var _sim_speed: int = 1
var _accum_ms: int = 0
var _last_error: String = ""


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


func start_new_game(seed_override: int = -1) -> Dictionary:
	_last_error = ""
	var use_seed: int = int(_defaults.get("default_seed", 42)) if seed_override < 0 else seed_override
	_player_id = String(_defaults.get("player_id", "player_1"))
	_player_home_port_id = String(_defaults.get("home_port_id", "hongkong"))

	var overrides: Dictionary = {
		"seed_override": use_seed,
		"city_expansion_max_events": int(_defaults.get("city_expansion_max_events", 500)),
		"player_start": {
			"player_id": _player_id,
			"home_port_id": _player_home_port_id,
			"starting_cash": String(_defaults.get("starting_silver", "50000")),
			"fleet_id": String(_defaults.get("initial_fleet_id", "player_fleet_1")),
			"ship_id": String(_defaults.get("initial_ship_id", "player_ship_1")),
			"ship_type_id": String(_defaults.get("initial_ship_type_id", "fuchuan")),
			"create_home_warehouse": true,
		},
	}
	var res: Dictionary = WorldBuilder.load_and_build_world("", overrides)
	if not bool(res.get("ok", false)):
		_last_error = String(res.get("error", "建立世界失敗"))
		return res

	_built = res["built"]
	_world = _built["world"]
	_ledger = _built["ledger"]
	_bundle = _built["bundle"]
	_zone_scores = ((_built.get("city_expansion_config", {}) as Dictionary).get("housing_zone_scores", {}) as Dictionary)
	_player_initial_fleet_id = String(_built.get("player_initial_fleet_id", _defaults.get("initial_fleet_id", "player_fleet_1")))
	_player_account_idx = _ledger.find_account(Ledger.AccountType.PLAYER, _player_id)
	_index_metadata()
	_port_tier_ratchet.clear()
	_refresh_port_tiers()
	_sim_speed = 1
	_accum_ms = 0
	return {"ok": true}


func _index_metadata() -> void:
	_node_meta_by_id.clear()
	_goods_meta_by_id.clear()
	_ships_meta_by_id.clear()
	var wm: Dictionary = _bundle.get("world_map", {})
	for n_v in wm.get("nodes", []):
		var n: Dictionary = n_v
		_node_meta_by_id[String(n["node_id"])] = n
	for g_v in _bundle.get("goods", []):
		var g: Dictionary = g_v
		_goods_meta_by_id[String(g["good_id"])] = g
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


func ship_name_zh(ship_type_id: String) -> String:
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
		return {"ok": false, "advanced": false, "error": _last_error}
	if res.get("daily_settlement", null) != null:
		_on_day_finished(int(_world.current_day()))
	return {"ok": true, "advanced": true, "tick_report": res}


func _on_day_finished(completed_day_index: int) -> void:
	_refresh_port_tiers()
	var retain_days: int = int(_defaults.get("ledger_retain_days", 30))
	if completed_day_index > retain_days and _ledger != null:
		var prune_up_to: int = completed_day_index - retain_days
		var cur_seq: int = _ledger.total_entry_count()
		_ledger.archive_entries(cur_seq, prune_up_to)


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
	var sy_tier: String = String(sy_info.get("tier", "small")) if bool(sy_info.get("ok", false)) else "small"
	var lv3_sys: Array = _tier_rules.get("lv3_qualifying_shipyard_tiers", ["medium", "large"])
	var lv5_sys: Array = _tier_rules.get("lv5_qualifying_shipyard_tiers", ["large"])

	var lv5_bld: int = int(_tier_rules.get("lv5_min_total_buildings", 100))
	var lv5_outer: int = int(_tier_rules.get("lv5_min_outer_ring_housing", 30))
	var lv5_suburb: int = int(_tier_rules.get("lv5_min_suburb_housing", 1))
	if total_buildings >= lv5_bld and (outer_h >= lv5_outer or suburb_h >= lv5_suburb or lv5_sys.has(sy_tier)):
		return 5

	var lv4_bld: int = int(_tier_rules.get("lv4_min_total_buildings", 65))
	var lv4_outer: int = int(_tier_rules.get("lv4_min_outer_ring_housing", 1))
	if total_buildings >= lv4_bld and outer_h >= lv4_outer:
		return 4

	var lv3_bld: int = int(_tier_rules.get("lv3_min_total_buildings", 35))
	var lv3_ws: int = int(_tier_rules.get("lv3_min_t2_t3_workshops", 1))
	if total_buildings >= lv3_bld and (t2_t3_ws >= lv3_ws or lv3_sys.has(sy_tier)):
		return 3

	var lv2_bld: int = int(_tier_rules.get("lv2_min_total_buildings", 16))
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
		"shipyard_tier": String(sy_info.get("tier", "small")) if bool(sy_info.get("ok", false)) else "small",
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
		return "0.0 兩"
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
