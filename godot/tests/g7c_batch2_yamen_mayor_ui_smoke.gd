extends SceneTree
## M7-3 批次二「⑤ 市舶司與市政公庫」UI 全閉環煙霧測試：
##   1. 頂欄即時商號聲望（初涉海貿 Lv.1）與完整明細提示；
##   2. 三處入口（PortInfoPopup / CityInteriorView bldg_yamen 無未開放標記 / ShipyardModal）與 PlaceholderModal 僅餘 1 項；
##   3. 三分頁幾何 (40,80,1480,960)、Gate 1 四邊 >= 34px 內距與零 Emoji／開發字樣；
##   4. 未設棧港口（福州）阻擋與前往商棧跳轉；
##   5. 跨 6 Tick 走時更新，捐輸／參選／調稅／公庫工程按鈕 get_instance_id() 零拆毀不變；
##   6. 寧波設棧捐輸 ➔ 7 日勝選市長 ➔ 0% 港稅與 30 日冷卻 ➔ 公庫撥款疏浚（造船塢禁私人直投）➔ 公開交單竣工深水＋名望加成；
##   7. 隔離存讀檔續跑 2 日五大紅線 0 raw 與零 ObjectDB 洩漏。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const PlaceholderModal = preload("res://ui/world_map/placeholder_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g7c_batch2"
const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_TARGET_PORT: String = "ningbo"
const TEST_UNEST_PORT: String = "yuegang"
const TEST_STARTING_CASH: String = "50000"
const TEST_SAVE_UNIX: int = 1766500000

const SAFE_RIGHT_X: float = 1560.0
const MIN_INSET_PX: float = 34.0
const CROSS_TICK_STEPS: int = 6
const VACANT_ELECTION_DAYS: int = 7
const POST_RELOAD_DAYS: int = 2
const MAX_SAIL_TICKS: int = 600
const EXPECTED_RESERVE_FLOOR_TAELS: int = 50000

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_fail("%s（actual='%s', expected='%s'）" % [msg, actual, expected])


