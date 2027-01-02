class_name MacroStatsTableView
extends VBoxContainer
## G9C / G34B 雙邊宏觀統計共用組件（牙行分頁一「天下供需與價位統計」與帳房分頁二「商情私簿」共用）：
## 1. 頂部 20 項活躍貨品雙排圖示選擇器（M7-3 物件池原地更新，嚴禁跨 Tick 拆毀按鈕）；
## 2. 左欄 43%：素宣紙 2×2 規格卡（零盒中盒、UIInkDivider 分隔）＋ 紅格折線圖（UI_Chart_PaperGrid_Frame 合法例外一）；
## 3. 右欄 57%：私簿 8 欄含左側勾選框與快捷鈕（全選／僅商棧港／清空）；牙行公簿 7 欄（16px 獨立捲軸軌道）；
## 4. 全程零大型裸 StyleBoxFlat、零 UIBeadGauge、零黑名單符號（無斜線、管線、中圓點、句號）。

const Accounting = preload("res://core/economy/accounting.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const PriceTrendChart = preload("res://ui/world_map/price_trend_chart.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

signal state_changed(scope_id: String, period_id: String, sort_id: String)
signal selection_changed(selected_port_ids: Array)

const SCOPE_PORT: String = "port"
const SCOPE_PLAYER: String = "player"
const SCOPE_DIFF: String = "diff"

const PERIOD_CURRENT: String = "current"
const PERIOD_DAYS_30: String = "days_30"
const PERIOD_DAYS_360: String = "days_360"
const PERIOD_ALL_TIME: String = "all_time"

const SORT_AGE: String = "age"
const SORT_PRICE: String = "price"
const SORT_NET: String = "net"

const DEFAULT_GOOD_ID: String = "rice"
const GOOD_CHIP_COLS: int = 10
const GOOD_CHIP_H_PX: int = 32
const SCROLL_GUTTER_PX: int = 16
const ROW_H_PX: int = 32
const ROW_H_PRIVATE_PX: int = 34
const ROW_SEP_PX: int = 0
const COL_GAP_PX: int = 6
const CHK_COL_W_PX: float = 30.0
const MONEY_DECIMALS: int = 2

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_POS := Color("#1F5E46")
const INK_NEG := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")

## 8 欄比例（第 0 欄為「選」勾選欄，固定 30px；其餘 7 欄隨寬度比例展開）
const COL_RATIOS: Array[float] = [1.28, 0.92, 0.64, 0.64, 0.72, 0.64, 0.86]
const HDR_LABELS_7: PackedStringArray = [
	"海港",
	"市價",
	"日產",
	"日耗",
	"日淨",
	"急單",
	"時效",
]

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _allow_scope_switch: bool = true

var _scope_id: String = SCOPE_PORT
var _period_id: String = PERIOD_DAYS_30
var _sort_id: String = SORT_AGE
var _selected_good_id: String = DEFAULT_GOOD_ID

var _private_intel_provider: Callable = Callable()
var _port_name_provider: Callable = Callable()
var _has_explicit_selection: bool = false
var _checked_port_ids: Dictionary = {}
var _updating_checks: bool = false

var _scope_bar: UITabBar = null
var _coverage_lbl: Label = null
var _hint_lbl: Label = null
var _good_grid: GridContainer = null
var _good_btn_pool: Array[Dictionary] = []

var _spec_title_lbls: Array[Label] = []
var _spec_val_lbls: Array[Label] = []
var _spec_sub1_lbl: Label = null
var _spec_sub_lbl: Label = null
var _spec_sub3_lbl: Label = null
var _spec_sub4_lbl: Label = null

var _period_bar: UITabBar = null
var _chart_sub_lbl: Label = null
var _legend_lbl: Label = null
var _chart: PriceTrendChart = null

var _r_title_lbl: Label = null
var _quick_sel_box: HBoxContainer = null
var _btn_sel_all: Button = null
var _btn_sel_wh: Button = null
var _btn_sel_clear: Button = null
var _sort_bar: UITabBar = null
var _hdr_chk_lbl: Label = null
var _scroll: ScrollContainer = null
var _rows_vbox: VBoxContainer = null
var _row_pool: Array[Dictionary] = []
var _empty_lbl: Label = null
var _btn_toggle_unknown: Button = null
var _show_unknown_ports: bool = false
var _unknown_toggle_label_base: String = "舊錄港口"
var _last_data: Dictionary = {}
var _last_known_rows: Array = []
var _footer_lbl: Label = null

var _row_sb_empty: StyleBoxEmpty = null
var _chip_sb_normal: StyleBoxTexture = null
var _chip_sb_hover: StyleBoxTexture = null
var _chip_sb_active: StyleBoxTexture = null
var _quick_btn_sb_norm: StyleBoxTexture = null
var _quick_btn_sb_hov: StyleBoxTexture = null


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		allow_scope_switch: bool = true,
		initial_scope: String = SCOPE_PORT) -> void:
	_assets = assets
	_tb = tb
	_allow_scope_switch = allow_scope_switch
	_scope_id = initial_scope if allow_scope_switch else SCOPE_PLAYER
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 6)

	_row_sb_empty = StyleBoxEmpty.new()
	_row_sb_empty.content_margin_left = 4.0
	_row_sb_empty.content_margin_right = 4.0
	_row_sb_empty.content_margin_top = 2.0
	_row_sb_empty.content_margin_bottom = 2.0

	_chip_sb_normal = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [6, 6, 3, 3], Color(0.95, 0.93, 0.90, 1.0))
	_chip_sb_hover = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [6, 6, 3, 3], Color(1.10, 1.08, 1.04, 1.0))
	_chip_sb_active = _assets.build_configured_stylebox("UI_Tab_Active_Bronze", [6, 6, 3, 3], Color(0.96, 0.92, 0.85, 1.0))

	_quick_btn_sb_norm = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [8, 8, 2, 2], Color(1.0, 1.0, 1.0, 1.0), "compact")
	_quick_btn_sb_hov = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [8, 8, 2, 2], Color(1.14, 1.10, 1.05, 1.0), "compact")

	_build_top_controls()
	_build_good_selector()
	_build_main_split()


func set_private_intel_provider(filtered_cb: Callable, port_name_cb: Callable = Callable()) -> void:
	_private_intel_provider = filtered_cb
	_port_name_provider = port_name_cb


func _scrub_text(raw: String) -> String:
	var s: String = raw
	s = s.replace("　｜　", "　")
	s = s.replace("｜", " ")
	s = s.replace("|", " ")
	s = s.replace("／", " ")
	s = s.replace("/", " ")
	s = s.replace("・", "　")
	s = s.replace("·", "　")
	s = s.replace("。", "")
	return s.strip_edges()


func _format_int_comma(v: int) -> String:
	var neg: bool = v < 0
	var s: String = str(absi(v))
	var out: String = ""
	var n: int = s.length()
	for i in range(n):
		if i > 0 and (n - i) % 3 == 0:
			out += ","
		out += s[i]
	return ("-" + out) if neg else out


func _format_money_comma(raw_val: int, m_scale: int, decimals: int = MONEY_DECIMALS) -> String:
	var raw_s: String = Accounting.PureFormat.format_money_raw(raw_val, maxi(1, m_scale), decimals)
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
	return ("-" if neg else "") + grouped + frac_part


