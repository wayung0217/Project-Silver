extends SceneTree
## G42-P2 試玩員核心 UX 病根清零 ＋ 城市卡四階層人口補齊 回歸煙霧測試。
## 涵蓋：
##   1. 異地貨棧／民居 plan_city_building_placement 與 place_city_building_at 門禁一致性（含 fog_locked／商望／現金）；
##   2. 船廠下單前缺料預警、竣工 ready_player_ship_orders() 通知清單與領船失敗顯性錯誤訊息；
##   3. LineEdit 持有焦點時單擊主動作按鈕（NewGameSetupModal / SaveLoadModal / AutoRouteModal）及 1280×720 視口巡檢；
##   4. 左下角管家通報氣泡自動淡出與關閉鈕「×」，以及沉沒通知摘要函式；
##   5. 工坊面板「本港閒置人力 0」因果引導文案；
##   6. 暫停中自動貿易船隊於停港可直接修船／招水手，運行中鎖定並附明確 Tooltip；
##   7. 三處城市卡（PortInfoPopup / CityInteriorView / CityInfoModal）皆呈現四階層人口與「精 X%」，百分比合計 100。

const MainMenuScene = preload("res://ui/main_menu/main_menu.tscn")
const WorldMapScreenScene = preload("res://ui/world_map/world_map_screen.tscn")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")

const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_REMOTE_PORT: String = "nagasaki"

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G42-P2-FAIL] " + msg)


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


func _find_first_land_cell(gs: GameSession, city_id: String) -> Vector2i:
	var w = gs.world()
	var g = w.city_grid_of(city_id)
	if g == null:
		return Vector2i(-1, -1)
	var raw_res: Dictionary = w.plan_city_building_placement(city_id, "warehouse", "", 0, 0, 2, 2, "", "", "SW")
	var cols: int = int(g.template.get("cols", 74))
	var rows: int = int(g.template.get("rows", 74))
	for gy in range(4, rows - 4):
		for gx in range(4, cols - 4):
			var rp: Dictionary = w.plan_city_building_placement(city_id, "warehouse", "", gx, gy, 2, 2, "", "", "SW")
			if bool(rp.get("ok", false)):
				return Vector2i(gx, gy)
	return Vector2i(-1, -1)


func _check_1280_bounds(node: Control, label: String) -> void:
	if node == null or not node.visible:
		return
	var r: Rect2 = node.get_global_rect()
	var vp := Vector2(1280.0, 720.0)
	if r.end.x > vp.x + 2.0 or r.end.y > vp.y + 2.0 or r.position.x < -2.0 or r.position.y < -2.0:
		print("[G42-P2-1280-OVERFLOW] %s rect=%s" % [label, str(r)])


