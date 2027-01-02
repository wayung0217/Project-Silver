extends SceneTree
## G41-P1 開發者平衡記錄儀 v3 無頭煙霧與決定性測試：
## 1. 30 日模擬（含相同玩家買賣與操作序列）OFF vs ON 世界雜湊（SHA-256）100% 一致（0-diff）。
## 2. 驗證輸出 .jsonl 含 schema_version=3、world_baseline、city_economy_snapshot (>=6)、
##    shipping_capacity_audit (>=3)、period_benchmark (>=3)、player_trade、player_action、
##    monthly_silver_audit (Day 30 discrepancy_raw==0)。
## 3. 全檔每行通過 StrictJson.parse 且遞迴檢查零 TYPE_FLOAT。
## 4. 量測並印出 overhead_ms_per_day 與輸出檔案大小（KB）。

const GameSession = preload("res://ui/services/game_session.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")

const AutoRoute = preload("res://core/shipping/auto_route.gd")

const TEST_SEED: int = 20261230
const TEST_RIVALS: int = 8
const TEST_DIFF: String = "standard"
const SIM_DAYS: int = 30
const DEFAULT_LOG_PATH: String = "/tmp/g41_telemetry_v3_30d.jsonl"

var _passed: int = 0
var _failed: int = 0
var _started: bool = false


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s" % msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	if got == want:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (got=%d, want=%d)" % [msg, got, want])


func _has_float_recursive(val: Variant) -> bool:
	var t: int = typeof(val)
	if t == TYPE_FLOAT:
		return true
	if t == TYPE_ARRAY:
		for item in (val as Array):
			if _has_float_recursive(item):
				return true
	elif t == TYPE_DICTIONARY:
		for k in (val as Dictionary):
			if _has_float_recursive(k) or _has_float_recursive((val as Dictionary)[k]):
				return true
	return false


func _compute_world_hash(sess: GameSession) -> String:
	var w: Variant = sess.world()
	var led: Ledger = sess.ledger()
	var parts: PackedStringArray = PackedStringArray()
	for i in range(led.account_count()):
		parts.append("A:%s:%s=%d" % [
			Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(i)],
			led.account_entity_of(i),
			led.balance_of(i),
		])
	var cids: Array = sess.all_city_ids_sorted()
	var goods: Array = sess.active_goods_list()
	for cid_v in cids:
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = w.get_city(cid)
		var cwh: Variant = sim.city_warehouse()
		var mkt: Variant = sim.market()
		for g_v in goods:
			var gid: String = String((g_v as Dictionary)["good_id"])
			var pif: PackedInt64Array = mkt.current_price(gid)
			parts.append("G:%s:%s=%d@%d/%d" % [cid, gid, cwh.quantity_of(gid), int(pif[0]), int(pif[1])])
	var fl_lines: Array[String] = []
	for fl_v in w.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		fl_lines.append("F:%s@%s:st=%s:sh=%d" % [fl.fleet_id, str(fl.current_port_id), str(fl.status), fl.ships.size()])
	fl_lines.sort()
	for fls in fl_lines:
		parts.append(fls)
	return "\n".join(parts).sha256_text()


func _run_player_fixture_actions(sess: GameSession) -> void:
	var home_pid: String = sess.player_home_port_id()
	var fls: Array = sess.all_player_fleets()
	if fls.is_empty():
		return
	var fl: Fleet.FleetInstance = fls[0] as Fleet.FleetInstance
	if fl == null:
		return
	# 1. 市集買入與賣出（觸發 player_trade ship buy/sell）
	var buy_res: Dictionary = sess.execute_market_channel_action(home_pid, fl.fleet_id, GameSession.CHANNEL_MARKET_SHIP, "rice", true, 5)
	_assert_true(bool(buy_res.get("ok", false)), "player fixture buy rice ok: %s" % String(buy_res.get("error", "")))
	var sell_res: Dictionary = sess.execute_market_channel_action(home_pid, fl.fleet_id, GameSession.CHANNEL_MARKET_SHIP, "rice", false, 5)
	_assert_true(bool(sell_res.get("ok", false)), "player fixture sell rice ok: %s" % String(sell_res.get("error", "")))
	# 2. 若玩家母港已有商棧，再測一次商棧直購／直售（觸發 player_trade warehouse）
	if sess.player_has_warehouse_at(home_pid):
		sess.execute_warehouse_buy(home_pid, "salt", 2)
		sess.execute_warehouse_sell(home_pid, "salt", 2)
	# 3. 執行一項 player_action：嘗試建立自動航線（若失敗則嘗試訂造小船）
	var dest_pid: String = ""
	for cid_v in sess.all_city_ids_sorted():
		var cid: String = String(cid_v)
		if cid != home_pid:
			dest_pid = cid
			break
	if not dest_pid.is_empty():
		var route_res: Dictionary = sess.execute_save_player_auto_route(fl.fleet_id, {
			"route_name": "G41 測試線",
			"enabled": false,
			"stops": [
				{"port_id": home_pid, "actions": [{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "rice", "qty_units": 5}]},
				{"port_id": dest_pid, "actions": [{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "rice", "qty_units": 5}]},
			],
		})
		_assert_true(bool(route_res.get("ok", false)), "player fixture set_auto_route ok: %s" % String(route_res.get("error", "")))


