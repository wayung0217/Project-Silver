extends RefCounted
## M4C 批次一測試套件：獨立 O(1) 會計損益、城主雙分部與財務對帳引擎（accounting.gd）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Accounting = preload("res://core/economy/accounting.gd")

const TEST_CITY_ID: String = "quanzhou"
const TEST_DEST_ID: String = "fuzhou"
const TEST_LANE_CELLS: int = 100
const TEST_PORT_STAY_ZERO: int = 0
const TEST_DAYS_PER_YEAR: int = 360
const TEST_HOUSING_CAPEX_RAW: int = 100000
const TEST_HOUSING_BEDS: int = 40
const TEST_WS_CAPEX_T1_RAW: int = 80000
const TEST_WS_CAPEX_T2_RAW: int = 120000
const TEST_WS_CAPEX_T3_RAW: int = 180000
const TEST_SHIP_ADD_COST_RAW: int = 200000
const TEST_DECIMALS_DEFAULT: int = 2
const USEC_PER_MSEC_HUNDREDTHS: int = 1000
const ROUND_ONE: int = 1
const ROUND_TWO: int = 2
const ROUND_THREE: int = 3
const ROUND_FOUR: int = 4
const ROUND_FIVE: int = 5
const ROUND_SIX: int = 6

const TEST_RICE_BASE: int = 100
const TEST_TIMBER_BASE: int = 80
const TEST_RICE_CONS: int = 5
const TEST_TIMBER_CONS: int = 3
const TEST_TAX_NUM: int = 1
const TEST_TAX_DEN: int = 20
const TEST_BUY1_RICE_RAW: int = 4000
const TEST_BUY2_TIMBER_RAW: int = 3000
const TEST_SELL1_RICE_RAW: int = 2000
const TEST_SELL_P_RICE_RAW: int = 1000
const TEST_BO_H_TIMBER_RAW: int = 1000
const TEST_BO_H_GROSS_RAW: int = 120000
const TEST_BO_H_TAX_RAW: int = 6000
const TEST_BO_W_TIMBER_RAW: int = 1000
const TEST_BO_W_GROSS_RAW: int = 90000
const TEST_BO_W_TAX_RAW: int = 4500
const TEST_BO_SB_TIMBER_RAW: int = 500
const TEST_BO_SB_GROSS_RAW: int = 50000
const TEST_BO_SB_TAX_RAW: int = 2500
const TEST_REPAIR_AMT_RAW: int = 12000
const TEST_LIGHTERAGE_AMT_RAW: int = 4000
const TEST_CONSTR_H_CASH_RAW: int = 30000
const TEST_CONSTR_W_CASH_RAW: int = 18000
const TEST_CONSTR_PULL_TIMBER_RAW: int = 500
const TEST_CONSTR_DIR_H_RAW: int = 2000
const TEST_CONSTR_DIR_W_RAW: int = 1000
const TEST_CREW_WAGE_A_RAW: int = 4000
const TEST_CREW_WAGE_B_RAW: int = 8000


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _parse_bf(v: Variant) -> Array:
	if v is Array:
		var a: Array = v
		if a.size() == 2 and typeof(a[0]) == TYPE_STRING and typeof(a[1]) == TYPE_STRING:
			return BigFrac.from_text_pair(a)
	return BigFrac.from_variant(v)


static func _acct_idx(led: Ledger, acct_ref: Array) -> int:
	return led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(acct_ref[0]), String(acct_ref[1]))


static func _good_profile(base_whole: int) -> Dictionary:
	return Pricing.make_profile({
		Pricing.P_BASE_PRICE: IntFrac.from_int(base_whole),
		Pricing.P_FLOOR: IntFrac.mul(IntFrac.from_int(base_whole), IntFrac.make(1, 5)),
		Pricing.P_CEILING: IntFrac.mul(IntFrac.from_int(base_whole), IntFrac.from_int(5)),
		Pricing.P_ELASTICITY: IntFrac.make(1, 2),
		Pricing.P_BAND0_WIDTH: IntFrac.from_int(1),
		Pricing.P_BAND1_WIDTH: IntFrac.from_int(3),
		Pricing.P_BAND2_BASE_WIDTH: IntFrac.from_int(7),
		Pricing.P_SPECIALTY_MULT: IntFrac.from_int(1),
		Pricing.P_BAND2_HALF_SWING: IntFrac.make(3, 10),
		Pricing.P_BAND1_SWING: IntFrac.make(3, 10),
	})


static func _make_chart(fails: Array) -> SeaChart:
	var nodes: Array = [[TEST_CITY_ID, SeaChart.NODE_PORT], [TEST_DEST_ID, SeaChart.NODE_PORT]]
	var dist: PackedInt64Array = IntFrac.from_int(TEST_LANE_CELLS)
	var lanes: Array = [
		SeaChart.make_lane(TEST_CITY_ID, TEST_DEST_ID, dist, IntFrac.zero())["lane"],
		SeaChart.make_lane(TEST_DEST_ID, TEST_CITY_ID, dist, IntFrac.zero())["lane"],
	]
	var r: Dictionary = SeaChart.create(nodes, lanes)
	if not bool(r.get("ok", false)):
		fails.append("accounting: SeaChart.create 失敗")
		return null
	return r["chart"]


static func _strip_event_extras(ev: Dictionary, keep_keys: Array) -> Dictionary:
	var out: Dictionary = {}
	for k in keep_keys:
		if ev.has(k):
			out[k] = ev[k]
	return out


static func _run_section1_format(cases: Array, fails: Array) -> Array:
	if Accounting.format_big_frac_decimal(null, TEST_DECIMALS_DEFAULT) != "-":
		fails.append("accounting sec1: null 金額格式化應為 '-'")
	if Accounting.format_big_frac_pct(null, TEST_DECIMALS_DEFAULT) != "-":
		fails.append("accounting sec1: null 百分比格式化應為 '-'")

	var out: Array = []
	for c_v in cases:
		var c: Dictionary = c_v
		var bf: Array = _parse_bf(c["pair"])
		var dec: int = int(c["decimals"])
		out.append({
			"name": String(c["name"]),
			"pair": c["pair"],
			"decimals": dec,
			"expected_decimal": Accounting.format_big_frac_decimal(bf, dec),
			"expected_pct": Accounting.format_big_frac_pct(bf, dec),
		})
	return out


