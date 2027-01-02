class_name RivalFleetEvolver
extends RefCounted

## 《白銀世紀》G26 宿敵開局編制與雙軌多樣化船隊演化器（GDScript，1:1 對齊 rival_fleet_evolver.py）。
## 職責邊界：
## 1. 確定性均衡抽選 4 / 6 / 8 / 12 家傳奇宿敵商號（覆蓋四大流派與五大商圈，避開玩家母港）。
## 2. 套用三檔起跑家底（humble / steady / wealthy）與三檔商戰風氣（gentle / standard / cutthroat）。
## 3. 每 30 天低頻雙軌造船（軌道 A：滿載擴容；軌道 B：保留盈餘另開新隊）。
## 4. 五商船多樣化評分與「不拖速＋貨值風險成本」彈性武裝護航。
## 5. 嚴守邊界：不跨城開商棧、不建工坊、不掛載自動航線（留待 G27）。

const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")

const BPS_DENOM: int = 10000
const PERCENT_SCALE: int = 100
const HEAVY_SHIP_SCARCE_MATERIAL_PENALTY: int = 80
const TRACK_A_DRAFT_MISMATCH_PENALTY: int = 120
const CANNONS_GOOD_ID: String = "cannons"
const DRAFT_SHALLOW: String = "shallow"
const DRAFT_DEEP: String = "deep"
const DOCTRINE_ORDER: Array[String] = [
	"industrial_monopolist", "ocean_galleon", "speculative_clipper", "bulk_lifeline",
]


const FNV_OFFSET_64: int = -3750763034362895579  # 0xcbf29ce484222325 two's complement signed int64
const FNV_PRIME_64: int = 1099511628211  # 0x100000001b3
const MASK_63: int = 0x7fffffffffffffff


static func _deterministic_str_hash(s: String) -> int:
	## 跨進程、跨語言完全確定性之純整數字串雜湊（與 Python 1:1 同式）。
	var total: int = 0
	for i in range(s.length()):
		total += (i + 1) * s.unicode_at(i)
	return total


static func compute_deterministic_initial_review_day(
		world_seed: int,
		account_id: String,
		min_day: int,
		max_day: int) -> int:
	## 跨語言（Python / GDScript）逐位元一致之 FNV-1a 64-bit 首輪造船審查緩衝天數計算。
	if max_day <= 0:
		return 0
	var lo: int = mini(min_day, max_day)
	if lo < 0:
		lo = 0
	var hi: int = max_day
	var span: int = hi - lo + 1
	if span <= 1:
		return lo
	var bytes: PackedByteArray = ("%d:init_review:%s" % [world_seed, account_id]).to_utf8_buffer()
	var h: int = FNV_OFFSET_64
	for b in bytes:
		h = (h ^ int(b)) * FNV_PRIME_64
	return lo + ((h & MASK_63) % span)


var _enabled: bool = true
var _director_enabled: bool = true
var _property_acquisition_enabled: bool = false
var _forbid_acquiring_player_properties: bool = true
var _default_difficulty_preset: String = "standard"
var _difficulty_presets: Dictionary = {}
var _trade_fleet_profiles: Dictionary = {}
var _industry_profiles: Dictionary = {}
var _politics_profiles: Dictionary = {}
var _raw_cfg: Dictionary = {}

var _fleet_review_interval_days: int = 30
var _add_ship_min_load_ratio_bps: int = 6800
var _priority_expand_fleet_max_ships: int = 4
var _max_orders_per_review: int = 2
var _max_ships_per_fleet: int = 4
var _max_fleets_general: int = 20
var _max_fleets_wealthy: int = 20
var _max_goods_per_dispatch: int = 0
var _initial_fleet_review_min_day_min: int = 0
var _initial_fleet_review_min_day_max: int = 0
var _max_concurrent_shipbuilding_orders_per_rival: int = 1
var _shipyard_queue_penalty_per_order: int = 40
var _shipyard_material_full_bonus: int = 60
var _shipyard_light_fallback_material_threshold_pct: int = 50
var _max_tramp_fleets: int = 2
var _liner_empty_loop_replan_threshold: int = 2
var _wealthy_cash_threshold: Array = []
var _wealthy_preferred_min_cargo_capacity: Array = []
var _new_fleet_min_retained_surplus: Array = []
var _working_capital_reserve: Array = []
var _working_capital_per_ship: Array = []
var _diversity_unowned_bonus_bps: int = 2500
var _escort_min_polity_tier: int = 2
var _escort_high_value_cash_threshold: Array = []
var _merchant_ship_types: Array[String] = []
var _doctrine_ship_affinity: Dictionary = {}
var _starting_presets: Dictionary = {}
var _aggression_multipliers: Dictionary = {}

var _rival_doctrines: Dictionary = {}      # trader_id -> doctrine
var _rival_home_ports: Dictionary = {}     # trader_id -> port_id
var _rival_display_names: Dictionary = {}  # trader_id -> display_name_zh
var _starting_preset_id: String = "humble"
var _aggression_id: String = "standard"
var _difficulty_preset: String = "standard"
var _trade_fleet_profile_id: String = "standard"
var _industry_profile_id: String = "steady"
var _politics_profile_id: String = "pragmatic"
var _resolved_profile: Dictionary = {}

var _fleet_created_ticks: Dictionary = {}  # fleet_id -> tick_idx
var _next_fleet_seq: Dictionary = {}       # trader_id -> next seq int
var _last_new_fleet_day: Dictionary = {}   # trader_id -> day_index
var _initial_review_day_by_rival: Dictionary = {}  # trader_id -> day_index
var _rivals_with_ship_order: Dictionary = {}       # trader_id -> true
var _load_samples: Dictionary = {}         # fleet_id -> Array[int] (bps)
var _orders_placed_by_type: Dictionary = {}
var _new_fleets_formed: int = 0
var _track_a_orders: int = 0
var _track_b_orders: int = 0


static func _parse_optional_bf(v: Variant) -> Array:
	if v == null:
		return []
	if v is Array and (v as Array).size() == 2:
		return v as Array
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var s: String = String(v).strip_edges()
		if s.is_empty():
			return []
		var r: Dictionary = WorldDataLoader.parse_exact_fraction(s, "rival_tycoon")
		if bool(r.get("ok", false)):
			return r["value"] as Array
	return []


