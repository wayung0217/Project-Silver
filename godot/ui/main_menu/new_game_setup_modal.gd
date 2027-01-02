extends Control
## G32B「開局籌備・商號立冊」雙分頁器物彈窗（置中 1240×840，自動夾限視口安全區）：
## 1. 頂部 UIPlaqueHeader ＋ 雙分頁 UITabBar（擇港立業 / 籌備商號）；
## 2. 擇港立業：左側唯讀互動海圖（auto_route_map_canvas.gd 針尖青銅圖釘 ＋ 五大商圈快篩），右側母港卷宗與駁船警示；
## 3. 籌備商號：左右對稱素底雙紅欄卡片（商號/本銀/種子 ＆ 三款純商船/同行公平鏡像/三維宿敵強度折疊面板）；
## 4. 嚴守零裸寫樣式、兩位小數銀兩、純整數屬性、禁用語清零與 M7-3 物件池原地更新。

signal launch_requested(seed_val: int, player_start_overrides: Dictionary)
signal cancelled()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const AutoRouteMapCanvas = preload("res://ui/world_map/auto_route_map_canvas.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const BigFrac = preload("res://core/num/big_frac.gd")

const TAB_PORT: int = 0
const TAB_FIRM: int = 1

const TAB_PORT_LABEL: String = "擇港立業"
const TAB_FIRM_LABEL: String = "籌備商號"
const MIRROR_NOTE_TEXT: String = "同行起家本銀與商船將與本號完全相同"

const COL_PORT_LEFT_WIDTH: float = 708.0
const PORT_CHIP_COLS: int = 9
const PORT_CHIP_HEIGHT: float = 28.0
const REGION_CHIP_HEIGHT: float = 30.0
const SHIP_ICON_SIZE: float = 40.0
const STAT_ICON_SIZE: float = 16.0
const PORT_ICON_SIZE: float = 46.0
const SPEC_ICON_SIZE: float = 24.0
const FOOTER_BTN_W: float = 156.0
const FOOTER_BTN_H: float = 40.0
const STEP_BTN_W: float = 104.0
const STEP_BTN_H: float = 34.0
const SEED_EDIT_MIN_W: float = 208.0
const MIN_FRAME_W: float = 960.0
const MIN_FRAME_H: float = 680.0
const VIEWPORT_CLAMP_MARGIN: float = 32.0

const RIVAL_COUNT_OPTIONS_FALLBACK: Array = [4, 6, 8, 12]
const RIVAL_COUNT_LABELS: Dictionary = {
	4: "四家",
	6: "六家",
	8: "八家",
	12: "十二家",
}
const RIVAL_COUNT_TIPS: Dictionary = {
	4: "四家傳奇商號均衡分佈，海路空間寬裕",
	6: "六家傳奇商號競逐主要航線",
	8: "八家傳奇商號齊聚，節奏均衡推薦",
	12: "十二家傳奇商號盡數登場，爭霸東亞南洋五大商圈",
}
const REGION_FILTER_SPECS: Array = [
	{"id": "all", "label": "全部海域"},
	{"id": "circle_ming", "label": "大明市舶"},
	{"id": "circle_japan", "label": "日本朱印"},
	{"id": "circle_east_sea", "label": "東海諸邦"},
	{"id": "circle_nanyang", "label": "南洋諸邦"},
	{"id": "circle_western", "label": "泰西商館"},
]
const CIRCLE_CREST_KEYS: Dictionary = {
	"circle_ming": "UI_Crest_Circle_Ming",
	"circle_japan": "UI_Crest_Circle_Japan",
	"circle_east_sea": "UI_Crest_Circle_EastSea",
	"circle_nanyang": "UI_Crest_Circle_Nanyang",
	"circle_western": "UI_Crest_Circle_Western",
}
const START_PRESET_EMBLEM_KEYS: Dictionary = {
	"steady": "UI_Emblem_Start_Steady",
	"humble": "UI_Emblem_Start_Explorer",
	"explorer": "UI_Emblem_Start_Explorer",
	"wealthy": "UI_Emblem_Start_Magnate",
	"magnate": "UI_Emblem_Start_Magnate",
}
const START_PRESET_EMBLEM_FALLBACK_ORDER: Array = [
	"UI_Emblem_Start_Steady",
	"UI_Emblem_Start_Explorer",
	"UI_Emblem_Start_Magnate",
]
const DIFFICULTY_PRESET_MAP: Dictionary = {
	"relaxed": {
		"trade_fleet": "relaxed",
		"industry": "maritime_only",
		"politics": "benevolent",
	},
	"standard": {
		"trade_fleet": "standard",
		"industry": "steady",
		"politics": "pragmatic",
	},
	"cutthroat": {
		"trade_fleet": "cutthroat",
		"industry": "tycoon",
		"politics": "ruthless",
	},
}
const DIFFICULTY_TIPS: Dictionary = {
	"relaxed": "跑商節奏舒緩、同行專注航海不擴實業，官府施政溫和",
	"standard": "各項商戰與實業節奏均衡，適合多數掌櫃體驗",
	"cutthroat": "同行積極搶線並大興實業，官府手段強硬",
	"custom": "手動微調跑商艦隊、實業擴張與官商博弈三大維度",
}

const INK_DARK: Color = Color("#1E1815")
const INK_SUB: Color = Color("#5C4938")
const INK_PROFIT: Color = Color("#26593C")
const INK_LOSS: Color = Color("#8E261E")
const INK_BRONZE: Color = Color("#6E5229")

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _catalog: Dictionary = {}
var _defaults: Dictionary = {}

var _ports: Array = []
var _ports_by_id: Dictionary = {}
var _ships: Array = []
var _ships_by_id: Dictionary = {}
var _presets: Array = []
var _lighterage_extra_ticks: int = 8
var _lighterage_fee_text: String = "0.25"
var _map_layout_cfg: Dictionary = {}
var _world_map_cfg: Dictionary = {}

var _active_tab: int = TAB_PORT
var _active_region_filter: String = "all"
var _selected_port_id: String = "hongkong"
var _selected_ship_id: String = "fuchuan"
var _active_preset_id: String = "steady"
var _npc_name_seed_override: int = 0
var _rng := RandomNumberGenerator.new()

var _mirror_player_start: bool = true
var _selected_rival_count: int = 8
var _selected_rival_preset_id: String = "steady"
var _selected_rival_aggression: String = "standard"
var _selected_rival_difficulty: String = "standard"
var _selected_trade_fleet_profile: String = "standard"
var _selected_industry_profile: String = "steady"
var _selected_politics_profile: String = "pragmatic"
var _custom_dims_expanded: bool = false

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _tab_bar: UITabBar = null
var _tab_port_page: Control = null
var _tab_firm_page: Control = null
var _tab_port_scroll: ScrollContainer = null
var _tab_firm_scroll: ScrollContainer = null

var _region_buttons: Dictionary = {}
var _port_map_canvas: AutoRouteMapCanvas = null
var _port_buttons: Dictionary = {}
var _port_preview_icon: TextureRect = null
var _port_preview_title: Label = null
var _port_circle_crest: TextureRect = null
var _port_circle_lbl: Label = null
var _port_preview_sub: Label = null
var _port_depth_lbl: Label = null
var _port_tax_lbl: Label = null
var _port_tax_note_lbl: Label = null
var _port_preview_metrics: Label = null
var _port_specs_flow: HFlowContainer = null
var _spec_slot_pool: Array = []
var _shallow_warning_panel: PanelContainer = null
var _shallow_warning_lbl: Label = null
var _shallow_warning_active: bool = false

var _firm_edit: LineEdit = null
var _preset_buttons: Dictionary = {}
var _silver_edit: LineEdit = null
var _silver_range_lbl: Label = null
var _seed_edit: LineEdit = null
var _seed_range_lbl: Label = null
var _ship_cards_box: HBoxContainer = null
var _ship_buttons: Dictionary = {}
var _ship_card_panels: Dictionary = {}
var _tab2_warning_panel: PanelContainer = null
var _tab2_warning_lbl: Label = null

var _mirror_note_lbl: Label = null
var _rival_count_buttons: Dictionary = {}
var _rival_preset_buttons: Dictionary = {}
var _rival_agg_buttons: Dictionary = {}
var _rival_difficulty_buttons: Dictionary = {}
var _rival_tf_buttons: Dictionary = {}
var _rival_ind_buttons: Dictionary = {}
var _rival_pol_buttons: Dictionary = {}
var _btn_toggle_custom: Button = null
var _rival_dim_summary_lbl: Label = null
var _rival_custom_box: PanelContainer = null

var _error_lbl: Label = null
var _summary_lbl: Label = null
var _btn_cancel: Button = null
var _btn_next_tab: Button = null
var _btn_prev_tab: Button = null
var _btn_launch: Button = null

var _tf_label_by_id: Dictionary = {}
var _ind_label_by_id: Dictionary = {}
var _pol_label_by_id: Dictionary = {}
var _diff_label_by_id: Dictionary = {}

var _launching: bool = false
var _launch_click_armed: bool = false
var _launch_click_dispatched: bool = false
var _launch_click_cancelled: bool = false


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_catalog: Dictionary = {}) -> void:
	_assets = p_assets
	_tb = p_tb
	var gs := GameSession.new()
	_map_layout_cfg = gs.layout().duplicate(true)
	if p_catalog.is_empty():
		_catalog = gs.get_setup_catalog()
	else:
		_catalog = p_catalog.duplicate(true)

	var load_res: Dictionary = WorldDataLoader.load_world_data("")
	if bool(load_res.get("ok", false)):
		var bnd: Dictionary = load_res.get("bundle", {}) as Dictionary
		_world_map_cfg = (bnd.get("world_map", {}) as Dictionary).duplicate(true)

	_defaults = _catalog.get("defaults", GameSession.DEFAULT_DEFAULTS) as Dictionary
	_ports = _catalog.get("ports", []) as Array
	_ships = _catalog.get("ships", []) as Array
	_presets = _defaults.get("starting_presets", []) as Array
	_lighterage_extra_ticks = int(_catalog.get("lighterage_extra_ticks", 8))
	_lighterage_fee_text = _ensure_two_decimals(String(_catalog.get("lighterage_fee_text", "0.25")))

	_ports_by_id.clear()
	for pv in _ports:
		var pd: Dictionary = pv as Dictionary
		_ports_by_id[String(pd["city_id"])] = pd
	_ships_by_id.clear()
	for sv in _ships:
		var sd: Dictionary = sv as Dictionary
		_ships_by_id[String(sd["ship_type_id"])] = sd

	_cache_rival_option_labels()
	_rng.randomize()
	_build_ui()
	_reset_to_defaults()
	if not resized.is_connected(_update_frame_clamp):
		resized.connect(_update_frame_clamp)


func _cache_rival_option_labels() -> void:
	var def_diff_labels: Dictionary = _defaults.get("rival_difficulty_labels", {}) as Dictionary
	_diff_label_by_id = {
		"relaxed": String(def_diff_labels.get("relaxed", "寬裕試航")),
		"standard": String(def_diff_labels.get("standard", "標準商戰")),
		"cutthroat": String(def_diff_labels.get("cutthroat", "群雄逐鹿")),
		"custom": String(def_diff_labels.get("custom", "自訂格局")),
	}
	_tf_label_by_id.clear()
	for opt_v in _get_tf_options():
		var opt: Dictionary = opt_v as Dictionary
		_tf_label_by_id[String(opt["id"])] = String(opt["label"])
	_ind_label_by_id.clear()
	for opt_v in _get_ind_options():
		var opt: Dictionary = opt_v as Dictionary
		_ind_label_by_id[String(opt["id"])] = String(opt["label"])
	_pol_label_by_id.clear()
	for opt_v in _get_pol_options():
		var opt: Dictionary = opt_v as Dictionary
		_pol_label_by_id[String(opt["id"])] = String(opt["label"])


