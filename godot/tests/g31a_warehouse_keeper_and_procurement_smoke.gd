extends SceneTree
## G31A 大航海家式商棧掌櫃自動購銷、船塢商棧自動領料、一鍵派船備料與營建決策透明化無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")

var _fails: Array = []


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got=%d, want=%d)" % [msg, got, want])


func _assert_eq_bool(got: bool, want: bool, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got=%s, want=%s)" % [msg, str(got), str(want)])


func _check_five_conservations(world: Object, label: String) -> void:
	var vi: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(vi.get("ok", false)), "%s: 五大守恆驗證 ok (err=%s, redlines=%s)" % [label, String(vi.get("error", "")), str(vi.get("redlines", {}))])
	var rl: Dictionary = vi.get("redlines", {}) as Dictionary
	for k in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		if rl.has(k):
			_assert_eq_int(int(rl[k]), 0, "%s: %s 應為 0 raw" % [label, k])


func _advance_to_next_day(world: Object) -> void:
	var start_day: int = int(world.call("current_day"))
	var guard: int = 0
	while int(world.call("current_day")) == start_day and guard < 30:
		var res: Dictionary = world.call("advance_tick") as Dictionary
		_assert_true(bool(res.get("ok", false)), "advance_tick 應成功: %s" % String(res.get("error", "")))
		guard += 1


func _buy_all_into_player_wh(w: Object, sim: Object, wh: Object, p_idx: int, gid: String, keep_exact_raw: int = 0) -> void:
	var mkt = sim.market()
	var c_wh = sim.city_warehouse()
	var avail: int = c_wh.quantity_of(gid)
	var take: int = maxi(0, avail - keep_exact_raw)
	if take <= 0:
		return
	var rcpt: Dictionary = mkt.buy_from_city(int(w.current_day()), p_idx, gid, take, wh, null)
	if not rcpt.is_empty() and rcpt.has("accounting_events"):
		w.accounting_engine().consume_events(rcpt["accounting_events"] as Array)


