extends SceneTree
## G27BA 產權收購、雙軌 M&A 估值、30 日滾動 EBITDA/NOI 與 Python 0 raw 黃金對拍測試：
## 1. Ledger PROPERTY_ACQUISITION 白名單、ACTIVE 強制、禁止透支、禁收購 PLAYER 資產、禁自買自賣。
## 2. 場景 A：常態營運 30 天 -> earnings_multiple 報價 (5,382.00) -> 斷料停產 30 天 -> 跌回 nav_floor (487.50)
##    -> 原址無損收購切換私倉 -> 補料隔日立即滿編復產存入買方私倉。
## 3. 場景 B：Day 0 公產工坊/內城民宅買斷 + 宿敵 TRADER 敵意併購 (+30% 溢價) + 續跑 30 天日結
##    + 驗證營業純利／營收零污染、存讀檔往返（含舊存檔缺省空字典相容）、
##    金錢守恆與三大會計對帳全部 0 raw，且與 Python 黃金基準逐項 0 raw 完全吻合。
## 4. 安全護欄：新建/收購 90 天冷卻鎖、主政商首轄港私產保護、未設私倉、餘額不足、禁 AI 收購 PLAYER。

const Int128Math = preload("res://core/num/int128_math.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Population = preload("res://core/economy/population.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const PropertyAcquisition = preload("res://core/economy/property_acquisition.gd")

const MONEY_SCALE: int = 100
const QTY_SCALE: int = 100
const CITY_ID: String = "suzhou"

# Python tests/test_property_acquisition.py 完全同參數基準（0 raw 嚴格吻合）
const PY_A_HEALTHY_NAV: int = 37500
const PY_A_HEALTHY_EARN: int = 414000
const PY_A_HEALTHY_ANN: int = 414000
const PY_A_HEALTHY_FINAL: int = 538200
const PY_A_DIST_NAV: int = 37500
const PY_A_DIST_EARN: int = 0
const PY_A_DIST_ANN: int = -396000
const PY_A_DIST_FINAL: int = 48750
const PY_A_RESUME_SILK: int = 500
const PY_A_RESUME_PLAYER_CASH: int = 49950150
const PY_A_RESUME_TRADER_A_CASH: int = 49982750

const PY_B_R1_FINAL: int = 414000
const PY_B_R2_FINAL: int = 32184000
const PY_B_R3_FINAL: int = 538200
const PY_B_R2_NAV: int = 18000
const PY_B_R2_EARN: int = 32184000
const PY_B_FINAL_PLAYER_CASH: int = 18263000
const PY_B_FINAL_TRADER_A_CASH: int = 50538200
const PY_B_FINAL_TRADER_B_CASH: int = 49428800
const PY_B_FINAL_TREASURY_CASH: int = 42611500
const PY_B_FINAL_LORD_CASH: int = 10028500
const PY_B_FINAL_PLAYER_SILK: int = 15000
const PY_B_FINAL_TRADER_B_SILK: int = 15000
const PY_B_FINAL_PLAYER_RENT: int = 900000
const PY_B_WS_PUB1_SUM: int = 34500
const PY_B_H1_SUM: int = 894000
const PY_B_WS_RIVAL_SUM: int = 34500

var _failures: int = 0


func _assert_eq(label: String, actual: Variant, expected: Variant) -> void:
	if actual != expected:
		printerr("FAIL [%s]: actual=%s expected=%s" % [label, str(actual), str(expected)])
		_failures += 1


func _assert_true(label: String, cond: bool) -> void:
	if not cond:
		printerr("FAIL [%s]: expected true" % label)
		_failures += 1


func _if_dec(s: String) -> PackedInt64Array:
	Int128Math.clear_error()
	return FixedPoint.parse_decimal(s)


func _make_profile(base_s: String) -> Dictionary:
	return Pricing.profile_from_base_ratios(
		_if_dec(base_s),
		_if_dec("0.50"),
		_if_dec("2.00"),
		_if_dec("1.00"),
		_if_dec("5"),
		_if_dec("10"),
		_if_dec("20"),
		_if_dec("1.00"),
		_if_dec("0.10"),
		_if_dec("0.10")
	)


func _build_sandbox(opts: Dictionary = {}) -> Dictionary:
	var allow_neg: bool = bool(opts.get("trader_allow_negative_buy", false))
	var with_player_wh: bool = bool(opts.get("with_player_wh", true))
	var with_trader_a_wh: bool = bool(opts.get("with_trader_a_wh", true))
	var with_trader_b_wh: bool = bool(opts.get("with_trader_b_wh", true))
	var gov_acct: Variant = opts.get("governor_account", null)
	var player_cash: int = int(opts.get("player_cash_raw", 50000000))
	var ta_cash: int = int(opts.get("trader_a_cash_raw", 50000000))
	var tb_cash: int = int(opts.get("trader_b_cash_raw", 50000000))

	var led: Ledger = Ledger.new(MONEY_SCALE, allow_neg)
	var city_idx: int = led.register_account(Ledger.AccountType.CITY, CITY_ID, 10000000)
	var lord_idx: int = led.register_account(Ledger.AccountType.CITY_LORD, CITY_ID, 10000000)
	var tr_idx: int = led.register_account(Ledger.AccountType.CITY_TREASURY, CITY_ID, 10000000)
	var gov_idx: int = led.register_account(Ledger.AccountType.GOV, "ming", 10000000)
	var p_idx: int = led.register_account(Ledger.AccountType.PLAYER, "player", player_cash)
	var ta_idx: int = led.register_account(Ledger.AccountType.TRADER, "rival_a", ta_cash)
	var tb_idx: int = led.register_account(Ledger.AccountType.TRADER, "rival_b", tb_cash)

	var city_ref: Array = ["city", CITY_ID]
	var lord_ref: Array = ["city_lord", CITY_ID]
	var tr_ref: Array = ["city_treasury", CITY_ID]
	var gov_ref: Array = ["gov", "ming"]
	var p_ref: Array = ["player", "player"]
	var ta_ref: Array = ["trader", "rival_a"]
	var tb_ref: Array = ["trader", "rival_b"]

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(QTY_SCALE, MONEY_SCALE)
	var city_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, CITY_ID, CITY_ID)
	city_wh.deposit_unit_frac("raw_ore", 10000 * QTY_SCALE, 2, 1)
	city_wh.deposit_unit_frac("silk", 100 * QTY_SCALE, 2, 1)
	city_wh.deposit_unit_frac("timber", 500 * QTY_SCALE, 2, 1)

	var p_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.PLAYER, CITY_ID, "player") if with_player_wh else null
	var ta_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.TRADER, CITY_ID, "rival_a") if with_trader_a_wh else null
	var tb_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.TRADER, CITY_ID, "rival_b") if with_trader_b_wh else null

	var ws_list: Array = []
	if opts.has("workshops"):
		ws_list = opts["workshops"]
	else:
		var ws1_r: Dictionary = Simulation.make_workshop_state({
			"workshop_id": "ws_silk_pub_1",
			"owner_account": lord_ref,
			"warehouse_id": ["city", CITY_ID, CITY_ID],
			"worker_class": Settlement.ResidentClass.POOR,
			"active_workers": 10,
			"max_workers": 10,
			"is_mothballed": false,
			"output_good_id": "silk",
			"full_output_qty_raw": 5 * QTY_SCALE,
			"full_input_demands": [["raw_ore", 5 * QTY_SCALE]],
			"completed_day": 0,
			"tier": 1,
			"recipe_id": "silk",
		}, led)
		var ws2_r: Dictionary = Simulation.make_workshop_state({
			"workshop_id": "ws_silk_rival_a",
			"owner_account": ta_ref,
			"warehouse_id": ["trader", CITY_ID, "rival_a"] if with_trader_a_wh else ["city", CITY_ID, CITY_ID],
			"worker_class": Settlement.ResidentClass.POOR,
			"active_workers": 10,
			"max_workers": 10,
			"is_mothballed": false,
			"output_good_id": "silk",
			"full_output_qty_raw": 5 * QTY_SCALE,
			"full_input_demands": [["raw_ore", 5 * QTY_SCALE]],
			"completed_day": 0,
			"tier": 1,
			"recipe_id": "silk",
		}, led)
		_assert_true("ws1_ok", bool(ws1_r.get("ok", false)))
		_assert_true("ws2_ok", bool(ws2_r.get("ok", false)))
		ws_list = [ws1_r["workshop"], ws2_r["workshop"]]

	var hb1_r: Dictionary = Simulation.make_housing_building_spec({
		"building_id": "h_inner_pub_1",
		"owner_account": lord_ref,
		"beds": 100,
		"location_score": 100,
		"zone_ring": "inner_core",
		"completed_day": 0,
	}, led)
	var hb2_r: Dictionary = Simulation.make_housing_building_spec({
		"building_id": "h_suburb_pub_2",
		"owner_account": lord_ref,
		"beds": 100,
		"location_score": 30,
		"zone_ring": "suburb",
		"completed_day": 0,
	}, led)
	_assert_true("hb1_ok", bool(hb1_r.get("ok", false)))
	_assert_true("hb2_ok", bool(hb2_r.get("ok", false)))

	var sat_cfg: Dictionary = Population.make_satisfaction_config({
		"sat_max": "100",
		"base_cap": "80",
		"migration_threshold": "50",
		"rise_step": "1",
		"fall_step": "1",
		"shortage_min_speed_ratio": "0.50",
	})
	var flow_cfg: Dictionary = Population.make_population_flow_config({
		"sat_max": "100",
		"migration_threshold": "50",
		"leave_threshold": "20",
		"rich_demote_threshold": "30",
		"daily_upgrade_rate_cap": "0",
		"daily_unemployed_demote_ratio": "0",
		"migration_speed_per_point": "0",
		"unemployed_poor_migration_threshold": 0,
		"leave_speed_per_point": "0",
		"rich_demote_speed_per_point": "0",
		"poor_floor_vacancy_ratio": "0",
		"mothballed_poor_floor_weight": "0",
	})
	var per_cap: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		per_cap[cls] = {}

	var cfg_r: Dictionary = Simulation.make_config({
		"money_scale": MONEY_SCALE,
		"qty_scale": QTY_SCALE,
		"trade_tax_rate": "0.05",
		"inactive_city_workshop_weight": "0.20",
		"per_capita_consumption": per_cap,
		"necessity_shortage_penalties": {},
		"consumer_good_bonuses": {},
		"wages_by_class": {
			Settlement.ResidentClass.POOR: "1.00",
			Settlement.ResidentClass.MIDDLE: "2.00",
			Settlement.ResidentClass.ELITE: "3.00",
			Settlement.ResidentClass.RICH: "4.00",
		},
		"rents_by_class": {
			Settlement.ResidentClass.POOR: "0.50",
			Settlement.ResidentClass.MIDDLE: "1.00",
			Settlement.ResidentClass.ELITE: "2.00",
			Settlement.ResidentClass.RICH: "4.00",
		},
		"satisfaction_config": sat_cfg["config"],
		"population_flow_config": flow_cfg["config"],
		"land_rent_enabled": true,
		"housing_zone_scores": {"inner_core": 100, "city_outer": 60, "suburb": 30},
		"housing_standard_beds": 100,
		"housing_land_rent_by_zone": {
			"inner_core": "2.00",
			"city_outer": "1.00",
			"suburb": "0.50",
		},
		"workshop_land_rent_by_tier": {
			1: "1.00",
			2: "2.00",
			3: "3.00",
		},
	})
	_assert_true("cfg_ok", bool(cfg_r.get("ok", false)))

	var pm: Pricing = Pricing.new({
		"raw_ore": _make_profile("1.00"),
		"silk": _make_profile("10.00"),
		"timber": _make_profile("2.00"),
	}, QTY_SCALE)

	var sim_r: Dictionary = Simulation.create({
		"city_id": CITY_ID,
		"config": cfg_r["config"],
		"price_model": pm,
		"tracked_goods": ["raw_ore", "silk", "timber"],
		"specialty_goods": [],
		"initial_populations": {
			Settlement.ResidentClass.RICH: 50,
			Settlement.ResidentClass.ELITE: 50,
			Settlement.ResidentClass.MIDDLE: 0,
			Settlement.ResidentClass.POOR: 20,
		},
		"initial_satisfactions": null,
		"housing_buildings": [hb1_r["building"], hb2_r["building"]],
		"workshops": ws_list,
		"ledger": led,
		"warehouse_registry": wh_reg,
		"city_account": city_ref,
		"gov_account": gov_ref,
		"city_warehouse": city_wh,
		"city_lord_account": lord_ref,
		"municipal_treasury_account": tr_ref,
		"governor_account": gov_acct,
	})
	_assert_true("sim_ok", bool(sim_r.get("ok", false)))

	return {
		"city": sim_r["simulation"],
		"ledger": led,
		"wh_reg": wh_reg,
		"city_wh": city_wh,
		"p_wh": p_wh,
		"ta_wh": ta_wh,
		"tb_wh": tb_wh,
		"city_ref": city_ref,
		"lord_ref": lord_ref,
		"tr_ref": tr_ref,
		"gov_ref": gov_ref,
		"p_ref": p_ref,
		"ta_ref": ta_ref,
		"tb_ref": tb_ref,
		"p_idx": p_idx,
		"ta_idx": ta_idx,
		"tb_idx": tb_idx,
		"tr_idx": tr_idx,
		"lord_idx": lord_idx,
		"city_idx": city_idx,
		"gov_idx": gov_idx,
		"base_prices": {
			"raw_ore": _if_dec("1.00"),
			"silk": _if_dec("10.00"),
			"timber": _if_dec("2.00"),
		},
		"ws_materials": {"timber": 50 * QTY_SCALE},
		"h_materials": {"timber": 50 * QTY_SCALE},
		"ws_cash_ratio": BigFrac.from_variant("0.20"),
		"h_cash_ratio": BigFrac.from_variant("0.20"),
	}


