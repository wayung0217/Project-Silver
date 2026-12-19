extends PanelContainer
## G8B 右側常駐船隊立櫃專欄（x=1560, y=64, w=360，採 UI_Panel_Sidebar_Fleet 窄邊竹紙立櫃框）：
## 1. 2A 自適應收束高度＋上限細捲軸（少船/空態收束高度還原海圖，多船/詳細態封頂並啟用 8px 烏木青銅捲軸）；
## 2. 全面換裝 UIPlaqueHeader / UITabBar(subordinate) / UIInkDivider / UIBeadGauge / UISealBadge 與 UIMotion；
## 3. 徹底去除 StyleBoxFlat、單字紅印、國字編號與 >3 行純文字 KV 表單；
## 4. 嚴格保留 M7-3 跨 Tick 控制項原地池化更新（get_instance_id() 零變動）與既有 get_controls() 鍵名。

signal selected_fleet_changed(fleet_id: String)
signal open_modal_requested(modal_id: String)
signal open_shipyard_requested(port_id: String, fleet_id: String)
signal good_focused(good_id: String)
signal world_state_mutated(status_msg: String)

const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const TAB_LIST: int = 0
const TAB_STATUS: int = 1

const FILTER_ALL: String = "all"
const FILTER_SAILING: String = "sailing"
const FILTER_DOCKED: String = "docked"

const MGMT_INFO: int = 0
const MGMT_SHIPS: int = 1

const FIN_TOTAL: int = 0
const FIN_AUTO: int = 1

const SIDEBAR_FRAME_KEY: String = "UI_Panel_Sidebar_Fleet"
const TAB_ACTIVE_KEY: String = "UI_Tab_Active_Bronze"
const TAB_INACTIVE_KEY: String = "UI_Tab_Inactive_WoodWell"
const SIDEBAR_PAD_H: int = 34
const SIDEBAR_PAD_V: int = 34
const BOTTOM_SAFE_MARGIN_PX: float = 16.0
const MIN_SIDEBAR_HEIGHT_PX: float = 330.0
const LIST_CHROME_HEIGHT_PX: float = 230.0
const LIST_EMPTY_BODY_HEIGHT_PX: float = 100.0
const LIST_CARD_EST_HEIGHT_PX: float = 138.0
const LIST_CARD_SEP_PX: float = 8.0
const STATUS_EST_HEIGHT_PX: float = 980.0
const SHIP_ICON_SIZE: int = 26
const GOOD_ICON_SIZE: int = 20
const BEAD_PX: int = 18
const BEAD_COUNT: int = 5
const MONEY_DECIMALS: int = 2

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _active_tab: int = TAB_LIST
var _list_filter: String = FILTER_ALL
var _selected_fleet_id: String = ""
var _selected_fleet_port_id: String = ""
var _mgmt_subtab: int = MGMT_INFO
var _fin_subtab: int = FIN_TOTAL
var _last_repair_spec: Dictionary = {}
var _last_filter_styled: String = ""
var _last_mgmt_tab_styled: int = -1
var _last_fin_tab_styled: int = -1
var _last_card_count: int = 0

var _main_tabs: UITabBar = null
var _btn_tab_list: Button = null
var _btn_tab_status: Button = null

var _page_list: VBoxContainer = null
var _btn_filter_all: Button = null
var _btn_filter_sailing: Button = null
var _btn_filter_docked: Button = null
var _list_scroll: ScrollContainer = null
var _list_cards_box: VBoxContainer = null
var _list_card_keys: Array = []
var _list_card_caches: Dictionary = {}

var _page_status: VBoxContainer = null
var _status_plaque: UIPlaqueHeader = null
var _status_scroll: ScrollContainer = null
var _btn_back_to_list: Button = null

var _btn_mgmt_info: Button = null
var _btn_mgmt_ships: Button = null
var _mgmt_info_box: VBoxContainer = null
var _mgmt_info_built: bool = false
var _mgmt_hull_gauge: UIBeadGauge = null
var _mgmt_cargo_gauge: UIBeadGauge = null
var _mgmt_kv_vals: Dictionary = {}
var _last_repair_style_sig: String = ""
var _mgmt_ships_box: VBoxContainer = null
var _mgmt_ship_keys: Array = []
var _mgmt_ship_caches: Dictionary = {}
var _btn_repair_inline: Button = null
var _btn_open_shipyard: Button = null

var _auto_route_lbl: Label = null
var _auto_chain_lbl: Label = null
var _auto_days_lbl: Label = null
var _btn_config_autoroute: Button = null
var _btn_toggle_autoroute: Button = null

var _cargo_summary_lbl: Label = null
var _cargo_gauge: UIBeadGauge = null
var _cargo_rows_box: VBoxContainer = null
var _cargo_keys: Array = []
var _cargo_caches: Dictionary = {}

var _btn_fin_total: Button = null
var _btn_fin_auto: Button = null
var _fin_rows_box: GridContainer = null
var _fin_kv_vals: Dictionary = {}
var _fin_auto_box: VBoxContainer = null
var _fin_auto_cache: Dictionary = {}

var _card_sb_normal: StyleBoxTexture = null
var _card_sb_selected: StyleBoxTexture = null
var _subtab_act_sb: StyleBoxTexture = null
var _subtab_act_hov: StyleBoxTexture = null
var _subtab_inact_sb: StyleBoxTexture = null
var _subtab_inact_hov: StyleBoxTexture = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_init_shared_styles()
	_build_ui()
	_ensure_valid_selected_fleet()
	refresh()
	if is_inside_tree() and get_viewport() != null:
		if not get_viewport().size_changed.is_connected(_update_adaptive_height):
			get_viewport().size_changed.connect(_update_adaptive_height)


func _init_shared_styles() -> void:
	_card_sb_normal = StyleBoxTexture.new()
	_card_sb_normal.texture = _assets.get_recessed_parchment_slot_texture()
	_card_sb_normal.texture_margin_left = 8.0
	_card_sb_normal.texture_margin_top = 8.0
	_card_sb_normal.texture_margin_right = 8.0
	_card_sb_normal.texture_margin_bottom = 8.0
	_card_sb_normal.content_margin_left = 10.0
	_card_sb_normal.content_margin_top = 8.0
	_card_sb_normal.content_margin_right = 10.0
	_card_sb_normal.content_margin_bottom = 8.0

	_card_sb_selected = _card_sb_normal.duplicate() as StyleBoxTexture
	_card_sb_selected.modulate_color = Color(1.03, 0.99, 0.90, 1.0)

	_subtab_act_sb = _assets.build_configured_stylebox(TAB_ACTIVE_KEY, [6, 6, 4, 4], Color(0.92, 0.90, 0.86, 1.0))
	_subtab_act_hov = _assets.build_configured_stylebox(TAB_ACTIVE_KEY, [6, 6, 4, 4], Color(1.0, 0.98, 0.94, 1.0))
	_subtab_inact_sb = _assets.build_configured_stylebox(TAB_INACTIVE_KEY, [6, 6, 4, 4], Color(1.0, 1.0, 1.0, 1.0))
	_subtab_inact_hov = _assets.build_configured_stylebox(TAB_INACTIVE_KEY, [6, 6, 4, 4], Color(1.12, 1.10, 1.05, 1.0))


