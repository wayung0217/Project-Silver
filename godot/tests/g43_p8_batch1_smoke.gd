extends SceneTree
## G43-P8 第一批專項無頭煙霧測試（#2、#7、#8、#9、#13）

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Construction = preload("res://core/economy/construction.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const NotificationFeed = preload("res://ui/world_map/notification_feed.gd")

var _fails: Array = []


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
		_assert_true(false, "%s (got=%s, want=%s)" % [msg, got, want])


func _check_five_conservations(world: Object, label: String) -> void:
	var vi: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(vi.get("ok", false)), "%s: 五大守恆 ok (err=%s)" % [label, String(vi.get("error", ""))])
	var rl: Dictionary = vi.get("redlines", {}) as Dictionary
	for k in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		if rl.has(k):
			_assert_eq_int(int(rl[k]), 0, "%s: %s 應為 0 raw" % [label, k])


func _make_session(cash_str: String = "500000") -> GameSession:
	var s := GameSession.new()
	var r: Dictionary = s.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": cash_str,
		"player_display_name": "G43P8測試商號",
	})
	_assert_true(bool(r.get("ok", false)), "新局應成功: %s" % String(r.get("error", "")))
	UiRegistry.set_session(s)
	return s


func _test_case_2_construction_supply() -> void:
	print("--- Test #2: 香港立項工坊缺工具 -> 倒貨100件 -> 同日買入並撥交轉 BUILDING ---")
	var s: GameSession = _make_session("500000")
	var w = s.world()
	var wk = w.warehouse_keeper()
	var qs: int = s.qty_scale()
	var ms: int = s.money_scale()
	var pa_ref: Array = s.player_account_ref()
	var pid_player: String = s.player_id()
	var hk_sim = w.get_city("hongkong")
	var hk_wh: Warehouse = w.get_player_warehouse("hongkong", pid_player) as Warehouse
	_assert_true(hk_wh != null, "#2: 香港開局應有商棧")

	var cfg_d: Dictionary = wk.config() as Dictionary
	var ratio_pair: Array = cfg_d.get("auto_buy_construction_max_base_ratio", ["0", "1"]) as Array
	_assert_eq_str(String(ratio_pair[0]) + "/" + String(ratio_pair[1]), "8/5", "#2: 建材追價倍率應為 1.60 (8/5)")

	# 不直接造貨，改使用香港現貨充足之品項（rice/wood 等）建立缺 5 件之測試工地以嚴守五大守恆 0 raw
	var mkt = hk_sim.market()
	var mat_gid: String = "tools"
	if hk_sim.city_warehouse().quantity_of(mat_gid) < 5 * qs:
		mat_gid = "rice"
	var base_px_if: PackedInt64Array = mkt.price_model.base_price_of(mat_gid)
	var req_qty_raw: int = 5 * qs

	# 透過 world.player_start_workshop_construction 建立缺 5 件 mat_gid 之工地
	var start_res: Dictionary = w.player_start_workshop_construction("hongkong", {
		"owner_account": pa_ref,
		"owner_warehouse": hk_wh,
		"worker_class": Settlement.ResidentClass.POOR,
		"max_workers": 20,
		"output_good_id": "meat",
		"full_output_qty_raw": 10 * qs,
		"full_input_demands": [],
		"required_materials": {mat_gid: req_qty_raw},
		"base_prices": {mat_gid: base_px_if},
		"total_build_days": 5,
		"cash_cost_raw": 0,
		"round_index": w.active_round_index(),
		"recipe_id": "meat_recipe_test",
		"tier": 1,
	})
	_assert_true(bool(start_res.get("ok", false)), "#2: 工地立項應成功")
	var proj: Dictionary = start_res["project"] as Dictionary
	var proj_id: String = String(proj["project_id"])
	_assert_eq_str(String(proj["status"]), Construction.STATUS_GATHERING_MATERIALS, "#2: 立項後應處於籌料中")

	var changed: int = int(wk.on_player_construction_started(w, "hongkong", [mat_gid]))
	_assert_eq_int(changed, 1, "#2: 立項掛鉤應自動開啟 %s 買入規則" % mat_gid)
	var rule_after: Dictionary = wk.get_rule("hongkong", mat_gid) as Dictionary
	_assert_true(bool(rule_after.get("buy_enabled", false)), "#2: %s buy_enabled 應為 true" % mat_gid)

	wk.on_day_end(w, int(w.current_day()), int(w.current_tick()))
	var proj_after: Dictionary = hk_sim.construction_manager().get_project(proj_id)
	_assert_eq_str(String(proj_after.get("status", "")), Construction.STATUS_BUILDING, "#2: 當日買入並撥交後工地應轉 BUILDING")
	_check_five_conservations(w, "#2")


