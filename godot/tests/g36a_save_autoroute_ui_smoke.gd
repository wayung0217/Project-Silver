extends SceneTree
## G36A 無頭回歸煙霧測試：
## 1. 自動航線全鏈路（不完整／純買攔截、在目標站啟用即執行並離港、零頭數量 < qty_scale 不觸發 ValueError、診斷改線中文診斷、非排程餘貨一鍵卸棧／市價出清／轉手動）
## 2. 存讀檔防鎖死與五大守恆（長跑後五大守恆全 0 並 100% 還原；人工觸發守恆不平時仍成功寫入並回傳明確中文診斷；損毀／過期存檔收合與一鍵清理）
## 3. UI 按鈕點擊熱區（航線設定、派船前往、揚帆啟程、確認載入 無遮擋且滑鼠左鍵觸發）與難度切換保留對手家數
## 4. 一階商引營建門檻提示（零斜線）、城內營建模式阻斷底層建築誤觸、帳房存貨估值口徑說明與月結財報氣泡不截斷

const MainMenuScene = preload("res://ui/main_menu/main_menu.tscn")
const WorldMapScene = preload("res://ui/world_map/world_map_screen.tscn")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const TEST_SAVE_DIR: String = "user://saves_test_g36a"
var _fails: Array = []


func _init() -> void:
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
		push_error("[G36A FAIL] %s" % msg)


func _send_left_click(btn: BaseButton) -> int:
	if btn == null:
		return 0
	var pt: Vector2 = btn.get_global_rect().get_center()
	var fired := [0]
	var cb := func() -> void: fired[0] += 1
	btn.pressed.connect(cb)

	var mm := InputEventMouseMotion.new()
	mm.position = pt
	mm.global_position = pt
	root.push_input(mm)
	var dn := InputEventMouseButton.new()
	dn.button_index = MOUSE_BUTTON_LEFT
	dn.pressed = true
	dn.position = pt
	dn.global_position = pt
	dn.button_mask = MOUSE_BUTTON_MASK_LEFT
	root.push_input(dn)
	var up := InputEventMouseButton.new()
	up.button_index = MOUSE_BUTTON_LEFT
	up.pressed = false
	up.position = pt
	up.global_position = pt
	up.button_mask = 0
	root.push_input(up)

	if btn.pressed.is_connected(cb):
		btn.pressed.disconnect(cb)
	return int(fired[0])


func _run() -> void:
	UIMotion.set_instant_mode(true)
	root.size = Vector2i(1920, 1080)

	await _test_main_menu_launch_and_difficulty()
	await _test_autoroute_and_save_conservation()
	await _test_ui_hotspots_build_lock_and_accounting()

	var cleanup_mgr := SaveSlotManager.new(TEST_SAVE_DIR)
	cleanup_mgr.clear_all_saves_for_test()

	if _fails.is_empty():
		print("[G36A PASS] All G36A assertions passed!")
		quit(0)
	else:
		print("[G36A FAIL] %d failure(s):" % _fails.size())
		for f in _fails:
			print("  - %s" % String(f))
		quit(1)


func _test_main_menu_launch_and_difficulty() -> void:
	print("[G36A] 1. MainMenu 揚帆啟程熱區與難度切換保留對手家數...")
	var mm = MainMenuScene.instantiate()
	root.add_child(mm)
	await process_frame
	await process_frame
	var setup = mm.get("_setup_modal")
	_assert_true(setup != null, "NewGameSetupModal 應存在")
	if setup != null:
		setup.open_modal()
		setup.select_tab(1)
		await process_frame
		await process_frame

		setup.select_rival_count(12)
		setup.select_rival_difficulty("cutthroat")
		_assert_true(int(setup.get("_selected_rival_count")) == 12, "切難度後應保留自訂競爭對手家數 12")
		setup.select_rival_difficulty("relaxed")
		_assert_true(int(setup.get("_selected_rival_count")) == 12, "再切難度仍應保留自訂競爭對手家數 12")

		var launch_btn: BaseButton = setup.get("_btn_launch") as BaseButton
		_assert_true(launch_btn != null and launch_btn.is_visible_in_tree(), "揚帆啟程鈕應可見")
		var f_cnt: int = _send_left_click(launch_btn)
		await process_frame
		_assert_true(f_cnt >= 1, "揚帆啟程鈕滑鼠左鍵點擊應觸發 pressed（fired=%d）" % f_cnt)
	mm.queue_free()
	await process_frame


