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
const Construction = preload("res://core/economy/construction.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")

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

const DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD: int = 0
const STALLED_ACTION_DROP_COST_FLOOR: String = "drop_cost_floor"
const STALLED_ACTION_UNLOAD_TO_WAREHOUSE: String = "unload_to_warehouse"
const VALID_STALLED_ACTIONS: PackedStringArray = [
	STALLED_ACTION_DROP_COST_FLOOR,
	STALLED_ACTION_UNLOAD_TO_WAREHOUSE,
]
const DEFAULT_STALLED_ACTION: String = STALLED_ACTION_DROP_COST_FLOOR

## G15 三態動態自動貿易模式（空字串保留既有舊版／黃金測試語意）。
const ACTION_MODE_LEGACY: String = ""
const ACTION_MODE_AUTO: String = "AUTO"
const ACTION_MODE_FIXED: String = "FIXED"
const ACTION_MODE_FULL: String = "FULL"
const VALID_ACTION_MODES: PackedStringArray = [
	ACTION_MODE_LEGACY,
	ACTION_MODE_AUTO,
	ACTION_MODE_FIXED,
	ACTION_MODE_FULL,
]

## G15 規則預設值（來源：data/economy_rules.json#auto_route，僅供未注入 world_ref 之獨立單元測試保底）。
const DEFAULT_AUTO_ROUTE_RULES: Dictionary = {
	"smart_hold_buffer_pct": 5,
	"smart_hold_min_stop_share_pct": 15,
	"workshop_keep_safety_days": 10,
	"workshop_unload_target_days": 18,
	"transit_warehouse_default_target_qty": 40,
	"market_demand_horizon_pad_days": 8,
	"market_sell_max_consumption_days": 15,
	"unexplored_port_fallback_demand_qty": 10,
	"smart_hold_max_reserve_pct": 20,
	"sell_hold_for_better_port_min_gain_bps": 2500,
	"sell_hold_lookahead_max_stops": 2,
	"buy_min_profit_margin_bps": 300,
}

## G41-P3 低價抄底套利門檻：起點現價低於基準價 85% 且預估稅後淨利潤率 >= +15% 時允許補足至下游均衡水位。
const BARGAIN_BUY_BASE_PRICE_BPS: int = 8500
const BARGAIN_BUY_MIN_MARGIN_BPS: int = 1500

const FALLBACK_EQ_DAYS_SPECIALTY: int = 28
const FALLBACK_EQ_DAYS_NON_SPECIALTY: int = 10
const DEFAULT_TICKS_PER_DAY: int = 24
const PERCENT_DENOMINATOR: int = 100
const MAX_SMART_HOLD_RESERVE_PCT_CAP: int = 90
## G38 W1A CI 修復：TRADER 專線超齡貨提前清倉常數（不影響玩家船隊，且不計入 record_loop_trade_qty）。
const TRADER_LINER_DEFAULT_MAX_HOPS: int = 4  # 預設最長持貨跳數上限
const TRADER_LINER_DEFAULT_MAX_HOLD_TICKS: int = 336  # 預設最長持貨 tick 數上限（14 日）
const TRADER_LINER_OVERDUE_HOP_MARGIN: int = 1  # 距跳數上限提前清倉餘裕（達 3 跳即清）
const TRADER_LINER_OVERDUE_DAY_MARGIN: int = 1  # 距天數上限提前清倉餘裕（提前 1 日）


static func _liquidate_overdue_trader_liner_cargo(
		fleet: Variant,
		auto_route: RouteController,
		market: Market,
		player_warehouse: Variant,
		port_id: String,
		target_port: String,
		round_index: int,
		current_tick: int,
		sell_unified: Callable,
		hull_repair_manager: HullRepairManager,
		world_ref: Object,
		sold_goods_this_call: Dictionary,
		records: Array,
		all_events: Array) -> void:
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if String(fleet.owner_account_ref[Fleet.ACCT_TYPE_POS]) != trader_type_str:
		return
	var active_goods: Array = fleet.cargo_hold.list_active_goods()
	if active_goods.is_empty():
		return
	active_goods.sort()

	var max_hops: int = TRADER_LINER_DEFAULT_MAX_HOPS
	var max_hold_ticks: int = TRADER_LINER_DEFAULT_MAX_HOLD_TICKS
	var ticks_per_day: int = DEFAULT_TICKS_PER_DAY
	var min_voyage_ticks: int = 1
	var sea_chart: Variant = null
	var hull_cfg: Variant = hull_repair_manager.config if hull_repair_manager != null else null
	if world_ref != null:
		if world_ref.has_method("sea_chart"):
			sea_chart = world_ref.call("sea_chart")
		if world_ref.has_method("config"):
			var wcfg: Dictionary = world_ref.call("config") as Dictionary
			ticks_per_day = maxi(1, int(wcfg.get("ticks_per_day", DEFAULT_TICKS_PER_DAY)))
			min_voyage_ticks = maxi(1, int(wcfg.get("min_voyage_ticks", 1)))
			var cfg_h: int = int(wcfg.get("trader_max_cargo_hops", 0))
			var cfg_t: int = int(wcfg.get("trader_max_cargo_hold_ticks", 0))
			if cfg_h > 0:
				max_hops = cfg_h
			if cfg_t > 0:
				max_hold_ticks = cfg_t
		if world_ref.has_method("trader_ai_handler"):
			var tai: Variant = world_ref.call("trader_ai_handler")
			if tai != null and (tai as Object).has_method("config"):
				var tcfg: Dictionary = (tai as Object).call("config") as Dictionary
				var th: int = int(tcfg.get("max_cargo_hops", 0))
				var tt: int = int(tcfg.get("max_cargo_hold_ticks", 0))
				if th > 0:
					max_hops = th
				if tt > 0:
					max_hold_ticks = tt
		if hull_cfg == null and world_ref.has_method("hull_repair_manager"):
			var hrm: Variant = world_ref.call("hull_repair_manager")
			if hrm != null:
				hull_cfg = hrm.config

	var stops_arr: Array = auto_route.stops()
	var next_stop_port: String = target_port if port_id != target_port else String((stops_arr[(auto_route.current_stop_index() + 1) % stops_arr.size()] as Dictionary)["port_id"])
	var next_leg_ticks: int = 0
	if sea_chart != null and (not next_stop_port.is_empty()) and next_stop_port != port_id:
		var rt_r: Dictionary = (sea_chart as SeaChart).shortest_route(port_id, next_stop_port)
		if bool(rt_r.get("ok", false)):
			var total_d: PackedInt64Array = (rt_r["route"] as Dictionary)["total"] as PackedInt64Array
			var spd: PackedInt64Array = fleet.effective_speed_cells_per_tick(hull_cfg)
			if spd.size() >= 2 and int(spd[0]) > 0:
				var vt_r: Dictionary = SeaChart.compute_voyage_ticks(total_d, spd, min_voyage_ticks)
				if bool(vt_r.get("ok", false)):
					next_leg_ticks = int(vt_r["value"])

	var hop_cutoff: int = maxi(1, max_hops - TRADER_LINER_OVERDUE_HOP_MARGIN)
	var hold_cutoff: int = maxi(1, max_hold_ticks - ticks_per_day * TRADER_LINER_OVERDUE_DAY_MARGIN)
	var tracked_set: Dictionary = {}
	var has_tracked_check: bool = false
	if world_ref != null and world_ref.has_method("get_city"):
		var c_sim: Variant = world_ref.call("get_city", port_id)
		if c_sim != null:
			has_tracked_check = true
			for tg_v in c_sim.tracked_goods():
				tracked_set[String(tg_v)] = true
	var audit_on: bool = (
		world_ref != null
		and world_ref.has_method("is_audit_capture_enabled")
		and bool(world_ref.call("is_audit_capture_enabled"))
		and world_ref.has_method("set_audit_trade_context")
		and world_ref.has_method("clear_audit_trade_context")
	)

	for gid_v in active_goods:
		var gid: String = String(gid_v)
		var qty_raw: int = fleet.cargo_hold.quantity_of(gid)
		if qty_raw <= 0:
			continue
		var age_v: Variant = fleet.cargo_hold.lot_age_of(gid)
		if age_v == null:
			continue
		var age: PackedInt64Array = age_v
		var age_ticks: int = current_tick - int(age[CargoHold.AGE_FIRST_TICK])
		var is_overdue: bool = (
			int(age[CargoHold.AGE_HOPS]) >= hop_cutoff
			or age_ticks >= hold_cutoff
			or (next_leg_ticks > 0 and age_ticks + next_leg_ticks >= max_hold_ticks)
		)
		if not is_overdue:
			continue

		if player_warehouse != null:
			var tr_u: int = Fleet.transfer_fleet_to_warehouse(fleet, player_warehouse, gid, qty_raw)
			if tr_u >= 0:
				records.append(_make_record(port_id, ACTION_UNLOAD_TO_WAREHOUSE, gid, qty_raw, 0))
			continue

		if has_tracked_check and (not tracked_set.has(gid)):
			continue
		Int128Math.clear_error()
		var q_d: Dictionary = market.quote_sell(gid, qty_raw, fleet.owner_account_ref)
		if q_d.is_empty():
			Int128Math.clear_error()
			continue
		if int(q_d.get("trade_amount_raw", 0)) < int(q_d.get("city_tax_raw", 0)) + int(q_d.get("gov_tax_raw", 0)):
			continue

		if sell_unified.is_valid():
			if audit_on:
				world_ref.call("set_audit_trade_context", {
					"fleet_id": fleet.fleet_id,
					"is_liner": true,
					"intel_source": "live",
					"intel_age_days": 0,
				})
			var su_res: Variant = sell_unified.call(fleet, gid, qty_raw, null)
			if audit_on:
				if su_res is Dictionary and not (su_res as Dictionary).is_empty() and (su_res as Dictionary).has("accounting_events") and world_ref.has_method("record_audit_accounting_events"):
					world_ref.call("record_audit_accounting_events", (su_res as Dictionary)["accounting_events"], {
						"fleet_id": fleet.fleet_id,
						"is_liner": true,
						"intel_source": "live",
						"intel_age_days": 0,
					})
				world_ref.call("clear_audit_trade_context")
			if su_res is Dictionary and Int128Math.last_error == "":
				var sud: Dictionary = su_res
				if not (sud.has("ok") and not bool(sud["ok"])):
					all_events.append_array(sud.get("accounting_events", []))
					var exec_q: int = int(sud.get("executed_qty_raw", 0))
					if exec_q > 0:
						sold_goods_this_call[gid] = true
						records.append(_make_record(port_id, ACTION_SELL_TO_MARKET, gid, exec_q, int(sud.get("net_cash_delta_raw", 0))))
				else:
					Int128Math.clear_error()
			else:
				Int128Math.clear_error()
		else:
			if audit_on:
				world_ref.call("set_audit_trade_context", {
					"fleet_id": fleet.fleet_id,
					"is_liner": true,
					"intel_source": "live",
					"intel_age_days": 0,
				})
			var rcpt_s: Dictionary = Fleet.fleet_sell_to_market(fleet, market, round_index, gid, qty_raw)
			if audit_on:
				if not rcpt_s.is_empty() and rcpt_s.has("accounting_events") and world_ref.has_method("record_audit_accounting_events"):
					world_ref.call("record_audit_accounting_events", rcpt_s["accounting_events"], {
						"fleet_id": fleet.fleet_id,
						"is_liner": true,
						"intel_source": "live",
						"intel_age_days": 0,
					})
				world_ref.call("clear_audit_trade_context")
			if not rcpt_s.is_empty():
				all_events.append_array(rcpt_s.get("accounting_events", []))
				sold_goods_this_call[gid] = true
				records.append(_make_record(port_id, ACTION_SELL_TO_MARKET, gid, qty_raw, int((rcpt_s["quote"] as Dictionary)["net_cash_delta_raw"])))
			else:
				Int128Math.clear_error()


static func resolve_auto_route_rules(rules_v: Variant) -> Dictionary:
	var out: Dictionary = DEFAULT_AUTO_ROUTE_RULES.duplicate()
	if rules_v is Dictionary:
		var r_d: Dictionary = rules_v as Dictionary
		for k_v in DEFAULT_AUTO_ROUTE_RULES.keys():
			var ks: String = String(k_v)
			if r_d.has(ks) and r_d[ks] != null:
				out[ks] = maxi(0, int(r_d[ks]))
	return out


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
		min_margin_bps: int = DEFAULT_MIN_MARGIN_BPS,
		p_mode: String = ACTION_MODE_LEGACY,
		p_fixed_qty_raw: Variant = null,
		p_safety_days: int = 0,
		p_target_stock_raw: int = 0) -> Dictionary:
	if VALID_ACTION_TYPES.find(action_type) < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	if good_id.is_empty():
		Int128Math._fail(ERR_VALUE)
		return {}
	if VALID_ACTION_MODES.find(p_mode) < 0:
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
	var fixed_norm: Variant = null
	if p_fixed_qty_raw != null:
		if typeof(p_fixed_qty_raw) != TYPE_INT:
			Int128Math._fail(ERR_TYPE)
			return {}
		var fq_int: int = int(p_fixed_qty_raw)
		if fq_int < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		fixed_norm = fq_int
	if p_safety_days < 0 or p_target_stock_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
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
		"mode": p_mode,
		"fixed_qty_raw": fixed_norm,
		"safety_days": p_safety_days,
		"target_stock_raw": p_target_stock_raw,
	}


static func _effective_fixed_qty_raw(action: Dictionary) -> int:
	var fq_v: Variant = action.get("fixed_qty_raw", null)
	if fq_v != null:
		return maxi(0, int(fq_v))
	var q_v: Variant = action.get("quantity_raw", null)
	if q_v != null:
		return maxi(0, int(q_v))
	return 0


