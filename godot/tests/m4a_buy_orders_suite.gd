extends RefCounted
## M4A buy_orders 黃金檔重算（1:1 驗證 godot/core/economy/buy_orders.gd）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Market = preload("res://core/economy/market.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const GOODS_FILE: String = "goods.json"
const RULES_FILE: String = "economy_rules.json"
const HULL_SCALE: int = 100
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


static func _acct_idx(led: Ledger, acct_ref: Array) -> int:
	return led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(acct_ref[0]), acct_ref[1])


static func _setup_market(
		city_id: String,
		money_scale: int,
		qty_scale: int,
		tax_rate: PackedInt64Array,
		city_share: PackedInt64Array,
		use_treasury: bool,
		rice_w: int,
		salt_w: int,
		tea_w: int,
		fails: Array) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	var city_ref: Array = ["city", city_id]
	var tax_ref: Array = ["city_treasury", "%s_treasury" % city_id] if use_treasury else city_ref
	var gov_ref: Array = ["gov", "ming"]
	var lord_ref: Array = ["city_lord", "%s_lord" % city_id]
	var dock_ref: Array = ["dockyard", "%s_dockyard" % city_id]
	var p1_ref: Array = ["player", "p1"]
	var p2_ref: Array = ["player", "p2"]
	var t1_ref: Array = ["trader", "t1"]

	var init_list: Array = [
		[city_ref, 50000],
		[gov_ref, 0],
		[lord_ref, 50000],
		[dock_ref, 50000],
		[p1_ref, 20000],
		[p2_ref, 500],
		[t1_ref, 20000],
	]
	if use_treasury:
		init_list.append([tax_ref, 10000])
	var accts: Dictionary = {}
	for item in init_list:
		var r: Array = item[0]
		var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(r[0])
		accts["%s:%s" % [r[0], r[1]]] = led.register_account(t_int, r[1], int(item[1]) * money_scale)

	var wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, city_id, city_id, qty_scale, money_scale)
	if rice_w > 0:
		wh.initialize_cold_start("rice", rice_w * qty_scale, 100 * money_scale)
	if salt_w > 0:
		wh.initialize_cold_start("salt", salt_w * qty_scale, 250 * money_scale)
	if tea_w > 0:
		wh.initialize_cold_start("tea", tea_w * qty_scale, 600 * money_scale)

	var pm: Pricing = _build_price_model(qty_scale, fails)
	var city_idx: int = _acct_idx(led, city_ref)
	var tax_idx: int = _acct_idx(led, tax_ref)
	var gov_idx: int = _acct_idx(led, gov_ref)
	var mkt: Market = Market.create(
		city_id, led, city_idx, tax_idx, gov_idx, wh, pm,
		tax_rate, _default_cons_map(), _default_spec_dict(), null, city_share)
	return {"ledger": led, "wh": wh, "market": mkt, "pm": pm}


static func _order_json(o: Dictionary) -> Dictionary:
	return {
		"order_id": o["order_id"],
		"city_id": o["city_id"],
		"owner_account": [o["owner_account"][0], o["owner_account"][1]],
		"purpose": o["purpose"],
		"target_id": o["target_id"],
		"good_id": o["good_id"],
		"remaining_qty_raw": o["remaining_qty_raw"],
		"max_unit_price": _bf_pair(o["max_unit_price"]),
		"priority_rank": o["priority_rank"],
		"created_day": o["created_day"],
		"destination_warehouse_id": (
			null if o["destination_warehouse_id"] == null
			else {
				"owner_type": Warehouse.OWNER_TYPE_VALUES[o["destination_warehouse_id"]["owner_type"]],
				"city_id": o["destination_warehouse_id"]["city_id"],
				"owner_id": o["destination_warehouse_id"]["owner_id"],
			}
		),
		"market_premium_multiplier": (
			null if o["market_premium_multiplier"] == null
			else _bf_pair(o["market_premium_multiplier"])
		),
		"construction_kind": o["construction_kind"],
	}


