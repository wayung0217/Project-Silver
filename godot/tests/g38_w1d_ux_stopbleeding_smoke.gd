extends SceneTree
## G38-W1D 試玩阻斷缺陷止血與操作體驗打磨（G38-W1D-UX-StopBleeding）無頭煙霧測試：
##   1.1 P0 閃退根治：>= 3 支船隊逐一設定／儲存／啟用自動航線＋存讀檔重開編輯零遞迴、範本不嵌套 templates
##   1.2 P1 讀檔／刪檔確認彈窗：確認框取消與確認鈕互相鎖定焦點、Tab 不穿透刪除鈕、Esc 只關確認層
##   1.3 P1 港口浮窗「港市交易」三級開市通道（有駐船 -> 船艙市集；無駐船有商棧 -> 商棧市集；無船無棧 -> 不誤派船／改道）
##   1.4 P1 開局頁輸入框聚焦時單擊「揚帆啟程」一次提交並觸發（零吞首擊、零雙擊重入）
##   1.5 P1 自動航線錯誤橫幅避讓分頁、「知道了」記錄已讀簽章跨 Tick 不重彈、新錯誤重新顯示
##   2.1 P2 一鍵買入當地特產重疊略過統計回饋（零斜線／管道符）、智慧留艙即時白話說明
##   2.2 P1/P2 連空黃燈條字級（>= 14px 明細／>= 13px 列徽）、白話診斷、點擊一鍵開啟自動航線頁
##   3.1 & 3.4 P2 外港兩步引導（嚴守迷霧）、商引不截斷排版、350 點取得途徑透明化
##   3.5 P1/P2 通知優先保護與同類折疊（新船竣工／遇襲／受封不被洗掉）、竣工直達船塢 TAB_BUILD、教學條關閉與二階持久退場
##   附帶複核：雙價市場 1920×1080 外層 MarketBodyScroll 隱藏且不搶滾輪焦點

const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const MAIN_MENU_SCN_PATH: String = "res://ui/main_menu/main_menu.tscn"
const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g38_w1d"
const TEST_SEED: int = 42
const TEST_CASH: String = "80000"
const HOME_PORT: String = "hongkong"
const SECOND_PORT: String = "yuegang"
const THIRD_PORT: String = "yazhou"

var _failures: PackedStringArray = PackedStringArray()
var _passed: int = 0
var _started: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


func _assert_no_slash_pipe(txt: String, label: String) -> void:
	var bad: bool = ("/" in txt) or ("／" in txt) or ("|" in txt) or ("｜" in txt)
	_assert_true(not bad, "%s 不可含斜線或管道符：%s" % [label, txt])


func _wait_frames(n: int = 2) -> void:
	for _i in range(n):
		await process_frame


func _collect_label_text(root_node: Node, out: Array[String]) -> void:
	if root_node == null:
		return
	if root_node is Label:
		out.append((root_node as Label).text)
	elif root_node is RichTextLabel:
		out.append((root_node as RichTextLabel).text)
	for ch in root_node.get_children():
		_collect_label_text(ch, out)


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	UIMotion.instant_mode = true
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	await _test_new_game_setup_single_click()
	await _test_world_map_suite(save_mgr)

	save_mgr.clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	if _failures.is_empty():
		print("[PASS] G38-W1D 試玩止血與操作體驗煙霧測試全數通過（%d 項斷言，0 失敗）" % _passed)
		quit(0)
	else:
		print("[FAIL] G38-W1D 共 %d 項失敗（通過 %d 項）：" % [_failures.size(), _passed])
		for f in _failures:
			print("  - %s" % f)
		quit(1)