func _build_ui() -> void:
	var sidebar_w: float = float(_assets.fleet_sidebar_width())
	var top_y: float = float(_assets.hud_topbar_height())
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 0.0
	offset_left = -sidebar_w
	offset_right = 0.0
	offset_top = top_y
	offset_bottom = top_y + MIN_SIDEBAR_HEIGHT_PX
	custom_minimum_size = Vector2(sidebar_w, MIN_SIDEBAR_HEIGHT_PX)
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox(SIDEBAR_FRAME_KEY, [SIDEBAR_PAD_H, SIDEBAR_PAD_H, SIDEBAR_PAD_V, SIDEBAR_PAD_V])
	)

	var root_vb := VBoxContainer.new()
	root_vb.name = "SidebarRootVBox"
	root_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_theme_constant_override("separation", 8)
	add_child(root_vb)

	# 頂部緊湊烏木牌匾（退居次焦點）
	var top_plaque := UIPlaqueHeader.new()
	top_plaque.name = "SidebarTopPlaque"
	top_plaque.setup(_assets, _tb, "船隊總覽", "大明海貿艦隊", false, true)
	root_vb.add_child(top_plaque)

	# 主分頁列（UITabBar subordinate 次焦點青銅牌／胡桃木槽）
	_main_tabs = UITabBar.new()
	_main_tabs.name = "SidebarMainTabs"
	_main_tabs.setup(
		_assets,
		_tb,
		[
			{"id": "list", "label": "列表 (0)"},
			{"id": "status", "label": "狀態"},
		],
		_active_tab,
		true
	)
	_main_tabs.tab_changed.connect(_on_main_tab_changed)
	root_vb.add_child(_main_tabs)
	_btn_tab_list = _main_tabs.get_tab_button(0)
	_btn_tab_list.name = "BtnTabFleetList"
	_btn_tab_status = _main_tabs.get_tab_button(1)
	_btn_tab_status.name = "BtnTabFleetStatus"

	var sep := UIInkDivider.new()
	sep.setup(_assets, 8, 2)
	root_vb.add_child(sep)

	var body_stack := VBoxContainer.new()
	body_stack.name = "SidebarBodyStack"
	body_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_stack.add_theme_constant_override("separation", 0)
	root_vb.add_child(body_stack)

	_build_list_page(body_stack)
	_build_status_page(body_stack)


func _on_main_tab_changed(idx: int, _tid: String) -> void:
	set_active_tab(idx)


func _style_subtab_button(btn: Button, active: bool) -> void:
	var act_fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB"))
	var inact_fg: Color = _assets.color_of("wood_well_text", Color("#EDE4D3"))
	btn.add_theme_stylebox_override("normal", _subtab_act_sb if active else _subtab_inact_sb)
	btn.add_theme_stylebox_override("hover", _subtab_act_hov if active else _subtab_inact_hov)
	btn.add_theme_stylebox_override("pressed", _subtab_act_sb)
	btn.add_theme_font_override("font", _tb.bold_font() if active else _tb.body_font())
	btn.add_theme_font_size_override("font_size", 14)
	btn.add_theme_constant_override("outline_size", 0)
	btn.add_theme_color_override("font_color", act_fg if active else inact_fg)
	btn.add_theme_color_override("font_hover_color", act_fg if active else inact_fg)
	btn.add_theme_color_override("font_pressed_color", act_fg)
	UIMotion.sync_button_state(btn)


func _make_subtab_button(node_name: String, label_txt: String, on_press: Callable) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = label_txt
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.custom_minimum_size = Vector2(0.0, 32.0)
	btn.clip_text = true
	btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn.focus_mode = Control.FOCUS_NONE
	UIMotion.attach_button_feedback(btn)
	btn.pressed.connect(on_press)
	_style_subtab_button(btn, false)
	return btn


func _build_list_page(parent: Control) -> void:
	_page_list = VBoxContainer.new()
	_page_list.name = "PageFleetList"
	_page_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_page_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_list.add_theme_constant_override("separation", 8)
	parent.add_child(_page_list)

	var filter_hb := HBoxContainer.new()
	filter_hb.name = "ListFilterBar"
	filter_hb.add_theme_constant_override("separation", 6)
	_page_list.add_child(filter_hb)

	_btn_filter_all = _make_subtab_button("BtnFilterAll", "全部 (0)", func() -> void: set_list_filter(FILTER_ALL))
	_btn_filter_sailing = _make_subtab_button("BtnFilterSailing", "在航", func() -> void: set_list_filter(FILTER_SAILING))
	_btn_filter_docked = _make_subtab_button("BtnFilterDocked", "停泊", func() -> void: set_list_filter(FILTER_DOCKED))
	filter_hb.add_child(_btn_filter_all)
	filter_hb.add_child(_btn_filter_sailing)
	filter_hb.add_child(_btn_filter_docked)

	_list_scroll = ScrollContainer.new()
	_list_scroll.name = "FleetListScroll"
	_list_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_list.add_child(_list_scroll)

	_list_cards_box = VBoxContainer.new()
	_list_cards_box.name = "FleetCardsVBox"
	_list_cards_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_cards_box.add_theme_constant_override("separation", int(LIST_CARD_SEP_PX))
	_list_scroll.add_child(_list_cards_box)


func _build_status_page(parent: Control) -> void:
	_page_status = VBoxContainer.new()
	_page_status.name = "PageFleetStatus"
	_page_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_page_status.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_status.add_theme_constant_override("separation", 8)
	_page_status.visible = false
	parent.add_child(_page_status)

	# 船隊名牌木匾（內置返回列表按鈕）
	_status_plaque = UIPlaqueHeader.new()
	_status_plaque.name = "StatusFleetPlaque"
	_status_plaque.setup(_assets, _tb, "第一船隊", "停泊 · 香港", false, true)
	_page_status.add_child(_status_plaque)

	var hrow: HBoxContainer = _status_plaque.get_header_row()
	if hrow != null:
		_btn_back_to_list = Button.new()
		_btn_back_to_list.name = "BtnBackToList"
		_btn_back_to_list.text = "返回"
		_btn_back_to_list.tooltip_text = "返回船隊列表"
		_btn_back_to_list.custom_minimum_size = Vector2(56.0, 28.0)
		_btn_back_to_list.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_btn_back_to_list.focus_mode = Control.FOCUS_NONE
		_btn_back_to_list.add_theme_font_size_override("font_size", 14)
		_tb.style_compact_secondary_button(_btn_back_to_list, [6, 2])
		UIMotion.attach_button_feedback(_btn_back_to_list)
		_btn_back_to_list.pressed.connect(func() -> void: set_active_tab(TAB_LIST))
		hrow.add_child(_btn_back_to_list)

	_status_scroll = ScrollContainer.new()
	_status_scroll.name = "StatusSessionsScroll"
	_status_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_status_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_status.add_child(_status_scroll)

	var sessions_vb := VBoxContainer.new()
	sessions_vb.name = "SessionsVBox"
	sessions_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sessions_vb.add_theme_constant_override("separation", 10)
	_status_scroll.add_child(sessions_vb)

	_build_session_1_mgmt(sessions_vb)
	_build_session_2_auto(sessions_vb)
	_build_session_3_cargo(sessions_vb)
	_build_session_4_finance(sessions_vb)


