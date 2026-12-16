extends SceneTree
## M6 批次二無頭 UI 全互動端到端煙霧測試（香港開局 -> 買賣 -> 倉船 -> 出航 -> 統銷 -> 修船/造船下單退單 -> 航點 -> 五大紅線全 0）。
## 執行：
##   godot --headless --path godot --script res://tests/m6_batch2_drawer_smoke.gd

const Int128Math = preload("res://core/num/int128_math.gd")
const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const PortFocusDrawer = preload("res://ui/world_map/port_focus_drawer.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const SEED_ID: int = 42
const TEST_BUY_UNITS: int = 10
const TEST_TRANSFER_UNITS: int = 5
const MAX_VOYAGE_WAIT_TICKS: int = 240
const EXPECTED_ACTIVE_GOODS: int = 18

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
		print("[PASS] M6 批次二右側焦點抽屜全互動閉環與五大守恆紅線全數通過")
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		quit(1)
	return true


func _run_all() -> void:
	var session := GameSession.new()
	var s_res: Dictionary = session.start_new_game(SEED_ID)
	_assert_true(bool(s_res.get("ok", false)), "start_new_game 應成功")
	if not bool(s_res.get("ok", false)):
		return
	UiRegistry.set_session(session)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		return

	var map_screen: Control = map_ps.instantiate() as Control
	root.add_child(map_screen)
	session.set_sim_speed(0)

	var world: World = session.world()
	var qs: int = session.qty_scale()
	var canvas: Node2D = map_screen.call("get_map_canvas")
	var drawer: PortFocusDrawer = map_screen.call("get_focus_drawer")
	_assert_true(drawer != null and not drawer.visible, "開局時焦點抽屜預設應隱藏")

	# 1. 開啟香港焦點抽屜，驗證僅顯示 18 項啟用交易貨物（無白銀、武器、火炮）
	map_screen.call("select_node", "hongkong")
	_assert_true(drawer.visible, "選取香港後抽屜應開啟")
	_assert_eq_int(drawer.active_tab(), PortFocusDrawer.TAB_MARKET, "港口預設開啟市場買賣頁籤")

	var market_tab = drawer.get_market_tab()
	var listed: PackedStringArray = market_tab.listed_good_ids()
	_assert_eq_int(market_tab.get_row_count(), EXPECTED_ACTIVE_GOODS, "市場清單應嚴格過濾為 18 項啟用貨物")
	_assert_true(not listed.has("weapons"), "市場清單不應包含未啟用武器 weapons")
	_assert_true(not listed.has("cannons"), "市場清單不應包含未啟用火炮 cannons")
	_assert_true(not listed.has("silver"), "市場清單不應包含貨幣白銀 silver")
	_assert_true(listed.has("rice"), "市場清單應包含米 rice")

	# 2. 挑選庫存充足貨物於香港抽屜買入 10 單位
	var buy_gid: String = ""
	var rows: Array = session.get_port_trade_rows("hongkong", world.fleet_registry().get_fleet("player_fleet_1"))
	for r_v in rows:
		var r: Dictionary = r_v
		if int(r["stock_raw"]) >= TEST_BUY_UNITS * qs:
			buy_gid = String(r["good_id"])
			break
	_assert_true(not buy_gid.is_empty(), "香港應至少有一種貨物庫存足夠買入 10 單位")

	var silver_before_buy: int = session.player_silver_raw()
	var buy_pv: Dictionary = session.preview_buy("hongkong", buy_gid, TEST_BUY_UNITS)
	_assert_true(bool(buy_pv.get("ok", false)), "純整數買入試算應成功")
	market_tab.select_good(buy_gid)
	market_tab.set_qty_units(TEST_BUY_UNITS)
	var buy_res: Dictionary = market_tab.execute_buy_selected()
	_assert_true(bool(buy_res.get("ok", false)), "透過抽屜執行買入上船應成功")

	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	_assert_eq_int(
		silver_before_buy - session.player_silver_raw(),
		int(buy_pv.get("total_cost_raw", -1)),
		"實際扣款應與 preview_buy 純整數含稅試算 0 誤差吻合"
	)
	_assert_eq_int(pf.cargo_hold.quantity_of(buy_gid), TEST_BUY_UNITS * qs, "買入後船艙持有量應為 10 單位")

	# 3. 切至【倉船出航】分頁測試倉船雙向裝卸
	drawer.set_active_tab(PortFocusDrawer.TAB_DISPATCH)
	_assert_eq_int(drawer.active_tab(), PortFocusDrawer.TAB_DISPATCH, "應成功切至倉船出航頁籤")
	var dispatch_tab = drawer.get_dispatch_tab()

	var unload_res: Dictionary = dispatch_tab.execute_unload_to_warehouse(buy_gid, TEST_TRANSFER_UNITS)
	_assert_true(bool(unload_res.get("ok", false)), "卸貨入香港商棧倉庫應成功")
	var hk_wh: Warehouse = world.get_player_warehouse("hongkong", session.player_id())
	_assert_eq_int(hk_wh.quantity_of(buy_gid), TEST_TRANSFER_UNITS * qs, "卸入後香港玩家倉庫應有 5 單位")
	_assert_eq_int(pf.cargo_hold.quantity_of(buy_gid), (TEST_BUY_UNITS - TEST_TRANSFER_UNITS) * qs, "卸入後船艙應剩 5 單位")

	var load_res: Dictionary = dispatch_tab.execute_load_from_warehouse(buy_gid, TEST_TRANSFER_UNITS)
	_assert_true(bool(load_res.get("ok", false)), "自香港商棧裝船應成功")
	_assert_eq_int(hk_wh.quantity_of(buy_gid), 0, "全數裝船後倉庫應歸 0")
	_assert_eq_int(pf.cargo_hold.quantity_of(buy_gid), TEST_BUY_UNITS * qs, "全數裝回後船艙應恢復 10 單位")

	# 4. 等待滿足最低停泊時間並自抽屜派往鄰港廣州（驗證預覽與海圖航線高亮）
	var stay_ticks: int = session.port_min_stay_ticks()
	var pv_before_stay: Dictionary = session.preview_dispatch(pf, "guangzhou")
	if world.current_tick() < stay_ticks:
		_assert_true(not bool(pv_before_stay.get("can_depart_now", true)), "未滿停泊期前應顯示禁航提示")
	for _t in range(stay_ticks):
		var sr: Dictionary = session.step_tick()
		_assert_true(bool(sr.get("advanced", false)), "推進停泊等待刻應成功")
	map_screen.call("refresh_ui")

	var dest_id: String = "guangzhou"
	dispatch_tab.select_destination(dest_id)
	_assert_true((canvas.call("highlighted_route") as PackedStringArray).size() >= 2, "選擇目的港後海圖應繪製預覽航線")
	var dep_res: Dictionary = dispatch_tab.execute_depart(dest_id)
	_assert_true(bool(dep_res.get("ok", false)), "點擊拔錨啟航前往廣州應成功")
	_assert_eq_str(pf.status, Fleet.STATUS_SAILING, "出航後船隊狀態應轉為 sailing")
	_assert_true((canvas.call("highlighted_route") as PackedStringArray).size() >= 2, "航行中海圖應保留高亮航線")

	# 5. 推進時鐘直到抵達廣州
	var arrived: bool = false
	for _step in range(MAX_VOYAGE_WAIT_TICKS):
		var step_r: Dictionary = session.step_tick()
		_assert_true(bool(step_r.get("advanced", false)), "航行推進 tick 應成功")
		if pf.status == Fleet.STATUS_DOCKED and String(pf.current_port_id) == dest_id:
			arrived = true
			break
	_assert_true(arrived, "船隊應於 240 ticks 內抵達廣州")
	map_screen.call("refresh_ui")

	# 6. 於廣州開啟抽屜執行一鍵統銷卸貨（吃急單或市場變現）
	map_screen.call("select_node", dest_id)
	_assert_eq_int(drawer.active_tab(), PortFocusDrawer.TAB_MARKET, "切入廣州應開啟市場頁籤")
	var silver_before_sell: int = session.player_silver_raw()
	var sell_pv: Dictionary = session.preview_unified_sell(dest_id, pf, buy_gid, pf.cargo_hold.quantity_of(buy_gid))
	_assert_true(bool(sell_pv.get("ok", false)), "廣州純整數統銷試算應成功")
	var sell_res: Dictionary = market_tab.execute_sell_all_held(buy_gid)
	_assert_true(bool(sell_res.get("ok", false)), "廣州一鍵統銷卸貨應成功")
	_assert_eq_int(int(sell_res.get("total_sold_qty_raw", 0)), TEST_BUY_UNITS * qs, "統銷賣出數量應為全艙 10 單位")
	_assert_eq_int(pf.cargo_hold.quantity_of(buy_gid), 0, "統銷後船艙貨物應歸 0")
	_assert_eq_int(
		session.player_silver_raw() - silver_before_sell,
		int(sell_pv.get("net_cash_raw", -1)),
		"統銷實際淨入帳應與 preview_unified_sell 0 誤差吻合"
	)

	# 7. 進塢修船與 L4C 造船廠下單＋同刻無損退單測試
	drawer.set_active_tab(PortFocusDrawer.TAB_SHIPYARD)
	var shipyard_tab = drawer.get_shipyard_tab()
	var rq: Dictionary = world.quote_fleet_repair("player_fleet_1")
	_assert_true(bool(rq.get("ok", false)), "船隊進塢報價應成功")
	if int((rq.get("quote", {}) as Dictionary).get("repaired_ship_count", 0)) > 0:
		var rep_res: Dictionary = shipyard_tab.execute_repair()
		_assert_true(bool(rep_res.get("ok", false)), "有船損時進塢常規修船應成功")

	var sy_snap: Dictionary = shipyard_tab.last_shipyard_snapshot()
	var buildables: PackedStringArray = shipyard_tab.buildable_ship_type_ids()
	_assert_true(buildables.size() >= 1, "廣州船廠應有可建船型")
	if buildables.size() >= 1 and int(sy_snap.get("free_order_slots", 0)) > 0:
		var target_stid: String = String(buildables[0])
		shipyard_tab.select_ship_type(target_stid)
		var oq: Dictionary = shipyard_tab.last_order_quote()
		var prepaid_raw: int = int(oq.get("prepaid_price_raw", 0))
		if bool(oq.get("eligible", false)) and session.player_silver_raw() >= prepaid_raw:
			var silver_pre_order: int = session.player_silver_raw()
			var ord_res: Dictionary = shipyard_tab.execute_place_order(target_stid)
			_assert_true(bool(ord_res.get("ok", false)), "造船下單應成功")
			var oid: String = String((ord_res.get("order", {}) as Dictionary).get("order_id", ""))
			_assert_true(not oid.is_empty(), "下單應產出合法 order_id")
			_assert_eq_int(silver_pre_order - session.player_silver_raw(), prepaid_raw, "下單應扣除精確預付訂金")

			var found_order: bool = false
			for po_v in shipyard_tab.get_player_orders():
				if String((po_v as Dictionary).get("order_id", "")) == oid:
					found_order = true
					break
			_assert_true(found_order, "下單清單應包含剛建立之訂單")

			var cancel_res: Dictionary = shipyard_tab.execute_cancel_order(oid)
			_assert_true(bool(cancel_res.get("ok", false)), "同刻無損退單應成功")
			var cancel_rcpt: Dictionary = cancel_res.get("receipt", {})
			_assert_eq_int(int(cancel_rcpt.get("refund_amount_raw", -1)), prepaid_raw, "開工前同刻退單應 100% 退還訂金")
			_assert_eq_int(session.player_silver_raw(), silver_pre_order, "退單後玩家庫銀應完整復原")

	# 8. 開啟海上航點 -> 自動切至【節點船隊】，關閉抽屜清空選取與航線
	var wp_ids: Array = world.sea_chart().list_waypoint_ids()
	_assert_true(not wp_ids.is_empty(), "海圖應包含海上航道節點")
	if not wp_ids.is_empty():
		var wp_id: String = String(wp_ids[0])
		map_screen.call("select_node", wp_id)
		_assert_true(drawer.visible, "選取海上航點應開啟焦點抽屜")
		_assert_eq_int(drawer.active_tab(), PortFocusDrawer.TAB_FLEETS, "海上航點應鎖定於【節點船隊】頁籤")

	map_screen.call("select_node", "")
	_assert_true(not drawer.visible, "點選空白海域應收合焦點抽屜")
	_assert_true((canvas.call("highlighted_route") as PackedStringArray).is_empty(), "關閉抽屜應清空海圖高亮航線")

	# 9. 補滿當日執行同步日結，驗證全部 5 項金錢／貨物／會計對帳紅線為 0
	var day_res: Dictionary = world.advance_day()
	_assert_true(bool(day_res.get("ok", false)), "UI 全互動操作後日結推進應成功")
	var settlement: Dictionary = day_res.get("settlement", {})
	var mc: Dictionary = settlement.get("money_conservation", {})
	var gc: Dictionary = settlement.get("global_goods_conservation", {})
	_assert_eq_int(int(mc.get("imbalance_raw", -1)), 0, "全圖金錢守恆誤差應為 0")
	_assert_true(bool(gc.get("ok", false)), "全球貨物守恆應為 ok")

	var acct_eng = world.accounting_engine()
	var acct_ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(acct_ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(acct_ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(acct_ctx)
	_assert_eq_int(int(cash_recon.get("max_abs_diff_raw", -1)), 0, "三大對帳：現金調節最大誤差應為 0")
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "三大對帳：船隊對商會總帳最大誤差應為 0")
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "三大對帳：城主雙分部最大誤差應為 0")
	_assert_eq_str(Int128Math.last_error, "", "全程結束後 Int128Math.last_error 應清空無殘留")

	print("[M6-B2] traded=%s silver_after=%d order_test_done redlines_max_diff=0" % [
		buy_gid, session.player_silver_raw()
	])

	root.remove_child(map_screen)
	map_screen.free()
