extends RefCounted
## L2 商會戰略顧問模組（1:1 移植 Python src/silver_sim/trader_advisor.py）。
##
## 設計原則（M3B 方案 3A-1）：
##   1. 完全無狀態、零副作用、零浮點（100% 純 64-bit int ＋ BigInt／BigFrac 精確分數）。
##   2. 任意有理數距離指數 alpha = p/q 透過 BigInt 純整數 10^18 精度開 q 次方根計算並快取，
##      絕不寫死 1.20 / 1.00 / 0.90，亦絕不寫死任何船型 ID 或貨名。
##   3. 以標準化 PortIntelSnapshot 字典輸入，與尚未移植之 trader_ai / broker_intel 零耦合。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Pricing = preload("res://core/economy/pricing.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"

## 商號流派常數（對應 Python MerchantArchetype；規格已定）。
const ARCHETYPE_REGIONAL_STAPLE: String = "regional_staple"
const ARCHETYPE_TRUNK_MERCHANT: String = "trunk_merchant"
const ARCHETYPE_VENTURE_ARBITRAGEUR: String = "venture_arbitrageur"
const ALL_ARCHETYPES: PackedStringArray = [
	ARCHETYPE_REGIONAL_STAPLE,
	ARCHETYPE_TRUNK_MERCHANT,
	ARCHETYPE_VENTURE_ARBITRAGEUR,
]

## 船隊戰略委任角色常數（對應 Python MandateRole；規格已定）。
const ROLE_STAPLE_FEEDER_LOOP: String = "staple_feeder_loop"
const ROLE_TRUNK_TRADE_LOOP: String = "trunk_trade_loop"
const ROLE_OPPORTUNIST_ROAMER: String = "opportunist_roamer"
const ALL_ROLES: PackedStringArray = [
	ROLE_STAPLE_FEEDER_LOOP,
	ROLE_TRUNK_TRADE_LOOP,
	ROLE_OPPORTUNIST_ROAMER,
]

## 複合字典鍵分隔符（避免以 Array 作 Dictionary 鍵）。
const KEY_SEP: String = "\u001f"
const PAIR_SEP: String = "->"

## 純整數開 q 次方根精度倍率（10^18 < INT64_MAX；用途：距離指數 alpha = p/q 定點精確開方；來源：M3B 方案 3A-1 已定）。
const POWER_ROOT_SCALE: int = 1000000000000000000

## 結構性規則邊界與分層常數（來源：trader_advisor.py 規格已定）。
const MIN_LOOP_STOPS: int = 2
const MIN_POSITIVE_SCORE: int = 1
const MIN_TRIPARTITE_POOL_PORTS: int = 2
const TRIANGLE_LEGS_MIN: int = 1
const TRIANGLE_LEGS_MAX: int = 3
const HALF_LINERS_DIVISOR: int = 2

const TIER_NORMAL: int = 0
const TIER_EXTERNAL_FEEDER: int = 1
const TIER_HOME_RESCUE_OTHER: int = 2
const TIER_HOME_RESCUE_URGENT: int = 3

const DRAFT_DEEP_FLAG: int = 1
const DRAFT_SHALLOW_FLAG: int = 0
const DISJOINT_YES: int = 1
const DISJOINT_NO: int = 0

## 理由標籤常數（與 Python reason_tag 字串完全對齊）。
const REASON_INVALID_TOO_SHORT: String = "INVALID:too_short"
const REASON_INVALID_MISSING_LEG: String = "INVALID:missing_leg"
const REASON_INVALID_DENOM: String = "INVALID:denom"
const REASON_NO_PROFIT: String = "NO_PROFIT"
const REASON_NO_VIABLE_LOOP: String = "NO_VIABLE_LOOP"
const REASON_ROAMER_DISABLED: String = "ROAMER:liner_loops_disabled"
const REASON_ROAMER_FLEXIBLE: String = "ROAMER:flexible_arbitrage"
const REASON_ROAMER_FALLBACK: String = "ROAMER:fallback_no_viable_loop"
const REASON_FEEDER_PREFIX: String = "FEEDER:staple@"
const REASON_TRUNK_URGENT_PREFIX: String = "TRUNK:urgent@"
const REASON_TRUNK_PREFIX: String = "TRUNK:"
const REASON_HOME_FEEDER_PREFIX: String = "HOME_FEEDER:"

const CONFIG_BOOL_KEYS: PackedStringArray = [
	"enabled",
	"enable_liner_loops",
	"enable_archetypes",
	"enable_burn_memory",
	"enable_staple_feeder_bonus",
	"enable_mandate_hysteresis",
	"enable_liner_circuit_breaker",
	"prefer_shallow_draft_for_feeder",
]

const CONFIG_ARCHETYPE_MAP_KEYS: PackedStringArray = [
	"distance_exponent_by_archetype",
	"staple_score_multiplier_by_archetype",
	"trunk_specialty_multiplier_by_archetype",
	"urgent_shortage_multiplier_by_archetype",
]

## 純數學開方快取 (total_ticks, ticks_per_day, p, q) -> BigFrac（無關任何遊戲狀態，零副作用）。
static var _POW_DENOM_CACHE: Dictionary = {}


static func _err(kind: String) -> Dictionary:
	return {"ok": false, "error": kind}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return _err(e if e != "" else ERR_VALUE)


static func pair_key(from_id: String, to_id: String) -> String:
	return "%s%s%s" % [from_id, PAIR_SEP, to_id]


static func burn_key(port_id: String, good_id: String) -> String:
	return "%s%s%s" % [port_id, KEY_SEP, good_id]


static func _parse_frac(v: Variant) -> Array:
	Int128Math.clear_error()
	if v is PackedInt64Array and (v as PackedInt64Array).size() == 2:
		return BigFrac.from_int_frac(v)
	return BigFrac.from_variant(v)


static func _is_valid_int(v: Variant) -> bool:
	return typeof(v) == TYPE_INT


static func _require_positive_frac(v: Variant) -> Array:
	var bf: Array = _parse_frac(v)
	if bf.is_empty():
		return []
	if BigFrac.sign_of(bf) <= 0:
		Int128Math._fail(ERR_VALUE)
		return []
	return bf


static func _require_nonneg_frac(v: Variant) -> Array:
	var bf: Array = _parse_frac(v)
	if bf.is_empty():
		return []
	if BigFrac.sign_of(bf) < 0:
		Int128Math._fail(ERR_VALUE)
		return []
	return bf


# ================================================================ 公開建構介面