func _make_session_box(parent: Node, title_txt: String, accent_key: String, trailing_ctrl: Control = null) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 6)
	parent.add_child(vb)

	var div := UIInkDivider.new()
	div.setup(_assets, 8, 2)
	vb.add_child(div)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	vb.add_child(hdr)

	var title_lbl := Label.new()
	title_lbl.text = title_txt
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.add_theme_font_override("font", _tb.bold_font())
	title_lbl.add_theme_font_size_override("font_size", 14)
	title_lbl.add_theme_color_override("font_color", _assets.color_of(accent_key))
	hdr.add_child(title_lbl)

	if trailing_ctrl != null:
		hdr.add_child(trailing_ctrl)
	return vb


func _build_session_1_mgmt(parent: Node) -> void:
	_btn_open_shipyard = Button.new()
	_btn_open_shipyard.name = "BtnSidebarShipyard"
	_btn_open_shipyard.text = "造船塢"
	_btn_open_shipyard.custom_minimum_size = Vector2(68.0, 28.0)
	_btn_open_shipyard.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_open_shipyard.focus_mode = Control.FOCUS_NONE
	_btn_open_shipyard.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_btn_open_shipyard, [8, 2])
	UIMotion.attach_button_feedback(_btn_open_shipyard)
	_btn_open_shipyard.pressed.connect(_on_open_shipyard_pressed)
	_btn_open_shipyard.visible = false

	var vb: VBoxContainer = _make_session_box(parent, "船隊編制", "vermilion_red", _btn_open_shipyard)

	var sub_bar := HBoxContainer.new()
	sub_bar.add_theme_constant_override("separation", 6)
	vb.add_child(sub_bar)

	_btn_mgmt_info = _make_subtab_button("BtnMgmtInfo", "概況", func() -> void: set_mgmt_subtab(MGMT_INFO))
	_btn_mgmt_ships = _make_subtab_button("BtnMgmtShips", "艦船 (0)", func() -> void: set_mgmt_subtab(MGMT_SHIPS))
	sub_bar.add_child(_btn_mgmt_info)
	sub_bar.add_child(_btn_mgmt_ships)

	_mgmt_info_box = VBoxContainer.new()
	_mgmt_info_box.name = "MgmtInfoBox"
	_mgmt_info_box.add_theme_constant_override("separation", 6)
	vb.add_child(_mgmt_info_box)

	_mgmt_ships_box = VBoxContainer.new()
	_mgmt_ships_box.name = "MgmtShipsBox"
	_mgmt_ships_box.add_theme_constant_override("separation", 6)
	_mgmt_ships_box.visible = false
	vb.add_child(_mgmt_ships_box)


func _build_session_2_auto(parent: Node) -> void:
	_btn_config_autoroute = Button.new()
	_btn_config_autoroute.name = "BtnConfigAutoRoute"
	_btn_config_autoroute.text = "航線設定"
	_btn_config_autoroute.custom_minimum_size = Vector2(78.0, 28.0)
	_btn_config_autoroute.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_config_autoroute.focus_mode = Control.FOCUS_NONE
	_btn_config_autoroute.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_config_autoroute, [8, 2])
	UIMotion.attach_button_feedback(_btn_config_autoroute)
	_btn_config_autoroute.pressed.connect(func() -> void: open_modal_requested.emit("dispatch_autoroute"))

	var vb: VBoxContainer = _make_session_box(parent, "自動貿易", "bronze_dark", _btn_config_autoroute)

	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _card_sb_normal)
	vb.add_child(card)

	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 4)
	card.add_child(cvb)

	_auto_route_lbl = Label.new()
	_auto_route_lbl.text = "尚未設定自動貿易路線"
	_auto_route_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auto_route_lbl.add_theme_font_size_override("font_size", 13)
	_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	cvb.add_child(_auto_route_lbl)

	_auto_chain_lbl = Label.new()
	_auto_chain_lbl.text = ""
	_auto_chain_lbl.visible = false
	_auto_chain_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auto_chain_lbl.add_theme_font_size_override("font_size", 12)
	_auto_chain_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	cvb.add_child(_auto_chain_lbl)

	var auto_bot_row := HBoxContainer.new()
	auto_bot_row.add_theme_constant_override("separation", 6)
	cvb.add_child(auto_bot_row)

	_auto_days_lbl = Label.new()
	_auto_days_lbl.text = "運行天數：0 天"
	_auto_days_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_auto_days_lbl.add_theme_font_size_override("font_size", 13)
	_auto_days_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_auto_days_lbl)
	auto_bot_row.add_child(_auto_days_lbl)

	_btn_toggle_autoroute = Button.new()
	_btn_toggle_autoroute.name = "BtnToggleAutoRouteInline"
	_btn_toggle_autoroute.text = "啟用"
	_btn_toggle_autoroute.visible = false
	_btn_toggle_autoroute.custom_minimum_size = Vector2(64.0, 28.0)
	_btn_toggle_autoroute.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_toggle_autoroute.focus_mode = Control.FOCUS_NONE
	_btn_toggle_autoroute.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_toggle_autoroute, [8, 2])
	UIMotion.attach_button_feedback(_btn_toggle_autoroute)
	_btn_toggle_autoroute.pressed.connect(_on_toggle_autoroute_pressed)
	auto_bot_row.add_child(_btn_toggle_autoroute)


func _build_session_3_cargo(parent: Node) -> void:
	var vb: VBoxContainer = _make_session_box(parent, "船艙現貨", "bronze_dark")

	var sum_card := PanelContainer.new()
	sum_card.add_theme_stylebox_override("panel", _card_sb_normal)
	vb.add_child(sum_card)

	var sc_vb := VBoxContainer.new()
	sc_vb.add_theme_constant_override("separation", 4)
	sum_card.add_child(sc_vb)

	_cargo_summary_lbl = Label.new()
	_cargo_summary_lbl.text = "0.0 / 300 格 (0%)"
	_cargo_summary_lbl.add_theme_font_size_override("font_size", 14)
	_cargo_summary_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_cargo_summary_lbl)
	sc_vb.add_child(_cargo_summary_lbl)

	_cargo_gauge = UIBeadGauge.new()
	_cargo_gauge.setup(_assets, _tb, 0, BEAD_COUNT, BEAD_PX, "0%")
	sc_vb.add_child(_cargo_gauge)

	_cargo_rows_box = VBoxContainer.new()
	_cargo_rows_box.name = "CargoRowsVBox"
	_cargo_rows_box.add_theme_constant_override("separation", 4)
	vb.add_child(_cargo_rows_box)


func _build_session_4_finance(parent: Node) -> void:
	var vb: VBoxContainer = _make_session_box(parent, "船隊損益", "vermilion_red")

	var sub_bar := HBoxContainer.new()
	sub_bar.add_theme_constant_override("separation", 6)
	vb.add_child(sub_bar)

	_btn_fin_total = _make_subtab_button("BtnFinTotal", "總財務", func() -> void: set_finance_subtab(FIN_TOTAL))
	_btn_fin_auto = _make_subtab_button("BtnFinAuto", "自動貿易", func() -> void: set_finance_subtab(FIN_AUTO))
	sub_bar.add_child(_btn_fin_total)
	sub_bar.add_child(_btn_fin_auto)

	_fin_rows_box = GridContainer.new()
	_fin_rows_box.name = "FinanceTotalBox"
	_fin_rows_box.columns = 2
	_fin_rows_box.add_theme_constant_override("h_separation", 6)
	_fin_rows_box.add_theme_constant_override("v_separation", 6)
	vb.add_child(_fin_rows_box)

	_fin_auto_box = VBoxContainer.new()
	_fin_auto_box.name = "FinanceAutoBox"
	_fin_auto_box.add_theme_constant_override("separation", 6)
	_fin_auto_box.visible = false
	vb.add_child(_fin_auto_box)


