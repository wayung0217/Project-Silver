extends Control
## G8D 批次二「本號大帳房財務總冊」（x=40, y=80, w=1480, h=960）：
## 1. 遵循「非全知」原則，正式玩家帳房僅呈現本號自身雙分頁：
##    - 分頁 0【本號損益與資產】：正規縱向會計損益表（含 6 項營業費用細目）＋ 2×3 資產物業微卡；
##    - 分頁 1【船隊與分棧明細】：各現役／歸檔船隊及非船隊損益明細表（全數兩位小數）。
## 2. 原十六港四帳與天下二十二商遙測總表已遷回 DevConsolePanel（反引號開發者面板）。
## 3. 全程零 UIBeadGauge、素雅無格宣紙底框、14px 捲軸軌道、零 QA 除錯廢字。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIIncomeStatement = preload("res://ui/components/ui_income_statement.gd")
const MacroStatsTableView = preload("res://ui/world_map/macro_stats_table_view.gd")

signal modal_closed()
signal port_focus_requested(city_id: String)

const TAB_OVERVIEW: int = 0
const TAB_PLAYER: int = TAB_OVERVIEW
const TAB_DETAILS: int = 1
const TAB_PRIVATE_INTEL: int = 2
const TAB_MERCHANTS: int = 3
const TAB_GAZETTE: int = 4

const TAB_LABELS: PackedStringArray = [
	"本號損益與資產",
	"船隊與分棧明細",
	"商情私簿",
	"天下商號榜",
	"海疆港誌",
]

const FRAME_MARGIN_PX: int = 36
const MONEY_DECIMALS: int = 2
const PCT_DECIMALS: int = 1
const PLAYER_ROW_H: float = 42.0
const PLAYER_ROW_SEP: float = 4.0
const PLAYER_SCROLL_MAX_H: float = 408.0

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")
const CARD_BAMBOO_TINT := Color(0.95, 0.93, 0.89, 1.0)

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null
var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _main_tab_bar: UITabBar = null

var _active_tab: int = TAB_OVERVIEW
var _last_report_data: Dictionary = {}
var _rendered_counts: Dictionary = {
	"player_rows": 0,
	"tab_count": 5,
}

var _title_label: Label = null
var _date_label: Label = null
var _tab_buttons: Array = []

var _page_overview: VBoxContainer = null
var _overview_kpi_grid: GridContainer = null
var _income_stmt: UIIncomeStatement = null
var _non_op_note_lbl: Label = null
var _asset_cards_grid: GridContainer = null
var _prestige_note_lbl: Label = null
var _dept_rows_box: GridContainer = null
var _branch_rows_box: GridContainer = null

var _page_details: VBoxContainer = null
var _details_kpi_grid: GridContainer = null
var _player_rows_scroll: ScrollContainer = null
var _player_rows_box: VBoxContainer = null
var _player_total_box: VBoxContainer = null

var _page_private_intel: VBoxContainer = null
var _page_merchants: VBoxContainer = null
var _page_gazette: VBoxContainer = null
var _merchant_rank_lbl: Label = null
var _merchant_note_lbl: Label = null
var _merchant_period_bar: UITabBar = null
var _merchant_sort_bar: UITabBar = null
var _merchant_period_id: String = GameSession.MERCHANT_PERIOD_YEAR
var _merchant_sort_key: String = GameSession.MERCHANT_SORT_WEALTH
var _merchant_rows: Array = []
var _merchant_kpi_cards: Array = []
var _gazette_sort_bar: UITabBar = null
var _gazette_sort_key: String = GameSession.GAZETTE_SORT_POP
var _gazette_rows: Array = []
var _gazette_note_lbl: Label = null
var _private_intel_table: MacroStatsTableView = null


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

	# 本號雙分頁青銅凸牌／胡桃木凹槽
	_main_tab_bar = UITabBar.new()
	_main_tab_bar.name = "AccountingMainTabBar"
	var items: Array = []
	for i in range(TAB_LABELS.size()):
		items.append({"id": str(i), "label": TAB_LABELS[i]})
	_main_tab_bar.setup(_assets, _themes, items, TAB_OVERVIEW, false, 40)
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

	_build_page_overview(body_stack)
	_build_page_details(body_stack)
	_build_page_private_intel(body_stack)
	_build_page_merchants(body_stack)
	_build_page_gazette(body_stack)


func _build_page_private_intel(parent: Control) -> void:
	_page_private_intel = VBoxContainer.new()
	_page_private_intel.name = "PagePrivateIntel"
	_page_private_intel.visible = false
	_page_private_intel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_private_intel.add_theme_constant_override("separation", 8)
	parent.add_child(_page_private_intel)

	_private_intel_table = MacroStatsTableView.new()
	_private_intel_table.name = "AccountingPrivateIntelTable"
	_private_intel_table.setup(_assets, _themes, false, MacroStatsTableView.SCOPE_PLAYER)
	_private_intel_table.state_changed.connect(func(_sc: String, _pr: String, _st: String) -> void:
		_render_private_intel_page()
	)
	_page_private_intel.add_child(_private_intel_table)


func _render_private_intel_page() -> void:
	if _session == null or _private_intel_table == null:
		return
	var data: Dictionary = _session.build_macro_stats_ui_data(
		MacroStatsTableView.SCOPE_PLAYER,
		_session.player_home_port_id(),
		_private_intel_table.period_id(),
		_private_intel_table.selected_good_id()
	)
	_private_intel_table.update_data(data)


func get_private_intel_table() -> MacroStatsTableView:
	return _private_intel_table


func _make_section_title(parent: Node, txt: String) -> void:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_override("font", _themes.bold_font())
	l.add_theme_font_size_override("font_size", 16)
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
	elif kind == "player":
		sb.bg_color = Color(0.557, 0.149, 0.118, 0.16)
		sb.border_color = Color(0.557, 0.149, 0.118, 0.72)
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif kind == "header":
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = Color(0.431, 0.322, 0.161, 0.75)
		sb.border_width_bottom = 2
	elif kind == "alt":
		sb.bg_color = Color(0.55, 0.42, 0.24, 0.12)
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
		ch.queue_free()


func _sanitize_fleet_label(raw_lbl: String) -> String:
	if raw_lbl.begins_with("player_fleet_"):
		var suffix: String = raw_lbl.substr("player_fleet_".length())
		if suffix.is_valid_int():
			return "第 %d 船隊" % int(suffix)
		return "本號船隊"
	return raw_lbl


