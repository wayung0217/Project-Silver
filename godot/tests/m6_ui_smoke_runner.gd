extends SceneTree
## M6 v7.2 雙畫面架構與 44 真圖全流程無頭 UI 煙霧測試（GitHub Actions `godot-ui-smoke` 唯一入口）：
## 1. 44/44 真 PNG 載入（procedural_count == 0，Icon_Good_SilkFabric.png＋別名＋透明羅盤）＋雙軌字型（cached_noto_serif＋system_fallback）；
## 2. MainMenu（6 按鈕與開新局）➔ HUD-1（1920×64、出海圖於海圖隱藏）＋ HUD-2 FleetSidebar（x=1560、水手日薪置於淨利下）；
## 3. 香港同港造船急單雙通道實測：market_wh 急單提示＋2A 直貿寫入 non_fleet、market_ship 急單優先高價撮合並扣減急單餘量；
## 4. 倉船裝卸 ➔ 完工領船＋分拆 2 隊＋開窗即時切換船隊＋30 天價格走勢圖與牙行／私簿雙來源；
## 5. 危船 <=20% 紅燈禁航木牌 ➔ 右欄常規修船自動關牌 ➔ 出航廣州 ➔ 無商棧港廣州強制置灰不可用通道；
## 6. 進城 CityInteriorView（2:1 等角九座建築分流＋碼頭停泊旗艦聯動）：⑩ 城市信息（4 階層＋6 類建築）、⑧ 住宅（0 棟空置＋有物業 4 階 NOI）、
##    ⑨ 工坊（0 間空置＋T1 滿編/T2 缺工鎖價耗料/T3 封存停工照繳地租與防除零）、餘下 2 個「功能未開放」印匾（市舶司／牙行）、造船塢三分頁與城內共用市集；
## 7. 返回海圖 ➔ ④ AccountingModal ➔ G7A 造船塢與測試司注資 ➔ G7B 商棧雙分頁／特產白名單／自動航線雙欄與虛線預覽 ➔ G6B 系統與存讀檔 ➔ 終局五大紅線誤差全 0 raw；
## 8. Gate 1 版面防壓線與去塑膠檢核：Label 零殘留陰影、頂欄按鈕 y∈[10,54] 且 h<=30、9-Slice 彈窗與右欄四邊安全距 >=34px、零 Emoji／[接口]、Toast 與 PortInfoPopup 幾何。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const CityInfoModal = preload("res://ui/world_map/city_info_modal.gd")
const PlayerHousingModal = preload("res://ui/world_map/player_housing_modal.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const BrokerGuildModal = preload("res://ui/world_map/broker_guild_modal.gd")
const PlaceholderModal = preload("res://ui/world_map/placeholder_modal.gd")
const PriceTrendChart = preload("res://ui/world_map/price_trend_chart.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")
const SaveLoadModal = preload("res://ui/common/save_load_modal.gd")
const DevConsolePanel = preload("res://ui/world_map/dev_console_panel.gd")

const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UICompactCoinButton = preload("res://ui/components/ui_compact_coin_button.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const MAIN_MENU_SCN_PATH: String = "res://ui/main_menu/main_menu.tscn"
const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const G6B_CI_SAVE_DIR: String = "user://saves_test_ci_smoke"
const SEED_ID: int = 42
const BYTES_PER_MIB: int = 1048576
const SAFE_RIGHT_EDGE_X: int = 1560
const EXPECTED_ACTIVE_GOODS: int = 20
const MIN_REGISTERED_ASSETS_COUNT: int = 100
const EXPECTED_CITIES_COUNT: int = 18
const EXPECTED_TRACKS_COUNT: int = 9
const EXPECTED_TRADERS_COUNT: int = 25
const MAX_COOL_WAIT_TICKS: int = 360
const MAX_VOYAGE_WAIT_TICKS: int = 240
const MAX_BUILD_WAIT_DAYS: int = 60

var _failures: PackedStringArray = PackedStringArray()
var _phase: int = 0
var _finished: bool = false
var _phase1_finished: bool = false
var _run_all_finished: bool = false

var _mem_start: int = 0
var _main_font_src: String = ""
var _map_screen: Control = null
var _temp_setup_modal: NewGameSetupModal = null
var _ci_g7a_docked_fid: String = ""
var _ci_g7a_docked_port: String = ""


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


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


func _assert_modal_rect_inside_safe_edge(frame: PanelContainer, label: String, ex: float, ey: float, ew: float, eh: float) -> void:
	_assert_true(frame != null, "%s 應具備外框 PanelContainer" % label)
	if frame == null:
		return
	var r: Rect2 = frame.get_global_rect()
	_assert_true(absf(r.position.x - ex) < 0.5, "%s X 應為 %.0f（actual=%.1f）" % [label, ex, r.position.x])
	_assert_true(absf(r.position.y - ey) < 0.5, "%s Y 應為 %.0f（actual=%.1f）" % [label, ey, r.position.y])
	_assert_true(absf(r.size.x - ew) < 0.5, "%s W 應為 %.0f（actual=%.1f）" % [label, ew, r.size.x])
	_assert_true(absf(r.size.y - eh) < 0.5, "%s H 應為 %.0f（actual=%.1f）" % [label, eh, r.size.y])
	_assert_true(r.position.x + r.size.x < float(SAFE_RIGHT_EDGE_X), "%s 右緣必須嚴格小於 1560" % label)


func _assert_zero_label_shadow() -> void:
	var tb: ThemeBuilder = UiRegistry.get_theme_builder()
	var th: Theme = tb.theme()
	_assert_true(th != null, "Gate1: Theme 應已建立")
	if th == null:
		return
	var sc: Color = th.get_color("font_shadow_color", "Label")
	_assert_true(sc.a < 0.01, "Gate1: Label 不得有殘留模糊陰影 (alpha=%.3f)" % sc.a)
	_assert_eq_int(th.get_constant("shadow_offset_x", "Label"), 0, "Gate1: Label shadow_offset_x 必須為 0")
	_assert_eq_int(th.get_constant("shadow_offset_y", "Label"), 0, "Gate1: Label shadow_offset_y 必須為 0")


func _assert_topbar_buttons_in_channel(top_bar: Control, mode_tag: String) -> void:
	_assert_true(top_bar != null, "Gate1: top_bar 不可為空")
	if top_bar == null:
		return
	_assert_true(absf(top_bar.offset_bottom - 64.0) < 0.5, "Gate1(%s): HUD-1 頂欄高度應為 64 px" % mode_tag)
	var stack: Array = [top_bar]
	var checked: int = 0
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		for ch in cur.get_children():
			stack.append(ch)
			if ch is Button and (ch as Control).visible:
				var b: Button = ch as Button
				var r: Rect2 = b.get_global_rect()
				checked += 1
				_assert_true(r.position.y >= 10.0, "Gate1(%s): 頂欄按鈕 %s 上緣不得壓框 (y=%.1f)" % [mode_tag, b.name, r.position.y])
				_assert_true(r.end.y <= 54.0, "Gate1(%s): 頂欄按鈕 %s 下緣不得壓框 (end_y=%.1f)" % [mode_tag, b.name, r.end.y])
				_assert_true(r.size.y <= 30.0, "Gate1(%s): 頂欄按鈕 %s 高度應 <= 30 px (h=%.1f)" % [mode_tag, b.name, r.size.y])
	_assert_true(checked >= 6, "Gate1(%s): 頂欄可見按鈕數應 >= 6 (actual=%d)" % [mode_tag, checked])


func _assert_inset_ge_34(frame: Control, child: Control, label: String) -> void:
	_assert_true(frame != null and child != null, "Gate1(%s): 缺少外框或根容器" % label)
	if frame == null or child == null:
		return
	var fr: Rect2 = frame.get_global_rect()
	var cr: Rect2 = child.get_global_rect()
	_assert_true(cr.position.x - fr.position.x >= 34.0, "Gate1(%s): 左安全邊距應 >= 34 px (actual=%.1f)" % [label, cr.position.x - fr.position.x])
	_assert_true(cr.position.y - fr.position.y >= 34.0, "Gate1(%s): 上安全邊距應 >= 34 px (actual=%.1f)" % [label, cr.position.y - fr.position.y])
	_assert_true(fr.end.x - cr.end.x >= 34.0, "Gate1(%s): 右安全邊距應 >= 34 px (actual=%.1f)" % [label, fr.end.x - cr.end.x])
	_assert_true(fr.end.y - cr.end.y >= 34.0, "Gate1(%s): 下安全邊距應 >= 34 px (actual=%.1f)" % [label, fr.end.y - cr.end.y])


func _contains_banned_emoji_or_tag(s: String) -> String:
	if "[接口]" in s:
		return "[接口]"
	for i in range(s.length()):
		var cp: int = s.unicode_at(i)
		if cp == 0x2605 or cp == 0x2715:
			continue
		if (cp >= 0x1F300 and cp <= 0x1FAFF) or (cp >= 0x2300 and cp <= 0x23FF) or (cp >= 0x2460 and cp <= 0x24FF) or (cp >= 0x2600 and cp <= 0x27BF) or cp == 0x25B6 or cp == 0x25C0:
			return s.substr(i, 1)
	return ""


func _assert_no_emojis_or_dev_tags(root_node: Node, label: String) -> void:
	if root_node == null:
		return
	var stack: Array = [root_node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		var txt: String = ""
		if cur is Label:
			txt = (cur as Label).text
		elif cur is Button:
			txt = (cur as Button).text
		if not txt.is_empty():
			var hit: String = _contains_banned_emoji_or_tag(txt)
			if not hit.is_empty():
				_failures.append("Gate1(%s): 節點 %s 含禁用符號或開發字串 '%s'（text=%s）" % [label, cur.name, hit, txt])
		for ch in cur.get_children():
			stack.append(ch)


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
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "%s 船隊對商會誤差應為 0" % label_prefix)
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "%s 城主雙分部誤差應為 0" % label_prefix)


func _process(_delta: float) -> bool:
	if _finished:
		return true
	if _phase == 0:
		_mem_start = OS.get_static_memory_usage()
		_main_font_src = _phase_a_assets_fonts_and_menu()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_setup_world_map_screen()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 1
		return false
	if _phase == 1:
		_phase_gate1_seamap_initial()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 2
		return false
	if _phase == 2:
		_phase_b1_popup_toast_and_market()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 3
		return false
	if _phase == 3:
		_phase_b2_city_info()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 4
		return false
	if _phase == 4:
		_phase_b3_housing()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 5
		return false
	if _phase == 5:
		_phase_b4_workshop()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 6
		return false
	if _phase == 6:
		_phase_b5_placeholders()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 7
		return false
	if _phase == 7:
		_phase_b6_city_market_and_open_accounting()
		if not _phase1_finished:
			_failures.append("Phase 1（海圖／急單／航行／城內建築分流）未執行至終點")
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 8
		return false
	if _phase == 8:
		_phase_c_accounting_and_open_g7a()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 9
		return false
	if _phase == 9:
		_phase_e0_g7b_warehouse()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 10
		return false
	if _phase == 10:
		_phase_e0b_g7b_warehouse_overview()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 11
		return false
	if _phase == 11:
		_phase_e1_g7a_tab1_and_open_tab2()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 12
		return false
	if _phase == 12:
		_phase_e2_g7a_tab2_and_open_tab3()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 13
		return false
	if _phase == 13:
		_phase_e3_g7a_tab3_and_open_g6b()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 14
		return false
	if _phase == 14:
		_phase_e4_g7b_interactions_and_open_g6b()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 15
		return false
	if _phase == 15:
		_phase_e5_g7c_yamen_check()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 16
		return false
	if _phase == 16:
		_phase_e6_g7c_guild_check()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 17
		return false
	if _phase == 17:
		_phase_d1_g6b_sysmenu_and_open_modals()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 18
		return false
	_phase = 19
	_phase_d2_g6b_saveload_and_cleanup()
	_finished = true
	UiRegistry.clear()
	if _run_all_finished and _failures.is_empty():
		print("[PASS] M6 v7.2 + G6B + G7A + G7B + G7C 全流程＋Gate 1 版面防壓線無頭煙霧測試通過")
		quit(0)
	else:
		if not _run_all_finished:
			printerr("[FAIL] 測試流程未完整結束")
		for f in _failures:
			printerr("[FAIL] %s" % f)
		quit(1)
	return true


func _abort_and_quit() -> void:
	_finished = true
	if _temp_setup_modal != null:
		if _temp_setup_modal.get_parent() != null:
			_temp_setup_modal.get_parent().remove_child(_temp_setup_modal)
		_temp_setup_modal.free()
		_temp_setup_modal = null
	if _map_screen != null:
		if _map_screen.get_parent() != null:
			_map_screen.get_parent().remove_child(_map_screen)
		_map_screen.free()
		_map_screen = null
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	if save_mgr != null and save_mgr.save_dir() == G6B_CI_SAVE_DIR:
		save_mgr.clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	for f in _failures:
		printerr("[FAIL] %s" % f)
	UiRegistry.clear()
	quit(1)


func _phase_a_assets_fonts_and_menu() -> String:
	var fallback_ap := AssetProvider.new()
	var fallback_tb := ThemeBuilder.new(fallback_ap, true)
	_assert_eq_str(fallback_tb.font_source(), "system_fallback", "強制回退時應啟用 system_fallback 字型")
	_assert_true(fallback_tb.theme() != null and fallback_tb.numeric_font() != null, "系統回退 Theme 與等寬數字字型應可用")
	fallback_tb = null
	fallback_ap = null

	var ap: AssetProvider = UiRegistry.get_assets()
	_assert_true(ap.asset_count() >= MIN_REGISTERED_ASSETS_COUNT, "標準資產表註冊數應 >= %d（實測 %d）" % [MIN_REGISTERED_ASSETS_COUNT, ap.asset_count()])
	var silk_entry: Dictionary = ap.asset_entry("Icon_Good_SilkFabric")
	_assert_eq_str(String(silk_entry.get("filename", "")), "Icon_Good_SilkFabric.png", "silk 主檔名應為 Icon_Good_SilkFabric.png")
	_assert_true((silk_entry.get("aliases", []) as Array).has("Icon_Good_Silk.png"), "silk 應含 Icon_Good_Silk.png 別名回退")

	var stats: Dictionary = ap.preload_all_assets()
	_assert_eq_int(int(stats.get("total", 0)), ap.asset_count(), "預載入總資產數應等於註冊數")
	_assert_eq_int(int(stats.get("png_count", 0)), ap.asset_count(), "全部註冊資產應全數載入真 PNG")
	_assert_eq_int(int(stats.get("procedural_count", -1)), 0, "程式合成佔位貼圖數應為 0")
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

	var active_ring: Texture2D = ap.get_texture("Map_Node_Waypoint_Active")
	var ring_img: Image = active_ring.get_image()
	if ring_img != null:
		var center_c: Color = ring_img.get_pixel(ring_img.get_width() / 2, ring_img.get_height() / 2)
		_assert_true(center_c.a == 0.0, "Map_Node_Waypoint_Active 中央必須完全透明挖空 (alpha == 0)")

	var fiber_tex: Texture2D = ap.get_parchment_fiber_texture()
	_assert_true(fiber_tex != null and fiber_tex.get_width() == 128 and fiber_tex.get_height() == 128, "宣紙纖維無縫紋理應為 128×128")
	var brass_tab_tex: Texture2D = ap.get_raised_brass_tab_texture()
	_assert_true(brass_tab_tex != null and brass_tab_tex.get_width() == 96 and brass_tab_tex.get_height() == 34, "隆起青銅金屬頁籤紋理應為 96×34")

	var tb: ThemeBuilder = UiRegistry.get_theme_builder()
	_assert_true(tb.theme() != null and tb.numeric_font() != null, "ThemeBuilder 與等寬數字字型應就緒")
	var font_src: String = tb.font_source()
	var has_mtk: bool = FileAccess.file_exists(ProjectSettings.globalize_path("res://assets/fonts/MingTradeKai-Regular.ttf"))
	if has_mtk:
		_assert_eq_str(font_src, "ming_trade_kai", "存在 MingTradeKai 時 font_source 應為 ming_trade_kai")
		_assert_eq_str(ap.font_source(), font_src, "AssetProvider.font_source 應同步 ThemeBuilder")
		_assert_eq_str(tb.font_display_name(), "寒蟬正楷 × EB Garamond", "字體顯示名應為 寒蟬正楷 × EB Garamond")
	else:
		_assert_true(
			font_src == "cached_noto_serif" or font_src == "system_fallback",
			"font_source 應為合法備援來源（%s）" % font_src
		)

	# G8B UIMotion 連點冪等與 7 大器物積木零洩漏煙霧驗證
	UIMotion.set_instant_mode(true)
	var test_panel := PanelContainer.new()
	var test_bd := ColorRect.new()
	UIMotion.open_modal(test_panel, test_bd, true)
	UIMotion.close_modal(test_panel, test_bd, Callable(), true)
	UIMotion.open_modal(test_panel, test_bd, true)
	_assert_true(test_panel.visible and absf(test_panel.modulate.a - 1.0) < 0.001 and test_panel.scale == Vector2.ONE, "UIMotion 連點 Open→Close→Open 應恢復完整定格態")
	test_panel.free()
	test_bd.free()

	var p_hdr := UIPlaqueHeader.new()
	p_hdr.setup(ap, tb, "煙霧標題", "副標")
	var p_tabs := UITabBar.new()
	p_tabs.setup(ap, tb, [{"id": "a", "label": "甲"}, {"id": "b", "label": "乙"}], 0)
	var p_coin := UICompactCoinButton.new()
	p_coin.setup(ap, tb, "◀ 102.5", false)
	var p_gauge := UIBeadGauge.new()
	p_gauge.setup(ap, tb, 65, 5, 22, "65%")
	var p_div := UIInkDivider.new()
	p_div.setup(ap)
	var p_grid := UIPaperGridFrame.new()
	p_grid.setup(ap, tb, ["貨品", "市價"])
	var p_seal := UISealBadge.new()
	p_seal.setup(ap, tb, "急單")
	for prim in [p_hdr, p_tabs, p_coin, p_gauge, p_div, p_grid, p_seal]:
		prim.free()

	UiRegistry.set_save_dir_override("user://saves_test_m6_empty")
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	var menu_ps: PackedScene = ResourceLoader.load(MAIN_MENU_SCN_PATH) as PackedScene
	_assert_true(menu_ps != null, "應成功載入 main_menu.tscn")
	if menu_ps == null:
		UiRegistry.set_save_dir_override("")
		return font_src
	var menu: Node = menu_ps.instantiate()
	root.add_child(menu)

	var btns: Dictionary = menu.call("get_menu_buttons")
	_assert_eq_int(btns.size(), 6, "主選單應有 6 顆按鈕")
	for e_id in ["new_game", "load_game", "options", "quit"]:
		_assert_true(not (btns[e_id] as Button).disabled, "%s 應可按" % e_id)
	for d_id in ["continue", "mods"]:
		_assert_true((btns[d_id] as Button).disabled, "%s 在無存檔時應呈置灰禁用態" % d_id)

	var start_res: Dictionary = menu.call("start_new_game_session", SEED_ID)
	_assert_true(bool(start_res.get("ok", false)), "主選單啟動新遊戲應成功")

	root.remove_child(menu)
	menu.free()
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	return font_src


func _setup_world_map_screen() -> void:
	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		return
	_map_screen = map_ps.instantiate() as Control
	root.add_child(_map_screen)
	var session: GameSession = _map_screen.call("get_session")
	_assert_true(session != null and session.is_ready(), "WorldMapScreen 應持有就緒之 GameSession")
	if session == null or not session.is_ready():
		return
	session.set_sim_speed(0)


func _phase_gate1_seamap_initial() -> void:
	var top_bar: Control = _map_screen.call("get_top_bar") as Control
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar")
	_assert_zero_label_shadow()
	_assert_topbar_buttons_in_channel(top_bar, "seamap")
	_assert_inset_ge_34(sidebar, sidebar.find_child("SidebarRootVBox", true, false) as Control, "FleetSidebar-List")
	_assert_no_emojis_or_dev_tags(_map_screen, "WorldMapScreen-Initial")
	_map_screen.call("handle_map_left_click", "hongkong", false)
	_map_screen.call("show_toast", "港內整備提示：右鍵停泊港可開啟市集交易")


func _phase_b1_popup_toast_and_market() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var qs: int = session.qty_scale()
	var m_scale: int = session.money_scale()
	var cam: Camera2D = _map_screen.call("get_camera")
	var top_bar: Control = _map_screen.call("get_top_bar") as Control
	var canvas: Node2D = _map_screen.call("get_map_canvas")
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar")
	var mkt_modal: MarketTradeModal = _map_screen.call("get_market_modal")
	var top_ctrls: Dictionary = top_bar.call("get_controls")

	var popup: PanelContainer = _map_screen.call("get_port_info_popup")
	_assert_true(popup != null and popup.visible, "Gate1: PortInfoPopup 應可見")
	if popup != null:
		_assert_true(absf(popup.offset_top - 80.0) < 0.5, "Gate1: PortInfoPopup offset_top 應為 80 px")
		var p_ctrls: Dictionary = popup.call("get_controls")
		var f_box: Control = p_ctrls["fleets_box"] as Control
		var btn_enter: Button = p_ctrls["btn_enter_city"] as Button
		_assert_true(btn_enter.get_global_rect().position.y >= f_box.get_global_rect().end.y - 1.0, "Gate1: 進城鈕應位於駐港船隊列表下方")
		var btn_row: Control = btn_enter.get_parent() as Control
		_assert_true(btn_enter.size.y >= 36.0 and btn_enter.size.x >= 100.0 and btn_row != null and btn_row.size.x >= 260.0, "Gate1: 進城鈕應位於全寬雙鈕行動列內")
		_assert_eq_str(btn_enter.text, "進入城內", "Gate1: 進城鈕文字應為 進入城內")
		(p_ctrls["btn_close"] as Button).pressed.emit()

	var toast_p: PanelContainer = _map_screen.call("get_toast_panel")
	_assert_true(toast_p != null and toast_p.visible, "Gate1: ToastBanner 觸發後應可見")
	if toast_p != null:
		_assert_true(toast_p.get_theme_stylebox("panel") is StyleBoxTexture, "Gate1: ToastBanner 應採用 StyleBoxTexture 烏木器物牌")
		var tr: Rect2 = toast_p.get_global_rect()
		_assert_true(tr.size.y >= 44.0 and tr.position.y >= 74.0, "Gate1: ToastBanner 高度應 >= 44 且不壓頂欄 (y=%.1f, h=%.1f)" % [tr.position.y, tr.size.y])

	# 1. HUD-1 與 HUD-2 驗證
	_assert_eq_str(session.player_home_port_id(), "hongkong", "玩家開局母港應為 hongkong")
	_assert_eq_int(session.player_silver_raw(), 50000 * m_scale, "起始庫銀應為 50,000 兩")
	_assert_true(absf(top_bar.offset_bottom - 64.0) < 0.5, "HUD-1 頂欄高度應為 64 px")
	_assert_true(not (top_ctrls["btn_exit_to_seamap"] as Button).visible, "大海圖模式頂欄應隱藏出海圖按鈕")
	_assert_true("50,000.00" in (top_ctrls["silver_label"] as Label).text, "頂欄庫銀應顯示 50,000.00 兩")
	_assert_true("嘉靖元年" in (top_ctrls["date_label"] as Label).text, "頂欄應顯示嘉靖元年")
	_assert_true(cam.position.distance_to(session.node_pixel_pos("hongkong")) < 300.0, "開局鏡頭應對焦香港")
	_assert_true(absf(sidebar.offset_left - (-360.0)) < 0.5, "HUD-2 右欄應為 360 px 靠右")

	sidebar.select_fleet("player_fleet_1", true)
	sidebar.set_finance_subtab(FleetSidebar.FIN_TOTAL)
	var sb_ctrls: Dictionary = sidebar.get_controls()
	var fin_rows_box: Control = sb_ctrls["fin_rows_box"] as Control
	var row_net: Control = fin_rows_box.find_child("RowNetProfit", true, false) as Control
	var row_wage: Control = fin_rows_box.find_child("RowCrewDailyWage", true, false) as Control
	_assert_true(row_net != null and row_wage != null and row_net.get_index() < row_wage.get_index(), "水手日薪應排在船隊累計淨利下方")

	# 2. 香港下單鳥船並推進 tick 刷出真實 SHIPBUILDING 急單，實測雙通道與 0 raw 優先撮合
	var pf1: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	var hk_wh = world.get_player_warehouse("hongkong", session.player_id())
	_assert_true(hk_wh != null, "開局應建好香港玩家商棧")

	# Day 0 先開市場驗證 18 貨、Day 0 單點走勢圖與 2A 商棧直購直售，並先備妥造船物資上船（跨日後解除同日防刷價護欄）
	var rc_hk: Dictionary = _map_screen.call("handle_map_right_click", "hongkong")
	_assert_true(bool(rc_hk.get("ok", false)) and String(_map_screen.call("active_modal_id")) == "market_trade", "右鍵停泊港香港應開市場")
	var m_ctrls: Dictionary = mkt_modal.get_controls()
	_assert_eq_int(mkt_modal.listed_good_ids().size(), EXPECTED_ACTIVE_GOODS, "市場僅能顯示 18 項啟用貨物")
	_assert_true((m_ctrls["trend_chart"] as PriceTrendChart).point_count() == 1, "Day 0 走勢圖應有 1 點無除零")

	# 2a. 切到 market_wh：驗證 2A 直購直售寫入 non_fleet 帳本
	mkt_modal.set_channel(GameSession.CHANNEL_MARKET_WH)
	mkt_modal.set_batch_size(1)
	var wh_gid: String = "rice"
	for gid_s in mkt_modal.listed_good_ids():
		if session.compute_max_warehouse_buy_units("hongkong", String(gid_s)) >= 1:
			wh_gid = String(gid_s)
			break
	var q_mwb: Dictionary = session.preview_buy("hongkong", wh_gid, 1)
	var cash_mwb0: int = session.player_silver_raw()
	_assert_true(bool(mkt_modal.execute_row_action(wh_gid, true).get("ok", false)), "香港 market_wh 直購應成功")
	_assert_eq_int(cash_mwb0 - session.player_silver_raw(), int(q_mwb["total_cost_raw"]), "2A 商棧直購扣銀應 0 raw 吻合")
	var q_mws: Dictionary = session.preview_warehouse_sell("hongkong", wh_gid, 1)
	var cash_mws0: int = session.player_silver_raw()
	_assert_true(bool(mkt_modal.execute_row_action(wh_gid, false).get("ok", false)), "香港 market_wh 直售應成功")
	_assert_eq_int(session.player_silver_raw() - cash_mws0, int(q_mws["net_cash_raw"]), "2A 商棧直售實收應 0 raw 吻合")
	var nf_bucket = world.accounting_engine().owner_non_fleet_bucket_of(session.player_account_ref())
	_assert_true(nf_bucket != null and nf_bucket.sales_revenue_raw > 0, "2A 商棧直售後應寫入 non_fleet 帳本")

	var ship_q: Dictionary = world.quote_shipbuilding_order("hongkong", "niaochuan")
	_assert_true(bool(ship_q.get("ok", false)), "詢價香港鳥船建材清單應成功")
	var bought_urg_goods: Dictionary = {}
	for mat_item_v in ((ship_q.get("quote", {}) as Dictionary).get("physical_materials", []) as Array):
		var mat_item: Array = mat_item_v
		var mgid: String = String(mat_item[0])
		if bought_urg_goods.has(mgid):
			continue
		if world.get_city("hongkong").market().max_buyable_quantity(mgid) >= qs:
			if bool(world.player_buy_for_fleet("player_fleet_1", mgid, qs).get("ok", false)):
				bought_urg_goods[mgid] = true
	_assert_true(not bought_urg_goods.is_empty(), "Day 0 應至少購得 1 項鳥船急單物資上船")

	var timber_reserve_draw_units: int = 0
	var hk_timber_avail_raw: int = world.get_city("hongkong").market().max_buyable_quantity("timber")
	if bought_urg_goods.has("timber") and hk_timber_avail_raw > 92 * qs:
		timber_reserve_draw_units = int((hk_timber_avail_raw - 92 * qs) / qs)
		if timber_reserve_draw_units > 0:
			var draw_res: Dictionary = session.execute_warehouse_buy("hongkong", "timber", timber_reserve_draw_units)
			_assert_true(bool(draw_res.get("ok", false)), "G19 5x 下暫借香港超額木材入商棧以觸發真實造船急單應成功")

	_map_screen.call("close_active_modal")
	var sd_urg_wait: Dictionary = session.step_day()
	_assert_true(bool(sd_urg_wait.get("ok", false)), "跨日至 Day 1 重置當日買價護欄應成功")

	# Day 1 下單鳥船並推進 1 tick 刷出真實 SHIPBUILDING 急單
	var ord_res: Dictionary = world.player_order_ship(session.player_account_ref(), "hongkong", "niaochuan", null)
	_assert_true(bool(ord_res.get("ok", false)), "香港下單建造鳥船應成功")
	var build_oid: String = String((ord_res.get("order", {}) as Dictionary).get("order_id", ""))
	_assert_true(bool(session.step_tick().get("advanced", false)), "推進 1 tick 啟動造船籌料應成功")
	_map_screen.call("refresh_ui")

	_assert_true(session.port_has_active_buy_orders("hongkong"), "啟動鳥船籌料後香港應出現真實造船急單")
	var rc_hk_d1: Dictionary = _map_screen.call("handle_map_right_click", "hongkong")
	_assert_true(bool(rc_hk_d1.get("ok", false)) and String(_map_screen.call("active_modal_id")) == "market_trade", "Day 1 右鍵停泊港香港應開市場")
	m_ctrls = mkt_modal.get_controls()
	mkt_modal.set_channel(GameSession.CHANNEL_MARKET_WH)
	_assert_true((m_ctrls["warehouse_urgent_hint"] as Label).visible, "香港有急單且於 market_wh 時應顯示商棧急單提示")

	# 2b. 切回 market_ship 驗證急單貨物優先高價撮合並扣減急單餘量
	var urg_gid: String = ""
	var urg_rem_before: int = 0
	var hk_urgent_d1: Array = session.port_active_buy_orders_summary("hongkong")
	for u_v1 in hk_urgent_d1:
		var ug1: String = String((u_v1 as Dictionary)["good_id"])
		if pf1.cargo_hold.quantity_of(ug1) < qs:
			continue
		var pv_u1: Dictionary = session.preview_unified_sell("hongkong", pf1, ug1, qs)
		if int(pv_u1.get("urgent_qty_raw", 0)) == qs:
			urg_gid = ug1
			break
	if urg_gid.is_empty() and not hk_urgent_d1.is_empty():
		urg_gid = String((hk_urgent_d1[0] as Dictionary)["good_id"])
	for u_vb in hk_urgent_d1:
		var ub: Dictionary = u_vb
		if String(ub["good_id"]) == urg_gid:
			urg_rem_before += int(ub["remaining_qty_raw"])
	_assert_true(not urg_gid.is_empty() and urg_rem_before >= qs, "Day 1 香港應存在可由船艙優先撮合之造船急單")

	if not urg_gid.is_empty():
		mkt_modal.set_channel(GameSession.CHANNEL_MARKET_SHIP)
		mkt_modal.set_batch_size(1)
		var u_q: Dictionary = session.compute_effective_channel_quotes("hongkong", pf1, GameSession.CHANNEL_MARKET_SHIP, urg_gid, 1)
		var u_spv: Dictionary = session.preview_unified_sell("hongkong", pf1, urg_gid, qs)
		_assert_true(bool(u_spv.get("ok", false)), "急單賣出試算應成功")
		_assert_eq_int(int(u_q["right_total_raw"]), int(u_spv.get("net_cash_raw", -1)), "急單貨物賣出報價應與 preview_unified_sell 0 raw 吻合")
		_assert_eq_int(int(u_spv.get("urgent_qty_raw", 0)), qs, "該筆賣出應全額吃進香港急單")
		var cash_u0: int = session.player_silver_raw()
		var u_sell_res: Dictionary = mkt_modal.execute_row_action(urg_gid, false)
		_assert_true(bool(u_sell_res.get("ok", false)), "急單優先賣出應成功")
		_assert_eq_int(session.player_silver_raw() - cash_u0, int(u_spv.get("net_cash_raw", -1)), "急單賣出實收應 0 raw 吻合")
		var urg_rem_after: int = 0
		for u_v2 in session.port_active_buy_orders_summary("hongkong"):
			if String((u_v2 as Dictionary)["good_id"]) == urg_gid:
				urg_rem_after += int((u_v2 as Dictionary)["remaining_qty_raw"])
		_assert_eq_int(urg_rem_after, urg_rem_before - qs, "急單成交後該筆急單剩餘需求量應精確扣減 1 件")
	if timber_reserve_draw_units > 0:
		var ret_res: Dictionary = session.execute_warehouse_sell("hongkong", "timber", timber_reserve_draw_units)
		_assert_true(bool(ret_res.get("ok", false)), "急單驗證後歸還暫借木材至香港市場應成功")

	# 2c. wh_ship 免稅裝卸＋推進至造船完工領船＋拆出 player_fleet_2 測即時切換船隊
	mkt_modal.set_channel(GameSession.CHANNEL_MARKET_SHIP)
	mkt_modal.set_batch_size(10)
	var mv_gid: String = "rice" if world.get_city("hongkong").market().max_buyable_quantity("rice") >= 10 * qs else wh_gid
	_assert_true(bool(mkt_modal.execute_row_action(mv_gid, true).get("ok", false)), "market_ship 買入 10 件應成功")
	mkt_modal.set_channel(GameSession.CHANNEL_WH_SHIP)
	var cash_tr0: int = session.player_silver_raw()
	_assert_true(bool(mkt_modal.execute_row_action(mv_gid, false).get("ok", false)), "wh_ship 免稅卸入商棧應成功")
	_assert_eq_int(session.player_silver_raw(), cash_tr0, "wh_ship 卸貨不得變動庫銀")
	mkt_modal.set_batch_size(1)
	_assert_true(bool(mkt_modal.execute_row_action(mv_gid, true).get("ok", false)), "wh_ship 免稅裝載上船應成功")
	_assert_eq_int(session.player_silver_raw(), cash_tr0, "wh_ship 裝船不得變動庫銀")
	_map_screen.call("close_active_modal")

	var build_ready: bool = false
	for _d in range(MAX_BUILD_WAIT_DAYS):
		var sd: Dictionary = session.step_day()
		_assert_true(bool(sd.get("ok", false)), "等候造船日結應成功")
		for o_v in world.list_shipbuilding_orders(null, session.player_account_ref(), null):
			var od: Dictionary = o_v
			if String(od.get("order_id", "")) == build_oid and String(od.get("status", "")) == Shipbuilding.STATUS_READY_FOR_PICKUP:
				build_ready = true
				break
		if build_ready:
			break
	_assert_true(build_ready, "香港鳥船應於 60 日內完工待領")
	var claim_res: Dictionary = world.player_claim_shipbuilding_order(session.player_account_ref(), build_oid, "player_fleet_1")
	_assert_true(bool(claim_res.get("ok", false)), "領船併入 player_fleet_1 應成功")
	var split_res: Dictionary = world.player_split_fleet("player_fleet_1", "player_fleet_2", [String((pf1.ships[1] as Dictionary)["ship_id"])], {})
	_assert_true(bool(split_res.get("ok", false)), "分拆出 player_fleet_2 應成功")
	_map_screen.call("refresh_ui")

	_map_screen.call("open_market_trade_modal", "hongkong", "player_fleet_1", GameSession.CHANNEL_MARKET_SHIP)
	sidebar.select_fleet("player_fleet_2", true)
	_assert_true(mkt_modal.visible and mkt_modal.current_fleet_id() == "player_fleet_2", "開啟市場時右側切換船隊必須不關窗即時切換")
	_map_screen.call("close_active_modal")

	# 3. 危船紅燈木牌攔截 ➔ 右欄常規修船自動關牌 ➔ 出航廣州 ➔ 抵港檢核無商棧港置灰
	sidebar.select_fleet("player_fleet_1", true)
	var max_h: int = int((pf1.ships[0] as Dictionary)["max_hull_raw"])
	pf1.update_ships_hull({String((pf1.ships[0] as Dictionary)["ship_id"]): int(max_h * 15 / 100)})
	sidebar.refresh()
	var red_rc: Dictionary = _map_screen.call("handle_map_right_click", "yazhou")
	_assert_eq_str(String(red_rc.get("action", "")), "blocked_red_hull", "耐久<=20% 右鍵外港應彈出危船禁航木牌")
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "danger_warning", "左中舞台應開啟 danger_warning")

	var rep_res: Dictionary = sidebar.execute_repair_action()
	_assert_true(bool(rep_res.get("ok", false)), "右欄常規修船應成功")
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "", "修離紅線後危船木牌應自動關閉")

	var earliest: int = pf1.earliest_departure_tick(session.port_min_stay_ticks())
	var cw: int = 0
	while world.current_tick() < earliest and cw < MAX_COOL_WAIT_TICKS:
		_assert_true(bool(session.step_tick().get("advanced", false)), "推進修船冷卻應成功")
		cw += 1
	var dep_ask: Dictionary = _map_screen.call("handle_map_right_click", "yazhou")
	var dep_act: String = String(dep_ask.get("action", ""))
	if dep_act == "confirm_departure":
		var dep_rc: Dictionary = _map_screen.call("confirm_pending_departure")
		_assert_eq_str(String(dep_rc.get("action", "")), "departed", "確認出航後應立即啟航")
	else:
		_assert_eq_str(dep_act, "departed", "滿冷卻右鍵崖州（無警示）應直接拔錨啟航")
	_assert_true((canvas.call("highlighted_route") as PackedStringArray).size() >= 2, "海圖應高亮崖州航線")

	var arrived: bool = false
	for _t in range(MAX_VOYAGE_WAIT_TICKS):
		_assert_true(bool(session.step_tick().get("advanced", false)), "航行推進 tick 應成功")
		if pf1.status == Fleet.STATUS_DOCKED and String(pf1.current_port_id) == "yazhou":
			arrived = true
			break
	_assert_true(arrived, "player_fleet_1 應抵達廣州")
	_map_screen.call("refresh_ui")

	var gz_mkt_rc: Dictionary = _map_screen.call("handle_map_right_click", "yazhou")
	_assert_eq_str(String(gz_mkt_rc.get("action", "")), "open_market", "抵港後右鍵廣州應開啟市場")
	_assert_true((m_ctrls["btn_channel_market_wh"] as Button).disabled, "無商棧港口廣州必須將 market_wh 置灰")
	_assert_true((m_ctrls["btn_channel_wh_ship"] as Button).disabled, "無商棧港口廣州必須將 wh_ship 置灰")
	var arr_day_pts: Array = session.get_price_history("yazhou", "rice")
	var pre_arrival_pts: int = 0
	for pt_v in arr_day_pts:
		if int((pt_v as Dictionary).get("day", -1)) < world.current_day():
			pre_arrival_pts += 1
	_assert_eq_int(pre_arrival_pts, 0, "[A5] 未駐留期間不得偷錄崖州歷史走勢（arrival_day=%d, pts=%d）" % [world.current_day(), arr_day_pts.size()])
	_assert_true((m_ctrls["trend_chart"] as PriceTrendChart).point_count() <= 1, "[A5] 首抵當下崖州走勢圖至多含當日結算 1 點（實際=%d）" % (m_ctrls["trend_chart"] as PriceTrendChart).point_count())
	_assert_true(session.get_price_history("hongkong", "rice").size() >= 2, "[A5] 已設商棧之母港香港跨日後應累積多點歷史走勢")
	var snap: Dictionary = mkt_modal.last_intel_snapshot()
	_assert_eq_str(String(snap.get("broker_source_tag", "")), "owner_external_rank_no_self", "牙行情報應標記 owner_external_rank_no_self")
	_assert_eq_str(String(snap.get("owner_source_tag", "")), "owner_ledger_snapshot", "私簿情報應標記 owner_ledger_snapshot")