func _port_name_of(pid: String, fallback: String = "") -> String:
	if _port_name_provider.is_valid():
		var nm: String = String(_port_name_provider.call(pid))
		if not nm.is_empty():
			return nm
	if not fallback.is_empty():
		var f: String = fallback
		var br: int = f.find("［")
		if br >= 0:
			f = f.substr(0, br)
		return f.strip_edges()
	return pid


func _build_top_controls() -> void:
	var top_bar := HBoxContainer.new()
	top_bar.name = "MacroTopControls"
	top_bar.add_theme_constant_override("separation", 12)
	add_child(top_bar)

	if _allow_scope_switch:
		_scope_bar = UITabBar.new()
		_scope_bar.name = "MacroScopeTabBar"
		_scope_bar.custom_minimum_size = Vector2(486.0, 34.0)
		_scope_bar.setup(_assets, _tb, [
			{"id": SCOPE_PORT, "label": "本所牙行公簿"},
			{"id": SCOPE_PLAYER, "label": "本號獨家私簿"},
			{"id": SCOPE_DIFF, "label": "公私情報對照"},
		], _scope_idx_of(_scope_id), true, 34, 12)
		_scope_bar.tab_changed.connect(_on_scope_tab_changed)
		top_bar.add_child(_scope_bar)

	_coverage_lbl = Label.new()
	_coverage_lbl.name = "MacroCoverageLabel"
	_coverage_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_coverage_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if _allow_scope_switch else HORIZONTAL_ALIGNMENT_LEFT
	_coverage_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_coverage_lbl.add_theme_font_size_override("font_size", 13)
	_coverage_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_coverage_lbl)
	top_bar.add_child(_coverage_lbl)

	# 冗長提示文字隱藏，改置於標題 Tooltip
	_hint_lbl = Label.new()
	_hint_lbl.name = "MacroHintLabel"
	_hint_lbl.visible = false
	_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_lbl.add_theme_font_size_override("font_size", 12)
	_hint_lbl.add_theme_color_override("font_color", INK_SUB)
	add_child(_hint_lbl)


func _build_good_selector() -> void:
	_good_grid = GridContainer.new()
	_good_grid.name = "MacroGoodSelectorGrid"
	_good_grid.columns = GOOD_CHIP_COLS
	_good_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_good_grid.add_theme_constant_override("h_separation", 4)
	_good_grid.add_theme_constant_override("v_separation", 4)
	add_child(_good_grid)


func _ensure_good_chips(goods_list: Array) -> void:
	if _good_grid == null:
		return
	var act_fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB"))
	var inact_fg: Color = _assets.color_of("wood_well_text", Color("#EDE4D3"))
	while _good_btn_pool.size() < goods_list.size():
		var btn := Button.new()
		btn.custom_minimum_size = Vector2(0.0, float(GOOD_CHIP_H_PX))
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.focus_mode = Control.FOCUS_NONE
		btn.clip_text = true
		btn.add_theme_font_size_override("font_size", 14)
		btn.add_theme_constant_override("outline_size", 0)
		btn.add_theme_stylebox_override("normal", _chip_sb_normal)
		btn.add_theme_stylebox_override("hover", _chip_sb_hover)
		btn.add_theme_stylebox_override("pressed", _chip_sb_active)
		btn.add_theme_color_override("font_color", inact_fg)
		btn.add_theme_color_override("font_hover_color", act_fg)
		btn.add_theme_color_override("font_pressed_color", act_fg)
		var slot_idx: int = _good_btn_pool.size()
		btn.pressed.connect(func() -> void: _on_good_chip_pressed(slot_idx))
		_good_grid.add_child(btn)
		_good_btn_pool.append({"btn": btn, "good_id": ""})
	for i in range(_good_btn_pool.size()):
		var entry: Dictionary = _good_btn_pool[i]
		var btn: Button = entry["btn"] as Button
		if i >= goods_list.size():
			btn.visible = false
			continue
		var gd: Dictionary = goods_list[i] as Dictionary
		var gid: String = String(gd.get("good_id", ""))
		entry["good_id"] = gid
		btn.visible = true
		btn.text = String(gd.get("name_zh", gid))
		var tex: Texture2D = _assets.get_good_texture(gid)
		if tex != null:
			btn.icon = tex
			btn.expand_icon = true
		var is_sel: bool = (gid == _selected_good_id)
		btn.add_theme_stylebox_override("normal", _chip_sb_active if is_sel else _chip_sb_normal)
		btn.add_theme_stylebox_override("hover", _chip_sb_active if is_sel else _chip_sb_hover)
		btn.add_theme_color_override("font_color", act_fg if is_sel else inact_fg)


func _on_good_chip_pressed(slot_idx: int) -> void:
	if slot_idx < 0 or slot_idx >= _good_btn_pool.size():
		return
	var gid: String = String(_good_btn_pool[slot_idx]["good_id"])
	if gid.is_empty() or gid == _selected_good_id:
		return
	_selected_good_id = gid
	state_changed.emit(_scope_id, _period_id, _sort_id)


func _make_compact_quick_btn(btn_name: String, label_txt: String, on_press: Callable) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_txt
	btn.custom_minimum_size = Vector2(0.0, 26.0)
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", 14)
	btn.add_theme_constant_override("outline_size", 0)
	btn.add_theme_stylebox_override("normal", _quick_btn_sb_norm)
	btn.add_theme_stylebox_override("hover", _quick_btn_sb_hov)
	btn.add_theme_stylebox_override("pressed", _quick_btn_sb_norm)
	var ivory: Color = _assets.color_of("hud_text_ivory", Color("#F5EFE2"))
	btn.add_theme_color_override("font_color", ivory)
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.97, 0.90))
	btn.add_theme_color_override("font_pressed_color", Color(0.88, 0.83, 0.75))
	UIMotion.attach_button_feedback(btn)
	btn.pressed.connect(on_press)
	return btn


func _build_spec_cell(ci: int) -> VBoxContainer:
	var cv := VBoxContainer.new()
	cv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cv.add_theme_constant_override("separation", 3)
	cv.mouse_filter = Control.MOUSE_FILTER_PASS

	var tl := Label.new()
	tl.add_theme_font_size_override("font_size", 12)
	tl.add_theme_color_override("font_color", INK_SUB)
	tl.clip_text = true
	cv.add_child(tl)

	var vl := Label.new()
	vl.add_theme_font_size_override("font_size", 16 if ci == 0 else 14)
	vl.add_theme_color_override("font_color", INK_DARK)
	vl.clip_text = false
	vl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tb.apply_bold_numeric_font(vl)
	cv.add_child(vl)

	var sl := Label.new()
	sl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sl.add_theme_font_size_override("font_size", 12)
	sl.add_theme_color_override("font_color", INK_BRONZE if ci == 1 else INK_SUB)
	_tb.apply_numeric_font(sl)
	cv.add_child(sl)

	_spec_title_lbls.append(tl)
	_spec_val_lbls.append(vl)
	if ci == 0:
		_spec_sub1_lbl = sl
	elif ci == 1:
		_spec_sub_lbl = sl
	elif ci == 2:
		_spec_sub3_lbl = sl
	elif ci == 3:
		_spec_sub4_lbl = sl
	return cv


