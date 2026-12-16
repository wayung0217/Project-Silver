extends Control
## M6 批次三「淡底重器」帳房財務損益與全圖對帳總冊視窗（1480×860 置中大視窗）：
## 1. 頂部即時呈現三大硬紅線誤差徽章（現金調節／船隊對商會／城主雙分部，全 0 顯示綠燈）；
## 2. 內建 3 大會計報表分頁：
##    - 【本號總帳與船隊損益】：資產與現金調節總卡 + 現役船隊／退役歸檔／非船隊損益明細；
##    - 【十六港四帳與雙分部明細】：16 城地標等級、城主現金與最低谷、工坊分部、住宅分部與市政公庫（可排序）；
##    - 【天下商道與三大賽道對標】：開船 vs 開工坊 T1-T3 vs 蓋房收租三圈年化 ROI ＋ 三大流派與 22 商排行。
## 3. 所有數值與比率均採純整數 `_raw`／`BigFrac` 對齊 `accounting.gd`，零 float 商業運算，tnum 等寬右對齊。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

signal modal_closed()

const TAB_PLAYER: int = 0
const TAB_CITIES: int = 1
const TAB_MACRO: int = 2

const SORT_CITY: String = "city"
const SORT_PROFIT: String = "profit"
const SORT_TREASURY: String = "treasury"

const MODAL_MARGIN_H: int = 220
const MODAL_MARGIN_V: int = 110
const TAB_LABELS: PackedStringArray = [
	"本號總帳與船隊損益",
	"十六港四帳與雙分部明細",
	"天下商道與三大賽道對標",
]
const MONEY_DECIMALS: int = 1
const PCT_DECIMALS: int = 1
const YEAR_DECIMALS: int = 1

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null

var _active_tab: int = TAB_PLAYER
var _city_sort_key: String = SORT_CITY
var _last_report_data: Dictionary = {}
var _rendered_counts: Dictionary = {
	"player_rows": 0,
	"city_rows": 0,
	"macro_track_rows": 0,
	"trader_rows": 0,
}

var _date_label: Label = null
var _badge_cash: Label = null
var _badge_fleet: Label = null
var _badge_lord: Label = null
var _tab_buttons: Array = []

var _page_player: VBoxContainer = null
var _player_kpi_grid: GridContainer = null
var _player_rows_box: VBoxContainer = null
var _player_reconcile_lbl: Label = null

var _page_cities: VBoxContainer = null
var _sort_city_btn: Button = null
var _sort_profit_btn: Button = null
var _sort_treasury_btn: Button = null
var _cities_rows_box: VBoxContainer = null

var _page_macro: VBoxContainer = null
var _macro_tracks_box: VBoxContainer = null
var _player_rank_banner: Label = null
var _archetype_rows_box: VBoxContainer = null
var _trader_rank_rows_box: VBoxContainer = null