func _phase_b2_city_info() -> void:
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar")
	var mkt_modal: MarketTradeModal = _map_screen.call("get_market_modal")
	var top_bar: Control = _map_screen.call("get_top_bar") as Control
	var top_ctrls: Dictionary = top_bar.call("get_controls")
	var city_view: CityInteriorView = _map_screen.call("get_city_interior")
	var ci_modal: CityInfoModal = _map_screen.call("get_city_info_modal")

	_assert_inset_ge_34(mkt_modal.get_controls()["frame_panel"] as Control, mkt_modal.find_child("MarketRootVBox", true, false) as Control, "MarketTradeModal")
	_assert_inset_ge_34(sidebar, sidebar.find_child("SidebarRootVBox", true, false) as Control, "FleetSidebar-Status")
	_map_screen.call("close_active_modal")

	# 4. 雙擊廣州進城：驗證 2:1 等角城內景、碼頭旗艦、三大明代畫牌（含 0 棟與有物業雙態）、5 未開放印匾與共用市集
	var dbl_gz: Dictionary = _map_screen.call("handle_map_left_click", "yazhou", true)
	_assert_eq_str(String(dbl_gz.get("action", "")), "enter_city", "左鍵雙擊廣州應進入城內景")
	_assert_eq_str(String(_map_screen.call("view_mode")), "city", "應切換為 city 模式")
	_assert_true((top_ctrls["btn_exit_to_seamap"] as Button).visible, "城內景頂欄應顯示出海圖鈕")
	var quay_btns: Dictionary = city_view.get_docked_fleet_buttons()
	_assert_true(quay_btns.has("player_fleet_1"), "廣州城內碼頭應顯示停泊之 player_fleet_1")

	# 4a. 非玩家民居與工坊分流 ➔ ⑩ 城市信息彈窗（4 階層＋6 類建築）
	city_view.activate_building("bldg_city_housing")
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "city_info", "點擊城內民居應開 city_info")
	_assert_true(ci_modal.visible, "CityInfoModal 應可見")
	var ci_data: Dictionary = ci_modal.last_data()
	var sum_4cls: int = 0
	for cr_v in ci_data.get("class_rows", []):
		sum_4cls += int((cr_v as Dictionary).get("count", 0))
	_assert_eq_int((ci_data.get("class_rows", []) as Array).size(), 4, "城市信息人口結構必須嚴格為 4 階層")
	_assert_eq_int(sum_4cls, int(ci_data.get("total_population", -1)), "4 階層人口加總必須等於城池總人口")
	var bc: Dictionary = ci_data.get("building_counts", {})
	_assert_true(int(bc.get("housing", 0)) > 0 and int(bc.get("workshop", 0)) > 0, "全城建築分佈應含真實民居與工坊數")
	city_view.activate_building("bldg_city_workshop")
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "city_info", "點擊城主工坊應同樣導向 city_info")