func _build_main_split() -> void:
	var split := HBoxContainer.new()
	split.name = "MacroMainSplit"
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 10)
	add_child(split)

	# ── 左欄（約 43%）：素宣紙 2×2 供需規格卡（零盒中盒）＋ 紅格走勢折線圖 ──
	var left_col := VBoxContainer.new()
	left_col.name = "MacroLeftColumn"
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 0.43
	left_col.add_theme_constant_override("separation", 8)
	split.add_child(left_col)

	var spec_frame := UIPaperGridFrame.new()
	spec_frame.name = "MacroSummaryCardFrame"
	spec_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spec_frame.setup(_assets, _tb, [], false)
	left_col.add_child(spec_frame)

	var spec_body: VBoxContainer = spec_frame.body_container()
	spec_body.add_theme_constant_override("separation", 8)
	_spec_title_lbls.clear()
	_spec_val_lbls.clear()

	var row_top := HBoxContainer.new()
	row_top.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row_top.add_theme_constant_override("separation", 16)
	row_top.add_child(_build_spec_cell(0))
	row_top.add_child(_build_spec_cell(1))
	spec_body.add_child(row_top)

	var spec_div := UIInkDivider.new()
	spec_div.setup(_assets, 4, 1)
	spec_body.add_child(spec_div)

	var row_bot := HBoxContainer.new()
	row_bot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row_bot.add_theme_constant_override("separation", 16)
	row_bot.add_child(_build_spec_cell(2))
	row_bot.add_child(_build_spec_cell(3))
	spec_body.add_child(row_bot)

	# 紅格宣紙例外一：商情走勢折線圖
	var chart_frame := UIPaperGridFrame.new()
	chart_frame.name = "MacroChartPaperFrame"
	chart_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chart_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chart_frame.setup(_assets, _tb, [], true)
	left_col.add_child(chart_frame)

	var c_body: VBoxContainer = chart_frame.body_container()
	c_body.add_theme_constant_override("separation", 6)

	var c_top := HBoxContainer.new()
	c_top.add_theme_constant_override("separation", 8)
	c_body.add_child(c_top)

	_period_bar = UITabBar.new()
	_period_bar.name = "MacroPeriodTabBar"
	_period_bar.custom_minimum_size = Vector2(272.0, 30.0)
	_period_bar.setup(_assets, _tb, [
		{"id": PERIOD_DAYS_30, "label": "近 30 日"},
		{"id": PERIOD_DAYS_360, "label": "近 1 年"},
		{"id": PERIOD_ALL_TIME, "label": "開局至今"},
	], 0, true, 30, 8)
	_period_bar.tab_changed.connect(_on_period_tab_changed)
	c_top.add_child(_period_bar)

	_chart_sub_lbl = Label.new()
	_chart_sub_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chart_sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_chart_sub_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_chart_sub_lbl.add_theme_font_size_override("font_size", 12)
	_chart_sub_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_chart_sub_lbl)
	c_top.add_child(_chart_sub_lbl)

	_legend_lbl = Label.new()
	_legend_lbl.add_theme_font_size_override("font_size", 12)
	_legend_lbl.add_theme_color_override("font_color", INK_BRONZE)
	c_body.add_child(_legend_lbl)

	_chart = PriceTrendChart.new()
	_chart.name = "MacroTrendChart"
	_chart.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_chart.custom_minimum_size = Vector2(0.0, 178.0)
	c_body.add_child(_chart)

	# ── 右欄（約 57%）：18 港商訊明細表（私簿 8 欄含勾選框、公簿 7 欄） ──
	var right_frame := UIPaperGridFrame.new()
	right_frame.name = "MacroStatsPaperFrame"
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 0.57
	right_frame.setup(_assets, _tb, [], false)
	split.add_child(right_frame)

	var r_body: VBoxContainer = right_frame.body_container()
	r_body.add_theme_constant_override("separation", 4)

	var r_top := HBoxContainer.new()
	r_top.add_theme_constant_override("separation", 6)
	r_body.add_child(r_top)

	_r_title_lbl = Label.new()
	_r_title_lbl.text = "已知商訊明細"
	_r_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_r_title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_r_title_lbl.clip_text = true
	_r_title_lbl.mouse_filter = Control.MOUSE_FILTER_STOP
	_r_title_lbl.tooltip_text = "市舶舊錄港不混計於即時均價統計，待商船親訪或郵袋傳回後自動更新"
	_r_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_r_title_lbl.add_theme_font_size_override("font_size", 13)
	_r_title_lbl.add_theme_color_override("font_color", INK_DARK)
	r_top.add_child(_r_title_lbl)

	_quick_sel_box = HBoxContainer.new()
	_quick_sel_box.name = "MacroQuickSelectBox"
	_quick_sel_box.add_theme_constant_override("separation", 4)
	_quick_sel_box.visible = (_scope_id == SCOPE_PLAYER)
	r_top.add_child(_quick_sel_box)

	_btn_sel_all = _make_compact_quick_btn("BtnSelectAllPorts", "全選", _on_quick_select_all)
	_btn_sel_wh = _make_compact_quick_btn("BtnSelectWarehousePorts", "僅商棧港", _on_quick_select_warehouse)
	_btn_sel_clear = _make_compact_quick_btn("BtnClearPorts", "清空", _on_quick_select_clear)
	_quick_sel_box.add_child(_btn_sel_all)
	_quick_sel_box.add_child(_btn_sel_wh)
	_quick_sel_box.add_child(_btn_sel_clear)

	_sort_bar = UITabBar.new()
	_sort_bar.name = "MacroSortTabBar"
	_sort_bar.custom_minimum_size = Vector2(246.0, 28.0)
	_sort_bar.setup(_assets, _tb, [
		{"id": SORT_AGE, "label": "情報新舊"},
		{"id": SORT_PRICE, "label": "記錄市價"},
		{"id": SORT_NET, "label": "日淨供需"},
	], 0, true, 28, 6)
	_sort_bar.tab_changed.connect(_on_sort_tab_changed)
	r_top.add_child(_sort_bar)

	var r_div1 := UIInkDivider.new()
	r_div1.setup(_assets, 4, 2)
	r_body.add_child(r_div1)

	var hdr_margin := MarginContainer.new()
	hdr_margin.add_theme_constant_override("margin_left", 4)
	hdr_margin.add_theme_constant_override("margin_right", 4 + SCROLL_GUTTER_PX)
	r_body.add_child(hdr_margin)

	var hdr_row := HBoxContainer.new()
	hdr_row.name = "MacroHeaderRow"
	hdr_row.add_theme_constant_override("separation", COL_GAP_PX)
	hdr_margin.add_child(hdr_row)

	_hdr_chk_lbl = Label.new()
	_hdr_chk_lbl.text = "選"
	_hdr_chk_lbl.custom_minimum_size = Vector2(CHK_COL_W_PX, 22.0)
	_hdr_chk_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hdr_chk_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hdr_chk_lbl.visible = (_scope_id == SCOPE_PLAYER)
	_hdr_chk_lbl.add_theme_font_override("font", _tb.bold_font())
	_hdr_chk_lbl.add_theme_font_size_override("font_size", 12)
	_hdr_chk_lbl.add_theme_color_override("font_color", INK_BRONZE)
	hdr_row.add_child(_hdr_chk_lbl)

	for i in range(HDR_LABELS_7.size()):
		var hl := Label.new()
		hl.text = HDR_LABELS_7[i]
		hl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hl.size_flags_stretch_ratio = COL_RATIOS[i]
		hl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if i == 0 else HORIZONTAL_ALIGNMENT_RIGHT
		hl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		hl.clip_text = true
		hl.add_theme_font_override("font", _tb.bold_font())
		hl.add_theme_font_size_override("font_size", 12)
		hl.add_theme_color_override("font_color", INK_BRONZE)
		hdr_row.add_child(hl)

	var r_div2 := UIInkDivider.new()
	r_div2.setup(_assets, 4, 2)
	r_body.add_child(r_div2)

	_scroll = ScrollContainer.new()
	_scroll.name = "MacroTableScroll"
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	r_body.add_child(_scroll)

	var scroll_pad := MarginContainer.new()
	scroll_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_pad.add_theme_constant_override("margin_right", SCROLL_GUTTER_PX)
	_scroll.add_child(scroll_pad)

	_rows_vbox = VBoxContainer.new()
	_rows_vbox.name = "MacroRowsVBox"
	_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_vbox.add_theme_constant_override("separation", ROW_SEP_PX)
	scroll_pad.add_child(_rows_vbox)

	_empty_lbl = Label.new()
	_empty_lbl.name = "MacroEmptyLabel"
	_empty_lbl.text = "尚無商訊"
	_empty_lbl.visible = false
	_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_lbl.add_theme_font_size_override("font_size", 14)
	_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_rows_vbox.add_child(_empty_lbl)

	_btn_toggle_unknown = Button.new()
	_btn_toggle_unknown.name = "BtnToggleUnknownPorts"
	_btn_toggle_unknown.text = "展開%s（0）" % _unknown_toggle_label_base
	_btn_toggle_unknown.visible = false
	_btn_toggle_unknown.custom_minimum_size = Vector2(192.0, 28.0)
	_btn_toggle_unknown.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_btn_toggle_unknown.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_toggle_unknown, [12, 3], "compact")
	UIMotion.attach_button_feedback(_btn_toggle_unknown)
	_btn_toggle_unknown.pressed.connect(func() -> void:
		_show_unknown_ports = not _show_unknown_ports
		if not _last_data.is_empty():
			update_data(_last_data))
	r_body.add_child(_btn_toggle_unknown)

	var f_div := UIInkDivider.new()
	f_div.setup(_assets, 4, 2)
	r_body.add_child(f_div)

	_footer_lbl = Label.new()
	_footer_lbl.name = "MacroReconcileFooter"
	_footer_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_footer_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_footer_lbl.clip_text = true
	_footer_lbl.add_theme_font_override("font", _tb.bold_font())
	_footer_lbl.add_theme_font_size_override("font_size", 12)
	_footer_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_footer_lbl)
	r_body.add_child(_footer_lbl)


