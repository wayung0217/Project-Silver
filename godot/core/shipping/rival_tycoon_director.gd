class_name RivalTycoonDirector
extends RefCounted

## 《白銀世紀》G27 宿敵實業大商號總管（GDScript，1:1 對齊 rival_tycoon_director.py）。
## 職責邊界（純整數／BigFrac、零浮點、100% 決定性、嚴守非全知迷霧）：
## 1. 兩級格局：區域豪商（4 商棧／1 實業專線）vs 遠洋巨賈（7 商棧／2 實業專線）。
## 2. 共用三方周轉金硬護欄（RivalFleetEvolver.compute_rival_capital_guard）與防僵屍船隊自癒。
## 3. 每 15 日實業置產審查（非全知選址 → 開立 TRADER 私家商棧 → >=85% 住房率蓋民宅 → T2/T3 缺口加工坊）。
## 4. 每 45 日（及新工坊竣工當日）MerchantAutoRoute 實業專線複審（虧損或斷料自動卸載退回 TraderAI）。

const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const RivalFleetEvolver = preload("res://core/shipping/rival_fleet_evolver.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")

const FNV_OFFSET_64: int = -3750763034362895579  # 0xcbf29ce484222325 two's complement signed int64
const FNV_PRIME_64: int = 1099511628211  # 0x100000001b3
const MASK_63: int = 0x7fffffffffffffff

const PRIORITY_T2_T3_GOODS: Array[String] = [
	"meat", "cloth", "tools", "liquor", "porcelain", "silk", "lacquerware", "tung_oil", "weapons", "cannons",
]
const SCARCE_T1_GOODS: Array[String] = [
	"salt", "tea", "sugar", "hemp", "timber", "bricks", "ore",
]
const DOCTRINE_GOOD_AFFINITY: Dictionary = {
	"industrial_monopolist": {"meat": true, "raw_silk": true, "cloth": true, "tools": true, "porcelain": true, "silk": true, "lacquerware": true, "tung_oil": true},
	"ocean_galleon": {"spices": true, "meat": true, "silk": true, "porcelain": true, "tea": true, "sugar": true, "weapons": true, "cannons": true},
	"speculative_clipper": {"spices": true, "raw_silk": true, "tea": true, "silk": true, "lacquerware": true, "liquor": true, "salt": true},
	"bulk_lifeline": {"meat": true, "cloth": true, "salt": true, "timber": true, "bricks": true, "tools": true, "liquor": true},
}

# G38 W1A 宿敵專線模板、防扎堆評分與克制改建常數（集中管理，零硬編碼）
const LINER_PREFIX_IND: String = "rival_ind_"
const LINER_PREFIX_COM: String = "rival_com_"
const MAX_TEMPLATE_A_INPUTS: int = 3
const MAX_TEMPLATE_A_SUPPLIER_STOPS: int = 3
const SUSTAINED_LOSS_MIN_LOOPS: int = 2
const DEFAULT_REBUILD_COOLDOWN_DAYS: int = 90
const DEFAULT_REBUILD_LOSS_WINDOW_DAYS: int = 30
const SAME_ROUTE_CROWDING_PENALTY: int = 150
const OWN_WAREHOUSE_PAIR_BONUS: int = 200
const ONE_WAREHOUSE_PAIR_BONUS: int = 80
const CROSS_CIRCLE_BONUS: int = 100
const DOCTRINE_GOOD_MATCH_BONUS: int = 60
const SPECIALTY_SUPPLIER_BONUS: int = 1000
const IN_STOCK_SUPPLIER_BONUS: int = 500
const AVOID_PAIR_PENALTY: int = 10000
const PERCENT_SCALE: int = 100
const HASH_TIE_MOD: int = 100
const DEFAULT_MAX_TRAMP_FLEETS: int = 2
const DEFAULT_EMPTY_LOOP_REPLAN: int = 2
const DEFAULT_LINER_REVIEW_INTERVAL_DAYS: int = 15
const ZOMBIE_RELOC_POOL_SPAN: int = 4
const HOUSING_MAT_BUF_NUM: int = 3
const HOUSING_MAT_BUF_DEN: int = 2
const REBUILD_SCORE_FLOOR: int = -100000000
# G38 W1A CI 修復：宿敵專線航程上限與距離扣分（單位：ticks / 評分點；對應 max_cargo_hold_ticks 比例）
const DEFAULT_TRADER_MAX_CARGO_HOLD_TICKS: int = 336  # 無設定時備援最長持倉 tick 數（14 日）
const LINER_MAX_ONE_WAY_HOLD_NUM: int = 2  # 優先專線單程航時上限比例分子（2/3 = 224 ticks = 約 9.3 日，對齊 Template A）
const LINER_MAX_ONE_WAY_HOLD_DEN: int = 3  # 優先專線單程航時上限比例分母
const TEMPLATE_B_DEST_MIN_BASE_PRICE_NUM: int = 1  # Template B 目的港防傾銷地板價分子（1/2 = 0.50x 基準價）
const TEMPLATE_B_DEST_MIN_BASE_PRICE_DEN: int = 2  # Template B 目的港防傾銷地板價分母
const LINER_FALLBACK_ONE_WAY_HOLD_NUM: int = 3  # 無近程港時之備援單程航時上限分子（3/4 = 252 ticks）
const LINER_FALLBACK_ONE_WAY_HOLD_DEN: int = 4  # 無近程港時之備援單程航時上限分母
const LINER_MAX_MULTI_STOP_DELIVERY_NUM: int = 2  # Template A 多站運料總航時上限分子（2/3 = 224 ticks）
const LINER_MAX_MULTI_STOP_DELIVERY_DEN: int = 3  # Template A 多站運料總航時上限分母
const LINER_DISTANCE_PENALTY_PER_DAY: int = 6  # Template B 航距每增 1 日之評分扣減（避免跨全圖馬拉松）

var _raw_cfg: Dictionary = {}
var _enabled: bool = true
var _director_enabled: bool = true
var _property_acquisition_enabled: bool = false
var _forbid_acquiring_player_properties: bool = true
var _difficulty_preset: String = "standard"
var _trade_fleet_profile_id: String = "standard"
var _industry_profile_id: String = "steady"
var _politics_profile_id: String = "pragmatic"
var _resolved_profile: Dictionary = {}

var _industrial_review_interval_days: int = 15
var _liner_review_interval_days: int = 15
var _max_ships_per_fleet: int = 4
var _max_warehouses_general: int = 4
var _max_warehouses_wealthy: int = 7
var _max_liners_general: int = 5
var _max_liners_wealthy: int = 9
var _max_tramp_fleets: int = 2
var _liner_empty_loop_replan_threshold: int = 2
var _wealthy_cash_threshold: Array = []
var _working_capital_reserve: Array = []
var _working_capital_per_ship: Array = []
var _warehouse_establish_fee: Array = []
var _housing_trigger_occupancy_ratio: Array = []
var _zombie_idle_days_threshold: int = 30
var _prefer_greenfield_when_land_available: bool = true
var _opportunistic_mna_min_tier_when_land_available: int = 2
var _use_active_workers_for_greenfield_check: bool = true
var _workshop_input_buffer_days: int = 2
var _greenfield_max_workshops_per_city: int = 4
var _greenfield_materials_buffer_multiplier: Array = []
var _greenfield_max_price_band: int = 2
var _greenfield_shortage_band_threshold: int = 1
var _greenfield_require_shortage_or_high_price: bool = false
var _greenfield_t2_t3_score_bonus: Array = []
var _greenfield_doctrine_affinity_bonus: Array = []
var _greenfield_shortage_score_bonus: Array = []
var _branch_wh_score_home: int = 1500
var _branch_wh_score_hop1: int = 220
var _branch_wh_score_hop2: int = 110
var _branch_wh_score_uncovered_specialty: int = 55
var _branch_wh_penalty_other_ai: int = 150
var _port_hop_cache: Dictionary = {}

var _rival_doctrines: Dictionary = {}
var _rival_home_ports: Dictionary = {}
var _starting_preset_id: String = "humble"
var _city_circles: Dictionary = {}

var _fleet_last_state: Dictionary = {}
var _fleet_idle_days: Dictionary = {}
var _investment_paused: Dictionary = {}
var _liner_assigned_day: Dictionary = {}
var _last_workshop_count: Dictionary = {}
var _last_consolidate_day: Dictionary = {}
var _pending_clear_fleets: Dictionary = {}

var _warehouses_established: int = 0
var _workshops_started: int = 0
var _workshops_rebuilt: int = 0
var _workshops_t2_t3_started: int = 0
var _workshops_t2_started: int = 0
var _workshops_t3_started: int = 0
var _workshops_started_by_good: Dictionary = {}
var _housings_started: int = 0
var _liners_assigned: int = 0
var _liners_detached: int = 0
var _orphan_liners_detached: int = 0
var _liner_units_moved_raw: int = 0
var _fleets_consolidated: int = 0
var _properties_acquired: int = 0
var _workshops_acquired: int = 0
var _workshops_acquired_public: int = 0
var _workshops_acquired_rival: int = 0
var _housings_acquired: int = 0
var _housings_acquired_public: int = 0
var _housings_acquired_rival: int = 0
var _private_inputs_procured_qty_raw: int = 0


static func compute_deterministic_dwell_ticks(
		world_seed: int,
		arrival_tick: int,
		fleet_id: String,
		min_ticks: int,
		max_ticks: int) -> int:
	## 跨語言（Python / GDScript）逐位元一致之 FNV-1a 64-bit 港口停泊延遲 tick 計算。
	if max_ticks <= 0 or arrival_tick <= 0:
		return 0
	var lo: int = mini(min_ticks, max_ticks)
	if lo < 0:
		lo = 0
	var hi: int = max_ticks
	var span: int = hi - lo + 1
	if span <= 1:
		return lo
	var bytes: PackedByteArray = ("%d:%d:%s" % [world_seed, arrival_tick, fleet_id]).to_utf8_buffer()
	var h: int = FNV_OFFSET_64
	for b in bytes:
		h = (h ^ int(b)) * FNV_PRIME_64
	return lo + ((h & MASK_63) % span)


func _init(
		raw_cfg: Dictionary,
		rival_doctrines: Dictionary,
		rival_home_ports: Dictionary,
		starting_preset_id: String = "humble",
		city_circles: Dictionary = {},
		difficulty_preset_in: String = "",
		trade_fleet_in: String = "",
		industry_in: String = "",
		politics_in: String = "") -> void:
	_raw_cfg = RivalFleetEvolver.parse_rival_tycoon_config(raw_cfg)
	_enabled = bool(_raw_cfg.get("enabled", true))
	_director_enabled = bool(_raw_cfg.get("director_enabled", true))
	_property_acquisition_enabled = bool(_raw_cfg.get("property_acquisition_enabled", false))
	_forbid_acquiring_player_properties = bool(_raw_cfg.get("forbid_acquiring_player_properties", true))
	_industrial_review_interval_days = maxi(1, int(_raw_cfg.get("industrial_review_interval_days", 15)))
	_liner_review_interval_days = maxi(1, int(_raw_cfg.get("liner_review_interval_days", DEFAULT_LINER_REVIEW_INTERVAL_DAYS)))
	_max_ships_per_fleet = maxi(1, int(_raw_cfg.get("max_ships_per_fleet", 4)))
	_max_warehouses_general = maxi(1, int(_raw_cfg.get("max_warehouses_general", 4)))
	_max_warehouses_wealthy = maxi(1, int(_raw_cfg.get("max_warehouses_wealthy", 7)))
	_max_liners_general = maxi(0, int(_raw_cfg.get("max_industrial_liner_fleets_general", 5)))
	_max_liners_wealthy = maxi(0, int(_raw_cfg.get("max_industrial_liner_fleets_wealthy", 9)))
	_max_tramp_fleets = maxi(0, int(_raw_cfg.get("max_tramp_fleets", DEFAULT_MAX_TRAMP_FLEETS)))
	_liner_empty_loop_replan_threshold = maxi(1, int(_raw_cfg.get("liner_empty_loop_replan_threshold", DEFAULT_EMPTY_LOOP_REPLAN)))
	_wealthy_cash_threshold = _parse_bf_safe(_raw_cfg.get("wealthy_cash_threshold", "120000"), 120000, 1)
	_working_capital_reserve = _parse_bf_safe(_raw_cfg.get("working_capital_reserve", "15000"), 15000, 1)
	_working_capital_per_ship = _parse_bf_safe(_raw_cfg.get("working_capital_per_ship", "2500"), 2500, 1)
	_warehouse_establish_fee = _parse_bf_safe(_raw_cfg.get("warehouse_establish_fee", "5000"), 5000, 1)
	_housing_trigger_occupancy_ratio = _parse_bf_safe(_raw_cfg.get("housing_trigger_occupancy_ratio", "0.85"), 85, 100)
	_zombie_idle_days_threshold = maxi(1, int(_raw_cfg.get("zombie_idle_days_threshold", 30)))
	_prefer_greenfield_when_land_available = bool(_raw_cfg.get("prefer_greenfield_when_land_available", true))
	_opportunistic_mna_min_tier_when_land_available = maxi(1, int(_raw_cfg.get("opportunistic_mna_min_tier_when_land_available", 2)))
	_use_active_workers_for_greenfield_check = bool(_raw_cfg.get("use_active_workers_for_greenfield_check", true))
	_workshop_input_buffer_days = maxi(1, int(_raw_cfg.get("workshop_input_buffer_days", 2)))
	_greenfield_max_workshops_per_city = maxi(1, int(_raw_cfg.get("greenfield_max_workshops_per_city", 4)))
	_greenfield_materials_buffer_multiplier = _parse_bf_safe(_raw_cfg.get("greenfield_materials_buffer_multiplier", "1.5"), 3, 2)
	_greenfield_max_price_band = int(_raw_cfg.get("greenfield_max_price_band", 2))
	_greenfield_shortage_band_threshold = int(_raw_cfg.get("greenfield_shortage_band_threshold", 1))
	_greenfield_require_shortage_or_high_price = bool(_raw_cfg.get("greenfield_require_shortage_or_high_price", false))
	_greenfield_t2_t3_score_bonus = _parse_bf_safe(_raw_cfg.get("greenfield_t2_t3_score_bonus", "500"), 500, 1)
	_greenfield_doctrine_affinity_bonus = _parse_bf_safe(_raw_cfg.get("greenfield_doctrine_affinity_bonus", "250"), 250, 1)
	_greenfield_shortage_score_bonus = _parse_bf_safe(_raw_cfg.get("greenfield_shortage_score_bonus", "300"), 300, 1)
	_branch_wh_score_home = int(_raw_cfg.get("branch_wh_score_home", 1500))
	_branch_wh_score_hop1 = int(_raw_cfg.get("branch_wh_score_hop1", 220))
	_branch_wh_score_hop2 = int(_raw_cfg.get("branch_wh_score_hop2", 110))
	_branch_wh_score_uncovered_specialty = int(_raw_cfg.get("branch_wh_score_uncovered_specialty", 55))
	_branch_wh_penalty_other_ai = int(_raw_cfg.get("branch_wh_penalty_other_ai", 150))

	_rival_doctrines = rival_doctrines.duplicate()
	_rival_home_ports = rival_home_ports.duplicate()
	_starting_preset_id = starting_preset_id
	_city_circles = city_circles.duplicate()

	_resolved_profile = RivalFleetEvolver.resolve_rival_profile(_raw_cfg, difficulty_preset_in, trade_fleet_in, industry_in, politics_in)
	_difficulty_preset = String(_resolved_profile["difficulty_preset"])
	_trade_fleet_profile_id = String(_resolved_profile["trade_fleet_id"])
	_industry_profile_id = String(_resolved_profile["industry_id"])
	_politics_profile_id = String(_resolved_profile["politics_id"])


static func _parse_bf_safe(v: Variant, num_def: int, den_def: int) -> Array:
	if v is Array and (v as Array).size() == 2:
		return v as Array
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var r: Dictionary = WorldDataLoader.parse_exact_fraction(String(v), "rival_tycoon")
		if bool(r.get("ok", false)):
			return r["value"] as Array
	return BigFrac.make_ints(num_def, den_def)


func enabled() -> bool:
	return _enabled and _director_enabled


func property_acquisition_enabled() -> bool:
	return _property_acquisition_enabled


func difficulty_preset() -> String:
	return _difficulty_preset


func trade_fleet_profile() -> String:
	return _trade_fleet_profile_id


func industry_profile() -> String:
	return _industry_profile_id


func politics_profile() -> String:
	return _politics_profile_id


func resolved_profile() -> Dictionary:
	return _resolved_profile.duplicate(true)


func resolved_trade_fleet_profile() -> Dictionary:
	return (_resolved_profile.get("trade_fleet", {}) as Dictionary).duplicate(true)


func resolved_industry_profile() -> Dictionary:
	return (_resolved_profile.get("industry", {}) as Dictionary).duplicate(true)


func resolved_politics_profile() -> Dictionary:
	return (_resolved_profile.get("politics", {}) as Dictionary).duplicate(true)


func get_port_dwell_range() -> Array:
	var tf: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	return [int(tf.get("port_dwell_min_ticks", 0)), int(tf.get("port_dwell_max_ticks", 0))]


func get_max_goods_per_dispatch() -> int:
	var tf: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	return maxi(0, int(tf.get("max_goods_per_dispatch", 0)))


