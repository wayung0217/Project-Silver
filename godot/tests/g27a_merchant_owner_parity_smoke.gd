extends SceneTree
## G27A 商號業主平權 Godot 無頭對拍測試（與 tests/test_merchant_owner_parity.py 1:1 零浮點對齊）：
## 1. TRADER 私家邏輯商棧、倉船免稅互搬與跨商號／跨型別隔離檢核。
## 2. MerchantAutoRoute 嚴守 TRADER 自身延遲私簿（零偷看 PLAYER 私簿）與同靠港防刷分硬鎖。
## 3. TRADER 自費立項二級織布坊（ws_cloth）與 40 床私家民宅，由私倉＋停港船艙直投補料完工，
##    並掛載 3 站循環 MerchantAutoRoute 推進 45 天（1,080 ticks），驗證 0 raw 雙重守恆、
##    0 raw 會計對帳誤差與 Python 黃金基準數值逐項 0 raw 吻合。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Construction = preload("res://core/economy/construction.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const World = preload("res://core/world/world.gd")

const MONEY_SCALE: int = 100
const QTY_SCALE: int = 1000
const TICKS_PER_DAY: int = 24
const SIM_DAYS: int = 45
const PORT_MIN_STAY_TICKS: int = 4
const MIN_VOYAGE_TICKS: int = 1
const TRADER_ID: String = "rival_g27a"
const OTHER_TRADER_ID: String = "rival_other"
const PLAYER_ID: String = "player_1"
const START_CASH_RAW: int = 5000000
const CITY_INIT_CASH_RAW: int = 1000000
const TREASURY_INIT_CASH_RAW: int = 500000

const PY_EXPECTED_TRADER_CASH_RAW: int = 8561720
const PY_EXPECTED_TREASURY_CASH_RAW: int = 540100
const PY_EXPECTED_WH_NB_HEMP_RAW: int = 606000
const PY_EXPECTED_WH_NB_CLOTH_RAW: int = 6000
const PY_EXPECTED_CLOTH_PRODUCED: int = 252000
const PY_EXPECTED_HEMP_USED: int = 504000
const PY_EXPECTED_RENT_RECEIVED: int = 129000
const PY_EXPECTED_LAND_RENT_PAID: int = 17200
const PY_EXPECTED_ROUTE_HEMP_BOUGHT: int = 1080000
const PY_EXPECTED_ROUTE_CLOTH_SOLD: int = 240000

var _failures: Array[String] = []


class FakeSnap extends RefCounted:
	var observed_tick: int = 10
	var trade_tax_rate: PackedInt64Array = IntFrac.make(2, 100)

	func stock_of(_gid: String) -> int:
		return 1000

	func consumption_of(_gid: String) -> Array:
		return [20, 1]

	func is_specialty(_gid: String) -> bool:
		return false


class FakeIntelHook extends RefCounted:
	var player_id: String = ""
	var queried_owners: Array = []

	func _init(p_player_id: String) -> void:
		player_id = p_player_id

	func owner_ledger_snapshot(owner_ref: Array) -> Dictionary:
		queried_owners.append(owner_ref.duplicate())
		if owner_ref.size() >= 2 and String(owner_ref[0]) == "player" and String(owner_ref[1]) == player_id:
			return {"yuegang": FakeSnap.new()}
		return {}

	func on_fleet_arrival(_ctx: Dictionary, _fl: Variant, _port_id: String, _tick_idx: int) -> Dictionary:
		return {"ok": true}


func _check(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)
		push_error("FAIL: " + msg)


func _make_profile(base_val: int) -> Dictionary:
	var floor_val: int = maxi(1, base_val / 5)
	return Pricing.make_profile({
		Pricing.P_BASE_PRICE: IntFrac.from_int(base_val),
		Pricing.P_FLOOR: IntFrac.from_int(floor_val),
		Pricing.P_CEILING: IntFrac.from_int(base_val * 3),
		Pricing.P_ELASTICITY: IntFrac.make(1, 4),
		Pricing.P_BAND0_WIDTH: IntFrac.from_int(3),
		Pricing.P_BAND1_WIDTH: IntFrac.from_int(7),
		Pricing.P_BAND2_BASE_WIDTH: IntFrac.from_int(10),
		Pricing.P_SPECIALTY_MULT: IntFrac.from_int(2),
		Pricing.P_BAND2_HALF_SWING: IntFrac.make(5, 100),
		Pricing.P_BAND1_SWING: IntFrac.make(25, 100),
	})


func _make_sea_chart() -> SeaChart:
	var res: Dictionary = SeaChart.create_from_spec(
		[
			["dengzhou", SeaChart.NODE_PORT],
			["ningbo", SeaChart.NODE_PORT],
			["yuegang", SeaChart.NODE_PORT],
		],
		[
			["dengzhou", "ningbo", "20", false, null],
			["ningbo", "yuegang", "20", false, null],
			["yuegang", "dengzhou", "20", false, null],
		]
	)
	_check(bool(res.get("ok", false)), "SeaChart create_from_spec ok")
	return res["chart"] as SeaChart


