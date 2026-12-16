extends RefCounted
## M5 批次一測試套件：city_expansion.gd（D1 每週錯開城市動態擴建、20% 階梯調產與 L4D G1+G2）。
##
## 覆蓋 m5_city_expansion.json 全部 7 大場景：
##  1) phase_injection_16_cities（16 城相位注入 + 原生 64-bit 確定性/均勻度檢驗）
##  2) l4d_g2_land_rent_margin_boundary（G2 扣入方案 A 地租後保守毛利邊界）
##  3) dual_track_step_down（T2 嚴重失血直落 0% / T1 免疫 / TRUE_GLUT 緩降 20% / 缺船保護）
##  4) free_step_up_cooldown_and_ping_pong（三段升檔冷卻：T1 0% 7 天 vs T2 28 天）
##  5) housing_five_gates_three_rings_and_wallet_gate（住宅五關卡＋三圈選址＋20,000 安全線擋建）
##  6) b1_advisor_workshop_expansion_and_wallet_gate（B-1 跨港情報＋暖機＋優先序＋20,000 擋建）
##  7) closed_loop_four_account_35d（真實 data/*.json fuzhou 35 天四帳閉環＋四大硬紅線 0 raw）

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Construction = preload("res://core/economy/construction.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const CityExpansion = preload("res://core/economy/city_expansion.gd")

const ZONE_INNER_SCORE: int = 100
const ZONE_OUTER_SCORE: int = 60
const ZONE_SUBURB_SCORE: int = 40
const TICKS_PER_DAY: int = 24
const DAYS_PER_YEAR: int = 360
const DEFAULT_GOV_ID: String = "ming"
const ZERO_BAL_RAW: int = 0
const INTEL_TAX_NUM: int = 1
const INTEL_TAX_DEN: int = 20
const PHASE_BUCKET_MIN: int = 2
const PHASE_BUCKET_MAX: int = 3
const EXPECTED_16_CITIES: int = 16
const G2_TEST_WORKERS: int = 20
const G2_TEST_QTY_MULT: int = 10
const G2_TEST_TIER: int = 1
const USEC_PER_MSEC_DIVISOR: int = 1000


class ScriptedIntelProvider:
	var _schedule: Dictionary = {}
	var _days_desc: Array = []
	var _current_day: int = 1

	func init_schedule(sched: Dictionary) -> void:
		_schedule = sched
		_days_desc = sched.keys()
		_days_desc.sort()
		_days_desc.reverse()

	func set_day(d: int) -> void:
		_current_day = d

	func get_all_city_intel(_world_ctx: Dictionary, _observer_port_id: String, _current_tick: int) -> Dictionary:
		for dv in _days_desc:
			if int(dv) <= _current_day:
				return (_schedule[dv] as Dictionary).duplicate()
		return {}


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _if_pair(pair: Array) -> PackedInt64Array:
	return IntFrac.make(int(pair[0]), int(pair[1]))


static func _bf_to_text_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _parse_base_prices(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k_v in _sorted_keys(raw):
		out[String(k_v)] = BigFrac.from_text_pair(raw[k_v])
	return out


static func _build_pricing_model(profiles_json: Dictionary, q_scale: int) -> Pricing:
	var profiles: Dictionary = {}
	for gid_v in _sorted_keys(profiles_json):
		var gid: String = String(gid_v)
		var p: Dictionary = profiles_json[gid_v]
		profiles[gid] = Pricing.make_profile({
			Pricing.P_BASE_PRICE: _if_pair(p["base_price"]),
			Pricing.P_FLOOR: _if_pair(p["price_floor"]),
			Pricing.P_CEILING: _if_pair(p["price_ceiling"]),
			Pricing.P_ELASTICITY: _if_pair(p["elasticity"]),
			Pricing.P_BAND0_WIDTH: _if_pair(p["band0_width_days"]),
			Pricing.P_BAND1_WIDTH: _if_pair(p["band1_width_days"]),
			Pricing.P_BAND2_BASE_WIDTH: _if_pair(p["band2_base_width_days"]),
			Pricing.P_SPECIALTY_MULT: _if_pair(p["specialty_band2_multiplier"]),
			Pricing.P_BAND2_HALF_SWING: _if_pair(p["band2_half_swing_ratio"]),
			Pricing.P_BAND1_SWING: _if_pair(p["band1_swing_ratio"]),
		})
	return Pricing.new(profiles, q_scale)


static func _build_intel_provider(sched_raw: Dictionary, price_model: Pricing, fails: Array, label: String) -> ScriptedIntelProvider:
	var sched: Dictionary = {}
	for day_str_v in sched_raw:
		var day_i: int = int(String(day_str_v))
		var day_map_raw: Dictionary = sched_raw[day_str_v]
		var day_map: Dictionary = {}
		for cid_v in _sorted_keys(day_map_raw):
			var cid: String = String(cid_v)
			var spec: Dictionary = day_map_raw[cid_v]
			var dc: Dictionary = {}
			var raw_dc: Dictionary = spec["daily_consumption"]
			for g_v in raw_dc:
				dc[String(g_v)] = BigFrac.from_text_pair(raw_dc[g_v])
			var tdc: Dictionary = {}
			var raw_tdc: Dictionary = spec["true_daily_consumption"]
			for g_v in raw_tdc:
				tdc[String(g_v)] = BigFrac.from_text_pair(raw_tdc[g_v])
			var stocks: Dictionary = {}
			var raw_st: Dictionary = spec["stocks_by_good"]
			for g_v in raw_st:
				stocks[String(g_v)] = int(raw_st[g_v])
			var res: Dictionary = TraderIntel.make_city_market_intel({
				"city_id": String(spec["city_id"]),
				"qty_scale": int(spec["qty_scale"]),
				"money_scale": int(spec["money_scale"]),
				"observed_tick": int(spec["observed_tick"]),
				"trade_tax_rate": BigFrac.from_text_pair(spec["trade_tax_rate"]),
				"price_model": price_model,
				"daily_consumption": dc,
				"true_daily_consumption": tdc,
				"specialty_goods": spec["specialty_goods"],
				"stocks_by_good": stocks,
			})
			if not res.get("ok", false):
				fails.append("%s: make_city_market_intel 失敗 %s" % [label, str(res)])
				return ScriptedIntelProvider.new()
			day_map[cid] = res["intel"]
		sched[day_i] = day_map
	var prov: ScriptedIntelProvider = ScriptedIntelProvider.new()
	prov.init_schedule(sched)
	return prov


static func _serialize_telemetry_for_golden(tel: Dictionary) -> Dictionary:
	var by_city_out: Dictionary = {}
	var by_city_src: Dictionary = tel["by_city"]
	for cid_v in _sorted_keys(by_city_src):
		var cid: String = String(cid_v)
		var cs: Dictionary = by_city_src[cid_v]
		var w_st_tier: Dictionary = {}
		for t_k in (cs["workshop_started_by_tier"] as Dictionary):
			w_st_tier[String.num_int64(int(t_k))] = int(cs["workshop_started_by_tier"][t_k])
		var w_co_tier: Dictionary = {}
		for t_k2 in (cs["workshop_completed_by_tier"] as Dictionary):
			w_co_tier[String.num_int64(int(t_k2))] = int(cs["workshop_completed_by_tier"][t_k2])
		by_city_out[cid] = {
			"city_id": String(cs["city_id"]),
			"review_phase_day": int(cs["review_phase_day"]),
			"housing_started_total": int(cs["housing_started_total"]),
			"housing_completed_total": int(cs["housing_completed_total"]),
			"housing_started_by_ring": (cs["housing_started_by_ring"] as Dictionary).duplicate(),
			"housing_completed_by_ring": (cs["housing_completed_by_ring"] as Dictionary).duplicate(),
			"workshop_started_total": int(cs["workshop_started_total"]),
			"workshop_completed_total": int(cs["workshop_completed_total"]),
			"workshop_started_by_tier": w_st_tier,
			"workshop_completed_by_tier": w_co_tier,
			"workshop_started_by_good": (cs["workshop_started_by_good"] as Dictionary).duplicate(),
			"workshop_mothballed_total": int(cs["workshop_mothballed_total"]),
			"workshop_reopened_total": int(cs["workshop_reopened_total"]),
			"workshop_stopped_zero_total": int(cs["workshop_stopped_zero_total"]),
			"workshop_mothballed_by_good": (cs["workshop_mothballed_by_good"] as Dictionary).duplicate(),
			"workshop_reopened_by_good": (cs["workshop_reopened_by_good"] as Dictionary).duplicate(),
			"ping_pong_events": int(cs["ping_pong_events"]),
			"construction_cash_cost_raw": int(cs["construction_cash_cost_raw"]),
			"housing_wallet_gate_skips": int(cs["housing_wallet_gate_skips"]),
			"workshop_wallet_gate_skips": int(cs["workshop_wallet_gate_skips"]),
		}
	var top_w_st_tier: Dictionary = {}
	for t_k in (tel["workshop_started_by_tier"] as Dictionary):
		top_w_st_tier[String.num_int64(int(t_k))] = int(tel["workshop_started_by_tier"][t_k])
	var top_w_co_tier: Dictionary = {}
	for t_k2 in (tel["workshop_completed_by_tier"] as Dictionary):
		top_w_co_tier[String.num_int64(int(t_k2))] = int(tel["workshop_completed_by_tier"][t_k2])
	return {
		"enabled": bool(tel["enabled"]),
		"decision_interval_days": int(tel["decision_interval_days"]),
		"stagger_seed": int(tel["stagger_seed"]),
		"housing_started_total": int(tel["housing_started_total"]),
		"housing_completed_total": int(tel["housing_completed_total"]),
		"housing_started_by_ring": (tel["housing_started_by_ring"] as Dictionary).duplicate(),
		"housing_completed_by_ring": (tel["housing_completed_by_ring"] as Dictionary).duplicate(),
		"workshop_started_total": int(tel["workshop_started_total"]),
		"workshop_completed_total": int(tel["workshop_completed_total"]),
		"workshop_started_by_tier": top_w_st_tier,
		"workshop_completed_by_tier": top_w_co_tier,
		"workshop_started_by_good": (tel["workshop_started_by_good"] as Dictionary).duplicate(),
		"workshop_mothballed_total": int(tel["workshop_mothballed_total"]),
		"workshop_reopened_total": int(tel["workshop_reopened_total"]),
		"workshop_stopped_zero_total": int(tel["workshop_stopped_zero_total"]),
		"ping_pong_events": int(tel["ping_pong_events"]),
		"construction_cash_cost_raw": int(tel["construction_cash_cost_raw"]),
		"by_city": by_city_out,
	}


static func _serialize_events_for_golden(raw_events: Array) -> Array:
	var out: Array = []
	for ev_v in raw_events:
		var ev: Dictionary = ev_v
		var cr_v: Variant = ev.get("capacity_ratio", null)
		out.append({
			"day_index": int(ev["day_index"]),
			"city_id": String(ev["city_id"]),
			"kind": String(ev["kind"]),
			"target_id": String(ev["target_id"]),
			"good_id": ev["good_id"],
			"tier": ev["tier"],
			"zone_ring": ev["zone_ring"],
			"cash_cost_raw": int(ev["cash_cost_raw"]),
			"is_ping_pong": bool(ev["is_ping_pong"]),
			"capacity_ratio": null if cr_v == null else _bf_to_text_pair(cr_v as Array),
		})
	return out


static func _bucket_raw_dict(b: Accounting.PnLBucket) -> Dictionary:
	return {
		"sales_revenue_raw": b.sales_revenue_raw,
		"repair_income_raw": b.repair_income_raw,
		"shipbuilding_income_raw": b.shipbuilding_income_raw,
		"lighterage_income_raw": b.lighterage_income_raw,
		"rent_income_raw": b.rent_income_raw,
		"city_tax_income_raw": b.city_tax_income_raw,
		"gov_tax_income_raw": b.gov_tax_income_raw,
		"land_rent_income_raw": b.land_rent_income_raw,
		"total_revenue_raw": b.total_revenue_raw(),
		"cogs_raw": b.cogs_raw,
		"gross_profit_raw": b.gross_profit_raw(),
		"trade_tax_raw": b.trade_tax_raw,
		"crew_wages_raw": b.crew_wages_raw,
		"ship_repair_raw": b.ship_repair_raw,
		"lighterage_fee_raw": b.lighterage_fee_raw,
		"workshop_wages_raw": b.workshop_wages_raw,
		"land_rent_raw": b.land_rent_raw,
		"total_opex_raw": b.total_opex_raw(),
		"operating_net_profit_raw": b.operating_net_profit_raw(),
		"capex_ship_purchase_raw": b.capex_ship_purchase_raw,
		"capex_construction_cash_raw": b.capex_construction_cash_raw,
		"capex_construction_materials_raw": b.capex_construction_materials_raw,
		"capex_housing_raw": b.capex_housing_raw,
		"capex_workshop_raw": b.capex_workshop_raw,
		"total_capex_raw": b.total_capex_raw(),
		"non_operating_net_raw": b.non_operating_net_raw,
		"non_operating_expense_raw": b.non_operating_expense_raw,
	}


static func _total_goods_by_good(whs: Array) -> Dictionary:
	var totals: Dictionary = {}
	for wh_v in whs:
		var wh: Warehouse = wh_v
		for gid in wh.list_goods():
			var q: int = wh.quantity_of(gid)
			if q != 0:
				totals[gid] = int(totals.get(gid, 0)) + q
	return totals


static func _goods_conservation_max_diff(
		init_totals: Dictionary,
		end_totals: Dictionary,
		cum_delta: Dictionary) -> int:
	var seen: Dictionary = {}
	for d in [init_totals, end_totals, cum_delta]:
		for k in (d as Dictionary):
			seen[String(k)] = true
	var max_diff: int = 0
	for k_v in _sorted_keys(seen):
		var gid: String = String(k_v)
		var actual_delta: int = int(end_totals.get(gid, 0)) - int(init_totals.get(gid, 0))
		var diff: int = absi(actual_delta - int(cum_delta.get(gid, 0)))
		if diff > max_diff:
			max_diff = diff
	return max_diff


static func _build_sim_from_setup(setup: Dictionary, gov_id: String, fails: Array, label: String) -> Dictionary:
	var cid: String = String(setup["city_id"])
	var sim_cfg_raw: Dictionary = setup["sim_config"]
	var m_scale: int = int(sim_cfg_raw["money_scale"])
	var q_scale: int = int(sim_cfg_raw["qty_scale"])
	var four_acct: bool = bool(setup["four_account"])

	var led: Ledger = Ledger.new(m_scale, false)
	var city_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY], cid]
	var gov_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV], gov_id]
	var lord_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_LORD], cid] if four_acct else city_acct
	var tr_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY], cid] if four_acct else city_acct
	var lord_cash_raw: int = int(setup["lord_cash_raw"])

	led.register_account(Ledger.AccountType.GOV, gov_id, ZERO_BAL_RAW)
	if four_acct:
		led.register_account(Ledger.AccountType.CITY, cid, ZERO_BAL_RAW)
		led.register_account(Ledger.AccountType.CITY_LORD, cid, lord_cash_raw)
		led.register_account(Ledger.AccountType.CITY_TREASURY, cid, ZERO_BAL_RAW)
	else:
		led.register_account(Ledger.AccountType.CITY, cid, lord_cash_raw)

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(q_scale, m_scale)
	var wh_city: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
	var init_stocks: Dictionary = setup["initial_stocks"]
	var init_prices: Dictionary = setup["initial_stock_unit_prices"]
	for gid_v in _sorted_keys(init_stocks):
		var gid: String = String(gid_v)
		var q_raw: int = int(init_stocks[gid_v])
		if q_raw > 0:
			var pr_pair: Array = init_prices[gid]
			var unit_raw: int = FixedPoint.money_from_fraction(
				int(pr_pair[0]), int(pr_pair[1]), m_scale, FixedPoint.MoneyRounding.CITY_PAYS
			)
			wh_city.initialize_cold_start(gid, q_raw, unit_raw)
			if Int128Math.last_error != "":
				fails.append("%s: cold start 失敗 %s" % [label, Int128Math.take_error()])
				return {}

	var pmodel: Pricing = _build_pricing_model(setup["profiles"], q_scale)
	var cfg_r: Dictionary = SingleCitySimulation.make_config(sim_cfg_raw)
	if not bool(cfg_r.get("ok", false)):
		fails.append("%s: SingleCitySimulation.make_config 失敗 %s" % [label, str(cfg_r)])
		return {}

	var q_caps: Array = setup["quota_caps"]
	var quota: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(
		ZONE_INNER_SCORE, ZONE_OUTER_SCORE, ZONE_SUBURB_SCORE,
		int(q_caps[0]), int(q_caps[1]), int(q_caps[2]), int(q_caps[3]), int(q_caps[4])
	)
	if quota == null:
		fails.append("%s: create_housing_zone_quota 失敗" % label)
		return {}

	var hb_list: Array = []
	for hb_v in (setup["housing_buildings"] as Array):
		var hb: Dictionary = (hb_v as Dictionary).duplicate(true)
		hb["owner_account"] = lord_acct
		hb_list.append(hb)

	var ws_list: Array = []
	for ws_v in (setup["workshops"] as Array):
		var ws: Dictionary = (ws_v as Dictionary).duplicate(true)
		ws["owner_account"] = lord_acct
		ws["warehouse_id"] = wh_city
		ws_list.append(ws)

	var sim_r: Dictionary = SingleCitySimulation.create({
		"city_id": cid,
		"config": cfg_r["config"],
		"price_model": pmodel,
		"tracked_goods": setup["tracked_goods"],
		"specialty_goods": setup["specialty_goods"],
		"initial_populations": setup["populations"],
		"initial_satisfactions": setup["satisfactions"],
		"housing_buildings": hb_list,
		"workshops": ws_list,
		"ledger": led,
		"warehouse_registry": wh_reg,
		"city_account": city_acct,
		"gov_account": gov_acct,
		"city_warehouse": wh_city,
		"housing_zone_quota": quota,
		"construction_rules": setup["construction_rules"],
		"municipal_treasury_account": tr_acct,
		"city_lord_account": lord_acct,
	})
	if not bool(sim_r.get("ok", false)):
		fails.append("%s: SingleCitySimulation.create 失敗 %s" % [label, str(sim_r)])
		return {}
	return {
		"sim": sim_r["simulation"],
		"ledger": led,
		"wh_reg": wh_reg,
		"price_model": pmodel,
	}


