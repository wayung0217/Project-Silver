extends RefCounted
## 階層共用滿意度與同日 5 步人口流動系統（1:1 移植 Python src/silver_sim/population.py）。
##
## 數值精度設計（M3B 方案 2A）：
##   - 實測 64-bit IntFrac 在必需品連續缺貨第 15 天即溢位，故滿意度與小數餘數滾存桶全面採用
##     約分 BigFrac（[BigInt 分子, BigInt 分母]），確保多年期 0 誤差對齊 Python Fraction 且永不溢位。
##   - 所有排序／平手規則、三類滾存歸零條件與 P1 單調貧民保底與 Python 逐行對齊；零浮點。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Settlement = preload("res://core/economy/settlement.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_RUNTIME: String = "RuntimeError"

## 複合鍵分隔字元（避免用 Array 作字典鍵）。
const KEY_SEP: String = "\u001f"

## 規格已定工坊與配置最小值（來源：population.py:L182 / L230 規格已定）。
const MIN_MAX_WORKERS: int = 1

const SAT_CONFIG_FIELDS: PackedStringArray = [
	"sat_max", "base_cap", "migration_threshold", "rise_step", "fall_step", "shortage_min_speed_ratio",
]
const FLOW_CONFIG_FRAC_FIELDS: PackedStringArray = [
	"sat_max", "migration_threshold", "leave_threshold", "rich_demote_threshold",
	"daily_upgrade_rate_cap", "daily_unemployed_demote_ratio", "migration_speed_per_point",
	"leave_speed_per_point", "rich_demote_speed_per_point", "poor_floor_vacancy_ratio",
	"mothballed_poor_floor_weight",
]


static func _fail_dict(kind: String) -> Dictionary:
	return {"ok": false, "error": kind}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if e != "" else ERR_VALUE}


## 將 ResidentClass（int 枚舉或 "rich"/"elite"/"middle"/"poor" 字串）轉為整數枚舉；無效回傳 -1。
static func _resolve_class(v: Variant) -> int:
	if typeof(v) == TYPE_INT:
		var iv: int = v
		if Settlement.RESIDENT_SUPPLY_PRIORITY.has(iv):
			return iv
		return -1
	if typeof(v) == TYPE_STRING:
		return Settlement.CLASS_VALUES.find(v)
	return -1


# ================================================================ 最大餘數法

## 最大餘數法確定性分配（餘數由大到小；同分按建築 ID 字典序升冪）。
## weights: Array of [building_id: String, weight: int]。
## 回傳 {ok:true, allocations:{bid:int}} 或 {ok:false, error:類別名}。
static func allocate_largest_remainder(total: int, weights: Array) -> Dictionary:
	if total < 0:
		return _fail_dict(ERR_VALUE)
	var sorted_weights: Array = weights.duplicate()
	sorted_weights.sort_custom(func(a: Array, b: Array) -> bool:
		return String(a[0]) < String(b[0]))
	var result: Dictionary = {}
	for item in sorted_weights:
		result[item[0]] = 0
	if total == 0:
		return {"ok": true, "allocations": result}

	var positive: Array = []
	var weight_sum: PackedInt64Array = BigInt.zero()
	for item in sorted_weights:
		var w: int = item[1]
		if w > 0:
			positive.append(item)
			weight_sum = BigInt.add(weight_sum, BigInt.from_int(w))
	var total_big: PackedInt64Array = BigInt.from_int(total)
	if BigInt.cmp(total_big, weight_sum) > 0:
		return _fail_dict(ERR_VALUE)

	var remainders: Array = []
	var allocated_sum: int = 0
	for item in positive:
		var bid: String = item[0]
		var w: int = item[1]
		var prod: PackedInt64Array = BigInt.mul(total_big, BigInt.from_int(w))
		var dm: Array = BigInt.divmod_floor(prod, weight_sum)
		var base_val: int = BigInt.to_int(dm[0])
		if Int128Math.last_error != "":
			return _fail_from_state()
		result[bid] = base_val
		allocated_sum += base_val
		remainders.append([dm[1], bid])

	var leftover: int = total - allocated_sum
	remainders.sort_custom(func(a: Array, b: Array) -> bool:
		var c: int = BigInt.cmp(a[0], b[0])
		if c != 0:
			return c > 0
		return String(a[1]) < String(b[1]))
	for idx in range(leftover):
		var bid: String = remainders[idx][1]
		result[bid] += 1
	return {"ok": true, "allocations": result}


# ================================================================ 滿意度更新

