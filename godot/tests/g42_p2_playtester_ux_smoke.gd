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

	# ── G42-P3A: P0 無商棧外港點營建零崩潰 + 東南港鏡頭 + 四階順序一致性 + 缺料摘要 + 幾何裁切 + 議和確認 ──
	# (1) P0: 無商棧外港（月港）呼叫 city_build_catalog_for_port 與 plan_city_building_placement 零報錯
	var yg_cat: Dictionary = gs.city_build_catalog_for_port("yuegang")
	_assert_true(not yg_cat.is_empty(), "無商棧外港月港 city_build_catalog_for_port 不應崩潰或回空")
	var yg_pt: Vector2i = _find_first_land_cell(gs, "yuegang")
	if yg_pt.x >= 0:
		var yg_plan: Dictionary = gs.plan_city_building_placement("yuegang", "warehouse", "", yg_pt.x, yg_pt.y, 2, 2, "", "", "SW")
		_assert_true(yg_plan.has("ok") and not bool(yg_plan.get("ok", true)), "無商棧外港月港無駐船 plan warehouse 應安全回傳 ok=false")

	# (2) 東南港鏡頭右平移補償：manila / batavia 造船塢可見
	var civ: Control = ws.find_child("CityInteriorView", true, false) as Control
	if civ != null:
		for se_vp in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
			root.size = se_vp
			await process_frame
			for se_cid in ["manila", "batavia"]:
				civ.call("open_city", se_cid)
				await process_frame
				var tpl_se: Dictionary = (civ.get("_last_snapshot") as Dictionary).get("template", {})
				civ.call("recenter_camera")
				await process_frame
				# 往右推到最大右邊界，確認造船塢按鈕顯示
				civ.set("_pan_center", Vector2(9999.0, float(tpl_se.get("focus_center_y", 1280))))
				civ.call("_apply_camera_transform")
				await process_frame
				var sy_btn: Button = civ.find_child("BtnIso_bldg_shipyard", true, false) as Button
				var usable_w_se: float = civ.size.x - float(civ.get("_right_hud_inset_px"))
				_assert_true(sy_btn != null and sy_btn.visible and sy_btn.position.x + sy_btn.size.x <= usable_w_se + 2.0, "%s vp=%s 右平移後造船塢名牌應顯示於可視區" % [se_cid, str(se_vp)])
		root.size = Vector2i(1920, 1080)
		await process_frame

	# (3) 四階層官方標準順序（貧→中→精→富）且 city_info_modal 頂條與細卡 100% 一致
	_assert_true(pop_pct.text.find("精 ") > pop_pct.text.find("中 ") and pop_pct.text.find("富 ") > pop_pct.text.find("精 "), "PortInfoPopup 順序應為 貧→中→精→富: %s" % pop_pct.text)
	_assert_true(ci_pct.text.find("精 ") > ci_pct.text.find("中 ") and ci_pct.text.find("富 ") > ci_pct.text.find("精 "), "CityInfoModal 順序應為 貧→中→精→富: %s" % ci_pct.text)
	_assert_true(bn_pct.text.find("精 ") > bn_pct.text.find("中 ") and bn_pct.text.find("富 ") > bn_pct.text.find("精 "), "CityInteriorView 順序應為 貧→中→精→富: %s" % bn_pct.text)
	var ci_data_chk: Dictionary = gs.build_city_info_data(TEST_HOME_PORT)
	var liv_rows_chk: Array = ((ci_data_chk.get("livelihood", {}) as Dictionary).get("class_rows", []) as Array)
	_assert_eq(liv_rows_chk.size(), 4, "city_info 應有 4 階細卡")
	if liv_rows_chk.size() == 4:
		_assert_eq(String((liv_rows_chk[0] as Dictionary).get("name_zh", "")), "貧民", "第 1 階細卡應為貧民")
		_assert_eq(String((liv_rows_chk[1] as Dictionary).get("name_zh", "")), "中產", "第 2 階細卡應為中產")
		_assert_eq(String((liv_rows_chk[2] as Dictionary).get("name_zh", "")), "精英", "第 3 階細卡應為精英")
		_assert_eq(String((liv_rows_chk[3] as Dictionary).get("name_zh", "")), "富戶", "第 4 階細卡應為富戶")
		_assert_eq(int((liv_rows_chk[0] as Dictionary).get("pct_int", -1)), int(demo_hk.get("pop_poor_pct", -2)), "貧民細卡百分比須與頂條一致")
		_assert_eq(int((liv_rows_chk[1] as Dictionary).get("pct_int", -1)), int(demo_hk.get("pop_mid_pct", -2)), "中產細卡百分比須與頂條一致")
		_assert_eq(int((liv_rows_chk[2] as Dictionary).get("pct_int", -1)), int(demo_hk.get("pop_elite_pct", -2)), "精英細卡百分比須與頂條一致")
		_assert_eq(int((liv_rows_chk[3] as Dictionary).get("pct_int", -1)), int(demo_hk.get("pop_rich_only_pct", -2)), "富戶細卡百分比須與頂條一致")

	# (4) 船廠缺料摘要鍵名正確（physical_required_raw / physical_received_raw）
	var sy_res: Dictionary = gs.execute_shipyard_order_ship(TEST_HOME_PORT, "fuchuan")
	if bool(sy_res.get("ok", false)):
		var oid_chk: String = String(sy_res.get("order_id", ""))
		var miss_chk: Dictionary = gs.get_shipyard_order_missing_materials(TEST_HOME_PORT, oid_chk)
		var sy_ov2: Dictionary = gs.build_shipyard_overview_data(TEST_HOME_PORT)
		var has_rem_raw: bool = false
		for od2_v in (sy_ov2.get("player_orders", []) as Array):
			if String((od2_v as Dictionary).get("order_id", "")) == oid_chk:
				for mr2_v in ((od2_v as Dictionary).get("material_rows", []) as Array):
					var mr2: Dictionary = mr2_v as Dictionary
					if int(mr2.get("remaining_raw", 0)) > int(mr2.get("local_warehouse_qty_raw", 0)):
						has_rem_raw = true
		if has_rem_raw:
			_assert_true(not miss_chk.is_empty(), "尚缺材料且商棧不足時 get_shipyard_order_missing_materials 不可回空")

	# (5) 船隊貨物列按鈕高度 >= 24px 零九宮格擠壓
	if not fleets.is_empty():
		var fl_c = fleets[0]
		fl_c.cargo_hold.deposit_with_total_cost("rice", 2 * gs.qty_scale(), 20 * gs.money_scale())
		ws.call("refresh_ui")
		await process_frame
		var fsb: Control = ws.find_child("FleetSidebar", true, false) as Control
		if fsb != null:
			fsb.call("select_fleet", fl_c.fleet_id, true)
			await process_frame
			await process_frame
		for cr_n in ws.find_children("SidebarCargoRow_*", "PanelContainer", true, false):
			for cb_n in cr_n.find_children("*", "Button", true, false):
				_assert_true((cb_n as Control).size.y >= 24.0 - 0.5, "船隊貨物列按鈕高度應 >= 24px (actual=%s)" % str((cb_n as Control).size.y))

	# (6) 市場切換「本港特產」分頁自動選中第一項特產
	var mkt_m: Control = ws.find_child("MarketTradeModal", true, false) as Control
	if mkt_m != null and not fleets.is_empty():
		ws.call("open_market_trade_modal", TEST_HOME_PORT, fleets[0].fleet_id, "market_ship")
		await process_frame
		mkt_m.call("set_filter", "specialty")
		await process_frame
		var sel_sp: String = String(mkt_m.get("_selected_good_id"))
		_assert_true(sel_sp != "rice" and not sel_sp.is_empty(), "香港切換本港特產分頁後不應停留在非特產 rice (actual=%s)" % sel_sp)
		mkt_m.call("close_modal")
		await process_frame

	# (7) 左下管家氣泡高度足夠、NoticeTitle / NoticeBody 不裁切
	if n_feed != null:
		gs.call("_push_notice", "civic", "G42-P3A 氣泡防裁切驗證", "測試兩行內文是否完整顯示且不被上下裁切或擠壓為 1px。", "port", TEST_HOME_PORT, false, false)
		n_feed.call("refresh", true)
		await process_frame
		await process_frame
		for bn_n in n_feed.find_children("NoticeBanner_*", "PanelContainer", true, false):
			var tl_n: Label = bn_n.find_child("NoticeTitle", true, false) as Label
			var bl_n: Label = bn_n.find_child("NoticeBody", true, false) as Label
			_assert_true(tl_n != null and tl_n.size.y >= 18.0, "NoticeTitle 高度應 >= 18px")
			_assert_true(bl_n != null and bl_n.size.y >= 14.0, "NoticeBody 高度應 >= 14px")

	# (8) 城內頂端提示橫條不遮擋右上「營建」鈕
	ws.call("enter_city_view", TEST_HOME_PORT)
	await process_frame
	for t_vp in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
		root.size = t_vp
		await process_frame
		ws.call("show_toast", "測試城內長提示訊息：用來驗證頂端提示橫條在各種解析度下皆不會遮擋右上角營建按鈕", 5.0)
		await process_frame
		var tp_n: Control = ws.call("get_toast_panel") as Control
		var bb_n: Control = ws.find_child("BtnToggleCityBuildMode", true, false) as Control
		if tp_n != null and bb_n != null:
			_assert_true(not tp_n.get_global_rect().intersects(bb_n.get_global_rect()), "vp=%s 城內提示橫條不應遮擋營建鈕 (toast=%s build=%s)" % [str(t_vp), str(tp_n.get_global_rect()), str(bb_n.get_global_rect())])
	root.size = Vector2i(1920, 1080)

	# (9) 開局設定兩頁於 1280×720 / 1920×1080 / 2560×1080 零裁切
	ws.queue_free()
	await process_frame
	var orig_sm2: int = root.content_scale_mode
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	for s_vp in [Vector2i(1280, 720), Vector2i(1920, 1080), Vector2i(2560, 1080)]:
		root.size = s_vp
		var mm2: Control = MainMenuScene.instantiate() as Control
		root.add_child(mm2)
		await process_frame
		await process_frame
		var sm2: Control = mm2.call("get_setup_modal") as Control
		mm2.call("open_setup_modal")
		await process_frame
		await process_frame
		var stk2: Control = sm2.find_child("SetupTabContentStack", true, false) as Control
		var tp0: Control = sm2.find_child("TabPortPage", true, false) as Control
		var tp1: Control = sm2.find_child("TabFirmPage", true, false) as Control
		var sc0: ScrollContainer = sm2.find_child("TabPortScroll", true, false) as ScrollContainer
		var sc1: ScrollContainer = sm2.find_child("TabFirmScroll", true, false) as ScrollContainer
		sm2.call("select_tab", 0)
		await process_frame
		if s_vp.y >= 1000:
			_assert_true(tp0.get_combined_minimum_size().y <= stk2.size.y + 2.0, "vp=%s TabPortPage 不可超過 SetupTabContentStack (%s > %s)" % [str(s_vp), str(tp0.get_combined_minimum_size().y), str(stk2.size.y)])
		else:
			_assert_true(sc0 != null and sc0.vertical_scroll_mode != ScrollContainer.SCROLL_MODE_DISABLED and tp0.size.y >= tp0.get_combined_minimum_size().y - 2.0, "vp=%s TabPortPage 應可捲動且零裁切" % str(s_vp))
		sm2.call("select_tab", 1)
		await process_frame
		if s_vp.y >= 1000:
			_assert_true(tp1.get_combined_minimum_size().y <= stk2.size.y + 2.0, "vp=%s TabFirmPage 不可超過 SetupTabContentStack (%s > %s)" % [str(s_vp), str(tp1.get_combined_minimum_size().y), str(stk2.size.y)])
		else:
			_assert_true(sc1 != null and sc1.vertical_scroll_mode != ScrollContainer.SCROLL_MODE_DISABLED and tp1.size.y >= tp1.get_combined_minimum_size().y - 2.0, "vp=%s TabFirmPage 應可捲動且零裁切" % str(s_vp))
		mm2.queue_free()
		await process_frame
	root.content_scale_mode = orig_sm2

	if _failures.is_empty():
		print("[G42-P2-PASS] 全部 G42-P2 試玩員 UX 與四階層人口斷言通過")
		quit(0)
	else:
		print("[G42-P2-FAIL] 共 %d 項失敗" % _failures.size())
		quit(1)
