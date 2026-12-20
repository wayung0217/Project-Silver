extends RefCounted
## M4C 批次二測試套件：SingleCitySimulation 單城每日閉環（simulation.gd）。
##
## 覆蓋：
## 1) 真實 data/*.json fuzhou 四帳開啟 60 天完整閉環（住宅三圈、工坊建廠、減產封存/重啟、
##    Step 8->10 異動標記護欄、急單交貨、貿易稅 100% 進公庫、城主雙分部與四大硬紅線 0 誤差）；
## 2) 四帳關閉（舊制無拆分）10 天相容對照；
## 3) governor_account / municipal_treasury_account / city_lord_account 非法帳戶型別拒絕防呆。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Construction = preload("res://core/economy/construction.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")

const USEC_PER_MSEC_HUNDREDTHS: int = 1000
const TICKS_PER_DAY: int = 24
const LEGACY_SIM_DAYS: int = 10
const LEGACY_HOUSING_START_DAY: int = 2
const LEGACY_HOUSING_BEDS: int = 40
const LEGACY_HOUSING_BUILD_DAYS: int = 5
const LEGACY_HOUSING_CASH_RAW: int = 100000
const LEGACY_HOUSING_TIMBER_RAW: int = 8000
const LEGACY_HOUSING_BRICKS_RAW: int = 6000
const LEGACY_MARKET_BUY_DAY: int = 4
const LEGACY_MARKET_BUY_TEA_RAW: int = 2000
const TWO_STAGE_DAY_NO_CHANGE: int = 30
const TWO_STAGE_DAY_CHANGED: int = 35
const FOUR_ACCT_MILESTONE_DAYS: Array = [1, 10, 20, 25, 30, 35, 45, 60]
const MONEY_COMMA_GROUP: int = 3
const FLAG_ONLY_SIMULATION: String = "--only=simulation"
const SECONDARY_PORT_ID: String = "quanzhou"
const ZERO_BAL_RAW: int = 0
const DEFAULT_CITY_TEST_BAL_RAW: int = 1000000


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _if_pair(pair: Array) -> PackedInt64Array:
	return IntFrac.make(int(pair[0]), int(pair[1]))


static func _if_to_text_pair(f: PackedInt64Array) -> Array:
	return [String.num_int64(f[0]), String.num_int64(f[1])]


static func _bf_to_text_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _acct_idx(led: Ledger, ref: Array) -> int:
	return led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(ref[0])), String(ref[1]))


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