static func _run_step9_days(
		sim: SingleCitySimulation,
		eng: CityExpansion,
		provider: ScriptedIntelProvider,
		days: int,
		injected_phase: int,
		led: Ledger,
		wh_reg: WarehouseRegistry,
		acct_eng: Variant,
		fails: Array,
		label: String) -> Dictionary:
	var inj_r: Dictionary = eng.set_city_phases({sim.city_id(): injected_phase})
	if not bool(inj_r.get("ok", false)):
		fails.append("%s: set_city_phases 失敗 %s" % [label, str(inj_r)])
		return {}

	var whs: Array = wh_reg.list_warehouses()
	var init_goods: Dictionary = _total_goods_by_good(whs)
	var cum_delta: Dictionary = {}
	var snapshots: Array = []

	for day in range(1, days + 1):
		provider.set_day(day)
		var pre: Dictionary = sim.advance_day_steps_1_to_8()
		if not bool(pre.get("ok", false)):
			fails.append("%s day=%d advance_day_steps_1_to_8 失敗 %s" % [label, day, str(pre)])
			return {}
		var step9_r: Dictionary = eng.on_daily_settlement_step9({
			"cities": {sim.city_id(): sim},
			"current_tick": day * TICKS_PER_DAY,
			"ticks_per_day": TICKS_PER_DAY,
		}, day, {sim.city_id(): pre})
		if not bool(step9_r.get("ok", false)):
			fails.append("%s day=%d step9 失敗 %s" % [label, day, str(step9_r)])
			return {}
		var rep: Dictionary = sim.finalize_day_step_10(pre)
		if not bool(rep.get("ok", false)):
			fails.append("%s day=%d finalize_day_step_10 失敗 %s" % [label, day, str(rep)])
			return {}

		var settlement_rep: Dictionary = rep["settlement"]
		for rec_v in (settlement_rep["inventory_conservation"] as Array):
			var rec: Dictionary = rec_v
			var gid: String = String(rec["good_id"])
			var delta: int = int(rec["new_output"]) - int(rec["resident_used"]) - int(rec["workshop_inputs"]) - int(rec["construction_used"])
			cum_delta[gid] = int(cum_delta.get(gid, 0)) + delta
		var drained: Dictionary = sim.consume_pending_construction_consumed()
		for gid_v in drained:
			var gid_c: String = String(gid_v)
			cum_delta[gid_c] = int(cum_delta.get(gid_c, 0)) - int(drained[gid_v])

		if day == 1 or day == 7 or day == 14 or day == 21 or day == 28 or day == days:
			var ws_ratios: Dictionary = {}
			for ws_v in sim.workshops():
				var ws: SingleCitySimulation.WorkshopState = ws_v
				ws_ratios[ws.workshop_id] = _bf_to_text_pair(ws.effective_capacity_ratio())
			snapshots.append({
				"day": day,
				"total_pop": sim.total_population(),
				"total_beds": sim.total_beds(),
				"housing_count": sim.housing_buildings().size(),
				"workshop_count": sim.workshops().size(),
				"workshops_ratios": ws_ratios,
			})

	var end_goods: Dictionary = _total_goods_by_good(whs)
	var goods_diff: int = _goods_conservation_max_diff(init_goods, end_goods, cum_delta)
	var money_rep: Dictionary = led.verify_conservation()
	var money_diff: int = int(money_rep.get("imbalance_raw", -1)) if not money_rep.is_empty() else -1

	var cur_pops: Dictionary = sim.populations()
	var pops_out: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		pops_out[Settlement.CLASS_VALUES[cls]] = int(cur_pops[cls])

	var ws_out: Array = []
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		ws_out.append({
			"workshop_id": ws.workshop_id,
			"output_good_id": ws.output_good_id,
			"active_workers": ws.active_workers,
			"max_workers": ws.max_workers,
			"effective_max_workers": ws.effective_max_workers(),
			"is_mothballed": ws.is_mothballed,
			"capacity_ratio": _bf_to_text_pair(ws.effective_capacity_ratio()),
		})

	var out: Dictionary = {
		"final_day_snapshots": snapshots,
		"telemetry": _serialize_telemetry_for_golden(eng.telemetry_snapshot()),
		"events": _serialize_events_for_golden(eng.events()),
		"skip_reasons": eng.workshop_expansion_skip_reasons_snapshot(),
		"final_populations": pops_out,
		"final_total_beds": sim.total_beds(),
		"final_workshops": ws_out,
		"balances": {
			"city": led.balance_of(led.find_account(Ledger.AccountType.CITY, sim.city_id())),
			"city_lord": led.balance_of(led.find_account(Ledger.AccountType.CITY_LORD, sim.city_id())),
			"city_treasury": led.balance_of(led.find_account(Ledger.AccountType.CITY_TREASURY, sim.city_id())),
			"gov": led.balance_of(led.find_account(Ledger.AccountType.GOV, String(sim.gov_account()[1]))),
			"mars_pool": led.balance_of(Ledger.MARS_POOL_INDEX),
		},
		"money_conservation_diff_raw": money_diff,
		"goods_conservation_max_diff_raw": goods_diff,
	}

	if acct_eng != null:
		var a_eng: Accounting = acct_eng as Accounting
		var acc_ctx: Dictionary = sim.to_accounting_ctx([], [])
		var cash_rep: Dictionary = a_eng.verify_cash_reconciliation(acc_ctx)
		var lord_rep: Dictionary = a_eng.verify_city_lord_division_reconciliation(acc_ctx)
		var lord_acct_ref: Array = sim.city_lord_account()
		out["city_lord_workshop_pnl"] = _bucket_raw_dict(a_eng.city_lord_workshop_bucket_of(lord_acct_ref))
		out["city_lord_housing_pnl"] = _bucket_raw_dict(a_eng.city_lord_housing_bucket_of(lord_acct_ref))
		out["reconcile"] = {
			"accounting_cash_reconcile_max_diff_raw": int(cash_rep["max_abs_diff_raw"]),
			"city_lord_division_reconcile_max_diff_raw": int(lord_rep["max_abs_diff_raw"]),
		}
	return out


