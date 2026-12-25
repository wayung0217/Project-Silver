extends RefCounted
## M4A shipbuilding 黃金檔重算（1:1 驗證 godot/core/shipping/shipbuilding.gd）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const SHIPS_FILE: String = "ships.json"
const GOODS_FILE: String = "goods.json"
const RULES_FILE: String = "economy_rules.json"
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


static func _parse_cons_map(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for gid in raw:
		var p: Array = raw[gid]
		out[gid] = IntFrac.make(p[0], p[1])
	return out


static func _build_world_specs() -> Dictionary:
	var rules_all: Dictionary = _load_json(RULES_FILE)
	var goods_list: Array = _load_json(GOODS_FILE)["goods"]
	var ships_list: Array = _load_json(SHIPS_FILE)["ship_types"]

	var sailor_wage: PackedInt64Array = _dec(rules_all["shipping"]["sailor_wage_per_day"])
	var ship_types: Dictionary = {}
	var mats_by_id: Dictionary = {}
	for st_raw in ships_list:
		var st_id: String = st_raw["ship_type_id"]
		ship_types[st_id] = Fleet.make_ship_type_from_data(st_raw, sailor_wage)["ship_type"]
		var raw_mats: Dictionary = st_raw.get("build_materials", {})
		var m_bf: Dictionary = {}
		for gid in raw_mats:
			m_bf[gid] = BigFrac.from_variant(raw_mats[gid])
		mats_by_id[st_id] = m_bf

	var active_goods: Dictionary = {}
	var base_prices: Dictionary = {}
	for gd in goods_list:
		var gid: String = gd["good_id"]
		base_prices[gid] = BigFrac.from_variant(gd["base_price"])
		if gd.get("active_in_simulation", true) and gid != "weapons" and gid != "cannons":
			active_goods[gid] = true

	var cfg: Dictionary = Shipbuilding.make_config(rules_all["shipbuilding"])["config"]
	return {
		"cfg": cfg,
		"ship_types": ship_types,
		"mats": mats_by_id,
		"active_goods": active_goods,
		"base_prices": base_prices,
	}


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


static func _pick_ship_for(ship_types: Dictionary, draft: String, has_unactivated: Variant, mats: Dictionary, active_goods: Dictionary) -> String:
	var ids: Array = ship_types.keys()
	ids.sort()
	for stid in ids:
		var st: Dictionary = ship_types[stid]
		if not st["buildable"] or int(st["build_days"]) < 1:
			continue
		if st["draft_class"] != draft:
			continue
		if has_unactivated != null:
			var unact: bool = false
			var smats: Dictionary = mats.get(stid, {})
			for g in smats:
				if not active_goods.has(g):
					unact = true
					break
			if unact != bool(has_unactivated):
				continue
		return stid
	return ""


static func _make_chart() -> SeaChart:
	return SeaChart.create_from_spec(
		[["quanzhou", "port"], ["naha", "port"]],
		[["quanzhou", "naha", "6", true, null]]
	)["chart"]


static func _quote_json(q: Dictionary) -> Dictionary:
	var phys: Array = []
	for p in q["physical_materials"]:
		phys.append([p[0], int(p[1])])
	var unact: Array = []
	for u in q["unactivated_materials"]:
		unact.append([u[0], _bf_pair(u[1])])
	return {
		"port_id": q["port_id"],
		"ship_type_id": q["ship_type_id"],
		"eligible": q["eligible"],
		"rejection_reason": q["rejection_reason"],
		"prepaid_price_raw": q["prepaid_price_raw"],
		"total_build_days": q["total_build_days"],
		"physical_materials": phys,
		"unactivated_materials": unact,
		"estimated_ordnance_outsource_cost_raw": q["estimated_ordnance_outsource_cost_raw"],
	}


static func _snapshot_json(s: Dictionary) -> Dictionary:
	return {
		"port_id": s["port_id"],
		"tier": s["tier"],
		"harbor_depth": s["harbor_depth"],
		"shipyard_regions": Array(s["shipyard_regions"]),
		"max_active_orders": s["max_active_orders"],
		"active_order_count": s["active_order_count"],
		"free_order_slots": s["free_order_slots"],
		"slipways": s["slipways"],
		"building_count": s["building_count"],
		"waiting_slipway_count": s["waiting_slipway_count"],
		"ready_for_pickup_count": s["ready_for_pickup_count"],
		"price_multiplier": _bf_pair(s["price_multiplier"]),
		"speed_multiplier": _bf_pair(s["speed_multiplier"]),
		"buildable_ship_type_ids": Array(s["buildable_ship_type_ids"]),
	}


static func _order_json(o: Dictionary) -> Dictionary:
	return {
		"order_id": o["order_id"],
		"port_id": o["port_id"],
		"buyer_account": [o["buyer_account"][0], o["buyer_account"][1]],
		"target_fleet_id": o["target_fleet_id"],
		"capex_bucket_fleet_id": o["capex_bucket_fleet_id"],
		"ship_type_id": o["ship_type_id"],
		"status": o["status"],
		"prepaid_price_raw": o["prepaid_price_raw"],
		"spent_material_cost_raw": o["spent_material_cost_raw"],
		"ordnance_outsourcing_cost_raw": o["ordnance_outsourcing_cost_raw"],
		"total_build_days": o["total_build_days"],
		"remaining_build_days": o["remaining_build_days"],
		"created_day": o["created_day"],
		"created_tick": o["created_tick"],
		"created_seq": o["created_seq"],
		"activated_day": o["activated_day"],
		"materials_ready_day": o["materials_ready_day"],
		"started_building_day": o["started_building_day"],
		"ready_day": o["ready_day"],
		"claimed_day": o["claimed_day"],
		"cancelled_day": o["cancelled_day"],
		"physical_required_raw": (o["physical_required_raw"] as Dictionary).duplicate(true),
		"physical_received_raw": (o["physical_received_raw"] as Dictionary).duplicate(true),
		"physical_direct_buy_raw": (o["physical_direct_buy_raw"] as Dictionary).duplicate(true),
		"physical_buy_order_raw": (o["physical_buy_order_raw"] as Dictionary).duplicate(true),
		"buy_order_ids_by_good": (o["buy_order_ids_by_good"] as Dictionary).duplicate(true),
		"has_escalated_buy_order": o["has_escalated_buy_order"],
		"ready_for_slipway_seq": o["ready_for_slipway_seq"],
		"claimed_ship_id": o["claimed_ship_id"],
		"claimed_fleet_id": o["claimed_fleet_id"],
	}


static func _cancel_receipt_json(r: Dictionary) -> Dictionary:
	return {
		"order_id": r["order_id"],
		"port_id": r["port_id"],
		"buyer_account": [r["buyer_account"][0], r["buyer_account"][1]],
		"prepaid_price_raw": r["prepaid_price_raw"],
		"spent_material_cost_raw": r["spent_material_cost_raw"],
		"refund_amount_raw": r["refund_amount_raw"],
		"sunk_loss_amount_raw": r["sunk_loss_amount_raw"],
		"cancelled_buy_order_ids": Array(r["cancelled_buy_order_ids"]),
		"cancelled_day": r["cancelled_day"],
	}


static func _claim_receipt_json(r: Dictionary) -> Dictionary:
	return {
		"order_id": r["order_id"],
		"port_id": r["port_id"],
		"buyer_account": [r["buyer_account"][0], r["buyer_account"][1]],
		"ship_id": r["ship_id"],
		"ship_type_id": r["ship_type_id"],
		"fleet_id": r["fleet_id"],
		"created_new_fleet": r["created_new_fleet"],
		"crew_assigned": r["crew_assigned"],
		"claimed_day": r["claimed_day"],
	}


static func _tel_json(t: Dictionary) -> Dictionary:
	var max_esc: Variant = t["max_escalation_multiplier_reached"]
	return {
		"stage0_seek_days": (t["stage0_seek_days"] as Array).duplicate(true),
		"stage1_gather_days": (t["stage1_gather_days"] as Array).duplicate(true),
		"stage2_slipway_wait_days": (t["stage2_slipway_wait_days"] as Array).duplicate(true),
		"stage3_build_days": (t["stage3_build_days"] as Array).duplicate(true),
		"stage4_pickup_days": (t["stage4_pickup_days"] as Array).duplicate(true),
		"orders_placed_by_port": (t["orders_placed_by_port"] as Dictionary).duplicate(true),
		"orders_completed_by_port": (t["orders_completed_by_port"] as Dictionary).duplicate(true),
		"orders_claimed_by_port": (t["orders_claimed_by_port"] as Dictionary).duplicate(true),
		"orders_cancelled_by_port": (t["orders_cancelled_by_port"] as Dictionary).duplicate(true),
		"slot_full_rejections_by_port": (t["slot_full_rejections_by_port"] as Dictionary).duplicate(true),
		"slipway_occupied_days_by_port": (t["slipway_occupied_days_by_port"] as Dictionary).duplicate(true),
		"slipway_capacity_days_by_port": (t["slipway_capacity_days_by_port"] as Dictionary).duplicate(true),
		"revenue_by_port_raw": (t["revenue_by_port_raw"] as Dictionary).duplicate(true),
		"cogs_by_port_raw": (t["cogs_by_port_raw"] as Dictionary).duplicate(true),
		"ordnance_cost_by_port_raw": (t["ordnance_cost_by_port_raw"] as Dictionary).duplicate(true),
		"refunds_by_port_raw": (t["refunds_by_port_raw"] as Dictionary).duplicate(true),
		"direct_buy_by_port_good_raw": (t["direct_buy_by_port_good_raw"] as Dictionary).duplicate(true),
		"buy_order_by_port_good_raw": (t["buy_order_by_port_good_raw"] as Dictionary).duplicate(true),
		"demanded_by_good_raw": (t["demanded_by_good_raw"] as Dictionary).duplicate(true),
		"direct_buy_by_good_raw": (t["direct_buy_by_good_raw"] as Dictionary).duplicate(true),
		"buy_order_by_good_raw": (t["buy_order_by_good_raw"] as Dictionary).duplicate(true),
		"illegal_shipbuilding_violation_count": t["illegal_shipbuilding_violation_count"],
		"escalated_orders_count": t["escalated_orders_count"],
		"max_escalation_multiplier_reached": null if max_esc == null else _bf_pair(max_esc as Array),
		"total_prepaid_raw": t["total_prepaid_raw"],
		"total_refunded_raw": t["total_refunded_raw"],
		"total_ordnance_outflow_raw": t["total_ordnance_outflow_raw"],
		"total_direct_buy_outflow_raw": t["total_direct_buy_outflow_raw"],
		"total_buy_order_outflow_raw": t["total_buy_order_outflow_raw"],
		"total_margin_split_outflow_raw": t["total_margin_split_outflow_raw"],
		"dockyard_wallet_expected_net_raw": t["dockyard_wallet_expected_net_raw"],
	}


static func _setup_world_base(
		cons_map: Dictionary,
		pm: Pricing,
		ship_types: Dictionary,
		money_scale: int,
		qty_scale: int,
		hull_scale: int,
		init_qz_stocks: Dictionary,
		init_nh_stocks: Dictionary) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	for row in [
		[["city", "quanzhou"], 200000],
		[["city_treasury", "quanzhou_treasury"], 10000],
		[["dockyard", "quanzhou_dockyard"], 50000],
		[["city", "naha"], 100000],
		[["city_treasury", "naha_treasury"], 5000],
		[["dockyard", "naha_dockyard"], 50000],
		[["gov", "ming"], 0],
		[["player", "p1"], 500000],
		[["trader", "t1"], 500000],
		[["trader", "t_carrier"], 100000],
	]:
		var r: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(r[0]), r[1], int(row[1]) * money_scale)

	var spec_dict: Dictionary = {}
	for sg in SPECIALTY_GOODS:
		spec_dict[sg] = true
	var cities: Dictionary = {}
	for pair in [["quanzhou", init_qz_stocks], ["naha", init_nh_stocks]]:
		var pid: String = pair[0]
		var stocks: Dictionary = pair[1]
		var wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, pid, pid, qty_scale, money_scale)
		for gid in stocks:
			var whole: int = int(stocks[gid])
			if whole > 0:
				wh.initialize_cold_start(gid, whole * qty_scale, whole * 20 * money_scale)
		var mkt: Market = Market.create(
			pid,
			led,
			_acct_idx(led, ["city", pid]),
			_acct_idx(led, ["city_treasury", "%s_treasury" % pid]),
			_acct_idx(led, ["gov", "ming"]),
			wh,
			pm,
			IntFrac.make(1, 20),
			cons_map,
			spec_dict,
			null,
			IntFrac.one())
		var book: BuyOrders = BuyOrders.create(pid, qty_scale)
		var gathering_goods: Dictionary = {}
		cities[pid] = {
			"city_id": pid,
			"market": mkt,
			"city_warehouse": wh,
			"buy_order_book": book,
			"gathering_goods": gathering_goods,
			"has_gathering_city_construction_for_good": func(gid: String) -> bool:
				return gathering_goods.has(gid),
		}

	var chart: SeaChart = _make_chart()
	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	var shallow_ship: String = _pick_ship_for(ship_types, Fleet.DRAFT_SHALLOW, null, {}, {})
	var sh_p1: Dictionary = Fleet.make_ship("sh_p1_init", ship_types[shallow_ship], null, hull_scale)["ship"]
	reg.create_fleet("fl_p1", _acct_idx(led, ["player", "p1"]), ["player", "p1"], "quanzhou", [sh_p1], chart, 0)
	var sh_c1: Dictionary = Fleet.make_ship("sh_car_1", ship_types[shallow_ship], null, hull_scale)["ship"]
	var sh_c2: Dictionary = Fleet.make_ship("sh_car_2", ship_types[shallow_ship], null, hull_scale)["ship"]
	reg.create_fleet("fl_carrier", _acct_idx(led, ["trader", "t_carrier"]), ["trader", "t_carrier"], "quanzhou", [sh_c1, sh_c2], chart, 0)

	return {
		"ledger": led,
		"fleet_registry": reg,
		"sea_chart": chart,
		"hull_scale": hull_scale,
		"harbor_depths": {"quanzhou": HarborLighterage.DEPTH_DEEP, "naha": HarborLighterage.DEPTH_SHALLOW},
		"cities": cities,
		"active_round_index": 1,
		"current_tick": 0,
	}


