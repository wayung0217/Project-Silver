extends Control
## G8C 批次三遊戲內「系統選單」彈窗（置中 460×500）：
## 換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UIInkDivider、UIPaperGridFrame 與 UIMotion；
## 呼出時自動暫停模擬流速，表面清零 (Esc) 括號提示並保留遊戲內二次確認牌。

signal resume_requested()
signal save_requested()
signal load_requested()
signal return_to_menu_confirmed()
signal quit_game_confirmed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIAudioSettingsGrid = preload("res://ui/components/ui_audio_settings_grid.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AIAuditLogger = preload("res://ui/services/ai_audit_logger.gd")

const BTN_WIDTH: float = 296.0
const BTN_HEIGHT: float = 42.0
const MODAL_MIN_W: float = 620.0
const CONFIRM_RETURN_MENU: String = "return_menu"
const CONFIRM_QUIT_GAME: String = "quit_game"
const INK_DARK: Color = Color("#1E1815")
const INK_SUB: Color = Color("#5C4938")

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _buttons: Dictionary = {}
var _audio_grid: UIAudioSettingsGrid = null
var _btn_dev_logger: Button = null
var _btn_copy_audit_path: Button = null
var _audit_path_lbl: Label = null
var _last_copied_audit_path: String = ""
var _pending_confirm: String = ""

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _confirm_overlay: Control = null
var _confirm_dim: ColorRect = null
var _confirm_card: PanelContainer = null
var _confirm_plaque: UIPlaqueHeader = null
var _confirm_body_lbl: Label = null
var _footer_row: HBoxContainer = null
var _rival_summary_lbl: Label = null
var _world_seed_lbl: Label = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "SystemMenuBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var sz: Vector2i = _assets.system_menu_modal_size()
	_frame_panel = PanelContainer.new()
	_frame_panel.name = "SystemMenuModalFrame"
	_frame_panel.custom_minimum_size = Vector2(maxf(float(sz.x), MODAL_MIN_W), float(sz.y))
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	center.add_child(_frame_panel)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "SystemMenuRootVBox"
	_root_vbox.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(_root_vbox)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "系統選單", "", true, true)
	plaque.close_requested.connect(func() -> void: resume_requested.emit())
	_root_vbox.add_child(plaque)
	var title_lbl: Label = plaque.get_title_label()
	if title_lbl != null:
		title_lbl.name = "SystemMenuTitle"
	var close_btn: Button = plaque.get_close_button()
	if close_btn != null:
		close_btn.name = "BtnSysCloseTop"
		close_btn.tooltip_text = "繼續遊戲（Esc）"

	var div_top := UIInkDivider.new()
	div_top.setup(_assets, 8, 1)
	_root_vbox.add_child(div_top)

	var paper_frame := UIPaperGridFrame.new()
	paper_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	paper_frame.setup(_assets, _tb, [])
	_root_vbox.add_child(paper_frame)

	var btn_list := VBoxContainer.new()
	btn_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	btn_list.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_list.add_theme_constant_override("separation", 10)
	paper_frame.body_container().add_child(btn_list)

	var specs: Array = [
		{"id": "resume", "text": "繼續遊戲", "style": "primary", "tip": "繼續遊戲（Esc）"},
		{"id": "save", "text": "儲存進度", "style": "secondary", "tip": "開啟手動存檔卷宗"},
		{"id": "load", "text": "讀取進度", "style": "secondary", "tip": "讀取既有航海存檔"},
		{"id": "return_menu", "text": "返回主選單", "style": "secondary", "tip": "退出當前海圖並返回主選單"},
		{"id": "quit", "text": "離開遊戲", "style": "danger", "tip": "關閉《白銀世紀》"},
	]
	for sp_v in specs:
		var sp: Dictionary = sp_v as Dictionary
		var bid: String = String(sp["id"])
		var btn := Button.new()
		btn.name = "BtnSys_" + bid
		btn.text = String(sp["text"])
		btn.tooltip_text = String(sp["tip"])
		btn.custom_minimum_size = Vector2(BTN_WIDTH, BTN_HEIGHT)
		btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		btn.add_theme_font_override("font", _tb.bold_font())
		btn.add_theme_font_size_override("font_size", 16)
		var sty: String = String(sp["style"])
		if sty == "primary":
			_tb.style_primary_button(btn, [14, 6], "full")
		elif sty == "danger":
			_tb.style_danger_button(btn, [14, 6], "full")
		else:
			_tb.style_secondary_button(btn, [14, 6], "full")
		UIMotion.attach_button_feedback(btn)
		btn_list.add_child(btn)
		_buttons[bid] = btn

	(_buttons["resume"] as Button).pressed.connect(func() -> void: resume_requested.emit())
	(_buttons["save"] as Button).pressed.connect(func() -> void: save_requested.emit())
	(_buttons["load"] as Button).pressed.connect(func() -> void: load_requested.emit())
	(_buttons["return_menu"] as Button).pressed.connect(func() -> void: request_return_to_menu(false))
	(_buttons["quit"] as Button).pressed.connect(func() -> void: request_quit_game(false))

	var audio_div := UIInkDivider.new()
	audio_div.setup(_assets, 8, 1)
	btn_list.add_child(audio_div)

	var audio_hdr := Label.new()
	audio_hdr.name = "AudioSectionHeader"
	audio_hdr.text = "音訊設定"
	audio_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	audio_hdr.add_theme_font_override("font", _tb.bold_font())
	audio_hdr.add_theme_font_size_override("font_size", 15)
	audio_hdr.add_theme_color_override("font_color", INK_DARK)
	btn_list.add_child(audio_hdr)

	_audio_grid = UIAudioSettingsGrid.new()
	_audio_grid.setup(_assets, _tb, null, true)
	btn_list.add_child(_audio_grid)

	var combat_div := UIInkDivider.new()
	combat_div.setup(_assets, 6, 1)
	btn_list.add_child(combat_div)

	var combat_row := HBoxContainer.new()
	combat_row.name = "CombatEncounterSettingRow"
	combat_row.add_theme_constant_override("separation", 8)
	btn_list.add_child(combat_row)

	var btn_combat_mode := Button.new()
	btn_combat_mode.name = "BtnToggleCombatAutoContinue"
	btn_combat_mode.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_combat_mode.custom_minimum_size = Vector2(210.0, 32.0)
	btn_combat_mode.add_theme_font_size_override("font_size", 14)
	btn_combat_mode.tooltip_text = "開啟時，執行自動航線之船隊遇敵將由副官代管並繼續疾行，不再中斷世界時間"
	UIMotion.attach_button_feedback(btn_combat_mode)
	var sync_combat_btn := func() -> void:
		var enabled_ac: bool = _read_combat_auto_continue_setting()
		btn_combat_mode.text = "自動航線遇襲：代管續行" if enabled_ac else "自動航線遇襲：暫停提示"
		if enabled_ac:
			_tb.style_compact_primary_button(btn_combat_mode, [8, 3])
		else:
			_tb.style_compact_secondary_button(btn_combat_mode, [8, 3])
		UIMotion.sync_button_state(btn_combat_mode)
	sync_combat_btn.call()
	btn_combat_mode.pressed.connect(func() -> void:
		_write_combat_auto_continue_setting(not _read_combat_auto_continue_setting())
		sync_combat_btn.call()
	)
	combat_row.add_child(btn_combat_mode)

	var dev_div := UIInkDivider.new()
	dev_div.setup(_assets, 6, 1)
	btn_list.add_child(dev_div)

	var dev_hdr := Label.new()
	dev_hdr.name = "DevToolsSectionHeader"
	dev_hdr.text = "開發者工具"
	dev_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	dev_hdr.add_theme_font_override("font", _tb.bold_font())
	dev_hdr.add_theme_font_size_override("font_size", 14)
	dev_hdr.add_theme_color_override("font_color", INK_DARK)
	btn_list.add_child(dev_hdr)

	var dev_row := HBoxContainer.new()
	dev_row.name = "DevAuditLoggerRow"
	dev_row.add_theme_constant_override("separation", 8)
	btn_list.add_child(dev_row)

	_btn_dev_logger = Button.new()
	_btn_dev_logger.name = "BtnToggleAIAuditLogger"
	_btn_dev_logger.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_dev_logger.custom_minimum_size = Vector2(210.0, 32.0)
	_btn_dev_logger.add_theme_font_size_override("font_size", 14)
	UIMotion.attach_button_feedback(_btn_dev_logger)
	_btn_dev_logger.pressed.connect(_on_toggle_dev_logger_pressed)
	dev_row.add_child(_btn_dev_logger)
	_sync_dev_logger_button()

	var btn_open_dir := Button.new()
	btn_open_dir.name = "BtnOpenAuditLogDir"
	btn_open_dir.text = "開啟記錄資料夾"
	btn_open_dir.custom_minimum_size = Vector2(140.0, 32.0)
	btn_open_dir.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_open_dir, [8, 3])
	UIMotion.attach_button_feedback(btn_open_dir)
	btn_open_dir.pressed.connect(func() -> void: AIAuditLogger.open_log_directory())
	dev_row.add_child(btn_open_dir)

	var btn_copy_path := Button.new()
	btn_copy_path.name = "BtnCopyAuditLogPath"
	btn_copy_path.text = "複製路徑"
	btn_copy_path.custom_minimum_size = Vector2(96.0, 32.0)
	btn_copy_path.add_theme_font_size_override("font_size", 14)
	btn_copy_path.tooltip_text = "將目前記錄資料夾或檔案完整路徑複製至剪貼簿"
	_tb.style_compact_secondary_button(btn_copy_path, [8, 3])
	UIMotion.attach_button_feedback(btn_copy_path)
	btn_copy_path.pressed.connect(func() -> void: _on_copy_audit_log_path_pressed(btn_copy_path))
	dev_row.add_child(btn_copy_path)
	_btn_copy_audit_path = btn_copy_path

	var audit_path_lbl := Label.new()
	audit_path_lbl.name = "AuditLogPathLabel"
	audit_path_lbl.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	audit_path_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	audit_path_lbl.add_theme_font_override("font", _tb.body_font())
	audit_path_lbl.add_theme_font_size_override("font_size", 12)
	audit_path_lbl.add_theme_color_override("font_color", INK_SUB)
	btn_list.add_child(audit_path_lbl)
	_audit_path_lbl = audit_path_lbl
	_sync_audit_path_label()

	_footer_row = HBoxContainer.new()
	_footer_row.name = "SystemMenuFooterRow"
	_footer_row.visible = false
	_footer_row.alignment = BoxContainer.ALIGNMENT_END
	_footer_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_footer_row.add_theme_constant_override("separation", 16)
	_root_vbox.add_child(_footer_row)

	_rival_summary_lbl = Label.new()
	_rival_summary_lbl.name = "RivalSummaryLabel"
	_rival_summary_lbl.text = ""
	_rival_summary_lbl.visible = false
	_rival_summary_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_rival_summary_lbl.add_theme_font_override("font", _tb.body_font())
	_rival_summary_lbl.add_theme_font_size_override("font_size", 12)
	_rival_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_footer_row.add_child(_rival_summary_lbl)

	_world_seed_lbl = Label.new()
	_world_seed_lbl.name = "WorldSeedLabel"
	_world_seed_lbl.text = ""
	_world_seed_lbl.visible = false
	_world_seed_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_world_seed_lbl.add_theme_font_size_override("font_size", 12)
	_world_seed_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_world_seed_lbl)
	_footer_row.add_child(_world_seed_lbl)

	_build_confirm_overlay()


