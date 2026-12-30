extends SceneTree
## G39-W1A 雙核 AI 難度三檔重調無頭冒煙測試。
## 涵蓋工單 §4.4 全部驗收項：
##   1. 三檔參數載入正確（port_dwell、max_goods_per_dispatch、initial_fleet_review_min_day_min/max、max_fleets == 20、max_tramp_fleets == 1/2/3）
##   2. FNV-1a 首輪造船審查確定性雜湊與 Python 逐位元一致
##   3. relaxed 單次出航實際裝載貨種數 <= 2、standard <= 4（且官督漕船不受限）
##   4. standard 前 29 天民商 AI 不下單造新船，且第 30–45 天依確定性天數錯開啟動
##   5. WorldSave 存讀檔前後行為完全一致

const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const RivalFleetEvolver = preload("res://core/shipping/rival_fleet_evolver.gd")
const RivalTycoonDirector = preload("res://core/shipping/rival_tycoon_director.gd")

const TEST_SEED: int = 42

var _bundle: Dictionary = {}
var _failures: int = 0
var _checks: int = 0


func _initialize() -> void:
	call_deferred("_run_all")


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures += 1
		push_error("FAIL: %s" % msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	_checks += 1
	if actual != expected:
		_failures += 1
		push_error("FAIL: %s (got=%s, expected=%s)" % [msg, str(actual), str(expected)])


func _ensure_bundle() -> bool:
	if _bundle.is_empty():
		var loaded: Dictionary = WorldDataLoader.load_world_data()
		_assert_true(bool(loaded.get("ok", false)), "WorldDataLoader.load_world_data ok")
		if not bool(loaded.get("ok", false)):
			return false
		_bundle = loaded["bundle"] as Dictionary
	return true


func _build_world(preset: String, rival_count: int = 6, starting_preset: String = "wealthy") -> Dictionary:
	var overrides: Dictionary = {
		"seed_override": TEST_SEED,
		"rival_count": rival_count,
		"rival_starting_preset_id": starting_preset,
		"rival_difficulty_preset": preset,
	}
	var res: Dictionary = WorldBuilder.build_world_from_data(_bundle, overrides)
	_assert_true(bool(res.get("ok", false)), "WorldBuilder ok (%s): %s" % [preset, str(res.get("error", ""))])
	return res["built"] as Dictionary


func _fund_trader(w: Variant, trader_id: String, silver: int) -> void:
	var led: Ledger = w.ledger()
	var wcfg: Dictionary = w.config()
	var money_scale: int = int(wcfg["money_scale"])
	var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, trader_id)
	if acct_idx >= 0:
		var tid: int = led.transfer(
			int(w.active_round_index()),
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.RENT,
				Ledger.MARS_POOL_INDEX,
				acct_idx,
				silver * money_scale,
				Ledger.ExpenseNature.PASSIVE,
				"g39_w1a_fund:%s" % trader_id
			)
		)
		_assert_true(tid >= 0, "_fund_trader ok for %s" % trader_id)
		w.accounting_engine().record_non_operating_transfer(
			[Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID],
			[Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], trader_id],
			silver * money_scale
		)