static func _run_section2_events_and_reorg(sec: Dictionary, fails: Array) -> Dictionary:
	Int128Math.clear_error()
	var m_scale: int = int(sec["money_scale"])
	var q_scale: int = int(sec["qty_scale"])
	var chart: SeaChart = _make_chart(fails)
	if chart == null:
		return {}

	var st_r: Dictionary = Fleet.make_ship_type(sec["ship_type"])
	if not bool(st_r.get("ok", false)):
		fails.append("accounting sec2: make_ship_type 失敗")
		return {}
	var ship_type: Dictionary = st_r["ship_type"]

	var led: Ledger = Ledger.new(m_scale, false)
	for row_v in (sec["initial_balances"] as Array):
		var row: Array = row_v
		var ref: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(ref[0]), String(ref[1]), int(row[1]))

	var city_acct: Array = ["city", TEST_CITY_ID]
	var lord_acct: Array = ["city_lord", TEST_CITY_ID]
	var treasury_acct: Array = ["city_treasury", TEST_CITY_ID]
	var gov_acct: Array = ["gov", "ming"]
	var dock_acct: Array = ["dockyard", TEST_CITY_ID]
	var light_acct: Array = ["lighterage", TEST_CITY_ID]
	var player_acct: Array = ["player", "p1"]
	var t_lin_acct: Array = ["trader", "t_lin"]
	var t_roam_acct: Array = ["trader", "t_roam"]

	var c_idx: int = _acct_idx(led, city_acct)
	var l_idx: int = _acct_idx(led, lord_acct)
	var tr_idx: int = _acct_idx(led, treasury_acct)
	var g_idx: int = _acct_idx(led, gov_acct)
	var d_idx: int = _acct_idx(led, dock_acct)
	var lt_idx: int = _acct_idx(led, light_acct)
	var p_idx: int = _acct_idx(led, player_acct)
	var tl_idx: int = _acct_idx(led, t_lin_acct)
	var tro_idx: int = _acct_idx(led, t_roam_acct)
	var mars_idx: int = Ledger.MARS_POOL_INDEX

	var wh_city: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, TEST_CITY_ID, TEST_CITY_ID, q_scale, m_scale)
	wh_city.deposit_with_total_cost("rice", int(sec["city_warehouse_init_rice_raw"]), int(sec["city_warehouse_init_rice_cost_raw"]), int(sec["city_warehouse_init_rice_cost_raw"]))
	wh_city.deposit_with_total_cost("timber", int(sec["city_warehouse_init_timber_raw"]), int(sec["city_warehouse_init_timber_cost_raw"]), int(sec["city_warehouse_init_timber_cost_raw"]))

	var wh_player: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, TEST_CITY_ID, "p1", q_scale, m_scale)
	wh_player.deposit_with_total_cost("rice", int(sec["player_wh1_init_rice_raw"]), int(sec["player_wh1_init_rice_cost_raw"]), int(sec["player_wh1_init_rice_cost_raw"]))

	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(q_scale, m_scale)
	var sh_a1: Dictionary = Fleet.make_ship("sa1", ship_type)["ship"]
	var sh_a2: Dictionary = Fleet.make_ship("sa2", ship_type)["ship"]
	var sh_b1: Dictionary = Fleet.make_ship("sb1", ship_type)["ship"]
	var fl_a: Fleet.FleetInstance = reg.create_fleet("fl_a", tl_idx, t_lin_acct, TEST_CITY_ID, [sh_a1, sh_a2], chart)["fleet"]
	var fl_b: Fleet.FleetInstance = reg.create_fleet("fl_b", tro_idx, t_roam_acct, TEST_CITY_ID, [sh_b1], chart)["fleet"]

	var wh_list: Array = [wh_city, wh_player]
	var ctx: Dictionary = {
		"ledger": led,
		"city_accounts": {TEST_CITY_ID: city_acct},
		"warehouses": wh_list,
		"fleet_registry": reg,
	}
	var eng: Accounting = Accounting.create(
		m_scale,
		q_scale,
		TEST_HOUSING_CAPEX_RAW,
		TEST_HOUSING_BEDS,
		{"1": TEST_WS_CAPEX_T1_RAW, "2": TEST_WS_CAPEX_T2_RAW, "3": TEST_WS_CAPEX_T3_RAW},
		TEST_DAYS_PER_YEAR)["engine"]
	eng.capture_initial_baselines(ctx)

	var wh_player2: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, TEST_CITY_ID, "p1", q_scale, m_scale)
	wh_player2.deposit_with_total_cost("timber", int(sec["player_wh2_init_timber_raw"]), int(sec["player_wh2_init_timber_cost_raw"]), int(sec["player_wh2_init_timber_cost_raw"]))
	wh_list.append(wh_player2)
	eng.add_initial_inventory_baseline(player_acct, int(sec["player_wh2_init_timber_cost_raw"]))

	var pm: Pricing = Pricing.new({
		"rice": _good_profile(TEST_RICE_BASE),
		"timber": _good_profile(TEST_TIMBER_BASE),
	}, q_scale)
	var mkt: Market = Market.create(
		TEST_CITY_ID, led, c_idx, tr_idx, g_idx, wh_city, pm,
		IntFrac.make(TEST_TAX_NUM, TEST_TAX_DEN),
		{"rice": IntFrac.from_int(TEST_RICE_CONS), "timber": IntFrac.from_int(TEST_TIMBER_CONS)},
		{"timber": true},
		null,
		IntFrac.one())

	var events: Array = []

	# 1) record_market_buy (fl_a)
	var b1_r: Dictionary = Fleet.fleet_buy_from_market(fl_a, mkt, ROUND_ONE, 1, "rice", TEST_BUY1_RICE_RAW, null, [1, 1])
	for ev in (b1_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "city_account", "gov_account", "buyer_account", "fleet_id", "trade_amount_raw", "city_tax_raw", "gov_tax_raw", "city_cogs_raw", "city_tax_account"]))

	# 2) record_market_buy (fl_b)
	var b2_r: Dictionary = Fleet.fleet_buy_from_market(fl_b, mkt, ROUND_ONE, 1, "timber", TEST_BUY2_TIMBER_RAW, null, [1, 1])
	for ev in (b2_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "city_account", "gov_account", "buyer_account", "fleet_id", "trade_amount_raw", "city_tax_raw", "gov_tax_raw", "city_cogs_raw", "city_tax_account"]))

	# 3) record_market_sell (fl_a + player warehouse)
	var s1_r: Dictionary = Fleet.fleet_sell_to_market(fl_a, mkt, ROUND_TWO, "rice", TEST_SELL1_RICE_RAW)
	for ev in (s1_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "city_account", "gov_account", "seller_account", "fleet_id", "trade_amount_raw", "city_tax_raw", "gov_tax_raw", "seller_cogs_raw", "city_tax_account"]))
	var sp_r: Dictionary = mkt.sell_to_city(ROUND_TWO, p_idx, "rice", TEST_SELL_P_RICE_RAW, wh_player)
	for ev in (sp_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "city_account", "gov_account", "seller_account", "fleet_id", "trade_amount_raw", "city_tax_raw", "gov_tax_raw", "seller_cogs_raw", "city_tax_account"]))

	# 4) record_buy_order_delivery (housing + workshop + shipbuilding)
	var wd_b: Array = fl_b.cargo_hold.withdraw_with_ex_tax("timber", TEST_BO_H_TIMBER_RAW)
	led.transfer_atomic(ROUND_THREE, [
		Ledger.make_spec(Ledger.MoneyFlowCategory.MARKET_TRADE, l_idx, tro_idx, TEST_BO_H_GROSS_RAW, Ledger.ExpenseNature.PASSIVE, "bo_h"),
		Ledger.make_spec(Ledger.MoneyFlowCategory.TRADE_TAX, tro_idx, tr_idx, TEST_BO_H_TAX_RAW, Ledger.ExpenseNature.PASSIVE, "bo_h_tax"),
	])
	events.append({
		"kind": "record_buy_order_delivery",
		"order_purpose_is_construction": true,
		"order_purpose_is_shipbuilding": false,
		"buyer_account": lord_acct,
		"seller_account": t_roam_acct,
		"fleet_id": fl_b.fleet_id,
		"city_account": treasury_acct,
		"gov_account": gov_acct,
		"gross_amount_raw": TEST_BO_H_GROSS_RAW,
		"city_tax_raw": TEST_BO_H_TAX_RAW,
		"gov_tax_raw": 0,
		"seller_cogs_raw": int(wd_b[1]),
		"construction_kind": "housing",
	})

	var ws_wd: Array = wh_player2.withdraw_with_accounting("timber", TEST_BO_W_TIMBER_RAW)
	led.transfer_atomic(ROUND_THREE, [
		Ledger.make_spec(Ledger.MoneyFlowCategory.MARKET_TRADE, l_idx, p_idx, TEST_BO_W_GROSS_RAW, Ledger.ExpenseNature.PASSIVE, "bo_w"),
		Ledger.make_spec(Ledger.MoneyFlowCategory.TRADE_TAX, p_idx, g_idx, TEST_BO_W_TAX_RAW, Ledger.ExpenseNature.PASSIVE, "bo_w_tax"),
	])
	events.append({
		"kind": "record_buy_order_delivery",
		"order_purpose_is_construction": true,
		"order_purpose_is_shipbuilding": false,
		"buyer_account": lord_acct,
		"seller_account": player_acct,
		"fleet_id": null,
		"city_account": city_acct,
		"gov_account": gov_acct,
		"gross_amount_raw": TEST_BO_W_GROSS_RAW,
		"city_tax_raw": 0,
		"gov_tax_raw": TEST_BO_W_TAX_RAW,
		"seller_cogs_raw": int(ws_wd[1]),
		"construction_kind": "workshop",
	})

	var sb_wd: Array = wh_player2.withdraw_with_accounting("timber", TEST_BO_SB_TIMBER_RAW)
	led.transfer_atomic(ROUND_THREE, [
		Ledger.make_spec(Ledger.MoneyFlowCategory.MARKET_TRADE, d_idx, p_idx, TEST_BO_SB_GROSS_RAW, Ledger.ExpenseNature.PASSIVE, "bo_sb"),
		Ledger.make_spec(Ledger.MoneyFlowCategory.TRADE_TAX, p_idx, tr_idx, TEST_BO_SB_TAX_RAW, Ledger.ExpenseNature.PASSIVE, "bo_sb_tax"),
	])
	events.append({
		"kind": "record_buy_order_delivery",
		"order_purpose_is_construction": false,
		"order_purpose_is_shipbuilding": true,
		"buyer_account": dock_acct,
		"seller_account": player_acct,
		"fleet_id": null,
		"city_account": treasury_acct,
		"gov_account": gov_acct,
		"gross_amount_raw": TEST_BO_SB_GROSS_RAW,
		"city_tax_raw": TEST_BO_SB_TAX_RAW,
		"gov_tax_raw": 0,
		"seller_cogs_raw": int(sb_wd[1]),
		"construction_kind": null,
	})

	# 5) record_ship_repair & record_harbor_lighterage
	led.transfer_atomic(ROUND_FOUR, [
		Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_REPAIR, tl_idx, d_idx, TEST_REPAIR_AMT_RAW, Ledger.ExpenseNature.PASSIVE, "rep"),
		Ledger.make_spec(Ledger.MoneyFlowCategory.HARBOR_LIGHTERAGE, tro_idx, lt_idx, TEST_LIGHTERAGE_AMT_RAW, Ledger.ExpenseNature.PASSIVE, "light"),
	])
	events.append({
		"kind": "record_ship_repair",
		"payer_account": t_lin_acct,
		"fleet_id": fl_a.fleet_id,
		"net_paid_raw": TEST_REPAIR_AMT_RAW,
		"revenue_transfers": [["dockyard", TEST_CITY_ID, TEST_REPAIR_AMT_RAW]],
	})
	events.append({
		"kind": "record_harbor_lighterage",
		"payer_account": t_roam_acct,
		"fleet_id": fl_b.fleet_id,
		"net_paid_raw": TEST_LIGHTERAGE_AMT_RAW,
		"revenue_transfers": [["lighterage", TEST_CITY_ID, TEST_LIGHTERAGE_AMT_RAW]],
	})

	# 6) add_ship_to_fleet + split_fleet + merge_fleets
	var sh_b2: Dictionary = Fleet.make_ship("sb2", ship_type)["ship"]
	reg.add_ship_to_fleet(fl_b.fleet_id, sh_b2)
	led.transfer(ROUND_FOUR, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, tro_idx, mars_idx, TEST_SHIP_ADD_COST_RAW, Ledger.ExpenseNature.PASSIVE, "buy_sb2"))
	events.append({
		"kind": "record_ship_purchase",
		"owner_account": t_roam_acct,
		"fleet_id": fl_b.fleet_id,
		"cost_raw": TEST_SHIP_ADD_COST_RAW,
	})

	var split_r: Dictionary = reg.split_fleet("fl_a", "fl_a_split", ["sa2"], {}, null, [1, 1], ROUND_FOUR)
	for ev in (split_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "owner_account", "fleet_ids"]))
	var fl_a_split: Fleet.FleetInstance = split_r["new_fleet"]
	var merge_r: Dictionary = reg.merge_fleets("fl_a_split", "fl_a", ROUND_FOUR, TEST_PORT_STAY_ZERO)
	for ev in (merge_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "owner_account", "fleet_ids"]))

	# 7) construction cash / pull / direct buy
	led.transfer_atomic(ROUND_FIVE, [
		Ledger.make_spec(Ledger.MoneyFlowCategory.CONSTRUCTION_COST, l_idx, mars_idx, TEST_CONSTR_H_CASH_RAW, Ledger.ExpenseNature.PASSIVE, "c_h"),
		Ledger.make_spec(Ledger.MoneyFlowCategory.CONSTRUCTION_COST, l_idx, mars_idx, TEST_CONSTR_W_CASH_RAW, Ledger.ExpenseNature.PASSIVE, "c_w"),
	])
	events.append({"kind": "record_construction_cash", "owner_account": lord_acct, "cash_cost_raw": TEST_CONSTR_H_CASH_RAW, "is_housing_construction": true})
	events.append({"kind": "record_construction_cash", "owner_account": lord_acct, "cash_cost_raw": TEST_CONSTR_W_CASH_RAW, "is_housing_construction": false})

	var pull_wd: Array = wh_player2.withdraw_with_accounting("timber", TEST_CONSTR_PULL_TIMBER_RAW)
	events.append({"kind": "record_construction_material_pull", "owner_account": player_acct, "material_cost_raw": int(pull_wd[1]), "is_housing_construction": false})

	var cd1_r: Dictionary = mkt.execute_construction_direct_buy(ROUND_FIVE, l_idx, "timber", TEST_CONSTR_DIR_H_RAW, true)
	for ev in (cd1_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "city_account", "buyer_account", "trade_amount_raw", "city_cogs_raw", "is_housing_construction"]))
	var cd2_r: Dictionary = mkt.execute_construction_direct_buy(ROUND_FIVE, l_idx, "timber", TEST_CONSTR_DIR_W_RAW, false)
	for ev in (cd2_r["accounting_events"] as Array):
		events.append(_strip_event_extras(ev, ["kind", "city_account", "buyer_account", "trade_amount_raw", "city_cogs_raw", "is_housing_construction"]))

	# 8) record_crew_wages
	led.transfer_atomic(ROUND_SIX, [
		Ledger.make_spec(Ledger.MoneyFlowCategory.CREW_WAGE, tl_idx, mars_idx, TEST_CREW_WAGE_A_RAW, Ledger.ExpenseNature.PASSIVE, "cw1"),
		Ledger.make_spec(Ledger.MoneyFlowCategory.CREW_WAGE, tro_idx, mars_idx, TEST_CREW_WAGE_B_RAW, Ledger.ExpenseNature.PASSIVE, "cw2"),
	])
	events.append({
		"kind": "record_crew_wages",
		"crew_payments": [
			{"fleet_id": fl_a_split.fleet_id, "owner_account": t_lin_acct, "amount_raw": TEST_CREW_WAGE_A_RAW},
			{"fleet_id": fl_b.fleet_id, "owner_account": t_roam_acct, "amount_raw": TEST_CREW_WAGE_B_RAW},
		],
	})

	# 以黃金檔中儲存的 events 送入第二顆獨立引擎驗算負面篡改與無狀態分派一致性；
	# 同時對實際操作收集的 events 送入 eng 檢驗 1:1 相等。
	var ce_r: Dictionary = eng.consume_events(events)
	if not bool(ce_r.get("ok", false)):
		fails.append("accounting sec2: consume_events 失敗：%s" % String(ce_r.get("error", "")))
		return {}

	for _d in range(int(sec["daily_fleet_capital_days"])):
		eng.record_daily_fleet_capital(ctx)

	var cash_r: Dictionary = eng.verify_cash_reconciliation(ctx)
	var fleet_r: Dictionary = eng.verify_fleet_to_owner_reconciliation(ctx)
	var lord_r: Dictionary = eng.verify_city_lord_division_reconciliation(ctx)

	var final_bals: Array = []
	for row_v in (sec["initial_balances"] as Array):
		var ref: Array = (row_v as Array)[0]
		final_bals.append([ref, led.balance_of(_acct_idx(led, ref))])

	var fl_a_cargo: Dictionary = {}
	for gid in fl_a_split.cargo_hold.list_active_goods():
		fl_a_cargo[gid] = [fl_a_split.cargo_hold.quantity_of(gid), fl_a_split.cargo_hold.total_cost_of(gid), fl_a_split.cargo_hold.ex_tax_cost_raw_of(gid)]
	var fl_b_cargo: Dictionary = {}
	for gid in fl_b.cargo_hold.list_active_goods():
		fl_b_cargo[gid] = [fl_b.cargo_hold.quantity_of(gid), fl_b.cargo_hold.total_cost_of(gid), fl_b.cargo_hold.ex_tax_cost_raw_of(gid)]

	var summary: Dictionary = eng.export_exact_summary(ctx, {
		"trader_archetypes": sec["trader_archetypes"],
		"ship_type_names": sec["ship_type_names"],
		"fleet_mandate_roles": sec["fleet_mandate_roles"],
	})

	# 亦驗證直接消費 JSON events 能捕捉外部對 events 的篡改（比對 summary 與 cash diff）
	var eng_from_json: Accounting = Accounting.create(
		m_scale,
		q_scale,
		TEST_HOUSING_CAPEX_RAW,
		TEST_HOUSING_BEDS,
		{"1": TEST_WS_CAPEX_T1_RAW, "2": TEST_WS_CAPEX_T2_RAW, "3": TEST_WS_CAPEX_T3_RAW},
		TEST_DAYS_PER_YEAR)["engine"]
	eng_from_json._initial_inventory_raw = eng._initial_inventory_raw.duplicate()
	var ce_json_r: Dictionary = eng_from_json.consume_events(sec["events"])
	if not bool(ce_json_r.get("ok", false)):
		fails.append("accounting sec2: JSON events consume_events 失敗")
		return {}
	for _d2 in range(int(sec["daily_fleet_capital_days"])):
		eng_from_json.record_daily_fleet_capital(ctx)
	var summary_from_json: Dictionary = eng_from_json.export_exact_summary(ctx, {
		"trader_archetypes": sec["trader_archetypes"],
		"ship_type_names": sec["ship_type_names"],
		"fleet_mandate_roles": sec["fleet_mandate_roles"],
	})

	return {
		"money_scale": m_scale,
		"qty_scale": q_scale,
		"initial_balances": sec["initial_balances"],
		"final_balances": final_bals,
		"ship_type": sec["ship_type"],
		"city_warehouse_init_rice_raw": int(sec["city_warehouse_init_rice_raw"]),
		"city_warehouse_init_rice_cost_raw": int(sec["city_warehouse_init_rice_cost_raw"]),
		"city_warehouse_init_timber_raw": int(sec["city_warehouse_init_timber_raw"]),
		"city_warehouse_init_timber_cost_raw": int(sec["city_warehouse_init_timber_cost_raw"]),
		"player_wh1_init_rice_raw": int(sec["player_wh1_init_rice_raw"]),
		"player_wh1_init_rice_cost_raw": int(sec["player_wh1_init_rice_cost_raw"]),
		"player_wh2_init_timber_raw": int(sec["player_wh2_init_timber_raw"]),
		"player_wh2_init_timber_cost_raw": int(sec["player_wh2_init_timber_cost_raw"]),
		"fl_a_split_end_cargo": fl_a_cargo,
		"fl_a_split_id": fl_a_split.fleet_id,
		"fl_b_end_cargo": fl_b_cargo,
		"city_end_stocks": {"rice": wh_city.quantity_of("rice"), "timber": wh_city.quantity_of("timber")},
		"city_end_ex_tax_val_raw": wh_city.total_accounting_inventory_value_raw(),
		"player_wh1_end_rice_raw": wh_player.quantity_of("rice"),
		"player_wh1_end_val_raw": wh_player.total_accounting_inventory_value_raw(),
		"player_wh2_end_timber_raw": wh_player2.quantity_of("timber"),
		"player_wh2_end_val_raw": wh_player2.total_accounting_inventory_value_raw(),
		"events": events,
		"daily_fleet_capital_days": int(sec["daily_fleet_capital_days"]),
		"trader_archetypes": sec["trader_archetypes"],
		"ship_type_names": sec["ship_type_names"],
		"fleet_mandate_roles": sec["fleet_mandate_roles"],
		"expected_cash_max_diff": int(cash_r["max_abs_diff_raw"]),
		"expected_fleet_max_diff": int(fleet_r["max_abs_diff_raw"]),
		"expected_lord_div_max_diff": int(lord_r["max_abs_diff_raw"]),
		"expected_retired_t_lin": eng.retired_fleet_bucket_of(t_lin_acct).to_exact_dict(m_scale, false),
		"expected_fl_b_bucket": eng.fleet_bucket_of(fl_b.fleet_id).to_exact_dict(m_scale, false),
		"expected_lord_ws_bucket": eng.city_lord_workshop_bucket_of(lord_acct).to_exact_dict(m_scale, true),
		"expected_lord_housing_bucket": eng.city_lord_housing_bucket_of(lord_acct).to_exact_dict(m_scale, true),
		"expected_summary": summary_from_json if not summary_from_json.is_empty() else summary,
	}


