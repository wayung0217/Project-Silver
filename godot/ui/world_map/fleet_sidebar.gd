extends PanelContainer
## M6 v7.2 HUD-2 右側常駐船隊專欄（x=1560, y=56, w=360, h=1024）：
## 海圖模式與城內景共用同一實例；頂部提供「船隊列表 / 船隊狀態」雙主分頁，
## 分頁 B 採 4 段垂直可滾動 Session（船隊管理＋極簡修船 / 自動貿易 / 貨倉貨物 / 船隊財務），
## 所有數值與耐久色區皆透過 GameSession 純整數／BigFrac API 輸出並啟用 tnum 等寬右對齊。

signal selected_fleet_changed(fleet_id: String)
signal open_modal_requested(modal_id: String)
signal open_shipyard_requested(port_id: String, fleet_id: String)
signal good_focused(good_id: String)
signal world_state_mutated(status_msg: String)

const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const TAB_LIST: int = 0
const TAB_STATUS: int = 1

const FILTER_ALL: String = "all"
const FILTER_SAILING: String = "sailing"
const FILTER_DOCKED: String = "docked"

const MGMT_INFO: int = 0
const MGMT_SHIPS: int = 1

const FIN_TOTAL: int = 0
const FIN_AUTO: int = 1

const SIDEBAR_PAD_H: int = 28
const SIDEBAR_PAD_V: int = 28
const SHIP_ICON_SIZE: int = 26
const GOOD_ICON_SIZE: int = 20
const HULL_BAR_HEIGHT: float = 5.0
const CARGO_BAR_HEIGHT: float = 8.0
const FULL_RATIO_PCT: int = 100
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
var _last_main_tab_styled: int = -1
var _last_mgmt_tab_styled: int = -1
var _last_fin_tab_styled: int = -1

var _btn_tab_list: Button = null
var _btn_tab_status: Button = null

var _page_list: VBoxContainer = null
var _btn_filter_all: Button = null
var _btn_filter_sailing: Button = null
var _btn_filter_docked: Button = null
var _list_cards_box: VBoxContainer = null
var _list_card_keys: Array = []
var _list_card_caches: Dictionary = {}

var _page_status: VBoxContainer = null
var _status_header_name: Label = null
var _status_seal_holder: HBoxContainer = null
var _last_header_seal: String = ""
var _status_header_badge: Label = null
var _status_header_loc: Label = null
var _btn_back_to_list: Button = null

var _btn_mgmt_info: Button = null
var _btn_mgmt_ships: Button = null
var _mgmt_info_box: VBoxContainer = null
var _mgmt_info_built: bool = false
var _mgmt_hull_vl: Label = null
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
var _cargo_bar_fill: ColorRect = null
var _cargo_rows_box: VBoxContainer = null
var _cargo_keys: Array = []
var _cargo_caches: Dictionary = {}

var _btn_fin_total: Button = null
var _btn_fin_auto: Button = null
var _fin_rows_box: VBoxContainer = null
var _fin_kv_vals: Dictionary = {}
var _fin_auto_box: VBoxContainer = null
var _fin_auto_cache: Dictionary = {}


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()
	_ensure_valid_selected_fleet()
	refresh()


func _build_ui() -> void:
	var sidebar_w: float = float(_assets.fleet_sidebar_width())
	var top_y: float = float(_assets.hud_topbar_height())
	set_anchors_preset(Control.PRESET_RIGHT_WIDE)
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 1.0
	offset_left = -sidebar_w
	offset_right = 0.0
	offset_top = top_y
	offset_bottom = 0.0
	custom_minimum_size = Vector2(sidebar_w, 0.0)
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(self)
	_tb.attach_parchment_surface(self, 5.0)

	var root_vb := VBoxContainer.new()
	root_vb.name = "SidebarRootVBox"
	root_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_theme_constant_override("separation", 7)
	add_child(root_vb)

	var top_tabs: HBoxContainer = _tb.create_tab_well(root_vb, 4, 3, 4)
	top_tabs.name = "SidebarMainTabs"

	_btn_tab_list = Button.new()
	_btn_tab_list.name = "BtnTabFleetList"
	_btn_tab_list.text = "船隊列表 (0)"
	_btn_tab_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_tab_list.custom_minimum_size = Vector2(0.0, 30.0)
	_btn_tab_list.add_theme_font_size_override("font_size", 13)
	_btn_tab_list.pressed.connect(func() -> void: set_active_tab(TAB_LIST))
	top_tabs.add_child(_btn_tab_list)

	_btn_tab_status = Button.new()
	_btn_tab_status.name = "BtnTabFleetStatus"
	_btn_tab_status.text = "船隊狀態"
	_btn_tab_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_tab_status.custom_minimum_size = Vector2(0.0, 30.0)
	_btn_tab_status.add_theme_font_size_override("font_size", 13)
	_btn_tab_status.pressed.connect(func() -> void: set_active_tab(TAB_STATUS))
	top_tabs.add_child(_btn_tab_status)

	var sep := ColorRect.new()
	sep.custom_minimum_size = Vector2(0.0, 1.0)
	sep.color = _assets.color_of("ledger_rule")
	root_vb.add_child(sep)

	var body_stack := Control.new()
	body_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_child(body_stack)

	_build_list_page(body_stack)
	_build_status_page(body_stack)


