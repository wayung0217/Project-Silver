extends Control
## M6 世界大海圖主畫面（1920×1080 無底欄設計）：
## 1. 頂部全寬狀態列（嘉靖紀年節氣、庫銀、在航／總船隊、帳房鈕、暫停/1x/2x/3x、系統選單）；
## 2. Camera2D 拖曳／WASD／滾輪縮放，開局自動對焦玩家母港（香港）；
## 3. F12 開發者海圖座標校準模式（拖曳 22 節點並一鍵寫回 sea_map_layout.json）；
## 4. 掛載右側 510 px 按需焦點抽屜（市場買賣、倉船出航、船塢修造與節點船隊總覽）。

const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const PortFocusDrawer = preload("res://ui/world_map/port_focus_drawer.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")

const MAIN_MENU_SCENE_PATH: String = "res://ui/main_menu/main_menu.tscn"
const VIEW_SEAMAP: String = "seamap"
const VIEW_CITY: String = "city"
const MODAL_ACCOUNTING: String = "accounting"
const MODAL_MARKET_TRADE: String = "market_trade"
const MODAL_DANGER_WARNING: String = "danger_warning"
const MODAL_DISPATCH_AUTOROUTE: String = "dispatch_autoroute"
const PLACEHOLDER_MODAL_TITLES: Dictionary = {
	"shipyard_fleet": "船塢艦船管理",
	"dispatch_autoroute": "派船出航與自動航線",
	"city_yamen_treasury": "市舶司／衙門",
	"city_warehouse": "本號商棧貨倉",
	"city_broker_guild": "牙行與商會館",
}

const DRAG_CLICK_THRESHOLD_PX: float = 6.0
const ZOOM_STEP_FACTOR: float = 1.12
const MSEC_PER_SEC: float = 1000.0
const TOAST_DURATION_SEC: float = 2.8

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _session: GameSession = null

var _map_canvas: SeaMapCanvas = null
var _camera: Camera2D = null
var _hud_layer: CanvasLayer = null
var _top_bar: TopHudBar = null
var _cal_bar: PanelContainer = null
var _city_view_slot: Control = null
var _city_placeholder_lbl: Label = null
var _port_info_popup: PortInfoPopup = null
var _modal_stage: Control = null
var _fleet_sidebar: FleetSidebar = null
var _focus_drawer: PortFocusDrawer = null
var _market_modal: MarketTradeModal = null
var _accounting_modal: AccountingModal = null
var _placeholder_modal: Control = null
var _placeholder_title_lbl: Label = null
var _placeholder_body_lbl: Label = null
var _danger_plaque: Control = null
var _danger_body_lbl: Label = null
var _toast_panel: PanelContainer = null
var _toast_lbl: Label = null
var _toast_timer: float = 0.0
var _last_toast_message: String = ""
var _last_accounting_refresh_day: int = -1

var _view_mode: String = VIEW_SEAMAP
var _current_city_id: String = ""
var _active_modal_id: String = ""
var _market_context: Dictionary = {}

var _map_w: float = 3200.0
var _map_h: float = 2400.0
var _min_zoom: float = 0.45
var _max_zoom: float = 1.80
var _pan_speed: float = 950.0

var _calibration_mode: bool = false
var _dragging_node_id: String = ""
var _pointer_down: bool = false
var _pointer_button: int = 0
var _pointer_down_screen: Vector2 = Vector2.ZERO
var _pointer_last_screen: Vector2 = Vector2.ZERO
var _pointer_dragged: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_PASS

	_assets = UiRegistry.get_assets()
	_tb = UiRegistry.get_theme_builder()
	theme = _tb.theme()

	var existing: RefCounted = UiRegistry.get_session()
	if existing is GameSession and (existing as GameSession).is_ready():
		_session = existing as GameSession
	else:
		_session = GameSession.new()
		var s_res: Dictionary = _session.start_new_game()
		if bool(s_res.get("ok", false)):
			UiRegistry.set_session(_session)

	var lay: Dictionary = _session.layout()
	_map_w = float(int(lay.get("map_width", 3200)))
	_map_h = float(int(lay.get("map_height", 2400)))
	_min_zoom = float(int(lay.get("camera_min_zoom_percent", 45))) / 100.0
	_max_zoom = float(int(lay.get("camera_max_zoom_percent", 180))) / 100.0
	_pan_speed = float(int(lay.get("camera_pan_speed_px", 950)))

	_build_scene_nodes()
	_focus_camera_on_node(_session.player_home_port_id())
	_top_bar.set_view_mode(_view_mode)
	_top_bar.refresh(_session)
	if _fleet_sidebar != null:
		_fleet_sidebar.refresh()


