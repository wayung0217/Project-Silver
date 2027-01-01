extends SceneTree
## G43-P2 5 年宏觀經濟物價地板與 12-AI 複利平衡專項回歸測試（Godot 端 1:1 驗證）：
##   1. 三檔艦隊上限（3/4、4/5、10/12）、steady 實業上限（1/2、單城 2 工坊、班輪 1/2）與 intel_relay_enabled=false。
##   2. city_expansion price_floor_* 7 項參數載入、貼地止血穿透 56d 寬限期與 0.68x 防乒乓重啟。
##   3. ai_audit_logger._resolve_intel_provenance 與 TraderAI._resolve_audit_intel_meta 跨港遠端情報歸因（禁假 live）。
##   4. WorldSave 存讀檔 bit-exact SHA-256 一致性與 10 天守恆誤差 0 raw。

const GameSession = preload("res://ui/services/game_session.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const TraderAI = preload("res://core/shipping/trader_ai.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const AIAuditLogger = preload("res://ui/services/ai_audit_logger.gd")

var _started: bool = false
var _suites_done: int = 0
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G43-P2-FAIL] " + msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%s expected=%s)" % [msg, str(actual), str(expected)])


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	call_deferred("_run_all")
	return false


func _run_all() -> void:
	_suites_done = 0
	_test_1_config_tiers_and_price_floor_params()
	_test_2_price_floor_stop_bleed_and_reopen_guard()
	_test_3_remote_intel_audit_attribution()
	_test_4_saveload_parity_and_10day_conservation()
	if _suites_done == 4 and _failures.is_empty():
		print("[PASS] g43_p2_economy_and_ai_balance_smoke (all 4 suites OK)")
		quit(0)
	else:
		printerr("[FAIL] g43_p2_economy_and_ai_balance_smoke suites_done=%d/4 failures=%d" % [_suites_done, _failures.size()])
		quit(1)


func _test_1_config_tiers_and_price_floor_params() -> void:
	var expected_tf: Dictionary = {
		"relaxed": [3, 4, 2, 54, 66],
		"standard": [4, 5, 3, 42, 54],
		"cutthroat": [10, 12, 4, 8, 14],
	}
	for pid_v in expected_tf:
		var pid: String = String(pid_v)
		var exp: Array = expected_tf[pid_v] as Array
		var res: Dictionary = WorldBuilder.load_and_build_world("res://../data", {
			"seed_override": 42,
			"rival_count": 4,
			"rival_difficulty_preset": pid,
		})
		_assert_true(bool(res.get("ok", false)), "build ok for %s" % pid)
		if not bool(res.get("ok", false)):
			continue
		var w = (res["built"] as Dictionary)["world"]
		var rfe: Object = w.rival_fleet_evolver()
		var tf: Dictionary = rfe.call("resolved_trade_fleet_profile") as Dictionary
		_assert_eq(int(tf.get("max_fleets_general", -1)), int(exp[0]), "%s max_fleets_general" % pid)
		_assert_eq(int(tf.get("max_fleets_wealthy", -1)), int(exp[1]), "%s max_fleets_wealthy" % pid)
		_assert_eq(int(tf.get("max_ships_per_fleet", -1)), int(exp[2]), "%s max_ships_per_fleet" % pid)
		_assert_eq(int(tf.get("port_dwell_min_ticks", -1)), int(exp[3]), "%s port_dwell_min_ticks" % pid)
		_assert_eq(int(tf.get("port_dwell_max_ticks", -1)), int(exp[4]), "%s port_dwell_max_ticks" % pid)
		if pid == "standard":
			_assert_eq(int(tf.get("fleet_review_interval_days", -1)), 70, "standard fleet_review_interval_days")
			_assert_eq(int(tf.get("surplus_req_bps", -1)), 17000, "standard surplus_req_bps")
			_assert_eq(int(tf.get("new_fleet_cooldown_days", -1)), 75, "standard new_fleet_cooldown_days")
			var rtd: Object = w.rival_tycoon_director()
			var ind: Dictionary = rtd.call("resolved_industry_profile") as Dictionary
			_assert_eq(int(ind.get("industrial_review_interval_days", -1)), 75, "steady industrial_review_interval_days")
			_assert_eq(int(ind.get("max_warehouses_general", -1)), 2, "steady max_warehouses_general")
			_assert_eq(int(ind.get("max_warehouses_wealthy", -1)), 4, "steady max_warehouses_wealthy")
			_assert_eq(int(ind.get("greenfield_max_workshops_per_city", -1)), 1, "steady greenfield_max_workshops_per_city")
			_assert_eq(int(ind.get("max_industrial_liner_fleets_general", -1)), 1, "steady max_industrial_liner_fleets_general")
			_assert_eq(int(ind.get("max_industrial_liner_fleets_wealthy", -1)), 2, "steady max_industrial_liner_fleets_wealthy")
			var os_svc: Object = w.official_staple_service()
			_assert_eq(bool(os_svc.get("_intel_relay_enabled")), false, "official_staple intel_relay_enabled false")
			var ce: Object = w.city_expansion_handler()
			var ce_cfg: Dictionary = ce.call("config") as Dictionary
			_assert_eq(bool(ce_cfg.get("price_floor_stop_bleed_enabled", false)), true, "price_floor_stop_bleed_enabled")
			_assert_eq(BigFrac.cmp(ce_cfg["price_floor_stop_bleed_ratio_of_base"] as Array, BigFrac.make_ints(30, 100)), 0, "ratio 0.30")
			_assert_eq(int(ce_cfg.get("price_floor_stop_bleed_days_trigger", -1)), 21, "days_trigger 21")
			_assert_eq(BigFrac.cmp(ce_cfg["price_floor_stop_bleed_min_stock_days"] as Array, BigFrac.from_int(16)), 0, "min_stock_days 16")
			_assert_eq(int(ce_cfg.get("price_floor_stop_bleed_grace_days", -1)), 7, "grace_days 7")
			_assert_eq(int(ce_cfg.get("price_floor_stop_bleed_cooldown_days", -1)), 7, "cooldown_days 7")
			_assert_eq(BigFrac.cmp(ce_cfg["price_floor_reopen_min_price_ratio_of_base"] as Array, BigFrac.make_ints(58, 100)), 0, "reopen_min 0.58")
	_suites_done += 1