func _phase_b3_housing() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var m_scale: int = session.money_scale()
	var top_bar: Control = _map_screen.call("get_top_bar") as Control
	var city_view: CityInteriorView = _map_screen.call("get_city_interior")
	var ci_modal: CityInfoModal = _map_screen.call("get_city_info_modal")
	var ph_modal: PlayerHousingModal = _map_screen.call("get_player_housing_modal")

	_assert_topbar_buttons_in_channel(top_bar, "city")
	_assert_inset_ge_34(ci_modal.get_frame_panel(), ci_modal.find_child("CityInfoRootVBox", true, false) as Control, "CityInfoModal")

	# 4b. 本號民居 ➔ ⑧ 玩家住宅物業（0 棟空置＋有物業 4 階租金與方案 A 地租）
	city_view.activate_building("bldg_player_housing")
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "city_housing", "點擊本號民居應開 city_housing")
	_assert_true(ph_modal.visible and ph_modal.is_empty_state(), "開局無玩家住宅時應顯示空置印匾與三圈配額")

	var hb1_r: Dictionary = SingleCitySimulation.make_housing_building_spec({
		"building_id": "ui_test_h_1",
		"owner_account": session.player_account_ref(),
		"beds": 40,
		"location_score": 100,
		"zone_ring": "inner_core",
	}, world.ledger())
	var hb2_r: Dictionary = SingleCitySimulation.make_housing_building_spec({
		"building_id": "ui_test_h_2",
		"owner_account": session.player_account_ref(),
		"beds": 40,
		"location_score": 60,
		"zone_ring": "city_outer",
	}, world.ledger())
	_assert_true(bool(hb1_r.get("ok", false)) and bool(hb2_r.get("ok", false)), "測試住宅規格建構應成功")
	ph_modal.open_modal("yazhou", [hb1_r["building"], hb2_r["building"]])
	_assert_true(not ph_modal.is_empty_state(), "餵入玩家住宅測試物業後應切換為有物業態")
	var ph_d: Dictionary = ph_modal.last_data()
	_assert_eq_int(int(ph_d.get("owned_count", 0)), 2, "有物業態應顯示 2 棟自有民居")
	_assert_eq_int(int(ph_d.get("total_land_rent_raw", 0)), int((500 * m_scale) / 100), "內城(3.20)+外城(1.80) 方案 A 地租應為 5.00 兩")
	_assert_eq_int(int(ph_d.get("total_net_noi_raw", -999999)), int(ph_d["total_gross_rent_raw"]) - int(ph_d["total_land_rent_raw"]), "住宅 NOI 應等於毛租金減地租")
	ph_modal.select_building(1)

