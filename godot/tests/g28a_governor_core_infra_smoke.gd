extends SceneTree
## G28A 商首轄港底層基建與 Python 0 raw 黃金對拍測試：
## 1. Ledger GOVERNOR_DIVIDEND 白名單（索引 16，EXT 順延至 17/18）與 Accounting 0 raw 對帳＋存讀檔相容。
## 2. Shipbuilding 商首排程插隊（絕不踢下 BUILDING 訂單）＋現金工料費 85 折＋開工前精確退單＋存讀檔預設 false。
## 3. Market set_trade_tax_rate（0%～20% 護欄）＋0% 免稅防原地刷商引積分硬鎖＋存讀檔。
## 4. SingleCitySimulation 差別地租（商首自繳 0.50x 宅＋坊、外商工坊 3.00x、外商民宅與公產 1.00x）
##    連跑 30 天，逐項核對與 Python tests/test_g28a_governor_core_infra.py 100% 0 raw 完全吻合＋三大會計對帳 0 raw。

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
const Market = preload("res://core/economy/market.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const PropertyAcquisition = preload("res://core/economy/property_acquisition.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")

const MONEY_SCALE: int = 100
const QTY_SCALE: int = 100
const HULL_SCALE: int = 100
const CITY_ID: String = "suzhou"

# Python tests/test_g28a_governor_core_infra.py 黃金常數（0 raw 嚴格吻合）
const PY_MKT_RIVAL_BUY_TAX: int = 100
const PY_MKT_RIVAL_SELL_TAX: int = 100
const PY_MKT_RIVAL_CONTRIB: int = 200

const PY_RENT_BASE_TREAS: int = 10135000
const PY_RENT_GOV_TREAS: int = 10142500
const PY_RENT_GOV_PLAYER: int = 49992500
const PY_RENT_GOV_RIVAL: int = 49895000
const PY_RENT_GOV_LORD: int = 10892500
const PY_RENT_BASE_RIVAL_EBITDA: int = 22500
const PY_RENT_GOV_RIVAL_EBITDA: int = -7500
const PY_RENT_GOV_GOV_EBITDA: int = 30000
const PY_RENT_GOV_H_GOV: int = 30000
const PY_RENT_GOV_H_RIVAL: int = -30000
const PY_RENT_GOV_H_PUB: int = 870000
const PY_MA_BASE_FINAL: int = 351000
const PY_MA_GOV_FINAL: int = 12188


class PolityStub:
	var _enabled: bool = true
	var _governor: Variant = null
	var contributions: Array = []

	func enabled() -> bool:
		return _enabled

	func set_governor(acct: Variant) -> void:
		_governor = acct

	func tax_multiplier(_city_id: String, acct_ref: Variant) -> Array:
		if _governor != null and acct_ref is Array:
			var a: Array = acct_ref
			var g: Array = _governor
			if a.size() == 2 and g.size() == 2 and String(a[0]) == String(g[0]) and String(a[1]) == String(g[1]):
				return BigFrac.zero()
		return BigFrac.one()

	func land_rent_multiplier(_city_id: String, _acct_ref: Variant) -> Array:
		return BigFrac.one()

	func record_contribution(cid: String, acct_ref: Array, amount_raw: int, source: String) -> void:
		contributions.append([cid, acct_ref.duplicate(), amount_raw, source])

	func can_commission_warship(_port_id: String, _acct_ref: Array) -> Dictionary:
		return {"ok": true, "reason": ""}

	func total_by_account_and_source(acct_ref: Array, source: String) -> int:
		var tot: int = 0
		for row in contributions:
			var r_acct: Array = row[1]
			if String(r_acct[0]) == String(acct_ref[0]) and String(r_acct[1]) == String(acct_ref[1]) and String(row[3]) == source:
				tot += int(row[2])
		return tot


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


func _build_sandbox(polity_stub: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var led: Ledger = Ledger.new(MONEY_SCALE, false)
	var city_idx: int = led.register_account(Ledger.AccountType.CITY, CITY_ID, 10000000)
	var lord_idx: int = led.register_account(Ledger.AccountType.CITY_LORD, CITY_ID, 10000000)
	var tr_idx: int = led.register_account(Ledger.AccountType.CITY_TREASURY, CITY_ID, 10000000)
	var gov_idx: int = led.register_account(Ledger.AccountType.GOV, "ming", 10000000)
	var dock_idx: int = led.register_account(Ledger.AccountType.DOCKYARD, CITY_ID, 10000000)
	var p_idx: int = led.register_account(Ledger.AccountType.PLAYER, "player", 50000000)
	var r_idx: int = led.register_account(Ledger.AccountType.TRADER, "rival_a", 50000000)

	var city_ref: Array = ["city", CITY_ID]
	var lord_ref: Array = ["city_lord", CITY_ID]
	var tr_ref: Array = ["city_treasury", CITY_ID]
	var gov_ref: Array = ["gov", "ming"]
	var dock_ref: Array = ["dockyard", CITY_ID]
	var p_ref: Array = ["player", "player"]
	var r_ref: Array = ["trader", "rival_a"]

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(QTY_SCALE, MONEY_SCALE)
	var city_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, CITY_ID, CITY_ID)
	city_wh.deposit_with_total_cost("raw_ore", 2000 * QTY_SCALE, 200000)
	city_wh.deposit_with_total_cost("timber", 500 * QTY_SCALE, 100000)
	city_wh.deposit_with_total_cost("silk", 200 * QTY_SCALE, 200000)

	var p_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.PLAYER, CITY_ID, "player")
	p_wh.deposit_with_total_cost("raw_ore", 500 * QTY_SCALE, 50000)

	var r_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.TRADER, CITY_ID, "rival_a")
	r_wh.deposit_with_total_cost("raw_ore", 500 * QTY_SCALE, 50000)

	var ws_pub_r: Dictionary = Simulation.make_workshop_state({
		"workshop_id": "ws_pub",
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
	var ws_gov_r: Dictionary = Simulation.make_workshop_state({
		"workshop_id": "ws_gov",
		"owner_account": p_ref,
		"warehouse_id": ["player", CITY_ID, "player"],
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
	var ws_rival_r: Dictionary = Simulation.make_workshop_state({
		"workshop_id": "ws_rival",
		"owner_account": r_ref,
		"warehouse_id": ["trader", CITY_ID, "rival_a"],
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
	_assert_true("ws_pub_ok", bool(ws_pub_r.get("ok", false)))
	_assert_true("ws_gov_ok", bool(ws_gov_r.get("ok", false)))
	_assert_true("ws_rival_ok", bool(ws_rival_r.get("ok", false)))

	var hb_pub_r: Dictionary = Simulation.make_housing_building_spec({
		"building_id": "h_pub",
		"owner_account": lord_ref,
		"beds": 100,
		"location_score": 100,
		"zone_ring": "inner_core",
		"completed_day": 0,
	}, led)
	var hb_gov_r: Dictionary = Simulation.make_housing_building_spec({
		"building_id": "h_gov",
		"owner_account": p_ref,
		"beds": 100,
		"location_score": 90,
		"zone_ring": "inner_core",
		"completed_day": 0,
	}, led)
	var hb_rival_r: Dictionary = Simulation.make_housing_building_spec({
		"building_id": "h_rival",
		"owner_account": r_ref,
		"beds": 100,
		"location_score": 80,
		"zone_ring": "inner_core",
		"completed_day": 0,
	}, led)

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
		"trade_tax_rate": "0.02",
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
		"city_trade_tax_share": "1.00",
		"land_rent_enabled": true,
		"housing_zone_scores": {"inner_core": 100, "city_outer": 60, "suburb": 30},
		"housing_standard_beds": 100,
		"housing_land_rent_by_zone": {
			"inner_core": "10.00",
			"city_outer": "5.00",
			"suburb": "2.50",
		},
		"workshop_land_rent_by_tier": {
			1: "5.00",
			2: "30.00",
			3: "45.00",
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
			Settlement.ResidentClass.POOR: 30,
		},
		"initial_satisfactions": null,
		"housing_buildings": [hb_pub_r["building"], hb_gov_r["building"], hb_rival_r["building"]],
		"workshops": [ws_pub_r["workshop"], ws_gov_r["workshop"], ws_rival_r["workshop"]],
		"ledger": led,
		"warehouse_registry": wh_reg,
		"city_account": city_ref,
		"gov_account": gov_ref,
		"city_warehouse": city_wh,
		"city_lord_account": lord_ref,
		"municipal_treasury_account": tr_ref,
		"governor_account": null,
	})
	_assert_true("sim_ok", bool(sim_r.get("ok", false)))
	var city: Simulation = sim_r["simulation"]
	if polity_stub != null:
		city.set_polity_governance(polity_stub)

	var fl_reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(QTY_SCALE, MONEY_SCALE)
	var ctx: Dictionary = {
		"ledger": led,
		"cities": {CITY_ID: {"city_account": city_ref, "buy_order_book": city.buy_order_book(), "city_warehouse": city_wh}},
		"warehouse_registry": wh_reg,
		"fleet_registry": fl_reg,
		"polity_governance": polity_stub,
		"active_round_index": 0,
		"current_tick": 0,
	}
	var acct: Accounting = Accounting.new(MONEY_SCALE, QTY_SCALE)
	acct.capture_initial_baselines(ctx)
	city.set_accounting_engine(acct, false)
	return {
		"city": city,
		"ledger": led,
		"acct": acct,
		"ctx": ctx,
		"wh_reg": wh_reg,
		"city_wh": city_wh,
		"p_wh": p_wh,
		"r_wh": r_wh,
		"city_idx": city_idx,
		"lord_idx": lord_idx,
		"tr_idx": tr_idx,
		"gov_idx": gov_idx,
		"dock_idx": dock_idx,
		"p_idx": p_idx,
		"r_idx": r_idx,
		"city_ref": city_ref,
		"lord_ref": lord_ref,
		"tr_ref": tr_ref,
		"gov_ref": gov_ref,
		"dock_ref": dock_ref,
		"p_ref": p_ref,
		"r_ref": r_ref,
	}


func _test_governor_dividend_and_accounting() -> void:
	var sb: Dictionary = _build_sandbox()
	var led: Ledger = sb["ledger"]
	var acct: Accounting = sb["acct"]
	var ctx: Dictionary = sb["ctx"]

	_assert_eq("cat_idx_gov_div", int(Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND), 16)
	_assert_eq("cat_ext_donation", Ledger.EXT_CATEGORY_MUNICIPAL_DONATION, 17)
	_assert_eq("cat_ext_tribute", Ledger.EXT_CATEGORY_REGIME_TRIBUTE, 18)
	_assert_eq("cat_name_gov_div", Ledger.category_name(Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND), "governor_dividend")
	_assert_eq("cat_name_donation", Ledger.category_name(Ledger.EXT_CATEGORY_MUNICIPAL_DONATION), "municipal_donation")
	_assert_eq("cat_name_tribute", Ledger.category_name(Ledger.EXT_CATEGORY_REGIME_TRIBUTE), "regime_tribute")

	_assert_true("div_tr_to_p", led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND, sb["tr_idx"], sb["p_idx"], 125050, Ledger.ExpenseNature.PASSIVE, "div_p")) > 0)
	acct.consume_event({"kind": Accounting.EVENT_GOVERNOR_DIVIDEND, "treasury_account": sb["tr_ref"], "governor_account": sb["p_ref"], "amount_raw": 125050})
	_assert_true("div_city_to_r", led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND, sb["city_idx"], sb["r_idx"], 30000, Ledger.ExpenseNature.ACTIVE, "div_r")) > 0)
	acct.record_governor_dividend(sb["city_ref"], sb["r_ref"], 30000)
	_assert_true("div_cons", led.assert_conservation())

	# 非法流向拒絕
	var bad_pairs: Array = [
		[sb["p_idx"], sb["r_idx"]],
		[sb["lord_idx"], sb["p_idx"]],
		[sb["gov_idx"], sb["p_idx"]],
		[sb["tr_idx"], sb["lord_idx"]],
		[sb["tr_idx"], sb["tr_idx"]],
	]
	for pair in bad_pairs:
		Int128Math.clear_error()
		var bad_tid: int = led.transfer(0, Ledger.make_spec(Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND, int(pair[0]), int(pair[1]), 1000, Ledger.ExpenseNature.PASSIVE))
		_assert_eq("div_bad_flow", bad_tid, -1)

	var p_b: Accounting.PnLBucket = acct.account_bucket_of(sb["p_ref"])
	var t_b: Accounting.PnLBucket = acct.account_bucket_of(sb["tr_ref"])
	_assert_eq("p_div_raw", p_b.governor_dividend_income_raw, 125050)
	_assert_eq("p_non_op_raw", p_b.non_operating_net_raw, 125050)
	_assert_eq("p_op_net_zero", p_b.operating_net_profit_raw(), 0)
	_assert_eq("p_rev_zero", p_b.total_revenue_raw(), 0)
	_assert_eq("t_non_op_exp", t_b.non_operating_expense_raw, 125050)
	_assert_eq("t_op_net_zero", t_b.operating_net_profit_raw(), 0)

	# 零值預設省略／非零或 include_extended 輸出 + 舊存檔缺省 0 相容
	var zero_b: Accounting.PnLBucket = Accounting.PnLBucket.new()
	_assert_true("dict_omit_zero", not zero_b.to_exact_dict(MONEY_SCALE, false).has("governor_dividend_income_raw"))
	_assert_eq("dict_ext_zero", zero_b.to_exact_dict(MONEY_SCALE, true)["governor_dividend_income_raw"], 0)
	_assert_eq("dict_nonzero", p_b.to_exact_dict(MONEY_SCALE, false)["governor_dividend_income_raw"], 125050)
	var saved_b: Dictionary = p_b.export_save_state()
	var restored_b: Accounting.PnLBucket = Accounting.PnLBucket.restore_save_state(saved_b)
	_assert_eq("bucket_rt_div", restored_b.governor_dividend_income_raw, 125050)
	saved_b.erase("governor_dividend_income_raw")
	var legacy_b: Accounting.PnLBucket = Accounting.PnLBucket.restore_save_state(saved_b)
	_assert_eq("bucket_legacy_div", legacy_b.governor_dividend_income_raw, 0)

	_assert_eq("div_cash_recon", int(acct.verify_cash_reconciliation(ctx)["max_abs_diff_raw"]), 0)
	_assert_eq("div_fleet_recon", int(acct.verify_fleet_to_owner_reconciliation(ctx)["max_abs_diff_raw"]), 0)
	_assert_eq("div_lord_recon", int(acct.verify_city_lord_division_reconciliation(ctx)["max_abs_diff_raw"]), 0)