## 驗證並建立 SatisfactionConfig（所有欄位轉為約分 BigFrac）。
static func make_satisfaction_config(spec: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var cfg: Dictionary = {}
	for k in SAT_CONFIG_FIELDS:
		if not spec.has(k):
			return _fail_dict(ERR_KEY)
		var bf: Array = BigFrac.from_variant(spec[k])
		if bf.is_empty():
			return _fail_from_state()
		cfg[k] = bf
	var zero: Array = BigFrac.zero()
	var one: Array = BigFrac.one()
	if BigFrac.cmp(cfg["sat_max"], zero) <= 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["base_cap"], zero) < 0 or BigFrac.cmp(cfg["base_cap"], cfg["sat_max"]) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["migration_threshold"], zero) < 0 or BigFrac.cmp(cfg["migration_threshold"], cfg["sat_max"]) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["rise_step"], zero) < 0 or BigFrac.cmp(cfg["fall_step"], zero) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["shortage_min_speed_ratio"], zero) <= 0 or BigFrac.cmp(cfg["shortage_min_speed_ratio"], one) > 0:
		return _fail_dict(ERR_VALUE)
	if spec.has("rich_inherit_elite_consumer_quorum"):
		if typeof(spec["rich_inherit_elite_consumer_quorum"]) != TYPE_BOOL:
			return _fail_dict(ERR_TYPE)
		cfg["rich_inherit_elite_consumer_quorum"] = bool(spec["rich_inherit_elite_consumer_quorum"])
	else:
		cfg["rich_inherit_elite_consumer_quorum"] = false

	var q_int_defaults: Dictionary = {
		"elite_t2_quorum_promote": 3,
		"elite_t2_quorum_hold": 2,
		"rich_t2_quorum_promote": 3,
		"rich_t2_quorum_hold": 2,
		"rich_t3_quorum_promote": 2,
		"rich_t3_quorum_hold": 1,
	}
	for qk in q_int_defaults:
		if spec.has(qk):
			if typeof(spec[qk]) != TYPE_INT:
				return _fail_dict(ERR_TYPE)
			cfg[qk] = int(spec[qk])
		else:
			cfg[qk] = int(q_int_defaults[qk])
	if int(cfg["elite_t2_quorum_hold"]) < 0 or int(cfg["elite_t2_quorum_promote"]) < int(cfg["elite_t2_quorum_hold"]):
		return _fail_dict(ERR_VALUE)
	if int(cfg["rich_t2_quorum_hold"]) < 0 or int(cfg["rich_t2_quorum_promote"]) < int(cfg["rich_t2_quorum_hold"]):
		return _fail_dict(ERR_VALUE)
	if int(cfg["rich_t3_quorum_hold"]) < 0 or int(cfg["rich_t3_quorum_promote"]) < int(cfg["rich_t3_quorum_hold"]):
		return _fail_dict(ERR_VALUE)

	var q_bf_defaults: Dictionary = {
		"elite_t2_hold_cap": 75,
		"rich_hold_cap": 65,
		"quorum_item_penalty": 3,
	}
	for qbk in q_bf_defaults:
		var qbf: Array = BigFrac.from_variant(spec[qbk]) if spec.has(qbk) else BigFrac.from_int(int(q_bf_defaults[qbk]))
		if qbf.is_empty():
			return _fail_from_state()
		cfg[qbk] = qbf
	if BigFrac.cmp(cfg["elite_t2_hold_cap"], zero) < 0 or BigFrac.cmp(cfg["elite_t2_hold_cap"], cfg["sat_max"]) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["rich_hold_cap"], zero) < 0 or BigFrac.cmp(cfg["rich_hold_cap"], cfg["sat_max"]) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["quorum_item_penalty"], zero) < 0:
		return _fail_dict(ERR_VALUE)
	return {"ok": true, "config": cfg}


static func _apply_sat_penalty(cur: Array, penalty: Array, sat_max: Array, min_speed: Array) -> Array:
	var ratio: Array = BigFrac.div(cur, sat_max)
	var speed_factor: Array = BigFrac.max_val(min_speed, ratio)
	var new_val: Array = BigFrac.sub(cur, BigFrac.mul(penalty, speed_factor))
	return BigFrac.max_val(BigFrac.zero(), new_val)


static func _move_sat_to_target(cur: Array, target: Array, rise_step: Array, fall_step: Array) -> Array:
	var c: int = BigFrac.cmp(cur, target)
	if c < 0:
		return BigFrac.min_val(target, BigFrac.add(cur, rise_step))
	if c > 0:
		return BigFrac.max_val(target, BigFrac.sub(cur, fall_step))
	return cur


