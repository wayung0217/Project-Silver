extends RefCounted
## M3B fleet 黃金檔重算（1:1 驗證 cargo_hold.gd ＋ fleet.gd ＋ M3A 駁船／修船橋接）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const SHIPS_FILE: String = "ships.json"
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


static func _fp(f: PackedInt64Array) -> Array:
	return [f[0], f[1]]


static func _ship_type_json(st: Dictionary) -> Dictionary:
	return {
		"ship_type_id": st["ship_type_id"],
		"speed_cells_per_tick": _fp(st["speed_cells_per_tick"]),
		"cargo_capacity": _fp(st["cargo_capacity"]),
		"crew_wage_per_day": _fp(st["crew_wage_per_day"]),
		"min_crew": st["min_crew"],
		"standard_crew": st["standard_crew"],
		"max_crew": st["max_crew"],
		"sailor_wage_per_day": null if st["sailor_wage_per_day"] == null else _fp(st["sailor_wage_per_day"]),
		"max_hull": _fp(st["max_hull"]),
		"base_wear_rate_per_sailing_day": _fp(st["base_wear_rate_per_sailing_day"]),
		"rough_sea_wear_factor": _fp(st["rough_sea_wear_factor"]),
		"base_price": _fp(st["base_price"]),
		"ship_role": st["ship_role"],
		"buildable": st["buildable"],
		"capturable": st["capturable"],
		"draft_class": st["draft_class"],
		"cannons": st["cannons"],
		"deterrence_rating": _fp(st["deterrence_rating"]),
		"boarding_mult": _fp(st["boarding_mult"]),
		"anti_boarding": st["anti_boarding"],
		"origin_region": st["origin_region"],
		"repair_cost_multiplier": _fp(st["repair_cost_multiplier"]),
		"reference_price": _fp(st["reference_price"]),
		"build_days": st["build_days"],
		"effective_reference_price": _fp(st["effective_reference_price"]),
		"is_ai_trade_ship": st["is_ai_trade_ship"],
		"is_deep_draft": st["is_deep_draft"],
	}


static func _ship_json(sh: Dictionary) -> Dictionary:
	return {
		"ship_id": sh["ship_id"],
		"ship_type_id": sh["ship_type_id"],
		"crew_count": sh["crew_count"],
		"hull_scale": sh["hull_scale"],
		"current_hull_raw": sh["current_hull_raw"],
		"max_hull_raw": sh["max_hull_raw"],
		"hull_ratio": _fp(sh["hull_ratio"]),
		"current_hull": _fp(sh["current_hull"]),
		"daily_crew_wage": _fp(sh["daily_crew_wage"]),
	}


static func _fleet_snapshot(fl: Fleet.FleetInstance, hull_cfg: Variant = null) -> Dictionary:
	var slots: Dictionary = {}
	var lot_ages: Dictionary = {}
	for gid in fl.cargo_hold.list_goods():
		var sl: PackedInt64Array = fl.cargo_hold.slot_of(gid)
		slots[gid] = [sl[0], sl[1], sl[2]]
		var age: Variant = fl.cargo_hold.lot_age_of(gid)
		if age != null:
			var ap: PackedInt64Array = age
			lot_ages[gid] = [ap[0], ap[1]]
	var voy_snap: Variant = null
	if fl.voyage != null:
		var v: Dictionary = fl.voyage
		voy_snap = {
			"origin": v["route"]["origin"],
			"destination": v["route"]["destination"],
			"departed_tick": v["departed_tick"],
			"speed": _fp(v["speed"]),
			"remaining_total": _fp(v["remaining_total"]),
			"eta": v["eta"],
		}
	var out_ships: Array = []
	for sh in fl.ships:
		out_ships.append(_ship_json(sh))
	return {
		"fleet_id": fl.fleet_id,
		"owner_account": [fl.owner_account_ref[0], fl.owner_account_ref[1]],
		"status": fl.status,
		"current_port_id": fl.current_port_id,
		"arrived_tick": fl.arrived_tick,
		"home_port_id": fl.home_port_id,
		"repair_complete_tick": fl.repair_complete_tick,
		"min_depart_tick_floor": fl.min_depart_tick_floor,
		"ships": out_ships,
		"min_hull_ratio": _fp(fl.min_hull_ratio),
		"has_deep_draft_ship": fl.has_deep_draft_ship,
		"deep_draft_cargo_capacity": _fp(fl.deep_draft_cargo_capacity),
		"speed_cells_per_tick": _fp(fl.speed_cells_per_tick),
		"effective_speed_cells_per_tick": _fp(fl.effective_speed_cells_per_tick(hull_cfg)),
		"total_cargo_capacity": _fp(fl.total_cargo_capacity),
		"crew_wage_per_day": _fp(fl.crew_wage_per_day),
		"total_crew": fl.total_crew,
		"voyage": voy_snap,
		"cargo_slots": slots,
		"lot_ages": lot_ages,
		"total_ex_tax_value_raw": fl.cargo_hold.total_ex_tax_inventory_value_raw(),
	}