func _clear_children(container: Node) -> void:
	if container == null:
		return
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func _ensure_valid_selected_fleet() -> void:
	if _session == null or not _session.is_ready():
		return
	var fleets: Array = _session.all_player_fleets()
	if fleets.is_empty():
		_selected_fleet_id = ""
		return
	for fl_v in fleets:
		if (fl_v as Fleet.FleetInstance).fleet_id == _selected_fleet_id:
			return
	_selected_fleet_id = (fleets[0] as Fleet.FleetInstance).fleet_id


func select_fleet(fleet_id: String, switch_to_status: bool = true) -> void:
	var changed: bool = (_selected_fleet_id != fleet_id)
	_selected_fleet_id = fleet_id
	if switch_to_status:
		_active_tab = TAB_STATUS
	refresh()
	if changed:
		selected_fleet_changed.emit(_selected_fleet_id)


func selected_fleet_id() -> String:
	return _selected_fleet_id


func set_active_tab(tab_idx: int) -> void:
	_active_tab = clampi(tab_idx, TAB_LIST, TAB_STATUS)
	refresh()


func active_tab() -> int:
	return _active_tab


func set_list_filter(filter_key: String) -> void:
	_list_filter = filter_key
	refresh()


func set_mgmt_subtab(sub_idx: int) -> void:
	_mgmt_subtab = clampi(sub_idx, MGMT_INFO, MGMT_SHIPS)
	refresh()


func set_finance_subtab(sub_idx: int) -> void:
	_fin_subtab = clampi(sub_idx, FIN_TOTAL, FIN_AUTO)
	refresh()


func last_repair_spec() -> Dictionary:
	return _last_repair_spec.duplicate(true)


func refresh() -> void:
	if _session == null or not _session.is_ready():
		return
	_ensure_valid_selected_fleet()
	var fleets: Array = _session.all_player_fleets()
	if _btn_tab_list != null:
		_btn_tab_list.text = "列表 (%d)" % fleets.size()
	_sync_main_tabs()
	if _active_tab == TAB_LIST:
		_render_list_page(fleets)
	else:
		_render_status_page()
	_update_adaptive_height()


func _update_adaptive_height() -> void:
	var top_y: float = float(_assets.hud_topbar_height())
	var vp_h: float = 1080.0
	if is_inside_tree() and get_viewport() != null:
		var vs: Vector2 = get_viewport().get_visible_rect().size
		if vs.y > 100.0:
			vp_h = vs.y
	var max_h: float = maxf(MIN_SIDEBAR_HEIGHT_PX, vp_h - top_y - BOTTOM_SAFE_MARGIN_PX)
	var target_h: float = max_h
	if _active_tab == TAB_LIST:
		var body_h: float = LIST_EMPTY_BODY_HEIGHT_PX
		if _last_card_count > 0:
			var max_body_h: float = maxf(LIST_CARD_EST_HEIGHT_PX, max_h - LIST_CHROME_HEIGHT_PX)
			var fit_cards: int = maxi(1, int(floor((max_body_h + LIST_CARD_SEP_PX) / (LIST_CARD_EST_HEIGHT_PX + LIST_CARD_SEP_PX))))
			var show_cards: int = mini(_last_card_count, fit_cards)
			body_h = float(show_cards) * LIST_CARD_EST_HEIGHT_PX + float(maxi(0, show_cards - 1)) * LIST_CARD_SEP_PX
		target_h = clampf(LIST_CHROME_HEIGHT_PX + body_h, MIN_SIDEBAR_HEIGHT_PX, max_h)
	else:
		target_h = clampf(STATUS_EST_HEIGHT_PX, MIN_SIDEBAR_HEIGHT_PX, max_h)
	offset_top = top_y
	offset_bottom = top_y + target_h
	size.y = target_h


func _sync_main_tabs() -> void:
	if _main_tabs != null and _main_tabs.active_index() != _active_tab:
		_main_tabs.set_active_index(_active_tab, false)
	if _page_list != null:
		_page_list.visible = (_active_tab == TAB_LIST)
	if _page_status != null:
		_page_status.visible = (_active_tab == TAB_STATUS)


func _pct_int_from_bigfrac(bf: Array) -> int:
	if bf.size() < 2 or _session == null:
		return 0
	var s: String = _session.format_frac_decimal(bf, 2)
	if not s.is_valid_float():
		return 0
	return clampi(int(round(s.to_float() * 100.0)), 0, 100)


func _seal_label_for_badge(seal_glyph: String, hull_zone: String) -> String:
	if hull_zone == "red":
		return "危船"
	if seal_glyph == "航":
		return "在航"
	if seal_glyph == "戰":
		return "戒備"
	if seal_glyph == "自":
		return "商運"
	return "泊港"


func _make_stat_badge_card(parent: GridContainer, title_txt: String, node_name: String = "", highlight: bool = false, v_color: Variant = null) -> Label:
	var card := PanelContainer.new()
	if not node_name.is_empty():
		card.name = node_name
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _card_sb_selected if highlight else _card_sb_normal)
	parent.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)

	var kl := Label.new()
	kl.text = title_txt
	kl.clip_text = true
	kl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	kl.add_theme_font_size_override("font_size", 12)
	kl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(kl)

	var vl := Label.new()
	vl.text = "—"
	vl.clip_text = true
	vl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	vl.add_theme_font_size_override("font_size", 13)
	_tb.apply_bold_numeric_font(vl)
	if v_color is Color:
		vl.add_theme_color_override("font_color", v_color as Color)
	else:
		vl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	vb.add_child(vl)
	return vl


func _render_list_page(fleets: Array) -> void:
	var sailing_cnt: int = 0
	var docked_cnt: int = 0
	var visible_cards: Array = []
	var new_l_keys: Array = []
	for fl_v in fleets:
		var fl: Fleet.FleetInstance = fl_v
		if fl.status == Fleet.STATUS_SAILING:
			sailing_cnt += 1
		else:
			docked_cnt += 1
		if _list_filter == FILTER_SAILING and fl.status != Fleet.STATUS_SAILING:
			continue
		if _list_filter == FILTER_DOCKED and fl.status != Fleet.STATUS_DOCKED:
			continue
		var card_d: Dictionary = _session.build_fleet_sidebar_card_data(fl)
		visible_cards.append(card_d)
		new_l_keys.append(String(card_d["fleet_id"]))

	_btn_filter_all.text = "全部 (%d)" % fleets.size()
	_btn_filter_sailing.text = "在航 (%d)" % sailing_cnt
	_btn_filter_docked.text = "停泊 (%d)" % docked_cnt

	if _last_filter_styled != _list_filter:
		_last_filter_styled = _list_filter
		_style_subtab_button(_btn_filter_all, _list_filter == FILTER_ALL)
		_style_subtab_button(_btn_filter_sailing, _list_filter == FILTER_SAILING)
		_style_subtab_button(_btn_filter_docked, _list_filter == FILTER_DOCKED)

	_last_card_count = new_l_keys.size()

	if new_l_keys.is_empty():
		if not _list_card_keys.is_empty() or _list_cards_box.get_child_count() == 0 or not _list_card_caches.is_empty():
			_clear_children(_list_cards_box)
			_list_card_caches.clear()
			_list_card_keys = []
			_add_empty_list_card()
		return

	if new_l_keys != _list_card_keys or _list_card_caches.is_empty():
		_clear_children(_list_cards_box)
		_list_card_caches.clear()
		_list_card_keys = new_l_keys.duplicate()
		for card_v in visible_cards:
			_add_fleet_card(card_v as Dictionary)

	for card_v2 in visible_cards:
		_update_fleet_card(card_v2 as Dictionary)


