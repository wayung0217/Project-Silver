extends RefCounted
## M4B 跨城散商 AI 混裝求解與純整數快篩模組（Layer 5b，100% 零 float、純 int64 + BigInt/BigFrac）。
## 對應 src/silver_sim/trader_ai.py L1389–L2519（精確雙約束混裝求解與 252 位元水平線掃描）、
## L3376–L3584（在途淨耗與同業主預留投射），並提供純 64 位元定點整數快篩 fast_screen_route_int
## （方案 2A 效能護欄，供 Batch 2/3 先過濾短名單再進精確 plan_trade_route）。
##
## 依賴方向（嚴格 DAG，無循環 preload）：
##   trader_route_planner.gd -> num/*, pricing.gd, fleet.gd, trader_intel.gd

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"

const DEFAULT_TICKS_PER_DAY: int = 24
const TRAPEZOID_DIVISOR: int = 2
const BINARY_SEARCH_ROUND_UP: int = 1
const MIN_TRAVEL_TICKS: int = 1
const STEP_SENTINEL_ONE: int = 1
const TRADER_ACCOUNT_TYPE: String = "trader"

const SCREEN_PRICE_SCALE: int = TraderIntel.SCREEN_PRICE_SCALE
const SCREEN_DAYS_SCALE: int = TraderIntel.SCREEN_DAYS_SCALE
const SCREEN_SPACE_SCALE: int = TraderIntel.SCREEN_SPACE_SCALE
const SCREEN_RATE_EXTRA: int = TraderIntel.SCREEN_RATE_EXTRA
const SCREEN_MIN_UNIT_SPACE: int = TraderIntel.SCREEN_MIN_UNIT_SPACE


static func _err(kind: String) -> Dictionary:
	Int128Math._fail(kind)
	return {"ok": false, "error": kind}


static func _acct_eq(a: Variant, b: Variant) -> bool:
	if not (a is Array) or not (b is Array):
		return false
	var aa: Array = a
	var bb: Array = b
	if aa.size() < 2 or bb.size() < 2:
		return false
	return String(aa[0]) == String(bb[0]) and String(aa[1]) == String(bb[1])


static func _resolve_unit_space_big(
		good_id: String,
		per_good_spaces: Variant,
		default_space_v: Variant) -> Array:
	if per_good_spaces != null and (per_good_spaces is Dictionary):
		var pgs: Dictionary = per_good_spaces
		if pgs.has(good_id):
			return TraderIntel.parse_big_frac(pgs[good_id])
	return TraderIntel.parse_big_frac(default_space_v)


static func _is_big_one(bf: Array) -> bool:
	return BigInt.eq(bf[0], bf[1])


# ---------------------------------------------------------------- 限價可賣與可負擔買量查詢（L1389-L1524）

## 依指定情報來源（含急單）解析計算賣後邊際價不低於下限之最大可賣數量 raw。
static func max_sell_qty_for_intel(
		intel: TraderIntel.CityMarketIntel,
		good_id: String,
		min_marginal_price_v: Variant,
		max_qty_raw: int,
		stock_offset_raw: int = 0) -> Dictionary:
	Int128Math.clear_error()
	var min_px_bf: Array = TraderIntel.parse_big_frac(min_marginal_price_v)
	if min_px_bf.is_empty():
		return _err(Int128Math.take_error())
	if BigFrac.sign_of(min_px_bf) < 0 or max_qty_raw < 0 or stock_offset_raw < 0:
		return _err(ERR_VALUE)
	if max_qty_raw == 0:
		return {"ok": true, "qty_raw": 0}

	var stock_before: int = intel.stock_of(good_id) + stock_offset_raw
	var daily_bf: Array = intel.consumption_of(good_id)
	var is_spec: bool = intel.is_specialty(good_id)
	var orders: Array = intel.buy_orders_of(good_id)

	var ord_cap_raw: int = 0
	for o in orders:
		if BigFrac.cmp(o["effective_unit_price"], min_px_bf) >= 0:
			ord_cap_raw += int(o["remaining_qty_raw"])
	if ord_cap_raw >= max_qty_raw:
		return {"ok": true, "qty_raw": max_qty_raw}

	if BigFrac.sign_of(daily_bf) == 0:
		var floor_px: Array = intel.current_price_big(good_id, stock_before)
		if BigFrac.cmp(floor_px, min_px_bf) >= 0:
			return {"ok": true, "qty_raw": max_qty_raw}
		return {"ok": true, "qty_raw": mini(max_qty_raw, ord_cap_raw)}

	if intel.is_five_band:
		var knots: Array = intel.price_model.call("clamped_days_knots_big", good_id, is_spec)
		var y_ceil: Array = knots[0][1]
		var y_floor: Array = knots[knots.size() - 1][1]
		var mkt_raw: int = 0
		if BigFrac.cmp(min_px_bf, y_ceil) > 0:
			mkt_raw = 0
		elif BigFrac.cmp(min_px_bf, y_floor) <= 0:
			return {"ok": true, "qty_raw": max_qty_raw}
		else:
			var d_max: Array = BigFrac.zero()
			var idx: int = knots.size() - 2
			while idx >= 0:
				var xa: Array = knots[idx][0]
				var ya: Array = knots[idx][1]
				var xb: Array = knots[idx + 1][0]
				var yb: Array = knots[idx + 1][1]
				if BigFrac.cmp(yb, min_px_bf) >= 0:
					d_max = xb
					break
				if BigFrac.cmp(ya, min_px_bf) >= 0:
					d_max = BigFrac.add(xa, BigFrac.div(
						BigFrac.mul(BigFrac.sub(xb, xa), BigFrac.sub(ya, min_px_bf)),
						BigFrac.sub(ya, yb)))
					break
				idx -= 1
			var max_stock_raw: int = 0
			var prod_bf: Array = BigFrac.mul(BigFrac.mul(d_max, daily_bf), BigFrac.from_int(intel.qty_scale))
			if BigFrac.sign_of(prod_bf) > 0:
				max_stock_raw = BigFrac.floor_int(prod_bf)
			mkt_raw = maxi(0, max_stock_raw - stock_before)
		return {"ok": true, "qty_raw": mini(max_qty_raw, ord_cap_raw + mkt_raw)}

	var cur_px: Array = intel.current_price_big(good_id, stock_before)
	if BigFrac.cmp(cur_px, min_px_bf) < 0:
		return {"ok": true, "qty_raw": mini(max_qty_raw, ord_cap_raw)}
	var rem_cap: int = max_qty_raw - ord_cap_raw
	var lo: int = 0
	var hi: int = rem_cap
	while lo < hi:
		var mid: int = lo + ((hi - lo + BINARY_SEARCH_ROUND_UP) >> 1)
		var p_mid: Array = intel.current_price_big(good_id, stock_before + mid)
		if BigFrac.cmp(p_mid, min_px_bf) >= 0:
			lo = mid
		else:
			hi = mid - 1
	return {"ok": true, "qty_raw": mini(max_qty_raw, ord_cap_raw + lo)}


## 依情報來源計算給定現金上限（含成交額與貿易稅）最多可買入數量 raw。
static func max_affordable_buy_qty_for_intel(
		intel: TraderIntel.CityMarketIntel,
		good_id: String,
		max_qty_raw: int,
		available_balance_raw: int) -> Dictionary:
	var cap_raw: int = mini(max_qty_raw, intel.stock_of(good_id))
	if cap_raw <= 0 or available_balance_raw <= 0:
		return {"ok": true, "qty_raw": 0}
	var full_r: Dictionary = intel.quote_buy_total(good_id, cap_raw)
	if not full_r.get("ok", false):
		return full_r
	if int(full_r["total_cost_raw"]) <= available_balance_raw:
		return {"ok": true, "qty_raw": cap_raw}
	var lo: int = 0
	var hi: int = cap_raw
	while lo < hi:
		var mid: int = lo + ((hi - lo + BINARY_SEARCH_ROUND_UP) >> 1)
		var cand_r: Dictionary = intel.quote_buy_total(good_id, mid)
		if not cand_r.get("ok", false):
			return cand_r
		if int(cand_r["total_cost_raw"]) <= available_balance_raw:
			lo = mid
		else:
			hi = mid - 1
	return {"ok": true, "qty_raw": lo}


# ---------------------------------------------------------------- 雙端曲線與邊際線段建立（L1559-L1928）

static func combined_dest_price_at_big(
		dest_intel: TraderIntel.CityMarketIntel,
		good_id: String,
		base_stock_raw: int,
		orders: Array,
		sold_qty_bf: Array) -> Array:
	var base_bf: Array = BigFrac.make_ints(base_stock_raw, dest_intel.qty_scale)
	var daily_bf: Array = dest_intel.consumption_of(good_id)
	var is_spec: bool = dest_intel.is_specialty(good_id)
	if dest_intel.is_five_band:
		if orders.is_empty():
			return TraderIntel.eval_continuous_price_at_stock_big(
				dest_intel.price_model,
				good_id,
				BigFrac.add(base_bf, sold_qty_bf),
				daily_bf,
				is_spec)
		var merge_res: Dictionary = TraderIntel.merge_buy_orders_with_market_big(
			dest_intel.price_model,
			good_id,
			base_bf,
			daily_bf,
			is_spec,
			orders,
			BigFrac.add(sold_qty_bf, BigFrac.one()),
			dest_intel.qty_scale)
		var segs: Array = merge_res["segments"]
		for seg in segs:
			var q0: Array = seg[0]
			var q1: Array = seg[1]
			var p0: Array = seg[2]
			var p1: Array = seg[3]
			if BigFrac.cmp(q0, sold_qty_bf) <= 0 and BigFrac.cmp(sold_qty_bf, q1) < 0:
				if BigFrac.eq(q1, q0) or BigFrac.eq(p0, p1):
					return p0
				return BigFrac.add(p0, BigFrac.div(
					BigFrac.mul(BigFrac.sub(p1, p0), BigFrac.sub(sold_qty_bf, q0)),
					BigFrac.sub(q1, q0)))
		return segs[segs.size() - 1][3]

	var rem_raw: int = BigFrac.floor_int(BigFrac.mul(sold_qty_bf, BigFrac.from_int(dest_intel.qty_scale)))
	for ord_entry in orders:
		var cur_px: Array = dest_intel.current_price_big(good_id, base_stock_raw + rem_raw)
		if BigFrac.cmp(ord_entry["effective_unit_price"], cur_px) < 0:
			break
		var o_raw: int = int(ord_entry["remaining_qty_raw"])
		if rem_raw < o_raw:
			return ord_entry["effective_unit_price"]
		rem_raw -= o_raw
	return dest_intel.current_price_big(good_id, base_stock_raw + rem_raw)


