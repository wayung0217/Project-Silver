extends SceneTree
## M6 批次一無頭 UI 煙霧與記憶體修剪／香港開局整合測試。
## 執行：
##   godot --headless --path godot --script res://tests/m6_batch1_smoke.gd

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")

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
	_test_emergency_overdraft_repair()
	_assert_eq_str(Int128Math.last_error, "", "Int128Math 全程應無算術溢位或除零錯誤")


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


func _assert_five_redlines(world: World, label_prefix: String, day_res: Dictionary = {}) -> void:
	if not day_res.is_empty():
		var st: Dictionary = day_res.get("settlement", {})
		var mc: Dictionary = st.get("money_conservation", {})
		var gc: Dictionary = st.get("global_goods_conservation", {})
		_assert_eq_int(int(mc.get("imbalance_raw", -1)), 0, "%s 全圖金錢守恆應為 0" % label_prefix)
		_assert_true(bool(gc.get("ok", false)), "%s 全球貨物守恆應為 ok" % label_prefix)
	var acct_eng = world.accounting_engine()
	var ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(ctx)
	_assert_eq_int(int(cash_recon.get("max_abs_diff_raw", -1)), 0, "%s 現金調節誤差應為 0" % label_prefix)
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "%s 船隊對商會總帳誤差應為 0" % label_prefix)
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "%s 城主雙分部對帳誤差應為 0" % label_prefix)


func _find_first_texture_rect(node: Node) -> TextureRect:
	if node is TextureRect:
		return node as TextureRect
	for ch in node.get_children():
		var found: TextureRect = _find_first_texture_rect(ch)
		if found != null:
			return found
	return null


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


func _test_assets_44_and_theme() -> void:
	var ap: AssetProvider = UiRegistry.get_assets()
	const MIN_ASSETS: int = 100
	_assert_true(ap.asset_count() >= MIN_ASSETS, "標準資產表註冊數應 >= %d（實測 %d）" % [MIN_ASSETS, ap.asset_count()])
	_assert_eq_int(ap.hud_topbar_height(), 64, "HUD-1 頂欄高度設定應為 64")
	_assert_eq_int(ap.fleet_sidebar_width(), 360, "HUD-2 右側船隊專欄寬度設定應為 360")
	_assert_eq_int(ap.safe_right_edge_x(), 1560, "右側安全線設定應為 1560")
	_assert_eq_str(ap.default_reputation_label(), "頗具名望 · 三階", "預設聲望文案應符合規格")

	var silk_entry: Dictionary = ap.asset_entry("Icon_Good_SilkFabric")
	_assert_eq_str(String(silk_entry.get("filename", "")), "Icon_Good_SilkFabric.png", "silk 主檔名應為 Icon_Good_SilkFabric.png")
	_assert_true((silk_entry.get("aliases", []) as Array).has("Icon_Good_Silk.png"), "silk 應含 Icon_Good_Silk.png 別名回退")

	var stats: Dictionary = ap.preload_all_assets()
	_assert_eq_int(int(stats["total"]), ap.asset_count(), "預載入總資產數應等於註冊數")
	_assert_eq_int(int(stats["png_count"]), ap.asset_count(), "全部註冊資產應載入真 PNG（不走過渡佔位）")
	_assert_eq_int(int(stats["procedural_count"]), 0, "程式合成佔位數應為 0")
	for k in ap.ordered_asset_keys():
		var tex: Texture2D = ap.get_texture(String(k))
		_assert_true(tex != null and tex.get_width() > 0 and tex.get_height() > 0, "資產 %s 貼圖應有效" % String(k))

	var disk_pngs: PackedStringArray = ap.list_disk_art_pngs()
	var reg_paths: Dictionary = ap.registered_art_png_paths()
	for dp in disk_pngs:
		_assert_true(reg_paths.has(dp), "磁碟資產未登記於 ui_theme_palette.json：%s" % dp)
	for rp_v in reg_paths.keys():
		var rp: String = String(rp_v)
		_assert_true(disk_pngs.has(rp), "資產總表幽靈路徑（磁碟不存在）：%s" % rp)

	var map_tex: Texture2D = ap.get_texture("Sea_Map_EastAsia_Base")
	_assert_eq_int(map_tex.get_width(), 6400, "海圖底板實測寬度應為 6400")
	_assert_eq_int(map_tex.get_height(), 4800, "海圖底板實測高度應為 4800")

	var active_ring: Texture2D = ap.get_texture("Map_Node_Waypoint_Active")
	var ring_img: Image = active_ring.get_image()
	_assert_true(ring_img != null, "Map_Node_Waypoint_Active 應可讀取影像")
	if ring_img != null:
		var center_c: Color = ring_img.get_pixel(ring_img.get_width() / 2, ring_img.get_height() / 2)
		_assert_true(center_c.a == 0.0, "Map_Node_Waypoint_Active 中央必須完全透明挖空 (alpha == 0)")

	var tb: ThemeBuilder = UiRegistry.get_theme_builder()
	_assert_true(tb.theme() != null and tb.numeric_font() != null, "ThemeBuilder 與等寬數字字型應就緒")
	var fs: String = tb.font_source()
	var has_mtk: bool = FileAccess.file_exists(ProjectSettings.globalize_path("res://assets/fonts/MingTradeKai-Regular.ttf"))
	if has_mtk:
		_assert_eq_str(fs, "ming_trade_kai", "存在 MingTradeKai 主字體時 font_source 應為 ming_trade_kai")
		_assert_eq_str(tb.font_display_name(), "寒蟬正楷 × EB Garamond", "主字體顯示名稱應為 寒蟬正楷 × EB Garamond")
	else:
		_assert_true(fs == "cached_noto_serif" or fs == "system_fallback", "退回備援字體來源應合法（%s）" % fs)
	print("[G8B-Assets] font_source=%s display=%s assets=%s disk_pngs=%d" % [fs, tb.font_display_name(), str(stats), disk_pngs.size()])


