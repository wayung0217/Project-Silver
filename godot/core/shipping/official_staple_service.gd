class_name OfficialStapleService
extends RefCounted

## 《白銀世紀》G26/G26B 官督民生點對點擺渡服務（GDScript，1:1 對齊 official_staple_service.py）。
## 硬性邊界：
## 1. 僅服務標記為 official_staple 之雙港漕船，O(1) 僅讀兩港 rice/salt/timber/bricks。
## 2. G26B 官民高低水位分層：
##    - 急診救命模式（僅米／鹽）：對岸 < emergency_stock_days（7 天）時無條件免除商業正毛利門檻馳援，
##      補至 emergency_target_stock_days（10 天）＋單程航行消耗，起運港保留 origin_min_reserve_days（4 天）。
##    - 對岸米／鹽皆 >= 7 天時絕不搶運米／鹽，將 7～16 天偏缺漲價波段留給玩家與宿敵。
##    - 平時建材活水（木／磚）：對岸無急診、建材 < 12 天、起運港 > 6 天且扣雙向港稅後正毛利才運。
##    - 主動折返防發呆：停港無貨可運時待命 idle_recheck_ticks（6 小時）後主動折返對岸巡檢。
## 3. 完全繞過 trader_ai 尋路與 trader_advisor 週檢。
## 4. 終身零擴編（禁加船、禁開新隊、禁造船）且完全排除於 PolityGovernance 商引與商首外。

const BigFrac = preload("res://core/num/big_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")

const BPS_DENOM: int = 10000
const DEFAULT_ALLOWED_GOODS: Array[String] = ["rice", "salt", "timber", "bricks"]
const DEFAULT_EMERGENCY_GOODS: Array[String] = ["rice", "salt"]
const DEFAULT_CONSTRUCTION_GOODS: Array[String] = ["timber", "bricks"]

var _enabled: bool = true
var _allowed_goods: Array[String] = []
var _emergency_goods: Array[String] = []
var _construction_goods: Array[String] = []
var _emergency_stock_days: Array = []
var _emergency_target_stock_days: Array = []
var _dest_safety_stock_days: Array = []
var _origin_min_reserve_days: Array = []
var _construction_dest_max_days: Array = []
var _construction_origin_min_days: Array = []
var _idle_recheck_ticks: int = 6
var _idle_wait_ticks: int = 6
var _min_margin_ratio_bps: int = 0
var _min_cargo_ratio_bps: int = 500

var _trader_routes: Dictionary = {}        # trader_id -> [port_a, port_b]
var _trader_display_names: Dictionary = {} # trader_id -> display_name_zh
var _next_action_tick: Dictionary = {}     # fleet_id -> int
var _idle_pending_return: Dictionary = {}  # fleet_id -> bool
var total_trips: int = 0
var total_units_moved_raw: int = 0
var emergency_trips: int = 0
var emergency_units_moved_raw: int = 0


func _init(
		raw_cfg: Dictionary,
		trader_routes: Dictionary,
		trader_display_names: Dictionary = {}) -> void:
	_enabled = bool(raw_cfg.get("enabled", true))
	_allowed_goods = _parse_str_list(raw_cfg.get("allowed_goods", DEFAULT_ALLOWED_GOODS), DEFAULT_ALLOWED_GOODS)
	_emergency_goods = _parse_str_list(raw_cfg.get("emergency_goods", DEFAULT_EMERGENCY_GOODS), DEFAULT_EMERGENCY_GOODS)
	_construction_goods = _parse_str_list(raw_cfg.get("construction_goods", DEFAULT_CONSTRUCTION_GOODS), DEFAULT_CONSTRUCTION_GOODS)

	_emergency_stock_days = _parse_bf_safe(raw_cfg.get("emergency_stock_days", "7"), 7)
	_emergency_target_stock_days = _parse_bf_safe(raw_cfg.get("emergency_target_stock_days", "14"), 14)
	_dest_safety_stock_days = _parse_bf_safe(raw_cfg.get("dest_safety_stock_days", "16"), 16)
	_origin_min_reserve_days = _parse_bf_safe(raw_cfg.get("origin_min_reserve_days", "4"), 4)
	_construction_dest_max_days = _parse_bf_safe(raw_cfg.get("construction_dest_max_days", raw_cfg.get("dest_safety_stock_days", "16")), 16)
	_construction_origin_min_days = _parse_bf_safe(raw_cfg.get("construction_origin_min_days", "5"), 5)
	_idle_recheck_ticks = maxi(1, int(raw_cfg.get("idle_recheck_ticks", raw_cfg.get("idle_wait_ticks", 6))))
	_idle_wait_ticks = maxi(1, int(raw_cfg.get("idle_wait_ticks", _idle_recheck_ticks)))
	_min_margin_ratio_bps = int(raw_cfg.get("min_margin_ratio_bps", 0))
	_min_cargo_ratio_bps = int(raw_cfg.get("min_cargo_ratio_bps", 500))

	_trader_routes = {}
	for tid_v in trader_routes:
		var pair_v: Variant = trader_routes[tid_v]
		if pair_v is Array and (pair_v as Array).size() == 2:
			_trader_routes[String(tid_v)] = [String((pair_v as Array)[0]), String((pair_v as Array)[1])]
	_trader_display_names = trader_display_names.duplicate()


