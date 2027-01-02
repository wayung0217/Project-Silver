extends SceneTree

## G36B 專項無頭煙霧測試（REQ-B1..B4 ＋ UI 報價 0.00 一致）：
## 1. 一、二、三階工坊立項規費 == 10,452.00 / 23,652.00 / 41,360.00 兩（總造價 10,764 / 24,236 / 42,112），民宅維持 2,464.00 兩
## 2. Player、Rival、CITY_LORD（含併購估值）報價 100% 一致
## 3. Day 0 開局總人口 10,598、瓷漆分散至會安與寧波、21 官督漕船單沙船 90,000 兩
## 4. 官船 >= 6 天不搶貨、無需求留港不空跑、< 20 件蚊子船攔截、那霸／汶萊二跳樞紐放糧接力
## 5. UI GameSession 城內營建卡片之建工費與預估日利與核心精算公式 0.00 兩完全一致

const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const GameSession = preload("res://ui/services/game_session.gd")

var _checks: int = 0
var _fails: int = 0


func _assert(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails += 1
		push_error("[G36B-GD FAIL] %s" % msg)


func _initialize() -> void:
	call_deferred("_run")


func _set_stock_days(w: World, city_id: String, good_id: String, days_int: int) -> void:
	var sim = w.get_city(city_id)
	if sim == null or not sim.tracked_goods().has(good_id):
		return
	var q_scale: int = int(w.config()["qty_scale"])
	var ref_map: Dictionary = sim.market().pricing_reference_rate
	if not ref_map.has(good_id):
		return
	var ref_bf: Array = BigFrac.from_variant(ref_map[good_id])
	if ref_bf.is_empty() or BigFrac.sign_of(ref_bf) <= 0:
		return
	var target_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.mul(ref_bf, BigFrac.from_int(days_int)), BigFrac.from_int(q_scale)))
	var wh = sim.city_warehouse()
	var cur_raw: int = wh.quantity_of(good_id)
	if cur_raw < target_raw:
		wh.deposit_unit_frac(good_id, target_raw - cur_raw, 10, 1)
	elif cur_raw > target_raw:
		wh.withdraw(good_id, cur_raw - target_raw)


