extends Control
## G8C 批次二「8. 本號住宅物業彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 換裝 UI_Panel_Drawer_Main、UIPlaqueHeader（古銅關閉方扣，零括號熱鍵）、UIInkDivider、
##    UIPaperGridFrame（素雅宣紙朱絲框）、UIPhysicalBar、UIIncomeStatement、UISealBadge 與 UIMotion；
## 2. 移除 OccupancyRingView 圓環、單字印章、｜ 管線、英文 building_id、「就緒」與 11px 小字；
## 3. 完整保留全部 get_controls() 鍵名與 M7-3 跨 Tick 按鈕原地池化。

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
var _buildings_override: Variant = null
var _selected_idx: int = 0
var _selected_fleet_id: String = ""
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _owned_count_lbl: Label = null
var _occ_bar: UIPhysicalBar = null
var _occ_detail_lbl: Label = null
var _noi_lbl: Label = null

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

var _zone_quota_box: HBoxContainer = null
var _city_ref_lbl: Label = null
var _rent_sched_box: HBoxContainer = null
var _build_summary_lbl: Label = null
var _build_mats_box: HBoxContainer = null
var _build_mats_lbl: Label = null
var _btn_build_housing: Button = null

var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _populated_container: VBoxContainer = null
var _switcher_box: HBoxContainer = null
var _single_title_lbl: Label = null
var _single_rows_box: VBoxContainer = null
var _single_stmt: UIIncomeStatement = null
var _summary_rows_box: VBoxContainer = null
var _summary_stmt: UIIncomeStatement = null

