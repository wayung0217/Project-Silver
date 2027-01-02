extends PanelContainer
## G8D 右側常駐船隊立櫃專欄（x=1560, y=64, w=360，採 UI_Panel_Sidebar_Fleet 窄邊竹紙立櫃框）：
## 1. 2A 自適應收束高度＋上限細捲軸（全垂直 ScrollContainer 預留 14px 獨立右側捲軸軌道）；
## 2. 全面汰換圓珠量表，改裝專物專用 UIPhysicalBar（堅木耐久／貨艙木箱純整數格數）；
## 3. 艦船明細改採 2×2 結構化規格微卡、船隊損益改裝正規縱向 UIIncomeStatement、清零重複資訊與 ×N/(.0)；
## 4. 嚴格保留 M7-3 跨 Tick 控制項原地池化更新（get_instance_id() 零變動）與 RowNetProfit < RowCrewDailyWage 契約。

signal selected_fleet_changed(fleet_id: String)
signal open_modal_requested(modal_id: String)
signal open_shipyard_requested(port_id: String, fleet_id: String)
signal open_auto_route_requested(fleet_id: String)
signal good_focused(good_id: String)
signal open_naval_combat_requested(battle_id: String)
signal world_state_mutated(status_msg: String)

const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UIIncomeStatement = preload("res://ui/components/ui_income_statement.gd")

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
const BOTTOM_SAFE_MARGIN_PX: float = 10.0
const MIN_SIDEBAR_HEIGHT_PX: float = 340.0
const LIST_CHROME_HEIGHT_PX: float = 228.0
const LIST_EMPTY_BODY_HEIGHT_PX: float = 100.0
const LIST_CARD_EST_HEIGHT_PX: float = 164.0
## 艦列卡水手／軍械統計圖示邊長（px）。
const LIST_STAT_ICON_PX: int = 18
const LIST_CARD_SEP_PX: float = 8.0
const STATUS_EST_HEIGHT_PX: float = 1006.0
const SHIP_ICON_SIZE: int = 28
const GOOD_ICON_SIZE: int = 20
const FLEET_STATE_ICON_PX: int = 22
const SCROLL_GUTTER_PX: int = 14
## 自動航線連續空圈警告預設門檻（單位：圈；來源：待 session.empty_loop_warn_threshold() 回傳覆寫）。
const DEFAULT_EMPTY_LOOP_WARN_THRESHOLD: int = 2
const PAUSED_BANNER_TINT := Color(0.92, 0.36, 0.30, 1.0)
const AMBER_WARN_BG_TINT := Color(1.03, 0.92, 0.72, 1.0)
const PAUSED_BANNER_INK := Color("#FFF6E8")
const AMBER_WARN_INK := Color("#4A2B09")
const CARGO_WARN_INK := Color("#6E3E07")

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _active_tab: int = TAB_LIST
var _list_filter: String = FILTER_ALL
var _selected_fleet_id: String = ""
var _selected_fleet_port_id: String = ""
var _mgmt_subtab: int = MGMT_INFO
var _fin_subtab: int = FIN_TOTAL
var _fin_details_expanded: bool = false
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
var _list_card_pool: Array = []
var _list_empty_card: PanelContainer = null
var _last_list_sig: String = ""
var _last_status_sig: String = ""

var _page_status: VBoxContainer = null
var _status_plaque: UIPlaqueHeader = null
var _status_scroll: ScrollContainer = null
var _btn_back_to_list: Button = null
var _btn_rename_fleet: Button = null
var _edit_rename_fleet: LineEdit = null
var _renaming_fleet_id: String = ""

var _btn_mgmt_info: Button = null
var _btn_mgmt_ships: Button = null
var _mgmt_info_box: VBoxContainer = null
var _mgmt_info_built: bool = false
var _mgmt_hull_bar: UIPhysicalBar = null
var _mgmt_cargo_bar: UIPhysicalBar = null
var _mgmt_kv_vals: Dictionary = {}
var _last_repair_style_sig: String = ""
var _mgmt_ships_box: VBoxContainer = null
var _mgmt_ship_keys: Array = []
var _mgmt_ship_caches: Dictionary = {}
var _mgmt_ship_pool: Array = []
var _btn_repair_inline: Button = null
var _btn_open_shipyard: Button = null
var _status_queue_row: PanelContainer = null
var _status_queue_lbl: Label = null
var _btn_status_cancel_queue: Button = null

var _auto_route_lbl: Label = null
var _auto_chain_lbl: Label = null
var _auto_days_lbl: Label = null
var _auto_paused_bar: PanelContainer = null
var _auto_paused_lbl: Label = null
var _auto_diagnose_btn: Button = null
var _auto_empty_warn_bar: PanelContainer = null
var _auto_empty_warn_lbl: Label = null
var _auto_cargo_warn_lbl: Label = null
var _btn_config_autoroute: Button = null
var _btn_toggle_autoroute: Button = null

var _cargo_rows_box: VBoxContainer = null
var _cargo_keys: Array = []
var _cargo_caches: Dictionary = {}
var _cargo_pool: Array = []
var _cargo_empty_card: PanelContainer = null

var _btn_toggle_fin_details: Button = null
var _btn_fin_total: Button = null
var _btn_fin_auto: Button = null
var _fin_rows_box: UIIncomeStatement = null
var _fin_auto_box: VBoxContainer = null
var _fin_auto_cache: Dictionary = {}