static func _make_fac(pid: String, tier: String, regions: Array, px_mult: Variant = "1", sp_mult: Variant = "1", splits: Array = [0, 0, 0, 1]) -> Dictionary:
	return Shipbuilding.make_facility({
		"port_id": pid,
		"tier": tier,
		"shipyard_regions": regions,
		"owner_account": ["dockyard", "%s_dockyard" % pid],
		"city_treasury_account": ["city_treasury", "%s_treasury" % pid],
		"gov_account": ["gov", "ming"],
		"price_multiplier": px_mult,
		"speed_multiplier": sp_mult,
		"city_share": splits[0],
		"gov_share": splits[1],
		"mars_share": splits[2],
		"dockyard_share": splits[3],
	})["facility"]


static func _deliver_to_sb_order(
		book: BuyOrders,
		bo_id: String,
		fleet: Fleet.FleetInstance,
		mkt: Market,
		day: int,
		qty_raw: int,
		mgr: Shipbuilding,
		world_ctx: Dictionary,
		consumed_total: Dictionary) -> Array:
	var cb_events: Array = []
	var sb_cb: Callable = func(oid: String, g: String, q_r: int, g_amt: int) -> Dictionary:
		var r: Dictionary = mgr.receive_buy_order_delivery(oid, g, q_r, g_amt, world_ctx, day)
		if r.get("ok", false):
			consumed_total[g] = int(consumed_total.get(g, 0)) + q_r
			cb_events.append_array(r["accounting_events"])
		return r
	var rcpt: Dictionary = book.execute_fleet_delivery_to_order(
		bo_id, fleet, mkt, day, qty_raw, {}, Callable(), sb_cb)
	return rcpt["accounting_events"]