static func _load_real_ship_types(fails: Array) -> Dictionary:
	var rules: Dictionary = _load_json(RULES_FILE)
	var sailor_wage: PackedInt64Array = _dec(rules["shipping"]["sailor_wage_per_day"])
	var ships_arr: Array = _load_json(SHIPS_FILE)["ship_types"]
	var out: Dictionary = {}
	for entry in ships_arr:
		var res: Dictionary = Fleet.make_ship_type_from_data(entry, sailor_wage)
		if not res["ok"]:
			fails.append("載入船型 %s 失敗：%s" % [entry.get("ship_type_id", "?"), res["error"]])
			continue
		out[res["ship_type"]["ship_type_id"]] = res["ship_type"]
	return out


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


static func _run_ship_type_cases(gc: Dictionary, real_specs: Dictionary) -> Dictionary:
	var ids: Array = real_specs.keys()
	ids.sort()
	var real_out: Array = []
	for sid in ids:
		real_out.append({
			"ship_type_id": sid,
			"result": {"ok": true, "ship_type": _ship_type_json(real_specs[sid])},
		})
	var syn_out: Array = []
	for c in gc["synthetic"]:
		var res: Dictionary = Fleet.make_ship_type(c["spec"])
		var r_out: Dictionary
		if res["ok"]:
			r_out = {"ok": true, "ship_type": _ship_type_json(res["ship_type"])}
		else:
			r_out = {"ok": false, "error": res["error"]}
		syn_out.append({"name": c["name"], "spec": c["spec"].duplicate(true), "result": r_out})
	return {
		"sailor_wage_per_day": gc["sailor_wage_per_day"].duplicate(true),
		"real_ship_types": real_out,
		"synthetic": syn_out,
	}