var _opt_supply_fleet: OptionButton = null
var _fleet_hint_lbl: Label = null
var _sites_vbox: VBoxContainer = null
var _supply_wh_buttons: Dictionary = {}
var _supply_fleet_buttons: Dictionary = {}
var _zone_quota_keys: Array = []
var _zone_quota_cards: Dictionary = {}
var _rent_sched_keys: Array = []
var _rent_sched_labels: Dictionary = {}
var _switcher_keys: Array = []
var _switcher_buttons: Array = []
var _last_switcher_sel: int = -1
var _class_table_caches: Dictionary = {}
var _site_keys: Array = []
var _site_cards: Dictionary = {}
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
	_backdrop.name = "PlayerHousingBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.player_housing_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "PlayerHousingModalFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = fx
	_frame_panel.offset_top = fy
	_frame_panel.offset_right = fx + fw
	_frame_panel.offset_bottom = fy + fh
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_frame_panel.clip_contents = false
	_frame_panel.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	add_child(_frame_panel)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "PlayerHousingRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 置頂烏木嵌銅標題木匾（含古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "本號民居院落", "自有民居 0 棟 · 在建 0 處", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "PlayerHousingTitle"
	_owned_count_lbl = _plaque.get_subtitle_label()
	_owned_count_lbl.name = "OwnedHousingCountLabel"
	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnClosePlayerHousing"
		btn_close.tooltip_text = "關閉（Esc）"

	# KPI 微凹徽章列（已移除頂欄重複庫銀）
	var kpi_row := HBoxContainer.new()
	kpi_row.add_theme_constant_override("separation", 10)
	_root_vbox.add_child(kpi_row)

	var occ_card := PanelContainer.new()
	occ_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	occ_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
	kpi_row.add_child(occ_card)
	var occ_hb := HBoxContainer.new()
	occ_hb.add_theme_constant_override("separation", 10)
	occ_card.add_child(occ_hb)
	var occ_cap := Label.new()
	occ_cap.text = "本號入住率"
	occ_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	occ_cap.add_theme_font_size_override("font_size", 13)
	occ_cap.add_theme_color_override("font_color", INK_SUB)
	occ_hb.add_child(occ_cap)
	_occ_bar = UIPhysicalBar.new()
	_occ_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_occ_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_occ_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "0%", "本號自有民居入住率", 16, false, 48)
	occ_hb.add_child(_occ_bar)
	_occ_detail_lbl = Label.new()
	_occ_detail_lbl.text = "0 / 0 人"
	_occ_detail_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_occ_detail_lbl.add_theme_font_size_override("font_size", 14)
	_occ_detail_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_occ_detail_lbl)
	occ_hb.add_child(_occ_detail_lbl)

	_noi_lbl = _make_kpi_pill(kpi_row, "每日淨租金", "0.00 兩/日", INK_DARK, "HousingNetNoiLabel", 0.90)

	# 尚未設商棧引導列
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "HousingNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 7, CARD_BAMBOO_TINT))
	_root_vbox.add_child(_no_wh_banner)

	var nwh_hb := HBoxContainer.new()
	nwh_hb.add_theme_constant_override("separation", 12)
	_no_wh_banner.add_child(nwh_hb)

	var nwh_lbl := Label.new()
	nwh_lbl.text = "須先於本港設立本號商棧方可置產建房"
	nwh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nwh_lbl.add_theme_font_override("font", _tb.bold_font())
	nwh_lbl.add_theme_font_size_override("font_size", 14)
	nwh_lbl.add_theme_color_override("font_color", INK_LOSS)
	nwh_hb.add_child(nwh_lbl)

	_btn_go_wh = Button.new()
	_btn_go_wh.name = "BtnGoEstablishWarehouseHousing"
	_btn_go_wh.text = "前往商棧開立"
	_btn_go_wh.custom_minimum_size = Vector2(138.0, 32.0)
	_tb.style_compact_primary_button(_btn_go_wh, [12, 4])
	UIMotion.attach_button_feedback(_btn_go_wh)
	_btn_go_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	nwh_hb.add_child(_btn_go_wh)

	_tab_bar = UITabBar.new()
	_tab_bar.name = "HousingModalTabBar"
	_tab_bar.setup(_assets, _tb, [
		{"id": "owned", "label": "本號民居管理"},
		{"id": "acquire", "label": "港內可併購民宅"},
	], 0, true, 34, 16)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: switch_tab(idx))
	_root_vbox.add_child(_tab_bar)

	# 主體雙欄：左欄（配額＋新建＋已落成明細）｜ 右欄（在建住宅工地免稅直投）
	var body_split := HBoxContainer.new()
	_body_split = body_split
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(body_split)

	_acq_panel = UIPaperGridFrame.new()
	_acq_panel.name = "HousingAcquisitionPanel"
	_acq_panel.visible = false
	_acq_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_acq_panel.setup(_assets, _tb, [])
	_root_vbox.add_child(_acq_panel)
	var acq_body: VBoxContainer = _acq_panel.body_container()
	acq_body.add_theme_constant_override("separation", 8)
	var acq_hdr := Label.new()
	acq_hdr.text = "港內可併購民宅清單（不良地價抄底與公產優先）"
	acq_hdr.add_theme_font_override("font", _tb.bold_font())
	acq_hdr.add_theme_font_size_override("font_size", 14)
	acq_hdr.add_theme_color_override("font_color", INK_DARK)
	acq_body.add_child(acq_hdr)
	var acq_div := UIInkDivider.new()
	acq_div.setup(_assets, 8, 1)
	acq_body.add_child(acq_div)
	_acq_empty_lbl = Label.new()
	_acq_empty_lbl.name = "HousingAcqEmptyLabel"
	_acq_empty_lbl.text = "目前本港無可顯示之外港非本號民宅（須先有駐船或商棧）"
	_acq_empty_lbl.visible = false
	_acq_empty_lbl.add_theme_font_size_override("font_size", 14)
	_acq_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	acq_body.add_child(_acq_empty_lbl)
	_acq_scroll = ScrollContainer.new()
	_acq_scroll.name = "HousingAcqScroll"
	_acq_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_acq_scroll.clip_contents = true
	_acq_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	acq_body.add_child(_acq_scroll)
	_acq_vbox = VBoxContainer.new()
	_acq_vbox.name = "HousingAcqVBox"
	_acq_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_vbox.add_theme_constant_override("separation", 6)
	_tb.wrap_scroll_content(_acq_scroll, _acq_vbox, 14)

	var left_frame := UIPaperGridFrame.new()
	left_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_stretch_ratio = 1.24
	left_frame.setup(_assets, _tb, [])
	body_split.add_child(left_frame)

	var left_scroll := ScrollContainer.new()
	left_scroll.name = "HousingLeftScroll"
	left_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_scroll.clip_contents = true
	left_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_frame.body_container().add_child(left_scroll)

	var left_vb := VBoxContainer.new()
	left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_vb.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(left_scroll, left_vb, 14)

	var q_hdr := Label.new()
	q_hdr.text = "本城三圈住宅配額與定額地租"
	q_hdr.add_theme_font_override("font", _tb.bold_font())
	q_hdr.add_theme_font_size_override("font_size", 14)
	q_hdr.add_theme_color_override("font_color", INK_DARK)
	left_vb.add_child(q_hdr)

	_zone_quota_box = HBoxContainer.new()
	_zone_quota_box.add_theme_constant_override("separation", 8)
	left_vb.add_child(_zone_quota_box)

	var ref_bar := PanelContainer.new()
	ref_bar.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, CARD_BAMBOO_TINT))
	left_vb.add_child(ref_bar)
	var ref_vb := VBoxContainer.new()
	ref_vb.add_theme_constant_override("separation", 4)
	ref_bar.add_child(ref_vb)

	_city_ref_lbl = Label.new()
	_city_ref_lbl.text = "全城總佔床率參考：—"
	_city_ref_lbl.add_theme_font_size_override("font_size", 13)
	_city_ref_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_city_ref_lbl)
	ref_vb.add_child(_city_ref_lbl)

	_rent_sched_box = HBoxContainer.new()
	_rent_sched_box.add_theme_constant_override("separation", 10)
	ref_vb.add_child(_rent_sched_box)

	var mid_div1 := UIInkDivider.new()
	mid_div1.setup(_assets, 8, 1)
	left_vb.add_child(mid_div1)

	# 新建標準住宅立項卡
	var b_hdr := Label.new()
	b_hdr.text = "新建標準住宅立項"
	b_hdr.add_theme_font_override("font", _tb.bold_font())
	b_hdr.add_theme_font_size_override("font_size", 14)
	b_hdr.add_theme_color_override("font_color", INK_DARK)
	left_vb.add_child(b_hdr)

	var build_card := PanelContainer.new()
	build_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
	left_vb.add_child(build_card)

	var b_hb := HBoxContainer.new()
	b_hb.add_theme_constant_override("separation", 12)
	build_card.add_child(b_hb)

	var b_info_vb := VBoxContainer.new()
	b_info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_info_vb.add_theme_constant_override("separation", 4)
	b_hb.add_child(b_info_vb)

	_build_summary_lbl = Label.new()
	_build_summary_lbl.text = "標準住宅（40 床）· 工期 10 天"
	_build_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_build_summary_lbl.add_theme_font_override("font", _tb.bold_font())
	_build_summary_lbl.add_theme_font_size_override("font_size", 14)
	_build_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_build_summary_lbl)
	b_info_vb.add_child(_build_summary_lbl)

	_build_mats_lbl = Label.new()
	_build_mats_lbl.text = "所需建材：—"
	_build_mats_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_build_mats_lbl.add_theme_font_size_override("font_size", 12)
	_build_mats_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_build_mats_lbl)
	b_info_vb.add_child(_build_mats_lbl)

	_build_mats_box = HBoxContainer.new()
	_build_mats_box.add_theme_constant_override("separation", 6)
	b_info_vb.add_child(_build_mats_box)

	var b_btn_hb := HBoxContainer.new()
	b_btn_hb.add_theme_constant_override("separation", 6)
	b_btn_hb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	b_hb.add_child(b_btn_hb)

	_btn_build_housing = Button.new()
	_btn_build_housing.name = "BtnBuildHousing"
	_btn_build_housing.text = "立項興建"
	_btn_build_housing.custom_minimum_size = Vector2(106.0, 36.0)
	_btn_build_housing.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_btn_build_housing, [10, 4])
	UIMotion.attach_button_feedback(_btn_build_housing)
	_btn_build_housing.pressed.connect(_on_build_housing_pressed)
	b_btn_hb.add_child(_btn_build_housing)

	var btn_grid_h := Button.new()
	btn_grid_h.name = "BtnBuildHousingOnGrid"
	btn_grid_h.text = "城內選址"
	btn_grid_h.tooltip_text = "返回城內景並進入營建模式親自選定宅基地"
	btn_grid_h.custom_minimum_size = Vector2(96.0, 36.0)
	btn_grid_h.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_grid_h, [10, 4], "full")
	UIMotion.attach_button_feedback(btn_grid_h)
	btn_grid_h.pressed.connect(func() -> void: city_build_requested.emit(_city_id, "housing", ""))
	b_btn_hb.add_child(btn_grid_h)

	var mid_div2 := UIInkDivider.new()
	mid_div2.setup(_assets, 8, 1)
	left_vb.add_child(mid_div2)

	# 已落成自有民居明細區
	var d_hdr := Label.new()
	d_hdr.text = "已落成自有民居明細"
	d_hdr.add_theme_font_override("font", _tb.bold_font())
	d_hdr.add_theme_font_size_override("font_size", 14)
	d_hdr.add_theme_color_override("font_color", INK_DARK)
	left_vb.add_child(d_hdr)

	_empty_container = VBoxContainer.new()
	_empty_container.name = "HousingEmptyStateContainer"
	_empty_container.add_theme_constant_override("separation", 6)
	left_vb.add_child(_empty_container)

	var empty_p := PanelContainer.new()
	empty_p.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(14, 14, CARD_BAMBOO_TINT))
	_empty_container.add_child(empty_p)
	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本號於本港尚無已落成自有民居，可於上方立項興建"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 14)
	_empty_plaque_lbl.add_theme_color_override("font_color", INK_SUB)
	empty_p.add_child(_empty_plaque_lbl)

	var guide_hdr := Label.new()
	guide_hdr.text = "住宅營建與收租要點"
	guide_hdr.add_theme_font_override("font", _tb.bold_font())
	guide_hdr.add_theme_font_size_override("font_size", 13)
	guide_hdr.add_theme_color_override("font_color", INK_BRONZE)
	_empty_container.add_child(guide_hdr)

	var guide_row := HBoxContainer.new()
	guide_row.add_theme_constant_override("separation", 10)
	_empty_container.add_child(guide_row)

	for g_pair in [
		["地段優先入駐", "內城優先滿租，富人與精英優先承租高地段院落。"],
		["定額地租核算", "每日依圈層固定扣繳地租，空置床位仍須計租。"],
	]:
		var g_card := PanelContainer.new()
		g_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		g_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 12, CARD_BAMBOO_TINT))
		guide_row.add_child(g_card)
		var g_vb := VBoxContainer.new()
		g_vb.add_theme_constant_override("separation", 4)
		g_card.add_child(g_vb)
		var g_t := Label.new()
		g_t.text = String(g_pair[0])
		g_t.add_theme_font_override("font", _tb.bold_font())
		g_t.add_theme_font_size_override("font_size", 14)
		g_t.add_theme_color_override("font_color", INK_DARK)
		g_vb.add_child(g_t)
		var g_d := Label.new()
		g_d.text = String(g_pair[1])
		g_d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		g_d.add_theme_font_size_override("font_size", 12)
		g_d.add_theme_color_override("font_color", INK_SUB)
		g_vb.add_child(g_d)

	_populated_container = VBoxContainer.new()
	_populated_container.name = "HousingPopulatedStateContainer"
	_populated_container.visible = false
	_populated_container.add_theme_constant_override("separation", 8)
	left_vb.add_child(_populated_container)

	var sw_scroll := ScrollContainer.new()
	sw_scroll.custom_minimum_size = Vector2(0.0, 42.0)
	sw_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sw_scroll.clip_contents = true
	_populated_container.add_child(sw_scroll)

	_switcher_box = HBoxContainer.new()
	_switcher_box.add_theme_constant_override("separation", 6)
	sw_scroll.add_child(_switcher_box)

	var det_split := HBoxContainer.new()
	det_split.add_theme_constant_override("separation", 10)
	_populated_container.add_child(det_split)

	var single_card := PanelContainer.new()
	single_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	single_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
	det_split.add_child(single_card)
	var svb := VBoxContainer.new()
	svb.add_theme_constant_override("separation", 6)
	single_card.add_child(svb)

	_single_title_lbl = Label.new()
	_single_title_lbl.text = "選定院落明細"
	_single_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_single_title_lbl.add_theme_font_size_override("font_size", 14)
	_single_title_lbl.add_theme_color_override("font_color", INK_DARK)
	svb.add_child(_single_title_lbl)

	var s_div := UIInkDivider.new()
	s_div.setup(_assets, 8, 0)
	svb.add_child(s_div)

	_single_rows_box = VBoxContainer.new()
	_single_rows_box.add_theme_constant_override("separation", 2)
	svb.add_child(_single_rows_box)

	_single_stmt = UIIncomeStatement.new()
	_single_stmt.setup(_assets, _tb, false, "日毛租金（收入）", "減：貨物成本", "＝ 營業毛利", "減：定額地租", "＝ 日淨租金收益", "", false, CARD_BAMBOO_TINT)
	svb.add_child(_single_stmt)

	var sum_card := PanelContainer.new()
	sum_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sum_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
	det_split.add_child(sum_card)
	var mvb := VBoxContainer.new()
	mvb.add_theme_constant_override("separation", 6)
	sum_card.add_child(mvb)

	var m_hdr := Label.new()
	m_hdr.text = "本城自有住宅彙總"
	m_hdr.add_theme_font_override("font", _tb.bold_font())
	m_hdr.add_theme_font_size_override("font_size", 14)
	m_hdr.add_theme_color_override("font_color", INK_DARK)
	mvb.add_child(m_hdr)

	var m_div := UIInkDivider.new()
	m_div.setup(_assets, 8, 0)
	mvb.add_child(m_div)

	_summary_rows_box = VBoxContainer.new()
	_summary_rows_box.add_theme_constant_override("separation", 2)
	mvb.add_child(_summary_rows_box)

	_summary_stmt = UIIncomeStatement.new()
	_summary_stmt.setup(_assets, _tb, false, "日毛租金（收入）", "減：貨物成本", "＝ 營業毛利", "減：定額地租", "＝ 日淨租金收益", "", false, CARD_BAMBOO_TINT)
	mvb.add_child(_summary_stmt)

	# 右欄：在建住宅工地與雙源直投朱絲框
	var right_frame := UIPaperGridFrame.new()
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 0.76
	right_frame.setup(_assets, _tb, [])
	body_split.add_child(right_frame)
	var right_vb: VBoxContainer = right_frame.body_container()
	right_vb.add_theme_constant_override("separation", 8)

	var r_hdr := Label.new()
	r_hdr.text = "本港在建住宅工地"
	r_hdr.add_theme_font_override("font", _tb.bold_font())
	r_hdr.add_theme_font_size_override("font_size", 14)
	r_hdr.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(r_hdr)

	var r_div := UIInkDivider.new()
	r_div.setup(_assets, 8, 1)
	right_vb.add_child(r_div)

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	right_vb.add_child(fl_row)

	var fl_cap := Label.new()
	fl_cap.text = "投料船隊"
	fl_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fl_cap.add_theme_font_size_override("font_size", 13)
	fl_cap.add_theme_color_override("font_color", INK_SUB)
	fl_row.add_child(fl_cap)

	_opt_supply_fleet = OptionButton.new()
	_opt_supply_fleet.name = "OptHousingSupplyFleet"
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
	right_vb.add_child(_fleet_hint_lbl)

	var sites_scroll := ScrollContainer.new()
	sites_scroll.name = "HousingSitesScroll"
	sites_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sites_scroll.clip_contents = true
	sites_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(sites_scroll)

	_sites_vbox = VBoxContainer.new()
	_sites_vbox.name = "HousingSitesVBox"
	_sites_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sites_vbox.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(sites_scroll, _sites_vbox, 14)

	# 底部動態狀態列（初始留空，不印「就緒」）
	_status_lbl = Label.new()
	_status_lbl.name = "HousingStatusLabel"
	_status_lbl.text = ""
	_status_lbl.custom_minimum_size = Vector2(0.0, 20.0)
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _make_kpi_pill(parent: HBoxContainer, cap_txt: String, init_val: String, val_col: Color, lbl_name: String, stretch: float) -> Label:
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
	if not lbl_name.is_empty():
		val.name = lbl_name
	val.text = init_val
	val.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	hb.add_child(val)
	return val


