extends Control
## M6 批次三「30 天雙線價格走勢圖」自訂繪圖元件：
## 1. 宣紙格子網底＋純整數 Y 軸價格刻度（tnum 等寬字型）＋ X 軸天數刻度；
## 2. 本港市場／牙行歷史收盤價（朱紅實線）對比玩家帳簿記錄價（靛藍虛線），並選配持倉均價參考線；
## 3. 嚴格防呆 Day 0 單點與平線情狀（絕不出現 n - 1 == 0 除零錯誤）。

const Accounting = preload("res://core/economy/accounting.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const CHART_HEIGHT_PX: float = 186.0
const PAD_LEFT: float = 66.0
const PAD_RIGHT: float = 12.0
const PAD_TOP: float = 12.0
const PAD_BOTTOM: float = 24.0
const GRID_STEPS: int = 3
const AXIS_FONT_SIZE: int = 12

var _points: Array = []
var _money_scale: int = 100
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _ref_avg_raw: int = -1
var _base_price_raw: int = -1
var _empty_text: String = "尚無本港逐日走勢紀錄"
var _primary_label: String = ""
var _secondary_label: String = ""


func _init() -> void:
	custom_minimum_size = Vector2(0.0, CHART_HEIGHT_PX)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mouse_filter = Control.MOUSE_FILTER_PASS


func set_series(
		points: Array,
		money_scale: int,
		assets: AssetProvider,
		tb: ThemeBuilder,
		ref_avg_raw: int = -1,
		base_price_raw: int = -1,
		empty_text: String = "尚無本港逐日走勢紀錄",
		primary_label: String = "",
		secondary_label: String = "") -> void:
	_points = points.duplicate(true)
	_money_scale = maxi(1, money_scale)
	_assets = assets
	_tb = tb
	_ref_avg_raw = ref_avg_raw
	_base_price_raw = base_price_raw
	_empty_text = empty_text
	_primary_label = primary_label
	_secondary_label = secondary_label
	tooltip_text = ""
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseMotion) or _points.is_empty():
		return
	var mm: InputEventMouseMotion = event as InputEventMouseMotion
	var pw: float = maxf(24.0, size.x - PAD_LEFT - PAD_RIGHT)
	var rel_x: float = clampf(mm.position.x - PAD_LEFT, 0.0, pw)
	var n: int = _points.size()
	var idx: int = 0 if n <= 1 else clampi(int(roundf((rel_x / pw) * float(n - 1))), 0, n - 1)
	var pt: Dictionary = _points[idx] as Dictionary
	var day_num: int = int(pt.get("day", idx)) + 1
	var lines: PackedStringArray = PackedStringArray(["第 %d 日" % day_num])
	var mp: int = int(pt.get("market_price_raw", -1))
	if mp >= 0:
		var mp_lbl: String = _primary_label if not _primary_label.is_empty() else "市價"
		lines.append("%s：%s 兩" % [mp_lbl, Accounting.PureFormat.format_money_raw(mp, _money_scale, 2)])
	var op: int = int(pt.get("owner_price_raw", -1))
	if op >= 0:
		var op_lbl: String = _secondary_label if not _secondary_label.is_empty() else "帳簿"
		lines.append("%s：%s 兩" % [op_lbl, Accounting.PureFormat.format_money_raw(op, _money_scale, 2)])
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
	var mkt_c := Color("#2B2623")
	var mkt_node_c := Color("#9C7A44")
	var own_c := Color("#3B6E5C")
	var base_c := Color(0.43, 0.36, 0.29, 0.72)
	var ref_c := Color("#A63D33")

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

	var min_raw: int = -1
	var max_raw: int = -1
	for pt_v in _points:
		var pt: Dictionary = pt_v
		var mp: int = int(pt.get("market_price_raw", -1))
		if mp >= 0:
			if min_raw < 0 or mp < min_raw:
				min_raw = mp
			if max_raw < 0 or mp > max_raw:
				max_raw = mp
		var op: int = int(pt.get("owner_price_raw", -1))
		if op >= 0:
			if min_raw < 0 or op < min_raw:
				min_raw = op
			if max_raw < 0 or op > max_raw:
				max_raw = op
	if _base_price_raw >= 0:
		if min_raw < 0 or _base_price_raw < min_raw:
			min_raw = _base_price_raw
		if max_raw < 0 or _base_price_raw > max_raw:
			max_raw = _base_price_raw
	if _ref_avg_raw >= 0:
		if min_raw < 0 or _ref_avg_raw < min_raw:
			min_raw = _ref_avg_raw
		if max_raw < 0 or _ref_avg_raw > max_raw:
			max_raw = _ref_avg_raw

	if min_raw < 0:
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

	var pad_raw: int = maxi(_money_scale, max_raw / 10) if max_raw == min_raw else maxi(1, (max_raw - min_raw) / 10)
	var y_lo_raw: int = maxi(0, min_raw - pad_raw)
	var y_hi_raw: int = maxi(y_lo_raw + 1, max_raw + pad_raw)
	var span_raw: int = maxi(1, y_hi_raw - y_lo_raw)

	var num_font: Font = _tb.numeric_font()
	for i in range(GRID_STEPS + 1):
		var gy: float = PAD_TOP + ph * (float(i) / float(GRID_STEPS))
		draw_line(Vector2(PAD_LEFT, gy), Vector2(PAD_LEFT + pw, gy), grid_c, 1.0)
		var tick_raw: int = y_hi_raw - (span_raw * i) / GRID_STEPS
		var lbl_s: String = Accounting.PureFormat.format_money_raw(tick_raw, _money_scale, 2)
		draw_string(
			num_font,
			Vector2(2.0, gy + 4.0),
			lbl_s,
			HORIZONTAL_ALIGNMENT_RIGHT,
			PAD_LEFT - 8.0,
			AXIS_FONT_SIZE,
			ink_sub
		)

	draw_line(Vector2(PAD_LEFT, PAD_TOP + ph), Vector2(PAD_LEFT + pw, PAD_TOP + ph), axis_c, 1.3)
	draw_line(Vector2(PAD_LEFT, PAD_TOP), Vector2(PAD_LEFT, PAD_TOP + ph), axis_c, 1.3)

	if _base_price_raw >= 0:
		var by: float = PAD_TOP + ph * (1.0 - float(_base_price_raw - y_lo_raw) / float(span_raw))
		draw_dashed_line(Vector2(PAD_LEFT, by), Vector2(PAD_LEFT + pw, by), base_c, 1.2, 4.0, true)
		var base_ly: float = (by + 13.0) if (by - 12.0 < PAD_TOP) else (by - 4.0)
		draw_string(_tb.body_font(), Vector2(PAD_LEFT + pw - 42.0, base_ly), "基準價", HORIZONTAL_ALIGNMENT_RIGHT, 40.0, 11, Color("#5C4938"))

	if _ref_avg_raw >= 0:
		var ry: float = PAD_TOP + ph * (1.0 - float(_ref_avg_raw - y_lo_raw) / float(span_raw))
		draw_dashed_line(Vector2(PAD_LEFT, ry), Vector2(PAD_LEFT + pw, ry), ref_c, 1.4, 5.0, true)
		var ref_ly: float = (ry + 13.0) if (ry - 12.0 < PAD_TOP) else (ry - 4.0)
		draw_string(_tb.body_font(), Vector2(PAD_LEFT + 4.0, ref_ly), "持倉均價", HORIZONTAL_ALIGNMENT_LEFT, 56.0, 11, ref_c)

	var n: int = _points.size()
	var mkt_pts: Array = []
	var own_pts: Array = []
	for idx in range(n):
		var pt: Dictionary = _points[idx]
		var px: float = PAD_LEFT + (pw * 0.5 if n == 1 else pw * (float(idx) / float(n - 1)))
		var mp: int = int(pt.get("market_price_raw", -1))
		if mp >= 0:
			var my: float = PAD_TOP + ph * (1.0 - float(mp - y_lo_raw) / float(span_raw))
			mkt_pts.append(Vector2(px, my))
		var op: int = int(pt.get("owner_price_raw", -1))
		if op >= 0:
			var oy: float = PAD_TOP + ph * (1.0 - float(op - y_lo_raw) / float(span_raw))
			own_pts.append(Vector2(px, oy))

	if n == 1:
		if not mkt_pts.is_empty():
			var mp0: Vector2 = mkt_pts[0]
			draw_line(Vector2(PAD_LEFT, mp0.y), Vector2(PAD_LEFT + pw, mp0.y), Color(mkt_c.r, mkt_c.g, mkt_c.b, 0.45), 1.6, true)
			draw_circle(mp0, 4.5, mkt_node_c)
			draw_arc(mp0, 4.5, 0.0, TAU, 16, mkt_c, 1.4, true)
		if not own_pts.is_empty():
			var op0: Vector2 = own_pts[0]
			draw_circle(op0, 3.2, own_c)
	else:
		if own_pts.size() >= 2:
			for i in range(own_pts.size() - 1):
				draw_dashed_line(own_pts[i] as Vector2, own_pts[i + 1] as Vector2, own_c, 2.0, 5.0, true)
		for p_v in own_pts:
			draw_circle(p_v as Vector2, 2.6, own_c)
		if mkt_pts.size() >= 2:
			for i in range(mkt_pts.size() - 1):
				draw_line(mkt_pts[i] as Vector2, mkt_pts[i + 1] as Vector2, mkt_c, 2.5, true)
		for p_v2 in mkt_pts:
			var pv: Vector2 = p_v2 as Vector2
			draw_circle(pv, 3.0, mkt_node_c)
			draw_arc(pv, 3.0, 0.0, TAU, 12, mkt_c, 1.1, true)

	# X 軸天數標籤
	var d_first: int = int((_points[0] as Dictionary).get("day", 0))
	var d_last: int = int((_points[n - 1] as Dictionary).get("day", 0))
	draw_string(num_font, Vector2(PAD_LEFT, size.y - 6.0), "第%d日" % (d_first + 1), HORIZONTAL_ALIGNMENT_LEFT, -1.0, AXIS_FONT_SIZE, ink_sub)
	if n > 1:
		draw_string(num_font, Vector2(PAD_LEFT + pw - 64.0, size.y - 6.0), "第%d日" % (d_last + 1), HORIZONTAL_ALIGNMENT_RIGHT, 64.0, AXIS_FONT_SIZE, ink_sub)