func _get_tf_options() -> Array:
	var raw: Variant = _defaults.get("rival_trade_fleet_options", null)
	if raw is Array and not (raw as Array).is_empty():
		return raw as Array
	return [
		{"id": "relaxed", "label": "悠閒行商"},
		{"id": "standard", "label": "標準競航"},
		{"id": "cutthroat", "label": "急行搶市"},
	]


func _get_ind_options() -> Array:
	var raw: Variant = _defaults.get("rival_industry_options", null)
	if raw is Array and not (raw as Array).is_empty():
		return raw as Array
	return [
		{"id": "maritime_only", "label": "純航海商號"},
		{"id": "steady", "label": "穩健實業"},
		{"id": "tycoon", "label": "豪門巨賈"},
	]


func _get_pol_options() -> Array:
	var raw: Variant = _defaults.get("rival_politics_options", null)
	if raw is Array and not (raw as Array).is_empty():
		return raw as Array
	return [
		{"id": "benevolent", "label": "仁政安商"},
		{"id": "pragmatic", "label": "務實徵調"},
		{"id": "ruthless", "label": "鐵腕排他"},
	]


func _add_section_header(parent: Node, title_txt: String, tip: String = "") -> Label:
	var lbl := Label.new()
	lbl.text = title_txt
	if not tip.is_empty():
		lbl.tooltip_text = tip
	lbl.add_theme_font_override("font", _tb.bold_font())
	lbl.add_theme_font_size_override("font_size", 15)
	lbl.add_theme_color_override("font_color", INK_DARK)
	parent.add_child(lbl)
	var div := UIInkDivider.new()
	div.setup(_assets, 8, 1)
	parent.add_child(div)
	return lbl


func _update_frame_clamp() -> void:
	if _frame_panel == null or _assets == null:
		return
	var base_sz: Vector2i = _assets.new_game_setup_modal_size()
	var vp_sz: Vector2 = get_viewport_rect().size if is_inside_tree() else Vector2(float(base_sz.x), float(base_sz.y))
	if vp_sz.x <= 1.0 or vp_sz.y <= 1.0:
		_frame_panel.custom_minimum_size = Vector2(float(base_sz.x), float(base_sz.y))
		return
	var target_w: float = minf(float(base_sz.x), maxf(MIN_FRAME_W, vp_sz.x - VIEWPORT_CLAMP_MARGIN))
	var target_h: float = minf(float(base_sz.y), maxf(MIN_FRAME_H, vp_sz.y - VIEWPORT_CLAMP_MARGIN))
	_frame_panel.custom_minimum_size = Vector2(target_w, target_h)


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "SetupBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var sz: Vector2i = _assets.new_game_setup_modal_size()
	_frame_panel = PanelContainer.new()
	_frame_panel.name = "NewGameSetupFrame"
	_frame_panel.custom_minimum_size = Vector2(float(sz.x), float(sz.y))
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	center.add_child(_frame_panel)
	_update_frame_clamp()

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "SetupRootVBox"
	_root_vbox.add_theme_constant_override("separation", 6)
	_frame_panel.add_child(_root_vbox)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "開局籌備　商號立冊", "", true, false)
	plaque.close_requested.connect(_on_cancel_pressed)
	_root_vbox.add_child(plaque)
	var title_lbl: Label = plaque.get_title_label()
	if title_lbl != null:
		title_lbl.name = "SetupTitleLabel"
	var btn_hdr_close: Button = plaque.get_close_button()
	if btn_hdr_close != null:
		btn_hdr_close.name = "BtnSetupCloseTop"
		btn_hdr_close.tooltip_text = "返回主選單"

	_tab_bar = UITabBar.new()
	_tab_bar.setup(_assets, _tb, [
		{"id": "port", "label": TAB_PORT_LABEL},
		{"id": "firm", "label": TAB_FIRM_LABEL},
	], TAB_PORT, false, 38, 22)
	_tab_bar.tab_changed.connect(_on_tab_changed)
	_root_vbox.add_child(_tab_bar)

	var content_stack := Control.new()
	content_stack.name = "SetupTabContentStack"
	content_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_stack.clip_contents = true
	_root_vbox.add_child(content_stack)

	var p0_scroll := ScrollContainer.new()
	_tab_port_scroll = p0_scroll
	p0_scroll.name = "TabPortScroll"
	p0_scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	p0_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	p0_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	content_stack.add_child(p0_scroll)

	_tab_port_page = _build_tab_port_page()
	_tab_port_page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_port_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tb.wrap_scroll_content(p0_scroll, _tab_port_page, 14)

	var p1_scroll := ScrollContainer.new()
	_tab_firm_scroll = p1_scroll
	p1_scroll.name = "TabFirmScroll"
	p1_scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	p1_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	p1_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	content_stack.add_child(p1_scroll)

	_tab_firm_page = _build_tab_firm_page()
	_tab_firm_page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_firm_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tb.wrap_scroll_content(p1_scroll, _tab_firm_page, 14)

	_error_lbl = Label.new()
	_error_lbl.name = "SetupErrorLabel"
	_error_lbl.custom_minimum_size = Vector2(0.0, 18.0)
	_error_lbl.visible = true
	_error_lbl.text = ""
	_error_lbl.add_theme_font_override("font", _tb.bold_font())
	_error_lbl.add_theme_font_size_override("font_size", 13)
	_error_lbl.add_theme_color_override("font_color", INK_LOSS)
	_root_vbox.add_child(_error_lbl)

	var summary_card := PanelContainer.new()
	summary_card.name = "SetupSummaryBar"
	summary_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	summary_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 6, Color(0.91, 0.86, 0.77, 0.88)))
	_root_vbox.add_child(summary_card)

	_summary_lbl = Label.new()
	_summary_lbl.name = "SetupSummaryText"
	_summary_lbl.custom_minimum_size = Vector2(0.0, 20.0)
	_summary_lbl.clip_text = true
	_summary_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_summary_lbl.add_theme_font_override("font", _tb.bold_font())
	_summary_lbl.add_theme_font_size_override("font_size", 13)
	_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_summary_lbl)
	summary_card.add_child(_summary_lbl)

	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 8, 1)
	_root_vbox.add_child(bot_div)

	var footer := HBoxContainer.new()
	footer.name = "SetupFooter"
	footer.alignment = BoxContainer.ALIGNMENT_END
	footer.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(footer)

	_btn_cancel = Button.new()
	_btn_cancel.name = "BtnSetupCancel"
	_btn_cancel.text = "取消返回"
	_btn_cancel.custom_minimum_size = Vector2(FOOTER_BTN_W, FOOTER_BTN_H)
	_btn_cancel.add_theme_font_size_override("font_size", 15)
	_tb.style_secondary_button(_btn_cancel, [14, 6], "regular")
	UIMotion.attach_button_feedback(_btn_cancel)
	_btn_cancel.pressed.connect(_on_cancel_pressed)
	footer.add_child(_btn_cancel)

	_btn_prev_tab = Button.new()
	_btn_prev_tab.name = "BtnSetupPrevTab"
	_btn_prev_tab.text = "返回擇港"
	_btn_prev_tab.custom_minimum_size = Vector2(FOOTER_BTN_W, FOOTER_BTN_H)
	_btn_prev_tab.add_theme_font_size_override("font_size", 15)
	_tb.style_secondary_button(_btn_prev_tab, [14, 6], "regular")
	UIMotion.attach_button_feedback(_btn_prev_tab)
	_btn_prev_tab.pressed.connect(select_tab.bind(TAB_PORT))
	footer.add_child(_btn_prev_tab)

	_btn_next_tab = Button.new()
	_btn_next_tab.name = "BtnSetupNextTab"
	_btn_next_tab.text = "籌備商號"
	_btn_next_tab.custom_minimum_size = Vector2(FOOTER_BTN_W, FOOTER_BTN_H)
	_btn_next_tab.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_next_tab, [14, 6], "regular")
	UIMotion.attach_button_feedback(_btn_next_tab)
	_btn_next_tab.pressed.connect(select_tab.bind(TAB_FIRM))
	footer.add_child(_btn_next_tab)

	_btn_launch = Button.new()
	_btn_launch.name = "BtnSetupLaunch"
	_btn_launch.text = "揚帆啟程"
	_btn_launch.custom_minimum_size = Vector2(FOOTER_BTN_W, FOOTER_BTN_H)
	_btn_launch.focus_mode = Control.FOCUS_ALL
	_btn_launch.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_launch, [14, 6], "regular")
	UIMotion.attach_button_feedback(_btn_launch)
	_btn_launch.button_down.connect(_on_launch_btn_down)
	_btn_launch.gui_input.connect(_on_launch_btn_gui_input)
	_btn_launch.pressed.connect(_on_launch_btn_pressed)
	footer.add_child(_btn_launch)