var _card_sb_normal: StyleBoxTexture = null
var _card_sb_selected: StyleBoxTexture = null
var _card_sb_paused: StyleBoxTexture = null
var _card_sb_amber_warn: StyleBoxTexture = null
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
	_card_sb_normal.content_margin_top = 6.0
	_card_sb_normal.content_margin_right = 10.0
	_card_sb_normal.content_margin_bottom = 6.0

	_card_sb_selected = _card_sb_normal.duplicate() as StyleBoxTexture
	_card_sb_selected.modulate_color = Color(1.03, 0.99, 0.90, 1.0)

	_card_sb_paused = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [8, 8, 5, 5], PAUSED_BANNER_TINT, "compact")
	_card_sb_amber_warn = _tb.make_recessed_card_stylebox(8, 5, AMBER_WARN_BG_TINT)

	_subtab_act_sb = _assets.build_configured_stylebox(TAB_ACTIVE_KEY, [4, 4, 4, 4], Color(0.92, 0.90, 0.86, 1.0))
	_subtab_act_hov = _assets.build_configured_stylebox(TAB_ACTIVE_KEY, [4, 4, 4, 4], Color(1.0, 0.98, 0.94, 1.0))
	_subtab_inact_sb = _assets.build_configured_stylebox(TAB_INACTIVE_KEY, [4, 4, 4, 4], Color(1.0, 1.0, 1.0, 1.0))
	_subtab_inact_hov = _assets.build_configured_stylebox(TAB_INACTIVE_KEY, [4, 4, 4, 4], Color(1.12, 1.10, 1.05, 1.0))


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

	# 頂部緊湊烏木牌匾（移除重複副標，退居次焦點）
	var top_plaque := UIPlaqueHeader.new()
	top_plaque.name = "SidebarTopPlaque"
	top_plaque.setup(_assets, _tb, "船隊總覽", "", false, true)
	root_vb.add_child(top_plaque)

	# 主分頁列（UITabBar subordinate 次焦點青銅牌／胡桃木槽，統一全形括號）
	_main_tabs = UITabBar.new()
	_main_tabs.name = "SidebarMainTabs"
	_main_tabs.setup(
		_assets,
		_tb,
		[
			{"id": "list", "label": "列表（0）"},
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

	_btn_filter_all = _make_subtab_button("BtnFilterAll", "全部（0）", func() -> void: set_list_filter(FILTER_ALL))
	_btn_filter_sailing = _make_subtab_button("BtnFilterSailing", "在航（0）", func() -> void: set_list_filter(FILTER_SAILING))
	_btn_filter_docked = _make_subtab_button("BtnFilterDocked", "停泊（0）", func() -> void: set_list_filter(FILTER_DOCKED))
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
	_tb.wrap_scroll_content(_list_scroll, _list_cards_box, SCROLL_GUTTER_PX)


func _build_status_page(parent: Control) -> void:
	_page_status = VBoxContainer.new()
	_page_status.name = "PageFleetStatus"
	_page_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_page_status.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_status.add_theme_constant_override("separation", 8)
	_page_status.visible = false
	parent.add_child(_page_status)

	# 船隊名牌木匾（內置狀態專屬圖示與返回列表按鈕）
	_status_plaque = UIPlaqueHeader.new()
	_status_plaque.name = "StatusFleetPlaque"
	_status_plaque.setup(_assets, _tb, "第一船隊", "香港", false, true)
	_page_status.add_child(_status_plaque)

	var hrow: HBoxContainer = _status_plaque.get_header_row()
	if hrow != null:
		_btn_rename_fleet = Button.new()
		_btn_rename_fleet.name = "BtnRenameFleet"
		_btn_rename_fleet.text = "題名"
		_btn_rename_fleet.tooltip_text = "為此船隊自訂名稱（上限 10 字，留空可恢復預設番號）"
		_btn_rename_fleet.custom_minimum_size = Vector2(52.0, 28.0)
		_btn_rename_fleet.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_btn_rename_fleet.focus_mode = Control.FOCUS_NONE
		_btn_rename_fleet.add_theme_font_size_override("font_size", 14)
		_tb.style_compact_secondary_button(_btn_rename_fleet, [6, 2])
		UIMotion.attach_button_feedback(_btn_rename_fleet)
		_btn_rename_fleet.pressed.connect(_begin_fleet_rename)
		hrow.add_child(_btn_rename_fleet)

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

	_edit_rename_fleet = LineEdit.new()
	_edit_rename_fleet.name = "EditRenameFleet"
	_edit_rename_fleet.visible = false
	_edit_rename_fleet.max_length = GameSession.FLEET_CUSTOM_NAME_MAX_CHARS
	_edit_rename_fleet.placeholder_text = "輸入船隊名（上限 10 字，留空還原）"
	_edit_rename_fleet.custom_minimum_size = Vector2(0.0, 32.0)
	_edit_rename_fleet.add_theme_font_size_override("font_size", 14)
	_edit_rename_fleet.add_theme_stylebox_override("normal", _tb.make_recessed_card_stylebox(8, 4))
	_edit_rename_fleet.add_theme_stylebox_override("focus", _tb.make_recessed_card_stylebox(8, 4))
	_edit_rename_fleet.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_edit_rename_fleet.text_submitted.connect(func(_t: String) -> void: _commit_fleet_rename())
	_edit_rename_fleet.focus_exited.connect(func() -> void:
		if not _renaming_fleet_id.is_empty():
			_commit_fleet_rename())
	_edit_rename_fleet.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventKey and (ev as InputEventKey).pressed:
			var kc: Key = (ev as InputEventKey).keycode
			if kc == KEY_ESCAPE:
				_cancel_fleet_rename()
				_edit_rename_fleet.accept_event()
			elif kc == KEY_QUOTELEFT:
				_edit_rename_fleet.accept_event())
	_page_status.add_child(_edit_rename_fleet)

	_status_scroll = ScrollContainer.new()
	_status_scroll.name = "StatusSessionsScroll"
	_status_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_status_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_status.add_child(_status_scroll)

	var sessions_vb := VBoxContainer.new()
	sessions_vb.name = "SessionsVBox"
	sessions_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sessions_vb.add_theme_constant_override("separation", 4)
	_tb.wrap_scroll_content(_status_scroll, sessions_vb, SCROLL_GUTTER_PX)

	_build_session_1_mgmt(sessions_vb)
	_build_session_2_auto(sessions_vb)
	_build_session_3_cargo(sessions_vb)
	_build_session_4_finance(sessions_vb)


func _make_session_box(parent: Node, title_txt: String, accent_key: String, trailing_ctrl: Control = null) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 4)
	parent.add_child(vb)

	var div := UIInkDivider.new()
	div.setup(_assets, 4, 1)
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
	_btn_open_shipyard.custom_minimum_size = Vector2(72.0, 28.0)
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
	_btn_mgmt_ships = _make_subtab_button("BtnMgmtShips", "艦船（0）", func() -> void: set_mgmt_subtab(MGMT_SHIPS))
	sub_bar.add_child(_btn_mgmt_info)
	sub_bar.add_child(_btn_mgmt_ships)

	_mgmt_info_box = VBoxContainer.new()
	_mgmt_info_box.name = "MgmtInfoBox"
	_mgmt_info_box.add_theme_constant_override("separation", 5)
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
	_btn_config_autoroute.custom_minimum_size = Vector2(84.0, 28.0)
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

	_auto_paused_bar = PanelContainer.new()
	_auto_paused_bar.name = "StatusAutoPausedBar"
	_auto_paused_bar.visible = false
	_auto_paused_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_auto_paused_bar.add_theme_stylebox_override("panel", _card_sb_paused)
	cvb.add_child(_auto_paused_bar)
	var ap_hb := HBoxContainer.new()
	ap_hb.add_theme_constant_override("separation", 6)
	ap_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	_auto_paused_bar.add_child(ap_hb)
	_auto_paused_lbl = Label.new()
	_auto_paused_lbl.name = "StatusAutoPausedLabel"
	_auto_paused_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_auto_paused_lbl.clip_text = true
	_auto_paused_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_auto_paused_lbl.add_theme_font_override("font", _tb.bold_font())
	_auto_paused_lbl.add_theme_font_size_override("font_size", 12)
	_auto_paused_lbl.add_theme_color_override("font_color", PAUSED_BANNER_INK)
	ap_hb.add_child(_auto_paused_lbl)
	_auto_diagnose_btn = Button.new()
	_auto_diagnose_btn.name = "BtnDiagnoseAutoRouteStatus"
	_auto_diagnose_btn.text = "診斷改線"
	_auto_diagnose_btn.custom_minimum_size = Vector2(96.0, 26.0)
	_auto_diagnose_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
	_auto_diagnose_btn.focus_mode = Control.FOCUS_NONE
	_auto_diagnose_btn.add_theme_font_override("font", _tb.bold_font())
	_auto_diagnose_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_auto_diagnose_btn, [8, 2])
	UIMotion.attach_button_feedback(_auto_diagnose_btn)
	_auto_diagnose_btn.pressed.connect(func() -> void: _on_diagnose_autoroute_pressed(_selected_fleet_id))
	ap_hb.add_child(_auto_diagnose_btn)

	_auto_empty_warn_bar = PanelContainer.new()
	_auto_empty_warn_bar.name = "StatusAutoEmptyWarnBar"
	_auto_empty_warn_bar.visible = false
	_auto_empty_warn_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_auto_empty_warn_bar.mouse_filter = Control.MOUSE_FILTER_STOP
	_auto_empty_warn_bar.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_auto_empty_warn_bar.add_theme_stylebox_override("panel", _card_sb_amber_warn)
	_auto_empty_warn_bar.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT and (ev as InputEventMouseButton).pressed:
			if not _selected_fleet_id.is_empty():
				_auto_empty_warn_bar.accept_event()
				call_deferred("_on_empty_warn_clicked", _selected_fleet_id))
	cvb.add_child(_auto_empty_warn_bar)
	_auto_empty_warn_lbl = Label.new()
	_auto_empty_warn_lbl.name = "StatusAutoEmptyWarnLabel"
	_auto_empty_warn_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auto_empty_warn_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_auto_empty_warn_lbl.add_theme_font_override("font", _tb.bold_font())
	_auto_empty_warn_lbl.add_theme_font_size_override("font_size", 14)
	_auto_empty_warn_lbl.add_theme_color_override("font_color", AMBER_WARN_INK)
	_auto_empty_warn_bar.add_child(_auto_empty_warn_lbl)

	_auto_cargo_warn_lbl = Label.new()
	_auto_cargo_warn_lbl.name = "StatusAutoCargoWarnLabel"
	_auto_cargo_warn_lbl.visible = false
	_auto_cargo_warn_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auto_cargo_warn_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_auto_cargo_warn_lbl.add_theme_font_override("font", _tb.bold_font())
	_auto_cargo_warn_lbl.add_theme_font_size_override("font_size", 12)
	_auto_cargo_warn_lbl.add_theme_color_override("font_color", CARGO_WARN_INK)
	cvb.add_child(_auto_cargo_warn_lbl)

	var auto_bot_row := HBoxContainer.new()
	auto_bot_row.add_theme_constant_override("separation", 6)
	cvb.add_child(auto_bot_row)

	_auto_days_lbl = Label.new()
	_auto_days_lbl.text = "運行天數：0 天"
	_auto_days_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_auto_days_lbl.add_theme_font_size_override("font_size", 12)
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
	# 依減法鐵律：移除與「概況」重複的艙容條與摘要文字，僅呈現在艙現貨清單
	var vb: VBoxContainer = _make_session_box(parent, "船艙現貨", "bronze_dark")

	_cargo_rows_box = VBoxContainer.new()
	_cargo_rows_box.name = "CargoRowsVBox"
	_cargo_rows_box.add_theme_constant_override("separation", 2)
	vb.add_child(_cargo_rows_box)


