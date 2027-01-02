extends SceneTree
## G30A 黑盒盲測 P0/P1/關鍵 P2 缺陷與互動斷點修復專項無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const SaveLoadModal = preload("res://ui/common/save_load_modal.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_g30a_test"

var _fails: Array = []
var _depart_signal_port: String = ""
var _market_signal_port: String = ""


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got=%d, want=%d)" % [msg, got, want])


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got='%s', want='%s')" % [msg, got, want])


func _clean_dir(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var fn: String = dir.get_next()
	while not fn.is_empty():
		if not dir.current_is_dir():
			dir.remove(fn)
		fn = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _find_button_by_name(node: Node, target_name: String) -> Button:
	if node is Button and node.name == target_name:
		return node as Button
	for ch in node.get_children():
		var found: Button = _find_button_by_name(ch, target_name)
		if found != null:
			return found
	return null


func _collect_label_texts(node: Node, out: Array) -> void:
	if node is Label:
		out.append((node as Label).text)
	elif node is RichTextLabel:
		out.append((node as RichTextLabel).text)
	for ch in node.get_children():
		_collect_label_texts(ch, out)


func _assert_five_redlines(world, label_prefix: String) -> void:
	var acct_eng = world.accounting_engine()
	var ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(ctx)
	_assert_eq_int(int(cash_recon.get("max_abs_diff_raw", -1)), 0, "%s 現金調節誤差應為 0" % label_prefix)
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "%s 船隊對商會誤差應為 0" % label_prefix)
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "%s 城主雙分部誤差應為 0" % label_prefix)


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	_clean_dir(TEST_SAVE_DIR)

	var assets: AssetProvider = UiRegistry.get_assets()
	var tb: ThemeBuilder = UiRegistry.get_theme_builder()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "G30A 商號",
	})
	_assert_true(bool(start_res.get("ok", false)), "開局建立 G30A 測試局應成功")
	var world = session.world()
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	_assert_true(fl != null, "應存在初始玩家船隊")

	# ── 1. 手動存檔＋覆蓋存檔按鈕連點不崩潰＋1-based 存檔日數 ──
	var save_mgr := SaveSlotManager.new(TEST_SAVE_DIR)
	var sl_modal := SaveLoadModal.new()
	root.add_child(sl_modal)
	sl_modal.setup(assets, tb, save_mgr)
	sl_modal.open_modal(SaveLoadModal.MODE_SAVE, session, {}, true)
	await process_frame
	var btn_save_01: Button = _find_button_by_name(sl_modal, "BtnSave_slot_01")
	_assert_true(btn_save_01 != null, "SaveLoadModal 應存在 BtnSave_slot_01")
	if btn_save_01 != null:
		btn_save_01.pressed.emit()
		await process_frame
		var btn_save_01_b: Button = _find_button_by_name(sl_modal, "BtnSave_slot_01")
		_assert_true(btn_save_01_b != null, "首次存檔後應重建 BtnSave_slot_01")
		if btn_save_01_b != null:
			btn_save_01_b.pressed.emit()
			await process_frame
	var slot_meta: Dictionary = {}
	for sm_v in save_mgr.list_manual_slots():
		var sm: Dictionary = sm_v
		if String(sm.get("slot_id", "")) == "slot_01":
			slot_meta = sm
			break
	_assert_eq_int(int(slot_meta.get("day_display", -1)), 1, "開局首日存檔 meta day_display 應為 1（1-based）")
	var sl_texts: Array = []
	_collect_label_texts(sl_modal, sl_texts)
	var joined_sl: String = "\n".join(PackedStringArray(sl_texts))
	_assert_true("第1日" in joined_sl or "第 1 日" in joined_sl, "存檔列表應顯示第1日（非第0日）")
	_assert_true(not ("第0日" in joined_sl) and not ("第 0 日" in joined_sl), "存檔列表不得出現第0日")
	sl_modal.queue_free()
	await process_frame

	# ── 2. 新局預設暫停（WorldMapScreen） ──
	UiRegistry.set_session(session)
	var wms_scene: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	var wms := wms_scene.instantiate()
	root.add_child(wms)
	await process_frame
	await process_frame
	_assert_eq_int(session.sim_speed(), 0, "新局進場預設模擬速度應為 0（暫停）")
	wms.queue_free()
	await process_frame

	# ── 3. PortInfoPopup 外港「派船前往（右鍵）」／本港「港市交易」 ──
	var popup := PortInfoPopup.new()
	root.add_child(popup)
	popup.setup(session, assets, tb)
	popup.set_selected_fleet_id(fid)
	_depart_signal_port = ""
	_market_signal_port = ""
	popup.connect("depart_requested", func(pid: String) -> void: _depart_signal_port = pid)
	popup.connect("market_requested", func(pid: String) -> void: _market_signal_port = pid)
	popup.open_for_port("yuegang")
	await process_frame
	var btn_dep: Button = _find_button_by_name(popup, "BtnDepartToPort")
	_assert_true(btn_dep != null and btn_dep.visible, "外港 PortInfoPopup 應顯示 BtnDepartToPort")
	if btn_dep != null:
		_assert_true("派船前往" in btn_dep.text, "外港主鈕應標示「派船前往」")
		btn_dep.pressed.emit()
		_assert_eq_str(_depart_signal_port, "yuegang", "點擊派船前往應發出 depart_requested('yuegang')")
	popup.open_for_port("hongkong")
	await process_frame
	var btn_mkt: Button = _find_button_by_name(popup, "BtnOpenPortMarket")
	_assert_true(btn_mkt != null and btn_mkt.visible, "停泊本港 PortInfoPopup 應顯示 BtnOpenPortMarket")
	if btn_mkt != null:
		_assert_true("港市交易" in btn_mkt.text, "本港按鈕應標示「港市交易」")
		btn_mkt.pressed.emit()
		_assert_eq_str(_market_signal_port, "hongkong", "點擊港市交易應發出 market_requested('hongkong')")
	popup.queue_free()
	await process_frame

	# ── 4. AutoRoute 核心：連空暫停後 resume() 不秒停＋AutoRouteModal 一鍵雙港範本 ──
	var buy_act: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_BUY_FROM_MARKET, "rice", 1000, "100", null, null, false, 0,
		AutoRoute.ACTION_MODE_FIXED, 1000, 0, 0
	)
	var sell_act: Dictionary = AutoRoute.make_action(
		AutoRoute.ACTION_SELL_TO_MARKET, "rice", null, "0", null, null, false, 0,
		AutoRoute.ACTION_MODE_FULL, null, 0, 0
	)
	var ar_stops: Array = [
		AutoRoute.make_stop("hongkong", [buy_act]),
		AutoRoute.make_stop("yuegang", [sell_act]),
	]
	var ar: AutoRoute.RouteController = AutoRoute.create_route(
		ar_stops, world.sea_chart(), 1, true, true, null, null, "G30A 測試", -1, 20,
		AutoRoute.CREW_REFILL_NONE, false, AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW,
		0, true, 2
	)
	_assert_true(ar != null, "應成功建立自動航線實例")
	fl._current_port_id = "yuegang"
	fl.set_dock_timing_state(100, 0, 0)
	ar._last_sell_executed_arrived_tick = 100
	ar._last_buy_executed_arrived_tick = 100
	ar.mark_loop_checked_for_arrival(100)
	# 模擬兩圈空跑觸發暫停
	ar._consecutive_empty_loops = 1
	ar.complete_loop_check("yuegang", 100, 1)
	_assert_true(not ar.enabled(), "連續兩圈空跑應暫停")
	_assert_eq_str(ar.last_pause_reason(), AutoRoute.PAUSE_REASON_EMPTY_LOOPS, "暫停原因應為空圈")
	ar.resume()
	_assert_true(ar.enabled(), "resume() 後應重新啟用")
	_assert_eq_int(ar.consecutive_empty_loops(), 0, "resume() 應重置 consecutive_empty_loops 為 0")
	_assert_eq_str(ar.last_pause_reason(), "", "resume() 應清空 last_pause_reason")
	var exec_res: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		fl, ar, world.get_city("yuegang").market(),
		world.get_player_warehouse("yuegang", session.player_id()),
		world.ledger(), 1, 120, 4, null, [1, 1], Callable(), null, world, world.tavern_manager()
	)
	var ar_err: String = preload("res://core/num/int128_math.gd").take_error()
	_assert_true(ar.enabled(), "末站 resume() 後同次抵達不得再秒停")
	var next_pid_v: Variant = exec_res.get("next_port_id", null)
	var next_pid: String = "" if next_pid_v == null else str(next_pid_v)
	_assert_eq_str(next_pid, "hongkong", "末站 resume() 後應立即推進並拔錨回香港 (err=%s, res=%s, owner=%s, port=%s, idx=%d)" % [ar_err, str(exec_res), str(fl.owner_account_ref), str(fl.current_port_id), ar.current_stop_index()])

	# 恢復船隊回香港供後續造船交料測試
	fl._current_port_id = "hongkong"
	fl.set_dock_timing_state(0, 0, 0)

	# 4b. AutoRouteModal 一鍵雙港往返範本按鈕
	var ar_modal := AutoRouteModal.new()
	root.add_child(ar_modal)
	ar_modal.setup(session, assets, tb)
	ar_modal.open_modal(fid)
	await process_frame
	var btn_shuttle: Button = _find_button_by_name(ar_modal, "BtnApplyShuttleTemplate")
	_assert_true(btn_shuttle != null, "AutoRouteModal 應提供一鍵套用雙港往返範本按鈕")
	ar_modal.queue_free()
	await process_frame

	# ── 5. ShipyardModal 備料特產港提示＋本港船艙／商棧一鍵交料 ──
	var ord_res: Dictionary = session.execute_shipyard_order_ship("hongkong", "shachuan")
	_assert_true(bool(ord_res.get("ok", false)), "香港下單訂造沙船應成功: %s" % str(ord_res))
	var ord_id: String = String(ord_res.get("order_id", ""))
	# 確認剛下單（pending）時 ShipyardModal 即已顯示缺料特產港提示
	var sy_modal_p := ShipyardModal.new()
	root.add_child(sy_modal_p)
	sy_modal_p.setup(session, assets, tb)
	sy_modal_p.open_modal("hongkong", fid)
	await process_frame
	var sy_p_texts: Array = []
	_collect_label_texts(sy_modal_p, sy_p_texts)
	_assert_true("缺料提示" in "\n".join(PackedStringArray(sy_p_texts)), "ShipyardModal 剛下單(pending)即應顯示缺料提示")
	sy_modal_p.queue_free()
	await process_frame

	# 推進 1 tick 使船塢啟動訂單並掛出收購單（gathering_materials）
	world.advance_tick()
	var sy_ov_before: Dictionary = session.build_shipyard_overview_data("hongkong")
	var found_order: Dictionary = {}
	for o_v in (sy_ov_before.get("player_orders", []) as Array):
		var od: Dictionary = o_v
		if String(od.get("order_id", "")) == ord_id:
			found_order = od
			break
	_assert_true(not found_order.is_empty(), "shipyard overview 應包含新訂沙船單")
	var target_mat_gid: String = ""
	for mr_v in (found_order.get("material_rows", []) as Array):
		var mr: Dictionary = mr_v
		if int(mr.get("remaining_raw", 0)) > 0:
			target_mat_gid = String(mr.get("good_id", ""))
			_assert_true(not String(mr.get("specialty_ports_text", "")).is_empty(), "缺料 %s 應顯示特產港提示" % target_mat_gid)
			break
	_assert_true(not target_mat_gid.is_empty(), "沙船訂單應至少有一項缺料")
	var p_wh = world.get_player_warehouse("hongkong", session.player_id())
	if p_wh != null and not target_mat_gid.is_empty():
		var qs: int = session.qty_scale()
		var buy_r: Dictionary = session.execute_warehouse_buy("hongkong", target_mat_gid, 1)
		if bool(buy_r.get("ok", false)):
			var sy_ov_mid: Dictionary = session.build_shipyard_overview_data("hongkong")
			var can_sup: bool = false
			for o_v2 in (sy_ov_mid.get("player_orders", []) as Array):
				if String((o_v2 as Dictionary).get("order_id", "")) == ord_id:
					can_sup = bool((o_v2 as Dictionary).get("can_supply_local", false))
			_assert_true(can_sup, "本港商棧持有缺料時 can_supply_local 應為 true")
			var sup_res: Dictionary = session.execute_shipyard_supply_order_materials("hongkong", ord_id)
			_assert_true(bool(sup_res.get("ok", false)), "本港商棧一鍵交料應成功: %s" % str(sup_res))
			_assert_true(int(sup_res.get("delivered_qty_raw", 0)) >= qs, "交料數量應 >= 1 件")
			_assert_five_redlines(world, "Shipyard 一鍵商棧交料")
		else:
			print("[INFO] 香港市場暫無 %s 可買供一鍵商棧交料，改略過購買步驟: %s" % [target_mat_gid, str(buy_r)])

	var sy_modal := ShipyardModal.new()
	root.add_child(sy_modal)
	sy_modal.setup(session, assets, tb)
	sy_modal.open_modal("hongkong", fid)
	await process_frame
	var sy_texts: Array = []
	_collect_label_texts(sy_modal, sy_texts)
	var joined_sy: String = "\n".join(PackedStringArray(sy_texts))
	_assert_true("缺料提示" in joined_sy, "ShipyardModal 備料缺貨應顯示缺料提示")
	sy_modal.queue_free()
	await process_frame

	# ── 6. AccountingModal 切換「天下商號榜」跨日後切回即時刷新 ──
	var acc_modal := AccountingModal.new()
	root.add_child(acc_modal)
	acc_modal.setup(session, assets, tb)
	acc_modal.open_modal()
	await process_frame
	var pl_before: Dictionary = acc_modal._last_report_data.get("player_ledger", {}) as Dictionary
	var cash_before: int = int(pl_before.get("ending_cash_raw", 0))
	var ob_before: Dictionary = pl_before.get("owner_bucket", {}) as Dictionary
	var wages_before: int = int(ob_before.get("crew_wages_raw", 0))
	acc_modal.set_active_tab(AccountingModal.TAB_MERCHANTS)
	await process_frame
	var sd1: Dictionary = session.step_day()
	var sd2: Dictionary = session.step_day()
	_assert_eq_int(int(sd2.get("settlement", {}).get("money_conservation", {}).get("imbalance_raw", -1)), 0, "推進 2 日後全圖金錢守恆應為 0")
	_assert_true(bool(sd2.get("settlement", {}).get("global_goods_conservation", {}).get("ok", false)), "推進 2 日後全球貨物守恆應為 ok")
	_assert_true(bool(sd1.get("ok", false)) and bool(sd2.get("ok", false)), "推進 2 日應成功")
	acc_modal.set_active_tab(AccountingModal.TAB_OVERVIEW)
	await process_frame
	var pl_after: Dictionary = acc_modal._last_report_data.get("player_ledger", {}) as Dictionary
	var cash_after: int = int(pl_after.get("ending_cash_raw", 0))
	var ob_after: Dictionary = pl_after.get("owner_bucket", {}) as Dictionary
	var wages_after: int = int(ob_after.get("crew_wages_raw", 0))
	_assert_true(cash_after != cash_before or wages_after != wages_before, "切回本號損益與資產後應重算最新一日報表 (cash %d->%d, wages %d->%d)" % [cash_before, cash_after, wages_before, wages_after])
	var acc_texts: Array = []
	_collect_label_texts(acc_modal, acc_texts)
	if acc_modal.has_method("set_finance_subtab"):
		acc_modal.set_finance_subtab(1)
		await process_frame
	for ctrl_v in acc_modal.find_children("*", "Control", true, false):
		var tip_s: String = (ctrl_v as Control).tooltip_text
		if not tip_s.is_empty():
			acc_texts.append(tip_s)
	var joined_acc: String = "\n".join(PackedStringArray(acc_texts))
	_assert_true(("口徑" in joined_acc) or ("商稅" in joined_acc), "AccountingModal 應於標題懸停 Tooltip 保留稅務口徑說明")
	acc_modal.queue_free()
	await process_frame

	_clean_dir(TEST_SAVE_DIR)
	if _fails.is_empty():
		print("[G30A-Smoke] PASS (all assertions green)")
		quit(0)
	else:
		print("[G30A-Smoke] FAIL (%d errors)" % _fails.size())
		quit(1)