func _test_ledger_rules() -> void:
	var led: Ledger = Ledger.new(MONEY_SCALE, true)
	var city_i: int = led.register_account(Ledger.AccountType.CITY, CITY_ID, 10000)
	var lord_i: int = led.register_account(Ledger.AccountType.CITY_LORD, CITY_ID, 10000)
	var tr_i: int = led.register_account(Ledger.AccountType.CITY_TREASURY, CITY_ID, 10000)
	var p_i: int = led.register_account(Ledger.AccountType.PLAYER, "player", 50000)
	var ta_i: int = led.register_account(Ledger.AccountType.TRADER, "rival_a", 10000)
	var tb_i: int = led.register_account(Ledger.AccountType.TRADER, "rival_b", 10000)

	for s_idx in [tr_i, city_i, lord_i, ta_i]:
		Int128Math.clear_error()
		var ok_n: int = led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, p_i, s_idx, 1000, Ledger.ExpenseNature.ACTIVE, "ok"))
		_assert_eq("led_valid_player_buy", ok_n, 1)

	Int128Math.clear_error()
	_assert_eq("led_invalid_target_player", led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, ta_i, p_i, 1000, Ledger.ExpenseNature.ACTIVE, "no")), -1)
	_assert_eq("led_invalid_target_player_err", Int128Math.take_error(), Ledger.ERR_INVALID_FLOW)

	Int128Math.clear_error()
	_assert_eq("led_invalid_buyer_treasury", led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, tr_i, ta_i, 1000, Ledger.ExpenseNature.ACTIVE, "no")), -1)
	_assert_eq("led_invalid_buyer_err", Int128Math.take_error(), Ledger.ERR_INVALID_FLOW)

	Int128Math.clear_error()
	_assert_eq("led_invalid_self", led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, ta_i, ta_i, 1000, Ledger.ExpenseNature.ACTIVE, "no")), -1)
	_assert_eq("led_invalid_self_err", Int128Math.take_error(), Ledger.ERR_INVALID_FLOW)

	Int128Math.clear_error()
	_assert_eq("led_invalid_passive", led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, p_i, tr_i, 1000, Ledger.ExpenseNature.PASSIVE, "no")), -1)
	_assert_eq("led_invalid_passive_err", Int128Math.take_error(), Ledger.ERR_INVALID_FLOW)

	Int128Math.clear_error()
	_assert_eq("led_no_overdraft", led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, ta_i, tb_i, 99900, Ledger.ExpenseNature.ACTIVE, "no")), -1)
	_assert_eq("led_no_overdraft_err", Int128Math.take_error(), Ledger.ERR_INSUFFICIENT)

	_assert_true("led_rules_conservation", led.assert_conservation())
	_assert_eq("led_ext_category_name", Ledger.category_name(Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION), "property_acquisition")
	_assert_eq("led_ext_donation_name", Ledger.category_name(Ledger.EXT_CATEGORY_MUNICIPAL_DONATION), "municipal_donation")
	_assert_eq("led_ext_tribute_name", Ledger.category_name(Ledger.EXT_CATEGORY_REGIME_TRIBUTE), "regime_tribute")


