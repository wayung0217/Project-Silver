extends Control
## M6 / G6B 遊戲啟動主選單：
## 背景為緩慢平滑巡航的 3200×2400 東亞古海圖底板，前景為做舊烏木青銅標題框《白銀世紀》
## 與垂直排列之 6 顆立體斜角按鈕（啟用開始新遊戲開局設置、繼續最新存檔、載入遊戲與離開遊戲）。

const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")
const SaveLoadModal = preload("res://ui/common/save_load_modal.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIAudioSettingsGrid = preload("res://ui/components/ui_audio_settings_grid.gd")
const AIAuditLogger = preload("res://ui/services/ai_audit_logger.gd")

const WORLD_MAP_SCENE_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const CRUISE_SPEED_X_FALLBACK: float = 22.0
const CRUISE_SPEED_Y_FALLBACK: float = 10.0
const MENU_CARD_MIN_WIDTH: float = 544.0
const BUTTON_WIDTH: float = 344.0
const BUTTON_HEIGHT: float = 56.0
const BTN_FONT_SIZE: int = 20
const FOOT_FONT_SIZE: int = 13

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
var _menu_card: PanelContainer = null
var _menu_vbox: VBoxContainer = null
var _hero_plaque: TextureRect = null
var _menu_btn_box: VBoxContainer = null
var _status_label: Label = null
var _continue_summary_lbl: Label = null
var _setup_modal: NewGameSetupModal = null
var _load_modal: SaveLoadModal = null
var _audio_modal: Control = null
var _audio_backdrop: ColorRect = null
var _audio_card: PanelContainer = null
var _audio_grid: UIAudioSettingsGrid = null
var _latest_save_meta: Dictionary = {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_assets = UiRegistry.get_assets()
	_tb = UiRegistry.get_theme_builder()
	_save_mgr = UiRegistry.get_save_manager()
	theme = _tb.theme()

	var pre_stats: Dictionary = _assets.preload_all_assets()
	_load_cruise_params()
	_build_ui(pre_stats)
	refresh_continue_state()
	if not resized.is_connected(_apply_viewport_fit):
		resized.connect(_apply_viewport_fit)
	_apply_viewport_fit()
	AudioSvc.enter_main_menu_static()


func _apply_viewport_fit() -> void:
	if _menu_card == null:
		return
	var vh: float = size.y if size.y > 1.0 else (get_viewport_rect().size.y if is_inside_tree() else 1080.0)
	var compact: bool = (vh < 780.0)
	if _hero_plaque != null:
		_hero_plaque.custom_minimum_size = Vector2(360.0, 136.0) if compact else Vector2(456.0, 173.0)
	if _menu_vbox != null:
		_menu_vbox.add_theme_constant_override("separation", 8 if compact else 12)
	if _menu_btn_box != null:
		_menu_btn_box.add_theme_constant_override("separation", 7 if compact else 10)
	var btn_h: float = 46.0 if compact else BUTTON_HEIGHT
	for bid_v in _buttons.keys():
		var b: Button = _buttons[bid_v] as Button
		if b != null:
			b.custom_minimum_size = Vector2(BUTTON_WIDTH, btn_h)
	_menu_card.custom_minimum_size = Vector2(480.0 if compact else MENU_CARD_MIN_WIDTH, 0.0)
	_menu_card.reset_size()


func _load_cruise_params() -> void:
	var gs := GameSession.new()
	var lay: Dictionary = gs.layout()
	_map_w = float(int(lay.get("map_width", 3200)))
	_map_h = float(int(lay.get("map_height", 2400)))
	_cruise_vx = float(int(lay.get("menu_cruise_speed_x_px", 22)))
	_cruise_vy = float(int(lay.get("menu_cruise_speed_y_px", 10)))


func _build_ui(_pre_stats: Dictionary) -> void:
	# 1. 3200×2400 東亞古海圖巡航底圖（保留為首個 TextureRect 供煙霧測試核對）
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
	_bg_map.add_to_group("ui_decorative")
	bg_layer.add_child(_bg_map)

	# 暖深墨柔和壓邊遮罩，突顯中央標題烏木青銅主框
	var wash := ColorRect.new()
	wash.name = "ParchmentVignette"
	wash.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	wash.color = Color(0.055, 0.039, 0.027, 0.34)
	wash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	wash.add_to_group("ui_decorative")
	add_child(wash)

	var menu_shadow := Panel.new()
	menu_shadow.name = "MenuCardDropShadow"
	menu_shadow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	menu_shadow.add_to_group("ui_decorative")
	var ms_sb := StyleBoxFlat.new()
	ms_sb.bg_color = Color(0.071, 0.055, 0.043, 0.88)
	ms_sb.corner_radius_top_left = 6
	ms_sb.corner_radius_top_right = 6
	ms_sb.corner_radius_bottom_left = 6
	ms_sb.corner_radius_bottom_right = 6
	ms_sb.shadow_color = Color(0.071, 0.055, 0.043, 0.56)
	ms_sb.shadow_size = 20
	ms_sb.shadow_offset = Vector2(6.0, 10.0)
	menu_shadow.add_theme_stylebox_override("panel", ms_sb)
	add_child(menu_shadow)

	# 2. 置中立體做舊烏木青銅主選單框（嚴守 safe_inset >= 34）
	var center := CenterContainer.new()
	center.name = "CenterContainer"
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var card := PanelContainer.new()
	card.name = "MenuCard"
	card.custom_minimum_size = Vector2(MENU_CARD_MIN_WIDTH, 0.0)
	card.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_Panel_Drawer_Main", [42, 42, 38, 38]))
	center.add_child(card)
	_menu_card = card

	card.item_rect_changed.connect(func() -> void:
		if is_instance_valid(menu_shadow) and is_instance_valid(card) and card.size.x > 4.0:
			menu_shadow.global_position = card.global_position + Vector2(2.0, 2.0)
			menu_shadow.size = Vector2(maxf(2.0, card.size.x - 4.0), maxf(2.0, card.size.y - 4.0)))

	var vbox := VBoxContainer.new()
	vbox.name = "MenuCardVBox"
	vbox.add_theme_constant_override("separation", 12)
	card.add_child(vbox)
	_menu_vbox = vbox

	var hero_plaque := TextureRect.new()
	hero_plaque.name = "HeroTitlePlaque"
	hero_plaque.texture = _assets.get_texture("UI_Plaque_MainMenu_HeroTitle")
	hero_plaque.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	hero_plaque.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	hero_plaque.custom_minimum_size = Vector2(456.0, 173.0)
	hero_plaque.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	hero_plaque.add_to_group("ui_decorative")
	vbox.add_child(hero_plaque)
	_hero_plaque = hero_plaque

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 10, 4)
	vbox.add_child(top_div)

	var btn_box := VBoxContainer.new()
	btn_box.name = "MenuButtons"
	btn_box.add_theme_constant_override("separation", 10)
	vbox.add_child(btn_box)
	_menu_btn_box = btn_box

	var specs: Array = [
		{"id": "new_game", "text": "開始新遊戲", "enabled": true, "primary": true, "tip": "建立新商號並開啟東亞海貿旅程"},
		{"id": "continue", "text": "繼續遊戲", "enabled": false, "primary": false, "tip": "尚無可繼續的存檔"},
		{"id": "load_game", "text": "載入遊戲", "enabled": true, "primary": false, "tip": "瀏覽並載入既有航海存檔"},
		{"id": "options", "text": "選項設定", "enabled": true, "primary": false, "tip": "調整音訊音量與開發者工具"},
		{"id": "mods", "text": "模組管理", "enabled": false, "primary": false, "tip": "外部商貿擴充管理（尚未開放）"},
		{"id": "quit", "text": "離開遊戲", "enabled": true, "primary": false, "tip": "關閉《白銀世紀》"},
	]
	for spec_v in specs:
		var spec: Dictionary = spec_v
		var bid: String = String(spec["id"])
		var btn := Button.new()
		btn.name = "Btn_" + bid
		btn.text = String(spec["text"])
		btn.tooltip_text = String(spec["tip"])
		btn.custom_minimum_size = Vector2(BUTTON_WIDTH, BUTTON_HEIGHT)
		btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		btn.disabled = not bool(spec["enabled"])
		btn.add_theme_font_override("font", _tb.bold_font())
		btn.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
		if bool(spec["primary"]):
			_tb.style_primary_button(btn, null, "full")
		else:
			_tb.style_secondary_button(btn, null, "full")
			# 低飽和烏木金漆禁用質感：保留木紋層次且文字清晰可辨
			btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(0.72, 0.68, 0.64, 0.96), "full"))
			btn.add_theme_color_override("font_disabled_color", Color("#C9BCA6"))
		UIMotion.attach_button_feedback(btn, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.92))
		btn_box.add_child(btn)
		_buttons[bid] = btn

	(_buttons["new_game"] as Button).pressed.connect(open_setup_modal)
	(_buttons["continue"] as Button).pressed.connect(_on_continue_pressed)
	(_buttons["load_game"] as Button).pressed.connect(open_load_modal)
	(_buttons["options"] as Button).pressed.connect(open_audio_modal)
	(_buttons["quit"] as Button).pressed.connect(_on_quit_pressed)

	_continue_summary_lbl = Label.new()
	_continue_summary_lbl.name = "ContinueSummaryLabel"
	_continue_summary_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_continue_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_continue_summary_lbl.custom_minimum_size = Vector2(BUTTON_WIDTH, 0.0)
	_continue_summary_lbl.visible = false
	_continue_summary_lbl.add_theme_font_size_override("font_size", 14)
	_continue_summary_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	_tb.apply_numeric_font(_continue_summary_lbl)
	vbox.add_child(_continue_summary_lbl)

	_status_label = Label.new()
	_status_label.name = "AssetStatusLabel"
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.visible = false
	_status_label.add_theme_font_size_override("font_size", FOOT_FONT_SIZE)
	_status_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	_status_label.text = ""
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

	_build_audio_modal()


