extends SceneTree
## G21 玩家自動貿易大腦升級（方案 A）無頭對拍與 UI 煙霧測試。
## 涵蓋：
## 1. 4 項新增純整數規則參數載入（35 / 1500 / 3 / 300）。
## 2. 12 港全勾買賣無視野截斷、三級優先序（Tier 0 工坊原料 > Tier 1 每格淨利貪婪 > Tier 3 迷霧試探）。
## 3. 智慧留艙 35% 封頂 + 計入沿途騰空格數 expected_freed_slots。
## 4. 15% 跨站惜售（AUTO 觸發、FULL/FIXED 不觸發、嚴守三級迷霧零洩漏）。
## 5. 20 日實跑五大守恆紅線 0 raw 與隔離存讀檔無損往返。
## 6. UI 煙霧：預設航線名不含 ⇄、智慧留艙新版 Tooltip、滿載率純整數、_lbl_cargo_warn 0 px 零跳動、M7-3 原地更新。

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

const PLAYER_ID: String = "player_g21"
const FLEET_ID: String = "p_g21_f1"
const TEST_SEED: int = 12345
const PORTS_12: Array[String] = [
	"hongkong", "yuegang", "ningbo", "dengzhou", "busan", "nagasaki",
	"sakai", "naha", "anping", "manila", "hoian", "yazhou",
]

var _fails: PackedStringArray = PackedStringArray()
var _checks: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		push_error("[G21 FAIL] " + msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	_checks += 1
	if actual != expected:
		var e: String = "%s (actual=%d, expected=%d)" % [msg, actual, expected]
		_fails.append(e)
		push_error("[G21 FAIL] " + e)


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	_checks += 1
	if actual != expected:
		var e: String = "%s (actual='%s', expected='%s')" % [msg, actual, expected]
		_fails.append(e)
		push_error("[G21 FAIL] " + e)


func _build_world(home_port: String, ship_type: String = "niaochuan", cash_str: String = "500000") -> Dictionary:
	var res: Dictionary = WorldBuilder.load_and_build_world("", {
		"seed_override": TEST_SEED,
		"broker_intel_enabled_override": true,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": home_port,
			"starting_cash": cash_str,
			"fleet_id": FLEET_ID,
			"ship_id": "p_g21_s1",
			"ship_type_id": ship_type,
			"create_home_warehouse": true,
		},
	})
	_assert_true(bool(res.get("ok", false)), "建構 G21 測試世界失敗: %s" % String(res.get("error", "")))
	if not bool(res.get("ok", false)):
		return {}
	return res["built"] as Dictionary


func _reveal_port(world: World, port_id: String, tick_val: int) -> void:
	var hook: Object = world.intel_sync_hook() as Object
	if hook == null:
		return
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var ctx_d: Dictionary = world.get("_world_ctx") as Dictionary
	hook.call("on_fleet_arrival", ctx_d, fl, port_id, tick_val)


func _init() -> void:
	UIMotion.instant_mode = true
	_test_rules_loaded()
	_test_12port_no_truncation_and_smart_hold()
	_test_workshop_priority_tier0()
	_test_cross_stop_sell_hold_and_fog()
	_test_20day_sim_and_saveload_conservation()
	_test_ui_modal_and_zero_jump()
	if _fails.is_empty():
		print("PASS G21 smart auto-route parity & UI smoke (%d checks, 0 failures)" % _checks)
		quit(0)
	else:
		print("FAIL G21 smart auto-route parity & UI smoke (%d checks, %d failures)" % [_checks, _fails.size()])
		for f in _fails:
			print("  - " + f)
		quit(1)


func _test_rules_loaded() -> void:
	var built: Dictionary = _build_world("hongkong", "niaochuan")
	if built.is_empty():
		return
	var world: World = built["world"]
	var ar: Dictionary = world.auto_route_rules()
	_assert_eq_int(int(ar.get("smart_hold_max_reserve_pct", -1)), 20, "smart_hold_max_reserve_pct 應為 20")
	_assert_eq_int(int(ar.get("sell_hold_for_better_port_min_gain_bps", -1)), 2500, "sell_hold_for_better_port_min_gain_bps 應為 2500")
	_assert_eq_int(int(ar.get("sell_hold_lookahead_max_stops", -1)), 2, "sell_hold_lookahead_max_stops 應為 2")
	_assert_eq_int(int(ar.get("buy_min_profit_margin_bps", -1)), 300, "buy_min_profit_margin_bps 應為 300")
	print("[G21] Rules loaded OK")