## 依本輪居民用貨結果更新各階層共用滿意度（T2 4選3 / T3 4選2 Quorum 規則）。
## consumption_records 元素須含 resident_class（int 或字串）、good_id（String）、satisfied（bool）。
static func update_class_satisfactions(
		populations: Dictionary,
		current_satisfactions: Dictionary,
		consumption_records: Array,
		necessity_shortage_penalties: Dictionary,
		consumer_good_bonuses: Dictionary,
		config: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var sat_lookup: Dictionary = {}
	for rec in consumption_records:
		var rc: int = _resolve_class(rec["resident_class"])
		if rc < 0:
			return _fail_dict(ERR_VALUE)
		var key: String = "%d%s%s" % [rc, KEY_SEP, rec["good_id"]]
		sat_lookup[key] = bool(rec["satisfied"])

	var zero: Array = BigFrac.zero()
	var sat_max: Array = config["sat_max"]
	var base_cap: Array = config["base_cap"]
	var rise_step: Array = config["rise_step"]
	var fall_step: Array = config["fall_step"]
	var min_speed: Array = config["shortage_min_speed_ratio"]
	var q_pen: Array = config.get("quorum_item_penalty", BigFrac.from_int(3))
	var e_t2_prom: int = int(config.get("elite_t2_quorum_promote", 3))
	var e_t2_hold: int = int(config.get("elite_t2_quorum_hold", 2))
	var e_t2_hold_cap: Array = config.get("elite_t2_hold_cap", BigFrac.from_int(75))
	var r_t2_prom: int = int(config.get("rich_t2_quorum_promote", 3))
	var r_t2_hold: int = int(config.get("rich_t2_quorum_hold", 2))
	var r_t3_prom: int = int(config.get("rich_t3_quorum_promote", 2))
	var r_t3_hold: int = int(config.get("rich_t3_quorum_hold", 1))
	var r_hold_cap: Array = config.get("rich_hold_cap", BigFrac.from_int(65))

	var t1_nec_map: Dictionary = necessity_shortage_penalties.get(Settlement.ResidentClass.MIDDLE, {})
	var t2_bon_map: Dictionary = consumer_good_bonuses.get(Settlement.ResidentClass.MIDDLE, {})
	var t3_bon_map: Dictionary = consumer_good_bonuses.get(Settlement.ResidentClass.ELITE, {})
	var use_quorum: bool = not t2_bon_map.is_empty()

	var t1_goods: Array = t1_nec_map.keys()
	t1_goods.sort()
	var t2_goods: Array = t2_bon_map.keys()
	t2_goods.sort()
	var t3_goods: Array = t3_bon_map.keys()
	t3_goods.sort()

	var updated: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var pop: int = populations.get(cls, 0)
		if pop == 0:
			updated[cls] = config["migration_threshold"]
			continue
		var cur: Array = BigFrac.from_variant(current_satisfactions[cls]) if current_satisfactions.has(cls) else config["migration_threshold"]
		if cur.is_empty():
			return _fail_from_state()

		if cls == Settlement.ResidentClass.POOR or cls == Settlement.ResidentClass.MIDDLE or not use_quorum:
			var nec_map: Dictionary = necessity_shortage_penalties.get(cls, {})
			var nec_goods: Array = nec_map.keys()
			nec_goods.sort()
			var unmet_penalty: Array = zero
			for gid in nec_goods:
				var lkey: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if not sat_lookup.get(lkey, false):
					var pen: Array = BigFrac.from_variant(nec_map[gid])
					if pen.is_empty():
						return _fail_from_state()
					unmet_penalty = BigFrac.add(unmet_penalty, pen)
			if BigFrac.sign_of(unmet_penalty) > 0:
				updated[cls] = _apply_sat_penalty(cur, unmet_penalty, sat_max, min_speed)
			else:
				var cons_map: Dictionary = consumer_good_bonuses.get(cls, {})
				var target: Array
				if cons_map.is_empty():
					target = sat_max
				else:
					var bonus: Array = zero
					var cons_goods: Array = cons_map.keys()
					cons_goods.sort()
					for gid in cons_goods:
						var lkey2: String = "%d%s%s" % [cls, KEY_SEP, gid]
						if sat_lookup.get(lkey2, false):
							var bval: Array = BigFrac.from_variant(cons_map[gid])
							if bval.is_empty():
								return _fail_from_state()
							bonus = BigFrac.add(bonus, bval)
					target = BigFrac.min_val(sat_max, BigFrac.add(base_cap, bonus))
				updated[cls] = _move_sat_to_target(cur, target, rise_step, fall_step)
		elif cls == Settlement.ResidentClass.ELITE:
			var t1_penalty: Array = zero
			for gid in t1_goods:
				var lkey_e1: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if not sat_lookup.get(lkey_e1, false):
					var pen_e1: Array = BigFrac.from_variant(t1_nec_map[gid])
					if pen_e1.is_empty():
						return _fail_from_state()
					t1_penalty = BigFrac.add(t1_penalty, pen_e1)
			var t2_met_e: int = 0
			for gid in t2_goods:
				var lkey_e2: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if bool(sat_lookup.get(lkey_e2, false)):
					t2_met_e += 1
			var t3_bonus_e: Array = zero
			for gid in t3_goods:
				var lkey_e3: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if bool(sat_lookup.get(lkey_e3, false)):
					var bv_e3: Array = BigFrac.from_variant(t3_bon_map[gid])
					if bv_e3.is_empty():
						return _fail_from_state()
					t3_bonus_e = BigFrac.add(t3_bonus_e, bv_e3)
			if BigFrac.sign_of(t1_penalty) > 0 or t2_met_e < e_t2_hold:
				var t2_short_e: int = maxi(0, e_t2_hold - t2_met_e)
				var pen_tot_e: Array = BigFrac.add(t1_penalty, BigFrac.mul(q_pen, BigFrac.from_int(t2_short_e)))
				updated[cls] = _apply_sat_penalty(cur, pen_tot_e, sat_max, min_speed)
			elif t2_met_e >= e_t2_prom:
				var target_e: Array = BigFrac.min_val(sat_max, BigFrac.add(base_cap, t3_bonus_e))
				updated[cls] = _move_sat_to_target(cur, target_e, rise_step, fall_step)
			else:
				updated[cls] = _move_sat_to_target(cur, e_t2_hold_cap, rise_step, fall_step)
		else:  # Settlement.ResidentClass.RICH
			var t1_penalty_r: Array = zero
			for gid in t1_goods:
				var lkey_r1: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if not sat_lookup.get(lkey_r1, false):
					var pen_r1: Array = BigFrac.from_variant(t1_nec_map[gid])
					if pen_r1.is_empty():
						return _fail_from_state()
					t1_penalty_r = BigFrac.add(t1_penalty_r, pen_r1)
			var t2_met_r: int = 0
			for gid in t2_goods:
				var lkey_r2: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if bool(sat_lookup.get(lkey_r2, false)):
					t2_met_r += 1
			var t3_met_r: int = 0
			for gid in t3_goods:
				var lkey_r3: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if bool(sat_lookup.get(lkey_r3, false)):
					t3_met_r += 1
			if BigFrac.sign_of(t1_penalty_r) == 0 and t2_met_r >= r_t2_prom and t3_met_r >= r_t3_prom:
				updated[cls] = _move_sat_to_target(cur, sat_max, rise_step, fall_step)
			elif BigFrac.sign_of(t1_penalty_r) == 0 and t2_met_r >= r_t2_hold and t3_met_r >= r_t3_hold:
				updated[cls] = _move_sat_to_target(cur, r_hold_cap, rise_step, fall_step)
			else:
				var pen_tot_r: Array = t1_penalty_r
				if t2_met_r < r_t2_hold:
					pen_tot_r = BigFrac.add(pen_tot_r, BigFrac.mul(q_pen, BigFrac.from_int(r_t2_hold - t2_met_r)))
				if t3_met_r < r_t3_hold:
					pen_tot_r = BigFrac.add(pen_tot_r, q_pen)
				updated[cls] = _apply_sat_penalty(cur, pen_tot_r, sat_max, min_speed)
	return {"ok": true, "satisfactions": updated}


# ================================================================ 工坊勞力與流動設定

static func make_workshop_labor_state(spec: Dictionary) -> Dictionary:
	for req in ["workshop_id", "worker_class", "active_workers", "max_workers", "is_mothballed"]:
		if not spec.has(req):
			return _fail_dict(ERR_KEY)
	if typeof(spec["workshop_id"]) != TYPE_STRING or (spec["workshop_id"] as String).is_empty():
		return _fail_dict(ERR_VALUE)
	var wc: int = _resolve_class(spec["worker_class"])
	if not (wc in Settlement.EMPLOYABLE_CLASSES):
		return _fail_dict(ERR_VALUE)
	var max_w: Variant = spec["max_workers"]
	var act_w: Variant = spec["active_workers"]
	if typeof(max_w) != TYPE_INT or typeof(act_w) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	if max_w < MIN_MAX_WORKERS:
		return _fail_dict(ERR_VALUE)
	var eff_max: Variant = spec.get("effective_max_workers", null)
	if eff_max != null:
		if typeof(eff_max) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		var em_i: int = eff_max
		if em_i < 0 or em_i > max_w:
			return _fail_dict(ERR_VALUE)
	if act_w < 0 or act_w > max_w:
		return _fail_dict(ERR_VALUE)
	if typeof(spec["is_mothballed"]) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	var is_city: Variant = spec.get("is_city_owned", true)
	if typeof(is_city) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	return {
		"ok": true,
		"workshop": {
			"workshop_id": spec["workshop_id"],
			"worker_class": wc,
			"active_workers": act_w,
			"max_workers": max_w,
			"is_mothballed": spec["is_mothballed"],
			"is_city_owned": is_city,
			"effective_max_workers": eff_max,
		},
	}


static func workshop_target_max_workers(w: Dictionary) -> int:
	if w["is_mothballed"]:
		return 0
	if w["effective_max_workers"] != null:
		return w["effective_max_workers"]
	return w["max_workers"]


static func workshop_open_vacancies(w: Dictionary) -> int:
	return maxi(0, workshop_target_max_workers(w) - w["active_workers"])


static func make_population_flow_config(spec: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var cfg: Dictionary = {}
	for k in FLOW_CONFIG_FRAC_FIELDS:
		if k == "mothballed_poor_floor_weight" and not spec.has(k):
			cfg[k] = BigFrac.zero()
			continue
		if not spec.has(k):
			return _fail_dict(ERR_KEY)
		var bf: Array = BigFrac.from_variant(spec[k])
		if bf.is_empty():
			return _fail_from_state()
		cfg[k] = bf
	if not spec.has("unemployed_poor_migration_threshold"):
		return _fail_dict(ERR_KEY)
	var unemp_thresh: Variant = spec["unemployed_poor_migration_threshold"]
	if typeof(unemp_thresh) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	if unemp_thresh < 0:
		return _fail_dict(ERR_VALUE)
	cfg["unemployed_poor_migration_threshold"] = unemp_thresh

	var zero: Array = BigFrac.zero()
	var one: Array = BigFrac.one()
	if BigFrac.cmp(cfg["sat_max"], zero) <= 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["daily_upgrade_rate_cap"], zero) < 0 or BigFrac.cmp(cfg["daily_upgrade_rate_cap"], one) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["daily_unemployed_demote_ratio"], zero) < 0 or BigFrac.cmp(cfg["daily_unemployed_demote_ratio"], one) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["migration_speed_per_point"], zero) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["leave_speed_per_point"], zero) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["rich_demote_speed_per_point"], zero) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["poor_floor_vacancy_ratio"], zero) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(cfg["mothballed_poor_floor_weight"], zero) < 0 or BigFrac.cmp(cfg["mothballed_poor_floor_weight"], one) > 0:
		return _fail_dict(ERR_VALUE)
	if spec.has("rich_can_leave_city_directly"):
		if typeof(spec["rich_can_leave_city_directly"]) != TYPE_BOOL:
			return _fail_dict(ERR_TYPE)
		cfg["rich_can_leave_city_directly"] = bool(spec["rich_can_leave_city_directly"])
	else:
		cfg["rich_can_leave_city_directly"] = true
	if spec.has("rich_promotion_requires_labor_surplus"):
		if typeof(spec["rich_promotion_requires_labor_surplus"]) != TYPE_BOOL:
			return _fail_dict(ERR_TYPE)
		cfg["rich_promotion_requires_labor_surplus"] = bool(spec["rich_promotion_requires_labor_surplus"])
	else:
		cfg["rich_promotion_requires_labor_surplus"] = true

	var rate_ratio_defaults: Dictionary = {
		"upgrade_rate_poor_to_middle": "0.008",
		"upgrade_rate_middle_to_elite": "0.004",
		"upgrade_rate_elite_to_rich": "0.003",
		"max_middle_ratio": "0.30",
		"max_non_poor_ratio": "0.60",
		"max_elite_ratio": "0.20",
		"max_elite_plus_rich_ratio": "0.30",
		"max_rich_ratio": "0.10",
	}
	for rk in rate_ratio_defaults:
		var rbf: Array = BigFrac.from_variant(spec[rk]) if spec.has(rk) else BigFrac.from_variant(rate_ratio_defaults[rk])
		if rbf.is_empty():
			return _fail_from_state()
		if BigFrac.cmp(rbf, zero) < 0 or BigFrac.cmp(rbf, one) > 0:
			return _fail_dict(ERR_VALUE)
		cfg[rk] = rbf
	return {"ok": true, "config": cfg}