func _make_row_style(row_idx: int, pad_h: int = 8, pad_v: int = 4) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if (row_idx % 2) == 1:
		sb.bg_color = Color(0.55, 0.42, 0.24, 0.12)
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	sb.border_color = Color(0.71, 0.65, 0.54, 0.34)
	sb.border_width_bottom = 1
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func open_modal(city_id: String, buildings_override: Variant = null) -> void:
	_city_id = city_id
	_buildings_override = buildings_override
	_selected_idx = 0
	visible = true
	refresh()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		_buildings_override = null
		modal_closed.emit()
	, UIMotion.is_instant())


func select_building(idx: int) -> void:
	_selected_idx = maxi(0, idx)
	if visible:
		_render_populated_state()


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


func _on_build_housing_pressed() -> void:
	execute_build_housing()


func execute_build_housing() -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_build_player_housing(_city_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已立項興建住宅"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_m: String = String(res.get("message", res.get("error", "立項失敗")))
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


func _set_status(msg: String, ok_tone: bool) -> void:
	if _status_lbl == null:
		return
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override("font_color", INK_PROFIT if ok_tone else INK_LOSS)


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_player_housing_data(_city_id, _buildings_override)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var city_zh: String = String(d.get("name_zh", _city_id))
	var owned_cnt: int = int(d.get("owned_count", 0))
	var bld_cnt: int = int(d.get("building_count", 0))
	_title_lbl.text = "%s · 本號民居院落" % city_zh
	_owned_count_lbl.text = "自有民居 %d 棟 · 在建 %d 處" % [owned_cnt, bld_cnt]
	var occ_bp: int = clampi(int(d.get("occupancy_ratio_bp", 0)), 0, 10000)
	var occ_pct: int = int(round(float(occ_bp) / 100.0))
	var occ_txt: String = String(d.get("occupancy_pct_text", "0%"))
	_occ_bar.set_value(occ_pct, occ_txt, "本號入住率 %s" % occ_txt)
	_occ_detail_lbl.text = "%d / %d 人" % [int(d.get("total_occupied", 0)), int(d.get("total_beds", 0))]
	_noi_lbl.text = String(d.get("total_net_noi_text", "0.00 兩/日"))
	var noi_raw: int = int(d.get("total_net_noi_raw", 0))
	_noi_lbl.add_theme_color_override("font_color", INK_PROFIT if noi_raw > 0 else (INK_LOSS if noi_raw < 0 else INK_DARK))

	var has_wh: bool = bool(d.get("has_warehouse", false))
	_no_wh_banner.visible = not has_wh

	_render_quota_and_build_quote()

	if owned_cnt == 0:
		_empty_container.visible = true
		_populated_container.visible = false
		_empty_plaque_lbl.text = "本號於%s尚無已落成自有民居，可於上方立項興建" % city_zh
	else:
		_empty_container.visible = false
		_populated_container.visible = true
		_render_populated_state()

	_render_construction_sites()
	if _active_tab_idx == 1:
		_render_acquisition_tab()


func _render_quota_and_build_quote() -> void:
	var d: Dictionary = _last_data
	var ring_counts: Dictionary = d.get("ring_counts", {}) as Dictionary
	var quota_rows: Array = d.get("zone_quota_rows", []) as Array
	var new_q_keys: Array = []
	for zr_v in quota_rows:
		new_q_keys.append(String((zr_v as Dictionary).get("zone_ring", "")))

	if new_q_keys != _zone_quota_keys or _zone_quota_cards.is_empty():
		_clear_children(_zone_quota_box)
		_zone_quota_cards.clear()
		_zone_quota_keys = new_q_keys.duplicate()
		for zi in range(quota_rows.size()):
			var zr: Dictionary = quota_rows[zi]
			var zkey: String = String(zr.get("zone_ring", ""))
			var zcard := PanelContainer.new()
			zcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			zcard.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 7, CARD_BAMBOO_TINT))
			_zone_quota_box.add_child(zcard)

			var zvb := VBoxContainer.new()
			zvb.add_theme_constant_override("separation", 3)
			zcard.add_child(zvb)

			var z_nm := Label.new()
			z_nm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_nm.add_theme_font_override("font", _tb.bold_font())
			z_nm.add_theme_font_size_override("font_size", 14)
			z_nm.add_theme_color_override("font_color", INK_DARK)
			zvb.add_child(z_nm)

			var z_rem := Label.new()
			z_rem.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_rem.add_theme_font_size_override("font_size", 13)
			z_rem.add_theme_color_override("font_color", INK_PROFIT)
			_tb.apply_bold_numeric_font(z_rem)
			zvb.add_child(z_rem)

			var z_use := Label.new()
			z_use.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_use.add_theme_font_size_override("font_size", 12)
			z_use.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(z_use)
			zvb.add_child(z_use)

			var z_lr := Label.new()
			z_lr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_lr.add_theme_font_size_override("font_size", 12)
			z_lr.add_theme_color_override("font_color", INK_BRONZE)
			_tb.apply_numeric_font(z_lr)
			zvb.add_child(z_lr)
			_zone_quota_cards[zkey] = {"z_nm": z_nm, "z_rem": z_rem, "z_use": z_use, "z_lr": z_lr}

	for zr_v2 in quota_rows:
		var zr2: Dictionary = zr_v2
		var zkey2: String = String(zr2.get("zone_ring", ""))
		var zc: Dictionary = _zone_quota_cards[zkey2]
		(zc["z_nm"] as Label).text = "%s（%d 棟）" % [String(zr2["zone_label_zh"]), int(ring_counts.get(zkey2, 0))]
		(zc["z_rem"] as Label).text = "餘 %s" % String(zr2["remaining_beds_text"])
		(zc["z_use"] as Label).text = "已建 %s / %s" % [String(zr2["used_text"]), String(zr2["capacity_text"])]
		(zc["z_lr"] as Label).text = "地租 %s" % String(zr2["land_rent_text"])

	_city_ref_lbl.text = "全城常住 %s／%s 床（空置 %s 床，佔床 %s）　平民民心 %d（%s）" % [
		_session.format_int_comma(int(d.get("city_total_population", d.get("city_occupied_beds", 0)))),
		_session.format_int_comma(int(d.get("city_total_beds", 0))),
		_session.format_int_comma(int(d.get("city_vacant_beds", 0))),
		String(d.get("city_occupancy_pct_text", "0.0%")),
		int(d.get("poor_sat_int", 0)),
		String(d.get("housing_migration_note", "—")),
	]
	var r_sched: Array = d.get("rent_schedule", []) as Array
	var new_r_keys: Array = []
	for rs_v in r_sched:
		new_r_keys.append(String((rs_v as Dictionary)["name_zh"]))
	if new_r_keys != _rent_sched_keys or _rent_sched_labels.is_empty():
		_clear_children(_rent_sched_box)
		_rent_sched_labels.clear()
		_rent_sched_keys = new_r_keys.duplicate()
		for rs_v2 in r_sched:
			var rs2: Dictionary = rs_v2
			var r_nm: String = String(rs2["name_zh"])
			var r_card := PanelContainer.new()
			r_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			r_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 4, CARD_BAMBOO_TINT))
			_rent_sched_box.add_child(r_card)
			var lbl := Label.new()
			lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_bold_numeric_font(lbl)
			r_card.add_child(lbl)
			_rent_sched_labels[r_nm] = lbl
	for rs_v3 in r_sched:
		var rs3: Dictionary = rs_v3
		var r_nm2: String = String(rs3["name_zh"])
		var r_lbl: Label = _rent_sched_labels[r_nm2]
		r_lbl.text = "%s %s" % [r_nm2, String(rs3["rate_text"])]
		r_lbl.add_theme_color_override("font_color", _ink_for_color_key(String(rs3["color_key"])))

	var bq: Dictionary = d.get("build_quote", {}) as Dictionary
	if bq.is_empty():
		_btn_build_housing.disabled = true
		UIMotion.sync_button_state(_btn_build_housing)
		return
	_build_summary_lbl.text = "標準住宅（%d 床 · 將配 %s）規費 %s · 工期 %d 天 · 地租 %s" % [
		int(bq.get("beds", 40)),
		String(bq.get("zone_label_zh", "內城")),
		String(bq.get("cash_cost_text", "—")),
		int(bq.get("build_days", 10)),
		String(bq.get("daily_land_rent_text", "—")),
	]
	_build_mats_lbl.text = "所需建材：%s" % String(bq.get("materials_summary_text", "—"))
	var can_bld: bool = bool(bq.get("can_build", false))
	var reason_s: String = String(bq.get("reason", ""))
	_btn_build_housing.disabled = not can_bld
	_btn_build_housing.tooltip_text = reason_s if not can_bld else "立項興建標準住宅"
	UIMotion.sync_button_state(_btn_build_housing)
	if not can_bld and not reason_s.is_empty():
		_set_status(reason_s, false)