func _build_scene_nodes() -> void:
	_map_canvas = SeaMapCanvas.new()
	_map_canvas.name = "SeaMapCanvas"
	add_child(_map_canvas)
	_map_canvas.setup(_assets, _tb, _session)

	_camera = Camera2D.new()
	_camera.name = "MapCamera"
	_camera.enabled = true
	_camera.limit_left = 0
	_camera.limit_top = 0
	_camera.limit_right = int(_map_w)
	_camera.limit_bottom = int(_map_h)
	var def_zoom: float = float(int(_session.layout().get("camera_default_zoom_percent", 90))) / 100.0
	def_zoom = clampf(def_zoom, _min_zoom, _max_zoom)
	_camera.zoom = Vector2(def_zoom, def_zoom)
	add_child(_camera)

	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "HudLayer"
	_hud_layer.layer = 10
	add_child(_hud_layer)

	var hud_root := Control.new()
	hud_root.name = "HudRoot"
	hud_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hud_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.theme = _tb.theme()
	_hud_layer.add_child(hud_root)

	_top_bar = TopHudBar.new()
	_top_bar.name = "TopHudBar"
	hud_root.add_child(_top_bar)
	_top_bar.setup(_assets, _tb)
	_top_bar.speed_selected.connect(_on_speed_selected)
	_top_bar.accounting_requested.connect(_on_accounting_requested)
	_top_bar.exit_to_seamap_requested.connect(return_to_seamap)
	_top_bar.return_to_menu_requested.connect(_on_return_to_menu)
	_top_bar.quit_game_requested.connect(_on_quit_game)

	var top_h: float = float(_assets.hud_topbar_height())
	var sb_w: float = float(_assets.fleet_sidebar_width())

	_build_city_view_slot(hud_root, top_h, sb_w)
	_build_calibration_bar(hud_root, top_h, sb_w)

	_focus_drawer = PortFocusDrawer.new()
	_focus_drawer.name = "PortFocusDrawer"
	hud_root.add_child(_focus_drawer)
	_focus_drawer.setup(_session, _assets, _tb)
	_focus_drawer.offset_left -= sb_w
	_focus_drawer.offset_right -= sb_w
	_focus_drawer.offset_top = top_h
	_focus_drawer.drawer_closed.connect(_on_drawer_closed)
	_focus_drawer.world_state_mutated.connect(_on_drawer_world_mutated)
	_focus_drawer.route_highlight_requested.connect(_on_drawer_route_highlight)

	_port_info_popup = PortInfoPopup.new()
	_port_info_popup.name = "PortInfoPopup"
	hud_root.add_child(_port_info_popup)
	_port_info_popup.setup(_session, _assets, _tb)
	_port_info_popup.enter_city_requested.connect(enter_city_view)
	_port_info_popup.fleet_selected_requested.connect(_on_popup_fleet_selected)
	_port_info_popup.popup_closed.connect(_on_port_info_popup_closed)

	_modal_stage = Control.new()
	_modal_stage.name = "LeftCenterModalStage"
	_modal_stage.anchor_left = 0.0
	_modal_stage.anchor_right = 1.0
	_modal_stage.anchor_top = 0.0
	_modal_stage.anchor_bottom = 1.0
	_modal_stage.offset_left = 0.0
	_modal_stage.offset_right = -sb_w
	_modal_stage.offset_top = top_h
	_modal_stage.offset_bottom = 0.0
	_modal_stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.add_child(_modal_stage)

	_accounting_modal = AccountingModal.new()
	_accounting_modal.name = "AccountingModal"
	_modal_stage.add_child(_accounting_modal)
	_accounting_modal.setup(_session, _assets, _tb)
	_accounting_modal.modal_closed.connect(_on_accounting_modal_closed)

	_market_modal = MarketTradeModal.new()
	_market_modal.name = "MarketTradeModal"
	_modal_stage.add_child(_market_modal)
	_market_modal.setup(_session, _assets, _tb)
	_market_modal.modal_closed.connect(_on_market_modal_closed)
	_market_modal.world_state_mutated.connect(_on_drawer_world_mutated)

	_build_placeholder_modal(_modal_stage)
	_build_danger_warning_plaque(_modal_stage)

	_fleet_sidebar = FleetSidebar.new()
	_fleet_sidebar.name = "FleetSidebar"
	hud_root.add_child(_fleet_sidebar)
	_fleet_sidebar.setup(_session, _assets, _tb)
	_fleet_sidebar.selected_fleet_changed.connect(_on_fleet_sidebar_selected)
	_fleet_sidebar.open_modal_requested.connect(_on_sidebar_modal_requested)
	_fleet_sidebar.good_focused.connect(_on_sidebar_good_focused)
	_fleet_sidebar.world_state_mutated.connect(_on_drawer_world_mutated)

	_build_toast_banner(hud_root, top_h, sb_w)


func _build_city_view_slot(hud_root: Control, top_h: float, sb_w: float) -> void:
	_city_view_slot = Control.new()
	_city_view_slot.name = "CityViewSlot"
	_city_view_slot.visible = false
	_city_view_slot.anchor_left = 0.0
	_city_view_slot.anchor_right = 1.0
	_city_view_slot.anchor_top = 0.0
	_city_view_slot.anchor_bottom = 1.0
	_city_view_slot.offset_left = 0.0
	_city_view_slot.offset_right = -sb_w
	_city_view_slot.offset_top = top_h
	_city_view_slot.offset_bottom = 0.0
	_city_view_slot.mouse_filter = Control.MOUSE_FILTER_STOP
	hud_root.add_child(_city_view_slot)

	var bg := ColorRect.new()
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.color = Color(0.16, 0.14, 0.12, 1.0)
	bg.mouse_filter = Control.MOUSE_FILTER_STOP
	_city_view_slot.add_child(bg)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_city_view_slot.add_child(center)

	var frame := PanelContainer.new()
	frame.custom_minimum_size = Vector2(560.0, 260.0)
	_tb.style_parchment_panel(frame)
	center.add_child(frame)

	var inner := PanelContainer.new()
	inner.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(22, 18))
	frame.add_child(inner)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 14)
	inner.add_child(vb)

	_city_placeholder_lbl = Label.new()
	_city_placeholder_lbl.name = "CitySlotTitle"
	_city_placeholder_lbl.text = "城市內景"
	_city_placeholder_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_city_placeholder_lbl.add_theme_font_override("font", _tb.bold_font())
	_city_placeholder_lbl.add_theme_font_size_override("font_size", 24)
	_city_placeholder_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	vb.add_child(_city_placeholder_lbl)

	var note_lbl := Label.new()
	note_lbl.text = "城內景建築與商棧介面將於後續批次掛載，請由頂欄「出海圖」或下方按鈕返回大海圖。"
	note_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	note_lbl.add_theme_font_size_override("font_size", 15)
	note_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(note_lbl)

	var btn_back := Button.new()
	btn_back.name = "BtnCitySlotExitToSeaMap"
	btn_back.text = "🌊 出海圖"
	btn_back.custom_minimum_size = Vector2(180.0, 42.0)
	btn_back.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_tb.style_primary_button(btn_back)
	btn_back.pressed.connect(return_to_seamap)
	vb.add_child(btn_back)