func _build_audio_modal() -> void:
	_audio_modal = Control.new()
	_audio_modal.name = "MainMenuAudioModal"
	_audio_modal.visible = false
	_audio_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_audio_modal.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_audio_modal)

	_audio_backdrop = ColorRect.new()
	_audio_backdrop.name = "MainMenuAudioBackdrop"
	_audio_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_audio_backdrop.color = UIMotion.BACKDROP_COLOR
	_audio_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_audio_modal.add_child(_audio_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_audio_modal.add_child(center)

	_audio_card = PanelContainer.new()
	_audio_card.name = "MainMenuAudioFrame"
	_audio_card.custom_minimum_size = Vector2(680.0, 0.0)
	_audio_card.clip_contents = true
	_audio_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_audio_card)
	center.add_child(_audio_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_audio_card.add_child(vb)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "選項設定", "", true, true)
	plaque.close_requested.connect(close_audio_modal)
	vb.add_child(plaque)

	var div_top := UIInkDivider.new()
	div_top.setup(_assets, 8, 1)
	vb.add_child(div_top)

	var paper := UIPaperGridFrame.new()
	paper.setup(_assets, _tb, [])
	vb.add_child(paper)

	_audio_grid = UIAudioSettingsGrid.new()
	_audio_grid.setup(_assets, _tb, null, false)
	paper.body_container().add_child(_audio_grid)

	var dev_div := UIInkDivider.new()
	dev_div.setup(_assets, 6, 1)
	paper.body_container().add_child(dev_div)

	var dev_hdr := Label.new()
	dev_hdr.name = "DevToolsSectionHeader"
	dev_hdr.text = "開發者工具"
	dev_hdr.add_theme_font_override("font", _tb.bold_font())
	dev_hdr.add_theme_font_size_override("font_size", 15)
	dev_hdr.add_theme_color_override("font_color", Color("#1E1815"))
	paper.body_container().add_child(dev_hdr)

	var dev_row := HBoxContainer.new()
	dev_row.name = "DevAuditLoggerRow"
	dev_row.add_theme_constant_override("separation", 10)
	paper.body_container().add_child(dev_row)

	var btn_toggle := Button.new()
	btn_toggle.name = "BtnToggleAIAuditLogger"
	btn_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_toggle.custom_minimum_size = Vector2(260.0, 34.0)
	btn_toggle.add_theme_font_size_override("font_size", 14)
	UIMotion.attach_button_feedback(btn_toggle)
	btn_toggle.pressed.connect(func() -> void:
		var next_val: bool = not AIAuditLogger.load_enabled_setting()
		AIAuditLogger.save_enabled_setting(next_val)
		var cur_sess: GameSession = UiRegistry.get_session()
		if cur_sess != null:
			cur_sess.set_ai_audit_logger_enabled(next_val, false)
		_refresh_dev_logger_btn(btn_toggle, next_val)
	)
	dev_row.add_child(btn_toggle)
	btn_toggle.set_meta("is_dev_logger_toggle", true)
	_refresh_dev_logger_btn(btn_toggle, AIAuditLogger.load_enabled_setting())

	var btn_open_dir := Button.new()
	btn_open_dir.name = "BtnOpenAuditLogDir"
	btn_open_dir.text = "開啟記錄資料夾"
	btn_open_dir.custom_minimum_size = Vector2(148.0, 34.0)
	btn_open_dir.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_open_dir, [12, 4], "regular")
	UIMotion.attach_button_feedback(btn_open_dir)
	btn_open_dir.pressed.connect(func() -> void:
		AIAuditLogger.open_log_directory()
	)
	dev_row.add_child(btn_open_dir)

	var btn_copy_path := Button.new()
	btn_copy_path.name = "BtnCopyAuditLogPath"
	btn_copy_path.text = "複製路徑"
	btn_copy_path.custom_minimum_size = Vector2(96.0, 34.0)
	btn_copy_path.add_theme_font_size_override("font_size", 14)
	btn_copy_path.tooltip_text = "將記錄資料夾路徑複製至剪貼簿"
	_tb.style_secondary_button(btn_copy_path, [10, 4], "regular")
	UIMotion.attach_button_feedback(btn_copy_path)
	btn_copy_path.pressed.connect(func() -> void:
		var path_txt: String = AIAuditLogger.get_log_dir_display_path()
		if DisplayServer.get_name() != "headless":
			DisplayServer.clipboard_set(path_txt)
		btn_copy_path.text = "已複製"
		var pl: Label = _audio_card.find_child("AuditLogPathLabel", true, false) as Label if _audio_card != null else null
		if pl != null:
			pl.text = "記錄位置：%s" % path_txt.replace("/", " › ")
	)
	dev_row.add_child(btn_copy_path)

	var audit_path_lbl := Label.new()
	audit_path_lbl.name = "AuditLogPathLabel"
	audit_path_lbl.text = "記錄位置：%s" % AIAuditLogger.get_log_dir_display_path().replace("/", " › ")
	audit_path_lbl.tooltip_text = AIAuditLogger.get_log_dir_display_path()
	audit_path_lbl.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	audit_path_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	audit_path_lbl.add_theme_font_size_override("font_size", 12)
	audit_path_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	paper.body_container().add_child(audit_path_lbl)

	var dev_desc := Label.new()
	dev_desc.name = "DevAuditLoggerDesc"
	dev_desc.text = "開啟後將低耗能記錄本局各家同行商號決策與每 30 日銀兩對帳，供事後分析商戰與驗算防作弊。"
	dev_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	dev_desc.add_theme_font_size_override("font_size", 12)
	dev_desc.add_theme_color_override("font_color", Color("#5C4938"))
	paper.body_container().add_child(dev_desc)

	var foot := HBoxContainer.new()
	foot.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_child(foot)

	var btn_done := Button.new()
	btn_done.name = "BtnAudioDone"
	btn_done.text = "完成"
	btn_done.custom_minimum_size = Vector2(144.0, 38.0)
	btn_done.add_theme_font_override("font", _tb.bold_font())
	btn_done.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(btn_done, [14, 6], "full")
	UIMotion.attach_button_feedback(btn_done)
	btn_done.pressed.connect(close_audio_modal)
	foot.add_child(btn_done)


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
			if _audio_modal != null and _audio_modal.visible:
				close_audio_modal()
				get_viewport().set_input_as_handled()
				return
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