func _build_page_overview(parent: Control) -> void:
	_page_overview = VBoxContainer.new()
	_page_overview.name = "PagePlayerOverview"
	_page_overview.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_overview.add_theme_constant_override("separation", 16)
	parent.add_child(_page_overview)

	# 頂部 4 張垂直 KPI 微卡
	_overview_kpi_grid = GridContainer.new()
	_overview_kpi_grid.columns = 4
	_overview_kpi_grid.add_theme_constant_override("h_separation", 14)
	_overview_kpi_grid.add_theme_constant_override("v_separation", 8)
	_page_overview.add_child(_overview_kpi_grid)

	# 下層雙欄：左＝正規縱向會計損益表（含 6 項費用細目），右＝本號資產與物業配置 2×3 微卡
	var split := HBoxContainer.new()
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 16)
	_page_overview.add_child(split)

	var stmt_card := UIPaperGridFrame.new()
	stmt_card.setup(_assets, _themes)
	stmt_card.name = "IncomeStatementPaperGrid"
	stmt_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stmt_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stmt_card.size_flags_stretch_ratio = 1.15
	split.add_child(stmt_card)

	var sv: VBoxContainer = stmt_card.body_container()
	sv.add_theme_constant_override("separation", 8)
	_make_section_title(sv, "本號累計會計損益表")

	var stmt_inner := PanelContainer.new()
	stmt_inner.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
	sv.add_child(stmt_inner)
	_income_stmt = UIIncomeStatement.new()
	_income_stmt.setup(
		_assets,
		_themes,
		false,
		"營業收入（銷貨與租工）",
		"減：貨物成本（COGS）",
		"＝ 營業毛利",
		"減：營業費用合計",
		"＝ 營業淨利",
		"",
		true
	)
	stmt_inner.add_child(_income_stmt)

	_non_op_note_lbl = Label.new()
	_non_op_note_lbl.name = "NonOpSummaryLabel"
	_non_op_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_non_op_note_lbl.add_theme_font_size_override("font_size", 13)
	_non_op_note_lbl.add_theme_color_override("font_color", INK_SUB)
	_themes.apply_numeric_font(_non_op_note_lbl)
	sv.add_child(_non_op_note_lbl)

	var tax_basis_lbl := Label.new()
	tax_basis_lbl.name = "TaxBasisNoteLabel"
	tax_basis_lbl.text = "口徑說明：營業收入與貨物成本均為不含稅淨額；買賣商稅統一列支於營業費用「貿易港稅」。"
	tax_basis_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tax_basis_lbl.add_theme_font_size_override("font_size", 12)
	tax_basis_lbl.add_theme_color_override("font_color", INK_SUB)
	sv.add_child(tax_basis_lbl)

	var dept_div := UIInkDivider.new()
	dept_div.setup(_assets, 6, 0)
	sv.add_child(dept_div)

	var dept_title := Label.new()
	dept_title.text = "本號各業務分部盈虧"
	dept_title.add_theme_font_override("font", _themes.bold_font())
	dept_title.add_theme_font_size_override("font_size", 14)
	dept_title.add_theme_color_override("font_color", INK_DARK)
	sv.add_child(dept_title)

	var dept_scroll := ScrollContainer.new()
	dept_scroll.name = "AccountingDeptScroll"
	dept_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dept_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	dept_scroll.custom_minimum_size = Vector2(0.0, 244.0)
	dept_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sv.add_child(dept_scroll)

	_dept_rows_box = GridContainer.new()
	_dept_rows_box.name = "AccountingDeptGrid"
	_dept_rows_box.columns = 2
	_dept_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dept_rows_box.add_theme_constant_override("h_separation", 8)
	_dept_rows_box.add_theme_constant_override("v_separation", 8)
	_themes.wrap_scroll_content(dept_scroll, _dept_rows_box, 14)

	var dept_spacer := Control.new()
	dept_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	dept_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sv.add_child(dept_spacer)

	var stmt_foot := Label.new()
	stmt_foot.text = "本表依實收實付口徑按日彙整；資本支出（造船、建房、開棧）獨立列於資產配置，不計入當期損益。"
	stmt_foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	stmt_foot.add_theme_font_size_override("font_size", 12)
	stmt_foot.add_theme_color_override("font_color", INK_SUB)
	sv.add_child(stmt_foot)

	var asset_card := UIPaperGridFrame.new()
	asset_card.setup(_assets, _themes)
	asset_card.name = "AssetConfigPaperGrid"
	asset_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	asset_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	asset_card.size_flags_stretch_ratio = 1.0
	split.add_child(asset_card)

	var av: VBoxContainer = asset_card.body_container()
	av.add_theme_constant_override("separation", 8)
	_make_section_title(av, "本號資產與物業配置")

	_asset_cards_grid = GridContainer.new()
	_asset_cards_grid.columns = 2
	_asset_cards_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_asset_cards_grid.add_theme_constant_override("h_separation", 12)
	_asset_cards_grid.add_theme_constant_override("v_separation", 8)
	av.add_child(_asset_cards_grid)

	var br_div := UIInkDivider.new()
	br_div.setup(_assets, 6, 0)
	av.add_child(br_div)

	var br_title := Label.new()
	br_title.text = "本號已設商棧據點"
	br_title.add_theme_font_override("font", _themes.bold_font())
	br_title.add_theme_font_size_override("font_size", 14)
	br_title.add_theme_color_override("font_color", INK_DARK)
	av.add_child(br_title)

	var br_scroll := ScrollContainer.new()
	br_scroll.name = "AccountingBranchesScroll"
	br_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	br_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	br_scroll.custom_minimum_size = Vector2(0.0, 222.0)
	br_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	av.add_child(br_scroll)

	_branch_rows_box = GridContainer.new()
	_branch_rows_box.name = "AccountingBranchesGrid"
	_branch_rows_box.columns = 2
	_branch_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_branch_rows_box.add_theme_constant_override("h_separation", 8)
	_branch_rows_box.add_theme_constant_override("v_separation", 6)
	_themes.wrap_scroll_content(br_scroll, _branch_rows_box, 14)

	var br_spacer := Control.new()
	br_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	br_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	av.add_child(br_spacer)

	var pres_card := PanelContainer.new()
	pres_card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	av.add_child(pres_card)
	_prestige_note_lbl = Label.new()
	_prestige_note_lbl.name = "PrestigeNoteLabel"
	_prestige_note_lbl.text = "商號聲望：—"
	_prestige_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prestige_note_lbl.add_theme_font_size_override("font_size", 13)
	_prestige_note_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_themes.apply_bold_numeric_font(_prestige_note_lbl)
	pres_card.add_child(_prestige_note_lbl)


func _build_page_details(parent: Control) -> void:
	_page_details = VBoxContainer.new()
	_page_details.name = "PagePlayerDetails"
	_page_details.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_details.add_theme_constant_override("separation", 12)
	_page_details.visible = false
	parent.add_child(_page_details)

	_details_kpi_grid = GridContainer.new()
	_details_kpi_grid.columns = 4
	_details_kpi_grid.add_theme_constant_override("h_separation", 14)
	_details_kpi_grid.add_theme_constant_override("v_separation", 8)
	_page_details.add_child(_details_kpi_grid)

	var ledger_card := UIPaperGridFrame.new()
	ledger_card.setup(_assets, _themes)
	ledger_card.name = "PlayerLedgerPaperGrid"
	ledger_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ledger_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_details.add_child(ledger_card)

	var lv: VBoxContainer = ledger_card.body_container()
	_make_section_title(lv, "船隊與非船隊分項損益明細")

	_player_rows_scroll = ScrollContainer.new()
	_player_rows_scroll.name = "PlayerRowsScroll"
	_player_rows_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_player_rows_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_player_rows_scroll.custom_minimum_size = Vector2(0.0, 220.0)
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

	var foot_card := PanelContainer.new()
	foot_card.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	foot_card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
	lv.add_child(foot_card)

	var foot_vb := VBoxContainer.new()
	foot_vb.add_theme_constant_override("separation", 6)
	foot_card.add_child(foot_vb)

	_player_total_box = VBoxContainer.new()
	_player_total_box.add_theme_constant_override("separation", 2)
	foot_vb.add_child(_player_total_box)

	var detail_foot := Label.new()
	detail_foot.text = "註：各分隊含在途航行與停泊交易結算；商棧直貿、造船與實業歸於非船隊專項。本冊僅含本號自身帳目。"
	detail_foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail_foot.add_theme_font_size_override("font_size", 12)
	detail_foot.add_theme_color_override("font_color", INK_SUB)
	foot_vb.add_child(detail_foot)


func open_modal(initial_tab: int = -1) -> void:
	if initial_tab >= TAB_OVERVIEW and initial_tab <= TAB_GAZETTE:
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
	_active_tab = clampi(tab_idx, TAB_OVERVIEW, TAB_GAZETTE)
	if visible:
		_sync_tab_visibility()
		_render_active_page()


func active_tab() -> int:
	return _active_tab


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
	_sync_tab_visibility()
	_render_active_page()


func _sync_tab_visibility() -> void:
	_main_tab_bar.set_active_index(_active_tab, false)
	_page_overview.visible = (_active_tab == TAB_OVERVIEW)
	_page_details.visible = (_active_tab == TAB_DETAILS)
	if _page_private_intel != null:
		_page_private_intel.visible = (_active_tab == TAB_PRIVATE_INTEL)
	if _page_merchants != null:
		_page_merchants.visible = (_active_tab == TAB_MERCHANTS)
	if _page_gazette != null:
		_page_gazette.visible = (_active_tab == TAB_GAZETTE)


func _render_active_page() -> void:
	if _active_tab == TAB_MERCHANTS:
		_render_merchants_page()
		return
	if _active_tab == TAB_GAZETTE:
		_render_gazette_page()
		return
	if _session == null or not _session.is_ready():
		return
	_last_report_data = _session.build_accounting_report_data()
	if _last_report_data.is_empty():
		return
	_render_overview_page()
	_render_details_page()
	_render_private_intel_page()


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


func _add_kpi_card(grid: GridContainer, title_txt: String, val_txt: String, sub_txt: String, val_color: Color, tooltip_txt: String = "") -> void:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(14, 12, CARD_BAMBOO_TINT))
	if not tooltip_txt.is_empty():
		card.tooltip_text = tooltip_txt
	grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 4)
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


func _add_asset_card(grid: GridContainer, title_txt: String, val_txt: String, sub_txt: String = "") -> void:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(14, 12, CARD_BAMBOO_TINT))
	grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 4)
	card.add_child(vb)
	var tl := Label.new()
	tl.text = title_txt
	tl.add_theme_font_size_override("font_size", 12)
	tl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(tl)
	var vl := Label.new()
	vl.text = val_txt
	vl.add_theme_font_size_override("font_size", 16)
	vl.add_theme_color_override("font_color", INK_DARK)
	_themes.apply_bold_numeric_font(vl)
	vb.add_child(vl)
	if not sub_txt.is_empty():
		var sl := Label.new()
		sl.text = sub_txt
		sl.add_theme_font_size_override("font_size", 12)
		sl.add_theme_color_override("font_color", INK_SUB)
		_themes.apply_numeric_font(sl)
		vb.add_child(sl)


