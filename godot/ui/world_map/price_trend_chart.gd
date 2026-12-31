extends Control
## M6 / G34B 歷史走勢折線圖自訂繪圖元件：
## 1. 支援雙線價格走勢（market_price_raw / owner_price_raw）與單線財務歷史（value）；
## 2. 支援 value_decimals（銀兩 2 位 0.00／計數 0 位純整數，絕不顯示 .0）與 unit_suffix（兩、艘、座、棟）；
## 3. 支援負值動態 Y 軸上下界，跨越零值時繪製 0.00（或 0）虛線基準線；
## 4. 嚴格防呆 Day 0 單點與平線情狀（絕不出現除零錯誤）。

const Accounting = preload("res://core/economy/accounting.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const CHART_HEIGHT_PX: float = 186.0
const PAD_LEFT: float = 96.0
const PAD_RIGHT: float = 16.0
const PAD_TOP: float = 14.0
const PAD_BOTTOM: float = 26.0
const GRID_STEPS: int = 3
const AXIS_FONT_SIZE: int = 12
const MIN_ASSET_Y_SPAN_PCT: int = 5 # 資產／庫銀折線圖 Y 軸最小跨距（百分比整數，避免極小波動畫成峭壁，待定佔位）

var _points: Array = []
var _money_scale: int = 100
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _ref_avg_raw: int = -1
var _base_price_raw: int = -1
var _empty_text: String = "尚無本港逐日走勢紀錄"
var _primary_label: String = ""
var _secondary_label: String = ""
var _value_decimals: int = 2
var _unit_suffix: String = "兩"
var _allow_negative: bool = false
var _primary_color := Color("#2B2623")
var _primary_node_color := Color("#9C7A44")
var _min_span_pct: float = 0.0


func _init() -> void:
	custom_minimum_size = Vector2(0.0, CHART_HEIGHT_PX)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mouse_filter = Control.MOUSE_FILTER_PASS


func set_value_format(value_decimals: int = 2, unit_suffix: String = "兩", allow_negative: bool = false) -> void:
	_value_decimals = maxi(0, value_decimals)
	_unit_suffix = unit_suffix
	_allow_negative = allow_negative
	queue_redraw()


func set_min_span_pct(pct: float) -> void:
	_min_span_pct = maxf(0.0, pct)
	queue_redraw()


func set_primary_colors(line_color: Color, node_color: Color) -> void:
	_primary_color = line_color
	_primary_node_color = node_color
	queue_redraw()


func set_series(
		points: Array,
		money_scale: int,
		assets: AssetProvider,
		tb: ThemeBuilder,
		ref_avg_raw: int = -1,
		base_price_raw: int = -1,
		empty_text: String = "尚無本港逐日走勢紀錄",
		primary_label: String = "",
		secondary_label: String = "",
		value_decimals: int = 2,
		unit_suffix: String = "兩",
		allow_negative: bool = false) -> void:
	_points = points.duplicate(true)
	_money_scale = maxi(1, money_scale)
	_assets = assets
	_tb = tb
	_ref_avg_raw = ref_avg_raw
	_base_price_raw = base_price_raw
	_empty_text = empty_text
	_primary_label = primary_label
	_secondary_label = secondary_label
	_value_decimals = maxi(0, value_decimals)
	_unit_suffix = unit_suffix
	_allow_negative = allow_negative
	tooltip_text = ""
	queue_redraw()


func _extract_primary(pt: Dictionary) -> Array:
	if pt.has("value") and pt["value"] != null:
		var v: int = int(pt["value"])
		if _allow_negative or v >= 0:
			return [true, v]
		return [false, 0]
	if pt.has("market_price_raw") and pt["market_price_raw"] != null:
		var mp: int = int(pt["market_price_raw"])
		if _allow_negative or mp >= 0:
			return [true, mp]
		return [false, 0]
	if pt.has("price_raw") and pt["price_raw"] != null:
		var px: int = int(pt["price_raw"])
		if _allow_negative or px >= 0:
			return [true, px]
	return [false, 0]


func _extract_secondary(pt: Dictionary) -> Array:
	if pt.has("owner_price_raw") and pt["owner_price_raw"] != null:
		var op: int = int(pt["owner_price_raw"])
		if _allow_negative or op >= 0:
			return [true, op]
	return [false, 0]


func _format_int_with_comma(v: int) -> String:
	var neg: bool = v < 0
	var s: String = str(absi(v))
	var out: String = ""
	var n: int = s.length()
	for i in range(n):
		if i > 0 and (n - i) % 3 == 0:
			out += ","
		out += s[i]
	return ("-" + out) if neg else out


func _format_value(raw_val: int, with_unit: bool = false) -> String:
	var num_s: String = ""
	if _value_decimals <= 0:
		if _money_scale == 1:
			num_s = _format_int_with_comma(raw_val)
		else:
			var rounded_i: int = (raw_val + (_money_scale / 2)) / _money_scale if raw_val >= 0 else (raw_val - (_money_scale / 2)) / _money_scale
			num_s = _format_int_with_comma(rounded_i)
	else:
		var raw_s: String = Accounting.PureFormat.format_money_raw(raw_val, _money_scale, _value_decimals)
		var neg: bool = raw_s.begins_with("-")
		var body: String = raw_s.substr(1) if neg else raw_s
		var dot_pos: int = body.find(".")
		var int_part: String = body.substr(0, dot_pos) if dot_pos >= 0 else body
		var frac_part: String = body.substr(dot_pos) if dot_pos >= 0 else ""
		var grouped: String = ""
		var ilen: int = int_part.length()
		for i in range(ilen):
			if i > 0 and (ilen - i) % 3 == 0:
				grouped += ","
			grouped += int_part[i]
		num_s = ("-" if neg else "") + grouped + frac_part
	if with_unit and not _unit_suffix.is_empty():
		return "%s %s" % [num_s, _unit_suffix]
	return num_s


func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseMotion) or _points.is_empty():
		return
	var mm: InputEventMouseMotion = event as InputEventMouseMotion
	var pw: float = maxf(24.0, size.x - PAD_LEFT - PAD_RIGHT)
	var rel_x: float = clampf(mm.position.x - PAD_LEFT, 0.0, pw)
	var n: int = _points.size()
	var idx: int = 0 if n <= 1 else clampi(int(roundf((rel_x / pw) * float(n - 1))), 0, n - 1)
	var pt: Dictionary = _points[idx] as Dictionary
	var day_idx: int = int(pt.get("day", idx))
	var lines: PackedStringArray = PackedStringArray([_format_day_axis_label(day_idx)])
	var p1: Array = _extract_primary(pt)
	if bool(p1[0]):
		var mp_lbl: String = _primary_label if not _primary_label.is_empty() else "市價"
		lines.append("%s：%s" % [mp_lbl, _format_value(int(p1[1]), true)])
	var p2: Array = _extract_secondary(pt)
	if bool(p2[0]):
		var op_lbl: String = _secondary_label if not _secondary_label.is_empty() else "帳簿"
		lines.append("%s：%s" % [op_lbl, _format_value(int(p2[1]), true)])
	tooltip_text = "\n".join(lines)


