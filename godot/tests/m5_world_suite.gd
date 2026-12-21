extends RefCounted
## M5 批次二測試套件：Layer 8 MultiCityWorld 24-tick 總時鐘、世界總組裝器、
## 真實 16 城 14 天／2 天 0 raw 跨語言對帳與玩家全套互動操作閉環。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const World = preload("res://core/world/world.gd")

const EXPECTED_SCHEMA_VERSION: int = 1
const EXPECTED_SOURCE_TAG: String = "l4d-accepted"

const DEFAULT_HULL_SCALE: int = 1000
const TICKS_PER_DAY: int = 24
const USEC_PER_MSEC: int = 1000
const HUNDRED_SCALE: int = 100
const THOUSAND_SCALE: int = 1000
const INITIAL_ARRIVED_TICK: int = 0
const ROUTE_START_STOP_INDEX: int = 0
const MAX_BUILD_WAIT_DAYS: int = 15
const MAX_WAIT_TICKS: int = 2000

const PLAYER_ENTITY_ID: String = "p1"
const PLAYER_INIT_CASH_RAW: int = 5000000
const PLAYER_FLEET_COASTAL: String = "pf_coastal"
const PLAYER_FLEET_OCEAN: String = "pf_ocean"
const PLAYER_FLEET_SPLIT: String = "pf_split"
const PLAYER_SHIP_C1: String = "p_ship_c1"
const PLAYER_SHIP_C2: String = "p_ship_c2"
const PLAYER_SHIP_D1: String = "p_ship_d1"
const DEEP_PORT_ID: String = "busan"
const SHALLOW_PORT_ID: String = "yuegang"
const SHIP_TYPE_SHALLOW: String = "niaochuan"
const SHIP_TYPE_DEEP: String = "fuchuan"

const GOOD_SALT: String = "salt"
const GOOD_TIMBER: String = "timber"
const GOOD_TOOLS: String = "tools"

const QTY_BUY_SALT_RAW: int = 5000
const QTY_UNLOAD_SALT_RAW: int = 2000
const QTY_LOAD_SALT_RAW: int = 1000
const QTY_SELL_SALT_RAW: int = 1000
const QTY_TRANSFER_SALT_RAW: int = 1000
const QTY_ROUTE_TIMBER_RAW: int = 4000
const QTY_BUY_TOOLS_RAW: int = 15000
const QTY_SELL_TOOLS_RAW: int = 15000

const FRAC_NUM_POS: int = 0
const FRAC_DEN_POS: int = 1


static func _bf_pair(bf: Array) -> Array:
	return BigFrac.to_text_pair(BigFrac.make(bf[FRAC_NUM_POS], bf[FRAC_DEN_POS]))


static func _bucket_raw(b: Accounting.PnLBucket) -> Dictionary:
	return {
		"total_revenue_raw": b.total_revenue_raw(),
		"cogs_raw": b.cogs_raw,
		"total_opex_raw": b.total_opex_raw(),
		"operating_net_profit_raw": b.operating_net_profit_raw(),
		"total_capex_raw": b.total_capex_raw(),
		"land_rent_income_raw": b.land_rent_income_raw,
		"city_tax_income_raw": b.city_tax_income_raw,
		"rent_income_raw": b.rent_income_raw,
		"land_rent_raw": b.land_rent_raw,
		"capex_housing_raw": b.capex_housing_raw,
		"capex_workshop_raw": b.capex_workshop_raw,
	}


static func _goods_all_conserved(goods_cons: Dictionary) -> bool:
	if not bool(goods_cons.get("ok", false)):
		return false
	var recs: Array = goods_cons.get("records", [])
	for rec_v in recs:
		var rec: Dictionary = rec_v
		if int(rec.get("imbalance_raw", 0)) != 0:
			return false
	return true


static func _active_good_ids(bundle: Dictionary) -> PackedStringArray:
	var active: Array = WorldDataLoader.active_goods(bundle)
	var ids: Array = []
	for g_v in active:
		var g: Dictionary = g_v
		ids.append(String(g["good_id"]))
	ids.sort()
	return PackedStringArray(ids)