func _build_session_4_finance(parent: Node) -> void:
	_btn_toggle_fin_details = Button.new()
	_btn_toggle_fin_details.name = "BtnToggleFinDetails"
	_btn_toggle_fin_details.text = "展開明細"
	_btn_toggle_fin_details.custom_minimum_size = Vector2(88.0, 28.0)
	_btn_toggle_fin_details.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_toggle_fin_details.focus_mode = Control.FOCUS_NONE
	_btn_toggle_fin_details.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_toggle_fin_details, [8, 2])
	UIMotion.attach_button_feedback(_btn_toggle_fin_details)
	_btn_toggle_fin_details.pressed.connect(_on_toggle_fin_details_pressed)

	var vb: VBoxContainer = _make_session_box(parent, "船隊損益", "vermilion_red", _btn_toggle_fin_details)

	var sub_bar := HBoxContainer.new()
	sub_bar.add_theme_constant_override("separation", 6)
	vb.add_child(sub_bar)

	_btn_fin_total = _make_subtab_button("BtnFinTotal", "總財務", func() -> void: set_finance_subtab(FIN_TOTAL))
	_btn_fin_auto = _make_subtab_button("BtnFinAuto", "自動貿易", func() -> void: set_finance_subtab(FIN_AUTO))
	sub_bar.add_child(_btn_fin_total)
	sub_bar.add_child(_btn_fin_auto)

	_fin_rows_box = UIIncomeStatement.new()
	_fin_rows_box.name = "FinanceTotalBox"
	_fin_rows_box.setup(_assets, _tb, true)
	vb.add_child(_fin_rows_box)

	_fin_auto_box = VBoxContainer.new()
	_fin_auto_box.name = "FinanceAutoBox"
	_fin_auto_box.add_theme_constant_override("separation", 6)
	_fin_auto_box.visible = false
	vb.add_child(_fin_auto_box)

	_apply_fin_details_visibility()


func _clear_children(container: Node) -> void:
	if container == null:
		return
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.queue_free()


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


func _make_stat_row(icon_key: String, lbl: Label) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var ic := TextureRect.new()
	ic.texture = _assets.get_scaled_icon_texture(icon_key, LIST_STAT_ICON_PX)
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.custom_minimum_size = Vector2(float(LIST_STAT_ICON_PX), float(LIST_STAT_ICON_PX))
	ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ic.add_to_group("ui_decorative")
	row.add_child(ic)
	row.add_child(lbl)
	return row


func _make_labeled_bar_row(tag_txt: String, bar: Control) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 6)
	var lbl := Label.new()
	lbl.text = tag_txt
	lbl.custom_minimum_size = Vector2(30.0, 0.0)
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.add_theme_font_override("font", _tb.bold_font())
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	row.add_child(lbl)
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(bar)
	return row


## 艦列卡點選：選中該隊；若處於海戰狀態則一併請求開啟戰況面板。
func _on_list_card_picked(fid: String) -> void:
	select_fleet(fid, true)
	if _session != null:
		var bid: String = _session.battle_id_for_player_fleet(fid)
		if not bid.is_empty():
			open_naval_combat_requested.emit(bid)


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
		_btn_tab_list.text = "列表（%d）" % fleets.size()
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
			if _list_cards_box != null and is_instance_valid(_list_cards_box):
				var measured_h: float = _list_cards_box.get_combined_minimum_size().y
				if measured_h > body_h:
					body_h = minf(measured_h + 4.0, max_body_h)
		target_h = clampf(LIST_CHROME_HEIGHT_PX + body_h, MIN_SIDEBAR_HEIGHT_PX, max_h)
	else:
		target_h = clampf(maxf(STATUS_EST_HEIGHT_PX, max_h), MIN_SIDEBAR_HEIGHT_PX, max_h)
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


func _empty_loop_warn_threshold() -> int:
	if _session != null and _session.has_method("empty_loop_warn_threshold"):
		return maxi(1, int(_session.call("empty_loop_warn_threshold")))
	return DEFAULT_EMPTY_LOOP_WARN_THRESHOLD


func _collect_fleet_autoroute_health(fid: String) -> Dictionary:
	var out: Dictionary = {
		"has_route": false,
		"enabled": false,
		"paused": false,
		"pause_reason_short": "",
		"empty_loops": 0,
		"empty_warn": false,
		"unscheduled_cargo_units": 0,
		"unscheduled_goods_text": "",
	}
	if _session == null or not _session.is_ready() or fid.is_empty():
		return out
	var w = _session.world()
	if w == null:
		return out
	var insp: Dictionary = w.inspect_player_auto_route(fid)
	var has_route: bool = bool(insp.get("ok", false)) and bool(insp.get("has_route", false))
	if not has_route or not (insp.get("auto_route", null) is Dictionary):
		return out
	var ar_d: Dictionary = insp["auto_route"] as Dictionary
	var en: bool = bool(ar_d.get("enabled", false))
	var fl: Fleet.FleetInstance = w.fleet_registry().get_fleet(fid)
	var empty_loops: int = int(ar_d.get("consecutive_empty_loops", 0))
	var pause_short: String = ""
	if not en:
		if _session.has_method("describe_auto_route_pause_reason"):
			pause_short = String(_session.call("describe_auto_route_pause_reason", fl, ar_d)).strip_edges()
		if pause_short.is_empty():
			var raw_r: String = String(ar_d.get("last_pause_reason", "")).strip_edges()
			if raw_r == AutoRoute.PAUSE_REASON_STUCK_CREW:
				pause_short = "水手不足且無法募齊"
			elif raw_r == AutoRoute.PAUSE_REASON_STUCK_HULL:
				pause_short = "船體損壞過重待修"
			elif raw_r == AutoRoute.PAUSE_REASON_EMPTY_LOOPS:
				pause_short = "連續空跑未成交"
			else:
				pause_short = "已手動暫停"
	# 計算船艙內未被當前自動航線排入賣出／卸棧之餘貨（純整數進位件數，禁浮點／乘號）
	var sched_exit_goods: Dictionary = {}
	for st_v in (ar_d.get("stops", []) as Array):
		for a_v in ((st_v as Dictionary).get("actions", []) as Array):
			var act: Dictionary = a_v as Dictionary
			var atype: String = String(act.get("action_type", ""))
			if atype == AutoRoute.ACTION_SELL_TO_MARKET or atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
				var gid_s: String = String(act.get("good_id", ""))
				if not gid_s.is_empty():
					sched_exit_goods[gid_s] = true
	var unsched_units: int = 0
	var unsched_names: PackedStringArray = PackedStringArray()
	if fl != null and fl.cargo_hold != null:
		var qs: int = maxi(1, _session.qty_scale())
		for gid_v in fl.cargo_hold.list_active_goods():
			var gid_c: String = String(gid_v)
			var q_raw: int = int(fl.cargo_hold.quantity_of(gid_c))
			if q_raw <= 0 or sched_exit_goods.has(gid_c):
				continue
			unsched_units += (q_raw + qs - 1) / qs
			unsched_names.append(_session.good_name_zh(gid_c))
	out["has_route"] = true
	out["enabled"] = en
	out["paused"] = not en
	out["pause_reason_short"] = pause_short
	out["empty_loops"] = empty_loops
	out["empty_warn"] = en and empty_loops >= _empty_loop_warn_threshold()
	out["unscheduled_cargo_units"] = unsched_units
	out["unscheduled_goods_text"] = "、".join(unsched_names)
	return out


