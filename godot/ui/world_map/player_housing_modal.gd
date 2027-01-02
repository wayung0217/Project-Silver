extends Control
## G34C「本號民居院落彈窗」去 AI 感雙分頁重構（x=40, y=80, w=1480, h=960）：
## 1. 清空標題木匾目錄副標，移除空態雙大教學卡與宣紙內層層灰底套框，改用 UIInkDivider 與三級留白；
## 2. 所有可見文字清零斜線、管道符、黑名單廢字與 .0 尾綴，規則收入 Tooltip；
## 3. 100% 保留全部 signals、get_controls() 既有鍵名、TAB_SINGLE/TAB_CITYWIDE 雙分頁與 M7-3 跨 Tick 物件池。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(city_id: String)
signal city_build_requested(city_id: String, kind: String, sub_id: String)

const Settlement = preload("res://core/economy/settlement.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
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
const SCROLL_GUTTER_PX: int = 16
const TAB_SINGLE: int = 0
const TAB_CITYWIDE: int = 1
const CARD_BAMBOO_TINT: Color = Color(0.95, 0.93, 0.89, 1.0)
const CARD_INNER_TINT: Color = Color(0.93, 0.89, 0.81, 1.0)
const CARD_DISTRESSED_TINT: Color = Color(0.95, 0.87, 0.85, 1.0)
const CARD_OK_TINT: Color = Color(0.86, 0.92, 0.85, 1.0)
const INK_DARK: Color = Color("#2B2623")
const INK_SUB: Color = Color("#5C4938")
const INK_PROFIT: Color = Color("#26593C")
const INK_LOSS: Color = Color("#8E261E")
const INK_BRONZE: Color = Color("#6E5229")

const HS_CLASS_ORDER: Array[int] = [
	Settlement.ResidentClass.POOR,
	Settlement.ResidentClass.MIDDLE,
	Settlement.ResidentClass.ELITE,
	Settlement.ResidentClass.RICH,
]
const HS_CLASS_LABELS_ZH: Dictionary = {
	Settlement.ResidentClass.POOR: "貧民",
	Settlement.ResidentClass.MIDDLE: "中產",
	Settlement.ResidentClass.ELITE: "精英",
	Settlement.ResidentClass.RICH: "富戶",
}

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _buildings_override: Variant = null
var _selected_idx: int = 0
var _selected_building_id: String = ""
var _selected_fleet_id: String = ""
var _active_tab_idx: int = TAB_SINGLE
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

# Tab 0: 本建築
var _single_panel: UIPaperGridFrame = null
var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _empty_stat_vals: Array[Label] = []
var _populated_container: VBoxContainer = null
var _single_scroll: ScrollContainer = null
var _btn_hs_prev: Button = null
var _btn_hs_next: Button = null
var _opt_single_hs: OptionButton = null
var _single_index_lbl: Label = null
var _switcher_box: HBoxContainer = null
var _switcher_keys: Array = []
var _switcher_buttons: Array = []
var _last_switcher_sel: int = -1
var _single_title_lbl: Label = null
var _single_zone_lbl: Label = null
var _single_seal: UISealBadge = null
var _single_bed_bar: UIPhysicalBar = null
var _single_bed_lbl: Label = null
var _single_rows_box: VBoxContainer = null
var _single_stmt: UIIncomeStatement = null

# Tab 1: 全城物業（含本號彙總、全城四階人口與空床、三圈配額、立項新建、在建工地與併購清單）
var _citywide_panel: Control = null
var _citywide_scroll: ScrollContainer = null
var _citywide_vbox: VBoxContainer = null
var _citywide_top_summary_lbl: Label = null
var _btn_toggle_new_build: Button = null
var _new_build_section: VBoxContainer = null
var _new_build_expanded: bool = false
var _sites_section: VBoxContainer = null
var _sites_div: UIInkDivider = null
var _citywide_owned_kpi_lbl: Label = null
var _citywide_city_kpi_lbl: Label = null
var _citywide_pop_rows_box: VBoxContainer = null
var _citywide_pop_row_cache: Array = []
var _summary_rows_box: VBoxContainer = null
var _summary_stmt: UIIncomeStatement = null

var _zone_quota_box: HBoxContainer = null
var _city_ref_lbl: Label = null
var _rent_sched_box: HBoxContainer = null
var _build_summary_lbl: Label = null
var _build_mats_lbl: Label = null
var _btn_build_housing: Button = null
var _btn_build_housing_grid: Button = null

var _opt_supply_fleet: OptionButton = null
var _fleet_hint_lbl: Label = null
var _sites_vbox: VBoxContainer = null
var _supply_wh_buttons: Dictionary = {}
var _supply_fleet_buttons: Dictionary = {}
var _zone_quota_keys: Array = []
var _zone_quota_cards: Dictionary = {}
var _rent_sched_keys: Array = []
var _rent_sched_labels: Dictionary = {}
var _class_table_caches: Dictionary = {}
var _site_keys: Array = []
var _site_cards: Dictionary = {}

var _acq_panel: UIPaperGridFrame = null
var _acq_hdr_lbl: Label = null
var _acq_toggle_btn: Button = null
var _acq_body_wrap: VBoxContainer = null
var _acq_expanded: bool = false
var _acq_scroll: ScrollContainer = null
var _acq_vbox: VBoxContainer = null
var _acq_empty_lbl: Label = null
var _acq_row_keys: Array = []
var _acq_row_cache: Dictionary = {}
var _acq_buttons: Dictionary = {}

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
	_root_vbox.add_theme_constant_override("separation", 6)
	_frame_panel.add_child(_root_vbox)

	# 置頂烏木嵌銅標題木匾（僅城市名，無目錄副標，古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "民居院落", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "PlayerHousingTitle"
	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnClosePlayerHousing"
		btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	# 精簡 KPI 列（位於主木框上，不套娃於宣紙框內）
	var kpi_row := HBoxContainer.new()
	kpi_row.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(kpi_row)

	_owned_count_lbl = _make_kpi_pill(kpi_row, "物業概況", "自有民居（0）　在建（0）", INK_DARK, "OwnedHousingCountLabel", 0.96)

	var occ_card := PanelContainer.new()
	occ_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	occ_card.size_flags_stretch_ratio = 1.24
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
	_occ_detail_lbl.text = "已住 0　共 0 床"
	_occ_detail_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_occ_detail_lbl.add_theme_font_size_override("font_size", 14)
	_occ_detail_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_occ_detail_lbl)
	occ_hb.add_child(_occ_detail_lbl)

	_noi_lbl = _make_kpi_pill(kpi_row, "每日淨租金", "每日 0.00 兩", INK_DARK, "HousingNetNoiLabel", 0.90)

	# 尚未設商棧引導列
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "HousingNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 4, CARD_BAMBOO_TINT))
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
	_tb.style_compact_primary_button(_btn_go_wh, [12, 3])
	UIMotion.attach_button_feedback(_btn_go_wh)
	_btn_go_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	nwh_hb.add_child(_btn_go_wh)

	# 雙分頁：本建築 / 全城物業
	_tab_bar = UITabBar.new()
	_tab_bar.name = "HousingModalTabBar"
	_tab_bar.setup(_assets, _tb, [
		{"id": "single", "label": "本建築"},
		{"id": "citywide", "label": "全城物業"},
	], 0, true, 32, 15)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: switch_tab(idx))
	_root_vbox.add_child(_tab_bar)

	_build_tab_single()
	_build_tab_citywide()

	# 底部動態狀態列（初始留空）
	_status_lbl = Label.new()
	_status_lbl.name = "HousingStatusLabel"
	_status_lbl.text = ""
	_status_lbl.custom_minimum_size = Vector2(0.0, 20.0)
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _build_tab_single() -> void:
	_single_panel = UIPaperGridFrame.new()
	_single_panel.name = "HousingSinglePanel"
	_single_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_single_panel.setup(_assets, _tb, [])
	_root_vbox.add_child(_single_panel)

	var host: VBoxContainer = _single_panel.body_container()
	host.add_theme_constant_override("separation", 10)

	# 空置狀態容器（素宣落墨：朱印紋章＋簡明標題＋一句引導語＋主按鈕，零灰框套娃、零說教廢卡）
	_empty_container = VBoxContainer.new()
	_empty_container.name = "HousingEmptyStateContainer"
	_empty_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_container.alignment = BoxContainer.ALIGNMENT_CENTER
	_empty_container.add_theme_constant_override("separation", 18)
	host.add_child(_empty_container)

	var empty_wrap := VBoxContainer.new()
	empty_wrap.custom_minimum_size = Vector2(1240.0, 0.0)
	empty_wrap.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	empty_wrap.alignment = BoxContainer.ALIGNMENT_CENTER
	empty_wrap.add_theme_constant_override("separation", 20)
	_empty_container.add_child(empty_wrap)

	var e_div_top := UIInkDivider.new()
	e_div_top.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_top)

	var e_icon_hb := HBoxContainer.new()
	e_icon_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	empty_wrap.add_child(e_icon_hb)
	var e_icon := TextureRect.new()
	e_icon.name = "HousingEmptyVignette"
	e_icon.texture = _assets.get_texture("UI_Empty_Vignette_DeedBox")
	e_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	e_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	e_icon.custom_minimum_size = Vector2(152.0, 152.0)
	e_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	e_icon.add_to_group("ui_decorative")
	e_icon_hb.add_child(e_icon)

	var e_title := Label.new()
	e_title.text = "暫無本號民居院落"
	e_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	e_title.add_theme_font_override("font", _tb.bold_font())
	e_title.add_theme_font_size_override("font_size", 24)
	e_title.add_theme_color_override("font_color", INK_DARK)
	empty_wrap.add_child(e_title)

	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本港尚無本號已落成院落，可於「全城物業」興建或併購"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_empty_plaque_lbl.tooltip_text = "內城優先滿租，定額地租依圈層每日固定扣繳"
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 16)
	_empty_plaque_lbl.add_theme_color_override("font_color", INK_SUB)
	empty_wrap.add_child(_empty_plaque_lbl)

	var go_cw_hb := HBoxContainer.new()
	go_cw_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	empty_wrap.add_child(go_cw_hb)
	var btn_empty_go_cw := Button.new()
	btn_empty_go_cw.name = "BtnHousingEmptyGoCitywide"
	btn_empty_go_cw.text = "前往全城物業"
	btn_empty_go_cw.tooltip_text = "切換至全城物業查看三圈配額與立項興建（內城優先滿租，定額地租每日按圈層扣繳，空床亦須計租）"
	btn_empty_go_cw.custom_minimum_size = Vector2(220.0, 44.0)
	btn_empty_go_cw.add_theme_font_size_override("font_size", 16)
	_tb.style_compact_primary_button(btn_empty_go_cw, [20, 8])
	UIMotion.attach_button_feedback(btn_empty_go_cw)
	btn_empty_go_cw.pressed.connect(func() -> void: switch_tab(TAB_CITYWIDE))
	go_cw_hb.add_child(btn_empty_go_cw)

	var e_div_mid := UIInkDivider.new()
	e_div_mid.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_mid)

	var e_stats_row := HBoxContainer.new()
	e_stats_row.name = "HousingEmptyLiveStatsRow"
	e_stats_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e_stats_row.add_theme_constant_override("separation", 24)
	empty_wrap.add_child(e_stats_row)
	_empty_stat_vals.clear()
	for cap_s in ["全城常住人口", "全城總床位", "全城空置床位", "全城入住率"]:
		var svb := VBoxContainer.new()
		svb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		svb.alignment = BoxContainer.ALIGNMENT_CENTER
		svb.add_theme_constant_override("separation", 6)
		var cl := Label.new()
		cl.text = cap_s
		cl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		cl.add_theme_font_size_override("font_size", 14)
		cl.add_theme_color_override("font_color", INK_SUB)
		svb.add_child(cl)
		var vl := Label.new()
		vl.text = "—"
		vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		vl.add_theme_font_size_override("font_size", 22)
		vl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_bold_numeric_font(vl)
		svb.add_child(vl)
		_empty_stat_vals.append(vl)
		e_stats_row.add_child(svb)

	var e_div_bot := UIInkDivider.new()
	e_div_bot.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_bot)

	var e_rings_row := HBoxContainer.new()
	e_rings_row.name = "HousingEmptyRingStatsRow"
	e_rings_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e_rings_row.add_theme_constant_override("separation", 24)
	empty_wrap.add_child(e_rings_row)
	for rc_i in range(3):
		var rvb := VBoxContainer.new()
		rvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		rvb.alignment = BoxContainer.ALIGNMENT_CENTER
		rvb.add_theme_constant_override("separation", 6)
		var rl := Label.new()
		rl.text = ["內城", "外城", "郊區"][rc_i]
		rl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		rl.add_theme_font_size_override("font_size", 14)
		rl.add_theme_color_override("font_color", INK_BRONZE)
		rvb.add_child(rl)
		var rvl := Label.new()
		rvl.text = "—"
		rvl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		rvl.add_theme_font_size_override("font_size", 16)
		rvl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_numeric_font(rvl)
		rvb.add_child(rvl)
		_empty_stat_vals.append(rvl)
		e_rings_row.add_child(rvb)

	var e_div_end := UIInkDivider.new()
	e_div_end.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_end)

	# 有物業單棟視圖容器（保留 get_controls()["populated_container"]）
	_populated_container = VBoxContainer.new()
	_populated_container.name = "HousingPopulatedStateContainer"
	_populated_container.visible = false
	_populated_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_populated_container.add_theme_constant_override("separation", 8)
	host.add_child(_populated_container)

	_single_scroll = ScrollContainer.new()
	_single_scroll.name = "HousingSingleScroll"
	_single_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_single_scroll.clip_contents = true
	_single_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_populated_container.add_child(_single_scroll)

	var s_body := VBoxContainer.new()
	s_body.name = "HousingSingleBody"
	s_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s_body.add_theme_constant_override("separation", 18)
	_tb.wrap_scroll_content(_single_scroll, s_body, SCROLL_GUTTER_PX)

	# 頂部同城院落切換列（直接落墨素宣紙）
	var nav_vb := VBoxContainer.new()
	nav_vb.add_theme_constant_override("separation", 10)
	s_body.add_child(nav_vb)

	var nav_hb := HBoxContainer.new()
	nav_hb.add_theme_constant_override("separation", 10)
	nav_vb.add_child(nav_hb)

	var ttl_vb := VBoxContainer.new()
	ttl_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ttl_vb.add_theme_constant_override("separation", 2)
	nav_hb.add_child(ttl_vb)

	_single_title_lbl = Label.new()
	_single_title_lbl.text = "選定院落明細"
	_single_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_single_title_lbl.add_theme_font_size_override("font_size", 18)
	_single_title_lbl.add_theme_color_override("font_color", INK_DARK)
	ttl_vb.add_child(_single_title_lbl)

	_single_zone_lbl = Label.new()
	_single_zone_lbl.text = "地段：內城"
	_single_zone_lbl.add_theme_font_size_override("font_size", 13)
	_single_zone_lbl.add_theme_color_override("font_color", INK_BRONZE)
	ttl_vb.add_child(_single_zone_lbl)

	_single_seal = UISealBadge.new()
	_single_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_single_seal.setup(_assets, _tb, "在租", 36)
	nav_hb.add_child(_single_seal)

	_btn_hs_prev = Button.new()
	_btn_hs_prev.name = "BtnHsPrev"
	_btn_hs_prev.text = "上一棟"
	_btn_hs_prev.custom_minimum_size = Vector2(74.0, 34.0)
	_btn_hs_prev.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_hs_prev, [10, 4])
	UIMotion.attach_button_feedback(_btn_hs_prev)
	_btn_hs_prev.pressed.connect(func() -> void: _step_building(-1))
	nav_hb.add_child(_btn_hs_prev)

	_opt_single_hs = OptionButton.new()
	_opt_single_hs.name = "OptSingleHousing"
	_opt_single_hs.custom_minimum_size = Vector2(240.0, 34.0)
	_opt_single_hs.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_style_parchment_option_button(_opt_single_hs)
	_opt_single_hs.item_selected.connect(_on_single_hs_selected)
	nav_hb.add_child(_opt_single_hs)

	_btn_hs_next = Button.new()
	_btn_hs_next.name = "BtnHsNext"
	_btn_hs_next.text = "下一棟"
	_btn_hs_next.custom_minimum_size = Vector2(74.0, 34.0)
	_btn_hs_next.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_hs_next, [10, 4])
	UIMotion.attach_button_feedback(_btn_hs_next)
	_btn_hs_next.pressed.connect(func() -> void: _step_building(1))
	nav_hb.add_child(_btn_hs_next)

	_single_index_lbl = Label.new()
	_single_index_lbl.text = "第 1 棟　共 1 棟"
	_single_index_lbl.custom_minimum_size = Vector2(104.0, 0.0)
	_single_index_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_single_index_lbl.add_theme_font_size_override("font_size", 13)
	_single_index_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_bold_numeric_font(_single_index_lbl)
	nav_hb.add_child(_single_index_lbl)

	var nav_div := UIInkDivider.new()
	nav_div.setup(_assets, 8, 2)
	s_body.add_child(nav_div)

	# 標準 40 床入住條（直接落墨素宣紙）
	var bed_vb := VBoxContainer.new()
	bed_vb.name = "HousingSingleOccupancyCard"
	bed_vb.add_theme_constant_override("separation", 8)
	s_body.add_child(bed_vb)

	var bed_hdr_hb := HBoxContainer.new()
	bed_hdr_hb.add_theme_constant_override("separation", 10)
	bed_vb.add_child(bed_hdr_hb)
	var bed_hdr := Label.new()
	bed_hdr.text = "院落床位入住實況"
	bed_hdr.add_theme_font_override("font", _tb.bold_font())
	bed_hdr.add_theme_font_size_override("font_size", 15)
	bed_hdr.add_theme_color_override("font_color", INK_DARK)
	bed_hdr_hb.add_child(bed_hdr)
	_single_bed_lbl = Label.new()
	_single_bed_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_bed_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_single_bed_lbl.text = "已住 0　共 40 床"
	_single_bed_lbl.add_theme_font_size_override("font_size", 15)
	_single_bed_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_single_bed_lbl)
	bed_hdr_hb.add_child(_single_bed_lbl)

	_single_bed_bar = UIPhysicalBar.new()
	_single_bed_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_bed_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "0%", "本棟床位入住率", 20, false, 56)
	bed_vb.add_child(_single_bed_bar)

	var bed_div := UIInkDivider.new()
	bed_div.setup(_assets, 8, 2)
	s_body.add_child(bed_div)

	# 雙欄並排：本棟住戶階層明細 ＋ 日租金損益表（直接落墨素宣紙，無套娃灰底卡）
	var det_split := HBoxContainer.new()
	det_split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	det_split.add_theme_constant_override("separation", 28)
	s_body.add_child(det_split)

	var cls_vb := VBoxContainer.new()
	cls_vb.name = "HousingSingleClassCard"
	cls_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cls_vb.size_flags_stretch_ratio = 1.24
	cls_vb.add_theme_constant_override("separation", 8)
	det_split.add_child(cls_vb)

	var cls_hdr := Label.new()
	cls_hdr.text = "本棟住戶階層明細"
	cls_hdr.mouse_filter = Control.MOUSE_FILTER_PASS
	cls_hdr.tooltip_text = "住戶按富戶、精英、中產、貧民順序優先入駐高地段院落"
	cls_hdr.add_theme_font_override("font", _tb.bold_font())
	cls_hdr.add_theme_font_size_override("font_size", 15)
	cls_hdr.add_theme_color_override("font_color", INK_DARK)
	cls_vb.add_child(cls_hdr)

	var cls_div := UIInkDivider.new()
	cls_div.setup(_assets, 8, 1)
	cls_vb.add_child(cls_div)

	_single_rows_box = VBoxContainer.new()
	_single_rows_box.add_theme_constant_override("separation", 10)
	cls_vb.add_child(_single_rows_box)

	var pnl_vb := VBoxContainer.new()
	pnl_vb.name = "HousingSinglePnlCard"
	pnl_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pnl_vb.size_flags_stretch_ratio = 0.88
	pnl_vb.add_theme_constant_override("separation", 8)
	det_split.add_child(pnl_vb)

	var pnl_hdr := Label.new()
	pnl_hdr.text = "本棟每日損益"
	pnl_hdr.mouse_filter = Control.MOUSE_FILTER_PASS
	pnl_hdr.tooltip_text = "定額地租按圈層每日扣繳，空置床位仍須照繳地租；住戶按富戶、精英、中產、貧民順序優先入駐高地段院落"
	pnl_hdr.add_theme_font_override("font", _tb.bold_font())
	pnl_hdr.add_theme_font_size_override("font_size", 15)
	pnl_hdr.add_theme_color_override("font_color", INK_DARK)
	pnl_vb.add_child(pnl_hdr)

	var pnl_div := UIInkDivider.new()
	pnl_div.setup(_assets, 8, 1)
	pnl_vb.add_child(pnl_div)

	_single_stmt = UIIncomeStatement.new()
	_single_stmt.tooltip_text = pnl_hdr.tooltip_text
	_single_stmt.setup(_assets, _tb, false, "日租金收入", "減：貨物成本", "＝ 營業毛利", "減：定額地租", "＝ 本棟日淨收益", "", false, CARD_INNER_TINT)
	pnl_vb.add_child(_single_stmt)

	var act_div := UIInkDivider.new()
	act_div.setup(_assets, 8, 2)
	s_body.add_child(act_div)

	# 第三段：統一底部動作列（移除重複跳轉全城物業鈕）
	var hs_act_hb := HBoxContainer.new()
	hs_act_hb.name = "HousingSingleActionStrip"
	hs_act_hb.alignment = BoxContainer.ALIGNMENT_END
	hs_act_hb.add_theme_constant_override("separation", 12)
	s_body.add_child(hs_act_hb)
	var btn_hs_wh := Button.new()
	btn_hs_wh.name = "BtnSingleHsOpenWh"
	btn_hs_wh.text = "查看本港商棧"
	btn_hs_wh.custom_minimum_size = Vector2(132.0, 34.0)
	btn_hs_wh.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_hs_wh, [10, 4])
	UIMotion.attach_button_feedback(btn_hs_wh)
	btn_hs_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	hs_act_hb.add_child(btn_hs_wh)


