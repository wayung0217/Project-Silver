extends RefCounted
## 通用官府採辦與應急徵購引擎（Stage 1 / G9A）。
## 1:1 對應 src/silver_sim/official_procurement.py；100% 零 float、無循環 preload。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")

const PROCUREMENT_ROUTINE_TRIBUTE: String = "routine_tribute"
const PROCUREMENT_DISASTER_RELIEF: String = "disaster_relief"
const PROCUREMENT_DEFENSE_MOBILIZATION: String = "defense_mobilization"

const FORBIDDEN_ROUTINE_GOODS: PackedStringArray = [
	"tools", "timber", "bricks", "tung_oil", "ore", "hemp", "rice", "salt",
]

const ERR_VALUE: String = "ValueError"
const BAND_0_CRITICAL: int = 0
const BAND_1_SHORTAGE: int = 1
const BAND_2_EQUILIBRIUM: int = 2
const BAND_3_SURPLUS: int = 3
const BAND_4_GLUT: int = 4

var _config: Dictionary = {}
var _money_scale: int = 100
var _qty_scale: int = 1000
var _city_to_circle: Dictionary = {}
var _circle_ids: Array = []
var _circle_to_cities: Dictionary = {}
var _good_tiers: Dictionary = {}

# order_id -> [circle_id, reserved_raw, unit_cap_raw]
var _order_reservations: Dictionary = {}
# circle_id -> reserved_raw
var _gov_reserved_raw: Dictionary = {}
var _order_seq: int = 0
var _tribute_history: Array = []
var _issued_orders: Array = []
var _total_delivered_qty_raw: Dictionary = {}
var _total_delivered_cash_raw: int = 0
var _total_local_direct_buy_qty_raw: Dictionary = {}
var _total_local_direct_buy_cash_raw: int = 0
var _total_expired_orders: int = 0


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


static func _money_raw_city_receives(amt_bf: Array, money_scale: int) -> int:
	return Pricing.big_frac_to_money_raw(amt_bf, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)


static func _int_mul_bf_floor(val: int, bf: Array) -> int:
	var prod: PackedInt64Array = BigInt.mul(BigInt.from_int(val), bf[0])
	return BigInt.to_int(BigInt.floor_div(prod, bf[1]))


static func _qty_ceil_raw(qty_bf: Array, qty_scale: int) -> int:
	var num: PackedInt64Array = BigInt.mul(qty_bf[0], BigInt.from_int(qty_scale))
	return BigInt.to_int(BigInt.ceil_div(num, qty_bf[1]))


static func _is_forbidden(gid: String) -> bool:
	return FORBIDDEN_ROUTINE_GOODS.find(gid) >= 0