## 驗證並建立 L2 商會顧問設定字典（零硬編碼預設數值；與 Python TraderAdvisorConfig.__post_init__ 對齊）。
static func make_config(fields: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in CONFIG_BOOL_KEYS:
		if not fields.has(k):
			return _err(ERR_VALUE)
		var bv: Variant = fields[k]
		if typeof(bv) != TYPE_BOOL:
			return _err(ERR_VALUE)
		out[k] = bv

	var int_min_bounds: Dictionary = {
		"review_interval_days": 1,
		"emergency_replan_cooldown_days": 0,
		"broken_loop_replan_delay_ticks": 0,
		"broken_consecutive_unprofitable_legs": 1,
		"roamer_exact_shortlist_size": 1,
		"max_triangle_loops_per_anchor": 0,
		"triangle_neighbor_pool_size": 1,
		"max_focus_goods_per_mandate": 1,
		"score_scale": 1,
		"burn_memory_horizon_days": 1,
		"ticks_per_day": 1,
		"port_min_stay_ticks": 0,
		"min_voyage_ticks": 1,
	}
	for k in int_min_bounds:
		if not fields.has(k) or not _is_valid_int(fields[k]):
			return _err(ERR_VALUE)
		var iv: int = fields[k]
		if iv < int(int_min_bounds[k]):
			return _err(ERR_VALUE)
		out[k] = iv

	if not fields.has("triangle_min_complementary_legs") or not _is_valid_int(fields["triangle_min_complementary_legs"]):
		return _err(ERR_VALUE)
	var tri_legs: int = fields["triangle_min_complementary_legs"]
	if tri_legs < TRIANGLE_LEGS_MIN or tri_legs > TRIANGLE_LEGS_MAX:
		return _err(ERR_VALUE)
	out["triangle_min_complementary_legs"] = tri_legs

	var one_bf: Array = BigFrac.one()
	var scalar_specs: Array = [
		["mandate_switch_hysteresis_ratio", "ge_one"],
		["staple_feeder_low_stock_days", "nonneg"],
		["home_staple_deficit_stock_days", "nonneg"],
		["home_staple_recovery_stock_days", "nonneg"],
		["home_staple_self_rescue_bonus", "ge_one"],
		["staple_feeder_bonus_multiplier", "ge_one"],
		["liner_fleet_ratio", "unit_interval"],
		["burn_realization_threshold", "unit_interval"],
		["burn_initial_discount_ratio", "unit_interval"],
		["algebraic_dest_depth_days", "pos"],
		["default_good_cargo_space", "pos"],
	]
	for spec in scalar_specs:
		var k: String = spec[0]
		var mode: String = spec[1]
		if not fields.has(k):
			return _err(ERR_VALUE)
		var bf: Array = _parse_frac(fields[k])
		if bf.is_empty():
			return _fail_from_state()
		if mode == "ge_one" and BigFrac.cmp(bf, one_bf) < 0:
			return _err(ERR_VALUE)
		elif mode == "nonneg" and BigFrac.sign_of(bf) < 0:
			return _err(ERR_VALUE)
		elif mode == "pos" and BigFrac.sign_of(bf) <= 0:
			return _err(ERR_VALUE)
		elif mode == "unit_interval" and (BigFrac.sign_of(bf) < 0 or BigFrac.cmp(bf, one_bf) > 0):
			return _err(ERR_VALUE)
		out[k] = bf

	if BigFrac.cmp(out["home_staple_recovery_stock_days"], out["home_staple_deficit_stock_days"]) < 0:
		return _err(ERR_VALUE)

	for mk in CONFIG_ARCHETYPE_MAP_KEYS:
		if not fields.has(mk) or not (fields[mk] is Dictionary):
			return _err(ERR_VALUE)
		var src_map: Dictionary = fields[mk]
		var norm_map: Dictionary = {}
		for arch in ALL_ARCHETYPES:
			if not src_map.has(arch):
				return _err(ERR_VALUE)
			var abf: Array = _require_positive_frac(src_map[arch])
			if abf.is_empty():
				return _fail_from_state()
			if mk == "distance_exponent_by_archetype":
				Int128Math.clear_error()
				BigInt.to_int(abf[0])
				BigInt.to_int(abf[1])
				if Int128Math.last_error != "":
					return _fail_from_state()
			norm_map[arch] = abf
		out[mk] = norm_map

	var per_good_sp: Dictionary = {}
	if fields.has("per_good_cargo_spaces") and fields["per_good_cargo_spaces"] != null:
		if not (fields["per_good_cargo_spaces"] is Dictionary):
			return _err(ERR_TYPE)
		var raw_pg: Dictionary = fields["per_good_cargo_spaces"]
		for gid in raw_pg:
			var sp_bf: Array = _parse_frac(raw_pg[gid])
			if sp_bf.is_empty():
				return _fail_from_state()
			per_good_sp[String(gid)] = sp_bf
	out["per_good_cargo_spaces"] = per_good_sp

	var staple_set: Dictionary = {}
	var staple_sorted: Array = []
	if fields.has("staple_good_ids") and fields["staple_good_ids"] != null:
		var raw_st: Variant = fields["staple_good_ids"]
		if raw_st is Dictionary:
			for gid in (raw_st as Dictionary):
				if bool((raw_st as Dictionary)[gid]):
					staple_set[String(gid)] = true
		elif raw_st is Array or raw_st is PackedStringArray:
			for gid in raw_st:
				staple_set[String(gid)] = true
		else:
			return _err(ERR_TYPE)
	for gid in staple_set:
		staple_sorted.append(gid)
	staple_sorted.sort()
	out["staple_good_ids"] = staple_set
	out["staple_good_ids_sorted"] = staple_sorted
	return {"ok": true, "config": out}


## 建立標準化港口市場情報快照 PortIntelSnapshot（完全獨立於 trader_ai / broker_intel）。
static func make_port_intel_snapshot(fields: Dictionary) -> Dictionary:
	var cid: Variant = fields.get("city_id", "")
	if typeof(cid) != TYPE_STRING or String(cid).is_empty():
		return _err(ERR_VALUE)
	var city_id: String = cid

	var q_scale: Variant = fields.get("qty_scale", 0)
	var m_scale: Variant = fields.get("money_scale", 0)
	if not _is_valid_int(q_scale) or int(q_scale) < 1:
		return _err(ERR_VALUE)
	if not _is_valid_int(m_scale) or int(m_scale) < 1:
		return _err(ERR_VALUE)
	var qty_scale: int = int(q_scale)
	var money_scale: int = int(m_scale)

	var obs_tick: Variant = fields.get("observed_tick", 0)
	if not _is_valid_int(obs_tick) or int(obs_tick) < 0:
		return _err(ERR_VALUE)

	if not fields.has("trade_tax_rate"):
		return _err(ERR_VALUE)
	var tax_bf: Array = _require_nonneg_frac(fields["trade_tax_rate"])
	if tax_bf.is_empty():
		return _fail_from_state()

	var pm: Variant = fields.get("price_model", null)
	if pm == null or not (pm is Object) or not (pm as Object).has_method("eval_price_and_band_at_days_big"):
		return _err(ERR_TYPE)

	if not fields.has("daily_consumption") or not (fields["daily_consumption"] is Dictionary):
		return _err(ERR_TYPE)
	var daily_cons: Dictionary = {}
	for gid in (fields["daily_consumption"] as Dictionary):
		var c_bf: Array = _require_nonneg_frac(fields["daily_consumption"][gid])
		if c_bf.is_empty():
			return _fail_from_state()
		daily_cons[String(gid)] = c_bf

	var spec_set: Dictionary = {}
	var raw_spec: Variant = fields.get("specialty_goods", [])
	if raw_spec is Dictionary:
		for gid in (raw_spec as Dictionary):
			if bool((raw_spec as Dictionary)[gid]):
				spec_set[String(gid)] = true
	elif raw_spec is Array or raw_spec is PackedStringArray:
		for gid in raw_spec:
			spec_set[String(gid)] = true
	else:
		return _err(ERR_TYPE)

	if not fields.has("stocks_by_good") or not (fields["stocks_by_good"] is Dictionary):
		return _err(ERR_TYPE)
	var stocks: Dictionary = {}
	var raw_stocks: Dictionary = fields["stocks_by_good"]
	for gid in raw_stocks:
		var gs: String = String(gid)
		if gs.is_empty() or not _is_valid_int(raw_stocks[gid]) or int(raw_stocks[gid]) < 0:
			return _err(ERR_VALUE)
		stocks[gs] = int(raw_stocks[gid])

	var buy_orders: Dictionary = {}
	if fields.has("buy_orders_by_good") and fields["buy_orders_by_good"] != null:
		if not (fields["buy_orders_by_good"] is Dictionary):
			return _err(ERR_TYPE)
		var raw_orders: Dictionary = fields["buy_orders_by_good"]
		for gid in raw_orders:
			var gs: String = String(gid)
			if gs.is_empty() or not (raw_orders[gid] is Array):
				return _err(ERR_VALUE)
			var arr: Array = []
			for entry in (raw_orders[gid] as Array):
				if not (entry is Dictionary):
					return _err(ERR_TYPE)
				var rq: Variant = (entry as Dictionary).get("remaining_qty_raw", -1)
				if not _is_valid_int(rq) or int(rq) < 0:
					return _err(ERR_VALUE)
				var px_bf: Array = _parse_frac((entry as Dictionary).get("effective_unit_price", null))
				if px_bf.is_empty():
					return _fail_from_state()
				arr.append({
					"remaining_qty_raw": int(rq),
					"effective_unit_price": px_bf,
				})
			if not arr.is_empty():
				arr.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
					return BigFrac.cmp(a["effective_unit_price"], b["effective_unit_price"]) > 0)
				buy_orders[gs] = arr

	var true_dc: Variant = null
	if fields.has("true_daily_consumption") and fields["true_daily_consumption"] != null:
		if not (fields["true_daily_consumption"] is Dictionary):
			return _err(ERR_TYPE)
		var td: Dictionary = {}
		for gid in (fields["true_daily_consumption"] as Dictionary):
			var tc_bf: Array = _require_nonneg_frac(fields["true_daily_consumption"][gid])
			if tc_bf.is_empty():
				return _fail_from_state()
			td[String(gid)] = tc_bf
		true_dc = td

	var local_prod: Variant = null
	var pos_prod_set: Dictionary = {}
	if fields.has("local_daily_production") and fields["local_daily_production"] != null:
		if not (fields["local_daily_production"] is Dictionary):
			return _err(ERR_TYPE)
		var lp: Dictionary = {}
		for gid in (fields["local_daily_production"] as Dictionary):
			var lp_bf: Array = _parse_frac(fields["local_daily_production"][gid])
			if lp_bf.is_empty():
				return _fail_from_state()
			if BigFrac.sign_of(lp_bf) > 0:
				var gs: String = String(gid)
				lp[gs] = lp_bf
				pos_prod_set[gs] = true
		local_prod = lp

	var tradable_set: Dictionary = {}
	for gid in stocks:
		tradable_set[gid] = true
	for gid in daily_cons:
		tradable_set[gid] = true
	for gid in buy_orders:
		tradable_set[gid] = true
	var tradable_goods: Array = tradable_set.keys()
	tradable_goods.sort()

	var zero_bf: Array = BigFrac.zero()
	var stocks_bf: Dictionary = {}
	for gid in stocks:
		var raw_q: int = int(stocks[gid])
		if raw_q > 0:
			stocks_bf[gid] = BigFrac.make_ints(raw_q, qty_scale)
	var net_drawdown: Dictionary = {}
	for gid in tradable_goods:
		var tc_bf: Array
		if true_dc != null:
			var tdc_d: Dictionary = true_dc
			tc_bf = tdc_d[gid] if tdc_d.has(gid) else zero_bf
		else:
			tc_bf = daily_cons[gid] if daily_cons.has(gid) else zero_bf
		var lp_bf: Array = (local_prod as Dictionary)[gid] if (local_prod != null and (local_prod as Dictionary).has(gid)) else zero_bf
		var net_bf: Array = BigFrac.sub(tc_bf, lp_bf)
		if BigFrac.sign_of(net_bf) > 0:
			net_drawdown[gid] = net_bf

	var one_bf: Array = BigFrac.one()
	return {
		"ok": true,
		"intel": {
			"city_id": city_id,
			"qty_scale": qty_scale,
			"money_scale": money_scale,
			"trade_tax_rate": tax_bf,
			"k_buy": BigFrac.add(one_bf, tax_bf),
			"k_sell": BigFrac.sub(one_bf, tax_bf),
			"price_model": pm,
			"daily_consumption": daily_cons,
			"specialty_set": spec_set,
			"stocks_by_good": stocks,
			"stocks_bf": stocks_bf,
			"net_drawdown_by_good": net_drawdown,
			"observed_tick": int(obs_tick),
			"buy_orders_by_good": buy_orders,
			"true_daily_consumption": true_dc,
			"local_daily_production": local_prod,
			"pos_prod_set": pos_prod_set,
			"tradable_goods": tradable_goods,
		},
	}


## 建立船隊純資料規格摘要 FleetProfile。
static func make_fleet_profile(fields: Dictionary) -> Dictionary:
	var fid: Variant = fields.get("fleet_id", "")
	if typeof(fid) != TYPE_STRING or String(fid).is_empty():
		return _err(ERR_VALUE)
	var hp: Variant = fields.get("home_port_id", null)
	if hp != null and (typeof(hp) != TYPE_STRING or String(hp).is_empty()):
		return _err(ERR_VALUE)
	var bth: Variant = fields.get("bound_to_home_port", null)
	if typeof(bth) != TYPE_BOOL:
		return _err(ERR_VALUE)
	var cur_p: Variant = fields.get("current_or_dest_port_id", "")
	if typeof(cur_p) != TYPE_STRING or String(cur_p).is_empty():
		return _err(ERR_VALUE)
	var cap_bf: Array = _parse_frac(fields.get("cargo_capacity", null))
	if cap_bf.is_empty():
		return _fail_from_state()
	var spd_bf: Array = _parse_frac(fields.get("speed_cells_per_tick", null))
	if spd_bf.is_empty():
		return _fail_from_state()
	var has_deep: Variant = fields.get("has_deep_draft_ship", false)
	if typeof(has_deep) != TYPE_BOOL:
		return _err(ERR_VALUE)
	var deep_cap_bf: Array = _parse_frac(fields.get("deep_draft_cargo_capacity", 0))
	if deep_cap_bf.is_empty():
		return _fail_from_state()
	return {
		"ok": true,
		"fleet": {
			"fleet_id": String(fid),
			"home_port_id": hp,
			"bound_to_home_port": bool(bth),
			"current_or_dest_port_id": String(cur_p),
			"cargo_capacity": cap_bf,
			"speed_cells_per_tick": spd_bf,
			"has_deep_draft_ship": bool(has_deep),
			"deep_draft_cargo_capacity": deep_cap_bf,
		},
	}


## 建立私帳交易踩坑記憶檢視 MerchantTradeMemoryView。
static func make_trade_memory(records: Array) -> Dictionary:
	var mp: Dictionary = {}
	for rec in records:
		if not (rec is Dictionary):
			return _err(ERR_TYPE)
		var pid: Variant = (rec as Dictionary).get("port_id", "")
		var gid: Variant = (rec as Dictionary).get("good_id", "")
		var tick: Variant = (rec as Dictionary).get("last_burn_tick", null)
		if typeof(pid) != TYPE_STRING or typeof(gid) != TYPE_STRING or not _is_valid_int(tick):
			return _err(ERR_VALUE)
		var sev_bf: Array = _parse_frac((rec as Dictionary).get("severity", 1))
		if sev_bf.is_empty():
			return _fail_from_state()
		mp[burn_key(String(pid), String(gid))] = {
			"port_id": String(pid),
			"good_id": String(gid),
			"last_burn_tick": int(tick),
			"severity": sev_bf,
		}
	return {"ok": true, "memory": {"records_by_key": mp}}


static func make_mandate(fleet_id: String, role: String, loop_ports: Array, focus_goods: Array, issued_tick: int, expected_daily_score: int, reason_tag: String, home_rescue_goods: Array = []) -> Dictionary:
	return {
		"fleet_id": fleet_id,
		"role": role,
		"loop_ports": loop_ports.duplicate(),
		"focus_goods": focus_goods.duplicate(),
		"issued_tick": issued_tick,
		"expected_daily_score": expected_daily_score,
		"reason_tag": reason_tag,
		"home_rescue_goods": home_rescue_goods.duplicate(),
	}


# ================================================================ 踩坑記憶與距離指數開方

## 計算特定港口×貨物於 current_tick 的踩坑記憶折減倍率（BigFrac；0 <= result <= 1）。
static func burn_multiplier(trade_memory: Variant, port_id: String, good_id: String, current_tick: int, config: Dictionary) -> Array:
	var one_bf: Array = BigFrac.one()
	if not config["enable_burn_memory"] or trade_memory == null:
		return one_bf
	var recs: Dictionary = (trade_memory as Dictionary).get("records_by_key", {})
	var k: String = burn_key(port_id, good_id)
	if not recs.has(k):
		return one_bf
	var rec: Dictionary = recs[k]
	var age_ticks: int = current_tick - int(rec["last_burn_tick"])
	if age_ticks < 0:
		return one_bf
	var horizon_ticks: int = int(config["burn_memory_horizon_days"]) * int(config["ticks_per_day"])
	if age_ticks >= horizon_ticks or horizon_ticks <= 0:
		return one_bf
	var disc_gap: Array = BigFrac.sub(one_bf, config["burn_initial_discount_ratio"])
	var floor_ratio: Array = BigFrac.sub(one_bf, BigFrac.mul(disc_gap, rec["severity"]))
	if BigFrac.sign_of(floor_ratio) < 0:
		floor_ratio = BigFrac.zero()
	if BigFrac.cmp(floor_ratio, one_bf) >= 0:
		return one_bf
	var recovery: Array = BigFrac.make_ints(age_ticks, horizon_ticks)
	return BigFrac.add(floor_ratio, BigFrac.mul(BigFrac.sub(one_bf, floor_ratio), recovery))


const MAX_POW_CACHE_ENTRIES: int = 4096
static var _global_pow_cache: Dictionary = {}