func _build_confirm_overlay() -> void:
	_confirm_overlay = Control.new()
	_confirm_overlay.name = "SystemConfirmOverlay"
	_confirm_overlay.visible = false
	_confirm_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_confirm_overlay)

	_confirm_dim = ColorRect.new()
	_confirm_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_dim.color = UIMotion.BACKDROP_COLOR
	_confirm_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_confirm_overlay.add_child(_confirm_dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_overlay.add_child(center)

	_confirm_card = PanelContainer.new()
	_confirm_card.name = "SystemConfirmFrame"
	_confirm_card.custom_minimum_size = Vector2(460.0, 0.0)
	_tb.style_parchment_panel(_confirm_card)
	center.add_child(_confirm_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_confirm_card.add_child(vb)

	_confirm_plaque = UIPlaqueHeader.new()
	_confirm_plaque.setup(_assets, _tb, "確認操作", "", false, true)
	_confirm_plaque.set_title_alignment(HORIZONTAL_ALIGNMENT_CENTER)
	vb.add_child(_confirm_plaque)

	var div_c := UIInkDivider.new()
	div_c.setup(_assets, 8, 1)
	vb.add_child(div_c)

	_confirm_body_lbl = Label.new()
	_confirm_body_lbl.custom_minimum_size = Vector2(360.0, 0.0)
	_confirm_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_confirm_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_body_lbl.add_theme_font_size_override("font_size", 14)
	_confirm_body_lbl.add_theme_color_override("font_color", INK_DARK)
	vb.add_child(_confirm_body_lbl)

	var note_lbl := Label.new()
	note_lbl.text = "建議先返回保存當前航海帳冊。"
	note_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note_lbl.add_theme_font_size_override("font_size", 12)
	note_lbl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(note_lbl)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	hb.add_theme_constant_override("separation", 12)
	vb.add_child(hb)

	var btn_no := Button.new()
	btn_no.text = "返回"
	btn_no.custom_minimum_size = Vector2(124.0, 36.0)
	btn_no.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_no, [12, 4], "regular")
	UIMotion.attach_button_feedback(btn_no)
	btn_no.pressed.connect(cancel_pending_action)
	hb.add_child(btn_no)

	var btn_yes := Button.new()
	btn_yes.text = "確定"
	btn_yes.custom_minimum_size = Vector2(124.0, 36.0)
	btn_yes.add_theme_font_size_override("font_size", 14)
	_tb.style_danger_button(btn_yes, [12, 4], "regular")
	UIMotion.attach_button_feedback(btn_yes)
	btn_yes.pressed.connect(confirm_pending_action)
	hb.add_child(btn_yes)


func _resolve_audit_display_path() -> String:
	var sess: GameSession = UiRegistry.get_session()
	if sess != null:
		var p_s: String = sess.get_ai_audit_log_path()
		if not p_s.is_empty():
			return p_s
	return AIAuditLogger.get_log_dir_display_path()


func _sync_audit_path_label() -> void:
	if _audit_path_lbl == null:
		return
	var raw_p: String = _resolve_audit_display_path()
	_audit_path_lbl.text = "記錄位置：%s" % raw_p.replace("/", " › ")
	_audit_path_lbl.tooltip_text = raw_p


func _on_copy_audit_log_path_pressed(btn: Button) -> void:
	var raw_p: String = _resolve_audit_display_path()
	_last_copied_audit_path = raw_p
	if DisplayServer.get_name() != "headless":
		DisplayServer.clipboard_set(raw_p)
	if btn != null:
		btn.text = "已複製"
	_sync_audit_path_label()


func get_last_copied_audit_path() -> String:
	return _last_copied_audit_path


func _sync_dev_logger_button() -> void:
	if _btn_dev_logger == null:
		return
	var sess: GameSession = UiRegistry.get_session()
	var is_on: bool = sess.is_ai_audit_logger_enabled() if sess != null else AIAuditLogger.load_enabled_setting()
	_btn_dev_logger.text = "AI 記錄器：記錄中" if is_on else "AI 記錄器：未記錄"
	if is_on:
		_tb.style_compact_primary_button(_btn_dev_logger, [8, 3])
	else:
		_tb.style_compact_secondary_button(_btn_dev_logger, [8, 3])
	if _btn_copy_audit_path != null:
		_btn_copy_audit_path.text = "複製路徑"
	_sync_audit_path_label()


func _on_toggle_dev_logger_pressed() -> void:
	var sess: GameSession = UiRegistry.get_session()
	var cur_on: bool = sess.is_ai_audit_logger_enabled() if sess != null else AIAuditLogger.load_enabled_setting()
	var next_on: bool = not cur_on
	if sess != null:
		sess.set_ai_audit_logger_enabled(next_on, true)
	else:
		AIAuditLogger.save_enabled_setting(next_on)
	_sync_dev_logger_button()


func open_modal() -> void:
	_pending_confirm = ""
	if _confirm_overlay != null:
		_confirm_overlay.visible = false
	if _audio_grid != null:
		_audio_grid.sync_from_audio()
	_sync_dev_logger_button()
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	_pending_confirm = ""
	if _confirm_overlay != null:
		_confirm_overlay.visible = false
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
	)


