extends RefCounted
## M4A auto_route 黃金檔重算（1:1 驗證 godot/core/shipping/auto_route.gd）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const GOODS_FILE: String = "goods.json"
const RULES_FILE: String = "economy_rules.json"
const DEFAULT_CONSUMPTION_PAIRS: Array = [
	["rice", [10, 1]], ["salt", [3, 1]], ["tea", [5, 2]], ["silk", [1, 3]], ["cannons", [0, 1]],
]
const SPECIALTY_GOODS: PackedStringArray = ["tea", "silk"]


static func _err() -> String:
	return Int128Math.take_error()


static func _load_json(file_name: String) -> Dictionary:
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(RepoPaths.data_path(file_name)))
	return r["value"]


static func _dec(text: Variant) -> PackedInt64Array:
	if text == null:
		return PackedInt64Array()
	return FixedPoint.parse_decimal(text)


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _if_pair(f: PackedInt64Array) -> Array:
	return [f[0], f[1]]


static func _build_price_model(qty_scale: int, fails: Array) -> Pricing:
	var rules: Dictionary = _load_json(RULES_FILE)["pricing"]
	var goods: Array = _load_json(GOODS_FILE)["goods"]
	var profiles: Dictionary = {}
	for good in goods:
		Int128Math.clear_error()
		var p: Dictionary = Pricing.profile_from_base_ratios(
			_dec(good["base_price"]),
			_dec(rules["default_floor_ratio_of_base"]),
			_dec(rules["default_ceiling_ratio_of_base"]),
			_dec(good["elasticity"]),
			_dec(rules["band0_width_days"]),
			_dec(rules["band1_width_days"]),
			_dec(rules["band2_base_width_days"]),
			_dec(rules["specialty_band2_multiplier"]),
			_dec(rules["band2_half_swing_ratio"]),
			_dec(rules["band1_swing_ratio"]),
			_dec(good["price_floor_override"]),
			_dec(good["price_ceiling_override"]))
		if p.is_empty() or _err() != "":
			fails.append("無法建立價格曲線參數：%s" % good["good_id"])
			continue
		profiles[good["good_id"]] = p
	return Pricing.new(profiles, qty_scale)


static func _default_cons_map() -> Dictionary:
	var out: Dictionary = {}
	for pair in DEFAULT_CONSUMPTION_PAIRS:
		var v: Array = pair[1]
		out[pair[0]] = IntFrac.make(v[0], v[1])
	return out


static func _default_spec_dict() -> Dictionary:
	var out: Dictionary = {}
	for gid in SPECIALTY_GOODS:
		out[gid] = true
	return out


static func _pair_map_to_intfrac(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in mp:
		var v: Array = mp[k]
		out[k] = IntFrac.make(v[0], v[1])
	return out


static func _ensure_acct(led: Ledger, acct_type: int, entity_id: String, init_raw: int) -> int:
	var idx: int = led.find_account(acct_type, entity_id)
	if idx >= 0:
		return idx
	return led.register_account(acct_type, entity_id, init_raw)


static func _make_city_market(
		city_id: String,
		led: Ledger,
		pm: Pricing,
		qty_scale: int,
		money_scale: int,
		stocks_whole: Dictionary,
		ref_override: Variant = null) -> Market:
	var city_idx: int = _ensure_acct(led, Ledger.AccountType.CITY, city_id, 100000 * money_scale)
	var tax_idx: int = _ensure_acct(led, Ledger.AccountType.CITY_TREASURY, "%s_treasury" % city_id, 10000 * money_scale)
	var gov_idx: int = _ensure_acct(led, Ledger.AccountType.GOV, "ming", 0)
	var wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, city_id, city_id, qty_scale, money_scale)
	for gid in stocks_whole:
		var w: int = stocks_whole[gid]
		if w > 0:
			wh.initialize_cold_start(gid, w * qty_scale, 100 * money_scale)
	return Market.create(
		city_id, led, city_idx, tax_idx, gov_idx, wh, pm,
		IntFrac.make(1, 20), _default_cons_map(), _default_spec_dict(),
		ref_override, IntFrac.one())


static func _make_chart() -> SeaChart:
	var res: Dictionary = SeaChart.create_from_spec(
		[
			["quanzhou", "port"],
			["naha", "port"],
			["nagasaki", "port"],
			["strait", "waypoint"],
		],
		[
			["quanzhou", "strait", "6", true, null],
			["strait", "naha", "6", true, null],
			["naha", "nagasaki", "24", true, null],
		]
	)
	return res["chart"]


