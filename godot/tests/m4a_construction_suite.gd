extends RefCounted
## M4A construction 黃金檔重算（1:1 驗證 godot/core/economy/construction.gd 與 settlement.gd 步驟 4 接線）。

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
const Settlement = preload("res://core/economy/settlement.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Construction = preload("res://core/economy/construction.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const GOODS_FILE: String = "goods.json"
const RULES_FILE: String = "economy_rules.json"
const HULL_SCALE: int = 100
const SPECIALTY_GOODS: PackedStringArray = ["tea", "silk"]


static func _err() -> String:
	return Int128Math.take_error()


static func _err_from(res: Dictionary) -> String:
	var e: String = _err()
	if e != "":
		return e
	return String(res.get("error", ""))


static func _load_json(file_name: String) -> Dictionary:
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(RepoPaths.data_path(file_name)))
	return r["value"]


static func _dec(text: Variant) -> PackedInt64Array:
	if text == null:
		return PackedInt64Array()
	return FixedPoint.parse_decimal(text)


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _acct_idx(led: Ledger, acct_ref: Array) -> int:
	return led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(acct_ref[0]), acct_ref[1])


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


static func _parse_cons_map(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for gid in raw:
		var p: Array = raw[gid]
		out[gid] = IntFrac.make(p[0], p[1])
	return out


static func _parse_bp_map(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for gid in raw:
		out[gid] = BigFrac.from_text_pair(raw[gid])
	return out


static func _project_json(p: Dictionary) -> Dictionary:
	var ws_out: Variant = null
	if p["workshop_spec"] != null:
		var ws: Dictionary = (p["workshop_spec"] as Dictionary).duplicate(true)
		ws["worker_class"] = Settlement.CLASS_VALUES[int(ws["worker_class"])]
		ws_out = ws
	return {
		"project_id": p["project_id"],
		"city_id": p["city_id"],
		"owner_account": [p["owner_account"][0], p["owner_account"][1]],
		"owner_warehouse_id": (p["owner_warehouse_id"] as Array).duplicate(true),
		"kind": p["kind"],
		"status": p["status"],
		"required_materials": (p["required_materials"] as Array).duplicate(true),
		"delivered_materials": (p["delivered_materials"] as Array).duplicate(true),
		"total_build_days": p["total_build_days"],
		"remaining_build_days": p["remaining_build_days"],
		"cash_cost_raw": p["cash_cost_raw"],
		"created_day": p["created_day"],
		"completed_day": p["completed_day"],
		"buy_order_ids": (p["buy_order_ids"] as Array).duplicate(true),
		"housing_spec": null if p["housing_spec"] == null else (p["housing_spec"] as Dictionary).duplicate(true),
		"workshop_spec": ws_out,
	}


static func _run_housing_zone_section() -> Dictionary:
	var errs: Dictionary = {}
	Int128Math.clear_error()
	Construction.create_housing_zone_quota(60, 60, 40, 80, 120)
	errs["bad_scores_order"] = _err()

	Int128Math.clear_error()
	Construction.create_housing_zone_quota(100, 60, 40, -1, 120)
	errs["neg_capacity"] = _err()

	Int128Math.clear_error()
	Construction.create_housing_zone_quota(100, 60, 40, 50, 120, 51)
	errs["init_exceeds_cap"] = _err()

	var q_tmp: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(100, 60, 40, 80, 120)
	Int128Math.clear_error()
	var nr_err: Dictionary = q_tmp.next_ring_for_beds(0)
	errs["bad_beds_zero"] = _err_from(nr_err)

	var q: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(100, 60, 40, 80, 120, 30, 20, 5)
	var allocs: Array = []
	for beds in [40, 40, 60, 40, 50]:
		var a: Dictionary = q.allocate_for_beds(beds)
		allocs.append({"beds": beds, "ring": a["ring"], "score": a["score"]})

	return {
		"errors": errs,
		"allocations": allocs,
		"used_after": {
			"inner_core": q.used_beds(Construction.RING_INNER_CORE),
			"city_outer": q.used_beds(Construction.RING_CITY_OUTER),
			"suburb": q.used_beds(Construction.RING_SUBURB),
		},
		"remaining_after": {
			"inner_core": q.remaining_beds(Construction.RING_INNER_CORE),
			"city_outer": q.remaining_beds(Construction.RING_CITY_OUTER),
			"suburb": q.remaining_beds(Construction.RING_SUBURB),
		},
	}


static func _run_rules_and_validation(gr: Dictionary, money_scale: int, qty_scale: int, cons_map: Dictionary, bp_map: Dictionary) -> Dictionary:
	var ce: Dictionary = _load_json(RULES_FILE)["city_expansion"]
	var rules_raw: Dictionary = {
		"city_safety_reserve_days": ce["city_safety_reserve_days"],
		"buy_order_price_multiplier": ce["buy_order_price_multiplier"],
		"player_safety_reserve_days": ce["player_safety_reserve_days"],
		"city_wallet_gate_enabled": ce["city_wallet_gate_enabled"],
		"housing_buy_order_priority_rank": ce["housing_buy_order_priority_rank"],
		"workshop_buy_order_priority_rank": ce["workshop_buy_order_priority_rank"],
		"buy_order_market_premium_multiplier": ce["buy_order_market_premium_multiplier"],
		"city_wallet_safety_reserve": ce["city_wallet_safety_reserve"],
	}
	var cfg: Dictionary = Construction.make_rules_config(rules_raw)["config"]

	var led: Ledger = Ledger.new(money_scale, false)
	var city_ref: Array = ["city", "quanzhou"]
	var lord_ref: Array = ["city_lord", "quanzhou_lord"]
	var p1_ref: Array = ["player", "p1"]
	var t1_ref: Array = ["trader", "t1"]
	for row in [[city_ref, 100500], [lord_ref, 100400], [p1_ref, 5000], [t1_ref, 5000]]:
		var r: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(r[0]), r[1], int(row[1]) * money_scale)

	var wh_city: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "quanzhou", "quanzhou", qty_scale, money_scale)
	var wh_naha: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "naha", "naha", qty_scale, money_scale)
	var wh_p1: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "quanzhou", "p1", qty_scale, money_scale)
	var book_qz: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var quota: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(100, 60, 40, 80, 120)
	var mgr_no_quota: Construction = Construction.create("quanzhou", qty_scale, money_scale, cfg, null)
	var mgr: Construction = Construction.create("quanzhou", qty_scale, money_scale, cfg, quota)

	var req_h: Dictionary = {"timber": 8 * qty_scale, "bricks": 6 * qty_scale}
	var req_w: Dictionary = {"timber": 12 * qty_scale, "bricks": 8 * qty_scale}

	var h_mult: Array = BigFrac.from_variant(ce["housing_construction_cash_cost_ratio_of_materials"])
	var w_mult: Array = BigFrac.from_variant(ce["construction_cash_cost_ratio_of_materials"])
	var mat_val_h: Array = BigFrac.zero()
	for gid in req_h:
		mat_val_h = BigFrac.add(mat_val_h, BigFrac.mul(BigFrac.make_ints(req_h[gid], qty_scale), bp_map[gid]))
	var mat_val_w: Array = BigFrac.zero()
	for gid2 in req_w:
		mat_val_w = BigFrac.add(mat_val_w, BigFrac.mul(BigFrac.make_ints(req_w[gid2], qty_scale), bp_map[gid2]))
	var housing_cash_real_raw: int = Pricing.big_frac_to_money_raw(
		BigFrac.mul(mat_val_h, h_mult), money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	var workshop_cash_real_raw: int = Pricing.big_frac_to_money_raw(
		BigFrac.mul(mat_val_w, w_mult), money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)

	var errs: Dictionary = {}
	Int128Math.clear_error()
	errs["rules_bad_rank_order"] = _err_from(Construction.make_rules_config({
		"city_safety_reserve_days": "5",
		"buy_order_price_multiplier": "1.15",
		"housing_buy_order_priority_rank": 1,
		"workshop_buy_order_priority_rank": 1,
	}))
	Int128Math.clear_error()
	errs["rules_bad_mult"] = _err_from(Construction.make_rules_config({
		"city_safety_reserve_days": "5",
		"buy_order_price_multiplier": "0",
	}))
	Int128Math.clear_error()
	Construction.create("", qty_scale, money_scale, cfg)
	errs["mgr_bad_city"] = _err()

	Int128Math.clear_error()
	errs["housing_no_quota"] = _err_from(mgr_no_quota.start_housing_project(
		1, city_ref, wh_city, led, book_qz, cons_map, 40, req_h, bp_map, 5, 100 * money_scale))
	Int128Math.clear_error()
	errs["bad_owner_gov"] = _err_from(mgr.start_workshop_project(
		1, ["gov", "g1"], wh_city, led, book_qz, cons_map, Settlement.ResidentClass.POOR, 10, "bricks",
		5 * qty_scale, [], req_w, bp_map, 5, 100 * money_scale))
	Int128Math.clear_error()
	errs["wrong_wh_city"] = _err_from(mgr.start_housing_project(
		1, city_ref, wh_naha, led, book_qz, cons_map, 40, req_h, bp_map, 5, 100 * money_scale))
	Int128Math.clear_error()
	errs["wrong_wh_owner_player"] = _err_from(mgr.start_housing_project(
		1, p1_ref, wh_city, led, book_qz, cons_map, 40, req_h, bp_map, 5, 100 * money_scale))
	Int128Math.clear_error()
	errs["missing_base_price"] = _err_from(mgr.start_housing_project(
		1, p1_ref, wh_p1, led, book_qz, cons_map, 40, {"silk": 1 * qty_scale}, bp_map, 5, 100 * money_scale))
	Int128Math.clear_error()
	errs["wallet_gate_city_blocked"] = _err_from(mgr.start_housing_project(
		1, city_ref, wh_city, led, book_qz, cons_map, 40, req_h, bp_map, 5, housing_cash_real_raw))
	Int128Math.clear_error()
	errs["wallet_gate_lord_blocked"] = _err_from(mgr.start_workshop_project(
		1, lord_ref, wh_city, led, book_qz, cons_map, Settlement.ResidentClass.POOR, 10, "bricks",
		5 * qty_scale, [], req_w, bp_map, 5, workshop_cash_real_raw))

	var gate_atomic: Dictionary = {
		"inner_used_after_block": quota.used_beds(Construction.RING_INNER_CORE),
		"city_balance_after_block": led.balance_of(_acct_idx(led, city_ref)),
		"lord_balance_after_block": led.balance_of(_acct_idx(led, lord_ref)),
		"book_version_after_block": book_qz.version(),
	}

	var p_zero_res: Dictionary = mgr.start_housing_project(
		1, p1_ref, wh_p1, led, book_qz, cons_map, 20, {"timber": 2 * qty_scale}, bp_map, 2, 0, "proj_zero", "house_zero")
	var p_zero_snap: Dictionary = _project_json(p_zero_res["project"])
	var zero_events: Array = p_zero_res["accounting_events"]

	Int128Math.clear_error()
	errs["dup_project_id"] = _err_from(mgr.start_housing_project(
		1, p1_ref, wh_p1, led, book_qz, cons_map, 20, {"timber": 2 * qty_scale}, bp_map, 2, 0, "proj_zero"))
	Int128Math.clear_error()
	errs["dup_building_id"] = _err_from(mgr.start_housing_project(
		1, p1_ref, wh_p1, led, book_qz, cons_map, 20, {"timber": 2 * qty_scale}, bp_map, 2, 0, null, "house_zero"))
	Int128Math.clear_error()
	errs["delivery_over_shortfall"] = _err_from(mgr.receive_buy_order_delivery(
		p_zero_snap["project_id"], "timber", 3 * qty_scale))
	Int128Math.clear_error()
	errs["advance_bad_round"] = _err_from(mgr.advance_building_day(-1))

	return {
		"rules_raw": rules_raw,
		"housing_cash_real_raw": housing_cash_real_raw,
		"workshop_cash_real_raw": workshop_cash_real_raw,
		"errors": errs,
		"gate_atomic_check": gate_atomic,
		"zero_cash_project": p_zero_snap,
		"zero_cash_events": zero_events,
		"p1_balance_after_zero": led.balance_of(_acct_idx(led, p1_ref)),
	}


static func _make_cfg_from_rules(ce: Dictionary) -> Dictionary:
	return Construction.make_rules_config({
		"city_safety_reserve_days": ce["city_safety_reserve_days"],
		"buy_order_price_multiplier": ce["buy_order_price_multiplier"],
		"player_safety_reserve_days": ce["player_safety_reserve_days"],
		"city_wallet_gate_enabled": ce["city_wallet_gate_enabled"],
		"housing_buy_order_priority_rank": ce["housing_buy_order_priority_rank"],
		"workshop_buy_order_priority_rank": ce["workshop_buy_order_priority_rank"],
		"buy_order_market_premium_multiplier": ce["buy_order_market_premium_multiplier"],
		"city_wallet_safety_reserve": ce["city_wallet_safety_reserve"],
	})["config"]


static func _run_legacy_lifecycle(gl: Dictionary, money_scale: int, qty_scale: int, cons_map: Dictionary, bp_map: Dictionary, fails: Array) -> Dictionary:
	var ce: Dictionary = _load_json(RULES_FILE)["city_expansion"]
	var cfg: Dictionary = _make_cfg_from_rules(ce)
	var spec: Dictionary = Fleet.make_ship_type(gl["ship_spec"])["ship_type"]

	var led: Ledger = Ledger.new(money_scale, false)
	var city_ref: Array = ["city", "quanzhou"]
	var gov_ref: Array = ["gov", "ming"]
	var p1_ref: Array = ["player", "p1"]
	var t1_ref: Array = ["trader", "t1"]
	for row in [[city_ref, 250000], [gov_ref, 0], [p1_ref, 10000], [t1_ref, 20000]]:
		var r: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(r[0]), r[1], int(row[1]) * money_scale)

	var city_idx: int = _acct_idx(led, city_ref)
	var gov_idx: int = _acct_idx(led, gov_ref)
	var t1_idx: int = _acct_idx(led, t1_ref)

	var wh_city: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "quanzhou", "quanzhou", qty_scale, money_scale)
	wh_city.initialize_cold_start("rice", 150 * qty_scale, 1500 * money_scale)
	wh_city.initialize_cold_start("timber", 9 * qty_scale, 90 * money_scale)
	wh_city.initialize_cold_start("bricks", 2 * qty_scale, 28 * money_scale)
	wh_city.initialize_cold_start("tools", 10 * qty_scale, 460 * money_scale)

	var wh_p1: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "quanzhou", "p1", qty_scale, money_scale)
	wh_p1.initialize_cold_start("timber", 5 * qty_scale, 50 * money_scale)
	wh_p1.initialize_cold_start("bricks", 4 * qty_scale, 56 * money_scale)

	var pm: Pricing = _build_price_model(qty_scale, fails)
	var spec_dict: Dictionary = {}
	for sg in SPECIALTY_GOODS:
		spec_dict[sg] = true
	var market: Market = Market.create(
		"quanzhou", led, city_idx, city_idx, gov_idx, wh_city, pm,
		IntFrac.make(1, 20), cons_map, spec_dict, null, IntFrac.zero())
	var book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var quota: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(100, 60, 40, 80, 120)
	var mgr: Construction = Construction.create("quanzhou", qty_scale, money_scale, cfg, quota)

	var req_h: Dictionary = {"timber": 8 * qty_scale, "bricks": 6 * qty_scale}
	var req_w: Dictionary = {"timber": 10 * qty_scale, "bricks": 6 * qty_scale}

	var start_h: Dictionary = mgr.start_housing_project(
		1, city_ref, wh_city, led, book, cons_map, 40, req_h, bp_map, 3, 2296 * money_scale)
	var ph_init_snap: Dictionary = _project_json(start_h["project"])
	var ph_id: String = ph_init_snap["project_id"]

	var start_w: Dictionary = mgr.start_workshop_project(
		1, p1_ref, wh_p1, led, book, cons_map, Settlement.ResidentClass.POOR, 10, "bricks",
		8 * qty_scale, [], req_w, bp_map, 2, 368 * money_scale)
	var pw_init_snap: Dictionary = _project_json(start_w["project"])
	var pw_id: String = pw_init_snap["project_id"]

	var vac_before: Dictionary = mgr.counted_in_progress_workshop_vacancies_by_class()
	var ai_queries_before: Dictionary = {
		"has_gathering_city_housing": mgr.has_gathering_city_housing(),
		"has_in_progress_city_ws_bricks": mgr.has_in_progress_city_workshop_for_good("bricks"),
		"has_counted_ws_bricks": mgr.has_counted_in_progress_workshop_for_good("bricks"),
		"has_rival_building_ws_bricks": mgr.has_rival_building_workshop_for_good("bricks"),
		"counted_housing_beds": mgr.counted_in_progress_housing_beds(),
		"counted_vacancies_poor": int(vac_before[Settlement.ResidentClass.POOR]),
		"has_gathering_city_timber": mgr.has_gathering_city_construction_for_good("timber"),
	}

	var sh_t1: Dictionary = Fleet.make_ship("sh_t1", spec, null, HULL_SCALE)["ship"]
	var fl_t1: Fleet.FleetInstance = Fleet.FleetInstance.new("fl_t1", t1_idx, t1_ref, [sh_t1], "quanzhou", qty_scale, money_scale)
	fl_t1.cargo_hold.deposit_with_total_cost("timber", 10 * qty_scale, 100 * money_scale, 0)
	fl_t1.cargo_hold.deposit_with_total_cost("bricks", 10 * qty_scale, 140 * money_scale, 0)

	var on_const_cb: Callable = func(pid: String, gid: String, q_raw: int) -> void:
		mgr.receive_buy_order_delivery(pid, gid, q_raw)

	var ev_deliver_pw: Array = []
	var d_pw_1: Dictionary = book.execute_fleet_delivery_to_order(
		String(Construction.project_buy_order_id_for(pw_init_snap, "timber")),
		fl_t1, market, 1, 5 * qty_scale, {}, on_const_cb)
	ev_deliver_pw.append_array(d_pw_1["accounting_events"])
	var d_pw_2: Dictionary = book.execute_fleet_delivery_to_order(
		String(Construction.project_buy_order_id_for(pw_init_snap, "bricks")),
		fl_t1, market, 1, 2 * qty_scale, {}, on_const_cb)
	ev_deliver_pw.append_array(d_pw_2["accounting_events"])

	var vac_after: Dictionary = mgr.counted_in_progress_workshop_vacancies_by_class()
	var ai_queries_after: Dictionary = {
		"pw_status": String(mgr.get_project(pw_id)["status"]),
		"has_counted_ws_bricks": mgr.has_counted_in_progress_workshop_for_good("bricks"),
		"has_rival_building_ws_bricks": mgr.has_rival_building_workshop_for_good("bricks"),
		"counted_vacancies_poor": int(vac_after[Settlement.ResidentClass.POOR]),
	}

	wh_city.deposit_with_total_cost("timber", 4 * qty_scale, 40 * money_scale)
	wh_city.deposit_with_total_cost("bricks", 5 * qty_scale, 70 * money_scale)

	var step4_pulled_json: Dictionary = {}
	var ev_step4: Array = []
	var step4_cb: Callable = func(wh_map: Dictionary) -> Dictionary:
		var res: Dictionary = mgr.pull_warehouse_surplus_for_waiting_projects(wh_map, cons_map, book)
		ev_step4.append_array(res["accounting_events"])
		var pulled: Dictionary = res["pulled_by_wh"]
		for wk in pulled:
			var w: Warehouse = wh_map[wk]
			var ks: String = "%s:%s:%s" % [Warehouse.OWNER_TYPE_VALUES[w.owner_type], w.city_id, w.owner_id]
			step4_pulled_json[ks] = (pulled[wk] as Dictionary).duplicate(true)
		return pulled

	var whs: Dictionary = {
		Settlement.wh_key(wh_city): wh_city,
		Settlement.wh_key(wh_p1): wh_p1,
	}
	var locked_px: Dictionary = {}
	for gid in ["rice", "timber", "bricks", "tools"]:
		locked_px[gid] = market.current_price(gid)
	var ws_spec: Dictionary = Settlement.make_workshop_spec(led, {
		"workshop_id": "ws_existing",
		"owner_account": city_idx,
		"warehouse": wh_city,
		"worker_class": Settlement.ResidentClass.POOR,
		"locked_workers": 2,
		"max_workers": 10,
		"is_mothballed": false,
		"output_good_id": "rice",
		"full_output_qty": 10 * qty_scale,
		"full_input_demands": [],
		"recipe_id": "rice",
		"tier": 1,
	})
	var h_spec: Dictionary = Settlement.make_housing_spec(led, {
		"owner_account": city_idx,
		"residents_by_class": [[Settlement.ResidentClass.POOR, 10]],
		"zone_residents_by_class": [],
	})
	var settle_report: Dictionary = Settlement.run_daily_settlement({
		"round_index": 2,
		"city_account": city_idx,
		"city_warehouse": wh_city,
		"warehouses": whs,
		"ledger": led,
		"locked_market_prices": locked_px,
		"locked_populations": {
			Settlement.ResidentClass.RICH: 0,
			Settlement.ResidentClass.ELITE: 0,
			Settlement.ResidentClass.MIDDLE: 0,
			Settlement.ResidentClass.POOR: 10,
		},
		"per_capita_consumption": {
			Settlement.ResidentClass.RICH: {},
			Settlement.ResidentClass.ELITE: {},
			Settlement.ResidentClass.MIDDLE: {},
			Settlement.ResidentClass.POOR: {"rice": IntFrac.one()},
		},
		"workshops": [ws_spec],
		"housing_occupancies": [h_spec],
		"wages_by_class": {Settlement.ResidentClass.POOR: IntFrac.one()},
		"rents_by_class": {Settlement.ResidentClass.POOR: IntFrac.one()},
		"construction_pull_callback": step4_cb,
	})
	var settle_c_used: Dictionary = {}
	for inv in settle_report["inventory_conservation"]:
		var cu: int = int(inv["construction_used"])
		if cu > 0:
			var wid: Array = inv["warehouse_id"]
			settle_c_used["%s:%s:%s:%s" % [wid[0], wid[1], wid[2], inv["good_id"]]] = cu

	var ph_after_step4_snap: Dictionary = _project_json(mgr.get_project(ph_id))
	var ev_deliver_ph: Array = []
	for gid in ["timber", "bricks"]:
		var rem_q: int = Construction.project_shortfall_of(mgr.get_project(ph_id), gid)
		var oid: Variant = Construction.project_buy_order_id_for(mgr.get_project(ph_id), gid)
		if rem_q > 0 and oid != null:
			var d_ph: Dictionary = book.execute_fleet_delivery_to_order(
				String(oid), fl_t1, market, 2, rem_q, {}, on_const_cb)
			ev_deliver_ph.append_array(d_ph["accounting_events"])

	var d2_ids: Array = []
	for p in mgr.advance_building_day(2)["completed"]:
		d2_ids.append((p as Dictionary)["project_id"])
	var d3_ids: Array = []
	for p2 in mgr.advance_building_day(3)["completed"]:
		d3_ids.append((p2 as Dictionary)["project_id"])
	var d4_ids: Array = []
	for p3 in mgr.advance_building_day(4)["completed"]:
		d4_ids.append((p3 as Dictionary)["project_id"])

	var comp_out: Array = []
	for cp in mgr.completed_projects():
		comp_out.append(_project_json(cp))

	return {
		"ship_spec": gl["ship_spec"].duplicate(true),
		"p_h_init": ph_init_snap,
		"pulled_h_init": (start_h["pulled"] as Dictionary).duplicate(true),
		"ev_start_h": start_h["accounting_events"],
		"p_w_init": pw_init_snap,
		"pulled_w_init": (start_w["pulled"] as Dictionary).duplicate(true),
		"ev_start_w": start_w["accounting_events"],
		"ai_queries_before": ai_queries_before,
		"ev_deliver_pw": ev_deliver_pw,
		"ai_queries_after_pw_ready": ai_queries_after,
		"step4_pulled_by_wh": step4_pulled_json,
		"ev_step4": ev_step4,
		"settlement_construction_used": settle_c_used,
		"p_h_after_step4": ph_after_step4_snap,
		"ev_deliver_ph": ev_deliver_ph,
		"day2_completed_ids": d2_ids,
		"day3_completed_ids": d3_ids,
		"day4_completed_ids": d4_ids,
		"completed_projects": comp_out,
		"active_count_after": mgr.active_projects().size(),
		"balances_after": {
			"city": led.balance_of(city_idx),
			"gov": led.balance_of(gov_idx),
			"p1": led.balance_of(_acct_idx(led, p1_ref)),
			"t1": led.balance_of(t1_idx),
		},
	}