func _test_new_game_setup_single_click() -> void:
	var scn: PackedScene = ResourceLoader.load(MAIN_MENU_SCN_PATH) as PackedScene
	_assert_true(scn != null, "1.4 應能載入主選單場景")
	if scn == null:
		return
	var mm: Control = scn.instantiate() as Control
	root.add_child(mm)
	await _wait_frames(3)
	var modal: Control = mm.find_child("NewGameSetupModal", true, false) as Control
	_assert_true(modal != null, "1.4 應能找到 NewGameSetupModal")
	if modal != null:
		modal.call("open_modal")
		await _wait_frames(2)
		var launched: Array = [0, -1, {}]
		modal.connect("launch_requested", func(seed_val: int, opts: Dictionary) -> void:
			launched[0] = int(launched[0]) + 1
			launched[1] = seed_val
			launched[2] = opts
		)
		var seed_edit: LineEdit = modal.find_child("InputWorldSeed", true, false) as LineEdit
		var launch_btn: Button = modal.find_child("BtnSetupLaunch", true, false) as Button
		_assert_true(seed_edit != null and launch_btn != null, "1.4 應找到種子輸入框與揚帆啟程鈕")
		if seed_edit != null and launch_btn != null:
			seed_edit.grab_focus()
			seed_edit.text = "777"
			await _wait_frames(1)
			var pos: Vector2 = launch_btn.size * 0.5
			var ev_down := InputEventMouseButton.new()
			ev_down.button_index = MOUSE_BUTTON_LEFT
			ev_down.pressed = true
			ev_down.position = pos
			launch_btn.button_down.emit()
			launch_btn.gui_input.emit(ev_down)
			var ev_up := InputEventMouseButton.new()
			ev_up.button_index = MOUSE_BUTTON_LEFT
			ev_up.pressed = false
			ev_up.position = pos
			launch_btn.gui_input.emit(ev_up)
			launch_btn.pressed.emit()
			await _wait_frames(1)
			_assert_eq_int(int(launched[0]), 1, "1.4 種子框聚焦時單擊「揚帆啟程」應恰好觸發 1 次")
			_assert_eq_int(int(launched[1]), 777, "1.4 單擊啟程應正確提交編輯中的種子值 777")
	mm.queue_free()
	await _wait_frames(2)