func _test_1_profiles_loaded() -> void:
	var expected: Dictionary = {
		"relaxed": [36, 48, 1, 120, 150, 20, 20, 1],
		"standard": [58, 70, 2, 75, 95, 20, 20, 2],
		"cutthroat": [8, 14, 4, 25, 35, 20, 20, 3],
	}
	for pid_v in expected:
		var pid: String = String(pid_v)
		var exp: Array = expected[pid_v] as Array
		var built: Dictionary = _build_world(pid, 4, "humble")
		var w: Variant = built["world"]
		var rfe: Object = w.rival_fleet_evolver()
		var rdir: Object = w.rival_tycoon_director()
		_assert_true(rfe != null, "%s: rival_fleet_evolver exists" % pid)
		_assert_true(rdir != null, "%s: rival_tycoon_director exists" % pid)
		if rfe == null or rdir == null:
			continue
		var tf: Dictionary = rfe.call("resolved_trade_fleet_profile") as Dictionary
		_assert_eq(int(tf.get("port_dwell_min_ticks", -1)), int(exp[0]), "%s port_dwell_min_ticks" % pid)
		_assert_eq(int(tf.get("port_dwell_max_ticks", -1)), int(exp[1]), "%s port_dwell_max_ticks" % pid)
		_assert_eq(int(rfe.call("get_max_goods_per_dispatch")), int(exp[2]), "%s rfe get_max_goods_per_dispatch" % pid)
		_assert_eq(int(rdir.call("get_max_goods_per_dispatch")), int(exp[2]), "%s rdir get_max_goods_per_dispatch" % pid)
		var ir_rfe: Array = rfe.call("get_initial_fleet_review_day_range") as Array
		var ir_dir: Array = rdir.call("get_initial_fleet_review_day_range") as Array
		_assert_eq(ir_rfe, [int(exp[3]), int(exp[4])], "%s rfe init review range" % pid)
		_assert_eq(ir_dir, [int(exp[3]), int(exp[4])], "%s rdir init review range" % pid)
		_assert_eq(int(tf.get("max_fleets_general", -1)), int(exp[5]), "%s max_fleets_general" % pid)
		_assert_eq(int(tf.get("max_fleets_wealthy", -1)), int(exp[6]), "%s max_fleets_wealthy" % pid)
		_assert_eq(int(tf.get("max_tramp_fleets", -1)), int(exp[7]), "%s max_tramp_fleets" % pid)


func _test_2_fnv1a_initial_review_parity_vectors() -> void:
	var vectors: Array = [
		[42, "trader_east", 30, 45, 34],
		[42, "trader_west", 30, 45, 36],
		[20260401, "rival_he", 80, 120, 86],
		[7, "ming_海商_1", 10, 20, 19],
		[999, "rival_alpha", 30, 30, 30],
		[999, "rival_alpha", 0, 0, 0],
	]
	for vec_v in vectors:
		var vec: Array = vec_v as Array
		var v1: int = RivalFleetEvolver.compute_deterministic_initial_review_day(
			int(vec[0]), String(vec[1]), int(vec[2]), int(vec[3]))
		var v2: int = RivalFleetEvolver.compute_deterministic_initial_review_day(
			int(vec[0]), String(vec[1]), int(vec[2]), int(vec[3]))
		_assert_eq(v1, v2, "compute_deterministic_initial_review_day deterministic")
		_assert_eq(v1, int(vec[4]), "compute_deterministic_initial_review_day matches Python vector: %s" % str(vec))


func _test_3_tramp_cargo_goods_cap() -> void:
	for pair in [["relaxed", 1], ["standard", 2]]:
		var preset: String = String(pair[0])
		var cap: int = int(pair[1])
		var built: Dictionary = _build_world(preset, 6, "wealthy")
		var w: Variant = built["world"]
		var rfe: Object = w.rival_fleet_evolver()
		var rival_map: Dictionary = {}
		for rid in rfe.call("active_rival_ids"):
			rival_map[String(rid)] = true
		var prev_qty_by_fleet: Dictionary = {}
		var first_sail_seen: Dictionary = {}
		var max_new_goods: int = 0
		for _d in range(15):
			# 記錄日初前各隊在艙快照，逐 tick 比對每次補貨新増貨種數 <= cap
			for _h in range(24):
				for fl_pre in w.fleet_registry().list_fleets():
					var oid_pre: String = String(fl_pre.owner_account_ref[1])
					if not rival_map.has(oid_pre):
						continue
					var snap: Dictionary = {}
					for gid_p in fl_pre.cargo_hold.list_active_goods():
						snap[String(gid_p)] = fl_pre.cargo_hold.quantity_of(String(gid_p))
					prev_qty_by_fleet[fl_pre.fleet_id] = snap
				w.advance_tick()
				for fl in w.fleet_registry().list_fleets():
					var oid: String = String(fl.owner_account_ref[1])
					if not rival_map.has(oid):
						continue
					if w.has_method("has_active_auto_route") and bool(w.has_active_auto_route(fl)):
						continue
					var active: PackedStringArray = fl.cargo_hold.list_active_goods()
					var prev_snap: Dictionary = prev_qty_by_fleet.get(fl.fleet_id, {}) as Dictionary
					var added_cnt: int = 0
					for gid_v in active:
						var gid_s: String = String(gid_v)
						var cur_q: int = fl.cargo_hold.quantity_of(gid_s)
						if cur_q > int(prev_snap.get(gid_s, 0)):
							added_cnt += 1
					if added_cnt > 0:
						if added_cnt > max_new_goods:
							max_new_goods = added_cnt
						_assert_true(
							added_cnt <= cap,
							"%s fleet %s bought %d new goods in one dispatch > cap %d" % [preset, fl.fleet_id, added_cnt, cap]
						)
					if not first_sail_seen.has(fl.fleet_id) and active.size() > 0:
						first_sail_seen[fl.fleet_id] = true
						_assert_true(
							active.size() <= cap,
							"%s first voyage %s loaded %d goods > cap %d (%s)" % [preset, fl.fleet_id, active.size(), cap, str(active)]
						)
		_assert_true(max_new_goods >= 1, "%s expected at least one rival cargo purchase" % preset)
		_assert_true(first_sail_seen.size() >= 1, "%s expected at least one rival first voyage" % preset)


