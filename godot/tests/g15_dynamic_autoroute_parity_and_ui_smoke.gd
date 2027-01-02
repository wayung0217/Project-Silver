extends SceneTree
## G15 動態自動貿易三態升級、跨站智慧留艙、市集棧房雙軌分流、迷霧合規、舊存檔遷移與 UI 煙霧測試。

const WorldBuilder = preload("res://core/world/world_builder.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")

const PLAYER_ID: String = "player_g15"
const FLEET_ID: String = "p_g15_f1"
const TEST_SEED: int = 12345

var _fails: PackedStringArray = PackedStringArray()
var _checks: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		push_error("[G15 FAIL] " + msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	_checks += 1
	if actual != expected:
		var e: String = "%s (actual=%d, expected=%d)" % [msg, actual, expected]
		_fails.append(e)
		push_error("[G15 FAIL] " + e)


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	_checks += 1
	if actual != expected:
		var e: String = "%s (actual='%s', expected='%s')" % [msg, actual, expected]
		_fails.append(e)
		push_error("[G15 FAIL] " + e)


func _build_world(home_port: String, cash_str: String) -> Dictionary:
	var res: Dictionary = WorldBuilder.load_and_build_world("", {
		"seed_override": TEST_SEED,
		"broker_intel_enabled_override": true,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": home_port,
			"starting_cash": cash_str,
			"fleet_id": FLEET_ID,
			"ship_id": "p_g15_s1",
			"ship_type_id": "fuchuan",
			"create_home_warehouse": true,
		},
	})
	_assert_true(bool(res.get("ok", false)), "建構測試世界失敗: %s" % String(res.get("error", "")))
	if not bool(res.get("ok", false)):
		return {}
	return res["built"] as Dictionary


func _init() -> void:
	UIMotion.instant_mode = true
	_test_scene_a_smart_hold()
	_test_scene_b_workshop_demand_scaling()
	_test_scene_c_market_warehouse_split_no_mis_sell()
	_test_scene_d_fog_and_legacy_migration()
	_test_ui_modal_smoke()
	if _fails.is_empty():
		print("PASS G15 dynamic auto-route parity & UI smoke (%d checks, 0 failures)" % _checks)
		quit(0)
	else:
		print("FAIL G15 dynamic auto-route parity & UI smoke (%d checks, %d failures)" % [_checks, _fails.size()])
		for f in _fails:
			print("  - " + f)
		quit(1)


