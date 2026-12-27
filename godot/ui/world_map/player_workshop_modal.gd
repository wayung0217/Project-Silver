extends Control
## G8C 批次二「9. 本號工坊實業彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 換裝 UI_Panel_Drawer_Main、UIPlaqueHeader（古銅關閉方扣，零括號熱鍵）、UIInkDivider、
##    UIPaperGridFrame（素雅宣紙朱絲框）、UIPhysicalBar、UIIncomeStatement、UISealBadge 與 UIMotion；
## 2. 移除 HiringRingView 圓環、單字印章、｜ 管線與底部「就緒」廢字，保留覆寫檢視與全部 get_controls()；
## 3. 完整保留 M7-3 跨 Tick 按鈕原地池化（build/capacity/mothball/supply_wh/supply_fleet 與 OptionButton 安全更新）。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(city_id: String)
signal city_build_requested(city_id: String, kind: String, sub_id: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UIIncomeStatement = preload("res://ui/components/ui_income_statement.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")

const FRAME_MARGIN_PX: int = 36
const CARD_BAMBOO_TINT: Color = Color(0.95, 0.93, 0.89, 1.0)
const INK_DARK: Color = Color("#2B2623")
const INK_SUB: Color = Color("#5C4938")
const INK_PROFIT: Color = Color("#26593C")
const INK_LOSS: Color = Color("#8E261E")
const INK_BRONZE: Color = Color("#6E5229")

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _workshops_override: Variant = null
var _selected_fleet_id: String = ""
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _count_lbl: Label = null
var _hire_bar: UIPhysicalBar = null
var _hire_status_lbl: Label = null
var _opex_margin_lbl: Label = null

var _no_wh_banner: PanelContainer = null
var _btn_go_wh: Button = null
var _tab_bar: UITabBar = null
var _active_tab_idx: int = 0
var _body_split: HBoxContainer = null
var _acq_panel: UIPaperGridFrame = null
var _acq_scroll: ScrollContainer = null
var _acq_vbox: VBoxContainer = null
var _acq_empty_lbl: Label = null
var _acq_row_keys: Array = []
var _acq_row_cache: Dictionary = {}
var _acq_buttons: Dictionary = {}

var _buildable_vbox: VBoxContainer = null
var _build_buttons: Dictionary = {}
var _buildable_keys: Array = []
var _buildable_cards: Dictionary = {}
var _opt_supply_fleet: OptionButton = null
var _fleet_hint_lbl: Label = null
var _sites_vbox: VBoxContainer = null
var _supply_wh_buttons: Dictionary = {}
var _supply_fleet_buttons: Dictionary = {}
var _sites_keys: Array = []
var _site_cards: Dictionary = {}

var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _empty_tier_ref_box: HBoxContainer = null
var _empty_tier_rows: Array = []
var _populated_scroll: ScrollContainer = null
var _cards_vbox: VBoxContainer = null
var _capacity_buttons: Dictionary = {}
var _mothball_buttons: Dictionary = {}
var _group_keys: Array = []
var _group_cards: Dictionary = {}
var _last_was_override: bool = false
var _status_lbl: Label = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "PlayerWorkshopBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.player_workshop_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "PlayerWorkshopModalFrame"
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

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "PlayerWorkshopRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 5)
	_frame_panel.add_child(_root_vbox)

	# 置頂烏木嵌銅標題木匾（含古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "本號工坊實業", "自有工坊 0 間 · 在建 0 處", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "PlayerWorkshopTitle"
	_count_lbl = _plaque.get_subtitle_label()
	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnClosePlayerWorkshop"
		btn_close.tooltip_text = "關閉（Esc）"

	# KPI 微凹徽章列（已移除頂欄重複庫銀）
	var kpi_row := HBoxContainer.new()
	kpi_row.add_theme_constant_override("separation", 10)
	_root_vbox.add_child(kpi_row)

	var hire_card := PanelContainer.new()
	hire_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hire_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
	kpi_row.add_child(hire_card)
	var hire_hb := HBoxContainer.new()
	hire_hb.add_theme_constant_override("separation", 10)
	hire_card.add_child(hire_hb)
	var hire_cap := Label.new()
	hire_cap.text = "匠人聘僱"
	hire_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hire_cap.add_theme_font_size_override("font_size", 13)
	hire_cap.add_theme_color_override("font_color", INK_SUB)
	hire_hb.add_child(hire_cap)
	_hire_bar = UIPhysicalBar.new()
	_hire_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hire_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_hire_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "", "匠人聘僱達成率", 16, false, 0)
	hire_hb.add_child(_hire_bar)
	_hire_status_lbl = Label.new()
	_hire_status_lbl.text = "0 / 0 人"
	_hire_status_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hire_status_lbl.add_theme_font_size_override("font_size", 14)
	_hire_status_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_hire_status_lbl)
	hire_hb.add_child(_hire_status_lbl)

	_opex_margin_lbl = _make_kpi_pill(kpi_row, "日支出與預估毛利", "0.00 兩/日 · 0.00 兩/日", INK_DARK, 1.10)

	# 尚未設商棧引導列
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "WorkshopNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 2, CARD_BAMBOO_TINT))
	_root_vbox.add_child(_no_wh_banner)

	var nwh_hb := HBoxContainer.new()
	nwh_hb.add_theme_constant_override("separation", 12)
	_no_wh_banner.add_child(nwh_hb)

	var nwh_lbl := Label.new()
	nwh_lbl.text = "須先於本港設立本號商棧方可開辦特產工坊"
	nwh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nwh_lbl.add_theme_font_override("font", _tb.bold_font())
	nwh_lbl.add_theme_font_size_override("font_size", 14)
	nwh_lbl.add_theme_color_override("font_color", INK_LOSS)
	nwh_hb.add_child(nwh_lbl)

	_btn_go_wh = Button.new()
	_btn_go_wh.name = "BtnGoEstablishWarehouseWorkshop"
	_btn_go_wh.text = "前往商棧開立"
	_btn_go_wh.custom_minimum_size = Vector2(138.0, 26.0)
	_tb.style_compact_primary_button(_btn_go_wh, [12, 2])
	UIMotion.attach_button_feedback(_btn_go_wh)
	_btn_go_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	nwh_hb.add_child(_btn_go_wh)

	_tab_bar = UITabBar.new()
	_tab_bar.name = "WorkshopModalTabBar"
	_tab_bar.setup(_assets, _tb, [
		{"id": "owned", "label": "本號工坊營運"},
		{"id": "acquire", "label": "港內可併購工坊"},
	], 0, true, 30, 15)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: switch_tab(idx))
	_root_vbox.add_child(_tab_bar)

	# 主體雙欄：左欄（特產白名單建廠 ＋ 在建工地直投）｜右欄（群組營運與六檔調產）
	var body_split := HBoxContainer.new()
	_body_split = body_split
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(body_split)

	_acq_panel = UIPaperGridFrame.new()
	_acq_panel.name = "WorkshopAcquisitionPanel"
	_acq_panel.visible = false
	_acq_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_acq_panel.setup(_assets, _tb, [])
	_root_vbox.add_child(_acq_panel)
	var acq_body: VBoxContainer = _acq_panel.body_container()
	acq_body.add_theme_constant_override("separation", 8)
	var acq_hdr := Label.new()
	acq_hdr.text = "港內可併購工坊清單（不良地價抄底與公產優先）"
	acq_hdr.add_theme_font_override("font", _tb.bold_font())
	acq_hdr.add_theme_font_size_override("font_size", 14)
	acq_hdr.add_theme_color_override("font_color", INK_DARK)
	acq_body.add_child(acq_hdr)
	var acq_div := UIInkDivider.new()
	acq_div.setup(_assets, 8, 1)
	acq_body.add_child(acq_div)
	_acq_empty_lbl = Label.new()
	_acq_empty_lbl.name = "WorkshopAcqEmptyLabel"
	_acq_empty_lbl.text = "目前本港無可顯示之外港非本號工坊（須先有駐船或商棧）"
	_acq_empty_lbl.visible = false
	_acq_empty_lbl.add_theme_font_size_override("font_size", 14)
	_acq_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	acq_body.add_child(_acq_empty_lbl)
	_acq_scroll = ScrollContainer.new()
	_acq_scroll.name = "WorkshopAcqScroll"
	_acq_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_acq_scroll.clip_contents = true
	_acq_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	acq_body.add_child(_acq_scroll)
	_acq_vbox = VBoxContainer.new()
	_acq_vbox.name = "WorkshopAcqVBox"
	_acq_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_vbox.add_theme_constant_override("separation", 6)
	_tb.wrap_scroll_content(_acq_scroll, _acq_vbox, 14)

	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.06
	left_col.add_theme_constant_override("separation", 6)
	body_split.add_child(left_col)

	# 左上：特產工坊立項朱絲框
	var bld_frame := UIPaperGridFrame.new()
	bld_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bld_frame.size_flags_stretch_ratio = 1.52
	bld_frame.setup(_assets, _tb, [])
	left_col.add_child(bld_frame)
	var bld_vb: VBoxContainer = bld_frame.body_container()
	bld_vb.add_theme_constant_override("separation", 4)

	var bld_hdr := Label.new()
	bld_hdr.text = "本港特產工坊立項"
	bld_hdr.add_theme_font_override("font", _tb.bold_font())
	bld_hdr.add_theme_font_size_override("font_size", 14)
	bld_hdr.add_theme_color_override("font_color", INK_DARK)
	bld_vb.add_child(bld_hdr)

	var bld_div := UIInkDivider.new()
	bld_div.setup(_assets, 4, 1)
	bld_vb.add_child(bld_div)

	var bld_scroll := ScrollContainer.new()
	bld_scroll.name = "WorkshopBuildableScroll"
	bld_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bld_scroll.clip_contents = true
	bld_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	bld_vb.add_child(bld_scroll)

	_buildable_vbox = VBoxContainer.new()
	_buildable_vbox.name = "WorkshopBuildableVBox"
	_buildable_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_buildable_vbox.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(bld_scroll, _buildable_vbox, 14)

	# 左下：在建工坊工地朱絲框
	var sites_frame := UIPaperGridFrame.new()
	sites_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sites_frame.size_flags_stretch_ratio = 1.00
	sites_frame.setup(_assets, _tb, [])
	left_col.add_child(sites_frame)
	var s_vb: VBoxContainer = sites_frame.body_container()
	s_vb.add_theme_constant_override("separation", 4)

	var s_hdr := Label.new()
	s_hdr.text = "本港在建工坊工地"
	s_hdr.add_theme_font_override("font", _tb.bold_font())
	s_hdr.add_theme_font_size_override("font_size", 14)
	s_hdr.add_theme_color_override("font_color", INK_DARK)
	s_vb.add_child(s_hdr)

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	s_vb.add_child(fl_row)

	var fl_cap := Label.new()
	fl_cap.text = "投料船隊"
	fl_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fl_cap.add_theme_font_size_override("font_size", 13)
	fl_cap.add_theme_color_override("font_color", INK_SUB)
	fl_row.add_child(fl_cap)

	_opt_supply_fleet = OptionButton.new()
	_opt_supply_fleet.name = "OptWorkshopSupplyFleet"
	_opt_supply_fleet.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_supply_fleet.custom_minimum_size = Vector2(0.0, 32.0)
	_opt_supply_fleet.item_selected.connect(_on_supply_fleet_selected)
	fl_row.add_child(_opt_supply_fleet)

	_fleet_hint_lbl = Label.new()
	_fleet_hint_lbl.visible = false
	_fleet_hint_lbl.text = ""
	_fleet_hint_lbl.add_theme_font_size_override("font_size", 12)
	_fleet_hint_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_fleet_hint_lbl)
	s_vb.add_child(_fleet_hint_lbl)

	var sites_scroll := ScrollContainer.new()
	sites_scroll.name = "WorkshopSitesScroll"
	sites_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sites_scroll.clip_contents = true
	sites_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	s_vb.add_child(sites_scroll)

	_sites_vbox = VBoxContainer.new()
	_sites_vbox.name = "WorkshopSitesVBox"
	_sites_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sites_vbox.add_theme_constant_override("separation", 6)
	_tb.wrap_scroll_content(sites_scroll, _sites_vbox, 14)

	# 右欄：自有工坊營運與六檔調產朱絲框
	var right_frame := UIPaperGridFrame.new()
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 1.10
	right_frame.setup(_assets, _tb, [])
	body_split.add_child(right_frame)
	var right_vb: VBoxContainer = right_frame.body_container()
	right_vb.add_theme_constant_override("separation", 8)

	var r_hdr := Label.new()
	r_hdr.text = "自有工坊營運與六檔產能調節"
	r_hdr.add_theme_font_override("font", _tb.bold_font())
	r_hdr.add_theme_font_size_override("font_size", 14)
	r_hdr.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(r_hdr)

	var r_div := UIInkDivider.new()
	r_div.setup(_assets, 8, 1)
	right_vb.add_child(r_div)

	_empty_container = VBoxContainer.new()
	_empty_container.name = "WorkshopEmptyStateContainer"
	_empty_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_container.add_theme_constant_override("separation", 12)
	right_vb.add_child(_empty_container)

	var plaque := PanelContainer.new()
	plaque.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(14, 14, CARD_BAMBOO_TINT))
	_empty_container.add_child(plaque)
	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本號於本港尚無已落成工坊，可於左側特產名錄立項建廠"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.custom_minimum_size = Vector2(360.0, 0.0)
	_empty_plaque_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 14)
	_empty_plaque_lbl.add_theme_color_override("font_color", INK_SUB)
	plaque.add_child(_empty_plaque_lbl)

	var tier_hdr := Label.new()
	tier_hdr.text = "三階工坊定額地租參考（封存停工亦照繳）"
	tier_hdr.add_theme_font_override("font", _tb.bold_font())
	tier_hdr.add_theme_font_size_override("font_size", 13)
	tier_hdr.add_theme_color_override("font_color", INK_LOSS)
	_empty_container.add_child(tier_hdr)

	_empty_tier_ref_box = HBoxContainer.new()
	_empty_tier_ref_box.add_theme_constant_override("separation", 10)
	_empty_container.add_child(_empty_tier_ref_box)

	_populated_scroll = ScrollContainer.new()
	_populated_scroll.name = "WorkshopPopulatedScroll"
	_populated_scroll.visible = false
	_populated_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_populated_scroll.clip_contents = true
	_populated_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(_populated_scroll)

	_cards_vbox = VBoxContainer.new()
	_cards_vbox.name = "WorkshopCardsVBox"
	_cards_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cards_vbox.add_theme_constant_override("separation", 10)
	_tb.wrap_scroll_content(_populated_scroll, _cards_vbox, 14)

	# 底部動態訊息列（初始留空，不印「就緒」）
	_status_lbl = Label.new()
	_status_lbl.name = "WorkshopStatusLabel"
	_status_lbl.text = ""
	_status_lbl.custom_minimum_size = Vector2(0.0, 20.0)
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _make_kpi_pill(parent: HBoxContainer, cap_txt: String, init_val: String, val_col: Color, stretch: float) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_stretch_ratio = stretch
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	card.add_child(hb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	hb.add_child(cap)
	var val := Label.new()
	val.text = init_val
	val.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	hb.add_child(val)
	return val


func _make_row_style(row_idx: int, highlight: bool = false, pad_h: int = 10, pad_v: int = 7) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if highlight:
		sb.bg_color = Color(0.612, 0.478, 0.267, 0.14)
		sb.border_color = Color(0.612, 0.478, 0.267, 0.60)
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif (row_idx % 2) == 1:
		sb.bg_color = Color(0.55, 0.42, 0.24, 0.12)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.35)
		sb.border_width_bottom = 1
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.35)
		sb.border_width_bottom = 1
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func open_modal(city_id: String, workshops_override: Variant = null) -> void:
	_city_id = city_id
	_workshops_override = workshops_override
	visible = true
	refresh()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		_workshops_override = null
		modal_closed.emit()
	, UIMotion.is_instant())