func _ensure_pool(needed: int) -> void:
	while _row_pool.size() < needed:
		var idx: int = _row_pool.size()
		var wrap := VBoxContainer.new()
		wrap.name = "MacroRowWrap_%d" % idx
		wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		wrap.add_theme_constant_override("separation", 0)

		var panel := PanelContainer.new()
		panel.name = "MacroRow_%d" % idx
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var row_h: int = ROW_H_PX if _allow_scope_switch else ROW_H_PRIVATE_PX
		panel.custom_minimum_size = Vector2(0.0, float(row_h))
		panel.add_theme_stylebox_override("panel", _row_sb_empty)
		wrap.add_child(panel)

		var hb := HBoxContainer.new()
		hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hb.add_theme_constant_override("separation", COL_GAP_PX)
		panel.add_child(hb)

		var chk_slot := CenterContainer.new()
		chk_slot.name = "ChkSlot"
		chk_slot.custom_minimum_size = Vector2(CHK_COL_W_PX, 24.0)
		chk_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		chk_slot.visible = (_scope_id == SCOPE_PLAYER)
		hb.add_child(chk_slot)

		var chk := CheckBox.new()
		chk.name = "PortCheck_%d" % idx
		chk.focus_mode = Control.FOCUS_NONE
		chk.toggled.connect(func(pressed_on: bool) -> void: _on_row_check_toggled(idx, pressed_on))
		chk_slot.add_child(chk)

		var lbls: Array[Label] = []
		for ci in range(HDR_LABELS_7.size()):
			var cl := Label.new()
			cl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cl.size_flags_stretch_ratio = COL_RATIOS[ci]
			cl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if ci == 0 else HORIZONTAL_ALIGNMENT_RIGHT
			cl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			cl.clip_text = true
			cl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			cl.add_theme_font_size_override("font_size", 12)
			cl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_numeric_font(cl)
			hb.add_child(cl)
			lbls.append(cl)

		var sep_line := HSeparator.new()
		sep_line.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sep_line.add_to_group("ui_decorative")
		var sl_sb := StyleBoxLine.new()
		sl_sb.color = Color(0.36, 0.29, 0.22, 0.16)
		sl_sb.thickness = 1
		sep_line.add_theme_stylebox_override("separator", sl_sb)
		wrap.add_child(sep_line)

		_rows_vbox.add_child(wrap)
		_row_pool.append({
			"wrap": wrap,
			"panel": panel,
			"chk_slot": chk_slot,
			"chk": chk,
			"labels": lbls,
			"port_id": "",
			"is_known": false,
		})


func _parse_first_int(txt: String, fallback: int = 0) -> int:
	var s: String = txt.strip_edges()
	var buf: String = ""
	var started: bool = false
	for i in range(s.length()):
		var ch: String = s[i]
		if ch == "," and started:
			continue
		if (ch >= "0" and ch <= "9") or ((ch == "-" or ch == "+") and not started):
			buf += ch
			started = true
		elif started:
			break
	if buf.is_empty() or buf == "-" or buf == "+":
		return fallback
	return int(buf)


func _parse_prod_cons_from_row(pr: Dictionary) -> Array:
	if pr.has("daily_prod_qty") and pr.has("daily_cons_qty"):
		var dp: int = int(pr["daily_prod_qty"])
		var dc: int = int(pr["daily_cons_qty"])
		return [dp, dc, dp - dc]
	var raw: String = String(pr.get("prod_cons_text", ""))
	if raw.is_empty() or raw == "—":
		return [0, 0, 0]
	var clean: String = raw.replace("／", " ").replace("/", " ")
	var parts: PackedStringArray = clean.split(" ", false)
	var dp2: int = _parse_first_int(parts[0], 0) if parts.size() >= 1 else 0
	var dc2: int = _parse_first_int(parts[1], 0) if parts.size() >= 2 else 0
	return [dp2, dc2, dp2 - dc2]


func _parse_urgent_from_row(pr: Dictionary) -> int:
	if pr.has("urgent_qty"):
		return int(pr["urgent_qty"])
	var raw: String = String(pr.get("urgent_text", ""))
	if raw.is_empty() or raw == "—" or raw == "無":
		return 0
	return _parse_first_int(raw, 0)