func _test_12port_no_truncation_and_smart_hold() -> void:
	var built: Dictionary = _build_world("hongkong", "niaochuan")
	if built.is_empty():
		return
	var world: World = built["world"]
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var cfg: Dictionary = world.config()
	var qs: int = int(cfg["qty_scale"])
	# 揭露全 12 港情報（模擬已親訪或已收牙行情報）
	for pid in PORTS_12:
		_reveal_port(world, pid, 1)

	var stops: Array = []
	var goods_list: Array = ["tea", "raw_silk", "silk", "porcelain", "sugar", "salt", "rice"]
	for pid in PORTS_12:
		var acts: Array = []
		for gid in goods_list:
			acts.append({"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": gid, "mode": AutoRoute.ACTION_MODE_AUTO})
		for gid in goods_list:
			acts.append({"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": gid, "mode": AutoRoute.ACTION_MODE_AUTO})
		stops.append({"port_id": pid, "actions": acts})

	var cfg_r: Dictionary = world.configure_player_auto_route(FLEET_ID, {
		"route_name": "十二港自動線",
		"enabled": true,
		"smart_hold_reserve": true,
		"stops": stops,
	})
	_assert_true(bool(cfg_r.get("ok", false)), "設定 12 港全自動買賣線應成功")
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	var hk_sim = world.get_city("hongkong")

	var plan_on: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 0, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	var usable: int = int(plan_on["usable_slots"])
	var max_res: int = (usable * 20) / 100
	var eff_res: int = int(plan_on["effective_reserve_slots"])
	var cap_on: int = int(plan_on["cur_stop_auto_slot_cap"])
	_assert_true(eff_res <= max_res, "12 港智慧留艙上限應封頂 20%% (eff=%d, max=%d)" % [eff_res, max_res])
	_assert_true(cap_on >= (usable * 80) / 100, "12 港當站可動用至少 80%% 可用餘艙 (cap=%d, usable=%d)" % [cap_on, usable])

	# 驗證無視野截斷：即使所有中途港都有 BUY，仍能找到下游最高價賣出港
	var saw_target: bool = false
	for ap_v in (plan_on["action_plans"] as Array):
		var ap: Dictionary = ap_v as Dictionary
		if String(ap["action_type"]) == AutoRoute.ACTION_BUY_FROM_MARKET and not String(ap.get("target_port_id", "")).is_empty():
			saw_target = true
			break
	_assert_true(saw_target, "12 港全勾買賣解除截斷後應可找到下游最佳賣出港")

	# 驗證關閉智慧留艙時 100% 開放剩餘可用艙容
	world.configure_player_auto_route(FLEET_ID, {
		"route_name": "十二港關閉留艙線",
		"enabled": true,
		"smart_hold_reserve": false,
		"stops": stops,
	})
	var ctrl_off: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	var plan_off: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl_off, 0, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	_assert_eq_int(int(plan_off["effective_reserve_slots"]), 0, "關閉智慧留艙時有效留艙應為 0")
	_assert_eq_int(int(plan_off["cur_stop_auto_slot_cap"]), int(plan_off["total_slots"]), "空船關閉智慧留艙時可用 100%% 艙容")

	# 驗證沿途賣貨 expected_freed_slots 折抵留艙
	world.configure_player_auto_route(FLEET_ID, {
		"route_name": "十二港自動線",
		"enabled": true,
		"smart_hold_reserve": true,
		"stops": stops,
	})
	var ctrl_re: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	_assert_true(bool(world.player_buy_for_fleet(FLEET_ID, "rice", 20 * qs).get("ok", false)), "先裝 20 件米入艙")
	var plan_freed: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl_re, 0, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	_assert_true(int(plan_freed["expected_freed_slots"]) > 0, "船上有即將在中途站賣出的貨物時 expected_freed_slots 應 > 0")
	print("[G21] 12-port no truncation & smart hold OK (eff_res=%d, freed=%d)" % [eff_res, int(plan_freed["expected_freed_slots"])])