func _build_placeholder_modal(stage: Control) -> void:
	_placeholder_modal = Control.new()
	_placeholder_modal.name = "PlaceholderModal"
	_placeholder_modal.visible = false
	_placeholder_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_placeholder_modal.mouse_filter = Control.MOUSE_FILTER_STOP
	stage.add_child(_placeholder_modal)

	var backdrop := ColorRect.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.55)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_placeholder_modal.add_child(backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_placeholder_modal.add_child(center)

	var frame := PanelContainer.new()
	frame.custom_minimum_size = Vector2(520.0, 260.0)
	_tb.style_parchment_panel(frame)
	center.add_child(frame)

	var inner := PanelContainer.new()
	inner.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(20, 16))
	frame.add_child(inner)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	inner.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	vb.add_child(hdr)

	_placeholder_title_lbl = Label.new()
	_placeholder_title_lbl.name = "PlaceholderModalTitle"
	_placeholder_title_lbl.text = "功能視窗"
	_placeholder_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_placeholder_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_placeholder_title_lbl.add_theme_font_size_override("font_size", 20)
	_placeholder_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	hdr.add_child(_placeholder_title_lbl)

	var btn_close := Button.new()
	btn_close.name = "BtnClosePlaceholderModal"
	btn_close.text = "✕"
	btn_close.custom_minimum_size = Vector2(36.0, 32.0)
	_tb.style_secondary_button(btn_close)
	btn_close.pressed.connect(close_active_modal)
	hdr.add_child(btn_close)

	var sep := ColorRect.new()
	sep.custom_minimum_size = Vector2(0.0, 2.0)
	sep.color = _assets.color_of("bronze_gold")
	vb.add_child(sep)

	_placeholder_body_lbl = Label.new()
	_placeholder_body_lbl.name = "PlaceholderModalBody"
	_placeholder_body_lbl.text = "此功能模組將於後續批次開放，目前為左中區互斥預留視窗。"
	_placeholder_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_placeholder_body_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_placeholder_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_placeholder_body_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_placeholder_body_lbl.add_theme_font_size_override("font_size", 15)
	_placeholder_body_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(_placeholder_body_lbl)


func _build_danger_warning_plaque(stage: Control) -> void:
	_danger_plaque = Control.new()
	_danger_plaque.name = "DangerWarningPlaque"
	_danger_plaque.visible = false
	_danger_plaque.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_danger_plaque.mouse_filter = Control.MOUSE_FILTER_STOP
	stage.add_child(_danger_plaque)

	var backdrop := ColorRect.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.62)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_danger_plaque.add_child(backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_danger_plaque.add_child(center)

	var plaque_sb := StyleBoxFlat.new()
	plaque_sb.bg_color = _assets.color_of("ebony_wood")
	plaque_sb.border_color = _assets.color_of("vermilion_red")
	plaque_sb.border_width_left = 3
	plaque_sb.border_width_top = 3
	plaque_sb.border_width_right = 3
	plaque_sb.border_width_bottom = 3
	plaque_sb.corner_radius_top_left = 5
	plaque_sb.corner_radius_top_right = 5
	plaque_sb.corner_radius_bottom_left = 5
	plaque_sb.corner_radius_bottom_right = 5
	plaque_sb.content_margin_left = 6.0
	plaque_sb.content_margin_right = 6.0
	plaque_sb.content_margin_top = 6.0
	plaque_sb.content_margin_bottom = 6.0

	var frame := PanelContainer.new()
	frame.custom_minimum_size = Vector2(520.0, 280.0)
	frame.add_theme_stylebox_override("panel", plaque_sb)
	center.add_child(frame)

	var inner := PanelContainer.new()
	inner.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(20, 16))
	frame.add_child(inner)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	inner.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	vb.add_child(hdr)

	var seal_panel := PanelContainer.new()
	var seal_sb := StyleBoxFlat.new()
	seal_sb.bg_color = _assets.color_of("vermilion_red")
	seal_sb.border_color = Color("D4B06A")
	seal_sb.border_width_left = 1
	seal_sb.border_width_top = 1
	seal_sb.border_width_right = 1
	seal_sb.border_width_bottom = 1
	seal_sb.content_margin_left = 8.0
	seal_sb.content_margin_right = 8.0
	seal_sb.content_margin_top = 3.0
	seal_sb.content_margin_bottom = 3.0
	seal_panel.add_theme_stylebox_override("panel", seal_sb)
	hdr.add_child(seal_panel)

	var seal_lbl := Label.new()
	seal_lbl.text = "【危船禁航】"
	seal_lbl.add_theme_font_override("font", _tb.bold_font())
	seal_lbl.add_theme_font_size_override("font_size", 14)
	seal_lbl.add_theme_color_override("font_color", _assets.color_of("parchment_card"))
	seal_panel.add_child(seal_lbl)

	var title_lbl := Label.new()
	title_lbl.text = "船體耐久已達紅線（≤ 20%）"
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.add_theme_font_override("font", _tb.bold_font())
	title_lbl.add_theme_font_size_override("font_size", 19)
	title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	hdr.add_child(title_lbl)

	var btn_x := Button.new()
	btn_x.name = "BtnCloseDangerPlaque"
	btn_x.text = "✕"
	btn_x.custom_minimum_size = Vector2(34.0, 30.0)
	_tb.style_secondary_button(btn_x)
	btn_x.pressed.connect(close_active_modal)
	hdr.add_child(btn_x)

	var sep := ColorRect.new()
	sep.custom_minimum_size = Vector2(0.0, 2.0)
	sep.color = _assets.color_of("vermilion_red")
	vb.add_child(sep)

	_danger_body_lbl = Label.new()
	_danger_body_lbl.name = "DangerBodyLabel"
	_danger_body_lbl.text = "船體耐久已達紅線，禁止出海遠航。"
	_danger_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_danger_body_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_danger_body_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_danger_body_lbl.add_theme_font_size_override("font_size", 15)
	_danger_body_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	vb.add_child(_danger_body_lbl)

	var btn_ack := Button.new()
	btn_ack.name = "BtnAckDangerWarning"
	btn_ack.text = "知悉"
	btn_ack.custom_minimum_size = Vector2(140.0, 38.0)
	btn_ack.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_tb.style_primary_button(btn_ack)
	btn_ack.pressed.connect(close_active_modal)
	vb.add_child(btn_ack)



