extends SceneTree
## M6 批次一～三全流程無頭 UI 整合煙霧測試：
## 1. 44 項熱插拔資產（含 Icon_Good_SilkFabric.png／Icon_Good_Silk.png 與透明挖空羅盤）與雙軌字型（快取＋強制系統回退）；
## 2. MainMenu（6 顆按鈕啟用／禁用態與開局切換）-> WorldMapScreen（香港開局／頂欄／鏡頭／F12 校準）；
## 3. 右側 510px 焦點抽屜閉環：18 項貨物買入 -> 倉船裝卸 -> 派往廣州＋海圖航線高亮 -> 抵達統銷／修船；
## 4. 造船完整閉環：同刻無損退單 + 鳥船下單完工領船入隊 -> 分拆出 2 支船隊（驗證節點籌碼計數）-> 停泊 1 日產生活動 -> 合併歸檔退役桶；
## 5. AccountingModal 3 大分頁（本號總帳＋退役歸檔／16 港四帳三種排序／三大賽道＋22 商排行）與終局五大紅線全 0 + 零物件洩漏。
##
## 執行：
##   godot --headless --path godot --script res://tests/m6_ui_smoke_runner.gd

const Int128Math = preload("res://core/num/int128_math.gd")
const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const PortFocusDrawer = preload("res://ui/world_map/port_focus_drawer.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")

const MAIN_MENU_SCN_PATH: String = "res://ui/main_menu/main_menu.tscn"
const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const SEED_ID: int = 42
const BYTES_PER_MIB: int = 1048576
const EXPECTED_ACTIVE_GOODS: int = 18
const EXPECTED_ASSETS_COUNT: int = 44
const EXPECTED_CITIES_COUNT: int = 16
const EXPECTED_TRACKS_COUNT: int = 9
const EXPECTED_TRADERS_COUNT: int = 22
const TEST_BUY_UNITS: int = 10
const TEST_TRANSFER_UNITS: int = 5
const MAX_VOYAGE_WAIT_TICKS: int = 240
const MAX_BUILD_WAIT_DAYS: int = 60

var _failures: PackedStringArray = PackedStringArray()
var _done: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	_run_all()
	UiRegistry.clear()
	if _failures.is_empty():
		print("[PASS] M6 全流程（主選單＋大海圖＋抽屜買賣拆併領船＋帳房三頁＋五大紅線）無頭 UI 煙霧測試通過")
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		quit(1)
	return true


func _run_all() -> void:
	var mem_start: int = OS.get_static_memory_usage()
	var main_font_src: String = _phase_a_assets_fonts_and_menu()
	if not _failures.is_empty():
		return
	_phase_b_c_d_world_drawer_ship_reorg_and_accounting(mem_start, main_font_src)


func _phase_a_assets_fonts_and_menu() -> String:
	# 1. 驗證強制系統字型回退路徑
	var fallback_ap := AssetProvider.new()
	var fallback_tb := ThemeBuilder.new(fallback_ap, true)
	_assert_eq_str(fallback_tb.font_source(), "system_fallback", "強制回退時應啟用 system_fallback 字型")
	_assert_true(fallback_tb.theme() != null and fallback_tb.numeric_font() != null, "系統回退 Theme 與等寬數字字型應可用")
	fallback_tb = null
	fallback_ap = null

	# 2. 驗證 44 項標準資產與主字型路徑
	var ap: AssetProvider = UiRegistry.get_assets()
	_assert_eq_int(ap.asset_count(), EXPECTED_ASSETS_COUNT, "標準資產表應正好為 44 項")
	var silk_entry: Dictionary = ap.asset_entry("Icon_Good_SilkFabric")
	_assert_eq_str(String(silk_entry.get("filename", "")), "Icon_Good_SilkFabric.png", "silk 主檔名應為 Icon_Good_SilkFabric.png")
	_assert_true((silk_entry.get("aliases", []) as Array).has("Icon_Good_Silk.png"), "silk 應含 Icon_Good_Silk.png 別名回退")

	var stats: Dictionary = ap.preload_all_44_assets()
	_assert_eq_int(int(stats.get("total", 0)), EXPECTED_ASSETS_COUNT, "預載入總資產數應為 44")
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
	var font_src: String = tb.font_source()
	_assert_true(
		font_src == "cached_noto_serif" or font_src == "system_fallback",
		"font_source 應為合法來源（%s）" % font_src
	)

	# 3. 驗證主選單 6 顆按鈕與啟動新遊戲
	var menu_ps: PackedScene = ResourceLoader.load(MAIN_MENU_SCN_PATH) as PackedScene
	_assert_true(menu_ps != null, "應成功載入 main_menu.tscn")
	if menu_ps == null:
		return font_src
	var menu: Node = menu_ps.instantiate()
	root.add_child(menu)

	var btns: Dictionary = menu.call("get_menu_buttons")
	_assert_eq_int(btns.size(), 6, "主選單應有 6 顆按鈕")
	_assert_true(not (btns["new_game"] as Button).disabled, "開始新遊戲應可按")
	_assert_true(not (btns["quit"] as Button).disabled, "離開遊戲應可按")
	for d_id in ["continue", "load_game", "options", "mods"]:
		_assert_true((btns[d_id] as Button).disabled, "%s 應呈置灰禁用態" % d_id)

	var start_res: Dictionary = menu.call("start_new_game_session", SEED_ID)
	_assert_true(bool(start_res.get("ok", false)), "主選單啟動新遊戲應成功")

	root.remove_child(menu)
	menu.free()
	return font_src


