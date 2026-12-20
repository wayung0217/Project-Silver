extends Control
## G8C 批次一「本號大帳房財務總冊」（x=40, y=80, w=1480, h=960）：
## 1. 全面換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UITabBar、UIInkDivider、
##    UIPaperGridFrame（古籍雙重朱絲欄）、UIBeadGauge 與 UIMotion；
## 2. 徹底移除正式畫面外露之 QA 對帳除錯字串（現金調節／無誤）、國字公文前綴、
##    單字方印、黑底 StyleBoxFlat 表頭與內部 ID 裸露；
## 3. 保留全部公開介面、排序與三頁筆數契約（city_rows=16、macro_track_rows=9、trader_rows=22）。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")

signal modal_closed()

const TAB_PLAYER: int = 0
const TAB_CITIES: int = 1
const TAB_MACRO: int = 2

const SORT_CITY: String = "city"
const SORT_PROFIT: String = "profit"
const SORT_TREASURY: String = "treasury"
const SORT_KEYS: Array[String] = [SORT_CITY, SORT_PROFIT, SORT_TREASURY]

const TAB_LABELS: PackedStringArray = [
	"本號總帳與明細",
	"十六港公庫四帳",
	"天下商幫與排行",
]

const FRAME_MARGIN_PX: int = 36
const MONEY_DECIMALS: int = 1
const PCT_DECIMALS: int = 1
const YEAR_DECIMALS: int = 1
const BEAD_COUNT: int = 5
const BEAD_PX: int = 20
const PLAYER_ROW_H: float = 40.0
const PLAYER_ROW_SEP: float = 4.0
const PLAYER_SCROLL_MAX_H: float = 216.0
const MACRO_SCROLL_MAX_H: float = 640.0

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null
var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _main_tab_bar: UITabBar = null
var _sort_tab_bar: UITabBar = null

var _active_tab: int = TAB_PLAYER
var _city_sort_key: String = SORT_CITY
var _last_report_data: Dictionary = {}
var _rendered_counts: Dictionary = {
	"player_rows": 0,
	"city_rows": 0,
	"macro_track_rows": 0,
	"trader_rows": 0,
}

var _title_label: Label = null
var _date_label: Label = null
var _tab_buttons: Array = []

var _page_player: VBoxContainer = null
var _player_kpi_grid: GridContainer = null
var _player_rows_scroll: ScrollContainer = null
var _player_rows_box: VBoxContainer = null
var _player_total_box: VBoxContainer = null
var _pnl_mix_box: VBoxContainer = null
var _pnl_mix_note: Label = null
var _asset_mix_box: VBoxContainer = null
var _asset_foot_grid: GridContainer = null

var _page_cities: VBoxContainer = null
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

	_backdrop = ColorRect.new()
	_backdrop.name = "ModalBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.accounting_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "ModalFramePanel"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = fx
	_frame_panel.offset_top = fy
	_frame_panel.offset_right = fx + fw
	_frame_panel.offset_bottom = fy + fh
	_frame_panel.clip_contents = false
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_frame_panel.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	add_child(_frame_panel)

	var root_vbox := VBoxContainer.new()
	root_vbox.name = "AccountingRootVBox"
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(root_vbox)

	# 頂部烏木嵌銅標題木匾（零 QA 除錯紅線字樣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _themes, "帳房財務總冊", "嘉靖紀年", true, false)
	_plaque.close_requested.connect(close_modal)
	root_vbox.add_child(_plaque)
	_title_label = _plaque.get_title_label()
	_date_label = _plaque.get_subtitle_label()
	_themes.apply_numeric_font(_date_label)

	var close_btn: Button = _plaque.get_close_button()
	if close_btn != null:
		close_btn.name = "BtnCloseModal"
		close_btn.tooltip_text = "關閉（Esc）"

	var hdr_row: HBoxContainer = _plaque.get_header_row()
	var btn_refresh := Button.new()
	btn_refresh.name = "BtnRefreshModal"
	btn_refresh.text = "刷新帳冊"
	btn_refresh.custom_minimum_size = Vector2(104.0, 34.0)
	btn_refresh.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_refresh.tooltip_text = "重算本號與各港當日財務明細"
	btn_refresh.add_theme_font_size_override("font_size", 14)
	_themes.style_secondary_button(btn_refresh, [12, 5], "regular")
	UIMotion.attach_button_feedback(btn_refresh)
	btn_refresh.pressed.connect(refresh)
	hdr_row.add_child(btn_refresh)
	if close_btn != null:
		hdr_row.move_child(btn_refresh, close_btn.get_index())

	# 3 大分頁青銅凸牌／胡桃木凹槽
	_main_tab_bar = UITabBar.new()
	_main_tab_bar.name = "AccountingMainTabBar"
	var items: Array = []
	for i in range(TAB_LABELS.size()):
		items.append({"id": str(i), "label": TAB_LABELS[i]})
	_main_tab_bar.setup(_assets, _themes, items, TAB_PLAYER, false, 40)
	_main_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	root_vbox.add_child(_main_tab_bar)

	_tab_buttons = []
	var tbs: Array[Button] = _main_tab_bar.get_buttons()
	for i in range(tbs.size()):
		tbs[i].name = "BtnAccountingTab_%d" % i
		_tab_buttons.append(tbs[i])

	var div := UIInkDivider.new()
	div.setup(_assets, 8, 1)
	root_vbox.add_child(div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_child(body_stack)

	_build_page_player(body_stack)
	_build_page_cities(body_stack)
	_build_page_macro(body_stack)


func _make_section_title(parent: Node, txt: String) -> void:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_override("font", _themes.bold_font())
	l.add_theme_font_size_override("font_size", 15)
	l.add_theme_color_override("font_color", INK_DARK)
	parent.add_child(l)
	var d := UIInkDivider.new()
	d.setup(_assets, 8, 1)
	parent.add_child(d)


func _make_row_bg_style(kind: String) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if kind == "total":
		sb.bg_color = Color(0.612, 0.478, 0.267, 0.14)
		sb.border_color = Color(0.612, 0.478, 0.267, 0.72)
		sb.border_width_top = 1
		sb.border_width_bottom = 2
	elif kind == "header":
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = Color(0.431, 0.322, 0.161, 0.75)
		sb.border_width_bottom = 2
	elif kind == "alt":
		sb.bg_color = Color(0.45, 0.34, 0.20, 0.06)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.35)
		sb.border_width_bottom = 1
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.35)
		sb.border_width_bottom = 1
	sb.content_margin_left = 8.0
	sb.content_margin_right = 8.0
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	return sb


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func _sanitize_fleet_label(raw_lbl: String) -> String:
	if raw_lbl.begins_with("player_fleet_"):
		var suffix: String = raw_lbl.substr("player_fleet_".length())
		if suffix.is_valid_int():
			return "第 %d 船隊" % int(suffix)
		return "本號船隊"
	return raw_lbl


