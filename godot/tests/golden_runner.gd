extends SceneTree
## M0 Headless 黃金比對器。
## 執行：godot --headless --path godot --script res://tests/golden_runner.gd
## 任一失敗以非零 exit code 結束，並印出完整欄位路徑。

const StrictJson = preload("res://core/io/strict_json.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const M1Suites = preload("res://tests/m1_suites.gd")
const M2Suites = preload("res://tests/m2_suites.gd")
const M3ASuites = preload("res://tests/m3a_suites.gd")
const M3BSuites = preload("res://tests/m3b_suites.gd")
const M4ASuites = preload("res://tests/m4a_suites.gd")
const M4BSuites = preload("res://tests/m4b_suites.gd")
const M4CSuites = preload("res://tests/m4c_suites.gd")
const M5Suites = preload("res://tests/m5_suites.gd")

## 開發用篩選參數：godot ... --script res://tests/golden_runner.gd -- --only=market
## 只跑指定 M3A／M3B／M4A／M4B／M4C／M5 套件；未指定則全跑。
const ONLY_ARG_PREFIX: String = "--only="
const M3A_FILTERS: PackedStringArray = ["market", "settlement", "lighterage", "hull_repair"]
const M3B_FILTERS: PackedStringArray = ["fleet", "population", "trader_advisor"]
const M4A_FILTERS: PackedStringArray = ["buy_orders", "auto_route", "construction", "shipbuilding"]
const M4B_FILTERS: PackedStringArray = ["trader_planner", "trader_liner_expansion", "trader_dispatch"]
const M4C_FILTERS: PackedStringArray = ["accounting", "broker_intel", "merchant_advisor", "simulation"]
const M5_FILTERS: PackedStringArray = ["city_expansion", "world_data", "world"]

const SMOKE_GOLDEN_NAME: String = "m0_smoke.json"
const EXPECTED_DATA_FILE_COUNT: int = 7
const TWO_POW_53_PLUS_1: int = 9007199254740993
const INT64_MAX_VALUE: int = 9223372036854775807
const INT64_MIN_VALUE: int = -9223372036854775807 - 1
const EXIT_FAIL: int = 1

var _failures: Array[String] = []
var _checks: int = 0


func _init() -> void:
	var only: String = _only_filter()
	if only == "":
		_test_strict_json()
		_test_smoke_golden()
		_test_m1()
		_test_m2()
		_test_m3a("")
		_test_m3b("")
		_test_m4a("")
		_test_m4b("")
		_test_m4c("")
		_test_m5("")
	elif M3A_FILTERS.find(only) >= 0:
		_test_m3a(only)
	elif M3B_FILTERS.find(only) >= 0:
		_test_m3b(only)
	elif M4A_FILTERS.find(only) >= 0:
		_test_m4a(only)
	elif M4B_FILTERS.find(only) >= 0:
		_test_m4b(only)
	elif M4C_FILTERS.find(only) >= 0:
		_test_m4c(only)
	elif M5_FILTERS.find(only) >= 0:
		_test_m5(only)
	else:
		_fail("未知 --only 參數：%s" % only)
	if _failures.is_empty():
		print("[PASS] 全部 %d 項檢查通過" % _checks)
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] " + f)
		printerr("共 %d 項失敗（檢查 %d 項）" % [_failures.size(), _checks])
		quit(EXIT_FAIL)


func _fail(msg: String) -> void:
	_failures.append(msg)