static func parse_rival_tycoon_config(raw_cfg: Dictionary) -> Dictionary:
	var out: Dictionary = raw_cfg.duplicate(true)
	out["property_acquisition_enabled"] = bool(raw_cfg.get("property_acquisition_enabled", false))
	out["forbid_acquiring_player_properties"] = bool(raw_cfg.get("forbid_acquiring_player_properties", true))
	out["default_difficulty_preset"] = String(raw_cfg.get("default_difficulty_preset", "standard"))
	out["liner_review_interval_days"] = maxi(1, int(raw_cfg.get("liner_review_interval_days", 15)))
	out["priority_expand_fleet_max_ships"] = maxi(1, int(raw_cfg.get("priority_expand_fleet_max_ships", 4)))
	out["max_ships_per_fleet"] = maxi(1, int(raw_cfg.get("max_ships_per_fleet", 4)))
	out["max_fleets_general"] = maxi(1, int(raw_cfg.get("max_fleets_general", 20)))
	out["max_fleets_wealthy"] = maxi(1, int(raw_cfg.get("max_fleets_wealthy", 20)))
	out["max_goods_per_dispatch"] = maxi(0, int(raw_cfg.get("max_goods_per_dispatch", 0)))
	out["initial_fleet_review_min_day_min"] = maxi(0, int(raw_cfg.get("initial_fleet_review_min_day_min", 0)))
	out["initial_fleet_review_min_day_max"] = maxi(0, int(raw_cfg.get("initial_fleet_review_min_day_max", 0)))
	out["max_warehouses_general"] = maxi(0, int(raw_cfg.get("max_warehouses_general", 4)))
	out["max_warehouses_wealthy"] = maxi(0, int(raw_cfg.get("max_warehouses_wealthy", 7)))
	out["greenfield_max_workshops_per_city"] = maxi(0, int(raw_cfg.get("greenfield_max_workshops_per_city", 4)))
	out["max_industrial_liner_fleets_general"] = maxi(0, int(raw_cfg.get("max_industrial_liner_fleets_general", 5)))
	out["max_industrial_liner_fleets_wealthy"] = maxi(0, int(raw_cfg.get("max_industrial_liner_fleets_wealthy", 9)))
	out["max_concurrent_shipbuilding_orders_per_rival"] = maxi(1, int(raw_cfg.get("max_concurrent_shipbuilding_orders_per_rival", 1)))
	out["shipyard_queue_penalty_per_order"] = maxi(0, int(raw_cfg.get("shipyard_queue_penalty_per_order", 40)))
	out["shipyard_material_full_bonus"] = maxi(0, int(raw_cfg.get("shipyard_material_full_bonus", 60)))
	out["shipyard_light_fallback_material_threshold_pct"] = clampi(int(raw_cfg.get("shipyard_light_fallback_material_threshold_pct", 50)), 0, PERCENT_SCALE)
	out["max_tramp_fleets"] = maxi(0, int(raw_cfg.get("max_tramp_fleets", 2)))
	out["liner_empty_loop_replan_threshold"] = maxi(1, int(raw_cfg.get("liner_empty_loop_replan_threshold", 2)))
	out["branch_wh_score_home"] = int(raw_cfg.get("branch_wh_score_home", 1500))
	out["branch_wh_score_hop1"] = int(raw_cfg.get("branch_wh_score_hop1", 220))
	out["branch_wh_score_hop2"] = int(raw_cfg.get("branch_wh_score_hop2", 110))
	out["branch_wh_score_uncovered_specialty"] = int(raw_cfg.get("branch_wh_score_uncovered_specialty", 55))
	out["branch_wh_penalty_other_ai"] = int(raw_cfg.get("branch_wh_penalty_other_ai", 150))
	var dp_in: Variant = raw_cfg.get("difficulty_presets", {})
	var dp_out: Dictionary = {}
	if dp_in is Dictionary:
		for dk in (dp_in as Dictionary):
			var dv_v: Variant = (dp_in as Dictionary)[dk]
			if dv_v is Dictionary:
				var dv: Dictionary = dv_v as Dictionary
				dp_out[String(dk)] = {
					"trade_fleet": String(dv.get("trade_fleet", "standard")),
					"industry": String(dv.get("industry", "steady")),
					"politics": String(dv.get("politics", "pragmatic")),
				}
	out["difficulty_presets"] = dp_out

	var tf_in: Variant = raw_cfg.get("trade_fleet_profiles", {})
	var tf_out: Dictionary = {}
	if tf_in is Dictionary:
		for tk in (tf_in as Dictionary):
			var tv_v: Variant = (tf_in as Dictionary)[tk]
			if tv_v is Dictionary:
				var tv: Dictionary = tv_v as Dictionary
				tf_out[String(tk)] = {
					"port_dwell_min_ticks": maxi(0, int(tv.get("port_dwell_min_ticks", 0))),
					"port_dwell_max_ticks": maxi(0, int(tv.get("port_dwell_max_ticks", 0))),
					"max_goods_per_dispatch": maxi(0, int(tv.get("max_goods_per_dispatch", out["max_goods_per_dispatch"]))),
					"initial_fleet_review_min_day_min": maxi(0, int(tv.get("initial_fleet_review_min_day_min", out["initial_fleet_review_min_day_min"]))),
					"initial_fleet_review_min_day_max": maxi(0, int(tv.get("initial_fleet_review_min_day_max", out["initial_fleet_review_min_day_max"]))),
					"fleet_review_interval_days": maxi(1, int(tv.get("fleet_review_interval_days", raw_cfg.get("fleet_review_interval_days", 30)))),
					"max_orders_per_review": maxi(1, int(tv.get("max_orders_per_review", raw_cfg.get("max_orders_per_review", 1)))),
					"max_fleets_general": maxi(1, int(tv.get("max_fleets_general", out["max_fleets_general"]))),
					"max_fleets_wealthy": maxi(1, int(tv.get("max_fleets_wealthy", out["max_fleets_wealthy"]))),
					"max_ships_per_fleet": maxi(1, int(tv.get("max_ships_per_fleet", out["max_ships_per_fleet"]))),
					"surplus_req_bps": int(tv.get("surplus_req_bps", 10000)),
					"load_ratio_delta_bps": int(tv.get("load_ratio_delta_bps", 0)),
					"new_fleet_cooldown_days": maxi(0, int(tv.get("new_fleet_cooldown_days", 45))),
					"max_tramp_fleets": maxi(0, int(tv.get("max_tramp_fleets", out["max_tramp_fleets"]))),
					"liner_review_interval_days": maxi(1, int(tv.get("liner_review_interval_days", out["liner_review_interval_days"]))),
					"liner_empty_loop_replan_threshold": maxi(1, int(tv.get("liner_empty_loop_replan_threshold", out["liner_empty_loop_replan_threshold"]))),
				}
	out["trade_fleet_profiles"] = tf_out

	var ind_in: Variant = raw_cfg.get("industry_profiles", {})
	var ind_out: Dictionary = {}
	if ind_in is Dictionary:
		for ik in (ind_in as Dictionary):
			var iv_v: Variant = (ind_in as Dictionary)[ik]
			if iv_v is Dictionary:
				var iv: Dictionary = iv_v as Dictionary
				ind_out[String(ik)] = {
					"industrial_expansion_enabled": bool(iv.get("industrial_expansion_enabled", true)),
					"industrial_review_interval_days": maxi(0, int(iv.get("industrial_review_interval_days", raw_cfg.get("industrial_review_interval_days", 15)))),
					"max_warehouses_general": maxi(0, int(iv.get("max_warehouses_general", out["max_warehouses_general"]))),
					"max_warehouses_wealthy": maxi(0, int(iv.get("max_warehouses_wealthy", out["max_warehouses_wealthy"]))),
					"greenfield_max_workshops_per_city": maxi(0, int(iv.get("greenfield_max_workshops_per_city", out["greenfield_max_workshops_per_city"]))),
					"max_industrial_liner_fleets_general": maxi(0, int(iv.get("max_industrial_liner_fleets_general", out["max_industrial_liner_fleets_general"]))),
					"max_industrial_liner_fleets_wealthy": maxi(0, int(iv.get("max_industrial_liner_fleets_wealthy", out["max_industrial_liner_fleets_wealthy"]))),
					"liner_review_interval_days": maxi(1, int(iv.get("liner_review_interval_days", out["liner_review_interval_days"]))),
				}
	out["industry_profiles"] = ind_out

	var pol_in: Variant = raw_cfg.get("politics_profiles", {})
	var pol_out: Dictionary = {}
	if pol_in is Dictionary:
		for pk in (pol_in as Dictionary):
			var pv_v: Variant = (pol_in as Dictionary)[pk]
			if pv_v is Dictionary:
				var pv: Dictionary = pv_v as Dictionary
				pol_out[String(pk)] = {
					"ai_governor_allow_tariff_hike": bool(pv.get("ai_governor_allow_tariff_hike", true)),
					"ai_governor_max_workshop_land_rent_mult": String(pv.get("ai_governor_max_workshop_land_rent_mult", "")).strip_edges(),
					"ai_governor_anti_rival_defense_enabled": bool(pv.get("ai_governor_anti_rival_defense_enabled", true)),
				}
	out["politics_profiles"] = pol_out
	return out