func point_count() -> int:
	return _points.size()


func last_series() -> Array:
	return _points.duplicate(true)


func _draw() -> void:
	if _assets == null or _tb == null or size.x < 80.0 or size.y < 60.0:
		return

	var axis_c := Color("#6E5C4B")
	var grid_c := Color(0.773, 0.722, 0.620, 0.55)
	var ink_sub := Color("#2B2623")
	var own_c := Color("#3B6E5C")
	var base_c := Color(0.43, 0.36, 0.29, 0.72)
	var ref_c := Color("#A63D33")
	var zero_c := Color("#8E261E")

	var pw: float = maxf(24.0, size.x - PAD_LEFT - PAD_RIGHT)
	var ph: float = maxf(24.0, size.y - PAD_TOP - PAD_BOTTOM)

	if _points.is_empty():
		draw_string(
			_tb.body_font(),
			Vector2(PAD_LEFT, PAD_TOP + ph * 0.5 + 5.0),
			_empty_text,
			HORIZONTAL_ALIGNMENT_CENTER,
			pw,
			14,
			ink_sub
		)
		return

	var has_any: bool = false
	var min_raw: int = 0
	var max_raw: int = 0
	for pt_v in _points:
		var pt: Dictionary = pt_v as Dictionary
		var p1: Array = _extract_primary(pt)
		if bool(p1[0]):
			var v1: int = int(p1[1])
			if not has_any:
				has_any = true
				min_raw = v1
				max_raw = v1
			else:
				if v1 < min_raw:
					min_raw = v1
				if v1 > max_raw:
					max_raw = v1
		var p2: Array = _extract_secondary(pt)
		if bool(p2[0]):
			var v2: int = int(p2[1])
			if not has_any:
				has_any = true
				min_raw = v2
				max_raw = v2
			else:
				if v2 < min_raw:
					min_raw = v2
				if v2 > max_raw:
					max_raw = v2

	if _base_price_raw >= 0:
		if not has_any:
			has_any = true
			min_raw = _base_price_raw
			max_raw = _base_price_raw
		else:
			if _base_price_raw < min_raw:
				min_raw = _base_price_raw
			if _base_price_raw > max_raw:
				max_raw = _base_price_raw
	if _ref_avg_raw >= 0:
		if not has_any:
			has_any = true
			min_raw = _ref_avg_raw
			max_raw = _ref_avg_raw
		else:
			if _ref_avg_raw < min_raw:
				min_raw = _ref_avg_raw
			if _ref_avg_raw > max_raw:
				max_raw = _ref_avg_raw

	if not has_any:
		draw_string(
			_tb.body_font(),
			Vector2(PAD_LEFT, PAD_TOP + ph * 0.5 + 5.0),
			_empty_text,
			HORIZONTAL_ALIGNMENT_CENTER,
			pw,
			14,
			ink_sub
		)
		return

	var y_lo_raw: int = 0
	var y_hi_raw: int = 0
	if _value_decimals <= 0 and _money_scale == 1:
		var pad_i: int = 1 if max_raw == min_raw else maxi(1, (max_raw - min_raw) / 10)
		y_lo_raw = (min_raw - pad_i) if (_allow_negative and min_raw < 0) else maxi(0, min_raw - pad_i)
		y_hi_raw = max_raw + pad_i
		if y_hi_raw - y_lo_raw < GRID_STEPS:
			y_hi_raw = y_lo_raw + GRID_STEPS
		var rem_i: int = (y_hi_raw - y_lo_raw) % GRID_STEPS
		if rem_i != 0:
			y_hi_raw += (GRID_STEPS - rem_i)
	else:
		var span_abs: int = absi(max_raw - min_raw)
		var base_pad: int = maxi(_money_scale, absi(max_raw) / 10)
		var pad_raw: int = base_pad if max_raw == min_raw else maxi(1, span_abs / 10)
		if _allow_negative and min_raw < 0:
			y_lo_raw = min_raw - pad_raw
			y_hi_raw = max_raw + pad_raw
			if max_raw < 0 and y_hi_raw < 0:
				y_hi_raw = maxi(y_hi_raw, 0)
		else:
			y_lo_raw = maxi(0, min_raw - pad_raw)
			y_hi_raw = maxi(y_lo_raw + _money_scale, max_raw + pad_raw)
		if _min_span_pct > 0.0 and has_any:
			var ref_mag: int = maxi(_money_scale, maxi(absi(max_raw), absi(min_raw)))
			var min_span_raw: int = maxi(_money_scale, int(roundf(float(ref_mag) * _min_span_pct / 100.0)))
			if (y_hi_raw - y_lo_raw) < min_span_raw:
				var mid_raw: int = (y_lo_raw + y_hi_raw) / 2
				var half_s: int = min_span_raw / 2
				if _allow_negative or mid_raw >= half_s:
					y_lo_raw = mid_raw - half_s
					y_hi_raw = y_lo_raw + min_span_raw
				else:
					y_lo_raw = 0
					y_hi_raw = min_span_raw

	var span_raw: int = maxi(1, y_hi_raw - y_lo_raw)

	var num_font: Font = _tb.numeric_font()
	for i in range(GRID_STEPS + 1):
		var gy: float = PAD_TOP + ph * (float(i) / float(GRID_STEPS))
		draw_line(Vector2(PAD_LEFT, gy), Vector2(PAD_LEFT + pw, gy), grid_c, 1.0)
		var tick_raw: int = y_hi_raw - int((float(span_raw) * float(i)) / float(GRID_STEPS))
		if i == GRID_STEPS:
			tick_raw = y_lo_raw
		elif i == 0:
			tick_raw = y_hi_raw
		var lbl_s: String = _format_value(tick_raw, false)
		draw_string(
			num_font,
			Vector2(4.0, gy + 4.0),
			lbl_s,
			HORIZONTAL_ALIGNMENT_RIGHT,
			PAD_LEFT - 12.0,
			AXIS_FONT_SIZE,
			ink_sub
		)

	draw_line(Vector2(PAD_LEFT, PAD_TOP + ph), Vector2(PAD_LEFT + pw, PAD_TOP + ph), axis_c, 1.3)
	draw_line(Vector2(PAD_LEFT, PAD_TOP), Vector2(PAD_LEFT, PAD_TOP + ph), axis_c, 1.3)

	# 跨越正負值時繪製 0.00（或 0）虛線基準線
	if _allow_negative and y_lo_raw < 0 and y_hi_raw > 0:
		var zy: float = PAD_TOP + ph * (1.0 - float(0 - y_lo_raw) / float(span_raw))
		draw_dashed_line(Vector2(PAD_LEFT, zy), Vector2(PAD_LEFT + pw, zy), Color(zero_c.r, zero_c.g, zero_c.b, 0.78), 1.3, 5.0, true)
		var z_ly: float = (zy + 13.0) if (zy - 12.0 < PAD_TOP) else (zy - 4.0)
		var z_lbl: String = "0" if _value_decimals <= 0 else ("0." + "0".repeat(_value_decimals))
		draw_string(num_font, Vector2(PAD_LEFT + pw - 50.0, z_ly), z_lbl, HORIZONTAL_ALIGNMENT_RIGHT, 48.0, 12, zero_c)

	if _base_price_raw >= 0:
		var by: float = PAD_TOP + ph * (1.0 - float(_base_price_raw - y_lo_raw) / float(span_raw))
		draw_dashed_line(Vector2(PAD_LEFT, by), Vector2(PAD_LEFT + pw, by), base_c, 1.2, 4.0, true)
		var base_ly: float = (by + 14.0) if (by - 14.0 < PAD_TOP) else (by - 5.0)
		draw_string(_tb.body_font(), Vector2(PAD_LEFT + pw - 52.0, base_ly), "基準價", HORIZONTAL_ALIGNMENT_RIGHT, 50.0, 12, Color("#5C4938"))

	if _ref_avg_raw >= 0:
		var ry: float = PAD_TOP + ph * (1.0 - float(_ref_avg_raw - y_lo_raw) / float(span_raw))
		draw_dashed_line(Vector2(PAD_LEFT, ry), Vector2(PAD_LEFT + pw, ry), ref_c, 1.4, 5.0, true)
		var ref_ly: float = (ry + 14.0) if (ry - 14.0 < PAD_TOP) else (ry - 5.0)
		draw_string(_tb.body_font(), Vector2(PAD_LEFT + 6.0, ref_ly), "持倉均價", HORIZONTAL_ALIGNMENT_LEFT, 68.0, 12, ref_c)

	var n: int = _points.size()
	var mkt_pts: Array = []
	var own_pts: Array = []
	for idx in range(n):
		var pt: Dictionary = _points[idx] as Dictionary
		var px: float = PAD_LEFT + (pw * 0.5 if n == 1 else pw * (float(idx) / float(n - 1)))
		var p1: Array = _extract_primary(pt)
		if bool(p1[0]):
			var my: float = PAD_TOP + ph * (1.0 - float(int(p1[1]) - y_lo_raw) / float(span_raw))
			mkt_pts.append(Vector2(px, my))
		var p2: Array = _extract_secondary(pt)
		if bool(p2[0]):
			var oy: float = PAD_TOP + ph * (1.0 - float(int(p2[1]) - y_lo_raw) / float(span_raw))
			own_pts.append(Vector2(px, oy))

	if n == 1:
		if not mkt_pts.is_empty():
			var mp0: Vector2 = mkt_pts[0] as Vector2
			draw_line(Vector2(PAD_LEFT, mp0.y), Vector2(PAD_LEFT + pw, mp0.y), Color(_primary_color.r, _primary_color.g, _primary_color.b, 0.45), 1.6, true)
			draw_circle(mp0, 4.5, _primary_node_color)
			draw_arc(mp0, 4.5, 0.0, TAU, 16, _primary_color, 1.4, true)
		if not own_pts.is_empty():
			var op0: Vector2 = own_pts[0] as Vector2
			draw_circle(op0, 3.2, own_c)
	else:
		if own_pts.size() >= 2:
			for i in range(own_pts.size() - 1):
				draw_dashed_line(own_pts[i] as Vector2, own_pts[i + 1] as Vector2, own_c, 2.0, 5.0, true)
		for p_v in own_pts:
			draw_circle(p_v as Vector2, 2.6, own_c)
		if mkt_pts.size() >= 2:
			for i in range(mkt_pts.size() - 1):
				draw_line(mkt_pts[i] as Vector2, mkt_pts[i + 1] as Vector2, _primary_color, 2.5, true)
		if mkt_pts.size() <= 45:
			for p_v2 in mkt_pts:
				var pv: Vector2 = p_v2 as Vector2
				draw_circle(pv, 3.0, _primary_node_color)
				draw_arc(pv, 3.0, 0.0, TAU, 12, _primary_color, 1.1, true)
		elif not mkt_pts.is_empty():
			var p_first: Vector2 = mkt_pts[0] as Vector2
			var p_last: Vector2 = mkt_pts[mkt_pts.size() - 1] as Vector2
			draw_circle(p_first, 3.5, _primary_node_color)
			draw_arc(p_first, 3.5, 0.0, TAU, 12, _primary_color, 1.2, true)
			draw_circle(p_last, 3.5, _primary_node_color)
			draw_arc(p_last, 3.5, 0.0, TAU, 12, _primary_color, 1.2, true)

	# X 軸天數標籤（支援開局前 30 日友善標記，零英文 Day / 斜線）
	var d_first: int = int((_points[0] as Dictionary).get("day", 0))
	var d_last: int = int((_points[n - 1] as Dictionary).get("day", 0))
	draw_string(num_font, Vector2(PAD_LEFT, size.y - 6.0), _format_day_axis_label(d_first), HORIZONTAL_ALIGNMENT_LEFT, -1.0, AXIS_FONT_SIZE, ink_sub)
	if n > 1:
		draw_string(num_font, Vector2(PAD_LEFT + pw - 86.0, size.y - 6.0), _format_day_axis_label(d_last), HORIZONTAL_ALIGNMENT_RIGHT, 86.0, AXIS_FONT_SIZE, ink_sub)


static func _format_day_axis_label(day_idx: int) -> String:
	if day_idx >= 0:
		return "第%d日" % (day_idx + 1)
	return "開局前%d日" % (absi(day_idx) + 1)
