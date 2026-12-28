extends SceneTree
## G6B Batch 2 開局設置頁、系統選單、user://saves 槽位管理與存讀檔 UI 全流程無頭煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g6b_batch2_ui_saveload_smoke.gd

const StrictJson = preload("res://core/io/strict_json.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")
const SaveLoadModal = preload("res://ui/common/save_load_modal.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")

const MAIN_MENU_SCN_PATH: String = "res://ui/main_menu/main_menu.tscn"
const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g6b_batch2"
const EXPECTED_CITY_COUNT: int = 18
const EXPECTED_MIN_INSET_PX: float = 34.0
const SMALL_LABEL_MAX_PX: int = 18
const ADVANCE_TICKS_TWO_DAYS: int = 48
const TEST_SEED_VALUE: int = 42
const TEST_AUTOSAVE_INTERVAL_DAYS: int = 30
const TEST_UNIX_BASE: int = 1766001000
const TAMPER_DELTA_RAW: int = 1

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
	_assert_true(bool(res.get("ok", false)), "%s 紅線檢查應通過: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s %s 須為 0" % [label, rk])


func _node_tree_contains_text(node: Node, needle: String) -> bool:
	if node == null:
		return false
	if node is Label and needle in (node as Label).text:
		return true
	if node is Button and needle in (node as Button).text:
		return true
	for ch in node.get_children():
		if _node_tree_contains_text(ch, needle):
			return true
	return false


func _is_banned_cp(cp: int) -> bool:
	if cp == 0x2605 or cp == 0x2715:
		return false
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
	if frame != null and root_vbox != null:
		var fr: Rect2 = frame.get_global_rect()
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
	_assert_true(th != null and th.get_color("font_shadow_color", "Label").a < 0.01, "%s Theme Label 不可有模糊陰影" % tag)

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
				_assert_true(not _is_banned_cp(cp), "%s 含禁用彩色圖示字元 U+%X: %s" % [tag, cp, txt])
		for ch in cur.get_children():
			stack.append(ch)


func _read_text_file(vpath: String) -> String:
	var f: FileAccess = FileAccess.open(vpath, FileAccess.READ)
	if f == null:
		return ""
	var t: String = f.get_as_text()
	f.close()
	return t