func _add_empty_list_card() -> void:
	var card := PanelContainer.new()
	card.name = "EmptyFleetNoticeCard"
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _card_sb_normal)
	_list_cards_box.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	card.add_child(vb)

	var title := Label.new()
	title.text = "尚無符合條件之船隊"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_override("font", _tb.bold_font())
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	vb.add_child(title)

	var hint := Label.new()
	hint.text = "可切換上方篩選或於港口造船塢添置新艦"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(hint)


func _add_fleet_card(card_d: Dictionary) -> void:
	var fid: String = String(card_d["fleet_id"])
	var is_sel: bool = (fid == _selected_fleet_id)
	var badge: Dictionary = card_d["badge"]
	var seal_txt: String = _seal_label_for_badge(String(badge.get("seal", "泊")), String(card_d["hull_zone"]))

	var card := PanelContainer.new()
	card.name = "FleetCard_" + fid
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _card_sb_selected if is_sel else _card_sb_normal)
	_list_cards_box.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	card.add_child(vb)

	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 8)
	vb.add_child(row1)

	var btn_pick := Button.new()
	btn_pick.name = "BtnSelect_" + fid
	btn_pick.text = String(card_d["display_name"])
	btn_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_pick.custom_minimum_size = Vector2(0.0, 32.0)
	btn_pick.clip_text = true
	btn_pick.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn_pick.focus_mode = Control.FOCUS_NONE
	btn_pick.add_theme_font_override("font", _tb.bold_font())
	btn_pick.add_theme_font_size_override("font_size", 14)
	if is_sel:
		_tb.style_compact_primary_button(btn_pick, [8, 2])
	else:
		_tb.style_compact_secondary_button(btn_pick, [8, 2])
	UIMotion.attach_button_feedback(btn_pick)
	btn_pick.pressed.connect(func() -> void: call_deferred("select_fleet", fid, true))
	row1.add_child(btn_pick)

	var seal_badge := UISealBadge.new()
	seal_badge.setup(_assets, _tb, seal_txt, 36)
	row1.add_child(seal_badge)

	var loc_lbl := Label.new()
	loc_lbl.clip_text = true
	loc_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	loc_lbl.add_theme_font_size_override("font_size", 12)
	loc_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(loc_lbl)
	vb.add_child(loc_lbl)

	var hull_row := HBoxContainer.new()
	hull_row.add_theme_constant_override("separation", 8)
	vb.add_child(hull_row)

	var hull_k := Label.new()
	hull_k.text = "耐久"
	hull_k.custom_minimum_size = Vector2(36.0, 0.0)
	hull_k.add_theme_font_size_override("font_size", 12)
	hull_k.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	hull_row.add_child(hull_k)

	var hull_gauge := UIBeadGauge.new()
	hull_gauge.setup(_assets, _tb, 100, BEAD_COUNT, BEAD_PX, "100%")
	hull_row.add_child(hull_gauge)

	var cargo_row := HBoxContainer.new()
	cargo_row.add_theme_constant_override("separation", 8)
	vb.add_child(cargo_row)

	var cargo_k := Label.new()
	cargo_k.text = "貨艙"
	cargo_k.custom_minimum_size = Vector2(36.0, 0.0)
	cargo_k.add_theme_font_size_override("font_size", 12)
	cargo_k.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	cargo_row.add_child(cargo_k)

	var cargo_gauge := UIBeadGauge.new()
	cargo_gauge.setup(_assets, _tb, 0, BEAD_COUNT, BEAD_PX, "0%")
	cargo_row.add_child(cargo_gauge)

	var crew_lbl := Label.new()
	crew_lbl.add_theme_font_size_override("font_size", 12)
	crew_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(crew_lbl)
	vb.add_child(crew_lbl)

	_list_card_caches[fid] = {
		"card": card,
		"btn_pick": btn_pick,
		"seal_badge": seal_badge,
		"loc_lbl": loc_lbl,
		"hull_gauge": hull_gauge,
		"cargo_gauge": cargo_gauge,
		"crew_lbl": crew_lbl,
		"last_sel": is_sel,
		"last_seal": seal_txt,
	}


func _update_fleet_card(card_d: Dictionary) -> void:
	var fid: String = String(card_d["fleet_id"])
	var cc: Dictionary = _list_card_caches[fid]
	var is_sel: bool = (fid == _selected_fleet_id)
	var badge: Dictionary = card_d["badge"]
	var zone: String = String(card_d["hull_zone"])
	var seal_txt: String = _seal_label_for_badge(String(badge.get("seal", "泊")), zone)

	if bool(cc["last_sel"]) != is_sel:
		cc["last_sel"] = is_sel
		(cc["card"] as PanelContainer).add_theme_stylebox_override("panel", _card_sb_selected if is_sel else _card_sb_normal)
		var bp: Button = cc["btn_pick"]
		if is_sel:
			_tb.style_compact_primary_button(bp, [8, 2])
		else:
			_tb.style_compact_secondary_button(bp, [8, 2])
		UIMotion.sync_button_state(bp)

	(cc["btn_pick"] as Button).text = String(card_d["display_name"])
	if String(cc["last_seal"]) != seal_txt:
		cc["last_seal"] = seal_txt
		(cc["seal_badge"] as UISealBadge).set_seal_text(seal_txt)

	(cc["loc_lbl"] as Label).text = "%s · %s" % [String(badge["label"]), String(card_d["location_text"])]

	var hull_pct: int = _pct_int_from_bigfrac(card_d["hull_bf"])
	var cargo_pct: int = _pct_int_from_bigfrac(card_d["cargo_fill_bf"])
	(cc["hull_gauge"] as UIBeadGauge).set_value_pct(hull_pct, String(card_d["hull_pct_text"]))
	(cc["cargo_gauge"] as UIBeadGauge).set_value_pct(cargo_pct, String(card_d["cargo_fill_text"]))
	(cc["crew_lbl"] as Label).text = "艦艇 %d 艘 · 水手 %d / %d" % [
		int(card_d["ship_count"]),
		int(card_d["cur_crew"]),
		int(card_d["max_crew"]),
	]


func _render_status_page() -> void:
	var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(_selected_fleet_id)
	if fl == null:
		return
	var detail: Dictionary = _session.build_fleet_status_detail(fl)
	if detail.is_empty():
		return
	var card_d: Dictionary = detail["card"]
	var badge: Dictionary = card_d["badge"]

	if _status_plaque != null:
		_status_plaque.set_title(
			String(card_d["display_name"]),
			"%s · %s" % [String(badge["label"]), String(card_d["location_text"])]
		)

	_render_session_1_mgmt(detail)
	_render_session_2_auto(detail)
	_render_session_3_cargo(detail, card_d)
	_render_session_4_finance(detail)