func _build_calibration_bar(hud_root: Control, top_h: float, sb_w: float) -> void:
	_cal_bar = PanelContainer.new()
	_cal_bar.name = "F12CalibrationBar"
	_cal_bar.visible = false
	_cal_bar.anchor_left = 0.0
	_cal_bar.anchor_right = 1.0
	_cal_bar.anchor_top = 0.0
	_cal_bar.anchor_bottom = 0.0
	_cal_bar.offset_left = 12.0
	_cal_bar.offset_right = -sb_w
	_cal_bar.offset_top = top_h + 4.0
	_cal_bar.offset_bottom = top_h + 56.0
	_cal_bar.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_cal_bar)
	hud_root.add_child(_cal_bar)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	_cal_bar.add_child(hb)

	var info := Label.new()
	info.text = "【F12 海圖座標校準】左鍵拖曳任一港口或航點對位（即時重繪航道）："
	info.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	info.add_theme_font_override("font", _tb.bold_font())
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(info)

	var btn_save := Button.new()
	btn_save.name = "BtnSaveLayout"
	btn_save.text = "儲存座標至 JSON"
	_tb.style_primary_button(btn_save)
	btn_save.pressed.connect(_on_save_calibration_pressed)
	hb.add_child(btn_save)

	var btn_reset := Button.new()
	btn_reset.name = "BtnResetLayout"
	btn_reset.text = "重置預設"
	_tb.style_secondary_button(btn_reset)
	btn_reset.pressed.connect(_on_reset_calibration_pressed)
	hb.add_child(btn_reset)

	var btn_close := Button.new()
	btn_close.name = "BtnCloseCal"
	btn_close.text = "結束校準 (F12)"
	_tb.style_secondary_button(btn_close)
	btn_close.pressed.connect(toggle_calibration_mode)
	hb.add_child(btn_close)


func _build_toast_banner(hud_root: Control, top_h: float, sb_w: float) -> void:
	_toast_panel = PanelContainer.new()
	_toast_panel.name = "ToastBanner"
	_toast_panel.visible = false
	_toast_panel.anchor_left = 0.5
	_toast_panel.anchor_right = 0.5
	_toast_panel.anchor_top = 0.0
	_toast_panel.anchor_bottom = 0.0
	_toast_panel.offset_left = -260.0 - sb_w * 0.5
	_toast_panel.offset_right = 260.0 - sb_w * 0.5
	_toast_panel.offset_top = top_h + 14.0
	_toast_panel.offset_bottom = top_h + 62.0
	_toast_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.style_parchment_panel(_toast_panel)
	hud_root.add_child(_toast_panel)

	_toast_lbl = Label.new()
	_toast_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_toast_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_toast_lbl.add_theme_font_override("font", _tb.bold_font())
	_toast_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	_toast_panel.add_child(_toast_lbl)


func show_toast(msg: String) -> void:
	_last_toast_message = msg
	if _toast_lbl == null or _toast_panel == null:
		return
	_toast_lbl.text = msg
	_toast_panel.visible = true
	_toast_timer = TOAST_DURATION_SEC


func _process(delta: float) -> void:
	if _toast_timer > 0.0:
		_toast_timer -= delta
		if _toast_timer <= 0.0 and _toast_panel != null:
			_toast_panel.visible = false

	if _map_canvas != null:
		_map_canvas.tick_transient_highlights(delta)

	# WASD / 方向鍵鏡頭平移（彈窗開啟或城內景時停用）
	var modal_open: bool = not _active_modal_id.is_empty()
	if not modal_open and _view_mode == VIEW_SEAMAP:
		var pan_dir := Vector2.ZERO
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			pan_dir.x -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			pan_dir.x += 1.0
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
			pan_dir.y -= 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
			pan_dir.y += 1.0
		if pan_dir != Vector2.ZERO and _camera != null:
			var step: Vector2 = pan_dir.normalized() * (_pan_speed / _camera.zoom.x) * delta
			_set_camera_position(_camera.position + step)

	# 推進模擬時鐘（每幀最多 1 tick）
	if _session != null and _session.is_ready():
		var delta_ms: int = int(round(delta * MSEC_PER_SEC))
		var adv: Dictionary = _session.update_scheduler(delta_ms)
		if bool(adv.get("advanced", false)):
			refresh_ui()


func _current_world_day() -> int:
	if _session != null and _session.world() != null:
		return int(_session.world().current_day())
	return -1


func refresh_ui() -> void:
	if _top_bar != null:
		_top_bar.refresh(_session)
	if _fleet_sidebar != null:
		_fleet_sidebar.refresh()
	if _map_canvas != null:
		_map_canvas.refresh_fleets()
	if _port_info_popup != null and _port_info_popup.visible:
		_port_info_popup.refresh()
	if _focus_drawer != null and _focus_drawer.visible:
		_focus_drawer.refresh()
	if _market_modal != null and _market_modal.visible:
		_market_modal.refresh()
	if _accounting_modal != null and _accounting_modal.visible:
		var cur_day: int = _current_world_day()
		if cur_day != _last_accounting_refresh_day:
			_last_accounting_refresh_day = cur_day
			_accounting_modal.refresh()