func _build_tab_port_page() -> HBoxContainer:
	var page := HBoxContainer.new()
	page.name = "TabPortPage"
	page.add_theme_constant_override("separation", 16)

	# 左欄（約 62%）：海域快篩 ＋ 唯讀互動海圖 ＋ 十八港快選條
	var left_col := VBoxContainer.new()
	left_col.name = "SetupLeftColumn"
	left_col.custom_minimum_size = Vector2(COL_PORT_LEFT_WIDTH, 0.0)
	left_col.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.add_theme_constant_override("separation", 6)
	page.add_child(left_col)

	var region_row := HBoxContainer.new()
	region_row.name = "RegionFilterRow"
	region_row.add_theme_constant_override("separation", 6)
	left_col.add_child(region_row)

	for rf_v in REGION_FILTER_SPECS:
		var rf: Dictionary = rf_v as Dictionary
		var rid: String = String(rf["id"])
		var rbtn := Button.new()
		rbtn.name = "BtnRegion_%s" % rid
		rbtn.text = String(rf["label"])
		rbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		rbtn.custom_minimum_size = Vector2(0.0, REGION_CHIP_HEIGHT)
		rbtn.add_theme_font_size_override("font_size", 13)
		rbtn.clip_text = true
		rbtn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		if CIRCLE_CREST_KEYS.has(rid):
			rbtn.icon = _assets.get_scaled_icon_texture(String(CIRCLE_CREST_KEYS[rid]), 18)
			rbtn.expand_icon = false
		UIMotion.attach_button_feedback(rbtn)
		rbtn.pressed.connect(select_region_filter.bind(rid))
		region_row.add_child(rbtn)
		_region_buttons[rid] = rbtn

	var map_frame := PanelContainer.new()
	map_frame.name = "HomePortMapFrame"
	map_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	map_frame.clip_contents = true
	map_frame.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 6, Color(0.89, 0.84, 0.74, 0.78)))
	left_col.add_child(map_frame)

	_port_map_canvas = AutoRouteMapCanvas.new()
	_port_map_canvas.name = "HomePortMapCanvas"
	_port_map_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_port_map_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_port_map_canvas.custom_minimum_size = Vector2(0.0, 240.0)
	_port_map_canvas.setup_static_catalog(_assets, _tb, _map_layout_cfg, _world_map_cfg, _ports)
	_port_map_canvas.set_port_select_mode(true)
	_port_map_canvas.port_selected.connect(select_port)
	map_frame.add_child(_port_map_canvas)

	var port_grid := GridContainer.new()
	port_grid.name = "PortSelectionList"
	port_grid.columns = PORT_CHIP_COLS
	port_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	port_grid.size_flags_vertical = Control.SIZE_SHRINK_END
	port_grid.custom_minimum_size = Vector2(0.0, PORT_CHIP_HEIGHT * 2.0 + 12.0)
	port_grid.add_theme_constant_override("h_separation", 4)
	port_grid.add_theme_constant_override("v_separation", 4)
	left_col.add_child(port_grid)

	for pv in _ports:
		var pd: Dictionary = pv as Dictionary
		var cid: String = String(pd["city_id"])
		var btn := Button.new()
		btn.name = "BtnPort_%s" % cid
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0.0, PORT_CHIP_HEIGHT)
		btn.text = String(pd["name_zh"])
		btn.tooltip_text = "%s（%s・%s）" % [
			String(pd["name_zh"]),
			String(pd.get("trade_circle_name_zh", "")),
			String(pd.get("harbor_depth_zh", "")),
		]
		btn.add_theme_font_size_override("font_size", 14)
		btn.clip_text = true
		btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		UIMotion.attach_button_feedback(btn)
		btn.pressed.connect(select_port.bind(cid))
		port_grid.add_child(btn)
		_port_buttons[cid] = btn

	# 右欄（約 38%）：素底雙紅欄母港卷宗卡片
	var dossier_frame := UIPaperGridFrame.new()
	dossier_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dossier_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	dossier_frame.setup(_assets, _tb, [])
	dossier_frame.name = "HomePortDossierFrame"
	page.add_child(dossier_frame)

	var pv_vb: VBoxContainer = dossier_frame.body_container()
	pv_vb.add_theme_constant_override("separation", 10)
	var df_sb: StyleBoxTexture = dossier_frame.get_theme_stylebox("panel") as StyleBoxTexture
	if df_sb != null:
		df_sb.content_margin_left += 8.0
		df_sb.content_margin_right += 8.0
		df_sb.content_margin_top += 8.0
		df_sb.content_margin_bottom += 8.0

	var pv_top := HBoxContainer.new()
	pv_top.add_theme_constant_override("separation", 10)
	pv_vb.add_child(pv_top)

	var p_slot := PanelContainer.new()
	p_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	p_slot.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	pv_top.add_child(p_slot)

	_port_preview_icon = TextureRect.new()
	_port_preview_icon.custom_minimum_size = Vector2(PORT_ICON_SIZE, PORT_ICON_SIZE)
	_port_preview_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_port_preview_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_port_preview_icon.add_to_group("ui_decorative")
	p_slot.add_child(_port_preview_icon)

	var pv_hdr_col := VBoxContainer.new()
	pv_hdr_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pv_hdr_col.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pv_hdr_col.add_theme_constant_override("separation", 2)
	pv_top.add_child(pv_hdr_col)

	_port_preview_title = Label.new()
	_port_preview_title.name = "HomePortTitleLabel"
	_port_preview_title.add_theme_font_override("font", _tb.bold_font())
	_port_preview_title.add_theme_font_size_override("font_size", 20)
	_port_preview_title.add_theme_color_override("font_color", INK_DARK)
	pv_hdr_col.add_child(_port_preview_title)

	var circle_hb := HBoxContainer.new()
	circle_hb.name = "PortCircleCrestRow"
	circle_hb.add_theme_constant_override("separation", 6)
	pv_hdr_col.add_child(circle_hb)

	_port_circle_crest = TextureRect.new()
	_port_circle_crest.name = "PortCircleCrestIcon"
	_port_circle_crest.custom_minimum_size = Vector2(28.0, 28.0)
	_port_circle_crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_port_circle_crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_port_circle_crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_port_circle_crest.add_to_group("ui_decorative")
	circle_hb.add_child(_port_circle_crest)

	_port_circle_lbl = Label.new()
	_port_circle_lbl.name = "PortSpecCircleVal"
	_port_circle_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_port_circle_lbl.add_theme_font_size_override("font_size", 13)
	_port_circle_lbl.add_theme_color_override("font_color", INK_SUB)
	circle_hb.add_child(_port_circle_lbl)

	var d_div := UIInkDivider.new()
	d_div.setup(_assets, 8, 1)
	pv_vb.add_child(d_div)

	var pv_grid := GridContainer.new()
	pv_grid.name = "PortSpecGrid"
	pv_grid.columns = 2
	pv_grid.add_theme_constant_override("h_separation", 8)
	pv_grid.add_theme_constant_override("v_separation", 4)
	pv_vb.add_child(pv_grid)

	_port_preview_sub = _make_port_spec_value(pv_grid, "地方政權")
	_port_depth_lbl = _make_port_spec_value(pv_grid, "港口深淺")
	_port_depth_lbl.name = "PortSpecDepthVal"
	_port_tax_lbl = _make_port_spec_value(pv_grid, "開局基礎港稅")
	_port_tax_lbl.name = "PortSpecTaxVal"
	_port_preview_metrics = _make_port_spec_value(pv_grid, "開局人口")
	_port_preview_metrics.name = "HomePortPopLabel"

	var tax_div := UIInkDivider.new()
	tax_div.setup(_assets, 6, 1)
	pv_vb.add_child(tax_div)

	var tax_tile := PanelContainer.new()
	tax_tile.name = "PortTaxPermitNoteCard"
	tax_tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tax_tile.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	pv_vb.add_child(tax_tile)

	_port_tax_note_lbl = Label.new()
	_port_tax_note_lbl.name = "PortTaxPermitNoteText"
	_port_tax_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_port_tax_note_lbl.add_theme_font_size_override("font_size", 13)
	_port_tax_note_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_numeric_font(_port_tax_note_lbl)
	tax_tile.add_child(_port_tax_note_lbl)

	var sp_div := UIInkDivider.new()
	sp_div.setup(_assets, 6, 1)
	pv_vb.add_child(sp_div)

	var sp_tile := PanelContainer.new()
	sp_tile.name = "PortSpecialtyCard"
	sp_tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp_tile.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	pv_vb.add_child(sp_tile)

	var sp_vb := VBoxContainer.new()
	sp_vb.add_theme_constant_override("separation", 6)
	sp_tile.add_child(sp_vb)

	var sp_cap := Label.new()
	sp_cap.text = "本港特產物資"
	sp_cap.add_theme_font_override("font", _tb.bold_font())
	sp_cap.add_theme_font_size_override("font_size", 13)
	sp_cap.add_theme_color_override("font_color", INK_DARK)
	sp_vb.add_child(sp_cap)

	_port_specs_flow = HFlowContainer.new()
	_port_specs_flow.name = "PortSpecialtyFlow"
	_port_specs_flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_port_specs_flow.custom_minimum_size = Vector2(0.0, SPEC_ICON_SIZE + 6.0)
	_port_specs_flow.add_theme_constant_override("h_separation", 8)
	_port_specs_flow.add_theme_constant_override("v_separation", 4)
	sp_vb.add_child(_port_specs_flow)

	var wh_div := UIInkDivider.new()
	wh_div.setup(_assets, 6, 1)
	pv_vb.add_child(wh_div)

	var wh_note := Label.new()
	wh_note.text = "開局將於選定母港免費設立本號初始商棧"
	wh_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	wh_note.add_theme_font_size_override("font_size", 13)
	wh_note.add_theme_color_override("font_color", INK_PROFIT)
	pv_vb.add_child(wh_note)

	var pv_spacer := Control.new()
	pv_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pv_vb.add_child(pv_spacer)

	# 深船配淺港即時暗朱紅駁船警示牌（預留固定高度，切換港口／船型 0 px 跳動）
	_shallow_warning_panel = PanelContainer.new()
	_shallow_warning_panel.name = "ShallowPortWarningBanner"
	_shallow_warning_panel.custom_minimum_size = Vector2(0.0, 48.0)
	_shallow_warning_panel.visible = true
	_shallow_warning_panel.modulate.a = 0.0
	_shallow_warning_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, Color(1.0, 0.94, 0.91, 1.0)))
	pv_vb.add_child(_shallow_warning_panel)

	var warn_hb := HBoxContainer.new()
	warn_hb.add_theme_constant_override("separation", 8)
	_shallow_warning_panel.add_child(warn_hb)
	var warn_seal := UISealBadge.new()
	warn_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	warn_seal.setup(_assets, _tb, "駁船", 32)
	warn_hb.add_child(warn_seal)

	_shallow_warning_lbl = Label.new()
	_shallow_warning_lbl.name = "ShallowWarningText"
	_shallow_warning_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_shallow_warning_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_shallow_warning_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_shallow_warning_lbl.add_theme_font_override("font", _tb.bold_font())
	_shallow_warning_lbl.add_theme_font_size_override("font_size", 13)
	_shallow_warning_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_shallow_warning_lbl)
	warn_hb.add_child(_shallow_warning_lbl)

	return page