func _phase_b4_workshop() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var qs: int = session.qty_scale()
	var m_scale: int = session.money_scale()
	var city_view: CityInteriorView = _map_screen.call("get_city_interior")
	var ph_modal: PlayerHousingModal = _map_screen.call("get_player_housing_modal")
	var pw_modal: PlayerWorkshopModal = _map_screen.call("get_player_workshop_modal")

	_assert_inset_ge_34(ph_modal.get_frame_panel(), ph_modal.find_child("PlayerHousingRootVBox", true, false) as Control, "PlayerHousingModal")

	# 4c. 本號工坊 ➔ ⑨ 玩家工坊實業（0 間空置＋T1 滿編 / T2 缺工鎖價耗料 / T3 封存停工防除零）
	city_view.activate_building("bldg_player_workshop")
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "city_workshop", "點擊本號工坊應開 city_workshop")
	_assert_true(pw_modal.visible and pw_modal.is_empty_state(), "開局無玩家工坊時應顯示空置印匾")

	var ws1_r: Dictionary = SingleCitySimulation.make_workshop_state({
		"workshop_id": "ui_test_ws_1",
		"owner_account": session.player_account_ref(),
		"warehouse_id": ["city", "yazhou", "city"],
		"worker_class": "poor",
		"active_workers": 30,
		"max_workers": 30,
		"is_mothballed": false,
		"output_good_id": "rice",
		"full_output_qty_raw": 12 * qs,
		"full_input_demands": [],
		"tier": 1,
	}, world.ledger())
	var ws2_r: Dictionary = SingleCitySimulation.make_workshop_state({
		"workshop_id": "ui_test_ws_2",
		"owner_account": session.player_account_ref(),
		"warehouse_id": ["city", "yazhou", "city"],
		"worker_class": "middle",
		"active_workers": 20,
		"max_workers": 30,
		"is_mothballed": false,
		"output_good_id": "silk",
		"full_output_qty_raw": 6 * qs,
		"full_input_demands": [["raw_silk", 6 * qs]],
		"tier": 2,
	}, world.ledger())
	var ws3_r: Dictionary = SingleCitySimulation.make_workshop_state({
		"workshop_id": "ui_test_ws_3",
		"owner_account": session.player_account_ref(),
		"warehouse_id": ["city", "yazhou", "city"],
		"worker_class": "elite",
		"active_workers": 0,
		"max_workers": 30,
		"is_mothballed": true,
		"output_good_id": "porcelain",
		"full_output_qty_raw": 4 * qs,
		"full_input_demands": [["tools", 4 * qs], ["timber", 8 * qs]],
		"tier": 3,
	}, world.ledger())
	_assert_true(bool(ws1_r.get("ok", false)) and bool(ws2_r.get("ok", false)) and bool(ws3_r.get("ok", false)), "測試工坊規格建構應成功")
	pw_modal.open_modal("yazhou", [ws1_r["workshop"], ws2_r["workshop"], ws3_r["workshop"]])
	_assert_true(not pw_modal.is_empty_state(), "餵入測試工坊後應切換為有實業態")
	var pw_d: Dictionary = pw_modal.last_data()
	var ws_rows: Array = pw_d.get("workshops", [])
	_assert_eq_int(ws_rows.size(), 3, "應正確渲染 3 座工坊卡片")
	if ws_rows.size() == 3:
		_assert_eq_str(String((ws_rows[0] as Dictionary)["status_text"]), "已聘滿", "T1 滿編工坊應顯示已聘滿")
		_assert_true(int((ws_rows[1] as Dictionary)["mat_cost_raw"]) > 0, "T2 加工工坊應顯示正數鎖價原料成本")
		_assert_eq_str(String((ws_rows[2] as Dictionary)["status_text"]), "封存停工", "T3 封存工坊應顯示封存停工")
		_assert_eq_int(int((ws_rows[2] as Dictionary)["land_rent_raw"]), 36 * m_scale, "T3 封存停工仍須照繳 36.00 兩方案 A 地租")
		_assert_eq_str(String((ws_rows[2] as Dictionary)["unit_cost_text"]), "停產無產出", "0 產出時單件成本必須防除零顯示停產無產出")