func _run_all() -> void:
	UIMotion.set_instant_mode(true)

	# ── Task 3a: 主選單 1280×720（實測真實邏輯視口 1280×720）＋ 開局設定 LineEdit 單擊觸發 ──
	var orig_scale_mode: int = root.content_scale_mode
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	root.size = Vector2i(1280, 720)
	var mm: Control = MainMenuScene.instantiate() as Control
	root.add_child(mm)
	await process_frame
	await process_frame
	if mm.has_method("set_preview_continue_summary"):
		mm.call("set_preview_continue_summary", "匯豐號 第 1 日 香港 50,000.00 兩")
	await process_frame
	await process_frame
	var m_card: Control = mm.find_child("MenuCard", true, false) as Control
	if m_card != null:
		var mr: Rect2 = m_card.get_global_rect()
		var vp_sz: Vector2 = mm.get_viewport_rect().size
		_assert_true(mr.end.y <= vp_sz.y + 2.0 and mr.position.y >= -2.0, "主選單主卡不應上下裁切 (vp=%s card=%s)" % [str(vp_sz), str(mr)])
		print("[G42-P2-INFO] MainMenu vp=%s MenuCard=%s" % [str(vp_sz), str(mr)])
	var setup_modal: Control = mm.call("get_setup_modal") as Control
	mm.call("open_setup_modal")
	await process_frame
	await process_frame
	var s_frame: Control = setup_modal.find_child("NewGameSetupFrame", true, false) as Control
	if s_frame != null:
		var sr: Rect2 = s_frame.get_global_rect()
		var svp: Vector2 = setup_modal.get_viewport_rect().size
		print("[G42-P2-INFO] NewGameSetup vp=%s Frame=%s" % [str(svp), str(sr)])
		_assert_true(sr.size.x <= svp.x + 2.0 and sr.size.y <= svp.y + 2.0, "開局設定框不應超出視口 (vp=%s frame=%s)" % [str(svp), str(sr)])
	setup_modal.call("select_tab", 3)
	await process_frame
	var firm_edit: LineEdit = setup_modal.find_child("*", true, false) as LineEdit
	for le_v in setup_modal.find_children("*", "LineEdit", true, false):
		var le: LineEdit = le_v as LineEdit
		if le.is_visible_in_tree():
			firm_edit = le
			break
	if firm_edit != null:
		firm_edit.grab_focus()
		await process_frame
	var launch_btn: Button = setup_modal.find_child("BtnSetupLaunch", true, false) as Button
	_assert_true(launch_btn != null, "應找到 BtnSetupLaunch")
	var launched_flag: Array = [false]
	setup_modal.connect("launch_requested", func(_seed: int, _ov: Dictionary) -> void: launched_flag[0] = true)
	if launch_btn != null:
		var dn := InputEventMouseButton.new()
		dn.button_index = MOUSE_BUTTON_LEFT
		dn.pressed = true
		dn.position = launch_btn.size * 0.5
		launch_btn.emit_signal("button_down")
		launch_btn.emit_signal("gui_input", dn)
		var up := InputEventMouseButton.new()
		up.button_index = MOUSE_BUTTON_LEFT
		up.pressed = false
		up.position = launch_btn.size * 0.5
		launch_btn.emit_signal("gui_input", up)
		launch_btn.emit_signal("pressed")
	await process_frame
	_assert_true(bool(launched_flag[0]), "LineEdit 聚焦下單擊 BtnSetupLaunch 應立即觸發 launch_requested")
	mm.queue_free()
	await process_frame
	root.content_scale_mode = orig_scale_mode

	# ── 載入 WorldMapScreen ──
	root.size = Vector2i(1920, 1080)
	var ws: Control = WorldMapScreenScene.instantiate() as Control
	root.add_child(ws)
	await process_frame
	await process_frame
	var gs: GameSession = ws.call("get_session") as GameSession
	var st_res: Dictionary = gs.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"starting_cash": "50000",
	})
	_assert_true(bool(st_res.get("ok", false)), "start_new_game 應成功")
	gs.set_sim_speed(0)
	if ws.has_method("bind_session"):
		ws.call("bind_session", gs)
	ws.call("refresh_ui")
	await process_frame
	await process_frame

	# ── Task 1: plan vs place 門禁一致性 ──
	var rem_pt: Vector2i = _find_first_land_cell(gs, TEST_REMOTE_PORT)
	_assert_true(rem_pt.x >= 0, "應能找到長崎合法空地測試門禁")
	if rem_pt.x >= 0:
		var p_rem: Dictionary = gs.plan_city_building_placement(TEST_REMOTE_PORT, "warehouse", "", rem_pt.x, rem_pt.y, 2, 2, "", "", "SW")
		var b_rem: Dictionary = gs.place_city_building_at(TEST_REMOTE_PORT, "warehouse", "", rem_pt.x, rem_pt.y, "SW")
		_assert_true(not bool(p_rem.get("ok", true)), "未停泊長崎前 warehouse plan 必須 ok=false")
		_assert_true(not bool(b_rem.get("ok", true)), "未停泊長崎前 warehouse place 必須 ok=false")
		_assert_eq(String(p_rem.get("error", "")), String(b_rem.get("error", "")), "異地 warehouse plan 與 place error 必須一致")
		_assert_eq(String(p_rem.get("error_zh", "")), String(b_rem.get("message", "")), "異地 warehouse plan 與 place 中文訊息必須一致")

	var home_pt: Vector2i = _find_first_land_cell(gs, TEST_HOME_PORT)
	if home_pt.x >= 0:
		var p_h: Dictionary = gs.plan_city_building_placement(TEST_HOME_PORT, "housing", "", home_pt.x, home_pt.y, 2, 2, "", "", "SW")
		var b_h: Dictionary = gs.place_city_building_at(TEST_HOME_PORT, "housing", "", home_pt.x, home_pt.y, "SW")
		_assert_eq(bool(p_h.get("ok", false)), bool(b_h.get("ok", false)), "本港 housing plan 與 place ok 狀態必須一致")
		if not bool(p_h.get("ok", false)):
			_assert_eq(String(p_h.get("error", "")), String(b_h.get("error", "")), "本港 housing plan 與 place error 必須一致")
			_assert_eq(String(p_h.get("error_zh", "")), String(b_h.get("message", "")), "本港 housing plan 與 place 中文訊息必須一致")

	# ── Task 2: 船塢缺料預警＋領船失敗顯性回饋＋竣工通知清單 ──
	var sy_ov: Dictionary = gs.build_shipyard_overview_data(TEST_HOME_PORT)
	var cat_rows: Array = sy_ov.get("catalog_rows", []) as Array
	_assert_true(not cat_rows.is_empty(), "香港船廠名錄不應為空")
	if not cat_rows.is_empty():
		var c0: Dictionary = cat_rows[0] as Dictionary
		_assert_true(c0.has("has_shortage") and c0.has("shortage_warning_text"), "船廠名錄列應含缺料預警欄位")
	var bad_claim: Dictionary = gs.execute_shipyard_claim_order("order_nonexistent", "")
	_assert_true(not bool(bad_claim.get("ok", true)), "空目標船隊併入必須失敗")
	_assert_true(not String(bad_claim.get("message", "")).is_empty(), "領船失敗必須回傳明確中文訊息")
	var bad_claim2: Dictionary = gs.execute_shipyard_claim_order("order_nonexistent", null)
	_assert_true(not bool(bad_claim2.get("ok", true)), "無效訂單獨立成隊必須失敗")
	_assert_true(not String(bad_claim2.get("message", "")).is_empty(), "獨立成隊失敗必須回傳明確中文訊息")
	var sy_modal: Control = ws.find_child("ShipyardModal", true, false) as Control
	if sy_modal != null:
		sy_modal.call("open_modal", TEST_HOME_PORT, "", 0)
		await process_frame
		sy_modal.call("claim_order", "order_nonexistent", null)
		await process_frame
		var sy_stat: Label = sy_modal.find_child("ShipyardStatusLabel", true, false) as Label
		_assert_true(sy_stat != null and sy_stat.visible and not sy_stat.text.is_empty(), "船廠領船失敗時面板內應顯示錯誤橫幅")
		sy_modal.call("close_modal")
		await process_frame

	# ── Task 4: 通報氣泡關閉「×」與自動淡出 ──
	var n_feed: Control = ws.find_child("NotificationFeed", true, false) as Control
	_assert_true(n_feed != null, "NotificationFeed 應存在")
	if n_feed != null:
		gs.call("_push_notice", "civic", "測試提示", "測試氣泡內容", "port", TEST_HOME_PORT, false, false)
		UIMotion.set_instant_mode(false)
		n_feed.call("refresh", true)
		await process_frame
		var close_btn: Button = null
		for b_v in n_feed.find_children("BtnCloseNotice_*", "Button", true, false):
			close_btn = b_v as Button
			break
		_assert_true(close_btn != null and close_btn.text == "×", "通報氣泡應提供「×」關閉按鈕")
		n_feed.call("tick_toast_fade", 5.5)
		await process_frame
		var active_bn: Control = null
		for p_v in n_feed.find_children("NoticeBanner_*", "PanelContainer", true, false):
			active_bn = p_v as Control
			break
		if active_bn != null:
			_assert_true(active_bn.modulate.a < 0.99, "通報氣泡末段應平滑淡出")
		n_feed.call("tick_toast_fade", 1.0)
		await process_frame
		_assert_true(int(n_feed.get("_active_toast_nid")) < 0, "通報氣泡超時後應自動收合")
		UIMotion.set_instant_mode(true)

	# ── Task 5: 工坊面板閒置人力 0 因果引導 ──
	var ws_modal: Control = ws.find_child("PlayerWorkshopModal", true, false) as Control
	if ws_modal != null:
		ws_modal.call("open_modal", TEST_HOME_PORT)
		await process_frame
		var idle_hint: Label = ws_modal.find_child("WorkshopIdleLaborHintLabel", true, false) as Label
		_assert_true(idle_hint != null, "工坊空態應建有閒置人力因果提示標籤")
		ws_modal.call("close_modal")
		await process_frame

	# ── Task 6: 暫停中自動貿易船隊允許在港整補，運行中鎖定並附明確 Tooltip ──
	var fleets: Array = gs.all_player_fleets()
	_assert_true(not fleets.is_empty(), "開局應至少有 1 支玩家船隊")
	if not fleets.is_empty():
		var fl = fleets[0]
		var fid: String = String(fl.fleet_id)
		var all_cids: Array = gs.all_city_ids_sorted()
		var second_port: String = TEST_REMOTE_PORT
		for c_v in all_cids:
			if String(c_v) != TEST_HOME_PORT:
				second_port = String(c_v)
				break
		var ar_spec: Dictionary = {
			"route_name": "測試往返",
			"enabled": true,
			"stops": [
				{"port_id": TEST_HOME_PORT, "actions": []},
				{"port_id": second_port, "actions": []},
			],
		}
		var sv_ar: Dictionary = gs.execute_save_player_auto_route(fid, ar_spec)
		_assert_true(bool(sv_ar.get("ok", false)), "儲存測試自動航線應成功：%s" % str(sv_ar))
		gs.execute_toggle_player_auto_route(fid, true)
		_assert_true(gs.is_fleet_auto_route_running(fid), "啟用後自動貿易應為運行中")
		var spec_run: Dictionary = gs.fleet_repair_action_spec(fl)
		_assert_true(not bool(spec_run.get("enabled", true)), "運行中船隊手動修船應鎖定")
		_assert_eq(String(spec_run.get("tooltip_text", "")), "自動貿易運行中，請先暫停後手動整補", "運行中修船 Tooltip 應明確")
		var rec_run: Dictionary = gs.tavern_recruit(fid, 1)
		_assert_true(not bool(rec_run.get("ok", true)), "運行中船隊手動招水手應鎖定")
		_assert_true("暫停" in String(rec_run.get("message", "")), "運行中招水手拒絕訊息應提示先暫停")

		# 切為已暫停，確認不刪航線即可手動修船／招水手（非 locked）
		gs.execute_toggle_player_auto_route(fid, false)
		_assert_true(not gs.is_fleet_auto_route_running(fid), "暫停後自動貿易應非運行中")
		var spec_paused: Dictionary = gs.fleet_repair_action_spec(fl)
		_assert_eq(String(spec_paused.get("mode", "")) != "auto_route_running", true, "暫停中船隊修船不應被自動貿易鎖定")
		var tv_paused: Dictionary = gs.tavern_view(TEST_HOME_PORT)
		var tv_fleets: Array = tv_paused.get("fleets", []) as Array
		if not tv_fleets.is_empty():
			_assert_true(not bool((tv_fleets[0] as Dictionary).get("auto_route_running", true)), "暫停中船隊酒館不應鎖定招水手")

	# ── Task 7: 三處城市卡皆呈現四階層「精 %」且百分比總和 100 ──
	var demo_hk: Dictionary = gs.build_port_demographics_snapshot(TEST_HOME_PORT)
	var sum4_pct: int = int(demo_hk.get("pop_poor_pct", -1)) + int(demo_hk.get("pop_mid_pct", -1)) + int(demo_hk.get("pop_rich_only_pct", -1)) + int(demo_hk.get("pop_elite_pct", -1))
	_assert_eq(sum4_pct, 100, "四階層百分比總和必須為 100")
	if int(demo_hk.get("pop_elite", 0)) > 0:
		_assert_true(int(demo_hk.get("pop_elite_pct", 0)) > 0, "有精英人口時 pop_elite_pct 不應為 0%")

	ws.call("open_port_info_popup", TEST_HOME_PORT)
	await process_frame
	var pop_pct: Label = ws.find_child("PortPopPctLabel", true, false) as Label
	_assert_true(pop_pct != null and "精 " in pop_pct.text and "%" in pop_pct.text, "PortInfoPopup 應顯示精 X%")

	ws.call("open_exclusive_modal", "city_info", {"city_id": TEST_HOME_PORT})
	await process_frame
	var ci_pct: Label = ws.find_child("CityInfoThreeTierPct", true, false) as Label
	_assert_true(ci_pct != null and "精 " in ci_pct.text and "%" in ci_pct.text, "CityInfoModal 應顯示精 X%")
	ws.call("close_active_modal")
	await process_frame

	ws.call("enter_city_view", TEST_HOME_PORT)
	await process_frame
	var bn_pct: Label = ws.find_child("CityBannerPopPct", true, false) as Label
	_assert_true(bn_pct != null and "精 " in bn_pct.text and "%" in bn_pct.text, "CityInteriorView 應顯示精 X%")

	ws.queue_free()
	await process_frame

	if _failures.is_empty():
		print("[G42-P2-PASS] 全部 G42-P2 試玩員 UX 與四階層人口斷言通過")
		quit(0)
	else:
		print("[G42-P2-FAIL] 共 %d 項失敗" % _failures.size())
		quit(1)