func _build_tab_citywide() -> void:
	_citywide_panel = VBoxContainer.new()
	_citywide_panel.name = "HousingCitywideTabPanel"
	_citywide_panel.visible = false
	_citywide_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_citywide_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_citywide_panel.add_theme_constant_override("separation", 6)
	_root_vbox.add_child(_citywide_panel)

	var cw_shell := UIPaperGridFrame.new()
	cw_shell.name = "HousingOwnedSummaryFrame"
	cw_shell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cw_shell.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cw_shell.setup(_assets, _tb, [])
	_citywide_panel.add_child(cw_shell)

	_citywide_scroll = ScrollContainer.new()
	_citywide_scroll.name = "HousingCitywideScroll"
	_citywide_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_citywide_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_citywide_scroll.clip_contents = true
	_citywide_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	cw_shell.body_container().add_child(_citywide_scroll)

	_citywide_vbox = VBoxContainer.new()
	_citywide_vbox.name = "HousingCitywideVBox"
	_citywide_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_citywide_vbox.add_theme_constant_override("separation", 12)
	_tb.wrap_scroll_content(_citywide_scroll, _citywide_vbox, SCROLL_GUTTER_PX)

	# 頂部一行總覽＋單一新增營建入口按鈕
	var top_sum_hb := HBoxContainer.new()
	top_sum_hb.add_theme_constant_override("separation", 12)
	_citywide_vbox.add_child(top_sum_hb)

	_citywide_top_summary_lbl = Label.new()
	_citywide_top_summary_lbl.name = "HousingCitywideTopSummaryLabel"
	_citywide_top_summary_lbl.text = "本號現有清單"
	_citywide_top_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_citywide_top_summary_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_citywide_top_summary_lbl.add_theme_font_override("font", _tb.bold_font())
	_citywide_top_summary_lbl.add_theme_font_size_override("font_size", 15)
	_citywide_top_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	top_sum_hb.add_child(_citywide_top_summary_lbl)

	_btn_toggle_new_build = Button.new()
	_btn_toggle_new_build.name = "BtnHsToggleNewBuild"
	_btn_toggle_new_build.text = "新增營建"
	_btn_toggle_new_build.custom_minimum_size = Vector2(104.0, 32.0)
	_btn_toggle_new_build.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_btn_toggle_new_build, [12, 4])
	UIMotion.attach_button_feedback(_btn_toggle_new_build)
	_btn_toggle_new_build.pressed.connect(func() -> void:
		_new_build_expanded = not _new_build_expanded
		if _new_build_section != null:
			_new_build_section.visible = _new_build_expanded
		_btn_toggle_new_build.text = "收合營建" if _new_build_expanded else "新增營建"
	)
	top_sum_hb.add_child(_btn_toggle_new_build)

	# 折疊式新增營建區（新建標準住宅立項＋三圈配額與地租參考）
	_new_build_section = VBoxContainer.new()
	_new_build_section.name = "HousingNewBuildSection"
	_new_build_section.visible = false
	_new_build_section.add_theme_constant_override("separation", 10)
	_citywide_vbox.add_child(_new_build_section)

	var b_hdr := Label.new()
	b_hdr.text = "新建標準住宅立項（40 床）"
	b_hdr.add_theme_font_override("font", _tb.bold_font())
	b_hdr.add_theme_font_size_override("font_size", 14)
	b_hdr.add_theme_color_override("font_color", INK_BRONZE)
	_new_build_section.add_child(b_hdr)

	var b_hb := HBoxContainer.new()
	b_hb.add_theme_constant_override("separation", 12)
	_new_build_section.add_child(b_hb)

	var b_info_vb := VBoxContainer.new()
	b_info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_info_vb.add_theme_constant_override("separation", 4)
	b_hb.add_child(b_info_vb)

	_build_summary_lbl = Label.new()
	_build_summary_lbl.text = "標準住宅（40 床）　工期 10 天"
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

	var b_btn_hb := HBoxContainer.new()
	b_btn_hb.add_theme_constant_override("separation", 8)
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

	_btn_build_housing_grid = Button.new()
	_btn_build_housing_grid.name = "BtnBuildHousingOnGrid"
	_btn_build_housing_grid.text = "城內選址"
	_btn_build_housing_grid.tooltip_text = "返回城內景並進入營建模式親自選定宅基地"
	_btn_build_housing_grid.custom_minimum_size = Vector2(96.0, 36.0)
	_btn_build_housing_grid.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_build_housing_grid, [10, 4], "full")
	UIMotion.attach_button_feedback(_btn_build_housing_grid)
	_btn_build_housing_grid.pressed.connect(func() -> void: city_build_requested.emit(_city_id, "housing", ""))
	b_btn_hb.add_child(_btn_build_housing_grid)

	_zone_quota_box = HBoxContainer.new()
	_zone_quota_box.add_theme_constant_override("separation", 18)
	_new_build_section.add_child(_zone_quota_box)

	_rent_sched_box = HBoxContainer.new()
	_rent_sched_box.add_theme_constant_override("separation", 14)
	_new_build_section.add_child(_rent_sched_box)

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 1)
	_citywide_vbox.add_child(top_div)

	# 第一區：本號現有清單（雙欄無框落墨：本號物業彙總＋全城四階人口與空床總覽）
	var ov_split := HBoxContainer.new()
	ov_split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ov_split.add_theme_constant_override("separation", 24)
	_citywide_vbox.add_child(ov_split)

	var mvb := VBoxContainer.new()
	mvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mvb.size_flags_stretch_ratio = 1.04
	mvb.add_theme_constant_override("separation", 8)
	ov_split.add_child(mvb)

	var m_hdr := Label.new()
	m_hdr.text = "本號全城物業彙總"
	m_hdr.add_theme_font_override("font", _tb.bold_font())
	m_hdr.add_theme_font_size_override("font_size", 14)
	m_hdr.add_theme_color_override("font_color", INK_DARK)
	mvb.add_child(m_hdr)

	var m_div := UIInkDivider.new()
	m_div.setup(_assets, 8, 1)
	mvb.add_child(m_div)

	_citywide_owned_kpi_lbl = Label.new()
	_citywide_owned_kpi_lbl.text = "自有民居（0）　總床位 0 床　淨收益 每日 0.00 兩"
	_citywide_owned_kpi_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_citywide_owned_kpi_lbl.add_theme_font_size_override("font_size", 13)
	_citywide_owned_kpi_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_citywide_owned_kpi_lbl)
	mvb.add_child(_citywide_owned_kpi_lbl)

	_summary_rows_box = VBoxContainer.new()
	_summary_rows_box.add_theme_constant_override("separation", 6)
	mvb.add_child(_summary_rows_box)

	_summary_stmt = UIIncomeStatement.new()
	_summary_stmt.setup(_assets, _tb, false, "日租金總收入", "減：貨物成本", "＝ 營業毛利", "減：定額地租總額", "＝ 本城日淨收益", "", false, CARD_INNER_TINT)
	mvb.add_child(_summary_stmt)

	var pvb := VBoxContainer.new()
	pvb.name = "HousingCityPopSection"
	pvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pvb.size_flags_stretch_ratio = 1.0
	pvb.add_theme_constant_override("separation", 8)
	ov_split.add_child(pvb)

	var p_hdr := Label.new()
	p_hdr.text = "全城四階人口與空床總覽"
	p_hdr.add_theme_font_override("font", _tb.bold_font())
	p_hdr.add_theme_font_size_override("font_size", 14)
	p_hdr.add_theme_color_override("font_color", INK_DARK)
	pvb.add_child(p_hdr)

	var p_div := UIInkDivider.new()
	p_div.setup(_assets, 8, 1)
	pvb.add_child(p_div)

	_citywide_city_kpi_lbl = Label.new()
	_citywide_city_kpi_lbl.text = "全城常住 0　床位 0　空置 0"
	_citywide_city_kpi_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_citywide_city_kpi_lbl.add_theme_font_size_override("font_size", 13)
	_citywide_city_kpi_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_citywide_city_kpi_lbl)
	pvb.add_child(_citywide_city_kpi_lbl)

	_citywide_pop_rows_box = VBoxContainer.new()
	_citywide_pop_rows_box.add_theme_constant_override("separation", 8)
	pvb.add_child(_citywide_pop_rows_box)

	_city_ref_lbl = Label.new()
	_city_ref_lbl.text = "貧民民心：—"
	_city_ref_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_city_ref_lbl.add_theme_font_size_override("font_size", 12)
	_city_ref_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_city_ref_lbl)
	pvb.add_child(_city_ref_lbl)

	# 第二區：在建工地（無在建項目時自動隱藏）
	_sites_div = UIInkDivider.new()
	_sites_div.setup(_assets, 8, 2)
	_sites_div.visible = false
	_citywide_vbox.add_child(_sites_div)

	_sites_section = VBoxContainer.new()
	_sites_section.name = "HousingSitesSection"
	_sites_section.visible = false
	_sites_section.add_theme_constant_override("separation", 8)
	_citywide_vbox.add_child(_sites_section)

	var r_hdr := Label.new()
	r_hdr.text = "在建工地"
	r_hdr.add_theme_font_override("font", _tb.bold_font())
	r_hdr.add_theme_font_size_override("font_size", 15)
	r_hdr.add_theme_color_override("font_color", INK_DARK)
	_sites_section.add_child(r_hdr)

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	_sites_section.add_child(fl_row)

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
	_style_parchment_option_button(_opt_supply_fleet)
	_opt_supply_fleet.item_selected.connect(_on_supply_fleet_selected)
	fl_row.add_child(_opt_supply_fleet)

	_fleet_hint_lbl = Label.new()
	_fleet_hint_lbl.visible = false
	_fleet_hint_lbl.text = ""
	_fleet_hint_lbl.add_theme_font_size_override("font_size", 12)
	_fleet_hint_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_fleet_hint_lbl)
	_sites_section.add_child(_fleet_hint_lbl)

	_sites_vbox = VBoxContainer.new()
	_sites_vbox.name = "HousingSitesVBox"
	_sites_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sites_vbox.add_theme_constant_override("separation", 8)
	_sites_section.add_child(_sites_vbox)

	var acq_top_div := UIInkDivider.new()
	acq_top_div.setup(_assets, 8, 2)
	_citywide_vbox.add_child(acq_top_div)

	# 第三區：可收購坊肆（預設收合折疊，點擊展開，保持外層節點 visible 相容既有測試）
	_acq_panel = UIPaperGridFrame.new()
	_acq_panel.name = "HousingAcquisitionPanel"
	_acq_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_panel.setup(_assets, _tb, [])
	_citywide_vbox.add_child(_acq_panel)
	var acq_body: VBoxContainer = _acq_panel.body_container()
	acq_body.add_theme_constant_override("separation", 8)

	var acq_hdr_hb := HBoxContainer.new()
	acq_hdr_hb.add_theme_constant_override("separation", 12)
	acq_body.add_child(acq_hdr_hb)

	_acq_hdr_lbl = Label.new()
	_acq_hdr_lbl.text = "可收購坊肆（0 處）"
	_acq_hdr_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_hdr_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_acq_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_hdr_lbl.add_theme_font_size_override("font_size", 14)
	_acq_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	acq_hdr_hb.add_child(_acq_hdr_lbl)

	_acq_toggle_btn = Button.new()
	_acq_toggle_btn.name = "BtnToggleHousingAcq"
	_acq_toggle_btn.text = "展開"
	_acq_toggle_btn.custom_minimum_size = Vector2(78.0, 30.0)
	_acq_toggle_btn.add_theme_font_override("font", _tb.bold_font())
	_acq_toggle_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_acq_toggle_btn, [12, 3])
	UIMotion.attach_button_feedback(_acq_toggle_btn)
	_acq_toggle_btn.pressed.connect(func() -> void:
		_acq_expanded = not _acq_expanded
		_sync_acq_collapse_ui()
	)
	acq_hdr_hb.add_child(_acq_toggle_btn)

	_acq_body_wrap = VBoxContainer.new()
	_acq_body_wrap.name = "HousingAcqBodyWrap"
	_acq_body_wrap.visible = false
	_acq_body_wrap.add_theme_constant_override("separation", 6)
	acq_body.add_child(_acq_body_wrap)

	_acq_empty_lbl = Label.new()
	_acq_empty_lbl.name = "HousingAcqEmptyLabel"
	_acq_empty_lbl.text = "本港暫無可併購之民間院落"
	_acq_empty_lbl.visible = false
	_acq_empty_lbl.add_theme_font_size_override("font_size", 13)
	_acq_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_acq_body_wrap.add_child(_acq_empty_lbl)

	_acq_vbox = VBoxContainer.new()
	_acq_vbox.name = "HousingAcqVBox"
	_acq_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_vbox.add_theme_constant_override("separation", 6)
	_acq_body_wrap.add_child(_acq_vbox)

	# 底部 24px 緩衝，確保末列完整不裁切
	var bottom_pad := Control.new()
	bottom_pad.name = "HousingCitywideBottomPad"
	bottom_pad.custom_minimum_size = Vector2(0.0, 24.0)
	bottom_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_pad.add_to_group("ui_decorative")
	_citywide_vbox.add_child(bottom_pad)