func _phase_b5_placeholders() -> void:
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar")
	var city_view: CityInteriorView = _map_screen.call("get_city_interior")
	var pw_modal: PlayerWorkshopModal = _map_screen.call("get_player_workshop_modal")
	var unopen_modal: PlaceholderModal = _map_screen.call("get_placeholder_modal") as PlaceholderModal

	_assert_inset_ge_34(pw_modal.get_frame_panel(), pw_modal.find_child("PlayerWorkshopRootVBox", true, false) as Control, "PlayerWorkshopModal")

	# 4d. 全數建築已解鎖（M7-1 造船塢、M7-2 商棧與自動航線、M7-3 市舶司與牙行商會；未開放印匾歸零）
	city_view.activate_building("bldg_shipyard")
	var sy_modal: Control = _map_screen.call("get_shipyard_modal") as Control
	_assert_true(sy_modal != null and sy_modal.visible and not unopen_modal.visible, "點擊 bldg_shipyard 應開啟 ShipyardModal 而非未開放印匾")
	city_view.activate_building("bldg_warehouse")
	var wh_modal_b5: Control = _map_screen.call("get_warehouse_modal") as Control
	_assert_true(wh_modal_b5 != null and wh_modal_b5.visible and not unopen_modal.visible, "點擊 bldg_warehouse 應開啟 WarehouseModal 而非未開放印匾")
	city_view.activate_building("bldg_yamen")
	var ym_modal_b5: Control = _map_screen.call("get_yamen_modal") as Control
	_assert_true(ym_modal_b5 != null and ym_modal_b5.visible and not unopen_modal.visible, "點擊 bldg_yamen 應開啟 YamenTreasuryModal 而非未開放印匾")
	city_view.activate_building("bldg_broker")
	var bg_modal_b5: Control = _map_screen.call("get_broker_guild_modal") as Control
	_assert_true(bg_modal_b5 != null and bg_modal_b5.visible and not unopen_modal.visible, "點擊 bldg_broker 應開啟 BrokerGuildModal 而非未開放印匾")


func _phase_b6_city_market_and_open_accounting() -> void:
	var top_bar: Control = _map_screen.call("get_top_bar") as Control
	var top_ctrls: Dictionary = top_bar.call("get_controls")
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar")
	var mkt_modal: MarketTradeModal = _map_screen.call("get_market_modal")
	var ar_modal: AutoRouteModal = _map_screen.call("get_auto_route_modal") as AutoRouteModal
	var bg_modal: BrokerGuildModal = _map_screen.call("get_broker_guild_modal") as BrokerGuildModal
	var city_view: CityInteriorView = _map_screen.call("get_city_interior")
	var unopen_modal: PlaceholderModal = _map_screen.call("get_placeholder_modal") as PlaceholderModal

	if bg_modal != null and bg_modal.visible:
		_assert_inset_ge_34(bg_modal.get_frame_panel(), bg_modal.get_root_vbox(), "BrokerGuildModal_B6")

	sidebar.open_modal_requested.emit("dispatch_autoroute")
	_assert_true(ar_modal != null and ar_modal.visible and not unopen_modal.visible, "右欄自動航線入口應互斥開啟 AutoRouteModal 而非未開放印匾")

	city_view.activate_building("bldg_market")
	_assert_true(not unopen_modal.visible and not ar_modal.visible and mkt_modal.visible, "點擊城內港口大市集應互斥開啟共用 MarketTradeModal")
	_map_screen.call("close_active_modal")

	# 返回大海圖並開啟 ④ AccountingModal，留待下一幀驗證幾何與三大財報
	_map_screen.call("return_to_seamap")
	_assert_eq_str(String(_map_screen.call("view_mode")), "seamap", "點擊出海圖應返回海圖模式")
	_assert_true(not (top_ctrls["btn_exit_to_seamap"] as Button).visible, "返回海圖後應隱藏出海圖按鈕")
	_map_screen.call("open_accounting_modal")
	_phase1_finished = true


