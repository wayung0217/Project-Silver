extends SceneTree
## M7-1 Batch 1 專項驗收測試：
##   1. 全部 7 款可造船型（含武裝商船、關船長崎/堺限定、龜甲船釜山限定與淺港禁造深水船）；
##   2. 寧波（shallow + small）雙軌籌料（外部急單＋船艙／商棧免稅直供）、疏浚轉深消除駁船懲罰、
##      小→中→大船廠連續解鎖與五大硬紅線 0 raw；
##   3. 同港兩支玩家船隊直接調撥單艦（超載攔截不變動、自動轉移溢出貨物＋雙軌成本、最後一艘自動併隊退役）；
##   4. 盤中第 11 tick（含籌料中／施工中／已完工三港）無損存讀檔續跑 15 天（360 ticks）0 raw 精確對照，
##      以及移除 M7-1 新欄位之 G6B v1 舊存檔向後相容載入與推進驗證。

const StrictJson = preload("res://core/io/strict_json.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")

const PLAYER_ID: String = "player_1"
const FLEET_PRIMARY: String = "player_fleet_1"
const SHIP_PRIMARY: String = "player_ship_1"
const TEST_SEED: int = 42
const TEST_SAVE_UNIX: int = 1766100000
const MIDDAY_TARGET_TICK_IN_DAY: int = 11
const TICKS_PER_DAY: int = 24
const PARITY_RUN_DAYS: int = 15
const V1_ADVANCE_DAYS: int = 3
const FAST_BUILD_DAYS: int = 2
const EXPECTED_BUILDABLE_COUNT: int = 7
const EXPECTED_TOTAL_SHIPS: int = 8
const EXPECTED_DREDGE_FEE: int = 80000
const EXPECTED_MED_FEE: int = 50000
const EXPECTED_LARGE_FEE: int = 120000
const EXPECTED_MED_DAYS: int = 20
const EXPECTED_DREDGE_DAYS: int = 30
const EXPECTED_LARGE_DAYS: int = 40
const EXPECTED_LIGHTERAGE_EXTRA_TICKS: int = 8

var _failed: int = 0


func _fail(msg: String) -> void:
	_failed += 1
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		var min_len: int = mini(actual.length(), expected.length())
		var diff_at: int = min_len
		for i in range(min_len):
			if actual[i] != expected[i]:
				diff_at = i
				break
		var a_snip: String = actual.substr(maxi(0, diff_at - 40), 160) if actual.length() > 260 else actual
		var e_snip: String = expected.substr(maxi(0, diff_at - 40), 160) if expected.length() > 260 else expected
		_fail("%s（diff_at=%d, len=%d/%d, actual='%s', expected='%s'）" % [msg, diff_at, actual.length(), expected.length(), a_snip, e_snip])


func _assert_redlines_zero(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功：%s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0 raw" % [label, rk])


func _build_test_world(home_port: String, ship_type_id: String, cash_text: String, extra_overrides: Dictionary = {}) -> Dictionary:
	var ov: Dictionary = {
		"seed_override": TEST_SEED,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": home_port,
			"fleet_id": FLEET_PRIMARY,
			"ship_id": SHIP_PRIMARY,
			"ship_type_id": ship_type_id,
			"starting_cash": cash_text,
			"create_home_warehouse": true,
		},
	}
	for k in extra_overrides:
		ov[k] = extra_overrides[k]
	var res: Dictionary = WorldBuilder.load_and_build_world("", ov)
	_assert_true(bool(res.get("ok", false)), "建立測試世界應成功：%s" % String(res.get("error", "")))
	return res.get("built", {})


func _make_fast_port_projects_config() -> Dictionary:
	var cfg_res: Dictionary = PortProjects.load_default_config()
	_assert_true(bool(cfg_res.get("ok", false)), "載入預設 m7_port_projects.json 應成功")
	var raw_cfg: Dictionary = {
		"schema_version": 1,
		"buy_order_priority_rank": 2,
		"buy_order_price_multiplier": "1.20",
		"buy_order_market_premium_multiplier": "1.08",
		"buy_order_escalation_grace_days": 10,
		"buy_order_escalation_step_days": 7,
		"buy_order_escalation_step_increment": "0.15",
		"buy_order_max_price_multiplier": "2.00",
		"projects": {
			"shipyard_to_medium": {
				"display_name_zh": "官辦船廠擴建（小→中）",
				"cash_fee": str(EXPECTED_MED_FEE),
				"build_days": FAST_BUILD_DAYS,
				"required_current_shipyard_tier": "small",
				"target_shipyard_tier": "medium",
				"require_deep_harbor": false,
				"required_materials": {"timber": "1", "bricks": "2", "tools": "2"},
			},
			"harbor_dredge": {
				"display_name_zh": "港口航道疏浚（淺→深）",
				"cash_fee": str(EXPECTED_DREDGE_FEE),
				"build_days": FAST_BUILD_DAYS + 1,
				"required_current_harbor_depth": "shallow",
				"target_harbor_depth": "deep",
				"required_materials": {"timber": "2", "bricks": "2", "tools": "2"},
			},
			"shipyard_to_large": {
				"display_name_zh": "官辦船廠擴建（中→大）",
				"cash_fee": str(EXPECTED_LARGE_FEE),
				"build_days": FAST_BUILD_DAYS,
				"required_current_shipyard_tier": "medium",
				"target_shipyard_tier": "large",
				"require_deep_harbor": true,
				"required_materials": {"timber": "1", "bricks": "2", "tools": "2", "hemp": "2"},
			},
		},
	}
	var parsed: Dictionary = PortProjects.parse_config(raw_cfg)
	_assert_true(bool(parsed.get("ok", false)), "解析測試加速港務設定應成功")
	return parsed["config"]


func _buy_into_warehouse(world: World, city_id: String, acct_ref: Array, wh: Warehouse, good_id: String, qty_raw: int) -> void:
	var sim = world.get_city(city_id)
	var mkt = sim.market()
	var led: Ledger = world.ledger()
	var idx: int = led.find_account(Ledger.AccountType.PLAYER, String(acct_ref[1]))
	var rcpt: Dictionary = mkt.buy_from_city(world.active_round_index(), idx, good_id, qty_raw, wh, null)
	_assert_true(not rcpt.is_empty(), "向 %s 市場買入 %s 入商棧應成功" % [city_id, good_id])
	if not rcpt.is_empty():
		var acc_r: Dictionary = world.accounting_engine().consume_events(rcpt.get("accounting_events", []))
		_assert_true(bool(acc_r.get("ok", false)), "市場直買入商棧記帳應成功")


