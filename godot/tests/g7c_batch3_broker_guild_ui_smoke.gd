extends SceneTree
## M7-3 批次三「⑦ 牙行與商會情報」UI 全閉環煙霧測試：
##   1. PlaceholderModal 未開放印匾正式歸零（0 個），CityInteriorView 全建築開放；
##   2. 三處入口（TopHudBar.BtnBrokerGuild / MarketTradeModal.BtnOpenBrokerGuild / CityInteriorView bldg_broker）；
##   3. 三分頁幾何 (40,80,1480,960)、右緣 <= 1560px、Gate 1 四邊 >= 34px 內距與零 Emoji／開發字樣；
##   4. 跨 6 Tick 走時刷新防吞點擊：所有下拉選單與按鈕 get_instance_id() 完全不變；
##   5. 3A 真實 F2 情報鮮度：母港（香港）顯示「即時」、未駐點外港（福州）非「即時」，開立商棧後立轉「即時」；
##   6. 立項港務疏浚工程產生急單後，分頁二即時列出活躍急單；
##   7. 分頁三快捷跳轉至 WarehouseModal 與 YamenTreasuryModal，五大紅線與 WorldSave 均為 0 raw。

const PortProjects = preload("res://core/world/port_projects.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const BrokerGuildModal = preload("res://ui/world_map/broker_guild_modal.gd")
const PlaceholderModal = preload("res://ui/world_map/placeholder_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_OUTER_PORT: String = "fuzhou"
const TEST_STARTING_CASH: String = "50000"

const SAFE_RIGHT_X: float = 1560.0
const MIN_INSET_PX: float = 34.0
const CROSS_TICK_STEPS: int = 6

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
		absf(r_f.position.x - 40.0) <= 1.0 and absf(r_f.position.y - 80.0) <= 1.0 and absf(r_f.size.x - 1480.0) <= 1.0 and absf(r_f.size.y - 960.0) <= 1.0,
		"%s 幾何應為 (40,80,1480,960)（實際=%.1f,%.1f,%.1f,%.1f）" % [label, r_f.position.x, r_f.position.y, r_f.size.x, r_f.size.y]
	)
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
	if not txt.is_empty():
		for banned in ["[接口]", "TODO", "Debug"]:
			if banned in txt:
				_fail("%s 含禁用開發字樣 '%s': '%s'" % [label, banned, txt])
		for idx in range(txt.length()):
			var cp: int = txt.unicode_at(idx)
			if (cp >= 0x1F300 and cp <= 0x1FAFF) or (cp >= 0x26A0 and cp <= 0x26FF):
				_fail("%s 含禁用彩色 Emoji U+%X: '%s'" % [label, cp, txt])
	for ch in node.get_children():
		_assert_no_emojis_or_dev_tags(ch, label)


func _find_row_by_city(rows: Array, city_id: String) -> Dictionary:
	for r_v in rows:
		var r: Dictionary = r_v
		if String(r.get("city_id", "")) == city_id:
			return r
	return {}


func _find_row_index_by_city(rows: Array, city_id: String) -> int:
	for idx in range(rows.size()):
		if String((rows[idx] as Dictionary).get("city_id", "")) == city_id:
			return idx
	return -1


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	var session := GameSession.new()
	var init_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "測試商號",
	})
	_assert_true(bool(init_res.get("ok", false)), "開局初始化應成功: %s" % String(init_res.get("error", "")))
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var scn: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen: Control = scn.instantiate() as Control
	root.add_child(screen)
	await process_frame
	await process_frame

	var world: World = session.world()
	var top_bar: TopHudBar = screen.call("get_top_bar") as TopHudBar
	var mkt_modal: MarketTradeModal = screen.call("get_market_modal") as MarketTradeModal
	var wh_modal: WarehouseModal = screen.call("get_warehouse_modal") as WarehouseModal
	var ym_modal: YamenTreasuryModal = screen.call("get_yamen_modal") as YamenTreasuryModal
	var bg_modal: BrokerGuildModal = screen.call("get_broker_guild_modal") as BrokerGuildModal
	var ph_modal: PlaceholderModal = screen.call("get_placeholder_modal") as PlaceholderModal
	_assert_true(bg_modal != null, "WorldMapScreen 應已掛載 BrokerGuildModal")

	# ----------------------------------------------------------------
	# 場景一：未開放印匾全面清零（0 個）＋ 城內景全建築開放 ＋ 三大入口
	# ----------------------------------------------------------------
	_assert_eq_int(PlaceholderModal.UNOPENED_TITLES.size(), 0, "全遊戲未開放印匾應精確歸零（0 個）")
	_assert_eq_int(PlaceholderModal.UNOPENED_SEALS.size(), 0, "未開放印章應精確歸零")
	_assert_eq_int(PlaceholderModal.UNOPENED_DESCRIPTIONS.size(), 0, "未開放說明應精確歸零")

	for spec_v in CityInteriorView.BUILDING_SPECS:
		var spec: Dictionary = spec_v
		_assert_true(not bool(spec.get("is_unopened", false)), "城內建築 %s 應全部已開放" % String(spec.get("id", "")))

	# 入口 1：TopHudBar BtnBrokerGuild
	var top_ctrls: Dictionary = top_bar.get_controls()
	var btn_top_guild: Button = top_ctrls.get("btn_broker_guild", null) as Button
	_assert_true(btn_top_guild != null and btn_top_guild.visible, "頂欄應含 BtnBrokerGuild")
	btn_top_guild.pressed.emit()
	await process_frame
	_assert_true(bg_modal.visible and not ph_modal.visible, "點擊頂欄牙行鈕應開啟 BrokerGuildModal")
	screen.call("close_active_modal")
	await process_frame

	# 入口 2：MarketTradeModal BtnOpenBrokerGuild
	screen.call("open_market_trade_modal", TEST_HOME_PORT, "", GameSession.CHANNEL_MARKET_WH)
	await process_frame
	var btn_mkt_guild: Button = mkt_modal.find_child("BtnOpenBrokerGuild", true, false) as Button
	_assert_true(btn_mkt_guild != null and btn_mkt_guild.visible, "市場彈窗頂部應含 BtnOpenBrokerGuild")
	btn_mkt_guild.pressed.emit()
	await process_frame
	_assert_true(bg_modal.visible and not mkt_modal.visible, "點擊市場牙行商情鈕應切換至 BrokerGuildModal")
	screen.call("close_active_modal")
	await process_frame

	# 入口 3：CityInteriorView bldg_broker
	screen.call("enter_city_view", TEST_HOME_PORT)
	await process_frame
	var city_view: CityInteriorView = screen.call("get_city_interior") as CityInteriorView
	city_view.activate_building("bldg_broker")
	await process_frame
	_assert_true(bg_modal.visible and not ph_modal.visible, "點擊城內 bldg_broker 應開啟 BrokerGuildModal")

	# ----------------------------------------------------------------
	# 場景二：三分頁幾何 (40,80,1480,960)、Gate 1 >= 34px 與零 Emoji/禁字
	# ----------------------------------------------------------------
	for t_idx in range(3):
		bg_modal.set_active_tab(t_idx)
		await process_frame
		_assert_inset_ge_34(bg_modal.get_frame_panel(), bg_modal.get_root_vbox(), "BrokerGuildModal_Tab%d" % t_idx)
		_assert_no_emojis_or_dev_tags(bg_modal, "BrokerGuildModal_Tab%d" % t_idx)

	# ----------------------------------------------------------------
	# 場景三：跨 6 Tick 走時防吞點擊（instance_id 零重建）
	# ----------------------------------------------------------------
	var g_ctrls: Dictionary = bg_modal.get_controls()
	var opt_good_id: int = (g_ctrls["opt_guild_good"] as OptionButton).get_instance_id()
	var btn_live_id: int = (g_ctrls["btn_toggle_live"] as Button).get_instance_id()
	var opt_ord_id: int = (g_ctrls["opt_order_good"] as OptionButton).get_instance_id()
	var arb_mkt_ids: Array = []
	for b_v in (g_ctrls["arb_market_buttons"] as Array):
		arb_mkt_ids.append((b_v as Button).get_instance_id())
	var arb_rt_ids: Array = []
	for b_v in (g_ctrls["arb_route_buttons"] as Array):
		arb_rt_ids.append((b_v as Button).get_instance_id())
	var ov_wh_ids: Array = []
	for b_v in (g_ctrls["overview_wh_buttons"] as Array):
		ov_wh_ids.append((b_v as Button).get_instance_id())
	var ov_ym_ids: Array = []
	for b_v in (g_ctrls["overview_yamen_buttons"] as Array):
		ov_ym_ids.append((b_v as Button).get_instance_id())

	for _tk in range(CROSS_TICK_STEPS):
		var sr: Dictionary = session.step_tick()
		_assert_true(bool(sr.get("advanced", false)), "跨 Tick 推進應成功")
		screen.call("refresh_ui")
		await process_frame

	var g_ctrls_after: Dictionary = bg_modal.get_controls()
	_assert_eq_int((g_ctrls_after["opt_guild_good"] as OptionButton).get_instance_id(), opt_good_id, "跨 Tick 後比價商品下拉不應重建")
	_assert_eq_int((g_ctrls_after["btn_toggle_live"] as Button).get_instance_id(), btn_live_id, "跨 Tick 後即時篩選鈕不應重建")
	_assert_eq_int((g_ctrls_after["opt_order_good"] as OptionButton).get_instance_id(), opt_ord_id, "跨 Tick 後急單篩選下拉不應重建")
	var arb_m_after: Array = g_ctrls_after["arb_market_buttons"] as Array
	for i in range(arb_mkt_ids.size()):
		_assert_eq_int((arb_m_after[i] as Button).get_instance_id(), int(arb_mkt_ids[i]), "跨 Tick 後套利看市場鈕 %d 不應重建" % i)
	var arb_r_after: Array = g_ctrls_after["arb_route_buttons"] as Array
	for i in range(arb_rt_ids.size()):
		_assert_eq_int((arb_r_after[i] as Button).get_instance_id(), int(arb_rt_ids[i]), "跨 Tick 後套利設航線鈕 %d 不應重建" % i)
	var ov_wh_after: Array = g_ctrls_after["overview_wh_buttons"] as Array
	for i in range(ov_wh_ids.size()):
		_assert_eq_int((ov_wh_after[i] as Button).get_instance_id(), int(ov_wh_ids[i]), "跨 Tick 後總覽商棧鈕 %d 不應重建" % i)
	var ov_ym_after: Array = g_ctrls_after["overview_yamen_buttons"] as Array
	for i in range(ov_ym_ids.size()):
		_assert_eq_int((ov_ym_after[i] as Button).get_instance_id(), int(ov_ym_ids[i]), "跨 Tick 後總覽市舶司鈕 %d 不應重建" % i)

	# ----------------------------------------------------------------
	# 場景四：3A 真實 F2 情報鮮度（母港即時／外港非即時／開棧後立轉即時）
	# ----------------------------------------------------------------
	bg_modal.set_active_tab(BrokerGuildModal.TAB_ARBITRAGE)
	await process_frame
	var d_before: Dictionary = bg_modal.get_last_data()
	_assert_eq_int(int(d_before.get("total_port_count", 0)), 16, "總港數應為 16")
	var hk_p_before: Dictionary = _find_row_by_city(d_before.get("price_rows", []) as Array, TEST_HOME_PORT)
	var fz_p_before: Dictionary = _find_row_by_city(d_before.get("price_rows", []) as Array, TEST_OUTER_PORT)
	_assert_true(bool(hk_p_before.get("is_live", false)) and String(hk_p_before.get("freshness_label", "")) == "即時", "母港香港應標示即時")
	_assert_true(not bool(fz_p_before.get("is_live", true)) and String(fz_p_before.get("freshness_label", "")) != "即時", "未駐點福州不可標示即時（實際='%s'）" % String(fz_p_before.get("freshness_label", "")))

	var hk_ov_before: Dictionary = _find_row_by_city(d_before.get("overview_rows", []) as Array, TEST_HOME_PORT)
	var fz_ov_before: Dictionary = _find_row_by_city(d_before.get("overview_rows", []) as Array, TEST_OUTER_PORT)
	_assert_true(bool(hk_ov_before.get("is_live", false)) and String(hk_ov_before.get("warehouse_status_label", "")) == "母港", "分頁三香港應顯示母港且即時")
	_assert_true(not bool(fz_ov_before.get("is_live", true)) and String(fz_ov_before.get("warehouse_status_label", "")) == "未設", "分頁三福州應顯示未設且非即時")

	# 福州開立本號商棧（-5,000 兩）後，立即變為即時
	var est_fz: Dictionary = session.execute_establish_player_warehouse(TEST_OUTER_PORT)
	_assert_true(bool(est_fz.get("ok", false)), "福州開立本號商棧應成功: %s" % String(est_fz.get("error", "")))
	bg_modal.refresh()
	await process_frame
	var d_after: Dictionary = bg_modal.get_last_data()
	var fz_p_after: Dictionary = _find_row_by_city(d_after.get("price_rows", []) as Array, TEST_OUTER_PORT)
	var fz_ov_after: Dictionary = _find_row_by_city(d_after.get("overview_rows", []) as Array, TEST_OUTER_PORT)
	_assert_true(bool(fz_p_after.get("is_live", false)) and String(fz_p_after.get("freshness_label", "")) == "即時", "福州開立商棧後分頁一應立即轉為即時")
	_assert_true(bool(fz_ov_after.get("is_live", false)) and String(fz_ov_after.get("freshness_label", "")) == "即時", "福州開立商棧後分頁三應立即轉為即時")

	# ----------------------------------------------------------------
	# 場景五：立項港務疏浚工程產生急單，分頁二即時列出
	# ----------------------------------------------------------------
	var grant_res: Dictionary = session.execute_dev_grant_player_silver()
	_assert_true(bool(grant_res.get("ok", false)), "合規股東注資應成功")
	var proj_city: String = TEST_OUTER_PORT
	var proj_type: String = PortProjects.TYPE_HARBOR_DREDGE
	var found_avail: bool = false
	for cand_cid in [TEST_OUTER_PORT, TEST_HOME_PORT]:
		var pq: Dictionary = world.inspect_port_projects(String(cand_cid))
		if bool(pq.get("ok", false)):
			for p_v in (pq.get("projects", []) as Array):
				var pd: Dictionary = p_v
				if String(pd.get("status", "")) == PortProjects.STATUS_AVAILABLE:
					proj_city = String(cand_cid)
					proj_type = String(pd.get("project_type", ""))
					found_avail = true
					break
		if found_avail:
			break
	_assert_true(found_avail, "香港或福州應至少存在一項可立項之港務工程")
	var proj_res: Dictionary = session.execute_start_port_project(proj_city, proj_type)
	_assert_true(bool(proj_res.get("ok", false)), "%s 立項港務工程（%s）應成功: %s" % [proj_city, proj_type, String(proj_res.get("error", ""))])

	bg_modal.set_active_tab(BrokerGuildModal.TAB_BUY_ORDERS)
	await process_frame
	var d_ord: Dictionary = bg_modal.get_last_data()
	var ord_rows: Array = d_ord.get("buy_order_rows", []) as Array
	_assert_true(not ord_rows.is_empty(), "立項港務工程後分頁二應立即列出全海圖活躍急單")
	var found_proj_ord: bool = false
	for or_v in ord_rows:
		var o: Dictionary = or_v
		if String(o.get("city_id", "")) == proj_city and int(o.get("remaining_units", 0)) > 0 and int(o.get("unit_price_raw", 0)) > 0:
			found_proj_ord = true
			break
	_assert_true(found_proj_ord, "分頁二應包含 %s 港務工程急單且帶有效單價與尚缺件數" % proj_city)

	# ----------------------------------------------------------------
	# 場景六：分頁三跳轉指定港 WarehouseModal 與 YamenTreasuryModal
	# ----------------------------------------------------------------
	bg_modal.set_active_tab(BrokerGuildModal.TAB_OVERVIEW)
	await process_frame
	var ov_rows: Array = bg_modal.get_last_data().get("overview_rows", []) as Array
	var fz_idx: int = _find_row_index_by_city(ov_rows, TEST_OUTER_PORT)
	_assert_true(fz_idx >= 0, "分頁三應找到福州列")
	if fz_idx >= 0:
		var wh_btns: Array = bg_modal.get_controls()["overview_wh_buttons"] as Array
		(wh_btns[fz_idx] as Button).pressed.emit()
		await process_frame
		_assert_true(wh_modal.visible and not bg_modal.visible, "點擊分頁三商棧鈕應跳轉至 WarehouseModal")

		screen.call("open_broker_guild_modal", "", BrokerGuildModal.TAB_OVERVIEW)
		await process_frame
		var ym_btns: Array = bg_modal.get_controls()["overview_yamen_buttons"] as Array
		(ym_btns[fz_idx] as Button).pressed.emit()
		await process_frame
		_assert_true(ym_modal.visible and ym_modal.current_city_id() == TEST_OUTER_PORT, "點擊分頁三市舶司鈕應跳轉至福州 YamenTreasuryModal")

	_assert_five_redlines(world, "G7C Batch 3 收官檢核")

	if screen.get_parent() != null:
		screen.get_parent().remove_child(screen)
	screen.free()

	if _failures.is_empty():
		print("[PASS] M7-3 Batch 3 牙行與十六港商會情報總館 UI 煙霧測試全數通過")
		quit(0)
	else:
		printerr("[FAIL] M7-3 Batch 3 共失敗 %d 項" % _failures.size())
		quit(1)
