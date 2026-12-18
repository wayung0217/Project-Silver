extends Control
## M6 / G6B 遊戲啟動主選單：
## 背景為緩慢平滑巡航的 3200×2400 東亞古海圖底板，前景為做舊烏木青銅標題框《白銀世紀》
## 與垂直排列之 6 顆立體斜角按鈕（啟用開始新遊戲開局設置、繼續最新存檔、載入遊戲與離開遊戲）。

const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")
const SaveLoadModal = preload("res://ui/common/save_load_modal.gd")

const WORLD_MAP_SCENE_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const CRUISE_SPEED_X_FALLBACK: float = 22.0
const CRUISE_SPEED_Y_FALLBACK: float = 10.0
const MENU_CARD_MIN_WIDTH: float = 470.0
const BUTTON_WIDTH: float = 340.0
const BUTTON_HEIGHT: float = 64.0
const TITLE_FONT_SIZE: int = 56
const SUBTITLE_FONT_SIZE: int = 20
const BTN_FONT_SIZE: int = 22
const FOOT_FONT_SIZE: int = 14

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _save_mgr: SaveSlotManager = null

var _bg_map: TextureRect = null
var _cruise_time: float = 0.0
var _map_w: float = 3200.0
var _map_h: float = 2400.0
var _cruise_vx: float = CRUISE_SPEED_X_FALLBACK
var _cruise_vy: float = CRUISE_SPEED_Y_FALLBACK

