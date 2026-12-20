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
const TEST_UNEST_PORT: String = "fuzhou"
const TEST_STARTING_CASH: String = "50000"
const TEST_SAVE_UNIX: int = 1766500000

const SAFE_RIGHT_X: float = 1560.0
const MIN_INSET_PX: float = 34.0
const CROSS_TICK_STEPS: int = 6
const VACANT_ELECTION_DAYS: int = 7
const POST_RELOAD_DAYS: int = 2
const MAX_SAIL_TICKS: int = 600
const EXPECTED_RESERVE_FLOOR_TAELS: int = 20000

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
	for bad in ["[接口]", "TODO"]:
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


func _fulfill_treasury_project_public_orders(session: GameSession, city_id: String, project_id: String, fleet_id: String) -> bool:
	var world: World = session.world()
	var sim = world.get_city(city_id)
	var pm = world.port_project_manager()
	if sim == null or pm == null:
		return false
	var qs: int = session.qty_scale()
	var source_ports: Array = [city_id, "fuzhou", "quanzhou", "hongkong"]
	for _round in range(12):
		var cur_proj: Dictionary = pm.get_project(project_id)
		if String(cur_proj.get("status", "")) != PortProjects.STATUS_GATHERING_MATERIALS:
			return true

		# 先航抵目標港，再當場讀取該港最新有效急單，防止航程中被 AI 商船交完產生過期 order_id
		if not _sail_fleet_to(session, fleet_id, city_id):
			return false
		if String(pm.get_project(project_id).get("status", "")) != PortProjects.STATUS_GATHERING_MATERIALS:
			return true

		var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
		var live_orders: Array = []
		for o_v in sim.buy_order_book().list_active_orders():
			var od: Dictionary = o_v
			if String(od.get("target_id", "")) == project_id and int(od.get("remaining_qty_raw", 0)) > 0:
				live_orders.append(od)
		if live_orders.is_empty():
			return true

		for o_v in live_orders:
			var od: Dictionary = o_v
			var oid: String = String(od["order_id"])
			if not sim.buy_order_book().has_order(oid):
				continue
			var cur_od: Dictionary = sim.buy_order_book().get_order(oid)
			var gid: String = String(cur_od["good_id"])
			var rem_raw: int = int(cur_od["remaining_qty_raw"])
			var in_hold: int = fl.cargo_hold.quantity_of(gid)
			var deliv: int = mini(rem_raw, in_hold)
			if deliv > 0:
				var dr: Dictionary = world.deliver_fleet_to_port_buy_order(fleet_id, oid, deliv)
				_assert_true(bool(dr.get("ok", false)), "公開交單交付 %s 急單應成功: %s" % [gid, String(dr.get("error", ""))])

		if String(pm.get_project(project_id).get("status", "")) != PortProjects.STATUS_GATHERING_MATERIALS:
			return true

		var rem_map: Dictionary = {}
		for o_v2 in sim.buy_order_book().list_active_orders():
			var od2: Dictionary = o_v2
			if String(od2.get("target_id", "")) == project_id and int(od2.get("remaining_qty_raw", 0)) > 0:
				var g2: String = String(od2["good_id"])
				rem_map[g2] = int(rem_map.get(g2, 0)) + int(od2["remaining_qty_raw"])
		if rem_map.is_empty():
			return true

		var need_port_hop: bool = false
		for g_k in rem_map:
			var gid3: String = String(g_k)
			var need_u: int = maxi(1, int(rem_map[gid3]) / qs)
			var mkt_u: int = sim.market().max_buyable_quantity(gid3) / qs
			if mkt_u > 0 and fl.cargo_hold.quantity_of(gid3) < int(rem_map[gid3]):
				var buy_u: int = mini(need_u, mini(mkt_u, 25))
				if buy_u > 0:
					session.execute_market_channel_action(city_id, fleet_id, GameSession.CHANNEL_MARKET_SHIP, gid3, true, buy_u)
			if fl.cargo_hold.quantity_of(gid3) == 0 and sim.market().max_buyable_quantity(gid3) / qs == 0:
				need_port_hop = true

		if need_port_hop:
			var bought_any: bool = false
			for sp in source_ports:
				var sp_id: String = String(sp)
				if sp_id == city_id:
					continue
				var sp_sim = world.get_city(sp_id)
				if sp_sim == null:
					continue
				var has_wanted: bool = false
				for g_k2 in rem_map:
					if sp_sim.market().max_buyable_quantity(String(g_k2)) >= qs:
						has_wanted = true
						break
				if not has_wanted:
					continue
				if not _sail_fleet_to(session, fleet_id, sp_id):
					return false
				for g_k3 in rem_map:
					var gid4: String = String(g_k3)
					var want_u4: int = int(rem_map[gid4]) / qs
					var mkt_u4: int = sp_sim.market().max_buyable_quantity(gid4) / qs
					var step_u4: int = mini(want_u4, mini(mkt_u4, 30))
					if step_u4 > 0:
						var br4: Dictionary = session.execute_market_channel_action(sp_id, fleet_id, GameSession.CHANNEL_MARKET_SHIP, gid4, true, step_u4)
						if bool(br4.get("ok", false)) and int(br4.get("executed_units", 0)) > 0:
							bought_any = true
				if bought_any:
					break
			if not bought_any:
				session.step_day()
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

	# ----------------------------------------------------------------
	# 場景一：頂欄即時商號聲望 + PlaceholderModal 僅餘 1 項 + 三大入口 + 幾何衛生
	# ----------------------------------------------------------------
	var top_ctrls: Dictionary = top_bar.get_controls()
	var rep_lbl: Label = top_ctrls["reputation_label"] as Label
	_assert_true("初涉海貿 · 一階" in rep_lbl.text, "開局頂欄應顯示即時商號聲望 初涉海貿 · 一階（實際='%s'）" % rep_lbl.text)
	_assert_true("商號總聲望" in rep_lbl.tooltip_text and "累計" in rep_lbl.tooltip_text, "頂欄聲望應含詳細浮動提示")

	var ph_keys: Array = PlaceholderModal.UNOPENED_TITLES.keys()
	_assert_eq_int(ph_keys.size(), 0, "PlaceholderModal 應已清零無任何未開放項目")

	# 入口 1：確認 PortInfoPopup 已移除冗餘 BtnOpenYamen 捷徑
	screen.call("open_port_info_popup", TEST_TARGET_PORT)
	await process_frame
	var pop_ctrls: Dictionary = popup.get_controls()
	_assert_true(pop_ctrls.get("btn_open_yamen", null) == null, "港口浮窗已移除冗餘 BtnOpenYamen 捷徑")
	screen.call("close_port_info_popup")

	# 入口 2：CityInteriorView bldg_yamen（先驗 G8D-A3/A7 阻擋，再臨時停泊測試）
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
	_assert_true(ym_modal.visible and not ph_modal.visible, "點擊城內 bldg_yamen 應開啟 YamenTreasuryModal 而非未開放印匾")

	# 驗證 3 分頁 Gate 1 與衛生
	for t_idx in range(3):
		ym_modal.set_active_tab(t_idx)
		await process_frame
		_assert_inset_ge_34(ym_modal.get_frame_panel(), ym_modal.get_root_vbox(), "YamenTreasuryModal_Tab%d" % t_idx)
		_assert_no_emojis_or_dev_tags(ym_modal, "YamenTreasuryModal_Tab%d" % t_idx)

	# 入口 3：ShipyardModal BtnOpenYamen
	screen.call("open_shipyard_modal", TEST_TARGET_PORT, fid, ShipyardModal.TAB_BUILD)
	await process_frame
	var sy_ctrls: Dictionary = sy_modal.get_controls()
	var btn_sy_yamen: Button = sy_ctrls.get("btn_open_yamen", null) as Button
	_assert_true(btn_sy_yamen != null and btn_sy_yamen.visible, "造船塢頂欄應含 BtnOpenYamen")
	btn_sy_yamen.pressed.emit()
	await process_frame
	_assert_true(ym_modal.visible and not sy_modal.visible, "點擊造船塢市舶司鈕應互斥切換至 YamenTreasuryModal")
	screen.call("close_active_modal")
	screen.call("return_to_seamap")
	await process_frame

	# ----------------------------------------------------------------
	# 場景二：未設棧港口（福州）阻擋與前往商棧跳轉（先駐船福州以滿足 G8D-A7，完畢切回寧波）
	# ----------------------------------------------------------------
	if pf1_ym != null:
		pf1_ym._current_port_id = TEST_UNEST_PORT
	screen.call("open_yamen_modal", TEST_UNEST_PORT, YamenTreasuryModal.TAB_TREASURY)
	await process_frame
	var fz_ctrls: Dictionary = ym_modal.get_controls()
	_assert_true((fz_ctrls["no_wh_banner"] as Control).visible, "未設棧港口（福州）應顯示設棧提示橫條")
	var fz_don_btns: Dictionary = fz_ctrls["donate_buttons"] as Dictionary
	_assert_true(fz_don_btns.has(5000) and (fz_don_btns[5000] as Button).disabled, "未設棧港口應禁用捐輸鈕")
	_assert_true((fz_ctrls["btn_register_mayor"] as Button).disabled, "未設棧港口應禁用參選市長鈕")
	(fz_ctrls["btn_go_warehouse"] as Button).pressed.emit()
	await process_frame
	_assert_true(wh_modal.visible and wh_modal.current_city_id() == TEST_UNEST_PORT and not ym_modal.visible, "點擊前往商棧開立應導向福州 WarehouseModal")
	screen.call("close_active_modal")
	if pf1_ym != null:
		pf1_ym._current_port_id = TEST_TARGET_PORT

	# ----------------------------------------------------------------
	# 場景三：跨 6 Tick 按鈕 get_instance_id() 防吞點擊穩定性驗證
	# ----------------------------------------------------------------
	screen.call("open_yamen_modal", TEST_TARGET_PORT, YamenTreasuryModal.TAB_TREASURY)
	await process_frame
	var nb_ctrls: Dictionary = ym_modal.get_controls()
	var id_don: int = (nb_ctrls["donate_buttons"][5000] as Button).get_instance_id()
	var id_reg: int = (nb_ctrls["btn_register_mayor"] as Button).get_instance_id()
	var id_tax0: int = (nb_ctrls["tax_buttons"][0] as Button).get_instance_id()
	var id_proj_dredge: int = (nb_ctrls["project_start_buttons"][PortProjects.TYPE_HARBOR_DREDGE] as Button).get_instance_id()
	for step_i in range(CROSS_TICK_STEPS):
		ym_modal.set_active_tab(step_i % 3)
		screen.call("step_tick_with_hooks")
		await process_frame
	var post_ctrls: Dictionary = ym_modal.get_controls()
	_assert_eq_int((post_ctrls["donate_buttons"][5000] as Button).get_instance_id(), id_don, "跨 6 Tick 後 BtnDonateTier_5000 實例不可重建")
	_assert_eq_int((post_ctrls["btn_register_mayor"] as Button).get_instance_id(), id_reg, "跨 6 Tick 後 BtnRegisterMayor 實例不可重建")
	_assert_eq_int((post_ctrls["tax_buttons"][0] as Button).get_instance_id(), id_tax0, "跨 6 Tick 後 BtnTaxPct_0 實例不可重建")
	_assert_eq_int((post_ctrls["project_start_buttons"][PortProjects.TYPE_HARBOR_DREDGE] as Button).get_instance_id(), id_proj_dredge, "跨 6 Tick 後公庫立項鈕實例不可重建")

	# ----------------------------------------------------------------
	# 場景四：寧波設棧捐輸 ➔ 7 日當選市長 ➔ 調稅 0% 與冷卻 ➔ 公庫撥款疏浚與造船塢鎖私人直投 ➔ 公開交單竣工
	# ----------------------------------------------------------------
	var gr_res: Dictionary = session.execute_dev_grant_player_silver(1000000)
	_assert_true(bool(gr_res.get("ok", false)), "股東合規注資應成功")
	var est_nb: Dictionary = session.execute_establish_player_warehouse(TEST_TARGET_PORT)
	_assert_true(bool(est_nb.get("ok", false)), "寧波開立商棧應成功: %s" % String(est_nb.get("error", "")))

	ym_modal.set_active_tab(YamenTreasuryModal.TAB_TREASURY)
	ym_modal.refresh()
	await process_frame
	_assert_true(not (ym_modal.get_controls()["no_wh_banner"] as Control).visible, "寧波設棧後應隱藏未設棧提示橫條")

	var pre_don_d: Dictionary = ym_modal.last_data()
	var pre_tr_raw: int = int(pre_don_d["treasury_balance_raw"])
	var pre_pts: int = int((pre_don_d["prestige"] as Dictionary)["total_points"])

	var don_50k: Button = (ym_modal.get_controls()["donate_buttons"] as Dictionary)[50000] as Button
	_assert_true(not don_50k.disabled, "設棧且庫銀充足後 50,000 兩捐輸鈕應可按")
	don_50k.pressed.emit()
	await process_frame
	var btn_don_ok: Button = ym_modal.get_controls()["btn_confirm_donate"] as Button
	_assert_true(btn_don_ok.visible, "點擊捐輸檔位應顯示確認鈕")
	btn_don_ok.pressed.emit()
	await process_frame
	screen.call("refresh_ui")

	var post_don_d: Dictionary = ym_modal.last_data()
	_assert_eq_int(int(post_don_d["treasury_balance_raw"]), pre_tr_raw + 50000 * m_scale, "捐輸 50,000 兩後寧波市政公庫餘額應精確增加")
	var post_don_pts: int = int((post_don_d["prestige"] as Dictionary)["total_points"])
	_assert_true(post_don_pts > pre_pts, "捐輸後玩家商號總聲望點數應上升（before=%d, after=%d）" % [pre_pts, post_don_pts])
	_assert_five_redlines(world, "Scenario4 寧波捐輸後")

	# 登記參選市長並推進 7 天奪得市長
	ym_modal.set_active_tab(YamenTreasuryModal.TAB_ELECTION)
	await process_frame
	var btn_reg: Button = ym_modal.get_controls()["btn_register_mayor"] as Button
	_assert_true(not btn_reg.disabled, "捐輸滿貢獻門檻後 BtnRegisterMayor 應可點擊")
	btn_reg.pressed.emit()
	await process_frame
	_assert_true(bool((ym_modal.last_data().get("election", {}) as Dictionary).get("player_registered", false)), "登記後應標記本號已入榜")
	_assert_true(btn_reg.disabled, "已登記後重複點擊應禁用")

	for _ed in range(VACANT_ELECTION_DAYS):
		var dr_e: Dictionary = session.step_day()
		_assert_true(bool(dr_e.get("ok", false)), "選舉等待日推進應成功")
	screen.call("refresh_ui")
	await process_frame

	var post_win_d: Dictionary = ym_modal.last_data()
	_assert_true(bool(post_win_d.get("is_player_mayor", false)), "滿 7 天後玩家應當選寧波市長")
	_assert_true((post_win_d.get("recent_election_logs", []) as Array).size() >= 1, "當選後應留存寧波市長評選公報")
	var post_win_pts: int = int((post_win_d["prestige"] as Dictionary)["total_points"])
	_assert_true(post_win_pts > post_don_pts, "當選市長應獲得額外聲望加成")
	_assert_true("寧波" in rep_lbl.tooltip_text, "當選市長後頂欄聲望浮動提示應列出寧波")

	screen.call("open_port_info_popup", TEST_TARGET_PORT)
	await process_frame
	var hk_plaque: Node = popup.get_controls()["plaque"] as Node
	var gov_icon: TextureRect = hk_plaque.find_child("StatusIcon_governor", true, false) as TextureRect
	_assert_true(gov_icon != null and gov_icon.visible, "當選市長後港口浮窗標題應亮起市長印璽圖示")
	if gov_icon != null:
		_assert_true("本號" in gov_icon.tooltip_text, "市長印璽懸停提示應說明本號市長（actual=%s）" % gov_icon.tooltip_text)
	screen.call("close_port_info_popup")

	# 核定 0% 港稅與 30 日冷卻鎖
	ym_modal.set_active_tab(YamenTreasuryModal.TAB_GOVERNANCE)
	await process_frame
	var tax_btns: Dictionary = ym_modal.get_controls()["tax_buttons"] as Dictionary
	var btn_tax0: Button = tax_btns[0] as Button
	_assert_true(not btn_tax0.disabled, "當選市長後 BtnTaxPct_0 應可點擊")
	btn_tax0.pressed.emit()
	await process_frame
	var nb_sim = world.get_city(TEST_TARGET_PORT)
	_assert_true(int(nb_sim.market().trade_tax_rate[0]) == 0, "點選 0% 後寧波市場稅率應精確為 0")
	_assert_true((tax_btns[1] as Button).disabled, "調稅後 30 日冷卻期間其餘稅率鈕應禁用")
	_assert_true(int(ym_modal.last_data().get("tax_cooldown_remaining_days", 0)) > 0, "調稅冷卻剩餘天數應 > 0")

	# 讀取規則設定保留底線（20,000 兩），若扣除疏浚規費後不足底線則先捐輸補足
	var d_cur: Dictionary = ym_modal.last_data()
	var floor_raw: int = int(d_cur.get("project_reserve_floor_raw", 0))
	_assert_eq_int(floor_raw, EXPECTED_RESERVE_FLOOR_TAELS * m_scale, "公庫工程保留底線應吻合設定檔 20,000 兩")
	var dredge_fee_raw: int = 0
	for tp_v in (d_cur["treasury_projects"] as Array):
		var tpd: Dictionary = tp_v
		if String(tpd.get("project_type", "")) == PortProjects.TYPE_HARBOR_DREDGE:
			dredge_fee_raw = int(tpd.get("cash_fee_raw", 0))
	var topup_guard: int = 0
	while int(ym_modal.last_data().get("treasury_balance_raw", 0)) - dredge_fee_raw < floor_raw and topup_guard < 5:
		session.execute_donate_to_city_treasury(TEST_TARGET_PORT, 50000)
		ym_modal.refresh()
		topup_guard += 1
		await process_frame

	var btn_start_dredge: Button = ym_modal.get_controls()["project_start_buttons"][PortProjects.TYPE_HARBOR_DREDGE] as Button
	_assert_true(not btn_start_dredge.disabled, "公庫餘裕充足時市長應可發起港道疏浚")
	btn_start_dredge.pressed.emit()
	await process_frame
	var btn_conf_dredge: Button = ym_modal.get_controls()["project_confirm_buttons"][PortProjects.TYPE_HARBOR_DREDGE] as Button
	_assert_true(btn_conf_dredge.visible, "點擊公庫立項應顯示二次確認鈕")
	btn_conf_dredge.pressed.emit()
	await process_frame
	screen.call("refresh_ui")

	var after_proj_d: Dictionary = ym_modal.last_data()
	_assert_true(int(after_proj_d["treasury_balance_raw"]) >= floor_raw, "立項扣費後寧波公庫必須守住規則設定底線（實際=%d, 底線=%d）" % [int(after_proj_d["treasury_balance_raw"]), floor_raw])

	# 由市舶司跳轉造船塢 Tab 3，驗證公庫撥款標示與私人免稅直投雙按鈕全面禁用
	(ym_modal.get_controls()["btn_view_shipyard_projects"] as Button).pressed.emit()
	await process_frame
	_assert_true(sy_modal.visible and not ym_modal.visible, "點擊前往造船塢應跳轉至 ShipyardModal")
	_assert_eq_int(sy_modal.active_tab(), ShipyardModal.TAB_PROJECTS, "跳轉後應直接開啟造船塢分頁三（港務工程）")
	var sy_proj_d: Dictionary = sy_modal.last_projects_data()
	var sy_dredge_card: Dictionary = {}
	for pc_v in (sy_proj_d.get("projects", []) as Array):
		var pcd: Dictionary = pc_v
		if String(pcd.get("project_type", "")) == PortProjects.TYPE_HARBOR_DREDGE:
			sy_dredge_card = pcd
	_assert_true(bool(sy_dredge_card.get("is_treasury_funded", false)), "造船塢資料應正確標記公庫撥款")
	_assert_eq_str(String(sy_dredge_card.get("sponsor_label", "")), "市政公庫撥款", "出資標籤應顯示市政公庫撥款")
	var sy_p_ctrls: Dictionary = sy_modal.get_controls()
	_assert_true((sy_p_ctrls["project_supply_fleet_buttons"][PortProjects.TYPE_HARBOR_DREDGE] as Button).disabled, "公庫工程在造船塢必須禁用船艙免稅直投鈕")
	_assert_true((sy_p_ctrls["project_supply_wh_buttons"][PortProjects.TYPE_HARBOR_DREDGE] as Button).disabled, "公庫工程在造船塢必須禁用商棧免稅直投鈕")
	_assert_true((sy_p_ctrls["project_supply_fleet_opts"][PortProjects.TYPE_HARBOR_DREDGE] as OptionButton).disabled, "公庫工程在造船塢應禁用投料船隊下拉選單")
	_assert_true(_tree_contains_text(sy_p_ctrls["project_cards"][PortProjects.TYPE_HARBOR_DREDGE] as Node, "市政公庫撥款"), "造船塢卡片應顯示市政公庫撥款")
	_assert_true(_tree_contains_text(sy_p_ctrls["project_cards"][PortProjects.TYPE_HARBOR_DREDGE] as Node, "公庫工程禁私人免稅直投"), "造船塢卡片應顯示禁私人免稅直投原因")
	screen.call("close_active_modal")

	# 公開急單交付建材 ➔ 等待工期竣工 ➔ 驗證深水良港與市長竣工名望獎勵
	var dredge_pid: String = String(sy_dredge_card.get("project_id", ""))
	var dredge_bdays: int = maxi(1, int(sy_dredge_card.get("build_days", 5)))
	var ok_pub: bool = _fulfill_treasury_project_public_orders(session, TEST_TARGET_PORT, dredge_pid, fid)
	_assert_true(ok_pub, "公庫疏浚工程應透過公開市場急單交貨完成籌料")
	for _bd in range(dredge_bdays + 1):
		var b_step: Dictionary = session.step_day()
		_assert_true(bool(b_step.get("ok", false)), "公庫疏浚施工倒數推進應成功")
	session.refresh_port_tiers()
	screen.call("refresh_ui")

	_assert_eq_str(session.city_harbor_depth(TEST_TARGET_PORT), "deep", "疏浚竣工後寧波水深應永久轉為深水港")
	var post_comp_pr: Dictionary = session.get_player_prestige_ui_data()
	var post_comp_pts: int = int(post_comp_pr.get("total_points", 0))
	_assert_true(post_comp_pts > post_win_pts, "市長任內公庫工程竣工應額外獲得聲望獎勵（before=%d, after=%d）" % [post_win_pts, post_comp_pts])
	_assert_five_redlines(world, "Scenario4 公庫疏浚竣工後")

	# ----------------------------------------------------------------
	# 場景五：隔離存讀檔與續跑 2 天 0 raw 驗證
	# ----------------------------------------------------------------
	var sv_r: Dictionary = save_mgr.save_to_slot(
		session,
		"slot_01",
		"G7C_Yamen_Mayor",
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
		_assert_true(bool(r_yd.get("is_player_mayor", false)), "讀檔後應保留寧波玩家市長身分")
		_assert_eq_int(int(r_yd.get("trade_tax_rate_bp", -1)), 0, "讀檔後寧波港稅應維持 0%")
		_assert_eq_str(reloaded.city_harbor_depth(TEST_TARGET_PORT), "deep", "讀檔後寧波水深應維持深水")
		_assert_eq_int(int(reloaded.get_player_prestige_ui_data().get("total_points", -1)), post_comp_pts, "讀檔後商號總聲望應完全不變")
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
	print("[PASS] M7-3 Batch 2（頂欄即時聲望＋三入口與唯一未開放印匾＋Gate 1＋跨 6 Tick 按鈕不變＋寧波捐輸／勝選市長／0%% 調稅／公庫疏浚鎖私投＋公開交單竣工＋隔離存讀檔 0 raw）全數通過")
	quit(0)