static func _snapshot_world_state(
		built: Dictionary,
		world: World,
		active_gids: PackedStringArray,
		last_day_rep: Variant) -> Dictionary:
	var led: Ledger = world.ledger()
	var acct_eng: Accounting = world.accounting_engine()
	var cities_out: Dictionary = {}

	for cid in world.list_city_ids():
		var sim: Simulation = world.get_city(cid)
		var wh = sim.city_warehouse()
		var raw_pops: Dictionary = sim.populations()
		var pops: Dictionary = {}
		for cls_v in raw_pops:
			var cls_int: int = int(cls_v)
			pops[Settlement.CLASS_VALUES[cls_int]] = int(raw_pops[cls_v])

		var raw_ws: Array = sim.workshops().duplicate()
		raw_ws.sort_custom(func(a: Simulation.WorkshopState, b: Simulation.WorkshopState) -> bool:
			return a.workshop_id < b.workshop_id
		)
		var ws_rows: Array = []
		for ws_v in raw_ws:
			var ws: Simulation.WorkshopState = ws_v
			ws_rows.append({
				"workshop_id": ws.workshop_id,
				"active_workers": ws.active_workers,
				"max_workers": ws.max_workers,
				"is_mothballed": ws.is_mothballed,
				"capacity_ratio": _bf_pair(ws.effective_capacity_ratio()),
			})

		var stocks: Dictionary = {}
		var wh_goods: Array = Array(wh.list_goods())
		wh_goods.sort()
		for gid_v in wh_goods:
			var gid: String = String(gid_v)
			var q_raw: int = wh.quantity_of(gid)
			if q_raw > 0:
				stocks[gid] = q_raw

		var mkt = sim.market()
		var pmodel = sim.price_model()
		var current_px: Dictionary = {}
		for gid in active_gids:
			var px_bf: Array = pmodel.price_at_big(gid, wh.quantity_of(gid), mkt._ref_of(gid), mkt.is_specialty(gid))
			current_px[gid] = _bf_pair(px_bf)

		cities_out[cid] = {
			"populations": pops,
			"total_beds": sim.total_beds(),
			"workshops": ws_rows,
			"warehouse_stocks_raw": stocks,
			"current_prices": current_px,
		}

	var balances_raw: Dictionary = {}
	for idx in led.sorted_indices():
		var t_str: String = Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)]
		var e_str: String = led.account_entity_of(idx)
		balances_raw["%s:%s" % [t_str, e_str]] = led.balance_of(idx)

	var fleets_out: Dictionary = {}
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		var cargo_raw: Dictionary = {}
		for gid in fl.cargo_hold.list_active_goods():
			var c_raw: int = fl.cargo_hold.quantity_of(gid)
			if c_raw > 0:
				cargo_raw[gid] = c_raw
		var ships_out: Array = []
		for sh_v in fl.ships:
			var sh: Dictionary = sh_v
			ships_out.append({
				"ship_id": String(sh["ship_id"]),
				"current_hull_raw": int(sh["current_hull_raw"]),
			})
		fleets_out[fl.fleet_id] = {
			"status": fl.status,
			"current_port_id": fl.current_port_id,
			"arrived_tick": fl.arrived_tick,
			"repair_complete_tick": fl.repair_complete_tick,
			"min_depart_tick_floor": fl.min_depart_tick_floor,
			"ships": ships_out,
			"cargo_raw": cargo_raw,
			"ex_tax_value_raw": fl.cargo_hold.total_ex_tax_inventory_value_raw(),
		}

	var acct_ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(acct_ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(acct_ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(acct_ctx)

	var cl_accts: Dictionary = built["city_lord_accounts"]
	var ct_accts: Dictionary = built["city_treasury_accounts"]
	var lord_divs: Dictionary = {}
	var treasuries: Dictionary = {}
	for cid in world.list_city_ids():
		if cl_accts.has(cid):
			var cl_ref: Array = cl_accts[cid]
			var ws_b: Accounting.PnLBucket = acct_eng.city_lord_workshop_bucket_of(cl_ref)
			var h_b: Accounting.PnLBucket = acct_eng.city_lord_housing_bucket_of(cl_ref)
			var tot_b: Accounting.PnLBucket = acct_eng.account_bucket_of(cl_ref)
			var cl_idx: int = led.find_account(Ledger.AccountType.CITY_LORD, cid)
			lord_divs[cid] = {
				"workshop_pnl": _bucket_raw(ws_b),
				"housing_pnl": _bucket_raw(h_b),
				"total_pnl": _bucket_raw(tot_b),
				"min_balance_raw": led.min_balance_of(cl_idx),
			}
		if ct_accts.has(cid):
			var ct_ref: Array = ct_accts[cid]
			var tr_b: Accounting.PnLBucket = acct_eng.account_bucket_of(ct_ref)
			var ct_idx: int = led.find_account(Ledger.AccountType.CITY_TREASURY, cid)
			treasuries[cid] = {
				"balance_raw": led.balance_of(ct_idx),
				"land_rent_income_raw": tr_b.land_rent_income_raw,
				"city_tax_income_raw": tr_b.city_tax_income_raw,
				"total_revenue_raw": tr_b.total_revenue_raw(),
			}

	var out: Dictionary = {
		"tick_index": world.current_tick(),
		"day_index": world.current_day(),
		"cities": cities_out,
		"ledger_balances_raw": balances_raw,
		"fleets": fleets_out,
		"accounting": {
			"cash_recon_max_diff_raw": int(cash_recon["max_abs_diff_raw"]),
			"fleet_recon_max_diff_raw": int(fleet_recon["max_abs_diff_raw"]),
			"lord_div_recon_max_diff_raw": int(lord_recon["max_abs_diff_raw"]),
			"city_lord_divisions": lord_divs,
			"city_treasuries": treasuries,
		},
	}
	if last_day_rep != null:
		var st: Dictionary = (last_day_rep as Dictionary)["settlement"]
		var money_c: Dictionary = st["money_conservation"]
		var goods_c: Dictionary = st["global_goods_conservation"]
		out["conservation"] = {
			"money_imbalance_raw": int(money_c["imbalance_raw"]),
			"goods_all_conserved": _goods_all_conserved(goods_c),
		}
	return out


static func _run_16city_scenario(cfg_g: Dictionary, fails: Array, report_perf: bool) -> Dictionary:
	var days: int = int(cfg_g["days"])
	var disable_disp: bool = bool(cfg_g["disable_dispersion"])
	var milestone_arr: Array = cfg_g["milestone_days"]
	var milestone_set: Dictionary = {}
	for d_v in milestone_arr:
		milestone_set[int(d_v)] = true
	var sched: Dictionary = cfg_g["schedules"]

	var load_res: Dictionary = WorldDataLoader.load_world_data("")
	if not load_res.get("ok", false):
		fails.append("load_world_data failed: %s" % str(load_res.get("error", "")))
		return {}
	var bundle: Dictionary = load_res["bundle"]
	if disable_disp:
		(bundle["rules"] as Dictionary)["trader_enable_top_k_route_dispersion"] = false

	var build_res: Dictionary = WorldBuilder.build_world_from_data(bundle)
	if not build_res.get("ok", false):
		fails.append("build_world_from_data failed: %s" % str(build_res.get("error", "")))
		return {}
	var built: Dictionary = build_res["built"]
	var world: World = built["world"]
	var ce = built["city_expansion_engine"]
	var tai = built["trader_ai"]

	if ce != null and sched.has("city_expansion_phases"):
		ce.set_city_phases(sched["city_expansion_phases"])
	if tai != null:
		if sched.has("advisor_owner_phases"):
			tai.set_advisor_owner_phases(sched["advisor_owner_phases"])
		if sched.has("initial_start_ticks"):
			tai.set_initial_start_ticks(sched["initial_start_ticks"])
		if not disable_disp and sched.has("dispersion_picks"):
			tai.set_dispersion_picks(sched["dispersion_picks"])

	var active_gids: PackedStringArray = _active_good_ids(bundle)
	var snapshots: Dictionary = {}
	if milestone_set.has(0):
		snapshots["0"] = _snapshot_world_state(built, world, active_gids, null)

	var t_start_usec: int = Time.get_ticks_usec() if report_perf else 0
	for d in range(1, days + 1):
		var rep: Dictionary = world.advance_day()
		if not rep.get("ok", false):
			fails.append("16city advance_day(%d) failed: %s" % [d, str(rep.get("error", ""))])
			break
		var st: Dictionary = rep["settlement"]
		if int((st["money_conservation"] as Dictionary)["imbalance_raw"]) != 0:
			fails.append("16city day %d money imbalance=%s" % [d, str((st["money_conservation"] as Dictionary)["imbalance_raw"])])
		if not _goods_all_conserved(st["global_goods_conservation"]):
			fails.append("16city day %d goods not conserved" % d)
		if milestone_set.has(d):
			snapshots[String.num_int64(d)] = _snapshot_world_state(built, world, active_gids, rep)

	if report_perf:
		var elapsed_usec: int = maxi(1, Time.get_ticks_usec() - t_start_usec)
		var total_ticks: int = days * TICKS_PER_DAY
		var total_ms: int = elapsed_usec / USEC_PER_MSEC
		var day_ms_x100: int = (elapsed_usec * HUNDRED_SCALE) / (days * USEC_PER_MSEC)
		var tick_ms_x1000: int = (elapsed_usec * THOUSAND_SCALE) / (total_ticks * USEC_PER_MSEC)
		print(
			"[PERF] m5_world 16city_%dd (%d ticks): total=%d ms, avg=%d.%02d ms/day, avg=%d.%03d ms/tick"
			% [days, total_ticks, total_ms, day_ms_x100 / HUNDRED_SCALE, day_ms_x100 % HUNDRED_SCALE, tick_ms_x1000 / THOUSAND_SCALE, tick_ms_x1000 % THOUSAND_SCALE]
		)

	var out: Dictionary = {
		"days": days,
		"disable_dispersion": disable_disp,
		"milestone_days": milestone_arr,
		"schedules": sched,
		"day_snapshots": snapshots,
	}
	return out


static func _serialize_order(o: Dictionary) -> Dictionary:
	var raw_recv: Dictionary = o["physical_received_raw"]
	var recv_out: Dictionary = {}
	var r_keys: Array = raw_recv.keys()
	r_keys.sort()
	for k_v in r_keys:
		var k: String = String(k_v)
		recv_out[k] = int(raw_recv[k_v])
	return {
		"order_id": String(o["order_id"]),
		"port_id": String(o["port_id"]),
		"ship_type_id": String(o["ship_type_id"]),
		"status": String(o["status"]),
		"prepaid_price_raw": int(o["prepaid_price_raw"]),
		"ordnance_outsourcing_cost_raw": int(o["ordnance_outsourcing_cost_raw"]),
		"spent_material_cost_raw": int(o["spent_material_cost_raw"]),
		"total_build_days": int(o["total_build_days"]),
		"remaining_build_days": int(o["remaining_build_days"]),
		"claimed_fleet_id": o["claimed_fleet_id"],
		"claimed_ship_id": o["claimed_ship_id"],
		"physical_received_raw": recv_out,
	}


static func _snapshot_player_state(world: World, p_idx: int, p_acct: Array) -> Dictionary:
	var led: Ledger = world.ledger()
	var wh_deep = world.get_player_warehouse(DEEP_PORT_ID, PLAYER_ENTITY_ID)
	var wh_deep_stocks: Dictionary = {}
	if wh_deep != null:
		var w_goods: Array = Array(wh_deep.list_goods())
		w_goods.sort()
		for gid_v in w_goods:
			var gid: String = String(gid_v)
			var q_raw: int = wh_deep.quantity_of(gid)
			if q_raw > 0:
				wh_deep_stocks[gid] = q_raw

	var p_fleets: Dictionary = {}
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.owner_account_idx != p_idx:
			continue
		var ships_out: Array = []
		for sh_v in fl.ships:
			var sh: Dictionary = sh_v
			ships_out.append({
				"ship_id": String(sh["ship_id"]),
				"ship_type_id": String(sh["ship_type_id"]),
				"current_hull_raw": int(sh["current_hull_raw"]),
			})
		var cargo_raw: Dictionary = {}
		for gid in fl.cargo_hold.list_active_goods():
			var c_raw: int = fl.cargo_hold.quantity_of(gid)
			if c_raw > 0:
				cargo_raw[gid] = c_raw
		p_fleets[fl.fleet_id] = {
			"status": fl.status,
			"current_port_id": fl.current_port_id,
			"arrived_tick": fl.arrived_tick,
			"repair_complete_tick": fl.repair_complete_tick,
			"min_depart_tick_floor": fl.min_depart_tick_floor,
			"ships": ships_out,
			"cargo_raw": cargo_raw,
		}

	var dy_idx: int = led.find_account(Ledger.AccountType.DOCKYARD, WorldBuilder.DEFAULT_DOCKYARD_ENTITY_ID)
	var ct_idx: int = led.find_account(Ledger.AccountType.CITY_TREASURY, DEEP_PORT_ID)
	var lt_idx: int = led.find_account(Ledger.AccountType.LIGHTERAGE, WorldBuilder.DEFAULT_LIGHTERAGE_ENTITY_ID)

	var raw_orders: Array = world.list_shipbuilding_orders(null, p_acct, null).duplicate()
	raw_orders.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["order_id"]) < String(b["order_id"])
	)
	var orders_out: Array = []
	for o_v in raw_orders:
		orders_out.append(_serialize_order(o_v as Dictionary))

	return {
		"tick_index": world.current_tick(),
		"day_index": world.current_day(),
		"player_cash_raw": led.balance_of(p_idx),
		"deep_dockyard_cash_raw": led.balance_of(dy_idx),
		"fuzhou_treasury_cash_raw": led.balance_of(ct_idx),
		"yuegang_lighterage_cash_raw": led.balance_of(lt_idx),
		"player_wh_fuzhou_raw": wh_deep_stocks,
		"player_fleets": p_fleets,
		"orders": orders_out,
	}