func _build_list_page(parent: Control) -> void:
	_page_list = VBoxContainer.new()
	_page_list.name = "PageFleetList"
	_page_list.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_list.add_theme_constant_override("separation", 7)
	parent.add_child(_page_list)

	var filter_hb: HBoxContainer = _tb.create_tab_well(_page_list, 3, 2, 4)
	filter_hb.name = "ListFilterBar"

	_btn_filter_all = Button.new()
	_btn_filter_all.name = "BtnFilterAll"
	_btn_filter_all.text = "全部 (0)"
	_btn_filter_all.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_filter_all.custom_minimum_size = Vector2(0.0, 26.0)
	_btn_filter_all.add_theme_font_size_override("font_size", 12)
	_btn_filter_all.pressed.connect(func() -> void: set_list_filter(FILTER_ALL))
	filter_hb.add_child(_btn_filter_all)

	_btn_filter_sailing = Button.new()
	_btn_filter_sailing.name = "BtnFilterSailing"
	_btn_filter_sailing.text = "在航"
	_btn_filter_sailing.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_filter_sailing.custom_minimum_size = Vector2(0.0, 26.0)
	_btn_filter_sailing.add_theme_font_size_override("font_size", 12)
	_btn_filter_sailing.pressed.connect(func() -> void: set_list_filter(FILTER_SAILING))
	filter_hb.add_child(_btn_filter_sailing)

	_btn_filter_docked = Button.new()
	_btn_filter_docked.name = "BtnFilterDocked"
	_btn_filter_docked.text = "停泊"
	_btn_filter_docked.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_filter_docked.custom_minimum_size = Vector2(0.0, 26.0)
	_btn_filter_docked.add_theme_font_size_override("font_size", 12)
	_btn_filter_docked.pressed.connect(func() -> void: set_list_filter(FILTER_DOCKED))
	filter_hb.add_child(_btn_filter_docked)

	var scroll := ScrollContainer.new()
	scroll.name = "FleetListScroll"
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_list.add_child(scroll)

	_list_cards_box = VBoxContainer.new()
	_list_cards_box.name = "FleetCardsVBox"
	_list_cards_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_cards_box.add_theme_constant_override("separation", 6)
	scroll.add_child(_list_cards_box)


func _build_status_page(parent: Control) -> void:
	_page_status = VBoxContainer.new()
	_page_status.name = "PageFleetStatus"
	_page_status.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_status.add_theme_constant_override("separation", 8)
	_page_status.visible = false
	parent.add_child(_page_status)

	# 深烏木金邊壓頂船隊名牌橫匾
	var hdr_row: HBoxContainer = _tb.create_ebony_header_plaque(_page_status, 10, 8)
	hdr_row.add_theme_constant_override("separation", 6)

	var hdr_left_vb := VBoxContainer.new()
	hdr_left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_left_vb.add_theme_constant_override("separation", 2)
	hdr_row.add_child(hdr_left_vb)

	var hdr_top := HBoxContainer.new()
	hdr_top.add_theme_constant_override("separation", 5)
	hdr_left_vb.add_child(hdr_top)

	_status_header_name = Label.new()
	_status_header_name.text = "第一船隊"
	_status_header_name.clip_text = true
	_status_header_name.add_theme_font_override("font", _tb.bold_font())
	_status_header_name.add_theme_font_size_override("font_size", 15)
	_status_header_name.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	_status_header_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_top.add_child(_status_header_name)

	_status_seal_holder = HBoxContainer.new()
	_status_seal_holder.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hdr_top.add_child(_status_seal_holder)

	_status_header_badge = Label.new()
	_status_header_badge.text = "停泊"
	_status_header_badge.add_theme_font_override("font", _tb.bold_font())
	_status_header_badge.add_theme_font_size_override("font_size", 12)
	_status_header_badge.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	hdr_top.add_child(_status_header_badge)

	_status_header_loc = Label.new()
	_status_header_loc.text = "香港"
	_status_header_loc.add_theme_font_size_override("font_size", 12)
	_status_header_loc.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	_tb.apply_numeric_font(_status_header_loc)
	hdr_left_vb.add_child(_status_header_loc)

	_btn_back_to_list = Button.new()
	_btn_back_to_list.name = "BtnBackToList"
	_btn_back_to_list.text = "← 列表"
	_btn_back_to_list.custom_minimum_size = Vector2(58.0, 26.0)
	_btn_back_to_list.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_back_to_list.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_back_to_list, [6, 2])
	_btn_back_to_list.pressed.connect(func() -> void: set_active_tab(TAB_LIST))
	hdr_row.add_child(_btn_back_to_list)

	var scroll := ScrollContainer.new()
	scroll.name = "StatusSessionsScroll"
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_status.add_child(scroll)

	var sessions_vb := VBoxContainer.new()
	sessions_vb.name = "SessionsVBox"
	sessions_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sessions_vb.add_theme_constant_override("separation", 10)
	scroll.add_child(sessions_vb)

	_build_session_1_mgmt(sessions_vb)
	_build_session_2_auto(sessions_vb)
	_build_session_3_cargo(sessions_vb)
	_build_session_4_finance(sessions_vb)