func _style_parchment_option_button(opt: OptionButton) -> void:
	if opt == null or _tb == null:
		return
	var norm_sb: StyleBoxTexture = _tb.make_recessed_card_stylebox(8, 3, CARD_BAMBOO_TINT)
	var hov_sb: StyleBoxTexture = _tb.make_recessed_card_stylebox(8, 3, Color(0.98, 0.96, 0.92, 1.0))
	opt.add_theme_stylebox_override("normal", norm_sb)
	opt.add_theme_stylebox_override("hover", hov_sb)
	opt.add_theme_stylebox_override("pressed", hov_sb)
	opt.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	opt.add_theme_color_override("font_color", INK_BRONZE)
	opt.add_theme_color_override("font_hover_color", INK_DARK)
	opt.add_theme_color_override("font_pressed_color", INK_DARK)
	opt.add_theme_color_override("icon_normal_color", INK_BRONZE)
	opt.add_theme_color_override("icon_hover_color", INK_DARK)
	opt.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(opt)
	var pop: PopupMenu = opt.get_popup()
	if pop != null:
		pop.add_theme_stylebox_override("panel", _tb.make_popup_panel_stylebox(8, 6))
		pop.add_theme_color_override("font_color", INK_DARK)
		pop.add_theme_color_override("font_hover_color", INK_BRONZE)