static func _run_ship_cases(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		var st_res: Dictionary = Fleet.make_ship_type(c["ship_type"])
		var p: Dictionary = c["params"]
		var sh_res: Dictionary = Fleet.make_ship(
			p["ship_id"], st_res["ship_type"], p["crew_count"], p["hull_scale"], p["current_hull_raw"])
		var r_out: Dictionary
		if sh_res["ok"]:
			r_out = {"ok": true, "ship": _ship_json(sh_res["ship"])}
		else:
			r_out = {"ok": false, "error": sh_res["error"]}
		out.append({
			"name": c["name"],
			"ship_type": c["ship_type"].duplicate(true),
			"params": p.duplicate(true),
			"result": r_out,
		})
	return out


static func _run_cargo_hold_cases(gc: Dictionary) -> Dictionary:
	var ch: CargoHold = CargoHold.new(gc["qty_scale"], gc["money_scale"])
	var per_spaces: Dictionary = {}
	for k in gc["per_good_spaces"]:
		var p: Array = gc["per_good_spaces"][k]
		per_spaces[k] = IntFrac.make(p[0], p[1])
	var def_arr: Array = gc["default_space"]
	var def_sp: PackedInt64Array = IntFrac.make(def_arr[0], def_arr[1])

	var ops_out: Array = []
	for op in gc["ops"]:
		Int128Math.clear_error()
		var kind: String = op["op"]
		var res: Dictionary
		match kind:
			"deposit_money":
				var ex_arg: int = CargoHold.EX_TAX_SAME_AS_TOTAL if op["ex_tax_raw"] == null else op["ex_tax_raw"]
				var age_arg: Variant = null
				if op["lot_age"] != null:
					age_arg = CargoHold.make_lot_age(op["lot_age"][0], op["lot_age"][1])
				var slot: PackedInt64Array = ch.deposit_with_total_cost(
					op["good_id"], op["qty_raw"], op["cost_raw"], op["loaded_tick"], age_arg, ex_arg)
				var e: String = _err()
				res = {"ok": false, "error": e} if (e != "" or slot.is_empty()) else {"ok": true}
			"deposit_frac":
				var ex_arg2: int = CargoHold.EX_TAX_SAME_AS_TOTAL if op["ex_tax_raw"] == null else op["ex_tax_raw"]
				var slot2: PackedInt64Array = ch.deposit_with_cost_frac(
					op["good_id"], op["qty_raw"], op["cost_frac"], op["loaded_tick"], null, ex_arg2)
				var e2: String = _err()
				res = {"ok": false, "error": e2} if (e2 != "" or slot2.is_empty()) else {"ok": true}
			"withdraw":
				var wd: Array = ch.withdraw_with_ex_tax(op["good_id"], op["qty_raw"])
				var e3: String = _err()
				if e3 != "" or wd.is_empty():
					res = {"ok": false, "error": e3}
				else:
					res = {"ok": true, "cost_raw": wd[0], "ex_tax_raw": wd[1]}
			"inc_hops":
				ch.increment_all_hops()
				res = {"ok": true}
			_:
				res = {"ok": false, "error": "ValueError"}

		var slots_snap: Dictionary = {}
		var ages_snap: Dictionary = {}
		for gid in ch.list_goods():
			var sl: PackedInt64Array = ch.slot_of(gid)
			slots_snap[gid] = [sl[0], sl[1], sl[2]]
			var ag: Variant = ch.lot_age_of(gid)
			if ag != null:
				var ap: PackedInt64Array = ag
				ages_snap[gid] = [ap[0], ap[1]]
		var oo: Dictionary = op.duplicate(true)
		oo["result"] = res
		oo["snapshot"] = {
			"goods": Array(ch.list_goods()),
			"active_goods": Array(ch.list_active_goods()),
			"has_active": ch.has_active_cargo(),
			"total_ex_tax_raw": ch.total_ex_tax_inventory_value_raw(),
			"used_space": _fp(ch.used_cargo_space(per_spaces, def_sp)),
			"slots": slots_snap,
			"lot_ages": ages_snap,
		}
		ops_out.append(oo)

	return {
		"qty_scale": gc["qty_scale"],
		"money_scale": gc["money_scale"],
		"per_good_spaces": gc["per_good_spaces"].duplicate(true),
		"default_space": gc["default_space"].duplicate(true),
		"ops": ops_out,
	}


static func _setup_world_base(g: Dictionary, fails: Array) -> Dictionary:
	var qty_scale: int = g["qty_scale"]
	var money_scale: int = g["money_scale"]
	var chart: SeaChart = SeaChart.create_from_spec(
		[["port_deep", "port"], ["wp_hub", "waypoint"], ["port_shallow", "port"]],
		[
			["port_deep", "wp_hub", "6", true, "1"],
			["wp_hub", "port_shallow", "6", true, "1.5"],
		])["chart"]
	var led: Ledger = Ledger.new(money_scale, false)
	var accts: Dictionary = {}
	for row in [
		["city", "port_deep", 5_000_000],
		["city", "port_shallow", 5_000_000],
		["gov", "gov_world", 0],
		["dockyard", "port_deep", 0],
		["dockyard", "port_shallow", 0],
		["lighterage", "port_shallow", 0],
		["player", "p1", 5_000_000],
		["trader", "t1", 5_000_000],
		["trader", "t_poor", 10_000],
	]:
		var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(row[0])
		var idx: int = led.register_account(t_int, row[1], row[2])
		accts["%s:%s" % [row[0], row[1]]] = idx

	var wh_deep: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "port_deep", "port_deep", qty_scale, money_scale)
	var wh_shallow: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "port_shallow", "port_shallow", qty_scale, money_scale)
	var wh_p1_deep: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, "port_deep", "p1", qty_scale, money_scale)
	for row2 in [["rice", 600, 10], ["salt", 200, 12], ["tea", 150, 40], ["silk", 80, 60], ["cannons", 50, 200]]:
		wh_deep.initialize_cold_start(row2[0], row2[1] * qty_scale, row2[2] * money_scale)
	for row3 in [["rice", 30, 10], ["salt", 10, 12], ["tea", 5, 40]]:
		wh_shallow.initialize_cold_start(row3[0], row3[1] * qty_scale, row3[2] * money_scale)

	var model: Pricing = _build_price_model(qty_scale, fails)
	var cons: Dictionary = {}
	for pair in DEFAULT_CONSUMPTION_PAIRS:
		cons[pair[0]] = IntFrac.make(pair[1][0], pair[1][1])
	var spec_deep: Dictionary = {}
	for sg in SPECIALTY_GOODS:
		spec_deep[sg] = true
	var mkt_deep: Market = Market.create(
		"port_deep", led, accts["city:port_deep"], -1, accts["gov:gov_world"],
		wh_deep, model, IntFrac.make(2, 100), cons, spec_deep, null, IntFrac.zero())
	var mkt_shallow: Market = Market.create(
		"port_shallow", led, accts["city:port_shallow"], -1, accts["gov:gov_world"],
		wh_shallow, model, IntFrac.make(2, 100), cons, {}, null, IntFrac.zero())
	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	return {
		"chart": chart, "ledger": led, "accts": accts,
		"wh_deep": wh_deep, "wh_shallow": wh_shallow, "wh_p1_deep": wh_p1_deep,
		"mkt_deep": mkt_deep, "mkt_shallow": mkt_shallow, "reg": reg,
	}