func _test_2_price_floor_stop_bleed_and_reopen_guard() -> void:
	var res: Dictionary = WorldBuilder.load_and_build_world("res://../data", {
		"seed_override": 42,
		"rival_count": 4,
	})
	_assert_true(bool(res.get("ok", false)), "build ok for stop-bleed")
	var w = (res["built"] as Dictionary)["world"]
	var ce = w.city_expansion_handler()
	var city = w.get_city("hongkong")
	var gid: String = "salt"
	var q_scale: int = int(city.config()["qty_scale"])
	var cwh = city.city_warehouse()
	cwh.deposit_unit_money(gid, 5000 * q_scale, 100)
	var px_if: PackedInt64Array = city.market().current_price(gid)
	var px_bf: Array = BigFrac.from_int_frac(px_if)
	var base_bf: Array = BigFrac.from_int_frac(city.market().price_model.base_price_of(gid))
	_assert_true(BigFrac.cmp(px_bf, BigFrac.mul(base_bf, BigFrac.make_ints(30, 100))) <= 0, "salt depressed <= 0.30x")

	var day_now: int = 30
	ce._group_loss_history["hongkong"] = {gid: []}
	var sig_arr: Array = []
	for d in range(day_now - 20, day_now + 1):
		sig_arr.append({
			"day_index": d,
			"price": px_bf,
			"band": city.market().current_band(gid),
		})
	ce._good_signal_history["hongkong"] = {gid: sig_arr}
	var ext_views: Dictionary = {}
	for tg_v in city.tracked_goods():
		ext_views[String(tg_v)] = {
			"has_consumer_intel": true,
			"consumer_ports": 1,
			"consumer_shortage_ports": 1,
			"consumer_shortage_ratio": BigFrac.from_int(1),
			"consumer_weighted_avg_price": BigFrac.mul(base_bf, BigFrac.from_int(2)),
			"consumer_is_shortage": true,
			"has_producer_intel": false,
			"producer_ports": 0,
			"producer_glut_ports": 0,
			"producer_glut_ratio": BigFrac.zero(),
			"producer_is_glutted": false,
			"producer_all_band0_critical": false,
		}
	# G43-P5 預設 loss_window_days=14 < days_trigger=21，常規視窗下不得提早貼地降檔
	ce._run_step9_1_capacity_step_down(city, day_now, ext_views)
	var max_ratio_def: Array = BigFrac.zero()
	for ws_def_v in city.workshops():
		if ws_def_v.is_city_owned() and ws_def_v.output_good_id == gid:
			if BigFrac.cmp(ws_def_v.effective_capacity_ratio(), max_ratio_def) > 0:
				max_ratio_def = ws_def_v.effective_capacity_ratio()
	_assert_eq(BigFrac.cmp(max_ratio_def, BigFrac.from_int(1)), 0, "default 14d window suppresses 21d floor trigger")

	# 測試本地放寬觀察視窗至 21 天，以驗證 21 天貼地止血降檔與 0.58x 重啟防乒乓機制本身
	var orig_loss_win: int = int(ce._config["loss_window_days"])
	ce._config["loss_window_days"] = 21
	ce._run_step9_1_capacity_step_down(city, day_now, ext_views)
	ce._config["loss_window_days"] = orig_loss_win
	var max_ratio_after: Array = BigFrac.zero()
	for ws_v in city.workshops():
		if ws_v.is_city_owned() and ws_v.output_good_id == gid:
			if BigFrac.cmp(ws_v.effective_capacity_ratio(), max_ratio_after) > 0:
				max_ratio_after = ws_v.effective_capacity_ratio()
	_assert_eq(BigFrac.cmp(max_ratio_after, BigFrac.make_ints(4, 5)), 0, "price floor steps down to 0.8 inside 56d grace")

	# 測試重啟護欄：價格低於 0.58x（非 BAND_0_CRITICAL）時不得回升至 1.0
	while city.market().current_band(gid) == Pricing.BAND_4_GLUT and cwh.quantity_of(gid) > 5 * q_scale:
		cwh.withdraw(gid, 5 * q_scale)
	while BigFrac.cmp(BigFrac.from_int_frac(city.market().current_price(gid)), BigFrac.mul(base_bf, BigFrac.make_ints(58, 100))) >= 0 and cwh.quantity_of(gid) < 5000 * q_scale:
		cwh.deposit_unit_money(gid, 5 * q_scale, 100)
	var band_re: int = city.market().current_band(gid)
	var px_re: Array = BigFrac.from_int_frac(city.market().current_price(gid))
	if band_re != Pricing.BAND_4_GLUT and band_re != Pricing.BAND_0_CRITICAL and BigFrac.cmp(px_re, BigFrac.mul(base_bf, BigFrac.make_ints(58, 100))) < 0:
		ce._run_step9_2_capacity_step_up(city, day_now + 30, ext_views)
		var max_ratio_re: Array = BigFrac.zero()
		for ws_v2 in city.workshops():
			if ws_v2.is_city_owned() and ws_v2.output_good_id == gid:
				if BigFrac.cmp(ws_v2.effective_capacity_ratio(), max_ratio_re) > 0:
					max_ratio_re = ws_v2.effective_capacity_ratio()
		_assert_eq(BigFrac.cmp(max_ratio_re, BigFrac.make_ints(4, 5)), 0, "reopen blocked below 0.58x")
	_suites_done += 1