func _phase_c_accounting_and_open_g7a() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var acct_modal: AccountingModal = _map_screen.call("get_accounting_modal")
	var ci_modal: CityInfoModal = _map_screen.call("get_city_info_modal")
	var ph_modal: PlayerHousingModal = _map_screen.call("get_player_housing_modal")
	var pw_modal: PlayerWorkshopModal = _map_screen.call("get_player_workshop_modal")
	var wh_modal: WarehouseModal = _map_screen.call("get_warehouse_modal")
	var ar_modal: AutoRouteModal = _map_screen.call("get_auto_route_modal") as AutoRouteModal
	var unopen_modal: PlaceholderModal = _map_screen.call("get_placeholder_modal") as PlaceholderModal

	_assert_modal_rect_inside_safe_edge(acct_modal.get_frame_panel(), "AccountingModal", 40.0, 80.0, 1480.0, 960.0)
	_assert_inset_ge_34(acct_modal.get_frame_panel(), acct_modal.find_child("AccountingRootVBox", true, false) as Control, "AccountingModal")
	_assert_modal_rect_inside_safe_edge(ci_modal.get_frame_panel(), "CityInfoModal", 300.0, 116.0, 940.0, 816.0)
	_assert_modal_rect_inside_safe_edge(ph_modal.get_frame_panel(), "PlayerHousingModal", 40.0, 80.0, 1480.0, 960.0)
	_assert_modal_rect_inside_safe_edge(pw_modal.get_frame_panel(), "PlayerWorkshopModal", 40.0, 80.0, 1480.0, 960.0)
	_assert_modal_rect_inside_safe_edge(ar_modal.get_frame_panel(), "AutoRouteModal", 40.0, 80.0, 1480.0, 960.0)
	_assert_modal_rect_inside_safe_edge(unopen_modal.get_frame_panel(), "PlaceholderModal", 340.0, 220.0, 860.0, 560.0)

	acct_modal.set_active_tab(AccountingModal.TAB_PLAYER)
	var rpt: Dictionary = acct_modal.last_report_data()
	var pl: Dictionary = rpt.get("player_ledger", {})
	_assert_eq_int(int(pl.get("total_vs_owner_diff_raw", -1)), 0, "本號明細與總帳差額應為 0")
	_assert_eq_int(int(pl.get("cash_recon_diff_raw", -1)), 0, "本號現金調節差額應為 0")
	var found_nf: bool = false
	for pr_v in pl.get("rows", []):
		var pr: Dictionary = pr_v
		if String(pr.get("row_kind", "")) == "non_fleet" and bool(pr.get("has_activity", false)):
			found_nf = true
			break
	_assert_true(found_nf, "本號明細應呈現 2A 商棧直貿 non_fleet 活動")

	_assert_eq_int(int(acct_modal.rendered_row_counts().get("tab_count", 0)), 4, "帳房總冊應含 4 個主分頁（本號財務、商情私簿、天下商號榜、海疆港誌）")
	var dev_panel_ci: Control = _map_screen.call("get_dev_console_panel") as Control
	if dev_panel_ci != null:
		dev_panel_ci.call("set_active_tab", 1)
		_assert_eq_int(int(dev_panel_ci.call("get_telemetry_counts").get("city_rows", 0)), EXPECTED_CITIES_COUNT, "DevConsole 十六港四帳明細應正好呈現 16 城")
		dev_panel_ci.call("set_active_tab", 2)
		_assert_eq_int(int(dev_panel_ci.call("get_telemetry_counts").get("macro_track_rows", 0)), EXPECTED_TRACKS_COUNT, "DevConsole 三大賽道對標應呈現 9 列")
		_assert_eq_int(int(dev_panel_ci.call("get_telemetry_counts").get("trader_rows", 0)), 21 + session.rival_count(), "DevConsole 商號遙測排行應呈現 21 官督＋%d 宿敵" % session.rival_count())
		dev_panel_ci.call("set_active_tab", 0)
	_assert_no_emojis_or_dev_tags(_map_screen, "WorldMapScreen-AllModalsPopulated")
	_map_screen.call("close_active_modal")

	var final_day: Dictionary = session.step_day()
	_assert_true(bool(final_day.get("ok", false)), "終局推進日結應成功")
	_assert_five_redlines(world, "Runner 終局", final_day)
	_assert_eq_str(Int128Math.last_error, "", "Int128Math 全程應無錯誤")

	var allowed_ids: Array = []
	for st_v in session.get_allowed_starting_ship_types():
		allowed_ids.append(String((st_v as Dictionary).get("ship_type_id", "")))
	allowed_ids.sort()
	_assert_eq_str(",".join(PackedStringArray(allowed_ids)), "fuchuan,niaochuan,shachuan", "開局可選純商船白名單應精確為三款")

	# M7-1 (G7A-CI)：驗證 PortInfoPopup 與 FleetSidebar 兩處快捷入口（城內造船塢已於 _phase_b5 驗證）
	_ci_g7a_docked_fid = ""
	_ci_g7a_docked_port = ""
	for fl_v in session.all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			_ci_g7a_docked_fid = fl.fleet_id
			_ci_g7a_docked_port = String(fl.current_port_id)
			break
	_assert_true(not _ci_g7a_docked_fid.is_empty(), "G7A-CI: 終局應至少有一支停泊中我方船隊")

	var sy_modal: ShipyardModal = _map_screen.call("get_shipyard_modal") as ShipyardModal
	var popup: PortInfoPopup = _map_screen.call("get_port_info_popup") as PortInfoPopup
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar") as FleetSidebar
	_assert_true(sy_modal != null, "G7A-CI: WorldMapScreen 應已掛載 ShipyardModal")

	_map_screen.call("open_port_info_popup", "hongkong")
	_assert_true(popup.get_controls().get("btn_open_warehouse") == null, "G7B-CI: PortInfoPopup 已移除冗餘 BtnOpenWarehouse")
	_assert_true(popup.get_controls().get("btn_open_shipyard") == null, "G7A-CI: PortInfoPopup 已移除冗餘 BtnOpenShipyard")
	_map_screen.call("close_port_info_popup")
	_map_screen.call("enter_city_view", "hongkong")
	var city_view: Node = _map_screen.find_child("CityInteriorView", true, false)
	if city_view != null:
		city_view.call("activate_building", "bldg_warehouse")
		_assert_true(wh_modal != null and wh_modal.visible, "G7B-CI: 城內進入商棧應開啟 WarehouseModal")
		_map_screen.call("close_active_modal")
		city_view.call("activate_building", "bldg_shipyard")
		_assert_true(sy_modal != null and sy_modal.visible, "G7A-CI: 城內進入造船塢應開啟 ShipyardModal")
		_map_screen.call("close_active_modal")
	_map_screen.call("return_to_seamap")

	if not _ci_g7a_docked_fid.is_empty():
		sidebar.select_fleet(_ci_g7a_docked_fid, true)
		var sb_sy_btn: Button = sidebar.get_controls().get("btn_open_shipyard") as Button
		_assert_true(sb_sy_btn != null and sb_sy_btn.visible and not sb_sy_btn.disabled, "G7A-CI: 停泊中右側船隊欄應顯示 BtnSidebarShipyard")
		if sb_sy_btn != null:
			sb_sy_btn.pressed.emit()
			_assert_true(sy_modal != null and sy_modal.visible, "G7A-CI: 點擊右側欄造船塢應開啟 ShipyardModal")
			_map_screen.call("close_active_modal")

	_map_screen.call("open_warehouse_modal", "hongkong")


func _phase_e0_g7b_warehouse() -> void:
	var wh_modal: WarehouseModal = _map_screen.call("get_warehouse_modal") as WarehouseModal
	_assert_true(wh_modal != null and wh_modal.visible, "G7B-CI: WarehouseModal 分頁一應可見")
	if wh_modal != null:
		_assert_modal_rect_inside_safe_edge(wh_modal.get_frame_panel(), "WarehouseModal", 40.0, 80.0, 1480.0, 960.0)
		_assert_inset_ge_34(wh_modal.get_frame_panel(), wh_modal.get_root_vbox(), "WarehouseModal_Local")
		_assert_no_emojis_or_dev_tags(wh_modal, "WarehouseModal_Local")
		wh_modal.set_active_tab(WarehouseModal.TAB_OVERVIEW)


func _phase_e0b_g7b_warehouse_overview() -> void:
	var wh_modal: WarehouseModal = _map_screen.call("get_warehouse_modal") as WarehouseModal
	_assert_true(wh_modal != null and wh_modal.visible and wh_modal.active_tab() == WarehouseModal.TAB_OVERVIEW, "G7B-CI: WarehouseModal 分頁二（十六港總覽）應可見")
	if wh_modal != null:
		_assert_inset_ge_34(wh_modal.get_frame_panel(), wh_modal.get_root_vbox(), "WarehouseModal_Overview")
		_assert_no_emojis_or_dev_tags(wh_modal, "WarehouseModal_Overview")
		_assert_eq_int((wh_modal.last_data().get("all_ports_overview", []) as Array).size(), EXPECTED_CITIES_COUNT, "G7B-CI: 商棧十六港總覽應精確列出 16 城")
	var session_nb: GameSession = _map_screen.call("get_session")
	var sy_nb: ShipyardModal = _map_screen.call("get_shipyard_modal") as ShipyardModal
	_map_screen.call("open_shipyard_modal", "ningbo", "", ShipyardModal.TAB_BUILD)
	_assert_true(sy_nb == null or not sy_nb.visible, "G8D-A7: 無駐船且無商棧不可隔空開啟寧波造船塢")
	var nb_fl: Fleet.FleetInstance = session_nb.world().fleet_registry().get_fleet(_ci_g7a_docked_fid)
	if nb_fl != null:
		nb_fl._current_port_id = "ningbo"
	_map_screen.call("open_shipyard_modal", "ningbo", "", ShipyardModal.TAB_BUILD)


func _phase_e1_g7a_tab1_and_open_tab2() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var sy_modal: ShipyardModal = _map_screen.call("get_shipyard_modal") as ShipyardModal
	_assert_true(sy_modal != null and sy_modal.visible, "G7A-CI: ShipyardModal 分頁一應可見")
	_assert_modal_rect_inside_safe_edge(sy_modal.get_frame_panel(), "ShipyardModal", 40.0, 80.0, 1480.0, 960.0)
	_assert_inset_ge_34(sy_modal.get_frame_panel(), sy_modal.get_root_vbox(), "ShipyardModal_Tab1")
	_assert_no_emojis_or_dev_tags(sy_modal, "ShipyardModal_Tab1")

	var ov: Dictionary = sy_modal.last_overview_data()
	var cat: Array = ov.get("catalog_rows", []) as Array
	_assert_eq_int(cat.size(), 7, "G7A-CI: 造船目錄應精確列出 7 款可造船型")
	var found_lancaran: bool = false
	var shallow_blocked_cnt: int = 0
	for rv in cat:
		var r: Dictionary = rv
		var stid: String = String(r.get("ship_type_id", ""))
		if stid == "lancaran":
			found_lancaran = true
		if stid in ["fuchuan", "guangchuan", "galleon"]:
			if not bool(r.get("eligible", true)) and "淺水" in String(r.get("block_reason", "")):
				shallow_blocked_cnt += 1
	_assert_true(not found_lancaran, "G7A-CI: 不可造之 lancaran 不得列入目錄")
	_assert_eq_int(shallow_blocked_cnt, 3, "G7A-CI: 淺水寧波應禁造三款深吃水大船並附中文原因")

	var cash_before: int = session.player_silver_raw()
	var ord_r: Dictionary = sy_modal.order_ship("niaochuan")
	_assert_true(bool(ord_r.get("ok", false)), "G7A-CI: 寧波訂造鳥船應成功: %s" % String(ord_r.get("error", "")))
	if bool(ord_r.get("ok", false)):
		_assert_true(session.player_silver_raw() < cash_before, "G7A-CI: 下單後應扣除預付銀兩")
		var can_r: Dictionary = sy_modal.cancel_order(String(ord_r.get("order_id", "")))
		_assert_true(bool(can_r.get("ok", false)), "G7A-CI: PENDING 取消造船單應成功")
		_assert_eq_int(session.player_silver_raw(), cash_before, "G7A-CI: PENDING 退單應全額返還庫銀")

	var restore_fl: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(_ci_g7a_docked_fid)
	if restore_fl != null:
		restore_fl._current_port_id = _ci_g7a_docked_port
	_map_screen.call("open_shipyard_modal", _ci_g7a_docked_port, _ci_g7a_docked_fid, ShipyardModal.TAB_FLEET_OPS)


func _phase_e2_g7a_tab2_and_open_tab3() -> void:
	var session_t2: GameSession = _map_screen.call("get_session")
	var sy_modal: ShipyardModal = _map_screen.call("get_shipyard_modal") as ShipyardModal
	_assert_true(sy_modal != null and sy_modal.visible, "G7A-CI: ShipyardModal 分頁二應可見")
	_assert_inset_ge_34(sy_modal.get_frame_panel(), sy_modal.get_root_vbox(), "ShipyardModal_Tab2")
	_assert_no_emojis_or_dev_tags(sy_modal, "ShipyardModal_Tab2")
	var ops_d: Dictionary = sy_modal.last_ops_data()
	_assert_true(not ops_d.is_empty() and not (ops_d.get("selected_fleet", {}) as Dictionary).is_empty(), "G7A-CI: 分頁二應正常載入停泊船隊編組明細")
	var nb_fl3: Fleet.FleetInstance = session_t2.world().fleet_registry().get_fleet(_ci_g7a_docked_fid)
	if nb_fl3 != null:
		nb_fl3._current_port_id = "ningbo"
	_map_screen.call("open_shipyard_modal", "ningbo", "", ShipyardModal.TAB_PROJECTS)