func _expect(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fail(msg)


# 遞迴比對；型別不一致、混入 float、鍵集合不一致皆報出完整路徑。
func compare(expected: Variant, actual: Variant, path: String) -> void:
	_checks += 1
	if typeof(expected) == TYPE_FLOAT or typeof(actual) == TYPE_FLOAT:
		_fail("%s：出現 float（禁止）" % path)
		return
	if typeof(expected) != typeof(actual):
		_fail("%s：型別不一致 expected=%s actual=%s" % [path, type_string(typeof(expected)), type_string(typeof(actual))])
		return
	if expected is Dictionary:
		for k in expected:
			if not actual.has(k):
				_fail("%s.%s：實際結果缺少此鍵" % [path, k])
			else:
				compare(expected[k], actual[k], "%s.%s" % [path, k])
		for k in actual:
			if not expected.has(k):
				_fail("%s.%s：黃金檔未列此鍵" % [path, k])
	elif expected is Array:
		if expected.size() != actual.size():
			_fail("%s：陣列長度不一致 expected=%d actual=%d" % [path, expected.size(), actual.size()])
			return
		for i in range(expected.size()):
			compare(expected[i], actual[i], "%s[%d]" % [path, i])
	elif expected != actual:
		_fail("%s：值不一致 expected=%s actual=%s" % [path, str(expected), str(actual)])


func _parse_ok(text: String) -> Variant:
	var r: Dictionary = StrictJson.parse(text)
	_expect(r["ok"], "應解析成功：%s（%s）" % [text, r["error"]])
	return r["value"]


func _expect_reject(text: String, label: String) -> void:
	var r: Dictionary = StrictJson.parse(text)
	_expect(not r["ok"], "應拒絕：%s" % label)
	if not r["ok"]:
		_expect(str(r["error"]) != "", "拒絕時須附位置訊息：%s" % label)


func _test_strict_json() -> void:
	var v: Variant = _parse_ok("{\"a\": 1, \"b\": [0, -1], \"c\": \"0.25\", \"d\": true, \"e\": null}")
	compare({"a": 1, "b": [0, -1], "c": "0.25", "d": true, "e": null}, v, "strict_json.basic")
	var big: Variant = _parse_ok("[9007199254740993, 9223372036854775807, -9223372036854775808, -9007199254740993]")
	compare([TWO_POW_53_PLUS_1, INT64_MAX_VALUE, INT64_MIN_VALUE, -TWO_POW_53_PLUS_1], big, "strict_json.big")
	compare("é\u4e2d😀\n", _parse_ok("\"\\u00e9\\u4e2d\\ud83d\\ude00\\n\""), "strict_json.unicode")
	_expect_reject("{\"bad\": 1.5}", "裸小數 1.5")
	_expect_reject("{\"bad\": 1e5}", "科學記號 1e5")
	_expect_reject("[-0.0]", "負小數")
	_expect_reject("[9223372036854775808]", "超過 int64 max")
	_expect_reject("[-9223372036854775809]", "低於 int64 min")
	_expect_reject("[01]", "前導 0")
	_expect_reject("{\"a\": 1, \"a\": 2}", "重複鍵")
	_expect_reject("[1,]", "尾逗號")
	var rf: Dictionary = StrictJson.parse("{\"bad\": 1.5}")
	_expect(String(rf["error"]).contains("1.5") and String(rf["error"]).contains("第 1 行"), "浮點錯誤須指出內容與位置")
	var allowed: Dictionary = StrictJson.parse("[1.25]", true)
	_expect(allowed["ok"], "allow_json_float=true 時可通過")


func _read_json(path: String) -> Dictionary:
	if path == "":
		return {"ok": false, "value": null, "error": "找不到檔案"}
	return StrictJson.parse(FileAccess.get_file_as_string(path))


func _test_smoke_golden() -> void:
	var gpath: String = RepoPaths.golden_path(SMOKE_GOLDEN_NAME)
	_expect(gpath != "", "找不到黃金檔 %s" % SMOKE_GOLDEN_NAME)
	var gr: Dictionary = _read_json(gpath)
	_expect(gr["ok"], "黃金檔解析失敗：%s" % gr["error"])
	if not gr["ok"]:
		return
	var golden: Dictionary = gr["value"]
	# 64-bit 邊界：黃金檔值與 GDScript 常數逐一相等。
	var expected_bounds: Dictionary = {
		"zero": 0,
		"minus_one": -1,
		"two_pow_53_plus_1": TWO_POW_53_PLUS_1,
		"minus_two_pow_53_minus_1": -TWO_POW_53_PLUS_1,
		"int64_max": INT64_MAX_VALUE,
		"int64_min": INT64_MIN_VALUE,
	}
	compare(expected_bounds, golden["int_boundaries"], "m0_smoke.int_boundaries")
	# 資料檔：實際計算 SHA-256 與頂層鍵數。
	var names: PackedStringArray = RepoPaths.list_data_json()
	_expect(names.size() == EXPECTED_DATA_FILE_COUNT, "data/*.json 應有 %d 檔，實際 %d" % [EXPECTED_DATA_FILE_COUNT, names.size()])
	var actual_files: Dictionary = {}
	for n in names:
		var p: String = RepoPaths.data_path(n)
		var r: Dictionary = _read_json(p)
		_expect(r["ok"], "data/%s 解析失敗（含裸浮點）：%s" % [n, r["error"]])
		if r["ok"]:
			actual_files[n] = {
				"sha256": FileAccess.get_sha256(p),
				"top_level_key_count": (r["value"] as Dictionary).size(),
			}
	compare(golden["data_files"], actual_files, "m0_smoke.data_files")


# ---------------------------------------------------------------- M1

func _load_golden(file_name: String) -> Variant:
	var gpath: String = RepoPaths.golden_path(file_name)
	_expect(gpath != "", "找不到黃金檔 %s" % file_name)
	var r: Dictionary = _read_json(gpath)
	_expect(r["ok"], "%s 解析失敗：%s" % [file_name, r["error"]])
	if not r["ok"]:
		return null
	return r["value"]


func _run_suite(file_name: String, suite: Callable) -> void:
	var g: Variant = _load_golden(file_name)
	if g == null:
		return
	var extra: Array = []
	var actual: Variant = suite.call(g, extra)
	for e in extra:
		_fail("%s：%s" % [file_name, e])
	compare(g, actual, file_name.trim_suffix(".json"))
	print("[%s] %s 比對完成" % [file_name.get_slice("_", 0).to_upper(), file_name])


func _test_m1() -> void:
	_run_suite("m1_mul_div.json", M1Suites.run_mul_div)
	_run_suite("m1_rounding_matrix.json", M1Suites.run_rounding)
	_run_suite("m1_intfrac.json", M1Suites.run_intfrac)
	_run_suite("m1_sea_routes.json", M1Suites.run_sea_routes)
	_run_suite("m1_tie_break.json", M1Suites.run_tie_break)
	_run_suite("m1_voyage_ticks.json", M1Suites.run_voyage)
	var extra: Array = []
	M1Suites.run_phase1_fixed_point(extra)
	for e in extra:
		_fail(e)
	_checks += 1


func _test_m2() -> void:
	_run_suite("m2_ledger.json", M2Suites.run_ledger)
	_run_suite("m2_pricing.json", M2Suites.run_pricing)
	_run_suite("m2_warehouse.json", M2Suites.run_warehouse)
	var extra: Array = []
	_checks += M2Suites.run_bigint_checks(extra)
	_checks += M2Suites.run_tamper_checks(extra)
	for e in extra:
		_fail(e)


func _only_filter() -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(ONLY_ARG_PREFIX):
			return a.trim_prefix(ONLY_ARG_PREFIX)
	return ""


func _test_m3a(only: String) -> void:
	if only == "" or only == "market":
		_run_suite("m3a_market.json", M3ASuites.run_market)
	if only == "" or only == "settlement":
		_run_suite("m3a_settlement.json", M3ASuites.run_settlement)
	if only == "" or only == "lighterage":
		_run_suite("m3a_lighterage.json", M3ASuites.run_lighterage)
	if only == "" or only == "hull_repair":
		_run_suite("m3a_hull_repair.json", M3ASuites.run_hull_repair)


func _test_m3b(only: String) -> void:
	if only == "" or only == "fleet":
		_run_suite("m3b_fleet.json", M3BSuites.run_fleet)
	if only == "" or only == "population":
		_run_suite("m3b_population.json", M3BSuites.run_population)
		var extra: Array = []
		_checks += M3BSuites.run_big_frac_checks(extra)
		for e in extra:
			_fail(e)
	if only == "" or only == "trader_advisor":
		_run_suite("m3b_trader_advisor.json", M3BSuites.run_trader_advisor)
		var extra_ta: Array = []
		_checks += M3BSuites.run_bigint_root_and_round_checks(extra_ta)
		for e in extra_ta:
			_fail(e)


func _test_m4a(only: String) -> void:
	if only == "" or only == "buy_orders":
		_run_suite("m4a_buy_orders.json", M4ASuites.run_buy_orders)
	if only == "" or only == "auto_route":
		_run_suite("m4a_auto_route.json", M4ASuites.run_auto_route)
	if only == "" or only == "construction":
		_run_suite("m4a_construction.json", M4ASuites.run_construction)
	if only == "" or only == "shipbuilding":
		_run_suite("m4a_shipbuilding.json", M4ASuites.run_shipbuilding)


func _test_m4b(only: String) -> void:
	if only == "" or only == "trader_planner":
		_run_suite("m4b_trader_planner.json", M4BSuites.run_trader_planner)
	if only == "" or only == "trader_liner_expansion":
		_run_suite("m4b_trader_liner_expansion.json", M4BSuites.run_trader_liner_expansion)
	if only == "" or only == "trader_dispatch":
		_run_suite("m4b_trader_dispatch.json", M4BSuites.run_trader_dispatch)


func _test_m4c(only: String) -> void:
	if only == "" or only == "accounting":
		_run_suite("m4c_accounting.json", M4CSuites.run_accounting)
	if only == "" or only == "broker_intel":
		_run_suite("m4c_broker_intel.json", M4CSuites.run_broker_intel)
	if only == "" or only == "merchant_advisor":
		_run_suite("m4c_merchant_advisor.json", M4CSuites.run_merchant_advisor)
	if only == "" or only == "simulation":
		_run_suite("m4c_simulation.json", M4CSuites.run_simulation)


func _test_m5(only: String) -> void:
	if only == "" or only == "city_expansion":
		_run_suite("m5_city_expansion.json", M5Suites.run_city_expansion)
	if only == "" or only == "world_data":
		_run_suite("m5_world_data.json", M5Suites.run_world_data)
	if only == "" or only == "world":
		_run_suite("m5_world_16city.json", M5Suites.run_world)