func request_return_to_menu(skip_confirm: bool = false) -> void:
	if skip_confirm:
		close_modal()
		return_to_menu_confirmed.emit()
		return
	_pending_confirm = CONFIRM_RETURN_MENU
	_confirm_plaque.set_title("返回主選單", "")
	_confirm_body_lbl.text = "尚未儲存的遊戲進度將會遺失，確定要返回主選單嗎？"
	_confirm_overlay.visible = true
	UIMotion.open_modal(_confirm_card, _confirm_dim, UIMotion.is_instant())


func request_quit_game(skip_confirm: bool = false) -> void:
	if skip_confirm:
		close_modal()
		quit_game_confirmed.emit()
		return
	_pending_confirm = CONFIRM_QUIT_GAME
	_confirm_plaque.set_title("離開遊戲", "")
	_confirm_body_lbl.text = "尚未儲存的遊戲進度將會遺失，確定要離開《白銀世紀》嗎？"
	_confirm_overlay.visible = true
	UIMotion.open_modal(_confirm_card, _confirm_dim, UIMotion.is_instant())


func confirm_pending_action() -> void:
	var act: String = _pending_confirm
	cancel_pending_action()
	if act == CONFIRM_RETURN_MENU:
		close_modal()
		return_to_menu_confirmed.emit()
	elif act == CONFIRM_QUIT_GAME:
		close_modal()
		quit_game_confirmed.emit()


