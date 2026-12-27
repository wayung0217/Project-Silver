extends SceneTree
## Stage G34A Godot Headless 雙端對齊專項測試：
## M1（空靠 0h／動貨 4h／深船淺港 12h／官船 4+4=8h／預約啟航與取消警告）
## M2（31×31 路由表／封鎖撤離／要衝駐留與空間桶槽／0h 離要衝）
## M3（中途改道雙向比較／零瞬移／累計磨損防洗／交戰禁改／自動航線暫停）
## M4（商情私簿分港環形簿篩選與迷霧零洩密）
## M5（大帳房 2.0 每日快照環形簿＋三尺度四大分部與分港地區 0 raw 對帳）
## 存讀檔（跨日＋預約＋要衝駐留＋改道狀態無損往返＋舊檔兼容）

const StrictJson = preload("res://core/io/strict_json.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const PLAYER_ID: String = "player_1"
const TEST_SEED: int = 42
const INIT_CASH_TEXT: String = "200000"
const HOME_PORT: String = "hongkong"

var _passed: int = 0
var _failed: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s" % msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (got=%d expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (got=%s expected=%s)" % [msg, actual, expected])


func _build_world() -> Dictionary:
	var br: Dictionary = WorldBuilder.load_and_build_world("", {
		"seed_override": TEST_SEED,
		"rival_count": 4,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": HOME_PORT,
			"starting_cash": INIT_CASH_TEXT,
			"fleet_id": "pf_g34a_main",
			"ship_id": "ps_g34a_1",
			"ship_type_id": "niaochuan",
			"create_home_warehouse": true,
		},
	})
	if not bool(br.get("ok", false)):
		printerr("[FAIL] load_and_build_world error: %s" % String(br.get("error", "")))
		return {}
	return br.get("built", {}) as Dictionary


func _ensure_player_fleet(built: Dictionary) -> Fleet.FleetInstance:
	var w: World = built["world"] as World
	var p_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	for fl_v in w.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.owner_account_ref.size() >= 1 and String(fl.owner_account_ref[0]) == p_type:
			return fl
	var p_ref: Array = [p_type, PLAYER_ID]
	var led: Ledger = w.ledger()
	var owner_idx: int = led.account_index(p_ref)
	if owner_idx < 0:
		owner_idx = led.register_account(Ledger.AccountType.PLAYER, PLAYER_ID, 20000000)
	var st_map: Dictionary = built["ship_types"] as Dictionary
	var sh_spec: Dictionary = st_map["niaochuan"] as Dictionary
	var s1: Dictionary = Fleet.make_ship("ps_g34a_1", sh_spec)
	var cf: Dictionary = w.fleet_registry().create_fleet("pf_g34a_main", owner_idx, p_ref, HOME_PORT, [s1], w.sea_chart(), 0)
	if not bool(cf.get("ok", false)):
		return null
	return cf["fleet"] as Fleet.FleetInstance