## 將無 mode 欄位之 G13/G14 舊自動航線動作字典無損遷移為 G15 三態結構。
static func migrate_legacy_action_dict(ad: Dictionary) -> Dictionary:
	var out: Dictionary = ad.duplicate(true)
	var raw_mode: String = String(out.get("mode", "")).strip_edges().to_upper()
	if raw_mode == ACTION_MODE_AUTO or raw_mode == ACTION_MODE_FIXED or raw_mode == ACTION_MODE_FULL:
		out["mode"] = raw_mode
	else:
		var fill_v: Variant = out.get("fill_up_to_qty_raw", null)
		var q_raw_v: Variant = out.get("quantity_raw", out.get("qty_raw", null))
		var q_units_v: Variant = out.get("qty_units", null)
		var is_unlim: bool = bool(out.get("unlimited", out.get("unlimited_qty", false)))
		if fill_v != null:
			out["mode"] = ACTION_MODE_AUTO
			out["target_stock_raw"] = maxi(0, int(fill_v))
			out["fixed_qty_raw"] = null
		elif is_unlim:
			out["mode"] = ACTION_MODE_FULL
			out["fixed_qty_raw"] = null
		elif q_raw_v != null and int(q_raw_v) > 0:
			out["mode"] = ACTION_MODE_FIXED
			out["fixed_qty_raw"] = int(q_raw_v)
		elif q_units_v != null and int(q_units_v) > 0:
			out["mode"] = ACTION_MODE_FIXED
			out["fixed_qty_raw"] = int(q_units_v)
		else:
			out["mode"] = ACTION_MODE_FULL
			out["fixed_qty_raw"] = null
	if not out.has("safety_days") or out["safety_days"] == null:
		out["safety_days"] = 0
	if not out.has("target_stock_raw") or out["target_stock_raw"] == null:
		var fv2: Variant = out.get("fill_up_to_qty_raw", null)
		out["target_stock_raw"] = maxi(0, int(fv2)) if fv2 != null else 0
	return out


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
	var _stalled_loops_stop_loss_threshold: int = DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD
	var _stalled_loops_action: String = DEFAULT_STALLED_ACTION
	var _combat_doctrine: String = DEFAULT_COMBAT_DOCTRINE
	var _smart_hold_reserve: bool = true
	var _last_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _last_sell_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _last_buy_executed_arrived_tick: int = NO_ARRIVED_TICK
	var _last_loop_checked_arrived_tick: int = NO_ARRIVED_TICK
	var _route_name: String = ""
	var _activated_day: int = UNSET_ACTIVATED_DAY
	var _max_recent_logs: int = DEFAULT_MAX_RECENT_LOGS
	var _recent_logs: Array = []
	var _current_loop_trade_qty_raw: int = 0
	var _consecutive_empty_loops: int = 0
	var _current_loop_sell_qty_raw: int = 0
	var _consecutive_stalled_sell_loops: int = 0
	var _stop_loss_active: bool = false
	var _stop_loss_triggered_count: int = 0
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

	func is_paused() -> bool:
		return (not _enabled) and (not _last_pause_reason.is_empty())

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

	func stalled_loops_stop_loss_threshold() -> int:
		return _stalled_loops_stop_loss_threshold

	func stalled_loops_action() -> String:
		return _stalled_loops_action

	func current_loop_sell_qty_raw() -> int:
		return _current_loop_sell_qty_raw

	func consecutive_stalled_sell_loops() -> int:
		return _consecutive_stalled_sell_loops

	func stop_loss_active() -> bool:
		return _stop_loss_active

	func stop_loss_triggered_count() -> int:
		return _stop_loss_triggered_count

	func combat_doctrine() -> String:
		return _combat_doctrine

	func smart_hold_reserve() -> bool:
		return _smart_hold_reserve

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

	func has_dynamic_features() -> bool:
		for stop_v in _stops:
			for act_v in ((stop_v as Dictionary).get("actions", []) as Array):
				var act: Dictionary = act_v as Dictionary
				if String(act.get("mode", ACTION_MODE_LEGACY)) != ACTION_MODE_LEGACY:
					return true
		return false

	func has_stage4_features() -> bool:
		if has_dynamic_features():
			return true
		if _crew_refill_mode != CREW_REFILL_NONE \
				or _auto_refill_armory \
				or _account_cash_reserve_floor_raw > 0 \
				or _auto_pause_on_empty_loops \
				or _stalled_loops_stop_loss_threshold > 0:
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

	func last_loop_checked_arrived_tick() -> int:
		return _last_loop_checked_arrived_tick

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
		if _last_pause_reason == PAUSE_REASON_EMPTY_LOOPS \
				and _last_sell_executed_arrived_tick != NO_ARRIVED_TICK \
				and _last_sell_executed_arrived_tick == _last_buy_executed_arrived_tick:
			_last_loop_checked_arrived_tick = _last_buy_executed_arrived_tick
		_consecutive_empty_loops = 0
		_current_loop_sell_qty_raw = 0
		_consecutive_stalled_sell_loops = 0
		_stop_loss_active = false
		_last_pause_reason = ""
		_enabled = true

	func record_loop_trade_qty(qty_raw: int) -> void:
		if qty_raw > 0:
			_current_loop_trade_qty_raw += qty_raw

	func record_loop_sell_qty(qty_raw: int) -> void:
		if qty_raw > 0:
			_current_loop_sell_qty_raw += qty_raw

	func clear_stop_loss_after_unload() -> void:
		_consecutive_stalled_sell_loops = 0
		_current_loop_sell_qty_raw = 0
		_stop_loss_active = false

	func complete_loop_check(port_id: String, tick_idx: int, day_idx: int, has_cargo: bool = false) -> bool:
		_route_pnl_bucket["completed_loops"] = int(_route_pnl_bucket["completed_loops"]) + 1
		_recompute_pnl(_route_pnl_bucket)
		if _current_loop_trade_qty_raw <= 0:
			_consecutive_empty_loops += 1
		else:
			_consecutive_empty_loops = 0
		_current_loop_trade_qty_raw = 0
		if has_cargo and _current_loop_sell_qty_raw <= 0:
			_consecutive_stalled_sell_loops += 1
		else:
			_consecutive_stalled_sell_loops = 0
		_current_loop_sell_qty_raw = 0
		if _stalled_loops_stop_loss_threshold > 0 and _consecutive_stalled_sell_loops >= _stalled_loops_stop_loss_threshold:
			_stop_loss_active = true
			_stop_loss_triggered_count += 1
		else:
			_stop_loss_active = false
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

	func mark_loop_checked_for_arrival(arrived_tick: int) -> void:
		_last_loop_checked_arrived_tick = arrived_tick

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
			"stalled_loops_stop_loss_threshold": _stalled_loops_stop_loss_threshold,
			"stalled_loops_action": _stalled_loops_action,
			"combat_doctrine": _combat_doctrine,
			"smart_hold_reserve": _smart_hold_reserve,
			"last_executed_arrived_tick": _last_executed_arrived_tick,
			"last_sell_executed_arrived_tick": _last_sell_executed_arrived_tick,
			"last_buy_executed_arrived_tick": _last_buy_executed_arrived_tick,
			"last_loop_checked_arrived_tick": _last_loop_checked_arrived_tick,
			"route_name": _route_name,
			"activated_day": _activated_day,
			"max_recent_logs": _max_recent_logs,
			"recent_logs": _recent_logs.duplicate(true),
			"current_loop_trade_qty_raw": _current_loop_trade_qty_raw,
			"consecutive_empty_loops": _consecutive_empty_loops,
			"current_loop_sell_qty_raw": _current_loop_sell_qty_raw,
			"consecutive_stalled_sell_loops": _consecutive_stalled_sell_loops,
			"stop_loss_active": _stop_loss_active,
			"stop_loss_triggered_count": _stop_loss_triggered_count,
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
		# 向後相容舊版存檔（G6B~G14）：補齊 Stage 4 欄位並無損遷移為 G15 三態 mode（FULL / FIXED / AUTO）
		for s_v in raw_stops:
			if s_v is Dictionary and (s_v as Dictionary).has("actions"):
				var acts_arr: Array = (s_v as Dictionary)["actions"] as Array
				for a_idx in range(acts_arr.size()):
					if acts_arr[a_idx] is Dictionary:
						var ad: Dictionary = acts_arr[a_idx] as Dictionary
						if not ad.has("fill_up_to_qty_raw"):
							ad["fill_up_to_qty_raw"] = null
						if not ad.has("keep_floor_qty_raw"):
							ad["keep_floor_qty_raw"] = null
						if not ad.has("protect_cost_basis"):
							ad["protect_cost_basis"] = false
						if not ad.has("min_margin_bps"):
							ad["min_margin_bps"] = DEFAULT_MIN_MARGIN_BPS
						if not ad.has("mode"):
							acts_arr[a_idx] = _migrate_legacy_action_in_restore(ad)
						else:
							if not ad.has("fixed_qty_raw"):
								ad["fixed_qty_raw"] = null
							if not ad.has("safety_days"):
								ad["safety_days"] = 0
							if not ad.has("target_stock_raw"):
								ad["target_stock_raw"] = 0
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
		ctrl._stalled_loops_stop_loss_threshold = maxi(0, int(st.get("stalled_loops_stop_loss_threshold", DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD)))
		var sla_s: String = String(st.get("stalled_loops_action", DEFAULT_STALLED_ACTION))
		ctrl._stalled_loops_action = sla_s if VALID_STALLED_ACTIONS.find(sla_s) >= 0 else DEFAULT_STALLED_ACTION
		var doc_s: String = String(st.get("combat_doctrine", DEFAULT_COMBAT_DOCTRINE))
		ctrl._combat_doctrine = doc_s if VALID_COMBAT_DOCTRINES.find(doc_s) >= 0 else DEFAULT_COMBAT_DOCTRINE
		ctrl._smart_hold_reserve = bool(st.get("smart_hold_reserve", true))
		ctrl._last_executed_arrived_tick = int(st["last_executed_arrived_tick"])
		ctrl._last_sell_executed_arrived_tick = int(st["last_sell_executed_arrived_tick"])
		ctrl._last_buy_executed_arrived_tick = int(st["last_buy_executed_arrived_tick"])
		ctrl._last_loop_checked_arrived_tick = int(st.get("last_loop_checked_arrived_tick", NO_ARRIVED_TICK))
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
		ctrl._current_loop_sell_qty_raw = maxi(0, int(st.get("current_loop_sell_qty_raw", 0)))
		ctrl._consecutive_stalled_sell_loops = maxi(0, int(st.get("consecutive_stalled_sell_loops", 0)))
		ctrl._stop_loss_active = bool(st.get("stop_loss_active", false))
		ctrl._stop_loss_triggered_count = maxi(0, int(st.get("stop_loss_triggered_count", 0)))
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

	static func _migrate_legacy_action_in_restore(ad: Dictionary) -> Dictionary:
		var out: Dictionary = ad.duplicate(true)
		var fill_v: Variant = out.get("fill_up_to_qty_raw", null)
		var q_raw_v: Variant = out.get("quantity_raw", out.get("qty_raw", null))
		var q_units_v: Variant = out.get("qty_units", null)
		var is_unlim: bool = bool(out.get("unlimited", out.get("unlimited_qty", false)))
		if fill_v != null:
			out["mode"] = ACTION_MODE_AUTO
			out["target_stock_raw"] = maxi(0, int(fill_v))
			out["fixed_qty_raw"] = null
		elif is_unlim:
			out["mode"] = ACTION_MODE_FULL
			out["fixed_qty_raw"] = null
		elif q_raw_v != null and int(q_raw_v) > 0:
			out["mode"] = ACTION_MODE_FIXED
			out["fixed_qty_raw"] = int(q_raw_v)
		elif q_units_v != null and int(q_units_v) > 0:
			out["mode"] = ACTION_MODE_FIXED
			out["fixed_qty_raw"] = int(q_units_v)
		else:
			out["mode"] = ACTION_MODE_FULL
			out["fixed_qty_raw"] = null
		if not out.has("safety_days") or out["safety_days"] == null:
			out["safety_days"] = 0
		if not out.has("target_stock_raw") or out["target_stock_raw"] == null:
			out["target_stock_raw"] = maxi(0, int(fill_v)) if fill_v != null else 0
		return out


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
		p_combat_doctrine: String = DEFAULT_COMBAT_DOCTRINE,
		p_smart_hold_reserve: bool = true,
		p_stalled_loops_stop_loss_threshold: int = DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD,
		p_stalled_loops_action: String = DEFAULT_STALLED_ACTION) -> Variant:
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
	if p_armory_max_price_raw < 0 or p_account_cash_reserve_floor_raw < 0 or p_empty_loop_pause_threshold < 1 or p_stalled_loops_stop_loss_threshold < 0:
		Int128Math._fail(ERR_VALUE)
		return null
	if VALID_STALLED_ACTIONS.find(p_stalled_loops_action) < 0:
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
	ctrl._stalled_loops_stop_loss_threshold = p_stalled_loops_stop_loss_threshold
	ctrl._stalled_loops_action = p_stalled_loops_action
	ctrl._combat_doctrine = p_combat_doctrine
	ctrl._smart_hold_reserve = p_smart_hold_reserve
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


static func _allocate_largest_remainder_ints(total: int, weights: Array) -> Dictionary:
	## weights 為 [[key_str, weight_int], ...]；同餘數依 key 字典序升序，跨語言 100% 決定性。
	var out: Dictionary = {}
	for wv in weights:
		var pair: Array = wv as Array
		out[String(pair[0])] = 0
	if total <= 0 or weights.is_empty():
		return out
	var sum_w: int = 0
	for wv in weights:
		var pair: Array = wv as Array
		sum_w += maxi(0, int(pair[1]))
	if sum_w <= 0:
		return out
	var used: int = 0
	var rems: Array = []
	for wv in weights:
		var pair: Array = wv as Array
		var ks: String = String(pair[0])
		var w_int: int = maxi(0, int(pair[1]))
		var num_bi: PackedInt64Array = BigInt.mul(BigInt.from_int(total), BigInt.from_int(w_int))
		var sum_bi: PackedInt64Array = BigInt.from_int(sum_w)
		var q_int: int = BigInt.to_int(BigInt.floor_div(num_bi, sum_bi))
		var r_int: int = BigInt.to_int(BigInt.sub(num_bi, BigInt.mul(BigInt.from_int(q_int), sum_bi)))
		out[ks] = q_int
		used += q_int
		rems.append([r_int, ks])
	var left: int = total - used
	if left > 0:
		rems.sort_custom(func(a: Array, b: Array) -> bool:
			if int(a[0]) != int(b[0]):
				return int(a[0]) > int(b[0])
			return String(a[1]) < String(b[1]))
		for idx in range(mini(left, rems.size())):
			var rk: String = String((rems[idx] as Array)[1])
			out[rk] = int(out[rk]) + 1
	return out


static func _get_world_auto_route_rules(world_ref: Object) -> Dictionary:
	if world_ref != null and world_ref.has_method("auto_route_rules"):
		var raw: Variant = world_ref.call("auto_route_rules")
		if raw is Dictionary:
			return resolve_auto_route_rules(raw)
	return resolve_auto_route_rules(null)


static func _get_ticks_per_day(world_ref: Object) -> int:
	if world_ref != null and world_ref.has_method("config"):
		var cfg_v: Variant = world_ref.call("config")
		if cfg_v is Dictionary:
			var tpd: int = int((cfg_v as Dictionary).get("ticks_per_day", DEFAULT_TICKS_PER_DAY))
			if tpd > 0:
				return tpd
	return DEFAULT_TICKS_PER_DAY


static func _is_player_owner_ref(owner_ref: Variant, owner_id: String, owner_type_str: String = "player") -> bool:
	if owner_ref is Array:
		var arr: Array = owner_ref as Array
		if arr.size() >= 2:
			return String(arr[0]) == owner_type_str and String(arr[1]) == owner_id
	return false


static func _resolve_merchant_warehouse(world_ref: Object, port_id: String, owner_id: String, owner_type_str: String = "player") -> Variant:
	if world_ref == null or port_id.is_empty() or owner_id.is_empty():
		return null
	if owner_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		if world_ref.has_method("get_player_warehouse"):
			return world_ref.call("get_player_warehouse", port_id, owner_id)
	elif owner_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER] and world_ref.has_method("get_trader_warehouse"):
		return world_ref.call("get_trader_warehouse", port_id, owner_id)
	elif world_ref.has_method("get_merchant_warehouse"):
		var wh_t: int = (
			Warehouse.OwnerType.TRADER
			if owner_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
			else Warehouse.OwnerType.PLAYER
		)
		return world_ref.call("get_merchant_warehouse", wh_t, port_id, owner_id)
	if world_ref.has_method("get_city"):
		var cs: Variant = world_ref.call("get_city", port_id)
		if cs is Object and (cs as Object).has_method("warehouse_registry"):
			var reg: Variant = (cs as Object).call("warehouse_registry")
			if reg is Object and (reg as Object).has_method("get_warehouse"):
				var wh_type: int = (
					Warehouse.OwnerType.PLAYER
					if owner_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
					else (Warehouse.OwnerType.TRADER if owner_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER] else -1)
				)
				if wh_type >= 0:
					var prev_err: String = Int128Math.take_error()
					var wh_v: Variant = (reg as Object).call("get_warehouse", wh_type, port_id, owner_id)
					var err_now: String = Int128Math.take_error()
					if not prev_err.is_empty():
						Int128Math._fail(prev_err)
					if err_now.is_empty() and wh_v != null:
						return wh_v
	return null


static func _keeper_lock_floor_raw(
		world_ref: Object,
		port_id: String,
		good_id: String,
		owner_type_str: String) -> int:
	## 僅對 player 船隊查詢商棧掌櫃「本棧鎖倉底線」（AI 商隊一律回傳 0）。
	if owner_type_str != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return 0
	if world_ref == null or port_id.is_empty() or good_id.is_empty():
		return 0
	if not world_ref.has_method("warehouse_keeper"):
		return 0
	var wk: Variant = world_ref.call("warehouse_keeper")
	if wk == null or not (wk is Object):
		return 0
	var wk_obj: Object = wk as Object
	if not bool(wk_obj.call("enabled")):
		return 0
	if not wk_obj.has_method("effective_lock_floor_raw"):
		return 0
	return maxi(0, int(wk_obj.call("effective_lock_floor_raw", world_ref, port_id, good_id)))