func _sync_acq_collapse_ui() -> void:
	var n: int = _acq_row_keys.size()
	if _acq_hdr_lbl != null:
		_acq_hdr_lbl.text = "可收購坊肆（%d 處）" % n
	if _acq_toggle_btn != null:
		_acq_toggle_btn.text = "收合" if _acq_expanded else "展開"
	if _acq_body_wrap != null:
		_acq_body_wrap.visible = _acq_expanded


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


func _hs_class_label_zh(cls_id: int, fallback: String = "貧民") -> String:
	return String(HS_CLASS_LABELS_ZH.get(cls_id, fallback))


func _make_row_style(_row_idx: int, pad_h: int = 10, pad_v: int = 6) -> StyleBox:
	var sb := StyleBoxEmpty.new()
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


var _rx_day_tael: RegEx = null
var _rx_unit_tael: RegEx = null
var _rx_day_qty: RegEx = null


func _ensure_unit_regexes() -> void:
	if _rx_day_tael != null:
		return
	_rx_day_tael = RegEx.new()
	_rx_day_tael.compile("([+-]?[0-9,]+(?:\\.[0-9]+)?)\\s*兩\\s*[/／]\\s*日")
	_rx_unit_tael = RegEx.new()
	_rx_unit_tael.compile("([+-]?[0-9,]+(?:\\.[0-9]+)?)\\s*兩\\s*[/／]\\s*件")
	_rx_day_qty = RegEx.new()
	_rx_day_qty.compile("([+-]?[0-9,]+(?:\\.[0-9]+)?)\\s*件\\s*[/／]\\s*日")