## 求出單一貨種從 A -> B 之每格邊際淨利線段 [[gid, x0, x1, y0, y1], ...]（全部為 BigFrac）。
static func build_good_marginal_segments(
		origin_intel: TraderIntel.CityMarketIntel,
		dest_intel: TraderIntel.CityMarketIntel,
		good_id: String,
		dest_stock_offset_raw: int,
		max_space_qty_bf: Array,
		unit_space_bf: Array) -> Dictionary:
	if BigFrac.sign_of(unit_space_bf) <= 0:
		return _err(ERR_VALUE)
	var stock_a_raw: int = origin_intel.stock_of(good_id)
	if stock_a_raw <= 0 or BigFrac.sign_of(max_space_qty_bf) <= 0:
		return {"ok": true, "segments": [], "was_quick_rejected": false}

	var stock_b_eff_raw: int = dest_intel.stock_of(good_id) + dest_stock_offset_raw
	var k_a_s: int = origin_intel.k_buy_scaled()
	var k_b_s: int = dest_intel.k_sell_scaled()
	if k_b_s <= 0:
		return {"ok": true, "segments": [], "was_quick_rejected": true}
	if dest_stock_offset_raw == 0:
		var pa_s: int = origin_intel.spot_price_scaled(good_id)
		var pb_s: int = dest_intel.spot_price_scaled(good_id)
		var ord_s: Array = dest_intel.buy_orders_scaled_of(good_id)
		var pb_top_s: int = maxi(pb_s, int(ord_s[0][1])) if not ord_s.is_empty() else pb_s
		var sq_lim_g: int = Int128Math.SAFE_SQ_FACTOR_LIMIT
		var pb_hi: int = pb_top_s + 2
		var kb_hi: int = k_b_s + 2
		var pa_lo: int = maxi(0, pa_s - 2)
		var ka_lo: int = maxi(0, k_a_s - 2)
		if pb_hi <= sq_lim_g and kb_hi <= sq_lim_g and pa_lo <= sq_lim_g and ka_lo <= sq_lim_g:
			if pb_hi * kb_hi <= pa_lo * ka_lo:
				return {"ok": true, "segments": [], "was_quick_rejected": true}
		elif Int128Math.cmp_mul_i64(pb_hi, kb_hi, pa_lo, ka_lo) <= 0:
			return {"ok": true, "segments": [], "was_quick_rejected": true}
	var p_b: Array = dest_intel.current_price_big(good_id) if dest_stock_offset_raw == 0 else dest_intel.current_price_big(good_id, stock_b_eff_raw)
	var orders_b: Array = dest_intel.buy_orders_of(good_id)
	var p_a: Array = origin_intel.current_price_big(good_id)
	var p_b_top: Array = p_b
	if not orders_b.is_empty():
		var top_ord_px: Array = orders_b[0]["effective_unit_price"]
		if BigFrac.cmp(top_ord_px, p_b_top) > 0:
			p_b_top = top_ord_px
	var k_a: Array = origin_intel.k_buy
	var k_b: Array = dest_intel.k_sell
	if BigFrac.sign_of(k_b) <= 0 or BigFrac.cmp(BigFrac.mul(p_b_top, k_b), BigFrac.mul(p_a, k_a)) <= 0:
		return {"ok": true, "segments": [], "was_quick_rejected": true}

	var sa_frac: Array = BigFrac.make_ints(stock_a_raw, origin_intel.qty_scale)
	var q_cap: Array = sa_frac if BigFrac.cmp(sa_frac, max_space_qty_bf) <= 0 else max_space_qty_bf
	if BigFrac.sign_of(q_cap) <= 0:
		return {"ok": true, "segments": [], "was_quick_rejected": false}

	var daily_a: Array = origin_intel.consumption_of(good_id)
	var daily_b: Array = dest_intel.consumption_of(good_id)
	var spec_a: bool = origin_intel.is_specialty(good_id)
	var spec_b: bool = dest_intel.is_specialty(good_id)
	var sb_frac: Array = BigFrac.make_ints(stock_b_eff_raw, dest_intel.qty_scale)
	var unit_is_one: bool = _is_big_one(unit_space_bf)
	var zero_bf: Array = BigFrac.zero()

	if origin_intel.is_five_band and dest_intel.is_five_band:
		var knots_a: Array = origin_intel.price_model.call("clamped_days_knots_big", good_id, spec_a)
		if orders_b.is_empty():
			var knots_b: Array = dest_intel.price_model.call("clamped_days_knots_big", good_id, spec_b)
			var bp_map: Dictionary = {}
			bp_map[TraderIntel.bf_key(zero_bf)] = zero_bf
			bp_map[TraderIntel.bf_key(q_cap)] = q_cap
			if BigFrac.sign_of(daily_a) > 0:
				for kpt in knots_a:
					var q_pt: Array = BigFrac.sub(sa_frac, BigFrac.mul(kpt[0], daily_a))
					if BigFrac.cmp(zero_bf, q_pt) < 0 and BigFrac.cmp(q_pt, q_cap) < 0:
						bp_map[TraderIntel.bf_key(q_pt)] = q_pt
			if BigFrac.sign_of(daily_b) > 0:
				for kpt in knots_b:
					var q_pt2: Array = BigFrac.sub(BigFrac.mul(kpt[0], daily_b), sb_frac)
					if BigFrac.cmp(zero_bf, q_pt2) < 0 and BigFrac.cmp(q_pt2, q_cap) < 0:
						bp_map[TraderIntel.bf_key(q_pt2)] = q_pt2
			var sorted_pts: Array = bp_map.values()
			sorted_pts.sort_custom(func(a: Array, b: Array) -> bool:
				return BigFrac.cmp(a, b) < 0)

			var segments: Array = []
			var qa: Array = sorted_pts[0]
			var pa_curr: Array = p_a if BigFrac.is_zero(qa) else TraderIntel.eval_continuous_price_at_stock_big(
				origin_intel.price_model, good_id, BigFrac.sub(sa_frac, qa), daily_a, spec_a)
			var pb_curr: Array = p_b if BigFrac.is_zero(qa) else TraderIntel.eval_continuous_price_at_stock_big(
				dest_intel.price_model, good_id, BigFrac.add(sb_frac, qa), daily_b, spec_b)
			var ma: Array = BigFrac.sub(BigFrac.mul(k_b, pb_curr), BigFrac.mul(k_a, pa_curr))

			for idx in range(sorted_pts.size() - 1):
				if BigFrac.sign_of(ma) <= 0:
					break
				var qb: Array = sorted_pts[idx + 1]
				var pa_next: Array = TraderIntel.eval_continuous_price_at_stock_big(
					origin_intel.price_model, good_id, BigFrac.sub(sa_frac, qb), daily_a, spec_a)
				var pb_next: Array = TraderIntel.eval_continuous_price_at_stock_big(
					dest_intel.price_model, good_id, BigFrac.add(sb_frac, qb), daily_b, spec_b)
				var mb: Array = BigFrac.sub(BigFrac.mul(k_b, pb_next), BigFrac.mul(k_a, pa_next))
				if BigFrac.sign_of(mb) >= 0:
					if unit_is_one:
						segments.append([good_id, qa, qb, ma, mb])
					else:
						segments.append([
							good_id,
							BigFrac.mul(qa, unit_space_bf),
							BigFrac.mul(qb, unit_space_bf),
							BigFrac.div(ma, unit_space_bf),
							BigFrac.div(mb, unit_space_bf),
						])
					if BigFrac.is_zero(mb):
						break
					qa = qb
					ma = mb
				else:
					var q_star: Array = BigFrac.add(qa, BigFrac.div(
						BigFrac.mul(BigFrac.sub(qb, qa), ma), BigFrac.sub(ma, mb)))
					if BigFrac.cmp(q_star, qa) > 0:
						if unit_is_one:
							segments.append([good_id, qa, q_star, ma, zero_bf])
						else:
							segments.append([
								good_id,
								BigFrac.mul(qa, unit_space_bf),
								BigFrac.mul(q_star, unit_space_bf),
								BigFrac.div(ma, unit_space_bf),
								zero_bf,
							])
					break
			return {"ok": true, "segments": segments, "was_quick_rejected": false}

		var merge_res: Dictionary = TraderIntel.merge_buy_orders_with_market_big(
			dest_intel.price_model, good_id, sb_frac, daily_b, spec_b, orders_b, q_cap, dest_intel.qty_scale)
		var dest_segs: Array = merge_res["segments"]
		var a_map: Dictionary = {}
		if BigFrac.sign_of(daily_a) > 0:
			for kpt in knots_a:
				var q_pt_a: Array = BigFrac.sub(sa_frac, BigFrac.mul(kpt[0], daily_a))
				if BigFrac.cmp(zero_bf, q_pt_a) < 0 and BigFrac.cmp(q_pt_a, q_cap) < 0:
					a_map[TraderIntel.bf_key(q_pt_a)] = q_pt_a
		var a_pts: Array = a_map.values()
		a_pts.sort_custom(func(a: Array, b: Array) -> bool:
			return BigFrac.cmp(a, b) < 0)

		var segments2: Array = []
		for dseg in dest_segs:
			var bq0: Array = dseg[0]
			var bq1: Array = dseg[1]
			var bp0: Array = dseg[2]
			var bp1: Array = dseg[3]
			if BigFrac.cmp(bq1, bq0) <= 0:
				continue
			var sub_pts: Array = [bq0]
			for qp in a_pts:
				if BigFrac.cmp(bq0, qp) < 0 and BigFrac.cmp(qp, bq1) < 0:
					sub_pts.append(qp)
			sub_pts.append(bq1)
			var b_span: Array = BigFrac.sub(bq1, bq0)
			var flat_bp: bool = BigFrac.eq(bp0, bp1)
			for idx in range(sub_pts.size() - 1):
				var qa2: Array = sub_pts[idx]
				var qb2: Array = sub_pts[idx + 1]
				var pa_qa: Array = TraderIntel.eval_continuous_price_at_stock_big(
					origin_intel.price_model, good_id, BigFrac.sub(sa_frac, qa2), daily_a, spec_a)
				var pb_qa: Array = bp0 if flat_bp else BigFrac.add(bp0, BigFrac.div(
					BigFrac.mul(BigFrac.sub(bp1, bp0), BigFrac.sub(qa2, bq0)), b_span))
				var ma2: Array = BigFrac.sub(BigFrac.mul(k_b, pb_qa), BigFrac.mul(k_a, pa_qa))
				if BigFrac.sign_of(ma2) <= 0:
					return {"ok": true, "segments": segments2, "was_quick_rejected": false}

				var pa_qb: Array = TraderIntel.eval_continuous_price_at_stock_big(
					origin_intel.price_model, good_id, BigFrac.sub(sa_frac, qb2), daily_a, spec_a)
				var pb_qb: Array = bp0 if flat_bp else BigFrac.add(bp0, BigFrac.div(
					BigFrac.mul(BigFrac.sub(bp1, bp0), BigFrac.sub(qb2, bq0)), b_span))
				var mb2: Array = BigFrac.sub(BigFrac.mul(k_b, pb_qb), BigFrac.mul(k_a, pa_qb))
				if BigFrac.sign_of(mb2) >= 0:
					if unit_is_one:
						segments2.append([good_id, qa2, qb2, ma2, mb2])
					else:
						segments2.append([
							good_id,
							BigFrac.mul(qa2, unit_space_bf),
							BigFrac.mul(qb2, unit_space_bf),
							BigFrac.div(ma2, unit_space_bf),
							BigFrac.div(mb2, unit_space_bf),
						])
					if BigFrac.is_zero(mb2):
						return {"ok": true, "segments": segments2, "was_quick_rejected": false}
				else:
					var q_star2: Array = BigFrac.add(qa2, BigFrac.div(
						BigFrac.mul(BigFrac.sub(qb2, qa2), ma2), BigFrac.sub(ma2, mb2)))
					if BigFrac.cmp(q_star2, qa2) > 0:
						if unit_is_one:
							segments2.append([good_id, qa2, q_star2, ma2, zero_bf])
						else:
							segments2.append([
								good_id,
								BigFrac.mul(qa2, unit_space_bf),
								BigFrac.mul(q_star2, unit_space_bf),
								BigFrac.div(ma2, unit_space_bf),
								zero_bf,
							])
					return {"ok": true, "segments": segments2, "was_quick_rejected": false}
		return {"ok": true, "segments": segments2, "was_quick_rejected": false}

	# 非五段折線保底：二分搜尋最大正邊際數量 q*
	var qty_scale: int = origin_intel.qty_scale
	var cap_raw: int = mini(stock_a_raw, BigFrac.floor_int(BigFrac.mul(max_space_qty_bf, BigFrac.from_int(qty_scale))))
	if cap_raw <= 0:
		return {"ok": true, "segments": [], "was_quick_rejected": false}
	var m0: Array = _non_fb_marginal_at_raw(origin_intel, dest_intel, good_id, stock_a_raw, stock_b_eff_raw, orders_b, k_a, k_b, 0)
	if BigFrac.sign_of(m0) <= 0:
		return {"ok": true, "segments": [], "was_quick_rejected": false}
	var lo: int = 0
	var hi: int = cap_raw
	while lo < hi:
		var mid: int = lo + ((hi - lo + BINARY_SEARCH_ROUND_UP) >> 1)
		var mm: Array = _non_fb_marginal_at_raw(origin_intel, dest_intel, good_id, stock_a_raw, stock_b_eff_raw, orders_b, k_a, k_b, mid)
		if BigFrac.sign_of(mm) > 0:
			lo = mid
		else:
			hi = mid - 1
	if lo <= 0:
		return {"ok": true, "segments": [], "was_quick_rejected": false}
	var m_end: Array = _non_fb_marginal_at_raw(origin_intel, dest_intel, good_id, stock_a_raw, stock_b_eff_raw, orders_b, k_a, k_b, lo)
	if BigFrac.sign_of(m_end) < 0:
		m_end = zero_bf
	var q_star_bf: Array = BigFrac.make_ints(lo, qty_scale)
	return {
		"ok": true,
		"segments": [[good_id, zero_bf, BigFrac.mul(q_star_bf, unit_space_bf), BigFrac.div(m0, unit_space_bf), BigFrac.div(m_end, unit_space_bf)]],
		"was_quick_rejected": false,
	}


static func _non_fb_marginal_at_raw(
		origin_intel: TraderIntel.CityMarketIntel,
		dest_intel: TraderIntel.CityMarketIntel,
		good_id: String,
		stock_a_raw: int,
		stock_b_eff_raw: int,
		orders_b: Array,
		k_a: Array,
		k_b: Array,
		q_raw: int) -> Array:
	var p_buy: Array = origin_intel.current_price_big(good_id, stock_a_raw - q_raw)
	var p_sell: Array
	if orders_b.is_empty():
		p_sell = dest_intel.current_price_big(good_id, stock_b_eff_raw + q_raw)
	else:
		p_sell = combined_dest_price_at_big(
			dest_intel, good_id, stock_b_eff_raw, orders_b, BigFrac.make_ints(q_raw, dest_intel.qty_scale))
	return BigFrac.sub(BigFrac.mul(k_b, p_sell), BigFrac.mul(k_a, p_buy))


# ---------------------------------------------------------------- 252 位元級水平線掃描混裝（L1952-L2071）