func set_preview_continue_summary(summary_text: String) -> void:
	if _continue_summary_lbl == null:
		return
	var txt: String = summary_text.strip_edges()
	_continue_summary_lbl.text = txt
	_continue_summary_lbl.visible = not txt.is_empty()


func refresh_continue_state() -> void:
	_save_mgr = UiRegistry.get_save_manager()
	_latest_save_meta = _save_mgr.get_latest_valid_save() if _save_mgr != null else {}
	var btn_cont: Button = _buttons.get("continue", null) as Button
	if _latest_save_meta.is_empty():
		var bad_cnt: int = _save_mgr.count_incompatible_or_corrupt_saves() if _save_mgr != null else 0
		if btn_cont != null:
			btn_cont.disabled = true
			btn_cont.text = "繼續遊戲"
			btn_cont.tooltip_text = (
				"既有存檔（%d 筆）與目前版本資料不符，請點「載入遊戲」檢視或清理" % bad_cnt
				if bad_cnt > 0
				else "尚無可繼續的存檔"
			)
			UIMotion.sync_button_state(btn_cont)
		if _continue_summary_lbl != null:
			if bad_cnt > 0:
				_continue_summary_lbl.text = "尚無相容存檔（%d 筆舊檔可於載入遊戲檢視）" % bad_cnt
				_continue_summary_lbl.visible = true
			else:
				_continue_summary_lbl.visible = false
				_continue_summary_lbl.text = ""
	else:
		if btn_cont != null:
			btn_cont.disabled = false
			btn_cont.text = "繼續遊戲"
			btn_cont.tooltip_text = "讀取最近一次保存之航海帳冊"
			UIMotion.sync_button_state(btn_cont)
		if _continue_summary_lbl != null:
			var firm_s: String = String(_latest_save_meta.get("firm_name", "大明海商"))
			var day_i: int = int(_latest_save_meta.get("day_display", maxi(0, int(_latest_save_meta.get("day_index", 0))) + 1))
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
	if _audio_modal != null and _audio_modal.visible:
		close_audio_modal()
	if _load_modal != null:
		_load_modal.open_modal(SaveLoadModal.MODE_LOAD, null, {}, false)