func _clean_unit_text(raw: String) -> String:
	var s: String = raw
	if s.is_empty():
		return ""
	if "/" in s or "／" in s:
		_ensure_unit_regexes()
		s = _rx_day_tael.sub(s, "每日 $1 兩", true)
		s = _rx_unit_tael.sub(s, "每件 $1 兩", true)
		s = _rx_day_qty.sub(s, "每日 $1 件", true)
	s = s.replace("兩/日", "兩（每日）")
	s = s.replace("兩／日", "兩（每日）")
	s = s.replace("兩/件", "兩（每件）")
	s = s.replace("兩／件", "兩（每件）")
	s = s.replace("件/日", "件（每日）")
	s = s.replace("件／日", "件（每日）")
	s = s.replace("｜", "　")
	s = s.replace(" | ", "　")
	s = s.replace("|", "　")
	s = s.replace("／", "　")
	s = s.replace("/", "　")
	s = s.replace("•", "　")
	s = s.replace("（本港無停泊船隊）", "無可調用船隻")
	s = s.replace("無停泊船隊", "無可調用船隻")
	return s.strip_edges()


func open_modal(city_id: String, buildings_override: Variant = null, focus_building_id: String = "", initial_tab: int = -1) -> void:
	_city_id = city_id
	_buildings_override = buildings_override
	_selected_building_id = focus_building_id
	_selected_idx = 0
	if initial_tab >= 0:
		_active_tab_idx = clampi(initial_tab, TAB_SINGLE, TAB_CITYWIDE)
	else:
		_active_tab_idx = TAB_SINGLE
	visible = true
	refresh()
	switch_tab(_active_tab_idx)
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
	var buildings: Array = _last_data.get("buildings", []) as Array
	_selected_idx = maxi(0, idx)
	if not buildings.is_empty():
		_selected_idx = clampi(_selected_idx, 0, buildings.size() - 1)
		_selected_building_id = String((buildings[_selected_idx] as Dictionary).get("building_id", ""))
	if visible:
		_render_populated_state()


func select_building_by_id(building_id: String) -> bool:
	if building_id.is_empty():
		return false
	var buildings: Array = _last_data.get("buildings", []) as Array
	for i in range(buildings.size()):
		if String((buildings[i] as Dictionary).get("building_id", "")) == building_id:
			_selected_idx = i
			_selected_building_id = building_id
			if visible:
				_render_populated_state()
			return true
	return false


func get_selected_building_id() -> String:
	return _selected_building_id


func active_tab() -> int:
	return _active_tab_idx


func _step_building(delta: int) -> void:
	var buildings: Array = _last_data.get("buildings", []) as Array
	if buildings.is_empty():
		return
	var next_i: int = (_selected_idx + delta) % buildings.size()
	if next_i < 0:
		next_i += buildings.size()
	select_building(next_i)


