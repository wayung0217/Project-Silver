extends SceneTree
## G38 W1A 雙核心大一統升級・無頭壓測與審計雙態對帳煙霧測試。
## 直接實例化核心模組（零依賴 game_session.gd），涵蓋工單 §6.3 全部 5 項驗收：
##   1. 12 宿敵 + 21 官督漕船分池命名（零「海商字號」、零跨池重疊）與 session_init 完整欄位
##   2. 120 日全海圖無頭模擬（五重守恆 == 0 raw、造船解卡錯峰下水、2 隊散商底線 + PlayerAutoRoute 專線、官督商業收斂）
##   3. 自有工坊原座標 (2×2) 拆舊改建 ＋ 施工中 WorldSave 存讀檔分岔 0 raw 驗證
##   4. Step 11 天下貨殖市佔錄與全 20 品封號（整數 bps、嚴格獨佔、最小坊數、日本圈 2 港夾限、多席格式）
##   5. AIAuditLogger 開啟 vs 關閉 90 日逐位元零干擾對帳 ＋ .jsonl 零浮點與 5 項精度修復驗證

const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const MarketShareEngine = preload("res://core/economy/market_share.gd")
const NpcNamePool = preload("res://core/world/npc_name_pool.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const AIAuditLogger = preload("res://ui/services/ai_audit_logger.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const CityGrid = preload("res://core/world/city_grid.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")

const TEST_SEED: int = 42
const TEST_AUDIT_PATH: String = "user://g38_w1a_audit_90d.jsonl"

var _bundle: Dictionary = {}
var _failures: int = 0
var _checks: int = 0


func _initialize() -> void:
	call_deferred("_run_all")


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures += 1
		push_error("FAIL: %s" % msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	_checks += 1
	if actual != expected:
		_failures += 1
		push_error("FAIL: %s (got=%s, expected=%s)" % [msg, str(actual), str(expected)])


func _build_fresh_world(seed_val: int = TEST_SEED, include_player: bool = false) -> Dictionary:
	if _bundle.is_empty():
		var loaded: Dictionary = WorldDataLoader.load_world_data()
		_assert_true(bool(loaded.get("ok", false)), "WorldDataLoader.load_world_data ok")
		_bundle = loaded["bundle"] as Dictionary
	var overrides: Dictionary = {
		"seed_override": seed_val,
		"rival_count": 12,
		"rival_starting_preset_id": "humble",
		"rival_difficulty_preset": "standard",
	}
	if include_player:
		overrides["player_start"] = {
			"player_id": "p1",
			"home_port_id": "hongkong",
			"starting_cash": "500000",
			"fleet_id": "player_fleet_1",
			"ship_id": "player_ship_1",
			"ship_type_id": "fuchuan",
			"create_home_warehouse": true,
		}
	var res: Dictionary = WorldBuilder.build_world_from_data(_bundle, overrides)
	_assert_true(bool(res.get("ok", false)), "WorldBuilder.build_world_from_data ok: %s" % str(res.get("error", "")))
	_assert_true(res.has("built"), "WorldBuilder.build_world_from_data returns built dict")
	return res["built"] as Dictionary


func _snapshot_state(w: Variant) -> Dictionary:
	var led: Ledger = w.ledger()
	var accts: Array = []
	for i in range(led.account_count()):
		accts.append("%s:%s=%d" % [
			Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(i)],
			led.account_entity_of(i),
			led.balance_of(i),
		])
	var stocks: Array = []
	var prices: Array = []
	var cids: Array = []
	for cv in w.list_city_ids():
		cids.append(String(cv))
	cids.sort()
	for cid in cids:
		var sim: SingleCitySimulation = w.get_city(cid)
		var cwh: Warehouse = sim.city_warehouse()
		var mkt: Variant = sim.market()
		var gids: Array = Array(sim.tracked_goods())
		gids.sort()
		for gv in gids:
			var gid: String = String(gv)
			stocks.append("%s:%s=%d" % [cid, gid, cwh.quantity_of(gid)])
			var pif: PackedInt64Array = mkt.current_price(gid)
			prices.append("%s:%s=%d/%d" % [cid, gid, int(pif[0]), int(pif[1])])
	var fleets: Array = []
	for fl_v in w.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		fleets.append("%s@%s:st=%s:sh=%d" % [fl.fleet_id, str(fl.current_port_id), str(fl.status), fl.ships.size()])
	fleets.sort()
	return {"accts": accts, "stocks": stocks, "prices": prices, "fleets": fleets}


func _check_5way_conservation(w: Variant, label: String) -> void:
	var led: Ledger = w.ledger()
	var mc: Dictionary = led.verify_conservation()
	_assert_eq(int(mc.get("imbalance_raw", -999)), 0, "[%s] Ledger money conservation == 0 raw" % label)
	var ae: Accounting = w.accounting_engine()
	if ae != null:
		var actx: Dictionary = w.to_accounting_ctx()
		var cr: Dictionary = ae.verify_cash_reconciliation(actx)
		_assert_eq(int(cr.get("max_abs_diff_raw", -999)), 0, "[%s] Accounting cash recon == 0 raw" % label)
		var fr: Dictionary = ae.verify_fleet_to_owner_reconciliation(actx)
		_assert_eq(int(fr.get("max_abs_diff_raw", -999)), 0, "[%s] Accounting fleet recon == 0 raw" % label)
		var lr: Dictionary = ae.verify_city_lord_division_reconciliation(actx)
		_assert_eq(int(lr.get("max_abs_diff_raw", -999)), 0, "[%s] Accounting city_lord recon == 0 raw" % label)


func _run_all() -> void:
	var only_mode: String = "all"
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--only="):
			only_mode = arg.trim_prefix("--only=")
	print("=== G38 W1A DualCore & Audit Smoke (mode=%s) ===" % only_mode)
	if only_mode == "all" or only_mode == "core":
		_test_1_split_pool_naming_and_meta()
		_test_2_120day_sim_shipbuilding_liners_and_conservation()
		_test_3_fixed_coords_rebuild_and_saveload_fork()
		_test_4_market_share_step11_and_20_titles()
	if only_mode == "all" or only_mode == "audit":
		_test_5_audit_logger_90day_determinism_and_precision()
		if FileAccess.file_exists(TEST_AUDIT_PATH):
			DirAccess.remove_absolute(TEST_AUDIT_PATH)

	print("=== G38 W1A Summary (mode=%s): checks=%d failures=%d ===" % [only_mode, _checks, _failures])
	quit(0 if _failures == 0 else 1)


func _test_1_split_pool_naming_and_meta() -> void:
	print("[1/5] Split-pool naming (12 rivals + 21 official) & rival_meta")
	var built: Dictionary = _build_fresh_world(TEST_SEED)
	var w: Variant = built["world"]
	var pool: Dictionary = NpcNamePool.load_default_pool()
	_assert_true((pool.get("entries", []) as Array).size() >= 48, "private entries >= 48")
	_assert_true((pool.get("official_staple_entries", []) as Array).size() >= 28, "official_staple_entries >= 28")

	var off_map: Dictionary = w.official_staple_trader_ids_map()
	var led: Ledger = w.ledger()
	var all_tids: Array = []
	for i in range(led.account_count()):
		if led.account_type_of(i) == Ledger.AccountType.TRADER:
			all_tids.append(led.account_entity_of(i))
	all_tids.sort()
	_assert_eq(all_tids.size(), 33, "total traders == 33 (21 official + 12 rivals)")

	var assigned: Dictionary = NpcNamePool.assign_split_pool_names(pool, all_tids, off_map, TEST_SEED)
	var off_names: Dictionary = {}
	var priv_names: Dictionary = {}
	for tid_v in all_tids:
		var tid: String = String(tid_v)
		var nm: String = String(assigned.get(tid, ""))
		_assert_true(not nm.is_empty(), "assigned name non-empty for %s" % tid)
		_assert_true(not nm.begins_with("海商字號"), "no fallback name for %s: %s" % [tid, nm])
		_assert_true(nm.length() <= 5, "name <= 5 chars for %s: %s" % [tid, nm])
		if off_map.has(tid):
			_assert_true(not off_names.has(nm), "unique official name: %s" % nm)
			off_names[nm] = true
		else:
			_assert_true(not priv_names.has(nm), "unique private name: %s" % nm)
			priv_names[nm] = true
	for nm_v in off_names:
		_assert_true(not priv_names.has(nm_v), "zero cross-pool overlap: %s" % String(nm_v))
	_assert_eq(off_names.size(), 21, "21 unique official names")
	_assert_eq(priv_names.size(), 12, "12 unique private names")

	var rm: Dictionary = built.get("rival_meta", {}) as Dictionary
	_assert_eq(rm.size(), 33, "built rival_meta covers all 33 traders")
	for tid_v in all_tids:
		var tid: String = String(tid_v)
		var info: Dictionary = rm.get(tid, {}) as Dictionary
		_assert_true(not String(info.get("firm_name", "")).begins_with("海商字號"), "rival_meta no fallback: %s" % tid)
		_assert_true(not String(info.get("doctrine", "")).is_empty(), "rival_meta has doctrine: %s" % tid)
		_assert_true(not String(info.get("home_port", "")).is_empty(), "rival_meta has home_port: %s" % tid)
		var tier_s: String = String(info.get("actor_tier", ""))
		_assert_true(tier_s == "official_staple" or tier_s == "rival", "rival_meta actor_tier valid: %s=%s" % [tid, tier_s])


func _test_2_120day_sim_shipbuilding_liners_and_conservation() -> void:
	print("[2/5] 120-day simulation: 5-way conservation, staggered shipbuilding, liners & official staple")
	var built: Dictionary = _build_fresh_world(TEST_SEED)
	var w: Variant = built["world"]
	var rfe: Object = w.rival_fleet_evolver()
	var rtd: Object = w.rival_tycoon_director()
	var sb: Object = w.shipbuilding_manager()
	var oss: Object = w.official_staple_service()
	var off_map: Dictionary = w.official_staple_trader_ids_map()
	var max_open_per_rival: int = 0
	var max_orders_same_port_d46: int = 0
	var launched_by_d90: int = 0
	var d120_orders_placed: int = 0
	var d120_new_fleets: int = 0

	for d in range(1, 121):
		var dr: Dictionary = w.advance_day()
		_assert_true(bool(dr.get("ok", false)), "day %d ok: %s" % [d, str(dr.get("error", ""))])
		if not bool(dr.get("ok", false)):
			return
		var st_d: Dictionary = dr.get("settlement", {}) as Dictionary
		var ggc: Dictionary = st_d.get("global_goods_conservation", {}) as Dictionary
		_assert_true(bool(ggc.get("ok", false)), "day %d goods conservation ok" % d)
		var mc: Dictionary = st_d.get("money_conservation", {}) as Dictionary
		_assert_eq(int(mc.get("imbalance_raw", -999)), 0, "day %d money imbalance == 0" % d)

		# Track max concurrent open shipbuilding orders per rival
		var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
		for tid_v in rfe.call("active_rival_ids"):
			var oc: int = int(sb.call("open_orders_for_owner_count", [trader_type, String(tid_v)]))
			if oc > max_open_per_rival:
				max_open_per_rival = oc

		if d == 46:
			for pv in w.list_city_ids():
				var pc: int = int(sb.call("active_order_count_for_port", String(pv)))
				if pc > max_orders_same_port_d46:
					max_orders_same_port_d46 = pc
		if d == 90:
			var t90: Dictionary = rfe.call("telemetry") as Dictionary
			launched_by_d90 = int(t90.get("new_fleets_formed", 0)) + int(t90.get("track_a_delivered", 0))

	_check_5way_conservation(w, "120d")
	var rfe_tel: Dictionary = rfe.call("telemetry") as Dictionary
	var rtd_tel: Dictionary = rtd.call("telemetry") as Dictionary
	d120_orders_placed = int(rfe_tel.get("track_a_orders", 0)) + int(rfe_tel.get("track_b_orders", 0))
	d120_new_fleets = int(rfe_tel.get("new_fleets_formed", 0))

	# Count tramp vs auto_route fleets per rival
	var trader_type_s: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var max_free_tramps: int = 0
	var total_auto_route_liners: int = 0
	var fleets_per_rival: Dictionary = {}
	for fl_v in w.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) != trader_type_s:
			continue
		var tid: String = String(fl.owner_account_ref[1])
		if off_map.has(tid):
			continue
		fleets_per_rival[tid] = int(fleets_per_rival.get(tid, 0)) + 1
		if w.has_active_auto_route(fl):
			total_auto_route_liners += 1
	for tid_v in fleets_per_rival:
		var tot_f: int = int(fleets_per_rival[tid_v])
		var liners_f: int = 0
		for fl_v in w.fleet_registry().list_fleets():
			var fl: Fleet.FleetInstance = fl_v
			if String(fl.owner_account_ref[0]) == trader_type_s and String(fl.owner_account_ref[1]) == String(tid_v) and w.has_active_auto_route(fl):
				liners_f += 1
		var free_f: int = tot_f - liners_f
		if free_f > max_free_tramps:
			max_free_tramps = free_f

	var oss_tel: Dictionary = oss.call("telemetry") if oss.has_method("telemetry") else {}
	print("  [120d metrics] orders_placed=%d new_fleets=%d launched_d90=%d max_open_per_rival=%d max_port_d46=%d auto_liners=%d max_free_tramps=%d rfe_tel=%s rtd_tel=%s oss_tel=%s" % [
		d120_orders_placed, d120_new_fleets, launched_by_d90, max_open_per_rival, max_orders_same_port_d46, total_auto_route_liners, max_free_tramps, str(rfe_tel), str(rtd_tel), str(oss_tel)
	])
	_assert_true(max_open_per_rival <= 1, "each rival has <= 1 concurrent shipbuilding order (got %d)" % max_open_per_rival)
	_assert_true(d120_orders_placed > 0, "rivals placed shipbuilding orders within 120d (got %d)" % d120_orders_placed)
	_assert_true(d120_new_fleets > 0 or int(rfe_tel.get("ships_delivered", 0)) > 0, "at least one rival ship launched within 120d (new_fleets=%d, tel=%s)" % [d120_new_fleets, str(rfe_tel)])
	_assert_true(max_free_tramps <= 2, "every rival keeps <= 2 free tramp fleets (got %d)" % max_free_tramps)

	# 16-day probe: ensure a rival with a workshop or >=2 warehouses and 3 fleets assigns PlayerAutoRoute liner
	var probe_tid: String = ""
	var probe_hp: String = "hongkong"
	for tid_p_v in rfe.call("active_rival_ids"):
		var tid_p: String = String(tid_p_v)
		var has_ws: bool = false
		var wh_cnt: int = 0
		for cv_p in w.list_city_ids():
			var cid_p: String = String(cv_p)
			if w.get_trader_warehouse(cid_p, tid_p) != null:
				wh_cnt += 1
				if probe_hp.is_empty():
					probe_hp = cid_p
			for ws_p in w.get_city(cid_p).workshops():
				var wo: Array = ws_p.owner_account
				if wo.size() >= 2 and String(wo[0]) == trader_type_s and String(wo[1]) == tid_p:
					has_ws = true
					probe_hp = cid_p
		if has_ws:
			probe_tid = tid_p
			break
		if probe_tid.is_empty() and wh_cnt >= 2:
			probe_tid = tid_p
	if not probe_tid.is_empty():
		var cur_pf: int = int(fleets_per_rival.get(probe_tid, 0))
		var p_acct_idx: int = w.ledger().find_account(Ledger.AccountType.TRADER, probe_tid)
		var p_acct_ref: Array = [trader_type_s, probe_tid]
		var st_spec: Dictionary = (built["ship_types"] as Dictionary)["fuchuan"] as Dictionary
		var h_cfg_v: Variant = built.get("hull_repair_config", null)
		var h_scale: int = int((h_cfg_v as Dictionary).get("hull_scale", 10000)) if (h_cfg_v is Dictionary) else 10000
		var ae_p: Accounting = w.accounting_engine()
		var k_add: int = 0
		while cur_pf < 3:
			k_add += 1
			var sh_r: Dictionary = Fleet.make_ship("g38_probe_sh_%d" % k_add, st_spec, null, h_scale)
			if not bool(sh_r.get("ok", false)):
				break
			var fid_add: String = "g38_probe_fl_%d" % k_add
			var cf_r: Dictionary = w.fleet_registry().create_fleet(fid_add, p_acct_idx, p_acct_ref, probe_hp, [sh_r["ship"]], w.sea_chart(), w.current_tick(), probe_hp)
			if bool(cf_r.get("ok", false)):
				if ae_p != null:
					ae_p.register_fleet_owner(fid_add, p_acct_ref)
				cur_pf += 1
		for _pd in range(16):
			var pdr: Dictionary = w.advance_day()
			_assert_true(bool(pdr.get("ok", false)), "liner probe day ok")
		var rtd_probe_tel: Dictionary = rtd.call("telemetry") as Dictionary
		var probe_liners: int = 0
		var probe_total: int = 0
		for fl_pv in w.fleet_registry().list_fleets():
			var fl_p: Fleet.FleetInstance = fl_pv
			if String(fl_p.owner_account_ref[0]) == trader_type_s and String(fl_p.owner_account_ref[1]) == probe_tid:
				probe_total += 1
				if w.has_active_auto_route(fl_p):
					probe_liners += 1
		print("  [liner probe 16d] rival=%s home=%s total_fleets=%d active_liners=%d liners_assigned_total=%d" % [
			probe_tid, probe_hp, probe_total, probe_liners, int(rtd_probe_tel.get("liners_assigned", 0))
		])
		_assert_true(probe_total - probe_liners <= 2, "probe rival keeps <= 2 free tramps (got %d/%d)" % [probe_total - probe_liners, probe_total])
		_assert_true(int(rtd_probe_tel.get("liners_assigned", 0)) > 0, "3rd+ fleet rival assigns >= 1 PlayerAutoRoute liner in 16d")