func _phase_e3_g7a_tab3_and_open_g6b() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var sy_modal: ShipyardModal = _map_screen.call("get_shipyard_modal") as ShipyardModal
	_assert_true(sy_modal != null and sy_modal.visible, "G7A-CI: ShipyardModal 分頁三應可見")
	_assert_inset_ge_34(sy_modal.get_frame_panel(), sy_modal.get_root_vbox(), "ShipyardModal_Tab3")
	_assert_no_emojis_or_dev_tags(sy_modal, "ShipyardModal_Tab3")
	var pr_d: Dictionary = sy_modal.last_projects_data()
	var pr_rows: Array = pr_d.get("projects", []) as Array
	_assert_eq_int(pr_rows.size(), 3, "G7A-CI: 分頁三應呈現 3 項港務大工程")
	var found_large_locked: bool = false
	for pv in pr_rows:
		var pd: Dictionary = pv
		if String(pd.get("project_type", "")) == PortProjects.TYPE_SHIPYARD_TO_LARGE:
			found_large_locked = (String(pd.get("status", "")) == PortProjects.STATUS_LOCKED_PREREQ)
	_assert_true(found_large_locked, "G7A-CI: 寧波中→大船廠工程開局應呈前置鎖定")

	_map_screen.call("close_active_modal")
	var restore_fl3: Fleet.FleetInstance = world.fleet_registry().get_fleet(_ci_g7a_docked_fid)
	if restore_fl3 != null:
		restore_fl3._current_port_id = _ci_g7a_docked_port
	_assert_five_redlines(world, "G7A-CI 造船塢檢核後")
	var w_integ: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(w_integ.get("ok", false)), "G7A-CI: WorldSave 完整度檢核應全為 0 raw")

	var dev_panel: DevConsolePanel = _map_screen.call("get_dev_console_panel") as DevConsolePanel
	_assert_true(dev_panel != null and not dev_panel.visible, "G7A-CI: DevConsolePanel 應已掛載且預設隱藏")
	if dev_panel != null:
		var ev_dev := InputEventKey.new()
		ev_dev.keycode = KEY_QUOTELEFT
		ev_dev.physical_keycode = KEY_QUOTELEFT
		ev_dev.unicode = 0x60
		ev_dev.pressed = true
		_map_screen._unhandled_input(ev_dev)
		_assert_true(dev_panel.visible, "G7A-CI: 反引號 ` 應可開啟 DevConsolePanel")
		_assert_no_emojis_or_dev_tags(dev_panel, "DevConsolePanel")
		var dev_cash_before: int = session.player_silver_raw()
		dev_panel.get_grant_button().pressed.emit()
		_assert_eq_int(session.player_silver_raw(), dev_cash_before + 1000000 * session.money_scale(), "G7A-CI: 開發者 +1,000,000 兩股東注資應準確入帳")
		_assert_five_redlines(world, "G7A-CI 開發者注資後")
		var post_dev_integ: Dictionary = WorldSave.verify_world_integrity(world)
		_assert_true(bool(post_dev_integ.get("ok", false)), "G7A-CI: 開發者注資後 WorldSave 五大紅線須全為 0 raw")
		dev_panel.close_panel()
		_assert_true(not dev_panel.visible, "G7A-CI: 關閉後 DevConsolePanel 應隱藏")

	_map_screen.call("open_auto_route_modal", _ci_g7a_docked_fid)


func _phase_e4_g7b_interactions_and_open_g6b() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar") as FleetSidebar
	var canvas: SeaMapCanvas = _map_screen.call("get_map_canvas") as SeaMapCanvas
	var ar_modal: AutoRouteModal = _map_screen.call("get_auto_route_modal") as AutoRouteModal
	var ph_modal: PlayerHousingModal = _map_screen.call("get_player_housing_modal") as PlayerHousingModal
	var pw_modal: PlayerWorkshopModal = _map_screen.call("get_player_workshop_modal") as PlayerWorkshopModal

	# 1. 全圖未開放印匾正式歸零（0 個）
	var ph_keys: Array = PlaceholderModal.UNOPENED_TITLES.keys()
	_assert_eq_int(ph_keys.size(), 0, "G7C-B3-CI: 未開放印匾應已全面清零（0 個）")

	# 2. 檢查 AutoRouteModal 經完整 1 幀排版後符合 (40,80,1480,960) 與四邊安全距 >= 34px
	_assert_true(ar_modal != null and ar_modal.visible, "G7B-CI: AutoRouteModal 應可見")
	if ar_modal != null:
		_assert_modal_rect_inside_safe_edge(ar_modal.get_frame_panel(), "AutoRouteModal", 40.0, 80.0, 1480.0, 960.0)
		_assert_inset_ge_34(ar_modal.get_frame_panel(), ar_modal.get_root_vbox(), "AutoRouteModal")
		_assert_no_emojis_or_dev_tags(ar_modal, "AutoRouteModal")

	# 3. [A6] 無船停泊月港不可隔空開棧，再以核心夾具建立商棧供後續驗證
	var est_fz_blocked: Dictionary = session.execute_establish_player_warehouse("yuegang")
	_assert_true(not bool(est_fz_blocked.get("ok", true)) and String(est_fz_blocked.get("error", "")) == "FogOfWarError", "G8D-A6: 無駐船不可隔空開立月港商棧")
	var est_fz: Dictionary = world.player_establish_warehouse(session.player_account_ref(), "yuegang")
	_assert_true(bool(est_fz.get("ok", false)), "G7B-CI: 月港開立本號商棧夾具應成功: %s" % String(est_fz.get("error", "")))
	session.refresh_port_tiers()
	_assert_true(bool(session.build_warehouse_modal_data("yuegang").get("has_warehouse", false)), "G7B-CI: 月港應已建立本號商棧")

	var ws_fz_d: Dictionary = session.build_player_workshop_data("yuegang")
	var ws_opts: Array = ws_fz_d.get("buildable_workshops", []) as Array
	_assert_true(not ws_opts.is_empty(), "G7B-CI: 月港應存在特產可建工坊選項")
	for wo_v in ws_opts:
		var ogid: String = String((wo_v as Dictionary).get("output_good_id", ""))
		_assert_true(not ogid.is_empty(), "G7B-CI: 工坊白名單項目 output_good_id 不應為空")

	_map_screen.call("open_exclusive_modal", "city_housing", {"city_id": "yuegang"})
	_assert_true(ph_modal != null and ph_modal.visible, "G7B-CI: PlayerHousingModal 開啟應可見")
	if ph_modal != null:
		_assert_modal_rect_inside_safe_edge(ph_modal.get_frame_panel(), "PlayerHousingModal_G7B", 40.0, 80.0, 1480.0, 960.0)
		_assert_no_emojis_or_dev_tags(ph_modal, "PlayerHousingModal_G7B")

	_map_screen.call("open_exclusive_modal", "city_workshop", {"city_id": "yuegang"})
	_assert_true(pw_modal != null and pw_modal.visible, "G7B-CI: PlayerWorkshopModal 開啟應可見")
	if pw_modal != null:
		_assert_modal_rect_inside_safe_edge(pw_modal.get_frame_panel(), "PlayerWorkshopModal_G7B", 40.0, 80.0, 1480.0, 960.0)
		_assert_no_emojis_or_dev_tags(pw_modal, "PlayerWorkshopModal_G7B")

	# 4. 自動航線雙港往復範本儲存啟用，驗證右欄內嵌鈕與 SeaMapCanvas 虛線預覽同步
	_map_screen.call("open_auto_route_modal", _ci_g7a_docked_fid)
	if ar_modal != null:
		ar_modal.apply_shuttle_template("hongkong", "yuegang", "salt", "timber")
		var sv_ar: Dictionary = ar_modal.save_draft(true)
		_assert_true(bool(sv_ar.get("ok", false)), "G7B-CI: 自動航線雙港範本儲存啟用應成功: %s" % String(sv_ar.get("error", "")))
		ar_modal.set_active_tab(AutoRouteModal.TAB_LOGISTICS)
		_assert_eq_int(ar_modal.get_active_tab(), AutoRouteModal.TAB_LOGISTICS, "G9D-CI: AutoRouteModal 應支援切換後勤分頁")
		_assert_true(ar_modal.get_controls().get("income_stmt", null) != null, "G9D-CI: 後勤分頁應內嵌標準 UIIncomeStatement")
		ar_modal.set_active_tab(AutoRouteModal.TAB_MAP)
		var q_fog: Dictionary = session.auto_route_quote_reference("nagasaki", "silk")
		_assert_true(not bool(q_fog.get("has_bead", true)), "G9D-CI: 未探明外港不可顯示圓珠")
	_map_screen.call("refresh_ui")
	if sidebar != null:
		sidebar.select_fleet(_ci_g7a_docked_fid, true)
		var btn_tog: Button = sidebar.get_controls().get("btn_toggle_autoroute") as Button
		_assert_true(btn_tog != null and btn_tog.visible and btn_tog.text == "暫停", "G7B-CI: 右欄應顯示內嵌「暫停」按鈕")
		_assert_true(_node_tree_contains_text(sidebar, "香港 → 月港"), "G7B-CI: 右欄第二段應顯示站序鍊")
	if canvas != null:
		_assert_eq_int(canvas.auto_route_loop_legs().size(), 2, "G7B-CI: SeaMapCanvas 應同步呈現 2 段循環虛線")

	_map_screen.call("close_active_modal")
	_assert_five_redlines(world, "G7B-CI 閉環後")
	var g7b_integ: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(g7b_integ.get("ok", false)), "G7B-CI: WorldSave 完整度檢核應全為 0 raw")

	UiRegistry.set_save_dir_override(G6B_CI_SAVE_DIR)
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	_map_screen.call("open_yamen_modal", "yuegang", 0)


func _phase_e5_g7c_yamen_check() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var ym_modal: YamenTreasuryModal = _map_screen.call("get_yamen_modal") as YamenTreasuryModal
	var pw_modal: PlayerWorkshopModal = _map_screen.call("get_player_workshop_modal") as PlayerWorkshopModal

	_assert_true(ym_modal != null and ym_modal.visible, "G7C-CI: YamenTreasuryModal 應可見")
	if ym_modal != null:
		for t_i in range(3):
			ym_modal.set_active_tab(t_i)
			_assert_modal_rect_inside_safe_edge(ym_modal.get_frame_panel(), "YamenTreasuryModal_T%d" % t_i, 40.0, 80.0, 1480.0, 960.0)
			_assert_inset_ge_34(ym_modal.get_frame_panel(), ym_modal.get_root_vbox(), "YamenTreasuryModal_T%d" % t_i)
			_assert_no_emojis_or_dev_tags(ym_modal, "YamenTreasuryModal_T%d" % t_i)
		ym_modal.set_active_tab(0)

		var yd_ci: Dictionary = ym_modal.last_data()
		_assert_eq_str(String(yd_ci.get("governance_mode", "")), "polity_governance", "G7C-CI: 市舶司應採 Stage 1 polity_governance 模式")
		_assert_true((ym_modal.get_controls()["donate_buttons"] as Dictionary).is_empty(), "G7C-CI: Stage 1 應隱藏舊制捐輸按鈕")
		var ym_pbtns: Dictionary = ym_modal.get_controls()["project_start_buttons"] as Dictionary
		var ym_pid0: String = String(ym_pbtns.keys()[0]) if not ym_pbtns.is_empty() else ""
		var ym_bid0: int = (ym_pbtns[ym_pid0] as Button).get_instance_id() if not ym_pid0.is_empty() else -1
		var step_r: Dictionary = session.step_tick()
		_assert_true(bool(step_r.get("advanced", false)), "G7C-CI: 單 tick 推進應成功")
		_map_screen.call("refresh_ui")
		if not ym_pid0.is_empty():
			var ym_pbtns_after: Dictionary = ym_modal.get_controls()["project_start_buttons"] as Dictionary
			_assert_true(ym_pbtns_after.has(ym_pid0) and (ym_pbtns_after[ym_pid0] as Button).get_instance_id() == ym_bid0, "G7C-CI: 跨 Tick 後公庫授權按鈕 instance_id 不應重建")

	# 順帶檢核 PlayerWorkshopModal 建廠鈕跨 Tick 原地更新不拆毀
	if pw_modal != null:
		_map_screen.call("open_exclusive_modal", "city_workshop", {"city_id": "yuegang"})
		var pw_btn_before: Button = pw_modal.find_child("BtnBuildWorkshop_*", true, false) as Button
		if pw_btn_before != null:
			var pw_bid: int = pw_btn_before.get_instance_id()
			session.step_tick()
			_map_screen.call("refresh_ui")
			var pw_btn_after: Button = pw_modal.find_child("BtnBuildWorkshop_*", true, false) as Button
			_assert_true(pw_btn_after != null and pw_btn_after.get_instance_id() == pw_bid, "G7C-CI: 跨 Tick 後工坊建廠鈕 instance_id 不應重建")

	_assert_five_redlines(world, "G7C-CI 市舶司檢核後")
	_map_screen.call("open_broker_guild_modal", "", 0)