func sync_selected_fleet(fleet_id: String) -> void:
	_selected_fleet_id = fleet_id
	if visible:
		refresh()


func _on_supply_fleet_selected(idx: int) -> void:
	if _opt_supply_fleet == null or idx < 0:
		return
	_selected_fleet_id = String(_opt_supply_fleet.get_item_metadata(idx))
	if visible:
		_render_construction_sites()


func execute_build_workshop(good_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_build_player_workshop(_city_id, good_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已立項建廠"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_m: String = String(res.get("message", res.get("error", "立項建廠失敗")))
		_set_status(err_m, false)
	return res


func execute_supply_site(site_id: String, from_fleet: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_supply_construction_site(
		_city_id, site_id, from_fleet, _selected_fleet_id if from_fleet else ""
	)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Cargo_Transfer")
		var msg: String = String(res.get("message", "投料完成"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_m: String = String(res.get("message", res.get("error", "投料失敗")))
		_set_status(err_m, false)
	return res


func execute_set_capacity(good_id: String, pct: int) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_set_player_workshop_capacity(_city_id, good_id, pct)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "產能已調整"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "調產失敗")))
		_set_status(err_m, false)
	return res


func execute_toggle_mothball(good_id: String, mothball: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_toggle_player_workshop_mothball(_city_id, good_id, mothball)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "狀態已更新"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "切換失敗")))
		_set_status(err_m, false)
	return res