func _render_overview_page() -> void:
	_clear_children(_overview_kpi_grid)
	_clear_children(_asset_cards_grid)

	var pl: Dictionary = _last_report_data.get("player_ledger", {})
	var owner_b: Dictionary = pl.get("owner_bucket", {})
	var open_raw: int = int(pl.get("opening_cash_raw", 0))
	var end_raw: int = int(pl.get("ending_cash_raw", 0))
	var inv_tot_raw: int = int(pl.get("total_inventory_raw", 0))
	var cargo_inv_raw: int = int(pl.get("cargo_inventory_raw", 0))
	var wh_inv_raw: int = int(pl.get("warehouse_inventory_raw", 0))
	var fleet_cnt: int = int(pl.get("fleet_count", 0))
	var ship_cnt: int = int(pl.get("ship_count", 0))
	var cap_int: int = int(pl.get("total_cargo_cap_int", 0))
	var wh_cnt: int = int(pl.get("warehouse_count", 0))
	var house_cnt: int = int(pl.get("housing_count", 0))
	var ws_cnt: int = int(pl.get("workshop_count", 0))
	var prestige_lbl: String = String(pl.get("prestige_label", "初涉海貿"))

	var rev_raw: int = int(owner_b.get("total_revenue_raw", 0))
	var cogs_raw: int = int(owner_b.get("cogs_raw", 0))
	var gp_raw: int = int(owner_b.get("gross_profit_raw", 0))
	var opex_raw: int = int(owner_b.get("total_opex_raw", 0))
	var capex_raw: int = int(owner_b.get("total_capex_raw", 0))
	var op_net_raw: int = int(owner_b.get("operating_net_profit_raw", 0))
	var non_op_raw: int = int(owner_b.get("non_operating_net_raw", 0)) - int(owner_b.get("non_operating_expense_raw", 0))
	var liquid_worth_raw: int = end_raw + inv_tot_raw
	var has_full_worth: bool = (
		pl.has("wealth_liquid_raw")
		or pl.has("wealth_cip_raw")
		or pl.has("wealth_fixed_raw")
	)
	var total_worth_raw: int = int(pl.get("wealth_raw", liquid_worth_raw))
	var worth_liq_raw: int = int(pl.get("wealth_liquid_raw", liquid_worth_raw))
	var worth_cip_raw: int = int(pl.get("wealth_cip_raw", 0))
	var worth_fix_raw: int = int(pl.get("wealth_fixed_raw", 0))
	if not has_full_worth:
		var rk_ov: Dictionary = _session.build_merchant_ranking_data(GameSession.MERCHANT_PERIOD_ALL, GameSession.MERCHANT_SORT_WEALTH)
		for rr_ov in rk_ov.get("rows", []) as Array:
			var rd_ov: Dictionary = rr_ov
			if bool(rd_ov.get("is_player", false)):
				if rd_ov.has("wealth_liquid_raw") or rd_ov.has("wealth_cip_raw") or rd_ov.has("wealth_fixed_raw"):
					has_full_worth = true
					worth_liq_raw = int(rd_ov.get("wealth_liquid_raw", liquid_worth_raw))
					worth_cip_raw = int(rd_ov.get("wealth_cip_raw", 0))
					worth_fix_raw = int(rd_ov.get("wealth_fixed_raw", 0))
					total_worth_raw = int(rd_ov.get("wealth_raw", worth_liq_raw + worth_cip_raw + worth_fix_raw))
				break

	var tax_raw: int = int(owner_b.get("trade_tax_raw", 0))
	var crew_raw: int = int(owner_b.get("crew_wages_raw", 0))
	var repair_raw: int = int(owner_b.get("ship_repair_raw", 0))
	var light_raw: int = int(owner_b.get("lighterage_fee_raw", 0))
	var ws_wage_raw: int = int(owner_b.get("workshop_wages_raw", 0))
	var land_rent_raw: int = int(owner_b.get("land_rent_raw", 0))

	var net_worth_delta_raw: int = liquid_worth_raw - open_raw
	var cash_delta_raw: int = end_raw - open_raw
	var worth_tip: String = _build_net_worth_tooltip(worth_liq_raw, worth_cip_raw, worth_fix_raw, total_worth_raw)
	var worth_title: String = "總身家" if has_full_worth else "帳面資產總值"
	var worth_sub: String = (
		"流動 %s　固定與在建 %s" % [
			_session.format_money_raw(worth_liq_raw, MONEY_DECIMALS),
			_session.format_money_raw(worth_cip_raw + worth_fix_raw, MONEY_DECIMALS),
		]
		if has_full_worth
		else "商棧 %s　船艙貨 %s" % [
			_session.format_money_raw(wh_inv_raw, MONEY_DECIMALS),
			_session.format_money_raw(cargo_inv_raw, MONEY_DECIMALS),
		]
	)
	_add_kpi_card(
		_overview_kpi_grid,
		"期初以來淨增減",
		"%s 兩" % _session.format_signed_money_raw(net_worth_delta_raw, MONEY_DECIMALS),
		"期初本金 %s 兩（現金變動 %s 兩）" % [
			_session.format_money_raw(open_raw, MONEY_DECIMALS),
			_session.format_signed_money_raw(cash_delta_raw, MONEY_DECIMALS),
		],
		_profit_color(net_worth_delta_raw),
		"流動淨值（庫銀加存貨）較期初本金之增減"
	)
	_add_kpi_card(
		_overview_kpi_grid,
		worth_title,
		"%s 兩" % _session.format_money_raw(total_worth_raw, MONEY_DECIMALS),
		worth_sub,
		INK_DARK,
		worth_tip
	)
	_add_kpi_card(
		_overview_kpi_grid,
		"累計營業淨利",
		"%s 兩" % _session.format_signed_money_raw(op_net_raw, MONEY_DECIMALS),
		"營業收入 %s 兩" % _session.format_money_raw(rev_raw, MONEY_DECIMALS),
		_profit_color(op_net_raw)
	)
	_add_kpi_card(
		_overview_kpi_grid,
		"本號規模",
		"船隊（%d）　商棧（%d）" % [fleet_cnt, wh_cnt],
		"累計資本支出 %s 兩" % _session.format_money_raw(capex_raw, MONEY_DECIMALS),
		INK_DARK
	)

	if _income_stmt != null:
		_income_stmt.update_values(
			"%s 兩" % _session.format_money_raw(rev_raw, MONEY_DECIMALS),
			"%s 兩" % _session.format_signed_money_raw(-cogs_raw, MONEY_DECIMALS),
			"%s 兩" % _session.format_signed_money_raw(gp_raw, MONEY_DECIMALS),
			"%s 兩" % _session.format_signed_money_raw(-opex_raw, MONEY_DECIMALS),
			"含港稅、薪資、修船、駁船、工資與地租共 6 項",
			"%s 兩" % _session.format_signed_money_raw(op_net_raw, MONEY_DECIMALS),
			1 if op_net_raw > 0 else (-1 if op_net_raw < 0 else 0),
			"",
			1 if gp_raw > 0 else (-1 if gp_raw < 0 else 0)
		)
		_income_stmt.update_expense_breakdown([
			{"label": "貿易港稅", "value_text": "%s 兩" % _session.format_signed_money_raw(-tax_raw, MONEY_DECIMALS)},
			{"label": "水手薪資", "value_text": "%s 兩" % _session.format_signed_money_raw(-crew_raw, MONEY_DECIMALS)},
			{"label": "船體修繕", "value_text": "%s 兩" % _session.format_signed_money_raw(-repair_raw, MONEY_DECIMALS)},
			{"label": "淺港駁船", "value_text": "%s 兩" % _session.format_signed_money_raw(-light_raw, MONEY_DECIMALS)},
			{"label": "工坊工資", "value_text": "%s 兩" % _session.format_signed_money_raw(-ws_wage_raw, MONEY_DECIMALS)},
			{"label": "宅地地租", "value_text": "%s 兩" % _session.format_signed_money_raw(-land_rent_raw, MONEY_DECIMALS)},
		])

	if _non_op_note_lbl != null:
		_non_op_note_lbl.text = "附註：業外淨收支 %s 兩" % _session.format_signed_money_raw(non_op_raw, MONEY_DECIMALS)

	_add_asset_card(_asset_cards_grid, "商棧存貨帳面值", "%s 兩" % _session.format_money_raw(wh_inv_raw, MONEY_DECIMALS), "各港本號商棧庫存折價")
	_add_asset_card(_asset_cards_grid, "船艙貨帳面值", "%s 兩" % _session.format_money_raw(cargo_inv_raw, MONEY_DECIMALS), "全船隊貨艙載貨折價")
	_add_asset_card(_asset_cards_grid, "艦船編制", "艦船（%d）" % ship_cnt, "總艙容 %d 格" % cap_int)
	_add_asset_card(_asset_cards_grid, "已設分棧", "商棧（%d）" % wh_cnt, "覆蓋母港與外港分號")
	_add_asset_card(_asset_cards_grid, "自有民居", "民居（%d）" % house_cnt, "依日結算租金與地租")
	_add_asset_card(_asset_cards_grid, "自有工坊", "工坊（%d）" % ws_cnt, "依日結算工資與產出")

	if _prestige_note_lbl != null:
		_prestige_note_lbl.text = "商號聲望階位：%s" % prestige_lbl

	if _dept_rows_box != null:
		_clear_children(_dept_rows_box)
		var d_rows: Array = pl.get("rows", []) as Array
		if d_rows.is_empty():
			_dept_rows_box.columns = 1
			var d_emp := PanelContainer.new()
			d_emp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			d_emp.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(10, 10, CARD_BAMBOO_TINT))
			_dept_rows_box.add_child(d_emp)
			var dl := Label.new()
			dl.text = "尚無業務分部流水"
			dl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			dl.add_theme_font_size_override("font_size", 12)
			dl.add_theme_color_override("font_color", INK_SUB)
			d_emp.add_child(dl)
		else:
			_dept_rows_box.columns = 2
			for di in range(d_rows.size()):
				var dr: Dictionary = d_rows[di]
				var db: Dictionary = dr.get("bucket", {}) as Dictionary
				var d_rev: int = int(db.get("total_revenue_raw", 0))
				var d_opx: int = int(db.get("total_opex_raw", 0))
				var d_net: int = int(db.get("operating_net_profit_raw", 0))
				var raw_nm: String = String(dr.get("label", "—"))
				var d_nm: String = _sanitize_fleet_label(raw_nm)
				var d_card := PanelContainer.new()
				d_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				d_card.custom_minimum_size = Vector2(0.0, 76.0)
				d_card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(10, 6, CARD_BAMBOO_TINT))
				_dept_rows_box.add_child(d_card)
				var d_vb := VBoxContainer.new()
				d_vb.add_theme_constant_override("separation", 2)
				d_card.add_child(d_vb)
				var d_nm_l := Label.new()
				d_nm_l.text = d_nm
				d_nm_l.clip_text = true
				d_nm_l.add_theme_font_override("font", _themes.bold_font())
				d_nm_l.add_theme_font_size_override("font_size", 13)
				d_nm_l.add_theme_color_override("font_color", INK_DARK)
				d_vb.add_child(d_nm_l)
				var d_mid_l := Label.new()
				d_mid_l.text = "營收 %s　費用 %s" % [_session.format_money_raw(d_rev, MONEY_DECIMALS), _session.format_signed_money_raw(-d_opx, MONEY_DECIMALS)]
				d_mid_l.clip_text = true
				d_mid_l.add_theme_font_size_override("font_size", 12)
				d_mid_l.add_theme_color_override("font_color", INK_SUB)
				_themes.apply_numeric_font(d_mid_l)
				d_vb.add_child(d_mid_l)
				var d_net_l := Label.new()
				d_net_l.text = "淨利 %s 兩" % _session.format_signed_money_raw(d_net, MONEY_DECIMALS)
				d_net_l.clip_text = true
				d_net_l.add_theme_font_size_override("font_size", 13)
				d_net_l.add_theme_color_override("font_color", _profit_color(d_net))
				_themes.apply_bold_numeric_font(d_net_l)
				d_vb.add_child(d_net_l)

	if _branch_rows_box != null:
		_clear_children(_branch_rows_box)
		var wh_d: Dictionary = _session.build_warehouse_modal_data(_session.player_home_port_id())
		var all_ov: Array = wh_d.get("all_ports_overview", []) as Array
		var est_ports: Array = []
		for pv in all_ov:
			var pd: Dictionary = pv
			if bool(pd.get("has_warehouse", false)):
				est_ports.append(pd)
		if est_ports.is_empty():
			_branch_rows_box.columns = 1
			var b_emp := PanelContainer.new()
			b_emp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_emp.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(10, 10, CARD_BAMBOO_TINT))
			_branch_rows_box.add_child(b_emp)
			var bl := Label.new()
			bl.text = "尚未設立商棧據點"
			bl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			bl.add_theme_font_size_override("font_size", 12)
			bl.add_theme_color_override("font_color", INK_SUB)
			b_emp.add_child(bl)
		else:
			_branch_rows_box.columns = 2
			for bi in range(est_ports.size()):
				var bp: Dictionary = est_ports[bi]
				var role_txt: String = "母港" if bool(bp.get("is_home_port", false)) else "分號"
				var h_cnt: int = int(bp.get("housing_done_count", 0))
				var w_cnt: int = int(bp.get("workshop_done_count", 0))
				var b_card := PanelContainer.new()
				b_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				b_card.custom_minimum_size = Vector2(0.0, 70.0)
				b_card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(10, 6, CARD_BAMBOO_TINT))
				_branch_rows_box.add_child(b_card)
				var b_vb := VBoxContainer.new()
				b_vb.add_theme_constant_override("separation", 2)
				b_card.add_child(b_vb)
				var b_top := HBoxContainer.new()
				b_top.add_theme_constant_override("separation", 6)
				b_vb.add_child(b_top)
				var b_nm_l := Label.new()
				b_nm_l.text = String(bp.get("name_zh", "—"))
				b_nm_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				b_nm_l.clip_text = true
				b_nm_l.add_theme_font_override("font", _themes.bold_font())
				b_nm_l.add_theme_font_size_override("font_size", 13)
				b_nm_l.add_theme_color_override("font_color", INK_DARK)
				b_top.add_child(b_nm_l)
				var b_role_l := Label.new()
				b_role_l.text = role_txt
				b_role_l.add_theme_font_size_override("font_size", 12)
				b_role_l.add_theme_color_override("font_color", INK_PROFIT if role_txt == "母港" else INK_BRONZE)
				b_top.add_child(b_role_l)
				var b_stk_l := Label.new()
				b_stk_l.text = "庫存 %s 件　%s" % [String(bp.get("total_stock_text", "0")), String(bp.get("total_value_text", "0.00 兩"))]
				b_stk_l.clip_text = true
				b_stk_l.add_theme_font_size_override("font_size", 12)
				b_stk_l.add_theme_color_override("font_color", INK_DARK)
				_themes.apply_numeric_font(b_stk_l)
				b_vb.add_child(b_stk_l)
				var b_prop_l := Label.new()
				b_prop_l.text = "民居（%d）　工坊（%d）" % [h_cnt, w_cnt]
				b_prop_l.clip_text = true
				b_prop_l.add_theme_font_size_override("font_size", 12)
				b_prop_l.add_theme_color_override("font_color", INK_SUB)
				_themes.apply_numeric_font(b_prop_l)
				b_vb.add_child(b_prop_l)


