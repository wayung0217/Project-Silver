class_name MacroStatsTableView
extends VBoxContainer
## G9C / G9D-Hotfix 雙邊宏觀統計共用組件（牙行分頁一「天下供需與價位統計」與帳房分頁三「商情私簿」共用）：
## 1. 頂部 20 項活躍貨品雙排圖示選擇器（M7-3 物件池原地更新，嚴禁跨 Tick 拆毀按鈕）；
## 2. 左欄 43%：2×2 全海圖已知供需規格卡 ＋ 全圖已知均價歷史折線圖（近 30 日／近 1 年／開局至今）；
## 3. 右欄 57%：18 港商訊來源與產銷溯源明細表（16px 獨立捲軸安全軌道）＋ 底部可驗算對帳合計列；
## 4. 全數底板採素雅無格雙重朱絲宣紙框（UI_Frame_Paper_Plain_Ruled），零 UIBeadGauge、零黑名單廢字。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const PriceTrendChart = preload("res://ui/world_map/price_trend_chart.gd")

signal state_changed(scope_id: String, period_id: String, sort_id: String)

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
const ROW_SEP_PX: int = 2
const COL_GAP_PX: int = 6

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_POS := Color("#1F5E46")
const INK_NEG := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")

const COL_RATIOS: Array[float] = [1.05, 1.05, 1.15, 0.58, 1.18]
const HDR_PORTS: PackedStringArray = [
	"海港",
	"記錄市價",
	"記錄日產／日耗",
	"急單",
	"情報時效與來源",
]

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _allow_scope_switch: bool = true

var _scope_id: String = SCOPE_PORT
var _period_id: String = PERIOD_DAYS_30
var _sort_id: String = SORT_AGE
var _selected_good_id: String = DEFAULT_GOOD_ID

var _scope_bar: UITabBar = null
var _coverage_lbl: Label = null
var _hint_lbl: Label = null
var _good_grid: GridContainer = null
var _good_btn_pool: Array[Dictionary] = []

var _spec_title_lbls: Array[Label] = []
var _spec_val_lbls: Array[Label] = []
var _spec_sub_lbl: Label = null
var _spec_sub3_lbl: Label = null
var _spec_sub4_lbl: Label = null

var _period_bar: UITabBar = null
var _chart_sub_lbl: Label = null
var _legend_lbl: Label = null
var _chart: PriceTrendChart = null

var _r_title_lbl: Label = null
var _sort_bar: UITabBar = null
var _scroll: ScrollContainer = null
var _rows_vbox: VBoxContainer = null
var _row_pool: Array[Dictionary] = []
var _empty_lbl: Label = null
var _btn_toggle_unknown: Button = null
var _show_unknown_ports: bool = false
var _last_data: Dictionary = {}
var _footer_lbl: Label = null

var _row_sb_even: StyleBoxFlat = null
var _row_sb_odd: StyleBoxFlat = null
var _chip_sb_normal: StyleBoxTexture = null
var _chip_sb_hover: StyleBoxTexture = null
var _chip_sb_active: StyleBoxTexture = null
var _spec_cell_sb: StyleBoxTexture = null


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

	_row_sb_even = StyleBoxFlat.new()
	_row_sb_even.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	_row_sb_even.border_color = Color(0.71, 0.65, 0.54, 0.36)
	_row_sb_even.border_width_bottom = 1
	_row_sb_even.content_margin_left = 6
	_row_sb_even.content_margin_right = 6
	_row_sb_even.content_margin_top = 3
	_row_sb_even.content_margin_bottom = 3

	_row_sb_odd = StyleBoxFlat.new()
	_row_sb_odd.bg_color = Color(0.55, 0.42, 0.24, 0.14)
	_row_sb_odd.border_color = Color(0.71, 0.65, 0.54, 0.36)
	_row_sb_odd.border_width_bottom = 1
	_row_sb_odd.content_margin_left = 6
	_row_sb_odd.content_margin_right = 6
	_row_sb_odd.content_margin_top = 3
	_row_sb_odd.content_margin_bottom = 3

	_chip_sb_normal = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [6, 6, 3, 3], Color(0.95, 0.93, 0.90, 1.0))
	_chip_sb_hover = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [6, 6, 3, 3], Color(1.10, 1.08, 1.04, 1.0))
	_chip_sb_active = _assets.build_configured_stylebox("UI_Tab_Active_Bronze", [6, 6, 3, 3], Color(0.96, 0.92, 0.85, 1.0))
	_spec_cell_sb = _tb.make_recessed_card_stylebox(8, 5)

	_build_top_controls()
	_build_good_selector()
	_build_main_split()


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
			{"id": SCOPE_DIFF, "label": "公私信息差對照"},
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

	_hint_lbl = Label.new()
	_hint_lbl.name = "MacroHintLabel"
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