static func make_config(raw: Dictionary = {}) -> Dictionary:
	var lux_in: Array = raw.get("routine_luxury_whitelist", ["silk", "porcelain", "lacquerware", "spices", "tea", "liquor"]) as Array
	var ord_in: Array = raw.get("routine_ordnance_goods", ["weapons", "cannons"]) as Array
	var lux: Array = []
	for g_v in lux_in:
		var g: String = String(g_v)
		if _is_forbidden(g):
			return {"ok": false, "error": ERR_VALUE}
		lux.append(g)
	if lux.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	var ord: Array = []
	for g_v in ord_in:
		var g: String = String(g_v)
		if _is_forbidden(g):
			return {"ok": false, "error": ERR_VALUE}
		ord.append(g)

	var max_q_cap: Array = _bf(raw.get("max_quarterly_budget_per_circle", "80000"))
	var max_s_cap: Array = _bf(raw.get("max_single_good_budget_per_order", "25000"))
	var local_days: Array = _bf(raw.get("local_direct_buy_safety_days", "15"))
	var ord_days: Array = _bf(raw.get("ordnance_local_direct_buy_safety_days", "5"))
	var sweep_iv: int = int(raw.get("local_sweep_interval_days", 15))
	if BigFrac.sign_of(max_q_cap) < 0 or BigFrac.sign_of(max_s_cap) < 0:
		return {"ok": false, "error": ERR_VALUE}
	if BigFrac.sign_of(local_days) < 0 or BigFrac.sign_of(ord_days) < 0 or sweep_iv < 0:
		return {"ok": false, "error": ERR_VALUE}

	return {
		"ok": true,
		"config": {
			"enabled": bool(raw.get("enabled", true)),
			"interval_days": int(raw.get("interval_days", 90)),
			"treasury_reserve_floor": _bf(raw.get("treasury_reserve_floor", "50000")),
			"surplus_tribute_ratio": _bf(raw.get("surplus_tribute_ratio", "0.22")),
			"spend_ratio": _bf(raw.get("spend_ratio", "0.32")),
			"max_quarterly_budget_per_circle": max_q_cap,
			"max_single_good_budget_per_order": max_s_cap,
			"ordnance_share": _bf(raw.get("ordnance_share", "0.40")),
			"weapons_share_of_ordnance": _bf(raw.get("weapons_share_of_ordnance", "0.50")),
			"cannons_share_of_ordnance": _bf(raw.get("cannons_share_of_ordnance", "0.50")),
			"routine_luxury_whitelist": lux,
			"routine_ordnance_goods": ord,
			"local_direct_buy_safety_days": local_days,
			"ordnance_local_direct_buy_safety_days": ord_days,
			"local_sweep_interval_days": sweep_iv,
			"order_duration_days": int(raw.get("order_duration_days", 90)),
			"buy_order_priority_rank": int(raw.get("buy_order_priority_rank", 3)),
			"buy_order_price_multiplier": _bf(raw.get("buy_order_price_multiplier", "1.12")),
			"buy_order_market_premium_multiplier": _bf(raw.get("buy_order_market_premium_multiplier", "1.04")),
			"buy_order_max_price_multiplier": _bf(raw.get("buy_order_max_price_multiplier", "1.35")),
		},
	}


static func create(
	config: Dictionary,
	money_scale: int,
	qty_scale: int,
	city_to_circle: Dictionary,
	good_tiers: Dictionary = {}
) -> Dictionary:
	var eng: RefCounted = load("res://core/world/official_procurement.gd").new()
	eng._config = config.duplicate(true)
	eng._money_scale = money_scale
	eng._qty_scale = qty_scale
	eng._city_to_circle = city_to_circle.duplicate(true)
	var seen_c: Dictionary = {}
	for cid_v in eng._city_to_circle:
		seen_c[String(eng._city_to_circle[cid_v])] = true
	eng._circle_ids = seen_c.keys()
	eng._circle_ids.sort()
	for cir_v in eng._circle_ids:
		var cir: String = String(cir_v)
		eng._circle_to_cities[cir] = []
		eng._gov_reserved_raw[cir] = 0
	var cids: Array = eng._city_to_circle.keys()
	cids.sort()
	for cid_v in cids:
		var cid: String = String(cid_v)
		var cir2: String = String(eng._city_to_circle[cid])
		(eng._circle_to_cities[cir2] as Array).append(cid)
	eng._good_tiers = good_tiers.duplicate(true)
	return {"ok": true, "engine": eng}


func config() -> Dictionary:
	return _config


func enabled() -> bool:
	return bool(_config.get("enabled", false))


func tribute_history() -> Array:
	return _tribute_history


func issued_orders() -> Array:
	return _issued_orders


func total_delivered_cash_raw() -> int:
	return _total_delivered_cash_raw


func total_delivered_qty_raw() -> Dictionary:
	return _total_delivered_qty_raw.duplicate(true)


func total_local_direct_buy_cash_raw() -> int:
	return _total_local_direct_buy_cash_raw


func total_local_direct_buy_qty_raw() -> Dictionary:
	return _total_local_direct_buy_qty_raw.duplicate(true)


func total_expired_orders() -> int:
	return _total_expired_orders


func gov_account_ref(circle_id: String) -> Array:
	return ["gov", circle_id]


func reserved_raw_of(circle_id: String) -> int:
	return int(_gov_reserved_raw.get(circle_id, 0))


func available_cash_raw(world_ctx: Dictionary, circle_id: String) -> int:
	var led: Ledger = world_ctx["ledger"]
	var g_idx: int = led.find_account(Ledger.AccountType.GOV, circle_id)
	if g_idx < 0:
		return 0
	var bal: int = led.balance_of(g_idx)
	var res: int = int(_gov_reserved_raw.get(circle_id, 0))
	return maxi(0, bal - res)