static func _receipt_json(r: Dictionary) -> Dictionary:
	var q: Dictionary = r["quote"]
	return {
		"round_index": r["round_index"],
		"fleet_id": r["fleet_id"],
		"seller_account": [r["seller_account"][0], r["seller_account"][1]],
		"order_closed": r["order_closed"],
		"quote": {
			"order_id": q["order_id"],
			"city_id": q["city_id"],
			"owner_account": [q["owner_account"][0], q["owner_account"][1]],
			"purpose": q["purpose"],
			"target_id": q["target_id"],
			"good_id": q["good_id"],
			"qty_raw": q["qty_raw"],
			"effective_unit_price": _bf_pair(q["effective_unit_price"]),
			"gross_amount_raw": q["gross_amount_raw"],
			"tax_amount_raw": q["tax_amount_raw"],
			"city_tax_raw": q["city_tax_raw"],
			"gov_tax_raw": q["gov_tax_raw"],
			"seller_net_cash_delta_raw": q["seller_net_cash_delta_raw"],
		},
	}


static func _display_json(d: Dictionary) -> Dictionary:
	return {
		"city_id": d["city_id"],
		"good_id": d["good_id"],
		"normal_market_price": _bf_pair(d["normal_market_price"]),
		"urgent_remaining_qty_raw": d["urgent_remaining_qty_raw"],
		"urgent_top_unit_price": (
			null if d["urgent_top_unit_price"] == null
			else _bf_pair(d["urgent_top_unit_price"])
		),
	}


static func _make_chart() -> SeaChart:
	var res: Dictionary = SeaChart.create_from_spec(
		[["quanzhou", "port"], ["naha", "port"]],
		[["quanzhou", "naha", "24", true, null]]
	)
	return res["chart"]


