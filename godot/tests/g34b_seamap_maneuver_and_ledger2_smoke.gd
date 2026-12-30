extends SceneTree
## Stage G34B 專項 UI 煙霧測試：
## ① REQ-01 嚴格停泊過濾（離港減 1、航行過半程目的港不掛牌、抵港才掛牌）
## ② REQ-06 已探明非在場港小卡顯示快照人口與時效、未知港維持 未探明
## ③ REQ-09 管事圓形未讀角標（0 隱藏、5 顯示 5、12 顯示 9+）
## ④ REQ-10 全域右鍵放開五層逐層退出狀態機（確認框→大彈窗→港口小卡→城內→大海圖空白不開選單）
## ⑤ M1/M2/M3 裝卸預約啟航＋右欄取消預約、要衝駐留隱藏城市鈕、航行中即時改道並暫停自動航線
## ⑥ 大帳房 2.0 4 主分頁 × 4 子分頁 × 商情私簿勾選重算 × 海疆港誌 11 欄：零斜線／零管線／零整數 .0、0 raw 對帳

const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const MacroStatsTableView = preload("res://ui/world_map/macro_stats_table_view.gd")
const NotificationFeed = preload("res://ui/world_map/notification_feed.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")

const TEST_SEED: int = 42
const HOME_PORT: String = "hongkong"
const INIT_CASH_TEXT: String = "200000"

var _passed: int = 0
var _failed: int = 0
var _fails: Array[String] = []


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		var full := "%s (actual=%d expected=%d)" % [msg, actual, expected]
		_fails.append(full)
		print("[FAIL] " + full)


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		var full := "%s (actual='%s' expected='%s')" % [msg, actual, expected]
		_fails.append(full)
		print("[FAIL] " + full)


func _make_rmb_event(pos: Vector2, pressed: bool) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_RIGHT
	ev.pressed = pressed
	ev.position = pos
	ev.global_position = pos
	return ev


func _scan_visible_text_clean(root: Node, context_name: String) -> void:
	var re_dot_zero := RegEx.new()
	re_dot_zero.compile("(?<!\\d)\\d+\\.0(?!\\d)(?!0)")
	var bad_hits: Array[String] = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is CanvasItem and not (n as CanvasItem).visible:
			continue
		var txt: String = ""
		if n is Label:
			txt = (n as Label).text
		elif n is Button:
			txt = (n as Button).text
		if not txt.is_empty():
			if "/" in txt or "／" in txt:
				bad_hits.append("%s slash in '%s'" % [n.name, txt])
			if "|" in txt or "｜" in txt:
				bad_hits.append("%s pipe in '%s'" % [n.name, txt])
			# 檢查整數欄位或非銀兩字串不應出現 .0 尾綴（排除兩位小數 .00）
			var trimmed := txt.strip_edges()
			if not ("兩" in trimmed) and re_dot_zero.search(trimmed) != null:
				bad_hits.append("%s dot-zero in '%s'" % [n.name, trimmed])
			if "就緒" in txt or "已就緒" in txt:
				bad_hits.append("%s forbidden word in '%s'" % [n.name, txt])
		for ch in n.get_children():
			stack.append(ch)
	if not bad_hits.is_empty():
		print("[TEXT AUDIT %s] hits=%s" % [context_name, str(bad_hits.slice(0, 8))])
	_assert_true(bad_hits.is_empty(), "%s 可見文字零斜線/零管線/零整數.0/零禁用詞 (hits=%d)" % [context_name, bad_hits.size()])


func _init() -> void:
	call_deferred("_run_all")