func _test_scene_a_smart_hold() -> void:
	var built: Dictionary = _build_world("ningbo", "500000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var cfg: Dictionary = world.config()
	var ar_rules: Dictionary = world.auto_route_rules()
	_assert_eq_int(int(ar_rules.get("smart_hold_buffer_pct", -1)), 5, "economy_rules.auto_route.smart_hold_buffer_pct 應載入為 5")
	_assert_eq_int(int(ar_rules.get("smart_hold_min_stop_share_pct", -1)), 15, "economy_rules.auto_route.smart_hold_min_stop_share_pct 應載入為 15")

	var cfg_r: Dictionary = world.configure_player_auto_route(FLEET_ID, {
		"route_name": "寧月茶糖自動線",
		"enabled": true,
		"smart_hold_reserve": true,
		"stops": [
			{
				"port_id": "ningbo",
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "sugar", "mode": AutoRoute.ACTION_MODE_AUTO},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO},
				],
			},
			{
				"port_id": "yuegang",
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "sugar", "mode": AutoRoute.ACTION_MODE_AUTO},
				],
			},
		],
	})
	_assert_true(bool(cfg_r.get("ok", false)), "設定雙特產 AUTO 航線應成功")
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	_assert_true(ctrl.smart_hold_reserve(), "智慧留艙應預設開啟")

	var nb_sim = world.get_city("ningbo")
	var plan_a: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 0, nb_sim.market(), world.get_player_warehouse("ningbo", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	_assert_true(bool(plan_a["smart_hold_active"]), "雙特產迴圈智慧留艙應為啟用")
	_assert_eq_int(int(plan_a["usable_slots"]), (int(plan_a["total_slots"]) * 95) / 100, "可用艙位預算應為 95%")
	_assert_true(int(plan_a["cur_stop_auto_slot_cap"]) < int(plan_a["total_slots"]), "首港配額不得佔滿 100% 貨艙")
	_assert_true(int(plan_a["effective_reserve_slots"]) > 0, "應為後續站點計算正向彈性保留格數")
	_assert_true(int(plan_a["other_hold_share_pct"]) > 0, "應為後續站點預留正向比例艙位")
	_assert_true(int(plan_a["cur_stop_auto_slot_cap"]) >= (int(plan_a["usable_slots"]) * 65) / 100, "當站至少可動用 65% 可用餘艙")

	var exec_r: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		fl, ctrl, nb_sim.market(), world.get_player_warehouse("ningbo", PLAYER_ID),
		world.ledger(), 1, world.current_tick(), int(cfg["port_min_stay_ticks"]),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"],
		Callable(), world.hull_repair_manager(), world, world.tavern_manager()
	)
	_assert_true(bool(exec_r.get("ok", false)), "場景 A 靠港執行應成功")
	_assert_true(bool(world.accounting_engine().consume_events(exec_r.get("accounting_events", [])).get("ok", false)), "場景 A 會計事件入帳應成功")
	var used_bf: Array = fl.cargo_hold.used_cargo_space_big(cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"])
	_assert_true(BigFrac.cmp(used_bf, BigFrac.from_int_frac(fl.total_cargo_capacity)) < 0, "執行後首港貨艙嚴禁買滿 100%")
	var int_r: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(int_r.get("ok", false)), "場景 A 五大守恆紅線須為 0 raw (%s)" % JSON.stringify(int_r))
	print("[G15] Scene A passed")


