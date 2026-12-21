extends RefCounted
## 玩家自動循環貿易航線與限價可買賣量精確求解器（1:1 移植 Python src/silver_sim/auto_route.py）。
##
## 規格與護欄：
##   - 100% 零 float：五段折線限價買賣量採用 BigFrac／BigInt 精確解析反解，
##     非五段備援與含稅餘額上限採用防溢位純整數二分搜尋 lo + ((hi - lo + 1) >> 1)。
##   - L4B 嚴格順序：到目標站先賣／卸 -> 依門檻檢查並透過 fleet.to_repair_dict() / apply_repair_update()
##     執行自動進塢修船 -> 出塢且非紅線後方可買／裝 -> 達停泊時數推進下一站。
##   - 單向 preload、不繼承自身 inner class、無狀態彙整並回傳全部 accounting_events。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")

## 錯誤識別常數（與 Python 例外類別名稱 1:1 對齊）。
const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_OWNERSHIP: String = "FleetOwnershipError"

## 自動航線單站動作類型（來源：auto_route.py L257-263 規格已定）。
const ACTION_BUY_FROM_MARKET: String = "buy_from_market"
const ACTION_SELL_TO_MARKET: String = "sell_to_market"
const ACTION_LOAD_FROM_WAREHOUSE: String = "load_from_warehouse"
const ACTION_UNLOAD_TO_WAREHOUSE: String = "unload_to_warehouse"
const VALID_ACTION_TYPES: PackedStringArray = [
	ACTION_BUY_FROM_MARKET,
	ACTION_SELL_TO_MARKET,
	ACTION_LOAD_FROM_WAREHOUSE,
	ACTION_UNLOAD_TO_WAREHOUSE,
]

## 航線最低站數、未執行 arrived_tick 哨兵與預設佔艙常數（來源：auto_route.py L334, L378 規格已定）。
const MIN_ROUTE_STOPS: int = 2
const NO_ARRIVED_TICK: int = -1
const NUM: int = 0
const DEN: int = 1
const FIRST_INDEX: int = 0


static func _to_big_frac(v: Variant) -> Array:
	if v is Array and BigFrac.is_valid(v):
		return BigFrac.make((v as Array)[NUM], (v as Array)[DEN])
	return BigFrac.from_variant(v)


static func _to_int_frac(v: Variant) -> PackedInt64Array:
	if v is PackedInt64Array:
		var pf: PackedInt64Array = v
		if IntFrac.is_valid(pf):
			return pf
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	if typeof(v) == TYPE_INT:
		return IntFrac.from_int(v)
	if v is Array:
		var a: Array = v
		if a.size() == 2 and typeof(a[0]) == TYPE_INT and typeof(a[1]) == TYPE_INT:
			return IntFrac.make(a[0], a[1])
		if BigFrac.is_valid(a):
			var g: PackedInt64Array = BigInt.gcd(a[NUM], a[DEN])
			var nb: PackedInt64Array = BigInt.floor_div(a[NUM], g)
			var db: PackedInt64Array = BigInt.floor_div(a[DEN], g)
			return IntFrac.make(BigInt.to_int(nb), BigInt.to_int(db))
	Int128Math._fail(ERR_TYPE)
	return PackedInt64Array()


# ---------------------------------------------------------------- 限價可買賣量與餘額求解器

## 精確計算在買後市場邊際單價不超過 max_marginal_price 的前提下，最多可買入之數量（raw）；
## 失敗設錯誤並回傳 -1。可傳入 custom_price_at(good_id, stock_raw, daily_intfrac, is_spec) 測備援二分路徑。
static func max_buy_qty_within_price_limit(
		market: Market,
		good_id: String,
		max_marginal_price: Variant,
		max_qty_raw: int,
		custom_price_at: Callable = Callable()) -> int:
	Int128Math.clear_error()
	var max_p_bf: Array = _to_big_frac(max_marginal_price)
	if max_p_bf.is_empty():
		return -1
	if BigFrac.sign_of(max_p_bf) < 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	if max_qty_raw <= 0:
		return 0

	var stock_before_raw: int = market.max_buyable_quantity(good_id)
	var cap_raw: int = mini(max_qty_raw, stock_before_raw)
	if cap_raw <= 0:
		return 0

	var qty_scale: int = market.city_warehouse.qty_scale
	var daily: PackedInt64Array = market.pricing_reference_rate.get(good_id, IntFrac.zero())
	var is_spec: bool = market.is_specialty(good_id)

	if daily[NUM] == 0:
		var floor_p: Array
		if custom_price_at.is_valid():
			floor_p = _to_big_frac(custom_price_at.call(good_id, stock_before_raw, daily, is_spec))
		else:
			var raw_fp: Array = market.price_model.price_at_big(good_id, stock_before_raw, daily, is_spec)
			floor_p = [] if raw_fp.is_empty() else BigFrac.make(raw_fp[NUM], raw_fp[DEN])
		if floor_p.is_empty():
			return -1
		return cap_raw if BigFrac.cmp(floor_p, max_p_bf) <= 0 else 0

	if not custom_price_at.is_valid():
		var knots: Array = market.price_model.clamped_days_knots_big(good_id, is_spec)
		if knots.is_empty():
			return -1
		var y_ceiling: Array = knots[0][1]
		var y_floor: Array = knots[knots.size() - 1][1]
		if BigFrac.cmp(max_p_bf, y_floor) < 0:
			return 0
		if BigFrac.cmp(max_p_bf, y_ceiling) >= 0:
			return cap_raw

		var d_min: Array = knots[knots.size() - 1][0]
		for idx in range(knots.size() - 1):
			var xa: Array = knots[idx][0]
			var ya: Array = knots[idx][1]
			var xb: Array = knots[idx + 1][0]
			var yb: Array = knots[idx + 1][1]
			if BigFrac.cmp(ya, max_p_bf) <= 0:
				d_min = xa
				break
			if BigFrac.cmp(yb, max_p_bf) <= 0:
				var dx: Array = BigFrac.sub(xb, xa)
				var dy_part: Array = BigFrac.sub(ya, max_p_bf)
				var dy_tot: Array = BigFrac.sub(ya, yb)
				d_min = BigFrac.add(xa, BigFrac.div(BigFrac.mul(dx, dy_part), dy_tot))
				break

		var daily_bf: Array = BigFrac.from_int_frac(daily)
		var min_num: PackedInt64Array = BigInt.mul(
			BigInt.mul(d_min[NUM], daily_bf[NUM]),
			BigInt.from_int(qty_scale)
		)
		var min_stock_b: PackedInt64Array
		if BigInt.sign_of(min_num) <= 0:
			min_stock_b = BigInt.zero()
		else:
			var min_den: PackedInt64Array = BigInt.mul(d_min[DEN], daily_bf[DEN])
			min_stock_b = BigInt.ceil_div(min_num, min_den)
		var sb_b: PackedInt64Array = BigInt.from_int(stock_before_raw)
		if BigInt.cmp(min_stock_b, sb_b) >= 0:
			return 0
		var max_buy_b: PackedInt64Array = BigInt.sub(sb_b, min_stock_b)
		if BigInt.cmp(max_buy_b, BigInt.from_int(cap_raw)) >= 0:
			return cap_raw
		return BigInt.to_int(max_buy_b)

	# 非五段折線之備援純整數二分搜尋（防溢位中點）
	var p0: Array = _to_big_frac(custom_price_at.call(good_id, stock_before_raw, daily, is_spec))
	if p0.is_empty():
		return -1
	if BigFrac.cmp(p0, max_p_bf) > 0:
		return 0
	var lo: int = 0
	var hi: int = cap_raw
	while lo < hi:
		var mid: int = lo + ((hi - lo + 1) >> 1)
		var pm: Array = _to_big_frac(custom_price_at.call(good_id, stock_before_raw - mid, daily, is_spec))
		if pm.is_empty():
			return -1
		if BigFrac.cmp(pm, max_p_bf) <= 0:
			lo = mid
		else:
			hi = mid - 1
	return lo