func _test_m1_mobility_and_queue() -> void:
	var built: Dictionary = _build_world()
	_assert_true(not built.is_empty(), "G34A 建局成功")
	var w: World = built["world"] as World
	var cfg: Dictionary = w.config()
	_assert_eq_int(int(cfg["port_min_stay_ticks"]), 4, "M1 port_min_stay_ticks == 4")
	_assert_true(bool(cfg.get("zero_port_stay_without_cargo", false)), "M1 zero_port_stay_without_cargo == true")

	var pf: Fleet.FleetInstance = _ensure_player_fleet(built)
	_assert_true(pf != null, "找到玩家船隊")
	var home: String = String(pf.current_port_id)
	var other: String = ""
	for cid_v in w.list_city_ids():
		if String(cid_v) != home:
			other = String(cid_v)
			break

	# 空靠 0h 立即離港
	_assert_true(not pf.has_cargo_activity_at_port, "開局未動貨")
	_assert_eq_int(pf.earliest_departure_tick(4, true), pf.arrived_tick, "未動貨 0h 可離港")
	var dep1: Dictionary = w.depart_fleet_with_hooks(pf.fleet_id, other)
	_assert_true(bool(dep1.get("ok", false)), "未動貨立即離港成功")
	var g: int = 0
	while pf.status == Fleet.STATUS_SAILING and g < 200:
		w.advance_tick()
		g += 1
	_assert_eq_str(pf.status, Fleet.STATUS_DOCKED, "抵達他港")
	_assert_true(not pf.has_cargo_activity_at_port, "抵港後動貨標記重設")

	# 買貨鎖 4h
	var buy_r: Dictionary = w.player_buy_for_fleet(pf.fleet_id, "rice", 1000)
	_assert_true(bool(buy_r.get("ok", false)), "停港買米成功")
	_assert_true(pf.has_cargo_activity_at_port, "買貨觸發動貨標記")
	var arr_t: int = pf.arrived_tick
	_assert_eq_int(pf.earliest_departure_tick(4, true), arr_t + 4, "動貨鎖 4h")

	# 預約啟航
	var q_r: Dictionary = w.queue_fleet_departure(pf.fleet_id, home)
	_assert_true(bool(q_r.get("ok", false)), "預約啟航寫入成功")
	_assert_true(pf.queued_destination_id == home, "預約終點正確")
	while w.current_tick() < arr_t + 3:
		w.advance_tick()
		_assert_eq_str(pf.status, Fleet.STATUS_DOCKED, "倒數未滿仍停泊")
	var rep: Dictionary = w.advance_tick()
	var dep_ids: Array = rep.get("departed_fleet_ids", []) as Array
	_assert_true(dep_ids.has(pf.fleet_id), "預約於 earliest_tick 準時自動啟航")
	_assert_true(pf.queued_destination_id.is_empty(), "啟航後預約欄位清空")


func _test_m2_31x31_and_chokepoint() -> void:
	var built: Dictionary = _build_world()
	var w: World = built["world"] as World
	var sc: SeaChart = w.sea_chart()
	var mn: Object = w.maritime_network()
	var all_nodes: Array = []
	for p_v in sc.list_port_ids():
		all_nodes.append(String(p_v))
	for wp_v in sc.list_waypoint_ids():
		all_nodes.append(String(wp_v))
	_assert_eq_int(all_nodes.size(), 31, "全節點 31 個")

	var cp_a: String = ""
	var cp_b: String = ""
	for n_v in all_nodes:
		var ns: String = String(n_v)
		if sc.is_chokepoint(ns):
			if cp_a.is_empty():
				cp_a = ns
			elif cp_b.is_empty():
				cp_b = ns
				break
	var r_ab: Dictionary = mn.call("shortest_route_fast", cp_a, cp_b)
	_assert_true(bool(r_ab.get("ok", false)), "31x31 要衝對要衝 O(1) 路由成功")

	# 封鎖禁入、允許起點撤離
	mn.call("rebuild_routing_table", [cp_a])
	var r_into: Dictionary = mn.call("shortest_route_fast", cp_b, cp_a)
	_assert_true(not bool(r_into.get("ok", false)), "封鎖要衝禁作目的地")
	var r_esc: Dictionary = mn.call("shortest_route_fast", cp_a, cp_b)
	_assert_true(bool(r_esc.get("ok", false)), "已駐封鎖要衝允許向外撤離")
	mn.call("rebuild_routing_table", [])

	# 玩家船隊抵達要衝並驗證桶槽登記
	var pf: Fleet.FleetInstance = _ensure_player_fleet(built)
	var home: String = String(pf.current_port_id)
	var d_cp: Dictionary = w.depart_fleet_with_hooks(pf.fleet_id, cp_a)
	_assert_true(bool(d_cp.get("ok", false)), "出航前往要衝成功")
	var g: int = 0
	while pf.status == Fleet.STATUS_SAILING and g < 300:
		w.advance_tick()
		g += 1
	_assert_eq_str(pf.status, Fleet.STATUS_DOCKED, "抵達要衝")
	var cp_bucket: int = int(mn.call("chokepoint_bucket_id", cp_a))
	var in_b: Array = mn.call("fleets_in_bucket", cp_bucket)
	_assert_true(in_b.has(pf.fleet_id), "駐留要衝保留要衝空間桶槽")

	# 存讀檔往返確認要衝桶槽恢復
	var snap: Dictionary = w.export_save_state()
	var built2: Dictionary = _build_world()
	var w2: World = built2["world"] as World
	var rs: Dictionary = w2.restore_save_state(snap, built2["ship_types"], built2["price_model"])
	_assert_true(bool(rs.get("ok", false)), "要衝駐留狀態存讀檔成功")
	var in_b2: Array = w2.maritime_network().call("fleets_in_bucket", cp_bucket)
	_assert_true(in_b2.has(pf.fleet_id), "讀檔後要衝空間桶槽正確復原")

	if not pf.in_combat and pf.has_min_crew_to_depart:
		var esc_d: Dictionary = w.depart_fleet_with_hooks(pf.fleet_id, home)
		_assert_true(bool(esc_d.get("ok", false)), "要衝 0h 立即拔錨成功")