static func _run_validation_errors(spec: Dictionary, money_scale: int, qty_scale: int, fails: Array) -> Dictionary:
	var out: Dictionary = {}
	var q1: int = 1 * qty_scale
	var city_ref: Array = ["city", "quanzhou"]
	var player_ref: Array = ["player", "p1"]
	var trader_ref: Array = ["trader", "t1"]
	var dest_wh: Dictionary = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "quanzhou", "p1")
	var other_wh: Dictionary = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "naha", "p1")

	Int128Math.clear_error()
	BuyOrders.make_order("", "quanzhou", city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", q1, [100, 1], 0, 0)
	out["make_empty_order_id"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", ["lighterage", "lg1"], BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", q1, [100, 1], 0, 0)
	out["make_bad_owner_lighterage"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", q1, [100, 1], 0, 0, null, null, "palace")
	out["make_bad_construction_kind"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", 0, [100, 1], 0, 0)
	out["make_zero_qty"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", q1, [0, 1], 0, 0)
	out["make_nonpositive_price"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", q1, [100, 1], 0, 0, null, [0, 1])
	out["make_nonpositive_dyn_mult"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", q1, [100, 1], 0, 0, dest_wh)
	out["make_construction_with_wh"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", city_ref, BuyOrders.PURPOSE_PLAYER_ORDER, "po_1", "rice", q1, [100, 1], 0, 0, null)
	out["make_player_order_no_wh"] = _err()

	Int128Math.clear_error()
	BuyOrders.make_order("o1", "quanzhou", city_ref, BuyOrders.PURPOSE_PLAYER_ORDER, "po_1", "rice", q1, [100, 1], 0, 0, other_wh)
	out["make_player_order_wrong_city_wh"] = _err()

	var book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var o_city: Dictionary = book.create_order(
		city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "proj_1", "rice", 10 * qty_scale, [150, 1], 0, 1, null, null, null, "housing")
	Int128Math.clear_error()
	book.add_order(o_city)
	out["duplicate_order_id"] = _err()

	var o_other: Dictionary = BuyOrders.make_order(
		"o_naha", "naha", ["city", "naha"], BuyOrders.PURPOSE_CONSTRUCTION, "proj_naha", "rice", q1, [150, 1], 0, 1)
	Int128Math.clear_error()
	book.add_order(o_other)
	out["wrong_city_add"] = _err()

	Int128Math.clear_error()
	book.get_order("no_such")
	out["missing_get_order"] = _err()

	Int128Math.clear_error()
	book.reduce_order(o_city["order_id"], -1)
	out["reduce_negative"] = _err()

	Int128Math.clear_error()
	book.reduce_order(o_city["order_id"], 11 * qty_scale)
	out["reduce_exceeds"] = _err()

	var w_qz: Dictionary = _setup_market("quanzhou", money_scale, qty_scale, IntFrac.make(1, 20), IntFrac.make(1, 2), false, 500, 300, 100, fails)
	var w_nh: Dictionary = _setup_market("naha", money_scale, qty_scale, IntFrac.make(1, 20), IntFrac.make(1, 2), false, 500, 300, 100, fails)
	var market: Market = w_qz["market"]
	var mkt_naha: Market = w_nh["market"]
	var chart: SeaChart = _make_chart()

	var sh_p1: Dictionary = Fleet.make_ship("sh_p1", spec, null, HULL_SCALE)["ship"]
	var fl_p1: Fleet.FleetInstance = Fleet.FleetInstance.new(
		"fl_p1", _acct_idx(w_qz["ledger"], player_ref), player_ref, [sh_p1], "quanzhou", qty_scale, money_scale)
	fl_p1.cargo_hold.deposit_with_total_cost("rice", 20 * qty_scale, 2000 * money_scale, 0)

	var o_player: Dictionary = book.create_order(
		player_ref, BuyOrders.PURPOSE_PLAYER_ORDER, "po_1", "rice", 5 * qty_scale, [140, 1], 2, 1, dest_wh)
	var o_ship: Dictionary = book.create_order(
		["dockyard", "quanzhou_dockyard"], BuyOrders.PURPOSE_SHIPBUILDING, "sb_1", "rice", 5 * qty_scale, [140, 1], 2, 1)

	Int128Math.clear_error()
	BuyOrders.effective_buy_order_unit_price(o_city, mkt_naha)
	out["effective_price_wrong_city"] = _err()

	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_city["order_id"], fl_p1, mkt_naha, 1, q1, null, func(_t, _g, _q): pass)
	out["execute_market_wrong_city"] = _err()

	var tmp_wh_map: Dictionary = {}
	tmp_wh_map[WarehouseRegistry.key_of(Warehouse.OwnerType.PLAYER, "quanzhou", "p1")] = Warehouse.new(
		Warehouse.OwnerType.PLAYER, "quanzhou", "p1", qty_scale, money_scale)
	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_player["order_id"], fl_p1, market, 1, q1, tmp_wh_map)
	out["execute_self_delivery"] = _err()

	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_city["order_id"], fl_p1, market, 1, q1)
	out["execute_missing_construction_cb"] = _err()

	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_ship["order_id"], fl_p1, market, 1, q1)
	out["execute_missing_shipbuilding_cb"] = _err()

	var sh_t1: Dictionary = Fleet.make_ship("sh_t1", spec, null, HULL_SCALE)["ship"]
	var fl_t1: Fleet.FleetInstance = Fleet.FleetInstance.new(
		"fl_t1", _acct_idx(w_qz["ledger"], trader_ref), trader_ref, [sh_t1], "quanzhou", qty_scale, money_scale)
	fl_t1.cargo_hold.deposit_with_total_cost("rice", 3 * qty_scale, 300 * money_scale, 0)

	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_player["order_id"], fl_t1, market, 1, q1)
	out["execute_missing_dest_warehouse"] = _err()

	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_city["order_id"], fl_t1, market, 1, 5 * qty_scale, null, func(_t, _g, _q): pass)
	out["execute_insufficient_hold_stock"] = _err()

	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_city["order_id"], fl_p1, market, 1, 11 * qty_scale, null, func(_t, _g, _q): pass)
	out["execute_exceeds_remaining"] = _err()

	var sh_nh: Dictionary = Fleet.make_ship("sh_nh", spec, null, HULL_SCALE)["ship"]
	var fl_nh: Fleet.FleetInstance = Fleet.FleetInstance.new(
		"fl_nh", _acct_idx(w_qz["ledger"], trader_ref), trader_ref, [sh_nh], "naha", qty_scale, money_scale)
	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_city["order_id"], fl_nh, market, 1, q1, null, func(_t, _g, _q): pass)
	out["execute_wrong_port_fleet"] = _err()

	var route: Dictionary = chart.shortest_route("quanzhou", "naha")["route"]
	var voy: Dictionary = SeaChart.voyage_start(route, 1, fl_p1.speed_cells_per_tick, 1)["state"]
	fl_p1.start_voyage(voy)
	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_city["order_id"], fl_p1, market, 1, q1, null, func(_t, _g, _q): pass)
	out["execute_sailing_fleet"] = _err()
	return out