func get_initial_fleet_review_day_range() -> Array:
	var tf: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	return [
		maxi(0, int(tf.get("initial_fleet_review_min_day_min", 0))),
		maxi(0, int(tf.get("initial_fleet_review_min_day_max", 0))),
	]


func set_profiles(
		difficulty_preset_in: String = "",
		trade_fleet_in: String = "",
		industry_in: String = "",
		politics_in: String = "") -> Dictionary:
	var eff_dp: String = difficulty_preset_in if not difficulty_preset_in.is_empty() else _difficulty_preset
	_resolved_profile = RivalFleetEvolver.resolve_rival_profile(_raw_cfg, eff_dp, trade_fleet_in, industry_in, politics_in)
	_difficulty_preset = String(_resolved_profile["difficulty_preset"])
	_trade_fleet_profile_id = String(_resolved_profile["trade_fleet_id"])
	_industry_profile_id = String(_resolved_profile["industry_id"])
	_politics_profile_id = String(_resolved_profile["politics_id"])
	return _resolved_profile.duplicate(true)


func active_rival_ids() -> Array[String]:
	var out: Array[String] = []
	for k in _rival_doctrines:
		out.append(String(k))
	out.sort()
	return out


func is_investment_paused(trader_id: String) -> bool:
	return bool(_investment_paused.get(trader_id, false))


func record_liner_action_qty_raw(fleet_id: String, qty_raw: int) -> void:
	if qty_raw > 0 and _liner_assigned_day.has(fleet_id):
		_liner_units_moved_raw += qty_raw


func telemetry() -> Dictionary:
	return {
		"difficulty_preset": _difficulty_preset,
		"trade_fleet_profile": _trade_fleet_profile_id,
		"industry_profile": _industry_profile_id,
		"politics_profile": _politics_profile_id,
		"warehouses_established": _warehouses_established,
		"workshops_started": _workshops_started,
		"workshops_rebuilt": _workshops_rebuilt,
		"workshops_t2_t3_started": _workshops_t2_t3_started,
		"workshops_t2_started": _workshops_t2_started,
		"workshops_t3_started": _workshops_t3_started,
		"workshops_started_by_good": _workshops_started_by_good.duplicate(),
		"housings_started": _housings_started,
		"liners_assigned": _liners_assigned,
		"liners_detached": _liners_detached,
		"orphan_liners_detached": _orphan_liners_detached,
		"liner_units_moved_raw": _liner_units_moved_raw,
		"fleets_consolidated": _fleets_consolidated,
		"properties_acquired": _properties_acquired,
		"workshops_acquired": _workshops_acquired,
		"workshops_acquired_public": _workshops_acquired_public,
		"workshops_acquired_rival": _workshops_acquired_rival,
		"housings_acquired": _housings_acquired,
		"housings_acquired_public": _housings_acquired_public,
		"housings_acquired_rival": _housings_acquired_rival,
		"private_inputs_procured_qty_raw": _private_inputs_procured_qty_raw,
	}


func to_save_dict() -> Dictionary:
	return {
		"rival_doctrines": _rival_doctrines.duplicate(),
		"rival_home_ports": _rival_home_ports.duplicate(),
		"starting_preset_id": _starting_preset_id,
		"difficulty_preset": _difficulty_preset,
		"trade_fleet_profile": _trade_fleet_profile_id,
		"industry_profile": _industry_profile_id,
		"politics_profile": _politics_profile_id,
		"city_circles": _city_circles.duplicate(),
		"fleet_idle_days": _fleet_idle_days.duplicate(),
		"investment_paused": _investment_paused.duplicate(),
		"liner_assigned_day": _liner_assigned_day.duplicate(),
		"last_workshop_count": _last_workshop_count.duplicate(),
		"last_consolidate_day": _last_consolidate_day.duplicate(),
		"pending_clear_fleets": _pending_clear_fleets.duplicate(),
		"warehouses_established": _warehouses_established,
		"workshops_started": _workshops_started,
		"workshops_rebuilt": _workshops_rebuilt,
		"workshops_t2_t3_started": _workshops_t2_t3_started,
		"workshops_t2_started": _workshops_t2_started,
		"workshops_t3_started": _workshops_t3_started,
		"workshops_started_by_good": _workshops_started_by_good.duplicate(),
		"housings_started": _housings_started,
		"liners_assigned": _liners_assigned,
		"liners_detached": _liners_detached,
		"orphan_liners_detached": _orphan_liners_detached,
		"liner_units_moved_raw": _liner_units_moved_raw,
		"fleets_consolidated": _fleets_consolidated,
		"properties_acquired": _properties_acquired,
		"workshops_acquired": _workshops_acquired,
		"workshops_acquired_public": _workshops_acquired_public,
		"workshops_acquired_rival": _workshops_acquired_rival,
		"housings_acquired": _housings_acquired,
		"housings_acquired_public": _housings_acquired_public,
		"housings_acquired_rival": _housings_acquired_rival,
		"private_inputs_procured_qty_raw": _private_inputs_procured_qty_raw,
	}


func restore_save_dict(d: Dictionary) -> void:
	if d.has("starting_preset_id"):
		_starting_preset_id = String(d["starting_preset_id"])
	if d.has("difficulty_preset") or d.has("trade_fleet_profile") or d.has("industry_profile") or d.has("politics_profile"):
		_resolved_profile = RivalFleetEvolver.resolve_rival_profile(
			_raw_cfg,
			String(d.get("difficulty_preset", _difficulty_preset)),
			String(d.get("trade_fleet_profile", "")),
			String(d.get("industry_profile", "")),
			String(d.get("politics_profile", ""))
		)
		_difficulty_preset = String(_resolved_profile["difficulty_preset"])
		_trade_fleet_profile_id = String(_resolved_profile["trade_fleet_id"])
		_industry_profile_id = String(_resolved_profile["industry_id"])
		_politics_profile_id = String(_resolved_profile["politics_id"])
	if d.get("rival_doctrines", null) is Dictionary:
		_rival_doctrines = (d["rival_doctrines"] as Dictionary).duplicate()
	if d.get("rival_home_ports", null) is Dictionary:
		_rival_home_ports = (d["rival_home_ports"] as Dictionary).duplicate()
	if d.get("city_circles", null) is Dictionary:
		_city_circles = (d["city_circles"] as Dictionary).duplicate()
	if d.get("fleet_idle_days", null) is Dictionary:
		_fleet_idle_days = (d["fleet_idle_days"] as Dictionary).duplicate()
	if d.get("investment_paused", null) is Dictionary:
		_investment_paused = (d["investment_paused"] as Dictionary).duplicate()
	if d.get("liner_assigned_day", null) is Dictionary:
		_liner_assigned_day = (d["liner_assigned_day"] as Dictionary).duplicate()
	if d.get("last_workshop_count", null) is Dictionary:
		_last_workshop_count = (d["last_workshop_count"] as Dictionary).duplicate()
	if d.get("last_consolidate_day", null) is Dictionary:
		_last_consolidate_day = (d["last_consolidate_day"] as Dictionary).duplicate()
	_pending_clear_fleets = {}
	if d.get("pending_clear_fleets", null) is Dictionary:
		for pk in (d["pending_clear_fleets"] as Dictionary):
			if bool((d["pending_clear_fleets"] as Dictionary)[pk]):
				_pending_clear_fleets[String(pk)] = true
	_warehouses_established = int(d.get("warehouses_established", 0))
	_workshops_started = int(d.get("workshops_started", 0))
	_workshops_rebuilt = int(d.get("workshops_rebuilt", 0))
	_workshops_t2_t3_started = int(d.get("workshops_t2_t3_started", 0))
	_workshops_t2_started = int(d.get("workshops_t2_started", 0))
	_workshops_t3_started = int(d.get("workshops_t3_started", 0))
	if d.get("workshops_started_by_good", null) is Dictionary:
		_workshops_started_by_good = (d["workshops_started_by_good"] as Dictionary).duplicate()
	_housings_started = int(d.get("housings_started", 0))
	_liners_assigned = int(d.get("liners_assigned", 0))
	_liners_detached = int(d.get("liners_detached", 0))
	_orphan_liners_detached = int(d.get("orphan_liners_detached", 0))
	_liner_units_moved_raw = int(d.get("liner_units_moved_raw", 0))
	_fleets_consolidated = int(d.get("fleets_consolidated", 0))
	_properties_acquired = int(d.get("properties_acquired", 0))
	_workshops_acquired = int(d.get("workshops_acquired", 0))
	_workshops_acquired_public = int(d.get("workshops_acquired_public", 0))
	_workshops_acquired_rival = int(d.get("workshops_acquired_rival", 0))
	_housings_acquired = int(d.get("housings_acquired", 0))
	_housings_acquired_public = int(d.get("housings_acquired_public", 0))
	_housings_acquired_rival = int(d.get("housings_acquired_rival", 0))
	_private_inputs_procured_qty_raw = int(d.get("private_inputs_procured_qty_raw", 0))


func _is_wealthy_tier(cash_bf: Array) -> bool:
	return _starting_preset_id == "wealthy" or BigFrac.cmp(cash_bf, _wealthy_cash_threshold) >= 0


func _max_warehouses(cash_bf: Array) -> int:
	var ind: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	var w_cap: int = int(ind.get("max_warehouses_wealthy", _max_warehouses_wealthy))
	var g_cap: int = int(ind.get("max_warehouses_general", _max_warehouses_general))
	return w_cap if _is_wealthy_tier(cash_bf) else g_cap


func _max_liners(cash_bf: Array) -> int:
	var ind: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	var w_cap: int = int(ind.get("max_industrial_liner_fleets_wealthy", _max_liners_wealthy))
	var g_cap: int = int(ind.get("max_industrial_liner_fleets_general", _max_liners_general))
	return w_cap if _is_wealthy_tier(cash_bf) else g_cap


func _effective_liner_review_interval() -> int:
	var tf: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	return maxi(1, int(tf.get("liner_review_interval_days", _liner_review_interval_days)))


func _effective_max_tramp_fleets() -> int:
	var tf: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	return maxi(0, int(tf.get("max_tramp_fleets", _max_tramp_fleets)))


func _effective_empty_loop_replan_threshold() -> int:
	var tf: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	return maxi(1, int(tf.get("liner_empty_loop_replan_threshold", _liner_empty_loop_replan_threshold)))


static func _pair_key(port_a: String, port_b: String) -> String:
	return "%s|%s" % [port_a, port_b] if port_a <= port_b else "%s|%s" % [port_b, port_a]


static func _route_primary_pair_key(ctrl: AutoRoute.RouteController) -> String:
	var ports: Array[String] = []
	for stop_v in ctrl.stops():
		var pid: String = String((stop_v as Dictionary).get("port_id", ""))
		if not pid.is_empty() and not ports.has(pid):
			ports.append(pid)
	if ports.size() >= 2:
		return _pair_key(ports[0], ports[1])
	return ""


static func _route_primary_good_id(ctrl: AutoRoute.RouteController) -> String:
	for stop_v in ctrl.stops():
		for act_v in ((stop_v as Dictionary).get("actions", []) as Array):
			var gid: String = String((act_v as Dictionary).get("good_id", ""))
			if not gid.is_empty():
				return gid
	return ""


static func _audit_enabled(world: Variant) -> bool:
	return world != null and world.has_method("is_audit_capture_enabled") and bool(world.is_audit_capture_enabled())


static func _audit_event(world: Variant, kind: String, payload: Dictionary) -> void:
	if _audit_enabled(world) and world.has_method("record_audit_event"):
		world.record_audit_event(kind, payload)


func _known_port_context(world: Variant, trader_id: String) -> Dictionary:
	var cids: PackedStringArray = world.list_city_ids()
	var valid_map: Dictionary = {}
	for cid_s in cids:
		valid_map[String(cid_s)] = true
	var live_ports: Dictionary = {}
	var hp: String = String(_rival_home_ports.get(trader_id, ""))
	if not hp.is_empty() and valid_map.has(hp):
		live_ports[hp] = true
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	for cid_s2 in cids:
		var cid2: String = String(cid_s2)
		if world.get_trader_warehouse(cid2, trader_id) != null:
			live_ports[cid2] = true
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == trader_id:
			if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
				var cpid: String = String(fl.current_port_id)
				if valid_map.has(cpid):
					live_ports[cpid] = true
	var known: Dictionary = live_ports.duplicate()
	var snap_by_port: Dictionary = {}
	var ih: Variant = world.intel_sync_hook() if world.has_method("intel_sync_hook") else null
	if ih != null and (ih as Object).has_method("owner_ledger_snapshot"):
		var snaps: Dictionary = (ih as Object).call("owner_ledger_snapshot", acct_ref)
		for k_v in snaps:
			var ck: String = String(k_v)
			if not valid_map.has(ck):
				continue
			var sn: Variant = snaps[k_v]
			if sn != null and int(sn.observed_tick) > 0 and not bool(sn.is_unknown_fallback):
				known[ck] = true
				snap_by_port[ck] = sn
	return {"known_ports": known, "live_ports": live_ports, "snap_by_port": snap_by_port}


func _known_ports_for(world: Variant, trader_id: String) -> Dictionary:
	return (_known_port_context(world, trader_id)["known_ports"] as Dictionary)


func _known_port_price_bf(world: Variant, live_ports: Dictionary, snap_by_port: Dictionary, pid: String, gid: String) -> Array:
	if live_ports.has(pid):
		var sim = world.get_city(pid)
		if sim == null or not sim.tracked_goods().has(gid):
			return []
		var px_bf: Array = BigFrac.from_int_frac(sim.market().current_price(gid))
		return px_bf if BigFrac.sign_of(px_bf) > 0 else []
	if snap_by_port.has(pid):
		var sn: Variant = snap_by_port[pid]
		var px_s: Array = sn.current_price_big(gid)
		return px_s if (not px_s.is_empty() and BigFrac.sign_of(px_s) > 0) else []
	return []


func _known_port_is_specialty(world: Variant, live_ports: Dictionary, snap_by_port: Dictionary, pid: String, gid: String) -> bool:
	if live_ports.has(pid):
		var sim = world.get_city(pid)
		return sim != null and sim.specialty_goods().has(gid)
	if snap_by_port.has(pid):
		var sn: Variant = snap_by_port[pid]
		return bool(sn.is_specialty(gid))
	return false


func _known_port_stock_raw(world: Variant, live_ports: Dictionary, snap_by_port: Dictionary, pid: String, gid: String) -> int:
	if live_ports.has(pid):
		var sim = world.get_city(pid)
		if sim == null:
			return 0
		return int(sim.market().max_buyable_quantity(gid))
	if snap_by_port.has(pid):
		var sn: Variant = snap_by_port[pid]
		return int(sn.stock_of(gid))
	return 0


func _known_port_tradable_goods(world: Variant, live_ports: Dictionary, snap_by_port: Dictionary, pid: String) -> Array[String]:
	var out: Array[String] = []
	if live_ports.has(pid):
		var sim = world.get_city(pid)
		if sim != null:
			for g in sim.tracked_goods():
				out.append(String(g))
	elif snap_by_port.has(pid):
		var sn: Variant = snap_by_port[pid]
		for g2 in sn.list_tradable_goods():
			out.append(String(g2))
	out.sort()
	return out


func _trader_warehouse_ports(world: Variant, trader_id: String) -> Array[String]:
	var out: Array[String] = []
	for cid_s in world.list_city_ids():
		if world.get_trader_warehouse(cid_s, trader_id) != null:
			out.append(cid_s)
	return out


func _trader_workshops(world: Variant, trader_id: String) -> Array:
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var out: Array = []
	for cid_s in world.list_city_ids():
		var sim = world.get_city(cid_s)
		for ws in sim.workshops():
			if ws.owner_account.size() >= 2 and String(ws.owner_account[0]) == trader_type and String(ws.owner_account[1]) == trader_id:
				out.append({"city_id": cid_s, "ws": ws})
	return out


func _estimate_mats_bf(req_mats: Dictionary, base_prices: Dictionary, qty_scale: int) -> Array:
	var total: Array = BigFrac.zero()
	for gid_v in req_mats:
		var q_raw: int = int(req_mats[gid_v])
		if q_raw <= 0:
			continue
		var gid: String = String(gid_v)
		var px_bf: Array = BigFrac.zero()
		if base_prices.has(gid):
			var bp_v: Variant = base_prices[gid]
			if bp_v is Array:
				px_bf = bp_v as Array
			elif bp_v is PackedInt64Array:
				px_bf = BigFrac.from_int_frac(bp_v as PackedInt64Array)
		total = BigFrac.add(total, BigFrac.mul(BigFrac.make_ints(q_raw, qty_scale), px_bf))
	return total


func _is_official_staple(world: Variant, trader_id: String) -> bool:
	return world.has_method("is_official_staple_trader") and bool(world.is_official_staple_trader(trader_id))


func _heal_stuck_fleet_route_and_cargo(world: Variant, fl: Fleet.FleetInstance, tid: String, day_index: int, tick_idx: int = 0) -> void:
	var cur_port: String = String(fl.current_port_id) if fl.current_port_id != null else ""
	var ctrl_old: AutoRoute.RouteController = world.get_player_auto_route(fl.fleet_id)
	if ctrl_old != null:
		var old_rname: String = ctrl_old.route_name()
		var old_gid: String = _route_primary_good_id(ctrl_old)
		world.clear_merchant_auto_route(fl.fleet_id)
		_liner_assigned_day.erase(fl.fleet_id)
		_liners_detached += 1
		_audit_event(world, "liner_detach", {
			"trader_id": tid,
			"fleet_id": fl.fleet_id,
			"port_id": cur_port,
			"route_id": old_rname,
			"good_id": old_gid,
			"reason": "zombie_heal",
			"day_index": day_index,
		})
	world.set_fleet_dwell_until_tick(fl.fleet_id, 0)
	if not cur_port.is_empty():
		AutoRoute.clear_fleet_hold_safely(world, fl, cur_port, tick_idx, false)
		_pending_clear_fleets.erase(fl.fleet_id)


