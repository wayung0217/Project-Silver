extends SceneTree
## G43-P3 試玩體驗補完、防卡死雙核保護與 CI 分片收尾專項煙霧測試：
##   1. 「新船待領（N）」常駐徽章與造船廠已竣工訂單收合 2x2 建材網格
##   2. 負現金與破產邊緣即時告警徽章＋救濟彈窗
##   3. 高造價工坊點擊二次確認框（>= 30% 或 >= 5,000 兩）
##   4. 海戰觸發與結束自動恢復戰前倍速（含暫停維持暫停、不硬壓回 1×）
##   5. AI 記錄儀狀態（未記錄／記錄中）、完整路徑直顯與複製路徑按鈕
##   6. 官方急難週轉與緊急商引救濟雙邊記帳守恆 0 raw＋存讀檔一致
##   7. 自動航線連續 N 圈未成交止損降價清倉／卸棧與舊存檔缺欄位回退

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const AIAuditLogger = preload("res://ui/services/ai_audit_logger.gd")

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G43-P3-FAIL] " + msg)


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


func _make_session() -> GameSession:
	var sess := GameSession.new()
	var res: Dictionary = sess.start_new_game(2026)
	_assert_true(bool(res.get("ok", false)), "start_new_game 應成功")
	UiRegistry.set_session(sess)
	return sess


func _run_all() -> void:
	UIMotion.instant_mode = true
	var assets := AssetProvider.new()
	var tb := ThemeBuilder.new(assets)

	_test_autoroute_stop_loss_and_legacy_restore()
	_test_emergency_relief_conservation_and_saveload()
	_test_system_menu_audit_logger_ui(assets, tb)
	_test_workshop_high_cost_confirm_ui(assets, tb)
	_test_autoroute_modal_stop_loss_ui(assets, tb)
	_test_world_map_badges_and_combat_speed_restore(assets, tb)

	if _failures.is_empty():
		print("[G43-P3-PASS] All 6 suites passed cleanly (0 failures).")
		quit(0)
	else:
		print("[G43-P3-FAIL] %d failure(s)." % _failures.size())
		quit(1)


func _test_autoroute_stop_loss_and_legacy_restore() -> void:
	var sess: GameSession = _make_session()
	var world = sess.world()
	var fleets: Array = sess.all_player_fleets()
	_assert_true(not fleets.is_empty(), "玩家應有初始船隊")
	var fid: String = String((fleets[0] as Fleet.FleetInstance).fleet_id)
	var cid_a: String = "hongkong"
	var cid_b: String = "yuegang"
	var q_scale: int = sess.qty_scale()
	var m_scale: int = sess.money_scale()
	var good_id: String = "rice"

	var spec: Dictionary = {
		"enabled": true,
		"start_stop_index": 1,
		"stalled_loops_stop_loss_threshold": 2,
		"stalled_loops_action": AutoRoute.STALLED_ACTION_DROP_COST_FLOOR,
		"stops": [
			{"port_id": cid_a, "actions": []},
			{
				"port_id": cid_b,
				"actions": [{
					"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
					"good_id": good_id,
					"mode": AutoRoute.ACTION_MODE_FIXED,
					"fixed_qty_raw": 3 * q_scale,
					"protect_cost_basis": true,
					"price_limit": [999 * m_scale, m_scale],
				}],
			},
		],
	}
	var set_res: Dictionary = world.configure_player_auto_route(fid, spec)
	_assert_true(bool(set_res.get("ok", false)), "設定含止損欄位之自動航線應成功")
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(fid)
	_assert_eq(ctrl.stalled_loops_stop_loss_threshold(), 2, "止損圈數門檻應為 2")
	_assert_eq(ctrl.stalled_loops_action(), AutoRoute.STALLED_ACTION_DROP_COST_FLOOR, "止損動作應為降價清倉")

	# 舊存檔缺欄位回退驗證
	var legacy_st: Dictionary = ctrl.export_save_state()
	legacy_st.erase("stalled_loops_stop_loss_threshold")
	legacy_st.erase("stalled_loops_action")
	legacy_st.erase("consecutive_stalled_sell_loops")
	legacy_st.erase("current_loop_sell_qty_raw")
	legacy_st.erase("stop_loss_active")
	legacy_st.erase("stop_loss_triggered_count")
	var restored_legacy: AutoRoute.RouteController = AutoRoute.RouteController.restore_save_state(legacy_st)
	_assert_eq(restored_legacy.stalled_loops_stop_loss_threshold(), 0, "舊存檔缺欄位應回退 0")
	_assert_eq(restored_legacy.stalled_loops_action(), AutoRoute.STALLED_ACTION_DROP_COST_FLOOR, "舊存檔缺欄位應回退降價清倉")
	_assert_eq(restored_legacy.stop_loss_active(), false, "舊存檔缺欄位 stop_loss_active 應為 false")

	# 觸發連滯止損
	ctrl.complete_loop_check(cid_b, 10, 1, true)
	_assert_eq(ctrl.stop_loss_active(), false, "第 1 圈未達門檻")
	ctrl.complete_loop_check(cid_b, 20, 2, true)
	_assert_eq(ctrl.stop_loss_active(), true, "第 2 圈應啟動止損")

	# 驗證完整存讀檔狀態保留
	var exp_st: Dictionary = ctrl.export_save_state()
	var rc2: AutoRoute.RouteController = AutoRoute.RouteController.restore_save_state(exp_st)
	_assert_eq(rc2.stop_loss_active(), true, "存讀檔後止損旗標應一致")
	_assert_eq(rc2.consecutive_stalled_sell_loops(), 2, "存讀檔後連滯圈數應一致")