func release_order_reservation(order_id: String) -> int:
	if not _order_reservations.has(order_id):
		return 0
	var entry: Array = _order_reservations[order_id]
	_order_reservations.erase(order_id)
	var cir: String = String(entry[0])
	var amt: int = int(entry[1])
	_gov_reserved_raw[cir] = maxi(0, int(_gov_reserved_raw.get(cir, 0)) - amt)
	return amt


func _consume_reservation_amount(order_id: String, amount_raw: int) -> void:
	if not _order_reservations.has(order_id) or amount_raw <= 0:
		return
	var entry: Array = _order_reservations[order_id]
	var cir: String = String(entry[0])
	var rem_res: int = int(entry[1])
	var unit_cap: int = int(entry[2])
	var release_amt: int = mini(rem_res, amount_raw)
	_order_reservations[order_id] = [cir, rem_res - release_amt, unit_cap]
	_gov_reserved_raw[cir] = maxi(0, int(_gov_reserved_raw.get(cir, 0)) - release_amt)


func on_delivery(order_id: String, _procurement_kind: String, good_id: String, qty_raw: int, gross_amount_raw: int) -> void:
	_consume_reservation_amount(order_id, gross_amount_raw)
	_total_delivered_qty_raw[good_id] = int(_total_delivered_qty_raw.get(good_id, 0)) + qty_raw
	_total_delivered_cash_raw += gross_amount_raw


func on_order_closed(order_id: String) -> void:
	release_order_reservation(order_id)


func expire_due_orders(world_ctx: Dictionary, day_index: int) -> int:
	var expired_count: int = 0
	var city_sims: Dictionary = world_ctx["city_sims"]
	var city_ids: Array = city_sims.keys()
	city_ids.sort()
	for cid_v in city_ids:
		var book: BuyOrders = (city_sims[cid_v] as Object).call("buy_order_book")
		var removed: Array = book.expire_orders_if_due(day_index)
		for ord_v in removed:
			var ord: Dictionary = ord_v
			if String(ord.get("purpose", "")) == BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT:
				release_order_reservation(String(ord["order_id"]))
				expired_count += 1
				_total_expired_orders += 1
	return expired_count


func _eligible_local_surplus_whole_units(sim: Object, good_id: String) -> int:
	var tracked: PackedStringArray = sim.call("tracked_goods")
	if tracked.find(good_id) < 0:
		return 0
	var mkt: Market = sim.call("market")
	var band: int = mkt.current_band(good_id)
	var ord_goods: Array = _config["routine_ordnance_goods"] as Array
	var is_ordnance: bool = ord_goods.has(good_id)
	var safety_days_bf: Array
	var daily_ref_bf: Array
	if is_ordnance:
		if band != BAND_2_EQUILIBRIUM and band != BAND_3_SURPLUS and band != BAND_4_GLUT:
			return 0
		safety_days_bf = _config["ordnance_local_direct_buy_safety_days"] as Array
		daily_ref_bf = BigFrac.from_int_frac(mkt._ref_of(good_id))
	else:
		if band != BAND_3_SURPLUS and band != BAND_4_GLUT:
			return 0
		safety_days_bf = _config["local_direct_buy_safety_days"] as Array
		daily_ref_bf = BigFrac.from_int_frac(mkt._ref_of(good_id))
		var dc_if: PackedInt64Array = mkt.daily_consumption.get(good_id, IntFrac.zero())
		var dc_bf: Array = BigFrac.from_int_frac(dc_if)
		if BigFrac.cmp(dc_bf, daily_ref_bf) > 0:
			daily_ref_bf = dc_bf
	var wh: Object = sim.call("city_warehouse")
	var stock_raw: int = int(wh.call("quantity_of", good_id))
	var reserve_raw: int = 0
	if BigFrac.sign_of(safety_days_bf) > 0 and BigFrac.sign_of(daily_ref_bf) > 0:
		reserve_raw = _qty_ceil_raw(BigFrac.mul(daily_ref_bf, safety_days_bf), _qty_scale)
	var surplus_raw: int = maxi(0, stock_raw - reserve_raw)
	return int(surplus_raw / _qty_scale)