static func _run_phase_injection(sec: Dictionary, fails: Array) -> Dictionary:
	var cfg_r: Dictionary = CityExpansion.make_config(sec["ce_config"])
	if not bool(cfg_r.get("ok", false)):
		fails.append("phase_injection: make_config 失敗 %s" % str(cfg_r))
		return {}
	var seed_val: int = int(sec["stagger_seed"])
	var city_ids: Array = sec["city_ids"]

	var eng_inj_r: Dictionary = CityExpansion.create({
		"config": cfg_r["config"],
		"base_prices": {},
		"recipes_by_output": {},
		"good_tiers": {},
		"stagger_seed": seed_val,
	})
	if not bool(eng_inj_r.get("ok", false)):
		fails.append("phase_injection: create 失敗")
		return {}
	var eng_inj: CityExpansion = eng_inj_r["engine"]
	var set_r: Dictionary = eng_inj.set_city_phases(sec["injected_phases"])
	if not bool(set_r.get("ok", false)):
		fails.append("phase_injection: set_city_phases 失敗")
		return {}

	var eng_n1: CityExpansion = CityExpansion.create({
		"config": cfg_r["config"],
		"base_prices": {},
		"recipes_by_output": {},
		"good_tiers": {},
		"stagger_seed": seed_val,
	})["engine"]
	var eng_n2: CityExpansion = CityExpansion.create({
		"config": cfg_r["config"],
		"base_prices": {},
		"recipes_by_output": {},
		"good_tiers": {},
		"stagger_seed": seed_val,
	})["engine"]
	var p1: Dictionary = eng_n1.initialize_phases(city_ids)
	var p2: Dictionary = eng_n2.initialize_phases(city_ids)
	if p1.size() != EXPECTED_16_CITIES or p1 != p2:
		fails.append("phase_injection: 原生 initialize_phases 確定性失敗")
		return {}
	var buckets: Array = [0, 0, 0, 0, 0, 0, 0]
	for cid_v in p1:
		var ph: int = int(p1[cid_v])
		if ph < 0 or ph >= buckets.size():
			fails.append("phase_injection: 原生相位越界 %s=%d" % [String(cid_v), ph])
			return {}
		buckets[ph] = int(buckets[ph]) + 1
	for b_cnt in buckets:
		if int(b_cnt) < PHASE_BUCKET_MIN or int(b_cnt) > PHASE_BUCKET_MAX:
			fails.append("phase_injection: 原生 16 城分佈不均勻 %s" % str(buckets))
			return {}

	return {
		"ce_config": sec["ce_config"],
		"city_ids": sec["city_ids"],
		"stagger_seed": seed_val,
		"injected_phases": eng_inj.city_phases(),
	}