static func _fleet_snap(fl: Fleet.FleetInstance) -> Dictionary:
	var slots: Dictionary = {}
	for gid in fl.cargo_hold.list_goods():
		var sl: PackedInt64Array = fl.cargo_hold.slot_of(gid)
		slots[gid] = [sl[0], sl[1], sl[2]]
	var hulls: Dictionary = {}
	for sh in fl.ships:
		hulls[sh["ship_id"]] = sh["current_hull_raw"]
	return {
		"arrived_tick": fl.arrived_tick,
		"repair_complete_tick": fl.repair_complete_tick,
		"min_hull_ratio": _if_pair(fl.min_hull_ratio),
		"ship_hull_raws": hulls,
		"cargo_slots": slots,
	}


static func _norm_tick_opt(t: int) -> Variant:
	return null if t == AutoRoute.NO_ARRIVED_TICK else t


static func _sail_to_arrival(fl: Fleet.FleetInstance, chart: SeaChart, origin: String, dest: String, depart_tick: int) -> int:
	var route: Dictionary = chart.shortest_route(origin, dest)["route"]
	var voy: Dictionary = SeaChart.voyage_start(route, depart_tick, fl.speed_cells_per_tick, 1)["state"]
	fl.start_voyage(voy)
	var t: int = depart_tick
	while true:
		t += 1
		if fl.advance_voyage_tick(t, 1):
			return t
	return t


static func _run_solvers(gs: Dictionary, money_scale: int, qty_scale: int, fails: Array) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	var pm: Pricing = _build_price_model(qty_scale, fails)
	var mkt_std: Market = _make_city_market("quanzhou", led, pm, qty_scale, money_scale, {"rice": 180, "salt": 30, "tea": 45, "cannons": 20})
	var ref_map: Dictionary = _pair_map_to_intfrac(gs["ref_override"])
	var mkt_ref: Market = _make_city_market("naha", led, pm, qty_scale, money_scale, {"rice": 200, "tea": 50}, ref_map)
	var mkts: Dictionary = {"quanzhou": mkt_std, "naha": mkt_ref}

	var buy_out: Array = []
	for c in gs["buy_cases"]:
		var co: Dictionary = c.duplicate(true)
		var lim: Array = BigFrac.from_text_pair(c["limit"])
		co["expected_raw"] = AutoRoute.max_buy_qty_within_price_limit(mkts[c["market"]], c["good_id"], lim, c["max_qty_raw"])
		buy_out.append(co)

	var sell_out: Array = []
	for c in gs["sell_cases"]:
		var co: Dictionary = c.duplicate(true)
		var lim: Array = BigFrac.from_text_pair(c["limit"])
		co["expected_raw"] = AutoRoute.max_sell_qty_within_price_limit(mkts[c["market"]], c["good_id"], lim, c["max_qty_raw"])
		sell_out.append(co)

	# 非五段自訂定價備援二分搜尋：stock -> max(10, 500 - 3 * whole_units)
	var custom_wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "nagasaki", "nagasaki", qty_scale, money_scale)
	custom_wh.initialize_cold_start("rice", 80 * qty_scale, 100 * money_scale)
	var ng_idx: int = _ensure_acct(led, Ledger.AccountType.CITY, "nagasaki", 10000 * money_scale)
	var gov_idx: int = _ensure_acct(led, Ledger.AccountType.GOV, "ming", 0)
	var custom_mkt: Market = Market.create("nagasaki", led, ng_idx, ng_idx, gov_idx, custom_wh, pm, IntFrac.zero(), _default_cons_map(), {}, null, IntFrac.one())
	var custom_price_cb: Callable = func(_gid: String, stock_raw: int, _daily: PackedInt64Array, _spec: bool) -> Array:
		var whole_units: int = stock_raw / qty_scale
		return BigFrac.from_int(maxi(10, 500 - 3 * whole_units))

	var cbuy_out: Array = []
	for c in gs["custom_fallback_buy"]:
		var co: Dictionary = c.duplicate(true)
		var lim: Array = BigFrac.from_text_pair(c["limit"])
		co["expected_raw"] = AutoRoute.max_buy_qty_within_price_limit(custom_mkt, "rice", lim, c["max_qty_raw"], custom_price_cb)
		cbuy_out.append(co)

	var csell_out: Array = []
	for c in gs["custom_fallback_sell"]:
		var co: Dictionary = c.duplicate(true)
		var lim: Array = BigFrac.from_text_pair(c["limit"])
		co["expected_raw"] = AutoRoute.max_sell_qty_within_price_limit(custom_mkt, "rice", lim, c["max_qty_raw"], custom_price_cb)
		csell_out.append(co)

	var aff_out: Array = []
	for c in gs["afford_cases"]:
		var co: Dictionary = c.duplicate(true)
		co["expected_raw"] = AutoRoute.max_affordable_buy_qty(mkt_std, c["good_id"], c["max_qty_raw"], c["available_balance_raw"])
		aff_out.append(co)

	Int128Math.clear_error()
	AutoRoute.max_buy_qty_within_price_limit(mkt_std, "rice", [-1, 1], 1 * qty_scale)
	var err_buy: String = _err()
	Int128Math.clear_error()
	AutoRoute.max_sell_qty_within_price_limit(mkt_std, "rice", [-1, 1], 1 * qty_scale)
	var err_sell: String = _err()

	return {
		"ref_override": gs["ref_override"].duplicate(true),
		"buy_cases": buy_out,
		"sell_cases": sell_out,
		"custom_fallback_buy": cbuy_out,
		"custom_fallback_sell": csell_out,
		"afford_cases": aff_out,
		"negative_price_errors": {"buy": err_buy, "sell": err_sell},
	}