static func _acct_idx(w: Dictionary, pair: Array) -> int:
	return w["accts"]["%s:%s" % [pair[0], pair[1]]]


static func _run_scenario_1(g: Dictionary, sc: Dictionary, real_specs: Dictionary, fails: Array) -> Dictionary:
	var w: Dictionary = _setup_world_base(g, fails)
	var reg: Fleet.FleetRegistry = w["reg"]
	var chart: SeaChart = w["chart"]
	var mkt_deep: Market = w["mkt_deep"]
	var mkt_shallow: Market = w["mkt_shallow"]
	var wh_p1_deep: Warehouse = w["wh_p1_deep"]
	var led: Ledger = w["ledger"]
	var min_voy: int = g["min_voyage_ticks"]
	var min_stay: int = g["port_min_stay_ticks"]

	for init_fl in sc["initial_fleets"]:
		var ships: Array = []
		var st_ids: Array = init_fl["ship_type_ids"]
		var s_ids: Array = init_fl["ship_ids"]
		for i in range(st_ids.size()):
			ships.append(Fleet.make_ship(s_ids[i], real_specs[st_ids[i]])["ship"])
		reg.create_fleet(
			init_fl["fleet_id"], _acct_idx(w, init_fl["owner"]), init_fl["owner"],
			init_fl["port_id"], ships, chart, init_fl["arrived_tick"], init_fl["home_port_id"])

	var spaces: Dictionary = {}
	for k in sc["per_good_spaces"]:
		var p: Array = sc["per_good_spaces"][k]
		spaces[k] = IntFrac.make(p[0], p[1])
	var def_sp: PackedInt64Array = IntFrac.make(sc["default_space"][0], sc["default_space"][1])

	var ops_out: Array = []
	for op in sc["ops"]:
		var oo: Dictionary = op.duplicate(true)
		var kind: String = op["op"]
		match kind:
			"buy":
				var fl: Fleet.FleetInstance = reg.get_fleet(op["fleet_id"])
				var rc: Dictionary = Fleet.fleet_buy_from_market(
					fl, mkt_deep, op["round"], op["tick"], op["good_id"], op["qty_raw"], spaces, def_sp)
				var e: String = _err()
				if e != "" or rc.is_empty():
					oo["result"] = {"ok": false, "error": e, "accounting_events": []}
				else:
					oo["result"] = {
						"ok": true,
						"trade_amount_raw": rc["quote"]["trade_amount_raw"],
						"tax_amount_raw": rc["quote"]["tax_amount_raw"],
						"accounting_events": rc["accounting_events"],
					}
			"wh_roundtrip":
				var fl2: Fleet.FleetInstance = reg.get_fleet(op["fleet_id"])
				var mo: int = Fleet.transfer_fleet_to_warehouse(fl2, wh_p1_deep, op["good_id"], op["to_wh_qty_raw"])
				var mb: int = Fleet.transfer_warehouse_to_fleet(fl2, wh_p1_deep, op["tick"], op["good_id"], op["to_fl_qty_raw"], spaces, def_sp)
				oo["result"] = {
					"ok": true,
					"moved_out_raw": mo,
					"moved_back_raw": mb,
					"wh_slot": [
						wh_p1_deep.quantity_of(op["good_id"]),
						wh_p1_deep.total_cost_of(op["good_id"]),
						wh_p1_deep.accounting_cost_raw_of(op["good_id"]),
					],
				}
			"wh_ownership_err":
				var fl3: Fleet.FleetInstance = reg.get_fleet(op["fleet_id"])
				Fleet.transfer_fleet_to_warehouse(fl3, wh_p1_deep, "rice", 1000)
				oo["result"] = {"ok": false, "error": _err()}
			"sail_and_sell":
				var fl4: Fleet.FleetInstance = reg.get_fleet(op["fleet_id"])
				reg.depart_fleet(op["fleet_id"], "port_shallow", chart, op["depart_tick"], min_stay, min_voy)
				var t: int = op["depart_tick"]
				while fl4.status == Fleet.STATUS_SAILING:
					t += 1
					fl4.advance_voyage_tick(t, min_voy)
				var rc_s: Dictionary = Fleet.fleet_sell_to_market(fl4, mkt_shallow, op["round"], op["good_id"], op["qty_raw"])
				oo["result"] = {
					"ok": true,
					"trade_amount_raw": rc_s["quote"]["trade_amount_raw"],
					"seller_accounting_cogs_raw": rc_s["seller_accounting_cogs_raw"],
					"accounting_events": rc_s["accounting_events"],
				}
		ops_out.append(oo)

	var docked_deep: Array = []
	for df in reg.docked_fleets_at_port("port_deep"):
		docked_deep.append((df as Fleet.FleetInstance).fleet_id)
	var docked_shallow: Array = []
	for sf in reg.docked_fleets_at_port("port_shallow"):
		docked_shallow.append((sf as Fleet.FleetInstance).fleet_id)
	var final_fleets: Array = []
	for ff in reg.list_fleets():
		final_fleets.append(_fleet_snapshot(ff))
	var balances: Dictionary = {}
	for idx in led.sorted_indices():
		var key: String = "%s:%s" % [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx)]
		balances[key] = led.balance_of(idx)

	var out: Dictionary = sc.duplicate(true)
	out["ops"] = ops_out
	out["final_fleet_ids"] = Array(reg.list_fleet_ids())
	out["final_ship_crews"] = reg.snapshot_ship_crews()
	out["docked_deep"] = docked_deep
	out["docked_shallow"] = docked_shallow
	out["final_fleets"] = final_fleets
	out["ledger_balances"] = balances
	return out