func cancel_pending_action() -> void:
	_pending_confirm = ""
	if _confirm_overlay != null:
		_confirm_overlay.visible = false


func get_buttons() -> Dictionary:
	return _buttons


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_audio_grid() -> UIAudioSettingsGrid:
	return _audio_grid


func _sync_footer_visibility() -> void:
	if _footer_row == null:
		return
	var show_seed: bool = (_world_seed_lbl != null and _world_seed_lbl.visible)
	var show_rival: bool = (_rival_summary_lbl != null and _rival_summary_lbl.visible)
	_footer_row.visible = show_seed or show_rival


func set_world_seed(seed_val: int) -> void:
	if _world_seed_lbl == null:
		return
	if seed_val >= 0:
		_world_seed_lbl.text = "世界種子：%d" % seed_val
		_world_seed_lbl.visible = true
	else:
		_world_seed_lbl.text = ""
		_world_seed_lbl.visible = false
	_sync_footer_visibility()


func get_world_seed_label() -> Label:
	return _world_seed_lbl


func set_rival_summary(summary_text: String) -> void:
	if _rival_summary_lbl == null:
		return
	var cleaned: String = summary_text.strip_edges()
	_rival_summary_lbl.text = cleaned
	_rival_summary_lbl.visible = not cleaned.is_empty()
	_sync_footer_visibility()


func get_rival_summary_label() -> Label:
	return _rival_summary_lbl


static func read_combat_auto_continue_setting() -> bool:
	var path: String = "user://settings.json"
	if not FileAccess.file_exists(path):
		return false
	var raw: String = FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(raw)
	if parsed is Dictionary:
		return bool((parsed as Dictionary).get("combat_auto_continue_delegated", false))
	return false


static func _read_combat_auto_continue_setting() -> bool:
	return read_combat_auto_continue_setting()


static func _write_combat_auto_continue_setting(enabled: bool) -> void:
	var path: String = "user://settings.json"
	var cfg: Dictionary = {}
	if FileAccess.file_exists(path):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if parsed is Dictionary:
			cfg = (parsed as Dictionary).duplicate(true)
	cfg["combat_auto_continue_delegated"] = enabled
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(cfg, "\t"))
		f.close()