static func _parse_base_prices(bp_json: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for gid_v in _sorted_keys(bp_json):
		var gid: String = String(gid_v)
		out[gid] = BigFrac.from_text_pair(bp_json[gid_v])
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


static func _total_goods_by_good(whs: Array, fls: Array) -> Dictionary:
	var totals: Dictionary = {}
	for wh_v in whs:
		var wh: Warehouse = wh_v
		for gid in wh.list_goods():
			var q: int = wh.quantity_of(gid)
			if q != 0:
				totals[gid] = int(totals.get(gid, 0)) + q
	for fl_v in fls:
		var fl: Fleet.FleetInstance = fl_v
		for gid in fl.cargo_hold.list_active_goods():
			var q2: int = fl.cargo_hold.quantity_of(gid)
			if q2 != 0:
				totals[gid] = int(totals.get(gid, 0)) + q2
	return totals


static func _goods_conservation_max_diff(
		init_totals: Dictionary,
		end_totals: Dictionary,
		cum_p: Dictionary,
		cum_r: Dictionary,
		cum_w: Dictionary,
		cum_c: Dictionary) -> int:
	var seen: Dictionary = {}
	for d in [init_totals, end_totals, cum_p, cum_r, cum_w, cum_c]:
		for k in (d as Dictionary):
			seen[String(k)] = true
	var max_diff: int = 0
	for k_v in _sorted_keys(seen):
		var gid: String = String(k_v)
		var expected_end: int = int(init_totals.get(gid, 0)) + int(cum_p.get(gid, 0)) - int(cum_r.get(gid, 0)) - int(cum_w.get(gid, 0)) - int(cum_c.get(gid, 0))
		var diff: int = absi(expected_end - int(end_totals.get(gid, 0)))
		if diff > max_diff:
			max_diff = diff
	return max_diff


static func _accumulate_settlement_goods(
		settlement: Dictionary,
		cum_p: Dictionary,
		cum_r: Dictionary,
		cum_w: Dictionary,
		cum_c: Dictionary) -> void:
	for inv_v in (settlement["inventory_conservation"] as Array):
		var inv: Dictionary = inv_v
		var gid: String = String(inv["good_id"])
		var no_q: int = int(inv["new_output"])
		var ru_q: int = int(inv["resident_used"])
		var wi_q: int = int(inv["workshop_inputs"])
		var cu_q: int = int(inv["construction_used"])
		if no_q > 0:
			cum_p[gid] = int(cum_p.get(gid, 0)) + no_q
		if ru_q > 0:
			cum_r[gid] = int(cum_r.get(gid, 0)) + ru_q
		if wi_q > 0:
			cum_w[gid] = int(cum_w.get(gid, 0)) + wi_q
		if cu_q > 0:
			cum_c[gid] = int(cum_c.get(gid, 0)) + cu_q


static func _drain_pending_constr(sim: SingleCitySimulation, cum_c: Dictionary) -> void:
	var drained: Dictionary = sim.consume_pending_construction_consumed()
	for gid_v in drained:
		var q_raw: int = int(drained[gid_v])
		if q_raw > 0:
			var gid: String = String(gid_v)
			cum_c[gid] = int(cum_c.get(gid, 0)) + q_raw


static func _make_ship_type_for_fleet(raw_st: Dictionary) -> Dictionary:
	var p: Dictionary = raw_st.duplicate(true)
	for fk in [
		"speed_cells_per_tick",
		"cargo_capacity",
		"crew_wage_per_day",
		"sailor_wage_per_day",
		"max_hull",
		"base_wear_rate_per_sailing_day",
		"rough_sea_wear_factor",
		"base_price",
		"reference_price",
		"deterrence_rating",
		"boarding_mult",
		"repair_cost_multiplier",
	]:
		p[fk] = _if_pair(raw_st[fk])
	return Fleet.make_ship_type(p)


static func _fmt_comma_money(raw: int, m_scale: int) -> String:
	var base: String = Accounting.format_money_raw(raw, m_scale)
	var neg: bool = base.begins_with("-")
	var body: String = base.substr(1) if neg else base
	var dot: int = body.find(".")
	var whole: String = body.substr(0, dot) if dot >= 0 else body
	var frac: String = body.substr(dot) if dot >= 0 else ""
	var out_whole: String = ""
	var n: int = whole.length()
	for i in range(n):
		if i > 0 and (n - i) % MONEY_COMMA_GROUP == 0:
			out_whole += ","
		out_whole += whole[i]
	return ("-" if neg else "") + out_whole + frac


static func _print_side_by_side_summary(
		city_id: String,
		m_scale: int,
		py_fin: Dictionary,
		gd_fin: Dictionary) -> void:
	var py_pop: Dictionary = py_fin["populations"]
	var gd_pop: Dictionary = gd_fin["populations"]
	var py_bal: Dictionary = py_fin["final_balances"]
	var gd_bal: Dictionary = gd_fin["final_balances"]
	var py_lw: Dictionary = py_fin["city_lord_workshop_division"]
	var gd_lw: Dictionary = gd_fin["city_lord_workshop_division"]
	var py_lh: Dictionary = py_fin["city_lord_housing_division"]
	var gd_lh: Dictionary = gd_fin["city_lord_housing_division"]
	var py_lc: Dictionary = py_fin["city_lord_combined"]
	var gd_lc: Dictionary = gd_fin["city_lord_combined"]
	var py_tr: Dictionary = py_fin["city_treasury_bucket"]
	var gd_tr: Dictionary = gd_fin["city_treasury_bucket"]

	print("### Python vs Godot 單城 60 天並排財務與人口對帳表（%s）" % city_id)
	print("")
	print("#### 1. 人口與床位")
	print("| 項目 | Python 期末數 | Godot 期末數 | 差額 |")
	print("|---|---:|---:|---:|")
	for row in [
		["貧民 (poor)", int(py_pop["poor"]), int(gd_pop["poor"])],
		["中產 (middle)", int(py_pop["middle"]), int(gd_pop["middle"])],
		["精英 (elite)", int(py_pop["elite"]), int(gd_pop["elite"])],
		["富人 (rich)", int(py_pop["rich"]), int(gd_pop["rich"])],
		["總人口", int(py_fin["total_population"]), int(gd_fin["total_population"])],
		["總床位", int(py_fin["total_beds"]), int(gd_fin["total_beds"])],
		["空床數", int(py_fin["empty_beds"]), int(gd_fin["empty_beds"])],
	]:
		print("| %s | %d | %d | %d |" % [row[0], int(row[1]), int(row[2]), int(row[2]) - int(row[1])])

	print("")
	print("#### 2. 錢包期末餘額（元，0.01 精度）")
	print("| 錢包帳戶 | Python 期末餘額（元） | Godot 期末餘額（元） | 差額 (raw) |")
	print("|---|---:|---:|---:|")
	for acct_row in [
		["CITY (city:%s)" % city_id, "city"],
		["CITY_LORD (city_lord:%s)" % city_id, "city_lord"],
		["CITY_TREASURY (city_treasury:%s)" % city_id, "city_treasury"],
		["GOV (gov:gov_ming)", "gov"],
		["PLAYER (player:p_main)", "player"],
		["TRADER (trader:t_ext)", "trader"],
		["MARS_POOL", "mars_pool"],
	]:
		var k: String = String(acct_row[1])
		var pv: int = int(py_bal[k])
		var gv: int = int(gd_bal[k])
		print("| %s | %s | %s | %d |" % [acct_row[0], _fmt_comma_money(pv, m_scale), _fmt_comma_money(gv, m_scale), gv - pv])

	print("")
	print("#### 3. CITY_LORD 雙分部損益明細（元）")
	print("| 科目 | 工坊實業 (Py / Gd / 差raw) | 住宅收租 (Py / Gd / 差raw) | 城主合併總帳 (Py / Gd / 差raw) |")
	print("|---|---:|---:|---:|")
	for subj in [
		["銷貨／房租營收", "sales_revenue_raw", "rent_income_raw", "total_revenue_raw"],
		["買料 COGS", "cogs_raw", "cogs_raw", "cogs_raw"],
		["毛利", "gross_profit_raw", "gross_profit_raw", "gross_profit_raw"],
		["工資支出", "workshop_wages_raw", "workshop_wages_raw", "workshop_wages_raw"],
		["方案 A 定額地租", "land_rent_raw", "land_rent_raw", "land_rent_raw"],
		["營業純利 / 淨收益 NOI", "operating_net_profit_raw", "operating_net_profit_raw", "operating_net_profit_raw"],
		["資本支出 CapEx", "capex_workshop_raw", "capex_housing_raw", "total_capex_raw"],
	]:
		var kw: String = String(subj[1])
		var kh: String = String(subj[2])
		var kc: String = String(subj[3])
		var pw: int = int(py_lw[kw])
		var gw: int = int(gd_lw[kw])
		var ph: int = int(py_lh[kh])
		var gh: int = int(gd_lh[kh])
		var pc: int = int(py_lc[kc])
		var gc: int = int(gd_lc[kc])
		print("| %s | %s / %s / %d | %s / %s / %d | %s / %s / %d |" % [
			subj[0],
			_fmt_comma_money(pw, m_scale), _fmt_comma_money(gw, m_scale), gw - pw,
			_fmt_comma_money(ph, m_scale), _fmt_comma_money(gh, m_scale), gh - ph,
			_fmt_comma_money(pc, m_scale), _fmt_comma_money(gc, m_scale), gc - pc,
		])

	print("")
	print("#### 4. CITY_TREASURY 公庫累積明細（元）")
	print("| 公庫項目 | Python 累積（元） | Godot 累積（元） | 差額 (raw) |")
	print("|---|---:|---:|---:|")
	for tr_row in [
		["方案 A 定額地租總收入", int(py_tr["land_rent_income_raw"]), int(gd_tr["land_rent_income_raw"])],
		["貿易稅總收入 (100% 進公庫)", int(py_tr["city_tax_income_raw"]), int(gd_tr["city_tax_income_raw"])],
		["期末公帑合計", int(py_bal["city_treasury"]), int(gd_bal["city_treasury"])],
	]:
		print("| %s | %s | %s | %d |" % [
			tr_row[0],
			_fmt_comma_money(int(tr_row[1]), m_scale),
			_fmt_comma_money(int(tr_row[2]), m_scale),
			int(tr_row[2]) - int(tr_row[1]),
		])

	print("")
	print("#### 5. 硬紅線總檢（raw）")
	print("| 檢核項目 | Python 最大誤差 (raw) | Godot 最大誤差 (raw) |")
	print("|---|---:|---:|")
	for hr_row in [
		["會計現金調節誤差", int(py_fin["expected_cash_max_diff_raw"]), int(gd_fin["expected_cash_max_diff_raw"])],
		["第 20 條城主雙分部對總帳誤差", int(py_fin["expected_lord_div_max_diff_raw"]), int(gd_fin["expected_lord_div_max_diff_raw"])],
		["金錢守恆誤差", int(py_fin["expected_money_conservation_diff_raw"]), int(gd_fin["expected_money_conservation_diff_raw"])],
		["60 天累計貨物守恆誤差", int(py_fin["expected_goods_conservation_max_diff_raw"]), int(gd_fin["expected_goods_conservation_max_diff_raw"])],
	]:
		print("| %s | %d | %d |" % [hr_row[0], int(hr_row[1]), int(hr_row[2])])


static func _run_four_account_60d(sec: Dictionary, fails: Array, show_table: bool) -> Dictionary:
	Int128Math.clear_error()
	var cid: String = String(sec["city_id"])
	var m_scale: int = int(sec["money_scale"])
	var q_scale: int = int(sec["qty_scale"])

	var accts: Dictionary = sec["accounts"]
	var city_acct: Array = accts["city"]
	var lord_acct: Array = accts["city_lord"]
	var treasury_acct: Array = accts["city_treasury"]
	var gov_acct: Array = accts["gov"]
	var gov_lord_acct: Array = accts["governor"]
	var player_acct: Array = accts["player"]
	var trader_acct: Array = accts["trader"]

	var led: Ledger = Ledger.new(m_scale, false)
	for row_v in (sec["initial_balances"] as Array):
		var row: Array = row_v
		var ref: Array = row[0]
		var reg_idx: int = led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(ref[0])), String(ref[1]), int(row[1]))
		if reg_idx < 0:
			fails.append("simulation 60d: 註冊帳戶失敗 %s" % str(ref))
			return {}

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(q_scale, m_scale)
	var wh_city: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
	for row_v in (sec["initial_city_warehouse"] as Array):
		var r: Array = row_v
		wh_city.deposit_with_total_cost(String(r[0]), int(r[1]), int(r[2]), int(r[3]))
		if Int128Math.last_error != "":
			fails.append("simulation 60d: city warehouse 初始化失敗 %s" % Int128Math.take_error())
			return {}

	var wh_player: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.PLAYER, cid, String(player_acct[1]))
	for row_v in (sec["initial_player_warehouse"] as Array):
		var r2: Array = row_v
		wh_player.deposit_with_total_cost(String(r2[0]), int(r2[1]), int(r2[2]), int(r2[3]))
		if Int128Math.last_error != "":
			fails.append("simulation 60d: player warehouse 初始化失敗 %s" % Int128Math.take_error())
			return {}

	var chart_res: Dictionary = SeaChart.create([[cid, SeaChart.NODE_PORT], [SECONDARY_PORT_ID, SeaChart.NODE_PORT]], [])
	if not bool(chart_res.get("ok", false)):
		fails.append("simulation 60d: SeaChart.create 失敗")
		return {}
	var chart: SeaChart = chart_res["chart"]

	var st_res: Dictionary = _make_ship_type_for_fleet(sec["external_ship_type"])
	if not bool(st_res.get("ok", false)):
		fails.append("simulation 60d: make_ship_type 失敗 %s" % str(st_res))
		return {}
	var ship_spec: Dictionary = st_res["ship_type"]

	var ext_fl_info: Dictionary = sec["external_fleet"]
	var ship_cnt: int = int(ext_fl_info["ship_count"])
	var fleet_reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(q_scale, m_scale)
	var ships: Array = []
	for s_i in range(ship_cnt):
		var sh_r: Dictionary = Fleet.make_ship("s_ext_%d" % s_i, ship_spec)
		if not bool(sh_r.get("ok", false)):
			fails.append("simulation 60d: make_ship 失敗")
			return {}
		ships.append(sh_r["ship"])

	var trader_idx: int = _acct_idx(led, trader_acct)
	var fl_r: Dictionary = fleet_reg.create_fleet(
		String(ext_fl_info["fleet_id"]),
		trader_idx,
		trader_acct,
		cid,
		ships,
		chart
	)
	if not bool(fl_r.get("ok", false)):
		fails.append("simulation 60d: create_fleet 失敗 %s" % str(fl_r))
		return {}
	var fl_ext: Fleet.FleetInstance = fl_r["fleet"]
	for c_row_v in (ext_fl_info["initial_cargo"] as Array):
		var c_row: Array = c_row_v
		var dep_slot: PackedInt64Array = fl_ext.cargo_hold.deposit_with_total_cost(
			String(c_row[0]), int(c_row[1]), int(c_row[2]), 0, null, int(c_row[3]))
		if dep_slot.is_empty():
			fails.append("simulation 60d: external_fleet deposit 失敗")
			return {}

	var pmodel: Pricing = _build_pricing_model(sec["price_profiles"], q_scale)
	var base_prices: Dictionary = _parse_base_prices(sec["base_prices"])
	var cfg_r: Dictionary = SingleCitySimulation.make_config(sec["config"])
	if not bool(cfg_r.get("ok", false)):
		fails.append("simulation 60d: make_config 失敗 %s" % str(cfg_r))
		return {}
	var cfg: Dictionary = cfg_r["config"]

	var hzq_src: Dictionary = sec["housing_zone_quota"]
	var quota: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(
		int(hzq_src["inner_core_score"]),
		int(hzq_src["city_outer_score"]),
		int(hzq_src["suburb_score"]),
		int(hzq_src["inner_core_bed_capacity"]),
		int(hzq_src["city_outer_bed_capacity"]),
		int(hzq_src["initial_inner_used_beds"]),
		int(hzq_src["initial_outer_used_beds"]),
		int(hzq_src["initial_suburb_used_beds"])
	)
	if quota == null:
		fails.append("simulation 60d: create_housing_zone_quota 失敗")
		return {}

	var sim_r: Dictionary = SingleCitySimulation.create({
		"city_id": cid,
		"config": cfg,
		"price_model": pmodel,
		"tracked_goods": sec["tracked_goods"],
		"specialty_goods": sec["specialty_goods"],
		"initial_populations": sec["initial_populations"],
		"initial_satisfactions": sec["initial_satisfactions"],
		"housing_buildings": sec["initial_housing_buildings"],
		"workshops": sec["initial_workshops"],
		"ledger": led,
		"warehouse_registry": wh_reg,
		"city_account": city_acct,
		"gov_account": gov_acct,
		"city_warehouse": wh_city,
		"housing_zone_quota": quota,
		"construction_rules": sec["construction_rules"],
		"governor_account": gov_lord_acct,
		"municipal_treasury_account": treasury_acct,
		"city_lord_account": lord_acct,
	})
	if not bool(sim_r.get("ok", false)):
		fails.append("simulation 60d: SingleCitySimulation.create 失敗 %s" % str(sim_r))
		return {}
	var sim: SingleCitySimulation = sim_r["simulation"]

	var capex_map: Dictionary = {}
	var raw_capex_map: Dictionary = sec["workshop_standard_capex_by_tier_raw"]
	for tk_v in raw_capex_map:
		capex_map[int(tk_v)] = int(raw_capex_map[tk_v])
	var eng_r: Dictionary = Accounting.create(
		m_scale,
		q_scale,
		int(sec["housing_standard_capex_raw"]),
		int(sec["housing_standard_beds"]),
		capex_map,
		int(sec["days_per_year"])
	)
	if not bool(eng_r.get("ok", false)):
		fails.append("simulation 60d: Accounting.create 失敗")
		return {}
	var eng: Accounting = eng_r["engine"]
	sim.set_accounting_engine(eng, true)

	var all_whs: Array = [wh_city, wh_player]
	var all_fls: Array = [fl_ext]
	eng.capture_initial_baselines(sim.to_accounting_ctx(all_fls, []))
	var initial_global_goods: Dictionary = _total_goods_by_good(all_whs, all_fls)

	var cum_produced: Dictionary = {}
	var cum_res_used: Dictionary = {}
	var cum_ws_in: Dictionary = {}
	var cum_constr_used: Dictionary = {}

	var milestones: Array = []
	var day30_recomputed: Variant = null
	var day35_recomputed: Variant = null
	var one_frac: PackedInt64Array = IntFrac.one()

	for d_script_v in (sec["daily_scripts"] as Array):
		var d_script: Dictionary = d_script_v
		var day: int = int(d_script["day"])

		for op_v in (d_script["pre_ops"] as Array):
			var op: Dictionary = op_v
			var op_name: String = String(op["op"])
			if op_name == "market_sell":
				var sell_r: Dictionary = Fleet.fleet_sell_to_market(
					fl_ext, sim.market(), day, String(op["good_id"]), int(op["qty_raw"]))
				if sell_r.is_empty():
					fails.append("simulation 60d day=%d market_sell 失敗 %s" % [day, Int128Math.take_error()])
					return {}
				var ce_s: Dictionary = eng.consume_events(sell_r.get("accounting_events", []))
				if not bool(ce_s.get("ok", false)):
					fails.append("simulation 60d day=%d market_sell accounting 失敗" % day)
					return {}
			elif op_name == "market_buy":
				var buy_r: Dictionary = Fleet.fleet_buy_from_market(
					fl_ext, sim.market(), day, day * TICKS_PER_DAY,
					String(op["good_id"]), int(op["qty_raw"]), null, one_frac)
				if buy_r.is_empty():
					fails.append("simulation 60d day=%d market_buy 失敗 %s" % [day, Int128Math.take_error()])
					return {}
				var ce_b: Dictionary = eng.consume_events(buy_r.get("accounting_events", []))
				if not bool(ce_b.get("ok", false)):
					fails.append("simulation 60d day=%d market_buy accounting 失敗" % day)
					return {}
			elif op_name == "start_housing":
				var ot_h: int = Warehouse.OWNER_TYPE_VALUES.find(String(op["warehouse_owner_type"]))
				var wh_h: Warehouse = wh_reg.get_warehouse(ot_h, cid, String(op["warehouse_owner_id"]))
				var mats_h: Dictionary = {}
				for g_k in (op["required_materials"] as Dictionary):
					mats_h[String(g_k)] = int(op["required_materials"][g_k])
				var sh_res: Dictionary = sim.start_housing_construction({
					"owner_account": op["owner_account"],
					"owner_warehouse": wh_h,
					"beds": int(op["beds"]),
					"required_materials": mats_h,
					"base_prices": base_prices,
					"total_build_days": int(op["total_build_days"]),
					"cash_cost_raw": int(op["cash_cost_raw"]),
					"round_index": day,
					"project_id": String(op["project_id"]),
					"building_id": String(op["building_id"]),
				})
				if not bool(sh_res.get("ok", false)):
					fails.append("simulation 60d day=%d start_housing 失敗 %s" % [day, str(sh_res)])
					return {}
				_drain_pending_constr(sim, cum_constr_used)
			elif op_name == "start_workshop":
				var ot_w: int = Warehouse.OWNER_TYPE_VALUES.find(String(op["warehouse_owner_type"]))
				var wh_w: Warehouse = wh_reg.get_warehouse(ot_w, cid, String(op["warehouse_owner_id"]))
				var mats_w: Dictionary = {}
				for g_k2 in (op["required_materials"] as Dictionary):
					mats_w[String(g_k2)] = int(op["required_materials"][g_k2])
				var inp_arr: Array = []
				for in_row_v in (op["full_input_demands"] as Array):
					var in_row: Array = in_row_v
					inp_arr.append([String(in_row[0]), int(in_row[1])])
				var sw_res: Dictionary = sim.start_workshop_construction({
					"owner_account": op["owner_account"],
					"owner_warehouse": wh_w,
					"worker_class": Settlement.CLASS_VALUES.find(String(op["worker_class"])),
					"max_workers": int(op["max_workers"]),
					"output_good_id": String(op["output_good_id"]),
					"full_output_qty_raw": int(op["full_output_qty_raw"]),
					"full_input_demands": inp_arr,
					"required_materials": mats_w,
					"base_prices": base_prices,
					"total_build_days": int(op["total_build_days"]),
					"cash_cost_raw": int(op["cash_cost_raw"]),
					"round_index": day,
					"project_id": String(op["project_id"]),
					"workshop_id": String(op["workshop_id"]),
					"recipe_id": String(op["recipe_id"]),
					"tier": int(op["tier"]),
				})
				if not bool(sw_res.get("ok", false)):
					fails.append("simulation 60d day=%d start_workshop 失敗 %s" % [day, str(sw_res)])
					return {}
				_drain_pending_constr(sim, cum_constr_used)
			elif op_name == "deliver_buy_orders":
				var db_res: Dictionary = sim.deliver_fleet_to_buy_orders(
					fl_ext, String(op["good_id"]), int(op["max_qty_raw"]), day)
				if not bool(db_res.get("ok", false)):
					fails.append("simulation 60d day=%d deliver_buy_orders 失敗 %s" % [day, str(db_res)])
					return {}
				_drain_pending_constr(sim, cum_constr_used)
			elif op_name == "set_cap_ratio":
				var sc_res: Dictionary = sim.set_owner_good_capacity_ratio(
					op["owner_account"], String(op["good_id"]),
					BigFrac.from_text_pair(op["capacity_ratio"]), int(op["day"]))
				if not bool(sc_res.get("ok", false)):
					fails.append("simulation 60d day=%d set_cap_ratio 失敗" % day)
					return {}
			elif op_name == "mothball":
				var mb_res: Dictionary = sim.mothball_workshop(String(op["workshop_id"]), int(op["day"]))
				if not bool(mb_res.get("ok", false)):
					fails.append("simulation 60d day=%d mothball 失敗" % day)
					return {}
			else:
				fails.append("simulation 60d: 未知 pre_op %s" % op_name)
				return {}

		var day_rep: Dictionary
		if bool(d_script["two_stage"]):
			var pre_snap: Dictionary = sim.advance_day_steps_1_to_8()
			if not bool(pre_snap.get("ok", false)):
				fails.append("simulation 60d day=%d advance_day_steps_1_to_8 失敗 %s" % [day, str(pre_snap)])
				return {}
			for b_op_v in (d_script["between_ops"] as Array):
				var b_op: Dictionary = b_op_v
				var b_name: String = String(b_op["op"])
				if b_name == "reopen":
					var ro_r: Dictionary = sim.reopen_workshop(String(b_op["workshop_id"]), int(b_op["day"]))
					if not bool(ro_r.get("ok", false)):
						fails.append("simulation 60d day=%d reopen 失敗" % day)
						return {}
				elif b_name == "set_cap_ratio":
					var sc2_r: Dictionary = sim.set_owner_good_capacity_ratio(
						b_op["owner_account"], String(b_op["good_id"]),
						BigFrac.from_text_pair(b_op["capacity_ratio"]), int(b_op["day"]))
					if not bool(sc2_r.get("ok", false)):
						fails.append("simulation 60d day=%d between set_cap_ratio 失敗" % day)
						return {}
			var dirty_before: bool = sim.consumption_and_ref_dirty()
			day_rep = sim.finalize_day_step_10(pre_snap)
			if not bool(day_rep.get("ok", false)):
				fails.append("simulation 60d day=%d finalize_day_step_10 失敗 %s" % [day, str(day_rep)])
				return {}
			if day == TWO_STAGE_DAY_NO_CHANGE:
				day30_recomputed = dirty_before and bool(day_rep["recomputed_consumption"])
			elif day == TWO_STAGE_DAY_CHANGED:
				day35_recomputed = dirty_before and bool(day_rep["recomputed_consumption"])
		else:
			day_rep = sim.advance_day()
			if not bool(day_rep.get("ok", false)):
				fails.append("simulation 60d day=%d advance_day 失敗 %s" % [day, str(day_rep)])
				return {}

		_accumulate_settlement_goods(day_rep["settlement"], cum_produced, cum_res_used, cum_ws_in, cum_constr_used)
		_drain_pending_constr(sim, cum_constr_used)

		if FOUR_ACCT_MILESTONE_DAYS.has(day):
			var cur_pops: Dictionary = sim.populations()
			var pop_out: Dictionary = {}
			for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
				pop_out[Settlement.CLASS_VALUES[cls]] = int(cur_pops[cls])
			var lp_out: Dictionary = {}
			var lp_src: Dictionary = day_rep["locked_prices"]
			for gk_v in _sorted_keys(lp_src):
				lp_out[String(gk_v)] = _if_to_text_pair(lp_src[gk_v])
			var pp_out: Dictionary = {}
			var pp_src: Dictionary = day_rep["post_settlement_prices"]
			for gk_v2 in _sorted_keys(pp_src):
				pp_out[String(gk_v2)] = _if_to_text_pair(pp_src[gk_v2])
			var pb_out: Dictionary = {}
			var pb_src: Dictionary = day_rep["post_settlement_bands"]
			for gk_v3 in _sorted_keys(pb_src):
				pb_out[String(gk_v3)] = int(pb_src[gk_v3])
			var cur_sats: Dictionary = sim.satisfactions()
			var sat_out: Dictionary = {}
			for cls2 in Settlement.RESIDENT_SUPPLY_PRIORITY:
				sat_out[Settlement.CLASS_VALUES[cls2]] = _bf_to_text_pair(cur_sats[cls2])
			var ws_rows: Array = []
			for ws_v in sim.workshops():
				var ws: SingleCitySimulation.WorkshopState = ws_v
				ws_rows.append({
					"workshop_id": ws.workshop_id,
					"active_workers": ws.active_workers,
					"is_mothballed": ws.is_mothballed,
					"capacity_ratio": _bf_to_text_pair(ws.effective_capacity_ratio()),
				})
			var wh_stocks: Dictionary = {}
			for gk_wh in wh_city.list_goods():
				wh_stocks[gk_wh] = wh_city.quantity_of(gk_wh)
			var cm_ref: Variant = sim.construction_manager()
			var active_proj_cnt: int = (cm_ref as Construction).active_projects().size() if cm_ref != null else 0
			var comp_ids: Array = []
			for pid_v in (day_rep["completed_project_ids"] as Array):
				comp_ids.append(String(pid_v))
			var tot_pop_m: int = sim.total_population()
			var tot_beds_m: int = sim.total_beds()
			milestones.append({
				"day": day,
				"populations": pop_out,
				"total_beds": tot_beds_m,
				"empty_beds": tot_beds_m - tot_pop_m,
				"locked_prices": lp_out,
				"post_settlement_prices": pp_out,
				"post_settlement_bands": pb_out,
				"satisfactions": sat_out,
				"workshops_summary": ws_rows,
				"city_wh_stocks": wh_stocks,
				"city_treasury_balance_raw": led.balance_of(_acct_idx(led, treasury_acct)),
				"city_lord_balance_raw": led.balance_of(_acct_idx(led, lord_acct)),
				"active_buy_orders_count": sim.buy_order_book().list_active_orders().size(),
				"active_projects_count": active_proj_cnt,
				"completed_project_ids": comp_ids,
			})

	var end_global_goods: Dictionary = _total_goods_by_good(all_whs, all_fls)
	var goods_max_diff: int = _goods_conservation_max_diff(
		initial_global_goods, end_global_goods, cum_produced, cum_res_used, cum_ws_in, cum_constr_used)
	var money_rep: Dictionary = led.verify_conservation()
	var money_diff: int = int(money_rep.get("imbalance_raw", -1)) if not money_rep.is_empty() else -1
	var acc_ctx: Dictionary = sim.to_accounting_ctx(all_fls, [])
	var cash_rep: Dictionary = eng.verify_cash_reconciliation(acc_ctx)
	var lord_rep: Dictionary = eng.verify_city_lord_division_reconciliation(acc_ctx)

	var final_pops_map: Dictionary = sim.populations()
	var final_pops_out: Dictionary = {}
	for cls3 in Settlement.RESIDENT_SUPPLY_PRIORITY:
		final_pops_out[Settlement.CLASS_VALUES[cls3]] = int(final_pops_map[cls3])

	var lord_comb: Accounting.PnLBucket = eng.account_bucket_of(lord_acct)
	var lord_ws_b: Accounting.PnLBucket = eng.city_lord_workshop_bucket_of(lord_acct)
	var lord_h_b: Accounting.PnLBucket = eng.city_lord_housing_bucket_of(lord_acct)

	var cum_constr_sorted: Dictionary = {}
	for gk_c in _sorted_keys(cum_constr_used):
		cum_constr_sorted[String(gk_c)] = int(cum_constr_used[gk_c])

	var final_day_summary: Dictionary = {
		"populations": final_pops_out,
		"total_population": sim.total_population(),
		"total_beds": sim.total_beds(),
		"empty_beds": sim.total_beds() - sim.total_population(),
		"final_balances": {
			"city": led.balance_of(_acct_idx(led, city_acct)),
			"city_lord": led.balance_of(_acct_idx(led, lord_acct)),
			"city_treasury": led.balance_of(_acct_idx(led, treasury_acct)),
			"gov": led.balance_of(_acct_idx(led, gov_acct)),
			"player": led.balance_of(_acct_idx(led, player_acct)),
			"trader": led.balance_of(_acct_idx(led, trader_acct)),
			"mars_pool": led.balance_of(Ledger.MARS_POOL_INDEX),
		},
		"city_lord_workshop_division": _bucket_raw_dict(lord_ws_b),
		"city_lord_housing_division": _bucket_raw_dict(lord_h_b),
		"city_lord_combined": _bucket_raw_dict(lord_comb),
		"city_treasury_bucket": _bucket_raw_dict(eng.account_bucket_of(treasury_acct)),
		"city_bucket": _bucket_raw_dict(eng.account_bucket_of(city_acct)),
		"player_bucket": _bucket_raw_dict(eng.account_bucket_of(player_acct)),
		"trader_bucket": _bucket_raw_dict(eng.account_bucket_of(trader_acct)),
		"expected_cash_max_diff_raw": int(cash_rep["max_abs_diff_raw"]),
		"expected_lord_div_max_diff_raw": int(lord_rep["max_abs_diff_raw"]),
		"expected_money_conservation_diff_raw": money_diff,
		"expected_goods_conservation_max_diff_raw": goods_max_diff,
		"cumulative_construction_consumed_raw": cum_constr_sorted,
	}

	if show_table:
		_print_side_by_side_summary(cid, m_scale, sec["final_day_summary"], final_day_summary)

	return {
		"city_id": cid,
		"money_scale": m_scale,
		"qty_scale": q_scale,
		"days_per_year": int(sec["days_per_year"]),
		"housing_standard_capex_raw": int(sec["housing_standard_capex_raw"]),
		"housing_standard_beds": int(sec["housing_standard_beds"]),
		"workshop_standard_capex_by_tier_raw": sec["workshop_standard_capex_by_tier_raw"],
		"accounts": sec["accounts"],
		"initial_balances": sec["initial_balances"],
		"config": sec["config"],
		"tracked_goods": sec["tracked_goods"],
		"specialty_goods": sec["specialty_goods"],
		"price_profiles": sec["price_profiles"],
		"base_prices": sec["base_prices"],
		"initial_city_warehouse": sec["initial_city_warehouse"],
		"initial_player_warehouse": sec["initial_player_warehouse"],
		"initial_populations": sec["initial_populations"],
		"initial_satisfactions": sec["initial_satisfactions"],
		"initial_housing_buildings": sec["initial_housing_buildings"],
		"initial_workshops": sec["initial_workshops"],
		"housing_zone_quota": sec["housing_zone_quota"],
		"construction_rules": sec["construction_rules"],
		"external_ship_type": sec["external_ship_type"],
		"external_fleet": sec["external_fleet"],
		"daily_scripts": sec["daily_scripts"],
		"day30_recomputed": bool(day30_recomputed),
		"day35_recomputed": bool(day35_recomputed),
		"milestones": milestones,
		"final_day_summary": final_day_summary,
	}


