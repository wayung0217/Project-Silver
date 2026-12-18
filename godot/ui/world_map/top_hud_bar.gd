extends PanelContainer
## M6 v7.2 HUD-1 頂部全寬狀態列（x=0, y=0, w=1920, h=64）：
## 左側：嘉靖紀年節氣＋第N日 HH:00（tnum）、玩家庫銀（兩位小數＋銀錠圖示）、商號聲望預留顯示；
## 右側：帳房 (F)、僅城內景顯示之「出海圖」、深木凹槽流速控制（暫停 / 1x / 2x / 3x）與系統選單。
## 移除舊版季風摘要、在航船隊數摘要、焦點港口文字與海圖頂欄進城按鈕。

signal speed_selected(speed_level: int)
signal accounting_requested()
signal broker_guild_requested()
signal exit_to_seamap_requested()
signal system_menu_requested()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const HUD_FONT_SIZE: int = 16
const BTN_FONT_SIZE: int = 13
const BTN_HEIGHT: float = 28.0
const SPEED_BTN_HEIGHT: float = 24.0
const SILVER_ICON_SIZE: float = 24.0
const SPEED_BTN_MIN_W: float = 54.0
const ACCT_BTN_MIN_W: float = 98.0
const BROKER_BTN_MIN_W: float = 68.0
const EXIT_SEA_BTN_MIN_W: float = 86.0
const SYS_BTN_MIN_W: float = 64.0

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _view_mode: String = "seamap"

var _date_lbl: Label = null
var _silver_icon: TextureRect = null
var _silver_lbl: Label = null
var _rep_lbl: Label = null
var _btn_accounting: Button = null
var _btn_broker_guild: Button = null
var _btn_exit_to_seamap: Button = null
var _speed_buttons: Dictionary = {}
var _btn_system: Button = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	var bar_h: float = float(_assets.hud_topbar_height())
	set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	custom_minimum_size = Vector2(0.0, bar_h)
	offset_top = 0.0
	offset_bottom = bar_h
	mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_topbar_panel(self)

	var hbox := HBoxContainer.new()
	hbox.name = "TopHudHBox"
	hbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	hbox.add_theme_constant_override("separation", 12)
	add_child(hbox)

	var ivory_c: Color = _assets.color_of("hud_text_ivory")
	var gold_c: Color = _assets.color_of("hud_silver_gold")

	_date_lbl = Label.new()
	_date_lbl.name = "DateLabel"
	_date_lbl.text = "嘉靖元年 正月初一（立春）· 第1日 00:00"
	_date_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_date_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.apply_numeric_font(_date_lbl)
	_date_lbl.add_theme_font_size_override("font_size", HUD_FONT_SIZE)
	_date_lbl.add_theme_color_override("font_color", ivory_c)
	hbox.add_child(_date_lbl)

	hbox.add_child(_make_divider())

	_silver_icon = TextureRect.new()
	_silver_icon.name = "SilverIcon"
	_silver_icon.texture = _assets.get_scaled_icon_texture("Icon_HUD_Currency_Silver", int(SILVER_ICON_SIZE))
	_silver_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_silver_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_silver_icon.custom_minimum_size = Vector2(SILVER_ICON_SIZE, SILVER_ICON_SIZE)
	_silver_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hbox.add_child(_silver_icon)

	_silver_lbl = Label.new()
	_silver_lbl.name = "SilverLabel"
	_silver_lbl.text = "庫銀：50,000.00 兩"
	_silver_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_silver_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_silver_lbl.custom_minimum_size = Vector2(180.0, 0.0)
	_tb.apply_bold_numeric_font(_silver_lbl)
	_silver_lbl.add_theme_font_size_override("font_size", HUD_FONT_SIZE)
	_silver_lbl.add_theme_color_override("font_color", gold_c)
	hbox.add_child(_silver_lbl)

	hbox.add_child(_make_divider())

	_rep_lbl = Label.new()
	_rep_lbl.name = "ReputationLabel"
	_rep_lbl.text = "聲望：%s" % _assets.default_reputation_label()
	_rep_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_rep_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_rep_lbl.add_theme_font_size_override("font_size", HUD_FONT_SIZE)
	_rep_lbl.add_theme_color_override("font_color", ivory_c)
	hbox.add_child(_rep_lbl)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hbox.add_child(spacer)

	_btn_accounting = Button.new()
	_btn_accounting.name = "BtnAccounting"
	_btn_accounting.text = "帳房 (F)"
	_btn_accounting.custom_minimum_size = Vector2(ACCT_BTN_MIN_W, BTN_HEIGHT)
	_btn_accounting.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_accounting.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_tb.style_compact_primary_button(_btn_accounting, [12, 2])
	_btn_accounting.pressed.connect(func() -> void: accounting_requested.emit())
	hbox.add_child(_btn_accounting)

	_btn_broker_guild = Button.new()
	_btn_broker_guild.name = "BtnBrokerGuild"
	_btn_broker_guild.text = "牙行"
	_btn_broker_guild.custom_minimum_size = Vector2(BROKER_BTN_MIN_W, BTN_HEIGHT)
	_btn_broker_guild.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_broker_guild.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_tb.style_compact_secondary_button(_btn_broker_guild, [10, 2])
	_btn_broker_guild.pressed.connect(func() -> void: broker_guild_requested.emit())
	hbox.add_child(_btn_broker_guild)

	_btn_exit_to_seamap = Button.new()
	_btn_exit_to_seamap.name = "BtnExitToSeaMap"
	_btn_exit_to_seamap.text = "出海圖"
	_btn_exit_to_seamap.custom_minimum_size = Vector2(EXIT_SEA_BTN_MIN_W, BTN_HEIGHT)
	_btn_exit_to_seamap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_exit_to_seamap.visible = false
	_btn_exit_to_seamap.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_tb.style_compact_primary_button(_btn_exit_to_seamap, [12, 2])
	_btn_exit_to_seamap.pressed.connect(func() -> void: exit_to_seamap_requested.emit())
	hbox.add_child(_btn_exit_to_seamap)

	hbox.add_child(_make_divider())

	var speed_well_hb: HBoxContainer = _tb.create_tab_well(hbox, 3, 2, 3)
	var speed_well: Control = speed_well_hb.get_parent() as Control
	speed_well.size_flags_vertical = Control.SIZE_SHRINK_CENTER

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
		btn.custom_minimum_size = Vector2(SPEED_BTN_MIN_W, SPEED_BTN_HEIGHT)
		btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_tb.apply_numeric_font(btn)
		btn.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
		btn.pressed.connect(func() -> void: speed_selected.emit(lvl))
		speed_well_hb.add_child(btn)
		_speed_buttons[lvl] = btn

	hbox.add_child(_make_divider())

	_btn_system = Button.new()
	_btn_system.name = "BtnSystem"
	_btn_system.text = "系統"
	_btn_system.custom_minimum_size = Vector2(SYS_BTN_MIN_W, BTN_HEIGHT)
	_btn_system.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_system.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_tb.style_compact_secondary_button(_btn_system, [10, 2])
	_btn_system.pressed.connect(func() -> void: system_menu_requested.emit())
	hbox.add_child(_btn_system)

	_refresh_speed_highlight(1)