func _render_list_page(fleets: Array) -> void:
	var sailing_cnt: int = 0
	var docked_cnt: int = 0
	var visible_cards: Array = []
	var new_l_keys: Array = []
	var sig_parts: PackedStringArray = PackedStringArray([_list_filter, _selected_fleet_id])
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
		var fid_s: String = String(card_d["fleet_id"])
		var cur_pid_s: String = String(card_d.get("current_port_id", ""))
		var is_cp_docked: bool = (fl.status == Fleet.STATUS_DOCKED and _session.is_chokepoint_node(cur_pid_s))
		var q_dest_s: String = String(fl.queued_destination_id) if fl.status == Fleet.STATUS_DOCKED else ""
		card_d["_is_cp_docked"] = is_cp_docked
		card_d["_queued_dest_id"] = q_dest_s
		var ar_h: Dictionary = _collect_fleet_autoroute_health(fid_s)
		card_d["_ar_health"] = ar_h
		visible_cards.append(card_d)
		new_l_keys.append(fid_s)
		var b_d: Dictionary = card_d.get("badge", {}) as Dictionary
		sig_parts.append("%s,%s,%s,%s,%d,%d,%d,%d,%d,%d,%d,%s,%d,%d,%d,%d,%s" % [
			fid_s,
			String(card_d.get("display_name", "")),
			String(card_d.get("location_text", "")),
			String(b_d.get("icon_key", "")),
			int(card_d.get("cargo_used_int", 0)),
			int(card_d.get("cargo_cap_int", 0)),
			int(card_d.get("cur_crew", 0)),
			int(card_d.get("max_crew", 0)),
			int(card_d.get("armory_pts", 0)),
			int(card_d.get("hull_pct_int", 100)),
			1 if bool(ar_h.get("paused", false)) else 0,
			String(ar_h.get("pause_reason_short", "")),
			1 if bool(ar_h.get("empty_warn", false)) else 0,
			int(ar_h.get("empty_loops", 0)),
			int(ar_h.get("unscheduled_cargo_units", 0)),
			1 if is_cp_docked else 0,
			q_dest_s,
		])
	sig_parts.append("cnt:%d,%d,%d" % [fleets.size(), sailing_cnt, docked_cnt])
	var new_sig: String = ";".join(sig_parts)
	if new_sig == _last_list_sig:
		return
	_last_list_sig = new_sig

	_btn_filter_all.text = "全部（%d）" % fleets.size()
	_btn_filter_sailing.text = "在航（%d）" % sailing_cnt
	_btn_filter_docked.text = "停泊（%d）" % docked_cnt

	if _last_filter_styled != _list_filter:
		_last_filter_styled = _list_filter
		_style_subtab_button(_btn_filter_all, _list_filter == FILTER_ALL)
		_style_subtab_button(_btn_filter_sailing, _list_filter == FILTER_SAILING)
		_style_subtab_button(_btn_filter_docked, _list_filter == FILTER_DOCKED)

	_last_card_count = new_l_keys.size()

	if new_l_keys.is_empty():
		if _list_empty_card == null:
			_add_empty_list_card()
		_list_empty_card.visible = true
		for p_slot in _list_card_pool:
			((p_slot as Dictionary)["card"] as PanelContainer).visible = false
		_list_card_keys = []
		_list_card_caches.clear()
		return

	if _list_empty_card != null:
		_list_empty_card.visible = false

	_list_card_keys = new_l_keys.duplicate()
	_list_card_caches.clear()
	while _list_card_pool.size() < visible_cards.size():
		_list_card_pool.append(_create_fleet_card_slot())
	for i in range(visible_cards.size()):
		var card_d2: Dictionary = visible_cards[i] as Dictionary
		var slot: Dictionary = _list_card_pool[i] as Dictionary
		var fid2: String = String(card_d2["fleet_id"])
		slot["fid"] = fid2
		_list_card_caches[fid2] = slot
		(slot["card"] as PanelContainer).visible = true
		_update_fleet_card(card_d2)
	for i_hide in range(visible_cards.size(), _list_card_pool.size()):
		((_list_card_pool[i_hide] as Dictionary)["card"] as PanelContainer).visible = false


func _add_empty_list_card() -> void:
	var card := PanelContainer.new()
	card.name = "EmptyFleetNoticeCard"
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _card_sb_normal)
	_list_cards_box.add_child(card)
	_list_empty_card = card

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


func _create_fleet_card_slot() -> Dictionary:
	var slot: Dictionary = {"fid": ""}
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _card_sb_normal)
	_list_cards_box.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 3)
	card.add_child(vb)

	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 8)
	vb.add_child(row1)

	var btn_pick := Button.new()
	btn_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_pick.custom_minimum_size = Vector2(0.0, 32.0)
	btn_pick.clip_text = true
	btn_pick.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn_pick.focus_mode = Control.FOCUS_NONE
	btn_pick.add_theme_font_override("font", _tb.bold_font())
	btn_pick.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_pick, [8, 2])
	UIMotion.attach_button_feedback(btn_pick)
	btn_pick.pressed.connect(func() -> void:
		var tfid: String = String(slot.get("fid", ""))
		if not tfid.is_empty():
			call_deferred("_on_list_card_picked", tfid))
	row1.add_child(btn_pick)

	var state_icon := TextureRect.new()
	state_icon.custom_minimum_size = Vector2(float(FLEET_STATE_ICON_PX), float(FLEET_STATE_ICON_PX))
	state_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	state_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	state_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	state_icon.mouse_filter = Control.MOUSE_FILTER_PASS
	state_icon.add_to_group("ui_decorative")
	row1.add_child(state_icon)

	var loc_lbl := Label.new()
	loc_lbl.clip_text = true
	loc_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	loc_lbl.add_theme_font_override("font", _tb.bold_font())
	loc_lbl.add_theme_font_size_override("font_size", 13)
	loc_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(loc_lbl)
	vb.add_child(loc_lbl)

	var queue_row := PanelContainer.new()
	queue_row.visible = false
	queue_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	queue_row.add_theme_stylebox_override("panel", _card_sb_amber_warn)
	vb.add_child(queue_row)
	var q_hb := HBoxContainer.new()
	q_hb.add_theme_constant_override("separation", 6)
	q_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	queue_row.add_child(q_hb)
	var queue_lbl := Label.new()
	queue_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	queue_lbl.clip_text = true
	queue_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	queue_lbl.add_theme_font_override("font", _tb.bold_font())
	queue_lbl.add_theme_font_size_override("font_size", 12)
	queue_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	q_hb.add_child(queue_lbl)
	var btn_cancel_queue := Button.new()
	btn_cancel_queue.text = "取消預約"
	btn_cancel_queue.custom_minimum_size = Vector2(76.0, 26.0)
	btn_cancel_queue.size_flags_horizontal = Control.SIZE_SHRINK_END
	btn_cancel_queue.focus_mode = Control.FOCUS_NONE
	btn_cancel_queue.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(btn_cancel_queue, [6, 2])
	UIMotion.attach_button_feedback(btn_cancel_queue)
	btn_cancel_queue.pressed.connect(func() -> void:
		var tfid: String = String(slot.get("fid", ""))
		if not tfid.is_empty():
			call_deferred("_on_cancel_queue_pressed", tfid))
	q_hb.add_child(btn_cancel_queue)

	var paused_bar := PanelContainer.new()
	paused_bar.visible = false
	paused_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	paused_bar.add_theme_stylebox_override("panel", _card_sb_paused)
	vb.add_child(paused_bar)
	var p_hb := HBoxContainer.new()
	p_hb.add_theme_constant_override("separation", 6)
	p_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	paused_bar.add_child(p_hb)
	var paused_lbl := Label.new()
	paused_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	paused_lbl.clip_text = true
	paused_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	paused_lbl.add_theme_font_override("font", _tb.bold_font())
	paused_lbl.add_theme_font_size_override("font_size", 12)
	paused_lbl.add_theme_color_override("font_color", PAUSED_BANNER_INK)
	p_hb.add_child(paused_lbl)
	var btn_diagnose := Button.new()
	btn_diagnose.text = "診斷改線"
	btn_diagnose.custom_minimum_size = Vector2(96.0, 26.0)
	btn_diagnose.size_flags_horizontal = Control.SIZE_SHRINK_END
	btn_diagnose.focus_mode = Control.FOCUS_NONE
	btn_diagnose.add_theme_font_override("font", _tb.bold_font())
	btn_diagnose.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(btn_diagnose, [8, 2])
	UIMotion.attach_button_feedback(btn_diagnose)
	btn_diagnose.pressed.connect(func() -> void:
		var tfid: String = String(slot.get("fid", ""))
		if not tfid.is_empty():
			call_deferred("_on_diagnose_autoroute_pressed", tfid))
	p_hb.add_child(btn_diagnose)

	var empty_warn_bar := PanelContainer.new()
	empty_warn_bar.visible = false
	empty_warn_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	empty_warn_bar.mouse_filter = Control.MOUSE_FILTER_STOP
	empty_warn_bar.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	empty_warn_bar.add_theme_stylebox_override("panel", _card_sb_amber_warn)
	empty_warn_bar.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT and (ev as InputEventMouseButton).pressed:
			var tfid: String = String(slot.get("fid", ""))
			if not tfid.is_empty():
				empty_warn_bar.accept_event()
				call_deferred("_on_empty_warn_clicked", tfid))
	vb.add_child(empty_warn_bar)
	var empty_warn_lbl := Label.new()
	empty_warn_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	empty_warn_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	empty_warn_lbl.add_theme_font_override("font", _tb.bold_font())
	empty_warn_lbl.add_theme_font_size_override("font_size", 13)
	empty_warn_lbl.add_theme_color_override("font_color", AMBER_WARN_INK)
	empty_warn_bar.add_child(empty_warn_lbl)

	var cargo_warn_lbl := Label.new()
	cargo_warn_lbl.visible = false
	cargo_warn_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cargo_warn_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	cargo_warn_lbl.add_theme_font_override("font", _tb.bold_font())
	cargo_warn_lbl.add_theme_font_size_override("font_size", 12)
	cargo_warn_lbl.add_theme_color_override("font_color", CARGO_WARN_INK)
	vb.add_child(cargo_warn_lbl)

	var hull_bar := UIPhysicalBar.new()
	hull_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hull_bar.setup(_assets, _tb, UIPhysicalBar.MODE_HULL, 100, "100%", "船體耐久", 16, true, 40)
	vb.add_child(_make_labeled_bar_row("船況", hull_bar))

	var cargo_bar := UIPhysicalBar.new()
	cargo_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cargo_bar.setup(_assets, _tb, UIPhysicalBar.MODE_CARGO, 0, "0 格（共 0 格）", "貨艙容量", 16, true, 76)
	vb.add_child(_make_labeled_bar_row("艙容", cargo_bar))

	var crew_lbl := Label.new()
	crew_lbl.add_theme_font_size_override("font_size", 12)
	crew_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(crew_lbl)
	vb.add_child(_make_stat_row("UI_Icon_Stat_Crew", crew_lbl))

	var armory_lbl := Label.new()
	armory_lbl.add_theme_font_size_override("font_size", 12)
	armory_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(armory_lbl)
	vb.add_child(_make_stat_row("UI_Icon_Stat_Armory", armory_lbl))

	slot["card"] = card
	slot["btn_pick"] = btn_pick
	slot["state_icon"] = state_icon
	slot["loc_lbl"] = loc_lbl
	slot["queue_row"] = queue_row
	slot["queue_lbl"] = queue_lbl
	slot["btn_cancel_queue"] = btn_cancel_queue
	slot["paused_bar"] = paused_bar
	slot["paused_lbl"] = paused_lbl
	slot["btn_diagnose"] = btn_diagnose
	slot["empty_warn_bar"] = empty_warn_bar
	slot["empty_warn_lbl"] = empty_warn_lbl
	slot["cargo_warn_lbl"] = cargo_warn_lbl
	slot["hull_bar"] = hull_bar
	slot["cargo_bar"] = cargo_bar
	slot["crew_lbl"] = crew_lbl
	slot["armory_lbl"] = armory_lbl
	slot["last_sel"] = false
	slot["last_icon_key"] = ""
	return slot