static func _run_legacy_no_split_10d(sec: Dictionary, fails: Array) -> Dictionary:
	Int128Math.clear_error()
	var cid: String = String(sec["city_id"])
	var m_scale: int = int(sec["money_scale"])
	var q_scale: int = int(sec["qty_scale"])

	var city_acct: Array = ["city", cid]
	var gov_acct: Array = ["gov", "gov_ming"]
	var player_acct: Array = ["player", "p_legacy"]

	var led: Ledger = Ledger.new(m_scale, false)
	for row_v in (sec["initial_balances"] as Array):
		var row: Array = row_v
		var ref: Array = row[0]
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(ref[0])), String(ref[1]), int(row[1]))

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(q_scale, m_scale)
	var wh_city: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
	for row_v in (sec["initial_city_warehouse"] as Array):
		var r: Array = row_v
		wh_city.deposit_with_total_cost(String(r[0]), int(r[1]), int(r[2]), int(r[3]))
	var wh_player: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.PLAYER, cid, "p_legacy")

	var pmodel: Pricing = _build_pricing_model(sec["price_profiles"], q_scale)
	var base_prices: Dictionary = _parse_base_prices(sec["base_prices"])
	var cfg_r: Dictionary = SingleCitySimulation.make_config(sec["config"])
	if not bool(cfg_r.get("ok", false)):
		fails.append("simulation legacy: make_config 失敗")
		return {}

	var hzq_src: Dictionary = sec["housing_zone_quota"]
	var quota: Construction.HousingZoneQuota = Construction.create_housing_zone_quota(
		int(hzq_src["inner_core_score"]),
		int(hzq_src["city_outer_score"]),
		int(hzq_src["suburb_score"]),
		int(hzq_src["inner_core_bed_capacity"]),
		int(hzq_src["city_outer_bed_capacity"]),
		int(hzq_src["initial_inner_used_beds"]),
		int(hzq_src["initial_outer_used_beds"]),
		int(hzq_src["initial_suburb_used_beds"])
	)

	var sim_r: Dictionary = SingleCitySimulation.create({
		"city_id": cid,
		"config": cfg_r["config"],
		"price_model": pmodel,
		"tracked_goods": sec["tracked_goods"],
		"specialty_goods": sec["specialty_goods"],
		"initial_populations": sec["initial_populations"],
		"initial_satisfactions": sec["initial_satisfactions"],
		"housing_buildings": sec["initial_housing_buildings"],
		"workshops": sec["initial_workshops"],
		"ledger": led,
		"warehouse_registry": wh_reg,
		"city_account": city_acct,
		"gov_account": gov_acct,
		"city_warehouse": wh_city,
		"housing_zone_quota": quota,
		"construction_rules": sec["construction_rules"],
		"governor_account": null,
		"municipal_treasury_account": null,
		"city_lord_account": null,
	})
	if not bool(sim_r.get("ok", false)):
		fails.append("simulation legacy: create 失敗 %s" % str(sim_r))
		return {}
	var sim: SingleCitySimulation = sim_r["simulation"]

	var eng: Accounting = Accounting.create(m_scale, q_scale)["engine"]
	sim.set_accounting_engine(eng, true)
	var all_whs: Array = [wh_city, wh_player]
	eng.capture_initial_baselines(sim.to_accounting_ctx([], []))
	var init_goods: Dictionary = _total_goods_by_good(all_whs, [])
	var cum_p: Dictionary = {}
	var cum_r: Dictionary = {}
	var cum_w: Dictionary = {}
	var cum_c: Dictionary = {}
	var player_idx: int = _acct_idx(led, player_acct)

	for day in range(1, LEGACY_SIM_DAYS + 1):
		if day == LEGACY_HOUSING_START_DAY:
			var sh_r: Dictionary = sim.start_housing_construction({
				"owner_account": city_acct,
				"owner_warehouse": wh_city,
				"beds": LEGACY_HOUSING_BEDS,
				"required_materials": {"timber": LEGACY_HOUSING_TIMBER_RAW, "bricks": LEGACY_HOUSING_BRICKS_RAW},
				"base_prices": base_prices,
				"total_build_days": LEGACY_HOUSING_BUILD_DAYS,
				"cash_cost_raw": LEGACY_HOUSING_CASH_RAW,
				"round_index": day,
				"project_id": "proj_leg_h1",
				"building_id": "h_leg_1",
			})
			if not bool(sh_r.get("ok", false)):
				fails.append("simulation legacy: start_housing 失敗")
				return {}
			_drain_pending_constr(sim, cum_c)
		if day == LEGACY_MARKET_BUY_DAY:
			var br: Dictionary = sim.market().buy_from_city(day, player_idx, "tea", LEGACY_MARKET_BUY_TEA_RAW, wh_player)
			if br.is_empty():
				fails.append("simulation legacy: buy_from_city 失敗")
				return {}
			var ce_r: Dictionary = eng.consume_events(br.get("accounting_events", []))
			if not bool(ce_r.get("ok", false)):
				fails.append("simulation legacy: consume_events 失敗")
				return {}
		var rep: Dictionary = sim.advance_day()
		if not bool(rep.get("ok", false)):
			fails.append("simulation legacy day=%d advance_day 失敗" % day)
			return {}
		_accumulate_settlement_goods(rep["settlement"], cum_p, cum_r, cum_w, cum_c)
		_drain_pending_constr(sim, cum_c)

	var end_goods: Dictionary = _total_goods_by_good(all_whs, [])
	var g_diff: int = _goods_conservation_max_diff(init_goods, end_goods, cum_p, cum_r, cum_w, cum_c)
	var cash_rep: Dictionary = eng.verify_cash_reconciliation(sim.to_accounting_ctx([], []))
	var money_rep: Dictionary = led.verify_conservation()
	var money_diff: int = int(money_rep.get("imbalance_raw", -1)) if not money_rep.is_empty() else -1

	var pops_m: Dictionary = sim.populations()
	var pops_out: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		pops_out[Settlement.CLASS_VALUES[cls]] = int(pops_m[cls])

	return {
		"city_id": cid,
		"money_scale": m_scale,
		"qty_scale": q_scale,
		"initial_balances": sec["initial_balances"],
		"config": sec["config"],
		"tracked_goods": sec["tracked_goods"],
		"specialty_goods": sec["specialty_goods"],
		"price_profiles": sec["price_profiles"],
		"base_prices": sec["base_prices"],
		"initial_city_warehouse": sec["initial_city_warehouse"],
		"initial_populations": sec["initial_populations"],
		"initial_satisfactions": sec["initial_satisfactions"],
		"initial_housing_buildings": sec["initial_housing_buildings"],
		"initial_workshops": sec["initial_workshops"],
		"housing_zone_quota": sec["housing_zone_quota"],
		"construction_rules": sec["construction_rules"],
		"expected": {
			"separate_city_treasury_enabled": sim.separate_city_treasury_enabled(),
			"city_lord_account": sim.city_lord_account(),
			"municipal_treasury_account": sim.municipal_treasury_account(),
			"populations": pops_out,
			"total_beds": sim.total_beds(),
			"final_balances": {
				"city": led.balance_of(_acct_idx(led, city_acct)),
				"gov": led.balance_of(_acct_idx(led, gov_acct)),
				"player": led.balance_of(_acct_idx(led, player_acct)),
				"mars_pool": led.balance_of(Ledger.MARS_POOL_INDEX),
			},
			"city_bucket": _bucket_raw_dict(eng.account_bucket_of(city_acct)),
			"expected_cash_max_diff_raw": int(cash_rep["max_abs_diff_raw"]),
			"expected_money_conservation_diff_raw": money_diff,
			"expected_goods_conservation_max_diff_raw": g_diff,
		},
	}