func _render_details_page() -> void:
	_clear_children(_details_kpi_grid)
	_clear_children(_player_rows_box)
	_clear_children(_player_total_box)

	var pl: Dictionary = _last_report_data.get("player_ledger", {})
	var col_w: Array[int] = [160, 260, 120, 120, 120, 82, 110, 126, 120]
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
	], "header", 32.0)

	var rows: Array = pl.get("rows", [])
	var active_fleet_cnt: int = 0
	var active_rev_raw: int = 0
	var active_net_raw: int = 0
	var nf_rev_raw: int = 0
	var nf_net_raw: int = 0
	var nf_capex_raw: int = 0
	for r_idx in range(rows.size()):
		var r: Dictionary = rows[r_idx]
		var b: Dictionary = r.get("bucket", {})
		var rk: String = String(r.get("row_kind", ""))
		var gp: int = int(b.get("gross_profit_raw", 0))
		var np: int = int(b.get("operating_net_profit_raw", 0))
		var rev_r: int = int(b.get("total_revenue_raw", 0))
		var capex_r: int = int(b.get("total_capex_raw", 0))
		if rk == "active_fleet":
			active_fleet_cnt += 1
			active_rev_raw += rev_r
			active_net_raw += np
		elif rk == "non_fleet":
			nf_rev_raw += rev_r
			nf_net_raw += np
			nf_capex_raw += capex_r
		var fees_raw: int = int(b.get("trade_tax_raw", 0)) + int(b.get("crew_wages_raw", 0)) + int(b.get("ship_repair_raw", 0)) + int(b.get("lighterage_fee_raw", 0))
		var kind_s: String = "alt" if (r_idx % 2 == 1) else "normal"
		_add_table_row(_player_rows_box, [
			_make_cell(_sanitize_fleet_label(String(r.get("label", ""))), col_w[0], false, INK_DARK, true),
			_make_cell(String(r.get("sublabel", "")), col_w[1], false, INK_SUB),
			_make_cell(_session.format_money_raw(rev_r, MONEY_DECIMALS), col_w[2], true),
			_make_cell(_session.format_money_raw(int(b.get("cogs_raw", 0)), MONEY_DECIMALS), col_w[3], true),
			_make_cell(_session.format_signed_money_raw(gp, MONEY_DECIMALS), col_w[4], true, _profit_color(gp)),
			_make_cell(_session.format_pair_value(b.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), col_w[5], true),
			_make_cell(_session.format_money_raw(fees_raw, MONEY_DECIMALS), col_w[6], true),
			_make_cell(_session.format_signed_money_raw(np, MONEY_DECIMALS), col_w[7], true, _profit_color(np), true),
			_make_cell(_session.format_money_raw(capex_r, MONEY_DECIMALS), col_w[8], true),
		], kind_s, PLAYER_ROW_H)

	var tb: Dictionary = pl.get("total_row_bucket", {})
	var t_gp: int = int(tb.get("gross_profit_raw", 0))
	var t_np: int = int(tb.get("operating_net_profit_raw", 0))
	var t_fees: int = int(tb.get("trade_tax_raw", 0)) + int(tb.get("crew_wages_raw", 0)) + int(tb.get("ship_repair_raw", 0)) + int(tb.get("lighterage_fee_raw", 0))

	_add_kpi_card(
		_details_kpi_grid,
		"現役船隊淨利",
		"%s 兩" % _session.format_signed_money_raw(active_net_raw, MONEY_DECIMALS),
		"船隊（%d）　營收 %s 兩" % [active_fleet_cnt, _session.format_money_raw(active_rev_raw, MONEY_DECIMALS)],
		_profit_color(active_net_raw)
	)
	_add_kpi_card(
		_details_kpi_grid,
		"非船隊與實業淨利",
		"%s 兩" % _session.format_signed_money_raw(nf_net_raw, MONEY_DECIMALS),
		"營收 %s 兩　資支 %s 兩" % [_session.format_money_raw(nf_rev_raw, MONEY_DECIMALS), _session.format_money_raw(nf_capex_raw, MONEY_DECIMALS)],
		_profit_color(nf_net_raw)
	)
	_add_kpi_card(
		_details_kpi_grid,
		"本號累計營業淨利",
		"%s 兩" % _session.format_signed_money_raw(t_np, MONEY_DECIMALS),
		"毛利率 %s　累計營收 %s 兩" % [_session.format_pair_value(tb.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), _session.format_money_raw(int(tb.get("total_revenue_raw", 0)), MONEY_DECIMALS)],
		_profit_color(t_np)
	)
	_add_kpi_card(
		_details_kpi_grid,
		"累計資本支出",
		"%s 兩" % _session.format_money_raw(int(tb.get("total_capex_raw", 0)), MONEY_DECIMALS),
		"累計稅費薪修 %s 兩" % _session.format_money_raw(t_fees, MONEY_DECIMALS),
		INK_DARK
	)

	_add_table_row(_player_total_box, [
		_make_cell("本號累計合計", col_w[0], false, INK_DARK, true),
		_make_cell("含現役、歸檔與非船隊帳", col_w[1], false, INK_SUB),
		_make_cell(_session.format_money_raw(int(tb.get("total_revenue_raw", 0)), MONEY_DECIMALS), col_w[2], true, INK_DARK, true),
		_make_cell(_session.format_money_raw(int(tb.get("cogs_raw", 0)), MONEY_DECIMALS), col_w[3], true, INK_DARK, true),
		_make_cell(_session.format_signed_money_raw(t_gp, MONEY_DECIMALS), col_w[4], true, _profit_color(t_gp), true),
		_make_cell(_session.format_pair_value(tb.get("gross_margin_pct_pair", null), PCT_DECIMALS, "%"), col_w[5], true, INK_DARK, true),
		_make_cell(_session.format_money_raw(t_fees, MONEY_DECIMALS), col_w[6], true, INK_DARK, true),
		_make_cell(_session.format_signed_money_raw(t_np, MONEY_DECIMALS), col_w[7], true, _profit_color(t_np), true),
		_make_cell(_session.format_money_raw(int(tb.get("total_capex_raw", 0)), MONEY_DECIMALS), col_w[8], true, INK_DARK, true),
	], "total", PLAYER_ROW_H)

	_rendered_counts["player_rows"] = rows.size()
	_rendered_counts["tab_count"] = TAB_LABELS.size()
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
	_player_rows_scroll.custom_minimum_size.y = floorf(maxf(PLAYER_ROW_H + 36.0, used))


