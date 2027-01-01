extends PanelContainer
## M6 v7.2 HUD-1 頂部全寬狀態列（x=0, y=0, w=1920, h=64）：
## 左側：嘉靖紀年節氣＋第N日 HH:00（tnum）、玩家庫銀（兩位小數＋銀錠圖示）、商號聲望預留顯示；
## 右側：帳房 (F)、僅城內景顯示之「出海圖」、深木凹槽流速控制（暫停 / 1x / 2x / 3x）與系統選單。
## 移除舊版季風摘要、在航船隊數摘要、焦點港口文字與海圖頂欄進城按鈕。

signal speed_selected(speed_level: int)
signal accounting_requested()
signal reputation_requested()
signal broker_guild_requested()
signal exit_to_seamap_requested()
signal system_menu_requested()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const HUD_FONT_SIZE: int = 15
const BTN_FONT_SIZE: int = 14
const BTN_HEIGHT: float = 28.0
const SPEED_BTN_HEIGHT: float = 28.0
const CALENDAR_ICON_SIZE: float = 22.0
const SILVER_ICON_SIZE: float = 24.0
const LEDGER_ICON_SIZE: int = 20
const SPEED_BTN_MIN_W: float = 56.0
const ACCT_BTN_MIN_W: float = 96.0
const REP_BTN_MIN_W: float = 180.0
const REP_BTN_PAD_X: float = 28.0
const BROKER_BTN_MIN_W: float = 72.0
const EXIT_SEA_BTN_MIN_W: float = 84.0
const SYS_BTN_MIN_W: float = 68.0
const DIVIDER_SPACER_W: float = 8.0
const CALENDAR_ICON_KEY: String = "UI_Icon_HUD_Calendar"
const LEDGER_ICON_KEY: String = "UI_Icon_HUD_Ledger"
const TAB_ACTIVE_KEY: String = "UI_Tab_Active_Bronze"
const TAB_INACTIVE_KEY: String = "UI_Tab_Inactive_WoodWell"
const MONOPOLY_SEAL_ICON_SIZE: float = 22.0
const MONOPOLY_DEFAULT_TITLE: String = "白身商賈"
const MONOPOLY_SEAL_KEYS: Dictionary = {
	"city": "UI_Seal_Monopoly_City",
	"circle": "UI_Seal_Monopoly_Circle",
	"world": "UI_Seal_Monopoly_World",
}

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _view_mode: String = "seamap"