static func zero_remainders() -> Dictionary:
	return {
		"upgrade_by_class": {
			Settlement.ResidentClass.ELITE: BigFrac.zero(),
			Settlement.ResidentClass.MIDDLE: BigFrac.zero(),
			Settlement.ResidentClass.POOR: BigFrac.zero(),
		},
		"poor_migration": BigFrac.zero(),
		"unemployed_demote_by_class": {
			Settlement.ResidentClass.ELITE: BigFrac.zero(),
			Settlement.ResidentClass.MIDDLE: BigFrac.zero(),
		},
		"rich_demote": BigFrac.zero(),
		"leave_by_class": {
			Settlement.ResidentClass.RICH: BigFrac.zero(),
			Settlement.ResidentClass.ELITE: BigFrac.zero(),
			Settlement.ResidentClass.MIDDLE: BigFrac.zero(),
			Settlement.ResidentClass.POOR: BigFrac.zero(),
		},
	}


## 累加餘數並取出整數人數；條件中斷、增量 <= 0 或達硬上限時餘數歸零。
static func _accumulate_and_take(prev_rem: Array, daily_amount: Array, condition_met: bool, hard_cap: int) -> Array:
	if not condition_met or BigFrac.sign_of(daily_amount) <= 0 or hard_cap <= 0:
		return [0, BigFrac.zero()]
	var total: Array = BigFrac.add(prev_rem, daily_amount)
	var dm: Array = BigFrac.divmod_big(total)
	var whole_big: PackedInt64Array = dm[0]
	var cap_big: PackedInt64Array = BigInt.from_int(hard_cap)
	if BigInt.cmp(whole_big, cap_big) >= 0:
		return [hard_cap, BigFrac.zero()]
	return [BigInt.to_int(whole_big), dm[1]]