## 精確計算在賣後市場邊際單價不低於 min_marginal_price 的前提下，最多可賣出之數量（raw）；
## 失敗設錯誤並回傳 -1。
static func max_sell_qty_within_price_limit(
		market: Market,
		good_id: String,
		min_marginal_price: Variant,
		max_qty_raw: int,
		custom_price_at: Callable = Callable()) -> int:
	Int128Math.clear_error()
	var min_p_bf: Array = _to_big_frac(min_marginal_price)
	if min_p_bf.is_empty():
		return -1
	if BigFrac.sign_of(min_p_bf) < 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	if max_qty_raw <= 0:
		return 0

	var stock_before_raw: int = market.max_buyable_quantity(good_id)
	var qty_scale: int = market.city_warehouse.qty_scale
	var daily: PackedInt64Array = market.pricing_reference_rate.get(good_id, IntFrac.zero())
	var is_spec: bool = market.is_specialty(good_id)

	if daily[NUM] == 0:
		var floor_p: Array
		if custom_price_at.is_valid():
			floor_p = _to_big_frac(custom_price_at.call(good_id, stock_before_raw, daily, is_spec))
		else:
			var raw_fp: Array = market.price_model.price_at_big(good_id, stock_before_raw, daily, is_spec)
			floor_p = [] if raw_fp.is_empty() else BigFrac.make(raw_fp[NUM], raw_fp[DEN])
		if floor_p.is_empty():
			return -1
		return max_qty_raw if BigFrac.cmp(floor_p, min_p_bf) >= 0 else 0

	if not custom_price_at.is_valid():
		var knots: Array = market.price_model.clamped_days_knots_big(good_id, is_spec)
		if knots.is_empty():
			return -1
		var y_ceiling: Array = knots[0][1]
		var y_floor: Array = knots[knots.size() - 1][1]
		if BigFrac.cmp(min_p_bf, y_ceiling) > 0:
			return 0
		if BigFrac.cmp(min_p_bf, y_floor) <= 0:
			return max_qty_raw

		var d_max: Array = BigFrac.zero()
		for idx in range(knots.size() - 2, -1, -1):
			var xa: Array = knots[idx][0]
			var ya: Array = knots[idx][1]
			var xb: Array = knots[idx + 1][0]
			var yb: Array = knots[idx + 1][1]
			if BigFrac.cmp(yb, min_p_bf) >= 0:
				d_max = xb
				break
			if BigFrac.cmp(ya, min_p_bf) >= 0:
				var dx: Array = BigFrac.sub(xb, xa)
				var dy_part: Array = BigFrac.sub(ya, min_p_bf)
				var dy_tot: Array = BigFrac.sub(ya, yb)
				d_max = BigFrac.add(xa, BigFrac.div(BigFrac.mul(dx, dy_part), dy_tot))
				break

		var daily_bf: Array = BigFrac.from_int_frac(daily)
		var max_num: PackedInt64Array = BigInt.mul(
			BigInt.mul(d_max[NUM], daily_bf[NUM]),
			BigInt.from_int(qty_scale)
		)
		var max_stock_b: PackedInt64Array
		if BigInt.sign_of(max_num) <= 0:
			max_stock_b = BigInt.zero()
		else:
			var max_den: PackedInt64Array = BigInt.mul(d_max[DEN], daily_bf[DEN])
			max_stock_b = BigInt.floor_div(max_num, max_den)
		var sb_b: PackedInt64Array = BigInt.from_int(stock_before_raw)
		if BigInt.cmp(max_stock_b, sb_b) <= 0:
			return 0
		var max_sell_b: PackedInt64Array = BigInt.sub(max_stock_b, sb_b)
		if BigInt.cmp(max_sell_b, BigInt.from_int(max_qty_raw)) >= 0:
			return max_qty_raw
		return BigInt.to_int(max_sell_b)

	# 非五段折線備援純整數二分搜尋
	var p0: Array = _to_big_frac(custom_price_at.call(good_id, stock_before_raw, daily, is_spec))
	if p0.is_empty():
		return -1
	if BigFrac.cmp(p0, min_p_bf) < 0:
		return 0
	var lo: int = 0
	var hi: int = max_qty_raw
	while lo < hi:
		var mid: int = lo + ((hi - lo + 1) >> 1)
		var pm: Array = _to_big_frac(custom_price_at.call(good_id, stock_before_raw + mid, daily, is_spec))
		if pm.is_empty():
			return -1
		if BigFrac.cmp(pm, min_p_bf) >= 0:
			lo = mid
		else:
			hi = mid - 1
	return lo


## 精確計算在既有餘額下（含成交額與貿易稅）最多可向市場買入之數量（raw）；失敗回傳 -1。
static func max_affordable_buy_qty(
		market: Market,
		good_id: String,
		max_qty_raw: int,
		available_balance_raw: int) -> int:
	Int128Math.clear_error()
	var cap_raw: int = mini(max_qty_raw, market.max_buyable_quantity(good_id))
	if cap_raw <= 0 or available_balance_raw <= 0:
		return 0

	var avail_b: PackedInt64Array = BigInt.from_int(available_balance_raw)
	var full_q: Dictionary = market.quote_buy(good_id, cap_raw)
	if full_q.is_empty():
		return -1
	var full_cost_b: PackedInt64Array = BigInt.add(
		BigInt.from_int(full_q["trade_amount_raw"]),
		BigInt.from_int(full_q["tax_amount_raw"])
	)
	if BigInt.cmp(full_cost_b, avail_b) <= 0:
		return cap_raw

	var lo: int = 0
	var hi: int = cap_raw
	while lo < hi:
		var mid: int = lo + ((hi - lo + 1) >> 1)
		var q: Dictionary = market.quote_buy(good_id, mid)
		if q.is_empty():
			return -1
		var cost_b: PackedInt64Array = BigInt.add(
			BigInt.from_int(q["trade_amount_raw"]),
			BigInt.from_int(q["tax_amount_raw"])
		)
		if BigInt.cmp(cost_b, avail_b) <= 0:
			lo = mid
		else:
			hi = mid - 1
	return lo


## 計算船隊剩餘艙容下最多可裝載之貨物數量（raw）；全採 BigFrac／BigInt 精確換算。
static func max_loadable_units_raw(
		fleet: Variant,
		good_id: String,
		per_good_spaces: Variant = null,
		default_good_cargo_space: Variant = [1, 1]) -> int:
	var rem_bf: Array = fleet.remaining_cargo_space_big(per_good_spaces, default_good_cargo_space)
	if rem_bf.is_empty():
		return -1
	if BigFrac.sign_of(rem_bf) <= 0:
		return 0
	var unit_sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(
		good_id, per_good_spaces, default_good_cargo_space)
	if unit_sp.is_empty():
		return -1
	var unit_bf: Array = BigFrac.from_int_frac(unit_sp)
	var exact_bf: Array = BigFrac.mul(
		BigFrac.div(rem_bf, unit_bf),
		BigFrac.from_int(fleet.cargo_hold.qty_scale)
	)
	var floored_b: PackedInt64Array = BigFrac.floor_big(exact_bf)
	if BigInt.sign_of(floored_b) <= 0:
		return 0
	return BigInt.to_int(floored_b)


# ---------------------------------------------------------------- 動作／站點／航線控制器

## Stage 4 五步流水線與自動整備預設常數（1:1 對齊 src/silver_sim/auto_route.py，純整數零浮點）。
const BPS_DENOMINATOR: int = 10000
const DEFAULT_MIN_MARGIN_BPS: int = 500
const DEFAULT_REPAIR_THRESHOLD_PCT: int = 70
const DEFAULT_REPAIR_TARGET_PCT: int = 100
const DEFAULT_ARMORY_MAX_PRICE_RAW: int = 9000
const DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD: int = 2
const MAX_PAUSE_ALERTS: int = 20

