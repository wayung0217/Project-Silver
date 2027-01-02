extends SceneTree
## M7-3 Batch 1 核心＋介面綜合驗收測試：
##   Suite 1：六大動態面板（工坊／住宅／商棧／造船塢／自動航線／右側欄）跨 tick 原地更新與防吞點擊（首擊即生效）；
##   Suite 2：市政治理核心（合規捐輸、30 日自動盈餘上貢零私人聲望、真實散商競選、動態貿易稅率與 30 日冷卻、
##            公庫工程 2 萬保留底線與公私分離直投禁令、公開急單竣工加成與五大硬紅線 0 raw）；
##   Suite 3：盤中存讀檔跨 Day 30 續跑 15 天 0 raw 精確對照，以及移除 M7-3 新欄位之 v1 舊存檔向後相容驗證。

const StrictJson = preload("res://core/io/strict_json.gd")
const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const MunicipalRules = preload("res://core/world/municipal_rules.gd")
const MunicipalGovernance = preload("res://core/world/municipal_governance.gd")
const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")

const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const PlayerHousingModal = preload("res://ui/world_map/player_housing_modal.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g7c_batch1"
const PLAYER_ID: String = "player_1"
const FLEET_PRIMARY: String = "player_fleet_1"
const SHIP_PRIMARY: String = "player_ship_1"
const TEST_SEED: int = 42
const TEST_SAVE_UNIX: int = 1766200000
const TICKS_PER_DAY: int = 24
const UI_STABILITY_TICKS: int = 6
const PCT_DEN: int = 100
const MAX_WAIT_SAIL_TICKS: int = 360
const MAX_WAIT_CONSTRUCT_DAYS: int = 30
const SUITE3_TARGET_DAY_IDX: int = 22
const SUITE3_MIDDAY_TICK: int = 13
const SUITE3_PARITY_DAYS: int = 15
const SUITE3_V1_EXTRA_DAYS: int = 2

var _failures: PackedStringArray = PackedStringArray()
var _started: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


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
		_failures.append("%s（diff_at=%d, len=%d/%d, actual='%s', expected='%s'）" % [
			msg, diff_at, actual.length(), expected.length(), a_snip, e_snip
		])


func _assert_redlines_zero(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功：%s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s %s 須為 0 raw" % [label, rk])


func _collect_btn_ids(val: Variant, prefix: String, out: Dictionary) -> void:
	if val == null:
		return
	if val is Node:
		var nd: Node = val as Node
		if is_instance_valid(nd) and (nd is Button or nd is OptionButton):
			out[prefix] = nd.get_instance_id()
		elif is_instance_valid(nd):
			for ch in nd.get_children():
				var ch_n: Node = ch as Node
				if is_instance_valid(ch_n):
					_collect_btn_ids(ch_n, "%s/%s" % [prefix, ch_n.name], out)
		return
	if val is Dictionary:
		var d: Dictionary = val as Dictionary
		var ks: Array = d.keys()
		ks.sort_custom(func(a: Variant, b: Variant) -> bool: return str(a) < str(b))
		for k in ks:
			_collect_btn_ids(d[k], "%s[%s]" % [prefix, str(k)], out)
		return
	if val is Array:
		var arr: Array = val as Array
		for i in range(arr.size()):
			_collect_btn_ids(arr[i], "%s[%d]" % [prefix, i], out)


func _snapshot_panel_control_ids(panel: Object, panel_tag: String) -> Dictionary:
	var out: Dictionary = {}
	if panel == null or not panel.has_method("get_controls"):
		return out
	var ctrls: Dictionary = panel.call("get_controls") as Dictionary
	var ks: Array = ctrls.keys()
	ks.sort_custom(func(a: Variant, b: Variant) -> bool: return str(a) < str(b))
	for k in ks:
		_collect_btn_ids(ctrls[k], "%s.%s" % [panel_tag, str(k)], out)
	return out


func _verify_ids_preserved(before: Dictionary, after: Dictionary, panel_tag: String, tick_no: int) -> void:
	for k_v in before:
		var k: String = String(k_v)
		_assert_true(after.has(k), "%s 第 %d tick 後控制項 %s 不得消失" % [panel_tag, tick_no, k])
		if after.has(k):
			_assert_eq_int(
				int(after[k]),
				int(before[k]),
				"%s 第 %d tick 控制項 %s instance_id 須維持不變（不得銷毀重建）" % [panel_tag, tick_no, k]
			)


func _buy_units_into_fleet(session: GameSession, port_id: String, fleet_id: String, good_id: String, want_units: int) -> int:
	var bought: int = 0
	for _i in range(want_units):
		var r: Dictionary = session.execute_market_channel_action(port_id, fleet_id, GameSession.CHANNEL_MARKET_SHIP, good_id, true, 1)
		if not bool(r.get("ok", false)):
			break
		bought += int(r.get("executed_units", 0))
	return bought


func _buy_units_into_wh(session: GameSession, port_id: String, fleet_id: String, good_id: String, want_units: int) -> int:
	var bought: int = 0
	for _i in range(want_units):
		var r: Dictionary = session.execute_market_channel_action(port_id, fleet_id, GameSession.CHANNEL_MARKET_WH, good_id, true, 1)
		if not bool(r.get("ok", false)):
			break
		bought += int(r.get("executed_units", 0))
	return bought


func _sail_session_fleet_to(session: GameSession, fleet_id: String, dest_port: String) -> bool:
	var world: World = session.world()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return false
	if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port:
		return true
	var min_stay: int = session.port_min_stay_ticks()
	while world.current_tick() < fl.earliest_departure_tick(min_stay):
		if not bool(session.step_tick().get("ok", false)):
			return false
	var dep: Dictionary = world.player_depart_fleet(fleet_id, dest_port)
	if not bool(dep.get("ok", false)):
		return false
	for _t in range(MAX_WAIT_SAIL_TICKS):
		if not bool(session.step_tick().get("ok", false)):
			return false
		if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port:
			return true
	return false


func _sail_world_fleet_to(world: World, fleet_id: String, dest_port: String) -> bool:
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return false
	if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port:
		return true
	var min_stay: int = int(world.config().get("port_min_stay_ticks", 4))
	while world.current_tick() < fl.earliest_departure_tick(min_stay) or fl.is_repairing(world.current_tick()):
		if not bool(world.advance_tick().get("ok", false)):
			return false
	var dep: Dictionary = world.player_depart_fleet(fleet_id, dest_port)
	if not bool(dep.get("ok", false)):
		_assert_true(false, "船隊 %s 自 %s 起航前往 %s 失敗：%s" % [fleet_id, String(fl.current_port_id), dest_port, str(dep)])
		return false
	for _t in range(MAX_WAIT_SAIL_TICKS):
		if not bool(world.advance_tick().get("ok", false)):
			return false
		if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port:
			return true
	_assert_true(false, "船隊 %s 航往 %s 逾時 %d ticks 仍未抵港（status=%s port=%s）" % [
		fleet_id, dest_port, MAX_WAIT_SAIL_TICKS, String(fl.status), String(fl.current_port_id)
	])
	return false


func _make_fast_port_projects_config() -> Dictionary:
	var def_res: Dictionary = PortProjects.load_default_config()
	_assert_true(bool(def_res.get("ok", false)), "載入預設 m7_port_projects.json 應成功")
	var def_projs: Dictionary = (def_res.get("config", {}) as Dictionary).get("projects", {}) as Dictionary
	var fee_med: String = str(BigFrac.floor_int((def_projs[PortProjects.TYPE_SHIPYARD_TO_MEDIUM] as Dictionary)["cash_fee"]))
	var fee_dr: String = str(BigFrac.floor_int((def_projs[PortProjects.TYPE_HARBOR_DREDGE] as Dictionary)["cash_fee"]))
	var fee_lg: String = str(BigFrac.floor_int((def_projs[PortProjects.TYPE_SHIPYARD_TO_LARGE] as Dictionary)["cash_fee"]))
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
				"cash_fee": fee_med,
				"build_days": 2,
				"required_current_shipyard_tier": "small",
				"target_shipyard_tier": "medium",
				"require_deep_harbor": false,
				"required_materials": {"timber": "1", "bricks": "2", "tools": "2"},
			},
			"harbor_dredge": {
				"display_name_zh": "港口航道疏浚（淺→深）",
				"cash_fee": fee_dr,
				"build_days": 3,
				"required_current_harbor_depth": "shallow",
				"target_harbor_depth": "deep",
				"required_materials": {"timber": "2", "bricks": "2", "tools": "2"},
			},
			"shipyard_to_large": {
				"display_name_zh": "官辦船廠擴建（中→大）",
				"cash_fee": fee_lg,
				"build_days": 2,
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


func _buy_missing_cargo_at_current_port(world: World, fleet_id: String, req_goods: Dictionary) -> void:
	var qs: int = int(world.config()["qty_scale"])
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
	if fl == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return
	var sim = world.get_city(String(fl.current_port_id))
	if sim == null:
		return
	var per_sp: Variant = world.config()["per_good_cargo_spaces"]
	var def_sp: Variant = world.config()["default_good_cargo_space"]
	for gid_v in req_goods:
		var gid: String = String(gid_v)
		var want_raw: int = int(req_goods[gid]) * qs
		var have_raw: int = fl.cargo_hold.quantity_of(gid)
		if have_raw >= want_raw:
			continue
		for _u in range((want_raw - have_raw) / qs):
			if sim.market().max_buyable_quantity(gid) < qs:
				break
			var br: Dictionary = Fleet.fleet_buy_from_market(
				fl, sim.market(), world.active_round_index(), world.current_tick(),
				gid, qs, per_sp, def_sp
			)
			if br.is_empty():
				break
			world.accounting_engine().consume_events(br.get("accounting_events", []))


func _idle() -> void:
	pass


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	await _suite_1_ui_anti_click_swallow_and_stability()
	_suite_2_municipal_governance_and_separation()
	_suite_3_midday_save_parity_and_v1_compat()

	_assert_eq_str(Int128Math.last_error, "", "Int128Math 全程應無錯誤")
	await _finish_and_quit()


# ================================================================
# Suite 1：六大動態面板跨 tick 原地更新與首擊立即響應（防吞點擊）
# ================================================================
func _suite_1_ui_anti_click_swallow_and_stability() -> void:
	var session := GameSession.new()
	var sr: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "香港萬昌行",
	})
	_assert_true(bool(sr.get("ok", false)), "Suite 1 開局應成功")
	if not bool(sr.get("ok", false)):
		return
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var gr: Dictionary = session.execute_dev_grant_player_silver(2000000)
	_assert_true(bool(gr.get("ok", false)), "Suite 1 測試注資應成功")

	var fid: String = session.player_initial_fleet_id()
	var world: World = session.world()
	var q_scale: int = int(world.config()["qty_scale"])

	# 建立福州與寧波商棧（夾具直設，避免違反 G8D-A6 遠距開棧限制）
	var pg_s1: RefCounted = world.polity_governance()
	if pg_s1 != null and bool(pg_s1.call("enabled")):
		var div_s1: int = maxi(1, int(pg_s1.call("divisor_raw")))
		pg_s1.call("record_contribution", "yazhou", session.player_account_ref(), 600 * div_s1, "trade_tax")
	_assert_true(bool(world.player_establish_warehouse(session.player_account_ref(), "yazhou").get("ok", false)), "Suite 1 崖州開立商棧夾具應成功")
	_assert_true(bool(world.player_establish_warehouse(session.player_account_ref(), "ningbo").get("ok", false)), "Suite 1 寧波開立商棧夾具應成功")
	session.refresh_port_tiers()

	# 購足崖州建 1 棟住宅＋ 1 棟桐油工坊所需建材，加上若干額外木材
	var h_req: Dictionary = {}
	for mr_v in (session.build_player_housing_data("yazhou").get("build_quote", {}).get("material_rows", []) as Array):
		var mr: Dictionary = mr_v
		h_req[String(mr["good_id"])] = int(mr["required_raw"]) / q_scale
	var w_req: Dictionary = {}
	for bw_v in (session.build_player_workshop_data("yazhou").get("buildable_workshops", []) as Array):
		var bw: Dictionary = bw_v
		if String(bw.get("output_good_id", "")) == "tung_oil":
			for mr2_v in (bw.get("material_rows", []) as Array):
				var mr2: Dictionary = mr2_v
				w_req[String(mr2["good_id"])] = int(mr2["required_raw"]) / q_scale
			break
	for g_buy in ["timber", "bricks", "tools"]:
		var need_u: int = int(h_req.get(g_buy, 0)) + int(w_req.get(g_buy, 0)) + 2
		_buy_units_into_fleet(session, "hongkong", fid, String(g_buy), need_u)

	_assert_true(_sail_session_fleet_to(session, fid, "yazhou"), "Suite 1 船隊航抵崖州應成功")
	var yz_wh = world.get_player_warehouse("yazhou", session.player_id())
	for g_top in ["timber", "bricks", "tools"]:
		var fl_obj: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
		var have_fl: int = fl_obj.cargo_hold.quantity_of(String(g_top)) / q_scale
		var have_wh: int = (yz_wh.quantity_of(String(g_top)) / q_scale) if yz_wh != null else 0
		var have_u: int = have_fl + have_wh
		var want_u: int = int(h_req.get(g_top, 0)) + int(w_req.get(g_top, 0)) + 2
		if have_u < want_u:
			_buy_units_into_wh(session, "yazhou", fid, String(g_top), want_u - have_u)
	# 放入少量木材與成品供商棧／船艙按鈕顯示
	_buy_units_into_wh(session, "yazhou", fid, "timber", 6)

	# 建第 1 棟住宅並直投完料、建第 1 棟桐油工坊並直投完料
	var hb1: Dictionary = session.execute_build_player_housing("yazhou")
	_assert_true(bool(hb1.get("ok", false)), "Suite 1 立項第 1 棟崖州住宅應成功")
	var h_sid1: String = String(hb1.get("project_id", ""))
	if not h_sid1.is_empty():
		session.execute_supply_construction_site("yazhou", h_sid1, true, fid)
		session.execute_supply_construction_site("yazhou", h_sid1, false)

	var wb1: Dictionary = session.execute_build_player_workshop("yazhou", "tung_oil")
	_assert_true(bool(wb1.get("ok", false)), "Suite 1 立項崖州桐油工坊應成功")
	var w_sid1: String = String(wb1.get("project_id", ""))
	if not w_sid1.is_empty():
		session.execute_supply_construction_site("yazhou", w_sid1, true, fid)
		session.execute_supply_construction_site("yazhou", w_sid1, false)

	# 同時於崖州訂造一艘鳥船（可於等待工坊期間保留 pending/building/ready 與拆調控制項）
	var ord1: Dictionary = session.execute_shipyard_order_ship("yazhou", "niaochuan")
	_assert_true(bool(ord1.get("ok", false)), "Suite 1 崖州訂造鳥船應成功")
	var ord_wait_id: String = String(ord1.get("order_id", ""))

	# 等待崖州住宅與桐油工坊皆竣工（如此工坊彈窗同時擁有 capacity_buttons/mothball_buttons 與 build_buttons）
	var h_done: bool = false
	var w_done: bool = false
	for _d in range(MAX_WAIT_CONSTRUCT_DAYS):
		_assert_true(bool(session.step_day().get("ok", false)), "Suite 1 推進日結等待竣工應成功")
		if int(session.build_player_housing_data("yazhou").get("owned_count", 0)) >= 1:
			h_done = true
		if (session.build_player_workshop_data("yazhou").get("workshop_groups", []) as Array).size() >= 1:
			w_done = true
		if h_done and w_done:
			break
	_assert_true(h_done and w_done, "Suite 1 崖州住宅與桐油工坊應順利竣工")

	# 再各新立項 1 個「尚未料齊」的住宅工地與工坊工地（sugar），確保 supply_wh_buttons 與 supply_fleet_buttons 同時存在！
	var hb2: Dictionary = session.execute_build_player_housing("yazhou")
	_assert_true(bool(hb2.get("ok", false)), "Suite 1 立項第 2 棟崖州住宅（留作籌料中工地）應成功")
	var wb2: Dictionary = session.execute_build_player_workshop("yazhou", "sugar")
	_assert_true(bool(wb2.get("ok", false)), "Suite 1 立項第 2 棟崖州蔗糖工坊（留作籌料中工地）應成功")
	# 補入 2 單位木材入商棧與船艙，確保投料與搬運按鈕可用
	_buy_units_into_wh(session, "yazhou", fid, "timber", 2)
	_buy_units_into_fleet(session, "yazhou", fid, "salt", 3)

	# 另下訂第 2 艘鳥船保留 order_card + cancel_order_button；若第 1 艘已可領船則先併入 fid 讓 Tab2 也有拆調按鈕
	var ord1_found_ready: bool = false
	for o_v in (session.build_shipyard_overview_data("yazhou").get("player_orders", []) as Array):
		var od: Dictionary = o_v
		if String(od.get("order_id", "")) == ord_wait_id and bool(od.get("can_claim", false)):
			ord1_found_ready = true
			break
	if ord1_found_ready:
		session.execute_shipyard_claim_order(ord_wait_id, fid)
	var ord2: Dictionary = session.execute_shipyard_order_ship("yazhou", "niaochuan")
	_assert_true(bool(ord2.get("ok", false)), "Suite 1 崖州訂造第 2 艘鳥船應成功")

	# 掛載畫面與初始化六大面板
	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "Suite 1 應載入 world_map_screen.tscn")
	if map_ps == null:
		return
	var screen: Node = map_ps.instantiate()
	root.add_child(screen)
	await process_frame

	var sidebar: FleetSidebar = screen.call("get_fleet_sidebar") as FleetSidebar
	var wh_modal: WarehouseModal = screen.call("get_warehouse_modal") as WarehouseModal
	var ph_modal: PlayerHousingModal = screen.call("get_player_housing_modal") as PlayerHousingModal
	var pw_modal: PlayerWorkshopModal = screen.call("get_player_workshop_modal") as PlayerWorkshopModal
	var sy_modal: ShipyardModal = screen.call("get_shipyard_modal") as ShipyardModal
	var ar_modal: AutoRouteModal = screen.call("get_auto_route_modal") as AutoRouteModal

	# 設定自動循環航線草稿並存檔（暫停態，避免跨 tick 自行起航改變停泊鍵值）
	ar_modal.open_modal(fid)
	ar_modal.apply_shuttle_template("yazhou", "hongkong", "tung_oil", "salt")
	_assert_true(bool(ar_modal.save_draft(false).get("ok", false)), "Suite 1 設定兩港自動航線草稿應成功")

	# 逐一開啟並確認六大面板關鍵控制群組皆存在
	sidebar.select_fleet(fid, true)
	sidebar.set_active_tab(FleetSidebar.TAB_STATUS)
	sidebar.refresh()

	wh_modal.open_modal("yazhou", fid, WarehouseModal.TAB_LOCAL)
	ph_modal.open_modal("yazhou")
	pw_modal.open_modal("yazhou")
	sy_modal.open_modal("yazhou", fid, ShipyardModal.TAB_PROJECTS)
	ar_modal.open_modal(fid)
	await process_frame

	var panels: Array = [
		{"name": "PlayerWorkshopModal", "obj": pw_modal},
		{"name": "PlayerHousingModal", "obj": ph_modal},
		{"name": "WarehouseModal", "obj": wh_modal},
		{"name": "ShipyardModal", "obj": sy_modal},
		{"name": "AutoRouteModal", "obj": ar_modal},
		{"name": "FleetSidebar", "obj": sidebar},
	]

	var pw_ctrls0: Dictionary = pw_modal.get_controls()
	_assert_true(not (pw_ctrls0.get("build_buttons", {}) as Dictionary).is_empty(), "Suite 1 PlayerWorkshopModal 應有 build_buttons")
	_assert_true(not (pw_ctrls0.get("capacity_buttons", {}) as Dictionary).is_empty(), "Suite 1 PlayerWorkshopModal 應有 capacity_buttons")
	_assert_true(not (pw_ctrls0.get("mothball_buttons", {}) as Dictionary).is_empty(), "Suite 1 PlayerWorkshopModal 應有 mothball_buttons")
	_assert_true(not (pw_ctrls0.get("supply_wh_buttons", {}) as Dictionary).is_empty(), "Suite 1 PlayerWorkshopModal 應有 supply_wh_buttons")
	_assert_true((pw_ctrls0.get("opt_supply_fleet", null) as OptionButton) != null, "Suite 1 PlayerWorkshopModal 應有 opt_supply_fleet")

	var ph_ctrls0: Dictionary = ph_modal.get_controls()
	_assert_true((ph_ctrls0.get("btn_build_housing", null) as Button) != null, "Suite 1 PlayerHousingModal 應有 btn_build_housing")
	_assert_true(not (ph_ctrls0.get("supply_wh_buttons", {}) as Dictionary).is_empty(), "Suite 1 PlayerHousingModal 應有 supply_wh_buttons")

	var wh_ctrls0: Dictionary = wh_modal.get_controls()
	_assert_true(not (wh_ctrls0.get("load_buttons", {}) as Dictionary).is_empty(), "Suite 1 WarehouseModal 應有 load_buttons")
	_assert_true(not (wh_ctrls0.get("unload_buttons", {}) as Dictionary).is_empty(), "Suite 1 WarehouseModal 應有 unload_buttons")
	_assert_true((wh_ctrls0.get("opt_docked_fleet", null) as OptionButton) != null, "Suite 1 WarehouseModal 應有 opt_docked_fleet")

	var sy_ctrls0: Dictionary = sy_modal.get_controls()
	_assert_true(not (sy_ctrls0.get("project_start_buttons", {}) as Dictionary).is_empty(), "Suite 1 ShipyardModal 應有 project_start_buttons")

	var ar_ctrls0: Dictionary = ar_modal.get_controls()
	_assert_true((ar_ctrls0.get("opt_fleet", null) as OptionButton) != null, "Suite 1 AutoRouteModal 應有 opt_fleet")
	_assert_true((ar_ctrls0.get("btn_save", null) as Button) != null, "Suite 1 AutoRouteModal 應有 btn_save")
	_assert_true((ar_ctrls0.get("btn_toggle", null) as Button) != null, "Suite 1 AutoRouteModal 應有 btn_toggle")
	_assert_true((ar_ctrls0.get("opt_repair_thr", null) as OptionButton) != null, "Suite 1 AutoRouteModal 應有 opt_repair_thr")

	var sb_ctrls0: Dictionary = sidebar.get_controls()
	_assert_true((sb_ctrls0.get("btn_toggle_autoroute", null) as Button) != null, "Suite 1 FleetSidebar 應有 btn_toggle_autoroute")
	_assert_true((sb_ctrls0.get("btn_open_shipyard", null) as Button) != null, "Suite 1 FleetSidebar 應有 btn_open_shipyard")

	# 擷取 tick 0 所有控制項 instance_id
	var baseline_ids: Dictionary = {}
	for p_item in panels:
		var pname: String = String(p_item["name"])
		baseline_ids[pname] = _snapshot_panel_control_ids(p_item["obj"], pname)

	# 連續推進 6 個 tick 並每 tick 呼叫各面板 refresh()，驗證 100% 原地更新（instance_id 零變動）
	for t_i in range(1, UI_STABILITY_TICKS + 1):
		_assert_true(bool(session.step_tick().get("ok", false)), "Suite 1 推進第 %d tick 應成功" % t_i)
		sidebar.refresh()
		wh_modal.refresh()
		ph_modal.refresh()
		pw_modal.refresh()
		sy_modal.refresh()
		ar_modal.refresh()
		await process_frame
		for p_item in panels:
			var pname: String = String(p_item["name"])
			var snap_now: Dictionary = _snapshot_panel_control_ids(p_item["obj"], pname)
			_verify_ids_preserved(baseline_ids[pname] as Dictionary, snap_now, pname, t_i)

	# 緊接跨 tick refresh 後驗證「首擊即響應」（無須重新開啟視窗、單次 .pressed.emit() 必生效）
	var sites_before_ws: int = (pw_modal.last_data().get("construction_sites", []) as Array).size()
	var build_btns: Dictionary = pw_modal.get_controls().get("build_buttons", {}) as Dictionary
	var spices_btn: Button = build_btns.get("spices", null) as Button
	_assert_true(spices_btn != null and not spices_btn.disabled, "Suite 1 跨 tick 後香料 build_button 應可點擊")
	if spices_btn != null:
		spices_btn.pressed.emit()
		await process_frame
		# G43-P3 高造價工坊（>= 30% 現金或 >= 5,000 兩）首擊立即彈出二次確認框，確認後即完成立項（仍嚴守首擊必響應、零吞點擊）
		if pw_modal.has_method("is_build_confirm_open") and bool(pw_modal.is_build_confirm_open()):
			var c_res: Dictionary = pw_modal.confirm_pending_build()
			_assert_true(bool(c_res.get("ok", false)), "Suite 1 高造價工坊確認框送出應成功立項")
			await process_frame
	var sites_after_ws: int = (pw_modal.last_data().get("construction_sites", []) as Array).size()
	_assert_eq_int(sites_after_ws, sites_before_ws + 1, "Suite 1 跨 tick 後點擊建造工坊按鈕應在首擊即響應並完成立項（禁止吞點擊）")

	var cap_dict: Dictionary = pw_modal.get_controls().get("capacity_buttons", {}) as Dictionary
	var tung_caps: Variant = cap_dict.get("tung_oil", null)
	_assert_true(tung_caps is Dictionary, "Suite 1 應有桐油工坊 capacity_buttons")
	if tung_caps is Dictionary:
		var btn_cap60: Button = (tung_caps as Dictionary).get(60, null) as Button
		if btn_cap60 == null:
			btn_cap60 = (tung_caps as Dictionary).get("60", null) as Button
		_assert_true(btn_cap60 != null and not btn_cap60.disabled, "Suite 1 跨 tick 後 60%% 調產鈕應可點擊")
		if btn_cap60 != null:
			btn_cap60.pressed.emit()
			await process_frame
			var g_arr: Array = pw_modal.last_data().get("workshop_groups", []) as Array
			var new_pct: int = -1
			for gv in g_arr:
				if String((gv as Dictionary).get("output_good_id", "")) == "tung_oil":
					new_pct = int((gv as Dictionary).get("capacity_pct", -1))
					break
			_assert_eq_int(new_pct, 60, "Suite 1 跨 tick 後單擊 60%% 產能鈕應立即生效")

	var hs_before: int = (ph_modal.last_data().get("construction_sites", []) as Array).size()
	var btn_build_h: Button = ph_modal.get_controls().get("btn_build_housing", null) as Button
	_assert_true(btn_build_h != null and not btn_build_h.disabled, "Suite 1 跨 tick 後建房按鈕應可點擊")
	if btn_build_h != null:
		btn_build_h.pressed.emit()
		await process_frame
	var hs_after: int = (ph_modal.last_data().get("construction_sites", []) as Array).size()
	_assert_eq_int(hs_after, hs_before + 1, "Suite 1 跨 tick 後單擊建造住宅按鈕應立即立項生效")

	var btn_tog_ar: Button = ar_modal.get_controls().get("btn_toggle", null) as Button
	if btn_tog_ar != null and not btn_tog_ar.disabled:
		var en_before: bool = bool((world.inspect_player_auto_route(fid).get("auto_route", {}) as Dictionary).get("enabled", false))
		btn_tog_ar.pressed.emit()
		await process_frame
		var en_after: bool = bool((world.inspect_player_auto_route(fid).get("auto_route", {}) as Dictionary).get("enabled", false))
		_assert_true(en_after != en_before, "Suite 1 跨 tick 後單擊自動航線啟停鈕應立即切換狀態")

	# 亦切入 ShipyardModal 分頁一（TAB_BUILD）與分頁二（TAB_FLEET_OPS）各測 3 tick，確保造船目錄與艦船編組亦零重建
	sy_modal.open_modal("yazhou", fid, ShipyardModal.TAB_BUILD)
	await process_frame
	_assert_true(not (sy_modal.get_controls().get("catalog_buttons", {}) as Dictionary).is_empty(), "Suite 1 ShipyardModal TAB_BUILD 應有 catalog_buttons")
	var sy_tab0_ids0: Dictionary = _snapshot_panel_control_ids(sy_modal, "ShipyardModal_Tab0")
	for st_i in range(1, 4):
		session.step_tick()
		sy_modal.refresh()
		await process_frame
		_verify_ids_preserved(sy_tab0_ids0, _snapshot_panel_control_ids(sy_modal, "ShipyardModal_Tab0"), "ShipyardModal_Tab0", st_i)

	sy_modal.set_active_tab(ShipyardModal.TAB_FLEET_OPS)
	await process_frame
	var sy_tab1_ids0: Dictionary = _snapshot_panel_control_ids(sy_modal, "ShipyardModal_Tab1")
	for st_j in range(1, 4):
		session.step_tick()
		sy_modal.refresh()
		await process_frame
		_verify_ids_preserved(sy_tab1_ids0, _snapshot_panel_control_ids(sy_modal, "ShipyardModal_Tab1"), "ShipyardModal_Tab1", st_j)

	_assert_redlines_zero(world, "Suite 1 介面抗吞點擊驗證後")

	# 確實銷毀畫面樹，確保退出時零 ObjectDB 殘留
	screen.call("close_active_modal")
	screen.call("close_port_info_popup")
	if screen.get_parent() == root:
		root.remove_child(screen)
	screen.free()
	UiRegistry.clear()
	await process_frame
	await process_frame
	print("[G7C-Batch1] Suite 1 passed")