func _ensure_mgmt_info_built() -> void:
	if _mgmt_info_built:
		return
	_mgmt_info_built = true
	_clear_children(_mgmt_info_box)

	var hull_card := PanelContainer.new()
	hull_card.name = "RowOverallHull"
	hull_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hull_card.add_theme_stylebox_override("panel", _card_sb_normal)
	_mgmt_info_box.add_child(hull_card)

	var hull_vb := VBoxContainer.new()
	hull_vb.add_theme_constant_override("separation", 4)
	hull_card.add_child(hull_vb)

	var h_top := HBoxContainer.new()
	h_top.add_theme_constant_override("separation", 6)
	hull_vb.add_child(h_top)

	var h_kl := Label.new()
	h_kl.text = "整體耐久"
	h_kl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h_kl.add_theme_font_size_override("font_size", 12)
	h_kl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	h_top.add_child(h_kl)

	_btn_repair_inline = Button.new()
	_btn_repair_inline.name = "BtnInlineRepair"
	_btn_repair_inline.custom_minimum_size = Vector2(84.0, 28.0)
	_btn_repair_inline.focus_mode = Control.FOCUS_NONE
	_btn_repair_inline.add_theme_font_size_override("font_size", 14)
	UIMotion.attach_button_feedback(_btn_repair_inline)
	_btn_repair_inline.pressed.connect(func() -> void: call_deferred("execute_repair_action"))
	h_top.add_child(_btn_repair_inline)

	_mgmt_hull_gauge = UIBeadGauge.new()
	_mgmt_hull_gauge.setup(_assets, _tb, 100, BEAD_COUNT, BEAD_PX, "100%")
	hull_vb.add_child(_mgmt_hull_gauge)

	_mgmt_cargo_gauge = UIBeadGauge.new()
	_mgmt_cargo_gauge.setup(_assets, _tb, 0, BEAD_COUNT, BEAD_PX, "0%")
	hull_vb.add_child(_mgmt_cargo_gauge)

	var grid := GridContainer.new()
	grid.name = "MgmtStatGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	_mgmt_info_box.add_child(grid)

	_mgmt_kv_vals["cargo"] = _make_stat_badge_card(grid, "貨倉容積")
	_mgmt_kv_vals["crew"] = _make_stat_badge_card(grid, "水手編制")
	_mgmt_kv_vals["cannons"] = _make_stat_badge_card(grid, "火炮配置")
	_mgmt_kv_vals["speed"] = _make_stat_badge_card(grid, "船隊航速")
	_mgmt_kv_vals["deterrence"] = _make_stat_badge_card(grid, "船隊震懾")
	_mgmt_kv_vals["captain"] = _make_stat_badge_card(grid, "統領船長", "", false, _assets.color_of("secondary_ink"))


func _render_session_1_mgmt(detail: Dictionary) -> void:
	var ships_arr: Array = detail["ship_rows"]
	_btn_mgmt_ships.text = "艦船 (%d)" % ships_arr.size()
	if _last_mgmt_tab_styled != _mgmt_subtab:
		_last_mgmt_tab_styled = _mgmt_subtab
		_style_subtab_button(_btn_mgmt_info, _mgmt_subtab == MGMT_INFO)
		_style_subtab_button(_btn_mgmt_ships, _mgmt_subtab == MGMT_SHIPS)
	_mgmt_info_box.visible = (_mgmt_subtab == MGMT_INFO)
	_mgmt_ships_box.visible = (_mgmt_subtab == MGMT_SHIPS)

	_ensure_mgmt_info_built()

	var card_d: Dictionary = detail["card"]
	_selected_fleet_port_id = String(card_d.get("current_port_id", ""))
	if _btn_open_shipyard != null:
		var is_docked: bool = (String(card_d.get("status", "")) == Fleet.STATUS_DOCKED and not _selected_fleet_port_id.is_empty())
		_btn_open_shipyard.visible = is_docked
		_btn_open_shipyard.disabled = not is_docked
		UIMotion.sync_button_state(_btn_open_shipyard)

	var r_spec: Dictionary = detail["repair_spec"]
	_last_repair_spec = r_spec.duplicate(true)

	var hull_pct: int = _pct_int_from_bigfrac(card_d["hull_bf"])
	var cargo_pct: int = _pct_int_from_bigfrac(card_d["cargo_fill_bf"])
	_mgmt_hull_gauge.set_value_pct(hull_pct, "耐久 %s" % String(card_d["hull_pct_text"]))
	_mgmt_cargo_gauge.set_value_pct(cargo_pct, "貨倉 %s" % String(card_d["cargo_fill_text"]))

	var r_vis: bool = bool(r_spec.get("visible", false))
	var r_dis: bool = not bool(r_spec.get("enabled", false))
	var r_danger: bool = bool(r_spec.get("is_danger", false))
	_btn_repair_inline.visible = r_vis
	if r_vis:
		_btn_repair_inline.text = String(r_spec.get("label", "修滿"))
		_btn_repair_inline.disabled = r_dis
		var r_sig: String = "D" if r_danger else ("S" if r_dis else "P")
		if _last_repair_style_sig != r_sig:
			_last_repair_style_sig = r_sig
			if r_danger:
				_tb.style_compact_danger_button(_btn_repair_inline, [6, 2])
			elif r_dis:
				_tb.style_compact_secondary_button(_btn_repair_inline, [6, 2])
			else:
				_tb.style_compact_primary_button(_btn_repair_inline, [6, 2])
		UIMotion.sync_button_state(_btn_repair_inline)

	(_mgmt_kv_vals["cargo"] as Label).text = "%s / %s 格" % [String(detail["cargo_used_text"]), String(detail["cargo_cap_text"])]
	(_mgmt_kv_vals["crew"] as Label).text = "%d / %d 人" % [int(detail["cur_crew"]), int(detail["max_crew"])]
	(_mgmt_kv_vals["cannons"] as Label).text = "%s / %d 門" % [String(detail["avg_cannons_text"]), int(detail["total_cannons"])]
	(_mgmt_kv_vals["speed"] as Label).text = String(detail["speed_text"])
	(_mgmt_kv_vals["deterrence"] as Label).text = String(detail["deterrence_text"])
	(_mgmt_kv_vals["captain"] as Label).text = String(detail["captain_text"])

	var new_sk: Array = []
	for sr_v in ships_arr:
		new_sk.append(String((sr_v as Dictionary)["ship_id"]))

	if new_sk != _mgmt_ship_keys or _mgmt_ship_caches.is_empty():
		_clear_children(_mgmt_ships_box)
		_mgmt_ship_caches.clear()
		_mgmt_ship_keys = new_sk.duplicate()
		for idx in range(ships_arr.size()):
			var sr: Dictionary = ships_arr[idx]
			var sid: String = String(sr["ship_id"])
			var sp := PanelContainer.new()
			sp.name = "SidebarShipRow_%d" % idx
			sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sp.add_theme_stylebox_override("panel", _card_sb_normal)
			_mgmt_ships_box.add_child(sp)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 8)
			sp.add_child(shb)

			var icon := TextureRect.new()
			icon.texture = _assets.get_ship_texture(String(sr["ship_type_id"]))
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Vector2(SHIP_ICON_SIZE, SHIP_ICON_SIZE)
			icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			icon.add_to_group("ui_decorative")
			shb.add_child(icon)

			var info_vb := VBoxContainer.new()
			info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			info_vb.add_theme_constant_override("separation", 2)
			shb.add_child(info_vb)

			var nm_lbl := Label.new()
			nm_lbl.add_theme_font_size_override("font_size", 13)
			nm_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(nm_lbl)
			info_vb.add_child(nm_lbl)

			var stat_lbl := Label.new()
			stat_lbl.add_theme_font_size_override("font_size", 12)
			stat_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(stat_lbl)
			info_vb.add_child(stat_lbl)
			_mgmt_ship_caches[sid] = {"nm_lbl": nm_lbl, "stat_lbl": stat_lbl, "ord": idx + 1}

	for sr_v2 in ships_arr:
		var sr2: Dictionary = sr_v2
		var sid2: String = String(sr2["ship_id"])
		var sc: Dictionary = _mgmt_ship_caches[sid2]
		(sc["nm_lbl"] as Label).text = "%s · 第%d艦 (%s)" % [String(sr2["type_name_zh"]), int(sc["ord"]), String(sr2["hull_pct_text"])]
		(sc["stat_lbl"] as Label).text = "水手 %d/%d · 炮%d · 速%s · 威%s" % [
			int(sr2["crew_count"]),
			int(sr2["max_crew"]),
			int(sr2["cannons"]),
			String(sr2["speed_text"]),
			String(sr2["deterrence_text"]),
		]