static func _run_route_validation(chart: SeaChart) -> Dictionary:
	var out: Dictionary = {}
	var s_qz: Dictionary = AutoRoute.make_stop("quanzhou")
	var s_nh: Dictionary = AutoRoute.make_stop("naha")

	Int128Math.clear_error()
	AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "")
	out["action_empty_good"] = _err()

	Int128Math.clear_error()
	AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "rice", 0)
	out["action_zero_qty"] = _err()

	Int128Math.clear_error()
	AutoRoute.make_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "rice", null, [100, 1])
	out["action_wh_with_price_limit"] = _err()

	Int128Math.clear_error()
	AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "rice", null, [-1, 1])
	out["action_neg_price_limit"] = _err()

	Int128Math.clear_error()
	AutoRoute.make_stop("")
	out["stop_empty_port"] = _err()

	Int128Math.clear_error()
	AutoRoute.create_route([s_qz], chart)
	out["route_too_short"] = _err()

	Int128Math.clear_error()
	AutoRoute.create_route([s_qz, AutoRoute.make_stop("strait")], chart)
	out["route_chokepoint_not_port"] = _err()

	Int128Math.clear_error()
	AutoRoute.create_route([s_qz, s_nh, s_nh], chart)
	out["route_adjacent_duplicate"] = _err()

	Int128Math.clear_error()
	AutoRoute.create_route([s_qz, s_nh, s_qz], chart)
	out["route_wrap_duplicate"] = _err()

	Int128Math.clear_error()
	AutoRoute.create_route([s_qz, s_nh], chart, 2)
	out["route_bad_start_idx"] = _err()

	Int128Math.clear_error()
	AutoRoute.create_route([s_qz, s_nh], chart, 0, true, true, [0, 1])
	out["route_bad_thresh_zero"] = _err()

	Int128Math.clear_error()
	AutoRoute.create_route([s_qz, s_nh], chart, 0, true, true, [4, 5], [3, 5])
	out["route_thresh_gt_target"] = _err()
	return out