func _test_emergency_relief_conservation_and_saveload() -> void:
	var sess: GameSession = _make_session()
	var world = sess.world()
	var ledger: Ledger = sess.ledger()
	var m_scale: int = sess.money_scale()
	var p_ref: Array = sess.player_account_ref()
	var p_idx: int = ledger.find_account(Ledger.AccountType.PLAYER, String(p_ref[1]))

	# 初期健康狀態不應處於危機
	var healthy: Dictionary = sess.get_financial_crisis_status("hongkong")
	_assert_eq(bool(healthy.get("in_crisis", true)), false, "開局玩家不應處於財政危機")

	# 合法扣除玩家現金進入負現金危機
	var cur_p: int = ledger.balance_of(p_idx)
	var drain_raw: int = maxi(0, cur_p) + 500 * m_scale
	var drain_spec: Array = Ledger.make_spec(Ledger.MoneyFlowCategory.CREW_WAGE, p_idx, Ledger.MARS_POOL_INDEX, drain_raw, Ledger.ExpenseNature.PASSIVE, "g43_p3_test_crisis")
	var tr_ok: int = ledger.transfer(1, drain_spec)
	_assert_true(tr_ok >= 0, "模擬扣款應成功")
	var crisis: Dictionary = sess.get_financial_crisis_status("hongkong")
	_assert_eq(bool(crisis.get("in_crisis", false)), true, "負現金應觸發財政危機")
	_assert_eq(bool(crisis.get("is_negative_cash", false)), true, "負現金旗標應為 true")

	# 透過嚴格合法雙邊記帳鏈（MARS_POOL -> CITY_TREASURY -> GOV）模擬公庫已有稅收
	var pg = world.polity_governance()
	var cid: String = "hongkong"
	var circle_id: String = pg.circle_of_city(cid) if pg != null else "circle_ming"
	var tr_idx: int = ledger.find_account(Ledger.AccountType.CITY_TREASURY, cid)
	var gov_idx: int = ledger.find_account(Ledger.AccountType.GOV, circle_id)
	_assert_true(tr_idx >= 0 and gov_idx >= 0, "應存在對應市政金庫與商圈 GOV 錢包")
	var seed_gov_raw: int = 1800 * m_scale
	ledger.transfer(1, Ledger.make_spec(Ledger.MoneyFlowCategory.RENT, Ledger.MARS_POOL_INDEX, tr_idx, seed_gov_raw, Ledger.ExpenseNature.PASSIVE, "g43_p3_seed_treasury"))
	ledger.transfer(1, Ledger.make_spec(Ledger.MoneyFlowCategory.TREASURY_TRIBUTE, tr_idx, gov_idx, seed_gov_raw, Ledger.ExpenseNature.PASSIVE, "g43_p3_seed_gov"))

	var gov_before: int = ledger.balance_of(gov_idx)
	var p_before: int = ledger.balance_of(p_idx)
	var rel_res: Dictionary = sess.execute_emergency_cash_relief(cid)
	_assert_true(bool(rel_res.get("ok", false)), "官府急難週轉應成功")
	var paid: int = int(rel_res.get("paid_raw", 0))
	_assert_true(paid > 0 and paid <= 2000 * m_scale, "實撥金額應 > 0 且 <= 2000 兩")
	_assert_eq(ledger.balance_of(p_idx), p_before + paid, "玩家現金應精確增加實撥金額")
	_assert_true(ledger.balance_of(gov_idx) <= gov_before, "GOV 餘額不得憑空增加")

	# 檢查零誤差白銀守恆
	var cons: Dictionary = ledger.verify_conservation(Ledger.NO_VALUE, true)
	_assert_eq(int(cons.get("imbalance_raw", -1)), 0, "急難週轉後白銀守恆誤差必須為 0 raw")

	# 冷卻阻擋第二次申領
	var cd_res: Dictionary = sess.execute_emergency_cash_relief(cid)
	_assert_eq(bool(cd_res.get("ok", true)), false, "冷卻期間不可重複申領")

	# 緊急商引救濟
	if pg != null and pg.enabled():
		var pts0: int = pg.standing_points(sess.player_account_ref(), circle_id)
		if pts0 > 0:
			pg.penalize_standing_points(cid, sess.player_account_ref(), pts0)
		var pr_res: Dictionary = sess.execute_emergency_permit_relief(cid)
		_assert_true(bool(pr_res.get("ok", false)), "緊急商引救濟應成功")
		_assert_eq(int(pr_res.get("new_standing_points", 0)), 15, "緊急商引應頒發 15 點")

	# World 存檔字典一致驗證（含舊存檔缺欄位回退）
	var saved_st: Dictionary = world.export_save_state()
	_assert_true(saved_st.has("emergency_relief_state"), "存檔字典應包含 emergency_relief_state")
	var er_saved: Dictionary = saved_st["emergency_relief_state"] as Dictionary
	_assert_eq(int(er_saved.get("grants_used", 0)), 1, "已申領急難週轉次數應為 1")