var _buttons: Dictionary = {}
var _status_label: Label = null
var _continue_summary_lbl: Label = null
var _setup_modal: NewGameSetupModal = null
var _load_modal: SaveLoadModal = null
var _latest_save_meta: Dictionary = {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_assets = UiRegistry.get_assets()
	_tb = UiRegistry.get_theme_builder()
	_save_mgr = UiRegistry.get_save_manager()
	theme = _tb.theme()

	var pre_stats: Dictionary = _assets.preload_all_44_assets()
	_load_cruise_params()
	_build_ui(pre_stats)
	refresh_continue_state()


func _load_cruise_params() -> void:
	var gs := GameSession.new()
	var lay: Dictionary = gs.layout()
	_map_w = float(int(lay.get("map_width", 3200)))
	_map_h = float(int(lay.get("map_height", 2400)))
	_cruise_vx = float(int(lay.get("menu_cruise_speed_x_px", 22)))
	_cruise_vy = float(int(lay.get("menu_cruise_speed_y_px", 10)))


func _build_ui(pre_stats: Dictionary) -> void:
	# 1. 3200×2400 東亞古海圖巡航底圖
	var bg_layer := Control.new()
	bg_layer.name = "BgCruiseLayer"
	bg_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg_layer.clip_contents = true
	add_child(bg_layer)

	_bg_map = TextureRect.new()
	_bg_map.name = "SeaMapBackdrop"
	_bg_map.texture = _assets.get_texture("Sea_Map_EastAsia_Base")
	_bg_map.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_bg_map.stretch_mode = TextureRect.STRETCH_SCALE
	_bg_map.size = Vector2(_map_w, _map_h)
	_bg_map.position = Vector2(-560.0, -560.0)
	bg_layer.add_child(_bg_map)

	# 淡墨宣紙柔和壓邊遮罩，突顯中央標題卡片
	var wash := ColorRect.new()
	wash.name = "ParchmentVignette"
	wash.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	wash.color = Color(0.16, 0.13, 0.11, 0.30)
	wash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(wash)

	var menu_shadow := Panel.new()
	menu_shadow.name = "MenuCardDropShadow"
	menu_shadow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var ms_sb := StyleBoxFlat.new()
	ms_sb.bg_color = Color(0.08, 0.06, 0.05, 0.90)
	ms_sb.corner_radius_top_left = 6
	ms_sb.corner_radius_top_right = 6
	ms_sb.corner_radius_bottom_left = 6
	ms_sb.corner_radius_bottom_right = 6
	ms_sb.shadow_color = Color(0.071, 0.055, 0.043, 0.55)
	ms_sb.shadow_size = 18
	ms_sb.shadow_offset = Vector2(6.0, 8.0)
	menu_shadow.add_theme_stylebox_override("panel", ms_sb)
	add_child(menu_shadow)

	# 2. 置中立體做舊烏木青銅卡片
	var center := CenterContainer.new()
	center.name = "CenterContainer"
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var card := PanelContainer.new()
	card.name = "MenuCard"
	card.custom_minimum_size = Vector2(MENU_CARD_MIN_WIDTH, 0.0)
	_tb.style_parchment_panel(card)
	_tb.attach_parchment_surface(card, 5.0)
	center.add_child(card)

	card.item_rect_changed.connect(func() -> void:
		if is_instance_valid(menu_shadow) and is_instance_valid(card) and card.size.x > 4.0:
			menu_shadow.global_position = card.global_position + Vector2(1.0, 1.0)
			menu_shadow.size = Vector2(maxf(2.0, card.size.x - 2.0), maxf(2.0, card.size.y - 2.0)))

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 6)
	margin.add_theme_constant_override("margin_right", 6)
	margin.add_theme_constant_override("margin_top", 4)
	margin.add_theme_constant_override("margin_bottom", 2)
	card.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 14)
	margin.add_child(vbox)

	var seal_lbl := Label.new()
	seal_lbl.text = "大 明 嘉 靖 ・ 東 亞 航 海 商 貿 錄"
	seal_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	seal_lbl.add_theme_font_size_override("font_size", 16)
	seal_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	vbox.add_child(seal_lbl)

	var title_lbl := Label.new()
	title_lbl.name = "GameTitleLabel"
	title_lbl.text = "《白銀世紀》"
	title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title_lbl.add_theme_font_override("font", _tb.bold_font())
	title_lbl.add_theme_font_size_override("font_size", TITLE_FONT_SIZE)
	title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	vbox.add_child(title_lbl)

	var sub_lbl := Label.new()
	sub_lbl.text = "Project-Silver · 十六城全圖經濟核心已就緒"
	sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub_lbl.add_theme_font_size_override("font_size", SUBTITLE_FONT_SIZE)
	sub_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vbox.add_child(sub_lbl)

	var sep := ColorRect.new()
	sep.custom_minimum_size = Vector2(0.0, 2.0)
	sep.color = _assets.color_of("bronze_gold")
	vbox.add_child(sep)

	var btn_box := VBoxContainer.new()
	btn_box.name = "MenuButtons"
	btn_box.add_theme_constant_override("separation", 10)
	vbox.add_child(btn_box)

	var specs: Array = [
		{"id": "new_game", "text": "開始新遊戲", "enabled": true, "primary": true},
		{"id": "continue", "text": "繼續遊戲（尚無存檔）", "enabled": false, "primary": false},
		{"id": "load_game", "text": "載入遊戲", "enabled": true, "primary": false},
		{"id": "options", "text": "遊戲選項（暫未開放）", "enabled": false, "primary": false},
		{"id": "mods", "text": "模組管理（暫未開放）", "enabled": false, "primary": false},
		{"id": "quit", "text": "離開遊戲", "enabled": true, "primary": false},
	]
	for spec_v in specs:
		var spec: Dictionary = spec_v
		var bid: String = String(spec["id"])
		var btn := Button.new()
		btn.name = "Btn_" + bid
		btn.text = String(spec["text"])
		btn.custom_minimum_size = Vector2(BUTTON_WIDTH, BUTTON_HEIGHT)
		btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		btn.disabled = not bool(spec["enabled"])
		btn.add_theme_font_override("font", _tb.bold_font())
		btn.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
		if bool(spec["primary"]):
			_tb.style_primary_button(btn, null, "full")
		else:
			_tb.style_secondary_button(btn, null, "full")
		btn_box.add_child(btn)
		_buttons[bid] = btn

	(_buttons["new_game"] as Button).pressed.connect(open_setup_modal)
	(_buttons["continue"] as Button).pressed.connect(_on_continue_pressed)
	(_buttons["load_game"] as Button).pressed.connect(open_load_modal)
	(_buttons["quit"] as Button).pressed.connect(_on_quit_pressed)

	_continue_summary_lbl = Label.new()
	_continue_summary_lbl.name = "ContinueSummaryLabel"
	_continue_summary_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_continue_summary_lbl.visible = false
	_continue_summary_lbl.add_theme_font_size_override("font_size", 13)
	_continue_summary_lbl.add_theme_color_override("font_color", _assets.color_of("jade_profit"))
	_tb.apply_numeric_font(_continue_summary_lbl)
	vbox.add_child(_continue_summary_lbl)

	_status_label = Label.new()
	_status_label.name = "AssetStatusLabel"
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_label.add_theme_font_size_override("font_size", FOOT_FONT_SIZE)
	_status_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_status_label.text = "標準美術熱插拔：%d/%d（真PNG %d ｜ 佔位 %d）｜ 字型：%s" % [
		int(pre_stats["total"]),
		int(pre_stats["total"]),
		int(pre_stats["png_count"]),
		int(pre_stats["procedural_count"]),
		"思源宋體" if _tb.font_source() == "cached_noto_serif" else "系統明體回退",
	]
	vbox.add_child(_status_label)

	_setup_modal = NewGameSetupModal.new()
	_setup_modal.name = "NewGameSetupModal"
	add_child(_setup_modal)
	_setup_modal.setup(_assets, _tb)
	_setup_modal.launch_requested.connect(_on_setup_launch_requested)

	_load_modal = SaveLoadModal.new()
	_load_modal.name = "MainMenuLoadModal"
	add_child(_load_modal)
	_load_modal.setup(_assets, _tb, _save_mgr)
	_load_modal.load_completed.connect(_on_modal_load_completed)
	_load_modal.slots_changed.connect(refresh_continue_state)
	_load_modal.modal_closed.connect(refresh_continue_state)


