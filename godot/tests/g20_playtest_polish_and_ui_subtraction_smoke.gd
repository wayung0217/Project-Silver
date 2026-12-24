extends SceneTree
## G20 試玩除錯與介面減法精修專項無頭煙霧測試（涵蓋 6 大驗收斷言）。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"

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


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got='%s', want='%s')" % [msg, got, want])


func _run() -> void:
	root.size = Vector2i(1920, 1080)

	var assets: AssetProvider = UiRegistry.get_assets()
	var tb: ThemeBuilder = UiRegistry.get_theme_builder()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "50000",
		"player_display_name": "大明海商",
	})
	_assert_true(bool(start_res.get("ok", false)), "開局建立淺水鳥船測試局應成功")
	session.set_sim_speed(0)
	var world = session.world()
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	_assert_true(fl != null, "應存在初始玩家船隊")

	# ── 斷言 1：淺水鳥船零駁船費／零駁船加時 ＋ 停港三態精準詞彙 ──
	var pv_shallow: Dictionary = session.preview_dispatch(fl, "anping")
	_assert_true(bool(pv_shallow.get("ok", false)), "試算香港→大員航線應成功: %s" % str(pv_shallow))
	_assert_eq_int(int(pv_shallow.get("lighterage_fee_raw", -1)), 0, "淺水鳥船靠淺水港駁船費應恆為 0")
	_assert_eq_int(int(pv_shallow.get("lighterage_extra_ticks", -1)), 0, "淺水鳥船靠淺水港駁船加時應恆為 0")
	var pv_deep: Dictionary = session.preview_dispatch(fl, "yazhou")
	_assert_true(bool(pv_deep.get("ok", false)), "試算香港→崖州航線應成功")
	_assert_eq_int(int(pv_deep.get("lighterage_fee_raw", -1)), 0, "淺水鳥船靠深水港駁船費應恆為 0")
	_assert_eq_int(int(pv_deep.get("lighterage_extra_ticks", -1)), 0, "淺水鳥船靠深水港駁船加時應恆為 0")

	var cur_t: int = world.current_tick()
	fl.set_dock_timing_state(cur_t, 0, 0)
	var st_load: Dictionary = session.fleet_dock_stay_state(fl)
	_assert_eq_str(String(st_load.get("label", "")), "靠港裝卸", "一般停港冷卻應顯示「靠港裝卸」")
	_assert_true("碼頭裝卸" in String(st_load.get("tooltip", "")), "靠港裝卸應含預計完成浮窗")
	fl.set_dock_timing_state(cur_t, cur_t + 12, 0)
	var st_rep: Dictionary = session.fleet_dock_stay_state(fl)
	_assert_eq_str(String(st_rep.get("label", "")), "船塢修繕", "維修工期應顯示「船塢修繕」")
	_assert_true("出塢" in String(st_rep.get("tooltip", "")), "船塢修繕應含出塢倒數浮窗")

	# 1c. 駁船轉運（深水福船實際派航抵達淺水大員港）
	var f_deep_res: Dictionary = session.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "大明海商",
	})
	_assert_true(bool(f_deep_res.get("ok", false)), "開局建立深水福船測試局應成功")
	var w2 = session.world()
	var fid2: String = session.player_initial_fleet_id()
	var fl2: Fleet.FleetInstance = w2.fleet_registry().get_fleet(fid2)
	var pv_deep_to_shallow: Dictionary = session.preview_dispatch(fl2, "anping")
	_assert_true(int(pv_deep_to_shallow.get("lighterage_fee_raw", 0)) > 0, "深水福船靠淺水大員港應預估駁船費 > 0")
	# 推進至可離港後實際出航並推進至抵達大員
	var step_guard: int = 0
	while w2.current_tick() < fl2.earliest_departure_tick(session.port_min_stay_ticks()) and step_guard < 48:
		w2.advance_tick()
		step_guard += 1
	var dep_ok: Dictionary = w2.player_depart_fleet(fid2, "anping")
	_assert_true(bool(dep_ok.get("ok", false)), "深水福船出航大員應成功: %s" % str(dep_ok))
	var arr_guard: int = 0
	while fl2.status != Fleet.STATUS_DOCKED and arr_guard < 400:
		w2.advance_tick()
		arr_guard += 1
	_assert_eq_str(String(fl2.current_port_id), "anping", "深水福船應抵達淺水大員港")
	var st_lit: Dictionary = session.fleet_dock_stay_state(fl2)
	_assert_eq_str(String(st_lit.get("label", "")), "駁船轉運", "深船淺港駁船加時期間應顯示「駁船轉運」")
	_assert_true("駁船轉運中" in String(st_lit.get("tooltip", "")), "駁船轉運應含預計裝卸浮窗")

	# ── 斷言 4：全 8 種船型名稱去括號 ──
	var expected_ship_ids: Array = ["niaochuan", "shachuan", "fuchuan", "guangchuan", "dafuchuan", "paijiang", "caravel", "galleon"]
	for stid_v in expected_ship_ids:
		var stid: String = String(stid_v)
		var clean_nm: String = session.ship_name_zh(stid)
		_assert_true(not clean_nm.is_empty(), "船型 %s 名稱不應為空" % stid)
		_assert_true(not ("(" in clean_nm or ")" in clean_nm or "（" in clean_nm or "）" in clean_nm), "船型 %s 顯示名不應含括號: %s" % [stid, clean_nm])

	# ── 掛載 WorldMapScreen（覆蓋斷言 2、3、5、6）──
	session.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "50000",
		"player_display_name": "大明海商",
	})
	session.set_sim_speed(0)
	UiRegistry.set_session(session)
	var packed: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen = packed.instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame

	# ── 斷言 3：船隊原地改名、清空還原、聚焦防搶鍵、存讀檔無損持久化 ──
	var pf_id: String = session.player_initial_fleet_id()
	var pf: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(pf_id)
	var def_name: String = session.fleet_display_name(pf)
	session.set_fleet_custom_name(pf_id, "海安先鋒號艦隊超長截斷測試")
	var renamed: String = session.fleet_display_name(pf)
	_assert_true(renamed.length() <= GameSession.FLEET_CUSTOM_NAME_MAX_CHARS, "自訂船隊名應限制 <= 10 字: %s" % renamed)
	_assert_eq_str(renamed, "海安先鋒號艦隊超長截", "截斷結果應符合 10 字上限")
	session.set_fleet_custom_name(pf_id, "鎮海一號")
	_assert_eq_str(session.fleet_display_name(pf), "鎮海一號", "fleet_display_name 應回傳自訂名")

	var bundle: Dictionary = session.export_session_save_dict("g20_test")
	_assert_true(bool(bundle.get("ok", false)), "G20 存檔應成功")
	var save_d: Dictionary = bundle["save_dict"] as Dictionary
	var ui_st: Dictionary = save_d.get("ui_session_state", {}) as Dictionary
	_assert_eq_str(String((ui_st.get("fleet_custom_names", {}) as Dictionary).get(pf_id, "")), "鎮海一號", "存檔應寫入 fleet_custom_names")
	(ui_st["fleet_custom_names"] as Dictionary)["orphan_fleet_999"] = "幽靈船隊"
	var load_res: Dictionary = session.load_session_from_save_dict(save_d)
	_assert_true(bool(load_res.get("ok", false)), "G20 讀檔應成功")
	var pf_loaded: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(pf_id)
	_assert_eq_str(session.fleet_display_name(pf_loaded), "鎮海一號", "讀檔後應完整還原船隊自訂名")
	_assert_eq_str(session.fleet_custom_name("orphan_fleet_999"), "", "讀檔應清理孤兒船隊名稱鍵")

	session.set_fleet_custom_name(pf_id, "   ")
	_assert_eq_str(session.fleet_display_name(pf_loaded), def_name, "清空自訂名應恢復預設番號")

	var fs = screen.find_child("FleetSidebar", true, false)
	_assert_true(fs != null, "應掛載 FleetSidebar")
	fs.set_active_tab(1)
	await process_frame
	var ren_btn: Button = fs.find_child("BtnRenameFleet", true, false) as Button
	_assert_true(ren_btn != null, "船隊欄狀態頁應有「題名」按鈕")
	ren_btn.pressed.emit()
	await process_frame
	var ren_edit: LineEdit = fs.find_child("EditRenameFleet", true, false) as LineEdit
	_assert_true(ren_edit != null and ren_edit.visible, "點擊「題名」後應顯示原地輸入框")
	var paused_before: bool = (session.sim_speed() == 0)
	var ev_space := InputEventKey.new()
	ev_space.keycode = KEY_SPACE
	ev_space.pressed = true
	screen._unhandled_input(ev_space)
	_assert_true((session.sim_speed() == 0) == paused_before, "輸入框聚焦時空白鍵不應切換暫停")
	var ev_tick := InputEventKey.new()
	ev_tick.keycode = KEY_QUOTELEFT
	ev_tick.pressed = true
	screen._unhandled_input(ev_tick)
	var dev_c = screen.find_child("DevConsolePanel", true, false)
	_assert_true(dev_c == null or not dev_c.visible, "輸入框聚焦時反引號不應開啟 DevConsolePanel")
	ren_edit.text = "乘風一號"
	ren_edit.text_submitted.emit("乘風一號")
	await process_frame
	_assert_eq_str(session.fleet_display_name(pf_loaded), "乘風一號", "Enter 送出應套用新船隊名")
	session.set_fleet_custom_name(pf_id, "")

	# ── 斷言 2：自動貿易「一鍵加入非特產」全品項補齊、防重複、舊下拉移除 ──
	screen.open_auto_route_modal(pf_id)
	await process_frame
	await process_frame
	var ar: AutoRouteModal = screen.find_child("AutoRouteModal", true, false) as AutoRouteModal
	_assert_true(ar != null, "應掛載 AutoRouteModal")
	_assert_true(ar.find_child("OptAddStopPort", true, false) == null, "左側舊城市下拉 OptAddStopPort 應已移除")
	_assert_true(ar.find_child("BtnAddStop", true, false) == null, "左側舊新增按鈕 BtnAddStop 應已移除")
	ar.add_stop("hongkong")
	ar.add_stop("nagasaki")
	ar.call("_on_stop_selected_on_map", 0)
	ar.set_active_tab(AutoRouteModal.TAB_SCHEDULE)
	await process_frame
	var btn_non: Button = ar.find_child("BtnQuickSellNonSpecialty", true, false) as Button
	_assert_true(btn_non != null, "應有「一鍵加入非特產」按鈕")
	_assert_eq_str(btn_non.text, "一鍵加入非特產", "按鈕文案應更新為「一鍵加入非特產」")
	btn_non.pressed.emit()
	await process_frame
	var acts_hk: Array = (ar.get_draft_snapshot()["stops"][0] as Dictionary)["actions"] as Array
	var g_total: int = (ar.get("_last_data")["good_options"] as Array).size()
	var hk_spec_cnt: int = (ar.call("_find_port_opt", "hongkong")["specialty_goods"] as Array).size()
	_assert_eq_int(acts_hk.size(), g_total - hk_spec_cnt, "「一鍵加入非特產」應補齊全部非本站特產活躍商品")
	var seen_g: Dictionary = {}
	for a_v in acts_hk:
		var ag: String = String((a_v as Dictionary).get("good_id", ""))
		_assert_true(not seen_g.has(ag), "同站排程不應出現重複商品: %s" % ag)
		seen_g[ag] = true
	btn_non.pressed.emit()
	await process_frame
	var acts_hk2: Array = (ar.get_draft_snapshot()["stops"][0] as Dictionary)["actions"] as Array
	_assert_eq_int(acts_hk2.size(), acts_hk.size(), "重複按下「一鍵加入非特產」不應新增重複列")
	var btn_auto_mode: Button = ar.find_child("BtnMode_AUTO_0_0", true, false) as Button
	_assert_true(btn_auto_mode != null and btn_auto_mode.tooltip_text.length() > 15, "自動按鈕應含淺白說明浮窗")
	ar.close_modal()
	await process_frame

	# ── 斷言 5：拔錨確認與急單浮窗多次重開高度緊湊 ──
	var ask1: Dictionary = screen.handle_map_right_click("yazhou")
	await process_frame
	await process_frame
	_assert_true(bool(ask1.get("ok", false)), "應可打開拔錨出航確認浮窗")
	var dep_pop = screen.get_departure_confirm_popup()
	_assert_true(dep_pop != null, "應掛載 DepartureConfirmPopup")
	var dep_frame: Control = dep_pop.find_child("DepartureConfirmFrame", true, false) as Control
	_assert_true(dep_frame != null, "應掛載 DepartureConfirmFrame")
	var dep_h1: float = dep_frame.size.y
	_assert_true(dep_h1 < 500.0, "拔錨出航確認浮窗高度不應暴衝至全螢幕 (h=%.1f)" % dep_h1)
	screen.cancel_pending_departure()
	await process_frame
	screen.handle_map_right_click("anping")
	await process_frame
	await process_frame
	var dep_h2: float = dep_frame.size.y
	_assert_true(dep_h2 < 500.0, "二次重開拔錨確認浮窗高度仍應緊湊 (h=%.1f)" % dep_h2)
	screen.cancel_pending_departure()
	await process_frame

	# ── 斷言 6：切換商品／區間／母港時外框座標 0 px 跳動 ──
	screen.open_market_trade_modal("hongkong", pf_id, GameSession.CHANNEL_MARKET_SHIP)
	await process_frame
	await process_frame
	var mkt: MarketTradeModal = screen.find_child("MarketTradeModal", true, false) as MarketTradeModal
	var c_trend: Control = mkt.find_child("TrendPaperGrid", true, false) as Control
	var c_chart: Control = mkt.find_child("TrendChartPaperGrid", true, false) as Control
	var c_hold: Control = mkt.find_child("HoldingPreviewPaperGrid", true, false) as Control
	mkt.select_good("rice")
	await process_frame
	var r1_t: Rect2 = c_trend.get_global_rect()
	var r1_c: Rect2 = c_chart.get_global_rect()
	var r1_h: Rect2 = c_hold.get_global_rect()
	mkt.select_good("salt")
	await process_frame
	mkt.select_good("raw_hemp")
	await process_frame
	var r2_t: Rect2 = c_trend.get_global_rect()
	var r2_c: Rect2 = c_chart.get_global_rect()
	var r2_h: Rect2 = c_hold.get_global_rect()
	_assert_true(absf(r1_t.position.y - r2_t.position.y) < 0.5 and absf(r1_t.size.y - r2_t.size.y) < 0.5, "切換商品 TrendPaperGrid 應 0 px 跳動")
	_assert_true(absf(r1_c.position.y - r2_c.position.y) < 0.5 and absf(r1_c.size.y - r2_c.size.y) < 0.5, "切換商品 TrendChartPaperGrid 應 0 px 跳動")
	_assert_true(absf(r1_h.position.y - r2_h.position.y) < 0.5 and absf(r1_h.size.y - r2_h.size.y) < 0.5, "切換商品 HoldingPreviewPaperGrid 應 0 px 跳動")
	mkt.close_modal()
	await process_frame

	screen.open_accounting_modal()
	await process_frame
	var acct: AccountingModal = screen.find_child("AccountingModal", true, false) as AccountingModal
	acct.set_active_tab(AccountingModal.TAB_MERCHANTS)
	await process_frame
	var m_frame: Control = acct.find_child("MerchantPaperFrame", true, false) as Control
	var mf1: Rect2 = m_frame.get_global_rect()
	acct.set_merchant_period(GameSession.MERCHANT_PERIOD_ALL)
	await process_frame
	var mf2: Rect2 = m_frame.get_global_rect()
	_assert_true(absf(mf1.position.y - mf2.position.y) < 0.5 and absf(mf1.size.y - mf2.size.y) < 0.5, "切換商號榜區間 MerchantPaperFrame 應 0 px 跳動")
	acct.close_modal()
	screen.queue_free()
	await process_frame

	var setup_m := NewGameSetupModal.new()
	setup_m.setup(assets, tb, session.get_setup_catalog())
	root.add_child(setup_m)
	setup_m.open_modal()
	await process_frame
	await process_frame
	var opt_port: OptionButton = setup_m.find_child("OptHomePort", true, false) as OptionButton
	var left_col: Control = setup_m.find_child("SetupLeftColumn", true, false) as Control
	if opt_port != null and left_col != null:
		var hk_idx: int = -1
		var ng_idx: int = -1
		for i in range(opt_port.item_count):
			var pid_m: String = String(opt_port.get_item_metadata(i))
			if pid_m == "hongkong":
				hk_idx = i
			elif pid_m == "anping":
				ng_idx = i
		if hk_idx >= 0 and ng_idx >= 0:
			opt_port.select(hk_idx)
			opt_port.item_selected.emit(hk_idx)
			await process_frame
			var l1: Rect2 = left_col.get_global_rect()
			opt_port.select(ng_idx)
			opt_port.item_selected.emit(ng_idx)
			await process_frame
			var l2: Rect2 = left_col.get_global_rect()
			_assert_true(absf(l1.size.x - l2.size.x) < 0.5, "切換香港/大員母港左欄寬度應 0 px 偏移")
	setup_m.queue_free()
	await process_frame

	if _fails.is_empty():
		print("[PASS] G20 試玩除錯與介面減法精修專項煙霧測試全部通過")
		quit(0)
	else:
		print("[FAIL] G20 煙霧測試失敗，共 %d 項" % _fails.size())
		quit(1)