func _make_session_box(parent: Node, title_txt: String, accent_key: String = "vermilion_red", seal_glyph: String = "", trailing_ctrl: Control = null) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 5)
	parent.add_child(vb)
	_tb.create_ledger_section_header(vb, title_txt, accent_key, seal_glyph, trailing_ctrl)
	return vb


func _build_session_1_mgmt(parent: Node) -> void:
	_btn_open_shipyard = Button.new()
	_btn_open_shipyard.name = "BtnSidebarShipyard"
	_btn_open_shipyard.text = "造船塢"
	_btn_open_shipyard.custom_minimum_size = Vector2(68.0, 24.0)
	_btn_open_shipyard.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_open_shipyard.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_primary_button(_btn_open_shipyard, [6, 2])
	_btn_open_shipyard.pressed.connect(_on_open_shipyard_pressed)
	_btn_open_shipyard.visible = false

	var vb: VBoxContainer = _make_session_box(parent, "一 · 船隊編制", "vermilion_red", "編", _btn_open_shipyard)
	var sub_bar: HBoxContainer = _tb.create_tab_well(vb, 3, 2, 4)

	_btn_mgmt_info = Button.new()
	_btn_mgmt_info.name = "BtnMgmtInfo"
	_btn_mgmt_info.text = "船隊信息"
	_btn_mgmt_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_mgmt_info.custom_minimum_size = Vector2(0.0, 26.0)
	_btn_mgmt_info.add_theme_font_size_override("font_size", 12)
	_btn_mgmt_info.pressed.connect(func() -> void: set_mgmt_subtab(MGMT_INFO))
	sub_bar.add_child(_btn_mgmt_info)

	_btn_mgmt_ships = Button.new()
	_btn_mgmt_ships.name = "BtnMgmtShips"
	_btn_mgmt_ships.text = "艦船 (0)"
	_btn_mgmt_ships.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_mgmt_ships.custom_minimum_size = Vector2(0.0, 26.0)
	_btn_mgmt_ships.add_theme_font_size_override("font_size", 12)
	_btn_mgmt_ships.pressed.connect(func() -> void: set_mgmt_subtab(MGMT_SHIPS))
	sub_bar.add_child(_btn_mgmt_ships)

	_mgmt_info_box = VBoxContainer.new()
	_mgmt_info_box.name = "MgmtInfoBox"
	_mgmt_info_box.add_theme_constant_override("separation", 2)
	vb.add_child(_mgmt_info_box)

	_mgmt_ships_box = VBoxContainer.new()
	_mgmt_ships_box.name = "MgmtShipsBox"
	_mgmt_ships_box.add_theme_constant_override("separation", 3)
	_mgmt_ships_box.visible = false
	vb.add_child(_mgmt_ships_box)


func _build_session_2_auto(parent: Node) -> void:
	_btn_config_autoroute = Button.new()
	_btn_config_autoroute.name = "BtnConfigAutoRoute"
	_btn_config_autoroute.text = "設定航線"
	_btn_config_autoroute.custom_minimum_size = Vector2(76.0, 24.0)
	_btn_config_autoroute.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_config_autoroute.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_config_autoroute, [6, 2])
	_btn_config_autoroute.pressed.connect(func() -> void: open_modal_requested.emit("dispatch_autoroute"))

	var vb: VBoxContainer = _make_session_box(parent, "二 · 自動貿易", "bronze_gold", "自", _btn_config_autoroute)

	_auto_route_lbl = Label.new()
	_auto_route_lbl.text = "貿易路線：尚未設定自動路線"
	_auto_route_lbl.add_theme_font_size_override("font_size", 13)
	_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(_auto_route_lbl)

	_auto_chain_lbl = Label.new()
	_auto_chain_lbl.text = ""
	_auto_chain_lbl.visible = false
	_auto_chain_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auto_chain_lbl.add_theme_font_size_override("font_size", 12)
	_auto_chain_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(_auto_chain_lbl)

	var auto_bot_row := HBoxContainer.new()
	auto_bot_row.add_theme_constant_override("separation", 6)
	vb.add_child(auto_bot_row)

	_auto_days_lbl = Label.new()
	_auto_days_lbl.text = "已啟動天數：0 天"
	_auto_days_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_auto_days_lbl.add_theme_font_size_override("font_size", 13)
	_auto_days_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_auto_days_lbl)
	auto_bot_row.add_child(_auto_days_lbl)

	_btn_toggle_autoroute = Button.new()
	_btn_toggle_autoroute.name = "BtnToggleAutoRouteInline"
	_btn_toggle_autoroute.text = "啟用"
	_btn_toggle_autoroute.visible = false
	_btn_toggle_autoroute.custom_minimum_size = Vector2(62.0, 24.0)
	_btn_toggle_autoroute.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_toggle_autoroute.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_toggle_autoroute, [8, 2])
	_btn_toggle_autoroute.pressed.connect(_on_toggle_autoroute_pressed)
	auto_bot_row.add_child(_btn_toggle_autoroute)


