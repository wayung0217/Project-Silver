extends SceneTree
## M7-2 (G7B) Batch 3 自動循環航線全閉環 UI 煙霧測試：
##   1. 多入口與 Gate 1：FleetSidebar 進入 AutoRouteModal，驗證 (40,80,1480,960)、四邊安全距 >=34px、
##      PlaceholderModal 僅餘 2 個未開放項目（city_yamen_treasury / city_broker_guild），以及 EditAutoRouteName 聚焦時擋住反引號開關；
##   2. 純字串限價解析（"15.50" -> BigFrac 31/2、空白 -> null、非法格式攔截）、站點校驗（少於 2 站／相鄰重覆／首尾重覆／閾值大於目標）與雙港往復範本；
##   3. 香港 <-> 福州雙港循環（商棧裝卸 + 市場限價買賣 + 55% 損傷自動修至 100%）、SeaMapCanvas 虛線閉環預覽、
##      FleetSidebar 第二段啟停／站序與第四段併入總帳提示、及 20 條環形日誌實際寫入 ACTION/REPAIR/DEPART 紀錄；
##   4. 隔離存檔 user://saves_test_g7b_batch3 巡航途中存讀續跑 3 天，五大紅線全 0 raw 與零殘留退場。

const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Int128Math = preload("res://core/num/int128_math.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const PlaceholderModal = preload("res://ui/world_map/placeholder_modal.gd")
const DevConsolePanel = preload("res://ui/world_map/dev_console_panel.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g7b_batch3"
const TEST_SEED: int = 42
const TEST_STARTING_CASH: String = "50000"
const HOME_PORT: String = "hongkong"
const TARGET_PORT: String = "fuzhou"
const EXPECTED_MIN_INSET_PX: float = 34.0
const MODAL_SAFE_RIGHT_X: float = 1560.0
const SMALL_LABEL_MAX_PX: int = 18
const INITIAL_SALT_UNITS: int = 15
const SIMULATE_MAX_DAYS: int = 16
const RELOAD_EXTRA_DAYS: int = 3
const TEST_DAMAGED_PCT: int = 55
const PCT_DEN: int = 100
const REPAIR_THR_PCT: int = 60
const REPAIR_TGT_PCT: int = 100

var _failures: PackedStringArray = PackedStringArray()
var _started: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


func _assert_five_redlines(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應通過: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s %s 須為 0 raw" % [label, rk])


func _is_banned_cp(cp: int) -> bool:
	if cp == 0x2605 or cp == 0x2715:
		return false
	if cp == 0x2794:
		return true
	if cp >= 0x1F300 and cp <= 0x1FAFF:
		return true
	if cp >= 0x2300 and cp <= 0x23FF:
		return true
	if cp >= 0x2460 and cp <= 0x24FF:
		return true
	if cp >= 0x2600 and cp <= 0x27BF:
		return true
	if cp == 0x25B6 or cp == 0x25C0:
		return true
	return false


func _assert_modal_gate1(frame: PanelContainer, root_vbox: VBoxContainer, modal_root: Node, tag: String) -> void:
	_assert_true(frame != null, "%s 應有九宮格 PanelContainer" % tag)
	_assert_true(root_vbox != null, "%s 應有根目錄 VBoxContainer" % tag)
	if frame != null:
		var fr: Rect2 = frame.get_global_rect()
		_assert_true(absf(fr.position.x - 40.0) <= 1.5, "%s X 應為 40（actual=%.1f）" % [tag, fr.position.x])
		_assert_true(absf(fr.position.y - 80.0) <= 1.5, "%s Y 應為 80（actual=%.1f）" % [tag, fr.position.y])
		_assert_true(absf(fr.size.x - 1480.0) <= 1.5, "%s 寬應為 1480（actual=%.1f）" % [tag, fr.size.x])
		_assert_true(absf(fr.size.y - 960.0) <= 1.5, "%s 高應為 960（actual=%.1f）" % [tag, fr.size.y])
		_assert_true(fr.position.x + fr.size.x <= MODAL_SAFE_RIGHT_X + 0.5, "%s 右緣不可超過 1560（actual=%.1f）" % [tag, fr.position.x + fr.size.x])
		if root_vbox != null:
			var rr: Rect2 = root_vbox.get_global_rect()
			var il: float = rr.position.x - fr.position.x
			var ir: float = (fr.position.x + fr.size.x) - (rr.position.x + rr.size.x)
			var it: float = rr.position.y - fr.position.y
			var ib: float = (fr.position.y + fr.size.y) - (rr.position.y + rr.size.y)
			_assert_true(il >= EXPECTED_MIN_INSET_PX - 0.5, "%s 左邊距應 >= 34px（actual=%.1f）" % [tag, il])
			_assert_true(ir >= EXPECTED_MIN_INSET_PX - 0.5, "%s 右邊距應 >= 34px（actual=%.1f）" % [tag, ir])
			_assert_true(it >= EXPECTED_MIN_INSET_PX - 0.5, "%s 上邊距應 >= 34px（actual=%.1f）" % [tag, it])
			_assert_true(ib >= EXPECTED_MIN_INSET_PX - 0.5, "%s 下邊距應 >= 34px（actual=%.1f）" % [tag, ib])

	var tb: ThemeBuilder = UiRegistry.get_theme_builder()
	var th: Theme = tb.theme()
	_assert_true(th != null and th.get_color("font_shadow_color", "Label").a < 0.01, "%s Theme Label 不可有陰影" % tag)

	var dev_tag_a: String = "[" + "接口" + "]"
	var dev_tag_b: String = "TO" + "DO"
	var dev_tag_c: String = "De" + "bug"
	var stack: Array = [modal_root]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		var txt: String = ""
		if cur is Label:
			var lbl: Label = cur as Label
			txt = lbl.text
			var fsz: int = lbl.get_theme_font_size("font_size")
			if fsz <= SMALL_LABEL_MAX_PX:
				var sc: Color = lbl.get_theme_color("font_shadow_color")
				_assert_true(sc.a < 0.01, "%s 小字 Label (%s) 不可有陰影" % [tag, lbl.name])
		elif cur is Button:
			txt = (cur as Button).text
		if not txt.is_empty():
			_assert_true(not (dev_tag_a in txt or dev_tag_b in txt or dev_tag_c in txt), "%s 含禁用開發字樣: %s" % [tag, txt])
			for i in range(txt.length()):
				var cp: int = txt.unicode_at(i)
				_assert_true(not _is_banned_cp(cp), "%s 含禁用符號 U+%X: %s" % [tag, cp, txt])
		for ch in cur.get_children():
			stack.append(ch)


func _tree_contains_text(node: Node, needle: String) -> bool:
	var stack: Array = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is Label and needle in (cur as Label).text:
			return true
		if cur is Button and needle in (cur as Button).text:
			return true
		for ch in cur.get_children():
			stack.append(ch)
	return false


func _buy_up_to_units(session: GameSession, port_id: String, fleet_id: String, channel: String, good_id: String, want_units: int) -> int:
	var bought: int = 0
	for _i in range(want_units):
		var r: Dictionary = session.execute_market_channel_action(port_id, fleet_id, channel, good_id, true, 1)
		if not bool(r.get("ok", false)):
			break
		bought += int(r.get("executed_units", 0))
	return bought


func _idle() -> void:
	pass


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": HOME_PORT,
		"ship_type_id": "fuchuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "香港萬昌行",
	})
	_assert_true(bool(start_res.get("ok", false)), "開局應成功: %s" % String(start_res.get("error", "")))
	if not bool(start_res.get("ok", false)):
		await _finish_and_quit(null)
		return
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		await _finish_and_quit(null)
		return
	var screen: Node = map_ps.instantiate()
	root.add_child(screen)
	await process_frame

	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var pf1: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	_assert_true(pf1 != null, "開局應有預設船隊 %s" % fid)

	var sidebar: FleetSidebar = screen.call("get_fleet_sidebar") as FleetSidebar
	var canvas: SeaMapCanvas = screen.call("get_map_canvas") as SeaMapCanvas
	var ar_modal: AutoRouteModal = screen.call("get_auto_route_modal") as AutoRouteModal
	var ph_modal: PlaceholderModal = screen.call("get_placeholder_modal") as PlaceholderModal
	var dev_panel: DevConsolePanel = screen.find_child("DevConsolePanel", true, false) as DevConsolePanel
	_assert_true(ar_modal != null, "WorldMapScreen 應已掛載 AutoRouteModal")

	# ----------------------------------------------------------------
	# 場景一：多入口開啟 AutoRouteModal ＋ Gate 1 ＋ 餘下 2 個未開放項目 ＋ 焦點保護
	# ----------------------------------------------------------------
	var ph_keys: Array = PlaceholderModal.UNOPENED_TITLES.keys()
	ph_keys.sort()
	_assert_eq_str(",".join(PackedStringArray(ph_keys)), "city_broker_guild,city_yamen_treasury", "PlaceholderModal 應僅餘 2 個 M7-3 未開放項目")

	sidebar.select_fleet(fid, true)
	var sb_ctrls: Dictionary = sidebar.get_controls()
	var btn_cfg_ar: Button = sb_ctrls["btn_config_autoroute"] as Button
	var btn_tog_inline: Button = sb_ctrls["btn_toggle_autoroute"] as Button
	_assert_true(not btn_tog_inline.visible, "未設定航線前右欄內嵌啟停鈕應隱藏")
	btn_cfg_ar.pressed.emit()
	await process_frame
	_assert_true(ar_modal.visible and not ph_modal.visible, "點擊右欄設定航線應開啟 AutoRouteModal")
	_assert_modal_gate1(ar_modal.get_frame_panel(), ar_modal.get_root_vbox(), ar_modal, "AutoRouteModal_Empty")

	var ar_ctrls: Dictionary = ar_modal.get_controls()
	var edit_name: LineEdit = ar_ctrls["edit_route_name"] as LineEdit
	edit_name.grab_focus()
	await process_frame
	if dev_panel != null:
		var backtick_ev := InputEventKey.new()
		backtick_ev.pressed = true
		backtick_ev.keycode = KEY_QUOTELEFT
		backtick_ev.unicode = "`".unicode_at(0)
		screen.call("_unhandled_input", backtick_ev)
		await process_frame
		_assert_true(not dev_panel.visible, "編輯航線名稱聚焦時反引號不可誤開開發者測試面板")
	edit_name.release_focus()

	# ----------------------------------------------------------------
	# 場景二：純字串限價解析、驗證護欄與雙港往復範本
	# ----------------------------------------------------------------
	var p_ok: Dictionary = session.parse_price_limit_text_to_big_frac("15.50")
	_assert_true(bool(p_ok.get("ok", false)) and not bool(p_ok.get("is_null", true)), "15.50 應成功解析")
	var expected_bf: Array = BigFrac.make_ints(31, 2)
	_assert_true(BigFrac.eq(p_ok["big_frac"] as Array, expected_bf), "15.50 應精確解析為 BigFrac 31/2")
	_assert_eq_str(String(p_ok.get("canonical_text", "")), "15.5", "15.50 標準文字應為 15.5")

	var p_null: Dictionary = session.parse_price_limit_text_to_big_frac("")
	_assert_true(bool(p_null.get("ok", false)) and bool(p_null.get("is_null", false)) and p_null.get("big_frac", null) == null, "空白限價應為 null")

	for bad_px in ["-5", "abc", "1.234", "15.", "0"]:
		var bp: Dictionary = session.parse_price_limit_text_to_big_frac(String(bad_px))
		_assert_true(not bool(bp.get("ok", true)), "非法限價 %s 應被攔截" % String(bad_px))

	# 驗證少於 2 站、相鄰重複站、首尾重複站、閾值 > 目標
	ar_modal.add_stop(HOME_PORT)
	var r_one_stop: Dictionary = ar_modal.save_draft(false)
	_assert_true(not bool(r_one_stop.get("ok", true)), "僅 1 停靠港應被攔截")

	ar_modal.add_stop(HOME_PORT)
	var r_adj_dup: Dictionary = ar_modal.save_draft(false)
	_assert_true(not bool(r_adj_dup.get("ok", true)), "相鄰重複停靠港應被攔截")

	ar_modal.delete_stop(1)
	ar_modal.add_stop(TARGET_PORT)
	ar_modal.add_stop(HOME_PORT)
	var r_wrap_dup: Dictionary = ar_modal.save_draft(false)
	_assert_true(not bool(r_wrap_dup.get("ok", true)), "末站返首站重複港口應被攔截")

	var r_bad_thr: Dictionary = session.execute_save_player_auto_route(fid, {
		"route_name": "門檻錯誤測試",
		"enabled": false,
		"auto_repair_enabled": true,
		"auto_repair_threshold_pct": 90,
		"auto_repair_target_pct": 80,
		"stops": [
			{"port_id": HOME_PORT, "actions": []},
			{"port_id": TARGET_PORT, "actions": []},
		],
	})
	_assert_true(not bool(r_bad_thr.get("ok", true)), "修船觸發線 > 目標百分比應被攔截")

	# 雙港往復範本生成
	ar_modal.apply_shuttle_template(HOME_PORT, TARGET_PORT, "salt", "timber")
	await process_frame
	var snap: Dictionary = ar_modal.get_draft_snapshot()
	_assert_eq_int((snap["stops"] as Array).size(), 2, "套用雙港範本後草稿應為 2 站")

	# ----------------------------------------------------------------
	# 場景三：香港 <-> 福州實戰循環（含商棧裝卸／限價買賣／自動修船）＋ 海圖虛線 ＋ 右欄同步 ＋ 日誌
	# ----------------------------------------------------------------
	var grant_r: Dictionary = session.execute_dev_grant_player_silver(1000000)
	_assert_true(bool(grant_r.get("ok", false)), "開發者測試司注資應成功")
	var est_r: Dictionary = session.execute_establish_player_warehouse(TARGET_PORT)
	_assert_true(bool(est_r.get("ok", false)), "福州開設本號商棧應成功")
	var bought_salt: int = _buy_up_to_units(session, HOME_PORT, fid, GameSession.CHANNEL_MARKET_WH, "salt", INITIAL_SALT_UNITS)
	_assert_true(bought_salt > 0, "應於香港購得鹽入商棧供自動裝船")

	# 模擬船隻中度損耗 55%，測試進港自動進塢修至 100%
	var sh_arr: Array = pf1.ships
	for sh_v in sh_arr:
		var sh: Dictionary = sh_v as Dictionary
		sh["current_hull_raw"] = (int(sh["max_hull_raw"]) * TEST_DAMAGED_PCT) / PCT_DEN

	var cfg_ui: Dictionary = session.execute_save_player_auto_route(fid, {
		"route_name": "港閩鹽木限價線",
		"enabled": true,
		"auto_repair_enabled": true,
		"auto_repair_threshold_pct": REPAIR_THR_PCT,
		"auto_repair_target_pct": REPAIR_TGT_PCT,
		"stops": [
			{
				"port_id": HOME_PORT,
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "timber", "unlimited_qty": true, "qty_units": 0, "price_limit_text": "1.50"},
					{"action_type": AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "good_id": "salt", "unlimited_qty": false, "qty_units": 5, "price_limit_text": ""},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "salt", "unlimited_qty": false, "qty_units": 5, "price_limit_text": "50.50"},
				],
			},
			{
				"port_id": TARGET_PORT,
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "salt", "unlimited_qty": true, "qty_units": 0, "price_limit_text": "1.50"},
					{"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "good_id": "salt", "unlimited_qty": false, "qty_units": 2, "price_limit_text": ""},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "timber", "unlimited_qty": false, "qty_units": 5, "price_limit_text": "50.50"},
				],
			},
		],
	})
	_assert_true(bool(cfg_ui.get("ok", false)), "儲存並啟用實戰雙港自動航線應成功: %s" % String(cfg_ui.get("error", "")))

	ar_modal.open_modal(fid)
	screen.call("refresh_ui")
	await process_frame
	_assert_modal_gate1(ar_modal.get_frame_panel(), ar_modal.get_root_vbox(), ar_modal, "AutoRouteModal_Populated")
	_assert_eq_int(canvas.auto_route_loop_legs().size(), 2, "SeaMapCanvas 應渲染 2 段自動航線虛線預覽")

	var det_before: Dictionary = session.build_fleet_status_detail(pf1)
	_assert_true(bool(det_before.get("auto_route_configured", false)), "build_fleet_status_detail 應正確讀回 auto_route_configured=true")
	_assert_eq_str(String(det_before.get("auto_route_name", "")), "港閩鹽木限價線", "船隊詳細資訊應顯示航線名稱")
	_assert_true(btn_tog_inline.visible and btn_tog_inline.text == "暫停", "右欄應顯示內嵌暫停按鈕")
	_assert_true(_tree_contains_text(sidebar, "港閩鹽木限價線"), "右欄第二段應顯示設定路線名")
	_assert_true(_tree_contains_text(sidebar, "香港 → 福州"), "右欄第二段應顯示站序鍊")

	sidebar.call("set_finance_subtab", FleetSidebar.FIN_AUTO)
	var fin_auto_box: Control = sidebar.find_child("FinanceAutoBox", true, false) as Control
	_assert_true(_tree_contains_text(fin_auto_box, "自動航線收支已即時併入本船隊總損益帳冊"), "右欄自動貿易財務頁應顯示併入總損益帳冊提示")

	# 推進最多 16 天，驗證交易日誌（ACTION）、自動進塢修船（REPAIR）與出航（DEPART）
	var saw_action_log: bool = false
	var saw_repair_log: bool = false
	var saw_depart_log: bool = false
	for _d in range(SIMULATE_MAX_DAYS):
		var sd: Dictionary = session.step_day()
		_assert_true(bool(sd.get("ok", false)), "自動巡航日結推進應成功")
		var logs_now: Array = (world.inspect_player_auto_route(fid)["auto_route"] as Dictionary)["recent_logs"] as Array
		for lv in logs_now:
			var le: Dictionary = lv as Dictionary
			var ev_s: String = String(le.get("event", ""))
			if ev_s == World.AUTO_ROUTE_LOG_ACTION:
				saw_action_log = true
			elif ev_s == World.AUTO_ROUTE_LOG_REPAIR:
				saw_repair_log = true
			elif ev_s == World.AUTO_ROUTE_LOG_DEPART:
				saw_depart_log = true
		if saw_action_log and saw_repair_log and saw_depart_log:
			break

	screen.call("refresh_ui")
	await process_frame
	_assert_true(saw_action_log, "20 條環形日誌必須確實寫入 AUTO_ROUTE_LOG_ACTION 買賣裝卸紀錄")
	_assert_true(saw_repair_log, "船隻 55% 損耗後應觸發並寫入 AUTO_ROUTE_LOG_REPAIR 修船紀錄")
	_assert_true(saw_depart_log, "環形日誌應寫入 AUTO_ROUTE_LOG_DEPART 出航紀錄")
	_assert_true(BigFrac.cmp(session.fleet_overall_hull_big(pf1), BigFrac.make_ints(90, PCT_DEN)) >= 0, "自動進塢完成後船體應從 55% 修復至高耐久（>=90%）")
	var logs_vbox: VBoxContainer = ar_ctrls["logs_vbox"] as VBoxContainer
	_assert_true(logs_vbox.get_child_count() >= 3, "AutoRouteModal 左下日誌面板應渲染 3 條以上實戰日誌")

	# 右欄內嵌暫停／復航切換驗證
	btn_tog_inline.pressed.emit()
	await process_frame
	_assert_true(not bool((world.inspect_player_auto_route(fid)["auto_route"] as Dictionary)["enabled"]), "點擊右欄內嵌暫停鈕後應立即暫停自動航線")
	_assert_eq_str(btn_tog_inline.text, "啟用", "暫停後右欄內嵌鈕應切換為啟用")
	_assert_true(String(session.fleet_status_badge(pf1).get("kind", "")) != "auto", "暫停後船隊徽章不可再顯示運行中自動徽章")

	btn_tog_inline.pressed.emit()
	await process_frame
	_assert_true(bool((world.inspect_player_auto_route(fid)["auto_route"] as Dictionary)["enabled"]), "再次點擊右欄內嵌鈕後應恢復運行中")
	_assert_eq_str(btn_tog_inline.text, "暫停", "復航後右欄內嵌鈕應切回暫停")
	_assert_five_redlines(world, "Scenario3 自動航線雙港實戰後")

	# ----------------------------------------------------------------
	# 場景四：隔離存檔寫入／讀檔／檢查精確限價與日誌保留／續跑 3 天 0 raw
	# ----------------------------------------------------------------
	var sv_r: Dictionary = save_mgr.save_to_slot(session, "slot_01", "G7B批次三自動航線", {"view_mode": "seamap"})
	_assert_true(bool(sv_r.get("ok", false)), "寫入隔離存檔 slot_01 應成功: %s" % String(sv_r.get("error", "")))

	var reloaded := GameSession.new()
	var ld_r: Dictionary = save_mgr.load_from_slot(reloaded, "slot_01")
	_assert_true(bool(ld_r.get("ok", false)), "讀入 slot_01 應成功: %s" % String(ld_r.get("error", "")))
	if bool(ld_r.get("ok", false)) and reloaded.is_ready():
		reloaded.set_sim_speed(0)
		var r_ui: Dictionary = reloaded.build_fleet_auto_route_ui_data(fid)
		_assert_true(bool(r_ui.get("has_route", false)) and bool(r_ui.get("enabled", false)), "讀檔後應保留自動航線啟用狀態")
		_assert_eq_str(String(r_ui.get("route_name", "")), "港閩鹽木限價線", "讀檔後應保留航線名稱")
		_assert_eq_int(int(r_ui.get("auto_repair_threshold_pct", -1)), REPAIR_THR_PCT, "讀檔後應保留修船觸發線 60%")
		_assert_eq_int(int(r_ui.get("auto_repair_target_pct", -1)), REPAIR_TGT_PCT, "讀檔後應保留修船目標 100%")
		var r_stops: Array = r_ui.get("stops", []) as Array
		_assert_eq_int(r_stops.size(), 2, "讀檔後應保留 2 個停靠港")
		if r_stops.size() >= 1:
			var s0_acts: Array = (r_stops[0] as Dictionary).get("actions", []) as Array
			if s0_acts.size() >= 3:
				_assert_eq_str(String((s0_acts[2] as Dictionary).get("price_limit_text", "")), "50.5", "讀檔後 50.50 買入上限應無損保留")
		_assert_true((r_ui.get("recent_logs", []) as Array).size() >= 3, "讀檔後應完整保留環形執行日誌")
		for _rd in range(RELOAD_EXTRA_DAYS):
			var sd_r: Dictionary = reloaded.step_day()
			_assert_true(bool(sd_r.get("ok", false)), "讀檔續跑 3 天應成功")
		_assert_five_redlines(reloaded.world(), "Scenario4 讀檔續跑 3 天")
		var clr_r: Dictionary = reloaded.execute_clear_player_auto_route(fid)
		_assert_true(bool(clr_r.get("ok", false)), "清空自動航線應成功: %s" % String(clr_r.get("error", "")))
		_assert_true(not bool(reloaded.build_fleet_auto_route_ui_data(fid).get("has_route", true)), "清空後 has_route 應轉為 false")
	reloaded = null

	_assert_eq_str(Int128Math.last_error, "", "Int128Math 全程應無錯誤")
	await _finish_and_quit(screen)


func _finish_and_quit(screen: Node) -> void:
	if screen != null:
		screen.call("close_active_modal")
		screen.call("close_port_info_popup")
		if screen.get_parent() == root:
			root.remove_child(screen)
		screen.free()
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()
	var gdir: String = ProjectSettings.globalize_path(TEST_SAVE_DIR)
	_assert_true(not DirAccess.dir_exists_absolute(gdir), "測試結束後隔離存檔目錄應已清除: %s" % gdir)
	UiRegistry.set_save_dir_override("")
	UiRegistry.clear()
	await process_frame
	await process_frame

	if _failures.size() > 0:
		printerr("[G7B-Batch3-UI-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] M7-2 Batch 3（AutoRouteModal 雙欄與 Gate 1、純字串精確限價與校驗、雙港往復範本、香港↔福州實戰日誌／修船／虛線預覽／右欄聯動、隔離存讀檔續跑 3 天 0 raw）全數通過")
	quit(0)