func _make_ship_type() -> Dictionary:
	var res: Dictionary = Fleet.make_ship_type({
		"ship_type_id": "fuchuan",
		"speed_cells_per_tick": [5, 1],
		"cargo_capacity": [200, 1],
		"crew_wage_per_day": [4, 10],
		"min_crew": 4,
		"standard_crew": 4,
		"max_crew": 12,
		"sailor_wage_per_day": [1, 10],
		"base_price": [1000, 1],
		"reference_price": [1000, 1],
	})
	_check(bool(res.get("ok", false)), "make_ship_type ok")
	return res["ship_type"] as Dictionary


func _ensure_account(led: Ledger, atype: int, entity_id: String, init_raw: int) -> int:
	var existing: int = led.find_account(atype, entity_id)
	if existing >= 0:
		return existing
	return led.register_account(atype, entity_id, init_raw)


func _make_city(
		cid: String,
		led: Ledger,
		pmodel: Pricing,
		goods_stock: Dictionary,
		specialties: Array) -> Simulation:
	var city_idx: int = _ensure_account(led, Ledger.AccountType.CITY, cid, CITY_INIT_CASH_RAW)
	var lord_idx: int = _ensure_account(led, Ledger.AccountType.CITY_LORD, cid, CITY_INIT_CASH_RAW)
	var treasury_idx: int = _ensure_account(led, Ledger.AccountType.CITY_TREASURY, cid, TREASURY_INIT_CASH_RAW)
	var gov_idx: int = _ensure_account(led, Ledger.AccountType.GOV, "ming", 0)

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(QTY_SCALE, MONEY_SCALE)
	var city_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
	for gid_v in goods_stock:
		var gid: String = String(gid_v)
		var q_whole: int = int(goods_stock[gid_v])
		var bp_frac: PackedInt64Array = pmodel.base_price_of(gid)
		var bp_num: int = bp_frac[0]
		var bp_den: int = bp_frac[1]
		var unit_raw: int = (bp_num * MONEY_SCALE + bp_den - 1) / bp_den
		city_wh.initialize_cold_start(gid, q_whole * QTY_SCALE, unit_raw)

	var cfg_res: Dictionary = Simulation.make_config({
		"money_scale": MONEY_SCALE,
		"qty_scale": QTY_SCALE,
		"trade_tax_rate": [2, 100],
		"inactive_city_workshop_weight": [1, 2],
		"per_capita_consumption": {
			Settlement.ResidentClass.POOR: {"rice": [1, 10], "cloth": [1, 20]},
			Settlement.ResidentClass.MIDDLE: {"rice": [1, 10], "cloth": [1, 10]},
			Settlement.ResidentClass.ELITE: {"rice": [1, 10], "cloth": [1, 10]},
			Settlement.ResidentClass.RICH: {"rice": [1, 10], "cloth": [1, 10]},
		},
		"necessity_shortage_penalties": {},
		"consumer_good_bonuses": {},
		"wages_by_class": {
			Settlement.ResidentClass.POOR: [1, 2],
			Settlement.ResidentClass.MIDDLE: [1, 1],
			Settlement.ResidentClass.ELITE: [2, 1],
		},
		"rents_by_class": {
			Settlement.ResidentClass.POOR: [1, 5],
			Settlement.ResidentClass.MIDDLE: [2, 5],
			Settlement.ResidentClass.ELITE: [4, 5],
			Settlement.ResidentClass.RICH: [1, 1],
		},
		"satisfaction_config": {
			"sat_max": [100, 1],
			"base_cap": [60, 1],
			"migration_threshold": [40, 1],
			"rise_step": [2, 1],
			"fall_step": [2, 1],
			"shortage_min_speed_ratio": [1, 2],
		},
		"population_flow_config": {
			"sat_max": [100, 1],
			"migration_threshold": [40, 1],
			"leave_threshold": [20, 1],
			"rich_demote_threshold": [20, 1],
			"daily_upgrade_rate_cap": [0, 1],
			"daily_unemployed_demote_ratio": [0, 1],
			"migration_speed_per_point": [0, 1],
			"unemployed_poor_migration_threshold": 100,
			"leave_speed_per_point": [0, 1],
			"rich_demote_speed_per_point": [0, 1],
			"poor_floor_vacancy_ratio": [0, 1],
		},
		"city_trade_tax_share": [1, 1],
		"land_rent_enabled": true,
		"housing_land_rent_by_zone": {
			Construction.RING_INNER_CORE: [2, 1],
			Construction.RING_CITY_OUTER: [1, 1],
			Construction.RING_SUBURB: [1, 2],
		},
		"workshop_land_rent_by_tier": {
			1: [1, 1],
			2: [2, 1],
			3: [3, 1],
		},
		"housing_standard_beds": 40,
	})
	_check(bool(cfg_res.get("ok", false)), "Simulation.make_config ok: " + str(cfg_res.get("error", "")))

	var crules_res: Dictionary = Construction.make_rules_config({
		"city_safety_reserve_days": [0, 1],
		"buy_order_price_multiplier": [12, 10],
		"player_safety_reserve_days": [0, 1],
		"city_wallet_gate_enabled": false,
		"city_wallet_safety_reserve": [0, 1],
	})
	_check(bool(crules_res.get("ok", false)), "Construction.make_rules_config ok")

	var hb_res: Dictionary = Simulation.make_housing_building_spec({
		"building_id": "h_city_" + cid,
		"owner_account": ["city_lord", cid],
		"beds": 200,
		"location_score": 60,
		"zone_ring": Construction.RING_CITY_OUTER,
	}, led)
	_check(bool(hb_res.get("ok", false)), "make_housing_building_spec ok")

	var quota: Variant = Construction.create_housing_zone_quota(100, 60, 40, 200, 200, 0, 200, 0)
	_check(quota != null, "create_housing_zone_quota ok")

	var sim_res: Dictionary = Simulation.create({
		"city_id": cid,
		"config": cfg_res["config"],
		"price_model": pmodel,
		"tracked_goods": goods_stock.keys(),
		"specialty_goods": specialties,
		"initial_populations": {
			Settlement.ResidentClass.POOR: 120,
			Settlement.ResidentClass.MIDDLE: 80,
			Settlement.ResidentClass.ELITE: 20,
			Settlement.ResidentClass.RICH: 10,
		},
		"initial_satisfactions": {
			Settlement.ResidentClass.POOR: [60, 1],
			Settlement.ResidentClass.MIDDLE: [60, 1],
			Settlement.ResidentClass.ELITE: [60, 1],
			Settlement.ResidentClass.RICH: [60, 1],
		},
		"housing_buildings": [hb_res["building"]],
		"workshops": [],
		"ledger": led,
		"warehouse_registry": wh_reg,
		"city_account": city_idx,
		"gov_account": gov_idx,
		"city_warehouse": city_wh,
		"housing_zone_quota": quota,
		"construction_rules": crules_res["config"],
		"municipal_treasury_account": treasury_idx,
		"city_lord_account": lord_idx,
	})
	_check(bool(sim_res.get("ok", false)), "Simulation.create ok for " + cid + ": " + str(sim_res.get("error", "")))
	return sim_res["simulation"] as Simulation