static func _run_version_and_caches(qty_scale: int) -> Array:
	var book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var city_ref: Array = ["city", "quanzhou"]
	var out: Array = []

	var snap: Callable = func(step_name: String, ord_val: Variant) -> void:
		var aset: Array = book.active_good_ids().keys()
		aset.sort()
		out.append({
			"step": step_name,
			"version": book.version(),
			"is_empty": book.is_empty(),
			"sorted_active_good_ids": Array(book.sorted_active_good_ids()),
			"active_good_ids_sorted": aset,
			"has_rice": book.has_orders_for_good("rice"),
			"has_salt": book.has_orders_for_good("salt"),
			"order": null if ord_val == null else _order_json(ord_val as Dictionary),
		})

	snap.call("init", null)
	var o1: Dictionary = book.create_order(
		city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "p1", "salt", 5 * qty_scale, [280, 1], 1, 2, null, null, null, "workshop")
	snap.call("create_auto_1", o1)

	var o2: Dictionary = book.create_order(
		city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "p2", "rice", 4 * qty_scale, [130, 1], 0, 2, null, "pbo_quanzhou_000002", null, "housing")
	snap.call("create_manual_colliding", o2)

	var o3: Dictionary = book.create_order(
		city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "p3", "rice", 8 * qty_scale, [120, 1], 0, 3, null, null, null, "housing")
	snap.call("create_auto_skip_000002", o3)

	var r0: Variant = book.reduce_order(o3["order_id"], 0)["order"]
	snap.call("reduce_zero_no_bump", r0)

	var r1: Variant = book.reduce_order(o3["order_id"], 3 * qty_scale)["order"]
	snap.call("reduce_partial", r1)

	var u1: Dictionary = book.update_order_max_unit_price(o3["order_id"], [145, 1])
	snap.call("update_price", u1)

	var c_miss: Variant = book.cancel_order("no_such")
	snap.call("cancel_miss_no_bump", c_miss)

	var c_hit: Variant = book.cancel_order("pbo_quanzhou_000002")
	snap.call("cancel_hit", c_hit)

	var r_done: Variant = book.reduce_order(o3["order_id"], 5 * qty_scale)["order"]
	snap.call("reduce_to_zero_auto_close", r_done)

	var c_salt: Variant = book.cancel_order(o1["order_id"])
	snap.call("cancel_last_to_empty", c_salt)
	return out


static func _run_dynamic_and_anti_arbitrage(spec: Dictionary, money_scale: int, qty_scale: int, fails: Array) -> Dictionary:
	var w: Dictionary = _setup_market("quanzhou", money_scale, qty_scale, IntFrac.zero(), IntFrac.one(), true, 12, 20, 0, fails)
	var market: Market = w["market"]
	var wh: Warehouse = w["wh"]
	var book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var city_lord: Array = ["city_lord", "quanzhou_lord"]
	var p1: Array = ["player", "p1"]
	var dockyard: Array = ["dockyard", "quanzhou_dockyard"]

	var o_dyn: Dictionary = book.create_order(
		city_lord, BuyOrders.PURPOSE_CONSTRUCTION, "h_dyn", "rice", 10 * qty_scale, [115, 1], 0, 1, null, null, [105, 100], "housing")
	var o_ceil: Dictionary = book.create_order(
		dockyard, BuyOrders.PURPOSE_SHIPBUILDING, "sb_ceil", "rice", 5 * qty_scale, [150, 1], 2, 1, null, null, [2, 1])
	var o_tea: Dictionary = book.create_order(
		city_lord, BuyOrders.PURPOSE_CONSTRUCTION, "w_tea", "tea", 4 * qty_scale, [950, 1], 1, 1, null, null, [105, 100], "workshop")

	var eff_a: Dictionary = {
		"dyn_rice": _bf_pair(BuyOrders.effective_buy_order_unit_price(o_dyn, market)),
		"ceil_rice": _bf_pair(BuyOrders.effective_buy_order_unit_price(o_ceil, market)),
		"fixed_tea_empty_stock": _bf_pair(BuyOrders.effective_buy_order_unit_price(o_tea, market)),
		"display_rice": _display_json(book.inspect_market_sell_display("rice", market)),
		"display_tea": _display_json(book.inspect_market_sell_display("tea", market)),
	}

	var sh: Dictionary = Fleet.make_ship("sh_arb", spec, null, HULL_SCALE)["ship"]
	var fl: Fleet.FleetInstance = Fleet.FleetInstance.new(
		"fl_arb", _acct_idx(w["ledger"], p1), p1, [sh], "quanzhou", qty_scale, money_scale)
	var buy_rcpt: Dictionary = Fleet.fleet_buy_from_market(fl, market, 1, 5, "rice", 12 * qty_scale, null, [1, 1])
	var eff_b: Dictionary = {
		"bought_trade_raw": (buy_rcpt["quote"] as Dictionary)["trade_amount_raw"],
		"stock_after_buy_raw": wh.quantity_of("rice"),
		"min_buy_price_today": _bf_pair(BigFrac.from_int_frac(market.min_buy_price_today("rice"))),
		"dyn_rice_after_buyout": _bf_pair(BuyOrders.effective_buy_order_unit_price(o_dyn, market)),
		"ceil_rice_after_buyout": _bf_pair(BuyOrders.effective_buy_order_unit_price(o_ceil, market)),
		"display_rice_after_buyout": _display_json(book.inspect_market_sell_display("rice", market)),
	}

	market.update_daily_consumption(_default_cons_map())
	var eff_c: Dictionary = {
		"dyn_rice_next_day_empty": _bf_pair(BuyOrders.effective_buy_order_unit_price(o_dyn, market)),
		"ceil_rice_next_day_empty": _bf_pair(BuyOrders.effective_buy_order_unit_price(o_ceil, market)),
		"display_rice_next_day_empty": _display_json(book.inspect_market_sell_display("rice", market)),
	}

	return {
		"orders": [_order_json(o_dyn), _order_json(o_ceil), _order_json(o_tea)],
		"phase_a_with_stock": eff_a,
		"phase_b_after_buyout": eff_b,
		"phase_c_next_day_empty": eff_c,
	}