func _make_divider() -> ColorRect:
	var d := ColorRect.new()
	d.custom_minimum_size = Vector2(2.0, 22.0)
	d.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	d.color = _assets.color_of("bronze_gold")
	return d


func set_view_mode(mode: String) -> void:
	_view_mode = mode
	if _btn_exit_to_seamap != null:
		_btn_exit_to_seamap.visible = (mode == "city")


func view_mode() -> String:
	return _view_mode


func refresh(session: GameSession) -> void:
	if session == null or not session.is_ready():
		return
	_date_lbl.text = session.format_hud_datetime()
	_silver_lbl.text = "庫銀：%s" % session.format_player_silver_2dp()
	var pr: Dictionary = session.get_player_prestige_ui_data()
	var rep_txt: String = String(pr.get("display_label", _assets.default_reputation_label()))
	if rep_txt.is_empty():
		rep_txt = _assets.default_reputation_label()
	_rep_lbl.text = "聲望：%s" % rep_txt
	_rep_lbl.tooltip_text = String(pr.get("tooltip_text", ""))
	_refresh_speed_highlight(session.sim_speed())


func _refresh_speed_highlight(active_speed: int) -> void:
	for lvl_v in _speed_buttons:
		var lvl: int = int(lvl_v)
		var btn: Button = _speed_buttons[lvl_v] as Button
		if lvl == active_speed:
			_tb.style_compact_active_subtab(btn, [8, 2])
		else:
			_tb.style_compact_inactive_subtab(btn, [8, 2])


func get_controls() -> Dictionary:
	return {
		"date_label": _date_lbl,
		"silver_label": _silver_lbl,
		"reputation_label": _rep_lbl,
		"btn_accounting": _btn_accounting,
		"btn_broker_guild": _btn_broker_guild,
		"btn_exit_to_seamap": _btn_exit_to_seamap,
		"speed_buttons": _speed_buttons,
		"btn_system": _btn_system,
	}