const CREW_REFILL_NONE: String = "none"
const CREW_REFILL_MIN: String = "min_crew"
const CREW_REFILL_MAX: String = "max_crew"
const VALID_CREW_REFILL_MODES: PackedStringArray = [
	CREW_REFILL_NONE,
	CREW_REFILL_MIN,
	CREW_REFILL_MAX,
]

const COMBAT_DOCTRINE_ESCORT_RETREAT: String = "escort_screen_retreat"
const COMBAT_DOCTRINE_ARMED_ENGAGE: String = "armed_engage"
const COMBAT_DOCTRINE_RANSOM_PARLEY: String = "ransom_parley"
const VALID_COMBAT_DOCTRINES: PackedStringArray = [
	COMBAT_DOCTRINE_ESCORT_RETREAT,
	COMBAT_DOCTRINE_ARMED_ENGAGE,
	COMBAT_DOCTRINE_RANSOM_PARLEY,
]
const DEFAULT_COMBAT_DOCTRINE: String = COMBAT_DOCTRINE_ESCORT_RETREAT

const PAUSE_REASON_EMPTY_LOOPS: String = "empty_loops"
const PAUSE_REASON_STUCK_HULL: String = "stuck_hull"
const PAUSE_REASON_STUCK_CREW: String = "stuck_crew"


static func empty_route_pnl_bucket() -> Dictionary:
	return {
		"revenue_raw": 0,
		"cogs_raw": 0,
		"gross_profit_raw": 0,
		"trade_tax_raw": 0,
		"sailor_wages_raw": 0,
		"hull_repair_raw": 0,
		"sailor_recruitment_raw": 0,
		"armory_supply_raw": 0,
		"lighterage_raw": 0,
		"operating_expenses_raw": 0,
		"operating_net_profit_raw": 0,
		"completed_loops": 0,
		"avg_loop_net_profit_raw": 0,
	}


static func _recompute_route_pnl_totals(bucket: Dictionary) -> void:
	var gross: int = int(bucket["revenue_raw"]) - int(bucket["cogs_raw"])
	var opex: int = (
		int(bucket["trade_tax_raw"])
		+ int(bucket["sailor_wages_raw"])
		+ int(bucket["hull_repair_raw"])
		+ int(bucket["sailor_recruitment_raw"])
		+ int(bucket["armory_supply_raw"])
		+ int(bucket["lighterage_raw"])
	)
	var net: int = gross - opex
	bucket["gross_profit_raw"] = gross
	bucket["operating_expenses_raw"] = opex
	bucket["operating_net_profit_raw"] = net
	var loops: int = int(bucket["completed_loops"])
	if loops > 0:
		# 純整數向零截斷（與 Python int(Fraction(net, loops)) 一致）
		bucket["avg_loop_net_profit_raw"] = int(net / loops)
	else:
		bucket["avg_loop_net_profit_raw"] = 0


## 建立並驗證單一自動交易或倉船裝卸動作；失敗設錯誤並回傳空字典。
static func make_action(
		action_type: String,
		good_id: String,
		quantity_raw: Variant = null,
		price_limit: Variant = null,
		fill_up_to_qty_raw: Variant = null,
		keep_floor_qty_raw: Variant = null,
		protect_cost_basis: bool = false,
		min_margin_bps: int = DEFAULT_MIN_MARGIN_BPS) -> Dictionary:
	if VALID_ACTION_TYPES.find(action_type) < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	if good_id.is_empty():
		Int128Math._fail(ERR_VALUE)
		return {}
	var qty_norm: Variant = null
	if quantity_raw != null:
		if typeof(quantity_raw) != TYPE_INT:
			Int128Math._fail(ERR_TYPE)
			return {}
		var q_int: int = quantity_raw
		if q_int <= 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		qty_norm = q_int
	var px_norm: Variant = null
	if price_limit != null:
		if action_type != ACTION_BUY_FROM_MARKET and action_type != ACTION_SELL_TO_MARKET:
			Int128Math._fail(ERR_VALUE)
			return {}
		Int128Math.clear_error()
		var p_bf: Array = _to_big_frac(price_limit)
		if p_bf.is_empty():
			return {}
		if BigFrac.sign_of(p_bf) < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		px_norm = p_bf
	var fill_norm: Variant = null
	if fill_up_to_qty_raw != null:
		if action_type != ACTION_UNLOAD_TO_WAREHOUSE:
			Int128Math._fail(ERR_VALUE)
			return {}
		if typeof(fill_up_to_qty_raw) != TYPE_INT:
			Int128Math._fail(ERR_TYPE)
			return {}
		var fv: int = int(fill_up_to_qty_raw)
		if fv < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		fill_norm = fv
	var keep_norm: Variant = null
	if keep_floor_qty_raw != null:
		if action_type != ACTION_LOAD_FROM_WAREHOUSE:
			Int128Math._fail(ERR_VALUE)
			return {}
		if typeof(keep_floor_qty_raw) != TYPE_INT:
			Int128Math._fail(ERR_TYPE)
			return {}
		var kv: int = int(keep_floor_qty_raw)
		if kv < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		keep_norm = kv
	if min_margin_bps < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	return {
		"action_type": action_type,
		"good_id": good_id,
		"quantity_raw": qty_norm,
		"price_limit": px_norm,
		"fill_up_to_qty_raw": fill_norm,
		"keep_floor_qty_raw": keep_norm,
		"protect_cost_basis": protect_cost_basis if action_type == ACTION_SELL_TO_MARKET else false,
		"min_margin_bps": min_margin_bps,
	}


## 建立並驗證單一停靠站點字典；失敗設錯誤並回傳空字典。
static func make_stop(port_id: String, actions: Array = []) -> Dictionary:
	if port_id.is_empty():
		Int128Math._fail(ERR_VALUE)
		return {}
	return {
		"port_id": port_id,
		"actions": actions.duplicate(),
	}


const UNSET_ACTIVATED_DAY: int = -1
const DEFAULT_MAX_RECENT_LOGS: int = 20