func _build_session_3_cargo(parent: Node) -> void:
	var vb: VBoxContainer = _make_session_box(parent, "三 · 船艙現貨", "bronze_gold", "貨")

	_cargo_summary_lbl = Label.new()
	_cargo_summary_lbl.text = "0.0 / 300 格 (0%)"
	_cargo_summary_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_cargo_summary_lbl.add_theme_font_size_override("font_size", 14)
	_cargo_summary_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_cargo_summary_lbl)
	vb.add_child(_cargo_summary_lbl)

	var bar_bg := ColorRect.new()
	bar_bg.custom_minimum_size = Vector2(0.0, CARGO_BAR_HEIGHT)
	bar_bg.color = _assets.color_of("good_slot_bg")
	bar_bg.clip_contents = true
	vb.add_child(bar_bg)

	_cargo_bar_fill = ColorRect.new()
	_cargo_bar_fill.anchor_left = 0.0
	_cargo_bar_fill.anchor_top = 0.0
	_cargo_bar_fill.anchor_bottom = 1.0
	_cargo_bar_fill.anchor_right = 0.0
	_cargo_bar_fill.color = _assets.color_of("hull_green")
	bar_bg.add_child(_cargo_bar_fill)

	_cargo_rows_box = VBoxContainer.new()
	_cargo_rows_box.name = "CargoRowsVBox"
	_cargo_rows_box.add_theme_constant_override("separation", 2)
	vb.add_child(_cargo_rows_box)


func _build_session_4_finance(parent: Node) -> void:
	var vb: VBoxContainer = _make_session_box(parent, "四 · 船隊損益", "vermilion_red", "帳")
	var sub_bar: HBoxContainer = _tb.create_tab_well(vb, 3, 2, 4)

	_btn_fin_total = Button.new()
	_btn_fin_total.name = "BtnFinTotal"
	_btn_fin_total.text = "總財務"
	_btn_fin_total.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_fin_total.custom_minimum_size = Vector2(0.0, 26.0)
	_btn_fin_total.add_theme_font_size_override("font_size", 12)
	_btn_fin_total.pressed.connect(func() -> void: set_finance_subtab(FIN_TOTAL))
	sub_bar.add_child(_btn_fin_total)

	_btn_fin_auto = Button.new()
	_btn_fin_auto.name = "BtnFinAuto"
	_btn_fin_auto.text = "自動貿易"
	_btn_fin_auto.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_fin_auto.custom_minimum_size = Vector2(0.0, 26.0)
	_btn_fin_auto.add_theme_font_size_override("font_size", 12)
	_btn_fin_auto.pressed.connect(func() -> void: set_finance_subtab(FIN_AUTO))
	sub_bar.add_child(_btn_fin_auto)

	_fin_rows_box = VBoxContainer.new()
	_fin_rows_box.name = "FinanceTotalBox"
	_fin_rows_box.add_theme_constant_override("separation", 2)
	vb.add_child(_fin_rows_box)

	_fin_auto_box = VBoxContainer.new()
	_fin_auto_box.name = "FinanceAutoBox"
	_fin_auto_box.add_theme_constant_override("separation", 4)
	_fin_auto_box.visible = false
	vb.add_child(_fin_auto_box)

	var auto_note := Label.new()
	auto_note.text = "尚未啟用自動貿易路線（將於自動航線開放後獨立核算）"
	auto_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	auto_note.add_theme_font_size_override("font_size", 13)
	auto_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_fin_auto_box.add_child(auto_note)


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
	_btn_tab_list.text = "船隊列表 (%d)" % fleets.size()
	_sync_main_tabs()
	if _active_tab == TAB_LIST:
		_render_list_page(fleets)
	else:
		_render_status_page()


func _sync_main_tabs() -> void:
	if _last_main_tab_styled != _active_tab:
		_last_main_tab_styled = _active_tab
		if _active_tab == TAB_LIST:
			_tb.style_active_subtab(_btn_tab_list, [10, 4])
			_tb.style_inactive_subtab(_btn_tab_status, [10, 4])
		else:
			_tb.style_inactive_subtab(_btn_tab_list, [10, 4])
			_tb.style_active_subtab(_btn_tab_status, [10, 4])
	_page_list.visible = (_active_tab == TAB_LIST)
	_page_status.visible = (_active_tab == TAB_STATUS)


func _hull_color_for_zone(zone: String) -> Color:
	if zone == "green":
		return _assets.color_of("hull_green")
	if zone == "amber":
		return _assets.color_of("hull_amber")
	return _assets.color_of("hull_red")


func _anchor_pct_from_bigfrac(bf: Array) -> float:
	if bf.size() < 2 or _session == null:
		return 0.0
	var pct_str: String = _session.format_frac_decimal(bf, 3)
	if not pct_str.is_valid_float():
		return 0.0
	return clampf(pct_str.to_float(), 0.0, 1.0)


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
		for pair_v in [
			[_btn_filter_all, FILTER_ALL],
			[_btn_filter_sailing, FILTER_SAILING],
			[_btn_filter_docked, FILTER_DOCKED],
		]:
			var b: Button = (pair_v as Array)[0]
			var fk: String = String((pair_v as Array)[1])
			if _list_filter == fk:
				_tb.style_compact_active_subtab(b, [6, 2])
			else:
				_tb.style_compact_inactive_subtab(b, [6, 2])

	if new_l_keys.is_empty():
		if not _list_card_keys.is_empty() or _list_cards_box.get_child_count() > 0:
			_clear_children(_list_cards_box)
			_list_card_caches.clear()
			_list_card_keys = []
		return

	if new_l_keys != _list_card_keys or _list_card_caches.is_empty():
		_clear_children(_list_cards_box)
		_list_card_caches.clear()
		_list_card_keys = new_l_keys.duplicate()
		for card_v in visible_cards:
			_add_fleet_card(card_v as Dictionary)

	for card_v2 in visible_cards:
		_update_fleet_card(card_v2 as Dictionary)