static func _workshop_daily_need_raw_bf(world_ref: Object, port_id: String, player_id: String, good_id: String, owner_type_str: String = "player") -> Array:
	if world_ref == null or port_id.is_empty() or player_id.is_empty() or good_id.is_empty():
		return BigFrac.zero()
	if not world_ref.has_method("get_city"):
		return BigFrac.zero()
	var city_sim: Variant = world_ref.call("get_city", port_id)
	if city_sim == null or not (city_sim is Object) or not (city_sim as Object).has_method("workshops"):
		return BigFrac.zero()
	var total: Array = BigFrac.zero()
	var ws_arr: Array = (city_sim as Object).call("workshops") as Array
	for ws_v in ws_arr:
		if not (ws_v is Object):
			continue
		var ws: Object = ws_v as Object
		var owner_v: Variant = ws.get("owner_account")
		if not _is_player_owner_ref(owner_v, player_id, owner_type_str):
			continue
		if bool(ws.get("is_mothballed")):
			continue
		var max_w: int = int(ws.get("max_workers"))
		var eff_max: int = int(ws.call("effective_max_workers")) if ws.has_method("effective_max_workers") else max_w
		if max_w <= 0 or eff_max <= 0:
			continue
		var act_w: int = int(ws.get("active_workers"))
		var w_cnt: int = act_w if act_w > 0 else eff_max
		var demands_v: Variant = ws.get("full_input_demands")
		if demands_v is Array:
			for row_v in (demands_v as Array):
				var row: Array = row_v as Array
				if row.size() >= 2 and String(row[0]) == good_id:
					var raw_val: int = int(row[1])
					if raw_val > 0:
						total = BigFrac.add(total, BigFrac.make_ints(raw_val * w_cnt, max_w))
		elif demands_v is Dictionary:
			var dd: Dictionary = demands_v as Dictionary
			if dd.has(good_id):
				var rv: int = int(dd[good_id])
				if rv > 0:
					total = BigFrac.add(total, BigFrac.make_ints(rv * w_cnt, max_w))
	return total


static func _has_live_player_presence(world_ref: Object, cur_port_id: String, dst_port_id: String, player_id: String, owner_type_str: String = "player") -> bool:
	if dst_port_id == cur_port_id:
		return true
	if world_ref == null or player_id.is_empty():
		return false
	if _resolve_merchant_warehouse(world_ref, dst_port_id, player_id, owner_type_str) != null:
		return true
	if world_ref.has_method("fleet_registry"):
		var reg: Object = world_ref.call("fleet_registry") as Object
		if reg != null and reg.has_method("docked_fleets_at_port"):
			var docked: Array = reg.call("docked_fleets_at_port", dst_port_id) as Array
			for fl_v in docked:
				if fl_v is Object and _is_player_owner_ref((fl_v as Object).get("owner_account_ref"), player_id, owner_type_str):
					return true
	return false


static func _estimate_voyage_days(world_ref: Object, fleet: Variant, from_port: String, to_port: String) -> int:
	if from_port == to_port or world_ref == null:
		return 1
	if not world_ref.has_method("sea_chart"):
		return 1
	var chart: SeaChart = world_ref.call("sea_chart") as SeaChart
	if chart == null:
		return 1
	var sr: Dictionary = chart.shortest_route(from_port, to_port)
	if not bool(sr.get("ok", false)):
		return 1
	var route_d: Dictionary = sr.get("route", {}) as Dictionary
	var dist_v: Variant = route_d.get("total", null)
	if not (dist_v is PackedInt64Array):
		return 1
	var dist_if: PackedInt64Array = dist_v as PackedInt64Array
	var speed_if: PackedInt64Array = fleet.effective_speed_cells_per_tick()
	if speed_if.is_empty() or speed_if[NUM] <= 0:
		speed_if = IntFrac.one()
	var vt: Dictionary = SeaChart.compute_voyage_ticks(dist_if, speed_if, 1)
	if not bool(vt.get("ok", false)):
		return 1
	var ticks: int = int(vt["value"])
	var tpd: int = _get_ticks_per_day(world_ref)
	return maxi(1, (ticks + tpd - 1) / tpd)


static func _estimate_lighterage_unit_fee_bf(
		world_ref: Object,
		fleet: Variant,
		dst_port_id: String,
		good_id: String,
		per_good_spaces: Variant,
		default_good_cargo_space: Variant) -> Array:
	if world_ref == null or not world_ref.has_method("harbor_lighterage_manager"):
		return BigFrac.zero()
	var hlm: Object = world_ref.call("harbor_lighterage_manager") as Object
	if hlm == null or not hlm.has_method("enabled") or not bool(hlm.call("enabled")):
		return BigFrac.zero()
	if not bool(fleet.has_deep_draft_ship):
		return BigFrac.zero()
	if not hlm.has_method("estimate_arrival_penalty"):
		return BigFrac.zero()
	var unit_sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(good_id, per_good_spaces, default_good_cargo_space)
	if unit_sp.is_empty():
		return BigFrac.zero()
	var pen: Dictionary = hlm.call("estimate_arrival_penalty", true, unit_sp, dst_port_id) as Dictionary
	var fee_raw: int = int(pen.get("fee_raw", 0))
	if fee_raw <= 0:
		return BigFrac.zero()
	var m_scale: int = maxi(1, int(fleet.cargo_hold.money_scale))
	return BigFrac.make_ints(fee_raw, m_scale)


static func _query_eq_days_for_market(world_ref: Object, is_specialty: bool) -> int:
	if world_ref != null and world_ref.has_method("intel_sync_hook"):
		var hook: Object = world_ref.call("intel_sync_hook") as Object
		if hook != null and hook.has_method("config"):
			var cfg_v: Variant = hook.call("config")
			if cfg_v is Dictionary:
				var cfg: Dictionary = cfg_v as Dictionary
				var k_s: String = "stale_specialty_target_days" if is_specialty else "stale_non_specialty_target_days"
				if cfg.has(k_s) and cfg[k_s] != null:
					var fv: Variant = cfg[k_s]
					if fv is PackedInt64Array:
						return maxi(0, IntFrac.floor_int(fv as PackedInt64Array))
					if fv is Array and BigFrac.is_valid(fv as Array):
						return maxi(0, BigFrac.floor_int(fv as Array))
					if typeof(fv) == TYPE_INT:
						return maxi(0, int(fv))
	return FALLBACK_EQ_DAYS_SPECIALTY if is_specialty else FALLBACK_EQ_DAYS_NON_SPECIALTY


static func _query_known_market_view(
		world_ref: Object,
		cur_port_id: String,
		dst_port_id: String,
		player_id: String,
		good_id: String,
		qty_scale: int,
		fallback_market: Market = null,
		owner_type_str: String = "player") -> Dictionary:
	## 嚴守三級非全知情報迷霧查詢公開市場視圖。observed_tick == 0 絕不讀取真實城市資料。
	if _has_live_player_presence(world_ref, cur_port_id, dst_port_id, player_id, owner_type_str):
		var mkt: Market = null
		if dst_port_id == cur_port_id and fallback_market != null:
			mkt = fallback_market
		elif world_ref != null and world_ref.has_method("get_city"):
			var cs: Object = world_ref.call("get_city", dst_port_id) as Object
			if cs != null and cs.has_method("market"):
				mkt = cs.call("market") as Market
		if mkt != null:
			var daily_if: PackedInt64Array = mkt.pricing_reference_rate.get(good_id, IntFrac.zero())
			var daily_bf: Array = BigFrac.from_int_frac(daily_if)
			var stock_raw: int = mkt.max_buyable_quantity(good_id)
			var is_spec: bool = mkt.is_specialty(good_id)
			var eq_days: int = _query_eq_days_for_market(world_ref, is_spec)
			var eq_stock_raw: int = BigFrac.floor_int(BigFrac.mul(daily_bf, BigFrac.from_int(eq_days * qty_scale)))
			var raw_sp: Array = mkt.price_model.price_at_big(good_id, stock_raw, daily_if, is_spec)
			var spot_bf: Variant = null if raw_sp.is_empty() else BigFrac.make(raw_sp[NUM], raw_sp[DEN])
			var tax_rate_bf: Array = BigFrac.zero()
			if mkt.ledger != null:
				var owner_type_enum: int = Ledger.ACCOUNT_TYPE_VALUES.find(owner_type_str)
				if owner_type_enum >= 0:
					var o_idx: int = mkt.ledger.find_account(owner_type_enum, player_id)
					if o_idx >= 0:
						tax_rate_bf = BigFrac.from_int_frac(mkt.effective_trade_tax_rate(o_idx))
			return {
				"known": true,
				"tier": "live",
				"observed_tick": 0,
				"stock_raw": stock_raw,
				"daily_bf": daily_bf,
				"eq_stock_raw": eq_stock_raw,
				"spot_price_bf": spot_bf,
				"tax_rate_bf": tax_rate_bf,
				"is_specialty": is_spec,
			}

	if world_ref != null and not player_id.is_empty() and world_ref.has_method("intel_sync_hook"):
		var hook: Object = world_ref.call("intel_sync_hook") as Object
		if hook != null and hook.has_method("owner_ledger_snapshot"):
			var o_ref: Array = [owner_type_str, player_id]
			var snaps_v: Variant = hook.call("owner_ledger_snapshot", o_ref)
			if snaps_v is Dictionary:
				var snap_v: Variant = (snaps_v as Dictionary).get(dst_port_id, null)
				if snap_v is Object and int((snap_v as Object).get("observed_tick")) > 0:
					var snap: Object = snap_v as Object
					var obs_tick2: int = int(snap.get("observed_tick"))
					var stock_raw2: int = int(snap.call("stock_of", good_id))
					var daily_bf2: Array = snap.call("consumption_of", good_id) as Array
					var is_spec2: bool = bool(snap.call("is_specialty", good_id))
					var eq_days2: int = _query_eq_days_for_market(world_ref, is_spec2)
					var eq_stock_raw2: int = BigFrac.floor_int(BigFrac.mul(daily_bf2, BigFrac.from_int(eq_days2 * qty_scale)))
					var spot_bf2: Variant = null
					if fallback_market != null:
						var d_if2: PackedInt64Array = _to_int_frac(daily_bf2)
						if not d_if2.is_empty():
							var raw_sp2: Array = fallback_market.price_model.price_at_big(good_id, stock_raw2, d_if2, is_spec2)
							if not raw_sp2.is_empty():
								spot_bf2 = BigFrac.make(raw_sp2[NUM], raw_sp2[DEN])
					var tr_v: Variant = snap.get("trade_tax_rate")
					var tax_bf2: Array = tr_v as Array if (tr_v is Array and BigFrac.is_valid(tr_v as Array)) else BigFrac.zero()
					return {
						"known": true,
						"tier": "delayed",
						"observed_tick": obs_tick2,
						"stock_raw": stock_raw2,
						"daily_bf": daily_bf2,
						"eq_stock_raw": eq_stock_raw2,
						"spot_price_bf": spot_bf2,
						"tax_rate_bf": tax_bf2,
						"is_specialty": is_spec2,
					}
	return {"known": false, "tier": "fog"}


static func _construction_shortfall_raw(
		world_ref: Object,
		port_id: String,
		player_id: String,
		good_id: String,
		owner_type_str: String = "player") -> int:
	if world_ref == null or port_id.is_empty() or player_id.is_empty() or good_id.is_empty():
		return 0
	var total_shortfall: int = 0
	if world_ref.has_method("get_city"):
		var city_sim: Variant = world_ref.call("get_city", port_id)
		if city_sim is Object and (city_sim as Object).has_method("construction_manager"):
			var cm_v: Variant = (city_sim as Object).call("construction_manager")
			if cm_v is Object and (cm_v as Object).has_method("active_projects"):
				var projs: Array = (cm_v as Object).call("active_projects") as Array
				for p_v in projs:
					if not (p_v is Dictionary):
						continue
					var proj: Dictionary = p_v as Dictionary
					if String(proj.get("status", "")) != Construction.STATUS_GATHERING_MATERIALS:
						continue
					if not _is_player_owner_ref(proj.get("owner_account", null), player_id, owner_type_str):
						continue
					total_shortfall += maxi(0, Construction.project_shortfall_of(proj, good_id))
	if world_ref.has_method("list_shipbuilding_orders"):
		var orders_v: Variant = world_ref.call(
			"list_shipbuilding_orders",
			port_id,
			[owner_type_str, player_id],
			Shipbuilding.STATUS_GATHERING_MATERIALS
		)
		if orders_v is Array:
			for o_v in (orders_v as Array):
				if not (o_v is Dictionary):
					continue
				var order: Dictionary = o_v as Dictionary
				if String(order.get("status", "")) != Shipbuilding.STATUS_GATHERING_MATERIALS:
					continue
				if String(order.get("port_id", "")) != port_id:
					continue
				if not _is_player_owner_ref(order.get("buyer_account", null), player_id, owner_type_str):
					continue
				var req_d: Dictionary = order.get("physical_required_raw", {}) as Dictionary
				var recv_d: Dictionary = order.get("physical_received_raw", {}) as Dictionary
				var req_q: int = int(req_d.get(good_id, 0))
				var recv_q: int = int(recv_d.get(good_id, 0))
				if req_q > recv_q:
					total_shortfall += (req_q - recv_q)
	return total_shortfall


static func _compute_unload_target_info(
		world_ref: Object,
		dst_port_id: String,
		player_id: String,
		good_id: String,
		target_stock_raw: int,
		qty_scale: int,
		rules: Dictionary,
		owner_type_str: String = "player") -> Dictionary:
	var ws_daily_bf: Array = _workshop_daily_need_raw_bf(world_ref, dst_port_id, player_id, good_id, owner_type_str)
	var has_ws: bool = BigFrac.sign_of(ws_daily_bf) > 0
	var build_short_raw: int = _construction_shortfall_raw(world_ref, dst_port_id, player_id, good_id, owner_type_str)
	if has_ws or build_short_raw > 0:
		var ws_tgt: int = 0
		if has_ws:
			var days: int = maxi(0, int(rules["workshop_unload_target_days"]))
			ws_tgt = BigFrac.ceil_int(BigFrac.mul(ws_daily_bf, BigFrac.from_int(days)))
		var demand_tgt: int = ws_tgt + build_short_raw
		return {
			"target_raw": maxi(target_stock_raw, demand_tgt),
			"has_workshop": has_ws,
			"ws_days_target_raw": ws_tgt,
			"build_shortfall_raw": build_short_raw,
		}
	if target_stock_raw > 0:
		return {
			"target_raw": target_stock_raw,
			"has_workshop": false,
			"ws_days_target_raw": 0,
			"build_shortfall_raw": 0,
		}
	var def_units: int = maxi(0, int(rules["transit_warehouse_default_target_qty"]))
	return {
		"target_raw": def_units * qty_scale,
		"has_workshop": false,
		"ws_days_target_raw": 0,
		"build_shortfall_raw": 0,
	}


static func _get_player_wh_qty_raw(
		world_ref: Object,
		port_id: String,
		player_id: String,
		good_id: String,
		fallback_wh: Variant,
		fallback_port_id: String,
		owner_type_str: String = "player") -> int:
	var wh: Variant = null
	if port_id == fallback_port_id and fallback_wh != null:
		wh = fallback_wh
	else:
		wh = _resolve_merchant_warehouse(world_ref, port_id, player_id, owner_type_str)
	if wh == null:
		return 0
	return int((wh as Warehouse).quantity_of(good_id))


