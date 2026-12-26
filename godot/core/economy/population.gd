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
	return {"ok": true, "config": cfg}


## 依本輪居民用貨結果更新各階層共用滿意度（方案 a 非線性短缺扣減＋消費品目標上限收斂）。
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
	var inherit_quorum: bool = bool(config.get("rich_inherit_elite_consumer_quorum", false))
	var elite_cons_map: Dictionary = consumer_good_bonuses.get(Settlement.ResidentClass.ELITE, {}) if inherit_quorum else {}
	var updated: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var pop: int = populations.get(cls, 0)
		if pop == 0:
			updated[cls] = config["migration_threshold"]
			continue
		var cur: Array = BigFrac.from_variant(current_satisfactions[cls]) if current_satisfactions.has(cls) else config["migration_threshold"]
		if cur.is_empty():
			return _fail_from_state()
		var nec_map: Dictionary = necessity_shortage_penalties.get(cls, {})
		var nec_goods: Array = nec_map.keys()
		nec_goods.sort()
		var unmet_penalty: Array = zero
		var has_unmet: bool = false
		if inherit_quorum and cls == Settlement.ResidentClass.RICH and not elite_cons_map.is_empty():
			var base_all_met: bool = true
			var elite_lux_bonus: Array = zero
			for gid in nec_goods:
				var lkey: String = "%d%s%s" % [cls, KEY_SEP, gid]
				var is_met: bool = bool(sat_lookup.get(lkey, false))
				if elite_cons_map.has(gid):
					if is_met:
						var bv: Array = BigFrac.from_variant(elite_cons_map[gid])
						if bv.is_empty():
							return _fail_from_state()
						elite_lux_bonus = BigFrac.add(elite_lux_bonus, bv)
					else:
						var pen_l: Array = BigFrac.from_variant(nec_map[gid])
						if pen_l.is_empty():
							return _fail_from_state()
						unmet_penalty = BigFrac.add(unmet_penalty, pen_l)
				elif not is_met:
					base_all_met = false
					var pen_b: Array = BigFrac.from_variant(nec_map[gid])
					if pen_b.is_empty():
						return _fail_from_state()
					unmet_penalty = BigFrac.add(unmet_penalty, pen_b)
			if (not base_all_met) or BigFrac.cmp(BigFrac.add(config["base_cap"], elite_lux_bonus), config["sat_max"]) < 0:
				has_unmet = true
		else:
			for gid in nec_goods:
				var lkey: String = "%d%s%s" % [cls, KEY_SEP, gid]
				if not sat_lookup.get(lkey, false):
					has_unmet = true
					var pen: Array = BigFrac.from_variant(nec_map[gid])
					if pen.is_empty():
						return _fail_from_state()
					unmet_penalty = BigFrac.add(unmet_penalty, pen)

		if has_unmet:
			var ratio: Array = BigFrac.div(cur, config["sat_max"])
			var speed_factor: Array = BigFrac.max_val(config["shortage_min_speed_ratio"], ratio)
			var new_val: Array = BigFrac.sub(cur, BigFrac.mul(unmet_penalty, speed_factor))
			updated[cls] = BigFrac.max_val(zero, new_val)
		else:
			var cons_map: Dictionary = consumer_good_bonuses.get(cls, {})
			var target: Array
			if cons_map.is_empty():
				target = config["sat_max"]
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
				target = BigFrac.min_val(config["sat_max"], BigFrac.add(config["base_cap"], bonus))

			var c: int = BigFrac.cmp(cur, target)
			if c < 0:
				updated[cls] = BigFrac.min_val(target, BigFrac.add(cur, config["rise_step"]))
			elif c > 0:
				updated[cls] = BigFrac.max_val(target, BigFrac.sub(cur, config["fall_step"]))
			else:
				updated[cls] = cur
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

static func _remove_from_class_workers(
		cls: int, count: int, pops: Dictionary, ws_by_class: Dictionary,
		ws_workers: Dictionary, ws_target: Dictionary,
		employed_by_class: Dictionary, vacancies_by_class: Dictionary) -> void:
	if count <= 0:
		return
	var unemp: int = pops[cls] - employed_by_class[cls]
	var from_employed: int = count - unemp
	if from_employed > 0:
		var active_weights: Array = []
		for w in ws_by_class[cls]:
			var act: int = ws_workers[w["workshop_id"]]
			if act > 0:
				active_weights.append([w["workshop_id"], act])
		var taken: Dictionary = allocate_largest_remainder(from_employed, active_weights)["allocations"]
		var emp_delta: int = 0
		var vac_delta: int = 0
		for bid in taken:
			var dec: int = taken[bid]
			if dec > 0:
				var old_act: int = ws_workers[bid]
				var new_act: int = old_act - dec
				ws_workers[bid] = new_act
				emp_delta += dec
				var tgt: int = ws_target[bid]
				var old_vac: int = maxi(0, tgt - old_act)
				var new_vac: int = maxi(0, tgt - new_act)
				vac_delta += new_vac - old_vac
		employed_by_class[cls] -= emp_delta
		vacancies_by_class[cls] += vac_delta


