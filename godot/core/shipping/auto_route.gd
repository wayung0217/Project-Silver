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

## 建立並驗證單一自動交易或倉船裝卸動作；失敗設錯誤並回傳空字典。
static func make_action(
		action_type: String,
		good_id: String,
		quantity_raw: Variant = null,
		price_limit: Variant = null) -> Dictionary:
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
	return {
		"action_type": action_type,
		"good_id": good_id,
		"quantity_raw": qty_norm,
		"price_limit": px_norm,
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
	var _last_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _last_sell_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _last_buy_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _route_name: String = ""
	var _activated_day: int = UNSET_ACTIVATED_DAY
	var _max_recent_logs: int = DEFAULT_MAX_RECENT_LOGS
	var _recent_logs: Array = []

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

	func resume() -> void:
		_enabled = true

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
			"last_executed_arrived_tick": _last_executed_arrived_tick,
			"last_sell_executed_arrived_tick": _last_sell_executed_arrived_tick,
			"last_buy_executed_arrived_tick": _last_buy_executed_arrived_tick,
			"route_name": _route_name,
			"activated_day": _activated_day,
			"max_recent_logs": _max_recent_logs,
			"recent_logs": _recent_logs.duplicate(true),
		}

	static func restore_save_state(st: Dictionary) -> RouteController:
		var ctrl := RouteController.new()
		ctrl._stops = (st["stops"] as Array).duplicate(true)
		ctrl._current_stop_index = int(st["current_stop_index"])
		ctrl._enabled = bool(st["enabled"])
		ctrl._auto_repair_enabled = bool(st["auto_repair_enabled"])
		var th_v: Variant = st.get("auto_repair_threshold_ratio", null)
		ctrl._auto_repair_threshold_ratio = (th_v as PackedInt64Array).duplicate() if th_v != null else null
		var tg_v: Variant = st.get("auto_repair_target_ratio", null)
		ctrl._auto_repair_target_ratio = (tg_v as PackedInt64Array).duplicate() if tg_v != null else null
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
		p_max_recent_logs: int = DEFAULT_MAX_RECENT_LOGS) -> Variant:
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

	var ctrl: RouteController = RouteController.new()
	ctrl._stops = p_stops.duplicate(true)
	ctrl._current_stop_index = start_stop_index
	ctrl._enabled = p_enabled
	ctrl._auto_repair_enabled = p_auto_repair_enabled
	ctrl._auto_repair_threshold_ratio = thresh_norm
	ctrl._auto_repair_target_ratio = target_norm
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