func _build_tab_firm_page() -> Control:
	var page := GridContainer.new()
	page.name = "TabFirmPage"
	page.columns = 2
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("h_separation", 16)
	page.add_theme_constant_override("v_separation", 0)

	# 左欄 50%：商號名諱、起步規模、起始庫銀、世局種子
	var left_frame := UIPaperGridFrame.new()
	left_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_frame.setup(_assets, _tb, [])
	left_frame.name = "FirmLeftDossier"
	page.add_child(left_frame)

	var l_vb: VBoxContainer = left_frame.body_container()
	l_vb.add_theme_constant_override("separation", 5)

	_add_section_header(l_vb, "本號商號名諱")
	var firm_row := HBoxContainer.new()
	firm_row.add_theme_constant_override("separation", 8)
	l_vb.add_child(firm_row)

	_firm_edit = LineEdit.new()
	_firm_edit.name = "InputFirmName"
	_firm_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_firm_edit.custom_minimum_size = Vector2(0.0, 38.0)
	_firm_edit.max_length = int(_defaults.get("firm_name_max_chars", 16))
	_firm_edit.placeholder_text = "請輸入商號名諱"
	_firm_edit.add_theme_font_size_override("font_size", 14)
	_firm_edit.text_changed.connect(func(_t: String) -> void: _refresh_summary_bar())
	_firm_edit.focus_exited.connect(_on_setup_line_edit_focus_exited)
	firm_row.add_child(_firm_edit)

	var firm_hint := Label.new()
	firm_hint.text = "限 %d 字" % _firm_edit.max_length
	firm_hint.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	firm_hint.add_theme_font_size_override("font_size", 12)
	firm_hint.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(firm_hint)
	firm_row.add_child(firm_hint)

	_add_section_header(l_vb, "起步規模")
	var preset_hb := GridContainer.new()
	preset_hb.name = "StartingPresetsRow"
	preset_hb.columns = 3
	preset_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preset_hb.add_theme_constant_override("h_separation", 8)
	preset_hb.add_theme_constant_override("v_separation", 0)
	l_vb.add_child(preset_hb)

	var p_idx: int = 0
	for pr_v in _presets:
		var pr: Dictionary = pr_v as Dictionary
		var pid: String = String(pr["id"])
		var st_id: String = String(pr["ship_type_id"])
		var s_short: String = String((_ships_by_id.get(st_id, {}) as Dictionary).get("name_zh", st_id)).split("（")[0]
		var pr_silver_txt: String = _format_silver_2dp_from_str(String(pr["starting_silver"]))
		var btn_p := Button.new()
		btn_p.name = "BtnPreset_%s" % pid
		btn_p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_p.custom_minimum_size = Vector2(150.0, 66.0)
		btn_p.clip_text = true
		btn_p.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		btn_p.text = "%s\n%s 兩\n%s" % [String(pr["name_zh"]), pr_silver_txt, s_short]
		btn_p.add_theme_font_size_override("font_size", 14)
		var emblem_key: String = String(START_PRESET_EMBLEM_KEYS.get(pid, ""))
		if emblem_key.is_empty() and p_idx < START_PRESET_EMBLEM_FALLBACK_ORDER.size():
			emblem_key = String(START_PRESET_EMBLEM_FALLBACK_ORDER[p_idx])
		if not emblem_key.is_empty():
			btn_p.icon = _assets.get_scaled_icon_texture(emblem_key, 20)
			btn_p.expand_icon = false
		_tb.apply_numeric_font(btn_p)
		UIMotion.attach_button_feedback(btn_p)
		btn_p.pressed.connect(apply_preset.bind(pid))
		preset_hb.add_child(btn_p)
		_preset_buttons[pid] = btn_p
		p_idx += 1

	_add_section_header(l_vb, "起始庫銀")
	var silver_row := HBoxContainer.new()
	silver_row.add_theme_constant_override("separation", 8)
	l_vb.add_child(silver_row)

	var step_str: String = String(_defaults.get("starting_silver_step", "5000"))
	var step_2dp: String = _format_silver_2dp_from_str(step_str)
	var btn_minus := Button.new()
	btn_minus.name = "BtnSilverMinus"
	btn_minus.text = "-%s" % step_2dp
	btn_minus.custom_minimum_size = Vector2(STEP_BTN_W, STEP_BTN_H)
	btn_minus.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(btn_minus)
	_tb.style_secondary_button(btn_minus, [8, 4], "regular")
	UIMotion.attach_button_feedback(btn_minus)
	btn_minus.pressed.connect(_adjust_starting_silver.bind(-1))
	silver_row.add_child(btn_minus)

	_silver_edit = LineEdit.new()
	_silver_edit.name = "InputStartingSilver"
	_silver_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_silver_edit.custom_minimum_size = Vector2(150.0, 34.0)
	_silver_edit.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_silver_edit.add_theme_font_size_override("font_size", 14)
	_tb.apply_bold_numeric_font(_silver_edit)
	_silver_edit.text_changed.connect(func(_t: String) -> void:
		_sync_preset_highlight_from_inputs()
		_refresh_summary_bar()
	)
	_silver_edit.focus_exited.connect(_on_setup_line_edit_focus_exited)
	silver_row.add_child(_silver_edit)

	var silver_unit := Label.new()
	silver_unit.text = "兩"
	silver_unit.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	silver_unit.add_theme_font_override("font", _tb.bold_font())
	silver_unit.add_theme_font_size_override("font_size", 14)
	silver_unit.add_theme_color_override("font_color", INK_DARK)
	silver_row.add_child(silver_unit)

	var btn_plus := Button.new()
	btn_plus.name = "BtnSilverPlus"
	btn_plus.text = "+%s" % step_2dp
	btn_plus.custom_minimum_size = Vector2(STEP_BTN_W, STEP_BTN_H)
	btn_plus.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(btn_plus)
	_tb.style_secondary_button(btn_plus, [8, 4], "regular")
	UIMotion.attach_button_feedback(btn_plus)
	btn_plus.pressed.connect(_adjust_starting_silver.bind(1))
	silver_row.add_child(btn_plus)

	_silver_range_lbl = Label.new()
	_silver_range_lbl.add_theme_font_size_override("font_size", 12)
	_silver_range_lbl.add_theme_color_override("font_color", INK_SUB)
	_silver_range_lbl.text = "核定範圍：%s 至 %s 兩" % [
		_format_silver_2dp_from_str(String(_defaults.get("starting_silver_min", "10000"))),
		_format_silver_2dp_from_str(String(_defaults.get("starting_silver_max", "200000"))),
	]
	_tb.apply_numeric_font(_silver_range_lbl)
	l_vb.add_child(_silver_range_lbl)

	_add_section_header(l_vb, "天下世局種子")
	var seed_row := HBoxContainer.new()
	seed_row.add_theme_constant_override("separation", 8)
	l_vb.add_child(seed_row)

	var seed_lbl := Label.new()
	seed_lbl.text = "世局種子"
	seed_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	seed_lbl.add_theme_font_override("font", _tb.bold_font())
	seed_lbl.add_theme_font_size_override("font_size", 14)
	seed_lbl.add_theme_color_override("font_color", INK_DARK)
	seed_row.add_child(seed_lbl)

	_seed_edit = LineEdit.new()
	_seed_edit.name = "InputWorldSeed"
	_seed_edit.custom_minimum_size = Vector2(SEED_EDIT_MIN_W, 34.0)
	_seed_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_seed_edit.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_seed_edit.select_all_on_focus = true
	_seed_edit.add_theme_font_size_override("font_size", 14)
	_tb.apply_bold_numeric_font(_seed_edit)
	_seed_edit.focus_exited.connect(_on_setup_line_edit_focus_exited)
	seed_row.add_child(_seed_edit)

	var btn_roll := Button.new()
	btn_roll.name = "BtnRollSeed"
	btn_roll.text = "隨機重骰"
	btn_roll.custom_minimum_size = Vector2(106.0, 34.0)
	btn_roll.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_roll, [10, 4], "regular")
	UIMotion.attach_button_feedback(btn_roll)
	btn_roll.pressed.connect(roll_random_seed)
	seed_row.add_child(btn_roll)

	_seed_range_lbl = Label.new()
	_seed_range_lbl.add_theme_font_size_override("font_size", 12)
	_seed_range_lbl.add_theme_color_override("font_color", INK_SUB)
	_seed_range_lbl.text = "有效整數範圍：%d 至 %d（同種子將重現相同初始市況與名冊）" % [
		int(_defaults.get("seed_min", 1)),
		int(_defaults.get("seed_max", 2147483647)),
	]
	_tb.apply_numeric_font(_seed_range_lbl)
	l_vb.add_child(_seed_range_lbl)

	var l_spacer := Control.new()
	l_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	l_vb.add_child(l_spacer)

	var note_card := PanelContainer.new()
	note_card.name = "FirmOpeningNoteCard"
	note_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, Color(0.98, 0.96, 0.90, 1.0)))
	l_vb.add_child(note_card)

	var note_lbl := Label.new()
	note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note_lbl.text = "開局須知：本號將於選定母港獲贈初始商棧，且首日享有該商圈一階商引八折稅惠；同行商號亦依本號起步規格公平起航。"
	note_lbl.add_theme_font_size_override("font_size", 12)
	note_lbl.add_theme_color_override("font_color", INK_SUB)
	note_card.add_child(note_lbl)

	# 右欄 50%：三款純商船旗艦 ＆ 同行商戰格局（公平鏡像 ＋ 三維折疊微調）
	var right_frame := UIPaperGridFrame.new()
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.setup(_assets, _tb, [])
	right_frame.name = "FirmRightDossier"
	page.add_child(right_frame)

	var r_vb: VBoxContainer = right_frame.body_container()
	r_vb.add_theme_constant_override("separation", 6)

	_add_section_header(r_vb, "初始座艦（民營商船）")

	_ship_cards_box = HBoxContainer.new()
	_ship_cards_box.name = "ShipCardsRow"
	_ship_cards_box.add_theme_constant_override("separation", 8)
	r_vb.add_child(_ship_cards_box)

	for sv in _ships:
		var sd: Dictionary = sv as Dictionary
		var st_id: String = String(sd["ship_type_id"])
		var card := PanelContainer.new()
		card.name = "ShipCard_%s" % st_id
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 7))
		_ship_cards_box.add_child(card)
		_ship_card_panels[st_id] = card

		var cvb := VBoxContainer.new()
		cvb.add_theme_constant_override("separation", 5)
		card.add_child(cvb)

		var top_hb := HBoxContainer.new()
		top_hb.add_theme_constant_override("separation", 6)
		cvb.add_child(top_hb)

		var s_tex := TextureRect.new()
		s_tex.texture = _assets.get_ship_texture(st_id)
		s_tex.custom_minimum_size = Vector2(SHIP_ICON_SIZE, SHIP_ICON_SIZE)
		s_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		s_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		s_tex.add_to_group("ui_decorative")
		top_hb.add_child(s_tex)

		var name_col := VBoxContainer.new()
		name_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_col.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_col.add_theme_constant_override("separation", 2)
		top_hb.add_child(name_col)

		var short_nm: String = String(sd["name_zh"]).split("（")[0]
		var s_name_lbl := Label.new()
		s_name_lbl.text = short_nm
		s_name_lbl.add_theme_font_override("font", _tb.bold_font())
		s_name_lbl.add_theme_font_size_override("font_size", 15)
		s_name_lbl.add_theme_color_override("font_color", INK_DARK)
		name_col.add_child(s_name_lbl)

		var is_deep: bool = String(sd["draft_class"]) == "deep"
		var d_seal := UISealBadge.new()
		d_seal.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		d_seal.setup(_assets, _tb, "深水" if is_deep else "淺水", 28)
		name_col.add_child(d_seal)

		var stat_grid := GridContainer.new()
		stat_grid.columns = 2
		stat_grid.add_theme_constant_override("h_separation", 6)
		stat_grid.add_theme_constant_override("v_separation", 3)
		cvb.add_child(stat_grid)
		var cargo_txt: String = _strip_trailing_dot_zero(String(sd["cargo_capacity_text"]))
		var spd_txt: String = _strip_trailing_dot_zero(String(sd["speed_per_day_text"]))
		_add_icon_stat_cell(stat_grid, "UI_Icon_Stat_Cargo", "%s 格" % cargo_txt, "艙容：%s 格" % cargo_txt)
		_add_icon_stat_cell(stat_grid, "UI_Icon_Stat_Crew", "%d 人" % int(sd["standard_crew"]), "標準水手：%d 人" % int(sd["standard_crew"]))
		_add_icon_stat_cell(stat_grid, "UI_Icon_Stat_Sail", "日航 %s 格" % spd_txt, "日航程：日航 %s 格" % spd_txt)
		_add_icon_stat_cell(stat_grid, "UI_Icon_Stat_Armory", "%d 門" % int(sd.get("cannons", 0)), "火砲：%d 門" % int(sd.get("cannons", 0)))

		var pick_btn := Button.new()
		pick_btn.name = "BtnShip_%s" % st_id
		pick_btn.text = "選用%s" % short_nm
		pick_btn.custom_minimum_size = Vector2(0.0, 28.0)
		pick_btn.add_theme_font_size_override("font_size", 14)
		UIMotion.attach_button_feedback(pick_btn)
		pick_btn.pressed.connect(select_ship.bind(st_id))
		cvb.add_child(pick_btn)
		_ship_buttons[st_id] = pick_btn

	_tab2_warning_panel = PanelContainer.new()
	_tab2_warning_panel.name = "Tab2ShallowWarningBanner"
	_tab2_warning_panel.custom_minimum_size = Vector2(0.0, 24.0)
	_tab2_warning_panel.visible = true
	_tab2_warning_panel.modulate.a = 0.0
	_tab2_warning_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 3, Color(1.0, 0.94, 0.91, 1.0)))
	r_vb.add_child(_tab2_warning_panel)

	_tab2_warning_lbl = Label.new()
	_tab2_warning_lbl.name = "Tab2ShallowWarningText"
	_tab2_warning_lbl.clip_text = true
	_tab2_warning_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_tab2_warning_lbl.add_theme_font_override("font", _tb.bold_font())
	_tab2_warning_lbl.add_theme_font_size_override("font_size", 12)
	_tab2_warning_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_tab2_warning_lbl)
	_tab2_warning_panel.add_child(_tab2_warning_lbl)

	_add_section_header(r_vb, "同行商戰格局", "設定同行傳奇商號數量與三維商戰強度；開局本銀與座艦與本號完全相同")

	var mirror_card := PanelContainer.new()
	mirror_card.name = "MirrorStartBanner"
	mirror_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, Color(0.95, 0.98, 0.95, 1.0)))
	r_vb.add_child(mirror_card)

	_mirror_note_lbl = Label.new()
	_mirror_note_lbl.name = "MirrorStartNote"
	_mirror_note_lbl.text = MIRROR_NOTE_TEXT
	_mirror_note_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_mirror_note_lbl.add_theme_font_override("font", _tb.bold_font())
	_mirror_note_lbl.add_theme_font_size_override("font_size", 13)
	_mirror_note_lbl.add_theme_color_override("font_color", INK_PROFIT)
	mirror_card.add_child(_mirror_note_lbl)

	# 獨立同行字號（四家 / 六家 / 八家 / 十二家）
	var rc_row := HBoxContainer.new()
	rc_row.name = "RivalCountRow"
	rc_row.add_theme_constant_override("separation", 6)
	r_vb.add_child(rc_row)

	var rc_lbl := Label.new()
	rc_lbl.text = "同行字號"
	rc_lbl.custom_minimum_size = Vector2(72.0, 0.0)
	rc_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	rc_lbl.add_theme_font_override("font", _tb.bold_font())
	rc_lbl.add_theme_font_size_override("font_size", 14)
	rc_lbl.add_theme_color_override("font_color", INK_DARK)
	rc_row.add_child(rc_lbl)

	var count_opts_raw: Array = _defaults.get("rival_count_options", RIVAL_COUNT_OPTIONS_FALLBACK) as Array
	var rc_grid := GridContainer.new()
	rc_grid.name = "RivalCountButtonsGrid"
	rc_grid.columns = maxi(1, count_opts_raw.size())
	rc_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rc_grid.add_theme_constant_override("h_separation", 6)
	rc_grid.add_theme_constant_override("v_separation", 0)
	rc_row.add_child(rc_grid)
	for cv in count_opts_raw:
		var c_int: int = int(cv)
		var b_rc := Button.new()
		b_rc.name = "BtnRivalCount_%d" % c_int
		b_rc.text = String(RIVAL_COUNT_LABELS.get(c_int, "%d家" % c_int))
		b_rc.tooltip_text = String(RIVAL_COUNT_TIPS.get(c_int, ""))
		b_rc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_rc.custom_minimum_size = Vector2(0.0, 30.0)
		b_rc.add_theme_font_size_override("font_size", 14)
		b_rc.clip_text = true
		b_rc.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		UIMotion.attach_button_feedback(b_rc)
		b_rc.pressed.connect(select_rival_count.bind(c_int))
		rc_grid.add_child(b_rc)
		_rival_count_buttons[c_int] = b_rc

	# 宿敵強度（寬裕試航 / 標準商戰 / 群雄逐鹿 / 自訂格局）
	var rd_row := HBoxContainer.new()
	rd_row.name = "RivalDifficultyRow"
	rd_row.add_theme_constant_override("separation", 6)
	r_vb.add_child(rd_row)

	var rd_lbl := Label.new()
	rd_lbl.text = "宿敵強度"
	rd_lbl.custom_minimum_size = Vector2(72.0, 0.0)
	rd_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	rd_lbl.add_theme_font_override("font", _tb.bold_font())
	rd_lbl.add_theme_font_size_override("font_size", 14)
	rd_lbl.add_theme_color_override("font_color", INK_DARK)
	rd_row.add_child(rd_lbl)

	var diff_keys: Array = _defaults.get("rival_difficulty_presets", ["relaxed", "standard", "cutthroat", "custom"]) as Array
	var rd_grid := GridContainer.new()
	rd_grid.name = "RivalDifficultyButtonsGrid"
	rd_grid.columns = maxi(1, diff_keys.size())
	rd_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rd_grid.add_theme_constant_override("h_separation", 6)
	rd_grid.add_theme_constant_override("v_separation", 0)
	rd_row.add_child(rd_grid)
	for dkv in diff_keys:
		var did: String = String(dkv)
		var b_rd := Button.new()
		b_rd.name = "BtnRivalDifficulty_%s" % did
		b_rd.text = String(_diff_label_by_id.get(did, did))
		b_rd.tooltip_text = String(DIFFICULTY_TIPS.get(did, ""))
		b_rd.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_rd.custom_minimum_size = Vector2(0.0, 30.0)
		b_rd.add_theme_font_size_override("font_size", 14)
		b_rd.clip_text = true
		b_rd.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		UIMotion.attach_button_feedback(b_rd)
		b_rd.pressed.connect(select_rival_difficulty.bind(did))
		rd_grid.add_child(b_rd)
		_rival_difficulty_buttons[did] = b_rd

	# 可折疊三維微調控制列（預設收合）
	var toggle_row := HBoxContainer.new()
	toggle_row.name = "RivalCustomToggleRow"
	toggle_row.add_theme_constant_override("separation", 8)
	r_vb.add_child(toggle_row)

	_btn_toggle_custom = Button.new()
	_btn_toggle_custom.name = "BtnToggleRivalCustom"
	_btn_toggle_custom.text = "展開三維微調"
	_btn_toggle_custom.custom_minimum_size = Vector2(118.0, 26.0)
	_btn_toggle_custom.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_toggle_custom, [8, 2], "compact")
	UIMotion.attach_button_feedback(_btn_toggle_custom)
	_btn_toggle_custom.pressed.connect(func() -> void: set_custom_dimensions_expanded(not _custom_dims_expanded))
	toggle_row.add_child(_btn_toggle_custom)

	_rival_dim_summary_lbl = Label.new()
	_rival_dim_summary_lbl.name = "RivalDimSummaryLabel"
	_rival_dim_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rival_dim_summary_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_rival_dim_summary_lbl.clip_text = true
	_rival_dim_summary_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_rival_dim_summary_lbl.add_theme_font_size_override("font_size", 12)
	_rival_dim_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	toggle_row.add_child(_rival_dim_summary_lbl)

	_rival_custom_box = PanelContainer.new()
	_rival_custom_box.name = "RivalCustomDimensionsBox"
	_rival_custom_box.visible = false
	_rival_custom_box.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, Color(0.89, 0.84, 0.74, 0.78)))
	r_vb.add_child(_rival_custom_box)

	var custom_vb := VBoxContainer.new()
	custom_vb.add_theme_constant_override("separation", 4)
	_rival_custom_box.add_child(custom_vb)

	_build_rival_dimension_row(
		custom_vb,
		"RivalTradeFleetRow",
		"跑商與艦隊節奏",
		"BtnRivalTF",
		_get_tf_options(),
		_rival_tf_buttons,
		select_rival_trade_fleet
	)
	_build_rival_dimension_row(
		custom_vb,
		"RivalIndustryRow",
		"實業擴張野心",
		"BtnRivalInd",
		_get_ind_options(),
		_rival_ind_buttons,
		select_rival_industry
	)
	_build_rival_dimension_row(
		custom_vb,
		"RivalPoliticsRow",
		"官商博弈手腕",
		"BtnRivalPol",
		_get_pol_options(),
		_rival_pol_buttons,
		select_rival_politics
	)

	var r_spacer := Control.new()
	r_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	r_vb.add_child(r_spacer)

	return page


