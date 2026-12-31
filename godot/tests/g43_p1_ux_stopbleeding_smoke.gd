extends SceneTree
## G43-P1 UX 與卡死止血專項回歸測試（6 項根因修復）：
##   1. AUTO 賣出 protect_cost_basis = false 時低於成本價可止損成交；= true 時阻擋虧損賣出。
##   2. 航行中壓艙清艙按鈕（卸入本港商棧 / 市價出清非排程餘貨）保持可見且為 disabled＋明確 Tooltip。
##   3. shipyard_modal 在 1280×720 與 1920×1080 下視口夾限不溢位，且多艘船艦時「拆出新隊」按鈕可見可到達。
##   4. save_load_modal 覆蓋／讀檔確認框初始聚焦確認鈕、按 Enter 執行確認、按 Esc 取消；刪除確認框維持聚焦取消鈕。
##   5. 沉船（remove_fleet）後新建艦隊編號嚴格單調遞增（不復用 player_fleet_1），跨存讀檔與舊存檔向後相容皆成立。
##   6. auto_route_modal 點擊海圖城市、特產晶片與一鍵按鈕前後：外框位移／尺寸差為 0.0 px，且兩處捲軸不異常歸零。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRouteModalScript = preload("res://ui/world_map/auto_route_modal.gd")
const ShipyardModalScript = preload("res://ui/world_map/shipyard_modal.gd")
const SaveLoadModalScript = preload("res://ui/common/save_load_modal.gd")

const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G43-P1-FAIL] " + msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%s expected=%s)" % [msg, str(actual), str(expected)])


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	call_deferred("_run_all")
	return false


func _make_key_event(keycode: Key) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.pressed = true
	ev.echo = false
	ev.keycode = keycode
	ev.physical_keycode = keycode
	return ev


func _run_all() -> void:
	UIMotion.set_instant_mode(true)
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	root.size = Vector2i(1280, 720)

	var assets := AssetProvider.new()
	var tb := ThemeBuilder.new(assets)

	var gs := GameSession.new()
	var init_res: Dictionary = gs.start_new_game(TEST_SEED, {
		"firm_name": "止血驗收號",
		"home_port_id": TEST_HOME_PORT,
		"starting_silver": "200000",
	})
	_assert_true(bool(init_res.get("ok", false)), "新遊戲啟動應成功: %s" % str(init_res))

	# ── 1. AUTO 賣出 protect_cost_basis 雙路徑（預估＋執行） ──
	_test_auto_sell_dual_path(gs)

	# ── 5. 沉船後新建船隊編號嚴格單調遞增＋存讀檔持久化＋舊檔相容 ──
	_test_monotonic_fleet_id()

	# ── 2 & 6. auto_route_modal 航行中壓艙按鈕＋外框零位移＋捲軸不歸零 ──
	await _test_auto_route_modal_ballast_and_stability(gs, assets, tb)

	# ── 3. shipyard_modal 視口夾限（1280×720 / 1920×1080）＋多船「拆出新隊」可見可到達 ──
	await _test_shipyard_modal_clamp_and_split(gs, assets, tb)

	# ── 4. save_load_modal 確認框焦點＋Enter/Esc 行為 ──
	await _test_save_load_confirm_focus_and_keys(gs, assets, tb)

	if _failures.is_empty():
		print("[G43-P1-PASS] All 6 stop-bleeding checks passed.")
		quit(0)
	else:
		print("[G43-P1-FAIL] %d failure(s):" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)