func setup(session: GameSession, assets: AssetProvider, themes: ThemeBuilder) -> void:
	_session = session
	_assets = assets
	_themes = themes
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.name = "ModalBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.70)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", MODAL_MARGIN_H)
	margin.add_theme_constant_override("margin_right", MODAL_MARGIN_H)
	margin.add_theme_constant_override("margin_top", MODAL_MARGIN_V)
	margin.add_theme_constant_override("margin_bottom", MODAL_MARGIN_V)
	add_child(margin)

	var outer_frame := PanelContainer.new()
	outer_frame.name = "ModalFramePanel"
	outer_frame.add_theme_stylebox_override("panel", _assets.build_patch_stylebox("UI_Panel_Drawer_Main", 26, 26, 14, 14))
	margin.add_child(outer_frame)

	var page_panel := PanelContainer.new()
	page_panel.add_theme_stylebox_override("panel", _make_parchment_style())
	outer_frame.add_child(page_panel)

	var root_vbox := VBoxContainer.new()
	root_vbox.add_theme_constant_override("separation", 10)
	page_panel.add_child(root_vbox)

	# 標題列與三大硬紅線對帳狀態徽章
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	root_vbox.add_child(hdr)

	var title_col := VBoxContainer.new()
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_col.add_theme_constant_override("separation", 2)
	hdr.add_child(title_col)

	var title_lbl := Label.new()
	title_lbl.name = "ModalTitleLabel"
	title_lbl.text = "《白銀世紀》帳房財務總冊"
	title_lbl.add_theme_font_override("font", _themes.bold_font())
	title_lbl.add_theme_font_size_override("font_size", 24)
	title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	title_col.add_child(title_lbl)

	_date_label = Label.new()
	_date_label.name = "ModalDateLabel"
	_date_label.add_theme_font_size_override("font_size", 13)
	_date_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_themes.apply_numeric_font(_date_label)
	title_col.add_child(_date_label)

	_badge_cash = _make_redline_badge(hdr, "現金調節：0")
	_badge_fleet = _make_redline_badge(hdr, "船隊對帳：0")
	_badge_lord = _make_redline_badge(hdr, "城主雙分部：0")

	var btn_refresh := Button.new()
	btn_refresh.name = "BtnRefreshModal"
	btn_refresh.text = "刷新"
	btn_refresh.custom_minimum_size = Vector2(72, 36)
	_themes.style_secondary_button(btn_refresh)
	btn_refresh.pressed.connect(refresh)
	hdr.add_child(btn_refresh)

	var btn_close := Button.new()
	btn_close.name = "BtnCloseModal"
	btn_close.text = "關閉 (Esc)"
	btn_close.custom_minimum_size = Vector2(108, 36)
	_themes.style_secondary_button(btn_close)
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	# 3 大分頁切換列
	var tab_bar := HBoxContainer.new()
	tab_bar.add_theme_constant_override("separation", 8)
	root_vbox.add_child(tab_bar)

	_tab_buttons.clear()
	for idx in range(TAB_LABELS.size()):
		var tb := Button.new()
		tb.name = "BtnAccountingTab_%d" % idx
		tb.text = TAB_LABELS[idx]
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size = Vector2(0, 38)
		tb.add_theme_font_size_override("font_size", 15)
		tb.pressed.connect(_on_tab_pressed.bind(idx))
		tab_bar.add_child(tb)
		_tab_buttons.append(tb)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0, 2)
	div.color = _assets.color_of("bronze_gold")
	root_vbox.add_child(div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_child(body_stack)

	_build_page_player(body_stack)
	_build_page_cities(body_stack)
	_build_page_macro(body_stack)


func _make_redline_badge(parent: Node, init_text: String) -> Label:
	var pill := PanelContainer.new()
	pill.add_theme_stylebox_override("panel", _make_soft_card_style())
	parent.add_child(pill)
	var lbl := Label.new()
	lbl.text = init_text
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	_themes.apply_numeric_font(lbl)
	pill.add_child(lbl)
	return lbl


func _make_parchment_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("good_slot_border")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.content_margin_left = 14
	sb.content_margin_right = 14
	sb.content_margin_top = 12
	sb.content_margin_bottom = 12
	return sb


func _make_soft_card_style(highlight: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.94, 0.90, 0.83, 1) if highlight else _assets.color_of("good_slot_bg")
	sb.border_color = _assets.color_of("bronze_gold") if highlight else _assets.color_of("good_slot_border")
	var bw: int = 2 if highlight else 1
	sb.border_width_left = bw
	sb.border_width_top = bw
	sb.border_width_right = bw
	sb.border_width_bottom = bw
	sb.corner_radius_top_left = 3
	sb.corner_radius_top_right = 3
	sb.corner_radius_bottom_left = 3
	sb.corner_radius_bottom_right = 3
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	return sb


func _make_row_bg_style(kind: String) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if kind == "header":
		sb.bg_color = Color(0.24, 0.20, 0.17, 1)
		sb.border_color = _assets.color_of("bronze_gold")
		sb.border_width_bottom = 2
	elif kind == "total":
		sb.bg_color = Color(0.91, 0.86, 0.77, 1)
		sb.border_color = _assets.color_of("bronze_gold")
		sb.border_width_top = 2
		sb.border_width_bottom = 2
	elif kind == "alt":
		sb.bg_color = Color(0.95, 0.92, 0.86, 1)
	else:
		sb.bg_color = _assets.color_of("parchment_card")
	sb.content_margin_left = 6
	sb.content_margin_right = 6
	sb.content_margin_top = 5
	sb.content_margin_bottom = 5
	return sb


func _style_active_tab(btn: Button) -> void:
	var tint := Color(0.84, 0.80, 0.74, 1)
	btn.add_theme_stylebox_override("normal", _assets.build_patch_stylebox("UI_Btn_Primary_Bronze_Normal", 18, 10, 14, 8, tint))
	btn.add_theme_stylebox_override("hover", _assets.build_patch_stylebox("UI_Btn_Primary_Bronze_Normal", 18, 10, 14, 8, Color(0.90, 0.86, 0.80, 1)))
	btn.add_theme_stylebox_override("pressed", _assets.build_patch_stylebox("UI_Btn_Primary_Bronze_Normal", 18, 10, 14, 8, Color(0.78, 0.74, 0.68, 1)))
	btn.add_theme_color_override("font_color", Color(0.98, 0.94, 0.86))


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func _build_page_player(parent: Control) -> void:
	_page_player = VBoxContainer.new()
	_page_player.name = "PagePlayerLedger"
	_page_player.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_player.add_theme_constant_override("separation", 10)
	parent.add_child(_page_player)

	var kpi_panel := PanelContainer.new()
	kpi_panel.add_theme_stylebox_override("panel", _make_soft_card_style(true))
	_page_player.add_child(kpi_panel)

	var kpi_wrap := VBoxContainer.new()
	kpi_wrap.add_theme_constant_override("separation", 6)
	kpi_panel.add_child(kpi_wrap)

	var kpi_title := Label.new()
	kpi_title.text = "資產負債與現金調節總卡（大明海商總號）"
	kpi_title.add_theme_font_override("font", _themes.bold_font())
	kpi_title.add_theme_font_size_override("font_size", 16)
	kpi_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	kpi_wrap.add_child(kpi_title)

	_player_kpi_grid = GridContainer.new()
	_player_kpi_grid.columns = 4
	_player_kpi_grid.add_theme_constant_override("h_separation", 10)
	_player_kpi_grid.add_theme_constant_override("v_separation", 6)
	kpi_wrap.add_child(_player_kpi_grid)

	var tbl_hdr_row := HBoxContainer.new()
	tbl_hdr_row.add_theme_constant_override("separation", 8)
	_page_player.add_child(tbl_hdr_row)

	var tbl_title := Label.new()
	tbl_title.text = "旗下船隊與非船隊損益明細表"
	tbl_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tbl_title.add_theme_font_override("font", _themes.bold_font())
	tbl_title.add_theme_font_size_override("font_size", 16)
	tbl_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	tbl_hdr_row.add_child(tbl_title)

	_player_reconcile_lbl = Label.new()
	_player_reconcile_lbl.add_theme_font_size_override("font_size", 14)
	_themes.apply_numeric_font(_player_reconcile_lbl)
	tbl_hdr_row.add_child(_player_reconcile_lbl)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_page_player.add_child(scroll)

	_player_rows_box = VBoxContainer.new()
	_player_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_player_rows_box.add_theme_constant_override("separation", 2)
	scroll.add_child(_player_rows_box)


func _build_page_cities(parent: Control) -> void:
	_page_cities = VBoxContainer.new()
	_page_cities.name = "PageCitiesAudit"
	_page_cities.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_cities.add_theme_constant_override("separation", 8)
	parent.add_child(_page_cities)

	var sort_bar := HBoxContainer.new()
	sort_bar.add_theme_constant_override("separation", 8)
	_page_cities.add_child(sort_bar)

	var sort_lbl := Label.new()
	sort_lbl.text = "十六港明細排序："
	sort_lbl.add_theme_font_override("font", _themes.bold_font())
	sort_lbl.add_theme_font_size_override("font_size", 15)
	sort_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	sort_bar.add_child(sort_lbl)

	_sort_city_btn = Button.new()
	_sort_city_btn.text = "依港口編號"
	_sort_city_btn.custom_minimum_size = Vector2(110, 30)
	_sort_city_btn.pressed.connect(set_city_sort.bind(SORT_CITY))
	sort_bar.add_child(_sort_city_btn)

	_sort_profit_btn = Button.new()
	_sort_profit_btn.text = "依城主純利"
	_sort_profit_btn.custom_minimum_size = Vector2(110, 30)
	_sort_profit_btn.pressed.connect(set_city_sort.bind(SORT_PROFIT))
	sort_bar.add_child(_sort_profit_btn)

	_sort_treasury_btn = Button.new()
	_sort_treasury_btn.text = "依公庫公帑"
	_sort_treasury_btn.custom_minimum_size = Vector2(110, 30)
	_sort_treasury_btn.pressed.connect(set_city_sort.bind(SORT_TREASURY))
	sort_bar.add_child(_sort_treasury_btn)

	var note_lbl := Label.new()
	note_lbl.text = "（含獨立城主工坊實業／住宅收租雙分部、最低谷現金與市政公庫地租＋貿易稅）"
	note_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	note_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	note_lbl.add_theme_font_size_override("font_size", 13)
	note_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	sort_bar.add_child(note_lbl)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_page_cities.add_child(scroll)

	_cities_rows_box = VBoxContainer.new()
	_cities_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cities_rows_box.add_theme_constant_override("separation", 2)
	scroll.add_child(_cities_rows_box)


func _build_page_macro(parent: Control) -> void:
	_page_macro = VBoxContainer.new()
	_page_macro.name = "PageMacroBenchmarks"
	_page_macro.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_macro.add_theme_constant_override("separation", 8)
	parent.add_child(_page_macro)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_page_macro.add_child(scroll)

	var wrap := VBoxContainer.new()
	wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_theme_constant_override("separation", 12)
	scroll.add_child(wrap)

	var t1_hdr := Label.new()
	t1_hdr.text = "一、三大賽道報酬率橫向對標（開船貿易 vs 開工坊 T1-T3 vs 蓋房收租三圈）"
	t1_hdr.add_theme_font_override("font", _themes.bold_font())
	t1_hdr.add_theme_font_size_override("font_size", 16)
	t1_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	wrap.add_child(t1_hdr)

	_macro_tracks_box = VBoxContainer.new()
	_macro_tracks_box.add_theme_constant_override("separation", 2)
	wrap.add_child(_macro_tracks_box)

	var rank_banner_card := PanelContainer.new()
	rank_banner_card.add_theme_stylebox_override("panel", _make_soft_card_style(true))
	wrap.add_child(rank_banner_card)

	_player_rank_banner = Label.new()
	_themes.apply_bold_numeric_font(_player_rank_banner)
	_player_rank_banner.add_theme_font_size_override("font_size", 15)
	_player_rank_banner.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	rank_banner_card.add_child(_player_rank_banner)

	var t2_hdr := Label.new()
	t2_hdr.text = "二、三大商幫流派彙總（全海圖 22 商）"
	t2_hdr.add_theme_font_override("font", _themes.bold_font())
	t2_hdr.add_theme_font_size_override("font_size", 16)
	t2_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	wrap.add_child(t2_hdr)

	_archetype_rows_box = VBoxContainer.new()
	_archetype_rows_box.add_theme_constant_override("separation", 2)
	wrap.add_child(_archetype_rows_box)

	var t3_hdr := Label.new()
	t3_hdr.text = "三、天下二十二商號損益與期末現金排行"
	t3_hdr.add_theme_font_override("font", _themes.bold_font())
	t3_hdr.add_theme_font_size_override("font_size", 16)
	t3_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	wrap.add_child(t3_hdr)

	_trader_rank_rows_box = VBoxContainer.new()
	_trader_rank_rows_box.add_theme_constant_override("separation", 2)
	wrap.add_child(_trader_rank_rows_box)


func open_modal(initial_tab: int = -1) -> void:
	if initial_tab >= TAB_PLAYER and initial_tab <= TAB_MACRO:
		_active_tab = initial_tab
	visible = true
	refresh()


func close_modal() -> void:
	if not visible:
		return
	visible = false
	modal_closed.emit()


func toggle_modal() -> void:
	if visible:
		close_modal()
	else:
		open_modal()


func set_active_tab(tab_idx: int) -> void:
	_active_tab = clampi(tab_idx, TAB_PLAYER, TAB_MACRO)
	if visible:
		_sync_tab_visibility()
		_render_active_page()


func set_city_sort(sort_key: String) -> void:
	_city_sort_key = sort_key
	if visible and _active_tab == TAB_CITIES:
		_render_cities_page()


func active_tab() -> int:
	return _active_tab


func city_sort_key() -> String:
	return _city_sort_key


func last_report_data() -> Dictionary:
	return _last_report_data


func rendered_row_counts() -> Dictionary:
	return _rendered_counts.duplicate()


func refresh() -> void:
	if _session == null or not _session.is_ready():
		return
	_date_label.text = _session.format_jiajing_datetime()
	_last_report_data = _session.build_accounting_report_data()
	_sync_redline_badges()
	_sync_tab_visibility()
	_render_active_page()


func _sync_redline_badges() -> void:
	var rl: Dictionary = _last_report_data.get("redlines", {})
	var c_diff: int = int(rl.get("cash_max_diff_raw", 0))
	var f_diff: int = int(rl.get("fleet_max_diff_raw", 0))
	var l_diff: int = int(rl.get("lord_div_max_diff_raw", 0))
	_set_badge(_badge_cash, "現金調節", c_diff)
	_set_badge(_badge_fleet, "船隊對帳", f_diff)
	_set_badge(_badge_lord, "城主雙分部", l_diff)


func _set_badge(lbl: Label, prefix: String, diff_raw: int) -> void:
	lbl.text = "%s：%s" % [prefix, _session.format_money_raw(diff_raw, 0) if diff_raw != 0 else "0（無誤）"]
	lbl.add_theme_color_override(
		"font_color",
		_assets.color_of("profit_green") if diff_raw == 0 else _assets.color_of("loss_red")
	)


func _sync_tab_visibility() -> void:
	for idx in range(_tab_buttons.size()):
		var tb: Button = _tab_buttons[idx]
		if idx == _active_tab:
			_style_active_tab(tb)
		else:
			_themes.style_secondary_button(tb)
	_page_player.visible = (_active_tab == TAB_PLAYER)
	_page_cities.visible = (_active_tab == TAB_CITIES)
	_page_macro.visible = (_active_tab == TAB_MACRO)


func _render_active_page() -> void:
	if _last_report_data.is_empty():
		return
	if _active_tab == TAB_PLAYER:
		_render_player_page()
	elif _active_tab == TAB_CITIES:
		_render_cities_page()
	elif _active_tab == TAB_MACRO:
		_render_macro_page()


func _make_cell(text_val: String, width_px: int, right_align: bool, col_override: Variant = null, bold: bool = false, is_header: bool = false) -> Label:
	var lbl := Label.new()
	lbl.text = text_val
	lbl.custom_minimum_size = Vector2(width_px, 0)
	lbl.clip_text = true
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if right_align else HORIZONTAL_ALIGNMENT_LEFT
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.add_theme_font_size_override("font_size", 13)
	if right_align and not is_header:
		if bold:
			_themes.apply_bold_numeric_font(lbl)
		else:
			_themes.apply_numeric_font(lbl)
	elif bold or is_header:
		lbl.add_theme_font_override("font", _themes.bold_font())
	if col_override is Color:
		lbl.add_theme_color_override("font_color", col_override as Color)
	elif is_header:
		lbl.add_theme_color_override("font_color", Color(0.97, 0.94, 0.86))
	else:
		lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	return lbl


func _add_table_row(container: Node, cells: Array, row_kind: String) -> void:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _make_row_bg_style(row_kind))
	container.add_child(panel)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	panel.add_child(hb)
	for c in cells:
		hb.add_child(c as Control)