## 玩家自動循環航線控制器（對應 Python PlayerAutoRoute，不可繼承自身 inner class）。
class RouteController extends RefCounted:
	var is_valid: bool = true
	var _stops: Array = []
	var _current_stop_index: int = FIRST_INDEX
	var _enabled: bool = true
	var _auto_repair_enabled: bool = true
	var _auto_repair_threshold_ratio: Variant = null
	var _auto_repair_target_ratio: Variant = null
	var _crew_refill_mode: String = CREW_REFILL_NONE
	var _auto_refill_armory: bool = false
	var _armory_max_price_raw: int = DEFAULT_ARMORY_MAX_PRICE_RAW
	var _account_cash_reserve_floor_raw: int = 0
	var _auto_pause_on_empty_loops: bool = false
	var _empty_loop_pause_threshold: int = DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD
	var _combat_doctrine: String = DEFAULT_COMBAT_DOCTRINE
	var _last_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _last_sell_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _last_buy_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _route_name: String = ""
	var _activated_day: int = UNSET_ACTIVATED_DAY
	var _max_recent_logs: int = DEFAULT_MAX_RECENT_LOGS
	var _recent_logs: Array = []
	var _current_loop_trade_qty_raw: int = 0
	var _consecutive_empty_loops: int = 0
	var _last_pause_reason: String = ""
	var _last_pause_tick: int = NO_ARRIVED_TICK
	var _pause_alert_seq: int = 0
	var _pause_alerts: Array = []
	var _route_pnl_bucket: Dictionary = _empty_pnl_bucket()
	var _pnl_last_snapshot: Variant = null

	static func _empty_pnl_bucket() -> Dictionary:
		return {
			"revenue_raw": 0,
			"cogs_raw": 0,
			"gross_profit_raw": 0,
			"trade_tax_raw": 0,
			"sailor_wages_raw": 0,
			"hull_repair_raw": 0,
			"sailor_recruitment_raw": 0,
			"armory_supply_raw": 0,
			"lighterage_raw": 0,
			"operating_expenses_raw": 0,
			"operating_net_profit_raw": 0,
			"completed_loops": 0,
			"avg_loop_net_profit_raw": 0,
		}

	static func _recompute_pnl(bucket: Dictionary) -> void:
		var gross: int = int(bucket["revenue_raw"]) - int(bucket["cogs_raw"])
		var opex: int = (
			int(bucket["trade_tax_raw"])
			+ int(bucket["sailor_wages_raw"])
			+ int(bucket["hull_repair_raw"])
			+ int(bucket["sailor_recruitment_raw"])
			+ int(bucket["armory_supply_raw"])
			+ int(bucket["lighterage_raw"])
		)
		var net: int = gross - opex
		bucket["gross_profit_raw"] = gross
		bucket["operating_expenses_raw"] = opex
		bucket["operating_net_profit_raw"] = net
		var loops: int = int(bucket["completed_loops"])
		bucket["avg_loop_net_profit_raw"] = int(net / loops) if loops > 0 else 0

	func stops() -> Array:
		return _stops.duplicate()

	func current_stop_index() -> int:
		return _current_stop_index

	func current_target_port_id() -> String:
		return (_stops[_current_stop_index] as Dictionary)["port_id"]

	func enabled() -> bool:
		return _enabled

	func auto_repair_enabled() -> bool:
		return _auto_repair_enabled

	func auto_repair_threshold_ratio() -> Variant:
		return _auto_repair_threshold_ratio

	func auto_repair_target_ratio() -> Variant:
		return _auto_repair_target_ratio

	func crew_refill_mode() -> String:
		return _crew_refill_mode

	func auto_refill_armory() -> bool:
		return _auto_refill_armory

	func armory_max_price_raw() -> int:
		return _armory_max_price_raw

	func account_cash_reserve_floor_raw() -> int:
		return _account_cash_reserve_floor_raw

	func auto_pause_on_empty_loops() -> bool:
		return _auto_pause_on_empty_loops

	func empty_loop_pause_threshold() -> int:
		return _empty_loop_pause_threshold

	func combat_doctrine() -> String:
		return _combat_doctrine

	func current_loop_trade_qty_raw() -> int:
		return _current_loop_trade_qty_raw

	func consecutive_empty_loops() -> int:
		return _consecutive_empty_loops

	func last_pause_reason() -> String:
		return _last_pause_reason

	func last_pause_tick() -> int:
		return _last_pause_tick

	func pause_alerts() -> Array:
		return _pause_alerts.duplicate(true)

	func pause_alert_seq() -> int:
		return _pause_alert_seq

	func restore_pause_alerts_state(seq: int, alerts: Array) -> void:
		_pause_alert_seq = maxi(0, seq)
		_pause_alerts = alerts.duplicate(true)

	func route_pnl_bucket() -> Dictionary:
		return _route_pnl_bucket.duplicate(true)

	func set_route_pnl_bucket_and_snapshot(bucket: Dictionary, snap: Variant) -> void:
		_route_pnl_bucket = _empty_pnl_bucket()
		for k in _route_pnl_bucket.keys():
			if bucket.has(k):
				_route_pnl_bucket[k] = int(bucket[k])
		_recompute_pnl(_route_pnl_bucket)
		_pnl_last_snapshot = (snap as Dictionary).duplicate() if snap is Dictionary else null

	func has_stage4_features() -> bool:
		if _crew_refill_mode != CREW_REFILL_NONE \
				or _auto_refill_armory \
				or _account_cash_reserve_floor_raw > 0 \
				or _auto_pause_on_empty_loops:
			return true
		for stop_v in _stops:
			for act_v in ((stop_v as Dictionary).get("actions", []) as Array):
				var act: Dictionary = act_v as Dictionary
				if act.get("fill_up_to_qty_raw", null) != null \
						or act.get("keep_floor_qty_raw", null) != null \
						or bool(act.get("protect_cost_basis", false)):
					return true
		return false

	func last_executed_arrived_tick() -> int:
		return _last_executed_arrived_tick

	func last_sell_executed_arrived_tick() -> int:
		return _last_sell_executed_arrived_tick

	func last_buy_executed_arrived_tick() -> int:
		return _last_buy_executed_arrived_tick

	func route_name() -> String:
		return _route_name

	func set_route_name(p_name: String) -> void:
		_route_name = p_name.strip_edges()

	func activated_day() -> int:
		return _activated_day

	func set_activated_day(day_idx: int) -> void:
		_activated_day = day_idx

	func max_recent_logs() -> int:
		return _max_recent_logs

	func set_max_recent_logs(cap: int) -> void:
		_max_recent_logs = maxi(1, cap)
		if _recent_logs.size() > _max_recent_logs:
			_recent_logs = _recent_logs.slice(_recent_logs.size() - _max_recent_logs)

	func recent_logs() -> Array:
		return _recent_logs.duplicate(true)

	func clear_recent_logs() -> void:
		_recent_logs.clear()

	func append_log_entry(entry: Dictionary) -> void:
		_recent_logs.append(entry.duplicate(true))
		var cap: int = maxi(1, _max_recent_logs)
		if _recent_logs.size() > cap:
			_recent_logs = _recent_logs.slice(_recent_logs.size() - cap)

	func pause() -> void:
		_enabled = false

	func pause_with_alert(reason: String, port_id: String, tick_idx: int, day_idx: int) -> void:
		_enabled = false
		_last_pause_reason = reason
		_last_pause_tick = tick_idx
		_pause_alert_seq += 1
		_pause_alerts.append({
			"seq": _pause_alert_seq,
			"reason": reason,
			"port_id": port_id,
			"tick": tick_idx,
			"day_index": day_idx,
		})
		if _pause_alerts.size() > MAX_PAUSE_ALERTS:
			_pause_alerts = _pause_alerts.slice(_pause_alerts.size() - MAX_PAUSE_ALERTS)

	func resume() -> void:
		_enabled = true

	func record_loop_trade_qty(qty_raw: int) -> void:
		if qty_raw > 0:
			_current_loop_trade_qty_raw += qty_raw

	func complete_loop_check(port_id: String, tick_idx: int, day_idx: int) -> bool:
		_route_pnl_bucket["completed_loops"] = int(_route_pnl_bucket["completed_loops"]) + 1
		_recompute_pnl(_route_pnl_bucket)
		if _current_loop_trade_qty_raw <= 0:
			_consecutive_empty_loops += 1
		else:
			_consecutive_empty_loops = 0
		_current_loop_trade_qty_raw = 0
		if _auto_pause_on_empty_loops and _consecutive_empty_loops >= _empty_loop_pause_threshold:
			pause_with_alert(PAUSE_REASON_EMPTY_LOOPS, port_id, tick_idx, day_idx)
			return true
		return false

	func reset_route_pnl_stats(current_fleet_snapshot: Variant = null) -> void:
		_route_pnl_bucket = _empty_pnl_bucket()
		_pnl_last_snapshot = (current_fleet_snapshot as Dictionary).duplicate() if current_fleet_snapshot is Dictionary else null

	func sync_route_pnl_from_fleet_bucket(snapshot: Dictionary, apply_delta: bool) -> void:
		if _pnl_last_snapshot == null or not (_pnl_last_snapshot is Dictionary):
			_pnl_last_snapshot = snapshot.duplicate()
			return
		if apply_delta:
			var prev: Dictionary = _pnl_last_snapshot as Dictionary
			_route_pnl_bucket["revenue_raw"] = int(_route_pnl_bucket["revenue_raw"]) + maxi(0, int(snapshot["sales_revenue_raw"]) - int(prev["sales_revenue_raw"]))
			_route_pnl_bucket["cogs_raw"] = int(_route_pnl_bucket["cogs_raw"]) + maxi(0, int(snapshot["cogs_raw"]) - int(prev["cogs_raw"]))
			_route_pnl_bucket["trade_tax_raw"] = int(_route_pnl_bucket["trade_tax_raw"]) + maxi(0, int(snapshot["trade_tax_raw"]) - int(prev["trade_tax_raw"]))
			_route_pnl_bucket["sailor_wages_raw"] = int(_route_pnl_bucket["sailor_wages_raw"]) + maxi(0, int(snapshot["crew_wages_raw"]) - int(prev["crew_wages_raw"]))
			_route_pnl_bucket["hull_repair_raw"] = int(_route_pnl_bucket["hull_repair_raw"]) + maxi(0, int(snapshot["ship_repair_raw"]) - int(prev["ship_repair_raw"]))
			_route_pnl_bucket["sailor_recruitment_raw"] = int(_route_pnl_bucket["sailor_recruitment_raw"]) + maxi(0, int(snapshot["sailor_recruitment_raw"]) - int(prev["sailor_recruitment_raw"]))
			_route_pnl_bucket["armory_supply_raw"] = int(_route_pnl_bucket["armory_supply_raw"]) + maxi(0, int(snapshot["armory_supply_raw"]) - int(prev["armory_supply_raw"]))
			_route_pnl_bucket["lighterage_raw"] = int(_route_pnl_bucket["lighterage_raw"]) + maxi(0, int(snapshot["lighterage_fee_raw"]) - int(prev["lighterage_fee_raw"]))
			_recompute_pnl(_route_pnl_bucket)
		_pnl_last_snapshot = snapshot.duplicate()

	func mark_sell_executed_for_arrival(arrived_tick: int) -> void:
		_last_sell_executed_arrived_tick = arrived_tick

	func mark_buy_executed_for_arrival(arrived_tick: int) -> void:
		_last_buy_executed_arrived_tick = arrived_tick

	func mark_executed_for_arrival(arrived_tick: int) -> void:
		_last_executed_arrived_tick = arrived_tick

	func advance_to_next_stop() -> String:
		_current_stop_index = (_current_stop_index + 1) % _stops.size()
		return (_stops[_current_stop_index] as Dictionary)["port_id"]

	func export_save_state() -> Dictionary:
		return {
			"stops": _stops.duplicate(true),
			"current_stop_index": _current_stop_index,
			"enabled": _enabled,
			"auto_repair_enabled": _auto_repair_enabled,
			"auto_repair_threshold_ratio": _auto_repair_threshold_ratio.duplicate() if _auto_repair_threshold_ratio != null else null,
			"auto_repair_target_ratio": _auto_repair_target_ratio.duplicate() if _auto_repair_target_ratio != null else null,
			"crew_refill_mode": _crew_refill_mode,
			"auto_refill_armory": _auto_refill_armory,
			"armory_max_price_raw": _armory_max_price_raw,
			"account_cash_reserve_floor_raw": _account_cash_reserve_floor_raw,
			"auto_pause_on_empty_loops": _auto_pause_on_empty_loops,
			"empty_loop_pause_threshold": _empty_loop_pause_threshold,
			"combat_doctrine": _combat_doctrine,
			"last_executed_arrived_tick": _last_executed_arrived_tick,
			"last_sell_executed_arrived_tick": _last_sell_executed_arrived_tick,
			"last_buy_executed_arrived_tick": _last_buy_executed_arrived_tick,
			"route_name": _route_name,
			"activated_day": _activated_day,
			"max_recent_logs": _max_recent_logs,
			"recent_logs": _recent_logs.duplicate(true),
			"current_loop_trade_qty_raw": _current_loop_trade_qty_raw,
			"consecutive_empty_loops": _consecutive_empty_loops,
			"last_pause_reason": _last_pause_reason,
			"last_pause_tick": _last_pause_tick,
			"pause_alert_seq": _pause_alert_seq,
			"pause_alerts": _pause_alerts.duplicate(true),
			"route_pnl_bucket": _route_pnl_bucket.duplicate(true),
			"pnl_last_snapshot": (_pnl_last_snapshot as Dictionary).duplicate() if _pnl_last_snapshot is Dictionary else null,
		}

	static func restore_save_state(st: Dictionary) -> RouteController:
		var ctrl := RouteController.new()
		var raw_stops: Array = (st["stops"] as Array).duplicate(true)
		# 向後相容舊版存檔（G6B~G9C）：補齊動作內缺省的 Stage 4 欄位
		for s_v in raw_stops:
			if s_v is Dictionary and (s_v as Dictionary).has("actions"):
				for a_v in ((s_v as Dictionary)["actions"] as Array):
					if a_v is Dictionary:
						var ad: Dictionary = a_v as Dictionary
						if not ad.has("fill_up_to_qty_raw"):
							ad["fill_up_to_qty_raw"] = null
						if not ad.has("keep_floor_qty_raw"):
							ad["keep_floor_qty_raw"] = null
						if not ad.has("protect_cost_basis"):
							ad["protect_cost_basis"] = false
						if not ad.has("min_margin_bps"):
							ad["min_margin_bps"] = DEFAULT_MIN_MARGIN_BPS
		ctrl._stops = raw_stops
		ctrl._current_stop_index = int(st["current_stop_index"])
		ctrl._enabled = bool(st["enabled"])
		ctrl._auto_repair_enabled = bool(st["auto_repair_enabled"])
		var th_v: Variant = st.get("auto_repair_threshold_ratio", null)
		ctrl._auto_repair_threshold_ratio = (th_v as PackedInt64Array).duplicate() if th_v != null else null
		var tg_v: Variant = st.get("auto_repair_target_ratio", null)
		ctrl._auto_repair_target_ratio = (tg_v as PackedInt64Array).duplicate() if tg_v != null else null
		var cm_s: String = String(st.get("crew_refill_mode", CREW_REFILL_NONE))
		ctrl._crew_refill_mode = cm_s if VALID_CREW_REFILL_MODES.find(cm_s) >= 0 else CREW_REFILL_NONE
		ctrl._auto_refill_armory = bool(st.get("auto_refill_armory", false))
		ctrl._armory_max_price_raw = maxi(0, int(st.get("armory_max_price_raw", DEFAULT_ARMORY_MAX_PRICE_RAW)))
		ctrl._account_cash_reserve_floor_raw = maxi(0, int(st.get("account_cash_reserve_floor_raw", 0)))
		ctrl._auto_pause_on_empty_loops = bool(st.get("auto_pause_on_empty_loops", false))
		ctrl._empty_loop_pause_threshold = maxi(1, int(st.get("empty_loop_pause_threshold", DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD)))
		var doc_s: String = String(st.get("combat_doctrine", DEFAULT_COMBAT_DOCTRINE))
		ctrl._combat_doctrine = doc_s if VALID_COMBAT_DOCTRINES.find(doc_s) >= 0 else DEFAULT_COMBAT_DOCTRINE
		ctrl._last_executed_arrived_tick = int(st["last_executed_arrived_tick"])
		ctrl._last_sell_executed_arrived_tick = int(st["last_sell_executed_arrived_tick"])
		ctrl._last_buy_executed_arrived_tick = int(st["last_buy_executed_arrived_tick"])
		ctrl._route_name = String(st.get("route_name", ""))
		ctrl._activated_day = int(st.get("activated_day", UNSET_ACTIVATED_DAY))
		ctrl._max_recent_logs = maxi(1, int(st.get("max_recent_logs", DEFAULT_MAX_RECENT_LOGS)))
		var raw_logs: Variant = st.get("recent_logs", [])
		if raw_logs is Array:
			ctrl._recent_logs = (raw_logs as Array).duplicate(true)
			if ctrl._recent_logs.size() > ctrl._max_recent_logs:
				ctrl._recent_logs = ctrl._recent_logs.slice(ctrl._recent_logs.size() - ctrl._max_recent_logs)
		ctrl._current_loop_trade_qty_raw = maxi(0, int(st.get("current_loop_trade_qty_raw", 0)))
		ctrl._consecutive_empty_loops = maxi(0, int(st.get("consecutive_empty_loops", 0)))
		ctrl._last_pause_reason = String(st.get("last_pause_reason", ""))
		ctrl._last_pause_tick = int(st.get("last_pause_tick", NO_ARRIVED_TICK))
		ctrl._pause_alert_seq = maxi(0, int(st.get("pause_alert_seq", 0)))
		var raw_alerts: Variant = st.get("pause_alerts", [])
		if raw_alerts is Array:
			ctrl._pause_alerts = (raw_alerts as Array).duplicate(true)
		var pnl_in: Variant = st.get("route_pnl_bucket", null)
		var snap_in: Variant = st.get("pnl_last_snapshot", null)
		if pnl_in is Dictionary:
			ctrl.set_route_pnl_bucket_and_snapshot(pnl_in as Dictionary, snap_in)
		else:
			ctrl._route_pnl_bucket = _empty_pnl_bucket()
			ctrl._pnl_last_snapshot = (snap_in as Dictionary).duplicate() if snap_in is Dictionary else null
		return ctrl