func _choose_zombie_relocation_port(world: Variant, tid: String, cur_port: String, has_cargo: bool, day_index: int) -> String:
	var sc = world.sea_chart()
	if sc == null:
		return ""
	# 嚴守非全知：僅限合法已知港口（母港 ∪ 自家商棧 ∪ 駐船港 ∪ BrokerIntel 已探明港）
	var known_ports: Dictionary = _known_ports_for(world, tid)
	var kkeys: Array = known_ports.keys()
	kkeys.sort()
	var cands_all: Array = []
	var cands_wh: Array = []
	for cid_v in kkeys:
		var cid: String = String(cid_v)
		if cid == cur_port:
			continue
		var r_res: Dictionary = sc.shortest_route(cur_port, cid)
		if not bool(r_res.get("ok", false)):
			continue
		var total_if: PackedInt64Array = (r_res["route"] as Dictionary)["total"]
		var entry: Array = [BigFrac.from_int_frac(total_if), cid]
		cands_all.append(entry)
		if has_cargo and world.get_trader_warehouse(cid, tid) != null:
			cands_wh.append(entry)
	var pool: Array = cands_wh if not cands_wh.is_empty() else cands_all
	if pool.is_empty():
		var hp: String = String(_rival_home_ports.get(tid, ""))
		if not hp.is_empty() and hp != cur_port:
			var r_hp: Dictionary = sc.shortest_route(cur_port, hp)
			if bool(r_hp.get("ok", false)):
				return hp
		return ""
	pool.sort_custom(func(a: Array, b: Array) -> bool:
		var c: int = BigFrac.cmp(a[0] as Array, b[0] as Array)
		if c != 0:
			return c < 0
		return String(a[1]) < String(b[1])
	)
	var span: int = mini(ZOMBIE_RELOC_POOL_SPAN, pool.size())
	var idx: int = int(day_index / _zombie_idle_days_threshold) % span
	return String((pool[idx] as Array)[1])


func _update_idle_and_heal_zombies(world: Variant, day_index: int, tick_idx: int) -> void:
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var by_trader: Dictionary = {}
	for tid in active_rival_ids():
		if _is_official_staple(world, tid):
			continue
		by_trader[tid] = []
	var live_fids: Dictionary = {}
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) != trader_type:
			continue
		var tid: String = String(fl.owner_account_ref[1])
		if not by_trader.has(tid):
			continue
		live_fids[fl.fleet_id] = true
		(by_trader[tid] as Array).append(fl)
		var c_sum: int = 0
		for g_s in fl.cargo_hold.list_goods():
			c_sum += fl.cargo_hold.quantity_of(g_s)
		var cur_p: String = String(fl.current_port_id) if fl.current_port_id != null else ""
		var act_v: bool = (fl.voyage != null) or fl.is_repairing(tick_idx) or fl.in_combat
		var key_s: String = "%s|%d|%d" % [cur_p, 1 if act_v else 0, c_sum]
		if (not act_v) and fl.status == Fleet.STATUS_DOCKED and String(_fleet_last_state.get(fl.fleet_id, "")) == key_s:
			_fleet_idle_days[fl.fleet_id] = int(_fleet_idle_days.get(fl.fleet_id, 0)) + 1
		else:
			_fleet_idle_days[fl.fleet_id] = 0
		_fleet_last_state[fl.fleet_id] = key_s

	var stale_fids: Array = []
	for fid_v in _fleet_idle_days:
		if not live_fids.has(String(fid_v)):
			stale_fids.append(fid_v)
	for sf in stale_fids:
		_fleet_idle_days.erase(sf)
		_fleet_last_state.erase(sf)
		_liner_assigned_day.erase(sf)
		_pending_clear_fleets.erase(sf)
	var stale_pc: Array = []
	for pc_v in _pending_clear_fleets:
		if not live_fids.has(String(pc_v)):
			stale_pc.append(pc_v)
	for spc in stale_pc:
		_pending_clear_fleets.erase(spc)

	var min_stay_ticks: int = int(world.config().get("port_min_stay_ticks", 0))
	var tavern_mgr: Variant = world.tavern_manager() if world.has_method("tavern_manager") else null

	for tid in active_rival_ids():
		if not by_trader.has(tid):
			continue
		var fls: Array = by_trader[tid]
		var guard: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
		var has_long_idle: bool = false
		for fl_v2 in fls:
			var fl2: Fleet.FleetInstance = fl_v2
			if int(_fleet_idle_days.get(fl2.fleet_id, 0)) >= _zombie_idle_days_threshold:
				has_long_idle = true
				break
		_investment_paused[tid] = (BigFrac.sign_of(guard["available_bf"] as Array) <= 0) or has_long_idle

		# 階段 0：若先前在海拆線之船隊已靠港，安全卸貨／變現並解除待清旗標
		for fl_p_v in fls:
			var fl_p: Fleet.FleetInstance = fl_p_v
			if _pending_clear_fleets.has(fl_p.fleet_id) and fl_p.status == Fleet.STATUS_DOCKED and fl_p.current_port_id != null and (not fl_p.in_combat):
				AutoRoute.clear_fleet_hold_safely(world, fl_p, String(fl_p.current_port_id), tick_idx, false)
				_pending_clear_fleets.erase(fl_p.fleet_id)

		# 階段 1：解除僵死船隊之卡住專線（含 pause_with_alert 停用殘留）、清除停泊鎖、安全卸載或變現滯留餘貨
		for fl_h_v in fls:
			var fl_h: Fleet.FleetInstance = fl_h_v
			if fl_h.status == Fleet.STATUS_DOCKED and fl_h.current_port_id != null and (not fl_h.is_repairing(tick_idx)) and (not fl_h.in_combat) and fl_h.voyage == null and int(_fleet_idle_days.get(fl_h.fleet_id, 0)) >= _zombie_idle_days_threshold:
				_heal_stuck_fleet_route_and_cargo(world, fl_h, tid, day_index, tick_idx)

		# 階段 2：同港 >= 2 支閒置空艙自由船隊整併
		var idle_by_port: Dictionary = {}
		for fl_v3 in fls:
			var fl3: Fleet.FleetInstance = fl_v3
			var c_sum3: int = 0
			for g_s3 in fl3.cargo_hold.list_goods():
				c_sum3 += fl3.cargo_hold.quantity_of(g_s3)
			if fl3.status == Fleet.STATUS_DOCKED and fl3.current_port_id != null and (not fl3.is_repairing(tick_idx)) and (not fl3.in_combat) and fl3.voyage == null and (not bool(world.has_active_auto_route(fl3))) and c_sum3 == 0 and int(_fleet_idle_days.get(fl3.fleet_id, 0)) >= _zombie_idle_days_threshold:
				var p_id: String = String(fl3.current_port_id)
				if not idle_by_port.has(p_id):
					idle_by_port[p_id] = []
				(idle_by_port[p_id] as Array).append(fl3)

		var removed_fids: Dictionary = {}
		var pkeys: Array = idle_by_port.keys()
		pkeys.sort()
		var acct_ref: Array = [trader_type, tid]
		for pk_v in pkeys:
			var grp: Array = idle_by_port[pk_v]
			if grp.size() < 2:
				continue
			grp.sort_custom(func(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
				if a.ships.size() != b.ships.size():
					return a.ships.size() > b.ships.size()
				return a.fleet_id < b.fleet_id
			)
			var target: Fleet.FleetInstance = grp[0]
			var tf_z: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
			var eff_max_ships: int = maxi(1, int(tf_z.get("max_ships_per_fleet", _max_ships_per_fleet)))
			for i in range(1, grp.size()):
				if target.ships.size() >= eff_max_ships:
					break
				var donor: Fleet.FleetInstance = grp[i]
				if target.ships.size() + donor.ships.size() <= eff_max_ships:
					var donor_ships: Array = donor.ships.duplicate()
					var ae = world.accounting_engine()
					if ae != null:
						ae.retire_fleets_for_reorg(acct_ref, [donor.fleet_id])
					world.fleet_registry().remove_fleet(donor.fleet_id)
					for sh_d in donor_ships:
						world.fleet_registry().add_ship_to_fleet(target.fleet_id, sh_d)
					_fleet_idle_days.erase(donor.fleet_id)
					_fleet_last_state.erase(donor.fleet_id)
					removed_fids[donor.fleet_id] = true
					_fleet_idle_days[target.fleet_id] = 0
					_fleets_consolidated += 1
					_last_consolidate_day[tid] = day_index
				else:
					var slots: int = eff_max_ships - target.ships.size()
					var donor_ships_p: Array = donor.ships.duplicate()
					if slots <= 0 or slots >= donor_ships_p.size():
						continue
					var split_idx: int = donor_ships_p.size() - slots
					var kept_ships: Array = donor_ships_p.slice(0, split_idx)
					var moved_ships: Array = donor_ships_p.slice(split_idx, donor_ships_p.size())
					var target_ship_ids: Dictionary = {}
					for sh_t in target.ships:
						target_ship_ids[String((sh_t as Dictionary)["ship_id"])] = true
					var has_dup: bool = false
					for sh_m in moved_ships:
						if target_ship_ids.has(String((sh_m as Dictionary)["ship_id"])):
							has_dup = true
							break
					if has_dup:
						continue
					var target_ships_next: Array = target.ships.duplicate()
					target_ships_next.append_array(moved_ships)
					if not donor.replace_ships(kept_ships):
						continue
					if not target.replace_ships(target_ships_next):
						donor.replace_ships(donor_ships_p)
						continue
					_fleet_idle_days[donor.fleet_id] = 0
					_fleet_idle_days[target.fleet_id] = 0
					_fleets_consolidated += 1
					_last_consolidate_day[tid] = day_index

		# 階段 3：對仍長期滯留（單隊或整併達上限後剩餘）之僵死船隊補齊水手並確定性派往鄰近活躍港交回 TraderAI
		for fl_r_v in fls:
			var fl_r: Fleet.FleetInstance = fl_r_v
			if removed_fids.has(fl_r.fleet_id):
				continue
			if int(_fleet_idle_days.get(fl_r.fleet_id, 0)) < _zombie_idle_days_threshold:
				continue
			if fl_r.status != Fleet.STATUS_DOCKED or fl_r.current_port_id == null or fl_r.voyage != null or fl_r.in_combat or fl_r.is_repairing(tick_idx) or fl_r.ships.is_empty():
				continue
			var cur_p_r: String = String(fl_r.current_port_id)
			if (not fl_r.has_min_crew_to_depart) and tavern_mgr != null and bool(tavern_mgr.enabled()):
				tavern_mgr.auto_resupply_docked_fleet(world, fl_r, cur_p_r, day_index)
			if (not fl_r.has_min_crew_to_depart) or fl_r.is_repairing(tick_idx) or bool(world.fleet_requires_mandatory_repair(fl_r)):
				continue
			if tick_idx < fl_r.earliest_departure_tick(min_stay_ticks):
				continue
			var c_sum_r: int = 0
			for g_sr in fl_r.cargo_hold.list_goods():
				c_sum_r += fl_r.cargo_hold.quantity_of(g_sr)
			var dest_p: String = _choose_zombie_relocation_port(world, tid, cur_p_r, c_sum_r > 0, day_index)
			if dest_p.is_empty():
				continue
			var dep_r: Dictionary = world.depart_fleet_with_hooks(fl_r.fleet_id, dest_p, tick_idx)
			if bool(dep_r.get("ok", false)):
				_fleet_idle_days[fl_r.fleet_id] = 0
				_fleet_last_state[fl_r.fleet_id] = "|1|%d" % c_sum_r


func _can_branch_to_port(world: Variant, trader_id: String, cash_bf: Array, city_id: String) -> bool:
	if _is_wealthy_tier(cash_bf):
		return true
	var home: String = String(_rival_home_ports.get(trader_id, ""))
	if home.is_empty() or city_id == home:
		return true
	var hc: String = String(_city_circles.get(home, ""))
	var cc: String = String(_city_circles.get(city_id, ""))
	if not hc.is_empty() and not cc.is_empty() and hc == cc:
		return true
	var sc = world.sea_chart()
	if sc != null:
		for ln in sc.neighbors(home):
			if String(ln["to"]) == city_id or String(ln["from"]) == city_id:
				return true
	return false


func _get_port_hop_graph(world: Variant) -> Dictionary:
	var sc = world.sea_chart()
	if sc == null:
		return {"hop1": {}, "hop2": {}}
	var cache_key: int = sc.get_instance_id()
	if _port_hop_cache.has(cache_key):
		return _port_hop_cache[cache_key] as Dictionary
	var port_ids: Dictionary = {}
	var queue: Array[String] = []
	for cid_s in world.list_city_ids():
		var cstr: String = String(cid_s)
		port_ids[cstr] = true
		queue.append(cstr)
	queue.sort()
	var adj: Dictionary = {}
	var visited: Dictionary = {}
	var q_idx: int = 0
	while q_idx < queue.size():
		var u: String = queue[q_idx]
		q_idx += 1
		if visited.has(u):
			continue
		visited[u] = true
		for ln_v in sc.neighbors(u):
			var ln: Dictionary = ln_v as Dictionary
			var from_id: String = String(ln["from"])
			var to_id: String = String(ln["to"])
			var v: String = to_id if from_id == u else from_id
			if not adj.has(u):
				adj[u] = {}
			if not adj.has(v):
				adj[v] = {}
			(adj[u] as Dictionary)[v] = true
			(adj[v] as Dictionary)[u] = true
			if not visited.has(v):
				queue.append(v)

	var hop1: Dictionary = {}
	for p_v in port_ids:
		var p: String = String(p_v)
		var nbrs: Dictionary = {}
		var p_adj: Dictionary = adj.get(p, {}) as Dictionary
		for mid_v in p_adj:
			var mid: String = String(mid_v)
			if mid == p:
				continue
			if port_ids.has(mid):
				nbrs[mid] = true
			else:
				var m_adj: Dictionary = adj.get(mid, {}) as Dictionary
				for n2_v in m_adj:
					var n2: String = String(n2_v)
					if port_ids.has(n2) and n2 != p:
						nbrs[n2] = true
		hop1[p] = nbrs

	var hop2: Dictionary = {}
	for p_v in port_ids:
		var p: String = String(p_v)
		var n2_set: Dictionary = {}
		var p_h1: Dictionary = hop1.get(p, {}) as Dictionary
		for mid_v in p_h1:
			var m_h1: Dictionary = hop1.get(String(mid_v), {}) as Dictionary
			for n2_v in m_h1:
				var n2: String = String(n2_v)
				if n2 != p and not p_h1.has(n2):
					n2_set[n2] = true
		hop2[p] = n2_set

	var res: Dictionary = {"hop1": hop1, "hop2": hop2}
	_port_hop_cache[cache_key] = res
	return res


func _try_establish_branch_warehouse(
		world: Variant,
		trader_id: String,
		known_ports: Dictionary,
		cash_bf: Array,
		avail_bf: Array) -> bool:
	var ind_wh: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	if not bool(ind_wh.get("industrial_expansion_enabled", true)):
		return false
	var owned_ports: Array[String] = _trader_warehouse_ports(world, trader_id)
	if owned_ports.size() >= _max_warehouses(cash_bf):
		return false
	if BigFrac.cmp(avail_bf, _warehouse_establish_fee) < 0:
		return false
	var owned_set: Dictionary = {}
	var covered_specs: Dictionary = {}
	for op in owned_ports:
		owned_set[op] = true
		var op_sim = world.get_city(op)
		if op_sim != null:
			for sg_v in op_sim.specialty_goods():
				covered_specs[String(sg_v)] = true
	var home: String = String(_rival_home_ports.get(trader_id, ""))
	var hop_g: Dictionary = _get_port_hop_graph(world)
	var hop1_map: Dictionary = hop_g["hop1"] as Dictionary
	var hop2_map: Dictionary = hop_g["hop2"] as Dictionary
	var home_h1: Dictionary = hop1_map.get(home, {}) as Dictionary if not home.is_empty() else {}
	var home_h2: Dictionary = hop2_map.get(home, {}) as Dictionary if not home.is_empty() else {}
	var other_ai_ids: Array[String] = []
	for tid_v in _rival_doctrines:
		var tid_s: String = String(tid_v)
		if tid_s != trader_id:
			other_ai_ids.append(tid_s)
	other_ai_ids.sort()

	var kkeys: Array = known_ports.keys()
	kkeys.sort()
	var best_score: int = REBUILD_SCORE_FLOOR
	var chosen: String = ""
	for cid_v in kkeys:
		var cid: String = String(cid_v)
		if owned_set.has(cid):
			continue
		if not _can_branch_to_port(world, trader_id, cash_bf, cid):
			continue
		var sim = world.get_city(cid)
		var score: int = 0
		if cid == home:
			score += _branch_wh_score_home
		elif not home.is_empty():
			if home_h1.has(cid):
				score += _branch_wh_score_hop1
			elif home_h2.has(cid):
				score += _branch_wh_score_hop2
		var uncovered: int = 0
		for sg_v in sim.specialty_goods():
			if not covered_specs.has(String(sg_v)):
				uncovered += 1
		score += uncovered * _branch_wh_score_uncovered_specialty
		var other_cnt: int = 0
		for oid in other_ai_ids:
			if world.get_trader_warehouse(cid, oid) != null:
				other_cnt += 1
		score -= other_cnt * _branch_wh_penalty_other_ai
		if score > best_score:
			best_score = score
			chosen = cid
	if chosen.is_empty():
		return false
	var m_scale: int = int(world.config()["money_scale"])
	var fee_raw: int = BigFrac.floor_int(BigFrac.mul(_warehouse_establish_fee, BigFrac.from_int(m_scale)))
	var res: Dictionary = world.establish_trader_warehouse(trader_id, chosen, fee_raw)
	if bool(res.get("ok", false)):
		_warehouses_established += 1
		return true
	return false


func _max_concurrent_constructions(cash_bf: Array) -> int:
	return 2 if _is_wealthy_tier(cash_bf) else 1


func _count_active_construction_sites(world: Variant, trader_id: String) -> int:
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var cnt: int = 0
	for cid_s in world.list_city_ids():
		var cm = world.get_city(cid_s).construction_manager()
		if cm == null:
			continue
		for pv in cm.active_projects():
			var po: Array = (pv as Dictionary).get("owner_account", [])
			if po.size() >= 2 and String(po[0]) == trader_type and String(po[1]) == trader_id:
				cnt += 1
	return cnt


func _estimate_workshop_daily_net_margin(
		sim: Variant,
		acct_ref: Array,
		output_good_id: String,
		full_output_qty_raw: int,
		full_input_demands: Array,
		worker_class: int,
		max_workers: int,
		tier: int,
		q_scale: int) -> Array:
	var mkt = sim.market()
	var eff_tax_bf: Array = BigFrac.from_int_frac(mkt.effective_trade_tax_rate(acct_ref))
	var rev_bf: Array = BigFrac.mul(
		BigFrac.make_ints(full_output_qty_raw, q_scale),
		BigFrac.from_int_frac(mkt.current_price(output_good_id))
	)
	var inp_bf: Array = BigFrac.zero()
	for id_v in full_input_demands:
		var ip: Array = id_v
		inp_bf = BigFrac.add(
			inp_bf,
			BigFrac.mul(
				BigFrac.make_ints(int(ip[1]), q_scale),
				BigFrac.from_int_frac(mkt.current_price(String(ip[0])))
			)
		)
	var inp_with_tax_bf: Array = BigFrac.mul(inp_bf, BigFrac.add(BigFrac.one(), eff_tax_bf))
	var sim_cfg: Dictionary = sim.config() as Dictionary
	var wages_map: Dictionary = sim_cfg.get("wages_by_class", {}) as Dictionary
	var wage_unit_bf: Array = wages_map.get(worker_class, BigFrac.zero()) as Array
	var wage_cost_bf: Array = BigFrac.mul(BigFrac.from_int(max_workers), wage_unit_bf)
	var land_rent_bf: Array = BigFrac.zero()
	if bool(sim_cfg.get("land_rent_enabled", false)):
		var w_lr_map: Dictionary = sim_cfg.get("workshop_land_rent_by_tier", {}) as Dictionary
		var rent_base_bf: Array = w_lr_map.get(tier, BigFrac.zero()) as Array
		var rent_mult_bf: Array = sim._effective_workshop_land_rent_multiplier(acct_ref)
		land_rent_bf = BigFrac.mul(rent_base_bf, rent_mult_bf)
	return BigFrac.sub(BigFrac.sub(BigFrac.sub(rev_bf, inp_with_tax_bf), wage_cost_bf), land_rent_bf)


func _has_viable_input_supply(
		world: Variant,
		trader_id: String,
		city_id: String,
		output_good_id: String,
		full_output_qty_raw: int,
		full_input_demands: Array,
		worker_class: int,
		max_workers: int,
		tier: int,
		cash_bf: Array) -> bool:
	if full_input_demands.is_empty():
		return true
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var sim = world.get_city(city_id)
	var mkt = sim.market()
	var q_scale: int = int(world.config()["qty_scale"])
	var spot_margin_bf: Array = _estimate_workshop_daily_net_margin(
		sim, acct_ref, output_good_id, full_output_qty_raw, full_input_demands,
		worker_class, max_workers, tier, q_scale
	)
	var spot_profitable: bool = BigFrac.sign_of(spot_margin_bf) > 0

	var owned_wh_ports: Array[String] = _trader_warehouse_ports(world, trader_id)
	var active_liners: Array = []
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == trader_id:
			if bool(world.has_active_auto_route(fl)):
				active_liners.append(fl)
	var has_free_liner_cap: bool = active_liners.size() < _max_liners(cash_bf)

	for id_v in full_input_demands:
		var ip: Array = id_v
		var ig: String = String(ip[0])
		var need_buf_raw: int = int(ip[1]) * _workshop_input_buffer_days
		if spot_profitable and int(mkt.max_buyable_quantity(ig)) >= need_buf_raw:
			continue
		var has_origin_wh: bool = false
		for cp in owned_wh_ports:
			if cp != city_id and world.get_city(cp).specialty_goods().has(ig):
				has_origin_wh = true
				break
		if has_origin_wh:
			if has_free_liner_cap:
				continue
			var has_existing_supply_liner: bool = false
			for fl_a_v in active_liners:
				var fl_a: Fleet.FleetInstance = fl_a_v
				var ctrl: AutoRoute.RouteController = world.get_player_auto_route(fl_a.fleet_id)
				if ctrl == null:
					continue
				var has_src: bool = false
				var has_dst: bool = false
				for stop_v in ctrl.stops():
					var stop: Dictionary = stop_v as Dictionary
					var port_id: String = String(stop.get("port_id", ""))
					for act_v in (stop.get("actions", []) as Array):
						var act: Dictionary = act_v as Dictionary
						if String(act.get("good_id", "")) != ig:
							continue
						var at: String = String(act.get("action_type", ""))
						if at == AutoRoute.ACTION_BUY_FROM_MARKET or at == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
							has_src = true
						if port_id == city_id and at == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
							has_dst = true
				if has_src and has_dst:
					has_existing_supply_liner = true
					break
			if has_existing_supply_liner:
				continue
		return false
	return true


func _procure_private_warehouse_inputs(world: Variant, trader_id: String, day_index: int) -> void:
	var led: Ledger = world.ledger()
	var buyer_idx: int = led.find_account(Ledger.AccountType.TRADER, trader_id)
	if buyer_idx < 0:
		return
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var q_scale: int = int(world.config()["qty_scale"])
	var m_scale: int = int(world.config()["money_scale"])
	var guard: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, trader_id, _working_capital_per_ship, _working_capital_reserve)
	var avail_bf: Array = guard["available_bf"] as Array
	var avail_raw: int = BigFrac.floor_int(BigFrac.mul(avail_bf, BigFrac.from_int(m_scale)))
	if avail_raw <= 0:
		return

	for cid in _trader_warehouse_ports(world, trader_id):
		if avail_raw <= 0:
			break
		var wh: Warehouse = world.get_trader_warehouse(cid, trader_id)
		if wh == null:
			continue
		var sim = world.get_city(cid)
		var mkt = sim.market()
		var target_raw_by_good: Dictionary = {}
		for ws in sim.workshops():
			var wo: Array = ws.owner_account
			if ws.is_mothballed or ws.full_input_demands.is_empty():
				continue
			if wo.size() < 2 or String(wo[0]) != trader_type or String(wo[1]) != trader_id:
				continue
			var net_margin_bf: Array = _estimate_workshop_daily_net_margin(
				sim, acct_ref, String(ws.output_good_id), int(ws.full_output_qty_raw),
				ws.full_input_demands, int(ws.worker_class), int(ws.max_workers), int(ws.tier), q_scale
			)
			if BigFrac.sign_of(net_margin_bf) <= 0:
				continue
			for id_v in ws.full_input_demands:
				var ip: Array = id_v
				var ig: String = String(ip[0])
				target_raw_by_good[ig] = int(target_raw_by_good.get(ig, 0)) + int(ip[1]) * _workshop_input_buffer_days
		var gids: Array = target_raw_by_good.keys()
		gids.sort()
		for gid_v in gids:
			if avail_raw <= 0:
				break
			var gid: String = String(gid_v)
			var target_raw: int = int(target_raw_by_good[gid])
			var have_raw: int = wh.quantity_of(gid)
			var deficit_raw: int = target_raw - have_raw
			if deficit_raw <= 0:
				continue
			var max_mkt_raw: int = int(mkt.max_buyable_quantity(gid))
			var buy_raw: int = mini(deficit_raw, max_mkt_raw)
			var buy_units: int = int(buy_raw / q_scale)
			if buy_units <= 0:
				continue
			var exec_raw: int = buy_units * q_scale
			var q: Dictionary = mkt.quote_buy(gid, exec_raw, buyer_idx)
			if q.is_empty():
				continue
			var cost_raw: int = -int(q.get("net_cash_delta_raw", 0))
			if cost_raw > avail_raw:
				var est_units: int = BigFrac.floor_int(BigFrac.mul(BigFrac.make_ints(avail_raw, cost_raw), BigFrac.from_int(buy_units))) if cost_raw > 0 else 0
				var chosen_units: int = 0
				while est_units > 0:
					var cand_raw: int = est_units * q_scale
					var cand_q: Dictionary = mkt.quote_buy(gid, cand_raw, buyer_idx)
					if not cand_q.is_empty():
						var cand_cost: int = -int(cand_q.get("net_cash_delta_raw", 0))
						if cand_cost <= avail_raw:
							chosen_units = est_units
							exec_raw = cand_raw
							cost_raw = cand_cost
							break
					est_units -= 1
				if chosen_units <= 0:
					continue
			var audit_on_buy: bool = _audit_enabled(world) and world.has_method("set_audit_trade_context") and world.has_method("clear_audit_trade_context")
			if audit_on_buy:
				world.set_audit_trade_context({
					"fleet_id": "",
					"is_liner": false,
					"intel_source": "live",
					"intel_age_days": 0,
				})
			var res: Dictionary = mkt.buy_from_city(day_index, buyer_idx, gid, exec_raw, wh)
			if not res.is_empty():
				if world.has_method("_consume_accounting_events"):
					world._consume_accounting_events(res.get("accounting_events", []))
				avail_raw = maxi(0, avail_raw - cost_raw)
				_private_inputs_procured_qty_raw += exec_raw
			if audit_on_buy:
				world.clear_audit_trade_context()


