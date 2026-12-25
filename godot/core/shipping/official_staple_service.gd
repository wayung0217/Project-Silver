class_name OfficialStapleService
extends RefCounted

## 《白銀世紀》G26 官督民生點對點擺渡服務（GDScript，1:1 對齊 official_staple_service.py）。
## 硬性邊界：
## 1. 僅服務標記為 official_staple 之雙港漕船，O(1) 僅讀兩港 rice/salt/timber/bricks。
## 2. 完全繞過 trader_ai 尋路與 trader_advisor 週檢。
## 3. 終身零擴編（禁加船、禁開新隊、禁造船）且完全排除於 PolityGovernance 商引與商首外。

const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")

const BPS_DENOM: int = 10000
const DEFAULT_ALLOWED_GOODS: Array[String] = ["rice", "salt", "timber", "bricks"]

var _enabled: bool = true
var _allowed_goods: Array[String] = []
var _dest_safety_stock_days: Array = []
var _origin_min_reserve_days: Array = []
var _idle_wait_ticks: int = 12
var _min_margin_ratio_bps: int = 200
var _min_cargo_ratio_bps: int = 500

var _trader_routes: Dictionary = {}        # trader_id -> [port_a, port_b]
var _trader_display_names: Dictionary = {} # trader_id -> display_name_zh
var _next_action_tick: Dictionary = {}     # fleet_id -> int
var total_trips: int = 0
var total_units_moved_raw: int = 0


func _init(
		raw_cfg: Dictionary,
		trader_routes: Dictionary,
		trader_display_names: Dictionary = {}) -> void:
	_enabled = bool(raw_cfg.get("enabled", true))
	_allowed_goods.clear()
	var rg_v: Variant = raw_cfg.get("allowed_goods", DEFAULT_ALLOWED_GOODS)
	if rg_v is Array:
		for g_v in (rg_v as Array):
			var gs: String = String(g_v)
			if not gs.is_empty():
				_allowed_goods.append(gs)
	if _allowed_goods.is_empty():
		_allowed_goods = DEFAULT_ALLOWED_GOODS.duplicate()

	_dest_safety_stock_days = _parse_bf_safe(raw_cfg.get("dest_safety_stock_days", "18"), 18)
	_origin_min_reserve_days = _parse_bf_safe(raw_cfg.get("origin_min_reserve_days", "5"), 5)
	_idle_wait_ticks = maxi(1, int(raw_cfg.get("idle_wait_ticks", 12)))
	_min_margin_ratio_bps = int(raw_cfg.get("min_margin_ratio_bps", 200))
	_min_cargo_ratio_bps = int(raw_cfg.get("min_cargo_ratio_bps", 500))

	_trader_routes = {}
	for tid_v in trader_routes:
		var pair_v: Variant = trader_routes[tid_v]
		if pair_v is Array and (pair_v as Array).size() == 2:
			_trader_routes[String(tid_v)] = [String((pair_v as Array)[0]), String((pair_v as Array)[1])]
	_trader_display_names = trader_display_names.duplicate()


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


func to_save_dict() -> Dictionary:
	return {
		"next_action_tick": _next_action_tick.duplicate(),
		"total_trips": total_trips,
		"total_units_moved_raw": total_units_moved_raw,
	}


func restore_save_dict(d: Dictionary) -> void:
	_next_action_tick.clear()
	var nt_v: Variant = d.get("next_action_tick", {})
	if nt_v is Dictionary:
		for k in (nt_v as Dictionary):
			_next_action_tick[String(k)] = int((nt_v as Dictionary)[k])
	total_trips = int(d.get("total_trips", 0))
	total_units_moved_raw = int(d.get("total_units_moved_raw", 0))


func _stock_days_bf(world: Variant, port_id: String, good_id: String, qty_scale: int) -> Array:
	var city = world.get_city(port_id)
	if city == null:
		return [BigFrac.from_int(9999), 0]
	var q_raw: int = int(city.city_warehouse().quantity_of(good_id))
	var ref_bf: Array = _ref_cons_bf(city.market(), good_id)
	if BigFrac.sign_of(ref_bf) <= 0:
		return [BigFrac.from_int(9999), q_raw]
	var q_bf: Array = BigFrac.make_ints(q_raw, qty_scale)
	return [BigFrac.div(q_bf, ref_bf), q_raw]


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