func _build_rival_dimension_row(
		parent: Node,
		row_name: String,
		label_txt: String,
		btn_prefix: String,
		options: Array,
		target_dict: Dictionary,
		callback: Callable) -> void:
	var row := HBoxContainer.new()
	row.name = row_name
	row.add_theme_constant_override("separation", 6)
	parent.add_child(row)

	var lbl := Label.new()
	lbl.text = label_txt
	lbl.custom_minimum_size = Vector2(104.0, 0.0)
	lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl.add_theme_font_override("font", _tb.bold_font())
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", INK_DARK)
	row.add_child(lbl)

	var btn_grid := GridContainer.new()
	btn_grid.columns = maxi(1, options.size())
	btn_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_grid.add_theme_constant_override("h_separation", 6)
	btn_grid.add_theme_constant_override("v_separation", 0)
	row.add_child(btn_grid)

	for opt_v in options:
		var opt: Dictionary = opt_v as Dictionary
		var oid: String = String(opt["id"])
		var btn := Button.new()
		btn.name = "%s_%s" % [btn_prefix, oid]
		btn.text = String(opt["label"])
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0.0, 28.0)
		btn.add_theme_font_size_override("font_size", 14)
		btn.clip_text = true
		btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		UIMotion.attach_button_feedback(btn)
		btn.pressed.connect(callback.bind(oid))
		btn_grid.add_child(btn)
		target_dict[oid] = btn


func _add_icon_stat_cell(parent: Node, icon_key: String, val_txt: String, tip: String) -> void:
	var hb := HBoxContainer.new()
	hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_theme_constant_override("separation", 2)
	hb.tooltip_text = tip
	parent.add_child(hb)

	var ico := TextureRect.new()
	ico.texture = _assets.get_texture(icon_key)
	ico.custom_minimum_size = Vector2(STAT_ICON_SIZE, STAT_ICON_SIZE)
	ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ico.add_to_group("ui_decorative")
	hb.add_child(ico)

	var lbl := Label.new()
	lbl.text = val_txt
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.clip_text = false
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(lbl)
	hb.add_child(lbl)


func _make_port_spec_value(parent: Node, cap_txt: String) -> Label:
	var tile := PanelContainer.new()
	tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tile.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 6, Color(0.89, 0.84, 0.74, 0.78)))
	parent.add_child(tile)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	tile.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = "—"
	val.clip_text = true
	val.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _reset_launch_flags() -> void:
	_launching = false
	_launch_click_armed = false
	_launch_click_dispatched = false
	_launch_click_cancelled = false