static func _run_execution_no_l4b(ge: Dictionary, chart: SeaChart, spec: Dictionary, money_scale: int, qty_scale: int, hull_scale: int, min_stay: int, fails: Array) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	var pm: Pricing = _build_price_model(qty_scale, fails)
	var p1_ref: Array = ["player", "p1"]
	var t1_ref: Array = ["trader", "t1"]
	var p1_idx: int = led.register_account(Ledger.AccountType.PLAYER, "p1", 12000 * money_scale)
	var t1_idx: int = led.register_account(Ledger.AccountType.TRADER, "t1", 12000 * money_scale)

	var mkt_qz: Market = _make_city_market("quanzhou", led, pm, qty_scale, money_scale, {"rice": 160, "salt": 60, "tea": 40})
	var mkt_nh: Market = _make_city_market("naha", led, pm, qty_scale, money_scale, {"rice": 5, "salt": 120, "tea": 80})
	var wh_p1_qz: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "quanzhou", "p1", qty_scale, money_scale)
	wh_p1_qz.initialize_cold_start("tea", 12 * qty_scale, 400 * money_scale)

	var per_spaces: Dictionary = _pair_map_to_intfrac(ge["per_good_spaces"])
	var def_arr: Array = ge["default_space"]
	var def_sp: PackedInt64Array = IntFrac.make(def_arr[0], def_arr[1])

	var stop0: Dictionary = AutoRoute.make_stop("quanzhou", [
		AutoRoute.make_action(AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "salt"),
		AutoRoute.make_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "tea", 8 * qty_scale),
		AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "rice", 40 * qty_scale, [200, 1]),
	])
	var stop1: Dictionary = AutoRoute.make_stop("naha", [
		AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "rice", null, [180, 1]),
		AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "tea"),
		AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "salt", 25 * qty_scale),
	])
	var route: AutoRoute.RouteController = AutoRoute.create_route([stop0, stop1], chart)

	var sh_p: Dictionary = Fleet.make_ship("sh_ar_p1", spec, null, hull_scale)["ship"]
	var fl_p: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_ar_p1", p1_idx, p1_ref, [sh_p], "quanzhou", qty_scale, money_scale, 0)
	var sh_t: Dictionary = Fleet.make_ship("sh_ar_t1", spec, null, hull_scale)["ship"]
	var fl_t: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_ar_t1", t1_idx, t1_ref, [sh_t], "quanzhou", qty_scale, money_scale, 0)

	Int128Math.clear_error()
	AutoRoute.execute_player_auto_route_at_port(fl_t, route, mkt_qz, wh_p1_qz, led, 1, 1, min_stay, per_spaces, def_sp)
	var err_non_player: String = _err()

	Int128Math.clear_error()
	AutoRoute.execute_player_auto_route_at_port(fl_p, route, mkt_nh, wh_p1_qz, led, 1, 1, min_stay, per_spaces, def_sp)
	var err_wrong_mkt: String = _err()

	route.pause()
	var rp: Dictionary = AutoRoute.execute_player_auto_route_at_port(fl_p, route, mkt_qz, wh_p1_qz, led, 1, 1, min_stay, per_spaces, def_sp)
	var paused_empty: bool = rp["records"].is_empty() and rp["next_port_id"] == null and rp["accounting_events"].is_empty()
	route.resume()

	var steps_out: Array = []
	var run_step: Callable = func(lbl: String, mkt: Market, wh: Variant, rnd: int, tick: int) -> void:
		var res: Dictionary = AutoRoute.execute_player_auto_route_at_port(
			fl_p, route, mkt, wh, led, rnd, tick, min_stay, per_spaces, def_sp)
		steps_out.append({
			"label": lbl,
			"records": res["records"],
			"next_port_id": res["next_port_id"],
			"stop_index_after": route.current_stop_index(),
			"accounting_events": res["accounting_events"],
			"fleet": _fleet_snap(fl_p),
			"player_balance_raw": led.balance_of(p1_idx),
		})

	run_step.call("qz_tick2_exec", mkt_qz, wh_p1_qz, 1, 2)
	run_step.call("qz_tick5_no_dup", mkt_qz, wh_p1_qz, 1, 5)
	run_step.call("qz_tick8_depart", mkt_qz, wh_p1_qz, 1, 8)

	var nh_arr: int = _sail_to_arrival(fl_p, chart, "quanzhou", "naha", 8)
	run_step.call("nh_exec_and_depart", mkt_nh, null, 2, nh_arr + min_stay)

	var qz2_dep: int = nh_arr + min_stay
	var qz2_arr: int = _sail_to_arrival(fl_p, chart, "naha", "quanzhou", qz2_dep)
	run_step.call("qz_return_unload_wh", mkt_qz, wh_p1_qz, 3, qz2_arr + min_stay)

	return {
		"ship_spec": ge["ship_spec"].duplicate(true),
		"per_good_spaces": ge["per_good_spaces"].duplicate(true),
		"default_space": ge["default_space"].duplicate(true),
		"nh_arrived_tick": nh_arr,
		"qz2_depart_tick": qz2_dep,
		"qz2_arrived_tick": qz2_arr,
		"pre_checks": {
			"err_non_player": err_non_player,
			"err_wrong_mkt": err_wrong_mkt,
			"paused_empty": paused_empty,
		},
		"steps": steps_out,
		"wh_p1_qz_after": {
			"salt": [wh_p1_qz.quantity_of("salt"), wh_p1_qz.total_cost_of("salt"), wh_p1_qz.accounting_cost_raw_of("salt")],
			"tea": [wh_p1_qz.quantity_of("tea"), wh_p1_qz.total_cost_of("tea"), wh_p1_qz.accounting_cost_raw_of("tea")],
		},
	}


