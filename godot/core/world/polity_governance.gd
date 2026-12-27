extends RefCounted
## 五大通商圈雙層制度、三階商引特權與特許商首委任制（Stage 1 / G9A）。
## 1:1 對應 src/silver_sim/polity_governance.py；100% 零 float、無循環 preload。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")

const ERR_VALUE: String = "ValueError"
const ERR_KEY: String = "KeyError"
const ERR_PERMISSION: String = "PermissionError"

const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const KEY_SEP: String = "|"
const ACCT_SEP: String = ":"
const DEFAULT_GOVERNOR_TITLE: String = "甲必丹"
const STATUS_GATHERING: String = "gathering"
const STATUS_BUILDING: String = "building"
const STATUS_COMPLETED: String = "completed"

var _config: Dictionary = {}
var _money_scale: int = 100
var _qty_scale: int = 1000
var _divisor_raw: int = 1000

var _city_to_circle: Dictionary = {}
var _circle_ids: Array = []
var _city_local_label: Dictionary = {}
var _city_governor_title: Dictionary = {}
var _city_base_tax_rate: Dictionary = {}

# key: "type:entity|circle_id" -> int raw
var _circle_standing_raw: Dictionary = {}
# key: "type:entity|city_id" -> int raw
var _port_contribution_raw: Dictionary = {}
# city_id -> [type_str, entity_id] or null
var _governors: Dictionary = {}
var _review_history: Array = []
var _active_port_projects: Dictionary = {}
var _completed_port_projects: Dictionary = {}
var _port_project_seq: int = 0
var _today_city_tax_raw: Dictionary = {}
var _today_land_rent_raw: Dictionary = {}
var _governor_term_dividend_raw: Dictionary = {}
var _city_total_dividend_raw: Dictionary = {}
var _city_last_day_dividend_raw: Dictionary = {}
var _account_total_dividend_raw: Dictionary = {}
var _last_policy_change_day: Dictionary = {}
var _policy_cooldown_exempt: Dictionary = {}
var _window_city_tax_raw: Dictionary = {}
var _prev_window_city_tax_raw: Dictionary = {}
var _prev_tariff_rate: Dictionary = {}
var _laffer_cooldown_windows: Dictionary = {}
var _window_days_elapsed: Dictionary = {}
var _window_contrib_delta_raw: Dictionary = {}
var _ai_policy_history: Array = []


static func _bf(v: Variant) -> Array:
	if v is Array and BigFrac.is_valid(v as Array):
		return v as Array
	if v is PackedInt64Array:
		return BigFrac.from_int_frac(v as PackedInt64Array)
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var pf: PackedInt64Array = FixedPoint.parse_decimal(String(v))
		if pf.is_empty():
			return []
		return BigFrac.from_int_frac(pf)
	return BigFrac.from_variant(v)


static func _acct_key(acct: Array) -> String:
	return "%s%s%s" % [String(acct[ACCT_TYPE_POS]), ACCT_SEP, String(acct[ACCT_ENTITY_POS])]


static func _parse_acct_key(s: String) -> Array:
	var idx: int = s.find(ACCT_SEP)
	if idx <= 0 or idx >= s.length() - 1:
		return []
	return [s.substr(0, idx), s.substr(idx + 1)]


static func _pair_key(acct: Array, target_id: String) -> String:
	return "%s%s%s" % [_acct_key(acct), KEY_SEP, target_id]


static func _acct_eq(a: Variant, b: Variant) -> bool:
	if not (a is Array) or not (b is Array):
		return false
	var aa: Array = a
	var bb: Array = b
	if aa.size() != 2 or bb.size() != 2:
		return false
	return String(aa[0]) == String(bb[0]) and String(aa[1]) == String(bb[1])


static func _qty_ceil_raw(qty_bf: Array, qty_scale: int) -> int:
	var num: PackedInt64Array = BigInt.mul(qty_bf[0], BigInt.from_int(qty_scale))
	return BigInt.to_int(BigInt.ceil_div(num, qty_bf[1]))


static func _money_raw_city_receives(amt_bf: Array, money_scale: int) -> int:
	return Pricing.big_frac_to_money_raw(amt_bf, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)


static func _int_mul_bf_floor(val: int, bf: Array) -> int:
	var prod: PackedInt64Array = BigInt.mul(BigInt.from_int(val), bf[0])
	return BigInt.to_int(BigInt.floor_div(prod, bf[1]))


static func make_config(pg_raw: Dictionary = {}, pp_raw: Dictionary = {}) -> Dictionary:
	var enabled: bool = bool(pg_raw.get("enabled", true))
	var divisor_bf: Array = _bf(pg_raw.get("standing_points_divisor_taels", "10"))
	var start_tier: int = int(pg_raw.get("starting_home_circle_tier", 1))

	var thresh_in: Dictionary = pg_raw.get("tier_thresholds_points", {"0": 0, "1": 50, "2": 350, "3": 700}) as Dictionary
	var thresh: Dictionary = {}
	for k in thresh_in:
		thresh[int(String(k))] = int(thresh_in[k])

	var tax_in: Dictionary = pg_raw.get("tax_multiplier_by_tier", {"0": "1.00", "1": "0.80", "2": "0.50", "3": "0.30"}) as Dictionary
	var tax_map: Dictionary = {}
	for k in tax_in:
		tax_map[int(String(k))] = _bf(tax_in[k])

	var gov_tax_mult: Array = _bf(pg_raw.get("governor_local_tax_multiplier", "0.00"))

	var lr_in: Dictionary = pg_raw.get("land_rent_multiplier_by_tier", {"0": "1.00", "1": "1.00", "2": "1.00", "3": "1.00"}) as Dictionary
	var lr_map: Dictionary = {}
	for k in lr_in:
		lr_map[int(String(k))] = _bf(lr_in[k])
	var gov_lr_mult: Array = _bf(pg_raw.get("governor_local_land_rent_multiplier", "1.00"))

	var gov_div_rate: Array = _bf(pg_raw.get("governor_dividend_rate", "0.12"))
	if gov_div_rate.is_empty() or BigFrac.sign_of(gov_div_rate) < 0 or BigFrac.cmp(gov_div_rate, BigFrac.one()) > 0:
		return {"ok": false, "error": ERR_VALUE}
	var gov_div_floor: Array = _bf(pg_raw.get("governor_dividend_treasury_floor", "5000"))
	if gov_div_floor.is_empty() or BigFrac.sign_of(gov_div_floor) < 0:
		return {"ok": false, "error": ERR_VALUE}
	var gov_sy_mult: Array = _bf(pg_raw.get("governor_shipyard_fee_multiplier", "0.85"))
	if gov_sy_mult.is_empty() or BigFrac.sign_of(gov_sy_mult) <= 0:
		return {"ok": false, "error": ERR_VALUE}
	var gov_self_lr_mult: Array = _bf(pg_raw.get("governor_self_land_rent_multiplier", "0.50"))
	if gov_self_lr_mult.is_empty() or BigFrac.sign_of(gov_self_lr_mult) < 0:
		return {"ok": false, "error": ERR_VALUE}
	var raw_tariff_opts: Array = pg_raw.get("governor_tariff_options", ["0.01", "0.02", "0.04"]) as Array
	if raw_tariff_opts.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	var tariff_opts: Array = []
	var max_tariff_bf: Array = BigFrac.make_ints(1, 5)
	for tv in raw_tariff_opts:
		var tbf: Array = _bf(tv)
		if tbf.is_empty() or BigFrac.sign_of(tbf) < 0 or BigFrac.cmp(tbf, max_tariff_bf) > 0:
			return {"ok": false, "error": ERR_VALUE}
		tariff_opts.append(tbf)
	tariff_opts.sort_custom(func(a: Array, b: Array) -> bool: return BigFrac.cmp(a, b) < 0)
	var raw_ws_lr_opts: Array = pg_raw.get("governor_workshop_land_rent_options", ["0.80", "1.00", "3.00"]) as Array
	if raw_ws_lr_opts.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	var ws_lr_opts: Array = []
	for wv in raw_ws_lr_opts:
		var wbf: Array = _bf(wv)
		if wbf.is_empty() or BigFrac.sign_of(wbf) < 0:
			return {"ok": false, "error": ERR_VALUE}
		ws_lr_opts.append(wbf)
	ws_lr_opts.sort_custom(func(a: Array, b: Array) -> bool: return BigFrac.cmp(a, b) < 0)
	var pol_interval_days: int = int(pg_raw.get("governor_policy_review_interval_days", 15))
	if pol_interval_days < 1:
		return {"ok": false, "error": ERR_VALUE}

	var cw_in: Dictionary = pg_raw.get("contribution_weights", {
		"market_trade": "1.0",
		"buy_order_city_or_ship": "1.5",
		"buy_order_official_routine": "2.0",
		"buy_order_official_emergency": "4.0",
		"land_rent": "1.0",
	}) as Dictionary
	var cw_map: Dictionary = {}
	for k in cw_in:
		cw_map[String(k)] = _bf(cw_in[k])

	var pp_specs: Dictionary = {}
	var raw_projs: Dictionary = pp_raw.get("projects", {}) as Dictionary
	for pid_v in raw_projs:
		var pid: String = String(pid_v)
		var pd: Dictionary = raw_projs[pid_v]
		var mats: Dictionary = {}
		var raw_mats: Dictionary = pd.get("required_materials", {}) as Dictionary
		for gid_v in raw_mats:
			mats[String(gid_v)] = _bf(raw_mats[gid_v])
		pp_specs[pid] = {
			"project_id": pid,
			"display_name_zh": String(pd.get("display_name_zh", pid)),
			"cash_fee": _bf(pd.get("cash_fee", "0")),
			"build_days": int(pd.get("build_days", 1)),
			"required_materials": mats,
			"required_current_shipyard_tier": pd.get("required_current_shipyard_tier", null),
			"target_shipyard_tier": pd.get("target_shipyard_tier", null),
			"required_current_harbor_depth": pd.get("required_current_harbor_depth", null),
			"target_harbor_depth": pd.get("target_harbor_depth", null),
			"require_deep_harbor": bool(pd.get("require_deep_harbor", false)),
			"required_current_wall_stage": pd.get("required_current_wall_stage", null),
			"target_wall_stage": pd.get("target_wall_stage", null),
			"min_population": int(pd.get("min_population", 0)),
		}

	return {
		"ok": true,
		"config": {
			"enabled": enabled,
			"standing_points_divisor_taels": divisor_bf,
			"starting_home_circle_tier": start_tier,
			"tier_thresholds_points": thresh,
			"tax_multiplier_by_tier": tax_map,
			"governor_local_tax_multiplier": gov_tax_mult,
			"land_rent_multiplier_by_tier": lr_map,
			"governor_local_land_rent_multiplier": gov_lr_mult,
			"governor_dividend_rate": gov_div_rate,
			"governor_dividend_treasury_floor": gov_div_floor,
			"governor_shipyard_fee_multiplier": gov_sy_mult,
			"governor_self_land_rent_multiplier": gov_self_lr_mult,
			"governor_tariff_options": tariff_opts,
			"governor_workshop_land_rent_options": ws_lr_opts,
			"governor_policy_review_interval_days": pol_interval_days,
			"contribution_weights": cw_map,
			"min_tier_for_warehouse": int(pg_raw.get("min_tier_for_warehouse", 1)),
			"min_tier_for_property": int(pg_raw.get("min_tier_for_property", 2)),
			"min_tier_for_warship": int(pg_raw.get("min_tier_for_warship", 2)),
			"min_tier_for_governor": int(pg_raw.get("min_tier_for_governor", 3)),
			"governor_review_interval_days": int(pg_raw.get("governor_review_interval_days", 180)),
			"contribution_decay_ratio": _bf(pg_raw.get("contribution_decay_ratio", "0.50")),
			"ai_governor_upgrade_safety_mult": _bf(pg_raw.get("ai_governor_upgrade_safety_mult", "1.25")),
			"require_player_warehouse_for_governor": bool(pg_raw.get("require_player_warehouse_for_governor", true)),
			"port_project_buy_order_priority_rank": int(pp_raw.get("buy_order_priority_rank", 2)),
			"port_project_buy_order_price_multiplier": _bf(pp_raw.get("buy_order_price_multiplier", "1.20")),
			"port_project_buy_order_market_premium_multiplier": _bf(pp_raw.get("buy_order_market_premium_multiplier", "1.08")),
			"port_projects": pp_specs,
			"famine_governor_daily_standing_penalty_points": int(pg_raw.get("famine_governor_daily_standing_penalty_points", 5)),
			"famine_mothball_daily_standing_penalty_points": int(pg_raw.get("famine_mothball_daily_standing_penalty_points", 8)),
		},
	}


