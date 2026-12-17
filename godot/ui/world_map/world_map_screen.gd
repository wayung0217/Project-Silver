extends Control
## M6 世界大海圖主畫面（1920×1080 無底欄設計）：
## 1. 頂部全寬狀態列（嘉靖紀年節氣、庫銀、在航／總船隊、帳房鈕、暫停/1x/2x/3x、系統選單）；
## 2. Camera2D 拖曳／WASD／滾輪縮放，開局自動對焦玩家母港（香港）；
## 3. F12 開發者海圖座標校準模式（拖曳 22 節點並一鍵寫回 sea_map_layout.json）；
## 4. 掛載右側 510 px 按需焦點抽屜（市場買賣、倉船出航、船塢修造與節點船隊總覽）。

const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const PortFocusDrawer = preload("res://ui/world_map/port_focus_drawer.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")

const MAIN_MENU_SCENE_PATH: String = "res://ui/main_menu/main_menu.tscn"
const VIEW_SEAMAP: String = "seamap"
const VIEW_CITY: String = "city"
const MODAL_ACCOUNTING: String = "accounting"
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
var _modal_stage: Control = null
var _fleet_sidebar: FleetSidebar = null
var _focus_drawer: PortFocusDrawer = null
var _accounting_modal: AccountingModal = null
var _placeholder_modal: Control = null
var _placeholder_title_lbl: Label = null
var _toast_panel: PanelContainer = null
var _toast_lbl: Label = null
var _toast_timer: float = 0.0
var _last_accounting_refresh_day: int = -1

var _view_mode: String = VIEW_SEAMAP
var _current_city_id: String = ""
var _active_modal_id: String = ""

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

	_build_placeholder_modal(_modal_stage)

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

	var body_lbl := Label.new()
	body_lbl.name = "PlaceholderModalBody"
	body_lbl.text = "此功能模組將於後續批次開放，目前為左中區互斥預留視窗。"
	body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_lbl.add_theme_font_size_override("font_size", 15)
	body_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(body_lbl)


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
	_toast_lbl.add_theme_font_override("font", _tb.bold_font())
	_toast_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	_toast_panel.add_child(_toast_lbl)


func show_toast(msg: String) -> void:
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
	if _focus_drawer != null and _focus_drawer.visible:
		_focus_drawer.refresh()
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
					if _dragging_node_id.is_empty() and not _pointer_dragged and mb.button_index == MOUSE_BUTTON_LEFT:
						var wp_up: Vector2 = _map_canvas.get_local_mouse_position()
						var badge_hit: Dictionary = _map_canvas.find_badge_at_pos(wp_up)
						if not badge_hit.is_empty():
							select_node(String(badge_hit["node_id"]), PortFocusDrawer.TAB_FLEETS)
						else:
							var hit: String = _map_canvas.find_node_at_pos(wp_up)
							select_node(hit)
					_pointer_down = false
					_dragging_node_id = ""

	elif event is InputEventMouseMotion and _pointer_down:
		var mm: InputEventMouseMotion = event as InputEventMouseMotion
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
	if _placeholder_modal == null:
		return
	_active_modal_id = modal_id
	if _placeholder_title_lbl != null:
		_placeholder_title_lbl.text = String(PLACEHOLDER_MODAL_TITLES.get(modal_id, "功能視窗"))
	_placeholder_modal.visible = true


func close_active_modal() -> void:
	_active_modal_id = ""
	if _accounting_modal != null and _accounting_modal.visible:
		_accounting_modal.close_modal()
	if _placeholder_modal != null:
		_placeholder_modal.visible = false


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


func _on_fleet_sidebar_selected(_fleet_id: String) -> void:
	if _focus_drawer != null and _focus_drawer.visible:
		_focus_drawer.refresh()


func _on_sidebar_modal_requested(modal_id: String) -> void:
	open_exclusive_modal(modal_id)


func _on_sidebar_good_focused(good_id: String) -> void:
	if _session != null and not good_id.is_empty():
		show_toast("已聚焦貨物：%s" % _session.good_name_zh(good_id))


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


func get_fleet_sidebar() -> FleetSidebar:
	return _fleet_sidebar


func get_modal_stage() -> Control:
	return _modal_stage


func get_placeholder_modal() -> Control:
	return _placeholder_modal


func get_city_view_slot() -> Control:
	return _city_view_slot


func get_focus_drawer() -> PortFocusDrawer:
	return _focus_drawer


func get_accounting_modal() -> AccountingModal:
	return _accounting_modal


func is_calibration_bar_visible() -> bool:
	return _cal_bar != null and _cal_bar.visible

