extends SceneTree
## G9B Stage 2 海戰沙盒（開發者測試面板）快速煙霧測試：
##   連加蓋倫／龜甲船／關船 ➔ 一鍵補滿水手與軍械 ➔ 一鍵觸發四寇大戰 ➔ 開海戰面板下令至戰鬥結束
##   ➔ 跨至少 2 次換日結算，五大紅線全為 0 raw，戰報正常開啟。

const Fleet = preload("res://core/shipping/fleet.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g9b_dev_sandbox"
const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "50000"
const ADD_TYPES: Array = ["galleon", "geobukseon", "sekibune"]
const PRESET_HEAVY: String = "heavy"
const MAX_BATTLE_TICKS: int = 400
const MIN_DAY_SETTLEMENTS: int = 2

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _redlines(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_true(int(r.get(rk, -1)) == 0, "%s 紅線 %s 須為 0 raw" % [label, rk])


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	var session := GameSession.new()
	var sr: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT, "ship_type_id": "shachuan",
		"starting_cash": TEST_STARTING_CASH, "player_display_name": "香港萬昌行"})
	_assert_true(bool(sr.get("ok", false)), "開局應成功")
	UiRegistry.set_session(session)
	session.set_sim_speed(0)
	var screen: Node = (ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate()
	root.add_child(screen)
	await process_frame
	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var panel: Control = screen.call("get_dev_console_panel") as Control
	_assert_true(session.is_dev_console_allowed(), "測試環境應開放開發者工具")
	panel.call("open_panel")
	await process_frame

	for tid in ADD_TYPES:
		var ar: Dictionary = panel.call("trigger_sandbox_add_ship", fid, tid)
		_assert_true(bool(ar.get("ok", false)), "加入 %s 應成功: %s" % [tid, String(ar.get("message", ""))])
	var sm0: Dictionary = session.dev_naval_fleet_summary(fid)
	_assert_true(int(sm0["ship_count"]) == 1 + ADD_TYPES.size(), "艦數應為 4")
	var fr: Dictionary = panel.call("trigger_sandbox_fill", fid)
	_assert_true(bool(fr.get("ok", false)), "一鍵補滿應成功")
	var sm1: Dictionary = session.dev_naval_fleet_summary(fid)
	_assert_true(int(sm1["crew"]) == int(sm1["max_crew"]), "水手應補滿")
	_assert_true(int(sm1["armory_pts"]) == int(sm1["armory_cap"]), "軍械應補滿")
	_redlines(world, "加船補滿後")
	# 艦數上限防呆
	var guard_ok: bool = false
	for _i in range(int(sm1["max_ships"])):
		var g: Dictionary = session.execute_dev_add_ship_to_fleet(fid, "niaochuan")
		if not bool(g.get("ok", false)):
			guard_ok = String(g.get("message", "")).begins_with("艦隊已滿")
			break
	_assert_true(guard_ok, "達 8 艘上限應提示艦隊已滿")
	_redlines(world, "加滿上限後")

	var day0: int = world.current_day()
	var br: Dictionary = panel.call("trigger_sandbox_battle", fid, PRESET_HEAVY)
	_assert_true(bool(br.get("ok", false)), "觸發四寇大戰應成功: %s" % String(br.get("message", "")))
	await process_frame
	await process_frame
	_assert_true(String(screen.call("active_modal_id")) == "naval_combat", "觸發後應直接開啟海戰面板")
	_assert_true(not (panel as Control).visible, "觸發後開發面板應收起")
	var bid: String = String(br.get("battle_id", ""))
	var again: Dictionary = session.execute_dev_trigger_pirate_battle(fid, PRESET_HEAVY)
	_assert_true(String(again.get("battle_id", "")) == bid, "已交戰時應聚焦既有戰鬥")
	var nc_mod: Control = screen.call("get_naval_combat_modal") as Control
	var ctl: Dictionary = nc_mod.call("get_controls") as Dictionary
	_assert_true(not (ctl["cards"] as Dictionary).is_empty(), "海戰面板應列出我方船卡")
	_assert_true((session.naval_combat_set_fleet_order(bid, "board")) > 0, "整隊接舷下令應生效")
	for _t in range(MAX_BATTLE_TICKS):
		if not session.player_active_battle_ids().has(bid):
			break
		session.step_tick()
		screen.call("refresh_ui")
	_assert_true(not session.player_active_battle_ids().has(bid), "戰鬥應於上限內結束")
	_redlines(world, "戰後")
	for _d in range(MIN_DAY_SETTLEMENTS + 1):
		_assert_true(bool(session.step_day().get("ok", false)), "換日結算應成功")
	_assert_true(world.current_day() - day0 >= MIN_DAY_SETTLEMENTS, "應跨過至少 2 次換日結算")
	_redlines(world, "跨日結算後")
	var rid: String = session.latest_player_battle_report_id()
	_assert_true(not rid.is_empty(), "應有戰報")
	screen.call("open_battle_report_modal", rid)
	await process_frame
	_assert_true(String(screen.call("active_modal_id")) == "battle_report", "戰報詳單應正常開啟")
	_assert_true(bool(session.battle_report_view(rid).get("ok", false)), "戰報視圖應可用")

	screen.call("close_active_modal")
	if screen.get_parent() == root:
		root.remove_child(screen)
	screen.free()
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	UiRegistry.clear()
	await process_frame
	await process_frame
	if _failures.size() > 0:
		printerr("[G9B-Dev-Sandbox] 失敗項目數: %d" % _failures.size())
		quit(1)
		return
	print("[PASS] G9B 海戰沙盒工具煙霧測試全數通過")
	quit(0)