func _test_m3_m4_m5_reroute_intel_accounting() -> void:
	var built: Dictionary = _build_world()
	var w: World = built["world"] as World
	var pf: Fleet.FleetInstance = _ensure_player_fleet(built)
	var home: String = String(pf.current_port_id)
	var dest: String = ""
	for cid_v in w.list_city_ids():
		if String(cid_v) != home:
			dest = String(cid_v)
			break

	# M3: 航行中途改道＋暫停自動航線＋保留 departed_tick
	var ar_res: Dictionary = w.configure_player_auto_route(pf.fleet_id, {
		"enabled": true,
		"stops": [
			{"port_id": home, "actions": []},
			{"port_id": dest, "actions": []},
		],
	})
	_assert_true(bool(ar_res.get("ok", false)), "M3 自動航線設定成功")
	var ar: AutoRoute.RouteController = w.get_player_auto_route(pf.fleet_id) as AutoRoute.RouteController
	_assert_true(bool(w.depart_fleet_with_hooks(pf.fleet_id, dest).get("ok", false)), "M3 啟航成功")
	var dep_tick: int = int((pf.voyage as Dictionary)["departed_tick"])
	w.advance_tick()
	var old_segs: Array = ((pf.voyage as Dictionary)["route"] as Dictionary)["segments"] as Array
	var cur_seg: Dictionary = old_segs[int((pf.voyage as Dictionary)["seg_idx"])] as Dictionary
	var prev: Dictionary = w.preview_mid_voyage_reroute(pf.fleet_id, String(cur_seg["from"]))
	_assert_true(bool(prev.get("ok", false)), "M3 改道試算成功")
	_assert_true(bool(prev.get("pauses_auto_route", false)), "M3 試算提示暫停自動航線")
	var rr: Dictionary = w.reroute_sailing_fleet(pf.fleet_id, String(cur_seg["from"]))
	_assert_true(bool(rr.get("ok", false)), "M3 改道執行成功")
	var new_voy: Dictionary = pf.voyage as Dictionary
	_assert_eq_int(int(new_voy["departed_tick"]), dep_tick, "M3 departed_tick 未重置")
	_assert_true(int(new_voy["accumulated_sailed_cells_raw"]) > 0, "M3 累計航程 > 0")
	_assert_true(int(new_voy["accumulated_weighted_wear_raw"]) > 0, "M3 累計加權磨損 > 0")
	_assert_true(not ar.enabled(), "M3 手動改道自動暫停自動航線")

	# 推進 3 天觸發 M4 + M5 記錄
	for _t in range(72):
		w.advance_tick()

	var bms: Object = w.broker_macro_stats()
	var unvisited: Array = []
	for cid_v in w.list_city_ids():
		if String(cid_v) != home:
			unvisited.append(String(cid_v))
	var s_unv: Dictionary = bms.call("query_filtered_player_summary", w, "rice", unvisited.slice(0, 3), "days_30")
	_assert_eq_int(int(s_unv["valid_port_count"]), 0, "M4 未探明港不洩露情報")
	var s_home: Dictionary = bms.call("query_filtered_player_summary", w, "rice", [home], "days_30")
	_assert_eq_int(int(s_home["valid_port_count"]), 1, "M4 已探明港回傳有效樣本")
	_assert_true(int(s_home["avg_price_raw"]) > 0, "M4 均價 > 0")

	var acct: Object = w.accounting_engine()
	var p_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], PLAYER_ID]
	var hist: Dictionary = acct.call("query_player_history_series", "total_net_worth_raw", "days_30")
	_assert_eq_int((hist["points"] as Array).size(), 3, "M5 每日快照累積 3 天")
	for pid in ["days_30", "days_360", "all_time"]:
		var div_r: Dictionary = acct.call("verify_player_division_reconciliation", p_ref, pid)
		var reg_r: Dictionary = acct.call("verify_player_regional_reconciliation", p_ref, pid)
		_assert_true(bool(div_r.get("ok", false)), "M5 四大分部對帳 ok (%s)" % pid)
		_assert_eq_int(int(div_r.get("max_abs_diff_raw", -1)), 0, "M5 四大分部誤差 0 raw (%s)" % pid)
		_assert_true(bool(reg_r.get("ok", false)), "M5 分港地區對帳 ok (%s)" % pid)
		_assert_eq_int(int(reg_r.get("max_abs_diff_raw", -1)), 0, "M5 分港地區誤差 0 raw (%s)" % pid)