static func _run_config_and_eligibility(ws: Dictionary, sb_raw: Dictionary, money_scale: int, qty_scale: int, hull_scale: int) -> Dictionary:
	var cfg: Dictionary = ws["cfg"]
	var ship_types: Dictionary = ws["ship_types"]
	var mats: Dictionary = ws["mats"]
	var active_goods: Dictionary = ws["active_goods"]
	var base_prices: Dictionary = ws["base_prices"]

	var errs: Dictionary = {}
	Int128Math.clear_error()
	errs["bad_tier_slipways"] = _err_from(Shipbuilding.make_tier_spec(Shipbuilding.TIER_SMALL, 1, 2))
	var bad_cfg_raw: Dictionary = sb_raw.duplicate(true)
	bad_cfg_raw["buy_order_price_multiplier"] = "2"
	bad_cfg_raw["buy_order_max_price_multiplier"] = "1.5"
	Int128Math.clear_error()
	errs["bad_cfg_max_mult"] = _err_from(Shipbuilding.make_config(bad_cfg_raw))
	Int128Math.clear_error()
	errs["bad_fac_share"] = _err_from(Shipbuilding.make_facility({
		"port_id": "quanzhou", "tier": "medium", "shipyard_regions": ["fujian"],
		"owner_account": ["dockyard", "quanzhou_dockyard"],
		"city_treasury_account": ["city_treasury", "quanzhou_treasury"],
		"gov_account": ["gov", "ming"],
		"price_multiplier": "1", "speed_multiplier": "1",
		"city_share": [1, 2], "gov_share": [1, 2], "mars_share": [1, 4], "dockyard_share": 0,
	}))
	Int128Math.clear_error()
	errs["bad_fac_owner"] = _err_from(Shipbuilding.make_facility({
		"port_id": "quanzhou", "tier": "medium", "shipyard_regions": ["fujian"],
		"owner_account": ["trader", "t1"],
		"city_treasury_account": ["city_treasury", "quanzhou_treasury"],
		"gov_account": ["gov", "ming"],
		"price_multiplier": "1", "speed_multiplier": "1",
		"city_share": 0, "gov_share": 0, "mars_share": 0, "dockyard_share": 1,
	}))

	var fac_qz: Dictionary = _make_fac("quanzhou", "medium", ["fujian", "ming_coastal"], [11, 10], [5, 4], [[1, 5], [1, 10], [1, 10], [3, 5]])
	var fac_nh: Dictionary = _make_fac("naha", "small", ["japan", "ming_coastal", "ryukyu"])
	var mgr_def: Shipbuilding = Shipbuilding.create(
		cfg, {"quanzhou": fac_qz, "naha": fac_nh}, ship_types, mats, active_goods, base_prices, money_scale, qty_scale, hull_scale)

	var strict_raw: Dictionary = sb_raw.duplicate(true)
	strict_raw["enforce_warship_origin_region"] = true
	strict_raw["enforce_trade_ship_origin_region"] = true
	var cfg_strict: Dictionary = Shipbuilding.make_config(strict_raw)["config"]
	var all_active: Dictionary = {}
	for gid in base_prices:
		all_active[gid] = true
	var mgr_all: Shipbuilding = Shipbuilding.create(
		cfg_strict, {"quanzhou": _make_fac("quanzhou", "small", ["fujian", "ming_coastal"])},
		ship_types, mats, all_active, base_prices, money_scale, qty_scale, hull_scale)

	var deep_armed: String = _pick_ship_for(ship_types, Fleet.DRAFT_DEEP, true, mats, active_goods)
	var quotes_def: Dictionary = {}
	var quotes_all: Dictionary = {}
	var st_ids: Array = ship_types.keys()
	st_ids.sort()
	for stid in st_ids:
		quotes_def["quanzhou:%s" % stid] = _quote_json(mgr_def.quote_order("quanzhou", stid, HarborLighterage.DEPTH_DEEP))
		quotes_def["naha:%s" % stid] = _quote_json(mgr_def.quote_order("naha", stid, HarborLighterage.DEPTH_SHALLOW))
		quotes_all["quanzhou:%s" % stid] = _quote_json(mgr_all.quote_order("quanzhou", stid, HarborLighterage.DEPTH_DEEP))

	var unk_elig: Dictionary = mgr_def.check_eligibility("quanzhou", "nonexistent_ship", HarborLighterage.DEPTH_DEEP)
	var up_res: String = mgr_def.upgrade_tier("naha", Shipbuilding.TIER_LARGE)
	Int128Math.clear_error()
	mgr_def.upgrade_tier("naha", Shipbuilding.TIER_SMALL)
	errs["downgrade_tier"] = _err()

	return {
		"errors": errs,
		"deep_armed_ship_id": deep_armed,
		"unknown_ship_elig": [unk_elig["eligible"], unk_elig["reason"]],
		"upgraded_naha_tier": up_res,
		"phys_goods_default": Array(mgr_def.physical_material_good_ids()),
		"phys_goods_all_active": Array(mgr_all.physical_material_good_ids()),
		"inspect_quanzhou": _snapshot_json(mgr_def.inspect_shipyard("quanzhou", HarborLighterage.DEPTH_DEEP)),
		"inspect_naha": _snapshot_json(mgr_def.inspect_shipyard("naha", HarborLighterage.DEPTH_SHALLOW)),
		"quotes_default": quotes_def,
		"quotes_all_active": quotes_all,
	}