static func _compute_reserved_for_warehouse(
		auto_route: RouteController,
		cur_stop_idx: int,
		fleet: Variant,
		world_ref: Object,
		player_id: String,
		rules: Dictionary,
		cur_wh: Variant,
		owner_type_str: String = "player") -> Dictionary:
	var stops: Array = auto_route.stops()
	var n: int = stops.size()
	var qty_scale: int = int(fleet.cargo_hold.qty_scale)
	var cur_pid: String = String((stops[cur_stop_idx] as Dictionary)["port_id"])
	var reserved: Dictionary = {}
	var blocked: Dictionary = {}
	var seen_auto_wh_pairs: Dictionary = {}

	for step in range(1, n):
		var idx: int = (cur_stop_idx + step) % n
		var st: Dictionary = stops[idx] as Dictionary
		var dst_pid: String = String(st["port_id"])
		var acts: Array = st.get("actions", []) as Array
		for a_v in acts:
			var act: Dictionary = a_v as Dictionary
			var gid: String = String(act["good_id"])
			if blocked.has(gid):
				continue
			if String(act["action_type"]) == ACTION_UNLOAD_TO_WAREHOUSE:
				var in_hold_raw: int = int(fleet.cargo_hold.quantity_of(gid))
				if in_hold_raw <= 0:
					continue
				var eff_mode: String = String(act.get("mode", ACTION_MODE_LEGACY))
				var fill_v: Variant = act.get("fill_up_to_qty_raw", null)
				var q_v: Variant = act.get("quantity_raw", null)
				if eff_mode == ACTION_MODE_FULL or (eff_mode == ACTION_MODE_LEGACY and q_v == null and fill_v == null):
					reserved[gid] = maxi(int(reserved.get(gid, 0)), in_hold_raw)
				elif eff_mode == ACTION_MODE_FIXED or (eff_mode == ACTION_MODE_LEGACY and q_v != null):
					var need_f: int = _effective_fixed_qty_raw(act)
					reserved[gid] = mini(in_hold_raw, int(reserved.get(gid, 0)) + need_f)
				else:
					var pair_key: String = "%s\t%s" % [dst_pid, gid]
					if seen_auto_wh_pairs.has(pair_key):
						continue
					seen_auto_wh_pairs[pair_key] = true
					var tgt_ov: int = int(act.get("target_stock_raw", 0))
					if tgt_ov <= 0 and fill_v != null:
						tgt_ov = int(fill_v)
					var t_info: Dictionary = _compute_unload_target_info(world_ref, dst_pid, player_id, gid, tgt_ov, qty_scale, rules, owner_type_str)
					var dst_wh_raw: int = _get_player_wh_qty_raw(world_ref, dst_pid, player_id, gid, cur_wh, cur_pid, owner_type_str)
					var gap: int = maxi(0, int(t_info["target_raw"]) - dst_wh_raw)
					reserved[gid] = mini(in_hold_raw, int(reserved.get(gid, 0)) + gap)
		for a_v in acts:
			var act2: Dictionary = a_v as Dictionary
			var at2: String = String(act2["action_type"])
			if at2 == ACTION_BUY_FROM_MARKET or at2 == ACTION_LOAD_FROM_WAREHOUSE:
				blocked[String(act2["good_id"])] = true
	return reserved


static func _compute_downstream_auto_need(
		auto_route: RouteController,
		stop_idx: int,
		good_id: String,
		action_type: String,
		cur_port_id: String,
		fleet: Variant,
		world_ref: Object,
		player_id: String,
		rules: Dictionary,
		per_good_spaces: Variant,
		default_good_cargo_space: Variant,
		origin_market: Market,
		cur_wh: Variant,
		owner_type_str: String = "player") -> Dictionary:
	var stops: Array = auto_route.stops()
	var n: int = stops.size()
	var src_pid: String = String((stops[stop_idx] as Dictionary)["port_id"])
	var qty_scale: int = int(fleet.cargo_hold.qty_scale)
	var is_wh_load: bool = (action_type == ACTION_LOAD_FROM_WAREHOUSE)
	var margin_bps: int = maxi(0, int(rules["buy_min_profit_margin_bps"]))
	var unit_sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(good_id, per_good_spaces, default_good_cargo_space)
	var unit_bf: Array = BigFrac.from_int_frac(unit_sp) if not unit_sp.is_empty() else BigFrac.one()

	var src_view: Dictionary = _query_known_market_view(world_ref, cur_port_id, src_pid, player_id, good_id, qty_scale, origin_market, owner_type_str)
	var src_spot_bf: Variant = null
	var src_buy_px_bf: Variant = null
	var src_tax_bf: Array = BigFrac.zero()
	if bool(src_view.get("known", false)):
		src_tax_bf = src_view.get("tax_rate_bf", BigFrac.zero()) as Array
		if src_view.get("spot_price_bf", null) != null:
			src_spot_bf = src_view["spot_price_bf"] as Array
			src_buy_px_bf = BigFrac.mul(src_spot_bf as Array, BigFrac.add(BigFrac.one(), src_tax_bf))

	var explicit_dests: Array = []
	for step in range(1, n):
		var idx: int = (stop_idx + step) % n
		var st: Dictionary = stops[idx] as Dictionary
		var hit_wh_reload: bool = false
		for a_v in (st.get("actions", []) as Array):
			var act: Dictionary = a_v as Dictionary
			if String(act["good_id"]) != good_id:
				continue
			var at: String = String(act["action_type"])
			if at == ACTION_SELL_TO_MARKET or at == ACTION_UNLOAD_TO_WAREHOUSE:
				explicit_dests.append([String(st["port_id"]), act])
			elif is_wh_load and at == ACTION_LOAD_FROM_WAREHOUSE:
				hit_wh_reload = true
		if hit_wh_reload:
			break

	var acc: Dictionary = {
		"total_need_raw": 0,
		"market_part_raw": 0,
		"wh_part_raw": 0,
		"ws_gap_raw": 0,
		"seen_fog": false,
		"seen_delayed": false,
		"seen_live": false,
		"best_net_sell_bf": null,
		"best_target_port_id": "",
		"best_target_tier": "",
		"best_target_obs_tick": 0,
	}
	var pad_days: int = maxi(0, int(rules["market_demand_horizon_pad_days"]))
	var fog_fallback_raw: int = maxi(0, int(rules["unexplored_port_fallback_demand_qty"])) * qty_scale
	var bps_den_bf: Array = BigFrac.from_int(BPS_DENOMINATOR)
	var bps_req_bf: Array = BigFrac.from_int(BPS_DENOMINATOR + margin_bps)

	var eval_market: Callable = func(dst_pid: String, skip_if_specialty: bool) -> void:
		if dst_pid == src_pid:
			return
		var v: Dictionary = _query_known_market_view(
			world_ref, cur_port_id, dst_pid, player_id, good_id, qty_scale, origin_market, owner_type_str
		)
		if not bool(v.get("known", false)):
			acc["seen_fog"] = true
			acc["market_part_raw"] = int(acc["market_part_raw"]) + fog_fallback_raw
			acc["total_need_raw"] = int(acc["total_need_raw"]) + fog_fallback_raw
			return
		var v_tier: String = String(v["tier"])
		if v_tier == "live":
			acc["seen_live"] = true
		else:
			acc["seen_delayed"] = true
		if skip_if_specialty and bool(v.get("is_specialty", false)):
			return
		var is_bargain_arb: bool = false
		if v.get("spot_price_bf", null) != null:
			var d_tax_bf: Array = v.get("tax_rate_bf", BigFrac.zero()) as Array
			var lt_bf: Array = _estimate_lighterage_unit_fee_bf(world_ref, fleet, dst_pid, good_id, per_good_spaces, default_good_cargo_space)
			var net_bf: Array = BigFrac.sub(BigFrac.mul(v["spot_price_bf"] as Array, BigFrac.sub(BigFrac.one(), d_tax_bf)), lt_bf)
			if BigFrac.sign_of(net_bf) > 0:
				var cur_best: Variant = acc["best_net_sell_bf"]
				var cur_pid_b: String = String(acc["best_target_port_id"])
				var is_better: bool = false
				if cur_best == null:
					is_better = true
				else:
					var cmp_v: int = BigFrac.cmp(net_bf, cur_best as Array)
					if cmp_v > 0 or (cmp_v == 0 and dst_pid < cur_pid_b):
						is_better = true
				if is_better:
					acc["best_net_sell_bf"] = net_bf
					acc["best_target_port_id"] = dst_pid
					acc["best_target_tier"] = v_tier
					acc["best_target_obs_tick"] = int(v.get("observed_tick", 0))
			if src_buy_px_bf != null:
				if BigFrac.cmp(BigFrac.mul(net_bf, bps_den_bf), BigFrac.mul(src_buy_px_bf as Array, bps_req_bf)) <= 0:
					return
				if (not is_wh_load) and src_spot_bf != null and origin_market != null and origin_market.price_model != null:
					var base_if: PackedInt64Array = origin_market.price_model.base_price_of(good_id)
					if not base_if.is_empty() and base_if[NUM] > 0:
						var base_bf: Array = BigFrac.from_int_frac(base_if)
						if BigFrac.cmp(BigFrac.mul(src_spot_bf as Array, bps_den_bf), BigFrac.mul(base_bf, BigFrac.from_int(BARGAIN_BUY_BASE_PRICE_BPS))) < 0:
							var ceil_15_v: Variant = _auto_price_ceiling_for_buy(origin_market, good_id, net_bf, BARGAIN_BUY_MIN_MARGIN_BPS, src_tax_bf)
							if ceil_15_v != null and BigFrac.cmp(src_spot_bf as Array, ceil_15_v as Array) <= 0:
								is_bargain_arb = true
		var v_days: int = _estimate_voyage_days(world_ref, fleet, src_pid, dst_pid)
		var daily_bf: Array = v["daily_bf"] as Array
		var horizon_raw: int = BigFrac.ceil_int(BigFrac.mul(daily_bf, BigFrac.from_int((v_days + pad_days) * qty_scale)))
		var surplus_raw: int = maxi(0, int(v["stock_raw"]) - int(v["eq_stock_raw"]))
		var gap_raw: int = maxi(0, horizon_raw - surplus_raw)
		if is_bargain_arb:
			gap_raw = maxi(gap_raw, horizon_raw)
		acc["market_part_raw"] = int(acc["market_part_raw"]) + gap_raw
		acc["total_need_raw"] = int(acc["total_need_raw"]) + gap_raw

	if not explicit_dests.is_empty():
		var seen_mkt_pids: Dictionary = {}
		var seen_auto_wh_pids: Dictionary = {}
		for pair_v in explicit_dests:
			var pair: Array = pair_v as Array
			var dst_pid: String = String(pair[0])
			var act: Dictionary = pair[1] as Dictionary
			var at: String = String(act["action_type"])
			if at == ACTION_UNLOAD_TO_WAREHOUSE:
				var gap_w: int = 0
				var has_ws: bool = false
				var build_short_raw: int = 0
				var m_str: String = String(act.get("mode", ACTION_MODE_LEGACY))
				if m_str == ACTION_MODE_FIXED:
					gap_w = _effective_fixed_qty_raw(act)
					has_ws = BigFrac.sign_of(_workshop_daily_need_raw_bf(world_ref, dst_pid, player_id, good_id, owner_type_str)) > 0
				elif m_str == ACTION_MODE_FULL:
					var cap_bf: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
					gap_w = BigFrac.ceil_int(BigFrac.mul(BigFrac.div(cap_bf, unit_bf), BigFrac.from_int(qty_scale)))
					has_ws = BigFrac.sign_of(_workshop_daily_need_raw_bf(world_ref, dst_pid, player_id, good_id, owner_type_str)) > 0
				else:
					if seen_auto_wh_pids.has(dst_pid):
						continue
					seen_auto_wh_pids[dst_pid] = true
					var tgt_ov: int = int(act.get("target_stock_raw", 0))
					if tgt_ov <= 0 and act.get("fill_up_to_qty_raw", null) != null:
						tgt_ov = int(act["fill_up_to_qty_raw"])
					var t_info: Dictionary = _compute_unload_target_info(world_ref, dst_pid, player_id, good_id, tgt_ov, qty_scale, rules, owner_type_str)
					has_ws = bool(t_info["has_workshop"])
					build_short_raw = int(t_info.get("build_shortfall_raw", 0))
					var dst_wh_raw: int = _get_player_wh_qty_raw(world_ref, dst_pid, player_id, good_id, cur_wh, cur_port_id, owner_type_str)
					gap_w = maxi(0, int(t_info["target_raw"]) - dst_wh_raw)
				acc["wh_part_raw"] = int(acc["wh_part_raw"]) + gap_w
				if (has_ws or build_short_raw > 0) and gap_w > 0:
					acc["ws_gap_raw"] = int(acc["ws_gap_raw"]) + gap_w
				acc["total_need_raw"] = int(acc["total_need_raw"]) + gap_w
			elif at == ACTION_SELL_TO_MARKET:
				if not seen_mkt_pids.has(dst_pid):
					seen_mkt_pids[dst_pid] = true
					var skip_spec: bool = (String(act.get("mode", ACTION_MODE_LEGACY)) == ACTION_MODE_AUTO and act.get("price_limit", null) == null)
					eval_market.call(dst_pid, skip_spec)
	else:
		for step in range(1, n):
			var idx2: int = (stop_idx + step) % n
			var dst_pid2: String = String((stops[idx2] as Dictionary)["port_id"])
			if dst_pid2 != src_pid:
				eval_market.call(dst_pid2, true)

	var seen_fog: bool = bool(acc["seen_fog"])
	var seen_live: bool = bool(acc["seen_live"])
	var seen_delayed: bool = bool(acc["seen_delayed"])
	var market_part_raw: int = int(acc["market_part_raw"])
	var wh_part_raw: int = int(acc["wh_part_raw"])
	var total_need_raw: int = int(acc["total_need_raw"])
	var best_pid_out: String = String(acc["best_target_port_id"])
	var tier_out: String = ""
	if not best_pid_out.is_empty():
		tier_out = String(acc["best_target_tier"])
	elif seen_fog and not seen_live and not seen_delayed:
		tier_out = "fog"
	elif seen_delayed:
		tier_out = "delayed"
	else:
		tier_out = "live"

	var unit_slot_profit_bf: Variant = null
	var is_profitable: bool = false
	var best_ns_v: Variant = acc["best_net_sell_bf"]
	if best_ns_v != null and src_buy_px_bf != null and BigFrac.sign_of(unit_bf) > 0:
		unit_slot_profit_bf = BigFrac.div(BigFrac.sub(best_ns_v as Array, src_buy_px_bf as Array), unit_bf)
		is_profitable = BigFrac.cmp(BigFrac.mul(best_ns_v as Array, bps_den_bf), BigFrac.mul(src_buy_px_bf as Array, bps_req_bf)) > 0
	elif is_wh_load and best_ns_v != null and BigFrac.sign_of(best_ns_v as Array) > 0 and BigFrac.sign_of(unit_bf) > 0:
		unit_slot_profit_bf = BigFrac.div(best_ns_v as Array, unit_bf)
		is_profitable = true

	var m_u: int = (market_part_raw + qty_scale - 1) / qty_scale if market_part_raw > 0 else 0
	var w_u: int = (wh_part_raw + qty_scale - 1) / qty_scale if wh_part_raw > 0 else 0
	var sum_zh: String = ""
	if seen_fog and m_u > 0 and w_u == 0 and not seen_live and not seen_delayed:
		sum_zh = "下游未探明港採保守試探配額 %d 件" % m_u
	elif m_u > 0 and w_u > 0:
		sum_zh = "下游市集缺口 %d 件與商棧缺口 %d 件" % [m_u, w_u]
	elif w_u > 0:
		sum_zh = "下游自家商棧缺口 %d 件" % w_u
	else:
		sum_zh = "下游市集缺口 %d 件" % m_u
	return {
		"need_raw": total_need_raw,
		"wh_part_raw": wh_part_raw,
		"ws_gap_raw": int(acc["ws_gap_raw"]),
		"tier": tier_out,
		"summary": sum_zh,
		"best_net_sell_bf": best_ns_v,
		"best_target_port_id": best_pid_out,
		"best_target_obs_tick": int(acc["best_target_obs_tick"]),
		"unit_slot_profit_bf": unit_slot_profit_bf,
		"src_tax_rate_bf": src_tax_bf,
		"is_profitable": is_profitable,
	}


static func _auto_price_ceiling_for_buy(
		market: Market,
		good_id: String,
		best_net_sell_bf: Variant,
		margin_bps: int = 0,
		src_tax_rate_bf: Variant = null) -> Variant:
	if best_net_sell_bf != null and BigFrac.sign_of(best_net_sell_bf as Array) > 0:
		var eff_margin: int = maxi(0, margin_bps)
		var tax_bf: Array = src_tax_rate_bf as Array if (src_tax_rate_bf is Array and BigFrac.is_valid(src_tax_rate_bf as Array)) else BigFrac.zero()
		var num_bf: Array = BigFrac.mul(best_net_sell_bf as Array, BigFrac.from_int(BPS_DENOMINATOR))
		var den_bf: Array = BigFrac.mul(BigFrac.from_int(BPS_DENOMINATOR + eff_margin), BigFrac.add(BigFrac.one(), tax_bf))
		return BigFrac.div(num_bf, den_bf)
	if market != null and market.price_model != null:
		var bp_if: PackedInt64Array = market.price_model.base_price_of(good_id)
		if not bp_if.is_empty() and bp_if[NUM] > 0:
			var bp_bf: Array = BigFrac.from_int_frac(bp_if)
			var profiles_v: Variant = market.price_model.get("_profiles")
			if profiles_v is Dictionary and (profiles_v as Dictionary).has(good_id):
				var prof: Dictionary = (profiles_v as Dictionary)[good_id] as Dictionary
				if prof.has("band2_half_swing_ratio"):
					var hs_if: PackedInt64Array = prof["band2_half_swing_ratio"] as PackedInt64Array
					if not hs_if.is_empty() and hs_if[NUM] > 0:
						return BigFrac.mul(bp_bf, BigFrac.add(BigFrac.one(), BigFrac.from_int_frac(hs_if)))
			return bp_bf
	return null