func _unhandled_input(event: InputEvent) -> void:
	var modal_open: bool = not _active_modal_id.is_empty()
	if event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
		var ke: InputEventKey = event as InputEventKey
		if ke.keycode == KEY_F:
			toggle_accounting_modal()
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_ESCAPE:
			if modal_open:
				close_active_modal()
				get_viewport().set_input_as_handled()
				return
			elif _port_info_popup != null and _port_info_popup.visible:
				close_port_info_popup()
				get_viewport().set_input_as_handled()
				return
			elif _focus_drawer != null and _focus_drawer.visible:
				select_node("")
				get_viewport().set_input_as_handled()
				return
			elif _view_mode == VIEW_CITY:
				return_to_seamap()
				get_viewport().set_input_as_handled()
				return
		elif ke.keycode == KEY_F12:
			if not modal_open and _view_mode == VIEW_SEAMAP:
				toggle_calibration_mode()
				get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_SPACE:
			if _session != null:
				_session.toggle_pause()
				_top_bar.refresh(_session)
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_1:
			_on_speed_selected(1)
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_2:
			_on_speed_selected(2)
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_3:
			_on_speed_selected(3)
			get_viewport().set_input_as_handled()
			return

	if modal_open or _view_mode != VIEW_SEAMAP:
		return

	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_apply_zoom(_camera.zoom.x * ZOOM_STEP_FACTOR)
			return
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_apply_zoom(_camera.zoom.x / ZOOM_STEP_FACTOR)
			return
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed and mb.double_click and not _calibration_mode and _map_canvas != null:
			var wp_dbl: Vector2 = _map_canvas.get_local_mouse_position()
			var dbl_hit: String = _map_canvas.find_node_at_pos(wp_dbl)
			if not dbl_hit.is_empty() and _session != null and _session.is_port_node(dbl_hit):
				_pointer_down = false
				_pointer_dragged = false
				_dragging_node_id = ""
				handle_map_left_click(dbl_hit, true)
				get_viewport().set_input_as_handled()
				return
		if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				_pointer_down = true
				_pointer_button = mb.button_index
				_pointer_down_screen = mb.position
				_pointer_last_screen = mb.position
				_pointer_dragged = false
				_dragging_node_id = ""
				if _calibration_mode and mb.button_index == MOUSE_BUTTON_LEFT and _map_canvas != null:
					var wp: Vector2 = _map_canvas.get_local_mouse_position()
					_dragging_node_id = _map_canvas.find_node_at_pos(wp)
			else:
				if _pointer_down and mb.button_index == _pointer_button:
					if _dragging_node_id.is_empty() and not _pointer_dragged and _map_canvas != null:
						var wp_up: Vector2 = _map_canvas.get_local_mouse_position()
						if mb.button_index == MOUSE_BUTTON_LEFT:
							var badge_hit: Dictionary = _map_canvas.find_badge_at_pos(wp_up)
							if not badge_hit.is_empty():
								handle_map_left_click(String(badge_hit["node_id"]), false, badge_hit)
							else:
								var ship_hit: Dictionary = _map_canvas.find_player_ship_at_pos(wp_up)
								if not ship_hit.is_empty():
									handle_map_left_click(
										String(ship_hit["node_id"]),
										false,
										{"node_id": ship_hit["node_id"], "kind": "player", "fleet_id": ship_hit["fleet_id"]}
									)
								else:
									var hit: String = _map_canvas.find_node_at_pos(wp_up)
									handle_map_left_click(hit, false)
						elif mb.button_index == MOUSE_BUTTON_RIGHT:
							var r_hit: String = _map_canvas.find_node_at_pos(wp_up)
							if r_hit.is_empty():
								var r_badge: Dictionary = _map_canvas.find_badge_at_pos(wp_up)
								if not r_badge.is_empty():
									r_hit = String(r_badge.get("node_id", ""))
							if not r_hit.is_empty():
								handle_map_right_click(r_hit)
					_pointer_down = false
					_dragging_node_id = ""

	elif event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event as InputEventMouseMotion
		if not _calibration_mode and _map_canvas != null:
			var hover_id: String = _map_canvas.find_node_at_pos(_map_canvas.get_local_mouse_position())
			_map_canvas.set_hovered_node(hover_id)
		if _pointer_down:
			if mm.position.distance_to(_pointer_down_screen) > DRAG_CLICK_THRESHOLD_PX:
				_pointer_dragged = true
			if not _dragging_node_id.is_empty() and _calibration_mode:
				_map_canvas.set_node_position(_dragging_node_id, _map_canvas.get_local_mouse_position())
			elif _pointer_dragged and _camera != null:
				var screen_delta: Vector2 = mm.position - _pointer_last_screen
				_set_camera_position(_camera.position - screen_delta / _camera.zoom.x)
			_pointer_last_screen = mm.position


func _apply_zoom(target_zoom: float) -> void:
	if _camera == null:
		return
	var z: float = clampf(target_zoom, _min_zoom, _max_zoom)
	_camera.zoom = Vector2(z, z)
	_set_camera_position(_camera.position)


func _set_camera_position(target_pos: Vector2) -> void:
	if _camera == null:
		return
	var vp_sz: Vector2 = get_viewport_rect().size
	if vp_sz.x <= 0.0 or vp_sz.y <= 0.0:
		vp_sz = Vector2(1920.0, 1080.0)
	var half_w: float = (vp_sz.x * 0.5) / _camera.zoom.x
	var half_h: float = (vp_sz.y * 0.5) / _camera.zoom.y
	var cx: float = _map_w * 0.5 if half_w * 2.0 >= _map_w else clampf(target_pos.x, half_w, _map_w - half_w)
	var cy: float = _map_h * 0.5 if half_h * 2.0 >= _map_h else clampf(target_pos.y, half_h, _map_h - half_h)
	_camera.position = Vector2(cx, cy)


func _focus_camera_on_node(node_id: String) -> void:
	if _session == null:
		return
	var p: Vector2 = _session.node_pixel_pos(node_id)
	_set_camera_position(p)


func select_node(node_id: String, initial_tab: int = -1) -> void:
	if _map_canvas != null:
		_map_canvas.set_selected_node(node_id)
	if node_id.is_empty():
		if _map_canvas != null:
			_map_canvas.clear_highlighted_route()
		if _focus_drawer != null:
			_focus_drawer.close_drawer()
		return
	if _focus_drawer != null:
		_focus_drawer.open_for_node(node_id, initial_tab)


func _on_drawer_closed() -> void:
	if _map_canvas != null:
		_map_canvas.set_selected_node("")
		_map_canvas.clear_highlighted_route()


func _on_drawer_world_mutated(status_msg: String) -> void:
	refresh_ui()
	if _active_modal_id == MODAL_DANGER_WARNING and _session != null and _session.is_ready() and _fleet_sidebar != null:
		var sel_fid: String = _fleet_sidebar.selected_fleet_id()
		var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(sel_fid) if not sel_fid.is_empty() else null
		if fl == null or not _session.world().fleet_requires_mandatory_repair(fl):
			close_active_modal()
	if _accounting_modal != null and _accounting_modal.visible:
		_last_accounting_refresh_day = _current_world_day()
		_accounting_modal.refresh()
	if not status_msg.is_empty():
		show_toast(status_msg)