func _build_page_player(parent: Control) -> void:
	_page_player = VBoxContainer.new()
	_page_player.name = "PagePlayerLedger"
	_page_player.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_player.add_theme_constant_override("separation", 12)
	parent.add_child(_page_player)

	# 第一層：4 欄紋理 KPI 卡片
	_player_kpi_grid = GridContainer.new()
	_player_kpi_grid.columns = 4
	_player_kpi_grid.add_theme_constant_override("h_separation", 12)
	_player_kpi_grid.add_theme_constant_override("v_separation", 8)
	_page_player.add_child(_player_kpi_grid)

	# 第二層：本號分隊損益明細（朱絲宣紙內框）
	var ledger_card := UIPaperGridFrame.new()
	ledger_card.setup(_assets, _themes)
	ledger_card.name = "PlayerLedgerPaperGrid"
	ledger_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ledger_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	ledger_card.size_flags_stretch_ratio = 1.15
	_page_player.add_child(ledger_card)

	var lv: VBoxContainer = ledger_card.body_container()
	_make_section_title(lv, "本號分隊損益明細")

	_player_rows_scroll = ScrollContainer.new()
	_player_rows_scroll.name = "PlayerRowsScroll"
	_player_rows_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_player_rows_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_player_rows_scroll.custom_minimum_size = Vector2(0.0, 140.0)
	_player_rows_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lv.add_child(_player_rows_scroll)

	_player_rows_box = VBoxContainer.new()
	_player_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_player_rows_box.add_theme_constant_override("separation", int(PLAYER_ROW_SEP))
	_themes.wrap_scroll_content(_player_rows_scroll, _player_rows_box, 14)

	var l_flex := Control.new()
	l_flex.size_flags_vertical = Control.SIZE_EXPAND_FILL
	l_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lv.add_child(l_flex)

	_player_total_box = VBoxContainer.new()
	_player_total_box.add_theme_constant_override("separation", 2)
	lv.add_child(_player_total_box)

	# 第三層：收支結構比重 ＋ 資產結構與商號規模（雙朱絲框並排）
	var bot_split := HBoxContainer.new()
	bot_split.add_theme_constant_override("separation", 16)
	bot_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bot_split.size_flags_stretch_ratio = 0.85
	_page_player.add_child(bot_split)

	var pnl_card := UIPaperGridFrame.new()
	pnl_card.setup(_assets, _themes)
	pnl_card.name = "PnlMixPaperGrid"
	pnl_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pnl_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bot_split.add_child(pnl_card)
	var pv: VBoxContainer = pnl_card.body_container()
	_make_section_title(pv, "收支結構比重")
	_pnl_mix_box = VBoxContainer.new()
	_pnl_mix_box.add_theme_constant_override("separation", 10)
	pv.add_child(_pnl_mix_box)
	var pv_flex := Control.new()
	pv_flex.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pv_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pv.add_child(pv_flex)
	_pnl_mix_note = Label.new()
	_pnl_mix_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_pnl_mix_note.add_theme_font_size_override("font_size", 12)
	_pnl_mix_note.add_theme_color_override("font_color", INK_SUB)
	_themes.apply_numeric_font(_pnl_mix_note)
	pv.add_child(_pnl_mix_note)

	var asset_card := UIPaperGridFrame.new()
	asset_card.setup(_assets, _themes)
	asset_card.name = "AssetMixPaperGrid"
	asset_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	asset_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bot_split.add_child(asset_card)
	var av: VBoxContainer = asset_card.body_container()
	_make_section_title(av, "資產結構與商號規模")
	_asset_mix_box = VBoxContainer.new()
	_asset_mix_box.add_theme_constant_override("separation", 10)
	av.add_child(_asset_mix_box)
	var av_flex := Control.new()
	av_flex.size_flags_vertical = Control.SIZE_EXPAND_FILL
	av_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	av.add_child(av_flex)
	_asset_foot_grid = GridContainer.new()
	_asset_foot_grid.columns = 2
	_asset_foot_grid.add_theme_constant_override("h_separation", 10)
	av.add_child(_asset_foot_grid)