func _seal_tone_for_key(seal_glyph: String) -> String:
	if seal_glyph == "航":
		return "bronze"
	if seal_glyph == "戰":
		return "vermilion"
	if seal_glyph == "自":
		return "jade"
	return "ebony"


func _badge_color_on_ebony(seal_glyph: String) -> Color:
	if seal_glyph == "航":
		return Color(0.965, 0.890, 0.729)
	if seal_glyph == "戰":
		return Color(0.980, 0.580, 0.520)
	if seal_glyph == "自":
		return Color(0.620, 0.890, 0.680)
	return Color(0.851, 0.780, 0.659)


func _add_fleet_card(card_d: Dictionary) -> void:
	var fid: String = String(card_d["fleet_id"])
	var is_sel: bool = (fid == _selected_fleet_id)
	var badge: Dictionary = card_d["badge"]
	var seal_s: String = String(badge.get("seal", "泊"))

	var card := PanelContainer.new()
	card.name = "FleetCard_" + fid
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, is_sel, 8, 7))
	_list_cards_box.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 5)
	card.add_child(vb)

	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 5)
	vb.add_child(row1)

	var btn_pick := Button.new()
	btn_pick.name = "BtnSelect_" + fid
	btn_pick.text = String(card_d["display_name"])
	btn_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_pick.custom_minimum_size = Vector2(0.0, 28.0)
	btn_pick.add_theme_font_override("font", _tb.bold_font())
	btn_pick.add_theme_font_size_override("font_size", 14)
	if is_sel:
		_tb.style_compact_active_subtab(btn_pick, [8, 2])
	else:
		_tb.style_compact_secondary_button(btn_pick, [8, 2])
	btn_pick.pressed.connect(func() -> void: call_deferred("select_fleet", fid, true))
	row1.add_child(btn_pick)

	var seal_slot := HBoxContainer.new()
	seal_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row1.add_child(seal_slot)
	seal_slot.add_child(_tb.make_seal_stamp(seal_s, _seal_tone_for_key(seal_s), 18))

	var badge_lbl := Label.new()
	badge_lbl.add_theme_font_override("font", _tb.bold_font())
	badge_lbl.add_theme_font_size_override("font_size", 12)
	row1.add_child(badge_lbl)

	var loc_lbl := Label.new()
	loc_lbl.add_theme_font_size_override("font_size", 12)
	loc_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(loc_lbl)
	vb.add_child(loc_lbl)

	var grid := GridContainer.new()
	grid.columns = 4
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 4)
	vb.add_child(grid)

	var m_vals: Array = []
	for k_txt in ["船數", "耐久", "貨倉", "水手"]:
		var cell_vb := VBoxContainer.new()
		cell_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell_vb.add_theme_constant_override("separation", 1)
		grid.add_child(cell_vb)
		var kl := Label.new()
		kl.text = String(k_txt)
		kl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		kl.add_theme_font_size_override("font_size", 11)
		kl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		cell_vb.add_child(kl)
		var vl := Label.new()
		vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		vl.add_theme_font_size_override("font_size", 12)
		vl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_bold_numeric_font(vl)
		cell_vb.add_child(vl)
		m_vals.append(vl)

	var hbar_bg := ColorRect.new()
	hbar_bg.custom_minimum_size = Vector2(0.0, HULL_BAR_HEIGHT)
	hbar_bg.color = _assets.color_of("good_slot_bg")
	vb.add_child(hbar_bg)

	var hbar_fill := ColorRect.new()
	hbar_fill.anchor_left = 0.0
	hbar_fill.anchor_top = 0.0
	hbar_fill.anchor_bottom = 1.0
	hbar_bg.add_child(hbar_fill)

	_list_card_caches[fid] = {
		"card": card,
		"btn_pick": btn_pick,
		"seal_slot": seal_slot,
		"badge_lbl": badge_lbl,
		"loc_lbl": loc_lbl,
		"m_vals": m_vals,
		"hbar_fill": hbar_fill,
		"last_sel": is_sel,
		"last_seal": seal_s,
	}