## 沿每格邊際淨利由高至低做精確水平線掃描（Water-Filling），並記錄單調軌跡節點。
static func waterfill_space_trajectory(
		good_ids: PackedStringArray,
		segments_by_good: Dictionary,
		remaining_cargo_space_bf: Array) -> Dictionary:
	var zero_bf: Array = BigFrac.zero()
	var alloc: Dictionary = {}
	for gid in good_ids:
		alloc[gid] = zero_bf
	var snapshots: Array = [alloc.duplicate()]
	if BigFrac.sign_of(remaining_cargo_space_bf) <= 0 or segments_by_good.is_empty():
		return {"alloc": alloc, "snapshots": snapshots}

	var heights_map: Dictionary = {}
	var horiz_by_y: Dictionary = {}
	var sloping_by_good: Array = []

	for gid in good_ids:
		if not segments_by_good.has(gid):
			continue
		var segs: Array = segments_by_good[gid]
		if segs.is_empty():
			continue
		var slopes_g: Array = []
		var is_mono: bool = true
		var has_prev_y1: bool = false
		var prev_y1: Array = zero_bf
		for seg in segs:
			var sx0: Array = seg[1]
			var sx1: Array = seg[2]
			var y0: Array = seg[3]
			var y1: Array = seg[4]
			var ky0: String = TraderIntel.bf_key(y0)
			heights_map[ky0] = y0
			heights_map[TraderIntel.bf_key(y1)] = y1
			if BigFrac.eq(y0, y1):
				if not horiz_by_y.has(ky0):
					horiz_by_y[ky0] = []
				(horiz_by_y[ky0] as Array).append([gid, sx0, sx1])
			elif BigFrac.cmp(y0, y1) > 0:
				if has_prev_y1 and BigFrac.cmp(y0, prev_y1) > 0:
					is_mono = false
				has_prev_y1 = true
				prev_y1 = y1
				var slope: Array = BigFrac.div(BigFrac.sub(sx1, sx0), BigFrac.sub(y0, y1))
				slopes_g.append([y0, y1, slope])
		if not slopes_g.is_empty():
			sloping_by_good.append([gid, slopes_g, is_mono])

	if heights_map.is_empty():
		return {"alloc": alloc, "snapshots": snapshots}

	var heights: Array = heights_map.values()
	heights.sort_custom(func(a: Array, b: Array) -> bool:
		return BigFrac.cmp(a, b) > 0)
	var n_heights: int = heights.size()
	var rem: Array = remaining_cargo_space_bf
	var ptrs: PackedInt64Array = PackedInt64Array()
	ptrs.resize(sloping_by_good.size())

	for idx in range(n_heights):
		if BigFrac.sign_of(rem) <= 0:
			break
		var level_y: Array = heights[idx]
		var level_k: String = TraderIntel.bf_key(level_y)

		if horiz_by_y.has(level_k):
			for h_entry in (horiz_by_y[level_k] as Array):
				if BigFrac.sign_of(rem) <= 0:
					break
				var h_gid: String = String(h_entry[0])
				var sx0: Array = h_entry[1]
				var sx1: Array = h_entry[2]
				var cur_x: Array = alloc[h_gid]
				if BigFrac.cmp(cur_x, sx1) <= 0:
					var start_x: Array = cur_x if BigFrac.cmp(cur_x, sx0) >= 0 else sx0
					var diff_x: Array = BigFrac.sub(sx1, start_x)
					var step: Array = diff_x if BigFrac.cmp(diff_x, rem) <= 0 else rem
					if BigFrac.sign_of(step) > 0:
						alloc[h_gid] = BigFrac.add(start_x, step)
						rem = BigFrac.sub(rem, step)
						snapshots.append(alloc.duplicate())

		if BigFrac.sign_of(rem) <= 0 or idx == n_heights - 1:
			break

		var next_y: Array = heights[idx + 1]
		var delta_y: Array = BigFrac.sub(level_y, next_y)
		if BigFrac.sign_of(delta_y) <= 0:
			continue

		var active_slopes: Array = []
		var total_slope: Array = zero_bf
		for s_idx in range(sloping_by_good.size()):
			var entry: Array = sloping_by_good[s_idx]
			var s_gid: String = String(entry[0])
			var slopes_g: Array = entry[1]
			var is_mono: bool = bool(entry[2])
			var n_sg: int = slopes_g.size()
			if is_mono:
				var p: int = ptrs[s_idx]
				while p < n_sg and BigFrac.cmp(slopes_g[p][1], level_y) >= 0:
					p += 1
				ptrs[s_idx] = p
				while p < n_sg:
					var sy0: Array = slopes_g[p][0]
					var sy1: Array = slopes_g[p][1]
					var sl: Array = slopes_g[p][2]
					if BigFrac.cmp(sy0, level_y) < 0:
						break
					if BigFrac.cmp(sy1, next_y) <= 0:
						if BigFrac.sign_of(sl) > 0:
							active_slopes.append([s_gid, sl])
							total_slope = BigFrac.add(total_slope, sl)
						break
					p += 1
			else:
				for sl_seg in slopes_g:
					var sy0_n: Array = sl_seg[0]
					var sy1_n: Array = sl_seg[1]
					var sl_n: Array = sl_seg[2]
					if BigFrac.cmp(sy0_n, level_y) >= 0 and BigFrac.cmp(sy1_n, next_y) <= 0:
						if BigFrac.sign_of(sl_n) > 0:
							active_slopes.append([s_gid, sl_n])
							total_slope = BigFrac.add(total_slope, sl_n)
						break

		if BigFrac.sign_of(total_slope) <= 0:
			continue

		var needed_space: Array = BigFrac.mul(delta_y, total_slope)
		if BigFrac.cmp(needed_space, rem) <= 0:
			for a_pair in active_slopes:
				var agid: String = String(a_pair[0])
				alloc[agid] = BigFrac.add(alloc[agid], BigFrac.mul(delta_y, a_pair[1]))
			rem = BigFrac.sub(rem, needed_space)
			snapshots.append(alloc.duplicate())
		else:
			var actual_dy: Array = BigFrac.div(rem, total_slope)
			for a_pair in active_slopes:
				var agid2: String = String(a_pair[0])
				alloc[agid2] = BigFrac.add(alloc[agid2], BigFrac.mul(actual_dy, a_pair[1]))
			rem = zero_bf
			snapshots.append(alloc.duplicate())
			break

	return {"alloc": alloc, "snapshots": snapshots}


static func _alloc_to_quantities_raw(
		good_ids: PackedStringArray,
		alloc_space: Dictionary,
		unit_spaces: Dictionary,
		qty_scale: int) -> Dictionary:
	var qtys: Dictionary = {}
	var qs_bf: Array = BigFrac.from_int(qty_scale)
	for gid in good_ids:
		if not alloc_space.has(gid):
			continue
		var sp: Array = alloc_space[gid]
		if BigFrac.sign_of(sp) > 0:
			var whole_units: int = BigFrac.floor_int(BigFrac.div(sp, unit_spaces[gid]))
			if whole_units > 0:
				qtys[gid] = whole_units * qty_scale
	return qtys


static func _total_buy_cost_raw(
		origin_intel: TraderIntel.CityMarketIntel,
		qtys_raw: Dictionary,
		quote_cache: Variant = null) -> Dictionary:
	var total: int = 0
	var use_cache: bool = quote_cache is Dictionary
	for gid_v in qtys_raw:
		var q_raw: int = int(qtys_raw[gid_v])
		if q_raw > 0:
			var gs: String = String(gid_v)
			if use_cache:
				var ckey: String = "%s|%d" % [gs, q_raw]
				var qc: Dictionary = quote_cache
				if qc.has(ckey):
					total += int(qc[ckey])
					continue
				var rc: Dictionary = origin_intel.quote_buy_total(gs, q_raw)
				if not rc.get("ok", false):
					return rc
				var cost_c: int = int(rc["total_cost_raw"])
				qc[ckey] = cost_c
				total += cost_c
			else:
				var r: Dictionary = origin_intel.quote_buy_total(gs, q_raw)
				if not r.get("ok", false):
					return r
				total += int(r["total_cost_raw"])
	return {"ok": true, "total": total}


static func _current_good_marginal_per_space(
		origin_intel: TraderIntel.CityMarketIntel,
		dest_intel: TraderIntel.CityMarketIntel,
		good_id: String,
		planned_qty_raw: int,
		dest_stock_offset_raw: int,
		unit_space_bf: Array) -> Array:
	var p_a: Array
	if planned_qty_raw == 0:
		p_a = origin_intel.current_price_big(good_id)
	else:
		p_a = origin_intel.current_price_big(good_id, origin_intel.stock_of(good_id) - planned_qty_raw)
	var base_b_raw: int = dest_intel.stock_of(good_id) + dest_stock_offset_raw
	var orders_b: Array = dest_intel.buy_orders_of(good_id)
	var p_b: Array
	if orders_b.is_empty():
		if planned_qty_raw == 0 and dest_stock_offset_raw == 0:
			p_b = dest_intel.current_price_big(good_id)
		else:
			p_b = dest_intel.current_price_big(good_id, base_b_raw + planned_qty_raw)
	else:
		p_b = combined_dest_price_at_big(
			dest_intel, good_id, base_b_raw, orders_b, BigFrac.make_ints(planned_qty_raw, dest_intel.qty_scale))
	return BigFrac.div(
		BigFrac.sub(BigFrac.mul(dest_intel.k_sell, p_b), BigFrac.mul(origin_intel.k_buy, p_a)),
		unit_space_bf)


# ---------------------------------------------------------------- A -> B 完整混裝路線規劃（L2143-L2518）

static func _filter_top_goods_int(
		segs_by_good: Dictionary,
		unit_spaces: Dictionary,
		good_curve_meta: Dictionary,
		good_rem_orders: Dictionary,
		max_goods: int) -> void:
	## 依單位艙容邊際淨利（最高段 y0）由高至低保留最多 max_goods 種商品，同分依 good_id 升序打破平手。
	if max_goods <= 0 or segs_by_good.size() <= max_goods:
		return
	var ranked: Array = []
	for gid_v in segs_by_good:
		var gid: String = String(gid_v)
		var slist: Array = segs_by_good[gid_v] as Array
		var best_y: int = int((slist[0] as Array)[2])
		for si in range(1, slist.size()):
			var sy: int = int((slist[si] as Array)[2])
			if sy > best_y:
				best_y = sy
		ranked.append([best_y, gid])
	ranked.sort_custom(func(a: Array, b: Array) -> bool:
		var ay: int = int(a[0])
		var by: int = int(b[0])
		if ay != by:
			return ay > by
		return String(a[1]) < String(b[1])
	)
	var keep: Dictionary = {}
	for ki in range(max_goods):
		keep[String((ranked[ki] as Array)[1])] = true
	var to_drop: Array = []
	for gid_v2 in segs_by_good:
		var gid2: String = String(gid_v2)
		if not keep.has(gid2):
			to_drop.append(gid2)
	for drop_g in to_drop:
		segs_by_good.erase(drop_g)
		unit_spaces.erase(drop_g)
		good_curve_meta.erase(drop_g)
		good_rem_orders.erase(drop_g)


static func _filter_top_goods_exact(
		segments_by_good: Dictionary,
		unit_spaces: Dictionary,
		max_goods: int) -> void:
	## 精確 BigFrac 版 top-N 貨種截斷（最高段 y0 降序，good_id 升序打破平手）。
	if max_goods <= 0 or segments_by_good.size() <= max_goods:
		return
	var ranked: Array = []
	const SEG_EXACT_Y0: int = 3  # [gid, x0, x1, y0, y1]
	for gid_v in segments_by_good:
		var gid: String = String(gid_v)
		var slist: Array = segments_by_good[gid_v] as Array
		var best_y: Array = (slist[0] as Array)[SEG_EXACT_Y0]
		for si in range(1, slist.size()):
			var sy: Array = (slist[si] as Array)[SEG_EXACT_Y0]
			if BigFrac.cmp(sy, best_y) > 0:
				best_y = sy
		ranked.append([best_y, gid])
	ranked.sort_custom(func(a: Array, b: Array) -> bool:
		var c: int = BigFrac.cmp(a[0] as Array, b[0] as Array)
		if c != 0:
			return c > 0
		return String(a[1]) < String(b[1])
	)
	var keep: Dictionary = {}
	for ki in range(max_goods):
		keep[String((ranked[ki] as Array)[1])] = true
	var to_drop: Array = []
	for gid_v2 in segments_by_good:
		var gid2: String = String(gid_v2)
		if not keep.has(gid2):
			to_drop.append(gid2)
	for drop_g in to_drop:
		segments_by_good.erase(drop_g)
		unit_spaces.erase(drop_g)