func _profit_color(raw_val: int) -> Color:
	if raw_val > 0:
		return _assets.color_of("profit_green")
	if raw_val < 0:
		return _assets.color_of("loss_red")
	return _assets.color_of("charcoal_ink")


func _add_kpi_card(title_txt: String, val_txt: String, sub_txt: String, val_color: Color) -> void:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _make_soft_card_style())
	_player_kpi_grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)

	var t_lbl := Label.new()
	t_lbl.text = title_txt
	t_lbl.add_theme_font_size_override("font_size", 12)
	t_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(t_lbl)

	var v_lbl := Label.new()
	v_lbl.text = val_txt
	_themes.apply_bold_numeric_font(v_lbl)
	v_lbl.add_theme_font_size_override("font_size", 17)
	v_lbl.add_theme_color_override("font_color", val_color)
	vb.add_child(v_lbl)

	if not sub_txt.is_empty():
		var s_lbl := Label.new()
		s_lbl.text = sub_txt
		s_lbl.add_theme_font_size_override("font_size", 11)
		s_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_themes.apply_numeric_font(s_lbl)
		vb.add_child(s_lbl)


func _render_player_page() -> void:
	_clear_children(_player_kpi_grid)
	_clear_children(_player_rows_box)

	var pl: Dictionary = _last_report_data.get("player_ledger", {})
	var owner_b: Dictionary = pl.get("owner_bucket", {})
	var open_raw: int = int(pl.get("opening_cash_raw", 0))
	var end_raw: int = int(pl.get("ending_cash_raw", 0))
	var inv_tot_raw: int = int(pl.get("total_inventory_raw", 0))
	var cargo_inv_raw: int = int(pl.get("cargo_inventory_raw", 0))
	var wh_inv_raw: int = int(pl.get("warehouse_inventory_raw", 0))
	var capex_raw: int = int(owner_b.get("total_capex_raw", 0))
	var op_net_raw: int = int(owner_b.get("operating_net_profit_raw", 0))
	var non_op_raw: int = int(owner_b.get("non_operating_net_raw", 0)) - int(owner_b.get("non_operating_expense_raw", 0))
	var cash_diff_raw: int = int(pl.get("cash_recon_diff_raw", 0))
	var tot_diff_raw: int = int(pl.get("total_vs_owner_diff_raw", 0))
	var ink: Color = _assets.color_of("charcoal_ink")

	_add_kpi_card("期初本金", "%s 兩" % _session.format_money_raw(open_raw, MONEY_DECIMALS), "初始注資", ink)
	_add_kpi_card("期末庫銀", "%s 兩" % _session.format_money_raw(end_raw, MONEY_DECIMALS), "較期初 %s" % _session.format_signed_money_raw(end_raw - open_raw, MONEY_DECIMALS), ink)
	_add_kpi_card("在船＋在倉存貨估值", "%s 兩" % _session.format_money_raw(inv_tot_raw, MONEY_DECIMALS), "船艙 %s / 倉庫 %s" % [_session.format_money_raw(cargo_inv_raw, 0), _session.format_money_raw(wh_inv_raw, 0)], ink)
	_add_kpi_card("累計資本支出 (CapEx)", "%s 兩" % _session.format_money_raw(capex_raw, MONEY_DECIMALS), "造船／買船／建設", ink)
	_add_kpi_card("累計營業純利", "%s 兩" % _session.format_signed_money_raw(op_net_raw, MONEY_DECIMALS), "毛利 %s 兩" % _session.format_signed_money_raw(int(owner_b.get("gross_profit_raw", 0)), 0), _profit_color(op_net_raw))
	_add_kpi_card("業外淨收支", "%s 兩" % _session.format_signed_money_raw(non_op_raw, MONEY_DECIMALS), "退單折損／補貼等", _profit_color(non_op_raw))
	_add_kpi_card("總資產估值（銀＋貨）", "%s 兩" % _session.format_money_raw(end_raw + inv_tot_raw, MONEY_DECIMALS), "含未稅庫存帳面價值", ink)
	_add_kpi_card(
		"會計現金調節差額",
		"%s 兩" % _session.format_money_raw(cash_diff_raw, 2),
		"總帳差額 %s 兩" % _session.format_money_raw(tot_diff_raw, 2),
		_assets.color_of("profit_green") if (cash_diff_raw == 0 and tot_diff_raw == 0) else _assets.color_of("loss_red")
	)

	_player_reconcile_lbl.text = "本號明細合計對總帳誤差：%s 兩" % _session.format_money_raw(tot_diff_raw, 2)
	_player_reconcile_lbl.add_theme_color_override(
		"font_color",
		_assets.color_of("profit_green") if tot_diff_raw == 0 else _assets.color_of("loss_red")
	)

	var col_w: Array[int] = [148, 224, 98, 98, 98, 72, 86, 86, 86, 86, 102, 98]
	_add_table_row(_player_rows_box, [
		_make_cell("核算項目", col_w[0], false, null, true, true),
		_make_cell("編組／狀態備註", col_w[1], false, null, true, true),
		_make_cell("銷貨營收", col_w[2], true, null, true, true),
		_make_cell("不含稅COGS", col_w[3], true, null, true, true),
		_make_cell("毛利", col_w[4], true, null, true, true),
		_make_cell("毛利率%", col_w[5], true, null, true, true),
		_make_cell("貿易稅", col_w[6], true, null, true, true),
		_make_cell("水手薪", col_w[7], true, null, true, true),
		_make_cell("修船費", col_w[8], true, null, true, true),
		_make_cell("駁船費", col_w[9], true, null, true, true),
		_make_cell("營業純利", col_w[10], true, null, true, true),
		_make_cell("CapEx", col_w[11], true, null, true, true),
	], "header")

	var rows: Array = pl.get("rows", [])
	for r_idx in range(rows.size()):
		var r: Dictionary = rows[r_idx]
		var b: Dictionary = r.get("bucket", {})
		var gp: int = int(b.get("gross_profit_raw", 0))
		var np: int = int(b.get("operating_net_profit_raw", 0))
		var kind_s: String = "alt" if (r_idx % 2 == 1) else "normal"
		_add_table_row(_player_rows_box, [
			_make_cell(String(r.get("label", "")), col_w[0], false),
			_make_cell(String(r.get("sublabel", "")), col_w[1], false, _assets.color_of("secondary_ink")),
			_make_cell(_session.format_money_raw(int(b.get("total_revenue_raw", 0)), MONEY_DECIMALS), col_w[2], true),
			_make_cell(_session.format_money_raw(int(b.get("cogs_raw", 0)), MONEY_DECIMALS), col_w[3], true),
			_make_cell(_session.format_signed_money_raw(gp, MONEY_DECIMALS), col_w[4], true, _profit_color(gp)),
			_make_cell(_session.format_pair_value(b.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), col_w[5], true),
			_make_cell(_session.format_money_raw(int(b.get("trade_tax_raw", 0)), MONEY_DECIMALS), col_w[6], true),
			_make_cell(_session.format_money_raw(int(b.get("crew_wages_raw", 0)), MONEY_DECIMALS), col_w[7], true),
			_make_cell(_session.format_money_raw(int(b.get("ship_repair_raw", 0)), MONEY_DECIMALS), col_w[8], true),
			_make_cell(_session.format_money_raw(int(b.get("lighterage_fee_raw", 0)), MONEY_DECIMALS), col_w[9], true),
			_make_cell(_session.format_signed_money_raw(np, MONEY_DECIMALS), col_w[10], true, _profit_color(np), true),
			_make_cell(_session.format_money_raw(int(b.get("total_capex_raw", 0)), MONEY_DECIMALS), col_w[11], true),
		], kind_s)

	var tb: Dictionary = pl.get("total_row_bucket", {})
	var t_gp: int = int(tb.get("gross_profit_raw", 0))
	var t_np: int = int(tb.get("operating_net_profit_raw", 0))
	_add_table_row(_player_rows_box, [
		_make_cell("本號明細合計", col_w[0], false, null, true),
		_make_cell("與總帳差額：%s" % _session.format_money_raw(tot_diff_raw, 2), col_w[1], false, _assets.color_of("profit_green") if tot_diff_raw == 0 else _assets.color_of("loss_red"), true),
		_make_cell(_session.format_money_raw(int(tb.get("total_revenue_raw", 0)), MONEY_DECIMALS), col_w[2], true, null, true),
		_make_cell(_session.format_money_raw(int(tb.get("cogs_raw", 0)), MONEY_DECIMALS), col_w[3], true, null, true),
		_make_cell(_session.format_signed_money_raw(t_gp, MONEY_DECIMALS), col_w[4], true, _profit_color(t_gp), true),
		_make_cell(_session.format_pair_value(tb.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), col_w[5], true, null, true),
		_make_cell(_session.format_money_raw(int(tb.get("trade_tax_raw", 0)), MONEY_DECIMALS), col_w[6], true, null, true),
		_make_cell(_session.format_money_raw(int(tb.get("crew_wages_raw", 0)), MONEY_DECIMALS), col_w[7], true, null, true),
		_make_cell(_session.format_money_raw(int(tb.get("ship_repair_raw", 0)), MONEY_DECIMALS), col_w[8], true, null, true),
		_make_cell(_session.format_money_raw(int(tb.get("lighterage_fee_raw", 0)), MONEY_DECIMALS), col_w[9], true, null, true),
		_make_cell(_session.format_signed_money_raw(t_np, MONEY_DECIMALS), col_w[10], true, _profit_color(t_np), true),
		_make_cell(_session.format_money_raw(int(tb.get("total_capex_raw", 0)), MONEY_DECIMALS), col_w[11], true, null, true),
	], "total")

	_rendered_counts["player_rows"] = rows.size()