func _update_fleet_card(card_d: Dictionary) -> void:
	var fid: String = String(card_d["fleet_id"])
	var cc: Dictionary = _list_card_caches[fid]
	var is_sel: bool = (fid == _selected_fleet_id)
	var badge: Dictionary = card_d["badge"]
	var is_cp_docked: bool = bool(card_d.get("_is_cp_docked", false))
	var cur_pid_s: String = String(card_d.get("current_port_id", ""))
	var icon_key: String = "UI_Icon_Fleet_Docked" if is_cp_docked else String(badge.get("icon_key", "UI_Icon_Fleet_Docked"))

	var card_n: PanelContainer = cc["card"] as PanelContainer
	card_n.name = "FleetCard_" + fid
	var bp: Button = cc["btn_pick"] as Button
	bp.name = "BtnSelect_" + fid
	if bool(cc["last_sel"]) != is_sel:
		cc["last_sel"] = is_sel
		card_n.add_theme_stylebox_override("panel", _card_sb_selected if is_sel else _card_sb_normal)
		if is_sel:
			_tb.style_compact_primary_button(bp, [8, 2])
		else:
			_tb.style_compact_secondary_button(bp, [8, 2])
		UIMotion.sync_button_state(bp)

	bp.text = String(card_d["display_name"])
	var s_ico: TextureRect = cc["state_icon"] as TextureRect
	s_ico.name = "FleetStateIcon_" + fid
	if String(cc["last_icon_key"]) != icon_key:
		cc["last_icon_key"] = icon_key
		s_ico.texture = _assets.get_scaled_icon_texture(icon_key, FLEET_STATE_ICON_PX)
	s_ico.tooltip_text = "駐留要衝" if is_cp_docked else String(badge.get("label", "停泊"))

	var loc_l: Label = cc["loc_lbl"] as Label
	if is_cp_docked:
		loc_l.text = "駐留要衝　%s" % _session.node_name_zh(cur_pid_s)
		loc_l.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	else:
		loc_l.text = String(card_d["location_text"])
		loc_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	loc_l.tooltip_text = String(card_d.get("cooldown_tooltip", ""))
	loc_l.mouse_filter = Control.MOUSE_FILTER_PASS if not loc_l.tooltip_text.is_empty() else Control.MOUSE_FILTER_IGNORE

	var q_dest: String = String(card_d.get("_queued_dest_id", ""))
	var q_row: PanelContainer = cc["queue_row"] as PanelContainer
	var q_lbl: Label = cc["queue_lbl"] as Label
	var b_cq: Button = cc["btn_cancel_queue"] as Button
	q_row.name = "QueuedDepartureRow_" + fid
	b_cq.name = "BtnCancelQueue_" + fid
	q_row.visible = not q_dest.is_empty()
	if not q_dest.is_empty():
		q_lbl.text = "預約前往 %s" % _session.node_name_zh(q_dest)

	var ar_h: Dictionary = card_d.get("_ar_health", {}) as Dictionary
	var p_bar: PanelContainer = cc["paused_bar"] as PanelContainer
	var p_lbl: Label = cc["paused_lbl"] as Label
	var b_diag: Button = cc["btn_diagnose"] as Button
	var is_paused: bool = bool(ar_h.get("paused", false))
	p_bar.name = "AutoPausedBar_" + fid
	b_diag.name = "BtnDiagnose_" + fid
	p_bar.visible = is_paused
	if is_paused:
		var reason_s: String = String(ar_h.get("pause_reason_short", "已手動暫停"))
		p_lbl.text = reason_s if reason_s.begins_with("已") else ("已暫停：%s" % reason_s)

	var e_bar: PanelContainer = cc["empty_warn_bar"] as PanelContainer
	var e_lbl: Label = cc["empty_warn_lbl"] as Label
	var empty_warn: bool = bool(ar_h.get("empty_warn", false))
	e_bar.name = "AutoEmptyWarnBar_" + fid
	e_bar.visible = empty_warn
	if empty_warn:
		var el_cnt_r: int = int(ar_h.get("empty_loops", 0))
		e_lbl.text = "連空 %d 圈（點此調航線）" % el_cnt_r
		e_bar.tooltip_text = "已連續 %d 圈未成交，可能因限價過嚴或壓艙佔滿，建議點擊開啟自動航線調整排程" % el_cnt_r

	var cw_lbl: Label = cc["cargo_warn_lbl"] as Label
	var unsched_u: int = int(ar_h.get("unscheduled_cargo_units", 0))
	cw_lbl.name = "AutoCargoWarn_" + fid
	cw_lbl.visible = (unsched_u > 0)
	if unsched_u > 0:
		cw_lbl.text = "艙內有非排程餘貨（%d 件）" % unsched_u
		cw_lbl.tooltip_text = "未排入賣出或卸棧之餘貨：%s" % String(ar_h.get("unscheduled_goods_text", ""))

	var hull_pct: int = _pct_int_from_bigfrac(card_d["hull_bf"])
	(cc["hull_bar"] as UIPhysicalBar).set_value(hull_pct, String(card_d["hull_pct_text"]), "船體耐久：%s" % String(card_d["hull_pct_text"]))

	(cc["cargo_bar"] as UIPhysicalBar).set_cargo_ints(
		int(card_d.get("cargo_used_int", 0)),
		int(card_d.get("cargo_cap_int", 0)),
		String(card_d.get("cargo_used_exact_text", ""))
	)

	var c_lbl: Label = cc["crew_lbl"] as Label
	c_lbl.name = "CrewLabel_" + fid
	c_lbl.text = "艦艇（%d）　水手 %d 人（上限 %d）" % [
		int(card_d["ship_count"]),
		int(card_d["cur_crew"]),
		int(card_d["max_crew"]),
	]
	var a_lbl: Label = cc["armory_lbl"] as Label
	a_lbl.name = "ArmoryLabel_" + fid
	a_lbl.text = "軍械 %d 點（上限 %d）" % [
		int(card_d.get("armory_pts", 0)),
		int(card_d.get("armory_cap", 0)),
	]
	a_lbl.tooltip_text = "全隊軍械容載上限（依船隊各艦編制彙計，影響海戰火力與威懾）"