static func _run_pending_and_error(ws: Dictionary, sb_raw: Dictionary, cons_map: Dictionary, pm: Pricing, money_scale: int, qty_scale: int, hull_scale: int) -> Dictionary:
	var cfg: Dictionary = ws["cfg"]
	var ship_types: Dictionary = ws["ship_types"]
	var mats: Dictionary = ws["mats"]
	var active_goods: Dictionary = ws["active_goods"]
	var base_prices: Dictionary = ws["base_prices"]

	var wctx: Dictionary = _setup_world_base(cons_map, pm, ship_types, money_scale, qty_scale, hull_scale, {"rice": 100}, {"rice": 100})
	var fac_qz: Dictionary = _make_fac("quanzhou", "medium", ["fujian", "ming_coastal"])
	var fac_nh: Dictionary = _make_fac("naha", "small", ["japan", "ming_coastal", "ryukyu"])
	var conc1_raw: Dictionary = sb_raw.duplicate(true)
	conc1_raw["max_concurrent_orders_per_trader"] = 1
	var cfg_conc1: Dictionary = Shipbuilding.make_config(conc1_raw)["config"]
	var mgr: Shipbuilding = Shipbuilding.create(
		cfg_conc1, {"quanzhou": fac_qz, "naha": fac_nh}, ship_types, mats, active_goods, base_prices, money_scale, qty_scale, hull_scale)

	var off_raw: Dictionary = sb_raw.duplicate(true)
	off_raw["enabled"] = false
	var cfg_off: Dictionary = Shipbuilding.make_config(off_raw)["config"]
	var mgr_off: Shipbuilding = Shipbuilding.create(
		cfg_off, {"quanzhou": fac_qz}, ship_types, mats, active_goods, base_prices, money_scale, qty_scale, hull_scale)

	var shallow_trade: String = _pick_ship_for(ship_types, Fleet.DRAFT_SHALLOW, false, mats, active_goods)
	var deep_trade: String = _pick_ship_for(ship_types, Fleet.DRAFT_DEEP, true, mats, active_goods)
	var p1: Array = ["player", "p1"]
	var t1: Array = ["trader", "t1"]
	var led: Ledger = wctx["ledger"]

	wctx["active_round_index"] = 1
	wctx["current_tick"] = 5
	var p1_before: int = led.balance_of(_acct_idx(led, p1))
	var place_res: Dictionary = mgr.place_order(wctx, "quanzhou", p1, deep_trade, "fl_p1")
	var o_pend: Dictionary = place_res["order"]
	var o_pend_snap: Dictionary = _order_json(o_pend)
	var has_pend_before: bool = mgr.has_pending_orders()
	var slot_before: int = mgr.active_slot_count("quanzhou")

	var errs: Dictionary = {}
	Int128Math.clear_error()
	errs["place_disabled"] = _err_from(mgr_off.place_order(wctx, "quanzhou", p1, shallow_trade))
	Int128Math.clear_error()
	errs["place_bad_buyer"] = _err_from(mgr.place_order(wctx, "quanzhou", ["city", "quanzhou"], shallow_trade))
	Int128Math.clear_error()
	errs["place_unknown_port"] = _err_from(mgr.place_order(wctx, "missing_port", p1, shallow_trade))
	Int128Math.clear_error()
	errs["place_unknown_ship"] = _err_from(mgr.place_order(wctx, "quanzhou", p1, "missing_ship"))
	Int128Math.clear_error()
	errs["place_shallow_deep"] = _err_from(mgr.place_order(wctx, "naha", p1, deep_trade))
	Int128Math.clear_error()
	errs["place_fleet_wrong_owner"] = _err_from(mgr.place_order(wctx, "quanzhou", p1, shallow_trade, "fl_carrier"))
	Int128Math.clear_error()
	errs["place_fleet_cap"] = _err_from(mgr.place_order(wctx, "quanzhou", p1, shallow_trade, "fl_p1", null, false, 1))
	Int128Math.clear_error()
	errs["place_concurrent_trader"] = _err_from(mgr.place_order(wctx, "quanzhou", p1, shallow_trade, null, null, true))
	Int128Math.clear_error()
	errs["cancel_non_player"] = _err_from(mgr.cancel_player_order(wctx, o_pend["order_id"], t1, 1))

	mgr.place_order(wctx, "naha", t1, shallow_trade)
	var o_nh2: Dictionary = mgr.place_order(wctx, "naha", p1, shallow_trade)["order"]
	Int128Math.clear_error()
	errs["place_capacity_full"] = _err_from(mgr.place_order(wctx, "naha", t1, shallow_trade))

	var c_res: Dictionary = mgr.cancel_player_order(wctx, o_pend["order_id"], p1, 1)
	mgr.cancel_player_order(wctx, o_nh2["order_id"], p1, 1)

	return {
		"shallow_ship_id": shallow_trade,
		"deep_ship_id": deep_trade,
		"p1_balance_before": p1_before,
		"order_pending": o_pend_snap,
		"ev_place": place_res["accounting_events"],
		"has_pending_before_cancel": has_pend_before,
		"slot_count_before_cancel": slot_before,
		"errors": errs,
		"cancel_receipt": _cancel_receipt_json(c_res["receipt"]),
		"ev_cancel": c_res["accounting_events"],
		"order_after_cancel": _order_json(mgr.get_order(o_pend["order_id"])),
		"slot_count_after_cancel": mgr.active_slot_count("quanzhou"),
		"p1_balance_after_cancel": led.balance_of(_acct_idx(led, p1)),
		"mars_balance_after_cancel": led.balance_of(Ledger.MARS_POOL_INDEX),
		"telemetry": _tel_json(mgr.telemetry()),
	}