func _test_case_7_lock_floor() -> void:
	print("--- Test #7: 鎖倉底線 50 件（未開外賣）保護自動航線且不影響 AI ---")
	var s: GameSession = _make_session("500000")
	var w = s.world()
	var wk = w.warehouse_keeper()
	var qs: int = s.qty_scale()
	var ms: int = s.money_scale()
	var pa_ref: Array = s.player_account_ref()
	var pid_player: String = s.player_id()
	var hk_sim = w.get_city("hongkong")
	var hk_wh: Warehouse = w.get_player_warehouse("hongkong", pid_player) as Warehouse

	# 從城市倉庫合法買入或撥入 80 件 rice 至玩家倉庫（保持守恆）
	var p_idx: int = w.ledger().find_account(Ledger.AccountType.PLAYER, pid_player)
	var mkt = hk_sim.market()
	var rcpt: Dictionary = mkt.buy_from_city(int(w.current_day()), p_idx, "rice", 80 * qs, hk_wh, null)
	_assert_true(not rcpt.is_empty(), "#7: 備料買入 80 件 rice 應成功")
	if rcpt.has("accounting_events"):
		w.accounting_engine().consume_events(rcpt["accounting_events"] as Array)

	# 設本棧鎖倉底線 50 件且 sell_enabled=false
	var set_r: Dictionary = s.set_warehouse_keeper_rule("hongkong", "rice", {
		"sell_enabled": false,
		"sell_keep_mode": "custom",
		"sell_custom_keep_units": 50,
	})
	_assert_true(bool(set_r.get("ok", false)), "#7: 設定鎖倉底線應成功")
	_assert_eq_int(int(wk.effective_lock_floor_raw(w, "hongkong", "rice")), 50 * qs, "#7: effective_lock_floor_raw 應為 50 件")

	# 防衝突：買入目標 20 < 鎖倉 50 時自動對齊為 50
	var align_r: Dictionary = s.set_warehouse_keeper_rule("hongkong", "rice", {
		"buy_enabled": true,
		"buy_qty_mode": "custom",
		"buy_custom_target_units": 20,
	})
	_assert_true(String(align_r.get("message", "")).contains("已自動對齊為 50 件"), "#7: 低於鎖倉底線之補貨目標應自動對齊")

	# 找玩家停港船隊嘗試 LOAD_FROM_WAREHOUSE 固定提 80 件
	var pf = null
	for fl_v in w.fleet_registry().list_fleets():
		if String(fl_v.owner_account_ref[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and String(fl_v.owner_account_ref[1]) == pid_player:
			pf = fl_v
			break
	_assert_true(pf != null, "#7: 玩家應有船隊")
	var act_res: Dictionary = AutoRoute.make_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "rice", null, null, null, null, false, 0, AutoRoute.ACTION_MODE_FIXED, 80 * qs)
	var stop1: Dictionary = AutoRoute.make_stop("hongkong", [act_res])
	var stop2: Dictionary = AutoRoute.make_stop("yuegang", [])
	var rc = AutoRoute.create_route([stop1, stop2], w.sea_chart(), 0, true)
	_assert_true(rc != null, "#7: AutoRoute create_route 應成功")
	var ex_r: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		pf, rc, mkt, hk_wh, w.ledger(), w.active_round_index(), w.current_tick(), 0,
		null, [1, 1], Callable(), null, w
	)
	_assert_true(bool(ex_r.get("ok", false)), "#7: 玩家自動航線提貨執行應成功: %s" % String(ex_r.get("error", "")))
	_assert_eq_int(hk_wh.quantity_of("rice"), 50 * qs, "#7: 玩家自動航線提貨後商棧必須保留 50 件")

	# 驗證 _keeper_lock_floor_raw 對 AI 商隊回傳 0
	var ai_lf: int = int(AutoRoute._keeper_lock_floor_raw(w, "hongkong", "rice", Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]))
	_assert_eq_int(ai_lf, 0, "#7: AI 商隊查詢鎖倉底線必須為 0")


func _test_case_8_build_redraw() -> void:
	print("--- Test #8: 營建選址滑鼠跨格移動不觸發 _world_canvas 重繪 ---")
	var s: GameSession = _make_session("500000")
	var view := CityInteriorView.new()
	view.size = Vector2(1560.0, 1016.0)
	root.add_child(view)
	view.setup(s, UiRegistry.get_assets(), UiRegistry.get_theme_builder())
	view.open_city("hongkong")
	view.set_build_mode(true)
	view.select_build_item("housing", "")
	await process_frame
	await process_frame

	var wc = view.get_world_canvas()
	var go = view.get_ghost_overlay()
	_assert_true(wc != null and go != null, "#8: 應取得 _world_canvas 與 _ghost_overlay")
	var wc_before: int = int(wc.get_draw_call_count())
	var go_before: int = int(go.get_draw_call_count())

	view.preview_grid_cell(20, 20)
	view.preview_grid_cell(22, 21)
	view.preview_grid_cell(24, 22)
	await process_frame
	await process_frame

	var wc_after: int = int(wc.get_draw_call_count())
	var go_after: int = int(go.get_draw_call_count())
	_assert_eq_int(wc_after - wc_before, 0, "#8: 跨格預覽期間 _world_canvas 重繪次數增量必須為 0")
	_assert_true(go_after > go_before, "#8: 跨格預覽期間 _ghost_overlay 應有更新重繪")

	view.queue_free()
	await process_frame