# ---------------- G12 / G20：天下商號榜／海疆港誌 ----------------
const MERCHANT_PERIOD_IDS: Array = [GameSession.MERCHANT_PERIOD_YEAR, GameSession.MERCHANT_PERIOD_ALL]
const MERCHANT_PERIOD_LABELS: Array = ["近 1 年（360 日）", "開局至今（累計）"]
const MERCHANT_SORT_IDS: Array = [
	GameSession.MERCHANT_SORT_WEALTH, GameSession.MERCHANT_SORT_REVENUE, GameSession.MERCHANT_SORT_NET,
	GameSession.MERCHANT_SORT_FLEET, GameSession.MERCHANT_SORT_ASSETS,
]
const MERCHANT_SORT_LABELS: Array = ["總身家", "營業收入", "營業淨利", "船隊規模", "據點實業"]
const GAZETTE_SORT_IDS: Array = [
	GameSession.GAZETTE_SORT_POP, GameSession.GAZETTE_SORT_RICH, GameSession.GAZETTE_SORT_TAX, GameSession.GAZETTE_SORT_NAME,
]
const GAZETTE_SORT_LABELS: Array = ["總人口", "富人數", "實質港稅", "港名"]
const MERCHANT_COLUMNS: Array = [
	["名次", 48, true, ""], ["商號名", 142, false, ""], ["母港", 68, false, ""], ["所屬商圈", 104, false, ""],
	["總身家", 106, true, ""], ["營業收入", 102, true, ""], ["營業淨利", 102, true, ""],
	["船數", 52, true, ""], ["總艙容", 66, true, ""],
	["商棧", 58, true, "UI_Icon_City_Warehouse"], ["工坊", 58, true, "UI_Icon_Stat_Build"], ["民居", 58, true, "UI_Icon_Building_Tavern"],
	["商譽頭銜", 112, false, ""],
]
const MERCHANT_WEALTH_BASIS_NOTE: String = "總身家口徑：流動資產（庫銀＋存貨）加在建與預付資本，加船隊與實業固定資產"
const GAZETTE_COLUMNS: Array = [
	["港名", 76, false], ["所屬商圈", 104, false], ["總人口", 74, true],
	["平民", 56, true], ["中產", 56, true], ["精英", 56, true], ["富人", 62, true],
	["特產", 204, false], ["水深", 54, false], ["船塢", 54, false],
	["實質港稅", 76, true], ["本號進駐", 96, false], ["情報時效", 74, false],
]
const RANK_SCROLL_GUTTER_PX: int = 16
const RANK_SCROLL_MIN_H_PX: float = 160.0
const SORT_BAR_ITEM_MIN_W_PX: int = 114
const PERIOD_BAR_ITEM_MIN_W_PX: int = 176
const TABLE_CARD_PAD_TOP_PX: int = 4
const TABLE_CARD_PAD_SIDE_PX: int = 8
const TABLE_CARD_PAD_BOTTOM_PX: int = 8
const MERCHANT_ROW_COUNT_HINT: int = 32
const INTERACTIVE_FONT_MIN_PX: int = 14
const GAZETTE_NAME_COL: int = 0
const GAZETTE_SPEC_COL: int = 7
const GAZETTE_SPEC_ICON_PX: float = 22.0


func _make_prefix_label(parent: Control, txt: String) -> Label:
	var lbl := Label.new()
	lbl.text = txt
	lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl.add_theme_font_override("font", _themes.bold_font())
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", INK_SUB)
	parent.add_child(lbl)
	return lbl


func _make_short_v_divider(parent: Control) -> void:
	var dv := ColorRect.new()
	dv.custom_minimum_size = Vector2(1.0, 22.0)
	dv.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	dv.color = Color(0.45, 0.36, 0.27, 0.45)
	dv.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dv.add_to_group("ui_decorative")
	parent.add_child(dv)


func _refresh_sort_bar_arrows(bar: UITabBar, labels: Array, ids: Array, active_id: String) -> void:
	if bar == null:
		return
	for i in range(labels.size()):
		var is_act: bool = (String(ids[i]) == active_id)
		bar.set_tab_label(i, ("%s ▼" % String(labels[i])) if is_act else String(labels[i]))


func _make_sort_bar(parent: Control, name_s: String, labels: Array, ids: Array, on_pick: Callable) -> UITabBar:
	var bar := UITabBar.new()
	bar.name = name_s
	var items: Array = []
	for i in range(labels.size()):
		items.append({"id": String(ids[i]), "label": String(labels[i])})
	bar.setup(_assets, _themes, items, 0, false, 34)
	bar.custom_minimum_size = Vector2(float(SORT_BAR_ITEM_MIN_W_PX * labels.size()), 34.0)
	bar.tab_changed.connect(func(idx: int, _tid: String) -> void: on_pick.call(idx))
	parent.add_child(bar)
	return bar


func _make_rank_scroll(parent: Control, scroll_name: String) -> VBoxContainer:
	var holder := VBoxContainer.new()
	holder.name = scroll_name + "Holder"
	holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	holder.add_theme_constant_override("separation", 0)
	parent.add_child(holder)
	var scroll := ScrollContainer.new()
	scroll.name = scroll_name
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(0.0, RANK_SCROLL_MIN_H_PX)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	holder.add_child(scroll)
	var snap_pad := Control.new()
	snap_pad.name = scroll_name + "SnapPad"
	snap_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	snap_pad.size_flags_vertical = Control.SIZE_SHRINK_END
	snap_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(snap_pad)
	holder.resized.connect(_snap_rank_scroll_height.bind(holder, snap_pad))
	_snap_rank_scroll_height.call_deferred(holder, snap_pad)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", int(PLAYER_ROW_SEP))
	_themes.wrap_scroll_content(scroll, box, RANK_SCROLL_GUTTER_PX)
	return box


func _snap_rank_scroll_height(holder: VBoxContainer, snap_pad: Control) -> void:
	if holder == null or snap_pad == null or not is_instance_valid(holder) or not is_instance_valid(snap_pad):
		return
	var avail: float = floorf(holder.size.y)
	if avail <= RANK_SCROLL_MIN_H_PX:
		snap_pad.custom_minimum_size.y = 0.0
		return
	var pitch: float = PLAYER_ROW_H + PLAYER_ROW_SEP
	var full_rows: int = maxi(1, int(floorf((avail + PLAYER_ROW_SEP) / pitch)))
	var target_h: float = float(full_rows) * pitch - PLAYER_ROW_SEP
	snap_pad.custom_minimum_size.y = maxf(0.0, avail - target_h)