func _format_age_short(pr: Dictionary) -> String:
	if not bool(pr.get("is_known", false)):
		return "舊錄" if _scope_id == SCOPE_PLAYER else "未錄"
	var src_kind: String = String(pr.get("source_kind", ""))
	var age_d: int = int(pr.get("age_days", 0))
	if src_kind == "live":
		return "即時"
	if age_d <= 0:
		return "今日"
	return "%d 日前" % age_d


func _format_price_cell(pr: Dictionary, m_scale: int) -> String:
	if _scope_id == SCOPE_DIFF:
		return _scrub_text(String(pr.get("price_text", "—")))
	if not bool(pr.get("is_known", false)):
		return "—"
	if pr.has("price_raw") and int(pr["price_raw"]) >= 0:
		return _format_money_comma(int(pr["price_raw"]), m_scale, MONEY_DECIMALS)
	var raw: String = String(pr.get("price_text", "—"))
	var paren_idx: int = raw.find("（")
	if paren_idx >= 0:
		raw = raw.substr(0, paren_idx)
	raw = raw.replace("兩", "").strip_edges()
	return _scrub_text(raw)


func _on_row_check_toggled(pool_idx: int, pressed_on: bool) -> void:
	if _updating_checks or _scope_id != SCOPE_PLAYER:
		return
	if pool_idx < 0 or pool_idx >= _row_pool.size():
		return
	var entry: Dictionary = _row_pool[pool_idx]
	if not bool(entry.get("is_known", false)):
		return
	var pid: String = String(entry.get("port_id", ""))
	if pid.is_empty():
		return
	if not _has_explicit_selection:
		_checked_port_ids.clear()
		for kr in _last_known_rows:
			_checked_port_ids[String((kr as Dictionary).get("port_id", ""))] = true
		_has_explicit_selection = true
	if pressed_on:
		_checked_port_ids[pid] = true
	else:
		_checked_port_ids.erase(pid)
	_apply_private_intel_filter()
	selection_changed.emit(selected_port_ids())


func _on_quick_select_all() -> void:
	_checked_port_ids.clear()
	for kr in _last_known_rows:
		_checked_port_ids[String((kr as Dictionary).get("port_id", ""))] = true
	_has_explicit_selection = true
	_sync_row_checkboxes()
	_apply_private_intel_filter()
	selection_changed.emit(selected_port_ids())


func _on_quick_select_warehouse() -> void:
	_checked_port_ids.clear()
	for kr in _last_known_rows:
		var kd: Dictionary = kr as Dictionary
		var has_wh: bool = bool(kd.get("has_warehouse", String(kd.get("source_kind", "")) == "live"))
		if has_wh:
			_checked_port_ids[String(kd.get("port_id", ""))] = true
	_has_explicit_selection = true
	_sync_row_checkboxes()
	_apply_private_intel_filter()
	selection_changed.emit(selected_port_ids())


func _on_quick_select_clear() -> void:
	_checked_port_ids.clear()
	_has_explicit_selection = true
	_sync_row_checkboxes()
	_apply_private_intel_filter()
	selection_changed.emit(selected_port_ids())


func selected_port_ids() -> Array:
	var out: Array = []
	for kr in _last_known_rows:
		var pid: String = String((kr as Dictionary).get("port_id", ""))
		if not _has_explicit_selection or _checked_port_ids.has(pid):
			out.append(pid)
	return out


func _sync_row_checkboxes() -> void:
	_updating_checks = true
	for entry in _row_pool:
		var chk: CheckBox = entry["chk"] as CheckBox
		var is_known: bool = bool(entry.get("is_known", false))
		var pid: String = String(entry.get("port_id", ""))
		chk.disabled = not is_known
		if is_known:
			chk.button_pressed = (not _has_explicit_selection) or _checked_port_ids.has(pid)
		else:
			chk.button_pressed = false
	_updating_checks = false


func _apply_private_intel_filter() -> void:
	if _scope_id != SCOPE_PLAYER or _last_data.is_empty():
		return
	var sel_ids: Array = selected_port_ids()
	var m_scale: int = maxi(1, int(_last_data.get("money_scale", 100)))
	var base_px_raw: int = int(_last_data.get("chart_base_price_raw", -1))

	if sel_ids.is_empty():
		_render_private_intel_cards_and_chart(
			0, 0, base_px_raw, 0, 0, 0, 0, false, "", "", 0, 0, -1, [], m_scale
		)
		return

	if _private_intel_provider.is_valid():
		var fv_v: Variant = _private_intel_provider.call(_selected_good_id, sel_ids, _period_id)
		if fv_v is Dictionary and bool((fv_v as Dictionary).get("ok", false)):
			var fv: Dictionary = fv_v as Dictionary
			var sm: Dictionary = fv.get("summary", {}) as Dictionary
			var qs: int = maxi(1, int(_last_data.get("qty_scale", 1000)))
			var raw_pts: Array = fv.get("series", []) as Array
			var chart_pts: Array = []
			for rp_v in raw_pts:
				var rp: Dictionary = rp_v as Dictionary
				chart_pts.append({
					"day": int(rp.get("day", 0)),
					"market_price_raw": int(rp.get("price_raw", -1)),
				})
			var ref_px: int = int(sm.get("ref_price_raw", base_px_raw))
			var avg_px: int = int(sm.get("avg_price_raw", 0))
			var valid_cnt: int = int(sm.get("valid_port_count", 0))
			var avg_pct: int = int(sm.get("avg_vs_ref_pct", 0))
			var prod_u: int = int(sm.get("daily_prod_sum_raw", 0)) / qs
			var cons_u: int = int(sm.get("daily_cons_sum_raw", 0)) / qs
			var net_u: int = prod_u - cons_u
			var has_sp: bool = bool(sm.get("has_spread", false))
			var min_pid: String = String(sm.get("min_port_id", ""))
			var max_pid: String = String(sm.get("max_port_id", ""))
			var sp_cell_raw: int = int(sm.get("spread_per_cell_raw", 0))
			var urg_qty: int = int(sm.get("buy_order_gap_qty", 0))
			var oldest_age: int = int(sm.get("oldest_intel_age_days", -1))
			_render_private_intel_cards_and_chart(
				valid_cnt, avg_px, ref_px, avg_pct, prod_u, cons_u, net_u,
				has_sp, min_pid, max_pid, sp_cell_raw, urg_qty, oldest_age, chart_pts, m_scale
			)
			return

	# 回退：當外部（如牙行）未註冊 filtered_provider 時，由已傳入列直接原地計算
	var sel_set: Dictionary = {}
	for sid_v in sel_ids:
		sel_set[String(sid_v)] = true
	var sum_px: int = 0
	var cnt_px: int = 0
	var sum_prod: int = 0
	var sum_cons: int = 0
	var sum_urg: int = 0
	var min_pid_f: String = ""
	var min_px_f: int = -1
	var max_pid_f: String = ""
	var max_px_f: int = -1
	var oldest_f: int = -1
	for kr in _last_known_rows:
		var kd: Dictionary = kr as Dictionary
		var pid: String = String(kd.get("port_id", ""))
		if not sel_set.has(pid):
			continue
		var pc: Array = _parse_prod_cons_from_row(kd)
		sum_prod += int(pc[0])
		sum_cons += int(pc[1])
		sum_urg += _parse_urgent_from_row(kd)
		var px_r: int = int(kd.get("sort_price", -1))
		if px_r >= 0:
			sum_px += px_r
			cnt_px += 1
			if min_pid_f.is_empty() or px_r < min_px_f:
				min_pid_f = pid
				min_px_f = px_r
			if max_pid_f.is_empty() or px_r > max_px_f:
				max_pid_f = pid
				max_px_f = px_r
		var age_d: int = 0 if String(kd.get("source_kind", "")) == "live" else maxi(0, int(kd.get("age_days", 0)))
		if oldest_f < 0 or age_d > oldest_f:
			oldest_f = age_d

	var avg_f: int = (sum_px / cnt_px) if cnt_px > 0 else 0
	var pct_f: int = 0
	if cnt_px > 0 and base_px_raw > 0:
		pct_f = ((avg_f - base_px_raw) * 100) / base_px_raw
	var has_sp_f: bool = (cnt_px >= 2 and min_pid_f != max_pid_f and max_px_f > min_px_f)
	var fb_pts: Array = (_last_data.get("chart_points", []) as Array) if sel_ids.size() == _last_known_rows.size() else []
	_render_private_intel_cards_and_chart(
		cnt_px, avg_f, base_px_raw, pct_f, sum_prod, sum_cons, sum_prod - sum_cons,
		has_sp_f, min_pid_f, max_pid_f, max_px_f - min_px_f if has_sp_f else 0, sum_urg, oldest_f, fb_pts, m_scale
	)