func _test_scenes_main_menu_and_world_map() -> void:
	UiRegistry.set_save_dir_override("user://saves_test_m6_empty")
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	var menu_ps: PackedScene = ResourceLoader.load(MAIN_MENU_SCN_PATH) as PackedScene
	_assert_true(menu_ps != null, "應成功載入 main_menu.tscn")
	if menu_ps == null:
		UiRegistry.set_save_dir_override("")
		return
	var menu: Node = menu_ps.instantiate()
	root.add_child(menu)

	var bg_tr: TextureRect = _find_first_texture_rect(menu)
	_assert_true(bg_tr != null and bg_tr.texture != null, "主選單應掛載海圖背景 TextureRect")
	if bg_tr != null and bg_tr.texture != null:
		_assert_eq_int(bg_tr.texture.get_width(), 6400, "主選單海圖背景寬度應為 6400")
		_assert_eq_int(bg_tr.texture.get_height(), 4800, "主選單海圖背景高度應為 4800")

	var btns: Dictionary = menu.call("get_menu_buttons")
	_assert_eq_int(btns.size(), 6, "主選單應有 6 顆按鈕")
	for e_id in ["new_game", "load_game", "options", "quit"]:
		_assert_true(not (btns[e_id] as Button).disabled, "%s 應可按" % e_id)
	for d_id in ["continue", "mods"]:
		_assert_true((btns[d_id] as Button).disabled, "%s 在無存檔時應呈置灰禁用態" % d_id)

	var start_res: Dictionary = menu.call("start_new_game_session", 42)
	_assert_true(bool(start_res.get("ok", false)), "主選單啟動新遊戲應成功")

	root.remove_child(menu)
	menu.free()
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		return
	var map_screen: Control = map_ps.instantiate() as Control
	root.add_child(map_screen)

	var session: GameSession = map_screen.call("get_session")
	var cam: Camera2D = map_screen.call("get_camera")
	var top_bar: Control = map_screen.call("get_top_bar")
	var canvas: Node = map_screen.call("get_map_canvas")
	var sidebar: Control = map_screen.call("get_fleet_sidebar")
	var modal_stage: Control = map_screen.call("get_modal_stage")
	var acct_modal: Control = map_screen.call("get_accounting_modal")
	var ph_modal: Control = map_screen.call("get_placeholder_modal")
	var ctrls: Dictionary = top_bar.call("get_controls")

	_assert_true(session != null and session.is_ready(), "WorldMapScreen 應持有就緒之 GameSession")
	session.set_sim_speed(0)

	# 驗證 sea_map_layout.json 31 節點（18 港 + 13 要衝）與 Stage 1 座標對齊
	var lay_nodes: Dictionary = session.layout().get("nodes", {})
	_assert_eq_int(lay_nodes.size(), 31, "海圖座標設定應包含全部 31 節點（18 港 + 13 要衝）")
	_assert_true(session.node_pixel_pos("hongkong").distance_to(Vector2(1300.0, 925.0)) < 0.5, "香港座標應為 (1300, 925)")
	_assert_true(session.node_pixel_pos("nagasaki").distance_to(Vector2(2148.0, 458.0)) < 0.5, "長崎座標應為 (2148, 458)")
	_assert_true(session.node_pixel_pos("cp_tw_strait").distance_to(Vector2(1555.0, 845.0)) < 0.5, "台灣海峽要衝座標應為 (1555, 845)")
	_assert_true(session.node_pixel_pos("cp_longyamen").distance_to(Vector2(715.0, 1838.0)) < 0.5, "龍牙門要衝座標應為 (715, 1838)")

	# HUD-1 頂欄規範與城內切換按鈕顯隱
	_assert_true(absf(top_bar.offset_bottom - 64.0) < 0.5, "HUD-1 頂欄高度應為 64 px")
	_assert_true("50,000.00" in (ctrls["silver_label"] as Label).text, "頂欄庫銀應顯示 50,000.00 兩")
	_assert_true("商引" in (ctrls["reputation_label"] as Label).text and "一階" in (ctrls["reputation_label"] as Label).text, "頂欄應顯示母港／當前港商圈商引與一階進度")
	_assert_true(not ("Lv." in (ctrls["reputation_label"] as Label).text), "頂欄聲望不得包含 Lv. 字樣")
	_assert_true("嘉靖元年" in (ctrls["date_label"] as Label).text, "頂欄應顯示嘉靖元年")
	var btn_exit_sea: Button = ctrls["btn_exit_to_seamap"] as Button
	_assert_true(btn_exit_sea != null and not btn_exit_sea.visible, "海圖模式應隱藏出海圖按鈕")

	map_screen.call("enter_city_view", "hongkong")
	_assert_eq_str(String(map_screen.call("view_mode")), "city", "enter_city_view 後應進入 city 模式")
	_assert_true(btn_exit_sea.visible, "城內景模式應顯示出海圖按鈕")
	map_screen.call("return_to_seamap")
	_assert_eq_str(String(map_screen.call("view_mode")), "seamap", "return_to_seamap 後應回到 seamap 模式")
	_assert_true(not btn_exit_sea.visible, "返回海圖模式後應再次隱藏出海圖按鈕")

	var hk_groups: Dictionary = session.fleets_by_discrete_node().get("hongkong", {})
	_assert_eq_int((hk_groups.get("player_fleets", []) as Array).size(), 1, "離散節點香港應含 1 支我方船隊")
	_assert_true(session.get_port_tier("hongkong") >= 1, "香港初始地標等級應 >= 1")
	var hk_pos: Vector2 = session.node_pixel_pos("hongkong")
	_assert_true(cam.position.distance_to(hk_pos) < 300.0, "開局鏡頭應對焦香港（目前=%s, 香港=%s）" % [str(cam.position), str(hk_pos)])

	# HUD-2 右側常駐船隊專欄檢查
	_assert_true(sidebar != null, "應掛載 HUD-2 FleetSidebar")
	_assert_true(absf(sidebar.offset_left - (-360.0)) < 0.5, "HUD-2 offset_left 應為 -360.0")
	_assert_true(absf(sidebar.offset_top - 64.0) < 0.5, "HUD-2 offset_top 應為 64.0")
	_assert_eq_int(int(sidebar.call("active_tab")), FleetSidebar.TAB_LIST, "預設應開啟船隊列表分頁")
	var sb_ctrls: Dictionary = sidebar.call("get_controls")
	var list_cards_box: Control = sb_ctrls["list_cards_box"] as Control
	_assert_true(list_cards_box.get_child_count() >= 1, "船隊列表應列出我方船隊卡片")

	sidebar.call("select_fleet", "player_fleet_1", true)
	_assert_eq_int(int(sidebar.call("active_tab")), FleetSidebar.TAB_STATUS, "點選船隊後應切換至船隊狀態分頁")
	sidebar.call("set_mgmt_subtab", FleetSidebar.MGMT_SHIPS)
	var ships_box: Control = sidebar.find_child("MgmtShipsBox", true, false) as Control
	_assert_true(ships_box != null and ships_box.visible, "艦船明細子分頁應可見")
	_assert_true(_node_tree_contains_text(ships_box, "福船"), "艦船明細應顯示福船")
	_assert_true(_node_tree_contains_text(ships_box, "第1艦"), "艦船明細應顯示第1艦")
	_assert_true(not _node_tree_contains_text(ships_box, "player_ship_1"), "艦船明細不得外露內部變數 player_ship_1")

	sidebar.call("set_finance_subtab", FleetSidebar.FIN_TOTAL)
	var fin_rows_box: Control = sb_ctrls["fin_rows_box"] as Control
	var row_net: Control = fin_rows_box.find_child("RowNetProfit", true, false) as Control
	var row_wage: Control = fin_rows_box.find_child("RowCrewDailyWage", true, false) as Control
	_assert_true(row_net != null and row_wage != null, "船隊財務應包含累計淨利與水手日薪列")
	if row_net != null and row_wage != null:
		_assert_true(row_net.get_index() < row_wage.get_index(), "水手日薪支出必須排在船隊累計淨利下方")

	sidebar.call("set_finance_subtab", FleetSidebar.FIN_AUTO)
	var fin_auto_box: Control = sidebar.find_child("FinanceAutoBox", true, false) as Control
	_assert_true(fin_auto_box != null and fin_auto_box.visible, "自動貿易財務子分頁應可見")
	_assert_true(_node_tree_contains_text(fin_auto_box, "尚未啟用自動貿易路線"), "自動貿易財務應顯示未啟用提示")

	# 左中區單一主彈窗互斥舞台檢查
	_assert_true(modal_stage != null, "應掛載 LeftCenterModalStage")
	if modal_stage != null:
		_assert_true(absf(modal_stage.offset_right - (-360.0)) < 0.5, "LeftCenterModalStage 不得越過 x=1560 安全線")
		_assert_true(absf(modal_stage.offset_top - 64.0) < 0.5, "LeftCenterModalStage 應自 y=64 開始")
	var ar_modal: Control = map_screen.call("get_auto_route_modal") as Control
	var ym_modal: Control = map_screen.call("get_yamen_modal") as Control
	var bg_modal: Control = map_screen.call("get_broker_guild_modal") as Control
	_assert_true(ar_modal != null and ym_modal != null and bg_modal != null, "應掛載 AutoRouteModal、YamenTreasuryModal 與 BrokerGuildModal")
	map_screen.call("open_exclusive_modal", "accounting")
	_assert_true(acct_modal.visible and not ph_modal.visible and not ar_modal.visible and not ym_modal.visible and not bg_modal.visible, "開啟帳房時其他彈窗應互斥關閉")
	map_screen.call("open_exclusive_modal", "city_yamen_treasury", {"city_id": "hongkong"})
	_assert_true((not acct_modal.visible) and (not ph_modal.visible) and ym_modal.visible and not bg_modal.visible, "開啟市舶司公庫時應展示 YamenTreasuryModal 並關閉帳房")
	map_screen.call("open_exclusive_modal", "city_broker_guild")
	_assert_true((not ym_modal.visible) and (not ph_modal.visible) and bg_modal.visible, "開啟牙行商會時應展示 BrokerGuildModal 且市舶司互斥關閉")
	map_screen.call("open_exclusive_modal", "dispatch_autoroute")
	_assert_true((not bg_modal.visible) and (not ph_modal.visible) and ar_modal.visible, "開啟自動航線彈窗時牙行彈窗應互斥關閉")
	map_screen.call("close_active_modal")
	_assert_true((not acct_modal.visible) and (not ph_modal.visible) and (not ar_modal.visible) and (not ym_modal.visible) and (not bg_modal.visible), "close_active_modal 後彈窗皆應隱藏")

	# 推進 24 ticks（滿 1 天）驗證時鐘
	for _t in range(TICKS_PER_DAY):
		var sr: Dictionary = session.step_tick()
		_assert_true(bool(sr.get("advanced", false)), "單 tick 推進應成功")
	map_screen.call("refresh_ui")
	_assert_true("第2日" in (ctrls["date_label"] as Label).text, "推進 24 ticks 後頂欄應進入第2日")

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

	# 右欄停港極簡修船（常規現金修滿）
	sidebar.call("set_mgmt_subtab", FleetSidebar.MGMT_INFO)
	var world: World = session.world()
	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	var max_h: int = int(pf.ships[0]["max_hull_raw"])
	pf.update_ships_hull({"player_ship_1": int(max_h * 70 / 100)})
	sidebar.call("refresh")
	var r_spec: Dictionary = sidebar.call("last_repair_spec")
	_assert_eq_str(String(r_spec.get("mode", "")), "routine", "70% 耐久且現金充足應顯示常規修滿")
	var rep_res: Dictionary = sidebar.call("execute_repair_action")
	_assert_true(bool(rep_res.get("ok", false)), "常規現金修滿執行應成功")
	_assert_true(pf.is_repairing(world.current_tick()), "常規修船後船隊應進入維修狀態")
	_assert_true(IntFrac.eq(pf.min_hull_ratio, IntFrac.one()), "常規修船後最低耐久應回滿 100%")
	var day_r: Dictionary = world.advance_day()
	_assert_true(bool(day_r.get("ok", false)), "常規修船後推進 1 天應成功")
	_assert_five_redlines(world, "常規修船後", day_r)

	root.remove_child(map_screen)
	map_screen.free()


