extends Control
## M6 世界大海圖主畫面（1920×1080 無底欄設計）：
## 1. 頂部全寬狀態列（嘉靖紀年節氣、庫銀、在航／總船隊、帳房鈕、暫停/1x/2x/3x、系統選單）；
## 2. Camera2D 拖曳／WASD／滾輪縮放，開局自動對焦玩家母港（香港）；
## 3. F12 開發者海圖座標校準模式（拖曳 22 節點並一鍵寫回 sea_map_layout.json）；
## 4. 右側預留批次二焦點抽屜掛載位置（批次一先顯示輕量節點／港口摘要浮卡）。

const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")
const Fleet = preload("res://core/shipping/fleet.gd")

const MAIN_MENU_SCENE_PATH: String = "res://ui/main_menu/main_menu.tscn"
const DRAG_CLICK_THRESHOLD_PX: float = 6.0
const ZOOM_STEP_FACTOR: float = 1.12
const MSEC_PER_SEC: float = 1000.0
const TOAST_DURATION_SEC: float = 2.8
const PREVIEW_CARD_WIDTH: float = 430.0
const CALIBRATION_BAR_Y: float = 64.0

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _session: GameSession = null

var _map_canvas: SeaMapCanvas = null
var _camera: Camera2D = null
var _hud_layer: CanvasLayer = null
var _top_bar: TopHudBar = null
var _cal_bar: PanelContainer = null
var _preview_card: PanelContainer = null
var _preview_title: Label = null
var _preview_body: Label = null
var _toast_panel: PanelContainer = null
var _toast_lbl: Label = null
var _toast_timer: float = 0.0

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
	_top_bar.refresh(_session)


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
	_top_bar.return_to_menu_requested.connect(_on_return_to_menu)
	_top_bar.quit_game_requested.connect(_on_quit_game)

	_build_calibration_bar(hud_root)
	_build_preview_card(hud_root)
	_build_toast_banner(hud_root)


func _build_calibration_bar(hud_root: Control) -> void:
	_cal_bar = PanelContainer.new()
	_cal_bar.name = "F12CalibrationBar"
	_cal_bar.visible = false
	_cal_bar.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	_cal_bar.offset_top = CALIBRATION_BAR_Y
	_cal_bar.offset_bottom = CALIBRATION_BAR_Y + 52.0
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


func _build_preview_card(hud_root: Control) -> void:
	_preview_card = PanelContainer.new()
	_preview_card.name = "NodePreviewCard"
	_preview_card.visible = false
	_preview_card.anchor_left = 1.0
	_preview_card.anchor_right = 1.0
	_preview_card.anchor_top = 0.0
	_preview_card.anchor_bottom = 0.0
	_preview_card.offset_left = -(PREVIEW_CARD_WIDTH + 18.0)
	_preview_card.offset_right = -18.0
	_preview_card.offset_top = 74.0
	_preview_card.offset_bottom = 390.0
	_preview_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_preview_card)
	hud_root.add_child(_preview_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	_preview_card.add_child(vb)

	var header := HBoxContainer.new()
	vb.add_child(header)

	_preview_title = Label.new()
	_preview_title.name = "PreviewTitleLabel"
	_preview_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview_title.add_theme_font_override("font", _tb.bold_font())
	_preview_title.add_theme_font_size_override("font_size", 24)
	_preview_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	header.add_child(_preview_title)

	var btn_x := Button.new()
	btn_x.text = "✕"
	btn_x.custom_minimum_size = Vector2(36.0, 34.0)
	_tb.style_secondary_button(btn_x)
	btn_x.pressed.connect(func() -> void: select_node(""))
	header.add_child(btn_x)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 2.0)
	div.color = _assets.color_of("bronze_gold")
	vb.add_child(div)

	_preview_body = Label.new()
	_preview_body.name = "PreviewBodyLabel"
	_preview_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tb.apply_numeric_font(_preview_body)
	_preview_body.add_theme_font_size_override("font_size", 16)
	_preview_body.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	vb.add_child(_preview_body)