## 規劃單條 A -> B 航線之最佳混裝載貨方案與評分。
static func plan_trade_route(params: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var origin_intel: TraderIntel.CityMarketIntel = params["origin_intel"]
	var dest_intel: TraderIntel.CityMarketIntel = params["dest_intel"]
	var travel_ticks: int = int(params["travel_ticks"])
	var port_min_stay_ticks: int = int(params.get("port_min_stay_ticks", 0))
	var ticks_per_day: int = int(params.get("ticks_per_day", DEFAULT_TICKS_PER_DAY))
	var projection_ticks: Variant = params.get("projection_ticks", null)
	var dest_lighterage_extra_ticks: int = int(params.get("dest_lighterage_extra_ticks", 0))
	var dest_lighterage_fee_raw: int = int(params.get("dest_lighterage_fee_raw", 0))
	var max_goods_per_dispatch: int = maxi(0, int(params.get("max_goods_per_dispatch", 0)))

	if travel_ticks < MIN_TRAVEL_TICKS or port_min_stay_ticks < 0 or ticks_per_day < 1:
		return _err(ERR_VALUE)
	if projection_ticks != null and int(projection_ticks) < 0:
		return _err(ERR_VALUE)
	if dest_lighterage_extra_ticks < 0 or dest_lighterage_fee_raw < 0:
		return _err(ERR_VALUE)

	var remaining_cargo_space_bf: Array = TraderIntel.parse_big_frac(params["remaining_cargo_space"])
	var default_space_bf: Array = TraderIntel.parse_big_frac(params["default_good_cargo_space"])
	if remaining_cargo_space_bf.is_empty() or default_space_bf.is_empty():
		return _err(Int128Math.take_error())

	var available_cash_raw: int = int(params["available_cash_raw"])
	var unlimited_cash: bool = bool(params["unlimited_cash"])
	var per_good_spaces: Variant = params.get("per_good_spaces", null)
	var leftover_goods: Variant = params.get("leftover_goods", null)
	var config: Dictionary = params["config"]

	var qty_scale: int = origin_intel.qty_scale
	var money_scale: int = origin_intel.money_scale
	var zero_bf: Array = BigFrac.zero()
	var one_bf: Array = BigFrac.one()

	var proj_ratio: Array = config["voyage_consumption_projection_ratio"]
	if BigFrac.sign_of(proj_ratio) > 0:
		var proj_t: int = travel_ticks if projection_ticks == null else int(projection_ticks)
		dest_intel = project_dest_intel_for_voyage(dest_intel, proj_t, ticks_per_day, proj_ratio)

	# Step A：評估既有剩貨帶往目的港 B 相較原地處分之淨增值
	var leftover_gain_raw: int = 0
	var leftover_base_raw: int = 0
	var leftover_sell_net_raw: int = 0
	var dest_stock_offsets: Dictionary = {}

	if leftover_goods != null and (leftover_goods is Dictionary) and not (leftover_goods as Dictionary).is_empty():
		var lg: Dictionary = leftover_goods
		var tau_dest: Array = dest_intel.trade_tax_rate
		var k_sell_dest: Array = dest_intel.k_sell
		var lg_keys: Array = lg.keys()
		lg_keys.sort()
		for gid_v in lg_keys:
			var gid: String = String(gid_v)
			var item: Dictionary = lg[gid_v]
			var qty_l_raw: int = int(item["qty_raw"])
			if qty_l_raw <= 0:
				continue
			var avg_cost_bf: Array = TraderIntel.parse_big_frac(item["avg_cost"])
			var hops_held: int = int(item["hops_held"])
			var next_hops: int = hops_held + 1
			var discount: Array = BigFrac.mul(BigFrac.from_int(maxi(0, next_hops - 1)), config["hop_discount_step"])
			var floor_ratio: Array = BigFrac.max_val(config["min_discount_floor_ratio"], BigFrac.sub(one_bf, discount))
			var min_net_price: Array = BigFrac.mul(avg_cost_bf, floor_ratio)
			if BigFrac.cmp(tau_dest, one_bf) >= 0 or BigFrac.sign_of(k_sell_dest) <= 0:
				continue
			var min_mkt_price: Array = BigFrac.div(min_net_price, k_sell_dest)
			var qs_r: Dictionary = max_sell_qty_for_intel(dest_intel, gid, min_mkt_price, qty_l_raw)
			if not qs_r.get("ok", false):
				return qs_r
			var q_sell_raw: int = int(qs_r["qty_raw"])
			if q_sell_raw <= 0:
				continue
			var dest_sell_r: Dictionary = dest_intel.quote_sell_net(gid, q_sell_raw)
			if not dest_sell_r.get("ok", false):
				return dest_sell_r
			var dest_net_raw: int = int(dest_sell_r["net_proceeds_raw"])
			var dest_net_bf: Array = BigFrac.make_ints(dest_net_raw, money_scale)
			var req_net_bf: Array = BigFrac.mul(BigFrac.make_ints(q_sell_raw, qty_scale), min_net_price)
			if BigFrac.cmp(dest_net_bf, req_net_bf) < 0:
				continue
			var orig_sell_r: Dictionary = origin_intel.quote_sell_net(gid, q_sell_raw)
			if not orig_sell_r.get("ok", false):
				return orig_sell_r
			var orig_net_raw: int = int(orig_sell_r["net_proceeds_raw"])
			if dest_net_raw > orig_net_raw:
				leftover_gain_raw += dest_net_raw - orig_net_raw
				leftover_base_raw += orig_net_raw
				leftover_sell_net_raw += dest_net_raw
				dest_stock_offsets[gid] = q_sell_raw

	var dest_intel_for_new: TraderIntel.CityMarketIntel = (
		dest_intel if dest_stock_offsets.is_empty() else dest_intel.with_consumed_self_sale(dest_stock_offsets)
	)

	var quick_rejects: int = 0
	var chosen_qtys: Dictionary = {}
	var used_fast_int_alloc: bool = (
		bool(config.get("perf_enabled", false))
		and bool(config.get("perf_enable_fast_candidate_pruning", false))
		and BigFrac.sign_of(remaining_cargo_space_bf) > 0
		and (unlimited_cash or available_cash_raw > 0)
	)
	if used_fast_int_alloc:
		var sp_scale_bf: Array = BigFrac.from_int(SCREEN_SPACE_SCALE)
		var rem_sp_micro: int = BigFrac.floor_int(BigFrac.mul(remaining_cargo_space_bf, sp_scale_bf))
		var def_sp_micro: int = BigFrac.floor_int(BigFrac.mul(default_space_bf, sp_scale_bf))
		var pg_micro: Dictionary = {}
		if per_good_spaces is Dictionary:
			for pg_k in (per_good_spaces as Dictionary):
				var pg_bf: Array = TraderIntel.parse_big_frac((per_good_spaces as Dictionary)[pg_k])
				if not pg_bf.is_empty():
					pg_micro[String(pg_k)] = BigFrac.floor_int(BigFrac.mul(pg_bf, sp_scale_bf))
		var fast_scr: Dictionary = fast_screen_route_int_direct(
			origin_intel, dest_intel_for_new, rem_sp_micro, available_cash_raw,
			unlimited_cash, pg_micro, def_sp_micro, null, config, 0, true, max_goods_per_dispatch)
		quick_rejects = int(fast_scr.get("quick_rejects", 0))
		chosen_qtys = (fast_scr.get("est_buy_qty_raw", {}) as Dictionary).duplicate()
		if not unlimited_cash and not chosen_qtys.is_empty():
			var fq_keys: Array = chosen_qtys.keys()
			fq_keys.sort()
			var tot_c_chk: int = 0
			var c_by_g: Dictionary = {}
			for fg in fq_keys:
				var q_fg: int = int(chosen_qtys[fg])
				if q_fg <= 0:
					chosen_qtys.erase(fg)
					continue
				var qbr: Dictionary = origin_intel.quote_buy_total(String(fg), q_fg)
				if bool(qbr.get("ok", false)):
					var cfg_raw: int = int(qbr["total_cost_raw"])
					c_by_g[fg] = cfg_raw
					tot_c_chk += cfg_raw
			if tot_c_chk > available_cash_raw:
				for fg in fq_keys:
					if tot_c_chk <= available_cash_raw:
						break
					if not chosen_qtys.has(fg):
						continue
					var cur_q_fg: int = int(chosen_qtys[fg])
					var old_cg: int = int(c_by_g.get(fg, 0))
					var excess: int = tot_c_chk - available_cash_raw
					var lo_fg: int = 0
					var hi_fg: int = cur_q_fg - 1
					var keep_fg: int = 0
					var keep_cg: int = 0
					var target_cg: int = maxi(0, old_cg - excess)
					while lo_fg <= hi_fg:
						var mid_fg: int = lo_fg + ((hi_fg - lo_fg) >> 1)
						if mid_fg == 0:
							keep_fg = 0
							keep_cg = 0
							lo_fg = 1
							continue
						var m_r: Dictionary = origin_intel.quote_buy_total(String(fg), mid_fg)
						var m_c: int = int(m_r.get("total_cost_raw", old_cg + 1)) if bool(m_r.get("ok", false)) else (old_cg + 1)
						if m_c <= target_cg:
							keep_fg = mid_fg
							keep_cg = m_c
							lo_fg = mid_fg + 1
						else:
							hi_fg = mid_fg - 1
					tot_c_chk = tot_c_chk - old_cg + keep_cg
					if keep_fg > 0:
						chosen_qtys[fg] = keep_fg
					else:
						chosen_qtys.erase(fg)
	else:
		# Step B：蒐集各貨從 A -> B 之邊際淨利線段
		var candidate_goods: PackedStringArray = origin_intel.list_tradable_goods()
		var segments_by_good: Dictionary = {}
		var unit_spaces: Dictionary = {}

		if BigFrac.sign_of(remaining_cargo_space_bf) > 0:
			for gid in candidate_goods:
				var unit_sp: Array = _resolve_unit_space_big(gid, per_good_spaces, default_space_bf)
				if unit_sp.is_empty():
					return _err(Int128Math.take_error())
				var max_qty_for_sp: Array = (
					remaining_cargo_space_bf if _is_big_one(unit_sp) else BigFrac.div(remaining_cargo_space_bf, unit_sp)
				)
				var seg_r: Dictionary = build_good_marginal_segments(
					origin_intel, dest_intel_for_new, gid, 0, max_qty_for_sp, unit_sp)
				if not seg_r.get("ok", false):
					return seg_r
				if bool(seg_r["was_quick_rejected"]):
					quick_rejects += 1
				elif not (seg_r["segments"] as Array).is_empty():
					segments_by_good[gid] = seg_r["segments"]
					unit_spaces[gid] = unit_sp

		# Step C：純艙位限制下之精確水平線掃描混裝
		_filter_top_goods_exact(segments_by_good, unit_spaces, max_goods_per_dispatch)
		var active_arr: Array = segments_by_good.keys()
		active_arr.sort()
		var active_goods: PackedStringArray = PackedStringArray(active_arr)
		var wf_res: Dictionary = waterfill_space_trajectory(active_goods, segments_by_good, remaining_cargo_space_bf)
		var alloc_space: Dictionary = wf_res["alloc"]
		var snapshots: Array = wf_res["snapshots"]
		chosen_qtys = _alloc_to_quantities_raw(active_goods, alloc_space, unit_spaces, qty_scale)

		# Step D：若不允許透支買貨，沿最優邊際路徑精確縮放並分配餘額
		if not unlimited_cash and not chosen_qtys.is_empty():
			if available_cash_raw <= 0:
				chosen_qtys = {}
			else:
				var buy_quote_cache: Dictionary = {}
				var full_cost_r: Dictionary = _total_buy_cost_raw(origin_intel, chosen_qtys, buy_quote_cache)
				if not full_cost_r.get("ok", false):
					return full_cost_r
				if int(full_cost_r["total"]) > available_cash_raw and snapshots.size() >= 2:
					var cross_idx: int = snapshots.size() - 2
					var prev_qtys: Dictionary = {}
					var s_lo: int = 0
					var s_hi: int = snapshots.size() - 2
					while s_lo <= s_hi:
						var s_mid: int = s_lo + ((s_hi - s_lo) >> 1)
						var qtys_next: Dictionary = _alloc_to_quantities_raw(
							active_goods, snapshots[s_mid + 1], unit_spaces, qty_scale)
						var cost_r: Dictionary = _total_buy_cost_raw(origin_intel, qtys_next, buy_quote_cache)
						if not cost_r.get("ok", false):
							return cost_r
						if int(cost_r["total"]) > available_cash_raw:
							cross_idx = s_mid
							s_hi = s_mid - 1
						else:
							prev_qtys = qtys_next
							s_lo = s_mid + 1

					var snap_lo: Dictionary = snapshots[cross_idx]
					var snap_hi: Dictionary = snapshots[cross_idx + 1]
					var step_max: int = STEP_SENTINEL_ONE
					var qs_bf: Array = BigFrac.from_int(qty_scale)
					for gid in active_goods:
						var diff_sp: Array = BigFrac.sub(snap_hi.get(gid, zero_bf), snap_lo.get(gid, zero_bf))
						if BigFrac.sign_of(diff_sp) > 0:
							step_max += BigFrac.ceil_int(BigFrac.div(BigFrac.mul(diff_sp, qs_bf), unit_spaces[gid]))

					var best_qtys: Dictionary = prev_qtys
					var last_eval_qtys: Dictionary = prev_qtys
					var last_eval_ok: bool = true
					var lo: int = 0
					var hi: int = step_max
					while lo <= hi:
						var mid: int = lo + ((hi - lo) >> 1)
						var t_bf: Array = BigFrac.make_ints(mid, step_max)
						var interp: Dictionary = {}
						for gid in active_goods:
							var s0: Array = snap_lo.get(gid, zero_bf)
							var s1: Array = snap_hi.get(gid, zero_bf)
							interp[gid] = BigFrac.add(s0, BigFrac.mul(BigFrac.sub(s1, s0), t_bf))
						var cand_qtys: Dictionary = _alloc_to_quantities_raw(active_goods, interp, unit_spaces, qty_scale)
						var fits: bool
						if cand_qtys == last_eval_qtys:
							fits = last_eval_ok
						else:
							var c_r: Dictionary = _total_buy_cost_raw(origin_intel, cand_qtys, buy_quote_cache)
							if not c_r.get("ok", false):
								return c_r
							fits = int(c_r["total"]) <= available_cash_raw
							last_eval_qtys = cand_qtys
							last_eval_ok = fits
						if fits:
							best_qtys = cand_qtys
							lo = mid + 1
						else:
							hi = mid - 1

					chosen_qtys = best_qtys.duplicate()
					var used_r: Dictionary = _total_buy_cost_raw(origin_intel, chosen_qtys, buy_quote_cache)
					if not used_r.get("ok", false):
						return used_r
					var rem_cash_raw: int = maxi(0, available_cash_raw - int(used_r["total"]))
					var used_sp: Array = zero_bf
					for g_v in chosen_qtys:
						var gs: String = String(g_v)
						used_sp = BigFrac.add(used_sp, BigFrac.mul(
							BigFrac.make_ints(int(chosen_qtys[g_v]), qty_scale), unit_spaces[gs]))
					var rem_sp: Array = BigFrac.max_val(zero_bf, BigFrac.sub(remaining_cargo_space_bf, used_sp))

					if rem_cash_raw > 0 and BigFrac.sign_of(rem_sp) > 0:
						var ranked: Array = []
						for gid in active_goods:
							var segs: Array = segments_by_good[gid]
							var u_sp: Array = unit_spaces[gid]
							var x1: Array = segs[segs.size() - 1][2]
							var seg_max_raw: int = 0
							if BigFrac.sign_of(x1) > 0:
								seg_max_raw = BigFrac.floor_int(BigFrac.div(BigFrac.mul(x1, qs_bf), u_sp))
							var cur_raw: int = int(chosen_qtys.get(gid, 0))
							if cur_raw >= seg_max_raw:
								continue
							var marg: Array = _current_good_marginal_per_space(
								origin_intel, dest_intel_for_new, gid, cur_raw, 0, u_sp)
							if BigFrac.sign_of(marg) > 0:
								ranked.append([marg, gid])
						ranked.sort_custom(func(a: Array, b: Array) -> bool:
							var c: int = BigFrac.cmp(a[0], b[0])
							if c != 0:
								return c > 0
							return String(a[1]) < String(b[1]))

						for r_item in ranked:
							if rem_cash_raw <= 0 or BigFrac.sign_of(rem_sp) <= 0:
								break
							var rgid: String = String(r_item[1])
							var rsegs: Array = segments_by_good[rgid]
							var ru_sp: Array = unit_spaces[rgid]
							var rx1: Array = rsegs[rsegs.size() - 1][2]
							var rseg_max_raw: int = 0
							if BigFrac.sign_of(rx1) > 0:
								rseg_max_raw = BigFrac.floor_int(BigFrac.div(BigFrac.mul(rx1, qs_bf), ru_sp))
							var rcur_raw: int = int(chosen_qtys.get(rgid, 0))
							var rspace_cap_raw: int = 0
							if BigFrac.sign_of(rem_sp) > 0:
								rspace_cap_raw = BigFrac.floor_int(BigFrac.div(BigFrac.mul(rem_sp, qs_bf), ru_sp))
							var rextra_cap_raw: int = mini(rseg_max_raw - rcur_raw, rspace_cap_raw)
							if rextra_cap_raw <= 0:
								continue
							var rprev_buy: int = 0
							if rcur_raw > 0:
								var pb_r: Dictionary = origin_intel.quote_buy_total(rgid, rcur_raw)
								rprev_buy = int(pb_r["total_cost_raw"])
							var rmax_total: int = mini(origin_intel.stock_of(rgid), rcur_raw + rextra_cap_raw)
							if rmax_total <= rcur_raw:
								continue
							var b_lo: int = rcur_raw
							var b_hi: int = rmax_total
							while b_lo < b_hi:
								var b_mid: int = b_lo + ((b_hi - b_lo + BINARY_SEARCH_ROUND_UP) >> 1)
								var cb_r: Dictionary = origin_intel.quote_buy_total(rgid, b_mid)
								if int(cb_r["total_cost_raw"]) - rprev_buy <= rem_cash_raw:
									b_lo = b_mid
								else:
									b_hi = b_mid - 1
							b_lo = (b_lo / qty_scale) * qty_scale
							if b_lo > rcur_raw:
								var new_buy: int = int(origin_intel.quote_buy_total(rgid, b_lo)["total_cost_raw"])
								var new_sell: int = int(dest_intel_for_new.quote_sell_net(rgid, b_lo)["net_proceeds_raw"])
								var old_sell: int = int(dest_intel_for_new.quote_sell_net(rgid, rcur_raw)["net_proceeds_raw"]) if rcur_raw > 0 else 0
								if (new_sell - new_buy) > (old_sell - rprev_buy):
									var added_raw: int = b_lo - rcur_raw
									var added_sp: Array = BigFrac.mul(BigFrac.make_ints(added_raw, qty_scale), ru_sp)
									rem_cash_raw -= new_buy - rprev_buy
									rem_sp = BigFrac.max_val(zero_bf, BigFrac.sub(rem_sp, added_sp))
									chosen_qtys[rgid] = b_lo

	# Step E：逐項精確雙端積分驗證真實淨利與出航門檻檢查
	var verified_buys: Array = []
	var new_buy_cost_raw: int = 0
	var new_profit_raw: int = 0
	var chosen_keys: Array = chosen_qtys.keys()
	chosen_keys.sort()
	for gid_v in chosen_keys:
		var gid: String = String(gid_v)
		var qty_raw: int = int(chosen_qtys[gid_v])
		if qty_raw <= 0:
			continue
		var bt_r: Dictionary = origin_intel.quote_buy_total(gid, qty_raw)
		var sn_r: Dictionary = dest_intel_for_new.quote_sell_net(gid, qty_raw)
		var bt_raw: int = int(bt_r["total_cost_raw"])
		var sn_raw: int = int(sn_r["net_proceeds_raw"])
		var good_profit_raw: int = sn_raw - bt_raw
		if good_profit_raw > 0:
			verified_buys.append([gid, qty_raw])
			new_buy_cost_raw += bt_raw
			new_profit_raw += good_profit_raw

	var total_net_gain_raw: int = new_profit_raw + leftover_gain_raw
	var total_capital_base_raw: int = new_buy_cost_raw + leftover_base_raw
	var lt_fee: int = maxi(0, dest_lighterage_fee_raw)
	var effective_net_gain_raw: int = total_net_gain_raw - lt_fee
	var eff_gain_bf: Array = BigFrac.make_ints(effective_net_gain_raw, money_scale)
	var cap_base_bf: Array = BigFrac.make_ints(total_capital_base_raw, money_scale)

	var roi_ok: bool = (
		total_capital_base_raw == 0
		or BigFrac.cmp(eff_gain_bf, BigFrac.mul(cap_base_bf, config["min_dispatch_roi"])) >= 0
	)
	var qualifies: bool = (
		effective_net_gain_raw > 0
		and BigFrac.cmp(eff_gain_bf, config["min_dispatch_profit"]) >= 0
		and roi_ok
	)
	var extra_stay_lt: int = maxi(0, dest_lighterage_extra_ticks)
	var score_denom: int = (
		travel_ticks + port_min_stay_ticks + extra_stay_lt
		if bool(config["include_port_stay_in_score"])
		else travel_ticks + extra_stay_lt
	)
	var score: Array = BigFrac.div(eff_gain_bf, BigFrac.from_int(score_denom)) if qualifies else zero_bf
	if qualifies and not verified_buys.is_empty():
		var route_prio_mult: Array = one_bf
		var ord_mult_cfg: Array = TraderIntel.parse_big_frac(config.get("shipbuilding_ordnance_urgent_priority_mult", BigFrac.one()))
		var glut_mult_cfg: Array = TraderIntel.parse_big_frac(config.get("band4_glut_export_priority_mult", BigFrac.one()))
		var dest_ord_goods: Variant = params.get("dest_ordnance_urgent_goods", null)
		var dest_ord_map: Dictionary = (dest_ord_goods as Dictionary) if dest_ord_goods is Dictionary else {}
		if not ord_mult_cfg.is_empty() and BigFrac.cmp(ord_mult_cfg, one_bf) > 0:
			for vb in verified_buys:
				var vgid: String = String((vb as Array)[0])
				if vgid == "cannons" or vgid == "weapons":
					var matched_ord: bool = dest_ord_map.has(vgid)
					if not matched_ord:
						for do_v in dest_intel_for_new.buy_orders_of(vgid):
							if do_v is Dictionary and String((do_v as Dictionary).get("purpose", "")) == "shipbuilding":
								matched_ord = true
								break
					if matched_ord:
						if BigFrac.cmp(ord_mult_cfg, route_prio_mult) > 0:
							route_prio_mult = ord_mult_cfg
						break
		if not glut_mult_cfg.is_empty() and BigFrac.cmp(glut_mult_cfg, route_prio_mult) > 0:
			for vb in verified_buys:
				var ogid: String = String((vb as Array)[0])
				var o_band: int
				if origin_intel.is_five_band:
					var o_daily: Array = origin_intel.consumption_of(ogid)
					if BigFrac.sign_of(o_daily) <= 0:
						o_band = Pricing.BAND_4_GLUT
					else:
						var o_days: Array = BigFrac.div(BigFrac.make_ints(origin_intel.stock_of(ogid), qty_scale), o_daily)
						o_band = int(origin_intel.price_model.call("band_at_days_big", ogid, o_days, origin_intel.is_specialty(ogid)))
				else:
					o_band = int(origin_intel.price_model.call(
						"band_at", ogid, origin_intel.stock_of(ogid), origin_intel.consumption_if_of(ogid), origin_intel.is_specialty(ogid)))
				if o_band == Pricing.BAND_4_GLUT:
					route_prio_mult = glut_mult_cfg
					break
		if BigFrac.cmp(route_prio_mult, one_bf) > 0:
			score = BigFrac.mul(score, route_prio_mult)

	var sold_list: Array = []
	var sold_keys: Array = dest_stock_offsets.keys()
	sold_keys.sort()
	for sgid in sold_keys:
		sold_list.append([String(sgid), int(dest_stock_offsets[sgid])])

	return {
		"ok": true,
		"plan": {
			"origin_port_id": origin_intel.city_id,
			"destination_port_id": dest_intel.city_id,
			"travel_ticks": travel_ticks,
			"buy_quantities": verified_buys,
			"expected_new_buy_cost_raw": new_buy_cost_raw,
			"expected_new_profit_raw": new_profit_raw,
			"expected_leftover_gain_raw": leftover_gain_raw,
			"expected_net_profit_raw": total_net_gain_raw,
			"score_per_tick": score if effective_net_gain_raw > 0 else zero_bf,
			"qualifies": qualifies,
			"quick_rejects": quick_rejects,
			"dest_leftover_sold": sold_list,
			"expected_leftover_sell_net_raw": leftover_sell_net_raw,
			"expected_lighterage_fee_raw": lt_fee,
			"expected_lighterage_extra_ticks": extra_stay_lt,
		},
	}


# ---------------------------------------------------------------- 在途淨耗與同業主預留投射（L3376-L3584）

static func clone_intel_with_stock_deltas(
		intel: TraderIntel.CityMarketIntel,
		deltas_raw: Dictionary) -> TraderIntel.CityMarketIntel:
	if deltas_raw.is_empty():
		return intel
	var new_stocks: Dictionary = intel.stocks_by_good.duplicate()
	var changed: bool = false
	var same_keys: bool = true
	for gid_v in deltas_raw:
		var gid: String = String(gid_v)
		var delta: int = int(deltas_raw[gid_v])
		if delta == 0:
			continue
		var had_old: bool = new_stocks.has(gid)
		var cur_raw: int = int(new_stocks.get(gid, 0))
		var nxt_raw: int = maxi(0, cur_raw + delta)
		if nxt_raw != cur_raw:
			if not had_old:
				same_keys = false
			new_stocks[gid] = nxt_raw
			changed = true
	if not changed:
		return intel
	return TraderIntel.CityMarketIntel.from_derived(
		intel, new_stocks, intel.buy_orders_by_good, intel.is_unknown_fallback, same_keys, true)


static func project_dest_intel_for_voyage(
		dest_intel: TraderIntel.CityMarketIntel,
		voyage_ticks: int,
		ticks_per_day: int,
		projection_ratio_bf: Array) -> TraderIntel.CityMarketIntel:
	if BigFrac.sign_of(projection_ratio_bf) <= 0 or voyage_ticks <= 0 or ticks_per_day <= 0:
		return dest_intel
	var scale_bf: Array = BigFrac.mul(
		BigFrac.make_ints(voyage_ticks * dest_intel.qty_scale, ticks_per_day),
		projection_ratio_bf)
	var deltas: Dictionary = {}
	for gid in dest_intel.list_tradable_goods():
		var net_dd: Array = dest_intel.net_daily_drawdown_of(gid)
		if BigFrac.sign_of(net_dd) <= 0:
			continue
		var draw_raw: int = BigFrac.floor_int(BigFrac.mul(net_dd, scale_bf))
		if draw_raw > 0:
			deltas[gid] = -draw_raw
	if deltas.is_empty():
		return dest_intel
	return clone_intel_with_stock_deltas(dest_intel, deltas)


static func has_urgent_band_at_dest(
		dest_intel: TraderIntel.CityMarketIntel,
		good_ids: Array,
		voyage_days_v: Variant = null) -> bool:
	var voyage_days_bf: Array = BigFrac.zero() if voyage_days_v == null else TraderIntel.parse_big_frac(voyage_days_v)
	var has_voyage: bool = BigFrac.sign_of(voyage_days_bf) > 0
	var scale_bf: Array = BigFrac.mul(voyage_days_bf, BigFrac.from_int(dest_intel.qty_scale)) if has_voyage else BigFrac.zero()
	for gid_v in good_ids:
		var gid: String = String(gid_v)
		var stock_raw: int = dest_intel.stock_of(gid)
		if has_voyage:
			var net_dd: Array = dest_intel.net_daily_drawdown_of(gid)
			if BigFrac.sign_of(net_dd) > 0:
				var draw_raw: int = BigFrac.floor_int(BigFrac.mul(net_dd, scale_bf))
				if draw_raw > 0:
					stock_raw = maxi(0, stock_raw - draw_raw)
		var band: int
		if dest_intel.is_five_band:
			var daily_bf: Array = dest_intel.consumption_of(gid)
			if BigFrac.sign_of(daily_bf) <= 0:
				band = Pricing.BAND_4_GLUT
			else:
				var days_bf: Array = BigFrac.div(BigFrac.make_ints(stock_raw, dest_intel.qty_scale), daily_bf)
				band = int(dest_intel.price_model.call("band_at_days_big", gid, days_bf, dest_intel.is_specialty(gid)))
		else:
			band = int(dest_intel.price_model.call(
				"band_at", gid, stock_raw, dest_intel.consumption_if_of(gid), dest_intel.is_specialty(gid)))
		if band == Pricing.BAND_0_CRITICAL or band == Pricing.BAND_1_SHORTAGE:
			return true
	return false


static func _add_delta(delta_map: Dictionary, city_id: String, good_id: String, delta_raw: int) -> void:
	if delta_raw == 0:
		return
	if not delta_map.has(city_id):
		delta_map[city_id] = {}
	var inner: Dictionary = delta_map[city_id]
	inner[good_id] = int(inner.get(good_id, 0)) + delta_raw


## 產生 {sell_intel, future_buy_intel} 供防扎堆與防同城撞單評估（對應 _build_projected_intel_maps L3471-L3583）。
static func build_projected_intel_maps(
		fleets: Array,
		raw_intel: Dictionary,
		exclude_fleet_id: String,
		config: Dictionary,
		planned_returns: Dictionary,
		planned_reposition_buys: Variant = null,
		owner_account_ref: Variant = null) -> Dictionary:
	var in_transit_ratio: Array = config["in_transit_cargo_discount_ratio"]
	var ret_ratio: Array = config["planned_return_reservation_ratio"]
	var repo_res_ratio: Array = config["reposition_origin_reservation_ratio"]
	if BigFrac.is_zero(in_transit_ratio) and BigFrac.is_zero(ret_ratio) and BigFrac.is_zero(repo_res_ratio):
		return {
			"sell_intel": raw_intel.duplicate(),
			"future_buy_intel": raw_intel.duplicate(),
		}

	var has_in_transit: bool = BigFrac.sign_of(in_transit_ratio) > 0
	var it_if: PackedInt64Array = TraderIntel.big_frac_to_intfrac_or_empty(in_transit_ratio)
	var has_ret: bool = BigFrac.sign_of(ret_ratio) > 0
	var ret_if: PackedInt64Array = TraderIntel.big_frac_to_intfrac_or_empty(ret_ratio)
	var has_repo_res: bool = BigFrac.sign_of(repo_res_ratio) > 0 and planned_reposition_buys != null
	var repo_if: PackedInt64Array = TraderIntel.big_frac_to_intfrac_or_empty(repo_res_ratio)
	var same_owner_only: bool = bool(config["same_owner_reservation_only"])

	var sell_deltas: Dictionary = {}
	var future_buy_deltas: Dictionary = {}

	for other_v in fleets:
		var other: Fleet.FleetInstance = other_v
		if other.fleet_id == exclude_fleet_id:
			continue
		if String(other.owner_account_ref[0]) != TRADER_ACCOUNT_TYPE:
			continue
		if same_owner_only and owner_account_ref != null and not _acct_eq(other.owner_account_ref, owner_account_ref):
			continue

		if has_in_transit and other.status == Fleet.STATUS_SAILING and other.voyage != null:
			var dest_id: String = String((other.voyage as Dictionary)["route"]["destination"])
			for gid in other.cargo_hold.list_active_goods():
				var qty_raw: int = other.cargo_hold.quantity_of(gid)
				if qty_raw <= 0:
					continue
				var add_raw: int = (
					Int128Math.mul_div_floor(qty_raw, it_if[0], it_if[1])
					if not it_if.is_empty()
					else BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(qty_raw), in_transit_ratio))
				)
				_add_delta(sell_deltas, dest_id, gid, add_raw)

		if has_ret and planned_returns.has(other.fleet_id):
			var pr: Array = planned_returns[other.fleet_id]
			var ret_home_id: String = String(pr[0])
			var ret_dest_id: String = String(pr[1])
			var ret_qtys: Dictionary = pr[2]
			var active_for_ret: bool = (
				(other.status == Fleet.STATUS_SAILING and other.voyage != null and String((other.voyage as Dictionary)["route"]["destination"]) == ret_dest_id)
				or (other.status == Fleet.STATUS_DOCKED and String(other.current_port_id) == ret_dest_id)
			)
			if active_for_ret:
				for gid_v in ret_qtys:
					var q_ret_raw: int = int(ret_qtys[gid_v])
					var res_raw: int = (
						Int128Math.mul_div_floor(q_ret_raw, ret_if[0], ret_if[1])
						if not ret_if.is_empty()
						else BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(q_ret_raw), ret_ratio))
					)
					_add_delta(sell_deltas, ret_home_id, String(gid_v), res_raw)
					_add_delta(future_buy_deltas, ret_dest_id, String(gid_v), -res_raw)

		if has_repo_res and (planned_reposition_buys as Dictionary).has(other.fleet_id):
			var rpb: Array = (planned_reposition_buys as Dictionary)[other.fleet_id]
			var repo_sell_id: String = String(rpb[0])
			var repo_buy_id: String = String(rpb[1])
			var repo_qtys: Dictionary = rpb[2]
			var active_for_repo: bool = (
				(other.status == Fleet.STATUS_SAILING and other.voyage != null and String((other.voyage as Dictionary)["route"]["destination"]) == repo_buy_id)
				or (other.status == Fleet.STATUS_DOCKED and String(other.current_port_id) == repo_buy_id)
			)
			if active_for_repo:
				for gid_v in repo_qtys:
					var q_repo_raw: int = int(repo_qtys[gid_v])
					var res_raw2: int = (
						Int128Math.mul_div_floor(q_repo_raw, repo_if[0], repo_if[1])
						if not repo_if.is_empty()
						else BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(q_repo_raw), repo_res_ratio))
					)
					_add_delta(sell_deltas, repo_sell_id, String(gid_v), res_raw2)
					_add_delta(future_buy_deltas, repo_buy_id, String(gid_v), -res_raw2)

	var sell_intel: Dictionary = {}
	var future_buy_intel: Dictionary = {}
	for cid in raw_intel:
		var intel: TraderIntel.CityMarketIntel = raw_intel[cid]
		sell_intel[cid] = clone_intel_with_stock_deltas(intel, sell_deltas.get(cid, {}))
		future_buy_intel[cid] = clone_intel_with_stock_deltas(intel, future_buy_deltas.get(cid, {}))
	return {"sell_intel": sell_intel, "future_buy_intel": future_buy_intel}


