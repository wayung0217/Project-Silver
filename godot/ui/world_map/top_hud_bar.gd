extends PanelContainer
## M6 頂部全寬狀態列（無底欄設計）：
## 顯示大明嘉靖紀年／節氣、玩家庫銀（配白銀圖示與等寬數字）、在航／總船隊數、
## 「帳房」按鈕、時間流速切換（暫停 / 1x / 2x / 3x）與「系統」選單。

signal speed_selected(speed_level: int)
signal accounting_requested()
signal return_to_menu_requested()
signal quit_game_requested()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const TOPBAR_HEIGHT: float = 60.0
const HUD_FONT_SIZE: int = 18
const SILVER_ICON_SIZE: float = 30.0
const SPEED_BTN_MIN_W: float = 54.0

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _date_lbl: Label = null
var _silver_icon: TextureRect = null
var _silver_lbl: Label = null
var _fleets_lbl: Label = null
var _btn_accounting: Button = null
var _speed_buttons: Dictionary = {}
var _btn_system: MenuButton = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	custom_minimum_size = Vector2(0.0, TOPBAR_HEIGHT)
	offset_bottom = TOPBAR_HEIGHT
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", _assets.build_patch_stylebox("UI_HUD_TopBar_Base", 16, 12, 18, 8))

	var hbox := HBoxContainer.new()
	hbox.name = "TopHudHBox"
	hbox.add_theme_constant_override("separation", 14)
	add_child(hbox)

	_date_lbl = Label.new()
	_date_lbl.name = "DateLabel"
	_date_lbl.text = "嘉靖元年 正月初一（立春）子時 · 第1日"
	_date_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_tb.apply_numeric_font(_date_lbl)
	_date_lbl.add_theme_font_size_override("font_size", HUD_FONT_SIZE)
	_date_lbl.add_theme_color_override("font_color", Color(0.96, 0.92, 0.84))
	hbox.add_child(_date_lbl)

	hbox.add_child(_make_divider())

	_silver_icon = TextureRect.new()
	_silver_icon.name = "SilverIcon"
	_silver_icon.texture = _assets.get_texture("Icon_HUD_Currency_Silver")
	_silver_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_silver_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_silver_icon.custom_minimum_size = Vector2(SILVER_ICON_SIZE, SILVER_ICON_SIZE)
	hbox.add_child(_silver_icon)

	_silver_lbl = Label.new()
	_silver_lbl.name = "SilverLabel"
	_silver_lbl.text = "50,000.0 兩"
	_silver_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_silver_lbl.custom_minimum_size = Vector2(140.0, 0.0)
	_tb.apply_numeric_font(_silver_lbl)
	_silver_lbl.add_theme_font_size_override("font_size", HUD_FONT_SIZE)
	_silver_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_bright"))
	hbox.add_child(_silver_lbl)

	hbox.add_child(_make_divider())

	_fleets_lbl = Label.new()
	_fleets_lbl.name = "FleetsLabel"
	_fleets_lbl.text = "我方船隊：在航 0 / 共 1"
	_fleets_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_tb.apply_numeric_font(_fleets_lbl)
	_fleets_lbl.add_theme_font_size_override("font_size", HUD_FONT_SIZE)
	_fleets_lbl.add_theme_color_override("font_color", Color(0.93, 0.89, 0.81))
	hbox.add_child(_fleets_lbl)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hbox.add_child(spacer)

	_btn_accounting = Button.new()
	_btn_accounting.name = "BtnAccounting"
	_btn_accounting.text = "帳房"
	_btn_accounting.custom_minimum_size = Vector2(96.0, 42.0)
	_tb.style_primary_button(_btn_accounting)
	_btn_accounting.pressed.connect(func() -> void: accounting_requested.emit())
	hbox.add_child(_btn_accounting)

	hbox.add_child(_make_divider())

	var speed_specs: Array = [
		{"level": 0, "label": "暫停"},
		{"level": 1, "label": "1x"},
		{"level": 2, "label": "2x"},
		{"level": 3, "label": "3x"},
	]
	for sp_v in speed_specs:
		var sp: Dictionary = sp_v
		var lvl: int = int(sp["level"])
		var btn := Button.new()
		btn.name = "BtnSpeed_%d" % lvl
		btn.text = String(sp["label"])
		btn.custom_minimum_size = Vector2(SPEED_BTN_MIN_W, 40.0)
		_tb.apply_numeric_font(btn)
		btn.pressed.connect(func() -> void: speed_selected.emit(lvl))
		hbox.add_child(btn)
		_speed_buttons[lvl] = btn

	hbox.add_child(_make_divider())

	_btn_system = MenuButton.new()
	_btn_system.name = "BtnSystem"
	_btn_system.text = "系統"
	_btn_system.custom_minimum_size = Vector2(92.0, 42.0)
	_tb.style_secondary_button(_btn_system)
	var popup: PopupMenu = _btn_system.get_popup()
	popup.add_item("返回主選單", 1)
	popup.add_separator()
	popup.add_item("離開遊戲", 2)
	popup.id_pressed.connect(_on_system_menu_id)
	hbox.add_child(_btn_system)

	_refresh_speed_highlight(1)


func _make_divider() -> ColorRect:
	var d := ColorRect.new()
	d.custom_minimum_size = Vector2(2.0, 28.0)
	d.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	d.color = _assets.color_of("bronze_gold")
	return d


func _on_system_menu_id(item_id: int) -> void:
	if item_id == 1:
		return_to_menu_requested.emit()
	elif item_id == 2:
		quit_game_requested.emit()


func refresh(session: GameSession) -> void:
	if session == null or not session.is_ready():
		return
	_date_lbl.text = session.format_jiajing_datetime()
	_silver_lbl.text = session.format_player_silver()
	var fc: Dictionary = session.player_fleet_counts()
	_fleets_lbl.text = "我方船隊：在航 %d / 共 %d" % [int(fc["sailing"]), int(fc["total"])]
	_refresh_speed_highlight(session.sim_speed())


func _refresh_speed_highlight(active_speed: int) -> void:
	for lvl_v in _speed_buttons:
		var lvl: int = int(lvl_v)
		var btn: Button = _speed_buttons[lvl_v] as Button
		if lvl == active_speed:
			_tb.style_primary_button(btn)
		else:
			_tb.style_secondary_button(btn)


func get_controls() -> Dictionary:
	return {
		"date_label": _date_lbl,
		"silver_label": _silver_lbl,
		"fleets_label": _fleets_lbl,
		"btn_accounting": _btn_accounting,
		"speed_buttons": _speed_buttons,
		"btn_system": _btn_system,
	}