func _update_fleet_card(card_d: Dictionary) -> void:
	var fid: String = String(card_d["fleet_id"])
	var cc: Dictionary = _list_card_caches[fid]
	var is_sel: bool = (fid == _selected_fleet_id)
	var badge: Dictionary = card_d["badge"]
	var seal_s: String = String(badge.get("seal", "泊"))
	var zone: String = String(card_d["hull_zone"])

	if bool(cc["last_sel"]) != is_sel:
		cc["last_sel"] = is_sel
		(cc["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, is_sel, 8, 7))
		var bp: Button = cc["btn_pick"]
		if is_sel:
			_tb.style_compact_active_subtab(bp, [8, 2])
		else:
			_tb.style_compact_secondary_button(bp, [8, 2])

	(cc["btn_pick"] as Button).text = String(card_d["display_name"])
	if String(cc["last_seal"]) != seal_s:
		cc["last_seal"] = seal_s
		var ss: HBoxContainer = cc["seal_slot"]
		_clear_children(ss)
		ss.add_child(_tb.make_seal_stamp(seal_s, _seal_tone_for_key(seal_s), 18))

	var bl: Label = cc["badge_lbl"]
	bl.text = String(badge["label"])
	bl.add_theme_color_override("font_color", _assets.color_of(String(badge["color_key"])))
	(cc["loc_lbl"] as Label).text = String(card_d["location_text"])

	var mv: Array = cc["m_vals"]
	(mv[0] as Label).text = "%d 艘" % int(card_d["ship_count"])
	(mv[1] as Label).text = String(card_d["hull_pct_text"])
	(mv[2] as Label).text = String(card_d["cargo_fill_text"])
	(mv[3] as Label).text = "%d/%d" % [int(card_d["cur_crew"]), int(card_d["max_crew"])]

	var hf: ColorRect = cc["hbar_fill"]
	hf.anchor_right = _anchor_pct_from_bigfrac(card_d["hull_bf"])
	hf.color = _hull_color_for_zone(zone)


func _render_status_page() -> void:
	var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(_selected_fleet_id)
	if fl == null:
		return
	var detail: Dictionary = _session.build_fleet_status_detail(fl)
	if detail.is_empty():
		return
	var card_d: Dictionary = detail["card"]
	var badge: Dictionary = card_d["badge"]
	var seal_s: String = String(badge.get("seal", "泊"))

	_status_header_name.text = String(card_d["display_name"])
	if _last_header_seal != seal_s or _status_seal_holder.get_child_count() == 0:
		_last_header_seal = seal_s
		_clear_children(_status_seal_holder)
		_status_seal_holder.add_child(_tb.make_seal_stamp(seal_s, _seal_tone_for_key(seal_s), 18))
	_status_header_badge.text = String(badge["label"])
	_status_header_badge.add_theme_color_override("font_color", _badge_color_on_ebony(seal_s))
	_status_header_loc.text = String(card_d["location_text"])

	_render_session_1_mgmt(detail)
	_render_session_2_auto(detail)
	_render_session_3_cargo(detail, card_d)
	_render_session_4_finance(detail)


func _make_kv_row_ref(parent: Node, row_idx: int, k_txt: String, v_txt: String, row_name: String = "", highlight: bool = false, v_color: Variant = null) -> Label:
	var panel := PanelContainer.new()
	if not row_name.is_empty():
		panel.name = row_name
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(row_idx, highlight, 6, 4))
	parent.add_child(panel)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	panel.add_child(hb)

	var kl := Label.new()
	kl.text = k_txt
	kl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	kl.add_theme_font_size_override("font_size", 12)
	if highlight:
		kl.add_theme_font_override("font", _tb.bold_font())
	kl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	hb.add_child(kl)

	var vl := Label.new()
	vl.text = v_txt
	vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	vl.add_theme_font_size_override("font_size", 12)
	if highlight:
		_tb.apply_bold_numeric_font(vl)
	else:
		_tb.apply_numeric_font(vl)
	if v_color is Color:
		vl.add_theme_color_override("font_color", v_color as Color)
	else:
		vl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	hb.add_child(vl)
	return vl


func _make_kv_row(parent: Node, row_idx: int, k_txt: String, v_txt: String, row_name: String = "", highlight: bool = false, v_color: Variant = null) -> HBoxContainer:
	var vl: Label = _make_kv_row_ref(parent, row_idx, k_txt, v_txt, row_name, highlight, v_color)
	return vl.get_parent() as HBoxContainer


func _ensure_mgmt_info_built() -> void:
	if _mgmt_info_built:
		return
	_mgmt_info_built = true
	_clear_children(_mgmt_info_box)

	var hull_panel := PanelContainer.new()
	hull_panel.name = "RowOverallHull"
	hull_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hull_panel.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, false, 6, 4))
	_mgmt_info_box.add_child(hull_panel)

	var hull_hb := HBoxContainer.new()
	hull_hb.add_theme_constant_override("separation", 4)
	hull_panel.add_child(hull_hb)

	var h_kl := Label.new()
	h_kl.text = "整體耐久度"
	h_kl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h_kl.add_theme_font_size_override("font_size", 12)
	h_kl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	hull_hb.add_child(h_kl)

	_mgmt_hull_vl = Label.new()
	_mgmt_hull_vl.add_theme_font_size_override("font_size", 12)
	_tb.apply_bold_numeric_font(_mgmt_hull_vl)
	hull_hb.add_child(_mgmt_hull_vl)

	_btn_repair_inline = Button.new()
	_btn_repair_inline.name = "BtnInlineRepair"
	_btn_repair_inline.custom_minimum_size = Vector2(92.0, 26.0)
	_btn_repair_inline.add_theme_font_size_override("font_size", 11)
	_tb.apply_numeric_font(_btn_repair_inline)
	_btn_repair_inline.pressed.connect(func() -> void: call_deferred("execute_repair_action"))
	hull_hb.add_child(_btn_repair_inline)

	_mgmt_kv_vals["cargo"] = _make_kv_row_ref(_mgmt_info_box, 1, "貨倉容積", "")
	_mgmt_kv_vals["crew"] = _make_kv_row_ref(_mgmt_info_box, 2, "水手編制", "")
	_mgmt_kv_vals["cannons"] = _make_kv_row_ref(_mgmt_info_box, 3, "平均 / 總火炮", "")
	_mgmt_kv_vals["speed"] = _make_kv_row_ref(_mgmt_info_box, 4, "船隊速度", "")
	_mgmt_kv_vals["deterrence"] = _make_kv_row_ref(_mgmt_info_box, 5, "船隊震懾", "")
	_mgmt_kv_vals["captain"] = _make_kv_row_ref(_mgmt_info_box, 6, "統領船長", "", "", false, _assets.color_of("secondary_ink"))