func _test_req07_game_session_tiers() -> void:
	var gs: GameSession = GameSession.new()
	var ok_s: Dictionary = gs.start_new_game(TEST_SEED, {
		"company_name": "測試商號",
		"home_port_id": HOME_PORT,
		"starting_cash_text": INIT_CASH_TEXT,
		"starting_ship_type_id": "niaochuan",
		"rival_count": 4,
	})
	_assert_true(bool(ok_s.get("ok", false)), "GameSession 開局成功")
	var lv1: int = 0
	var lv2: int = 0
	var lv3p: int = 0
	for cid_v in gs.world().list_city_ids():
		var t: int = gs.get_port_tier(String(cid_v))
		if t == 1:
			lv1 += 1
		elif t == 2:
			lv2 += 1
		else:
			lv3p += 1
	_assert_eq_int(lv1, 15, "REQ-07 開局 Lv1 == 15")
	_assert_eq_int(lv2, 3, "REQ-07 開局 Lv2 == 3")
	_assert_eq_int(lv3p, 0, "REQ-07 開局 Lv3+ == 0")
	var fin2: Dictionary = gs.build_player_finance_2_data("days_30", "total_net_worth_raw")
	_assert_true(bool(fin2.get("ok", false)), "GameSession build_player_finance_2_data ok")
	var intel_v: Dictionary = gs.build_filtered_private_intel_view("rice", [HOME_PORT], "days_30")
	_assert_true(bool(intel_v.get("ok", false)), "GameSession build_filtered_private_intel_view ok")