func _render_private_intel_cards_and_chart(
		valid_cnt: int,
		avg_px_raw: int,
		ref_px_raw: int,
		avg_vs_ref_pct: int,
		prod_u: int,
		cons_u: int,
		net_u: int,
		has_spread: bool,
		min_pid: String,
		max_pid: String,
		spread_per_cell_raw: int,
		urgent_qty: int,
		oldest_age_days: int,
		chart_pts: Array,
		m_scale: int) -> void:
	if _spec_title_lbls.size() >= 4 and _spec_val_lbls.size() >= 4:
		# 卡 1：選中均價
		_spec_title_lbls[0].text = "選中均價"
		if valid_cnt > 0:
			_spec_val_lbls[0].text = "%s 兩" % _format_money_comma(avg_px_raw, m_scale, MONEY_DECIMALS)
			if ref_px_raw > 0 and avg_px_raw > ref_px_raw:
				_spec_val_lbls[0].add_theme_color_override("font_color", INK_NEG)
			elif ref_px_raw > 0 and avg_px_raw < ref_px_raw:
				_spec_val_lbls[0].add_theme_color_override("font_color", INK_POS)
			else:
				_spec_val_lbls[0].add_theme_color_override("font_color", INK_DARK)
			var dev_txt: String = "持平"
			if avg_vs_ref_pct > 0:
				dev_txt = "高 %d%%" % avg_vs_ref_pct
			elif avg_vs_ref_pct < 0:
				dev_txt = "低 %d%%" % absi(avg_vs_ref_pct)
			_spec_sub1_lbl.text = "基準 %s 兩　%s" % [_format_money_comma(ref_px_raw, m_scale, MONEY_DECIMALS), dev_txt]
		else:
			_spec_val_lbls[0].text = "—"
			_spec_val_lbls[0].add_theme_color_override("font_color", INK_SUB)
			_spec_sub1_lbl.text = "基準 %s 兩" % _format_money_comma(ref_px_raw, m_scale, MONEY_DECIMALS) if ref_px_raw >= 0 else "請勾選已知港口"

		# 卡 2：供需均衡
		_spec_title_lbls[1].text = "供需均衡"
		_spec_val_lbls[1].text = "日產 %s　日耗 %s" % [_format_int_comma(prod_u), _format_int_comma(cons_u)]
		_spec_val_lbls[1].add_theme_color_override("font_color", INK_DARK)
		if net_u > 0:
			_spec_sub_lbl.text = "日餘 %s 件" % _format_int_comma(net_u)
			_spec_sub_lbl.add_theme_color_override("font_color", INK_POS)
		elif net_u < 0:
			_spec_sub_lbl.text = "日缺 %s 件" % _format_int_comma(absi(net_u))
			_spec_sub_lbl.add_theme_color_override("font_color", INK_NEG)
		else:
			_spec_sub_lbl.text = "產銷平衡"
			_spec_sub_lbl.add_theme_color_override("font_color", INK_DARK)
		_spec_sub_lbl.add_theme_font_override("font", _tb.bold_font())

		# 卡 3：最佳價差
		_spec_title_lbls[2].text = "最佳價差"
		_spec_title_lbls[2].tooltip_text = "僅依已勾選港口記錄市價試算，未計航程、商稅與批量價格衝擊"
		if has_spread and not min_pid.is_empty() and not max_pid.is_empty():
			_spec_val_lbls[2].text = "%s → %s" % [_port_name_of(min_pid), _port_name_of(max_pid)]
			_spec_val_lbls[2].add_theme_color_override("font_color", INK_DARK)
			_spec_sub3_lbl.text = "每格價差 %s 兩" % _format_money_comma(spread_per_cell_raw, m_scale, MONEY_DECIMALS)
			_spec_sub3_lbl.tooltip_text = "依貨品佔艙折算之單位艙格毛價差，未計航程、商稅與價格滑點"
		else:
			_spec_val_lbls[2].text = "暫無價差"
			_spec_val_lbls[2].add_theme_color_override("font_color", INK_SUB)
			_spec_sub3_lbl.text = "至少勾選兩座不同價位港口"

		# 卡 4：急單與涵蓋
		_spec_title_lbls[3].text = "急單與涵蓋"
		if urgent_qty > 0:
			_spec_val_lbls[3].text = "急單缺口 %s 件" % _format_int_comma(urgent_qty)
			_spec_val_lbls[3].add_theme_color_override("font_color", INK_NEG)
		else:
			_spec_val_lbls[3].text = "暫無急單"
			_spec_val_lbls[3].add_theme_color_override("font_color", INK_DARK)
		var sel_cnt: int = selected_port_ids().size()
		if sel_cnt == 0:
			_spec_sub4_lbl.text = "已選 0 港"
		elif oldest_age_days <= 0:
			_spec_sub4_lbl.text = "已選 %d 港　皆為即時" % sel_cnt
		else:
			_spec_sub4_lbl.text = "已選 %d 港　最舊 %d 日前" % [sel_cnt, oldest_age_days]

	# 紅格折線圖
	var empty_msg: String = "請勾選至少一座已知港口" if selected_port_ids().is_empty() else "尚無商訊"
	_chart_sub_lbl.text = "已記錄 %d 日走勢" % chart_pts.size()
	_legend_lbl.text = "實線：已選港均價　細虛線：基準價"
	_chart.set_series(
		chart_pts,
		m_scale,
		_assets,
		_tb,
		-1,
		ref_px_raw,
		empty_msg,
		"均價",
		"",
		MONEY_DECIMALS,
		"兩",
		false
	)

	# 底部合計列
	var sel_n: int = selected_port_ids().size()
	var net_s: String = ("+%s" % _format_int_comma(net_u)) if net_u > 0 else _format_int_comma(net_u)
	var avg_disp: String = ("%s 兩" % _format_money_comma(avg_px_raw, m_scale, MONEY_DECIMALS)) if valid_cnt > 0 else "—"
	_footer_lbl.text = "已選 %d 港合計　日產 %s　日耗 %s　日淨 %s　均價 %s" % [
		sel_n,
		_format_int_comma(prod_u),
		_format_int_comma(cons_u),
		net_s,
		avg_disp,
	]