## 純整數精確計算 (total_ticks / ticks_per_day)^(p/q)，以 10^18 精度開 q 次方根並以 (total_ticks, p, q) 快取。
static func compute_loop_days_power(total_ticks: int, ticks_per_day: int, alpha_bf: Array, pow_cache: Dictionary) -> Array:
	var p: int = BigInt.to_int(alpha_bf[0])
	var q: int = BigInt.to_int(alpha_bf[1])
	var ckey: String = "%d|%d|%d|%d" % [total_ticks, ticks_per_day, p, q]
	if pow_cache.has(ckey):
		return pow_cache[ckey]
	if _global_pow_cache.has(ckey):
		var cached_g: Array = _global_pow_cache[ckey]
		pow_cache[ckey] = cached_g
		return cached_g
	var loop_days: Array = BigFrac.make_ints(total_ticks, ticks_per_day)
	var ld_n: PackedInt64Array = loop_days[0]
	var ld_d: PackedInt64Array = loop_days[1]
	var res: Array
	if q == 1:
		res = BigFrac.make(BigInt.pow_int(ld_n, p), BigInt.pow_int(ld_d, p))
	elif BigInt.eq(ld_n, ld_d):
		res = BigFrac.one()
	else:
		var scale_b: PackedInt64Array = BigInt.from_int(POWER_ROOT_SCALE)
		var num_p: PackedInt64Array = BigInt.pow_int(ld_n, p)
		var den_p: PackedInt64Array = BigInt.pow_int(ld_d, p)
		var scale_q: PackedInt64Array = BigInt.pow_int(scale_b, q)
		var radicand: PackedInt64Array = BigInt.floor_div(BigInt.mul(num_p, scale_q), den_p)
		var root_b: PackedInt64Array = BigInt.nth_root_floor(radicand, q)
		res = BigFrac.zero() if BigInt.is_zero(root_b) else BigFrac.make(root_b, scale_b)
	if _global_pow_cache.size() >= MAX_POW_CACHE_ENTRIES:
		_global_pow_cache.clear()
	_global_pow_cache[ckey] = res
	pow_cache[ckey] = res
	return res


# ================================================================ 快照唯讀取值輔助

static func _snap_stock_bf(snap: Dictionary, good_id: String) -> Array:
	var sbf: Dictionary = snap["stocks_bf"]
	return sbf[good_id] if sbf.has(good_id) else BigFrac.zero()


static func _snap_cons_ref_bf(snap: Dictionary, good_id: String) -> Array:
	var dc: Dictionary = snap["daily_consumption"]
	if not dc.has(good_id):
		return BigFrac.zero()
	return dc[good_id]


static func _snap_true_cons_bf(snap: Dictionary, good_id: String) -> Array:
	var tdc: Variant = snap["true_daily_consumption"]
	if tdc != null:
		var td: Dictionary = tdc
		return td[good_id] if td.has(good_id) else BigFrac.zero()
	return _snap_cons_ref_bf(snap, good_id)


static func _snap_local_prod_bf(snap: Dictionary, good_id: String) -> Array:
	var lp: Variant = snap["local_daily_production"]
	if lp != null:
		var lpd: Dictionary = lp
		return lpd[good_id] if lpd.has(good_id) else BigFrac.zero()
	return BigFrac.zero()


static func _snap_net_drawdown_bf(snap: Dictionary, good_id: String, _caches: Variant) -> Array:
	var nd: Dictionary = snap["net_drawdown_by_good"]
	return nd[good_id] if nd.has(good_id) else BigFrac.zero()


static func _snap_spot_and_band(snap: Dictionary, good_id: String, caches: Variant) -> Array:
	var cid: String = snap["city_id"]
	var skey: String = "%s%s%s" % [cid, KEY_SEP, good_id]
	if caches != null and (caches as Dictionary)["spot"].has(skey):
		return (caches as Dictionary)["spot"][skey]
	var cons_ref: Array = _snap_cons_ref_bf(snap, good_id)
	var pm: Pricing = snap["price_model"]
	var is_spec: bool = snap["specialty_set"].has(good_id)
	var res: Array
	if BigFrac.sign_of(cons_ref) <= 0:
		res = [pm.floor_price_big(good_id, is_spec), Pricing.BAND_4_GLUT]
	else:
		var days: Array = BigFrac.div(_snap_stock_bf(snap, good_id), cons_ref)
		res = pm.eval_price_and_band_at_days_raw_big(good_id, days, is_spec)
	if caches != null:
		(caches as Dictionary)["spot"][skey] = res
	return res


static func _has_any_overlap(list_a: Array, set_b: Dictionary) -> bool:
	for item in list_a:
		if set_b.has(item):
			return true
	return false


static func _compare_str_arrays(a: Array, b: Array) -> int:
	var n: int = mini(a.size(), b.size())
	for i in range(n):
		var sa: String = String(a[i])
		var sb: String = String(b[i])
		if sa != sb:
			return -1 if sa < sb else 1
	if a.size() == b.size():
		return 0
	return -1 if a.size() < b.size() else 1


static func _new_score_caches() -> Dictionary:
	return {
		"spot": {},
		"drawdown": {},
		"leg_candidates": {},
		"leg": {},
		"voyage_ticks": {},
		"pow_denom": _POW_DENOM_CACHE,
	}


# ================================================================ 步驟 1：提煉港口供需檔案

## 步驟 1：提煉各已知港口的穩定出口源、進口缺口與民生缺糧警戒貨種。
static func extract_port_supply_demand_profiles(known_intels: Dictionary, config: Dictionary, shared_profile_cache: Variant = null, snap_ids: Variant = null) -> Dictionary:
	var low_stock_days: Array = config["staple_feeder_low_stock_days"]
	var staple_set: Dictionary = config["staple_good_ids"]
	var profiles: Dictionary = {}
	var cids: Array = known_intels.keys()
	cids.sort()
	var use_prof_cache: bool = (shared_profile_cache is Dictionary) and (snap_ids is Dictionary)
	for cid in cids:
		var intel: Dictionary = known_intels[cid]
		var prof_key: int = 0
		if use_prof_cache and (snap_ids as Dictionary).has(cid):
			prof_key = int((snap_ids as Dictionary)[cid])
			if (shared_profile_cache as Dictionary).has(prof_key):
				profiles[cid] = (shared_profile_cache as Dictionary)[prof_key]
				continue
		var pm: Pricing = intel["price_model"]
		var surplus_set: Dictionary = {}
		var deficit_set: Dictionary = {}
		var staple_deficit_set: Dictionary = {}
		var urgent_orders_set: Dictionary = {}
		var glut_specialty_set: Dictionary = {}
		var spec_set: Dictionary = intel["specialty_set"]
		var buy_orders: Dictionary = intel["buy_orders_by_good"]

		for gid in intel["tradable_goods"]:
			var is_spec: bool = spec_set.has(gid)
			var stock_bf: Array = _snap_stock_bf(intel, gid)
			var cons_ref: Array = _snap_cons_ref_bf(intel, gid)
			var true_cons: Array = _snap_true_cons_bf(intel, gid)
			var local_prod: Array = _snap_local_prod_bf(intel, gid)

			var band: int
			if BigFrac.sign_of(cons_ref) <= 0:
				band = Pricing.BAND_4_GLUT
			else:
				var days: Array = BigFrac.div(stock_bf, cons_ref)
				band = pm.band_at_days_big(gid, days, is_spec)

			if band == Pricing.BAND_3_SURPLUS or band == Pricing.BAND_4_GLUT or (
				band == Pricing.BAND_2_EQUILIBRIUM and (is_spec or BigFrac.cmp(local_prod, true_cons) > 0)
			):
				surplus_set[gid] = true
			if band == Pricing.BAND_4_GLUT and is_spec:
				glut_specialty_set[gid] = true

			var has_orders: bool = buy_orders.has(gid) and not (buy_orders[gid] as Array).is_empty()
			if has_orders:
				urgent_orders_set[gid] = true
				deficit_set[gid] = true

			if staple_set.has(gid) and BigFrac.sign_of(local_prod) <= 0 and BigFrac.sign_of(true_cons) > 0:
				deficit_set[gid] = true
				var stock_days: Array = BigFrac.div(stock_bf, cons_ref) if BigFrac.sign_of(cons_ref) > 0 else BigFrac.zero()
				if BigFrac.cmp(stock_days, low_stock_days) <= 0 or band == Pricing.BAND_0_CRITICAL or band == Pricing.BAND_1_SHORTAGE:
					staple_deficit_set[gid] = true

			if (band == Pricing.BAND_0_CRITICAL or band == Pricing.BAND_1_SHORTAGE) and (BigFrac.sign_of(true_cons) > 0 or has_orders):
				deficit_set[gid] = true

		var surplus: Array = surplus_set.keys()
		var deficit: Array = deficit_set.keys()
		var staple_deficit: Array = staple_deficit_set.keys()
		var urgent_orders: Array = urgent_orders_set.keys()
		var glut_specialty: Array = glut_specialty_set.keys()
		surplus.sort()
		deficit.sort()
		staple_deficit.sort()
		urgent_orders.sort()
		glut_specialty.sort()
		var built_prof: Dictionary = {
			"city_id": cid,
			"surplus_goods": surplus,
			"deficit_goods": deficit,
			"staple_deficit_goods": staple_deficit,
			"urgent_buy_order_goods": urgent_orders,
			"glut_specialty_goods": glut_specialty,
			"surplus_set": surplus_set,
			"deficit_set": deficit_set,
			"staple_deficit_set": staple_deficit_set,
			"urgent_buy_order_set": urgent_orders_set,
			"glut_specialty_set": glut_specialty_set,
		}
		profiles[cid] = built_prof
		if use_prof_cache and prof_key != 0:
			(shared_profile_cache as Dictionary)[prof_key] = built_prof
	return profiles


# ================================================================ 步驟 2：生成候選環線

## 步驟 2：為錨點港生成雙港往復線與精選互補三角環線。
static func generate_candidate_loops(anchor_port_id: String, known_port_ids: Array, profiles: Dictionary, distance_cells_by_pair: Dictionary, config: Dictionary) -> Array:
	var port_set: Dictionary = {}
	for pid in known_port_ids:
		if String(pid) != anchor_port_id:
			port_set[String(pid)] = true
	var ports: Array = port_set.keys()
	ports.sort()

	var two_port_loops: Array = []
	var valid_ports: Array = []
	for pid in ports:
		var k_ab: String = pair_key(anchor_port_id, pid)
		var k_ba: String = pair_key(pid, anchor_port_id)
		if distance_cells_by_pair.has(k_ab) and distance_cells_by_pair.has(k_ba):
			two_port_loops.append([anchor_port_id, pid])
			valid_ports.append(pid)

	var max_tri: int = int(config["max_triangle_loops_per_anchor"])
	if max_tri <= 0 or valid_ports.size() < MIN_TRIPARTITE_POOL_PORTS:
		return two_port_loops

	var sorted_by_dist: Array = []
	for p in valid_ports:
		var round_d: Array = BigFrac.add(
			distance_cells_by_pair[pair_key(anchor_port_id, p)],
			distance_cells_by_pair[pair_key(p, anchor_port_id)]
		)
		sorted_by_dist.append([round_d, p])
	sorted_by_dist.sort_custom(func(a: Array, b: Array) -> bool:
		var c: int = BigFrac.cmp(a[0], b[0])
		if c != 0:
			return c < 0
		return String(a[1]) < String(b[1]))

	var pool_limit: int = mini(int(config["triangle_neighbor_pool_size"]), sorted_by_dist.size())
	var pool_set: Dictionary = {}
	for i in range(pool_limit):
		pool_set[sorted_by_dist[i][1]] = true
	for p in valid_ports:
		if profiles.has(p):
			var prof: Dictionary = profiles[p]
			if (
				not (prof["staple_deficit_goods"] as Array).is_empty()
				or not (prof["urgent_buy_order_goods"] as Array).is_empty()
				or not (prof.get("glut_specialty_goods", []) as Array).is_empty()
			):
				pool_set[p] = true
	var pool: Array = pool_set.keys()
	pool.sort()

	if not profiles.has(anchor_port_id):
		return two_port_loops
	var anchor_prof: Dictionary = profiles[anchor_port_id]

	var min_comp: int = int(config["triangle_min_complementary_legs"])
	var ranked_triangles: Array = []
	for a in pool:
		if not profiles.has(a):
			continue
		var prof_a: Dictionary = profiles[a]
		var d_anchor_a: Array = distance_cells_by_pair[pair_key(anchor_port_id, a)]
		for b in pool:
			var k_ab: String = pair_key(a, b)
			if b == a or not distance_cells_by_pair.has(k_ab):
				continue
			if not profiles.has(b):
				continue
			var prof_b: Dictionary = profiles[b]
			var leg_pairs: Array = [
				[anchor_prof, prof_a],
				[prof_a, prof_b],
				[prof_b, anchor_prof],
			]
			var comp_legs: int = 0
			var staple_hits: int = 0
			var urgent_hits: int = 0
			for lp in leg_pairs:
				var orig_p: Dictionary = lp[0]
				var dest_p: Dictionary = lp[1]
				var orig_sur: Array = orig_p["surplus_goods"]
				var has_comp: bool = _has_any_overlap(orig_sur, dest_p["deficit_set"])
				var has_staple: bool = _has_any_overlap(orig_sur, dest_p["staple_deficit_set"])
				if has_comp or has_staple:
					comp_legs += 1
				if has_staple:
					staple_hits += 1
				if _has_any_overlap(orig_sur, dest_p["urgent_buy_order_set"]):
					urgent_hits += 1
			if comp_legs < min_comp:
				continue
			var loop_dist: Array = BigFrac.add(
				BigFrac.add(d_anchor_a, distance_cells_by_pair[k_ab]),
				distance_cells_by_pair[pair_key(b, anchor_port_id)]
			)
			ranked_triangles.append([staple_hits, urgent_hits, comp_legs, loop_dist, a, b])

	ranked_triangles.sort_custom(func(x: Array, y: Array) -> bool:
		if x[0] != y[0]:
			return int(x[0]) > int(y[0])
		if x[1] != y[1]:
			return int(x[1]) > int(y[1])
		if x[2] != y[2]:
			return int(x[2]) > int(y[2])
		var dc: int = BigFrac.cmp(x[3], y[3])
		if dc != 0:
			return dc < 0
		if String(x[4]) != String(y[4]):
			return String(x[4]) < String(y[4])
		return String(x[5]) < String(y[5]))

	var result: Array = two_port_loops.duplicate()
	var tri_count: int = mini(max_tri, ranked_triangles.size())
	for i in range(tri_count):
		var item: Array = ranked_triangles[i]
		result.append([anchor_port_id, item[4], item[5]])
	return result


