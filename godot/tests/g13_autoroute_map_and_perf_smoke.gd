extends SceneTree
## G13 自動航線互動海圖、智能配額、工坊原料底線、一鍵買賣與效能減負／背景自動存檔無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const AutoRouteMapCanvas = preload("res://ui/world_map/auto_route_map_canvas.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_g13_smoke"

var _checks: int = 0
var _fails: Array[String] = []


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		push_error("[FAIL] " + msg)


func _assert_eq_int(got: int, exp: int, msg: String) -> void:
	_assert_true(got == exp, "%s (got=%d, exp=%d)" % [msg, got, exp])


func _assert_eq_str(got: String, exp: String, msg: String) -> void:
	_assert_true(got == exp, "%s (got='%s', exp='%s')" % [msg, got, exp])


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _collect_texts(node: Node) -> String:
	var parts: PackedStringArray = PackedStringArray()
	if node is Label:
		parts.append((node as Label).text)
	if node is Button:
		parts.append((node as Button).text)
	for ch in node.get_children():
		parts.append(_collect_texts(ch))
	return "\n".join(parts)


func _find_button_by_prefix(node: Node, prefix: String) -> Button:
	if node is Button and String(node.name).begins_with(prefix):
		return node as Button
	for ch in node.get_children():
		var found: Button = _find_button_by_prefix(ch, prefix)
		if found != null:
			return found
	return null