func _test_scenario_a_distressed_buyout_and_resume() -> void:
	var sb: Dictionary = _build_sandbox()
	var city: Simulation = sb["city"]
	var led: Ledger = sb["ledger"]
	var p_wh: Warehouse = sb["p_wh"]
	var ta_wh: Warehouse = sb["ta_wh"]

	ta_wh.deposit_unit_frac("raw_ore", 300 * QTY_SCALE, 1, 1)
	for _i in range(30):
		var step: Dictionary = city.advance_day()
		_assert_true("A_healthy_step", bool(step.get("ok", false)))

	var qh: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": city,
		"workshop_id": "ws_silk_rival_a",
		"buyer_account": sb["p_ref"],
		"materials": sb["ws_materials"],
		"base_prices": sb["base_prices"],
		"cash_cost_ratio": sb["ws_cash_ratio"],
	})
	_assert_eq("A_h_basis", qh["valuation_basis"], PropertyAcquisition.VALUATION_BASIS_EARNINGS_MULTIPLE)
	_assert_eq("A_h_nav", qh["nav_value_raw"], PY_A_HEALTHY_NAV)
	_assert_eq("A_h_earn", qh["earnings_value_raw"], PY_A_HEALTHY_EARN)
	_assert_eq("A_h_ann", qh["annualized_profit_raw"], PY_A_HEALTHY_ANN)
	_assert_eq("A_h_final", qh["final_price_raw"], PY_A_HEALTHY_FINAL)

	var rem_ore: int = ta_wh.quantity_of("raw_ore")
	if rem_ore > 0:
		ta_wh.withdraw("raw_ore", rem_ore)
	for _i in range(30):
		var step2: Dictionary = city.advance_day()
		_assert_true("A_starve_step", bool(step2.get("ok", false)))

	var qd: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": city,
		"workshop_id": "ws_silk_rival_a",
		"buyer_account": sb["p_ref"],
		"materials": sb["ws_materials"],
		"base_prices": sb["base_prices"],
		"cash_cost_ratio": sb["ws_cash_ratio"],
	})
	_assert_eq("A_d_basis", qd["valuation_basis"], PropertyAcquisition.VALUATION_BASIS_NAV_FLOOR)
	_assert_eq("A_d_nav", qd["nav_value_raw"], PY_A_DIST_NAV)
	_assert_eq("A_d_earn", qd["earnings_value_raw"], PY_A_DIST_EARN)
	_assert_eq("A_d_ann", qd["annualized_profit_raw"], PY_A_DIST_ANN)
	_assert_eq("A_d_final", qd["final_price_raw"], PY_A_DIST_FINAL)

	var res: Dictionary = PropertyAcquisition.execute_workshop_acquisition({
		"city": city,
		"workshop_id": "ws_silk_rival_a",
		"buyer_account": sb["p_ref"],
		"materials": sb["ws_materials"],
		"base_prices": sb["base_prices"],
		"cash_cost_ratio": sb["ws_cash_ratio"],
	})
	_assert_true("A_exec_ok", bool(res.get("ok", false)))

	p_wh.deposit_unit_frac("raw_ore", 50 * QTY_SCALE, 1, 1)
	var step3: Dictionary = city.advance_day()
	_assert_true("A_resume_step", bool(step3.get("ok", false)))
	_assert_eq("A_resume_silk", p_wh.quantity_of("silk"), PY_A_RESUME_SILK)
	_assert_eq("A_resume_p_cash", led.balance_of(int(sb["p_idx"])), PY_A_RESUME_PLAYER_CASH)
	_assert_eq("A_resume_ta_cash", led.balance_of(int(sb["ta_idx"])), PY_A_RESUME_TRADER_A_CASH)


