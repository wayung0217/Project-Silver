extends RefCounted
## 世界資料靜態防呆驗證器（1:1 移植 Python src/silver_sim/world_data.py L3047–L4495）。
##
## 職責：
##  - 檢查 `economy_v15.md` §2 與 §11.C 全部靜態紅線：配方 DAG 無循環、開局不雞生蛋、
##    B2 地板價防刷錢不等式、加工基準正毛利、船型與造船工期／火炮／戰艦／海盜船、
##    海圖強連通、啟用貨全覆蓋、城市人口床位就業與 22 商／66 船隊配置。
##  - 無循環 preload：單向依賴 world_data_loader.gd 與基礎模組；100% 零 float。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Construction = preload("res://core/economy/construction.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")

const ERR_VALIDATION: String = "WorldDataValidationError"
const SEVERITY_ERROR: String = "error"

## 靜態防呆錯誤代碼常數（用途：跨語言對齊攔截類別與嚴重度；單位：代碼字串；來源：world_data.py §11.C 規格已定）。
const CODE_RULE_INVALID: String = "RULE_INVALID"
const CODE_GOOD_INVALID: String = "GOOD_INVALID"
const CODE_GOOD_NO_RECIPE: String = "GOOD_NO_RECIPE"
const CODE_RECIPE_INVALID: String = "RECIPE_INVALID"
const CODE_RECIPE_INACTIVE_INPUT: String = "RECIPE_INACTIVE_INPUT"
const CODE_RECIPE_CYCLE: String = "RECIPE_CYCLE"
const CODE_B2_FLOOR_VIOLATION: String = "B2_FLOOR_VIOLATION"
const CODE_MIN_COST_EXCEEDS_BASE: String = "MIN_COST_EXCEEDS_BASE"
const CODE_PROCESSING_MARGIN_LOW: String = "PROCESSING_MARGIN_LOW"
const CODE_CONSUMPTION_INVALID: String = "CONSUMPTION_INVALID"
const CODE_CHICKEN_AND_EGG: String = "CHICKEN_AND_EGG"
const CODE_CONSUMPTION_LADDER_BROKEN: String = "CONSUMPTION_LADDER_BROKEN"
const CODE_SHIP_INVALID: String = "SHIP_INVALID"
const CODE_SHIP_PIRATE_BUILDABLE: String = "SHIP_PIRATE_BUILDABLE"
const CODE_SHIP_BUILD_DAYS_INVALID: String = "SHIP_BUILD_DAYS_INVALID"
const CODE_SHIP_CANNON_MISMATCH: String = "SHIP_CANNON_MISMATCH"
const CODE_SHIP_WARSHIP_NO_COMBAT: String = "SHIP_WARSHIP_NO_COMBAT"
const CODE_MAP_INVALID: String = "MAP_INVALID"
const CODE_SEA_CHART_DISCONNECTED: String = "SEA_CHART_DISCONNECTED"
const CODE_CITY_INVALID: String = "CITY_INVALID"
const CODE_CITY_OVERPOPULATION: String = "CITY_OVERPOPULATION"
const CODE_CITY_OVEREMPLOYMENT: String = "CITY_OVEREMPLOYMENT"
const CODE_ACTIVE_GOOD_UNPRODUCED: String = "ACTIVE_GOOD_UNPRODUCED"
const CODE_TRADER_INVALID: String = "TRADER_INVALID"
const CODE_TRADER_NON_MERCHANT_SHIP: String = "TRADER_NON_MERCHANT_SHIP"
const CODE_SHIPBUILDING_INVALID: String = "SHIPBUILDING_INVALID"
const CODE_SHIPBUILDING_WARSHIP_UNSUPPORTED: String = "SHIPBUILDING_WARSHIP_UNSUPPORTED"

## 階層優先序與計數門檻常數（用途：不雞生蛋與階梯檢核；單位：級；來源：world_data.py L92-108 規格已定）。
const TIER_TO_WORKER_CLASS: Dictionary = {
	1: Settlement.ResidentClass.POOR,
	2: Settlement.ResidentClass.MIDDLE,
	3: Settlement.ResidentClass.ELITE,
}
const CLASS_RANK: Dictionary = {
	Settlement.ResidentClass.POOR: 0,
	Settlement.ResidentClass.MIDDLE: 1,
	Settlement.ResidentClass.ELITE: 2,
	Settlement.ResidentClass.RICH: 3,
}
const MIN_TRIANGLE_LEGS: int = 1
const MAX_TRIANGLE_LEGS: int = 3
const MIN_POSITIVE_INT: int = 1
const MIN_NON_NEG_INT: int = 0

const BF_NUM: int = 0
const BF_DEN: int = 1
const KEY_SEP: String = "\u001f"


# ================================================================ 格式化與數學小工具

static func _fmt_bf(bf: Array) -> String:
	var one_bi: PackedInt64Array = BigInt.from_int(1)
	if BigInt.eq(bf[BF_DEN], one_bi):
		return BigInt.to_text(bf[BF_NUM])
	return "%s/%s" % [BigInt.to_text(bf[BF_NUM]), BigInt.to_text(bf[BF_DEN])]


static func _fmt_repr(s: String) -> String:
	return "'%s'" % s


static func _fmt_str_list(arr: Array) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for v in arr:
		parts.append(_fmt_repr(String(v)))
	return "[%s]" % ", ".join(parts)


static func _push_issue(issues: Array, code: String, message: String) -> void:
	issues.append({
		"code": code,
		"severity": SEVERITY_ERROR,
		"message": message,
	})


static func _sorted_keys(d: Dictionary) -> Array:
	var ks: Array = d.keys()
	ks.sort()
	return ks


# ================================================================ 配方拓樸排序與理論成本

## 依原料依賴對配方進行 Kahn 拓樸排序，回傳 {ordered_recipes, cyclic_goods}。
static func recipe_topo_sort(recipes: Array, goods_map: Dictionary) -> Dictionary:
	var in_degree: Dictionary = {}
	var dependents: Dictionary = {}
	var recipes_by_out: Dictionary = {}
	for gid_v in goods_map:
		var gid: String = String(gid_v)
		in_degree[gid] = 0
		dependents[gid] = []
		recipes_by_out[gid] = []

	for r_v in recipes:
		var r: Dictionary = r_v
		var out_gid: String = String(r["output_good_id"])
		if not goods_map.has(out_gid):
			continue
		(recipes_by_out[out_gid] as Array).append(r)

	var edge_seen: Dictionary = {}
	for r_v in recipes:
		var r: Dictionary = r_v
		var out_gid: String = String(r["output_good_id"])
		if not goods_map.has(out_gid):
			continue
		var inputs: Dictionary = r["inputs_per_worker_per_day"]
		for inp_v in inputs:
			var inp_gid: String = String(inp_v)
			if not goods_map.has(inp_gid):
				continue
			var ekey: String = "%s%s%s" % [inp_gid, KEY_SEP, out_gid]
			if not edge_seen.has(ekey):
				edge_seen[ekey] = true
				(dependents[inp_gid] as Array).append(out_gid)
				in_degree[out_gid] = int(in_degree[out_gid]) + 1

	var queue: Array = []
	for gid_v in _sorted_keys(in_degree):
		var gid: String = String(gid_v)
		if int(in_degree[gid]) == 0:
			queue.append(gid)

	var ordered_goods: Array = []
	while not queue.is_empty():
		var cur: String = String(queue.pop_front())
		ordered_goods.append(cur)
		var nexts: Array = (dependents[cur] as Array).duplicate()
		nexts.sort()
		for nxt_v in nexts:
			var nxt: String = String(nxt_v)
			in_degree[nxt] = int(in_degree[nxt]) - 1
			if int(in_degree[nxt]) == 0:
				queue.append(nxt)

	var cyclic_goods: Array = []
	for gid_v in _sorted_keys(in_degree):
		var gid: String = String(gid_v)
		if int(in_degree[gid]) > 0:
			cyclic_goods.append(gid)

	var ordered_recipes: Array = []
	for gid_v in ordered_goods:
		var gid: String = String(gid_v)
		for r_v in recipes_by_out[gid]:
			ordered_recipes.append(r_v)

	return {
		"ordered_recipes": ordered_recipes,
		"cyclic_goods": cyclic_goods,
	}


## 依配方拓樸順序計算每種貨物的全世界最低理論單位生產成本（全程 BigFrac）。
static func compute_min_production_costs(bundle: Dictionary) -> Dictionary:
	var goods_map: Dictionary = WorldDataLoader.goods_by_id(bundle)
	var topo: Dictionary = recipe_topo_sort(bundle["recipes"], goods_map)
	var cyclic_goods: Array = topo["cyclic_goods"]
	if not cyclic_goods.is_empty():
		return {
			"ok": false,
			"error": ERR_VALIDATION,
			"issues": ["配方存在循環依賴，無法計算最低生產成本：%s" % _fmt_str_list(cyclic_goods)],
		}

	var wages_by_class: Dictionary = (bundle["rules"] as Dictionary)["wages_by_class"]
	var min_costs: Dictionary = {}
	for r_v in topo["ordered_recipes"]:
		var recipe: Dictionary = r_v
		var wc: int = int(recipe["worker_class"])
		if not wages_by_class.has(wc):
			return {
				"ok": false,
				"error": ERR_VALIDATION,
				"issues": ["缺乏階層 %s 之日薪設定，無法計算成本" % Settlement.CLASS_VALUES[wc]],
			}
		var out_per_day: Array = recipe["output_per_worker_per_day"]
		if BigFrac.sign_of(out_per_day) <= 0:
			return {
				"ok": false,
				"error": ERR_VALIDATION,
				"issues": ["配方 %s 產量須大於 0" % String(recipe["recipe_id"])],
			}
		var wage: Array = wages_by_class[wc]
		var mat_cost: Array = BigFrac.zero()
		var missing_input: bool = false
		var inputs: Dictionary = recipe["inputs_per_worker_per_day"]
		for inp_v in inputs:
			var inp_gid: String = String(inp_v)
			if not min_costs.has(inp_gid):
				missing_input = true
				break
			mat_cost = BigFrac.add(mat_cost, BigFrac.mul(inputs[inp_gid], min_costs[inp_gid]))
		if missing_input:
			continue
		var unit_cost: Array = BigFrac.div(BigFrac.add(wage, mat_cost), out_per_day)
		var out_gid: String = String(recipe["output_good_id"])
		if not min_costs.has(out_gid) or BigFrac.cmp(unit_cost, min_costs[out_gid]) < 0:
			min_costs[out_gid] = unit_cost
	return {"ok": true, "costs": min_costs}


## 依原料基準價＋工資計算每種貨物的加工單位成本（全程 BigFrac）。
static func compute_base_price_processing_costs(bundle: Dictionary) -> Dictionary:
	var goods_map: Dictionary = WorldDataLoader.goods_by_id(bundle)
	var wages_by_class: Dictionary = (bundle["rules"] as Dictionary)["wages_by_class"]
	var proc_costs: Dictionary = {}
	for r_v in bundle["recipes"]:
		var recipe: Dictionary = r_v
		var wc: int = int(recipe["worker_class"])
		if not wages_by_class.has(wc):
			return {
				"ok": false,
				"error": ERR_VALIDATION,
				"issues": ["缺乏階層 %s 之日薪設定，無法計算成本" % Settlement.CLASS_VALUES[wc]],
			}
		var out_per_day: Array = recipe["output_per_worker_per_day"]
		if BigFrac.sign_of(out_per_day) <= 0:
			return {
				"ok": false,
				"error": ERR_VALIDATION,
				"issues": ["配方 %s 產量須大於 0" % String(recipe["recipe_id"])],
			}
		var wage: Array = wages_by_class[wc]
		var mat_cost: Array = BigFrac.zero()
		var inputs: Dictionary = recipe["inputs_per_worker_per_day"]
		for inp_v in inputs:
			var inp_gid: String = String(inp_v)
			if not goods_map.has(inp_gid):
				return {
					"ok": false,
					"error": ERR_VALIDATION,
					"issues": ["配方 %s 引用未知原料 %s" % [String(recipe["recipe_id"]), _fmt_repr(inp_gid)]],
				}
			var bp: Array = (goods_map[inp_gid] as Dictionary)["base_price"]
			mat_cost = BigFrac.add(mat_cost, BigFrac.mul(inputs[inp_gid], bp))
		var unit_cost: Array = BigFrac.div(BigFrac.add(wage, mat_cost), out_per_day)
		var out_gid: String = String(recipe["output_good_id"])
		if not proc_costs.has(out_gid) or BigFrac.cmp(unit_cost, proc_costs[out_gid]) < 0:
			proc_costs[out_gid] = unit_cost
	return {"ok": true, "costs": proc_costs}


# ================================================================ 規則區段檢查

