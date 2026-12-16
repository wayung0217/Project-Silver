extends SceneTree
## M6 批次一無頭 UI 煙霧與記憶體修剪／香港開局整合測試。
## 執行：
##   godot --headless --path godot --script res://tests/m6_batch1_smoke.gd

const Ledger = preload("res://core/economy/ledger.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")

const MAIN_MENU_SCN_PATH: String = "res://ui/main_menu/main_menu.tscn"
const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TICKS_PER_DAY: int = 24
const FIVE_DAYS: int = 5
const BYTES_PER_MIB: int = 1048576

var _failures: PackedStringArray = PackedStringArray()


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


var _done: bool = false


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	_run_all()
	if _failures.is_empty():
		print("[PASS] M6 批次一全部整合與 UI 煙霧檢查通過")
		UiRegistry.clear()
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _run_all() -> void:
	_test_player_start_and_memory_prune()
	_test_assets_44_and_theme()
	_test_scenes_main_menu_and_world_map()


func _test_player_start_and_memory_prune() -> void:
	var mem0: int = OS.get_static_memory_usage()
	var gs := GameSession.new()
	var res: Dictionary = gs.start_new_game(42)
	_assert_true(bool(res.get("ok", false)), "HongKong player_start 開局應成功: %s" % str(res.get("error", "")))
	if not bool(res.get("ok", false)):
		return

	var world: World = gs.world()
	var led: Ledger = gs.ledger()
	var built: Dictionary = gs.built_payload()
	var acct_eng = world.accounting_engine()
	var bi = built.get("broker_intel", null)
	var m_scale: int = int(world.config()["money_scale"])

	_assert_eq_str(String(built.get("player_id", "")), "player_1", "player_id 應為 player_1")
	_assert_eq_str(String(built.get("player_home_port_id", "")), "hongkong", "開局母港應為 hongkong")
	_assert_eq_int(gs.player_silver_raw(), 50000 * m_scale, "起始庫銀應為 50,000 兩")

	var wh: Warehouse = world.get_player_warehouse("hongkong", "player_1")
	_assert_true(wh != null, "應於香港建立玩家倉庫")

	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	_assert_true(pf != null, "應建立 player_fleet_1")
	if pf != null:
		_assert_eq_str(String(pf.current_port_id), "hongkong", "初始玩家船隊應停泊香港")
		_assert_eq_str(String(pf.ships[0]["ship_type_id"]), "fuchuan", "初始玩家船隻應為福船")

	for d in range(1, FIVE_DAYS + 1):
		var dr: Dictionary = world.advance_day()
		_assert_true(bool(dr.get("ok", false)), "Day %d 推進應成功" % d)
		var st: Dictionary = dr.get("settlement", {})
		var mc: Dictionary = st.get("money_conservation", {})
		var gc: Dictionary = st.get("global_goods_conservation", {})
		_assert_eq_int(int(mc.get("imbalance_raw", -1)), 0, "Day %d 全圖金錢守恆應為 0" % d)
		_assert_true(bool(gc.get("ok", false)), "Day %d 全球貨物守恆應為 ok" % d)

	var ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(ctx)
	_assert_eq_int(int(cash_recon.get("max_abs_diff_raw", -1)), 0, "5 天後現金調節誤差應為 0")
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "5 天後船隊對商會總帳誤差應為 0")
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "5 天後城主雙分部對帳誤差應為 0")

	var mem1: int = OS.get_static_memory_usage()
	var prune_info: Dictionary = {}
	if bi != null:
		prune_info = bi.prune_stale_caches()
		_assert_true(
			int(prune_info.get("prep_remaining", 0)) <= int(prune_info.get("live_snapshot_count", 0)),
			"牙行修剪後殘留快取數不應超過現役快照總數"
		)
	var mem2: int = OS.get_static_memory_usage()
	print("[M6-Mem] hongkong_5d: start=%d MiB end=%d MiB after_prune=%d MiB broker_prune=%s" % [
		mem0 / BYTES_PER_MIB, mem1 / BYTES_PER_MIB, mem2 / BYTES_PER_MIB, str(prune_info)
	])


func _test_assets_44_and_theme() -> void:
	var ap: AssetProvider = UiRegistry.get_assets()
	_assert_eq_int(ap.asset_count(), 44, "標準資產表應正好為 44 項")

	var silk_entry: Dictionary = ap.asset_entry("Icon_Good_SilkFabric")
	_assert_eq_str(String(silk_entry.get("filename", "")), "Icon_Good_SilkFabric.png", "silk 主檔名應為 Icon_Good_SilkFabric.png")
	_assert_true((silk_entry.get("aliases", []) as Array).has("Icon_Good_Silk.png"), "silk 應含 Icon_Good_Silk.png 別名回退")

	var stats: Dictionary = ap.preload_all_44_assets()
	_assert_eq_int(int(stats["total"]), 44, "預載入總資產數應為 44")
	for k in ap.ordered_asset_keys():
		var tex: Texture2D = ap.get_texture(String(k))
		_assert_true(tex != null and tex.get_width() > 0 and tex.get_height() > 0, "資產 %s 貼圖應有效" % String(k))

	var active_ring: Texture2D = ap.get_texture("Map_Node_Waypoint_Active")
	var ring_img: Image = active_ring.get_image()
	if ring_img != null:
		var center_c: Color = ring_img.get_pixel(ring_img.get_width() / 2, ring_img.get_height() / 2)
		_assert_true(center_c.a == 0.0, "Map_Node_Waypoint_Active 中央必須完全透明挖空 (alpha == 0)")

	var tb: ThemeBuilder = UiRegistry.get_theme_builder()
	_assert_true(tb.theme() != null and tb.numeric_font() != null, "ThemeBuilder 與等寬數字字型應就緒")
	print("[M6-Assets] font_source=%s assets=%s" % [tb.font_source(), str(stats)])