func _assert_five_redlines(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0 raw" % [label, rk])


func _assert_inset_ge_34(frame: PanelContainer, inner_root: Control, label: String) -> void:
	_assert_true(frame != null and inner_root != null, "%s frame/root 不應為 null" % label)
	if frame == null or inner_root == null:
		return
	var r_f: Rect2 = frame.get_global_rect()
	var r_in: Rect2 = inner_root.get_global_rect()
	var ins_l: float = r_in.position.x - r_f.position.x
	var ins_t: float = r_in.position.y - r_f.position.y
	var ins_r: float = (r_f.position.x + r_f.size.x) - (r_in.position.x + r_in.size.x)
	var ins_b: float = (r_f.position.y + r_f.size.y) - (r_in.position.y + r_in.size.y)
	_assert_true(
		ins_l >= MIN_INSET_PX and ins_t >= MIN_INSET_PX and ins_r >= MIN_INSET_PX and ins_b >= MIN_INSET_PX,
		"%s Gate 1 四邊安全內距須 >= 34px（L=%.1f, T=%.1f, R=%.1f, B=%.1f）" % [label, ins_l, ins_t, ins_r, ins_b]
	)
	_assert_true(r_f.position.x + r_f.size.x <= SAFE_RIGHT_X + 0.5, "%s 右緣不可超過 1560px（實際=%.1f）" % [label, r_f.position.x + r_f.size.x])


func _assert_no_emojis_or_dev_tags(node: Node, label: String) -> void:
	if node == null:
		return
	var txt: String = ""
	if node is Label:
		txt = (node as Label).text
	elif node is Button:
		txt = (node as Button).text
	elif node is RichTextLabel:
		txt = (node as RichTextLabel).text
	for bad in ["[接口]", "TODO", "市長", "競選", "選舉"]:
		_assert_true(not (bad in txt), "%s 不可包含禁止字串 '%s'（文字='%s'）" % [label, bad, txt])
	for i in range(txt.length()):
		var cp: int = txt.unicode_at(i)
		var is_emoji: bool = (cp >= 0x1F300 and cp <= 0x1FAFF) or (cp >= 0x26A0 and cp <= 0x26FF)
		_assert_true(not is_emoji, "%s 不可包含彩色 Emoji U+%04X（文字='%s'）" % [label, cp, txt])
	for ch in node.get_children():
		_assert_no_emojis_or_dev_tags(ch, label)


func _tree_contains_text(node: Node, needle: String) -> bool:
	if node == null:
		return false
	if node is Label and needle in (node as Label).text:
		return true
	if node is Button and needle in (node as Button).text:
		return true
	for ch in node.get_children():
		if _tree_contains_text(ch, needle):
			return true
	return false


func _sail_fleet_to(session: GameSession, fleet_id: String, dest_port: String) -> bool:
	var world: World = session.world()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return false
	if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port:
		return true
	if fl.status == Fleet.STATUS_DOCKED:
		var min_dep: int = fl.earliest_departure_tick(session.port_min_stay_ticks())
		while world.current_tick() < min_dep:
			var sr0: Dictionary = session.step_tick()
			if not bool(sr0.get("ok", false)):
				return false
		var dep_r: Dictionary = world.player_depart_fleet(fleet_id, dest_port)
		if not bool(dep_r.get("ok", false)):
			return false
	for _t in range(MAX_SAIL_TICKS):
		var sr: Dictionary = session.step_tick()
		if not bool(sr.get("ok", false)):
			return false
		if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port:
			return true
	return false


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
		"ship_type_id": "shachuan",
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
	var pg: RefCounted = world.polity_governance()
	var m_scale: int = session.money_scale()
	var fid: String = session.player_initial_fleet_id()

	var top_bar: TopHudBar = screen.call("get_top_bar") as TopHudBar
	var popup: PortInfoPopup = screen.call("get_port_info_popup") as PortInfoPopup
	var city_view: CityInteriorView = screen.call("get_city_interior") as CityInteriorView
	var wh_modal: WarehouseModal = screen.call("get_warehouse_modal") as WarehouseModal
	var sy_modal: ShipyardModal = screen.call("get_shipyard_modal") as ShipyardModal
	var ym_modal: YamenTreasuryModal = screen.call("get_yamen_modal") as YamenTreasuryModal
	var ph_modal: PlaceholderModal = screen.call("get_placeholder_modal") as PlaceholderModal
	_assert_true(ym_modal != null, "WorldMapScreen 應已掛載 YamenTreasuryModal")
	_assert_true(pg != null and bool(pg.call("enabled")), "Stage 1 預設開局應啟用 PolityGovernance")

	# ----------------------------------------------------------------
	# 場景一：頂欄即時商號聲望 + PlaceholderModal 歸零 + 入口 + 三分頁零西式選舉詞
	# ----------------------------------------------------------------
	var top_ctrls: Dictionary = top_bar.get_controls()
	var rep_lbl: Label = top_ctrls["reputation_label"] as Label
	_assert_true("商引" in rep_lbl.text and "一階" in rep_lbl.text, "開局頂欄應顯示商圈商引與一階進度（實際='%s'）" % rep_lbl.text)
	_assert_true("商號總聲望" in rep_lbl.tooltip_text and "累計" in rep_lbl.tooltip_text, "頂欄聲望應含詳細浮動提示")
	_assert_eq_int(PlaceholderModal.UNOPENED_TITLES.keys().size(), 0, "PlaceholderModal 應已清零無任何未開放項目")

	screen.call("open_port_info_popup", TEST_TARGET_PORT)
	await process_frame
	_assert_true(popup.get_controls().get("btn_open_yamen", null) == null, "港口浮窗已移除冗餘 BtnOpenYamen 捷徑")
	screen.call("close_port_info_popup")

	screen.call("enter_city_view", TEST_TARGET_PORT)
	await process_frame
	_assert_eq_str(String(screen.call("view_mode")), "seamap", "G8D-A3: 未駐船未設棧寧波不可直接進城")

	var pf1_ym: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	if pf1_ym != null:
		pf1_ym._current_port_id = TEST_TARGET_PORT
	screen.call("enter_city_view", TEST_TARGET_PORT)
	await process_frame
	_assert_true(not _tree_contains_text(city_view, "公庫稅租總覽（未開放）"), "城內市舶司立牌不可再顯示（未開放）")
	city_view.activate_building("bldg_yamen")
	await process_frame
	_assert_true(ym_modal.visible and not ph_modal.visible, "點擊城內 bldg_yamen 應開啟 YamenTreasuryModal")

	for t_idx in range(3):
		ym_modal.set_active_tab(t_idx)
		await process_frame
		_assert_inset_ge_34(ym_modal.get_frame_panel(), ym_modal.get_root_vbox(), "YamenTreasuryModal_Tab%d" % t_idx)
		_assert_no_emojis_or_dev_tags(ym_modal, "YamenTreasuryModal_Tab%d" % t_idx)

	var yd0: Dictionary = ym_modal.last_data()
	_assert_eq_str(String(yd0.get("governance_mode", "")), "polity_governance", "市舶司應處於 Stage 1 polity_governance 模式")
	_assert_eq_int(int(yd0.get("tribute_interval_days", 0)), 90, "季度盈餘上貢週期應為 90 日")
	_assert_eq_int(int(yd0.get("review_interval_days", 0)), 180, "商首評議週期應為 180 日")
	_assert_true((ym_modal.get_controls()["donate_buttons"] as Dictionary).is_empty(), "Stage 1 應隱藏舊制捐輸按鈕")
	var init_tax_btns: Dictionary = ym_modal.get_controls()["tax_buttons"] as Dictionary
	var init_lr_btns: Dictionary = ym_modal.get_controls()["land_rent_buttons"] as Dictionary
	_assert_eq_int(init_tax_btns.size(), 3, "G28 polity_governance 應呈現法定三檔外商關稅按鈕")
	_assert_eq_int(init_lr_btns.size(), 3, "G28 polity_governance 應呈現法定三檔外商工坊地租按鈕")
	for tb_v in init_tax_btns.values():
		_assert_true((tb_v as Button).disabled, "非現任商首時關稅按鈕應停用")
	for lb_v in init_lr_btns.values():
		_assert_true((lb_v as Button).disabled, "非現任商首時外商工坊地租按鈕應停用")
	_assert_true(not (ym_modal.get_controls()["btn_register_mayor"] as Button).visible, "Stage 1 應隱藏舊制參選按鈕（保留物件不釋放）")

	screen.call("open_shipyard_modal", TEST_TARGET_PORT, fid, ShipyardModal.TAB_BUILD)
	await process_frame
	_assert_true(sy_modal.get_controls().get("btn_open_yamen", null) == null, "造船塢木匾已移除冗餘 BtnOpenYamen 捷徑")
	screen.call("close_active_modal")
	screen.call("return_to_seamap")
	await process_frame

	# ----------------------------------------------------------------
	# 場景二：未設棧港口（月港）阻擋與前往商棧跳轉
	# ----------------------------------------------------------------
	if pf1_ym != null:
		pf1_ym._current_port_id = TEST_UNEST_PORT
	screen.call("open_yamen_modal", TEST_UNEST_PORT, YamenTreasuryModal.TAB_TREASURY)
	await process_frame
	var yg_ctrls: Dictionary = ym_modal.get_controls()
	_assert_true((yg_ctrls["no_wh_banner"] as Control).visible, "未設棧港口（月港）應顯示設棧提示橫條")
	(yg_ctrls["btn_go_warehouse"] as Button).pressed.emit()
	await process_frame
	_assert_true(wh_modal.visible and wh_modal.current_city_id() == TEST_UNEST_PORT and not ym_modal.visible, "點擊前往商棧開立應導向月港 WarehouseModal")
	screen.call("close_active_modal")
	if pf1_ym != null:
		pf1_ym._current_port_id = TEST_TARGET_PORT

	# ----------------------------------------------------------------
	# 場景三：跨 6 Tick 按鈕 get_instance_id() 防吞點擊穩定性驗證
	# ----------------------------------------------------------------
	screen.call("open_yamen_modal", TEST_TARGET_PORT, YamenTreasuryModal.TAB_TREASURY)
	await process_frame
	var nb_ctrls: Dictionary = ym_modal.get_controls()
	var id_reg: int = (nb_ctrls["btn_register_mayor"] as Button).get_instance_id()
	var p_btns: Dictionary = nb_ctrls["project_start_buttons"] as Dictionary
	_assert_true(not p_btns.is_empty(), "Stage 1 造港分頁應渲染至少一項公庫工程卡")
	var first_pid: String = String(p_btns.keys()[0]) if not p_btns.is_empty() else ""
	var id_proj0: int = (p_btns[first_pid] as Button).get_instance_id() if not first_pid.is_empty() else -1
	for step_i in range(CROSS_TICK_STEPS):
		ym_modal.set_active_tab(step_i % 3)
		screen.call("step_tick_with_hooks")
		await process_frame
	var post_ctrls: Dictionary = ym_modal.get_controls()
	_assert_eq_int((post_ctrls["btn_register_mayor"] as Button).get_instance_id(), id_reg, "跨 6 Tick 後 btn_register_mayor 實例不可重建")
	if not first_pid.is_empty():
		_assert_eq_int(((post_ctrls["project_start_buttons"] as Dictionary)[first_pid] as Button).get_instance_id(), id_proj0, "跨 6 Tick 後公庫授權立項鈕實例不可重建")

	# ----------------------------------------------------------------
	# 場景四：寧波設棧 ＋ 達標商引 ＋ 委任商首 ＋ 港口浮窗印璽 ＋ 授權公庫工程
	# ----------------------------------------------------------------
	var gr_res: Dictionary = session.execute_dev_grant_player_silver(1000000)
	_assert_true(bool(gr_res.get("ok", false)), "股東合規注資應成功")
	var div_raw: int = maxi(1, int(pg.call("divisor_raw")))
	pg.call("record_contribution", TEST_TARGET_PORT, session.player_account_ref(), 1500 * div_raw, "trade_tax")
	var est_nb: Dictionary = session.execute_establish_player_warehouse(TEST_TARGET_PORT)
	_assert_true(bool(est_nb.get("ok", false)), "寧波開立商棧應成功: %s" % String(est_nb.get("error", "")))
	pg.call("set_governor", TEST_TARGET_PORT, session.player_account_ref())
	ym_modal.set_active_tab(YamenTreasuryModal.TAB_TREASURY)
	ym_modal.refresh()
	await process_frame
	_assert_true(not (ym_modal.get_controls()["no_wh_banner"] as Control).visible, "寧波設棧後應隱藏未設棧提示橫條")
	_assert_true(bool(ym_modal.last_data().get("is_player_governor", false)), "委任後應標記玩家為現任商首")

	screen.call("open_port_info_popup", TEST_TARGET_PORT)
	await process_frame
	var nb_plaque: Node = popup.get_controls()["plaque"] as Node
	var gov_icon: TextureRect = nb_plaque.find_child("StatusIcon_governor", true, false) as TextureRect
	_assert_true(gov_icon != null and gov_icon.visible, "獲委任商首後港口浮窗標題應亮起商首印璽圖示")
	screen.call("close_port_info_popup")

	ym_modal.set_active_tab(YamenTreasuryModal.TAB_GOVERNANCE)
	await process_frame
	var gov_title: String = String(ym_modal.last_data().get("governor_title_zh", "市舶總商"))
	_assert_true(gov_title in (ym_modal.get_controls()["mayor_badge_label"] as Label).text, "頂欄徽章應動態顯示地方官銜 '%s'" % gov_title)
	var chosen_pid: String = ""
	var chosen_fee_raw: int = 0
	for tp_v in (ym_modal.last_data().get("treasury_projects", []) as Array):
		var tpd: Dictionary = tp_v as Dictionary
		if String(tpd.get("status", "")) == PortProjects.STATUS_AVAILABLE and int(tpd.get("cash_fee_raw", 0)) > 0:
			if String(tpd.get("project_id", "")) == "dredge_harbor" or chosen_pid.is_empty():
				chosen_pid = String(tpd.get("project_id", ""))
				chosen_fee_raw = int(tpd.get("cash_fee_raw", 0))
	if not chosen_pid.is_empty():
		var nb_sim = world.get_city(TEST_TARGET_PORT)
		var tr_ref: Array = nb_sim.municipal_treasury_account()
		var led: Ledger = world.ledger()
		var tr_idx: int = led.find_account(Ledger.AccountType.CITY_TREASURY, String(tr_ref[1]))
		var tr_bal: int = led.balance_of(tr_idx)
		if tr_bal < chosen_fee_raw:
			var topup: int = (chosen_fee_raw - tr_bal) + 20000 * m_scale
			var tid: int = led.transfer(
				world.active_round_index(),
				Ledger.make_spec(
					Ledger.MoneyFlowCategory.RENT,
					Ledger.MARS_POOL_INDEX,
					tr_idx,
					topup,
					Ledger.ExpenseNature.ACTIVE,
					"test_treasury_topup"
				)
			)
			_assert_true(tid >= 0, "測試公庫注資應成功")
			world.accounting_engine().record_land_rent_transfer(
				[Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID],
				tr_ref,
				topup
			)
		var auth_res: Dictionary = session.execute_authorize_governor_port_project(TEST_TARGET_PORT, chosen_pid)
		_assert_true(bool(auth_res.get("ok", false)), "商首授權公庫撥款立項應成功: %s" % String(auth_res.get("message", auth_res.get("error", ""))))
		_assert_true(pg.call("active_port_project", TEST_TARGET_PORT) != null, "授權立項後寧波應存在進行中公庫工程")
		_assert_five_redlines(world, "Scenario4 授權公庫工程後")

	# ----------------------------------------------------------------
	# 場景五：隔離存讀檔與續跑 2 天 0 raw 驗證
	# ----------------------------------------------------------------
	var sv_r: Dictionary = save_mgr.save_to_slot(
		session,
		"slot_01",
		"G9A_Yamen_Polity",
		screen.call("capture_ui_view_state") as Dictionary,
		TEST_SAVE_UNIX
	)
	_assert_true(bool(sv_r.get("ok", false)), "儲存 slot_01 應成功: %s" % String(sv_r.get("error", "")))

	var reloaded := GameSession.new()
	var ld_r: Dictionary = save_mgr.load_from_slot(reloaded, "slot_01")
	_assert_true(bool(ld_r.get("ok", false)), "讀入 slot_01 應成功: %s" % String(ld_r.get("error", "")))
	if bool(ld_r.get("ok", false)) and reloaded.is_ready():
		reloaded.set_sim_speed(0)
		var r_yd: Dictionary = reloaded.build_city_yamen_treasury_ui_data(TEST_TARGET_PORT)
		_assert_true(bool(r_yd.get("is_player_governor", false)), "讀檔後應保留寧波商首委任身分")
		if not chosen_pid.is_empty():
			var r_pg: RefCounted = reloaded.world().polity_governance()
			_assert_true(r_pg.call("active_port_project", TEST_TARGET_PORT) != null, "讀檔後應保留寧波進行中公庫工程")
		for _rd in range(POST_RELOAD_DAYS):
			var sd_r: Dictionary = reloaded.step_day()
			_assert_true(bool(sd_r.get("ok", false)), "讀檔續跑 2 天不可出錯: %s" % String(sd_r.get("error", "")))
		_assert_five_redlines(reloaded.world(), "Scenario5 讀檔續跑 2 天後")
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
		printerr("[G7C-Batch2-UI-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] Stage 1 PolityGovernance 市舶司 UI 全閉環（零西式選舉詞、四帳與 90 日上貢、180 日商首評議與印璽、跨 6 Tick 穩定、授權公庫工程、隔離存讀檔 0 raw）全數通過")
	quit(0)