func update_data(data: Dictionary) -> void:
	if data.is_empty():
		return
	_last_data = data
	if data.has("selected_good_id"):
		_selected_good_id = String(data["selected_good_id"])

	var is_player_scope: bool = (_scope_id == SCOPE_PLAYER)
	if _quick_sel_box != null:
		_quick_sel_box.visible = is_player_scope
	if _hdr_chk_lbl != null:
		_hdr_chk_lbl.visible = is_player_scope

	_coverage_lbl.text = _scrub_text(String(data.get("coverage_text", "")))
	_hint_lbl.text = String(data.get("hint_text", ""))
	_hint_lbl.visible = false
	if _r_title_lbl != null and not _hint_lbl.text.is_empty():
		_r_title_lbl.tooltip_text = _scrub_text(_hint_lbl.text)

	var goods_list: Array = data.get("active_goods", []) as Array
	if not goods_list.is_empty():
		_ensure_good_chips(goods_list)

	var known_cnt: int = int(data.get("reconcile_known_ports", 0))
	var total_ports: int = int(data.get("total_ports", 0))
	var is_full_map: bool = (total_ports > 0 and known_cnt >= total_ports)
	if _r_title_lbl != null:
		if is_player_scope:
			_r_title_lbl.text = "私簿已知 %d 港" % known_cnt
		else:
			_r_title_lbl.text = ("全圖 %d 港商訊" % total_ports) if is_full_map else ("已知 %d 港商訊" % known_cnt)

	var all_rows: Array = (data.get("port_rows", data.get("rows", [])) as Array).duplicate()
	_sort_port_rows(all_rows)
	var known_rows: Array = []
	var unknown_rows: Array = []
	for rv in all_rows:
		var rd: Dictionary = rv as Dictionary
		if bool(rd.get("is_known", false)):
			known_rows.append(rd)
		else:
			unknown_rows.append(rd)
	_last_known_rows = known_rows

	var shown_rows: Array = all_rows if _show_unknown_ports else known_rows
	if _btn_toggle_unknown != null:
		if unknown_rows.is_empty():
			_btn_toggle_unknown.visible = false
		else:
			_btn_toggle_unknown.visible = true
			_btn_toggle_unknown.text = ("收合%s（%d）" % [_unknown_toggle_label_base, unknown_rows.size()]) if _show_unknown_ports else ("展開%s（%d）" % [_unknown_toggle_label_base, unknown_rows.size()])

	var m_scale: int = maxi(1, int(data.get("money_scale", 100)))
	_empty_lbl.visible = shown_rows.is_empty()
	_ensure_pool(shown_rows.size())
	_updating_checks = true
	for idx in range(_row_pool.size()):
		var entry: Dictionary = _row_pool[idx]
		var wrap: VBoxContainer = entry["wrap"] as VBoxContainer
		if idx >= shown_rows.size():
			wrap.visible = false
			continue
		wrap.visible = true
		var panel: PanelContainer = entry["panel"] as PanelContainer
		var chk_slot: CenterContainer = entry["chk_slot"] as CenterContainer
		var chk: CheckBox = entry["chk"] as CheckBox
		chk_slot.visible = is_player_scope

		var pr: Dictionary = shown_rows[idx] as Dictionary
		var pid: String = String(pr.get("port_id", ""))
		var is_known: bool = bool(pr.get("is_known", false))
		entry["port_id"] = pid
		entry["is_known"] = is_known
		panel.modulate = Color(1.0, 1.0, 1.0, 1.0) if is_known else Color(1.0, 1.0, 1.0, 0.56)

		chk.disabled = not is_known
		if is_player_scope:
			if is_known:
				chk.button_pressed = (not _has_explicit_selection) or _checked_port_ids.has(pid)
			else:
				chk.button_pressed = false

		var lbls: Array[Label] = entry["labels"] as Array[Label]
		var port_txt: String = _scrub_text(String(pr.get("port_text", "")))
		lbls[0].text = port_txt
		lbls[0].add_theme_color_override("font_color", INK_DARK if is_known else INK_SUB)

		lbls[1].text = _format_price_cell(pr, m_scale)
		lbls[1].add_theme_color_override("font_color", pr.get("price_color", INK_SUB) as Color)

		if is_known or (_scope_id == SCOPE_DIFF and String(pr.get("prod_cons_text", "—")) != "—"):
			var pc: Array = _parse_prod_cons_from_row(pr)
			var dp: int = int(pc[0])
			var dc: int = int(pc[1])
			var dn: int = int(pc[2])
			lbls[2].text = _format_int_comma(dp)
			lbls[2].add_theme_color_override("font_color", INK_DARK)
			lbls[3].text = _format_int_comma(dc)
			lbls[3].add_theme_color_override("font_color", INK_DARK)
			lbls[4].text = ("+%s" % _format_int_comma(dn)) if dn > 0 else _format_int_comma(dn)
			lbls[4].add_theme_color_override("font_color", INK_POS if dn > 0 else (INK_NEG if dn < 0 else INK_DARK))
		else:
			lbls[2].text = "—"
			lbls[2].add_theme_color_override("font_color", INK_SUB)
			lbls[3].text = "—"
			lbls[3].add_theme_color_override("font_color", INK_SUB)
			lbls[4].text = "—"
			lbls[4].add_theme_color_override("font_color", INK_SUB)

		if is_known:
			var uq: int = _parse_urgent_from_row(pr)
			lbls[5].text = _format_int_comma(uq) if uq > 0 else "無"
			lbls[5].add_theme_color_override("font_color", INK_NEG if uq > 0 else INK_SUB)
		else:
			lbls[5].text = "—"
			lbls[5].add_theme_color_override("font_color", INK_SUB)

		lbls[6].text = _format_age_short(pr)
		lbls[6].add_theme_color_override("font_color", pr.get("source_color", INK_SUB) as Color)
		var src_tip: String = _scrub_text(String(pr.get("source_text", "")))
		lbls[6].tooltip_text = src_tip
	_updating_checks = false

	if is_player_scope:
		_apply_private_intel_filter()
		return

	# 牙行公簿／公私情報對照模式
	var sc: Dictionary = data.get("summary_card", {}) as Dictionary
	if _spec_title_lbls.size() >= 4 and _spec_val_lbls.size() >= 4:
		_spec_title_lbls[0].text = _scrub_text(String(sc.get("cell1_label", "貨品與基準價")))
		_spec_val_lbls[0].text = _scrub_text(String(sc.get("cell1_value", "—")))
		_spec_val_lbls[0].add_theme_color_override("font_color", INK_DARK)
		_spec_sub1_lbl.text = ""
		_spec_title_lbls[1].text = _scrub_text(String(sc.get("cell2_label", "已知港供需")))
		_spec_val_lbls[1].text = _scrub_text(String(sc.get("cell2_value", "—")))
		_spec_val_lbls[1].add_theme_color_override("font_color", INK_DARK)
		if _spec_sub_lbl != null:
			_spec_sub_lbl.text = _scrub_text(String(sc.get("cell2_sub", "")))
			_spec_sub_lbl.add_theme_color_override("font_color", INK_BRONZE)
		_spec_title_lbls[2].text = _scrub_text(String(sc.get("cell3_label", "已知港有效均價")))
		_spec_val_lbls[2].text = _scrub_text(String(sc.get("cell3_value", "—")))
		if _spec_sub3_lbl != null:
			_spec_sub3_lbl.text = _scrub_text(String(sc.get("cell3_sub", "")))
		if sc.has("cell3_color") and sc["cell3_color"] is Color:
			_spec_val_lbls[2].add_theme_color_override("font_color", sc["cell3_color"] as Color)
		_spec_title_lbls[3].text = _scrub_text(String(sc.get("cell4_label", "急單缺口與價差")))
		var c4_val: String = String(sc.get("cell4_value", "—")).replace("兩/格", "兩（每格）")
		_spec_val_lbls[3].text = _scrub_text(c4_val)
		_spec_val_lbls[3].add_theme_color_override("font_color", INK_DARK)
		if _spec_sub4_lbl != null:
			_spec_sub4_lbl.text = _scrub_text(String(sc.get("cell4_sub", "")))

	var rec_days: int = int(data.get("chart_recorded_days", 0))
	_chart_sub_lbl.text = "已記錄 %d 日走勢" % rec_days
	var is_dual: bool = bool(data.get("chart_is_dual", false))
	_legend_lbl.text = (
		"實線：本所公簿均價　虛線：本號私簿均價　細虛線：基準價"
		if is_dual
		else ("實線：全圖有效均價　細虛線：基準價" if is_full_map else "實線：已知港均價　細虛線：基準價")
	)
	_chart.set_series(
		data.get("chart_points", []) as Array,
		m_scale,
		_assets,
		_tb,
		-1,
		int(data.get("chart_base_price_raw", -1)),
		"尚無商訊",
		"公簿均價" if is_dual else "均價",
		"私簿均價" if is_dual else "",
		MONEY_DECIMALS,
		"兩",
		false
	)
	_footer_lbl.text = _scrub_text(String(data.get("reconcile_footer", "")))


