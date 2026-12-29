extends SceneTree
## G6B Batch 1 專項驗收測試：
##   A. 自訂開局設置與「鳥船／沙船／福船」三款純商船白名單防呆；
##   B. 盤中（第 13 tick，含在途郵袋／當日最低買價護欄／A2 封存）與日結（第 24 tick）存檔讀入新實例後，
##      各再推進 10 天（240 ticks）逐位元 0 raw 一致性與五大紅線驗證；
##   C. StrictJson.stringify 禁浮點／INT64 邊界、壞檔／版號／雜湊／+1 raw 竄改防呆與零物件洩漏檢查。

const StrictJson = preload("res://core/io/strict_json.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const TEST_FIRM_NINGBO: String = "四明商行"
const TEST_FIRM_FUZHOU: String = "閩海總號"
const TEST_SEED_NINGBO: int = 123
const TEST_SEED_FUZHOU: int = 77
const TEST_SEED_MAIN: int = 42
const MIDDAY_TARGET_TICKS_INTO_DAY: int = 13
const PARITY_ADVANCE_DAYS: int = 10
const TICKS_PER_DAY: int = 24
const MID_TRADE_DAY_OFFSET: int = 2
const PARITY_QTY_ONE: int = 1
const PARITY_QTY_THREE: int = 3
const PARITY_QTY_FIVE: int = 5
const PARITY_QTY_TEN: int = 10
const PARITY_QTY_FIFTEEN: int = 15
const TEST_SAVE_UNIX: int = 1766000000
const TAMPER_DELTA_RAW: int = 1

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
		var first_diff: int = -1
		var min_len: int = mini(actual.length(), expected.length())
		for i in range(min_len):
			if actual[i] != expected[i]:
				first_diff = i
				break
		if first_diff < 0:
			first_diff = min_len
		var a_snip: String = actual.substr(maxi(0, first_diff - 40), 160) if actual.length() > 300 else actual
		var e_snip: String = expected.substr(maxi(0, first_diff - 40), 160) if expected.length() > 300 else expected
		_fail("%s（len=%d/%d, diff_at=%d, actual='%s', expected='%s'）" % [msg, actual.length(), expected.length(), first_diff, a_snip, e_snip])


func _assert_redlines_zero(res: Dictionary, label: String) -> void:
	_assert_true(bool(res.get("ok", false)), "%s 紅線檢核應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0" % [label, rk])


func _canonical_snapshot_json(gs: GameSession, tag: String) -> String:
	var exp_res: Dictionary = gs.export_session_save_dict(tag, {}, TEST_SAVE_UNIX, "parity")
	_assert_true(bool(exp_res.get("ok", false)), "%s 匯出規範快照應成功: %s" % [tag, String(exp_res.get("error", ""))])
	if not bool(exp_res.get("ok", false)):
		return ""
	var sd: Dictionary = exp_res["save_dict"]
	var ui_clean: Dictionary = (sd["ui_session_state"] as Dictionary).duplicate(true)
	ui_clean.erase("camera")
	ui_clean.erase("selected_fleet_id")
	ui_clean.erase("focused_port_id")
	var payload: Dictionary = {
		"world_state": sd["world_state"],
		"ui_session_state": ui_clean,
	}
	var js_res: Dictionary = StrictJson.stringify(payload)
	_assert_true(bool(js_res.get("ok", false)), "%s StrictJson.stringify 應成功: %s" % [tag, String(js_res.get("error", ""))])
	return String(js_res.get("text", ""))


func _test_a_custom_setup_and_whitelist() -> void:
	var gs := GameSession.new()
	var allowed: Array = gs.get_allowed_starting_ship_types()
	var ids: Array = []
	for st_v in allowed:
		var st: Dictionary = st_v
		ids.append(String(st["ship_type_id"]))
		_assert_true(bool(st.get("buildable", false)), "白名單船型必須 buildable=true")
		_assert_eq_str(String(st.get("ship_role", "")), "trade", "白名單船型必須 ship_role=trade")
	ids.sort()
	_assert_eq_int(ids.size(), 3, "開局可用純商船必須精確為 3 款")
	_assert_eq_str(",".join(PackedStringArray(ids)), "fuchuan,niaochuan,shachuan", "開局船型僅限 fuchuan,niaochuan,shachuan")

	for bad_ship in ["guangchuan", "galleon", "sekibune", "geobukseon", "lancaran", "ghost_ship"]:
		var bad_res: Dictionary = gs.start_new_game(TEST_SEED_MAIN, {"ship_type_id": bad_ship, "enforce_setup_bounds": true})
		_assert_true(not bool(bad_res.get("ok", true)), "非純商船／無效船型 '%s' 必須被拒絕開局" % bad_ship)

	var bad_cash_low: Dictionary = gs.start_new_game(TEST_SEED_MAIN, {"starting_cash": "500", "enforce_setup_bounds": true})
	_assert_true(not bool(bad_cash_low.get("ok", true)), "低於下限本金應在設置校驗下被拒絕")
	var bad_cash_high: Dictionary = gs.start_new_game(TEST_SEED_MAIN, {"starting_cash": "999999", "enforce_setup_bounds": true})
	_assert_true(not bool(bad_cash_high.get("ok", true)), "高於上限本金應在設置校驗下被拒絕")
	var bad_seed_res: Dictionary = gs.start_new_game(0, {"enforce_setup_bounds": true})
	_assert_true(not bool(bad_seed_res.get("ok", true)), "種子 0 應在設置校驗下被拒絕")

	var nb_res: Dictionary = gs.start_new_game(TEST_SEED_NINGBO, {
		"home_port_id": "ningbo",
		"ship_type_id": "shachuan",
		"starting_cash": "35000",
		"firm_name": TEST_FIRM_NINGBO,
		"enforce_setup_bounds": true,
	})
	_assert_true(bool(nb_res.get("ok", false)), "寧波沙船自訂開局應成功: %s" % String(nb_res.get("error", "")))
	_assert_eq_str(gs.player_display_name(), TEST_FIRM_NINGBO, "商號名諱應正確寫入 GameSession")
	_assert_eq_str(gs.player_home_port_id(), "ningbo", "母港應為 ningbo")
	_assert_eq_str(gs.initial_ship_type_id(), "shachuan", "起手船型應為 shachuan")
	_assert_true(gs.world().get_player_warehouse("ningbo", gs.player_id()) != null, "選定母港 ningbo 應自動建立本號商棧")
	_assert_true(gs.world().get_player_warehouse("hongkong", gs.player_id()) == null, "未選定之 hongkong 不應建立玩家商棧")
	_assert_redlines_zero(WorldSave.verify_world_integrity(gs.world()), "寧波開局 Tick 0")

	var fz_res: Dictionary = gs.start_new_game(TEST_SEED_FUZHOU, {
		"home_port_id": "yuegang",
		"ship_type_id": "niaochuan",
		"starting_cash": "25000",
		"firm_name": TEST_FIRM_FUZHOU,
		"enforce_setup_bounds": true,
	})
	_assert_true(bool(fz_res.get("ok", false)), "月港鳥船自訂開局應成功: %s" % String(fz_res.get("error", "")))
	_assert_true(gs.world().get_player_warehouse("yuegang", gs.player_id()) != null, "選定母港 yuegang 應自動建立本號商棧")
	_assert_redlines_zero(WorldSave.verify_world_integrity(gs.world()), "月港開局 Tick 0")


func _setup_rich_world_session() -> GameSession:
	var gs := GameSession.new()
	var s_res: Dictionary = gs.start_new_game(TEST_SEED_MAIN)
	_assert_true(bool(s_res.get("ok", false)), "Parity 基準局建立應成功: %s" % String(s_res.get("error", "")))
	if not bool(s_res.get("ok", false)):
		return gs

	var w: World = gs.world()
	var qs: int = gs.qty_scale()
	var fid1: String = gs.player_initial_fleet_id()

	var b_res: Dictionary = w.player_buy_for_fleet(fid1, "rice", PARITY_QTY_FIFTEEN * qs)
	_assert_true(bool(b_res.get("ok", false)), "市場買入 rice 應成功")
	var sl_res: Dictionary = w.sell_fleet_cargo_at_port(fid1, "rice", PARITY_QTY_FIVE * qs)
	_assert_true(bool(sl_res.get("ok", false)), "市場賣出 rice 應成功")
	var wb_res: Dictionary = gs.execute_warehouse_buy("hongkong", "salt", PARITY_QTY_TEN)
	_assert_true(bool(wb_res.get("ok", false)), "商棧直購 salt 應成功")
	var ws_res: Dictionary = gs.execute_warehouse_sell("hongkong", "salt", PARITY_QTY_THREE)
	_assert_true(bool(ws_res.get("ok", false)), "商棧直售 salt 應成功")
	var ld_res: Dictionary = w.player_load_from_warehouse(fid1, "salt", PARITY_QTY_FIVE * qs)
	_assert_true(bool(ld_res.get("ok", false)), "商棧裝船 salt 應成功")
	var ul_res: Dictionary = w.player_unload_to_warehouse(fid1, "rice", PARITY_QTY_THREE * qs)
	_assert_true(bool(ul_res.get("ok", false)), "船艙卸入商棧 rice 應成功")

	# 香港造船下單一艘鳥船（觸發造船急單並追蹤施工中／完工）
	var q_sb: Dictionary = w.quote_shipbuilding_order("hongkong", "niaochuan")
	_assert_true(bool(q_sb.get("ok", false)), "香港造鳥船報價應成功")
	var ord_res: Dictionary = w.player_order_ship(gs.player_account_ref(), "hongkong", "niaochuan", fid1)
	_assert_true(bool(ord_res.get("ok", false)), "香港造鳥船下單應成功")
	var ord_d: Dictionary = ord_res.get("order", {}) as Dictionary
	var oid: String = String(ord_d.get("order_id", ""))
	# 籌料速度隨 G39-W1A standard AI 節奏變慢；存讀檔對照測試改沿用 g31a 慣例補足玩家商棧缺料，確保穩定進入完工／分拆／封存驗證
	var hk_wh = w.get_player_warehouse("hongkong", gs.player_id())
	if hk_wh != null:
		var req_m: Dictionary = ord_d.get("physical_required_raw", {}) as Dictionary
		for rk in req_m:
			var need_q: int = int(req_m[rk])
			var have_q: int = hk_wh.quantity_of(String(rk))
			if have_q < need_q:
				hk_wh.deposit_with_total_cost(String(rk), need_q - have_q, 0)
		w._day_start_goods = w.snapshot_all_goods()

	# 推進至鳥船完工可領取
	var claimed_done: bool = false
	for _d in range(30):
		for _t in range(TICKS_PER_DAY):
			var tr: Dictionary = gs.step_tick()
			_assert_true(bool(tr.get("ok", false)), "籌料推進應成功")
		var sbm: Shipbuilding = w.shipbuilding_manager()
		var o_cur: Dictionary = sbm.get_order(oid)
		if String(o_cur.get("status", "")) == Shipbuilding.STATUS_READY_FOR_PICKUP:
			var cl_res: Dictionary = w.player_claim_shipbuilding_order(gs.player_account_ref(), oid, fid1, null)
			_assert_true(bool(cl_res.get("ok", false)), "領取鳥船加入 player_fleet_1 應成功: %s" % String(cl_res.get("error", "")))
			claimed_done = true
			break
	_assert_true(claimed_done, "香港造鳥船應在 30 天內完工並領船")

	# 分拆船隊並派遣第二支船隊出海（在途含隨船郵袋）
	var pf1: Fleet.FleetInstance = w.fleet_registry().get_fleet(fid1)
	_assert_true(pf1.ships.size() >= 2, "領船後應至少有 2 艘船")
	var second_sid: String = String((pf1.ships[1] as Dictionary)["ship_id"])
	var sp_res: Dictionary = w.player_split_fleet(fid1, "player_fleet_2", [second_sid], {"salt": PARITY_QTY_ONE * qs})
	_assert_true(bool(sp_res.get("ok", false)), "同港分拆 player_fleet_2 應成功")
	var dep_res: Dictionary = w.player_depart_fleet("player_fleet_2", "yazhou")
	_assert_true(bool(dep_res.get("ok", false)), "派遣 player_fleet_2 往崖州應成功")

	# 再推進 3 天，並顯式觸發一次 Ledger 方案 A2 滾動封存（保留近幾筆未封存分錄）
	for _t in range(TICKS_PER_DAY * 3):
		var tr2: Dictionary = gs.step_tick()
		_assert_true(bool(tr2.get("ok", false)), "後續推進應成功")

	var led: Ledger = gs.ledger()
	var total_entries: int = led.total_entry_count()
	if total_entries > 10:
		var arch_up_to: int = total_entries - 5
		if arch_up_to > led.archived_entry_count():
			var prune_r: int = maxi(1, w.current_day() - 1)
			var arch_res: Dictionary = led.archive_entries(arch_up_to, prune_r)
			_assert_true(not arch_res.is_empty() and int(arch_res.get("segment_imbalance_raw", -1)) == 0, "觸發 Ledger A2 滾動封存應成功")
	_assert_true(led.archived_entry_count() > 0, "A2 滾動封存計數應 > 0")
	return gs


func _step_identical_days_and_assert_parity(
		gs_cont: GameSession,
		gs_rest: GameSession,
		days: int,
		label: String,
		do_mid_trade: bool) -> void:
	if gs_cont == null or gs_cont.world() == null or gs_rest == null or gs_rest.world() == null:
		_fail("%s 前置實例 world 為空，略過續跑" % label)
		return
	var total_ticks: int = days * TICKS_PER_DAY
	var trade_tick: int = MID_TRADE_DAY_OFFSET * TICKS_PER_DAY + 5
	for i in range(total_ticks):
		var r1: Dictionary = gs_cont.step_tick()
		var r2: Dictionary = gs_rest.step_tick()
		_assert_true(bool(r1.get("ok", false)), "%s cont tick %d 失敗" % [label, i])
		_assert_true(bool(r2.get("ok", false)), "%s rest tick %d 失敗" % [label, i])
		if do_mid_trade and i == trade_tick:
			var q1: int = gs_cont.qty_scale()
			var b1: Dictionary = gs_cont.world().player_buy_for_fleet(gs_cont.player_initial_fleet_id(), "tea", PARITY_QTY_THREE * q1)
			var b2: Dictionary = gs_rest.world().player_buy_for_fleet(gs_rest.player_initial_fleet_id(), "tea", PARITY_QTY_THREE * q1)
			_assert_eq_bool_or_ok(b1, b2, "%s 雙邊同步中途交易結果應完全一致" % label)

	_assert_redlines_zero(WorldSave.verify_world_integrity(gs_cont.world()), "%s 連跑基準終點" % label)
	_assert_redlines_zero(WorldSave.verify_world_integrity(gs_rest.world()), "%s 讀檔續跑終點" % label)

	var snap_cont: String = _canonical_snapshot_json(gs_cont, "%s_cont" % label)
	var snap_rest: String = _canonical_snapshot_json(gs_rest, "%s_rest" % label)
	_assert_true(not snap_cont.is_empty(), "%s cont 規範匯出不得為空" % label)
	_assert_eq_str(snap_rest, snap_cont, "%s 讀檔續跑 %d 天後必須與連跑逐位元 100%% 一致（0 raw 差異）" % [label, days])

	_assert_eq_int(gs_rest.player_silver_raw(), gs_cont.player_silver_raw(), "%s 玩家庫銀須 0 raw 一致" % label)
	_assert_eq_int(gs_rest.ledger().archived_entry_count(), gs_cont.ledger().archived_entry_count(), "%s A2 封存筆數須一致" % label)
	_assert_eq_int(gs_rest.ledger().total_entry_count(), gs_cont.ledger().total_entry_count(), "%s 總帳累計筆數須一致" % label)
	_assert_eq_int(int(gs_rest.world().trader_ai_handler().call("exp_ledger_cursor")), int(gs_cont.world().trader_ai_handler().call("exp_ledger_cursor")), "%s AI 擴編帳本游標須一致" % label)


func _assert_eq_bool_or_ok(a: Dictionary, b: Dictionary, msg: String) -> void:
	_assert_true(bool(a.get("ok", false)) == bool(b.get("ok", false)), "%s（a=%s b=%s）" % [msg, str(a), str(b)])


func _test_b_midday_and_dayend_parity() -> void:
	var gs_cont: GameSession = _setup_rich_world_session()
	var w_cont: World = gs_cont.world()

	# 推進 13 ticks 進入盤中時刻，並做當日買貨觸發 _min_buy_price_today ＋ 離港測試在途
	for _t in range(MIDDAY_TARGET_TICKS_INTO_DAY):
		var tr: Dictionary = gs_cont.step_tick()
		_assert_true(bool(tr.get("ok", false)), "推進至盤中第 13 tick 應成功")
	var mid_buy: Dictionary = w_cont.player_buy_for_fleet(gs_cont.player_initial_fleet_id(), "rice", PARITY_QTY_ONE * gs_cont.qty_scale())
	_assert_true(bool(mid_buy.get("ok", false)), "盤中當日買貨應成功（寫入 _min_buy_price_today）")
	# 再次派遣可能已靠港之 player_fleet_2 往月港（確保盤中存檔含在途船＋郵袋）
	var fl2: Fleet.FleetInstance = w_cont.fleet_registry().get_fleet("player_fleet_2")
	if fl2 != null and fl2.status == Fleet.STATUS_DOCKED:
		var _ignore_dep: Dictionary = w_cont.player_depart_fleet("player_fleet_2", "yuegang")

	var view_hints: Dictionary = {
		"selected_fleet_id": "player_fleet_2",
		"focused_port_id": "hongkong",
		"camera": {"x": 1420, "y": 1150, "zoom_bp": 9500},
	}
	var exp_mid_1: Dictionary = gs_cont.export_session_save_dict("盤中存檔", view_hints, TEST_SAVE_UNIX, "manual")
	var exp_mid_2: Dictionary = gs_cont.export_session_save_dict("盤中存檔", view_hints, TEST_SAVE_UNIX, "manual")
	_assert_true(bool(exp_mid_1.get("ok", false)), "盤中匯出存檔應成功: %s" % String(exp_mid_1.get("error", "")))
	_assert_redlines_zero(exp_mid_1, "盤中匯出當下")
	_assert_eq_str(String(exp_mid_2.get("json_text", "")), String(exp_mid_1.get("json_text", "")), "同狀態重覆匯出 JSON 必須逐位元確定一致")

	var json_mid: String = String(exp_mid_1["json_text"])
	print("[INFO] 盤中存檔 JSON 大小: %d bytes" % json_mid.length())
	var strict_check: Dictionary = StrictJson.parse(json_mid, false)
	_assert_true(bool(strict_check.get("ok", false)), "存檔 JSON 必須嚴格通過禁浮點 StrictJson.parse: %s" % String(strict_check.get("error", "")))

	var gs_rest_mid := GameSession.new()
	var load_mid_res: Dictionary = gs_rest_mid.load_session_from_json(json_mid)
	_assert_true(bool(load_mid_res.get("ok", false)), "盤中讀檔進入全新 GameSession 應成功: %s" % String(load_mid_res.get("error", "")))
	_assert_redlines_zero(load_mid_res, "盤中讀檔當下")
	if bool(load_mid_res.get("ok", false)):
		var vh: Dictionary = gs_rest_mid.view_state_hints()
		_assert_eq_str(String(vh.get("selected_fleet_id", "")), "player_fleet_2", "盤中讀檔應還原選中船隊提示")
		_assert_eq_str(String(vh.get("focused_port_id", "")), "hongkong", "盤中讀檔應還原焦點港口提示")
		var cam_d: Dictionary = vh.get("camera", {}) as Dictionary
		_assert_eq_int(int(cam_d.get("x", -1)), 1420, "盤中讀檔應還原鏡頭 X 座標")
		var mid_snap_c: String = _canonical_snapshot_json(gs_cont, "mid_init_c")
		var mid_snap_r: String = _canonical_snapshot_json(gs_rest_mid, "mid_init_r")
		_assert_eq_str(mid_snap_r, mid_snap_c, "盤中讀檔當下即須 100%% 逐位元一致")
		_step_identical_days_and_assert_parity(gs_cont, gs_rest_mid, PARITY_ADVANCE_DAYS, "盤中第13tick續跑10天", true)

	# Checkpoint 2：再推進至下一個日結剛完成時刻（第 24 tick）存檔並續跑 10 天
	var rem_ticks: int = TICKS_PER_DAY - (w_cont.current_tick() % TICKS_PER_DAY)
	if rem_ticks == TICKS_PER_DAY and (w_cont.current_tick() % TICKS_PER_DAY) == 0:
		rem_ticks = 0
	for _t in range(rem_ticks):
		var tr_eod: Dictionary = gs_cont.step_tick()
		_assert_true(bool(tr_eod.get("ok", false)), "推進至日結時刻應成功")
	_assert_eq_int(w_cont.current_tick() % TICKS_PER_DAY, 0, "此時應剛完成日結（tick %% 24 == 0）")

	var exp_eod: Dictionary = gs_cont.export_session_save_dict("日結自動存檔", {}, TEST_SAVE_UNIX + 1000, "autosave")
	_assert_true(bool(exp_eod.get("ok", false)), "日結匯出存檔應成功")
	var gs_rest_eod := GameSession.new()
	var load_eod_res: Dictionary = gs_rest_eod.load_session_from_json(String(exp_eod["json_text"]))
	_assert_true(bool(load_eod_res.get("ok", false)), "日結讀檔進入全新 GameSession 應成功: %s" % String(load_eod_res.get("error", "")))
	_assert_redlines_zero(load_eod_res, "日結讀檔當下")
	if bool(load_eod_res.get("ok", false)):
		var eod_snap_c: String = _canonical_snapshot_json(gs_cont, "eod_init_c")
		var eod_snap_r: String = _canonical_snapshot_json(gs_rest_eod, "eod_init_r")
		_assert_eq_str(eod_snap_r, eod_snap_c, "日結讀檔當下即須 100%% 逐位元一致")
		_step_identical_days_and_assert_parity(gs_cont, gs_rest_eod, PARITY_ADVANCE_DAYS, "日結第24tick續跑10天", true)


func _test_c_tamper_float_and_int64_boundaries() -> void:
	var bad_js: Dictionary = StrictJson.stringify({"bad_float": 1.25})
	_assert_true(not bool(bad_js.get("ok", true)), "StrictJson.stringify 必須拒絕 TYPE_FLOAT")
	var bad_sv: Dictionary = WorldSave.encode_value({"nested": [2.5]})
	_assert_true(not bool(bad_sv.get("ok", true)), "WorldSave.encode_value 必須拒絕 TYPE_FLOAT")

	var int64_min: int = -9223372036854775807 - 1
	var int64_max: int = 9223372036854775807
	var edge_res: Dictionary = StrictJson.stringify({"min": int64_min, "max": int64_max})
	_assert_true(bool(edge_res.get("ok", false)), "64-bit 極值序列化應成功")
	var edge_parsed: Dictionary = StrictJson.parse(String(edge_res.get("text", "")), false)
	_assert_true(bool(edge_parsed.get("ok", false)), "64-bit 極值反序列化應成功")
	var edge_val: Dictionary = edge_parsed["value"]
	_assert_eq_int(int(edge_val["min"]), int64_min, "INT64_MIN 往返應精確相等")
	_assert_eq_int(int(edge_val["max"]), int64_max, "INT64_MAX 往返應精確相等")

	# 篡改測試：對已運行會話不可造成污染
	var active_gs := GameSession.new()
	_assert_true(bool(active_gs.start_new_game(TEST_SEED_MAIN).get("ok", false)), "負向測試建局應成功")
	var orig_silver: int = active_gs.player_silver_raw()
	var orig_tick: int = active_gs.world().current_tick()
	var valid_exp: Dictionary = active_gs.export_session_save_dict("正本", {}, TEST_SAVE_UNIX, "manual")
	_assert_true(bool(valid_exp.get("ok", false)), "正本匯出應成功")
	var valid_dict: Dictionary = (valid_exp["save_dict"] as Dictionary).duplicate(true)

	# 1) 竄改錢包 +1 raw -> 守恆閘門應立即攔截
	var t_bal: Dictionary = valid_dict.duplicate(true)
	var ws_d: Dictionary = t_bal["world_state"]
	var led_d: Dictionary = ws_d["ledger"]
	var bal_pi: Dictionary = led_d["balance"]
	var bal_v: Array = bal_pi["v"]
	bal_v[1] = int(bal_v[1]) + TAMPER_DELTA_RAW
	var r_tamper_bal: Dictionary = active_gs.load_session_from_save_dict(t_bal)
	_assert_true(bool(r_tamper_bal.get("ok", false)), "G36A 防鎖死策略下守恆告警仍應可還原存檔")
	_assert_true(not bool(r_tamper_bal.get("integrity_ok", true)), "竄改錢包 +1 raw 必須被守恆檢核標記為異常")
	_assert_true(not String(r_tamper_bal.get("integrity_warning_zh", "")).is_empty(), "竄改錢包 +1 raw 必須回傳中文守恆告警")

	# 2) 竄改 schema_version
	var t_ver: Dictionary = valid_dict.duplicate(true)
	(t_ver["header"] as Dictionary)["save_schema_version"] = 999
	_assert_true(not bool(active_gs.load_session_from_save_dict(t_ver).get("ok", true)), "錯誤 schema_version 必須被拒絕")

	# 3) 竄改 data_sha256_bundle
	var t_hash: Dictionary = valid_dict.duplicate(true)
	((t_hash["header"] as Dictionary)["data_sha256_bundle"] as Dictionary)["goods.json"] = "0000badhash"
	_assert_true(not bool(active_gs.load_session_from_save_dict(t_hash).get("ok", true)), "資料指紋不符必須被拒絕")

	# 4) 損毀 JSON 與浮點數 JSON
	_assert_true(not bool(active_gs.load_session_from_json("{corrupt").get("ok", true)), "損毀 JSON 必須被安全攔截")
	_assert_true(not bool(active_gs.load_session_from_json("{\"header\":{\"save_schema_version\":1.5}}").get("ok", true)), "含裸浮點之存檔 JSON 必須被攔截")


func _initialize() -> void:
	_test_a_custom_setup_and_whitelist()
	_test_b_midday_and_dayend_parity()
	_test_c_tamper_float_and_int64_boundaries()

	if _failed > 0:
		printerr("[G6B-Batch1] 失敗項目數: %d" % _failed)
		quit(1)
		return
	print("[PASS] G6B Batch 1 純整數存讀檔（自訂開局三商船＋盤中/日結/A2封存續跑 10 天 0 raw 對照＋負向防呆）全部通過")
	quit(0)
