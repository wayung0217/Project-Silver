class_name MacroStatsTableView
extends VBoxContainer
## G9C 雙邊宏觀統計共用組件（牙行分頁一「天下供需與價位統計」與帳房分頁三「商情私簿」共用）：
## 1. 素雅無格雙重朱絲宣紙內框（UI_Frame_Paper_Plain_Ruled）＋ 16px 獨立捲軸安全軌道；
## 2. M7-3 固定物件池原地更新（跨 Tick 與切換週期／排序絕不 _clear_children / queue_free）；
## 3. 零 UIBeadGauge、零原生黑底 OptionButton、零管線符 |、零乘號、零「唯讀」禁詞。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")

signal state_changed(scope_id: String, period_id: String, sort_id: String)

const SCOPE_PORT: String = "port"
const SCOPE_PLAYER: String = "player"
const SCOPE_DIFF: String = "diff"

const PERIOD_CURRENT: String = "current"
const PERIOD_DAYS_30: String = "days_30"
const PERIOD_DAYS_360: String = "days_360"
const PERIOD_ALL_TIME: String = "all_time"

const SORT_DEFAULT: String = "default"
const SORT_PROFIT_SPACE: String = "profit_per_space"
const SORT_DEVIATION: String = "deviation"
const SORT_DIFF: String = "delta_price"

const SCROLL_GUTTER_PX: int = 16
const ROW_H_PX: int = 38
const ROW_SEP_PX: int = 3
const COL_GAP_PX: int = 8

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_POS := Color("#1F5E46")
const INK_NEG := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")

const COL_RATIOS_SINGLE: Array[float] = [1.20, 0.90, 1.05, 0.72, 1.18, 1.55]
const COL_RATIOS_DIFF: Array[float] = [1.10, 1.05, 1.05, 1.05, 1.10, 1.35]

const HDR_SINGLE: PackedStringArray = [
	"貨品（基準價）",
	"已知日產 / 日耗",
	"日淨供需（存量天數）",
	"已知急單缺口",
	"加權均價（較基準）",
	"最低 → 最高港（每格毛利）",
]
const HDR_DIFF: PackedStringArray = [
	"貨品（基準價）",
	"公簿 vs 私簿淨供需",
	"公簿均價（較基準）",
	"私簿均價（較基準）",
	"公私價位認知差",
	"私簿最佳套利對（每格毛利）",
]

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _allow_scope_switch: bool = true

var _scope_id: String = SCOPE_PORT
var _period_id: String = PERIOD_CURRENT
var _sort_id: String = SORT_DEFAULT

var _scope_bar: UITabBar = null
var _period_bar: UITabBar = null
var _sort_bar: UITabBar = null
var _coverage_lbl: Label = null
var _hdr_labels: Array[Label] = []
var _scroll: ScrollContainer = null
var _rows_vbox: VBoxContainer = null
var _row_pool: Array[Dictionary] = []
var _empty_lbl: Label = null

var _row_sb_even: StyleBoxFlat = null
var _row_sb_odd: StyleBoxFlat = null
var _last_rows: Array = []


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
	add_theme_constant_override("separation", 8)

	_row_sb_even = StyleBoxFlat.new()
	_row_sb_even.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	_row_sb_even.border_color = Color(0.71, 0.65, 0.54, 0.38)
	_row_sb_even.border_width_bottom = 1
	_row_sb_even.content_margin_left = 8
	_row_sb_even.content_margin_right = 8
	_row_sb_even.content_margin_top = 4
	_row_sb_even.content_margin_bottom = 4

	_row_sb_odd = StyleBoxFlat.new()
	_row_sb_odd.bg_color = Color(0.55, 0.42, 0.24, 0.16)
	_row_sb_odd.border_color = Color(0.71, 0.65, 0.54, 0.38)
	_row_sb_odd.border_width_bottom = 1
	_row_sb_odd.content_margin_left = 8
	_row_sb_odd.content_margin_right = 8
	_row_sb_odd.content_margin_top = 4
	_row_sb_odd.content_margin_bottom = 4

	_build_controls()
	_build_table_frame()


