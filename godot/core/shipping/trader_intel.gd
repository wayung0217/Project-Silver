extends RefCounted
## M4B 跨城散商 AI 市場情報與設定模組（Layer 5b，100% 零 float、純 int64 + BigInt/BigFrac）。
## 對應 src/silver_sim/trader_ai.py L1–L1387（設定、遙測、CityMarketIntel、即時情報擷取），
## 並內建純 int64 確定性亂數／BigFrac 加權抽樣（方案 2R-1）與無損輸出 M3B PortIntelSnapshot 之橋接器。
##
## 依賴方向（嚴格 DAG，無循環 preload）：
##   trader_intel.gd -> num/*, pricing.gd, market.gd, buy_orders.gd, trader_advisor.gd
##   不依賴 trader_route_planner.gd 或未來之 trader_ai.gd。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_INSUFFICIENT_STOCK: String = "InsufficientStockError"

## 短名單與從眾門檻常數（用途：候選過濾與從眾遙測計數；單位：城數／船隊數；來源：trader_ai.py L69-L71，規格已定）。
const EXACT_SHORTLIST_SIZE: int = 2
const ROUND_TRIP_SHORTLIST_SIZE: int = 3
const HERD_CONGESTION_FLEET_THRESHOLD: int = 3

## 梯形中點均值除數（純數學常數 2）。
const TRAPEZOID_DIVISOR: int = 2
const HALF_NUM: int = 1
const HALF_DEN: int = 2

## 純 int64 快篩固定比例縮放常數（嚴禁 Magic Number，零 float；來源：方案 2A 效能護欄）。
const SCREEN_PRICE_SCALE: int = 1000000
const SCREEN_DAYS_SCALE: int = 1000
const SCREEN_SPACE_SCALE: int = 1000000
const SCREEN_RATE_EXTRA: int = 1000
const SCREEN_MIN_UNIT_SPACE: int = 1

## 純 int64 / 32-bit 安全位移確定性 PRNG 與雜湊常數（來源：方案 2R-1，FNV-1a 32 + Mulberry32 數學常數）。
const MASK16: int = 0xFFFF
const MASK30: int = 0x3FFFFFFF
const MASK32: int = 0xFFFFFFFF
const SHIFT7: int = 7
const SHIFT14: int = 14
const SHIFT15: int = 15
const SHIFT16: int = 16
const SHIFT30: int = 30
const SHIFT32: int = 32
const SHIFT62: int = 62
const U62_COUNT: int = 1 << SHIFT62
const FNV32_PRIME: int = 16777619
const FNV32_OFFSET_A: int = 2166136261
const FNV32_OFFSET_B: int = 1236136722
const FNV32_SALT_BYTE: int = 0xA5
const WEYL32_STEP: int = 0x6D2B79F5
const MIX32_MUL_A: int = 0x85EBCA6B
const MULBERRY_ODD_OR_1: int = 1
const MULBERRY_ODD_OR_61: int = 61
const CHUNK30_BASE: int = 1073741824

## 預設設定常數（用途：省略選填參數時對齊 Python dataclass 預設值；來源：trader_ai.py L94-L194，規格已定）。
const DEFAULT_EXP_REVIEW_DAYS: int = 30
const DEFAULT_EXP_LOAD_NUM: int = 65
const DEFAULT_EXP_LOAD_DEN: int = 100
const DEFAULT_EXP_MAX_SHIPS: int = 8
const DEFAULT_EXP_RESERVE: int = 15000
const DEFAULT_EXP_MAX_NEW: int = 1
const DEFAULT_EXP_MIN_TRIPS: int = 1
const DEFAULT_FRESHNESS_HORIZON_DAYS: int = 30
const DEFAULT_FRESHNESS_MIN_NUM: int = 7
const DEFAULT_FRESHNESS_MIN_DEN: int = 10
const DEFAULT_DISPERSION_TOP_K: int = 3
const DEFAULT_DISPERSION_MIN_NUM: int = 88
const DEFAULT_DISPERSION_MIN_DEN: int = 100
const DEFAULT_RESTOCK_LOW_DAYS: int = 15
const DEFAULT_RESTOCK_MULT_NUM: int = 3
const DEFAULT_RESTOCK_MULT_DEN: int = 2
const DEFAULT_STOP_LOSS_SMALL_NUM: int = 3
const DEFAULT_STOP_LOSS_SMALL_DEN: int = 20
const DEFAULT_STOP_LOSS_MAX_RELOC_TICKS: int = 120

const DECIMAL_BASE: int = 10
const ASCII_ZERO: int = 48
const ASCII_NINE: int = 57


static func _err(kind: String) -> Dictionary:
	return _Core.err(kind)


static func bf_key(bf: Array) -> String:
	return _Core.bf_key(bf)


static func parse_big_frac(val: Variant) -> Array:
	return _Core.parse_big_frac(val)


static func big_frac_to_intfrac_or_empty(bf: Array) -> PackedInt64Array:
	return _Core.big_frac_to_intfrac_or_empty(bf)


static func eval_continuous_price_at_stock_big(
		price_model: Object,
		good_id: String,
		stock_bf: Array,
		daily_bf: Array,
		is_specialty: bool) -> Array:
	return _Core.eval_continuous_price_at_stock_big(price_model, good_id, stock_bf, daily_bf, is_specialty)


static func trade_value_big_safe(
		price_model: Object,
		good_id: String,
		stock_before_raw: int,
		stock_after_raw: int,
		daily_bf: Array,
		daily_if: PackedInt64Array,
		qty_scale: int,
		is_specialty: bool) -> Array:
	return _Core.trade_value_big_safe(
		price_model, good_id, stock_before_raw, stock_after_raw, daily_bf, daily_if, qty_scale, is_specialty)


static func eval_int_knots(knots_s: Array, daily_sub: int, stock_raw: int) -> int:
	return _Core.eval_int_knots(knots_s, daily_sub, stock_raw)


static func five_band_market_sell_pieces_big(
		price_model: Object,
		good_id: String,
		base_stock_bf: Array,
		daily_bf: Array,
		is_specialty: bool) -> Array:
	return _Core.five_band_market_sell_pieces_big(price_model, good_id, base_stock_bf, daily_bf, is_specialty)


static func merge_buy_orders_with_market_big(
		price_model: Object,
		good_id: String,
		base_stock_bf: Array,
		daily_bf: Array,
		is_specialty: bool,
		orders: Array,
		max_total_q_bf: Array,
		qty_scale: int) -> Dictionary:
	return _Core.merge_buy_orders_with_market_big(
		price_model, good_id, base_stock_bf, daily_bf, is_specialty, orders, max_total_q_bf, qty_scale)


# ---------------------------------------------------------------- 方案 2R-1：純 int64 確定性雜湊／PRNG／BigFrac 加權抽樣

static func _u32_mul(a: int, b: int) -> int:
	var ua: int = a & MASK32
	var ub: int = b & MASK32
	var a_lo: int = ua & MASK16
	var a_hi: int = ua >> SHIFT16
	var b_lo: int = ub & MASK16
	var b_hi: int = ub >> SHIFT16
	var mid: int = ((a_lo * b_hi) + (a_hi * b_lo)) & MASK16
	return ((a_lo * b_lo) + (mid << SHIFT16)) & MASK32


static func hash_seed_u62(text: String) -> int:
	var bytes: PackedByteArray = text.to_utf8_buffer()
	var h0: int = FNV32_OFFSET_A
	var h1: int = FNV32_OFFSET_B
	for b in bytes:
		var bi: int = int(b)
		h0 = _u32_mul(h0 ^ bi, FNV32_PRIME)
		h1 = _u32_mul(h1 ^ (bi ^ FNV32_SALT_BYTE), FNV32_PRIME)
	return ((h1 & MASK30) << SHIFT32) | h0


static func make_rng(seed_int: int) -> Dictionary:
	var lo: int = seed_int & MASK32
	var hi: int = (seed_int >> SHIFT32) & MASK32
	var s: int = _u32_mul(lo ^ hi ^ WEYL32_STEP, MIX32_MUL_A)
	return {"state": s}


static func rng_next_u32(rng: Dictionary) -> int:
	var s: int = (int(rng["state"]) + WEYL32_STEP) & MASK32
	rng["state"] = s
	var z: int = s
	z = _u32_mul(z ^ (z >> SHIFT15), z | MULBERRY_ODD_OR_1)
	var z2: int = _u32_mul(z ^ (z >> SHIFT7), z | MULBERRY_ODD_OR_61)
	z = (z ^ ((z + z2) & MASK32)) & MASK32
	return (z ^ (z >> SHIFT14)) & MASK32


static func rng_next_u62(rng: Dictionary) -> int:
	var hi: int = rng_next_u32(rng) & MASK30
	var lo: int = rng_next_u32(rng)
	return (hi << SHIFT32) | lo


static func rng_rand_below(rng: Dictionary, bound: int) -> int:
	if bound <= 1:
		return 0
	if bound <= (1 << SHIFT30):
		var pow2: int = 1
		while pow2 < bound:
			pow2 = pow2 << 1
		var top_mask: int = pow2 - 1
		while true:
			var r32: int = rng_next_u32(rng) & top_mask
			if r32 < bound:
				return r32
	var limit: int = U62_COUNT - (U62_COUNT % bound)
	while true:
		var r62: int = rng_next_u62(rng)
		if r62 < limit:
			return r62 % bound
	return 0


static func rng_shuffle_inplace(rng: Dictionary, arr: Array) -> void:
	var n: int = arr.size()
	var i: int = n - 1
	while i > 0:
		var j: int = rng_rand_below(rng, i + 1)
		if i != j:
			var tmp: Variant = arr[i]
			arr[i] = arr[j]
			arr[j] = tmp
		i -= 1


static func rng_rand_below_big(rng: Dictionary, bound_bi: PackedInt64Array) -> PackedInt64Array:
	if BigInt.cmp(bound_bi, BigInt.from_int(1)) <= 0:
		return BigInt.zero()
	var bits: int = BigInt.bit_length(bound_bi)
	var chunks: int = (bits + SHIFT30 - 1) / SHIFT30
	var top_bits: int = bits - (chunks - 1) * SHIFT30
	var top_mask: int = (1 << top_bits) - 1
	var chunk_base: PackedInt64Array = BigInt.from_int(CHUNK30_BASE)
	while true:
		var cand: PackedInt64Array = BigInt.from_int(rng_next_u32(rng) & top_mask)
		for _c in range(chunks - 1):
			cand = BigInt.add(BigInt.mul(cand, chunk_base), BigInt.from_int(rng_next_u32(rng) & MASK30))
		if BigInt.cmp(cand, bound_bi) < 0:
			return cand
	return BigInt.zero()


## 純 BigFrac 確定性權重抽籤（零 float）：依 eligible_indices 對應之正分數權重做無偏整數比例抽籤。
static func pick_weighted_index_bigfrac(rng: Dictionary, scores_bf: Array, eligible_indices: Array) -> int:
	if eligible_indices.is_empty():
		return -1
	var prod_den: PackedInt64Array = BigInt.from_int(1)
	for idx_v in eligible_indices:
		var idx: int = int(idx_v)
		var s_bf: Array = scores_bf[idx]
		if BigFrac.sign_of(s_bf) > 0:
			prod_den = BigInt.mul(prod_den, s_bf[1])
	var scaled_weights: Array = []
	var total_w: PackedInt64Array = BigInt.zero()
	for idx_v in eligible_indices:
		var idx: int = int(idx_v)
		var s_bf: Array = scores_bf[idx]
		var w: PackedInt64Array = BigInt.zero()
		if BigFrac.sign_of(s_bf) > 0:
			w = BigInt.mul(s_bf[0], BigInt.floor_div(prod_den, s_bf[1]))
		scaled_weights.append(w)
		total_w = BigInt.add(total_w, w)
	if BigInt.sign_of(total_w) <= 0:
		return int(eligible_indices[0])
	var pick: PackedInt64Array = rng_rand_below_big(rng, total_w)
	var acc: PackedInt64Array = BigInt.zero()
	for pos in range(eligible_indices.size()):
		acc = BigInt.add(acc, scaled_weights[pos])
		if BigInt.cmp(pick, acc) < 0:
			return int(eligible_indices[pos])
	return int(eligible_indices[eligible_indices.size() - 1])


# ---------------------------------------------------------------- 設定、遙測與急單情報建構