static func _run_g2_boundary(sec: Dictionary, fails: Array) -> Dictionary:
	var built: Dictionary = _build_sim_from_setup(sec["city_setup"], DEFAULT_GOV_ID, fails, "l4d_g2")
	if built.is_empty():
		return {}
	var sim: SingleCitySimulation = built["sim"]
	var q_scale: int = int(sim.config()["qty_scale"])
	var base_prices: Dictionary = _parse_base_prices(sec["base_prices"])
	var tiers: Dictionary = {}
	for gid_v in base_prices:
		tiers[String(gid_v)] = G2_TEST_TIER

	var eng_off: CityExpansion = CityExpansion.create({
		"config": sec["ce_config_off"],
		"base_prices": base_prices,
		"recipes_by_output": {},
		"good_tiers": tiers,
		"stagger_seed": 42,
	})["engine"]
	var eng_on: CityExpansion = CityExpansion.create({
		"config": sec["ce_config_on"],
		"base_prices": base_prices,
		"recipes_by_output": {},
		"good_tiers": tiers,
		"stagger_seed": 42,
	})["engine"]

	var marginal_px: Array = BigFrac.from_text_pair(sec["marginal_price"])
	var profitable_px: Array = BigFrac.from_text_pair(sec["profitable_price"])
	var out_q_raw: int = G2_TEST_QTY_MULT * q_scale
	return {
		"ce_config_off": sec["ce_config_off"],
		"ce_config_on": sec["ce_config_on"],
		"city_setup": sec["city_setup"],
		"base_prices": sec["base_prices"],
		"marginal_price": sec["marginal_price"],
		"profitable_price": sec["profitable_price"],
		"expected": {
			"off_marginal": eng_off._passes_conservative_margin(
				sim, Settlement.ResidentClass.POOR, G2_TEST_WORKERS, out_q_raw, [], marginal_px, G2_TEST_TIER),
			"on_marginal": eng_on._passes_conservative_margin(
				sim, Settlement.ResidentClass.POOR, G2_TEST_WORKERS, out_q_raw, [], marginal_px, G2_TEST_TIER),
			"on_profitable": eng_on._passes_conservative_margin(
				sim, Settlement.ResidentClass.POOR, G2_TEST_WORKERS, out_q_raw, [], profitable_px, G2_TEST_TIER),
		},
	}