# ---------------------------------------------------------------- 純 int64 定點快速預篩（方案 2A 效能護欄，零 float）

## 純 int64 梯形積分（回傳 money_raw）：熱迴圈零 BigInt、零 float。
static func integrate_int_knots(
		knots_s: Array,
		daily_sub: int,
		q_lo_raw: int,
		q_hi_raw: int,
		qty_scale: int,
		money_scale: int) -> int:
	if q_hi_raw <= q_lo_raw or knots_s.is_empty():
		return 0
	var last_idx: int = knots_s.size() - 1
	var floor_p_s: int = int(knots_s[last_idx][1])
	if daily_sub <= 0:
		var silver_s: int = Int128Math.mul_div_floor(q_hi_raw - q_lo_raw, floor_p_s, qty_scale)
		return Int128Math.mul_div_floor(silver_s, money_scale, SCREEN_PRICE_SCALE)

	var days_mul: int = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
	var d_lo: int = Int128Math.mul_div_floor(q_lo_raw, days_mul, daily_sub)
	var d_hi: int = Int128Math.mul_div_floor(q_hi_raw, days_mul, daily_sub)
	var area_sum: int = 0
	for idx in range(last_idx):
		var x0: int = int(knots_s[idx][0])
		var y0: int = int(knots_s[idx][1])
		var x1: int = int(knots_s[idx + 1][0])
		var y1: int = int(knots_s[idx + 1][1])
		if x1 <= d_lo:
			continue
		if x0 >= d_hi:
			break
		var l_d: int = x0 if d_lo <= x0 else d_lo
		var r_d: int = x1 if d_hi >= x1 else d_hi
		var w_d: int = r_d - l_d
		if w_d <= 0:
			continue
		var p_l: int = y0
		var p_r: int = y1
		if x1 > x0:
			var dx_k: int = x1 - x0
			var dy_k: int = y1 - y0
			if l_d > x0:
				p_l = y0 + Int128Math.mul_div_floor(dy_k, l_d - x0, dx_k)
			if r_d < x1:
				p_r = y0 + Int128Math.mul_div_floor(dy_k, r_d - x0, dx_k)
		area_sum += Int128Math.mul_div_floor(p_l + p_r, w_d, TRAPEZOID_DIVISOR)

	var last_x: int = int(knots_s[last_idx][0])
	if d_hi > last_x:
		var tl: int = last_x if d_lo <= last_x else d_lo
		var tw: int = d_hi - tl
		if tw > 0:
			area_sum += floor_p_s * tw

	if area_sum <= 0:
		return 0
	var silver_scaled: int = Int128Math.mul_div_floor(
		area_sum, daily_sub, SCREEN_DAYS_SCALE * SCREEN_RATE_EXTRA * qty_scale)
	return Int128Math.mul_div_floor(silver_scaled, money_scale, SCREEN_PRICE_SCALE)