func _render_status_page() -> void:
	var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(_selected_fleet_id)
	if fl == null:
		return
	var detail: Dictionary = _session.build_fleet_status_detail(fl)
	if detail.is_empty():
		return
	var card_d: Dictionary = detail["card"]
	var badge: Dictionary = card_d["badge"]
	var cur_pid_s: String = String(card_d.get("current_port_id", ""))
	var is_cp_docked: bool = (fl.status == Fleet.STATUS_DOCKED and _session.is_chokepoint_node(cur_pid_s))
	var q_dest_s: String = String(fl.queued_destination_id) if fl.status == Fleet.STATUS_DOCKED else ""
	detail["_is_cp_docked"] = is_cp_docked
	detail["_queued_dest_id"] = q_dest_s

	if _status_plaque != null:
		var sub_loc: String = ("駐留要衝　%s" % _session.node_name_zh(cur_pid_s)) if is_cp_docked else String(card_d["location_text"])
		_status_plaque.set_title(
			String(card_d["display_name"]),
			sub_loc
		)
		_status_plaque.set_status_icons([
			{
				"id": "fleet_state",
				"icon_key": "UI_Icon_Fleet_Docked" if is_cp_docked else String(badge.get("icon_key", "UI_Icon_Fleet_Docked")),
				"tooltip": "駐留要衝" if is_cp_docked else String(badge.get("label", "停泊")),
			}
		], 20)

	_render_session_1_mgmt(detail)
	_render_session_2_auto(detail)
	_render_session_3_cargo(detail)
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
	hull_vb.add_theme_constant_override("separation", 6)
	hull_card.add_child(hull_vb)

	var h_top := HBoxContainer.new()
	h_top.add_theme_constant_override("separation", 6)
	hull_vb.add_child(h_top)

	var h_kl := Label.new()
	h_kl.text = "船況與艙容"
	h_kl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h_kl.add_theme_font_size_override("font_size", 12)
	h_kl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	h_top.add_child(h_kl)

	_btn_repair_inline = Button.new()
	_btn_repair_inline.name = "BtnInlineRepair"
	_btn_repair_inline.custom_minimum_size = Vector2(88.0, 28.0)
	_btn_repair_inline.focus_mode = Control.FOCUS_NONE
	_btn_repair_inline.add_theme_font_size_override("font_size", 14)
	UIMotion.attach_button_feedback(_btn_repair_inline, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
	_btn_repair_inline.pressed.connect(func() -> void: call_deferred("execute_repair_action"))
	h_top.add_child(_btn_repair_inline)

	_mgmt_hull_bar = UIPhysicalBar.new()
	_mgmt_hull_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mgmt_hull_bar.setup(_assets, _tb, UIPhysicalBar.MODE_HULL, 100, "100%", "船體耐久", 18, true, 44)
	hull_vb.add_child(_make_labeled_bar_row("船況", _mgmt_hull_bar))

	_mgmt_cargo_bar = UIPhysicalBar.new()
	_mgmt_cargo_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mgmt_cargo_bar.setup(_assets, _tb, UIPhysicalBar.MODE_CARGO, 0, "0 格（共 0 格）", "貨艙容量", 18, true, 76)
	hull_vb.add_child(_make_labeled_bar_row("艙容", _mgmt_cargo_bar))

	_status_queue_row = PanelContainer.new()
	_status_queue_row.name = "StatusQueuedDepartureRow"
	_status_queue_row.visible = false
	_status_queue_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_queue_row.add_theme_stylebox_override("panel", _card_sb_amber_warn)
	hull_vb.add_child(_status_queue_row)
	var sq_hb := HBoxContainer.new()
	sq_hb.add_theme_constant_override("separation", 6)
	sq_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	_status_queue_row.add_child(sq_hb)
	_status_queue_lbl = Label.new()
	_status_queue_lbl.name = "StatusQueuedDepartureLabel"
	_status_queue_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_queue_lbl.clip_text = true
	_status_queue_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_status_queue_lbl.add_theme_font_override("font", _tb.bold_font())
	_status_queue_lbl.add_theme_font_size_override("font_size", 12)
	_status_queue_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	sq_hb.add_child(_status_queue_lbl)
	_btn_status_cancel_queue = Button.new()
	_btn_status_cancel_queue.name = "BtnStatusCancelQueue"
	_btn_status_cancel_queue.text = "取消預約"
	_btn_status_cancel_queue.custom_minimum_size = Vector2(76.0, 26.0)
	_btn_status_cancel_queue.size_flags_horizontal = Control.SIZE_SHRINK_END
	_btn_status_cancel_queue.focus_mode = Control.FOCUS_NONE
	_btn_status_cancel_queue.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_status_cancel_queue, [6, 2])
	UIMotion.attach_button_feedback(_btn_status_cancel_queue)
	_btn_status_cancel_queue.pressed.connect(func() -> void:
		if not _selected_fleet_id.is_empty():
			call_deferred("_on_cancel_queue_pressed", _selected_fleet_id))
	sq_hb.add_child(_btn_status_cancel_queue)

	var grid := GridContainer.new()
	grid.name = "MgmtStatGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	_mgmt_info_box.add_child(grid)

	_mgmt_kv_vals["crew"] = _make_stat_badge_card(grid, "水手人數")
	_mgmt_kv_vals["cannons"] = _make_stat_badge_card(grid, "火砲威懾")
	_mgmt_kv_vals["speed"] = _make_stat_badge_card(grid, "艦隊航速")
	_mgmt_kv_vals["captain"] = _make_stat_badge_card(grid, "統領船長", "", false, _assets.color_of("secondary_ink"))


func _render_session_1_mgmt(detail: Dictionary) -> void:
	var ships_arr: Array = detail["ship_rows"]
	_btn_mgmt_ships.text = "艦船（%d）" % ships_arr.size()
	if _last_mgmt_tab_styled != _mgmt_subtab:
		_last_mgmt_tab_styled = _mgmt_subtab
		_style_subtab_button(_btn_mgmt_info, _mgmt_subtab == MGMT_INFO)
		_style_subtab_button(_btn_mgmt_ships, _mgmt_subtab == MGMT_SHIPS)
	_mgmt_info_box.visible = (_mgmt_subtab == MGMT_INFO)
	_mgmt_ships_box.visible = (_mgmt_subtab == MGMT_SHIPS)

	_ensure_mgmt_info_built()

	var card_d: Dictionary = detail["card"]
	_selected_fleet_port_id = String(card_d.get("current_port_id", ""))
	var is_cp_docked: bool = bool(detail.get("_is_cp_docked", false))
	var q_dest_s: String = String(detail.get("_queued_dest_id", ""))
	if _btn_open_shipyard != null:
		var is_docked_port: bool = (String(card_d.get("status", "")) == Fleet.STATUS_DOCKED and not _selected_fleet_port_id.is_empty() and not is_cp_docked)
		_btn_open_shipyard.visible = is_docked_port
		_btn_open_shipyard.disabled = not is_docked_port
		UIMotion.sync_button_state(_btn_open_shipyard)

	if _status_queue_row != null and _status_queue_lbl != null:
		_status_queue_row.visible = not q_dest_s.is_empty()
		if not q_dest_s.is_empty():
			_status_queue_lbl.text = "預約前往 %s" % _session.node_name_zh(q_dest_s)

	var r_spec: Dictionary = detail["repair_spec"]
	_last_repair_spec = r_spec.duplicate(true)

	var hull_pct: int = _pct_int_from_bigfrac(card_d["hull_bf"])
	_mgmt_hull_bar.set_value(hull_pct, String(card_d["hull_pct_text"]), "整體船體耐久：%s" % String(card_d["hull_pct_text"]))
	_mgmt_cargo_bar.set_cargo_ints(
		int(detail.get("cargo_used_int", 0)),
		int(detail.get("cargo_cap_int", 0)),
		String(detail.get("cargo_used_exact_text", ""))
	)

	var r_vis: bool = bool(r_spec.get("visible", false)) and not is_cp_docked
	var r_dis: bool = not bool(r_spec.get("enabled", false))
	var r_danger: bool = bool(r_spec.get("is_danger", false))
	_btn_repair_inline.visible = r_vis
	if r_vis:
		_btn_repair_inline.text = String(r_spec.get("label", "修滿"))
		_btn_repair_inline.disabled = r_dis
		_btn_repair_inline.tooltip_text = String(r_spec.get("tooltip_text", ""))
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

	(_mgmt_kv_vals["crew"] as Label).text = "%d 人（滿%d）" % [int(detail["cur_crew"]), int(detail["max_crew"])]
	(_mgmt_kv_vals["cannons"] as Label).text = "%d 門　威懾 %s" % [int(detail["total_cannons"]), String(detail["deterrence_text"])]
	(_mgmt_kv_vals["speed"] as Label).text = String(detail["speed_text"])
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

			var svb := VBoxContainer.new()
			svb.add_theme_constant_override("separation", 6)
			sp.add_child(svb)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 8)
			svb.add_child(shb)

			var icon := TextureRect.new()
			icon.texture = _assets.get_ship_texture(String(sr["ship_type_id"]))
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Vector2(SHIP_ICON_SIZE, SHIP_ICON_SIZE)
			icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			icon.add_to_group("ui_decorative")
			shb.add_child(icon)

			var nm_lbl := Label.new()
			nm_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			nm_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			nm_lbl.add_theme_font_size_override("font_size", 14)
			nm_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(nm_lbl)
			shb.add_child(nm_lbl)

			var sh_hull_bar := UIPhysicalBar.new()
			sh_hull_bar.setup(_assets, _tb, UIPhysicalBar.MODE_HULL, 100, "100%", "單艦耐久", 16, true, 40)
			svb.add_child(sh_hull_bar)

			var s_grid := GridContainer.new()
			s_grid.columns = 2
			s_grid.add_theme_constant_override("h_separation", 6)
			s_grid.add_theme_constant_override("v_separation", 4)
			svb.add_child(s_grid)

			var l_crew: Label = _make_stat_badge_card(s_grid, "水手")
			var l_can: Label = _make_stat_badge_card(s_grid, "火砲")
			var l_spd: Label = _make_stat_badge_card(s_grid, "航速")
			var l_det: Label = _make_stat_badge_card(s_grid, "威懾")

			_mgmt_ship_caches[sid] = {
				"nm_lbl": nm_lbl,
				"hull_bar": sh_hull_bar,
				"l_crew": l_crew,
				"l_can": l_can,
				"l_spd": l_spd,
				"l_det": l_det,
				"ord": idx + 1,
			}

	for sr_v2 in ships_arr:
		var sr2: Dictionary = sr_v2
		var sid2: String = String(sr2["ship_id"])
		var sc: Dictionary = _mgmt_ship_caches[sid2]
		(sc["nm_lbl"] as Label).text = "%s（第%d艦）" % [String(sr2["type_name_zh"]), int(sc["ord"])]
		var hp_i: int = int(sr2.get("hull_pct_int", 100))
		(sc["hull_bar"] as UIPhysicalBar).set_value(hp_i, String(sr2["hull_pct_text"]), "單艦耐久：%s" % String(sr2["hull_pct_text"]))
		(sc["l_crew"] as Label).text = "%d 人（滿%d）" % [int(sr2["crew_count"]), int(sr2["max_crew"])]
		(sc["l_can"] as Label).text = String(sr2.get("cannons_text", "%d 門" % int(sr2["cannons"])))
		(sc["l_spd"] as Label).text = String(sr2["speed_text"])
		(sc["l_det"] as Label).text = String(sr2["deterrence_text"])