func _on_single_hs_selected(idx: int) -> void:
	if _opt_single_hs == null or idx < 0:
		return
	var bid: String = String(_opt_single_hs.get_item_metadata(idx))
	if not select_building_by_id(bid):
		select_building(idx)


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
		return {"ok": false, "error": "介面籌備中"}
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
		return {"ok": false, "error": "介面籌備中"}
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
	_status_lbl.text = _clean_unit_text(msg)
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
	_title_lbl.text = "%s　民居院落" % city_zh
	_owned_count_lbl.text = "自有民居（%d）　在建（%d）" % [owned_cnt, bld_cnt]
	var occ_bp: int = clampi(int(d.get("occupancy_ratio_bp", 0)), 0, 10000)
	var occ_pct: int = int(round(float(occ_bp) / 100.0))
	var occ_txt: String = String(d.get("occupancy_pct_text", "0%"))
	_occ_bar.set_value(occ_pct, occ_txt, "本號入住率 %s" % occ_txt)
	_occ_detail_lbl.text = "已住 %d　共 %d 床" % [int(d.get("total_occupied", 0)), int(d.get("total_beds", 0))]
	_noi_lbl.text = _clean_unit_text(String(d.get("total_net_noi_text", "每日 0.00 兩")))
	var noi_raw: int = int(d.get("total_net_noi_raw", 0))
	_noi_lbl.add_theme_color_override("font_color", INK_PROFIT if noi_raw > 0 else (INK_LOSS if noi_raw < 0 else INK_DARK))

	var has_wh: bool = bool(d.get("has_warehouse", false))
	_no_wh_banner.visible = not has_wh

	_render_quota_and_build_quote()
	_render_citywide_overview()

	if owned_cnt == 0:
		_empty_container.visible = true
		_populated_container.visible = false
		_empty_plaque_lbl.text = "%s尚無本號已落成院落，可於「全城物業」興建或併購" % city_zh
		if _empty_stat_vals.size() >= 4:
			_empty_stat_vals[0].text = "%s 人" % _session.format_int_comma(int(d.get("city_total_population", 0)))
			_empty_stat_vals[1].text = "%s 床" % _session.format_int_comma(int(d.get("city_total_beds", 0)))
			_empty_stat_vals[2].text = "%s 床" % _session.format_int_comma(int(d.get("city_vacant_beds", 0)))
			_empty_stat_vals[3].text = String(d.get("city_occupancy_pct_text", "0%"))
		if _empty_stat_vals.size() >= 7:
			var zq_rows: Array = d.get("zone_quota_rows", []) as Array
			for zi in range(3):
				if zi < zq_rows.size():
					var zr: Dictionary = zq_rows[zi] as Dictionary
					var u_txt: String = _clean_unit_text(String(zr.get("used_text", "0")))
					var c_txt: String = _clean_unit_text(String(zr.get("capacity_text", "0")))
					var rem_txt: String = _clean_unit_text(String(zr.get("remaining_beds_text", "")))
					var z_rent: String = _clean_unit_text(String(zr.get("land_rent_text", ""))).replace(" 棟·日", "").replace("棟·日", "").replace("·", "")
					var l1: String = ("已建 %s　上限 %s" % [u_txt, c_txt]) if (rem_txt.is_empty() or ("不限" in rem_txt)) else ("已建 %s　上限 %s（餘 %s）" % [u_txt, c_txt, rem_txt])
					var l2: String = "每棟每日地租 %s" % z_rent if not z_rent.is_empty() else ""
					_empty_stat_vals[4 + zi].text = "%s\n%s" % [l1, l2] if not l2.is_empty() else l1
				else:
					_empty_stat_vals[4 + zi].text = "—"
	else:
		_empty_container.visible = false
		_populated_container.visible = true
		_render_populated_state()

	_render_construction_sites()
	_render_acquisition_tab()