static func resolve_rival_profile(
		parsed_cfg: Dictionary,
		difficulty_preset: String = "",
		trade_fleet: String = "",
		industry: String = "",
		politics: String = "") -> Dictionary:
	var dp_map: Dictionary = parsed_cfg.get("difficulty_presets", {}) as Dictionary
	var tf_map: Dictionary = parsed_cfg.get("trade_fleet_profiles", {}) as Dictionary
	var ind_map: Dictionary = parsed_cfg.get("industry_profiles", {}) as Dictionary
	var pol_map: Dictionary = parsed_cfg.get("politics_profiles", {}) as Dictionary
	var def_dp: String = String(parsed_cfg.get("default_difficulty_preset", "standard"))

	var preset_id: String = ""
	if not difficulty_preset.is_empty() and dp_map.has(difficulty_preset):
		preset_id = difficulty_preset
	elif dp_map.has(def_dp):
		preset_id = def_dp
	elif dp_map.has("standard"):
		preset_id = "standard"
	elif not dp_map.is_empty():
		var dkeys: Array = dp_map.keys()
		dkeys.sort()
		preset_id = String(dkeys[0])
	else:
		preset_id = difficulty_preset if not difficulty_preset.is_empty() else def_dp

	var preset: Dictionary = dp_map.get(preset_id, {"trade_fleet": "standard", "industry": "steady", "politics": "pragmatic"}) as Dictionary
	var tf_def: String = String(preset.get("trade_fleet", "standard"))
	var ind_def: String = String(preset.get("industry", "steady"))
	var pol_def: String = String(preset.get("politics", "pragmatic"))

	var tf_id: String = tf_def
	if not trade_fleet.is_empty() and tf_map.has(trade_fleet):
		tf_id = trade_fleet
	elif tf_map.has(tf_def):
		tf_id = tf_def
	elif tf_map.has("standard"):
		tf_id = "standard"
	elif not tf_map.is_empty():
		var tkeys: Array = tf_map.keys()
		tkeys.sort()
		tf_id = String(tkeys[0])

	var ind_id: String = ind_def
	if not industry.is_empty() and ind_map.has(industry):
		ind_id = industry
	elif ind_map.has(ind_def):
		ind_id = ind_def
	elif ind_map.has("steady"):
		ind_id = "steady"
	elif not ind_map.is_empty():
		var ikeys: Array = ind_map.keys()
		ikeys.sort()
		ind_id = String(ikeys[0])

	var pol_id: String = pol_def
	if not politics.is_empty() and pol_map.has(politics):
		pol_id = politics
	elif pol_map.has(pol_def):
		pol_id = pol_def
	elif pol_map.has("pragmatic"):
		pol_id = "pragmatic"
	elif not pol_map.is_empty():
		var pkeys: Array = pol_map.keys()
		pkeys.sort()
		pol_id = String(pkeys[0])

	var tf_prof: Dictionary
	if tf_map.has(tf_id):
		tf_prof = (tf_map[tf_id] as Dictionary).duplicate(true)
	else:
		var aggs: Dictionary = parsed_cfg.get("aggression_multipliers", {}) as Dictionary
		var def_agg: String = String(parsed_cfg.get("default_rival_aggression", "standard"))
		var ag: Dictionary = aggs.get(def_agg, {"surplus_req_bps": 10000, "load_ratio_delta_bps": 0, "new_fleet_cooldown_days": 45}) as Dictionary
		tf_prof = {
			"port_dwell_min_ticks": 0,
			"port_dwell_max_ticks": 0,
			"max_goods_per_dispatch": maxi(0, int(parsed_cfg.get("max_goods_per_dispatch", 0))),
			"initial_fleet_review_min_day_min": maxi(0, int(parsed_cfg.get("initial_fleet_review_min_day_min", 0))),
			"initial_fleet_review_min_day_max": maxi(0, int(parsed_cfg.get("initial_fleet_review_min_day_max", 0))),
			"fleet_review_interval_days": maxi(1, int(parsed_cfg.get("fleet_review_interval_days", 30))),
			"max_orders_per_review": maxi(1, int(parsed_cfg.get("max_orders_per_review", 2))),
			"max_fleets_general": maxi(1, int(parsed_cfg.get("max_fleets_general", 20))),
			"max_fleets_wealthy": maxi(1, int(parsed_cfg.get("max_fleets_wealthy", 20))),
			"max_ships_per_fleet": maxi(1, int(parsed_cfg.get("max_ships_per_fleet", 4))),
			"surplus_req_bps": int(ag.get("surplus_req_bps", 10000)),
			"load_ratio_delta_bps": int(ag.get("load_ratio_delta_bps", 0)),
			"new_fleet_cooldown_days": maxi(0, int(ag.get("new_fleet_cooldown_days", 45))),
			"max_tramp_fleets": maxi(0, int(parsed_cfg.get("max_tramp_fleets", 2))),
			"liner_review_interval_days": maxi(1, int(parsed_cfg.get("liner_review_interval_days", 15))),
			"liner_empty_loop_replan_threshold": maxi(1, int(parsed_cfg.get("liner_empty_loop_replan_threshold", 2))),
		}

	var ind_prof: Dictionary
	if ind_map.has(ind_id):
		ind_prof = (ind_map[ind_id] as Dictionary).duplicate(true)
	else:
		ind_prof = {
			"industrial_expansion_enabled": true,
			"industrial_review_interval_days": maxi(1, int(parsed_cfg.get("industrial_review_interval_days", 15))),
			"max_warehouses_general": maxi(0, int(parsed_cfg.get("max_warehouses_general", 4))),
			"max_warehouses_wealthy": maxi(0, int(parsed_cfg.get("max_warehouses_wealthy", 7))),
			"greenfield_max_workshops_per_city": maxi(0, int(parsed_cfg.get("greenfield_max_workshops_per_city", 4))),
			"max_industrial_liner_fleets_general": maxi(0, int(parsed_cfg.get("max_industrial_liner_fleets_general", 5))),
			"max_industrial_liner_fleets_wealthy": maxi(0, int(parsed_cfg.get("max_industrial_liner_fleets_wealthy", 9))),
			"liner_review_interval_days": maxi(1, int(parsed_cfg.get("liner_review_interval_days", 15))),
		}

	var pol_prof: Dictionary
	if pol_map.has(pol_id):
		pol_prof = (pol_map[pol_id] as Dictionary).duplicate(true)
	else:
		pol_prof = {
			"ai_governor_allow_tariff_hike": true,
			"ai_governor_max_workshop_land_rent_mult": "",
			"ai_governor_anti_rival_defense_enabled": true,
		}

	return {
		"difficulty_preset": preset_id,
		"trade_fleet_id": tf_id,
		"industry_id": ind_id,
		"politics_id": pol_id,
		"trade_fleet": tf_prof,
		"industry": ind_prof,
		"politics": pol_prof,
	}


func _init(
		raw_cfg: Dictionary,
		rival_doctrines: Dictionary,
		rival_home_ports: Dictionary,
		rival_display_names: Dictionary = {},
		starting_preset_id: String = "humble",
		aggression_id: String = "standard",
		initial_fleet_created_ticks: Dictionary = {},
		difficulty_preset: String = "",
		trade_fleet_profile: String = "",
		industry_profile: String = "",
		politics_profile: String = "") -> void:
	_raw_cfg = parse_rival_tycoon_config(raw_cfg)
	_enabled = bool(_raw_cfg.get("enabled", true))
	_director_enabled = bool(_raw_cfg.get("director_enabled", true))
	_property_acquisition_enabled = bool(_raw_cfg.get("property_acquisition_enabled", false))
	_forbid_acquiring_player_properties = bool(_raw_cfg.get("forbid_acquiring_player_properties", true))
	_default_difficulty_preset = String(_raw_cfg.get("default_difficulty_preset", "standard"))
	_difficulty_presets = (_raw_cfg.get("difficulty_presets", {}) as Dictionary).duplicate(true)
	_trade_fleet_profiles = (_raw_cfg.get("trade_fleet_profiles", {}) as Dictionary).duplicate(true)
	_industry_profiles = (_raw_cfg.get("industry_profiles", {}) as Dictionary).duplicate(true)
	_politics_profiles = (_raw_cfg.get("politics_profiles", {}) as Dictionary).duplicate(true)

	_fleet_review_interval_days = maxi(1, int(_raw_cfg.get("fleet_review_interval_days", 30)))
	var load_bf: Array = _parse_bf_safe(_raw_cfg.get("add_ship_min_load_ratio", "0.68"), 68, 100)
	_add_ship_min_load_ratio_bps = BigFrac.floor_int(BigFrac.mul(load_bf, BigFrac.from_int(BPS_DENOM)))
	_priority_expand_fleet_max_ships = maxi(1, int(_raw_cfg.get("priority_expand_fleet_max_ships", 4)))
	_max_orders_per_review = maxi(1, int(_raw_cfg.get("max_orders_per_review", 2)))
	_max_ships_per_fleet = maxi(1, int(_raw_cfg.get("max_ships_per_fleet", 4)))
	_max_fleets_general = maxi(1, int(_raw_cfg.get("max_fleets_general", 20)))
	_max_fleets_wealthy = maxi(1, int(_raw_cfg.get("max_fleets_wealthy", 20)))
	_max_goods_per_dispatch = maxi(0, int(_raw_cfg.get("max_goods_per_dispatch", 0)))
	_initial_fleet_review_min_day_min = maxi(0, int(_raw_cfg.get("initial_fleet_review_min_day_min", 0)))
	_initial_fleet_review_min_day_max = maxi(0, int(_raw_cfg.get("initial_fleet_review_min_day_max", 0)))
	_max_concurrent_shipbuilding_orders_per_rival = maxi(1, int(_raw_cfg.get("max_concurrent_shipbuilding_orders_per_rival", 1)))
	_shipyard_queue_penalty_per_order = maxi(0, int(_raw_cfg.get("shipyard_queue_penalty_per_order", 40)))
	_shipyard_material_full_bonus = maxi(0, int(_raw_cfg.get("shipyard_material_full_bonus", 60)))
	_shipyard_light_fallback_material_threshold_pct = clampi(int(_raw_cfg.get("shipyard_light_fallback_material_threshold_pct", 50)), 0, PERCENT_SCALE)
	_max_tramp_fleets = maxi(0, int(_raw_cfg.get("max_tramp_fleets", 2)))
	_liner_empty_loop_replan_threshold = maxi(1, int(_raw_cfg.get("liner_empty_loop_replan_threshold", 2)))
	_wealthy_cash_threshold = _parse_bf_safe(_raw_cfg.get("wealthy_cash_threshold", "120000"), 120000, 1)
	_wealthy_preferred_min_cargo_capacity = _parse_bf_safe(_raw_cfg.get("wealthy_preferred_min_cargo_capacity", "300"), 300, 1)
	_new_fleet_min_retained_surplus = _parse_bf_safe(_raw_cfg.get("new_fleet_min_retained_surplus", "18000"), 18000, 1)
	_working_capital_reserve = _parse_bf_safe(_raw_cfg.get("working_capital_reserve", "15000"), 15000, 1)
	_working_capital_per_ship = _parse_bf_safe(_raw_cfg.get("working_capital_per_ship", "2500"), 2500, 1)
	_diversity_unowned_bonus_bps = int(_raw_cfg.get("diversity_unowned_bonus_bps", 2500))
	_escort_min_polity_tier = int(_raw_cfg.get("escort_min_polity_tier", 2))
	_escort_high_value_cash_threshold = _parse_bf_safe(_raw_cfg.get("escort_high_value_cash_threshold", "45000"), 45000, 1)

	_merchant_ship_types = []
	var mt_v: Variant = _raw_cfg.get("merchant_ship_types", [])
	if mt_v is Array:
		for x in (mt_v as Array):
			var sx: String = String(x)
			if not sx.is_empty():
				_merchant_ship_types.append(sx)

	_doctrine_ship_affinity = {}
	var da_v: Variant = _raw_cfg.get("doctrine_ship_affinity", {})
	if da_v is Dictionary:
		for dk in (da_v as Dictionary):
			var dv: Variant = (da_v as Dictionary)[dk]
			if dv is Dictionary:
				var m: Dictionary = {}
				for sk in (dv as Dictionary):
					m[String(sk)] = int((dv as Dictionary)[sk])
				_doctrine_ship_affinity[String(dk)] = m

	_starting_presets = {}
	var rp_v: Variant = _raw_cfg.get("starting_presets", {})
	if rp_v is Dictionary:
		for pid in (rp_v as Dictionary):
			var pv: Dictionary = (rp_v as Dictionary)[pid]
			_starting_presets[String(pid)] = {
				"starting_silver": _parse_bf_safe(pv.get("starting_silver", "20000"), 20000, 1),
				"ship_type_id": String(pv.get("ship_type_id", "")),
			}

	_aggression_multipliers = {}
	var ra_v: Variant = _raw_cfg.get("aggression_multipliers", {})
	if ra_v is Dictionary:
		for aid in (ra_v as Dictionary):
			var av: Dictionary = (ra_v as Dictionary)[aid]
			_aggression_multipliers[String(aid)] = {
				"surplus_req_bps": int(av.get("surplus_req_bps", 10000)),
				"load_ratio_delta_bps": int(av.get("load_ratio_delta_bps", 0)),
				"new_fleet_cooldown_days": int(av.get("new_fleet_cooldown_days", 30)),
			}
	if _aggression_multipliers.is_empty():
		_aggression_multipliers["standard"] = {"surplus_req_bps": 10000, "load_ratio_delta_bps": 0, "new_fleet_cooldown_days": 30}

	_rival_doctrines = rival_doctrines.duplicate()
	_rival_home_ports = rival_home_ports.duplicate()
	_rival_display_names = rival_display_names.duplicate()
	_starting_preset_id = starting_preset_id
	_aggression_id = aggression_id if _aggression_multipliers.has(aggression_id) else "standard"
	_fleet_created_ticks = initial_fleet_created_ticks.duplicate()

	var eff_tf: String = trade_fleet_profile
	if eff_tf.is_empty() and difficulty_preset.is_empty():
		if aggression_id == "gentle" or aggression_id == "relaxed":
			eff_tf = "relaxed"
		elif _trade_fleet_profiles.has(aggression_id):
			eff_tf = aggression_id
	_resolved_profile = resolve_rival_profile(_raw_cfg, difficulty_preset, eff_tf, industry_profile, politics_profile)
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