# ================================================================
# Suite 2：市政治理、30日自動上貢零私利、散商競選、市長雙權與公私分離
# ================================================================
func _build_governed_world(seed_val: int = TEST_SEED, extra_overrides: Dictionary = {}) -> Dictionary:
	var ov: Dictionary = {
		"seed_override": seed_val,
		"municipal_governance_enabled": true,
		"polity_governance_enabled_override": false,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": "hongkong",
			"fleet_id": FLEET_PRIMARY,
			"ship_id": SHIP_PRIMARY,
			"ship_type_id": "fuchuan",
			"starting_cash": "50000",
			"create_home_warehouse": true,
		},
	}
	for k in extra_overrides:
		ov[k] = extra_overrides[k]
	var res: Dictionary = WorldBuilder.load_and_build_world("", ov)
	_assert_true(bool(res.get("ok", false)), "建立市政治理測試世界應成功：%s" % String(res.get("error", "")))
	return res.get("built", {})


func _suite_2_municipal_governance_and_separation() -> void:
	# 先驗證預設無 player_start 世界維持關閉（不改黃金既有行為）
	var default_res: Dictionary = WorldBuilder.load_and_build_world("", {"seed_override": TEST_SEED})
	_assert_true(bool(default_res.get("ok", false)), "建立無玩家標準世界應成功")
	var def_world: World = (default_res.get("built", {}) as Dictionary).get("world", null)
	_assert_true(def_world != null and not def_world.municipal_governance().enabled(), "未傳入 player_start 且未顯式啟用時 municipal_governance 須預設關閉")
	default_res.clear()
	def_world = null

	var fast_pp_cfg: Dictionary = _make_fast_port_projects_config()
	var built: Dictionary = _build_governed_world(TEST_SEED, {"port_projects_config": fast_pp_cfg})
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var led: Ledger = world.ledger()
	var ms: int = int(world.config()["money_scale"])
	var qs: int = int(world.config()["qty_scale"])
	_assert_true(world.municipal_governance().enabled(), "帶 player_start 開局應自動啟用市政治理")

	var rules: Dictionary = world.municipal_rules()
	var tiers: Array = rules["donation_tiers_taels"] as Array
	var tier_small: int = int(tiers[0])
	var tier_mid: int = int(tiers[1])
	var tier_large: int = int(tiers[2])
	var cw: Dictionary = rules["contribution_weights"]
	var mt_cfg: Dictionary = rules["monthly_tribute"]
	var me_cfg: Dictionary = rules["mayor_election"]
	var mp_cfg: Dictionary = rules["mayor_powers"]
	var pr_cfg: Dictionary = rules["prestige"]

	var tribute_floor_taels: int = int(mt_cfg["treasury_reserve_floor_taels"])
	var tribute_pct: int = int(mt_cfg["surplus_tribute_pct"])
	var tribute_interval: int = int(mt_cfg["interval_days"])
	var min_cand_pts: int = int(me_cfg["min_city_contribution_points"])
	var vacant_days: int = int(me_cfg["vacant_election_days"])
	var tax_cooldown_days: int = int(mp_cfg["tax_rate_cooldown_days"])
	var reserve_floor_taels: int = int(mp_cfg["port_project_post_fee_reserve_floor_taels"])
	var office_bonus: int = int(pr_cfg["mayor_office_bonus_points"])
	var proj_bonus: int = int(cw["mayor_project_completion_points"])

	var gr: Dictionary = world.execute_dev_grant_player_silver(p_acct, 3000000)
	_assert_true(bool(gr.get("ok", false)), "Suite 2 股東合規注資應成功")

	# 1) 捐輸守門檢查：無商棧阻擋、非法檔位阻擋、合法捐輸 PLAYER -> CITY_TREASURY 0 誤差
	var bad_no_wh: Dictionary = world.player_donate_to_city_treasury(p_acct, "yuegang", tier_small)
	_assert_true(not bool(bad_no_wh.get("ok", true)) and String(bad_no_wh.get("error", "")) == World.ERR_PREREQ, "無商棧之港口福州捐輸應被 PrerequisiteError 攔截")

	var bad_tier: Dictionary = world.player_donate_to_city_treasury(p_acct, "hongkong", tier_small + 123)
	_assert_true(not bool(bad_tier.get("ok", true)), "非法捐輸檔位必須被攔截")

	var hk_gov0: Dictionary = world.inspect_city_municipal_governance(p_acct, "hongkong")
	var hk_treas_before: int = int(hk_gov0.get("treasury_balance_raw", 0))
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var p_bal_before: int = led.balance_of(p_idx)
	var pr_before: Dictionary = world.inspect_player_prestige(p_acct)

	var don1: Dictionary = world.player_donate_to_city_treasury(p_acct, "hongkong", tier_small)
	_assert_true(bool(don1.get("ok", false)), "香港有商棧應成功捐輸 %d 兩：%s" % [tier_small, String(don1.get("message", ""))])
	_assert_eq_int(int(don1.get("treasury_balance_raw", 0)) - hk_treas_before, tier_small * ms, "捐輸後香港市政公庫餘額應精確增加")
	_assert_eq_int(p_bal_before - led.balance_of(p_idx), tier_small * ms, "捐輸後玩家庫銀應精確扣除")

	var exp_don1_pts: int = (tier_small / int(cw["per_donation_taels"])) * int(cw["donation_points"])
	var hk_gov1: Dictionary = world.inspect_city_municipal_governance(p_acct, "hongkong")
	_assert_eq_int(int((hk_gov1["player_contribution"] as Dictionary)["total_points"]), exp_don1_pts, "捐輸後香港市政貢獻點數應吻合權重設定")
	var pr_after1: Dictionary = world.inspect_player_prestige(p_acct)
	_assert_eq_int(
		int(pr_after1["total_points"]) - int(pr_before["total_points"]),
		exp_don1_pts * int(pr_cfg["per_contribution_point"]),
		"捐輸後玩家總聲望點數應精確增加"
	)
	_assert_redlines_zero(world, "Suite 2 首次捐輸後")

	# 2) 市長門檻檢查與真實散商競選（Day 1 香港與寧波同步參選，Day 7 雙港勝選）
	_assert_true(bool(world.player_establish_warehouse(p_acct, "ningbo").get("ok", false)), "寧波設立商棧應成功")
	var bad_cand_low: Dictionary = world.player_register_mayor_candidacy(p_acct, "ningbo")
	_assert_true(not bool(bad_cand_low.get("ok", true)) and String(bad_cand_low.get("error", "")) == World.ERR_PREREQ, "貢獻低於 %d 點時寧波登記參選必須被攔截" % min_cand_pts)

	_assert_true(bool(world.player_donate_to_city_treasury(p_acct, "hongkong", tier_mid).get("ok", false)), "香港再捐輸 20,000 兩應成功")
	var reg_hk: Dictionary = world.player_register_mayor_candidacy(p_acct, "hongkong")
	_assert_true(bool(reg_hk.get("ok", false)), "貢獻達標後香港登記參選市長應成功：%s" % String(reg_hk.get("message", "")))

	# 寧波僅捐 20,000 兩（確保 7 天後公庫仍低於 50,000 + 20,000 = 70,000 閘門以即場測試底線攔截）
	_assert_true(bool(world.player_donate_to_city_treasury(p_acct, "ningbo", tier_mid).get("ok", false)), "寧波捐輸 20,000 兩達參選門檻應成功")
	var reg_nb: Dictionary = world.player_register_mayor_candidacy(p_acct, "ningbo")
	_assert_true(bool(reg_nb.get("ok", false)), "寧波登記參選市長應成功：%s" % String(reg_nb.get("message", "")))

	var hk_won: bool = false
	var nb_won: bool = false
	for _d in range(vacant_days + 2):
		var dr: Dictionary = world.advance_day()
		_assert_true(bool(dr.get("ok", false)), "推進雙港市長競選日應成功")
		var st_d: Dictionary = dr.get("settlement", {}) as Dictionary
		for ev_v in (st_d.get("municipal_elections", []) as Array):
			var ev: Dictionary = ev_v
			var e_cid: String = String(ev.get("city_id", ""))
			if e_cid == "hongkong":
				hk_won = true
			elif e_cid == "ningbo":
				nb_won = true
		if world.get_city("hongkong").governor_account() != null and world.get_city("ningbo").governor_account() != null:
			break
	_assert_true(hk_won and nb_won, "等待 %d 天後香港與寧波市長選舉皆應揭曉" % vacant_days)

	var hk_sim = world.get_city("hongkong")
	var hk_gov_acct: Variant = hk_sim.governor_account()
	_assert_true(hk_gov_acct is Array and String((hk_gov_acct as Array)[0]) == String(p_acct[0]) and String((hk_gov_acct as Array)[1]) == String(p_acct[1]), "玩家高票勝出後須成為香港現任市長")
	var hk_gov_post_win: Dictionary = world.inspect_city_municipal_governance(p_acct, "hongkong")
	var nb_gov_post_win: Dictionary = world.inspect_city_municipal_governance(p_acct, "ningbo")
	_assert_true(bool(hk_gov_post_win.get("is_player_mayor", false)) and bool(nb_gov_post_win.get("is_player_mayor", false)), "玩家應同時就任香港與寧波市長")
	var pr_post_win: Dictionary = world.inspect_player_prestige(p_acct)
	_assert_true(int(pr_post_win["mayor_bonus_points"]) >= 2 * office_bonus, "雙港就任市長應立即獲得 %d 點在任官銜聲望加成" % (2 * office_bonus))
	_assert_redlines_zero(world, "Suite 2 勝選雙港市長後")

	# 3) 立即驗證寧波公庫 20,000 保留底線閘門（< 50,000 + 20,000 = 70,000 必被攔截）
	var med_quote0: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]
	var med_fee_raw: int = int(med_quote0["cash_fee_raw"])
	var build_days_req: int = int(med_quote0["build_days"])
	var nb_bal_low: int = int(nb_gov_post_win["treasury_balance_raw"])
	_assert_true(nb_bal_low < med_fee_raw + reserve_floor_taels * ms, "寧波僅捐 20,000 後公庫應低於 70,000 兩閘門")
	var blk_nb: Dictionary = world.mayor_start_port_project(p_acct, "ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)
	_assert_true(not bool(blk_nb.get("ok", true)) and String(blk_nb.get("error", "")) == World.ERR_INSUFFICIENT_FUNDS, "公庫低於規費+保留底線時 mayor_start_port_project 必須被 ERR_INSUFFICIENT_FUNDS 攔截")

	# 4) 市長特權 #1：動態調整貿易稅率 0%..5% 與 30 天冷卻驗證（0% 實測稅額）
	var bad_tax_nonmayor: Dictionary = world.mayor_set_city_trade_tax_rate(p_acct, "yuegang", 0)
	_assert_true(not bool(bad_tax_nonmayor.get("ok", true)) and String(bad_tax_nonmayor.get("error", "")) == World.ERR_PERMISSION, "非市長港口調稅應被拒絕")
	var bad_tax_oob: Dictionary = world.mayor_set_city_trade_tax_rate(p_acct, "hongkong", 6)
	_assert_true(not bool(bad_tax_oob.get("ok", true)), "超出 0%%..5%% 上限之稅率 6%% 應被拒絕")

	var set_tax0: Dictionary = world.mayor_set_city_trade_tax_rate(p_acct, "hongkong", 0)
	_assert_true(bool(set_tax0.get("ok", false)), "香港玩家市長核定 0%% 貿易稅率應成功：%s" % String(set_tax0.get("message", "")))
	_assert_eq_int(IntFrac.cmp(hk_sim.market().trade_tax_rate, IntFrac.make(0, PCT_DEN)), 0, "核定 0%% 後香港 market.trade_tax_rate 應立即歸零")

	var hk_buy0: Dictionary = world.player_buy_for_fleet(FLEET_PRIMARY, "tea" if hk_sim.market().max_buyable_quantity("tea") >= 1 * qs else "salt", 1 * qs)
	_assert_true(bool(hk_buy0.get("ok", false)), "香港 0%% 稅率實測購貨應成功")
	var tx_rcpt0: Dictionary = hk_buy0.get("receipt", {}) as Dictionary
	if not tx_rcpt0.is_empty():
		var q0: Dictionary = tx_rcpt0.get("quote", {}) as Dictionary
		_assert_eq_int(int(q0.get("tax_amount_raw", -1)), 0, "0%% 稅率實測市場買貨所繳貿易稅須為 0 raw")

	var bad_tax_cd: Dictionary = world.mayor_set_city_trade_tax_rate(p_acct, "hongkong", 5)
	_assert_true(not bool(bad_tax_cd.get("ok", true)) and String(bad_tax_cd.get("error", "")) == World.ERR_PREREQ, "調稅後 30 日冷卻期內再次調稅應被拒絕")
	var hk_tax_day: int = world.current_day()

	# 5) 市長特權 #2：公庫資金立項寧波工程 ＋ 公私分離禁私人免稅直投 ＋ 公開急單交貨竣工 (+500 貢獻)
	var req_mats: Dictionary = {}
	for mr0_v in (med_quote0.get("materials", []) as Array):
		var mr0: Dictionary = mr0_v
		req_mats[String(mr0["good_id"])] = int(mr0["required_raw"]) / qs
	_buy_missing_cargo_at_current_port(world, FLEET_PRIMARY, req_mats)

	for _dn in range(2):
		_assert_true(bool(world.player_donate_to_city_treasury(p_acct, "ningbo", tier_large).get("ok", false)), "補足寧波公庫經費應成功")

	_assert_true(_sail_world_fleet_to(world, FLEET_PRIMARY, "ningbo"), "船隊航往寧波交付公開急單應成功")
	_buy_missing_cargo_at_current_port(world, FLEET_PRIMARY, req_mats)
	var fl_nb: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_PRIMARY)
	for mg_chk in req_mats:
		if fl_nb.cargo_hold.quantity_of(String(mg_chk)) < int(req_mats[mg_chk]) * qs:
			if _sail_world_fleet_to(world, FLEET_PRIMARY, "yuegang"):
				_buy_missing_cargo_at_current_port(world, FLEET_PRIMARY, req_mats)
				_sail_world_fleet_to(world, FLEET_PRIMARY, "ningbo")
			break

	var nb_wh = world.get_player_warehouse("ningbo", PLAYER_ID)
	_assert_true(nb_wh != null and fl_nb.cargo_hold.quantity_of("timber") >= 1 * qs, "船艙靠泊寧波時須持有至少 1 件木材以測公私分離直投禁令")
	if nb_wh != null and fl_nb.cargo_hold.quantity_of("timber") >= 1 * qs:
		world.player_unload_to_warehouse(FLEET_PRIMARY, "timber", 1 * qs)

	var nb_proj_res: Dictionary = world.mayor_start_port_project(p_acct, "ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)
	_assert_true(bool(nb_proj_res.get("ok", false)), "資金充足時寧波市長代公庫啟動小→中船廠工程應成功：%s" % String(nb_proj_res.get("message", "")))
	var nb_proj: Dictionary = nb_proj_res.get("project", {}) as Dictionary
	var nb_pid: String = String(nb_proj.get("project_id", ""))
	var nb_sponsor: Array = nb_proj.get("sponsor_account", []) as Array
	_assert_eq_str(String(nb_sponsor[0]), Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY], "公庫工程出資主體必須為 city_treasury")
	_assert_eq_str(String(nb_sponsor[1]), "ningbo", "公庫工程出資實體必須為 ningbo")
	_assert_redlines_zero(world, "Suite 2 公庫立項寧波工程後")

	var blk_fl_sup: Dictionary = world.supply_port_project_from_fleet(FLEET_PRIMARY, nb_pid, "timber", 1 * qs)
	_assert_true(not bool(blk_fl_sup.get("ok", true)) and String(blk_fl_sup.get("error", "")) == PortProjects.ERR_PERMISSION, "公私分離規定：公庫工程必須拒絕私人船艙免稅直投")
	var blk_wh_sup: Dictionary = world.supply_port_project_from_warehouse(p_acct, nb_pid, "timber", 1 * qs)
	_assert_true(not bool(blk_wh_sup.get("ok", true)) and String(blk_wh_sup.get("error", "")) == PortProjects.ERR_PERMISSION, "公私分離規定：公庫工程必須拒絕私人商棧免稅直投")

	if nb_wh != null and nb_wh.quantity_of("timber") >= 1 * qs:
		world.player_load_from_warehouse(FLEET_PRIMARY, "timber", 1 * qs)

	var cur_q: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]
	for mr_v in (cur_q.get("materials", []) as Array):
		var mr: Dictionary = mr_v
		var rem_r: int = int(mr.get("remaining_raw", 0))
		if rem_r > 0:
			var gid: String = String(mr["good_id"])
			var bo_id: String = String(mr["buy_order_id"])
			var carry_r: int = fl_nb.cargo_hold.quantity_of(gid)
			var d_qty: int = mini(carry_r, rem_r)
			_assert_eq_int(d_qty, rem_r, "靠泊寧波時船艙應備齊 %s 所需 %d raw" % [gid, rem_r])
			if d_qty > 0:
				var dr_pub: Dictionary = world.deliver_fleet_to_port_buy_order(FLEET_PRIMARY, bo_id, d_qty)
				_assert_true(bool(dr_pub.get("ok", false)), "公開市場急單交單(%s)應成功：%s" % [gid, String(dr_pub.get("error", ""))])
	_assert_redlines_zero(world, "Suite 2 公開急單全額交貨後")

	var q_after_mat: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]
	_assert_eq_str(String(q_after_mat.get("status", "")), PortProjects.STATUS_BUILDING, "公開急單料齊後公庫工程應轉入施工期")

	var nb_pts_pre_comp: int = int((world.inspect_city_municipal_governance(p_acct, "ningbo")["player_contribution"] as Dictionary)["total_points"])
	for _bd in range(build_days_req + 2):
		var dr_b: Dictionary = world.advance_day()
		_assert_true(bool(dr_b.get("ok", false)), "推進等待公庫工程竣工應成功")
		var chk_p: Dictionary = world.quote_port_project("ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]
		if String(chk_p.get("status", "")) == PortProjects.STATUS_COMPLETED:
			break
	_assert_eq_str(String(world.quote_port_project("ningbo", PortProjects.TYPE_SHIPYARD_TO_MEDIUM)["quote"]["status"]), PortProjects.STATUS_COMPLETED, "寧波小→中工程應按期竣工")
	var nb_pts_post_comp: int = int((world.inspect_city_municipal_governance(p_acct, "ningbo")["player_contribution"] as Dictionary)["total_points"])
	_assert_true(nb_pts_post_comp - nb_pts_pre_comp >= proj_bonus, "在任玩家市長促成工程竣工應至少獲得 +%d 點貢獻加成（實際 +%d）" % [proj_bonus, nb_pts_post_comp - nb_pts_pre_comp])
	_assert_redlines_zero(world, "Suite 2 公庫工程竣工後")

	_assert_true(_sail_world_fleet_to(world, FLEET_PRIMARY, "hongkong"), "公庫工程驗收後船隊返抵香港應成功")

	# 6) 推進至第 29 天結束，查驗真實散商排行榜與競爭參選，並迎戰第 30 天自動盈餘上貢（零私人貢獻）
	while world.current_day() < tribute_interval - 1:
		_assert_true(bool(world.advance_day().get("ok", false)), "推進至第 29 天結束應成功")
	_assert_eq_int(world.current_day(), tribute_interval - 1, "應精確停在第 30 天結算前夕（_current_day == 29）")

	var saw_real_trader_lb: bool = false
	var comp_port: String = ""
	var comp_trader_pts: int = 0
	for cid_v in world.list_city_ids():
		var cid: String = String(cid_v)
		if cid == "hongkong" or cid == "ningbo":
			continue
		var gd: Dictionary = world.inspect_city_municipal_governance(p_acct, cid)
		var lb: Array = gd.get("leaderboard", []) as Array
		if lb.is_empty():
			continue
		var top_row: Dictionary = lb[0] as Dictionary
		var top_acct: Array = top_row.get("account", []) as Array
		if top_acct.size() == 2 and String(top_acct[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
			var tp: int = int(top_row.get("total_points", 0))
			if tp > 0:
				saw_real_trader_lb = true
			if tp > min_cand_pts and comp_port.is_empty():
				comp_port = cid
				comp_trader_pts = tp
	_assert_true(saw_real_trader_lb, "全圖港口市政排行榜必須反映真實散商 TRADER 納稅貢獻")

	if not comp_port.is_empty():
		_assert_true(bool(world.player_establish_warehouse(p_acct, comp_port).get("ok", false)), "競爭港 %s 開設商棧應成功" % comp_port)
		_assert_true(bool(world.player_donate_to_city_treasury(p_acct, comp_port, tier_mid).get("ok", false)), "競爭港捐輸 %d 兩應成功" % tier_mid)
		var p_cp_now: int = int((world.inspect_city_municipal_governance(p_acct, comp_port)["player_contribution"] as Dictionary)["total_points"])
		if p_cp_now < comp_trader_pts:
			_assert_true(bool(world.player_register_mayor_candidacy(p_acct, comp_port).get("ok", false)), "低分挑戰散商港 %s 登記參選應成功" % comp_port)

	if int(world.inspect_city_municipal_governance(p_acct, "hongkong")["treasury_balance_raw"]) <= (tribute_floor_taels + 30000) * ms:
		_assert_true(bool(world.player_donate_to_city_treasury(p_acct, "hongkong", tier_large).get("ok", false)), "補捐 50,000 兩以確保香港觸發月度盈餘上貢")

	var hk_gov_pre_t: Dictionary = world.inspect_city_municipal_governance(p_acct, "hongkong")
	var pre_t_hk_contrib: int = int((hk_gov_pre_t["player_contribution"] as Dictionary)["total_points"])
	var pre_t_player_prestige: int = int(world.inspect_player_prestige(p_acct)["total_points"])
	var hk_gov_ref: Array = hk_sim.gov_account()
	var hk_gov_idx: int = led.find_account(Ledger.AccountType.GOV, String(hk_gov_ref[1]))
	var gov_bal_pre_t: int = led.balance_of(hk_gov_idx)

	var d30_res: Dictionary = world.advance_day()
	_assert_true(bool(d30_res.get("ok", false)), "推進第 30 天月度上貢日結應成功")
	var st30: Dictionary = d30_res.get("settlement", {}) as Dictionary
	var tribs_30: Array = st30.get("municipal_tributes", []) as Array
	_assert_true(not tribs_30.is_empty(), "第 30 天日結應觸發公庫超額盈餘自動上貢")
	var hk_trib_rec: Dictionary = {}
	var sum_to_hk_gov: int = 0
	for tr_v in tribs_30:
		var tr: Dictionary = tr_v
		if String(tr.get("gov_id", "")) == String(hk_gov_ref[1]):
			sum_to_hk_gov += int(tr.get("tribute_raw", 0))
		if String(tr.get("city_id", "")) == "hongkong":
			hk_trib_rec = tr
	_assert_true(not hk_trib_rec.is_empty(), "香港第 30 天應產生上貢紀錄")
	if not hk_trib_rec.is_empty():
		var tb: int = int(hk_trib_rec["treasury_before_raw"])
		var expected_t: int = Int128Math.mul_div_floor(tb - tribute_floor_taels * ms, tribute_pct, PCT_DEN)
		_assert_eq_int(int(hk_trib_rec["tribute_raw"]), expected_t, "香港上貢金額須等於超額部分 %d%%" % tribute_pct)
		_assert_eq_int(tb - int(hk_trib_rec["treasury_after_raw"]), expected_t, "香港公庫扣款須與上貢金額吻合")
	_assert_eq_int(led.balance_of(hk_gov_idx) - gov_bal_pre_t, sum_to_hk_gov, "政權 GOV 錢包淨增額須精確等於各屬港上貢總和")

	var hk_gov_post_t: Dictionary = world.inspect_city_municipal_governance(p_acct, "hongkong")
	_assert_eq_int(int((hk_gov_post_t["player_contribution"] as Dictionary)["total_points"]), pre_t_hk_contrib, "月度自動上貢不得增加任何玩家市政貢獻點數")
	_assert_eq_int(int(world.inspect_player_prestige(p_acct)["total_points"]), pre_t_player_prestige, "月度自動上貢不得增加任何玩家私人總聲望")
	_assert_redlines_zero(world, "Suite 2 第 30 天自動盈餘上貢後")

	# 7) 推進至第 37 天調稅冷卻期滿（同步核對散商競選結果與 5% 動態稅率生效）
	var comp_outcome: Dictionary = {}
	while world.current_day() < hk_tax_day + tax_cooldown_days:
		var dr_cd: Dictionary = world.advance_day()
		_assert_true(bool(dr_cd.get("ok", false)), "推進等待調稅冷卻期滿應成功")
		var st_cd: Dictionary = dr_cd.get("settlement", {}) as Dictionary
		if not comp_port.is_empty():
			for ev_v in (st_cd.get("municipal_elections", []) as Array):
				var ev: Dictionary = ev_v
				if String(ev.get("city_id", "")) == comp_port:
					comp_outcome = ev
	if not comp_port.is_empty() and not comp_outcome.is_empty():
		var win_acct: Array = comp_outcome.get("winner_account", []) as Array
		_assert_eq_str(String(win_acct[0]), Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], "散商累積貢獻高於玩家時選舉應由真實 TRADER 勝出")
		_assert_true(not bool(world.inspect_city_municipal_governance(p_acct, comp_port).get("is_player_mayor", true)), "敗選港玩家不得就任市長")

	_assert_eq_int(int(world.inspect_city_municipal_governance(p_acct, "hongkong")["tax_cooldown_remaining_days"]), 0, "滿 30 天後剩餘冷卻天數須歸零")
	var set_tax5: Dictionary = world.mayor_set_city_trade_tax_rate(p_acct, "hongkong", 5)
	_assert_true(bool(set_tax5.get("ok", false)), "冷卻期滿後市長調整稅率至 5%% 應成功：%s" % String(set_tax5.get("message", "")))
	_assert_eq_int(IntFrac.cmp(hk_sim.market().trade_tax_rate, IntFrac.make(5, PCT_DEN)), 0, "核定 5%% 後香港 market.trade_tax_rate 應立即更新為 5%%")
	var hk_buy5: Dictionary = world.player_buy_for_fleet(FLEET_PRIMARY, "tea" if hk_sim.market().max_buyable_quantity("tea") >= 1 * qs else "salt", 1 * qs)
	_assert_true(bool(hk_buy5.get("ok", false)), "5%% 稅率實測買貨應成功")
	var tx_rcpt5: Dictionary = hk_buy5.get("receipt", {}) as Dictionary
	if not tx_rcpt5.is_empty():
		var q5: Dictionary = tx_rcpt5.get("quote", {}) as Dictionary
		_assert_true(int(q5.get("tax_amount_raw", 0)) > 0, "5%% 稅率實測市場買貨應產生正數貿易稅")
	_assert_redlines_zero(world, "Suite 2 市長動態調稅與全閉環後")
	built.clear()
	world = null
	print("[G7C-Batch1] Suite 2 passed")


# ================================================================
# Suite 3：盤中存讀檔 15 天 0 raw 對照 ＋ 剝除 M7-3 欄位之 v1 相容驗證
# ================================================================
func _suite_3_midday_save_parity_and_v1_compat() -> void:
	var built_orig: Dictionary = _build_governed_world(TEST_SEED)
	if built_orig.is_empty():
		return
	var w_orig: World = built_orig["world"]
	var p_acct: Array = built_orig["player_account"]
	var rules: Dictionary = w_orig.municipal_rules()
	var tiers: Array = rules["donation_tiers_taels"] as Array
	var vacant_days: int = int((rules["mayor_election"] as Dictionary)["vacant_election_days"])

	w_orig.execute_dev_grant_player_silver(p_acct, 1000000)
	_assert_true(bool(w_orig.player_donate_to_city_treasury(p_acct, "hongkong", int(tiers[2])).get("ok", false)), "Suite 3 香港捐輸應成功")
	_assert_true(bool(w_orig.player_register_mayor_candidacy(p_acct, "hongkong").get("ok", false)), "Suite 3 香港參選應成功")
	for _d in range(vacant_days + 1):
		w_orig.advance_day()
		if w_orig.get_city("hongkong").governor_account() != null:
			break
	_assert_true(bool(w_orig.mayor_set_city_trade_tax_rate(p_acct, "hongkong", 1).get("ok", false)), "Suite 3 香港調稅 1%% 建立冷卻狀態應成功")

	# 另設寧波商棧＋捐輸＋參選使其於 Day 22 盤中處於「競選進行中」
	_assert_true(bool(w_orig.player_establish_warehouse(p_acct, "ningbo").get("ok", false)), "Suite 3 寧波開棧應成功")
	_assert_true(bool(w_orig.player_donate_to_city_treasury(p_acct, "ningbo", int(tiers[2])).get("ok", false)), "Suite 3 寧波捐輸應成功")

	# 推進至 Day 22 開始前夕（_current_day == SUITE3_TARGET_DAY_IDX - 1 == 21），於第 17 天登記寧波參選讓其保留待決選狀態進 Day 22
	while w_orig.current_day() < SUITE3_TARGET_DAY_IDX - 1:
		if w_orig.current_day() == SUITE3_TARGET_DAY_IDX - 4:
			w_orig.player_register_mayor_candidacy(p_acct, "ningbo")
		_assert_true(bool(w_orig.advance_day().get("ok", false)), "Suite 3 推進至 Day 22 前夕應成功")

	# 進入 Day 22 第 13 個 tick（盤中存檔）
	for _t in range(SUITE3_MIDDAY_TICK):
		_assert_true(bool(w_orig.advance_tick().get("ok", false)), "Suite 3 推進至 Day 22 Tick 13 應成功")
	_assert_eq_int(w_orig.current_day(), SUITE3_TARGET_DAY_IDX - 1, "盤中存檔時應位於 Day 22（_current_day==21）")
	_assert_eq_int(w_orig.current_tick() % TICKS_PER_DAY, SUITE3_MIDDAY_TICK, "盤中存檔時當日已推進 tick 數應為 13")
	_assert_redlines_zero(w_orig, "Suite 3 Day 22 Tick 13 存檔前")

	var exp_res: Dictionary = WorldSave.export_world_save(built_orig, {
		"save_label": "G7C盤中對照",
		"seed": TEST_SEED,
		"saved_unix_sec": TEST_SAVE_UNIX,
	}, {}, "")
	_assert_true(bool(exp_res.get("ok", false)), "Suite 3 匯出完整存檔應成功：%s" % String(exp_res.get("error", "")))
	if not bool(exp_res.get("ok", false)):
		return

	var json_text: String = String(exp_res["json_text"])
	var load_res: Dictionary = WorldSave.load_world_from_json(json_text, "")
	_assert_true(bool(load_res.get("ok", false)), "Suite 3 讀回存檔應成功：%s" % String(load_res.get("error", "")))
	if not bool(load_res.get("ok", false)):
		return
	var built_rest: Dictionary = load_res["built"] as Dictionary
	var w_rest: World = built_rest["world"]

	var snap_o0: Dictionary = WorldSave.encode_value(w_orig.export_save_state())
	var snap_r0: Dictionary = WorldSave.encode_value(w_rest.export_save_state())
	_assert_eq_str(
		String(StrictJson.stringify(snap_r0["value"]).get("text", "")),
		String(StrictJson.stringify(snap_o0["value"]).get("text", "")),
		"剛讀回時兩世界完整狀態編碼須 100%% 一致"
	)

	# 先補齊 Day 22 剩餘 tick，再同步續跑 15 天（跨過寧波選舉揭曉＋第 30 天自動盈餘上貢＋調稅冷卻推進）
	var rem_ticks: int = TICKS_PER_DAY - SUITE3_MIDDAY_TICK
	for _rt in range(rem_ticks):
		_assert_true(bool(w_orig.advance_tick().get("ok", false)), "原世界補齊 Day 22 剩餘 tick 應成功")
		_assert_true(bool(w_rest.advance_tick().get("ok", false)), "讀檔世界補齊 Day 22 剩餘 tick 應成功")

	for _pd in range(SUITE3_PARITY_DAYS):
		var dro: Dictionary = w_orig.advance_day()
		var drr: Dictionary = w_rest.advance_day()
		_assert_true(bool(dro.get("ok", false)) and bool(drr.get("ok", false)), "雙世界同步續跑 15 天應皆成功")

	var snap_o1: Dictionary = WorldSave.encode_value(w_orig.export_save_state())
	var snap_r1: Dictionary = WorldSave.encode_value(w_rest.export_save_state())
	_assert_eq_str(
		String(StrictJson.stringify(snap_r1["value"]).get("text", "")),
		String(StrictJson.stringify(snap_o1["value"]).get("text", "")),
		"跨 Day 30 上貢續跑 15 天後兩世界全部狀態須 0 raw 精確一致"
	)
	_assert_eq_str(
		String(StrictJson.stringify(WorldSave.encode_value(w_rest.municipal_governance().export_save_state())["value"]).get("text", "")),
		String(StrictJson.stringify(WorldSave.encode_value(w_orig.municipal_governance().export_save_state())["value"]).get("text", "")),
		"續跑 15 天後兩世界 municipal_governance 狀態須 100%% 一致"
	)
	for cid_chk in ["hongkong", "ningbo"]:
		_assert_eq_int(
			IntFrac.cmp(w_rest.get_city(cid_chk).market().trade_tax_rate, w_orig.get_city(cid_chk).market().trade_tax_rate),
			0,
			"%s 讀檔續跑後貿易稅率須與原世界一致" % cid_chk
		)
	_assert_redlines_zero(w_orig, "Suite 3 原世界續跑 15 天")
	_assert_redlines_zero(w_rest, "Suite 3 讀檔世界續跑 15 天")

	# 剝除 M7-3 新欄位模擬舊版 v1 存檔，驗證向後相容載入與續跑 2 天 0 raw
	var v1_dict: Dictionary = (exp_res["save_dict"] as Dictionary).duplicate(true)
	var ws_v1: Dictionary = v1_dict["world_state"] as Dictionary
	ws_v1.erase("municipal_governance")
	if ws_v1.has("cities") and (ws_v1["cities"] is Dictionary):
		var c_map: Dictionary = ws_v1["cities"] as Dictionary
		for cid_v in c_map:
			var cst: Dictionary = c_map[cid_v] as Dictionary
			cst.erase("governor_account")
			cst.erase("trade_tax_rate")
	var v1_res: Dictionary = WorldSave.load_world_from_save_dict(v1_dict, "")
	_assert_true(bool(v1_res.get("ok", false)), "剝除 M7-3 新欄位之 v1 舊存檔必須能向後相容載入：%s" % String(v1_res.get("error", "")))
	if bool(v1_res.get("ok", false)):
		var w_v1: World = (v1_res["built"] as Dictionary)["world"]
		_assert_redlines_zero(w_v1, "Suite 3 v1 舊存檔剛載入")
		for _vd in range(SUITE3_V1_EXTRA_DAYS):
			_assert_true(bool(w_v1.advance_day().get("ok", false)), "Suite 3 v1 舊存檔續跑 %d 天應成功" % SUITE3_V1_EXTRA_DAYS)
		_assert_redlines_zero(w_v1, "Suite 3 v1 舊存檔續跑後")

	print("[G7C-Batch1] Suite 3 passed")


func _finish_and_quit() -> void:
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()
	var gdir: String = ProjectSettings.globalize_path(TEST_SAVE_DIR)
	_assert_true(not DirAccess.dir_exists_absolute(gdir), "測試結束後隔離存檔目錄應已清除：%s" % gdir)
	UiRegistry.set_save_dir_override("")
	UiRegistry.clear()
	await process_frame
	await process_frame

	if _failures.size() > 0:
		printerr("[G7C-Batch1-Test] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] M7-3 Batch 1（六大面板跨 tick 原地更新與首擊防吞點擊、市政捐輸、30 日自動盈餘上貢零私利、散商競選、市長動態調稅與公庫工程公私分離、盤中 15 日 0 raw 對照與 v1 相容）全數通過")
	quit(0)