static func _run_guardrail_rejections(sec: Dictionary, sim_cfg: Dictionary, pmodel: Pricing, tracked: Array, pops_init: Dictionary, fails: Array) -> Dictionary:
	var m_scale: int = int(sim_cfg["money_scale"])
	var q_scale: int = int(sim_cfg["qty_scale"])
	var cid: String = "yazhou"

	var led: Ledger = Ledger.new(m_scale, false)
	for row_acct in [
		[Ledger.AccountType.CITY, cid, DEFAULT_CITY_TEST_BAL_RAW],
		[Ledger.AccountType.CITY_LORD, cid, DEFAULT_CITY_TEST_BAL_RAW],
		[Ledger.AccountType.CITY_TREASURY, cid, ZERO_BAL_RAW],
		[Ledger.AccountType.GOV, "gov_ming", ZERO_BAL_RAW],
		[Ledger.AccountType.PLAYER, "p_main", DEFAULT_CITY_TEST_BAL_RAW],
		[Ledger.AccountType.TRADER, "t_gov", DEFAULT_CITY_TEST_BAL_RAW],
		[Ledger.AccountType.DOCKYARD, cid, ZERO_BAL_RAW],
		[Ledger.AccountType.LIGHTERAGE, cid, ZERO_BAL_RAW],
	]:
		led.register_account(int(row_acct[0]), String(row_acct[1]), int(row_acct[2]))

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(q_scale, m_scale)
	var wh_city: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)

	var all_accepted_ok: bool = true
	for gov_v in (sec["accepted_governors"] as Array):
		Int128Math.clear_error()
		var r_acc: Dictionary = SingleCitySimulation.create({
			"city_id": cid,
			"config": sim_cfg,
			"price_model": pmodel,
			"tracked_goods": tracked,
			"specialty_goods": [],
			"initial_populations": pops_init,
			"housing_buildings": [],
			"workshops": [],
			"ledger": led,
			"warehouse_registry": wh_reg,
			"city_account": ["city", cid],
			"gov_account": ["gov", "gov_ming"],
			"city_warehouse": wh_city,
			"governor_account": gov_v,
			"municipal_treasury_account": ["city_treasury", cid],
			"city_lord_account": ["city_lord", cid],
		})
		if not bool(r_acc.get("ok", false)):
			all_accepted_ok = false
			fails.append("simulation guardrail: 合法 governor 遭誤拒 %s -> %s" % [str(gov_v), str(r_acc)])

	var any_rejected_ok: bool = false
	for rej_gov_v in (sec["rejected_governors"] as Array):
		Int128Math.clear_error()
		var r_rej_g: Dictionary = SingleCitySimulation.create({
			"city_id": cid,
			"config": sim_cfg,
			"price_model": pmodel,
			"tracked_goods": tracked,
			"specialty_goods": [],
			"initial_populations": pops_init,
			"housing_buildings": [],
			"workshops": [],
			"ledger": led,
			"warehouse_registry": wh_reg,
			"city_account": ["city", cid],
			"gov_account": ["gov", "gov_ming"],
			"city_warehouse": wh_city,
			"governor_account": rej_gov_v,
		})
		Int128Math.clear_error()
		if bool(r_rej_g.get("ok", false)):
			any_rejected_ok = true
			fails.append("simulation guardrail: 非法 governor 應拒卻通過 %s" % str(rej_gov_v))

	for rej_tr_v in (sec["rejected_treasuries"] as Array):
		Int128Math.clear_error()
		var r_rej_t: Dictionary = SingleCitySimulation.create({
			"city_id": cid,
			"config": sim_cfg,
			"price_model": pmodel,
			"tracked_goods": tracked,
			"specialty_goods": [],
			"initial_populations": pops_init,
			"housing_buildings": [],
			"workshops": [],
			"ledger": led,
			"warehouse_registry": wh_reg,
			"city_account": ["city", cid],
			"gov_account": ["gov", "gov_ming"],
			"city_warehouse": wh_city,
			"municipal_treasury_account": rej_tr_v,
		})
		Int128Math.clear_error()
		if bool(r_rej_t.get("ok", false)):
			any_rejected_ok = true
			fails.append("simulation guardrail: 非法 municipal_treasury 應拒卻通過 %s" % str(rej_tr_v))

	for rej_l_v in (sec["rejected_lords"] as Array):
		Int128Math.clear_error()
		var r_rej_l: Dictionary = SingleCitySimulation.create({
			"city_id": cid,
			"config": sim_cfg,
			"price_model": pmodel,
			"tracked_goods": tracked,
			"specialty_goods": [],
			"initial_populations": pops_init,
			"housing_buildings": [],
			"workshops": [],
			"ledger": led,
			"warehouse_registry": wh_reg,
			"city_account": ["city", cid],
			"gov_account": ["gov", "gov_ming"],
			"city_warehouse": wh_city,
			"city_lord_account": rej_l_v,
		})
		Int128Math.clear_error()
		if bool(r_rej_l.get("ok", false)):
			any_rejected_ok = true
			fails.append("simulation guardrail: 非法 city_lord 應拒卻通過 %s" % str(rej_l_v))

	Int128Math.clear_error()
	return {
		"accepted_governors": sec["accepted_governors"],
		"rejected_governors": sec["rejected_governors"],
		"rejected_treasuries": sec["rejected_treasuries"],
		"rejected_lords": sec["rejected_lords"],
		"expected_all_rejected_ok": any_rejected_ok,
		"expected_all_accepted_ok": all_accepted_ok,
	}