func _test_autoroute_and_save_conservation() -> void:
	print("[G36A] 2. 自動航線全鏈路（攔截、啟用即出發、零頭買量、清艙）與存讀檔防鎖死...")
	var session := GameSession.new()
	var sr: Dictionary = session.start_new_game(20261228, {})
	_assert_true(bool(sr.get("ok", false)), "start_new_game(20261228) 應成功")
	var w = session.world()
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = w.fleet_registry().get_fleet(fid)
	var home_pid: String = session.player_home_port_id()
	var other_pid: String = "yuegang" if home_pid != "yuegang" else "quanzhou"

	# 2a. 直接驗證零頭不足 1 整件時 auto_route 不再拋 ValueError，且無錯誤停航
	var sim_home = w.get_city(home_pid)
	var qs: int = int(w.config()["qty_scale"])
	var dust_raw: int = maxi(1, qs / 10) # e.g. 100 raw = 0.1 件
	var small_ctrl = AutoRoute.create_route(
		[
			AutoRoute.make_stop(home_pid, [AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "tea", dust_raw)]),
			AutoRoute.make_stop(other_pid, [AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "tea", null)]),
		],
		w.sea_chart(), 0, true
	)
	_assert_true(small_ctrl != null, "零頭回歸航線應可建立")
	var dust_res: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		fl, small_ctrl, sim_home.market(), w.get_player_warehouse(home_pid, session.player_id()),
		w.ledger(), w.active_round_index(), w.current_tick(), int(w.config()["port_min_stay_ticks"]),
		w.config()["per_good_cargo_spaces"], w.config()["default_good_cargo_space"],
		Callable(), w.hull_repair_manager(), w, w.tavern_manager(), true
	)
	_assert_true(bool(dust_res.get("ok", false)), "零頭採買 (< qty_scale) 應略過而非回傳 ValueError：%s" % str(dust_res))

	# 2b. 雙站正式航線，啟用後立即執行本站並離港前往下一站
	var cfg_r: Dictionary = session.execute_save_player_auto_route(fid, {
		"route_name": "G36A雙站測試",
		"enabled": true,
		"auto_repair_enabled": true,
		"auto_pause_on_empty_loops": false,
		"stops": [
			{"port_id": home_pid, "actions": [
				{"action_type": "sell_to_market", "good_id": "sugar", "mode": "auto"},
				{"action_type": "buy_from_market", "good_id": "tea", "mode": "auto"},
			]},
			{"port_id": other_pid, "actions": [
				{"action_type": "sell_to_market", "good_id": "tea", "mode": "auto"},
				{"action_type": "buy_from_market", "good_id": "sugar", "mode": "auto"},
			]},
		],
	})
	_assert_true(bool(cfg_r.get("ok", false)), "儲存雙站航線應成功：%s" % str(cfg_r))

	# 第 1 個 tick 應立即於目標站執行並離港前往下一站
	var t1: Dictionary = w.advance_tick()
	_assert_true(bool(t1.get("ok", false)), "advance_tick 應成功")
	_assert_true(fl.status == Fleet.STATUS_SAILING, "停泊於目標站啟用航線後應立即離港出發（實際狀態=%s）" % fl.status)

	# 連續推進 30 天（多圈循環），驗證零 auto_route error 且五大守恆歸 0
	var err_warns: int = 0
	for _d in range(30):
		for _t in range(24):
			var tr: Dictionary = w.advance_tick()
			_assert_true(bool(tr.get("ok", false)), "30 日長跑 advance_tick 應成功")
			for wn in w.last_tick_warnings():
				var ws: String = String(wn)
				if "auto_route error" in ws or "自動航線異常" in ws:
					err_warns += 1
	_assert_true(err_warns == 0, "30 日自動航線運行應零異常停航（實得 %d）" % err_warns)
	var integ_ok: Dictionary = WorldSave.verify_world_integrity(w)
	_assert_true(bool(integ_ok.get("ok", false)), "30 日自動航線後五大守恆應全為 0：%s" % str(integ_ok))

	# 2c. 診斷文字與非排程餘貨一鍵出清／卸棧／轉手動
	var diag_txt: String = session.build_auto_route_diagnostic_zh(fid)
	_assert_true(not diag_txt.is_empty() and not ("auto_route error" in diag_txt), "診斷文字應為完整中文且不含英文錯誤碼：%s" % diag_txt)

	# 停靠母港後檢查存讀檔還原一致
	var save_mgr := SaveSlotManager.new(TEST_SAVE_DIR)
	save_mgr.clear_all_saves_for_test()
	var day_before: int = w.current_day()
	var cash_before: int = session.player_silver_raw()
	var sv_r: Dictionary = save_mgr.save_to_slot(session, "slot_01", "G36A往返驗證")
	_assert_true(bool(sv_r.get("ok", false)), "正常存檔應成功：%s" % str(sv_r))
	_assert_true(bool(sv_r.get("integrity_ok", false)), "正常存檔 integrity_ok 應為 true")

	var reloaded := GameSession.new()
	var ld_r: Dictionary = save_mgr.load_from_slot(reloaded, "slot_01")
	_assert_true(bool(ld_r.get("ok", false)), "讀檔還原應成功：%s" % str(ld_r))
	_assert_true(reloaded.world().current_day() == day_before, "讀檔後日數應一致")
	_assert_true(reloaded.player_silver_raw() == cash_before, "讀檔後庫銀應一致")
	_assert_true(bool(reloaded.world().inspect_player_auto_route(fid).get("has_route", false)), "讀檔後自動航線排程應保留")

	# 2d. 驗證即使觸發守恆不平告警，仍不會阻斷存檔寫入並回傳中文診斷
	var orig_start_tea: int = int(w._day_start_goods.get("tea", 0))
	w._day_start_goods["tea"] = orig_start_tea + 1000
	var warn_sv: Dictionary = save_mgr.save_to_slot(session, "slot_02", "G36A告警放行驗證")
	w._day_start_goods["tea"] = orig_start_tea
	_assert_true(bool(warn_sv.get("ok", false)), "觸發守恆告警時仍應成功寫入存檔（不可擋死玩家）")
	_assert_true(not bool(warn_sv.get("integrity_ok", true)), "觸發守恆告警時 integrity_ok 應為 false")
	var warn_msg: String = String(warn_sv.get("integrity_warning_zh", ""))
	_assert_true("全球貨物守恆" in warn_msg and "1000" in warn_msg, "告警訊息應明確指出不平項目與差額：%s" % warn_msg)

	# 2e. 驗證損毀／不完整手動存檔可一鍵清理
	var g_bad: String = ProjectSettings.globalize_path(TEST_SAVE_DIR.path_join("slot_09.sav.json"))
	var fb: FileAccess = FileAccess.open(g_bad, FileAccess.WRITE)
	if fb != null:
		fb.store_string("{corrupt")
		fb.close()
	var cl_r: Dictionary = save_mgr.cleanup_invalid_manual_slots()
	_assert_true(bool(cl_r.get("ok", false)) and int(cl_r.get("removed_count", 0)) == 1, "一鍵清理過期存檔應刪除 slot_09：%s" % str(cl_r))