func _test_shipyard_priority_discount_and_cancel() -> void:
	var sb: Dictionary = _build_sandbox()
	var led: Ledger = sb["ledger"]
	var acct: Accounting = sb["acct"]
	var ctx: Dictionary = sb["ctx"]

	var cfg_r: Dictionary = Shipbuilding.make_config({
		"enabled": true,
		"enforce_warship_origin_region": false,
		"enforce_trade_ship_origin_region": false,
		"unactivated_material_cost_multiplier": "1.00",
		"city_safety_reserve_days": "0",
		"buy_order_price_multiplier": "1.10",
		"buy_order_market_premium_multiplier": "1.05",
		"buy_order_escalation_grace_days": 3,
		"buy_order_escalation_step_days": 3,
		"buy_order_escalation_step_increment": "0.10",
		"buy_order_max_price_multiplier": "2.00",
		"buy_order_priority_rank": 1,
		"max_concurrent_orders_per_trader": 5,
		"max_concurrent_orders_per_fleet": 5,
		"order_seek_redirect_days": 30,
		"pickup_overdue_redirect_days": 30,
		"long_gather_warning_days": 30,
		"default_shallow_shipyard_tier": Shipbuilding.TIER_SMALL,
		"default_deep_shipyard_tier": Shipbuilding.TIER_SMALL,
		"shipyard_tiers": {
			Shipbuilding.TIER_SMALL: {"max_active_orders": 5, "slipways": 1},
			Shipbuilding.TIER_MEDIUM: {"max_active_orders": 6, "slipways": 2},
			Shipbuilding.TIER_LARGE: {"max_active_orders": 8, "slipways": 3},
		},
	})
	_assert_true("sb_cfg_ok", bool(cfg_r.get("ok", false)))
	var fac_r: Dictionary = Shipbuilding.make_facility({
		"port_id": CITY_ID,
		"tier": Shipbuilding.TIER_SMALL,
		"shipyard_regions": ["ming"],
		"owner_account": sb["dock_ref"],
		"city_treasury_account": sb["tr_ref"],
		"gov_account": sb["gov_ref"],
		"price_multiplier": "1.00",
		"speed_multiplier": "1.00",
		"city_share": "0",
		"gov_share": "0",
		"mars_share": "0",
		"dockyard_share": "1.00",
	})
	_assert_true("sb_fac_ok", bool(fac_r.get("ok", false)))
	var st_r: Dictionary = Fleet.make_ship_type({
		"ship_type_id": "sloop_test",
		"speed_cells_per_tick": "1.00",
		"cargo_capacity": "100.00",
		"crew_wage_per_day": "1.00",
		"base_price": "1000.00",
		"ship_role": Fleet.ROLE_TRADE,
		"buildable": true,
		"draft_class": Fleet.DRAFT_SHALLOW,
		"build_days": 2,
	})
	_assert_true("sb_st_ok", bool(st_r.get("ok", false)))
	var sbm: Shipbuilding = Shipbuilding.create(
		cfg_r["config"],
		{CITY_ID: fac_r["facility"]},
		{"sloop_test": st_r["ship_type"]},
		{"sloop_test": {"timber": "10.00"}},
		["raw_ore", "silk", "timber"],
		{"raw_ore": "1.00", "silk": "10.00", "timber": "2.00"},
		MONEY_SCALE,
		QTY_SCALE,
		HULL_SCALE
	)
	_assert_true("sbm_ok", sbm != null)

	var q_neg: Dictionary = sbm.quote_order(CITY_ID, "sloop_test", HarborLighterage.DEPTH_DEEP, true, "-0.10")
	_assert_true("sb_neg_mult_reject", q_neg.is_empty())

	var q_norm: Dictionary = sbm.quote_order(CITY_ID, "sloop_test", HarborLighterage.DEPTH_DEEP)
	var q_gov: Dictionary = sbm.quote_order(CITY_ID, "sloop_test", HarborLighterage.DEPTH_DEEP, true, "0.85")
	_assert_eq("sb_norm_price", int(q_norm["prepaid_price_raw"]), 100000)
	_assert_eq("sb_gov_price", int(q_gov["prepaid_price_raw"]), 85000)
	_assert_eq("sb_mats_same", q_gov["physical_materials"], q_norm["physical_materials"])

	var ord_a_r: Dictionary = sbm.place_order(ctx, CITY_ID, sb["r_ref"], "sloop_test")
	var ord_b_r: Dictionary = sbm.place_order(ctx, CITY_ID, sb["r_ref"], "sloop_test")
	var ord_c_r: Dictionary = sbm.place_order(ctx, CITY_ID, sb["p_ref"], "sloop_test", null, null, false, null, true, "0.85")
	_assert_true("ord_a_ok", bool(ord_a_r.get("ok", false)))
	_assert_true("ord_b_ok", bool(ord_b_r.get("ok", false)))
	_assert_true("ord_c_ok", bool(ord_c_r.get("ok", false)))
	var ord_a: Dictionary = ord_a_r["order"]
	var ord_b: Dictionary = ord_b_r["order"]
	var ord_c: Dictionary = ord_c_r["order"]
	_assert_eq("ord_c_prio", bool(ord_c["is_governor_priority"]), true)
	_assert_eq("ord_c_price", int(ord_c["prepaid_price_raw"]), 85000)
	acct.record_shipbuilding_prepayment(sb["r_ref"], null, sb["dock_ref"], 100000)
	acct.record_shipbuilding_prepayment(sb["r_ref"], null, sb["dock_ref"], 100000)
	acct.record_shipbuilding_prepayment(sb["p_ref"], null, sb["dock_ref"], 85000)

	var evs: Array = []
	_assert_true("enter_a", sbm._enter_building(ord_a, ctx, 0, evs))
	sbm._complete_material_gathering(ord_b, 0)
	sbm._complete_material_gathering(ord_c, 0)
	_assert_eq("a_building", String(ord_a["status"]), Shipbuilding.STATUS_BUILDING)
	_assert_eq("b_waiting", String(ord_b["status"]), Shipbuilding.STATUS_WAITING_SLIPWAY)
	_assert_eq("c_waiting", String(ord_c["status"]), Shipbuilding.STATUS_WAITING_SLIPWAY)
	_assert_true("b_before_c", int(ord_b["ready_for_slipway_seq"]) < int(ord_c["ready_for_slipway_seq"]))

	sbm._promote_waiting_slipways(CITY_ID, ctx, 0, evs)
	_assert_eq("a_not_kicked", String(ord_a["status"]), Shipbuilding.STATUS_BUILDING)
	_assert_eq("c_still_waiting", String(ord_c["status"]), Shipbuilding.STATUS_WAITING_SLIPWAY)

	sbm._finish_building_order(ord_a, ctx, 2, evs)
	sbm._promote_waiting_slipways(CITY_ID, ctx, 2, evs)
	_assert_eq("a_ready", String(ord_a["status"]), Shipbuilding.STATUS_READY_FOR_PICKUP)
	_assert_eq("c_jumped_building", String(ord_c["status"]), Shipbuilding.STATUS_BUILDING)
	_assert_eq("b_still_waiting", String(ord_b["status"]), Shipbuilding.STATUS_WAITING_SLIPWAY)

	# 退單精確退還 85 折實付現金 85000 raw
	var p_before: int = led.balance_of(sb["p_idx"])
	var ord_d_r: Dictionary = sbm.place_order(ctx, CITY_ID, sb["p_ref"], "sloop_test", null, null, false, null, true, "0.85")
	_assert_true("ord_d_ok", bool(ord_d_r.get("ok", false)))
	var ord_d: Dictionary = ord_d_r["order"]
	acct.record_shipbuilding_prepayment(sb["p_ref"], null, sb["dock_ref"], 85000)
	_assert_eq("p_charged_85", led.balance_of(sb["p_idx"]), p_before - 85000)
	var cancel_r: Dictionary = sbm.cancel_player_order(ctx, String(ord_d["order_id"]), sb["p_ref"], 2)
	_assert_true("cancel_ok", bool(cancel_r.get("ok", false)))
	for ce in cancel_r.get("accounting_events", []):
		acct.consume_event(ce)
	var c_rec: Dictionary = cancel_r["receipt"]
	_assert_eq("refund_exact_85", int(c_rec["refund_amount_raw"]), 85000)
	_assert_eq("sunk_zero", int(c_rec["sunk_loss_amount_raw"]), 0)
	_assert_eq("p_restored", led.balance_of(sb["p_idx"]), p_before)
	_assert_eq("sb_cash_recon", int(acct.verify_cash_reconciliation(ctx)["max_abs_diff_raw"]), 0)

	# 舊存檔缺省 is_governor_priority -> false
	var sbm_saved: Dictionary = sbm.export_save_state()
	(sbm_saved["orders"][ord_b["order_id"]] as Dictionary).erase("is_governor_priority")
	_assert_true("sbm_restore_ok", bool(sbm.restore_save_state(sbm_saved).get("ok", false)))
	_assert_eq("sbm_legacy_prio_false", bool(sbm.get_order(String(ord_b["order_id"]))["is_governor_priority"]), false)