static func select_rivals_balanced(
		rival_pool: Array,
		rival_count: int,
		player_home_port_id: String = "",
		city_circles: Dictionary = {}) -> Array:
	if rival_count >= rival_pool.size():
		return rival_pool.duplicate()
	if rival_count <= 0:
		return []

	var by_doc: Dictionary = {}
	for d in DOCTRINE_ORDER:
		by_doc[d] = []
	var other: Array = []
	for tr_v in rival_pool:
		var tr: Dictionary = tr_v
		var doc: String = String(tr.get("doctrine", ""))
		if by_doc.has(doc):
			(by_doc[doc] as Array).append(tr)
		else:
			other.append(tr)

	var picked: Array = []
	var seen_circles: Dictionary = {}
	var used_ids: Dictionary = {}
	while picked.size() < rival_count:
		var progressed: bool = false
		for d in DOCTRINE_ORDER:
			if picked.size() >= rival_count:
				break
			var cands: Array = []
			for tr_v in (by_doc[d] as Array):
				var tr: Dictionary = tr_v
				if not used_ids.has(String(tr["trader_id"])):
					cands.append(tr)
			if cands.is_empty():
				continue
			cands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var a_fls: Array = a.get("fleets", [])
				var b_fls: Array = b.get("fleets", [])
				var a_hp: String = String((a_fls[0] as Dictionary)["home_port_id"]) if not a_fls.is_empty() else ""
				var b_hp: String = String((b_fls[0] as Dictionary)["home_port_id"]) if not b_fls.is_empty() else ""
				var a_col: int = 1 if (not player_home_port_id.is_empty() and a_hp == player_home_port_id) else 0
				var b_col: int = 1 if (not player_home_port_id.is_empty() and b_hp == player_home_port_id) else 0
				if a_col != b_col:
					return a_col < b_col
				var a_seen: int = 1 if seen_circles.has(String(city_circles.get(a_hp, ""))) else 0
				var b_seen: int = 1 if seen_circles.has(String(city_circles.get(b_hp, ""))) else 0
				if a_seen != b_seen:
					return a_seen < b_seen
				return String(a["trader_id"]) < String(b["trader_id"])
			)
			var chosen: Dictionary = cands[0]
			picked.append(chosen)
			used_ids[String(chosen["trader_id"])] = true
			var c_fls: Array = chosen.get("fleets", [])
			var c_hp: String = String((c_fls[0] as Dictionary)["home_port_id"]) if not c_fls.is_empty() else ""
			var c_cid: String = String(city_circles.get(c_hp, ""))
			if not c_cid.is_empty():
				seen_circles[c_cid] = true
			progressed = true
		if not progressed:
			break

	if picked.size() < rival_count:
		for tr_v in other:
			if picked.size() >= rival_count:
				break
			var tr: Dictionary = tr_v
			if not used_ids.has(String(tr["trader_id"])):
				picked.append(tr)
				used_ids[String(tr["trader_id"])] = true
	return picked


static func resolve_starting_preset(raw_cfg: Dictionary, preset_id: String) -> Dictionary:
	var rp_v: Variant = raw_cfg.get("starting_presets", {})
	if rp_v is Dictionary and (rp_v as Dictionary).has(preset_id):
		var pv: Dictionary = (rp_v as Dictionary)[preset_id]
		return {
			"starting_silver": _parse_bf_safe(pv.get("starting_silver", "20000"), 20000, 1),
			"ship_type_id": String(pv.get("ship_type_id", "")),
		}
	return {"starting_silver": BigFrac.from_int(20000), "ship_type_id": ""}


static func score_escort_candidate(
		main_cargo_speed: Array,
		escort_speed: Array,
		escort_deterrence: Array,
		escort_role: String,
		polity_tier: int,
		min_polity_tier: int,
		is_high_value_route: bool) -> bool:
	if BigFrac.cmp(escort_speed, main_cargo_speed) < 0:
		return false
	if BigFrac.sign_of(escort_deterrence) <= 0:
		return false
	if escort_role == Fleet.ROLE_WARSHIP:
		if polity_tier < min_polity_tier:
			return false
		if not is_high_value_route:
			return false
	return true


func enabled() -> bool:
	return _enabled


func active_rival_ids() -> Array[String]:
	var out: Array[String] = []
	for k in _rival_doctrines:
		out.append(String(k))
	out.sort()
	return out


func starting_preset_id() -> String:
	return _starting_preset_id


func aggression_id() -> String:
	return _aggression_id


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
	_resolved_profile = resolve_rival_profile(_raw_cfg, eff_dp, trade_fleet_in, industry_in, politics_in)
	_difficulty_preset = String(_resolved_profile["difficulty_preset"])
	_trade_fleet_profile_id = String(_resolved_profile["trade_fleet_id"])
	_industry_profile_id = String(_resolved_profile["industry_id"])
	_politics_profile_id = String(_resolved_profile["politics_id"])
	return _resolved_profile.duplicate(true)


func display_name_of(trader_id: String) -> String:
	return String(_rival_display_names.get(trader_id, trader_id))


func doctrine_of(trader_id: String) -> String:
	return String(_rival_doctrines.get(trader_id, ""))


func home_port_of(trader_id: String) -> String:
	return String(_rival_home_ports.get(trader_id, ""))


func created_tick_of_fleet(fleet_id: String) -> int:
	return int(_fleet_created_ticks.get(fleet_id, 0))


func telemetry() -> Dictionary:
	return {
		"active_rivals": _rival_doctrines.size(),
		"starting_preset_id": _starting_preset_id,
		"aggression_id": _aggression_id,
		"difficulty_preset": _difficulty_preset,
		"trade_fleet_profile": _trade_fleet_profile_id,
		"industry_profile": _industry_profile_id,
		"politics_profile": _politics_profile_id,
		"orders_placed_by_type": _orders_placed_by_type.duplicate(),
		"new_fleets_formed": _new_fleets_formed,
		"track_a_orders": _track_a_orders,
		"track_b_orders": _track_b_orders,
	}


func to_save_dict() -> Dictionary:
	var with_ord_list: Array = _rivals_with_ship_order.keys()
	with_ord_list.sort()
	return {
		"rival_doctrines": _rival_doctrines.duplicate(),
		"rival_home_ports": _rival_home_ports.duplicate(),
		"rival_display_names": _rival_display_names.duplicate(),
		"starting_preset_id": _starting_preset_id,
		"aggression_id": _aggression_id,
		"difficulty_preset": _difficulty_preset,
		"trade_fleet_profile": _trade_fleet_profile_id,
		"industry_profile": _industry_profile_id,
		"politics_profile": _politics_profile_id,
		"fleet_created_ticks": _fleet_created_ticks.duplicate(),
		"next_fleet_seq": _next_fleet_seq.duplicate(),
		"last_new_fleet_day": _last_new_fleet_day.duplicate(),
		"initial_review_day_by_rival": _initial_review_day_by_rival.duplicate(),
		"rivals_with_ship_order": with_ord_list,
		"load_samples": _load_samples.duplicate(true),
		"orders_placed_by_type": _orders_placed_by_type.duplicate(),
		"new_fleets_formed": _new_fleets_formed,
		"track_a_orders": _track_a_orders,
		"track_b_orders": _track_b_orders,
	}