static func _run_scenario_2(g: Dictionary, sc: Dictionary, real_specs: Dictionary, fails: Array) -> Dictionary:
	var w: Dictionary = _setup_world_base(g, fails)
	var reg: Fleet.FleetRegistry = w["reg"]
	var chart: SeaChart = w["chart"]
	var mkt_deep: Market = w["mkt_deep"]
	var qty_scale: int = g["qty_scale"]
	var min_stay: int = g["port_min_stay_ticks"]
	var shallow_st: Dictionary = real_specs[sc["shallow_type_id"]]
	var deep_st: Dictionary = real_specs[sc["deep_type_id"]]

	var p1_ref: Array = ["player", "p1"]
	var p1_idx: int = _acct_idx(w, p1_ref)
	var f1: Fleet.FleetInstance = reg.create_fleet(
		"fl_a", p1_idx, p1_ref, "port_deep", [Fleet.make_ship("sa_1", shallow_st)["ship"]], chart, 10, "port_deep")["fleet"]
	var f2: Fleet.FleetInstance = reg.create_fleet(
		"fl_b", p1_idx, p1_ref, "port_deep", [Fleet.make_ship("sb_1", deep_st)["ship"]], chart, 12, "port_deep")["fleet"]
	f1.set_dock_timing_state(10, 15, 18)
	f2.set_dock_timing_state(12, 20, 25)
	Fleet.fleet_buy_from_market(f1, mkt_deep, 1, 10, "rice", 30 * qty_scale)
	f1.cargo_hold.increment_all_hops()
	Fleet.fleet_buy_from_market(f2, mkt_deep, 1, 12, "rice", 40 * qty_scale)

	var ops_out: Array = []
	for op in sc["ops"]:
		var oo: Dictionary = op.duplicate(true)
		var kind: String = op["op"]
		match kind:
			"merge_repairing":
				var r1: Dictionary = reg.merge_fleets("fl_a", "fl_b", op["tick"], min_stay)
				oo["result"] = {"ok": false, "error": r1["error"]}
			"merge_ok":
				var r2: Dictionary = reg.merge_fleets("fl_a", "fl_b", op["tick"], min_stay)
				oo["result"] = {
					"ok": true,
					"accounting_events": r2["accounting_events"],
					"fleet": _fleet_snapshot(r2["fleet"]),
				}
			"split_bad_cap":
				var bad_sp: Dictionary = {"rice": IntFrac.make(op["rice_space"][0], op["rice_space"][1])}
				var r3: Dictionary = reg.split_fleet("fl_a", "fl_split", ["sb_1"], {"rice": 0}, bad_sp, [1, 1], 21)
				oo["result"] = {
					"ok": false,
					"error": r3["error"],
					"source_qty_raw": f1.cargo_hold.quantity_of("rice"),
				}
			"split_ok":
				var r4: Dictionary = reg.split_fleet("fl_a", "fl_split", ["sb_1"], {"rice": op["move_qty_raw"]}, null, [1, 1], op["tick"])
				oo["result"] = {
					"ok": true,
					"accounting_events": r4["accounting_events"],
					"kept": _fleet_snapshot(r4["source_fleet"]),
					"spawned": _fleet_snapshot(r4["new_fleet"]),
				}
			"add_ship_ok":
				var new_sh: Dictionary = Fleet.make_ship(op["ship_id"], real_specs[op["ship_type_id"]])["ship"]
				var r5: Dictionary = reg.add_ship_to_fleet(op["fleet_id"], new_sh)
				oo["result"] = {
					"ok": true,
					"accounting_events": r5["accounting_events"],
					"fleet": _fleet_snapshot(r5["fleet"]),
				}
				# 獨立防呆驗證（方案 1A）：add_ship_to_fleet 後以同 ship_id 新建船隊必須被 _ship_ids 攔截。
				var dup_probe: Dictionary = reg.create_fleet(
					"fl_dup_probe", p1_idx, p1_ref, "port_deep",
					[Fleet.make_ship(op["ship_id"], shallow_st)["ship"]], chart, 21)
				if dup_probe["ok"] or dup_probe["error"] != Fleet.ERR_VALUE:
					fails.append("add_ship_to_fleet 應同步維護 _ship_ids 並攔截重複 ship_id")
			"add_ship_dup":
				var dup_sh: Dictionary = Fleet.make_ship(op["ship_id"], shallow_st)["ship"]
				var r6: Dictionary = reg.add_ship_to_fleet(op["fleet_id"], dup_sh)
				oo["result"] = {"ok": false, "error": r6["error"]}
		ops_out.append(oo)

	var out: Dictionary = sc.duplicate(true)
	out["ops"] = ops_out
	out["final_fleet_ids"] = Array(reg.list_fleet_ids())
	return out


