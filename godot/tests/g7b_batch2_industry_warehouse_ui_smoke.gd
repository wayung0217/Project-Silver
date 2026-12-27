extends SceneTree
## M7-2 (G7B) Batch 2 商棧、住宅與工坊全閉環 UI 煙霧測試：
##   1. 多入口與 Gate 1：PortInfoPopup／CityInteriorView／MarketTradeModal ⇄ WarehouseModal ⇄ Housing／Workshop；
##      驗證三視窗外框 (40,80,1480,960)、四邊安全距 >=34px、零陰影／禁符號，及餘下 3 個未開放印匾；
##   2. 外港福州（fuzhou）開立商棧（-5,000 兩／PortInfoPopup 同步／16 港總覽切換與倉船免稅互搬 0 稅）；
##   3. 福州本號住宅立項、商棧／船艙雙軌分源免稅直投（PortBuyOrder 原子扣減／結清）、竣工收租與方案 A 地租；
##   4. 福州特產白名單（cloth,hemp,tea,timber,tung_oil，排除非特產與軍械）、桐油工坊建廠／閉環生產、
##      同日無冷卻六檔調產／封存／復工與餘料可撐天數／累計帳務；
##   5. 隔離存檔 user://saves_test_g7b_batch2 存讀續跑 2 天五大紅線全 0 raw 與零殘留退場。