static func create(
	config: Dictionary,
	money_scale: int,
	qty_scale: int,
	city_to_circle: Dictionary,
	city_local_polity_label: Dictionary = {},
	city_governor_title: Dictionary = {},
	city_base_tax_rate: Dictionary = {}
) -> Dictionary:
	var sys: RefCounted = load("res://core/world/polity_governance.gd").new()
	sys._config = config.duplicate(true)
	sys._money_scale = money_scale
	sys._qty_scale = qty_scale
	sys._divisor_raw = maxi(1, _money_raw_city_receives(config["standing_points_divisor_taels"] as Array, money_scale))
	sys._city_to_circle = city_to_circle.duplicate(true)
	var seen_c: Dictionary = {}
	for cid_v in sys._city_to_circle:
		var cid: String = String(cid_v)
		seen_c[String(sys._city_to_circle[cid_v])] = true
		sys._governors[cid] = null
	sys._circle_ids = seen_c.keys()
	sys._circle_ids.sort()
	sys._city_local_label = city_local_polity_label.duplicate(true)
	sys._city_governor_title = city_governor_title.duplicate(true)
	sys._city_base_tax_rate = city_base_tax_rate.duplicate(true)
	return {"ok": true, "system": sys}


func config() -> Dictionary:
	return _config


func enabled() -> bool:
	return bool(_config.get("enabled", false))


func divisor_raw() -> int:
	return _divisor_raw


func circle_ids() -> Array:
	return _circle_ids


func review_history() -> Array:
	return _review_history


func circle_of_city(city_id: String) -> String:
	return String(_city_to_circle.get(city_id, ""))


func local_polity_label(city_id: String) -> String:
	return String(_city_local_label.get(city_id, city_id))


func governor_title(city_id: String) -> String:
	return String(_city_governor_title.get(city_id, DEFAULT_GOVERNOR_TITLE))


func governor_of_city(city_id: String) -> Variant:
	return _governors.get(city_id, null)


func set_governor(city_id: String, acct_ref: Variant) -> void:
	if acct_ref is Array:
		var a: Array = acct_ref
		_governors[city_id] = [String(a[0]), String(a[1])]
	else:
		_governors[city_id] = null


func initialize_starting_standing(acct_ref: Array, home_port_id: String) -> void:
	if not _city_to_circle.has(home_port_id):
		return
	var home_circle: String = String(_city_to_circle[home_port_id])
	var start_tier: int = maxi(0, int(_config.get("starting_home_circle_tier", 1)))
	var thresh: Dictionary = _config["tier_thresholds_points"] as Dictionary
	var threshold_pts: int = int(thresh.get(start_tier, 0))
	var start_raw: int = threshold_pts * _divisor_raw
	var key: String = _pair_key(acct_ref, home_circle)
	if int(_circle_standing_raw.get(key, 0)) < start_raw:
		_circle_standing_raw[key] = start_raw


func standing_raw(acct_ref: Array, circle_id: String) -> int:
	return int(_circle_standing_raw.get(_pair_key(acct_ref, circle_id), 0))


func standing_points(acct_ref: Array, circle_id: String) -> int:
	return int(standing_raw(acct_ref, circle_id) / _divisor_raw)


func standing_tier(acct_ref: Array, circle_id: String) -> int:
	var pts: int = standing_points(acct_ref, circle_id)
	var thresh: Dictionary = _config["tier_thresholds_points"] as Dictionary
	var tiers: Array = thresh.keys()
	tiers.sort()
	var tier: int = 0
	for t_v in tiers:
		var t: int = int(t_v)
		if pts >= int(thresh[t_v]):
			tier = t
	return tier


func standing_tier_for_city(acct_ref: Array, city_id: String) -> int:
	if not _city_to_circle.has(city_id):
		return 0
	return standing_tier(acct_ref, String(_city_to_circle[city_id]))


func port_contribution_raw(acct_ref: Array, city_id: String) -> int:
	return int(_port_contribution_raw.get(_pair_key(acct_ref, city_id), 0))


func port_contribution_points(acct_ref: Array, city_id: String) -> int:
	return int(port_contribution_raw(acct_ref, city_id) / _divisor_raw)


var _excluded_trader_ids: Dictionary = {}


func set_excluded_trader_ids(trader_ids: Array) -> void:
	_excluded_trader_ids.clear()
	for tid_v in trader_ids:
		_excluded_trader_ids[String(tid_v)] = true


func is_excluded_trader(tid: String) -> bool:
	return _excluded_trader_ids.has(tid)


func record_contribution(city_id: String, acct_ref: Array, base_tax_equiv_raw: int, weight_key: String) -> int:
	if not enabled() or base_tax_equiv_raw <= 0:
		return 0
	var atype: String = String(acct_ref[ACCT_TYPE_POS])
	if atype != "player" and atype != "trader":
		return 0
	if atype == "trader" and acct_ref.size() >= 2 and _excluded_trader_ids.has(String(acct_ref[1])):
		return 0
	if not _city_to_circle.has(city_id):
		return 0
	var circle_id: String = String(_city_to_circle[city_id])
	var cw_map: Dictionary = _config["contribution_weights"] as Dictionary
	var weight: Array = cw_map.get(weight_key, BigFrac.one()) as Array
	var delta_raw: int = _int_mul_bf_floor(base_tax_equiv_raw, weight)
	if delta_raw <= 0:
		return 0
	var c_key: String = _pair_key(acct_ref, circle_id)
	_circle_standing_raw[c_key] = int(_circle_standing_raw.get(c_key, 0)) + delta_raw
	var p_key: String = _pair_key(acct_ref, city_id)
	_port_contribution_raw[p_key] = int(_port_contribution_raw.get(p_key, 0)) + delta_raw
	_window_contrib_delta_raw[p_key] = int(_window_contrib_delta_raw.get(p_key, 0)) + delta_raw
	return delta_raw


func penalize_standing_points(city_id: String, acct_ref: Array, penalty_points: int) -> int:
	if not enabled() or penalty_points <= 0:
		return 0
	var atype: String = String(acct_ref[ACCT_TYPE_POS])
	if atype != "player" and atype != "trader":
		return 0
	if not _city_to_circle.has(city_id):
		return 0
	var circle_id: String = String(_city_to_circle[city_id])
	var deduct_raw: int = penalty_points * _divisor_raw
	var c_key: String = _pair_key(acct_ref, circle_id)
	var cur_c: int = int(_circle_standing_raw.get(c_key, 0))
	var new_c: int = cur_c - deduct_raw if cur_c > deduct_raw else 0
	_circle_standing_raw[c_key] = new_c
	var p_key: String = _pair_key(acct_ref, city_id)
	var cur_p: int = int(_port_contribution_raw.get(p_key, 0))
	var new_p: int = cur_p - deduct_raw if cur_p > deduct_raw else 0
	_port_contribution_raw[p_key] = new_p
	return cur_c - new_c