func _build_fixture() -> Dictionary:
	var led: Ledger = Ledger.new(MONEY_SCALE)
	var pmodel: Pricing = Pricing.new({
		"rice": _make_profile(10),
		"hemp": _make_profile(20),
		"cloth": _make_profile(60),
		"timber": _make_profile(15),
		"bricks": _make_profile(25),
	}, QTY_SCALE)
	var acct_res: Dictionary = Accounting.create(MONEY_SCALE, QTY_SCALE)
	_check(bool(acct_res.get("ok", false)), "Accounting.create ok")
	var acct: Accounting = acct_res["engine"] as Accounting

	var trader_idx: int = led.register_account(Ledger.AccountType.TRADER, TRADER_ID, START_CASH_RAW)
	var other_idx: int = led.register_account(Ledger.AccountType.TRADER, OTHER_TRADER_ID, CITY_INIT_CASH_RAW)
	var player_idx: int = led.register_account(Ledger.AccountType.PLAYER, PLAYER_ID, CITY_INIT_CASH_RAW)
	var trader_ref: Array = ["trader", TRADER_ID]
	var other_ref: Array = ["trader", OTHER_TRADER_ID]
	var player_ref: Array = ["player", PLAYER_ID]

	var dz: Simulation = _make_city("dengzhou", led, pmodel, {"rice": 600, "hemp": 1200, "cloth": 80, "timber": 500, "bricks": 500}, ["hemp"])
	var nb: Simulation = _make_city("ningbo", led, pmodel, {"rice": 600, "hemp": 100, "cloth": 200, "timber": 500, "bricks": 500}, ["cloth"])
	var yg: Simulation = _make_city("yuegang", led, pmodel, {"rice": 600, "hemp": 100, "cloth": 10, "timber": 500, "bricks": 500}, [])

	var chart: SeaChart = _make_sea_chart()
	var fleet_reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(QTY_SCALE, MONEY_SCALE)
	var ship_type: Dictionary = _make_ship_type()
	var s1: Dictionary = Fleet.make_ship("sh_rival_1", ship_type)["ship"]
	var s2: Dictionary = Fleet.make_ship("sh_player_1", ship_type)["ship"]
	var s3: Dictionary = Fleet.make_ship("sh_other_1", ship_type)["ship"]

	var f_res: Dictionary = fleet_reg.create_fleet("fl_rival_g27a", trader_idx, trader_ref, "ningbo", [s1], chart, 0)
	var pf_res: Dictionary = fleet_reg.create_fleet("fl_player_1", player_idx, player_ref, "ningbo", [s2], chart, 0)
	var of_res: Dictionary = fleet_reg.create_fleet("fl_rival_other", other_idx, other_ref, "ningbo", [s3], chart, 0)
	_check(bool(f_res.get("ok", false)) and bool(pf_res.get("ok", false)) and bool(of_res.get("ok", false)), "create_fleet ok")

	var w_res: Dictionary = World.create({
		"config": {
			"ticks_per_day": TICKS_PER_DAY,
			"port_min_stay_ticks": PORT_MIN_STAY_TICKS,
			"min_voyage_ticks": MIN_VOYAGE_TICKS,
			"qty_scale": QTY_SCALE,
			"money_scale": MONEY_SCALE,
			"default_good_cargo_space": [1, 1],
		},
		"cities": {"dengzhou": dz, "ningbo": nb, "yuegang": yg},
		"ledger": led,
		"sea_chart": chart,
		"fleet_registry": fleet_reg,
		"accounting_engine": acct,
	})
	_check(bool(w_res.get("ok", false)), "World.create ok: " + str(w_res.get("error", "")))
	var world: World = w_res["world"] as World

	var wh_tr_nb: Warehouse = nb.warehouse_registry().create_warehouse(Warehouse.OwnerType.TRADER, "ningbo", TRADER_ID)
	var wh_tr_dz: Warehouse = dz.warehouse_registry().create_warehouse(Warehouse.OwnerType.TRADER, "dengzhou", TRADER_ID)
	var wh_other_nb: Warehouse = nb.warehouse_registry().create_warehouse(Warehouse.OwnerType.TRADER, "ningbo", OTHER_TRADER_ID)
	var wh_player_nb: Warehouse = nb.warehouse_registry().create_warehouse(Warehouse.OwnerType.PLAYER, "ningbo", PLAYER_ID)
	acct.capture_initial_baselines(world.to_accounting_ctx())

	return {
		"world": world,
		"ledger": led,
		"acct": acct,
		"trader_idx": trader_idx,
		"trader_ref": trader_ref,
		"dz": dz,
		"nb": nb,
		"yg": yg,
		"fleet": f_res["fleet"],
		"player_fleet": pf_res["fleet"],
		"other_fleet": of_res["fleet"],
		"wh_tr_nb": wh_tr_nb,
		"wh_tr_dz": wh_tr_dz,
		"wh_other_nb": wh_other_nb,
		"wh_player_nb": wh_player_nb,
		"chart": chart,
		"fleet_reg": fleet_reg,
		"price_model": pmodel,
	}