static func _run_unified_sell(gu: Dictionary, chart: SeaChart, spec: Dictionary, money_scale: int, qty_scale: int, hull_scale: int, min_stay: int, fails: Array) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	var pm: Pricing = _build_price_model(qty_scale, fails)
	var p1_ref: Array = ["player", "p1"]
	var p1_idx: int = led.register_account(Ledger.AccountType.PLAYER, "p1", 10000 * money_scale)
	var mkt: Market = _make_city_market("quanzhou", led, pm, qty_scale, money_scale, {"rice": 0, "salt": 30})
	var book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var city_lord: Array = ["city_lord", "quanzhou_lord"]
	_ensure_acct(led, Ledger.AccountType.CITY_LORD, "quanzhou_lord", 50000 * money_scale)
	var o_urgent: Dictionary = book.create_order(
		city_lord, BuyOrders.PURPOSE_CONSTRUCTION, "h_u", "rice", 20 * qty_scale, [260, 1], 0, 1, null, null, null, "housing")

	var sh: Dictionary = Fleet.make_ship("sh_su", spec, null, hull_scale)["ship"]
	var fl: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_su", p1_idx, p1_ref, [sh], "quanzhou", qty_scale, money_scale, 0)
	fl.cargo_hold.deposit_with_total_cost("rice", 35 * qty_scale, 3500 * money_scale, 0, null, 3300 * money_scale)

	var route: AutoRoute.RouteController = AutoRoute.create_route([
		AutoRoute.make_stop("quanzhou", [AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "rice", 35 * qty_scale, [200, 1])]),
		AutoRoute.make_stop("naha"),
	], chart)

	var sell_unified_cb: Callable = func(target_fl: Fleet.FleetInstance, gid: String, qty_raw: int, price_limit: Variant) -> Dictionary:
		var sold_raw: int = 0
		var net_raw: int = 0
		var rem_raw: int = qty_raw
		var evs: Array = []
		if rem_raw > 0 and not book.is_empty():
			var min_lim: Array = BigFrac.zero() if price_limit == null else (price_limit as Array)
			var orders: Array = book.active_orders_for_good(gid, mkt, target_fl.owner_account_ref)
			for cand in orders:
				if rem_raw <= 0:
					break
				var eff_p: Array = BuyOrders.effective_buy_order_unit_price(cand, mkt)
				if BigFrac.cmp(eff_p, min_lim) < 0:
					continue
				var chunk: int = mini(rem_raw, (cand as Dictionary)["remaining_qty_raw"])
				var rcpt: Dictionary = book.execute_fleet_delivery_to_order(
					(cand as Dictionary)["order_id"], target_fl, mkt, 1, chunk, null, func(_t, _g, _q): pass)
				sold_raw += chunk
				net_raw += (rcpt["quote"] as Dictionary)["seller_net_cash_delta_raw"]
				evs.append_array(rcpt["accounting_events"])
				rem_raw -= chunk
		if rem_raw > 0:
			var mkt_qty: int = rem_raw
			if price_limit != null:
				mkt_qty = AutoRoute.max_sell_qty_within_price_limit(mkt, gid, price_limit, mkt_qty)
			if mkt_qty > 0:
				var rcpt_m: Dictionary = Fleet.fleet_sell_to_market(target_fl, mkt, 1, gid, mkt_qty)
				sold_raw += mkt_qty
				net_raw += (rcpt_m["quote"] as Dictionary)["net_cash_delta_raw"]
				evs.append_array(rcpt_m["accounting_events"])
		return {"executed_qty_raw": sold_raw, "net_cash_delta_raw": net_raw, "accounting_events": evs}

	var res: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		fl, route, mkt, null, led, 1, 10, min_stay, {}, [1, 1], sell_unified_cb)
	return {
		"order_max_price": _bf_pair(o_urgent["max_unit_price"]),
		"records": res["records"],
		"next_port_id": res["next_port_id"],
		"accounting_events": res["accounting_events"],
		"fleet_after": _fleet_snap(fl),
		"player_balance_after": led.balance_of(p1_idx),
		"city_rice_stock_after": mkt.max_buyable_quantity("rice"),
	}