func _set_status(msg: String, ok_tone: bool) -> void:
	if _status_lbl == null:
		return
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override("font_color", INK_PROFIT if ok_tone else INK_LOSS)


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_player_workshop_data(_city_id, _workshops_override)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var city_zh: String = String(d.get("name_zh", _city_id))
	var cnt: int = int(d.get("owned_count", 0))
	var bld_cnt: int = int(d.get("building_count", 0))
	_title_lbl.text = "%s · 本號工坊實業" % city_zh
	_count_lbl.text = "自有工坊 %d 間 · 在建 %d 處" % [cnt, bld_cnt]

	var act_w: int = int(d.get("total_active_workers", 0))
	var eff_w: int = int(d.get("total_effective_max_workers", 0))
	var hire_bp: int = clampi(int(d.get("hire_ratio_bp", 0)), 0, 10000)
	var hire_pct: int = int(round(float(hire_bp) / 100.0))
	_hire_bar.set_value(hire_pct, "", "匠人聘僱達成率 %d%%" % hire_pct)
	_hire_status_lbl.text = "%d / %d 人（%s）" % [act_w, eff_w, String(d.get("hire_summary_text", ""))]
	_opex_margin_lbl.text = "支出 %s · 毛利 %s" % [String(d.get("total_daily_cost_text", "0.00 兩/日")), String(d.get("total_est_margin_text", "0.00 兩/日"))]

	var has_wh: bool = bool(d.get("has_warehouse", false))
	_no_wh_banner.visible = not has_wh

	_render_buildable_workshops()
	_render_construction_sites()

	if cnt == 0:
		_empty_container.visible = true
		_populated_scroll.visible = false
		_render_empty_state()
	else:
		_empty_container.visible = false
		_populated_scroll.visible = true
		_render_populated_state()
	if _active_tab_idx == 1:
		_render_acquisition_tab()