func _max_affordable_whole_units(sim: Object, good_id: String, max_units: int, budget_raw: int) -> int:
	if max_units <= 0 or budget_raw <= 0:
		return 0
	var mkt: Market = sim.call("market")
	var wh: Object = sim.call("city_warehouse")
	var stock_before: int = int(wh.call("quantity_of", good_id))
	var ref_rate: PackedInt64Array = mkt._ref_of(good_id)
	var specialty: bool = mkt.is_specialty(good_id)
	var pmodel: Object = mkt.price_model
	var lo: int = 0
	var hi: int = max_units
	var best: int = 0
	while lo <= hi:
		var mid: int = int((lo + hi) / 2)
		if mid == 0:
			lo = 1
			continue
		var qty_raw: int = mid * _qty_scale
		var stock_after: int = stock_before - qty_raw
		var raw_area: Array = pmodel.call("trade_value_big", good_id, stock_before, stock_after, ref_rate, specialty)
		var cost_raw: int = _money_raw_city_receives(raw_area, _money_scale)
		if cost_raw <= budget_raw:
			best = mid
			lo = mid + 1
		else:
			hi = mid - 1
	return best


func _try_local_surplus_direct_buy(
	world_ctx: Dictionary,
	sim: Object,
	circle_id: String,
	good_id: String,
	budget_raw: int,
	day_index: int,
	max_qty_units: int = -1,
	use_available_cash_check: bool = true
) -> Array:
	if budget_raw <= 0:
		return [0, 0]
	var eff_budget: int = budget_raw
	if use_available_cash_check:
		eff_budget = mini(eff_budget, available_cash_raw(world_ctx, circle_id))
	if eff_budget <= 0:
		return [0, 0]
	var surplus_units: int = _eligible_local_surplus_whole_units(sim, good_id)
	if max_qty_units >= 0:
		surplus_units = mini(surplus_units, max_qty_units)
	if surplus_units <= 0:
		return [0, 0]
	var buy_units: int = _max_affordable_whole_units(sim, good_id, surplus_units, eff_budget)
	if buy_units <= 0:
		return [0, 0]
	var qty_raw: int = buy_units * _qty_scale
	var led: Ledger = world_ctx["ledger"]
	var g_idx: int = led.find_account(Ledger.AccountType.GOV, circle_id)
	if g_idx < 0:
		return [0, 0]
	var cid: String = String(sim.call("city_id"))
	var memo: String = "official_procurement_local:%s:%s:%s:d%d" % [circle_id, cid, good_id, day_index]
	var mkt: Market = sim.call("market")
	var rcpt: Dictionary = mkt.execute_official_procurement_direct_buy(day_index, g_idx, good_id, qty_raw, memo)
	if rcpt.is_empty():
		return [0, 0]
	var acc_eng: Variant = world_ctx.get("accounting_engine", null)
	if acc_eng != null:
		(acc_eng as Object).call("consume_events", rcpt.get("accounting_events", []))
	var spent_raw: int = int((rcpt["quote"] as Dictionary)["trade_amount_raw"])
	sim.call("record_official_procurement_consumed", good_id, qty_raw)
	_total_delivered_qty_raw[good_id] = int(_total_delivered_qty_raw.get(good_id, 0)) + qty_raw
	_total_delivered_cash_raw += spent_raw
	_total_local_direct_buy_qty_raw[good_id] = int(_total_local_direct_buy_qty_raw.get(good_id, 0)) + qty_raw
	_total_local_direct_buy_cash_raw += spent_raw
	return [spent_raw, qty_raw]