static func _assign_to_class_vacancies(
		cls: int, count: int, ws_by_class: Dictionary,
		ws_workers: Dictionary, ws_target: Dictionary,
		employed_by_class: Dictionary, vacancies_by_class: Dictionary) -> void:
	if count <= 0:
		return
	var vac_weights: Array = []
	for w in ws_by_class[cls]:
		var wid: String = w["workshop_id"]
		var vac: int = ws_target[wid] - ws_workers[wid]
		if vac > 0:
			vac_weights.append([wid, vac])
	var added: Dictionary = allocate_largest_remainder(count, vac_weights)["allocations"]
	var emp_delta: int = 0
	var vac_delta: int = 0
	for bid in added:
		var inc: int = added[bid]
		if inc > 0:
			var old_act: int = ws_workers[bid]
			var new_act: int = old_act + inc
			ws_workers[bid] = new_act
			emp_delta += inc
			var tgt: int = ws_target[bid]
			var old_vac: int = tgt - old_act
			var new_vac: int = maxi(0, tgt - new_act)
			vac_delta += new_vac - old_vac
	employed_by_class[cls] += emp_delta
	vacancies_by_class[cls] += vac_delta


## 嚴格依 economy_v7.md §6 五步順序執行同日人口流動（含 BigFrac 小數餘數滾存與條件中斷歸零）。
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
	var ws_by_class: Dictionary = {}
	var employed_by_class: Dictionary = {}
	var vacancies_by_class: Dictionary = {}
	for cls in Settlement.EMPLOYABLE_CLASSES:
		ws_by_class[cls] = []
		employed_by_class[cls] = 0
		vacancies_by_class[cls] = 0
	for w in sorted_ws:
		var wid: String = w["workshop_id"]
		var act: int = w["active_workers"]
		var tgt: int = workshop_target_max_workers(w)
		ws_workers[wid] = act
		ws_target[wid] = tgt
		var wcls: int = w["worker_class"]
		ws_by_class[wcls].append(w)
		employed_by_class[wcls] += act
		if tgt > act:
			vacancies_by_class[wcls] += tgt - act

	for cls in Settlement.EMPLOYABLE_CLASSES:
		if employed_by_class[cls] > pops[cls]:
			return _fail_dict(ERR_VALUE)

	var start_total_pop: int = 0
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		start_total_pop += pops[cls]
	var empty_beds_for_today: int = maxi(0, total_beds - start_total_pop)

	var sat_max: Array = config["sat_max"]
	var mig_thresh: Array = config["migration_threshold"]
	var zero: Array = BigFrac.zero()
	var RICH: int = Settlement.ResidentClass.RICH
	var ELITE: int = Settlement.ResidentClass.ELITE
	var MIDDLE: int = Settlement.ResidentClass.MIDDLE
	var POOR: int = Settlement.ResidentClass.POOR

	# === 步驟 1：升級（由高至低：精英→富人、中產→精英、貧民→中產） ===
	var up_e_res: Array = _accumulate_and_take(
		next_upgrade_rem.get(ELITE, zero),
		BigFrac.mul(BigFrac.from_int(pops[ELITE]), config["daily_upgrade_rate_cap"]),
		pops[ELITE] > 0 and BigFrac.cmp(sats[ELITE], sat_max) >= 0,
		pops[ELITE])
	var upgraded_e_to_r: int = up_e_res[0]
	next_upgrade_rem[ELITE] = up_e_res[1]
	if upgraded_e_to_r > 0:
		_remove_from_class_workers(ELITE, upgraded_e_to_r, pops, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)
		pops[ELITE] -= upgraded_e_to_r
		pops[RICH] += upgraded_e_to_r

	var elite_vac: int = vacancies_by_class[ELITE]
	var up_m_res: Array = _accumulate_and_take(
		next_upgrade_rem.get(MIDDLE, zero),
		BigFrac.mul(BigFrac.from_int(pops[MIDDLE]), config["daily_upgrade_rate_cap"]),
		pops[MIDDLE] > 0 and BigFrac.cmp(sats[MIDDLE], sat_max) >= 0 and elite_vac > 0,
		mini(pops[MIDDLE], elite_vac))
	var upgraded_m_to_e: int = up_m_res[0]
	next_upgrade_rem[MIDDLE] = up_m_res[1]
	if upgraded_m_to_e > 0:
		_remove_from_class_workers(MIDDLE, upgraded_m_to_e, pops, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)
		pops[MIDDLE] -= upgraded_m_to_e
		pops[ELITE] += upgraded_m_to_e
		_assign_to_class_vacancies(ELITE, upgraded_m_to_e, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)

	var middle_vac: int = vacancies_by_class[MIDDLE]
	var up_p_res: Array = _accumulate_and_take(
		next_upgrade_rem.get(POOR, zero),
		BigFrac.mul(BigFrac.from_int(pops[POOR]), config["daily_upgrade_rate_cap"]),
		pops[POOR] > 0 and BigFrac.cmp(sats[POOR], sat_max) >= 0 and middle_vac > 0,
		mini(pops[POOR], middle_vac))
	var upgraded_p_to_m: int = up_p_res[0]
	next_upgrade_rem[POOR] = up_p_res[1]
	if upgraded_p_to_m > 0:
		_remove_from_class_workers(POOR, upgraded_p_to_m, pops, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)
		pops[POOR] -= upgraded_p_to_m
		pops[MIDDLE] += upgraded_p_to_m
		_assign_to_class_vacancies(MIDDLE, upgraded_p_to_m, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)

	# === 步驟 2：本城補職 ===
	var local_hired: Dictionary = {}
	for cls in Settlement.EMPLOYABLE_CLASSES:
		var unemp: int = pops[cls] - employed_by_class[cls]
		var hired: int = mini(unemp, vacancies_by_class[cls])
		_assign_to_class_vacancies(cls, hired, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)
		local_hired[cls] = hired

	# === 步驟 3：貧民遷入 ===
	var poor_vac: int = vacancies_by_class[POOR]
	var unemp_poor_before_mig: int = pops[POOR] - employed_by_class[POOR]
	var unemp_room: int = maxi(0, config["unemployed_poor_migration_threshold"] - unemp_poor_before_mig)
	var max_mig_cap: int = mini(empty_beds_for_today, poor_vac + unemp_room)
	var mig_excess: Array = BigFrac.max_val(zero, BigFrac.sub(sats[POOR], mig_thresh))
	var mig_res: Array = _accumulate_and_take(
		prev_rem["poor_migration"],
		BigFrac.mul(mig_excess, config["migration_speed_per_point"]),
		BigFrac.cmp(sats[POOR], mig_thresh) > 0 and max_mig_cap > 0,
		max_mig_cap)
	var total_mig_today: int = mig_res[0]
	var next_mig_rem: Array = mig_res[1]
	var migrated_to_jobs: int = mini(total_mig_today, poor_vac)
	var migrated_unemployed: int = total_mig_today - migrated_to_jobs
	if migrated_to_jobs > 0:
		pops[POOR] += migrated_to_jobs
		_assign_to_class_vacancies(POOR, migrated_to_jobs, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)
		empty_beds_for_today -= migrated_to_jobs
	if migrated_unemployed > 0:
		pops[POOR] += migrated_unemployed
		empty_beds_for_today -= migrated_unemployed

	# === 步驟 4：本輪仍失業者降級（同時判定，每人至多降一級，當日不再補職） ===
	var unemp_elite_before_demote: int = pops[ELITE] - employed_by_class[ELITE]
	var unemp_middle_before_demote: int = pops[MIDDLE] - employed_by_class[MIDDLE]
	var dem_e_res: Array = _accumulate_and_take(
		next_unemp_demote_rem.get(ELITE, zero),
		BigFrac.mul(BigFrac.from_int(unemp_elite_before_demote), config["daily_unemployed_demote_ratio"]),
		unemp_elite_before_demote > 0,
		unemp_elite_before_demote)
	var demoted_e_to_m: int = dem_e_res[0]
	next_unemp_demote_rem[ELITE] = dem_e_res[1]

	var dem_m_res: Array = _accumulate_and_take(
		next_unemp_demote_rem.get(MIDDLE, zero),
		BigFrac.mul(BigFrac.from_int(unemp_middle_before_demote), config["daily_unemployed_demote_ratio"]),
		unemp_middle_before_demote > 0,
		unemp_middle_before_demote)
	var demoted_m_to_p: int = dem_m_res[0]
	next_unemp_demote_rem[MIDDLE] = dem_m_res[1]

	pops[ELITE] -= demoted_e_to_m
	pops[MIDDLE] += demoted_e_to_m - demoted_m_to_p
	pops[POOR] += demoted_m_to_p

	# === 步驟 5：富人退級與各階層離城 ===
	var pre_step5_pops: Dictionary = pops.duplicate()
	var rich_dem_thresh: Array = config["rich_demote_threshold"]
	var rich_deficit: Array = BigFrac.max_val(zero, BigFrac.sub(rich_dem_thresh, sats[RICH]))
	var dem_r_res: Array = _accumulate_and_take(
		prev_rem["rich_demote"],
		BigFrac.mul(BigFrac.mul(BigFrac.from_int(pre_step5_pops[RICH]), rich_deficit), config["rich_demote_speed_per_point"]),
		pre_step5_pops[RICH] > 0 and BigFrac.cmp(sats[RICH], rich_dem_thresh) < 0,
		pre_step5_pops[RICH])
	var demoted_r_to_e: int = dem_r_res[0]
	var next_rich_demote_rem: Array = dem_r_res[1]
	if demoted_r_to_e > 0:
		pops[RICH] -= demoted_r_to_e
		pops[ELITE] += demoted_r_to_e

	# P1 單調貧民保底（BigInt 精確計算，對應 population.py L598-612）。
	var moth_weight: Array = config["mothballed_poor_floor_weight"]
	var m_num: PackedInt64Array = moth_weight[0]
	var m_den: PackedInt64Array = moth_weight[1]
	var vac_ratio: Array = config["poor_floor_vacancy_ratio"]
	var v_num: PackedInt64Array = vac_ratio[0]
	var v_den: PackedInt64Array = vac_ratio[1]
	var scaled_poor_slots: PackedInt64Array = BigInt.zero()
	for w in ws_by_class[POOR]:
		var wid: String = w["workshop_id"]
		if w["is_city_owned"] and not BigInt.is_zero(m_num):
			var tgt_scaled: PackedInt64Array = BigInt.mul(BigInt.from_int(ws_target[wid]), m_den)
			var floor_scaled: PackedInt64Array = BigInt.mul(BigInt.from_int(w["max_workers"]), m_num)
			scaled_poor_slots = BigInt.add(
				scaled_poor_slots,
				tgt_scaled if BigInt.cmp(tgt_scaled, floor_scaled) >= 0 else floor_scaled)
		elif not w["is_mothballed"]:
			scaled_poor_slots = BigInt.add(scaled_poor_slots, BigInt.mul(BigInt.from_int(ws_target[wid]), m_den))
	var poor_floor: int = BigInt.to_int(
		BigInt.floor_div(BigInt.mul(scaled_poor_slots, v_num), BigInt.mul(m_den, v_den)))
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
		var eligible_pop: int = pops[RICH] if cls == RICH else pre_step5_pops[cls]
		var leave_cap: int = maxi(0, pops[POOR] - poor_floor) if cls == POOR else eligible_pop
		var deficit: Array = BigFrac.max_val(zero, BigFrac.sub(leave_thresh, sats[cls]))
		var lv_res: Array = _accumulate_and_take(
			next_leave_rem.get(cls, zero),
			BigFrac.mul(BigFrac.mul(BigFrac.from_int(eligible_pop), deficit), leave_speed),
			eligible_pop > 0 and BigFrac.cmp(sats[cls], leave_thresh) < 0 and leave_cap > 0,
			leave_cap)
		var actual_leave: int = lv_res[0]
		next_leave_rem[cls] = lv_res[1]
		if actual_leave > 0:
			if cls in Settlement.EMPLOYABLE_CLASSES:
				_remove_from_class_workers(cls, actual_leave, pops, ws_by_class, ws_workers, ws_target, employed_by_class, vacancies_by_class)
			pops[cls] -= actual_leave
		left_by_class[cls] = actual_leave

	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if pops[cls] == 0:
			sats[cls] = mig_thresh

	var total_migrated: int = migrated_to_jobs + migrated_unemployed
	var total_left: int = 0
	var end_total_pop: int = 0
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		total_left += left_by_class[cls]
		end_total_pop += pops[cls]
	if start_total_pop + total_migrated - total_left != end_total_pop:
		return _fail_dict(ERR_RUNTIME)

	var final_workshops: Array = []
	for w in sorted_ws:
		var wid: String = w["workshop_id"]
		if ws_workers[wid] == w["active_workers"]:
			final_workshops.append(w)
		else:
			var nw: Dictionary = w.duplicate()
			nw["active_workers"] = ws_workers[wid]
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
		},
	}