func _render_buildable_workshops() -> void:
	var opts: Array = _last_data.get("buildable_workshops", []) as Array
	var new_keys: Array = []
	for o_v in opts:
		new_keys.append(String((o_v as Dictionary)["output_good_id"]))

	if new_keys.is_empty():
		if not _buildable_keys.is_empty() or _buildable_vbox.get_child_count() == 0:
			_clear_children(_buildable_vbox)
			_build_buttons.clear()
			_buildable_cards.clear()
			_buildable_keys = []
			var none_l := Label.new()
			none_l.text = "本港尚無標註特產可供建廠"
			none_l.add_theme_font_size_override("font_size", 13)
			none_l.add_theme_color_override("font_color", INK_SUB)
			_buildable_vbox.add_child(none_l)
		return

	if new_keys != _buildable_keys or _buildable_cards.is_empty():
		_clear_children(_buildable_vbox)
		_build_buttons.clear()
		_buildable_cards.clear()
		_buildable_keys = new_keys.duplicate()
		for i in range(opts.size()):
			var o: Dictionary = opts[i]
			var gid: String = String(o["output_good_id"])

			var card := PanelContainer.new()
			card.name = "BuildableWorkshopCard_%s" % gid
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 4, CARD_BAMBOO_TINT))
			_buildable_vbox.add_child(card)

			var card_vb := VBoxContainer.new()
			card_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card_vb.add_theme_constant_override("separation", 4)
			card.add_child(card_vb)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 8)
			card_vb.add_child(hb)

			var islot := PanelContainer.new()
			islot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(3, 3, CARD_BAMBOO_TINT))
			islot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hb.add_child(islot)
			var ico := TextureRect.new()
			ico.texture = _assets.get_good_texture(gid)
			ico.custom_minimum_size = Vector2(26.0, 26.0)
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			ico.add_to_group("ui_decorative")
			islot.add_child(ico)

			var vb := VBoxContainer.new()
			vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			vb.add_theme_constant_override("separation", 1)
			hb.add_child(vb)

			var r1 := Label.new()
			r1.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			r1.add_theme_font_override("font", _tb.bold_font())
			r1.add_theme_font_size_override("font_size", 13)
			r1.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(r1)
			vb.add_child(r1)

			var r2 := Label.new()
			r2.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			r2.add_theme_font_size_override("font_size", 12)
			r2.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(r2)
			vb.add_child(r2)

			var w_btn_hb := HBoxContainer.new()
			w_btn_hb.add_theme_constant_override("separation", 6)
			w_btn_hb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hb.add_child(w_btn_hb)

			var btn := Button.new()
			btn.name = "BtnBuildWorkshop_%s" % gid
			btn.text = "立項建廠"
			btn.custom_minimum_size = Vector2(80.0, 34.0)
			btn.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_primary_button(btn, [8, 4])
			UIMotion.attach_button_feedback(btn)
			var cap_gid: String = gid
			btn.pressed.connect(func() -> void: execute_build_workshop(cap_gid))
			w_btn_hb.add_child(btn)

			var btn_grid_w := Button.new()
			btn_grid_w.name = "BtnBuildWorkshopOnGrid_%s" % gid
			btn_grid_w.text = "選址"
			btn_grid_w.tooltip_text = "返回城內景並手持此特產工坊親自選址"
			btn_grid_w.custom_minimum_size = Vector2(56.0, 34.0)
			btn_grid_w.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_grid_w, [8, 4], "full")
			UIMotion.attach_button_feedback(btn_grid_w)
			btn_grid_w.pressed.connect(func() -> void: city_build_requested.emit(_city_id, "workshop", cap_gid))
			w_btn_hb.add_child(btn_grid_w)

			# 雙欄並排毛利試算微卡（本地現價 vs 跨港最優銷地／自供原料）
			var prof_row := HBoxContainer.new()
			prof_row.name = "WorkshopProfitPreviewRow_%s" % gid
			prof_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			prof_row.add_theme_constant_override("separation", 8)
			card_vb.add_child(prof_row)

			var lp_card := PanelContainer.new()
			lp_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lp_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 4, Color(0.93, 0.89, 0.81, 1.0)))
			prof_row.add_child(lp_card)
			var lp_vb := VBoxContainer.new()
			lp_vb.add_theme_constant_override("separation", 1)
			lp_card.add_child(lp_vb)
			var lp_cap := Label.new()
			lp_cap.text = "本地買料／本地售出日估毛利"
			lp_cap.add_theme_font_size_override("font_size", 12)
			lp_cap.add_theme_color_override("font_color", INK_SUB)
			lp_vb.add_child(lp_cap)
			var lp_val := Label.new()
			lp_val.name = "LocalProfitVal_%s" % gid
			lp_val.text = "暫無估價"
			lp_val.add_theme_font_size_override("font_size", 14)
			lp_val.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_bold_numeric_font(lp_val)
			lp_vb.add_child(lp_val)

			var cp_card := PanelContainer.new()
			cp_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cp_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 4, Color(0.93, 0.89, 0.81, 1.0)))
			prof_row.add_child(cp_card)
			var cp_vb := VBoxContainer.new()
			cp_vb.add_theme_constant_override("separation", 1)
			cp_card.add_child(cp_vb)
			var cp_cap := Label.new()
			cp_cap.text = "跨港最優銷地／自供原料參考日毛利"
			cp_cap.add_theme_font_size_override("font_size", 12)
			cp_cap.add_theme_color_override("font_color", INK_SUB)
			cp_vb.add_child(cp_cap)
			var cp_val := Label.new()
			cp_val.name = "CrossPortProfitVal_%s" % gid
			cp_val.text = "待探明外港市價"
			cp_val.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			cp_val.tooltip_text = "親訪外港或設商棧獲取市價後，自動試算跨港銷地與自供原料參考日毛利"
			cp_val.add_theme_font_size_override("font_size", 14)
			cp_val.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_bold_numeric_font(cp_val)
			cp_vb.add_child(cp_val)

			var labor_note_lbl := Label.new()
			labor_note_lbl.name = "WorkshopLaborShortageHint_%s" % gid
			labor_note_lbl.visible = false
			labor_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			labor_note_lbl.add_theme_font_size_override("font_size", 12)
			labor_note_lbl.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_numeric_font(labor_note_lbl)
			card_vb.add_child(labor_note_lbl)

			_build_buttons[gid] = btn
			_buildable_cards[gid] = {
				"r1": r1,
				"r2": r2,
				"lp_val": lp_val,
				"cp_val": cp_val,
				"labor_note_lbl": labor_note_lbl,
				"btn": btn,
				"grid_btn": btn_grid_w,
			}

	var first_block_reason: String = ""
	var dec: int = GameSession.HUD_SILVER_DECIMALS
	for o_v2 in opts:
		var o2: Dictionary = o_v2
		var gid2: String = String(o2["output_good_id"])
		var can_b: bool = bool(o2.get("can_build", false))
		var reason_s: String = String(o2.get("reason", ""))
		if not can_b and first_block_reason.is_empty():
			first_block_reason = reason_s
		var rec: Dictionary = _buildable_cards[gid2]
		(rec["r1"] as Label).text = "%s工坊（%s · %s%d人）日產 %s · 規費 %s" % [
			String(o2["output_good_name_zh"]),
			String(o2["tier_label"]),
			String(o2["worker_class_name_zh"]),
			int(o2["max_workers"]),
			String(o2["full_output_text"]),
			String(o2["cash_cost_text"]),
		]
		(rec["r2"] as Label).text = "原料 %s · 建材 %s · 工期 %d天 · 地租 %s" % [
			String(o2["inputs_summary_text"]),
			String(o2["materials_summary_text"]),
			int(o2["build_days"]),
			String(o2["daily_land_rent_text"]),
		]

		# 本地利潤試算與閒置勞工判定
		var prof_d: Dictionary = {}
		if _session != null and _session.has_method("estimate_workshop_build_profitability"):
			var pd_v: Variant = _session.call("estimate_workshop_build_profitability", _city_id, gid2)
			if pd_v is Dictionary:
				prof_d = pd_v as Dictionary

		var lp_lbl: Label = rec["lp_val"] as Label
		var local_txt: String = String(o2.get("local_est_profit_str", "")).strip_edges()
		var local_raw: int = 0
		var has_local: bool = false
		if not local_txt.is_empty():
			has_local = true
			local_raw = int(o2.get("local_est_profit_raw", -1 if local_txt.begins_with("-") else 1))
			if not ("兩" in local_txt):
				local_txt += " 兩/日"
		elif bool(prof_d.get("ok", false)):
			has_local = true
			local_raw = int(prof_d.get("daily_net_raw", 0))
			var lp_s: String = String(prof_d.get("daily_gross_text", prof_d.get("daily_net_text", "0.00"))).strip_edges()
			local_txt = lp_s if ("兩" in lp_s) else ("%s 兩/日" % lp_s)
		if has_local:
			lp_lbl.text = local_txt
			lp_lbl.add_theme_color_override("font_color", INK_PROFIT if local_raw > 0 else (INK_LOSS if local_raw < 0 else INK_DARK))
		else:
			lp_lbl.text = "暫無估價"
			lp_lbl.add_theme_color_override("font_color", INK_SUB)

		# 跨港最優銷地／自供原料參考日毛利（支援可選 GameSession 方法與現有列欄位回退）
		var cross_d: Dictionary = {}
		if _session != null and _session.has_method("get_workshop_cross_port_preview"):
			var cd_v: Variant = _session.call("get_workshop_cross_port_preview", _city_id, gid2)
			if cd_v is Dictionary:
				cross_d = cd_v as Dictionary
		var cp_lbl: Label = rec["cp_val"] as Label
		var cp_str: String = String(cross_d.get("cross_port_est_profit_str", o2.get("cross_port_est_profit_str", o2.get("cross_port_self_supply_profit_str", "")))).strip_edges()
		var cp_port: String = String(cross_d.get("best_export_port_name", cross_d.get("target_port_name_zh", o2.get("best_export_port_name", o2.get("cross_port_target_name_zh", ""))))).strip_edges()
		var cp_raw_present: bool = cross_d.has("daily_profit_raw") or cross_d.has("cross_port_daily_profit_raw") or o2.has("cross_port_daily_profit_raw")
		var cp_raw: int = int(cross_d.get("daily_profit_raw", cross_d.get("cross_port_daily_profit_raw", o2.get("cross_port_daily_profit_raw", 0))))
		if cp_str.is_empty() and cp_raw_present and _session != null:
			cp_str = "%s 兩/日" % _session.format_signed_money_raw(cp_raw, dec)
		if not cp_str.is_empty():
			if not ("兩" in cp_str):
				cp_str += " 兩/日"
			var disp_cp: String = ("%s（銷往%s）" % [cp_str, cp_port]) if (not cp_port.is_empty() and not (cp_port in cp_str)) else cp_str
			cp_lbl.text = disp_cp
			var is_neg_cp: bool = (cp_raw < 0) or cp_str.begins_with("-")
			var is_pos_cp: bool = (cp_raw > 0) or cp_str.begins_with("+")
			cp_lbl.add_theme_color_override("font_color", INK_PROFIT if is_pos_cp else (INK_LOSS if is_neg_cp else INK_DARK))
		else:
			var cp_fb: String = String(cross_d.get("reason_zh", "")).strip_edges()
			cp_lbl.text = cp_fb if not cp_fb.is_empty() else "待探明外港市價"
			cp_lbl.add_theme_color_override("font_color", INK_SUB)

		# 閒置勞工不足引導提示
		var labor_short: bool = bool(o2.get("labor_shortage", false))
		if not labor_short and o2.has("has_enough_workers"):
			labor_short = not bool(o2.get("has_enough_workers", true))
		if not labor_short and bool(prof_d.get("ok", false)) and prof_d.has("has_enough_workers"):
			labor_short = not bool(prof_d.get("has_enough_workers", true))
		var labor_lbl: Label = rec["labor_note_lbl"] as Label
		labor_lbl.visible = labor_short
		if labor_short:
			if prof_d.has("required_workers") and prof_d.has("idle_workers"):
				labor_lbl.text = "本地閒置勞工不足（需 %d 人，閒置 %d 人）：可先前往酒樓招募或興建民居增人口" % [
					int(prof_d.get("required_workers", int(o2["max_workers"]))),
					int(prof_d.get("idle_workers", 0)),
				]
			else:
				labor_lbl.text = "本地閒置勞工不足：可先前往酒樓招募或興建民居增人口"

		var btn2: Button = rec["btn"]
		btn2.disabled = not can_b
		btn2.tooltip_text = reason_s if not can_b else "立項興建本特產工坊"
		UIMotion.sync_button_state(btn2)

	if not first_block_reason.is_empty():
		_set_status(first_block_reason, false)