static func _mkt_price_bf(mkt: Variant, good_id: String) -> Array:
	var p: PackedInt64Array = mkt.current_price(good_id)
	if p.size() == 2:
		return BigFrac.make_ints(int(p[0]), int(p[1]))
	return BigFrac.zero()


func _sell_all_at_port(world: Variant, fleet: Fleet.FleetInstance) -> void:
	var gids: Array = Array(fleet.cargo_hold.list_goods())
	gids.sort()
	for gid_v in gids:
		var gid: String = String(gid_v)
		var q_raw: int = int(fleet.cargo_hold.quantity_of(gid))
		if q_raw <= 0:
			continue
		world.sell_fleet_cargo_at_port(fleet.fleet_id, gid, q_raw, null)


func _pick_best_good(world: Variant, origin_id: String, dest_id: String, fleet: Fleet.FleetInstance) -> Dictionary:
	var orig_city = world.get_city(origin_id)
	var dest_city = world.get_city(dest_id)
	if orig_city == null or dest_city == null:
		return {}
	var cfg: Dictionary = world.config()
	var qty_scale: int = int(cfg["qty_scale"])
	var money_scale: int = int(cfg["money_scale"])
	var led: Ledger = world.ledger()
	var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, String(fleet.owner_account_ref[1]))
	if acct_idx < 0:
		return {}
	var cash_raw: int = led.balance_of(acct_idx)
	if cash_raw <= 0:
		return {}
	var per_good_spaces: Dictionary = cfg["per_good_cargo_spaces"]
	var def_space: Variant = cfg["default_good_cargo_space"]
	var free_space_bf: Array = fleet.remaining_cargo_space_big(per_good_spaces, def_space)
	if BigFrac.sign_of(free_space_bf) <= 0:
		return {}
	var total_cap_bf: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
	var min_margin_mult: Array = BigFrac.add(BigFrac.one(), BigFrac.make_ints(_min_margin_ratio_bps, BPS_DENOM))
	var min_cargo_frac: Array = BigFrac.make_ints(_min_cargo_ratio_bps, BPS_DENOM)
	var floor_loss_mult: Array = BigFrac.make_ints(85, 100)

	var best_score: Array = BigFrac.from_int(-1)
	var best_gid: String = ""
	var best_qty_raw: int = 0

	var orig_mkt = orig_city.market()
	var dest_mkt = dest_city.market()
	var orig_tracked: PackedStringArray = orig_city.tracked_goods()
	var dest_tracked: PackedStringArray = dest_city.tracked_goods()
	var cash_bf: Array = BigFrac.make_ints(cash_raw, money_scale)

	for gid in _allowed_goods:
		if not orig_tracked.has(gid) or not dest_tracked.has(gid):
			continue
		var od_pair: Array = _stock_days_bf(world, origin_id, gid, qty_scale)
		var orig_days_bf: Array = od_pair[0]
		var orig_qty_raw: int = int(od_pair[1])
		if BigFrac.cmp(orig_days_bf, _origin_min_reserve_days) <= 0:
			continue
		var dd_pair: Array = _stock_days_bf(world, dest_id, gid, qty_scale)
		var dest_days_bf: Array = dd_pair[0]

		var orig_ref_bf: Array = _ref_cons_bf(orig_mkt, gid)
		var reserve_bf: Array = BigFrac.mul(orig_ref_bf, _origin_min_reserve_days) if BigFrac.sign_of(orig_ref_bf) > 0 else BigFrac.zero()
		var avail_bf: Array = BigFrac.sub(BigFrac.make_ints(orig_qty_raw, qty_scale), reserve_bf)
		if BigFrac.sign_of(avail_bf) <= 0:
			continue

		var buy_px: Array = _mkt_price_bf(orig_mkt, gid)
		var sell_px: Array = _mkt_price_bf(dest_mkt, gid)
		if BigFrac.sign_of(buy_px) <= 0 or BigFrac.sign_of(sell_px) <= 0:
			continue

		var is_safety_short: bool = BigFrac.cmp(dest_days_bf, _dest_safety_stock_days) < 0
		var has_margin: bool = BigFrac.cmp(sell_px, BigFrac.mul(buy_px, min_margin_mult)) >= 0
		if not is_safety_short and not has_margin:
			continue
		if is_safety_short and BigFrac.cmp(sell_px, BigFrac.mul(buy_px, floor_loss_mult)) < 0:
			continue

		var unit_space: Array = BigFrac.from_variant(per_good_spaces.get(gid, def_space))
		if unit_space.is_empty() or BigFrac.sign_of(unit_space) <= 0:
			unit_space = BigFrac.one()
		var cap_units: int = BigFrac.floor_int(BigFrac.div(free_space_bf, unit_space))
		var avail_units: int = BigFrac.floor_int(avail_bf)
		var afford_units: int = BigFrac.floor_int(BigFrac.div(BigFrac.mul(cash_bf, BigFrac.make_ints(9, 10)), BigFrac.mul(buy_px, BigFrac.make_ints(103, 100))))
		var load_units: int = mini(cap_units, mini(avail_units, afford_units))
		if load_units <= 0:
			continue
		var load_space_bf: Array = BigFrac.mul(BigFrac.from_int(load_units), unit_space)
		if not is_safety_short and BigFrac.cmp(load_space_bf, BigFrac.mul(total_cap_bf, min_cargo_frac)) < 0:
			continue

		var urgency: Array = BigFrac.sub(_dest_safety_stock_days, dest_days_bf)
		if BigFrac.sign_of(urgency) < 0:
			urgency = BigFrac.zero()
		var margin_bf: Array = BigFrac.div(BigFrac.sub(sell_px, buy_px), buy_px)
		if BigFrac.sign_of(margin_bf) < 0:
			margin_bf = BigFrac.zero()
		var score: Array = BigFrac.add(BigFrac.mul(urgency, BigFrac.from_int(2)), margin_bf)
		if BigFrac.cmp(score, best_score) > 0:
			best_score = score
			best_gid = gid
			best_qty_raw = load_units * qty_scale

	if best_gid.is_empty() or best_qty_raw <= 0:
		return {}
	return {"good_id": best_gid, "qty_raw": best_qty_raw}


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

	var loaded_any: bool = false
	var pick: Dictionary = _pick_best_good(world, port_id, dest_id, fleet)
	if not pick.is_empty():
		var orig_city = world.get_city(port_id)
		var rcpt: Dictionary = Fleet.fleet_buy_from_market(
			fleet,
			orig_city.market(),
			day_index,
			tick_idx,
			String(pick["good_id"]),
			int(pick["qty_raw"]),
			cfg["per_good_cargo_spaces"],
			cfg["default_good_cargo_space"]
		)
		if not rcpt.is_empty():
			if rcpt.has("accounting_events"):
				events.append_array(rcpt["accounting_events"] as Array)
			var q_d: Dictionary = rcpt.get("quote", {}) as Dictionary
			var bought_raw: int = int(q_d.get("quantity_raw", rcpt.get("quantity_raw", 0)))
			if bought_raw > 0:
				loaded_any = true
				total_units_moved_raw += bought_raw

	if not loaded_any:
		var dest_needs: bool = false
		var dest_city = world.get_city(dest_id)
		if dest_city != null:
			var dest_tracked: PackedStringArray = dest_city.tracked_goods()
			for gid in _allowed_goods:
				if dest_tracked.has(gid):
					var dd_pair: Array = _stock_days_bf(world, dest_id, gid, qty_scale)
					if BigFrac.cmp(dd_pair[0], _dest_safety_stock_days) < 0:
						dest_needs = true
						break
		if not dest_needs:
			_next_action_tick[fleet.fleet_id] = tick_idx + _idle_wait_ticks
			return {"ok": true, "handled": true, "accounting_events": events}

	if not fleet.has_min_crew_to_depart:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_wait_ticks
		return {"ok": true, "handled": true, "accounting_events": events}

	var dep_r: Dictionary = world.depart_fleet_with_hooks(fleet.fleet_id, dest_id, tick_idx)
	if bool(dep_r.get("ok", false)):
		total_trips += 1
		_next_action_tick[fleet.fleet_id] = tick_idx + 1
	else:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_wait_ticks
	return {"ok": true, "handled": true, "accounting_events": events}