func _build_page_cities(parent: Control) -> void:
	_page_cities = VBoxContainer.new()
	_page_cities.name = "PageCitiesAudit"
	_page_cities.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_cities.add_theme_constant_override("separation", 10)
	parent.add_child(_page_cities)

	var sort_bar := HBoxContainer.new()
	sort_bar.add_theme_constant_override("separation", 12)
	_page_cities.add_child(sort_bar)

	var sort_lbl := Label.new()
	sort_lbl.text = "排序方式"
	sort_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sort_lbl.add_theme_font_override("font", _themes.bold_font())
	sort_lbl.add_theme_font_size_override("font_size", 14)
	sort_lbl.add_theme_color_override("font_color", INK_DARK)
	sort_bar.add_child(sort_lbl)

	_sort_tab_bar = UITabBar.new()
	_sort_tab_bar.name = "CitySortTabBar"
	_sort_tab_bar.custom_minimum_size = Vector2(360.0, 36.0)
	_sort_tab_bar.setup(_assets, _themes, [
		{"id": SORT_CITY, "label": "依港序"},
		{"id": SORT_PROFIT, "label": "依城主純利"},
		{"id": SORT_TREASURY, "label": "依公庫公帑"},
	], 0, true, 36)
	_sort_tab_bar.tab_changed.connect(func(_idx: int, tid: String) -> void: set_city_sort(tid))
	sort_bar.add_child(_sort_tab_bar)

	var note_lbl := Label.new()
	note_lbl.text = "含城主工坊實業、住宅收租雙分部與市政公庫地租及貿易稅"
	note_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	note_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	note_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	note_lbl.add_theme_font_size_override("font_size", 13)
	note_lbl.add_theme_color_override("font_color", INK_SUB)
	sort_bar.add_child(note_lbl)

	var c_card := UIPaperGridFrame.new()
	c_card.setup(_assets, _themes)
	c_card.name = "CitiesPaperGrid"
	c_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_cities.add_child(c_card)

	var cv: VBoxContainer = c_card.body_container()
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	cv.add_child(scroll)

	_cities_rows_box = VBoxContainer.new()
	_cities_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cities_rows_box.add_theme_constant_override("separation", 2)
	_themes.wrap_scroll_content(scroll, _cities_rows_box, 14)


func _build_page_macro(parent: Control) -> void:
	_page_macro = VBoxContainer.new()
	_page_macro.name = "PageMacroBenchmarks"
	_page_macro.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_macro.add_theme_constant_override("separation", 10)
	parent.add_child(_page_macro)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_page_macro.add_child(scroll)

	var wrap := VBoxContainer.new()
	wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_theme_constant_override("separation", 12)
	_themes.wrap_scroll_content(scroll, wrap, 14)

	var tracks_card := UIPaperGridFrame.new()
	tracks_card.setup(_assets, _themes)
	tracks_card.name = "TracksPaperGrid"
	tracks_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_child(tracks_card)
	var tv: VBoxContainer = tracks_card.body_container()
	_make_section_title(tv, "三大賽道報酬率橫向對標")
	_macro_tracks_box = VBoxContainer.new()
	_macro_tracks_box.add_theme_constant_override("separation", 2)
	tv.add_child(_macro_tracks_box)

	var rank_banner_card := PanelContainer.new()
	rank_banner_card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(14, 10))
	wrap.add_child(rank_banner_card)
	_player_rank_banner = Label.new()
	_themes.apply_bold_numeric_font(_player_rank_banner)
	_player_rank_banner.add_theme_font_size_override("font_size", 15)
	_player_rank_banner.add_theme_color_override("font_color", INK_DARK)
	rank_banner_card.add_child(_player_rank_banner)

	var guild_card := UIPaperGridFrame.new()
	guild_card.setup(_assets, _themes)
	guild_card.name = "GuildsPaperGrid"
	guild_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_child(guild_card)
	var gv: VBoxContainer = guild_card.body_container()
	_make_section_title(gv, "三大商幫流派彙總（二十二商）")
	_archetype_rows_box = VBoxContainer.new()
	_archetype_rows_box.add_theme_constant_override("separation", 2)
	gv.add_child(_archetype_rows_box)

	var traders_card := UIPaperGridFrame.new()
	traders_card.setup(_assets, _themes)
	traders_card.name = "TradersPaperGrid"
	traders_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_child(traders_card)
	var trv: VBoxContainer = traders_card.body_container()
	_make_section_title(trv, "天下二十二商號排行")
	_trader_rank_rows_box = VBoxContainer.new()
	_trader_rank_rows_box.add_theme_constant_override("separation", 2)
	trv.add_child(_trader_rank_rows_box)