func _ink_for_color_key(ck: String) -> Color:
	if "green" in ck or "profit" in ck:
		return INK_PROFIT
	if "red" in ck or "loss" in ck or "vermilion" in ck:
		return INK_LOSS
	if "bronze" in ck or "gold" in ck:
		return INK_BRONZE
	return INK_DARK


func _render_populated_state() -> void:
	var d: Dictionary = _last_data
	var buildings: Array = d.get("buildings", [])
	if buildings.is_empty():
		return
	_selected_idx = clampi(_selected_idx, 0, buildings.size() - 1)

	var new_b_keys: Array = []
	for b_v in buildings:
		new_b_keys.append(String((b_v as Dictionary).get("building_id", "")))

	if new_b_keys != _switcher_keys or _switcher_buttons.size() != buildings.size():
		_clear_children(_switcher_box)
		_switcher_buttons.clear()
		_switcher_keys = new_b_keys.duplicate()
		_last_switcher_sel = -1
		for i in range(buildings.size()):
			var sb_btn := Button.new()
			sb_btn.name = "BtnHouseIdx_%d" % i
			sb_btn.custom_minimum_size = Vector2(204.0, 32.0)
			_tb.apply_numeric_font(sb_btn)
			UIMotion.attach_button_feedback(sb_btn)
			var cap_i: int = i
			sb_btn.pressed.connect(func() -> void: select_building(cap_i))
			_switcher_box.add_child(sb_btn)
			_switcher_buttons.append(sb_btn)

	var sel_changed: bool = (_last_switcher_sel != _selected_idx)
	_last_switcher_sel = _selected_idx
	for i2 in range(buildings.size()):
		var b: Dictionary = buildings[i2]
		var sb_btn2: Button = _switcher_buttons[i2]
		sb_btn2.text = "%s · %d/%d人（%s）" % [
			String(b["zone_label_zh"]),
			int(b["occupied"]),
			int(b["beds"]),
			String(b["net_noi_text"]),
		]
		if sel_changed:
			if i2 == _selected_idx:
				_tb.style_compact_active_subtab(sb_btn2, [10, 3])
			else:
				_tb.style_compact_secondary_button(sb_btn2, [10, 3])

	var sel_b: Dictionary = buildings[_selected_idx]
	_single_title_lbl.text = "第 %d 院落 · %s（%d / %d 人 · %s）" % [
		_selected_idx + 1,
		String(sel_b["zone_label_zh"]),
		int(sel_b["occupied"]),
		int(sel_b["beds"]),
		String(sel_b["occupancy_pct_text"]),
	]
	_render_class_table(_single_rows_box, sel_b.get("class_breakdown", []))
	var s_gross_raw: int = int(sel_b.get("gross_rent_raw", 0))
	var s_lr_raw: int = int(sel_b.get("land_rent_raw", 0))
	var s_net_raw: int = int(sel_b.get("net_noi_raw", 0))
	var dec: int = GameSession.HUD_SILVER_DECIMALS
	_single_stmt.update_values(
		"%s 兩" % _session.format_money_raw(s_gross_raw, dec),
		"0.00 兩",
		"%s 兩" % _session.format_money_raw(s_gross_raw, dec),
		"-%s 兩" % _session.format_money_raw(s_lr_raw, dec),
		"內含本院落定額地租",
		"%s 兩/日" % _session.format_signed_money_raw(s_net_raw, dec),
		1 if s_net_raw > 0 else (-1 if s_net_raw < 0 else 0),
		"",
		1 if s_gross_raw > 0 else 0
	)

	_render_class_table(_summary_rows_box, d.get("summary_by_class", []))
	var t_gross_raw: int = int(d.get("total_gross_rent_raw", 0))
	var t_lr_raw: int = int(d.get("total_land_rent_raw", 0))
	var t_net_raw: int = int(d.get("total_net_noi_raw", 0))
	_summary_stmt.update_values(
		"%s 兩" % _session.format_money_raw(t_gross_raw, dec),
		"0.00 兩",
		"%s 兩" % _session.format_money_raw(t_gross_raw, dec),
		"-%s 兩" % _session.format_money_raw(t_lr_raw, dec),
		"合計本城自有民居定額地租",
		"%s 兩/日" % _session.format_signed_money_raw(t_net_raw, dec),
		1 if t_net_raw > 0 else (-1 if t_net_raw < 0 else 0),
		"",
		1 if t_gross_raw > 0 else 0
	)


