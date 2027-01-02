extends SceneTree
## M7-1 Batch 2 造船塢三分頁 UI、三處快捷入口、船艦調撥與港務工程閉環無頭煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g7a_batch2_shipyard_ui_smoke.gd

const BigFrac = preload("res://core/num/big_frac.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const PlaceholderModal = preload("res://ui/world_map/placeholder_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const DevConsolePanel = preload("res://ui/world_map/dev_console_panel.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g7a_batch2"
const TEST_SEED: int = 42
const TEST_STARTING_CASH: String = "500000"
const TICKS_PER_DAY: int = 24
const EXPECTED_MIN_INSET_PX: float = 34.0
const MODAL_SAFE_RIGHT_X: float = 1560.0
const SMALL_LABEL_MAX_PX: int = 18
const DEFAULT_DREDGE_FEE_UNITS: int = 80000
const DEFAULT_MED_FEE_UNITS: int = 50000
const DEFAULT_LARGE_FEE_UNITS: int = 120000
const DEFAULT_DREDGE_DAYS: int = 30
const DEFAULT_MED_DAYS: int = 20
const DEFAULT_LARGE_DAYS: int = 40
const EXPECTED_CATALOG_COUNT: int = 7
const MAX_SIM_DAYS_WAIT: int = 120 # G26B 木材漲價後第 2 單約第 88 日料齊，留足 10 日工期與餘裕
const OVERLOAD_TARGET_UNITS: int = 130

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


func _make_fast_port_projects_config() -> Dictionary:
	var raw_cfg: Dictionary = {
		"schema_version": 1,
		"buy_order_priority_rank": 2,
		"buy_order_price_multiplier": "1.20",
		"buy_order_market_premium_multiplier": "1.08",
		"buy_order_escalation_grace_days": 10,
		"buy_order_escalation_step_days": 7,
		"buy_order_escalation_step_increment": "0.15",
		"buy_order_max_price_multiplier": "2.00",
		"projects": {
			"shipyard_to_medium": {
				"display_name_zh": "官辦船廠擴建（小→中）",
				"cash_fee": "1000",
				"build_days": 2,
				"required_current_shipyard_tier": "small",
				"target_shipyard_tier": "medium",
				"require_deep_harbor": false,
				"required_materials": {"timber": "1", "bricks": "2", "tools": "2"},
			},
			"harbor_dredge": {
				"display_name_zh": "港口航道疏浚（淺→深）",
				"cash_fee": "1000",
				"build_days": 2,
				"required_current_harbor_depth": "shallow",
				"target_harbor_depth": "deep",
				"required_materials": {"timber": "3", "bricks": "3", "tools": "3"},
			},
			"shipyard_to_large": {
				"display_name_zh": "官辦船廠擴建（中→大）",
				"cash_fee": "2000",
				"build_days": 2,
				"required_current_shipyard_tier": "medium",
				"target_shipyard_tier": "large",
				"require_deep_harbor": true,
				"required_materials": {"timber": "2", "bricks": "2", "tools": "2", "hemp": "2"},
			},
		},
	}
	var parsed: Dictionary = PortProjects.parse_config(raw_cfg)
	_assert_true(bool(parsed.get("ok", false)), "解析測試港務設定應成功")
	return parsed.get("config", {})


func _step_days(screen: Node, days: int, tag: String) -> void:
	var sess: GameSession = screen.call("get_session") as GameSession
	for _t in range(days * TICKS_PER_DAY):
		var sr: Dictionary = sess.step_tick()
		if not bool(sr.get("ok", false)):
			_assert_true(false, "%s step_tick 失敗: %s" % [tag, String(sr.get("error", ""))])
			return
	screen.call("refresh_ui")


func _find_project_row(projects: Array, project_type: String) -> Dictionary:
	for pr_v in projects:
		var pr: Dictionary = pr_v
		if String(pr.get("project_type", "")) == project_type:
			return pr
	return {}


func _find_catalog_row(rows: Array, ship_type_id: String) -> Dictionary:
	for rv in rows:
		var r: Dictionary = rv
		if String(r.get("ship_type_id", "")) == ship_type_id:
			return r
	return {}


func _buy_units_into_fleet(session: GameSession, port_id: String, fleet_id: String, good_id: String, units: int) -> int:
	var bought: int = 0
	for _i in range(units):
		var res: Dictionary = session.execute_market_channel_action(port_id, fleet_id, GameSession.CHANNEL_MARKET_SHIP, good_id, true, 1)
		if not bool(res.get("ok", false)):
			break
		bought += int(res.get("executed_units", 0))
	return bought


func _buy_units_into_wh(session: GameSession, port_id: String, good_id: String, units: int) -> int:
	var bought: int = 0
	for _i in range(units):
		var res: Dictionary = session.execute_market_channel_action(port_id, "", GameSession.CHANNEL_MARKET_WH, good_id, true, 1)
		if not bool(res.get("ok", false)):
			break
		bought += int(res.get("executed_units", 0))
	return bought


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

	# 1. 驗證真實 m7_port_projects.json 預設設定與五項紅線
	var def_sess := GameSession.new()
	var def_res: Dictionary = def_sess.start_new_game(TEST_SEED, {})
	_assert_true(bool(def_res.get("ok", false)), "預設港務設定開局應成功: %s" % String(def_res.get("error", "")))
	if bool(def_res.get("ok", false)):
		var def_proj_ui: Dictionary = def_sess.build_port_projects_ui_data("ningbo")
		var def_projs: Array = def_proj_ui.get("projects", []) as Array
		var m_scale: int = def_sess.money_scale()
		var q_scale: int = def_sess.qty_scale()
		var p_dr: Dictionary = _find_project_row(def_projs, PortProjects.TYPE_HARBOR_DREDGE)
		var p_md: Dictionary = _find_project_row(def_projs, PortProjects.TYPE_SHIPYARD_TO_MEDIUM)
		var p_lg: Dictionary = _find_project_row(def_projs, PortProjects.TYPE_SHIPYARD_TO_LARGE)
		_assert_eq_int(int(p_dr.get("cash_fee_raw", 0)), DEFAULT_DREDGE_FEE_UNITS * m_scale, "預設疏浚規費應為 80,000 兩")
		_assert_eq_int(int(p_md.get("cash_fee_raw", 0)), DEFAULT_MED_FEE_UNITS * m_scale, "預設小→中規費應為 50,000 兩")
		_assert_eq_int(int(p_lg.get("cash_fee_raw", 0)), DEFAULT_LARGE_FEE_UNITS * m_scale, "預設中→大規費應為 120,000 兩")
		_assert_eq_int(int(p_dr.get("build_days", 0)), DEFAULT_DREDGE_DAYS, "預設疏浚工期應為 30 天")
		_assert_eq_int(int(p_md.get("build_days", 0)), DEFAULT_MED_DAYS, "預設小→中工期應為 20 天")
		_assert_eq_int(int(p_lg.get("build_days", 0)), DEFAULT_LARGE_DAYS, "預設中→大工期應為 40 天")
		var dr_mats: Dictionary = {}
		for mr_v in (p_dr.get("materials", []) as Array):
			var mr: Dictionary = mr_v
			dr_mats[String(mr["good_id"])] = int(mr["required_raw"])
		_assert_eq_int(int(dr_mats.get("timber", 0)), 160 * q_scale, "預設疏浚木材需求應為 160")
		_assert_eq_int(int(dr_mats.get("bricks", 0)), 120 * q_scale, "預設疏浚磚瓦需求應為 120")
		_assert_eq_int(int(dr_mats.get("tools", 0)), 45 * q_scale, "預設疏浚工具需求應為 45")
		_assert_five_redlines(def_sess.world(), "預設 m7_port_projects.json 開局")
	def_sess = null

	# 2. 建立寧波母港＋鳥船＋充裕銀兩＋加速港務設定會話並載入 WorldMapScreen
	var fast_cfg: Dictionary = _make_fast_port_projects_config()
	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": "ningbo",
		"ship_type_id": "niaochuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "寧波海商號",
		"port_projects_config": fast_cfg,
	})
	_assert_true(bool(start_res.get("ok", false)), "寧波 UI 測試世界開局應成功: %s" % String(start_res.get("error", "")))
	UiRegistry.set_session(session)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		await _finish_and_quit(null)
		return
	var screen: Node = map_ps.instantiate()
	root.add_child(screen)
	await process_frame

	var popup: PortInfoPopup = screen.call("get_port_info_popup") as PortInfoPopup
	var sidebar: FleetSidebar = screen.call("get_fleet_sidebar") as FleetSidebar
	var map_canvas: SeaMapCanvas = screen.call("get_map_canvas") as SeaMapCanvas
	var city_view: CityInteriorView = screen.call("get_city_interior") as CityInteriorView
	var sy_modal: ShipyardModal = screen.call("get_shipyard_modal") as ShipyardModal
	var unopen_modal: PlaceholderModal = screen.call("get_placeholder_modal") as PlaceholderModal
	_assert_true(sy_modal != null, "WorldMapScreen 應已掛載 ShipyardModal")
	var fid: String = session.player_initial_fleet_id()

	# 3. 驗證三處快捷入口 ＋ Gate 1 幾何與符號衛生
	screen.call("open_port_info_popup", "ningbo")
	await process_frame
	var pop_ctrls: Dictionary = popup.get_controls()
	_assert_true(pop_ctrls.get("btn_open_shipyard") == null, "PortInfoPopup 已移除冗餘 BtnOpenShipyard 捷徑")
	_assert_true("小型船塢" in (pop_ctrls["shipyard_label"] as Label).text, "寧波開局浮窗船塢規格格應顯示小型船塢（actual=%s）" % (pop_ctrls["shipyard_label"] as Label).text)
	screen.call("close_port_info_popup")

	sidebar.select_fleet(fid, true)
	await process_frame
	var sb_ctrls: Dictionary = sidebar.get_controls()
	var btn_sb_sy: Button = sb_ctrls.get("btn_open_shipyard") as Button
	_assert_true(btn_sb_sy != null and btn_sb_sy.visible and not btn_sb_sy.disabled, "停泊中選中船隊右側欄 BtnSidebarShipyard 應可見且可按")
	btn_sb_sy.pressed.emit()
	await process_frame
	_assert_true(sy_modal.visible, "從 FleetSidebar 點擊造船塢應開啟 ShipyardModal")
	screen.call("close_active_modal")

	screen.call("enter_city_view", "ningbo")
	await process_frame
	var bldg_btns: Dictionary = city_view.get_building_buttons()
	var bldg_sy_btn: Node = bldg_btns.get("bldg_shipyard", null) as Node
	_assert_true(bldg_sy_btn != null, "城內景應有 bldg_shipyard 按鈕")
	if bldg_sy_btn != null:
		var sy_texts: String = ""
		var b_stack: Array = [bldg_sy_btn]
		while not b_stack.is_empty():
			var bn: Node = b_stack.pop_back()
			if bn is Label:
				sy_texts += " " + (bn as Label).text
			elif bn is Button:
				sy_texts += " " + (bn as Button).text + " " + (bn as Button).tooltip_text
			for bch in bn.get_children():
				b_stack.append(bch)
		_assert_true("造船港務" in sy_texts and not ("未開放" in sy_texts), "城內景 bldg_shipyard 副標應含造船港務且不再含未開放（actual=%s）" % sy_texts)
	city_view.activate_building("bldg_shipyard")
	await process_frame
	_assert_true(sy_modal.visible and not unopen_modal.visible, "城內景點擊造船塢應開啟 ShipyardModal 而非 PlaceholderModal")
	sy_modal.set_active_tab(ShipyardModal.TAB_FLEET_OPS)
	await process_frame
	_assert_modal_gate1(sy_modal.get_frame_panel(), sy_modal.get_root_vbox(), sy_modal, "ShipyardModal_Tab2")
	sy_modal.set_active_tab(ShipyardModal.TAB_PROJECTS)
	await process_frame
	_assert_modal_gate1(sy_modal.get_frame_panel(), sy_modal.get_root_vbox(), sy_modal, "ShipyardModal_Tab3")
	screen.call("return_to_seamap")
	await process_frame

	# 4. 分頁一：7 款可造船型、淺水/原產地資格檢查、下單預扣與撤單全額退款
	screen.call("open_shipyard_modal", "ningbo", fid, ShipyardModal.TAB_BUILD)
	await process_frame
	var ov_nb: Dictionary = sy_modal.last_overview_data()
	var cat_nb: Array = ov_nb.get("catalog_rows", []) as Array
	_assert_eq_int(cat_nb.size(), EXPECTED_CATALOG_COUNT, "造船目錄應動態列出全 7 款可造船型")
	_assert_true(_find_catalog_row(cat_nb, "lancaran").is_empty(), "不可造的蘭查蘭不應出現在造船目錄")
	for st_req in ["niaochuan", "shachuan", "fuchuan", "guangchuan", "galleon", "sekibune", "geobukseon"]:
		_assert_true(not _find_catalog_row(cat_nb, st_req).is_empty(), "目錄應包含船型 %s" % st_req)
	for deep_sid in ["fuchuan", "guangchuan", "galleon"]:
		var dr: Dictionary = _find_catalog_row(cat_nb, deep_sid)
		_assert_true(not bool(dr.get("eligible", true)), "淺水寧波應禁造深吃水船 %s" % deep_sid)
		_assert_true("淺水" in String(dr.get("block_reason", "")), "%s 應顯示淺水禁造中文原因" % deep_sid)
	var sk_nb: Dictionary = _find_catalog_row(cat_nb, "sekibune")
	_assert_true(not bool(sk_nb.get("eligible", true)) and ("長崎" in String(sk_nb.get("block_reason", "")) or "堺" in String(sk_nb.get("block_reason", ""))), "寧波關船應提示長崎/堺限制")
	var gb_nb: Dictionary = _find_catalog_row(cat_nb, "geobukseon")
	_assert_true(not bool(gb_nb.get("eligible", true)) and "釜山" in String(gb_nb.get("block_reason", "")), "寧波龜甲船應提示釜山限制")

	var cash_before_ord: int = session.player_silver_raw()
	var ord_tmp_res: Dictionary = sy_modal.order_ship("niaochuan")
	_assert_true(bool(ord_tmp_res.get("ok", false)), "寧波訂造鳥船應成功: %s" % String(ord_tmp_res.get("error", "")))
	var ord_tmp_id: String = String(ord_tmp_res.get("order_id", ""))
	_assert_true(session.player_silver_raw() < cash_before_ord, "下單訂造後應立即扣除預付銀兩")
	var can_res: Dictionary = sy_modal.cancel_order(ord_tmp_id)
	_assert_true(bool(can_res.get("ok", false)), "尚未動工前取消造船訂單應成功")
	_assert_eq_int(session.player_silver_raw(), cash_before_ord, "PENDING 取消訂單應 100%% 全額退款")

	var pf_sy: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(fid)
	var sy_prev_port: Variant = pf_sy.current_port_id if pf_sy != null else null
	if pf_sy != null:
		pf_sy._current_port_id = "nagasaki"
	screen.call("open_shipyard_modal", "nagasaki", "", ShipyardModal.TAB_BUILD)
	var ov_ng: Dictionary = sy_modal.last_overview_data()
	_assert_true(bool(_find_catalog_row(ov_ng.get("catalog_rows", []), "sekibune").get("eligible", false)), "長崎應可造日本關船")
	_assert_true(not bool(_find_catalog_row(ov_ng.get("catalog_rows", []), "geobukseon").get("eligible", true)), "長崎不可造朝鮮龜甲船")

	if pf_sy != null:
		pf_sy._current_port_id = "busan"
	screen.call("open_shipyard_modal", "busan", "", ShipyardModal.TAB_BUILD)
	var ov_bs: Dictionary = sy_modal.last_overview_data()
	_assert_true(bool(_find_catalog_row(ov_bs.get("catalog_rows", []), "geobukseon").get("eligible", false)), "釜山應可造朝鮮龜甲船")
	_assert_true(not bool(_find_catalog_row(ov_bs.get("catalog_rows", []), "sekibune").get("eligible", true)), "釜山不可造日本關船")
	if pf_sy != null:
		pf_sy._current_port_id = sy_prev_port

	# 5. 分頁三：寧波疏浚轉深（船艙＋商棧免稅投料＋急單徽章＋大海圖懸停標籤＋解鎖深水船與小→中→大）
	screen.call("open_shipyard_modal", "ningbo", fid, ShipyardModal.TAB_PROJECTS)
	await process_frame
	var pr_data0: Dictionary = sy_modal.last_projects_data()
	var pr_lg0: Dictionary = _find_project_row(pr_data0.get("projects", []), PortProjects.TYPE_SHIPYARD_TO_LARGE)
	_assert_eq_str(String(pr_lg0.get("status", "")), PortProjects.STATUS_LOCKED_PREREQ, "寧波開局中→大船廠應為前置鎖定")

	# 先購入足額疏浚建材（船艙 2/2/2 ＋ 商棧 1/1/1）
	_assert_eq_int(_buy_units_into_fleet(session, "ningbo", fid, "timber", 2), 2, "應成功購得 2 單位木材入船艙")
	_assert_eq_int(_buy_units_into_fleet(session, "ningbo", fid, "bricks", 2), 2, "應成功購得 2 單位磚瓦入船艙")
	_assert_eq_int(_buy_units_into_fleet(session, "ningbo", fid, "tools", 2), 2, "應成功購得 2 單位工具入船艙")
	_assert_eq_int(_buy_units_into_wh(session, "ningbo", "timber", 1), 1, "應成功購得 1 單位木材入商棧")
	_assert_eq_int(_buy_units_into_wh(session, "ningbo", "bricks", 1), 1, "應成功購得 1 單位磚瓦入商棧")
	_assert_eq_int(_buy_units_into_wh(session, "ningbo", "tools", 1), 1, "應成功購得 1 單位工具入商棧")
	sy_modal.refresh()

	# 兩步確認立項疏浚
	var ctrls_p3: Dictionary = sy_modal.get_controls()
	var btn_st_dr: Button = (ctrls_p3.get("project_start_buttons", {}) as Dictionary).get(PortProjects.TYPE_HARBOR_DREDGE) as Button
	_assert_true(btn_st_dr != null and not btn_st_dr.disabled, "疏浚工程應可立項")
	btn_st_dr.pressed.emit()
	await process_frame
	var ctrls_p3c: Dictionary = sy_modal.get_controls()
	var btn_cf_dr: Button = (ctrls_p3c.get("project_confirm_buttons", {}) as Dictionary).get(PortProjects.TYPE_HARBOR_DREDGE) as Button
	_assert_true(btn_cf_dr != null and btn_cf_dr.visible, "點擊捐資立項後應出現內嵌確認按鈕")
	btn_cf_dr.pressed.emit()
	await process_frame

	var pr_after_start: Dictionary = _find_project_row(sy_modal.last_projects_data().get("projects", []), PortProjects.TYPE_HARBOR_DREDGE)
	var dredge_pid: String = String(pr_after_start.get("project_id", ""))
	_assert_eq_str(String(pr_after_start.get("status", "")), PortProjects.STATUS_GATHERING_MATERIALS, "立項疏浚後應進入籌料期")
	_assert_true(map_canvas.has_urgent_badge("ningbo"), "立項掛出港務急單後海圖寧波應顯示急單徽章")

	# 雙軌免稅直投（先船艙 2/2/2、再商棧 1/1/1），確認銀兩 0 變動
	var cash_before_sup: int = session.player_silver_raw()
	var sup_fl_res: Dictionary = sy_modal.supply_project_from_fleet(dredge_pid, fid)
	_assert_true(bool(sup_fl_res.get("ok", false)), "船艙免稅投料應成功: %s" % String(sup_fl_res.get("error", "")))
	_assert_eq_int(session.player_silver_raw(), cash_before_sup, "船艙直接投料應免稅且不扣銀兩")
	var pr_mid_sup: Dictionary = _find_project_row(sy_modal.last_projects_data().get("projects", []), PortProjects.TYPE_HARBOR_DREDGE)
	_assert_eq_str(String(pr_mid_sup.get("status", "")), PortProjects.STATUS_GATHERING_MATERIALS, "船艙投 2/2/2 後應仍差 1/1/1 維持籌料中")

	var sup_wh_res: Dictionary = sy_modal.supply_project_from_warehouse(dredge_pid)
	_assert_true(bool(sup_wh_res.get("ok", false)), "商棧免稅投料應成功: %s" % String(sup_wh_res.get("error", "")))
	_assert_eq_int(session.player_silver_raw(), cash_before_sup, "商棧直接投料應免稅且不扣銀兩")
	var pr_full_sup: Dictionary = _find_project_row(sy_modal.last_projects_data().get("projects", []), PortProjects.TYPE_HARBOR_DREDGE)
	_assert_eq_str(String(pr_full_sup.get("status", "")), PortProjects.STATUS_BUILDING, "料齊後應自動進入施工倒數期")

	# 推進至疏浚完工（build_days = 2，共需約 2~3 個日結）
	for _d in range(5):
		_step_days(screen, 1, "等待疏浚竣工")
		var p_chk: Dictionary = _find_project_row(session.build_port_projects_ui_data("ningbo").get("projects", []), PortProjects.TYPE_HARBOR_DREDGE)
		if String(p_chk.get("status", "")) == PortProjects.STATUS_COMPLETED:
			break
	_assert_eq_str(session.city_harbor_depth("ningbo"), "deep", "疏浚竣工後寧波應永久成為深水良港")
	_assert_eq_str(String(map_canvas.get_port_hover_tags("ningbo").get("depth_text", "")), "深水", "海圖懸停標籤應即時更新為深水")
	screen.call("open_port_info_popup", "ningbo")
	_assert_true("深水港" in String((popup.get_controls()["depth_label"] as Label).text), "PortInfoPopup 應顯示深水港")
	screen.call("close_port_info_popup")

	sy_modal.set_active_tab(ShipyardModal.TAB_BUILD)
	sy_modal.open_modal("ningbo", fid, ShipyardModal.TAB_BUILD)
	var ov_nb_deep: Dictionary = sy_modal.last_overview_data()
	for deep_sid2 in ["fuchuan", "guangchuan", "galleon"]:
		_assert_true(bool(_find_catalog_row(ov_nb_deep.get("catalog_rows", []), deep_sid2).get("eligible", false)), "疏浚轉深後寧波應解鎖深水船 %s" % deep_sid2)

	# 啟動並完成「小→中船廠擴建」，驗證船台 2/訂單 3、PortInfoPopup 標籤與中→大解鎖
	sy_modal.set_active_tab(ShipyardModal.TAB_PROJECTS)
	var med_res: Dictionary = sy_modal.start_port_project_direct(PortProjects.TYPE_SHIPYARD_TO_MEDIUM)
	_assert_true(bool(med_res.get("ok", false)), "立項寧波小→中船廠擴建應成功: %s" % String(med_res.get("error", "")))
	var med_pid: String = String(med_res.get("project_id", ""))
	# 購足小→中餘料並直投以快速轉入施工
	_buy_units_into_wh(session, "ningbo", "timber", 1)
	_buy_units_into_wh(session, "ningbo", "bricks", 2)
	_buy_units_into_wh(session, "ningbo", "tools", 2)
	sy_modal.supply_project_from_warehouse(med_pid)
	for _d2 in range(12):
		_step_days(screen, 1, "等待小→中擴建")
		if String(session.build_port_projects_ui_data("ningbo").get("shipyard_tier", "")) == "medium":
			break
	var ov_med: Dictionary = session.build_shipyard_overview_data("ningbo")
	_assert_eq_str(String(ov_med.get("shipyard_tier", "")), "medium", "寧波船廠應已升至中型船塢")
	_assert_eq_int(int(ov_med.get("slipways", 0)), 2, "中型船塢應有 2 座船台")
	_assert_eq_int(int(ov_med.get("max_active_orders", 0)), 3, "中型船塢活躍訂單上限應為 3")
	screen.call("open_port_info_popup", "ningbo")
	_assert_true("中型船塢" in (popup.get_controls()["shipyard_label"] as Label).text, "PortInfoPopup 船塢規格格應更新為中型船塢")
	screen.call("close_port_info_popup")
	var pr_lg_unlocked: Dictionary = _find_project_row(session.build_port_projects_ui_data("ningbo").get("projects", []), PortProjects.TYPE_SHIPYARD_TO_LARGE)
	_assert_eq_str(String(pr_lg_unlocked.get("status", "")), PortProjects.STATUS_AVAILABLE, "深水＋中型船塢達成後中→大擴建應解鎖為可立項")

	# 6. 下單 2 艘鳥船 ＋ 出海自然損耗並驗證在航隱藏側欄按鈕 ＋ 進塢維修 ＋ 雙路徑領船 ＋ 拆/調/併艦 ＋ 溢出貨物平衡
	screen.call("open_shipyard_modal", "ningbo", fid, ShipyardModal.TAB_BUILD)
	var ord1_res: Dictionary = sy_modal.order_ship("niaochuan")
	var ord2_res: Dictionary = sy_modal.order_ship("niaochuan")
	_assert_true(bool(ord1_res.get("ok", false)) and bool(ord2_res.get("ok", false)), "寧波同時訂造 2 艘鳥船應成功")
	var oid1: String = String(ord1_res.get("order_id", ""))
	var oid2: String = String(ord2_res.get("order_id", ""))
	screen.call("close_active_modal")

	# 讓 player_fleet_1 短程航往月港再返寧波以累積真實船體損耗，並在航行途中驗證側欄造船塢按鈕隱藏
	var dep1: Dictionary = session.world().player_depart_fleet(fid, "yuegang")
	_assert_true(bool(dep1.get("ok", false)), "寧波出發往月港應成功: %s" % String(dep1.get("error", "")))
	sidebar.select_fleet(fid, true)
	await process_frame
	_assert_true(not (sidebar.get_controls()["btn_open_shipyard"] as Button).visible, "船隊航行中右側欄造船塢按鈕應隱藏")

	var fl_obj: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(fid)
	var returned_to_ningbo: bool = false
	var sent_back: bool = false
	for _d3 in range(MAX_SIM_DAYS_WAIT):
		_step_days(screen, 1, "等待往返航程與兩艘鳥船竣工")
		if fl_obj.status == Fleet.STATUS_DOCKED and String(fl_obj.current_port_id) == "yuegang" and not sent_back:
			var cur_t: int = session.world().current_tick()
			var ear_t: int = fl_obj.earliest_departure_tick(session.port_min_stay_ticks())
			if cur_t >= ear_t:
				var dep2: Dictionary = session.world().player_depart_fleet(fid, "ningbo")
				if bool(dep2.get("ok", false)):
					sent_back = true
		elif fl_obj.status == Fleet.STATUS_DOCKED and String(fl_obj.current_port_id) == "ningbo" and sent_back:
			returned_to_ningbo = true

		# 若造船買料慢，可在寧波停泊後嘗試補充市場木材加速；無論如何持續等到兩張訂單全數 READY
		var ov_cur: Dictionary = session.build_shipyard_overview_data("ningbo")
		var ready_cnt: int = 0
		for o_v in (ov_cur.get("player_orders", []) as Array):
			var od: Dictionary = o_v
			if String(od["order_id"]) == oid1 or String(od["order_id"]) == oid2:
				if bool(od.get("can_claim", false)):
					ready_cnt += 1
		if returned_to_ningbo and ready_cnt == 2:
			break

	_assert_true(returned_to_ningbo, "player_fleet_1 應已完成寧波⇄福州往返並返抵寧波")
	sidebar.select_fleet(fid, true)
	await process_frame
	_assert_true((sidebar.get_controls()["btn_open_shipyard"] as Button).visible, "返港停泊後右側欄造船塢按鈕應恢復顯示")

	var ov_ready: Dictionary = session.build_shipyard_overview_data("ningbo")
	for o_v2 in (ov_ready.get("player_orders", []) as Array):
		var od2: Dictionary = o_v2
		if String(od2["order_id"]) == oid1 or String(od2["order_id"]) == oid2:
			_assert_true(bool(od2.get("can_claim", false)), "造船訂單 %s 應已竣工待領（status=%s）" % [String(od2["order_id"]), String(od2.get("status", ""))])

	# 領船路徑 A：oid1 併入現有船隊 fid
	screen.call("open_shipyard_modal", "ningbo", fid, ShipyardModal.TAB_BUILD)
	await process_frame
	var clm1: Dictionary = sy_modal.claim_order(oid1, fid)
	_assert_true(bool(clm1.get("ok", false)), "併入現有船隊領船應成功: %s" % String(clm1.get("error", "")))
	_assert_eq_int(fl_obj.ships.size(), 2, "併隊領船後 player_fleet_1 應有 2 艘船")

	# 領船路徑 B：oid2 獨立組建新船隊 fid2
	var clm2: Dictionary = sy_modal.claim_order(oid2, null)
	_assert_true(bool(clm2.get("ok", false)), "獨立組建新船隊領船應成功: %s" % String(clm2.get("error", "")))
	var fid2: String = String(clm2.get("fleet_id", ""))
	_assert_true(not fid2.is_empty() and fid2 != fid, "獨立領船應產出新 fleet_id")
	_assert_eq_str(sidebar.selected_fleet_id(), fid2, "獨立領船後右側欄應自動同步選中新船隊")

	# 分頁二：進塢修復往返航行累積之真實船體損耗，再推進完成修復
	sidebar.select_fleet(fid, true)
	sy_modal.set_active_tab(ShipyardModal.TAB_FLEET_OPS)
	await process_frame
	var ops_pre_rep: Dictionary = sy_modal.last_ops_data()
	var sel_pre_rep: Dictionary = ops_pre_rep.get("selected_fleet", {}) as Dictionary
	var r_spec_pre: Dictionary = sel_pre_rep.get("repair_spec", {}) as Dictionary
	_assert_true(bool(r_spec_pre.get("enabled", false)), "往返航行損耗後船塢進塢修復按鈕應可按（label=%s）" % String(r_spec_pre.get("label", "")))
	var rep_res: Dictionary = sy_modal.repair_selected_fleet()
	_assert_true(bool(rep_res.get("ok", false)), "分頁二啟動進塢修船應成功: %s" % String(rep_res.get("error", "")))
	_step_days(screen, 2, "等待進塢修復完成")
	sy_modal.refresh()
	var ops_post_rep: Dictionary = sy_modal.last_ops_data()
	_assert_true(not bool((ops_post_rep.get("selected_fleet", {}) as Dictionary).get("is_repairing", true)), "推進 2 天後船隊應已完成維修")

	# 測試拆艦（含超載溢出貨物自動平衡）＋ 直接調撥單艦 ＋ 兩隊整併（原隊退役進會計 retired_fleets）
	# 在 2 艘鳥船的 fid（總艙容 200）買入實際佔艙超過單艦 100 格上限的貨物（目標 >= 115 格）
	var cfg: Dictionary = session.world().config()
	var per_sp: Variant = cfg.get("per_good_cargo_spaces", null)
	var def_sp: Variant = cfg.get("default_good_cargo_space", [1, 1])
	var target_sp: Array = BigFrac.from_int(115)
	for gid_try in ["hemp", "tea", "rice", "salt", "timber", "bricks", "tools", "iron", "coal", "cotton", "raw_silk", "silk", "porcelain", "tung_oil", "lacquerware", "sugar", "medicinal_herbs", "copper"]:
		while BigFrac.cmp(fl_obj.cargo_hold.used_cargo_space_big(per_sp, def_sp), target_sp) < 0:
			var bought_u: int = _buy_units_into_fleet(session, "ningbo", fid, String(gid_try), 10)
			if bought_u <= 0:
				break
	var used_sp_bf: Array = fl_obj.cargo_hold.used_cargo_space_big(per_sp, def_sp)
	_assert_true(BigFrac.cmp(used_sp_bf, BigFrac.from_int(105)) > 0, "測試拆艦與調艦溢出平衡需先載滿 > 105 格艙容（actual=%s）" % session.format_frac_decimal(used_sp_bf, 1))

	sy_modal.refresh()
	var split_ship_id: String = String((fl_obj.ships[1] as Dictionary)["ship_id"])
	var sp_res: Dictionary = sy_modal.split_ship(fid, split_ship_id)
	_assert_true(bool(sp_res.get("ok", false)), "拆出第 2 艘船並自動平衡溢出貨物應成功: %s" % String(sp_res.get("error", "")))
	var fid3: String = String(sp_res.get("new_fleet_id", ""))
	_assert_true(not fid3.is_empty(), "拆艦後應產出新船隊 fid3")
	var fl3: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(fid3)
	_assert_true(fl3 != null and fl3.cargo_hold.has_active_cargo(), "拆艦時溢出貨物應自動撥入新船隊 fid3")

	# 推進 1 天讓 fid3 累積真實水手薪資，再整併回 fid 驗證 retired_fleet_bucket_of 歸檔
	_step_days(screen, 1, "累積 fid3 一日水手薪資再整併")
	var mg_res: Dictionary = sy_modal.merge_fleets(fid3, fid)
	_assert_true(bool(mg_res.get("ok", false)), "整併 fid3 回 fid 應成功: %s" % String(mg_res.get("error", "")))
	_assert_eq_int(fl_obj.ships.size(), 2, "整併後 fid 應恢復 2 艘船")
	_assert_true(session.world().fleet_registry().get_fleet(fid3) == null, "整併退役後 fid3 須已自註冊表移除")
	var ret_bucket = session.world().accounting_engine().retired_fleet_bucket_of(session.player_account_ref())
	_assert_true(ret_bucket != null and ret_bucket.has_any_activity(), "整併退役後 fid3 須已歸檔至會計 retired_fleet_bucket_of")
	var acct_rpt: Dictionary = session.build_accounting_report_data()
	var found_retired_row: bool = false
	for pr_v in (acct_rpt.get("player_ledger", {}).get("rows", []) as Array):
		if String((pr_v as Dictionary).get("row_kind", "")) == "retired_fleets":
			found_retired_row = true
	_assert_true(found_retired_row, "帳房報表 player_ledger 應顯示已重組歸檔船隊列")

	# 再直接調撥單艦：從超載邊緣 2 艘的 fid 直接將 1 艘調入 fid2（自動帶走溢出貨物），不產生第三隊編號
	if fl_obj == null or fl_obj.ships.size() < 2:
		_assert_true(false, "直接調撥單艦前置失敗：fid 船數不足 2 艘")
		for f_msg in _failures:
			printerr("[FAIL] %s" % f_msg)
		quit(1)
		return
	var tr_ship_id: String = String((fl_obj.ships[1] as Dictionary)["ship_id"])
	var tr_res: Dictionary = sy_modal.transfer_ship(fid, fid2, tr_ship_id)
	_assert_true(bool(tr_res.get("ok", false)), "同港直接調撥單艦至 fid2 應成功: %s" % String(tr_res.get("error", "")))
	var fl2: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(fid2)
	_assert_eq_int(fl_obj.ships.size(), 1, "直接調撥後 fid 應餘 1 艘")
	if fl2 == null:
		_assert_true(false, "直接調撥後目標船隊 fid2 不存在（fid2=%s）" % fid2)
		for f_msg in _failures:
			printerr("[FAIL] %s" % f_msg)
		quit(1)
		return
	_assert_eq_int(fl2.ships.size(), 2, "直接調撥後 fid2 應增為 2 艘")
	_assert_true(fl2.cargo_hold.has_active_cargo(), "直接調撥單艦應自動平衡溢出貨物至目標船隊 fid2")

	screen.call("close_active_modal")
	_assert_five_redlines(session.world(), "Batch 2 造船＋疏浚＋擴建＋領船＋修船＋拆調併閉環")

	# 7. SaveSlotManager 隔離目錄存讀檔續跑 24 ticks 與五大紅線
	var sav_r: Dictionary = save_mgr.save_to_slot(session, "slot_01", "寧波船塢驗收檔", {"view_mode": "seamap"})
	_assert_true(bool(sav_r.get("ok", false)), "SaveSlotManager 寫入 slot_01 應成功: %s" % String(sav_r.get("error", "")))
	var loaded_sess := GameSession.new()
	var load_r: Dictionary = save_mgr.load_from_slot(loaded_sess, "slot_01")
	_assert_true(bool(load_r.get("ok", false)), "SaveSlotManager 讀取 slot_01 應成功: %s" % String(load_r.get("error", "")))
	_assert_true(loaded_sess != null and loaded_sess.is_ready(), "讀檔後會話應就緒")
	if loaded_sess != null and loaded_sess.is_ready():
		_assert_eq_str(loaded_sess.city_harbor_depth("ningbo"), "deep", "讀檔後寧波仍應維持深水良港")
		_assert_eq_str(String(loaded_sess.build_shipyard_overview_data("ningbo").get("shipyard_tier", "")), "medium", "讀檔後寧波仍應維持中型船塢")
		for _t2 in range(TICKS_PER_DAY):
			var lr: Dictionary = loaded_sess.step_tick()
			_assert_true(bool(lr.get("ok", false)), "讀檔續跑 24 ticks 不可出錯: %s" % String(lr.get("error", "")))
		_assert_five_redlines(loaded_sess.world(), "存讀檔續跑 24 ticks")

	# 先釋放前段寧波驗收主畫面，避免雙 WorldMapScreen 同時駐留樹上
	screen.call("close_active_modal")
	screen.call("close_port_info_popup")
	if screen.get_parent() == root:
		root.remove_child(screen)
	screen.free()
	screen = null
	await process_frame

	# 8. 開發者測試司（` 鍵面板：50,000 開局門檻對照、焦點保護、兩度 +100 萬合規注資、+1 日快進、slot_02 存讀檔 0 raw）
	await _run_dev_console_panel_tests(save_mgr, map_ps)

	await _finish_and_quit(null)