func _build_controls() -> void:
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

	var filter_row := HBoxContainer.new()
	filter_row.name = "MacroFilterControls"
	filter_row.add_theme_constant_override("separation", 14)
	add_child(filter_row)

	var p_lbl := Label.new()
	p_lbl.text = "統計週期"
	p_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	p_lbl.add_theme_font_size_override("font_size", 13)
	p_lbl.add_theme_color_override("font_color", INK_DARK)
	filter_row.add_child(p_lbl)

	_period_bar = UITabBar.new()
	_period_bar.name = "MacroPeriodTabBar"
	_period_bar.custom_minimum_size = Vector2(360.0, 32.0)
	_period_bar.setup(_assets, _tb, [
		{"id": PERIOD_CURRENT, "label": "當下快照"},
		{"id": PERIOD_DAYS_30, "label": "近 30 日"},
		{"id": PERIOD_DAYS_360, "label": "近 1 年"},
		{"id": PERIOD_ALL_TIME, "label": "開局至今"},
	], 0, true, 32, 10)
	_period_bar.tab_changed.connect(_on_period_tab_changed)
	filter_row.add_child(_period_bar)

	var s_lbl := Label.new()
	s_lbl.text = "排序"
	s_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	s_lbl.add_theme_font_size_override("font_size", 13)
	s_lbl.add_theme_color_override("font_color", INK_DARK)
	filter_row.add_child(s_lbl)

	_sort_bar = UITabBar.new()
	_sort_bar.name = "MacroSortTabBar"
	_sort_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sort_items: Array = [
		{"id": SORT_DEFAULT, "label": "預設貨序"},
		{"id": SORT_PROFIT_SPACE, "label": "每格毛利"},
		{"id": SORT_DEVIATION, "label": "均價偏離"},
	]
	if _allow_scope_switch:
		sort_items.append({"id": SORT_DIFF, "label": "公私認知差"})
	_sort_bar.setup(_assets, _tb, sort_items, 0, true, 32, 10)
	_sort_bar.tab_changed.connect(_on_sort_tab_changed)
	filter_row.add_child(_sort_bar)


func _build_table_frame() -> void:
	var frame := UIPaperGridFrame.new()
	frame.name = "MacroStatsPaperFrame"
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.setup(_assets, _tb, [], false)
	add_child(frame)

	var body: VBoxContainer = frame.body_container()
	body.add_theme_constant_override("separation", 4)

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 6, 2)
	body.add_child(top_div)

	var hdr_margin := MarginContainer.new()
	hdr_margin.add_theme_constant_override("margin_left", 8)
	hdr_margin.add_theme_constant_override("margin_right", 8 + SCROLL_GUTTER_PX)
	body.add_child(hdr_margin)

	var hdr_row := HBoxContainer.new()
	hdr_row.name = "MacroHeaderRow"
	hdr_row.add_theme_constant_override("separation", COL_GAP_PX)
	hdr_margin.add_child(hdr_row)

	_hdr_labels.clear()
	for i in range(HDR_SINGLE.size()):
		var hl := Label.new()
		hl.text = HDR_SINGLE[i]
		hl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hl.size_flags_stretch_ratio = COL_RATIOS_SINGLE[i]
		hl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if i == 0 else HORIZONTAL_ALIGNMENT_RIGHT
		hl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		hl.clip_text = true
		hl.add_theme_font_override("font", _tb.bold_font())
		hl.add_theme_font_size_override("font_size", 13)
		hl.add_theme_color_override("font_color", INK_DARK)
		hdr_row.add_child(hl)
		_hdr_labels.append(hl)

	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 6, 2)
	body.add_child(bot_div)

	_scroll = ScrollContainer.new()
	_scroll.name = "MacroTableScroll"
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(_scroll)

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


func _ensure_pool(needed: int) -> void:
	while _row_pool.size() < needed:
		var idx: int = _row_pool.size()
		var panel := PanelContainer.new()
		panel.name = "MacroRow_%d" % idx
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		panel.custom_minimum_size = Vector2(0.0, float(ROW_H_PX))
		panel.add_theme_stylebox_override("panel", _row_sb_even if (idx % 2 == 0) else _row_sb_odd)

		var hb := HBoxContainer.new()
		hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hb.add_theme_constant_override("separation", COL_GAP_PX)
		panel.add_child(hb)

		var good_slot := HBoxContainer.new()
		good_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		good_slot.size_flags_stretch_ratio = COL_RATIOS_SINGLE[0]
		good_slot.add_theme_constant_override("separation", 6)
		hb.add_child(good_slot)

		var icon := TextureRect.new()
		icon.custom_minimum_size = Vector2(22.0, 22.0)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		icon.add_to_group("ui_decorative")
		good_slot.add_child(icon)

		var c0 := Label.new()
		c0.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		c0.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		c0.clip_text = true
		c0.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		c0.add_theme_font_size_override("font_size", 13)
		c0.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_numeric_font(c0)
		good_slot.add_child(c0)

		var lbls: Array[Label] = [c0]
		for ci in range(1, HDR_SINGLE.size()):
			var cl := Label.new()
			cl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cl.size_flags_stretch_ratio = COL_RATIOS_SINGLE[ci]
			cl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			cl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			cl.clip_text = true
			cl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			cl.add_theme_font_size_override("font_size", 13)
			cl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_numeric_font(cl)
			hb.add_child(cl)
			lbls.append(cl)

		_rows_vbox.add_child(panel)
		_row_pool.append({
			"panel": panel,
			"good_slot": good_slot,
			"icon": icon,
			"labels": lbls,
		})