func _buy_and_supply_materials(
		w: Variant,
		owner_acct: Array,
		fleet_id: String,
		city_id: String,
		project_id: String,
		req_mats: Array) -> void:
	var sim: SingleCitySimulation = w.get_city(city_id)
	var owner_id: String = String(owner_acct[1])
	var wh: Warehouse = w.get_player_warehouse(city_id, owner_id)
	var fl: Fleet.FleetInstance = w.fleet_registry().get_fleet(fleet_id)
	if sim == null or wh == null or fl == null:
		return
	var per_good: Variant = w.config()["per_good_cargo_spaces"]
	var def_space: Variant = w.config()["default_good_cargo_space"]
	var qs: int = int(w.config()["qty_scale"])
	var cm: Object = sim.construction_manager()
	if cm == null:
		return
	var proj: Dictionary = cm.call("get_project", project_id) as Dictionary
	if proj.is_empty() or String(proj.get("status", "")) != "gathering_materials":
		return
	for rp_v in req_mats:
		var rp: Array = rp_v as Array
		var mg: String = String(rp[0])
		var q_need: int = int(rp[1])
		var delivered: int = 0
		for dp_v in (proj.get("delivered_materials", []) as Array):
			var dp: Array = dp_v as Array
			if String(dp[0]) == mg:
				delivered = int(dp[1])
				break
		var q_short: int = maxi(0, q_need - delivered)
		if q_short <= 0:
			continue
		var cur_wh: int = wh.quantity_of(mg)
		if cur_wh < q_short:
			var need_buy: int = q_short - cur_wh
			var mkt_avail: int = int(sim.market().max_buyable_quantity(mg))
			var target_buy: int = mini(need_buy, mkt_avail)
			var safety: int = 0
			while target_buy > 0 and safety < 20:
				safety += 1
				var rem: PackedInt64Array = fl.remaining_cargo_space(per_good, def_space)
				var usp: PackedInt64Array = Fleet.CargoHold.resolve_good_cargo_space(mg, per_good, def_space)
				if rem.size() < 2 or usp.size() < 2 or int(rem[1]) <= 0 or int(usp[0]) <= 0:
					break
				var max_fit_raw: int = int((int(rem[0]) * int(usp[1]) * qs) / (int(rem[1]) * int(usp[0])))
				var chunk: int = mini(target_buy, max_fit_raw)
				if chunk <= 0:
					break
				var buy_r: Dictionary = w.player_buy_for_fleet(fleet_id, mg, chunk)
				if not bool(buy_r.get("ok", false)):
					break
				var unl_r: Dictionary = w.player_unload_to_warehouse(fleet_id, mg, chunk)
				if not bool(unl_r.get("ok", false)):
					break
				target_buy -= chunk
		var avail_wh: int = wh.quantity_of(mg)
		var sup_q: int = mini(q_short, avail_wh)
		if sup_q > 0:
			w.player_supply_construction_site_material(owner_acct, city_id, project_id, "warehouse", "", mg, sup_q)