func _test_3_remote_intel_audit_attribution() -> void:
	var sess := GameSession.new()
	var sr: Dictionary = sess.start_new_game(42, {
		"home_port_id": "hongkong",
		"starting_cash": "20000",
		"ship_type_id": "niaochuan",
		"rival_count": 4,
		"rival_difficulty_preset": "standard",
	})
	_assert_true(bool(sr.get("ok", false)), "GameSession start ok")
	var w = sess.world()
	var rfe: Object = w.rival_fleet_evolver()
	var tid: String = String((rfe.call("active_rival_ids") as Array)[0])
	var acct_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], tid]
	var fl: Fleet.FleetInstance = null
	for fl_v in w.fleet_registry().list_fleets():
		var cand: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if cand.owner_account_ref.size() >= 2 and String(cand.owner_account_ref[1]) == tid:
			fl = cand
			break
	_assert_true(fl != null, "found rival fleet")
	if fl == null:
		return
	var orig_pid: String = String(fl.current_port_id)
	var far_pid: String = "nagasaki" if orig_pid != "nagasaki" else "batavia"
	var tai: TraderAI = w.trader_ai_handler() as TraderAI
	var ih = w.intel_sync_hook()
	# 無駐船、無商棧且清空遠端港情報簿時，必須標記為 unknown_fallback（禁假 live）
	var meta_miss: Dictionary = tai._resolve_audit_intel_meta(w, fl, orig_pid, far_pid, 240, 24)
	_assert_true(String(meta_miss.get("intel_source", "")) != "live", "remote target without presence must not be live")
	_assert_eq(String(meta_miss.get("target_port_id", "")), far_pid, "target_port_id preserved")

	# 驗證 ai_audit_logger._resolve_intel_provenance 亦檢核 target_port_id 而非只看本港
	var logger := AIAuditLogger.new()
	var prov_miss: Dictionary = logger._resolve_intel_provenance(w, ih, tid, orig_pid, 240, 24, far_pid)
	_assert_true(String(prov_miss.get("source", "")) != "live", "audit logger remote provenance must not be fake live")

	# 若本港有駐船，則遠端港在無快照下仍不可為 live；有 owner_ledger 快照則須回報 owner_ledger
	var o_snap := TraderIntel.CityMarketIntel.new()
	o_snap.city_id = far_pid
	o_snap.observed_tick = 120
	o_snap.is_unknown_fallback = false
	var bi_key: String = ih.owner_book_key(acct_ref)
	if not ih._owner_ledgers.has(bi_key):
		ih._owner_ledgers[bi_key] = {}
	(ih._owner_ledgers[bi_key] as Dictionary)[far_pid] = o_snap
	var meta_own: Dictionary = tai._resolve_audit_intel_meta(w, fl, orig_pid, far_pid, 240, 24)
	_assert_eq(String(meta_own.get("intel_source", "")), "owner_ledger", "owner_ledger detected")
	_assert_eq(int(meta_own.get("intel_age_days", -1)), 5, "intel age 5 days")
	_suites_done += 1