static func _parse_str_list(v: Variant, fallback: Array[String]) -> Array[String]:
	var out: Array[String] = []
	if v is Array:
		for g_v in (v as Array):
			var gs: String = String(g_v)
			if not gs.is_empty():
				out.append(gs)
	if out.is_empty():
		out = fallback.duplicate()
	return out


static func _parse_bf_safe(v: Variant, fallback_int: int) -> Array:
	if v is Array and (v as Array).size() == 2:
		return v as Array
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var r: Dictionary = WorldDataLoader.parse_exact_fraction(String(v), "official_staple")
		if bool(r.get("ok", false)):
			return r["value"] as Array
	return BigFrac.from_int(fallback_int)


static func _ceil_bf_to_int(val: Array) -> int:
	if BigFrac.sign_of(val) <= 0:
		return 0
	var fl: int = BigFrac.floor_int(val)
	if BigFrac.cmp(val, BigFrac.from_int(fl)) > 0:
		return fl + 1
	return fl


func enabled() -> bool:
	return _enabled


func official_trader_ids() -> Array[String]:
	var out: Array[String] = []
	for k in _trader_routes:
		out.append(String(k))
	out.sort()
	return out


func display_name_of(trader_id: String) -> String:
	return String(_trader_display_names.get(trader_id, trader_id))


func route_ports_of(trader_id: String) -> Array:
	return _trader_routes.get(trader_id, []) as Array


func handles_trader_id(trader_id: String) -> bool:
	return _enabled and _trader_routes.has(trader_id)


func handles_fleet(fleet: Fleet.FleetInstance) -> bool:
	if fleet == null or fleet.owner_account_ref.size() < 2:
		return false
	if String(fleet.owner_account_ref[0]) != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
		return false
	return handles_trader_id(String(fleet.owner_account_ref[1]))


func total_units_moved(qty_scale: int = 1000) -> Array:
	return BigFrac.make_ints(total_units_moved_raw, maxi(1, qty_scale))


func to_save_dict() -> Dictionary:
	return {
		"next_action_tick": _next_action_tick.duplicate(),
		"idle_pending_return": _idle_pending_return.duplicate(),
		"total_trips": total_trips,
		"total_units_moved_raw": total_units_moved_raw,
		"emergency_trips": emergency_trips,
		"emergency_units_moved_raw": emergency_units_moved_raw,
	}


func restore_save_dict(d: Dictionary) -> void:
	_next_action_tick.clear()
	var nt_v: Variant = d.get("next_action_tick", {})
	if nt_v is Dictionary:
		for k in (nt_v as Dictionary):
			_next_action_tick[String(k)] = int((nt_v as Dictionary)[k])
	_idle_pending_return.clear()
	var ipr_v: Variant = d.get("idle_pending_return", {})
	if ipr_v is Dictionary:
		for k2 in (ipr_v as Dictionary):
			_idle_pending_return[String(k2)] = bool((ipr_v as Dictionary)[k2])
	total_trips = int(d.get("total_trips", 0))
	total_units_moved_raw = int(d.get("total_units_moved_raw", 0))
	emergency_trips = int(d.get("emergency_trips", 0))
	emergency_units_moved_raw = int(d.get("emergency_units_moved_raw", 0))


func _stock_days_bundle(world: Variant, port_id: String, good_id: String, qty_scale: int) -> Array:
	var city = world.get_city(port_id)
	if city == null:
		return [BigFrac.from_int(9999), 0, BigFrac.zero()]
	var q_raw: int = int(city.city_warehouse().quantity_of(good_id))
	var ref_bf: Array = _ref_cons_bf(city.market(), good_id)
	if BigFrac.sign_of(ref_bf) <= 0:
		return [BigFrac.from_int(9999), q_raw, BigFrac.zero()]
	var q_bf: Array = BigFrac.make_ints(q_raw, qty_scale)
	return [BigFrac.div(q_bf, ref_bf), q_raw, ref_bf]