func _total_goods_raw(world: World, gid: String) -> int:
	var total: int = 0
	for wh_v in world.all_warehouses():
		total += (wh_v as Warehouse).quantity_of(gid)
	for fl_v in world.fleet_registry().list_fleets():
		total += int((fl_v as Fleet.FleetInstance).cargo_hold.quantity_of(gid))
	return total


func _test_warehouse_owner_type_and_isolation() -> void:
	_check(Warehouse.OWNER_TYPE_VALUES[Warehouse.OwnerType.TRADER] == "trader", "OwnerType.TRADER string == 'trader'")
	_check(not Warehouse.is_private_merchant_owner_type(Warehouse.OwnerType.CITY), "CITY is not private merchant")
	_check(Warehouse.is_private_merchant_owner_type(Warehouse.OwnerType.PLAYER), "PLAYER is private merchant")
	_check(Warehouse.is_private_merchant_owner_type(Warehouse.OwnerType.TRADER), "TRADER is private merchant")

	var fx: Dictionary = _build_fixture()
	var nb: Simulation = fx["nb"]
	var fl: Fleet.FleetInstance = fx["fleet"]
	var pf: Fleet.FleetInstance = fx["player_fleet"]
	var ofl: Fleet.FleetInstance = fx["other_fleet"]
	var wh_tr_nb: Warehouse = fx["wh_tr_nb"]
	var wh_other_nb: Warehouse = fx["wh_other_nb"]
	var wh_player_nb: Warehouse = fx["wh_player_nb"]

	var buy_res: Dictionary = Fleet.fleet_buy_from_market(fl, nb.market(), 1, 0, "timber", 10 * QTY_SCALE)
	_check(not buy_res.is_empty(), "TRADER buy timber ok")
	var dep_res: int = Fleet.transfer_fleet_to_warehouse(fl, wh_tr_nb, "timber", 6 * QTY_SCALE)
	_check(dep_res >= 0, "TRADER fleet->wh transfer ok")
	_check(wh_tr_nb.quantity_of("timber") == 6 * QTY_SCALE, "wh timber == 6000")
	_check(int(fl.cargo_hold.quantity_of("timber")) == 4 * QTY_SCALE, "fleet timber == 4000")

	var load_res: int = Fleet.transfer_warehouse_to_fleet(fl, wh_tr_nb, 0, "timber", 2 * QTY_SCALE)
	_check(load_res >= 0, "TRADER wh->fleet transfer ok")
	_check(wh_tr_nb.quantity_of("timber") == 4 * QTY_SCALE, "wh timber == 4000")
	_check(int(fl.cargo_hold.quantity_of("timber")) == 6 * QTY_SCALE, "fleet timber == 6000")

	var bad_pairs: Array = [
		[fl, wh_other_nb],
		[fl, wh_player_nb],
		[fl, nb.city_warehouse()],
		[pf, wh_tr_nb],
		[ofl, wh_tr_nb],
	]
	for pair_v in bad_pairs:
		var pair: Array = pair_v
		var bad_ret: int = Fleet.transfer_warehouse_to_fleet(pair[0], pair[1], 0, "timber", QTY_SCALE)
		var err: String = Int128Math.take_error()
		_check(bad_ret < 0 and err == Fleet.ERR_OWNERSHIP, "reject invalid transfer with FleetOwnershipError, got: " + err)