func _render_session_2_auto(detail: Dictionary) -> void:
	var has_ar: bool = bool(detail.get("auto_route_configured", false))
	var ar_en: bool = bool(detail.get("auto_route_enabled", false))
	var ar_h: Dictionary = _collect_fleet_autoroute_health(_selected_fleet_id) if has_ar else {}
	if has_ar:
		var st_txt: String = String(detail.get("auto_route_status_text", "運行中" if ar_en else "已暫停"))
		_auto_route_lbl.text = "%s（%s）" % [String(detail["auto_route_name"]), st_txt]
		_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green") if ar_en else _assets.color_of("charcoal_ink"))
		_auto_chain_lbl.text = "站序：%s" % String(detail.get("auto_route_chain_text", "—"))
		_auto_chain_lbl.visible = true
		_auto_days_lbl.text = "目標：%s　運行 %d 天" % [
			String(detail.get("auto_route_target_text", "—")),
			int(detail["auto_active_days"]),
		]
		_btn_toggle_autoroute.text = "暫停" if ar_en else "啟用"
		_btn_toggle_autoroute.visible = true
		if _auto_paused_bar != null:
			var is_paused: bool = bool(ar_h.get("paused", not ar_en))
			_auto_paused_bar.visible = is_paused
			if is_paused and _auto_paused_lbl != null:
				var reason_d: String = String(ar_h.get("pause_reason_short", "已手動暫停"))
				_auto_paused_lbl.text = reason_d if reason_d.begins_with("已") else ("已暫停：%s" % reason_d)
		if _auto_empty_warn_bar != null:
			var empty_warn: bool = bool(ar_h.get("empty_warn", false))
			_auto_empty_warn_bar.visible = empty_warn
			if empty_warn and _auto_empty_warn_lbl != null:
				var el_cnt_d: int = int(ar_h.get("empty_loops", 0))
				_auto_empty_warn_lbl.text = "已連續 %d 圈未成交，可能因限價過嚴或壓艙佔滿，建議調整排程" % el_cnt_d
				_auto_empty_warn_bar.tooltip_text = "點擊開啟自動航線調整排程"
		if _auto_cargo_warn_lbl != null:
			var unsched_u: int = int(ar_h.get("unscheduled_cargo_units", 0))
			_auto_cargo_warn_lbl.visible = (unsched_u > 0)
			if unsched_u > 0:
				_auto_cargo_warn_lbl.text = "艙內有非排程餘貨（%d 件）" % unsched_u
				_auto_cargo_warn_lbl.tooltip_text = "未排入賣出或卸棧之餘貨：%s" % String(ar_h.get("unscheduled_goods_text", ""))
	else:
		_auto_route_lbl.text = String(detail["auto_route_name"])
		_auto_route_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_auto_chain_lbl.visible = false
		_auto_days_lbl.text = "運行天數：0 天"
		_btn_toggle_autoroute.visible = false
		if _auto_paused_bar != null:
			_auto_paused_bar.visible = false
		if _auto_empty_warn_bar != null:
			_auto_empty_warn_bar.visible = false
		if _auto_cargo_warn_lbl != null:
			_auto_cargo_warn_lbl.visible = false


func _render_session_3_cargo(detail: Dictionary) -> void:
	var rows: Array = detail["cargo_rows"]
	var new_ck: Array = []
	for cr_v in rows:
		new_ck.append(String((cr_v as Dictionary)["good_id"]))

	if new_ck.is_empty():
		if _cargo_empty_card == null:
			var empty_card := PanelContainer.new()
			empty_card.add_theme_stylebox_override("panel", _card_sb_normal)
			_cargo_rows_box.add_child(empty_card)
			var empty_lbl := Label.new()
			empty_lbl.text = "船艙目前空置"
			empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			empty_lbl.add_theme_font_size_override("font_size", 12)
			empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			empty_card.add_child(empty_lbl)
			_cargo_empty_card = empty_card
		_cargo_empty_card.visible = true
		for p_slot in _cargo_pool:
			((p_slot as Dictionary)["panel"] as PanelContainer).visible = false
		_cargo_caches.clear()
		_cargo_keys = []
		return

	if _cargo_empty_card != null:
		_cargo_empty_card.visible = false

	_cargo_keys = new_ck.duplicate()
	_cargo_caches.clear()
	while _cargo_pool.size() < rows.size():
		_cargo_pool.append(_create_cargo_row_slot())

	for idx in range(_cargo_pool.size()):
		var cc: Dictionary = _cargo_pool[idx] as Dictionary
		var pnl: PanelContainer = cc["panel"] as PanelContainer
		if idx >= rows.size():
			pnl.visible = false
			continue
		pnl.visible = true
		var cr2: Dictionary = rows[idx] as Dictionary
		var gid2: String = String(cr2["good_id"])
		cc["gid"] = gid2
		_cargo_caches[gid2] = cc
		pnl.name = "SidebarCargoRow_%s" % gid2
		if String(cc.get("last_gid", "")) != gid2:
			cc["last_gid"] = gid2
			(cc["icon"] as TextureRect).texture = _assets.get_good_texture(gid2)
		(cc["btn_g"] as Button).text = String(cr2["name_zh"])
		(cc["cost_lbl"] as Label).text = String(cr2["avg_cost_text"])
		(cc["qty_lbl"] as Label).text = "%s 件" % String(cr2["qty_text"])
		var sp_l: Label = cc["space_lbl"] as Label
		sp_l.name = "CargoSpace_%s" % gid2
		sp_l.text = ""
		sp_l.visible = false
		sp_l.tooltip_text = ""
		(cc["btn_g"] as Button).tooltip_text = ""