static func _compute_expected_freed_slots(
		auto_route: RouteController,
		cur_stop_idx: int,
		stop_demand_slots: Dictionary,
		fleet: Variant,
		world_ref: Object,
		player_id: String,
		rules: Dictionary,
		per_good_spaces: Variant,
		default_good_cargo_space: Variant,
		origin_market: Market,
		cur_wh: Variant,
		owner_type_str: String = "player") -> int:
	var stops: Array = auto_route.stops()
	var n: int = stops.size()
	var next_buy_step: int = 0
	for step in range(1, n):
		var idx: int = (cur_stop_idx + step) % n
		if int(stop_demand_slots.get(idx, 0)) > 0:
			next_buy_step = step
			break
	if next_buy_step <= 0:
		return 0

	var qty_scale: int = int(fleet.cargo_hold.qty_scale)
	var cur_pid: String = String((stops[cur_stop_idx] as Dictionary)["port_id"])
	var rem_hold: Dictionary = {}
	for g_s in fleet.cargo_hold.list_goods():
		var q_h: int = int(fleet.cargo_hold.quantity_of(g_s))
		if q_h > 0:
			rem_hold[g_s] = q_h
	if rem_hold.is_empty():
		return 0

	var freed_bf: Array = BigFrac.zero()
	var cap_days: int = maxi(0, int(rules["market_sell_max_consumption_days"]))
	for step in range(1, next_buy_step + 1):
		var idx2: int = (cur_stop_idx + step) % n
		var st: Dictionary = stops[idx2] as Dictionary
		var dst_pid: String = String(st["port_id"])
		var acts: Array = st.get("actions", []) as Array
		var reserved_at_stop: Dictionary = _compute_reserved_for_warehouse(auto_route, idx2, fleet, world_ref, player_id, rules, cur_wh, owner_type_str)
		for a_v in acts:
			var act: Dictionary = a_v as Dictionary
			if String(act["action_type"]) != ACTION_UNLOAD_TO_WAREHOUSE:
				continue
			var gid: String = String(act["good_id"])
			var avail: int = int(rem_hold.get(gid, 0))
			if avail <= 0:
				continue
			var wh_obj: Variant = null
			if dst_pid == cur_pid and cur_wh != null:
				wh_obj = cur_wh
			else:
				wh_obj = _resolve_merchant_warehouse(world_ref, dst_pid, player_id, owner_type_str)
			if wh_obj == null:
				continue
			var freed: int = 0
			var m_s: String = String(act.get("mode", ACTION_MODE_LEGACY))
			if m_s == ACTION_MODE_FULL:
				freed = avail
			elif m_s == ACTION_MODE_FIXED:
				freed = mini(avail, _effective_fixed_qty_raw(act))
			else:
				var tgt_ov: int = int(act.get("target_stock_raw", 0))
				if tgt_ov <= 0 and act.get("fill_up_to_qty_raw", null) != null:
					tgt_ov = int(act["fill_up_to_qty_raw"])
				var t_info: Dictionary = _compute_unload_target_info(world_ref, dst_pid, player_id, gid, tgt_ov, qty_scale, rules, owner_type_str)
				var dst_wh_raw: int = int((wh_obj as Warehouse).quantity_of(gid))
				freed = mini(avail, maxi(0, int(t_info["target_raw"]) - dst_wh_raw))
			if freed > 0:
				rem_hold[gid] = avail - freed
				var sp_if: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_spaces, default_good_cargo_space)
				var sp_bf: Array = BigFrac.from_int_frac(sp_if) if not sp_if.is_empty() else BigFrac.one()
				freed_bf = BigFrac.add(freed_bf, BigFrac.mul(BigFrac.make_ints(freed, qty_scale), sp_bf))
		for a_v2 in acts:
			var act2: Dictionary = a_v2 as Dictionary
			if String(act2["action_type"]) != ACTION_SELL_TO_MARKET:
				continue
			var gid2: String = String(act2["good_id"])
			var avail_h: int = int(rem_hold.get(gid2, 0))
			if avail_h <= 0:
				continue
			var res_raw: int = int(reserved_at_stop.get(gid2, 0))
			var avail2: int = maxi(0, avail_h - res_raw)
			if avail2 <= 0:
				continue
			var v: Dictionary = _query_known_market_view(world_ref, cur_pid, dst_pid, player_id, gid2, qty_scale, origin_market, owner_type_str)
			if not bool(v.get("known", false)):
				continue
			var m_s2: String = String(act2.get("mode", ACTION_MODE_LEGACY))
			if m_s2 == ACTION_MODE_AUTO and act2.get("price_limit", null) == null and bool(v.get("is_specialty", false)):
				continue
			var freed2: int = 0
			if m_s2 == ACTION_MODE_FULL:
				freed2 = avail2
			elif m_s2 == ACTION_MODE_FIXED:
				freed2 = mini(avail2, _effective_fixed_qty_raw(act2))
			else:
				var daily_bf: Array = v["daily_bf"] as Array
				if BigFrac.sign_of(daily_bf) > 0:
					var cap_raw: int = BigFrac.ceil_int(BigFrac.mul(daily_bf, BigFrac.from_int(cap_days * qty_scale)))
					freed2 = mini(avail2, cap_raw)
				else:
					freed2 = avail2
			if freed2 > 0:
				rem_hold[gid2] = avail_h - freed2
				var sp_if2: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid2, per_good_spaces, default_good_cargo_space)
				var sp_bf2: Array = BigFrac.from_int_frac(sp_if2) if not sp_if2.is_empty() else BigFrac.one()
				freed_bf = BigFrac.add(freed_bf, BigFrac.mul(BigFrac.make_ints(freed2, qty_scale), sp_bf2))
	return BigFrac.floor_int(freed_bf)


static func _find_better_lookahead_sell_port(
		auto_route: RouteController,
		cur_stop_idx: int,
		good_id: String,
		market: Market,
		fleet: Variant,
		world_ref: Object,
		player_id: String,
		rules: Dictionary,
		per_good_spaces: Variant,
		default_good_cargo_space: Variant,
		owner_type_str: String = "player") -> Dictionary:
	var stops: Array = auto_route.stops()
	var n: int = stops.size()
	var max_look: int = mini(maxi(0, int(rules["sell_hold_lookahead_max_stops"])), n - 1)
	if max_look <= 0:
		return {"port_id": "", "gain_pct": 0}
	var min_gain_bps: int = maxi(0, int(rules["sell_hold_for_better_port_min_gain_bps"]))
	var qty_scale: int = int(fleet.cargo_hold.qty_scale)
	var cur_pid: String = String((stops[cur_stop_idx] as Dictionary)["port_id"])

	var cur_view: Dictionary = _query_known_market_view(world_ref, cur_pid, cur_pid, player_id, good_id, qty_scale, market, owner_type_str)
	if not bool(cur_view.get("known", false)) or cur_view.get("spot_price_bf", null) == null:
		return {"port_id": "", "gain_pct": 0}
	var cur_tax_bf: Array = cur_view.get("tax_rate_bf", BigFrac.zero()) as Array
	var cur_lt_bf: Array = _estimate_lighterage_unit_fee_bf(world_ref, fleet, cur_pid, good_id, per_good_spaces, default_good_cargo_space)
	var cur_net_bf: Array = BigFrac.sub(BigFrac.mul(cur_view["spot_price_bf"] as Array, BigFrac.sub(BigFrac.one(), cur_tax_bf)), cur_lt_bf)
	if BigFrac.sign_of(cur_net_bf) <= 0:
		return {"port_id": "", "gain_pct": 0}

	var bps_den_bf: Array = BigFrac.from_int(BPS_DENOMINATOR)
	var bps_req_bf: Array = BigFrac.from_int(BPS_DENOMINATOR + min_gain_bps)
	var threshold_lhs_req: Array = BigFrac.mul(cur_net_bf, bps_req_bf)

	var best_pid: String = ""
	var best_net_bf: Variant = null
	var best_gain_pct: int = 0
	for step in range(1, max_look + 1):
		var idx: int = (cur_stop_idx + step) % n
		var st: Dictionary = stops[idx] as Dictionary
		var dst_pid: String = String(st["port_id"])
		if dst_pid == cur_pid:
			continue
		var has_sell: bool = false
		for a_v in (st.get("actions", []) as Array):
			var act: Dictionary = a_v as Dictionary
			if String(act["action_type"]) == ACTION_SELL_TO_MARKET and String(act["good_id"]) == good_id:
				has_sell = true
				break
		if not has_sell:
			continue
		var v: Dictionary = _query_known_market_view(world_ref, cur_pid, dst_pid, player_id, good_id, qty_scale, market, owner_type_str)
		if not bool(v.get("known", false)) or bool(v.get("is_specialty", false)):
			continue
		var daily_bf: Array = v.get("daily_bf", BigFrac.zero()) as Array
		if BigFrac.sign_of(daily_bf) <= 0 or v.get("spot_price_bf", null) == null:
			continue
		var dst_tax_bf: Array = v.get("tax_rate_bf", BigFrac.zero()) as Array
		var dst_lt_bf: Array = _estimate_lighterage_unit_fee_bf(world_ref, fleet, dst_pid, good_id, per_good_spaces, default_good_cargo_space)
		var dst_net_bf: Array = BigFrac.sub(BigFrac.mul(v["spot_price_bf"] as Array, BigFrac.sub(BigFrac.one(), dst_tax_bf)), dst_lt_bf)
		if BigFrac.cmp(BigFrac.mul(dst_net_bf, bps_den_bf), threshold_lhs_req) >= 0:
			var is_better: bool = false
			if best_net_bf == null:
				is_better = true
			else:
				var cmp_b: int = BigFrac.cmp(dst_net_bf, best_net_bf as Array)
				if cmp_b > 0 or (cmp_b == 0 and dst_pid < best_pid):
					is_better = true
			if is_better:
				best_net_bf = dst_net_bf
				best_pid = dst_pid
				best_gain_pct = BigFrac.floor_int(BigFrac.div(BigFrac.mul(BigFrac.sub(dst_net_bf, cur_net_bf), BigFrac.from_int(PERCENT_DENOMINATOR)), cur_net_bf))
	return {"port_id": best_pid, "gain_pct": best_gain_pct}


static func _entry_priority_tier(e: Dictionary) -> int:
	if int(e["ws_gap_cells"]) > 0:
		return 0
	if bool(e["is_profitable"]) and e["unit_slot_profit_bf"] != null:
		return 1
	if int(e["wh_part_raw"]) > 0 and int(e["need_raw"]) > 0:
		return 2
	if String(e["tier"]) == "fog" and int(e["need_raw"]) > 0:
		return 3
	return 9