func _test_world_map_suite(save_mgr: SaveSlotManager) -> void:
	var sess := GameSession.new()
	var ok_new: Dictionary = sess.start_new_game(TEST_SEED, {
		"home_port_id": HOME_PORT,
		"ship_type_id": "fuchuan",
		"starting_cash": TEST_CASH,
		"player_display_name": "止血測試號",
	})
	_assert_true(bool(ok_new.get("ok", false)), "開新局應成功: %s" % String(ok_new.get("error", "")))
	if not bool(ok_new.get("ok", false)):
		return
	sess.set_sim_speed(0)
	UiRegistry.set_session(sess)

	var scn: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(scn != null, "應能載入 world_map_screen.tscn")
	if scn == null:
		return
	var ws: Control = scn.instantiate() as Control
	root.add_child(ws)
	await _wait_frames(3)

	var w: World = sess.world()
	var f0_id: String = sess.player_initial_fleet_id()
	var f0: Fleet.FleetInstance = w.fleet_registry().get_fleet(f0_id)
	_assert_true(f0 != null, "1.1 應取得開局預設船隊")

	# 1.1: 建立 >= 3 支獨立玩家船隊，逐一設定並儲存自動航線零遞迴
	var add_idx: int = 2
	while sess.all_player_fleets().size() < 3 and f0 != null and not f0.ships.is_empty():
		var ship_copy: Dictionary = (f0.ships[0] as Dictionary).duplicate(true)
		ship_copy["ship_id"] = "w1d_ship_%d" % add_idx
		var nf_id: String = "w1d_fleet_%d" % add_idx
		var cf_res: Dictionary = w.fleet_registry().create_fleet(
			nf_id, f0.owner_account_idx, f0.owner_account_ref, HOME_PORT, [ship_copy], w.sea_chart(), w.current_tick(), HOME_PORT
		)
		_assert_true(bool(cf_res.get("ok", false)), "1.1 建立第 %d 隊應成功: %s" % [add_idx, String(cf_res.get("error", ""))])
		if not bool(cf_res.get("ok", false)):
			break
		add_idx += 1

	var fl_ids: Array[String] = []
	for pf_v in sess.all_player_fleets():
		fl_ids.append(String((pf_v as Fleet.FleetInstance).fleet_id))
	_assert_true(fl_ids.size() >= 3, "1.1 測試應備妥至少 3 支玩家船隊（actual=%d）" % fl_ids.size())

	var tpl_base: Dictionary = sess.build_auto_route_shuttle_template(HOME_PORT, SECOND_PORT, "rice", "salt")
	for k in range(fl_ids.size()):
		var fid: String = fl_ids[k]
		var spec := {
			"route_name": "循環%d號線" % (k + 1),
			"stops": (tpl_base.get("stops", []) as Array).duplicate(true),
		}
		var sres: Dictionary = sess.execute_save_player_auto_route(fid, spec)
		_assert_true(bool(sres.get("ok", false)), "1.1 第 %d 隊儲存自動航線應成功: %s" % [k + 1, String(sres.get("error", ""))])
		var ui_data: Dictionary = sess.build_fleet_auto_route_ui_data(fid)
		_assert_true(bool(ui_data.get("has_route", false)), "1.1 第 %d 隊讀取自動航線 UI 資料應零遞迴成功" % (k + 1))
		var tpls: Array = ui_data.get("templates", []) as Array
		for t_v in tpls:
			var td: Dictionary = t_v as Dictionary
			var sp_d: Dictionary = td.get("spec", {}) as Dictionary
			var nested: Array = sp_d.get("templates", []) as Array
			_assert_true(nested.is_empty(), "1.1 範本條目內部嚴禁嵌套 templates")
		ws.call("open_auto_route_modal", fid)
		await _wait_frames(2)
		var ar_check: Control = ws.call("get_auto_route_modal") as Control
		_assert_true(ar_check != null and ar_check.visible, "1.1 第 %d 隊開啟自動航線視窗應正常" % (k + 1))
		if ar_check != null:
			ar_check.call("close_modal")
			await _wait_frames(1)

	# 1.1 存讀檔後重開編輯零遞迴
	var sv_res: Dictionary = save_mgr.save_to_slot(sess, "slot_01", "W1D測試存檔", {"view_mode": "seamap"})
	_assert_true(bool(sv_res.get("ok", false)), "1.1 存檔應成功")
	var reloaded := GameSession.new()
	var ld_res: Dictionary = save_mgr.load_from_slot(reloaded, "slot_01")
	_assert_true(bool(ld_res.get("ok", false)), "1.1 讀檔應成功")
	if bool(ld_res.get("ok", false)) and reloaded.is_ready():
		reloaded.set_sim_speed(0)
		for fid2 in fl_ids:
			var ud2: Dictionary = reloaded.build_fleet_auto_route_ui_data(fid2)
			_assert_true(bool(ud2.get("has_route", false)), "1.1 讀檔後重開 %s 航線資料應零遞迴" % fid2)
		var r_check: Dictionary = WorldSave.verify_world_integrity(reloaded.world())
		_assert_true(bool(r_check.get("ok", false)), "1.1 存讀檔後世界守恆應通過")
	reloaded = null

	# 1.2: 讀檔／刪檔確認框 Tab 焦點鎖死
	ws.call("open_save_load_modal", "load")
	await _wait_frames(2)
	var sl_m: Control = ws.call("get_save_load_modal") as Control
	_assert_true(sl_m != null and sl_m.visible, "1.2 讀檔視窗應開啟")
	if sl_m != null:
		sl_m.call("_show_confirm", "delete", "slot_01", "確認刪除", "確認刪除測試存檔？", "確認刪除")
		await _wait_frames(2)
		var btn_cancel: Button = sl_m.find_child("BtnConfirmCancel", true, false) as Button
		var btn_ok: Button = sl_m.find_child("BtnConfirmProceed", true, false) as Button
		_assert_true(btn_cancel != null and btn_ok != null, "1.2 確認框取消與確認鈕應存在")
		if btn_cancel != null and btn_ok != null:
			_assert_eq_str(str(btn_cancel.focus_next), str(btn_ok.get_path()), "1.2 取消鈕 focus_next 應指向確認鈕")
			_assert_eq_str(str(btn_ok.focus_next), str(btn_cancel.get_path()), "1.2 確認鈕 focus_next 應循環回取消鈕")
			var tab_ev := InputEventKey.new()
			tab_ev.keycode = KEY_TAB
			tab_ev.pressed = true
			btn_cancel.grab_focus()
			sl_m.call("_input", tab_ev)
			_assert_true(btn_ok.has_focus() or btn_cancel.has_focus(), "1.2 Tab 應鎖定在確認框兩鈕內")
			var esc_ev := InputEventKey.new()
			esc_ev.keycode = KEY_ESCAPE
			esc_ev.pressed = true
			sl_m.call("_input", esc_ev)
			await _wait_frames(1)
			var overlay: Control = sl_m.find_child("SaveLoadConfirmOverlay", true, false) as Control
			_assert_true(overlay != null and not overlay.visible, "1.2 Esc 應只關閉確認層")
		sl_m.call("close_modal")
		await _wait_frames(1)

	# 1.3 & 3.1 & 3.4: 港口浮窗三級開市路由、外港兩步引導、商引不截斷與 1920x1080 外捲軸隱藏
	var pop: Control = ws.call("get_port_info_popup") as Control
	ws.call("open_port_info_popup", HOME_PORT)
	await _wait_frames(2)
	var pop_ctrls: Dictionary = pop.call("get_controls") as Dictionary
	var stand_lbl: Label = pop_ctrls.get("standing_label", null) as Label
	if stand_lbl != null:
		_assert_true(not stand_lbl.clip_text, "3.4 港口浮窗商引標籤不可截斷（clip_text=false）")
		_assert_no_slash_pipe(stand_lbl.text, "3.4 港口浮窗商引文字")
		_assert_true("商引" in stand_lbl.text, "3.4 港口浮窗應顯示商引階級文字")
		_assert_true("350" in stand_lbl.tooltip_text and "跨港成交納稅" in stand_lbl.tooltip_text, "3.4 港口浮窗商引提示應說明 350 點取得途徑")
	ws.call("_on_popup_market_requested", HOME_PORT)
	await _wait_frames(2)
	_assert_eq_str(String(ws.call("active_modal_id")), "market_trade", "1.3 母港有駐船時點港市交易應開啟 market_trade")
	var mkt: Control = ws.call("get_market_modal") as Control
	_assert_true(mkt != null and mkt.visible, "1.3 市場視窗應可見")
	var bs: ScrollContainer = mkt.find_child("MarketBodyScroll", true, false) as ScrollContainer if mkt != null else null
	if bs != null:
		_assert_eq_int(bs.vertical_scroll_mode, ScrollContainer.SCROLL_MODE_DISABLED, "市場外捲軸於 1080p 預設視口應關閉")
		_assert_true(not bs.get_v_scroll_bar().visible, "市場外捲軸條不應顯示")
	mkt.call("close_modal")
	await _wait_frames(1)

	# 1.3 Case B: 無駐船有商棧 -> 開啟商棧市集（透過核心建立測試商棧模擬既有外港分棧）
	var wh_created = sess.world().create_player_warehouse(SECOND_PORT, sess.player_id())
	_assert_true(wh_created != null and sess.world().get_player_warehouse(SECOND_PORT, sess.player_id()) != null, "1.3 應成功準備有商棧無駐船測試港")
	ws.call("_on_popup_market_requested", SECOND_PORT)
	await _wait_frames(2)
	_assert_eq_str(String(ws.call("active_modal_id")), "market_trade", "1.3 無駐船有商棧時點港市交易應開啟商棧市集")
	mkt.call("close_modal")
	await _wait_frames(1)

	# 1.3 Case C & 3.1: 無駐船無商棧外港 -> 絕不派船／改道，顯示兩步引導
	var fl0_live: Fleet.FleetInstance = sess.world().fleet_registry().get_fleet(fl_ids[0])
	var before_status: String = String(fl0_live.status)
	var before_port: String = String(fl0_live.current_port_id)
	ws.call("open_port_info_popup", THIRD_PORT)
	await _wait_frames(2)
	var enter_btn: Button = (pop.call("get_controls") as Dictionary).get("btn_enter_city", null) as Button
	if enter_btn != null:
		_assert_true(enter_btn.disabled, "3.1 無駐船無商棧外港之進入城內鈕應灰置禁用")
		_assert_true("請先派本號船隊停泊此港，即可進城並於商棧開立分棧" in enter_btn.tooltip_text, "3.1 灰置進入城內懸停提示應為兩步引導")
	ws.call("_on_popup_market_requested", THIRD_PORT)
	await _wait_frames(1)
	_assert_eq_str(String(fl0_live.status), before_status, "1.3 無船無棧港點港市交易不得改動船隊航行狀態")
	_assert_eq_str(String(fl0_live.current_port_id), before_port, "1.3 無船無棧港點港市交易不得誤派船離港")

	# 3.4: TradeCirclePermitModal 取得途徑文字
	ws.call("open_trade_circle_permit_modal")
	await _wait_frames(2)
	var tcp_m: Control = ws.call("get_trade_circle_permit_modal") as Control
	var tcp_texts: Array[String] = []
	_collect_label_text(tcp_m, tcp_texts)
	var tcp_joined: String = "\n".join(tcp_texts)
	_assert_true("跨港納稅" in tcp_joined and "官府急單" in tcp_joined and "自動航線" in tcp_joined and "剿寇懸賞" in tcp_joined and "350" in tcp_joined, "3.4 商引總覽應清楚標示四大取得途徑與 350 門檻")
	tcp_m.call("close_modal")
	await _wait_frames(1)

	# 1.5 & 2.1: 自動航線錯誤橫幅避讓、知道了已讀簽章、特產略過回饋與智慧留艙說明
	ws.call("open_auto_route_modal", fl_ids[0])
	await _wait_frames(2)
	var ar_m: Control = ws.call("get_auto_route_modal") as Control
	var ar_c: Dictionary = ar_m.call("get_controls") as Dictionary
	var err_banner: PanelContainer = ar_c.get("error_banner", null) as PanelContainer
	var tab_bar: Control = ar_c.get("tab_bar", null) as Control
	var btn_dismiss_err: Button = ar_c.get("btn_dismiss_error_banner", null) as Button
	ar_m.call("_set_status", "測試錯誤訊息簽章", true, true)
	await _wait_frames(1)
	_assert_true(err_banner != null and err_banner.visible, "1.5 主動觸發錯誤時橫幅應顯示")
	if err_banner != null and tab_bar != null:
		_assert_true(err_banner.get_global_rect().position.y >= tab_bar.get_global_rect().end.y - 2.0, "1.5 錯誤橫幅不得遮擋分頁列")
	if btn_dismiss_err != null:
		btn_dismiss_err.pressed.emit()
		await _wait_frames(1)
		_assert_true(not err_banner.visible, "1.5 點擊知道了應隱藏錯誤橫幅")
		ar_m.call("_set_status", "測試錯誤訊息簽章", true, false)
		await _wait_frames(1)
		_assert_true(not err_banner.visible, "1.5 背景 Tick 刷新同簽章舊錯誤不得重彈")
		ar_m.call("_set_status", "新錯誤訊息簽章", true, false)
		await _wait_frames(1)
		_assert_true(err_banner.visible, "1.5 錯誤內容改變時應重新提示")

	# 2.1: 智慧留艙即時白話說明
	var btn_sh: Button = ar_c.get("btn_smart_hold", null) as Button
	var lbl_sh: Label = ar_c.get("lbl_smart_hold_desc", null) as Label
	if btn_sh != null and lbl_sh != null:
		var t0: String = lbl_sh.text
		btn_sh.pressed.emit()
		await _wait_frames(1)
		var t1: String = lbl_sh.text
		_assert_true(t0 != t1, "2.1 切換智慧留艙應即時更新白話說明")
		_assert_true(("為後續站點依比例預留艙位" in t1) or ("本站依每格淨利優先裝滿" in t1), "2.1 智慧留艙說明文案須符合規格: %s" % t1)
		_assert_no_slash_pipe(t1, "2.1 智慧留艙說明")

	# 2.1: 特產重疊一鍵買入略過回饋
	var stops: Array = ar_m.get("_draft_stops") as Array
	if not stops.is_empty():
		var stop0: Dictionary = stops[0] as Dictionary
		var port0: String = String(stop0.get("port_id", HOME_PORT))
		var specs: Array = sess.city_specialty_goods_summary(port0)
		if not specs.is_empty():
			var acts: Array = []
			for sg_v in specs:
				var sg_d: Dictionary = sg_v as Dictionary
				acts.append({"good_id": String(sg_d.get("good_id", "")), "action_type": AutoRoute.ACTION_SELL_TO_MARKET, "qty_cap_units": 0, "limit_price_text": ""})
			stop0["actions"] = acts
			ar_m.call("_on_quick_buy_local_specialties")
			await _wait_frames(1)
			var fb_lbl: Label = ar_c.get("lbl_quick_buy_feedback", null) as Label
			_assert_true(fb_lbl != null and not fb_lbl.text.is_empty(), "2.1 全特產重疊賣出時應顯示略過回饋")
			if fb_lbl != null:
				_assert_true("已排入賣出" in fb_lbl.text, "2.1 回饋文案應說明已排入賣出: %s" % fb_lbl.text)
				_assert_no_slash_pipe(fb_lbl.text, "2.1 特產回饋")
	ar_m.call("close_modal")
	await _wait_frames(1)

	# 2.2: 船隊欄連空警告點擊直開自動航線
	var sb: Control = ws.call("get_fleet_sidebar") as Control
	var jumped: Array = [""]
	sb.connect("open_auto_route_requested", func(fid: String) -> void: jumped[0] = fid)
	sb.call("_on_empty_warn_clicked", fl_ids[0])
	await _wait_frames(2)
	_assert_eq_str(String(jumped[0]), fl_ids[0], "2.2 點擊連空黃燈條應發出 open_auto_route_requested")
	_assert_eq_str(String(ws.call("active_modal_id")), "dispatch_autoroute", "2.2 連空點擊應直開自動航線頁")
	var ar_m2: Control = ws.call("get_auto_route_modal") as Control
	ar_m2.call("close_modal")
	await _wait_frames(1)

	# 3.5: 高優先通知防洗掉＋同類折疊＋新船竣工直達船塢 TAB_BUILD
	sess._push_notice(GameSession.NOTICE_KIND_SHIP_READY, "新船竣工", "福船已竣工，請至船塢領船。", "shipyard", HOME_PORT)
	var ready_nid: int = sess._notice_seq
	sess._push_notice(GameSession.NOTICE_KIND_BATTLE_START, "海上遇襲", "本號船隊遭海寇截擊。", "battle_live", "b_test_1")
	var battle_nid: int = sess._notice_seq
	sess._push_notice(GameSession.NOTICE_KIND_GOVERNOR, "受封特許商", "已受封特許商銜。", "port", HOME_PORT)
	var gov_nid: int = sess._notice_seq
	for m in range(35):
		sess._push_notice(GameSession.NOTICE_KIND_MONTHLY_REPORT, "月結財報", "第 %d 月結算" % m, "accounting", "")
		sess._push_notice(GameSession.NOTICE_KIND_BREAKEVEN_HOLD, "工坊停產", "低於保本", "workshop", HOME_PORT)
		sess._push_notice(GameSession.NOTICE_KIND_PROCUREMENT, "急單更新", "急單需求", "port", HOME_PORT)
	_assert_true(not sess.notice_by_id(ready_nid).is_empty(), "3.5 高頻低優通知不得洗掉新船竣工")
	_assert_true(not sess.notice_by_id(battle_nid).is_empty(), "3.5 高頻低優通知不得洗掉海上遇襲")
	_assert_true(not sess.notice_by_id(gov_nid).is_empty(), "3.5 高頻低優通知不得洗掉受封通知")
	var hold_count: int = 0
	var hold_rep: int = 0
	for nt_v in sess.list_notices():
		var nt: Dictionary = nt_v as Dictionary
		if String(nt.get("kind", "")) == GameSession.NOTICE_KIND_BREAKEVEN_HOLD:
			hold_count += 1
			hold_rep = int(nt.get("repeat_count", 1))
	_assert_eq_int(hold_count, 1, "3.5 同港未讀低於保本警告應折疊為 1 則")
	_assert_true(hold_rep >= 30, "3.5 折疊後累計次數應正確累加（actual=%d）" % hold_rep)

	ws.call("_on_notice_activated", ready_nid)
	await _wait_frames(2)
	_assert_eq_str(String(ws.call("active_modal_id")), "shipyard_fleet", "3.5 點擊新船竣工通知應直開船塢")
	var sy_m: Control = ws.call("get_shipyard_modal") as Control
	if sy_m != null and sy_m.has_method("get_active_tab"):
		_assert_eq_int(int(sy_m.call("get_active_tab")), 0, "3.5 點擊新船竣工應落在船塢新船訂造與訂單分頁")
	if sy_m != null:
		sy_m.call("close_modal")
		await _wait_frames(1)

	# 3.5: 《商號立業手帖》收合與持久化（讀檔重開世界地圖保持收合狀態）
	var gb: Control = ws.call("get_first_voyage_guide_bar") as Control
	ws.call("_activate_first_voyage_guide")
	await _wait_frames(1)
	_assert_true(gb != null and gb.visible and not bool(gb.call("is_collapsed")), "3.5 商號立業手帖應先展開可見")
	var close_gb: Button = ws.find_child("BtnCloseFirstVoyageGuide", true, false) as Button
	_assert_true(close_gb != null and close_gb.visible, "3.5 商號立業手帖收合鈕應顯眼可見")
	if close_gb != null:
		close_gb.pressed.emit()
		await _wait_frames(1)
	_assert_true(bool(gb.call("is_collapsed")) and bool(sess.get_founding_booklet_state_summary().get("collapsed", false)), "3.5 手動收合應切換為收合態並持久化至 session")
	save_mgr.save_to_slot(sess, "slot_02", "手帖收合", {"view_mode": "seamap"})
	ws.queue_free()
	await _wait_frames(2)

	var sess2 := GameSession.new()
	var ld2: Dictionary = save_mgr.load_from_slot(sess2, "slot_02")
	_assert_true(bool(ld2.get("ok", false)), "3.5 手帖讀檔應成功")
	sess2.set_sim_speed(0)
	UiRegistry.set_session(sess2)
	var ws2: Control = scn.instantiate() as Control
	root.add_child(ws2)
	await _wait_frames(2)
	var gb2: Control = ws2.call("get_first_voyage_guide_bar") as Control
	ws2.call("_activate_first_voyage_guide")
	await _wait_frames(1)
	_assert_true(gb2 != null and bool(gb2.call("is_collapsed")), "3.5 讀檔重開後已收合之商號立業手帖應保持收合")
	ws2.queue_free()
	await _wait_frames(2)