func _test_market_tariff_and_zero_tax_anti_wash_trading() -> void:
	var polity := PolityStub.new()
	var sb: Dictionary = _build_sandbox(polity)
	var city: Simulation = sb["city"]
	var mkt: Market = city.market()
	var acct: Accounting = sb["acct"]
	var ctx: Dictionary = sb["ctx"]
	polity.set_governor(sb["p_ref"])

	_assert_true("tax_neg_reject", not bool(mkt.set_trade_tax_rate(_if_dec("-0.01")).get("ok", false)))
	_assert_true("tax_over_20_reject", not bool(mkt.set_trade_tax_rate(_if_dec("0.21")).get("ok", false)))
	_assert_true("tax_set_4pct", bool(mkt.set_trade_tax_rate(_if_dec("0.04")).get("ok", false)))
	_assert_true("tax_eff_p_zero", IntFrac.sign(mkt.effective_trade_tax_rate(sb["p_idx"])) == 0)
	_assert_true("tax_eff_r_4pct", IntFrac.eq(mkt.effective_trade_tax_rate(sb["r_idx"]), _if_dec("0.04")))

	var r_pb: Dictionary = mkt.buy_from_city(0, sb["p_idx"], "raw_ore", 50 * QTY_SCALE, sb["p_wh"])
	var r_ps: Dictionary = mkt.sell_to_city(0, sb["p_idx"], "raw_ore", 50 * QTY_SCALE, sb["p_wh"])
	for ev in r_pb["accounting_events"]:
		acct.consume_event(ev)
	for ev in r_ps["accounting_events"]:
		acct.consume_event(ev)
	_assert_eq("p_buy_tax_zero", int(r_pb["quote"]["tax_amount_raw"]), 0)
	_assert_eq("p_sell_tax_zero", int(r_ps["quote"]["tax_amount_raw"]), 0)
	_assert_eq("p_contrib_zero", polity.total_by_account_and_source(sb["p_ref"], "market_trade"), 0)

	var r_rb: Dictionary = mkt.buy_from_city(0, sb["r_idx"], "raw_ore", 50 * QTY_SCALE, sb["r_wh"])
	var r_rs: Dictionary = mkt.sell_to_city(0, sb["r_idx"], "raw_ore", 50 * QTY_SCALE, sb["r_wh"])
	for ev in r_rb["accounting_events"]:
		acct.consume_event(ev)
	for ev in r_rs["accounting_events"]:
		acct.consume_event(ev)
	_assert_eq("r_buy_tax", int(r_rb["quote"]["tax_amount_raw"]), PY_MKT_RIVAL_BUY_TAX)
	_assert_eq("r_sell_tax", int(r_rs["quote"]["tax_amount_raw"]), PY_MKT_RIVAL_SELL_TAX)
	_assert_eq("r_contrib", polity.total_by_account_and_source(sb["r_ref"], "market_trade"), PY_MKT_RIVAL_CONTRIB)
	_assert_eq("mkt_cash_recon", int(acct.verify_cash_reconciliation(ctx)["max_abs_diff_raw"]), 0)