static func _run_section3_shipbuilding_pcrl(sec: Dictionary, fails: Array) -> Dictionary:
	Int128Math.clear_error()
	var m_scale: int = int(sec["money_scale"])
	var q_scale: int = int(sec["qty_scale"])
	var chart: SeaChart = _make_chart(fails)
	var ship_type: Dictionary = Fleet.make_ship_type(sec["ship_type"])["ship_type"]

	var led: Ledger = Ledger.new(m_scale, false)
	for row_v in (sec["initial_balances"] as Array):
		var row: Array = row_v
		var ref: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(ref[0]), String(ref[1]), int(row[1]))

	var city_acct: Array = ["city", TEST_CITY_ID]
	var dock_acct: Array = ["dockyard", TEST_CITY_ID]
	var gov_acct: Array = ["gov", "ming"]
	var p_sb_acct: Array = ["player", "p_sb"]

	var c_idx: int = _acct_idx(led, city_acct)
	var d_idx: int = _acct_idx(led, dock_acct)
	var p_idx: int = _acct_idx(led, p_sb_acct)
	var mars_idx: int = Ledger.MARS_POOL_INDEX

	var wh_city: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, TEST_CITY_ID, TEST_CITY_ID, q_scale, m_scale)
	wh_city.deposit_with_total_cost("timber", int(sec["city_init_timber_raw"]), int(sec["city_init_timber_cost_raw"]), int(sec["city_init_timber_cost_raw"]))

	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(q_scale, m_scale)
	reg.create_fleet("fl_pend", p_idx, p_sb_acct, TEST_CITY_ID, [Fleet.make_ship("sp1", ship_type)["ship"]], chart)
	reg.create_fleet("fl_gone", p_idx, p_sb_acct, TEST_CITY_ID, [Fleet.make_ship("sp2", ship_type)["ship"]], chart)
	reg.create_fleet("fl_new", p_idx, p_sb_acct, TEST_CITY_ID, [Fleet.make_ship("sp3", ship_type)["ship"]], chart)

	var ctx: Dictionary = {
		"ledger": led,
		"city_accounts": {TEST_CITY_ID: city_acct},
		"warehouses": [wh_city],
		"fleet_registry": reg,
	}
	var eng: Accounting = Accounting.create(m_scale, q_scale)["engine"]
	eng.capture_initial_baselines(ctx)

	# 依 sec["events"] 重播對應 Ledger/Warehouse/Merge 操作（先從 events 驅動以防黃金檔篡改漏檢）
	var evs: Array = sec["events"]
	var p1_amt: int = int((evs[0] as Dictionary)["amount_raw"])
	var sy_amt: int = int((evs[1] as Dictionary)["trade_amount_raw"])
	var r1_amt: int = int((evs[2] as Dictionary)["refund_raw"])
	var p2_amt: int = int((evs[3] as Dictionary)["amount_raw"])
	var r2_amt: int = int((evs[5] as Dictionary)["refund_raw"])
	var p3_amt: int = int((evs[6] as Dictionary)["amount_raw"])
	var ord_amt: int = int((evs[7] as Dictionary)["cost_raw"])
	var sp_amt: int = int((evs[8] as Dictionary)["amount_raw"])

	led.transfer(ROUND_ONE, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, p_idx, d_idx, p1_amt, Ledger.ExpenseNature.PASSIVE, "sb_p1"))
	wh_city.withdraw_with_accounting("timber", TEST_CONSTR_PULL_TIMBER_RAW)
	led.transfer(ROUND_ONE, Ledger.make_spec(Ledger.MoneyFlowCategory.MARKET_TRADE, d_idx, c_idx, sy_amt, Ledger.ExpenseNature.PASSIVE, "sy_dir"))
	led.transfer(ROUND_TWO, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, d_idx, p_idx, r1_amt, Ledger.ExpenseNature.PASSIVE, "sb_ref1"))
	led.transfer(ROUND_TWO, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, p_idx, d_idx, p2_amt, Ledger.ExpenseNature.PASSIVE, "sb_p2"))
	reg.merge_fleets("fl_pend", "fl_gone", ROUND_TWO, TEST_PORT_STAY_ZERO)
	led.transfer(ROUND_THREE, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, d_idx, p_idx, r2_amt, Ledger.ExpenseNature.PASSIVE, "sb_ref2"))
	led.transfer(ROUND_THREE, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, p_idx, d_idx, p3_amt, Ledger.ExpenseNature.PASSIVE, "sb_p3"))
	led.transfer(ROUND_THREE, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, d_idx, mars_idx, ord_amt, Ledger.ExpenseNature.PASSIVE, "sb_ord"))
	led.transfer(ROUND_FOUR, Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_PURCHASE, d_idx, c_idx, sp_amt, Ledger.ExpenseNature.PASSIVE, "sb_split"))

	var ce_r: Dictionary = eng.consume_events(evs)
	if not bool(ce_r.get("ok", false)):
		fails.append("accounting sec3: consume_events 失敗：%s" % String(ce_r.get("error", "")))
		return {}

	var cash_r: Dictionary = eng.verify_cash_reconciliation(ctx)
	var fleet_r: Dictionary = eng.verify_fleet_to_owner_reconciliation(ctx)

	# 負面單元防呆斷言：未知事件種類與不合法退單加總必須拒絕
	var eng_err: Accounting = Accounting.create(m_scale, q_scale)["engine"]
	var unk_r: Dictionary = eng_err.consume_events([{"kind": "unknown_bogus_event"}])
	if bool(unk_r.get("ok", false)):
		fails.append("accounting sec3: 未知會計事件應拒絕卻通過")
	var bad_c: Dictionary = eng_err.record_shipbuilding_cancellation(p_sb_acct, null, dock_acct, 100, 50, 40)
	if bool(bad_c.get("ok", false)):
		fails.append("accounting sec3: P != R + L 退單應拒絕卻通過")

	var final_bals: Array = []
	for ref_v in [city_acct, dock_acct, gov_acct, p_sb_acct]:
		var ref: Array = ref_v
		final_bals.append([ref, led.balance_of(_acct_idx(led, ref))])

	return {
		"money_scale": m_scale,
		"qty_scale": q_scale,
		"initial_balances": sec["initial_balances"],
		"final_balances": final_bals,
		"city_init_timber_raw": int(sec["city_init_timber_raw"]),
		"city_init_timber_cost_raw": int(sec["city_init_timber_cost_raw"]),
		"city_end_timber_raw": wh_city.quantity_of("timber"),
		"city_end_val_raw": wh_city.total_accounting_inventory_value_raw(),
		"ship_type": sec["ship_type"],
		"events": evs,
		"expected_cash_max_diff": int(cash_r["max_abs_diff_raw"]),
		"expected_fleet_max_diff": int(fleet_r["max_abs_diff_raw"]),
		"expected_dockyard_bucket": eng.account_bucket_of(dock_acct).to_exact_dict(m_scale, false),
		"expected_t1_bucket": eng.account_bucket_of(p_sb_acct).to_exact_dict(m_scale, false),
		"expected_fl_new_bucket": eng.fleet_bucket_of("fl_new").to_exact_dict(m_scale, false),
		"expected_t1_retired_bucket": eng.retired_fleet_bucket_of(p_sb_acct).to_exact_dict(m_scale, false),
	}