func _on_drawer_route_highlight(node_path: Array, is_active: bool) -> void:
	if _map_canvas != null:
		if node_path.is_empty():
			_map_canvas.clear_highlighted_route()
		else:
			_map_canvas.set_highlighted_route(node_path, is_active)


func toggle_calibration_mode() -> void:
	_calibration_mode = not _calibration_mode
	if _map_canvas != null:
		_map_canvas.set_calibration_mode(_calibration_mode)
	if _cal_bar != null:
		_cal_bar.visible = _calibration_mode
	show_toast("已開啟 F12 海圖座標校準模式" if _calibration_mode else "已關閉 F12 海圖座標校準模式")


func _on_save_calibration_pressed() -> void:
	if _session == null or _map_canvas == null:
		return
	var save_res: Dictionary = _session.save_sea_map_layout(_map_canvas.get_node_positions())
	if bool(save_res.get("ok", false)):
		show_toast("已儲存 22 節點座標至 sea_map_layout.json")
	else:
		show_toast("儲存失敗：%s" % String(save_res.get("error", "")))


func _on_reset_calibration_pressed() -> void:
	if _session == null or _map_canvas == null:
		return
	_session.reset_layout_to_defaults()
	_map_canvas.reset_positions_from_session()
	show_toast("已重置節點座標（尚未寫回檔案）")


func _on_speed_selected(speed_level: int) -> void:
	if _session != null:
		_session.set_sim_speed(speed_level)
		_top_bar.refresh(_session)


func _on_accounting_requested() -> void:
	toggle_accounting_modal()


func enter_city_view(city_id: String) -> void:
	if city_id.is_empty():
		return
	if _calibration_mode:
		toggle_calibration_mode()
	if _focus_drawer != null and _focus_drawer.visible:
		select_node("")
	close_port_info_popup()
	close_active_modal()
	if _map_canvas != null:
		_map_canvas.set_hovered_node("")
	_view_mode = VIEW_CITY
	_current_city_id = city_id
	if _map_canvas != null:
		_map_canvas.visible = false
	if _city_view_slot != null:
		_city_view_slot.visible = true
	if _city_placeholder_lbl != null:
		var cname: String = _session.node_name_zh(city_id) if _session != null else city_id
		_city_placeholder_lbl.text = "%s（%s）" % [cname, city_id]
	if _top_bar != null:
		_top_bar.set_view_mode(VIEW_CITY)
		_top_bar.refresh(_session)


func return_to_seamap() -> void:
	_view_mode = VIEW_SEAMAP
	_current_city_id = ""
	if _city_view_slot != null:
		_city_view_slot.visible = false
	if _map_canvas != null:
		_map_canvas.visible = true
	if _top_bar != null:
		_top_bar.set_view_mode(VIEW_SEAMAP)
		_top_bar.refresh(_session)


func view_mode() -> String:
	return _view_mode


func current_city_id() -> String:
	return _current_city_id


func active_modal_id() -> String:
	return _active_modal_id


func market_context() -> Dictionary:
	return _market_context.duplicate(true)


func last_toast_message() -> String:
	return _last_toast_message


func open_port_info_popup(port_id: String) -> void:
	if _port_info_popup == null or port_id.is_empty():
		return
	if _view_mode != VIEW_SEAMAP:
		return
	_port_info_popup.open_for_port(port_id)


func close_port_info_popup() -> void:
	if _port_info_popup != null and _port_info_popup.visible:
		_port_info_popup.close_popup()


func _on_port_info_popup_closed() -> void:
	if _map_canvas != null and _focus_drawer != null and not _focus_drawer.visible:
		_map_canvas.set_selected_node("")


func _on_popup_fleet_selected(fleet_id: String) -> void:
	if _fleet_sidebar != null and not fleet_id.is_empty():
		_fleet_sidebar.select_fleet(fleet_id, true)


func open_market_trade_modal(port_id: String, fleet_id: String, channel: String) -> void:
	open_exclusive_modal(MODAL_MARKET_TRADE, {
		"port_id": port_id,
		"fleet_id": fleet_id,
		"channel": channel,
	})


func open_exclusive_modal(modal_id: String, opts: Dictionary = {}) -> void:
	if modal_id.is_empty():
		close_active_modal()
		return
	close_active_modal()
	if modal_id == MODAL_ACCOUNTING:
		if _accounting_modal == null:
			return
		_active_modal_id = MODAL_ACCOUNTING
		_last_accounting_refresh_day = _current_world_day()
		_accounting_modal.open_modal(int(opts.get("tab_idx", -1)))
		return
	if modal_id == MODAL_DANGER_WARNING:
		if _danger_plaque == null:
			return
		_active_modal_id = MODAL_DANGER_WARNING
		if _danger_body_lbl != null:
			var msg_txt: String = String(opts.get("message", "船體耐久已達 ≤ 20% 紅線，禁止出海遠航，請先於右側船隊管理欄修船。"))
			_danger_body_lbl.text = msg_txt
		_danger_plaque.visible = true
		return
	if modal_id == MODAL_MARKET_TRADE:
		if _market_modal == null:
			return
		var pid: String = String(opts.get("port_id", ""))
		var fid: String = String(opts.get("fleet_id", ""))
		var ch: String = String(opts.get("channel", GameSession.CHANNEL_MARKET_SHIP))
		_market_context = {
			"port_id": pid,
			"fleet_id": fid,
			"channel": ch,
		}
		_active_modal_id = MODAL_MARKET_TRADE
		_market_modal.open_modal(pid, fid, ch)
		_market_context["channel"] = _market_modal.current_channel()
		return
	if _placeholder_modal == null:
		return
	_active_modal_id = modal_id
	if _placeholder_title_lbl != null:
		_placeholder_title_lbl.text = String(PLACEHOLDER_MODAL_TITLES.get(modal_id, "功能視窗"))
	if _placeholder_body_lbl != null:
		_placeholder_body_lbl.text = "此功能模組將於後續批次開放，目前為左中區互斥預留視窗。"
	_placeholder_modal.visible = true


func close_active_modal() -> void:
	_active_modal_id = ""
	if _market_modal != null and _market_modal.visible:
		_market_modal.close_modal()
	if _accounting_modal != null and _accounting_modal.visible:
		_accounting_modal.close_modal()
	if _placeholder_modal != null:
		_placeholder_modal.visible = false
	if _danger_plaque != null:
		_danger_plaque.visible = false