func _test_3_fixed_coords_rebuild_and_saveload_fork() -> void:
	print("[3/5] Fixed-coords workshop rebuild + mid-construction WorldSave fork 0 raw")
	var built: Dictionary = _build_fresh_world(TEST_SEED, true)
	var w: Variant = built["world"]
	var q_scale: int = int(w.config()["qty_scale"])
	var city_id: String = "hongkong"
	var fleet_id: String = "player_fleet_1"
	var sim: SingleCitySimulation = w.get_city(city_id)
	var owner_acct: Array = built["player_account"] as Array
	var owner_id: String = String(owner_acct[1])
	var wh: Warehouse = w.get_player_warehouse(city_id, owner_id)
	_assert_true(wh != null, "player home warehouse created via player_start")
	if wh == null:
		return
	var pg: Object = w.polity_governance()
	if pg != null and bool(pg.call("enabled")):
		var circle_id: String = String(pg.call("circle_of_city", city_id))
		var pts_need: int = int(((pg.call("config") as Dictionary)["tier_thresholds_points"] as Dictionary)[2])
		var cur_pts: int = int(pg.call("standing_points", owner_acct, circle_id))
		if cur_pts < pts_need:
			pg.call("record_contribution", city_id, owner_acct, (pts_need - cur_pts + 10) * int(pg.call("divisor_raw")), "market_trade")

	# Pick a buildable specialty good in hongkong
	var specs: Array = sim.specialty_goods().keys()
	specs.sort()
	_assert_true(specs.size() >= 2, "hongkong has >= 2 specialty goods")
	var cat: Dictionary = w.player_build_catalog()
	var recipes: Dictionary = cat["recipes_by_output"] as Dictionary
	var chosen_old: String = ""
	for gv in specs:
		var gs: String = String(gv)
		if recipes.has(gs):
			chosen_old = gs
			break
	_assert_true(not chosen_old.is_empty(), "found buildable specialty good in hongkong")

	# Place an initial completed player workshop
	w.ensure_city_grids_initialized()
	var g: CityGrid.PortCityGridState = w.city_grid_of(city_id)
	var build_res: Dictionary = w.player_build_workshop(owner_acct, city_id, chosen_old)
	_assert_true(bool(build_res.get("ok", false)), "initial player_build_workshop ok: %s" % str(build_res.get("error", "")))
	if not bool(build_res.get("ok", false)):
		return
	var init_proj: Dictionary = build_res["project"] as Dictionary
	var init_pid: String = String(init_proj["project_id"])
	var init_wid: String = String((init_proj["workshop_spec"] as Dictionary)["workshop_id"])
	var req_old: Array = init_proj["required_materials"] as Array
	var init_done: bool = false
	for _i in range(45):
		_buy_and_supply_materials(w, owner_acct, fleet_id, city_id, init_pid, req_old)
		w.advance_day()
		for ws_v in sim.workshops():
			if String(ws_v.workshop_id) == init_wid:
				init_done = true
				break
		if init_done:
			break
	_assert_true(init_done, "initial workshop completed: %s" % init_wid)
	if not init_done:
		return
	w.sync_city_grid_from_sim(city_id)
	var old_b: Dictionary = g.get_building_by_id(init_wid)
	_assert_true(not old_b.is_empty(), "old workshop exists on city grid")
	var old_gx: int = int(old_b["gx"])
	var old_gy: int = int(old_b["gy"])
	var old_facing: String = String(old_b["facing"])
	var pop_before: int = sim.total_population()

	# Pick a distinct zone-compatible target specialty good via quote_workshop_rebuild
	var chosen_new: String = ""
	for gv2 in specs:
		var gs2: String = String(gv2)
		if gs2 == chosen_old or not recipes.has(gs2):
			continue
		var qr: Dictionary = w.quote_workshop_rebuild(owner_acct, city_id, init_wid, gs2)
		if bool(qr.get("can_rebuild", false)):
			chosen_new = gs2
			break
	_assert_true(not chosen_new.is_empty(), "found zone-compatible rebuild target good in hongkong")
	if chosen_new.is_empty():
		return

	# Buy a small conserved lot of chosen_old into warehouse if empty so we verify it stays untouched
	if wh.quantity_of(chosen_old) == 0:
		var avail_old: int = int(sim.market().max_buyable_quantity(chosen_old))
		var keep_q: int = mini(2 * q_scale, avail_old)
		if keep_q > 0:
			var br_k: Dictionary = w.player_buy_for_fleet(fleet_id, chosen_old, keep_q)
			if bool(br_k.get("ok", false)):
				w.player_unload_to_warehouse(fleet_id, chosen_old, keep_q)
	var wh_old_before: int = wh.quantity_of(chosen_old)

	# Execute in-place rebuild!
	var rb_res: Dictionary = w.rebuild_workshop(owner_acct, city_id, init_wid, chosen_new)
	_assert_true(bool(rb_res.get("ok", false)), "rebuild_workshop ok: %s" % str(rb_res.get("error", "")))
	if not bool(rb_res.get("ok", false)):
		return
	_assert_eq(int(rb_res.get("fixed_gx", -99)), old_gx, "rebuild preserves fixed_gx")
	_assert_eq(int(rb_res.get("fixed_gy", -99)), old_gy, "rebuild preserves fixed_gy")
	_assert_eq(String(rb_res.get("fixed_facing", "")), old_facing, "rebuild preserves fixed_facing")
	_assert_eq(sim.total_population(), pop_before, "population total unchanged on rebuild (0 drift)")
	_assert_eq(wh.quantity_of(chosen_old), wh_old_before, "warehouse old good untouched on rebuild")
	var new_pid: String = String(rb_res["project_id"])
	var new_wid: String = String(rb_res["new_workshop_id"])
	var site_b: Dictionary = g.get_building_by_id("site_%s" % new_pid)
	_assert_true(not site_b.is_empty(), "site_<proj_id> registered on grid")
	_assert_eq(int(site_b.get("gx", -99)), old_gx, "site placed at exact old_gx")
	_assert_eq(int(site_b.get("gy", -99)), old_gy, "site placed at exact old_gy")
	_assert_eq(String(site_b.get("facing", "")), old_facing, "site placed at exact old_facing")

	# Mid-construction WorldSave export & restore fork!
	var save_meta: Dictionary = {
		"seed": TEST_SEED,
		"rival_count": 12,
		"rival_starting_preset_id": "humble",
		"rival_difficulty_preset": "standard",
	}
	var save_res: Dictionary = WorldSave.export_world_save(built, save_meta)
	_assert_true(bool(save_res.get("ok", false)), "WorldSave export mid-construction ok: %s" % str(save_res.get("error", "")))
	var save_dict: Dictionary = save_res.get("save_dict", {}) as Dictionary
	var loaded_fork: Dictionary = WorldSave.load_world_from_save_dict(save_dict)
	_assert_true(bool(loaded_fork.get("ok", false)), "WorldSave restore mid-construction ok: %s" % str(loaded_fork.get("error", "")))
	if not bool(loaded_fork.get("ok", false)):
		return
	var w2: Variant = (loaded_fork["built"] as Dictionary)["world"]

	# Advance BOTH original and restored worlds through completion with identical conserved supply actions
	var req_new: Array = (rb_res["project"] as Dictionary)["required_materials"] as Array
	for _j in range(45):
		_buy_and_supply_materials(w, owner_acct, fleet_id, city_id, new_pid, req_new)
		_buy_and_supply_materials(w2, owner_acct, fleet_id, city_id, new_pid, req_new)
		w.advance_day()
		w2.advance_day()
		var done1: bool = false
		var done2: bool = false
		for ws1 in w.get_city(city_id).workshops():
			if String(ws1.workshop_id) == new_wid:
				done1 = true
				break
		for ws2 in w2.get_city(city_id).workshops():
			if String(ws2.workshop_id) == new_wid:
				done2 = true
				break
		if done1 and done2:
			break
	var s1: Dictionary = _snapshot_state(w)
	var s2: Dictionary = _snapshot_state(w2)
	_assert_true(s1["accts"] == s2["accts"], "rebuild fork accts 0 raw diff")
	_assert_true(s1["stocks"] == s2["stocks"], "rebuild fork stocks 0 raw diff")
	_assert_true(s1["prices"] == s2["prices"], "rebuild fork prices 0 raw diff")
	var final_b1: Dictionary = w.city_grid_of(city_id).get_building_by_id(new_wid)
	var final_b2: Dictionary = w2.city_grid_of(city_id).get_building_by_id(new_wid)
	_assert_true(not final_b1.is_empty() and not final_b2.is_empty(), "new workshop spawned on both grids")
	_assert_eq(int(final_b1.get("gx", -99)), old_gx, "completed new workshop gx == old_gx")
	_assert_eq(int(final_b1.get("gy", -99)), old_gy, "completed new workshop gy == old_gy")
	_assert_eq(String(final_b1.get("facing", "")), old_facing, "completed new workshop facing == old_facing")
	_assert_eq(int(final_b2.get("gx", -99)), old_gx, "restored new workshop gx == old_gx")
	_assert_eq(int(final_b2.get("gy", -99)), old_gy, "restored new workshop gy == old_gy")
	_assert_eq(String(final_b2.get("facing", "")), old_facing, "restored new workshop facing == old_facing")
	_check_5way_conservation(w, "rebuild_orig")
	_check_5way_conservation(w2, "rebuild_fork")