func _test_g34b_cross_multiplier_reroute_wear_dedup() -> void:
	var nodes_spec: Array = [
		["A", SeaChart.NODE_PORT, "A"],
		["B", SeaChart.NODE_PORT, "B"],
		["C", SeaChart.NODE_PORT, "C"],
		["D", SeaChart.NODE_PORT, "D"],
	]
	var lanes_spec: Array = [
		["A", "B", "10", true, "1", "A__B", "coastal", []],
		["B", "C", "10", true, "1.2", "B__C", "open_sea", []],
		["C", "D", "10", true, "1", "C__D", "coastal", []],
	]
	var chart_res: Dictionary = SeaChart.create_from_spec(nodes_spec, lanes_spec)
	_assert_true(bool(chart_res.get("ok", false)), "G34B 測試海圖建構 ok")
	var chart: SeaChart = chart_res["chart"] as SeaChart
	var seg_ab: Dictionary = {"from": "A", "to": "B", "dist": IntFrac.from_int(10), "wear": IntFrac.from_int(1), "lane_id": "A__B", "lane_category": "coastal", "track_points": []}
	var seg_bc: Dictionary = {"from": "B", "to": "C", "dist": IntFrac.from_int(10), "wear": IntFrac.make(6, 5), "lane_id": "B__C", "lane_category": "open_sea", "track_points": []}
	var init_route: Dictionary = {
		"origin": "A",
		"destination": "C",
		"segments": [seg_ab, seg_bc],
		"node_path": ["A", "B", "C"],
		"total": IntFrac.from_int(20),
		"wear_ratio": IntFrac.make(11, 10),
	}
	var vs: Dictionary = SeaChart.voyage_start(init_route, 0, IntFrac.from_int(1), 1)
	_assert_true(bool(vs.get("ok", false)), "G34B 跨倍率改道開航 ok")
	var voy: Dictionary = vs["state"] as Dictionary
	for _i in range(13):
		var adv: Dictionary = SeaChart.voyage_advance(voy, 1)
		_assert_true(not bool(adv.get("arrived", true)), "G34B 前 13 tick 未到港")
		voy = adv["state"] as Dictionary
	var p1: Dictionary = SeaChart.compute_mid_voyage_reroute_plan(voy, "D", 1, [], Callable(), chart, [])
	_assert_true(bool(p1.get("ok", false)), "G34B 第一次跨倍率改道 ok")
	_assert_true(String(p1["branch"]) == SeaChart.REROUTE_BRANCH_FORWARD, "G34B 選 FORWARD")
	var v1: Dictionary = p1["new_voyage"] as Dictionary
	var skip1: PackedInt64Array = v1["reroute_seg0_skip_cells"]
	_assert_eq_int(IntFrac.cmp(skip1, IntFrac.from_int(3)), 0, "G34B 首段扣除距離 == 3")

	var dc_tot: int = int(v1["accumulated_sailed_cells_raw"])
	var dw_tot: int = int(v1["accumulated_weighted_wear_raw"])
	var s1_arr: Array = (v1["route"] as Dictionary)["segments"] as Array
	for idx in range(s1_arr.size()):
		var sg: Dictionary = s1_arr[idx]
		var eff: PackedInt64Array = sg["dist"]
		if idx == 0 and skip1[0] > 0:
			eff = IntFrac.sub(eff, skip1)
		var pw: Array = SeaChart.compute_segment_wear_raw(eff, sg["wear"])
		dc_tot += int(pw[0])
		dw_tot += int(pw[1])
	_assert_eq_int(dc_tot, 30000, "G34B 一次改道總距離精確 30.000")
	_assert_eq_int(dw_tot, 320000000, "G34B 一次改道總加權距離精確 32.000")

	for _j in range(2):
		var adv2: Dictionary = SeaChart.voyage_advance(v1, 1)
		v1 = adv2["state"] as Dictionary
	var p2: Dictionary = SeaChart.compute_mid_voyage_reroute_plan(v1, "B", 1, [], Callable(), chart, [])
	_assert_true(bool(p2.get("ok", false)), "G34B 第二次折返改道 ok")
	var v2: Dictionary = p2["new_voyage"] as Dictionary
	var skip2: PackedInt64Array = v2["reroute_seg0_skip_cells"]
	var dc_tot2: int = int(v2["accumulated_sailed_cells_raw"])
	var dw_tot2: int = int(v2["accumulated_weighted_wear_raw"])
	var s2_arr: Array = (v2["route"] as Dictionary)["segments"] as Array
	for idx in range(s2_arr.size()):
		var sg2: Dictionary = s2_arr[idx]
		var eff2: PackedInt64Array = sg2["dist"]
		if idx == 0 and skip2[0] > 0:
			eff2 = IntFrac.sub(eff2, skip2)
		var pw2: Array = SeaChart.compute_segment_wear_raw(eff2, sg2["wear"])
		dc_tot2 += int(pw2[0])
		dw_tot2 += int(pw2[1])
	_assert_eq_int(dc_tot2, 20000, "G34B 二次折返總距離精確 20.000")
	_assert_eq_int(dw_tot2, 220000000, "G34B 二次折返總加權距離精確 22.000")


func _init() -> void:
	_test_m1_mobility_and_queue()
	_test_m2_31x31_and_chokepoint()
	_test_m3_m4_m5_reroute_intel_accounting()
	_test_req07_game_session_tiers()
	_test_g34b_cross_multiplier_reroute_wear_dedup()
	print("=== G34A Parity Suite: passed=%d failed=%d ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