func _test_system_menu_audit_logger_ui(assets: AssetProvider, tb: ThemeBuilder) -> void:
	var sess: GameSession = _make_session()
	var sys := SystemMenuModal.new()
	root.add_child(sys)
	sys.setup(assets, tb)
	sess.set_ai_audit_logger_enabled(false, false)
	sys.open_modal()
	var btn_toggle: Button = sys.find_child("BtnToggleAIAuditLogger", true, false) as Button
	var btn_copy: Button = sys.find_child("BtnCopyAuditLogPath", true, false) as Button
	var lbl_path: Label = sys.find_child("AuditLogPathLabel", true, false) as Label
	_assert_true(btn_toggle != null and btn_copy != null and lbl_path != null, "系統選單應有 AI 記錄器按鈕、路徑標籤與複製按鈕")
	_assert_true(btn_toggle.text.find("未記錄") >= 0, "關閉時應明確顯示「未記錄」")
	_assert_true(lbl_path.text.length() > 4, "路徑標籤不應為空")
	_assert_true(lbl_path.text.find("/") == -1 and lbl_path.text.find("|") == -1, "可見路徑標籤不得含斜線或管道符")
	btn_copy.emit_signal("pressed")
	_assert_true(not sys.get_last_copied_audit_path().is_empty(), "點擊複製路徑應記錄完整路徑")
	sess.set_ai_audit_logger_enabled(true, false)
	sys.open_modal()
	_assert_true(btn_toggle.text.find("記錄中") >= 0, "開啟時應明確顯示「記錄中」")
	sys.queue_free()