func _run() -> void:
	var built_res: Dictionary = WorldBuilder.load_and_build_world("", {"seed_override": 42, "rival_count": 2})
	_assert(bool(built_res.get("ok", false)), "WorldBuilder.load_and_build_world ok: %s" % str(built_res.get("error", "")))
	if not bool(built_res.get("ok", false)):
		print("[G36B-GD] passed=%d failed=%d" % [_checks - _fails, _fails])
		quit(1)
		return
	var built: Dictionary = built_res["built"]
	var w: World = built["world"]
	var m_scale: int = int(w.config()["money_scale"])
	var q_scale: int = int(w.config()["qty_scale"])
	var cat: Dictionary = w.player_build_catalog()
	var ws_cash: Dictionary = cat["workshop_cash_cost_by_tier_raw"] as Dictionary
	var acc_ws: Dictionary = w.accounting_engine().get("_workshop_standard_capex_by_tier_raw") as Dictionary

	# 1. 精確規費與總造價
	_assert(int(ws_cash[1]) == 1045200, "T1 cash fee == 10452.00 (got %d)" % int(ws_cash[1]))
	_assert(int(ws_cash[2]) == 2365200, "T2 cash fee == 23652.00 (got %d)" % int(ws_cash[2]))
	_assert(int(ws_cash[3]) == 4136000, "T3 cash fee == 41360.00 (got %d)" % int(ws_cash[3]))
	_assert(int(acc_ws[1]) == 1076400, "T1 total capex == 10764.00 (got %d)" % int(acc_ws[1]))
	_assert(int(acc_ws[2]) == 2423600, "T2 total capex == 24236.00 (got %d)" % int(acc_ws[2]))
	_assert(int(acc_ws[3]) == 4211200, "T3 total capex == 42112.00 (got %d)" % int(acc_ws[3]))
	_assert(int(cat["housing_cash_cost_raw"]) == 224400, "Housing cash fee == 2244.00")
	_assert(int(w.accounting_engine().get("_housing_standard_capex_raw")) == 246400, "Housing total capex == 2464.00")

	# 2. Player vs Rival 併購估值 100% 一致（且反映分階工坊現金造價倍率）
	var led: Ledger = w.ledger()
	led.register_account(Ledger.AccountType.PLAYER, "p_g36b_gd", 500000 * m_scale)
	var rival_ids: Array = (built["trader_accounts"] as Dictionary).keys()
	rival_ids.sort()
	var rival_ref: Array = ["trader", String(rival_ids[0])]
	var player_ref: Array = ["player", "p_g36b_gd"]
	var found_tiers: Dictionary = {}
	for cid_v in w.list_city_ids():
		var cid: String = String(cid_v)
		var sim = w.get_city(cid)
		for ws_v in sim.workshops():
			if not found_tiers.has(int(ws_v.tier)):
				found_tiers[int(ws_v.tier)] = [cid, String(ws_v.workshop_id)]
	# Shell * zone floor for suburb (1.10): T1 10764*2.5*1.1=29601, T2 24236*3.0*1.1=79978.8, T3 42112*3.5*1.1=162131.2
	var min_nav_raw_by_tier: Dictionary = {1: 2960100, 2: 7997880, 3: 16213120}
	for tier in [1, 2, 3]:
		_assert(found_tiers.has(tier), "Sample workshop found for tier %d" % tier)
		if not found_tiers.has(tier):
			continue
		var pair: Array = found_tiers[tier]
		print("[G36B-GD] testing acq tier=%d city=%s ws=%s" % [tier, String(pair[0]), String(pair[1])])
		var qp: Dictionary = w.quote_workshop_acquisition(player_ref, String(pair[0]), String(pair[1]))
		var qr: Dictionary = w.quote_workshop_acquisition(rival_ref, String(pair[0]), String(pair[1]))
		_assert(qp.has("nav_value_raw") and qr.has("nav_value_raw"), "Tier %d quote has nav_value_raw (qp=%s)" % [tier, str(qp)])
		if qp.has("nav_value_raw") and qr.has("nav_value_raw"):
			_assert(int(qp["nav_value_raw"]) == int(qr["nav_value_raw"]), "Tier %d nav_value_raw parity Player==Rival" % tier)
			_assert(int(qp["final_price_raw"]) == int(qr["final_price_raw"]), "Tier %d final_price_raw parity Player==Rival" % tier)
			_assert(int(qp["nav_value_raw"]) >= int(min_nav_raw_by_tier[tier]), "Tier %d nav_value_raw (%d) reflects tiered capex floor (%d)" % [tier, int(qp["nav_value_raw"]), int(min_nav_raw_by_tier[tier])])

	# 3. 人口與瓷漆副產地分散
	var total_pop: int = 0
	for cid_v2 in w.list_city_ids():
		total_pop += w.get_city(String(cid_v2)).total_population()
	_assert(total_pop == 10598, "Day-0 total_pop == 10598 (got %d)" % total_pop)
	var hoian_porc: int = 0
	for ws_h in w.get_city("hoian").workshops():
		if ws_h.output_good_id == "porcelain":
			hoian_porc += 1
	var ningbo_lacq: int = 0
	for ws_n in w.get_city("ningbo").workshops():
		if ws_n.output_good_id == "lacquerware":
			ningbo_lacq += 1
	_assert(hoian_porc == 1, "Hoian has 1 porcelain workshop (got %d)" % hoian_porc)
	_assert(ningbo_lacq == 1, "Ningbo has 1 lacquerware workshop (got %d)" % ningbo_lacq)

	# 4. 官督漕船 21 線單沙船 90,000 兩與調度規則
	var off_svc = w.official_staple_service()
	_assert(off_svc != null, "official_staple_service exists")
	var off_ids: Array = off_svc.official_trader_ids()
	_assert(off_ids.size() == 21, "official_staple count == 21 (got %d)" % off_ids.size())
	for oid_v in off_ids:
		var oid: String = String(oid_v)
		var idx: int = led.find_account(Ledger.AccountType.TRADER, oid)
		_assert(led.balance_of(idx) == 9000000, "%s cash == 90000.00" % oid)
	var fl_hm = w.fleet_registry().get_fleet("official_staple_09_fleet")
	_assert(fl_hm != null and fl_hm.ships.size() == 1 and String(fl_hm.ships[0]["ship_type_id"]) == "shachuan", "official_staple_09 has 1 shachuan")

	var allowed: Array = off_svc.get("_allowed_goods") as Array
	for gid_v in allowed:
		_set_stock_days(w, "hoian", String(gid_v), 40)
		_set_stock_days(w, "manila", String(gid_v), 10)
	var plan_idle: Dictionary = off_svc._plan_loads(w, "hoian", "manila", fl_hm)
	_assert((plan_idle["picks"] as Array).is_empty(), "No抢货 when dest >= 6d and hub staple >= 9d")

	fl_hm.set_dock_timing_state(0, 0, 0)
	off_svc.handle_docked_fleet(w, fl_hm, "hoian", 20)
	_assert(fl_hm.voyage == null, "Stays docked when no reverse demand")

	# 蚊子船攔截：非米鹽缺貨但總量 < 20 件不出航
	for gid_vm in allowed:
		_set_stock_days(w, "hoian", String(gid_vm), 15)
		_set_stock_days(w, "manila", String(gid_vm), 15)
	_set_stock_days(w, "hoian", "spices", 30)
	_set_stock_days(w, "manila", "spices", 5)
	var plan_mosq: Dictionary = off_svc._plan_loads(w, "hoian", "manila", fl_hm)
	_assert((plan_mosq["picks"] as Array).is_empty(), "Mosquito ship (<20 non-staple units) blocked")

	var fl_nn = w.fleet_registry().get_fleet("official_staple_15_fleet")
	for gid_v2 in allowed:
		_set_stock_days(w, "nagasaki", String(gid_v2), 12)
		_set_stock_days(w, "naha", String(gid_v2), 12)
	_set_stock_days(w, "nagasaki", "rice", 7)
	_set_stock_days(w, "naha", "rice", 2)
	var plan_naha: Dictionary = off_svc._plan_loads(w, "nagasaki", "naha", fl_nn)
	_assert(bool(plan_naha["is_emergency"]) and not (plan_naha["picks"] as Array).is_empty(), "Nagasaki hub releases rice at 7d to save Naha at 2d")

	# < 4 天米鹽危急豁免（即使總可運量僅 10 件 < 20 件仍須放行）
	var nag_sim = w.get_city("nagasaki")
	var nag_ref_bf: Array = BigFrac.from_variant(nag_sim.market().pricing_reference_rate["rice"])
	var target_ex_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.mul(nag_ref_bf, BigFrac.from_int(5)), BigFrac.from_int(q_scale))) + 10 * q_scale
	var nag_cur_raw: int = nag_sim.city_warehouse().quantity_of("rice")
	if nag_cur_raw < target_ex_raw:
		nag_sim.city_warehouse().deposit_unit_frac("rice", target_ex_raw - nag_cur_raw, 10, 1)
	elif nag_cur_raw > target_ex_raw:
		nag_sim.city_warehouse().withdraw("rice", nag_cur_raw - target_ex_raw)
	_set_stock_days(w, "naha", "rice", 2)
	var plan_ex: Dictionary = off_svc._plan_loads(w, "nagasaki", "naha", fl_nn)
	var ex_picks: Array = plan_ex["picks"] as Array
	var ex_units: int = 0
	for ep_v in ex_picks:
		ex_units += int((ep_v as Dictionary)["units"])
	_assert(bool(plan_ex["is_emergency"]) and ex_units > 0 and ex_units < 20, "Critical rice <4d exempts <20 mosquito gate (units=%d)" % ex_units)

	_set_stock_days(w, "nagasaki", "rice", 12)
	_set_stock_days(w, "naha", "rice", 12)
	_set_stock_days(w, "nagasaki", "tea", 7)
	_set_stock_days(w, "naha", "tea", 2)
	var plan_no_tea: Dictionary = off_svc._plan_loads(w, "nagasaki", "naha", fl_nn)
	_assert((plan_no_tea["picks"] as Array).is_empty(), "Nagasaki hub does NOT release non-staple tea at 7d")

	var fl_mb = w.fleet_registry().get_fleet("official_staple_19_fleet")
	for gid_v3 in allowed:
		_set_stock_days(w, "manila", String(gid_v3), 12)
		_set_stock_days(w, "brunei", String(gid_v3), 12)
	_set_stock_days(w, "manila", "rice", 7)
	_set_stock_days(w, "brunei", "rice", 3)
	var plan_brunei: Dictionary = off_svc._plan_loads(w, "manila", "brunei", fl_mb)
	_assert(bool(plan_brunei["is_emergency"]) and not (plan_brunei["picks"] as Array).is_empty(), "Manila hub releases rice at 7d to save Brunei at 3d")

	# 5. UI GameSession 城內營建工坊卡片建工費與預估日利精確 0.00 一致
	var sess: GameSession = GameSession.new()
	var start_res: Dictionary = sess.start_new_game(42, {
		"home_port_id": "ningbo",
		"player_display_name": "驗收商號",
		"starting_silver": "200000",
		"rival_count": 0,
	})
	var init_ok: bool = bool(start_res.get("ok", false))
	_assert(init_ok, "GameSession.start_new_game ok: %s" % str(start_res.get("error", "")))
	if init_ok:
		var pal: Dictionary = sess.city_build_catalog_for_port("ningbo")
		var found_lacq: Dictionary = {}
		for ws_item_v in (pal.get("workshops", []) as Array):
			var wd: Dictionary = ws_item_v
			if String(wd.get("good_id", "")) == "lacquerware":
				found_lacq = wd
				break
		_assert(not found_lacq.is_empty(), "Ningbo build palette includes lacquerware")
		if not found_lacq.is_empty():
			_assert(int(found_lacq["cash_cost_raw"]) == 4136000, "UI lacquerware cash_cost_raw == 4136000 (got %d)" % int(found_lacq["cash_cost_raw"]))
			_assert(String(found_lacq["cash_cost_text"]) == "41,360.00 兩", "UI lacquerware cash_cost_text == 41,360.00 兩 (got %s)" % String(found_lacq["cash_cost_text"]))

		var est: Dictionary = sess.estimate_workshop_build_profitability("ningbo", "lacquerware")
		_assert(bool(est.get("ok", false)), "estimate_workshop_build_profitability ok")
		if bool(est.get("ok", false)):
			# Independently compute exact expected profit from core world market prices + new wages (4.40) + land rent (36.00)
			var sw: World = sess.world()
			var nsim = sw.get_city("ningbo")
			var nmkt = nsim.market()
			var wq: Dictionary = sw.quote_player_workshop_construction(sess.player_account_ref(), "ningbo", "lacquerware")
			var t_eff_bf: Array = BigFrac.from_int_frac(nmkt.effective_trade_tax_rate(sess.player_account_ref()))
			var rev_bf: Array = BigFrac.mul(BigFrac.make_ints(int(wq["full_output_qty_raw"]), q_scale), BigFrac.from_int_frac(nmkt.current_price("lacquerware")))
			var inp_bf: Array = BigFrac.zero()
			for pv in (wq["full_input_demands"] as Array):
				inp_bf = BigFrac.add(inp_bf, BigFrac.mul(BigFrac.make_ints(int(pv[1]), q_scale), BigFrac.from_int_frac(nmkt.current_price(String(pv[0])))))
			var inp_taxed_bf: Array = BigFrac.mul(inp_bf, BigFrac.add(BigFrac.one(), t_eff_bf))
			var wage_bf: Array = BigFrac.mul(BigFrac.from_int(30), BigFrac.make_ints(44, 10))
			var rent_bf: Array = BigFrac.from_int(36)
			var exp_raw: int = Pricing.big_frac_to_money_raw(
				BigFrac.sub(BigFrac.sub(BigFrac.sub(rev_bf, inp_taxed_bf), wage_bf), rent_bf),
				m_scale,
				FixedPoint.MoneyRounding.CITY_RECEIVES
			)
			_assert(int(est["daily_net_raw"]) == exp_raw, "UI lacquerware est daily_net_raw matches core exact (%d == %d)" % [int(est["daily_net_raw"]), exp_raw])

	print("[G36B-GD] passed=%d failed=%d" % [_checks - _fails, _fails])
	quit(0 if _fails == 0 else 1)