## 建立並驗證玩家自動循環航線控制器；驗證失敗回傳 null 並設定錯誤。
static func create_route(
		p_stops: Array,
		sea_chart: SeaChart,
		start_stop_index: int = FIRST_INDEX,
		p_enabled: bool = true,
		p_auto_repair_enabled: bool = true,
		p_auto_repair_threshold_ratio: Variant = null,
		p_auto_repair_target_ratio: Variant = null,
		p_route_name: String = "",
		p_activated_day: int = UNSET_ACTIVATED_DAY,
		p_max_recent_logs: int = DEFAULT_MAX_RECENT_LOGS,
		p_crew_refill_mode: String = CREW_REFILL_NONE,
		p_auto_refill_armory: bool = false,
		p_armory_max_price_raw: int = DEFAULT_ARMORY_MAX_PRICE_RAW,
		p_account_cash_reserve_floor_raw: int = 0,
		p_auto_pause_on_empty_loops: bool = false,
		p_empty_loop_pause_threshold: int = DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD,
		p_combat_doctrine: String = DEFAULT_COMBAT_DOCTRINE) -> Variant:
	Int128Math.clear_error()
	if p_stops.size() < MIN_ROUTE_STOPS:
		Int128Math._fail(ERR_VALUE)
		return null
	for s in p_stops:
		if not (s is Dictionary) or not (s as Dictionary).has("port_id"):
			Int128Math._fail(ERR_TYPE)
			return null
		var pid: String = (s as Dictionary)["port_id"]
		if not sea_chart.is_port(pid):
			Int128Math._fail(ERR_VALUE)
			return null
	for idx in range(p_stops.size()):
		var next_idx: int = (idx + 1) % p_stops.size()
		if (p_stops[idx] as Dictionary)["port_id"] == (p_stops[next_idx] as Dictionary)["port_id"]:
			Int128Math._fail(ERR_VALUE)
			return null
	if start_stop_index < FIRST_INDEX or start_stop_index >= p_stops.size():
		Int128Math._fail(ERR_VALUE)
		return null

	var zero_if: PackedInt64Array = IntFrac.zero()
	var one_if: PackedInt64Array = IntFrac.one()
	var thresh_norm: Variant = null
	if p_auto_repair_threshold_ratio != null:
		var th: PackedInt64Array = _to_int_frac(p_auto_repair_threshold_ratio)
		if th.is_empty():
			return null
		if IntFrac.cmp(th, zero_if) <= 0 or IntFrac.cmp(th, one_if) > 0:
			Int128Math._fail(ERR_VALUE)
			return null
		thresh_norm = th
	var target_norm: Variant = null
	if p_auto_repair_target_ratio != null:
		var tg: PackedInt64Array = _to_int_frac(p_auto_repair_target_ratio)
		if tg.is_empty():
			return null
		if IntFrac.cmp(tg, zero_if) <= 0 or IntFrac.cmp(tg, one_if) > 0:
			Int128Math._fail(ERR_VALUE)
			return null
		target_norm = tg
	if thresh_norm != null and target_norm != null:
		if IntFrac.cmp(thresh_norm as PackedInt64Array, target_norm as PackedInt64Array) > 0:
			Int128Math._fail(ERR_VALUE)
			return null
	if VALID_CREW_REFILL_MODES.find(p_crew_refill_mode) < 0:
		Int128Math._fail(ERR_VALUE)
		return null
	if p_armory_max_price_raw < 0 or p_account_cash_reserve_floor_raw < 0 or p_empty_loop_pause_threshold < 1:
		Int128Math._fail(ERR_VALUE)
		return null
	if VALID_COMBAT_DOCTRINES.find(p_combat_doctrine) < 0:
		Int128Math._fail(ERR_VALUE)
		return null

	var ctrl: RouteController = RouteController.new()
	ctrl._stops = p_stops.duplicate(true)
	ctrl._current_stop_index = start_stop_index
	ctrl._enabled = p_enabled
	ctrl._auto_repair_enabled = p_auto_repair_enabled
	ctrl._auto_repair_threshold_ratio = thresh_norm
	ctrl._auto_repair_target_ratio = target_norm
	ctrl._crew_refill_mode = p_crew_refill_mode
	ctrl._auto_refill_armory = p_auto_refill_armory
	ctrl._armory_max_price_raw = p_armory_max_price_raw
	ctrl._account_cash_reserve_floor_raw = p_account_cash_reserve_floor_raw
	ctrl._auto_pause_on_empty_loops = p_auto_pause_on_empty_loops
	ctrl._empty_loop_pause_threshold = p_empty_loop_pause_threshold
	ctrl._combat_doctrine = p_combat_doctrine
	ctrl._route_name = p_route_name.strip_edges()
	ctrl._activated_day = p_activated_day
	ctrl._max_recent_logs = maxi(1, p_max_recent_logs)
	ctrl._recent_logs = []
	return ctrl