func restore_save_dict(d: Dictionary) -> void:
	if d.has("starting_preset_id"):
		_starting_preset_id = String(d["starting_preset_id"])
	if d.has("aggression_id"):
		_aggression_id = String(d["aggression_id"])
	if d.has("difficulty_preset") or d.has("trade_fleet_profile") or d.has("industry_profile") or d.has("politics_profile"):
		_resolved_profile = resolve_rival_profile(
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
	if d.get("rival_display_names", null) is Dictionary:
		_rival_display_names = (d["rival_display_names"] as Dictionary).duplicate()
	if d.get("fleet_created_ticks", null) is Dictionary:
		_fleet_created_ticks = (d["fleet_created_ticks"] as Dictionary).duplicate()
	if d.get("next_fleet_seq", null) is Dictionary:
		_next_fleet_seq = (d["next_fleet_seq"] as Dictionary).duplicate()
	if d.get("last_new_fleet_day", null) is Dictionary:
		_last_new_fleet_day = (d["last_new_fleet_day"] as Dictionary).duplicate()
	_initial_review_day_by_rival = {}
	if d.get("initial_review_day_by_rival", null) is Dictionary:
		var raw_ir: Dictionary = d["initial_review_day_by_rival"] as Dictionary
		for ir_k in raw_ir:
			_initial_review_day_by_rival[String(ir_k)] = int(raw_ir[ir_k])
	_rivals_with_ship_order = {}
	if d.get("rivals_with_ship_order", null) is Array:
		for rid_v in (d["rivals_with_ship_order"] as Array):
			_rivals_with_ship_order[String(rid_v)] = true
	else:
		# 向後相容舊存檔：若已建過新隊，視為已下過造船單
		for rid_k in _last_new_fleet_day:
			_rivals_with_ship_order[String(rid_k)] = true
	if d.get("load_samples", null) is Dictionary:
		_load_samples = (d["load_samples"] as Dictionary).duplicate(true)
	if d.get("orders_placed_by_type", null) is Dictionary:
		_orders_placed_by_type = (d["orders_placed_by_type"] as Dictionary).duplicate()
	_new_fleets_formed = int(d.get("new_fleets_formed", 0))
	_track_a_orders = int(d.get("track_a_orders", 0))
	_track_b_orders = int(d.get("track_b_orders", 0))


func _agg_profile() -> Dictionary:
	var tf: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	return {
		"surplus_req_bps": int(tf.get("surplus_req_bps", 10000)),
		"load_ratio_delta_bps": int(tf.get("load_ratio_delta_bps", 0)),
		"new_fleet_cooldown_days": int(tf.get("new_fleet_cooldown_days", 30)),
	}


func _record_daily_loads(world: Variant) -> void:
	var cfg: Dictionary = world.config()
	var pg_sp: Dictionary = cfg["per_good_cargo_spaces"]
	var def_sp: Variant = cfg["default_good_cargo_space"]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) != trader_type:
			continue
		var tid: String = String(fl.owner_account_ref[1])
		if not _rival_doctrines.has(tid):
			continue
		var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
		if BigFrac.sign_of(cap_bf) <= 0:
			continue
		var rem_bf: Array = fl.remaining_cargo_space_big(pg_sp, def_sp)
		var used_bf: Array = BigFrac.sub(cap_bf, rem_bf)
		if BigFrac.sign_of(used_bf) < 0:
			used_bf = BigFrac.zero()
		var bps: int = BigFrac.floor_int(BigFrac.div(BigFrac.mul(used_bf, BigFrac.from_int(BPS_DENOM)), cap_bf))
		bps = clampi(bps, 0, BPS_DENOM)
		if not _load_samples.has(fl.fleet_id):
			_load_samples[fl.fleet_id] = []
		var arr: Array = _load_samples[fl.fleet_id]
		arr.append(bps)
		while arr.size() > 30:
			arr.remove_at(0)