var _calendar_icon: TextureRect = null
var _date_lbl: Label = null
var _silver_icon: TextureRect = null
var _silver_lbl: Label = null
var _btn_reputation: Button = null
var _rep_lbl: Label = null
var _monopoly_chip: HBoxContainer = null
var _monopoly_seal_icon: TextureRect = null
var _monopoly_title_lbl: Label = null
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
	add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_HUD_TopBar_Base", [28, 28, 14, 14]))

	var hbox := HBoxContainer.new()
	hbox.name = "TopHudHBox"
	hbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	hbox.add_theme_constant_override("separation", 10)
	add_child(hbox)

	var ivory_c: Color = _assets.color_of("hud_text_ivory")
	var gold_c: Color = _assets.color_of("hud_silver_gold")

	_calendar_icon = TextureRect.new()
	_calendar_icon.name = "CalendarIcon"
	_calendar_icon.texture = _assets.get_scaled_icon_texture(CALENDAR_ICON_KEY, int(CALENDAR_ICON_SIZE))
	_calendar_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_calendar_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_calendar_icon.custom_minimum_size = Vector2(CALENDAR_ICON_SIZE, CALENDAR_ICON_SIZE)
	_calendar_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_calendar_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_calendar_icon.add_to_group("ui_decorative")
	hbox.add_child(_calendar_icon)

	_date_lbl = Label.new()
	_date_lbl.name = "DateLabel"
	_date_lbl.text = "嘉靖元年 正月初一（立春）· 第1日 00:00"
	_date_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_date_lbl.custom_minimum_size = Vector2(0.0, 26.0)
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
	_silver_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_silver_icon.add_to_group("ui_decorative")
	hbox.add_child(_silver_icon)

	_silver_lbl = Label.new()
	_silver_lbl.name = "SilverLabel"
	_silver_lbl.text = "庫銀：50,000.00 兩"
	_silver_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_silver_lbl.custom_minimum_size = Vector2(180.0, 26.0)
	_silver_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.apply_bold_numeric_font(_silver_lbl)
	_silver_lbl.add_theme_font_size_override("font_size", HUD_FONT_SIZE)
	_silver_lbl.add_theme_color_override("font_color", gold_c)
	hbox.add_child(_silver_lbl)

	hbox.add_child(_make_divider())

	_btn_reputation = Button.new()
	_btn_reputation.name = "BtnReputation"
	_btn_reputation.text = ""
	_btn_reputation.custom_minimum_size = Vector2(REP_BTN_MIN_W, BTN_HEIGHT)
	_btn_reputation.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_reputation.focus_mode = Control.FOCUS_NONE
	_btn_reputation.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_tb.style_compact_secondary_button(_btn_reputation, [12, 2])
	UIMotion.attach_button_feedback(_btn_reputation)
	_btn_reputation.pressed.connect(func() -> void: reputation_requested.emit())
	hbox.add_child(_btn_reputation)

	_rep_lbl = Label.new()
	_rep_lbl.name = "ReputationLabel"
	_rep_lbl.text = "聲望：%s" % _assets.default_reputation_label()
	_rep_lbl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_rep_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_rep_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_rep_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(_rep_lbl)
	_rep_lbl.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_rep_lbl.add_theme_color_override("font_color", ivory_c)
	_btn_reputation.add_child(_rep_lbl)
	_sync_reputation_btn_size()

	hbox.add_child(_make_divider())

	_monopoly_chip = HBoxContainer.new()
	_monopoly_chip.name = "MonopolyTitleChip"
	_monopoly_chip.add_theme_constant_override("separation", 5)
	_monopoly_chip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_monopoly_chip.mouse_filter = Control.MOUSE_FILTER_STOP
	hbox.add_child(_monopoly_chip)

	_monopoly_seal_icon = TextureRect.new()
	_monopoly_seal_icon.name = "MonopolySealIcon"
	_monopoly_seal_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_monopoly_seal_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_monopoly_seal_icon.custom_minimum_size = Vector2(MONOPOLY_SEAL_ICON_SIZE, MONOPOLY_SEAL_ICON_SIZE)
	_monopoly_seal_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_monopoly_seal_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_monopoly_seal_icon.visible = false
	_monopoly_seal_icon.add_to_group("ui_decorative")
	_monopoly_chip.add_child(_monopoly_seal_icon)

	_monopoly_title_lbl = Label.new()
	_monopoly_title_lbl.name = "MonopolyTitleLabel"
	_monopoly_title_lbl.text = MONOPOLY_DEFAULT_TITLE
	_monopoly_title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_monopoly_title_lbl.custom_minimum_size = Vector2(0.0, 26.0)
	_monopoly_title_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_monopoly_title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_bold_numeric_font(_monopoly_title_lbl)
	_monopoly_title_lbl.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_monopoly_title_lbl.add_theme_color_override("font_color", ivory_c)
	_monopoly_chip.add_child(_monopoly_title_lbl)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hbox.add_child(spacer)

	_btn_accounting = Button.new()
	_btn_accounting.name = "BtnAccounting"
	_btn_accounting.text = "帳房"
	_btn_accounting.icon = _assets.get_scaled_icon_texture(LEDGER_ICON_KEY, LEDGER_ICON_SIZE)
	_btn_accounting.add_theme_constant_override("h_separation", 6)
	_btn_accounting.tooltip_text = "開啟帳房總冊（F）"
	_btn_accounting.custom_minimum_size = Vector2(ACCT_BTN_MIN_W, BTN_HEIGHT)
	_btn_accounting.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_accounting.focus_mode = Control.FOCUS_NONE
	_btn_accounting.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_tb.style_compact_primary_button(_btn_accounting, [10, 2])
	UIMotion.attach_button_feedback(_btn_accounting)
	_btn_accounting.pressed.connect(func() -> void: accounting_requested.emit())
	hbox.add_child(_btn_accounting)

	_btn_exit_to_seamap = Button.new()
	_btn_exit_to_seamap.name = "BtnExitToSeaMap"
	_btn_exit_to_seamap.text = "出海圖"
	_btn_exit_to_seamap.tooltip_text = "返回世界大海圖（Esc）"
	_btn_exit_to_seamap.custom_minimum_size = Vector2(EXIT_SEA_BTN_MIN_W, BTN_HEIGHT)
	_btn_exit_to_seamap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_exit_to_seamap.focus_mode = Control.FOCUS_NONE
	_btn_exit_to_seamap.visible = false
	_btn_exit_to_seamap.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_tb.style_compact_primary_button(_btn_exit_to_seamap, [10, 2])
	UIMotion.attach_button_feedback(_btn_exit_to_seamap)
	_btn_exit_to_seamap.pressed.connect(func() -> void: exit_to_seamap_requested.emit())
	hbox.add_child(_btn_exit_to_seamap)

	hbox.add_child(_make_divider())

	var speed_hb := HBoxContainer.new()
	speed_hb.name = "SpeedToggleRow"
	speed_hb.add_theme_constant_override("separation", 4)
	speed_hb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hbox.add_child(speed_hb)

	var speed_specs: Array = [
		{"level": 0, "label": "暫停", "tip": "暫停航行與商貿結算（空白鍵）"},
		{"level": 1, "label": "常速", "tip": "常速航行（1）"},
		{"level": 2, "label": "倍速", "tip": "二倍速航行（2）"},
		{"level": 3, "label": "疾行", "tip": "三倍速疾行（3）"},
	]
	for sp_v in speed_specs:
		var sp: Dictionary = sp_v
		var lvl: int = int(sp["level"])
		var btn := Button.new()
		btn.name = "BtnSpeed_%d" % lvl
		btn.text = String(sp["label"])
		btn.tooltip_text = String(sp["tip"])
		btn.custom_minimum_size = Vector2(SPEED_BTN_MIN_W, SPEED_BTN_HEIGHT)
		btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		btn.focus_mode = Control.FOCUS_NONE
		btn.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
		btn.add_theme_constant_override("outline_size", 0)
		UIMotion.attach_button_feedback(btn)
		btn.pressed.connect(func() -> void: speed_selected.emit(lvl))
		speed_hb.add_child(btn)
		_speed_buttons[lvl] = btn

	hbox.add_child(_make_divider())

	_btn_system = Button.new()
	_btn_system.name = "BtnSystem"
	_btn_system.text = "系統"
	_btn_system.tooltip_text = "開啟系統選單（Esc）"
	_btn_system.custom_minimum_size = Vector2(SYS_BTN_MIN_W, BTN_HEIGHT)
	_btn_system.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_system.focus_mode = Control.FOCUS_NONE
	_btn_system.add_theme_font_size_override("font_size", BTN_FONT_SIZE)
	_tb.style_compact_secondary_button(_btn_system, [10, 2])
	UIMotion.attach_button_feedback(_btn_system)
	_btn_system.pressed.connect(func() -> void: system_menu_requested.emit())
	hbox.add_child(_btn_system)

	_refresh_speed_highlight(1)