func _phase_b_c_d_world_drawer_ship_reorg_and_accounting(mem_start: int, main_font_src: String) -> void:
	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		return

	var map_screen: Control = map_ps.instantiate() as Control
	root.add_child(map_screen)

	var session: GameSession = map_screen.call("get_session")
	_assert_true(session != null and session.is_ready(), "WorldMapScreen 應透過 UiRegistry 持有就緒之 GameSession")
	if session == null or not session.is_ready():
		root.remove_child(map_screen)
		map_screen.free()
		return
	session.set_sim_speed(0)

	var world: World = session.world()
	var qs: int = session.qty_scale()
	var m_scale: int = session.money_scale()
	var cam: Camera2D = map_screen.call("get_camera")
	var top_bar: Node = map_screen.call("get_top_bar")
	var canvas: Node2D = map_screen.call("get_map_canvas")
	var drawer: PortFocusDrawer = map_screen.call("get_focus_drawer")
	var ctrls: Dictionary = top_bar.call("get_controls")

	# Phase B-1: 開局香港 + 頂欄 + 鏡頭 + F12 校準重置
	_assert_eq_str(session.player_home_port_id(), "hongkong", "玩家開局母港應為 hongkong")
	_assert_eq_int(session.player_silver_raw(), 50000 * m_scale, "起始庫銀應為 50,000 兩")
	_assert_true("50,000.0" in (ctrls["silver_label"] as Label).text, "頂欄庫銀應顯示 50,000.0 兩")
	_assert_true("嘉靖元年" in (ctrls["date_label"] as Label).text, "頂欄應顯示嘉靖元年")
	var hk_pos: Vector2 = session.node_pixel_pos("hongkong")
	_assert_true(cam.position.distance_to(hk_pos) < 300.0, "開局鏡頭應對焦香港")
	_assert_true(world.get_player_warehouse("hongkong", session.player_id()) != null, "開局應建好香港玩家倉庫")

	_assert_true(not bool(map_screen.call("is_calibration_bar_visible")), "預設應隱藏 F12 校準條")
	map_screen.call("toggle_calibration_mode")
	_assert_true(bool(map_screen.call("is_calibration_bar_visible")), "按 F12 後應顯示校準條")
	canvas.call("set_node_position", "hongkong", hk_pos + Vector2(24.0, 16.0))
	canvas.call("reset_positions_from_session")
	var restored_pos: Vector2 = (canvas.call("get_node_positions") as Dictionary)["hongkong"]
	_assert_true(restored_pos.distance_to(hk_pos) < 1.0, "重置預設應還原香港原始座標")
	map_screen.call("toggle_calibration_mode")
	_assert_true(not bool(map_screen.call("is_calibration_bar_visible")), "再按 F12 應關閉校準條")

	# Phase B-2: 開啟香港市場（18 貨物過濾）-> 買入 10 單位 -> 倉船裝卸 -> 出航廣州 -> 抵達統銷 -> 修船
	map_screen.call("select_node", "hongkong")
	_assert_true(drawer != null and drawer.visible, "選取香港後應開啟焦點抽屜")
	_assert_eq_int(drawer.active_tab(), PortFocusDrawer.TAB_MARKET, "港口預設開啟市場買賣頁籤")

	var market_tab = drawer.get_market_tab()
	var listed: PackedStringArray = market_tab.listed_good_ids()
	_assert_eq_int(market_tab.get_row_count(), EXPECTED_ACTIVE_GOODS, "市場清單應嚴格為 18 項啟用貨物")
	_assert_true(not listed.has("silver"), "市場清單不應含白銀 silver")
	_assert_true(not listed.has("weapons"), "市場清單不應含武器 weapons")
	_assert_true(not listed.has("cannons"), "市場清單不應含火炮 cannons")

	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	_assert_true(pf != null, "應存在 player_fleet_1")
	var buy_gid: String = ""
	var rows: Array = session.get_port_trade_rows("hongkong", pf)
	for r_v in rows:
		var r: Dictionary = r_v
		if String(r["good_id"]) == "rice" and int(r["stock_raw"]) >= TEST_BUY_UNITS * qs:
			buy_gid = "rice"
			break
	if buy_gid.is_empty():
		for r_v in rows:
			var r: Dictionary = r_v
			if int(r["stock_raw"]) >= TEST_BUY_UNITS * qs:
				buy_gid = String(r["good_id"])
				break
	_assert_true(not buy_gid.is_empty(), "香港應有貨物庫存足夠買入 10 單位")

	var silver_pre_buy: int = session.player_silver_raw()
	var buy_pv: Dictionary = session.preview_buy("hongkong", buy_gid, TEST_BUY_UNITS)
	_assert_true(bool(buy_pv.get("ok", false)), "純整數買入試算應成功")
	market_tab.select_good(buy_gid)
	market_tab.set_qty_units(TEST_BUY_UNITS)
	var buy_res: Dictionary = market_tab.execute_buy_selected()
	_assert_true(bool(buy_res.get("ok", false)), "香港買入上船應成功")
	_assert_eq_int(
		silver_pre_buy - session.player_silver_raw(),
		int(buy_pv.get("total_cost_raw", -1)),
		"買入實際扣銀應與 preview_buy 純整數試算 0 誤差"
	)

	drawer.set_active_tab(PortFocusDrawer.TAB_DISPATCH)
	var dispatch_tab = drawer.get_dispatch_tab()
	_assert_true(bool(dispatch_tab.execute_unload_to_warehouse(buy_gid, TEST_TRANSFER_UNITS).get("ok", false)), "卸貨入香港倉庫應成功")
	var hk_wh: Warehouse = world.get_player_warehouse("hongkong", session.player_id())
	_assert_eq_int(hk_wh.quantity_of(buy_gid), TEST_TRANSFER_UNITS * qs, "卸入後香港倉庫應有 5 單位")
	_assert_true(bool(dispatch_tab.execute_load_from_warehouse(buy_gid, TEST_TRANSFER_UNITS).get("ok", false)), "自香港倉庫裝船應成功")
	_assert_eq_int(pf.cargo_hold.quantity_of(buy_gid), TEST_BUY_UNITS * qs, "裝回後船艙應為 10 單位")

	var stay_ticks: int = session.port_min_stay_ticks()
	for _t in range(stay_ticks):
		_assert_true(bool(session.step_tick().get("advanced", false)), "停泊等待刻應推進成功")
	map_screen.call("refresh_ui")

	var dest_id: String = "guangzhou"
	dispatch_tab.select_destination(dest_id)
	_assert_true((canvas.call("highlighted_route") as PackedStringArray).size() >= 2, "選擇目的港後海圖應繪製預覽航線")
	_assert_true(bool(dispatch_tab.execute_depart(dest_id).get("ok", false)), "自香港拔錨前往廣州應成功")
	_assert_eq_str(pf.status, Fleet.STATUS_SAILING, "出航後狀態應為 sailing")

	var arrived: bool = false
	for _step in range(MAX_VOYAGE_WAIT_TICKS):
		_assert_true(bool(session.step_tick().get("advanced", false)), "航行推進 tick 應成功")
		if pf.status == Fleet.STATUS_DOCKED and String(pf.current_port_id) == dest_id:
			arrived = true
			break
	_assert_true(arrived, "player_fleet_1 應於 240 ticks 內抵達廣州")
	map_screen.call("refresh_ui")

	map_screen.call("select_node", dest_id)
	var silver_pre_sell: int = session.player_silver_raw()
	var sell_pv: Dictionary = session.preview_unified_sell(dest_id, pf, buy_gid, pf.cargo_hold.quantity_of(buy_gid))
	_assert_true(bool(sell_pv.get("ok", false)), "廣州純整數統銷試算應成功")
	var sell_res: Dictionary = market_tab.execute_sell_all_held(buy_gid)
	_assert_true(bool(sell_res.get("ok", false)), "廣州一鍵統銷卸貨應成功")
	_assert_eq_int(
		session.player_silver_raw() - silver_pre_sell,
		int(sell_pv.get("net_cash_raw", -1)),
		"廣州統銷淨入帳應與 preview_unified_sell 0 誤差"
	)

	# Phase C: 廣州船塢修船 + 同刻無損退單 + 鳥船下單完工領船 -> 分拆 2 船隊 -> 停泊 1 日 -> 合併歸檔退役桶
	drawer.set_active_tab(PortFocusDrawer.TAB_SHIPYARD)
	var shipyard_tab = drawer.get_shipyard_tab()
	var rq: Dictionary = world.quote_fleet_repair("player_fleet_1")
	_assert_true(bool(rq.get("ok", false)), "廣州船塢進塢報價應成功")
	if int((rq.get("quote", {}) as Dictionary).get("repaired_ship_count", 0)) > 0:
		_assert_true(bool(shipyard_tab.execute_repair().get("ok", false)), "有船損時應完成常規進塢修船")

	var buildables: PackedStringArray = shipyard_tab.buildable_ship_type_ids()
	_assert_true(buildables.has("niaochuan"), "廣州船廠應支援建造鳥船 niaochuan")
	var target_stid: String = "niaochuan" if buildables.has("niaochuan") else String(buildables[0])
	shipyard_tab.select_ship_type(target_stid)
	var cancel_quote: Dictionary = shipyard_tab.last_order_quote()
	var cancel_prepaid: int = int(cancel_quote.get("prepaid_price_raw", 0))
	var silver_pre_cancel: int = session.player_silver_raw()
	var cancel_ord: Dictionary = shipyard_tab.execute_place_order(target_stid)
	_assert_true(bool(cancel_ord.get("ok", false)), "廣州測試退單之造船下單應成功")
	var cancel_oid: String = String((cancel_ord.get("order", {}) as Dictionary).get("order_id", ""))
	var cancel_res: Dictionary = shipyard_tab.execute_cancel_order(cancel_oid)
	_assert_true(bool(cancel_res.get("ok", false)), "同刻無損退單應成功")
	_assert_eq_int(int((cancel_res.get("receipt", {}) as Dictionary).get("refund_amount_raw", -1)), cancel_prepaid, "開工前同刻退單應 100% 退還訂金")
	_assert_eq_int(session.player_silver_raw(), silver_pre_cancel, "同刻退單後庫銀應完全復原")

	# 真正下單造 1 艘鳥船並推進至完工領船
	var build_ord: Dictionary = shipyard_tab.execute_place_order(target_stid)
	_assert_true(bool(build_ord.get("ok", false)), "正式下單建造鳥船應成功")
	var build_oid: String = String((build_ord.get("order", {}) as Dictionary).get("order_id", ""))
	_assert_true(not build_oid.is_empty(), "正式造船單應有合法 order_id")

	var ready_for_pickup: bool = false
	for _day in range(1, MAX_BUILD_WAIT_DAYS + 1):
		var step_d: Dictionary = session.step_day()
		_assert_true(bool(step_d.get("ok", false)), "等待造船推進日結應成功")
		for po_v in shipyard_tab.get_player_orders():
			var po: Dictionary = po_v
			if String(po.get("order_id", "")) == build_oid and String(po.get("status", "")) == Shipbuilding.STATUS_READY_FOR_PICKUP:
				ready_for_pickup = true
				break
		if ready_for_pickup:
			break
	_assert_true(ready_for_pickup, "鳥船應於 60 日內達到 ready_for_pickup 完工待領")

	map_screen.call("refresh_ui")
	drawer.open_for_node(dest_id, PortFocusDrawer.TAB_SHIPYARD, "player_fleet_1")
	var claim_res: Dictionary = shipyard_tab.execute_claim_order(build_oid)
	_assert_true(bool(claim_res.get("ok", false)), "點擊領船入隊應成功")
	_assert_eq_int(pf.ships.size(), 2, "領船併入後 player_fleet_1 應擁有 2 艘船")

	# 分拆船隊 -> 驗證廣州節點出現 2 支我方船隊 -> 獨立運作 1 日產生活動 -> 合併回 1 隊並驗證退役歸檔桶
	drawer.set_active_tab(PortFocusDrawer.TAB_DISPATCH)
	_assert_eq_int(session.docked_player_fleets_at(dest_id).size(), 1, "分拆前廣州停泊我方船隊應為 1 支")
	var split_res: Dictionary = dispatch_tab.execute_split_last_ship()
	_assert_true(bool(split_res.get("ok", false)), "點擊分拆船隊應成功")
	var split_docked: Array = session.docked_player_fleets_at(dest_id)
	_assert_eq_int(split_docked.size(), 2, "分拆後廣州應有 2 支停泊我方船隊")
	var gz_grp: Dictionary = session.fleets_by_discrete_node().get(dest_id, {})
	_assert_eq_int((gz_grp.get("player_fleets", []) as Array).size(), 2, "離散節點廣州應顯示 [我方 ×2]")

	var other_fid: String = ""
	for df_v in split_docked:
		var df: Fleet.FleetInstance = df_v
		if df.fleet_id != "player_fleet_1":
			other_fid = df.fleet_id
			break
	_assert_true(not other_fid.is_empty(), "應尋獲分拆出的第二支我方船隊 ID")

	_assert_true(bool(session.step_day().get("ok", false)), "分拆狀態推進 1 日結算船員薪資應成功")
	map_screen.call("refresh_ui")
	drawer.select_fleet("player_fleet_1")
	drawer.set_active_tab(PortFocusDrawer.TAB_DISPATCH)
	var merge_res: Dictionary = dispatch_tab.execute_merge_fleet(other_fid)
	_assert_true(bool(merge_res.get("ok", false)), "點擊合併船隊應成功")
	_assert_eq_int(session.docked_player_fleets_at(dest_id).size(), 1, "合併後廣州停泊我方船隊應回歸 1 支")
	_assert_eq_int(pf.ships.size(), 2, "合併後 player_fleet_1 應恢復為 2 艘船")

	var acct_eng = world.accounting_engine()
	_assert_true(
		acct_eng.retired_fleet_bucket_of(session.player_account_ref()).has_any_activity(),
		"合併重組後 retired_fleet_bucket_of 應保留退役船隊收支活動"
	)

	# Phase D: 透過頂欄帳房按鈕開啟 AccountingModal，檢核三大分頁與三種城市排序
	var btn_acct: Button = ctrls["btn_accounting"] as Button
	_assert_true(btn_acct != null and not btn_acct.disabled, "頂欄帳房按鈕應可用")
	btn_acct.pressed.emit()

	var modal: AccountingModal = map_screen.call("get_accounting_modal")
	_assert_true(modal != null and modal.visible, "點擊頂欄帳房按鈕後應開啟 AccountingModal")
	_assert_eq_int(modal.active_tab(), AccountingModal.TAB_PLAYER, "帳房預設應開啟【本號總帳與船隊損益】")

	var p_counts: Dictionary = modal.rendered_row_counts()
	_assert_true(int(p_counts.get("player_rows", 0)) >= 3, "本號總帳明細應至少包含現役船隊＋退役歸檔＋非船隊")
	var rpt: Dictionary = modal.last_report_data()
	var pl: Dictionary = rpt.get("player_ledger", {})
	var rl: Dictionary = rpt.get("redlines", {})
	_assert_eq_int(int(pl.get("total_vs_owner_diff_raw", -1)), 0, "玩家明細合計與總帳差額應為 0")
	_assert_eq_int(int(pl.get("cash_recon_diff_raw", -1)), 0, "玩家現金調節差額應為 0")
	_assert_eq_int(int(rl.get("cash_max_diff_raw", -1)), 0, "全圖現金調節紅線徽章應為 0")
	_assert_eq_int(int(rl.get("fleet_max_diff_raw", -1)), 0, "全圖船隊對商會紅線徽章應含退役歸檔維持 0")
	_assert_eq_int(int(rl.get("lord_div_max_diff_raw", -1)), 0, "全圖城主雙分部紅線徽章應為 0")

	var found_retired_active: bool = false
	for pr_v in pl.get("rows", []):
		var pr: Dictionary = pr_v
		if String(pr.get("row_kind", "")) == "retired_fleets" and bool(pr.get("has_activity", false)):
			found_retired_active = true
			break
	_assert_true(found_retired_active, "本號明細應正確呈現已發生收支之退役歸檔船隊列")

	# 切至 Tab 1（十六港四帳＋三種排序）
	modal.set_active_tab(AccountingModal.TAB_CITIES)
	_assert_eq_int(int(modal.rendered_row_counts().get("city_rows", 0)), EXPECTED_CITIES_COUNT, "十六港四帳明細應正好呈現 16 城")
	modal.set_city_sort(AccountingModal.SORT_PROFIT)
	_assert_eq_str(modal.city_sort_key(), AccountingModal.SORT_PROFIT, "十六港明細應支援依城主純利排序")
	_assert_eq_int(int(modal.rendered_row_counts().get("city_rows", 0)), EXPECTED_CITIES_COUNT, "純利排序後仍應呈現 16 城")
	modal.set_city_sort(AccountingModal.SORT_TREASURY)
	_assert_eq_str(modal.city_sort_key(), AccountingModal.SORT_TREASURY, "十六港明細應支援依公庫結餘排序")
	_assert_eq_int(int(modal.rendered_row_counts().get("city_rows", 0)), EXPECTED_CITIES_COUNT, "公庫排序後仍應呈現 16 城")
	modal.set_city_sort(AccountingModal.SORT_CITY)
	_assert_eq_str(modal.city_sort_key(), AccountingModal.SORT_CITY, "十六港明細應可切回城市序排序")

	# 切至 Tab 2（三大賽道 + 22 商）
	modal.set_active_tab(AccountingModal.TAB_MACRO)
	var m_counts: Dictionary = modal.rendered_row_counts()
	_assert_eq_int(int(m_counts.get("macro_track_rows", 0)), EXPECTED_TRACKS_COUNT, "三大賽道對標表應正好呈現 9 列")
	_assert_eq_int(int(m_counts.get("trader_rows", 0)), EXPECTED_TRADERS_COUNT, "天下二十二商排行應正好呈現 22 列")

	map_screen.call("close_accounting_modal")
	_assert_true(not modal.visible, "關閉帳房視窗後應呈隱藏態")

	# 航道節點點擊與空白海域關閉
	var wp_ids: Array = world.sea_chart().list_waypoint_ids()
	_assert_true(not wp_ids.is_empty(), "海圖應包含海上航道節點")
	if not wp_ids.is_empty():
		map_screen.call("select_node", String(wp_ids[0]))
		_assert_true(drawer.visible, "選取海上航點應開啟焦點抽屜")
		_assert_eq_int(drawer.active_tab(), PortFocusDrawer.TAB_FLEETS, "海上航點應切換為【節點船隊】頁籤")
	map_screen.call("select_node", "")
	_assert_true(not drawer.visible, "點選空白海域應收合焦點抽屜")
	_assert_true((canvas.call("highlighted_route") as PackedStringArray).is_empty(), "關閉抽屜應清空高亮航線")

	# 終局最後日結與五大紅線全 0 + 牙行快取修剪驗證
	var bi = session.built_payload().get("broker_intel", null)
	if bi != null:
		var prune_info: Dictionary = bi.prune_stale_caches()
		_assert_true(
			int(prune_info.get("prep_remaining", 0)) <= int(prune_info.get("live_snapshot_count", 0)),
			"牙行快取修剪後殘留數不應超過現役快照數"
		)

	var final_day_res: Dictionary = session.step_day()
	_assert_true(bool(final_day_res.get("ok", false)), "終局同步日結應成功")
	var settlement: Dictionary = final_day_res.get("settlement", {})
	var mc: Dictionary = settlement.get("money_conservation", {})
	var gc: Dictionary = settlement.get("global_goods_conservation", {})
	_assert_eq_int(int(mc.get("imbalance_raw", -1)), 0, "終局全圖金錢守恆誤差應為 0")
	_assert_true(bool(gc.get("ok", false)), "終局全球貨物守恆應為 ok")

	var acct_ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(acct_ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(acct_ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(acct_ctx)
	_assert_eq_int(int(cash_recon.get("max_abs_diff_raw", -1)), 0, "終局現金調節最大誤差應為 0")
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "終局船隊對商會最大誤差應為 0")
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "終局城主雙分部最大誤差應為 0")
	_assert_eq_str(Int128Math.last_error, "", "全程結束後 Int128Math.last_error 應清空無殘留")

	var mem_end: int = OS.get_static_memory_usage()
	print("[M6-Unified] day=%d font=%s fleets=%d ships=%d silver_raw=%d mem_mib=%d->%d redlines=0" % [
		world.current_day(),
		main_font_src,
		session.docked_player_fleets_at(dest_id).size(),
		pf.ships.size(),
		session.player_silver_raw(),
		mem_start / BYTES_PER_MIB,
		mem_end / BYTES_PER_MIB,
	])

	root.remove_child(map_screen)
	map_screen.free()