func _test_auto_sell_dual_path(gs: GameSession) -> void:
	var w = gs.world()
	var qs: int = gs.qty_scale()
	var fid: String = gs.player_initial_fleet_id()
	var fl = w.fleet_registry().get_fleet(fid)
	_assert_true(fl != null, "應取得初始船隊")
	if fl == null:
		return

	# 同港買入後立即賣回，天然低於含稅成本均價（買賣價差＋稅率）
	var buy_res: Dictionary = w.player_buy_for_fleet(fid, "tea", 10 * qs)
	_assert_true(bool(buy_res.get("ok", false)), "買入 10 件茶葉應成功: %s" % str(buy_res))
	var hk_mkt = w.get_city(TEST_HOME_PORT).market()
	var hk_wh = w.get_player_warehouse(TEST_HOME_PORT, gs.player_id())
	var per_sp: Dictionary = w.config().get("per_good_cargo_spaces", {}) as Dictionary
	var def_sp = w.config().get("default_good_cargo_space", [1, 1])
	var sell_cb: Callable = Callable(w, "_auto_sell_unified")

	var cfg_prot: Dictionary = {
		"route_name": "G43保本測試",
		"enabled": true,
		"smart_hold_reserve": false,
		"stops": [
			{"port_id": TEST_HOME_PORT, "actions": [
				{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO, "protect_cost_basis": true, "min_margin_bps": 0},
			]},
			{"port_id": "sakai", "actions": []},
		],
	}
	w.configure_player_auto_route(fid, cfg_prot)
	var route_prot: AutoRoute.RouteController = w.get_player_auto_route(fid)
	var plan_prot: Dictionary = AutoRoute.compute_stop_plan(
		fl, route_prot, 0, hk_mkt, hk_wh, per_sp, def_sp, w
	)
	var ap_prot: Dictionary = (plan_prot["action_plans"] as Array)[0] as Dictionary
	_assert_eq(int(ap_prot.get("est_qty_raw", -1)), 0, "protect_cost_basis=true 預估應阻擋虧損賣出")
	_assert_true(String(ap_prot.get("reason_zh", "")).contains("保本"), "protect_cost_basis=true 原因應提及保本")

	var exec_prot: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		fl, route_prot, hk_mkt, hk_wh, w.ledger(), 1, w.current_tick(), 2, per_sp, def_sp, sell_cb, w.hull_repair_manager(), w
	)
	_assert_true(bool(exec_prot.get("ok", false)), "protect_cost_basis=true 執行應成功不報錯")
	var rec_p: Dictionary = (exec_prot.get("records", []) as Array)[0] as Dictionary
	_assert_eq(int(rec_p.get("executed_qty_raw", -1)), 0, "protect_cost_basis=true 執行應賣出 0 件")

	var cfg_loss: Dictionary = {
		"route_name": "G43止損測試",
		"enabled": true,
		"smart_hold_reserve": false,
		"stops": [
			{"port_id": TEST_HOME_PORT, "actions": [
				{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO, "protect_cost_basis": false, "min_margin_bps": 0},
			]},
			{"port_id": "sakai", "actions": []},
		],
	}
	w.configure_player_auto_route(fid, cfg_loss)
	var route_loss: AutoRoute.RouteController = w.get_player_auto_route(fid)
	var plan_loss: Dictionary = AutoRoute.compute_stop_plan(
		fl, route_loss, 0, hk_mkt, hk_wh, per_sp, def_sp, w
	)
	var ap_loss: Dictionary = (plan_loss["action_plans"] as Array)[0] as Dictionary
	_assert_true(int(ap_loss.get("est_qty_raw", 0)) > 0, "protect_cost_basis=false 預估應允許止損賣出")
	_assert_true(String(ap_loss.get("reason_zh", "")).contains("止損"), "protect_cost_basis=false 原因應提及止損")

	var exec_loss: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		fl, route_loss, hk_mkt, hk_wh, w.ledger(), 1, w.current_tick(), 2, per_sp, def_sp, sell_cb, w.hull_repair_manager(), w
	)
	_assert_true(bool(exec_loss.get("ok", false)), "protect_cost_basis=false 執行應成功")
	var rec_l: Dictionary = (exec_loss.get("records", []) as Array)[0] as Dictionary
	_assert_true(int(rec_l.get("executed_qty_raw", 0)) > 0, "protect_cost_basis=false 執行應實際止損成交")
	_assert_true(int(rec_l.get("executed_qty_raw", 0)) <= 10 * qs, "止損賣出不應超出現貨")
	_assert_eq(w.ledger().verify_conservation()["imbalance_raw"], 0, "止損交易後帳本必須嚴格守恆")