func _make_divider() -> Control:
	var d := Control.new()
	d.name = "TopBarDivider"
	d.custom_minimum_size = Vector2(DIVIDER_SPACER_W, 22.0)
	d.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	d.mouse_filter = Control.MOUSE_FILTER_IGNORE
	d.add_to_group("ui_decorative")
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
	var standing_applied: bool = false
	if session.has_method("get_focused_polity_standing_summary"):
		var standing_v: Variant = session.call("get_focused_polity_standing_summary")
		if standing_v is Dictionary:
			var standing: Dictionary = standing_v as Dictionary
			var disp: String = String(standing.get("display_text", "")).strip_edges()
			if not disp.is_empty():
				_rep_lbl.text = disp
				var tip: String = String(standing.get("tooltip_text", ""))
				_rep_lbl.tooltip_text = tip if not tip.is_empty() else String(pr.get("tooltip_text", ""))
				standing_applied = true
	if not standing_applied:
		_rep_lbl.text = "聲望：%s" % rep_txt
		_rep_lbl.tooltip_text = String(pr.get("tooltip_text", ""))
	if _btn_reputation != null:
		var click_hint: String = "\n點擊開啟「舶圈商引總覽」"
		var full_tip: String = (_rep_lbl.tooltip_text + click_hint) if not _rep_lbl.tooltip_text.is_empty() else click_hint.strip_edges()
		_btn_reputation.tooltip_text = full_tip
	_sync_reputation_btn_size()
	_refresh_monopoly_title(session)
	_refresh_speed_highlight(session.sim_speed())


func _fmt_bps_pct(bps: int) -> String:
	var tenths: int = (maxi(0, bps) + 5) / 10
	return "%d.%d%%" % [tenths / 10, tenths % 10]