func _test_auto_route_isolation_and_anti_wash() -> void:
	var fx: Dictionary = _build_fixture()
	var world: World = fx["world"]
	var nb: Simulation = fx["nb"]
	var dz: Simulation = fx["dz"]
	var led: Ledger = fx["ledger"]
	var fl: Fleet.FleetInstance = fx["fleet"]
	var wh_tr_nb: Warehouse = fx["wh_tr_nb"]
	var wh_tr_dz: Warehouse = fx["wh_tr_dz"]
	var chart: SeaChart = fx["chart"]
	var fleet_reg: Fleet.FleetRegistry = fx["fleet_reg"]

	var hook: FakeIntelHook = FakeIntelHook.new(PLAYER_ID)
	world.set("_intel_sync_hook", hook)

	var a_buy: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_BUY_FROM_MARKET, "hemp", null, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO
	)
	var a_sell: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_SELL_TO_MARKET, "hemp", null, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO
	)
	_check(AutoRoute.MerchantAutoRoute == AutoRoute.RouteController, "MerchantAutoRoute aliases RouteController")
	var route: AutoRoute.RouteController = AutoRoute.create_route(
		[
			AutoRoute.make_stop("ningbo", [a_buy]),
			AutoRoute.make_stop("yuegang", [a_sell]),
		],
		chart,
		0
	)
	var plan: Dictionary = AutoRoute.compute_stop_plan(
		fl, route, 0, nb.market(), wh_tr_nb, null, [1, 1], world
	)
	_check(not hook.queried_owners.is_empty(), "owner_ledger_snapshot was called")
	for q_v in hook.queried_owners:
		var q_ref: Array = q_v
		_check(String(q_ref[0]) == "trader" and String(q_ref[1]) == TRADER_ID, "TRADER must only query own ledger")
	var action_plans: Array = plan.get("action_plans", [])
	_check(not action_plans.is_empty(), "action_plans non-empty")
	_check(String((action_plans[0] as Dictionary).get("fog_tier", "")) == "fog", "fog_tier must be fog")

	var buy_c: Dictionary = Fleet.fleet_buy_from_market(fl, nb.market(), 1, 0, "cloth", 10 * QTY_SCALE)
	_check(not buy_c.is_empty(), "buy cloth for anti-wash ok")
	var dep: Dictionary = fleet_reg.depart_fleet(fl.fleet_id, "dengzhou", chart, PORT_MIN_STAY_TICKS, PORT_MIN_STAY_TICKS, MIN_VOYAGE_TICKS)
	_check(bool(dep.get("ok", false)), "depart_fleet ok")
	var arr_tick: int = PORT_MIN_STAY_TICKS
	while fl.status == Fleet.STATUS_SAILING:
		arr_tick += 1
		fl.advance_voyage_tick(arr_tick, MIN_VOYAGE_TICKS)

	var wash_sell: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_SELL_TO_MARKET, "cloth", 5 * QTY_SCALE, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_FIXED, 5 * QTY_SCALE
	)
	var wash_buy: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_BUY_FROM_MARKET, "cloth", 5 * QTY_SCALE, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_FIXED, 5 * QTY_SCALE
	)
	var wash_route: AutoRoute.RouteController = AutoRoute.create_route(
		[
			AutoRoute.make_stop("dengzhou", [wash_sell, wash_buy]),
			AutoRoute.make_stop("ningbo", []),
		],
		chart,
		0
	)
	var exec_res: Dictionary = AutoRoute.execute_merchant_auto_route_at_port(
		fl, wash_route, dz.market(), wh_tr_dz, led, 1, arr_tick, PORT_MIN_STAY_TICKS, null, [1, 1]
	)
	_check(bool(exec_res.get("ok", false)), "anti-wash execute ok")
	var sell_qty: int = 0
	var buy_qty: int = 0
	for r_v in exec_res.get("records", []):
		var r: Dictionary = r_v
		if String(r.get("good_id", "")) == "cloth":
			if String(r.get("action_type", "")) == AutoRoute.ACTION_SELL_TO_MARKET:
				sell_qty += int(r.get("executed_qty_raw", 0))
			elif String(r.get("action_type", "")) == AutoRoute.ACTION_BUY_FROM_MARKET:
				buy_qty += int(r.get("executed_qty_raw", 0))
	_check(sell_qty == 5000, "anti-wash sell_qty == 5000, got " + str(sell_qty))
	_check(buy_qty == 0, "anti-wash buy_qty == 0, got " + str(buy_qty))