func _reset_to_defaults() -> void:
	_reset_launch_flags()
	_clear_error()
	_npc_name_seed_override = 0
	_mirror_player_start = true
	_active_region_filter = "all"
	_custom_dims_expanded = false

	_firm_edit.text = String(_defaults.get("player_display_name", "大明海商"))
	_seed_edit.text = str(int(_defaults.get("default_seed", 42)))

	var def_port: String = String(_defaults.get("home_port_id", "hongkong"))
	if not _ports_by_id.has(def_port) and not _ports.is_empty():
		def_port = String((_ports[0] as Dictionary)["city_id"])
	_selected_port_id = def_port

	_selected_rival_count = int(_defaults.get("default_rival_count", 8))
	if not _rival_count_buttons.has(_selected_rival_count):
		_selected_rival_count = 8

	_selected_rival_preset_id = String(_defaults.get("default_rival_starting_preset_id", "steady"))
	var def_diff: String = String(_defaults.get("default_rival_difficulty", "standard"))
	if not DIFFICULTY_PRESET_MAP.has(def_diff):
		def_diff = "standard"
	_selected_rival_difficulty = def_diff
	var preset_dims: Dictionary = DIFFICULTY_PRESET_MAP[def_diff] as Dictionary
	_selected_trade_fleet_profile = String(preset_dims["trade_fleet"])
	_selected_industry_profile = String(preset_dims["industry"])
	_selected_politics_profile = String(preset_dims["politics"])
	_sync_legacy_aggression_from_tf()

	apply_preset("steady")
	_apply_region_filter_to_map()
	select_tab(TAB_PORT)


func open_modal(reset_defaults: bool = true) -> void:
	_reset_launch_flags()
	if reset_defaults:
		_reset_to_defaults()
	visible = true
	_update_frame_clamp()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	_reset_launch_flags()
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		cancelled.emit()
	)


func _on_cancel_pressed() -> void:
	close_modal()


func _on_tab_changed(idx: int, _tab_id: String) -> void:
	select_tab(idx)


func select_tab(tab_idx: int) -> void:
	_active_tab = clampi(tab_idx, TAB_PORT, TAB_FIRM)
	if _tab_bar != null and _tab_bar.active_index() != _active_tab:
		_tab_bar.set_active_index(_active_tab, false)
	if _tab_port_scroll != null:
		_tab_port_scroll.visible = (_active_tab == TAB_PORT)
	if _tab_firm_scroll != null:
		_tab_firm_scroll.visible = (_active_tab == TAB_FIRM)
	if _tab_port_page != null:
		_tab_port_page.visible = (_active_tab == TAB_PORT)
	if _tab_firm_page != null:
		_tab_firm_page.visible = (_active_tab == TAB_FIRM)
	if _btn_cancel != null:
		_btn_cancel.visible = (_active_tab == TAB_PORT)
	if _btn_next_tab != null:
		_btn_next_tab.visible = (_active_tab == TAB_PORT)
	if _btn_prev_tab != null:
		_btn_prev_tab.visible = (_active_tab == TAB_FIRM)
	if _btn_launch != null:
		_btn_launch.visible = (_active_tab == TAB_FIRM)
	if _active_tab == TAB_PORT and _port_map_canvas != null:
		_port_map_canvas.queue_redraw()


func get_active_tab() -> int:
	return _active_tab


func get_tab_bar() -> UITabBar:
	return _tab_bar


func select_region_filter(circle_id: String) -> void:
	_active_region_filter = circle_id if not circle_id.is_empty() else "all"
	_apply_region_filter_to_map()
	_refresh_selections()


func get_region_filter() -> String:
	return _active_region_filter


func _apply_region_filter_to_map() -> void:
	if _port_map_canvas == null:
		return
	if _active_region_filter == "all":
		_port_map_canvas.set_highlighted_ports([])
		return
	var matched: Array = []
	for pv in _ports:
		var pd: Dictionary = pv as Dictionary
		if String(pd.get("trade_circle_id", "")) == _active_region_filter:
			matched.append(String(pd["city_id"]))
	_port_map_canvas.set_highlighted_ports(matched)


func set_firm_name(name_s: String) -> void:
	if _firm_edit != null:
		_firm_edit.text = name_s
	_refresh_summary_bar()


func set_starting_silver(silver_str: String) -> void:
	if _silver_edit != null:
		var parsed: Array = _parse_silver_int_strict(silver_str)
		if bool(parsed[0]):
			_silver_edit.text = _format_silver_2dp_int(int(parsed[1]))
		else:
			_silver_edit.text = silver_str.strip_edges()
	_sync_preset_highlight_from_inputs()
	_refresh_summary_bar()


func set_seed_value(seed_val: int) -> void:
	if _seed_edit != null:
		_seed_edit.text = str(seed_val)


func set_npc_name_seed(seed_val: int) -> void:
	_npc_name_seed_override = maxi(0, seed_val)


func roll_random_seed() -> int:
	var min_s: int = int(_defaults.get("seed_min", 1))
	var max_s: int = int(_defaults.get("seed_max", 2147483647))
	var rolled: int = _rng.randi_range(min_s, mini(max_s, 9999999))
	set_seed_value(rolled)
	return rolled


func _parse_int_strict(txt: String) -> Array:
	var s: String = txt.strip_edges().replace(",", "")
	if s.is_empty() or not s.is_valid_int():
		return [false, 0]
	return [true, int(s)]


func _parse_silver_int_strict(txt: String) -> Array:
	var s: String = txt.strip_edges().replace(",", "")
	if s.is_empty():
		return [false, 0]
	if s.is_valid_int():
		return [true, int(s)]
	if s.contains("."):
		var parts: PackedStringArray = s.split(".")
		if parts.size() == 2 and parts[0].is_valid_int() and parts[1].is_valid_int():
			if parts[1] == "0" or parts[1] == "00":
				return [true, int(parts[0])]
	return [false, 0]


func _format_silver_2dp_int(val: int) -> String:
	return "%s.00" % GameSession._insert_commas(str(val))


func _format_silver_2dp_from_str(txt: String) -> String:
	var parsed: Array = _parse_silver_int_strict(txt)
	if bool(parsed[0]):
		return _format_silver_2dp_int(int(parsed[1]))
	return _ensure_two_decimals(txt.strip_edges().replace(",", ""))


func _ensure_two_decimals(txt: String) -> String:
	var s: String = txt.strip_edges()
	if s.is_empty():
		return "0.00"
	if not s.contains("."):
		return "%s.00" % s
	var parts: PackedStringArray = s.split(".")
	if parts.size() != 2:
		return s
	var dec: String = parts[1]
	while dec.length() < 2:
		dec += "0"
	return "%s.%s" % [parts[0], dec.left(2)]


func _strip_trailing_dot_zero(txt: String) -> String:
	var s: String = txt.strip_edges()
	if s.ends_with(".0"):
		return s.left(s.length() - 2)
	return s


func _adjust_starting_silver(dir_sign: int) -> void:
	var cur_r: Array = _parse_silver_int_strict(_silver_edit.text)
	var def_val: int = int(String(_defaults.get("starting_silver", "50000")))
	var cur_v: int = int(cur_r[1]) if bool(cur_r[0]) else def_val
	var step_v: int = maxi(1, int(String(_defaults.get("starting_silver_step", "5000"))))
	var min_v: int = int(String(_defaults.get("starting_silver_min", "10000")))
	var max_v: int = int(String(_defaults.get("starting_silver_max", "200000")))
	var next_v: int = clampi(cur_v + dir_sign * step_v, min_v, max_v)
	set_starting_silver(str(next_v))


func apply_preset(preset_id: String) -> void:
	_active_preset_id = preset_id
	var chosen: Dictionary = {}
	for pr_v in _presets:
		var pr: Dictionary = pr_v as Dictionary
		if String(pr["id"]) == preset_id:
			chosen = pr
			break
	if chosen.is_empty() and not _presets.is_empty():
		chosen = _presets[0] as Dictionary
		_active_preset_id = String(chosen.get("id", ""))
	if not chosen.is_empty():
		if _silver_edit != null:
			_silver_edit.text = _format_silver_2dp_from_str(String(chosen.get("starting_silver", "50000")))
		var st_id: String = String(chosen.get("ship_type_id", "fuchuan"))
		if _ships_by_id.has(st_id):
			_selected_ship_id = st_id
	_refresh_selections()


func select_port(city_id: String) -> void:
	if _ports_by_id.has(city_id):
		_selected_port_id = city_id
		_refresh_selections()


func select_ship(ship_type_id: String) -> void:
	if _ships_by_id.has(ship_type_id):
		_selected_ship_id = ship_type_id
		_sync_preset_highlight_from_inputs()
		_refresh_selections()


func select_rival_count(count_val: int) -> void:
	if _rival_count_buttons.has(count_val):
		_selected_rival_count = count_val
		_refresh_selections()


## 舊版相容介面：G32B 已統一改採鏡像公平開局（移除 UI 同行家底三鈕列）。
func select_rival_starting_preset(preset_id: String) -> void:
	if preset_id in ["humble", "steady", "wealthy"]:
		_selected_rival_preset_id = preset_id


## 舊版相容介面：映射至三維宿敵之跑商與艦隊節奏。
func select_rival_aggression(agg_id: String) -> void:
	if agg_id == "gentle":
		_selected_rival_aggression = "gentle"
		select_rival_trade_fleet("relaxed")
	elif agg_id == "standard":
		_selected_rival_aggression = "standard"
		select_rival_trade_fleet("standard")
	elif agg_id == "cutthroat":
		_selected_rival_aggression = "cutthroat"
		select_rival_trade_fleet("cutthroat")


func select_rival_difficulty(preset_id: String) -> void:
	var kept_rc: int = _selected_rival_count
	if preset_id == "custom":
		_selected_rival_difficulty = "custom"
		_custom_dims_expanded = true
		_selected_rival_count = kept_rc
		_refresh_selections()
		return
	if DIFFICULTY_PRESET_MAP.has(preset_id):
		_selected_rival_difficulty = preset_id
		var dims: Dictionary = DIFFICULTY_PRESET_MAP[preset_id] as Dictionary
		_selected_trade_fleet_profile = String(dims["trade_fleet"])
		_selected_industry_profile = String(dims["industry"])
		_selected_politics_profile = String(dims["politics"])
		_selected_rival_count = kept_rc
		_sync_legacy_aggression_from_tf()
		_refresh_selections()


func select_rival_trade_fleet(profile_id: String) -> void:
	if _rival_tf_buttons.has(profile_id):
		_selected_trade_fleet_profile = profile_id
		_sync_legacy_aggression_from_tf()
		_recompute_difficulty_from_dims()
		_refresh_selections()


func select_rival_industry(profile_id: String) -> void:
	if _rival_ind_buttons.has(profile_id):
		_selected_industry_profile = profile_id
		_recompute_difficulty_from_dims()
		_refresh_selections()


func select_rival_politics(profile_id: String) -> void:
	if _rival_pol_buttons.has(profile_id):
		_selected_politics_profile = profile_id
		_recompute_difficulty_from_dims()
		_refresh_selections()


func set_custom_dimensions_expanded(expanded: bool) -> void:
	_custom_dims_expanded = expanded
	_refresh_custom_box_visibility()


func is_custom_dimensions_expanded() -> bool:
	return _custom_dims_expanded


func _sync_legacy_aggression_from_tf() -> void:
	if _selected_trade_fleet_profile == "relaxed":
		_selected_rival_aggression = "gentle"
	elif _selected_trade_fleet_profile == "cutthroat":
		_selected_rival_aggression = "cutthroat"
	else:
		_selected_rival_aggression = "standard"


func _recompute_difficulty_from_dims() -> void:
	for dk_v in DIFFICULTY_PRESET_MAP:
		var dk: String = String(dk_v)
		var dims: Dictionary = DIFFICULTY_PRESET_MAP[dk_v] as Dictionary
		if (
			String(dims["trade_fleet"]) == _selected_trade_fleet_profile
			and String(dims["industry"]) == _selected_industry_profile
			and String(dims["politics"]) == _selected_politics_profile
		):
			_selected_rival_difficulty = dk
			return
	_selected_rival_difficulty = "custom"