static func _run_four_account_split(gf: Dictionary, money_scale: int, qty_scale: int, cons_map: Dictionary, bp_map: Dictionary, fails: Array) -> Dictionary:
	var ce: Dictionary = _load_json(RULES_FILE)["city_expansion"]
	var cfg: Dictionary = _make_cfg_from_rules(ce)

	var led: Ledger = Ledger.new(money_scale, false)
	var city_ref: Array = ["city", "quanzhou"]
	var lord_ref: Array = ["city_lord", "quanzhou_lord"]
	var tres_ref: Array = ["city_treasury", "quanzhou_treasury"]
	var gov_ref: Array = ["gov", "ming"]
	for row in [[city_ref, 250000], [lord_ref, 110000], [tres_ref, 5000], [gov_ref, 0]]:
		var r: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(r[0]), r[1], int(row[1]) * money_scale)

	var wh_city: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "quanzhou", "quanzhou", qty_scale, money_scale)
	wh_city.initialize_cold_start("rice", 200 * qty_scale, 2000 * money_scale)
	wh_city.initialize_cold_start("timber", 10 * qty_scale, 100 * money_scale)
	wh_city.initialize_cold_start("bricks", 2 * qty_scale, 28 * money_scale)
	wh_city.initialize_cold_start("tools", 12 * qty_scale, 552 * money_scale)

	var pm: Pricing = _build_price_model(qty_scale, fails)
	var spec_dict: Dictionary = {}
	for sg in SPECIALTY_GOODS:
		spec_dict[sg] = true
	var city_idx: int = _acct_idx(led, city_ref)
	var tres_idx: int = _acct_idx(led, tres_ref)
	var gov_idx: int = _acct_idx(led, gov_ref)
	var market: Market = Market.create(
		"quanzhou", led, city_idx, tres_idx, gov_idx, wh_city, pm,
		IntFrac.make(1, 20), cons_map, spec_dict, null, IntFrac.one())
	var book: BuyOrders = BuyOrders.create("quanzhou", qty_scale)
	var quota: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(100, 60, 40, 80, 120)
	var mgr: Construction = Construction.create("quanzhou", qty_scale, money_scale, cfg, quota)

	var req_lord: Dictionary = {"timber": 8 * qty_scale, "bricks": 6 * qty_scale}
	var start_lord: Dictionary = mgr.start_housing_project(
		1, lord_ref, wh_city, led, book, cons_map, 40, req_lord, bp_map, 3, 2296 * money_scale, null, null, market)
	var p_lord_init_snap: Dictionary = _project_json(start_lord["project"])

	var start_tres: Dictionary = mgr.start_workshop_project(
		1, tres_ref, wh_city, led, book, cons_map, Settlement.ResidentClass.MIDDLE, 5, "tools",
		4 * qty_scale, [], {"tools": 12 * qty_scale}, bp_map, 2, 200 * money_scale,
		null, null, null, 1, market)
	var p_tres_init_snap: Dictionary = _project_json(start_tres["project"])

	wh_city.deposit_with_total_cost("timber", 5 * qty_scale, 50 * money_scale)
	wh_city.deposit_with_total_cost("bricks", 6 * qty_scale, 84 * money_scale)
	wh_city.deposit_with_total_cost("tools", 4 * qty_scale, 184 * money_scale)

	var locked_prices: Dictionary = _parse_bp_map(gf["locked_prices"])
	var wh_map: Dictionary = {WarehouseRegistry.key_of(wh_city.owner_type, wh_city.city_id, wh_city.owner_id): wh_city}
	var s4_res: Dictionary = mgr.pull_warehouse_surplus_for_waiting_projects(
		wh_map, cons_map, book, 2, led, city_ref, locked_prices)

	var s4_pulled_json: Dictionary = {}
	for wk in s4_res["pulled_by_wh"]:
		var w: Warehouse = wh_map[wk]
		s4_pulled_json["%s:%s:%s" % [Warehouse.OWNER_TYPE_VALUES[w.owner_type], w.city_id, w.owner_id]] = (s4_res["pulled_by_wh"][wk] as Dictionary).duplicate(true)

	var locked_out: Dictionary = {}
	for gid in locked_prices:
		locked_out[gid] = _bf_pair(locked_prices[gid])

	return {
		"p_lord_init": p_lord_init_snap,
		"pulled_lord": (start_lord["pulled"] as Dictionary).duplicate(true),
		"ev_lord_start": start_lord["accounting_events"],
		"p_tres_init": p_tres_init_snap,
		"pulled_tres": (start_tres["pulled"] as Dictionary).duplicate(true),
		"ev_tres_start": start_tres["accounting_events"],
		"locked_prices": locked_out,
		"step4_pulled_by_wh": s4_pulled_json,
		"ev_step4": s4_res["accounting_events"],
		"p_lord_after": _project_json(mgr.get_project(p_lord_init_snap["project_id"])),
		"p_tres_after": _project_json(mgr.get_project(p_tres_init_snap["project_id"])),
		"book_version_after": book.version(),
		"balances_after": {
			"city": led.balance_of(city_idx),
			"city_lord": led.balance_of(_acct_idx(led, lord_ref)),
			"city_treasury": led.balance_of(tres_idx),
			"gov": led.balance_of(gov_idx),
		},
		"city_wh_after": {
			"timber": [wh_city.quantity_of("timber"), wh_city.total_cost_of("timber"), wh_city.accounting_cost_raw_of("timber")],
			"bricks": [wh_city.quantity_of("bricks"), wh_city.total_cost_of("bricks"), wh_city.accounting_cost_raw_of("bricks")],
			"tools": [wh_city.quantity_of("tools"), wh_city.total_cost_of("tools"), wh_city.accounting_cost_raw_of("tools")],
		},
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var money_scale: int = g["money_scale"]
	var qty_scale: int = g["qty_scale"]
	var cons_map: Dictionary = _parse_cons_map(g["default_consumption"])
	var bp_map: Dictionary = _parse_bp_map(g["base_prices"])

	var bp_out: Dictionary = {}
	for gid in bp_map:
		bp_out[gid] = _bf_pair(bp_map[gid])

	return {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"money_scale": money_scale,
		"qty_scale": qty_scale,
		"default_consumption": g["default_consumption"].duplicate(true),
		"base_prices": bp_out,
		"housing_zone_quota": _run_housing_zone_section(),
		"rules_and_validation_errors": _run_rules_and_validation(g["rules_and_validation_errors"], money_scale, qty_scale, cons_map, bp_map),
		"legacy_city_and_player_lifecycle": _run_legacy_lifecycle(g["legacy_city_and_player_lifecycle"], money_scale, qty_scale, cons_map, bp_map, fails),
		"four_account_split_mode": _run_four_account_split(g["four_account_split_mode"], money_scale, qty_scale, cons_map, bp_map, fails),
	}