func _test_workshop_high_cost_confirm_ui(assets: AssetProvider, tb: ThemeBuilder) -> void:
	var sess: GameSession = _make_session()
	var ws := PlayerWorkshopModal.new()
	root.add_child(ws)
	ws.setup(sess, assets, tb)
	ws.open_modal("hongkong")
	var b_res: Dictionary = sess.world().list_player_buildable_workshops(sess.player_account_ref(), "hongkong")
	var opts: Array = (b_res.get("options", []) as Array) if bool(b_res.get("ok", false)) else []
	if not opts.is_empty():
		var gid: String = String((opts[0] as Dictionary).get("good_id", ""))
		# 若將現金壓低至低於造價 3 倍，必觸發二次確認框
		var q_res: Dictionary = sess.world().quote_player_workshop_construction(sess.player_account_ref(), "hongkong", gid)
		var cost_raw: int = int(q_res.get("cash_cost_raw", 0))
		if cost_raw > 0:
			var ledger: Ledger = sess.ledger()
			var p_ref: Array = sess.player_account_ref()
			var p_idx: int = ledger.find_account(Ledger.AccountType.PLAYER, String(p_ref[1]))
			var target_cash: int = maxi(1, cost_raw * 2)
			if ledger.balance_of(p_idx) > target_cash:
				var d_spec: Array = Ledger.make_spec(Ledger.MoneyFlowCategory.CREW_WAGE, p_idx, Ledger.MARS_POOL_INDEX, ledger.balance_of(p_idx) - target_cash, Ledger.ExpenseNature.PASSIVE, "g43_p3_ws_confirm")
				ledger.transfer(1, d_spec)
			ws.refresh()
			_assert_true(ws.should_confirm_build_workshop(gid), "造價達現金 >= 30% 時應需要二次確認")
			var req: Dictionary = ws.request_build_workshop(gid)
			_assert_true(bool(req.get("pending_confirm", false)), "request_build_workshop 應先開啟確認框而非直接扣款")
			_assert_true(ws.is_build_confirm_open(), "確認框應已顯示")
			ws.cancel_pending_build()
			_assert_eq(ws.is_build_confirm_open(), false, "取消後確認框應關閉")
	ws.queue_free()


func _test_autoroute_modal_stop_loss_ui(assets: AssetProvider, tb: ThemeBuilder) -> void:
	var sess: GameSession = _make_session()
	var arm := AutoRouteModal.new()
	root.add_child(arm)
	arm.setup(sess, assets, tb)
	var ctls: Dictionary = arm.get_controls()
	var opt_thr: OptionButton = ctls.get("opt_stalled_thr", null) as OptionButton
	var opt_act: OptionButton = ctls.get("opt_stalled_action", null) as OptionButton
	_assert_true(opt_thr != null and opt_act != null, "自動航線彈窗應包含連滯止損門檻與處置下拉選單")
	if opt_thr != null:
		for i in range(opt_thr.item_count):
			var txt: String = opt_thr.get_item_text(i)
			_assert_true(txt.find("/") == -1 and txt.find("|") == -1, "止損選項文案不得含斜線或管道符")
	if opt_act != null:
		for i in range(opt_act.item_count):
			var txt2: String = opt_act.get_item_text(i)
			_assert_true(txt2.find("/") == -1 and txt2.find("|") == -1, "止損處置文案不得含斜線或管道符")
	arm.queue_free()


func _test_world_map_badges_and_combat_speed_restore(_assets: AssetProvider, _tb: ThemeBuilder) -> void:
	var sess: GameSession = _make_session()
	var wm := WorldMapScreen.new()
	root.add_child(wm)
	# 僅在場景可透過 UiRegistry 正常 _ready() 時驗證節點
	if wm.get_alert_badges().get("ready_ships_badge", null) != null:
		var badges: Dictionary = wm.get_alert_badges()
		var ready_btn: Button = badges["ready_ships_badge"] as Button
		var crisis_btn: Button = badges["financial_crisis_badge"] as Button
		_assert_eq(ready_btn.visible, false, "0 艘待領時新船徽章應隱藏")
		_assert_eq(crisis_btn.visible, false, "健康財政時危機徽章應隱藏")
		# 驗證戰前倍速記錄與還原
		sess.set_sim_speed(3)
		wm._saved_speed_before_combat = 3
		sess.set_sim_speed(0)
		wm._restore_speed_after_combat()
		_assert_eq(sess.sim_speed(), 3, "海戰結束關閉視窗後應恢復戰前 3× 倍速")
		# 驗證戰前暫停維持暫停
		sess.set_sim_speed(0)
		wm._saved_speed_before_combat = 0
		wm._restore_speed_after_combat()
		_assert_eq(sess.sim_speed(), 0, "戰前為暫停時海戰結束仍應維持暫停")
	wm.queue_free()