func sweep_open_routine_orders_locally(world_ctx: Dictionary, day_index: int) -> int:
	var total_swept_raw: int = 0
	var led: Ledger = world_ctx["ledger"]
	var city_sims: Dictionary = world_ctx["city_sims"]
	var city_ids: Array = city_sims.keys()
	city_ids.sort()
	for cid_v in city_ids:
		var sim: Object = city_sims[cid_v]
		var book: BuyOrders = sim.call("buy_order_book")
		var active_orders: Array = book.list_active_orders()
		for ord_v in active_orders:
			var ord: Dictionary = ord_v
			if String(ord.get("purpose", "")) != BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT:
				continue
			if String(ord.get("procurement_kind", "")) != PROCUREMENT_ROUTINE_TRIBUTE:
				continue
			var oid: String = String(ord["order_id"])
			if not _order_reservations.has(oid):
				continue
			var entry: Array = _order_reservations[oid]
			var cir: String = String(entry[0])
			var rem_res: int = int(entry[1])
			var rem_raw: int = int(ord["remaining_qty_raw"])
			if rem_res <= 0 or rem_raw <= 0:
				continue
			var rem_units: int = int(rem_raw / _qty_scale)
			if rem_units <= 0:
				continue
			var g_idx: int = led.find_account(Ledger.AccountType.GOV, cir)
			if g_idx < 0:
				continue
			var sweep_budget: int = mini(rem_res, led.balance_of(g_idx))
			var pair: Array = _try_local_surplus_direct_buy(
				world_ctx, sim, cir, String(ord["good_id"]), sweep_budget, day_index, rem_units, false
			)
			var spent_raw: int = int(pair[0])
			var bought_raw: int = int(pair[1])
			if bought_raw <= 0:
				continue
			total_swept_raw += bought_raw
			_consume_reservation_amount(oid, spent_raw)
			var upd_res: Dictionary = book.reduce_order(oid, bought_raw)
			if not bool(upd_res.get("ok", false)) or upd_res.get("order", null) == null:
				release_order_reservation(oid)
	return total_swept_raw


func issue_official_procurement(
	world_ctx: Dictionary,
	city_id: String,
	procurement_kind: String,
	day_index: int,
	goods_budget_raw: Dictionary,
	duration_days: int = -1,
	priority_rank: int = -1
) -> Array:
	if not enabled():
		return []
	if not _city_to_circle.has(city_id):
		return []
	var circle_id: String = String(_city_to_circle[city_id])
	var gov_ref: Array = gov_account_ref(circle_id)
	var sim: Object = (world_ctx["city_sims"] as Dictionary)[city_id]
	var dur: int = int(_config["order_duration_days"]) if duration_days < 0 else maxi(1, duration_days)
	var rank: int = int(_config["buy_order_priority_rank"]) if priority_rank < 0 else priority_rank
	var expires_day: int = day_index + dur

	var avail_raw: int = available_cash_raw(world_ctx, circle_id)
	var created: Array = []
	var mkt: Market = sim.call("market")
	var pmodel: Object = mkt.price_model
	var book: BuyOrders = sim.call("buy_order_book")
	var tracked: PackedStringArray = sim.call("tracked_goods")
	var p_mult: Array = _config["buy_order_price_multiplier"] as Array
	var mkt_prem: Array = _config["buy_order_market_premium_multiplier"] as Array
	var max_p_mult: Array = _config["buy_order_max_price_multiplier"] as Array

	var gkeys: Array = goods_budget_raw.keys()
	gkeys.sort()
	for gid_v in gkeys:
		var gid: String = String(gid_v)
		var b_raw: int = int(goods_budget_raw[gid_v])
		if b_raw <= 0 or avail_raw <= 0:
			continue
		if tracked.find(gid) < 0:
			continue
		var capped_budget: int = mini(b_raw, avail_raw)
		var base_px_bf: Array = BigFrac.from_int_frac(pmodel.call("base_price_of", gid) as PackedInt64Array)
		var max_px_bf: Array = BigFrac.mul(base_px_bf, p_mult)
		var max_dyn_bf: Array = BigFrac.mul(base_px_bf, max_p_mult)
		if pmodel.has_method("price_ceiling_big"):
			var ceil_bf: Array = pmodel.call("price_ceiling_big", gid) as Array
			if not ceil_bf.is_empty() and BigFrac.cmp(max_dyn_bf, ceil_bf) > 0:
				max_dyn_bf = ceil_bf
		if BigFrac.cmp(max_dyn_bf, max_px_bf) < 0:
			max_dyn_bf = max_px_bf
		if BigFrac.sign_of(max_px_bf) <= 0:
			continue
		var unit_cap_raw: int = _money_raw_city_receives(max_dyn_bf, _money_scale)
		if unit_cap_raw <= 0:
			continue
		var whole_units: int = int(capped_budget / unit_cap_raw)
		if whole_units <= 0:
			continue
		var qty_raw: int = whole_units * _qty_scale
		var reserve_raw: int = whole_units * unit_cap_raw
		if reserve_raw > avail_raw:
			continue
		_order_seq += 1
		var oid: String = "gov_%s_%s_%s_%s_%d" % [procurement_kind, circle_id, city_id, gid, _order_seq]
		var add_res: Dictionary = book.add_order({
			"order_id": oid,
			"owner_account": gov_ref,
			"purpose": BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT,
			"target_id": "%s:%s:%d" % [procurement_kind, circle_id, day_index],
			"good_id": gid,
			"remaining_qty_raw": qty_raw,
			"max_unit_price": max_px_bf,
			"priority_rank": rank,
			"created_day": day_index,
			"destination_warehouse_id": null,
			"market_premium_multiplier": mkt_prem,
			"procurement_kind": procurement_kind,
			"expires_day": expires_day,
			"max_dynamic_unit_price": max_dyn_bf,
		})
		if add_res.is_empty() or not bool(add_res.get("ok", true)):
			continue
		_order_reservations[oid] = [circle_id, reserve_raw, unit_cap_raw]
		_gov_reserved_raw[circle_id] = int(_gov_reserved_raw.get(circle_id, 0)) + reserve_raw
		avail_raw -= reserve_raw
		var rec: Dictionary = {
			"order_id": oid,
			"circle_id": circle_id,
			"city_id": city_id,
			"procurement_kind": procurement_kind,
			"good_id": gid,
			"initial_qty_raw": qty_raw,
			"reserved_raw": reserve_raw,
			"created_day": day_index,
			"expires_day": expires_day,
		}
		created.append(rec)
		_issued_orders.append(rec)
	return created