static func _check_ok(res: Dictionary, label: String, fails: Array) -> bool:
	if not res.get("ok", false):
		fails.append("%s failed: %s" % [label, str(res.get("error", ""))])
		return false
	return true


static func _run_player_ops_scenario(fails: Array) -> Dictionary:
	var load_res: Dictionary = WorldDataLoader.load_world_data("")
	if not _check_ok(load_res, "player_ops load_world_data", fails):
		return {}
	var bundle: Dictionary = load_res["bundle"]
	var build_res: Dictionary = WorldBuilder.build_world_from_data(
		bundle,
		{"city_expansion_enabled_override": false, "pirate_director_enabled_override": false}
	)
	if not _check_ok(build_res, "player_ops build_world_from_data", fails):
		return {}

	var built: Dictionary = build_res["built"]
	var world: World = built["world"]
	world.set_trader_ai_handler(null)

	var led: Ledger = world.ledger()
	var p_idx: int = led.register_account(Ledger.AccountType.PLAYER, PLAYER_ENTITY_ID, PLAYER_INIT_CASH_RAW)
	if p_idx < 0:
		fails.append("register player account failed")
		return {}
	var p_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], PLAYER_ENTITY_ID]

	if world.create_player_warehouse(DEEP_PORT_ID, PLAYER_ENTITY_ID) == null:
		fails.append("create fuzhou player warehouse failed")
		return {}
	if world.create_player_warehouse(SHALLOW_PORT_ID, PLAYER_ENTITY_ID) == null:
		fails.append("create yuegang player warehouse failed")
		return {}

	var hull_cfg: Variant = built["hull_repair_config"]
	var hull_scale: int = int((hull_cfg as Dictionary)["hull_scale"]) if hull_cfg != null else DEFAULT_HULL_SCALE
	var ship_types: Dictionary = built["ship_types"]
	var st_shallow: Dictionary = ship_types[SHIP_TYPE_SHALLOW]
	var st_deep: Dictionary = ship_types[SHIP_TYPE_DEEP]

	var sh_c1_r: Dictionary = Fleet.make_ship(PLAYER_SHIP_C1, st_shallow, null, hull_scale)
	var sh_c2_r: Dictionary = Fleet.make_ship(PLAYER_SHIP_C2, st_shallow, null, hull_scale)
	var sh_d1_r: Dictionary = Fleet.make_ship(PLAYER_SHIP_D1, st_deep, null, hull_scale)
	if not (_check_ok(sh_c1_r, "make_ship c1", fails) and _check_ok(sh_c2_r, "make_ship c2", fails) and _check_ok(sh_d1_r, "make_ship d1", fails)):
		return {}

	var fleet_reg: Fleet.FleetRegistry = world.fleet_registry()
	var fc_r: Dictionary = fleet_reg.create_fleet(
		PLAYER_FLEET_COASTAL, p_idx, p_acct, DEEP_PORT_ID,
		[sh_c1_r["ship"], sh_c2_r["ship"]], world.sea_chart(), INITIAL_ARRIVED_TICK
	)
	var fo_r: Dictionary = fleet_reg.create_fleet(
		PLAYER_FLEET_OCEAN, p_idx, p_acct, DEEP_PORT_ID,
		[sh_d1_r["ship"]], world.sea_chart(), INITIAL_ARRIVED_TICK
	)
	if not (_check_ok(fc_r, "create_fleet coastal", fails) and _check_ok(fo_r, "create_fleet ocean", fails)):
		return {}

	var acct_eng: Accounting = world.accounting_engine()
	acct_eng.capture_initial_baselines(world.to_accounting_ctx())

	var steps: Dictionary = {}

	# Step A：手動買貨、卸入玩家倉、自玩家倉回裝、直接賣出市場
	_check_ok(world.player_buy_for_fleet(PLAYER_FLEET_COASTAL, GOOD_SALT, QTY_BUY_SALT_RAW), "player_buy_for_fleet salt", fails)
	_check_ok(world.player_unload_to_warehouse(PLAYER_FLEET_COASTAL, GOOD_SALT, QTY_UNLOAD_SALT_RAW), "player_unload_to_warehouse salt", fails)
	_check_ok(world.player_load_from_warehouse(PLAYER_FLEET_COASTAL, GOOD_SALT, QTY_LOAD_SALT_RAW), "player_load_from_warehouse salt", fails)
	_check_ok(world.player_sell_from_fleet(PLAYER_FLEET_COASTAL, GOOD_SALT, QTY_SELL_SALT_RAW), "player_sell_from_fleet salt", fails)
	steps["after_manual_trade_and_wh"] = _snapshot_player_state(world, p_idx, p_acct)

	# Step B：船隊拆分與合併
	_check_ok(
		world.player_split_fleet(PLAYER_FLEET_COASTAL, PLAYER_FLEET_SPLIT, [PLAYER_SHIP_C2], {GOOD_SALT: QTY_TRANSFER_SALT_RAW}),
		"player_split_fleet", fails
	)
	steps["after_split"] = _snapshot_player_state(world, p_idx, p_acct)
	_check_ok(world.player_merge_fleets(PLAYER_FLEET_COASTAL, PLAYER_FLEET_SPLIT), "player_merge_fleets", fails)
	steps["after_merge"] = _snapshot_player_state(world, p_idx, p_acct)

	# Step C：雙港自動航線 ＋ 淺港駁船 ＋ 暫停／恢復 ＋ 手動修船
	var act_buy: Dictionary = AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, GOOD_TIMBER, QTY_ROUTE_TIMBER_RAW)
	var act_sell: Dictionary = AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, GOOD_TIMBER, null)
	if act_buy.is_empty() or act_sell.is_empty():
		fails.append("AutoRoute.make_action failed: %s" % Int128Math.take_error())
		return {}
	var stop_deep: Dictionary = AutoRoute.make_stop(DEEP_PORT_ID, [act_buy])
	var stop_shallow: Dictionary = AutoRoute.make_stop(SHALLOW_PORT_ID, [act_sell])
	var route_ctrl: Variant = AutoRoute.create_route(
		[stop_deep, stop_shallow], world.sea_chart(), ROUTE_START_STOP_INDEX, true, false
	)
	if route_ctrl == null:
		fails.append("AutoRoute.create_route failed: %s" % Int128Math.take_error())
		return {}

	_check_ok(world.set_player_auto_route(PLAYER_FLEET_OCEAN, route_ctrl as AutoRoute.RouteController), "set_player_auto_route", fails)
	_check_ok(world.pause_player_auto_route(PLAYER_FLEET_OCEAN), "pause_player_auto_route", fails)
	_check_ok(world.advance_tick(), "advance_tick paused", fails)
	_check_ok(world.resume_player_auto_route(PLAYER_FLEET_OCEAN), "resume_player_auto_route", fails)

	var ticks_autoroute: int = 0
	var seen_shallow: bool = false
	while ticks_autoroute < MAX_WAIT_TICKS:
		var t_r: Dictionary = world.advance_tick()
		if not _check_ok(t_r, "autoroute tick", fails):
			return {}
		ticks_autoroute += 1
		var fl_o: Fleet.FleetInstance = fleet_reg.get_fleet(PLAYER_FLEET_OCEAN)
		if fl_o.current_port_id == SHALLOW_PORT_ID:
			seen_shallow = true
		if seen_shallow and fl_o.status == Fleet.STATUS_DOCKED and fl_o.current_port_id == DEEP_PORT_ID:
			break
	if ticks_autoroute >= MAX_WAIT_TICKS:
		fails.append("autoroute loop exceeded MAX_WAIT_TICKS")
		return {}
	world.clear_player_auto_route(PLAYER_FLEET_OCEAN)

	var rep_quote_res: Dictionary = world.quote_fleet_repair(PLAYER_FLEET_OCEAN)
	var rep_exec_res: Dictionary = world.player_repair_fleet(PLAYER_FLEET_OCEAN)
	if not (_check_ok(rep_quote_res, "quote_fleet_repair", fails) and _check_ok(rep_exec_res, "player_repair_fleet", fails)):
		return {}
	var after_rep: Dictionary = _snapshot_player_state(world, p_idx, p_acct)
	after_rep["ticks_autoroute"] = ticks_autoroute
	after_rep["repair_quoted_cost_raw"] = int((rep_quote_res["quote"] as Dictionary)["total_cost"])
	after_rep["repair_paid_raw"] = int((rep_exec_res["receipt"] as Dictionary)["net_paid_cost"])
	steps["after_autoroute_lighterage_repair"] = after_rep

	var ticks_repair_wait: int = 0
	while fleet_reg.get_fleet(PLAYER_FLEET_OCEAN).is_repairing(world.current_tick()):
		if ticks_repair_wait >= MAX_WAIT_TICKS:
			fails.append("repair_wait exceeded MAX_WAIT_TICKS")
			return {}
		if not _check_ok(world.advance_tick(), "repair wait tick", fails):
			return {}
		ticks_repair_wait += 1

	# Step D：造船四態
	var insp_res: Dictionary = world.inspect_shipyard(DEEP_PORT_ID)
	var sb_quote_res: Dictionary = world.quote_shipbuilding_order(DEEP_PORT_ID, SHIP_TYPE_SHALLOW)
	var order_a_res: Dictionary = world.player_order_ship(p_acct, DEEP_PORT_ID, SHIP_TYPE_SHALLOW)
	if not (_check_ok(insp_res, "inspect_shipyard", fails) and _check_ok(sb_quote_res, "quote_shipbuilding_order", fails) and _check_ok(order_a_res, "order_a", fails)):
		return {}
	var order_a_id: String = String((order_a_res["order"] as Dictionary)["order_id"])
	var cancel_a_res: Dictionary = world.player_cancel_shipbuilding_order(p_acct, order_a_id)
	if not _check_ok(cancel_a_res, "cancel_a", fails):
		return {}
	var after_a: Dictionary = _snapshot_player_state(world, p_idx, p_acct)
	after_a["inspect_tier"] = String((insp_res["snapshot"] as Dictionary)["tier"])
	after_a["quote_prepaid_raw"] = int((sb_quote_res["quote"] as Dictionary)["prepaid_price_raw"])
	after_a["cancel_a_refund_raw"] = int((cancel_a_res["receipt"] as Dictionary)["refund_amount_raw"])
	after_a["cancel_a_loss_raw"] = int((cancel_a_res["receipt"] as Dictionary)["sunk_loss_amount_raw"])
	steps["after_order_a_same_tick_cancel"] = after_a

	var min_stay_ticks: int = int(world.config()["port_min_stay_ticks"])
	var wait_dep: int = 0
	while world.current_tick() < fleet_reg.get_fleet(PLAYER_FLEET_COASTAL).earliest_departure_tick(min_stay_ticks):
		if wait_dep >= MAX_WAIT_TICKS:
			fails.append("wait_dep exceeded MAX_WAIT_TICKS")
			return {}
		if not _check_ok(world.advance_tick(), "wait depart deep", fails):
			return {}
		wait_dep += 1
	_check_ok(world.player_depart_fleet(PLAYER_FLEET_COASTAL, SHALLOW_PORT_ID), "depart to shallow", fails)
	var ticks_to_shallow: int = 0
	while fleet_reg.get_fleet(PLAYER_FLEET_COASTAL).status != Fleet.STATUS_DOCKED:
		if ticks_to_shallow >= MAX_WAIT_TICKS:
			fails.append("ticks_to_shallow exceeded MAX_WAIT_TICKS")
			return {}
		if not _check_ok(world.advance_tick(), "sail to shallow", fails):
			return {}
		ticks_to_shallow += 1

	_check_ok(world.player_buy_for_fleet(PLAYER_FLEET_COASTAL, GOOD_TOOLS, QTY_BUY_TOOLS_RAW), "buy tools", fails)
	var ticks_wait_shallow: int = 0
	while world.current_tick() < fleet_reg.get_fleet(PLAYER_FLEET_COASTAL).earliest_departure_tick(min_stay_ticks):
		if ticks_wait_shallow >= MAX_WAIT_TICKS:
			fails.append("ticks_wait_shallow exceeded MAX_WAIT_TICKS")
			return {}
		if not _check_ok(world.advance_tick(), "wait shallow stay", fails):
			return {}
		ticks_wait_shallow += 1
	_check_ok(world.player_depart_fleet(PLAYER_FLEET_COASTAL, DEEP_PORT_ID), "depart to deep", fails)
	var ticks_to_deep: int = 0
	while fleet_reg.get_fleet(PLAYER_FLEET_COASTAL).status != Fleet.STATUS_DOCKED:
		if ticks_to_deep >= MAX_WAIT_TICKS:
			fails.append("ticks_to_deep exceeded MAX_WAIT_TICKS")
			return {}
		if not _check_ok(world.advance_tick(), "sail to deep", fails):
			return {}
		ticks_to_deep += 1

	var order_b_res: Dictionary = world.player_order_ship(p_acct, DEEP_PORT_ID, SHIP_TYPE_DEEP)
	if not _check_ok(order_b_res, "order_b", fails):
		return {}
	var order_b_id: String = String((order_b_res["order"] as Dictionary)["order_id"])
	_check_ok(world.advance_tick(), "activate order_b", fails)

	var disp_res: Dictionary = world.get_port_market_sell_display(DEEP_PORT_ID, GOOD_TOOLS, p_acct)
	var sell_res: Dictionary = world.sell_fleet_cargo_at_port(PLAYER_FLEET_COASTAL, GOOD_TOOLS, QTY_SELL_TOOLS_RAW)
	var cancel_b_res: Dictionary = world.player_cancel_shipbuilding_order(p_acct, order_b_id)
	if not (_check_ok(disp_res, "sell_display tools", fails) and _check_ok(sell_res, "sell_fleet_cargo tools", fails) and _check_ok(cancel_b_res, "cancel_b", fails)):
		return {}
	var after_b: Dictionary = _snapshot_player_state(world, p_idx, p_acct)
	after_b["ticks_repair_wait"] = ticks_repair_wait
	after_b["ticks_to_shallow"] = ticks_to_shallow
	after_b["ticks_wait_shallow"] = ticks_wait_shallow
	after_b["ticks_to_deep"] = ticks_to_deep
	after_b["tools_display_urgent_qty_raw"] = int((disp_res["snapshot"] as Dictionary)["urgent_remaining_qty_raw"])
	after_b["tools_unified_sold_raw"] = int(sell_res["total_sold_qty_raw"])
	after_b["tools_unified_net_raw"] = int(sell_res["total_net_cash_delta_raw"])
	after_b["tools_bo_receipt_count"] = (sell_res["buy_order_receipts"] as Array).size()
	after_b["cancel_b_refund_raw"] = int((cancel_b_res["receipt"] as Dictionary)["refund_amount_raw"])
	after_b["cancel_b_loss_raw"] = int((cancel_b_res["receipt"] as Dictionary)["sunk_loss_amount_raw"])
	steps["after_order_b_gather_unified_sell_cancel"] = after_b

	var order_c_res: Dictionary = world.player_order_ship(p_acct, DEEP_PORT_ID, SHIP_TYPE_SHALLOW, PLAYER_FLEET_COASTAL)
	if not _check_ok(order_c_res, "order_c", fails):
		return {}
	var order_c_id: String = String((order_c_res["order"] as Dictionary)["order_id"])
	var days_for_build: int = 0
	for _i in range(MAX_BUILD_WAIT_DAYS):
		if not _check_ok(world.advance_day(), "build wait day", fails):
			return {}
		days_for_build += 1
		var ready: bool = false
		for o_v in world.list_shipbuilding_orders(null, p_acct, null):
			var o_d: Dictionary = o_v
			if String(o_d["order_id"]) == order_c_id and String(o_d["status"]) == "ready_for_pickup":
				ready = true
				break
		if ready:
			break

	var claim_res: Dictionary = world.player_claim_shipbuilding_order(p_acct, order_c_id, PLAYER_FLEET_COASTAL)
	var last_rep: Dictionary = world.advance_day()
	if not (_check_ok(claim_res, "claim order_c", fails) and _check_ok(last_rep, "final advance_day", fails)):
		return {}

	var acct_ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(acct_ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(acct_ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(acct_ctx)
	var last_st: Dictionary = last_rep["settlement"]
	var after_c: Dictionary = _snapshot_player_state(world, p_idx, p_acct)
	after_c["days_for_build"] = days_for_build
	after_c["claimed_ship_id"] = String((claim_res["receipt"] as Dictionary)["ship_id"])
	after_c["claimed_fleet_id"] = String((claim_res["receipt"] as Dictionary)["fleet_id"])
	after_c["cash_recon_max_diff_raw"] = int(cash_recon["max_abs_diff_raw"])
	after_c["fleet_recon_max_diff_raw"] = int(fleet_recon["max_abs_diff_raw"])
	after_c["lord_div_recon_max_diff_raw"] = int(lord_recon["max_abs_diff_raw"])
	after_c["money_imbalance_raw"] = int((last_st["money_conservation"] as Dictionary)["imbalance_raw"])
	after_c["goods_all_conserved"] = _goods_all_conserved(last_st["global_goods_conservation"])
	steps["after_order_c_claim_and_settle"] = after_c

	return {
		"player_id": PLAYER_ENTITY_ID,
		"player_init_cash_raw": PLAYER_INIT_CASH_RAW,
		"deep_port_id": DEEP_PORT_ID,
		"shallow_port_id": SHALLOW_PORT_ID,
		"steps": steps,
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var s14: Dictionary = _run_16city_scenario(g["scenario_16city_14d"] as Dictionary, fails, true)
	var s2: Dictionary = _run_16city_scenario(g["scenario_16city_2d_no_dispersion"] as Dictionary, fails, false)
	var sp: Dictionary = _run_player_ops_scenario(fails)
	return {
		"schema_version": EXPECTED_SCHEMA_VERSION,
		"source_tag": EXPECTED_SOURCE_TAG,
		"scenario_16city_14d": s14,
		"scenario_16city_2d_no_dispersion": s2,
		"scenario_player_ops": sp,
	}
