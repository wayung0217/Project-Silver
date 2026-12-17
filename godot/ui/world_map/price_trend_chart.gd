extends Control
## M6 批次三「30 天雙線價格走勢圖」自訂繪圖元件：
## 1. 宣紙格子網底＋純整數 Y 軸價格刻度（tnum 等寬字型）＋ X 軸天數刻度；
## 2. 本港市場／牙行歷史收盤價（朱紅實線）對比玩家帳簿記錄價（靛藍虛線），並選配持倉均價參考線；
## 3. 嚴格防呆 Day 0 單點與平線情狀（絕不出現 n - 1 == 0 除零錯誤）。

const Accounting = preload("res://core/economy/accounting.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const CHART_HEIGHT_PX: float = 168.0
const PAD_LEFT: float = 52.0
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


func _init() -> void:
	custom_minimum_size = Vector2(0.0, CHART_HEIGHT_PX)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL


func set_series(
		points: Array,
		money_scale: int,
		assets: AssetProvider,
		tb: ThemeBuilder,
		ref_avg_raw: int = -1) -> void:
	_points = points.duplicate(true)
	_money_scale = maxi(1, money_scale)
	_assets = assets
	_tb = tb
	_ref_avg_raw = ref_avg_raw
	queue_redraw()


func point_count() -> int:
	return _points.size()


func last_series() -> Array:
	return _points.duplicate(true)


func _draw() -> void:
	if _assets == null or _tb == null or size.x < 80.0 or size.y < 60.0:
		return

	var bg_c: Color = _assets.color_of("parchment_card_wash")
	var axis_c: Color = _assets.color_of("ledger_rule")
	var grid_c: Color = Color(axis_c.r, axis_c.g, axis_c.b, 0.34)
	var ink_sub: Color = _assets.color_of("secondary_ink")
	var mkt_c: Color = _assets.color_of("chart_market_red")
	var own_c: Color = _assets.color_of("chart_owner_blue")
	var ref_c: Color = _assets.color_of("bronze_gold")

	# 宣紙淡墨烏絲欄底圖（去除封閉 1px 網頁框線，僅保留底欄與軸線）
	draw_rect(Rect2(Vector2.ZERO, size), Color(bg_c.r, bg_c.g, bg_c.b, 0.55), true)
	draw_line(Vector2(0.0, size.y - 1.0), Vector2(size.x, size.y - 1.0), Color(axis_c.r, axis_c.g, axis_c.b, 0.55), 1.0)

	var pw: float = maxf(24.0, size.x - PAD_LEFT - PAD_RIGHT)
	var ph: float = maxf(24.0, size.y - PAD_TOP - PAD_BOTTOM)
	var plot_rect := Rect2(Vector2(PAD_LEFT, PAD_TOP), Vector2(pw, ph))
	draw_rect(plot_rect, Color(0.97, 0.945, 0.895, 0.65), true)

	if _points.is_empty():
		draw_string(
			_tb.body_font(),
			Vector2(PAD_LEFT + 14.0, PAD_TOP + ph * 0.5 + 5.0),
			"暫無歷史報價",
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			13,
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
	if _ref_avg_raw >= 0:
		if min_raw < 0 or _ref_avg_raw < min_raw:
			min_raw = _ref_avg_raw
		if max_raw < 0 or _ref_avg_raw > max_raw:
			max_raw = _ref_avg_raw

	if min_raw < 0:
		draw_string(
			_tb.body_font(),
			Vector2(PAD_LEFT + 14.0, PAD_TOP + ph * 0.5 + 5.0),
			"暫無歷史報價",
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			13,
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
		var lbl_s: String = Accounting.PureFormat.format_money_raw(tick_raw, _money_scale, 1)
		draw_string(
			num_font,
			Vector2(4.0, gy + 4.0),
			lbl_s,
			HORIZONTAL_ALIGNMENT_RIGHT,
			PAD_LEFT - 8.0,
			AXIS_FONT_SIZE,
			ink_sub
		)

	draw_line(Vector2(PAD_LEFT, PAD_TOP + ph), Vector2(PAD_LEFT + pw, PAD_TOP + ph), axis_c, 1.2)
	draw_line(Vector2(PAD_LEFT, PAD_TOP), Vector2(PAD_LEFT, PAD_TOP + ph), axis_c, 1.2)

	if _ref_avg_raw >= 0:
		var ry: float = PAD_TOP + ph * (1.0 - float(_ref_avg_raw - y_lo_raw) / float(span_raw))
		draw_dashed_line(Vector2(PAD_LEFT, ry), Vector2(PAD_LEFT + pw, ry), ref_c, 1.2, 5.0, true)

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
			draw_line(Vector2(PAD_LEFT, mp0.y), Vector2(PAD_LEFT + pw, mp0.y), Color(mkt_c.r, mkt_c.g, mkt_c.b, 0.55), 1.5, true)
			draw_circle(mp0, 4.0, mkt_c)
		if not own_pts.is_empty():
			var op0: Vector2 = own_pts[0]
			draw_circle(op0, 3.0, own_c)
	else:
		if own_pts.size() >= 2:
			for i in range(own_pts.size() - 1):
				draw_dashed_line(own_pts[i] as Vector2, own_pts[i + 1] as Vector2, own_c, 2.0, 5.0, true)
		for p_v in own_pts:
			draw_circle(p_v as Vector2, 2.5, own_c)
		if mkt_pts.size() >= 2:
			for i in range(mkt_pts.size() - 1):
				draw_line(mkt_pts[i] as Vector2, mkt_pts[i + 1] as Vector2, mkt_c, 2.2, true)
		for p_v2 in mkt_pts:
			draw_circle(p_v2 as Vector2, 2.8, mkt_c)

	# X 軸天數標籤
	var d_first: int = int((_points[0] as Dictionary).get("day", 0))
	var d_last: int = int((_points[n - 1] as Dictionary).get("day", 0))
	draw_string(num_font, Vector2(PAD_LEFT, size.y - 6.0), "第%d日" % (d_first + 1), HORIZONTAL_ALIGNMENT_LEFT, -1.0, AXIS_FONT_SIZE, ink_sub)
	if n > 1:
		draw_string(num_font, Vector2(PAD_LEFT + pw - 52.0, size.y - 6.0), "第%d日" % (d_last + 1), HORIZONTAL_ALIGNMENT_RIGHT, 52.0, AXIS_FONT_SIZE, ink_sub)