static func _run_priority_and_deliveries(spec: Dictionary, money_scale: int, qty_scale: int, fails: Array) -> Dictionary:
	# 情境一：四帳 100% 貿易稅進 CITY_TREASURY
	var w1: Dictionary = _setup_market("quanzhou", money_scale, qty_scale, IntFrac.make(1, 20), IntFrac.one(), true, 0, 0, 0, fails)
	var led1: Ledger = w1["ledger"]
	var mkt1: Market = w1["market"]
	var book1: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var city_lord: Array = ["city_lord", "quanzhou_lord"]
	var city_treasury: Array = ["city_treasury", "quanzhou_treasury"]
	var dockyard: Array = ["dockyard", "quanzhou_dockyard"]
	var p1: Array = ["player", "p1"]
	var t1: Array = ["trader", "t1"]
	var wh_p1_id: Dictionary = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "quanzhou", "p1")
	var wh_p1: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "quanzhou", "p1", qty_scale, money_scale)
	var wh_map1: Dictionary = {WarehouseRegistry.key_of(Warehouse.OwnerType.PLAYER, "quanzhou", "p1"): wh_p1}

	var o_ws: Dictionary = book1.create_order(
		city_lord, BuyOrders.PURPOSE_CONSTRUCTION, "ws_1", "rice", 4 * qty_scale, [180, 1], 1, 1, null, "ord_ws", null, "workshop")
	var o_sb: Dictionary = book1.create_order(
		dockyard, BuyOrders.PURPOSE_SHIPBUILDING, "sb_1", "rice", 5 * qty_scale, [220, 1], 2, 2, null, "ord_sb")
	var o_hs_late: Dictionary = book1.create_order(
		city_treasury, BuyOrders.PURPOSE_CONSTRUCTION, "hs_late", "rice", 3 * qty_scale, [180, 1], 0, 3, null, "ord_hs_b", null, "housing")
	var o_hs_early: Dictionary = book1.create_order(
		city_lord, BuyOrders.PURPOSE_CONSTRUCTION, "hs_early", "rice", 3 * qty_scale, [180, 1], 0, 1, null, "ord_hs_a", null, "housing")
	var o_p1_def: Dictionary = book1.create_order(
		p1, BuyOrders.PURPOSE_DEFENSE, "def_1", "rice", 6 * qty_scale, [160, 1], 3, 1, wh_p1_id, "ord_p1_def")

	var sh_t1: Dictionary = Fleet.make_ship("sh_deliv", spec, null, HULL_SCALE)["ship"]
	var fl_t1: Fleet.FleetInstance = Fleet.FleetInstance.new(
		"fl_deliv", _acct_idx(led1, t1), t1, [sh_t1], "quanzhou", qty_scale, money_scale)
	fl_t1.cargo_hold.deposit_with_total_cost("rice", 25 * qty_scale, 2000 * money_scale, 0, null, 1900 * money_scale)

	var base_ids: Array = []
	for o in book1.list_active_orders():
		base_ids.append((o as Dictionary)["order_id"])
	var for_good_ids: Array = []
	for o in book1.active_orders_for_good("rice", mkt1):
		for_good_ids.append((o as Dictionary)["order_id"])
	var excl_p1_ids: Array = []
	for o in book1.active_orders_for_good("rice", mkt1, p1):
		excl_p1_ids.append((o as Dictionary)["order_id"])
	var display_before: Dictionary = _display_json(book1.inspect_market_sell_display("rice", mkt1))

	var const_delivs: Array = []
	var sb_delivs: Array = []
	var on_const: Callable = func(tid: String, gid: String, qty: int) -> void:
		const_delivs.append([tid, gid, qty])
	var on_sb: Callable = func(tid: String, gid: String, qty: int, gross_raw: int) -> Dictionary:
		sb_delivs.append([tid, gid, qty, gross_raw])
		return {"accounting_events": [{
			"kind": "record_shipbuilding_ordnance_cost",
			"dockyard_account": ["dockyard", "quanzhou_dockyard"],
			"cost_raw": 1234,
		}]}

	var batch_res: Dictionary = book1.execute_fleet_delivery(
		fl_t1, mkt1, 4, "rice", 18 * qty_scale, wh_map1, on_const, on_sb)
	var rcpts_out: Array = []
	for r in batch_res["receipts"]:
		rcpts_out.append(_receipt_json(r))
	var display_after: Dictionary = _display_json(book1.inspect_market_sell_display("rice", mkt1))

	# 情境二：傳統 50/50 拆稅
	var w2: Dictionary = _setup_market("naha", money_scale, qty_scale, IntFrac.make(1, 10), IntFrac.make(1, 2), false, 0, 0, 0, fails)
	var led2: Ledger = w2["ledger"]
	var mkt2: Market = w2["market"]
	var book2: BuyOrders = BuyOrders.create("naha", qty_scale)
	var wh_p1_naha_id: Dictionary = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "naha", "p1")
	var wh_p1_naha: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "naha", "p1", qty_scale, money_scale)
	var wh_map2: Dictionary = {WarehouseRegistry.key_of(Warehouse.OwnerType.PLAYER, "naha", "p1"): wh_p1_naha}
	var o_rel: Dictionary = book2.create_order(
		["city", "naha"], BuyOrders.PURPOSE_RELIEF, "relief_1", "rice", 5 * qty_scale, [123, 1], 1, 1, wh_p1_naha_id)
	var sh2: Dictionary = Fleet.make_ship("sh_5050", spec, null, HULL_SCALE)["ship"]
	var fl2: Fleet.FleetInstance = Fleet.FleetInstance.new(
		"fl_5050", _acct_idx(led2, t1), t1, [sh2], "naha", qty_scale, money_scale)
	fl2.cargo_hold.deposit_with_total_cost("rice", 5 * qty_scale, 400 * money_scale, 0, null, 360 * money_scale)
	var rcpt2: Dictionary = book2.execute_fleet_delivery_to_order(o_rel["order_id"], fl2, mkt2, 2, 3 * qty_scale, wh_map2)

	return {
		"four_account_case": {
			"orders_input": [
				_order_json(o_ws), _order_json(o_sb), _order_json(o_hs_late), _order_json(o_hs_early), _order_json(o_p1_def),
			],
			"list_active_order_ids": base_ids,
			"active_for_rice_ids": for_good_ids,
			"active_for_rice_excl_p1_ids": excl_p1_ids,
			"display_before": display_before,
			"display_after": display_after,
			"receipts": rcpts_out,
			"accounting_events": batch_res["accounting_events"],
			"const_deliveries": const_delivs,
			"sb_deliveries": sb_delivs,
			"wh_p1_rice": [wh_p1.quantity_of("rice"), wh_p1.total_cost_of("rice"), wh_p1.accounting_cost_raw_of("rice")],
			"fleet_hold_rice_after": [
				fl_t1.cargo_hold.quantity_of("rice"),
				fl_t1.cargo_hold.total_cost_of("rice"),
				fl_t1.cargo_hold.ex_tax_cost_raw_of("rice"),
			],
			"balances_after": {
				"city_treasury": led1.balance_of(_acct_idx(led1, city_treasury)),
				"city_lord": led1.balance_of(_acct_idx(led1, city_lord)),
				"dockyard": led1.balance_of(_acct_idx(led1, dockyard)),
				"player_p1": led1.balance_of(_acct_idx(led1, p1)),
				"trader_t1": led1.balance_of(_acct_idx(led1, t1)),
				"gov_ming": led1.balance_of(_acct_idx(led1, ["gov", "ming"])),
			},
		},
		"split_5050_case": {
			"order": _order_json(o_rel),
			"receipt": _receipt_json(rcpt2),
			"accounting_events": rcpt2["accounting_events"],
			"wh_naha_rice": [wh_p1_naha.quantity_of("rice"), wh_p1_naha.total_cost_of("rice"), wh_p1_naha.accounting_cost_raw_of("rice")],
			"balances_after": {
				"city": led2.balance_of(_acct_idx(led2, ["city", "naha"])),
				"gov_ming": led2.balance_of(_acct_idx(led2, ["gov", "ming"])),
				"trader_t1": led2.balance_of(_acct_idx(led2, t1)),
			},
		},
	}