func _refresh_dev_logger_btn(btn: Button, is_on: bool) -> void:
	if btn == null:
		return
	btn.text = "AI 記錄器（開發者用）：記錄中" if is_on else "AI 記錄器（開發者用）：未記錄"
	if is_on:
		_tb.style_primary_button(btn, [12, 4], "regular")
	else:
		_tb.style_secondary_button(btn, [12, 4], "regular")


func open_audio_modal() -> void:
	if _setup_modal != null and _setup_modal.visible:
		_setup_modal.close_modal()
	if _load_modal != null and _load_modal.visible:
		_load_modal.close_modal()
	if _audio_grid != null:
		_audio_grid.sync_from_audio()
	if _audio_card != null:
		var tbtn: Button = _audio_card.find_child("BtnToggleAIAuditLogger", true, false) as Button
		if tbtn != null:
			_refresh_dev_logger_btn(tbtn, AIAuditLogger.load_enabled_setting())
	if _audio_modal != null:
		_audio_modal.visible = true
		UIMotion.open_modal(_audio_card, _audio_backdrop, UIMotion.is_instant())


func close_audio_modal() -> void:
	if _audio_modal == null or not _audio_modal.visible:
		return
	UIMotion.close_modal(_audio_card, _audio_backdrop, func() -> void:
		if _audio_modal != null:
			_audio_modal.visible = false
	)