static func _run_full_lifecycle(ws: Dictionary, cons_map: Dictionary, pm: Pricing, money_scale: int, qty_scale: int, hull_scale: int) -> Dictionary:
	var cfg: Dictionary = ws["cfg"]
	var ship_types: Dictionary = ws["ship_types"]
	var mats: Dictionary = ws["mats"]
	var active_goods: Dictionary = ws["active_goods"]
	var base_prices: Dictionary = ws["base_prices"]

	var shallow_ship: String = _pick_ship_for(ship_types, Fleet.DRAFT_SHALLOW, false, mats, active_goods)
	var deep_ship: String = _pick_ship_for(ship_types, Fleet.DRAFT_DEEP, true, mats, active_goods)

	var wctx: Dictionary = _setup_world_base(
		cons_map, pm, ship_types, money_scale, qty_scale, hull_scale,
		{"rice": 100, "timber": 60, "cloth": 30, "tools": 6, "tung_oil": 60, "hemp": 60},
		{"rice": 50})
	var fac_qz: Dictionary = _make_fac("quanzhou", "medium", ["fujian", "ming_coastal"], "1", "1", [[1, 5], [1, 10], [1, 10], [3, 5]])
	var fac_nh: Dictionary = _make_fac("naha", "small", ["japan", "ming_coastal", "ryukyu"])
	var mgr: Shipbuilding = Shipbuilding.create(
		cfg, {"quanzhou": fac_qz, "naha": fac_nh}, ship_types, mats, active_goods, base_prices, money_scale, qty_scale, hull_scale)

	var c_qz: Dictionary = wctx["cities"]["quanzhou"]
	var book_qz: BuyOrders = c_qz["buy_order_book"]
	var mkt_qz: Market = c_qz["market"]
	(c_qz["gathering_goods"] as Dictionary)["timber"] = true
	book_qz.create_order(
		["city", "quanzhou"], BuyOrders.PURPOSE_CONSTRUCTION, "h_city_1", "timber",
		10 * qty_scale, BigFrac.mul(base_prices["timber"], cfg["buy_order_price_multiplier"]),
		0, 1, null, null, null, "housing")

	var p1: Array = ["player", "p1"]
	var t1: Array = ["trader", "t1"]
	wctx["active_round_index"] = 1
	wctx["current_tick"] = 2

	var p_o1: Dictionary = mgr.place_order(wctx, "quanzhou", p1, deep_ship, "fl_p1", 0)
	var o1: Dictionary = p_o1["order"]
	var o1_init_snap: Dictionary = _order_json(o1)
	var p_o2: Dictionary = mgr.place_order(wctx, "quanzhou", p1, deep_ship)
	var o2: Dictionary = p_o2["order"]
	var o2_init_snap: Dictionary = _order_json(o2)
	var p_o3: Dictionary = mgr.place_order(wctx, "quanzhou", t1, shallow_ship)
	var o3: Dictionary = p_o3["order"]
	var o3_init_snap: Dictionary = _order_json(o3)

	var ev_place_3: Array = []
	ev_place_3.append_array(p_o1["accounting_events"])
	ev_place_3.append_array(p_o2["accounting_events"])
	ev_place_3.append_array(p_o3["accounting_events"])

	var act_res: Dictionary = mgr.activate_pending_orders(wctx, 1, 2)
	var settle_d1: Dictionary = {
		"inventory_conservation": [{
			"warehouse_id": ["city", "quanzhou", "quanzhou"],
			"good_id": "tools",
			"new_output": 1 * qty_scale,
		}],
	}
	var today_out_qz: Dictionary = Shipbuilding.extract_today_new_output_from_settlement(settle_d1, "quanzhou", "quanzhou")
	wctx["current_tick"] = 24
	var d1_s95: Dictionary = mgr.run_daily_settlement_step(wctx, 1, {"quanzhou": today_out_qz})
	var o1_tools_after_d1_yield: int = Shipbuilding.order_remaining_material_raw(o1, "tools")

	var fl_car: Fleet.FleetInstance = (wctx["fleet_registry"] as Fleet.FleetRegistry).get_fleet("fl_carrier")
	for gid in ["timber", "cloth", "tools", "tung_oil", "hemp"]:
		fl_car.cargo_hold.deposit_with_total_cost(gid, 500 * qty_scale, 500 * 20 * money_scale, 0)

	var dummy_cons: Dictionary = {}
	wctx["active_round_index"] = 2
	wctx["current_tick"] = 26
	var ev_deliver_o2_o3: Array = []
	for ord_obj in [o2, o3]:
		var g_keys: Array = (ord_obj["physical_required_raw"] as Dictionary).keys()
		g_keys.sort()
		for gid in g_keys:
			var rem: int = Shipbuilding.order_remaining_material_raw(ord_obj, gid)
			var bo_map: Dictionary = ord_obj["buy_order_ids_by_good"]
			if rem > 0 and bo_map.has(gid):
				ev_deliver_o2_o3.append_array(_deliver_to_sb_order(
					book_qz, String(bo_map[gid]), fl_car, mkt_qz, 2, rem, mgr, wctx, dummy_cons))

	var ev_deliver_o1_nontimber: Array = []
	var o1_keys: Array = (o1["physical_required_raw"] as Dictionary).keys()
	o1_keys.sort()
	for gid in o1_keys:
		if gid == "timber":
			continue
		var rem1: int = Shipbuilding.order_remaining_material_raw(o1, gid)
		var bo_map1: Dictionary = o1["buy_order_ids_by_good"]
		if rem1 > 0 and bo_map1.has(gid):
			ev_deliver_o1_nontimber.append_array(_deliver_to_sb_order(
				book_qz, String(bo_map1[gid]), fl_car, mkt_qz, 2, rem1, mgr, wctx, dummy_cons))

	var escalation_trace: Dictionary = {}
	var day_events_trace: Dictionary = {}
	for d in range(2, 24):
		wctx["active_round_index"] = d
		wctx["current_tick"] = d * 24
		var step_res: Dictionary = mgr.run_daily_settlement_step(wctx, d, {})
		var d_evs: Array = step_res["accounting_events"]
		if d == 15 or d == 16 or d == 18 or d == 23:
			var bo_o1_t: Dictionary = book_qz.get_order(String((o1["buy_order_ids_by_good"] as Dictionary)["timber"]))
			var bo_const_t: Dictionary = book_qz.get_order("pbo_quanzhou_000001")
			escalation_trace[str(d)] = {
				"o1_timber_max_px": _bf_pair(bo_o1_t["max_unit_price"]),
				"const_timber_max_px": _bf_pair(bo_const_t["max_unit_price"]),
				"o2_status": o2["status"],
				"o3_status": o3["status"],
				"o3_ready_day": o3["ready_day"],
			}
		if not d_evs.is_empty():
			day_events_trace[str(d)] = d_evs

	wctx["active_round_index"] = 24
	wctx["current_tick"] = 24 * 24 + 5
	(c_qz["gathering_goods"] as Dictionary).clear()
	var bo_o1_t_id: String = String((o1["buy_order_ids_by_good"] as Dictionary)["timber"])
	var rem_t: int = Shipbuilding.order_remaining_material_raw(o1, "timber")
	var ev_o1_enter_building: Array = _deliver_to_sb_order(
		book_qz, bo_o1_t_id, fl_car, mkt_qz, 24, rem_t, mgr, wctx, dummy_cons)

	Int128Math.clear_error()
	var cancel_building_error: String = _err_from(mgr.cancel_player_order(wctx, o1["order_id"], p1, 24))

	var finish_evs: Array = []
	var cur_d: int = 24
	while o1["status"] != Shipbuilding.STATUS_READY_FOR_PICKUP or o2["status"] != Shipbuilding.STATUS_READY_FOR_PICKUP:
		wctx["active_round_index"] = cur_d
		wctx["current_tick"] = cur_d * 24 + 24
		var fr: Dictionary = mgr.run_daily_settlement_step(wctx, cur_d, {})
		finish_evs.append_array(fr["accounting_events"])
		cur_d += 1

	var snap_after_ready: Dictionary = _snapshot_json(mgr.inspect_shipyard("quanzhou", HarborLighterage.DEPTH_DEEP))

	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var chart: SeaChart = wctx["sea_chart"]
	var led: Ledger = wctx["ledger"]
	var p1_idx: int = _acct_idx(led, p1)
	var fl_sail: Fleet.FleetInstance = reg.create_fleet(
		"fl_p1_sail", p1_idx, p1, "quanzhou", [Fleet.make_ship("sh_p1_s", ship_types[shallow_ship], null, hull_scale)["ship"]], chart, 0)["fleet"]
	var voy: Dictionary = SeaChart.voyage_start(chart.shortest_route("quanzhou", "naha")["route"], cur_d * 24, fl_sail.speed_cells_per_tick, 1)["state"]
	fl_sail.start_voyage(voy)
	reg.create_fleet("fl_p1_nh", p1_idx, p1, "naha", [Fleet.make_ship("sh_p1_nh", ship_types[shallow_ship], null, hull_scale)["ship"]], chart, 0)
	var fl_rep: Fleet.FleetInstance = reg.create_fleet(
		"fl_p1_rep", p1_idx, p1, "quanzhou", [Fleet.make_ship("sh_p1_rep", ship_types[shallow_ship], null, hull_scale)["ship"]], chart, 0)["fleet"]
	fl_rep.set_dock_timing_state(0, cur_d * 24 + 50, 0)

	var claim_errors: Dictionary = {}
	Int128Math.clear_error()
	claim_errors["claim_wrong_owner"] = _err_from(mgr.claim_order(wctx, o1["order_id"], p1, cur_d, cur_d * 24 + 1, "fl_carrier"))
	Int128Math.clear_error()
	claim_errors["claim_not_docked"] = _err_from(mgr.claim_order(wctx, o1["order_id"], p1, cur_d, cur_d * 24 + 1, "fl_p1_sail"))
	Int128Math.clear_error()
	claim_errors["claim_wrong_port"] = _err_from(mgr.claim_order(wctx, o1["order_id"], p1, cur_d, cur_d * 24 + 1, "fl_p1_nh"))
	Int128Math.clear_error()
	claim_errors["claim_repairing"] = _err_from(mgr.claim_order(wctx, o1["order_id"], p1, cur_d, cur_d * 24 + 1, "fl_p1_rep"))

	var c_o1: Dictionary = mgr.claim_order(wctx, o1["order_id"], p1, cur_d, cur_d * 24 + 1, "fl_p1")
	var c_o2: Dictionary = mgr.claim_order(wctx, o2["order_id"], p1, cur_d, cur_d * 24 + 1, null, "fl_p1_new", "quanzhou")

	var fl_p1_sids: Array = []
	for s in reg.get_fleet("fl_p1").ships:
		fl_p1_sids.append(s["ship_id"])
	var fl_p1_new_sids: Array = []
	for s2 in reg.get_fleet("fl_p1_new").ships:
		fl_p1_new_sids.append(s2["ship_id"])

	# 追價先轉貨幣進位（round-before-ceiling）驗證
	var custom_bp: Dictionary = base_prices.duplicate()
	custom_bp["timber"] = BigFrac.make_ints(31, 3)
	var wctx_esc: Dictionary = _setup_world_base(cons_map, pm, ship_types, money_scale, qty_scale, hull_scale, {"rice": 100}, {"rice": 100})
	var mgr_esc: Shipbuilding = Shipbuilding.create(
		cfg, {"quanzhou": _make_fac("quanzhou", "small", ["fujian", "ming_coastal"])},
		ship_types, mats, active_goods, custom_bp, money_scale, qty_scale, hull_scale)
	wctx_esc["active_round_index"] = 1
	wctx_esc["current_tick"] = 2
	var o_esc: Dictionary = mgr_esc.place_order(wctx_esc, "quanzhou", p1, shallow_ship)["order"]
	mgr_esc.activate_pending_orders(wctx_esc, 1, 2)
	wctx_esc["active_round_index"] = 16
	wctx_esc["current_tick"] = 16 * 24
	mgr_esc.run_daily_settlement_step(wctx_esc, 16, {})
	var esc_book: BuyOrders = wctx_esc["cities"]["quanzhou"]["buy_order_book"]
	var bo_esc_16: Dictionary = esc_book.get_order(String((o_esc["buy_order_ids_by_good"] as Dictionary)["timber"]))
	wctx_esc["active_round_index"] = 51
	wctx_esc["current_tick"] = 51 * 24
	mgr_esc.run_daily_settlement_step(wctx_esc, 51, {})
	var bo_esc_51: Dictionary = esc_book.get_order(String((o_esc["buy_order_ids_by_good"] as Dictionary)["timber"]))

	return {
		"shallow_ship_id": shallow_ship,
		"deep_ship_id": deep_ship,
		"o1_init": o1_init_snap,
		"o2_init": o2_init_snap,
		"o3_init": o3_init_snap,
		"ev_place_3": ev_place_3,
		"activated_ids": act_res["activated_order_ids"],
		"ev_activate": act_res["accounting_events"],
		"consumed_activate": (act_res["shipbuilding_consumed_delta"] as Dictionary).duplicate(true),
		"o1_tools_after_d1_yield": o1_tools_after_d1_yield,
		"ev_day1_s95": d1_s95["accounting_events"],
		"ev_deliver_o2_o3": ev_deliver_o2_o3,
		"ev_deliver_o1_nontimber": ev_deliver_o1_nontimber,
		"escalation_trace": escalation_trace,
		"day_events_trace": day_events_trace,
		"ev_o1_enter_building": ev_o1_enter_building,
		"cancel_building_error": cancel_building_error,
		"finish_day": cur_d,
		"finish_evs": finish_evs,
		"snap_after_ready": snap_after_ready,
		"claim_errors": claim_errors,
		"claim_o1": _claim_receipt_json(c_o1["receipt"]),
		"ev_claim_o1": c_o1["accounting_events"],
		"claim_o2": _claim_receipt_json(c_o2["receipt"]),
		"ev_claim_o2": c_o2["accounting_events"],
		"o1_final": _order_json(o1),
		"o2_final": _order_json(o2),
		"o3_final": _order_json(o3),
		"fl_p1_ship_ids": fl_p1_sids,
		"fl_p1_new_ship_ids": fl_p1_new_sids,
		"round_before_ceiling_proof": {
			"day16_timber_max_px": _bf_pair(bo_esc_16["max_unit_price"]),
			"day51_timber_max_px": _bf_pair(bo_esc_51["max_unit_price"]),
		},
		"balances_after": {
			"p1": led.balance_of(p1_idx),
			"dockyard_qz": led.balance_of(_acct_idx(led, ["dockyard", "quanzhou_dockyard"])),
			"treasury_qz": led.balance_of(_acct_idx(led, ["city_treasury", "quanzhou_treasury"])),
			"gov": led.balance_of(_acct_idx(led, ["gov", "ming"])),
			"mars": led.balance_of(Ledger.MARS_POOL_INDEX),
		},
		"telemetry": _tel_json(mgr.telemetry()),
	}