static func _run_scenario_3(g: Dictionary, sc: Dictionary, real_specs: Dictionary, fails: Array) -> Dictionary:
	var w: Dictionary = _setup_world_base(g, fails)
	var reg: Fleet.FleetRegistry = w["reg"]
	var chart: SeaChart = w["chart"]
	var led: Ledger = w["ledger"]
	var ticks_per_day: int = g["ticks_per_day"]
	var money_scale: int = g["money_scale"]
	var hull_scale: int = g["hull_scale"]
	var min_voy: int = g["min_voyage_ticks"]
	var min_stay: int = g["port_min_stay_ticks"]

	var hull_cfg: Dictionary = HullRepair.make_config(sc["hull_cfg"])["config"]
	var shipyards: Dictionary = {}
	for pid in sc["shipyards"]:
		var sy_raw: Dictionary = sc["shipyards"][pid].duplicate(true)
		sy_raw["owner_account"] = _acct_idx(w, sy_raw["owner_account"])
		sy_raw["city_account"] = _acct_idx(w, sy_raw["city_account"])
		sy_raw["gov_account"] = _acct_idx(w, sy_raw["gov_account"])
		shipyards[pid] = HullRepair.make_shipyard(sy_raw, led)["shipyard"]
	var repair_mgr: HullRepairManager = HullRepairManager.create(hull_cfg, shipyards, ticks_per_day, money_scale)["manager"]
	var lt_mgr: HarborLighterage = HarborLighterage.new(sc["lt_cfg"], sc["lt_ports"], money_scale)

	var deep_st: Dictionary = real_specs[sc["deep_type_id"]]
	var shallow_st: Dictionary = real_specs[sc["shallow_type_id"]]
	var probe_ship: Dictionary = Fleet.make_ship("sh_m3a_1", deep_st, null, hull_scale)["ship"]
	var red_hull_raw: int = probe_ship["max_hull_raw"] / 5
	var t1_ref: Array = ["trader", "t1"]
	var fl: Fleet.FleetInstance = reg.create_fleet(
		"fl_m3a", _acct_idx(w, t1_ref), t1_ref, "port_deep",
		[Fleet.make_ship("sh_m3a_1", deep_st, null, hull_scale, red_hull_raw)["ship"]],
		chart, 0)["fleet"]

	var steps_out: Array = []
	for st in sc["steps"]:
		var so: Dictionary = st.duplicate(true)
		var kind: String = st["step"]
		match kind:
			"depart_red_blocked":
				var r1: Dictionary = reg.depart_fleet("fl_m3a", "port_shallow", chart, st["tick"], min_stay, min_voy, hull_cfg)
				so["error"] = r1["error"]
			"auto_repair_deep":
				var rep_in: Dictionary = fl.to_repair_dict()
				var rep_snap: Dictionary = rep_in.duplicate(true)
				var res_rep: Dictionary = repair_mgr.try_auto_repair_fleet(rep_in, "port_deep", led, st["round"], st["tick"], min_stay, false)
				if rep_in != rep_snap:
					fails.append("try_auto_repair_fleet 不可修改輸入字典")
				fl.apply_repair_update(res_rep["fleet_update"])
				so["repair_complete_tick"] = fl.repair_complete_tick
				so["net_paid_cost"] = 0 if res_rep["receipt"] == null else res_rep["receipt"]["net_paid_cost"]
				so["accounting_events"] = res_rep["accounting_events"]
				so["fleet"] = _fleet_snapshot(fl, hull_cfg)
			"depart_repairing_blocked":
				var r2: Dictionary = reg.depart_fleet("fl_m3a", "port_shallow", chart, st["tick"], min_stay, min_voy, hull_cfg)
				so["error"] = r2["error"]
			"arrive_wear_and_lighterage":
				var dep_t: int = fl.earliest_departure_tick(min_stay)
				reg.depart_fleet("fl_m3a", "port_shallow", chart, dep_t, min_stay, min_voy, hull_cfg)
				var voy_copy: Dictionary = fl.voyage.duplicate(true)
				var t: int = dep_t
				while fl.status == Fleet.STATUS_SAILING:
					t += 1
					fl.advance_voyage_tick(t, min_voy)
				var before_max: int = probe_ship["max_hull_raw"]
				var wear_res: Dictionary = repair_mgr.apply_arrival_wear(fl.to_repair_dict(), voy_copy, t)
				fl.apply_repair_update(wear_res["fleet_update"])
				var wear_applied: bool = false
				for sh in fl.ships:
					if sh["current_hull_raw"] < before_max:
						wear_applied = true
				var lt_in: Dictionary = fl.to_lighterage_dict()
				var lt_snap: Dictionary = lt_in.duplicate(true)
				var lt_res: Dictionary = lt_mgr.apply_arrival_lighterage(lt_in, "port_shallow", led, st["round"], t, min_stay)
				if lt_in != lt_snap:
					fails.append("apply_arrival_lighterage 不可修改輸入字典")
				fl.apply_lighterage_timing_update(lt_res["fleet_timing_update"])
				so["depart_tick"] = dep_t
				so["arrive_tick"] = t
				so["wear_applied"] = wear_applied
				so["lighterage_fee_raw"] = 0 if lt_res["receipt"] == null else lt_res["receipt"]["fee_paid_raw"]
				so["accounting_events"] = lt_res["accounting_events"]
				so["fleet"] = _fleet_snapshot(fl, hull_cfg)
			"depart_lighterage_stay_blocked":
				var r3: Dictionary = reg.depart_fleet("fl_m3a", "port_deep", chart, st["tick"], min_stay, min_voy, hull_cfg)
				so["error"] = r3["error"]
			"yellow_cache_and_add_ship":
				fl.update_ships_hull({"sh_m3a_1": st["yellow_hull_raw"]})
				var spd_y: PackedInt64Array = fl.effective_speed_cells_per_tick(hull_cfg)
				var hull_cfg_dup: Dictionary = HullRepair.make_config(sc["hull_cfg"])["config"]
				if not IntFrac.eq(spd_y, fl.effective_speed_cells_per_tick(hull_cfg_dup)):
					fails.append("等價 HullRepairConfig 快取比對失準")
				reg.add_ship_to_fleet("fl_m3a", Fleet.make_ship("sh_m3a_2", shallow_st, null, hull_scale)["ship"])
				so["speed_after_yellow"] = _fp(spd_y)
				so["fleet_after_add"] = _fleet_snapshot(fl, hull_cfg)
		steps_out.append(so)

	var out: Dictionary = sc.duplicate(true)
	out["steps"] = steps_out
	return out