func _render_citywide_overview() -> void:
	var d: Dictionary = _last_data
	var owned_cnt: int = int(d.get("owned_count", 0))
	var tot_beds: int = int(d.get("total_beds", 0))
	var tot_occ: int = int(d.get("total_occupied", 0))
	var noi_raw: int = int(d.get("total_net_noi_raw", 0))
	_citywide_owned_kpi_lbl.text = "自有民居（%d）　總床位 %s 床　入住 %s 床　淨收益 %s" % [
		owned_cnt,
		_session.format_int_comma(tot_beds),
		_session.format_int_comma(tot_occ),
		_clean_unit_text(String(d.get("total_net_noi_text", "每日 0.00 兩"))),
	]
	_citywide_owned_kpi_lbl.add_theme_color_override("font_color", INK_PROFIT if noi_raw > 0 else (INK_LOSS if noi_raw < 0 else INK_DARK))

	var dec: int = GameSession.HUD_SILVER_DECIMALS
	_render_class_table(_summary_rows_box, d.get("summary_by_class", []) as Array, maxi(1, tot_beds))
	var t_gross_raw: int = int(d.get("total_gross_rent_raw", 0))
	var t_lr_raw: int = int(d.get("total_land_rent_raw", 0))
	_summary_stmt.update_values(
		"%s 兩" % _session.format_money_raw(t_gross_raw, dec),
		"0.00 兩",
		"%s 兩" % _session.format_money_raw(t_gross_raw, dec),
		"-%s 兩" % _session.format_money_raw(t_lr_raw, dec),
		"合計本城自有民居定額地租",
		"每日 %s 兩" % _session.format_signed_money_raw(noi_raw, dec),
		1 if noi_raw > 0 else (-1 if noi_raw < 0 else 0),
		"",
		1 if t_gross_raw > 0 else 0
	)

	var city_pop: int = int(d.get("city_total_population", d.get("city_occupied_beds", 0)))
	var city_beds: int = int(d.get("city_total_beds", 0))
	var city_vacant: int = int(d.get("city_vacant_beds", 0))
	_citywide_city_kpi_lbl.text = "全城常住 %s 人　總床位 %s 床　空置 %s 床（佔床 %s）" % [
		_session.format_int_comma(city_pop),
		_session.format_int_comma(city_beds),
		_session.format_int_comma(city_vacant),
		String(d.get("city_occupancy_pct_text", "0%")),
	]

	# 全城四階總人口（唯讀查詢 SingleCitySimulation.populations()）
	var pops: Dictionary = {}
	if _session != null and _session.world() != null:
		var sim: SingleCitySimulation = _session.world().get_city(_city_id)
		if sim != null:
			pops = sim.populations()

	if _citywide_pop_row_cache.size() != HS_CLASS_ORDER.size():
		_clear_children(_citywide_pop_rows_box)
		_citywide_pop_row_cache.clear()
		for _i in range(HS_CLASS_ORDER.size()):
			if _i == 2:
				var p_div := UIInkDivider.new()
				p_div.setup(_assets, 8, 0)
				_citywide_pop_rows_box.add_child(p_div)
			var hb := HBoxContainer.new()
			hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			hb.add_theme_constant_override("separation", 10)
			_citywide_pop_rows_box.add_child(hb)
			var nm := Label.new()
			nm.custom_minimum_size = Vector2(54.0, 0.0)
			nm.add_theme_font_override("font", _tb.bold_font())
			nm.add_theme_font_size_override("font_size", 14)
			nm.add_theme_color_override("font_color", INK_DARK)
			hb.add_child(nm)
			var bar := UIPhysicalBar.new()
			bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "0%", "全城人口佔比", 16, false, 44)
			hb.add_child(bar)
			var cnt_l := Label.new()
			cnt_l.custom_minimum_size = Vector2(88.0, 0.0)
			cnt_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			cnt_l.add_theme_font_size_override("font_size", 14)
			cnt_l.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(cnt_l)
			hb.add_child(cnt_l)
			_citywide_pop_row_cache.append({"nm": nm, "bar": bar, "cnt_l": cnt_l})

	var pop_den: int = maxi(1, city_pop)
	for ci in range(HS_CLASS_ORDER.size()):
		var cls_i: int = HS_CLASS_ORDER[ci]
		var c_cnt: int = int(pops.get(cls_i, 0))
		var c_pct: int = clampi(int(round(float(c_cnt) * 100.0 / float(pop_den))), 0, 100)
		var c_name: String = _hs_class_label_zh(cls_i, "貧民")
		var row_c: Dictionary = _citywide_pop_row_cache[ci]
		(row_c["nm"] as Label).text = c_name
		(row_c["bar"] as UIPhysicalBar).set_value(c_pct, "%d%%" % c_pct, "全城%s人口 %s 人（佔 %d%%）" % [c_name, _session.format_int_comma(c_cnt), c_pct])
		(row_c["cnt_l"] as Label).text = "%s 人" % _session.format_int_comma(c_cnt)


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
			var zvb := VBoxContainer.new()
			zvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			zvb.add_theme_constant_override("separation", 4)
			_zone_quota_box.add_child(zvb)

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
		(zc["z_nm"] as Label).text = "%s（%d）" % [String(zr2["zone_label_zh"]), int(ring_counts.get(zkey2, 0))]
		(zc["z_rem"] as Label).text = "餘 %s" % _clean_unit_text(String(zr2["remaining_beds_text"]))
		(zc["z_use"] as Label).text = "已建 %s　上限 %s" % [_clean_unit_text(String(zr2["used_text"])), _clean_unit_text(String(zr2["capacity_text"]))]
		(zc["z_lr"] as Label).text = "地租 %s" % _clean_unit_text(String(zr2["land_rent_text"]))

	_city_ref_lbl.text = "貧民民心 %d（%s）" % [
		int(d.get("poor_sat_int", 0)),
		_clean_unit_text(String(d.get("housing_migration_note", "—"))),
	]
	var r_sched: Array = d.get("rent_schedule", []) as Array
	var new_r_keys: Array = []
	for rs_i in range(r_sched.size()):
		new_r_keys.append(str(rs_i))
	if new_r_keys != _rent_sched_keys or _rent_sched_labels.is_empty():
		_clear_children(_rent_sched_box)
		_rent_sched_labels.clear()
		_rent_sched_keys = new_r_keys.duplicate()
		for rs_i2 in range(r_sched.size()):
			var rk_s: String = str(rs_i2)
			var lbl := Label.new()
			lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			lbl.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(lbl)
			_rent_sched_box.add_child(lbl)
			_rent_sched_labels[rk_s] = lbl
	for rs_i3 in range(r_sched.size()):
		var rs3: Dictionary = r_sched[rs_i3]
		var r_lbl: Label = _rent_sched_labels[str(rs_i3)]
		var cls_lbl: String = _hs_class_label_zh(HS_CLASS_ORDER[rs_i3], String(rs3["name_zh"])) if rs_i3 < HS_CLASS_ORDER.size() else String(rs3["name_zh"])
		r_lbl.text = "%s　%s" % [cls_lbl, _clean_unit_text(String(rs3["rate_text"]))]
		r_lbl.add_theme_color_override("font_color", _ink_for_color_key(String(rs3["color_key"])))

	var bq: Dictionary = d.get("build_quote", {}) as Dictionary
	if bq.is_empty():
		_btn_build_housing.disabled = true
		if _btn_build_housing_grid != null:
			_btn_build_housing_grid.disabled = true
			UIMotion.sync_button_state(_btn_build_housing_grid)
		UIMotion.sync_button_state(_btn_build_housing)
		return
	_build_summary_lbl.text = "標準住宅（%d 床　將配 %s）規費 %s　工期 %d 天　地租 %s" % [
		int(bq.get("beds", 40)),
		String(bq.get("zone_label_zh", "內城")),
		_clean_unit_text(String(bq.get("cash_cost_text", "—"))),
		int(bq.get("build_days", 10)),
		_clean_unit_text(String(bq.get("daily_land_rent_text", "—"))),
	]
	_build_mats_lbl.text = "所需建材：%s" % _clean_unit_text(String(bq.get("materials_summary_text", "—")))
	var can_bld: bool = bool(bq.get("can_build", false))
	var reason_s: String = _clean_unit_text(String(bq.get("reason", "")))
	_btn_build_housing.disabled = not can_bld
	_btn_build_housing.tooltip_text = reason_s if not can_bld else "立項興建標準住宅"
	UIMotion.sync_button_state(_btn_build_housing)
	if _btn_build_housing_grid != null:
		_btn_build_housing_grid.disabled = not can_bld
		_btn_build_housing_grid.tooltip_text = reason_s if not can_bld else "返回城內景並進入營建模式親自選定宅基地"
		UIMotion.sync_button_state(_btn_build_housing_grid)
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
	if _citywide_top_summary_lbl != null:
		var ow_cnt: int = (d.get("buildings", []) as Array).size()
		var st_cnt: int = (d.get("construction_sites", []) as Array).size()
		_citywide_top_summary_lbl.text = "本號現有清單（%d 棟）　在建（%d）" % [ow_cnt, st_cnt]
	var buildings: Array = d.get("buildings", []) as Array
	if buildings.is_empty():
		return

	var matched_idx: int = -1
	if not _selected_building_id.is_empty():
		for i in range(buildings.size()):
			if String((buildings[i] as Dictionary).get("building_id", "")) == _selected_building_id:
				matched_idx = i
				break
	if matched_idx >= 0:
		_selected_idx = matched_idx
	else:
		_selected_idx = clampi(_selected_idx, 0, buildings.size() - 1)
		_selected_building_id = String((buildings[_selected_idx] as Dictionary).get("building_id", ""))

	var entries: Array = []
	for i_opt in range(buildings.size()):
		var bo: Dictionary = buildings[i_opt]
		entries.append({
			"meta": String(bo.get("building_id", "")),
			"label": "第 %d 院落　%s（住 %d　共 %d 床）" % [i_opt + 1, String(bo["zone_label_zh"]), int(bo["occupied"]), int(bo["beds"])],
			"disabled": false,
		})
	ThemeBuilder.sync_option_button_items(_opt_single_hs, entries, _selected_building_id, "暫無民居")
	_btn_hs_prev.disabled = (buildings.size() <= 1)
	_btn_hs_next.disabled = (buildings.size() <= 1)
	UIMotion.sync_button_state(_btn_hs_prev)
	UIMotion.sync_button_state(_btn_hs_next)
	_single_index_lbl.text = "第 %d 棟　共 %d 棟" % [_selected_idx + 1, buildings.size()]

	var sel_b: Dictionary = buildings[_selected_idx]
	var s_beds: int = int(sel_b.get("beds", 40))
	var s_occ: int = int(sel_b.get("occupied", 0))
	var s_occ_bp: int = clampi(int(sel_b.get("occupancy_ratio_bp", 0)), 0, 10000)
	var s_occ_pct: int = int(round(float(s_occ_bp) / 100.0))
	var s_zone_zh: String = String(sel_b.get("zone_label_zh", "內城"))

	_single_title_lbl.text = "第 %d 院落　%s民居" % [_selected_idx + 1, s_zone_zh]
	_single_zone_lbl.text = "地段：%s　標準容量 %d 床" % [s_zone_zh, s_beds]
	_single_seal.set_seal_text("滿租" if s_occ >= s_beds and s_beds > 0 else ("空置" if s_occ <= 0 else "在租"))
	_single_bed_lbl.text = "已住 %d　共 %d 床（%s）" % [s_occ, s_beds, String(sel_b.get("occupancy_pct_text", "0%"))]
	_single_bed_bar.set_value(s_occ_pct, String(sel_b.get("occupancy_pct_text", "0%")), "入住 %d 床（共 %d 床）" % [s_occ, s_beds])

	_render_class_table(_single_rows_box, sel_b.get("class_breakdown", []) as Array, maxi(1, s_beds))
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
		"每日 %s 兩" % _session.format_signed_money_raw(s_net_raw, dec),
		1 if s_net_raw > 0 else (-1 if s_net_raw < 0 else 0),
		"",
		1 if s_gross_raw > 0 else 0
	)


func _render_class_table(box: VBoxContainer, rows: Array, bar_den: int) -> void:
	var cache: Dictionary = _class_table_caches.get(box, {}) as Dictionary
	var cached_rows: Array = cache.get("rows", []) as Array
	var need_build: bool = (cached_rows.size() != rows.size())

	if need_build:
		_clear_children(box)
		cached_rows = []
		for _i in range(rows.size()):
			if _i == 2:
				var mid_div := UIInkDivider.new()
				mid_div.setup(_assets, 8, 1)
				box.add_child(mid_div)
			var hb := HBoxContainer.new()
			hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			hb.add_theme_constant_override("separation", 10)
			box.add_child(hb)

			var nm := Label.new()
			nm.custom_minimum_size = Vector2(52.0, 0.0)
			nm.add_theme_font_override("font", _tb.bold_font())
			nm.add_theme_font_size_override("font_size", 14)
			nm.add_theme_color_override("font_color", INK_DARK)
			hb.add_child(nm)

			var bar := UIPhysicalBar.new()
			bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "0%", "住戶佔比", 16, false, 44)
			hb.add_child(bar)

			var cnt_l := Label.new()
			cnt_l.custom_minimum_size = Vector2(64.0, 0.0)
			cnt_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			cnt_l.add_theme_font_size_override("font_size", 13)
			cnt_l.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_numeric_font(cnt_l)
			hb.add_child(cnt_l)

			var rate_l := Label.new()
			rate_l.custom_minimum_size = Vector2(106.0, 0.0)
			rate_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			rate_l.add_theme_font_size_override("font_size", 12)
			rate_l.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(rate_l)
			hb.add_child(rate_l)

			var sub_l := Label.new()
			sub_l.custom_minimum_size = Vector2(92.0, 0.0)
			sub_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			sub_l.add_theme_font_size_override("font_size", 13)
			sub_l.add_theme_color_override("font_color", INK_PROFIT)
			_tb.apply_bold_numeric_font(sub_l)
			hb.add_child(sub_l)
			cached_rows.append({"nm": nm, "bar": bar, "cnt_l": cnt_l, "rate_l": rate_l, "sub_l": sub_l})
		_class_table_caches[box] = {"rows": cached_rows}

	var den: int = maxi(1, bar_den)
	for i2 in range(rows.size()):
		var r2: Dictionary = rows[i2]
		var cr: Dictionary = cached_rows[i2]
		var cls_id: int = int(r2.get("class_id", HS_CLASS_ORDER[i2] if i2 < HS_CLASS_ORDER.size() else 0))
		var cls_zh: String = _hs_class_label_zh(cls_id, String(r2.get("name_zh", "貧民")))
		var cnt: int = int(r2.get("count", 0))
		var pct: int = clampi(int(round(float(cnt) * 100.0 / float(den))), 0, 100)
		(cr["nm"] as Label).text = cls_zh
		(cr["bar"] as UIPhysicalBar).set_value(pct, "%d%%" % pct, "%s住戶 %d 人（佔床 %d%%）" % [cls_zh, cnt, pct])
		(cr["cnt_l"] as Label).text = "%d 人" % cnt
		(cr["rate_l"] as Label).text = "每日 %s" % _clean_unit_text(String(r2.get("rate_text", "0.00 兩")))
		var sub_l: Label = cr["sub_l"] as Label
		sub_l.text = _clean_unit_text(String(r2.get("subtotal_text", "0.00 兩")))
		sub_l.add_theme_color_override("font_color", INK_PROFIT if cnt > 0 else INK_SUB)