func _test_scenes_main_menu_and_world_map() -> void:
	var menu_ps: PackedScene = ResourceLoader.load(MAIN_MENU_SCN_PATH) as PackedScene
	_assert_true(menu_ps != null, "應成功載入 main_menu.tscn")
	if menu_ps == null:
		return
	var menu: Node = menu_ps.instantiate()
	root.add_child(menu)

	var btns: Dictionary = menu.call("get_menu_buttons")
	_assert_eq_int(btns.size(), 6, "主選單應有 6 顆按鈕")
	_assert_true(not (btns["new_game"] as Button).disabled, "開始新遊戲應可按")
	_assert_true(not (btns["quit"] as Button).disabled, "離開遊戲應可按")
	for d_id in ["continue", "load_game", "options", "mods"]:
		_assert_true((btns[d_id] as Button).disabled, "%s 應呈置灰禁用態" % d_id)

	var start_res: Dictionary = menu.call("start_new_game_session", 42)
	_assert_true(bool(start_res.get("ok", false)), "主選單啟動新遊戲應成功")

	root.remove_child(menu)
	menu.free()

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		return
	var map_screen: Node = map_ps.instantiate()
	root.add_child(map_screen)

	var session: GameSession = map_screen.call("get_session")
	var cam: Camera2D = map_screen.call("get_camera")
	var top_bar: Node = map_screen.call("get_top_bar")
	var canvas: Node = map_screen.call("get_map_canvas")
	var ctrls: Dictionary = top_bar.call("get_controls")

	_assert_true(session != null and session.is_ready(), "WorldMapScreen 應持有就緒之 GameSession")
	_assert_true("50,000.0" in (ctrls["silver_label"] as Label).text, "頂欄庫銀應顯示 50,000.0 兩")
	_assert_true("嘉靖元年" in (ctrls["date_label"] as Label).text, "頂欄應顯示嘉靖元年")
	var hk_groups: Dictionary = session.fleets_by_discrete_node().get("hongkong", {})
	_assert_eq_int((hk_groups.get("player_fleets", []) as Array).size(), 1, "離散節點香港應含 1 支我方船隊")
	_assert_true(session.get_port_tier("hongkong") >= 1, "香港初始地標等級應 >= 1")
	var hk_pos: Vector2 = session.node_pixel_pos("hongkong")
	_assert_true(cam.position.distance_to(hk_pos) < 300.0, "開局鏡頭應對焦香港（目前=%s, 香港=%s）" % [str(cam.position), str(hk_pos)])

	# 推進 24 ticks（滿 1 天）驗證時鐘與守恆
	for _t in range(TICKS_PER_DAY):
		var sr: Dictionary = session.step_tick()
		_assert_true(bool(sr.get("advanced", false)), "單 tick 推進應成功")
	map_screen.call("refresh_ui")
	_assert_true("第2日" in (ctrls["date_label"] as Label).text, "推進 24 ticks 後頂欄應進入第2日")

	# 節點選取與預覽卡
	map_screen.call("select_node", "hongkong")
	var preview: PanelContainer = map_screen.call("get_preview_card")
	_assert_true(preview.visible, "選取香港後預覽浮卡應顯示")
	_assert_true("香港" in (preview.find_child("PreviewTitleLabel", true, false) as Label).text, "預覽卡標題應含香港")

	# F12 座標校準模式與拖曳重置（不覆寫磁碟設定）
	_assert_true(not bool(map_screen.call("is_calibration_bar_visible")), "預設應隱藏 F12 校準條")
	map_screen.call("toggle_calibration_mode")
	_assert_true(bool(map_screen.call("is_calibration_bar_visible")), "按 F12 後應顯示校準條")
	canvas.call("set_node_position", "hongkong", hk_pos + Vector2(30.0, 20.0))
	canvas.call("reset_positions_from_session")
	var restored_pos: Vector2 = (canvas.call("get_node_positions") as Dictionary)["hongkong"]
	_assert_true(restored_pos.distance_to(hk_pos) < 1.0, "重置預設應還原香港原始座標")
	map_screen.call("toggle_calibration_mode")
	_assert_true(not bool(map_screen.call("is_calibration_bar_visible")), "再按 F12 應關閉校準條")

	root.remove_child(map_screen)
	map_screen.free()