static func _integrate_int_intel(
		intel: TraderIntel.CityMarketIntel,
		good_id: String,
		q_lo_raw: int,
		q_hi_raw: int) -> int:
	if q_hi_raw <= q_lo_raw:
		return 0
	if intel.is_five_band:
		return integrate_int_knots(
			intel.knots_int_of(good_id),
			intel.daily_sub_of(good_id),
			q_lo_raw,
			q_hi_raw,
			intel.qty_scale,
			intel.money_scale)
	var mid_px_s: int = intel.spot_price_scaled(good_id)
	var silver_s: int = Int128Math.mul_div_floor(q_hi_raw - q_lo_raw, mid_px_s, intel.qty_scale)
	return Int128Math.mul_div_floor(silver_s, intel.money_scale, SCREEN_PRICE_SCALE)


static func merge_buy_orders_with_market_int(
		knots_s: Array,
		daily_sub: int,
		base_stock_raw: int,
		orders_s: Array,
		max_total_q_raw: int) -> Dictionary:
	if max_total_q_raw <= 0 or knots_s.is_empty():
		return {"segments": [], "ord_consumed_raw": 0, "mkt_added_raw": 0}
	var last_idx: int = knots_s.size() - 1
	var floor_p_s: int = int(knots_s[last_idx][1])
	var pieces: Array = []
	if daily_sub <= 0:
		pieces.append([-1, floor_p_s, floor_p_s])
	else:
		var days_mul: int = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
		var d_start: int = Int128Math.mul_div_floor(base_stock_raw, days_mul, daily_sub)
		for idx in range(last_idx):
			var xa: int = int(knots_s[idx][0])
			var ya: int = int(knots_s[idx][1])
			var xb: int = int(knots_s[idx + 1][0])
			var yb: int = int(knots_s[idx + 1][1])
			if xb <= d_start:
				continue
			var left_d: int = xa if d_start <= xa else d_start
			var left_p: int = ya
			if left_d != xa and xb > xa:
				left_p = ya + Int128Math.mul_div_floor(yb - ya, left_d - xa, xb - xa)
			var dx_raw: int = Int128Math.mul_div_floor(xb - left_d, daily_sub, days_mul)
			if dx_raw > 0:
				pieces.append([dx_raw, left_p, yb])
		pieces.append([-1, floor_p_s, floor_p_s])

	var segments: Array = []
	var q_cur: int = 0
	var ord_consumed: int = 0
	var mkt_added: int = 0
	var ord_idx: int = 0
	var mkt_idx: int = 0
	var rem_dx: int = int(pieces[0][0])
	var mkt_p0: int = int(pieces[0][1])
	var mkt_p1: int = int(pieces[0][2])

	while q_cur < max_total_q_raw:
		var need: int = max_total_q_raw - q_cur
		var has_ord: bool = ord_idx < orders_s.size()
		var ord_px: int = int(orders_s[ord_idx][1]) if has_ord else -1
		if has_ord and ord_px >= mkt_p0:
			var ord_rem: int = int(orders_s[ord_idx][0])
			var take_q: int = ord_rem if ord_rem <= need else need
			if take_q > 0:
				segments.append([q_cur, q_cur + take_q, ord_px, ord_px])
				q_cur += take_q
				ord_consumed += take_q
			ord_idx += 1
			continue
		if rem_dx < 0:
			segments.append([q_cur, max_total_q_raw, mkt_p0, mkt_p0])
			mkt_added += need
			q_cur = max_total_q_raw
			break
		if has_ord and mkt_p1 < ord_px and ord_px < mkt_p0:
			var split_dx: int = Int128Math.mul_div_floor(rem_dx, mkt_p0 - ord_px, mkt_p0 - mkt_p1)
			var take_q2: int = split_dx if split_dx <= need else need
			if take_q2 > 0:
				var end_p2: int = ord_px if take_q2 == split_dx else mkt_p0 - Int128Math.mul_div_floor(mkt_p0 - mkt_p1, take_q2, rem_dx)
				segments.append([q_cur, q_cur + take_q2, mkt_p0, end_p2])
				q_cur += take_q2
				mkt_added += take_q2
				rem_dx -= take_q2
				mkt_p0 = end_p2
			else:
				mkt_p0 = ord_px
			if rem_dx <= 0:
				mkt_idx += 1
				rem_dx = int(pieces[mkt_idx][0])
				mkt_p0 = int(pieces[mkt_idx][1])
				mkt_p1 = int(pieces[mkt_idx][2])
		else:
			var take_q3: int = rem_dx if rem_dx <= need else need
			if take_q3 > 0:
				var end_p3: int = mkt_p1 if take_q3 == rem_dx else mkt_p0 - Int128Math.mul_div_floor(mkt_p0 - mkt_p1, take_q3, rem_dx)
				segments.append([q_cur, q_cur + take_q3, mkt_p0, end_p3])
				q_cur += take_q3
				mkt_added += take_q3
				rem_dx -= take_q3
				if rem_dx <= 0:
					mkt_idx += 1
					rem_dx = int(pieces[mkt_idx][0])
					mkt_p0 = int(pieces[mkt_idx][1])
					mkt_p1 = int(pieces[mkt_idx][2])
				else:
					mkt_p0 = end_p3
			else:
				mkt_idx += 1
				rem_dx = int(pieces[mkt_idx][0])
				mkt_p0 = int(pieces[mkt_idx][1])
				mkt_p1 = int(pieces[mkt_idx][2])

	return {
		"segments": segments,
		"ord_consumed_raw": ord_consumed,
		"mkt_added_raw": mkt_added,
	}


static func _integrate_merged_int_money(segs: Array, qty_scale: int, money_scale: int) -> int:
	var silver_s: int = 0
	for seg in segs:
		var q0: int = int(seg[0])
		var q1: int = int(seg[1])
		var p0: int = int(seg[2])
		var p1: int = int(seg[3])
		if q1 > q0:
			var mid_p: int = (p0 + p1) / TRAPEZOID_DIVISOR
			silver_s += Int128Math.mul_div_floor(q1 - q0, mid_p, qty_scale)
	return Int128Math.mul_div_floor(silver_s, money_scale, SCREEN_PRICE_SCALE)


static func max_sell_int(
		intel: TraderIntel.CityMarketIntel,
		good_id: String,
		min_mkt_price_s: int,
		max_qty_raw: int,
		stock_override_raw: int = -1) -> int:
	if max_qty_raw <= 0:
		return 0
	var ord_cap_raw: int = 0
	var orders_s: Array = intel.buy_orders_scaled_of(good_id)
	for o in orders_s:
		if int(o[1]) >= min_mkt_price_s:
			ord_cap_raw += int(o[0])
			if ord_cap_raw >= max_qty_raw:
				return max_qty_raw
	var sb_raw: int = stock_override_raw if stock_override_raw >= 0 else intel.stock_of(good_id)
	var daily_sub: int = intel.daily_sub_of(good_id)
	if not intel.is_five_band:
		var cur_s: int = intel.spot_price_scaled(good_id)
		return max_qty_raw if cur_s >= min_mkt_price_s else mini(max_qty_raw, ord_cap_raw)
	var knots_s: Array = intel.knots_int_of(good_id)
	var last_idx: int = knots_s.size() - 1
	var y_ceil: int = int(knots_s[0][1])
	var y_floor: int = int(knots_s[last_idx][1])
	if daily_sub <= 0:
		return max_qty_raw if y_floor >= min_mkt_price_s else mini(max_qty_raw, ord_cap_raw)
	if min_mkt_price_s > y_ceil:
		return mini(max_qty_raw, ord_cap_raw)
	if min_mkt_price_s <= y_floor:
		return max_qty_raw
	var d_max_s: int = 0
	var idx: int = last_idx - 1
	while idx >= 0:
		var xa: int = int(knots_s[idx][0])
		var ya: int = int(knots_s[idx][1])
		var xb: int = int(knots_s[idx + 1][0])
		var yb: int = int(knots_s[idx + 1][1])
		if yb >= min_mkt_price_s:
			d_max_s = xb
			break
		if ya >= min_mkt_price_s:
			d_max_s = xa + Int128Math.mul_div_floor(xb - xa, ya - min_mkt_price_s, ya - yb)
			break
		idx -= 1
	var max_stock_raw: int = Int128Math.mul_div_floor(d_max_s, daily_sub, SCREEN_DAYS_SCALE * SCREEN_RATE_EXTRA)
	var mkt_cap_raw: int = maxi(0, max_stock_raw - sb_raw)
	return mini(max_qty_raw, ord_cap_raw + mkt_cap_raw)


## 純 64 位元整數定點快篩（零 float、零 BigInt 熱路徑），回傳 {est_net_profit_raw, quick_rejects, est_buy_qty_raw, est_leftover_sold_raw}。
static func fast_screen_route_int(params: Dictionary) -> Dictionary:
	return fast_screen_route_int_direct(
		params["origin_intel"],
		params["dest_intel"],
		int(params["remaining_space_micro"]),
		int(params["available_cash_raw"]),
		bool(params["unlimited_cash"]),
		params["per_good_spaces_micro"],
		int(params["default_space_micro"]),
		params.get("leftover_goods", null),
		params["config"],
		int(params.get("voyage_days_scaled", 0)),
		false,
		maxi(0, int(params.get("max_goods_per_dispatch", 0))))