func _docked_trader_fleet_at(world: World, port_id: String) -> Variant:
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id == port_id and String(fl.owner_account_ref[0]) == trader_type:
			return fl
	return null


func _sail_player_fleet_to(world: World, fleet_id: String, dest_port_id: String, max_ticks: int = 360) -> bool:
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return false
	if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port_id:
		return true
	var ticks_used: int = 0
	if fl.status == Fleet.STATUS_DOCKED:
		var min_dep: int = fl.earliest_departure_tick(int(world.config()["port_min_stay_ticks"]))
		while world.current_tick() < min_dep and ticks_used < max_ticks:
			var t_res: Dictionary = world.advance_tick()
			if not bool(t_res.get("ok", false)):
				return false
			ticks_used += 1
		var dep_res: Dictionary = world.player_depart_fleet(fleet_id, dest_port_id)
		if not bool(dep_res.get("ok", false)):
			return false
	while ticks_used < max_ticks:
		var tr: Dictionary = world.advance_tick()
		if not bool(tr.get("ok", false)):
			return false
		ticks_used += 1
		if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port_id:
			return true
	return false


func _sail_and_complete_at_port(world: World, fleet_id: String, dest_port_id: String, max_days: int = 12) -> bool:
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return false
	if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port_id:
		return true
	var ok_s: bool = _sail_player_fleet_to(world, fleet_id, dest_port_id, max_days * TICKS_PER_DAY)
	return ok_s


func _canonical_world_json(world: World, label: String) -> String:
	var enc: Dictionary = WorldSave.encode_value(world.export_save_state())
	_assert_true(bool(enc.get("ok", false)), "%s 編碼世界快照應成功" % label)
	var js: Dictionary = StrictJson.stringify(enc["value"])
	_assert_true(bool(js.get("ok", false)), "%s StrictJson 序列化應成功" % label)
	return String(js.get("text", ""))