func update_data(data: Dictionary) -> void:
	if data.is_empty():
		return
	var is_diff: bool = (_scope_id == SCOPE_DIFF and _allow_scope_switch)
	_coverage_lbl.text = String(data.get("coverage_text", ""))

	var hdrs: PackedStringArray = HDR_DIFF if is_diff else HDR_SINGLE
	var ratios: Array[float] = COL_RATIOS_DIFF if is_diff else COL_RATIOS_SINGLE
	for i in range(_hdr_labels.size()):
		_hdr_labels[i].text = hdrs[i]
		_hdr_labels[i].size_flags_stretch_ratio = ratios[i]

	var rows: Array = (data.get("rows", []) as Array).duplicate()
	_sort_rows(rows, is_diff)
	_last_rows = rows

	_empty_lbl.visible = rows.is_empty()
	_ensure_pool(rows.size())

	for idx in range(_row_pool.size()):
		var entry: Dictionary = _row_pool[idx]
		var panel: PanelContainer = entry["panel"] as PanelContainer
		if idx >= rows.size():
			panel.visible = false
			continue
		panel.visible = true
		var r: Dictionary = rows[idx] as Dictionary
		var good_slot: HBoxContainer = entry["good_slot"] as HBoxContainer
		good_slot.size_flags_stretch_ratio = ratios[0]
		var icon: TextureRect = entry["icon"] as TextureRect
		icon.texture = _assets.get_good_texture(String(r.get("good_id", "")))
		var lbls: Array[Label] = entry["labels"] as Array[Label]
		for ci in range(1, lbls.size()):
			lbls[ci].size_flags_stretch_ratio = ratios[ci]

		var cols: Array = r.get("columns", []) as Array
		var colors: Array = r.get("colors", []) as Array
		for ci in range(lbls.size()):
			lbls[ci].text = String(cols[ci]) if ci < cols.size() else "—"
			var col_val: Color = colors[ci] as Color if (ci < colors.size() and colors[ci] is Color) else INK_DARK
			lbls[ci].add_theme_color_override("font_color", col_val)


func _sort_rows(rows: Array, is_diff: bool) -> void:
	if _sort_id == SORT_DEFAULT:
		return
	if _sort_id == SORT_PROFIT_SPACE:
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var pa: int = int(a.get("sort_profit_space", -1))
			var pb: int = int(b.get("sort_profit_space", -1))
			if pa != pb:
				return pa > pb
			return int(a.get("default_idx", 0)) < int(b.get("default_idx", 0)))
	elif _sort_id == SORT_DEVIATION:
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var da: int = absi(int(a.get("sort_deviation_bps", 0)))
			var db: int = absi(int(b.get("sort_deviation_bps", 0)))
			if da != db:
				return da > db
			return int(a.get("default_idx", 0)) < int(b.get("default_idx", 0)))
	elif _sort_id == SORT_DIFF and is_diff:
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var xa: int = absi(int(a.get("sort_delta_price_raw", 0)))
			var xb: int = absi(int(b.get("sort_delta_price_raw", 0)))
			if xa != xb:
				return xa > xb
			return int(a.get("default_idx", 0)) < int(b.get("default_idx", 0)))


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
	_period_id = pid
	var idx: int = 0
	if pid == PERIOD_DAYS_30:
		idx = 1
	elif pid == PERIOD_DAYS_360:
		idx = 2
	elif pid == PERIOD_ALL_TIME:
		idx = 3
	if _period_bar != null:
		_period_bar.set_active_index(idx, false)
	if emit_sig:
		state_changed.emit(_scope_id, _period_id, _sort_id)


func set_sort(sid: String, emit_sig: bool = false) -> void:
	_sort_id = sid
	var idx: int = 0
	if sid == SORT_PROFIT_SPACE:
		idx = 1
	elif sid == SORT_DEVIATION:
		idx = 2
	elif sid == SORT_DIFF and _allow_scope_switch:
		idx = 3
	if _sort_bar != null:
		_sort_bar.set_active_index(idx, false)
	if emit_sig:
		state_changed.emit(_scope_id, _period_id, _sort_id)


func scope_id() -> String:
	return _scope_id


func period_id() -> String:
	return _period_id


func sort_id() -> String:
	return _sort_id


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
		"coverage_label": _coverage_lbl,
		"scroll": _scroll,
		"row_pool": _row_pool,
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