func _sync_city_sort_buttons() -> void:
	var btns: Array = [
		[_sort_city_btn, SORT_CITY],
		[_sort_profit_btn, SORT_PROFIT],
		[_sort_treasury_btn, SORT_TREASURY],
	]
	for pair_v in btns:
		var pair: Array = pair_v
		var b: Button = pair[0]
		if String(pair[1]) == _city_sort_key:
			_style_active_tab(b)
		else:
			_themes.style_secondary_button(b)


func _render_cities_page() -> void:
	_sync_city_sort_buttons()
	_clear_children(_cities_rows_box)

	var col_w: Array[int] = [134, 98, 98, 92, 92, 86, 86, 94, 94, 88, 86, 88, 94, 100, 88, 88, 102]
	_add_table_row(_cities_rows_box, [
		_make_cell("港口 (Lv/棟數)", col_w[0], false, null, true, true),
		_make_cell("城主期末現金", col_w[1], true, null, true, true),
		_make_cell("城主最低谷", col_w[2], true, null, true, true),
		_make_cell("工坊營收", col_w[3], true, null, true, true),
		_make_cell("工坊COGS", col_w[4], true, null, true, true),
		_make_cell("工坊工資", col_w[5], true, null, true, true),
		_make_cell("工坊地租", col_w[6], true, null, true, true),
		_make_cell("工坊純利", col_w[7], true, null, true, true),
		_make_cell("建廠CapEx", col_w[8], true, null, true, true),
		_make_cell("住宅房租", col_w[9], true, null, true, true),
		_make_cell("住宅地租", col_w[10], true, null, true, true),
		_make_cell("住宅NOI", col_w[11], true, null, true, true),
		_make_cell("蓋房CapEx", col_w[12], true, null, true, true),
		_make_cell("城主合併純利", col_w[13], true, null, true, true),
		_make_cell("公庫地租", col_w[14], true, null, true, true),
		_make_cell("公庫貿易稅", col_w[15], true, null, true, true),
		_make_cell("公庫公帑", col_w[16], true, null, true, true),
	], "header")

	var raw_rows: Array = (_last_report_data.get("cities_rows", []) as Array).duplicate()
	raw_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if _city_sort_key == SORT_PROFIT:
			var pa: int = int(a["cl_combined_net_raw"])
			var pb: int = int(b["cl_combined_net_raw"])
			if pa != pb:
				return pa > pb
		elif _city_sort_key == SORT_TREASURY:
			var ta: int = int(a["ct_cash_end_raw"])
			var tb_v: int = int(b["ct_cash_end_raw"])
			if ta != tb_v:
				return ta > tb_v
		return String(a["city_id"]) < String(b["city_id"]))

	for idx in range(raw_rows.size()):
		var c: Dictionary = raw_rows[idx]
		var ws_net: int = int(c["ws_net_raw"])
		var h_net: int = int(c["h_net_raw"])
		var cl_net: int = int(c["cl_combined_net_raw"])
		var kind_s: String = "alt" if (idx % 2 == 1) else "normal"
		var port_txt: String = "%s Lv%d (%d)" % [String(c["name_zh"]), int(c["tier"]), int(c["total_buildings"])]
		_add_table_row(_cities_rows_box, [
			_make_cell(port_txt, col_w[0], false),
			_make_cell(_session.format_money_raw(int(c["cl_cash_end_raw"]), 0), col_w[1], true),
			_make_cell(_session.format_money_raw(int(c["cl_min_cash_raw"]), 0), col_w[2], true),
			_make_cell(_session.format_money_raw(int(c["ws_rev_raw"]), 0), col_w[3], true),
			_make_cell(_session.format_money_raw(int(c["ws_cogs_raw"]), 0), col_w[4], true),
			_make_cell(_session.format_money_raw(int(c["ws_wages_raw"]), 0), col_w[5], true),
			_make_cell(_session.format_money_raw(int(c["ws_lr_raw"]), 0), col_w[6], true),
			_make_cell(_session.format_signed_money_raw(ws_net, 0), col_w[7], true, _profit_color(ws_net)),
			_make_cell(_session.format_money_raw(int(c["ws_capex_raw"]), 0), col_w[8], true),
			_make_cell(_session.format_money_raw(int(c["h_rent_raw"]), 0), col_w[9], true),
			_make_cell(_session.format_money_raw(int(c["h_lr_raw"]), 0), col_w[10], true),
			_make_cell(_session.format_signed_money_raw(h_net, 0), col_w[11], true, _profit_color(h_net)),
			_make_cell(_session.format_money_raw(int(c["h_capex_raw"]), 0), col_w[12], true),
			_make_cell(_session.format_signed_money_raw(cl_net, 0), col_w[13], true, _profit_color(cl_net), true),
			_make_cell(_session.format_money_raw(int(c["ct_land_rent_raw"]), 0), col_w[14], true),
			_make_cell(_session.format_money_raw(int(c["ct_trade_tax_raw"]), 0), col_w[15], true),
			_make_cell(_session.format_money_raw(int(c["ct_cash_end_raw"]), 0), col_w[16], true, null, true),
		], kind_s)

	var ct: Dictionary = _last_report_data.get("cities_totals", {})
	var tws_net: int = int(ct.get("ws_net_raw", 0))
	var th_net: int = int(ct.get("h_net_raw", 0))
	var tcl_net: int = int(ct.get("cl_combined_net_raw", 0))
	_add_table_row(_cities_rows_box, [
		_make_cell("%d 城合計" % int(ct.get("city_count", 16)), col_w[0], false, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("cl_cash_end_raw", 0)), 0), col_w[1], true, null, true),
		_make_cell("谷 %s" % _session.format_money_raw(int(ct.get("cl_min_cash_raw", 0)), 0), col_w[2], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ws_rev_raw", 0)), 0), col_w[3], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ws_cogs_raw", 0)), 0), col_w[4], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ws_wages_raw", 0)), 0), col_w[5], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ws_lr_raw", 0)), 0), col_w[6], true, null, true),
		_make_cell(_session.format_signed_money_raw(tws_net, 0), col_w[7], true, _profit_color(tws_net), true),
		_make_cell(_session.format_money_raw(int(ct.get("ws_capex_raw", 0)), 0), col_w[8], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("h_rent_raw", 0)), 0), col_w[9], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("h_lr_raw", 0)), 0), col_w[10], true, null, true),
		_make_cell(_session.format_signed_money_raw(th_net, 0), col_w[11], true, _profit_color(th_net), true),
		_make_cell(_session.format_money_raw(int(ct.get("h_capex_raw", 0)), 0), col_w[12], true, null, true),
		_make_cell(_session.format_signed_money_raw(tcl_net, 0), col_w[13], true, _profit_color(tcl_net), true),
		_make_cell(_session.format_money_raw(int(ct.get("ct_land_rent_raw", 0)), 0), col_w[14], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ct_trade_tax_raw", 0)), 0), col_w[15], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ct_cash_end_raw", 0)), 0), col_w[16], true, null, true),
	], "total")

	_rendered_counts["city_rows"] = raw_rows.size()