static func _make_record(stop_port_id: String, action_type: String, good_id: String, qty_raw: int, net_cash_delta_raw: int) -> Dictionary:
	return {
		"stop_port_id": stop_port_id,
		"action_type": action_type,
		"good_id": good_id,
		"executed_qty_raw": qty_raw,
		"net_cash_delta_raw": net_cash_delta_raw,
	}


static func _compute_repair_check_threshold(ctrl: RouteController, hull_cfg: Dictionary) -> PackedInt64Array:
	var red_thresh: PackedInt64Array = hull_cfg["red_zone_mandatory_ratio"]
	if not ctrl.auto_repair_enabled():
		return red_thresh
	var routine_thresh: PackedInt64Array = (
		hull_cfg["routine_repair_threshold_ratio"]
		if ctrl.auto_repair_threshold_ratio() == null
		else (ctrl.auto_repair_threshold_ratio() as PackedInt64Array)
	)
	return red_thresh if IntFrac.cmp(red_thresh, routine_thresh) >= 0 else routine_thresh


static func _run_auto_repair(
		fleet: Variant,
		ctrl: RouteController,
		port_id: String,
		ledger: Ledger,
		round_index: int,
		current_tick: int,
		port_min_stay_ticks: int,
		hull_repair_manager: HullRepairManager,
		all_events: Array) -> bool:
	var opts: Dictionary = {
		"mandatory_only": not ctrl.auto_repair_enabled(),
		"routine_threshold_override": ctrl.auto_repair_threshold_ratio(),
		"routine_target_override": ctrl.auto_repair_target_ratio(),
	}
	var rep_res: Dictionary = hull_repair_manager.try_auto_repair_fleet(
		fleet.to_repair_dict(),
		port_id,
		ledger,
		round_index,
		current_tick,
		port_min_stay_ticks,
		false,
		opts
	)
	if not rep_res.get("ok", false):
		return false
	if rep_res.get("fleet_update", null) != null:
		if not fleet.apply_repair_update(rep_res["fleet_update"]):
			return false
	all_events.append_array(rep_res.get("accounting_events", []))
	return true