func _clear_private_warehouse_surplus(world: Variant, trader_id: String, day_index: int) -> void:
	var led: Ledger = world.ledger()
	var seller_idx: int = led.find_account(Ledger.AccountType.TRADER, trader_id)
	if seller_idx < 0:
		return
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var q_scale: int = int(world.config()["qty_scale"])
	var input_buffer_days: int = _workshop_input_buffer_days
	var ar_rules_v: Variant = world.auto_route_rules() if world.has_method("auto_route_rules") else {}
	var unload_target_days: int = int((ar_rules_v as Dictionary).get("workshop_unload_target_days", 0)) if (ar_rules_v is Dictionary) else 0
	var effective_reserve_days: int = maxi(input_buffer_days, unload_target_days)
	var audit_on_sell: bool = _audit_enabled(world) and world.has_method("set_audit_trade_context") and world.has_method("clear_audit_trade_context")
	for cid in _trader_warehouse_ports(world, trader_id):
		var wh: Warehouse = world.get_trader_warehouse(cid, trader_id)
		if wh == null:
			continue
		var sim = world.get_city(cid)
		var reserve_raw: Dictionary = {}
		for ws in sim.workshops():
			var wo: Array = ws.owner_account
			if (not ws.is_mothballed) and wo.size() >= 2 and String(wo[0]) == trader_type and String(wo[1]) == trader_id:
				for id_v in ws.full_input_demands:
					var ip: Array = id_v
					var ig: String = String(ip[0])
					reserve_raw[ig] = int(reserve_raw.get(ig, 0)) + int(ip[1]) * effective_reserve_days
		var cm = sim.construction_manager()
		if cm != null:
			for pv in cm.active_projects():
				var proj: Dictionary = pv
				var po: Array = proj.get("owner_account", [])
				if po.size() < 2 or String(po[0]) != trader_type or String(po[1]) != trader_id:
					continue
				var del_m: Dictionary = {}
				var del_v: Variant = proj.get("delivered_materials", [])
				if del_v is Dictionary:
					del_m = del_v as Dictionary
				elif del_v is Array:
					for dp_v in (del_v as Array):
						var dp: Array = dp_v
						if dp.size() >= 2:
							del_m[String(dp[0])] = int(dp[1])
				var req_v: Variant = proj.get("required_materials", [])
				if req_v is Array:
					for rp_v in (req_v as Array):
						var rp: Array = rp_v
						if rp.size() >= 2:
							var mg: String = String(rp[0])
							var rem_m: int = maxi(0, int(rp[1]) - int(del_m.get(mg, 0)))
							if rem_m > 0:
								reserve_raw[mg] = int(reserve_raw.get(mg, 0)) + rem_m
		var gids: Array = wh.list_goods()
		gids.sort()
		var mkt = sim.market()
		for gid_v in gids:
			var gid: String = String(gid_v)
			var have_raw: int = wh.quantity_of(gid)
			var keep_raw: int = int(reserve_raw.get(gid, 0))
			var excess_raw: int = have_raw - keep_raw
			if excess_raw < q_scale:
				continue
			var sell_raw: int = int(excess_raw / q_scale) * q_scale
			if sell_raw <= 0:
				continue
			var q: Dictionary = mkt.quote_sell(gid, sell_raw, seller_idx)
			if q.is_empty():
				continue
			if int(q.get("trade_amount_raw", 0)) <= int(q.get("city_tax_raw", 0)) + int(q.get("gov_tax_raw", 0)):
				continue
			if audit_on_sell:
				world.set_audit_trade_context({
					"fleet_id": "",
					"is_liner": false,
					"intel_source": "live",
					"intel_age_days": 0,
				})
			var res: Dictionary = mkt.sell_to_city(day_index, seller_idx, gid, sell_raw, wh)
			if not res.is_empty() and world.has_method("_consume_accounting_events"):
				world._consume_accounting_events(res.get("accounting_events", []))
			if audit_on_sell:
				world.clear_audit_trade_context()


func _try_start_housing(
		world: Variant,
		trader_id: String,
		cat: Dictionary,
		wh_ports: Array[String],
		cash_bf: Array,
		avail_bf: Array,
		day_index: int) -> bool:
	var ind_h: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	if not bool(ind_h.get("industrial_expansion_enabled", true)):
		return false
	if cat.is_empty():
		return false
	if _count_active_construction_sites(world, trader_id) >= _max_concurrent_constructions(cash_bf):
		return false
	var m_scale: int = int(world.config()["money_scale"])
	var q_scale: int = int(world.config()["qty_scale"])
	var req_mats: Dictionary = cat.get("housing_required_materials_raw", {}) as Dictionary
	var base_prices: Dictionary = cat.get("base_prices", {}) as Dictionary
	var cash_cost_raw: int = int(cat.get("housing_cash_cost_raw", 0))
	var mat_buf_bf: Array = BigFrac.mul(_estimate_mats_bf(req_mats, base_prices, q_scale), BigFrac.make_ints(3, 2))
	var need_bf: Array = BigFrac.add(BigFrac.make_ints(cash_cost_raw, m_scale), mat_buf_bf)
	if BigFrac.cmp(avail_bf, need_bf) < 0:
		return false
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var beds: int = int(cat.get("housing_standard_beds", 40))
	var build_days: int = int(cat.get("housing_build_days", 14))
	for cid in wh_ports:
		var sim = world.get_city(cid)
		var cm = sim.construction_manager()
		if cm == null:
			continue
		var has_active: bool = false
		for pv in cm.active_projects():
			var po: Array = (pv as Dictionary).get("owner_account", [])
			if po.size() >= 2 and String(po[0]) == trader_type and String(po[1]) == trader_id and (pv as Dictionary).get("housing_spec", null) != null:
				has_active = true
				break
		if has_active:
			continue
		var t_beds: int = sim.total_beds()
		var t_pop: int = sim.total_population()
		if t_beds <= 0:
			continue
		if BigFrac.cmp(BigFrac.make_ints(t_pop, t_beds), _housing_trigger_occupancy_ratio) < 0:
			continue
		var wh: Warehouse = world.get_trader_warehouse(cid, trader_id)
		if wh == null:
			continue
		var res: Dictionary = sim.start_housing_construction({
			"owner_account": acct_ref,
			"owner_warehouse": wh,
			"beds": beds,
			"required_materials": req_mats,
			"base_prices": base_prices,
			"total_build_days": build_days,
			"cash_cost_raw": cash_cost_raw,
			"round_index": day_index,
		})
		if bool(res.get("ok", false)):
			var proj: Dictionary = res.get("project", {}) as Dictionary
			var h_spec: Dictionary = proj.get("housing_spec", {}) as Dictionary if proj.get("housing_spec", null) is Dictionary else {}
			var bid: String = String(h_spec.get("building_id", ""))
			var g = world.city_grid_of(cid)
			if g != null:
				g.place_construction_site(String(proj.get("project_id", "")), "housing", bid, trader_id, "", 1, 1, -1, -1, 2, 2)
			_housings_started += 1
			_audit_event(world, "build_housing", {
				"trader_id": trader_id,
				"port_id": cid,
				"building_id": bid,
				"beds": beds,
				"day_index": day_index,
			})
			return true
	return false