static func _run_section4_settlement_and_large(sec: Dictionary, fails: Array) -> Dictionary:
	Int128Math.clear_error()
	var m_scale: int = int(sec["money_scale"])
	var q_scale: int = int(sec["qty_scale"])
	var led: Ledger = Ledger.new(m_scale, false)
	for row_v in (sec["initial_balances"] as Array):
		var row: Array = row_v
		var ref: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(ref[0]), String(ref[1]), int(row[1]))

	var city_acct: Array = ["city", TEST_CITY_ID]
	var lord_acct: Array = ["city_lord", TEST_CITY_ID]
	var treasury_acct: Array = ["city_treasury", TEST_CITY_ID]
	var player_acct: Array = ["player", "p1"]
	var c_idx: int = _acct_idx(led, city_acct)
	var l_idx: int = _acct_idx(led, lord_acct)
	var tr_idx: int = _acct_idx(led, treasury_acct)
	var p_idx: int = _acct_idx(led, player_acct)

	var wh_city: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, TEST_CITY_ID, TEST_CITY_ID, q_scale, m_scale)
	wh_city.deposit_with_total_cost("rice", int(sec["city_init_rice_raw"]), int(sec["city_init_rice_cost_raw"]), int(sec["city_init_rice_cost_raw"]))
	wh_city.deposit_with_total_cost("timber", int(sec["city_init_timber_raw"]), int(sec["city_init_timber_cost_raw"]), int(sec["city_init_timber_cost_raw"]))
	var wh_player: Warehouse = Warehouse.new(Warehouse.OwnerType.PLAYER, TEST_CITY_ID, "p1", q_scale, m_scale)
	wh_player.deposit_with_total_cost("timber", int(sec["player_init_timber_raw"]), int(sec["player_init_timber_cost_raw"]), int(sec["player_init_timber_cost_raw"]))

	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(q_scale, m_scale)
	var ctx: Dictionary = {
		"ledger": led,
		"city_accounts": {TEST_CITY_ID: city_acct},
		"warehouses": [wh_city, wh_player],
		"fleet_registry": reg,
	}
	var capex_map: Dictionary = sec["workshop_standard_capex_by_tier_raw"]
	var eng_fast: Accounting = Accounting.create(
		m_scale,
		q_scale,
		int(sec["housing_standard_capex_raw"]),
		int(sec["housing_standard_beds"]),
		capex_map,
		TEST_DAYS_PER_YEAR)["engine"]
	eng_fast.capture_initial_baselines(ctx)

	# 執行真實 settlement.gd 每日結算驗證跨模組連動
	var locked_prices: Dictionary = {}
	var raw_lp: Dictionary = sec["locked_prices"]
	for gid_v in raw_lp:
		var pr: Array = raw_lp[gid_v]
		locked_prices[String(gid_v)] = [BigInt.from_text(String(pr[0])), BigInt.from_text(String(pr[1]))]
	var whs_dict: Dictionary = {
		Settlement.wh_key(wh_city): wh_city,
		Settlement.wh_key(wh_player): wh_player,
	}
	var poor_c: int = Settlement.CLASS_VALUES.find("poor")
	var mid_c: int = Settlement.CLASS_VALUES.find("middle")
	var workshops: Array = [
		Settlement.make_workshop_spec(led, {
			"workshop_id": "ws_lord_t2", "owner_account": l_idx, "warehouse": wh_city,
			"worker_class": mid_c, "locked_workers": 6, "max_workers": 8,
			"output_good_id": "furniture", "full_output_qty": 4000,
			"full_input_demands": [["timber", 2000]],
			"is_mothballed": false, "recipe_id": "make_furniture", "tier": 2,
		}),
		Settlement.make_workshop_spec(led, {
			"workshop_id": "ws_city_t1", "owner_account": c_idx, "warehouse": wh_city,
			"worker_class": poor_c, "locked_workers": 5, "max_workers": 6,
			"output_good_id": "silk", "full_output_qty": 2000,
			"full_input_demands": [["timber", 1000]],
			"is_mothballed": false, "recipe_id": "weave_silk", "tier": 1,
		}),
		Settlement.make_workshop_spec(led, {
			"workshop_id": "ws_player_t3", "owner_account": p_idx, "warehouse": wh_player,
			"worker_class": mid_c, "locked_workers": 4, "max_workers": 6,
			"output_good_id": "furniture", "full_output_qty": 2000,
			"full_input_demands": [["timber", 1000]],
			"is_mothballed": false, "recipe_id": "make_furniture_p", "tier": 3,
		}),
	]
	var housing: Array = [
		Settlement.make_housing_spec(led, {
			"owner_account": l_idx,
			"residents_by_class": [[poor_c, 40], [mid_c, 20]],
			"zone_residents_by_class": [
				["inner_core", [[mid_c, 20]], 1, 40],
				["city_outer", [[poor_c, 30]], 1, 40],
				["suburb", [[poor_c, 10]], 1, 40],
			],
		}),
	]
	var lrs: Array = [
		{
			"owner_account": l_idx, "recipient_account": tr_idx,
			"housing_charges_by_zone": [["inner_core", 3000, 1, 40], ["city_outer", 2000, 1, 40], ["suburb", 1000, 1, 40]],
			"workshop_charges_by_tier": [[2, 4000, 1]],
		},
		{
			"owner_account": p_idx, "recipient_account": tr_idx,
			"housing_charges_by_zone": [],
			"workshop_charges_by_tier": [[3, 2000, 1]],
		},
	]
	var rep_live: Dictionary = Settlement.run_daily_settlement({
		"round_index": ROUND_ONE,
		"city_account": c_idx,
		"city_warehouse": wh_city,
		"warehouses": whs_dict,
		"ledger": led,
		"locked_market_prices": locked_prices,
		"locked_populations": {poor_c: 40, mid_c: 20},
		"per_capita_consumption": {
			poor_c: {"rice": [BigInt.from_int(1), BigInt.from_int(2)]},
			mid_c: {"rice": [BigInt.from_int(1), BigInt.from_int(1)]},
		},
		"workshops": workshops,
		"housing_occupancies": housing,
		"wages_by_class": {poor_c: [BigInt.from_int(10), BigInt.from_int(1)], mid_c: [BigInt.from_int(25), BigInt.from_int(1)]},
		"rents_by_class": {poor_c: [BigInt.from_int(2), BigInt.from_int(1)], mid_c: [BigInt.from_int(5), BigInt.from_int(1)]},
		"land_rent_charges": lrs,
	})
	if rep_live.is_empty():
		fails.append("accounting sec4: Settlement.run_daily_settlement 失敗：%s" % Int128Math.take_error())
		return {}

	var rep_json: Dictionary = sec["settlement_report"]
	eng_fast.record_city_daily_settlement(TEST_CITY_ID, city_acct, rep_json, locked_prices)

	var eng_fb: Accounting = Accounting.create(
		m_scale,
		q_scale,
		int(sec["housing_standard_capex_raw"]),
		int(sec["housing_standard_beds"]),
		capex_map,
		TEST_DAYS_PER_YEAR)["engine"]
	eng_fb._initial_inventory_raw = eng_fast._initial_inventory_raw.duplicate()
	var rep_fb: Dictionary = rep_json.duplicate(true)
	rep_fb["workshop_group_summaries"] = []
	eng_fb.record_city_daily_settlement(TEST_CITY_ID, city_acct, rep_fb, locked_prices)

	var final_bals: Array = []
	for ref_v in [city_acct, lord_acct, player_acct, treasury_acct]:
		var ref: Array = ref_v
		final_bals.append([ref, led.balance_of(_acct_idx(led, ref))])

	# >2^63 大數內部轉移計價防溢位測試
	var h_src: Dictionary = sec["huge_transfer"]
	var eng_huge: Accounting = Accounting.create(m_scale, q_scale)["engine"]
	var h_prices: Dictionary = {}
	for gid_v in (h_src["prices"] as Dictionary):
		h_prices[String(gid_v)] = h_src["prices"][gid_v]
	eng_huge.record_city_daily_settlement(TEST_CITY_ID, h_src["city_account"], h_src["report"], h_prices)
	var h_buckets: Array = eng_huge.workshop_group_buckets_for_output_good("silk")
	if h_buckets.size() != 1:
		fails.append("accounting sec4: huge_transfer 工坊群組桶數目不為 1")
		return {}
	var h_gb: Accounting.WorkshopGroupPnLBucket = h_buckets[0]

	return {
		"money_scale": m_scale,
		"qty_scale": q_scale,
		"housing_standard_capex_raw": int(sec["housing_standard_capex_raw"]),
		"housing_standard_beds": int(sec["housing_standard_beds"]),
		"workshop_standard_capex_by_tier_raw": capex_map,
		"initial_balances": sec["initial_balances"],
		"final_balances": final_bals,
		"city_init_rice_raw": int(sec["city_init_rice_raw"]),
		"city_init_rice_cost_raw": int(sec["city_init_rice_cost_raw"]),
		"city_init_timber_raw": int(sec["city_init_timber_raw"]),
		"city_init_timber_cost_raw": int(sec["city_init_timber_cost_raw"]),
		"player_init_timber_raw": int(sec["player_init_timber_raw"]),
		"player_init_timber_cost_raw": int(sec["player_init_timber_cost_raw"]),
		"city_end_val_raw": wh_city.total_accounting_inventory_value_raw(),
		"player_end_val_raw": wh_player.total_accounting_inventory_value_raw(),
		"locked_prices": sec["locked_prices"],
		"settlement_report": rep_json,
		"expected_fast_summary": eng_fast.export_exact_summary(ctx),
		"expected_fallback_summary": eng_fb.export_exact_summary(ctx),
		"huge_transfer": {
			"city_account": h_src["city_account"],
			"report": h_src["report"],
			"prices": h_src["prices"],
			"expected_output_val_raw": h_gb.internal_output_value_raw,
			"expected_input_cost_raw": h_gb.internal_input_cost_raw,
		},
	}