func _claim_ready_orders(world: Variant, day_index: int, tick_idx: int) -> void:
	var sb_v: Variant = world.shipbuilding_manager()
	if sb_v == null:
		return
	var sb: Shipbuilding = sb_v as Shipbuilding
	if not sb.enabled():
		return
	var world_ctx: Dictionary = world.build_ctx_snapshot()
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var ready_orders: Array = sb.list_orders(null, null, null, Shipbuilding.STATUS_READY_FOR_PICKUP)
	for o_v in ready_orders:
		var order: Dictionary = o_v
		var buyer: Array = order["buyer_account"]
		if String(buyer[0]) != trader_type:
			continue
		var tid: String = String(buyer[1])
		if not _rival_doctrines.has(tid):
			continue
		var target_fid_v: Variant = order.get("target_fleet_id", null)
		if target_fid_v != null:
			var tfid: String = String(target_fid_v)
			var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(tfid)
			var tf_claim: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
			var claim_max_ships: int = maxi(1, int(tf_claim.get("max_ships_per_fleet", _max_ships_per_fleet)))
			if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id == order["port_id"] and not fl.is_repairing(tick_idx) and fl.ships.size() < claim_max_ships:
				var cr_a: Dictionary = sb.claim_order(world_ctx, String(order["order_id"]), buyer, day_index, tick_idx, tfid)
				if bool(cr_a.get("ok", false)):
					if world.has_method("_consume_accounting_events"):
						world._consume_accounting_events(cr_a.get("accounting_events", []))
					if world.has_method("trader_ai_handler"):
						var tai_a: Variant = world.call("trader_ai_handler")
						if tai_a != null and (tai_a as Object).has_method("record_external_ship_claim"):
							var rec_a: Dictionary = cr_a.get("receipt", {}) as Dictionary
							(tai_a as Object).call("record_external_ship_claim", fl, String(rec_a.get("ship_id", "")), int(rec_a.get("crew_assigned", 0)))
					continue
			var wait_base_day: int = int(order["ready_day"]) if order.get("ready_day", null) != null else day_index
			if day_index - wait_base_day < 30:
				continue
			var all_fls_fb: Array = world.fleet_registry().list_fleets()
			var cand_fls_fb: Array = []
			var cur_fleet_count: int = 0
			for fl_fb_v in all_fls_fb:
				var fl_fb: Fleet.FleetInstance = fl_fb_v
				if fl_fb == null:
					continue
				if String(fl_fb.owner_account_ref[0]) == trader_type and String(fl_fb.owner_account_ref[1]) == tid:
					cur_fleet_count += 1
					if fl_fb.status == Fleet.STATUS_DOCKED and fl_fb.current_port_id == order["port_id"] and not fl_fb.is_repairing(tick_idx) and fl_fb.ships.size() < claim_max_ships:
						cand_fls_fb.append(fl_fb)
			if not cand_fls_fb.is_empty():
				cand_fls_fb.sort_custom(func(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
					return a.fleet_id < b.fleet_id
				)
				var chosen_fb: Fleet.FleetInstance = cand_fls_fb[0]
				var cr_fb: Dictionary = sb.claim_order(world_ctx, String(order["order_id"]), buyer, day_index, tick_idx, chosen_fb.fleet_id)
				if bool(cr_fb.get("ok", false)):
					if world.has_method("_consume_accounting_events"):
						world._consume_accounting_events(cr_fb.get("accounting_events", []))
					if world.has_method("trader_ai_handler"):
						var tai_fb: Variant = world.call("trader_ai_handler")
						if tai_fb != null and (tai_fb as Object).has_method("record_external_ship_claim"):
							var rec_fb: Dictionary = cr_fb.get("receipt", {}) as Dictionary
							(tai_fb as Object).call("record_external_ship_claim", chosen_fb, String(rec_fb.get("ship_id", "")), int(rec_fb.get("crew_assigned", 0)))
					continue
			var guard_cap: Dictionary = compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
			var cash_cap_bf: Array = guard_cap["cash_bf"] as Array
			var tf_cap: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
			var eff_max_fleets: int = (
				maxi(1, int(tf_cap.get("max_fleets_wealthy", _max_fleets_wealthy)))
				if BigFrac.cmp(cash_cap_bf, _wealthy_cash_threshold) >= 0
				else maxi(1, int(tf_cap.get("max_fleets_general", _max_fleets_general)))
			)
			if cur_fleet_count >= eff_max_fleets:
				continue

		var seq: int = int(_next_fleet_seq.get(tid, 2))
		var new_fid: String = "%s_fleet_%d" % [tid, seq]
		while world.fleet_registry().get_fleet(new_fid) != null:
			seq += 1
			new_fid = "%s_fleet_%d" % [tid, seq]
		_next_fleet_seq[tid] = seq + 1
		var cr_b: Dictionary = sb.claim_order(world_ctx, String(order["order_id"]), buyer, day_index, tick_idx, null, new_fid, String(order["port_id"]))
		if bool(cr_b.get("ok", false)):
			if world.has_method("_consume_accounting_events"):
				world._consume_accounting_events(cr_b.get("accounting_events", []))
			_fleet_created_ticks[new_fid] = tick_idx
			_last_new_fleet_day[tid] = day_index
			_new_fleets_formed += 1
			var ae = world.accounting_engine()
			if ae != null:
				ae.register_fleet_owner(new_fid, buyer)
			if world.has_method("trader_ai_handler"):
				var tai_b: Variant = world.call("trader_ai_handler")
				if tai_b != null and (tai_b as Object).has_method("record_external_ship_claim"):
					var rec_b: Dictionary = cr_b.get("receipt", {}) as Dictionary
					var new_fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(new_fid)
					(tai_b as Object).call("record_external_ship_claim", new_fl, String(rec_b.get("ship_id", "")), int(rec_b.get("crew_assigned", 0)))


func _known_shipyard_context(world: Variant, trader_id: String) -> Dictionary:
	var valid_map: Dictionary = {}
	for pid_s in world.sea_chart().list_port_ids():
		valid_map[String(pid_s)] = true
	var live_ports: Dictionary = {}
	var known_ports: Dictionary = {}
	var legal_snaps: Dictionary = {}
	var hp: String = String(_rival_home_ports.get(trader_id, ""))
	if not hp.is_empty() and valid_map.has(hp):
		live_ports[hp] = true
		known_ports[hp] = true
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	for cid_s in world.list_city_ids():
		var cid: String = String(cid_s)
		if valid_map.has(cid) and world.get_trader_warehouse(cid, trader_id) != null:
			live_ports[cid] = true
			known_ports[cid] = true
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == trader_id:
			if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
				var cpid: String = String(fl.current_port_id)
				if valid_map.has(cpid):
					live_ports[cpid] = true
					known_ports[cpid] = true
	var ih: Variant = world.intel_sync_hook() if world.has_method("intel_sync_hook") else null
	if ih != null and (ih as Object).has_method("owner_ledger_snapshot"):
		var snaps: Dictionary = (ih as Object).call("owner_ledger_snapshot", acct_ref)
		for k_v in snaps:
			var ck: String = String(k_v)
			if not valid_map.has(ck):
				continue
			var sn: Variant = snaps[k_v]
			if sn != null and int(sn.observed_tick) > 0 and not bool(sn.is_unknown_fallback):
				known_ports[ck] = true
				legal_snaps[ck] = sn
	return {"known_ports": known_ports, "live_ports": live_ports, "legal_snaps": legal_snaps}


func _material_fulfillment_info(
		world: Variant,
		port_id: String,
		phys_mats: Array,
		live_ports: Dictionary,
		legal_snaps: Dictionary) -> Dictionary:
	if phys_mats.is_empty():
		return {"pct": PERCENT_SCALE, "has_active_cannons": false, "cannons_pct": PERCENT_SCALE}
	var is_live: bool = live_ports.has(port_id)
	var city_wh: Variant = null
	if is_live:
		var city_obj: Variant = world.get_city(port_id)
		if city_obj != null:
			city_wh = city_obj.city_warehouse()
	var snap: Variant = legal_snaps.get(port_id, null)
	var pct_sum: int = 0
	var count: int = 0
	var has_active_cannons: bool = false
	var cannons_pct: int = PERCENT_SCALE
	for pair_v in phys_mats:
		var pair: Array = pair_v
		if pair.size() < 2:
			continue
		var gid: String = String(pair[0])
		var req_raw: int = int(pair[1])
		if req_raw <= 0:
			continue
		var have_raw: int = 0
		if city_wh != null:
			have_raw = int(city_wh.quantity_of(gid))
		elif snap != null and (snap as Object).has_method("stock_of"):
			have_raw = int((snap as Object).call("stock_of", gid))
		var mat_pct: int = mini(PERCENT_SCALE, int((maxi(0, have_raw) * PERCENT_SCALE) / req_raw))
		pct_sum += mat_pct
		count += 1
		if gid == CANNONS_GOOD_ID:
			has_active_cannons = true
			cannons_pct = mat_pct
	if count <= 0:
		return {"pct": PERCENT_SCALE, "has_active_cannons": false, "cannons_pct": PERCENT_SCALE}
	return {
		"pct": int(pct_sum / count),
		"has_active_cannons": has_active_cannons,
		"cannons_pct": cannons_pct,
	}


func _choose_best_ship_and_port(
		world: Variant,
		trader_id: String,
		cash_bf: Array,
		owned_types: Dictionary,
		prefer_shallow: bool,
		escort_main_speed: Variant,
		budget_bf: Array,
		_day_index: int,
		allowed_port_ids: Dictionary = {}) -> Dictionary:
	var sb: Shipbuilding = world.shipbuilding_manager() as Shipbuilding
	var doc: String = String(_rival_doctrines.get(trader_id, "bulk_lifeline"))
	var aff: Dictionary = _doctrine_ship_affinity.get(doc, _doctrine_ship_affinity.get("bulk_lifeline", {}))
	var home_port: String = String(_rival_home_ports.get(trader_id, ""))
	var acct_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], trader_id]

	var ship_types: Dictionary = sb.ship_types()
	var cand_types: Array[String] = []
	if not _merchant_ship_types.is_empty():
		cand_types = _merchant_ship_types.duplicate()
	else:
		var st_keys: Array = ship_types.keys()
		st_keys.sort()
		for k_v in st_keys:
			var sp0: Dictionary = ship_types[k_v]
			if bool(sp0.get("is_ai_trade_ship", false)) and bool(sp0.get("buildable", false)):
				cand_types.append(String(k_v))
	if escort_main_speed != null and BigFrac.cmp(cash_bf, _escort_high_value_cash_threshold) >= 0:
		var st_keys2: Array = ship_types.keys()
		st_keys2.sort()
		for k_v2 in st_keys2:
			var k_s: String = String(k_v2)
			var sp2: Dictionary = ship_types[k_v2]
			if String(sp2.get("ship_role", "")) == Fleet.ROLE_WARSHIP and bool(sp2.get("buildable", false)) and BigFrac.cmp(BigFrac.from_variant(sp2["speed_cells_per_tick"]), escort_main_speed as Array) >= 0 and not cand_types.has(k_s):
				cand_types.append(k_s)

	var intel_ctx: Dictionary = _known_shipyard_context(world, trader_id)
	var known_ports: Dictionary = intel_ctx["known_ports"] as Dictionary
	var live_ports: Dictionary = intel_ctx["live_ports"] as Dictionary
	var legal_snaps: Dictionary = intel_ctx["legal_snaps"] as Dictionary
	var port_ids: Array = []
	if not allowed_port_ids.is_empty():
		for ap_v in known_ports:
			var ap_s: String = String(ap_v)
			if allowed_port_ids.has(ap_s):
				port_ids.append(ap_s)
	if port_ids.is_empty():
		port_ids = known_ports.keys()
	port_ids.sort()
	if port_ids.is_empty():
		return {}

	var has_best: bool = false
	var best_score: int = 0
	var best_tie_hash: int = 0
	var best_port: String = ""
	var best_type: String = ""
	var pg_v: Variant = world.polity_governance() if world.has_method("polity_governance") else null
	var is_track_a: bool = escort_main_speed != null
	var target_draft: String = DRAFT_SHALLOW if prefer_shallow else DRAFT_DEEP

	for st_id in cand_types:
		if not ship_types.has(st_id):
			continue
		var st_spec: Dictionary = ship_types[st_id]
		if not bool(st_spec.get("buildable", false)):
			continue
		var ref_px: Array = BigFrac.from_variant(st_spec["reference_price"])
		if BigFrac.cmp(ref_px, budget_bf) > 0:
			continue
		var st_role: String = String(st_spec.get("ship_role", ""))
		var st_draft: String = String(st_spec.get("draft_class", DRAFT_DEEP))
		for pid_v in port_ids:
			var pid: String = String(pid_v)
			var fac: Dictionary = sb.facility_of(pid)
			if fac.is_empty():
				continue
			var active_orders: int = sb.active_order_count_for_port(pid)
			if active_orders >= Shipbuilding.facility_max_active_orders(fac, sb.config()):
				continue
			var hl = world.harbor_lighterage_manager()
			var h_depth: String = String(hl.harbor_depth_of(pid)) if hl != null else DRAFT_DEEP
			var gov_prio_q: bool = false
			var fee_mult_q: Variant = null
			if pg_v != null and bool((pg_v as Object).call("enabled")):
				var terms_q: Dictionary = (pg_v as Object).call("governor_shipyard_terms", pid, acct_ref) as Dictionary
				gov_prio_q = bool(terms_q.get("is_governor_priority", false))
				fee_mult_q = terms_q.get("cash_fee_multiplier", null)
			var q: Dictionary = sb.quote_order(pid, st_id, h_depth, gov_prio_q, fee_mult_q)
			if q.is_empty() or not bool(q.get("eligible", false)):
				continue
			var score: int = 0
			if st_role == Fleet.ROLE_WARSHIP:
				if escort_main_speed == null:
					continue
				var tier: int = 0
				if pg_v != null and bool((pg_v as Object).call("enabled")):
					tier = int((pg_v as Object).call("standing_tier_for_city", acct_ref, pid))
				if not score_escort_candidate(
					escort_main_speed as Array,
					BigFrac.from_variant(st_spec["speed_cells_per_tick"]),
					BigFrac.from_variant(st_spec["deterrence_rating"]),
					st_role,
					tier,
					_escort_min_polity_tier,
					true
				):
					continue
				score = 165
			else:
				score = int(aff.get(st_id, 100))
				if prefer_shallow and st_draft == DRAFT_SHALLOW:
					score += 35
				elif not prefer_shallow and st_draft == DRAFT_DEEP:
					score += 35
				if is_track_a and st_draft != target_draft:
					score -= TRACK_A_DRAFT_MISMATCH_PENALTY
				if not owned_types.has(st_id):
					score += int((score * _diversity_unowned_bonus_bps) / BPS_DENOM)
					var already_ord: int = int(_orders_placed_by_type.get(st_id, 0))
					score += maxi(0, 90 - already_ord * 20)
				if BigFrac.cmp(cash_bf, _wealthy_cash_threshold) >= 0 and st_draft == DRAFT_DEEP and BigFrac.cmp(BigFrac.from_variant(st_spec["cargo_capacity"]), _wealthy_preferred_min_cargo_capacity) >= 0:
					score += 30
			if pid == home_port:
				score += 12
			score -= _shipyard_queue_penalty_per_order * active_orders
			var mat_info: Dictionary = _material_fulfillment_info(
				world, pid, q.get("physical_materials", []) as Array, live_ports, legal_snaps
			)
			var fulfillment_pct: int = int(mat_info["pct"])
			var has_active_cannons: bool = bool(mat_info["has_active_cannons"])
			var cannons_pct: int = int(mat_info["cannons_pct"])
			score += int((_shipyard_material_full_bonus * fulfillment_pct) / PERCENT_SCALE)
			if ((st_draft == DRAFT_DEEP or has_active_cannons) and fulfillment_pct < _shipyard_light_fallback_material_threshold_pct) or (has_active_cannons and cannons_pct < _shipyard_light_fallback_material_threshold_pct):
				score -= HEAVY_SHIP_SCARCE_MATERIAL_PENALTY
			var tie_hash: int = _deterministic_str_hash("%s|%s" % [trader_id, pid])
			var is_better: bool = false
			if not has_best:
				is_better = true
			elif score > best_score:
				is_better = true
			elif score == best_score:
				if tie_hash < best_tie_hash:
					is_better = true
				elif tie_hash == best_tie_hash and (pid < best_port or (pid == best_port and st_id < best_type)):
					is_better = true
			if is_better:
				has_best = true
				best_score = score
				best_tie_hash = tie_hash
				best_port = pid
				best_type = st_id
	if not has_best or best_port.is_empty() or best_type.is_empty():
		return {}
	return {"port_id": best_port, "ship_type_id": best_type}