func run_famine_accountability_check(world_ctx: Dictionary, day_index: int) -> Array:
	if not enabled():
		return []
	var gov_pen: int = maxi(0, int(_config.get("famine_governor_daily_standing_penalty_points", 5)))
	var moth_pen: int = maxi(0, int(_config.get("famine_mothball_daily_standing_penalty_points", 8)))
	var events: Array = []
	if gov_pen <= 0 and moth_pen <= 0:
		return events
	var city_sims: Dictionary = world_ctx.get("city_sims", {}) as Dictionary
	var city_ids: Array = city_sims.keys()
	city_ids.sort()
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var sim: Object = city_sims[cid] as Object
		if sim == null:
			continue
		var sim_cfg: Dictionary = sim.call("config") as Dictionary
		var sat_cfg: Dictionary = sim_cfg.get("population_flow_config", sim_cfg.get("satisfaction_config", {})) as Dictionary
		var leave_thr: Array = _bf(sat_cfg.get("leave_threshold", "30"))
		var sats: Dictionary = sim.call("satisfactions") as Dictionary
		var com_sat: Array = leave_thr
		if sats.has(3):
			com_sat = _bf(sats[3])
		elif sats.has("poor"):
			com_sat = _bf(sats["poor"])
		if BigFrac.cmp(com_sat, leave_thr) >= 0:
			continue
		var mkt: Object = sim.call("market") as Object
		var pmodel: Object = mkt.get("price_model")
		var staple_crisis: bool = false
		for sg in ["rice", "salt"]:
			var has_g: bool = false
			if pmodel != null:
				var profs: Variant = pmodel.get("_profiles")
				if profs is Dictionary:
					has_g = (profs as Dictionary).has(sg)
			if has_g and int(mkt.call("current_band", sg)) == Pricing.BAND_0_CRITICAL:
				staple_crisis = true
				break
		if not staple_crisis:
			continue

		var gov: Variant = _governors.get(cid, null)
		if gov is Array and gov_pen > 0:
			var gov_arr: Array = gov
			var g_type: String = String(gov_arr[ACCT_TYPE_POS])
			if g_type == "player" or g_type == "trader":
				var g_ded: int = penalize_standing_points(cid, gov_arr, gov_pen)
				events.append({
					"day_index": day_index,
					"city_id": cid,
					"reason": "famine_governor",
					"account": [g_type, String(gov_arr[ACCT_ENTITY_POS])],
					"penalty_points": gov_pen,
					"deducted_raw": g_ded,
				})

		if moth_pen > 0:
			for ws_v in (sim.call("workshops") as Array):
				var ws: Object = ws_v as Object
				if ws == null:
					continue
				if not bool(ws.get("is_mothballed")):
					continue
				var og: String = String(ws.get("output_good_id"))
				if og != "rice" and og != "salt":
					continue
				var wo: Array = ws.get("owner_account") as Array
				if wo.size() < 2:
					continue
				var wt: String = String(wo[ACCT_TYPE_POS])
				if wt != "player" and wt != "trader":
					continue
				var w_ded: int = penalize_standing_points(cid, wo, moth_pen)
				events.append({
					"day_index": day_index,
					"city_id": cid,
					"reason": "famine_mothballed_staple_workshop",
					"workshop_id": String(ws.get("workshop_id")),
					"good_id": og,
					"account": [wt, String(wo[ACCT_ENTITY_POS])],
					"penalty_points": moth_pen,
					"deducted_raw": w_ded,
				})
	return events


func tax_multiplier(city_id: String, acct_ref: Array) -> Array:
	if not enabled():
		return BigFrac.one()
	var atype: String = String(acct_ref[ACCT_TYPE_POS])
	if atype != "player" and atype != "trader":
		return BigFrac.one()
	if _acct_eq(_governors.get(city_id, null), acct_ref):
		return _config["governor_local_tax_multiplier"] as Array
	var tier: int = standing_tier_for_city(acct_ref, city_id)
	var tax_map: Dictionary = _config["tax_multiplier_by_tier"] as Dictionary
	return tax_map.get(tier, BigFrac.one()) as Array


func effective_trade_tax_rate(city_id: String, acct_ref: Array) -> Array:
	var base_rate: Array = _city_base_tax_rate.get(city_id, BigFrac.make_ints(1, 50)) as Array
	return BigFrac.mul(base_rate, tax_multiplier(city_id, acct_ref))


func land_rent_multiplier(city_id: String, acct_ref: Array) -> Array:
	if not enabled():
		return BigFrac.one()
	if _acct_eq(_governors.get(city_id, null), acct_ref):
		return _config["governor_local_land_rent_multiplier"] as Array
	var tier: int = standing_tier_for_city(acct_ref, city_id)
	var lr_map: Dictionary = _config["land_rent_multiplier_by_tier"] as Dictionary
	return lr_map.get(tier, BigFrac.one()) as Array


func can_build_warehouse(city_id: String, acct_ref: Array, has_docked_fleet: bool) -> Dictionary:
	if not has_docked_fleet:
		return {"ok": false, "reason": "須有本號船隊停泊於本港方可設立商棧"}
	if not enabled():
		return {"ok": true, "reason": ""}
	var tier: int = standing_tier_for_city(acct_ref, city_id)
	var req: int = int(_config.get("min_tier_for_warehouse", 1))
	if tier < req:
		return {"ok": false, "reason": "所屬通商圈商引未達 %d 階（目前 %d 階）" % [req, tier]}
	return {"ok": true, "reason": ""}


func can_build_property(city_id: String, acct_ref: Array, has_warehouse: bool) -> Dictionary:
	if not has_warehouse:
		return {"ok": false, "reason": "須先於本港設立自家商棧（商棧為首棟建築）"}
	if not enabled():
		return {"ok": true, "reason": ""}
	var tier: int = standing_tier_for_city(acct_ref, city_id)
	var req: int = int(_config.get("min_tier_for_property", 2))
	if tier < req:
		return {"ok": false, "reason": "所屬通商圈商引未達 %d 階（目前 %d 階）" % [req, tier]}
	return {"ok": true, "reason": ""}


func can_commission_warship(city_id: String, acct_ref: Array) -> Dictionary:
	if not enabled():
		return {"ok": true, "reason": ""}
	var tier: int = standing_tier_for_city(acct_ref, city_id)
	var req: int = int(_config.get("min_tier_for_warship", 2))
	if tier < req:
		return {"ok": false, "reason": "訂造專屬戰艦須本港通商圈達 %d 階（目前 %d 階）" % [req, tier]}
	return {"ok": true, "reason": ""}


func active_port_project(city_id: String) -> Variant:
	return _active_port_projects.get(city_id, null)


func completed_port_projects(city_id: String) -> Array:
	return (_completed_port_projects.get(city_id, []) as Array).duplicate(true)


func port_candidates(world_ctx: Dictionary, city_id: String) -> Array:
	var req_tier: int = int(_config.get("min_tier_for_governor", 3))
	var req_wh: bool = bool(_config.get("require_player_warehouse_for_governor", true))
	var has_wh_fn: Callable = world_ctx.get("has_player_warehouse", Callable()) as Callable
	var rows: Array = []
	var seen: Dictionary = {}
	var suffix: String = KEY_SEP + city_id
	for pk_v in _port_contribution_raw:
		var pk: String = String(pk_v)
		if not pk.ends_with(suffix):
			continue
		var acct_str: String = pk.substr(0, pk.length() - suffix.length())
		if seen.has(acct_str):
			continue
		seen[acct_str] = true
		var acct: Array = _parse_acct_key(acct_str)
		if acct.is_empty():
			continue
		var tier: int = standing_tier_for_city(acct, city_id)
		if tier < req_tier:
			continue
		if String(acct[ACCT_TYPE_POS]) == "player" and req_wh and has_wh_fn.is_valid():
			if not bool(has_wh_fn.call(city_id, String(acct[ACCT_ENTITY_POS]))):
				continue
		var contrib: int = int(_port_contribution_raw[pk_v])
		if contrib <= 0:
			continue
		rows.append({"account": acct, "contribution_raw": contrib, "tier": tier})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ca: int = int(a["contribution_raw"])
		var cb: int = int(b["contribution_raw"])
		if ca != cb:
			return ca > cb
		var aa: Array = a["account"]
		var ab: Array = b["account"]
		if String(aa[0]) != String(ab[0]):
			return String(aa[0]) < String(ab[0])
		return String(aa[1]) < String(ab[1]))
	return rows


func _bf_in_list(val_bf: Array, opts: Array) -> bool:
	for opt_v in opts:
		if BigFrac.cmp(val_bf, opt_v as Array) == 0:
			return true
	return false


func governor_shipyard_terms(city_id: String, buyer_acct: Variant) -> Dictionary:
	if not enabled() or not (buyer_acct is Array):
		return {"is_governor_priority": false, "cash_fee_multiplier": BigFrac.one()}
	var incumbent: Variant = _governors.get(city_id, null)
	if incumbent != null and _acct_eq(incumbent, buyer_acct):
		return {
			"is_governor_priority": true,
			"cash_fee_multiplier": (_config["governor_shipyard_fee_multiplier"] as Array).duplicate(true),
		}
	return {"is_governor_priority": false, "cash_fee_multiplier": BigFrac.one()}


func record_daily_city_tax(city_id: String, amount_raw: int) -> void:
	if not enabled() or amount_raw <= 0:
		return
	_today_city_tax_raw[city_id] = int(_today_city_tax_raw.get(city_id, 0)) + amount_raw
	_window_city_tax_raw[city_id] = int(_window_city_tax_raw.get(city_id, 0)) + amount_raw