func open_modal(initial_tab: int = -1) -> void:
	if initial_tab >= TAB_PLAYER and initial_tab <= TAB_MACRO:
		_active_tab = initial_tab
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	refresh()


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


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
	_plaque.set_title(
		"%s · 帳房財務總冊" % _session.player_display_name(),
		_session.format_jiajing_datetime()
	)
	_last_report_data = _session.build_accounting_report_data()
	_sync_tab_visibility()
	_render_active_page()


func _sync_tab_visibility() -> void:
	_main_tab_bar.set_active_index(_active_tab, false)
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
	lbl.custom_minimum_size = Vector2(float(width_px), 24.0)
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.size_flags_stretch_ratio = float(width_px)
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
	else:
		lbl.add_theme_color_override("font_color", INK_DARK)
	return lbl


func _add_table_row(container: Node, cells: Array, row_kind: String, min_h: float = 0.0) -> PanelContainer:
	var panel := PanelContainer.new()
	if min_h > 0.0:
		panel.custom_minimum_size = Vector2(0.0, min_h)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override("panel", _make_row_bg_style(row_kind))
	container.add_child(panel)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	panel.add_child(hb)
	for c in cells:
		hb.add_child(c as Control)
	return panel


func _profit_color(raw_val: int) -> Color:
	if raw_val > 0:
		return INK_PROFIT
	if raw_val < 0:
		return INK_LOSS
	return INK_DARK


func _add_kpi_card(title_txt: String, val_txt: String, sub_txt: String, val_color: Color) -> void:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(14, 10))
	_player_kpi_grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 3)
	card.add_child(vb)

	var t_lbl := Label.new()
	t_lbl.text = title_txt
	t_lbl.add_theme_font_size_override("font_size", 12)
	t_lbl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(t_lbl)

	var v_lbl := Label.new()
	v_lbl.text = val_txt
	_themes.apply_bold_numeric_font(v_lbl)
	v_lbl.add_theme_font_size_override("font_size", 19)
	v_lbl.add_theme_color_override("font_color", val_color)
	vb.add_child(v_lbl)

	if not sub_txt.is_empty():
		var s_lbl := Label.new()
		s_lbl.text = sub_txt
		s_lbl.add_theme_font_size_override("font_size", 12)
		s_lbl.add_theme_color_override("font_color", INK_SUB)
		_themes.apply_numeric_font(s_lbl)
		vb.add_child(s_lbl)


func _add_mix_row(box: VBoxContainer, label_txt: String, pct_int: int, amt_txt: String, state_idx: int) -> void:
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	box.add_child(hb)

	var tl := Label.new()
	tl.text = label_txt
	tl.custom_minimum_size = Vector2(118.0, 0.0)
	tl.add_theme_font_size_override("font_size", 13)
	tl.add_theme_color_override("font_color", INK_DARK)
	hb.add_child(tl)

	var gauge := UIBeadGauge.new()
	gauge.setup(_assets, _themes, pct_int, BEAD_COUNT, BEAD_PX, "%d%%" % pct_int, state_idx)
	gauge.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(gauge)

	var al := Label.new()
	al.text = amt_txt
	al.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	al.add_theme_font_size_override("font_size", 13)
	al.add_theme_color_override("font_color", INK_DARK)
	_themes.apply_bold_numeric_font(al)
	hb.add_child(al)


func _add_stat_foot_card(grid: GridContainer, title_txt: String, val_txt: String) -> void:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(12, 8))
	grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)
	var tl := Label.new()
	tl.text = title_txt
	tl.add_theme_font_size_override("font_size", 12)
	tl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(tl)
	var vl := Label.new()
	vl.text = val_txt
	vl.add_theme_font_size_override("font_size", 15)
	vl.add_theme_color_override("font_color", INK_DARK)
	_themes.apply_bold_numeric_font(vl)
	vb.add_child(vl)


func _pct_of(part_raw: int, total_raw: int) -> int:
	if total_raw <= 0 or part_raw <= 0:
		return 0
	return clampi(int((part_raw * 100) / total_raw), 0, 100)