func _render_construction_sites() -> void:
	var d: Dictionary = _last_data
	var docked: Array = d.get("docked_fleets", []) as Array
	var active_fl: Dictionary = {}
	if docked.is_empty():
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, [], "", "（本港無停泊船隊）")
		_selected_fleet_id = ""
		_fleet_hint_lbl.visible = false
	else:
		var fleet_entries: Array = []
		for fl_v in docked:
			var fl_d: Dictionary = fl_v
			var fid: String = String(fl_d["fleet_id"])
			fleet_entries.append({"meta": fid, "label": String(fl_d["display_name"]), "disabled": false})
			if fid == _selected_fleet_id:
				active_fl = fl_d
		if active_fl.is_empty():
			active_fl = docked[0]
			_selected_fleet_id = String(active_fl["fleet_id"])
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, fleet_entries, _selected_fleet_id, "（本港無停泊船隊）")
		if bool(active_fl.get("is_repairing", false)):
			_fleet_hint_lbl.visible = true
			_fleet_hint_lbl.text = "%s 正在船塢維修中（剩 %d 小時），暫不可投料" % [
				String(active_fl["display_name"]),
				int(active_fl.get("repair_rem_hours", 0)),
			]
			_fleet_hint_lbl.add_theme_color_override("font_color", INK_LOSS)
		else:
			_fleet_hint_lbl.visible = false

	var sites: Array = d.get("construction_sites", []) as Array
	var new_site_keys: Array = []
	for s_v in sites:
		var sd: Dictionary = s_v
		new_site_keys.append("%s:%d" % [String(sd["project_id"]), (sd.get("materials", []) as Array).size()])

	if new_site_keys.is_empty():
		if not _sites_keys.is_empty() or _sites_vbox.get_child_count() == 0:
			_clear_children(_sites_vbox)
			_supply_wh_buttons.clear()
			_supply_fleet_buttons.clear()
			_site_cards.clear()
			_sites_keys = []
			var none_l := Label.new()
			none_l.text = "本港目前無進行中之工坊建案工地"
			none_l.add_theme_font_size_override("font_size", 13)
			none_l.add_theme_color_override("font_color", INK_SUB)
			_sites_vbox.add_child(none_l)
		return

	if new_site_keys != _sites_keys or _site_cards.is_empty():
		_clear_children(_sites_vbox)
		_supply_wh_buttons.clear()
		_supply_fleet_buttons.clear()
		_site_cards.clear()
		_sites_keys = new_site_keys.duplicate()
		for si in range(sites.size()):
			var s: Dictionary = sites[si]
			var sid: String = String(s["project_id"])
			var is_gathering: bool = String(s["status"]) == "gathering_materials"

			var card := PanelContainer.new()
			card.name = "WorkshopSiteCard_%s" % sid
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
			_sites_vbox.add_child(card)

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 3)
			card.add_child(cvb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(top_hb)

			var seal := UISealBadge.new()
			seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			seal.setup(_assets, _tb, "待料" if is_gathering else "開工", 28)
			top_hb.add_child(seal)

			var ttl := Label.new()
			ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl.clip_text = true
			ttl.add_theme_font_override("font", _tb.bold_font())
			ttl.add_theme_font_size_override("font_size", 14)
			ttl.add_theme_color_override("font_color", INK_DARK)
			top_hb.add_child(ttl)

			var st_lbl := Label.new()
			st_lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_bold_numeric_font(st_lbl)
			top_hb.add_child(st_lbl)

			var mat_rows: Array = []
			for mr_v in (s.get("materials", []) as Array):
				var mr_init: Dictionary = mr_v
				var m_hb := HBoxContainer.new()
				m_hb.add_theme_constant_override("separation", 6)
				cvb.add_child(m_hb)

				var mslot := PanelContainer.new()
				mslot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(3, 3, CARD_BAMBOO_TINT))
				m_hb.add_child(mslot)
				var mico := TextureRect.new()
				mico.texture = _assets.get_good_texture(String(mr_init.get("good_id", "")))
				mico.custom_minimum_size = Vector2(20.0, 20.0)
				mico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				mico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				mico.add_to_group("ui_decorative")
				mslot.add_child(mico)

				var mn := Label.new()
				mn.custom_minimum_size = Vector2(54.0, 0.0)
				mn.add_theme_font_size_override("font_size", 12)
				mn.add_theme_color_override("font_color", INK_DARK)
				m_hb.add_child(mn)

				var mp := Label.new()
				mp.custom_minimum_size = Vector2(68.0, 0.0)
				mp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mp.add_theme_font_size_override("font_size", 12)
				mp.add_theme_color_override("font_color", INK_DARK)
				_tb.apply_bold_numeric_font(mp)
				m_hb.add_child(mp)

				var mwh := Label.new()
				mwh.custom_minimum_size = Vector2(64.0, 0.0)
				mwh.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mwh.add_theme_font_size_override("font_size", 12)
				mwh.add_theme_color_override("font_color", INK_SUB)
				_tb.apply_numeric_font(mwh)
				m_hb.add_child(mwh)

				var mbo := Label.new()
				mbo.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				mbo.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mbo.clip_text = true
				mbo.add_theme_font_size_override("font_size", 12)
				mbo.add_theme_color_override("font_color", INK_BRONZE)
				_tb.apply_numeric_font(mbo)
				m_hb.add_child(mbo)
				mat_rows.append({"mico": mico, "mn": mn, "mp": mp, "mwh": mwh, "mbo": mbo})

			var act_hb := HBoxContainer.new()
			act_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(act_hb)

			var b_wh := Button.new()
			b_wh.name = "BtnSupplyWsWh_%s" % sid
			b_wh.text = "商棧投料"
			b_wh.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_wh.custom_minimum_size = Vector2(0.0, 32.0)
			_tb.style_compact_primary_button(b_wh, [8, 3])
			UIMotion.attach_button_feedback(b_wh)
			var cap_sid_w: String = sid
			b_wh.pressed.connect(func() -> void: execute_supply_site(cap_sid_w, false))
			act_hb.add_child(b_wh)

			var b_fl := Button.new()
			b_fl.name = "BtnSupplyWsFleet_%s" % sid
			b_fl.text = "船艙投料"
			b_fl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_fl.custom_minimum_size = Vector2(0.0, 32.0)
			_tb.style_compact_secondary_button(b_fl, [8, 3])
			UIMotion.attach_button_feedback(b_fl)
			var cap_sid_f: String = sid
			b_fl.pressed.connect(func() -> void: execute_supply_site(cap_sid_f, true))
			act_hb.add_child(b_fl)

			_site_cards[sid] = {
				"card": card,
				"seal": seal,
				"ttl": ttl,
				"st_lbl": st_lbl,
				"mat_rows": mat_rows,
				"act_hb": act_hb,
				"b_wh": b_wh,
				"b_fl": b_fl,
				"last_gathering": is_gathering,
			}

	for s_v2 in sites:
		var s2: Dictionary = s_v2
		var sid2: String = String(s2["project_id"])
		var is_gathering2: bool = String(s2["status"]) == "gathering_materials"
		var sc: Dictionary = _site_cards[sid2]
		if bool(sc["last_gathering"]) != is_gathering2:
			(sc["seal"] as UISealBadge).set_seal_text("待料" if is_gathering2 else "開工")
			sc["last_gathering"] = is_gathering2
		(sc["ttl"] as Label).text = "%s · %s" % [String(s2["title_zh"]), String(s2["subtitle_zh"])]
		var st_lbl2: Label = sc["st_lbl"]
		st_lbl2.text = String(s2["status_label"])
		st_lbl2.add_theme_color_override("font_color", INK_LOSS if is_gathering2 else INK_PROFIT)
		var mats2: Array = s2.get("materials", []) as Array
		var m_rows2: Array = sc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrow: Dictionary = m_rows2[mi]
			(mrow["mico"] as TextureRect).texture = _assets.get_good_texture(String(mr2.get("good_id", "")))
			(mrow["mn"] as Label).text = String(mr2["name_zh"])
			var mp_l: Label = mrow["mp"]
			mp_l.text = String(mr2["progress_text"])
			mp_l.add_theme_color_override("font_color", INK_LOSS if int(mr2.get("remaining_units", 0)) > 0 else INK_PROFIT)
			(mrow["mwh"] as Label).text = "棧 %s" % String(mr2["warehouse_stock_text"])
			(mrow["mbo"] as Label).text = String(mr2["buy_order_status_text"])
		var act_hb2: HBoxContainer = sc["act_hb"]
		act_hb2.visible = is_gathering2
		var b_wh2: Button = sc["b_wh"]
		var b_fl2: Button = sc["b_fl"]
		if is_gathering2:
			b_wh2.disabled = not bool(s2.get("can_supply_from_warehouse", false))
			b_wh2.tooltip_text = "自商棧免稅投料" if not b_wh2.disabled else "商棧暫無所需建材"
			var fl_map2: Dictionary = s2.get("fleet_supply_map", {}) as Dictionary
			b_fl2.disabled = _selected_fleet_id.is_empty() or not bool(fl_map2.get(_selected_fleet_id, false))
			b_fl2.tooltip_text = "自船艙免稅投料" if not b_fl2.disabled else "選定船隊暫無所需建材"
			UIMotion.sync_button_state(b_wh2)
			UIMotion.sync_button_state(b_fl2)
			_supply_wh_buttons[sid2] = b_wh2
			_supply_fleet_buttons[sid2] = b_fl2
		else:
			_supply_wh_buttons.erase(sid2)
			_supply_fleet_buttons.erase(sid2)