func record_daily_land_rent(city_id: String, amount_raw: int) -> void:
	if not enabled() or amount_raw <= 0:
		return
	_today_land_rent_raw[city_id] = int(_today_land_rent_raw.get(city_id, 0)) + amount_raw


func governor_dividend_stats(city_id: String, acct_ref: Variant = null) -> Dictionary:
	var acct_tot: int = 0
	if acct_ref is Array and (acct_ref as Array).size() >= 2:
		acct_tot = int(_account_total_dividend_raw.get(_acct_key(acct_ref as Array), 0))
	return {
		"term_dividend_raw": int(_governor_term_dividend_raw.get(city_id, 0)),
		"city_total_dividend_raw": int(_city_total_dividend_raw.get(city_id, 0)),
		"last_day_dividend_raw": int(_city_last_day_dividend_raw.get(city_id, 0)),
		"account_total_dividend_raw": acct_tot,
	}


func policy_cooldown_remaining_days(city_id: String, current_day: int) -> int:
	if bool(_policy_cooldown_exempt.get(city_id, false)):
		return 0
	if not _last_policy_change_day.has(city_id):
		return 0
	var last_day: int = int(_last_policy_change_day[city_id])
	var interval: int = maxi(1, int(_config.get("governor_policy_review_interval_days", 15)))
	return maxi(0, interval - (current_day - last_day))


static func _bf_to_int_frac(bf: Array) -> PackedInt64Array:
	if bf.is_empty() or not BigFrac.is_valid(bf):
		return PackedInt64Array()
	var n: int = BigInt.to_int(bf[0])
	var d: int = BigInt.to_int(bf[1])
	if d <= 0:
		return PackedInt64Array()
	return IntFrac.make(n, d)


func set_governor_port_policy(
	world_ctx: Dictionary,
	actor_acct: Array,
	city_id: String,
	tariff_rate: Variant,
	non_gov_workshop_land_rent_mult: Variant,
	current_day: int
) -> Dictionary:
	if not enabled():
		return {"ok": false, "error": ERR_VALUE}
	var incumbent: Variant = _governors.get(city_id, null)
	if incumbent == null or not _acct_eq(incumbent, actor_acct):
		return {"ok": false, "error": ERR_PERMISSION}
	var tariff_bf: Array = _bf(tariff_rate)
	var ws_mult_bf: Array = _bf(non_gov_workshop_land_rent_mult)
	if tariff_bf.is_empty() or not _bf_in_list(tariff_bf, _config["governor_tariff_options"] as Array):
		return {"ok": false, "error": ERR_VALUE}
	if ws_mult_bf.is_empty() or not _bf_in_list(ws_mult_bf, _config["governor_workshop_land_rent_options"] as Array):
		return {"ok": false, "error": ERR_VALUE}
	var cd_rem: int = policy_cooldown_remaining_days(city_id, current_day)
	if cd_rem > 0:
		return {"ok": false, "error": ERR_VALUE, "cooldown_remaining_days": cd_rem}
	var city_sims: Dictionary = world_ctx["city_sims"]
	if not city_sims.has(city_id):
		return {"ok": false, "error": ERR_KEY}
	var sim: Object = city_sims[city_id]
	var mkt: Object = sim.call("market")
	var tariff_if: PackedInt64Array = _bf_to_int_frac(tariff_bf)
	if tariff_if.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	var t_res: Dictionary = mkt.call("set_trade_tax_rate", tariff_if) as Dictionary
	if not bool(t_res.get("ok", false)):
		return t_res
	var self_mult_bf: Array = _config["governor_self_land_rent_multiplier"] as Array
	var lr_res: Dictionary = sim.call("set_governor_land_rent_policy", actor_acct, self_mult_bf, ws_mult_bf) as Dictionary
	if not bool(lr_res.get("ok", false)):
		return lr_res
	_last_policy_change_day[city_id] = current_day
	_policy_cooldown_exempt[city_id] = false
	return {
		"ok": true,
		"city_id": city_id,
		"actor_account": actor_acct.duplicate(),
		"tariff_rate": tariff_bf,
		"non_gov_workshop_land_rent_mult": ws_mult_bf,
		"governor_self_land_rent_mult": self_mult_bf.duplicate(true),
		"day_index": current_day,
	}


func settle_daily_governor_dividends(world_ctx: Dictionary, day_index: int) -> Array:
	if not enabled():
		return []
	var rate: Array = _config["governor_dividend_rate"] as Array
	var reserve_floor_raw: int = 0
	var div_floor_bf: Variant = _config.get("governor_dividend_treasury_floor", null)
	if div_floor_bf is Array and not (div_floor_bf as Array).is_empty():
		reserve_floor_raw = _money_raw_city_receives(div_floor_bf as Array, _money_scale)
	var led: Ledger = world_ctx["ledger"]
	var city_sims: Dictionary = world_ctx["city_sims"]
	var acc_eng: Variant = world_ctx.get("accounting_engine", null)
	var city_ids: Array = city_sims.keys()
	city_ids.sort()
	var payouts: Array = []
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var tax_today: int = int(_today_city_tax_raw.get(cid, 0))
		var rent_today: int = int(_today_land_rent_raw.get(cid, 0))
		_today_city_tax_raw.erase(cid)
		_today_land_rent_raw.erase(cid)
		_city_last_day_dividend_raw[cid] = 0
		var gov_v: Variant = _governors.get(cid, null)
		if not (gov_v is Array):
			continue
		var gov_arr: Array = gov_v
		var g_type: String = String(gov_arr[ACCT_TYPE_POS])
		if (g_type != "player" and g_type != "trader") or BigFrac.sign_of(rate) <= 0:
			continue
		var today_inflow_raw: int = tax_today + rent_today
		if today_inflow_raw <= 0:
			continue
		var sim: Object = city_sims[cid]
		var tr_ref: Array = sim.call("municipal_treasury_account")
		var tr_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(tr_ref[0])), String(tr_ref[1]))
		var gov_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(g_type), String(gov_arr[ACCT_ENTITY_POS]))
		if tr_idx < 0 or gov_idx < 0:
			continue
		var tr_bal_raw: int = led.balance_of(tr_idx)
		if tr_bal_raw <= reserve_floor_raw:
			continue
		var raw_div: int = _int_mul_bf_floor(today_inflow_raw, rate)
		var payout_raw: int = mini(raw_div, tr_bal_raw - reserve_floor_raw)
		if payout_raw <= 0:
			continue
		var tid: int = led.transfer(
			day_index,
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND,
				tr_idx,
				gov_idx,
				payout_raw,
				Ledger.ExpenseNature.PASSIVE,
				"governor_dividend:%s:d%d" % [cid, day_index]
			)
		)
		if tid < 0:
			continue
		if acc_eng != null:
			acc_eng.call("record_governor_dividend", tr_ref, gov_arr, payout_raw)
		_governor_term_dividend_raw[cid] = int(_governor_term_dividend_raw.get(cid, 0)) + payout_raw
		_city_total_dividend_raw[cid] = int(_city_total_dividend_raw.get(cid, 0)) + payout_raw
		_city_last_day_dividend_raw[cid] = payout_raw
		var gk: String = _acct_key(gov_arr)
		_account_total_dividend_raw[gk] = int(_account_total_dividend_raw.get(gk, 0)) + payout_raw
		payouts.append({
			"day_index": day_index,
			"city_id": cid,
			"governor_account": gov_arr.duplicate(),
			"today_inflow_raw": today_inflow_raw,
			"payout_raw": payout_raw,
		})
	return payouts


func run_governor_review(world_ctx: Dictionary, day_index: int) -> Array:
	if not enabled():
		return []
	var interval: int = int(_config.get("governor_review_interval_days", 180))
	if interval <= 0 or day_index <= 0 or day_index % interval != 0:
		return []
	var city_sims: Dictionary = world_ctx["city_sims"]
	var city_ids: Array = city_sims.keys()
	city_ids.sort()
	var records: Array = []
	var self_mult_bf: Array = _config["governor_self_land_rent_multiplier"] as Array
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		if not _city_to_circle.has(cid):
			continue
		var prev_gov: Variant = _governors.get(cid, null)
		var cands: Array = port_candidates(world_ctx, cid)
		var winner: Variant = null
		var win_score: int = 0
		if not cands.is_empty():
			var top: Dictionary = cands[0]
			winner = (top["account"] as Array).duplicate()
			win_score = int(top["contribution_raw"])
		_governors[cid] = winner
		var sim: Object = city_sims[cid]
		if winner == null:
			var mkt_r: Object = sim.call("market")
			var base_tax_bf: Array = _city_base_tax_rate.get(cid, BigFrac.from_int_frac(mkt_r.get("trade_tax_rate"))) as Array
			var base_tax_if: PackedInt64Array = _bf_to_int_frac(base_tax_bf)
			if not base_tax_if.is_empty():
				mkt_r.call("set_trade_tax_rate", base_tax_if)
			sim.call("set_governor_land_rent_policy", null, BigFrac.one(), BigFrac.one())
			_governor_term_dividend_raw[cid] = 0
			_last_policy_change_day.erase(cid)
			_policy_cooldown_exempt[cid] = false
			_prev_tariff_rate.erase(cid)
			_prev_window_city_tax_raw.erase(cid)
			_laffer_cooldown_windows.erase(cid)
		else:
			var cur_non_gov_mult: Array = _bf(sim.call("non_governor_workshop_land_rent_mult"))
			sim.call("set_governor_land_rent_policy", winner, self_mult_bf, cur_non_gov_mult)
			if not _acct_eq(prev_gov, winner):
				_governor_term_dividend_raw[cid] = 0
				_policy_cooldown_exempt[cid] = true
				_prev_tariff_rate.erase(cid)
				_prev_window_city_tax_raw.erase(cid)
				_laffer_cooldown_windows.erase(cid)
		var rec: Dictionary = {
			"day_index": day_index,
			"city_id": cid,
			"previous_governor": prev_gov,
			"appointed_governor": winner,
			"winning_contribution_raw": win_score,
			"candidate_count": cands.size(),
		}
		records.append(rec)
		_review_history.append(rec)

	var decay: Array = _config["contribution_decay_ratio"] as Array
	var new_contrib: Dictionary = {}
	for k_v in _port_contribution_raw:
		var decayed: int = _int_mul_bf_floor(int(_port_contribution_raw[k_v]), decay)
		if decayed > 0:
			new_contrib[String(k_v)] = decayed
	_port_contribution_raw = new_contrib
	return records