func _test_differential_land_rent_30_days_and_save_restore() -> void:
	var pol_base := PolityStub.new()
	var base_sb: Dictionary = _build_sandbox(pol_base)
	var base_city: Simulation = base_sb["city"]
	for _i in range(30):
		var sr_b: Dictionary = base_city.advance_day()
		_assert_true("base_day_ok", bool(sr_b.get("ok", false)))

	var pol_gov := PolityStub.new()
	var gov_sb: Dictionary = _build_sandbox(pol_gov)
	var gov_city: Simulation = gov_sb["city"]
	_assert_true("neg_rent_reject", not bool(gov_city.set_governor_land_rent_policy(gov_sb["p_ref"], "-0.50", "1.00").get("ok", false)))
	_assert_true("set_rent_policy_ok", bool(gov_city.set_governor_land_rent_policy(gov_sb["p_ref"], "0.50", "3.00").get("ok", false)))
	for _i in range(30):
		var sr_g: Dictionary = gov_city.advance_day()
		_assert_true("gov_day_ok", bool(sr_g.get("ok", false)))
		(gov_sb["acct"] as Accounting).record_city_daily_settlement(
			CITY_ID, gov_sb["city_ref"], sr_g["settlement"], sr_g["locked_prices"]
		)

	_assert_eq("base_treas", (base_sb["ledger"] as Ledger).balance_of(base_sb["tr_idx"]), PY_RENT_BASE_TREAS)
	_assert_eq("gov_treas", (gov_sb["ledger"] as Ledger).balance_of(gov_sb["tr_idx"]), PY_RENT_GOV_TREAS)
	_assert_eq("gov_player", (gov_sb["ledger"] as Ledger).balance_of(gov_sb["p_idx"]), PY_RENT_GOV_PLAYER)
	_assert_eq("gov_rival", (gov_sb["ledger"] as Ledger).balance_of(gov_sb["r_idx"]), PY_RENT_GOV_RIVAL)
	_assert_eq("gov_lord", (gov_sb["ledger"] as Ledger).balance_of(gov_sb["lord_idx"]), PY_RENT_GOV_LORD)

	_assert_eq("base_rival_ebitda", int(base_city.get_workshop_rolling_ebitda("ws_rival")["sum_profit_raw"]), PY_RENT_BASE_RIVAL_EBITDA)
	_assert_eq("gov_rival_ebitda", int(gov_city.get_workshop_rolling_ebitda("ws_rival")["sum_profit_raw"]), PY_RENT_GOV_RIVAL_EBITDA)
	_assert_eq("gov_gov_ebitda", int(gov_city.get_workshop_rolling_ebitda("ws_gov")["sum_profit_raw"]), PY_RENT_GOV_GOV_EBITDA)
	_assert_eq("gov_h_gov", int(gov_city.get_housing_rolling_noi("h_gov")["sum_profit_raw"]), PY_RENT_GOV_H_GOV)
	_assert_eq("gov_h_rival", int(gov_city.get_housing_rolling_noi("h_rival")["sum_profit_raw"]), PY_RENT_GOV_H_RIVAL)
	_assert_eq("gov_h_pub", int(gov_city.get_housing_rolling_noi("h_pub")["sum_profit_raw"]), PY_RENT_GOV_H_PUB)

	_assert_eq("contrib_rival_lr", pol_gov.total_by_account_and_source(gov_sb["r_ref"], "land_rent"), 30 * 2500)
	_assert_eq("contrib_gov_lr", pol_gov.total_by_account_and_source(gov_sb["p_ref"], "land_rent"), 30 * 750)

	var ws_mats: Dictionary = {"timber": 10 * QTY_SCALE}
	var base_px: Dictionary = {"raw_ore": "1.00", "silk": "10.00", "timber": "2.00"}
	var q_base: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": base_city, "workshop_id": "ws_rival", "buyer_account": base_sb["p_ref"],
		"materials": ws_mats, "base_prices": base_px, "cash_cost_ratio": "0.50", "current_day": 30,
	})
	var q_gov: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": gov_city, "workshop_id": "ws_rival", "buyer_account": gov_sb["p_ref"],
		"materials": ws_mats, "base_prices": base_px, "cash_cost_ratio": "0.50", "current_day": 30,
	})
	_assert_eq("ma_base_basis", String(q_base["valuation_basis"]), PropertyAcquisition.VALUATION_BASIS_EARNINGS_MULTIPLE)
	_assert_eq("ma_gov_basis", String(q_gov["valuation_basis"]), PropertyAcquisition.VALUATION_BASIS_NAV_FLOOR)
	_assert_eq("ma_base_final", int(q_base["final_price_raw"]), PY_MA_BASE_FINAL)
	_assert_eq("ma_gov_final", int(q_gov["final_price_raw"]), PY_MA_GOV_FINAL)

	_assert_true("gov_cons", (gov_sb["ledger"] as Ledger).assert_conservation())
	_assert_eq("gov_cash_recon", int((gov_sb["acct"] as Accounting).verify_cash_reconciliation(gov_sb["ctx"])["max_abs_diff_raw"]), 0)
	_assert_eq("gov_fleet_recon", int((gov_sb["acct"] as Accounting).verify_fleet_to_owner_reconciliation(gov_sb["ctx"])["max_abs_diff_raw"]), 0)
	_assert_eq("gov_lord_recon", int((gov_sb["acct"] as Accounting).verify_city_lord_division_reconciliation(gov_sb["ctx"])["max_abs_diff_raw"]), 0)

	# 存讀檔往返＋舊存檔缺省 1/1 相容
	var saved_city: Dictionary = gov_city.export_save_state()
	_assert_true("city_rt_ok", bool(gov_city.restore_save_state(saved_city).get("ok", false)))
	_assert_eq("city_rt_self_mult", BigFrac.cmp(gov_city.governor_self_land_rent_mult(), BigFrac.make_ints(1, 2)), 0)
	_assert_eq("city_rt_ws_mult", BigFrac.cmp(gov_city.non_governor_workshop_land_rent_mult(), BigFrac.from_int(3)), 0)
	saved_city.erase("governor_self_land_rent_mult")
	saved_city.erase("non_governor_workshop_land_rent_mult")
	_assert_true("city_legacy_ok", bool(gov_city.restore_save_state(saved_city).get("ok", false)))
	_assert_eq("city_legacy_self_mult", BigFrac.cmp(gov_city.governor_self_land_rent_mult(), BigFrac.one()), 0)
	_assert_eq("city_legacy_ws_mult", BigFrac.cmp(gov_city.non_governor_workshop_land_rent_mult(), BigFrac.one()), 0)


func _init() -> void:
	_test_governor_dividend_and_accounting()
	_test_shipyard_priority_discount_and_cancel()
	_test_market_tariff_and_zero_tax_anti_wash_trading()
	_test_differential_land_rent_30_days_and_save_restore()
	if _failures == 0:
		print("PASS: g28a_governor_core_infra_smoke (all assertions matched Python 0 raw!)")
		quit(0)
	else:
		printerr("FAILED: g28a_governor_core_infra_smoke (%d failures)" % _failures)
		quit(1)