## 純函數計算單站各動作動態配額、每格淨利貪婪滿載、動態智慧留艙與跨站惜售（供靠港實跑與 UI 預估共用）。
static func compute_stop_plan(
		fleet: Variant,
		auto_route: RouteController,
		stop_index: int,
		market: Market,
		player_warehouse: Variant,
		per_good_spaces: Variant = null,
		default_good_cargo_space: Variant = [1, 1],
		world_ref: Object = null,
		rules_override: Variant = null) -> Dictionary:
	var rules: Dictionary = resolve_auto_route_rules(rules_override) if rules_override != null else _get_world_auto_route_rules(world_ref)
	var qty_scale: int = int(fleet.cargo_hold.qty_scale)
	var player_id: String = String(fleet.owner_account_ref[Fleet.ACCT_ENTITY_POS])
	var owner_type_str: String = String(fleet.owner_account_ref[Fleet.ACCT_TYPE_POS])
	var stops: Array = auto_route.stops()
	var n: int = stops.size()
	var stop: Dictionary = stops[stop_index] as Dictionary
	var cur_pid: String = String(stop["port_id"])
	var stop_actions: Array = stop.get("actions", []) as Array

	var reserved: Dictionary = _compute_reserved_for_warehouse(auto_route, stop_index, fleet, world_ref, player_id, rules, player_warehouse, owner_type_str)
	var total_slots: int = BigFrac.floor_int(BigFrac.from_int_frac(fleet.total_cargo_capacity))
	var rem_bf: Array = fleet.remaining_cargo_space_big(per_good_spaces, default_good_cargo_space)
	var rem_slots_now: int = 0 if rem_bf.is_empty() else maxi(0, BigFrac.floor_int(rem_bf))
	var buf_pct: int = clampi(int(rules["smart_hold_buffer_pct"]), 0, 99)
	var max_reserve_pct: int = clampi(int(rules["smart_hold_max_reserve_pct"]), 0, MAX_SMART_HOLD_RESERVE_PCT_CAP)
	var margin_bps: int = maxi(0, int(rules["buy_min_profit_margin_bps"]))

	var stop_auto_goods: Dictionary = {}
	var stop_demand_slots: Dictionary = {}
	for s_i in range(n):
		var st: Dictionary = stops[s_i] as Dictionary
		var acts_s: Array = st.get("actions", []) as Array
		var entries: Array = []
		var sum_cells: int = 0
		for a_i in range(acts_s.size()):
			var act: Dictionary = acts_s[a_i] as Dictionary
			var at: String = String(act["action_type"])
			if String(act.get("mode", ACTION_MODE_LEGACY)) == ACTION_MODE_AUTO and (at == ACTION_BUY_FROM_MARKET or at == ACTION_LOAD_FROM_WAREHOUSE):
				var gid: String = String(act["good_id"])
				var dn: Dictionary = _compute_downstream_auto_need(
					auto_route, s_i, gid, at, cur_pid, fleet, world_ref, player_id, rules,
					per_good_spaces, default_good_cargo_space,
					market if s_i == stop_index else null,
					player_warehouse,
					owner_type_str
				)
				var need_raw: int = int(dn["need_raw"])
				var ws_gap_raw: int = int(dn["ws_gap_raw"])
				if s_i == stop_index:
					var in_hold_i: int = int(fleet.cargo_hold.quantity_of(gid))
					need_raw = maxi(0, need_raw - in_hold_i)
					ws_gap_raw = maxi(0, ws_gap_raw - in_hold_i)
				var unit_sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_spaces, default_good_cargo_space)
				var unit_bf: Array = BigFrac.from_int_frac(unit_sp) if not unit_sp.is_empty() else BigFrac.one()
				var cells: int = 0
				if need_raw > 0 and not unit_sp.is_empty():
					cells = BigFrac.ceil_int(BigFrac.mul(BigFrac.make_ints(need_raw, qty_scale), unit_bf))
				var ws_gap_cells: int = 0
				if ws_gap_raw > 0 and not unit_sp.is_empty():
					ws_gap_cells = BigFrac.ceil_int(BigFrac.mul(BigFrac.make_ints(ws_gap_raw, qty_scale), unit_bf))
				entries.append({
					"a_i": a_i,
					"act": act,
					"good_id": gid,
					"unit_bf": unit_bf,
					"need_raw": need_raw,
					"cells": cells,
					"wh_part_raw": int(dn["wh_part_raw"]),
					"ws_gap_raw": ws_gap_raw,
					"ws_gap_cells": ws_gap_cells,
					"tier": String(dn["tier"]),
					"summary": String(dn["summary"]),
					"best_net_sell_bf": dn["best_net_sell_bf"],
					"best_target_port_id": String(dn["best_target_port_id"]),
					"best_target_obs_tick": int(dn["best_target_obs_tick"]),
					"unit_slot_profit_bf": dn["unit_slot_profit_bf"],
					"src_tax_rate_bf": dn["src_tax_rate_bf"],
					"is_profitable": bool(dn["is_profitable"]),
				})
				sum_cells += cells
		if not entries.is_empty():
			stop_auto_goods[s_i] = entries
			stop_demand_slots[s_i] = sum_cells

	var other_auto_stops: Array = []
	for k_v in stop_auto_goods.keys():
		var ki: int = int(k_v)
		if ki != stop_index and int(stop_demand_slots.get(ki, 0)) > 0:
			other_auto_stops.append(ki)
	var use_smart_hold: bool = auto_route.smart_hold_reserve() and other_auto_stops.size() >= 1
	var usable_slots: int = (total_slots * (PERCENT_DENOMINATOR - buf_pct)) / PERCENT_DENOMINATOR
	var held_over_slots: int = maxi(0, total_slots - rem_slots_now)

	var cur_stop_auto_slot_cap: int = rem_slots_now
	var other_hold_share_pct: int = 0
	var expected_freed_slots: int = 0
	var effective_reserve_slots: int = 0
	if use_smart_hold and stop_auto_goods.has(stop_index):
		var max_reserve_cap: int = (usable_slots * max_reserve_pct) / PERCENT_DENOMINATOR
		var downstream_need_slots: int = 0
		for os_v in other_auto_stops:
			downstream_need_slots += int(stop_demand_slots.get(int(os_v), 0))
		expected_freed_slots = _compute_expected_freed_slots(
			auto_route, stop_index, stop_demand_slots, fleet, world_ref, player_id, rules,
			per_good_spaces, default_good_cargo_space, market, player_warehouse, owner_type_str
		)
		effective_reserve_slots = maxi(0, mini(downstream_need_slots, max_reserve_cap) - expected_freed_slots)
		cur_stop_auto_slot_cap = mini(rem_slots_now, maxi(0, usable_slots - held_over_slots - effective_reserve_slots))
		if total_slots > 0:
			var other_slots: int = maxi(0, total_slots - cur_stop_auto_slot_cap)
			other_hold_share_pct = mini(PERCENT_DENOMINATOR, (other_slots * PERCENT_DENOMINATOR) / total_slots)

	var slot_budget_by_action: Dictionary = {}
	var greedy_est_by_action: Dictionary = {}
	var greedy_px_by_action: Dictionary = {}
	var greedy_tier_by_action: Dictionary = {}
	var greedy_buy_order: Array = []
	var cur_auto_lookup: Dictionary = {}

	if stop_auto_goods.has(stop_index):
		var cur_entries: Array = (stop_auto_goods[stop_index] as Array).duplicate()
		for e_v in cur_entries:
			var e: Dictionary = e_v as Dictionary
			cur_auto_lookup[int(e["a_i"])] = e
		cur_entries.sort_custom(func(ea_v: Variant, eb_v: Variant) -> bool:
			var ea: Dictionary = ea_v as Dictionary
			var eb: Dictionary = eb_v as Dictionary
			var ta: int = _entry_priority_tier(ea)
			var tb: int = _entry_priority_tier(eb)
			if ta != tb:
				return ta < tb
			if ta == 0:
				var wa: int = int(ea["ws_gap_cells"])
				var wb: int = int(eb["ws_gap_cells"])
				if wa != wb:
					return wa > wb
			elif ta == 1:
				var cmp_p: int = BigFrac.cmp(ea["unit_slot_profit_bf"] as Array, eb["unit_slot_profit_bf"] as Array)
				if cmp_p != 0:
					return cmp_p > 0
			elif ta == 2:
				var ca: int = int(ea["cells"])
				var cb: int = int(eb["cells"])
				if ca != cb:
					return ca > cb
			var ga: String = String(ea["good_id"])
			var gb: String = String(eb["good_id"])
			if ga != gb:
				return ga < gb
			return int(ea["a_i"]) < int(eb["a_i"])
		)

		var rem_budget_bf: Array = BigFrac.from_int(maxi(0, cur_stop_auto_slot_cap))
		var sim_loaded: Dictionary = {}
		for e_v2 in cur_entries:
			var e2: Dictionary = e_v2 as Dictionary
			var a_i2: int = int(e2["a_i"])
			var act2: Dictionary = e2["act"] as Dictionary
			var at2: String = String(act2["action_type"])
			var gid2: String = String(e2["good_id"])
			var unit_bf2: Array = e2["unit_bf"] as Array
			var pt2: int = _entry_priority_tier(e2)
			greedy_tier_by_action[a_i2] = pt2
			greedy_buy_order.append(a_i2)
			var est_e: int = 0
			var px_e: Variant = act2.get("price_limit", null)

			if pt2 < 9 and BigFrac.sign_of(rem_budget_bf) > 0 and BigFrac.sign_of(unit_bf2) > 0:
				var slot_cap_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(rem_budget_bf, unit_bf2), BigFrac.from_int(qty_scale)))
				var need_e: int = int(e2["need_raw"])
				if at2 == ACTION_LOAD_FROM_WAREHOUSE:
					if player_warehouse != null:
						var wh_raw_e: int = int((player_warehouse as Warehouse).quantity_of(gid2))
						var ws_daily_e: Array = _workshop_daily_need_raw_bf(world_ref, cur_pid, player_id, gid2, owner_type_str)
						var eff_days_e: int = int(act2.get("safety_days", 0))
						if eff_days_e <= 0:
							eff_days_e = int(rules["workshop_keep_safety_days"])
						var ws_keep_e: int = BigFrac.ceil_int(BigFrac.mul(ws_daily_e, BigFrac.from_int(eff_days_e))) if BigFrac.sign_of(ws_daily_e) > 0 else 0
						var kf_base: int = int(act2.get("keep_floor_qty_raw", 0)) if act2.get("keep_floor_qty_raw", null) != null else 0
						var keeper_lf_e: int = _keeper_lock_floor_raw(world_ref, cur_pid, gid2, owner_type_str)
						var kf_e: int = maxi(kf_base, maxi(ws_keep_e, keeper_lf_e))
						var avail_e: int = maxi(0, wh_raw_e - kf_e)
						est_e = mini(avail_e, mini(need_e, slot_cap_raw))
						if est_e > 0:
							sim_loaded[gid2] = int(sim_loaded.get(gid2, 0)) + est_e
				elif at2 == ACTION_BUY_FROM_MARKET:
					var need_rem: int = maxi(0, need_e - int(sim_loaded.get(gid2, 0)))
					if act2.get("price_limit", null) == null and market != null:
						px_e = _auto_price_ceiling_for_buy(market, gid2, e2["best_net_sell_bf"], margin_bps, e2["src_tax_rate_bf"])
					est_e = mini(need_rem, slot_cap_raw)
					if market != null:
						est_e = mini(est_e, market.max_buyable_quantity(gid2))
						if px_e != null and est_e > 0:
							est_e = maxi(0, max_buy_qty_within_price_limit(market, gid2, px_e, est_e))
			if est_e > 0:
				var used_bf: Array = BigFrac.mul(BigFrac.make_ints(est_e, qty_scale), unit_bf2)
				var next_rem: Array = BigFrac.sub(rem_budget_bf, used_bf)
				rem_budget_bf = next_rem if BigFrac.sign_of(next_rem) > 0 else BigFrac.zero()
				slot_budget_by_action[a_i2] = BigFrac.ceil_int(used_bf)
			else:
				slot_budget_by_action[a_i2] = 0
			greedy_est_by_action[a_i2] = maxi(0, est_e)
			greedy_px_by_action[a_i2] = px_e

	var action_plans: Array = []
	for a_i in range(stop_actions.size()):
		var act: Dictionary = stop_actions[a_i] as Dictionary
		var atype: String = String(act["action_type"])
		var gid: String = String(act["good_id"])
		var mode: String = String(act.get("mode", ACTION_MODE_LEGACY))
		var unit_sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_spaces, default_good_cargo_space)
		var unit_bf: Array = BigFrac.from_int_frac(unit_sp) if not unit_sp.is_empty() else BigFrac.one()
		var in_hold_raw: int = int(fleet.cargo_hold.quantity_of(gid))
		var wh_raw: int = _get_player_wh_qty_raw(world_ref, cur_pid, player_id, gid, player_warehouse, cur_pid, owner_type_str)

		var est_raw: int = 0
		var keep_floor_raw: int = int(act.get("keep_floor_qty_raw", 0)) if act.get("keep_floor_qty_raw", null) != null else 0
		var target_raw: int = 0
		var sell_max_raw: Variant = null
		var auto_px_limit: Variant = act.get("price_limit", null)
		var tier_s: String = "live"
		var reason_zh: String = ""
		var target_port_id: String = ""
		var target_obs_tick: int = 0
		var unit_slot_profit_bf: Variant = null
		var hold_for_port_id: String = ""
		var hold_gain_pct: int = 0
		var prio_tier_out: int = 9

		if atype == ACTION_UNLOAD_TO_WAREHOUSE:
			if player_warehouse == null:
				reason_zh = "本港未設商棧"
			elif mode == ACTION_MODE_FULL:
				est_raw = in_hold_raw
				reason_zh = "全卸船上現貨 %d 件" % ((in_hold_raw + qty_scale - 1) / qty_scale)
			elif mode == ACTION_MODE_FIXED:
				var fq_u: int = _effective_fixed_qty_raw(act)
				est_raw = mini(in_hold_raw, fq_u)
				reason_zh = "定量卸入商棧 %d 件" % (fq_u / qty_scale)
			else:
				var tgt_ov: int = int(act.get("target_stock_raw", 0))
				if tgt_ov <= 0 and act.get("fill_up_to_qty_raw", null) != null:
					tgt_ov = int(act["fill_up_to_qty_raw"])
				var t_info: Dictionary = _compute_unload_target_info(world_ref, cur_pid, player_id, gid, tgt_ov, qty_scale, rules, owner_type_str)
				target_raw = int(t_info["target_raw"])
				est_raw = mini(in_hold_raw, maxi(0, target_raw - wh_raw))
				var tgt_u: int = (target_raw + qty_scale - 1) / qty_scale
				var wh_u: int = wh_raw / qty_scale
				var has_build_s: bool = int(t_info.get("build_shortfall_raw", 0)) > 0
				if bool(t_info["has_workshop"]) and has_build_s:
					reason_zh = "補足本港工坊 %d 日原料與在建工地／造船缺料（目標 %d 件，現存 %d 件）" % [int(rules["workshop_unload_target_days"]), tgt_u, wh_u]
				elif bool(t_info["has_workshop"]):
					reason_zh = "補足本港工坊 %d 日原料水位（目標 %d 件，現存 %d 件）" % [int(rules["workshop_unload_target_days"]), tgt_u, wh_u]
				elif has_build_s:
					reason_zh = "補足本港在建工地／造船缺料（目標 %d 件，現存 %d 件）" % [tgt_u, wh_u]
				else:
					reason_zh = "補足本港轉運商棧水位（目標 %d 件，現存 %d 件）" % [tgt_u, wh_u]
		elif atype == ACTION_SELL_TO_MARKET:
			var res_raw: int = int(reserved.get(gid, 0))
			var avail_sell: int = maxi(0, in_hold_raw - res_raw)
			if mode == ACTION_MODE_FULL:
				est_raw = avail_sell
				reason_zh = ("全賣可售量（保留下游棧房 %d 件）" % (res_raw / qty_scale)) if res_raw > 0 else "全賣船上可售貨量"
			elif mode == ACTION_MODE_FIXED:
				var fq_s: int = _effective_fixed_qty_raw(act)
				est_raw = mini(avail_sell, fq_s)
				reason_zh = "定量賣出 %d 件" % (fq_s / qty_scale)
			else:
				if market != null and market.is_specialty(gid) and act.get("price_limit", null) == null:
					est_raw = 0
					sell_max_raw = 0
					reason_zh = "本港特產不倒賣（避免原產地虧稅）"
				else:
					if market != null and act.get("price_limit", null) == null and avail_sell > 0:
						var hold_info: Dictionary = _find_better_lookahead_sell_port(
							auto_route, stop_index, gid, market, fleet, world_ref, player_id, rules,
							per_good_spaces, default_good_cargo_space, owner_type_str
						)
						var h_pid: String = String(hold_info["port_id"])
						if not h_pid.is_empty():
							hold_for_port_id = h_pid
							hold_gain_pct = int(hold_info["gain_pct"])
							est_raw = 0
							sell_max_raw = 0
							reason_zh = "本港暫緩出售，留待 %s 高價變現（預估多賺 %d%%）" % [h_pid, hold_gain_pct]
					if hold_for_port_id.is_empty():
						if market != null:
							if bool(act.get("protect_cost_basis", false)):
								var mbps: int = int(act.get("min_margin_bps", DEFAULT_MIN_MARGIN_BPS))
								auto_px_limit = _compute_cost_basis_sell_floor(fleet, market, gid, mbps, act.get("price_limit", null))
							else:
								auto_px_limit = act.get("price_limit", null)
							if act.get("price_limit", null) == null:
								var daily_if_s: PackedInt64Array = market.pricing_reference_rate.get(gid, IntFrac.zero())
								if daily_if_s[NUM] > 0:
									var cap_days: int = maxi(0, int(rules["market_sell_max_consumption_days"]))
									sell_max_raw = BigFrac.ceil_int(BigFrac.mul(BigFrac.from_int_frac(daily_if_s), BigFrac.from_int(cap_days * qty_scale)))
						var cap_s: int = avail_sell if sell_max_raw == null else mini(avail_sell, int(sell_max_raw))
						if market != null and auto_px_limit != null and cap_s > 0:
							var ms: int = max_sell_qty_within_price_limit(market, gid, auto_px_limit, cap_s)
							est_raw = maxi(0, ms)
						else:
							est_raw = cap_s
						if res_raw > 0:
							reason_zh = "保留下游自家工坊原料 %d 件後動態拋售" % (res_raw / qty_scale)
						elif bool(act.get("protect_cost_basis", false)):
							reason_zh = "依保本底線與市場吸收上限動態賣出"
						else:
							reason_zh = "依市價與市場吸收上限動態賣出（允許止損出清）"
		elif atype == ACTION_LOAD_FROM_WAREHOUSE:
			var ws_daily_bf: Array = _workshop_daily_need_raw_bf(world_ref, cur_pid, player_id, gid, owner_type_str)
			var eff_days: int = int(act.get("safety_days", 0))
			if eff_days <= 0:
				eff_days = int(rules["workshop_keep_safety_days"])
			var ws_keep: int = BigFrac.ceil_int(BigFrac.mul(ws_daily_bf, BigFrac.from_int(eff_days))) if BigFrac.sign_of(ws_daily_bf) > 0 else 0
			var keeper_lf: int = _keeper_lock_floor_raw(world_ref, cur_pid, gid, owner_type_str)
			keep_floor_raw = maxi(keep_floor_raw, maxi(ws_keep, keeper_lf))
			var avail_load: int = maxi(0, wh_raw - keep_floor_raw)
			if player_warehouse == null:
				reason_zh = "本港未設商棧"
			elif mode == ACTION_MODE_FULL:
				var max_sp_l: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(BigFrac.from_int(rem_slots_now), unit_bf), BigFrac.from_int(qty_scale)))
				est_raw = mini(avail_load, max_sp_l)
				reason_zh = ("保留工坊 %d 日底倉後裝滿剩餘艙容" % eff_days) if ws_keep > 0 else "裝滿剩餘艙容"
			elif mode == ACTION_MODE_FIXED:
				var max_sp_lf: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(BigFrac.from_int(rem_slots_now), unit_bf), BigFrac.from_int(qty_scale)))
				var fq_l: int = _effective_fixed_qty_raw(act)
				est_raw = mini(avail_load, mini(max_sp_lf, fq_l))
				reason_zh = "定量自商棧裝船 %d 件" % (fq_l / qty_scale)
			else:
				var lu: Dictionary = cur_auto_lookup.get(a_i, {}) as Dictionary
				tier_s = String(lu.get("tier", "live"))
				var sum_l: String = String(lu.get("summary", ""))
				target_port_id = String(lu.get("best_target_port_id", ""))
				target_obs_tick = int(lu.get("best_target_obs_tick", 0))
				unit_slot_profit_bf = lu.get("unit_slot_profit_bf", null)
				prio_tier_out = int(greedy_tier_by_action.get(a_i, 9))
				est_raw = int(greedy_est_by_action.get(a_i, 0))
				if use_smart_hold:
					reason_zh = "%s，智慧留艙為後續站點預留 %d%% 艙位" % [sum_l, other_hold_share_pct]
				else:
					reason_zh = ("%s（保留工坊底倉 %d 件）" % [sum_l, keep_floor_raw / qty_scale]) if ws_keep > 0 else sum_l
		elif atype == ACTION_BUY_FROM_MARKET:
			if mode == ACTION_MODE_FULL:
				var max_sp_b: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(BigFrac.from_int(rem_slots_now), unit_bf), BigFrac.from_int(qty_scale)))
				var stk_b: int = market.max_buyable_quantity(gid) if market != null else max_sp_b
				est_raw = mini(max_sp_b, stk_b)
				reason_zh = "裝滿剩餘艙容（可能佔滿後續站點艙位）" if other_auto_stops.size() > 0 else "裝滿剩餘艙容"
			elif mode == ACTION_MODE_FIXED:
				var max_sp_bf: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(BigFrac.from_int(rem_slots_now), unit_bf), BigFrac.from_int(qty_scale)))
				var fq_b: int = _effective_fixed_qty_raw(act)
				var stk_bf: int = market.max_buyable_quantity(gid) if market != null else fq_b
				est_raw = mini(max_sp_bf, mini(stk_bf, fq_b))
				reason_zh = "定量買入 %d 件" % (fq_b / qty_scale)
			else:
				var bu: Dictionary = cur_auto_lookup.get(a_i, {}) as Dictionary
				tier_s = String(bu.get("tier", "live"))
				var sum_b: String = String(bu.get("summary", ""))
				target_port_id = String(bu.get("best_target_port_id", ""))
				target_obs_tick = int(bu.get("best_target_obs_tick", 0))
				unit_slot_profit_bf = bu.get("unit_slot_profit_bf", null)
				prio_tier_out = int(greedy_tier_by_action.get(a_i, 9))
				est_raw = int(greedy_est_by_action.get(a_i, 0))
				if act.get("price_limit", null) == null:
					auto_px_limit = greedy_px_by_action.get(a_i, null)
				if use_smart_hold:
					reason_zh = "%s，智慧留艙為後續站點預留 %d%% 艙位" % [sum_b, other_hold_share_pct]
				else:
					reason_zh = sum_b

		var est_units: int = est_raw / qty_scale if est_raw >= 0 else 0
		var est_slots: int = BigFrac.ceil_int(BigFrac.mul(BigFrac.make_ints(est_raw, qty_scale), unit_bf)) if est_raw > 0 else 0
		action_plans.append({
			"action_index": a_i,
			"action_type": atype,
			"good_id": gid,
			"mode": mode,
			"est_qty_raw": est_raw,
			"est_qty_units": est_units,
			"est_slots": est_slots,
			"slot_budget_cells": int(slot_budget_by_action.get(a_i, rem_slots_now)),
			"keep_floor_raw": keep_floor_raw,
			"target_stock_raw": target_raw,
			"sell_max_raw": sell_max_raw,
			"auto_price_limit": auto_px_limit,
			"fog_tier": tier_s,
			"reason_zh": reason_zh,
			"target_port_id": target_port_id,
			"target_obs_tick": target_obs_tick,
			"unit_slot_profit_bf": unit_slot_profit_bf,
			"hold_for_port_id": hold_for_port_id,
			"hold_gain_pct": hold_gain_pct,
			"priority_tier": prio_tier_out,
		})

	return {
		"reserved_for_warehouse": reserved,
		"total_slots": total_slots,
		"usable_slots": usable_slots,
		"cur_stop_auto_slot_cap": cur_stop_auto_slot_cap,
		"other_hold_share_pct": other_hold_share_pct,
		"smart_hold_active": use_smart_hold,
		"effective_reserve_slots": effective_reserve_slots,
		"expected_freed_slots": expected_freed_slots,
		"greedy_buy_order": greedy_buy_order,
		"action_plans": action_plans,
	}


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
		tavern_manager: Object = null,
		zero_stay_if_no_cargo: bool = false) -> Dictionary:
	Int128Math.clear_error()
	var player_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var fleet_owner_type_str: String = String(fleet.owner_account_ref[Fleet.ACCT_TYPE_POS])
	if fleet_owner_type_str != player_type_str and fleet_owner_type_str != trader_type_str:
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

	var reserve_floor_raw: int = maxi(0, auto_route.account_cash_reserve_floor_raw())
	var run_crew_refill: Callable = func() -> void:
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

	# 若船隊停靠在非目標站（例如剛切回自動航線），先檢查是否須出紅線／自動修船、缺員自動補員或已達停泊出港條件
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
		if not fleet.has_min_crew_to_depart:
			run_crew_refill.call()
			if stage4_active and not fleet.has_min_crew_to_depart:
				auto_route.pause_with_alert(PAUSE_REASON_STUCK_CREW, port_id, current_tick, round_index)
				return {"ok": true, "records": [], "next_port_id": null, "accounting_events": all_events}
		if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks, zero_stay_if_no_cargo):
			var nt_records: Array = []
			_liquidate_overdue_trader_liner_cargo(
				fleet, auto_route, market, player_warehouse, port_id, target_port,
				round_index, current_tick, sell_unified, hull_repair_manager, world_ref,
				{}, nt_records, all_events
			)
			return {"ok": true, "records": nt_records, "next_port_id": target_port, "accounting_events": all_events}
		return {"ok": true, "records": [], "next_port_id": null, "accounting_events": all_events}

	var records: Array = []
	var record_meta: Dictionary = {}  # rec_idx(int) -> [tax_raw, realized_pnl_raw]
	var sold_goods_this_call: Dictionary = {}
	var err_box := PackedStringArray([""])
	var qty_scale: int = fleet.cargo_hold.qty_scale
	var audit_on: bool = (
		world_ref != null
		and world_ref.has_method("is_audit_capture_enabled")
		and bool(world_ref.call("is_audit_capture_enabled"))
		and world_ref.has_method("set_audit_trade_context")
		and world_ref.has_method("clear_audit_trade_context")
	)
	var run_action: Callable = func(
			action: Dictionary,
			plan_v: Variant = null,
			reserved_v: Variant = null,
			loaded_wh: Dictionary = {}) -> bool:
		var atype: String = action["action_type"]
		var gid: String = action["good_id"]
		var eff_mode: String = String(action.get("mode", ACTION_MODE_LEGACY))
		var plan: Dictionary = plan_v as Dictionary if plan_v is Dictionary else {}
		var has_plan: bool = plan_v is Dictionary
		if atype == ACTION_BUY_FROM_MARKET:
			if sold_goods_this_call.has(gid):
				records.append(_make_record(port_id, atype, gid, 0, 0))
				return true
			var max_space_raw: int = max_loadable_units_raw(fleet, gid, per_good_spaces, default_good_cargo_space)
			if max_space_raw < 0:
				err_box[0] = "計算剩餘艙容失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
				return false
			var stock_raw: int = market.max_buyable_quantity(gid)
			var eff_buy_px: Variant = action["price_limit"]
			var desired_raw: int = 0
			if eff_mode == ACTION_MODE_AUTO and has_plan:
				desired_raw = int(plan.get("est_qty_raw", 0))
				if loaded_wh.has(gid):
					desired_raw = maxi(0, desired_raw - int(loaded_wh[gid]))
				if eff_buy_px == null and plan.get("auto_price_limit", null) != null:
					eff_buy_px = plan["auto_price_limit"]
			elif eff_mode == ACTION_MODE_FIXED:
				desired_raw = _effective_fixed_qty_raw(action)
			elif eff_mode == ACTION_MODE_FULL:
				desired_raw = stock_raw
			else:
				desired_raw = stock_raw if action["quantity_raw"] == null else action["quantity_raw"]
			var cap_raw: int = maxi(0, mini(max_space_raw, mini(stock_raw, desired_raw)))
			if cap_raw > 0 and eff_buy_px != null:
				cap_raw = max_buy_qty_within_price_limit(market, gid, eff_buy_px, cap_raw)
				if cap_raw < 0:
					err_box[0] = "限價買量求解失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
					return false
			if cap_raw > 0:
				var bal_raw: int = resolved_ledger.balance_of(fleet.owner_account_idx)
				if Int128Math.last_error != "":
					err_box[0] = "讀取商號餘額失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
					return false
				var usable_raw: int = maxi(0, bal_raw - reserve_floor_raw)
				cap_raw = max_affordable_buy_qty(market, gid, cap_raw, usable_raw)
				if cap_raw < 0:
					err_box[0] = "可負擔買量求解失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
					return false
			# 零頭不足 1 整件時略過採買，避免觸發 Fleet.fleet_buy_from_market 整件檢核之 ValueError
			cap_raw = Fleet.floor_to_whole_units_raw(cap_raw, qty_scale)
			if cap_raw > 0:
				var ar_intel_src: String = "live"
				var ar_intel_age: int = 0
				var ar_target_pid: String = ""
				if audit_on:
					if has_plan:
						ar_target_pid = String(plan.get("target_port_id", ""))
						var f_tier: String = String(plan.get("fog_tier", "live"))
						if f_tier == "delayed":
							ar_intel_src = "owner_ledger"
							var t_obs: int = int(plan.get("target_obs_tick", 0))
							var ar_tpd: int = 24
							if world_ref.has_method("config"):
								var ar_wc: Variant = world_ref.call("config")
								if ar_wc is Dictionary:
									ar_tpd = maxi(1, int((ar_wc as Dictionary).get("ticks_per_day", 24)))
							ar_intel_age = maxi(0, int(maxi(0, current_tick - t_obs) / ar_tpd))
						elif f_tier == "fog":
							ar_intel_src = "fog_blind"
							ar_intel_age = 0
					var ar_b_ctx: Dictionary = {
						"fleet_id": fleet.fleet_id,
						"is_liner": true,
						"intel_source": ar_intel_src,
						"intel_age_days": ar_intel_age,
						"target_port_id": ar_target_pid,
					}
					world_ref.call("set_audit_trade_context", ar_b_ctx)
				var rcpt: Dictionary = Fleet.fleet_buy_from_market(
					fleet, market, round_index, current_tick, gid, cap_raw,
					per_good_spaces, default_good_cargo_space)
				if audit_on:
					if not rcpt.is_empty() and rcpt.has("accounting_events") and world_ref.has_method("record_audit_accounting_events"):
						world_ref.call("record_audit_accounting_events", rcpt["accounting_events"], {
							"fleet_id": fleet.fleet_id,
							"is_liner": true,
							"intel_source": ar_intel_src,
							"intel_age_days": ar_intel_age,
							"target_port_id": ar_target_pid,
						})
					world_ref.call("clear_audit_trade_context")
				if rcpt.is_empty():
					var buy_err: String = Int128Math.take_error()
					if buy_err == Ledger.ERR_INSUFFICIENT or buy_err == Fleet.ERR_INSUFFICIENT_STOCK or buy_err == Fleet.ERR_CARGO_CAPACITY:
						records.append(_make_record(port_id, atype, gid, 0, 0))
						return true
					err_box[0] = "市場買入失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, buy_err]
					return false
				all_events.append_array(rcpt.get("accounting_events", []))
				auto_route.record_loop_trade_qty(cap_raw)
				var bq_d: Dictionary = rcpt["quote"] as Dictionary
				record_meta[records.size()] = [int(bq_d.get("tax_amount_raw", 0)), 0]
				records.append(_make_record(port_id, atype, gid, cap_raw, int(bq_d["net_cash_delta_raw"])))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_SELL_TO_MARKET:
			var in_hold_raw: int = fleet.cargo_hold.quantity_of(gid)
			var res_raw: int = int((reserved_v as Dictionary).get(gid, 0)) if (reserved_v is Dictionary) else 0
			var avail_sell_raw: int = maxi(0, in_hold_raw - res_raw) if eff_mode != ACTION_MODE_LEGACY else in_hold_raw
			var stop_loss_on: bool = auto_route.stop_loss_active()
			if stop_loss_on and auto_route.stalled_loops_action() == STALLED_ACTION_UNLOAD_TO_WAREHOUSE and player_warehouse != null and avail_sell_raw > 0:
				var sl_unload_raw: int = Fleet.floor_to_whole_units_raw(avail_sell_raw, qty_scale) if avail_sell_raw >= qty_scale else avail_sell_raw
				if sl_unload_raw > 0:
					var sl_res: int = Fleet.transfer_fleet_to_warehouse(fleet, player_warehouse, gid, sl_unload_raw)
					if sl_res < 0:
						err_box[0] = "止損卸入商棧失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
						return false
					auto_route.record_loop_trade_qty(sl_unload_raw)
					auto_route.clear_stop_loss_after_unload()
					records.append(_make_record(port_id, ACTION_UNLOAD_TO_WAREHOUSE, gid, sl_unload_raw, 0))
					return true
			var eff_px: Variant = null if stop_loss_on else action["price_limit"]
			var desired_s: int = 0
			if eff_mode == ACTION_MODE_AUTO:
				if market.is_specialty(gid) and action["price_limit"] == null and not stop_loss_on:
					desired_s = 0
				else:
					var sm_v: Variant = plan.get("sell_max_raw", null) if has_plan else null
					desired_s = avail_sell_raw if (stop_loss_on or sm_v == null) else mini(avail_sell_raw, int(sm_v))
					if desired_s > 0 and (not stop_loss_on) and bool(action.get("protect_cost_basis", false)):
						var mbps_auto: int = int(action.get("min_margin_bps", DEFAULT_MIN_MARGIN_BPS))
						eff_px = _compute_cost_basis_sell_floor(fleet, market, gid, mbps_auto, action["price_limit"])
			elif eff_mode == ACTION_MODE_FIXED:
				desired_s = avail_sell_raw if stop_loss_on else mini(avail_sell_raw, _effective_fixed_qty_raw(action))
			elif eff_mode == ACTION_MODE_FULL:
				desired_s = avail_sell_raw
			else:
				desired_s = avail_sell_raw if stop_loss_on else (in_hold_raw if action["quantity_raw"] == null else action["quantity_raw"])
			var cap_s: int = mini(avail_sell_raw, desired_s)
			if eff_mode != ACTION_MODE_AUTO and (not stop_loss_on) and bool(action.get("protect_cost_basis", false)) and cap_s > 0:
				var margin_bps: int = int(action.get("min_margin_bps", DEFAULT_MIN_MARGIN_BPS))
				eff_px = _compute_cost_basis_sell_floor(fleet, market, gid, margin_bps, eff_px)
			if sell_unified.is_valid() and cap_s > 0:
				if audit_on:
					world_ref.call("set_audit_trade_context", {
						"fleet_id": fleet.fleet_id,
						"is_liner": true,
						"intel_source": "live",
						"intel_age_days": 0,
					})
				var su_res: Variant = sell_unified.call(fleet, gid, cap_s, eff_px)
				if audit_on:
					if su_res is Dictionary and not (su_res as Dictionary).is_empty() and (su_res as Dictionary).has("accounting_events") and world_ref.has_method("record_audit_accounting_events"):
						world_ref.call("record_audit_accounting_events", (su_res as Dictionary)["accounting_events"], {
							"fleet_id": fleet.fleet_id,
							"is_liner": true,
							"intel_source": "live",
							"intel_age_days": 0,
						})
					world_ref.call("clear_audit_trade_context")
				if Int128Math.last_error != "" or not (su_res is Dictionary):
					err_box[0] = "市場售出失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
					return false
				var sud: Dictionary = su_res
				if sud.has("ok") and not sud["ok"]:
					err_box[0] = "市場售出失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, String(sud.get("error", ""))]
					return false
				all_events.append_array(sud.get("accounting_events", []))
				var exec_q: int = int(sud["executed_qty_raw"])
				if exec_q > 0:
					sold_goods_this_call[gid] = true
					auto_route.record_loop_sell_qty(exec_q)
				auto_route.record_loop_trade_qty(exec_q)
				record_meta[records.size()] = [int(sud.get("tax_raw", 0)), int(sud.get("realized_pnl_raw", 0))]
				records.append(_make_record(port_id, atype, gid, exec_q, int(sud["net_cash_delta_raw"])))
			else:
				if cap_s > 0 and eff_px != null:
					cap_s = max_sell_qty_within_price_limit(market, gid, eff_px, cap_s)
					if cap_s < 0:
						err_box[0] = "限價賣量求解失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
						return false
				if cap_s > 0 and cap_s < in_hold_raw:
					cap_s = Fleet.floor_to_whole_units_raw(cap_s, qty_scale)
				if cap_s > 0:
					if audit_on:
						world_ref.call("set_audit_trade_context", {
							"fleet_id": fleet.fleet_id,
							"is_liner": true,
							"intel_source": "live",
							"intel_age_days": 0,
						})
					var rcpt_s: Dictionary = Fleet.fleet_sell_to_market(fleet, market, round_index, gid, cap_s)
					if audit_on:
						if not rcpt_s.is_empty() and rcpt_s.has("accounting_events") and world_ref.has_method("record_audit_accounting_events"):
							world_ref.call("record_audit_accounting_events", rcpt_s["accounting_events"], {
								"fleet_id": fleet.fleet_id,
								"is_liner": true,
								"intel_source": "live",
								"intel_age_days": 0,
							})
						world_ref.call("clear_audit_trade_context")
					if rcpt_s.is_empty():
						err_box[0] = "市場直售失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
						return false
					all_events.append_array(rcpt_s.get("accounting_events", []))
					sold_goods_this_call[gid] = true
					auto_route.record_loop_trade_qty(cap_s)
					auto_route.record_loop_sell_qty(cap_s)
					var sq_d: Dictionary = rcpt_s["quote"] as Dictionary
					var s_tax: int = int(sq_d.get("tax_amount_raw", 0))
					var s_gross: int = int(sq_d.get("trade_amount_raw", 0))
					var s_cogs: int = int(rcpt_s.get("seller_accounting_cogs_raw", 0))
					record_meta[records.size()] = [s_tax, s_gross - s_tax - s_cogs]
					records.append(_make_record(port_id, atype, gid, cap_s, int(sq_d["net_cash_delta_raw"])))
				else:
					records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_LOAD_FROM_WAREHOUSE:
			if player_warehouse == null:
				records.append(_make_record(port_id, atype, gid, 0, 0))
				return true
			var wh_avail: int = (player_warehouse as Warehouse).quantity_of(gid)
			var keeper_lf_exec: int = _keeper_lock_floor_raw(world_ref, port_id, gid, fleet_owner_type_str)
			if eff_mode != ACTION_MODE_LEGACY and has_plan:
				var kf_exec: int = maxi(int(plan.get("keep_floor_raw", 0)), keeper_lf_exec)
				wh_avail = maxi(0, wh_avail - kf_exec)
			else:
				var keep_floor_v: Variant = action.get("keep_floor_qty_raw", null)
				var base_kf_exec: int = int(keep_floor_v) if keep_floor_v != null else 0
				wh_avail = maxi(0, wh_avail - maxi(base_kf_exec, keeper_lf_exec))
			var max_sp_l: int = max_loadable_units_raw(fleet, gid, per_good_spaces, default_good_cargo_space)
			if max_sp_l < 0:
				err_box[0] = "計算裝載艙容失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
				return false
			var desired_l: int = 0
			if eff_mode == ACTION_MODE_AUTO and has_plan:
				desired_l = int(plan.get("est_qty_raw", 0))
			elif eff_mode == ACTION_MODE_FIXED:
				desired_l = _effective_fixed_qty_raw(action)
			elif eff_mode == ACTION_MODE_FULL:
				desired_l = wh_avail
			else:
				desired_l = wh_avail if action["quantity_raw"] == null else action["quantity_raw"]
			var load_raw: int = Fleet.floor_to_whole_units_raw(mini(wh_avail, mini(max_sp_l, desired_l)), qty_scale)
			if load_raw > 0:
				var res_l: int = Fleet.transfer_warehouse_to_fleet(
					fleet, player_warehouse, current_tick, gid, load_raw,
					per_good_spaces, default_good_cargo_space)
				if res_l < 0:
					err_box[0] = "商棧裝船失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
					return false
				loaded_wh[gid] = int(loaded_wh.get(gid, 0)) + load_raw
				auto_route.record_loop_trade_qty(load_raw)
				records.append(_make_record(port_id, atype, gid, load_raw, 0))
			else:
				records.append(_make_record(port_id, atype, gid, 0, 0))
		elif atype == ACTION_UNLOAD_TO_WAREHOUSE:
			if player_warehouse == null:
				records.append(_make_record(port_id, atype, gid, 0, 0))
				return true
			var in_hold_u: int = fleet.cargo_hold.quantity_of(gid)
			var desired_u: int = 0
			if eff_mode == ACTION_MODE_AUTO and has_plan:
				desired_u = int(plan.get("est_qty_raw", 0))
			elif eff_mode == ACTION_MODE_FIXED:
				desired_u = _effective_fixed_qty_raw(action)
			elif eff_mode == ACTION_MODE_FULL:
				desired_u = in_hold_u
			else:
				desired_u = in_hold_u if action["quantity_raw"] == null else action["quantity_raw"]
				var fill_target_v: Variant = action.get("fill_up_to_qty_raw", null)
				if fill_target_v != null:
					var wh_now: int = (player_warehouse as Warehouse).quantity_of(gid)
					var need_fill: int = maxi(0, int(fill_target_v) - wh_now)
					desired_u = need_fill if action["quantity_raw"] == null else mini(need_fill, int(action["quantity_raw"]))
			var unload_raw: int = mini(in_hold_u, desired_u)
			if unload_raw > 0 and unload_raw < in_hold_u:
				unload_raw = Fleet.floor_to_whole_units_raw(unload_raw, qty_scale)
			if unload_raw > 0:
				var res_u: int = Fleet.transfer_fleet_to_warehouse(fleet, player_warehouse, gid, unload_raw)
				if res_u < 0:
					err_box[0] = "卸入商棧失敗（站點=%s，貨物=%s，原因=%s）" % [port_id, gid, Int128Math.last_error]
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
		run_crew_refill.call()
		if auto_route.auto_refill_armory() and fleet.armory_pts < fleet.armory_pts_cap:
			tavern_manager.call("supply_fleet_armory", world_ref, fleet.fleet_id, 0, auto_route.armory_max_price_raw(), round_index, reserve_floor_raw)

	var stop: Dictionary = auto_route.stops()[auto_route.current_stop_index()]
	var stop_actions: Array = stop["actions"]
	var arrived: int = fleet.arrived_tick
	var dynamic_active: bool = auto_route.has_dynamic_features()
	if not l4b_active and not stage4_active:
		if auto_route.last_executed_arrived_tick() != arrived:
			for act in stop_actions:
				if not run_action.call(act):
					return {"ok": false, "error": err_box[0], "records": records, "next_port_id": null, "accounting_events": all_events}
			_liquidate_overdue_trader_liner_cargo(
				fleet, auto_route, market, player_warehouse, port_id, target_port,
				round_index, current_tick, sell_unified, hull_repair_manager, world_ref,
				sold_goods_this_call, records, all_events
			)
			auto_route.mark_sell_executed_for_arrival(arrived)
			auto_route.mark_buy_executed_for_arrival(arrived)
			auto_route.mark_executed_for_arrival(arrived)
	else:
		# 五步靠港流水線：① 先卸棧再賣出 -> ② 自動保養 -> ③ 酒館補水手與先棧後市補軍械 -> ④ 先商棧裝船再市場買入 -> ⑤ 止血檢查與離港
		if auto_route.last_sell_executed_arrived_tick() != arrived:
			var sell_plans: Array = []
			var reserved_map: Variant = null
			if dynamic_active:
				var sp: Dictionary = compute_stop_plan(
					fleet, auto_route, auto_route.current_stop_index(), market, player_warehouse,
					per_good_spaces, default_good_cargo_space, world_ref
				)
				sell_plans = sp["action_plans"] as Array
				reserved_map = sp["reserved_for_warehouse"]
			for a_i in range(stop_actions.size()):
				var act_u: Dictionary = stop_actions[a_i] as Dictionary
				if String(act_u["action_type"]) == ACTION_UNLOAD_TO_WAREHOUSE:
					var pv_u: Variant = sell_plans[a_i] if dynamic_active else null
					if not run_action.call(act_u, pv_u, reserved_map):
						return {"ok": false, "error": err_box[0], "records": records, "next_port_id": null, "accounting_events": all_events}
			for a_i in range(stop_actions.size()):
				var act_s: Dictionary = stop_actions[a_i] as Dictionary
				if String(act_s["action_type"]) == ACTION_SELL_TO_MARKET:
					var pv_s: Variant = sell_plans[a_i] if dynamic_active else null
					if not run_action.call(act_s, pv_s, reserved_map):
						return {"ok": false, "error": err_box[0], "records": records, "next_port_id": null, "accounting_events": all_events}
			_liquidate_overdue_trader_liner_cargo(
				fleet, auto_route, market, player_warehouse, port_id, target_port,
				round_index, current_tick, sell_unified, hull_repair_manager, world_ref,
				sold_goods_this_call, records, all_events
			)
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
							return {"ok": false, "error": "自動進塢修繕失敗（站點=%s，原因=%s）" % [port_id, Int128Math.last_error], "records": records, "next_port_id": null, "accounting_events": all_events}
				if fleet.is_repairing(current_tick):
					return {"ok": true, "records": records, "next_port_id": null, "accounting_events": all_events}
				if IntFrac.cmp(fleet.min_hull_ratio, hull_cfg2["red_zone_mandatory_ratio"]) <= 0:
					if stage4_active:
						auto_route.pause_with_alert(PAUSE_REASON_STUCK_HULL, port_id, current_tick, round_index)
					return {"ok": true, "records": records, "next_port_id": null, "accounting_events": all_events}

			run_step3_tavern.call()

			var buy_plans: Array = []
			var greedy_buy_order: Array = []
			var loaded_wh_map: Dictionary = {}
			if dynamic_active:
				var bp: Dictionary = compute_stop_plan(
					fleet, auto_route, auto_route.current_stop_index(), market, player_warehouse,
					per_good_spaces, default_good_cargo_space, world_ref
				)
				buy_plans = bp["action_plans"] as Array
				greedy_buy_order = bp.get("greedy_buy_order", []) as Array
			for a_i in range(stop_actions.size()):
				var act_l: Dictionary = stop_actions[a_i] as Dictionary
				if String(act_l["action_type"]) == ACTION_LOAD_FROM_WAREHOUSE:
					var pv_l: Variant = buy_plans[a_i] if dynamic_active else null
					if not run_action.call(act_l, pv_l, null, loaded_wh_map):
						return {"ok": false, "error": err_box[0], "records": records, "next_port_id": null, "accounting_events": all_events}
			var exec_buy_indices: Array = []
			var seen_buy_idx: Dictionary = {}
			for g_idx_v in greedy_buy_order:
				var gi: int = int(g_idx_v)
				if String((stop_actions[gi] as Dictionary)["action_type"]) == ACTION_BUY_FROM_MARKET:
					exec_buy_indices.append(gi)
					seen_buy_idx[gi] = true
			for a_i in range(stop_actions.size()):
				var act_b_chk: Dictionary = stop_actions[a_i] as Dictionary
				if String(act_b_chk["action_type"]) == ACTION_BUY_FROM_MARKET and not seen_buy_idx.has(a_i):
					exec_buy_indices.append(a_i)
			for b_idx_v in exec_buy_indices:
				var bi: int = int(b_idx_v)
				var act_b: Dictionary = stop_actions[bi] as Dictionary
				var pv_b: Variant = buy_plans[bi] if dynamic_active else null
				if not run_action.call(act_b, pv_b, null, loaded_wh_map):
					return {"ok": false, "error": err_box[0], "records": records, "next_port_id": null, "accounting_events": all_events}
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
		if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks, zero_stay_if_no_cargo):
			var is_loop_end: bool = (auto_route.current_stop_index() + 1) % auto_route.stops().size() == 0
			if is_loop_end and auto_route.last_loop_checked_arrived_tick() != arrived:
				auto_route.mark_loop_checked_for_arrival(arrived)
				var has_cargo_end: bool = not fleet.cargo_hold.list_active_goods().is_empty()
				if auto_route.complete_loop_check(port_id, current_tick, round_index, has_cargo_end):
					return {"ok": true, "records": records, "record_meta": record_meta, "next_port_id": null, "accounting_events": all_events}
			next_port = auto_route.advance_to_next_stop()
	return {"ok": true, "records": records, "record_meta": record_meta, "next_port_id": next_port, "accounting_events": all_events}