func _sync_preset_highlight_from_inputs(force: bool = false) -> void:
	var prev_preset_id: String = _active_preset_id
	_active_preset_id = ""
	var parsed: Array = _parse_silver_int_strict(_silver_edit.text if _silver_edit != null else "")
	var cur_s: String = str(int(parsed[1])) if bool(parsed[0]) else ""
	for pr_v in _presets:
		var pr: Dictionary = pr_v as Dictionary
		if String(pr.get("starting_silver", "")) == cur_s and String(pr.get("ship_type_id", "")) == _selected_ship_id:
			_active_preset_id = String(pr.get("id", ""))
			break
	if not force and _active_preset_id == prev_preset_id:
		return
	for pid_v in _preset_buttons:
		var pid: String = String(pid_v)
		var b: Button = _preset_buttons[pid_v] as Button
		if pid == _active_preset_id:
			_tb.style_primary_button(b, [8, 4], "regular")
		else:
			_tb.style_secondary_button(b, [8, 4], "regular")
		UIMotion.sync_button_state(b)


func _refresh_custom_box_visibility() -> void:
	if _rival_custom_box != null:
		_rival_custom_box.visible = _custom_dims_expanded
	if _btn_toggle_custom != null:
		_btn_toggle_custom.text = "收合三維微調" if _custom_dims_expanded else "展開三維微調"


func _refresh_selections() -> void:
	if _port_map_canvas != null:
		_port_map_canvas.set_selected_home_port(_selected_port_id)

	for rid_v in _region_buttons:
		var rid: String = String(rid_v)
		var rb: Button = _region_buttons[rid_v] as Button
		if rid == _active_region_filter:
			_tb.style_primary_button(rb, [6, 3], "compact")
		else:
			_tb.style_secondary_button(rb, [6, 3], "compact")
		UIMotion.sync_button_state(rb)

	for cid_v in _port_buttons:
		var cid: String = String(cid_v)
		var pd: Dictionary = _ports_by_id.get(cid, {}) as Dictionary
		var b: Button = _port_buttons[cid_v] as Button
		var in_filter: bool = (_active_region_filter == "all") or (String(pd.get("trade_circle_id", "")) == _active_region_filter)
		if cid == _selected_port_id:
			_tb.style_primary_button(b, [4, 2], "compact")
			b.modulate.a = 1.0
		else:
			_tb.style_secondary_button(b, [4, 2], "compact")
			b.modulate.a = 1.0 if in_filter else 0.45
		UIMotion.sync_button_state(b)

	for pid_v in _preset_buttons:
		var pid: String = String(pid_v)
		var pb: Button = _preset_buttons[pid_v] as Button
		if pid == _active_preset_id:
			_tb.style_primary_button(pb, [8, 4], "regular")
		else:
			_tb.style_secondary_button(pb, [8, 4], "regular")
		UIMotion.sync_button_state(pb)

	for st_v in _ship_buttons:
		var st_id: String = String(st_v)
		var sb: Button = _ship_buttons[st_v] as Button
		var card: PanelContainer = _ship_card_panels[st_v] as PanelContainer
		var picked: bool = (st_id == _selected_ship_id)
		var tint: Color = Color(1.0, 0.96, 0.88, 1.0) if picked else Color(1.0, 1.0, 1.0, 1.0)
		card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 7, tint))
		if picked:
			_tb.style_primary_button(sb, [6, 3], "compact")
			sb.text = "已選定"
		else:
			_tb.style_secondary_button(sb, [6, 3], "compact")
			var short_nm: String = String((_ships_by_id.get(st_id, {}) as Dictionary).get("name_zh", st_id)).split("（")[0]
			sb.text = "選用%s" % short_nm
		UIMotion.sync_button_state(sb)

	for rcv in _rival_count_buttons:
		var b_rc: Button = _rival_count_buttons[rcv] as Button
		if int(rcv) == _selected_rival_count:
			_tb.style_primary_button(b_rc, [6, 3], "compact")
		else:
			_tb.style_secondary_button(b_rc, [6, 3], "compact")
		UIMotion.sync_button_state(b_rc)

	for rdv in _rival_difficulty_buttons:
		var b_rd: Button = _rival_difficulty_buttons[rdv] as Button
		if String(rdv) == _selected_rival_difficulty:
			_tb.style_primary_button(b_rd, [6, 3], "compact")
		else:
			_tb.style_secondary_button(b_rd, [6, 3], "compact")
		UIMotion.sync_button_state(b_rd)

	for tfv in _rival_tf_buttons:
		var b_tf: Button = _rival_tf_buttons[tfv] as Button
		if String(tfv) == _selected_trade_fleet_profile:
			_tb.style_primary_button(b_tf, [4, 2], "compact")
		else:
			_tb.style_secondary_button(b_tf, [4, 2], "compact")
		UIMotion.sync_button_state(b_tf)

	for indv in _rival_ind_buttons:
		var b_ind: Button = _rival_ind_buttons[indv] as Button
		if String(indv) == _selected_industry_profile:
			_tb.style_primary_button(b_ind, [4, 2], "compact")
		else:
			_tb.style_secondary_button(b_ind, [4, 2], "compact")
		UIMotion.sync_button_state(b_ind)

	for polv in _rival_pol_buttons:
		var b_pol: Button = _rival_pol_buttons[polv] as Button
		if String(polv) == _selected_politics_profile:
			_tb.style_primary_button(b_pol, [4, 2], "compact")
		else:
			_tb.style_secondary_button(b_pol, [4, 2], "compact")
		UIMotion.sync_button_state(b_pol)

	if _rival_dim_summary_lbl != null:
		_rival_dim_summary_lbl.text = "%s・%s・%s" % [
			String(_tf_label_by_id.get(_selected_trade_fleet_profile, _selected_trade_fleet_profile)),
			String(_ind_label_by_id.get(_selected_industry_profile, _selected_industry_profile)),
			String(_pol_label_by_id.get(_selected_politics_profile, _selected_politics_profile)),
		]
	_refresh_custom_box_visibility()
	_refresh_port_preview()
	_refresh_shallow_warning()
	_refresh_summary_bar()


func _format_effective_home_tax_pct(base_tax_txt: String) -> String:
	var clean: String = base_tax_txt.replace("%", "").strip_edges()
	var base_bf: Array = BigFrac.from_variant(clean)
	if base_bf.is_empty():
		return "1.6%"
	var eff_bf: Array = BigFrac.mul(base_bf, BigFrac.div(BigFrac.from_int(4), BigFrac.from_int(5)))
	var out: String = GameSession.Accounting.PureFormat.format_big_frac_decimal(eff_bf, 2)
	if out.contains("."):
		while out.ends_with("0"):
			out = out.left(out.length() - 1)
		if out.ends_with("."):
			out = out.left(out.length() - 1)
	return "%s%%" % out


func _ensure_spec_slot_pool(need_count: int) -> void:
	while _spec_slot_pool.size() < need_count:
		var slot := PanelContainer.new()
		slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 4))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 4)
		slot.add_child(hb)
		var gtex := TextureRect.new()
		gtex.name = "SpecIcon"
		gtex.custom_minimum_size = Vector2(SPEC_ICON_SIZE, SPEC_ICON_SIZE)
		gtex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		gtex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		gtex.mouse_filter = Control.MOUSE_FILTER_IGNORE
		gtex.add_to_group("ui_decorative")
		hb.add_child(gtex)
		var glbl := Label.new()
		glbl.name = "SpecName"
		glbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		glbl.add_theme_font_size_override("font_size", 12)
		glbl.add_theme_color_override("font_color", INK_DARK)
		hb.add_child(glbl)
		_port_specs_flow.add_child(slot)
		_spec_slot_pool.append({"panel": slot, "icon": gtex, "label": glbl})


func _refresh_port_preview() -> void:
	var pd: Dictionary = _ports_by_id.get(_selected_port_id, {}) as Dictionary
	if pd.is_empty():
		return
	var tier: int = int(pd.get("initial_tier", 1))
	_port_preview_icon.texture = _assets.get_port_texture(tier)
	var local_polity: String = String(pd.get("local_polity_label", pd.get("gov_name_zh", "")))
	_port_preview_title.text = String(pd["name_zh"])
	if _port_circle_crest != null:
		var cid_crest: String = String(pd.get("trade_circle_id", ""))
		var crest_key: String = String(CIRCLE_CREST_KEYS.get(cid_crest, ""))
		if not crest_key.is_empty():
			_port_circle_crest.texture = _assets.get_texture(crest_key)
			_port_circle_crest.visible = true
		else:
			_port_circle_crest.texture = null
			_port_circle_crest.visible = false
	if _port_circle_lbl != null:
		_port_circle_lbl.text = String(pd.get("trade_circle_name_zh", ""))
	_port_preview_metrics.text = "%s 人" % GameSession._insert_commas(str(int(pd["initial_population"])))
	if _port_preview_sub != null:
		_port_preview_sub.text = local_polity
	if _port_depth_lbl != null:
		_port_depth_lbl.text = String(pd["harbor_depth_zh"])
	if _port_tax_lbl != null:
		var raw_tax_txt: String = String(pd["trade_tax_pct_text"])
		var eff_tax_txt: String = _format_effective_home_tax_pct(raw_tax_txt)
		_port_tax_lbl.text = raw_tax_txt
		var home_tax_tip: String = "基礎港稅 %s，開局母港預設享一階商引八折，首日實質港稅為 %s" % [raw_tax_txt, eff_tax_txt]
		_port_tax_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		_port_tax_lbl.tooltip_text = home_tax_tip
		if _port_tax_lbl.get_parent() != null and _port_tax_lbl.get_parent().get_parent() is Control:
			(_port_tax_lbl.get_parent().get_parent() as Control).tooltip_text = home_tax_tip
		if _port_tax_note_lbl != null:
			_port_tax_note_lbl.text = "商引稅惠：開局基礎港稅 %s，母港預設享一階商引八折，首日實質交易港稅 %s" % [raw_tax_txt, eff_tax_txt]

	var specs: Array = pd.get("specialty_goods", []) as Array
	if specs.is_empty():
		_ensure_spec_slot_pool(1)
		var d0: Dictionary = _spec_slot_pool[0] as Dictionary
		(d0["panel"] as PanelContainer).visible = true
		(d0["panel"] as PanelContainer).tooltip_text = "本港暫無特定特產"
		(d0["icon"] as TextureRect).visible = false
		(d0["label"] as Label).text = "無特定特產"
		for i in range(1, _spec_slot_pool.size()):
			((_spec_slot_pool[i] as Dictionary)["panel"] as PanelContainer).visible = false
	else:
		_ensure_spec_slot_pool(specs.size())
		for i in range(_spec_slot_pool.size()):
			var entry: Dictionary = _spec_slot_pool[i] as Dictionary
			var slot: PanelContainer = entry["panel"] as PanelContainer
			if i < specs.size():
				var sg: Dictionary = specs[i] as Dictionary
				var sp_name: String = String(sg["name_zh"])
				slot.visible = true
				slot.tooltip_text = "本港特產：%s" % sp_name
				var gtex: TextureRect = entry["icon"] as TextureRect
				gtex.visible = true
				gtex.texture = _assets.get_good_texture(String(sg["good_id"]))
				(entry["label"] as Label).text = sp_name
			else:
				slot.visible = false


