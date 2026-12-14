extends RefCounted
## M1 黃金檔重算：依黃金檔內的輸入欄位，用 GDScript 實作重新計算，回傳與黃金檔同形狀的結果。
## 由 golden_runner.gd 與黃金檔逐欄位比對；錯誤以 Python 例外類別名字串表示。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const WORLD_MAP_FILE: String = "world_map.json"


static func _frac_out(f: PackedInt64Array) -> Variant:
	return [f[0], f[1]]


static func _frac_in(a: Array) -> PackedInt64Array:
	return PackedInt64Array([a[0], a[1]])


## 取出並清除錯誤：無錯誤回傳 ""。
static func _err() -> String:
	return Int128Math.take_error()


static func _val_or_null(v: int) -> Variant:
	if _err() != "":
		return null
	return v


# ---------------------------------------------------------------- mul_div / div

static func run_mul_div(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var rows: Array = []
	for r in g["mul_div"]:
		Int128Math.clear_error()
		var fl: Variant = _val_or_null(Int128Math.mul_div_floor(r[0], r[1], r[2]))
		var ce: Variant = _val_or_null(Int128Math.mul_div_ceil(r[0], r[1], r[2]))
		rows.append([r[0], r[1], r[2], fl, ce])
	out["mul_div"] = rows
	var drows: Array = []
	for r in g["div"]:
		Int128Math.clear_error()
		var fl: Variant = _val_or_null(Int128Math.div_floor(r[0], r[1]))
		var ce: Variant = _val_or_null(Int128Math.div_ceil(r[0], r[1]))
		drows.append([r[0], r[1], fl, ce])
	out["div"] = drows
	for r in g["zero_div"]:
		Int128Math.clear_error()
		Int128Math.mul_div_floor(r[0], r[1], 0)
		if _err() != "ZeroDivisionError":
			fails.append("mul_div 除數 0 應報 ZeroDivisionError：%s" % str(r))
		Int128Math.div_ceil(r[0], 0)
		if _err() != "ZeroDivisionError":
			fails.append("div 除數 0 應報 ZeroDivisionError：%s" % str(r))
	# 不支援的除數（int64 最小值）必須明確報錯。
	Int128Math.clear_error()
	Int128Math.mul_div_floor(Int128Math.INT64_MAX, 3, Int128Math.INT64_MIN)
	if _err() == "":
		fails.append("除數為 int64 最小值應報錯")
	return out


# ---------------------------------------------------------------- 捨入矩陣

static func run_rounding(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var prec: Dictionary = FixedPoint.load_precision()
	if not prec["ok"]:
		fails.append("載入 precision 失敗：%s" % prec["error"])
		return out
	out["precision"] = {"money_scale": prec["money_scale"], "qty_scale": prec["qty_scale"]}
	var ms: int = prec["money_scale"]
	var qs: int = prec["qty_scale"]
	var mrows: Array = []
	for r in g["money_from_fraction"]:
		Int128Math.clear_error()
		var v: int = FixedPoint.money_from_fraction(r[0], r[1], ms, FixedPoint.rounding_from_text(r[2]))
		mrows.append([r[0], r[1], r[2], _val_or_null(v)])
	out["money_from_fraction"] = mrows
	var qrows: Array = []
	for r in g["qty_from_fraction"]:
		Int128Math.clear_error()
		var f: Variant = _val_or_null(FixedPoint.qty_from_fraction_floor(r[0], r[1], qs))
		var c: Variant = _val_or_null(FixedPoint.qty_from_fraction_ceil(r[0], r[1], qs))
		qrows.append([r[0], r[1], f, c])
	out["qty_from_fraction"] = qrows
	var rrows: Array = []
	for r in g["money_apply_rate"]:
		Int128Math.clear_error()
		var v: int = FixedPoint.money_apply_rate(r[0], r[1], r[2], FixedPoint.rounding_from_text(r[3]))
		rrows.append([r[0], r[1], r[2], r[3], _val_or_null(v)])
	out["money_apply_rate"] = rrows
	var drows: Array = []
	for r in g["decimal_to_raw"]:
		Int128Math.clear_error()
		var v: int = FixedPoint.decimal_to_raw(r[0], r[1])
		drows.append([r[0], r[1], _val_or_null(v)])
	out["decimal_to_raw"] = drows
	# precision 校驗防呆。
	for bad in [{"money_scale": 0, "qty_scale": 1000}, {"qty_scale": 1000}, {"money_scale": "100", "qty_scale": 1000}, "x"]:
		if FixedPoint.validate_precision(bad)["ok"]:
			fails.append("precision 應拒絕：%s" % str(bad))
	return out


# ---------------------------------------------------------------- IntFrac

static func _frac_or_err(f: PackedInt64Array) -> Variant:
	var e: String = _err()
	if e != "" or not IntFrac.is_valid(f):
		return e if e != "" else "Error"
	return _frac_out(f)


static func run_intfrac(g: Dictionary, _fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var make_rows: Array = []
	for r in g["make"]:
		Int128Math.clear_error()
		make_rows.append([r[0], r[1], _frac_or_err(IntFrac.make(r[0], r[1]))])
	out["make"] = make_rows
	var ops: Array = []
	for r in g["ops"]:
		Int128Math.clear_error()
		var x: PackedInt64Array = PackedInt64Array([r[1], r[2]])
		var y: PackedInt64Array = PackedInt64Array([r[3], r[4]])
		var res: Variant
		match r[0]:
			"add": res = _frac_or_err(IntFrac.add(x, y))
			"sub": res = _frac_or_err(IntFrac.sub(x, y))
			"mul": res = _frac_or_err(IntFrac.mul(x, y))
			"div": res = _frac_or_err(IntFrac.div(x, y))
			"cmp": res = IntFrac.cmp(x, y)
			_: res = "unknown_op"
		ops.append([r[0], r[1], r[2], r[3], r[4], res])
	out["ops"] = ops
	var un: Array = []
	for r in g["unary"]:
		Int128Math.clear_error()
		var x: PackedInt64Array = PackedInt64Array([r[1], r[2]])
		var v: int = IntFrac.floor_int(x) if r[0] == "floor" else IntFrac.ceil_int(x)
		un.append([r[0], r[1], r[2], _val_or_null(v)])
	out["unary"] = un
	var dec: Array = []
	for r in g["parse_decimal"]:
		Int128Math.clear_error()
		dec.append([r[0], _frac_or_err(FixedPoint.parse_decimal(r[0]))])
	out["parse_decimal"] = dec
	return out


# ---------------------------------------------------------------- 海圖

static func _route_out(res: Dictionary) -> Variant:
	if not res["ok"]:
		return res["error"]
	var route: Dictionary = res["route"]
	var segs: Array = []
	for s in route["segments"]:
		segs.append(_frac_out(s["dist"]))
	return {
		"node_path": route["node_path"],
		"segments": segs,
		"total": _frac_out(route["total"]),
		"wear": _frac_out(route["wear_ratio"]),
	}


static func run_chart_case(c: Dictionary) -> Dictionary:
	var out: Dictionary = c.duplicate(true)
	var built: Dictionary = SeaChart.create_from_spec(c["nodes"], c["lanes"])
	if not built["ok"]:
		out["chart_error"] = built["error"]
		out["queries"] = []
		return out
	out["chart_error"] = null
	var chart: RefCounted = built["chart"]
	var qs: Array = []
	for q in c["queries"]:
		qs.append([q[0], q[1], _route_out(chart.shortest_route(q[0], q[1]))])
	out["queries"] = qs
	return out


static func load_world_chart(fails: Array) -> RefCounted:
	var path: String = RepoPaths.data_path(WORLD_MAP_FILE)
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(path))
	if not r["ok"]:
		fails.append("world_map.json 解析失敗：%s" % r["error"])
		return null
	var built: Dictionary = SeaChart.create_from_world_map(r["value"])
	if not built["ok"]:
		fails.append("world_map.json 建圖失敗：%s" % built["error"])
		return null
	return built["chart"]


static func run_sea_routes(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var chart: RefCounted = load_world_chart(fails)
	if chart != null:
		var rc: Dictionary = out["real_chart"]
		rc["ports"] = chart.list_port_ids()
		rc["waypoints"] = chart.list_waypoint_ids()
		var qs: Array = []
		for q in g["real_chart"]["queries"]:
			qs.append([q[0], q[1], _route_out(chart.shortest_route(q[0], q[1]))])
		rc["queries"] = qs
	out["wear_chart"] = run_chart_case(g["wear_chart"])
	return out


static func run_tie_break(g: Dictionary, _fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var cases: Array = []
	for c in g["cases"]:
		cases.append(run_chart_case(c))
	out["cases"] = cases
	return out


# ---------------------------------------------------------------- 航行

static func _speed_of(entry: Dictionary) -> PackedInt64Array:
	if entry["speed_text"] != null:
		return FixedPoint.parse_decimal(String(entry["speed_text"]))
	return _frac_in(entry["speed"])


static func run_voyage(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var chart: RefCounted = load_world_chart(fails)
	if chart == null:
		return out
	var ports: Array = chart.list_port_ids()
	var pairs: Array = []
	for o in ports:
		for d in ports:
			if o != d:
				pairs.append([o, d])
	var routes: Dictionary = {}
	for p in pairs:
		var res: Dictionary = chart.shortest_route(p[0], p[1])
		if not res["ok"]:
			fails.append("航路失敗 %s→%s：%s" % [p[0], p[1], res["error"]])
			return out
		routes["%s->%s" % [p[0], p[1]]] = res["route"]
	var table: Array = []
	for e in g["ticks_table"]:
		Int128Math.clear_error()
		var speed: PackedInt64Array = _speed_of(e)
		var ticks: Array = []
		for p in pairs:
			var r: Dictionary = routes["%s->%s" % [p[0], p[1]]]
			var t: Dictionary = SeaChart.compute_voyage_ticks(r["total"], speed, e["min_ticks"])
			ticks.append(t["value"] if t["ok"] else t["error"])
		table.append({
			"label": e["label"],
			"speed_text": e["speed_text"],
			"speed": _frac_out(speed),
			"min_ticks": e["min_ticks"],
			"ticks": ticks,
		})
	out["ticks_table"] = table
	var trajs: Array = []
	for t in g["trajectories"]:
		trajs.append(_run_trajectory(t, routes))
	out["trajectories"] = trajs
	var tick_rows: Array = []
	for r in g["tick_error_cases"]:
		Int128Math.clear_error()
		var tot: PackedInt64Array = IntFrac.make(r[0], r[1])
		var sp: PackedInt64Array = IntFrac.make(r[2], r[3])
		var res: Dictionary = SeaChart.compute_voyage_ticks(tot, sp, r[4])
		tick_rows.append([r[0], r[1], r[2], r[3], r[4], res["value"] if res["ok"] else res["error"]])
	out["tick_error_cases"] = tick_rows
	var first: Array = g["first_route"]
	var start_rows: Array = []
	for r in g["start_cases"]:
		var route: Dictionary
		if r[0] == "empty":
			route = {"segments": [], "total": IntFrac.zero()}
		else:
			route = routes["%s->%s" % [first[0], first[1]]]
		var res: Dictionary = SeaChart.voyage_start(route, r[1], IntFrac.make(r[2], r[3]), r[4])
		start_rows.append([r[0], r[1], r[2], r[3], r[4], "ok" if res["ok"] else res["error"]])
	out["start_cases"] = start_rows
	return out


static func _run_trajectory(t: Dictionary, routes: Dictionary) -> Dictionary:
	var out: Dictionary = t.duplicate(true)
	var route: Dictionary = routes["%s->%s" % [t["origin"], t["destination"]]]
	var speed: PackedInt64Array = _frac_in(t["speed"])
	var m: int = t["min_ticks"]
	var st: Dictionary = SeaChart.voyage_start(route, t["departed_tick"], speed, m)
	if not st["ok"]:
		out["start_eta"] = st["error"]
		return out
	var state: Dictionary = st["state"]
	out["start_eta"] = state["eta"]
	var steps: Array = []
	var k: int = 0
	var guard: int = t["arrival_step"] + 5
	while k < guard:
		var adv: Dictionary = SeaChart.voyage_advance(state, m)
		k += 1
		if not adv["ok"]:
			steps.append(adv["error"])
			break
		if adv["arrived"]:
			break
		state = adv["state"]
		steps.append([
			state["remaining_total"][0], state["remaining_total"][1], state["seg_idx"],
			state["remaining_seg"][0], state["remaining_seg"][1], state["eta"],
		])
	out["steps"] = steps
	out["arrival_step"] = k
	return out


# ---------------------------------------------------------------- 既有 Python 黃金檔 phase1_fixed_point.json

static func run_phase1_fixed_point(fails: Array) -> void:
	var path: String = RepoPaths.golden_path("phase1_fixed_point.json")
	if path == "":
		fails.append("找不到 tests/golden/phase1_fixed_point.json")
		return
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(path))
	if not r["ok"]:
		fails.append("phase1_fixed_point.json 解析失敗：%s" % r["error"])
		return
	var g: Dictionary = r["value"]
	var ms: int = g["initial_state"]["money_scale"]
	var qs: int = g["initial_state"]["qty_scale"]
	var expected: Dictionary = g["expected_result"]["results"]
	var actual: Dictionary = {}
	for op in g["operations"]:
		Int128Math.clear_error()
		var v: int = 0
		match op["op"]:
			"money_from_fraction":
				v = FixedPoint.money_from_fraction(op["numerator"], op["denominator"], ms, FixedPoint.rounding_from_text(op["rounding"]))
			"money_apply_rate":
				v = FixedPoint.money_apply_rate(op["base_raw"], op["rate_num"], op["rate_den"], FixedPoint.rounding_from_text(op["rounding"]))
			"qty_from_fraction_floor":
				v = FixedPoint.qty_from_fraction_floor(op["numerator"], op["denominator"], qs)
			_:
				fails.append("phase1_fixed_point 未知操作 %s" % op["op"])
		if _err() != "":
			fails.append("phase1_fixed_point %s 計算報錯" % op["id"])
		actual[op["id"]] = v
	for k in expected:
		if not actual.has(k) or actual[k] != expected[k]:
			fails.append("phase1_fixed_point.%s：expected=%s actual=%s" % [k, str(expected[k]), str(actual.get(k))])
	var split_sum: int = actual["op_tax_city_receives_split_part1"] + actual["op_tax_city_receives_split_part2"] + actual["op_tax_city_receives_split_part3"]
	var inv: bool = split_sum >= actual["op_tax_city_receives_split_single"]
	if inv != g["expected_result"]["invariants"]["split_tax_sum_gte_single_tax"]:
		fails.append("phase1_fixed_point 不變式不一致")