# ================================================================ 5 步同日人口流動

static func _assign_to_vacancies_unified(
		count: int, sorted_ws: Array,
		ws_workers: Dictionary, ws_target: Dictionary,
		totals: Array) -> int:
	var actual: int = mini(count, int(totals[1]))
	if actual <= 0:
		return 0
	var vac_weights: Array = []
	for w in sorted_ws:
		var wid: String = w["workshop_id"]
		var vac: int = int(ws_target[wid]) - int(ws_workers[wid])
		if vac > 0:
			vac_weights.append([wid, vac])
	var added: Dictionary = allocate_largest_remainder(actual, vac_weights)["allocations"]
	for bid in added:
		var inc: int = int(added[bid])
		if inc > 0:
			ws_workers[bid] = int(ws_workers[bid]) + inc
			totals[0] = int(totals[0]) + inc
			totals[1] = int(totals[1]) - inc
	return actual


static func _trim_excess_workers_unified(
		excess: int, sorted_ws: Array,
		ws_workers: Dictionary, ws_target: Dictionary,
		totals: Array) -> void:
	if excess <= 0:
		return
	var active_weights: Array = []
	for w in sorted_ws:
		var wid: String = w["workshop_id"]
		var act: int = int(ws_workers[wid])
		if act > 0:
			active_weights.append([wid, act])
	var taken: Dictionary = allocate_largest_remainder(excess, active_weights)["allocations"]
	for bid in taken:
		var dec: int = int(taken[bid])
		if dec > 0:
			var old_act: int = int(ws_workers[bid])
			var new_act: int = old_act - dec
			ws_workers[bid] = new_act
			totals[0] = int(totals[0]) - dec
			var tgt: int = int(ws_target[bid])
			var old_vac: int = maxi(0, tgt - old_act)
			var new_vac: int = maxi(0, tgt - new_act)
			totals[1] = int(totals[1]) + (new_vac - old_vac)