# ================================================================ 步驟 3：單段潛力與環線日均分

static func _build_leg_candidates(origin_intel: Dictionary, dest_intel: Dictionary, dest_profile: Variant, travel_ticks: int, archetype: String, current_tick: int, config: Dictionary, trade_memory: Variant, caches: Variant) -> Array:
	var k_buy: Array = origin_intel["k_buy"]
	var k_sell: Array = dest_intel["k_sell"]
	if BigFrac.sign_of(k_sell) <= 0:
		return []

	var voyage_days: Array = BigFrac.make_ints(travel_ticks, int(config["ticks_per_day"]))
	var depth_days: Array = config["algebraic_dest_depth_days"]
	var def_sp: Array = config["default_good_cargo_space"]
	var pg_sp: Dictionary = config["per_good_cargo_spaces"]
	var staple_set: Dictionary = config["staple_good_ids"]
	var pos_prod_set: Dictionary = origin_intel["pos_prod_set"]
	var orig_spec_set: Dictionary = origin_intel["specialty_set"]
	var dest_spec_set: Dictionary = dest_intel["specialty_set"]
	var dest_qty_scale: int = int(dest_intel["qty_scale"])
	var dest_pm: Pricing = dest_intel["price_model"]
	var dest_orders_map: Dictionary = dest_intel["buy_orders_by_good"]
	var dest_city_id: String = dest_intel["city_id"]

	var one_bf: Array = BigFrac.one()
	var arch_staple_mult: Array = one_bf
	var arch_trunk_mult: Array = one_bf
	var arch_urgent_mult: Array = one_bf
	var has_arch_staple_mult: bool = false
	var has_arch_trunk_mult: bool = false
	var has_arch_urgent_mult: bool = false
	if config["enable_archetypes"]:
		arch_staple_mult = config["staple_score_multiplier_by_archetype"][archetype]
		arch_trunk_mult = config["trunk_specialty_multiplier_by_archetype"][archetype]
		arch_urgent_mult = config["urgent_shortage_multiplier_by_archetype"][archetype]
		has_arch_staple_mult = not (BigInt.is_one(arch_staple_mult[0]) and BigInt.is_one(arch_staple_mult[1]))
		has_arch_trunk_mult = not (BigInt.is_one(arch_trunk_mult[0]) and BigInt.is_one(arch_trunk_mult[1]))
		has_arch_urgent_mult = not (BigInt.is_one(arch_urgent_mult[0]) and BigInt.is_one(arch_urgent_mult[1]))

	var has_burn_mem: bool = trade_memory != null and config["enable_burn_memory"] and not ((trade_memory as Dictionary)["records_by_key"] as Dictionary).is_empty()
	var dest_staple_def_set: Dictionary = (dest_profile as Dictionary)["staple_deficit_set"] if dest_profile != null else {}

	var orig_cost_cache: Variant = null
	var dest_meta_cache: Variant = null
	var dest_proj_cache: Variant = null
	var orig_city_id: String = origin_intel["city_id"]
	var dest_proj_prefix: String = dest_city_id + KEY_SEP + str(travel_ticks) + KEY_SEP
	var dest_meta_prefix: String = dest_city_id + KEY_SEP
	var orig_cost_prefix: String = orig_city_id + KEY_SEP
	if caches != null:
		var cdict: Dictionary = caches
		if cdict.has("shared_orig_cost") and cdict.has("snap_ids"):
			var sid_map: Dictionary = cdict["snap_ids"]
			if sid_map.has(orig_city_id) and sid_map.has(dest_city_id):
				var osid: String = str(int(sid_map[orig_city_id]))
				var dsid: String = str(int(sid_map[dest_city_id]))
				orig_cost_cache = cdict["shared_orig_cost"]
				dest_meta_cache = cdict["shared_dest_meta"]
				dest_proj_cache = cdict["shared_dest_proj"]
				orig_cost_prefix = osid + KEY_SEP
				dest_meta_prefix = dsid + KEY_SEP
				dest_proj_prefix = dsid + KEY_SEP + str(travel_ticks) + KEY_SEP
		if orig_cost_cache == null:
			if not cdict.has("orig_cost"):
				cdict["orig_cost"] = {}
			if not cdict.has("dest_meta"):
				cdict["dest_meta"] = {}
			if not cdict.has("dest_proj"):
				cdict["dest_proj"] = {}
			orig_cost_cache = cdict["orig_cost"]
			dest_meta_cache = cdict["dest_meta"]
			dest_proj_cache = cdict["dest_proj"]

	var candidates: Array = []
	for gid in origin_intel["tradable_goods"]:
		var avail_qty: Array = _snap_stock_bf(origin_intel, gid)
		if (avail_qty[0] as PackedInt64Array)[0] <= 0:
			continue
		var unit_sp: Array = pg_sp[gid] if pg_sp.has(gid) else def_sp
		if (unit_sp[0] as PackedInt64Array)[0] <= 0:
			continue
		var orig_cost: Array
		if orig_cost_cache != null:
			var oc_key: String = orig_cost_prefix + String(gid)
			var oc_d: Dictionary = orig_cost_cache
			if oc_d.has(oc_key):
				orig_cost = oc_d[oc_key]
			else:
				var osb: Array = _snap_spot_and_band(origin_intel, gid, caches)
				orig_cost = BigFrac.mul(osb[0], k_buy)
				oc_d[oc_key] = orig_cost
		else:
			var orig_spot_and_band: Array = _snap_spot_and_band(origin_intel, gid, caches)
			orig_cost = BigFrac.mul(orig_spot_and_band[0], k_buy)
		if (orig_cost[0] as PackedInt64Array)[0] <= 0:
			continue

		var cons_ref: Array = _snap_cons_ref_bf(dest_intel, gid)
		var proj_spot: Array
		var dest_band: int
		if dest_proj_cache != null:
			var dp_key: String = dest_proj_prefix + String(gid)
			var dp_d: Dictionary = dest_proj_cache
			if dp_d.has(dp_key):
				var dp_pair: Array = dp_d[dp_key]
				proj_spot = dp_pair[0]
				dest_band = int(dp_pair[1])
			else:
				var dest_stock_c: Array = _snap_stock_bf(dest_intel, gid)
				var drawdown_c: Array = _snap_net_drawdown_bf(dest_intel, gid, caches)
				var draw_c: Array = BigFrac.mul(drawdown_c, voyage_days)
				var proj_stock_c: Array = BigFrac.sub(dest_stock_c, draw_c) if BigFrac.cmp(dest_stock_c, draw_c) > 0 else BigFrac.zero()
				var is_dest_spec_c: bool = dest_spec_set.has(gid)
				if (cons_ref[0] as PackedInt64Array)[0] <= 0:
					proj_spot = dest_pm.floor_price_big(gid, is_dest_spec_c)
					dest_band = Pricing.BAND_4_GLUT
				elif BigFrac.eq(proj_stock_c, dest_stock_c):
					var dsb_c: Array = _snap_spot_and_band(dest_intel, gid, caches)
					proj_spot = dsb_c[0]
					dest_band = int(dsb_c[1])
				else:
					var proj_days_c: Array = BigFrac.div(proj_stock_c, cons_ref)
					var peb_c: Array = dest_pm.eval_price_and_band_at_days_raw_big(gid, proj_days_c, is_dest_spec_c)
					proj_spot = peb_c[0]
					dest_band = int(peb_c[1])
				dp_d[dp_key] = [proj_spot, dest_band]
		else:
			var dest_stock: Array = _snap_stock_bf(dest_intel, gid)
			var drawdown: Array = _snap_net_drawdown_bf(dest_intel, gid, caches)
			var draw: Array = BigFrac.mul(drawdown, voyage_days)
			var proj_stock: Array = BigFrac.sub(dest_stock, draw) if BigFrac.cmp(dest_stock, draw) > 0 else BigFrac.zero()
			var is_dest_spec: bool = dest_spec_set.has(gid)
			if (cons_ref[0] as PackedInt64Array)[0] <= 0:
				proj_spot = dest_pm.floor_price_big(gid, is_dest_spec)
				dest_band = Pricing.BAND_4_GLUT
			elif BigFrac.eq(proj_stock, dest_stock):
				var dsb: Array = _snap_spot_and_band(dest_intel, gid, caches)
				proj_spot = dsb[0]
				dest_band = int(dsb[1])
			else:
				var proj_days: Array = BigFrac.div(proj_stock, cons_ref)
				var peb: Array = dest_pm.eval_price_and_band_at_days_raw_big(gid, proj_days, is_dest_spec)
				proj_spot = peb[0]
				dest_band = int(peb[1])

		var orders: Array
		var order_rem: Array
		var top_order_px: Array
		var dest_cap_qty: Array
		if dest_meta_cache != null:
			var dm_key: String = dest_meta_prefix + String(gid)
			var dm_d: Dictionary = dest_meta_cache
			if dm_d.has(dm_key):
				var dm_arr: Array = dm_d[dm_key]
				orders = dm_arr[0]
				order_rem = dm_arr[1]
				top_order_px = dm_arr[2]
				dest_cap_qty = dm_arr[3]
			else:
				orders = dest_orders_map.get(gid, [])
				order_rem = BigFrac.zero()
				top_order_px = BigFrac.zero()
				if not orders.is_empty():
					var total_ord_raw_c: int = 0
					for o in orders:
						total_ord_raw_c += int(o["remaining_qty_raw"])
						var opx_c: Array = o["effective_unit_price"]
						if BigFrac.cmp(opx_c, top_order_px) > 0:
							top_order_px = opx_c
					if total_ord_raw_c > 0:
						order_rem = BigFrac.make_ints(total_ord_raw_c, dest_qty_scale)
				dest_cap_qty = BigFrac.mul(cons_ref, depth_days)
				if BigFrac.cmp(order_rem, dest_cap_qty) > 0:
					dest_cap_qty = order_rem
				dm_d[dm_key] = [orders, order_rem, top_order_px, dest_cap_qty]
		else:
			orders = dest_orders_map.get(gid, [])
			order_rem = BigFrac.zero()
			top_order_px = BigFrac.zero()
			if not orders.is_empty():
				var total_ord_raw: int = 0
				for o in orders:
					total_ord_raw += int(o["remaining_qty_raw"])
					var opx: Array = o["effective_unit_price"]
					if BigFrac.cmp(opx, top_order_px) > 0:
						top_order_px = opx
				if total_ord_raw > 0:
					order_rem = BigFrac.make_ints(total_ord_raw, dest_qty_scale)
			dest_cap_qty = BigFrac.mul(cons_ref, depth_days)
			if BigFrac.cmp(order_rem, dest_cap_qty) > 0:
				dest_cap_qty = order_rem

		var eff_sell_px: Array = top_order_px if ((order_rem[0] as PackedInt64Array)[0] > 0 and BigFrac.cmp(top_order_px, proj_spot) > 0) else proj_spot
		var eff_sell_net: Array = BigFrac.mul(eff_sell_px, k_sell)
		if BigFrac.cmp(eff_sell_net, orig_cost) <= 0:
			continue
		var margin_unit: Array = BigFrac.sub(eff_sell_net, orig_cost)
		if (dest_cap_qty[0] as PackedInt64Array)[0] <= 0:
			continue
		var usable_qty: Array = avail_qty if BigFrac.cmp(avail_qty, dest_cap_qty) < 0 else dest_cap_qty
		var usable_space: Array = BigFrac.mul(usable_qty, unit_sp)
		if (usable_space[0] as PackedInt64Array)[0] <= 0:
			continue

		var mult: Array = one_bf
		if staple_set.has(gid):
			if has_arch_staple_mult:
				mult = BigFrac.mul(mult, arch_staple_mult)
		elif orig_spec_set.has(gid):
			if has_arch_trunk_mult:
				mult = BigFrac.mul(mult, arch_trunk_mult)
		var has_urgent: bool = (not orders.is_empty()) or dest_band == Pricing.BAND_0_CRITICAL
		if has_urgent and has_arch_urgent_mult:
			mult = BigFrac.mul(mult, arch_urgent_mult)
		if has_burn_mem:
			var bm: Array = burn_multiplier(trade_memory, dest_city_id, gid, current_tick, config)
			if not (BigInt.is_one(bm[0]) and BigInt.is_one(bm[1])):
				mult = BigFrac.mul(mult, bm)

		var weighted_mps: Array = BigFrac.div(margin_unit, unit_sp)
		if not (BigInt.is_one(mult[0]) and BigInt.is_one(mult[1])):
			weighted_mps = BigFrac.mul(weighted_mps, mult)
		var is_feeder_good: bool = staple_set.has(gid) and pos_prod_set.has(gid) and dest_staple_def_set.has(gid)
		candidates.append([weighted_mps, usable_space, gid, is_feeder_good, has_urgent])

	if candidates.is_empty():
		return []
	# 與 Python candidates.sort(key=lambda x: (x[0], x[2]), reverse=True) 完全對齊（同分貨名降序）。
	candidates.sort_custom(func(a: Array, b: Array) -> bool:
		var c: int = BigFrac.cmp(a[0], b[0])
		if c != 0:
			return c > 0
		return String(a[2]) > String(b[2]))
	return candidates