func _render_empty_state() -> void:
	var d: Dictionary = _last_data
	_empty_plaque_lbl.text = "本號於%s尚無已落成生產工坊，可於左側特產名錄立項建廠" % String(d.get("name_zh", _city_id))

	var tier_rents: Array = d.get("tier_land_rents", []) as Array
	if _empty_tier_rows.size() != tier_rents.size():
		_clear_children(_empty_tier_ref_box)
		_empty_tier_rows.clear()
		for _ti in range(tier_rents.size()):
			var tcard := PanelContainer.new()
			tcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			tcard.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
			_empty_tier_ref_box.add_child(tcard)
			var tvb := VBoxContainer.new()
			tvb.add_theme_constant_override("separation", 4)
			tcard.add_child(tvb)
			var t1 := Label.new()
			t1.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			t1.add_theme_font_override("font", _tb.bold_font())
			t1.add_theme_font_size_override("font_size", 14)
			t1.add_theme_color_override("font_color", INK_DARK)
			tvb.add_child(t1)
			var t2 := Label.new()
			t2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			t2.add_theme_font_size_override("font_size", 13)
			t2.add_theme_color_override("font_color", INK_BRONZE)
			_tb.apply_bold_numeric_font(t2)
			tvb.add_child(t2)
			var t3 := Label.new()
			t3.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			t3.add_theme_font_size_override("font_size", 12)
			t3.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(t3)
			tvb.add_child(t3)
			_empty_tier_rows.append({"t1": t1, "t2": t2, "t3": t3})

	for ti2 in range(tier_rents.size()):
		var tr: Dictionary = tier_rents[ti2]
		var r_row: Dictionary = _empty_tier_rows[ti2]
		(r_row["t1"] as Label).text = String(tr["tier_label"])
		(r_row["t2"] as Label).text = "地租 %s" % String(tr["land_rent_text"])
		(r_row["t3"] as Label).text = "滿編 %d 名匠人" % int(d.get("standard_max_workers", 30))