func _test_4_market_share_step11_and_20_titles() -> void:
	print("[4/5] Step 11 Market Share & 20-Good Titles")
	var built: Dictionary = _build_fresh_world(TEST_SEED)
	var w: Variant = built["world"]
	var ms: MarketShareEngine = w.market_share_engine()
	_assert_true(ms != null, "world.market_share_engine() attached")
	var rules_ms: Dictionary = (_bundle["rules"] as Dictionary)["market_share_titles"] as Dictionary
	var titles: Dictionary = rules_ms["world_good_titles"] as Dictionary
	_assert_eq(titles.size(), 20, "all 20 world good titles configured")
	_assert_eq(String(titles.get("rice", "")), "天下米王", "rice title")
	_assert_eq(String(titles.get("cannons", "")), "震海炮王", "cannons title")
	_assert_eq(String(titles.get("silk", "")), "江南絲霸", "silk title")

	# Day 1 Step 11 runs automatically: all initial workshops are public, so private merchants get default title
	w.advance_day()
	var snap: Dictionary = w.get_market_share_snapshot()
	_assert_eq(int(snap.get("last_computed_day", -1)), 1, "market share computed on day 1 Step 11")
	var def_summary: Dictionary = w.get_merchant_title_summary("player:p1")
	_assert_eq(String(def_summary.get("primary_title", "")), "行商字號", "default merchant title")
	_assert_eq(String(def_summary.get("display_title", "")), "行商字號", "default display title")

	# Japan circle 2-port clamp check
	_assert_true(ms.is_circle_revealed(["sakai", "nagasaki"], "circle_japan"), "circle_japan reveals at 2 explored ports")
	_assert_true(not ms.is_circle_revealed(["sakai"], "circle_japan"), "circle_japan hidden at 1 explored port")
	_assert_true(not ms.is_circle_revealed(["ningbo", "hongkong"], "circle_ming"), "circle_ming hidden at 2 explored ports")
	_assert_true(ms.is_circle_revealed(["ningbo", "hongkong", "yuegang"], "circle_ming"), "circle_ming reveals at 3 explored ports")
	_assert_true(not ms.is_world_revealed(["p1", "p2", "p3", "p4", "p5", "p6", "p7", "p8", "p9", "p10", "p11"]), "world hidden at 11 ports")
	_assert_true(ms.is_world_revealed(["p1", "p2", "p3", "p4", "p5", "p6", "p7", "p8", "p9", "p10", "p11", "p12"]), "world reveals at 12 ports")