func _run_dev_console_panel_tests(save_mgr: SaveSlotManager, map_ps: PackedScene) -> void:
	var dev_sess := GameSession.new()
	var dev_start: Dictionary = dev_sess.start_new_game(TEST_SEED, {
		"home_port_id": "ningbo",
		"ship_type_id": "niaochuan",
		"starting_cash": "50000",
		"player_display_name": "寧波測試商號",
	})
	_assert_true(bool(dev_start.get("ok", false)), "Section 8 預設港務＋50,000兩開局應成功: %s" % String(dev_start.get("error", "")))
	_assert_true(dev_sess.is_dev_console_allowed(), "非 template_release 執行環境應允許開發者測試司")
	dev_sess.set_sim_speed(0)
	UiRegistry.set_session(dev_sess)

	var dev_screen: Node = map_ps.instantiate()
	root.add_child(dev_screen)
	await process_frame

	var dev_panel: DevConsolePanel = dev_screen.call("get_dev_console_panel") as DevConsolePanel
	_assert_true(dev_panel != null and not dev_panel.visible, "DevConsolePanel 初始應掛載且預設隱藏")

	# 開啟船塢分頁三驗證 50,000 兩尚不足以啟動寧波疏浚（須 80,000 兩）
	var sy2: ShipyardModal = dev_screen.call("get_shipyard_modal") as ShipyardModal
	dev_screen.call("open_shipyard_modal", "ningbo", dev_sess.player_initial_fleet_id(), ShipyardModal.TAB_PROJECTS)
	await process_frame
	var pre_dredge: Dictionary = _find_project_row(sy2.last_projects_data().get("projects", []), PortProjects.TYPE_HARBOR_DREDGE)
	_assert_true(not bool(pre_dredge.get("can_start", true)), "50,000 兩開局時寧波疏浚應因資金不足禁用")

	# 按下反引號 ` 應於開放彈窗上方呼出 DevConsolePanel
	var ev_open := InputEventKey.new()
	ev_open.keycode = KEY_QUOTELEFT
	ev_open.physical_keycode = KEY_QUOTELEFT
	ev_open.unicode = 0x60
	ev_open.pressed = true
	dev_screen._unhandled_input(ev_open)
	await process_frame
	_assert_true(dev_panel != null and dev_panel.visible, "按下反引號 ` 應呼出 DevConsolePanel")
	if dev_panel != null:
		var pr: Rect2 = dev_panel.get_global_rect()
		_assert_true(absf(pr.position.x - 20.0) <= 1.5 and absf(pr.position.y - 76.0) <= 1.5, "DevConsolePanel 座標應位於 (20, 76)")
		_assert_true(absf(pr.size.x - 360.0) <= 1.5, "DevConsolePanel 寬度應為 360（actual=%.1f）" % pr.size.x)
		_assert_modal_hygiene(dev_panel, "DevConsolePanel")

	# 輸入框取得焦點時按 ` 不可誤觸開關
	var guard_edit := LineEdit.new()
	guard_edit.name = "DevGuardFocusEdit"
	dev_screen.add_child(guard_edit)
	guard_edit.grab_focus()
	await process_frame
	var ev_guard := InputEventKey.new()
	ev_guard.keycode = KEY_QUOTELEFT
	ev_guard.physical_keycode = KEY_QUOTELEFT
	ev_guard.unicode = 0x60
	ev_guard.pressed = true
	dev_screen._unhandled_input(ev_guard)
	await process_frame
	_assert_true(dev_panel.visible, "LineEdit 聚焦時按 ` 應被防呆攔截且維持顯示")
	guard_edit.release_focus()
	dev_screen.remove_child(guard_edit)
	guard_edit.free()
	await process_frame

	# 連續點擊兩次 +1,000,000 兩股東注資 -> 應達 2,050,000 兩、解鎖疏浚且五大紅線 0 raw
	var m_scale: int = dev_sess.money_scale()
	var btn_grant: Button = dev_panel.get_grant_button()
	_assert_true(btn_grant != null and not btn_grant.disabled, "股東注資按鈕應可按")
	btn_grant.pressed.emit()
	await process_frame
	btn_grant.pressed.emit()
	await process_frame
	_assert_eq_int(dev_sess.player_silver_raw(), 2050000 * m_scale, "連續兩次 +100 萬注資後庫銀應為 2,050,000 兩")
	_assert_five_redlines(dev_sess.world(), "開發者兩度 +100 萬注資")

	var post_dredge: Dictionary = _find_project_row(dev_sess.build_port_projects_ui_data("ningbo").get("projects", []), PortProjects.TYPE_HARBOR_DREDGE)
	_assert_true(bool(post_dredge.get("can_start", false)), "注資至 2,050,000 兩後寧波疏浚應解鎖為可立項")
	var sy_dredge_row: Dictionary = _find_project_row(sy2.last_projects_data().get("projects", []), PortProjects.TYPE_HARBOR_DREDGE)
	_assert_true(bool(sy_dredge_row.get("can_start", false)), "注資後已開啟的 ShipyardModal 亦應同步刷新解鎖狀態")

	# 驗證帳房總帳顯示更新後股東本金基準與 0 調節誤差
	dev_screen.call("open_accounting_modal", 0)
	await process_frame
	var acc_m: AccountingModal = dev_screen.call("get_accounting_modal") as AccountingModal
	_assert_true(acc_m != null and acc_m.visible, "應可開啟帳房視窗驗證注資後總帳")
	var dev_acct_rpt: Dictionary = dev_sess.build_accounting_report_data()
	var dev_pl: Dictionary = dev_acct_rpt.get("player_ledger", {}) as Dictionary
	_assert_eq_int(int(dev_pl.get("opening_cash_raw", -1)), 2050000 * m_scale, "帳房期初股東本金基準應同步為 2,050,000 兩")
	_assert_eq_int(int(dev_pl.get("cash_recon_diff_raw", -1)), 0, "注資後帳房現金調節差額應維持 0 raw")

	# 點擊 +1 日 (24h) 按鈕，驗證時序推進與帳房/測試面板聯動更新
	var btn_step1: Button = dev_panel.get_step_short_button()
	_assert_true(btn_step1 != null and not btn_step1.disabled, "+1 日按鈕應可按")
	var tick_before_step: int = dev_sess.world().current_tick()
	var day_before_step: int = dev_sess.world().current_day()
	btn_step1.pressed.emit()
	await process_frame
	_assert_eq_int(dev_sess.world().current_tick(), tick_before_step + TICKS_PER_DAY, "+1 日後世界 tick 應精確推進 24")
	_assert_eq_int(dev_sess.world().current_day(), day_before_step + 1, "+1 日後世界天數應精確推進 1")
	_assert_five_redlines(dev_sess.world(), "開發者測試司 +1 日快進")

	# 存檔至隔離 slot_02，讀入新會話續跑 24 ticks，驗證期初基準、庫銀與五大紅線全 0 raw
	var pre_save_cash_raw: int = dev_sess.player_silver_raw()
	var pre_save_st: Dictionary = dev_sess.build_dev_console_status()
	_assert_eq_int(int(pre_save_st.get("opening_silver_raw", 0)), 2050000 * m_scale, "存檔前開發者狀態開局股東本金基準應為 2,050,000 兩")
	var sv2_res: Dictionary = save_mgr.save_to_slot(dev_sess, "slot_02", "開發者注資快進測試檔", {"view_mode": "seamap"})
	_assert_true(bool(sv2_res.get("ok", false)), "注資後寫入 slot_02 應成功: %s" % String(sv2_res.get("error", "")))

	var loaded_dev := GameSession.new()
	var ld2_res: Dictionary = save_mgr.load_from_slot(loaded_dev, "slot_02")
	_assert_true(bool(ld2_res.get("ok", false)), "注資後讀取 slot_02 應成功: %s" % String(ld2_res.get("error", "")))
	if bool(ld2_res.get("ok", false)) and loaded_dev.is_ready():
		loaded_dev.set_sim_speed(0)
		_assert_eq_int(loaded_dev.player_silver_raw(), pre_save_cash_raw, "讀檔後玩家庫銀應精確保留")
		var post_load_st: Dictionary = loaded_dev.build_dev_console_status()
		_assert_eq_int(int(post_load_st.get("opening_silver_raw", 0)), 2050000 * m_scale, "讀檔後股東本金基準應保留為 2,050,000 兩")
		var tick_after_load: int = loaded_dev.world().current_tick()
		for _t3 in range(TICKS_PER_DAY):
			var lr2: Dictionary = loaded_dev.step_tick()
			_assert_true(bool(lr2.get("ok", false)), "注資存檔續跑 24 ticks 不可出錯: %s" % String(lr2.get("error", "")))
		_assert_eq_int(loaded_dev.world().current_tick(), tick_after_load + TICKS_PER_DAY, "讀檔續跑後 tick 應精確推進 24")
		_assert_five_redlines(loaded_dev.world(), "注資存檔讀入續跑 24 ticks")

	# 測試輸入法截獲 keycode=KEY_NONE 但 physical_keycode=KEY_QUOTELEFT 關閉面板
	var ev_ime_close := InputEventKey.new()
	ev_ime_close.keycode = KEY_NONE
	ev_ime_close.physical_keycode = KEY_QUOTELEFT
	ev_ime_close.unicode = 0x60
	ev_ime_close.pressed = true
	dev_screen._unhandled_input(ev_ime_close)
	await process_frame
	_assert_true(not dev_panel.visible, "再次按下實體反引號鍵應收合 DevConsolePanel")

	dev_screen.call("close_active_modal")
	dev_screen.call("close_port_info_popup")
	if dev_screen.get_parent() == root:
		root.remove_child(dev_screen)
	dev_screen.free()
	UiRegistry.set_session(null)


func _assert_modal_hygiene(target_root: Node, tag: String) -> void:
	var dev_tag_a: String = "[" + "接口" + "]"
	var dev_tag_b: String = "TO" + "DO"
	var dev_tag_c: String = "De" + "bug"
	var stack: Array = [target_root]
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
		printerr("[G7A-Batch2-UI-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] M7-1 Batch 2（造船塢三分頁、三處捷徑、7款船型、寧波疏浚轉深與小→中→大解鎖、雙路徑領船、拆調併與溢出貨物平衡、反引號開發者測試司＋200萬注資與存讀檔 0 raw）全數通過")
	quit(0)