func _render_session_1_mgmt(detail: Dictionary) -> void:
	var ships_arr: Array = detail["ship_rows"]
	_btn_mgmt_ships.text = "艦船 (%d)" % ships_arr.size()
	if _last_mgmt_tab_styled != _mgmt_subtab:
		_last_mgmt_tab_styled = _mgmt_subtab
		if _mgmt_subtab == MGMT_INFO:
			_tb.style_compact_active_subtab(_btn_mgmt_info, [6, 2])
			_tb.style_compact_inactive_subtab(_btn_mgmt_ships, [6, 2])
		else:
			_tb.style_compact_inactive_subtab(_btn_mgmt_info, [6, 2])
			_tb.style_compact_active_subtab(_btn_mgmt_ships, [6, 2])
	_mgmt_info_box.visible = (_mgmt_subtab == MGMT_INFO)
	_mgmt_ships_box.visible = (_mgmt_subtab == MGMT_SHIPS)

	_ensure_mgmt_info_built()

	var card_d: Dictionary = detail["card"]
	_selected_fleet_port_id = String(card_d.get("current_port_id", ""))
	if _btn_open_shipyard != null:
		var is_docked: bool = (String(card_d.get("status", "")) == Fleet.STATUS_DOCKED and not _selected_fleet_port_id.is_empty())
		_btn_open_shipyard.visible = is_docked
		_btn_open_shipyard.disabled = not is_docked
	var r_spec: Dictionary = detail["repair_spec"]
	_last_repair_spec = r_spec.duplicate(true)

	_mgmt_hull_vl.text = String(card_d["hull_pct_text"])
	_mgmt_hull_vl.add_theme_color_override("font_color", _hull_color_for_zone(String(card_d["hull_zone"])))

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
			sp.name = "SidebarShipRow_%s" % sid
			sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(idx, false, 6, 4))
			_mgmt_ships_box.add_child(sp)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 6)
			sp.add_child(shb)

			var icon := TextureRect.new()
			icon.texture = _assets.get_ship_texture(String(sr["ship_type_id"]))
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Vector2(SHIP_ICON_SIZE, SHIP_ICON_SIZE)
			icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			shb.add_child(icon)

			var info_vb := VBoxContainer.new()
			info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			info_vb.add_theme_constant_override("separation", 1)
			shb.add_child(info_vb)

			var nm_lbl := Label.new()
			nm_lbl.add_theme_font_size_override("font_size", 12)
			nm_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_numeric_font(nm_lbl)
			info_vb.add_child(nm_lbl)

			var stat_lbl := Label.new()
			stat_lbl.add_theme_font_size_override("font_size", 11)
			stat_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(stat_lbl)
			info_vb.add_child(stat_lbl)
			_mgmt_ship_caches[sid] = {"nm_lbl": nm_lbl, "stat_lbl": stat_lbl}

	for sr_v2 in ships_arr:
		var sr2: Dictionary = sr_v2
		var sid2: String = String(sr2["ship_id"])
		var sc: Dictionary = _mgmt_ship_caches[sid2]
		(sc["nm_lbl"] as Label).text = "%s · %s (%s)" % [String(sr2["type_name_zh"]), sid2, String(sr2["hull_pct_text"])]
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
		_auto_route_lbl.text = "貿易路線：%s（%s）" % [String(detail["auto_route_name"]), st_txt]
		_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green") if ar_en else _assets.color_of("charcoal_ink"))
		_auto_chain_lbl.text = "站序：%s" % String(detail.get("auto_route_chain_text", "—"))
		_auto_chain_lbl.visible = true
		_auto_days_lbl.text = "目標：%s · 已啟動 %d 天" % [
			String(detail.get("auto_route_target_text", "—")),
			int(detail["auto_active_days"]),
		]
		_btn_toggle_autoroute.text = "暫停" if ar_en else "啟用"
		_btn_toggle_autoroute.visible = true
	else:
		_auto_route_lbl.text = "貿易路線：%s" % String(detail["auto_route_name"])
		_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_auto_chain_lbl.visible = false
		_auto_days_lbl.text = "已啟動天數：0 天"
		_btn_toggle_autoroute.visible = false