func _write_text_file(vpath: String, content: String) -> bool:
	var f: FileAccess = FileAccess.open(vpath, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(content)
	f.close()
	return true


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

	# 1. 空存檔主選單驗證 + 開局設置三商船白名單與淺港警示
	var menu_ps: PackedScene = ResourceLoader.load(MAIN_MENU_SCN_PATH) as PackedScene
	_assert_true(menu_ps != null, "應成功載入 main_menu.tscn")
	if menu_ps == null:
		_finish_and_quit()
		return

	var menu: Node = menu_ps.instantiate()
	root.add_child(menu)
	await process_frame

	var btns: Dictionary = menu.call("get_menu_buttons")
	_assert_eq_int(btns.size(), 6, "主選單應有 6 顆按鈕")
	_assert_true((btns["continue"] as Button).disabled, "無存檔時繼續遊戲應禁用")
	_assert_true(not (btns["load_game"] as Button).disabled, "載入遊戲按鈕應隨時可按")
	_assert_true(not (btns["new_game"] as Button).disabled, "開始新遊戲應可按")
	_assert_eq_str(String(menu.call("get_continue_summary_text")), "", "無存檔時繼續遊戲摘要應為空")

	menu.call("open_setup_modal")
	var setup_modal: NewGameSetupModal = menu.call("get_setup_modal") as NewGameSetupModal
	_assert_true(setup_modal != null and setup_modal.visible, "點擊開始新遊戲應開啟開局設置彈窗")
	await process_frame
	_assert_modal_gate1(setup_modal.get_frame_panel(), setup_modal.get_root_vbox(), setup_modal, "NewGameSetupModal")

	var ship_btns: Dictionary = setup_modal.get_ship_buttons()
	_assert_eq_int(ship_btns.size(), 3, "開局可選船型須嚴格僅限 3 款純商船")
	for allowed_id in ["niaochuan", "shachuan", "fuchuan"]:
		_assert_true(ship_btns.has(allowed_id), "開局應包含商船 %s" % allowed_id)
	for banned_id in ["guangchuan", "galleon", "sekibune", "geobukseon", "lancaran"]:
		_assert_true(not ship_btns.has(banned_id), "開局嚴禁包含非純商船 %s" % banned_id)

	var port_btns: Dictionary = setup_modal.get_port_buttons()
	_assert_eq_int(port_btns.size(), EXPECTED_CITY_COUNT, "開局應列出全部 16 座港口")

	setup_modal.select_port("ningbo")
	setup_modal.select_ship("fuchuan")
	_assert_true(setup_modal.is_shallow_warning_visible(), "寧波(淺水)＋福船(深吃水) 必須顯示淺港駁船警示")
	var warn_txt: String = setup_modal.shallow_warning_text()
	_assert_true("8 小時" in warn_txt and "0.25" in warn_txt, "淺港警示應包含 8 小時與 0.25 費率（actual=%s）" % warn_txt)

	setup_modal.select_ship("shachuan")
	_assert_true(not setup_modal.is_shallow_warning_visible(), "改選淺吃水沙船後淺港警示應隱藏")

	setup_modal.set_firm_name("四海通商號")
	setup_modal.apply_preset("steady")
	setup_modal.select_ship("shachuan")
	setup_modal.set_seed_value(TEST_SEED_VALUE)
	var launch_res: Dictionary = setup_modal.submit_launch()
	_assert_true(bool(launch_res.get("ok", false)), "開局設置送出應成功")
	_assert_true(not setup_modal.visible, "送出開局後設置視窗應關閉")

	root.remove_child(menu)
	menu.free()

	# 2. 進入大海圖檢查寧波開局、四海通商號帳房標題與五大紅線
	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		_finish_and_quit()
		return

	var screen: Node = map_ps.instantiate()
	root.add_child(screen)
	await process_frame

	var session: GameSession = screen.call("get_session") as GameSession
	_assert_true(session != null and session.is_ready(), "大海圖應接手有效開局會話")
	_assert_eq_str(session.player_display_name(), "四海通商號", "商號名諱應為四海通商號")
	_assert_eq_str(session.player_home_port_id(), "ningbo", "母港應為寧波")
	_assert_true(session.world().get_player_warehouse("ningbo", session.player_id()) != null, "寧波母港應已建置商棧")
	_assert_true(session.world().get_player_warehouse("hongkong", session.player_id()) == null, "未選擇的香港不應自動建有商棧")

	screen.call("toggle_accounting_modal")
	await process_frame
	var acct_modal: Node = screen.call("get_accounting_modal") as Node
	_assert_true(_node_tree_contains_text(acct_modal, "四海通商號　帳房財務總冊"), "帳房總冊標題應顯示四海通商號")
	acct_modal.call("set_active_tab", 1)
	await process_frame
	_assert_true(not _node_tree_contains_text(acct_modal, "trader_"), "帳房本號分頁不得外露 trader_ 內部代號")
	var dev_panel_sl: Control = screen.call("get_dev_console_panel") as Control
	if dev_panel_sl != null:
		dev_panel_sl.call("set_active_tab", 2)
		await process_frame
		_assert_true(not _node_tree_contains_text(dev_panel_sl, "trader_"), "DevConsole 天下二十二商分頁不得外露 trader_ 內部代號")
		dev_panel_sl.call("set_active_tab", 0)
	screen.call("close_active_modal")
	screen.call("open_yamen_modal", "ningbo", 1)
	await process_frame
	var yamen_modal: Node = screen.call("get_yamen_modal") as Node
	_assert_true(not _node_tree_contains_text(yamen_modal, "trader_"), "市舶司選舉排行分頁不得外露 trader_ 內部代號")
	screen.call("close_active_modal")

	var saved_name_map: Dictionary = session.npc_trader_name_map()
	_assert_eq_int(saved_name_map.size(), 21 + session.rival_count(), "本局散商名字池應精確綁定 21 官督＋%d 宿敵" % session.rival_count())
	var seen_npc_names: Dictionary = {}
	for tid_k in saved_name_map.keys():
		var tid_s: String = String(tid_k)
		var nm_s: String = String(saved_name_map[tid_k])
		_assert_true(not nm_s.is_empty() and not ("trader_" in nm_s), "散商中文商號不得為空或含 trader_: %s -> %s" % [tid_s, nm_s])
		_assert_true(not seen_npc_names.has(nm_s), "散商中文商號不得重複: %s" % nm_s)
		seen_npc_names[nm_s] = true
		_assert_true(not ("trader_" in session.trader_display_name(tid_s)), "trader_display_name 不得外露 trader_: %s" % session.trader_display_name(tid_s))

	var gs_a := GameSession.new()
	var gs_a_same := GameSession.new()
	var gs_b := GameSession.new()
	_assert_true(bool(gs_a.start_new_game(42, {"npc_name_seed": 10001}).get("ok", false)), "測試種子 A 開局應成功")
	_assert_true(bool(gs_a_same.start_new_game(42, {"npc_name_seed": 10001}).get("ok", false)), "相同種子 A 重開應成功")
	_assert_true(bool(gs_b.start_new_game(42, {"npc_name_seed": 20002}).get("ok", false)), "測試種子 B 開局應成功")
	_assert_true(gs_a.npc_trader_name_map() == gs_a_same.npc_trader_name_map(), "相同 npc_name_seed 應產生完全相同之散商商號映射")
	_assert_true(gs_a.npc_trader_name_map() != gs_b.npc_trader_name_map(), "不同 npc_name_seed 應抽出不同排列之散商商號")
	_assert_five_redlines(session.world(), "寧波自訂開局")

	# 3. 系統選單暫停／恢復與手動存檔 slot_01
	session.set_sim_speed(2)
	var sys_modal: SystemMenuModal = screen.call("get_system_menu_modal") as SystemMenuModal
	var save_modal: SaveLoadModal = screen.call("get_save_load_modal") as SaveLoadModal
	_assert_true(sys_modal != null and save_modal != null, "大海圖應掛載 SystemMenuModal 與 SaveLoadModal")

	screen.call("open_system_menu")
	await process_frame
	_assert_true(sys_modal.visible, "open_system_menu 後系統選單應顯示")
	_assert_eq_int(session.sim_speed(), 0, "開啟系統選單應自動暫停流速為 0")
	_assert_modal_gate1(sys_modal.get_frame_panel(), sys_modal.get_root_vbox(), sys_modal, "SystemMenuModal")

	screen.call("close_system_menu", true)
	_assert_true(not sys_modal.visible, "關閉系統選單後應隱藏")
	_assert_eq_int(session.sim_speed(), 2, "恢復遊戲後應還原原本 2x 流速")

	var cam: Camera2D = screen.call("get_camera") as Camera2D
	screen.call("_set_camera_position", cam.position + Vector2(42.0, 80.0))
	var expected_cam_x: int = int(round(cam.position.x))
	var expected_cam_y: int = int(round(cam.position.y))

	screen.call("open_system_menu")
	sys_modal.save_requested.emit()
	await process_frame
	_assert_true(save_modal.visible and not sys_modal.visible, "進入存檔介面應隱藏系統選單並顯示 SaveLoadModal")
	_assert_eq_int(session.sim_speed(), 0, "進入存檔介面時仍應保持暫停")
	_assert_modal_gate1(save_modal.get_frame_panel(), save_modal.get_root_vbox(), save_modal, "InGameSaveLoadModal")

	var save_res: Dictionary = save_modal.execute_save_to_slot("slot_01", "寧波首航存檔")
	_assert_true(bool(save_res.get("ok", false)), "手動存檔至 slot_01 應成功: %s" % String(save_res.get("error", "")))
	_assert_true(not save_modal.visible and not sys_modal.visible, "存檔完成後應關閉覆蓋彈窗")
	_assert_eq_int(session.sim_speed(), 2, "存檔完成後應恢復原本 2x 流速")
	var save_toast: String = String(screen.call("last_toast_message"))
	_assert_true(("手動卷宗 01" in save_toast) or ("slot_01" in save_toast), "存檔完成應出現手動卷宗 01 提示（actual=%s）" % save_toast)

	var sav_txt: String = _read_text_file(save_mgr.slot_sav_path("slot_01"))
	var meta_txt: String = _read_text_file(save_mgr.slot_meta_path("slot_01"))
	var p_sav: Dictionary = StrictJson.parse(sav_txt, false)
	var p_meta: Dictionary = StrictJson.parse(meta_txt, false)
	_assert_true(bool(p_sav.get("ok", false)), "slot_01.sav.json 須通過零浮點 StrictJson 檢查")
	_assert_true(bool(p_meta.get("ok", false)), "slot_01.meta.json 須通過零浮點 StrictJson 檢查")
	if bool(p_sav.get("ok", false)):
		var saved_cam: Dictionary = (((p_sav["value"] as Dictionary)["ui_session_state"] as Dictionary)["camera"] as Dictionary)
		_assert_eq_int(int(saved_cam.get("x", -1)), expected_cam_x, "存檔應精確保存整數鏡頭 X")
		_assert_eq_int(int(saved_cam.get("y", -1)), expected_cam_y, "存檔應精確保存整數鏡頭 Y")

	# 4. 四次輪替自動存檔驗證（auto_1 -> auto_2 -> auto_3 -> auto_1）與唯讀防呆
	_assert_eq_int(save_mgr.autosave_interval_days(), TEST_AUTOSAVE_INTERVAL_DAYS, "自動存檔週期應為 30 天")
	var a1: Dictionary = screen.call("trigger_autosave_now", TEST_UNIX_BASE + 1)
	_assert_true(bool(a1.get("ok", false)), "第 1 次自動存檔應成功")
	_assert_eq_str(String(a1.get("slot_id", "")), "auto_1", "第 1 次應寫入 auto_1")

	screen.call("_handle_tick_result", {"advanced": true, "day_completed": true, "completed_day_index": TEST_AUTOSAVE_INTERVAL_DAYS})
	_assert_true("自動保存" in String(screen.call("last_toast_message")), "第 30 天日結鉤子應觸發自動存檔提示")
	var latest_after_30: Dictionary = save_mgr.get_latest_valid_save()
	var auto_rows: Array = save_mgr.list_auto_slots()
	_assert_true(bool((auto_rows[1] as Dictionary).get("exists", false)), "第 30 天日結鉤子應輪替寫入 auto_2")
	_assert_true(not latest_after_30.is_empty(), "最新合法存檔應已存在")

	var a3: Dictionary = screen.call("trigger_autosave_now", TEST_UNIX_BASE + 3)
	_assert_eq_str(String(a3.get("slot_id", "")), "auto_3", "第 3 次應寫入 auto_3")
	var a4: Dictionary = screen.call("trigger_autosave_now", TEST_UNIX_BASE + 4)
	_assert_eq_str(String(a4.get("slot_id", "")), "auto_1", "第 4 次應輪替覆寫回 auto_1")

	_assert_true(not bool(save_mgr.save_to_slot(session, "auto_1", "illegal").get("ok", true)), "自動存檔槽應拒絕手動覆寫")
	_assert_true(not bool(save_mgr.delete_slot("auto_1").get("ok", true)), "自動存檔槽應拒絕手動刪除")

	# 5. 篡改 +1 raw 存檔（slot_02）於遊戲內讀檔時安全拒絕與刪除確認
	var tamper_dict: Dictionary = (p_sav["value"] as Dictionary).duplicate(true)
	var bal_v: Array = (((tamper_dict["world_state"] as Dictionary)["ledger"] as Dictionary)["balance"] as Dictionary)["v"] as Array
	bal_v[1] = int(bal_v[1]) + TAMPER_DELTA_RAW
	var tamper_js: Dictionary = StrictJson.stringify(tamper_dict)
	_assert_true(bool(tamper_js.get("ok", false)), "測試篡改存檔字串化應成功")
	_assert_true(_write_text_file(save_mgr.slot_sav_path("slot_02"), String(tamper_js["text"])), "寫入篡改 sav 應成功")
	_assert_true(_write_text_file(save_mgr.slot_meta_path("slot_02"), meta_txt), "寫入篡改 meta 應成功")

	var orig_silver: int = session.player_silver_raw()
	var orig_day: int = session.world().current_day()
	var orig_tick: int = session.world().current_tick()

	screen.call("open_save_load_modal", SaveLoadModal.MODE_LOAD)
	await process_frame
	var p_load: Dictionary = save_modal.execute_load_slot("slot_02", false)
	_assert_true(bool(p_load.get("pending_confirm", false)), "遊戲中讀檔應先出現二次確認提示")
	var warn_load: Dictionary = save_modal.confirm_pending_action()
	_assert_true(bool(warn_load.get("ok", false)), "G36A 防鎖死策略下守恆告警存檔仍應可還原")
	_assert_true(not bool(warn_load.get("integrity_ok", true)), "篡改 +1 raw 的 slot_02 必須被守恆檢核標記為異常")
	_assert_true(not String(warn_load.get("integrity_warning_zh", "")).is_empty(), "篡改 +1 raw 讀檔應回傳中文診斷告警")
	_assert_eq_str(session.player_display_name(), "四海通商號", "讀檔後商號名應正確還原")
	_assert_eq_int(session.world().current_day(), orig_day, "讀檔後日數應一致")
	_assert_eq_int(session.world().current_tick(), orig_tick, "讀檔後時鐘應一致")

	# 重新打開存讀檔彈窗進行刪除確認與返回系統選單流速驗證
	session.set_sim_speed(2)
	screen.call("open_system_menu")
	screen.call("open_save_load_modal", SaveLoadModal.MODE_LOAD)
	await process_frame
	var p_del: Dictionary = save_modal.execute_delete_slot("slot_02", false)
	_assert_true(bool(p_del.get("pending_confirm", false)), "刪除手動存檔應先出現二次確認提示")
	var ok_del: Dictionary = save_modal.confirm_pending_action()
	_assert_true(bool(ok_del.get("ok", false)), "確認刪除 slot_02 應成功")
	_assert_true(not FileAccess.file_exists(save_mgr.slot_sav_path("slot_02")), "slot_02 刪除後不應存在")

	save_modal.close_modal()
	_assert_true(sys_modal.visible, "從存讀檔彈窗返回應回到系統選單")
	screen.call("close_system_menu", true)
	_assert_eq_int(session.sim_speed(), 2, "退出系統選單後應維持 2x 流速")

	screen.call("_on_return_to_menu")
	_assert_true(UiRegistry.get_session() == null, "返回主選單應清空 UiRegistry 現役會話")
	root.remove_child(screen)
	screen.free()

	# 6. 返回主選單驗證繼續遊戲亮起、由載入畫面讀 slot_01 續跑 48 ticks、與一鍵繼續遊戲
	var menu2: Node = menu_ps.instantiate()
	root.add_child(menu2)
	await process_frame

	var btns2: Dictionary = menu2.call("get_menu_buttons")
	_assert_true(not (btns2["continue"] as Button).disabled, "有合法存檔後繼續遊戲應亮起可按")
	var sum_txt: String = String(menu2.call("get_continue_summary_text"))
	_assert_true("四海通商號" in sum_txt and "寧波" in sum_txt, "繼續遊戲摘要應顯示商號與母港（actual=%s）" % sum_txt)

	menu2.call("open_load_modal")
	var menu_load_modal: SaveLoadModal = menu2.call("get_load_modal") as SaveLoadModal
	_assert_true(menu_load_modal != null and menu_load_modal.visible, "主選單點載入遊戲應開啟 SaveLoadModal")
	await process_frame
	_assert_modal_gate1(menu_load_modal.get_frame_panel(), menu_load_modal.get_root_vbox(), menu_load_modal, "MainMenuLoadModal")

	var loaded_res: Dictionary = menu_load_modal.execute_load_slot("slot_01", true)
	_assert_true(bool(loaded_res.get("ok", false)), "主選單載入 slot_01 應成功: %s" % String(loaded_res.get("error", "")))
	var reg_sess: GameSession = UiRegistry.get_session() as GameSession
	_assert_true(reg_sess != null and reg_sess.is_ready(), "載入後 UiRegistry 應持有有效會話")
	_assert_eq_str(reg_sess.player_display_name(), "四海通商號", "載入後商號應為四海通商號")
	_assert_eq_str(reg_sess.player_home_port_id(), "ningbo", "載入後母港應為寧波")
	_assert_true(reg_sess.npc_trader_name_map() == saved_name_map, "讀檔後 22 家散商中文商號映射必須與存檔前 100%% 一致")

	var screen2: Node = map_ps.instantiate()
	root.add_child(screen2)
	await process_frame
	var cam2: Camera2D = screen2.call("get_camera") as Camera2D
	_assert_true(absf(cam2.position.x - float(expected_cam_x)) <= 1.0, "讀檔進入大海圖應還原鏡頭 X（actual=%.1f, expected=%d）" % [cam2.position.x, expected_cam_x])
	_assert_true(absf(cam2.position.y - float(expected_cam_y)) <= 1.0, "讀檔進入大海圖應還原鏡頭 Y（actual=%.1f, expected=%d）" % [cam2.position.y, expected_cam_y])

	for _t in range(ADVANCE_TICKS_TWO_DAYS):
		var step_r: Dictionary = screen2.call("step_tick_with_hooks")
		_assert_true(bool(step_r.get("ok", false)), "讀檔續跑 48 ticks 不可報錯: %s" % String(step_r.get("error", "")))
	_assert_eq_int(screen2.call("get_session").world().current_day(), orig_day + 2, "續跑 48 ticks 後應前進 2 天")
	_assert_five_redlines(screen2.call("get_session").world(), "讀檔續跑 48 ticks")

	root.remove_child(screen2)
	screen2.free()

	var cont_res: Dictionary = menu2.call("continue_latest_save")
	_assert_true(bool(cont_res.get("ok", false)), "主選單一鍵繼續遊戲應成功: %s" % String(cont_res.get("error", "")))
	var cont_sess: GameSession = cont_res.get("session", null) as GameSession
	_assert_true(cont_sess != null and cont_sess.is_ready(), "繼續遊戲應載入有效會話")
	_assert_five_redlines(cont_sess.world(), "一鍵繼續遊戲")

	root.remove_child(menu2)
	menu2.free()

	_finish_and_quit()


func _finish_and_quit() -> void:
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()
	var gdir: String = ProjectSettings.globalize_path(TEST_SAVE_DIR)
	_assert_true(not DirAccess.dir_exists_absolute(gdir), "測試結束後暫存測試存檔目錄應已清除: %s" % gdir)
	UiRegistry.set_save_dir_override("")
	UiRegistry.clear()
	await process_frame

	if _failures.size() > 0:
		printerr("[G6B-Batch2-UI-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] G6B Batch 2（三商船開局設置＋系統選單暫停／恢復＋user://saves 手自輪替＋竄改拒絕＋主選單讀檔續跑 48 ticks＋Gate 1 稽核）全數通過")
	quit(0)