func _render_construction_sites() -> void:
	var d: Dictionary = _last_data
	var docked: Array = d.get("docked_fleets", []) as Array
	var active_fl: Dictionary = {}
	if docked.is_empty():
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, [], "", "無可調用船隻")
		_selected_fleet_id = ""
		_fleet_hint_lbl.visible = false
	else:
		var fleet_entries: Array = []
		for fl_v in docked:
			var fl_d: Dictionary = fl_v
			var fid: String = String(fl_d["fleet_id"])
			fleet_entries.append({"meta": fid, "label": _clean_unit_text(String(fl_d["display_name"])), "disabled": false})
			if fid == _selected_fleet_id:
				active_fl = fl_d
		if active_fl.is_empty():
			active_fl = docked[0]
			_selected_fleet_id = String(active_fl["fleet_id"])
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, fleet_entries, _selected_fleet_id, "無可調用船隻")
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
		if _sites_section != null:
			_sites_section.visible = false
		if _sites_div != null:
			_sites_div.visible = false
		if not _site_keys.is_empty():
			_clear_children(_sites_vbox)
			_supply_wh_buttons.clear()
			_supply_fleet_buttons.clear()
			_site_cards.clear()
			_site_keys = []
		return
	if _sites_section != null:
		_sites_section.visible = true
	if _sites_div != null:
		_sites_div.visible = true

	if new_site_keys != _site_keys or _site_cards.is_empty():
		_clear_children(_sites_vbox)
		_supply_wh_buttons.clear()
		_supply_fleet_buttons.clear()
		_site_cards.clear()
		_site_keys = new_site_keys.duplicate()
		for si in range(sites.size()):
			if si > 0:
				var s_sep := UIInkDivider.new()
				s_sep.setup(_assets, 8, 2)
				_sites_vbox.add_child(s_sep)
			var s: Dictionary = sites[si]
			var sid: String = String(s["project_id"])
			var is_gathering: bool = String(s["status"]) == "gathering_materials"

			var cvb := VBoxContainer.new()
			cvb.name = "HousingSiteCard_%s" % sid
			cvb.add_theme_constant_override("separation", 6)
			_sites_vbox.add_child(cvb)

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

				var mico := TextureRect.new()
				mico.texture = _assets.get_good_texture(String(mr_init.get("good_id", "")))
				mico.custom_minimum_size = Vector2(20.0, 20.0)
				mico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				mico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				mico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				mico.add_to_group("ui_decorative")
				m_hb.add_child(mico)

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
				"card": cvb,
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
		(sc["ttl"] as Label).text = _clean_unit_text("%s　%s" % [String(s2["title_zh"]), String(s2["subtitle_zh"])])
		var st_lbl2: Label = sc["st_lbl"]
		st_lbl2.text = _clean_unit_text(String(s2["status_label"]))
		st_lbl2.add_theme_color_override("font_color", INK_LOSS if is_gathering2 else INK_PROFIT)
		var mats2: Array = s2.get("materials", []) as Array
		var m_rows2: Array = sc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrow: Dictionary = m_rows2[mi]
			(mrow["mico"] as TextureRect).texture = _assets.get_good_texture(String(mr2.get("good_id", "")))
			(mrow["mn"] as Label).text = String(mr2["name_zh"])
			var mp_l: Label = mrow["mp"]
			mp_l.text = _clean_unit_text(String(mr2["progress_text"]))
			mp_l.add_theme_color_override("font_color", INK_LOSS if int(mr2.get("shortfall_raw", 0)) > 0 else INK_PROFIT)
			(mrow["mwh"] as Label).text = "棧 %s" % _clean_unit_text(String(mr2["warehouse_stock_text"]))
			(mrow["mbo"] as Label).text = _clean_unit_text(String(mr2["buy_order_status_text"]))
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
		"single_panel": _single_panel,
		"citywide_panel": _citywide_panel,
		"opt_single_housing": _opt_single_hs,
		"single_bed_bar": _single_bed_bar,
		"citywide_pop_rows_box": _citywide_pop_rows_box,
		"acq_panel": _acq_panel,
		"acq_toggle_button": _acq_toggle_btn,
		"acq_body_wrap": _acq_body_wrap,
		"btn_toggle_new_build": _btn_toggle_new_build,
		"new_build_section": _new_build_section,
		"acq_buttons": _acq_buttons,
		"acq_rows": _acq_row_cache,
	}


func switch_tab(tab_idx: int) -> void:
	_active_tab_idx = clampi(tab_idx, TAB_SINGLE, TAB_CITYWIDE)
	if _tab_bar != null:
		_tab_bar.set_active_index(_active_tab_idx, false)
	if _single_panel != null:
		_single_panel.visible = (_active_tab_idx == TAB_SINGLE)
	if _citywide_panel != null:
		_citywide_panel.visible = (_active_tab_idx == TAB_CITYWIDE)
	if _active_tab_idx == TAB_CITYWIDE:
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
	_acq_vbox.visible = not rows.is_empty()
	if rows.is_empty():
		_acq_row_keys = []
		_sync_acq_collapse_ui()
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
			if i > 0:
				var a_div := UIInkDivider.new()
				a_div.setup(_assets, 8, 1)
				_acq_vbox.add_child(a_div)
			var d: Dictionary = rows[i]
			var tid: String = String(d.get("target_id", ""))
			var card := PanelContainer.new()
			card.name = "AcqHsRow_%d" % i
			card.add_theme_stylebox_override("panel", _make_row_style(i, 6, 8))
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
			tag_pill.add_theme_stylebox_override("panel", _make_row_style(0, 4, 2))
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
			btn.custom_minimum_size = Vector2(96.0, 32.0)
			btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			btn.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_primary_button(btn, [12, 4])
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
		(cache["card"] as PanelContainer).add_theme_stylebox_override("panel", _make_row_style(i, 6, 8))
		(cache["title"] as Label).text = _clean_unit_text("%s　%s" % [String(r.get("title_zh", "民宅")), String(r.get("owner_label_zh", "民間坊廂產籍"))])
		(cache["sub"] as Label).text = _clean_unit_text("%s　%s　%s" % [String(r.get("zone_label_zh", "")), String(r.get("status_label_zh", "")), String(r.get("premium_label_zh", ""))])
		var tl: Label = cache["tag"] as Label
		tl.text = _clean_unit_text(String(r.get("valuation_badge_zh", "收益估值")))
		tl.add_theme_color_override("font_color", INK_LOSS if is_dist else INK_PROFIT)
		(cache["price"] as Label).text = _clean_unit_text(String(r.get("final_price_text", "0.00 兩")))
		var can_b: bool = bool(r.get("can_acquire", false))
		var b_btn: Button = cache["btn"] as Button
		b_btn.disabled = not can_b
		var r_zh: String = _clean_unit_text(String(r.get("reject_reason_zh", "")))
		b_btn.text = "收購"
		b_btn.tooltip_text = ("斥資 %s 立即過戶" % _clean_unit_text(String(r.get("final_price_text", "0.00 兩")))) if can_b else r_zh
		UIMotion.sync_button_state(b_btn)
	_sync_acq_collapse_ui()