func _make_stat_badge_card(grid: GridContainer, cap_txt: String) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 5, CARD_BAMBOO_TINT))
	grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _render_populated_state() -> void:
	if bool(_last_data.get("is_override_mode", false)):
		_clear_children(_cards_vbox)
		_capacity_buttons.clear()
		_mothball_buttons.clear()
		_group_keys.clear()
		_group_cards.clear()
		_last_was_override = true
		_render_override_cards()
		return

	var groups: Array = _last_data.get("workshop_groups", []) as Array
	var cap_tiers: Array = _last_data.get("capacity_tiers_pct", [100, 80, 60, 40, 20, 0]) as Array
	var new_g_keys: Array = []
	for g_v in groups:
		new_g_keys.append(String((g_v as Dictionary)["output_good_id"]))

	if _last_was_override or new_g_keys != _group_keys or _group_cards.is_empty():
		_last_was_override = false
		_clear_children(_cards_vbox)
		_capacity_buttons.clear()
		_mothball_buttons.clear()
		_group_cards.clear()
		_group_keys = new_g_keys.duplicate()
		for i in range(groups.size()):
			var g: Dictionary = groups[i]
			var gid: String = String(g["output_good_id"])
			var is_moth: bool = bool(g.get("is_mothballed", false))
			var cur_cap_pct: int = int(g.get("capacity_pct", 100))

			var card := PanelContainer.new()
			card.name = "WorkshopGroupCard_%s" % gid
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
			_cards_vbox.add_child(card)

			var vb := VBoxContainer.new()
			vb.add_theme_constant_override("separation", 8)
			card.add_child(vb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 10)
			vb.add_child(top_hb)

			var islot := PanelContainer.new()
			islot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4, CARD_BAMBOO_TINT))
			top_hb.add_child(islot)
			var ico := TextureRect.new()
			ico.texture = _assets.get_good_texture(gid)
			ico.custom_minimum_size = Vector2(32.0, 32.0)
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			ico.add_to_group("ui_decorative")
			islot.add_child(ico)

			var ttl_vb := VBoxContainer.new()
			ttl_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl_vb.add_theme_constant_override("separation", 2)
			top_hb.add_child(ttl_vb)

			var nm_l := Label.new()
			nm_l.add_theme_font_override("font", _tb.bold_font())
			nm_l.add_theme_font_size_override("font_size", 15)
			nm_l.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(nm_l)
			ttl_vb.add_child(nm_l)

			var sub_l := Label.new()
			sub_l.add_theme_font_size_override("font_size", 12)
			sub_l.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(sub_l)
			ttl_vb.add_child(sub_l)

			var st_seal := UISealBadge.new()
			st_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			st_seal.setup(_assets, _tb, "封存" if is_moth else "開工", 36)
			top_hb.add_child(st_seal)

			var st_l := Label.new()
			st_l.add_theme_font_override("font", _tb.bold_font())
			st_l.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(st_l)
			top_hb.add_child(st_l)

			# 2×2 紋理統計微卡（避免單行擠壓與 KV>3）
			var ops_grid := GridContainer.new()
			ops_grid.columns = 2
			ops_grid.add_theme_constant_override("h_separation", 8)
			ops_grid.add_theme_constant_override("v_separation", 6)
			vb.add_child(ops_grid)

			var stat_workers_val: Label = _make_stat_badge_card(ops_grid, "在職 / 有效 / 滿編")
			var stat_output_val: Label = _make_stat_badge_card(ops_grid, "預估日產量")
			var stat_supply_val: Label = _make_stat_badge_card(ops_grid, "本棧原料可撐天數")
			var stat_rent_val: Label = _make_stat_badge_card(ops_grid, "定額地租（停工照繳）")

			var cap_bar := UIPhysicalBar.new()
			cap_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cap_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0 if is_moth else cur_cap_pct, "開工 %d%%" % cur_cap_pct, "工坊排程開工率", 16, false, 72)
			vb.add_child(cap_bar)

			var mat_lbl := Label.new()
			mat_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			mat_lbl.add_theme_font_size_override("font_size", 12)
			mat_lbl.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(mat_lbl)
			vb.add_child(mat_lbl)

			var acct_stmt := UIIncomeStatement.new()
			acct_stmt.setup(_assets, _tb, false, "產出估值（收入）", "減：原料成本", "＝ 營業毛利", "減：工坊費用", "＝ 累計淨利", "", false, CARD_BAMBOO_TINT)
			vb.add_child(acct_stmt)

			var ctrl_hb := HBoxContainer.new()
			ctrl_hb.add_theme_constant_override("separation", 6)
			vb.add_child(ctrl_hb)

			var g_cap_map: Dictionary = {}
			for pct_v in cap_tiers:
				var pct: int = int(pct_v)
				var cb := Button.new()
				cb.name = "BtnWsCap_%s_%d" % [gid, pct]
				cb.text = "%d%%" % pct
				cb.custom_minimum_size = Vector2(62.0, 32.0)
				cb.add_theme_font_size_override("font_size", 14)
				if cur_cap_pct == pct:
					_tb.style_compact_active_subtab(cb, [8, 2])
				else:
					_tb.style_compact_secondary_button(cb, [8, 2])
				_tb.apply_bold_numeric_font(cb)
				UIMotion.attach_button_feedback(cb)
				var cap_g: String = gid
				var cap_p: int = pct
				cb.pressed.connect(func() -> void: execute_set_capacity(cap_g, cap_p))
				ctrl_hb.add_child(cb)
				g_cap_map[pct] = cb
			_capacity_buttons[gid] = g_cap_map

			var spacer := Control.new()
			spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ctrl_hb.add_child(spacer)

			var card_state: Dictionary = {"cur_moth": is_moth, "last_moth": is_moth, "last_cap": cur_cap_pct}
			var mb := Button.new()
			mb.name = "BtnWsMothball_%s" % gid
			mb.text = "復工" if is_moth else "封存"
			mb.custom_minimum_size = Vector2(82.0, 30.0)
			if is_moth:
				_tb.style_compact_primary_button(mb, [10, 3])
			else:
				_tb.style_compact_danger_button(mb, [10, 3])
			UIMotion.attach_button_feedback(mb)
			var cap_g2: String = gid
			var cap_state: Dictionary = card_state
			mb.pressed.connect(func() -> void: execute_toggle_mothball(cap_g2, not bool(cap_state["cur_moth"])))
			ctrl_hb.add_child(mb)
			_mothball_buttons[gid] = mb

			_group_cards[gid] = {
				"nm_l": nm_l,
				"sub_l": sub_l,
				"st_seal": st_seal,
				"st_l": st_l,
				"stat_workers_val": stat_workers_val,
				"stat_output_val": stat_output_val,
				"stat_supply_val": stat_supply_val,
				"stat_rent_val": stat_rent_val,
				"cap_bar": cap_bar,
				"mat_lbl": mat_lbl,
				"acct_stmt": acct_stmt,
				"cap_map": g_cap_map,
				"mb_btn": mb,
				"state": card_state,
			}

	var dec: int = GameSession.HUD_SILVER_DECIMALS
	for g_v2 in groups:
		var g2: Dictionary = g_v2
		var gid2: String = String(g2["output_good_id"])
		var is_moth2: bool = bool(g2.get("is_mothballed", false))
		var is_short2: bool = bool(g2.get("is_material_shortage", false))
		var cur_cap_pct2: int = int(g2.get("capacity_pct", 100))
		var gc: Dictionary = _group_cards[gid2]
		var st_d: Dictionary = gc["state"]
		st_d["cur_moth"] = is_moth2

		if bool(st_d["last_moth"]) != is_moth2:
			st_d["last_moth"] = is_moth2
			var mb2: Button = gc["mb_btn"]
			mb2.text = "復工" if is_moth2 else "封存"
			if is_moth2:
				_tb.style_compact_primary_button(mb2, [10, 3])
			else:
				_tb.style_compact_danger_button(mb2, [10, 3])

		if int(st_d["last_cap"]) != cur_cap_pct2:
			st_d["last_cap"] = cur_cap_pct2
			var g_cap_map2: Dictionary = gc["cap_map"]
			for pct_k in g_cap_map2:
				var cb2: Button = g_cap_map2[pct_k]
				if int(pct_k) == cur_cap_pct2:
					_tb.style_compact_active_subtab(cb2, [8, 2])
				else:
					_tb.style_compact_secondary_button(cb2, [8, 2])

		(gc["st_seal"] as UISealBadge).set_seal_text("封存" if is_moth2 else ("待料" if is_short2 else ("滿產" if cur_cap_pct2 >= 100 else "開工")))
		(gc["nm_l"] as Label).text = "%s工坊群組（%s · 共 %d 棟）" % [
			String(g2["output_good_name_zh"]),
			String(g2["tier_label"]),
			int(g2["workshop_count"]),
		]
		(gc["sub_l"] as Label).text = "本棧成品 %s · 當地現價 %s" % [
			String(g2["warehouse_output_stock_text"]),
			String(g2["spot_price_text"]),
		]
		var st_l2: Label = gc["st_l"]
		st_l2.text = String(g2["status_label"])
		st_l2.add_theme_color_override("font_color", INK_SUB if is_moth2 else (INK_LOSS if is_short2 else INK_PROFIT))

		var sw: Label = gc["stat_workers_val"]
		sw.text = "%d / %d / %d %s" % [
			int(g2["active_workers_sum"]),
			int(g2["effective_max_workers_sum"]),
			int(g2["max_workers_sum"]),
			String(g2["worker_class_name_zh"]),
		]
		var so: Label = gc["stat_output_val"]
		so.text = String(g2["est_daily_output_text"])
		so.add_theme_color_override("font_color", INK_PROFIT if not is_moth2 else INK_SUB)

		var ss: Label = gc["stat_supply_val"]
		ss.text = String(g2["supply_days_text"])
		ss.add_theme_color_override("font_color", INK_LOSS if is_short2 else INK_DARK)

		(gc["stat_rent_val"] as Label).text = String(g2["daily_land_rent_text"])

		(gc["cap_bar"] as UIPhysicalBar).set_value(
			0 if is_moth2 else cur_cap_pct2,
			"開工 %d%%" % (0 if is_moth2 else cur_cap_pct2),
			"工坊排程開工率 %d%%" % (0 if is_moth2 else cur_cap_pct2)
		)

		(gc["mat_lbl"] as Label).text = "每日原料：%s" % String(g2["inputs_summary_text"])
		var out_raw: int = int(g2.get("acct_output_value_raw", 0))
		var in_raw: int = int(g2.get("acct_input_cost_raw", 0))
		var wages_raw: int = int(g2.get("acct_wages_paid_raw", 0))
		var lr_raw: int = int(g2.get("acct_land_rent_raw", 0))
		var gross_raw: int = out_raw - in_raw
		var opex_raw: int = wages_raw + lr_raw
		var net_raw: int = gross_raw - opex_raw
		var cogs_str: String = ("-" if in_raw > 0 else "") + "%s 兩" % _session.format_money_raw(in_raw, dec)
		var opex_str: String = ("-" if opex_raw > 0 else "") + "%s 兩" % _session.format_money_raw(opex_raw, dec)
		var exp_tip: String = "工資 %s · 地租 %s" % [String(g2["acct_wages_paid_text"]), String(g2["acct_land_rent_text"])]
		(gc["acct_stmt"] as UIIncomeStatement).update_values(
			"%s 兩" % _session.format_money_raw(out_raw, dec),
			cogs_str,
			"%s 兩" % _session.format_signed_money_raw(gross_raw, dec),
			opex_str,
			exp_tip,
			"%s 兩" % _session.format_signed_money_raw(net_raw, dec),
			1 if net_raw > 0 else (-1 if net_raw < 0 else 0),
			"",
			1 if gross_raw > 0 else (-1 if gross_raw < 0 else 0)
		)


func _add_stat_pair(grid: GridContainer, cap_txt: String, val_txt: String, val_col: Color) -> void:
	var val: Label = _make_stat_badge_card(grid, cap_txt)
	val.text = val_txt
	val.add_theme_color_override("font_color", val_col)


func _render_override_cards() -> void:
	var rows: Array = _last_data.get("workshops", []) as Array
	for i in range(rows.size()):
		var ws: Dictionary = rows[i]
		var card := PanelContainer.new()
		card.name = "WorkshopCard_%d" % i
		card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
		_cards_vbox.add_child(card)

		var main_vb := VBoxContainer.new()
		main_vb.add_theme_constant_override("separation", 8)
		card.add_child(main_vb)

		var top_hb := HBoxContainer.new()
		top_hb.add_theme_constant_override("separation", 8)
		main_vb.add_child(top_hb)

		var islot := PanelContainer.new()
		islot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4, CARD_BAMBOO_TINT))
		top_hb.add_child(islot)
		var ico := TextureRect.new()
		ico.texture = _assets.get_good_texture(String(ws["output_good_id"]))
		ico.custom_minimum_size = Vector2(32.0, 32.0)
		ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ico.add_to_group("ui_decorative")
		islot.add_child(ico)

		var info_vb := VBoxContainer.new()
		info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info_vb.add_theme_constant_override("separation", 2)
		top_hb.add_child(info_vb)

		var nm_hb := HBoxContainer.new()
		nm_hb.add_theme_constant_override("separation", 8)
		info_vb.add_child(nm_hb)
		var nm_l := Label.new()
		nm_l.text = "%s工坊（%s）" % [String(ws["output_good_name_zh"]), String(ws["tier_label"])]
		nm_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nm_l.add_theme_font_override("font", _tb.bold_font())
		nm_l.add_theme_font_size_override("font_size", 15)
		nm_l.add_theme_color_override("font_color", INK_DARK)
		nm_hb.add_child(nm_l)

		var st_l := Label.new()
		st_l.text = String(ws["status_text"])
		var sk: String = String(ws["status_kind"])
		var st_c: Color = INK_PROFIT if sk == "full" else (INK_SUB if sk == "mothballed" else INK_LOSS)
		st_l.add_theme_font_override("font", _tb.bold_font())
		st_l.add_theme_font_size_override("font_size", 13)
		st_l.add_theme_color_override("font_color", st_c)
		nm_hb.add_child(st_l)

		var out_l := Label.new()
		out_l.text = "預估日產 %s · 耗料 %s" % [String(ws["out_qty_text"]), String(ws["input_summary"])]
		out_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		out_l.add_theme_font_size_override("font_size", 12)
		out_l.add_theme_color_override("font_color", INK_SUB)
		_tb.apply_numeric_font(out_l)
		info_vb.add_child(out_l)

		var quad_grid := GridContainer.new()
		quad_grid.columns = 2
		quad_grid.add_theme_constant_override("h_separation", 8)
		quad_grid.add_theme_constant_override("v_separation", 6)
		main_vb.add_child(quad_grid)

		_add_stat_pair(quad_grid, "當日鎖價原料成本", String(ws["mat_cost_text"]), INK_DARK)
		_add_stat_pair(quad_grid, "每日工資支出", String(ws["wage_text"]), INK_DARK)
		_add_stat_pair(quad_grid, "定額地租（停工照繳）", String(ws["land_rent_text"]), INK_BRONZE)
		var m_raw: int = int(ws["est_margin_raw"])
		var m_col: Color = INK_PROFIT if m_raw > 0 else (INK_LOSS if m_raw < 0 else INK_DARK)
		_add_stat_pair(quad_grid, "單件成本 · 鎖價毛利", "%s · %s" % [String(ws["unit_cost_text"]), String(ws["est_margin_text"])], m_col)