func open_accounting_modal(tab_idx: int = -1) -> void:
	open_exclusive_modal(MODAL_ACCOUNTING, {"tab_idx": tab_idx})


func close_accounting_modal() -> void:
	if _active_modal_id == MODAL_ACCOUNTING or (_accounting_modal != null and _accounting_modal.visible):
		close_active_modal()


func toggle_accounting_modal() -> void:
	if _active_modal_id == MODAL_ACCOUNTING and _accounting_modal != null and _accounting_modal.visible:
		close_active_modal()
	else:
		open_accounting_modal()


func _on_accounting_modal_closed() -> void:
	if _active_modal_id == MODAL_ACCOUNTING:
		_active_modal_id = ""


func _on_market_modal_closed() -> void:
	if _active_modal_id == MODAL_MARKET_TRADE:
		_active_modal_id = ""


func _on_fleet_sidebar_selected(fleet_id: String) -> void:
	if _active_modal_id == MODAL_MARKET_TRADE:
		_market_context["fleet_id"] = fleet_id
		if _market_modal != null and _market_modal.visible:
			_market_modal.switch_fleet(fleet_id)
			_market_context["channel"] = _market_modal.current_channel()
	if _session != null and _session.is_ready() and _map_canvas != null and _view_mode == VIEW_SEAMAP:
		var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(fleet_id)
		if fl != null and fl.status == Fleet.STATUS_SAILING:
			var np: Array = _session.fleet_active_route_node_path(fl)
			if not np.is_empty():
				_map_canvas.set_highlighted_route(np, true)
	if _focus_drawer != null and _focus_drawer.visible:
		_focus_drawer.refresh()


func _on_sidebar_modal_requested(modal_id: String) -> void:
	open_exclusive_modal(modal_id)


func _on_sidebar_good_focused(good_id: String) -> void:
	if good_id.is_empty():
		return
	if _active_modal_id == MODAL_MARKET_TRADE and _market_modal != null and _market_modal.visible:
		_market_modal.select_good(good_id)
	if _session != null:
		show_toast("已聚焦貨物：%s" % _session.good_name_zh(good_id))


func handle_map_left_click(node_id: String, is_double_click: bool = false, badge_hit: Dictionary = {}) -> Dictionary:
	if _session == null or not _session.is_ready():
		return {"ok": false, "action": "not_ready"}

	var is_player_hit: bool = not badge_hit.is_empty() and (String(badge_hit.get("kind", "")) == "player" or badge_hit.has("fleet_id"))
	if is_player_hit:
		var hit_nid: String = String(badge_hit.get("node_id", node_id))
		var target_fid: String = String(badge_hit.get("fleet_id", ""))
		if target_fid.is_empty() and not hit_nid.is_empty():
			var grp_p: Array = _session.fleets_by_discrete_node().get(hit_nid, {}).get("player_fleets", [])
			if not grp_p.is_empty():
				target_fid = String((grp_p[0] as Fleet.FleetInstance).fleet_id)
		if not target_fid.is_empty() and _fleet_sidebar != null:
			_fleet_sidebar.select_fleet(target_fid, true)
			var sel_fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(target_fid)
			if _map_canvas != null:
				if sel_fl != null and sel_fl.status == Fleet.STATUS_SAILING:
					_map_canvas.set_highlighted_route(_session.fleet_active_route_node_path(sel_fl), true)
				else:
					_map_canvas.clear_highlighted_route()
		if _session.is_port_node(hit_nid):
			if is_double_click:
				enter_city_view(hit_nid)
				return {"ok": true, "action": "enter_city", "city_id": hit_nid}
			if _map_canvas != null:
				_map_canvas.set_selected_node(hit_nid)
			open_port_info_popup(hit_nid)
		else:
			if _map_canvas != null:
				_map_canvas.set_selected_node(hit_nid)
			close_port_info_popup()
		return {"ok": true, "action": "select_player_fleet", "fleet_id": target_fid, "node_id": hit_nid}

	if node_id.is_empty():
		close_port_info_popup()
		if _map_canvas != null:
			_map_canvas.set_selected_node("")
			_map_canvas.clear_highlighted_route()
		return {"ok": true, "action": "clear"}

	if _session.is_port_node(node_id):
		if is_double_click:
			enter_city_view(node_id)
			return {"ok": true, "action": "enter_city", "city_id": node_id}
		if _map_canvas != null:
			_map_canvas.set_selected_node(node_id)
		open_port_info_popup(node_id)
		return {"ok": true, "action": "open_port_popup", "port_id": node_id}

	# 海上航點節點：若該點有我方在航船隊，直接選中該隊並高亮航線
	close_port_info_popup()
	var wp_grp: Array = _session.fleets_by_discrete_node().get(node_id, {}).get("player_fleets", [])
	if not wp_grp.is_empty():
		var wp_fl: Fleet.FleetInstance = wp_grp[0]
		if _fleet_sidebar != null:
			_fleet_sidebar.select_fleet(wp_fl.fleet_id, true)
		if _map_canvas != null:
			_map_canvas.set_selected_node(node_id)
			_map_canvas.set_highlighted_route(_session.fleet_active_route_node_path(wp_fl), true)
		return {"ok": true, "action": "select_player_fleet", "fleet_id": wp_fl.fleet_id, "node_id": node_id}

	if _map_canvas != null:
		_map_canvas.set_selected_node(node_id)
		_map_canvas.clear_highlighted_route()
	return {"ok": true, "action": "select_waypoint", "node_id": node_id}