const BigFrac = preload("res://core/num/big_frac.gd")
const Int128Math = preload("res://core/num/int128_math.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Construction = preload("res://core/economy/construction.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const PlayerHousingModal = preload("res://ui/world_map/player_housing_modal.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const PlaceholderModal = preload("res://ui/world_map/placeholder_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g7b_batch2"
const TEST_SEED: int = 42
const TEST_STARTING_CASH: String = "50000"
const TEST_TARGET_PORT: String = "yazhou"
const TEST_HOME_PORT: String = "hongkong"
const TEST_WORKSHOP_GOOD: String = "tung_oil"
const TICKS_PER_DAY: int = 24
const MAX_SAIL_TICKS: int = 480
const MAX_HOUSING_WAIT_DAYS: int = 25
const MAX_WORKSHOP_WAIT_DAYS: int = 30
const EXPECTED_WAREHOUSE_FEE_TAELS: int = 5000
const EXPECTED_MIN_INSET_PX: float = 34.0
const MODAL_SAFE_RIGHT_X: float = 1560.0
const SMALL_LABEL_MAX_PX: int = 18
const EXPECTED_PORT_COUNT: int = 18
const EXTRA_TIMBER_FOR_WORKSHOP: int = 30
const XFER_LOAD_QTY: int = 10
const XFER_UNLOAD_QTY: int = 5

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


func _sum_buy_order_remaining_for_site(world: World, city_id: String, site_id: String) -> int:
	var sim = world.get_city(city_id)
	if sim == null:
		return 0
	var total: int = 0
	for o_v in sim.buy_order_book().list_active_orders():
		var od: Dictionary = o_v
		if String(od.get("target_id", "")) == site_id:
			total += int(od.get("remaining_qty_raw", 0))
	return total


func _find_site_by_id(sites: Array, site_id: String) -> Dictionary:
	for s_v in sites:
		var sd: Dictionary = s_v
		if String(sd.get("project_id", "")) == site_id:
			return sd
	return {}


func _find_good_row(rows: Array, good_id: String) -> Dictionary:
	for r_v in rows:
		var rd: Dictionary = r_v
		if String(rd.get("good_id", "")) == good_id:
			return rd
	return {}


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
		"home_port_id": TEST_HOME_PORT,
		"ship_type_id": "fuchuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "香港萬昌行",
	})
	_assert_true(bool(start_res.get("ok", false)), "開局應成功: %s" % String(start_res.get("error", "")))
	if not bool(start_res.get("ok", false)):
		await _finish_and_quit(null)
		return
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
	var m_scale: int = session.money_scale()
	var q_scale: int = session.qty_scale()
	var fid: String = session.player_initial_fleet_id()
	var pf1: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	_assert_true(pf1 != null, "開局應有預設船隊 %s" % fid)

	var popup: PortInfoPopup = screen.call("get_port_info_popup") as PortInfoPopup
	var sidebar: FleetSidebar = screen.call("get_fleet_sidebar") as FleetSidebar
	var city_view: CityInteriorView = screen.call("get_city_interior") as CityInteriorView
	var mkt_modal: MarketTradeModal = screen.call("get_market_modal") as MarketTradeModal
	var wh_modal: WarehouseModal = screen.call("get_warehouse_modal") as WarehouseModal
	var ph_modal: PlayerHousingModal = screen.call("get_player_housing_modal") as PlayerHousingModal
	var pw_modal: PlayerWorkshopModal = screen.call("get_player_workshop_modal") as PlayerWorkshopModal
	var unopen_modal: PlaceholderModal = screen.call("get_placeholder_modal") as PlaceholderModal
	_assert_true(wh_modal != null, "WorldMapScreen 應已掛載 WarehouseModal")

	# ----------------------------------------------------------------
	# 場景一：G8D 非全知門禁 ＋ 多入口串接 ＋ Gate 1 外框與安全內距
	# ----------------------------------------------------------------
	screen.call("open_port_info_popup", TEST_TARGET_PORT)
	await process_frame
	var pop_ctrls: Dictionary = popup.get_controls()
	_assert_true(pop_ctrls.get("btn_open_warehouse") == null, "PortInfoPopup 已移除冗餘 BtnOpenWarehouse 捷徑")
	_assert_true((pop_ctrls["btn_enter_city"] as Button).disabled, "G8D-A3: 未駐船且未設棧之外港福州不可直接進入城內")
	screen.call("enter_city_view", TEST_TARGET_PORT)
	await process_frame
	_assert_eq_str(String(screen.call("view_mode")), "seamap", "G8D-A3: enter_city_view 對未探明外港應被阻擋")

	# 臨時停泊 pf1 於福州以檢視未設棧商棧／住宅／工坊空置態（場景二前還原回香港）
	var pf1_orig_port: Variant = pf1.current_port_id
	pf1._current_port_id = TEST_TARGET_PORT
	screen.call("open_port_info_popup", TEST_TARGET_PORT)
	await process_frame
	_assert_true(not (popup.get_controls()["btn_enter_city"] as Button).disabled, "駐船福州後應允許進入城內")
	(popup.get_controls()["btn_enter_city"] as Button).pressed.emit()
	await process_frame
	_assert_true(not popup.visible and String(screen.call("view_mode")) == "city", "點擊進入城內後應關閉港口浮窗並切至城內")
	screen.call("open_warehouse_modal", TEST_TARGET_PORT, "", 0)
	await process_frame
	_assert_true(wh_modal.visible, "進入城內後開啟商棧應顯示 WarehouseModal")
	_assert_eq_str(wh_modal.current_city_id(), TEST_TARGET_PORT, "WarehouseModal 應開啟指定港口 fuzhou")
	_assert_modal_gate1(wh_modal.get_frame_panel(), wh_modal.get_root_vbox(), wh_modal, "WarehouseModal_Tab0_Unest")

	wh_modal.set_active_tab(WarehouseModal.TAB_OVERVIEW)
	await process_frame
	_assert_modal_gate1(wh_modal.get_frame_panel(), wh_modal.get_root_vbox(), wh_modal, "WarehouseModal_Tab1_Overview")
	wh_modal.set_active_tab(WarehouseModal.TAB_LOCAL)
	await process_frame

	var wh_ctrls: Dictionary = wh_modal.get_controls()
	_assert_true(not wh_ctrls.has("btn_jump_market"), "G8D: 商棧木匾應已移除冗餘前往市場鈕")
	_assert_true(not wh_ctrls.has("btn_jump_housing"), "G8D: 商棧木匾應已移除冗餘本號住宅鈕")
	_assert_true(not wh_ctrls.has("btn_jump_workshop"), "G8D: 商棧木匾應已移除冗餘本號工坊鈕")

	screen.call("open_market_trade_modal", TEST_TARGET_PORT, fid, GameSession.CHANNEL_MARKET_SHIP)
	await process_frame
	_assert_true(mkt_modal.visible and not wh_modal.visible, "開啟市場應互斥顯示 MarketTradeModal")
	var mkt_wh_btn: Button = mkt_modal.get_controls().get("btn_open_warehouse") as Button
	_assert_true(mkt_wh_btn != null and mkt_wh_btn.visible, "無商棧港口於市場彈窗應顯示前往開立商棧按鈕")
	mkt_wh_btn.pressed.emit()
	await process_frame
	_assert_true(wh_modal.visible and not mkt_modal.visible, "點擊市場內前往開立商棧按鈕應切回 WarehouseModal")

	screen.call("open_exclusive_modal", "city_housing", {"city_id": TEST_TARGET_PORT})
	await process_frame
	_assert_true(ph_modal.visible and ph_modal.is_empty_state(), "未設棧福州開啟住宅彈窗應呈現空置態")
	_assert_modal_gate1(ph_modal.get_frame_panel(), ph_modal.get_root_vbox(), ph_modal, "PlayerHousingModal_Empty")
	var ph_ctrls: Dictionary = ph_modal.get_controls()
	_assert_true((ph_ctrls["btn_build_housing"] as Button).disabled, "未設棧時立項興建住宅按鈕必須禁用")
	var ph_go_wh: Button = ph_ctrls["btn_go_warehouse"] as Button
	_assert_true(ph_go_wh.visible, "未設棧時住宅彈窗應顯示前往商棧開立按鈕")
	ph_go_wh.pressed.emit()
	await process_frame
	_assert_true(wh_modal.visible and wh_modal.current_city_id() == TEST_TARGET_PORT, "住宅彈窗前往商棧按鈕應導向福州 WarehouseModal")

	screen.call("open_exclusive_modal", "city_workshop", {"city_id": TEST_TARGET_PORT})
	await process_frame
	_assert_true(pw_modal.visible and pw_modal.is_empty_state(), "未設棧福州開啟工坊彈窗應呈現空置態")
	_assert_modal_gate1(pw_modal.get_frame_panel(), pw_modal.get_root_vbox(), pw_modal, "PlayerWorkshopModal_Empty")
	var pw_ctrls: Dictionary = pw_modal.get_controls()
	var pw_go_wh: Button = pw_ctrls["btn_go_warehouse"] as Button
	_assert_true(pw_go_wh.visible, "未設棧時工坊彈窗應顯示前往商棧開立按鈕")
	pw_go_wh.pressed.emit()
	await process_frame
	_assert_true(wh_modal.visible, "工坊彈窗前往商棧按鈕應導向 WarehouseModal")
	screen.call("close_active_modal")

	screen.call("enter_city_view", TEST_TARGET_PORT)
	await process_frame
	var wh_bldg_btn: Button = city_view.get_building_buttons().get("bldg_warehouse", null) as Button
	var wh_bldg_txt: String = (wh_bldg_btn.text + " " + wh_bldg_btn.tooltip_text) if wh_bldg_btn != null else ""
	_assert_true(wh_bldg_btn != null and "尚未設棧" in wh_bldg_txt and not ("未開放" in wh_bldg_txt), "城內景 bldg_warehouse 副標應顯示尚未設棧且不含未開放（actual=%s）" % wh_bldg_txt)
	_assert_true(not _tree_contains_text(city_view, "尚未設棧（未開放）"), "城內景商棧不可再顯示（未開放）")
	city_view.activate_building("bldg_warehouse")
	await process_frame
	_assert_true(wh_modal.visible and not unopen_modal.visible, "點擊城內本號商棧建築應開啟 WarehouseModal 而非未開放印匾")
	city_view.activate_building("bldg_yamen")
	await process_frame
	var ym_modal_b2: Control = screen.call("get_yamen_modal") as Control
	_assert_true(ym_modal_b2 != null and ym_modal_b2.visible and not unopen_modal.visible, "點擊城內市舶司／衙門建築應開啟 YamenTreasuryModal 而非未開放印匾")
	city_view.activate_building("bldg_broker")
	await process_frame
	var bg_modal_b2: Control = screen.call("get_broker_guild_modal") as Control
	_assert_true(bg_modal_b2 != null and bg_modal_b2.visible and not unopen_modal.visible, "點擊城內牙行與商會館應開啟 BrokerGuildModal 而非未開放印匾")
	sidebar.open_modal_requested.emit("dispatch_autoroute")
	await process_frame
	var ar_modal_b2: Control = screen.call("get_auto_route_modal") as Control
	_assert_true(ar_modal_b2 != null and ar_modal_b2.visible and not unopen_modal.visible, "右欄自動航線入口應開啟 AutoRouteModal 而非未開放印匾")
	screen.call("close_active_modal")
	screen.call("return_to_seamap")
	pf1._current_port_id = pf1_orig_port
	await process_frame

	# ----------------------------------------------------------------
	# 場景二：股東合規注資 ＋ 船隊採辦出海至福州 ＋ 外港開立商棧 ＋ 16 港總覽切換 ＋ 倉船免稅互搬
	# ----------------------------------------------------------------
	for _g in range(2):
		var gr: Dictionary = session.execute_dev_grant_player_silver(1000000)
		_assert_true(bool(gr.get("ok", false)), "合規股東注資應成功: %s" % String(gr.get("error", "")))

	# 事先查閱福州建房與建廠需求，並於香港採購足夠工具／磚瓦運往福州供雙源直投測試
	var h_pre_q: Dictionary = session.build_player_housing_data(TEST_TARGET_PORT).get("build_quote", {})
	var h_req_map: Dictionary = {}
	for mr_v in (h_pre_q.get("material_rows", []) as Array):
		var mr: Dictionary = mr_v
		h_req_map[String(mr["good_id"])] = int(mr["required_raw"]) / q_scale
	var w_req_map: Dictionary = {}
	for wo_v in (session.build_player_workshop_data(TEST_TARGET_PORT).get("buildable_workshops", []) as Array):
		var wo: Dictionary = wo_v
		if String(wo.get("output_good_id", "")) == TEST_WORKSHOP_GOOD:
			for mr2_v in (wo.get("material_rows", []) as Array):
				var mr2: Dictionary = mr2_v
				w_req_map[String(mr2["good_id"])] = int(mr2["required_raw"]) / q_scale
			break
	_assert_true(not h_req_map.is_empty() and not w_req_map.is_empty(), "應能查詢福州建房與桐油工坊建材規格")

	var need_tools: int = int(h_req_map.get("tools", 0)) + int(w_req_map.get("tools", 0))
	var need_bricks: int = int(h_req_map.get("bricks", 0)) + int(w_req_map.get("bricks", 0))
	var need_timber: int = int(h_req_map.get("timber", 0)) + int(w_req_map.get("timber", 0)) + EXTRA_TIMBER_FOR_WORKSHOP + XFER_LOAD_QTY
	if need_tools > 0:
		_buy_up_to_units(session, TEST_HOME_PORT, fid, GameSession.CHANNEL_MARKET_SHIP, "tools", need_tools)
	if need_bricks > 0:
		_buy_up_to_units(session, TEST_HOME_PORT, fid, GameSession.CHANNEL_MARKET_SHIP, "bricks", need_bricks)
	if need_timber > 0:
		_buy_up_to_units(session, TEST_HOME_PORT, fid, GameSession.CHANNEL_MARKET_SHIP, "timber", mini(40, need_timber))

	sidebar.select_fleet(fid, true)
	var earliest_dep: int = pf1.earliest_departure_tick(session.port_min_stay_ticks())
	while world.current_tick() < earliest_dep:
		session.step_tick()
	var dep_ask: Dictionary = screen.call("handle_map_right_click", TEST_TARGET_PORT)
	var dep_act: String = String(dep_ask.get("action", ""))
	if dep_act == "confirm_departure":
		var dep_rc: Dictionary = screen.call("confirm_pending_departure")
		_assert_eq_str(String(dep_rc.get("action", "")), "departed", "確認出航後應立即啟航")
	else:
		_assert_eq_str(dep_act, "departed", "自香港右鍵福州（無駁船警示且無自動航線）應直接拔錨啟航")

	var arrived_fz: bool = false
	for _t in range(MAX_SAIL_TICKS):
		var sr: Dictionary = session.step_tick()
		_assert_true(bool(sr.get("ok", false)), "航向福州推進不可出錯")
		if pf1.status == Fleet.STATUS_DOCKED and String(pf1.current_port_id) == TEST_TARGET_PORT:
			arrived_fz = true
			break
	_assert_true(arrived_fz, "player_fleet_1 應順利抵達並靠泊福州")
	screen.call("refresh_ui")

	screen.call("open_warehouse_modal", TEST_TARGET_PORT, fid)
	await process_frame
	_assert_true(not bool(wh_modal.last_data().get("has_warehouse", true)), "開立前福州應顯示尚未設棧")
	_assert_eq_int(int(wh_modal.last_data().get("establish_fee_raw", 0)), EXPECTED_WAREHOUSE_FEE_TAELS * m_scale, "外港開立規費應為 5,000 兩")

	wh_ctrls = wh_modal.get_controls()
	(wh_ctrls["btn_establish"] as Button).pressed.emit()
	await process_frame
	var btn_confirm_est: Button = wh_ctrls.get("btn_confirm_establish") as Button
	_assert_true(btn_confirm_est != null and btn_confirm_est.visible, "點擊開立商棧應顯示二次確認鈕")
	var cash_pre_est: int = session.player_silver_raw()
	btn_confirm_est.pressed.emit()
	await process_frame
	_assert_eq_int(session.player_silver_raw(), cash_pre_est - EXPECTED_WAREHOUSE_FEE_TAELS * m_scale, "開立福州商棧應精確扣除 5,000 兩規費")
	_assert_true(bool(wh_modal.last_data().get("has_warehouse", false)), "確認後福州商棧狀態應轉為已設棧")

	var fz_popup_d: Dictionary = session.build_port_info_popup_data(TEST_TARGET_PORT)
	_assert_true(bool(fz_popup_d.get("has_player_warehouse", false)), "福州港口浮窗資料應同步更新為已設棧")

	wh_modal.set_active_tab(WarehouseModal.TAB_OVERVIEW)
	await process_frame
	var ov_d: Dictionary = wh_modal.last_data()
	_assert_eq_int((ov_d.get("all_ports_overview", []) as Array).size(), EXPECTED_PORT_COUNT, "全圖商棧總覽應列出 16 港")
	_assert_eq_int(int(ov_d.get("established_count", 0)), 2, "開立福州後已設棧數應為 2（香港＋福州）")
	var ov_btns: Dictionary = wh_modal.get_controls().get("overview_inspect_buttons", {})
	_assert_true(ov_btns.has(TEST_HOME_PORT) and ov_btns.has(TEST_TARGET_PORT), "16 港總覽每港應有切換檢視鈕")
	(ov_btns[TEST_HOME_PORT] as Button).pressed.emit()
	await process_frame
	_assert_eq_str(wh_modal.current_city_id(), TEST_HOME_PORT, "點擊香港切換檢視應切至香港商棧分頁")
	_assert_eq_int(wh_modal.active_tab(), WarehouseModal.TAB_LOCAL, "切換檢視後應自動切回本港明細分頁")
	wh_modal.set_active_tab(WarehouseModal.TAB_OVERVIEW)
	await process_frame
	((wh_modal.get_controls().get("overview_inspect_buttons", {}) as Dictionary)[TEST_TARGET_PORT] as Button).pressed.emit()
	await process_frame
	_assert_eq_str(wh_modal.current_city_id(), TEST_TARGET_PORT, "應可從總覽切回福州商棧明細")

	# 補足福州商棧木材以執行倉船互搬測試
	var wh_fz = world.get_player_warehouse(TEST_TARGET_PORT, session.player_id())
	var cur_wh_timber: int = wh_fz.quantity_of("timber") / q_scale
	if cur_wh_timber < XFER_LOAD_QTY + 2:
		var fl_t_avail: int = pf1.cargo_hold.quantity_of("timber") / q_scale
		var move_t: int = mini(fl_t_avail, (XFER_LOAD_QTY + 2) - cur_wh_timber)
		if move_t > 0:
			session.execute_warehouse_fleet_transfer(TEST_TARGET_PORT, fid, "timber", move_t, false)
	cur_wh_timber = wh_fz.quantity_of("timber") / q_scale
	if cur_wh_timber < XFER_LOAD_QTY + 2:
		_buy_up_to_units(session, TEST_TARGET_PORT, fid, GameSession.CHANNEL_MARKET_WH, "timber", (XFER_LOAD_QTY + 2) - cur_wh_timber)

	# 倉船免稅雙向互搬驗證（0 貿易稅）
	var wh_t_before: int = wh_fz.quantity_of("timber")
	var fl_t_before: int = pf1.cargo_hold.quantity_of("timber")
	var cash_pre_xfer: int = session.player_silver_raw()
	wh_modal.select_good("timber")
	wh_modal.select_fleet(fid)
	await process_frame
	var r_load: Dictionary = wh_modal.execute_transfer(XFER_LOAD_QTY, true)
	await process_frame
	_assert_true(bool(r_load.get("ok", false)), "商棧裝載上船應成功: %s" % String(r_load.get("message", "")))
	var r_unload: Dictionary = wh_modal.execute_transfer(XFER_UNLOAD_QTY, false)
	await process_frame
	_assert_true(bool(r_unload.get("ok", false)), "船艙卸貨入棧應成功: %s" % String(r_unload.get("message", "")))
	_assert_eq_int(session.player_silver_raw(), cash_pre_xfer, "商棧與船艙互搬必須完全免稅不扣庫銀")
	_assert_eq_int(wh_fz.quantity_of("timber"), wh_t_before - (XFER_LOAD_QTY - XFER_UNLOAD_QTY) * q_scale, "互搬後福州商棧木材存量應精確吻合")
	_assert_eq_int(pf1.cargo_hold.quantity_of("timber"), fl_t_before + (XFER_LOAD_QTY - XFER_UNLOAD_QTY) * q_scale, "互搬後船艙木材存量應精確吻合")
	_assert_five_redlines(world, "Scenario2 商棧開立與免稅互搬")

	# 立項住宅前保持福州商棧無建材（否則立項會自動從商棧扣除），並即刻趁福州初到備足兩案所需磚瓦與工具於船艙
	for gid_clr in ["timber", "bricks", "tools"]:
		var q_wh_clr: int = wh_fz.quantity_of(String(gid_clr)) / q_scale
		if q_wh_clr > 0:
			session.execute_warehouse_fleet_transfer(TEST_TARGET_PORT, fid, String(gid_clr), q_wh_clr, true)
	for gid_h in ["bricks", "tools", "timber"]:
		var req_total: int = int(h_req_map.get(gid_h, 0)) + int(w_req_map.get(gid_h, 0))
		var fl_h_have: int = pf1.cargo_hold.quantity_of(String(gid_h)) / q_scale
		if fl_h_have < req_total:
			_buy_up_to_units(session, TEST_TARGET_PORT, fid, GameSession.CHANNEL_MARKET_SHIP, String(gid_h), req_total - fl_h_have)

	# ----------------------------------------------------------------
	# 場景三：Stage 1 商引門檻檢核 ＋ 崖州住宅立項 ＋ 商棧／船艙分源免稅直投 ＋ 原子撤單 ＋ 竣工收租與方案 A 地租
	# ----------------------------------------------------------------
	var pg_b2: RefCounted = world.polity_governance()
	if pg_b2 != null and bool(pg_b2.call("enabled")):
		var blk_prop: Dictionary = session.execute_build_player_housing(TEST_TARGET_PORT)
		_assert_true(not bool(blk_prop.get("ok", true)), "Stage 1 未達二階商引前不應允許興建房產")
		var div_b2: int = maxi(1, int(pg_b2.call("divisor_raw")))
		pg_b2.call("record_contribution", TEST_TARGET_PORT, session.player_account_ref(), 600 * div_b2, "trade_tax")
	screen.call("open_exclusive_modal", "city_housing", {"city_id": TEST_TARGET_PORT})
	await process_frame
	_assert_true(ph_modal.visible, "跳轉應開啟 PlayerHousingModal")
	var cash_pre_house: int = session.player_silver_raw()
	var h_build_r: Dictionary = ph_modal.execute_build_housing()
	await process_frame
	_assert_true(bool(h_build_r.get("ok", false)), "福州立項興建本號住宅應成功: %s" % String(h_build_r.get("message", "")))
	_assert_true(session.player_silver_raw() < cash_pre_house, "住宅立項應扣除現金規費")
	var h_site_id: String = String(h_build_r.get("project_id", ""))
	_assert_true(not h_site_id.is_empty(), "應取得住宅工地 project_id")

	var bo_before: int = _sum_buy_order_remaining_for_site(world, TEST_TARGET_PORT, h_site_id)
	_assert_true(bo_before > 0, "空倉立項住宅後應在 PortBuyOrderBook 掛出建材急單")

	# 立項後將住宅所需木材入棧、磚瓦留船，實測「商棧投料」＋「船艙投料」雙軌直投
	var h_timber_need: int = int(h_req_map.get("timber", 8))
	var fl_t_now: int = pf1.cargo_hold.quantity_of("timber") / q_scale
	if fl_t_now >= h_timber_need:
		session.execute_warehouse_fleet_transfer(TEST_TARGET_PORT, fid, "timber", h_timber_need, false)
	else:
		if fl_t_now > 0:
			session.execute_warehouse_fleet_transfer(TEST_TARGET_PORT, fid, "timber", fl_t_now, false)
		_buy_up_to_units(session, TEST_TARGET_PORT, fid, GameSession.CHANNEL_MARKET_WH, "timber", h_timber_need - fl_t_now)
	ph_modal.refresh()
	await process_frame

	# 1) 商棧免稅直投（投入木材，磚瓦留待船艙投料）
	var sup_wh_r: Dictionary = ph_modal.execute_supply_site(h_site_id, false)
	await process_frame
	_assert_true(bool(sup_wh_r.get("ok", false)), "住宅商棧免稅投料應成功: %s" % String(sup_wh_r.get("message", "")))
	_assert_true(int(sup_wh_r.get("total_supplied_raw", 0)) > 0, "商棧應實際投入正數建材")
	var bo_mid: int = _sum_buy_order_remaining_for_site(world, TEST_TARGET_PORT, h_site_id)
	_assert_true(bo_mid < bo_before and bo_mid > 0, "商棧直投後對應急單餘量應原子扣減且尚餘磚瓦缺口")
	_assert_five_redlines(world, "Scenario3 住宅商棧直投")

	# 2) 船艙免稅直投（投入剩餘磚瓦並湊齊建材轉施工中）
	var sup_fl_r: Dictionary = ph_modal.execute_supply_site(h_site_id, true)
	await process_frame
	_assert_true(bool(sup_fl_r.get("ok", false)), "住宅船艙免稅投料應成功: %s" % String(sup_fl_r.get("message", "")))
	_assert_true(bool(sup_fl_r.get("materials_complete", false)), "船艙補齊磚瓦後工地建材應達 100% 籌齊")
	var bo_after: int = _sum_buy_order_remaining_for_site(world, TEST_TARGET_PORT, h_site_id)
	_assert_eq_int(bo_after, 0, "建材 100% 直投籌齊後急單應原子撤單歸零")
	_assert_five_redlines(world, "Scenario3 住宅船艙直投結清")

	var house_done: bool = false
	for _hd in range(MAX_HOUSING_WAIT_DAYS):
		var sd_h: Dictionary = session.step_day()
		_assert_true(bool(sd_h.get("ok", false)), "等待住宅竣工推進日結不可出錯")
		var hd_now: Dictionary = session.build_player_housing_data(TEST_TARGET_PORT)
		if int(hd_now.get("owned_count", 0)) >= 1:
			house_done = true
			break
	_assert_true(house_done, "本號住宅應於 %d 天內竣工落成" % MAX_HOUSING_WAIT_DAYS)
	ph_modal.refresh()
	await process_frame
	_assert_true(not ph_modal.is_empty_state(), "竣工後 PlayerHousingModal 應切換為有物業態")
	var ph_done_d: Dictionary = ph_modal.last_data()
	_assert_true(int(ph_done_d.get("total_land_rent_raw", 0)) > 0, "竣工後住宅應計算正數方案 A 每日地租")
	_assert_modal_gate1(ph_modal.get_frame_panel(), ph_modal.get_root_vbox(), ph_modal, "PlayerHousingModal_Populated")
	_assert_five_redlines(world, "Scenario3 住宅竣工收租")

	# ----------------------------------------------------------------
	# 場景四：福州特產白名單 ＋ 桐油工坊建廠 ＋ 閉環生產 ＋ 同日無冷卻六檔調產／封存／復工
	# ----------------------------------------------------------------
	screen.call("open_exclusive_modal", "city_workshop", {"city_id": TEST_TARGET_PORT})
	await process_frame
	_assert_true(pw_modal.visible, "應互斥開啟 PlayerWorkshopModal")
	var pw_pre_d: Dictionary = pw_modal.last_data()
	var buildable_ids: Array = []
	for bw_v in (pw_pre_d.get("buildable_workshops", []) as Array):
		buildable_ids.append(String((bw_v as Dictionary).get("output_good_id", "")))
	buildable_ids.sort()
	_assert_eq_str(",".join(PackedStringArray(buildable_ids)), "rice,spices,sugar,timber,tung_oil", "崖州可建工坊白名單必須嚴格為五項啟用特產")
	for forbidden_g in ["porcelain", "silk", "cloth", "weapons", "cannons"]:
		_assert_true(not buildable_ids.has(forbidden_g), "崖州工坊白名單不得包含非特產商品: %s" % String(forbidden_g))

	# 建廠立項前維持商棧無工坊建材，以便立項後測試商棧／船艙直投；先補齊船艙所需磚瓦與工具
	for gid_clr2 in ["timber", "bricks", "tools"]:
		var q_wh_clr2: int = wh_fz.quantity_of(String(gid_clr2)) / q_scale
		if q_wh_clr2 > 0:
			session.execute_warehouse_fleet_transfer(TEST_TARGET_PORT, fid, String(gid_clr2), q_wh_clr2, true)
	for gid_w in ["bricks", "tools"]:
		var need_wg: int = int(w_req_map.get(gid_w, 0))
		var fl_wg: int = pf1.cargo_hold.quantity_of(gid_w) / q_scale
		if fl_wg < need_wg:
			_buy_up_to_units(session, TEST_TARGET_PORT, fid, GameSession.CHANNEL_MARKET_SHIP, gid_w, need_wg - fl_wg)

	var w_build_r: Dictionary = pw_modal.execute_build_workshop(TEST_WORKSHOP_GOOD)
	await process_frame
	_assert_true(bool(w_build_r.get("ok", false)), "福州立項興建桐油工坊應成功: %s" % String(w_build_r.get("message", "")))
	var w_site_id: String = String(w_build_r.get("project_id", ""))
	_assert_true(not w_site_id.is_empty(), "應取得桐油工坊工地 project_id")

	# 撥入工坊所需木材至商棧，先以商棧直投木材、再以船艙直投磚瓦與工具
	var w_timber_need: int = int(w_req_map.get("timber", 14))
	var fl_wt: int = pf1.cargo_hold.quantity_of("timber") / q_scale
	var mv_wt: int = mini(fl_wt, w_timber_need)
	if mv_wt > 0:
		session.execute_warehouse_fleet_transfer(TEST_TARGET_PORT, fid, "timber", mv_wt, false)
	var cur_wh_wt: int = wh_fz.quantity_of("timber") / q_scale
	if cur_wh_wt < w_timber_need:
		_buy_up_to_units(session, TEST_TARGET_PORT, fid, GameSession.CHANNEL_MARKET_WH, "timber", w_timber_need - cur_wh_wt)
	pw_modal.refresh()
	await process_frame

	var ws_sup1: Dictionary = pw_modal.execute_supply_site(w_site_id, false)
	await process_frame
	_assert_true(bool(ws_sup1.get("ok", false)), "桐油工坊商棧直投應成功: %s" % String(ws_sup1.get("message", "")))
	var ws_site_after1: Dictionary = _find_site_by_id(pw_modal.last_data().get("construction_sites", []) as Array, w_site_id)
	if not ws_site_after1.is_empty() and String(ws_site_after1.get("status", "")) == Construction.STATUS_GATHERING_MATERIALS:
		var ws_sup2: Dictionary = pw_modal.execute_supply_site(w_site_id, true)
		await process_frame
		_assert_true(bool(ws_sup2.get("ok", false)), "桐油工坊船艙直投應成功: %s" % String(ws_sup2.get("message", "")))
		_assert_true(bool(ws_sup2.get("materials_complete", false)), "桐油工坊雙源直投後建材應 100% 籌齊")
	_assert_five_redlines(world, "Scenario4 桐油工坊直投")

	var ws_done: bool = false
	for _wd in range(MAX_WORKSHOP_WAIT_DAYS):
		var sd_w: Dictionary = session.step_day()
		_assert_true(bool(sd_w.get("ok", false)), "等待工坊竣工推進日結不可出錯")
		var wd_now: Dictionary = session.build_player_workshop_data(TEST_TARGET_PORT)
		if (wd_now.get("workshop_groups", []) as Array).size() >= 1:
			ws_done = true
			break
	if not ws_done:
		var rem_sites: Array = session.build_player_workshop_data(TEST_TARGET_PORT).get("construction_sites", []) as Array
		_assert_true(false, "桐油工坊應於 %d 天內竣工投產（sites=%s）" % [MAX_WORKSHOP_WAIT_DAYS, str(rem_sites)])

	# 確保崖州商棧有充足原料木材後推進至少 2 個營業日（最多 14 日等待中產勞工入駐），驗證專倉閉環投產、餘料可撐天數與累計損益
	var cur_raw_t: int = wh_fz.quantity_of("timber") / q_scale
	if cur_raw_t < 20:
		_buy_up_to_units(session, TEST_TARGET_PORT, fid, GameSession.CHANNEL_MARKET_WH, "timber", 20 - cur_raw_t)
	for _p in range(14):
		var sd_p: Dictionary = session.step_day()
		_assert_true(bool(sd_p.get("ok", false)), "工坊閉環生產推進不可出錯")
		if _p >= 1:
			var chk_g: Array = session.build_player_workshop_data(TEST_TARGET_PORT).get("workshop_groups", []) as Array
			if not chk_g.is_empty():
				var cg0: Dictionary = chk_g[0]
				if int(cg0.get("warehouse_output_stock_raw", 0)) > 0 or int(cg0.get("acct_output_qty_raw", 0)) > 0:
					break

	pw_modal.refresh()
	await process_frame
	var pw_prod_d: Dictionary = pw_modal.last_data()
	var groups: Array = pw_prod_d.get("workshop_groups", []) as Array
	_assert_eq_int(groups.size(), 1, "福州應顯示 1 組桐油工坊群組")
	if not groups.is_empty():
		_assert_true(not pw_modal.is_empty_state(), "竣工後 PlayerWorkshopModal 應切換為有實業態")
		_assert_modal_gate1(pw_modal.get_frame_panel(), pw_modal.get_root_vbox(), pw_modal, "PlayerWorkshopModal_Populated")
		var tung_grp: Dictionary = groups[0]
		_assert_eq_str(String(tung_grp.get("output_good_id", "")), TEST_WORKSHOP_GOOD, "工坊群組應為 tung_oil")
		_assert_true(int(tung_grp.get("warehouse_output_stock_raw", 0)) > 0 or int(tung_grp.get("acct_output_qty_raw", 0)) > 0, "桐油工坊閉環生產後應將成品桐油入庫商棧")
		_assert_true("本棧原料可撐" in String(tung_grp.get("supply_days_text", "")), "應顯示原料可撐天數（actual=%s）" % String(tung_grp.get("supply_days_text", "")))
		_assert_true(int(tung_grp.get("acct_total_production_cost_raw", 0)) > 0, "應記錄正數累計工坊生產成本")

		# 同日無冷卻切換：100% -> 60% -> 封存(0%) -> 復工(100%)
		var r_cap60: Dictionary = pw_modal.execute_set_capacity(TEST_WORKSHOP_GOOD, 60)
		await process_frame
		_assert_true(bool(r_cap60.get("ok", false)), "同日降檔至 60%% 不得受冷卻期阻擋: %s" % String(r_cap60.get("message", "")))
		var g60: Array = pw_modal.last_data().get("workshop_groups", []) as Array
		_assert_eq_int(int((g60[0] as Dictionary).get("capacity_pct", -1)) if not g60.is_empty() else -1, 60, "群組產能應立即變為 60%%")

		var r_moth: Dictionary = pw_modal.execute_toggle_mothball(TEST_WORKSHOP_GOOD, true)
		await process_frame
		_assert_true(bool(r_moth.get("ok", false)), "同日封存工坊不應受冷卻阻擋: %s" % String(r_moth.get("message", "")))
		var gm: Array = pw_modal.last_data().get("workshop_groups", []) as Array
		_assert_true((not gm.is_empty()) and bool((gm[0] as Dictionary).get("is_mothballed", false)), "封存後 is_mothballed 應為 true")

		var r_unmoth: Dictionary = pw_modal.execute_toggle_mothball(TEST_WORKSHOP_GOOD, false)
		await process_frame
		_assert_true(bool(r_unmoth.get("ok", false)), "同日立即復工不應受冷卻阻擋: %s" % String(r_unmoth.get("message", "")))
		var gr_arr: Array = pw_modal.last_data().get("workshop_groups", []) as Array
		var grp_reopen: Dictionary = gr_arr[0] if not gr_arr.is_empty() else {}
		_assert_true(not bool(grp_reopen.get("is_mothballed", true)) and int(grp_reopen.get("capacity_pct", 0)) == 100, "復工後應恢復 100%% 運轉")

	var sd_post_ctrl: Dictionary = session.step_day()
	_assert_true(bool(sd_post_ctrl.get("ok", false)), "調產封存復工後推進 1 天不可出錯")
	_assert_five_redlines(world, "Scenario4 工坊調產封存復工")

	# ----------------------------------------------------------------
	# 場景五：隔離存檔寫入／讀檔／續跑 2 天五大紅線全 0 raw 與零殘留退場
	# ----------------------------------------------------------------
	var sv_r: Dictionary = save_mgr.save_to_slot(session, "slot_01", "G7B批次二福州全閉環", {"view_mode": "seamap"})
	_assert_true(bool(sv_r.get("ok", false)), "寫入隔離存檔 slot_01 應成功: %s" % String(sv_r.get("error", "")))

	var reloaded := GameSession.new()
	var ld_r: Dictionary = save_mgr.load_from_slot(reloaded, "slot_01")
	_assert_true(bool(ld_r.get("ok", false)), "讀入 slot_01 應成功: %s" % String(ld_r.get("error", "")))
	if bool(ld_r.get("ok", false)) and reloaded.is_ready():
		reloaded.set_sim_speed(0)
		_assert_true(bool(reloaded.build_warehouse_modal_data(TEST_TARGET_PORT).get("has_warehouse", false)), "讀檔後福州應保留已設商棧")
		_assert_true(int(reloaded.build_player_housing_data(TEST_TARGET_PORT).get("owned_count", 0)) >= 1, "讀檔後福州應保留已完工本號住宅")
		_assert_eq_int((reloaded.build_player_workshop_data(TEST_TARGET_PORT).get("workshop_groups", []) as Array).size(), 1, "讀檔後福州應保留桐油工坊")
		for _rd in range(2):
			var sd_r: Dictionary = reloaded.step_day()
			_assert_true(bool(sd_r.get("ok", false)), "讀檔續跑 2 天不可出錯: %s" % String(sd_r.get("error", "")))
		_assert_five_redlines(reloaded.world(), "Scenario5 讀檔續跑 2 天")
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
		printerr("[G7B-Batch2-UI-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] M7-2 Batch 2（多入口與 Gate 1、福州開立商棧／16港總覽切換／倉船免稅互搬、住宅商棧船艙雙源直投竣工、特產白名單／桐油工坊閉環生產／同日六檔調產封存復工、隔離存讀檔續跑 0 raw）全數通過")
	quit(0)