## 為停港玩家船隊執行自動循環航線當站動作，並於滿足停泊與出塢條件後推進站點並回傳下一站港 ID。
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
		hull_repair_manager: HullRepairManager = null) -> Dictionary:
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
				return {"ok": true, "records": [], "next_port_id": null, "accounting_events": all_events}
		if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks):
			return {"ok": true, "records": [], "next_port_id": target_port, "accounting_events": all_events}
		return {"ok": true, "records": [], "next_port_id": null, "accounting_events": all_events}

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
				cap_raw = max_affordable_buy_qty(market, gid, cap_raw, bal_raw)
				if cap_raw < 0:
					return false
			if cap_raw > 0:
				var rcpt: Dictionary = Fleet.fleet_buy_from_market(
					fleet, market, round_index, current_tick, gid, cap_raw,
					per_good_spaces, default_good_cargo_space)
				if rcpt.is_empty():
					return false
				all_events.append_array(rcpt.get("accounting_events", []))
				records.append(_make_record(port_id, atype, gid, cap_raw, (rcpt["quote"] as Dictionary)["net_cash_delta_raw"]))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_SELL_TO_MARKET:
			var in_hold_raw: int = fleet.cargo_hold.quantity_of(gid)
			var desired_s: int = in_hold_raw if action["quantity_raw"] == null else action["quantity_raw"]
			var cap_s: int = mini(in_hold_raw, desired_s)
			if sell_unified.is_valid() and cap_s > 0:
				var su_res: Variant = sell_unified.call(fleet, gid, cap_s, action["price_limit"])
				if Int128Math.last_error != "" or not (su_res is Dictionary):
					return false
				var sud: Dictionary = su_res
				if sud.has("ok") and not sud["ok"]:
					return false
				all_events.append_array(sud.get("accounting_events", []))
				records.append(_make_record(port_id, atype, gid, sud["executed_qty_raw"], sud["net_cash_delta_raw"]))
			else:
				if cap_s > 0 and action["price_limit"] != null:
					cap_s = max_sell_qty_within_price_limit(market, gid, action["price_limit"], cap_s)
					if cap_s < 0:
						return false
				if cap_s > 0:
					var rcpt_s: Dictionary = Fleet.fleet_sell_to_market(fleet, market, round_index, gid, cap_s)
					if rcpt_s.is_empty():
						return false
					all_events.append_array(rcpt_s.get("accounting_events", []))
					records.append(_make_record(port_id, atype, gid, cap_s, (rcpt_s["quote"] as Dictionary)["net_cash_delta_raw"]))
				else:
					records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_LOAD_FROM_WAREHOUSE:
			if player_warehouse == null:
				records.append(_make_record(port_id, atype, gid, 0, 0))
				return true
			var wh_avail: int = (player_warehouse as Warehouse).quantity_of(gid)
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
				records.append(_make_record(port_id, atype, gid, load_raw, 0))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_UNLOAD_TO_WAREHOUSE:
			if player_warehouse == null:
				records.append(_make_record(port_id, atype, gid, 0, 0))
				return true
			var in_hold_u: int = fleet.cargo_hold.quantity_of(gid)
			var desired_u: int = in_hold_u if action["quantity_raw"] == null else action["quantity_raw"]
			var unload_raw: int = mini(in_hold_u, desired_u)
			if unload_raw > 0:
				var res_u: int = Fleet.transfer_fleet_to_warehouse(fleet, player_warehouse, gid, unload_raw)
				if res_u < 0:
					return false
				records.append(_make_record(port_id, atype, gid, unload_raw, 0))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		return true

	var stop: Dictionary = auto_route.stops()[auto_route.current_stop_index()]
	var stop_actions: Array = stop["actions"]
	var arrived: int = fleet.arrived_tick
	if not l4b_active:
		if auto_route.last_executed_arrived_tick() != arrived:
			for act in stop_actions:
				if not run_action.call(act):
					return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			auto_route.mark_sell_executed_for_arrival(arrived)
			auto_route.mark_buy_executed_for_arrival(arrived)
			auto_route.mark_executed_for_arrival(arrived)
	else:
		# L4B 嚴格順序：先賣貨／卸貨 -> 檢查自動維修 -> 出塢後買貨／裝貨
		if auto_route.last_sell_executed_arrived_tick() != arrived:
			for act in stop_actions:
				var t: String = (act as Dictionary)["action_type"]
				if t == ACTION_SELL_TO_MARKET or t == ACTION_UNLOAD_TO_WAREHOUSE:
					if not run_action.call(act):
						return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			auto_route.mark_sell_executed_for_arrival(arrived)

		if auto_route.last_buy_executed_arrived_tick() != arrived:
			var hull_cfg2: Dictionary = hull_repair_manager.config
			var check_thresh2: PackedInt64Array = _compute_repair_check_threshold(auto_route, hull_cfg2)
			if IntFrac.cmp(fleet.min_hull_ratio, check_thresh2) <= 0:
				if not _run_auto_repair(fleet, auto_route, port_id, resolved_ledger, round_index, current_tick, port_min_stay_ticks, hull_repair_manager, all_events):
					return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			if fleet.is_repairing(current_tick) or IntFrac.cmp(fleet.min_hull_ratio, hull_cfg2["red_zone_mandatory_ratio"]) <= 0:
				return {"ok": true, "records": records, "next_port_id": null, "accounting_events": all_events}

			for act in stop_actions:
				var t2: String = (act as Dictionary)["action_type"]
				if t2 == ACTION_BUY_FROM_MARKET or t2 == ACTION_LOAD_FROM_WAREHOUSE:
					if not run_action.call(act):
						return {"ok": false, "records": records, "next_port_id": null, "accounting_events": all_events}
			auto_route.mark_buy_executed_for_arrival(arrived)
			auto_route.mark_executed_for_arrival(arrived)

	var next_port: Variant = null
	var can_depart_hull: bool = true
	if l4b_active:
		can_depart_hull = IntFrac.cmp(fleet.min_hull_ratio, hull_repair_manager.config["red_zone_mandatory_ratio"]) > 0
	if not fleet.is_repairing(current_tick) and can_depart_hull:
		if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks):
			next_port = auto_route.advance_to_next_stop()
	return {"ok": true, "records": records, "next_port_id": next_port, "accounting_events": all_events}