func _test_1_all_7_buildable_ships_and_default_config() -> void:
	var cfg_res: Dictionary = PortProjects.load_default_config()
	_assert_true(bool(cfg_res.get("ok", false)), "預設港務工程設定檔載入應成功")
	var built: Dictionary = _build_test_world("hongkong", "fuchuan", "100000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var ship_types: Dictionary = built["ship_types"]
	_assert_eq_int(ship_types.size(), EXPECTED_TOTAL_SHIPS, "全海圖船型總數應為 8 款")

	var buildable_ids: Array = []
	for stid_v in ship_types:
		var st: Dictionary = ship_types[stid_v]
		if bool(st.get("buildable", false)):
			buildable_ids.append(String(stid_v))
		else:
			_assert_eq_str(String(stid_v), "lancaran", "僅蘭查蘭為不可造船型")
	buildable_ids.sort()
	_assert_eq_int(buildable_ids.size(), EXPECTED_BUILDABLE_COUNT, "可造船型必須精確為 7 款")
	_assert_eq_str(
		",".join(PackedStringArray(buildable_ids)),
		"fuchuan,galleon,geobukseon,guangchuan,niaochuan,sekibune,shachuan",
		"7 款可造船型清單須完整吻合"
	)

	# 驗證關船限日本、龜甲船限釜山、五大商船無產地限建、淺港禁深吃水
	var q_sek_nag: Dictionary = world.quote_shipbuilding_order("nagasaki", "sekibune")["quote"]
	var q_sek_sak: Dictionary = world.quote_shipbuilding_order("sakai", "sekibune")["quote"]
	var q_sek_hk: Dictionary = world.quote_shipbuilding_order("hongkong", "sekibune")["quote"]
	var q_sek_bus: Dictionary = world.quote_shipbuilding_order("busan", "sekibune")["quote"]
	_assert_true(bool(q_sek_nag["eligible"]), "長崎應可造關船")
	_assert_true(bool(q_sek_sak["eligible"]), "堺應可造關船")
	_assert_true(not bool(q_sek_hk["eligible"]) and String(q_sek_hk["rejection_reason"]) == Shipbuilding.REASON_WARSHIP_REGION, "香港不可造關船（產地限制）")
	_assert_true(not bool(q_sek_bus["eligible"]) and String(q_sek_bus["rejection_reason"]) == Shipbuilding.REASON_WARSHIP_REGION, "釜山不可造關船（產地限制）")

	var q_geo_bus: Dictionary = world.quote_shipbuilding_order("busan", "geobukseon")["quote"]
	var q_geo_hk: Dictionary = world.quote_shipbuilding_order("hongkong", "geobukseon")["quote"]
	var q_geo_nag: Dictionary = world.quote_shipbuilding_order("nagasaki", "geobukseon")["quote"]
	_assert_true(bool(q_geo_bus["eligible"]), "釜山應可造龜甲船")
	_assert_true(not bool(q_geo_hk["eligible"]) and String(q_geo_hk["rejection_reason"]) == Shipbuilding.REASON_WARSHIP_REGION, "香港不可造龜甲船（產地限制）")
	_assert_true(not bool(q_geo_nag["eligible"]) and String(q_geo_nag["rejection_reason"]) == Shipbuilding.REASON_WARSHIP_REGION, "長崎不可造龜甲船（產地限制）")

	for trade_sid in ["niaochuan", "shachuan", "fuchuan", "guangchuan", "galleon"]:
		var q_hk: Dictionary = world.quote_shipbuilding_order("hongkong", trade_sid)["quote"]
		var q_bus: Dictionary = world.quote_shipbuilding_order("busan", trade_sid)["quote"]
		_assert_true(bool(q_hk["eligible"]), "香港應可造商船／武裝商船 %s" % trade_sid)
		_assert_true(bool(q_bus["eligible"]), "釜山應可造商船／武裝商船 %s" % trade_sid)

	var nb_snap: Dictionary = world.inspect_shipyard("ningbo")["snapshot"]
	var nb_ids: Array = Array(nb_snap["buildable_ship_type_ids"])
	nb_ids.sort()
	_assert_eq_str(",".join(PackedStringArray(nb_ids)), "niaochuan,shachuan", "寧波疏浚前僅可造鳥船與沙船")
	for deep_sid in ["fuchuan", "guangchuan", "galleon", "geobukseon"]:
		var q_nb: Dictionary = world.quote_shipbuilding_order("ningbo", deep_sid)["quote"]
		_assert_true(
			not bool(q_nb["eligible"]) and String(q_nb["rejection_reason"]) == Shipbuilding.REASON_SHALLOW_FORBIDS_DEEP,
			"淺港寧波應以 shallow_harbor_forbids_deep_ship 禁止建造 %s" % deep_sid
		)
	print("[G7A-Batch1] Suite 1 passed")


func _test_2_ningbo_lifecycle_dual_track_and_warehouse_supply() -> void:
	var fast_cfg: Dictionary = _make_fast_port_projects_config()
	var built: Dictionary = _build_test_world("ningbo", "fuchuan", "800000", {"port_projects_config": fast_cfg})
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var led: Ledger = world.ledger()
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var mars_idx: int = Ledger.MARS_POOL_INDEX
	var qs: int = int(world.config()["qty_scale"])
	var ms: int = int(world.config()["money_scale"])
	var hl: HarborLighterage = world.harbor_lighterage_manager()
	var fuchuan_cap: PackedInt64Array = (built["ship_types"]["fuchuan"] as Dictionary)["cargo_capacity"]

	# 1) 疏浚前福船靠寧波須受淺港駁船費與 +8 ticks 懲罰
	var pen_before: Dictionary = hl.estimate_arrival_penalty(true, fuchuan_cap, "ningbo")
	_assert_eq_int(int(pen_before.get("extra_ticks", 0)), EXPECTED_LIGHTERAGE_EXTRA_TICKS, "疏浚前福船靠寧波須有 +8 ticks 駁船延誤")
	_assert_true(int(pen_before.get("fee_raw", 0)) > 0, "疏浚前福船靠寧波須收駁船費")

	# 2) 未達前置條件不可啟動 shipyard_to_large
	var q_large_before: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_SHIPYARD_TO_LARGE)["quote"]
	_assert_eq_str(String(q_large_before["status"]), PortProjects.STATUS_LOCKED_PREREQ, "寧波未滿足前置條件時中→大應為 LOCKED_PREREQ")
	var cash_before_lock: int = led.balance_of(p_idx)
	var bad_start: Dictionary = world.start_port_project(p_acct, "ningbo", PortProjects.TYPE_SHIPYARD_TO_LARGE)
	_assert_true(not bool(bad_start.get("ok", true)), "寧波未達前置時立項中→大必須失敗")
	_assert_eq_int(led.balance_of(p_idx), cash_before_lock, "立項失敗不可扣款")

	# 3) 同時啟動寧波 harbor_dredge 與 shipyard_to_medium
	var cash_start: int = led.balance_of(p_idx)
	var mars_start: int = led.balance_of(mars_idx)
	var s_dredge: Dictionary = world.start_port_project(p_acct, "ningbo", PortProjects.TYPE_HARBOR_DREDGE)
	_assert_true(bool(s_dredge.get("ok", false)), "啟動寧波疏浚工程應成功：%s" % String(s_dredge.get("message", "")))
	var s_med: Dictionary = world.start_port_project(p_acct, "ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)
	_assert_true(bool(s_med.get("ok", false)), "啟動寧波船廠小→中工程應成功：%s" % String(s_med.get("message", "")))
	var hd_pid: String = String((s_dredge["project"] as Dictionary)["project_id"])
	var med_pid: String = String((s_med["project"] as Dictionary)["project_id"])
	var expected_fees_raw: int = (EXPECTED_DREDGE_FEE + EXPECTED_MED_FEE) * ms
	_assert_eq_int(cash_start - led.balance_of(p_idx), expected_fees_raw, "雙工程立項規費應一次實扣至 PLAYER")
	_assert_eq_int(led.balance_of(mars_idx) - mars_start, expected_fees_raw, "雙工程立項規費應全額入 MARS_POOL")
	_assert_redlines_zero(world, "寧波雙工程立項後")

	# 4) 軌道 A：外部 AI 商船向寧波工地 PortBuyOrder 交貨 timber 1 件
	var ai_fl: Variant = _docked_trader_fleet_at(world, "ningbo")
	_assert_true(ai_fl != null, "寧波開局應有停泊散商船隊供急單交貨驗證")
	var nb_sim = world.get_city("ningbo")
	var ai_buy: Dictionary = Fleet.fleet_buy_from_market(
		ai_fl, nb_sim.market(), world.active_round_index(), world.current_tick(), "timber", 1 * qs,
		world.config()["per_good_cargo_spaces"], world.config()["default_good_cargo_space"]
	)
	_assert_true(not ai_buy.is_empty(), "AI 商船購料應成功")
	world.accounting_engine().consume_events(ai_buy.get("accounting_events", []))
	var q_hd: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_HARBOR_DREDGE)["quote"]
	var timber_bo_id: String = ""
	for mr_v in q_hd["materials"]:
		if String((mr_v as Dictionary)["good_id"]) == "timber":
			timber_bo_id = String((mr_v as Dictionary)["buy_order_id"])
	_assert_true(not timber_bo_id.is_empty(), "疏浚工程應掛出 timber 急單")
	var deliv_res: Dictionary = world.deliver_fleet_to_port_buy_order((ai_fl as Fleet.FleetInstance).fleet_id, timber_bo_id, 1 * qs)
	_assert_true(bool(deliv_res.get("ok", false)), "軌道 A AI 急單交貨至港務工程應成功")
	_assert_redlines_zero(world, "軌道 A AI 急單交貨後")

	# 5) 軌道 B（船艙免稅直供）：於開局備妥全三期建材（3 timber, 6 bricks, 6 tools, 2 hemp），先完料疏浚＋小→中
	var buy_plan: Dictionary = {"timber": 3 * qs, "bricks": 6 * qs, "tools": 6 * qs, "hemp": 2 * qs}
	for gid in ["timber", "bricks", "tools", "hemp"]:
		var b_res: Dictionary = world.player_buy_for_fleet(FLEET_PRIMARY, gid, int(buy_plan[gid]))
		_assert_true(bool(b_res.get("ok", false)), "玩家船隊購料 %s 應成功" % gid)
	var cash_before_pull: int = led.balance_of(p_idx)
	var sup_t: Dictionary = world.supply_port_project_from_fleet(FLEET_PRIMARY, hd_pid, "timber", 5 * qs)
	_assert_true(bool(sup_t.get("ok", false)), "船艙直供疏浚餘下 timber 應夾制為 1 件並成功")
	_assert_eq_int(int(sup_t.get("supplied_qty_raw", 0)), 1 * qs, "疏浚餘下 timber 應自動夾制為 1 件")
	_assert_eq_int(led.balance_of(p_idx), cash_before_pull, "船艙免稅投料應為 0 現金與 0 稅流出")
	for gid in ["bricks", "tools"]:
		_assert_true(bool(world.supply_port_project_from_fleet(FLEET_PRIMARY, hd_pid, gid, 2 * qs).get("ok", false)), "疏浚直供 %s 應成功" % gid)
	_assert_true(bool(world.supply_port_project_from_fleet(FLEET_PRIMARY, med_pid, "timber", 1 * qs).get("ok", false)), "小→中直供 timber 應成功")
	for gid in ["bricks", "tools"]:
		_assert_true(bool(world.supply_port_project_from_fleet(FLEET_PRIMARY, med_pid, gid, 2 * qs).get("ok", false)), "小→中直供 %s 應成功" % gid)
	_assert_redlines_zero(world, "船艙免稅投料料齊後")

	var q_hd2: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_HARBOR_DREDGE)["quote"]
	var q_med2: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]
	_assert_eq_str(String(q_hd2["status"]), PortProjects.STATUS_BUILDING, "疏浚料齊後應轉為 BUILDING")
	_assert_eq_str(String(q_med2["status"]), PortProjects.STATUS_BUILDING, "小→中料齊後應轉為 BUILDING")

	# 6) 軌道 B（商棧免稅直供）：於香港啟動 shipyard_to_large 並從香港玩家商棧免稅投料 bricks
	var wh_hk: Warehouse = world.create_player_warehouse("hongkong", PLAYER_ID)
	_assert_true(wh_hk != null, "應成功建立香港玩家商棧")
	var s_hk: Dictionary = world.start_port_project(p_acct, "hongkong", PortProjects.TYPE_SHIPYARD_TO_LARGE)
	_assert_true(bool(s_hk.get("ok", false)), "香港啟動中→大船廠擴建應成功")
	var hk_pid: String = String((s_hk["project"] as Dictionary)["project_id"])
	_buy_into_warehouse(world, "hongkong", p_acct, wh_hk, "bricks", 2 * qs)
	var cash_before_wh: int = led.balance_of(p_idx)
	var wh_sup: Dictionary = world.supply_port_project_from_warehouse(p_acct, hk_pid, "bricks", 2 * qs)
	_assert_true(bool(wh_sup.get("ok", false)), "香港玩家商棧免稅投料 bricks 應成功")
	_assert_eq_int(led.balance_of(p_idx), cash_before_wh, "商棧免稅投料應為 0 現金與 0 稅流出")
	_assert_redlines_zero(world, "香港商棧免稅投料後")

	# 7) 推進天數等待寧波小→中（2 天）＋疏浚（3 天）竣工，檢查深水轉換與駁船消失／深船解鎖
	for _i in range(FAST_BUILD_DAYS + 2):
		var d_res: Dictionary = world.advance_day()
		_assert_true(bool(d_res.get("ok", false)), "推進日結至疏浚竣工應成功")
	_assert_eq_str(hl.harbor_depth_of("ningbo"), HarborLighterage.DEPTH_DEEP, "疏浚竣工後 HarborLighterage 寧波須升級為 deep")
	_assert_eq_str(String(world.world_ctx()["harbor_depths"]["ningbo"]), HarborLighterage.DEPTH_DEEP, "疏浚竣工後 world_ctx['harbor_depths'] 寧波須同步升級為 deep")
	var pen_after: Dictionary = hl.estimate_arrival_penalty(true, fuchuan_cap, "ningbo")
	_assert_eq_int(int(pen_after.get("extra_ticks", -1)), 0, "疏浚竣工後福船靠寧波駁船延誤須降為 0")
	_assert_eq_int(int(pen_after.get("fee_raw", -1)), 0, "疏浚竣工後福船靠寧波駁船費須降為 0")

	var nb_after_snap: Dictionary = world.inspect_shipyard("ningbo")["snapshot"]
	_assert_eq_str(String(nb_after_snap["tier"]), Shipbuilding.TIER_MEDIUM, "寧波船廠應升級為 medium")
	var nb_after_ids: Array = Array(nb_after_snap["buildable_ship_type_ids"])
	for unlocked_sid in ["fuchuan", "guangchuan", "galleon"]:
		_assert_true(nb_after_ids.has(unlocked_sid), "寧波升深＋升中後應解鎖建造 %s" % unlocked_sid)

	# 8) 現在應可啟動寧波 shipyard_to_large 並直供船上預備料完工升至 large
	var s_nb_large: Dictionary = world.start_port_project(p_acct, "ningbo", PortProjects.TYPE_SHIPYARD_TO_LARGE)
	_assert_true(bool(s_nb_large.get("ok", false)), "寧波升深＋升中後應可啟動中→大擴建")
	var nb_lg_pid: String = String((s_nb_large["project"] as Dictionary)["project_id"])
	_assert_true(bool(world.supply_port_project_from_fleet(FLEET_PRIMARY, nb_lg_pid, "timber", 1 * qs).get("ok", false)), "直供寧波大船廠 timber 應成功")
	for gid in ["bricks", "tools", "hemp"]:
		_assert_true(bool(world.supply_port_project_from_fleet(FLEET_PRIMARY, nb_lg_pid, gid, 2 * qs).get("ok", false)), "直供寧波大船廠 %s 應成功" % gid)
	for _i in range(FAST_BUILD_DAYS + 1):
		_assert_true(bool(world.advance_day().get("ok", false)), "推進日結至寧波大船廠竣工應成功")
	_assert_eq_str(String(world.inspect_shipyard("ningbo")["snapshot"]["tier"]), Shipbuilding.TIER_LARGE, "寧波船廠應升級為 large")
	_assert_redlines_zero(world, "寧波升至大型船廠全閉環後")
	print("[G7A-Batch1] Suite 2 passed")