func _render_session_2_auto(detail: Dictionary) -> void:
	var has_ar: bool = bool(detail.get("auto_route_configured", false))
	var ar_en: bool = bool(detail.get("auto_route_enabled", false))
	if has_ar:
		var st_txt: String = String(detail.get("auto_route_status_text", "運行中" if ar_en else "已暫停"))
		_auto_route_lbl.text = "%s（%s）" % [String(detail["auto_route_name"]), st_txt]
		_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green") if ar_en else _assets.color_of("charcoal_ink"))
		_auto_chain_lbl.text = "站序：%s" % String(detail.get("auto_route_chain_text", "—"))
		_auto_chain_lbl.visible = true
		_auto_days_lbl.text = "目標：%s · %d 天" % [
			String(detail.get("auto_route_target_text", "—")),
			int(detail["auto_active_days"]),
		]
		_btn_toggle_autoroute.text = "暫停" if ar_en else "啟用"
		_btn_toggle_autoroute.visible = true
	else:
		_auto_route_lbl.text = String(detail["auto_route_name"])
		_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_auto_chain_lbl.visible = false
		_auto_days_lbl.text = "運行天數：0 天"
		_btn_toggle_autoroute.visible = false


func _render_session_3_cargo(detail: Dictionary, card_d: Dictionary) -> void:
	_cargo_summary_lbl.text = "%s / %s 格 (%s)" % [
		String(detail["cargo_used_text"]),
		String(detail["cargo_cap_text"]),
		String(card_d["cargo_fill_text"]),
	]
	var cargo_pct: int = _pct_int_from_bigfrac(card_d["cargo_fill_bf"])
	_cargo_gauge.set_value_pct(cargo_pct, String(card_d["cargo_fill_text"]))

	var rows: Array = detail["cargo_rows"]
	var new_ck: Array = []
	for cr_v in rows:
		new_ck.append(String((cr_v as Dictionary)["good_id"]))

	if new_ck.is_empty():
		if not _cargo_keys.is_empty() or _cargo_rows_box.get_child_count() == 0:
			_clear_children(_cargo_rows_box)
			_cargo_caches.clear()
			_cargo_keys = []
			var empty_lbl := Label.new()
			empty_lbl.text = "空艙待載"
			empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			empty_lbl.add_theme_font_size_override("font_size", 12)
			empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_cargo_rows_box.add_child(empty_lbl)
		return

	if new_ck != _cargo_keys or _cargo_caches.is_empty():
		_clear_children(_cargo_rows_box)
		_cargo_caches.clear()
		_cargo_keys = new_ck.duplicate()
		for idx in range(rows.size()):
			var cr: Dictionary = rows[idx]
			var gid: String = String(cr["good_id"])
			var p := PanelContainer.new()
			p.name = "SidebarCargoRow_%s" % gid
			p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			p.add_theme_stylebox_override("panel", _card_sb_normal)
			_cargo_rows_box.add_child(p)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 6)
			p.add_child(hb)

			var icon := TextureRect.new()
			icon.texture = _assets.get_good_texture(gid)
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Vector2(GOOD_ICON_SIZE, GOOD_ICON_SIZE)
			icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			icon.add_to_group("ui_decorative")
			hb.add_child(icon)

			var btn_g := Button.new()
			btn_g.flat = true
			btn_g.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_g.alignment = HORIZONTAL_ALIGNMENT_LEFT
			btn_g.focus_mode = Control.FOCUS_NONE
			btn_g.add_theme_font_size_override("font_size", 14)
			btn_g.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			btn_g.pressed.connect(func() -> void: good_focused.emit(gid))
			UIMotion.attach_button_feedback(btn_g)
			hb.add_child(btn_g)

			var cost_lbl := Label.new()
			cost_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			cost_lbl.add_theme_font_size_override("font_size", 12)
			cost_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(cost_lbl)
			hb.add_child(cost_lbl)

			var qty_lbl := Label.new()
			qty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			qty_lbl.custom_minimum_size = Vector2(48.0, 0.0)
			qty_lbl.add_theme_font_size_override("font_size", 13)
			qty_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(qty_lbl)
			hb.add_child(qty_lbl)
			_cargo_caches[gid] = {"btn_g": btn_g, "cost_lbl": cost_lbl, "qty_lbl": qty_lbl}

	for cr_v2 in rows:
		var cr2: Dictionary = cr_v2
		var gid2: String = String(cr2["good_id"])
		var cc: Dictionary = _cargo_caches[gid2]
		(cc["btn_g"] as Button).text = String(cr2["name_zh"])
		(cc["cost_lbl"] as Label).text = String(cr2["avg_cost_text"])
		(cc["qty_lbl"] as Label).text = "%s 件" % String(cr2["qty_text"])


func _render_session_4_finance(detail: Dictionary) -> void:
	if _last_fin_tab_styled != _fin_subtab:
		_last_fin_tab_styled = _fin_subtab
		_style_subtab_button(_btn_fin_total, _fin_subtab == FIN_TOTAL)
		_style_subtab_button(_btn_fin_auto, _fin_subtab == FIN_AUTO)
	_fin_rows_box.visible = (_fin_subtab == FIN_TOTAL)
	_fin_auto_box.visible = (_fin_subtab == FIN_AUTO)
	_render_finance_auto_box(detail)

	if _fin_kv_vals.is_empty():
		_clear_children(_fin_rows_box)
		# 維持 RowNetProfit 索引 < RowCrewDailyWage 索引（煙霧測試契約），並以 2×3 微卡徹底去清單化
		_fin_kv_vals["np"] = _make_stat_badge_card(_fin_rows_box, "累計淨利", "RowNetProfit", true)
		_fin_kv_vals["rev"] = _make_stat_badge_card(_fin_rows_box, "貿易營收", "RowRevenue")
		_fin_kv_vals["cogs"] = _make_stat_badge_card(_fin_rows_box, "貨物成本", "RowCogs")
		_fin_kv_vals["crew"] = _make_stat_badge_card(_fin_rows_box, "水手日薪", "RowCrewDailyWage", false, _assets.color_of("secondary_ink"))
		_fin_kv_vals["gp"] = _make_stat_badge_card(_fin_rows_box, "貿易毛利", "RowGrossProfit")
		_fin_kv_vals["opex"] = _make_stat_badge_card(_fin_rows_box, "營運費用", "RowOpex")

	var b: Dictionary = detail["finance_bucket"]
	var rev_raw: int = int(b.get("total_revenue_raw", 0))
	var cogs_raw: int = int(b.get("cogs_raw", 0))
	var gp_raw: int = int(b.get("gross_profit_raw", 0))
	var opex_raw: int = int(b.get("total_opex_raw", 0))
	var np_raw: int = int(b.get("operating_net_profit_raw", 0))
	var nm_txt: String = _session.format_pair_value(b.get("operating_net_margin_pct_pair", null), 1, "%")

	var pos_col: Color = _assets.color_of("profit_green")
	var neg_col: Color = _assets.color_of("loss_red")
	var ink_col: Color = _assets.color_of("charcoal_ink")
	var gp_col: Color = pos_col if gp_raw > 0 else (neg_col if gp_raw < 0 else ink_col)
	var np_col: Color = pos_col if np_raw > 0 else (neg_col if np_raw < 0 else ink_col)

	(_fin_kv_vals["rev"] as Label).text = "%s 兩" % _session.format_money_raw(rev_raw, MONEY_DECIMALS)
	(_fin_kv_vals["cogs"] as Label).text = "%s 兩" % _session.format_money_raw(cogs_raw, MONEY_DECIMALS)
	var gp_l: Label = _fin_kv_vals["gp"]
	gp_l.text = "%s 兩" % _session.format_signed_money_raw(gp_raw, MONEY_DECIMALS)
	gp_l.add_theme_color_override("font_color", gp_col)
	(_fin_kv_vals["opex"] as Label).text = "%s 兩" % _session.format_money_raw(opex_raw, MONEY_DECIMALS)
	var np_l: Label = _fin_kv_vals["np"]
	np_l.text = "%s (%s)" % [_session.format_signed_money_raw(np_raw, MONEY_DECIMALS), nm_txt]
	np_l.add_theme_color_override("font_color", np_col)
	(_fin_kv_vals["crew"] as Label).text = String(detail["crew_daily_wage_text"])