func _test_45_day_parity() -> void:
	var fx: Dictionary = _build_fixture()
	var world: World = fx["world"]
	var led: Ledger = fx["ledger"]
	var acct: Accounting = fx["acct"]
	var trader_idx: int = int(fx["trader_idx"])
	var trader_ref: Array = fx["trader_ref"]
	var nb: Simulation = fx["nb"]
	var fl: Fleet.FleetInstance = fx["fleet"]
	var wh_tr_nb: Warehouse = fx["wh_tr_nb"]
	var wh_tr_dz: Warehouse = fx["wh_tr_dz"]
	var chart: SeaChart = fx["chart"]
	var fleet_reg: Fleet.FleetRegistry = fx["fleet_reg"]
	var pmodel: Pricing = fx["price_model"]

	var base_prices: Dictionary = {}
	for gid in ["timber", "bricks", "hemp", "cloth", "rice"]:
		var bp_f: PackedInt64Array = pmodel.base_price_of(gid)
		base_prices[gid] = [bp_f[0], bp_f[1]]

	var init_goods: Dictionary = {}
	for gid in ["timber", "bricks", "hemp", "cloth", "rice"]:
		init_goods[gid] = _total_goods_raw(world, gid)

	var treasury_idx: int = led.find_account(Ledger.AccountType.CITY_TREASURY, "ningbo")
	var treasury_start: int = led.balance_of(treasury_idx)

	# 1. 買建材並立項織布坊 ws_cloth 與 40 床私家民宅
	var bt: Dictionary = Fleet.fleet_buy_from_market(fl, nb.market(), 0, 0, "timber", 10 * QTY_SCALE)
	var bb: Dictionary = Fleet.fleet_buy_from_market(fl, nb.market(), 0, 0, "bricks", 10 * QTY_SCALE)
	acct.consume_events(bt.get("accounting_events", []))
	acct.consume_events(bb.get("accounting_events", []))
	Fleet.transfer_fleet_to_warehouse(fl, wh_tr_nb, "timber", 5 * QTY_SCALE)
	Fleet.transfer_fleet_to_warehouse(fl, wh_tr_nb, "bricks", 5 * QTY_SCALE)

	var ws_res: Dictionary = nb.start_workshop_construction({
		"owner_account": trader_ref,
		"owner_warehouse": wh_tr_nb,
		"worker_class": Settlement.ResidentClass.MIDDLE,
		"max_workers": 30,
		"output_good_id": "cloth",
		"full_output_qty_raw": 6 * QTY_SCALE,
		"full_input_demands": [["hemp", 12 * QTY_SCALE]],
		"required_materials": {"timber": 4 * QTY_SCALE, "bricks": 4 * QTY_SCALE},
		"base_prices": base_prices,
		"total_build_days": 2,
		"cash_cost_raw": 200 * MONEY_SCALE,
		"round_index": 0,
		"workshop_id": "ws_rival_cloth",
		"recipe_id": "ws_cloth",
		"tier": 2,
	})
	_check(bool(ws_res.get("ok", false)), "start_workshop_construction ok: " + str(ws_res.get("error", "")))
	var h_res: Dictionary = nb.start_housing_construction({
		"owner_account": trader_ref,
		"owner_warehouse": wh_tr_nb,
		"beds": 40,
		"required_materials": {"timber": 4 * QTY_SCALE, "bricks": 4 * QTY_SCALE},
		"base_prices": base_prices,
		"total_build_days": 2,
		"cash_cost_raw": 150 * MONEY_SCALE,
		"round_index": 0,
		"building_id": "h_rival_40",
	})
	_check(bool(h_res.get("ok", false)), "start_housing_construction ok: " + str(h_res.get("error", "")))

	var cm: Construction = nb.construction_manager() as Construction
	for p_res in [ws_res, h_res]:
		var pid: String = String((p_res["project"] as Dictionary)["project_id"])
		var cur_p: Dictionary = cm.get_project(pid)
		if String(cur_p["status"]) != Construction.STATUS_GATHERING_MATERIALS:
			continue
		for req_pair_v in (cur_p["required_materials"] as Array):
			var req_pair: Array = req_pair_v
			var gid: String = String(req_pair[0])
			var gap_raw: int = Construction.project_shortfall_of(cur_p, gid)
			if gap_raw > 0:
				var sup_res: Dictionary = nb.supply_construction_project_from_fleet(pid, fl, gid, gap_raw, 0)
				_check(bool(sup_res.get("ok", false)), "supply_from_fleet ok for " + gid + ": " + str(sup_res.get("error", "")))
				cur_p = cm.get_project(pid)
	var ws_pid: String = String((ws_res["project"] as Dictionary)["project_id"])
	var h_pid: String = String((h_res["project"] as Dictionary)["project_id"])
	_check(String(cm.get_project(ws_pid)["status"]) == Construction.STATUS_BUILDING, "ws_proj status == BUILDING")
	_check(String(cm.get_project(h_pid)["status"]) == Construction.STATUS_BUILDING, "h_proj status == BUILDING")

	# 2. 預存原麻並掛載 3 站循環 MerchantAutoRoute
	var bh: Dictionary = Fleet.fleet_buy_from_market(fl, nb.market(), 0, 0, "hemp", 30 * QTY_SCALE)
	acct.consume_events(bh.get("accounting_events", []))
	Fleet.transfer_fleet_to_warehouse(fl, wh_tr_nb, "hemp", 30 * QTY_SCALE)

	var a_buy_hemp: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_BUY_FROM_MARKET, "hemp", 24 * QTY_SCALE, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_FIXED, 24 * QTY_SCALE
	)
	var a_unload_hemp: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "hemp", 24 * QTY_SCALE, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_FIXED, 24 * QTY_SCALE
	)
	var a_load_cloth: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "cloth", 20 * QTY_SCALE, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_FIXED, 20 * QTY_SCALE
	)
	var a_sell_cloth: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_SELL_TO_MARKET, "cloth", 20 * QTY_SCALE, null, null, null, false,
		AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_FIXED, 20 * QTY_SCALE
	)
	var route: AutoRoute.RouteController = AutoRoute.create_route(
		[
			AutoRoute.make_stop("dengzhou", [a_buy_hemp]),
			AutoRoute.make_stop("ningbo", [a_unload_hemp, a_load_cloth]),
			AutoRoute.make_stop("yuegang", [a_sell_cloth]),
		],
		chart,
		0
	)
	var wh_by_port: Dictionary = {"ningbo": wh_tr_nb, "dengzhou": wh_tr_dz, "yuegang": null}

	# 3. 推進 45 天（1,080 ticks）
	var total_cloth_produced: int = 0
	var total_hemp_used: int = 0
	var total_rent_received: int = 0
	var total_land_rent_paid: int = 0
	var total_route_hemp_bought: int = 0
	var total_route_cloth_sold: int = 0

	for tick in range(1, SIM_DAYS * TICKS_PER_DAY + 1):
		var tick_rep: Dictionary = world.advance_tick()
		_check(bool(tick_rep.get("ok", false)), "advance_tick ok at " + str(tick) + ": " + str(tick_rep.get("error", "")))
		var round_idx: int = int(tick_rep["day_index"])
		if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			var pid: String = String(fl.current_port_id)
			var city: Simulation = world.get_city(pid)
			var exec_r: Dictionary = AutoRoute.execute_merchant_auto_route_at_port(
				fl, route, city.market(), wh_by_port[pid], led, round_idx, tick, PORT_MIN_STAY_TICKS, null, [1, 1]
			)
			_check(bool(exec_r.get("ok", false)), "route exec ok at tick " + str(tick))
			acct.consume_events(exec_r.get("accounting_events", []))
			for rec_v in exec_r.get("records", []):
				var rec: Dictionary = rec_v
				if String(rec.get("good_id", "")) == "hemp" and String(rec.get("action_type", "")) == AutoRoute.ACTION_BUY_FROM_MARKET:
					total_route_hemp_bought += int(rec.get("executed_qty_raw", 0))
				if String(rec.get("good_id", "")) == "cloth" and String(rec.get("action_type", "")) == AutoRoute.ACTION_SELL_TO_MARKET:
					total_route_cloth_sold += int(rec.get("executed_qty_raw", 0))
			var next_port: Variant = exec_r.get("next_port_id", null)
			if next_port != null:
				var dep_r: Dictionary = fleet_reg.depart_fleet(fl.fleet_id, String(next_port), chart, tick, PORT_MIN_STAY_TICKS, MIN_VOYAGE_TICKS)
				_check(bool(dep_r.get("ok", false)), "depart ok at tick " + str(tick))

		var ds: Variant = tick_rep.get("daily_settlement", null)
		if ds != null:
			for c_entry_v in ((ds as Dictionary).get("city_reports", []) as Array):
				var c_entry: Dictionary = c_entry_v
				if String(c_entry["city_id"]) != "ningbo":
					continue
				var st_rep: Dictionary = (c_entry["report"] as Dictionary)["settlement"] as Dictionary
				for ws_r_v in (st_rep.get("workshop_records", []) as Array):
					var ws_r: Dictionary = ws_r_v
					var oa: Array = ws_r["owner_account"]
					if String(oa[0]) == "trader" and String(oa[1]) == TRADER_ID:
						total_cloth_produced += int(ws_r["output_quantity"])
						for ic_v in (ws_r["inputs_consumed"] as Array):
							var ic: Array = ic_v
							if String(ic[0]) == "hemp":
								total_hemp_used += int(ic[1])
				for rp_v in (st_rep.get("rent_payments", []) as Array):
					var rp: Array = rp_v
					var ra: Array = rp[0]
					if String(ra[0]) == "trader" and String(ra[1]) == TRADER_ID:
						total_rent_received += int(rp[1])
				for lr_v in (st_rep.get("land_rent_records", []) as Array):
					var lr: Dictionary = lr_v
					var la: Array = lr["owner_account"]
					if String(la[0]) == "trader" and String(la[1]) == TRADER_ID:
						total_land_rent_paid += int(lr["housing_land_rent_raw"]) + int(lr["workshop_land_rent_raw"])

	var has_ws: bool = false
	for ws_v in nb.workshops():
		var ws_obj: Simulation.WorkshopState = ws_v
		if ws_obj.workshop_id == "ws_rival_cloth" and String(ws_obj.owner_account[0]) == "trader" and String(ws_obj.owner_account[1]) == TRADER_ID:
			has_ws = true
	var has_h: bool = false
	for h_v in nb.housing_buildings():
		var h_obj: Simulation.HousingBuildingSpec = h_v
		if h_obj.building_id == "h_rival_40" and String(h_obj.owner_account[0]) == "trader" and String(h_obj.owner_account[1]) == TRADER_ID:
			has_h = true
	_check(has_ws, "ningbo has TRADER workshop ws_rival_cloth")
	_check(has_h, "ningbo has TRADER housing h_rival_40")
	_check(led.balance_of(treasury_idx) > treasury_start, "CITY_TREASURY increased")
	_check(led.assert_conservation(), "ledger money conservation == 0 raw")

	var cash_recon: Dictionary = acct.verify_cash_reconciliation(world.to_accounting_ctx())
	var fleet_recon: Dictionary = acct.verify_fleet_to_owner_reconciliation(world.to_accounting_ctx())
	if int(cash_recon["max_abs_diff_raw"]) != 0:
		for cr_v in cash_recon["records"]:
			var cr: Dictionary = cr_v
			if int(cr["diff_raw"]) != 0:
				print("CASH_RECON_DIFF=" + JSON.stringify(cr))
	_check(int(cash_recon["max_abs_diff_raw"]) == 0, "cash_recon_max_diff == 0, got " + str(cash_recon["max_abs_diff_raw"]))
	_check(int(fleet_recon["max_abs_diff_raw"]) == 0, "fleet_recon_max_diff == 0, got " + str(fleet_recon["max_abs_diff_raw"]))
	_check(int(init_goods["timber"]) >= _total_goods_raw(world, "timber") + 8000, "timber consumed >= 8000")
	_check(int(init_goods["bricks"]) >= _total_goods_raw(world, "bricks") + 8000, "bricks consumed >= 8000")

	var got: Dictionary = {
		"trader_cash_raw": led.balance_of(trader_idx),
		"treasury_cash_raw": led.balance_of(treasury_idx),
		"wh_nb_hemp_raw": wh_tr_nb.quantity_of("hemp"),
		"wh_nb_cloth_raw": wh_tr_nb.quantity_of("cloth"),
		"total_cloth_produced": total_cloth_produced,
		"total_hemp_used": total_hemp_used,
		"total_rent_received": total_rent_received,
		"total_land_rent_paid": total_land_rent_paid,
		"total_route_hemp_bought": total_route_hemp_bought,
		"total_route_cloth_sold": total_route_cloth_sold,
		"cash_recon_max_diff": int(cash_recon["max_abs_diff_raw"]),
		"fleet_recon_max_diff": int(fleet_recon["max_abs_diff_raw"]),
	}
	print("G27A_GD_PARITY=" + JSON.stringify(got, "", true))

	_check(int(got["trader_cash_raw"]) == PY_EXPECTED_TRADER_CASH_RAW, "parity trader_cash_raw")
	_check(int(got["treasury_cash_raw"]) == PY_EXPECTED_TREASURY_CASH_RAW, "parity treasury_cash_raw")
	_check(int(got["wh_nb_hemp_raw"]) == PY_EXPECTED_WH_NB_HEMP_RAW, "parity wh_nb_hemp_raw")
	_check(int(got["wh_nb_cloth_raw"]) == PY_EXPECTED_WH_NB_CLOTH_RAW, "parity wh_nb_cloth_raw")
	_check(int(got["total_cloth_produced"]) == PY_EXPECTED_CLOTH_PRODUCED, "parity total_cloth_produced")
	_check(int(got["total_hemp_used"]) == PY_EXPECTED_HEMP_USED, "parity total_hemp_used")
	_check(int(got["total_rent_received"]) == PY_EXPECTED_RENT_RECEIVED, "parity total_rent_received")
	_check(int(got["total_land_rent_paid"]) == PY_EXPECTED_LAND_RENT_PAID, "parity total_land_rent_paid")
	_check(int(got["total_route_hemp_bought"]) == PY_EXPECTED_ROUTE_HEMP_BOUGHT, "parity total_route_hemp_bought")
	_check(int(got["total_route_cloth_sold"]) == PY_EXPECTED_ROUTE_CLOTH_SOLD, "parity total_route_cloth_sold")


func _init() -> void:
	_test_warehouse_owner_type_and_isolation()
	_test_auto_route_isolation_and_anti_wash()
	_test_45_day_parity()
	if _failures.is_empty():
		print("PASS: g27a_merchant_owner_parity_smoke (all assertions 0 raw parity passed)")
		quit(0)
	else:
		print("FAIL: g27a_merchant_owner_parity_smoke (%d failures)" % _failures.size())
		quit(1)