func _build_toast_banner(hud_root: Control) -> void:
	_toast_panel = PanelContainer.new()
	_toast_panel.name = "ToastBanner"
	_toast_panel.visible = false
	_toast_panel.anchor_left = 0.5
	_toast_panel.anchor_right = 0.5
	_toast_panel.anchor_top = 0.0
	_toast_panel.anchor_bottom = 0.0
	_toast_panel.offset_left = -260.0
	_toast_panel.offset_right = 260.0
	_toast_panel.offset_top = 74.0
	_toast_panel.offset_bottom = 122.0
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

	# WASD / 方向鍵鏡頭平移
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


func refresh_ui() -> void:
	if _top_bar != null:
		_top_bar.refresh(_session)
	if _map_canvas != null:
		_map_canvas.refresh_fleets()
	var sel: String = _map_canvas.selected_node_id() if _map_canvas != null else ""
	if not sel.is_empty():
		_refresh_preview_card(sel)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
		var ke: InputEventKey = event as InputEventKey
		if ke.keycode == KEY_F12:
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
						var hit: String = _map_canvas.find_node_at_pos(_map_canvas.get_local_mouse_position())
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


func select_node(node_id: String) -> void:
	if _map_canvas != null:
		_map_canvas.set_selected_node(node_id)
	if node_id.is_empty():
		if _preview_card != null:
			_preview_card.visible = false
		return
	_refresh_preview_card(node_id)
	if _preview_card != null:
		_preview_card.visible = true


func _refresh_preview_card(node_id: String) -> void:
	if _session == null or _preview_title == null or _preview_body == null:
		return
	var groups: Dictionary = _session.fleets_by_discrete_node()
	var grp: Dictionary = groups.get(node_id, {"player_fleets": [], "merchant_fleets": [], "hostile_fleets": []})
	var p_cnt: int = (grp["player_fleets"] as Array).size()
	var m_cnt: int = (grp["merchant_fleets"] as Array).size()

	if _session.is_port_node(node_id):
		var ps: Dictionary = _session.get_port_summary(node_id)
		var depth_zh: String = "深水港" if String(ps.get("harbor_depth", "")) == "deep" else "淺水港"
		var sy_map: Dictionary = {"small": "小型船廠", "medium": "中型船廠", "large": "大型船廠"}
		var sy_zh: String = String(sy_map.get(String(ps.get("shipyard_tier", "small")), "小型船廠"))
		_preview_title.text = "%s（Lv%d %s）" % [
			String(ps.get("name_zh", node_id)),
			int(ps.get("tier", 1)),
			String(ps.get("tier_label", "商港")),
		]
		var p_names: PackedStringArray = PackedStringArray()
		for fl_v in grp["player_fleets"]:
			var fl: Fleet.FleetInstance = fl_v
			p_names.append(_session.ship_name_zh(String(fl.ships[0]["ship_type_id"])))
		var p_line: String = "（%s）" % "、".join(p_names) if not p_names.is_empty() else ""
		_preview_body.text = (
			"港口水文：%s ｜ 船塢：%s\n"
			+ "城內人口：%d 人（總床位 %d）\n"
			+ "落成建築：住宅 %d 棟 ＋ 工坊 %d 座\n"
			+ "當前急單數：%d 筆\n"
			+ "停泊／周邊船隊：我方 %d 支%s ｜ AI 商號 %d 支\n\n"
			+ "【M6 批次二即將開放】右側雙價市場買賣、急單溢價統銷與一鍵派船出航抽屜。"
		) % [
			depth_zh, sy_zh,
			int(ps.get("population", 0)), int(ps.get("beds", 0)),
			int(ps.get("housing_count", 0)), int(ps.get("workshop_count", 0)),
			int(ps.get("buy_order_count", 0)),
			p_cnt, p_line, m_cnt,
		]
	else:
		_preview_title.text = "%s（海上航道節點）" % _session.node_name_zh(node_id)
		_preview_body.text = (
			"節點型別：離散海上航道要衝\n"
			+ "鄰近在途船隊：我方 %d 支 ｜ AI 商號 %d 支\n\n"
			+ "點選【我方 ×N】或港口地標可於批次二展開船隊調度清單。"
		) % [p_cnt, m_cnt]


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
	show_toast("帳房財務損益報表視窗將於 M6 批次三接通")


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


func get_preview_card() -> PanelContainer:
	return _preview_card


func is_calibration_bar_visible() -> bool:
	return _cal_bar != null and _cal_bar.visible