func on_day_end(world: Variant, day_index: int, tick_idx: int) -> void:
	if not _enabled:
		return
	_record_daily_loads(world)
	_claim_ready_orders(world, day_index, tick_idx)

	var tf_prof: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	var review_interval: int = int(tf_prof.get("fleet_review_interval_days", _fleet_review_interval_days))
	if review_interval <= 0:
		return
	var sb_v: Variant = world.shipbuilding_manager()
	if sb_v == null:
		return
	var sb: Shipbuilding = sb_v as Shipbuilding
	if not sb.enabled():
		return

	var agg: Dictionary = _agg_profile()
	var min_load_bps: int = clampi(_add_ship_min_load_ratio_bps + int(agg["load_ratio_delta_bps"]), 1000, 9800)
	var surplus_req: Array = BigFrac.mul(_new_fleet_min_retained_surplus, BigFrac.make_ints(int(agg["surplus_req_bps"]), BPS_DENOM))
	var money_scale: int = int(world.config()["money_scale"])
	var led: Ledger = world.ledger()
	var world_ctx: Dictionary = world.build_ctx_snapshot()
	var max_per_trader: int = mini(int(sb.config()["max_concurrent_orders_per_trader"]), _max_concurrent_shipbuilding_orders_per_rival)
	var max_per_fleet: int = int(sb.config()["max_concurrent_orders_per_fleet"])
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var all_fleets: Array = world.fleet_registry().list_fleets()
	var max_orders_review: int = maxi(1, int(tf_prof.get("max_orders_per_review", _max_orders_per_review)))
	var max_ships_per_fleet: int = maxi(1, int(tf_prof.get("max_ships_per_fleet", _max_ships_per_fleet)))
	var max_fleets_general_eff: int = maxi(1, int(tf_prof.get("max_fleets_general", _max_fleets_general)))
	var max_fleets_wealthy_eff: int = maxi(1, int(tf_prof.get("max_fleets_wealthy", _max_fleets_wealthy)))

	var dir_v: Variant = world.rival_tycoon_director() if world.has_method("rival_tycoon_director") else null
	var init_min_day: int = maxi(0, int(tf_prof.get("initial_fleet_review_min_day_min", _initial_fleet_review_min_day_min)))
	var init_max_day: int = maxi(0, int(tf_prof.get("initial_fleet_review_min_day_max", _initial_fleet_review_min_day_max)))
	var world_seed: int = int(world.world_seed()) if world.has_method("world_seed") else 0
	for tid in active_rival_ids():
		if init_max_day > 0:
			if not _initial_review_day_by_rival.has(tid):
				_initial_review_day_by_rival[tid] = compute_deterministic_initial_review_day(world_seed, tid, init_min_day, init_max_day)
			var init_day: int = int(_initial_review_day_by_rival[tid])
			if not _rivals_with_ship_order.has(tid) and day_index < init_day:
				continue
			if (day_index - init_day) % review_interval != 0:
				continue
		else:
			# 舊設定無首輪緩衝區間時，沿用確定性錯開公式避免同日擠爆造船廠
			if (day_index + (_deterministic_str_hash(tid) % review_interval)) % review_interval != 0:
				continue
		if dir_v != null and bool((dir_v as Object).call("is_investment_paused", tid)):
			continue
		var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, tid)
		if acct_idx < 0:
			continue
		var acct_ref: Array = [trader_type, tid]
		if sb.open_orders_for_owner_count(acct_ref) >= max_per_trader:
			continue
		var guard: Dictionary = compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
		var cash_bf: Array = guard["cash_bf"] as Array
		var budget_bf: Array = guard["available_bf"] as Array
		if BigFrac.sign_of(budget_bf) <= 0:
			continue

		var trader_fleets: Array = []
		var owned_types: Dictionary = {}
		for fl_v in all_fleets:
			var fl: Fleet.FleetInstance = fl_v
			if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == tid:
				trader_fleets.append(fl)
				for sh_v in fl.ships:
					owned_types[String((sh_v as Dictionary)["ship_type_id"])] = true
		if trader_fleets.is_empty():
			continue
		trader_fleets.sort_custom(func(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
			return a.fleet_id < b.fleet_id
		)

		var orders_this_review: int = 0

		# 1) 優先執行軌道 B（保留盈餘另開新隊）：統一計入自由隊、商業／工業專線隊及在造新隊訂單
		var max_fleets: int = max_fleets_wealthy_eff if BigFrac.cmp(cash_bf, _wealthy_cash_threshold) >= 0 else max_fleets_general_eff
		var pending_new_fleet_orders: int = 0
		for o_chk_v in sb.list_orders(null, acct_ref):
			var o_chk: Dictionary = o_chk_v as Dictionary
			var o_st: String = String(o_chk.get("status", ""))
			if o_chk.get("target_fleet_id", null) == null and Shipbuilding.OPEN_ORDER_STATUSES.has(o_st):
				pending_new_fleet_orders += 1
		var last_new_d: int = int(_last_new_fleet_day.get(tid, -999))
		if orders_this_review < max_orders_review and sb.open_orders_for_owner_count(acct_ref) < max_per_trader and (trader_fleets.size() + pending_new_fleet_orders) < max_fleets and BigFrac.cmp(budget_bf, surplus_req) >= 0 and (day_index - last_new_d) >= int(agg["new_fleet_cooldown_days"]):
			var hp: String = String(_rival_home_ports.get(tid, ""))
			var hl_b = world.harbor_lighterage_manager()
			var hp_shallow: bool = hl_b != null and not hp.is_empty() and String(hl_b.harbor_depth_of(hp)) == DRAFT_SHALLOW
			var pick_b: Dictionary = _choose_best_ship_and_port(world, tid, cash_bf, owned_types, hp_shallow, null, budget_bf, day_index)
			if not pick_b.is_empty():
				var port_b: String = String(pick_b["port_id"])
				var pg_b: Variant = world.polity_governance() if world.has_method("polity_governance") else null
				var gov_prio_b: bool = false
				var fee_mult_b: Variant = null
				if pg_b != null and bool(pg_b.call("enabled")):
					var terms_b: Dictionary = pg_b.call("governor_shipyard_terms", port_b, acct_ref) as Dictionary
					gov_prio_b = bool(terms_b.get("is_governor_priority", false))
					fee_mult_b = terms_b.get("cash_fee_multiplier", null)
				var po_b: Dictionary = sb.place_order(world_ctx, port_b, acct_ref, String(pick_b["ship_type_id"]), null, day_index, true, max_ships_per_fleet, gov_prio_b, fee_mult_b)
				if bool(po_b.get("ok", false)):
					if world.has_method("_consume_accounting_events"):
						world._consume_accounting_events(po_b.get("accounting_events", []))
					var st_b: String = String(pick_b["ship_type_id"])
					_orders_placed_by_type[st_b] = int(_orders_placed_by_type.get(st_b, 0)) + 1
					_track_b_orders += 1
					_rivals_with_ship_order[tid] = true
					_last_new_fleet_day[tid] = day_index
					owned_types[st_b] = true
					orders_this_review += 1
					var g_b: Dictionary = compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
					cash_bf = g_b["cash_bf"] as Array
					budget_bf = g_b["available_bf"] as Array

		# 2) 軌道 A：未開新隊或仍有額度時，優先對船數較少且同吃水適配之滿載船隊加船擴容
		for fl_v in trader_fleets:
			if orders_this_review >= max_orders_review or sb.open_orders_for_owner_count(acct_ref) >= max_per_trader or BigFrac.sign_of(budget_bf) <= 0:
				break
			var fl_a: Fleet.FleetInstance = fl_v
			var r_a: Dictionary = _try_place_track_a(world, sb, world_ctx, led, acct_idx, acct_ref, tid, fl_a, owned_types, cash_bf, budget_bf, min_load_bps, max_per_fleet, money_scale, day_index)
			if bool(r_a["ok"]):
				orders_this_review += 1
				cash_bf = r_a["cash_bf"] as Array
				budget_bf = r_a["budget_bf"] as Array


static func compute_rival_capital_guard(
		world: Variant,
		trader_id: String,
		per_ship_bf: Array,
		fallback_reserve_bf: Array) -> Dictionary:
	var money_scale: int = int(world.config()["money_scale"])
	var qty_scale: int = int(world.config()["qty_scale"])
	var led: Ledger = world.ledger()
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, trader_id)
	var cash_bf: Array = BigFrac.make_ints(led.balance_of(acct_idx), money_scale) if acct_idx >= 0 else BigFrac.zero()
	var active_ships: int = 0
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == trader_id:
			active_ships += fl.ships.size()
	var sb_v: Variant = world.shipbuilding_manager()
	var pending_ships: int = 0
	if sb_v != null and (sb_v as Shipbuilding).enabled():
		pending_ships = (sb_v as Shipbuilding).open_orders_for_owner_count(acct_ref)
	var con_reserve_bf: Array = BigFrac.zero()
	var cids: PackedStringArray = world.list_city_ids()
	for cid_s in cids:
		var sim = world.get_city(cid_s)
		var cm = sim.construction_manager()
		if cm == null:
			continue
		for p_v in cm.list_projects():
			var proj: Dictionary = p_v
			if String(proj.get("status", "")) != "gathering_materials":
				continue
			var po: Array = proj.get("owner_account", [])
			if po.size() < 2 or String(po[0]) != trader_type or String(po[1]) != trader_id:
				continue
			var req_v: Variant = proj.get("required_materials", [])
			var del_v: Variant = proj.get("delivered_materials", [])
			var del_m: Dictionary = {}
			if del_v is Dictionary:
				del_m = del_v as Dictionary
			elif del_v is Array:
				for dp_v in (del_v as Array):
					var dp: Array = dp_v
					if dp.size() >= 2:
						del_m[String(dp[0])] = int(dp[1])
			var req_pairs: Array = []
			if req_v is Array:
				req_pairs = req_v as Array
			elif req_v is Dictionary:
				for gk in (req_v as Dictionary):
					req_pairs.append([gk, (req_v as Dictionary)[gk]])
			for pair_v in req_pairs:
				var pair: Array = pair_v
				var gid: String = String(pair[0])
				var rq: int = int(pair[1])
				var dq: int = int(del_m.get(gid, 0))
				var rem_q: int = maxi(0, rq - dq)
				if rem_q <= 0:
					continue
				var u_px: Array = BigFrac.from_int_frac(sim.market().price_model.base_price_of(gid))
				con_reserve_bf = BigFrac.add(con_reserve_bf, BigFrac.mul(BigFrac.make_ints(rem_q, qty_scale), u_px))
	# 預留 1.5x 動態跟價緩衝，防止木磚急單追價擊穿周轉金底線
	con_reserve_bf = BigFrac.mul(con_reserve_bf, BigFrac.make_ints(3, 2))
	var ship_floor_bf: Array = BigFrac.mul(per_ship_bf, BigFrac.from_int(active_ships + pending_ships)) if BigFrac.sign_of(per_ship_bf) > 0 else fallback_reserve_bf
	var floor_bf: Array = BigFrac.add(ship_floor_bf, con_reserve_bf)
	var avail_bf: Array = BigFrac.sub(cash_bf, floor_bf)
	if BigFrac.sign_of(avail_bf) < 0:
		avail_bf = BigFrac.zero()
	return {"cash_bf": cash_bf, "floor_bf": floor_bf, "available_bf": avail_bf}