func _cargo_biz_total_raw(ch: Fleet.CargoHold) -> int:
	var total: int = 0
	for gid_s in ch.list_active_goods():
		total += ch.total_cost_of(String(gid_s))
	return total


func _test_3_direct_ship_transfer() -> void:
	# 使用廣州開局與 Day 0 充足貨量直接組建「2 艦來源船隊（福船＋鳥船）」與「1 艦目標船隊（鳥船）」並驗證冷卻繼承
	var built: Dictionary = _build_test_world("guangzhou", "fuchuan", "400000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var led: Ledger = world.ledger()
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var qs: int = int(world.config()["qty_scale"])
	var ship_types: Dictionary = built["ship_types"]
	var hull_scale: int = int(world.world_ctx()["hull_scale"])

	# 在不改變現金／庫存前提下於廣州加入第 2 艘與第 3 艘空鳥船（確保五大紅線仍為 0 raw）
	var niao_spec: Dictionary = ship_types["niaochuan"]
	var sh2_res: Dictionary = Fleet.make_ship("player_ship_2", niao_spec, null, hull_scale)
	var sh3_res: Dictionary = Fleet.make_ship("player_ship_3", niao_spec, null, hull_scale)
	_assert_true(bool(sh2_res.get("ok", false)) and bool(sh3_res.get("ok", false)), "建立測試鳥船應成功")
	_assert_true(bool(world.fleet_registry().add_ship_to_fleet(FLEET_PRIMARY, sh2_res["ship"]).get("ok", false)), "加掛第 2 艘鳥船至 pf1 應成功")
	var cf2_res: Dictionary = world.fleet_registry().create_fleet(
		"player_fleet_2", p_idx, p_acct, "guangzhou", [sh3_res["ship"]], world.sea_chart(), 0, "guangzhou"
	)
	_assert_true(bool(cf2_res.get("ok", false)), "建立第 2 支停泊船隊 pf2 應成功")

	# 推進 2 ticks 並設定不同 dock_timing 以驗證冷卻繼承 max(target, source)
	_assert_true(bool(world.advance_tick().get("ok", false)), "推進第 1 tick 應成功")
	_assert_true(bool(world.advance_tick().get("ok", false)), "推進第 2 tick 應成功")

	var pf1: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_PRIMARY)
	var pf2: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_2")
	pf1.set_dock_timing_state(2, 0, 5)
	pf2.set_dock_timing_state(1, 0, 2)
	var expected_merged_floor: int = pf1.earliest_departure_tick(int(world.config()["port_min_stay_ticks"]))

	_assert_eq_int(pf1.ships.size(), 2, "player_fleet_1 應有 2 艘船")
	_assert_eq_int(pf2.ships.size(), 1, "player_fleet_2 應有 1 艘船")

	var fuchuan_sid: String = ""
	var niao_sid: String = ""
	for sh in pf1.ships:
		if String(sh["ship_type_id"]) == "fuchuan":
			fuchuan_sid = String(sh["ship_id"])
		else:
			niao_sid = String(sh["ship_id"])
	_assert_true(not fuchuan_sid.is_empty() and not niao_sid.is_empty(), "應正確辨識福船與鳥船艦號")

	# 先裝填 pf2 至 75~95 艙（確保 pf2 必達 75+），再裝填 pf1 至 135~250 艙（超過單艘鳥船 100 上限）
	var gz_sim = world.get_city("guangzhou")
	var per_sp: Variant = world.config()["per_good_cargo_spaces"]
	var def_sp: Variant = world.config()["default_good_cargo_space"]

	var pf2_target_bf: Array = BigFrac.from_int(75)
	var pf2_cap_guard_bf: Array = BigFrac.from_int(95)
	for g_cand in gz_sim.tracked_goods():
		var cur_u2: Array = pf2.cargo_hold.used_cargo_space_big(per_sp, def_sp)
		if BigFrac.cmp(cur_u2, pf2_target_bf) >= 0:
			break
		var stk_raw2: int = gz_sim.market().max_buyable_quantity(g_cand)
		if stk_raw2 <= 0:
			continue
		var unit_sp2: Array = BigFrac.from_int_frac(Fleet.CargoHold.resolve_good_cargo_space(g_cand, per_sp, def_sp))
		var room_bf2: Array = BigFrac.sub(pf2_cap_guard_bf, cur_u2)
		if BigFrac.sign_of(room_bf2) <= 0:
			break
		var max_fit2: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(room_bf2, unit_sp2), BigFrac.from_int(qs)))
		var buy_q2: int = mini(stk_raw2, mini(40 * qs, max_fit2))
		if buy_q2 >= 1 * qs:
			world.player_buy_for_fleet("player_fleet_2", g_cand, buy_q2)

	var pf1_target_bf: Array = BigFrac.from_int(135)
	var pf1_cap_guard_bf: Array = BigFrac.from_int(250)
	for g_cand in gz_sim.tracked_goods():
		var cur_used: Array = pf1.cargo_hold.used_cargo_space_big(per_sp, def_sp)
		if BigFrac.cmp(cur_used, pf1_target_bf) >= 0:
			break
		var stk_raw: int = gz_sim.market().max_buyable_quantity(g_cand)
		if stk_raw <= 0:
			continue
		var unit_sp: Array = BigFrac.from_int_frac(Fleet.CargoHold.resolve_good_cargo_space(g_cand, per_sp, def_sp))
		var room_bf: Array = BigFrac.sub(pf1_cap_guard_bf, cur_used)
		if BigFrac.sign_of(room_bf) <= 0:
			break
		var max_fit: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(room_bf, unit_sp), BigFrac.from_int(qs)))
		var buy_q: int = mini(stk_raw, mini(60 * qs, max_fit))
		if buy_q >= 1 * qs:
			world.player_buy_for_fleet(FLEET_PRIMARY, g_cand, buy_q)

	var pf1_goods: PackedStringArray = pf1.cargo_hold.list_active_goods()
	_assert_true(pf1_goods.size() > 0, "pf1 應成功買入貨物供移艦測試")
	if pf1_goods.is_empty():
		return
	var pf1_used_now: Array = pf1.cargo_hold.used_cargo_space_big(per_sp, def_sp)
	var pf2_used_now: Array = pf2.cargo_hold.used_cargo_space_big(per_sp, def_sp)
	_assert_true(BigFrac.cmp(pf1_used_now, BigFrac.from_int(130)) >= 0, "pf1 裝貨應達至少 130 艙容（超鳥船 100 上限）")
	_assert_true(BigFrac.cmp(pf2_used_now, BigFrac.from_int(75)) >= 0, "pf2 裝貨應達至少 75 艙容")

	# 案例 A：移走鳥船 (100) 且在 cargo_transfers 強行指定轉入 pf1 全貨 (>=130)，pf2 新上限=200 < 75+130 必遭原子攔截
	var overflow_map: Dictionary = {}
	for gs_k in pf1_goods:
		overflow_map[gs_k] = pf1.cargo_hold.quantity_of(gs_k)
	var pre_a_ships: int = pf1.ships.size()
	var first_g: String = String(pf1_goods[0])
	var pre_a_cargo: int = pf1.cargo_hold.quantity_of(first_g)
	var bad_xfer: Dictionary = world.player_transfer_ship_between_fleets(
		FLEET_PRIMARY, "player_fleet_2", niao_sid, overflow_map
	)
	_assert_true(not bool(bad_xfer.get("ok", true)), "指定轉貨超出目標船隊新上限時必須失敗（案例 A）")
	_assert_eq_int(pf1.ships.size(), pre_a_ships, "案例 A 失敗後來源船數不可變動")
	_assert_eq_int(pf1.cargo_hold.quantity_of(first_g), pre_a_cargo, "案例 A 失敗後來源貨量不可變動")

	# 案例 B：不手動傳 cargo_transfers，把較大艦 fuchuan 從 pf1 移至 pf2，驗證自動轉移溢出貨物＋雙軌成本＋冷卻繼承
	var before_total_ex_tax: int = pf1.cargo_hold.total_ex_tax_inventory_value_raw() + pf2.cargo_hold.total_ex_tax_inventory_value_raw()
	var before_total_biz: int = _cargo_biz_total_raw(pf1.cargo_hold) + _cargo_biz_total_raw(pf2.cargo_hold)
	var xfer_b: Dictionary = world.player_transfer_ship_between_fleets(FLEET_PRIMARY, "player_fleet_2", fuchuan_sid, {})
	_assert_true(bool(xfer_b.get("ok", false)), "案例 B 移出福船並自動配平溢出貨物應成功：%s" % String(xfer_b.get("message", "")))
	_assert_true(not bool(xfer_b.get("source_retired", true)), "案例 B 來源尚餘鳥船不可退役")
	_assert_eq_int(pf1.ships.size(), 1, "案例 B 後 pf1 應剩 1 艘船")
	_assert_eq_int(pf2.ships.size(), 2, "案例 B 後 pf2 應有 2 艘船")
	_assert_true(
		pf2.earliest_departure_tick(int(world.config()["port_min_stay_ticks"])) >= expected_merged_floor,
		"案例 B 後目標船隊須繼承較晚之離港冷卻時刻"
	)
	var after_total_ex_tax: int = pf1.cargo_hold.total_ex_tax_inventory_value_raw() + pf2.cargo_hold.total_ex_tax_inventory_value_raw()
	var after_total_biz: int = _cargo_biz_total_raw(pf1.cargo_hold) + _cargo_biz_total_raw(pf2.cargo_hold)
	_assert_eq_int(after_total_ex_tax, before_total_ex_tax, "案例 B 自動溢出轉貨後不含稅會計成本總和須精確守恆")
	_assert_eq_int(after_total_biz, before_total_biz, "案例 B 自動溢出轉貨後含稅業務成本總和須精確守恆")
	_assert_redlines_zero(world, "案例 B 直接調艦＋自動溢出轉貨後")

	# 案例 C：掛上自動航線後移走來源最後一艘鳥船 -> 自動併隊退役＋清理自動航線
	var stop_gz: Dictionary = AutoRoute.make_stop("guangzhou", [])
	var stop_hk: Dictionary = AutoRoute.make_stop("hongkong", [])
	var ar_ctrl: Variant = AutoRoute.create_route([stop_gz, stop_hk], world.sea_chart(), 0, true, false)
	_assert_true(ar_ctrl != null, "建立測試自動航線應成功")
	world.set_player_auto_route(FLEET_PRIMARY, ar_ctrl as AutoRoute.RouteController)
	_assert_true(world.get_player_auto_route(FLEET_PRIMARY) != null, "退役前應有自動航線")
	var xfer_c: Dictionary = world.player_transfer_ship_between_fleets(FLEET_PRIMARY, "player_fleet_2", niao_sid, {})
	_assert_true(bool(xfer_c.get("ok", false)), "案例 C 最後一艘調撥應成功：%s" % String(xfer_c.get("message", "")))
	_assert_true(bool(xfer_c.get("source_retired", false)), "案例 C 應回傳 source_retired = true")
	_assert_true(world.fleet_registry().get_fleet(FLEET_PRIMARY) == null, "案例 C 後來源船隊須已自註冊表移除")
	_assert_true(world.get_player_auto_route(FLEET_PRIMARY) == null, "案例 C 後來源自動航線須一併清除")
	_assert_eq_int(pf2.ships.size(), 3, "案例 C 後目標船隊應合計 3 艘船")
	_assert_redlines_zero(world, "案例 C 最後一艘移撥退役後")
	print("[G7A-Batch1] Suite 3 passed")