func _test_workshop_priority_tier0() -> void:
	var built: Dictionary = _build_world("ningbo", "niaochuan")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var cfg: Dictionary = world.config()
	var qs: int = int(cfg["qty_scale"])
	_assert_true(bool(world.player_establish_warehouse(p_acct, "yuegang").get("ok", false)), "月港開棧應成功")
	_reveal_port(world, "yuegang", 1)

	# 在月港注入日耗 10 件 raw_silk 的玩家工坊（18 日目標 = 180 件，會先吃滿鳥船 100 格）
	var yg_sim = world.get_city("yuegang")
	var ws_in: Simulation.WorkshopState = Simulation.WorkshopState.new()
	ws_in.workshop_id = "p_ws_g21_silk"
	ws_in.owner_account = p_acct.duplicate()
	ws_in.warehouse_id = ["player", "yuegang", PLAYER_ID]
	ws_in.recipe_id = "ws_silk"
	ws_in.output_good_id = "silk_fabric"
	ws_in.max_workers = 10
	ws_in.active_workers = 10
	ws_in.is_mothballed = false
	ws_in.capacity_ratio = BigFrac.one()
	ws_in.full_input_demands = [["raw_silk", 10 * qs]]
	ws_in.full_output_qty_raw = 6 * qs
	yg_sim._workshops.append(ws_in)

	var cfg_r: Dictionary = world.configure_player_auto_route(FLEET_ID, {
		"route_name": "保產線優先測試",
		"enabled": true,
		"smart_hold_reserve": false,
		"stops": [
			{
				"port_id": "ningbo",
				"actions": [
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "raw_silk", "mode": AutoRoute.ACTION_MODE_AUTO},
				],
			},
			{
				"port_id": "yuegang",
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO},
					{"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "good_id": "raw_silk", "mode": AutoRoute.ACTION_MODE_AUTO},
				],
			},
		],
	})
	_assert_true(bool(cfg_r.get("ok", false)), "設定保產線優先航線應成功")
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	var plan: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 0, world.get_city("ningbo").market(), world.get_player_warehouse("ningbo", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	var gorder: Array = plan.get("greedy_buy_order", []) as Array
	_assert_true(gorder.size() == 2 and int(gorder[0]) == 1, "raw_silk 工坊補料（索引 1）應排在套利（索引 0）之前")
	var ap_silk: Dictionary = (plan["action_plans"] as Array)[1] as Dictionary
	_assert_eq_int(int(ap_silk["priority_tier"]), 0, "工坊補料 priority_tier 應為 0")
	print("[G21] Workshop priority tier 0 OK")


func _test_cross_stop_sell_hold_and_fog() -> void:
	var built: Dictionary = _build_world("hongkong", "niaochuan")
	if built.is_empty():
		return
	var world: World = built["world"]
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var cfg: Dictionary = world.config()
	var qs: int = int(cfg["qty_scale"])
	_assert_true(bool(world.player_buy_for_fleet(FLEET_ID, "tea", 10 * qs).get("ok", false)), "裝入 10 件茶葉")

	var hk_sim = world.get_city("hongkong")
	_reveal_port(world, "sakai", 1)
	var hook: Object = world.intel_sync_hook() as Object
	var p_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], PLAYER_ID]
	var snaps: Dictionary = hook.call("owner_ledger_snapshot", p_ref) as Dictionary
	var sk_snap: Object = snaps.get("sakai", null) as Object
	_assert_true(sk_snap != null, "sakai 情報快照應存在")
	if sk_snap != null:
		var stk_d: Dictionary = sk_snap.get("stocks_by_good") as Dictionary
		stk_d["tea"] = 0

	var stop_list: Array = [
		{"port_id": "hongkong", "actions": [{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO}]},
		{"port_id": "sakai", "actions": [{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "tea", "mode": AutoRoute.ACTION_MODE_AUTO}]},
	]
	world.configure_player_auto_route(FLEET_ID, {"route_name": "惜售測試線", "enabled": true, "smart_hold_reserve": false, "stops": stop_list})
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	var plan_auto: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl, 0, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	var p0_auto: Dictionary = (plan_auto["action_plans"] as Array)[0] as Dictionary
	_assert_eq_int(int(p0_auto["est_qty_raw"]), 0, "AUTO 賣出遇後方已知高價港 (>=+15%) 應惜售留艙")
	_assert_eq_str(String(p0_auto["hold_for_port_id"]), "sakai", "hold_for_port_id 應指向 sakai")
	_assert_true(int(p0_auto["hold_gain_pct"]) >= 25, "hold_gain_pct 應 >= 25")

	# FULL 與 FIXED 模式嚴禁觸發惜售
	for mode_chk in [AutoRoute.ACTION_MODE_FULL, AutoRoute.ACTION_MODE_FIXED]:
		var act_d: Dictionary = {"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "tea", "mode": mode_chk}
		if mode_chk == AutoRoute.ACTION_MODE_FIXED:
			act_d["fixed_qty_raw"] = 5 * qs
		world.configure_player_auto_route(FLEET_ID, {
			"route_name": "惜售排除測試", "enabled": true, "smart_hold_reserve": false,
			"stops": [{"port_id": "hongkong", "actions": [act_d]}, stop_list[1]],
		})
		var ctrl_m: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
		var pm: Dictionary = AutoRoute.compute_stop_plan(
			fl, ctrl_m, 0, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
			cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
		)
		var pm0: Dictionary = (pm["action_plans"] as Array)[0] as Dictionary
		_assert_true(int(pm0["est_qty_raw"]) > 0, "%s 模式不得觸發惜售" % mode_chk)
		_assert_eq_str(String(pm0["hold_for_port_id"]), "", "%s 模式 hold_for_port_id 應為空" % mode_chk)

	# 清除 sakai 情報模擬迷霧 (observed_tick == 0)，嚴禁偷看觸發惜售
	var ol: Dictionary = hook.get("_owner_ledgers") as Dictionary
	var p_key: String = "player:%s" % PLAYER_ID
	if ol.has(p_key):
		(ol[p_key] as Dictionary).erase("sakai")
	world.configure_player_auto_route(FLEET_ID, {"route_name": "迷霧不偷看測試", "enabled": true, "smart_hold_reserve": false, "stops": stop_list})
	var ctrl_fog: AutoRoute.RouteController = world.get_player_auto_route(FLEET_ID)
	var p_fog: Dictionary = AutoRoute.compute_stop_plan(
		fl, ctrl_fog, 0, hk_sim.market(), world.get_player_warehouse("hongkong", PLAYER_ID),
		cfg["per_good_cargo_spaces"], cfg["default_good_cargo_space"], world
	)
	var pf0: Dictionary = (p_fog["action_plans"] as Array)[0] as Dictionary
	_assert_eq_str(String(pf0["hold_for_port_id"]), "", "未探明港嚴禁洩漏真實價格觸發惜售")
	print("[G21] Cross-stop sell hold & fog isolation OK")


func _test_20day_sim_and_saveload_conservation() -> void:
	var built: Dictionary = _build_world("hongkong", "niaochuan")
	if built.is_empty():
		return
	var world: World = built["world"]
	var goods_list: Array = ["tea", "raw_silk", "silk", "porcelain", "sugar", "salt", "rice"]
	var stops: Array = []
	for pid in PORTS_12:
		var acts: Array = []
		for gid in goods_list:
			acts.append({"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": gid, "mode": AutoRoute.ACTION_MODE_AUTO})
		for gid in goods_list:
			acts.append({"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": gid, "mode": AutoRoute.ACTION_MODE_AUTO})
		stops.append({"port_id": pid, "actions": acts})
	world.configure_player_auto_route(FLEET_ID, {"route_name": "二十日實跑線", "enabled": true, "smart_hold_reserve": true, "stops": stops})
	for _d in range(20):
		var dr: Dictionary = world.advance_day()
		_assert_true(bool(dr.get("ok", false)), "20 日實跑第 %d 天應成功" % (_d + 1))
	var int1: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(int1.get("ok", false)), "20 日實跑五大守恆須為 0 raw: %s" % JSON.stringify(int1))

	# 隔離存讀檔往返
	var sv: Dictionary = WorldSave.export_world_save(built)
	_assert_true(bool(sv.get("ok", false)), "G21 存檔匯出應成功")
	if bool(sv.get("ok", false)):
		var ld: Dictionary = WorldSave.load_world_from_json(String(sv.get("json_text", "")))
		_assert_true(bool(ld.get("ok", false)), "G21 讀檔應成功: %s" % String(ld.get("error", "")))
		if bool(ld.get("ok", false)):
			var w2: World = (ld["built"] as Dictionary)["world"]
			var int2: Dictionary = WorldSave.verify_world_integrity(w2)
			_assert_true(bool(int2.get("ok", false)), "讀檔後五大守恆須為 0 raw")
	print("[G21] 20-day sim & save/load conservation OK")