func _test_emergency_overdraft_repair() -> void:
	var gs := GameSession.new()
	var res: Dictionary = gs.start_new_game(42, {"starting_cash": "10"})
	_assert_true(bool(res.get("ok", false)), "低現金測試開局應成功: %s" % str(res.get("error", "")))
	if not bool(res.get("ok", false)):
		return

	var em_sb := FleetSidebar.new()
	em_sb.name = "TempEmergencySidebar"
	root.add_child(em_sb)
	em_sb.setup(gs, UiRegistry.get_assets(), UiRegistry.get_theme_builder())
	em_sb.select_fleet("player_fleet_1", true)
	em_sb.set_mgmt_subtab(FleetSidebar.MGMT_INFO)

	var world: World = gs.world()
	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	var max_h: int = int(pf.ships[0]["max_hull_raw"])
	pf.update_ships_hull({"player_ship_1": int(max_h * 15 / 100)})
	em_sb.refresh()

	var em_spec: Dictionary = em_sb.last_repair_spec()
	_assert_eq_str(String(em_spec.get("mode", "")), "emergency", "15% 紅燈低現金時應切換為緊急賒帳修至40%")
	var rep_res: Dictionary = em_sb.execute_repair_action()
	_assert_true(bool(rep_res.get("ok", false)), "緊急賒帳修至40% 執行應成功")
	_assert_true(IntFrac.eq(pf.min_hull_ratio, IntFrac.make(2, 5)), "緊急賒帳修船後最低耐久應為 40% (2/5)")
	_assert_true(gs.player_silver_raw() < 0, "低現金緊急賒帳修船後庫銀應允許轉負")

	var day_r: Dictionary = world.advance_day()
	_assert_true(bool(day_r.get("ok", false)), "緊急賒帳修船後推進 1 天應成功")
	_assert_five_redlines(world, "緊急賒帳修船後", day_r)

	root.remove_child(em_sb)
	em_sb.free()