func _test_monotonic_fleet_id() -> void:
	var gs2 := GameSession.new()
	var r0: Dictionary = gs2.start_new_game(TEST_SEED, {
		"firm_name": "序號驗收號",
		"home_port_id": TEST_HOME_PORT,
		"starting_silver": "100000",
	})
	_assert_true(bool(r0.get("ok", false)), "序號測試新遊戲應成功")
	var reg = gs2.world().fleet_registry()
	# 模擬沉船移除初始艦隊 player_fleet_1
	reg.remove_fleet("player_fleet_1")
	_assert_true(reg.get_fleet("player_fleet_1") == null, "沉船後 player_fleet_1 應已自註冊表移除")

	var id_a: String = gs2._next_player_fleet_id()
	var id_b: String = gs2._next_player_fleet_id()
	_assert_eq(id_a, "player_fleet_2", "沉船後新建船隊不得復用 player_fleet_1，應為 player_fleet_2")
	_assert_eq(id_b, "player_fleet_3", "再次新建船隊應嚴格遞增為 player_fleet_3")

	# 跨存讀檔持久化驗證
	var sav_bundle: Dictionary = gs2.export_session_save_dict("seq_test", {}, 1700000000, "manual")
	_assert_true(bool(sav_bundle.get("ok", false)), "匯出存檔應成功")
	var sav: Dictionary = sav_bundle.get("save_dict", {}) as Dictionary
	var ui_st: Dictionary = gs2.ui_session_save_state({})
	_assert_eq(int(ui_st.get("next_player_fleet_seq", -1)), 4, "ui_session_save_state 應保存 next_player_fleet_seq=4")

	var gs_load := GameSession.new()
	var lr: Dictionary = gs_load.load_session_from_save_dict(sav)
	_assert_true(bool(lr.get("ok", false)), "讀檔應成功: %s" % str(lr))
	var id_c: String = gs_load._next_player_fleet_id()
	_assert_eq(id_c, "player_fleet_4", "讀檔後應續接 player_fleet_4，不回繞")

	# 舊存檔向後相容：移除 next_player_fleet_seq 後應從現存最大編號 + 1 初始化
	var legacy_sav: Dictionary = sav.duplicate(true)
	if legacy_sav.has("ui_session_state") and legacy_sav["ui_session_state"] is Dictionary:
		(legacy_sav["ui_session_state"] as Dictionary).erase("next_player_fleet_seq")
	var gs_leg := GameSession.new()
	var llr: Dictionary = gs_leg.load_session_from_save_dict(legacy_sav)
	_assert_true(bool(llr.get("ok", false)), "舊存檔讀取應成功")
	_assert_eq(gs_leg._next_player_fleet_id(), "player_fleet_2", "缺序號舊檔應從現存最大編號+1初始化（此處 player_fleet_1 為 initial -> 2）")