func _test_4_midday_save_reload_parity_and_v1_compat() -> void:
	# 嚴格使用預設真實 m7_port_projects.json（不覆寫 port_projects_config，因為 WorldSave 讀檔走真實預設設定）
	var built: Dictionary = _build_test_world("yuegang", "fuchuan", "1000000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var qs: int = int(world.config()["qty_scale"])

	# Port C (sakai): COMPLETED（預先竣工升級為深水＋中型）
	_assert_true(bool(world.upgrade_harbor_to_deep("sakai").get("ok", false)), "堺升為深水港應成功")
	_assert_true(bool(world.upgrade_shipyard_tier("sakai", Shipbuilding.TIER_MEDIUM).get("ok", false)), "堺升為中型船廠應成功")

	# Port B (yuegang): 立項船廠小→中（需 timber 120, bricks 80, tools 30），分從月港/福州/安平購料投至 STATUS_BUILDING
	var s_yg: Dictionary = world.start_port_project(p_acct, "yuegang", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)
	_assert_true(bool(s_yg.get("ok", false)), "月港啟動船廠小→中應成功")
	var yg_pid: String = String((s_yg["project"] as Dictionary)["project_id"])
	_assert_true(bool(world.player_buy_for_fleet(FLEET_PRIMARY, "tools", 30 * qs).get("ok", false)), "月港購 tools 應成功")
	_assert_true(bool(world.player_buy_for_fleet(FLEET_PRIMARY, "bricks", 45 * qs).get("ok", false)), "月港購 bricks 應成功")
	_assert_true(bool(world.player_buy_for_fleet(FLEET_PRIMARY, "timber", 85 * qs).get("ok", false)), "月港購 timber 應成功")
	world.supply_port_project_from_fleet(FLEET_PRIMARY, yg_pid, "tools", 30 * qs)
	world.supply_port_project_from_fleet(FLEET_PRIMARY, yg_pid, "bricks", 45 * qs)
	world.supply_port_project_from_fleet(FLEET_PRIMARY, yg_pid, "timber", 85 * qs)

	# 赴福州與安平補齊餘下 timber 35（另預留 5 timber 供寧波盤中投料）＋ bricks 35
	_assert_true(_sail_and_complete_at_port(world, FLEET_PRIMARY, "fuzhou", 10), "赴福州補料應順利靠港")
	var fz_sim = world.get_city("fuzhou")
	var fz_t: int = mini(45 * qs, fz_sim.market().max_buyable_quantity("timber"))
	if fz_t > 0:
		world.player_buy_for_fleet(FLEET_PRIMARY, "timber", fz_t)
	var fz_b: int = mini(14 * qs, fz_sim.market().max_buyable_quantity("bricks"))
	if fz_b > 0:
		world.player_buy_for_fleet(FLEET_PRIMARY, "bricks", fz_b)
	_assert_true(_sail_and_complete_at_port(world, FLEET_PRIMARY, "anping", 10), "赴安平補磚應順利靠港")
	var ap_sim = world.get_city("anping")
	var ap_b: int = mini(14 * qs, ap_sim.market().max_buyable_quantity("bricks"))
	if ap_b > 0:
		world.player_buy_for_fleet(FLEET_PRIMARY, "bricks", ap_b)
	_assert_true(_sail_and_complete_at_port(world, FLEET_PRIMARY, "yuegang", 10), "返回月港補料應順利靠港")

	var yg_proj_now: Dictionary = world.port_project_manager().get_project(yg_pid)
	var tim_rem: int = int(yg_proj_now["required_raw"]["timber"]) - int(yg_proj_now["received_raw"]["timber"])
	if tim_rem > 0:
		world.supply_port_project_from_fleet(FLEET_PRIMARY, yg_pid, "timber", tim_rem)
	var yg_sim = world.get_city("yuegang")
	yg_proj_now = world.port_project_manager().get_project(yg_pid)
	var bricks_rem: int = int(yg_proj_now["required_raw"]["bricks"]) - int(yg_proj_now["received_raw"]["bricks"])
	if bricks_rem > 0:
		var fl_yg: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_PRIMARY)
		var onboard_b: int = fl_yg.cargo_hold.quantity_of("bricks")
		if bricks_rem > onboard_b:
			var extra_b: int = mini(bricks_rem - onboard_b, yg_sim.market().max_buyable_quantity("bricks"))
			if extra_b > 0:
				world.player_buy_for_fleet(FLEET_PRIMARY, "bricks", extra_b)
		world.supply_port_project_from_fleet(FLEET_PRIMARY, yg_pid, "bricks", bricks_rem)

	yg_proj_now = world.port_project_manager().get_project(yg_pid)
	# 若尚差極少量 bricks，於月港再待數天等磚坊產出並補滿進入 BUILDING
	for _w in range(6):
		if String(yg_proj_now["status"]) == PortProjects.STATUS_BUILDING:
			break
		world.advance_day()
		yg_proj_now = world.port_project_manager().get_project(yg_pid)
		var rem_b: int = int(yg_proj_now["required_raw"]["bricks"]) - int(yg_proj_now["received_raw"]["bricks"])
		if rem_b > 0:
			var buy_b: int = mini(rem_b, yg_sim.market().max_buyable_quantity("bricks"))
			if buy_b > 0 and world.player_buy_for_fleet(FLEET_PRIMARY, "bricks", buy_b).get("ok", false):
				world.supply_port_project_from_fleet(FLEET_PRIMARY, yg_pid, "bricks", buy_b)
		yg_proj_now = world.port_project_manager().get_project(yg_pid)
	_assert_eq_str(String(yg_proj_now["status"]), PortProjects.STATUS_BUILDING, "月港小→中工程應已籌齊進入 BUILDING 施工倒數")

	# Port A (ningbo): 啟動疏浚並保持於 GATHERING_MATERIALS（於盤中第 11 tick 自船上餘料投料）
	var s_nb: Dictionary = world.start_port_project(p_acct, "ningbo", PortProjects.TYPE_HARBOR_DREDGE)
	_assert_true(bool(s_nb.get("ok", false)), "寧波啟動疏浚應成功")
	var nb_pid: String = String((s_nb["project"] as Dictionary)["project_id"])
	_assert_true(_sail_and_complete_at_port(world, FLEET_PRIMARY, "ningbo", 12), "帆船赴寧波進行盤中投料應靠港")

	# 推進至次日第 11 tick（盤中非日結時刻），現場向寧波工地投料 1 件 timber 製造盤中 _pending_construction_consumed_raw
	var ticks_to_11: int = (TICKS_PER_DAY - (world.current_tick() % TICKS_PER_DAY)) + MIDDAY_TARGET_TICK_IN_DAY
	if (world.current_tick() % TICKS_PER_DAY) < MIDDAY_TARGET_TICK_IN_DAY:
		ticks_to_11 = MIDDAY_TARGET_TICK_IN_DAY - (world.current_tick() % TICKS_PER_DAY)
	for _t in range(ticks_to_11):
		_assert_true(bool(world.advance_tick().get("ok", false)), "推進至盤中第 11 tick 應成功")
	_assert_eq_int(world.current_tick() % TICKS_PER_DAY, MIDDAY_TARGET_TICK_IN_DAY, "存檔前應精確停於第 11 tick")

	var pf_nb: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_PRIMARY)
	if pf_nb.cargo_hold.quantity_of("timber") < 1 * qs:
		_assert_true(bool(world.player_buy_for_fleet(FLEET_PRIMARY, "timber", 1 * qs).get("ok", false)), "寧波盤中補購 1 件 timber 應成功")
	_assert_true(bool(world.supply_port_project_from_fleet(FLEET_PRIMARY, nb_pid, "timber", 1 * qs).get("ok", false)), "寧波盤中第 11 tick 投料應成功")
	_assert_redlines_zero(world, "盤中第 11 tick 存檔前")

	# 確認三港分別處於 GATHERING_MATERIALS / BUILDING / COMPLETED
	_assert_eq_str(String(world.quote_port_project("ningbo", PortProjects.TYPE_HARBOR_DREDGE)["quote"]["status"]), PortProjects.STATUS_GATHERING_MATERIALS, "存檔前寧波應處於 GATHERING_MATERIALS")
	_assert_eq_str(String(world.quote_port_project("yuegang", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]["status"]), PortProjects.STATUS_BUILDING, "存檔前月港應處於 BUILDING")
	_assert_eq_str(String(world.quote_port_project("sakai", PortProjects.TYPE_HARBOR_DREDGE)["quote"]["status"]), PortProjects.STATUS_COMPLETED, "存檔前堺應處於 COMPLETED")

	var exp_res: Dictionary = WorldSave.export_world_save(
		built,
		{
			"save_label": "G7A_Midday_Parity",
			"save_kind": "manual",
			"saved_unix_sec": TEST_SAVE_UNIX,
			"seed": TEST_SEED,
			"initial_ship_type_id": "fuchuan",
		},
		{}
	)
	_assert_true(bool(exp_res.get("ok", false)), "匯出盤中第 11 tick 世界快照應成功：%s" % String(exp_res.get("error", "")))
	var save_json: String = String(exp_res["json_text"])
	var load_res: Dictionary = WorldSave.load_world_from_json(save_json)
	_assert_true(bool(load_res.get("ok", false)), "自 JSON 還原盤中世界應成功：%s" % String(load_res.get("error", "")))
	var restored_world: World = (load_res["built"] as Dictionary)["world"]

	# 立即核對還原狀態
	_assert_eq_str(String(restored_world.world_ctx()["harbor_depths"]["sakai"]), HarborLighterage.DEPTH_DEEP, "還原後 world_ctx 堺應保持 deep")
	_assert_eq_str(String(restored_world.inspect_shipyard("sakai")["snapshot"]["tier"]), Shipbuilding.TIER_MEDIUM, "還原後堺船廠應保持 medium")
	_assert_eq_str(String(restored_world.quote_port_project("ningbo", PortProjects.TYPE_HARBOR_DREDGE)["quote"]["status"]), PortProjects.STATUS_GATHERING_MATERIALS, "還原後寧波應保持 GATHERING_MATERIALS")
	_assert_eq_str(String(restored_world.quote_port_project("yuegang", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]["status"]), PortProjects.STATUS_BUILDING, "還原後月港應保持 BUILDING")
	_assert_eq_str(_canonical_world_json(restored_world, "剛還原"), _canonical_world_json(world, "存檔原檔"), "剛還原狀態須逐位元等價")

	# 原版與還原版同步推進 15 整天（360 ticks）並比較逐位元一致性＋五大紅線
	var total_ticks: int = PARITY_RUN_DAYS * TICKS_PER_DAY
	for _t in range(total_ticks):
		_assert_true(bool(world.advance_tick().get("ok", false)), "原世界續跑第 15 天步進應成功")
		_assert_true(bool(restored_world.advance_tick().get("ok", false)), "還原世界續跑第 15 天步進應成功")
	_assert_redlines_zero(world, "原世界續跑 15 天後")
	_assert_redlines_zero(restored_world, "還原世界續跑 15 天後")
	_assert_eq_str(
		_canonical_world_json(restored_world, "還原續跑15天"),
		_canonical_world_json(world, "原版續跑15天"),
		"盤中第 11 tick 存讀檔續跑 15 天（360 ticks）全狀態須 0 raw 逐位元一致"
	)

	# G6B v1 舊存檔向後相容驗證（移除 3 個新增可選鍵後載入並續跑 3 天）
	var v1_built: Dictionary = _build_test_world("hongkong", "fuchuan", "50000")
	var v1_world: World = v1_built["world"]
	v1_world.advance_day()
	var v1_exp: Dictionary = WorldSave.export_world_save(v1_built, {"save_label": "v1_compat", "seed": TEST_SEED, "initial_ship_type_id": "fuchuan"}, {})
	_assert_true(bool(v1_exp.get("ok", false)), "匯出 v1 基準存檔應成功")
	var v1_dict: Dictionary = (v1_exp["save_dict"] as Dictionary).duplicate(true)
	var ws_d: Dictionary = v1_dict["world_state"]
	ws_d.erase("port_projects")
	(ws_d["harbor_lighterage"] as Dictionary).erase("harbor_depths_by_port")
	(ws_d["shipbuilding"] as Dictionary).erase("facility_tiers_by_port")
	var v1_json: String = String(StrictJson.stringify(v1_dict)["text"])
	var v1_load: Dictionary = WorldSave.load_world_from_json(v1_json)
	_assert_true(bool(v1_load.get("ok", false)), "剝除 M7-1 三鍵之 G6B v1 舊存檔應能相容載入：%s" % String(v1_load.get("error", "")))
	var v1_restored: World = (v1_load["built"] as Dictionary)["world"]
	_assert_eq_str(v1_restored.harbor_lighterage_manager().harbor_depth_of("ningbo"), HarborLighterage.DEPTH_SHALLOW, "v1 舊存檔載入後寧波水深應回落靜態預設 shallow")
	_assert_eq_str(String(v1_restored.inspect_shipyard("ningbo")["snapshot"]["tier"]), Shipbuilding.TIER_SMALL, "v1 舊存檔載入後寧波船廠應回落靜態預設 small")
	for _d in range(V1_ADVANCE_DAYS):
		_assert_true(bool(v1_restored.advance_day().get("ok", false)), "v1 舊存檔載入後續跑應成功")
	_assert_redlines_zero(v1_restored, "G6B v1 舊存檔相容載入續跑 3 天後")


func _initialize() -> void:
	_test_1_all_7_buildable_ships_and_default_config()
	_test_2_ningbo_lifecycle_dual_track_and_warehouse_supply()
	_test_3_direct_ship_transfer()
	_test_4_midday_save_reload_parity_and_v1_compat()

	if _failed > 0:
		printerr("[G7A-Batch1] 失敗項目數：%d" % _failed)
		quit(1)
		return
	print("[PASS] G7A Batch 1（7 款可造船規則＋寧波疏浚/小→中→大雙軌籌料與駁船消除＋同港直接調艦＋盤中 11 tick 存讀檔 15 天 0 raw 對照與 v1 相容）全部通過")
	quit(0)