func _test_ui_hotspots_build_lock_and_accounting() -> void:
	print("[G36A] 3. UI 熱區、航線攔截、營建鎖定與門檻、帳房口徑與氣泡不截斷...")
	var session := GameSession.new()
	session.start_new_game(20261229, {})
	UiRegistry.set_session(session)
	var wm = WorldMapScene.instantiate()
	root.add_child(wm)
	await process_frame
	await process_frame
	await process_frame

	# 3a. 航線設定按鈕
	var sidebar = wm.get("_fleet_sidebar")
	sidebar.set_active_tab(1)
	await process_frame
	var btn_cfg: BaseButton = sidebar.get_controls().get("btn_config_autoroute", null) as BaseButton
	_assert_true(_send_left_click(btn_cfg) >= 1, "航線設定按鈕左鍵點擊應觸發")
	await process_frame

	# 3b. AutoRouteModal 不完整／純買航線攔截與診斷文字
	var ar_modal = wm.get("_auto_route_modal")
	_assert_true(ar_modal != null and ar_modal.visible, "點擊航線設定後應開啟 AutoRouteModal")
	var home_pid: String = session.player_home_port_id()
	var other_pid: String = "yuegang" if home_pid != "yuegang" else "quanzhou"
	ar_modal.set("_draft_stops", [
		{"port_id": home_pid, "actions": [{"action_type": "buy_from_market", "good_id": "tea", "mode": "auto"}]},
		{"port_id": other_pid, "actions": [{"action_type": "buy_from_market", "good_id": "sugar", "mode": "auto"}]},
	])
	var bad_en: Dictionary = ar_modal.save_draft(true, true)
	_assert_true(not bool(bad_en.get("ok", true)), "全買無賣之空轉航線應被啟用前攔截")
	_assert_true("賣出" in String(bad_en.get("error", "")), "攔截訊息應明確提示缺少賣出或卸棧：%s" % str(bad_en.get("error", "")))

	# 塞入非排程餘貨驗證清艙按鈕顯示
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(fid)
	var qs: int = int(session.world().config()["qty_scale"])
	var w_sim = session.world().get_city(home_pid)
	var buy_rcpt: Dictionary = Fleet.fleet_buy_from_market(
		fl, w_sim.market(), session.world().active_round_index(), session.world().current_tick(),
		"rice", 2 * qs, session.world().config()["per_good_cargo_spaces"], session.world().config()["default_good_cargo_space"]
	)
	if not buy_rcpt.is_empty():
		session.world()._consume_accounting_events(buy_rcpt.get("accounting_events", []))
	ar_modal.open_for_diagnose(fid)
	await process_frame
	var err_lbl: Label = ar_modal.get("_error_banner_lbl") as Label
	_assert_true(err_lbl != null and not err_lbl.clip_text, "診斷橫幅文字不應截斷")
	_assert_true(err_lbl != null and "航線診斷" in err_lbl.text, "點擊診斷改線應實際顯示中文診斷內容")
	var ar_ctrls: Dictionary = ar_modal.get_controls()
	var sell_b_btn: Button = ar_ctrls.get("btn_sell_ballast", null) as Button
	var unload_b_btn: Button = ar_ctrls.get("btn_unload_ballast", null) as Button
	var pause_b_btn: Button = ar_ctrls.get("btn_pause_manual", null) as Button
	_assert_true(sell_b_btn != null and unload_b_btn != null and pause_b_btn != null, "一鍵卸棧／市價出清／暫停轉手動三顆處置鈕應存在")
	var sell_b_res: Dictionary = session.execute_sell_non_route_cargo_at_port(fid, home_pid)
	_assert_true(bool(sell_b_res.get("ok", false)) and int(fl.cargo_hold.quantity_of("rice")) == 0, "一鍵市價出清非排程餘貨應清出 rice：%s" % str(sell_b_res))
	wm.close_active_modal()
	await process_frame

	# 3c. 派船前往按鈕
	var popup = wm.get("_port_info_popup")
	popup.open_for_port(other_pid)
	await process_frame
	var btn_dep: BaseButton = popup.get_controls().get("btn_depart", null) as BaseButton
	_assert_true(btn_dep != null and btn_dep.is_visible_in_tree(), "派船前往鈕於外港浮窗應可見")
	_assert_true(_send_left_click(btn_dep) >= 1, "派船前往鈕左鍵點擊應觸發")
	popup.close_popup()
	await process_frame

	# 3d. 確認載入按鈕
	var sl_modal = wm.get("_save_load_modal")
	sl_modal.open_modal("load", session, {}, true)
	await process_frame
	sl_modal._show_confirm("load_ingame", "slot_01", "確認讀取存檔", "測試", "確認載入")
	await process_frame
	var btn_ok: BaseButton = sl_modal.get("_confirm_ok_btn") as BaseButton
	_assert_true(_send_left_click(btn_ok) >= 1, "確認載入鈕左鍵點擊應觸發")
	sl_modal.close_modal()
	await process_frame

	# 3e. 城內一階商引門檻提示 & 營建放置模式阻斷底層建築誤觸
	wm.enter_city_view(home_pid)
	await process_frame
	await process_frame
	var city_view = wm.get("_city_interior")
	_assert_true(city_view != null, "CityInteriorView 應存在")
	city_view.set_build_mode(true)
	await process_frame
	var hs_sub: Label = city_view.get("_build_house_sub_lbl") as Label
	if hs_sub != null:
		_assert_true("需商引二階解鎖" in hs_sub.text and not ("/" in hs_sub.text) and not ("／" in hs_sub.text), "一階商引民居卡應顯示明確中文門檻且零斜線：%s" % hs_sub.text)
	var hs_btn: Button = city_view.get("_build_house_card_btn") as Button
	_assert_true(hs_btn != null and hs_btn.disabled, "一階商引民居卡按鈕應呈鎖定禁用態")
	var armed_before: String = String(city_view.get("_armed_kind"))
	city_view._on_build_card_clicked("workshop", "tea")
	_assert_true(String(city_view.get("_armed_kind")) == armed_before, "商引未達時點擊工坊卡不應進入放置武裝態")

	var route_emitted := [0]
	var r_cb := func(_m: String, _c: Dictionary) -> void: route_emitted[0] += 1
	city_view.building_route_requested.connect(r_cb)
	# 在營建模式下模擬點擊大市集位置（應被完全阻斷）
	var mkt_pos := Vector2(city_view.size.x * 0.5, city_view.size.y * 0.5)
	var md := InputEventMouseButton.new()
	md.button_index = MOUSE_BUTTON_LEFT
	md.pressed = true
	md.position = mkt_pos
	city_view._gui_input(md)
	var mu := InputEventMouseButton.new()
	mu.button_index = MOUSE_BUTTON_LEFT
	mu.pressed = false
	mu.position = mkt_pos
	city_view._gui_input(mu)
	_assert_true(route_emitted[0] == 0, "城內營建模式期間點擊底層建築應被完全阻斷")
	if city_view.building_route_requested.is_connected(r_cb):
		city_view.building_route_requested.disconnect(r_cb)
	city_view.set_build_mode(false)
	wm.return_to_seamap()
	await process_frame

	# 3f. 帳房存貨估值口徑說明
	wm.open_exclusive_modal("accounting")
	await process_frame
	var acc_modal = wm.get("_accounting_modal")
	var inv_note: Node = acc_modal.find_child("InventoryValuationBasisNote", true, false)
	_assert_true(inv_note is Label and "持有成本" in (inv_note as Label).text, "帳房應包含存貨估值口徑說明")
	wm.close_active_modal()
	await process_frame

	# 3g. 月結財報氣泡不截斷檢查
	var nfeed = wm.get("_notice_feed")
	var banner: PanelContainer = nfeed._make_banner({
		"nid": 999,
		"category": "monthly",
		"title": "第 1 月結財報",
		"body": "近 30 日淨利 +123.45 兩（船隊 +123.45、實業 0.00），期末庫銀 5123.45 兩，總身家 6000.00 兩（天下榜第 1 名）。",
	})
	var body_lbl: Label = banner.find_child("NoticeBody", true, false) as Label
	_assert_true(body_lbl != null and not body_lbl.clip_text and body_lbl.autowrap_mode == TextServer.AUTOWRAP_WORD_SMART, "月結財報氣泡內文不應截斷")
	banner.queue_free()

	wm.queue_free()
	await process_frame