static func _run_setup_scenario(label: String, sec: Dictionary, fails: Array) -> Dictionary:
	var built: Dictionary = _build_sim_from_setup(sec["city_setup"], DEFAULT_GOV_ID, fails, label)
	if built.is_empty():
		return {}
	var sim: SingleCitySimulation = built["sim"]
	var led: Ledger = built["ledger"]
	var wh_reg: WarehouseRegistry = built["wh_reg"]
	var pmodel: Pricing = built["price_model"]
	var f_before_prov: int = fails.size()
	var prov: ScriptedIntelProvider = _build_intel_provider(sec["intel_schedule"], pmodel, fails, label)
	if fails.size() > f_before_prov:
		return {}

	var tiers_norm: Dictionary = {}
	for k_v in (sec["good_tiers"] as Dictionary):
		tiers_norm[String(k_v)] = int(sec["good_tiers"][k_v])

	var eng_r: Dictionary = CityExpansion.create({
		"config": sec["ce_config"],
		"base_prices": _parse_base_prices(sec["base_prices"]),
		"recipes_by_output": sec["recipes_by_output"],
		"good_tiers": tiers_norm,
		"stagger_seed": int((sec["ce_config"] as Dictionary).get("stagger_seed", 42)),
		"intel_provider": prov,
	})
	if not bool(eng_r.get("ok", false)):
		fails.append("%s: CityExpansion.create 失敗 %s" % [label, str(eng_r)])
		return {}
	var eng: CityExpansion = eng_r["engine"]
	var expected: Dictionary = _run_step9_days(
		sim, eng, prov, int(sec["days"]), int(sec["injected_phase"]), led, wh_reg, null, fails, label
	)
	if expected.is_empty():
		return {}
	return {
		"ce_config": sec["ce_config"],
		"city_setup": sec["city_setup"],
		"base_prices": sec["base_prices"],
		"good_tiers": sec["good_tiers"],
		"recipes_by_output": sec["recipes_by_output"],
		"intel_schedule": sec["intel_schedule"],
		"days": int(sec["days"]),
		"injected_phase": int(sec["injected_phase"]),
		"expected": expected,
	}