func _pick_safe_external_port(world_ctx: Dictionary, cities: Array, primary_city_id: String, good_id: String) -> String:
	var ordered: Array = [primary_city_id]
	for c_v in cities:
		var cs: String = String(c_v)
		if cs != primary_city_id:
			ordered.append(cs)
	var ord_goods: Array = _config["routine_ordnance_goods"] as Array
	var is_ordnance: bool = ord_goods.has(good_id)
	var city_sims: Dictionary = world_ctx["city_sims"]
	if is_ordnance:
		for c_v in ordered:
			var cid: String = String(c_v)
			if ((city_sims[cid] as Object).call("tracked_goods") as PackedStringArray).find(good_id) >= 0:
				return cid
		return ""
	for c_v in ordered:
		var cid2: String = String(c_v)
		var sim2: Object = city_sims[cid2]
		if (sim2.call("tracked_goods") as PackedStringArray).find(good_id) < 0:
			continue
		var band: int = (sim2.call("market") as Market).current_band(good_id)
		if band != BAND_0_CRITICAL and band != BAND_1_SHORTAGE:
			return cid2
	return ""


func run_quarterly_cycle(world_ctx: Dictionary, day_index: int) -> Dictionary:
	if not enabled():
		return {"ok": true, "tributes": [], "orders": []}
	expire_due_orders(world_ctx, day_index)
	var sweep_iv: int = int(_config["local_sweep_interval_days"])
	if sweep_iv > 0 and day_index > 0 and day_index % sweep_iv == 0:
		sweep_open_routine_orders_locally(world_ctx, day_index)
	var interval: int = int(_config["interval_days"])
	if interval <= 0 or day_index <= 0 or day_index % interval != 0:
		return {"ok": true, "tributes": [], "orders": []}

	var led: Ledger = world_ctx["ledger"]
	var city_sims: Dictionary = world_ctx["city_sims"]
	var acc_eng: Variant = world_ctx.get("accounting_engine", null)
	var floor_raw: int = _money_raw_city_receives(_config["treasury_reserve_floor"] as Array, _money_scale)
	var trib_ratio: Array = _config["surplus_tribute_ratio"] as Array

	var world_cids: Array = city_sims.keys()
	world_cids.sort()
	var world_cid_set: Dictionary = {}
	for c_v in world_cids:
		world_cid_set[String(c_v)] = true

	var tributes: Array = []
	for cid_v in world_cids:
		var cid: String = String(cid_v)
		if not _city_to_circle.has(cid):
			continue
		var cir: String = String(_city_to_circle[cid])
		var sim: Object = city_sims[cid]
		var tr_ref: Array = sim.call("municipal_treasury_account")
		var tr_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(tr_ref[0])), String(tr_ref[1]))
		if tr_idx < 0:
			continue
		var bal_raw: int = led.balance_of(tr_idx)
		if bal_raw <= floor_raw:
			continue
		var trib_raw: int = _int_mul_bf_floor(bal_raw - floor_raw, trib_ratio)
		if trib_raw <= 0:
			continue
		var g_idx: int = led.find_account(Ledger.AccountType.GOV, cir)
		if g_idx < 0:
			continue
		var tid: int = led.transfer(
			day_index,
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.TREASURY_TRIBUTE,
				tr_idx,
				g_idx,
				trib_raw,
				Ledger.ExpenseNature.PASSIVE,
				"quarterly_tribute:%s:%s:d%d" % [cid, cir, day_index]
			)
		)
		if tid < 0:
			return {"ok": false, "error": Int128Math.take_error()}
		if acc_eng != null:
			acc_eng.call("record_treasury_tribute", tr_ref, gov_account_ref(cir), trib_raw)
		var tr_rec: Dictionary = {"day_index": day_index, "city_id": cid, "circle_id": cir, "amount_raw": trib_raw}
		tributes.append(tr_rec)
		_tribute_history.append(tr_rec)

	var orders: Array = []
	var spend_ratio: Array = _config["spend_ratio"] as Array
	var ord_share: Array = _config["ordnance_share"] as Array
	var wp_share: Array = _config["weapons_share_of_ordnance"] as Array
	var cn_share: Array = _config["cannons_share_of_ordnance"] as Array
	var circle_cap_raw: int = _money_raw_city_receives(_config["max_quarterly_budget_per_circle"] as Array, _money_scale)
	var single_cap_raw: int = _money_raw_city_receives(_config["max_single_good_budget_per_order"] as Array, _money_scale)
	var lux_whitelist: Array = _config["routine_luxury_whitelist"] as Array
	var ord_whitelist: Array = _config["routine_ordnance_goods"] as Array

	for cir_v in _circle_ids:
		var cir2: String = String(cir_v)
		var avail_raw: int = available_cash_raw(world_ctx, cir2)
		if avail_raw <= 0:
			continue
		var total_budget: int = _int_mul_bf_floor(avail_raw, spend_ratio)
		if circle_cap_raw > 0 and total_budget > circle_cap_raw:
			total_budget = circle_cap_raw
		if total_budget <= 0:
			continue
		var cities: Array = []
		for c_v in (_circle_to_cities.get(cir2, []) as Array):
			var cs: String = String(c_v)
			if world_cid_set.has(cs):
				cities.append(cs)
		if cities.is_empty():
			continue
		var q_num: int = int(day_index / interval) - 1
		var rot_idx: int = posmod(q_num, cities.size())
		var primary_city_id: String = String(cities[rot_idx])
		var ord_budget: int = _int_mul_bf_floor(total_budget, ord_share)
		var spec_budget: int = total_budget - ord_budget

		var per_good: Dictionary = {}
		if ord_whitelist.has("weapons"):
			var wp_amt: int = _int_mul_bf_floor(ord_budget, wp_share)
			if wp_amt > 0:
				per_good["weapons"] = wp_amt
		if ord_whitelist.has("cannons"):
			var cn_amt: int = _int_mul_bf_floor(ord_budget, cn_share)
			if cn_amt > 0:
				per_good["cannons"] = cn_amt

		var circle_lux: Array = []
		for c_v in cities:
			var mkt_c: Market = (city_sims[c_v] as Object).call("market")
			var specs_arr: Array = mkt_c.specialty_goods.keys()
			specs_arr.sort()
			for g_v in specs_arr:
				var gs: String = String(g_v)
				if lux_whitelist.has(gs) and not _is_forbidden(gs) and not circle_lux.has(gs):
					circle_lux.append(gs)
		var chosen_specs: Array = []
		if not circle_lux.is_empty():
			chosen_specs = circle_lux.duplicate()
			chosen_specs.sort()
		else:
			for g_v in lux_whitelist:
				var gs2: String = String(g_v)
				if not _is_forbidden(gs2):
					chosen_specs.append(gs2)
			chosen_specs.sort()
		if not chosen_specs.is_empty() and spec_budget > 0:
			var start_i: int = posmod(q_num, chosen_specs.size())
			var pick_n: int = mini(3, chosen_specs.size())
			var picked: Array = []
			for off in range(pick_n):
				picked.append(String(chosen_specs[(start_i + off) % chosen_specs.size()]))
			var share_each: int = int(spec_budget / picked.size())
			for gs_p in picked:
				per_good[gs_p] = int(per_good.get(gs_p, 0)) + share_each

		var scan_order: Array = [primary_city_id]
		for c_v in cities:
			var cs2: String = String(c_v)
			if cs2 != primary_city_id:
				scan_order.append(cs2)
		var pg_keys: Array = per_good.keys()
		pg_keys.sort()
		for gid_v in pg_keys:
			var gid: String = String(gid_v)
			if _is_forbidden(gid):
				continue
			var good_budget: int = int(per_good[gid])
			if single_cap_raw > 0 and good_budget > single_cap_raw:
				good_budget = single_cap_raw
			if good_budget <= 0:
				continue
			var rem_budget: int = good_budget
			for sc_v in scan_order:
				if rem_budget <= 0:
					break
				var pair: Array = _try_local_surplus_direct_buy(
					world_ctx, city_sims[sc_v], cir2, gid, rem_budget, day_index
				)
				rem_budget -= int(pair[0])
			if rem_budget <= 0:
				continue
			var target_cid: String = _pick_safe_external_port(world_ctx, cities, primary_city_id, gid)
			if target_cid == "":
				continue
			var issued: Array = issue_official_procurement(
				world_ctx, target_cid, PROCUREMENT_ROUTINE_TRIBUTE, day_index, {gid: rem_budget}
			)
			orders.append_array(issued)

	return {"ok": true, "tributes": tributes, "orders": orders}