static func _run_global_conservation(g: Dictionary, gc: Dictionary, real_specs: Dictionary, fails: Array) -> Dictionary:
	var w: Dictionary = _setup_world_base(g, fails)
	var reg: Fleet.FleetRegistry = w["reg"]
	var chart: SeaChart = w["chart"]
	var mkt_deep: Market = w["mkt_deep"]
	var wh_deep: Warehouse = w["wh_deep"]
	var wh_shallow: Warehouse = w["wh_shallow"]
	var wh_p1_deep: Warehouse = w["wh_p1_deep"]
	var qty_scale: int = gc["qty_scale"]
	var min_voy: int = g["min_voyage_ticks"]

	var shallow_st: Dictionary = real_specs[gc["shallow_type_id"]]
	var p1_ref: Array = ["player", "p1"]
	var fl: Fleet.FleetInstance = reg.create_fleet(
		"fl_cons", _acct_idx(w, p1_ref), p1_ref, "port_deep",
		[Fleet.make_ship("sc_1", shallow_st)["ship"]], chart, 0)["fleet"]
	var all_wh: Array = [wh_deep, wh_shallow, wh_p1_deep]

	var before: Dictionary = Fleet.snapshot_global_goods(all_wh, reg.list_fleets(), qty_scale)["totals"]
	Fleet.fleet_buy_from_market(fl, mkt_deep, 1, 0, "rice", 30 * qty_scale)
	reg.depart_fleet("fl_cons", "port_shallow", chart, 0, 0, min_voy)
	fl.advance_voyage_tick(1, min_voy)
	var mid_sea: Dictionary = Fleet.snapshot_global_goods(all_wh, reg.list_fleets(), qty_scale)["totals"]
	var rep_mid: Dictionary = Fleet.verify_global_goods_conservation(before, mid_sea, qty_scale)
	var mid_records: Array = []
	for r in rep_mid["records"]:
		mid_records.append({
			"good_id": r["good_id"],
			"before_total_raw": r["before_total_raw"],
			"expected_after_raw": r["expected_after_raw"],
			"actual_after_raw": r["actual_after_raw"],
			"imbalance_raw": r["imbalance_raw"],
		})

	wh_deep.deposit_with_total_cost("rice", 5000, 5000)
	wh_deep.withdraw_with_accounting("salt", 2000)
	wh_deep.withdraw_with_accounting("tea", 1000)
	wh_deep.withdraw_with_accounting("cannons", 3000)
	var after: Dictionary = Fleet.snapshot_global_goods(all_wh, reg.list_fleets(), qty_scale)["totals"]
	var d: Dictionary = gc["deltas"]
	var rep_end: Dictionary = Fleet.verify_global_goods_conservation(
		before, after, qty_scale,
		d["produced"], d["resident_consumed"], d["workshop_consumed"],
		d["construction_consumed"], d["shipbuilding_consumed"])

	var tampered: Dictionary = after.duplicate()
	tampered["rice"] = tampered["rice"] - 1
	var rep_bad: Dictionary = Fleet.verify_global_goods_conservation(
		before, tampered, qty_scale,
		d["produced"], d["resident_consumed"], d["workshop_consumed"],
		d["construction_consumed"], d["shipbuilding_consumed"])

	var out: Dictionary = gc.duplicate(true)
	out["before_totals"] = before
	out["mid_sea_totals"] = mid_sea
	out["mid_records"] = mid_records
	out["after_totals"] = after
	out["end_records"] = rep_end["records"]
	out["tamper_error"] = rep_bad["error"]
	return out


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var real_specs: Dictionary = _load_real_ship_types(fails)
	var scs: Array = g["scenarios"]
	return {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"qty_scale": g["qty_scale"],
		"money_scale": g["money_scale"],
		"hull_scale": g["hull_scale"],
		"ticks_per_day": g["ticks_per_day"],
		"min_voyage_ticks": g["min_voyage_ticks"],
		"port_min_stay_ticks": g["port_min_stay_ticks"],
		"ship_type_cases": _run_ship_type_cases(g["ship_type_cases"], real_specs),
		"ship_cases": _run_ship_cases(g["ship_cases"]),
		"cargo_hold_cases": _run_cargo_hold_cases(g["cargo_hold_cases"]),
		"scenarios": [
			_run_scenario_1(g, scs[0], real_specs, fails),
			_run_scenario_2(g, scs[1], real_specs, fails),
			_run_scenario_3(g, scs[2], real_specs, fails),
		],
		"global_conservation": _run_global_conservation(g, g["global_conservation"], real_specs, fails),
	}