static func _pack_leg_candidates(candidates: Array, cap_bf: Array) -> Array:
	if candidates.is_empty() or (cap_bf[0] as PackedInt64Array)[0] <= 0:
		return [BigFrac.zero(), false, {}, false]
	var rem_space: Array = cap_bf
	var leg_score: Array = BigFrac.zero()
	var has_feeder: bool = false
	var has_urgent_hit: bool = false
	var top_goods: Dictionary = {}
	for cand in candidates:
		if (rem_space[0] as PackedInt64Array)[0] <= 0:
			break
		var w_mps: Array = cand[0]
		var max_sp: Array = cand[1]
		var take_sp: Array = max_sp if BigFrac.cmp(max_sp, rem_space) <= 0 else rem_space
		leg_score = BigFrac.add(leg_score, BigFrac.mul(w_mps, take_sp))
		rem_space = BigFrac.sub(rem_space, take_sp)
		top_goods[cand[2]] = true
		if cand[3]:
			has_feeder = true
		if cand[4]:
			has_urgent_hit = true
	return [leg_score, has_feeder, top_goods, has_urgent_hit]


## 步驟 3：依純代數潛力、流派距離指數、踩坑折減與穩糧獎勵計算環線日均分。
static func score_candidate_loop(loop_ports: Array, fleet: Dictionary, archetype: String, known_intels: Dictionary, profiles: Dictionary, distance_cells_by_pair: Dictionary, current_tick: int, config: Dictionary, trade_memory: Variant = null, shallow_port_ids: Dictionary = {}, lighterage_extra_stay_ticks: int = 0, lighterage_fee_per_deep_cap: Array = [], caches: Variant = null) -> Dictionary:
	var n_stops: int = loop_ports.size()
	if n_stops < MIN_LOOP_STOPS:
		return {"score": 0, "focus_goods": [], "is_feeder": false, "reason": REASON_INVALID_TOO_SHORT}

	var local_caches: Dictionary = caches if caches != null else _new_score_caches()
	var total_potential: Array = BigFrac.zero()
	var total_ticks: int = 0
	var any_feeder: bool = false
	var any_urgent: bool = false
	var focus_goods_set: Dictionary = {}
	var feeder_targets: Array = []

	var cap_bf: Array = fleet["cargo_capacity"]
	var spd_bf: Array = fleet["speed_cells_per_tick"]
	var fleet_tag_cache: Dictionary
	if local_caches.has("fleet_tags"):
		fleet_tag_cache = local_caches["fleet_tags"]
	else:
		fleet_tag_cache = {}
		local_caches["fleet_tags"] = fleet_tag_cache
	var fl_id_s: String = String(fleet["fleet_id"])
	var spd_tag: String
	var cap_tag: String
	if fleet_tag_cache.has(fl_id_s):
		var tags: Array = fleet_tag_cache[fl_id_s]
		spd_tag = tags[0]
		cap_tag = tags[1]
	else:
		spd_tag = (
			"%d/%d" % [BigInt._small_to_int(spd_bf[0]), BigInt._small_to_int(spd_bf[1])]
			if (spd_bf[0] as PackedInt64Array).size() <= BigInt.SMALL_BIGINT_MAX_LEN and (spd_bf[1] as PackedInt64Array).size() <= BigInt.SMALL_BIGINT_MAX_LEN
			else "%s/%s" % [BigInt.to_text(spd_bf[0]), BigInt.to_text(spd_bf[1])]
		)
		cap_tag = (
			"%d/%d" % [BigInt._small_to_int(cap_bf[0]), BigInt._small_to_int(cap_bf[1])]
			if (cap_bf[0] as PackedInt64Array).size() <= BigInt.SMALL_BIGINT_MAX_LEN and (cap_bf[1] as PackedInt64Array).size() <= BigInt.SMALL_BIGINT_MAX_LEN
			else "%s/%s" % [BigInt.to_text(cap_bf[0]), BigInt.to_text(cap_bf[1])]
		)
		fleet_tag_cache[fl_id_s] = [spd_tag, cap_tag]

	var has_deep: bool = bool(fleet["has_deep_draft_ship"])
	var deep_lighterage_fee: Array = BigFrac.zero()
	if has_deep and not lighterage_fee_per_deep_cap.is_empty() and (lighterage_fee_per_deep_cap[0] as PackedInt64Array)[0] > 0:
		deep_lighterage_fee = BigFrac.mul(fleet["deep_draft_cargo_capacity"], lighterage_fee_per_deep_cap)

	var min_vt: int = int(config["min_voyage_ticks"])
	var stay_ticks: int = int(config["port_min_stay_ticks"])
	var vt_cache: Dictionary = local_caches["voyage_ticks"]
	var leg_cand_cache: Dictionary = local_caches["leg_candidates"]
	var leg_cache: Dictionary = local_caches["leg"]

	for i in range(n_stops):
		var orig_id: String = String(loop_ports[i])
		var dest_id: String = String(loop_ports[(i + 1) % n_stops])
		if not known_intels.has(orig_id) or not known_intels.has(dest_id):
			return {"score": 0, "focus_goods": [], "is_feeder": false, "reason": REASON_INVALID_MISSING_LEG}
		var orig_intel: Dictionary = known_intels[orig_id]
		var dest_intel: Dictionary = known_intels[dest_id]

		var base_pair: String = orig_id + PAIR_SEP + dest_id
		var vt_key: String = base_pair + "|" + spd_tag
		var travel_ticks: int
		if vt_cache.has(vt_key):
			travel_ticks = int(vt_cache[vt_key])
		else:
			var pk: String = pair_key(orig_id, dest_id)
			if not distance_cells_by_pair.has(pk):
				return {"score": 0, "focus_goods": [], "is_feeder": false, "reason": REASON_INVALID_MISSING_LEG}
			var dist_cells: Array = distance_cells_by_pair[pk]
			travel_ticks = maxi(min_vt, BigFrac.ceil_int(BigFrac.div(dist_cells, spd_bf)))
			vt_cache[vt_key] = travel_ticks

		total_ticks += travel_ticks + stay_ticks
		if has_deep and shallow_port_ids.has(dest_id):
			if lighterage_extra_stay_ticks > 0:
				total_ticks += lighterage_extra_stay_ticks
			total_potential = BigFrac.sub(total_potential, deep_lighterage_fee)

		var leg_key: String = base_pair + "|" + cap_tag + "|" + spd_tag
		var packed: Array
		if leg_cache.has(leg_key):
			packed = leg_cache[leg_key]
		else:
			var cand_key: String = base_pair + "|" + str(travel_ticks)
			var ranked: Array
			if leg_cand_cache.has(cand_key):
				ranked = leg_cand_cache[cand_key]
			else:
				var shared_leg_cands: Variant = local_caches.get("shared_leg_cands", null)
				var s_ids: Variant = local_caches.get("snap_ids", null)
				var burn_ports: Variant = local_caches.get("burn_ports", null)
				var dest_has_burn: bool = (burn_ports != null and (burn_ports as Dictionary).has(dest_id))
				var shared_ckey: String = ""
				var can_use_shared: bool = (
					shared_leg_cands is Dictionary
					and s_ids is Dictionary
					and (s_ids as Dictionary).has(orig_id)
					and (s_ids as Dictionary).has(dest_id)
				)
				if can_use_shared:
					shared_ckey = "%d|%d|%d|%s" % [int((s_ids as Dictionary)[orig_id]), int((s_ids as Dictionary)[dest_id]), travel_ticks, archetype]
				if can_use_shared and (shared_leg_cands as Dictionary).has(shared_ckey):
					var base_ranked: Array = (shared_leg_cands as Dictionary)[shared_ckey]
					if not dest_has_burn or base_ranked.is_empty():
						ranked = base_ranked
					else:
						var adjusted: Array = []
						adjusted.resize(base_ranked.size())
						for ri in range(base_ranked.size()):
							var row: Array = base_ranked[ri]
							var bm: Array = burn_multiplier(trade_memory, dest_id, String(row[2]), current_tick, config)
							if BigInt.is_one(bm[0]) and BigInt.is_one(bm[1]):
								adjusted[ri] = row
							else:
								adjusted[ri] = [BigFrac.mul(row[0], bm), row[1], row[2], row[3], row[4]]
						adjusted.sort_custom(func(a: Array, b: Array) -> bool:
							var c: int = BigFrac.cmp(a[0], b[0])
							if c != 0:
								return c > 0
							return String(a[2]) > String(b[2]))
						ranked = adjusted
				else:
					if can_use_shared and dest_has_burn:
						var base_r: Array = _build_leg_candidates(
							orig_intel, dest_intel, profiles.get(dest_id, null),
							travel_ticks, archetype, current_tick, config, null, local_caches)
						(shared_leg_cands as Dictionary)[shared_ckey] = base_r
						if base_r.is_empty():
							ranked = base_r
						else:
							var adj2: Array = []
							adj2.resize(base_r.size())
							for ri2 in range(base_r.size()):
								var row2: Array = base_r[ri2]
								var bm2: Array = burn_multiplier(trade_memory, dest_id, String(row2[2]), current_tick, config)
								if BigInt.is_one(bm2[0]) and BigInt.is_one(bm2[1]):
									adj2[ri2] = row2
								else:
									adj2[ri2] = [BigFrac.mul(row2[0], bm2), row2[1], row2[2], row2[3], row2[4]]
							adj2.sort_custom(func(a: Array, b: Array) -> bool:
								var c: int = BigFrac.cmp(a[0], b[0])
								if c != 0:
									return c > 0
								return String(a[2]) > String(b[2]))
							ranked = adj2
					else:
						ranked = _build_leg_candidates(
							orig_intel, dest_intel, profiles.get(dest_id, null),
							travel_ticks, archetype, current_tick, config, trade_memory, local_caches)
						if can_use_shared:
							(shared_leg_cands as Dictionary)[shared_ckey] = ranked
				leg_cand_cache[cand_key] = ranked
			packed = _pack_leg_candidates(ranked, cap_bf)
			leg_cache[leg_key] = packed

		total_potential = BigFrac.add(total_potential, packed[0])
		for g in (packed[2] as Dictionary):
			focus_goods_set[g] = true
		if packed[1]:
			any_feeder = true
			feeder_targets.append(dest_id)
		if packed[3]:
			any_urgent = true

	var max_focus: int = int(config["max_focus_goods_per_mandate"])
	var sorted_goods: Array = focus_goods_set.keys()
	sorted_goods.sort()
	var top_goods: Array = sorted_goods.slice(0, max_focus)

	if BigFrac.sign_of(total_potential) <= 0 or total_ticks <= 0:
		return {"score": 0, "focus_goods": top_goods, "is_feeder": false, "reason": REASON_NO_PROFIT}

	if any_feeder and config["enable_staple_feeder_bonus"]:
		total_potential = BigFrac.mul(total_potential, config["staple_feeder_bonus_multiplier"])

	var alpha_bf: Array = config["distance_exponent_by_archetype"][archetype] if config["enable_archetypes"] else BigFrac.one()
	var denom_bf: Array = compute_loop_days_power(total_ticks, int(config["ticks_per_day"]), alpha_bf, local_caches["pow_denom"])
	if BigFrac.sign_of(denom_bf) <= 0:
		return {"score": 0, "focus_goods": [], "is_feeder": false, "reason": REASON_INVALID_DENOM}

	var score_num: PackedInt64Array = BigInt.mul(
		BigInt.mul(total_potential[0], denom_bf[1]),
		BigInt.from_int(int(config["score_scale"]))
	)
	var score_den: PackedInt64Array = BigInt.mul(total_potential[1], denom_bf[0])
	var score_int: int = maxi(MIN_POSITIVE_SCORE, BigFrac.round_half_to_even_ratio_int(score_num, score_den))

	var reason: String
	if any_feeder and not feeder_targets.is_empty():
		reason = "%s%s" % [REASON_FEEDER_PREFIX, feeder_targets[0]]
	elif any_urgent:
		reason = "%s%s" % [REASON_TRUNK_URGENT_PREFIX, loop_ports[1]]
	else:
		var joined: String = ""
		for idx in range(n_stops):
			if idx > 0:
				joined += PAIR_SEP
			joined += String(loop_ports[idx])
		reason = "%s%s" % [REASON_TRUNK_PREFIX, joined]
	return {"score": score_int, "focus_goods": top_goods, "is_feeder": any_feeder, "reason": reason}