func _test_scene_b_workshop_demand_scaling() -> void:
	var built: Dictionary = _build_world("ningbo", "500000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var cfg: Dictionary = world.config()
	var qs: int = int(cfg["qty_scale"])
	_assert_true(bool(world.player_establish_warehouse(p_acct, "yuegang").get("ok", false)), "月港開棧應成功")

	var cfg_r: Dictionary = world.configure_player_auto_route(FLEET_ID, {
		"route_name": "寧月原料補棧線",
		"enabled": true,
		"smart_hold_reserve": false,
		"stops": [
			{"port_id": "ningbo", "actions": [{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "raw_silk", "mode": AutoRoute.ACTION_MODE_AUTO}]},
			{"port_id": "yuegang", "actions": [{"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "good_id": "raw_silk", "mode": AutoRoute.ACTION_MODE_AUTO}]},
		],
	})
	_assert_true(bool(cfg_r.get("ok", false)), "場景 B 設定航線應成功")
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	var yg_sim = world.get_city("yuegang")
	var yg_wh: Warehouse = world.get_player_warehouse("yuegang", PLAYER_ID)

	var plan_before: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 1, yg_sim.market(), yg_wh,
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	_assert_eq_int(int((plan_before["action_plans"] as Array)[0]["target_stock_raw"]), 40 * qs, "無工坊純轉運倉預設目標應為 40 件")

	# 注入一座日耗 5 件 raw_silk 的玩家工坊 -> 18 日水位應自動放大為 90 件
	var ws_in: Simulation.WorkshopState = Simulation.WorkshopState.new()
	ws_in.workshop_id = "p_ws_g15_silk"
	ws_in.owner_account = p_acct.duplicate()
	ws_in.warehouse_id = ["player", "yuegang", PLAYER_ID]
	ws_in.recipe_id = "ws_silk"
	ws_in.output_good_id = "silk_fabric"
	ws_in.max_workers = 10
	ws_in.active_workers = 10
	ws_in.is_mothballed = false
	ws_in.capacity_ratio = BigFrac.one()
	ws_in.full_input_demands = [["raw_silk", 5 * qs]]
	ws_in.full_output_qty_raw = 3 * qs
	yg_sim._workshops.append(ws_in)

	var plan_after: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 1, yg_sim.market(), yg_wh,
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	_assert_eq_int(int((plan_after["action_plans"] as Array)[0]["target_stock_raw"]), 90 * qs, "新建工坊後目標水位應自動放大至 90 件")
	_assert_true(String((plan_after["action_plans"] as Array)[0]["reason_zh"]).contains("18 日原料水位"), "理由應明示 18 日原料水位")
	print("[G15] Scene B passed")


func _test_scene_c_market_warehouse_split_no_mis_sell() -> void:
	var built: Dictionary = _build_world("hongkong", "500000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var cfg: Dictionary = world.config()
	var qs: int = int(cfg["qty_scale"])
	_assert_true(bool(world.player_establish_warehouse(p_acct, "yuegang").get("ok", false)), "月港開棧應成功")

	var yg_sim = world.get_city("yuegang")
	var yg_wh: Warehouse = world.get_player_warehouse("yuegang", PLAYER_ID)
	# 在月港注入日耗 2 件 timber 工坊（18 日目標 = 36 件），現存 6 件 -> 缺口 30 件
	var ws_tim: Simulation.WorkshopState = Simulation.WorkshopState.new()
	ws_tim.workshop_id = "p_ws_g15_tim"
	ws_tim.owner_account = p_acct.duplicate()
	ws_tim.warehouse_id = ["player", "yuegang", PLAYER_ID]
	ws_tim.recipe_id = "ws_bricks"
	ws_tim.output_good_id = "bricks"
	ws_tim.max_workers = 10
	ws_tim.active_workers = 10
	ws_tim.is_mothballed = false
	ws_tim.capacity_ratio = BigFrac.one()
	ws_tim.full_input_demands = [["timber", 2 * qs]]
	ws_tim.full_output_qty_raw = 2 * qs
	yg_sim._workshops.append(ws_tim)

	var hk_sim = world.get_city("hongkong")
	var p_idx: int = world.ledger().find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var pre_rcpt: Dictionary = yg_sim.market().buy_from_city(world.active_round_index(), p_idx, "timber", 6 * qs, yg_wh, null)
	_assert_true(not pre_rcpt.is_empty(), "月港前置備料 6 件木材應成功")
	_assert_true(bool(world.accounting_engine().consume_events(pre_rcpt.get("accounting_events", [])).get("ok", false)), "月港前置備料會計事件入帳應成功")
	_assert_true(bool(world.player_buy_for_fleet(FLEET_ID, "timber", 30 * qs).get("ok", false)), "香港買入 30 件 timber 入艙應成功")

	var cfg_r: Dictionary = world.configure_player_auto_route(FLEET_ID, {
		"route_name": "港月木材保留線",
		"enabled": true,
		"smart_hold_reserve": true,
		"stops": [
			{"port_id": "hongkong", "actions": [{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "timber", "mode": AutoRoute.ACTION_MODE_AUTO}]},
			{"port_id": "yuegang", "actions": [{"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "good_id": "timber", "mode": AutoRoute.ACTION_MODE_AUTO}]},
		],
	})
	_assert_true(bool(cfg_r.get("ok", false)), "場景 C 設定航線應成功")
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)

	var plan_hk: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 0, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	_assert_eq_int(int((plan_hk["reserved_for_warehouse"] as Dictionary).get("timber", 0)), 30 * qs, "應保留全部 30 件木材給下游自家工坊")
	_assert_eq_int(int((plan_hk["action_plans"] as Array)[0]["est_qty_raw"]), 0, "中繼港市集可賣量應為 0")

	var exec_r: Dictionary = AutoRoute.execute_player_auto_route_at_port(
		fl, ctrl, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
		world.ledger(), world.active_round_index(), world.current_tick(), int(cfg["port_min_stay_ticks"]),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"],
		Callable(), world.hull_repair_manager(), world, world.tavern_manager()
	)
	_assert_true(bool(exec_r.get("ok", false)), "場景 C 中繼港執行應成功")
	_assert_true(bool(world.accounting_engine().consume_events(exec_r.get("accounting_events", [])).get("ok", false)), "場景 C 會計事件入帳應成功")
	_assert_eq_int(fl.cargo_hold.quantity_of("timber"), 30 * qs, "中繼港 AUTO 賣出不得誤賣任何 1 件工坊原料")
	var int_rc: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(int_rc.get("ok", false)), "場景 C 五大守恆紅線須為 0 raw (%s)" % JSON.stringify(int_rc))
	print("[G15] Scene C passed")


func _test_scene_d_fog_and_legacy_migration() -> void:
	var built: Dictionary = _build_world("ningbo", "500000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var cfg: Dictionary = world.config()
	var qs: int = int(cfg["qty_scale"])

	# 移除 batavia 情報快照模擬 observed_tick == 0
	var hook: Object = world.intel_sync_hook() as Object
	if hook != null:
		var p_key: String = "player:%s" % PLAYER_ID
		var ol: Dictionary = hook.get("_owner_ledgers") as Dictionary
		if ol.has(p_key):
			(ol[p_key] as Dictionary).erase("batavia")

	var stop_a: Dictionary = AutoRoute.make_stop("ningbo", [
		AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "tea", null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO)
	])
	var stop_b: Dictionary = AutoRoute.make_stop("batavia", [
		AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "tea", null, null, null, null, false, AutoRoute.DEFAULT_MIN_MARGIN_BPS, AutoRoute.ACTION_MODE_AUTO)
	])
	var ctrl: AutoRoute.RouteController = AutoRoute.create_route([stop_a, stop_b], world.sea_chart(), 0, true, true, null, null, "迷霧線", 1, 20, AutoRoute.CREW_REFILL_NONE, false, AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW, 0, false, 2, AutoRoute.DEFAULT_COMBAT_DOCTRINE, false)
	var plan: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 0, world.get_city("ningbo").market(), world.get_player_warehouse("ningbo", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	var p0: Dictionary = (plan["action_plans"] as Array)[0] as Dictionary
	_assert_eq_str(String(p0["fog_tier"]), "fog", "未探明港 fog_tier 應為 fog")
	_assert_true(int(p0["est_qty_units"]) <= 10, "未探明港保守試探配額不得超過 10 件")
	_assert_true(String(p0["reason_zh"]).contains("未探明港採保守試探配額 10 件"), "應顯示未探明港保守試探理由")

	# 模擬 G13/G14 舊存檔字典遷移（無 mode、無 smart_hold_reserve）
	var legacy_state: Dictionary = ctrl.export_save_state()
	legacy_state.erase("smart_hold_reserve")
	legacy_state["stops"] = [
		{
			"port_id": "ningbo",
			"actions": [
				{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "tea", "quantity_raw": null, "unlimited_qty": true, "price_limit": null},
				{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "raw_silk", "quantity_raw": 12 * qs, "price_limit": null},
			],
		},
		{
			"port_id": "yuegang",
			"actions": [
				{"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "good_id": "tea", "quantity_raw": null, "fill_up_to_qty_raw": 50 * qs, "price_limit": null},
			],
		},
	]
	var migrated: AutoRoute.RouteController = AutoRoute.RouteController.restore_save_state(legacy_state)
	_assert_true(migrated.smart_hold_reserve(), "舊存檔遷移後 smart_hold_reserve 應補為 true")
	var m_a0: Dictionary = ((migrated.stops()[0] as Dictionary)["actions"] as Array)[0] as Dictionary
	var m_a1: Dictionary = ((migrated.stops()[0] as Dictionary)["actions"] as Array)[1] as Dictionary
	var m_b0: Dictionary = ((migrated.stops()[1] as Dictionary)["actions"] as Array)[0] as Dictionary
	_assert_eq_str(String(m_a0["mode"]), AutoRoute.ACTION_MODE_FULL, "舊不限動作應遷移為 FULL")
	_assert_eq_str(String(m_a1["mode"]), AutoRoute.ACTION_MODE_FIXED, "舊定額動作應遷移為 FIXED")
	_assert_eq_int(int(m_a1["fixed_qty_raw"]), 12 * qs, "舊定額數值應無損遷移至 fixed_qty_raw")
	_assert_eq_str(String(m_b0["mode"]), AutoRoute.ACTION_MODE_AUTO, "舊補齊水線應遷移為 AUTO")
	_assert_eq_int(int(m_b0["target_stock_raw"]), 50 * qs, "舊水線目標應保留至 target_stock_raw")
	world.set_player_auto_route(FLEET_ID, migrated)
	_assert_true(bool(world.advance_day().get("ok", false)), "遷移後航線跨日結應零錯誤運行")
	_assert_true(bool(WorldSave.verify_world_integrity(world).get("ok", false)), "遷移後跨日結五大守恆紅線須為 0 raw")
	print("[G15] Scene D passed")


func _test_ui_modal_smoke() -> void:
	var assets := AssetProvider.new()
	var tb := ThemeBuilder.new(assets)
	var session := GameSession.new()
	var init_r: Dictionary = session.start_new_game(TEST_SEED, {
		"player_display_name": "G15測試號",
		"home_port_id": "ningbo",
		"ship_type_id": "fuchuan",
		"starting_cash": "500000",
	})
	_assert_true(bool(init_r.get("ok", false)), "GameSession 開局失敗")
	if not bool(init_r.get("ok", false)):
		return
	var tpl: Dictionary = session.build_auto_route_shuttle_template("ningbo", "yuegang", "tea", "sugar")
	_assert_true(bool(tpl.get("ok", false)), "雙港範本應建立成功")
	var first_act: Dictionary = (((tpl["stops"] as Array)[0] as Dictionary)["actions"] as Array)[0] as Dictionary
	_assert_eq_str(String(first_act.get("mode", "")), AutoRoute.ACTION_MODE_AUTO, "雙港範本預設應為 AUTO")

	var save_r: Dictionary = session.execute_save_player_auto_route("player_fleet_1", {
		"route_name": "UI煙霧測試線",
		"enabled": false,
		"smart_hold_reserve": true,
		"stops": tpl["stops"],
	})
	_assert_true(bool(save_r.get("ok", false)), "儲存 AUTO 航線應成功")

	var modal := AutoRouteModal.new()
	root.add_child(modal)
	modal.setup(session, assets, tb)
	modal.open_modal("player_fleet_1")
	modal.set_active_tab(AutoRouteModal.TAB_SCHEDULE)

	var ctrls: Dictionary = modal.get_controls()
	_assert_true(ctrls.get("btn_smart_hold", null) is Button, "應具備非 CheckBox 之智慧留艙器物切換鈕")
	var btn_sh: Button = ctrls["btn_smart_hold"] as Button
	_assert_true(bool(modal.get_draft_snapshot()["smart_hold_reserve"]), "草稿預設應開啟智慧留艙")
	btn_sh.pressed.emit()
	_assert_true(not bool(modal.get_draft_snapshot()["smart_hold_reserve"]), "點擊智慧留艙鈕應切換為 false")
	btn_sh.pressed.emit()
	_assert_true(bool(modal.get_draft_snapshot()["smart_hold_reserve"]), "再次點擊應切換回 true")

	var est_lbl: Node = modal.find_child("EstLabel_0_0", true, false)
	_assert_true(est_lbl is Label, "AUTO 模式應渲染 EstLabel_0_0")
	if est_lbl is Label:
		var t: String = (est_lbl as Label).text
		_assert_true(t.contains("預估") and t.contains("件（") and t.contains("格）"), "預估文字應符合「預估 N 件（M 格）」格式，actual=%s" % t)
		_assert_true(not t.contains("×") and not t.contains("|"), "預估文字嚴禁乘號與管線")
		_assert_true(not (est_lbl as Label).tooltip_text.is_empty(), "AUTO 預估標籤應附一行白話 tooltip")

	# M7-3 跨 Tick 原地更新驗證：同一排程鍵呼叫 refresh()，EstLabel 節點實例必須保持不變
	var before_id: int = est_lbl.get_instance_id() if est_lbl != null else 0
	modal.refresh()
	var after_lbl: Node = modal.find_child("EstLabel_0_0", true, false)
	_assert_true(after_lbl != null and after_lbl.get_instance_id() == before_id, "M7-3 跨 Tick 刷新嚴禁拆毀重建動作列節點")

	modal.queue_free()
	print("[G15] UI smoke passed")