func _create_cargo_row_slot() -> Dictionary:
	var slot: Dictionary = {"gid": "", "last_gid": ""}
	var p := PanelContainer.new()
	p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row_sb: StyleBoxTexture = _card_sb_normal.duplicate() as StyleBoxTexture
	row_sb.content_margin_top = 2.0
	row_sb.content_margin_bottom = 2.0
	p.add_theme_stylebox_override("panel", row_sb)
	_cargo_rows_box.add_child(p)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	p.add_child(hb)

	var icon := TextureRect.new()
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.custom_minimum_size = Vector2(GOOD_ICON_SIZE, GOOD_ICON_SIZE)
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	icon.add_to_group("ui_decorative")
	hb.add_child(icon)

	var btn_g := Button.new()
	btn_g.flat = true
	btn_g.custom_minimum_size = Vector2(0.0, 24.0)
	btn_g.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_g.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn_g.focus_mode = Control.FOCUS_NONE
	btn_g.add_theme_font_size_override("font_size", 14)
	btn_g.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	btn_g.add_theme_color_override("font_hover_color", _assets.color_of("bronze_ink", Color("#6E5229")))
	btn_g.add_theme_color_override("font_pressed_color", _assets.color_of("bronze_ink", Color("#6E5229")))
	var empty_btn_sb := StyleBoxEmpty.new()
	btn_g.add_theme_stylebox_override("normal", empty_btn_sb)
	btn_g.add_theme_stylebox_override("hover", empty_btn_sb)
	btn_g.add_theme_stylebox_override("pressed", empty_btn_sb)
	btn_g.add_theme_stylebox_override("focus", empty_btn_sb)
	btn_g.pressed.connect(func() -> void:
		var tgid: String = String(slot.get("gid", ""))
		if not tgid.is_empty():
			good_focused.emit(tgid))
	UIMotion.attach_button_feedback(btn_g)
	var name_vb := VBoxContainer.new()
	name_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	name_vb.add_theme_constant_override("separation", 0)
	hb.add_child(name_vb)
	name_vb.add_child(btn_g)

	var space_lbl := Label.new()
	space_lbl.visible = false
	space_lbl.add_theme_font_size_override("font_size", 12)
	space_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	space_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_tb.apply_numeric_font(space_lbl)
	name_vb.add_child(space_lbl)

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

	slot["panel"] = p
	slot["icon"] = icon
	slot["btn_g"] = btn_g
	slot["cost_lbl"] = cost_lbl
	slot["qty_lbl"] = qty_lbl
	slot["space_lbl"] = space_lbl
	return slot


func _on_toggle_fin_details_pressed() -> void:
	_fin_details_expanded = not _fin_details_expanded
	_apply_fin_details_visibility()


func _apply_fin_details_visibility() -> void:
	if _btn_toggle_fin_details != null:
		_btn_toggle_fin_details.text = "收合明細" if _fin_details_expanded else "展開明細"
		_btn_toggle_fin_details.tooltip_text = "收合營收、成本與營業費用明細" if _fin_details_expanded else "展開營收、貨物成本、毛利與營業費用明細"
		_btn_toggle_fin_details.visible = (_fin_subtab == FIN_TOTAL)
	if _fin_rows_box == null:
		return
	var vbox: Node = _fin_rows_box.get_node_or_null("IncomeStatementVBox")
	if vbox == null:
		return
	# 嚴守 M7-3 契約：僅切換 visible，絕不拆毀或重排子節點（保留 RowNetProfit < RowCrewDailyWage 順序與 get_instance_id()）
	for ch in vbox.get_children():
		if not (ch is CanvasItem):
			continue
		var ci: CanvasItem = ch as CanvasItem
		var cname: String = String(ch.name)
		if cname == "RowNetProfit" or cname == "SpacerNote" or cname == "DividerNote" or cname == "RowCrewDailyWage":
			ci.visible = true
		else:
			ci.visible = _fin_details_expanded


func _render_session_4_finance(detail: Dictionary) -> void:
	if _last_fin_tab_styled != _fin_subtab:
		_last_fin_tab_styled = _fin_subtab
		_style_subtab_button(_btn_fin_total, _fin_subtab == FIN_TOTAL)
		_style_subtab_button(_btn_fin_auto, _fin_subtab == FIN_AUTO)
	_fin_rows_box.visible = (_fin_subtab == FIN_TOTAL)
	_fin_auto_box.visible = (_fin_subtab == FIN_AUTO)
	_apply_fin_details_visibility()
	_render_finance_auto_box(detail)

	var fs: Dictionary = detail.get("finance_income_statement", {}) as Dictionary
	if not fs.is_empty():
		_fin_rows_box.update_values(
			String(fs.get("revenue_text", "0.00 兩")),
			String(fs.get("cogs_text", "0.00 兩")),
			String(fs.get("gross_profit_text", "0.00 兩")),
			String(fs.get("expenses_text", "0.00 兩")),
			String(fs.get("expenses_tooltip", "")),
			String(fs.get("net_profit_text", "0.00 兩")),
			int(fs.get("net_profit_sign", 0)),
			String(detail.get("crew_daily_wage_text", "")),
			int(fs.get("gross_profit_sign", 0))
		)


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
	st_lbl2.text = "%s（%s）　已啟動 %d 天" % [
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


func _begin_fleet_rename() -> void:
	if _session == null or _selected_fleet_id.is_empty() or _edit_rename_fleet == null:
		return
	var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(_selected_fleet_id)
	if fl == null:
		return
	_renaming_fleet_id = _selected_fleet_id
	_edit_rename_fleet.text = _session.fleet_display_name(fl)
	_edit_rename_fleet.visible = true
	_edit_rename_fleet.grab_focus()
	_edit_rename_fleet.select_all()


func _commit_fleet_rename() -> void:
	if _renaming_fleet_id.is_empty() or _edit_rename_fleet == null or _session == null:
		return
	var fid: String = _renaming_fleet_id
	_renaming_fleet_id = ""
	var new_raw: String = _edit_rename_fleet.text
	_edit_rename_fleet.visible = false
	_session.set_fleet_custom_name(fid, new_raw)
	refresh()
	world_state_mutated.emit("")


func _cancel_fleet_rename() -> void:
	_renaming_fleet_id = ""
	if _edit_rename_fleet != null:
		_edit_rename_fleet.visible = false


func execute_repair_action() -> Dictionary:
	if _session == null or _selected_fleet_id.is_empty():
		return {"ok": false, "error": "無效船隊"}
	var res: Dictionary = _session.execute_fleet_sidebar_repair(_selected_fleet_id)
	if not bool(res.get("ok", false)):
		return res
	world_state_mutated.emit("進塢維修已啟動")
	return res


func _on_toggle_autoroute_pressed() -> void:
	if _session == null or _selected_fleet_id.is_empty():
		return
	var res: Dictionary = _session.execute_toggle_player_auto_route(_selected_fleet_id)
	if bool(res.get("ok", false)):
		world_state_mutated.emit(String(res.get("message", "")))


func _on_diagnose_autoroute_pressed(fid: String) -> void:
	if fid.is_empty():
		return
	select_fleet(fid, false)
	open_modal_requested.emit("dispatch_autoroute_diagnose")


func _on_empty_warn_clicked(fid: String) -> void:
	if fid.is_empty():
		return
	select_fleet(fid, false)
	open_auto_route_requested.emit(fid)


func _on_cancel_queue_pressed(fid: String) -> void:
	if _session == null or fid.is_empty():
		return
	var res: Dictionary = _session.cancel_player_fleet_queued_departure(fid)
	if bool(res.get("ok", false)):
		_last_list_sig = ""
		refresh()
		world_state_mutated.emit("已取消預約啟航")


func _on_open_shipyard_pressed() -> void:
	if not _selected_fleet_port_id.is_empty() and not _selected_fleet_id.is_empty() and not _session.is_chokepoint_node(_selected_fleet_port_id):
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
		"status_queue_row": _status_queue_row,
		"btn_status_cancel_queue": _btn_status_cancel_queue,
		"btn_config_autoroute": _btn_config_autoroute,
		"btn_toggle_autoroute": _btn_toggle_autoroute,
		"btn_diagnose_autoroute": _auto_diagnose_btn,
		"auto_paused_bar": _auto_paused_bar,
		"auto_empty_warn_bar": _auto_empty_warn_bar,
		"auto_empty_warn_lbl": _auto_empty_warn_lbl,
		"auto_cargo_warn_lbl": _auto_cargo_warn_lbl,
		"btn_toggle_fin_details": _btn_toggle_fin_details,
		"btn_fin_total": _btn_fin_total,
		"btn_fin_auto": _btn_fin_auto,
		"fin_rows_box": _fin_rows_box,
		"list_cards_box": _list_cards_box,
	}
