extends SceneTree
## G9C Batch 1 跨語言對拍與存讀檔驗證測試：
##   1. GoodRingSeries 400 日環形緩衝（含 -1 空缺）O(1) 滑動累加器 vs 暴力重算 0 raw 誤差；
##   2. 開局動態 18 港 20 貨（含兵器／火炮），嚴格剔除 observed_tick==0 假種子，冷啟動 has_data=false；
##   3. 若傳入 --py-ref=<path>，逐位元核對 Python 與 Godot 15 日日終全部 19 軌×20 貨 0 raw 誤差；
##   4. WorldSave 存讀檔續跑 10 天 StrictJson 0 位元組差異（含缺欄舊存檔安全回退），五大紅線 0 raw。

const StrictJson = preload("res://core/io/strict_json.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const BrokerMacroStats = preload("res://core/shipping/broker_macro_stats.gd")
const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")

const PLAYER_ID: String = "player"
const INIT_CASH_TEXT: String = "200000"
const TEST_SEED: int = 42
const TEST_SAVE_UNIX: int = 1766400000
const RUN_DAYS_PARITY: int = 15
const CONTINUATION_DAYS: int = 10
const SHORT_W: int = 30
const LONG_W: int = 360

var _failed: int = 0
var _passed: int = 0
var _py_ref_path: String = ""


func _pass(label: String) -> void:
	_passed += 1
	print("[PASS] %s" % label)


func _fail(msg: String) -> void:
	_failed += 1
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_fail("%s (len=%d/%d)" % [msg, actual.length(), expected.length()])


func _build_world(with_player_wh: bool = false) -> Dictionary:
	var ov: Dictionary = {"seed_override": TEST_SEED}
	if with_player_wh:
		ov["player_id"] = PLAYER_ID
		ov["player_initial_cash"] = INIT_CASH_TEXT
		ov["player_home_port_id"] = "hongkong"
		ov["player_initial_warehouse_cities"] = ["hongkong", "ningbo"]
	var res: Dictionary = WorldBuilder.load_and_build_world("", ov)
	if not bool(res.get("ok", false)):
		_fail("load_and_build_world 失敗: %s" % String(res.get("error", "")))
		return {}
	return res["built"] as Dictionary


func _advance_days(world: World, days: int) -> void:
	var tpd: int = int(world.config()["ticks_per_day"])
	var total: int = days * tpd
	for _i in range(total):
		var r: Dictionary = world.advance_tick()
		if not bool(r.get("ok", false)):
			_fail("advance_tick 失敗: %s" % String(r.get("error", "")))
			return


func _div_half_up_pos(num: int, den: int) -> int:
	return (num + (den / 2)) / den


func _test_ring_buffer_400_days() -> void:
	var series: BrokerMacroStats.GoodRingSeries = BrokerMacroStats.GoodRingSeries.new(LONG_W)
	for p in [BrokerMacroStats.PERIOD_CURRENT, BrokerMacroStats.PERIOD_DAYS_30, BrokerMacroStats.PERIOD_DAYS_360, BrokerMacroStats.PERIOD_ALL_TIME]:
		var q0: Dictionary = series.query_average(p)
		_assert_true(not bool(q0["has_data"]), "空環形 %s 應無資料" % p)
		_assert_eq_int(int(q0["avg_price_raw"]), BrokerMacroStats.NO_SAMPLE_SENTINEL, "空環形應為 -1")

	var hist: Array = []
	for d in range(400):
		var val: int = BrokerMacroStats.NO_SAMPLE_SENTINEL if (d < 5 or (d % 17 == 0) or (d >= 180 and d <= 195)) else (1000 + ((d * 37) % 900))
		hist.append(val)
		series.push(val, SHORT_W)

		var qc: Dictionary = series.query_average(BrokerMacroStats.PERIOD_CURRENT)
		if val >= 0:
			_assert_true(bool(qc["has_data"]) and int(qc["avg_price_raw"]) == val and int(qc["valid_days"]) == 1, "current day=%d" % d)
		else:
			_assert_true(not bool(qc["has_data"]) and int(qc["avg_price_raw"]) == -1, "current gap day=%d" % d)

		var s30: int = 0
		var c30: int = 0
		var start30: int = maxi(0, hist.size() - SHORT_W)
		for i in range(start30, hist.size()):
			var hv: int = int(hist[i])
			if hv >= 0:
				s30 += hv
				c30 += 1
		var q30: Dictionary = series.query_average(BrokerMacroStats.PERIOD_DAYS_30)
		if c30 > 0:
			_assert_eq_int(int(q30["avg_price_raw"]), _div_half_up_pos(s30, c30), "30d avg day=%d" % d)
			_assert_eq_int(int(q30["valid_days"]), c30, "30d cnt day=%d" % d)
		else:
			_assert_true(not bool(q30["has_data"]), "30d gap day=%d" % d)

		var s360: int = 0
		var c360: int = 0
		var start360: int = maxi(0, hist.size() - LONG_W)
		for i in range(start360, hist.size()):
			var hv: int = int(hist[i])
			if hv >= 0:
				s360 += hv
				c360 += 1
		var q360: Dictionary = series.query_average(BrokerMacroStats.PERIOD_DAYS_360)
		if c360 > 0:
			_assert_eq_int(int(q360["avg_price_raw"]), _div_half_up_pos(s360, c360), "360d avg day=%d" % d)
			_assert_eq_int(int(q360["valid_days"]), c360, "360d cnt day=%d" % d)
		else:
			_assert_true(not bool(q360["has_data"]), "360d gap day=%d" % d)

		var sa: int = 0
		var ca: int = 0
		for i in range(hist.size()):
			var hv: int = int(hist[i])
			if hv >= 0:
				sa += hv
				ca += 1
		var qa: Dictionary = series.query_average(BrokerMacroStats.PERIOD_ALL_TIME)
		if ca > 0:
			_assert_eq_int(int(qa["avg_price_raw"]), _div_half_up_pos(sa, ca), "all avg day=%d" % d)
			_assert_eq_int(int(qa["valid_days"]), ca, "all cnt day=%d" % d)
		else:
			_assert_true(not bool(qa["has_data"]), "all gap day=%d" % d)

	_pass("GoodRingSeries 400 日環形滑動與暴力重算 0 raw 誤差")


func _test_cold_start_and_py_parity() -> void:
	var built: Dictionary = _build_world(false)
	if built.is_empty():
		return
	var world: World = built["world"] as World
	var bms: BrokerMacroStats = world.broker_macro_stats()
	_assert_true(bms != null, "world.broker_macro_stats() 不可為空")
	var cids: PackedStringArray = bms.city_ids()
	var goods: PackedStringArray = bms.active_goods()
	_assert_eq_int(bms.book_ids().size(), cids.size() + 1, "帳本軌數應為 港數+1")
	_assert_true(goods.has("weapons") and goods.has("cannons"), "活躍商品應含 weapons 與 cannons")

	var py_ref: Dictionary = {}
	if _py_ref_path != "" and FileAccess.file_exists(_py_ref_path):
		var txt: String = FileAccess.get_file_as_string(_py_ref_path)
		var parsed_r: Dictionary = StrictJson.parse(txt)
		_assert_true(bool(parsed_r.get("ok", false)), "解析 Python 參考檔應成功")
		py_ref = parsed_r["value"] as Dictionary
		var sched: Dictionary = py_ref.get("schedules", {}) as Dictionary
		var ce = built.get("city_expansion_engine", null)
		var tai = built.get("trader_ai", null)
		if ce != null and sched.has("city_expansion_phases"):
			ce.set_city_phases(sched["city_expansion_phases"])
		if tai != null:
			if sched.has("advisor_owner_phases"):
				tai.set_advisor_owner_phases(sched["advisor_owner_phases"])
			if sched.has("initial_start_ticks"):
				tai.set_initial_start_ticks(sched["initial_start_ticks"])
			if sched.has("dispersion_picks"):
				tai.set_dispersion_picks(sched["dispersion_picks"])

	var pl0: Dictionary = bms.build_book_summary(world, BrokerMacroStats.PLAYER_BOOK_ID, BrokerMacroStats.PERIOD_CURRENT)
	_assert_eq_int(int((pl0["coverage"] as Dictionary)["known_ports"]), 0, "無玩家船隊/商棧開局應為 0 已知港")
	for r_v in (pl0["goods"] as Array):
		var r: Dictionary = r_v as Dictionary
		_assert_true(not bool(r["has_data"]), "冷啟動無觀測應 has_data=false")
		_assert_eq_int(int(r["avg_price_raw"]), -1, "冷啟動哨兵應為 -1")

	var pt0: Dictionary = bms.build_book_summary(world, BrokerMacroStats.port_book_id(cids[0]), BrokerMacroStats.PERIOD_CURRENT)
	_assert_eq_int(int((pt0["coverage"] as Dictionary)["known_ports"]), 1, "開局港簿應剔除 tick==0 僅剩本港 1 港")

	_advance_days(world, RUN_DAYS_PARITY)
	var red: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(red.get("ok", false)), "15 日後五大紅線應為 0 raw: %s" % String(red.get("error", "")))

	if not py_ref.is_empty():
		var py_books: Dictionary = py_ref["books"] as Dictionary
		var mismatch_count: int = 0
		var checked_count: int = 0
		for bid in bms.book_ids():
			if not py_books.has(bid):
				_fail("Python 參考檔缺帳本 %s" % bid)
				continue
			var py_b: Dictionary = py_books[bid] as Dictionary
			var gd_sum: Dictionary = bms.build_book_summary(world, bid, BrokerMacroStats.PERIOD_DAYS_30)
			var gd_cov: Dictionary = gd_sum["coverage"] as Dictionary
			var py_cov: Dictionary = py_b["coverage"] as Dictionary
			if int(gd_cov["known_ports"]) != int(py_cov["known_ports"]) or int(gd_cov["avg_age_days"]) != int(py_cov["avg_age_days"]):
				mismatch_count += 1
				if mismatch_count <= 5:
					_fail("覆蓋度不符 %s: gd=%s py=%s" % [bid, str(gd_cov), str(py_cov)])
			var py_goods: Dictionary = py_b["goods_by_id"] as Dictionary
			var gd_goods: Dictionary = gd_sum["goods_by_id"] as Dictionary
			for gid in goods:
				var pg: Dictionary = py_goods[gid] as Dictionary
				var gg: Dictionary = gd_goods[gid] as Dictionary
				for k in ["avg_price_raw", "known_daily_prod_raw", "known_daily_cons_raw", "net_daily_raw", "known_total_stock_raw", "days_of_supply", "known_urgent_shortfall_raw", "deviation_bps", "profit_per_space_raw", "valid_days"]:
					checked_count += 1
					if int(gg[k]) != int(pg[k]):
						mismatch_count += 1
						if mismatch_count <= 10:
							_fail("對拍差異 %s/%s.%s: gd=%d py=%d" % [bid, gid, k, int(gg[k]), int(pg[k])])
		_assert_eq_int(mismatch_count, 0, "15 日 Python vs Godot 對拍（檢查 %d 項）誤差應為 0" % checked_count)
		if mismatch_count == 0:
			_pass("Python vs Godot 15 日 19 軌×20 貨（%d 項指標）0 raw 對拍通過" % checked_count)
	else:
		_pass("冷啟動剔除 observed_tick==0 假種子與 15 日推進守恆通過（未指定 --py-ref）")