static func _run_cash_gate_and_bigint(spec: Dictionary, money_scale: int, qty_scale: int, fails: Array) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	var city_ref: Array = ["city", "quanzhou"]
	var gov_ref: Array = ["gov", "ming"]
	var p_broke_ref: Array = ["player", "p_broke"]
	var p_poor_ref: Array = ["player", "p_poor"]
	var p_rich_ref: Array = ["player", "p_rich"]
	var t1_ref: Array = ["trader", "t1"]

	var city_idx: int = led.register_account(Ledger.AccountType.CITY, "quanzhou", 1000000)
	var gov_idx: int = led.register_account(Ledger.AccountType.GOV, "ming", 0)
	var broke_idx: int = led.register_account(Ledger.AccountType.PLAYER, "p_broke", 0)
	var poor_idx: int = led.register_account(Ledger.AccountType.PLAYER, "p_poor", 35000)
	var rich_idx: int = led.register_account(Ledger.AccountType.PLAYER, "p_rich", 9000000000000000000)
	var t1_idx: int = led.register_account(Ledger.AccountType.TRADER, "t1", 100000)

	var wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "quanzhou", "quanzhou", qty_scale, money_scale)
	var pm: Pricing = _build_price_model(qty_scale, fails)
	var mkt: Market = Market.create(
		"quanzhou", led, city_idx, -1, gov_idx, wh, pm,
		IntFrac.make(1, 20), _default_cons_map(), _default_spec_dict(), null, IntFrac.zero())

	var book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var wh_broke_id: Dictionary = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "quanzhou", "p_broke")
	var wh_poor_id: Dictionary = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "quanzhou", "p_poor")
	var wh_rich_id: Dictionary = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "quanzhou", "p_rich")
	var wh_broke: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "quanzhou", "p_broke", qty_scale, money_scale)
	var wh_poor: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "quanzhou", "p_poor", qty_scale, money_scale)
	var wh_rich: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "quanzhou", "p_rich", qty_scale, money_scale)
	var wh_map: Dictionary = {
		WarehouseRegistry.key_of(Warehouse.OwnerType.PLAYER, "quanzhou", "p_broke"): wh_broke,
		WarehouseRegistry.key_of(Warehouse.OwnerType.PLAYER, "quanzhou", "p_poor"): wh_poor,
		WarehouseRegistry.key_of(Warehouse.OwnerType.PLAYER, "quanzhou", "p_rich"): wh_rich,
	}

	var o_broke: Dictionary = book.create_order(p_broke_ref, BuyOrders.PURPOSE_PLAYER_ORDER, "po_broke", "rice", 5 * qty_scale, [150, 1], 0, 1, wh_broke_id)
	var o_poor: Dictionary = book.create_order(p_poor_ref, BuyOrders.PURPOSE_PLAYER_ORDER, "po_poor", "rice", 10 * qty_scale, [100, 1], 1, 1, wh_poor_id)
	var o_city: Dictionary = book.create_order(city_ref, BuyOrders.PURPOSE_CONSTRUCTION, "c_fallback", "rice", 10 * qty_scale, [90, 1], 2, 1, null, null, null, "housing")

	var sh_gate: Dictionary = Fleet.make_ship("sh_gate", spec, null, HULL_SCALE)["ship"]
	var fl_t1: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_gate", t1_idx, t1_ref, [sh_gate], "quanzhou", qty_scale, money_scale)
	fl_t1.cargo_hold.deposit_with_total_cost("rice", 8 * qty_scale, 640 * money_scale, 0, null, 600 * money_scale)

	Int128Math.clear_error()
	book.execute_fleet_delivery_to_order(o_broke["order_id"], fl_t1, mkt, 1, 1 * qty_scale, wh_map)
	var atomic_err: String = _err()
	var atomic_ver: int = book.version()
	var atomic_hold: int = fl_t1.cargo_hold.quantity_of("rice")

	var const_log: Array = []
	var batch_res: Dictionary = book.execute_fleet_delivery(
		fl_t1, mkt, 1, "rice", 6 * qty_scale, wh_map,
		func(tid: String, gid: String, q: int) -> void: const_log.append([tid, gid, q]))
	var batch_rcpts: Array = []
	for r in batch_res["receipts"]:
		batch_rcpts.append(_receipt_json(r))

	# >64-bit 玩家餘額壓測
	var big_book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var weird_px: Array = BigFrac.make_ints(1234567890123, 987654321)
	var o_big: Dictionary = big_book.create_order(
		p_rich_ref, BuyOrders.PURPOSE_PLAYER_ORDER, "po_rich", "salt", 500 * qty_scale, weird_px, 0, 1, wh_rich_id)
	var sh_big: Dictionary = Fleet.make_ship("sh_big", spec, null, HULL_SCALE)["ship"]
	var fl_big: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_big", t1_idx, t1_ref, [sh_big], "quanzhou", qty_scale, money_scale)
	fl_big.cargo_hold.deposit_with_total_cost("salt", 400 * qty_scale, 100000 * money_scale, 0)
	var big_res: Dictionary = big_book.execute_fleet_delivery(fl_big, mkt, 2, "salt", 300 * qty_scale, wh_map)
	var big_rcpts: Array = []
	for r in big_res["receipts"]:
		big_rcpts.append(_receipt_json(r))

	return {
		"orders_gate": [_order_json(o_broke), _order_json(o_poor), _order_json(o_city)],
		"atomic_reject_error": atomic_err,
		"atomic_post_version": atomic_ver,
		"atomic_post_hold": atomic_hold,
		"batch_receipts": batch_rcpts,
		"batch_events": batch_res["accounting_events"],
		"batch_const_log": const_log,
		"poor_wh_rice": [wh_poor.quantity_of("rice"), wh_poor.total_cost_of("rice"), wh_poor.accounting_cost_raw_of("rice")],
		"balances_after_gate": {
			"p_broke": led.balance_of(broke_idx),
			"p_poor": led.balance_of(poor_idx),
			"city": led.balance_of(city_idx),
			"t1": led.balance_of(t1_idx),
		},
		"bigint_order": _order_json(o_big),
		"bigint_receipts": big_rcpts,
		"bigint_events": big_res["accounting_events"],
		"rich_wh_salt": [wh_rich.quantity_of("salt"), wh_rich.total_cost_of("salt"), wh_rich.accounting_cost_raw_of("salt")],
		"p_rich_balance_after": led.balance_of(rich_idx),
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var money_scale: int = g["money_scale"]
	var qty_scale: int = g["qty_scale"]
	var spec: Dictionary = Fleet.make_ship_type(g["ship_spec"])["ship_type"]
	return {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"money_scale": money_scale,
		"qty_scale": qty_scale,
		"ship_spec": g["ship_spec"].duplicate(true),
		"validation_errors": _run_validation_errors(spec, money_scale, qty_scale, fails),
		"version_and_caches": _run_version_and_caches(qty_scale),
		"dynamic_and_anti_arbitrage": _run_dynamic_and_anti_arbitrage(spec, money_scale, qty_scale, fails),
		"priority_and_deliveries": _run_priority_and_deliveries(spec, money_scale, qty_scale, fails),
		"cash_gate_and_bigint": _run_cash_gate_and_bigint(spec, money_scale, qty_scale, fails),
	}