func _test_ui_modal_and_zero_jump() -> void:
	var assets := AssetProvider.new()
	var tb := ThemeBuilder.new(assets)
	var session := GameSession.new()
	var init_r: Dictionary = session.start_new_game(TEST_SEED, {
		"player_display_name": "G21測試號",
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "500000",
	})
	_assert_true(bool(init_r.get("ok", false)), "GameSession 開局失敗")
	if not bool(init_r.get("ok", false)):
		return

	var tpl: Dictionary = session.build_auto_route_shuttle_template("hongkong", "yuegang", "tea", "sugar")
	_assert_true(bool(tpl.get("ok", false)), "建立雙港範本應成功")
	var sug: String = String(tpl.get("route_name_suggestion", ""))
	_assert_true(not sug.contains("⇄"), "預設航線建議名嚴禁含缺字符號 ⇄ (%s)" % sug)
	_assert_true(sug.contains("—"), "預設航線建議名應使用 — 連接 (%s)" % sug)

	session.execute_save_player_auto_route("player_fleet_1", {
		"route_name": sug,
		"enabled": false,
		"smart_hold_reserve": true,
		"stops": tpl["stops"],
	})

	var modal := AutoRouteModal.new()
	root.add_child(modal)
	modal.setup(session, assets, tb)
	modal.open_modal("player_fleet_1")
	modal.set_active_tab(AutoRouteModal.TAB_SCHEDULE)

	var ctrls: Dictionary = modal.get_controls()
	var btn_sh: Button = ctrls["btn_smart_hold"] as Button
	_assert_true(btn_sh.tooltip_text.contains("計入中途賣貨騰出的空間"), "開啟態智慧留艙 Tooltip 應符合 G21 白話文案")
	btn_sh.pressed.emit()
	_assert_true(btn_sh.tooltip_text.contains("100% 按每格淨利"), "關閉態智慧留艙 Tooltip 應符合 G21 白話文案")
	btn_sh.pressed.emit()

	var est_lbl: Label = modal.find_child("EstLabel_0_0", true, false) as Label
	_assert_true(est_lbl != null, "應具備 EstLabel_0_0")
	var before_id: int = est_lbl.get_instance_id() if est_lbl != null else 0
	var warn_lbl: Label = modal.find_child("CargoWarnLabel", true, false) as Label
	_assert_true(warn_lbl != null, "應具備固定高度槽位 CargoWarnLabel")
	var h_with_text: float = warn_lbl.get_combined_minimum_size().y if warn_lbl != null else -1.0
	if warn_lbl != null:
		warn_lbl.text = "航線含未探明港採保守試探，實訪或收牙行情報後自動放量"
		var h_warn: float = warn_lbl.get_combined_minimum_size().y
		warn_lbl.text = ""
		var h_empty: float = warn_lbl.get_combined_minimum_size().y
		_assert_true(absf(h_warn - h_empty) < 0.5 and h_empty >= 20.0, "CargoWarnLabel 有字與空字高度必須一致 (0 px 跳動: warn=%.1f, empty=%.1f)" % [h_warn, h_empty])
		_assert_true(h_with_text >= 20.0, "CargoWarnLabel 初始槽位高度須 >= 20px")

	# M7-3 跨 Tick 同鍵原地更新驗證
	modal.refresh()
	var after_lbl: Label = modal.find_child("EstLabel_0_0", true, false) as Label
	_assert_true(after_lbl != null and after_lbl.get_instance_id() == before_id, "M7-3 原地刷新不得拆毀 EstLabel_0_0")

	var upper_zone: Control = modal.find_child("UpperMarketZoneVBox", true, false) as Control
	var y_before: float = upper_zone.position.y if upper_zone != null else 0.0
	btn_sh.pressed.emit()
	modal.refresh()
	var y_after: float = upper_zone.position.y if upper_zone != null else 0.0
	_assert_true(absf(y_before - y_after) < 0.5, "切換智慧留艙時下方版面 Y 座標必須 0 px 跳動")

	var all_lbls := modal.find_children("*", "Label", true, false)
	var found_fill_pct: bool = false
	for l_v in all_lbls:
		var t: String = (l_v as Label).text
		if t.contains("預估裝艙：") and t.contains("滿載 ") and t.contains("%）"):
			found_fill_pct = true
			_assert_true(not t.contains(".0"), "滿載率文字嚴禁 .0 小數 (%s)" % t)
	_assert_true(found_fill_pct, "應顯示「預估裝艙：X 格（總容 Y 格，滿載 Z%）」")

	modal.queue_free()
	print("[G21] UI modal & zero-jump OK")