func authorize_governor_port_project(
	world_ctx: Dictionary,
	city_id: String,
	actor_acct: Array,
	project_id: String,
	day_index: int
) -> Dictionary:
	if not enabled():
		return {"ok": false, "error": ERR_VALUE}
	var incumbent: Variant = _governors.get(city_id, null)
	if incumbent == null or not _acct_eq(incumbent, actor_acct):
		return {"ok": false, "error": ERR_PERMISSION}
	if _active_port_projects.has(city_id):
		return {"ok": false, "error": ERR_VALUE}
	var specs: Dictionary = _config["port_projects"] as Dictionary
	if not specs.has(project_id):
		return {"ok": false, "error": ERR_KEY}
	var spec: Dictionary = specs[project_id]
	var city_sims: Dictionary = world_ctx["city_sims"]
	var sim: Object = city_sims[city_id]
	var sb_mgr: Variant = world_ctx.get("shipbuilding_manager", null)
	var lt_mgr: Variant = world_ctx.get("harbor_lighterage_manager", null)

	if spec["required_current_shipyard_tier"] != null:
		if sb_mgr == null:
			return {"ok": false, "error": ERR_VALUE}
		var fac: Dictionary = (sb_mgr as Shipbuilding).facility_of(city_id)
		if String(fac.get("tier", "")) != String(spec["required_current_shipyard_tier"]):
			return {"ok": false, "error": ERR_VALUE}
	if bool(spec["require_deep_harbor"]) or spec["required_current_harbor_depth"] != null:
		if lt_mgr == null:
			return {"ok": false, "error": ERR_VALUE}
		var cur_depth: String = (lt_mgr as HarborLighterage).harbor_depth_of(city_id)
		if bool(spec["require_deep_harbor"]) and cur_depth != HarborLighterage.DEPTH_DEEP:
			return {"ok": false, "error": ERR_VALUE}
		if spec["required_current_harbor_depth"] != null and cur_depth != String(spec["required_current_harbor_depth"]):
			return {"ok": false, "error": ERR_VALUE}
	if spec.get("required_current_wall_stage", null) != null:
		var ws_fn: Callable = world_ctx.get("city_wall_stage_of", Callable()) as Callable
		if ws_fn.is_valid():
			if int(ws_fn.call(city_id)) != int(spec["required_current_wall_stage"]):
				return {"ok": false, "error": ERR_VALUE}
	var min_pop: int = int(spec.get("min_population", 0))
	if min_pop > 0:
		var pops: Dictionary = sim.call("populations") as Dictionary
		var total_pop: int = 0
		for pv in pops.values():
			total_pop += int(pv)
		if total_pop < min_pop:
			return {"ok": false, "error": ERR_VALUE}

	var led: Ledger = world_ctx["ledger"]
	var tr_ref: Array = sim.call("municipal_treasury_account")
	var tr_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(tr_ref[0])), String(tr_ref[1]))
	if tr_idx < 0:
		return {"ok": false, "error": ERR_KEY}
	var fee_raw: int = _money_raw_city_receives(spec["cash_fee"] as Array, _money_scale)
	if led.balance_of(tr_idx) < fee_raw:
		return {"ok": false, "error": ERR_VALUE}

	var tid: int = led.transfer(
		day_index,
		Ledger.make_spec(
			Ledger.MoneyFlowCategory.CONSTRUCTION_COST,
			tr_idx,
			Ledger.MARS_POOL_INDEX,
			fee_raw,
			Ledger.ExpenseNature.PASSIVE,
			"port_project:%s:%s" % [city_id, project_id]
		)
	)
	if tid < 0:
		return {"ok": false, "error": Int128Math.take_error()}

	var acc_eng: Variant = world_ctx.get("accounting_engine", null)
	if acc_eng != null:
		acc_eng.call("record_construction_cash", tr_ref, fee_raw, false)

	_port_project_seq += 1
	var target_id: String = "pp_%s_%s_%d" % [city_id, project_id, _port_project_seq]
	var required_raw: Dictionary = {}
	var delivered_raw: Dictionary = {}
	var order_ids: Dictionary = {}
	var req_mats: Dictionary = spec["required_materials"] as Dictionary
	var mat_keys: Array = req_mats.keys()
	mat_keys.sort()
	var mkt: Object = sim.call("market")
	var pmodel: Object = mkt.get("price_model")
	var book: BuyOrders = sim.call("buy_order_book")
	var p_mult: Array = _config["port_project_buy_order_price_multiplier"] as Array
	var mkt_prem: Array = _config["port_project_buy_order_market_premium_multiplier"] as Array
	var prio_rank: int = int(_config["port_project_buy_order_priority_rank"])

	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		var q_raw: int = _qty_ceil_raw(req_mats[gid_v] as Array, _qty_scale)
		required_raw[gid] = q_raw
		delivered_raw[gid] = 0
		var base_px_if: PackedInt64Array = pmodel.call("base_price_of", gid)
		var max_px_bf: Array = BigFrac.mul(BigFrac.from_int_frac(base_px_if), p_mult)
		var oid: String = "%s_%s" % [target_id, gid]
		order_ids[gid] = oid
		var add_res: Dictionary = book.add_order({
			"order_id": oid,
			"owner_account": tr_ref,
			"purpose": BuyOrders.PURPOSE_CONSTRUCTION,
			"target_id": target_id,
			"good_id": gid,
			"remaining_qty_raw": q_raw,
			"max_unit_price": max_px_bf,
			"priority_rank": prio_rank,
			"created_day": day_index,
			"destination_warehouse_id": null,
			"market_premium_multiplier": mkt_prem,
			"construction_kind": "workshop",
		})
		if add_res.is_empty() or not bool(add_res.get("ok", true)):
			return {"ok": false, "error": String(add_res.get("error", ERR_VALUE))}

	var proj: Dictionary = {
		"project_id": project_id,
		"city_id": city_id,
		"started_day": day_index,
		"build_days_remaining": int(spec["build_days"]),
		"status": STATUS_GATHERING if not required_raw.is_empty() else STATUS_BUILDING,
		"required_raw": required_raw,
		"delivered_raw": delivered_raw,
		"order_ids": order_ids,
		"cash_paid_raw": fee_raw,
		"target_id": target_id,
		"completed_day": null,
	}
	_active_port_projects[city_id] = proj
	return {"ok": true, "project": proj}


func on_construction_delivery(city_id: String, target_id: String, good_id: String, qty_raw: int) -> bool:
	if not _active_port_projects.has(city_id):
		return false
	var proj: Dictionary = _active_port_projects[city_id]
	if String(proj["target_id"]) != target_id:
		return false
	var req_map: Dictionary = proj["required_raw"]
	var del_map: Dictionary = proj["delivered_raw"]
	del_map[good_id] = mini(int(req_map[good_id]), int(del_map.get(good_id, 0)) + qty_raw)
	var all_ready: bool = true
	for g_v in req_map:
		if int(del_map.get(g_v, 0)) < int(req_map[g_v]):
			all_ready = false
			break
	if all_ready and String(proj["status"]) == STATUS_GATHERING:
		proj["status"] = STATUS_BUILDING
	return true


func advance_port_projects_day(world_ctx: Dictionary, day_index: int) -> Array:
	if _active_port_projects.is_empty():
		return []
	var cids: Array = _active_port_projects.keys()
	cids.sort()
	var finished: Array = []
	var sb_mgr: Variant = world_ctx.get("shipbuilding_manager", null)
	var lt_mgr: Variant = world_ctx.get("harbor_lighterage_manager", null)
	var specs: Dictionary = _config["port_projects"] as Dictionary
	for cid_v in cids:
		var cid: String = String(cid_v)
		var proj: Dictionary = _active_port_projects[cid]
		if String(proj["status"]) != STATUS_BUILDING:
			continue
		var rem: int = int(proj["build_days_remaining"]) - 1
		if rem > 0:
			proj["build_days_remaining"] = rem
			continue
		var spec: Dictionary = specs[String(proj["project_id"])]
		if spec["target_shipyard_tier"] != null and sb_mgr != null:
			(sb_mgr as Shipbuilding).upgrade_tier(cid, String(spec["target_shipyard_tier"]))
		if spec["target_harbor_depth"] == HarborLighterage.DEPTH_DEEP and lt_mgr != null:
			(lt_mgr as HarborLighterage).upgrade_harbor_to_deep(cid)
		if spec.get("target_wall_stage", null) != null:
			var up_ws_fn: Callable = world_ctx.get("upgrade_city_wall_stage", Callable()) as Callable
			if up_ws_fn.is_valid():
				up_ws_fn.call(cid, int(spec["target_wall_stage"]))
		proj["build_days_remaining"] = 0
		proj["status"] = STATUS_COMPLETED
		proj["completed_day"] = day_index
		_active_port_projects.erase(cid)
		if not _completed_port_projects.has(cid):
			_completed_port_projects[cid] = []
		(_completed_port_projects[cid] as Array).append(proj)
		finished.append(proj)
	return finished