func _can_build_greenfield_for_class(world: Variant, sim: Variant, _w_cls: int, max_workers: int) -> bool:
	var sum_active: int = 0
	var sum_cap: int = 0
	var sum_max: int = 0
	var has_active_ws: bool = false
	for ws2 in sim.workshops():
		if not ws2.is_mothballed:
			has_active_ws = true
			sum_active += int(ws2.active_workers)
			sum_cap += int(ws2.effective_max_workers())
			sum_max += int(ws2.max_workers)
	var ce: Variant = world.city_expansion_handler() if world.has_method("city_expansion_handler") else null
	var ce_cfg: Dictionary = (ce as Object).call("config") as Dictionary if ce != null and (ce as Object).has_method("config") else {}
	if has_active_ws and ce_cfg.has("existing_workshop_min_occupancy_ratio"):
		var min_occ_bf: Array = ce_cfg["existing_workshop_min_occupancy_ratio"] as Array
		if sum_cap <= 0 or BigFrac.cmp(BigFrac.make_ints(sum_active, sum_cap), min_occ_bf) < 0:
			return false
	var pops: Dictionary = sim.populations()
	var employable: int = (
		int(pops.get(Settlement.ResidentClass.POOR, 0))
		+ int(pops.get(Settlement.ResidentClass.MIDDLE, 0))
		+ int(pops.get(Settlement.ResidentClass.ELITE, 0))
	)
	var used_w: int = sum_active if _use_active_workers_for_greenfield_check else sum_max
	var free_w: int = maxi(0, employable - used_w)
	return free_w >= maxi(1, int(max_workers / 2))


func _try_start_workshop(
		world: Variant,
		trader_id: String,
		cat: Dictionary,
		wh_ports: Array[String],
		cash_bf: Array,
		avail_bf: Array,
		day_index: int) -> bool:
	var ind_w: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	if not bool(ind_w.get("industrial_expansion_enabled", true)):
		return false
	var max_gf_ws_per_city: int = int(ind_w.get("greenfield_max_workshops_per_city", _greenfield_max_workshops_per_city))
	if cat.is_empty():
		return false
	if _count_active_construction_sites(world, trader_id) >= _max_concurrent_constructions(cash_bf):
		return false
	var m_scale: int = int(world.config()["money_scale"])
	var q_scale: int = int(world.config()["qty_scale"])
	var recipes: Dictionary = cat.get("recipes_by_output", {}) as Dictionary
	var req_by_tier: Dictionary = cat.get("workshop_required_materials_by_tier_raw", {}) as Dictionary
	var cash_by_tier: Dictionary = cat.get("workshop_cash_cost_by_tier_raw", {}) as Dictionary
	var base_prices: Dictionary = cat.get("base_prices", {}) as Dictionary
	var build_days: int = int(cat.get("workshop_build_days", 20))
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var doc: String = String(_rival_doctrines.get(trader_id, "bulk_lifeline"))
	var aff: Dictionary = DOCTRINE_GOOD_AFFINITY.get(doc, {}) as Dictionary

	var best_score: Array = BigFrac.from_int(-100000000)
	var best_cid: String = ""
	var best_gid: String = ""
	var best_rec: Dictionary = {}

	var ce_obj: Variant = world.city_expansion_handler() if world.has_method("city_expansion_handler") else null
	var ce_cfg: Dictionary = (ce_obj as Object).call("config") as Dictionary if ce_obj != null and (ce_obj as Object).has_method("config") else {}
	var has_ce_margin: bool = ce_cfg.has("min_expansion_margin_ratio")
	var has_ce_high_px: bool = ce_cfg.has("high_price_ratio_of_base")
	var rkeys: Array = recipes.keys()
	rkeys.sort()
	for cid in wh_ports:
		var sim = world.get_city(cid)
		var cm = sim.construction_manager()
		if cm == null:
			continue
		var has_active: bool = false
		for pv in cm.active_projects():
			var po: Array = (pv as Dictionary).get("owner_account", [])
			if po.size() >= 2 and String(po[0]) == trader_type and String(po[1]) == trader_id and (pv as Dictionary).get("workshop_spec", null) != null:
				has_active = true
				break
		if has_active:
			continue
		var owned_ws: int = 0
		for ws in sim.workshops():
			if ws.owner_account.size() >= 2 and String(ws.owner_account[0]) == trader_type and String(ws.owner_account[1]) == trader_id:
				owned_ws += 1
		if owned_ws >= max_gf_ws_per_city:
			continue
		var mkt = sim.market()
		var tracked: PackedStringArray = sim.tracked_goods()
		var specs: Dictionary = sim.specialty_goods()
		for gid_v in rkeys:
			var gid: String = String(gid_v)
			if not specs.has(gid):
				continue
			var rec: Dictionary = recipes[gid_v]
			var tier: int = int(rec.get("tier", 1))
			var is_t2_t3: bool = (tier >= 2) or PRIORITY_T2_T3_GOODS.has(gid)
			var w_cls: int = int(rec.get("worker_class", 0))
			var max_w: int = int(rec.get("max_workers", 1))
			if not _can_build_greenfield_for_class(world, sim, w_cls, max_w):
				continue
			if not req_by_tier.has(tier) or not cash_by_tier.has(tier):
				continue
			var req_mats: Dictionary = req_by_tier[tier] as Dictionary
			var cash_cost_raw: int = int(cash_by_tier[tier])
			var mat_buf_bf: Array = BigFrac.mul(_estimate_mats_bf(req_mats, base_prices, q_scale), _greenfield_materials_buffer_multiplier)
			var need_bf: Array = BigFrac.add(BigFrac.make_ints(cash_cost_raw, m_scale), mat_buf_bf)
			if BigFrac.cmp(avail_bf, need_bf) < 0:
				continue
			var out_q_raw: int = int(rec.get("full_output_qty_raw", 0))
			var out_px_bf: Array = BigFrac.from_int_frac(mkt.current_price(gid))
			var rev_bf: Array = BigFrac.mul(BigFrac.make_ints(out_q_raw, q_scale), out_px_bf)
			var inp_bf: Array = BigFrac.zero()
			for id_v in (rec.get("full_input_demands", []) as Array):
				var pair: Array = id_v
				inp_bf = BigFrac.add(inp_bf, BigFrac.mul(BigFrac.make_ints(int(pair[1]), q_scale), BigFrac.from_int_frac(mkt.current_price(String(pair[0])))))
			var margin_bf: Array = BigFrac.sub(rev_bf, inp_bf)
			if BigFrac.sign_of(rev_bf) <= 0 or BigFrac.sign_of(margin_bf) <= 0:
				continue
			if has_ce_margin:
				var min_mr_bf: Array = ce_cfg["min_expansion_margin_ratio"] as Array
				if BigFrac.cmp(BigFrac.div(margin_bf, rev_bf), min_mr_bf) < 0:
					continue
			var band: int = int(mkt.current_band(gid))
			var is_high_px: bool = false
			if has_ce_high_px:
				var base_px_v: Variant = base_prices.get(gid, null)
				var base_px_bf: Array = base_px_v as Array if base_px_v is Array else BigFrac.zero()
				var high_px_ratio_bf: Array = ce_cfg["high_price_ratio_of_base"] as Array
				is_high_px = BigFrac.sign_of(base_px_bf) > 0 and BigFrac.cmp(out_px_bf, BigFrac.mul(base_px_bf, high_px_ratio_bf)) >= 0
			var is_shortage: bool = band <= _greenfield_shortage_band_threshold
			if band > _greenfield_max_price_band and not is_high_px:
				continue
			if _greenfield_require_shortage_or_high_price and not (is_shortage or is_high_px):
				continue
			var inp_demands_r: Array = rec.get("full_input_demands", []) as Array
			if (not inp_demands_r.is_empty()) and (not _has_viable_input_supply(world, trader_id, cid, gid, out_q_raw, inp_demands_r, w_cls, max_w, tier, cash_bf)):
				continue
			var score_bf: Array = margin_bf
			if is_t2_t3:
				score_bf = BigFrac.add(score_bf, _greenfield_t2_t3_score_bonus)
			if aff.has(gid):
				score_bf = BigFrac.add(score_bf, _greenfield_doctrine_affinity_bonus)
			if is_shortage:
				score_bf = BigFrac.add(score_bf, _greenfield_shortage_score_bonus)
			if BigFrac.cmp(score_bf, best_score) > 0:
				best_score = score_bf
				best_cid = cid
				best_gid = gid
				best_rec = rec

	if best_cid.is_empty():
		return false
	var sim_b = world.get_city(best_cid)
	var wh_b: Warehouse = world.get_trader_warehouse(best_cid, trader_id)
	if wh_b == null:
		return false
	var b_tier: int = int(best_rec.get("tier", 1))
	var res_w: Dictionary = sim_b.start_workshop_construction({
		"owner_account": acct_ref,
		"owner_warehouse": wh_b,
		"worker_class": int(best_rec.get("worker_class", 0)),
		"max_workers": int(best_rec.get("max_workers", 1)),
		"output_good_id": best_gid,
		"full_output_qty_raw": int(best_rec.get("full_output_qty_raw", 0)),
		"full_input_demands": best_rec.get("full_input_demands", []),
		"required_materials": req_by_tier[b_tier],
		"base_prices": base_prices,
		"total_build_days": build_days,
		"cash_cost_raw": int(cash_by_tier[b_tier]),
		"round_index": day_index,
		"recipe_id": String(best_rec.get("recipe_id", best_gid)),
		"tier": b_tier,
	})
	if bool(res_w.get("ok", false)):
		var proj_w: Dictionary = res_w.get("project", {}) as Dictionary
		var w_spec: Dictionary = proj_w.get("workshop_spec", {}) as Dictionary if proj_w.get("workshop_spec", null) is Dictionary else {}
		var wid: String = String(w_spec.get("workshop_id", ""))
		var gw = world.city_grid_of(best_cid)
		if gw != null:
			gw.place_construction_site(String(proj_w.get("project_id", "")), "workshop", wid, trader_id, best_gid, b_tier, 1, -1, -1, 2, 2)
		_workshops_started += 1
		if b_tier >= 2 or PRIORITY_T2_T3_GOODS.has(best_gid):
			_workshops_t2_t3_started += 1
		if b_tier == 2:
			_workshops_t2_started += 1
		elif b_tier >= 3:
			_workshops_t3_started += 1
		_workshops_started_by_good[best_gid] = int(_workshops_started_by_good.get(best_gid, 0)) + 1
		_audit_event(world, "build_workshop", {
			"trader_id": trader_id,
			"port_id": best_cid,
			"workshop_id": wid,
			"good_id": best_gid,
			"tier": b_tier,
			"day_index": day_index,
		})
		return true
	return false


func _read_ce_rebuild_cfg(world: Variant) -> Dictionary:
	var ce: Variant = world.city_expansion_handler() if world.has_method("city_expansion_handler") else null
	var ce_cfg: Dictionary = (ce as Object).call("config") as Dictionary if ce != null and (ce as Object).has_method("config") else {}
	if ce_cfg.is_empty():
		return {
			"enabled": true,
			"cash_cost_mult": BigFrac.one(),
			"cooldown_days": DEFAULT_REBUILD_COOLDOWN_DAYS,
			"loss_window_days": DEFAULT_REBUILD_LOSS_WINDOW_DAYS,
			"ai_mat_buf_mult": BigFrac.from_int(2),
		}
	return {
		"enabled": bool(ce_cfg.get("workshop_rebuild_enabled", true)),
		"cash_cost_mult": _parse_bf_safe(ce_cfg.get("workshop_rebuild_cash_cost_multiplier", "1.00"), 1, 1),
		"cooldown_days": maxi(0, int(ce_cfg.get("workshop_rebuild_cooldown_days", DEFAULT_REBUILD_COOLDOWN_DAYS))),
		"loss_window_days": maxi(1, int(ce_cfg.get("workshop_rebuild_loss_window_days", DEFAULT_REBUILD_LOSS_WINDOW_DAYS))),
		"ai_mat_buf_mult": _parse_bf_safe(ce_cfg.get("workshop_rebuild_ai_material_buffer_multiplier", "2.00"), 2, 1),
	}


func _try_rebuild_workshop(
		world: Variant,
		trader_id: String,
		cat: Dictionary,
		wh_ports: Array[String],
		cash_bf: Array,
		avail_bf: Array,
		day_index: int) -> bool:
	var ind_r: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	if not bool(ind_r.get("industrial_expansion_enabled", true)):
		return false
	if cat.is_empty():
		return false
	var rb_cfg: Dictionary = _read_ce_rebuild_cfg(world)
	if not bool(rb_cfg.get("enabled", true)):
		return false
	if not world.has_method("rebuild_workshop"):
		return false

	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var doc: String = String(_rival_doctrines.get(trader_id, "bulk_lifeline"))
	var aff: Dictionary = DOCTRINE_GOOD_AFFINITY.get(doc, {}) as Dictionary
	var m_scale: int = int(world.config()["money_scale"])
	var q_scale: int = int(world.config()["qty_scale"])
	var max_gf_ws: int = maxi(1, int(ind_r.get("greenfield_max_workshops_per_city", _greenfield_max_workshops_per_city)))
	var cooldown_days: int = int(rb_cfg["cooldown_days"])
	var loss_window_days: int = int(rb_cfg["loss_window_days"])
	var cash_mult_bf: Array = rb_cfg["cash_cost_mult"] as Array
	var mat_buf_mult_bf: Array = rb_cfg["ai_mat_buf_mult"] as Array
	var recipes: Dictionary = cat.get("recipes_by_output", {}) as Dictionary
	var req_by_tier: Dictionary = cat.get("workshop_required_materials_by_tier_raw", {}) as Dictionary
	var cash_by_tier: Dictionary = cat.get("workshop_cash_cost_by_tier_raw", {}) as Dictionary
	var base_prices: Dictionary = cat.get("base_prices", {}) as Dictionary
	var rkeys: Array = recipes.keys()
	rkeys.sort()
	var sorted_wh: Array[String] = wh_ports.duplicate()
	sorted_wh.sort()

	var best_score_bf: Array = BigFrac.from_int(REBUILD_SCORE_FLOOR)
	var best_cid: String = ""
	var best_ws_id: String = ""
	var best_from_gid: String = ""
	var best_target_gid: String = ""

	for cid in sorted_wh:
		var sim = world.get_city(cid)
		if sim == null:
			continue
		var owned_ws_list: Array = []
		for ws in sim.workshops():
			if ws.owner_account.size() >= 2 and String(ws.owner_account[0]) == trader_type and String(ws.owner_account[1]) == trader_id:
				owned_ws_list.append(ws)
		if owned_ws_list.is_empty():
			continue
		var has_ws_plot: bool = _city_grid_has_buildable_plot(world, cid, "workshop")
		if owned_ws_list.size() < max_gf_ws and has_ws_plot:
			continue
		var mkt = sim.market()
		var tracked: PackedStringArray = sim.tracked_goods()
		var specs: Dictionary = sim.specialty_goods()
		for ws_e in owned_ws_list:
			var last_acq_i: int = int(ws_e.last_acquired_day) if ws_e.last_acquired_day != null else 0
			var base_day: int = maxi(int(ws_e.completed_day), last_acq_i)
			if day_index - base_day < cooldown_days:
				continue
			var is_idle: bool = bool(ws_e.is_mothballed) or int(ws_e.active_workers) == 0
			var is_losing: bool = false
			if (not is_idle) and sim.has_method("get_workshop_rolling_ebitda"):
				var eb: Dictionary = sim.get_workshop_rolling_ebitda(String(ws_e.workshop_id))
				if int(eb.get("recorded_days", 0)) >= loss_window_days and int(eb.get("sum_profit_raw", 0)) <= 0:
					is_losing = true
			if not (is_idle or is_losing):
				continue
			var ws_out_gid: String = String(ws_e.output_good_id)
			var ws_id_s: String = String(ws_e.workshop_id)
			for gid_v in rkeys:
				var gid: String = String(gid_v)
				if gid == ws_out_gid:
					continue
				if not specs.has(gid):
					continue
				var rec: Dictionary = recipes[gid_v]
				var tier: int = int(rec.get("tier", 1))
				var is_t2_t3: bool = (tier >= 2) or PRIORITY_T2_T3_GOODS.has(gid)
				var w_cls: int = int(rec.get("worker_class", 0))
				var max_w: int = int(rec.get("max_workers", 1))
				if not _can_build_greenfield_for_class(world, sim, w_cls, max_w):
					continue
				if not req_by_tier.has(tier) or not cash_by_tier.has(tier):
					continue
				var req_mats: Dictionary = req_by_tier[tier] as Dictionary
				var cash_cost_raw: int = int(cash_by_tier[tier])
				var need_bf: Array = BigFrac.add(
					BigFrac.mul(BigFrac.make_ints(cash_cost_raw, m_scale), cash_mult_bf),
					BigFrac.mul(_estimate_mats_bf(req_mats, base_prices, q_scale), mat_buf_mult_bf)
				)
				if BigFrac.cmp(avail_bf, need_bf) < 0:
					continue
				var out_q_raw: int = int(rec.get("full_output_qty_raw", 0))
				var inp_demands_r: Array = rec.get("full_input_demands", []) as Array
				var net_margin_bf: Array = _estimate_workshop_daily_net_margin(
					sim, acct_ref, gid, out_q_raw, inp_demands_r, w_cls, max_w, tier, q_scale
				)
				if BigFrac.sign_of(net_margin_bf) <= 0:
					continue
				if (not inp_demands_r.is_empty()) and (not _has_viable_input_supply(world, trader_id, cid, gid, out_q_raw, inp_demands_r, w_cls, max_w, tier, cash_bf)):
					continue
				var sc_bf: Array = net_margin_bf
				if is_t2_t3:
					sc_bf = BigFrac.add(sc_bf, _greenfield_t2_t3_score_bonus)
				if aff.has(gid):
					sc_bf = BigFrac.add(sc_bf, _greenfield_doctrine_affinity_bonus)
				if int(mkt.current_band(gid)) <= _greenfield_shortage_band_threshold:
					sc_bf = BigFrac.add(sc_bf, _greenfield_shortage_score_bonus)
				var better: bool = false
				if best_cid.is_empty():
					better = true
				else:
					var cmp_s: int = BigFrac.cmp(sc_bf, best_score_bf)
					if cmp_s != 0:
						better = cmp_s > 0
					elif cid != best_cid:
						better = cid < best_cid
					elif ws_id_s != best_ws_id:
						better = ws_id_s < best_ws_id
					else:
						better = gid < best_target_gid
				if better:
					best_score_bf = sc_bf
					best_cid = cid
					best_ws_id = ws_id_s
					best_from_gid = ws_out_gid
					best_target_gid = gid

	if best_cid.is_empty():
		return false
	var rb_res: Variant = world.call("rebuild_workshop", acct_ref, best_cid, best_ws_id, best_target_gid)
	var ok: bool = false
	if rb_res is Dictionary:
		ok = bool((rb_res as Dictionary).get("ok", false))
	elif typeof(rb_res) == TYPE_BOOL:
		ok = bool(rb_res)
	if ok:
		_workshops_rebuilt += 1
		_audit_event(world, "rebuild_workshop", {
			"trader_id": trader_id,
			"port_id": best_cid,
			"workshop_id": best_ws_id,
			"from_good_id": best_from_gid,
			"good_id": best_target_gid,
			"day_index": day_index,
		})
		return true
	return false