static func _ref_cons_bf(mkt: Variant, good_id: String) -> Array:
	var rr: Dictionary = mkt.pricing_reference_rate
	if not rr.has(good_id):
		return BigFrac.zero()
	var v: Variant = rr[good_id]
	if v is PackedInt64Array and (v as PackedInt64Array).size() == 2:
		return BigFrac.make_ints(int(v[0]), int(v[1]))
	if v is Array and (v as Array).size() == 2:
		return v as Array
	return BigFrac.zero()


func _one_way_voyage_days(world: Variant, fleet: Fleet.FleetInstance, origin_id: String, dest_id: String) -> Array:
	var cfg: Dictionary = world.config()
	var sc = world.sea_chart()
	if sc == null:
		return BigFrac.one()
	var rt: Dictionary = sc.shortest_route(origin_id, dest_id)
	if not bool(rt.get("ok", false)):
		return BigFrac.one()
	var route_d: Dictionary = rt.get("route", {}) as Dictionary
	var total_dist: PackedInt64Array = route_d.get("total", IntFrac.zero()) as PackedInt64Array
	var hull_cfg: Variant = null
	var hm = world.hull_repair_manager()
	if hm != null:
		hull_cfg = hm.config
	var spd: PackedInt64Array = fleet.effective_speed_cells_per_tick(hull_cfg)
	if spd.size() < 2 or int(spd[0]) <= 0:
		spd = fleet.speed_cells_per_tick
	var vt_r: Dictionary = SeaChart.compute_voyage_ticks(total_dist, spd, int(cfg["min_voyage_ticks"]))
	if not bool(vt_r.get("ok", false)):
		return BigFrac.one()
	var ticks: int = int(vt_r.get("value", 24))
	return BigFrac.make_ints(ticks, maxi(1, int(cfg["ticks_per_day"])))


func _max_affordable_units(mkt: Variant, good_id: String, max_units: int, cash_raw: int, qty_scale: int, counterparty: Array) -> int:
	if max_units <= 0 or cash_raw <= 0:
		return 0
	var lo: int = 0
	var hi: int = max_units
	var best: int = 0
	while lo <= hi:
		var mid: int = int((lo + hi) / 2)
		if mid <= 0:
			lo = mid + 1
			continue
		var q: Dictionary = mkt.quote_buy(good_id, mid * qty_scale, counterparty)
		if q.is_empty():
			hi = mid - 1
			continue
		var cost_raw: int = -int(q.get("net_cash_delta_raw", 0))
		if cost_raw <= cash_raw:
			best = mid
			lo = mid + 1
		else:
			hi = mid - 1
	return best


func _sell_all_at_port(world: Variant, fleet: Fleet.FleetInstance) -> void:
	var gids: Array = Array(fleet.cargo_hold.list_goods())
	gids.sort()
	for gid_v in gids:
		var gid: String = String(gid_v)
		var q_raw: int = int(fleet.cargo_hold.quantity_of(gid))
		if q_raw <= 0:
			continue
		world.sell_fleet_cargo_at_port(fleet.fleet_id, gid, q_raw, null)