func _test_auto_route_modal_ballast_and_stability(gs: GameSession, assets: AssetProvider, tb: ThemeBuilder) -> void:
	# 買入一項貨品形成壓艙餘貨
	gs.world().player_buy_for_fleet(gs.player_initial_fleet_id(), "sugar", 5 * gs.qty_scale())

	var modal = AutoRouteModalScript.new()
	modal.setup(gs, assets, tb)
	root.add_child(modal)
	await process_frame
	await process_frame

	root.size = Vector2i(1280, 720)
	modal.open_modal(gs.player_initial_fleet_id())
	await process_frame
	await process_frame

	# 先確認航行狀態下壓艙清艙按鈕可見、disabled、且含「航行中」Tooltip
	var fl = gs.world().fleet_registry().get_fleet(gs.player_initial_fleet_id())
	var orig_status = fl.status
	var orig_port = fl.current_port_id
	fl._status = Fleet.STATUS_SAILING
	fl._current_port_id = null
	modal.add_stop("hongkong")
	modal.add_stop("sakai")
	modal.set_active_tab(1)
	await process_frame
	await process_frame

	var btn_unload: Button = modal.find_child("BtnUnloadBallastToWarehouse", true, false) as Button
	var btn_sell: Button = modal.find_child("BtnSellBallastToMarket", true, false) as Button
	_assert_true(btn_unload != null and btn_unload.visible, "航行中且有未排程壓艙餘貨時卸棧鈕應保持可見")
	_assert_true(btn_sell != null and btn_sell.visible, "航行中且有未排程壓艙餘貨時市價出清鈕應保持可見")
	if btn_unload != null:
		_assert_true(btn_unload.disabled, "航行中卸棧鈕應為 disabled")
		_assert_true(btn_unload.tooltip_text.contains("航行中"), "航行中卸棧鈕 Tooltip 應說明航行中")
	if btn_sell != null:
		_assert_true(btn_sell.disabled, "航行中市價出清鈕應為 disabled")
		_assert_true(btn_sell.tooltip_text.contains("航行中"), "航行中市價出清鈕 Tooltip 應說明航行中")

	# 還原停泊狀態，切換至 1920×1080 測外框零位移與捲軸穩定
	fl._status = orig_status
	fl._current_port_id = orig_port
	root.size = Vector2i(1920, 1080)
	await process_frame
	await process_frame

	var frame: PanelContainer = modal.get_frame_panel()
	var rect_before: Rect2 = frame.get_global_rect()

	# 新增數站使 _chain_scroll 可捲動
	for extra_pid in ["yuegang", "ningbo", "dengzhou", "busan", "nagasaki", "naha", "manila", "hoian"]:
		modal.add_stop(extra_pid)
	await process_frame
	await process_frame

	var chain_sc: ScrollContainer = modal._chain_scroll
	var sched_sc: ScrollContainer = modal._schedule_scroll
	modal._on_stop_selected_on_map(0)
	await process_frame
	await process_frame

	# 填滿多項動作讓 _schedule_scroll 具有捲動高度
	modal._on_quick_sell_non_specialty()
	await process_frame
	await process_frame
	var sched_vb: VScrollBar = sched_sc.get_v_scroll_bar() if sched_sc != null else null
	if sched_vb != null and sched_vb.max_value > sched_vb.page + 10.0:
		sched_sc.scroll_vertical = 80
	var chain_vb: VScrollBar = chain_sc.get_v_scroll_bar() if chain_sc != null else null
	if chain_vb != null and chain_vb.max_value > chain_vb.page + 10.0:
		chain_sc.scroll_vertical = 40
	await process_frame
	var saved_sy: int = sched_sc.scroll_vertical if sched_sc != null else 0
	var saved_cy: int = chain_sc.scroll_vertical if chain_sc != null else 0
	var rect_mid: Rect2 = frame.get_global_rect()

	# 點擊特產晶片 / 一鍵買入特產 / 切換海圖站點
	modal._on_quick_buy_local_specialties()
	await process_frame
	await process_frame
	var rect_after_spec: Rect2 = frame.get_global_rect()
	_assert_true(rect_after_spec.position.distance_to(rect_mid.position) <= 0.01, "一鍵買入特產前後外框位移應為 0px (before=%s after=%s)" % [str(rect_mid), str(rect_after_spec)])
	_assert_true(rect_after_spec.size.distance_to(rect_mid.size) <= 0.01, "一鍵買入特產前後外框尺寸差應為 0px")
	if saved_sy > 0:
		_assert_true(sched_sc.scroll_vertical > 0, "一鍵買入特產後 _schedule_scroll 不應歸零 (before=%d after=%d)" % [saved_sy, sched_sc.scroll_vertical])

	modal._quick_buy_good("silk")
	await process_frame
	await process_frame
	var rect_after_chip: Rect2 = frame.get_global_rect()
	_assert_true(rect_after_chip.position.distance_to(rect_mid.position) <= 0.01 and rect_after_chip.size.distance_to(rect_mid.size) <= 0.01, "點擊單項加入後外框位移／尺寸差應為 0px")

	modal._on_stop_selected_on_map(1)
	await process_frame
	await process_frame
	var rect_after_map: Rect2 = frame.get_global_rect()
	_assert_true(rect_after_map.position.distance_to(rect_before.position) <= 0.01 and rect_after_map.size.distance_to(rect_before.size) <= 0.01, "點擊海圖切換站點前後外框位移／尺寸差應為 0px")
	if saved_cy > 0:
		_assert_true(chain_sc.scroll_vertical > 0, "切換站點後 _chain_scroll 不應歸零 (before=%d after=%d)" % [saved_cy, chain_sc.scroll_vertical])

	# 檢查 Tooltip 無斜線與管道符
	var all_btns: Array = modal.find_children("*", "Button", true, false)
	for bv in all_btns:
		var bt: Button = bv as Button
		if bt.name.begins_with("BtnMode_auto_"):
			_assert_true(not bt.tooltip_text.contains("/") and not bt.tooltip_text.contains("／") and not bt.tooltip_text.contains("|") and not bt.tooltip_text.contains("｜"), "AUTO tooltip 禁含斜線與管道符: %s" % bt.tooltip_text)

	root.remove_child(modal)
	modal.queue_free()