## 商號通用自動循環航線別名（向後相容既有 RouteController 與 execute_player_auto_route_at_port）。
const MerchantAutoRoute = RouteController


static func execute_merchant_auto_route_at_port(
		fleet: Variant,
		auto_route: RouteController,
		market: Market,
		merchant_warehouse: Variant,
		ledger: Ledger,
		round_index: int,
		current_tick: int,
		port_min_stay_ticks: int,
		per_good_spaces: Variant = null,
		default_good_cargo_space: Variant = [1, 1],
		sell_unified: Callable = Callable(),
		hull_repair_manager: HullRepairManager = null,
		world_ref: Object = null,
		tavern_manager: Object = null,
		zero_stay_if_no_cargo: bool = false) -> Dictionary:
	return execute_player_auto_route_at_port(
		fleet, auto_route, market, merchant_warehouse, ledger, round_index, current_tick,
		port_min_stay_ticks, per_good_spaces, default_good_cargo_space, sell_unified,
		hull_repair_manager, world_ref, tavern_manager, zero_stay_if_no_cargo
	)


## 安全清空船艙：優先卸入業主於本港之商棧，否則在貨值 >= 港稅時售入市場（100% 守恆）。
static func clear_fleet_hold_safely(
		world: Variant,
		fleet: Variant,
		port_id: String,
		tick_idx: int = 0,
		is_liner: bool = false) -> int:
	if fleet == null or port_id.is_empty():
		return 0
	var fl: Fleet.FleetInstance = fleet
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null or String(fl.current_port_id) != port_id:
		return 0
	var active_goods: Array = fl.cargo_hold.list_active_goods()
	if active_goods.is_empty():
		return 0
	active_goods.sort()

	var owner_type: String = String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS])
	var owner_id: String = String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var wh: Variant = null
	if owner_type == player_type and world.has_method("get_player_warehouse"):
		wh = world.get_player_warehouse(port_id, owner_id)
	elif owner_type == trader_type and world.has_method("get_trader_warehouse"):
		wh = world.get_trader_warehouse(port_id, owner_id)

	var moved_raw: int = 0
	if wh != null:
		for g_v in active_goods:
			var gid: String = String(g_v)
			var avail_raw: int = fl.cargo_hold.quantity_of(gid)
			if avail_raw > 0:
				var tr_r: int = Fleet.transfer_fleet_to_warehouse(fl, wh as Warehouse, gid, avail_raw)
				if tr_r >= 0:
					moved_raw += avail_raw
		return moved_raw

	var sim: Variant = world.get_city(port_id)
	if sim == null:
		return 0
	var mkt: Market = sim.market()
	var led: Ledger = world.ledger()
	var seller_idx: int = led.find_account(
		Ledger.AccountType.PLAYER if owner_type == player_type else Ledger.AccountType.TRADER,
		owner_id
	)
	if seller_idx < 0:
		return 0
	var tpd: int = maxi(1, int((world.config() as Dictionary).get("ticks_per_day", DEFAULT_TICKS_PER_DAY)))
	var day_index: int = int(tick_idx / tpd) if tick_idx > 0 else int(world.active_round_index())
	var audit_on: bool = (
		world != null
		and world.has_method("is_audit_capture_enabled")
		and bool(world.is_audit_capture_enabled())
		and world.has_method("set_audit_trade_context")
		and world.has_method("clear_audit_trade_context")
	)
	for g_v2 in active_goods:
		var gid2: String = String(g_v2)
		var avail_raw2: int = fl.cargo_hold.quantity_of(gid2)
		if avail_raw2 <= 0:
			continue
		var q: Dictionary = mkt.quote_sell(gid2, avail_raw2, seller_idx)
		if q.is_empty():
			continue
		if int(q.get("trade_amount_raw", 0)) < int(q.get("city_tax_raw", 0)) + int(q.get("gov_tax_raw", 0)):
			continue
		if audit_on:
			world.set_audit_trade_context({
				"fleet_id": fl.fleet_id,
				"is_liner": is_liner,
				"intel_source": "live",
				"intel_age_days": 0,
			})
		var res: Dictionary = Fleet.fleet_sell_to_market(fl, mkt, day_index, gid2, avail_raw2)
		if not res.is_empty():
			if world.has_method("_consume_accounting_events"):
				world._consume_accounting_events(res.get("accounting_events", []))
			moved_raw += avail_raw2
		if audit_on:
			world.clear_audit_trade_context()
	return moved_raw