static func run(g: Dictionary, extra_errors: Array) -> Dictionary:
	var t0_us: int = Time.get_ticks_usec()
	var user_args: PackedStringArray = OS.get_cmdline_user_args()
	var show_table: bool = user_args.has(FLAG_ONLY_SIMULATION)

	var sec60: Dictionary = _run_four_account_60d(g["four_account_60d"], extra_errors, show_table)
	var sec_leg: Dictionary = _run_legacy_no_split_10d(g["legacy_no_split_10d"], extra_errors)

	var s60_src: Dictionary = g["four_account_60d"]
	var gr_cfg_r: Dictionary = SingleCitySimulation.make_config(s60_src["config"])
	var gr_pm: Pricing = _build_pricing_model(s60_src["price_profiles"], int(s60_src["qty_scale"]))
	var sec_guard: Dictionary = _run_guardrail_rejections(
		g["guardrail_rejections"],
		gr_cfg_r["config"],
		gr_pm,
		s60_src["tracked_goods"],
		s60_src["initial_populations"],
		extra_errors
	)

	var elapsed_us: int = Time.get_ticks_usec() - t0_us
	var elapsed_ms_str: String = "%d.%03d" % [elapsed_us / USEC_PER_MSEC_HUNDREDTHS, elapsed_us % USEC_PER_MSEC_HUNDREDTHS]
	print("[M4C] simulation 總耗時: %s ms" % elapsed_ms_str)

	return {
		"schema_version": int(g["schema_version"]),
		"source_tag": String(g["source_tag"]),
		"four_account_60d": sec60,
		"legacy_no_split_10d": sec_leg,
		"guardrail_rejections": sec_guard,
	}