func _plan_loads(world: Variant, origin_id: String, dest_id: String, fleet: Fleet.FleetInstance) -> Dictionary:
	var orig_city = world.get_city(origin_id)
	var dest_city = world.get_city(dest_id)
	if orig_city == null or dest_city == null:
		return {"picks": [], "is_emergency": false}
	var cfg: Dictionary = world.config()
	var qty_scale: int = int(cfg["qty_scale"])
	var led: Ledger = world.ledger()
	var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, String(fleet.owner_account_ref[1]))
	if acct_idx < 0:
		return {"picks": [], "is_emergency": false}
	var cash_raw: int = led.balance_of(acct_idx)
	if cash_raw <= 0:
		return {"picks": [], "is_emergency": false}
	var per_good_spaces: Dictionary = cfg["per_good_cargo_spaces"]
	var def_space: Variant = cfg["default_good_cargo_space"]
	var free_space_bf: Array = fleet.remaining_cargo_space_big(per_good_spaces, def_space)
	if BigFrac.sign_of(free_space_bf) <= 0:
		return {"picks": [], "is_emergency": false}

	var voyage_days_bf: Array = _one_way_voyage_days(world, fleet, origin_id, dest_id)
	var orig_mkt = orig_city.market()
	var dest_mkt = dest_city.market()
	var orig_tracked: PackedStringArray = orig_city.tracked_goods()
	var dest_tracked: PackedStringArray = dest_city.tracked_goods()
	var acct_ref: Array = fleet.owner_account_ref

	# 1. 檢查對岸是否有米／鹽急診斷糧（< emergency_stock_days）
	var dest_has_any_emergency: bool = false
	var em_cands: Array = []
	for gid in _emergency_goods:
		if not _allowed_goods.has(gid):
			continue
		if not orig_tracked.has(gid) or not dest_tracked.has(gid):
			continue
		var dd: Array = _stock_days_bundle(world, dest_id, gid, qty_scale)
		var dest_days_bf: Array = dd[0]
		var dest_qty_raw: int = int(dd[1])
		var dest_ref_bf: Array = dd[2]
		if BigFrac.sign_of(dest_ref_bf) <= 0 or BigFrac.cmp(dest_days_bf, _emergency_stock_days) >= 0:
			continue
		dest_has_any_emergency = true
		var od: Array = _stock_days_bundle(world, origin_id, gid, qty_scale)
		var orig_days_bf: Array = od[0]
		var orig_qty_raw: int = int(od[1])
		var orig_ref_bf: Array = od[2]
		if BigFrac.cmp(orig_days_bf, _origin_min_reserve_days) <= 0:
			continue
		var reserve_bf: Array = BigFrac.mul(orig_ref_bf, _origin_min_reserve_days) if BigFrac.sign_of(orig_ref_bf) > 0 else BigFrac.zero()
		var avail_units: int = BigFrac.floor_int(BigFrac.sub(BigFrac.make_ints(orig_qty_raw, qty_scale), reserve_bf))
		if avail_units <= 0:
			continue
		var target_qty_bf: Array = BigFrac.mul(dest_ref_bf, BigFrac.add(_emergency_target_stock_days, voyage_days_bf))
		var needed_units: int = _ceil_bf_to_int(BigFrac.sub(target_qty_bf, BigFrac.make_ints(dest_qty_raw, qty_scale)))
		if needed_units <= 0:
			continue
		em_cands.append({"days": dest_days_bf, "good_id": gid, "max_need": mini(avail_units, needed_units)})

	if not em_cands.is_empty():
		em_cands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var c: int = BigFrac.cmp(a["days"] as Array, b["days"] as Array)
			if c != 0:
				return c < 0
			return String(a["good_id"]) < String(b["good_id"])
		)
		var picks: Array = []
		var rem_space_bf: Array = free_space_bf
		var rem_cash_raw: int = cash_raw
		for c_v in em_cands:
			var c: Dictionary = c_v
			var gid_e: String = String(c["good_id"])
			var unit_sp: Array = BigFrac.from_variant(per_good_spaces.get(gid_e, def_space))
			if unit_sp.is_empty() or BigFrac.sign_of(unit_sp) <= 0:
				unit_sp = BigFrac.one()
			var cap_u: int = BigFrac.floor_int(BigFrac.div(rem_space_bf, unit_sp))
			var lim_u: int = mini(cap_u, int(c["max_need"]))
			var buy_u: int = _max_affordable_units(orig_mkt, gid_e, lim_u, rem_cash_raw, qty_scale, acct_ref)
			if buy_u <= 0:
				continue
			var q_e: Dictionary = orig_mkt.quote_buy(gid_e, buy_u * qty_scale, acct_ref)
			if q_e.is_empty():
				continue
			rem_cash_raw -= -int(q_e.get("net_cash_delta_raw", 0))
			rem_space_bf = BigFrac.sub(rem_space_bf, BigFrac.mul(BigFrac.from_int(buy_u), unit_sp))
			picks.append({"good_id": gid_e, "units": buy_u})
			if BigFrac.sign_of(rem_space_bf) <= 0 or rem_cash_raw <= 0:
				break
		if not picks.is_empty():
			return {"picks": picks, "is_emergency": true}

	if dest_has_any_emergency:
		return {"picks": [], "is_emergency": false}

	# 2. 平時建材活水（僅 timber / bricks）：對岸 < 12 天、本港 > 6 天且扣雙向港稅後正毛利
	var total_cap_bf: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
	var min_cargo_frac: Array = BigFrac.make_ints(_min_cargo_ratio_bps, BPS_DENOM)
	var min_margin_bps: int = maxi(0, _min_margin_ratio_bps)
	var best_score: Array = BigFrac.from_int(-1)
	var best_gid: String = ""
	var best_units: int = 0

	for gid_c in _construction_goods:
		if not _allowed_goods.has(gid_c):
			continue
		if not orig_tracked.has(gid_c) or not dest_tracked.has(gid_c):
			continue
		var dd_c: Array = _stock_days_bundle(world, dest_id, gid_c, qty_scale)
		var dest_days_c: Array = dd_c[0]
		if BigFrac.cmp(dest_days_c, _construction_dest_max_days) >= 0:
			continue
		var od_c: Array = _stock_days_bundle(world, origin_id, gid_c, qty_scale)
		var orig_days_c: Array = od_c[0]
		var orig_qty_c: int = int(od_c[1])
		var orig_ref_c: Array = od_c[2]
		if BigFrac.cmp(orig_days_c, _construction_origin_min_days) <= 0:
			continue
		var reserve_c: Array = BigFrac.mul(orig_ref_c, _construction_origin_min_days) if BigFrac.sign_of(orig_ref_c) > 0 else BigFrac.zero()
		var avail_c: int = BigFrac.floor_int(BigFrac.sub(BigFrac.make_ints(orig_qty_c, qty_scale), reserve_c))
		if avail_c <= 0:
			continue
		var unit_sp_c: Array = BigFrac.from_variant(per_good_spaces.get(gid_c, def_space))
		if unit_sp_c.is_empty() or BigFrac.sign_of(unit_sp_c) <= 0:
			unit_sp_c = BigFrac.one()
		var cap_c: int = BigFrac.floor_int(BigFrac.div(free_space_bf, unit_sp_c))
		var buy_c: int = _max_affordable_units(orig_mkt, gid_c, mini(cap_c, avail_c), cash_raw, qty_scale, acct_ref)
		if buy_c <= 0:
			continue
		var load_sp_c: Array = BigFrac.mul(BigFrac.from_int(buy_c), unit_sp_c)
		if BigFrac.cmp(load_sp_c, BigFrac.mul(total_cap_bf, min_cargo_frac)) < 0:
			continue
		var q_buy: Dictionary = orig_mkt.quote_buy(gid_c, buy_c * qty_scale, acct_ref)
		var q_sell: Dictionary = dest_mkt.quote_sell(gid_c, buy_c * qty_scale, acct_ref)
		if q_buy.is_empty() or q_sell.is_empty():
			continue
		var cost_raw: int = -int(q_buy.get("net_cash_delta_raw", 0))
		var rev_raw: int = int(q_sell.get("net_cash_delta_raw", 0))
		var profit_raw: int = rev_raw - cost_raw
		if cost_raw <= 0 or profit_raw <= 0:
			continue
		var lhs_bi: PackedInt64Array = BigInt.mul_i64(profit_raw, BPS_DENOM)
		var rhs_bi: PackedInt64Array = BigInt.mul_i64(cost_raw, min_margin_bps)
		if BigInt.cmp(lhs_bi, rhs_bi) < 0:
			continue
		var score_c: Array = BigFrac.add(
			BigFrac.make_ints(profit_raw, cost_raw),
			BigFrac.sub(_construction_dest_max_days, dest_days_c)
		)
		if BigFrac.cmp(score_c, best_score) > 0:
			best_score = score_c
			best_gid = gid_c
			best_units = buy_c

	if not best_gid.is_empty() and best_units > 0:
		return {"picks": [{"good_id": best_gid, "units": best_units}], "is_emergency": false}
	return {"picks": [], "is_emergency": false}