func _refresh_shallow_warning() -> void:
	var pd: Dictionary = _ports_by_id.get(_selected_port_id, {}) as Dictionary
	var sd: Dictionary = _ships_by_id.get(_selected_ship_id, {}) as Dictionary
	var show_warn: bool = String(sd.get("draft_class", "")) == "deep" and String(pd.get("harbor_depth", "")) == "shallow"
	_shallow_warning_active = show_warn
	if _shallow_warning_panel != null:
		_shallow_warning_panel.visible = true
		_shallow_warning_panel.modulate.a = 1.0 if show_warn else 0.0
	if _tab2_warning_panel != null:
		_tab2_warning_panel.visible = true
		_tab2_warning_panel.modulate.a = 1.0 if show_warn else 0.0
	if show_warn:
		var ship_short: String = String(sd.get("name_zh", _selected_ship_id)).split("（")[0]
		var full_txt: String = "注意：%s屬深吃水大船，進出淺水母港每次須額外停泊 %d 小時並繳納淺港駁船費（每艙格 %s 兩）" % [
			ship_short,
			_lighterage_extra_ticks,
			_lighterage_fee_text,
		]
		if _shallow_warning_lbl != null:
			_shallow_warning_lbl.text = full_txt
		if _tab2_warning_lbl != null:
			_tab2_warning_lbl.text = "駁船提醒：%s進淺水港須多停 %d 小時，另繳每艙格 %s 兩" % [
				ship_short,
				_lighterage_extra_ticks,
				_lighterage_fee_text,
			]
			_tab2_warning_lbl.tooltip_text = full_txt
	else:
		if _shallow_warning_lbl != null:
			_shallow_warning_lbl.text = ""
		if _tab2_warning_lbl != null:
			_tab2_warning_lbl.text = ""
			_tab2_warning_lbl.tooltip_text = ""


func _refresh_summary_bar() -> void:
	if _summary_lbl == null:
		return
	var pd: Dictionary = _ports_by_id.get(_selected_port_id, {}) as Dictionary
	var sd: Dictionary = _ships_by_id.get(_selected_ship_id, {}) as Dictionary
	var port_nm: String = String(pd.get("name_zh", _selected_port_id))
	var depth_short: String = "深水" if String(pd.get("harbor_depth", "deep")) == "deep" else "淺水"
	var firm_nm: String = _firm_edit.text.strip_edges() if _firm_edit != null else ""
	if firm_nm.is_empty():
		firm_nm = "未填寫"
	var s_res: Array = _parse_silver_int_strict(_silver_edit.text if _silver_edit != null else "")
	var silver_disp: String = _format_silver_2dp_int(int(s_res[1])) if bool(s_res[0]) else (_silver_edit.text.strip_edges() if _silver_edit != null else "0.00")
	var ship_nm: String = String(sd.get("name_zh", _selected_ship_id)).split("（")[0]
	var rc_lbl: String = String(RIVAL_COUNT_LABELS.get(_selected_rival_count, "%d家" % _selected_rival_count))
	var diff_lbl: String = String(_diff_label_by_id.get(_selected_rival_difficulty, _selected_rival_difficulty))
	var line: String = "母港：%s（%s）　商號：%s　本銀：%s 兩　旗艦：%s　同行：%s（%s）" % [
		port_nm,
		depth_short,
		firm_nm,
		silver_disp,
		ship_nm,
		rc_lbl,
		diff_lbl,
	]
	_summary_lbl.text = line
	_summary_lbl.tooltip_text = line


func _set_error(msg: String) -> void:
	if _error_lbl != null:
		_error_lbl.text = msg
		_error_lbl.visible = true


func _clear_error() -> void:
	_set_error("")


func get_ship_buttons() -> Dictionary:
	return _ship_buttons


func get_port_buttons() -> Dictionary:
	return _port_buttons


func get_port_map_canvas() -> Control:
	return _port_map_canvas


func is_shallow_warning_visible() -> bool:
	return _shallow_warning_active


func shallow_warning_text() -> String:
	return _shallow_warning_lbl.text if _shallow_warning_lbl != null else ""


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_rival_count_buttons() -> Dictionary:
	return _rival_count_buttons


func get_rival_preset_buttons() -> Dictionary:
	return _rival_preset_buttons


func get_rival_aggression_buttons() -> Dictionary:
	return _rival_agg_buttons


func get_rival_difficulty_buttons() -> Dictionary:
	return _rival_difficulty_buttons


func get_rival_trade_fleet_buttons() -> Dictionary:
	return _rival_tf_buttons


func get_rival_industry_buttons() -> Dictionary:
	return _rival_ind_buttons


func get_rival_politics_buttons() -> Dictionary:
	return _rival_pol_buttons


func get_summary_text() -> String:
	return _summary_lbl.text if _summary_lbl != null else ""


func get_mirror_note_text() -> String:
	return _mirror_note_lbl.text if _mirror_note_lbl != null else ""


func get_current_config() -> Dictionary:
	var s_res: Array = _parse_silver_int_strict(_silver_edit.text if _silver_edit != null else "")
	var seed_res: Array = _parse_int_strict(_seed_edit.text if _seed_edit != null else "")
	var firm: String = _firm_edit.text.strip_edges() if _firm_edit != null else ""
	return {
		"firm_name": firm,
		"home_port_id": _selected_port_id,
		"ship_type_id": _selected_ship_id,
		"starting_cash": str(int(s_res[1])) if bool(s_res[0]) else (_silver_edit.text.strip_edges() if _silver_edit != null else ""),
		"seed": int(seed_res[1]) if bool(seed_res[0]) else -1,
		"mirror_player_start": _mirror_player_start,
		"rival_count": _selected_rival_count,
		"rival_starting_preset_id": _selected_rival_preset_id,
		"rival_aggression": _selected_rival_aggression,
		"rival_difficulty_preset": _selected_rival_difficulty,
		"rival_trade_fleet_profile": _selected_trade_fleet_profile,
		"rival_industry_profile": _selected_industry_profile,
		"rival_politics_profile": _selected_politics_profile,
	}


func _on_setup_line_edit_focus_exited() -> void:
	# 僅軟更新底部摘要文字（固定高度與省略號），絕不更動按鈕位置、尺寸或觸發焦點外重排
	_refresh_summary_bar()


func _release_setup_line_edit_focus() -> void:
	for le in [_firm_edit, _silver_edit, _seed_edit]:
		if le != null and is_instance_valid(le) and le.has_focus():
			le.release_focus()


func _on_launch_btn_down() -> void:
	if _btn_launch == null or _btn_launch.disabled:
		return
	_launch_click_armed = true
	_launch_click_dispatched = false
	_launch_click_cancelled = false


func _on_launch_btn_gui_input(event: InputEvent) -> void:
	if _btn_launch == null or _btn_launch.disabled:
		return
	if not (event is InputEventMouseButton):
		return
	var mb: InputEventMouseButton = event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_LEFT:
		return
	if mb.pressed:
		_launch_click_armed = true
		_launch_click_dispatched = false
		_launch_click_cancelled = false
		return
	if not _launch_click_armed:
		return
	_launch_click_armed = false
	var hit_rect: Rect2 = Rect2(Vector2.ZERO, _btn_launch.size).grow(2.0)
	if hit_rect.has_point(mb.position) and not _launch_click_dispatched:
		_launch_click_dispatched = true
		_launch_click_cancelled = false
		_release_setup_line_edit_focus()
		submit_launch()
	elif not hit_rect.has_point(mb.position):
		_launch_click_cancelled = true


func _on_launch_btn_pressed() -> void:
	if _launch_click_cancelled:
		_launch_click_cancelled = false
		_launch_click_dispatched = false
		return
	if _launch_click_dispatched:
		_launch_click_dispatched = false
		return
	_launch_click_armed = false
	_release_setup_line_edit_focus()
	submit_launch()


func _reset_launch_guard_if_still_visible() -> void:
	if visible:
		_launching = false
		if _btn_launch != null:
			_btn_launch.text = "揚帆啟程"
			_btn_launch.disabled = false


func submit_launch() -> Dictionary:
	if _launching:
		return {"ok": false, "error": "正在啟程中。", "ignored": true}
	_clear_error()
	var firm: String = _firm_edit.text.strip_edges() if _firm_edit != null else ""
	if firm.is_empty():
		select_tab(TAB_FIRM)
		_set_error("商號名諱不可空白，請輸入貴號名稱。")
		return {"ok": false, "error": _error_lbl.text}

	var s_res: Array = _parse_silver_int_strict(_silver_edit.text if _silver_edit != null else "")
	if not bool(s_res[0]):
		select_tab(TAB_FIRM)
		_set_error("起始庫銀須為有效正整數（可含兩位小數 .00）。")
		return {"ok": false, "error": _error_lbl.text}
	var silver_i: int = int(s_res[1])
	var min_s: int = int(String(_defaults.get("starting_silver_min", "10000")))
	var max_s: int = int(String(_defaults.get("starting_silver_max", "200000")))
	if silver_i < min_s or silver_i > max_s:
		select_tab(TAB_FIRM)
		_set_error("起始庫銀須介於 %s 與 %s 兩之間。" % [
			_format_silver_2dp_int(min_s),
			_format_silver_2dp_int(max_s),
		])
		return {"ok": false, "error": _error_lbl.text}

	var seed_res: Array = _parse_int_strict(_seed_edit.text if _seed_edit != null else "")
	if not bool(seed_res[0]):
		select_tab(TAB_FIRM)
		_set_error("天下世局種子須為有效整數。")
		return {"ok": false, "error": _error_lbl.text}
	var seed_i: int = int(seed_res[1])
	var min_seed: int = int(_defaults.get("seed_min", 1))
	var max_seed: int = int(_defaults.get("seed_max", 2147483647))
	if seed_i < min_seed or seed_i > max_seed:
		select_tab(TAB_FIRM)
		_set_error("世局種子須介於 %d 與 %d 之間。" % [min_seed, max_seed])
		return {"ok": false, "error": _error_lbl.text}

	var npc_seed_val: int = _npc_name_seed_override if _npc_name_seed_override > 0 else _rng.randi_range(min_seed, max_seed)
	var overrides: Dictionary = {
		"firm_name": firm,
		"home_port_id": _selected_port_id,
		"ship_type_id": _selected_ship_id,
		"starting_cash": str(silver_i),
		"enforce_setup_bounds": true,
		"npc_name_seed": npc_seed_val,
		"mirror_player_start": _mirror_player_start,
		"rival_count": _selected_rival_count,
		"rival_starting_preset_id": _selected_rival_preset_id,
		"rival_aggression": _selected_rival_aggression,
		"rival_difficulty_preset": _selected_rival_difficulty,
		"rival_trade_fleet_profile": _selected_trade_fleet_profile,
		"rival_industry_profile": _selected_industry_profile,
		"rival_politics_profile": _selected_politics_profile,
	}
	_launching = true
	if _btn_launch != null:
		_btn_launch.text = "載入海圖中…"
		_btn_launch.disabled = true
	if _error_lbl != null:
		_error_lbl.text = "載入海圖中…"
		_error_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_ink", Color("#6E5229")))
		_error_lbl.visible = true
	launch_requested.emit(seed_i, overrides)
	call_deferred("_reset_launch_guard_if_still_visible")
	return {"ok": true, "seed": seed_i, "overrides": overrides}