func _process(delta: float) -> void:
	if _bg_map == null:
		return
	_cruise_time += delta
	var view_sz: Vector2 = get_viewport_rect().size
	var span_x: float = maxf(64.0, _map_w - view_sz.x)
	var span_y: float = maxf(64.0, _map_h - view_sz.y)
	var phase_x: float = 0.5 + 0.5 * sin(_cruise_time * (_cruise_vx / span_x))
	var phase_y: float = 0.5 + 0.5 * cos(_cruise_time * (_cruise_vy / span_y))
	_bg_map.position = Vector2(-span_x * phase_x, -span_y * phase_y)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
		if (event as InputEventKey).keycode == KEY_ESCAPE:
			if _load_modal != null and _load_modal.visible:
				_load_modal.close_modal()
				get_viewport().set_input_as_handled()
				return
			if _setup_modal != null and _setup_modal.visible:
				_setup_modal.close_modal()
				get_viewport().set_input_as_handled()
				return


func get_menu_buttons() -> Dictionary:
	return _buttons


func get_setup_modal() -> NewGameSetupModal:
	return _setup_modal


func get_load_modal() -> SaveLoadModal:
	return _load_modal


func get_continue_summary_text() -> String:
	return _continue_summary_lbl.text if (_continue_summary_lbl != null and _continue_summary_lbl.visible) else ""


func refresh_continue_state() -> void:
	_save_mgr = UiRegistry.get_save_manager()
	_latest_save_meta = _save_mgr.get_latest_valid_save() if _save_mgr != null else {}
	var btn_cont: Button = _buttons.get("continue", null) as Button
	if _latest_save_meta.is_empty():
		if btn_cont != null:
			btn_cont.disabled = true
			btn_cont.text = "繼續遊戲（尚無存檔）"
		if _continue_summary_lbl != null:
			_continue_summary_lbl.visible = false
			_continue_summary_lbl.text = ""
	else:
		if btn_cont != null:
			btn_cont.disabled = false
			btn_cont.text = "繼續遊戲"
		if _continue_summary_lbl != null:
			var firm_s: String = String(_latest_save_meta.get("firm_name", "大明海商"))
			var day_i: int = int(_latest_save_meta.get("day_index", 1))
			var home_s: String = String(_latest_save_meta.get("home_port_name_zh", "香港"))
			_continue_summary_lbl.text = "最近存檔：%s · 第%d日（%s）" % [firm_s, day_i, home_s]
			_continue_summary_lbl.visible = true


func open_setup_modal() -> void:
	if _load_modal != null and _load_modal.visible:
		_load_modal.close_modal()
	if _setup_modal != null:
		_setup_modal.open_modal(true)


func open_load_modal() -> void:
	_save_mgr = UiRegistry.get_save_manager()
	if _setup_modal != null and _setup_modal.visible:
		_setup_modal.close_modal()
	if _load_modal != null:
		_load_modal.open_modal(SaveLoadModal.MODE_LOAD, null, {}, false)


func start_new_game_session(seed_override: int = -1, overrides: Dictionary = {}) -> Dictionary:
	var session := GameSession.new()
	var res: Dictionary = session.start_new_game(seed_override, overrides)
	if not bool(res.get("ok", false)):
		if _status_label != null:
			_status_label.text = "開局失敗：%s" % String(res.get("error", ""))
		return res
	UiRegistry.set_session(session)
	return {"ok": true, "session": session}


func launch_from_setup(seed_val: int, overrides: Dictionary = {}) -> Dictionary:
	if _status_label != null:
		_status_label.text = "正在點校十六城戶籍、海圖與母港倉廩……"
	var res: Dictionary = start_new_game_session(seed_val, overrides)
	if not bool(res.get("ok", false)):
		return res
	if _setup_modal != null:
		_setup_modal.visible = false
	_switch_to_world_map()
	return res


func continue_latest_save() -> Dictionary:
	refresh_continue_state()
	if _latest_save_meta.is_empty() or _save_mgr == null:
		return {"ok": false, "error": "尚無可繼續的合法存檔"}
	var sid: String = String(_latest_save_meta.get("slot_id", ""))
	var session := GameSession.new()
	var res: Dictionary = _save_mgr.load_from_slot(session, sid)
	if not bool(res.get("ok", false)):
		if _status_label != null:
			_status_label.text = "繼續遊戲失敗：%s" % String(res.get("error", ""))
		return res
	UiRegistry.set_session(session)
	_switch_to_world_map()
	return {"ok": true, "slot_id": sid, "session": session}


func _on_setup_launch_requested(seed_val: int, overrides: Dictionary) -> void:
	launch_from_setup(seed_val, overrides)


func _on_continue_pressed() -> void:
	continue_latest_save()


func _on_modal_load_completed(_slot_id: String, res: Dictionary) -> void:
	var loaded_sess: GameSession = res.get("session", null) as GameSession
	if loaded_sess == null or not loaded_sess.is_ready():
		return
	UiRegistry.set_session(loaded_sess)
	if _load_modal != null:
		_load_modal.visible = false
	_switch_to_world_map()


func _switch_to_world_map() -> void:
	if is_inside_tree() and get_tree() != null and get_tree().current_scene != null:
		get_tree().change_scene_to_file(WORLD_MAP_SCENE_PATH)


func _on_quit_pressed() -> void:
	if is_inside_tree() and get_tree() != null:
		get_tree().quit()