func _test_4_and_5_initial_review_buffer_and_saveload() -> void:
	var built: Dictionary = _build_world("standard", 6, "wealthy")
	var w: Variant = built["world"]
	var rfe: Object = w.rival_fleet_evolver()
	for tid_v in rfe.call("active_rival_ids"):
		_fund_trader(w, String(tid_v), 300000)

	var init_days: Dictionary = {}
	for tid_v in rfe.call("active_rival_ids"):
		var tid: String = String(tid_v)
		var iday: int = RivalFleetEvolver.compute_deterministic_initial_review_day(w.world_seed(), tid, 75, 95)
		_assert_true(iday >= 75 and iday <= 95, "standard init day in [75, 95]: %s -> %d" % [tid, iday])
		init_days[iday] = true
	_assert_true(init_days.size() > 1, "standard rivals should stagger across multiple days in 75..95")

	for day in range(0, 75):
		rfe.call("on_day_end", w, day, day * 24)
		var tel: Dictionary = rfe.call("telemetry") as Dictionary
		_assert_eq(
			int(tel.get("track_a_orders", 0)) + int(tel.get("track_b_orders", 0)),
			0,
			"standard day %d must place 0 rival shipbuilding orders" % day
		)

	var save_meta: Dictionary = {
		"seed": TEST_SEED,
		"rival_count": 6,
		"rival_starting_preset_id": "wealthy",
		"rival_difficulty_preset": "standard",
	}
	var save_res: Dictionary = WorldSave.export_world_save(built, save_meta)
	_assert_true(bool(save_res.get("ok", false)), "WorldSave.export_world_save ok")
	var loaded_fork: Dictionary = WorldSave.load_world_from_save_dict(save_res.get("save_dict", {}) as Dictionary)
	_assert_true(bool(loaded_fork.get("ok", false)), "WorldSave.load_world_from_save_dict ok")
	if not bool(loaded_fork.get("ok", false)):
		return
	var w2: Variant = (loaded_fork["built"] as Dictionary)["world"]
	var rfe2: Object = w2.rival_fleet_evolver()

	var total_orders_1: int = 0
	var total_orders_2: int = 0
	for day in range(75, 96):
		rfe.call("on_day_end", w, day, day * 24)
		rfe2.call("on_day_end", w2, day, day * 24)
		var t1: Dictionary = rfe.call("telemetry") as Dictionary
		var t2: Dictionary = rfe2.call("telemetry") as Dictionary
		total_orders_1 = int(t1.get("track_a_orders", 0)) + int(t1.get("track_b_orders", 0))
		total_orders_2 = int(t2.get("track_a_orders", 0)) + int(t2.get("track_b_orders", 0))
		_assert_eq(total_orders_1, total_orders_2, "save/load order count parity at day %d" % day)

	_assert_true(total_orders_1 > 0, "standard rivals should begin shipbuilding in days 75..95")
	_assert_eq(rfe.call("to_save_dict"), rfe2.call("to_save_dict"), "save/load RivalFleetEvolver state identical")


func _run_all() -> void:
	if _ensure_bundle():
		_test_1_profiles_loaded()
		_test_2_fnv1a_initial_review_parity_vectors()
		_test_3_tramp_cargo_goods_cap()
		_test_4_and_5_initial_review_buffer_and_saveload()
	print("[G39-W1A] checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