## 統一市民勞動力池（貧民+中產+精英）＋ 40-30-20-10 階梯金字塔 ＋ 富戶餘裕勞力護欄（1:1 對齊 Python）。
static func run_daily_population_flow(
		populations: Dictionary,
		satisfactions: Dictionary,
		total_beds: int,
		workshops: Array,
		config: Dictionary,
		remainders: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	if total_beds < 0:
		return _fail_dict(ERR_VALUE)

	var prev_rem: Dictionary = zero_remainders() if remainders == null else remainders
	var next_upgrade_rem: Dictionary = prev_rem["upgrade_by_class"].duplicate()
	var next_unemp_demote_rem: Dictionary = prev_rem["unemployed_demote_by_class"].duplicate()
	var next_leave_rem: Dictionary = prev_rem["leave_by_class"].duplicate()

	var pops: Dictionary = {}
	var sats: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		pops[cls] = populations.get(cls, 0)
		if satisfactions.has(cls):
			var sbf: Array = BigFrac.from_variant(satisfactions[cls])
			if sbf.is_empty():
				return _fail_from_state()
			sats[cls] = sbf
		else:
			sats[cls] = config["migration_threshold"]

	var is_sorted: bool = true
	var prev_wid: String = ""
	for w in workshops:
		var wid: String = w["workshop_id"]
		if wid < prev_wid:
			is_sorted = false
			break
		prev_wid = wid
	var sorted_ws: Array = workshops
	if not is_sorted:
		sorted_ws = workshops.duplicate()
		sorted_ws.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return String(a["workshop_id"]) < String(b["workshop_id"]))

	var ws_workers: Dictionary = {}
	var ws_target: Dictionary = {}
	var total_employed: int = 0
	var total_open_vac: int = 0
	for w in sorted_ws:
		var wid: String = w["workshop_id"]
		var act: int = int(w["active_workers"])
		var tgt: int = workshop_target_max_workers(w)
		ws_workers[wid] = act
		ws_target[wid] = tgt
		total_employed += act
		if tgt > act:
			total_open_vac += tgt - act

	var RICH: int = Settlement.ResidentClass.RICH
	var ELITE: int = Settlement.ResidentClass.ELITE
	var MIDDLE: int = Settlement.ResidentClass.MIDDLE
	var POOR: int = Settlement.ResidentClass.POOR
	var totals: Array = [total_employed, total_open_vac]

	var employable_init: int = int(pops[POOR]) + int(pops[MIDDLE]) + int(pops[ELITE])
	if int(totals[0]) > employable_init:
		return _fail_dict(ERR_VALUE)

	var start_total_pop: int = int(pops[POOR]) + int(pops[MIDDLE]) + int(pops[ELITE]) + int(pops[RICH])
	var empty_beds_for_today: int = maxi(0, total_beds - start_total_pop)

	var sat_max: Array = config["sat_max"]
	var mig_thresh: Array = config["migration_threshold"]
	var zero: Array = BigFrac.zero()
	var req_surplus: bool = bool(config.get("rich_promotion_requires_labor_surplus", true))
	var up_rate_p2m: Array = config.get("upgrade_rate_poor_to_middle", BigFrac.from_variant("0.008"))
	var up_rate_m2e: Array = config.get("upgrade_rate_middle_to_elite", BigFrac.from_variant("0.004"))
	var up_rate_e2r: Array = config.get("upgrade_rate_elite_to_rich", BigFrac.from_variant("0.003"))
	var max_mid_r: Array = config.get("max_middle_ratio", BigFrac.from_variant("0.30"))
	var max_non_poor_r: Array = config.get("max_non_poor_ratio", BigFrac.from_variant("0.60"))
	var max_elite_r: Array = config.get("max_elite_ratio", BigFrac.from_variant("0.20"))
	var max_ep_r: Array = config.get("max_elite_plus_rich_ratio", BigFrac.from_variant("0.30"))
	var max_rich_r: Array = config.get("max_rich_ratio", BigFrac.from_variant("0.10"))

	# === 步驟 1：階梯晉升（40-30-20-10 金字塔，工坊不因工人晉升拔除工位） ===
	# 1a. 精英 → 富戶
	var rich_cap: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(start_total_pop), max_rich_r))
	var rich_room: int = maxi(0, rich_cap - int(pops[RICH]))
	var labor_surplus: int = (int(pops[POOR]) + int(pops[MIDDLE]) + int(pops[ELITE])) - int(totals[0])
	var rich_labor_guard_triggered: bool = (
		req_surplus
		and int(pops[ELITE]) > 0
		and BigFrac.cmp(sats[ELITE], sat_max) >= 0
		and rich_room > 0
		and labor_surplus <= 0
	)
	var e_to_r_cap: int = mini(int(pops[ELITE]), rich_room)
	if req_surplus:
		e_to_r_cap = mini(e_to_r_cap, maxi(0, labor_surplus))

	var up_e_res: Array = _accumulate_and_take(
		next_upgrade_rem.get(ELITE, zero),
		BigFrac.mul(BigFrac.from_int(int(pops[ELITE])), up_rate_e2r),
		int(pops[ELITE]) > 0 and BigFrac.cmp(sats[ELITE], sat_max) >= 0 and e_to_r_cap > 0,
		e_to_r_cap)
	var upgraded_e_to_r: int = int(up_e_res[0])
	next_upgrade_rem[ELITE] = up_e_res[1]
	if upgraded_e_to_r > 0:
		pops[ELITE] = int(pops[ELITE]) - upgraded_e_to_r
		pops[RICH] = int(pops[RICH]) + upgraded_e_to_r

	# 1b. 中產 → 精英
	var elite_cap_self: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(start_total_pop), max_elite_r))
	var elite_cap_cum: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(start_total_pop), max_ep_r))
	var elite_room: int = maxi(0, mini(
		elite_cap_self - int(pops[ELITE]),
		elite_cap_cum - (int(pops[ELITE]) + int(pops[RICH]))
	))
	var up_m_res: Array = _accumulate_and_take(
		next_upgrade_rem.get(MIDDLE, zero),
		BigFrac.mul(BigFrac.from_int(int(pops[MIDDLE])), up_rate_m2e),
		int(pops[MIDDLE]) > 0 and BigFrac.cmp(sats[MIDDLE], sat_max) >= 0 and elite_room > 0,
		mini(int(pops[MIDDLE]), elite_room))
	var upgraded_m_to_e: int = int(up_m_res[0])
	next_upgrade_rem[MIDDLE] = up_m_res[1]
	if upgraded_m_to_e > 0:
		pops[MIDDLE] = int(pops[MIDDLE]) - upgraded_m_to_e
		pops[ELITE] = int(pops[ELITE]) + upgraded_m_to_e

	# 1c. 貧民 → 中產
	var middle_cap_self: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(start_total_pop), max_mid_r))
	var middle_cap_cum: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(start_total_pop), max_non_poor_r))
	var non_poor_now: int = int(pops[MIDDLE]) + int(pops[ELITE]) + int(pops[RICH])
	var middle_room: int = maxi(0, mini(
		middle_cap_self - int(pops[MIDDLE]),
		middle_cap_cum - non_poor_now
	))
	var up_p_res: Array = _accumulate_and_take(
		next_upgrade_rem.get(POOR, zero),
		BigFrac.mul(BigFrac.from_int(int(pops[POOR])), up_rate_p2m),
		int(pops[POOR]) > 0 and BigFrac.cmp(sats[POOR], sat_max) >= 0 and middle_room > 0,
		mini(int(pops[POOR]), middle_room))
	var upgraded_p_to_m: int = int(up_p_res[0])
	next_upgrade_rem[POOR] = up_p_res[1]
	if upgraded_p_to_m > 0:
		pops[POOR] = int(pops[POOR]) - upgraded_p_to_m
		pops[MIDDLE] = int(pops[MIDDLE]) + upgraded_p_to_m

	# === 步驟 2：本城統一勞動力池補職 ===
	var unemp_step2: int = maxi(0, (int(pops[POOR]) + int(pops[MIDDLE]) + int(pops[ELITE])) - int(totals[0]))
	var hired_total: int = _assign_to_vacancies_unified(unemp_step2, sorted_ws, ws_workers, ws_target, totals)
	var local_hired: Dictionary = {
		ELITE: 0,
		MIDDLE: 0,
		POOR: hired_total,
	}

	# === 步驟 3：貧民遷入 ===
	var unemp_before_mig: int = maxi(0, (int(pops[POOR]) + int(pops[MIDDLE]) + int(pops[ELITE])) - int(totals[0]))
	var unemp_room: int = maxi(0, int(config["unemployed_poor_migration_threshold"]) - unemp_before_mig)
	var max_mig_cap: int = mini(empty_beds_for_today, int(totals[1]) + unemp_room)
	var mig_excess: Array = BigFrac.max_val(zero, BigFrac.sub(sats[POOR], mig_thresh))
	var mig_res: Array = _accumulate_and_take(
		prev_rem["poor_migration"],
		BigFrac.mul(mig_excess, config["migration_speed_per_point"]),
		BigFrac.cmp(sats[POOR], mig_thresh) > 0 and max_mig_cap > 0,
		max_mig_cap)
	var total_mig_today: int = int(mig_res[0])
	var next_mig_rem: Array = mig_res[1]
	var migrated_to_jobs: int = mini(total_mig_today, int(totals[1]))
	var migrated_unemployed: int = total_mig_today - migrated_to_jobs
	if migrated_to_jobs > 0:
		pops[POOR] = int(pops[POOR]) + migrated_to_jobs
		_assign_to_vacancies_unified(migrated_to_jobs, sorted_ws, ws_workers, ws_target, totals)
		empty_beds_for_today -= migrated_to_jobs
	if migrated_unemployed > 0:
		pops[POOR] = int(pops[POOR]) + migrated_unemployed
		empty_beds_for_today -= migrated_unemployed

	# === 步驟 4：低滿意度逐級退級（移除失業強制降級） ===
	var pre_step4_pops: Dictionary = pops.duplicate()
	var demote_thresh: Array = config["rich_demote_threshold"]
	var demote_speed: Array = config["rich_demote_speed_per_point"]

	var elite_deficit: Array = BigFrac.max_val(zero, BigFrac.sub(demote_thresh, sats[ELITE]))
	var dem_e_res: Array = _accumulate_and_take(
		next_unemp_demote_rem.get(ELITE, zero),
		BigFrac.mul(BigFrac.mul(BigFrac.from_int(int(pre_step4_pops[ELITE])), elite_deficit), demote_speed),
		int(pre_step4_pops[ELITE]) > 0 and BigFrac.cmp(sats[ELITE], demote_thresh) < 0,
		int(pre_step4_pops[ELITE]))
	var demoted_e_to_m: int = int(dem_e_res[0])
	next_unemp_demote_rem[ELITE] = dem_e_res[1]

	var middle_deficit: Array = BigFrac.max_val(zero, BigFrac.sub(demote_thresh, sats[MIDDLE]))
	var dem_m_res: Array = _accumulate_and_take(
		next_unemp_demote_rem.get(MIDDLE, zero),
		BigFrac.mul(BigFrac.mul(BigFrac.from_int(int(pre_step4_pops[MIDDLE])), middle_deficit), demote_speed),
		int(pre_step4_pops[MIDDLE]) > 0 and BigFrac.cmp(sats[MIDDLE], demote_thresh) < 0,
		int(pre_step4_pops[MIDDLE]))
	var demoted_m_to_p: int = int(dem_m_res[0])
	next_unemp_demote_rem[MIDDLE] = dem_m_res[1]

	pops[ELITE] = int(pops[ELITE]) - demoted_e_to_m
	pops[MIDDLE] = int(pops[MIDDLE]) + demoted_e_to_m - demoted_m_to_p
	pops[POOR] = int(pops[POOR]) + demoted_m_to_p

	# === 步驟 5：富戶退級與各階層離城 ===
	var pre_step5_pops: Dictionary = pops.duplicate()
	var rich_deficit: Array = BigFrac.max_val(zero, BigFrac.sub(demote_thresh, sats[RICH]))
	var dem_r_res: Array = _accumulate_and_take(
		prev_rem["rich_demote"],
		BigFrac.mul(BigFrac.mul(BigFrac.from_int(int(pre_step5_pops[RICH])), rich_deficit), demote_speed),
		int(pre_step5_pops[RICH]) > 0 and BigFrac.cmp(sats[RICH], demote_thresh) < 0,
		int(pre_step5_pops[RICH]))
	var demoted_r_to_e: int = int(dem_r_res[0])
	var next_rich_demote_rem: Array = dem_r_res[1]
	if demoted_r_to_e > 0:
		pops[RICH] = int(pops[RICH]) - demoted_r_to_e
		pops[ELITE] = int(pops[ELITE]) + demoted_r_to_e

	# 貧民保底：按全城工坊計算最低留守勞動人口
	var moth_weight: Array = config["mothballed_poor_floor_weight"]
	var m_num: PackedInt64Array = moth_weight[0]
	var m_den: PackedInt64Array = moth_weight[1]
	var vac_ratio: Array = config["poor_floor_vacancy_ratio"]
	var v_num: PackedInt64Array = vac_ratio[0]
	var v_den: PackedInt64Array = vac_ratio[1]
	var scaled_slots: PackedInt64Array = BigInt.zero()
	for w in sorted_ws:
		var wid: String = w["workshop_id"]
		if w["is_city_owned"] and not BigInt.is_zero(m_num):
			var tgt_scaled: PackedInt64Array = BigInt.mul(BigInt.from_int(int(ws_target[wid])), m_den)
			var floor_scaled: PackedInt64Array = BigInt.mul(BigInt.from_int(int(w["max_workers"])), m_num)
			scaled_slots = BigInt.add(
				scaled_slots,
				tgt_scaled if BigInt.cmp(tgt_scaled, floor_scaled) >= 0 else floor_scaled)
		elif not w["is_mothballed"]:
			scaled_slots = BigInt.add(scaled_slots, BigInt.mul(BigInt.from_int(int(ws_target[wid])), m_den))
	var poor_floor: int = BigInt.to_int(
		BigInt.floor_div(BigInt.mul(scaled_slots, v_num), BigInt.mul(m_den, v_den)))
	if Int128Math.last_error != "":
		return _fail_from_state()

	var leave_thresh: Array = config["leave_threshold"]
	var leave_speed: Array = config["leave_speed_per_point"]
	var rich_can_leave: bool = bool(config.get("rich_can_leave_city_directly", true))
	var left_by_class: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if cls == RICH and not rich_can_leave:
			left_by_class[cls] = 0
			next_leave_rem[cls] = zero
			continue
		var eligible_pop: int = int(pops[RICH]) if cls == RICH else int(pre_step5_pops[cls])
		var leave_cap: int = maxi(0, int(pops[POOR]) - poor_floor) if cls == POOR else eligible_pop
		var deficit: Array = BigFrac.max_val(zero, BigFrac.sub(leave_thresh, sats[cls]))
		var lv_res: Array = _accumulate_and_take(
			next_leave_rem.get(cls, zero),
			BigFrac.mul(BigFrac.mul(BigFrac.from_int(eligible_pop), deficit), leave_speed),
			eligible_pop > 0 and BigFrac.cmp(sats[cls], leave_thresh) < 0 and leave_cap > 0,
			leave_cap)
		var actual_leave: int = int(lv_res[0])
		next_leave_rem[cls] = lv_res[1]
		if actual_leave > 0:
			pops[cls] = int(pops[cls]) - actual_leave
		left_by_class[cls] = actual_leave

	# 若離城造成總在職人數 > 可就業總人口，依在職比例縮減
	var excess_workers: int = int(totals[0]) - (int(pops[POOR]) + int(pops[MIDDLE]) + int(pops[ELITE]))
	if excess_workers > 0:
		_trim_excess_workers_unified(excess_workers, sorted_ws, ws_workers, ws_target, totals)

	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if int(pops[cls]) == 0:
			sats[cls] = mig_thresh

	var total_migrated: int = migrated_to_jobs + migrated_unemployed
	var total_left: int = 0
	var end_total_pop: int = 0
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		total_left += int(left_by_class[cls])
		end_total_pop += int(pops[cls])
	if start_total_pop + total_migrated - total_left != end_total_pop:
		return _fail_dict(ERR_RUNTIME)

	var final_workshops: Array = []
	for w in sorted_ws:
		var wid: String = w["workshop_id"]
		if int(ws_workers[wid]) == int(w["active_workers"]):
			final_workshops.append(w)
		else:
			var nw: Dictionary = w.duplicate()
			nw["active_workers"] = int(ws_workers[wid])
			final_workshops.append(nw)

	var next_remainders: Dictionary = {
		"upgrade_by_class": next_upgrade_rem,
		"poor_migration": next_mig_rem,
		"unemployed_demote_by_class": next_unemp_demote_rem,
		"rich_demote": next_rich_demote_rem,
		"leave_by_class": next_leave_rem,
	}

	return {
		"ok": true,
		"report": {
			"populations": pops,
			"satisfactions": sats,
			"workshops": final_workshops,
			"remainders": next_remainders,
			"upgraded_elite_to_rich": upgraded_e_to_r,
			"upgraded_middle_to_elite": upgraded_m_to_e,
			"upgraded_poor_to_middle": upgraded_p_to_m,
			"local_hired_by_class": local_hired,
			"migrated_poor_to_jobs": migrated_to_jobs,
			"migrated_poor_unemployed": migrated_unemployed,
			"demoted_elite_to_middle": demoted_e_to_m,
			"demoted_middle_to_poor": demoted_m_to_p,
			"demoted_rich_to_elite": demoted_r_to_e,
			"left_by_class": left_by_class,
			"rich_labor_guard_triggered": rich_labor_guard_triggered,
		},
	}