func _render_player_page() -> void:
	_clear_children(_player_kpi_grid)
	_clear_children(_player_rows_box)
	_clear_children(_player_total_box)
	_clear_children(_pnl_mix_box)
	_clear_children(_asset_mix_box)
	_clear_children(_asset_foot_grid)

	var pl: Dictionary = _last_report_data.get("player_ledger", {})
	var owner_b: Dictionary = pl.get("owner_bucket", {})
	var open_raw: int = int(pl.get("opening_cash_raw", 0))
	var end_raw: int = int(pl.get("ending_cash_raw", 0))
	var inv_tot_raw: int = int(pl.get("total_inventory_raw", 0))
	var cargo_inv_raw: int = int(pl.get("cargo_inventory_raw", 0))
	var wh_inv_raw: int = int(pl.get("warehouse_inventory_raw", 0))
	var rev_raw: int = int(owner_b.get("total_revenue_raw", 0))
	var gp_raw: int = int(owner_b.get("gross_profit_raw", 0))
	var opex_raw: int = int(owner_b.get("total_opex_raw", 0))
	var capex_raw: int = int(owner_b.get("total_capex_raw", 0))
	var op_net_raw: int = int(owner_b.get("operating_net_profit_raw", 0))
	var non_op_raw: int = int(owner_b.get("non_operating_net_raw", 0)) - int(owner_b.get("non_operating_expense_raw", 0))
	var net_worth_raw: int = end_raw + inv_tot_raw

	_add_kpi_card(
		"實有庫銀",
		"%s 兩" % _session.format_money_raw(end_raw, 1),
		"期初 %s · 增減 %s" % [_session.format_money_raw(open_raw, 0), _session.format_signed_money_raw(end_raw - open_raw, 1)],
		INK_DARK
	)
	_add_kpi_card(
		"總資產淨值",
		"%s 兩" % _session.format_money_raw(net_worth_raw, 1),
		"船貨 %s · 商棧 %s" % [_session.format_money_raw(cargo_inv_raw, 0), _session.format_money_raw(wh_inv_raw, 0)],
		INK_DARK
	)
	_add_kpi_card(
		"累計營業淨利",
		"%s 兩" % _session.format_signed_money_raw(op_net_raw, 1),
		"總營收 %s 兩" % _session.format_money_raw(rev_raw, 1),
		_profit_color(op_net_raw)
	)
	_add_kpi_card(
		"累計毛利與支出",
		"%s 兩" % _session.format_signed_money_raw(gp_raw, 1),
		"費用 %s · 建設 %s" % [_session.format_money_raw(opex_raw, 0), _session.format_money_raw(capex_raw, 0)],
		_profit_color(gp_raw)
	)

	var col_w: Array[int] = [148, 250, 108, 108, 104, 78, 92, 114, 108]
	_add_table_row(_player_rows_box, [
		_make_cell("核算項目", col_w[0], false, null, true, true),
		_make_cell("編組與狀態", col_w[1], false, null, true, true),
		_make_cell("銷貨營收", col_w[2], true, null, true, true),
		_make_cell("銷貨成本", col_w[3], true, null, true, true),
		_make_cell("貨貿毛利", col_w[4], true, null, true, true),
		_make_cell("毛利率", col_w[5], true, null, true, true),
		_make_cell("稅費薪修", col_w[6], true, null, true, true),
		_make_cell("營業淨利", col_w[7], true, null, true, true),
		_make_cell("資本支出", col_w[8], true, null, true, true),
	], "header", 30.0)

	var rows: Array = pl.get("rows", [])
	var fleet_active_cnt: int = 0
	for r_idx in range(rows.size()):
		var r: Dictionary = rows[r_idx]
		if String(r.get("row_kind", "")) == "active_fleet":
			fleet_active_cnt += 1
		var b: Dictionary = r.get("bucket", {})
		var gp: int = int(b.get("gross_profit_raw", 0))
		var np: int = int(b.get("operating_net_profit_raw", 0))
		var fees_raw: int = int(b.get("trade_tax_raw", 0)) + int(b.get("crew_wages_raw", 0)) + int(b.get("ship_repair_raw", 0)) + int(b.get("lighterage_fee_raw", 0))
		var kind_s: String = "alt" if (r_idx % 2 == 1) else "normal"
		_add_table_row(_player_rows_box, [
			_make_cell(_sanitize_fleet_label(String(r.get("label", ""))), col_w[0], false, INK_DARK, true),
			_make_cell(String(r.get("sublabel", "")), col_w[1], false, INK_SUB),
			_make_cell(_session.format_money_raw(int(b.get("total_revenue_raw", 0)), 1), col_w[2], true),
			_make_cell(_session.format_money_raw(int(b.get("cogs_raw", 0)), 1), col_w[3], true),
			_make_cell(_session.format_signed_money_raw(gp, 1), col_w[4], true, _profit_color(gp)),
			_make_cell(_session.format_pair_value(b.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), col_w[5], true),
			_make_cell(_session.format_money_raw(fees_raw, 1), col_w[6], true),
			_make_cell(_session.format_signed_money_raw(np, 1), col_w[7], true, _profit_color(np), true),
			_make_cell(_session.format_money_raw(int(b.get("total_capex_raw", 0)), 1), col_w[8], true),
		], kind_s, PLAYER_ROW_H)

	var tb: Dictionary = pl.get("total_row_bucket", {})
	var t_gp: int = int(tb.get("gross_profit_raw", 0))
	var t_np: int = int(tb.get("operating_net_profit_raw", 0))
	var t_fees: int = int(tb.get("trade_tax_raw", 0)) + int(tb.get("crew_wages_raw", 0)) + int(tb.get("ship_repair_raw", 0)) + int(tb.get("lighterage_fee_raw", 0))
	_add_table_row(_player_total_box, [
		_make_cell("本號累計合計", col_w[0], false, INK_DARK, true),
		_make_cell("含現役、歸檔與非船隊帳", col_w[1], false, INK_SUB),
		_make_cell(_session.format_money_raw(int(tb.get("total_revenue_raw", 0)), 1), col_w[2], true, INK_DARK, true),
		_make_cell(_session.format_money_raw(int(tb.get("cogs_raw", 0)), 1), col_w[3], true, INK_DARK, true),
		_make_cell(_session.format_signed_money_raw(t_gp, 1), col_w[4], true, _profit_color(t_gp), true),
		_make_cell(_session.format_pair_value(tb.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), col_w[5], true, INK_DARK, true),
		_make_cell(_session.format_money_raw(t_fees, 1), col_w[6], true, INK_DARK, true),
		_make_cell(_session.format_signed_money_raw(t_np, 1), col_w[7], true, _profit_color(t_np), true),
		_make_cell(_session.format_money_raw(int(tb.get("total_capex_raw", 0)), 1), col_w[8], true, INK_DARK, true),
	], "total", PLAYER_ROW_H)

	# 收支結構比重
	var scale_denom: int = maxi(1, maxi(rev_raw, opex_raw + capex_raw))
	_add_mix_row(_pnl_mix_box, "貨貿毛利佔比", _pct_of(maxi(0, gp_raw), scale_denom), "%s 兩" % _session.format_signed_money_raw(gp_raw, 1), 3)
	_add_mix_row(_pnl_mix_box, "營運費用佔比", _pct_of(opex_raw, scale_denom), "%s 兩" % _session.format_money_raw(opex_raw, 1), 2)
	_add_mix_row(_pnl_mix_box, "資本支出佔比", _pct_of(capex_raw, scale_denom), "%s 兩" % _session.format_money_raw(capex_raw, 1), 1)
	_pnl_mix_note.text = "業外淨收支 %s 兩 · 帳目按實收實付口徑計算" % _session.format_signed_money_raw(non_op_raw, 1)

	# 資產結構比重
	_add_mix_row(_asset_mix_box, "現銀比重", _pct_of(end_raw, net_worth_raw), "%s 兩" % _session.format_money_raw(end_raw, 1), 4)
	_add_mix_row(_asset_mix_box, "在途船貨比重", _pct_of(cargo_inv_raw, net_worth_raw), "%s 兩" % _session.format_money_raw(cargo_inv_raw, 1), 3)
	_add_mix_row(_asset_mix_box, "各港商棧比重", _pct_of(wh_inv_raw, net_worth_raw), "%s 兩" % _session.format_money_raw(wh_inv_raw, 1), 2)
	_add_stat_foot_card(_asset_foot_grid, "現役船隊數", "%d 隊" % fleet_active_cnt)
	_add_stat_foot_card(_asset_foot_grid, "帳面存貨估值", "%s 兩" % _session.format_money_raw(inv_tot_raw, 1))

	_rendered_counts["player_rows"] = rows.size()
	call_deferred("_snap_player_scroll")