func _render_session_3_cargo(detail: Dictionary, card_d: Dictionary) -> void:
	_cargo_summary_lbl.text = "%s / %s 格 (%s)" % [
		String(detail["cargo_used_text"]),
		String(detail["cargo_cap_text"]),
		String(card_d["cargo_fill_text"]),
	]
	_cargo_bar_fill.anchor_right = _anchor_pct_from_bigfrac(card_d["cargo_fill_bf"])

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
			p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(idx, false, 4, 3))
			_cargo_rows_box.add_child(p)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 5)
			p.add_child(hb)

			var slot := PanelContainer.new()
			_tb.style_good_icon_slot(slot, 2)
			hb.add_child(slot)

			var icon := TextureRect.new()
			icon.texture = _assets.get_good_texture(gid)
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Vector2(GOOD_ICON_SIZE, GOOD_ICON_SIZE)
			slot.add_child(icon)

			var btn_g := Button.new()
			btn_g.flat = true
			btn_g.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_g.alignment = HORIZONTAL_ALIGNMENT_LEFT
			btn_g.add_theme_font_size_override("font_size", 12)
			btn_g.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			btn_g.pressed.connect(func() -> void: good_focused.emit(gid))
			hb.add_child(btn_g)

			var cost_lbl := Label.new()
			cost_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			cost_lbl.add_theme_font_size_override("font_size", 11)
			cost_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(cost_lbl)
			hb.add_child(cost_lbl)

			var qty_lbl := Label.new()
			qty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			qty_lbl.custom_minimum_size = Vector2(48.0, 0.0)
			qty_lbl.add_theme_font_size_override("font_size", 12)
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
		if _fin_subtab == FIN_TOTAL:
			_tb.style_compact_active_subtab(_btn_fin_total, [6, 2])
			_tb.style_compact_inactive_subtab(_btn_fin_auto, [6, 2])
		else:
			_tb.style_compact_inactive_subtab(_btn_fin_total, [6, 2])
			_tb.style_compact_active_subtab(_btn_fin_auto, [6, 2])
	_fin_rows_box.visible = (_fin_subtab == FIN_TOTAL)
	_fin_auto_box.visible = (_fin_subtab == FIN_AUTO)
	_render_finance_auto_box(detail)

	if _fin_kv_vals.is_empty():
		_clear_children(_fin_rows_box)
		_fin_kv_vals["rev"] = _make_kv_row_ref(_fin_rows_box, 0, "累計貿易營收", "", "RowRevenue")
		_fin_kv_vals["cogs"] = _make_kv_row_ref(_fin_rows_box, 1, "- 貨物成本 (COGS)", "", "RowCogs")
		_fin_kv_vals["gp"] = _make_kv_row_ref(_fin_rows_box, 2, "貿易毛利", "", "RowGrossProfit")
		_fin_kv_vals["opex"] = _make_kv_row_ref(_fin_rows_box, 3, "- 營運費用 (OpEx)", "", "RowOpex")
		_fin_kv_vals["np"] = _make_kv_row_ref(_fin_rows_box, 4, "船隊累計淨利", "", "RowNetProfit", true)
		_fin_kv_vals["crew"] = _make_kv_row_ref(_fin_rows_box, 5, "水手日薪支出", "", "RowCrewDailyWage", false, _assets.color_of("secondary_ink"))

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
	np_l.text = "%s 兩 (%s)" % [_session.format_signed_money_raw(np_raw, MONEY_DECIMALS), nm_txt]
	np_l.add_theme_color_override("font_color", np_col)
	(_fin_kv_vals["crew"] as Label).text = String(detail["crew_daily_wage_text"])


func _render_finance_auto_box(detail: Dictionary) -> void:
	if _fin_auto_cache.is_empty():
		_clear_children(_fin_auto_box)
		var empty_box := VBoxContainer.new()
		empty_box.add_theme_constant_override("separation", 4)
		_fin_auto_box.add_child(empty_box)

		var empty_note := Label.new()
		empty_note.text = "尚未啟用自動貿易路線"
		empty_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty_note.add_theme_font_size_override("font_size", 13)
		empty_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		empty_box.add_child(empty_note)

		var sub_note := Label.new()
		sub_note.text = "自動航線收支會即時併入本船隊總損益帳冊"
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
		acct_note.text = "自動航線收支已即時併入本船隊總損益帳冊（請於「總帳」查閱累計營收與淨利）"
		acct_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		acct_note.add_theme_font_size_override("font_size", 12)
		acct_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		active_box.add_child(acct_note)

		var no_log := Label.new()
		no_log.text = "尚無近期執行紀錄"
		no_log.add_theme_font_size_override("font_size", 11)
		no_log.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		active_box.add_child(no_log)

		var l_rows: Array = []
		for _i in range(6):
			var l_row := Label.new()
			l_row.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			l_row.add_theme_font_size_override("font_size", 11)
			_tb.apply_numeric_font(l_row)
			l_row.visible = false
			active_box.add_child(l_row)
			l_rows.append(l_row)

		_fin_auto_cache = {
			"empty_box": empty_box,
			"active_box": active_box,
			"st_lbl": st_lbl,
			"no_log": no_log,
			"l_rows": l_rows,
		}

	var has_ar: bool = bool(detail.get("auto_route_configured", false))
	(_fin_auto_cache["empty_box"] as VBoxContainer).visible = not has_ar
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
	var msg: String = "%s 進塢維修已啟動" % _selected_fleet_id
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