func _test_saveload_and_legacy_fallback() -> void:
	var built_live: Dictionary = _build_world(true)
	if built_live.is_empty():
		return
	var w_live: World = built_live["world"] as World
	_advance_days(w_live, 5)

	var save_r: Dictionary = WorldSave.export_world_save(built_live, {"saved_at_unix": TEST_SAVE_UNIX, "seed": TEST_SEED}, {})
	_assert_true(bool(save_r.get("ok", false)), "export_world_save 應成功: %s" % String(save_r.get("error", "")))
	var save_json: String = String(save_r["json_text"])

	var load_r: Dictionary = WorldSave.load_world_from_json(save_json)
	_assert_true(bool(load_r.get("ok", false)), "load_world_from_json 應成功: %s" % String(load_r.get("error", "")))
	var built_load: Dictionary = load_r["built"] as Dictionary
	var w_loaded: World = built_load["world"] as World

	_advance_days(w_live, CONTINUATION_DAYS)
	_advance_days(w_loaded, CONTINUATION_DAYS)

	var s_live: String = String(WorldSave.export_world_save(built_live, {"saved_at_unix": TEST_SAVE_UNIX, "seed": TEST_SEED}, {})["json_text"])
	var s_load: String = String(WorldSave.export_world_save(built_load, {"saved_at_unix": TEST_SAVE_UNIX, "seed": TEST_SEED}, {})["json_text"])
	_assert_eq_str(s_load, s_live, "存讀檔續跑 10 天 StrictJson 應 0 位元組差異")
	if s_load == s_live:
		_pass("WorldSave 存讀檔續跑 10 天 StrictJson 0 位元組差異")

	# 模擬舊版存檔缺 "broker_macro_stats" 欄位 -> 安全回退初始化空緩衝，後續日終正常累積且守恆全 0
	var parsed_save: Dictionary = WorldSave.parse_save_json(save_json)["save_dict"] as Dictionary
	var world_st: Dictionary = parsed_save["world_state"] as Dictionary
	world_st.erase("broker_macro_stats")
	var legacy_json: String = String(StrictJson.stringify(parsed_save)["text"])

	var leg_r: Dictionary = WorldSave.load_world_from_json(legacy_json)
	_assert_true(bool(leg_r.get("ok", false)), "缺 broker_macro_stats 之舊存檔仍應可載入: %s" % String(leg_r.get("error", "")))
	var w_legacy: World = (leg_r["built"] as Dictionary)["world"] as World
	_assert_eq_int(w_legacy.broker_macro_stats().last_recorded_day(), BrokerMacroStats.NO_SAMPLE_SENTINEL, "舊存檔讀入後應重置為空緩衝")
	_advance_days(w_legacy, 2)
	_assert_true(w_legacy.broker_macro_stats().last_recorded_day() > 0, "舊存檔續跑日終後應恢復累積")
	var leg_red: Dictionary = WorldSave.verify_world_integrity(w_legacy)
	_assert_true(bool(leg_red.get("ok", false)), "舊存檔續跑五大紅線應為 0 raw: %s" % String(leg_red.get("error", "")))
	_pass("舊版存檔缺 broker_macro_stats 安全回退並恢復日終累積通過")


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--py-ref="):
			_py_ref_path = arg.substr(9)
	_test_ring_buffer_400_days()
	_test_cold_start_and_py_parity()
	_test_saveload_and_legacy_fallback()
	print("=== G9C Batch 1 Parity: passed=%d failed=%d ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