# ================================================================ 母港核心主食自救（Schmitt Trigger 遲滯）

static func _primary_staple_for_anchor(anchor_intel: Dictionary, staple_sorted: Array) -> Variant:
	var best_gid: String = ""
	var best_cons: Array = BigFrac.zero()
	for gid in staple_sorted:
		var true_cons: Array = _snap_true_cons_bf(anchor_intel, gid)
		if BigFrac.sign_of(true_cons) <= 0:
			continue
		if best_gid.is_empty() or BigFrac.cmp(true_cons, best_cons) > 0:
			best_gid = gid
			best_cons = true_cons
	if best_gid.is_empty():
		return null
	return [best_gid, best_cons]


static func _compute_deficient_home_staples(anchor_intel: Variant, staple_sorted: Array, threshold_days: Array, recovery_threshold_days: Variant, continuing_rescue_set: Dictionary, archetype: String) -> Dictionary:
	if archetype != ARCHETYPE_REGIONAL_STAPLE or anchor_intel == null or BigFrac.sign_of(threshold_days) <= 0 or staple_sorted.is_empty():
		return {}
	var ai: Dictionary = anchor_intel
	var primary: Variant = _primary_staple_for_anchor(ai, staple_sorted)
	if primary == null:
		return {}
	var primary_gid: String = (primary as Array)[0]
	var true_cons: Array = (primary as Array)[1]
	var local_prod: Array = _snap_local_prod_bf(ai, primary_gid)
	if BigFrac.cmp(local_prod, true_cons) >= 0:
		return {}
	var stock_bf: Array = _snap_stock_bf(ai, primary_gid)
	var cons_ref: Array = _snap_cons_ref_bf(ai, primary_gid)
	var stock_days: Array = BigFrac.div(stock_bf, cons_ref) if BigFrac.sign_of(cons_ref) > 0 else BigFrac.zero()
	var eff_recovery: Array = threshold_days
	if recovery_threshold_days != null:
		eff_recovery = BigFrac.max_val(threshold_days, recovery_threshold_days)
	var limit_bf: Array = eff_recovery if continuing_rescue_set.has(primary_gid) else threshold_days
	if BigFrac.cmp(stock_days, limit_bf) < 0:
		return {primary_gid: stock_days}
	return {}


static func _packed_goods_for_return_leg(loop_ports: Array, anchor: String, fleet: Dictionary, caches: Dictionary) -> Dictionary:
	var n: int = loop_ports.size()
	if n < MIN_LOOP_STOPS:
		return {}
	var anchor_idx: int = loop_ports.find(anchor)
	if anchor_idx < 0:
		return {}
	var return_orig: String = String(loop_ports[(anchor_idx - 1 + n) % n])
	var cap_bf: Array = fleet["cargo_capacity"]
	var spd_bf: Array = fleet["speed_cells_per_tick"]
	var leg_key: String = "%s%s%s|%s/%s|%s/%s" % [
		return_orig, PAIR_SEP, anchor,
		BigInt.to_text(cap_bf[0]), BigInt.to_text(cap_bf[1]),
		BigInt.to_text(spd_bf[0]), BigInt.to_text(spd_bf[1]),
	]
	var leg_cache: Dictionary = caches["leg"]
	if not leg_cache.has(leg_key):
		return {}
	return (leg_cache[leg_key] as Array)[2]


static func _home_fed_staple_goods(loop_ports: Array, anchor: String, deficient_home_staples: Dictionary, known_intels: Dictionary, packed_return_goods: Dictionary) -> Array:
	var n: int = loop_ports.size()
	if deficient_home_staples.is_empty() or n < MIN_LOOP_STOPS:
		return ["", []]
	var anchor_idx: int = loop_ports.find(anchor)
	if anchor_idx < 0:
		return ["", []]
	var return_orig: String = String(loop_ports[(anchor_idx - 1 + n) % n])
	if not known_intels.has(return_orig):
		return [return_orig, []]
	var orig_intel: Dictionary = known_intels[return_orig]
	var orig_pm: Pricing = orig_intel["price_model"]
	var orig_spec_set: Dictionary = orig_intel["specialty_set"]
	var matched: Array = []
	for gid in deficient_home_staples:
		if not packed_return_goods.has(gid):
			continue
		var stock_bf: Array = _snap_stock_bf(orig_intel, gid)
		if BigFrac.sign_of(stock_bf) <= 0:
			continue
		var cons_ref: Array = _snap_cons_ref_bf(orig_intel, gid)
		var true_cons: Array = _snap_true_cons_bf(orig_intel, gid)
		var local_prod: Array = _snap_local_prod_bf(orig_intel, gid)
		if BigFrac.cmp(local_prod, true_cons) <= 0:
			continue
		var orig_band: int
		if BigFrac.sign_of(cons_ref) <= 0:
			orig_band = Pricing.BAND_4_GLUT
		else:
			orig_band = orig_pm.band_at_days_big(gid, BigFrac.div(stock_bf, cons_ref), orig_spec_set.has(gid))
		if orig_band == Pricing.BAND_0_CRITICAL:
			continue
		matched.append(gid)
	matched.sort()
	return [return_orig, matched]


static func _evaluate_feeder_loop_priority(role: String, archetype: String, is_home_bound: bool, anchor: String, loop_ports: Array, base_score: int, is_external_feeder: bool, base_reason: String, deficient_home_staples: Dictionary, most_urgent_home_staple: Variant, known_intels: Dictionary, packed_return_goods: Dictionary, config: Dictionary) -> Array:
	if role != ROLE_STAPLE_FEEDER_LOOP:
		return [TIER_NORMAL, base_score, base_reason, []]
	if archetype == ARCHETYPE_REGIONAL_STAPLE and is_home_bound and not deficient_home_staples.is_empty():
		var hf: Array = _home_fed_staple_goods(loop_ports, anchor, deficient_home_staples, known_intels, packed_return_goods)
		var return_orig: String = hf[0]
		var fed_sorted: Array = hf[1]
		if not fed_sorted.is_empty():
			var eff_score: int = base_score
			if (not is_external_feeder) and config["enable_staple_feeder_bonus"]:
				var bonus_scaled: Array = BigFrac.mul(BigFrac.from_int(eff_score), config["staple_feeder_bonus_multiplier"])
				eff_score = maxi(MIN_POSITIVE_SCORE, BigFrac.round_half_to_even_int(bonus_scaled))
			var tier: int = TIER_HOME_RESCUE_OTHER
			if most_urgent_home_staple != null and fed_sorted.has(most_urgent_home_staple):
				tier = TIER_HOME_RESCUE_URGENT
			var joined: String = ""
			for idx in range(fed_sorted.size()):
				if idx > 0:
					joined += "+"
				joined += String(fed_sorted[idx])
			var eff_reason: String = "%s%s@%s%s%s" % [REASON_HOME_FEEDER_PREFIX, joined, return_orig, PAIR_SEP, anchor]
			return [tier, eff_score, eff_reason, fed_sorted]
	var ext_tier: int = TIER_EXTERNAL_FEEDER if is_external_feeder else TIER_NORMAL
	return [ext_tier, base_score, base_reason, []]


static func _ext_ports_and_key(loop_ports: Array, anchor: String, is_home_bound: bool) -> Array:
	var pset: Dictionary = {}
	for p in loop_ports:
		var ps: String = String(p)
		if (not is_home_bound) or ps != anchor:
			pset[ps] = true
	var arr: Array = pset.keys()
	arr.sort()
	var key: String = ""
	for i in range(arr.size()):
		if i > 0:
			key += KEY_SEP
		key += String(arr[i])
	return [key, arr]


static func _has_same_keys(d1: Dictionary, arr: Array) -> bool:
	if d1.size() != arr.size():
		return false
	for item in arr:
		if not d1.has(item["fleet_id"]):
			return false
	return true


# ================================================================ 步驟 4：商會委任派班