static func _run_closed_loop_35d(sec: Dictionary, fails: Array) -> Dictionary:
	var cid: String = String(sec["city_id"])
	var gov_id: String = String(sec["gov_id"])
	var sim_cfg_raw: Dictionary = sec["sim_config"]
	var m_scale: int = int(sim_cfg_raw["money_scale"])
	var q_scale: int = int(sim_cfg_raw["qty_scale"])

	var led: Ledger = Ledger.new(m_scale, false)
	var city_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY], cid]
	var lord_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_LORD], cid]
	var tr_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY], cid]
	var gov_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV], gov_id]
	led.register_account(Ledger.AccountType.CITY, cid, ZERO_BAL_RAW)
	led.register_account(Ledger.AccountType.CITY_LORD, cid, int(sec["lord_cash_raw"]))
	led.register_account(Ledger.AccountType.CITY_TREASURY, cid, ZERO_BAL_RAW)
	led.register_account(Ledger.AccountType.GOV, gov_id, ZERO_BAL_RAW)

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(q_scale, m_scale)
	var wh_city: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
	var init_stocks: Dictionary = sec["initial_stocks"]
	var init_prices_raw: Dictionary = sec["initial_stock_unit_prices_raw"]
	for gid_v in _sorted_keys(init_stocks):
		var gid: String = String(gid_v)
		var q_raw: int = int(init_stocks[gid_v])
		if q_raw > 0:
			wh_city.initialize_cold_start(gid, q_raw, int(init_prices_raw[gid]))
			if Int128Math.last_error != "":
				fails.append("closed_loop_35d: cold start 失敗 %s" % Int128Math.take_error())
				return {}

	var pmodel: Pricing = _build_pricing_model(sec["profiles"], q_scale)
	var cfg_r: Dictionary = SingleCitySimulation.make_config(sim_cfg_raw)
	if not bool(cfg_r.get("ok", false)):
		fails.append("closed_loop_35d: make_config 失敗")
		return {}

	var q_caps: Array = sec["quota_caps"]
	var quota: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(
		ZONE_INNER_SCORE, ZONE_OUTER_SCORE, ZONE_SUBURB_SCORE,
		int(q_caps[0]), int(q_caps[1]), int(q_caps[2]), int(q_caps[3]), int(q_caps[4])
	)
	var hb_list: Array = []
	for hb_v in (sec["housing_buildings"] as Array):
		var hb: Dictionary = (hb_v as Dictionary).duplicate(true)
		hb["owner_account"] = lord_acct
		hb_list.append(hb)
	var ws_list: Array = []
	for ws_v in (sec["workshops"] as Array):
		var ws: Dictionary = (ws_v as Dictionary).duplicate(true)
		ws["owner_account"] = lord_acct
		ws["warehouse_id"] = wh_city
		ws_list.append(ws)

	var sim_r: Dictionary = SingleCitySimulation.create({
		"city_id": cid,
		"config": cfg_r["config"],
		"price_model": pmodel,
		"tracked_goods": sec["tracked_goods"],
		"specialty_goods": sec["specialty_goods"],
		"initial_populations": sec["populations"],
		"initial_satisfactions": sec["satisfactions"],
		"housing_buildings": hb_list,
		"workshops": ws_list,
		"ledger": led,
		"warehouse_registry": wh_reg,
		"city_account": city_acct,
		"gov_account": gov_acct,
		"city_warehouse": wh_city,
		"housing_zone_quota": quota,
		"construction_rules": sec["construction_rules"],
		"municipal_treasury_account": tr_acct,
		"city_lord_account": lord_acct,
	})
	if not bool(sim_r.get("ok", false)):
		fails.append("closed_loop_35d: SingleCitySimulation.create 失敗 %s" % str(sim_r))
		return {}
	var sim: SingleCitySimulation = sim_r["simulation"]

	var acct_r: Dictionary = Accounting.create(m_scale, q_scale, 0, 0, {}, DAYS_PER_YEAR)
	if not bool(acct_r.get("ok", false)):
		fails.append("closed_loop_35d: Accounting.create 失敗")
		return {}
	var acct_eng: Accounting = acct_r["engine"]
	sim.set_accounting_engine(acct_eng, true)
	acct_eng.capture_initial_baselines(sim.to_accounting_ctx([], []))

	var f_before_prov: int = fails.size()
	var prov: ScriptedIntelProvider = _build_intel_provider(sec["intel_schedule"], pmodel, fails, "closed_loop_35d")
	if fails.size() > f_before_prov:
		return {}
	var tiers_norm: Dictionary = {}
	for k_v in (sec["good_tiers"] as Dictionary):
		tiers_norm[String(k_v)] = int(sec["good_tiers"][k_v])
	var eng: CityExpansion = CityExpansion.create({
		"config": sec["ce_config"],
		"base_prices": _parse_base_prices(sec["base_prices"]),
		"recipes_by_output": sec["recipes_by_output"],
		"good_tiers": tiers_norm,
		"stagger_seed": 42,
		"intel_provider": prov,
	})["engine"]

	var expected: Dictionary = _run_step9_days(
		sim, eng, prov, int(sec["days"]), int(sec["injected_phase"]), led, wh_reg, acct_eng, fails, "closed_loop_35d"
	)
	if expected.is_empty():
		return {}
	return {
		"ce_config": sec["ce_config"],
		"city_id": cid,
		"gov_id": gov_id,
		"tracked_goods": sec["tracked_goods"],
		"specialty_goods": sec["specialty_goods"],
		"profiles": sec["profiles"],
		"sim_config": sec["sim_config"],
		"construction_rules": sec["construction_rules"],
		"quota_caps": sec["quota_caps"],
		"populations": sec["populations"],
		"satisfactions": sec["satisfactions"],
		"housing_buildings": sec["housing_buildings"],
		"workshops": sec["workshops"],
		"initial_stocks": sec["initial_stocks"],
		"initial_stock_unit_prices_raw": sec["initial_stock_unit_prices_raw"],
		"base_prices": sec["base_prices"],
		"good_tiers": sec["good_tiers"],
		"recipes_by_output": sec["recipes_by_output"],
		"lord_cash_raw": int(sec["lord_cash_raw"]),
		"intel_schedule": sec["intel_schedule"],
		"days": int(sec["days"]),
		"injected_phase": int(sec["injected_phase"]),
		"expected": expected,
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	var out: Dictionary = {
		"schema_version": int(g["schema_version"]),
		"source_tag": String(g["source_tag"]),
		"phase_injection_16_cities": _run_phase_injection(g["phase_injection_16_cities"], fails),
		"l4d_g2_land_rent_margin_boundary": _run_g2_boundary(g["l4d_g2_land_rent_margin_boundary"], fails),
		"dual_track_step_down": _run_setup_scenario("dual_track_step_down", g["dual_track_step_down"], fails),
		"free_step_up_cooldown_and_ping_pong": _run_setup_scenario("free_step_up", g["free_step_up_cooldown_and_ping_pong"], fails),
		"housing_five_gates_three_rings_and_wallet_gate": _run_setup_scenario("housing_five_gates", g["housing_five_gates_three_rings_and_wallet_gate"], fails),
		"b1_advisor_workshop_expansion_and_wallet_gate": _run_setup_scenario("b1_advisor", g["b1_advisor_workshop_expansion_and_wallet_gate"], fails),
		"closed_loop_four_account_35d": _run_closed_loop_35d(g["closed_loop_four_account_35d"], fails),
	}
	var elapsed_usec: int = maxi(0, Time.get_ticks_usec() - t0)
	var elapsed_ms_whole: int = Int128Math.mul_div_floor(elapsed_usec, 1, USEC_PER_MSEC_DIVISOR)
	print("[M5] city_expansion 7 大場景完成（整數耗時 %d ms, %d usec）" % [elapsed_ms_whole, elapsed_usec])
	return out