func _test_shipyard_modal_clamp_and_split(gs: GameSession, assets: AssetProvider, tb: ThemeBuilder) -> void:
	var w = gs.world()
	var fid: String = gs.player_initial_fleet_id()
	var reg = w.fleet_registry()
	var fl_sy = reg.get_fleet(fid)
	var base_ship: Dictionary = (fl_sy.ships[0] as Dictionary)
	# 加入 3 艘額外船艦（共 4 艘）確保超過舊版 340px 截斷線
	for k in range(3):
		var ship_d: Dictionary = base_ship.duplicate(true)
		ship_d["ship_id"] = "g43_extra_ship_%d" % k
		reg.add_ship_to_fleet(fid, ship_d)

	var sy = ShipyardModalScript.new()
	sy.setup(gs, assets, tb)
	root.add_child(sy)
	await process_frame
	await process_frame

	for vp_sz in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
		root.size = vp_sz
		sy.open_modal(TEST_HOME_PORT, fid, 1)
		await process_frame
		await process_frame
		var fr: PanelContainer = sy.find_child("ShipyardModalFrame", true, false) as PanelContainer
		_assert_true(fr != null, "應找到 ShipyardModalFrame")
		if fr != null:
			var r: Rect2 = fr.get_global_rect()
			_assert_true(r.position.x >= -1.0 and r.position.y >= -1.0 and r.end.x <= float(vp_sz.x) + 1.0 and r.end.y <= float(vp_sz.y) + 1.0,
				"ShipyardModal 在 %s 下不應超出視口 (rect=%s)" % [str(vp_sz), str(r)])
		var reorg_sc: ScrollContainer = sy._ops_reorg_scroll
		_assert_true(reorg_sc != null and reorg_sc.size.y >= 120.0, "重編捲動區高度應 >= 120px")
		var split_btns: Array = []
		for bv in sy.find_children("BtnSplitShip_*", "Button", true, false):
			split_btns.append(bv)
		_assert_true(split_btns.size() >= 4, "4 艘船艦應產出至少 4 顆 BtnSplitShip 按鈕 (actual=%d)" % split_btns.size())
		if reorg_sc != null and split_btns.size() >= 4:
			var last_btn: Button = split_btns[split_btns.size() - 1] as Button
			_assert_true(last_btn.visible and not last_btn.disabled, "第 4 艘船艦拆出新隊鈕應可見且可點擊")
			var vb: VScrollBar = reorg_sc.get_v_scroll_bar()
			if vb != null and vb.max_value > vb.page:
				reorg_sc.scroll_vertical = int(vb.max_value)
				await process_frame
			var sc_rect: Rect2 = reorg_sc.get_global_rect()
			var b_rect: Rect2 = last_btn.get_global_rect()
			_assert_true(b_rect.end.y <= sc_rect.end.y + 4.0 and b_rect.position.y >= sc_rect.position.y - 4.0,
				"捲動到底後最後一顆拆出新隊鈕應完整落在捲動可視區內 (btn=%s scroll=%s)" % [str(b_rect), str(sc_rect)])

	root.remove_child(sy)
	sy.queue_free()


func _test_save_load_confirm_focus_and_keys(gs: GameSession, assets: AssetProvider, tb: ThemeBuilder) -> void:
	var save_mgr := SaveSlotManager.new()
	var sl = SaveLoadModalScript.new()
	sl.setup(assets, tb, save_mgr)
	root.add_child(sl)
	await process_frame
	await process_frame

	sl.open_modal(SaveLoadModalScript.MODE_SAVE, gs, {}, true)
	await process_frame
	await process_frame

	# 1. ACTION_OVERWRITE: 初始聚焦確認鈕，按 Enter 觸發確認
	sl._show_confirm(SaveLoadModalScript.ACTION_OVERWRITE, "slot_1", "確認覆蓋", "確定覆蓋？", "確認覆蓋", "test")
	await process_frame
	await process_frame
	var fo_ow: Control = root.gui_get_focus_owner()
	_assert_eq(fo_ow, sl._confirm_ok_btn, "覆蓋存檔確認框初始焦點應在確認鈕")
	sl._input(_make_key_event(KEY_ESCAPE))
	await process_frame
	_assert_true(not sl._confirm_overlay.visible, "按 Esc 應關閉覆蓋確認框")

	# 2. ACTION_LOAD_INGAME: 初始聚焦確認鈕，按 Enter 確認關閉確認框（pending_action 清空）
	sl._show_confirm(SaveLoadModalScript.ACTION_LOAD_INGAME, "slot_1", "確認讀檔", "確定讀檔？", "確認讀取")
	await process_frame
	await process_frame
	var fo_ld: Control = root.gui_get_focus_owner()
	_assert_eq(fo_ld, sl._confirm_ok_btn, "載入存檔確認框初始焦點應在確認鈕")
	sl._input(_make_key_event(KEY_ENTER))
	await process_frame
	_assert_eq(sl._pending_action, SaveLoadModalScript.ACTION_NONE, "聚焦確認鈕按 Enter 應觸發確認並清空 pending_action")

	# 3. ACTION_DELETE: 防誤刪保護，初始聚焦取消鈕
	sl._show_confirm(SaveLoadModalScript.ACTION_DELETE, "slot_1", "確認刪除", "確定永久刪除？", "確認刪除")
	await process_frame
	await process_frame
	var fo_del: Control = root.gui_get_focus_owner()
	_assert_eq(fo_del, sl._confirm_cancel_btn, "刪除存檔確認框應保留防誤刪聚焦取消鈕")
	sl._input(_make_key_event(KEY_ENTER))
	await process_frame
	_assert_true(not sl._confirm_overlay.visible, "刪除確認框聚焦取消鈕按 Enter 應取消並關閉")

	root.remove_child(sl)
	sl.queue_free()