func run_ai_governor_upgrades(world_ctx: Dictionary, day_index: int) -> Array:
	if not enabled():
		return []
	var started: Array = []
	var safety_mult: Array = _config["ai_governor_upgrade_safety_mult"] as Array
	var sb_mgr: Variant = world_ctx.get("shipbuilding_manager", null)
	var lt_mgr: Variant = world_ctx.get("harbor_lighterage_manager", null)
	var ws_fn: Callable = world_ctx.get("city_wall_stage_of", Callable()) as Callable
	var led: Ledger = world_ctx["ledger"]
	var city_sims: Dictionary = world_ctx["city_sims"]
	var specs: Dictionary = _config["port_projects"] as Dictionary
	var city_ids: Array = city_sims.keys()
	city_ids.sort()
	var priority_order: Array = ["harbor_dredge", "shipyard_to_medium", "shipyard_to_large", "wall_to_inner", "wall_to_outer"]

	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var gov: Variant = _governors.get(cid, null)
		if not (gov is Array):
			continue
		var gov_arr: Array = gov
		if String(gov_arr[ACCT_TYPE_POS]) != "trader":
			continue
		if _active_port_projects.has(cid):
			continue
		var sim: Object = city_sims[cid]
		var tr_ref: Array = sim.call("municipal_treasury_account")
		var tr_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(tr_ref[0])), String(tr_ref[1]))
		if tr_idx < 0:
			continue
		var treasury_raw: int = led.balance_of(tr_idx)
		var pops: Dictionary = sim.call("populations") as Dictionary
		var total_pop: int = 0
		for pv in pops.values():
			total_pop += int(pv)
		var cur_tier: String = String((sb_mgr as Shipbuilding).facility_of(cid).get("tier", "")) if sb_mgr != null else ""
		var cur_depth: String = (lt_mgr as HarborLighterage).harbor_depth_of(cid) if lt_mgr != null else ""
		var cur_ws: int = int(ws_fn.call(cid)) if ws_fn.is_valid() else -1
		var cand_pid: String = ""
		for pid_v in priority_order:
			var pid: String = String(pid_v)
			if not specs.has(pid):
				continue
			var sc: Dictionary = specs[pid]
			if sc.get("required_current_shipyard_tier", null) != null and cur_tier != String(sc["required_current_shipyard_tier"]):
				continue
			if bool(sc.get("require_deep_harbor", false)) and cur_depth != HarborLighterage.DEPTH_DEEP:
				continue
			if sc.get("required_current_harbor_depth", null) != null and cur_depth != String(sc["required_current_harbor_depth"]):
				continue
			if sc.get("required_current_wall_stage", null) != null and (cur_ws < 0 or cur_ws != int(sc["required_current_wall_stage"])):
				continue
			var mp: int = int(sc.get("min_population", 0))
			if mp > 0 and total_pop < mp:
				continue
			cand_pid = pid
			break
		if cand_pid == "":
			continue
		var spec: Dictionary = specs[cand_pid]
		var fee_raw: int = _money_raw_city_receives(spec["cash_fee"] as Array, _money_scale)
		var req_bal_raw: int = _int_mul_bf_floor(fee_raw, safety_mult)
		if treasury_raw >= req_bal_raw:
			var res: Dictionary = authorize_governor_port_project(world_ctx, cid, gov_arr, cand_pid, day_index)
			if bool(res.get("ok", false)):
				started.append(res["project"])
	return started


func _is_policy_reelection_safe(
	gov_contrib_raw: int,
	gov_vel: Array,
	d_rem: int,
	rivals: Array,
	contrib_by_acct: Dictionary,
	vel_by_acct: Dictionary,
	base_lr: Dictionary,
	cur_ws_mult: Array,
	cur_tau: Array,
	cand_ws_mult: Array,
	cand_tau: Array,
	w_lr: Array
) -> bool:
	var d_rem_bf: Array = BigFrac.from_int(d_rem)
	var gov_proj: Array = BigFrac.add(BigFrac.from_int(gov_contrib_raw), BigFrac.mul(gov_vel, d_rem_bf))
	var b_zero: Array = BigFrac.zero()
	var cur_tau_pos: bool = BigFrac.sign_of(cur_tau) > 0
	for r_v in rivals:
		var r_arr: Array = r_v
		var rk: String = _acct_key(r_arr)
		var r_contrib: Array = BigFrac.from_int(int(contrib_by_acct.get(rk, 0)))
		var r_vel: Array = vel_by_acct.get(rk, b_zero) as Array
		var br_entry: Dictionary = base_lr.get(rk, {}) as Dictionary
		var ws_b: Array = BigFrac.from_int(int(br_entry.get("ws_base_raw", 0)))
		var h_b: Array = BigFrac.from_int(int(br_entry.get("housing_base_raw", 0)))
		var ws_lr_cur: Array = BigFrac.mul(BigFrac.mul(ws_b, cur_ws_mult), w_lr)
		var h_lr_cur: Array = BigFrac.mul(h_b, w_lr)
		var non_lr_cur: Array = BigFrac.sub(BigFrac.sub(r_vel, ws_lr_cur), h_lr_cur)
		if BigFrac.sign_of(non_lr_cur) < 0:
			non_lr_cur = b_zero
		var ws_lr_new: Array = BigFrac.mul(BigFrac.mul(ws_b, cand_ws_mult), w_lr)
		var non_lr_new: Array = BigFrac.div(BigFrac.mul(non_lr_cur, cand_tau), cur_tau) if cur_tau_pos else non_lr_cur
		var r_vel_new: Array = BigFrac.add(BigFrac.add(h_lr_cur, ws_lr_new), non_lr_new)
		var r_proj: Array = BigFrac.add(r_contrib, BigFrac.mul(r_vel_new, d_rem_bf))
		if BigFrac.cmp(gov_proj, r_proj) <= 0:
			return false
	return true


func _clear_window_contrib_for_city(city_id: String) -> void:
	var suffix: String = KEY_SEP + city_id
	var to_del: Array = []
	for k_v in _window_contrib_delta_raw:
		var ks: String = String(k_v)
		if ks.ends_with(suffix):
			to_del.append(ks)
	for kd in to_del:
		_window_contrib_delta_raw.erase(kd)


static func _resolve_politics_policy(world_ctx: Dictionary, politics_profile_override: Variant = null) -> Dictionary:
	var src: Variant = politics_profile_override
	if src == null:
		src = world_ctx.get("politics_profile", null)
	if src == null:
		var dir_v: Variant = world_ctx.get("rival_tycoon_director", null)
		if dir_v != null and (dir_v as Object).has_method("resolved_politics_profile"):
			src = (dir_v as Object).call("resolved_politics_profile")
	if src == null:
		var w_v: Variant = world_ctx.get("world", null)
		if w_v != null and (w_v as Object).has_method("rival_tycoon_director"):
			var dir2: Variant = (w_v as Object).call("rival_tycoon_director")
			if dir2 != null and (dir2 as Object).has_method("resolved_politics_profile"):
				src = (dir2 as Object).call("resolved_politics_profile")
	if not (src is Dictionary):
		return {
			"allow_tariff_hike": true,
			"max_ws_lr_mult_bf": [],
			"max_ws_lr_mult_str": "",
			"anti_rival_defense_enabled": true,
		}
	var sd: Dictionary = src as Dictionary
	var allow_hike: bool = bool(sd.get("ai_governor_allow_tariff_hike", true))
	var anti_rival: bool = bool(sd.get("ai_governor_anti_rival_defense_enabled", true))
	var raw_cap_v: Variant = sd.get("ai_governor_max_workshop_land_rent_mult", "")
	var cap_str: String = ""
	var cap_bf: Array = []
	if raw_cap_v is Array and BigFrac.is_valid(raw_cap_v as Array):
		cap_bf = raw_cap_v as Array
		var tp: Array = BigFrac.to_text_pair(cap_bf)
		cap_str = "%s/%s" % [String(tp[0]), String(tp[1])]
	elif raw_cap_v != null:
		cap_str = String(raw_cap_v).strip_edges()
		if not cap_str.is_empty():
			cap_bf = _bf(cap_str)
	return {
		"allow_tariff_hike": allow_hike,
		"max_ws_lr_mult_bf": cap_bf,
		"max_ws_lr_mult_str": cap_str,
		"anti_rival_defense_enabled": anti_rival,
	}


