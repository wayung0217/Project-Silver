extends Control
## G6B Batch 2 遊戲內明代烏木金邊「系統選單」彈窗（置中 460×500）：
## 呼出時自動暫停模擬流速；內含「繼續遊戲／儲存進度／讀取進度／返回主選單／離開遊戲」5 鈕，
## 並附遊戲內二次確認牌防誤觸退出。

signal resume_requested()
signal save_requested()
signal load_requested()
signal return_to_menu_confirmed()
signal quit_game_confirmed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const BTN_WIDTH: float = 300.0
const BTN_HEIGHT: float = 46.0
const CONFIRM_RETURN_MENU: String = "return_menu"
const CONFIRM_QUIT_GAME: String = "quit_game"

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _buttons: Dictionary = {}
var _pending_confirm: String = ""

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _confirm_overlay: Control = null
var _confirm_title_lbl: Label = null
var _confirm_body_lbl: Label = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.66)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var sz: Vector2i = _assets.system_menu_modal_size()
	_frame_panel = PanelContainer.new()
	_frame_panel.name = "SystemMenuModalFrame"
	_frame_panel.custom_minimum_size = Vector2(float(sz.x), float(sz.y))
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	center.add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.62), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "SystemMenuRootVBox"
	_root_vbox.add_theme_constant_override("separation", 12)
	_frame_panel.add_child(_root_vbox)

	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 10)
	hdr.add_theme_constant_override("separation", 10)
	hdr.add_child(_tb.make_seal_stamp("系", "bronze", 24))

	var title_col := VBoxContainer.new()
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_col.add_theme_constant_override("separation", 1)
	hdr.add_child(title_col)

	var title_lbl := Label.new()
	title_lbl.name = "SystemMenuTitle"
	title_lbl.text = "系統選單"
	title_lbl.add_theme_font_override("font", _tb.bold_font())
	title_lbl.add_theme_font_size_override("font_size", 21)
	title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	title_col.add_child(title_lbl)

	var sub_lbl := Label.new()
	sub_lbl.text = "時間已暫停 · 按 Esc 鍵可繼續遊戲"
	sub_lbl.add_theme_font_size_override("font_size", 12)
	sub_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_sub"))
	title_col.add_child(sub_lbl)

	var btn_list := VBoxContainer.new()
	btn_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	btn_list.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_list.add_theme_constant_override("separation", 11)
	_root_vbox.add_child(btn_list)

	var specs: Array = [
		{"id": "resume", "text": "繼續遊戲", "style": "primary"},
		{"id": "save", "text": "儲存進度", "style": "secondary"},
		{"id": "load", "text": "讀取進度", "style": "secondary"},
		{"id": "return_menu", "text": "返回主選單", "style": "secondary"},
		{"id": "quit", "text": "離開遊戲", "style": "danger"},
	]
	for sp_v in specs:
		var sp: Dictionary = sp_v as Dictionary
		var bid: String = String(sp["id"])
		var btn := Button.new()
		btn.name = "BtnSys_" + bid
		btn.text = String(sp["text"])
		btn.custom_minimum_size = Vector2(BTN_WIDTH, BTN_HEIGHT)
		btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		btn.add_theme_font_override("font", _tb.bold_font())
		btn.add_theme_font_size_override("font_size", 16)
		var sty: String = String(sp["style"])
		if sty == "primary":
			_tb.style_primary_button(btn, [14, 6], "regular")
		elif sty == "danger":
			_tb.style_danger_button(btn, [14, 6], "regular")
		else:
			_tb.style_secondary_button(btn, [14, 6], "regular")
		btn_list.add_child(btn)
		_buttons[bid] = btn

	(_buttons["resume"] as Button).pressed.connect(func() -> void: resume_requested.emit())
	(_buttons["save"] as Button).pressed.connect(func() -> void: save_requested.emit())
	(_buttons["load"] as Button).pressed.connect(func() -> void: load_requested.emit())
	(_buttons["return_menu"] as Button).pressed.connect(func() -> void: request_return_to_menu(false))
	(_buttons["quit"] as Button).pressed.connect(func() -> void: request_quit_game(false))

	_build_confirm_overlay()


func _build_confirm_overlay() -> void:
	_confirm_overlay = Control.new()
	_confirm_overlay.name = "SystemConfirmOverlay"
	_confirm_overlay.visible = false
	_confirm_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_confirm_overlay)

	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.06, 0.05, 0.04, 0.56)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_confirm_overlay.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_overlay.add_child(center)

	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(420.0, 0.0)
	_tb.style_ebony_plaque_banner(card, 24, 18)
	center.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	card.add_child(vb)

	_confirm_title_lbl = Label.new()
	_confirm_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_confirm_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_confirm_title_lbl.add_theme_font_size_override("font_size", 18)
	_confirm_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	vb.add_child(_confirm_title_lbl)

	_confirm_body_lbl = Label.new()
	_confirm_body_lbl.custom_minimum_size = Vector2(360.0, 0.0)
	_confirm_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_confirm_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_body_lbl.add_theme_font_size_override("font_size", 14)
	_confirm_body_lbl.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory"))
	vb.add_child(_confirm_body_lbl)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	hb.add_theme_constant_override("separation", 12)
	vb.add_child(hb)

	var btn_no := Button.new()
	btn_no.text = "返回"
	btn_no.custom_minimum_size = Vector2(116.0, 34.0)
	_tb.style_secondary_button(btn_no, [12, 4], "regular")
	btn_no.pressed.connect(cancel_pending_action)
	hb.add_child(btn_no)

	var btn_yes := Button.new()
	btn_yes.text = "確定"
	btn_yes.custom_minimum_size = Vector2(116.0, 34.0)
	_tb.style_danger_button(btn_yes, [12, 4], "regular")
	btn_yes.pressed.connect(confirm_pending_action)
	hb.add_child(btn_yes)


func open_modal() -> void:
	_pending_confirm = ""
	if _confirm_overlay != null:
		_confirm_overlay.visible = false
	visible = true


func close_modal() -> void:
	_pending_confirm = ""
	if _confirm_overlay != null:
		_confirm_overlay.visible = false
	visible = false


func request_return_to_menu(skip_confirm: bool = false) -> void:
	if skip_confirm:
		close_modal()
		return_to_menu_confirmed.emit()
		return
	_pending_confirm = CONFIRM_RETURN_MENU
	_confirm_title_lbl.text = "返回主選單"
	_confirm_body_lbl.text = "尚未儲存的遊戲進度將會遺失，確定要返回主選單嗎？"
	_confirm_overlay.visible = true


func request_quit_game(skip_confirm: bool = false) -> void:
	if skip_confirm:
		close_modal()
		quit_game_confirmed.emit()
		return
	_pending_confirm = CONFIRM_QUIT_GAME
	_confirm_title_lbl.text = "離開遊戲"
	_confirm_body_lbl.text = "尚未儲存的遊戲進度將會遺失，確定要離開《白銀世紀》嗎？"
	_confirm_overlay.visible = true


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