func handle_map_right_click(node_id: String) -> Dictionary:
	if node_id.is_empty() or _session == null or not _session.is_ready():
		return {"ok": false, "action": "noop"}

	# 規則 3：右鍵點擊海上要衝 / 航點
	if not _session.is_port_node(node_id):
		var wp_msg: String = "海上要衝不可停泊，請右鍵點擊目標港口"
		show_toast(wp_msg)
		if _map_canvas != null:
			_map_canvas.set_transient_highlight_node(node_id)
		return {"ok": false, "action": "waypoint_blocked", "node_id": node_id, "message": wp_msg}

	var world: World = _session.world()
	var sel_fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else _session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(sel_fid) if not sel_fid.is_empty() else null
	if fl == null:
		var all_pf: Array = _session.all_player_fleets()
		if not all_pf.is_empty():
			fl = all_pf[0] as Fleet.FleetInstance
			sel_fid = fl.fleet_id

	# 規則 4：選中船隊正在海上航行（有商棧開市，無商棧提示）
	if fl == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		var has_wh: bool = world.get_player_warehouse(node_id, _session.player_id()) != null
		if has_wh:
			open_market_trade_modal(node_id, sel_fid, "market_wh")
			return {
				"ok": true,
				"action": "open_market",
				"channel": "market_wh",
				"port_id": node_id,
				"fleet_id": sel_fid,
			}
		var sail_msg: String = "當前選中船隊正在海上航行，且該港無本號商棧；請先於右欄選中停泊船隊"
		show_toast(sail_msg)
		return {"ok": false, "action": "sailing_no_warehouse", "port_id": node_id, "message": sail_msg}

	var cur_port: String = String(fl.current_port_id)
	# 規則 1：右鍵點擊選中停泊船隊所在港口 -> 開啟市場雙價交易（船艙通道）
	if cur_port == node_id:
		open_market_trade_modal(node_id, fl.fleet_id, "market_ship")
		return {
			"ok": true,
			"action": "open_market",
			"channel": "market_ship",
			"port_id": node_id,
			"fleet_id": fl.fleet_id,
		}

	# 規則 2：右鍵點擊外港城市 -> A. 紅燈危船禁航 -> B. 修船/停泊冷卻 -> C. 即刻啟航
	if world.fleet_requires_mandatory_repair(fl):
		var warn_msg: String = "船隊「%s」目前最低船體耐久已達 ≤ 20%% 紅線，依海事法規嚴禁出海遠航。\n\n請於右側「船隊狀態 → 船隊管理」欄點擊「🔧 修船」（現金不足時提供「🔧 緊急賒帳修至40%%」），修離紅線後即可立即右鍵啟航。" % _session.fleet_display_name(fl)
		open_exclusive_modal(MODAL_DANGER_WARNING, {"message": warn_msg, "fleet_id": fl.fleet_id})
		return {"ok": false, "action": "blocked_red_hull", "port_id": node_id, "fleet_id": fl.fleet_id, "message": warn_msg}

	var cur_tick: int = world.current_tick()
	if fl.is_repairing(cur_tick):
		var rem_rep: int = maxi(1, fl.repair_complete_tick - cur_tick)
		var rep_msg: String = "%s 正在船塢維修中，剩餘 %d 小時方可離港" % [_session.fleet_display_name(fl), rem_rep]
		show_toast(rep_msg)
		return {"ok": false, "action": "blocked_cooldown", "reason": "repairing", "remaining_hours": rem_rep, "message": rep_msg}

	var earliest: int = fl.earliest_departure_tick(_session.port_min_stay_ticks())
	if cur_tick < earliest:
		var rem_stay: int = maxi(1, earliest - cur_tick)
		var stay_msg: String = "%s 停泊整備未滿，剩餘 %d 小時方可離港" % [_session.fleet_display_name(fl), rem_stay]
		show_toast(stay_msg)
		return {"ok": false, "action": "blocked_cooldown", "reason": "min_stay", "remaining_hours": rem_stay, "message": stay_msg}

	var pv: Dictionary = _session.preview_dispatch(fl, node_id)
	var dep_res: Dictionary = world.player_depart_fleet(fl.fleet_id, node_id)
	if not bool(dep_res.get("ok", false)):
		var err_s: String = String(dep_res.get("error", "出航失敗"))
		show_toast(err_s)
		return {"ok": false, "action": "depart_failed", "message": err_s}

	var route_np: Array = _session.fleet_active_route_node_path(fl)
	if _map_canvas != null and not route_np.is_empty():
		_map_canvas.set_highlighted_route(route_np, true)
	refresh_ui()
	var voy_ticks: int = int(pv.get("voyage_ticks", 0))
	var dep_msg: String = "⛵ %s 已拔錨直航 %s（預計航程 %s）" % [
		_session.fleet_display_name(fl),
		_session.node_name_zh(node_id),
		_session.format_ticks_duration(voy_ticks),
	]
	if int(pv.get("lighterage_extra_ticks", 0)) > 0:
		dep_msg += "｜含淺港駁船轉運 +%dh" % int(pv.get("lighterage_extra_ticks", 0))
	show_toast(dep_msg)
	return {
		"ok": true,
		"action": "departed",
		"fleet_id": fl.fleet_id,
		"origin": cur_port,
		"destination": node_id,
		"node_path": route_np,
		"voyage_ticks": voy_ticks,
		"message": dep_msg,
	}


func _on_return_to_menu() -> void:
	if is_inside_tree() and get_tree() != null:
		get_tree().change_scene_to_file(MAIN_MENU_SCENE_PATH)


func _on_quit_game() -> void:
	if is_inside_tree() and get_tree() != null:
		get_tree().quit()


func get_session() -> GameSession:
	return _session


func get_camera() -> Camera2D:
	return _camera


func get_top_bar() -> TopHudBar:
	return _top_bar


func get_map_canvas() -> SeaMapCanvas:
	return _map_canvas


func get_port_info_popup() -> PortInfoPopup:
	return _port_info_popup


func get_fleet_sidebar() -> FleetSidebar:
	return _fleet_sidebar


func get_modal_stage() -> Control:
	return _modal_stage


func get_placeholder_modal() -> Control:
	return _placeholder_modal


func get_danger_warning_plaque() -> Control:
	return _danger_plaque


func get_city_view_slot() -> Control:
	return _city_view_slot


func get_focus_drawer() -> PortFocusDrawer:
	return _focus_drawer


func get_market_modal() -> MarketTradeModal:
	return _market_modal


func get_accounting_modal() -> AccountingModal:
	return _accounting_modal


func is_calibration_bar_visible() -> bool:
	return _cal_bar != null and _cal_bar.visible