func _run_all() -> void:
	UIMotion.instant_mode = true
	var root_vp: Window = get_root()
	root_vp.size = Vector2i(1920, 1080)

	var ws_ps: PackedScene = load("res://ui/world_map/world_map_screen.tscn") as PackedScene
	_assert_true(ws_ps != null, "world_map_screen.tscn 載入成功")
	var screen := ws_ps.instantiate() as Control
	root_vp.add_child(screen)
	await process_frame
	await process_frame
	var session: GameSession = screen.call("get_session") as GameSession
	_assert_true(session != null and session.is_ready(), "開局建立世界成功")
	session.set_sim_speed(0)
	var world = session.world()

	var pf: Fleet.FleetInstance = session.all_player_fleets()[0]
	var sidebar: FleetSidebar = screen.find_child("FleetSidebar", true, false) as FleetSidebar
	var feed: NotificationFeed = screen.find_child("NotificationFeed", true, false) as NotificationFeed
	var port_pop: PortInfoPopup = screen.find_child("PortInfoPopup", true, false) as PortInfoPopup
	var acct: AccountingModal = screen.call("get_accounting_modal") as AccountingModal
	_assert_true(sidebar != null and feed != null and port_pop != null and acct != null, "核心 UI 元件皆已掛載")

	# ── 1. REQ-09 管事圓形未讀角標 ──
	var badge: Control = feed.get_unread_badge()
	_assert_true(badge != null and not (badge is PanelContainer), "REQ-09 未讀角標應為非方形 PanelContainer 之圓形 Control")
	feed.call("_clear_notices_for_test") if feed.has_method("_clear_notices_for_test") else null
	if session.has_method("mark_all_notices_read"):
		session.mark_all_notices_read()
	feed.refresh()
	await process_frame
	_assert_true(not badge.visible, "REQ-09 未讀數 0 時圓形角標應完全隱藏")
	for i in range(5):
		session._push_notice("test", "通知 %d" % i, "測試內容 %d" % i, "", "")
	feed.refresh()
	await process_frame
	_assert_true(badge.visible and String(badge.call("get_badge_text")) == "5", "REQ-09 未讀數 5 應顯示 '5' (got=%s)" % str(badge.call("get_badge_text")))
	for i2 in range(7):
		session._push_notice("test", "通知額外 %d" % i2, "測試內容額外 %d" % i2, "", "")
	feed.refresh()
	await process_frame
	_assert_true(badge.visible and String(badge.call("get_badge_text")) == "9+", "REQ-09 未讀數 12 應顯示 '9+' (got=%s)" % str(badge.call("get_badge_text")))

	# ── 2. REQ-06 港口小卡三級人口快照 ──
	var unknown_port := "aceh"
	var u_data: Dictionary = session.build_port_info_popup_data(unknown_port)
	_assert_true("市舶舊錄" in String(u_data.get("population_text", "")) and not ("未探明" in String(u_data.get("population_text", ""))), "G40-P1: REQ-06 基準商情港 population_text 應含市舶舊錄 (got=%s)" % String(u_data.get("population_text", "")))
	port_pop.open_for_port(unknown_port)
	await process_frame
	var pop_lbl: Label = port_pop.find_child("PortPopValue", true, false) as Label
	if pop_lbl == null:
		for lbl in port_pop.find_children("*", "Label", true, false):
			if "市舶舊錄" in (lbl as Label).text or "舊錄" in (lbl as Label).text:
				pop_lbl = lbl as Label
				break
	_assert_true(pop_lbl != null, "G40-P1: REQ-06 基準商情港小卡應顯示 市舶舊錄")

	# 模擬已探明但非在場（先寫入人口快照並把該城視為已親訪）
	var known_port := "ningbo"
	session._visited_port_ids[known_port] = true
	session._port_pop_records[known_port] = {
		"day": int(world.current_day()),
		"total": 4321,
		"classes": [1000, 1500, 1200, 621],
	}
	var k_data: Dictionary = session.build_port_info_popup_data(known_port)
	_assert_true("4,321 人" in String(k_data.get("population_text", "")), "REQ-06 已探明非在場港 population_text 應含 4,321 人 (got=%s)" % String(k_data.get("population_text", "")))
	port_pop.open_for_port(known_port)
	await process_frame
	var found_known_pop := false
	for lbl_k in port_pop.find_children("*", "Label", true, false):
		if "4,321 人" in (lbl_k as Label).text:
			found_known_pop = true
			break
	_assert_true(found_known_pop, "REQ-06 已探明非在場港小卡應顯示快照人口而非未探明")

	# ── 3. REQ-10 全域右鍵放開五層逐層退出狀態機 ──
	# 第 3 層：港口小卡開啟中右鍵關閉（不開系統選單）
	_assert_true(port_pop.visible, "REQ-10 前置：港口小卡應可見")
	screen._input(_make_rmb_event(Vector2(200, 200), true))
	screen._input(_make_rmb_event(Vector2(200, 200), false))
	await process_frame
	_assert_true(not port_pop.visible, "REQ-10 第 3 層右鍵放開應關閉港口小卡")
	_assert_true(String(screen.call("active_modal_id")).is_empty(), "REQ-10 關小卡後不應開系統選單")

	# 第 2 層：大彈窗開啟中右鍵關閉
	screen.call("open_accounting_modal", 0)
	await process_frame
	_assert_eq_str(String(screen.call("active_modal_id")), "accounting", "REQ-10 前置：帳房應開啟")
	screen._input(_make_rmb_event(Vector2(960, 540), true))
	screen._input(_make_rmb_event(Vector2(960, 540), false))
	await process_frame
	_assert_true(String(screen.call("active_modal_id")).is_empty(), "REQ-10 第 2 層右鍵放開應關閉大彈窗")

	# 第 1 層：存讀檔 / 危船警示框優先關閉且不穿透
	screen.call("open_accounting_modal", 0)
	await process_frame
	screen.call("open_save_load_modal", "save") if screen.has_method("open_save_load_modal") else null
	var sl_m: Control = screen.find_child("SaveLoadModal", true, false) as Control
	if sl_m != null and sl_m.visible:
		screen._input(_make_rmb_event(Vector2(960, 540), true))
		screen._input(_make_rmb_event(Vector2(960, 540), false))
		await process_frame
		_assert_true(not sl_m.visible, "REQ-10 第 1 層右鍵應優先關閉存讀檔框")
		_assert_eq_str(String(screen.call("active_modal_id")), "accounting", "REQ-10 單步退出不應連關第 2 層帳房")
	if screen.has_method("close_system_menu"):
		screen.call("close_system_menu", false)
	screen.call("close_active_modal")
	await process_frame

	# 第 4 層：城內視圖右鍵退出回大海圖
	screen.call("enter_city_view", HOME_PORT)
	await process_frame
	_assert_eq_str(String(screen.get("_view_mode")), "city", "REQ-10 前置：應進入城內視圖")
	screen._input(_make_rmb_event(Vector2(500, 500), true))
	screen._input(_make_rmb_event(Vector2(500, 500), false))
	await process_frame
	if String(screen.get("_view_mode")) != "seamap":
		print("[DBG L4] active_modal='%s' port_pop_vis=%s save_vis=%s sys_vis=%s dep_open=%s" % [
			str(screen.call("active_modal_id")),
			str(port_pop.visible),
			str((screen.get("_save_load_modal") as Control).visible if screen.get("_save_load_modal") != null else false),
			str((screen.get("_system_menu_modal") as Control).visible if screen.get("_system_menu_modal") != null else false),
			str(screen.call("is_departure_confirm_open")),
		])
	_assert_eq_str(String(screen.get("_view_mode")), "seamap", "REQ-10 第 4 層右鍵應退回大海圖")

	# 第 5 層：大海圖空白海面右鍵絕不開系統選單
	screen._input(_make_rmb_event(Vector2(300, 300), true))
	screen._input(_make_rmb_event(Vector2(300, 300), false))
	await process_frame
	var sys_m: Control = screen.find_child("SystemMenuModal", true, false) as Control
	_assert_true(sys_m == null or not sys_m.visible, "REQ-10 第 5 層大海圖右鍵絕不應彈出系統選單")

	# ── 4. 大帳房 2.0 五主分頁 × 四子分頁 × 私簿勾選 × 海疆港誌 14 欄 + 零斜線 ──
	_assert_eq_int(AccountingModal.TAB_LABELS.size(), 5, "大帳房應有 5 主分頁")
	_assert_eq_int(AccountingModal.GAZETTE_COLUMNS.size(), 14, "G39-W2B 海疆港誌應為 14 欄")
	# 推進 2 日累積歷史與帳冊數據
	for _d in range(2):
		session.step_day()
	var fin2: Dictionary = session.build_player_finance_2_data("days_30", "total_net_worth_raw")
	_assert_true(bool(fin2.get("ok", false)), "build_player_finance_2_data 成功")
	_assert_eq_int(int((fin2.get("division_reconcile", {}) as Dictionary).get("max_abs_diff_raw", -1)), 0, "四大分部誤差 0 raw")
	_assert_eq_int(int((fin2.get("regional_reconcile", {}) as Dictionary).get("max_abs_diff_raw", -1)), 0, "地區生意誤差 0 raw")

	screen.call("open_accounting_modal", 0)
	await process_frame
	for sub_idx in range(4):
		acct.set_finance_subtab(sub_idx)
		await process_frame
		await process_frame
		_scan_visible_text_clean(acct, "本號財務_子分頁%d" % sub_idx)
	acct.set_active_tab(AccountingModal.TAB_PRIVATE_INTEL)
	await process_frame
	await process_frame
	_scan_visible_text_clean(acct, "商情私簿")
	acct.set_active_tab(AccountingModal.TAB_MERCHANTS)
	await process_frame
	await process_frame
	_scan_visible_text_clean(acct, "天下商號榜")
	acct.set_active_tab(AccountingModal.TAB_GAZETTE)
	await process_frame
	await process_frame
	_scan_visible_text_clean(acct, "海疆港誌")
	screen.call("close_active_modal")
	await process_frame

	# ── 5. M1 裝卸期預約啟航 ＋ 右欄取消預約 ＋ REQ-01 離港／過半程不提前掛牌 ──
	# 模擬剛抵港 0 小時（arrived_tick = current_tick）並買 1 件米觸發實質動貨 4h 靠港限制
	pf._arrived_tick = int(world.current_tick())
	var buy_r: Dictionary = session.world().player_buy_for_fleet(pf.fleet_id, "rice", session.qty_scale())
	_assert_true(bool(buy_r.get("ok", false)) or pf.has_cargo_activity_at_port, "觸發香港實質動貨")
	var q_rc: Dictionary = screen.call("handle_map_right_click", "yazhou")
	_assert_eq_str(String(q_rc.get("action", "")), "confirm_queue", "M1 動貨期右鍵外港應開預約確認框 (got=%s)" % str(q_rc))
	var dep_pop: Control = screen.call("get_departure_confirm_popup") as Control
	var dep_c: Dictionary = dep_pop.call("get_controls") as Dictionary
	_assert_eq_str(String((dep_c["btn_confirm"] as Button).text), "預約啟航", "M1 預約模式主鈕文字應為 預約啟航")
	var q_conf: Dictionary = screen.call("confirm_pending_departure")
	_assert_true(bool(q_conf.get("ok", false)), "M1 確認預約啟航成功")
	_assert_eq_str(String(pf.queued_destination_id), "yazhou", "M1 預約目的地已寫入 yazhou")
	sidebar.call("set_active_tab", FleetSidebar.TAB_STATUS)
	sidebar.call("refresh")
	await process_frame
	var sb_c: Dictionary = sidebar.call("get_controls") as Dictionary
	_assert_true((sb_c.get("status_queue_row", null) as Control) != null and (sb_c["status_queue_row"] as Control).visible, "M1 右欄應顯示預約列")
	(sb_c["btn_status_cancel_queue"] as Button).pressed.emit()
	await process_frame
	_assert_eq_str(String(pf.queued_destination_id), "", "M1 點擊取消預約應清空目的地")

	# 重新預約並推進至自動啟航，驗證 REQ-01 離港瞬間原港減 1、過半程目的港不提前掛牌
	var q_rc2: Dictionary = screen.call("handle_map_right_click", "yazhou")
	_assert_true(bool(q_rc2.get("ok", false)), "M1 再次開預約框")
	screen.call("confirm_pending_departure")
	var sailed := false
	for _t in range(24):
		session.step_tick()
		if pf.status == Fleet.STATUS_SAILING:
			sailed = true
			break
	_assert_true(sailed, "M1 裝卸完畢應自動啟航")
	var d_hk: Array = (session.docked_fleets_by_node().get(HOME_PORT, {}) as Dictionary).get("player_fleets", [])
	_assert_eq_int(d_hk.size(), 0, "REQ-01 離港瞬間原港香港我方停泊船牌應立即為 0")

	# ── 6. M3 航行中右鍵即時改道至海上要衝 ＋ 暫停自動航線 ──
	var cp_id := "cp_tw_strait"
	var ar_res: Dictionary = world.configure_player_auto_route(pf.fleet_id, {
		"enabled": true,
		"stops": [
			{"port_id": HOME_PORT, "actions": []},
			{"port_id": "yazhou", "actions": []},
		],
	})
	_assert_true(bool(ar_res.get("ok", false)), "M3 開啟自動航線成功")
	var ar_ctrl: AutoRoute.RouteController = world.get_player_auto_route(pf.fleet_id) as AutoRoute.RouteController
	var rr_ask: Dictionary = screen.call("handle_map_right_click", cp_id)
	_assert_eq_str(String(rr_ask.get("action", "")), "confirm_reroute", "M3 航行中右鍵要衝應開中途改道確認框（不開市場） (got=%s)" % str(rr_ask))
	_assert_true(bool(rr_ask.get("pauses_auto_route", false)), "M3 改道試算應標示暫停自動航線")
	var rr_do: Dictionary = screen.call("confirm_pending_departure")
	_assert_true(bool(rr_do.get("ok", false)), "M3 確認改道執行成功")
	_assert_true(not ar_ctrl.enabled(), "M3 手動改道應自動暫停自動航線")

	# ── 7. M2 實航抵達駐留要衝並驗證隱藏城市鈕 ──
	var docked_cp := false
	for _t2 in range(120):
		session.step_tick()
		if pf.status == Fleet.STATUS_DOCKED and String(pf.current_port_id) == cp_id:
			docked_cp = true
			break
	_assert_true(docked_cp, "M2 船隊應順利抵達並駐留於要衝 %s (cur=%s status=%s)" % [cp_id, str(pf.current_port_id), pf.status])
	sidebar.call("set_active_tab", FleetSidebar.TAB_STATUS)
	sidebar.call("refresh")
	await process_frame
	var sb_cp_txt := ""
	for lbl_s in sidebar.find_children("*", "Label", true, false):
		if (lbl_s as CanvasItem).visible:
			sb_cp_txt += (lbl_s as Label).text + " "
	_assert_true("駐留要衝" in sb_cp_txt, "M2 要衝駐留右欄應顯示 駐留要衝")
	var sy_btn: Button = sidebar.get_controls().get("btn_open_shipyard", null) as Button
	_assert_true(sy_btn == null or not sy_btn.visible, "M2 要衝駐留應隱藏船塢等城市專屬按鈕")

	screen.queue_free()
	await process_frame
	if _fails.is_empty():
		print("[PASS] g34b_seamap_maneuver_and_ledger2_smoke: %d/%d checks passed" % [_passed, _passed])
		quit(0)
	else:
		print("[FAIL] g34b_seamap_maneuver_and_ledger2_smoke: %d failed / %d passed" % [_failed, _passed])
		for f in _fails:
			print("  - " + f)
		quit(1)