static func fast_screen_route_int_direct(
		origin_intel: TraderIntel.CityMarketIntel,
		dest_intel: TraderIntel.CityMarketIntel,
		remaining_space_micro: int,
		available_cash_raw: int,
		unlimited_cash: bool,
		per_good_spaces_micro: Dictionary,
		default_space_micro: int,
		leftover_goods: Variant,
		config: Dictionary,
		voyage_days_s: int = 0,
		skip_threshold: bool = false,
		max_goods_per_dispatch: int = 0) -> Dictionary:

	var qty_scale: int = origin_intel.qty_scale
	var money_scale: int = origin_intel.money_scale
	var k_a: int = origin_intel.k_buy_scaled()
	var k_b: int = dest_intel.k_sell_scaled()
	var k_sell_a: int = origin_intel.k_sell_scaled()
	var both_five_band: bool = origin_intel.is_five_band and dest_intel.is_five_band
	var has_voyage_proj: bool = voyage_days_s > 0
	var days_mul: int = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE

	var leftover_gain_raw: int = 0
	var leftover_base_raw: int = 0
	var dest_offsets: Dictionary = {}
	var dest_mkt_offsets: Dictionary = {}
	var dest_rem_orders_s: Dictionary = {}

	if leftover_goods != null and (leftover_goods is Dictionary) and not (leftover_goods as Dictionary).is_empty() and k_b > 0:
		var lg: Dictionary = leftover_goods
		var step_s: int = int(config["_hop_discount_step_scaled"])
		var min_ratio_s: int = int(config["_min_discount_floor_scaled"])
		var lg_keys: Array = lg.keys()
		lg_keys.sort()
		for gid_v in lg_keys:
			var gid: String = String(gid_v)
			var item: Dictionary = lg[gid_v]
			var qty_l_raw: int = int(item["qty_raw"])
			if qty_l_raw <= 0:
				continue
			var avg_cost_s: int = int(item["avg_cost_scaled"])
			var next_hops: int = int(item["hops_held"]) + 1
			var floor_ratio_s: int = maxi(min_ratio_s, SCREEN_PRICE_SCALE - maxi(0, next_hops - 1) * step_s)
			var min_net_s: int = Int128Math.mul_div_floor(avg_cost_s, floor_ratio_s, SCREEN_PRICE_SCALE)
			var min_mkt_s: int = Int128Math.mul_div_floor(min_net_s, SCREEN_PRICE_SCALE, k_b)
			var sb_orig: int = dest_intel.stock_of(gid)
			var sb: int = sb_orig
			if has_voyage_proj:
				var dd_sub: int = dest_intel.drawdown_sub_of(gid)
				if dd_sub > 0:
					sb = maxi(0, sb_orig - Int128Math.mul_div_floor(dd_sub, voyage_days_s, days_mul))
			var q_sell_raw: int = max_sell_int(dest_intel, gid, min_mkt_s, qty_l_raw, sb)
			if q_sell_raw <= 0:
				continue
			var orders_s: Array = dest_intel.buy_orders_scaled_of(gid)
			var dest_gross_raw: int = 0
			var ord_cons_raw: int = 0
			var mkt_add_raw: int = q_sell_raw
			if orders_s.is_empty():
				dest_gross_raw = _integrate_int_intel(dest_intel, gid, sb, sb + q_sell_raw)
			elif dest_intel.is_five_band:
				var mr: Dictionary = merge_buy_orders_with_market_int(
					dest_intel.knots_int_of(gid), dest_intel.daily_sub_of(gid), sb, orders_s, q_sell_raw)
				dest_gross_raw = _integrate_merged_int_money(mr["segments"], qty_scale, money_scale)
				ord_cons_raw = int(mr["ord_consumed_raw"])
				mkt_add_raw = int(mr["mkt_added_raw"])
			else:
				dest_gross_raw = _integrate_int_intel(dest_intel, gid, sb, sb + q_sell_raw)
			var dest_net_raw: int = Int128Math.mul_div_floor(dest_gross_raw, k_b, SCREEN_PRICE_SCALE)
			var min_req_silver_s: int = Int128Math.mul_div_floor(q_sell_raw, min_net_s, qty_scale)
			var min_req_raw: int = Int128Math.mul_div_floor(min_req_silver_s, money_scale, SCREEN_PRICE_SCALE)
			if dest_net_raw < min_req_raw:
				continue
			var sa: int = origin_intel.stock_of(gid)
			var orig_gross_raw: int = _integrate_int_intel(origin_intel, gid, sa, sa + q_sell_raw)
			var orig_net_raw: int = Int128Math.mul_div_floor(orig_gross_raw, k_sell_a, SCREEN_PRICE_SCALE)
			if dest_net_raw > orig_net_raw:
				leftover_gain_raw += dest_net_raw - orig_net_raw
				leftover_base_raw += orig_net_raw
				dest_offsets[gid] = q_sell_raw
				dest_mkt_offsets[gid] = mkt_add_raw
				if not orders_s.is_empty():
					var rem_c: int = ord_cons_raw
					var rem_list: Array = []
					for o_pair in orders_s:
						var oq: int = int(o_pair[0])
						var op: int = int(o_pair[1])
						if rem_c <= 0:
							rem_list.append([oq, op])
						elif oq <= rem_c:
							rem_c -= oq
						else:
							rem_list.append([oq - rem_c, op])
							rem_c = 0
					dest_rem_orders_s[gid] = rem_list

	var segs_by_good: Dictionary = {}
	var unit_spaces: Dictionary = {}
	var good_curve_meta: Dictionary = {}
	var good_rem_orders: Dictionary = {}
	var quick_rejects: int = 0

	if remaining_space_micro > 0 and (unlimited_cash or available_cash_raw > 0):
		var tradables: PackedStringArray = origin_intel.list_tradable_goods()
		var has_dest_offsets: bool = not dest_mkt_offsets.is_empty()
		var has_dest_rem_ord: bool = not dest_rem_orders_s.is_empty()
		var dest_is_five: bool = dest_intel.is_five_band
		var orig_stocks: Dictionary = origin_intel.stocks_by_good
		var orig_spots: Dictionary = origin_intel._spot_int_cache
		var dest_stocks: Dictionary = dest_intel.stocks_by_good
		var dest_spots: Dictionary = dest_intel._spot_int_cache
		var dest_drawdowns: Dictionary = dest_intel._drawdown_sub_cache
		var dest_orders_cache: Dictionary = dest_intel._buy_orders_int_cache
		var sq_lim: int = Int128Math.SAFE_SQ_FACTOR_LIMIT
		for gid in tradables:
			var sa: int = int(orig_stocks.get(gid, 0))
			if sa <= 0:
				continue
			if k_b <= 0:
				quick_rejects += 1
				continue
			var p_a: int = int(orig_spots[gid]) if orig_spots.has(gid) else origin_intel.spot_price_scaled(gid)
			var sb_orig: int = int(dest_stocks.get(gid, 0))
			var sb: int = sb_orig
			if has_voyage_proj:
				var dd_sub2: int = int(dest_drawdowns[gid]) if dest_drawdowns.has(gid) else dest_intel.drawdown_sub_of(gid)
				if dd_sub2 > 0:
					if dd_sub2 <= sq_lim and voyage_days_s <= sq_lim:
						sb = maxi(0, sb_orig - (dd_sub2 * voyage_days_s) / days_mul)
					else:
						sb = maxi(0, sb_orig - Int128Math.mul_div_floor(dd_sub2, voyage_days_s, days_mul))
			var sb_eff: int = sb + (int(dest_mkt_offsets.get(gid, 0)) if has_dest_offsets else 0)
			var p_b: int
			if sb_eff == sb_orig or not dest_is_five:
				p_b = int(dest_spots[gid]) if dest_spots.has(gid) else dest_intel.spot_price_scaled(gid)
			else:
				p_b = TraderIntel._Core.eval_int_knots(dest_intel.knots_int_of(gid), dest_intel.daily_sub_of(gid), sb_eff)
			var rem_ord: Array
			if has_dest_rem_ord and dest_rem_orders_s.has(gid):
				rem_ord = dest_rem_orders_s[gid]
			elif dest_orders_cache.has(gid):
				rem_ord = dest_orders_cache[gid]
			else:
				rem_ord = dest_intel.buy_orders_scaled_of(gid)
			var p_b_top: int = maxi(p_b, int(rem_ord[0][1])) if not rem_ord.is_empty() else p_b
			if p_b_top >= 0 and p_a >= 0 and p_b_top <= sq_lim and p_a <= sq_lim and k_b <= sq_lim and k_a <= sq_lim:
				if p_b_top * k_b <= p_a * k_a:
					quick_rejects += 1
					continue
			elif Int128Math.cmp_mul_i64(p_b_top, k_b, p_a, k_a) <= 0:
				quick_rejects += 1
				continue
			var unit_sp: int = int(per_good_spaces_micro.get(gid, default_space_micro))

			var max_q_space: int
			if remaining_space_micro <= sq_lim and qty_scale <= sq_lim:
				max_q_space = (remaining_space_micro * qty_scale) / unit_sp
			else:
				max_q_space = Int128Math.mul_div_floor(remaining_space_micro, qty_scale, unit_sp)
			var q_cap: int = mini(sa, max_q_space)
			if q_cap <= 0:
				continue

			var good_segs: Array = []
			if both_five_band:
				var fk_a: Array = origin_intel.knots_int_of(gid)
				var fk_b: Array = dest_intel.knots_int_of(gid)
				var da: int = origin_intel.daily_sub_of(gid)
				var db: int = dest_intel.daily_sub_of(gid)
				if rem_ord.is_empty():
					var pts: Array = [0, q_cap]
					if da > 0:
						for kp in fk_a:
							var kpx: int = int(kp[0])
							var q_off: int = (kpx * da) / days_mul if (kpx >= 0 and kpx <= sq_lim and da <= sq_lim) else Int128Math.mul_div_floor(kpx, da, days_mul)
							var qp: int = sa - q_off
							if qp > 0 and qp < q_cap:
								var ins_a: int = pts.size() - 1
								while ins_a > 0 and int(pts[ins_a - 1]) > qp:
									ins_a -= 1
								if int(pts[ins_a - 1]) != qp:
									pts.insert(ins_a, qp)
					if db > 0:
						for kp in fk_b:
							var kpx2: int = int(kp[0])
							var q_off2: int = (kpx2 * db) / days_mul if (kpx2 >= 0 and kpx2 <= sq_lim and db <= sq_lim) else Int128Math.mul_div_floor(kpx2, db, days_mul)
							var qp2: int = q_off2 - sb_eff
							if qp2 > 0 and qp2 < q_cap:
								var ins_b: int = pts.size() - 1
								while ins_b > 0 and int(pts[ins_b - 1]) > qp2:
									ins_b -= 1
								if int(pts[ins_b - 1]) != qp2:
									pts.insert(ins_b, qp2)
					var qa: int = int(pts[0])
					var pb_a0: int = TraderIntel._Core.eval_int_knots(fk_b, db, sb_eff + qa)
					var pa_a0: int = TraderIntel._Core.eval_int_knots(fk_a, da, sa - qa)
					var net_b0: int = (pb_a0 * k_b) / SCREEN_PRICE_SCALE if (pb_a0 >= 0 and pb_a0 <= sq_lim and k_b <= sq_lim) else Int128Math.mul_div_floor(pb_a0, k_b, SCREEN_PRICE_SCALE)
					var net_a0: int = (pa_a0 * k_a) / SCREEN_PRICE_SCALE if (pa_a0 >= 0 and pa_a0 <= sq_lim and k_a <= sq_lim) else Int128Math.mul_div_floor(pa_a0, k_a, SCREEN_PRICE_SCALE)
					var ma: int = net_b0 - net_a0
					for pidx in range(pts.size() - 1):
						if ma <= 0:
							break
						var qb: int = int(pts[pidx + 1])
						var pb_b0: int = TraderIntel._Core.eval_int_knots(fk_b, db, sb_eff + qb)
						var pa_b0: int = TraderIntel._Core.eval_int_knots(fk_a, da, sa - qb)
						var net_b1: int = (pb_b0 * k_b) / SCREEN_PRICE_SCALE if (pb_b0 >= 0 and pb_b0 <= sq_lim and k_b <= sq_lim) else Int128Math.mul_div_floor(pb_b0, k_b, SCREEN_PRICE_SCALE)
						var net_a1: int = (pa_b0 * k_a) / SCREEN_PRICE_SCALE if (pa_b0 >= 0 and pa_b0 <= sq_lim and k_a <= sq_lim) else Int128Math.mul_div_floor(pa_b0, k_a, SCREEN_PRICE_SCALE)
						var mb: int = net_b1 - net_a1
						var x0_m: int = (qa * unit_sp) / qty_scale if (qa <= sq_lim and unit_sp <= sq_lim) else Int128Math.mul_div_floor(qa, unit_sp, qty_scale)
						var y0_s: int = (ma * SCREEN_SPACE_SCALE) / unit_sp if (ma <= sq_lim and SCREEN_SPACE_SCALE <= sq_lim) else Int128Math.mul_div_floor(ma, SCREEN_SPACE_SCALE, unit_sp)
						if mb >= 0:
							var x1_m: int = (qb * unit_sp) / qty_scale if (qb <= sq_lim and unit_sp <= sq_lim) else Int128Math.mul_div_floor(qb, unit_sp, qty_scale)
							var y1_s: int = (mb * SCREEN_SPACE_SCALE) / unit_sp if (mb <= sq_lim and SCREEN_SPACE_SCALE <= sq_lim) else Int128Math.mul_div_floor(mb, SCREEN_SPACE_SCALE, unit_sp)
							if x1_m > x0_m:
								good_segs.append([x0_m, x1_m, y0_s, y1_s])
							if mb == 0:
								break
							qa = qb
							ma = mb
						else:
							var denom: int = ma - mb
							var dq_m: int = qb - qa
							var q_star: int = qa
							if denom > 0:
								q_star = qa + ((dq_m * ma) / denom if (dq_m <= sq_lim and ma <= sq_lim) else Int128Math.mul_div_floor(dq_m, ma, denom))
							var xs_m: int = (q_star * unit_sp) / qty_scale if (q_star <= sq_lim and unit_sp <= sq_lim) else Int128Math.mul_div_floor(q_star, unit_sp, qty_scale)
							if xs_m > x0_m:
								good_segs.append([x0_m, xs_m, y0_s, 0])
							break
				else:
					var d_merge: Dictionary = merge_buy_orders_with_market_int(fk_b, db, sb_eff, rem_ord, q_cap)
					var a_pts: Array = []
					if da > 0:
						for kp in fk_a:
							var kpx3: int = int(kp[0])
							var q_off3: int = (kpx3 * da) / days_mul if (kpx3 >= 0 and kpx3 <= sq_lim and da <= sq_lim) else Int128Math.mul_div_floor(kpx3, da, days_mul)
							var qp3: int = sa - q_off3
							if qp3 > 0 and qp3 < q_cap:
								var ins_ap: int = a_pts.size()
								while ins_ap > 0 and int(a_pts[ins_ap - 1]) > qp3:
									ins_ap -= 1
								if ins_ap == 0 or int(a_pts[ins_ap - 1]) != qp3:
									a_pts.insert(ins_ap, qp3)
					var stopped: bool = false
					for dseg in d_merge["segments"]:
						if stopped:
							break
						var bq0: int = int(dseg[0])
						var bq1: int = int(dseg[1])
						var bp0: int = int(dseg[2])
						var bp1: int = int(dseg[3])
						if bq1 <= bq0:
							continue
						var sub_pts: Array = [bq0]
						for qp_v in a_pts:
							var qp_i: int = int(qp_v)
							if bq0 < qp_i and qp_i < bq1:
								sub_pts.append(qp_i)
						sub_pts.append(bq1)
						var b_span: int = bq1 - bq0
						for sidx in range(sub_pts.size() - 1):
							var qa2: int = int(sub_pts[sidx])
							var qb2: int = int(sub_pts[sidx + 1])
							var pa_qa: int = TraderIntel._Core.eval_int_knots(fk_a, da, sa - qa2)
							var pb_qa: int = bp0 if bp0 == bp1 else bp0 + Int128Math.mul_div_floor(bp1 - bp0, qa2 - bq0, b_span)
							var ma2: int = Int128Math.mul_div_floor(pb_qa, k_b, SCREEN_PRICE_SCALE) - Int128Math.mul_div_floor(pa_qa, k_a, SCREEN_PRICE_SCALE)
							if ma2 <= 0:
								stopped = true
								break
							var pa_qb: int = TraderIntel._Core.eval_int_knots(fk_a, da, sa - qb2)
							var pb_qb: int = bp0 if bp0 == bp1 else bp0 + Int128Math.mul_div_floor(bp1 - bp0, qb2 - bq0, b_span)
							var mb2: int = Int128Math.mul_div_floor(pb_qb, k_b, SCREEN_PRICE_SCALE) - Int128Math.mul_div_floor(pa_qb, k_a, SCREEN_PRICE_SCALE)
							var x0_m2: int = Int128Math.mul_div_floor(qa2, unit_sp, qty_scale)
							var y0_s2: int = Int128Math.mul_div_floor(ma2, SCREEN_SPACE_SCALE, unit_sp)
							if mb2 >= 0:
								var x1_m2: int = Int128Math.mul_div_floor(qb2, unit_sp, qty_scale)
								var y1_s2: int = Int128Math.mul_div_floor(mb2, SCREEN_SPACE_SCALE, unit_sp)
								if x1_m2 > x0_m2:
									good_segs.append([x0_m2, x1_m2, y0_s2, y1_s2])
								if mb2 == 0:
									stopped = true
									break
							else:
								var denom2: int = ma2 - mb2
								var q_star2: int = qa2 + Int128Math.mul_div_floor(qb2 - qa2, ma2, denom2) if denom2 > 0 else qa2
								var xs_m2: int = Int128Math.mul_div_floor(q_star2, unit_sp, qty_scale)
								if xs_m2 > x0_m2:
									good_segs.append([x0_m2, xs_m2, y0_s2, 0])
								stopped = true
								break
					good_rem_orders[gid] = rem_ord
			else:
				var m0: int = Int128Math.mul_div_floor(p_b_top, k_b, SCREEN_PRICE_SCALE) - Int128Math.mul_div_floor(p_a, k_a, SCREEN_PRICE_SCALE)
				if m0 > 0:
					var qx1: int = Int128Math.mul_div_floor(q_cap, unit_sp, qty_scale)
					if qx1 > 0:
						good_segs.append([0, qx1, Int128Math.mul_div_floor(m0, SCREEN_SPACE_SCALE, unit_sp), 0])
					if not rem_ord.is_empty():
						good_rem_orders[gid] = rem_ord

			if not good_segs.is_empty():
				segs_by_good[gid] = good_segs
				unit_spaces[gid] = unit_sp
				good_curve_meta[gid] = [sa, sb_eff]

	_filter_top_goods_int(segs_by_good, unit_spaces, good_curve_meta, good_rem_orders, max_goods_per_dispatch)

	var est_buy_qty_raw: Dictionary = {}
	var new_buy_cost_raw: int = 0
	var new_profit_raw: int = 0

	if not segs_by_good.is_empty():
		var gids: Array = segs_by_good.keys()
		gids.sort()
		var alloc_sp: Dictionary = {}
		for g in gids:
			alloc_sp[g] = 0
		var snapshots: Array = []
		if not unlimited_cash:
			snapshots.append(alloc_sp.duplicate())
		var heights: Array = []
		var horiz_by_y: Dictionary = {}
		var slope_entries: Array = []

		for g in gids:
			var seg_list: Array = segs_by_good[g]
			var s_segs: Array = []
			var has_prev: bool = false
			var prev_y1: int = 0
			var is_mono: bool = true
			for seg in seg_list:
				var x0: int = int(seg[0])
				var x1: int = int(seg[1])
				var y0: int = int(seg[2])
				var y1: int = int(seg[3])
				var ins_y0: int = heights.size()
				while ins_y0 > 0 and int(heights[ins_y0 - 1]) < y0:
					ins_y0 -= 1
				if ins_y0 == 0 or int(heights[ins_y0 - 1]) != y0:
					heights.insert(ins_y0, y0)
				if y1 != y0:
					var ins_y1: int = heights.size()
					while ins_y1 > 0 and int(heights[ins_y1 - 1]) < y1:
						ins_y1 -= 1
					if ins_y1 == 0 or int(heights[ins_y1 - 1]) != y1:
						heights.insert(ins_y1, y1)
				if y0 == y1:
					if not horiz_by_y.has(y0):
						horiz_by_y[y0] = []
					(horiz_by_y[y0] as Array).append([g, x0, x1])
				elif y0 > y1:
					if has_prev and y0 > prev_y1:
						is_mono = false
					has_prev = true
					prev_y1 = y1
					s_segs.append([y0, y1, x1 - x0, y0 - y1])
			slope_entries.append([g, s_segs, seg_list, s_segs.size(), 0, is_mono])

		var rem: int = remaining_space_micro
		var n_h: int = heights.size()

		for hidx in range(n_h):
			if rem <= 0:
				break
			var hy: int = int(heights[hidx])
			if horiz_by_y.has(hy):
				for h_item in (horiz_by_y[hy] as Array):
					if rem <= 0:
						break
					var hg: String = String(h_item[0])
					var hx0: int = int(h_item[1])
					var hx1: int = int(h_item[2])
					var cur_sp: int = int(alloc_sp[hg])
					if cur_sp <= hx1:
						var sx: int = cur_sp if cur_sp > hx0 else hx0
						var step: int = mini(hx1 - sx, rem)
						if step > 0:
							alloc_sp[hg] = sx + step
							rem -= step
							if not unlimited_cash:
								snapshots.append(alloc_sp.duplicate())
			if rem <= 0 or hidx == n_h - 1:
				break
			var ny: int = int(heights[hidx + 1])
			var dy: int = hy - ny
			if dy <= 0:
				continue

			var active_needs: Array = []
			var needed_space: int = 0
			for se_idx in range(slope_entries.size()):
				var se: Array = slope_entries[se_idx]
				var sg: String = String(se[0])
				var s_segs: Array = se[1]
				var n_s: int = int(se[3])
				if bool(se[5]):
					var c: int = int(se[4])
					while c < n_s and int(s_segs[c][1]) >= hy:
						c += 1
					se[4] = c
					if c < n_s:
						var ss_seg: Array = s_segs[c]
						if int(ss_seg[0]) >= hy and int(ss_seg[1]) <= ny:
							var ss_w: int = int(ss_seg[2])
							var ss_h: int = int(ss_seg[3])
							var need_g: int = (dy * ss_w) / ss_h if (dy <= Int128Math.SAFE_SQ_FACTOR_LIMIT and ss_w >= 0 and ss_w <= Int128Math.SAFE_SQ_FACTOR_LIMIT) else Int128Math.mul_div_floor(dy, ss_w, ss_h)
							if need_g > 0:
								active_needs.append([sg, need_g])
								needed_space += need_g
				else:
					for seg_raw in (se[2] as Array):
						var sy0_r: int = int(seg_raw[2])
						var sy1_r: int = int(seg_raw[3])
						if sy0_r > sy1_r and sy0_r >= hy and sy1_r <= ny:
							var sr_w: int = int(seg_raw[1]) - int(seg_raw[0])
							var sr_h: int = sy0_r - sy1_r
							var need_g2: int = (dy * sr_w) / sr_h if (dy <= Int128Math.SAFE_SQ_FACTOR_LIMIT and sr_w >= 0 and sr_w <= Int128Math.SAFE_SQ_FACTOR_LIMIT) else Int128Math.mul_div_floor(dy, sr_w, sr_h)
							if need_g2 > 0:
								active_needs.append([sg, need_g2])
								needed_space += need_g2
							break
			if needed_space <= 0:
				continue
			if needed_space <= rem:
				for an in active_needs:
					var ag: String = String(an[0])
					alloc_sp[ag] = int(alloc_sp[ag]) + int(an[1])
				rem -= needed_space
				if not unlimited_cash:
					snapshots.append(alloc_sp.duplicate())
			else:
				for an in active_needs:
					var ag2: String = String(an[0])
					var an_v: int = int(an[1])
					var add_sp: int = (rem * an_v) / needed_space if (rem <= Int128Math.SAFE_SQ_FACTOR_LIMIT and an_v <= Int128Math.SAFE_SQ_FACTOR_LIMIT) else Int128Math.mul_div_floor(rem, an_v, needed_space)
					alloc_sp[ag2] = int(alloc_sp[ag2]) + add_sp
				rem = 0
				if not unlimited_cash:
					snapshots.append(alloc_sp.duplicate())
				break

		var chosen_sp: Dictionary = alloc_sp
		if not unlimited_cash:
			var full_c: int = _snap_buy_cost_int(origin_intel, alloc_sp, unit_spaces, good_curve_meta, k_a)
			if full_c > available_cash_raw and full_c > 0:
				var lo_s: Dictionary = snapshots[0]
				var hi_s: Dictionary = snapshots[snapshots.size() - 1]
				var lo_c: int = 0
				var hi_c: int = full_c
				for sidx in range(snapshots.size() - 1):
					var c_nxt: int = _snap_buy_cost_int(origin_intel, snapshots[sidx + 1], unit_spaces, good_curve_meta, k_a)
					if c_nxt > available_cash_raw:
						lo_s = snapshots[sidx]
						hi_s = snapshots[sidx + 1]
						hi_c = c_nxt
						break
					lo_c = c_nxt
				var cash_span: int = hi_c - lo_c
				var cash_rem: int = clampi(available_cash_raw - lo_c, 0, maxi(0, cash_span))
				chosen_sp = {}
				for g in gids:
					var s0_g: int = int(lo_s.get(g, 0))
					var s1_g: int = int(hi_s.get(g, 0))
					chosen_sp[g] = s0_g + Int128Math.mul_div_floor(s1_g - s0_g, cash_rem, cash_span) if cash_span > 0 else s0_g

		for g in gids:
			var sp_m: int = int(chosen_sp.get(g, 0))
			if sp_m <= 0:
				continue
			var q_raw: int = Int128Math.mul_div_floor(sp_m, qty_scale, int(unit_spaces[g]))
			if q_raw <= 0:
				continue
			var meta: Array = good_curve_meta[g]
			var sa_g: int = int(meta[0])
			var sb_eff_g: int = int(meta[1])
			q_raw = mini(q_raw, sa_g)
			if q_raw <= 0:
				continue
			var bc_gross: int = _integrate_int_intel(origin_intel, g, sa_g - q_raw, sa_g)
			var bc_raw: int = Int128Math.mul_div_floor(bc_gross, k_a, SCREEN_PRICE_SCALE)
			var rem_ord: Array = good_rem_orders.get(g, [])
			var sr_gross: int
			if rem_ord.is_empty():
				if dest_intel.is_five_band:
					sr_gross = integrate_int_knots(
						dest_intel.knots_int_of(g), dest_intel.daily_sub_of(g), sb_eff_g, sb_eff_g + q_raw, qty_scale, money_scale)
				else:
					sr_gross = _integrate_int_intel(dest_intel, g, sb_eff_g, sb_eff_g + q_raw)
			elif dest_intel.is_five_band:
				var mr_g: Dictionary = merge_buy_orders_with_market_int(
					dest_intel.knots_int_of(g), dest_intel.daily_sub_of(g), sb_eff_g, rem_ord, q_raw)
				sr_gross = _integrate_merged_int_money(mr_g["segments"], qty_scale, money_scale)
			else:
				var top_px_s: int = int(rem_ord[0][1])
				sr_gross = Int128Math.mul_div_floor(
					Int128Math.mul_div_floor(q_raw, top_px_s, qty_scale), money_scale, SCREEN_PRICE_SCALE)
			var sr_raw: int = Int128Math.mul_div_floor(sr_gross, k_b, SCREEN_PRICE_SCALE)
			var gp_raw: int = sr_raw - bc_raw
			if gp_raw > 0:
				est_buy_qty_raw[g] = q_raw
				new_buy_cost_raw += bc_raw
				new_profit_raw += gp_raw

	var total_net_raw: int = new_profit_raw + leftover_gain_raw
	var total_cap_raw: int = new_buy_cost_raw + leftover_base_raw
	if not skip_threshold:
		var min_profit_raw: int = BigFrac.floor_int(BigFrac.mul(config["min_dispatch_profit"], BigFrac.from_int(money_scale)))
		var min_roi_s: int = int(config["_min_dispatch_roi_scaled"])
		if total_net_raw <= 0 or total_net_raw < min_profit_raw:
			return {"est_net_profit_raw": 0, "quick_rejects": quick_rejects, "est_buy_qty_raw": {}, "est_leftover_sold_raw": {}}
		if total_cap_raw > 0 and total_net_raw < Int128Math.mul_div_floor(total_cap_raw, min_roi_s, SCREEN_PRICE_SCALE):
			return {"est_net_profit_raw": 0, "quick_rejects": quick_rejects, "est_buy_qty_raw": {}, "est_leftover_sold_raw": {}}
	return {
		"est_net_profit_raw": total_net_raw,
		"quick_rejects": quick_rejects,
		"est_buy_qty_raw": est_buy_qty_raw,
		"est_leftover_sold_raw": dest_offsets,
	}


static func _snap_buy_cost_int(
		origin_intel: TraderIntel.CityMarketIntel,
		sp_map: Dictionary,
		unit_spaces: Dictionary,
		good_curve_meta: Dictionary,
		k_a: int) -> int:
	var cost_raw: int = 0
	var qty_scale: int = origin_intel.qty_scale
	for g in sp_map:
		var sp_m: int = int(sp_map[g])
		if sp_m > 0:
			var q_raw: int = mini(int(good_curve_meta[g][0]), Int128Math.mul_div_floor(sp_m, qty_scale, int(unit_spaces[g])))
			if q_raw > 0:
				var sa_g: int = int(good_curve_meta[g][0])
				var gross: int = _integrate_int_intel(origin_intel, g, sa_g - q_raw, sa_g)
				cost_raw += Int128Math.mul_div_floor(gross, k_a, SCREEN_PRICE_SCALE)
	return cost_raw