static func _compute_cost_basis_sell_floor(
		fleet: Variant,
		market: Market,
		good_id: String,
		min_margin_bps: int,
		base_price_limit: Variant) -> Variant:
	var avg_if: PackedInt64Array = fleet.cargo_hold.avg_unit_cost_of(good_id)
	if avg_if[NUM] <= 0:
		return base_price_limit
	var avg_bf: Array = BigFrac.from_int_frac(avg_if)
	var margin_mult_bf: Array = BigFrac.make_ints(BPS_DENOMINATOR + maxi(0, min_margin_bps), BPS_DENOMINATOR)
	var target_net_bf: Array = BigFrac.mul(avg_bf, margin_mult_bf)
	var tax_if: PackedInt64Array = market.effective_trade_tax_rate(fleet.owner_account_idx)
	var keep_bf: Array = BigFrac.sub(BigFrac.one(), BigFrac.from_int_frac(tax_if))
	var min_pretax_bf: Array = BigFrac.div(target_net_bf, keep_bf) if BigFrac.sign_of(keep_bf) > 0 else target_net_bf
	var m_scale: int = fleet.cargo_hold.money_scale
	var ceil_raw: int = BigFrac.ceil_int(BigFrac.mul(min_pretax_bf, BigFrac.from_int(m_scale)))
	var floor_bf: Array = BigFrac.make_ints(ceil_raw, m_scale)
	if base_price_limit == null:
		return floor_bf
	var base_bf: Array = _to_big_frac(base_price_limit)
	if base_bf.is_empty():
		return floor_bf
	return base_bf if BigFrac.cmp(base_bf, floor_bf) >= 0 else floor_bf