func export_save_state() -> Dictionary:
	return {
		"enabled": enabled(),
		"order_reservations": _order_reservations.duplicate(true),
		"gov_reserved_raw": _gov_reserved_raw.duplicate(true),
		"order_seq": _order_seq,
		"tribute_history": _tribute_history.duplicate(true),
		"issued_orders": _issued_orders.duplicate(true),
		"total_delivered_qty_raw": _total_delivered_qty_raw.duplicate(true),
		"total_delivered_cash_raw": _total_delivered_cash_raw,
		"total_local_direct_buy_qty_raw": _total_local_direct_buy_qty_raw.duplicate(true),
		"total_local_direct_buy_cash_raw": _total_local_direct_buy_cash_raw,
		"total_expired_orders": _total_expired_orders,
	}


func restore_save_state(st: Variant) -> Dictionary:
	if st == null:
		return {"ok": true}
	if not (st is Dictionary):
		return {"ok": false, "error": ERR_VALUE}
	var d: Dictionary = st
	if d.has("enabled"):
		_config["enabled"] = bool(d["enabled"])
	_order_reservations = (d.get("order_reservations", {}) as Dictionary).duplicate(true)
	_gov_reserved_raw = (d.get("gov_reserved_raw", {}) as Dictionary).duplicate(true)
	_order_seq = int(d.get("order_seq", 0))
	_tribute_history = (d.get("tribute_history", []) as Array).duplicate(true)
	_issued_orders = (d.get("issued_orders", []) as Array).duplicate(true)
	_total_delivered_qty_raw = (d.get("total_delivered_qty_raw", {}) as Dictionary).duplicate(true)
	_total_delivered_cash_raw = int(d.get("total_delivered_cash_raw", 0))
	_total_local_direct_buy_qty_raw = (d.get("total_local_direct_buy_qty_raw", {}) as Dictionary).duplicate(true)
	_total_local_direct_buy_cash_raw = int(d.get("total_local_direct_buy_cash_raw", 0))
	_total_expired_orders = int(d.get("total_expired_orders", 0))
	return {"ok": true}