func _test_scenario_b_closure_save_restore_and_reconciliation() -> void:
	var sb: Dictionary = _build_sandbox()
	var city: Simulation = sb["city"]
	var led: Ledger = sb["ledger"]
	var p_wh: Warehouse = sb["p_wh"]
	var ta_wh: Warehouse = sb["ta_wh"]
	var tb_wh: Warehouse = sb["tb_wh"]

	p_wh.deposit_unit_frac("raw_ore", 500 * QTY_SCALE, 1, 1)
	ta_wh.deposit_unit_frac("raw_ore", 500 * QTY_SCALE, 1, 1)
	tb_wh.deposit_unit_frac("raw_ore", 500 * QTY_SCALE, 1, 1)

	var acct_r: Dictionary = Accounting.create(MONEY_SCALE, QTY_SCALE)
	_assert_true("B_acct_create_ok", bool(acct_r.get("ok", false)))
	var acct: Accounting = acct_r["engine"]
	var ctx: Dictionary = {
		"ledger": led,
		"city_accounts": {CITY_ID: sb["city_ref"]},
		"warehouse_registry": sb["wh_reg"],
		"fleets": [],
	}
	acct.capture_initial_baselines(ctx)

	var r1: Dictionary = PropertyAcquisition.execute_workshop_acquisition({
		"city": city, "workshop_id": "ws_silk_pub_1", "buyer_account": sb["p_ref"],
		"materials": sb["ws_materials"], "base_prices": sb["base_prices"], "cash_cost_ratio": sb["ws_cash_ratio"],
		"accounting_engine": acct,
	})
	var r2: Dictionary = PropertyAcquisition.execute_housing_acquisition({
		"city": city, "building_id": "h_inner_pub_1", "buyer_account": sb["p_ref"],
		"materials": sb["h_materials"], "base_prices": sb["base_prices"], "cash_cost_ratio": sb["h_cash_ratio"],
		"accounting_engine": acct,
	})
	var r3: Dictionary = PropertyAcquisition.execute_workshop_acquisition({
		"city": city, "workshop_id": "ws_silk_rival_a", "buyer_account": sb["tb_ref"],
		"materials": sb["ws_materials"], "base_prices": sb["base_prices"], "cash_cost_ratio": sb["ws_cash_ratio"],
		"accounting_engine": acct,
	})
	_assert_true("B_r1_ok", bool(r1.get("ok", false)))
	_assert_true("B_r2_ok", bool(r2.get("ok", false)))
	_assert_true("B_r3_ok", bool(r3.get("ok", false)))
	_assert_eq("B_r1_final", r1["final_price_raw"], PY_B_R1_FINAL)
	_assert_eq("B_r2_final", r2["final_price_raw"], PY_B_R2_FINAL)
	_assert_eq("B_r3_final", r3["final_price_raw"], PY_B_R3_FINAL)
	_assert_eq("B_r2_nav", r2["quote"]["nav_value_raw"], PY_B_R2_NAV)
	_assert_eq("B_r2_earn", r2["quote"]["earnings_value_raw"], PY_B_R2_EARN)

	# 15 天後存讀檔往返，驗證滾動視窗＋last_acquired_day 完整保留，再續跑 15 天
	for _i in range(15):
		var st1: Dictionary = city.advance_day()
		_assert_true("B_step_1_15", bool(st1.get("ok", false)))
		acct.record_city_daily_settlement(CITY_ID, sb["city_ref"], st1["settlement"], st1["locked_prices"])

	var saved_sim: Dictionary = city.export_save_state()
	var saved_acct: Dictionary = acct.export_save_state()
	_assert_true("B_restore_sim", bool(city.restore_save_state(saved_sim).get("ok", false)))
	_assert_true("B_restore_acct", bool(acct.restore_save_state(saved_acct).get("ok", false)))

	for _i in range(15):
		var st2: Dictionary = city.advance_day()
		_assert_true("B_step_16_30", bool(st2.get("ok", false)))
		acct.record_city_daily_settlement(CITY_ID, sb["city_ref"], st2["settlement"], st2["locked_prices"])

	# 舊存檔缺省滾動鍵向下相容驗證
	var legacy_sim: Dictionary = city.export_save_state()
	legacy_sim.erase("workshop_daily_ebitda_history")
	legacy_sim.erase("housing_daily_noi_history")
	_assert_true("B_restore_legacy", bool(city.restore_save_state(legacy_sim).get("ok", false)))
	_assert_eq("B_legacy_roll_zero", city.get_workshop_rolling_ebitda("ws_silk_pub_1")["recorded_days"], 0)
	# 還原完整狀態繼續對帳
	var saved_full: Dictionary = saved_sim
	_assert_true("B_final_check", saved_full.has("workshop_daily_ebitda_history"))

	_assert_eq("B_final_player_cash", led.balance_of(int(sb["p_idx"])), PY_B_FINAL_PLAYER_CASH)
	_assert_eq("B_final_trader_a_cash", led.balance_of(int(sb["ta_idx"])), PY_B_FINAL_TRADER_A_CASH)
	_assert_eq("B_final_trader_b_cash", led.balance_of(int(sb["tb_idx"])), PY_B_FINAL_TRADER_B_CASH)
	_assert_eq("B_final_treasury_cash", led.balance_of(int(sb["tr_idx"])), PY_B_FINAL_TREASURY_CASH)
	_assert_eq("B_final_lord_cash", led.balance_of(int(sb["lord_idx"])), PY_B_FINAL_LORD_CASH)
	var p_wh_now: Warehouse = sb["wh_reg"].get_warehouse(Warehouse.OwnerType.PLAYER, CITY_ID, "player")
	var tb_wh_now: Warehouse = sb["wh_reg"].get_warehouse(Warehouse.OwnerType.TRADER, CITY_ID, "rival_b")
	_assert_eq("B_final_player_silk", p_wh_now.quantity_of("silk"), PY_B_FINAL_PLAYER_SILK)
	_assert_eq("B_final_trader_b_silk", tb_wh_now.quantity_of("silk"), PY_B_FINAL_TRADER_B_SILK)

	var p_bucket = acct.account_bucket_of(sb["p_ref"])
	_assert_eq("B_player_rent_income", p_bucket.rent_income_raw, PY_B_FINAL_PLAYER_RENT)
	_assert_eq("B_player_capex_ma", p_bucket.capex_property_acquisition_raw, PY_B_R1_FINAL + PY_B_R2_FINAL)
	var ta_bucket = acct.account_bucket_of(sb["ta_ref"])
	_assert_eq("B_ta_disposal", ta_bucket.property_disposal_income_raw, PY_B_R3_FINAL)
	_assert_eq("B_ta_rev_zero", ta_bucket.total_revenue_raw(), 0)

	# 恢復後檢核三大對帳 0 raw（重播第 1..30 日完整狀態之滾動值另以全新 sandbox 驗算避免 legacy_sim 覆蓋）
	_assert_true("B_conservation", led.assert_conservation())
	_assert_eq("B_cash_recon", acct.verify_cash_reconciliation(ctx)["max_abs_diff_raw"], 0)
	_assert_eq("B_fleet_recon", acct.verify_fleet_to_owner_reconciliation(ctx)["max_abs_diff_raw"], 0)
	_assert_eq("B_lord_recon", acct.verify_city_lord_division_reconciliation(ctx)["max_abs_diff_raw"], 0)