func _clear_children(node: Node) -> void:
	if node == null:
		return
	for ch in node.get_children():
		node.remove_child(ch)
		ch.queue_free()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func last_data() -> Dictionary:
	return _last_data.duplicate(true)


func is_empty_state() -> bool:
	return int(_last_data.get("owned_count", 0)) == 0


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"root_vbox": _root_vbox,
		"title_label": _title_lbl,
		"count_label": _count_lbl,
		"empty_container": _empty_container,
		"populated_scroll": _populated_scroll,
		"cards_vbox": _cards_vbox,
		"btn_go_warehouse": _btn_go_wh,
		"build_buttons": _build_buttons,
		"opt_supply_fleet": _opt_supply_fleet,
		"supply_wh_buttons": _supply_wh_buttons,
		"supply_fleet_buttons": _supply_fleet_buttons,
		"capacity_buttons": _capacity_buttons,
		"mothball_buttons": _mothball_buttons,
		"status_label": _status_lbl,
		"tab_bar": _tab_bar,
		"acq_panel": _acq_panel,
		"acq_buttons": _acq_buttons,
		"acq_rows": _acq_row_cache,
	}


func switch_tab(tab_idx: int) -> void:
	_active_tab_idx = clampi(tab_idx, 0, 1)
	if _tab_bar != null:
		_tab_bar.set_active_index(_active_tab_idx, false)
	if _body_split != null:
		_body_split.visible = (_active_tab_idx == 0)
	if _acq_panel != null:
		_acq_panel.visible = (_active_tab_idx == 1)
	if _active_tab_idx == 1:
		_render_acquisition_tab()


func execute_acquire_property(target_id: String) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "session_not_ready"}
	var res: Dictionary = _session.execute_property_acquisition(_city_id, "workshop", target_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已完成工坊過戶"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_status(String(res.get("message", res.get("error", "暫不符合收購條件"))), false)
	return res


func _render_acquisition_tab() -> void:
	if _session == null or _acq_vbox == null or _city_id.is_empty():
		return
	var rows: Array = _session.list_acquirable_properties(_city_id, "workshop")
	_acq_empty_lbl.visible = rows.is_empty()
	_acq_scroll.visible = not rows.is_empty()
	if rows.is_empty():
		return
	var new_keys: Array = []
	for rv in rows:
		new_keys.append(String((rv as Dictionary).get("target_id", "")))
	if new_keys != _acq_row_keys:
		_clear_children(_acq_vbox)
		_acq_row_cache.clear()
		_acq_buttons.clear()
		_acq_row_keys = new_keys.duplicate()
		for i in range(rows.size()):
			var d: Dictionary = rows[i]
			var tid: String = String(d.get("target_id", ""))
			var card := PanelContainer.new()
			card.name = "AcqWsRow_%d" % i
			card.add_theme_stylebox_override("panel", _make_row_style(i, bool(d.get("is_distressed", false)), 12, 8))
			_acq_vbox.add_child(card)
			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 12)
			card.add_child(hb)
			var info_vb := VBoxContainer.new()
			info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			info_vb.add_theme_constant_override("separation", 2)
			hb.add_child(info_vb)
			var lbl_t := Label.new()
			lbl_t.add_theme_font_override("font", _tb.bold_font())
			lbl_t.add_theme_font_size_override("font_size", 14)
			lbl_t.add_theme_color_override("font_color", INK_DARK)
			info_vb.add_child(lbl_t)
			var lbl_s := Label.new()
			lbl_s.add_theme_font_size_override("font_size", 12)
			lbl_s.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(lbl_s)
			info_vb.add_child(lbl_s)
			var tag_pill := PanelContainer.new()
			tag_pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hb.add_child(tag_pill)
			var lbl_tag := Label.new()
			lbl_tag.add_theme_font_override("font", _tb.bold_font())
			lbl_tag.add_theme_font_size_override("font_size", 12)
			tag_pill.add_child(lbl_tag)
			var lbl_px := Label.new()
			lbl_px.custom_minimum_size = Vector2(138.0, 0.0)
			lbl_px.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			lbl_px.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			lbl_px.add_theme_font_override("font", _tb.bold_font())
			lbl_px.add_theme_font_size_override("font_size", 14)
			lbl_px.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_bold_numeric_font(lbl_px)
			hb.add_child(lbl_px)
			var btn := Button.new()
			btn.name = "BtnAcqWs_%s" % tid
			btn.custom_minimum_size = Vector2(154.0, 32.0)
			btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			btn.add_theme_font_size_override("font_size", 12)
			_tb.style_compact_primary_button(btn, [10, 4])
			UIMotion.attach_button_feedback(btn)
			var cap_tid: String = tid
			btn.pressed.connect(func() -> void: execute_acquire_property(cap_tid))
			hb.add_child(btn)
			_acq_buttons[tid] = btn
			_acq_row_cache[tid] = {
				"card": card,
				"title": lbl_t,
				"sub": lbl_s,
				"pill": tag_pill,
				"tag": lbl_tag,
				"price": lbl_px,
				"btn": btn,
			}
	for i in range(rows.size()):
		var r: Dictionary = rows[i]
		var tid2: String = String(r.get("target_id", ""))
		if not _acq_row_cache.has(tid2):
			continue
		var cache: Dictionary = _acq_row_cache[tid2]
		var is_dist: bool = bool(r.get("is_distressed", false))
		(cache["card"] as PanelContainer).add_theme_stylebox_override("panel", _make_row_style(i, is_dist, 12, 8))
		(cache["title"] as Label).text = "%s　%s" % [String(r.get("title_zh", "工坊")), String(r.get("owner_label_zh", "民間坊廂產籍"))]
		(cache["sub"] as Label).text = "%s　%s　%s" % [String(r.get("zone_label_zh", "")), String(r.get("status_label_zh", "")), String(r.get("premium_label_zh", ""))]
		var pill: PanelContainer = cache["pill"] as PanelContainer
		pill.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 3, Color("#F2DED8") if is_dist else Color("#DCEAD9")))
		var tl: Label = cache["tag"] as Label
		tl.text = String(r.get("valuation_badge_zh", "收益估值"))
		tl.add_theme_color_override("font_color", INK_LOSS if is_dist else INK_PROFIT)
		(cache["price"] as Label).text = String(r.get("final_price_text", "0.00 兩"))
		var can_b: bool = bool(r.get("can_acquire", false))
		var b_btn: Button = cache["btn"] as Button
		b_btn.disabled = not can_b
		var r_zh: String = String(r.get("reject_reason_zh", ""))
		b_btn.text = "收購" if can_b else r_zh
		b_btn.tooltip_text = ("斥資 %s 立即過戶" % String(r.get("final_price_text", "0.00 兩"))) if can_b else r_zh
		UIMotion.sync_button_state(b_btn)