func _render_finance_auto_box(detail: Dictionary) -> void:
	if _fin_auto_cache.is_empty():
		_clear_children(_fin_auto_box)
		var empty_card := PanelContainer.new()
		empty_card.add_theme_stylebox_override("panel", _card_sb_normal)
		_fin_auto_box.add_child(empty_card)

		var empty_box := VBoxContainer.new()
		empty_box.add_theme_constant_override("separation", 4)
		empty_card.add_child(empty_box)

		var empty_note := Label.new()
		empty_note.text = "尚未啟用自動貿易路線"
		empty_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty_note.add_theme_font_size_override("font_size", 13)
		empty_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		empty_box.add_child(empty_note)

		var sub_note := Label.new()
		sub_note.text = "啟用後收支會即時併入船隊總損益"
		sub_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		sub_note.add_theme_font_size_override("font_size", 12)
		sub_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		empty_box.add_child(sub_note)

		var active_box := VBoxContainer.new()
		active_box.add_theme_constant_override("separation", 4)
		_fin_auto_box.add_child(active_box)

		var st_lbl := Label.new()
		st_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		st_lbl.add_theme_font_size_override("font_size", 12)
		_tb.apply_bold_numeric_font(st_lbl)
		active_box.add_child(st_lbl)

		var acct_note := Label.new()
		acct_note.text = "自動航線收支已即時併入本船隊總損益帳冊"
		acct_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		acct_note.add_theme_font_size_override("font_size", 12)
		acct_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		active_box.add_child(acct_note)

		var no_log := Label.new()
		no_log.text = "尚無近期執行紀錄"
		no_log.add_theme_font_size_override("font_size", 12)
		no_log.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		active_box.add_child(no_log)

		var l_rows: Array = []
		for _i in range(6):
			var l_row := Label.new()
			l_row.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			l_row.add_theme_font_size_override("font_size", 12)
			_tb.apply_numeric_font(l_row)
			l_row.visible = false
			active_box.add_child(l_row)
			l_rows.append(l_row)

		_fin_auto_cache = {
			"empty_card": empty_card,
			"active_box": active_box,
			"st_lbl": st_lbl,
			"no_log": no_log,
			"l_rows": l_rows,
		}

	var has_ar: bool = bool(detail.get("auto_route_configured", false))
	(_fin_auto_cache["empty_card"] as PanelContainer).visible = not has_ar
	(_fin_auto_cache["active_box"] as VBoxContainer).visible = has_ar
	if not has_ar:
		return

	var ar_en: bool = bool(detail.get("auto_route_enabled", false))
	var st_lbl2: Label = _fin_auto_cache["st_lbl"]
	st_lbl2.text = "%s · %s · 已啟動 %d 天" % [
		String(detail.get("auto_route_name", "")),
		String(detail.get("auto_route_status_text", "運行中" if ar_en else "已暫停")),
		int(detail.get("auto_active_days", 0)),
	]
	st_lbl2.add_theme_color_override("font_color", _assets.color_of("profit_green") if ar_en else _assets.color_of("charcoal_ink"))

	var logs: Array = detail.get("auto_route_recent_logs", []) as Array
	var show_limit: int = mini(6, logs.size())
	(_fin_auto_cache["no_log"] as Label).visible = (show_limit == 0)
	var l_rows2: Array = _fin_auto_cache["l_rows"]
	for idx in range(l_rows2.size()):
		var lr: Label = l_rows2[idx]
		if idx >= show_limit:
			lr.visible = false
			continue
		lr.visible = true
		var entry: Dictionary = logs[idx] as Dictionary
		lr.text = String(entry.get("summary_text", ""))
		var d_raw: int = int(entry.get("cash_delta_raw", 0))
		if d_raw > 0:
			lr.add_theme_color_override("font_color", _assets.color_of("profit_green"))
		elif d_raw < 0:
			lr.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		else:
			lr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))


func execute_repair_action() -> Dictionary:
	if _session == null or _selected_fleet_id.is_empty():
		return {"ok": false, "error": "無效船隊"}
	var res: Dictionary = _session.execute_fleet_sidebar_repair(_selected_fleet_id)
	if not bool(res.get("ok", false)):
		return res
	var msg: String = "進塢維修已啟動"
	world_state_mutated.emit(msg)
	return res


func _on_toggle_autoroute_pressed() -> void:
	if _session == null or _selected_fleet_id.is_empty():
		return
	var res: Dictionary = _session.execute_toggle_player_auto_route(_selected_fleet_id)
	if bool(res.get("ok", false)):
		world_state_mutated.emit(String(res.get("message", "")))


func _on_open_shipyard_pressed() -> void:
	if not _selected_fleet_port_id.is_empty() and not _selected_fleet_id.is_empty():
		open_shipyard_requested.emit(_selected_fleet_port_id, _selected_fleet_id)


func get_controls() -> Dictionary:
	return {
		"btn_tab_list": _btn_tab_list,
		"btn_tab_status": _btn_tab_status,
		"btn_filter_all": _btn_filter_all,
		"btn_filter_sailing": _btn_filter_sailing,
		"btn_filter_docked": _btn_filter_docked,
		"btn_mgmt_info": _btn_mgmt_info,
		"btn_mgmt_ships": _btn_mgmt_ships,
		"btn_repair_inline": _btn_repair_inline,
		"btn_open_shipyard": _btn_open_shipyard,
		"btn_config_autoroute": _btn_config_autoroute,
		"btn_toggle_autoroute": _btn_toggle_autoroute,
		"btn_fin_total": _btn_fin_total,
		"btn_fin_auto": _btn_fin_auto,
		"fin_rows_box": _fin_rows_box,
		"list_cards_box": _list_cards_box,
	}