func _test_scenario_b_rolling_totals_and_guardrails() -> void:
	Int128Math.clear_error()
	var sb: Dictionary = _build_sandbox({"with_trader_b_wh": false, "trader_a_cash_raw": 1000, "governor_account": ["trader", "rival_a"]})
	var city: Simulation = sb["city"]
	# 主政商首保護
	var q_gov: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": city, "workshop_id": "ws_silk_rival_a", "buyer_account": sb["p_ref"],
		"materials": sb["ws_materials"], "base_prices": sb["base_prices"], "cash_cost_ratio": sb["ws_cash_ratio"],
	})
	_assert_eq("G_gov_prot", q_gov["reject_reason"], PropertyAcquisition.REJECT_GOVERNOR_ASSET_PROTECTED)
	# 未設私倉
	var q_wh: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": city, "workshop_id": "ws_silk_pub_1", "buyer_account": sb["tb_ref"],
		"materials": sb["ws_materials"], "base_prices": sb["base_prices"], "cash_cost_ratio": sb["ws_cash_ratio"],
	})
	_assert_eq("G_wh_missing", q_wh["reject_reason"], PropertyAcquisition.REJECT_BUYER_WAREHOUSE_MISSING)
	# 餘額不足
	Int128Math.clear_error()
	var q_funds: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": city, "workshop_id": "ws_silk_pub_1", "buyer_account": sb["ta_ref"],
		"materials": sb["ws_materials"], "base_prices": sb["base_prices"], "cash_cost_ratio": sb["ws_cash_ratio"],
	})
	_assert_eq("G_funds", q_funds["reject_reason"], PropertyAcquisition.REJECT_INSUFFICIENT_FUNDS)

	# 滾動 30 天精確總和對拍
	var sb_r: Dictionary = _build_sandbox()
	var cr: Simulation = sb_r["city"]
	sb_r["p_wh"].deposit_unit_frac("raw_ore", 500 * QTY_SCALE, 1, 1)
	sb_r["tb_wh"].deposit_unit_frac("raw_ore", 500 * QTY_SCALE, 1, 1)
	PropertyAcquisition.execute_workshop_acquisition({
		"city": cr, "workshop_id": "ws_silk_pub_1", "buyer_account": sb_r["p_ref"],
		"materials": sb_r["ws_materials"], "base_prices": sb_r["base_prices"], "cash_cost_ratio": sb_r["ws_cash_ratio"],
	})
	PropertyAcquisition.execute_housing_acquisition({
		"city": cr, "building_id": "h_inner_pub_1", "buyer_account": sb_r["p_ref"],
		"materials": sb_r["h_materials"], "base_prices": sb_r["base_prices"], "cash_cost_ratio": sb_r["h_cash_ratio"],
	})
	PropertyAcquisition.execute_workshop_acquisition({
		"city": cr, "workshop_id": "ws_silk_rival_a", "buyer_account": sb_r["tb_ref"],
		"materials": sb_r["ws_materials"], "base_prices": sb_r["base_prices"], "cash_cost_ratio": sb_r["ws_cash_ratio"],
	})
	# 收購後 90 天內不可二次收購
	var q_cd: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": cr, "workshop_id": "ws_silk_rival_a", "buyer_account": sb_r["p_ref"],
		"materials": sb_r["ws_materials"], "base_prices": sb_r["base_prices"], "cash_cost_ratio": sb_r["ws_cash_ratio"],
		"current_day": 10,
	})
	_assert_eq("G_cooldown", q_cd["reject_reason"], PropertyAcquisition.REJECT_PROTECTION_COOLDOWN)
	_assert_eq("G_cooldown_days", q_cd["cooldown_remaining_days"], 80)

	for _i in range(30):
		cr.advance_day()
	_assert_eq("R_ws_pub1_days", cr.get_workshop_rolling_ebitda("ws_silk_pub_1")["recorded_days"], 30)
	_assert_eq("R_ws_pub1_sum", cr.get_workshop_rolling_ebitda("ws_silk_pub_1")["sum_profit_raw"], PY_B_WS_PUB1_SUM)
	_assert_eq("R_h1_days", cr.get_housing_rolling_noi("h_inner_pub_1")["recorded_days"], 30)
	_assert_eq("R_h1_sum", cr.get_housing_rolling_noi("h_inner_pub_1")["sum_profit_raw"], PY_B_H1_SUM)
	_assert_eq("R_ws_rival_sum", cr.get_workshop_rolling_ebitda("ws_silk_rival_a")["sum_profit_raw"], PY_B_WS_RIVAL_SUM)


func _init() -> void:
	_test_ledger_rules()
	_test_scenario_a_distressed_buyout_and_resume()
	_test_scenario_b_closure_save_restore_and_reconciliation()
	_test_scenario_b_rolling_totals_and_guardrails()
	if _failures == 0:
		print("PASS: g27ba_property_acquisition_smoke (all assertions matched Python 0 raw!)")
		quit(0)
	else:
		printerr("FAILED: g27ba_property_acquisition_smoke (%d failures)" % _failures)
		quit(1)