static func make_fleet_expansion_config(fields: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var en: Variant = fields.get("enabled", false)
	var req_ret: Variant = fields.get("require_retained_earnings_only", false)
	var req_pos: Variant = fields.get("require_positive_recent_operating_profit", false)
	if typeof(en) != TYPE_BOOL or typeof(req_ret) != TYPE_BOOL or typeof(req_pos) != TYPE_BOOL:
		return _Core.err(ERR_TYPE)

	var rev_days: Variant = fields.get("review_interval_days", DEFAULT_EXP_REVIEW_DAYS)
	var max_ships: Variant = fields.get("max_ships_per_fleet", DEFAULT_EXP_MAX_SHIPS)
	var max_new: Variant = fields.get("max_new_ships_per_trader_per_review", DEFAULT_EXP_MAX_NEW)
	var min_trips: Variant = fields.get("min_trips_since_last_expansion", DEFAULT_EXP_MIN_TRIPS)
	if not (_Core.is_valid_int(rev_days) and _Core.is_valid_int(max_ships) and _Core.is_valid_int(max_new) and _Core.is_valid_int(min_trips)):
		return _Core.err(ERR_TYPE)
	if int(rev_days) < 1 or int(max_ships) < 1 or int(max_new) < 1 or int(min_trips) < 1:
		return _Core.err(ERR_VALUE)

	var load_raw: Variant = fields.get("min_recent_trade_load_ratio", BigFrac.make_ints(DEFAULT_EXP_LOAD_NUM, DEFAULT_EXP_LOAD_DEN))
	var load_bf: Array = _Core.parse_big_frac(load_raw)
	if load_bf.is_empty():
		return _Core.err(Int128Math.take_error())
	if BigFrac.sign_of(load_bf) <= 0 or BigFrac.cmp(load_bf, BigFrac.one()) > 0:
		return _Core.err(ERR_VALUE)

	var res_raw: Variant = fields.get("cash_reserve_after_purchase", DEFAULT_EXP_RESERVE)
	var res_bf: Array = _Core.parse_big_frac(res_raw)
	if res_bf.is_empty():
		return _Core.err(Int128Math.take_error())
	if BigFrac.sign_of(res_bf) < 0:
		return _Core.err(ERR_VALUE)

	var wc_raw: Variant = fields.get("working_capital_per_existing_ship", 0)
	var wc_bf: Array = _Core.parse_big_frac(wc_raw)
	if wc_bf.is_empty():
		return _Core.err(Int128Math.take_error())
	if BigFrac.sign_of(wc_bf) < 0:
		return _Core.err(ERR_VALUE)

	var costs_out: Dictionary = {}
	if fields.has("ship_purchase_cost_by_type") and fields["ship_purchase_cost_by_type"] != null:
		if not (fields["ship_purchase_cost_by_type"] is Dictionary):
			return _Core.err(ERR_TYPE)
		var src_costs: Dictionary = fields["ship_purchase_cost_by_type"]
		for st_id in src_costs:
			var st_s: String = String(st_id)
			if st_s.is_empty():
				return _Core.err(ERR_VALUE)
			var c_bf: Array = _Core.parse_big_frac(src_costs[st_id])
			if c_bf.is_empty():
				return _Core.err(Int128Math.take_error())
			if BigFrac.sign_of(c_bf) <= 0:
				return _Core.err(ERR_VALUE)
			costs_out[st_s] = c_bf

	return {
		"ok": true,
		"config": {
			"enabled": bool(en),
			"review_interval_days": int(rev_days),
			"min_recent_trade_load_ratio": load_bf,
			"max_ships_per_fleet": int(max_ships),
			"cash_reserve_after_purchase": res_bf,
			"ship_purchase_cost_by_type": costs_out,
			"max_new_ships_per_trader_per_review": int(max_new),
			"min_trips_since_last_expansion": int(min_trips),
			"working_capital_per_existing_ship": wc_bf,
			"require_retained_earnings_only": bool(req_ret),
			"require_positive_recent_operating_profit": bool(req_pos),
		},
	}


static func make_trader_ai_config(fields: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var req_frac_keys: Array = [
		"min_dispatch_profit",
		"min_dispatch_roi",
		"hop_discount_step",
		"min_discount_floor_ratio",
	]
	for rk in req_frac_keys:
		if not fields.has(rk):
			return _Core.err(ERR_VALUE)

	var mdp: Array = _Core.parse_big_frac(fields["min_dispatch_profit"])
	var mdr: Array = _Core.parse_big_frac(fields["min_dispatch_roi"])
	var hds: Array = _Core.parse_big_frac(fields["hop_discount_step"])
	var mdfr: Array = _Core.parse_big_frac(fields["min_discount_floor_ratio"])
	if mdp.is_empty() or mdr.is_empty() or hds.is_empty() or mdfr.is_empty():
		return _Core.err(Int128Math.take_error())

	var one_bf: Array = BigFrac.one()
	if BigFrac.sign_of(mdp) < 0 or BigFrac.sign_of(mdr) < 0 or BigFrac.sign_of(hds) < 0:
		return _Core.err(ERR_VALUE)
	if BigFrac.sign_of(mdfr) < 0 or BigFrac.cmp(mdfr, one_bf) > 0:
		return _Core.err(ERR_VALUE)

	var idle_recheck: Variant = fields.get("idle_recheck_ticks", null)
	var max_hops: Variant = fields.get("max_cargo_hops", null)
	var max_hold: Variant = fields.get("max_cargo_hold_ticks", null)
	var stagger_max: Variant = fields.get("initial_stagger_max_ticks", 0)
	var stagger_seed: Variant = fields.get("initial_stagger_seed", 0)
	var home_away_hops: Variant = fields.get("home_port_max_away_hops", 0)
	var fresh_horizon: Variant = fields.get("freshness_discount_horizon_days", DEFAULT_FRESHNESS_HORIZON_DAYS)
	var disp_k: Variant = fields.get("dispersion_top_k", DEFAULT_DISPERSION_TOP_K)
	for iv in [idle_recheck, max_hops, max_hold, stagger_max, stagger_seed, home_away_hops, fresh_horizon, disp_k]:
		if not _Core.is_valid_int(iv):
			return _Core.err(ERR_TYPE)
	if int(idle_recheck) < 1 or int(max_hops) < 1 or int(max_hold) < 1:
		return _Core.err(ERR_VALUE)
	if int(stagger_max) < 0 or int(home_away_hops) < 0 or int(fresh_horizon) < 1 or int(disp_k) < 1:
		return _Core.err(ERR_VALUE)

	var bool_defaults: Dictionary = {
		"include_port_stay_in_score": false,
		"compare_empty_reposition_against_local": false,
		"allow_reposition_piggyback_cargo": false,
		"same_owner_reservation_only": false,
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
	}
	var bools: Dictionary = {}
	for bk in bool_defaults:
		var bv: Variant = fields.get(bk, bool_defaults[bk])
		if typeof(bv) != TYPE_BOOL:
			return _Core.err(ERR_VALUE)
		bools[bk] = bool(bv)

	var it_disc: Array = _Core.parse_big_frac(fields.get("in_transit_cargo_discount_ratio", 0))
	var ret_res: Array = _Core.parse_big_frac(fields.get("planned_return_reservation_ratio", 0))
	var home_prio: Array = _Core.parse_big_frac(fields.get("home_port_return_priority_multiplier", 1))
	var repo_ratio: Array = _Core.parse_big_frac(fields.get("empty_reposition_vs_local_min_ratio", 1))
	var repo_res: Array = _Core.parse_big_frac(fields.get("reposition_origin_reservation_ratio", 0))
	var proj_ratio: Array = _Core.parse_big_frac(fields.get("voyage_consumption_projection_ratio", 0))
	var fresh_min: Array = _Core.parse_big_frac(fields.get("freshness_min_confidence_ratio", BigFrac.make_ints(DEFAULT_FRESHNESS_MIN_NUM, DEFAULT_FRESHNESS_MIN_DEN)))
	var disp_min: Array = _Core.parse_big_frac(fields.get("dispersion_score_min_ratio", BigFrac.make_ints(DEFAULT_DISPERSION_MIN_NUM, DEFAULT_DISPERSION_MIN_DEN)))
	var prev_low: Array = _Core.parse_big_frac(fields.get("preventive_restock_low_stock_days", DEFAULT_RESTOCK_LOW_DAYS))
	var prev_mult: Array = _Core.parse_big_frac(fields.get("preventive_restock_priority_multiplier", BigFrac.make_ints(DEFAULT_RESTOCK_MULT_NUM, DEFAULT_RESTOCK_MULT_DEN)))
	for bchk in [it_disc, ret_res, home_prio, repo_ratio, repo_res, proj_ratio, fresh_min, disp_min, prev_low, prev_mult]:
		if bchk.is_empty():
			return _Core.err(Int128Math.take_error())

	for uval in [it_disc, ret_res, repo_res, proj_ratio, fresh_min, disp_min]:
		if BigFrac.sign_of(uval) < 0 or BigFrac.cmp(uval, one_bf) > 0:
			return _Core.err(ERR_VALUE)
	if BigFrac.cmp(home_prio, one_bf) < 0 or BigFrac.cmp(repo_ratio, one_bf) < 0 or BigFrac.cmp(prev_mult, one_bf) < 0:
		return _Core.err(ERR_VALUE)
	if BigFrac.sign_of(prev_low) < 0:
		return _Core.err(ERR_VALUE)

	var fleet_exp: Variant = null
	if fields.has("fleet_expansion") and fields["fleet_expansion"] != null:
		if not (fields["fleet_expansion"] is Dictionary):
			return _Core.err(ERR_TYPE)
		var fex_dict: Dictionary = fields["fleet_expansion"]
		if fex_dict.has("enabled") and not fex_dict.has("ok"):
			var fex_res: Dictionary = make_fleet_expansion_config(fex_dict)
			if not fex_res.get("ok", false):
				return fex_res
			fleet_exp = fex_res["config"]
		else:
			return _Core.err(ERR_VALUE)

	var restock_set: Dictionary = {}
	if fields.has("preventive_restock_good_ids") and fields["preventive_restock_good_ids"] != null:
		var rg: Variant = fields["preventive_restock_good_ids"]
		if rg is Dictionary:
			for gid in (rg as Dictionary):
				if bool((rg as Dictionary)[gid]):
					restock_set[String(gid)] = true
		elif rg is Array or rg is PackedStringArray:
			for gid in rg:
				restock_set[String(gid)] = true
		else:
			return _Core.err(ERR_TYPE)

	var sl_small: Array = _Core.parse_big_frac(fields.get("stop_loss_local_small_cargo_ratio", BigFrac.make_ints(DEFAULT_STOP_LOSS_SMALL_NUM, DEFAULT_STOP_LOSS_SMALL_DEN)))
	var sl_dust: Array = _Core.parse_big_frac(fields.get("stop_loss_dust_clear_ratio", 0))
	if sl_small.is_empty() or sl_dust.is_empty():
		return _Core.err(Int128Math.take_error())
	if BigFrac.sign_of(sl_small) < 0 or BigFrac.cmp(sl_small, one_bf) > 0:
		return _Core.err(ERR_VALUE)
	if BigFrac.sign_of(sl_dust) < 0 or BigFrac.cmp(sl_dust, one_bf) > 0:
		return _Core.err(ERR_VALUE)
	var sl_req_wages_v: Variant = fields.get("stop_loss_relocation_require_gain_above_wages", true)
	if typeof(sl_req_wages_v) != TYPE_BOOL:
		return _Core.err(ERR_VALUE)
	var sl_max_vt_v: Variant = fields.get("stop_loss_max_relocation_voyage_ticks", DEFAULT_STOP_LOSS_MAX_RELOC_TICKS)
	if not _Core.is_valid_int(sl_max_vt_v) or int(sl_max_vt_v) < 0:
		return _Core.err(ERR_VALUE)

	return {
		"ok": true,
		"config": {
			"min_dispatch_profit": mdp,
			"min_dispatch_roi": mdr,
			"idle_recheck_ticks": int(idle_recheck),
			"hop_discount_step": hds,
			"min_discount_floor_ratio": mdfr,
			"max_cargo_hops": int(max_hops),
			"max_cargo_hold_ticks": int(max_hold),
			"initial_stagger_max_ticks": int(stagger_max),
			"initial_stagger_seed": int(stagger_seed),
			"include_port_stay_in_score": bools["include_port_stay_in_score"],
			"compare_empty_reposition_against_local": bools["compare_empty_reposition_against_local"],
			"in_transit_cargo_discount_ratio": it_disc,
			"planned_return_reservation_ratio": ret_res,
			"home_port_return_priority_multiplier": home_prio,
			"home_port_max_away_hops": int(home_away_hops),
			"allow_reposition_piggyback_cargo": bools["allow_reposition_piggyback_cargo"],
			"empty_reposition_vs_local_min_ratio": repo_ratio,
			"reposition_origin_reservation_ratio": repo_res,
			"voyage_consumption_projection_ratio": proj_ratio,
			"fleet_expansion": fleet_exp,
			"same_owner_reservation_only": bools["same_owner_reservation_only"],
			"enable_freshness_risk_discount": bools["enable_freshness_risk_discount"],
			"freshness_discount_horizon_days": int(fresh_horizon),
			"freshness_min_confidence_ratio": fresh_min,
			"enable_top_k_route_dispersion": bools["enable_top_k_route_dispersion"],
			"dispersion_top_k": int(disp_k),
			"dispersion_score_min_ratio": disp_min,
			"enable_home_port_preventive_restock": bools["enable_home_port_preventive_restock"],
			"preventive_restock_low_stock_days": prev_low,
			"preventive_restock_priority_multiplier": prev_mult,
			"preventive_restock_good_ids": restock_set,
			"stop_loss_local_small_cargo_ratio": sl_small,
			"stop_loss_relocation_require_gain_above_wages": bool(sl_req_wages_v),
			"stop_loss_max_relocation_voyage_ticks": int(sl_max_vt_v),
			"stop_loss_dust_clear_ratio": sl_dust,
			"shipbuilding_ordnance_urgent_priority_mult": _Core.parse_big_frac(fields.get("shipbuilding_ordnance_urgent_priority_mult", BigFrac.one())),
			"band4_glut_export_priority_mult": _Core.parse_big_frac(fields.get("band4_glut_export_priority_mult", BigFrac.one())),
			"perf_enabled": bool(fields.get("perf_enabled", false)),
			"perf_idle_replan_cooldown_hours": int(fields.get("perf_idle_replan_cooldown_hours", 0)),
			"perf_advisor_replan_interval_days": int(fields.get("perf_advisor_replan_interval_days", 0)),
			"perf_max_fleet_evals_per_tick": int(fields.get("perf_max_fleet_evals_per_tick", 0)),
			"perf_enable_tick_intel_cache": bool(fields.get("perf_enable_tick_intel_cache", false)),
			"perf_enable_fast_candidate_pruning": bool(fields.get("perf_enable_fast_candidate_pruning", false)),
			"_hop_discount_step_scaled": BigFrac.floor_int(BigFrac.mul(hds, BigFrac.from_int(SCREEN_PRICE_SCALE))),
			"_min_discount_floor_scaled": BigFrac.floor_int(BigFrac.mul(mdfr, BigFrac.from_int(SCREEN_PRICE_SCALE))),
			"_voyage_proj_scaled": BigFrac.floor_int(BigFrac.mul(proj_ratio, BigFrac.from_int(SCREEN_DAYS_SCALE))),
			"_min_dispatch_roi_scaled": BigFrac.floor_int(BigFrac.mul(mdr, BigFrac.from_int(SCREEN_PRICE_SCALE))),
		},
	}


static func make_trader_ai_telemetry(fields: Dictionary = {}) -> Dictionary:
	return {
		"decision_evaluations": int(fields.get("decision_evaluations", 0)),
		"idle_cooldown_skips": int(fields.get("idle_cooldown_skips", 0)),
		"quick_reject_skips": int(fields.get("quick_reject_skips", 0)),
		"trade_dispatches": int(fields.get("trade_dispatches", 0)),
		"reposition_dispatches": int(fields.get("reposition_dispatches", 0)),
		"stop_loss_local_liquidations": int(fields.get("stop_loss_local_liquidations", 0)),
		"stop_loss_relocation_dispatches": int(fields.get("stop_loss_relocation_dispatches", 0)),
		"buy_order_deliveries": int(fields.get("buy_order_deliveries", 0)),
		"ships_added": int(fields.get("ships_added", 0)),
		"crew_added": int(fields.get("crew_added", 0)),
		"ship_purchase_spend_raw": int(fields.get("ship_purchase_spend_raw", 0)),
		"stop_loss_local_sold_qty_raw": int(fields.get("stop_loss_local_sold_qty_raw", 0)),
		"stop_loss_relocation_qty_raw": int(fields.get("stop_loss_relocation_qty_raw", 0)),
		"expected_trade_profit_raw_total": int(fields.get("expected_trade_profit_raw_total", 0)),
		"top_k_dispersed_dispatches": int(fields.get("top_k_dispersed_dispatches", 0)),
		"preventive_restock_dispatches": int(fields.get("preventive_restock_dispatches", 0)),
		"liner_trade_dispatches": int(fields.get("liner_trade_dispatches", 0)),
		"liner_empty_reposition_dispatches": int(fields.get("liner_empty_reposition_dispatches", 0)),
		"liner_skip_stop_dispatches": int(fields.get("liner_skip_stop_dispatches", 0)),
		"liner_circuit_breaker_triggers": int(fields.get("liner_circuit_breaker_triggers", 0)),
		"advisor_reviews_run": int(fields.get("advisor_reviews_run", 0)),
		"burn_memory_records_logged": int(fields.get("burn_memory_records_logged", 0)),
		"roamer_trade_dispatches": int(fields.get("roamer_trade_dispatches", 0)),
		"liner_stop_loss_local_liquidations": int(fields.get("liner_stop_loss_local_liquidations", 0)),
		"roamer_stop_loss_local_liquidations": int(fields.get("roamer_stop_loss_local_liquidations", 0)),
		"liner_stop_loss_local_sold_qty_raw": int(fields.get("liner_stop_loss_local_sold_qty_raw", 0)),
		"roamer_stop_loss_local_sold_qty_raw": int(fields.get("roamer_stop_loss_local_sold_qty_raw", 0)),
		"non_trade_ship_ai_purchase_count": int(fields.get("non_trade_ship_ai_purchase_count", 0)),
	}


static func make_mutable_fleet_telemetry(fleet_id: String, home_port_id: Variant = null) -> Dictionary:
	return {
		"fleet_id": fleet_id,
		"home_port_id": home_port_id,
		"trade_dispatches": 0,
		"empty_reposition_dispatches": 0,
		"stop_loss_local_liquidations": 0,
		"stop_loss_relocation_dispatches": 0,
		"home_arrivals": 0,
		"total_departures": 0,
		"sum_departure_load_ratio": BigFrac.zero(),
		"goods_bought_qty_raw": 0,
		"goods_bought_space": BigFrac.zero(),
		"goods_sold_qty_raw": 0,
		"max_other_fleets_same_dest": 0,
		"departures_with_3plus_en_route": 0,
		"reposition_piggyback_dispatches": 0,
		"sum_trade_load_ratio": BigFrac.zero(),
		"sum_trade_cargo_space": BigFrac.zero(),
		"chained_empty_repositions": 0,
		"buy_order_deliveries": 0,
		"buy_order_delivered_qty_raw": 0,
		"goods_bought_qty_raw_by_good": {},
		"last_dispatch_kind": "",
		"ships_added": 0,
		"crew_added": 0,
		"ship_purchase_spend_raw": 0,
		"departures_with_3plus_same_good_en_route": 0,
		"max_other_fleets_same_dest_good": 0,
		"expected_trade_profit_raw_total": 0,
		"stop_loss_local_sold_qty_raw": 0,
		"stop_loss_relocation_qty_raw": 0,
		"top_k_dispersed_dispatches": 0,
		"preventive_restock_dispatches": 0,
		"liner_trade_dispatches": 0,
		"roamer_trade_dispatches": 0,
		"liner_empty_reposition_dispatches": 0,
		"liner_skip_stop_dispatches": 0,
		"liner_circuit_breaker_triggers": 0,
		"liner_stop_loss_local_liquidations": 0,
		"roamer_stop_loss_local_liquidations": 0,
		"liner_stop_loss_local_sold_qty_raw": 0,
		"roamer_stop_loss_local_sold_qty_raw": 0,
	}


static func freeze_fleet_telemetry(mut: Dictionary) -> Dictionary:
	var raw_by_good: Dictionary = mut["goods_bought_qty_raw_by_good"]
	var keys: Array = raw_by_good.keys()
	keys.sort()
	var sorted_by_good: Dictionary = {}
	for gid in keys:
		sorted_by_good[gid] = int(raw_by_good[gid])
	return {
		"fleet_id": mut["fleet_id"],
		"home_port_id": mut["home_port_id"],
		"trade_dispatches": int(mut["trade_dispatches"]),
		"empty_reposition_dispatches": int(mut["empty_reposition_dispatches"]),
		"stop_loss_local_liquidations": int(mut["stop_loss_local_liquidations"]),
		"stop_loss_relocation_dispatches": int(mut["stop_loss_relocation_dispatches"]),
		"home_arrivals": int(mut["home_arrivals"]),
		"total_departures": int(mut["total_departures"]),
		"sum_departure_load_ratio": mut["sum_departure_load_ratio"],
		"goods_bought_qty_raw": int(mut["goods_bought_qty_raw"]),
		"goods_bought_space": mut["goods_bought_space"],
		"goods_sold_qty_raw": int(mut["goods_sold_qty_raw"]),
		"max_other_fleets_same_dest": int(mut["max_other_fleets_same_dest"]),
		"departures_with_3plus_en_route": int(mut["departures_with_3plus_en_route"]),
		"reposition_piggyback_dispatches": int(mut["reposition_piggyback_dispatches"]),
		"sum_trade_load_ratio": mut["sum_trade_load_ratio"],
		"sum_trade_cargo_space": mut["sum_trade_cargo_space"],
		"chained_empty_repositions": int(mut["chained_empty_repositions"]),
		"buy_order_deliveries": int(mut["buy_order_deliveries"]),
		"buy_order_delivered_qty_raw": int(mut["buy_order_delivered_qty_raw"]),
		"goods_bought_qty_raw_by_good": sorted_by_good,
		"ships_added": int(mut["ships_added"]),
		"crew_added": int(mut["crew_added"]),
		"ship_purchase_spend_raw": int(mut["ship_purchase_spend_raw"]),
		"departures_with_3plus_same_good_en_route": int(mut["departures_with_3plus_same_good_en_route"]),
		"max_other_fleets_same_dest_good": int(mut["max_other_fleets_same_dest_good"]),
		"expected_trade_profit_raw_total": int(mut["expected_trade_profit_raw_total"]),
		"stop_loss_local_sold_qty_raw": int(mut["stop_loss_local_sold_qty_raw"]),
		"stop_loss_relocation_qty_raw": int(mut["stop_loss_relocation_qty_raw"]),
		"top_k_dispersed_dispatches": int(mut["top_k_dispersed_dispatches"]),
		"preventive_restock_dispatches": int(mut["preventive_restock_dispatches"]),
		"liner_trade_dispatches": int(mut["liner_trade_dispatches"]),
		"roamer_trade_dispatches": int(mut["roamer_trade_dispatches"]),
		"liner_empty_reposition_dispatches": int(mut["liner_empty_reposition_dispatches"]),
		"liner_skip_stop_dispatches": int(mut["liner_skip_stop_dispatches"]),
		"liner_circuit_breaker_triggers": int(mut["liner_circuit_breaker_triggers"]),
		"liner_stop_loss_local_liquidations": int(mut["liner_stop_loss_local_liquidations"]),
		"roamer_stop_loss_local_liquidations": int(mut["roamer_stop_loss_local_liquidations"]),
		"liner_stop_loss_local_sold_qty_raw": int(mut["liner_stop_loss_local_sold_qty_raw"]),
		"roamer_stop_loss_local_sold_qty_raw": int(mut["roamer_stop_loss_local_sold_qty_raw"]),
	}


static func make_buy_order_entry(remaining_qty_raw: int, effective_unit_price: Variant) -> Dictionary:
	return _Core.make_buy_order_entry(remaining_qty_raw, effective_unit_price)


# ---------------------------------------------------------------- 內部共享輔助核心（供外部及內部類別安全共用）

class _Core:
	static func err(kind: String) -> Dictionary:
		Int128Math._fail(kind)
		return {"ok": false, "error": kind}

	static func is_valid_int(v: Variant) -> bool:
		return typeof(v) == TYPE_INT

	static func bf_key(bf: Array) -> String:
		return "%s/%s" % [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]

	static func parse_big_frac(val: Variant) -> Array:
		if typeof(val) == TYPE_FLOAT:
			Int128Math._fail(ERR_TYPE)
			return []
		if typeof(val) == TYPE_INT:
			return BigFrac.from_int(int(val))
		if val is PackedInt64Array:
			var iv: PackedInt64Array = val
			if not IntFrac.is_valid(iv):
				Int128Math._fail(ERR_VALUE)
				return []
			return BigFrac.from_int_frac(iv)
		if val is Array:
			var arr: Array = val
			if arr.size() == 2 and arr[0] is PackedInt64Array and arr[1] is PackedInt64Array:
				return BigFrac.make(arr[0], arr[1])
			if arr.size() == 2 and typeof(arr[0]) == TYPE_INT and typeof(arr[1]) == TYPE_INT:
				if int(arr[1]) == 0:
					Int128Math._fail(ERR_VALUE)
					return []
				return BigFrac.make_ints(int(arr[0]), int(arr[1]))
			if arr.size() == 2 and typeof(arr[0]) == TYPE_STRING and typeof(arr[1]) == TYPE_STRING:
				return BigFrac.from_text_pair(arr)
			Int128Math._fail(ERR_TYPE)
			return []
		if typeof(val) == TYPE_STRING:
			var s: String = String(val).strip_edges()
			if s.is_empty():
				Int128Math._fail(ERR_VALUE)
				return []
			var slash_pos: int = s.find("/")
			if slash_pos >= 0:
				var lhs: String = s.substr(0, slash_pos).strip_edges()
				var rhs: String = s.substr(slash_pos + 1).strip_edges()
				return BigFrac.from_text_pair([lhs, rhs])
			return parse_decimal_string_big(s)
		Int128Math._fail(ERR_TYPE)
		return []

	static func parse_decimal_string_big(text: String) -> Array:
		var s: String = text.strip_edges()
		var neg: bool = false
		if s.begins_with("-"):
			neg = true
			s = s.substr(1)
		elif s.begins_with("+"):
			s = s.substr(1)
		if s.is_empty():
			Int128Math._fail(ERR_VALUE)
			return []
		var dot_pos: int = s.find(".")
		var digits: String = ""
		var frac_len: int = 0
		if dot_pos < 0:
			digits = s
		else:
			if s.find(".", dot_pos + 1) >= 0:
				Int128Math._fail(ERR_VALUE)
				return []
			var int_part: String = s.substr(0, dot_pos)
			var frac_part: String = s.substr(dot_pos + 1)
			if int_part.is_empty() and frac_part.is_empty():
				Int128Math._fail(ERR_VALUE)
				return []
			digits = int_part + frac_part
			frac_len = frac_part.length()
		for i in range(digits.length()):
			var c: int = digits.unicode_at(i)
			if c < ASCII_ZERO or c > ASCII_NINE:
				Int128Math._fail(ERR_VALUE)
				return []
		var num_bi: PackedInt64Array = BigInt.from_text(("-" if neg else "") + digits)
		var den_bi: PackedInt64Array = BigInt.pow_int(BigInt.from_int(DECIMAL_BASE), frac_len)
		return BigFrac.make(num_bi, den_bi)

	static func big_frac_to_intfrac_or_empty(bf: Array) -> PackedInt64Array:
		if bf.is_empty():
			return PackedInt64Array()
		var prev_err: String = Int128Math.last_error
		Int128Math.clear_error()
		var n: int = BigInt.to_int(bf[0])
		if Int128Math.last_error != "":
			Int128Math.last_error = prev_err
			return PackedInt64Array()
		var d: int = BigInt.to_int(bf[1])
		if Int128Math.last_error != "" or d <= 0:
			Int128Math.last_error = prev_err
			return PackedInt64Array()
		var res: PackedInt64Array = IntFrac.make(n, d)
		if Int128Math.last_error != "":
			Int128Math.last_error = prev_err
			return PackedInt64Array()
		Int128Math.last_error = prev_err
		return res

	static func make_buy_order_entry(remaining_qty_raw: int, effective_unit_price: Variant) -> Dictionary:
		if remaining_qty_raw <= 0:
			return err(ERR_VALUE)
		var px_bf: Array = parse_big_frac(effective_unit_price)
		if px_bf.is_empty():
			return err(Int128Math.take_error())
		if BigFrac.sign_of(px_bf) <= 0:
			return err(ERR_VALUE)
		return {
			"ok": true,
			"entry": {
				"remaining_qty_raw": remaining_qty_raw,
				"effective_unit_price": px_bf,
			},
		}

	static func eval_continuous_price_at_stock_big(
			price_model: Object,
			good_id: String,
			stock_bf: Array,
			daily_bf: Array,
			is_specialty: bool) -> Array:
		if BigFrac.sign_of(daily_bf) <= 0:
			if price_model.has_method("floor_price_big"):
				return price_model.call("floor_price_big", good_id, is_specialty)
			var zero_if: PackedInt64Array = IntFrac.zero()
			return BigFrac.from_int_frac(price_model.call("price_at", good_id, 0, zero_if, is_specialty))
		var days_bf: Array = BigFrac.div(stock_bf, daily_bf)
		if price_model.has_method("eval_price_and_band_at_days_big"):
			var res: Array = price_model.call("eval_price_and_band_at_days_big", good_id, days_bf, is_specialty)
			if res.is_empty():
				return []
			return res[0]
		Int128Math._fail(ERR_TYPE)
		return []

	static func trade_value_big_safe(
			price_model: Object,
			good_id: String,
			stock_before_raw: int,
			stock_after_raw: int,
			daily_bf: Array,
			daily_if: PackedInt64Array,
			qty_scale: int,
			is_specialty: bool) -> Array:
		if stock_before_raw == stock_after_raw:
			return BigFrac.zero()
		if not daily_if.is_empty() and price_model.has_method("trade_value_big"):
			Int128Math.clear_error()
			var tv: Array = price_model.call("trade_value_big", good_id, stock_before_raw, stock_after_raw, daily_if, is_specialty)
			if Int128Math.last_error == "" and not tv.is_empty():
				return BigFrac.make(tv[0], tv[1])
			Int128Math.clear_error()

		var q_low_raw: int = mini(stock_before_raw, stock_after_raw)
		var q_high_raw: int = maxi(stock_before_raw, stock_after_raw)
		var span_bf: Array = BigFrac.make_ints(q_high_raw - q_low_raw, qty_scale)
		if BigFrac.sign_of(daily_bf) <= 0:
			var floor_bf: Array = price_model.call("floor_price_big", good_id, is_specialty)
			return BigFrac.mul(floor_bf, span_bf)

		var knots: Array = price_model.call("clamped_days_knots_big", good_id, is_specialty)
		if knots.is_empty():
			return []
		var q_lo_bf: Array = BigFrac.make_ints(q_low_raw, qty_scale)
		var q_hi_bf: Array = BigFrac.make_ints(q_high_raw, qty_scale)
		var d_lo: Array = BigFrac.div(q_lo_bf, daily_bf)
		var d_hi: Array = BigFrac.div(q_hi_bf, daily_bf)
		var half_bf: Array = BigFrac.make_ints(HALF_NUM, HALF_DEN)
		var area_days: Array = BigFrac.zero()
		var n_knots: int = knots.size()
		for idx in range(n_knots - 1):
			var xa: Array = knots[idx][0]
			var ya: Array = knots[idx][1]
			var xb: Array = knots[idx + 1][0]
			var yb: Array = knots[idx + 1][1]
			if BigFrac.cmp(xb, d_lo) <= 0:
				continue
			if BigFrac.cmp(xa, d_hi) >= 0:
				break
			var l_d: Array = xa if BigFrac.cmp(d_lo, xa) <= 0 else d_lo
			var r_d: Array = xb if BigFrac.cmp(d_hi, xb) >= 0 else d_hi
			var w_d: Array = BigFrac.sub(r_d, l_d)
			if BigFrac.sign_of(w_d) <= 0:
				continue
			var p_l: Array = ya
			var p_r: Array = yb
			if BigFrac.cmp(xb, xa) > 0:
				var seg_dx: Array = BigFrac.sub(xb, xa)
				var seg_dy: Array = BigFrac.sub(yb, ya)
				if BigFrac.cmp(l_d, xa) > 0:
					p_l = BigFrac.add(ya, BigFrac.mul(seg_dy, BigFrac.div(BigFrac.sub(l_d, xa), seg_dx)))
				if BigFrac.cmp(r_d, xb) < 0:
					p_r = BigFrac.add(ya, BigFrac.mul(seg_dy, BigFrac.div(BigFrac.sub(r_d, xa), seg_dx)))
			var trap: Array = BigFrac.mul(BigFrac.mul(BigFrac.add(p_l, p_r), half_bf), w_d)
			area_days = BigFrac.add(area_days, trap)
		var last_pt: Array = knots[n_knots - 1]
		var last_x: Array = last_pt[0]
		var floor_p: Array = last_pt[1]
		if BigFrac.cmp(d_hi, last_x) > 0:
			var tail_l: Array = last_x if BigFrac.cmp(d_lo, last_x) <= 0 else d_lo
			var tail_w: Array = BigFrac.sub(d_hi, tail_l)
			if BigFrac.sign_of(tail_w) > 0:
				area_days = BigFrac.add(area_days, BigFrac.mul(floor_p, tail_w))
		return BigFrac.mul(area_days, daily_bf)

	static func trade_value_money_raw_safe(
			price_model: Object,
			good_id: String,
			stock_before_raw: int,
			stock_after_raw: int,
			daily_bf: Array,
			daily_if: PackedInt64Array,
			qty_scale: int,
			is_specialty: bool,
			money_scale: int,
			rounding: int) -> int:
		if stock_before_raw == stock_after_raw:
			return 0
		if not daily_if.is_empty() and price_model.has_method("trade_value_money_raw"):
			Int128Math.clear_error()
			var tv_m: int = int(price_model.call(
				"trade_value_money_raw", good_id, stock_before_raw, stock_after_raw, daily_if, is_specialty, money_scale, rounding))
			if Int128Math.last_error == "" and tv_m >= 0:
				return tv_m
			Int128Math.clear_error()
		var raw_area: Array = trade_value_big_safe(
			price_model, good_id, stock_before_raw, stock_after_raw, daily_bf, daily_if, qty_scale, is_specialty)
		if raw_area.is_empty():
			return -1
		return Pricing.big_frac_to_money_raw(raw_area, money_scale, rounding)

	static func eval_int_knots(knots_s: Array, daily_sub: int, stock_raw: int) -> int:
		if knots_s.is_empty():
			return 0
		var last_idx: int = knots_s.size() - 1
		if daily_sub <= 0:
			return int(knots_s[last_idx][1])
		var scale_mul: int = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
		var days_s: int
		if stock_raw >= 0 and stock_raw <= Int128Math.SAFE_SQ_FACTOR_LIMIT:
			days_s = (stock_raw * scale_mul) / daily_sub
		else:
			days_s = Int128Math.mul_div_floor(stock_raw, scale_mul, daily_sub)
		if days_s <= int(knots_s[0][0]):
			return int(knots_s[0][1])
		if days_s >= int(knots_s[last_idx][0]):
			return int(knots_s[last_idx][1])
		for idx in range(last_idx):
			var k1: Array = knots_s[idx + 1]
			var x1: int = int(k1[0])
			if days_s <= x1:
				var k0: Array = knots_s[idx]
				var x0: int = int(k0[0])
				var y0: int = int(k0[1])
				if x1 <= x0:
					return y0
				var dy: int = int(k1[1]) - y0
				var dx_p: int = days_s - x0
				var span: int = x1 - x0
				if absi(dy) <= Int128Math.SAFE_SQ_FACTOR_LIMIT and dx_p <= Int128Math.SAFE_SQ_FACTOR_LIMIT:
					var prod: int = dy * dx_p
					if prod >= 0:
						return y0 + prod / span
					var neg_prod: int = -prod
					var q: int = neg_prod / span
					return y0 - (q + 1 if (neg_prod % span) != 0 else q)
				return y0 + Int128Math.mul_div_floor(dy, dx_p, span)
		return int(knots_s[last_idx][1])

	static func five_band_market_sell_pieces_big(
			price_model: Object,
			good_id: String,
			base_stock_bf: Array,
			daily_bf: Array,
			is_specialty: bool) -> Array:
		var knots: Array = price_model.call("clamped_days_knots_big", good_id, is_specialty)
		if knots.is_empty():
			return []
		var floor_px: Array = knots[knots.size() - 1][1]
		if BigFrac.sign_of(daily_bf) == 0:
			return [[null, floor_px, floor_px]]
		var d_start: Array = BigFrac.div(base_stock_bf, daily_bf)
		var pieces: Array = []
		for idx in range(knots.size() - 1):
			var xa: Array = knots[idx][0]
			var ya: Array = knots[idx][1]
			var xb: Array = knots[idx + 1][0]
			var yb: Array = knots[idx + 1][1]
			if BigFrac.cmp(xb, d_start) <= 0:
				continue
			var left_d: Array = xa if BigFrac.cmp(d_start, xa) <= 0 else d_start
			var left_p: Array = ya
			if BigFrac.cmp(left_d, xa) != 0 and BigFrac.cmp(xb, xa) != 0:
				left_p = BigFrac.add(ya, BigFrac.div(BigFrac.mul(BigFrac.sub(yb, ya), BigFrac.sub(left_d, xa)), BigFrac.sub(xb, xa)))
			var dx: Array = BigFrac.mul(BigFrac.sub(xb, left_d), daily_bf)
			if BigFrac.sign_of(dx) > 0:
				pieces.append([dx, left_p, yb])
		pieces.append([null, floor_px, floor_px])
		return pieces

	static func merge_buy_orders_with_market_big(
			price_model: Object,
			good_id: String,
			base_stock_bf: Array,
			daily_bf: Array,
			is_specialty: bool,
			orders: Array,
			max_total_q_bf: Array,
			qty_scale: int) -> Dictionary:
		var zero_bf: Array = BigFrac.zero()
		if BigFrac.sign_of(max_total_q_bf) <= 0:
			return {"segments": [], "ord_consumed": zero_bf, "mkt_added": zero_bf}
		var mkt_pieces: Array = five_band_market_sell_pieces_big(
			price_model, good_id, base_stock_bf, daily_bf, is_specialty)
		var sorted_orders: Array = orders.duplicate()
		sorted_orders.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return BigFrac.cmp(a["effective_unit_price"], b["effective_unit_price"]) > 0)

		var segments: Array = []
		var q_cur: Array = zero_bf
		var ord_consumed: Array = zero_bf
		var mkt_added: Array = zero_bf
		var ord_idx: int = 0
		var mkt_idx: int = 0
		var rem_dx: Variant = mkt_pieces[0][0]
		var mkt_p0: Array = mkt_pieces[0][1]
		var mkt_p1: Array = mkt_pieces[0][2]
		var neg_one_bf: Array = BigFrac.from_int(-1)

		while BigFrac.cmp(q_cur, max_total_q_bf) < 0:
			var need: Array = BigFrac.sub(max_total_q_bf, q_cur)
			var has_ord: bool = ord_idx < sorted_orders.size()
			var ord_px: Array = sorted_orders[ord_idx]["effective_unit_price"] if has_ord else neg_one_bf
			if has_ord and BigFrac.cmp(ord_px, mkt_p0) >= 0:
				var ord_rem: Array = BigFrac.make_ints(int(sorted_orders[ord_idx]["remaining_qty_raw"]), qty_scale)
				var take_q: Array = ord_rem if BigFrac.cmp(ord_rem, need) <= 0 else need
				if BigFrac.sign_of(take_q) > 0:
					var q_nxt: Array = BigFrac.add(q_cur, take_q)
					segments.append([q_cur, q_nxt, ord_px, ord_px])
					q_cur = q_nxt
					ord_consumed = BigFrac.add(ord_consumed, take_q)
				ord_idx += 1
				continue

			if rem_dx == null:
				segments.append([q_cur, max_total_q_bf, mkt_p0, mkt_p0])
				mkt_added = BigFrac.add(mkt_added, need)
				q_cur = max_total_q_bf
				break

			var rem_dx_bf: Array = rem_dx
			if has_ord and BigFrac.cmp(mkt_p1, ord_px) < 0 and BigFrac.cmp(ord_px, mkt_p0) < 0:
				var split_dx: Array = BigFrac.div(
					BigFrac.mul(rem_dx_bf, BigFrac.sub(mkt_p0, ord_px)),
					BigFrac.sub(mkt_p0, mkt_p1))
				var take_q2: Array = split_dx if BigFrac.cmp(split_dx, need) <= 0 else need
				if BigFrac.sign_of(take_q2) > 0:
					var end_p: Array = ord_px if BigFrac.eq(take_q2, split_dx) else BigFrac.sub(
						mkt_p0, BigFrac.mul(BigFrac.sub(mkt_p0, mkt_p1), BigFrac.div(take_q2, rem_dx_bf)))
					var q_nxt2: Array = BigFrac.add(q_cur, take_q2)
					segments.append([q_cur, q_nxt2, mkt_p0, end_p])
					q_cur = q_nxt2
					mkt_added = BigFrac.add(mkt_added, take_q2)
					rem_dx_bf = BigFrac.sub(rem_dx_bf, take_q2)
					rem_dx = rem_dx_bf
					mkt_p0 = end_p
				if BigFrac.sign_of(rem_dx_bf) <= 0:
					mkt_idx += 1
					rem_dx = mkt_pieces[mkt_idx][0]
					mkt_p0 = mkt_pieces[mkt_idx][1]
					mkt_p1 = mkt_pieces[mkt_idx][2]
			else:
				var take_q3: Array = rem_dx_bf if BigFrac.cmp(rem_dx_bf, need) <= 0 else need
				if BigFrac.sign_of(take_q3) > 0:
					var end_p3: Array = mkt_p1 if BigFrac.eq(take_q3, rem_dx_bf) else BigFrac.sub(
						mkt_p0, BigFrac.mul(BigFrac.sub(mkt_p0, mkt_p1), BigFrac.div(take_q3, rem_dx_bf)))
					var q_nxt3: Array = BigFrac.add(q_cur, take_q3)
					segments.append([q_cur, q_nxt3, mkt_p0, end_p3])
					q_cur = q_nxt3
					mkt_added = BigFrac.add(mkt_added, take_q3)
					rem_dx_bf = BigFrac.sub(rem_dx_bf, take_q3)
					rem_dx = rem_dx_bf
					if BigFrac.sign_of(rem_dx_bf) <= 0:
						mkt_idx += 1
						rem_dx = mkt_pieces[mkt_idx][0]
						mkt_p0 = mkt_pieces[mkt_idx][1]
						mkt_p1 = mkt_pieces[mkt_idx][2]
					else:
						mkt_p0 = end_p3
				else:
					mkt_idx += 1
					rem_dx = mkt_pieces[mkt_idx][0]
					mkt_p0 = mkt_pieces[mkt_idx][1]
					mkt_p1 = mkt_pieces[mkt_idx][2]

		return {
			"segments": segments,
			"ord_consumed": ord_consumed,
			"mkt_added": mkt_added,
		}


# ---------------------------------------------------------------- CityMarketIntel

## 單一城市市場情報快照（含精確 BigFrac 快取、純 int64 快篩快取、自售扣除與 Advisor 轉換）。
class CityMarketIntel:
	var city_id: String = ""
	var qty_scale: int = 0
	var money_scale: int = 0
	var trade_tax_rate: Array = []
	var price_model: Object = null
	var daily_consumption: Dictionary = {}
	var daily_consumption_if: Dictionary = {}
	var specialty_goods: Dictionary = {}
	var stocks_by_good: Dictionary = {}
	var observed_tick: int = 0
	var buy_orders_by_good: Dictionary = {}
	var true_daily_consumption: Variant = null
	var local_daily_production: Variant = null
	var total_population: Variant = null
	var active_workshop_counts_by_good: Variant = null
	var total_beds: Variant = null
	var class_satisfactions_int: Variant = null
	var is_unknown_fallback: bool = false

	var k_buy: Array = []
	var k_sell: Array = []
	var is_five_band: bool = false
	var _tradable_goods_cache: PackedStringArray = PackedStringArray()
	var _tradable_goods_set: Dictionary = {}
	var _spot_price_cache: Dictionary = {}

	var _k_buy_scaled: int = -1
	var _k_sell_scaled: int = -1
	var _tax_num_i: int = -1
	var _tax_den_i: int = 0
	var _knots_int_cache: Dictionary = {}
	var _daily_sub_cache: Dictionary = {}
	var _drawdown_sub_cache: Dictionary = {}
	var _spot_int_cache: Dictionary = {}
	var _buy_orders_int_cache: Dictionary = {}
	static var _next_snap_uid: int = 1
	var _snap_uid: int = 0
	var _bms_px_raw_cache: Dictionary = {}
	var _repo_x_items_ready: bool = false
	var _repo_x_items_cache: Array = []
	var _repo_y_top_no_proj_ready: bool = false
	var _repo_y_top_no_proj_cache: Dictionary = {}

	func snap_uid() -> int:
		if _snap_uid == 0:
			_snap_uid = _next_snap_uid
			_next_snap_uid += 1
		return _snap_uid

	static func from_derived(
			base: CityMarketIntel,
			new_stocks: Dictionary,
			new_orders: Dictionary,
			p_is_unknown_fallback: bool,
			stocks_same_keys: bool = true,
			orders_same_ref: bool = false) -> CityMarketIntel:
		var inst: CityMarketIntel = CityMarketIntel.new()
		inst.city_id = base.city_id
		inst.qty_scale = base.qty_scale
		inst.money_scale = base.money_scale
		inst.trade_tax_rate = base.trade_tax_rate
		inst.price_model = base.price_model
		inst.daily_consumption = base.daily_consumption
		inst.daily_consumption_if = base.daily_consumption_if
		inst.specialty_goods = base.specialty_goods
		inst.stocks_by_good = new_stocks
		inst.observed_tick = base.observed_tick
		inst.buy_orders_by_good = new_orders
		inst.true_daily_consumption = base.true_daily_consumption
		inst.local_daily_production = base.local_daily_production
		inst.total_population = base.total_population
		inst.active_workshop_counts_by_good = base.active_workshop_counts_by_good
		inst.is_unknown_fallback = p_is_unknown_fallback
		inst.k_buy = base.k_buy
		inst.k_sell = base.k_sell
		inst.is_five_band = base.is_five_band
		inst._k_buy_scaled = base._k_buy_scaled
		inst._k_sell_scaled = base._k_sell_scaled
		inst._tax_num_i = base._tax_num_i
		inst._tax_den_i = base._tax_den_i
		inst._knots_int_cache = base._knots_int_cache
		inst._daily_sub_cache = base._daily_sub_cache
		inst._drawdown_sub_cache = base._drawdown_sub_cache
		if orders_same_ref:
			inst._buy_orders_int_cache = base._buy_orders_int_cache
		if not base._spot_price_cache.is_empty():
			for sk in base._spot_price_cache:
				if int(new_stocks.get(sk, 0)) == int(base.stocks_by_good.get(sk, 0)):
					inst._spot_price_cache[sk] = base._spot_price_cache[sk]
		if not base._spot_int_cache.is_empty():
			for sk_i in base._spot_int_cache:
				if int(new_stocks.get(sk_i, 0)) == int(base.stocks_by_good.get(sk_i, 0)):
					inst._spot_int_cache[sk_i] = base._spot_int_cache[sk_i]

		var same_orders: bool = orders_same_ref or (new_orders.size() == base.buy_orders_by_good.size())
		if not orders_same_ref and same_orders:
			for ok in new_orders:
				if not base.buy_orders_by_good.has(ok):
					same_orders = false
					break
		var all_in_tradable: bool = false
		if not same_orders and base.buy_orders_by_good.is_empty():
			all_in_tradable = true
			for ok in new_orders:
				if not base._tradable_goods_set.has(ok):
					all_in_tradable = false
					break
		if stocks_same_keys and (same_orders or all_in_tradable):
			inst._tradable_goods_cache = base._tradable_goods_cache
			inst._tradable_goods_set = base._tradable_goods_set
		else:
			var tset: Dictionary = {}
			for g in new_stocks:
				tset[g] = true
			for g in base.daily_consumption:
				tset[g] = true
			for g in new_orders:
				tset[g] = true
			var tlist: Array = tset.keys()
			tlist.sort()
			inst._tradable_goods_cache = PackedStringArray(tlist)
			inst._tradable_goods_set = tset
		return inst

	func stock_of(good_id: String) -> int:
		return int(stocks_by_good.get(good_id, 0))

	func consumption_of(good_id: String) -> Array:
		if daily_consumption.has(good_id):
			return daily_consumption[good_id]
		return BigFrac.zero()

	func consumption_if_of(good_id: String) -> PackedInt64Array:
		if daily_consumption_if.has(good_id):
			return daily_consumption_if[good_id]
		return IntFrac.zero()

	func true_consumption_of(good_id: String) -> Array:
		if true_daily_consumption != null:
			var td: Dictionary = true_daily_consumption
			if td.has(good_id):
				return td[good_id]
			return BigFrac.zero()
		return consumption_of(good_id)

	func local_production_of(good_id: String) -> Array:
		if local_daily_production != null:
			var lp: Dictionary = local_daily_production
			if lp.has(good_id):
				return lp[good_id]
		return BigFrac.zero()

	func active_workshop_count_of(good_id: String) -> int:
		if active_workshop_counts_by_good != null:
			var ws: Dictionary = active_workshop_counts_by_good
			if ws.has(good_id):
				return int(ws[good_id])
		return 0

	func net_daily_drawdown_of(good_id: String) -> Array:
		var net: Array = BigFrac.sub(true_consumption_of(good_id), local_production_of(good_id))
		if BigFrac.sign_of(net) > 0:
			return net
		return BigFrac.zero()

	func is_specialty(good_id: String) -> bool:
		return specialty_goods.has(good_id)

	func buy_orders_of(good_id: String) -> Array:
		if buy_orders_by_good.has(good_id):
			return buy_orders_by_good[good_id]
		return []

	func list_tradable_goods() -> PackedStringArray:
		return _tradable_goods_cache

	func current_price_big(good_id: String, stock_override_raw: int = -1) -> Array:
		if stock_override_raw < 0:
			if _spot_price_cache.has(good_id):
				return _spot_price_cache[good_id]
			var s_raw: int = stock_of(good_id)
			var px: Array = _eval_price_raw(good_id, s_raw)
			if not px.is_empty():
				_spot_price_cache[good_id] = px
			return px
		return _eval_price_raw(good_id, stock_override_raw)

	func _eval_price_raw(good_id: String, s_raw: int) -> Array:
		var spec: bool = is_specialty(good_id)
		if daily_consumption_if.has(good_id) or not daily_consumption.has(good_id):
			var c_if: PackedInt64Array = consumption_if_of(good_id)
			if price_model.has_method("price_at_big"):
				Int128Math.clear_error()
				var p: Array = price_model.call("price_at_big", good_id, s_raw, c_if, spec)
				if Int128Math.last_error == "" and not p.is_empty():
					return BigFrac.make(p[0], p[1])
				Int128Math.clear_error()
		var stk_bf: Array = BigFrac.make_ints(s_raw, qty_scale)
		return _Core.eval_continuous_price_at_stock_big(
			price_model, good_id, stk_bf, consumption_of(good_id), spec)

	func with_consumed_self_sale(sold_by_good_raw: Dictionary) -> CityMarketIntel:
		if sold_by_good_raw.is_empty():
			return self
		var new_stocks: Dictionary = stocks_by_good.duplicate()
		var new_orders: Dictionary = buy_orders_by_good.duplicate()
		var changed: bool = false
		var stocks_same_keys: bool = true
		for gid_v in sold_by_good_raw:
			var gid: String = String(gid_v)
			var q_raw: int = int(sold_by_good_raw[gid_v])
			if q_raw <= 0:
				continue
			changed = true
			var base_s_raw: int = int(new_stocks.get(gid, 0))
			var orders: Array = new_orders.get(gid, [])
			if orders.is_empty():
				if not new_stocks.has(gid):
					stocks_same_keys = false
				new_stocks[gid] = base_s_raw + q_raw
				continue
			if is_five_band:
				var merge_res: Dictionary = _Core.merge_buy_orders_with_market_big(
					price_model,
					gid,
					BigFrac.make_ints(base_s_raw, qty_scale),
					consumption_of(gid),
					is_specialty(gid),
					orders,
					BigFrac.make_ints(q_raw, qty_scale),
					qty_scale)
				var ord_cons: Array = merge_res["ord_consumed"]
				var ord_cons_raw: int = 0
				if BigFrac.sign_of(ord_cons) > 0:
					ord_cons_raw = mini(q_raw, BigFrac.floor_int(BigFrac.mul(ord_cons, BigFrac.from_int(qty_scale))))
				var mkt_add_raw: int = q_raw - ord_cons_raw
				if mkt_add_raw > 0:
					if not new_stocks.has(gid):
						stocks_same_keys = false
					new_stocks[gid] = base_s_raw + mkt_add_raw
				var rem_consume: int = ord_cons_raw
				var updated_list: Array = []
				for entry in orders:
					var rq: int = int(entry["remaining_qty_raw"])
					if rem_consume <= 0:
						updated_list.append(entry)
					elif rq <= rem_consume:
						rem_consume -= rq
					else:
						updated_list.append({
							"remaining_qty_raw": rq - rem_consume,
							"effective_unit_price": entry["effective_unit_price"],
						})
						rem_consume = 0
				if updated_list.is_empty():
					new_orders.erase(gid)
				else:
					new_orders[gid] = updated_list
			else:
				if not new_stocks.has(gid):
					stocks_same_keys = false
				new_stocks[gid] = base_s_raw + q_raw
		if not changed:
			return self
		return CityMarketIntel.from_derived(
			self, new_stocks, new_orders, is_unknown_fallback, stocks_same_keys)

	func quote_buy_total(good_id: String, qty_raw: int) -> Dictionary:
		if qty_raw < 0:
			return _Core.err(ERR_VALUE)
		if qty_raw == 0:
			return {"ok": true, "trade_amount_raw": 0, "tax_amount_raw": 0, "total_cost_raw": 0}
		var stock_before: int = stock_of(good_id)
		if qty_raw > stock_before:
			return _Core.err(ERR_INSUFFICIENT_STOCK)
		var stock_after: int = stock_before - qty_raw
		var trade_amt: int = _Core.trade_value_money_raw_safe(
			price_model,
			good_id,
			stock_before,
			stock_after,
			consumption_of(good_id),
			consumption_if_of(good_id),
			qty_scale,
			is_specialty(good_id),
			money_scale,
			FixedPoint.MoneyRounding.CITY_RECEIVES)
		if trade_amt < 0:
			return _Core.err(Int128Math.take_error())
		var tax_amt: int
		if _tax_den_i > 0:
			tax_amt = Int128Math.mul_div_ceil(trade_amt, _tax_num_i, _tax_den_i)
		else:
			tax_amt = BigFrac.ceil_int(BigFrac.mul(BigFrac.from_int(trade_amt), trade_tax_rate))
		return {
			"ok": true,
			"trade_amount_raw": trade_amt,
			"tax_amount_raw": tax_amt,
			"total_cost_raw": trade_amt + tax_amt,
		}

	func quote_sell_net(good_id: String, qty_raw: int, stock_offset_raw: int = 0) -> Dictionary:
		if qty_raw < 0 or stock_offset_raw < 0:
			return _Core.err(ERR_VALUE)
		if qty_raw == 0:
			return {"ok": true, "trade_amount_raw": 0, "tax_amount_raw": 0, "net_proceeds_raw": 0}
		var base_stock: int = stock_of(good_id) + stock_offset_raw
		var orders: Array = buy_orders_of(good_id)
		var daily_bf: Array = consumption_of(good_id)
		var daily_if: PackedInt64Array = consumption_if_of(good_id)
		var spec: bool = is_specialty(good_id)
		var trade_amt: int = -1

		if orders.is_empty():
			trade_amt = _Core.trade_value_money_raw_safe(
				price_model, good_id, base_stock, base_stock + qty_raw, daily_bf, daily_if, qty_scale, spec,
				money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
			if trade_amt < 0:
				return _Core.err(Int128Math.take_error())
		else:
			var raw_area: Array = BigFrac.zero()
			if is_five_band:
				var merge_res: Dictionary = _Core.merge_buy_orders_with_market_big(
					price_model,
					good_id,
					BigFrac.make_ints(base_stock, qty_scale),
					daily_bf,
					spec,
					orders,
					BigFrac.make_ints(qty_raw, qty_scale),
					qty_scale)
				var half_bf: Array = BigFrac.make_ints(HALF_NUM, HALF_DEN)
				for seg in merge_res["segments"]:
					var q0: Array = seg[0]
					var q1: Array = seg[1]
					var p0: Array = seg[2]
					var p1: Array = seg[3]
					var seg_area: Array = BigFrac.mul(
						BigFrac.mul(BigFrac.add(p0, p1), half_bf),
						BigFrac.sub(q1, q0))
					raw_area = BigFrac.add(raw_area, seg_area)
			else:
				var rem_raw: int = qty_raw
				var cur_mkt_raw: int = base_stock
				for ord_entry in orders:
					if rem_raw <= 0:
						break
					var cur_px: Array = _eval_price_raw(good_id, cur_mkt_raw)
					if BigFrac.cmp(ord_entry["effective_unit_price"], cur_px) >= 0:
						var take_raw: int = mini(rem_raw, int(ord_entry["remaining_qty_raw"]))
						raw_area = BigFrac.add(raw_area, BigFrac.mul(
							BigFrac.make_ints(take_raw, qty_scale), ord_entry["effective_unit_price"]))
						rem_raw -= take_raw
				if rem_raw > 0:
					var tail_area: Array = _Core.trade_value_big_safe(
						price_model, good_id, cur_mkt_raw, cur_mkt_raw + rem_raw, daily_bf, daily_if, qty_scale, spec)
					raw_area = BigFrac.add(raw_area, tail_area)

			if raw_area.is_empty():
				return _Core.err(Int128Math.take_error())
			trade_amt = Pricing.big_frac_to_money_raw(
				raw_area, money_scale, FixedPoint.MoneyRounding.CITY_PAYS)

		var tax_amt: int
		if _tax_den_i > 0:
			tax_amt = Int128Math.mul_div_ceil(trade_amt, _tax_num_i, _tax_den_i)
		else:
			tax_amt = BigFrac.ceil_int(BigFrac.mul(BigFrac.from_int(trade_amt), trade_tax_rate))
		return {
			"ok": true,
			"trade_amount_raw": trade_amt,
			"tax_amount_raw": tax_amt,
			"net_proceeds_raw": trade_amt - tax_amt,
		}

	var _advisor_snap_cache: Dictionary = {}

	## 無損輸出給 M3B TraderAdvisor 使用的標準 PortIntelSnapshot 字典。
	func to_advisor_port_snapshot() -> Dictionary:
		if not _advisor_snap_cache.is_empty():
			return _advisor_snap_cache
		var bo_out: Dictionary = {}
		for gid in buy_orders_by_good:
			var arr: Array = []
			for entry in buy_orders_by_good[gid]:
				arr.append({
					"remaining_qty_raw": int(entry["remaining_qty_raw"]),
					"effective_unit_price": entry["effective_unit_price"],
				})
			if not arr.is_empty():
				bo_out[gid] = arr
		var built_snap: Dictionary = TraderAdvisor.make_port_intel_snapshot({
			"city_id": city_id,
			"qty_scale": qty_scale,
			"money_scale": money_scale,
			"observed_tick": observed_tick,
			"trade_tax_rate": trade_tax_rate,
			"price_model": price_model,
			"daily_consumption": daily_consumption,
			"specialty_goods": specialty_goods,
			"stocks_by_good": stocks_by_good,
			"buy_orders_by_good": bo_out,
			"true_daily_consumption": true_daily_consumption,
			"local_daily_production": local_daily_production,
		})
		if bool(built_snap.get("ok", false)):
			_advisor_snap_cache = built_snap
		return built_snap

	# ---- 純 int64 快篩懶載入快取（零 float）

	func k_buy_scaled() -> int:
		if _k_buy_scaled < 0:
			_k_buy_scaled = BigFrac.floor_int(BigFrac.mul(k_buy, BigFrac.from_int(SCREEN_PRICE_SCALE)))
		return _k_buy_scaled

	func k_sell_scaled() -> int:
		if _k_sell_scaled < 0:
			_k_sell_scaled = BigFrac.floor_int(BigFrac.mul(k_sell, BigFrac.from_int(SCREEN_PRICE_SCALE)))
		return _k_sell_scaled

	func knots_int_of(good_id: String) -> Array:
		if _knots_int_cache.has(good_id):
			return _knots_int_cache[good_id]
		if not is_five_band:
			return []
		if price_model.has_method("clamped_days_knots_int"):
			var cached_i: Array = price_model.call(
				"clamped_days_knots_int", good_id, is_specialty(good_id), SCREEN_DAYS_SCALE, SCREEN_PRICE_SCALE)
			_knots_int_cache[good_id] = cached_i
			return cached_i
		var raw_knots: Array = price_model.call("clamped_days_knots_big", good_id, is_specialty(good_id))
		var days_scale_bf: Array = BigFrac.from_int(SCREEN_DAYS_SCALE)
		var px_scale_bf: Array = BigFrac.from_int(SCREEN_PRICE_SCALE)
		var out: Array = []
		for pt in raw_knots:
			var ds: int = BigFrac.floor_int(BigFrac.mul(pt[0], days_scale_bf))
			var ps: int = BigFrac.floor_int(BigFrac.mul(pt[1], px_scale_bf))
			out.append([ds, ps])
		_knots_int_cache[good_id] = out
		return out

	func daily_sub_of(good_id: String) -> int:
		if _daily_sub_cache.has(good_id):
			return int(_daily_sub_cache[good_id])
		var scale_bf: Array = BigFrac.from_int(qty_scale * SCREEN_RATE_EXTRA)
		var v: int = BigFrac.floor_int(BigFrac.mul(consumption_of(good_id), scale_bf))
		_daily_sub_cache[good_id] = v
		return v

	func drawdown_sub_of(good_id: String) -> int:
		if _drawdown_sub_cache.has(good_id):
			return int(_drawdown_sub_cache[good_id])
		var scale_bf: Array = BigFrac.from_int(qty_scale * SCREEN_RATE_EXTRA)
		var v: int = BigFrac.floor_int(BigFrac.mul(net_daily_drawdown_of(good_id), scale_bf))
		_drawdown_sub_cache[good_id] = v
		return v

	func spot_price_scaled(good_id: String) -> int:
		if _spot_int_cache.has(good_id):
			return int(_spot_int_cache[good_id])
		var val: int
		if is_five_band:
			var knots_s: Array = knots_int_of(good_id)
			var daily_s: int = daily_sub_of(good_id)
			val = _Core.eval_int_knots(knots_s, daily_s, stock_of(good_id))
		else:
			var px_bf: Array = current_price_big(good_id)
			val = BigFrac.floor_int(BigFrac.mul(px_bf, BigFrac.from_int(SCREEN_PRICE_SCALE)))
		_spot_int_cache[good_id] = val
		return val

	func buy_orders_scaled_of(good_id: String) -> Array:
		if _buy_orders_int_cache.has(good_id):
			return _buy_orders_int_cache[good_id]
		var orders: Array = buy_orders_of(good_id)
		var out: Array = []
		if not orders.is_empty():
			var px_scale_bf: Array = BigFrac.from_int(SCREEN_PRICE_SCALE)
			for o in orders:
				var ps: int = BigFrac.floor_int(BigFrac.mul(o["effective_unit_price"], px_scale_bf))
				out.append([int(o["remaining_qty_raw"]), ps])
		_buy_orders_int_cache[good_id] = out
		return out

	static func _pack_bf(bf: Array) -> Array:
		var rbf: Array = BigFrac.make(bf[0] as PackedInt64Array, bf[1] as PackedInt64Array)
		var n: PackedInt64Array = rbf[0]
		var d: PackedInt64Array = rbf[1]
		var nv: Variant
		if n.size() == 2 and int(n[1]) <= Int128Math.INT64_MAX:
			nv = int(n[0]) * int(n[1])
		else:
			nv = n.duplicate()
		var dv: Variant
		if d.size() == 2 and int(d[1]) <= Int128Math.INT64_MAX:
			dv = int(d[0]) * int(d[1])
		else:
			dv = d.duplicate()
		return [nv, dv]

	static func _unpack_bf(raw: Variant) -> Array:
		var arr: Array = raw as Array
		var nv: Variant = arr[0]
		var dv: Variant = arr[1]
		var nb: PackedInt64Array = BigInt.from_int(int(nv)) if typeof(nv) == TYPE_INT else (nv as PackedInt64Array)
		var db: PackedInt64Array = BigInt.from_int(int(dv)) if typeof(dv) == TYPE_INT else (dv as PackedInt64Array)
		return BigFrac.make(nb, db)

	static func _pack_bf_map(src: Dictionary) -> Dictionary:
		var out: Dictionary = {}
		for k in src:
			out[k] = _pack_bf(src[k] as Array)
		return out

	static func _unpack_bf_map(src: Dictionary) -> Dictionary:
		var out: Dictionary = {}
		for k in src:
			out[k] = _unpack_bf(src[k])
		return out

	func export_save_state() -> Dictionary:
		var out: Dictionary = {
			"city_id": city_id,
			"qty_scale": qty_scale,
			"money_scale": money_scale,
			"trade_tax_rate": _pack_bf(trade_tax_rate),
			"daily_consumption": _pack_bf_map(daily_consumption),
			"specialty_goods": specialty_goods.duplicate(true),
			"stocks_by_good": stocks_by_good.duplicate(true),
			"observed_tick": observed_tick,
			"is_five_band": is_five_band,
		}
		if not buy_orders_by_good.is_empty():
			var bo_out: Dictionary = {}
			for gid_b in buy_orders_by_good:
				var list_b: Array = buy_orders_by_good[gid_b]
				if list_b.is_empty():
					continue
				var packed_b: Array = []
				for eb in list_b:
					var ed: Dictionary = (eb as Dictionary).duplicate(true)
					if ed.has("effective_unit_price") and ed["effective_unit_price"] is Array:
						ed["effective_unit_price"] = _pack_bf(ed["effective_unit_price"] as Array)
					packed_b.append(ed)
				bo_out[gid_b] = packed_b
			if not bo_out.is_empty():
				out["buy_orders_by_good"] = bo_out
		if true_daily_consumption != null:
			var tdc_d: Dictionary = true_daily_consumption as Dictionary
			if tdc_d != daily_consumption:
				out["true_daily_consumption"] = _pack_bf_map(tdc_d)
		if local_daily_production != null and not (local_daily_production as Dictionary).is_empty():
			out["local_daily_production"] = _pack_bf_map(local_daily_production as Dictionary)
		if total_population != null:
			out["total_population"] = total_population
		if active_workshop_counts_by_good != null and not (active_workshop_counts_by_good as Dictionary).is_empty():
			out["active_workshop_counts_by_good"] = (active_workshop_counts_by_good as Dictionary).duplicate(true)
		if total_beds != null:
			out["total_beds"] = int(total_beds)
		if class_satisfactions_int != null and not (class_satisfactions_int as Dictionary).is_empty():
			out["class_satisfactions_int"] = (class_satisfactions_int as Dictionary).duplicate(true)
		if is_unknown_fallback:
			out["is_unknown_fallback"] = true
		return out

	static func restore_save_state(st: Dictionary, p_price_model: Object) -> Dictionary:
		var inst := CityMarketIntel.new()
		inst.city_id = String(st["city_id"])
		inst.qty_scale = int(st["qty_scale"])
		inst.money_scale = int(st["money_scale"])
		inst.trade_tax_rate = _unpack_bf(st["trade_tax_rate"])
		var tax_if: PackedInt64Array = _Core.big_frac_to_intfrac_or_empty(inst.trade_tax_rate)
		if not tax_if.is_empty():
			inst._tax_num_i = tax_if[0]
			inst._tax_den_i = tax_if[1]
		inst.price_model = p_price_model
		var dc_in: Dictionary = _unpack_bf_map(st.get("daily_consumption", {}) as Dictionary)
		inst.daily_consumption = dc_in
		var dc_if_rebuilt: Dictionary = {}
		for gs_v in dc_in:
			var p_if: PackedInt64Array = _Core.big_frac_to_intfrac_or_empty(dc_in[gs_v] as Array)
			if not p_if.is_empty():
				dc_if_rebuilt[String(gs_v)] = p_if
		inst.daily_consumption_if = dc_if_rebuilt
		inst.specialty_goods = (st.get("specialty_goods", {}) as Dictionary).duplicate(true)
		inst.stocks_by_good = (st.get("stocks_by_good", {}) as Dictionary).duplicate(true)
		inst.observed_tick = int(st["observed_tick"])
		var bo_raw: Dictionary = st.get("buy_orders_by_good", {}) as Dictionary
		var bo_rebuilt: Dictionary = {}
		for gid_b in bo_raw:
			var list_b: Array = []
			for eb in (bo_raw[gid_b] as Array):
				var ed: Dictionary = (eb as Dictionary).duplicate(true)
				if ed.has("effective_unit_price") and ed["effective_unit_price"] is Array:
					ed["effective_unit_price"] = _unpack_bf(ed["effective_unit_price"])
				list_b.append(ed)
			bo_rebuilt[gid_b] = list_b
		inst.buy_orders_by_good = bo_rebuilt
		var tdc_v: Variant = st.get("true_daily_consumption", null)
		if tdc_v != null:
			inst.true_daily_consumption = _unpack_bf_map(tdc_v as Dictionary)
		elif st.has("k_buy"):
			inst.true_daily_consumption = null
		else:
			inst.true_daily_consumption = dc_in.duplicate(true)
		var ldp_v: Variant = st.get("local_daily_production", null)
		inst.local_daily_production = _unpack_bf_map(ldp_v as Dictionary) if ldp_v != null else null
		inst.total_population = st.get("total_population", null)
		var wsc_v: Variant = st.get("active_workshop_counts_by_good", null)
		inst.active_workshop_counts_by_good = (wsc_v as Dictionary).duplicate(true) if wsc_v != null else null
		inst.total_beds = int(st["total_beds"]) if st.has("total_beds") and st["total_beds"] != null else null
		var csi_v: Variant = st.get("class_satisfactions_int", null)
		inst.class_satisfactions_int = (csi_v as Dictionary).duplicate(true) if csi_v is Dictionary else null
		inst.is_unknown_fallback = bool(st.get("is_unknown_fallback", false))
		if st.has("k_buy") and st.has("k_sell"):
			inst.k_buy = _unpack_bf(st["k_buy"])
			inst.k_sell = _unpack_bf(st["k_sell"])
		else:
			var one_bf: Array = BigFrac.one()
			inst.k_buy = BigFrac.add(one_bf, inst.trade_tax_rate)
			var raw_ks: Array = BigFrac.sub(one_bf, inst.trade_tax_rate)
			inst.k_sell = raw_ks if BigFrac.sign_of(raw_ks) > 0 else BigFrac.zero()
		inst.is_five_band = bool(st["is_five_band"])
		var tset: Dictionary = {}
		for gs in inst.stocks_by_good:
			tset[gs] = true
		for gs in inst.daily_consumption:
			tset[gs] = true
		for gs in inst.buy_orders_by_good:
			tset[gs] = true
		var tlist: Array = tset.keys()
		tlist.sort()
		inst._tradable_goods_cache = PackedStringArray(tlist)
		inst._tradable_goods_set = tset
		return {"ok": true, "intel": inst}


static func make_city_market_intel(fields: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var cid_v: Variant = fields.get("city_id", "")
	if typeof(cid_v) != TYPE_STRING or String(cid_v).is_empty():
		return _Core.err(ERR_VALUE)
	var cid: String = String(cid_v)

	var qs_v: Variant = fields.get("qty_scale", 0)
	var ms_v: Variant = fields.get("money_scale", 0)
	var obs_v: Variant = fields.get("observed_tick", -1)
	if not (_Core.is_valid_int(qs_v) and _Core.is_valid_int(ms_v) and _Core.is_valid_int(obs_v)):
		return _Core.err(ERR_TYPE)
	var qs: int = int(qs_v)
	var ms: int = int(ms_v)
	var obs: int = int(obs_v)
	if qs < 1 or ms < 1 or obs < 0:
		return _Core.err(ERR_VALUE)

	if not fields.has("trade_tax_rate"):
		return _Core.err(ERR_VALUE)
	var tax_bf: Array = _Core.parse_big_frac(fields["trade_tax_rate"])
	if tax_bf.is_empty():
		return _Core.err(Int128Math.take_error())
	if BigFrac.sign_of(tax_bf) < 0:
		return _Core.err(ERR_VALUE)

	var pm: Variant = fields.get("price_model", null)
	if pm == null or not (pm is Object) or not ((pm as Object).has_method("price_at_big") or (pm as Object).has_method("price_at")):
		return _Core.err(ERR_TYPE)

	if not fields.has("daily_consumption") or not (fields["daily_consumption"] is Dictionary):
		return _Core.err(ERR_TYPE)
	var raw_dc: Dictionary = fields["daily_consumption"]
	var dc: Dictionary = {}
	var dc_if: Dictionary = {}
	for gid_v in raw_dc:
		var gs: String = String(gid_v)
		if gs.is_empty():
			return _Core.err(ERR_VALUE)
		var bf: Array = _Core.parse_big_frac(raw_dc[gid_v])
		if bf.is_empty():
			return _Core.err(Int128Math.take_error())
		if BigFrac.sign_of(bf) < 0:
			return _Core.err(ERR_VALUE)
		dc[gs] = bf
		var p_if: PackedInt64Array = _Core.big_frac_to_intfrac_or_empty(bf)
		if not p_if.is_empty():
			dc_if[gs] = p_if

	var spec_set: Dictionary = {}
	var raw_spec: Variant = fields.get("specialty_goods", {})
	if raw_spec is Dictionary:
		for gid_v in (raw_spec as Dictionary):
			if bool((raw_spec as Dictionary)[gid_v]):
				spec_set[String(gid_v)] = true
	elif raw_spec is Array or raw_spec is PackedStringArray:
		for gid_v in raw_spec:
			spec_set[String(gid_v)] = true
	else:
		return _Core.err(ERR_TYPE)

	if not fields.has("stocks_by_good") or not (fields["stocks_by_good"] is Dictionary):
		return _Core.err(ERR_TYPE)
	var raw_stocks: Dictionary = fields["stocks_by_good"]
	var stocks: Dictionary = {}
	for gid_v in raw_stocks:
		var gs: String = String(gid_v)
		if gs.is_empty():
			return _Core.err(ERR_VALUE)
		var qv: Variant = raw_stocks[gid_v]
		if not _Core.is_valid_int(qv):
			return _Core.err(ERR_TYPE)
		var qi: int = int(qv)
		if qi < 0:
			return _Core.err(ERR_VALUE)
		stocks[gs] = qi

	var copied_orders: Dictionary = {}
	if fields.has("buy_orders_by_good") and fields["buy_orders_by_good"] != null:
		if not (fields["buy_orders_by_good"] is Dictionary):
			return _Core.err(ERR_TYPE)
		var raw_bo: Dictionary = fields["buy_orders_by_good"]
		for gid_v in raw_bo:
			var gs: String = String(gid_v)
			if gs.is_empty():
				return _Core.err(ERR_VALUE)
			if not (raw_bo[gid_v] is Array):
				return _Core.err(ERR_TYPE)
			var parsed_list: Array = []
			for raw_e in (raw_bo[gid_v] as Array):
				if not (raw_e is Dictionary):
					return _Core.err(ERR_TYPE)
				var d_e: Dictionary = raw_e
				var rq_v: Variant = d_e.get("remaining_qty_raw", -1)
				if not _Core.is_valid_int(rq_v):
					return _Core.err(ERR_TYPE)
				var e_res: Dictionary = _Core.make_buy_order_entry(int(rq_v), d_e.get("effective_unit_price", null))
				if not e_res.get("ok", false):
					return e_res
				parsed_list.append(e_res["entry"])
			if not parsed_list.is_empty():
				parsed_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
					return BigFrac.cmp(a["effective_unit_price"], b["effective_unit_price"]) > 0)
				copied_orders[gs] = parsed_list

	var true_dc: Variant = null
	if fields.has("true_daily_consumption") and fields["true_daily_consumption"] != null:
		if not (fields["true_daily_consumption"] is Dictionary):
			return _Core.err(ERR_TYPE)
		var tdc: Dictionary = {}
		for gid_v in (fields["true_daily_consumption"] as Dictionary):
			var gs: String = String(gid_v)
			var tbf: Array = _Core.parse_big_frac(fields["true_daily_consumption"][gid_v])
			if tbf.is_empty():
				return _Core.err(Int128Math.take_error())
			if BigFrac.sign_of(tbf) < 0:
				return _Core.err(ERR_VALUE)
			tdc[gs] = tbf
		true_dc = tdc

	var local_prod: Variant = null
	if fields.has("local_daily_production") and fields["local_daily_production"] != null:
		if not (fields["local_daily_production"] is Dictionary):
			return _Core.err(ERR_TYPE)
		var lp: Dictionary = {}
		for gid_v in (fields["local_daily_production"] as Dictionary):
			var lbf: Array = _Core.parse_big_frac(fields["local_daily_production"][gid_v])
			if lbf.is_empty():
				return _Core.err(Int128Math.take_error())
			if BigFrac.sign_of(lbf) > 0:
				lp[String(gid_v)] = lbf
		local_prod = lp

	var total_pop: Variant = fields.get("total_population", null)
	if total_pop != null:
		if not _Core.is_valid_int(total_pop):
			return _Core.err(ERR_TYPE)
		if int(total_pop) < 0:
			return _Core.err(ERR_VALUE)
		total_pop = int(total_pop)

	var ws_counts: Variant = null
	if fields.has("active_workshop_counts_by_good") and fields["active_workshop_counts_by_good"] != null:
		if not (fields["active_workshop_counts_by_good"] is Dictionary):
			return _Core.err(ERR_TYPE)
		var wsc: Dictionary = {}
		for gid_v in (fields["active_workshop_counts_by_good"] as Dictionary):
			var cv: Variant = (fields["active_workshop_counts_by_good"] as Dictionary)[gid_v]
			if not _Core.is_valid_int(cv):
				return _Core.err(ERR_TYPE)
			if int(cv) > 0:
				wsc[String(gid_v)] = int(cv)
		ws_counts = wsc

	var t_beds: Variant = fields.get("total_beds", null)
	if t_beds != null:
		if not _Core.is_valid_int(t_beds):
			return _Core.err(ERR_TYPE)
		if int(t_beds) < 0:
			return _Core.err(ERR_VALUE)
		t_beds = int(t_beds)

	var c_sats_int: Variant = null
	if fields.has("class_satisfactions_int") and fields["class_satisfactions_int"] != null:
		if not (fields["class_satisfactions_int"] is Dictionary):
			return _Core.err(ERR_TYPE)
		var csi_out: Dictionary = {}
		for ck_v in (fields["class_satisfactions_int"] as Dictionary):
			var sv_v: Variant = (fields["class_satisfactions_int"] as Dictionary)[ck_v]
			if not _Core.is_valid_int(sv_v):
				return _Core.err(ERR_TYPE)
			csi_out[String(ck_v)] = int(sv_v)
		c_sats_int = csi_out

	var is_unk_v: Variant = fields.get("is_unknown_fallback", false)
	if typeof(is_unk_v) != TYPE_BOOL:
		return _Core.err(ERR_TYPE)

	var tset: Dictionary = {}
	for gs in stocks:
		tset[gs] = true
	for gs in dc:
		tset[gs] = true
	for gs in copied_orders:
		tset[gs] = true
	var tlist: Array = tset.keys()
	tlist.sort()

	var inst: CityMarketIntel = CityMarketIntel.new()
	inst.city_id = cid
	inst.qty_scale = qs
	inst.money_scale = ms
	inst.trade_tax_rate = tax_bf
	var tax_if: PackedInt64Array = _Core.big_frac_to_intfrac_or_empty(tax_bf)
	if not tax_if.is_empty():
		inst._tax_num_i = tax_if[0]
		inst._tax_den_i = tax_if[1]
	inst.price_model = pm as Object
	inst.daily_consumption = dc
	inst.daily_consumption_if = dc_if
	inst.specialty_goods = spec_set
	inst.stocks_by_good = stocks
	inst.observed_tick = obs
	inst.buy_orders_by_good = copied_orders
	inst.true_daily_consumption = true_dc
	inst.local_daily_production = local_prod
	inst.total_population = total_pop
	inst.active_workshop_counts_by_good = ws_counts
	inst.total_beds = t_beds
	inst.class_satisfactions_int = c_sats_int
	inst.is_unknown_fallback = bool(is_unk_v)
	var one_bf: Array = BigFrac.one()
	inst.k_buy = BigFrac.add(one_bf, tax_bf)
	inst.k_sell = BigFrac.sub(one_bf, tax_bf)
	inst.is_five_band = (pm as Object).has_method("clamped_days_knots_big")
	inst._tradable_goods_cache = PackedStringArray(tlist)
	inst._tradable_goods_set = tset
	return {"ok": true, "intel": inst}


static func capture_live_city_intel(
		world_ctx: Dictionary,
		city_id: String,
		current_tick: int,
		include_buy_orders: bool = true) -> Dictionary:
	var cities: Dictionary = world_ctx["cities"]
	if not cities.has(city_id):
		return _Core.err(ERR_KEY)
	var city_ctx: Dictionary = cities[city_id]
	var market: Market = city_ctx["market"]
	var wh: Variant = city_ctx.get("city_warehouse", market.city_warehouse)
	var book: Variant = city_ctx.get("buy_order_book", null)

	var good_set: Dictionary = {}
	for g in city_ctx.get("tracked_goods", []):
		good_set[String(g)] = true
	if wh != null:
		for g in wh.call("list_goods"):
			good_set[String(g)] = true
	for g in market.daily_consumption:
		good_set[String(g)] = true
	for g in market.pricing_reference_rate:
		good_set[String(g)] = true
	if include_buy_orders and book != null and not (book as BuyOrders).is_empty():
		for g in (book as BuyOrders).active_good_ids():
			good_set[String(g)] = true

	var all_goods: Array = good_set.keys()
	all_goods.sort()

	var stocks: Dictionary = {}
	var specialties: Dictionary = {}
	for gs in all_goods:
		stocks[gs] = int(wh.call("quantity_of", gs)) if wh != null else 0
		if market.is_specialty(gs):
			specialties[gs] = true

	var buy_orders: Dictionary = {}
	if include_buy_orders and book != null and not (book as BuyOrders).is_empty():
		var b_obj: BuyOrders = book as BuyOrders
		for gs in b_obj.sorted_active_good_ids():
			var active: Array = b_obj.active_orders_for_good(gs, market)
			if not active.is_empty():
				var list: Array = []
				for o in active:
					var eff_px: Array = BuyOrders.effective_buy_order_unit_price(o, market)
					if eff_px.is_empty():
						return _Core.err(Int128Math.take_error())
					list.append({
						"remaining_qty_raw": int(o["remaining_qty_raw"]),
						"effective_unit_price": eff_px,
					})
				buy_orders[gs] = list

	var cfg: Dictionary = world_ctx.get("config", {})
	var qty_scale: int = int(cfg.get("qty_scale", market.city_warehouse.qty_scale))
	var money_scale: int = int(cfg.get("money_scale", market.ledger.money_scale))

	return make_city_market_intel({
		"city_id": city_id,
		"qty_scale": qty_scale,
		"money_scale": money_scale,
		"trade_tax_rate": market.trade_tax_rate,
		"price_model": market.price_model,
		"daily_consumption": market.pricing_reference_rate,
		"specialty_goods": specialties,
		"stocks_by_good": stocks,
		"observed_tick": current_tick,
		"buy_orders_by_good": buy_orders,
		"true_daily_consumption": market.daily_consumption,
		"local_daily_production": city_ctx.get("active_daily_production_by_good", null),
		"total_population": city_ctx.get("total_population", null),
		"active_workshop_counts_by_good": city_ctx.get("active_workshop_counts_by_good", null),
		"total_beds": city_ctx.get("total_beds", null),
		"class_satisfactions_int": city_ctx.get("class_satisfactions_int", null),
		"is_unknown_fallback": false,
	})


## 預設即時全圖情報提供者（L2/L3 基準與 M4B/M4C 可抽換預設實作）。
class RealtimeMarketIntelProvider:
	var _world_ctx: Dictionary = {}

	func get_city_intel(
			world_ctx: Dictionary,
			city_id: String,
			_observer_port_id: String,
			current_tick: int) -> Dictionary:
		var cities: Dictionary = world_ctx["cities"]
		if not cities.has(city_id):
			return _Core.err(ERR_KEY)
		var city_ctx: Dictionary = cities[city_id]
		var market: Market = city_ctx["market"]
		var wh: Variant = city_ctx.get("city_warehouse", market.city_warehouse)
		var book: Variant = city_ctx.get("buy_order_book", null)

		var good_set: Dictionary = {}
		for g in city_ctx.get("tracked_goods", []):
			good_set[String(g)] = true
		if wh != null:
			for g in wh.call("list_goods"):
				good_set[String(g)] = true
		for g in market.daily_consumption:
			good_set[String(g)] = true
		for g in market.pricing_reference_rate:
			good_set[String(g)] = true
		if book != null and not (book as BuyOrders).is_empty():
			for g in (book as BuyOrders).active_good_ids():
				good_set[String(g)] = true

		var all_goods: Array = good_set.keys()
		all_goods.sort()
		var stocks: Dictionary = {}
		var specialties: Dictionary = {}
		for gs in all_goods:
			stocks[gs] = int(wh.call("quantity_of", gs)) if wh != null else 0
			if market.is_specialty(gs):
				specialties[gs] = true

		var buy_orders: Dictionary = {}
		if book != null and not (book as BuyOrders).is_empty():
			var b_obj: BuyOrders = book as BuyOrders
			for gs in b_obj.sorted_active_good_ids():
				var active: Array = b_obj.active_orders_for_good(gs, market)
				if not active.is_empty():
					var list: Array = []
					for o in active:
						var eff_px: Array = BuyOrders.effective_buy_order_unit_price(o, market)
						if eff_px.is_empty():
							return _Core.err(Int128Math.take_error())
						list.append({
							"remaining_qty_raw": int(o["remaining_qty_raw"]),
							"effective_unit_price": eff_px,
						})
					buy_orders[gs] = list

		var cfg: Dictionary = world_ctx.get("config", {})
		var qty_scale: int = int(cfg.get("qty_scale", market.city_warehouse.qty_scale))
		var money_scale: int = int(cfg.get("money_scale", market.ledger.money_scale))
		return _build_intel(
			city_id, qty_scale, money_scale, market, stocks, specialties, buy_orders, city_ctx, current_tick)

	static func _build_intel(
			city_id: String,
			qty_scale: int,
			money_scale: int,
			market: Market,
			stocks: Dictionary,
			specialties: Dictionary,
			buy_orders: Dictionary,
			city_ctx: Dictionary,
			current_tick: int) -> Dictionary:
		var inst: CityMarketIntel = CityMarketIntel.new()
		inst.city_id = city_id
		inst.qty_scale = qty_scale
		inst.money_scale = money_scale
		inst.trade_tax_rate = BigFrac.from_int_frac(market.trade_tax_rate)
		inst.price_model = market.price_model
		var dc: Dictionary = {}
		var dc_if: Dictionary = {}
		for gid_v in market.pricing_reference_rate:
			var gs: String = String(gid_v)
			var p_if: PackedInt64Array = market.pricing_reference_rate[gid_v]
			dc[gs] = BigFrac.from_int_frac(p_if)
			dc_if[gs] = p_if
		inst.daily_consumption = dc
		inst.daily_consumption_if = dc_if
		inst.specialty_goods = specialties
		inst.stocks_by_good = stocks
		inst.observed_tick = current_tick
		inst.buy_orders_by_good = buy_orders
		var tdc: Dictionary = {}
		for gid_v in market.daily_consumption:
			tdc[String(gid_v)] = BigFrac.from_int_frac(market.daily_consumption[gid_v])
		inst.true_daily_consumption = tdc
		var raw_lp: Variant = city_ctx.get("active_daily_production_by_good", null)
		if raw_lp != null:
			var lp: Dictionary = {}
			for gid_v in (raw_lp as Dictionary):
				var bf: Array = _Core.parse_big_frac((raw_lp as Dictionary)[gid_v])
				if BigFrac.sign_of(bf) > 0:
					lp[String(gid_v)] = bf
			inst.local_daily_production = lp
		inst.total_population = city_ctx.get("total_population", null)
		var raw_ws: Variant = city_ctx.get("active_workshop_counts_by_good", null)
		if raw_ws != null:
			var wsc: Dictionary = {}
			for gid_v in (raw_ws as Dictionary):
				if int((raw_ws as Dictionary)[gid_v]) > 0:
					wsc[String(gid_v)] = int((raw_ws as Dictionary)[gid_v])
			inst.active_workshop_counts_by_good = wsc
		inst.is_unknown_fallback = false
		var one_bf: Array = BigFrac.one()
		inst.k_buy = BigFrac.add(one_bf, inst.trade_tax_rate)
		inst.k_sell = BigFrac.sub(one_bf, inst.trade_tax_rate)
		inst.is_five_band = market.price_model.has_method("clamped_days_knots_big")
		var tset: Dictionary = {}
		for gs in stocks:
			tset[gs] = true
		for gs in dc:
			tset[gs] = true
		for gs in buy_orders:
			tset[gs] = true
		var tlist: Array = tset.keys()
		tlist.sort()
		inst._tradable_goods_cache = PackedStringArray(tlist)
		inst._tradable_goods_set = tset
		return {"ok": true, "intel": inst}

	func get_all_city_intel(
			world_ctx: Dictionary,
			observer_port_id: String,
			current_tick: int) -> Dictionary:
		var out: Dictionary = {}
		var cities: Dictionary = world_ctx["cities"]
		var ids: Array = cities.keys()
		ids.sort()
		for cid in ids:
			var r: Dictionary = get_city_intel(world_ctx, String(cid), observer_port_id, current_tick)
			if not r.get("ok", false):
				return r
			out[String(cid)] = r["intel"]
		return {"ok": true, "intel_by_city": out}