func _phase_e6_g7c_guild_check() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var bg_modal: BrokerGuildModal = _map_screen.call("get_broker_guild_modal") as BrokerGuildModal
	_assert_true(bg_modal != null and bg_modal.visible, "G7C-CI: BrokerGuildModal 應可見")
	if bg_modal != null:
		for t_i in range(3):
			bg_modal.set_active_tab(t_i)
			_assert_modal_rect_inside_safe_edge(bg_modal.get_frame_panel(), "BrokerGuildModal_T%d" % t_i, 40.0, 80.0, 1480.0, 960.0)
			_assert_inset_ge_34(bg_modal.get_frame_panel(), bg_modal.get_root_vbox(), "BrokerGuildModal_T%d" % t_i)
			_assert_no_emojis_or_dev_tags(bg_modal, "BrokerGuildModal_T%d" % t_i)
		bg_modal.set_active_tab(BrokerGuildModal.TAB_DETAILS)
		bg_modal.set_details_subview(BrokerGuildModal.SUB_BY_GOOD)
		var g_d: Dictionary = bg_modal.get_last_data()
		var p_rows: Array = g_d.get("price_rows", []) as Array
		_assert_eq_int(p_rows.size(), 18, "G7C-CI: 牙行總港數應為 18")
		var hk_live: bool = false
		var has_non_live_outer: bool = false
		var leaked_live_outer: bool = false
		for pr_v in p_rows:
			var pr: Dictionary = pr_v
			var cid_p: String = String(pr.get("city_id", ""))
			var is_live_p: bool = bool(pr.get("is_live", false))
			var fresh_lbl: String = String(pr.get("freshness_text", ""))
			var src_lbl: String = String(pr.get("source_label", ""))
			if cid_p == "hongkong":
				hk_live = is_live_p and fresh_lbl == "即時"
			elif not is_live_p:
				has_non_live_outer = true
				if fresh_lbl == "即時" or (fresh_lbl != "未探明" and src_lbl != "私簿郵袋" and src_lbl != "本所公簿"):
					leaked_live_outer = true
		_assert_true(hk_live, "G7C-CI: 母港香港應標示即時情報")
		_assert_true(has_non_live_outer and not leaked_live_outer, "G8D-A2: 非駐留外港應維持未探明或延遲郵袋快照，絕不可標示即時")
		_assert_true(g_d.has("buy_order_rows"), "G7C-CI: 急單佈告欄資料結構應就緒")
		_assert_eq_int((g_d.get("chokepoint_rumors", []) as Array).size(), 13, "G9C-CI: 十三要衝海寇風聞錄應為 13 筆")
		_assert_eq_int(session.build_broker_guild_trade_circles().size(), 5, "G9C-CI: 五大通商圈商引總覽應為 5 圈（已移至獨立 TradeCirclePermitModal）")

		var g_chip_ids: Array[int] = bg_modal.get_good_chip_ids()
		var p_chip_ids: Array[int] = bg_modal.get_port_chip_ids()
		var st_r: Dictionary = session.step_tick()
		_assert_true(bool(st_r.get("advanced", false)), "G7C-CI: 牙行跨 Tick 推進應成功")
		_map_screen.call("refresh_ui")
		_assert_eq_int(bg_modal.get_good_chip_ids()[0], g_chip_ids[0], "G7C-CI: 跨 Tick 後牙行貨品切換鈕不應重建")
		_assert_eq_int(bg_modal.get_port_chip_ids()[0], p_chip_ids[0], "G7C-CI: 跨 Tick 後牙行海港切換鈕不應重建")

		# G9C 核心守門：市場右下卡外港排行嚴格不含本港
		var hk_intel: Dictionary = session.build_market_good_intel("hongkong", "rice")
		for bs_v in (hk_intel.get("broker_top_sell", []) as Array):
			_assert_true(String((bs_v as Dictionary).get("city_id", "")) != "hongkong", "G9C-CI: 市場外港高賣排行不得含本港")
		for bb_v in (hk_intel.get("broker_top_buy", []) as Array):
			_assert_true(String((bb_v as Dictionary).get("city_id", "")) != "hongkong", "G9C-CI: 市場外港低買排行不得含本港")

	_assert_five_redlines(world, "G7C-CI 牙行驗證後")
	var g7c_integ: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(g7c_integ.get("ok", false)), "G7C-CI: WorldSave 完整度檢核應全為 0 raw")
	_map_screen.call("open_system_menu")


func _phase_d1_g6b_sysmenu_and_open_modals() -> void:
	var sys_modal: SystemMenuModal = _map_screen.call("get_system_menu_modal") as SystemMenuModal
	_assert_true(sys_modal != null and sys_modal.visible, "G6B-CI: SystemMenuModal 應可見")
	if sys_modal != null:
		_assert_inset_ge_34(sys_modal.get_frame_panel(), sys_modal.get_root_vbox(), "SystemMenuModal")
		_assert_no_emojis_or_dev_tags(sys_modal, "SystemMenuModal")
	_map_screen.call("open_save_load_modal", SaveLoadModal.MODE_SAVE)

	_temp_setup_modal = NewGameSetupModal.new()
	_temp_setup_modal.name = "CI_NewGameSetupModal"
	root.add_child(_temp_setup_modal)
	_temp_setup_modal.setup(UiRegistry.get_assets(), UiRegistry.get_theme_builder())
	_temp_setup_modal.open_modal(true)


func _phase_d2_g6b_saveload_and_cleanup() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()

	_assert_true(_temp_setup_modal != null and _temp_setup_modal.visible, "G6B-CI: NewGameSetupModal 應可見")
	if _temp_setup_modal != null:
		var setup_ship_ids: Array = []
		for sk_v in _temp_setup_modal.get_ship_buttons().keys():
			setup_ship_ids.append(String(sk_v))
		setup_ship_ids.sort()
		_assert_eq_str(",".join(PackedStringArray(setup_ship_ids)), "fuchuan,niaochuan,shachuan", "開局設置頁面僅可列出三款純商船按鈕")
		_assert_inset_ge_34(_temp_setup_modal.get_frame_panel(), _temp_setup_modal.get_root_vbox(), "NewGameSetupModal")
		_assert_no_emojis_or_dev_tags(_temp_setup_modal, "NewGameSetupModal")
		if _temp_setup_modal.get_parent() != null:
			_temp_setup_modal.get_parent().remove_child(_temp_setup_modal)
		_temp_setup_modal.free()
		_temp_setup_modal = null

	var save_modal: SaveLoadModal = _map_screen.call("get_save_load_modal") as SaveLoadModal
	_assert_true(save_modal != null and save_modal.visible, "G6B-CI: SaveLoadModal 應可見")
	if save_modal != null:
		_assert_inset_ge_34(save_modal.get_frame_panel(), save_modal.get_root_vbox(), "SaveLoadModal")
		_assert_no_emojis_or_dev_tags(save_modal, "SaveLoadModal")
		var save_res: Dictionary = save_modal.execute_save_to_slot("slot_01", "CI驗收存檔", true)
		_assert_true(bool(save_res.get("ok", false)), "G6B-CI: 寫入 slot_01 應成功: %s" % String(save_res.get("error", "")))

		var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
		var meta_path: String = save_mgr.slot_meta_path("slot_01")
		var sav_path: String = save_mgr.slot_sav_path("slot_01")
		_assert_true(FileAccess.file_exists(meta_path) and FileAccess.file_exists(sav_path), "G6B-CI: slot_01 meta 與 sav 檔應存在")
		if FileAccess.file_exists(meta_path):
			var mf: FileAccess = FileAccess.open(meta_path, FileAccess.READ)
			var meta_txt: String = mf.get_as_text() if mf != null else ""
			if mf != null:
				mf.close()
			var pm: Dictionary = StrictJson.parse(meta_txt, false)
			_assert_true(bool(pm.get("ok", false)), "G6B-CI: slot_01.meta.json 須通過零浮點 StrictJson 驗證")

		var reloaded := GameSession.new()
		var ld_res: Dictionary = save_mgr.load_from_slot(reloaded, "slot_01")
		_assert_true(bool(ld_res.get("ok", false)), "G6B-CI: 從 slot_01 載入新會話應成功: %s" % String(ld_res.get("error", "")))
		if bool(ld_res.get("ok", false)):
			_assert_true(bool(reloaded.build_warehouse_modal_data("yuegang").get("has_warehouse", false)), "G7B-CI: 讀檔後月港商棧應保留")
			_assert_true(bool(reloaded.build_fleet_auto_route_ui_data(_ci_g7a_docked_fid).get("has_route", false)), "G7B-CI: 讀檔後自動航線應保留")
			for _tk in range(3):
				var tk_res: Dictionary = reloaded.step_tick()
				_assert_true(bool(tk_res.get("ok", false)), "G6B-CI: 載入會話續跑 tick 應成功")
			var integ: Dictionary = WorldSave.verify_world_integrity(reloaded.world())
			_assert_true(bool(integ.get("ok", false)), "G6B-CI: 載入續跑後全圖五大紅線檢核應為 0 raw")
			_assert_five_redlines(reloaded.world(), "G6B-CI 讀檔續跑 3 ticks")

		var clr_res: Dictionary = save_mgr.clear_all_saves_for_test()
		_assert_true(bool(clr_res.get("ok", false)), "G6B-CI: 清理隔離測試存檔目錄應成功")
		var gdir: String = ProjectSettings.globalize_path(G6B_CI_SAVE_DIR)
		_assert_true(not DirAccess.dir_exists_absolute(gdir), "G6B-CI: 測試結束時不應殘留 saves_test_ci_smoke 目錄")
		UiRegistry.set_save_dir_override("")

	var mem_end: int = OS.get_static_memory_usage()
	print("[M6-Unified] day=%d font=%s fleets=%d silver_raw=%d mem_mib=%d->%d redlines=0" % [
		world.current_day(),
		_main_font_src,
		session.all_player_fleets().size(),
		session.player_silver_raw(),
		_mem_start / BYTES_PER_MIB,
		mem_end / BYTES_PER_MIB,
	])

	if _map_screen.get_parent() != null:
		_map_screen.get_parent().remove_child(_map_screen)
	_map_screen.free()
	_map_screen = null
	_run_all_finished = true