func _header_cells(cols: Array) -> Array:
	var out: Array = []
	for c in cols:
		var lbl_txt: String = String(c[0])
		var w_px: int = int(c[1])
		var is_right: bool = bool(c[2])
		var icon_key: String = String(c[3]) if c.size() >= 4 else ""
		if not icon_key.is_empty():
			var tex: Texture2D = _assets.get_texture(icon_key)
			if tex != null:
				var wrap := CenterContainer.new()
				wrap.custom_minimum_size = Vector2(float(w_px), 24.0)
				wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				wrap.size_flags_stretch_ratio = float(w_px)
				wrap.tooltip_text = {"商棧": "本號商棧", "工坊": "實業工坊", "民居": "民居院落"}.get(lbl_txt, lbl_txt)
				wrap.mouse_filter = Control.MOUSE_FILTER_PASS
				var ihb := HBoxContainer.new()
				ihb.alignment = BoxContainer.ALIGNMENT_CENTER
				ihb.add_theme_constant_override("separation", 3)
				ihb.mouse_filter = Control.MOUSE_FILTER_IGNORE
				var ic := TextureRect.new()
				ic.texture = tex
				ic.custom_minimum_size = Vector2(16.0, 16.0)
				ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
				ic.add_to_group("ui_decorative")
				ihb.add_child(ic)
				var ilbl := Label.new()
				ilbl.text = lbl_txt
				ilbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				ilbl.add_theme_font_override("font", _themes.bold_font())
				ilbl.add_theme_font_size_override("font_size", 13)
				ilbl.add_theme_color_override("font_color", INK_BRONZE)
				ilbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
				ihb.add_child(ilbl)
				wrap.add_child(ihb)
				out.append(wrap)
				continue
		var cell: Label = _make_cell(lbl_txt, w_px, is_right, INK_BRONZE, true, true)
		if lbl_txt in ["商棧", "工坊", "民居"]:
			cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			cell.tooltip_text = {"商棧": "本號商棧", "工坊": "實業工坊", "民居": "民居院落"}.get(lbl_txt, lbl_txt)
			cell.mouse_filter = Control.MOUSE_FILTER_PASS
		elif lbl_txt == "總身家":
			cell.tooltip_text = MERCHANT_WEALTH_BASIS_NOTE
			cell.mouse_filter = Control.MOUSE_FILTER_PASS
		out.append(cell)
	return out


func _build_page_merchants(parent: Control) -> void:
	_page_merchants = VBoxContainer.new()
	_page_merchants.name = "PageMerchants"
	_page_merchants.visible = false
	_page_merchants.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_merchants.add_theme_constant_override("separation", 6)
	parent.add_child(_page_merchants)

	_merchant_rank_lbl = Label.new()
	_merchant_rank_lbl.name = "MerchantRankBar"
	_merchant_rank_lbl.add_theme_font_override("font", _themes.bold_font())
	_merchant_rank_lbl.add_theme_font_size_override("font_size", 18)
	_merchant_rank_lbl.add_theme_color_override("font_color", INK_LOSS)
	_page_merchants.add_child(_merchant_rank_lbl)

	var tools_row := HBoxContainer.new()
	tools_row.add_theme_constant_override("separation", 8)
	_page_merchants.add_child(tools_row)
	_make_prefix_label(tools_row, "區間：")
	_merchant_period_bar = _make_sort_bar(tools_row, "MerchantPeriodBar", MERCHANT_PERIOD_LABELS, MERCHANT_PERIOD_IDS, func(i: int) -> void:
		_merchant_period_id = String(MERCHANT_PERIOD_IDS[i])
		_render_merchants_page())
	_merchant_period_bar.custom_minimum_size.x = float(PERIOD_BAR_ITEM_MIN_W_PX * MERCHANT_PERIOD_LABELS.size())
	_make_short_v_divider(tools_row)
	_make_prefix_label(tools_row, "排序：")
	_merchant_sort_bar = _make_sort_bar(tools_row, "MerchantSortBar", MERCHANT_SORT_LABELS, MERCHANT_SORT_IDS, func(i: int) -> void:
		_merchant_sort_key = String(MERCHANT_SORT_IDS[i])
		_render_merchants_page())
	_refresh_sort_bar_arrows(_merchant_sort_bar, MERCHANT_SORT_LABELS, MERCHANT_SORT_IDS, _merchant_sort_key)

	# 固定單行佔位提示列（切換區間 0 px 跳動）
	_merchant_note_lbl = Label.new()
	_merchant_note_lbl.name = "MerchantPeriodNote"
	_merchant_note_lbl.custom_minimum_size = Vector2(0.0, 18.0)
	_merchant_note_lbl.visible = true
	_merchant_note_lbl.add_theme_font_size_override("font_size", 12)
	_merchant_note_lbl.add_theme_color_override("font_color", INK_SUB)
	_page_merchants.add_child(_merchant_note_lbl)

	var card := UIPaperGridFrame.new()
	card.setup(_assets, _themes)
	card.name = "MerchantPaperFrame"
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_merchants.add_child(card)
	var body: VBoxContainer = _make_inset_body(card)
	body.add_child(_make_pad(TABLE_CARD_PAD_TOP_PX))
	var head_holder := VBoxContainer.new()
	body.add_child(head_holder)
	var hdr_panel_MerchantHeaderRow: PanelContainer = _add_table_row(head_holder, _header_cells(MERCHANT_COLUMNS), "header", 30.0)
	hdr_panel_MerchantHeaderRow.name = "MerchantHeaderRow"
	(hdr_panel_MerchantHeaderRow.get_child(0) as HBoxContainer).add_theme_constant_override("separation", 10)
	_add_header_gutter(hdr_panel_MerchantHeaderRow)
	var rows_box: VBoxContainer = _make_rank_scroll(body, "MerchantRowsScroll")
	body.add_child(_make_pad(TABLE_CARD_PAD_BOTTOM_PX))
	for r in range(MERCHANT_ROW_COUNT_HINT):
		var cells: Array = []
		for ci in range(MERCHANT_COLUMNS.size()):
			var c: Array = MERCHANT_COLUMNS[ci]
			var cell: Label = _make_cell("", int(c[1]), bool(c[2]))
			if ci >= 9 and ci <= 11:
				cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			cells.append(cell)
		var panel: PanelContainer = _add_table_row(rows_box, cells, "row", PLAYER_ROW_H)
		panel.name = "MerchantRow_%d" % r
		(panel.get_child(0) as HBoxContainer).add_theme_constant_override("separation", 10)
		panel.visible = false
		_merchant_rows.append({"panel": panel, "cells": cells, "kind": "row"})

	var kpi_grid := GridContainer.new()
	kpi_grid.name = "MerchantSummaryStrip"
	kpi_grid.columns = 4
	kpi_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	kpi_grid.add_theme_constant_override("h_separation", 12)
	kpi_grid.add_theme_constant_override("v_separation", 8)
	_page_merchants.add_child(kpi_grid)
	var kpi_titles: PackedStringArray = ["榜首商號", "與榜首身家差", "本號對比同業淨利", "群雄平均規模"]
	for kt in kpi_titles:
		var k_card := PanelContainer.new()
		k_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		k_card.custom_minimum_size = Vector2(0.0, 68.0)
		k_card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(12, 8, Color(0.92, 0.88, 0.81, 1.0)))
		kpi_grid.add_child(k_card)
		var k_vb := VBoxContainer.new()
		k_vb.add_theme_constant_override("separation", 2)
		k_card.add_child(k_vb)
		var k_cap := Label.new()
		k_cap.text = kt
		k_cap.add_theme_font_size_override("font_size", 12)
		k_cap.add_theme_color_override("font_color", INK_SUB)
		k_vb.add_child(k_cap)
		var k_val := Label.new()
		k_val.text = GameSession.NO_VALUE_DASH
		k_val.add_theme_font_override("font", _themes.bold_font())
		k_val.add_theme_font_size_override("font_size", 16)
		k_val.add_theme_color_override("font_color", INK_DARK)
		_themes.apply_bold_numeric_font(k_val)
		k_vb.add_child(k_val)
		var k_sub := Label.new()
		k_sub.text = ""
		k_sub.add_theme_font_size_override("font_size", 12)
		k_sub.add_theme_color_override("font_color", INK_SUB)
		_themes.apply_numeric_font(k_sub)
		k_vb.add_child(k_sub)
		_merchant_kpi_cards.append({"val": k_val, "sub": k_sub})

	var wealth_basis_lbl := Label.new()
	wealth_basis_lbl.name = "MerchantWealthBasisNote"
	wealth_basis_lbl.custom_minimum_size = Vector2(0.0, 18.0)
	wealth_basis_lbl.text = MERCHANT_WEALTH_BASIS_NOTE
	wealth_basis_lbl.add_theme_font_size_override("font_size", 12)
	wealth_basis_lbl.add_theme_color_override("font_color", INK_SUB)
	_page_merchants.add_child(wealth_basis_lbl)


func _make_inset_body(card: UIPaperGridFrame) -> VBoxContainer:
	var mc := MarginContainer.new()
	mc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mc.add_theme_constant_override("margin_left", TABLE_CARD_PAD_SIDE_PX)
	mc.add_theme_constant_override("margin_right", TABLE_CARD_PAD_SIDE_PX)
	card.body_container().add_child(mc)
	var inner := VBoxContainer.new()
	inner.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mc.add_child(inner)
	return inner