func _build_main_split() -> void:
	var split := HBoxContainer.new()
	split.name = "MacroMainSplit"
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 10)
	add_child(split)

	# ── 左欄（約 43%）：2×2 供需彙總規格卡 ＋ 均價走勢折線圖 ──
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
	var spec_grid := GridContainer.new()
	spec_grid.columns = 2
	spec_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spec_grid.add_theme_constant_override("h_separation", 6)
	spec_grid.add_theme_constant_override("v_separation", 6)
	spec_body.add_child(spec_grid)

	_spec_title_lbls.clear()
	_spec_val_lbls.clear()
	for ci in range(4):
		var cell := PanelContainer.new()
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell.add_theme_stylebox_override("panel", _spec_cell_sb)
		var cv := VBoxContainer.new()
		cv.add_theme_constant_override("separation", 2)
		cell.add_child(cv)
		var tl := Label.new()
		tl.add_theme_font_size_override("font_size", 12)
		tl.add_theme_color_override("font_color", INK_SUB)
		tl.clip_text = true
		cv.add_child(tl)
		var vl := Label.new()
		vl.add_theme_font_size_override("font_size", 14)
		vl.add_theme_color_override("font_color", INK_DARK)
		vl.clip_text = false
		vl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_tb.apply_numeric_font(vl)
		cv.add_child(vl)
		if ci == 1:
			_spec_sub_lbl = Label.new()
			_spec_sub_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_spec_sub_lbl.add_theme_font_size_override("font_size", 12)
			_spec_sub_lbl.add_theme_color_override("font_color", INK_BRONZE)
			cv.add_child(_spec_sub_lbl)
		elif ci == 2:
			_spec_sub3_lbl = Label.new()
			_spec_sub3_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_spec_sub3_lbl.add_theme_font_size_override("font_size", 12)
			_spec_sub3_lbl.add_theme_color_override("font_color", INK_SUB)
			cv.add_child(_spec_sub3_lbl)
		elif ci == 3:
			_spec_sub4_lbl = Label.new()
			_spec_sub4_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_spec_sub4_lbl.add_theme_font_size_override("font_size", 12)
			_spec_sub4_lbl.add_theme_color_override("font_color", INK_SUB)
			cv.add_child(_spec_sub4_lbl)
		spec_grid.add_child(cell)
		_spec_title_lbls.append(tl)
		_spec_val_lbls.append(vl)

	var chart_frame := UIPaperGridFrame.new()
	chart_frame.name = "MacroChartPaperFrame"
	chart_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chart_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chart_frame.setup(_assets, _tb, [], false)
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

	# ── 右欄（約 57%）：18 港商訊來源與產銷溯源明細表 ──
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
	r_top.add_theme_constant_override("separation", 8)
	r_body.add_child(r_top)

	_r_title_lbl = Label.new()
	_r_title_lbl.text = "已知港商訊來源明細"
	_r_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_r_title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_r_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_r_title_lbl.add_theme_font_size_override("font_size", 13)
	_r_title_lbl.add_theme_color_override("font_color", INK_DARK)
	r_top.add_child(_r_title_lbl)

	_sort_bar = UITabBar.new()
	_sort_bar.name = "MacroSortTabBar"
	_sort_bar.custom_minimum_size = Vector2(288.0, 28.0)
	_sort_bar.setup(_assets, _tb, [
		{"id": SORT_AGE, "label": "情報新舊"},
		{"id": SORT_PRICE, "label": "記錄市價"},
		{"id": SORT_NET, "label": "日淨供需"},
	], 0, true, 28, 8)
	_sort_bar.tab_changed.connect(_on_sort_tab_changed)
	r_top.add_child(_sort_bar)

	var r_div1 := UIInkDivider.new()
	r_div1.setup(_assets, 4, 2)
	r_body.add_child(r_div1)

	var hdr_margin := MarginContainer.new()
	hdr_margin.add_theme_constant_override("margin_left", 6)
	hdr_margin.add_theme_constant_override("margin_right", 6 + SCROLL_GUTTER_PX)
	r_body.add_child(hdr_margin)

	var hdr_row := HBoxContainer.new()
	hdr_row.name = "MacroHeaderRow"
	hdr_row.add_theme_constant_override("separation", COL_GAP_PX)
	hdr_margin.add_child(hdr_row)

	for i in range(HDR_PORTS.size()):
		var hl := Label.new()
		hl.text = HDR_PORTS[i]
		hl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hl.size_flags_stretch_ratio = COL_RATIOS[i]
		hl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if i == 0 else HORIZONTAL_ALIGNMENT_RIGHT
		hl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		hl.clip_text = true
		hl.add_theme_font_override("font", _tb.bold_font())
		hl.add_theme_font_size_override("font_size", 12)
		hl.add_theme_color_override("font_color", INK_DARK)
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

	var fog_card := PanelContainer.new()
	fog_card.name = "MacroFogNoticeCard"
	fog_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fog_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8))
	r_body.add_child(fog_card)
	var fog_lbl := Label.new()
	fog_lbl.text = "商訊口徑說明：尚未探明之港口暫不計入均價與日淨供需統計，待商船親訪或郵袋傳回後自動補錄。"
	fog_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	fog_lbl.add_theme_font_size_override("font_size", 12)
	fog_lbl.add_theme_color_override("font_color", INK_SUB)
	fog_card.add_child(fog_lbl)

	_btn_toggle_unknown = Button.new()
	_btn_toggle_unknown.name = "BtnToggleUnknownPorts"
	_btn_toggle_unknown.text = "展開未探明港口（0）"
	_btn_toggle_unknown.visible = false
	_btn_toggle_unknown.custom_minimum_size = Vector2(192.0, 30.0)
	_btn_toggle_unknown.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_btn_toggle_unknown.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_toggle_unknown, [12, 4], "regular")
	preload("res://ui/services/ui_motion.gd").attach_button_feedback(_btn_toggle_unknown)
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
	_footer_lbl.add_theme_font_override("font", _tb.bold_font())
	_footer_lbl.add_theme_font_size_override("font_size", 12)
	_footer_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_footer_lbl)
	r_body.add_child(_footer_lbl)


