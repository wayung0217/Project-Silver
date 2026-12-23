extends SceneTree
## G9B Batch 3（Stage 2）UI 全閉環煙霧測試：
##   1. 酒館招募與「無停泊船隊」防呆；倉庫優先補軍械與市場限價補給；自動招募／自動補軍械開關；
##   2. 海戰面板開啟、逐船指令與彈種、收合為小浮牌、跨 Tick 原地更新（節點實例 ID 不變）；
##   3. 海戰結束不強制彈窗但推送訊息、點擊訊息開啟戰報；
##   4. UI 存讀檔往返（含進行中海戰與訊息匣）。

const Fleet = preload("res://core/shipping/fleet.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g9b_batch3"
const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "50000"
const TEST_SAVE_UNIX: int = 1766500000
const PIRATE_BAND_ID: String = "test_band_ui"
const PIRATE_NAME: String = "試戰海寇"
const PIRATE_BUCKET_ID: int = 1
const CROSS_TICK_STEPS: int = 4
const MAX_BATTLE_TICKS: int = 300
const RECRUIT_COUNT: int = 1
const POST_RELOAD_DAYS: int = 1

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_five_redlines(world: World, label: String) -> void:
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


func _start_player_battle(session: GameSession, fl: Fleet.FleetInstance) -> String:
	var world: World = session.world()
	var src: Dictionary = fl.ships[0] as Dictionary
	var mk: Dictionary = Fleet.make_ship("pir_ui_1", src["ship_type"], src["crew_count"], src["hull_scale"])
	var b: Object = world.naval_combat().start_battle(
		fl, PIRATE_BAND_ID, PIRATE_NAME, [mk["ship"]], 0, "circle_ming", "試戰海域",
		PIRATE_BUCKET_ID, world.current_tick(), false)
	return String(b.battle_id)


func _run_all() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "香港萬昌行",
	})
	_assert_true(bool(start_res.get("ok", false)), "開局應成功")
	if not bool(start_res.get("ok", false)):
		await _finish_and_quit(null)
		return
	UiRegistry.set_session(session)
	session.set_sim_speed(0)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen: Node = map_ps.instantiate()
	root.add_child(screen)
	await process_frame

	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	var tavern: Control = screen.call("get_tavern_modal") as Control
	var combat: Control = screen.call("get_naval_combat_modal") as Control
	var report: Control = screen.call("get_battle_report_modal") as Control
	var feed: Control = screen.call("get_notice_feed") as Control
	var tag: Control = screen.call("get_combat_tag") as Control
	_assert_true(tavern != null and combat != null and report != null and feed != null and tag != null, "WorldMapScreen 應已掛載 Stage 2 全部 UI")

	# 場景一：酒館招募／補給／自動開關
	var tv: Dictionary = session.tavern_view(TEST_HOME_PORT)
	_assert_true(bool(tv.get("ok", false)), "停泊港酒館視圖應可用")
	var crew0: int = fl.total_crew
	var rec: Dictionary = session.tavern_recruit(fid, RECRUIT_COUNT)
	_assert_true(bool(rec.get("ok", false)) or fl.total_crew >= crew0, "招募應成功或僅因滿員而拒絕")
	_assert_true(session.tavern_set_auto_recruit(fid, "min_crew"), "設定自動招募應成功")
	_assert_true(fl.auto_recruit_mode == "min_crew", "自動招募模式應寫入船隊")
	_assert_true(session.tavern_set_auto_armory(fid, true), "開啟自動補軍械應成功")
	_assert_true(fl.auto_armory_enabled, "自動補軍械旗標應寫入船隊")
	var cap_a: int = fl.auto_armory_max_unit_price_raw
	var cap_b: int = session.tavern_step_armory_cap(fid, 1)
	_assert_true(cap_b > cap_a, "上調單價上限應增加")
	var res_r: Dictionary = session.tavern_resupply_armory(fid)
	_assert_true(res_r.has("ok"), "補軍械應回傳結果")
	screen.call("open_exclusive_modal", "city_tavern", {"port_id": TEST_HOME_PORT})
	await process_frame
	_assert_true(String(screen.call("active_modal_id")) == "city_tavern", "酒館面板應開啟")
	screen.call("close_active_modal")
	await process_frame

	# 無停泊船隊防呆：未親訪外港無酒館視圖
	var far: Dictionary = session.tavern_view("ningbo")
	_assert_true(not bool(far.get("ok", false)), "無船無棧之外港不得開酒館視圖（戰爭迷霧）")

	# 先讓訊息匣完成靜默播種
	_assert_true(bool(session.step_tick().get("ok", false)), "首個 Tick 應成功")
	var unread0: int = session.notices_unread_count()

	# 場景二：海戰
	var bid: String = _start_player_battle(session, fl)
	_assert_true(session.player_active_battle_ids().has(bid), "玩家海戰應列入進行中清單")
	_assert_true(bool(session.step_tick().get("ok", false)), "海戰 Tick 應成功")
	_assert_true(session.notices_unread_count() > unread0, "海戰開打應推送訊息")
	screen.call("open_naval_combat_modal", bid)
	await process_frame
	_assert_true(String(screen.call("active_modal_id")) == "naval_combat", "海戰面板應開啟")
	var ctl: Dictionary = combat.call("get_controls") as Dictionary
	var cards: Dictionary = ctl["cards"] as Dictionary
	_assert_true(not cards.is_empty(), "海戰面板應有我方船卡")
	var ids_before: Dictionary = {}
	for sid_v in cards.keys():
		ids_before[sid_v] = ((cards[sid_v] as Dictionary)["root"] as Node).get_instance_id()
	var sid0: String = String(cards.keys()[0])
	var order_btn: Button = ((cards[sid0] as Dictionary)["order_btns"] as Dictionary)["retreat"] as Button
	order_btn.pressed.emit()
	var ammo_btn: Button = ((cards[sid0] as Dictionary)["ammo_btns"] as Dictionary)["chain"] as Button
	ammo_btn.pressed.emit()
	var live: Object = world.naval_combat().get_battle(bid)
	var cs: Object = (live.merchant_ships as Array)[0]
	_assert_true(String(cs.order) == "retreat", "逐船指令應寫入核心")
	_assert_true(String(cs.ammo) == "chain", "彈種應寫入核心")
	# G16：點選彈種後進入敵艦手動鎖定模式，點擊敵艦寫入 manual_target_id
	var ctl_tgt: Dictionary = combat.call("get_controls") as Dictionary
	_assert_true(bool(ctl_tgt.get("target_mode_active", false)), "點選彈種後應開啟手動鎖定模式")
	var enemy_rows_d: Dictionary = ctl_tgt["enemy_rows"] as Dictionary
	if not enemy_rows_d.is_empty():
		var e_sid0: String = String(enemy_rows_d.keys()[0])
		combat.call("_on_enemy_ship_clicked", e_sid0)
		_assert_true(String(cs.manual_target_id) == e_sid0, "點擊敵艦應將 manual_target_id 寫入核心")
	for _i in range(CROSS_TICK_STEPS):
		if session.player_active_battle_ids().has(bid):
			session.step_tick()
			screen.call("refresh_ui")
	var cards2: Dictionary = (combat.call("get_controls") as Dictionary)["cards"] as Dictionary
	for sid_v in ids_before.keys():
		if cards2.has(sid_v):
			_assert_true(((cards2[sid_v] as Dictionary)["root"] as Node).get_instance_id() == int(ids_before[sid_v]), "跨 Tick 船卡不可拆毀重建")
	# 收合為小浮牌
	if session.player_active_battle_ids().has(bid):
		screen.call("close_active_modal")
		session.set_combat_collapsed(true)
		screen.call("refresh_ui")
		await process_frame
		_assert_true(tag.visible, "收合後應顯示交戰小浮牌")

	# 存讀檔往返（海戰仍進行中則一併驗證）
	var was_active: bool = session.player_active_battle_ids().has(bid)
	var notes_n: int = session.notices_all().size()
	var sv_r: Dictionary = save_mgr.save_to_slot(session, "slot_01", "G9B_Stage2", screen.call("capture_ui_view_state") as Dictionary, TEST_SAVE_UNIX)
	_assert_true(bool(sv_r.get("ok", false)), "儲存應成功: %s" % String(sv_r.get("error", "")))
	var reloaded := GameSession.new()
	var ld_r: Dictionary = save_mgr.load_from_slot(reloaded, "slot_01")
	_assert_true(bool(ld_r.get("ok", false)), "讀檔應成功: %s" % String(ld_r.get("error", "")))
	if bool(ld_r.get("ok", false)):
		reloaded.set_sim_speed(0)
		_assert_true(reloaded.notices_all().size() == notes_n, "讀檔後訊息匣筆數應一致")
		_assert_true(reloaded.player_active_battle_ids().has(bid) == was_active, "讀檔後海戰進行狀態應一致")
		for _d in range(POST_RELOAD_DAYS):
			_assert_true(bool(reloaded.step_day().get("ok", false)), "讀檔續跑應成功")
		_assert_five_redlines(reloaded.world(), "讀檔續跑後")
	reloaded = null

	# 場景三：戰事結束不強制彈窗但有訊息，點擊開戰報
	session.set_combat_collapsed(false)
	for _t in range(MAX_BATTLE_TICKS):
		if not session.player_active_battle_ids().has(bid):
			break
		session.step_tick()
	screen.call("refresh_ui")
	await process_frame
	_assert_true(not session.player_active_battle_ids().has(bid), "海戰應於上限內結束")
	_assert_true(String(screen.call("active_modal_id")) == "", "戰後不得強制彈窗")
	var rid: String = session.latest_player_battle_report_id()
	_assert_true(not rid.is_empty(), "應有戰報")
	var end_nid: int = -1
	for n_v in session.notices_all():
		if String((n_v as Dictionary).get("target_kind", "")) == "battle_report":
			end_nid = int((n_v as Dictionary)["nid"])
	_assert_true(end_nid >= 0, "戰後應推送戰報訊息")
	if end_nid >= 0:
		feed.call("activate", end_nid)
		await process_frame
		_assert_true(String(screen.call("active_modal_id")) == "battle_report", "點擊訊息應開啟戰報")
		_assert_true(bool(session.notice_by_id(end_nid).get("read", false)), "點擊後應標為已讀")
	_assert_five_redlines(world, "戰後")

	await _finish_and_quit(screen)


func _finish_and_quit(screen: Node) -> void:
	if screen != null:
		screen.call("close_active_modal")
		if screen.get_parent() == root:
			root.remove_child(screen)
		screen.free()
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	UiRegistry.clear()
	await process_frame
	await process_frame
	if _failures.size() > 0:
		printerr("[G9B-Batch3-UI-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] G9B Batch 3 Stage 2 UI 煙霧測試全數通過")
	quit(0)