static func _start_stop_index_for_fleet(fl: Fleet.FleetInstance, stops: Array) -> int:
	var cur_p: String = String(fl.current_port_id) if fl.current_port_id != null else ""
	for idx in range(stops.size()):
		if String((stops[idx] as Dictionary).get("port_id", "")) == cur_p:
			return idx
	return 0


static func _max_cargo_hold_ticks(world: Variant) -> int:
	if world != null and world.has_method("trader_ai_handler"):
		var tai: Variant = world.call("trader_ai_handler")
		if tai != null and (tai as Object).has_method("config"):
			var tcfg: Dictionary = (tai as Object).call("config") as Dictionary
			var v1: int = int(tcfg.get("max_cargo_hold_ticks", 0))
			if v1 > 0:
				return v1
	if world != null and world.has_method("config"):
		var wcfg: Dictionary = world.call("config") as Dictionary
		var v2: int = int(wcfg.get("trader_max_cargo_hold_ticks", 0))
		if v2 > 0:
			return v2
	return DEFAULT_TRADER_MAX_CARGO_HOLD_TICKS


static func _est_fleet_leg_ticks(world: Variant, fl: Fleet.FleetInstance, port_a: String, port_b: String) -> int:
	if world == null or fl == null or port_a.is_empty() or port_b.is_empty() or port_a == port_b:
		return -1
	var sc: Variant = world.sea_chart()
	if sc == null:
		return -1
	var rt: Dictionary = (sc as SeaChart).shortest_route(port_a, port_b)
	if not bool(rt.get("ok", false)):
		return -1
	var total_dist: PackedInt64Array = (rt["route"] as Dictionary)["total"] as PackedInt64Array
	var spd: PackedInt64Array = fl.speed_cells_per_tick
	if spd.size() < 2 or int(spd[0]) <= 0:
		return -1
	var min_vt: int = int((world.config() as Dictionary).get("min_voyage_ticks", 1))
	var vt_r: Dictionary = SeaChart.compute_voyage_ticks(total_dist, spd, min_vt)
	if not bool(vt_r.get("ok", false)):
		return -1
	return int(vt_r["value"])