static func _validate_rules(rules: Dictionary, issues: Array, known_ship_ids: Dictionary) -> void:
	var zero_bf: Array = BigFrac.zero()
	var one_bf: Array = BigFrac.one()

	if int(rules["money_scale"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.money_scale 須 >= 1，實際為 %d" % int(rules["money_scale"]))
	if int(rules["qty_scale"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.qty_scale 須 >= 1，實際為 %d" % int(rules["qty_scale"]))
	if int(rules["ticks_per_day"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.ticks_per_day 須 >= 1，實際為 %d" % int(rules["ticks_per_day"]))
	if int(rules["port_min_stay_ticks"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.port_min_stay_ticks 須 >= 0，實際為 %d" % int(rules["port_min_stay_ticks"]))
	if int(rules["min_voyage_ticks"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.min_voyage_ticks 須 >= 1，實際為 %d" % int(rules["min_voyage_ticks"]))
	if BigFrac.sign_of(rules["default_trade_tax_rate"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.default_trade_tax_rate 須 >= 0，實際為 %s" % _fmt_bf(rules["default_trade_tax_rate"]))
	if BigFrac.sign_of(rules["city_trade_tax_share"]) < 0 or BigFrac.cmp(rules["city_trade_tax_share"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_trade_tax_share 須介於 [0, 1]")
	if BigFrac.sign_of(rules["band0_width_days"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.band0_width_days 須 > 0")
	if BigFrac.sign_of(rules["band1_width_days"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.band1_width_days 須 > 0")
	if BigFrac.sign_of(rules["band2_base_width_days"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.band2_base_width_days 須 > 0")
	if BigFrac.cmp(rules["specialty_band2_multiplier"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.specialty_band2_multiplier 須 >= 1")
	if BigFrac.sign_of(rules["band2_half_swing_ratio"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.band2_half_swing_ratio 須 >= 0")
	if BigFrac.sign_of(rules["band1_swing_ratio"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.band1_swing_ratio 須 > 0")
	if BigFrac.sign_of(rules["default_floor_ratio_of_base"]) < 0 or BigFrac.cmp(rules["default_floor_ratio_of_base"], one_bf) >= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.default_floor_ratio_of_base 須介於 [0, 1)")
	if BigFrac.cmp(rules["default_ceiling_ratio_of_base"], one_bf) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.default_ceiling_ratio_of_base 須 > 1")
	if BigFrac.sign_of(rules["inactive_city_workshop_demand_weight"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.inactive_city_workshop_demand_weight 須 >= 0")
	if BigFrac.sign_of(rules["local_production_reference_weight"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.local_production_reference_weight 須 >= 0")
	if BigFrac.sign_of(rules["inactive_city_workshop_production_weight"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.inactive_city_workshop_production_weight 須 >= 0")
	if BigFrac.sign_of(rules["active_city_workshop_min_reference_ratio"]) < 0 or BigFrac.cmp(rules["active_city_workshop_min_reference_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.active_city_workshop_min_reference_ratio 須介於 [0, 1]")
	if BigFrac.sign_of(rules["min_processing_base_margin_ratio"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.min_processing_base_margin_ratio 須 >= 0")
	if int(rules["labor_per_employable_resident"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.labor_per_employable_resident 須 >= 1")

	var emp_classes: Array = Settlement.EMPLOYABLE_CLASSES.duplicate()
	emp_classes.sort_custom(func(a: int, b: int) -> bool: return Settlement.CLASS_VALUES[a] < Settlement.CLASS_VALUES[b])
	var wages: Dictionary = rules["wages_by_class"]
	for cls in emp_classes:
		var cls_name: String = Settlement.CLASS_VALUES[cls]
		if not wages.has(cls):
			_push_issue(issues, CODE_RULE_INVALID, "rules.wages_by_class 缺少就業階層 %s" % cls_name)
		elif BigFrac.sign_of(wages[cls]) <= 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.wages_by_class[%s] 須 > 0" % cls_name)

	var rents: Dictionary = rules["rents_by_class"]
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var cls_name: String = Settlement.CLASS_VALUES[cls]
		if not rents.has(cls):
			_push_issue(issues, CODE_RULE_INVALID, "rules.rents_by_class 缺少階層 %s" % cls_name)
		elif BigFrac.sign_of(rents[cls]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.rents_by_class[%s] 須 >= 0" % cls_name)

	var sat_max: Array = rules["sat_max"]
	if BigFrac.sign_of(sat_max) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.sat_max 須 > 0")
	if BigFrac.sign_of(rules["base_cap"]) < 0 or BigFrac.cmp(rules["base_cap"], sat_max) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.base_cap 須介於 [0, sat_max]")
	if BigFrac.sign_of(rules["migration_threshold"]) < 0 or BigFrac.cmp(rules["migration_threshold"], sat_max) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.migration_threshold 須介於 [0, sat_max]")
	if BigFrac.sign_of(rules["leave_threshold"]) < 0 or BigFrac.cmp(rules["leave_threshold"], sat_max) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.leave_threshold 須介於 [0, sat_max]")
	if BigFrac.sign_of(rules["rich_demote_threshold"]) < 0 or BigFrac.cmp(rules["rich_demote_threshold"], sat_max) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.rich_demote_threshold 須介於 [0, sat_max]")
	if BigFrac.sign_of(rules["rise_step"]) < 0 or BigFrac.sign_of(rules["fall_step"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.rise_step 與 fall_step 須 >= 0")
	if BigFrac.sign_of(rules["shortage_min_speed_ratio"]) <= 0 or BigFrac.cmp(rules["shortage_min_speed_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.shortage_min_speed_ratio 須介於 (0, 1]")

	if BigFrac.sign_of(rules["daily_upgrade_rate_cap"]) < 0 or BigFrac.cmp(rules["daily_upgrade_rate_cap"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.daily_upgrade_rate_cap 須介於 [0, 1]")
	if BigFrac.sign_of(rules["daily_unemployed_demote_ratio"]) < 0 or BigFrac.cmp(rules["daily_unemployed_demote_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.daily_unemployed_demote_ratio 須介於 [0, 1]")
	if BigFrac.sign_of(rules["migration_speed_per_point"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.migration_speed_per_point 須 >= 0")
	if int(rules["unemployed_poor_migration_threshold"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.unemployed_poor_migration_threshold 須 >= 0")
	if BigFrac.sign_of(rules["leave_speed_per_point"]) < 0 or BigFrac.sign_of(rules["rich_demote_speed_per_point"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.leave_speed_per_point 與 rich_demote_speed_per_point 須 >= 0")
	if BigFrac.sign_of(rules["poor_floor_vacancy_ratio"]) < 0 or BigFrac.cmp(rules["poor_floor_vacancy_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.poor_floor_vacancy_ratio 須介於 [0, 1]")
	if BigFrac.sign_of(rules["mothballed_poor_floor_weight"]) < 0 or BigFrac.cmp(rules["mothballed_poor_floor_weight"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.mothballed_poor_floor_weight 須介於 [0, 1]")

	if BigFrac.sign_of(rules["trader_min_dispatch_profit"]) < 0 or BigFrac.sign_of(rules["trader_min_dispatch_roi"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_min_dispatch_profit 與 roi 須 >= 0")
	if int(rules["trader_idle_recheck_ticks"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_idle_recheck_ticks 須 >= 1")
	if BigFrac.sign_of(rules["trader_hop_discount_step"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_hop_discount_step 須 >= 0")
	if BigFrac.sign_of(rules["trader_min_discount_floor_ratio"]) < 0 or BigFrac.cmp(rules["trader_min_discount_floor_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_min_discount_floor_ratio 須介於 [0, 1]")
	if int(rules["trader_max_cargo_hops"]) < MIN_POSITIVE_INT or int(rules["trader_max_cargo_hold_ticks"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_max_cargo_hops 與 max_cargo_hold_ticks 須 >= 1")
	if int(rules["trader_initial_stagger_max_ticks"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_initial_stagger_max_ticks 須 >= 0")
	if BigFrac.cmp(rules["trader_startup_capital_safety_multiplier"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_startup_capital_safety_multiplier 須 >= 1")
	if int(rules["trader_startup_capital_min_whole"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_startup_capital_min_whole 須 >= 0")
	if int(rules["trader_startup_capital_round_step_whole"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_startup_capital_round_step_whole 須 >= 1")
	if BigFrac.sign_of(rules["trader_in_transit_cargo_discount_ratio"]) < 0 or BigFrac.cmp(rules["trader_in_transit_cargo_discount_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_in_transit_cargo_discount_ratio 須介於 [0, 1]")
	if BigFrac.sign_of(rules["trader_planned_return_reservation_ratio"]) < 0 or BigFrac.cmp(rules["trader_planned_return_reservation_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_planned_return_reservation_ratio 須介於 [0, 1]")
	if BigFrac.cmp(rules["trader_home_port_return_priority_multiplier"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_home_port_return_priority_multiplier 須 >= 1")
	if int(rules["trader_home_port_max_away_hops"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_home_port_max_away_hops 須 >= 0")
	if BigFrac.cmp(rules["trader_empty_reposition_vs_local_min_ratio"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_empty_reposition_vs_local_min_ratio 須 >= 1")
	if BigFrac.sign_of(rules["trader_reposition_origin_reservation_ratio"]) < 0 or BigFrac.cmp(rules["trader_reposition_origin_reservation_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_reposition_origin_reservation_ratio 須介於 [0, 1]")
	if BigFrac.sign_of(rules["trader_voyage_consumption_projection_ratio"]) < 0 or BigFrac.cmp(rules["trader_voyage_consumption_projection_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_voyage_consumption_projection_ratio 須介於 [0, 1]")
	if int(rules["trader_freshness_discount_horizon_days"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_freshness_discount_horizon_days 須 >= 1")
	if BigFrac.sign_of(rules["trader_freshness_min_confidence_ratio"]) < 0 or BigFrac.cmp(rules["trader_freshness_min_confidence_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_freshness_min_confidence_ratio 須介於 [0, 1]")
	if int(rules["trader_dispersion_top_k"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_dispersion_top_k 須 >= 1")
	if BigFrac.sign_of(rules["trader_dispersion_score_min_ratio"]) < 0 or BigFrac.cmp(rules["trader_dispersion_score_min_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_dispersion_score_min_ratio 須介於 [0, 1]")
	if BigFrac.sign_of(rules["trader_preventive_restock_low_stock_days"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_preventive_restock_low_stock_days 須 >= 0")
	if BigFrac.cmp(rules["trader_preventive_restock_priority_multiplier"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_preventive_restock_priority_multiplier 須 >= 1")

	if rules.get("auto_route", null) != null:
		var ar: Dictionary = rules["auto_route"]
		if int(ar["smart_hold_buffer_pct"]) < MIN_NON_NEG_INT or int(ar["smart_hold_buffer_pct"]) >= 100:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.smart_hold_buffer_pct 須介於 [0, 99]")
		if int(ar["smart_hold_min_stop_share_pct"]) < MIN_NON_NEG_INT or int(ar["smart_hold_min_stop_share_pct"]) > 100:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.smart_hold_min_stop_share_pct 須介於 [0, 100]")
		if int(ar["workshop_keep_safety_days"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.workshop_keep_safety_days 須 >= 0")
		if int(ar["workshop_unload_target_days"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.workshop_unload_target_days 須 >= 0")
		if int(ar["transit_warehouse_default_target_qty"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.transit_warehouse_default_target_qty 須 >= 0")
		if int(ar["market_demand_horizon_pad_days"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.market_demand_horizon_pad_days 須 >= 0")
		if int(ar["market_sell_max_consumption_days"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.market_sell_max_consumption_days 須 >= 0")
		if int(ar["unexplored_port_fallback_demand_qty"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.unexplored_port_fallback_demand_qty 須 >= 0")
		if int(ar["smart_hold_max_reserve_pct"]) < MIN_NON_NEG_INT or int(ar["smart_hold_max_reserve_pct"]) > 90:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.smart_hold_max_reserve_pct 須介於 [0, 90]")
		if int(ar["sell_hold_for_better_port_min_gain_bps"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.sell_hold_for_better_port_min_gain_bps 須 >= 0")
		if int(ar["sell_hold_lookahead_max_stops"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.sell_hold_lookahead_max_stops 須 >= 0")
		if int(ar["buy_min_profit_margin_bps"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.auto_route.buy_min_profit_margin_bps 須 >= 0")

	if rules.get("broker_intel", null) != null:
		var bi: Dictionary = rules["broker_intel"]
		if int(bi["reversion_horizon_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.reversion_horizon_days 須 >= 1")
		if BigFrac.sign_of(bi["stale_specialty_target_days"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.stale_specialty_target_days 須 >= 0")
		if BigFrac.sign_of(bi["stale_non_specialty_target_days"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.stale_non_specialty_target_days 須 >= 0")
		if BigFrac.sign_of(bi["unknown_port_fallback_daily_demand"]) <= 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.unknown_port_fallback_daily_demand 須 > 0")
		if BigFrac.sign_of(bi["local_departure_projection_weight"]) < 0 or BigFrac.cmp(bi["local_departure_projection_weight"], one_bf) > 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.local_departure_projection_weight 須介於 [0, 1]")
		if int(bi["local_departure_horizon_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.local_departure_horizon_days 須 >= 1")
		if int(bi["macro_stats_short_window_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.macro_stats_short_window_days 須 >= 1")
		if int(bi["macro_stats_long_window_days"]) < int(bi["macro_stats_short_window_days"]):
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.macro_stats_long_window_days 須 >= macro_stats_short_window_days")
		if int(bi["macro_stats_stale_age_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.broker_intel.macro_stats_stale_age_days 須 >= 1")

	if rules.get("trader_ai_perf", null) != null:
		var tp: Dictionary = rules["trader_ai_perf"]
		if int(tp["idle_replan_cooldown_hours"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_ai_perf.idle_replan_cooldown_hours 須 >= 1")
		if int(tp["advisor_replan_interval_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_ai_perf.advisor_replan_interval_days 須 >= 1")
		if int(tp["max_fleet_evals_per_tick"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_ai_perf.max_fleet_evals_per_tick 須 >= 0")

	if rules.get("save_retention", null) != null:
		var sr: Dictionary = rules["save_retention"]
		if int(sr["ledger_retain_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.save_retention.ledger_retain_days 須 >= 1")
		if int(sr["city_expansion_max_events"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.save_retention.city_expansion_max_events 須 >= 1")
		if int(sr["broker_macro_history_max_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.save_retention.broker_macro_history_max_days 須 >= 1")

	if rules.get("trader_advisor", null) != null:
		var ta: Dictionary = rules["trader_advisor"]
		if int(ta["review_interval_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.review_interval_days 須 >= 1")
		if BigFrac.cmp(ta["mandate_switch_hysteresis_ratio"], one_bf) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.mandate_switch_hysteresis_ratio 須 >= 1")
		if int(ta["emergency_replan_cooldown_days"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.emergency_replan_cooldown_days 須 >= 0")
		if int(ta["broken_loop_replan_delay_ticks"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.broken_loop_replan_delay_ticks 須 >= 0")
		if int(ta["broken_consecutive_unprofitable_legs"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.broken_consecutive_unprofitable_legs 須 >= 1")
		if int(ta["roamer_exact_shortlist_size"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.roamer_exact_shortlist_size 須 >= 1")
		if BigFrac.sign_of(ta["staple_feeder_low_stock_days"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.staple_feeder_low_stock_days 須 >= 0")
		if BigFrac.sign_of(ta["home_staple_deficit_stock_days"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.home_staple_deficit_stock_days 須 >= 0")
		if BigFrac.sign_of(ta["home_staple_recovery_stock_days"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.home_staple_recovery_stock_days 須 >= 0")
		if BigFrac.cmp(ta["home_staple_recovery_stock_days"], ta["home_staple_deficit_stock_days"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.home_staple_recovery_stock_days 須 >= home_staple_deficit_stock_days")
		if BigFrac.cmp(ta["home_staple_self_rescue_bonus"], one_bf) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.home_staple_self_rescue_bonus 須 >= 1")
		if BigFrac.cmp(ta["staple_feeder_bonus_multiplier"], one_bf) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.staple_feeder_bonus_multiplier 須 >= 1")
		if int(ta["max_triangle_loops_per_anchor"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.max_triangle_loops_per_anchor 須 >= 0")
		if int(ta["triangle_neighbor_pool_size"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.triangle_neighbor_pool_size 須 >= 1")
		if int(ta["triangle_min_complementary_legs"]) < MIN_TRIANGLE_LEGS or int(ta["triangle_min_complementary_legs"]) > MAX_TRIANGLE_LEGS:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.triangle_min_complementary_legs 須介於 [1, 3]")
		if int(ta["max_focus_goods_per_mandate"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.max_focus_goods_per_mandate 須 >= 1")
		if BigFrac.sign_of(ta["liner_fleet_ratio"]) < 0 or BigFrac.cmp(ta["liner_fleet_ratio"], one_bf) > 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.liner_fleet_ratio 須介於 [0, 1]")
		if int(ta["score_scale"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.score_scale 須 >= 1")
		if int(ta["burn_memory_horizon_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.burn_memory_horizon_days 須 >= 1")
		if BigFrac.sign_of(ta["burn_realization_threshold"]) < 0 or BigFrac.cmp(ta["burn_realization_threshold"], one_bf) > 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.burn_realization_threshold 須介於 [0, 1]")
		if BigFrac.sign_of(ta["burn_initial_discount_ratio"]) < 0 or BigFrac.cmp(ta["burn_initial_discount_ratio"], one_bf) > 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.burn_initial_discount_ratio 須介於 [0, 1]")
		if BigFrac.sign_of(ta["algebraic_dest_depth_days"]) <= 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.algebraic_dest_depth_days 須 > 0")
		for map_label in [
			"distance_exponent_by_archetype", "staple_score_multiplier_by_archetype",
			"trunk_specialty_multiplier_by_archetype", "urgent_shortage_multiplier_by_archetype",
		]:
			var map_val: Dictionary = ta[map_label]
			for arch in TraderAdvisor.ALL_ARCHETYPES:
				if not map_val.has(arch):
					_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.%s 缺少流派 %s" % [map_label, _fmt_repr(arch)])
				elif BigFrac.sign_of(map_val[arch]) <= 0:
					_push_issue(issues, CODE_RULE_INVALID, "rules.trader_advisor.%s[%s] 須 > 0" % [map_label, _fmt_repr(arch)])

	var std_max_map: Dictionary = rules["standard_workshop_max_workers_by_tier"]
	for tier in WorldDataLoader.VALID_TIERS:
		if not std_max_map.has(tier):
			_push_issue(issues, CODE_RULE_INVALID, "rules.standard_workshop_max_workers_by_tier 缺少層級 %d" % tier)
		elif int(std_max_map[tier]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.standard_workshop_max_workers_by_tier[%d] 須 >= 1" % tier)
	if BigFrac.sign_of(rules["default_good_cargo_space"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.default_good_cargo_space 須 > 0")
	if BigFrac.sign_of(rules["sailor_wage_per_day"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.sailor_wage_per_day 須 >= 0")

	var ce: Dictionary = rules["city_expansion"]
	if int(ce["decision_interval_days"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.decision_interval_days 須 >= 1")
	if int(ce["housing_standard_beds"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_standard_beds 須 >= 1")
	var z_scores: Dictionary = ce["housing_zone_scores"]
	var inner_sc: Variant = z_scores.get(Construction.RING_INNER_CORE, null)
	var outer_sc: Variant = z_scores.get(Construction.RING_CITY_OUTER, null)
	var suburb_sc: Variant = z_scores.get(Construction.RING_SUBURB, null)
	if inner_sc == null or outer_sc == null or suburb_sc == null:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_zone_scores 須包含 inner_core, city_outer, suburb")
	elif not (int(inner_sc) > int(outer_sc) and int(outer_sc) > int(suburb_sc) and int(suburb_sc) >= 0):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_zone_scores 須滿足 inner_core > city_outer > suburb >= 0")

	var z_ratios: Dictionary = ce["housing_zone_vacant_ratios"]
	for rk in [Construction.RING_INNER_CORE, Construction.RING_CITY_OUTER]:
		if not z_ratios.has(rk) or BigFrac.sign_of(z_ratios[rk]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_zone_vacant_ratios[%s] 須 >= 0" % _fmt_repr(rk))
	if BigFrac.sign_of(ce["housing_occupancy_trigger_ratio"]) <= 0 or BigFrac.cmp(ce["housing_occupancy_trigger_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_occupancy_trigger_ratio 須介於 (0, 1]")
	if BigFrac.sign_of(ce["housing_min_actual_occupancy_ratio"]) < 0 or BigFrac.cmp(ce["housing_min_actual_occupancy_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_min_actual_occupancy_ratio 須介於 [0, 1]")
	if int(ce["housing_lookahead_days"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_lookahead_days 須 >= 1")
	if int(ce["housing_max_new_per_review"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_max_new_per_review 須 >= 0（0 表示不限每週上限）")
	if BigFrac.sign_of(ce["city_safety_reserve_days"]) < 0 or BigFrac.sign_of(ce["player_safety_reserve_days"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion safety_reserve_days 須 >= 0")
	if BigFrac.sign_of(ce["buy_order_price_multiplier"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.buy_order_price_multiplier 須 > 0")
	if BigFrac.sign_of(ce["buy_order_market_premium_multiplier"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.buy_order_market_premium_multiplier 須 >= 0")
	if BigFrac.sign_of(ce["initial_city_cash"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.initial_city_cash 須 >= 0")
	if BigFrac.sign_of(ce["city_wallet_safety_reserve"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.city_wallet_safety_reserve 須 >= 0")

	if rules.get("trader_fleet_expansion", null) != null:
		var fe: Dictionary = rules["trader_fleet_expansion"]
		if int(fe["review_interval_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.review_interval_days 須 >= 1")
		if BigFrac.sign_of(fe["min_recent_trade_load_ratio"]) <= 0 or BigFrac.cmp(fe["min_recent_trade_load_ratio"], one_bf) > 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.min_recent_trade_load_ratio 須介於 (0, 1]")
		if int(fe["max_ships_per_fleet"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.max_ships_per_fleet 須 >= 1")
		if int(fe["max_new_ships_per_trader_per_review"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.max_new_ships_per_trader_per_review 須 >= 1")
		if int(fe["min_trips_since_last_expansion"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.min_trips_since_last_expansion 須 >= 1")
		if BigFrac.sign_of(fe["cash_reserve_after_purchase"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.cash_reserve_after_purchase 須 >= 0")
		if BigFrac.sign_of(fe["working_capital_per_existing_ship"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.working_capital_per_existing_ship 須 >= 0")
		var ship_costs: Dictionary = fe["ship_purchase_cost_by_type"]
		for st_id_v in ship_costs:
			var st_id: String = String(st_id_v)
			if not known_ship_ids.has(st_id):
				_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.ship_purchase_cost_by_type 含未知船型 %s" % _fmt_repr(st_id))
			elif BigFrac.sign_of(ship_costs[st_id_v]) <= 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.trader_fleet_expansion.ship_purchase_cost_by_type[%s] 須 > 0" % _fmt_repr(st_id))

	if int(ce["housing_buy_order_priority_rank"]) < MIN_NON_NEG_INT or int(ce["workshop_buy_order_priority_rank"]) <= int(ce["housing_buy_order_priority_rank"]):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion buy_order_priority_rank 須滿足 0 <= 住宅 < 工坊")
	if int(ce["housing_build_days"]) < MIN_POSITIVE_INT or int(ce["workshop_build_days"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion housing_build_days 與 workshop_build_days 須 >= 1")
	if BigFrac.sign_of(ce["construction_cash_cost_ratio_of_materials"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.construction_cash_cost_ratio_of_materials 須 >= 0")
	if ce["housing_construction_cash_cost_ratio_of_materials"] != null and BigFrac.sign_of(ce["housing_construction_cash_cost_ratio_of_materials"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_construction_cash_cost_ratio_of_materials 須 >= 0")
	if ce.get("workshop_construction_cash_cost_ratio_of_materials_by_tier", null) != null:
		var wscr_map: Dictionary = ce["workshop_construction_cash_cost_ratio_of_materials_by_tier"] as Dictionary
		for tk_v in wscr_map:
			var tk_i: int = int(tk_v)
			if not WorldDataLoader.VALID_TIERS.has(tk_i) or BigFrac.sign_of(wscr_map[tk_v]) < 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier[%d] 須為 1/2/3 且 >= 0" % tk_i)

	if rules.get("land_rent", null) != null:
		var lr: Dictionary = rules["land_rent"]
		var h_lr: Dictionary = lr["housing_daily_by_zone"]
		for req_z in [Construction.RING_INNER_CORE, Construction.RING_CITY_OUTER, Construction.RING_SUBURB]:
			if not h_lr.has(req_z) or BigFrac.sign_of(h_lr[req_z]) < 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.land_rent.housing_daily_by_zone[%s] 缺少或小於 0" % _fmt_repr(req_z))
		var w_lr: Dictionary = lr["workshop_daily_by_tier"]
		for t_lvl in WorldDataLoader.VALID_TIERS:
			if not w_lr.has(t_lvl) or BigFrac.sign_of(w_lr[t_lvl]) < 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.land_rent.workshop_daily_by_tier[%d] 缺少或小於 0" % t_lvl)

	var h_mats: Dictionary = ce["housing_build_materials"]
	if h_mats.is_empty():
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_build_materials 不可為空")
	else:
		for gid_v in h_mats:
			var gid: String = String(gid_v)
			if gid.is_empty() or BigFrac.sign_of(h_mats[gid_v]) <= 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.housing_build_materials[%s] 須 > 0" % _fmt_repr(gid))

	var ws_mats_by_tier: Dictionary = ce["workshop_build_materials_by_tier"]
	for tier in WorldDataLoader.VALID_TIERS:
		if not ws_mats_by_tier.has(tier) or (ws_mats_by_tier[tier] as Dictionary).is_empty():
			_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_build_materials_by_tier 缺少層級 %d" % tier)
		else:
			var t_mats: Dictionary = ws_mats_by_tier[tier]
			for gid_v in t_mats:
				var gid: String = String(gid_v)
				if gid.is_empty() or BigFrac.sign_of(t_mats[gid_v]) <= 0:
					_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_build_materials_by_tier[%d][%s] 須 > 0" % [tier, _fmt_repr(gid)])

	if BigFrac.sign_of(ce["workshop_capacity_band_step"]) <= 0 or BigFrac.cmp(ce["workshop_capacity_band_step"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_capacity_band_step 須介於 (0, 1]")
	if int(ce["workshop_expansion_cooldown_days"]) < MIN_NON_NEG_INT or int(ce["workshop_hot_expansion_cooldown_days"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion 擴廠冷卻天數須 >= 0")
	if BigFrac.sign_of(ce["existing_workshop_min_occupancy_ratio"]) <= 0 or BigFrac.cmp(ce["existing_workshop_min_occupancy_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.existing_workshop_min_occupancy_ratio 須介於 (0, 1]")
	if int(ce["signal_window_days"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.signal_window_days 須 >= 1")
	if BigFrac.cmp(ce["high_price_ratio_of_base"], one_bf) < 0 or BigFrac.cmp(ce["hot_shortage_price_ratio_of_base"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion high_price_ratio_of_base 與 hot_shortage_price_ratio_of_base 須 >= 1")
	if BigFrac.sign_of(ce["local_shortage_band_day_ratio"]) <= 0 or BigFrac.cmp(ce["local_shortage_band_day_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.local_shortage_band_day_ratio 須介於 (0, 1]")
	if BigFrac.sign_of(ce["local_tight_stock_days"]) < 0 or BigFrac.sign_of(ce["export_local_max_stock_days"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion local_tight_stock_days 與 export_local_max_stock_days 須 >= 0")
	if int(ce["startup_zero_to_one_warmup_days"]) < MIN_NON_NEG_INT or int(ce["intel_max_age_days"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion startup_zero_to_one_warmup_days 與 intel_max_age_days 須 >= 0")
	if int(ce["min_external_consumer_ports"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.min_external_consumer_ports 須 >= 1")
	if int(ce["min_external_producer_ports"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.min_external_producer_ports 須 >= 1")
	if BigFrac.sign_of(ce["external_shortage_port_ratio"]) <= 0 or BigFrac.cmp(ce["external_shortage_port_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.external_shortage_port_ratio 須介於 (0, 1]")
	if BigFrac.sign_of(ce["external_producer_glut_port_ratio"]) <= 0 or BigFrac.cmp(ce["external_producer_glut_port_ratio"], one_bf) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.external_producer_glut_port_ratio 須介於 (0, 1]")
	if BigFrac.sign_of(ce["external_priority_bonus_weight"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.external_priority_bonus_weight 須 >= 0")
	if BigFrac.sign_of(ce["min_expansion_margin_ratio"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.min_expansion_margin_ratio 須 >= 0")
	if int(ce["upgrade_base_lookahead_days"]) < MIN_POSITIVE_INT or int(ce["upgrade_base_min_people"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion upgrade_base 參數不合法")
	if int(ce["workshop_post_start_grace_days"]) < MIN_NON_NEG_INT or int(ce["workshop_severe_post_start_grace_days"]) < MIN_NON_NEG_INT or int(ce["workshop_mothball_cooldown_days"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion grace/cooldown 天數須 >= 0")
	if int(ce["loss_window_days"]) < MIN_POSITIVE_INT or int(ce["loss_days_trigger"]) < MIN_POSITIVE_INT or int(ce["loss_days_trigger"]) > int(ce["loss_window_days"]):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion loss_window_days / loss_days_trigger 不合法")
	if BigFrac.sign_of(ce["severe_loss_margin_threshold"]) > 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.severe_loss_margin_threshold 須 <= 0")
	if int(ce["severe_loss_days_trigger"]) < MIN_POSITIVE_INT or int(ce["severe_loss_days_trigger"]) > int(ce["loss_window_days"]):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.severe_loss_days_trigger 須介於 [1, loss_window_days]")
	if BigFrac.sign_of(ce["mothball_extreme_glut_stock_days"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.mothball_extreme_glut_stock_days 須 >= 0")
	if int(ce["workshop_reopen_cooldown_days"]) < MIN_NON_NEG_INT or int(ce["workshop_t1_emergency_reopen_cooldown_days"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion reopen 冷卻天數須 >= 0")
	if BigFrac.sign_of(ce["reopen_min_input_buffer_days"]) < 0 or BigFrac.sign_of(ce["reopen_local_max_stock_days"]) < 0 or BigFrac.sign_of(ce["reopen_export_max_stock_days"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion reopen 天數門檻須 >= 0")
	if int(ce["ping_pong_window_days"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.ping_pong_window_days 須 >= 1")

	if rules.get("hull_wear_repair", null) != null:
		var hw: Dictionary = rules["hull_wear_repair"]
		if int(hw["hull_scale"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair.hull_scale 須 >= 1")
		for fname in [
			"natural_wear_floor_ratio", "yellow_zone_upper_ratio", "yellow_min_speed_ratio",
			"red_zone_mandatory_ratio", "routine_repair_threshold_ratio", "routine_repair_target_ratio",
			"emergency_repair_target_ratio", "default_city_revenue_share", "default_gov_revenue_share",
			"default_mars_revenue_share", "default_dockyard_revenue_share",
		]:
			var val: Array = hw[fname]
			if BigFrac.sign_of(val) < 0 or BigFrac.cmp(val, one_bf) > 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair.%s 須介於 [0, 1]" % fname)
		if BigFrac.cmp(hw["natural_wear_floor_ratio"], hw["red_zone_mandatory_ratio"]) > 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair.natural_wear_floor_ratio 須 <= red_zone_mandatory_ratio")
		if not (BigFrac.cmp(hw["red_zone_mandatory_ratio"], hw["yellow_zone_upper_ratio"]) < 0 and BigFrac.cmp(hw["yellow_zone_upper_ratio"], one_bf) <= 0):
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair 須滿足 0 <= red_zone_mandatory_ratio < yellow_zone_upper_ratio <= 1")
		if BigFrac.sign_of(hw["yellow_min_speed_ratio"]) <= 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair.yellow_min_speed_ratio 須 > 0")
		if not (BigFrac.cmp(hw["red_zone_mandatory_ratio"], hw["emergency_repair_target_ratio"]) < 0 and BigFrac.cmp(hw["emergency_repair_target_ratio"], one_bf) <= 0):
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair 須滿足 red_zone_mandatory_ratio < emergency_repair_target_ratio <= 1")
		if (
			BigFrac.sign_of(hw["routine_repair_threshold_ratio"]) <= 0
			or BigFrac.sign_of(hw["routine_repair_target_ratio"]) <= 0
			or BigFrac.cmp(hw["routine_repair_threshold_ratio"], hw["routine_repair_target_ratio"]) > 0
		):
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair routine_repair_threshold_ratio 須在 (0, routine_repair_target_ratio]")
		if (
			BigFrac.sign_of(hw["full_repair_cost_ratio_of_ship_price"]) < 0
			or BigFrac.sign_of(hw["red_zone_repair_hours_per_pct"]) < 0
			or BigFrac.sign_of(hw["yellow_zone_repair_hours_per_pct"]) < 0
			or BigFrac.sign_of(hw["green_zone_repair_hours_per_pct"]) < 0
			or BigFrac.sign_of(hw["routine_repair_working_capital_per_fleet_ship"]) < 0
		):
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair 費用比率、修船時薪與周轉金底線不可為負")
		if BigFrac.sign_of(hw["default_dockyard_price_multiplier"]) <= 0 or BigFrac.sign_of(hw["default_dockyard_speed_multiplier"]) <= 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair default_dockyard_price_multiplier 與 speed_multiplier 須 > 0")
		var share_sum: Array = BigFrac.add(
			BigFrac.add(hw["default_city_revenue_share"], hw["default_gov_revenue_share"]),
			BigFrac.add(hw["default_mars_revenue_share"], hw["default_dockyard_revenue_share"])
		)
		if not BigFrac.eq(share_sum, one_bf):
			_push_issue(issues, CODE_RULE_INVALID, "rules.hull_wear_repair 預設四方分流比例總和須為 1，實際為 %s" % _fmt_bf(share_sum))

	if rules.get("harbor_lighterage", null) != null:
		var hl: Dictionary = rules["harbor_lighterage"]
		if int(hl["extra_stay_ticks"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.harbor_lighterage.extra_stay_ticks 須 >= 0")
		if BigFrac.sign_of(hl["fee_per_deep_cargo_capacity"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.harbor_lighterage.fee_per_deep_cargo_capacity 須 >= 0")
		for fname in [
			"default_lighterage_revenue_share", "default_city_revenue_share",
			"default_gov_revenue_share", "default_mars_revenue_share",
		]:
			var val: Array = hl[fname]
			if BigFrac.sign_of(val) < 0 or BigFrac.cmp(val, one_bf) > 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.harbor_lighterage.%s 須介於 [0, 1]" % fname)
		var hl_sum: Array = BigFrac.add(
			BigFrac.add(hl["default_lighterage_revenue_share"], hl["default_city_revenue_share"]),
			BigFrac.add(hl["default_gov_revenue_share"], hl["default_mars_revenue_share"])
		)
		if not BigFrac.eq(hl_sum, one_bf):
			_push_issue(issues, CODE_RULE_INVALID, "rules.harbor_lighterage 預設四方分流比例總和須為 1，實際為 %s" % _fmt_bf(hl_sum))
	if ce.has("excess_market_direct_buy_max_base_ratio") and BigFrac.sign_of(ce["excess_market_direct_buy_max_base_ratio"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.excess_market_direct_buy_max_base_ratio 須 >= 0")
	if ce.has("band4_glut_throttle_trigger_stock_days") and int(ce["band4_glut_throttle_trigger_stock_days"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.band4_glut_throttle_trigger_stock_days 須 >= 1")
	if ce.has("band4_glut_throttle_recover_stock_days") and ce.has("band4_glut_throttle_trigger_stock_days"):
		var rec_d: int = int(ce["band4_glut_throttle_recover_stock_days"])
		var trig_d: int = int(ce["band4_glut_throttle_trigger_stock_days"])
		if rec_d < MIN_NON_NEG_INT or rec_d > trig_d:
			_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.band4_glut_throttle_recover_stock_days 須介於 [0, trigger_stock_days]")
	if ce.has("band4_glut_throttle_zero_consume_daily_output_mult") and int(ce["band4_glut_throttle_zero_consume_daily_output_mult"]) < MIN_POSITIVE_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.band4_glut_throttle_zero_consume_daily_output_mult 須 >= 1")
	if ce.has("band4_glut_throttle_output_rate_bps"):
		var out_bps: int = int(ce["band4_glut_throttle_output_rate_bps"])
		if out_bps < 0 or out_bps > 10000:
			_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.band4_glut_throttle_output_rate_bps 須介於 [0, 10000]")
	if ce.has("band4_glut_exempt_goods"):
		var eg_v: Variant = ce["band4_glut_exempt_goods"]
		if not (eg_v is Array):
			_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.band4_glut_exempt_goods 須為字串陣列")
		else:
			for eg_item in (eg_v as Array):
				if typeof(eg_item) != TYPE_STRING or String(eg_item).is_empty():
					_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.band4_glut_exempt_goods 項目須為非空字串")
	if ce.has("price_floor_stop_bleed_enabled") and typeof(ce["price_floor_stop_bleed_enabled"]) != TYPE_BOOL:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.price_floor_stop_bleed_enabled 須為布林值")
	if ce.has("price_floor_stop_bleed_ratio_of_base") and BigFrac.sign_of(ce["price_floor_stop_bleed_ratio_of_base"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.price_floor_stop_bleed_ratio_of_base 須 > 0")
	if ce.has("price_floor_stop_bleed_days_trigger") and (typeof(ce["price_floor_stop_bleed_days_trigger"]) != TYPE_INT or int(ce["price_floor_stop_bleed_days_trigger"]) < MIN_POSITIVE_INT):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.price_floor_stop_bleed_days_trigger 須 >= 1")
	if ce.has("price_floor_stop_bleed_min_stock_days") and BigFrac.sign_of(ce["price_floor_stop_bleed_min_stock_days"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.price_floor_stop_bleed_min_stock_days 須 >= 0")
	if ce.has("price_floor_stop_bleed_grace_days") and (typeof(ce["price_floor_stop_bleed_grace_days"]) != TYPE_INT or int(ce["price_floor_stop_bleed_grace_days"]) < MIN_NON_NEG_INT):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.price_floor_stop_bleed_grace_days 須 >= 0")
	if ce.has("price_floor_stop_bleed_cooldown_days") and (typeof(ce["price_floor_stop_bleed_cooldown_days"]) != TYPE_INT or int(ce["price_floor_stop_bleed_cooldown_days"]) < MIN_NON_NEG_INT):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.price_floor_stop_bleed_cooldown_days 須 >= 0")
	if ce.has("price_floor_reopen_min_price_ratio_of_base") and BigFrac.sign_of(ce["price_floor_reopen_min_price_ratio_of_base"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.price_floor_reopen_min_price_ratio_of_base 須 >= 0")
	if ce.has("workshop_rebuild_enabled") and typeof(ce["workshop_rebuild_enabled"]) != TYPE_BOOL:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_rebuild_enabled 須為布林值")
	if ce.has("workshop_rebuild_cash_cost_multiplier") and BigFrac.sign_of(ce["workshop_rebuild_cash_cost_multiplier"]) <= 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_rebuild_cash_cost_multiplier 須 > 0")
	if ce.has("workshop_rebuild_cooldown_days") and (typeof(ce["workshop_rebuild_cooldown_days"]) != TYPE_INT or int(ce["workshop_rebuild_cooldown_days"]) < MIN_NON_NEG_INT):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_rebuild_cooldown_days 須 >= 0")
	if ce.has("workshop_rebuild_loss_window_days") and (typeof(ce["workshop_rebuild_loss_window_days"]) != TYPE_INT or int(ce["workshop_rebuild_loss_window_days"]) < MIN_POSITIVE_INT):
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_rebuild_loss_window_days 須 >= 1")
	if ce.has("workshop_rebuild_ai_material_buffer_multiplier") and BigFrac.sign_of(ce["workshop_rebuild_ai_material_buffer_multiplier"]) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.workshop_rebuild_ai_material_buffer_multiplier 須 >= 0")

	if rules.get("official_staple_service_raw", null) != null:
		if not (rules["official_staple_service_raw"] is Dictionary):
			_push_issue(issues, CODE_RULE_INVALID, "rules.official_staple_service 須為 JSON 物件")
		else:
			_validate_official_staple_commercial_rules(rules["official_staple_service_raw"] as Dictionary, issues)

	if rules.get("market_share_titles", null) != null:
		if not (rules["market_share_titles"] is Dictionary):
			_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles 須為 JSON 物件")
		else:
			_validate_market_share_titles_rules(rules["market_share_titles"] as Dictionary, issues)

	if rules.has("trader_shipbuilding_ordnance_urgent_priority_mult") and BigFrac.cmp(rules["trader_shipbuilding_ordnance_urgent_priority_mult"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_ai.shipbuilding_ordnance_urgent_priority_mult 須 >= 1")
	if rules.has("trader_band4_glut_export_priority_mult") and BigFrac.cmp(rules["trader_band4_glut_export_priority_mult"], one_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.trader_ai.band4_glut_export_priority_mult 須 >= 1")
	if rules.has("warehouse_keeper_default_max_stock_cap") and int(rules["warehouse_keeper_default_max_stock_cap"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.warehouse_keeper.default_max_stock_cap 須 >= 0")
	if rules.has("steward_normal_message_auto_archive_days") and int(rules["steward_normal_message_auto_archive_days"]) < MIN_NON_NEG_INT:
		_push_issue(issues, CODE_RULE_INVALID, "rules.steward_comms.normal_message_auto_archive_days 須 >= 0")
	if rules.get("warehouse_keeper_raw", null) != null and not (rules["warehouse_keeper_raw"] is Dictionary):
		_push_issue(issues, CODE_RULE_INVALID, "rules.warehouse_keeper 須為 JSON 物件")
	if rules.get("steward_comms_raw", null) != null and not (rules["steward_comms_raw"] is Dictionary):
		_push_issue(issues, CODE_RULE_INVALID, "rules.steward_comms 須為 JSON 物件")
	if rules.get("rival_tycoon_raw", null) != null:
		if not (rules["rival_tycoon_raw"] is Dictionary):
			_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon 須為 JSON 物件")
		else:
			_validate_rival_tycoon_profiles(rules["rival_tycoon_raw"] as Dictionary, issues)
	var _unused_zero := zero_bf


static func _validate_official_staple_commercial_rules(os_raw: Dictionary, issues: Array) -> void:
	var stock_bf: Variant = null
	var target_bf: Variant = null
	if os_raw.has("commercial_emergency_stock_days"):
		var s_r: Dictionary = WorldDataLoader.parse_exact_fraction(os_raw["commercial_emergency_stock_days"], "rules.official_staple_service.commercial_emergency_stock_days")
		if not s_r["ok"]:
			_push_issue(issues, CODE_RULE_INVALID, String(s_r["error"]))
		else:
			stock_bf = s_r["value"]
			if BigFrac.sign_of(stock_bf) < 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.official_staple_service.commercial_emergency_stock_days 須 >= 0")
	if os_raw.has("commercial_emergency_target_stock_days"):
		var t_r: Dictionary = WorldDataLoader.parse_exact_fraction(os_raw["commercial_emergency_target_stock_days"], "rules.official_staple_service.commercial_emergency_target_stock_days")
		if not t_r["ok"]:
			_push_issue(issues, CODE_RULE_INVALID, String(t_r["error"]))
		else:
			target_bf = t_r["value"]
			if BigFrac.sign_of(target_bf) < 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.official_staple_service.commercial_emergency_target_stock_days 須 >= 0")
	if stock_bf != null and target_bf != null and BigFrac.cmp(target_bf, stock_bf) < 0:
		_push_issue(issues, CODE_RULE_INVALID, "rules.official_staple_service.commercial_emergency_target_stock_days 須 >= commercial_emergency_stock_days")
	if os_raw.has("commercial_origin_min_reserve_days"):
		var o_r: Dictionary = WorldDataLoader.parse_exact_fraction(os_raw["commercial_origin_min_reserve_days"], "rules.official_staple_service.commercial_origin_min_reserve_days")
		if not o_r["ok"]:
			_push_issue(issues, CODE_RULE_INVALID, String(o_r["error"]))
		elif BigFrac.sign_of(o_r["value"]) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "rules.official_staple_service.commercial_origin_min_reserve_days 須 >= 0")
	if os_raw.has("commercial_route_cooldown_ticks"):
		var c_r: Dictionary = WorldDataLoader.parse_strict_int(os_raw["commercial_route_cooldown_ticks"], "rules.official_staple_service.commercial_route_cooldown_ticks")
		if not c_r["ok"]:
			_push_issue(issues, CODE_RULE_INVALID, String(c_r["error"]))
		elif int(c_r["value"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_RULE_INVALID, "rules.official_staple_service.commercial_route_cooldown_ticks 須 >= 0")


static func _validate_market_share_titles_rules(ms_cfg: Dictionary, issues: Array) -> void:
	for bps_k in ["city_min_share_bps", "circle_min_share_bps", "world_min_share_bps"]:
		if not ms_cfg.has(bps_k):
			_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.%s 缺少必填參數" % bps_k)
		else:
			var v: Variant = ms_cfg[bps_k]
			if typeof(v) == TYPE_BOOL or typeof(v) != TYPE_INT or int(v) < 0 or int(v) > 10000:
				_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.%s 須為介於 [0, 10000] 之整數" % bps_k)
	for cnt_k in [
		"city_min_workshops", "circle_min_workshops", "circle_reveal_min_explored_ports",
		"world_min_workshops", "world_reveal_min_explored_ports",
	]:
		if not ms_cfg.has(cnt_k):
			_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.%s 缺少必填參數" % cnt_k)
		else:
			var v2: Variant = ms_cfg[cnt_k]
			if typeof(v2) == TYPE_BOOL or typeof(v2) != TYPE_INT or int(v2) < 1:
				_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.%s 須為 >= 1 之整數" % cnt_k)
	var dt_v: Variant = ms_cfg.get("default_merchant_title", null)
	if typeof(dt_v) != TYPE_STRING or String(dt_v).strip_edges().is_empty():
		_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.default_merchant_title 須為非空字串")
	var wgt_v: Variant = ms_cfg.get("world_good_titles", null)
	if not (wgt_v is Dictionary) or (wgt_v as Dictionary).is_empty():
		_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.world_good_titles 須為非空 JSON 物件")
	else:
		var wgt: Dictionary = wgt_v as Dictionary
		for gid_k in wgt:
			if typeof(gid_k) != TYPE_STRING or String(gid_k).strip_edges().is_empty():
				_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.world_good_titles key 須為非空字串")
			elif typeof(wgt[gid_k]) != TYPE_STRING or String(wgt[gid_k]).strip_edges().is_empty():
				_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.world_good_titles.%s 須為非空字串" % String(gid_k))


static func _validate_rival_tycoon_w1a_int_bounds(d: Dictionary, prefix: String, issues: Array) -> void:
	if d.has("max_tramp_fleets"):
		var v: Variant = d["max_tramp_fleets"]
		if typeof(v) == TYPE_BOOL or typeof(v) != TYPE_INT or int(v) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "%s.max_tramp_fleets 須為 >= 0 整數" % prefix)
	if d.has("max_goods_per_dispatch"):
		var mg: Variant = d["max_goods_per_dispatch"]
		if typeof(mg) == TYPE_BOOL or typeof(mg) != TYPE_INT or int(mg) < 0:
			_push_issue(issues, CODE_RULE_INVALID, "%s.max_goods_per_dispatch 須為 >= 0 整數" % prefix)
	for pos_k in [
		"liner_review_interval_days",
		"liner_empty_loop_replan_threshold",
		"max_concurrent_shipbuilding_orders_per_rival",
		"initial_fleet_review_min_day_min",
		"initial_fleet_review_min_day_max",
	]:
		if d.has(pos_k):
			var pv: Variant = d[pos_k]
			if typeof(pv) == TYPE_BOOL or typeof(pv) != TYPE_INT or int(pv) < 1:
				_push_issue(issues, CODE_RULE_INVALID, "%s.%s 須為 >= 1 整數" % [prefix, pos_k])
	if d.has("initial_fleet_review_min_day_min") and d.has("initial_fleet_review_min_day_max"):
		var ir_min_v: Variant = d["initial_fleet_review_min_day_min"]
		var ir_max_v: Variant = d["initial_fleet_review_min_day_max"]
		if (
			typeof(ir_min_v) == TYPE_INT
			and typeof(ir_max_v) == TYPE_INT
			and int(ir_min_v) >= 1
			and int(ir_max_v) < int(ir_min_v)
		):
			_push_issue(issues, CODE_RULE_INVALID, "%s 須滿足 1 <= initial_fleet_review_min_day_min <= initial_fleet_review_min_day_max" % prefix)
	for nn_k in ["shipyard_queue_penalty_per_order", "shipyard_material_full_bonus"]:
		if d.has(nn_k):
			var nv: Variant = d[nn_k]
			if typeof(nv) == TYPE_BOOL or typeof(nv) != TYPE_INT or int(nv) < 0:
				_push_issue(issues, CODE_RULE_INVALID, "%s.%s 須為 >= 0 整數" % [prefix, nn_k])
	if d.has("shipyard_light_fallback_material_threshold_pct"):
		var pct_v: Variant = d["shipyard_light_fallback_material_threshold_pct"]
		if typeof(pct_v) == TYPE_BOOL or typeof(pct_v) != TYPE_INT or int(pct_v) < 0 or int(pct_v) > 100:
			_push_issue(issues, CODE_RULE_INVALID, "%s.shipyard_light_fallback_material_threshold_pct 須為介於 [0, 100] 之整數" % prefix)


static func _validate_rival_tycoon_profiles(rt_raw: Dictionary, issues: Array) -> void:
	if rt_raw.has("property_acquisition_enabled") and typeof(rt_raw["property_acquisition_enabled"]) != TYPE_BOOL:
		_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.property_acquisition_enabled 須為布林值")
	if rt_raw.has("forbid_acquiring_player_properties") and typeof(rt_raw["forbid_acquiring_player_properties"]) != TYPE_BOOL:
		_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.forbid_acquiring_player_properties 須為布林值")
	_validate_rival_tycoon_w1a_int_bounds(rt_raw, "rules.rival_tycoon", issues)

	var diff_presets_v: Variant = rt_raw.get("difficulty_presets", null)
	var tf_profiles_v: Variant = rt_raw.get("trade_fleet_profiles", null)
	var ind_profiles_v: Variant = rt_raw.get("industry_profiles", null)
	var pol_profiles_v: Variant = rt_raw.get("politics_profiles", null)

	if tf_profiles_v != null:
		if not (tf_profiles_v is Dictionary):
			_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.trade_fleet_profiles 須為 JSON 物件")
		else:
			var tf_profiles: Dictionary = tf_profiles_v as Dictionary
			for pid_v in tf_profiles:
				var pid: String = String(pid_v)
				var pv: Variant = tf_profiles[pid_v]
				if not (pv is Dictionary):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.trade_fleet_profiles.%s 須為 JSON 物件" % pid)
					continue
				var pd: Dictionary = pv as Dictionary
				var d_min_v: Variant = pd.get("port_dwell_min_ticks", 0)
				var d_max_v: Variant = pd.get("port_dwell_max_ticks", 0)
				if typeof(d_min_v) != TYPE_INT or typeof(d_max_v) != TYPE_INT or int(d_min_v) < 0 or int(d_max_v) < int(d_min_v):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.trade_fleet_profiles.%s 須滿足 0 <= port_dwell_min_ticks <= port_dwell_max_ticks" % pid)
				for req_pos in ["fleet_review_interval_days", "max_orders_per_review", "max_fleets_general", "max_fleets_wealthy", "max_ships_per_fleet"]:
					if pd.has(req_pos):
						var rv: Variant = pd[req_pos]
						if typeof(rv) != TYPE_INT or int(rv) < 1:
							_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.trade_fleet_profiles.%s.%s 須為 >= 1 整數" % [pid, req_pos])
				if typeof(pd.get("max_fleets_general", null)) == TYPE_INT and typeof(pd.get("max_fleets_wealthy", null)) == TYPE_INT:
					if int(pd["max_fleets_wealthy"]) < int(pd["max_fleets_general"]):
						_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.trade_fleet_profiles.%s max_fleets_wealthy 須 >= max_fleets_general" % pid)
				_validate_rival_tycoon_w1a_int_bounds(pd, "rules.rival_tycoon.trade_fleet_profiles.%s" % pid, issues)

	if ind_profiles_v != null:
		if not (ind_profiles_v is Dictionary):
			_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.industry_profiles 須為 JSON 物件")
		else:
			var ind_profiles: Dictionary = ind_profiles_v as Dictionary
			for pid_v in ind_profiles:
				var pid: String = String(pid_v)
				var pv: Variant = ind_profiles[pid_v]
				if not (pv is Dictionary):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.industry_profiles.%s 須為 JSON 物件" % pid)
					continue
				var pd: Dictionary = pv as Dictionary
				if pd.has("industrial_expansion_enabled") and typeof(pd["industrial_expansion_enabled"]) != TYPE_BOOL:
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.industry_profiles.%s.industrial_expansion_enabled 須為布林值" % pid)
				for req_nn in [
					"industrial_review_interval_days", "max_warehouses_general", "max_warehouses_wealthy",
					"greenfield_max_workshops_per_city", "max_industrial_liner_fleets_general", "max_industrial_liner_fleets_wealthy",
				]:
					if pd.has(req_nn):
						var rv: Variant = pd[req_nn]
						if typeof(rv) != TYPE_INT or int(rv) < 0:
							_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.industry_profiles.%s.%s 須為 >= 0 整數" % [pid, req_nn])
				_validate_rival_tycoon_w1a_int_bounds(pd, "rules.rival_tycoon.industry_profiles.%s" % pid, issues)

	if pol_profiles_v != null:
		if not (pol_profiles_v is Dictionary):
			_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.politics_profiles 須為 JSON 物件")
		else:
			var pol_profiles: Dictionary = pol_profiles_v as Dictionary
			for pid_v in pol_profiles:
				var pid: String = String(pid_v)
				var pv: Variant = pol_profiles[pid_v]
				if not (pv is Dictionary):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.politics_profiles.%s 須為 JSON 物件" % pid)
					continue
				var pd: Dictionary = pv as Dictionary
				for bk in ["ai_governor_allow_tariff_hike", "ai_governor_anti_rival_defense_enabled"]:
					if pd.has(bk) and typeof(pd[bk]) != TYPE_BOOL:
						_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.politics_profiles.%s.%s 須為布林值" % [pid, bk])
				var mr: Variant = pd.get("ai_governor_max_workshop_land_rent_mult", "")
				if mr != null and String(mr) != "":
					var m_res: Dictionary = WorldDataLoader.parse_exact_fraction(mr, "rival_tycoon.politics_profiles.%s.ai_governor_max_workshop_land_rent_mult" % pid)
					if not bool(m_res.get("ok", false)):
						_push_issue(issues, CODE_RULE_INVALID, String(m_res.get("error", "")))
					elif BigFrac.sign_of(m_res["value"]) <= 0:
						_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.politics_profiles.%s.ai_governor_max_workshop_land_rent_mult 須 > 0" % pid)

	if diff_presets_v != null:
		if not (diff_presets_v is Dictionary):
			_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.difficulty_presets 須為 JSON 物件")
		else:
			var diff_presets: Dictionary = diff_presets_v as Dictionary
			var def_dp: Variant = rt_raw.get("default_difficulty_preset", null)
			if def_dp != null and (typeof(def_dp) != TYPE_STRING or not diff_presets.has(String(def_dp))):
				_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.default_difficulty_preset 不在 difficulty_presets 中")
			for dpid_v in diff_presets:
				var dpid: String = String(dpid_v)
				var dpv: Variant = diff_presets[dpid_v]
				if not (dpv is Dictionary):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.difficulty_presets.%s 須為 JSON 物件" % dpid)
					continue
				var dpd: Dictionary = dpv as Dictionary
				if tf_profiles_v is Dictionary and not (tf_profiles_v as Dictionary).has(String(dpd.get("trade_fleet", ""))):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.difficulty_presets.%s.trade_fleet 無效" % dpid)
				if ind_profiles_v is Dictionary and not (ind_profiles_v as Dictionary).has(String(dpd.get("industry", ""))):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.difficulty_presets.%s.industry 無效" % dpid)
				if pol_profiles_v is Dictionary and not (pol_profiles_v as Dictionary).has(String(dpd.get("politics", ""))):
					_push_issue(issues, CODE_RULE_INVALID, "rules.rival_tycoon.difficulty_presets.%s.politics 無效" % dpid)


# ================================================================ 完整世界資料防呆檢核

## 對完整世界資料執行全套靜態防呆檢驗，回傳 [{code, severity, message}] 陣列（空表示通過）。
static func validate_world_data_detailed(bundle: Dictionary) -> Array:
	var issues: Array = []
	var rules: Dictionary = bundle["rules"]
	var one_bf: Array = BigFrac.one()

	var known_ship_ids: Dictionary = {}
	for st_v in bundle["ship_types"]:
		known_ship_ids[String((st_v as Dictionary)["ship_type_id"])] = true

	# 1. 全域規則邊界檢查
	_validate_rules(rules, issues, known_ship_ids)

	# 2. 貨物基本檢驗
	var goods_list: Array = bundle["goods"]
	if goods_list.is_empty():
		_push_issue(issues, CODE_GOOD_INVALID, "goods 不可為空")
	var goods_map: Dictionary = {}
	for g_v in goods_list:
		var g: Dictionary = g_v
		var gid: String = String(g["good_id"])
		if goods_map.has(gid):
			_push_issue(issues, CODE_GOOD_INVALID, "goods 重複編號：%s" % _fmt_repr(gid))
		else:
			goods_map[gid] = g
		if not WorldDataLoader.VALID_TIERS.has(int(g["tier"])):
			_push_issue(issues, CODE_GOOD_INVALID, "good %s: tier=%d 非法（僅允許 (1, 2, 3)）" % [_fmt_repr(gid), int(g["tier"])])
		if BigFrac.sign_of(g["base_price"]) <= 0:
			_push_issue(issues, CODE_GOOD_INVALID, "good %s: base_price 須 > 0" % _fmt_repr(gid))
		if BigFrac.sign_of(g["elasticity"]) <= 0:
			_push_issue(issues, CODE_GOOD_INVALID, "good %s: elasticity 須 > 0" % _fmt_repr(gid))
		if BigFrac.sign_of(g["cargo_space"]) <= 0:
			_push_issue(issues, CODE_GOOD_INVALID, "good %s: cargo_space 須 > 0" % _fmt_repr(gid))
		var floor_bf: Array = WorldDataLoader.good_resolved_floor(g, rules["default_floor_ratio_of_base"])
		var ceil_bf: Array = WorldDataLoader.good_resolved_ceiling(g, rules["default_ceiling_ratio_of_base"])
		if BigFrac.sign_of(floor_bf) < 0 or BigFrac.cmp(floor_bf, g["base_price"]) >= 0:
			_push_issue(issues, CODE_GOOD_INVALID, "good %s: floor=%s 須滿足 0 <= floor < base_price=%s" % [_fmt_repr(gid), _fmt_bf(floor_bf), _fmt_bf(g["base_price"])])
		if BigFrac.cmp(ceil_bf, g["base_price"]) <= 0:
			_push_issue(issues, CODE_GOOD_INVALID, "good %s: ceiling=%s 須 > base_price=%s" % [_fmt_repr(gid), _fmt_bf(ceil_bf), _fmt_bf(g["base_price"])])

	var active_goods: Dictionary = {}
	for g_v in goods_list:
		var g: Dictionary = g_v
		if bool(g["active_in_simulation"]):
			active_goods[String(g["good_id"])] = g
	if active_goods.is_empty():
		_push_issue(issues, CODE_GOOD_INVALID, "至少須有 1 種啟用中（active_in_simulation=true）的貨物")

	var ce: Dictionary = rules["city_expansion"]
	if rules.has("min_reference_rates_by_good") and rules["min_reference_rates_by_good"] is Dictionary:
		var mrr_map: Dictionary = rules["min_reference_rates_by_good"]
		for mrr_gid_v in mrr_map:
			var mrr_gid: String = String(mrr_gid_v)
			if not goods_map.has(mrr_gid):
				_push_issue(issues, CODE_RULE_INVALID, "rules.min_reference_rates_by_good 含未知貨物：%s" % _fmt_repr(mrr_gid))
			if BigFrac.sign_of(mrr_map[mrr_gid_v]) < 0:
				_push_issue(issues, CODE_RULE_INVALID, "rules.min_reference_rates_by_good[%s] 須 >= 0" % _fmt_repr(mrr_gid))
	if ce.has("band4_glut_exempt_goods") and ce["band4_glut_exempt_goods"] is Array:
		for eg_v in (ce["band4_glut_exempt_goods"] as Array):
			if typeof(eg_v) == TYPE_STRING:
				var eg_s: String = String(eg_v)
				if not eg_s.is_empty() and not goods_map.has(eg_s):
					_push_issue(issues, CODE_RULE_INVALID, "rules.city_expansion.band4_glut_exempt_goods 含未知貨物：%s" % _fmt_repr(eg_s))
	if rules.get("market_share_titles", null) is Dictionary:
		var ms_d: Dictionary = rules["market_share_titles"] as Dictionary
		var wgt_v: Variant = ms_d.get("world_good_titles", null)
		if wgt_v is Dictionary:
			var wgt_d: Dictionary = wgt_v as Dictionary
			for ag_v in _sorted_keys(active_goods):
				var ag_id: String = String(ag_v)
				if not wgt_d.has(ag_id) or typeof(wgt_d[ag_id]) != TYPE_STRING or String(wgt_d[ag_id]).strip_edges().is_empty():
					_push_issue(issues, CODE_RULE_INVALID, "rules.market_share_titles.world_good_titles 缺少啟用貨物封號：%s" % _fmt_repr(ag_id))
	var h_mats: Dictionary = ce["housing_build_materials"]
	for mat_gid_v in h_mats:
		var mat_gid: String = String(mat_gid_v)
		if not goods_map.has(mat_gid):
			_push_issue(issues, CODE_GOOD_INVALID, "city_expansion.housing_build_materials: 未知貨物 %s" % _fmt_repr(mat_gid))
		elif not active_goods.has(mat_gid):
			_push_issue(issues, CODE_GOOD_INVALID, "city_expansion.housing_build_materials: 不可使用未啟用貨物 %s" % _fmt_repr(mat_gid))
		if BigFrac.sign_of(h_mats[mat_gid_v]) <= 0:
			_push_issue(issues, CODE_GOOD_INVALID, "city_expansion.housing_build_materials[%s] 須 > 0" % _fmt_repr(mat_gid))

	var ws_mats_by_tier: Dictionary = ce["workshop_build_materials_by_tier"]
	for tier_v in ws_mats_by_tier:
		var mats: Dictionary = ws_mats_by_tier[tier_v]
		for mat_gid_v in mats:
			var mat_gid: String = String(mat_gid_v)
			if not goods_map.has(mat_gid):
				_push_issue(issues, CODE_GOOD_INVALID, "city_expansion.workshop_build_materials_by_tier[%d]: 未知貨物 %s" % [int(tier_v), _fmt_repr(mat_gid)])
			elif not active_goods.has(mat_gid):
				_push_issue(issues, CODE_GOOD_INVALID, "city_expansion.workshop_build_materials_by_tier[%d]: 不可使用未啟用貨物 %s" % [int(tier_v), _fmt_repr(mat_gid)])
			if BigFrac.sign_of(mats[mat_gid_v]) <= 0:
				_push_issue(issues, CODE_GOOD_INVALID, "city_expansion.workshop_build_materials_by_tier[%d][%s] 須 > 0" % [int(tier_v), _fmt_repr(mat_gid)])

	# 3. 配方基本檢驗與 DAG / B2 檢驗
	var recipes_map: Dictionary = {}
	var recipes_by_good: Dictionary = {}
	var recipes_list: Array = bundle["recipes"]
	for r_v in recipes_list:
		var r: Dictionary = r_v
		var rid: String = String(r["recipe_id"])
		var out_gid: String = String(r["output_good_id"])
		if recipes_map.has(rid):
			_push_issue(issues, CODE_RECIPE_INVALID, "recipes 重複編號：%s" % _fmt_repr(rid))
		else:
			recipes_map[rid] = r
		if not goods_map.has(out_gid):
			_push_issue(issues, CODE_RECIPE_INVALID, "recipe %s: 未知產出貨物 %s" % [_fmt_repr(rid), _fmt_repr(out_gid)])
			continue
		if not recipes_by_good.has(out_gid):
			recipes_by_good[out_gid] = []
		(recipes_by_good[out_gid] as Array).append(r)

		var out_good: Dictionary = goods_map[out_gid]
		var wc: int = int(r["worker_class"])
		var out_tier: int = int(out_good["tier"])
		if not Settlement.EMPLOYABLE_CLASSES.has(wc):
			_push_issue(issues, CODE_RECIPE_INVALID, "recipe %s: 工人階層 %s 不可參與就業" % [_fmt_repr(rid), Settlement.CLASS_VALUES[wc]])
		elif TIER_TO_WORKER_CLASS.has(out_tier) and wc != int(TIER_TO_WORKER_CLASS[out_tier]):
			_push_issue(issues, CODE_RECIPE_INVALID, "recipe %s: 工人階層 %s 與貨物層級 tier=%d 不符" % [_fmt_repr(rid), Settlement.CLASS_VALUES[wc], out_tier])
		if BigFrac.sign_of(r["output_per_worker_per_day"]) <= 0:
			_push_issue(issues, CODE_RECIPE_INVALID, "recipe %s: output_per_worker_per_day 須 > 0" % _fmt_repr(rid))

		var inputs: Dictionary = r["inputs_per_worker_per_day"]
		for inp_v in inputs:
			var inp_gid: String = String(inp_v)
			if not goods_map.has(inp_gid):
				_push_issue(issues, CODE_RECIPE_INVALID, "recipe %s: 未知原料 %s" % [_fmt_repr(rid), _fmt_repr(inp_gid)])
			elif bool(out_good["active_in_simulation"]) and not bool((goods_map[inp_gid] as Dictionary)["active_in_simulation"]):
				_push_issue(issues, CODE_RECIPE_INACTIVE_INPUT, "recipe %s: 啟用貨物 %s 不可依賴未啟用預留原料 %s" % [_fmt_repr(rid), _fmt_repr(out_gid), _fmt_repr(inp_gid)])
			if BigFrac.sign_of(inputs[inp_v]) <= 0:
				_push_issue(issues, CODE_RECIPE_INVALID, "recipe %s: 原料 %s 用量須 > 0" % [_fmt_repr(rid), _fmt_repr(inp_gid)])

	for gid_v in goods_map:
		var gid: String = String(gid_v)
		if not recipes_by_good.has(gid):
			_push_issue(issues, CODE_GOOD_NO_RECIPE, "good %s: 缺乏對應工坊生產配方" % _fmt_repr(gid))

	var topo: Dictionary = recipe_topo_sort(recipes_list, goods_map)
	var cyclic_goods: Array = topo["cyclic_goods"]
	if not cyclic_goods.is_empty():
		_push_issue(issues, CODE_RECIPE_CYCLE, "recipes 存在循環依賴：%s" % _fmt_str_list(cyclic_goods))
	else:
		var all_goods_have_recipe: bool = true
		for gid_v in goods_map:
			if not recipes_by_good.has(String(gid_v)):
				all_goods_have_recipe = false
				break
		var all_emp_have_wage: bool = true
		for cls in Settlement.EMPLOYABLE_CLASSES:
			if not (rules["wages_by_class"] as Dictionary).has(cls):
				all_emp_have_wage = false
				break
		if all_goods_have_recipe and all_emp_have_wage:
			var mc_res: Dictionary = compute_min_production_costs(bundle)
			if not mc_res["ok"]:
				for m in mc_res["issues"]:
					_push_issue(issues, CODE_RECIPE_INVALID, String(m))
			else:
				var min_costs: Dictionary = mc_res["costs"]
				for gid_v in goods_map:
					var gid: String = String(gid_v)
					var g: Dictionary = goods_map[gid]
					if not min_costs.has(gid):
						_push_issue(issues, CODE_B2_FLOOR_VIOLATION, "B2: 無法計算貨物 %s 之最低理論成本" % _fmt_repr(gid))
						continue
					var floor_bf: Array = WorldDataLoader.good_resolved_floor(g, rules["default_floor_ratio_of_base"])
					var min_cost: Array = min_costs[gid]
					if BigFrac.cmp(floor_bf, min_cost) >= 0:
						_push_issue(issues, CODE_B2_FLOOR_VIOLATION, "B2 刷錢風險：good %s 地板價 %s 不低於最低成本 %s" % [_fmt_repr(gid), _fmt_bf(floor_bf), _fmt_bf(min_cost)])
					if BigFrac.cmp(min_cost, g["base_price"]) >= 0:
						_push_issue(issues, CODE_MIN_COST_EXCEEDS_BASE, "good %s: 最低理論成本 %s 應低於基準價 %s" % [_fmt_repr(gid), _fmt_bf(min_cost), _fmt_bf(g["base_price"])])
				var pc_res: Dictionary = compute_base_price_processing_costs(bundle)
				if not pc_res["ok"]:
					for m in pc_res["issues"]:
						_push_issue(issues, CODE_RECIPE_INVALID, String(m))
				else:
					var proc_costs: Dictionary = pc_res["costs"]
					var margin_mult: Array = BigFrac.add(one_bf, rules["min_processing_base_margin_ratio"])
					for gid_v in goods_map:
						var gid: String = String(gid_v)
						var g: Dictionary = goods_map[gid]
						var has_inputs: bool = false
						for r_v in recipes_list:
							var r: Dictionary = r_v
							if String(r["output_good_id"]) == gid and not (r["inputs_per_worker_per_day"] as Dictionary).is_empty():
								has_inputs = true
								break
						if not has_inputs or not proc_costs.has(gid):
							continue
						var proc_cost: Array = proc_costs[gid]
						var req_price: Array = BigFrac.mul(proc_cost, margin_mult)
						if BigFrac.cmp(g["base_price"], req_price) < 0:
							_push_issue(
								issues,
								CODE_PROCESSING_MARGIN_LOW,
								"加工毛利不足：good %s 基準價 %s 低於所需最低基準價 %s（按原料基準價＋工資成本 %s）" % [
									_fmt_repr(gid), _fmt_bf(g["base_price"]), _fmt_bf(req_price), _fmt_bf(proc_cost)
								]
							)

	# 4. 消費階梯與「不雞生蛋」檢驗
	var cons: Dictionary = bundle["consumption"]
	var per_capita_tbl: Dictionary = cons["per_capita_daily"]
	var nec_pen_tbl: Dictionary = cons["necessity_shortage_penalties"]
	var bon_tbl: Dictionary = cons["consumer_good_bonuses"]
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var cname: String = Settlement.CLASS_VALUES[cls]
		if not per_capita_tbl.has(cls):
			_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.per_capita_daily 缺少階層 %s" % cname)
		if not nec_pen_tbl.has(cls):
			_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.necessity_shortage_penalties 缺少階層 %s" % cname)
		if not bon_tbl.has(cls):
			_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.consumer_good_bonuses 缺少階層 %s" % cname)

	for cls_v in per_capita_tbl:
		var cls: int = int(cls_v)
		var cname: String = Settlement.CLASS_VALUES[cls]
		var gmap: Dictionary = per_capita_tbl[cls_v]
		for gid_v in gmap:
			var gid: String = String(gid_v)
			if not goods_map.has(gid):
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.per_capita_daily[%s]: 未知貨物 %s" % [cname, _fmt_repr(gid)])
			elif not active_goods.has(gid):
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.per_capita_daily[%s]: 不可消耗未啟用預留貨物 %s" % [cname, _fmt_repr(gid)])
			if BigFrac.sign_of(gmap[gid_v]) < 0:
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.per_capita_daily[%s][%s] 不可為負" % [cname, _fmt_repr(gid)])

	var necessity_sets: Dictionary = {}
	var consumer_sets: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var cname: String = Settlement.CLASS_VALUES[cls]
		var pen_map: Dictionary = nec_pen_tbl.get(cls, {})
		var bon_map: Dictionary = bon_tbl.get(cls, {})
		var per_cap: Dictionary = per_capita_tbl.get(cls, {})
		var nec_set: Dictionary = {}
		var con_set: Dictionary = {}
		for gid_v in pen_map:
			var gid: String = String(gid_v)
			if not active_goods.has(gid):
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.necessity_shortage_penalties[%s]: 貨物 %s 不存在或未啟用" % [cname, _fmt_repr(gid)])
			if BigFrac.sign_of(pen_map[gid_v]) <= 0:
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.necessity_shortage_penalties[%s][%s] 須 > 0" % [cname, _fmt_repr(gid)])
			if not per_cap.has(gid) or BigFrac.sign_of(per_cap[gid]) <= 0:
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption[%s]: 必需品 %s 之每人每日消耗量須 > 0" % [cname, _fmt_repr(gid)])
			nec_set[gid] = true
		for gid_v in bon_map:
			var gid: String = String(gid_v)
			if not active_goods.has(gid):
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.consumer_good_bonuses[%s]: 貨物 %s 不存在或未啟用" % [cname, _fmt_repr(gid)])
			if BigFrac.sign_of(bon_map[gid_v]) <= 0:
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.consumer_good_bonuses[%s][%s] 須 > 0" % [cname, _fmt_repr(gid)])
			if not per_cap.has(gid) or BigFrac.sign_of(per_cap[gid]) <= 0:
				_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption[%s]: 消費品 %s 之每人每日消耗量須 > 0" % [cname, _fmt_repr(gid)])
			con_set[gid] = true
		var overlap: Array = []
		for gid_v in nec_set:
			if con_set.has(gid_v):
				overlap.append(String(gid_v))
		if not overlap.is_empty():
			overlap.sort()
			_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption[%s]: 貨物同時為必需品與消費品：%s" % [cname, _fmt_str_list(overlap)])
		necessity_sets[cls] = nec_set
		consumer_sets[cls] = con_set

		var union_goods: Dictionary = {}
		for g_k in nec_set:
			union_goods[g_k] = true
		for g_k in con_set:
			union_goods[g_k] = true
		for gid_v in _sorted_keys(union_goods):
			var gid: String = String(gid_v)
			var prod_recipes: Array = recipes_by_good.get(gid, [])
			var ok_class: bool = false
			for pr_v in prod_recipes:
				var r_wc: int = int((pr_v as Dictionary)["worker_class"])
				if int(CLASS_RANK[r_wc]) <= int(CLASS_RANK[cls]):
					ok_class = true
					break
			if not ok_class:
				_push_issue(issues, CODE_CHICKEN_AND_EGG, "違反不雞生蛋原則：階層 %s 所需貨物 %s 不可僅由高於本階層之工坊生產" % [cname, _fmt_repr(gid)])

	if not (consumer_sets.get(Settlement.ResidentClass.RICH, {}) as Dictionary).is_empty():
		_push_issue(issues, CODE_CONSUMPTION_INVALID, "consumption.consumer_good_bonuses[rich] 必須為空（富人無額外消費品）")

	for cls in [Settlement.ResidentClass.POOR, Settlement.ResidentClass.MIDDLE, Settlement.ResidentClass.ELITE]:
		var cname: String = Settlement.CLASS_VALUES[cls]
		var bon_map: Dictionary = bon_tbl.get(cls, {})
		var bonus_sum: Array = BigFrac.zero()
		for gid_v in bon_map:
			bonus_sum = BigFrac.add(bonus_sum, bon_map[gid_v])
		if BigFrac.cmp(BigFrac.add(rules["base_cap"], bonus_sum), rules["sat_max"]) < 0:
			_push_issue(issues, CODE_CONSUMPTION_INVALID, "階層 %s 消費品加成總和不足以達到滿意度上限：base_cap(%s) + bonus(%s) < sat_max(%s)" % [
				cname, _fmt_bf(rules["base_cap"]), _fmt_bf(bonus_sum), _fmt_bf(rules["sat_max"])
			])

	var ladder_pairs: Array = [
		[Settlement.ResidentClass.POOR, Settlement.ResidentClass.MIDDLE],
		[Settlement.ResidentClass.MIDDLE, Settlement.ResidentClass.ELITE],
		[Settlement.ResidentClass.ELITE, Settlement.ResidentClass.RICH],
	]
	for pair_v in ladder_pairs:
		var lower_cls: int = int((pair_v as Array)[0])
		var upper_cls: int = int((pair_v as Array)[1])
		var upper_nec: Dictionary = necessity_sets[upper_cls]
		var missing: Array = []
		for gid_v in necessity_sets[lower_cls]:
			if not upper_nec.has(gid_v):
				missing.append(String(gid_v))
		for gid_v in consumer_sets[lower_cls]:
			if not upper_nec.has(gid_v) and not missing.has(String(gid_v)):
				missing.append(String(gid_v))
		if not missing.is_empty():
			missing.sort()
			_push_issue(issues, CODE_CONSUMPTION_LADDER_BROKEN, "消費階梯斷鏈：%s 必需品未包含 %s 之全部必需品與消費品，缺少：%s" % [
				Settlement.CLASS_VALUES[upper_cls], Settlement.CLASS_VALUES[lower_cls], _fmt_str_list(missing)
			])

	# 5. 船型定位、吃水、兩段水手與建造材料規則檢驗
	var ships_list: Array = bundle["ship_types"]
	if ships_list.is_empty():
		_push_issue(issues, CODE_SHIP_INVALID, "ships.ship_types 不可為空")
	var ship_types_by_id: Dictionary = {}
	var has_sb_rules: bool = rules.get("shipbuilding", null) != null
	var fe_rules: Variant = rules.get("trader_fleet_expansion", null)
	var hw_rules: Variant = rules.get("hull_wear_repair", null)
	for st_v in ships_list:
		var st: Dictionary = st_v
		var sid: String = String(st["ship_type_id"])
		if ship_types_by_id.has(sid):
			_push_issue(issues, CODE_SHIP_INVALID, "ships 重複船型編號：%s" % _fmt_repr(sid))
		else:
			ship_types_by_id[sid] = st
		if st.get("tier", null) != null and not WorldDataLoader.VALID_TIERS.has(int(st["tier"])):
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: tier=%s 非法" % [_fmt_repr(sid), str(st["tier"])])
		var srole: String = String(st["ship_role"])
		if Fleet.SHIP_ROLE_VALUES.find(srole) < 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: 非法船型角色 %s" % [_fmt_repr(sid), _fmt_repr(srole)])
		var sdraft: String = String(st["draft_class"])
		if Fleet.DRAFT_CLASS_VALUES.find(sdraft) < 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: 非法吃水等級 %s" % [_fmt_repr(sid), _fmt_repr(sdraft)])
		if BigFrac.sign_of(st["speed_cells_per_tick"]) <= 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: speed_cells_per_tick 須 > 0" % _fmt_repr(sid))
		if BigFrac.sign_of(st["cargo_capacity"]) <= 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: cargo_capacity 須 > 0" % _fmt_repr(sid))
		if int(st["min_crew"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: min_crew 須 >= 1" % _fmt_repr(sid))
		if int(st["standard_crew"]) < int(st["min_crew"]):
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: standard_crew (%d) 不可低於 min_crew (%d)" % [_fmt_repr(sid), int(st["standard_crew"]), int(st["min_crew"])])
		if int(st["max_crew"]) < int(st["standard_crew"]):
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: max_crew (%d) 不可低於 standard_crew (%d)" % [_fmt_repr(sid), int(st["max_crew"]), int(st["standard_crew"])])
		if BigFrac.sign_of(st["max_hull"]) <= 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: max_hull 須 > 0" % _fmt_repr(sid))
		elif hw_rules != null:
			var hull_scaled: Array = BigFrac.mul(st["max_hull"], BigFrac.from_int(int((hw_rules as Dictionary)["hull_scale"])))
			if not BigInt.eq(hull_scaled[BF_DEN], BigInt.from_int(1)) or BigInt.sign_of(hull_scaled[BF_NUM]) <= 0:
				_push_issue(issues, CODE_SHIP_INVALID, "ship %s: max_hull * hull_scale 須為正整數" % _fmt_repr(sid))
		if BigFrac.sign_of(st["base_wear_rate_per_sailing_day"]) < 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: base_wear_rate_per_sailing_day 須 >= 0" % _fmt_repr(sid))
		if BigFrac.sign_of(st["rough_sea_wear_factor"]) < 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: rough_sea_wear_factor 須 >= 0" % _fmt_repr(sid))
		if BigFrac.sign_of(st["repair_cost_multiplier"]) <= 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: repair_cost_multiplier 須 > 0" % _fmt_repr(sid))
		if BigFrac.sign_of(st["deterrence_rating"]) < 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: deterrence_rating 須 >= 0" % _fmt_repr(sid))
		if BigFrac.sign_of(st["boarding_mult"]) <= 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: boarding_mult 須 > 0" % _fmt_repr(sid))
		if int(st["cannons"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: cannons 須 >= 0" % _fmt_repr(sid))

		var eff_px: Array = WorldDataLoader.ship_effective_reference_price(st)
		if BigFrac.sign_of(st["reference_price"]) < 0 or BigFrac.sign_of(st["base_price"]) < 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: reference_price / base_price 不可為負" % _fmt_repr(sid))
		elif BigFrac.sign_of(st["reference_price"]) > 0 and BigFrac.sign_of(st["base_price"]) > 0 and not BigFrac.eq(st["reference_price"], st["base_price"]):
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: reference_price (%s) 與 base_price (%s) 不一致" % [_fmt_repr(sid), _fmt_bf(st["reference_price"]), _fmt_bf(st["base_price"])])
		elif BigFrac.sign_of(eff_px) <= 0:
			_push_issue(issues, CODE_SHIP_INVALID, "ship %s: reference_price 須 > 0" % _fmt_repr(sid))
		elif fe_rules != null and ((fe_rules as Dictionary)["ship_purchase_cost_by_type"] as Dictionary).has(sid):
			var exp_cost: Array = ((fe_rules as Dictionary)["ship_purchase_cost_by_type"] as Dictionary)[sid]
			if not BigFrac.eq(eff_px, exp_cost):
				_push_issue(issues, CODE_SHIP_INVALID, "ship %s: reference_price (%s) 與 fleet_expansion.ship_purchase_cost_by_type (%s) 不一致" % [_fmt_repr(sid), _fmt_bf(eff_px), _fmt_bf(exp_cost)])

		var bmats: Dictionary = st["build_materials"]
		for mg_v in bmats:
			var mg: String = String(mg_v)
			if not goods_map.has(mg):
				_push_issue(issues, CODE_SHIP_INVALID, "ship %s: 未知造船材料 %s" % [_fmt_repr(sid), _fmt_repr(mg)])
			if BigFrac.sign_of(bmats[mg_v]) <= 0:
				_push_issue(issues, CODE_SHIP_INVALID, "ship %s: 造船材料 %s 數量須 > 0" % [_fmt_repr(sid), _fmt_repr(mg)])

		if srole == Fleet.ROLE_PIRATE_EXCLUSIVE and bool(st["buildable"]):
			_push_issue(issues, CODE_SHIP_PIRATE_BUILDABLE, "ship %s: 海盜專屬船型須設 buildable=false" % _fmt_repr(sid))
		if int(st["build_days"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_SHIP_BUILD_DAYS_INVALID, "ship %s: build_days 須 >= 0" % _fmt_repr(sid))
		if not bool(st["buildable"]) and int(st["build_days"]) != 0:
			_push_issue(issues, CODE_SHIP_BUILD_DAYS_INVALID, "不可建造船型 %s 之 build_days 須為 0" % _fmt_repr(sid))
		if bool(st["buildable"]):
			if has_sb_rules and int(st["build_days"]) < MIN_POSITIVE_INT:
				_push_issue(issues, CODE_SHIP_BUILD_DAYS_INVALID, "可建造船型 %s 不可缺少或低於 1 天 build_days" % _fmt_repr(sid))
			if bmats.is_empty():
				_push_issue(issues, CODE_SHIP_INVALID, "可建造船型 %s 不可缺少 build_materials" % _fmt_repr(sid))
			var cannons_i: int = int(st["cannons"])
			if cannons_i > 0:
				var mat_cannon: Variant = bmats.get(WorldDataLoader.CANNON_GOOD_ID, null)
				if mat_cannon == null or not BigFrac.eq(mat_cannon as Array, BigFrac.from_int(cannons_i)):
					var mc_str: String = "None" if mat_cannon == null else _fmt_bf(mat_cannon as Array)
					_push_issue(issues, CODE_SHIP_CANNON_MISMATCH, "火炮船型 %s 造船材料 %s=%s 須等於 cannons=%d" % [_fmt_repr(sid), _fmt_repr(WorldDataLoader.CANNON_GOOD_ID), mc_str, cannons_i])
			elif bmats.has(WorldDataLoader.CANNON_GOOD_ID):
				_push_issue(issues, CODE_SHIP_CANNON_MISMATCH, "無炮船型 %s (cannons=0) 材料不可包含 %s" % [_fmt_repr(sid), _fmt_repr(WorldDataLoader.CANNON_GOOD_ID)])
		if srole == Fleet.ROLE_WARSHIP and int(st["cannons"]) <= 0 and BigFrac.cmp(st["boarding_mult"], one_bf) <= 0:
			_push_issue(issues, CODE_SHIP_WARSHIP_NO_COMBAT, "戰艦船型 %s 須具備 cannons > 0 或 boarding_mult > 1" % _fmt_repr(sid))

	# 6. 政權、海圖節點、航道與強連通檢驗
	var wm: Dictionary = bundle["world_map"]
	if (wm["governments"] as Array).is_empty():
		_push_issue(issues, CODE_MAP_INVALID, "world_map.governments 不可為空")
	var gov_ids: Dictionary = {}
	for gov_v in wm["governments"]:
		var gov: Dictionary = gov_v
		var gid: String = String(gov["gov_id"])
		if gov_ids.has(gid):
			_push_issue(issues, CODE_MAP_INVALID, "world_map.governments 重複編號：%s" % _fmt_repr(gid))
		else:
			gov_ids[gid] = true
		if BigFrac.sign_of(gov["default_trade_tax_rate"]) < 0:
			_push_issue(issues, CODE_MAP_INVALID, "government %s: default_trade_tax_rate 須 >= 0" % _fmt_repr(gid))

	var node_map: Dictionary = {}
	for node_v in wm["nodes"]:
		var node: Dictionary = node_v
		var nid: String = String(node["node_id"])
		if node_map.has(nid):
			_push_issue(issues, CODE_MAP_INVALID, "world_map.nodes 重複編號：%s" % _fmt_repr(nid))
		else:
			node_map[nid] = node

	var adj: Dictionary = {}
	for nid_v in node_map:
		adj[String(nid_v)] = []
	var directed_edges: Dictionary = {}
	for lane_v in wm["lanes"]:
		var lane: Dictionary = lane_v
		var fn: String = String(lane["from_node_id"])
		var tn: String = String(lane["to_node_id"])
		if not node_map.has(fn):
			_push_issue(issues, CODE_MAP_INVALID, "lane 起點未知：%s" % _fmt_repr(fn))
			continue
		if not node_map.has(tn):
			_push_issue(issues, CODE_MAP_INVALID, "lane 終點未知：%s" % _fmt_repr(tn))
			continue
		if fn == tn:
			_push_issue(issues, CODE_MAP_INVALID, "lane 禁止自環：%s" % _fmt_repr(fn))
			continue
		if BigFrac.sign_of(lane["distance_cells"]) <= 0:
			_push_issue(issues, CODE_MAP_INVALID, "lane (%s->%s) distance_cells 須 > 0" % [fn, tn])
		if BigFrac.sign_of(lane["sea_condition_wear_mult"]) < 0:
			_push_issue(issues, CODE_MAP_INVALID, "lane (%s->%s) sea_condition_wear_mult 須 >= 0" % [fn, tn])
		var pairs: Array = [[fn, tn]]
		if bool(lane["bidirectional"]):
			pairs.append([tn, fn])
		for pair_v in pairs:
			var u: String = String((pair_v as Array)[0])
			var v: String = String((pair_v as Array)[1])
			var ekey: String = "%s%s%s" % [u, KEY_SEP, v]
			if directed_edges.has(ekey):
				_push_issue(issues, CODE_MAP_INVALID, "lane 重複有向邊：%s -> %s" % [_fmt_repr(u), _fmt_repr(v)])
			else:
				directed_edges[ekey] = true
				(adj[u] as Array).append(v)

	# 7. 城市、港口一一對應、人口/床位/工坊、全圖強連通與啟用貨物全覆蓋
	var cities_list: Array = wm["cities"]
	if cities_list.is_empty():
		_push_issue(issues, CODE_CITY_INVALID, "world_map.cities 不可為空")
	var city_ids: Dictionary = {}
	var housing_ids_global: Dictionary = {}
	var workshop_ids_global: Dictionary = {}
	var produced_active_goods: Dictionary = {}
	var std_ws_workers: Dictionary = rules["standard_workshop_max_workers_by_tier"]

	for city_v in cities_list:
		var city: Dictionary = city_v
		var cid: String = String(city["city_id"])
		if city_ids.has(cid):
			_push_issue(issues, CODE_CITY_INVALID, "world_map.cities 重複城市編號：%s" % _fmt_repr(cid))
		else:
			city_ids[cid] = true
		if not gov_ids.has(String(city["gov_id"])):
			_push_issue(issues, CODE_CITY_INVALID, "city %s: 未知政權 %s" % [_fmt_repr(cid), _fmt_repr(String(city["gov_id"]))])
		if BigFrac.sign_of(city["trade_tax_rate"]) < 0:
			_push_issue(issues, CODE_CITY_INVALID, "city %s: trade_tax_rate 須 >= 0" % _fmt_repr(cid))
		if city.get("city_trade_tax_share", null) != null:
			var cts: Array = city["city_trade_tax_share"]
			if BigFrac.sign_of(cts) < 0 or BigFrac.cmp(cts, one_bf) > 0:
				_push_issue(issues, CODE_CITY_INVALID, "city %s: city_trade_tax_share 須介於 [0, 1]" % _fmt_repr(cid))
		if city.get("initial_cash", null) != null and BigFrac.sign_of(city["initial_cash"]) < 0:
			_push_issue(issues, CODE_CITY_INVALID, "city %s: initial_cash 不可為負" % _fmt_repr(cid))
		if city.get("governor_account", null) != null:
			var raw_ga: String = String(city["governor_account"]).strip_edges()
			if raw_ga.is_empty():
				_push_issue(issues, CODE_CITY_INVALID, "city %s: governor_account 不可為空白字串" % _fmt_repr(cid))
			else:
				var colon_idx: int = raw_ga.find(":")
				if colon_idx >= 0:
					var ga_type_str: String = raw_ga.substr(0, colon_idx)
					var ga_eid: String = raw_ga.substr(colon_idx + 1)
					if Ledger.ACCOUNT_TYPE_VALUES.find(ga_type_str) < 0:
						_push_issue(issues, CODE_CITY_INVALID, "city %s: governor_account 未知帳戶類型 %s" % [_fmt_repr(cid), _fmt_repr(ga_type_str)])
					else:
						var p_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
						var t_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
						if ga_type_str != p_str and ga_type_str != t_str:
							_push_issue(issues, CODE_CITY_INVALID, "city %s: governor_account 僅限 PLAYER 或 TRADER，不可為 %s" % [_fmt_repr(cid), ga_type_str])
						if ga_eid.is_empty():
							_push_issue(issues, CODE_CITY_INVALID, "city %s: governor_account entity_id 不可為空" % _fmt_repr(cid))

		if city.get("shipyard", null) != null:
			var sy: Dictionary = city["shipyard"]
			var otype: String = String(sy["owner_account_type"])
			var allowed_sy_types: Array[String] = [
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL],
			]
			if not allowed_sy_types.has(otype):
				_push_issue(issues, CODE_CITY_INVALID, "city %s.shipyard: 非法業主帳戶類型 %s" % [_fmt_repr(cid), _fmt_repr(otype)])
			if String(sy["owner_entity_id"]).is_empty():
				_push_issue(issues, CODE_CITY_INVALID, "city %s.shipyard: owner_entity_id 不可為空" % _fmt_repr(cid))
			if sy["price_multiplier"] != null and BigFrac.sign_of(sy["price_multiplier"]) <= 0:
				_push_issue(issues, CODE_CITY_INVALID, "city %s.shipyard: price_multiplier 須 > 0" % _fmt_repr(cid))
			if sy["speed_multiplier"] != null and BigFrac.sign_of(sy["speed_multiplier"]) <= 0:
				_push_issue(issues, CODE_CITY_INVALID, "city %s.shipyard: speed_multiplier 須 > 0" % _fmt_repr(cid))
			if hw_rules != null:
				var hw_d: Dictionary = hw_rules
				var cs: Array = hw_d["default_city_revenue_share"] if sy["city_revenue_share"] == null else sy["city_revenue_share"]
				var gs: Array = hw_d["default_gov_revenue_share"] if sy["gov_revenue_share"] == null else sy["gov_revenue_share"]
				var ms: Array = hw_d["default_mars_revenue_share"] if sy["mars_revenue_share"] == null else sy["mars_revenue_share"]
				var ds: Array = hw_d["default_dockyard_revenue_share"] if sy["dockyard_revenue_share"] == null else sy["dockyard_revenue_share"]
				var any_bad: bool = false
				for s in [cs, gs, ms, ds]:
					if BigFrac.sign_of(s) < 0 or BigFrac.cmp(s, one_bf) > 0:
						any_bad = true
						break
				var sum_sy: Array = BigFrac.add(BigFrac.add(cs, gs), BigFrac.add(ms, ds))
				if any_bad or not BigFrac.eq(sum_sy, one_bf):
					_push_issue(issues, CODE_CITY_INVALID, "city %s.shipyard: 四方修船分流比例須皆在 [0, 1] 且總和為 1" % _fmt_repr(cid))

		if HarborLighterage.DEPTH_VALUES.find(String(city["harbor_depth"])) < 0:
			_push_issue(issues, CODE_CITY_INVALID, "city %s: 非法港口水深 %s" % [_fmt_repr(cid), _fmt_repr(String(city["harbor_depth"]))])

		if city.get("lighterage", null) != null:
			var lt: Dictionary = city["lighterage"]
			var lt_otype: String = String(lt["owner_account_type"])
			var allowed_lt_types: Array[String] = [
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.LIGHTERAGE],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER],
				Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL],
			]
			if not allowed_lt_types.has(lt_otype):
				_push_issue(issues, CODE_CITY_INVALID, "city %s.lighterage: 非法業主帳戶類型 %s" % [_fmt_repr(cid), _fmt_repr(lt_otype)])
			if String(lt["owner_entity_id"]).is_empty():
				_push_issue(issues, CODE_CITY_INVALID, "city %s.lighterage: owner_entity_id 不可為空" % _fmt_repr(cid))
			if rules.get("harbor_lighterage", null) != null:
				var hl_d: Dictionary = rules["harbor_lighterage"]
				var lt_ls: Array = hl_d["default_lighterage_revenue_share"] if lt["lighterage_revenue_share"] == null else lt["lighterage_revenue_share"]
				var lt_cs: Array = hl_d["default_city_revenue_share"] if lt["city_revenue_share"] == null else lt["city_revenue_share"]
				var lt_gs: Array = hl_d["default_gov_revenue_share"] if lt["gov_revenue_share"] == null else lt["gov_revenue_share"]
				var lt_ms: Array = hl_d["default_mars_revenue_share"] if lt["mars_revenue_share"] == null else lt["mars_revenue_share"]
				var any_lt_bad: bool = false
				for s in [lt_ls, lt_cs, lt_gs, lt_ms]:
					if BigFrac.sign_of(s) < 0 or BigFrac.cmp(s, one_bf) > 0:
						any_lt_bad = true
						break
				var sum_lt: Array = BigFrac.add(BigFrac.add(lt_ls, lt_cs), BigFrac.add(lt_gs, lt_ms))
				if any_lt_bad or not BigFrac.eq(sum_lt, one_bf):
					_push_issue(issues, CODE_CITY_INVALID, "city %s.lighterage: 四方駁船分流比例須皆在 [0, 1] 且總和為 1" % _fmt_repr(cid))

		var specs: Array = city["specialty_goods"]
		if specs.is_empty():
			_push_issue(issues, CODE_CITY_INVALID, "city %s: specialty_goods 不可為空" % _fmt_repr(cid))
		var seen_specs: Dictionary = {}
		for sg_v in specs:
			var sg: String = String(sg_v)
			if seen_specs.has(sg):
				_push_issue(issues, CODE_CITY_INVALID, "city %s: 特產重複 %s" % [_fmt_repr(cid), _fmt_repr(sg)])
			seen_specs[sg] = true
			if not goods_map.has(sg):
				_push_issue(issues, CODE_CITY_INVALID, "city %s: 未知特產貨物 %s" % [_fmt_repr(cid), _fmt_repr(sg)])

		var init_pops: Dictionary = city["initial_populations"]
		var total_pop: int = 0
		for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
			var cnt: int = int(init_pops.get(cls, 0))
			if cnt < MIN_NON_NEG_INT:
				_push_issue(issues, CODE_CITY_INVALID, "city %s: 階層 %s 初始人口不可為負" % [_fmt_repr(cid), Settlement.CLASS_VALUES[cls]])
			total_pop += cnt

		var h_blds: Array = city["housing_buildings"]
		if h_blds.is_empty():
			_push_issue(issues, CODE_CITY_INVALID, "city %s: 至少須有一棟住宅建築" % _fmt_repr(cid))
		var total_beds: int = 0
		var std_housing_beds: int = int(ce["housing_standard_beds"])
		for hb_v in h_blds:
			var hb: Dictionary = hb_v
			var bid: String = String(hb["building_id"])
			if housing_ids_global.has(bid):
				_push_issue(issues, CODE_CITY_INVALID, "住宅建築重複編號：%s" % _fmt_repr(bid))
			housing_ids_global[bid] = true
			if int(hb["beds"]) < MIN_NON_NEG_INT:
				_push_issue(issues, CODE_CITY_INVALID, "city %s 住宅 %s: beds 不可為負" % [_fmt_repr(cid), _fmt_repr(bid)])
			elif int(hb["beds"]) != std_housing_beds:
				_push_issue(issues, CODE_CITY_INVALID, "city %s 住宅 %s: beds=%d 必須等於標準床位 %d" % [_fmt_repr(cid), _fmt_repr(bid), int(hb["beds"]), std_housing_beds])
			total_beds += int(hb["beds"])
		if total_pop > total_beds:
			_push_issue(issues, CODE_CITY_OVERPOPULATION, "city %s: 初始總人口 %d 超過總床位 %d" % [_fmt_repr(cid), total_pop, total_beds])

		var workers_by_class: Dictionary = {}
		for ws_v in city["workshops"]:
			var ws: Dictionary = ws_v
			var wid: String = String(ws["workshop_id"])
			var w_rid: String = String(ws["recipe_id"])
			if workshop_ids_global.has(wid):
				_push_issue(issues, CODE_CITY_INVALID, "工坊重複編號：%s" % _fmt_repr(wid))
			workshop_ids_global[wid] = true
			if not recipes_map.has(w_rid):
				_push_issue(issues, CODE_CITY_INVALID, "city %s 工坊 %s: 未知配方 %s" % [_fmt_repr(cid), _fmt_repr(wid), _fmt_repr(w_rid)])
				continue
			var recipe: Dictionary = recipes_map[w_rid]
			var out_gid: String = String(recipe["output_good_id"])
			if goods_map.has(out_gid):
				var ws_out_good: Dictionary = goods_map[out_gid]
				if not bool(ws_out_good["active_in_simulation"]):
					_push_issue(issues, CODE_CITY_INVALID, "city %s 工坊 %s: 不可啟用預留貨物 %s 之工坊" % [_fmt_repr(cid), _fmt_repr(wid), _fmt_repr(out_gid)])
				else:
					produced_active_goods[out_gid] = true
			var max_w: int = int(ws["max_workers"])
			var act_w: int = int(ws["active_workers"])
			if max_w < MIN_POSITIVE_INT:
				_push_issue(issues, CODE_CITY_INVALID, "city %s 工坊 %s: max_workers 須 >= 1" % [_fmt_repr(cid), _fmt_repr(wid)])
			elif goods_map.has(out_gid) and std_ws_workers.has(int((goods_map[out_gid] as Dictionary)["tier"])):
				var g_tier: int = int((goods_map[out_gid] as Dictionary)["tier"])
				var std_max: int = int(std_ws_workers[g_tier])
				if max_w != std_max:
					_push_issue(issues, CODE_CITY_INVALID, "city %s 工坊 %s: 第 %d 級標準工坊滿編須為 %d 人，實際為 %d" % [_fmt_repr(cid), _fmt_repr(wid), g_tier, std_max, max_w])
			if act_w < MIN_NON_NEG_INT or act_w > max_w:
				_push_issue(issues, CODE_CITY_INVALID, "city %s 工坊 %s: active_workers=%d 須介於 [0, %d]" % [_fmt_repr(cid), _fmt_repr(wid), act_w, max_w])
			var r_wc: int = int(recipe["worker_class"])
			workers_by_class[r_wc] = int(workers_by_class.get(r_wc, 0)) + act_w

		for cls_v in workers_by_class:
			var cls: int = int(cls_v)
			var employed: int = int(workers_by_class[cls_v])
			var pop_cls: int = int(init_pops.get(cls, 0))
			if employed > pop_cls:
				_push_issue(issues, CODE_CITY_OVEREMPLOYMENT, "city %s: %s 在職人數 %d 超過初始人口 %d" % [_fmt_repr(cid), Settlement.CLASS_VALUES[cls], employed, pop_cls])

		var init_stocks: Dictionary = city["initial_stocks"]
		for gid_v in init_stocks:
			var gid: String = String(gid_v)
			if not active_goods.has(gid):
				_push_issue(issues, CODE_CITY_INVALID, "city %s: 初始庫存包含未知或未啟用貨物 %s" % [_fmt_repr(cid), _fmt_repr(gid)])
			if BigFrac.sign_of(init_stocks[gid_v]) < 0:
				_push_issue(issues, CODE_CITY_INVALID, "city %s: 初始庫存 %s 不可為負" % [_fmt_repr(cid), _fmt_repr(gid)])

	var port_ids: Dictionary = {}
	for nid_v in node_map:
		var node: Dictionary = node_map[nid_v]
		if String(node["node_type"]) == SeaChart.NODE_PORT:
			port_ids[String(nid_v)] = true

	var missing_in_cities: Array = []
	for pid_v in port_ids:
		if not city_ids.has(pid_v):
			missing_in_cities.append(String(pid_v))
	var missing_in_ports: Array = []
	for cid_v in city_ids:
		if not port_ids.has(cid_v):
			missing_in_ports.append(String(cid_v))
	if not missing_in_cities.is_empty():
		missing_in_cities.sort()
		_push_issue(issues, CODE_MAP_INVALID, "海圖 PORT 節點未在 cities 中定義：%s" % _fmt_str_list(missing_in_cities))
	if not missing_in_ports.is_empty():
		missing_in_ports.sort()
		_push_issue(issues, CODE_MAP_INVALID, "cities 未在海圖中註冊為 PORT 節點：%s" % _fmt_str_list(missing_in_ports))

	if port_ids.size() > 1:
		var sorted_ports: Array = _sorted_keys(port_ids)
		for orig_v in sorted_ports:
			var origin: String = String(orig_v)
			var visited: Dictionary = {origin: true}
			var q: Array = [origin]
			while not q.is_empty():
				var cur: String = String(q.pop_front())
				for nxt_v in adj.get(cur, []):
					var nxt: String = String(nxt_v)
					if not visited.has(nxt):
						visited[nxt] = true
						q.append(nxt)
			var unreachable: Array = []
			for pid_v in sorted_ports:
				if not visited.has(pid_v):
					unreachable.append(String(pid_v))
			if not unreachable.is_empty():
				_push_issue(issues, CODE_SEA_CHART_DISCONNECTED, "海圖連通性失敗：港口 %s 無法航達 %s" % [_fmt_repr(origin), _fmt_str_list(unreachable)])

	var unproduced: Array = []
	for gid_v in active_goods:
		if not produced_active_goods.has(gid_v):
			unproduced.append(String(gid_v))
	if not unproduced.is_empty():
		unproduced.sort()
		_push_issue(issues, CODE_ACTIVE_GOOD_UNPRODUCED, "全海圖缺乏工坊生產以下啟用貨物：%s" % _fmt_str_list(unproduced))

	# 8. 散商與船隊初始化檢驗
	var trader_ids: Dictionary = {}
	var fleet_ids: Dictionary = {}
	var ship_ids: Dictionary = {}
	for tr_v in wm["traders"]:
		var tr: Dictionary = tr_v
		var tid: String = String(tr["trader_id"])
		if trader_ids.has(tid):
			_push_issue(issues, CODE_TRADER_INVALID, "world_map.traders 重複編號：%s" % _fmt_repr(tid))
		trader_ids[tid] = true
		var arch: String = String(tr["archetype"])
		if TraderAdvisor.ALL_ARCHETYPES.find(arch) < 0:
			_push_issue(issues, CODE_TRADER_INVALID, "trader %s: 非法流派 %s" % [_fmt_repr(tid), _fmt_repr(arch)])
		if BigFrac.sign_of(tr["initial_cash"]) < 0:
			_push_issue(issues, CODE_TRADER_INVALID, "trader %s: initial_cash 不可為負" % _fmt_repr(tid))
		for fl_v in tr["fleets"]:
			var fl: Dictionary = fl_v
			var fid: String = String(fl["fleet_id"])
			if fleet_ids.has(fid):
				_push_issue(issues, CODE_TRADER_INVALID, "world_map.traders 重複船隊編號：%s" % _fmt_repr(fid))
			fleet_ids[fid] = true
			var hp: String = String(fl["home_port_id"])
			if not port_ids.has(hp):
				_push_issue(issues, CODE_TRADER_INVALID, "fleet %s: 未知母港 %s" % [_fmt_repr(fid), _fmt_repr(hp)])
			var fl_ships: Array = fl["ships"]
			if fl_ships.is_empty():
				_push_issue(issues, CODE_TRADER_INVALID, "fleet %s: 船隊至少須包含 1 艘船" % _fmt_repr(fid))
			for sh_v in fl_ships:
				var sh: Dictionary = sh_v
				var sh_id: String = String(sh["ship_id"])
				var st_id: String = String(sh["ship_type_id"])
				if ship_ids.has(sh_id):
					_push_issue(issues, CODE_TRADER_INVALID, "world_map.traders 重複船隻編號：%s" % _fmt_repr(sh_id))
				ship_ids[sh_id] = true
				if not ship_types_by_id.has(st_id):
					_push_issue(issues, CODE_TRADER_INVALID, "ship %s: 未知船型 %s" % [_fmt_repr(sh_id), _fmt_repr(st_id)])
				else:
					var sh_spec: Dictionary = ship_types_by_id[st_id]
					var sh_buildable: bool = bool(sh_spec["buildable"])
					var sh_role: String = String(sh_spec["ship_role"])
					if not sh_buildable or Fleet.AI_MERCHANT_SHIP_ROLES.find(sh_role) < 0:
						_push_issue(
							issues,
							CODE_TRADER_NON_MERCHANT_SHIP,
							"ship %s: 散商初始船隊僅允許配置可建造商船／武裝商船，不可配置 %s (role=%s, buildable=%s)" % [
								_fmt_repr(sh_id), _fmt_repr(st_id), sh_role, "True" if sh_buildable else "False"
							]
						)

	# 9. L4C 動態造船、造船廠三級錨點與戰船產地覆蓋檢驗
	if rules.get("shipbuilding", null) != null:
		var sb: Dictionary = rules["shipbuilding"]
		var sy_tiers: Dictionary = sb["shipyard_tiers"]
		var has_all_tiers: bool = sy_tiers.size() == Shipbuilding.TIER_VALUES.size()
		if has_all_tiers:
			for t_s in Shipbuilding.TIER_VALUES:
				if not sy_tiers.has(t_s):
					has_all_tiers = false
					break
		if not has_all_tiers:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.shipyard_tiers 須完整覆蓋 small / medium / large 三級")
		else:
			for t_s in sy_tiers:
				var t_spec: Dictionary = sy_tiers[t_s]
				var slp: int = int(t_spec["slipways"])
				var mao: int = int(t_spec["max_active_orders"])
				if slp < MIN_POSITIVE_INT:
					_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.shipyard_tiers.%s.slipways 須 >= 1" % String(t_s))
				if mao < slp:
					_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.shipyard_tiers.%s.max_active_orders (%d) 不可小於 slipways (%d)" % [String(t_s), mao, slp])

		if BigFrac.sign_of(sb["unactivated_material_cost_multiplier"]) < 0:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.unactivated_material_cost_multiplier 須 >= 0")
		if BigFrac.sign_of(sb["city_safety_reserve_days"]) < 0:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.city_safety_reserve_days 須 >= 0")
		if BigFrac.sign_of(sb["buy_order_price_multiplier"]) <= 0:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.buy_order_price_multiplier 須 > 0")
		if BigFrac.cmp(sb["buy_order_market_premium_multiplier"], one_bf) < 0:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.buy_order_market_premium_multiplier 須 >= 1")
		if int(sb["buy_order_escalation_grace_days"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.buy_order_escalation_grace_days 須 >= 0")
		if int(sb["buy_order_escalation_step_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.buy_order_escalation_step_days 須 >= 1")
		if BigFrac.sign_of(sb["buy_order_escalation_step_increment"]) < 0:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.buy_order_escalation_step_increment 須 >= 0")
		if BigFrac.cmp(sb["buy_order_max_price_multiplier"], sb["buy_order_price_multiplier"]) < 0:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.buy_order_max_price_multiplier 須 >= buy_order_price_multiplier")
		if int(sb["buy_order_priority_rank"]) < MIN_NON_NEG_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.buy_order_priority_rank 須 >= 0")
		if int(sb["max_concurrent_orders_per_trader"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.max_concurrent_orders_per_trader 須 >= 1")
		if int(sb["max_concurrent_orders_per_fleet"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.max_concurrent_orders_per_fleet 須 >= 1")
		if int(sb["order_seek_redirect_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.order_seek_redirect_days 須 >= 1")
		if int(sb["pickup_overdue_redirect_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.pickup_overdue_redirect_days 須 >= 1")
		if int(sb["long_gather_warning_days"]) < MIN_POSITIVE_INT:
			_push_issue(issues, CODE_SHIPBUILDING_INVALID, "shipbuilding.long_gather_warning_days 須 >= 1")

		for city_v in cities_list:
			var city: Dictionary = city_v
			var cid: String = String(city["city_id"])
			if city.get("shipyard_tier", null) == null:
				_push_issue(issues, CODE_SHIPBUILDING_INVALID, "city %s: 缺少 shipyard_tier（須為 small / medium / large）" % _fmt_repr(cid))
			var sy_regs: Array = city.get("shipyard_regions", [])
			var bad_regs: bool = sy_regs.is_empty()
			if not bad_regs:
				for reg_v in sy_regs:
					if typeof(reg_v) != TYPE_STRING or String(reg_v).strip_edges().is_empty():
						bad_regs = true
						break
			if bad_regs:
				_push_issue(issues, CODE_SHIPBUILDING_INVALID, "city %s: shipyard_regions 不可為空且不可含空白字串" % _fmt_repr(cid))
			if city.get("governor_account", null) != null and String(city["governor_account"]).strip_edges().is_empty():
				_push_issue(issues, CODE_CITY_INVALID, "city %s: governor_account 不可為空白字串" % _fmt_repr(cid))

		if bool(sb["enforce_warship_origin_region"]):
			for st_v in ships_list:
				var st: Dictionary = st_v
				if not bool(st["buildable"]):
					continue
				if Fleet.AI_MERCHANT_SHIP_ROLES.find(String(st["ship_role"])) >= 0:
					continue
				var sid: String = String(st["ship_type_id"])
				var orig_reg: String = String(st["origin_region"])
				if orig_reg.is_empty():
					_push_issue(issues, CODE_SHIPBUILDING_WARSHIP_UNSUPPORTED, "可建戰船 %s: 不可缺少 origin_region" % _fmt_repr(sid))
					continue
				var supported: bool = false
				for city_v in cities_list:
					var city: Dictionary = city_v
					var depth_ok: bool = (String(st["draft_class"]) == Fleet.DRAFT_SHALLOW) or (String(city["harbor_depth"]) == HarborLighterage.DEPTH_DEEP)
					if depth_ok and (city["shipyard_regions"] as Array).has(orig_reg):
						supported = true
						break
				if not supported:
					_push_issue(issues, CODE_SHIPBUILDING_WARSHIP_UNSUPPORTED, "可建戰船 %s (draft=%s, region=%s) 在全海圖無合資格可造港口" % [_fmt_repr(sid), String(st["draft_class"]), _fmt_repr(orig_reg)])

	return issues


static func validate_world_data(bundle: Dictionary) -> Array:
	var detailed: Array = validate_world_data_detailed(bundle)
	var out: Array = []
	for item_v in detailed:
		out.append(String((item_v as Dictionary)["message"]))
	return out


static func assert_valid_world_data(bundle: Dictionary) -> Dictionary:
	var detailed: Array = validate_world_data_detailed(bundle)
	if detailed.is_empty():
		return {"ok": true, "issues": [], "detailed": []}
	var msgs: Array = []
	for item_v in detailed:
		msgs.append(String((item_v as Dictionary)["message"]))
	return {
		"ok": false,
		"error": ERR_VALIDATION,
		"issues": msgs,
		"detailed": detailed,
	}


static func load_and_validate_world_data(data_dir: String = "") -> Dictionary:
	var load_res: Dictionary = WorldDataLoader.load_world_data(data_dir)
	if not load_res.get("ok", false):
		return load_res
	var bundle: Dictionary = load_res["bundle"]
	var val_res: Dictionary = assert_valid_world_data(bundle)
	if not val_res.get("ok", false):
		return val_res
	return {"ok": true, "bundle": bundle}