func _run() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(1313, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "航線測商",
	})
	_assert_true(bool(start_res.get("ok", false)), "開新局成功")
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var fid: String = session.player_initial_fleet_id()
	var screen: WorldMapScreen = (ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate() as WorldMapScreen
	root.add_child(screen)
	await process_frame

	# ----------------------------------------------------------------
	# 1. 自動航線預設第 1 頁為「航圖選線」＋點圖排線＋摘要條
	# ----------------------------------------------------------------
	screen.open_auto_route_modal(fid)
	await process_frame
	var ar: AutoRouteModal = screen.get_auto_route_modal() as AutoRouteModal
	_assert_true(ar != null and ar.visible, "自動航線彈窗開啟")
	_assert_eq_int(ar.get_active_tab(), AutoRouteModal.TAB_MAP, "右側預設第 1 頁應為航圖選線 (0)")
	var ctrls: Dictionary = ar.get_controls()
	var map_c: AutoRouteMapCanvas = ctrls["map_canvas"] as AutoRouteMapCanvas
	_assert_true(map_c != null, "應具備互動縮小海圖畫布")
	_assert_eq_int(map_c.get_port_ids().size(), 18, "互動海圖應載入 18 座港口")

	var click1: String = map_c.click_port("hongkong")
	_assert_eq_str(click1, "added", "首次點擊香港應追加為站點 1")
	var click2: String = map_c.click_port("nagasaki")
	_assert_eq_str(click2, "added", "首次點擊長崎應追加為站點 2")
	var click_sel: String = map_c.click_port("hongkong")
	_assert_eq_str(click_sel, "selected", "再次點擊已在航線內之香港應切換選中")
	await process_frame

	var days_lbl: Label = ctrls["lbl_map_summary_days"] as Label
	var wages_lbl: Label = ctrls["lbl_map_summary_wages"] as Label
	_assert_true(days_lbl.text.contains("日"), "航圖摘要應顯示單圈總航程天數: %s" % days_lbl.text)
	_assert_true(wages_lbl.text.contains("兩") and not wages_lbl.text.contains(".0 "), "航圖摘要應顯示每圈水手日薪 (0.00 兩): %s" % wages_lbl.text)

	# ----------------------------------------------------------------
	# 2. 智能配額（G39-W1B：使用 broker_intel 開局基準快照，非在場港不偷窺即時日耗）
	# ----------------------------------------------------------------
	var fog_info: Dictionary = session.known_port_daily_consumption_bf("nagasaki", "rice")
	_assert_true(bool(fog_info.get("known", false)) and String(fog_info.get("tier", "")) == "baseline", "G39-W1B: 長崎開局應回傳基準快照日耗（tier=baseline）")
	var live_info: Dictionary = session.known_port_daily_consumption_bf("hongkong", "rice")
	_assert_true(bool(live_info.get("known", false)) and String(live_info.get("tier", "")) == "live", "駐船母港香港應可讀取即時日耗")

	var fog_stops: Array = [
		{"port_id": "hongkong", "actions": [{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "rice", "unlimited_qty": true, "qty_units": 0}]},
		{"port_id": "nagasaki", "actions": [{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "rice", "unlimited_qty": true, "qty_units": 0}]},
	]
	var fog_q: Dictionary = session.suggest_auto_route_smart_buy_qty(fid, fog_stops, 0, "rice")
	_assert_true(bool(fog_q.get("ok", false)) and String(fog_q.get("tier", "")) == "baseline", "G39-W1B: 目標港長崎開局應走 baseline 基準快照配額分支")
	_assert_true(int(fog_q.get("qty_units", 0)) >= 5, "基準快照配額應 >= 5 件")
	_assert_true(String(fog_q.get("message", "")).contains("市舶舊錄") or String(fog_q.get("message", "")).contains("舊錄"), "基準商情配額應提示市舶舊錄")

	# 已探明目標港驗證（改以香港自身作為已停泊 live 目標港驗證智能配額分支）
	var live_stops: Array = [
		{"port_id": "nagasaki", "actions": [{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "rice", "unlimited_qty": true, "qty_units": 0}]},
		{"port_id": "hongkong", "actions": [{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "rice", "unlimited_qty": true, "qty_units": 0}]},
	]
	var live_q: Dictionary = session.suggest_auto_route_smart_buy_qty(fid, live_stops, 0, "rice")
	_assert_true(bool(live_q.get("ok", false)) and String(live_q.get("tier", "")) == "live", "已探明目標港香港應走 live 智能配額分支")
	_assert_true(int(live_q.get("qty_units", 0)) >= 5, "live 智能配額應 >= 5 件")

	# ----------------------------------------------------------------
	# 3. 兩顆一鍵快捷鈕 ＋ 單件體積與佔艙顯示（無 .0）
	# ----------------------------------------------------------------
	ar.set_active_tab(AutoRouteModal.TAB_SCHEDULE)
	await process_frame
	var btn_buy_spec: Button = ctrls["btn_quick_buy_spec"] as Button
	_assert_true(btn_buy_spec != null, "應有「一鍵買入當地特產」按鈕")
	btn_buy_spec.pressed.emit()
	await process_frame
	var draft_after_buy: Dictionary = ar.get_draft_snapshot()
	var hk_acts: Array = (draft_after_buy["stops"][0] as Dictionary)["actions"] as Array
	_assert_true(not hk_acts.is_empty(), "按下「一鍵買入當地特產」後應批次新增買入動作")
	var fl: Fleet.FleetInstance = session.world().fleet_registry().get_fleet(fid)
	var cap_int: int = maxi(1, int(floor(float(fl.total_cargo_capacity[0]) / float(maxi(1, fl.total_cargo_capacity[1])))))
	var sum_cells: int = 0
	for a_v in hk_acts:
		var a: Dictionary = a_v as Dictionary
		sum_cells += session.cargo_stack_cells_units(String(a["good_id"]), int(a["qty_units"]))
	_assert_true(sum_cells <= cap_int, "一鍵買入當地特產總佔艙不可超過船艙容量 (sum=%d, cap=%d)" % [sum_cells, cap_int])

	var sched_txt: String = _collect_texts(ar)
	_assert_true(sched_txt.contains("預估 ") and sched_txt.contains(" 件（") and sched_txt.contains(" 格）"), "排程買入列應標明「預估 X 件（Y 格）」")
	_assert_true(not sched_txt.contains(".0 格"), "佔艙與體積不得出現 .0 假小數")

	# 切到站 2（長崎）測「一鍵加入非特產」
	ar.call("_on_stop_selected_on_map", 1)
	await process_frame
	var btn_sell_non: Button = ctrls["btn_quick_sell_non_spec"] as Button
	_assert_true(btn_sell_non != null, "應有「一鍵加入非特產」按鈕")
	btn_sell_non.pressed.emit()
	await process_frame
	var ng_acts: Array = (ar.get_draft_snapshot()["stops"][1] as Dictionary)["actions"] as Array
	_assert_true(not ng_acts.is_empty(), "按下「一鍵加入非特產」後應批次新增賣出動作")
	for a_v in ng_acts:
		_assert_true(not bool((a_v as Dictionary).get("protect_cost_basis", true)), "一鍵賣出預設應維持 protect_cost_basis=false")

	# ----------------------------------------------------------------
	# 4. 商棧裝船：自家工坊 10 日原料保留底線計算與寫入
	# ----------------------------------------------------------------
	session.execute_establish_player_warehouse("hongkong")
	var build_ws_res: Dictionary = session.execute_build_player_workshop("hongkong", "linen_cloth")
	var ws_raw_gid: String = "raw_hemp"
	var ws_dem: Dictionary = session.player_workshop_raw_material_daily_demand("hongkong", ws_raw_gid)
	if bool(build_ws_res.get("ok", false)) and bool(ws_dem.get("has_demand", false)):
		ar.call("_on_stop_selected_on_map", 0)
		await process_frame
		ar.call("_add_typed_action", AutoRoute.ACTION_LOAD_FROM_WAREHOUSE)
		await process_frame
		var draft_hk: Dictionary = ar.get_draft_snapshot()
		var acts_hk: Array = draft_hk["stops"][0]["actions"] as Array
		var last_idx: int = acts_hk.size() - 1
		acts_hk[last_idx]["good_id"] = ws_raw_gid
		ar.set("_draft_stops", draft_hk["stops"])
		ar.call("_render_schedule_tab")
		await process_frame
		var keep_btn: Button = _find_button_by_prefix(ar, "BtnKeepWorkshopRaw_")
		_assert_true(keep_btn != null, "本城有自家工坊需用此原料時應顯示「保留 10 日工坊原料」按鈕")
		if keep_btn != null:
			keep_btn.pressed.emit()
			await process_frame
			var after_d: Dictionary = ar.get_draft_snapshot()
			var saved_act: Dictionary = after_d["stops"][0]["actions"][last_idx] as Dictionary
			_assert_true(bool(saved_act.get("keep_floor_enabled", false)), "點擊後應開啟 keep_floor_enabled")
			_assert_eq_int(int(saved_act.get("keep_floor_units", 0)), int(ws_dem["reserve_units"]), "點擊後應精準寫入 10 日原料保留件數")
	else:
		# 驗證即使未建工坊 API 仍回傳安全無需求結構
		_assert_true(not bool(ws_dem.get("has_demand", true)) or int(ws_dem.get("reserve_units", 0)) > 0, "工坊原料查詢 API 應回傳合法結構")

	ar.close_modal()
	await process_frame

	# ----------------------------------------------------------------
	# 5. FleetSidebar 跨小時物件池實例穩定度 ＋ 背景自動存檔無損讀回
	# ----------------------------------------------------------------
	var sidebar: FleetSidebar = screen.get_fleet_sidebar() as FleetSidebar
	sidebar.set_active_tab(FleetSidebar.TAB_LIST)
	await process_frame
	var cards_box: VBoxContainer = sidebar.get_controls()["list_cards_box"] as VBoxContainer
	var first_id_before: int = cards_box.get_child(0).get_instance_id() if cards_box.get_child_count() > 0 else -1
	_assert_true(first_id_before != -1, "FleetSidebar 列表至少應有一個節點")
	for _h in range(5):
		screen.step_tick_with_hooks()
		await process_frame
	var first_id_after: int = cards_box.get_child(0).get_instance_id() if cards_box.get_child_count() > 0 else -2
	_assert_eq_int(first_id_after, first_id_before, "減負後連續推進 5 小時 FleetSidebar 卡片節點 get_instance_id() 必須保持穩定")

	# 觸發背景自動存檔並讀回比對
	var expect_day: int = session.world().current_day()
	var expect_tick: int = session.world().current_tick()
	var expect_silver: int = session.player_silver_raw()
	var ar_save: Dictionary = screen.trigger_autosave_now(1766401234, false)
	_assert_true(bool(ar_save.get("ok", false)), "背景自動存檔應成功啟動")
	var bg_res: Dictionary = save_mgr.wait_for_pending_autosave()
	_assert_true(bool(bg_res.get("ok", false)), "背景自動存檔執行緒應順利完寫")
	var saved_slot_id: String = String(ar_save.get("slot_id", "auto_1"))

	var sess2 := GameSession.new()
	var ld_res: Dictionary = save_mgr.load_from_slot(sess2, saved_slot_id)
	_assert_true(bool(ld_res.get("ok", false)), "背景自動存檔應可無損讀回: %s" % String(ld_res.get("error", "")))
	_assert_eq_int(sess2.world().current_day(), expect_day, "讀回 day_index 應 0 誤差")
	_assert_eq_int(sess2.world().current_tick(), expect_tick, "讀回 tick_index 應 0 誤差")
	_assert_eq_int(sess2.player_silver_raw(), expect_silver, "讀回 player_silver_raw 應 0 誤差")

	save_mgr.clear_all_saves_for_test()
	screen.queue_free()
	await process_frame

	if _fails.is_empty():
		print("[PASS] G13 AutoRoute Map & Perf Smoke: %d/%d checks passed" % [_checks, _checks])
		quit(0)
	else:
		print("[FAIL] G13 AutoRoute Map & Perf Smoke: %d failed / %d total" % [_fails.size(), _checks])
		for f in _fails:
			print("  - " + f)
		quit(1)