static func run(g: Dictionary, extra_errors: Array) -> Dictionary:
	var t0_us: int = Time.get_ticks_usec()

	var sec1: Array = _run_section1_format(g["pure_format_cases"], extra_errors)
	var sec2: Dictionary = _run_section2_events_and_reorg(g["events_and_fleet_reorg"], extra_errors)
	var sec3: Dictionary = _run_section3_shipbuilding_pcrl(g["shipbuilding_pcrl_and_errors"], extra_errors)
	var sec4: Dictionary = _run_section4_settlement_and_large(g["settlement_groups_and_large_transfer"], extra_errors)

	var elapsed_us: int = Time.get_ticks_usec() - t0_us
	var elapsed_ms_str: String = "%d.%03d" % [elapsed_us / USEC_PER_MSEC_HUNDREDTHS, elapsed_us % USEC_PER_MSEC_HUNDREDTHS]
	print("[M4C] accounting 總耗時: %s ms" % elapsed_ms_str)

	return {
		"schema_version": int(g["schema_version"]),
		"source_tag": String(g["source_tag"]),
		"pure_format_cases": sec1,
		"events_and_fleet_reorg": sec2,
		"shipbuilding_pcrl_and_errors": sec3,
		"settlement_groups_and_large_transfer": sec4,
	}