func _test_4_saveload_parity_and_10day_conservation() -> void:
	var sess := GameSession.new()
	var sr: Dictionary = sess.start_new_game(20261228, {
		"home_port_id": "hongkong",
		"starting_cash": "20000",
		"ship_type_id": "niaochuan",
		"rival_count": 12,
		"rival_difficulty_preset": "standard",
		"mirror_player_start": true,
	})
	_assert_true(bool(sr.get("ok", false)), "GameSession 12-AI start ok")
	for _i in range(10):
		sess.step_day()
	var w = sess.world()
	var integ: Dictionary = WorldSave.verify_world_integrity(w)
	_assert_true(bool(integ.get("ok", false)), "10-day WorldSave integrity ok: %s" % String(integ.get("warning_zh", "")))
	var mc: Dictionary = sess.ledger().verify_conservation(Ledger.NO_VALUE, true)
	_assert_eq(int(mc.get("imbalance_raw", -1)), 0, "10-day full replay silver imbalance == 0")

	var exp_res: Dictionary = sess.export_session_save_dict("g43_p2_test")
	_assert_true(bool(exp_res.get("ok", false)), "export save ok")
	var json_txt: String = String(exp_res["json_text"])
	var sess2 := GameSession.new()
	var load_res: Dictionary = sess2.load_session_from_json(json_txt)
	_assert_true(bool(load_res.get("ok", false)), "load save ok")
	var exp_res2: Dictionary = sess2.export_session_save_dict("g43_p2_test")
	_assert_true(bool(exp_res2.get("ok", false)), "re-export save ok")
	var h1: String = json_txt.sha256_text()
	var h2: String = String(exp_res2["json_text"]).sha256_text()
	_assert_eq(h1, h2, "WorldSave bit-exact SHA-256 roundtrip parity")
	_suites_done += 1