func _snap_player_scroll() -> void:
	if _player_rows_scroll == null or _player_rows_box == null:
		return
	var sep: float = PLAYER_ROW_SEP
	var used: float = 0.0
	var cnt: int = 0
	for ch in _player_rows_box.get_children():
		if ch is Control and (ch as Control).visible:
			var h: float = maxf((ch as Control).size.y, (ch as Control).get_combined_minimum_size().y)
			var nxt: float = h if cnt == 0 else (used + sep + h)
			if cnt > 0 and nxt > PLAYER_SCROLL_MAX_H:
				break
			used = nxt
			cnt += 1
	_player_rows_scroll.custom_minimum_size.y = floorf(maxf(PLAYER_ROW_H + 34.0, used))


func _render_cities_page() -> void:
	var s_idx: int = SORT_KEYS.find(_city_sort_key)
	_sort_tab_bar.set_active_index(maxi(0, s_idx), false)
	_clear_children(_cities_rows_box)

	var col_w: Array[int] = [128, 86, 86, 80, 78, 78, 82, 82, 76, 82, 88, 78, 84, 88]
	_add_table_row(_cities_rows_box, [
		_make_cell("港口 (級/棟)", col_w[0], false, null, true, true),
		_make_cell("城主現銀", col_w[1], true, null, true, true),
		_make_cell("現金低谷", col_w[2], true, null, true, true),
		_make_cell("工坊營收", col_w[3], true, null, true, true),
		_make_cell("工坊成本", col_w[4], true, null, true, true),
		_make_cell("工坊地租", col_w[5], true, null, true, true),
		_make_cell("工坊純利", col_w[6], true, null, true, true),
		_make_cell("住宅房租", col_w[7], true, null, true, true),
		_make_cell("住宅地租", col_w[8], true, null, true, true),
		_make_cell("住宅淨利", col_w[9], true, null, true, true),
		_make_cell("城主純利", col_w[10], true, null, true, true),
		_make_cell("公庫地租", col_w[11], true, null, true, true),
		_make_cell("公庫稅收", col_w[12], true, null, true, true),
		_make_cell("公庫公帑", col_w[13], true, null, true, true),
	], "header", 28.0)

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
		var ws_cost: int = int(c["ws_cogs_raw"]) + int(c["ws_wages_raw"])
		var kind_s: String = "alt" if (idx % 2 == 1) else "normal"
		var port_txt: String = "%s Lv%d (%d)" % [String(c["name_zh"]), int(c["tier"]), int(c["total_buildings"])]
		_add_table_row(_cities_rows_box, [
			_make_cell(port_txt, col_w[0], false),
			_make_cell(_session.format_money_raw(int(c["cl_cash_end_raw"]), 0), col_w[1], true),
			_make_cell(_session.format_money_raw(int(c["cl_min_cash_raw"]), 0), col_w[2], true),
			_make_cell(_session.format_money_raw(int(c["ws_rev_raw"]), 0), col_w[3], true),
			_make_cell(_session.format_money_raw(ws_cost, 0), col_w[4], true),
			_make_cell(_session.format_money_raw(int(c["ws_lr_raw"]), 0), col_w[5], true),
			_make_cell(_session.format_signed_money_raw(ws_net, 0), col_w[6], true, _profit_color(ws_net)),
			_make_cell(_session.format_money_raw(int(c["h_rent_raw"]), 0), col_w[7], true),
			_make_cell(_session.format_money_raw(int(c["h_lr_raw"]), 0), col_w[8], true),
			_make_cell(_session.format_signed_money_raw(h_net, 0), col_w[9], true, _profit_color(h_net)),
			_make_cell(_session.format_signed_money_raw(cl_net, 0), col_w[10], true, _profit_color(cl_net), true),
			_make_cell(_session.format_money_raw(int(c["ct_land_rent_raw"]), 0), col_w[11], true),
			_make_cell(_session.format_money_raw(int(c["ct_trade_tax_raw"]), 0), col_w[12], true),
			_make_cell(_session.format_money_raw(int(c["ct_cash_end_raw"]), 0), col_w[13], true, null, true),
		], kind_s, 30.0)

	var ct: Dictionary = _last_report_data.get("cities_totals", {})
	var tws_net: int = int(ct.get("ws_net_raw", 0))
	var th_net: int = int(ct.get("h_net_raw", 0))
	var tcl_net: int = int(ct.get("cl_combined_net_raw", 0))
	var tws_cost: int = int(ct.get("ws_cogs_raw", 0)) + int(ct.get("ws_wages_raw", 0))
	_add_table_row(_cities_rows_box, [
		_make_cell("%d 城合計" % int(ct.get("city_count", 16)), col_w[0], false, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("cl_cash_end_raw", 0)), 0), col_w[1], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("cl_min_cash_raw", 0)), 0), col_w[2], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ws_rev_raw", 0)), 0), col_w[3], true, null, true),
		_make_cell(_session.format_money_raw(tws_cost, 0), col_w[4], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ws_lr_raw", 0)), 0), col_w[5], true, null, true),
		_make_cell(_session.format_signed_money_raw(tws_net, 0), col_w[6], true, _profit_color(tws_net), true),
		_make_cell(_session.format_money_raw(int(ct.get("h_rent_raw", 0)), 0), col_w[7], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("h_lr_raw", 0)), 0), col_w[8], true, null, true),
		_make_cell(_session.format_signed_money_raw(th_net, 0), col_w[9], true, _profit_color(th_net), true),
		_make_cell(_session.format_signed_money_raw(tcl_net, 0), col_w[10], true, _profit_color(tcl_net), true),
		_make_cell(_session.format_money_raw(int(ct.get("ct_land_rent_raw", 0)), 0), col_w[11], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ct_trade_tax_raw", 0)), 0), col_w[12], true, null, true),
		_make_cell(_session.format_money_raw(int(ct.get("ct_cash_end_raw", 0)), 0), col_w[13], true, null, true),
	], "total", 32.0)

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

	var t_cols: Array[int] = [230, 148, 148, 114, 114, 126, 136]
	_add_table_row(_macro_tracks_box, [
		_make_cell("經營賽道", t_cols[0], false, null, true, true),
		_make_cell("總營收", t_cols[1], true, null, true, true),
		_make_cell("營業純利", t_cols[2], true, null, true, true),
		_make_cell("毛利率", t_cols[3], true, null, true, true),
		_make_cell("純利率", t_cols[4], true, null, true, true),
		_make_cell("年化回報", t_cols[5], true, null, true, true),
		_make_cell("回本年數", t_cols[6], true, null, true, true),
	], "header", 28.0)

	var track_rows: Array = []
	var ship_np: int = int(tb_ship.get("operating_net_profit_raw", 0))
	track_rows.append([
		"開船貿易（二十二商）",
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
		["T1", "工坊基礎物資（一階）", false],
		["T2", "工坊中階加工（二階）", false],
		["T3", "工坊高階精品（三階）", false],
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
			"—",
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
		], kind_s, 30.0)
	_rendered_counts["macro_track_rows"] = track_rows.size()

	var p_info: Dictionary = macro.get("player_rank_info", {})
	var p_net: int = int(p_info.get("operating_net_profit_raw", 0))
	_player_rank_banner.text = "本號【%s】營業純利排行：第 %d / %d 名 · 累計營業純利 %s 兩 · 期末庫銀 %s 兩" % [
		_session.player_display_name(),
		int(p_info.get("rank", 1)),
		int(p_info.get("out_of", 23)),
		_session.format_signed_money_raw(p_net, MONEY_DECIMALS),
		_session.format_money_raw(int(p_info.get("ending_cash_raw", 0)), MONEY_DECIMALS),
	]

	var a_cols: Array[int] = [176, 126, 128, 128, 128, 96, 134, 126]
	_add_table_row(_archetype_rows_box, [
		_make_cell("商幫流派", a_cols[0], false, null, true, true),
		_make_cell("商號/隊/船", a_cols[1], true, null, true, true),
		_make_cell("銷貨營收", a_cols[2], true, null, true, true),
		_make_cell("銷貨成本", a_cols[3], true, null, true, true),
		_make_cell("貨貿毛利", a_cols[4], true, null, true, true),
		_make_cell("毛利率", a_cols[5], true, null, true, true),
		_make_cell("營業純利", a_cols[6], true, null, true, true),
		_make_cell("購船支出", a_cols[7], true, null, true, true),
	], "header", 28.0)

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
		], kind_s, 30.0)

	var ttot: Dictionary = macro.get("traders_total", {})
	var tot_gp: int = int(ttot.get("gross_profit_raw", 0))
	var tot_np: int = int(ttot.get("operating_net_profit_raw", 0))
	_add_table_row(_archetype_rows_box, [
		_make_cell("二十二商合計", a_cols[0], false, null, true),
		_make_cell("%d / %d / %d" % [int(macro.get("total_traders", 0)), int(macro.get("total_trader_fleets", 0)), int(macro.get("total_trader_ships", 0))], a_cols[1], true, null, true),
		_make_cell(_session.format_money_raw(int(ttot.get("total_revenue_raw", 0)), MONEY_DECIMALS), a_cols[2], true, null, true),
		_make_cell(_session.format_money_raw(int(ttot.get("cogs_raw", 0)), MONEY_DECIMALS), a_cols[3], true, null, true),
		_make_cell(_session.format_signed_money_raw(tot_gp, MONEY_DECIMALS), a_cols[4], true, _profit_color(tot_gp), true),
		_make_cell(_session.format_pair_value(ttot.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), a_cols[5], true, null, true),
		_make_cell(_session.format_signed_money_raw(tot_np, MONEY_DECIMALS), a_cols[6], true, _profit_color(tot_np), true),
		_make_cell(_session.format_money_raw(int(ttot.get("capex_ship_purchase_raw", 0)), MONEY_DECIMALS), a_cols[7], true, null, true),
	], "total", 32.0)

	var r_cols: Array[int] = [62, 168, 130, 108, 146, 146, 146, 136]
	_add_table_row(_trader_rank_rows_box, [
		_make_cell("名次", r_cols[0], true, null, true, true),
		_make_cell("商號名稱", r_cols[1], false, null, true, true),
		_make_cell("流派", r_cols[2], false, null, true, true),
		_make_cell("隊 / 船", r_cols[3], true, null, true, true),
		_make_cell("期末庫銀", r_cols[4], true, null, true, true),
		_make_cell("銷貨營收", r_cols[5], true, null, true, true),
		_make_cell("營業純利", r_cols[6], true, null, true, true),
		_make_cell("購船支出", r_cols[7], true, null, true, true),
	], "header", 28.0)

	var ranks: Array = macro.get("trader_rankings", [])
	for r_i in range(ranks.size()):
		var tr_d: Dictionary = ranks[r_i]
		var tb_d: Dictionary = tr_d.get("bucket", {})
		var tr_np: int = int(tb_d.get("operating_net_profit_raw", 0))
		var raw_tid: String = String(tr_d.get("trader_id", ""))
		var disp_tid: String = _session.player_display_name() if raw_tid == _session.player_id() else String(tr_d.get("display_name", _session.trader_short_name(raw_tid)))
		var kind_s: String = "alt" if (r_i % 2 == 1) else "normal"
		_add_table_row(_trader_rank_rows_box, [
			_make_cell("#%d" % (r_i + 1), r_cols[0], true),
			_make_cell(disp_tid, r_cols[1], false),
			_make_cell(String(tr_d.get("archetype_label", "")), r_cols[2], false, INK_SUB),
			_make_cell("%d / %d" % [int(tr_d.get("fleet_count", 0)), int(tr_d.get("ship_count", 0))], r_cols[3], true),
			_make_cell(_session.format_money_raw(int(tr_d.get("cash_end_raw", 0)), MONEY_DECIMALS), r_cols[4], true),
			_make_cell(_session.format_money_raw(int(tb_d.get("total_revenue_raw", 0)), MONEY_DECIMALS), r_cols[5], true),
			_make_cell(_session.format_signed_money_raw(tr_np, MONEY_DECIMALS), r_cols[6], true, _profit_color(tr_np), true),
			_make_cell(_session.format_money_raw(int(tb_d.get("capex_ship_purchase_raw", 0)), MONEY_DECIMALS), r_cols[7], true),
		], kind_s, 30.0)
	_rendered_counts["trader_rows"] = ranks.size()


func get_frame_panel() -> PanelContainer:
	return _frame_panel