func _sort_port_rows(rows: Array) -> void:
	if _sort_id == SORT_PRICE:
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var pa: int = int(a.get("sort_price", -1))
			var pb: int = int(b.get("sort_price", -1))
			if pa != pb:
				return pa > pb
			return String(a.get("port_id", "")) < String(b.get("port_id", "")))
	elif _sort_id == SORT_NET:
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var na: int = int(a.get("sort_net", -999999999))
			var nb: int = int(b.get("sort_net", -999999999))
			if na != nb:
				return na > nb
			return String(a.get("port_id", "")) < String(b.get("port_id", "")))
	else:
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var aa: int = int(a.get("sort_age", 999999))
			var ab: int = int(b.get("sort_age", 999999))
			if aa != ab:
				return aa < ab
			return String(a.get("port_id", "")) < String(b.get("port_id", "")))


func _scope_idx_of(sid: String) -> int:
	if sid == SCOPE_PLAYER:
		return 1
	if sid == SCOPE_DIFF:
		return 2
	return 0


func set_scope(sid: String, emit_sig: bool = false) -> void:
	if not _allow_scope_switch:
		_scope_id = SCOPE_PLAYER
		return
	_scope_id = sid
	if _scope_bar != null:
		_scope_bar.set_active_index(_scope_idx_of(sid), false)
	if emit_sig:
		state_changed.emit(_scope_id, _period_id, _sort_id)


func set_period(pid: String, emit_sig: bool = false) -> void:
	_period_id = PERIOD_DAYS_30 if pid == PERIOD_CURRENT else pid
	var idx: int = 0
	if _period_id == PERIOD_DAYS_360:
		idx = 1
	elif _period_id == PERIOD_ALL_TIME:
		idx = 2
	if _period_bar != null:
		_period_bar.set_active_index(idx, false)
	if emit_sig:
		state_changed.emit(_scope_id, _period_id, _sort_id)


func set_sort(sid: String, emit_sig: bool = false) -> void:
	_sort_id = sid
	var idx: int = 0
	if sid == SORT_PRICE:
		idx = 1
	elif sid == SORT_NET:
		idx = 2
	if _sort_bar != null:
		_sort_bar.set_active_index(idx, false)
	if emit_sig:
		state_changed.emit(_scope_id, _period_id, _sort_id)


func set_selected_good(gid: String, emit_sig: bool = false) -> void:
	if gid.is_empty():
		return
	_selected_good_id = gid
	if emit_sig:
		state_changed.emit(_scope_id, _period_id, _sort_id)


func scope_id() -> String:
	return _scope_id


func period_id() -> String:
	return _period_id


func sort_id() -> String:
	return _sort_id


func selected_good_id() -> String:
	return _selected_good_id


func get_chart() -> PriceTrendChart:
	return _chart


func row_pool_instance_ids() -> Array[int]:
	var ids: Array[int] = []
	for e in _row_pool:
		ids.append((e["panel"] as PanelContainer).get_instance_id())
	return ids


func get_controls() -> Dictionary:
	return {
		"scope_bar": _scope_bar,
		"period_bar": _period_bar,
		"sort_bar": _sort_bar,
		"good_grid": _good_grid,
		"good_btn_pool": _good_btn_pool,
		"coverage_label": _coverage_lbl,
		"hint_label": _hint_lbl,
		"chart": _chart,
		"scroll": _scroll,
		"row_pool": _row_pool,
		"footer_label": _footer_lbl,
		"r_title_label": _r_title_lbl,
		"btn_toggle_unknown": _btn_toggle_unknown,
		"quick_select_box": _quick_sel_box,
		"btn_sel_all": _btn_sel_all,
		"btn_sel_wh": _btn_sel_wh,
		"btn_sel_clear": _btn_sel_clear,
		"spec_sub1_lbl": _spec_sub1_lbl,
		"spec_sub_lbl": _spec_sub_lbl,
		"spec_sub3_lbl": _spec_sub3_lbl,
		"spec_sub4_lbl": _spec_sub4_lbl,
		"spec_title_lbls": _spec_title_lbls,
		"spec_val_lbls": _spec_val_lbls,
	}


func _on_scope_tab_changed(_idx: int, tab_id: String) -> void:
	_scope_id = tab_id
	state_changed.emit(_scope_id, _period_id, _sort_id)


func _on_period_tab_changed(_idx: int, tab_id: String) -> void:
	_period_id = tab_id
	state_changed.emit(_scope_id, _period_id, _sort_id)


func _on_sort_tab_changed(_idx: int, tab_id: String) -> void:
	_sort_id = tab_id
	state_changed.emit(_scope_id, _period_id, _sort_id)