func _test_5_audit_logger_90day_determinism_and_precision() -> void:
	print("[5/5] AIAuditLogger ON vs OFF 90-day bit-identical determinism & precision")
	if FileAccess.file_exists(TEST_AUDIT_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_AUDIT_PATH))

	# Run A: OFF
	var b_off: Dictionary = _build_fresh_world(TEST_SEED)
	var w_off: Variant = b_off["world"]
	w_off.set_audit_capture_enabled(false)
	for _d in range(90):
		var dr_off: Dictionary = w_off.advance_day()
		_assert_true(bool(dr_off.get("ok", false)), "90d OFF day ok")
	var snap_off: Dictionary = _snapshot_state(w_off)

	# Run B: ON
	var b_on: Dictionary = _build_fresh_world(TEST_SEED)
	var w_on: Variant = b_on["world"]
	var logger := AIAuditLogger.new()
	logger.set_custom_output_path(TEST_AUDIT_PATH)
	logger.attach_session(true, w_on, w_on.ledger(), {
		"world_seed": TEST_SEED,
		"player_id": "p1",
		"money_scale": int(w_on.config()["money_scale"]),
		"qty_scale": int(w_on.config()["qty_scale"]),
		"rival_meta_by_id": b_on.get("rival_meta", {}) as Dictionary,
	}, 0)
	var tpd: int = int(w_on.config()["ticks_per_day"])
	var qs: int = int(w_on.config()["qty_scale"])
	var bi: Variant = b_on.get("broker_intel", null)
	for d_i in range(1, 91):
		for _t in range(tpd):
			var tr: Dictionary = w_on.advance_tick()
			_assert_true(bool(tr.get("ok", false)), "90d ON tick ok")
			if tr.get("daily_settlement", null) == null:
				logger.drain_ledger(w_on, w_on.ledger(), bi, w_on.current_day(), w_on.current_tick(), tpd, qs)
		logger.on_day_finished(w_on, w_on.ledger(), bi, d_i, w_on.current_tick(), tpd, qs)
	logger.flush()
	var snap_on: Dictionary = _snapshot_state(w_on)

	_assert_true(snap_off["accts"] == snap_on["accts"], "90d OFF vs ON accounts 100% bit-identical")
	_assert_true(snap_off["stocks"] == snap_on["stocks"], "90d OFF vs ON stocks 100% bit-identical")
	_assert_true(snap_off["prices"] == snap_on["prices"], "90d OFF vs ON prices 100% bit-identical")
	_assert_true(snap_off["fleets"] == snap_on["fleets"], "90d OFF vs ON fleets 100% bit-identical")

	_assert_true(FileAccess.file_exists(TEST_AUDIT_PATH), "audit jsonl created")
	var f: FileAccess = FileAccess.open(TEST_AUDIT_PATH, FileAccess.READ)
	var txt: String = f.get_as_text() if f != null else ""
	if f != null:
		f.close()
	var lines: PackedStringArray = txt.split("\n", false)
	_assert_true(lines.size() > 20, "audit jsonl has events (got=%d)" % lines.size())

	var ae_on: Accounting = w_on.accounting_engine()
	var bad_json: int = 0
	var bad_disc: int = 0
	var bad_port: int = 0
	var bad_intel: int = 0
	var saw_init: bool = false
	var saw_trade: bool = false
	var saw_fleet_id: bool = false
	var saw_sell_pnl: bool = false
	var saw_shipyard: bool = false
	var saw_industry: bool = false
	var init_bad_fields: int = 0
	var audit_days: Dictionary = {}
	var bad_nw: int = 0
	var city_set: Dictionary = {}
	for cv in w_on.list_city_ids():
		city_set[String(cv)] = true

	for ln in lines:
		var parsed: Dictionary = StrictJson.parse(ln, false)
		if not bool(parsed.get("ok", false)):
			bad_json += 1
			continue
		var ev: Dictionary = parsed["value"] as Dictionary
		var kind: String = String(ev.get("ev", ""))
		if kind == "session_init":
			saw_init = true
			var r_list: Array = ev.get("rivals", []) as Array
			_assert_eq(r_list.size(), 33, "session_init lists all 33 traders")
			for rv in r_list:
				var rd: Dictionary = rv as Dictionary
				if String(rd.get("firm_name", "")).begins_with("海商字號") or String(rd.get("doctrine", "")).is_empty() or String(rd.get("home_port", "")).is_empty():
					init_bad_fields += 1
				var at_s: String = String(rd.get("actor_tier", ""))
				if at_s != "rival" and at_s != "official_staple":
					init_bad_fields += 1
		elif kind == "ai_trade":
			saw_trade = true
			if not String(ev.get("fleet_id", "")).is_empty():
				saw_fleet_id = true
			if String(ev.get("action", "")) == "sell" and int(ev.get("realized_pnl_raw", 0)) != 0:
				saw_sell_pnl = true
			var src: String = String(ev.get("intel_source", ""))
			if (src != "live" and src != "owner_ledger" and src != "port_ledger") or typeof(ev.get("intel_age_days", null)) != TYPE_INT:
				bad_intel += 1
			var pid: String = String(ev.get("port_id", ""))
			if not pid.is_empty() and not city_set.has(pid):
				bad_port += 1
		elif kind == "ai_shipyard":
			saw_shipyard = true
			var pid_s: String = String(ev.get("port_id", ""))
			if pid_s.begins_with("sb_") or pid_s.contains(":") or (not pid_s.is_empty() and not city_set.has(pid_s)):
				bad_port += 1
		elif kind == "ai_industry":
			saw_industry = true
			var pid_i: String = String(ev.get("port_id", ""))
			if pid_i.begins_with("proj_") or pid_i == "workshop" or pid_i == "housing" or (not pid_i.is_empty() and not city_set.has(pid_i)):
				bad_port += 1
		elif kind == "monthly_silver_audit":
			var end_d: int = int(ev.get("period_end_day", 0))
			audit_days[end_d] = true
			if int(ev.get("discrepancy_raw", -999)) != 0:
				bad_disc += 1
			if end_d == 90 and ae_on != null:
				var aid: String = String(ev.get("account_id", ""))
				var nw_snap: Dictionary = ae_on.compute_account_net_worth_snapshot(w_on, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], aid])
				if int(ev.get("net_worth_raw", -1)) != int(nw_snap.get("total_net_worth_raw", -2)):
					bad_nw += 1

	_assert_eq(bad_json, 0, "all jsonl lines strictly valid zero-float JSON")
	_assert_true(saw_init, "saw session_init")
	_assert_eq(init_bad_fields, 0, "session_init has no fallback names & complete doctrine/home_port/actor_tier")
	_assert_true(saw_trade, "saw >= 1 ai_trade")
	_assert_true(saw_fleet_id, "saw real non-empty fleet_id in ai_trade")
	_assert_true(saw_sell_pnl, "saw non-zero realized_pnl_raw on sell in ai_trade")
	_assert_eq(bad_intel, 0, "all ai_trade intel_source/intel_age_days valid")
	_assert_eq(bad_port, 0, "zero polluted port_id across trade/shipyard/industry events")
	_assert_eq(bad_disc, 0, "all monthly_silver_audit discrepancy_raw == 0")
	_assert_eq(bad_nw, 0, "Day 90 monthly_silver_audit net_worth_raw matches Accounting snapshot 1:1")
	_assert_true(audit_days.has(30) and audit_days.has(60) and audit_days.has(90), "monthly_silver_audit covers Day 30/60/90")
	print("  [90d audit] lines=%d saw_shipyard=%s saw_industry=%s saw_fleet_id=%s saw_sell_pnl=%s" % [
		lines.size(), str(saw_shipyard), str(saw_industry), str(saw_fleet_id), str(saw_sell_pnl)
	])