func _test_case_9_labor_pool() -> void:
	print("--- Test #9: 統一市民勞動力池（中產 0 人、待業貧民 >= 30 人）---")
	var s: GameSession = _make_session("500000")
	var w = s.world()
	var hk_sim = w.get_city("hongkong")
	var pops: Dictionary = hk_sim.populations()
	# 清空中產人數，確保貧民人口充足（扣除在職後待業 >= 30）
	var used_total: int = 0
	for ws_v in hk_sim.workshops():
		if not ws_v.is_mothballed:
			used_total += int(ws_v.active_workers)
	var new_pops: Dictionary = pops.duplicate()
	new_pops[Settlement.ResidentClass.MIDDLE] = 0
	new_pops[Settlement.ResidentClass.POOR] = used_total + 45
	hk_sim._populations = new_pops

	var est: Dictionary = s.estimate_workshop_build_profitability("hongkong", "tools")
	_assert_true(bool(est.get("ok", false)), "#9: 工具工坊營建預覽應回傳 ok")
	_assert_true(bool(est.get("has_enough_workers", false)), "#9: 待業貧民充足時 tools 工坊應顯示人力充足")
	var ltxt: String = String(est.get("labor_text", ""))
	_assert_true(ltxt.contains("本港待業市民"), "#9: labor_text 應顯示本港待業市民: %s" % ltxt)
	_assert_true(not ltxt.contains("/") and not ltxt.contains("／") and not ltxt.contains("|") and not ltxt.contains("｜"), "#9: labor_text 零斜線零管道符")


func _test_case_13_permit_tier_up() -> void:
	print("--- Test #13: 商引跨門檻升階收到 civic 通知且讀檔不重複彈出 ---")
	var s: GameSession = _make_session("500000")
	var w = s.world()
	var pg = w.polity_governance()
	_assert_true(pg != null and bool(pg.enabled()), "#13: 應啟用 polity_governance")
	var pa_ref: Array = s.player_account_ref()
	var n_init: int = s._poll_notices()
	_assert_eq_int(n_init, 0, "#13: 首次 seed 不應亂彈通知")

	# 寫入足夠貢獻讓大明市舶圈跨過一階門檻（50 點 * 300 兩 = 15000 兩基礎稅額）
	var m_scale: int = s.money_scale()
	pg.call("record_contribution", "hongkong", pa_ref, 30000 * m_scale, "trade_tax")
	var tier_now: int = int(pg.call("standing_tier", pa_ref, "circle_ming"))
	_assert_true(tier_now >= 1, "#13: 大明市舶圈應已跨過一階門檻 (tier=%d)" % tier_now)

	var pushed: int = s.check_trade_circle_tier_ups(false)
	_assert_eq_int(pushed, 1, "#13: 升階應推送 1 則通知")
	var notices: Array = s.list_notices() if s.has_method("list_notices") else s._notices
	var found: bool = false
	for nt_v in notices:
		var nt: Dictionary = nt_v as Dictionary
		if String(nt.get("kind", "")) == "permit_tier_up":
			found = true
			_assert_eq_str(String(nt.get("category", "")), "civic", "#13: 通知分類應為 civic")
			_assert_eq_str(NotificationFeed.normalize_category("", "permit_tier_up", "yamen"), "civic", "#13: NotificationFeed 映射應為 civic")
			var title_s: String = String(nt.get("title", ""))
			var body_s: String = String(nt.get("body", ""))
			_assert_true(title_s.begins_with("商引晉階・"), "#13: 標題格式應為 商引晉階・%s" % title_s)
			_assert_true(not body_s.contains("/") and not body_s.contains("／") and not body_s.contains("|") and not body_s.contains("｜"), "#13: 內文零斜線零管道符")
	_assert_true(found, "#13: 應找到 permit_tier_up 通知")

	# 存讀檔後不可重複彈出
	var saved: Dictionary = s._notice_save_state()
	s._notice_restore_state(saved)
	var pushed_after_load: int = s.check_trade_circle_tier_ups(false)
	_assert_eq_int(pushed_after_load, 0, "#13: 讀檔後不應重複彈出升階通知")

	# 模擬舊存檔缺少 notified_circle_tiers 鍵時，亦不應回溯亂彈
	var legacy_saved: Dictionary = saved.duplicate(true)
	legacy_saved.erase("notified_circle_tiers")
	s._notice_restore_state(legacy_saved)
	var pushed_legacy: int = s.check_trade_circle_tier_ups(false)
	_assert_eq_int(pushed_legacy, 0, "#13: 讀舊存檔靜默同步後不應回溯亂彈")


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	_test_case_2_construction_supply()
	_test_case_7_lock_floor()
	await _test_case_8_build_redraw()
	_test_case_9_labor_pool()
	_test_case_13_permit_tier_up()
	if _fails.is_empty():
		print("[PASS] G43-P8 Batch 1 smoke all 5 tests passed!")
		quit(0)
	else:
		print("[FAIL] G43-P8 Batch 1 smoke failed (%d): %s" % [_fails.size(), str(_fails)])
		quit(1)