func _try_place_track_a(
		world: Variant,
		sb: Shipbuilding,
		world_ctx: Dictionary,
		led: Ledger,
		acct_idx: int,
		acct_ref: Array,
		tid: String,
		fl: Fleet.FleetInstance,
		owned_types: Dictionary,
		cash_bf: Array,
		budget_bf: Array,
		min_load_bps: int,
		max_per_fleet: int,
		money_scale: int,
		day_index: int) -> Dictionary:
	var tf_a: Dictionary = _resolved_profile.get("trade_fleet", {}) as Dictionary
	var max_ships_a: int = maxi(1, int(tf_a.get("max_ships_per_fleet", _max_ships_per_fleet)))
	if fl.ships.size() >= max_ships_a:
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	if sb.open_orders_for_fleet_count(fl.fleet_id) >= max_per_fleet:
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var samples: Array = _load_samples.get(fl.fleet_id, [])
	if samples.is_empty():
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var sum_bps: int = 0
	for s_v in samples:
		sum_bps += int(s_v)
	if int(sum_bps / samples.size()) < min_load_bps:
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var min_spd: Array = []
	var has_shallow: bool = false
	for sh_v in fl.ships:
		var sh_d: Dictionary = sh_v
		var st_s: Dictionary = sb.ship_types().get(String(sh_d["ship_type_id"]), {})
		if String(st_s.get("draft_class", "deep")) == "shallow":
			has_shallow = true
		var spd: Array = BigFrac.from_variant(st_s.get("speed_cells_per_tick", BigFrac.one()))
		if min_spd.is_empty() or BigFrac.cmp(spd, min_spd) < 0:
			min_spd = spd
	var liner_ports: Dictionary = {}
	if world.has_method("get_player_auto_route"):
		var ar_v: Variant = world.call("get_player_auto_route", fl.fleet_id)
		if ar_v is Dictionary and bool((ar_v as Dictionary).get("enabled", false)):
			for st_v in ((ar_v as Dictionary).get("stops", []) as Array):
				if st_v is Dictionary:
					var sp_s: String = String((st_v as Dictionary).get("port_id", ""))
					if not sp_s.is_empty():
						liner_ports[sp_s] = true
		elif ar_v is Object:
			var ar_obj: Object = ar_v as Object
			var ar_en: bool = false
			if ar_obj.has_method("enabled"):
				ar_en = bool(ar_obj.call("enabled"))
			else:
				var en_prop: Variant = ar_obj.get("enabled")
				ar_en = (en_prop is bool and bool(en_prop))
			if ar_en:
				var stops_o: Variant = ar_obj.call("stops") if ar_obj.has_method("stops") else ar_obj.get("stops")
				if stops_o is Array:
					for st_ov in (stops_o as Array):
						if st_ov is Dictionary:
							var sp_o: String = String((st_ov as Dictionary).get("port_id", ""))
							if not sp_o.is_empty():
								liner_ports[sp_o] = true
						elif st_ov is Object:
							var st_obj: Object = st_ov as Object
							var sp_ov: Variant = st_obj.call("port_id") if st_obj.has_method("port_id") else st_obj.get("port_id")
							var sp_oo: String = String(sp_ov) if sp_ov != null else ""
							if not sp_oo.is_empty():
								liner_ports[sp_oo] = true
	var pick_a: Dictionary = _choose_best_ship_and_port(world, tid, cash_bf, owned_types, has_shallow, min_spd, budget_bf, day_index, liner_ports)
	if pick_a.is_empty():
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var port_a: String = String(pick_a["port_id"])
	var pg_a: Variant = world.polity_governance() if world.has_method("polity_governance") else null
	var gov_prio_a: bool = false
	var fee_mult_a: Variant = null
	if pg_a != null and bool(pg_a.call("enabled")):
		var terms_a: Dictionary = pg_a.call("governor_shipyard_terms", port_a, acct_ref) as Dictionary
		gov_prio_a = bool(terms_a.get("is_governor_priority", false))
		fee_mult_a = terms_a.get("cash_fee_multiplier", null)
	var po_a: Dictionary = sb.place_order(world_ctx, port_a, acct_ref, String(pick_a["ship_type_id"]), fl.fleet_id, day_index, true, max_ships_a, gov_prio_a, fee_mult_a)
	if not bool(po_a.get("ok", false)):
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	if world.has_method("_consume_accounting_events"):
		world._consume_accounting_events(po_a.get("accounting_events", []))
	var st_a: String = String(pick_a["ship_type_id"])
	_orders_placed_by_type[st_a] = int(_orders_placed_by_type.get(st_a, 0)) + 1
	_track_a_orders += 1
	_rivals_with_ship_order[tid] = true
	owned_types[st_a] = true
	var g_a: Dictionary = compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
	return {"ok": true, "cash_bf": g_a["cash_bf"] as Array, "budget_bf": g_a["available_bf"] as Array}