static func _merge_consumed(acc: Dictionary, delta: Dictionary) -> void:
	for gid in delta:
		acc[gid] = int(acc.get(gid, 0)) + int(delta[gid])


static func _run_cancel_and_conservation(ws: Dictionary, cons_map: Dictionary, pm: Pricing, money_scale: int, qty_scale: int, hull_scale: int, fails: Array) -> Dictionary:
	var cfg: Dictionary = ws["cfg"]
	var ship_types: Dictionary = ws["ship_types"]
	var mats: Dictionary = ws["mats"]
	var active_goods: Dictionary = ws["active_goods"]
	var base_prices: Dictionary = ws["base_prices"]

	var shallow_ship: String = _pick_ship_for(ship_types, Fleet.DRAFT_SHALLOW, false, mats, active_goods)
	var wctx: Dictionary = _setup_world_base(cons_map, pm, ship_types, money_scale, qty_scale, hull_scale, {"rice": 100, "timber": 30}, {"rice": 100})
	var fac_qz: Dictionary = _make_fac("quanzhou", "large", ["fujian", "ming_coastal"])
	var mgr: Shipbuilding = Shipbuilding.create(
		cfg, {"quanzhou": fac_qz}, ship_types, mats, active_goods, base_prices, money_scale, qty_scale, hull_scale)

	var c_qz: Dictionary = wctx["cities"]["quanzhou"]
	var c_nh: Dictionary = wctx["cities"]["naha"]
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var fl_car: Fleet.FleetInstance = reg.get_fleet("fl_carrier")
	fl_car.cargo_hold.deposit_with_total_cost("hemp", 10 * qty_scale, 120 * money_scale, 0)

	var whs: Array = [c_qz["city_warehouse"], c_nh["city_warehouse"]]
	var all_fleets: Array = reg.list_fleets()
	var before_totals: Dictionary = Fleet.snapshot_global_goods(whs, all_fleets, qty_scale)["totals"]

	var p1: Array = ["player", "p1"]
	var led: Ledger = wctx["ledger"]
	var dock_idx: int = _acct_idx(led, ["dockyard", "quanzhou_dockyard"])
	var dock_init: int = led.balance_of(dock_idx)

	var sb_consumed: Dictionary = {}
	wctx["active_round_index"] = 1
	wctx["current_tick"] = 2
	var p_a: Dictionary = mgr.place_order(wctx, "quanzhou", p1, shallow_ship, "fl_p1")
	var o_a: Dictionary = p_a["order"]
	var act_a: Dictionary = mgr.activate_pending_orders(wctx, 1, 2)
	var ev_a_act: Array = []
	ev_a_act.append_array(p_a["accounting_events"])
	ev_a_act.append_array(act_a["accounting_events"])
	_merge_consumed(sb_consumed, act_a["shipbuilding_consumed_delta"])

	var mkt_qz: Market = c_qz["market"]
	var book_qz: BuyOrders = c_qz["buy_order_book"]
	var bo_hemp_id: String = String((o_a["buy_order_ids_by_good"] as Dictionary)["hemp"])
	var ev_a_deliv: Array = _deliver_to_sb_order(
		book_qz, bo_hemp_id, fl_car, mkt_qz, 1, 5 * qty_scale, mgr, wctx, sb_consumed)
	var cancel_a: Dictionary = mgr.cancel_player_order(wctx, o_a["order_id"], p1, 1)

	var fac_cheap: Dictionary = _make_fac("quanzhou", "large", ["fujian", "ming_coastal"], [1, 50])
	var mgr_b: Shipbuilding = Shipbuilding.create(
		cfg, {"quanzhou": fac_cheap}, ship_types, mats, active_goods, base_prices, money_scale, qty_scale, hull_scale)
	(c_qz["city_warehouse"] as Warehouse).deposit_with_total_cost("timber", 40 * qty_scale, 400 * money_scale)
	var add_timber_raw: int = 40 * qty_scale
	wctx["active_round_index"] = 2
	wctx["current_tick"] = 30
	var p_b: Dictionary = mgr_b.place_order(wctx, "quanzhou", p1, shallow_ship)
	var o_b: Dictionary = p_b["order"]
	var act_b: Dictionary = mgr_b.activate_pending_orders(wctx, 2, 30)
	var ev_b_act: Array = []
	ev_b_act.append_array(p_b["accounting_events"])
	ev_b_act.append_array(act_b["accounting_events"])
	_merge_consumed(sb_consumed, act_b["shipbuilding_consumed_delta"])
	var cancel_b: Dictionary = mgr_b.cancel_player_order(wctx, o_b["order_id"], p1, 2)

	var after_totals: Dictionary = Fleet.snapshot_global_goods(whs, all_fleets, qty_scale)["totals"]
	var cons_check: Dictionary = Fleet.verify_global_goods_conservation(
		before_totals, after_totals, qty_scale, {"timber": add_timber_raw}, {}, {}, {}, sb_consumed)
	if not cons_check.get("ok", false):
		fails.append("造船全球貨物守恆檢核失敗：%s" % str(cons_check))

	var dock_actual_net: int = led.balance_of(dock_idx) - dock_init
	var dock_expected_net: int = int(mgr.telemetry()["dockyard_wallet_expected_net_raw"]) + int(mgr_b.telemetry()["dockyard_wallet_expected_net_raw"])

	return {
		"shallow_ship_id": shallow_ship,
		"ev_a_act": ev_a_act,
		"ev_a_deliv": ev_a_deliv,
		"cancel_a_receipt": _cancel_receipt_json(cancel_a["receipt"]),
		"ev_a_cancel": cancel_a["accounting_events"],
		"book_empty_after_a": book_qz.is_empty(),
		"ev_b_act": ev_b_act,
		"cancel_b_receipt": _cancel_receipt_json(cancel_b["receipt"]),
		"ev_b_cancel": cancel_b["accounting_events"],
		"before_totals": before_totals,
		"after_totals": after_totals,
		"produced_raw": {"timber": add_timber_raw},
		"shipbuilding_consumed_raw": sb_consumed,
		"dockyard_actual_net_raw": dock_actual_net,
		"dockyard_expected_net_raw": dock_expected_net,
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var money_scale: int = g["money_scale"]
	var qty_scale: int = g["qty_scale"]
	var hull_scale: int = g["hull_scale"]
	var ws: Dictionary = _build_world_specs()
	var pm: Pricing = _build_price_model(qty_scale, fails)
	var cons_map: Dictionary = _parse_cons_map(g["daily_consumption"])
	var sb_raw: Dictionary = _load_json(RULES_FILE)["shipbuilding"]

	return {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"money_scale": money_scale,
		"qty_scale": qty_scale,
		"hull_scale": hull_scale,
		"shipbuilding_rules": sb_raw,
		"daily_consumption": g["daily_consumption"].duplicate(true),
		"config_facility_and_eligibility": _run_config_and_eligibility(ws, sb_raw, money_scale, qty_scale, hull_scale),
		"pending_and_same_tick_cancel": _run_pending_and_error(ws, sb_raw, cons_map, pm, money_scale, qty_scale, hull_scale),
		"full_lifecycle_step95_escalation_and_claim": _run_full_lifecycle(ws, cons_map, pm, money_scale, qty_scale, hull_scale),
		"mid_gathering_partial_cancel_and_conservation": _run_cancel_and_conservation(ws, cons_map, pm, money_scale, qty_scale, hull_scale, fails),
	}