func _run_all() -> void:
	var log_path: String = DEFAULT_LOG_PATH
	var keep_log: bool = false
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--keep-log="):
			log_path = arg.trim_prefix("--keep-log=")
			keep_log = true
	if FileAccess.file_exists(log_path):
		DirAccess.remove_absolute(log_path)

	# Run A: Logger OFF (30 days)
	var s_off := GameSession.new()
	s_off.set_ai_audit_logger_enabled(false, false)
	var ok_a: Dictionary = s_off.start_new_game(TEST_SEED, {"rival_count": TEST_RIVALS, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(ok_a.get("ok", false)), "30d OFF start ok")
	var t_off_0: int = Time.get_ticks_usec()
	_run_player_fixture_actions(s_off)
	for _d in range(SIM_DAYS):
		s_off.step_day()
	var t_off_ms: float = float(Time.get_ticks_usec() - t_off_0) / 1000.0
	var hash_off: String = _compute_world_hash(s_off)

	# Run B: Logger ON (30 days)
	var s_on := GameSession.new()
	s_on.ai_audit_logger().set_custom_output_path(log_path)
	s_on.set_ai_audit_logger_enabled(true, false)
	var ok_b: Dictionary = s_on.start_new_game(TEST_SEED, {"rival_count": TEST_RIVALS, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(ok_b.get("ok", false)), "30d ON start ok")
	var t_on_0: int = Time.get_ticks_usec()
	_run_player_fixture_actions(s_on)
	for _d in range(SIM_DAYS):
		s_on.step_day()
	s_on.flush_ai_audit_logger()
	var t_on_ms: float = float(Time.get_ticks_usec() - t_on_0) / 1000.0
	var hash_on: String = _compute_world_hash(s_on)

	_assert_true(hash_off == hash_on, "30d OFF vs ON world SHA-256 0-diff (off=%s on=%s)" % [hash_off, hash_on])

	# Inspect output .jsonl
	_assert_true(FileAccess.file_exists(log_path), "output jsonl exists: %s" % log_path)
	var f: FileAccess = FileAccess.open(log_path, FileAccess.READ)
	var content: String = f.get_as_text() if f != null else ""
	var file_bytes: int = content.to_utf8_buffer().size()
	if f != null:
		f.close()
	var lines: PackedStringArray = content.split("\n", false)
	_assert_true(lines.size() > 10, "jsonl has > 10 lines (got=%d)" % lines.size())

	var schema_ver: int = 0
	var baseline_cnt: int = 0
	var snap_cnt: int = 0
	var cap_audit_cnt: int = 0
	var bench_cnt: int = 0
	var player_trade_cnt: int = 0
	var player_action_cnt: int = 0
	var monthly_cnt: int = 0
	var bad_json_or_float: int = 0
	var bad_disc: int = 0
	var baseline_cities: int = 0
	var baseline_goods: int = 0
	var baseline_officials: int = 0
	var bad_matrix_shape: int = 0
	var bench_acct_cnt: int = 0
	var cap_has_required_groups: bool = true

	for ln in lines:
		var parsed: Dictionary = StrictJson.parse(ln, false)
		if not bool(parsed.get("ok", false)):
			bad_json_or_float += 1
			continue
		var val: Variant = parsed["value"]
		if _has_float_recursive(val):
			bad_json_or_float += 1
			continue
		if not (val is Dictionary):
			bad_json_or_float += 1
			continue
		var ev: Dictionary = val as Dictionary
		var ev_type: String = String(ev.get("ev", ""))
		if ev_type == "session_init":
			schema_ver = int(ev.get("schema_version", 0))
		elif ev_type == "world_baseline":
			baseline_cnt += 1
			var cols: Array = ev.get("schema_columns", []) as Array
			var g_ord: Array = ev.get("goods_order", []) as Array
			var c_ord: Array = ev.get("cities_order", []) as Array
			baseline_cities = c_ord.size()
			baseline_goods = g_ord.size()
			var fl_d: Dictionary = ev.get("fleets", {}) as Dictionary
			baseline_officials = (fl_d.get("official_staple", []) as Array).size()
			_assert_eq_int(cols.size(), 7, "world_baseline schema_columns has 7 items")
		elif ev_type == "city_economy_snapshot":
			snap_cnt += 1
			var gm: Array = ev.get("goods_matrix", []) as Array
			var cm: Array = ev.get("city_macro", []) as Array
			if gm.size() != baseline_cities or cm.size() != baseline_cities:
				bad_matrix_shape += 1
			else:
				for ci in range(gm.size()):
					var crow: Array = gm[ci] as Array
					if crow.size() != baseline_goods:
						bad_matrix_shape += 1
					elif crow.size() > 0 and (crow[0] as Array).size() != 7:
						bad_matrix_shape += 1
		elif ev_type == "shipping_capacity_audit":
			cap_audit_cnt += 1
			var grps: Dictionary = ev.get("groups", {}) as Dictionary
			if not (grps.has("rival_total") and grps.has("player_manual") and grps.has("player_auto")):
				cap_has_required_groups = false
			var gm_arr: Array = ev.get("goods_moved_raw", []) as Array
			if gm_arr.size() != baseline_goods:
				bad_matrix_shape += 1
		elif ev_type == "period_benchmark":
			bench_cnt += 1
			bench_acct_cnt = (ev.get("accounts", []) as Array).size()
		elif ev_type == "player_trade":
			player_trade_cnt += 1
		elif ev_type == "player_action":
			player_action_cnt += 1
		elif ev_type == "monthly_silver_audit":
			monthly_cnt += 1
			if int(ev.get("discrepancy_raw", -999)) != 0:
				bad_disc += 1

	_assert_eq_int(schema_ver, 3, "session_init schema_version == 3")
	_assert_eq_int(baseline_cnt, 1, "world_baseline count == 1")
	_assert_eq_int(baseline_cities, 18, "world_baseline cities == 18")
	_assert_eq_int(baseline_goods, 20, "world_baseline goods == 20")
	_assert_eq_int(baseline_officials, 21, "world_baseline official_staple == 21")
	_assert_true(snap_cnt >= 6, "city_economy_snapshot >= 6 (got=%d)" % snap_cnt)
	_assert_true(cap_audit_cnt >= 3, "shipping_capacity_audit >= 3 (got=%d)" % cap_audit_cnt)
	_assert_true(bench_cnt >= 3, "period_benchmark >= 3 (got=%d)" % bench_cnt)
	_assert_eq_int(bench_acct_cnt, 1 + TEST_RIVALS, "period_benchmark covers player + rivals")
	_assert_true(player_trade_cnt >= 2, "player_trade >= 2 (got=%d)" % player_trade_cnt)
	_assert_true(player_action_cnt >= 1, "player_action >= 1 (got=%d)" % player_action_cnt)
	_assert_true(monthly_cnt >= 1, "monthly_silver_audit >= 1 (got=%d)" % monthly_cnt)
	_assert_eq_int(bad_disc, 0, "monthly_silver_audit discrepancy_raw == 0")
	_assert_eq_int(bad_json_or_float, 0, "all lines pass StrictJson with zero TYPE_FLOAT")
	_assert_eq_int(bad_matrix_shape, 0, "goods_matrix & city_macro & goods_moved_raw shapes valid")
	_assert_true(cap_has_required_groups, "shipping_capacity_audit contains rival_total/player_manual/player_auto")

	var overhead_ms_per_day: float = (t_on_ms - t_off_ms) / float(SIM_DAYS)
	var file_kb: float = float(file_bytes) / 1024.0
	print("[BENCH] 30d OFF=%.1f ms, ON=%.1f ms, overhead_ms_per_day=%.3f ms/day, file_size=%.2f KB, lines=%d" % [
		t_off_ms, t_on_ms, overhead_ms_per_day, file_kb, lines.size()
	])
	print("[HASH] OFF=%s ON=%s" % [hash_off, hash_on])
	print("[COUNTS] baseline=%d snapshot=%d cap_audit=%d benchmark=%d player_trade=%d player_action=%d monthly=%d" % [
		baseline_cnt, snap_cnt, cap_audit_cnt, bench_cnt, player_trade_cnt, player_action_cnt, monthly_cnt
	])

	if not keep_log and FileAccess.file_exists(log_path):
		DirAccess.remove_absolute(log_path)

	if _failed > 0:
		printerr("[FAIL] g41_balance_telemetry_v3_smoke: %d failed / %d passed" % [_failed, _passed])
		quit(1)
	else:
		print("[PASS] g41_balance_telemetry_v3_smoke: %d passed, 0 failed" % _passed)
		quit(0)