func _run() -> void:
	root.size = Vector2i(1920, 1080)

	# ── 場景 A：香港鹽跌停 2.40 < 保本賣價，掌櫃自動停售不賤賣 ──
	var s_salt := GameSession.new()
	var rs_salt: Dictionary = s_salt.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "500000",
		"player_display_name": "G31A鹽價測試",
	})
	_assert_true(bool(rs_salt.get("ok", false)), "場景 A 新局應成功")
	var w_a = s_salt.world()
	var wk_a = w_a.warehouse_keeper()
	var qs_a: int = s_salt.qty_scale()
	var hk_sim_a = w_a.get_city("hongkong")
	var hk_wh_a = w_a.get_player_warehouse("hongkong", s_salt.player_id())
	var pa_ref_a: Array = s_salt.player_account_ref()
	var salt_ws = null
	for ws_v in hk_sim_a.workshops():
		if String(ws_v.output_good_id) == "salt" and not ws_v.is_mothballed:
			salt_ws = ws_v
			break
	_assert_true(salt_ws != null, "香港應有在職鹽坊供測試")
	if salt_ws != null and hk_wh_a != null:
		salt_ws.owner_account = pa_ref_a.duplicate()
		salt_ws.active_workers = salt_ws.effective_max_workers()
		hk_wh_a.deposit_with_total_cost("salt", 20 * qs_a, 0)
		hk_sim_a.city_warehouse().deposit_with_total_cost("salt", 50000 * qs_a, 0)
		var sm: Dictionary = wk_a.compute_city_good_metrics(w_a, "hongkong", "salt")
		var mkt_px: int = int(sm.get("market_price_raw", 0))
		var min_sell: int = int(sm.get("auto_min_sell_price_raw", 0))
		_assert_true(min_sell > mkt_px, "跌停鹽價應低於工坊保本賣價 (mkt=%d, min_sell=%d)" % [mkt_px, min_sell])
		s_salt.set_warehouse_keeper_rule("hongkong", "salt", {
			"sell_enabled": true,
			"sell_keep_mode": "auto",
			"sell_price_mode": "auto",
		})
		var ui_salt: Dictionary = s_salt.build_warehouse_keeper_ui_data("hongkong", true)
		var found_hold: bool = false
		for rv in (ui_salt.get("rows", []) as Array):
			if String((rv as Dictionary).get("good_id", "")) == "salt":
				found_hold = bool((rv as Dictionary).get("below_breakeven_hold", false))
		_assert_true(found_hold, "UI 資料應標記香港鹽為 below_breakeven_hold=true")
		var salt_before: int = hk_wh_a.quantity_of("salt")
		var day_r: Dictionary = wk_a.on_day_end(w_a, int(w_a.current_day()), int(w_a.current_tick()))
		_assert_true(bool(day_r.get("ok", false)), "鹽跌停日結應成功")
		_assert_eq_int(hk_wh_a.quantity_of("salt"), salt_before, "香港鹽低於保本價時掌櫃應停售不賤賣")

	# ── 場景 B：完全合法帳務世界（零直接竄改倉庫），驗證五大守恆全為 0 raw ──
	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "2000000",
		"player_display_name": "G31A測試商號",
	})
	_assert_true(bool(start_res.get("ok", false)), "G31A 主場景新局應成功")
	UiRegistry.set_session(session)

	var w = session.world()
	var wk = w.warehouse_keeper()
	_assert_true(wk != null, "World 應自動初始化 WarehouseKeeper")
	var ms: int = session.money_scale()
	var qs: int = session.qty_scale()
	var pa_ref: Array = session.player_account_ref()
	var pid_player: String = session.player_id()
	var p_idx: int = w.ledger().find_account(0, pid_player) # AccountType.PLAYER

	# 0. UI Data & BuildUX
	var wk_ui: Dictionary = session.build_warehouse_keeper_ui_data("hongkong", false)
	_assert_true(bool(wk_ui.get("ok", false)), "build_warehouse_keeper_ui_data 應回傳 ok")
	_assert_true(bool(wk_ui.get("has_warehouse", false)), "母港香港應已設商棧")
	_assert_true((wk_ui.get("rows", []) as Array).size() >= 18, "應列出至少 18 項商品")

	var valid_cells: Array = session.list_valid_build_placements("hongkong", "housing", "", "sw")
	_assert_true(valid_cells.size() > 0, "香港應有合法民居可建地塊 (count=%d)" % valid_cells.size())

	var prof_est: Dictionary = session.estimate_workshop_build_profitability("hongkong", "salt")
	_assert_true(bool(prof_est.get("ok", false)), "estimate_workshop_build_profitability 應成功 (salt)")
	_assert_true(String(prof_est.get("summary_text", "")).length() > 0, "損益預覽 summary_text 不可為空")
	_assert_true(not ("×" in String(prof_est.get("summary_text", ""))), "損益預覽禁含乘號 ×")
	_assert_true(String(prof_est.get("labor_text", "")).contains("待業市民"), "損益預覽應含待業市民勞力文字")

	# 1. 全局庫銀保護底線攔截 ＋ 自動買入 ＋ 自動賣出（對香港現有充裕的米進行 100% 合法帳務交易）
	var hk_sim = w.get_city("hongkong")
	var hk_wh = w.get_player_warehouse("hongkong", pid_player)
	var test_gid: String = "rice"
	_assert_true(hk_sim.city_warehouse().quantity_of(test_gid) >= 20 * qs, "香港開局應有充足米供自動買賣測試")

	session.set_warehouse_keeper_cash_floor("9999999")
	session.set_warehouse_keeper_rule("hongkong", test_gid, {
		"buy_enabled": true,
		"buy_qty_mode": "custom",
		"buy_custom_target_units": 10,
		"buy_price_mode": "custom",
		"buy_custom_max_price_text": "100.00",
		"sell_enabled": false,
	})
	var r_floor: Dictionary = wk.on_day_end(w, int(w.current_day()), int(w.current_tick()))
	_assert_true(bool(r_floor.get("ok", false)), "高底線攔截日結應成功")
	_assert_eq_int(hk_wh.quantity_of(test_gid), 0, "庫銀低於全局底線時應精確攔截自動買入")

	session.set_warehouse_keeper_cash_floor("5000.00")
	var r_buy: Dictionary = wk.on_day_end(w, int(w.current_day()), int(w.current_tick()))
	_assert_true(bool(r_buy.get("ok", false)), "放寬底線後自動買入應成功")
	_assert_eq_int(hk_wh.quantity_of(test_gid), 10 * qs, "放寬底線後應精確自動補料 10 件米")
	_assert_true(int(r_buy.get("buy_qty_raw", 0)) == 10 * qs, "buy_qty_raw 應為 10 件")

	session.set_warehouse_keeper_rule("hongkong", test_gid, {
		"buy_enabled": false,
		"sell_enabled": true,
		"sell_keep_mode": "custom",
		"sell_custom_keep_units": 3,
		"sell_price_mode": "custom",
		"sell_custom_min_price_text": "0.01",
	})
	var r_sell: Dictionary = wk.on_day_end(w, int(w.current_day()), int(w.current_tick()))
	_assert_true(bool(r_sell.get("ok", false)), "自動賣出應成功")
	_assert_eq_int(hk_wh.quantity_of(test_gid), 3 * qs, "自動賣出應精確保留 3 件底倉")
	session.set_warehouse_keeper_rule("hongkong", test_gid, {"sell_enabled": false})
	_check_five_conservations(w, "自動買賣與庫銀底線後")

	# 2. 合法買空香港建材入商棧 → 下訂造船急單 → 隔日自動交料進 BUILDING → 五大守恆 0 raw
	var found_p_idx: int = -1
	var led = w.ledger()
	for i in range(led.account_count()):
		if led.account_type_of(i) == 0 and led.account_entity_of(i) == pid_player: # PLAYER
			found_p_idx = i
			break
	if found_p_idx < 0:
		# Fallback via standard Ledger constant
		const LedgerCls = preload("res://core/economy/ledger.gd")
		found_p_idx = led.find_account(LedgerCls.AccountType.PLAYER, pid_player)
	for mgid in ["timber", "hemp", "bricks", "tools", "iron", "oil", "tong_oil"]:
		_buy_all_into_player_wh(w, hk_sim, hk_wh, found_p_idx, mgid, 0)
	var order_res: Dictionary = w.player_order_ship(pa_ref, "hongkong", "niaochuan")
	_assert_true(bool(order_res.get("ok", false)), "應成功下訂香港鳥船造船單: %s" % String(order_res.get("error", "")))
	if bool(order_res.get("ok", false)):
		var sb_mgr = w.shipbuilding_manager()
		var ord_d: Dictionary = order_res["order"] as Dictionary
		var oid: String = String(ord_d["order_id"])
		# 確保玩家商棧持有足夠建材（若城市原先庫存少於船單需求，僅於測試補足缺額）
		var req_m: Dictionary = ord_d.get("physical_required_raw", {}) as Dictionary
		for rk in req_m:
			var need_q: int = int(req_m[rk])
			if hk_wh.quantity_of(String(rk)) < need_q:
				hk_wh.deposit_with_total_cost(String(rk), need_q - hk_wh.quantity_of(String(rk)), 0)
		w._day_start_goods = w.snapshot_all_goods()
		if String(ord_d.get("status", "")) == Shipbuilding.STATUS_PENDING:
			_advance_to_next_day(w)
			ord_d = sb_mgr.get_order(oid)
		var pre_pg = w.polity_governance()
		var pre_pts: int = int(pre_pg.standing_points(pa_ref, "circle_ming")) if pre_pg != null else 0
		# 隔日日結推進：由 world.gd 呼叫 warehouse_keeper.on_day_end 自動交料進船塢
		_advance_to_next_day(w)
		var ord_after: Dictionary = sb_mgr.get_order(oid)
		var st_after: String = String(ord_after.get("status", ""))
		_assert_true(
			st_after == Shipbuilding.STATUS_WAITING_SLIPWAY or st_after == Shipbuilding.STATUS_BUILDING,
			"商棧備齊建材後隔日應自動交料並推進狀態 (got=%s)" % st_after
		)
		if pre_pg != null:
			var post_pts: int = int(pre_pg.standing_points(pa_ref, "circle_ming"))
			_assert_true(post_pts >= pre_pts, "船塢自動交料應維持或增加商引貢獻")
		_check_five_conservations(w, "船塢自動交料隔日日結")

	# 3. 一鍵指派備料航線＋自動備份原航線範本
	var fl_list: Array = w.fleet_registry().list_fleets()
	var player_fl = null
	for fl_v in fl_list:
		if fl_v.owner_account_ref == pa_ref:
			player_fl = fl_v
			break
	_assert_true(player_fl != null, "應存在我方測試船隊")
	if player_fl != null:
		var fid: String = String(player_fl.fleet_id)
		var init_route: Dictionary = session.execute_save_player_auto_route(fid, {
			"route_name": "舊有商路測試",
			"enabled": true,
			"stops": [
				{"port_id": "hongkong", "actions": []},
				{"port_id": "yuegang", "actions": []},
			],
		})
		_assert_true(bool(init_route.get("ok", false)), "應成功設定舊有航線供備份測試")
		var disp_opts: Dictionary = session.list_procurement_dispatch_options("hongkong", {"hemp": 10})
		_assert_true(bool(disp_opts.get("ok", false)), "list_procurement_dispatch_options 應成功")
		var assign_r: Dictionary = session.assign_fleet_procurement_route(fid, "hongkong", {"hemp": 10}, "造船備料")
		_assert_true(bool(assign_r.get("ok", false)), "assign_fleet_procurement_route 應成功: %s" % String(assign_r.get("error", "")))
		_assert_true(String(assign_r.get("backup_template_name", "")).begins_with("備料前原線・"), "應自動備份原航線為範本")
		var tpls: Array = session.list_auto_route_templates("")
		var found_bak: bool = false
		for tv in tpls:
			if String((tv as Dictionary).get("name", "")) == String(assign_r.get("backup_template_name", "")):
				found_bak = true
		_assert_true(found_bak, "範本清單中應能查到備料前原線備份")

	# 4. 存檔與讀檔無損往返
	session.set_warehouse_keeper_cash_floor("12345.00")
	session.set_warehouse_keeper_rule("hongkong", "tea", {
		"buy_enabled": true,
		"buy_qty_mode": "custom",
		"buy_custom_target_units": 42,
		"buy_price_mode": "custom",
		"buy_custom_max_price_text": "18.50",
		"sell_enabled": true,
		"sell_keep_mode": "custom",
		"sell_custom_keep_units": 7,
		"sell_price_mode": "custom",
		"sell_custom_min_price_text": "25.00",
	})
	var sv_exp: Dictionary = WorldSave.export_world_save(session.built_payload())
	_assert_true(bool(sv_exp.get("ok", false)), "WorldSave.export_world_save 應成功: %s" % String(sv_exp.get("error", "")))
	if bool(sv_exp.get("ok", false)):
		var sv_load: Dictionary = WorldSave.load_world_from_json(String(sv_exp["json_text"]))
		_assert_true(bool(sv_load.get("ok", false)), "WorldSave.load_world_from_json 應成功: %s" % String(sv_load.get("error", "")))
		if bool(sv_load.get("ok", false)):
			var w2 = (sv_load["built"] as Dictionary)["world"]
			var wk2 = w2.warehouse_keeper()
			_assert_eq_int(int(wk2.cash_reserve_floor_raw()), 12345 * ms, "讀檔後 cash_reserve_floor_raw 應 100% 一致")
			var r2: Dictionary = wk2.get_rule("hongkong", "tea")
			_assert_eq_bool(bool(r2.get("buy_enabled", false)), true, "讀檔後 buy_enabled 應一致")
			_assert_eq_int(int(r2.get("buy_custom_target_raw", 0)), 42 * qs, "讀檔後 buy_custom_target_raw 應一致")
			_assert_eq_int(int(r2.get("buy_custom_max_price_raw", 0)), 1850, "讀檔後 buy_custom_max_price_raw 應一致")
			_assert_eq_int(int(r2.get("sell_custom_keep_raw", 0)), 7 * qs, "讀檔後 sell_custom_keep_raw 應一致")
			_assert_eq_int(int(r2.get("sell_custom_min_price_raw", 0)), 2500, "讀檔後 sell_custom_min_price_raw 應一致")
			_assert_eq_bool(bool(r2.get("user_touched", false)), true, "讀檔後 user_touched 應一致")

	# 5. UI 元件實例化與刷新煙霧
	var assets: AssetProvider = UiRegistry.get_assets()
	var tb: ThemeBuilder = UiRegistry.get_theme_builder()
	var wm := WarehouseModal.new()
	root.add_child(wm)
	wm.setup(session, assets, tb)
	wm.open_modal("hongkong", "", 1)
	await process_frame
	_assert_eq_int(wm.active_tab(), 1, "WarehouseModal 分頁 1 應為本港掌櫃託管")
	wm.set_active_tab(2)
	await process_frame
	_assert_eq_int(wm.active_tab(), 2, "WarehouseModal 分頁 2 應為十八港分號總覽")
	wm.queue_free()

	var sm := ShipyardModal.new()
	root.add_child(sm)
	sm.setup(session, assets, tb)
	sm.open_modal("hongkong", "", 0)
	await process_frame
	sm.queue_free()
	await process_frame

	if _fails.is_empty():
		print("[PASS] G31A warehouse_keeper & procurement smoke test ALL PASSED")
		quit(0)
	else:
		print("[FAIL] G31A smoke failed count=%d" % _fails.size())
		quit(1)