static func _run_l4b_repair(gl: Dictionary, chart: SeaChart, spec: Dictionary, money_scale: int, qty_scale: int, hull_scale: int, min_stay: int, fails: Array) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	var pm: Pricing = _build_price_model(qty_scale, fails)
	var p1_ref: Array = ["player", "p1"]
	var p1_idx: int = led.register_account(Ledger.AccountType.PLAYER, "p1", 20000 * money_scale)
	led.register_account(Ledger.AccountType.DOCKYARD, "quanzhou_dockyard", 0)
	led.register_account(Ledger.AccountType.DOCKYARD, "naha_dockyard", 0)
	led.register_account(Ledger.AccountType.CITY, "naha", 100000 * money_scale)
	var mkt_a: Market = _make_city_market("quanzhou", led, pm, qty_scale, money_scale, {"rice": 120, "salt": 80})

	var hull_cfg: Dictionary = HullRepair.make_config(gl["hull_config"])["config"]
	var shipyards: Dictionary = {}
	for pid in gl["shipyards"]:
		var sy_raw: Dictionary = (gl["shipyards"][pid] as Dictionary).duplicate(true)
		sy_raw["owner_account"] = _ensure_acct(led, Ledger.ACCOUNT_TYPE_VALUES.find(sy_raw["owner_account"][0]), sy_raw["owner_account"][1], 0)
		sy_raw["city_account"] = _ensure_acct(led, Ledger.ACCOUNT_TYPE_VALUES.find(sy_raw["city_account"][0]), sy_raw["city_account"][1], 0)
		sy_raw["gov_account"] = _ensure_acct(led, Ledger.ACCOUNT_TYPE_VALUES.find(sy_raw["gov_account"][0]), sy_raw["gov_account"][1], 0)
		shipyards[pid] = HullRepair.make_shipyard(sy_raw, led)["shipyard"]
	var hrm: HullRepairManager = HullRepairManager.create(hull_cfg, shipyards, gl["ticks_per_day"], money_scale)["manager"]

	# 情境 A
	var sh_a: Dictionary = Fleet.make_ship("sh_l4b_a", spec, null, hull_scale, gl["sh_a_init_hull_raw"])["ship"]
	var fl_a: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_l4b_a", p1_idx, p1_ref, [sh_a], "quanzhou", qty_scale, money_scale, 0)
	fl_a.cargo_hold.deposit_with_total_cost("salt", 10 * qty_scale, 1500 * money_scale, 0)
	var route_a: AutoRoute.RouteController = AutoRoute.create_route([
		AutoRoute.make_stop("quanzhou", [
			AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "salt"),
			AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "rice", 20 * qty_scale),
		]),
		AutoRoute.make_stop("naha"),
	], chart, 0, true, true, [6, 10], [9, 10])

	var ra1: Dictionary = AutoRoute.execute_player_auto_route_at_port(fl_a, route_a, mkt_a, null, led, 1, 2, min_stay, {}, [1, 1], Callable(), hrm)
	var s_a1: Dictionary = {
		"records": ra1["records"],
		"next_port_id": ra1["next_port_id"],
		"accounting_events": ra1["accounting_events"],
		"fleet": _fleet_snap(fl_a),
		"sell_arrived_tick": _norm_tick_opt(route_a.last_sell_executed_arrived_tick()),
		"buy_arrived_tick": _norm_tick_opt(route_a.last_buy_executed_arrived_tick()),
		"p1_balance_raw": led.balance_of(p1_idx),
	}

	var after_rep_tick: int = maxi(fl_a.repair_complete_tick, min_stay)
	var ra2: Dictionary = AutoRoute.execute_player_auto_route_at_port(fl_a, route_a, mkt_a, null, led, 2, after_rep_tick, min_stay, {}, [1, 1], Callable(), hrm)
	var s_a2: Dictionary = {
		"records": ra2["records"],
		"next_port_id": ra2["next_port_id"],
		"accounting_events": ra2["accounting_events"],
		"fleet": _fleet_snap(fl_a),
		"stop_index_after": route_a.current_stop_index(),
		"sell_arrived_tick": _norm_tick_opt(route_a.last_sell_executed_arrived_tick()),
		"buy_arrived_tick": _norm_tick_opt(route_a.last_buy_executed_arrived_tick()),
		"p1_balance_raw": led.balance_of(p1_idx),
	}

	# 情境 B：黃燈非目標站不修直走、紅線強制進塢完修再赴目標站
	var sh_y: Dictionary = Fleet.make_ship("sh_l4b_y", spec, null, hull_scale, gl["sh_y_init_hull_raw"])["ship"]
	var fl_y: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_l4b_y", p1_idx, p1_ref, [sh_y], "quanzhou", qty_scale, money_scale, 0)
	var route_b: AutoRoute.RouteController = AutoRoute.create_route([
		AutoRoute.make_stop("quanzhou"),
		AutoRoute.make_stop("naha"),
	], chart, 1, true, false)
	var rby: Dictionary = AutoRoute.execute_player_auto_route_at_port(fl_y, route_b, mkt_a, null, led, 2, 10, min_stay, {}, [1, 1], Callable(), hrm)

	var sh_r: Dictionary = Fleet.make_ship("sh_l4b_r", spec, null, hull_scale, gl["sh_r_init_hull_raw"])["ship"]
	var fl_r: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_l4b_r", p1_idx, p1_ref, [sh_r], "quanzhou", qty_scale, money_scale, 0)
	var rbr1: Dictionary = AutoRoute.execute_player_auto_route_at_port(fl_r, route_b, mkt_a, null, led, 3, 2, min_stay, {}, [1, 1], Callable(), hrm)
	var after_red_tick: int = maxi(fl_r.repair_complete_tick, min_stay)
	var rbr2: Dictionary = AutoRoute.execute_player_auto_route_at_port(fl_r, route_b, mkt_a, null, led, 4, after_red_tick, min_stay, {}, [1, 1], Callable(), hrm)

	return {
		"hull_config": gl["hull_config"].duplicate(true),
		"shipyards": gl["shipyards"].duplicate(true),
		"ticks_per_day": gl["ticks_per_day"],
		"sh_a_init_hull_raw": gl["sh_a_init_hull_raw"],
		"sh_y_init_hull_raw": gl["sh_y_init_hull_raw"],
		"sh_r_init_hull_raw": gl["sh_r_init_hull_raw"],
		"after_rep_tick": after_rep_tick,
		"after_red_tick": after_red_tick,
		"scenario_a_step1_sell_then_repair": s_a1,
		"scenario_a_step2_after_repair_buy_depart": s_a2,
		"scenario_b_yellow_non_target_depart": {
			"records": rby["records"],
			"next_port_id": rby["next_port_id"],
			"accounting_events": rby["accounting_events"],
			"stop_index_after": route_b.current_stop_index(),
		},
		"scenario_b_red_step1_mandatory_repair": {
			"records": rbr1["records"],
			"next_port_id": rbr1["next_port_id"],
			"accounting_events": rbr1["accounting_events"],
			"fleet": _fleet_snap(fl_r),
		},
		"scenario_b_red_step2_depart_to_target": {
			"records": rbr2["records"],
			"next_port_id": rbr2["next_port_id"],
			"accounting_events": rbr2["accounting_events"],
			"stop_index_after": route_b.current_stop_index(),
		},
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var money_scale: int = g["money_scale"]
	var qty_scale: int = g["qty_scale"]
	var hull_scale: int = g["hull_scale"]
	var min_stay: int = g["port_min_stay_ticks"]
	var chart: SeaChart = _make_chart()
	var spec: Dictionary = Fleet.make_ship_type(g["ship_spec"])["ship_type"]
	return {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"money_scale": money_scale,
		"qty_scale": qty_scale,
		"hull_scale": hull_scale,
		"port_min_stay_ticks": min_stay,
		"ship_spec": g["ship_spec"].duplicate(true),
		"solvers": _run_solvers(g["solvers"], money_scale, qty_scale, fails),
		"route_validation": _run_route_validation(chart),
		"execution_no_l4b": _run_execution_no_l4b(g["execution_no_l4b"], chart, spec, money_scale, qty_scale, hull_scale, min_stay, fails),
		"unified_sell": _run_unified_sell(g["unified_sell"], chart, spec, money_scale, qty_scale, hull_scale, min_stay, fails),
		"l4b_repair": _run_l4b_repair(g["l4b_repair"], chart, spec, money_scale, qty_scale, hull_scale, min_stay, fails),
	}