func _build_template_a_route(
		world: Variant,
		trader_id: String,
		ws_port: String,
		ws: Variant,
		other_ports: Array[String],
		live_ports: Dictionary,
		snap_by_port: Dictionary,
		avoid_pairs: Dictionary,
		empty_thresh: int,
		fl: Fleet.FleetInstance) -> Variant:
	var out_gid: String = String(ws.output_good_id)
	if other_ports.is_empty() or world.get_trader_warehouse(ws_port, trader_id) == null:
		return null

	var hold_ticks: int = _max_cargo_hold_ticks(world)
	var max_leg_ticks: int = int((hold_ticks * LINER_MAX_ONE_WAY_HOLD_NUM) / LINER_MAX_ONE_WAY_HOLD_DEN)
	var fallback_leg_ticks: int = int((hold_ticks * LINER_FALLBACK_ONE_WAY_HOLD_NUM) / LINER_FALLBACK_ONE_WAY_HOLD_DEN)
	var max_delivery_ticks: int = int((hold_ticks * LINER_MAX_MULTI_STOP_DELIVERY_NUM) / LINER_MAX_MULTI_STOP_DELIVERY_DEN)

	var pref_ports: Array[String] = []
	var fb_ports: Array[String] = []
	for cp_f in other_ports:
		var leg_t: int = _est_fleet_leg_ticks(world, fl, cp_f, ws_port)
		if leg_t <= 0 or leg_t > fallback_leg_ticks:
			continue
		fb_ports.append(cp_f)
		if leg_t <= max_leg_ticks:
			pref_ports.append(cp_f)
	var cand_ports: Array[String] = pref_ports if not pref_ports.is_empty() else fb_ports
	if cand_ports.is_empty():
		return null

	var distinct_inputs: Array[String] = []
	for id_v in ws.full_input_demands:
		var ig_s: String = String((id_v as Array)[0])
		if not distinct_inputs.has(ig_s):
			distinct_inputs.append(ig_s)
		if distinct_inputs.size() >= MAX_TEMPLATE_A_INPUTS:
			break

	var stops: Array = []
	if not distinct_inputs.is_empty():
		var by_supplier: Dictionary = {}
		for in_gid in distinct_inputs:
			var best_sup: String = ""
			var best_sc: int = 0
			var best_px_bf: Array = []
			for cp in cand_ports:
				if (not by_supplier.has(cp)) and by_supplier.size() >= MAX_TEMPLATE_A_SUPPLIER_STOPS:
					continue
				var is_spec: bool = _known_port_is_specialty(world, live_ports, snap_by_port, cp, in_gid)
				var stk_raw: int = _known_port_stock_raw(world, live_ports, snap_by_port, cp, in_gid)
				var px_bf: Array = _known_port_price_bf(world, live_ports, snap_by_port, cp, in_gid)
				var sc_i: int = 0
				if is_spec:
					sc_i += SPECIALTY_SUPPLIER_BONUS
				if stk_raw > 0:
					sc_i += IN_STOCK_SUPPLIER_BONUS
				if avoid_pairs.has(_pair_key(ws_port, cp)):
					sc_i -= AVOID_PAIR_PENALTY
				var eff_px: Array = px_bf if not px_bf.is_empty() else BigFrac.from_int(1000000000)
				var better: bool = false
				if best_sup.is_empty():
					better = true
				elif sc_i != best_sc:
					better = sc_i > best_sc
				else:
					var c_px: int = BigFrac.cmp(eff_px, best_px_bf)
					if c_px != 0:
						better = c_px < 0
					else:
						better = cp < best_sup
				if better:
					best_sup = cp
					best_sc = sc_i
					best_px_bf = eff_px
			if best_sup.is_empty():
				continue
			if not by_supplier.has(best_sup):
				by_supplier[best_sup] = []
			(by_supplier[best_sup] as Array).append(in_gid)

		if by_supplier.is_empty():
			return null
		var sup_ports: Array = by_supplier.keys()
		sup_ports.sort()
		if sup_ports.size() >= 2:
			var chain_ticks: int = 0
			var chain_ok: bool = true
			for s_i in range(sup_ports.size() - 1):
				var seg_t: int = _est_fleet_leg_ticks(world, fl, String(sup_ports[s_i]), String(sup_ports[s_i + 1]))
				if seg_t <= 0:
					chain_ok = false
					break
				chain_ticks += seg_t
			var last_t: int = _est_fleet_leg_ticks(world, fl, String(sup_ports[sup_ports.size() - 1]), ws_port)
			if last_t <= 0:
				chain_ok = false
			else:
				chain_ticks += last_t
			if (not chain_ok) or chain_ticks > max_delivery_ticks:
				var keep_port: String = String(sup_ports[0])
				var keep_dist: int = _est_fleet_leg_ticks(world, fl, keep_port, ws_port)
				for k_i in range(1, sup_ports.size()):
					var kp: String = String(sup_ports[k_i])
					var kd: int = _est_fleet_leg_ticks(world, fl, kp, ws_port)
					if kd < keep_dist or (kd == keep_dist and kp < keep_port):
						keep_port = kp
						keep_dist = kd
				sup_ports = [keep_port]
		var all_chosen_inputs: Array[String] = []
		for sp_v in sup_ports:
			var sp: String = String(sp_v)
			var acts: Array = []
			var out_is_spec_sp: bool = _known_port_is_specialty(world, live_ports, snap_by_port, sp, out_gid)
			if sup_ports.size() == 1 or not out_is_spec_sp:
				acts.append(AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, out_gid, null, null, null, null, true, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
			for in_v in (by_supplier[sp] as Array):
				var ig_c: String = String(in_v)
				acts.append(AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, ig_c, null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
				if not all_chosen_inputs.has(ig_c):
					all_chosen_inputs.append(ig_c)
			stops.append(AutoRoute.make_stop(sp, acts))

		var ws_acts: Array = []
		for ig_w in all_chosen_inputs:
			ws_acts.append(AutoRoute.make_action(AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, ig_w, null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
		ws_acts.append(AutoRoute.make_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, out_gid, null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
		stops.append(AutoRoute.make_stop(ws_port, ws_acts))
	else:
		var dest_port: String = ""
		var best_d_sc: int = 0
		var best_d_px: Array = []
		for cp2 in cand_ports:
			var is_spec_out: bool = _known_port_is_specialty(world, live_ports, snap_by_port, cp2, out_gid)
			var px_out_bf: Array = _known_port_price_bf(world, live_ports, snap_by_port, cp2, out_gid)
			var sc_d: int = 0 if is_spec_out else SPECIALTY_SUPPLIER_BONUS
			if avoid_pairs.has(_pair_key(ws_port, cp2)):
				sc_d -= AVOID_PAIR_PENALTY
			var eff_out: Array = px_out_bf if not px_out_bf.is_empty() else BigFrac.zero()
			var better_d: bool = false
			if dest_port.is_empty():
				better_d = true
			elif sc_d != best_d_sc:
				better_d = sc_d > best_d_sc
			else:
				var c_out: int = BigFrac.cmp(eff_out, best_d_px)
				if c_out != 0:
					better_d = c_out > 0
				else:
					better_d = cp2 < dest_port
			if better_d:
				dest_port = cp2
				best_d_sc = sc_d
				best_d_px = eff_out
		if dest_port.is_empty():
			return null
		stops = [
			AutoRoute.make_stop(ws_port, [
				AutoRoute.make_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, out_gid, null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO),
			]),
			AutoRoute.make_stop(dest_port, [
				AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, out_gid, null, null, null, null, true, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO),
			]),
		]

	if stops.size() < 2:
		return null
	var rname: String = "%s%s_%s" % [LINER_PREFIX_IND, ws_port, out_gid]
	var start_idx: int = _start_stop_index_for_fleet(fl, stops)
	return AutoRoute.create_route(
		stops, world.sea_chart(), start_idx, true, true, null, null,
		rname, AutoRoute.UNSET_ACTIVATED_DAY, AutoRoute.DEFAULT_MAX_RECENT_LOGS,
		AutoRoute.CREW_REFILL_MIN, false, AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW,
		0, true, empty_thresh
	)


func _build_template_b_route(
		world: Variant,
		trader_id: String,
		known_ports: Dictionary,
		live_ports: Dictionary,
		snap_by_port: Dictionary,
		pair_counts: Dictionary,
		avoid_pairs: Dictionary,
		empty_thresh: int,
		fl: Fleet.FleetInstance) -> Variant:
	var valid_map: Dictionary = {}
	for cid_s in world.list_city_ids():
		valid_map[String(cid_s)] = true
	var sorted_known: Array[String] = []
	for kv in known_ports:
		var ks: String = String(kv)
		if valid_map.has(ks):
			sorted_known.append(ks)
	sorted_known.sort()
	if sorted_known.size() < 2:
		return null

	var owned_wh: Dictionary = {}
	for wp in _trader_warehouse_ports(world, trader_id):
		owned_wh[wp] = true
	var doc: String = String(_rival_doctrines.get(trader_id, "bulk_lifeline"))
	var aff: Dictionary = DOCTRINE_GOOD_AFFINITY.get(doc, {}) as Dictionary
	var sc = world.sea_chart()
	if sc == null:
		return null

	var hold_ticks: int = _max_cargo_hold_ticks(world)
	var max_leg_ticks: int = int((hold_ticks * LINER_MAX_ONE_WAY_HOLD_NUM) / LINER_MAX_ONE_WAY_HOLD_DEN)
	var fallback_leg_ticks: int = int((hold_ticks * LINER_FALLBACK_ONE_WAY_HOLD_NUM) / LINER_FALLBACK_ONE_WAY_HOLD_DEN)
	var tpd: int = maxi(1, int((world.config() as Dictionary).get("ticks_per_day", 24)))

	var goods_by_port: Dictionary = {}
	for pid in sorted_known:
		var glist: Array[String] = _known_port_tradable_goods(world, live_ports, snap_by_port, pid)
		var gmap: Dictionary = {}
		for g in glist:
			gmap[g] = true
		goods_by_port[pid] = {"list": glist, "map": gmap}

	var has_pref: bool = false
	var pref_score: int = 0
	var pref_tie: int = 0
	var pref_pa: String = ""
	var pref_pb: String = ""
	var pref_ab: String = ""
	var pref_ba: String = ""

	var has_fb: bool = false
	var fb_score: int = 0
	var fb_tie: int = 0
	var fb_pa: String = ""
	var fb_pb: String = ""
	var fb_ab: String = ""
	var fb_ba: String = ""

	for i in range(sorted_known.size()):
		var pa: String = sorted_known[i]
		var ga_list: Array[String] = ((goods_by_port[pa] as Dictionary)["list"] as Array[String])
		for j in range(i + 1, sorted_known.size()):
			var pb: String = sorted_known[j]
			var pk: String = _pair_key(pa, pb)
			if avoid_pairs.has(pk) and sorted_known.size() > 2:
				continue
			var gb_map: Dictionary = (goods_by_port[pb] as Dictionary)["map"] as Dictionary
			var common: Array[String] = []
			for g_c in ga_list:
				if gb_map.has(g_c):
					common.append(g_c)
			if common.is_empty():
				continue
			var leg_ticks: int = _est_fleet_leg_ticks(world, fl, pa, pb)
			if leg_ticks <= 0 or leg_ticks > fallback_leg_ticks:
				continue

			var ab_gid: String = ""
			var ab_spread: int = 0
			var ba_gid: String = ""
			var ba_spread: int = 0
			var wcfg: Dictionary = world.config() as Dictionary
			var cargo_spaces: Dictionary = wcfg.get("per_good_cargo_spaces", {}) as Dictionary
			var def_space_bf: Array = BigFrac.from_variant(wcfg.get("default_good_cargo_space", BigFrac.one()))
			if def_space_bf.is_empty() or BigFrac.sign_of(def_space_bf) <= 0:
				def_space_bf = BigFrac.one()
			var pm_a: Variant = world.get_city(pa).market().price_model
			var pm_b: Variant = world.get_city(pb).market().price_model
			for gid in common:
				var px_a: Array = _known_port_price_bf(world, live_ports, snap_by_port, pa, gid)
				var px_b: Array = _known_port_price_bf(world, live_ports, snap_by_port, pb, gid)
				if px_a.is_empty() or px_b.is_empty():
					continue
				if BigFrac.sign_of(px_a) <= 0 or BigFrac.sign_of(px_b) <= 0:
					continue
				var unit_sp_bf: Array = BigFrac.from_variant(cargo_spaces.get(gid, def_space_bf))
				if unit_sp_bf.is_empty() or BigFrac.sign_of(unit_sp_bf) <= 0:
					unit_sp_bf = def_space_bf
				var base_px_bf: Array = []
				if pm_b != null and pm_b.has_method("base_price_of"):
					var bp_b: Variant = pm_b.base_price_of(gid)
					if bp_b is PackedInt64Array:
						base_px_bf = BigFrac.from_int_frac(bp_b as PackedInt64Array)
					else:
						base_px_bf = BigFrac.from_variant(bp_b)
				if (base_px_bf.is_empty() or BigFrac.sign_of(base_px_bf) <= 0) and pm_a != null and pm_a.has_method("base_price_of"):
					var bp_a: Variant = pm_a.base_price_of(gid)
					if bp_a is PackedInt64Array:
						base_px_bf = BigFrac.from_int_frac(bp_a as PackedInt64Array)
					else:
						base_px_bf = BigFrac.from_variant(bp_a)
				var has_base: bool = (not base_px_bf.is_empty()) and BigFrac.sign_of(base_px_bf) > 0
				var min_base_rhs: Array = BigFrac.mul(base_px_bf, BigFrac.from_int(TEMPLATE_B_DEST_MIN_BASE_PRICE_NUM)) if has_base else []
				var min_dest_ok_b: bool = (not has_base) or (BigFrac.cmp(BigFrac.mul(px_b, BigFrac.from_int(TEMPLATE_B_DEST_MIN_BASE_PRICE_DEN)), min_base_rhs) > 0)
				var min_dest_ok_a: bool = (not has_base) or (BigFrac.cmp(BigFrac.mul(px_a, BigFrac.from_int(TEMPLATE_B_DEST_MIN_BASE_PRICE_DEN)), min_base_rhs) > 0)
				var cmp_ab: int = BigFrac.cmp(px_b, px_a)
				if cmp_ab > 0:
					var stk_a_raw: int = _known_port_stock_raw(world, live_ports, snap_by_port, pa, gid)
					if stk_a_raw <= 0 or (not min_dest_ok_b):
						continue
					var diff_ab: Array = BigFrac.sub(px_b, px_a)
					var prof_sp_ab: Array = BigFrac.div(diff_ab, unit_sp_bf)
					var sp_ab: int = BigFrac.floor_int(prof_sp_ab)
					var bonus_ab: int = DOCTRINE_GOOD_MATCH_BONUS if aff.has(gid) else 0
					var tot_ab: int = sp_ab + bonus_ab
					if ab_gid.is_empty() or tot_ab > ab_spread or (tot_ab == ab_spread and gid < ab_gid):
						ab_spread = tot_ab
						ab_gid = gid
				elif cmp_ab < 0:
					var stk_b_raw: int = _known_port_stock_raw(world, live_ports, snap_by_port, pb, gid)
					if stk_b_raw <= 0 or (not min_dest_ok_a):
						continue
					var diff_ba: Array = BigFrac.sub(px_a, px_b)
					var prof_sp_ba: Array = BigFrac.div(diff_ba, unit_sp_bf)
					var sp_ba: int = BigFrac.floor_int(prof_sp_ba)
					var bonus_ba: int = DOCTRINE_GOOD_MATCH_BONUS if aff.has(gid) else 0
					var tot_ba: int = sp_ba + bonus_ba
					if ba_gid.is_empty() or tot_ba > ba_spread or (tot_ba == ba_spread and gid < ba_gid):
						ba_spread = tot_ba
						ba_gid = gid

			if ab_gid.is_empty() and ba_gid.is_empty():
				continue

			var sc_pair: int = ab_spread + ba_spread
			var wh_cnt: int = (1 if owned_wh.has(pa) else 0) + (1 if owned_wh.has(pb) else 0)
			if wh_cnt == 2:
				sc_pair += OWN_WAREHOUSE_PAIR_BONUS
			elif wh_cnt == 1:
				sc_pair += ONE_WAREHOUSE_PAIR_BONUS
			var ca: String = String(_city_circles.get(pa, ""))
			var cb: String = String(_city_circles.get(pb, ""))
			if not ca.is_empty() and not cb.is_empty() and ca != cb:
				sc_pair += CROSS_CIRCLE_BONUS
			sc_pair -= SAME_ROUTE_CROWDING_PENALTY * int(pair_counts.get(pk, 0))
			if avoid_pairs.has(pk):
				sc_pair -= AVOID_PAIR_PENALTY
			sc_pair -= int((leg_ticks * LINER_DISTANCE_PENALTY_PER_DAY) / tpd)

			var tie_h: int = RivalFleetEvolver._deterministic_str_hash("%s|%s|%s|%s" % [trader_id, doc, pa, pb]) % HASH_TIE_MOD
			if leg_ticks <= max_leg_ticks:
				var better_p: bool = false
				if not has_pref:
					better_p = true
				elif sc_pair != pref_score:
					better_p = sc_pair > pref_score
				elif tie_h != pref_tie:
					better_p = tie_h < pref_tie
				elif pa != pref_pa:
					better_p = pa < pref_pa
				else:
					better_p = pb < pref_pb
				if better_p:
					has_pref = true
					pref_score = sc_pair
					pref_tie = tie_h
					pref_pa = pa
					pref_pb = pb
					pref_ab = ab_gid
					pref_ba = ba_gid
			else:
				var better_f: bool = false
				if not has_fb:
					better_f = true
				elif sc_pair != fb_score:
					better_f = sc_pair > fb_score
				elif tie_h != fb_tie:
					better_f = tie_h < fb_tie
				elif pa != fb_pa:
					better_f = pa < fb_pa
				else:
					better_f = pb < fb_pb
				if better_f:
					has_fb = true
					fb_score = sc_pair
					fb_tie = tie_h
					fb_pa = pa
					fb_pb = pb
					fb_ab = ab_gid
					fb_ba = ba_gid

	var has_best: bool = has_pref or has_fb
	var best_pa: String = pref_pa if has_pref else fb_pa
	var best_pb: String = pref_pb if has_pref else fb_pb
	var best_ab: String = pref_ab if has_pref else fb_ab
	var best_ba: String = pref_ba if has_pref else fb_ba
	if not has_best:
		return null
	var acts_a: Array = []
	var acts_b: Array = []
	if not best_ba.is_empty():
		acts_a.append(AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, best_ba, null, null, null, null, true, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
	if not best_ab.is_empty():
		acts_a.append(AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, best_ab, null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
		acts_b.append(AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, best_ab, null, null, null, null, true, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
	if not best_ba.is_empty():
		acts_b.append(AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, best_ba, null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO))
	if acts_a.is_empty() and acts_b.is_empty():
		return null
	var stops_b: Array = [
		AutoRoute.make_stop(best_pa, acts_a),
		AutoRoute.make_stop(best_pb, acts_b),
	]
	var rname_b: String = "%s%s_%s" % [LINER_PREFIX_COM, best_pa, best_pb]
	var start_idx_b: int = _start_stop_index_for_fleet(fl, stops_b)
	return AutoRoute.create_route(
		stops_b, sc, start_idx_b, true, true, null, null,
		rname_b, AutoRoute.UNSET_ACTIVATED_DAY, AutoRoute.DEFAULT_MAX_RECENT_LOGS,
		AutoRoute.CREW_REFILL_MIN, false, AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW,
		0, true, empty_thresh
	)


func _review_liners(
		world: Variant,
		trader_id: String,
		known_ports: Dictionary,
		cash_bf: Array,
		day_index: int,
		tick_idx: int,
		force_assign: bool = false,
		live_ports: Dictionary = {},
		snap_by_port: Dictionary = {},
		has_intel_ctx: bool = false) -> void:
	var eff_known: Dictionary = known_ports
	var eff_live: Dictionary = live_ports
	var eff_snaps: Dictionary = snap_by_port
	if not has_intel_ctx:
		var ctx: Dictionary = _known_port_context(world, trader_id)
		if eff_known.is_empty():
			eff_known = ctx["known_ports"] as Dictionary
		eff_live = ctx["live_ports"] as Dictionary
		eff_snaps = ctx["snap_by_port"] as Dictionary

	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var ind_l: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	var ind_on: bool = bool(ind_l.get("industrial_expansion_enabled", true))
	var workshops: Array = _trader_workshops(world, trader_id) if ind_on else []
	var empty_thresh: int = _effective_empty_loop_replan_threshold()
	var max_tramp: int = _effective_max_tramp_fleets()
	var max_ind_liners: int = _max_liners(cash_bf) if ind_on else 0

	var trader_fleets: Array = []
	var active_liners: Array = []
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == trader_id:
			if fl.ships.is_empty():
				continue
			var first_st: Dictionary = fl.ships[0]["ship_type"]
			if not bool(first_st.get("is_ai_trade_ship", false)):
				continue
			trader_fleets.append(fl)
			if bool(world.has_active_auto_route(fl)):
				active_liners.append(fl)
	trader_fleets.sort_custom(func(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
		return a.fleet_id < b.fleet_id
	)

	var skip_replan_fids: Dictionary = {}
	var avoid_pairs_by_fleet: Dictionary = {}
	for fl_l_v in active_liners.duplicate():
		var fl_l: Fleet.FleetInstance = fl_l_v
		var ctrl: AutoRoute.RouteController = world.get_player_auto_route(fl_l.fleet_id)
		var should_detach: bool = false
		var reason: String = ""
		if ctrl == null:
			should_detach = true
			reason = "missing_route"
		else:
			var b: Dictionary = ctrl.route_pnl_bucket()
			var net_raw: int = int(b.get("operating_net_profit_raw", 0))
			var loops: int = int(b.get("completed_loops", 0))
			var empty_loops: int = int(ctrl.consecutive_empty_loops())
			var paused: bool = bool(ctrl.is_paused())
			var idle_d: int = int(_fleet_idle_days.get(fl_l.fleet_id, 0))
			if paused:
				should_detach = true
				reason = "paused"
			elif empty_loops >= empty_thresh:
				should_detach = true
				reason = "empty_loops"
			elif idle_d >= _zombie_idle_days_threshold:
				should_detach = true
				reason = "zombie_idle"
			elif loops >= SUSTAINED_LOSS_MIN_LOOPS and net_raw < 0:
				should_detach = true
				reason = "sustained_loss"
		if should_detach:
			var old_rname: String = ""
			var old_gid: String = ""
			if ctrl != null:
				old_rname = ctrl.route_name()
				old_gid = _route_primary_good_id(ctrl)
				var pk_d: String = _route_primary_pair_key(ctrl)
				if not pk_d.is_empty():
					if not avoid_pairs_by_fleet.has(fl_l.fleet_id):
						avoid_pairs_by_fleet[fl_l.fleet_id] = {}
					(avoid_pairs_by_fleet[fl_l.fleet_id] as Dictionary)[pk_d] = true
			world.clear_merchant_auto_route(fl_l.fleet_id)
			_liner_assigned_day.erase(fl_l.fleet_id)
			_liners_detached += 1
			active_liners.erase(fl_l)
			var det_port: String = String(fl_l.current_port_id) if fl_l.current_port_id != null else ""
			_audit_event(world, "liner_detach", {
				"trader_id": trader_id,
				"fleet_id": fl_l.fleet_id,
				"port_id": det_port,
				"route_id": old_rname,
				"good_id": old_gid,
				"reason": reason,
				"day_index": day_index,
			})
			if fl_l.status == Fleet.STATUS_DOCKED and (not det_port.is_empty()) and (not fl_l.in_combat):
				AutoRoute.clear_fleet_hold_safely(world, fl_l, det_port, tick_idx, false)
				_pending_clear_fleets.erase(fl_l.fleet_id)
			else:
				_pending_clear_fleets[fl_l.fleet_id] = true
			if reason == "zombie_idle":
				skip_replan_fids[fl_l.fleet_id] = true

	var non_liner_count: int = trader_fleets.size() - active_liners.size()
	var can_convert: int = non_liner_count - max_tramp
	if can_convert <= 0:
		return

	var free_fleets_empty: Array = []
	var free_fleets_loaded: Array = []
	for fl_c_v in trader_fleets:
		var fl_c: Fleet.FleetInstance = fl_c_v
		if fl_c.status == Fleet.STATUS_DOCKED and (not fl_c.is_repairing(tick_idx)) and (not fl_c.in_combat) and (not fl_c.ships.is_empty()) and (not skip_replan_fids.has(fl_c.fleet_id)) and (not _pending_clear_fleets.has(fl_c.fleet_id)) and int(_fleet_idle_days.get(fl_c.fleet_id, 0)) < _zombie_idle_days_threshold and (not bool(world.has_active_auto_route(fl_c))):
			if fl_c.cargo_hold.list_active_goods().is_empty():
				free_fleets_empty.append(fl_c)
			else:
				free_fleets_loaded.append(fl_c)
	var free_fleets: Array = []
	free_fleets.append_array(free_fleets_empty)
	free_fleets.append_array(free_fleets_loaded)
	if free_fleets.is_empty():
		return

	var pair_counts: Dictionary = {}
	var ind_liner_count: int = 0
	var served_ws_keys: Dictionary = {}
	for afl_v in active_liners:
		var afl: Fleet.FleetInstance = afl_v
		var ar: AutoRoute.RouteController = world.get_player_auto_route(afl.fleet_id)
		if ar == null:
			continue
		var pk_a: String = _route_primary_pair_key(ar)
		if not pk_a.is_empty():
			pair_counts[pk_a] = int(pair_counts.get(pk_a, 0)) + 1
		var rn_a: String = ar.route_name()
		if rn_a.begins_with(LINER_PREFIX_IND):
			ind_liner_count += 1
			served_ws_keys[rn_a] = true
		elif rn_a.is_empty():
			ind_liner_count += 1

	var eligible_ws: Array = []
	for ws_item in workshops:
		var wp: String = String(ws_item["city_id"])
		var ws_obj = ws_item["ws"]
		if (not bool(ws_obj.is_mothballed)) and world.get_trader_warehouse(wp, trader_id) != null:
			eligible_ws.append(ws_item)
	eligible_ws.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var oa: String = String(a["ws"].output_good_id)
		var ob: String = String(b["ws"].output_good_id)
		var ta: int = int(a["ws"].tier)
		var tb: int = int(b["ws"].tier)
		var pa_i: int = 0 if (ta >= 2 or PRIORITY_T2_T3_GOODS.has(oa)) else 1
		var pb_i: int = 0 if (tb >= 2 or PRIORITY_T2_T3_GOODS.has(ob)) else 1
		if pa_i != pb_i:
			return pa_i < pb_i
		if ta != tb:
			return ta > tb
		if String(a["city_id"]) != String(b["city_id"]):
			return String(a["city_id"]) < String(b["city_id"])
		return oa < ob
	)

	var valid_cities: Dictionary = {}
	for cid_s in world.list_city_ids():
		valid_cities[String(cid_s)] = true
	var assigned_so_far: int = 0
	for chosen_v in free_fleets:
		if assigned_so_far >= can_convert:
			break
		var chosen_fl: Fleet.FleetInstance = chosen_v
		var avoid_p: Dictionary = (avoid_pairs_by_fleet.get(chosen_fl.fleet_id, {}) as Dictionary)
		var new_route: Variant = null
		var is_ind_route: bool = false

		if ind_on and (not eligible_ws.is_empty()) and ind_liner_count < max_ind_liners:
			for ws_e in eligible_ws:
				var ws_port: String = String(ws_e["city_id"])
				var ws_obj2 = ws_e["ws"]
				var r_key: String = "%s%s_%s" % [LINER_PREFIX_IND, ws_port, String(ws_obj2.output_good_id)]
				if served_ws_keys.has(r_key):
					continue
				var other_ports: Array[String] = []
				for k_v in eff_known:
					var cp: String = String(k_v)
					if cp != ws_port and valid_cities.has(cp):
						other_ports.append(cp)
				other_ports.sort()
				if other_ports.is_empty():
					continue
				var cand_a: Variant = _build_template_a_route(world, trader_id, ws_port, ws_obj2, other_ports, eff_live, eff_snaps, avoid_p, empty_thresh, chosen_fl)
				if cand_a != null:
					new_route = cand_a
					is_ind_route = true
					served_ws_keys[r_key] = true
					break

		if new_route == null:
			new_route = _build_template_b_route(world, trader_id, eff_known, eff_live, eff_snaps, pair_counts, avoid_p, empty_thresh, chosen_fl)

		if new_route == null:
			continue
		var ctrl_new: AutoRoute.RouteController = new_route as AutoRoute.RouteController
		if (not chosen_fl.cargo_hold.list_active_goods().is_empty()) and chosen_fl.current_port_id != null:
			AutoRoute.clear_fleet_hold_safely(world, chosen_fl, String(chosen_fl.current_port_id), tick_idx, false)
		if not chosen_fl.cargo_hold.list_active_goods().is_empty():
			continue
		var sr: Dictionary = world.set_merchant_auto_route(chosen_fl.fleet_id, ctrl_new)
		if bool(sr.get("ok", false)):
			_liner_assigned_day[chosen_fl.fleet_id] = day_index
			_liners_assigned += 1
			assigned_so_far += 1
			if is_ind_route:
				ind_liner_count += 1
			var pk_new: String = _route_primary_pair_key(ctrl_new)
			if not pk_new.is_empty():
				pair_counts[pk_new] = int(pair_counts.get(pk_new, 0)) + 1
			_audit_event(world, "liner_assign", {
				"trader_id": trader_id,
				"fleet_id": chosen_fl.fleet_id,
				"port_id": String(chosen_fl.current_port_id) if chosen_fl.current_port_id != null else "",
				"route_id": ctrl_new.route_name(),
				"good_id": _route_primary_good_id(ctrl_new),
				"day_index": day_index,
			})


func _city_grid_has_buildable_plot(world: Variant, city_id: String, kind: String) -> bool:
	var g: Variant = world.city_grid_of(city_id)
	if g == null:
		return true
	var plan: Dictionary = g.choose_ward_placement(kind, "", "", 2, 2)
	return bool(plan.get("ok", false))


func detach_orphaned_liners_for_trader(
		world: Variant,
		trader_id: String,
		city_id: String = "",
		lost_input_goods: Dictionary = {},
		lost_output_good: String = "") -> int:
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var owned_inputs_cache: Dictionary = {}
	var owned_outputs_cache: Dictionary = {}
	var check_all_inputs: bool = lost_input_goods.is_empty()
	var check_all_outputs: bool = lost_output_good.is_empty()
	var filter_city: bool = not city_id.is_empty()
	var detached: int = 0

	var fleets: Array = []
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == trader_id:
			fleets.append(fl)
	fleets.sort_custom(func(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
		return a.fleet_id < b.fleet_id
	)

	for fl_o_v in fleets:
		var fl_o: Fleet.FleetInstance = fl_o_v
		if not bool(world.has_active_auto_route(fl_o)):
			continue
		var ctrl: AutoRoute.RouteController = world.get_player_auto_route(fl_o.fleet_id)
		if ctrl == null:
			continue
		var rname_o: String = ctrl.route_name()
		# 僅檢查舊版未命名或 rival_ind_* 工坊專線，絕不誤拆 rival_com_* 商業對流專線
		if (not rname_o.is_empty()) and (not rname_o.begins_with(LINER_PREFIX_IND)):
			continue
		var is_orphan: bool = false
		for stop_v in ctrl.stops():
			var stop: Dictionary = stop_v as Dictionary
			var port_id: String = String(stop.get("port_id", ""))
			if filter_city and port_id != city_id:
				continue
			var sim = world.get_city(port_id)
			if sim == null:
				continue
			if not owned_inputs_cache.has(port_id):
				var ins: Dictionary = {}
				var outs: Dictionary = {}
				for ws in sim.workshops():
					var wo: Array = ws.owner_account
					if wo.size() >= 2 and String(wo[0]) == trader_type and String(wo[1]) == trader_id:
						outs[String(ws.output_good_id)] = true
						for id_v in ws.full_input_demands:
							var ip: Array = id_v
							ins[String(ip[0])] = true
				owned_inputs_cache[port_id] = ins
				owned_outputs_cache[port_id] = outs
			var ins_map: Dictionary = owned_inputs_cache[port_id] as Dictionary
			var outs_map: Dictionary = owned_outputs_cache[port_id] as Dictionary
			for act_v in (stop.get("actions", []) as Array):
				var act: Dictionary = act_v as Dictionary
				var at: String = String(act.get("action_type", ""))
				var gid: String = String(act.get("good_id", ""))
				if at == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
					if (check_all_inputs or lost_input_goods.has(gid)) and (not ins_map.has(gid)):
						is_orphan = true
						break
				elif at == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
					if (check_all_outputs or gid == lost_output_good) and (not outs_map.has(gid)):
						is_orphan = true
						break
			if is_orphan:
				break
		if is_orphan:
			var old_gid_o: String = _route_primary_good_id(ctrl)
			world.clear_merchant_auto_route(fl_o.fleet_id)
			_liner_assigned_day.erase(fl_o.fleet_id)
			_fleet_idle_days[fl_o.fleet_id] = 0
			_liners_detached += 1
			_orphan_liners_detached += 1
			detached += 1
			var det_port_o: String = String(fl_o.current_port_id) if fl_o.current_port_id != null else ""
			if fl_o.status == Fleet.STATUS_DOCKED and (not det_port_o.is_empty()) and (not fl_o.in_combat):
				var cur_tick_o: int = int(world.current_tick()) if world.has_method("current_tick") else 0
				AutoRoute.clear_fleet_hold_safely(world, fl_o, det_port_o, cur_tick_o, false)
				_pending_clear_fleets.erase(fl_o.fleet_id)
			else:
				_pending_clear_fleets[fl_o.fleet_id] = true
			_audit_event(world, "liner_detach", {
				"trader_id": trader_id,
				"fleet_id": fl_o.fleet_id,
				"port_id": det_port_o,
				"route_id": rname_o,
				"good_id": old_gid_o,
				"reason": "orphan_workshop",
				"day_index": int(world.active_round_index()) if world.has_method("active_round_index") else 0,
			})
	return detached


func on_workshop_ownership_lost(
		world: Variant,
		prev_owner_id: String,
		city_id: String,
		lost_input_goods: Dictionary,
		lost_output_good: String) -> int:
	var detached: int = detach_orphaned_liners_for_trader(
		world, prev_owner_id, city_id, lost_input_goods, lost_output_good
	)
	_last_workshop_count[prev_owner_id] = _trader_workshops(world, prev_owner_id).size()
	return detached


func _try_acquire_property(
		world: Variant,
		trader_id: String,
		wh_ports: Array[String],
		avail_bf: Array,
		distressed_only: bool,
		cash_bf: Array = []) -> bool:
	if not _property_acquisition_enabled:
		return false
	if wh_ports.is_empty() or BigFrac.sign_of(avail_bf) <= 0:
		return false
	var eff_cash_bf: Array = cash_bf
	if eff_cash_bf.is_empty():
		var g_tmp: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, trader_id, _working_capital_per_ship, _working_capital_reserve)
		eff_cash_bf = g_tmp["cash_bf"] as Array
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var m_scale: int = int(world.config()["money_scale"])
	var avail_raw: int = BigFrac.floor_int(BigFrac.mul(avail_bf, BigFrac.from_int(m_scale)))
	if avail_raw <= 0:
		return false
	var pg: Variant = world.polity_governance() if world.has_method("polity_governance") else null
	var pg_on: bool = (pg != null and bool(pg.enabled()))
	var req_tier: int = int((pg.config() as Dictionary).get("min_tier_for_property", 2)) if pg_on else 0
	var doc: String = String(_rival_doctrines.get(trader_id, "bulk_lifeline"))
	var aff_map: Dictionary = DOCTRINE_GOOD_AFFINITY.get(doc, {}) as Dictionary

	var sorted_ports: Array[String] = wh_ports.duplicate()
	sorted_ports.sort()
	var best_score: int = -1
	var best_price: int = 0
	var best_kind: String = ""
	var best_city: String = ""
	var best_tid: String = ""
	var best_is_pub: bool = false

	for cid in sorted_ports:
		if pg_on and int(pg.standing_tier_for_city(acct_ref, cid)) < req_tier:
			continue
		var sim = world.get_city(cid)
		var has_ws_plot: bool = _city_grid_has_buildable_plot(world, cid, "workshop")
		var has_h_plot: bool = _city_grid_has_buildable_plot(world, cid, "housing")
		if (not distressed_only) and has_ws_plot and has_h_plot:
			continue
		var allow_ws_in_port: bool = distressed_only or (not has_ws_plot)
		if allow_ws_in_port:
			for ws_v in sim.workshops():
				var ws = ws_v
				var wo: Array = ws.owner_account
				if wo.size() < 2:
					continue
				var wt: String = String(wo[0])
				var we: String = String(wo[1])
				if wt == "player":
					continue
				if wt == trader_type and we == trader_id:
					continue
				if distressed_only and _prefer_greenfield_when_land_available and has_ws_plot and int(ws.tier) < _opportunistic_mna_min_tier_when_land_available:
					continue
				var q: Dictionary = world.quote_workshop_acquisition(acct_ref, cid, String(ws.workshop_id))
				if not bool(q.get("can_acquire", false)):
					continue
				var price_raw: int = int(q.get("final_price_raw", 0))
				if price_raw > avail_raw:
					continue
				var is_dist: bool = (String(q.get("valuation_basis", "")) == "nav_floor")
				var is_pub: bool = (wt == "city" or wt == "city_lord" or wt == "city_treasury")
				var og: String = String(ws.output_good_id)
				if distressed_only:
					if not is_dist:
						continue
					if (not is_pub) and (not bool(ws.is_mothballed)):
						continue
					if (not aff_map.has(og)) and (not PRIORITY_T2_T3_GOODS.has(og)):
						continue
				else:
					if not (is_pub or is_dist):
						continue
				if (not ws.full_input_demands.is_empty()) and (not _has_viable_input_supply(world, trader_id, cid, og, int(ws.full_output_qty_raw), ws.full_input_demands, int(ws.worker_class), int(ws.max_workers), int(ws.tier), eff_cash_bf)):
					continue
				var sc: int = 0
				if is_dist:
					sc += 500
				if aff_map.has(og):
					sc += 250
				if int(ws.tier) >= 2:
					sc += 180
				if int(ws.active_workers) > 0 and (not bool(ws.is_mothballed)):
					sc += 120
				var zr: String = String(q.get("zone_ring", ""))
				if zr == "inner_core":
					sc += 80
				elif zr == "city_outer":
					sc += 40
				if is_pub:
					sc += 60
				var ws_id_s: String = String(ws.workshop_id)
				var better: bool = false
				if best_kind.is_empty():
					better = true
				elif sc != best_score:
					better = sc > best_score
				elif price_raw != best_price:
					better = price_raw < best_price
				elif cid != best_city:
					better = cid < best_city
				elif "workshop" != best_kind:
					better = "workshop" < best_kind
				else:
					better = ws_id_s < best_tid
				if better:
					best_score = sc
					best_price = price_raw
					best_kind = "workshop"
					best_city = cid
					best_tid = ws_id_s
					best_is_pub = is_pub

		if (not distressed_only) and (not has_h_plot):
			for hb_v in sim.housing_buildings():
				var hb = hb_v
				var ho: Array = hb.owner_account
				if ho.size() < 2:
					continue
				var ht: String = String(ho[0])
				var he: String = String(ho[1])
				if ht == "player":
					continue
				if ht == trader_type and he == trader_id:
					continue
				var bid_s: String = String(hb.building_id)
				var qh: Dictionary = world.quote_housing_acquisition(acct_ref, cid, bid_s)
				if not bool(qh.get("can_acquire", false)):
					continue
				var pr_h: int = int(qh.get("final_price_raw", 0))
				if pr_h > avail_raw:
					continue
				var is_dist_h: bool = (String(qh.get("valuation_basis", "")) == "nav_floor")
				var is_pub_h: bool = (ht == "city" or ht == "city_lord" or ht == "city_treasury")
				if not (is_pub_h or is_dist_h):
					continue
				var sch: int = 100
				if is_dist_h:
					sch += 200
				if is_pub_h:
					sch += 60
				if String(qh.get("zone_ring", "")) == "inner_core":
					sch += 60
				var better_h: bool = false
				if best_kind.is_empty():
					better_h = true
				elif sch != best_score:
					better_h = sch > best_score
				elif pr_h != best_price:
					better_h = pr_h < best_price
				elif cid != best_city:
					better_h = cid < best_city
				elif "housing" != best_kind:
					better_h = "housing" < best_kind
				else:
					better_h = bid_s < best_tid
				if better_h:
					best_score = sch
					best_price = pr_h
					best_kind = "housing"
					best_city = cid
					best_tid = bid_s
					best_is_pub = is_pub_h

	if best_kind.is_empty():
		return false
	if best_kind == "workshop":
		var res_w: Dictionary = world.execute_workshop_acquisition(acct_ref, best_city, best_tid)
		if bool(res_w.get("ok", false)):
			_properties_acquired += 1
			_workshops_acquired += 1
			if best_is_pub:
				_workshops_acquired_public += 1
			else:
				_workshops_acquired_rival += 1
			return true
	else:
		var res_h: Dictionary = world.execute_housing_acquisition(acct_ref, best_city, best_tid)
		if bool(res_h.get("ok", false)):
			_properties_acquired += 1
			_housings_acquired += 1
			if best_is_pub:
				_housings_acquired_public += 1
			else:
				_housings_acquired_rival += 1
			return true
	return false


func _has_excess_free_fleets(world: Variant, trader_id: String, tick_idx: int) -> bool:
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var max_tramp: int = _effective_max_tramp_fleets()
	var non_liner: int = 0
	var free_docked: int = 0
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) != trader_type or String(fl.owner_account_ref[1]) != trader_id:
			continue
		if bool(world.has_active_auto_route(fl)):
			continue
		non_liner += 1
		if fl.status == Fleet.STATUS_DOCKED and (not fl.is_repairing(tick_idx)) and (not fl.in_combat) and (not fl.ships.is_empty()) and (not _pending_clear_fleets.has(fl.fleet_id)) and int(_fleet_idle_days.get(fl.fleet_id, 0)) < _zombie_idle_days_threshold:
			free_docked += 1
	return non_liner > max_tramp and free_docked > 0


func on_day_end(world: Variant, day_index: int, tick_idx: int) -> void:
	if not enabled():
		return
	# 關鍵紅線：即使 maritime_only（關閉實業擴張），仍必須每日常駐防僵屍自癒與投資暫停巡檢
	_update_idle_and_heal_zombies(world, day_index, tick_idx)
	var ind: Dictionary = _resolved_profile.get("industry", {}) as Dictionary
	var ind_on: bool = bool(ind.get("industrial_expansion_enabled", true))
	var cat: Dictionary = world.player_build_catalog() if world.has_method("player_build_catalog") else {}
	var ind_interval: int = int(ind.get("industrial_review_interval_days", _industrial_review_interval_days))
	var ind_due: bool = (ind_on and ind_interval > 0 and day_index > 0 and day_index % ind_interval == 0)
	var liner_interval: int = _effective_liner_review_interval()

	var sorted_rivals: Array[String] = active_rival_ids()
	for slot_idx in range(sorted_rivals.size()):
		var tid: String = sorted_rivals[slot_idx]
		var slot: int = slot_idx % liner_interval
		var liner_due: bool = (liner_interval > 0 and day_index > 0 and (day_index + slot) % liner_interval == 0)

		detach_orphaned_liners_for_trader(world, tid)
		var ws_completed: bool = false
		if ind_on:
			_procure_private_warehouse_inputs(world, tid, day_index)
			_clear_private_warehouse_surplus(world, tid, day_index)
			var ws_now: int = _trader_workshops(world, tid).size()
			var prev_ws: int = int(_last_workshop_count.get(tid, ws_now))
			ws_completed = (ws_now > prev_ws)
			_last_workshop_count[tid] = ws_now

		var excess_free: bool = _has_excess_free_fleets(world, tid, tick_idx)
		var need_liner_review: bool = liner_due or ws_completed or excess_free
		var guard: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
		var cash_bf: Array = guard["cash_bf"] as Array
		var avail_bf: Array = guard["available_bf"] as Array
		var known_ports: Dictionary = {}
		var live_ports: Dictionary = {}
		var snap_by_port: Dictionary = {}
		var has_intel_ctx: bool = false
		if ind_due or need_liner_review:
			var ctx: Dictionary = _known_port_context(world, tid)
			known_ports = ctx["known_ports"] as Dictionary
			live_ports = ctx["live_ports"] as Dictionary
			snap_by_port = ctx["snap_by_port"] as Dictionary
			has_intel_ctx = true

		if ind_due and (not is_investment_paused(tid)) and BigFrac.sign_of(avail_bf) > 0:
			var wh_ports: Array[String] = _trader_warehouse_ports(world, tid)
			var did_act: bool = _try_establish_branch_warehouse(world, tid, known_ports, cash_bf, avail_bf)
			if did_act:
				var g2: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
				cash_bf = g2["cash_bf"] as Array
				avail_bf = g2["available_bf"] as Array
				wh_ports = _trader_warehouse_ports(world, tid)

			if _prefer_greenfield_when_land_available:
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_start_housing(world, tid, cat, wh_ports, cash_bf, avail_bf, day_index)
					if did_act:
						var g3g: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = g3g["cash_bf"] as Array
						avail_bf = g3g["available_bf"] as Array
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_start_workshop(world, tid, cat, wh_ports, cash_bf, avail_bf, day_index)
					if did_act:
						var g4g: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = g4g["cash_bf"] as Array
						avail_bf = g4g["available_bf"] as Array
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_rebuild_workshop(world, tid, cat, wh_ports, cash_bf, avail_bf, day_index)
					if did_act:
						var grg: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = grg["cash_bf"] as Array
						avail_bf = grg["available_bf"] as Array
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_acquire_property(world, tid, wh_ports, avail_bf, true, cash_bf)
					if did_act:
						var gag: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = gag["cash_bf"] as Array
						avail_bf = gag["available_bf"] as Array
			else:
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_acquire_property(world, tid, wh_ports, avail_bf, true, cash_bf)
					if did_act:
						var ga: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = ga["cash_bf"] as Array
						avail_bf = ga["available_bf"] as Array
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_start_housing(world, tid, cat, wh_ports, cash_bf, avail_bf, day_index)
					if did_act:
						var g3: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = g3["cash_bf"] as Array
						avail_bf = g3["available_bf"] as Array
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_start_workshop(world, tid, cat, wh_ports, cash_bf, avail_bf, day_index)
					if did_act:
						var g4: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = g4["cash_bf"] as Array
						avail_bf = g4["available_bf"] as Array
				if (not did_act) and (not wh_ports.is_empty()):
					did_act = _try_rebuild_workshop(world, tid, cat, wh_ports, cash_bf, avail_bf, day_index)
					if did_act:
						var gr: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
						cash_bf = gr["cash_bf"] as Array
						avail_bf = gr["available_bf"] as Array

			if (not did_act) and (not wh_ports.is_empty()):
				_try_acquire_property(world, tid, wh_ports, avail_bf, false, cash_bf)

		if need_liner_review:
			_review_liners(world, tid, known_ports, cash_bf, day_index, tick_idx, ws_completed or excess_free, live_ports, snap_by_port, has_intel_ctx)