func _resolve_monopoly_title(session: GameSession) -> Dictionary:
	if session.has_method("player_representative_monopoly_title"):
		var raw_v: Variant = session.call("player_representative_monopoly_title")
		if raw_v is Dictionary:
			return raw_v as Dictionary
	var w: Variant = session.world()
	if w == null or not w.has_method("get_merchant_title_summary"):
		return {"has_title": false, "tier": "", "title_zh": MONOPOLY_DEFAULT_TITLE, "share_bps": 0, "seal_asset_key": "", "all_titles": []}
	var pref: Array = session.player_account_ref()
	var owner_key: String = "%s:%s" % [String(pref[0]), String(pref[1])] if pref.size() >= 2 else ""
	var summ: Dictionary = w.call("get_merchant_title_summary", owner_key) as Dictionary
	var htier: String = String(summ.get("highest_tier", "none"))
	var all_t: Array = []
	for pair in [["world_titles", "world"], ["circle_titles", "circle"], ["city_titles", "city"]]:
		for item_v in (summ.get(String(pair[0]), []) as Array):
			var it: Dictionary = item_v as Dictionary
			var lv: String = String(pair[1])
			all_t.append({"tier": lv, "title_zh": String(it.get("title", "")), "share_bps": int(it.get("share_bps", 0)), "seal_asset_key": String(MONOPOLY_SEAL_KEYS.get(lv, ""))})
	var has_t: bool = htier in ["city", "circle", "world"] and not all_t.is_empty()
	var top: Dictionary = (all_t[0] as Dictionary) if has_t else {}
	return {
		"has_title": has_t,
		"tier": htier if has_t else "",
		"title_zh": String(summ.get("primary_title", MONOPOLY_DEFAULT_TITLE)) if has_t else MONOPOLY_DEFAULT_TITLE,
		"share_bps": int(top.get("share_bps", 0)),
		"seal_asset_key": String(MONOPOLY_SEAL_KEYS.get(htier, "")) if has_t else "",
		"all_titles": all_t,
	}


func _refresh_monopoly_title(session: GameSession) -> void:
	if _monopoly_title_lbl == null or _monopoly_seal_icon == null or _monopoly_chip == null:
		return
	var info: Dictionary = _resolve_monopoly_title(session)
	var has_t: bool = bool(info.get("has_title", false))
	var tier: String = String(info.get("tier", ""))
	var t_zh: String = String(info.get("title_zh", "")).strip_edges()
	if not has_t or t_zh.is_empty():
		_monopoly_seal_icon.visible = false
		_monopoly_seal_icon.texture = null
		_monopoly_title_lbl.text = MONOPOLY_DEFAULT_TITLE
		_monopoly_title_lbl.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory"))
		_monopoly_chip.tooltip_text = "貨殖尊號：%s\n興建自有工坊並按日量產後，可依單城、商圈與天下產能市佔獲頒尊號" % MONOPOLY_DEFAULT_TITLE
		return
	var seal_key: String = String(info.get("seal_asset_key", ""))
	if seal_key.is_empty():
		seal_key = String(MONOPOLY_SEAL_KEYS.get(tier, ""))
	var seal_tex: Texture2D = _assets.get_scaled_icon_texture(seal_key, int(MONOPOLY_SEAL_ICON_SIZE)) if not seal_key.is_empty() else null
	_monopoly_seal_icon.texture = seal_tex
	_monopoly_seal_icon.visible = (seal_tex != null)
	_monopoly_title_lbl.text = t_zh
	_monopoly_title_lbl.add_theme_color_override("font_color", _assets.color_of("hud_silver_gold"))
	var lines: PackedStringArray = PackedStringArray()
	var top_bps: int = int(info.get("share_bps", 0))
	var scope_zh: String = String(info.get("scope_name_zh", ""))
	var head: String = "貨殖尊號：%s" % t_zh
	if not scope_zh.is_empty():
		head += "（%s，市佔 %s）" % [scope_zh, _fmt_bps_pct(top_bps)]
	elif top_bps > 0:
		head += "（市佔 %s）" % _fmt_bps_pct(top_bps)
	lines.append(head)
	var all_t: Array = info.get("all_titles", []) as Array
	if all_t.size() > 1:
		lines.append("已領尊號（%d）：" % all_t.size())
		for ent_v in all_t:
			if ent_v is Dictionary:
				var ent: Dictionary = ent_v as Dictionary
				var et: String = String(ent.get("title_zh", ent.get("title", "")))
				var ebps: int = int(ent.get("share_bps", 0))
				if not et.is_empty():
					lines.append("　%s（%s）" % [et, _fmt_bps_pct(ebps)])
	_monopoly_chip.tooltip_text = "\n".join(lines)