func _dest_has_emergency_shortage(world: Variant, dest_id: String, qty_scale: int) -> bool:
	var dest_city = world.get_city(dest_id)
	if dest_city == null:
		return false
	var dest_tracked: PackedStringArray = dest_city.tracked_goods()
	for gid in _emergency_goods:
		if not _allowed_goods.has(gid) or not dest_tracked.has(gid):
			continue
		var dd: Array = _stock_days_bundle(world, dest_id, gid, qty_scale)
		if BigFrac.sign_of(dd[2] as Array) > 0 and BigFrac.cmp(dd[0] as Array, _emergency_stock_days) < 0:
			return true
	return false


func handle_docked_fleet(world: Variant, fleet: Fleet.FleetInstance, port_id: String, tick_idx: int) -> Dictionary:
	if not handles_fleet(fleet):
		return {"ok": true, "handled": false}
	var cfg: Dictionary = world.config()
	if fleet.is_repairing(tick_idx):
		return {"ok": true, "handled": true}
	if tick_idx < fleet.earliest_departure_tick(int(cfg["port_min_stay_ticks"])):
		return {"ok": true, "handled": true}
	if tick_idx < int(_next_action_tick.get(fleet.fleet_id, 0)):
		return {"ok": true, "handled": true}

	var tid: String = String(fleet.owner_account_ref[1])
	var pair: Array = _trader_routes[tid]
	var dest_id: String = String(pair[1]) if port_id == String(pair[0]) else String(pair[0])
	var qty_scale: int = int(cfg["qty_scale"])
	var day_index: int = int(world.active_round_index())
	var events: Array = []

	if not fleet.cargo_hold.list_goods().is_empty():
		_sell_all_at_port(world, fleet)

	var hull_mgr = world.hull_repair_manager()
	if hull_mgr != null:
		var hm_cfg: Dictionary = hull_mgr.config
		if bool(hm_cfg.get("enabled", false)):
			var led_r: Ledger = world.ledger()
			var rep_r: Dictionary = hull_mgr.try_auto_repair_fleet(
				fleet.to_repair_dict(),
				port_id,
				led_r,
				day_index,
				tick_idx,
				int(cfg["port_min_stay_ticks"]),
				led_r.trader_allow_negative_buy,
				{"mandatory_only": false}
			)
			if bool(rep_r.get("ok", false)):
				if rep_r.get("fleet_update", null) != null:
					fleet.apply_repair_update(rep_r["fleet_update"])
				if rep_r.has("accounting_events"):
					events.append_array(rep_r["accounting_events"] as Array)
			var red_th: PackedInt64Array = hm_cfg["red_zone_mandatory_ratio"] as PackedInt64Array
			if fleet.is_repairing(tick_idx) or HullRepair.fcmp(fleet.min_hull_ratio, red_th) <= 0:
				_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
				return {"ok": true, "handled": true, "accounting_events": events}

	if not fleet.has_min_crew_to_depart:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
		return {"ok": true, "handled": true, "accounting_events": events}

	var plan: Dictionary = _plan_loads(world, port_id, dest_id, fleet)
	var picks: Array = plan.get("picks", []) as Array
	var is_emergency_trip: bool = bool(plan.get("is_emergency", false))
	var loaded_any: bool = false
	var orig_city = world.get_city(port_id)
	for p_v in picks:
		var pd: Dictionary = p_v
		var units: int = int(pd.get("units", 0))
		if units <= 0:
			continue
		var rcpt: Dictionary = Fleet.fleet_buy_from_market(
			fleet,
			orig_city.market(),
			day_index,
			tick_idx,
			String(pd["good_id"]),
			units * qty_scale,
			cfg["per_good_cargo_spaces"],
			cfg["default_good_cargo_space"]
		)
		if not rcpt.is_empty():
			if rcpt.has("accounting_events"):
				events.append_array(rcpt["accounting_events"] as Array)
			var q_d: Dictionary = rcpt.get("quote", {}) as Dictionary
			var bought_raw: int = int(q_d.get("qty_raw", q_d.get("quantity_raw", rcpt.get("qty_raw", rcpt.get("quantity_raw", 0)))))
			if bought_raw > 0:
				loaded_any = true
				total_units_moved_raw += bought_raw
				if is_emergency_trip:
					emergency_units_moved_raw += bought_raw

	if loaded_any:
		_idle_pending_return.erase(fleet.fleet_id)
	else:
		var dest_urgent: bool = _dest_has_emergency_shortage(world, dest_id, qty_scale)
		var already_waited: bool = bool(_idle_pending_return.get(fleet.fleet_id, false))
		if not dest_urgent and not already_waited:
			_idle_pending_return[fleet.fleet_id] = true
			_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
			return {"ok": true, "handled": true, "accounting_events": events}
		_idle_pending_return.erase(fleet.fleet_id)

	if not fleet.has_min_crew_to_depart:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
		return {"ok": true, "handled": true, "accounting_events": events}

	var dep_r: Dictionary = world.depart_fleet_with_hooks(fleet.fleet_id, dest_id, tick_idx)
	if bool(dep_r.get("ok", false)):
		total_trips += 1
		if is_emergency_trip and loaded_any:
			emergency_trips += 1
		_next_action_tick[fleet.fleet_id] = tick_idx + 1
	else:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
	return {"ok": true, "handled": true, "accounting_events": events}