func _ensure_pool(needed: int) -> void:
	while _row_pool.size() < needed:
		var idx: int = _row_pool.size()
		var panel := PanelContainer.new()
		panel.name = "MacroRow_%d" % idx
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var row_h: int = ROW_H_PX if _allow_scope_switch else ROW_H_PRIVATE_PX
		panel.custom_minimum_size = Vector2(0.0, float(row_h))
		panel.add_theme_stylebox_override("panel", _row_sb_even if (idx % 2 == 0) else _row_sb_odd)

		var hb := HBoxContainer.new()
		hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hb.add_theme_constant_override("separation", COL_GAP_PX)
		panel.add_child(hb)

		var lbls: Array[Label] = []
		for ci in range(HDR_PORTS.size()):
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

		_rows_vbox.add_child(panel)
		_row_pool.append({"panel": panel, "labels": lbls})


func update_data(data: Dictionary) -> void:
	if data.is_empty():
		return
	_last_data = data
	if data.has("selected_good_id"):
		_selected_good_id = String(data["selected_good_id"])
	_coverage_lbl.text = String(data.get("coverage_text", ""))
	_hint_lbl.text = String(data.get("hint_text", ""))

	var goods_list: Array = data.get("active_goods", []) as Array
	if not goods_list.is_empty():
		_ensure_good_chips(goods_list)

	var known_cnt: int = int(data.get("reconcile_known_ports", 0))
	var total_ports: int = int(data.get("total_ports", 0))
	var is_full_map: bool = (total_ports > 0 and known_cnt >= total_ports)
	if _r_title_lbl != null:
		_r_title_lbl.text = ("全海圖 %d 港商訊來源明細" % total_ports) if is_full_map else ("已知 %d／%d 港商訊來源明細" % [known_cnt, total_ports])

	var sc: Dictionary = data.get("summary_card", {}) as Dictionary
	if _spec_title_lbls.size() >= 4 and _spec_val_lbls.size() >= 4:
		_spec_title_lbls[0].text = String(sc.get("cell1_label", "貨品與基準價"))
		_spec_val_lbls[0].text = String(sc.get("cell1_value", "—"))
		_spec_title_lbls[1].text = String(sc.get("cell2_label", "已知港日產／日耗"))
		_spec_val_lbls[1].text = String(sc.get("cell2_value", "—"))
		if _spec_sub_lbl != null:
			_spec_sub_lbl.text = String(sc.get("cell2_sub", ""))
		_spec_title_lbls[2].text = String(sc.get("cell3_label", "已知港有效均價"))
		_spec_val_lbls[2].text = String(sc.get("cell3_value", "—"))
		if _spec_sub3_lbl != null:
			_spec_sub3_lbl.text = String(sc.get("cell3_sub", ""))
		if sc.has("cell3_color") and sc["cell3_color"] is Color:
			_spec_val_lbls[2].add_theme_color_override("font_color", sc["cell3_color"] as Color)
		_spec_title_lbls[3].text = String(sc.get("cell4_label", "急單缺口與最佳價差"))
		_spec_val_lbls[3].text = String(sc.get("cell4_value", "—"))
		if _spec_sub4_lbl != null:
			_spec_sub4_lbl.text = String(sc.get("cell4_sub", ""))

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
		int(data.get("money_scale", 100)),
		_assets,
		_tb,
		-1,
		int(data.get("chart_base_price_raw", -1)),
		"尚無商訊"
	)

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

	var shown_rows: Array = all_rows if _show_unknown_ports else known_rows
	if _btn_toggle_unknown != null:
		if unknown_rows.is_empty():
			_btn_toggle_unknown.visible = false
		else:
			_btn_toggle_unknown.visible = true
			_btn_toggle_unknown.text = ("收合未探明港口（%d）" % unknown_rows.size()) if _show_unknown_ports else ("展開未探明港口（%d）" % unknown_rows.size())

	_empty_lbl.visible = shown_rows.is_empty()
	_ensure_pool(shown_rows.size())
	for idx in range(_row_pool.size()):
		var entry: Dictionary = _row_pool[idx]
		var panel: PanelContainer = entry["panel"] as PanelContainer
		if idx >= shown_rows.size():
			panel.visible = false
			continue
		panel.visible = true
		var pr: Dictionary = shown_rows[idx] as Dictionary
		var lbls: Array[Label] = entry["labels"] as Array[Label]
		var is_known: bool = bool(pr.get("is_known", false))
		panel.modulate = Color(1.0, 1.0, 1.0, 1.0) if is_known else Color(1.0, 1.0, 1.0, 0.56)
		lbls[0].text = String(pr.get("port_text", ""))
		lbls[0].add_theme_color_override("font_color", INK_DARK if is_known else INK_SUB)
		lbls[1].text = String(pr.get("price_text", "—"))
		lbls[1].add_theme_color_override("font_color", pr.get("price_color", INK_SUB) as Color)
		lbls[2].text = String(pr.get("prod_cons_text", "—"))
		lbls[2].add_theme_color_override("font_color", pr.get("prod_cons_color", INK_SUB) as Color)
		lbls[3].text = String(pr.get("urgent_text", "—"))
		lbls[3].add_theme_color_override("font_color", pr.get("urgent_color", INK_SUB) as Color)
		lbls[4].text = String(pr.get("source_text", "—"))
		lbls[4].add_theme_color_override("font_color", pr.get("source_color", INK_SUB) as Color)

	_footer_lbl.text = String(data.get("reconcile_footer", ""))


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
		"spec_sub_lbl": _spec_sub_lbl,
		"spec_sub3_lbl": _spec_sub3_lbl,
		"spec_sub4_lbl": _spec_sub4_lbl,
		"spec_title_lbls": _spec_title_lbls,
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