func _render_class_table(box: VBoxContainer, rows: Array) -> void:
	var cache: Dictionary = _class_table_caches.get(box, {}) as Dictionary
	var cached_keys: Array = cache.get("keys", []) as Array
	var cached_rows: Array = cache.get("rows", []) as Array
	var new_keys: Array = []
	for r_v in rows:
		new_keys.append(String((r_v as Dictionary).get("name_zh", "")))

	if new_keys != cached_keys or cached_rows.size() != rows.size():
		_clear_children(box)
		cached_rows = []
		var grid := GridContainer.new()
		grid.columns = 2
		grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_theme_constant_override("h_separation", 6)
		grid.add_theme_constant_override("v_separation", 6)
		box.add_child(grid)
		for _i in range(rows.size()):
			var rp := PanelContainer.new()
			rp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			rp.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(7, 5, CARD_BAMBOO_TINT))
			grid.add_child(rp)

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 2)
			rp.add_child(cvb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 4)
			cvb.add_child(top_hb)

			var nm := Label.new()
			nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			nm.add_theme_font_override("font", _tb.bold_font())
			nm.add_theme_font_size_override("font_size", 13)
			nm.add_theme_color_override("font_color", INK_DARK)
			top_hb.add_child(nm)

			var cnt_l := Label.new()
			cnt_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			cnt_l.add_theme_font_size_override("font_size", 13)
			cnt_l.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_numeric_font(cnt_l)
			top_hb.add_child(cnt_l)

			var bot_hb := HBoxContainer.new()
			bot_hb.add_theme_constant_override("separation", 4)
			cvb.add_child(bot_hb)

			var rate_l := Label.new()
			rate_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			rate_l.add_theme_font_size_override("font_size", 12)
			rate_l.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(rate_l)
			bot_hb.add_child(rate_l)

			var sub_l := Label.new()
			sub_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			sub_l.add_theme_font_size_override("font_size", 13)
			sub_l.add_theme_color_override("font_color", INK_PROFIT)
			_tb.apply_bold_numeric_font(sub_l)
			bot_hb.add_child(sub_l)
			cached_rows.append({"nm": nm, "rate_l": rate_l, "cnt_l": cnt_l, "sub_l": sub_l})
		_class_table_caches[box] = {"keys": new_keys.duplicate(), "rows": cached_rows}

	for i2 in range(rows.size()):
		var r2: Dictionary = rows[i2]
		var cr: Dictionary = cached_rows[i2]
		(cr["nm"] as Label).text = String(r2["name_zh"])
		(cr["rate_l"] as Label).text = "%s/日" % String(r2["rate_text"])
		(cr["cnt_l"] as Label).text = "%d 人" % int(r2["count"])
		(cr["sub_l"] as Label).text = String(r2["subtotal_text"])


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
		if not _site_keys.is_empty() or _sites_vbox.get_child_count() == 0:
			_clear_children(_sites_vbox)
			_supply_wh_buttons.clear()
			_supply_fleet_buttons.clear()
			_site_cards.clear()
			_site_keys = []
			var none_card := PanelContainer.new()
			none_card.name = "HousingNoSitesCard"
			none_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 12, CARD_BAMBOO_TINT))
			var none_l := Label.new()
			none_l.text = "本港目前無進行中之住宅建案工地"
			none_l.add_theme_font_size_override("font_size", 13)
			none_l.add_theme_color_override("font_color", INK_SUB)
			none_card.add_child(none_l)
			_sites_vbox.add_child(none_card)
		return

	if new_site_keys != _site_keys or _site_cards.is_empty():
		_clear_children(_sites_vbox)
		_supply_wh_buttons.clear()
		_supply_fleet_buttons.clear()
		_site_cards.clear()
		_site_keys = new_site_keys.duplicate()
		for si in range(sites.size()):
			var s: Dictionary = sites[si]
			var sid: String = String(s["project_id"])
			var is_gathering: bool = String(s["status"]) == "gathering_materials"

			var card := PanelContainer.new()
			card.name = "HousingSiteCard_%s" % sid
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
			_sites_vbox.add_child(card)

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 6)
			card.add_child(cvb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(top_hb)

			var seal := UISealBadge.new()
			seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			seal.setup(_assets, _tb, "待料" if is_gathering else "施工", 32)
			top_hb.add_child(seal)

			var ttl := Label.new()
			ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl.clip_text = true
			ttl.add_theme_font_override("font", _tb.bold_font())
			ttl.add_theme_font_size_override("font_size", 14)
			ttl.add_theme_color_override("font_color", INK_DARK)
			top_hb.add_child(ttl)

			var st_lbl := Label.new()
			st_lbl.add_theme_font_override("font", _tb.bold_font())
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
				mslot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4, CARD_BAMBOO_TINT))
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
			b_wh.name = "BtnSupplyHousingWh_%s" % sid
			b_wh.text = "商棧投料"
			b_wh.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_wh.custom_minimum_size = Vector2(0.0, 32.0)
			_tb.style_compact_primary_button(b_wh, [10, 3])
			UIMotion.attach_button_feedback(b_wh)
			var cap_sid_w: String = sid
			b_wh.pressed.connect(func() -> void: execute_supply_site(cap_sid_w, false))
			act_hb.add_child(b_wh)

			var b_fl := Button.new()
			b_fl.name = "BtnSupplyHousingFleet_%s" % sid
			b_fl.text = "船艙投料"
			b_fl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_fl.custom_minimum_size = Vector2(0.0, 32.0)
			_tb.style_compact_secondary_button(b_fl, [10, 3])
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
			(sc["seal"] as UISealBadge).set_seal_text("待料" if is_gathering2 else "施工")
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
		"owned_count_label": _owned_count_lbl,
		"noi_label": _noi_lbl,
		"empty_container": _empty_container,
		"populated_container": _populated_container,
		"switcher_box": _switcher_box,
		"single_totals_label": _single_stmt,
		"summary_totals_label": _summary_stmt,
		"btn_build_housing": _btn_build_housing,
		"btn_go_warehouse": _btn_go_wh,
		"opt_supply_fleet": _opt_supply_fleet,
		"supply_wh_buttons": _supply_wh_buttons,
		"supply_fleet_buttons": _supply_fleet_buttons,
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
	var res: Dictionary = _session.execute_property_acquisition(_city_id, "housing", target_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已完成民宅過戶"))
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
	var rows: Array = _session.list_acquirable_properties(_city_id, "housing")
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
			card.name = "AcqHsRow_%d" % i
			card.add_theme_stylebox_override("panel", _make_row_style(i, 12, 8))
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
			btn.name = "BtnAcqHs_%s" % tid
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
		(cache["card"] as PanelContainer).add_theme_stylebox_override("panel", _make_row_style(i, 12, 8))
		(cache["title"] as Label).text = "%s　%s" % [String(r.get("title_zh", "民宅")), String(r.get("owner_label_zh", "民間坊廂產籍"))]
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