func get_audio_modal() -> Control:
	return _audio_modal


func get_audio_grid() -> UIAudioSettingsGrid:
	return _audio_grid


func start_new_game_session(seed_override: int = -1, overrides: Dictionary = {}) -> Dictionary:
	var session := GameSession.new()
	var res: Dictionary = session.start_new_game(seed_override, overrides)
	if not bool(res.get("ok", false)):
		if _status_label != null:
			_status_label.text = "開局失敗：%s" % String(res.get("error", ""))
			_status_label.visible = true
		return res
	if _status_label != null:
		_status_label.visible = false
	UiRegistry.set_session(session)
	return {"ok": true, "session": session}


func launch_from_setup(seed_val: int, overrides: Dictionary = {}) -> Dictionary:
	if _status_label != null:
		_status_label.text = "載入海圖中…"
		_status_label.add_theme_color_override("font_color", _assets.color_of("bronze_ink", Color("#6E5229")))
		_status_label.visible = true
	var res: Dictionary = start_new_game_session(seed_val, overrides)
	if not bool(res.get("ok", false)):
		if _status_label != null:
			_status_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		return res
	if _setup_modal != null:
		_setup_modal.visible = false
	_switch_to_world_map()
	return res


func continue_latest_save() -> Dictionary:
	refresh_continue_state()
	if _latest_save_meta.is_empty() or _save_mgr == null:
		return {"ok": false, "error": "尚無可繼續的合法存檔"}
	if _status_label != null:
		_status_label.text = "載入海圖中…"
		_status_label.add_theme_color_override("font_color", _assets.color_of("bronze_ink", Color("#6E5229")))
		_status_label.visible = true
	var sid: String = String(_latest_save_meta.get("slot_id", ""))
	var session := GameSession.new()
	var res: Dictionary = _save_mgr.load_from_slot(session, sid)
	if not bool(res.get("ok", false)):
		if _status_label != null:
			_status_label.text = "繼續遊戲失敗：%s" % String(res.get("error", ""))
			_status_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			_status_label.visible = true
		return res
	if _status_label != null:
		_status_label.visible = false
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