## 為停港玩家船隊執行自動循環航線五步靠港流水線，並於滿足停泊與出塢條件後推進站點並回傳下一站港 ID。
## 回傳 {"ok": bool, "records": Array, "next_port_id": Variant, "accounting_events": Array}。
static func execute_player_auto_route_at_port(
		fleet: Variant,
		auto_route: RouteController,
		market: Market,
		player_warehouse: Variant,
		ledger: Ledger,
		round_index: int,
		current_tick: int,
		port_min_stay_ticks: int,
		per_good_spaces: Variant = null,
		default_good_cargo_space: Variant = [1, 1],
		sell_unified: Callable = Callable(),
		hull_repair_manager: HullRepairManager = null,
		world_ref: Object = null,
		tavern_manager: Object = null) -> Dictionary:
	Int128Math.clear_error()
	var player_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if fleet.owner_account_ref[Fleet.ACCT_TYPE_POS] != player_type_str:
		Int128Math._fail(ERR_OWNERSHIP)
		return {"ok": false, "records": [], "next_port_id": null, "accounting_events": []}
	if not auto_route.enabled():
		return {"ok": true, "records": [], "next_port_id": null, "accounting_events": []}
	if fleet.status != Fleet.STATUS_DOCKED or fleet.current_port_id == null:
		return {"ok": true, "records": [], "next_port_id": null, "accounting_events": []}

	var port_id: String = fleet.current_port_id
	if market.city_id != port_id:
		Int128Math._fail(ERR_VALUE)
		return {"ok": false, "records": [], "next_port_id": null, "accounting_events": []}

	var resolved_ledger: Ledger = market.ledger if ledger == null else ledger
	var l4b_active: bool = hull_repair_manager != null and hull_repair_manager.enabled()
	var stage4_active: bool = auto_route.has_stage4_features()
	if l4b_active and fleet.is_repairing(current_tick):
		return {"ok": true, "records": [], "next_port_id": null, "accounting_events": []}

	var all_events: Array = []
	var target_port: String = auto_route.current_target_port_id()

	# 若船隊停靠在非目標站（例如剛切回自動航線），先檢查是否須出紅線／自動修船或已達停泊出港條件
	if port_id != target_port:
		if l4b_active:
			var hull_cfg: Dictionary = hull_repair_manager.config
			var check_thresh: PackedInt64Array = _compute_repair_check_threshold(auto_route, hull_cfg)
			if IntFrac.cmp(fleet.min_hull_ratio, check_thresh) <= 0:
				if not _run_auto_repair(fleet, auto_route, port_id, resolved_ledger, round_index, current_tick, port_min_stay_ticks, hull_repair_manager, all_events):
					return {"ok": false, "records": [], "next_port_id": null, "accounting_events": all_events}
			if fleet.is_repairing(current_tick) or IntFrac.cmp(fleet.min_hull_ratio, hull_cfg["red_zone_mandatory_ratio"]) <= 0:
				if stage4_active and not fleet.is_repairing(current_tick):
					auto_route.pause_with_alert(PAUSE_REASON_STUCK_HULL, port_id, current_tick, round_index)
				return {"ok": true, "records": [], "next_port_id": null, "accounting_events": all_events}
		if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks):
			return {"ok": true, "records": [], "next_port_id": target_port, "accounting_events": all_events}
		return {"ok": true, "records": [], "next_port_id": null, "accounting_events": all_events}

	var reserve_floor_raw: int = maxi(0, auto_route.account_cash_reserve_floor_raw())
	var records: Array = []
	var run_action: Callable = func(action: Dictionary) -> bool:
		var atype: String = action["action_type"]
		var gid: String = action["good_id"]
		if atype == ACTION_BUY_FROM_MARKET:
			var max_space_raw: int = max_loadable_units_raw(fleet, gid, per_good_spaces, default_good_cargo_space)
			if max_space_raw < 0:
				return false
			var stock_raw: int = market.max_buyable_quantity(gid)
			var desired_raw: int = stock_raw if action["quantity_raw"] == null else action["quantity_raw"]
			var cap_raw: int = maxi(0, mini(max_space_raw, mini(stock_raw, desired_raw)))
			if cap_raw > 0 and action["price_limit"] != null:
				cap_raw = max_buy_qty_within_price_limit(market, gid, action["price_limit"], cap_raw)
				if cap_raw < 0:
					return false
			if cap_raw > 0:
				var bal_raw: int = resolved_ledger.balance_of(fleet.owner_account_idx)
				if Int128Math.last_error != "":
					return false
				var usable_raw: int = maxi(0, bal_raw - reserve_floor_raw)
				cap_raw = max_affordable_buy_qty(market, gid, cap_raw, usable_raw)
				if cap_raw < 0:
					return false
			if cap_raw > 0:
				var rcpt: Dictionary = Fleet.fleet_buy_from_market(
					fleet, market, round_index, current_tick, gid, cap_raw,
					per_good_spaces, default_good_cargo_space)
				if rcpt.is_empty():
					return false
				all_events.append_array(rcpt.get("accounting_events", []))
				auto_route.record_loop_trade_qty(cap_raw)
				records.append(_make_record(port_id, atype, gid, cap_raw, (rcpt["quote"] as Dictionary)["net_cash_delta_raw"]))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_SELL_TO_MARKET:
			var in_hold_raw: int = fleet.cargo_hold.quantity_of(gid)
			var desired_s: int = in_hold_raw if action["quantity_raw"] == null else action["quantity_raw"]
			var cap_s: int = mini(in_hold_raw, desired_s)
			var eff_px: Variant = action["price_limit"]
			if bool(action.get("protect_cost_basis", false)) and cap_s > 0:
				var margin_bps: int = int(action.get("min_margin_bps", DEFAULT_MIN_MARGIN_BPS))
				eff_px = _compute_cost_basis_sell_floor(fleet, market, gid, margin_bps, eff_px)
			if sell_unified.is_valid() and cap_s > 0:
				var su_res: Variant = sell_unified.call(fleet, gid, cap_s, eff_px)
				if Int128Math.last_error != "" or not (su_res is Dictionary):
					return false
				var sud: Dictionary = su_res
				if sud.has("ok") and not sud["ok"]:
					return false
				all_events.append_array(sud.get("accounting_events", []))
				var exec_q: int = int(sud["executed_qty_raw"])
				auto_route.record_loop_trade_qty(exec_q)
				records.append(_make_record(port_id, atype, gid, exec_q, sud["net_cash_delta_raw"]))
			else:
				if cap_s > 0 and eff_px != null:
					cap_s = max_sell_qty_within_price_limit(market, gid, eff_px, cap_s)
					if cap_s < 0:
						return false
				if cap_s > 0:
					var rcpt_s: Dictionary = Fleet.fleet_sell_to_market(fleet, market, round_index, gid, cap_s)
					if rcpt_s.is_empty():
						return false
					all_events.append_array(rcpt_s.get("accounting_events", []))
					auto_route.record_loop_trade_qty(cap_s)
					records.append(_make_record(port_id, atype, gid, cap_s, (rcpt_s["quote"] as Dictionary)["net_cash_delta_raw"]))
				else:
					records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_LOAD_FROM_WAREHOUSE:
			if player_warehouse == null:
				records.append(_make_record(port_id, atype, gid, 0, 0))
				return true
			var wh_avail: int = (player_warehouse as Warehouse).quantity_of(gid)
			var keep_floor_v: Variant = action.get("keep_floor_qty_raw", null)
			if keep_floor_v != null:
				wh_avail = maxi(0, wh_avail - int(keep_floor_v))
			var max_sp_l: int = max_loadable_units_raw(fleet, gid, per_good_spaces, default_good_cargo_space)
			if max_sp_l < 0:
				return false
			var desired_l: int = wh_avail if action["quantity_raw"] == null else action["quantity_raw"]
			var load_raw: int = mini(wh_avail, mini(max_sp_l, desired_l))
			if load_raw > 0:
				var res_l: int = Fleet.transfer_warehouse_to_fleet(
					fleet, player_warehouse, current_tick, gid, load_raw,
					per_good_spaces, default_good_cargo_space)
				if res_l < 0:
					return false
				auto_route.record_loop_trade_qty(load_raw)
				records.append(_make_record(port_id, atype, gid, load_raw, 0))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_UNLOAD_TO_WAREHOUSE:
			if player_warehouse == null:
				records.append(_make_record(port_id, atype, gid, 0, 0))
				return true
			var in_hold_u: int = fleet.cargo_hold.quantity_of(gid)
			var desired_u: int = in_hold_u if action["quantity_raw"] == null else action["quantity_raw"]
			var fill_target_v: Variant = action.get("fill_up_to_qty_raw", null)
			if fill_target_v != null:
				var wh_now: int = (player_warehouse as Warehouse).quantity_of(gid)
				var need_fill: int = maxi(0, int(fill_target_v) - wh_now)
				desired_u = need_fill if action["quantity_raw"] == null else mini(need_fill, int(action["quantity_raw"]))
			var unload_raw: int = mini(in_hold_u, desired_u)
			if unload_raw > 0:
				var res_u: int = Fleet.transfer_fleet_to_warehouse(fleet, player_warehouse, gid, unload_raw)
				if res_u < 0:
					return false
				auto_route.record_loop_trade_qty(unload_raw)
				records.append(_make_record(port_id, atype, gid, unload_raw, 0))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		return true

	var run_step3_tavern: Callable = func() -> void:
		if tavern_manager == null or world_ref == null:
			return
		if not bool(tavern_manager.call("enabled")):
			return
		var mode: String = auto_route.crew_refill_mode()
		if mode == CREW_REFILL_MIN and fleet.total_crew < fleet.total_min_crew:
			tavern_manager.call("recruit_sailors", world_ref, fleet.fleet_id, fleet.total_min_crew - fleet.total_crew, "", round_index, 0)
		elif mode == CREW_REFILL_MAX:
			if fleet.total_crew < fleet.total_min_crew:
				tavern_manager.call("recruit_sailors", world_ref, fleet.fleet_id, fleet.total_min_crew - fleet.total_crew, "", round_index, 0)
			if fleet.total_crew < fleet.total_max_crew:
				tavern_manager.call("recruit_sailors", world_ref, fleet.fleet_id, fleet.total_max_crew - fleet.total_crew, "", round_index, reserve_floor_raw)
		if auto_route.auto_refill_armory() and fleet.armory_pts < fleet.armory_pts_cap:
			tavern_manager.call("supply_fleet_armory", world_ref, fleet.fleet_id, 0, auto_route.armory_max_price_raw(), round_index, reserve_floor_raw)

	var stop: Dictionary = auto_route.stops()[auto_route.current_stop_index()]
	var stop_actions: Array = stop["actions"]
	var arrived: int = fleet.arrived_tick
	if not l4b_active and not stage4_active:
		if auto_route.last_executed_arrived_tick() != arrived:
			for act in stop_actions:
				if not run_action.call(act):
					return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			auto_route.mark_sell_executed_for_arrival(arrived)
			auto_route.mark_buy_executed_for_arrival(arrived)
			auto_route.mark_executed_for_arrival(arrived)
	else:
		# 五步靠港流水線：① 先卸棧再賣出 -> ② 自動保養 -> ③ 酒館補水手與先棧後市補軍械 -> ④ 先商棧裝船再市場買入 -> ⑤ 止血檢查與離港
		if auto_route.last_sell_executed_arrived_tick() != arrived:
			for act in stop_actions:
				if String((act as Dictionary)["action_type"]) == ACTION_UNLOAD_TO_WAREHOUSE:
					if not run_action.call(act):
						return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			for act in stop_actions:
				if String((act as Dictionary)["action_type"]) == ACTION_SELL_TO_MARKET:
					if not run_action.call(act):
						return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			auto_route.mark_sell_executed_for_arrival(arrived)

		if auto_route.last_buy_executed_arrived_tick() != arrived:
			if l4b_active:
				var hull_cfg2: Dictionary = hull_repair_manager.config
				var check_thresh2: PackedInt64Array = _compute_repair_check_threshold(auto_route, hull_cfg2)
				if IntFrac.cmp(fleet.min_hull_ratio, check_thresh2) <= 0:
					var bal_now: int = resolved_ledger.balance_of(fleet.owner_account_idx)
					var is_red: bool = IntFrac.cmp(fleet.min_hull_ratio, hull_cfg2["red_zone_mandatory_ratio"]) <= 0
					if is_red or bal_now > reserve_floor_raw:
						if not _run_auto_repair(fleet, auto_route, port_id, resolved_ledger, round_index, current_tick, port_min_stay_ticks, hull_repair_manager, all_events):
							return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
				if fleet.is_repairing(current_tick):
					return {"ok": true, "records": records, "next_port_id": null, "accounting_events": all_events}
				if IntFrac.cmp(fleet.min_hull_ratio, hull_cfg2["red_zone_mandatory_ratio"]) <= 0:
					if stage4_active:
						auto_route.pause_with_alert(PAUSE_REASON_STUCK_HULL, port_id, current_tick, round_index)
					return {"ok": true, "records": records, "next_port_id": null, "accounting_events": all_events}

			run_step3_tavern.call()

			for act in stop_actions:
				if String((act as Dictionary)["action_type"]) == ACTION_LOAD_FROM_WAREHOUSE:
					if not run_action.call(act):
						return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			for act in stop_actions:
				if String((act as Dictionary)["action_type"]) == ACTION_BUY_FROM_MARKET:
					if not run_action.call(act):
						return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			auto_route.mark_buy_executed_for_arrival(arrived)
			auto_route.mark_executed_for_arrival(arrived)

	# Step 5：卡港缺員告警、連空圈止血與拔錨續航
	if stage4_active and not fleet.has_min_crew_to_depart:
		auto_route.pause_with_alert(PAUSE_REASON_STUCK_CREW, port_id, current_tick, round_index)
		return {"ok": true, "records": records, "next_port_id": null, "accounting_events": all_events}

	var next_port: Variant = null
	var can_depart_hull: bool = true
	if l4b_active:
		can_depart_hull = IntFrac.cmp(fleet.min_hull_ratio, hull_repair_manager.config["red_zone_mandatory_ratio"]) > 0
	if not fleet.is_repairing(current_tick) and can_depart_hull:
		if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks):
			var is_loop_end: bool = (auto_route.current_stop_index() + 1) % auto_route.stops().size() == 0
			if is_loop_end:
				if auto_route.complete_loop_check(port_id, current_tick, round_index):
					return {"ok": true, "records": records, "next_port_id": null, "accounting_events": all_events}
			next_port = auto_route.advance_to_next_stop()
	return {"ok": true, "records": records, "next_port_id": next_port, "accounting_events": all_events}