func run_ai_governor_policy_review(world_ctx: Dictionary, day_index: int, politics_profile_override: Variant = null) -> Array:
	if not enabled():
		return []
	var pol_policy: Dictionary = _resolve_politics_policy(world_ctx, politics_profile_override)
	var allow_tariff_hike: bool = bool(pol_policy["allow_tariff_hike"])
	var max_ws_lr_mult_bf: Array = pol_policy["max_ws_lr_mult_bf"] as Array
	var max_ws_lr_mult_str: String = String(pol_policy["max_ws_lr_mult_str"])
	var anti_rival_defense: bool = bool(pol_policy["anti_rival_defense_enabled"])

	var pol_interval: int = maxi(1, int(_config.get("governor_policy_review_interval_days", 15)))
	var rev_interval: int = maxi(1, int(_config.get("governor_review_interval_days", 180)))
	var rem_mod: int = day_index % rev_interval
	var d_rem: int = rev_interval if rem_mod == 0 else (rev_interval - rem_mod)
	var tariff_opts: Array = _config["governor_tariff_options"] as Array
	var base_ws_lr_opts: Array = _config["governor_workshop_land_rent_options"] as Array
	var ws_lr_opts: Array = base_ws_lr_opts
	if not max_ws_lr_mult_bf.is_empty():
		var filtered_ws: Array = []
		for m_v in base_ws_lr_opts:
			if BigFrac.cmp(m_v as Array, max_ws_lr_mult_bf) <= 0:
				filtered_ws.append(m_v)
		ws_lr_opts = filtered_ws if not filtered_ws.is_empty() else [base_ws_lr_opts[0]]
	var cw_map: Dictionary = _config["contribution_weights"] as Dictionary
	var w_lr: Array = cw_map.get("land_rent", BigFrac.one()) as Array
	var div_rate: Array = _config["governor_dividend_rate"] as Array
	var self_lr_m: Array = _config["governor_self_land_rent_multiplier"] as Array
	var b_zero: Array = BigFrac.zero()

	var city_sims: Dictionary = world_ctx["city_sims"]
	var city_ids: Array = city_sims.keys()
	city_ids.sort()
	var decisions: Array = []

	for cid_v in city_ids:
		var cid: String = String(cid_v)
		if not _city_to_circle.has(cid):
			continue
		_window_days_elapsed[cid] = int(_window_days_elapsed.get(cid, 0)) + 1
		var gov_v: Variant = _governors.get(cid, null)
		if not (gov_v is Array):
			continue
		var gov_arr: Array = gov_v
		if String(gov_arr[ACCT_TYPE_POS]) != "trader":
			continue
		var is_new_exempt: bool = bool(_policy_cooldown_exempt.get(cid, false))
		var is_due: bool = is_new_exempt or (day_index > 0 and day_index % pol_interval == 0)
		if not is_due:
			continue
		if policy_cooldown_remaining_days(cid, day_index) > 0:
			continue

		var sim: Object = city_sims[cid]
		var mkt: Object = sim.call("market")
		var cur_tau: Array = BigFrac.from_int_frac(mkt.get("trade_tax_rate") as PackedInt64Array)
		var cur_ws_mult: Array = _bf(sim.call("non_governor_workshop_land_rent_mult"))
		var cur_window_tax: int = int(_window_city_tax_raw.get(cid, 0))
		var has_prev_tax: bool = _prev_window_city_tax_raw.has(cid)
		var prev_window_tax: int = int(_prev_window_city_tax_raw.get(cid, 0))
		var has_prev_tau: bool = _prev_tariff_rate.has(cid)
		var prev_tariff: Array = (_bf(_prev_tariff_rate[cid]) if has_prev_tau else [])
		var win_days: int = int(_window_days_elapsed.get(cid, 0))

		var base_lr: Dictionary = sim.call("merchant_base_land_rent_breakdown") as Dictionary
		var gov_key: String = _acct_key(gov_arr)
		var rivals_map: Dictionary = {}
		for cand_v in port_candidates(world_ctx, cid):
			var c_acct: Array = (cand_v as Dictionary)["account"] as Array
			var ck: String = _acct_key(c_acct)
			if ck != gov_key:
				rivals_map[ck] = c_acct.duplicate()
		var wh_reg: Object = sim.call("warehouse_registry") as Object
		if wh_reg != null:
			for wh_v in (wh_reg.call("list_warehouses") as Array):
				var wh: Object = wh_v
				var ot: int = int(wh.get("owner_type"))
				var at_str: String = ""
				if ot == Warehouse.OwnerType.PLAYER:
					at_str = "player"
				elif ot == Warehouse.OwnerType.TRADER:
					at_str = "trader"
				else:
					continue
				var w_acct: Array = [at_str, String(wh.get("owner_id"))]
				var wk: String = _acct_key(w_acct)
				if wk != gov_key:
					rivals_map[wk] = w_acct
		var rival_keys: Array = rivals_map.keys()
		rival_keys.sort()
		var rivals: Array = []
		for rk_v in rival_keys:
			rivals.append(rivals_map[rk_v])

		var contrib_by_acct: Dictionary = {gov_key: int(_port_contribution_raw.get(_pair_key(gov_arr, cid), 0))}
		for r_v in rivals:
			var r_a: Array = r_v
			contrib_by_acct[_acct_key(r_a)] = int(_port_contribution_raw.get(_pair_key(r_a, cid), 0))

		var has_win_delta: bool = false
		var win_suffix: String = KEY_SEP + cid
		for wdk_v in _window_contrib_delta_raw:
			if String(wdk_v).ends_with(win_suffix) and int(_window_contrib_delta_raw[wdk_v]) > 0:
				has_win_delta = true
				break

		var vel_by_acct: Dictionary = {}
		var all_accts: Array = [gov_arr]
		for r_v2 in rivals:
			all_accts.append(r_v2)
		for a_v in all_accts:
			var a_arr: Array = a_v
			var ak: String = _acct_key(a_arr)
			if has_win_delta and win_days > 0:
				var d_raw: int = int(_window_contrib_delta_raw.get(_pair_key(a_arr, cid), 0))
				vel_by_acct[ak] = BigFrac.make_ints(d_raw, win_days)
			else:
				var br_e: Dictionary = base_lr.get(ak, {}) as Dictionary
				var ws_b: Array = BigFrac.from_int(int(br_e.get("ws_base_raw", 0)))
				var h_b: Array = BigFrac.from_int(int(br_e.get("housing_base_raw", 0)))
				if ak == gov_key:
					vel_by_acct[ak] = BigFrac.mul(BigFrac.mul(BigFrac.add(ws_b, h_b), self_lr_m), w_lr)
				else:
					vel_by_acct[ak] = BigFrac.mul(BigFrac.add(BigFrac.mul(ws_b, cur_ws_mult), h_b), w_lr)

		# 第 2 關 — 民生與缺糧救市關
		var sim_cfg: Dictionary = sim.call("config") as Dictionary
		var sat_cfg: Dictionary = sim_cfg.get("satisfaction_config", sim_cfg.get("population_flow_config", {})) as Dictionary
		var mig_thr: Array = _bf(sat_cfg.get("migration_threshold", "50"))
		var sats: Dictionary = sim.call("satisfactions") as Dictionary
		var poor_sat: Array = mig_thr
		if sats.has(3):
			poor_sat = _bf(sats[3])
		elif sats.has("poor"):
			poor_sat = _bf(sats["poor"])
		var force_min_tariff: bool = BigFrac.cmp(poor_sat, mig_thr) < 0
		if not force_min_tariff:
			var pmodel: Object = mkt.get("price_model")
			for sg in ["rice", "salt"]:
				var has_g: bool = false
				if pmodel != null:
					var profs: Variant = pmodel.get("_profiles")
					if profs is Dictionary:
						has_g = (profs as Dictionary).has(sg)
				if has_g:
					var band: int = int(mkt.call("current_band", sg))
					if band == Pricing.BAND_0_CRITICAL or band == Pricing.BAND_1_SHORTAGE:
						force_min_tariff = true
						break
		var allowed_tariffs: Array = tariff_opts
		if force_min_tariff:
			allowed_tariffs = [tariff_opts[0]]
		elif not allow_tariff_hike:
			var no_hike_opts: Array = []
			for t_nh in tariff_opts:
				if BigFrac.cmp(t_nh as Array, cur_tau) <= 0:
					no_hike_opts.append(t_nh)
			allowed_tariffs = no_hike_opts if not no_hike_opts.is_empty() else [tariff_opts[0]]

		# 第 3 關 (A) — 外商工坊地租「養・套・殺」（受政商風氣約束）
		var lr_others_base: int = 0
		for b_ak_v in base_lr:
			if String(b_ak_v) != gov_key:
				lr_others_base += int((base_lr[b_ak_v] as Dictionary).get("ws_base_raw", 0))
		var gov_contrib_raw: int = int(contrib_by_acct[gov_key])
		var gov_vel: Array = vel_by_acct[gov_key] as Array

		var chosen_ws_mult: Array = ws_lr_opts[0] as Array
		if lr_others_base > 0:
			if not anti_rival_defense:
				var one_bf: Array = BigFrac.one()
				var non_punitive: Array = []
				for np_v in ws_lr_opts:
					if BigFrac.cmp(np_v as Array, one_bf) <= 0:
						non_punitive.append(np_v)
				chosen_ws_mult = (non_punitive[non_punitive.size() - 1] as Array) if not non_punitive.is_empty() else (ws_lr_opts[0] as Array)
			else:
				var safe_ws_opts: Array = []
				for cand_m_v in ws_lr_opts:
					var cand_m: Array = cand_m_v as Array
					var any_ok: bool = false
					for cand_t_v in allowed_tariffs:
						if _is_policy_reelection_safe(gov_contrib_raw, gov_vel, d_rem, rivals, contrib_by_acct, vel_by_acct, base_lr, cur_ws_mult, cur_tau, cand_m, cand_t_v as Array, w_lr):
							any_ok = true
							break
					if any_ok:
						safe_ws_opts.append(cand_m)
				if not safe_ws_opts.is_empty():
					var best_m: Array = safe_ws_opts[0] as Array
					var best_rev: Array = BigFrac.mul(BigFrac.mul(div_rate, best_m), BigFrac.from_int(lr_others_base))
					for si in range(1, safe_ws_opts.size()):
						var sm: Array = safe_ws_opts[si] as Array
						var srev: Array = BigFrac.mul(BigFrac.mul(div_rate, sm), BigFrac.from_int(lr_others_base))
						var cmp_r: int = BigFrac.cmp(srev, best_rev)
						if cmp_r > 0 or (cmp_r == 0 and BigFrac.cmp(sm, best_m) < 0):
							best_m = sm
							best_rev = srev
					chosen_ws_mult = best_m

		# 第 3 關 (B) — 外商關稅「實績拉弗曲線自適應校準」（受允許加稅與反對手防禦約束）
		var laffer_rollback: bool = false
		var chosen_tau: Array = allowed_tariffs[0] as Array
		if force_min_tariff:
			chosen_tau = tariff_opts[0] as Array
		elif (not is_new_exempt) and has_prev_tau and BigFrac.cmp(cur_tau, prev_tariff) > 0 and has_prev_tax and cur_window_tax < prev_window_tax:
			var lower_opts: Array = []
			for t_v in tariff_opts:
				var t_bf: Array = t_v as Array
				if BigFrac.cmp(t_bf, cur_tau) < 0:
					lower_opts.append(t_bf)
			chosen_tau = (lower_opts[lower_opts.size() - 1] as Array) if not lower_opts.is_empty() else (tariff_opts[0] as Array)
			_laffer_cooldown_windows[cid] = 1
			laffer_rollback = true
		elif int(_laffer_cooldown_windows.get(cid, 0)) > 0:
			_laffer_cooldown_windows[cid] = int(_laffer_cooldown_windows[cid]) - 1
			var le_opts: Array = []
			for t_v2 in allowed_tariffs:
				var t_bf2: Array = t_v2 as Array
				if BigFrac.cmp(t_bf2, cur_tau) <= 0:
					le_opts.append(t_bf2)
			var target_tau: Array = (le_opts[le_opts.size() - 1] as Array) if not le_opts.is_empty() else (allowed_tariffs[0] as Array)
			if not anti_rival_defense:
				chosen_tau = target_tau
			else:
				chosen_tau = allowed_tariffs[0] as Array
				for ri in range(le_opts.size() - 1, -1, -1):
					var ct: Array = le_opts[ri] as Array
					if BigFrac.cmp(ct, target_tau) <= 0 and _is_policy_reelection_safe(gov_contrib_raw, gov_vel, d_rem, rivals, contrib_by_acct, vel_by_acct, base_lr, cur_ws_mult, cur_tau, chosen_ws_mult, ct, w_lr):
						chosen_tau = ct
						break
		else:
			var has_non_gov_activity: bool = (cur_window_tax > 0) or (lr_others_base > 0) or (not rivals.is_empty())
			var safe_tariffs: Array = []
			if not anti_rival_defense:
				safe_tariffs = allowed_tariffs.duplicate()
			else:
				for t_v3 in allowed_tariffs:
					var t_bf3: Array = t_v3 as Array
					if _is_policy_reelection_safe(gov_contrib_raw, gov_vel, d_rem, rivals, contrib_by_acct, vel_by_acct, base_lr, cur_ws_mult, cur_tau, chosen_ws_mult, t_bf3, w_lr):
						safe_tariffs.append(t_bf3)
			if safe_tariffs.is_empty():
				chosen_tau = allowed_tariffs[0] as Array
			elif has_non_gov_activity:
				var higher_safe: Array = []
				var le_safe: Array = []
				var cur_in_safe: bool = false
				for st_v in safe_tariffs:
					var st_bf: Array = st_v as Array
					var c: int = BigFrac.cmp(st_bf, cur_tau)
					if c > 0:
						higher_safe.append(st_bf)
					elif c == 0:
						cur_in_safe = true
						le_safe.append(st_bf)
					else:
						le_safe.append(st_bf)
				if (not higher_safe.is_empty()) and allow_tariff_hike:
					chosen_tau = higher_safe[0] as Array
				elif cur_in_safe:
					chosen_tau = cur_tau
				elif not le_safe.is_empty():
					chosen_tau = le_safe[le_safe.size() - 1] as Array
				else:
					chosen_tau = safe_tariffs[0] as Array
			else:
				if _bf_in_list(cur_tau, allowed_tariffs):
					chosen_tau = cur_tau
				else:
					chosen_tau = allowed_tariffs[int(allowed_tariffs.size() / 2)] as Array

		set_governor_port_policy(world_ctx, gov_arr, cid, chosen_tau, chosen_ws_mult, day_index)
		if is_new_exempt:
			_prev_tariff_rate.erase(cid)
			_prev_window_city_tax_raw.erase(cid)
		else:
			_prev_tariff_rate[cid] = cur_tau.duplicate(true)
			_prev_window_city_tax_raw[cid] = cur_window_tax
		_window_city_tax_raw[cid] = 0
		_window_days_elapsed[cid] = 0
		_clear_window_contrib_for_city(cid)

		var drec: Dictionary = {
			"day_index": day_index,
			"city_id": cid,
			"governor_account": gov_arr.duplicate(),
			"tariff_rate": chosen_tau.duplicate(true),
			"non_gov_workshop_land_rent_mult": chosen_ws_mult.duplicate(true),
			"force_min_tariff": force_min_tariff,
			"laffer_rollback": laffer_rollback,
			"lr_others_base_raw": lr_others_base,
			"cur_window_tax_raw": cur_window_tax,
			"prev_window_tax_raw": (prev_window_tax if has_prev_tax else null),
			"politics_allow_tariff_hike": allow_tariff_hike,
			"politics_max_workshop_land_rent_mult": max_ws_lr_mult_str,
			"politics_anti_rival_defense_enabled": anti_rival_defense,
		}
		decisions.append(drec)
		_ai_policy_history.append(drec)

	return decisions