func _sync_reputation_btn_size() -> void:
	if _btn_reputation == null or _rep_lbl == null:
		return
	var min_x: float = _rep_lbl.get_combined_minimum_size().x + REP_BTN_PAD_X
	_btn_reputation.custom_minimum_size = Vector2(maxf(REP_BTN_MIN_W, min_x), BTN_HEIGHT)


var _combat_paused_prev_speed: int = -1


func set_combat_paused_prev_speed(prev_speed: int) -> void:
	_combat_paused_prev_speed = prev_speed


func _speed_label_zh(speed_lvl: int) -> String:
	match speed_lvl:
		1:
			return "常速"
		2:
			return "倍速"
		3:
			return "疾行"
		_:
			return "暫停"


func _refresh_speed_highlight(active_speed: int) -> void:
	var combat_paused: bool = (active_speed == 0 and _combat_paused_prev_speed > 0)
	var act_sb: StyleBoxTexture = _assets.build_configured_stylebox(TAB_ACTIVE_KEY, [10, 10, 2, 2], Color(0.98, 0.96, 0.94, 1.0))
	var act_hov: StyleBoxTexture = _assets.build_configured_stylebox(TAB_ACTIVE_KEY, [10, 10, 2, 2], Color(1.05, 1.03, 1.0, 1.0))
	var combat_sb: StyleBoxTexture = _assets.build_configured_stylebox(TAB_ACTIVE_KEY, [10, 10, 2, 2], Color(1.08, 0.72, 0.64, 1.0))
	var inact_sb: StyleBoxTexture = _assets.build_configured_stylebox(TAB_INACTIVE_KEY, [10, 10, 2, 2], Color(1.0, 1.0, 1.0, 1.0))
	var inact_hov: StyleBoxTexture = _assets.build_configured_stylebox(TAB_INACTIVE_KEY, [10, 10, 2, 2], Color(1.12, 1.10, 1.05, 1.0))
	var act_fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB"))
	var inact_fg: Color = _assets.color_of("wood_well_text", Color("#EDE4D3"))
	for lvl_v in _speed_buttons:
		var lvl: int = int(lvl_v)
		var btn: Button = _speed_buttons[lvl_v] as Button
		var is_act: bool = (lvl == active_speed)
		if lvl == 0:
			btn.text = "交戰暫停" if combat_paused else "暫停"
			btn.custom_minimum_size = Vector2(78.0 if combat_paused else SPEED_BTN_MIN_W, SPEED_BTN_HEIGHT)
			btn.tooltip_text = (
				"船隊遇敵交戰自動暫停（待戰畢恢復%s；點擊或按空白鍵可手動續行）" % _speed_label_zh(_combat_paused_prev_speed)
				if combat_paused
				else "暫停航行與商貿結算（空白鍵）"
			)
		elif combat_paused and lvl == _combat_paused_prev_speed:
			btn.tooltip_text = "%s航行（交戰暫停中，戰畢將自動恢復）" % _speed_label_zh(lvl)
		else:
			btn.tooltip_text = "%s航行（%d）" % [_speed_label_zh(lvl), lvl]
		var use_combat_sb: bool = (combat_paused and lvl == 0)
		btn.add_theme_stylebox_override("normal", combat_sb if use_combat_sb else (act_sb if is_act else inact_sb))
		btn.add_theme_stylebox_override("hover", combat_sb if use_combat_sb else (act_hov if is_act else inact_hov))
		btn.add_theme_stylebox_override("pressed", combat_sb if use_combat_sb else act_sb)
		btn.add_theme_font_override("font", _tb.bold_font() if is_act else _tb.body_font())
		btn.add_theme_color_override("font_color", act_fg if is_act else inact_fg)
		btn.add_theme_color_override("font_hover_color", act_fg)
		btn.add_theme_color_override("font_pressed_color", act_fg)
		UIMotion.sync_button_state(btn)


func get_controls() -> Dictionary:
	return {
		"date_label": _date_lbl,
		"silver_label": _silver_lbl,
		"reputation_label": _rep_lbl,
		"btn_reputation": _btn_reputation,
		"monopoly_title_chip": _monopoly_chip,
		"monopoly_title_seal": _monopoly_seal_icon,
		"monopoly_title_label": _monopoly_title_lbl,
		"btn_accounting": _btn_accounting,
		"btn_broker_guild": _btn_broker_guild,
		"btn_exit_to_seamap": _btn_exit_to_seamap,
		"speed_buttons": _speed_buttons,
		"btn_system": _btn_system,
	}