func _make_pad(h_px: int) -> Control:
	var pad := Control.new()
	pad.custom_minimum_size = Vector2(0.0, float(h_px))
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return pad


func _add_header_gutter(hdr_panel: PanelContainer) -> void:
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(float(RANK_SCROLL_GUTTER_PX), 0.0)
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	(hdr_panel.get_child(0) as HBoxContainer).add_child(spacer)


func _set_row_kind(entry: Dictionary, kind: String) -> void:
	if String(entry["kind"]) == kind:
		return
	entry["kind"] = kind
	(entry["panel"] as PanelContainer).add_theme_stylebox_override("panel", _make_row_bg_style(kind))


func _set_signed_cell(lbl: Label, raw_val: int, txt: String) -> void:
	lbl.text = txt
	lbl.add_theme_color_override("font_color", _profit_color(raw_val))


func _build_net_worth_tooltip(liq_raw: int, cip_raw: int, fix_raw: int, total_raw: int) -> String:
	return "總身家組成明細\n流動資產：%s 兩\n在建與預付：%s 兩\n船隊與實業固定資產：%s 兩\n總身家合計：%s 兩" % [
		_session.format_money_raw(liq_raw, MONEY_DECIMALS),
		_session.format_money_raw(cip_raw, MONEY_DECIMALS),
		_session.format_money_raw(fix_raw, MONEY_DECIMALS),
		_session.format_money_raw(total_raw, MONEY_DECIMALS),
	]


func _render_merchants_page() -> void:
	if _session == null or _page_merchants == null:
		return
	_refresh_sort_bar_arrows(_merchant_sort_bar, MERCHANT_SORT_LABELS, MERCHANT_SORT_IDS, _merchant_sort_key)
	var data: Dictionary = _session.build_merchant_ranking_data(_merchant_period_id, _merchant_sort_key)
	var rows: Array = data.get("rows", [])
	_merchant_rank_lbl.text = String(data.get("rank_text", ""))
	_merchant_note_lbl.text = String(data.get("period_note", ""))
	_merchant_note_lbl.visible = true
	for i in range(_merchant_rows.size()):
		var ent: Dictionary = _merchant_rows[i]
		var panel: PanelContainer = ent["panel"]
		if i >= rows.size():
			panel.visible = false
			continue
		var rd: Dictionary = rows[i]
		panel.visible = true
		var is_p: bool = bool(rd["is_player"])
		_set_row_kind(ent, "player" if is_p else ("alt" if i % 2 == 1 else "row"))
		var cells: Array = ent["cells"]
		var wealth_raw: int = int(rd.get("wealth_raw", 0))
		var has_bd: bool = (
			rd.has("wealth_liquid_raw")
			or rd.has("wealth_cip_raw")
			or rd.has("wealth_fixed_raw")
		)
		var liq_raw: int = int(rd.get("wealth_liquid_raw", wealth_raw if not has_bd else 0))
		var cip_raw: int = int(rd.get("wealth_cip_raw", 0))
		var fix_raw: int = int(rd.get("wealth_fixed_raw", 0))
		var wealth_cell: Label = cells[4] as Label
		(cells[0] as Label).text = str(int(rd["rank"]))
		(cells[1] as Label).text = ("【本號】" + String(rd["name_zh"])) if is_p else String(rd["name_zh"])
		(cells[2] as Label).text = String(rd.get("home_port_zh", GameSession.NO_VALUE_DASH))
		(cells[3] as Label).text = String(rd.get("circle_zh", GameSession.NO_VALUE_DASH))
		wealth_cell.text = String(rd.get("wealth_text", _session.format_money_raw(wealth_raw, MONEY_DECIMALS)))
		wealth_cell.mouse_filter = Control.MOUSE_FILTER_PASS
		wealth_cell.tooltip_text = _build_net_worth_tooltip(liq_raw, cip_raw, fix_raw, wealth_raw)
		(cells[5] as Label).text = String(rd["revenue_text"])
		_set_signed_cell(cells[6] as Label, int(rd["net_raw"]), String(rd["net_text"]))
		(cells[7] as Label).text = String(rd.get("ship_count_text", str(int(rd.get("ships", 0)))))
		(cells[8] as Label).text = String(rd.get("capacity_text", str(int(rd.get("capacity", 0)))))
		(cells[9] as Label).text = str(int(rd.get("warehouses", 0)))
		(cells[10] as Label).text = str(int(rd.get("workshops", 0)))
		(cells[11] as Label).text = str(int(rd.get("housings", 0)))
		(cells[12] as Label).text = String(rd["title_text"])
		(panel as Control).tooltip_text = "%s　母港 %s" % [String(rd["name_zh"]), String(rd.get("home_port_zh", GameSession.NO_VALUE_DASH))]
	_rendered_counts["merchant_rows"] = rows.size()
	if _merchant_kpi_cards.size() >= 4:
		var leader_rd: Dictionary = {}
		var player_rd: Dictionary = {}
		var total_net_raw: int = 0
		var peer_cnt: int = 0
		var peer_ships: int = 0
		var peer_cap: int = 0
		var peer_props: int = 0
		for rv in rows:
			var r_d: Dictionary = rv as Dictionary
			if leader_rd.is_empty() or int(r_d.get("wealth_raw", 0)) > int(leader_rd.get("wealth_raw", 0)):
				leader_rd = r_d
			if bool(r_d.get("is_player", false)):
				player_rd = r_d
			else:
				peer_cnt += 1
				total_net_raw += int(r_d.get("net_raw", 0))
				peer_ships += int(r_d.get("ships", 0))
				peer_cap += int(r_d.get("capacity", 0))
				peer_props += int(r_d.get("warehouses", 0)) + int(r_d.get("workshops", 0)) + int(r_d.get("housings", 0))
		var c0: Dictionary = _merchant_kpi_cards[0] as Dictionary
		if not leader_rd.is_empty():
			(c0["val"] as Label).text = String(leader_rd.get("name_zh", GameSession.NO_VALUE_DASH))
			(c0["sub"] as Label).text = "總身家 %s 兩" % _session.format_money_raw(int(leader_rd.get("wealth_raw", 0)), MONEY_DECIMALS)
		else:
			(c0["val"] as Label).text = GameSession.NO_VALUE_DASH
			(c0["sub"] as Label).text = ""
		var c1: Dictionary = _merchant_kpi_cards[1] as Dictionary
		if not leader_rd.is_empty() and not player_rd.is_empty():
			var gap_raw: int = int(player_rd.get("wealth_raw", 0)) - int(leader_rd.get("wealth_raw", 0))
			if bool(player_rd.get("is_player", false)) and String(player_rd.get("name_zh", "")) == String(leader_rd.get("name_zh", "")) and gap_raw == 0:
				(c1["val"] as Label).text = "本號暫居榜首"
				(c1["val"] as Label).add_theme_color_override("font_color", INK_PROFIT)
				(c1["sub"] as Label).text = "共 %d 家同業競逐" % rows.size()
			else:
				(c1["val"] as Label).text = "%s 兩" % _session.format_signed_money_raw(gap_raw, MONEY_DECIMALS)
				(c1["val"] as Label).add_theme_color_override("font_color", INK_LOSS if gap_raw < 0 else INK_PROFIT)
				(c1["sub"] as Label).text = "本號現居第 %d 名" % int(player_rd.get("rank", 0))
		else:
			(c1["val"] as Label).text = GameSession.NO_VALUE_DASH
			(c1["sub"] as Label).text = ""
		var c2: Dictionary = _merchant_kpi_cards[2] as Dictionary
		if peer_cnt > 0 and not player_rd.is_empty():
			var p_net_raw: int = int(player_rd.get("net_raw", 0))
			var avg_net_raw: int = total_net_raw / peer_cnt
			(c2["val"] as Label).text = "%s 兩" % _session.format_signed_money_raw(p_net_raw, MONEY_DECIMALS)
			(c2["val"] as Label).add_theme_color_override("font_color", INK_PROFIT if p_net_raw > 0 else (INK_LOSS if p_net_raw < 0 else INK_DARK))
			(c2["sub"] as Label).text = "同業均值 %s 兩" % _session.format_signed_money_raw(avg_net_raw, MONEY_DECIMALS)
		else:
			(c2["val"] as Label).text = GameSession.NO_VALUE_DASH
			(c2["sub"] as Label).text = ""
		var c3: Dictionary = _merchant_kpi_cards[3] as Dictionary
		if peer_cnt > 0:
			var avg_sh: int = peer_ships / peer_cnt
			var avg_cap: int = peer_cap / peer_cnt
			var avg_pr: int = peer_props / peer_cnt
			(c3["val"] as Label).text = "%d 艘、%d 格" % [avg_sh, avg_cap]
			(c3["sub"] as Label).text = "同業平均實業 %d 處" % avg_pr
		else:
			(c3["val"] as Label).text = GameSession.NO_VALUE_DASH
			(c3["sub"] as Label).text = ""


func get_merchant_page() -> VBoxContainer:
	return _page_merchants


func get_gazette_page() -> VBoxContainer:
	return _page_gazette


func set_merchant_period(period_id: String) -> void:
	_merchant_period_id = period_id
	var idx: int = MERCHANT_PERIOD_IDS.find(period_id)
	if idx >= 0 and _merchant_period_bar != null:
		_merchant_period_bar.set_active_index(idx, false)
	if visible and _active_tab == TAB_MERCHANTS:
		_render_merchants_page()