func ai_policy_history() -> Array:
	return _ai_policy_history.duplicate(true)


func export_save_state() -> Dictionary:
	return {
		"enabled": enabled(),
		"circle_standing_raw": _circle_standing_raw.duplicate(true),
		"port_contribution_raw": _port_contribution_raw.duplicate(true),
		"governors": _governors.duplicate(true),
		"review_history": _review_history.duplicate(true),
		"active_port_projects": _active_port_projects.duplicate(true),
		"completed_port_projects": _completed_port_projects.duplicate(true),
		"port_project_seq": _port_project_seq,
		"today_city_tax_raw": _today_city_tax_raw.duplicate(true),
		"today_land_rent_raw": _today_land_rent_raw.duplicate(true),
		"governor_term_dividend_raw": _governor_term_dividend_raw.duplicate(true),
		"city_total_dividend_raw": _city_total_dividend_raw.duplicate(true),
		"city_last_day_dividend_raw": _city_last_day_dividend_raw.duplicate(true),
		"account_total_dividend_raw": _account_total_dividend_raw.duplicate(true),
		"last_policy_change_day": _last_policy_change_day.duplicate(true),
		"policy_cooldown_exempt": _policy_cooldown_exempt.duplicate(true),
		"window_city_tax_raw": _window_city_tax_raw.duplicate(true),
		"prev_window_city_tax_raw": _prev_window_city_tax_raw.duplicate(true),
		"prev_tariff_rate": _prev_tariff_rate.duplicate(true),
		"laffer_cooldown_windows": _laffer_cooldown_windows.duplicate(true),
		"window_days_elapsed": _window_days_elapsed.duplicate(true),
		"window_contrib_delta_raw": _window_contrib_delta_raw.duplicate(true),
		"ai_policy_history": _ai_policy_history.duplicate(true),
	}


func restore_save_state(st: Variant) -> Dictionary:
	if st == null:
		return {"ok": true}
	if not (st is Dictionary):
		return {"ok": false, "error": ERR_VALUE}
	var d: Dictionary = st
	if d.has("enabled"):
		_config["enabled"] = bool(d["enabled"])
	_circle_standing_raw = (d.get("circle_standing_raw", {}) as Dictionary).duplicate(true)
	_port_contribution_raw = (d.get("port_contribution_raw", {}) as Dictionary).duplicate(true)
	_governors = (d.get("governors", {}) as Dictionary).duplicate(true)
	_review_history = (d.get("review_history", []) as Array).duplicate(true)
	_active_port_projects = (d.get("active_port_projects", {}) as Dictionary).duplicate(true)
	_completed_port_projects = (d.get("completed_port_projects", {}) as Dictionary).duplicate(true)
	_port_project_seq = int(d.get("port_project_seq", 0))
	_today_city_tax_raw = (d.get("today_city_tax_raw", {}) as Dictionary).duplicate(true)
	_today_land_rent_raw = (d.get("today_land_rent_raw", {}) as Dictionary).duplicate(true)
	_governor_term_dividend_raw = (d.get("governor_term_dividend_raw", {}) as Dictionary).duplicate(true)
	_city_total_dividend_raw = (d.get("city_total_dividend_raw", {}) as Dictionary).duplicate(true)
	_city_last_day_dividend_raw = (d.get("city_last_day_dividend_raw", {}) as Dictionary).duplicate(true)
	_account_total_dividend_raw = (d.get("account_total_dividend_raw", {}) as Dictionary).duplicate(true)
	_last_policy_change_day = (d.get("last_policy_change_day", {}) as Dictionary).duplicate(true)
	_policy_cooldown_exempt = (d.get("policy_cooldown_exempt", {}) as Dictionary).duplicate(true)
	_window_city_tax_raw = (d.get("window_city_tax_raw", {}) as Dictionary).duplicate(true)
	_prev_window_city_tax_raw = (d.get("prev_window_city_tax_raw", {}) as Dictionary).duplicate(true)
	_prev_tariff_rate = (d.get("prev_tariff_rate", {}) as Dictionary).duplicate(true)
	_laffer_cooldown_windows = (d.get("laffer_cooldown_windows", {}) as Dictionary).duplicate(true)
	_window_days_elapsed = (d.get("window_days_elapsed", {}) as Dictionary).duplicate(true)
	_window_contrib_delta_raw = (d.get("window_contrib_delta_raw", {}) as Dictionary).duplicate(true)
	_ai_policy_history = (d.get("ai_policy_history", []) as Array).duplicate(true)
	return {"ok": true}