func _render_macro_page() -> void:
	_clear_children(_macro_tracks_box)
	_clear_children(_archetype_rows_box)
	_clear_children(_trader_rank_rows_box)

	var macro: Dictionary = _last_report_data.get("macro_benchmarks", {})
	var tb: Dictionary = macro.get("three_track", {})
	var tb_ship: Dictionary = tb.get("shipping", {})
	var tb_ws: Dictionary = tb.get("workshops", {})
	var tb_h: Dictionary = tb.get("housing", {})

	var t_cols: Array[int] = [210, 140, 140, 106, 106, 120, 130]
	_add_table_row(_macro_tracks_box, [
		_make_cell("經營賽道 / 分級", t_cols[0], false, null, true, true),
		_make_cell("總營收 (兩)", t_cols[1], true, null, true, true),
		_make_cell("營業純利 (兩)", t_cols[2], true, null, true, true),
		_make_cell("毛利率%", t_cols[3], true, null, true, true),
		_make_cell("純利率%", t_cols[4], true, null, true, true),
		_make_cell("年化 ROI%", t_cols[5], true, null, true, true),
		_make_cell("靜態回本年數", t_cols[6], true, null, true, true),
	], "header")

	var track_rows: Array = []
	var ship_np: int = int(tb_ship.get("operating_net_profit_raw", 0))
	track_rows.append([
		"開船貿易（22 商合計）",
		_session.format_money_raw(int(tb_ship.get("total_revenue_raw", 0)), MONEY_DECIMALS),
		_session.format_signed_money_raw(ship_np, MONEY_DECIMALS),
		_session.format_pair_value(tb_ship.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"),
		_session.format_pair_value(tb_ship.get("operating_net_margin_pct_pair", null), PCT_DECIMALS, "%"),
		_session.format_pair_value(tb_ship.get("annualized_capex_roi_pct_pair", null), PCT_DECIMALS, "%"),
		_session.format_pair_value(tb_ship.get("static_payback_years_pair", null), YEAR_DECIMALS, " 年"),
		ship_np,
		true,
	])

	var ws_specs: Array = [
		["T1", "工坊 T1（基礎物資）", false],
		["T2", "工坊 T2（中階加工）", false],
		["T3", "工坊 T3（高階精品）", false],
		["total", "工坊實業合計", true],
	]
	for ws_sp_v in ws_specs:
		var ws_sp: Array = ws_sp_v
		var wd: Dictionary = tb_ws.get(String(ws_sp[0]), {})
		var w_np: int = int(wd.get("operating_net_profit_raw", 0))
		track_rows.append([
			String(ws_sp[1]),
			_session.format_money_raw(int(wd.get("total_revenue_raw", 0)), MONEY_DECIMALS),
			_session.format_signed_money_raw(w_np, MONEY_DECIMALS),
			_session.format_pair_value(wd.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"),
			_session.format_pair_value(wd.get("operating_net_margin_pct_pair", null), PCT_DECIMALS, "%"),
			_session.format_pair_value(wd.get("annualized_capex_roi_pct_pair", null), PCT_DECIMALS, "%"),
			_session.format_pair_value(wd.get("static_payback_years_pair", null), YEAR_DECIMALS, " 年"),
			w_np,
			bool(ws_sp[2]),
		])

	var h_specs: Array = [
		["inner_core", "住宅內城圈", false],
		["city_outer", "住宅外城圈", false],
		["suburb", "住宅郊區圈", false],
		["total", "住宅收租合計", true],
	]
	for h_sp_v in h_specs:
		var h_sp: Array = h_sp_v
		var hd: Dictionary = tb_h.get(String(h_sp[0]), {})
		var h_np: int = int(hd.get("net_rent_profit_raw", 0))
		track_rows.append([
			String(h_sp[1]),
			_session.format_money_raw(int(hd.get("rent_income_raw", 0)), MONEY_DECIMALS),
			_session.format_signed_money_raw(h_np, MONEY_DECIMALS),
			"-",
			_session.format_pair_value(hd.get("net_rent_margin_pct_pair", null), PCT_DECIMALS, "%"),
			_session.format_pair_value(hd.get("annualized_capex_roi_pct_pair", null), PCT_DECIMALS, "%"),
			_session.format_pair_value(hd.get("static_payback_years_pair", null), YEAR_DECIMALS, " 年"),
			h_np,
			bool(h_sp[2]),
		])

	for tr_idx in range(track_rows.size()):
		var tr_r: Array = track_rows[tr_idx]
		var is_bold: bool = bool(tr_r[8])
		var np_v: int = int(tr_r[7])
		var kind_s: String = "total" if is_bold else ("alt" if (tr_idx % 2 == 1) else "normal")
		_add_table_row(_macro_tracks_box, [
			_make_cell(String(tr_r[0]), t_cols[0], false, null, is_bold),
			_make_cell(String(tr_r[1]), t_cols[1], true, null, is_bold),
			_make_cell(String(tr_r[2]), t_cols[2], true, _profit_color(np_v), is_bold),
			_make_cell(String(tr_r[3]), t_cols[3], true, null, is_bold),
			_make_cell(String(tr_r[4]), t_cols[4], true, null, is_bold),
			_make_cell(String(tr_r[5]), t_cols[5], true, null, is_bold),
			_make_cell(String(tr_r[6]), t_cols[6], true, null, is_bold),
		], kind_s)
	_rendered_counts["macro_track_rows"] = track_rows.size()

	var p_info: Dictionary = macro.get("player_rank_info", {})
	var p_net: int = int(p_info.get("operating_net_profit_raw", 0))
	_player_rank_banner.text = "本號【大明海商】營業純利排行：第 %d / %d 名  ·  累計營業純利：%s 兩  ·  期末庫銀：%s 兩" % [
		int(p_info.get("rank", 1)),
		int(p_info.get("out_of", 23)),
		_session.format_signed_money_raw(p_net, MONEY_DECIMALS),
		_session.format_money_raw(int(p_info.get("ending_cash_raw", 0)), MONEY_DECIMALS),
	]

	var a_cols: Array[int] = [160, 110, 110, 130, 130, 96, 130, 120]
	_add_table_row(_archetype_rows_box, [
		_make_cell("商幫流派", a_cols[0], false, null, true, true),
		_make_cell("商號 / 船隊 / 船數", a_cols[1], true, null, true, true),
		_make_cell("銷貨營收 (兩)", a_cols[2], true, null, true, true),
		_make_cell("不含稅COGS (兩)", a_cols[3], true, null, true, true),
		_make_cell("毛利 (兩)", a_cols[4], true, null, true, true),
		_make_cell("毛利率%", a_cols[5], true, null, true, true),
		_make_cell("營業純利 (兩)", a_cols[6], true, null, true, true),
		_make_cell("買船 CapEx (兩)", a_cols[7], true, null, true, true),
	], "header")

	var arch_rows: Array = macro.get("archetype_rows", [])
	for ar_idx in range(arch_rows.size()):
		var ar: Dictionary = arch_rows[ar_idx]
		var ab: Dictionary = ar.get("bucket", {})
		var a_gp: int = int(ab.get("gross_profit_raw", 0))
		var a_np: int = int(ab.get("operating_net_profit_raw", 0))
		var kind_s: String = "alt" if (ar_idx % 2 == 1) else "normal"
		_add_table_row(_archetype_rows_box, [
			_make_cell(String(ar.get("label", "")), a_cols[0], false),
			_make_cell("%d / %d / %d" % [int(ar.get("trader_count", 0)), int(ar.get("fleet_count", 0)), int(ar.get("ship_count", 0))], a_cols[1], true),
			_make_cell(_session.format_money_raw(int(ab.get("total_revenue_raw", 0)), MONEY_DECIMALS), a_cols[2], true),
			_make_cell(_session.format_money_raw(int(ab.get("cogs_raw", 0)), MONEY_DECIMALS), a_cols[3], true),
			_make_cell(_session.format_signed_money_raw(a_gp, MONEY_DECIMALS), a_cols[4], true, _profit_color(a_gp)),
			_make_cell(_session.format_pair_value(ab.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), a_cols[5], true),
			_make_cell(_session.format_signed_money_raw(a_np, MONEY_DECIMALS), a_cols[6], true, _profit_color(a_np), true),
			_make_cell(_session.format_money_raw(int(ab.get("capex_ship_purchase_raw", 0)), MONEY_DECIMALS), a_cols[7], true),
		], kind_s)

	var ttot: Dictionary = macro.get("traders_total", {})
	var tot_gp: int = int(ttot.get("gross_profit_raw", 0))
	var tot_np: int = int(ttot.get("operating_net_profit_raw", 0))
	_add_table_row(_archetype_rows_box, [
		_make_cell("22 商合計", a_cols[0], false, null, true),
		_make_cell("%d / %d / %d" % [int(macro.get("total_traders", 0)), int(macro.get("total_trader_fleets", 0)), int(macro.get("total_trader_ships", 0))], a_cols[1], true, null, true),
		_make_cell(_session.format_money_raw(int(ttot.get("total_revenue_raw", 0)), MONEY_DECIMALS), a_cols[2], true, null, true),
		_make_cell(_session.format_money_raw(int(ttot.get("cogs_raw", 0)), MONEY_DECIMALS), a_cols[3], true, null, true),
		_make_cell(_session.format_signed_money_raw(tot_gp, MONEY_DECIMALS), a_cols[4], true, _profit_color(tot_gp), true),
		_make_cell(_session.format_pair_value(ttot.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), a_cols[5], true, null, true),
		_make_cell(_session.format_signed_money_raw(tot_np, MONEY_DECIMALS), a_cols[6], true, _profit_color(tot_np), true),
		_make_cell(_session.format_money_raw(int(ttot.get("capex_ship_purchase_raw", 0)), MONEY_DECIMALS), a_cols[7], true, null, true),
	], "total")

	var r_cols: Array[int] = [56, 150, 110, 100, 140, 140, 140, 130]
	_add_table_row(_trader_rank_rows_box, [
		_make_cell("名次", r_cols[0], true, null, true, true),
		_make_cell("商號識別", r_cols[1], false, null, true, true),
		_make_cell("流派", r_cols[2], false, null, true, true),
		_make_cell("船隊 / 船隻", r_cols[3], true, null, true, true),
		_make_cell("期末庫銀 (兩)", r_cols[4], true, null, true, true),
		_make_cell("銷貨營收 (兩)", r_cols[5], true, null, true, true),
		_make_cell("營業純利 (兩)", r_cols[6], true, null, true, true),
		_make_cell("買船 CapEx (兩)", r_cols[7], true, null, true, true),
	], "header")

	var ranks: Array = macro.get("trader_rankings", [])
	for r_i in range(ranks.size()):
		var tr_d: Dictionary = ranks[r_i]
		var tb_d: Dictionary = tr_d.get("bucket", {})
		var tr_np: int = int(tb_d.get("operating_net_profit_raw", 0))
		var kind_s: String = "alt" if (r_i % 2 == 1) else "normal"
		_add_table_row(_trader_rank_rows_box, [
			_make_cell("#%d" % (r_i + 1), r_cols[0], true),
			_make_cell(String(tr_d.get("trader_id", "")), r_cols[1], false),
			_make_cell(String(tr_d.get("archetype_label", "")), r_cols[2], false, _assets.color_of("secondary_ink")),
			_make_cell("%d / %d" % [int(tr_d.get("fleet_count", 0)), int(tr_d.get("ship_count", 0))], r_cols[3], true),
			_make_cell(_session.format_money_raw(int(tr_d.get("cash_end_raw", 0)), MONEY_DECIMALS), r_cols[4], true),
			_make_cell(_session.format_money_raw(int(tb_d.get("total_revenue_raw", 0)), MONEY_DECIMALS), r_cols[5], true),
			_make_cell(_session.format_signed_money_raw(tr_np, MONEY_DECIMALS), r_cols[6], true, _profit_color(tr_np), true),
			_make_cell(_session.format_money_raw(int(tb_d.get("capex_ship_purchase_raw", 0)), MONEY_DECIMALS), r_cols[7], true),
		], kind_s)
	_rendered_counts["trader_rows"] = ranks.size()


func _on_tab_pressed(tab_idx: int) -> void:
	set_active_tab(tab_idx)