## 步驟 4：依商會情報與船隊結構產生全商會「班輪＋機動」雙軌不重疊航線委任狀。
static func assign_guild_mandates(_owner_key: String, archetype: String, home_port_id: Variant, fleets: Array, known_intels: Dictionary, distance_cells_by_pair: Dictionary, current_tick: int, config: Dictionary, existing_mandates: Variant = null, trade_memory: Variant = null, broken_fleet_ids: Dictionary = {}, shallow_port_ids: Dictionary = {}, lighterage_extra_stay_ticks: int = 0, lighterage_fee_per_deep_cap: Array = [], shared_day_ctx: Variant = null) -> Dictionary:
	if fleets.is_empty():
		return {}

	var result: Dictionary = {}
	if not config["enable_liner_loops"]:
		for fl in fleets:
			var fid: String = fl["fleet_id"]
			result[fid] = make_mandate(fid, ROLE_OPPORTUNIST_ROAMER, [], [], current_tick, 0, REASON_ROAMER_DISABLED)
		return result

	var shared_prof_cache: Variant = null
	var shared_snap_ids: Variant = null
	if shared_day_ctx is Dictionary:
		var sd: Dictionary = shared_day_ctx
		shared_prof_cache = sd.get("profile_cache", null)
		shared_snap_ids = sd.get("snap_ids", null)
	var profiles: Dictionary = extract_port_supply_demand_profiles(known_intels, config, shared_prof_cache, shared_snap_ids)
	var known_port_ids: Array = known_intels.keys()
	known_port_ids.sort()
	var loop_pool_by_anchor: Dictionary = {}
	var caches: Dictionary = _new_score_caches()
	if shared_day_ctx is Dictionary:
		var sd2: Dictionary = shared_day_ctx
		caches["shared_leg_cands"] = sd2["shared_leg_cands"]
		caches["shared_orig_cost"] = sd2["shared_orig_cost"]
		caches["shared_dest_meta"] = sd2["shared_dest_meta"]
		caches["shared_dest_proj"] = sd2["shared_dest_proj"]
		caches["snap_ids"] = shared_snap_ids
		var burn_ports: Dictionary = {}
		if trade_memory != null and config["enable_burn_memory"]:
			var recs: Dictionary = (trade_memory as Dictionary)["records_by_key"]
			if not recs.is_empty():
				var horizon_ticks: int = int(config["burn_memory_horizon_days"]) * int(config["ticks_per_day"])
				for bk in recs:
					var rec: Dictionary = recs[bk]
					var age_t: int = current_tick - int(rec["last_burn_tick"])
					if age_t >= 0 and age_t < horizon_ticks:
						burn_ports[String(rec["port_id"])] = true
		caches["burn_ports"] = burn_ports

	var n_fleets: int = fleets.size()
	var reuse_roles: bool = (
		bool(config["enable_mandate_hysteresis"])
		and existing_mandates != null
		and _has_same_keys(existing_mandates, fleets)
	)
	var roles_by_fleet: Dictionary = {}
	if reuse_roles and existing_mandates != null:
		var em: Dictionary = existing_mandates
		for fl in fleets:
			var fid: String = fl["fleet_id"]
			roles_by_fleet[fid] = em[fid]["role"]
	else:
		if n_fleets == 1:
			var only_role: String = ROLE_STAPLE_FEEDER_LOOP if archetype == ARCHETYPE_REGIONAL_STAPLE else ROLE_TRUNK_TRADE_LOOP
			roles_by_fleet[fleets[0]["fleet_id"]] = only_role
		else:
			var raw_liners: int = BigFrac.round_half_up_int(BigFrac.mul(BigFrac.from_int(n_fleets), config["liner_fleet_ratio"]))
			var num_liners: int = maxi(1, mini(n_fleets - 1, raw_liners))
			var num_roamers: int = n_fleets - num_liners
			var prefer_shallow: bool = bool(config["prefer_shallow_draft_for_feeder"])
			var roamer_candidates: Array = fleets.duplicate()
			if prefer_shallow:
				roamer_candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
					var da: int = DRAFT_DEEP_FLAG if a["has_deep_draft_ship"] else DRAFT_SHALLOW_FLAG
					var db: int = DRAFT_DEEP_FLAG if b["has_deep_draft_ship"] else DRAFT_SHALLOW_FLAG
					if da != db:
						return da < db
					var sc: int = BigFrac.cmp(a["speed_cells_per_tick"], b["speed_cells_per_tick"])
					if sc != 0:
						return sc > 0
					var cc: int = BigFrac.cmp(a["cargo_capacity"], b["cargo_capacity"])
					if cc != 0:
						return cc < 0
					return String(a["fleet_id"]) > String(b["fleet_id"]))
			else:
				roamer_candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
					var cc: int = BigFrac.cmp(a["cargo_capacity"], b["cargo_capacity"])
					if cc != 0:
						return cc < 0
					var sc: int = BigFrac.cmp(a["speed_cells_per_tick"], b["speed_cells_per_tick"])
					if sc != 0:
						return sc > 0
					return String(a["fleet_id"]) > String(b["fleet_id"]))

			var roamer_ids: Dictionary = {}
			for i in range(num_roamers):
				var rid: String = roamer_candidates[i]["fleet_id"]
				roamer_ids[rid] = true
				roles_by_fleet[rid] = ROLE_OPPORTUNIST_ROAMER

			var liners: Array = []
			for fl in fleets:
				if not roamer_ids.has(fl["fleet_id"]):
					liners.append(fl)
			if liners.size() == 1:
				var only_l: Dictionary = liners[0]
				roles_by_fleet[only_l["fleet_id"]] = ROLE_STAPLE_FEEDER_LOOP if archetype == ARCHETYPE_REGIONAL_STAPLE else ROLE_TRUNK_TRADE_LOOP
			else:
				var feeder_cnt: int = liners.size() / HALF_LINERS_DIVISOR
				var liners_for_feeder: Array = liners.duplicate()
				if prefer_shallow:
					liners_for_feeder.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
						var a_deep: bool = bool(a["has_deep_draft_ship"])
						var b_deep: bool = bool(b["has_deep_draft_ship"])
						var da: int = DRAFT_DEEP_FLAG if a_deep else DRAFT_SHALLOW_FLAG
						var db: int = DRAFT_DEEP_FLAG if b_deep else DRAFT_SHALLOW_FLAG
						if da != db:
							return da < db
						var dca: Array = a["deep_draft_cargo_capacity"] if a_deep else BigFrac.zero()
						var dcb: Array = b["deep_draft_cargo_capacity"] if b_deep else BigFrac.zero()
						var dcc: int = BigFrac.cmp(dca, dcb)
						if dcc != 0:
							return dcc < 0
						var ca: Array = a["cargo_capacity"] if a_deep else BigFrac.neg(a["cargo_capacity"])
						var cb: Array = b["cargo_capacity"] if b_deep else BigFrac.neg(b["cargo_capacity"])
						var cc: int = BigFrac.cmp(ca, cb)
						if cc != 0:
							return cc < 0
						var sc: int = BigFrac.cmp(a["speed_cells_per_tick"], b["speed_cells_per_tick"])
						if sc != 0:
							return sc > 0
						return String(a["fleet_id"]) < String(b["fleet_id"]))
				else:
					liners_for_feeder.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
						var cc: int = BigFrac.cmp(a["cargo_capacity"], b["cargo_capacity"])
						if cc != 0:
							return cc < 0
						var sc: int = BigFrac.cmp(a["speed_cells_per_tick"], b["speed_cells_per_tick"])
						if sc != 0:
							return sc > 0
						return String(a["fleet_id"]) < String(b["fleet_id"]))

				var feeder_ids: Dictionary = {}
				for i in range(feeder_cnt):
					feeder_ids[liners_for_feeder[i]["fleet_id"]] = true
				for fl in liners:
					var lfid: String = fl["fleet_id"]
					roles_by_fleet[lfid] = ROLE_STAPLE_FEEDER_LOOP if feeder_ids.has(lfid) else ROLE_TRUNK_TRADE_LOOP

	for fl in fleets:
		var fid: String = fl["fleet_id"]
		if roles_by_fleet[fid] == ROLE_OPPORTUNIST_ROAMER:
			result[fid] = make_mandate(fid, ROLE_OPPORTUNIST_ROAMER, [], [], current_tick, 0, REASON_ROAMER_FLEXIBLE)

	var liner_fleets: Array = []
	for fl in fleets:
		if roles_by_fleet[fl["fleet_id"]] != ROLE_OPPORTUNIST_ROAMER:
			liner_fleets.append(fl)

	var prefer_shallow_sort: bool = bool(config["prefer_shallow_draft_for_feeder"])
	if prefer_shallow_sort:
		if archetype == ARCHETYPE_REGIONAL_STAPLE:
			liner_fleets.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var a_feeder: bool = roles_by_fleet[a["fleet_id"]] == ROLE_STAPLE_FEEDER_LOOP
				var b_feeder: bool = roles_by_fleet[b["fleet_id"]] == ROLE_STAPLE_FEEDER_LOOP
				var ra: int = 0 if a_feeder else 1
				var rb: int = 0 if b_feeder else 1
				if ra != rb:
					return ra < rb
				var a_deep: bool = bool(a["has_deep_draft_ship"])
				var b_deep: bool = bool(b["has_deep_draft_ship"])
				var dfa: int = (1 if a_deep else 0) if a_feeder else (0 if a_deep else 1)
				var dfb: int = (1 if b_deep else 0) if b_feeder else (0 if b_deep else 1)
				if dfa != dfb:
					return dfa < dfb
				var dca: Array = a["deep_draft_cargo_capacity"] if (a_feeder and a_deep) else (BigFrac.neg(a["deep_draft_cargo_capacity"]) if not a_feeder else BigFrac.zero())
				var dcb: Array = b["deep_draft_cargo_capacity"] if (b_feeder and b_deep) else (BigFrac.neg(b["deep_draft_cargo_capacity"]) if not b_feeder else BigFrac.zero())
				var dcc: int = BigFrac.cmp(dca, dcb)
				if dcc != 0:
					return dcc < 0
				var ca: Array = a["cargo_capacity"] if (a_feeder and a_deep) else BigFrac.neg(a["cargo_capacity"])
				var cb: Array = b["cargo_capacity"] if (b_feeder and b_deep) else BigFrac.neg(b["cargo_capacity"])
				var cc: int = BigFrac.cmp(ca, cb)
				if cc != 0:
					return cc < 0
				return String(a["fleet_id"]) < String(b["fleet_id"]))
		else:
			liner_fleets.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var ra: int = 0 if roles_by_fleet[a["fleet_id"]] == ROLE_TRUNK_TRADE_LOOP else 1
				var rb: int = 0 if roles_by_fleet[b["fleet_id"]] == ROLE_TRUNK_TRADE_LOOP else 1
				if ra != rb:
					return ra < rb
				var dfa: int = 0 if a["has_deep_draft_ship"] else 1
				var dfb: int = 0 if b["has_deep_draft_ship"] else 1
				if dfa != dfb:
					return dfa < dfb
				var dcc: int = BigFrac.cmp(a["deep_draft_cargo_capacity"], b["deep_draft_cargo_capacity"])
				if dcc != 0:
					return dcc > 0
				var cc: int = BigFrac.cmp(a["cargo_capacity"], b["cargo_capacity"])
				if cc != 0:
					return cc > 0
				return String(a["fleet_id"]) < String(b["fleet_id"]))
	elif archetype == ARCHETYPE_REGIONAL_STAPLE:
		liner_fleets.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var ra: int = 0 if roles_by_fleet[a["fleet_id"]] == ROLE_STAPLE_FEEDER_LOOP else 1
			var rb: int = 0 if roles_by_fleet[b["fleet_id"]] == ROLE_STAPLE_FEEDER_LOOP else 1
			if ra != rb:
				return ra < rb
			var cc: int = BigFrac.cmp(a["cargo_capacity"], b["cargo_capacity"])
			if cc != 0:
				return cc < 0
			return String(a["fleet_id"]) < String(b["fleet_id"]))
	else:
		liner_fleets.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var ra: int = 0 if roles_by_fleet[a["fleet_id"]] == ROLE_TRUNK_TRADE_LOOP else 1
			var rb: int = 0 if roles_by_fleet[b["fleet_id"]] == ROLE_TRUNK_TRADE_LOOP else 1
			if ra != rb:
				return ra < rb
			var cc: int = BigFrac.cmp(a["cargo_capacity"], b["cargo_capacity"])
			if cc != 0:
				return cc > 0
			return String(a["fleet_id"]) < String(b["fleet_id"]))

	var used_ext_sets: Dictionary = {}
	var used_ext_ports: Dictionary = {}
	var home_deficits_cache: Dictionary = {}
	var home_deficit_thresh: Array = config["home_staple_deficit_stock_days"]
	var home_recovery_thresh: Array = config["home_staple_recovery_stock_days"]
	var staple_sorted: Array = config["staple_good_ids_sorted"]
	var has_home_port: bool = home_port_id != null

	for fl in liner_fleets:
		var fid: String = fl["fleet_id"]
		var role: String = roles_by_fleet[fid]
		var is_home_bound: bool = bool(fl["bound_to_home_port"]) and has_home_port
		var anchor: String = String(home_port_id) if is_home_bound else String(fl["current_or_dest_port_id"])
		if not loop_pool_by_anchor.has(anchor):
			loop_pool_by_anchor[anchor] = generate_candidate_loops(anchor, known_port_ids, profiles, distance_cells_by_pair, config)
		var candidate_loops: Array = loop_pool_by_anchor[anchor]

		var deficient_home_staples: Dictionary = {}
		var most_urgent_home_staple: Variant = null
		if archetype == ARCHETYPE_REGIONAL_STAPLE and is_home_bound and role == ROLE_STAPLE_FEEDER_LOOP:
			var prev_m: Variant = (existing_mandates as Dictionary).get(fid, null) if existing_mandates != null else null
			var cont_rescue_set: Dictionary = {}
			var cont_tag: String = ""
			if prev_m != null and (prev_m as Dictionary)["role"] == ROLE_STAPLE_FEEDER_LOOP:
				var prg: Array = (prev_m as Dictionary)["home_rescue_goods"]
				if not prg.is_empty():
					var sorted_prg: Array = prg.duplicate()
					sorted_prg.sort()
					for rg in sorted_prg:
						cont_rescue_set[rg] = true
						cont_tag += String(rg) + KEY_SEP
			var dkey: String = "%s%s%s%s%s" % [anchor, KEY_SEP, archetype, KEY_SEP, cont_tag]
			if not home_deficits_cache.has(dkey):
				home_deficits_cache[dkey] = _compute_deficient_home_staples(
					known_intels.get(anchor, null),
					staple_sorted, home_deficit_thresh, home_recovery_thresh, cont_rescue_set, archetype)
			deficient_home_staples = home_deficits_cache[dkey]
			if not deficient_home_staples.is_empty():
				for gid in deficient_home_staples:
					if most_urgent_home_staple == null:
						most_urgent_home_staple = gid
					else:
						var c: int = BigFrac.cmp(deficient_home_staples[gid], deficient_home_staples[most_urgent_home_staple])
						if c < 0 or (c == 0 and String(gid) < String(most_urgent_home_staple)):
							most_urgent_home_staple = gid

		var scored: Array = []
		for loop in candidate_loops:
			var ek_arr: Array = _ext_ports_and_key(loop, anchor, is_home_bound)
			var ext_key: String = ek_arr[0]
			var ext_ports: Array = ek_arr[1]
			if used_ext_sets.has(ext_key):
				continue
			var sc_res: Dictionary = score_candidate_loop(
				loop, fl, archetype, known_intels, profiles, distance_cells_by_pair,
				current_tick, config, trade_memory, shallow_port_ids,
				lighterage_extra_stay_ticks, lighterage_fee_per_deep_cap, caches)
			var sc: int = int(sc_res["score"])
			if sc <= 0:
				continue
			var packed_ret_goods: Dictionary = (
				_packed_goods_for_return_leg(loop, anchor, fl, caches)
				if (is_home_bound and not deficient_home_staples.is_empty())
				else {}
			)
			var prio: Array = _evaluate_feeder_loop_priority(
				role, archetype, is_home_bound, anchor, loop, sc, bool(sc_res["is_feeder"]),
				String(sc_res["reason"]), deficient_home_staples, most_urgent_home_staple,
				known_intels, packed_ret_goods, config)
			var disjoint_bonus: int = DISJOINT_NO if _has_any_overlap(ext_ports, used_ext_ports) else DISJOINT_YES
			var shallow_pref: int = 0
			if prefer_shallow_sort and not shallow_port_ids.is_empty():
				var shallow_cnt: int = 0
				for p in loop:
					if shallow_port_ids.has(p):
						shallow_cnt += 1
				if fl["has_deep_draft_ship"]:
					shallow_pref = -shallow_cnt
				elif role == ROLE_STAPLE_FEEDER_LOOP:
					shallow_pref = shallow_cnt
			scored.append([int(prio[0]), disjoint_bonus, int(prio[1]), shallow_pref, loop, sc_res["focus_goods"], String(prio[2]), prio[3]])

		scored.sort_custom(func(a: Array, b: Array) -> bool:
			if a[0] != b[0]:
				return int(a[0]) > int(b[0])
			if a[1] != b[1]:
				return int(a[1]) > int(b[1])
			if a[2] != b[2]:
				return int(a[2]) > int(b[2])
			if a[3] != b[3]:
				return int(a[3]) > int(b[3])
			var la: Array = a[4]
			var lb: Array = b[4]
			if la.size() != lb.size():
				return la.size() < lb.size()
			return _compare_str_arrays(la, lb) < 0)

		var chosen_loop: Array = []
		var chosen_score: int = 0
		var chosen_goods: Array = []
		var chosen_reason: String = REASON_NO_VIABLE_LOOP
		var chosen_tier: int = TIER_NORMAL
		var chosen_home_rescue_goods: Array = []

		if not scored.is_empty():
			var top: Array = scored[0]
			chosen_tier = int(top[0])
			chosen_score = int(top[2])
			chosen_loop = top[4]
			chosen_goods = top[5]
			chosen_reason = String(top[6])
			chosen_home_rescue_goods = top[7]

		if (
			bool(config["enable_mandate_hysteresis"])
			and existing_mandates != null
			and (existing_mandates as Dictionary).has(fid)
			and not broken_fleet_ids.has(fid)
		):
			var old_m: Dictionary = (existing_mandates as Dictionary)[fid]
			var old_loop: Array = old_m["loop_ports"]
			if old_loop.size() >= MIN_LOOP_STOPS and old_loop.has(anchor):
				var old_ek_arr: Array = _ext_ports_and_key(old_loop, anchor, is_home_bound)
				var old_ext_key: String = old_ek_arr[0]
				if not used_ext_sets.has(old_ext_key):
					var old_res: Dictionary = score_candidate_loop(
						old_loop, fl, archetype, known_intels, profiles, distance_cells_by_pair,
						current_tick, config, trade_memory, shallow_port_ids,
						lighterage_extra_stay_ticks, lighterage_fee_per_deep_cap, caches)
					var old_sc: int = int(old_res["score"])
					if old_sc > 0:
						var old_packed_ret: Dictionary = (
							_packed_goods_for_return_leg(old_loop, anchor, fl, caches)
							if (is_home_bound and not deficient_home_staples.is_empty())
							else {}
						)
						var old_prio: Array = _evaluate_feeder_loop_priority(
							role, archetype, is_home_bound, anchor, old_loop, old_sc, bool(old_res["is_feeder"]),
							String(old_res["reason"]), deficient_home_staples, most_urgent_home_staple,
							known_intels, old_packed_ret, config)
						var old_tier: int = int(old_prio[0])
						var old_eff_sc: int = int(old_prio[1])
						var force_upgrade: bool = chosen_tier >= TIER_HOME_RESCUE_OTHER and old_tier < chosen_tier
						var hyst_thresh: Array = BigFrac.mul(BigFrac.from_int(old_eff_sc), config["mandate_switch_hysteresis_ratio"])
						if (not force_upgrade) and (chosen_loop.is_empty() or BigFrac.cmp(BigFrac.from_int(chosen_score), hyst_thresh) < 0):
							chosen_loop = old_loop
							chosen_score = old_eff_sc
							chosen_goods = old_res["focus_goods"]
							chosen_reason = String(old_prio[2])
							chosen_tier = old_tier
							chosen_home_rescue_goods = old_prio[3]

		if chosen_loop.is_empty():
			result[fid] = make_mandate(fid, ROLE_OPPORTUNIST_ROAMER, [], [], current_tick, 0, REASON_ROAMER_FALLBACK)
			continue

		var chosen_ek_arr: Array = _ext_ports_and_key(chosen_loop, anchor, is_home_bound)
		used_ext_sets[chosen_ek_arr[0]] = true
		for ep in (chosen_ek_arr[1] as Array):
			used_ext_ports[ep] = true
		result[fid] = make_mandate(
			fid, role, chosen_loop, chosen_goods, current_tick, chosen_score, chosen_reason, chosen_home_rescue_goods)

	# 開啟 prefer_shallow_draft_for_feeder 時執行確定性成對班輪環線交換檢查。
	if prefer_shallow_sort and not shallow_port_ids.is_empty():
		var fleet_by_id: Dictionary = {}
		for fl in liner_fleets:
			fleet_by_id[fl["fleet_id"]] = fl
		var assigned_liner_ids: Array = []
		for fid in result:
			var m: Dictionary = result[fid]
			if m["role"] != ROLE_OPPORTUNIST_ROAMER and not (m["loop_ports"] as Array).is_empty():
				assigned_liner_ids.append(fid)
		assigned_liner_ids.sort()
		var n_liners: int = assigned_liner_ids.size()
		if n_liners >= MIN_TRIPARTITE_POOL_PORTS:
			var max_swap_iters: int = n_liners * (n_liners - 1)
			for _iter in range(max_swap_iters):
				var swapped: bool = false
				for idx_a in range(n_liners):
					var fid_a: String = assigned_liner_ids[idx_a]
					var m_a: Dictionary = result[fid_a]
					if not (m_a["home_rescue_goods"] as Array).is_empty():
						continue
					var fl_a: Dictionary = fleet_by_id[fid_a]
					var d_a: Array = fl_a["deep_draft_cargo_capacity"] if fl_a["has_deep_draft_ship"] else BigFrac.zero()
					var s_a: int = 0
					for p in (m_a["loop_ports"] as Array):
						if shallow_port_ids.has(p):
							s_a += 1
					var is_hb_a: bool = bool(fl_a["bound_to_home_port"]) and has_home_port
					var anchor_a: String = String(home_port_id) if is_hb_a else String(fl_a["current_or_dest_port_id"])

					for idx_b in range(idx_a + 1, n_liners):
						var fid_b: String = assigned_liner_ids[idx_b]
						var m_b: Dictionary = result[fid_b]
						if not (m_b["home_rescue_goods"] as Array).is_empty():
							continue
						var fl_b: Dictionary = fleet_by_id[fid_b]
						var d_b: Array = fl_b["deep_draft_cargo_capacity"] if fl_b["has_deep_draft_ship"] else BigFrac.zero()
						var s_b: int = 0
						for p in (m_b["loop_ports"] as Array):
							if shallow_port_ids.has(p):
								s_b += 1
						var d_cmp: int = BigFrac.cmp(d_a, d_b)
						var s_diff: int = s_a - s_b
						if d_cmp == 0 or s_diff == 0 or (d_cmp * s_diff) <= 0:
							continue
						var is_hb_b: bool = bool(fl_b["bound_to_home_port"]) and has_home_port
						var anchor_b: String = String(home_port_id) if is_hb_b else String(fl_b["current_or_dest_port_id"])
						if (not (m_b["loop_ports"] as Array).has(anchor_a)) or (not (m_a["loop_ports"] as Array).has(anchor_b)):
							continue

						var res_ab: Dictionary = score_candidate_loop(
							m_b["loop_ports"], fl_a, archetype, known_intels, profiles, distance_cells_by_pair,
							current_tick, config, trade_memory, shallow_port_ids,
							lighterage_extra_stay_ticks, lighterage_fee_per_deep_cap, caches)
						if int(res_ab["score"]) <= 0:
							continue
						var res_ba: Dictionary = score_candidate_loop(
							m_a["loop_ports"], fl_b, archetype, known_intels, profiles, distance_cells_by_pair,
							current_tick, config, trade_memory, shallow_port_ids,
							lighterage_extra_stay_ticks, lighterage_fee_per_deep_cap, caches)
						if int(res_ba["score"]) <= 0:
							continue

						var prio_ab: Array = _evaluate_feeder_loop_priority(
							m_a["role"], archetype, is_hb_a, anchor_a, m_b["loop_ports"], int(res_ab["score"]),
							bool(res_ab["is_feeder"]), String(res_ab["reason"]), {}, null, known_intels, {}, config)
						var prio_ba: Array = _evaluate_feeder_loop_priority(
							m_b["role"], archetype, is_hb_b, anchor_b, m_a["loop_ports"], int(res_ba["score"]),
							bool(res_ba["is_feeder"]), String(res_ba["reason"]), {}, null, known_intels, {}, config)
						var eff_sc_ab: int = int(prio_ab[1])
						var eff_sc_ba: int = int(prio_ba[1])
						if eff_sc_ab <= 0 or eff_sc_ba <= 0 or not (prio_ab[3] as Array).is_empty() or not (prio_ba[3] as Array).is_empty():
							continue

						result[fid_a] = make_mandate(
							fid_a, m_a["role"], m_b["loop_ports"], res_ab["focus_goods"],
							current_tick, eff_sc_ab, String(prio_ab[2]), m_a["home_rescue_goods"])
						result[fid_b] = make_mandate(
							fid_b, m_b["role"], m_a["loop_ports"], res_ba["focus_goods"],
							current_tick, eff_sc_ba, String(prio_ba[2]), m_b["home_rescue_goods"])
						swapped = true
						break
					if swapped:
						break
				if not swapped:
					break

	return result