func set_merchant_sort(sort_key: String) -> void:
	_merchant_sort_key = sort_key
	var idx: int = MERCHANT_SORT_IDS.find(sort_key)
	if idx >= 0 and _merchant_sort_bar != null:
		_merchant_sort_bar.set_active_index(idx, false)
	if visible and _active_tab == TAB_MERCHANTS:
		_render_merchants_page()


func set_gazette_sort(sort_key: String) -> void:
	_gazette_sort_key = sort_key
	var idx: int = GAZETTE_SORT_IDS.find(sort_key)
	if idx >= 0 and _gazette_sort_bar != null:
		_gazette_sort_bar.set_active_index(idx, false)
	if visible and _active_tab == TAB_GAZETTE:
		_render_gazette_page()


func _build_page_gazette(parent: Control) -> void:
	_page_gazette = VBoxContainer.new()
	_page_gazette.name = "PageGazette"
	_page_gazette.visible = false
	_page_gazette.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_gazette.add_theme_constant_override("separation", 6)
	parent.add_child(_page_gazette)

	var tools_row := HBoxContainer.new()
	tools_row.add_theme_constant_override("separation", 8)
	_page_gazette.add_child(tools_row)
	_make_prefix_label(tools_row, "排序：")
	_gazette_sort_bar = _make_sort_bar(tools_row, "GazetteSortBar", GAZETTE_SORT_LABELS, GAZETTE_SORT_IDS, func(i: int) -> void:
		_gazette_sort_key = String(GAZETTE_SORT_IDS[i])
		_render_gazette_page())
	_refresh_sort_bar_arrows(_gazette_sort_bar, GAZETTE_SORT_LABELS, GAZETTE_SORT_IDS, _gazette_sort_key)

	_gazette_note_lbl = Label.new()
	_gazette_note_lbl.name = "GazetteFogNote"
	_gazette_note_lbl.custom_minimum_size = Vector2(0.0, 18.0)
	_gazette_note_lbl.text = "有駐船或設棧之港為即時情報；曾造訪或郵袋傳回者為舊情報；未探明港僅載地理水文。點港名可回大海圖定位。"
	_gazette_note_lbl.add_theme_font_size_override("font_size", 12)
	_gazette_note_lbl.add_theme_color_override("font_color", INK_SUB)
	_page_gazette.add_child(_gazette_note_lbl)

	var card := UIPaperGridFrame.new()
	card.setup(_assets, _themes)
	card.name = "GazettePaperFrame"
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_gazette.add_child(card)
	var body: VBoxContainer = _make_inset_body(card)
	body.add_child(_make_pad(TABLE_CARD_PAD_TOP_PX))
	var head_holder := VBoxContainer.new()
	body.add_child(head_holder)
	var hdr_panel_GazetteHeaderRow: PanelContainer = _add_table_row(head_holder, _header_cells(GAZETTE_COLUMNS), "header", 30.0)
	hdr_panel_GazetteHeaderRow.name = "GazetteHeaderRow"
	(hdr_panel_GazetteHeaderRow.get_child(0) as HBoxContainer).add_theme_constant_override("separation", 10)
	_add_header_gutter(hdr_panel_GazetteHeaderRow)
	var rows_box: VBoxContainer = _make_rank_scroll(body, "GazetteRowsScroll")
	body.add_child(_make_pad(TABLE_CARD_PAD_BOTTOM_PX))
	for r in range(GAZETTE_ROW_COUNT_HINT):
		var cells: Array = []
		for ci in range(GAZETTE_COLUMNS.size()):
			var c: Array = GAZETTE_COLUMNS[ci]
			if ci == GAZETTE_NAME_COL:
				var btn := Button.new()
				btn.flat = true
				btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
				btn.custom_minimum_size = Vector2(float(c[1]), 24.0)
				btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				btn.size_flags_stretch_ratio = float(c[1])
				btn.clip_text = true
				btn.add_theme_font_override("font", _themes.bold_font())
				btn.add_theme_font_size_override("font_size", INTERACTIVE_FONT_MIN_PX)
				btn.add_theme_color_override("font_color", INK_BRONZE)
				btn.add_theme_color_override("font_hover_color", INK_LOSS)
				btn.set_meta("city_id", "")
				btn.pressed.connect(_on_gazette_port_pressed.bind(btn))
				cells.append(btn)
			elif ci == GAZETTE_SPEC_COL:
				var spec_box := HBoxContainer.new()
				spec_box.custom_minimum_size = Vector2(float(c[1]), GAZETTE_SPEC_ICON_PX)
				spec_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				spec_box.size_flags_stretch_ratio = float(c[1])
				spec_box.alignment = BoxContainer.ALIGNMENT_BEGIN
				spec_box.add_theme_constant_override("separation", 4)
				spec_box.mouse_filter = Control.MOUSE_FILTER_PASS
				cells.append(spec_box)
			else:
				cells.append(_make_cell("", int(c[1]), bool(c[2])))
		var panel: PanelContainer = _add_table_row(rows_box, cells, "row", PLAYER_ROW_H)
		panel.name = "GazetteRow_%d" % r
		(panel.get_child(0) as HBoxContainer).add_theme_constant_override("separation", 10)
		panel.visible = false
		_gazette_rows.append({"panel": panel, "cells": cells, "kind": "row"})


const GAZETTE_ROW_COUNT_HINT: int = 18


func _on_gazette_port_pressed(btn: Button) -> void:
	var cid: String = String(btn.get_meta("city_id", ""))
	if cid.is_empty():
		return
	close_modal()
	port_focus_requested.emit(cid)


func _render_gazette_page() -> void:
	if _session == null or _page_gazette == null:
		return
	_refresh_sort_bar_arrows(_gazette_sort_bar, GAZETTE_SORT_LABELS, GAZETTE_SORT_IDS, _gazette_sort_key)
	var data: Dictionary = _session.build_port_gazetteer_data(_gazette_sort_key)
	var rows: Array = data.get("rows", [])
	for i in range(_gazette_rows.size()):
		var ent: Dictionary = _gazette_rows[i]
		var panel: PanelContainer = ent["panel"]
		if i >= rows.size():
			panel.visible = false
			continue
		var rd: Dictionary = rows[i]
		panel.visible = true
		_set_row_kind(ent, "alt" if i % 2 == 1 else "row")
		var cells: Array = ent["cells"]
		var nm: Button = cells[0] as Button
		nm.set_meta("city_id", String(rd["city_id"]))
		nm.text = String(rd["name_zh"])
		nm.tooltip_text = "前往大海圖定位 %s" % String(rd["name_zh"])
		(cells[1] as Label).text = String(rd["circle_zh"])
		var known: bool = int(rd["tier"]) != GameSession.VISIBILITY_TIER_UNKNOWN
		(cells[2] as Label).text = String(rd["pop_text"])
		var pcs: Array = rd["pop_classes"]
		for k in range(4):
			(cells[3 + k] as Label).text = str(int(pcs[k])) if int(pcs[k]) >= 0 else GameSession.NO_VALUE_DASH
		var spec_box: HBoxContainer = cells[GAZETTE_SPEC_COL] as HBoxContainer
		var spec_tip: String = "本港特產：%s" % String(rd["specialty_text"])
		spec_box.tooltip_text = spec_tip
		_populate_spec_icons(spec_box, rd.get("specialty_goods", []) as Array, spec_tip)
		(cells[8] as Label).text = String(rd.get("depth_short", rd.get("depth_zh", "")))
		(cells[9] as Label).text = String(rd.get("shipyard_short", GameSession.UNKNOWN_PORT_LABEL))
		(cells[10] as Label).text = String(rd["tax_text"])
		var marks: PackedStringArray = PackedStringArray()
		if bool(rd["has_warehouse"]):
			marks.append("商棧")
		if bool(rd["has_workshop"]):
			marks.append("工坊")
		if bool(rd["has_housing"]):
			marks.append("民居")
		(cells[11] as Label).text = "、".join(marks) if not marks.is_empty() else GameSession.NO_VALUE_DASH
		(cells[12] as Label).text = String(rd["age_text"])
		(cells[12] as Label).add_theme_color_override("font_color", INK_DARK if known else INK_SUB)
	_rendered_counts["gazette_rows"] = rows.size()


func _populate_spec_icons(box: HBoxContainer, spec_goods: Array, full_tip: String) -> void:
	while box.get_child_count() < spec_goods.size():
		var ic := TextureRect.new()
		ic.custom_minimum_size = Vector2(GAZETTE_SPEC_ICON_PX, GAZETTE_SPEC_ICON_PX)
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ic.mouse_filter = Control.MOUSE_FILTER_PASS
		ic.add_to_group("ui_decorative")
		box.add_child(ic)
	for idx in range(box.get_child_count()):
		var ic_n: TextureRect = box.get_child(idx) as TextureRect
		if idx >= spec_goods.size():
			ic_n.visible = false
			continue
		var sg: Dictionary = spec_goods[idx] as Dictionary
		var gid: String = String(sg.get("good_id", ""))
		ic_n.visible = true
		ic_n.texture = _assets.get_good_texture(gid)
		ic_n.tooltip_text = full_tip


func get_frame_panel() -> PanelContainer:
	return _frame_panel

