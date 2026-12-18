extends PanelContainer
## M7-1 開發者測試司浮動面板（反引號 ` 開關，預設隱藏；僅非正式發佈版可呼出）：
## 1. 提供合規股東注資（MARS_POOL <-> PLAYER 期初與餘額對稱調整，五大紅線恆為 0）；
## 2. 提供 +1 日 / +10 日快速步進驗證，並即時顯示嘉靖紀年、當前庫銀與五大守恆自檢狀態。

signal world_state_mutated(status_msg: String)
signal advance_days_requested(days: int)
signal panel_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const PANEL_X: float = 20.0
const PANEL_Y: float = 76.0
const PANEL_WIDTH: float = 360.0
const OUTER_BORDER_W: int = 2
const OUTER_CORNER_R: int = 4
const OUTER_PAD: int = 3
const GRANT_BTN_HEIGHT: float = 40.0
const STEP_BTN_HEIGHT: float = 36.0
const CLOSE_BTN_SIZE: float = 26.0
const DEFAULT_GRANT_TAELS: int = 1000000
const DEFAULT_STEP_SHORT_DAYS: int = 1
const DEFAULT_STEP_LONG_DAYS: int = 10
const DEFAULT_TICKS_PER_DAY: int = 24

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _date_lbl: Label = null
var _tick_lbl: Label = null
var _silver_lbl: Label = null
var _opening_lbl: Label = null
var _redlines_lbl: Label = null
var _redlines_detail_lbl: Label = null
var _last_action_lbl: Label = null
var _btn_grant: Button = null
var _btn_step_short: Button = null
var _btn_step_long: Button = null
var _btn_close: Button = null

var _short_days: int = DEFAULT_STEP_SHORT_DAYS
var _long_days: int = DEFAULT_STEP_LONG_DAYS


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _make_outer_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("ebony_dark")
	sb.border_color = _assets.color_of("toast_border")
	sb.border_width_left = OUTER_BORDER_W
	sb.border_width_top = OUTER_BORDER_W
	sb.border_width_right = OUTER_BORDER_W
	sb.border_width_bottom = OUTER_BORDER_W
	sb.corner_radius_top_left = OUTER_CORNER_R
	sb.corner_radius_top_right = OUTER_CORNER_R
	sb.corner_radius_bottom_left = OUTER_CORNER_R
	sb.corner_radius_bottom_right = OUTER_CORNER_R
	sb.content_margin_left = float(OUTER_PAD)
	sb.content_margin_right = float(OUTER_PAD)
	sb.content_margin_top = float(OUTER_PAD)
	sb.content_margin_bottom = float(OUTER_PAD)
	return sb


func _make_solid_parchment_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("bronze_dark")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 2
	sb.corner_radius_top_right = 2
	sb.corner_radius_bottom_left = 2
	sb.corner_radius_bottom_right = 2
	sb.content_margin_left = 0.0
	sb.content_margin_right = 0.0
	sb.content_margin_top = 0.0
	sb.content_margin_bottom = 0.0
	return sb


func _build_ui() -> void:
	visible = false
	anchor_left = 0.0
	anchor_top = 0.0
	anchor_right = 0.0
	anchor_bottom = 0.0
	offset_left = PANEL_X
	offset_top = PANEL_Y
	offset_right = PANEL_X + PANEL_WIDTH
	offset_bottom = PANEL_Y
	custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", _make_outer_style())
	_tb.attach_drop_shadow(self, Vector2(6.0, 8.0), 16, Color(0.071, 0.055, 0.043, 0.52), OUTER_CORNER_R)

	var inner := PanelContainer.new()
	inner.name = "DevConsoleInnerParchment"
	inner.clip_contents = true
	inner.add_theme_stylebox_override("panel", _make_solid_parchment_style())
	add_child(inner)
	_tb.attach_parchment_surface(inner, 0.0)

	var shell_vb := VBoxContainer.new()
	shell_vb.name = "DevConsoleShellVBox"
	shell_vb.add_theme_constant_override("separation", 0)
	inner.add_child(shell_vb)

	# 1. 深烏木金邊壓頂橫匾（紅印 ＋ 標題 ＋ 測試標籤 ＋ 關閉鈕）
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(shell_vb, 10, 7)
	hdr.add_theme_constant_override("separation", 6)
	hdr.add_child(_tb.make_seal_stamp("司", "vermilion", 22))

	var title_lbl := Label.new()
	title_lbl.name = "DevConsoleTitleLabel"
	title_lbl.text = "開發者測試司"
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.add_theme_font_override("font", _tb.bold_font())
	title_lbl.add_theme_font_size_override("font_size", 18)
	title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	hdr.add_child(title_lbl)

	var badge_lbl := Label.new()
	badge_lbl.name = "DevConsoleModeTag"
	badge_lbl.text = "試玩工具"
	badge_lbl.add_theme_font_override("font", _tb.bold_font())
	badge_lbl.add_theme_font_size_override("font_size", 12)
	badge_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_sub"))
	hdr.add_child(badge_lbl)

	_btn_close = Button.new()
	_btn_close.name = "BtnCloseDevConsole"
	_btn_close.text = "✕"
	_btn_close.custom_minimum_size = Vector2(CLOSE_BTN_SIZE, CLOSE_BTN_SIZE)
	_btn_close.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_close, [4, 2])
	_btn_close.pressed.connect(close_panel)
	hdr.add_child(_btn_close)

	var body_pad := MarginContainer.new()
	body_pad.name = "DevConsoleBodyMargin"
	body_pad.add_theme_constant_override("margin_left", 12)
	body_pad.add_theme_constant_override("margin_right", 12)
	body_pad.add_theme_constant_override("margin_top", 10)
	body_pad.add_theme_constant_override("margin_bottom", 12)
	shell_vb.add_child(body_pad)

	var root_vb := VBoxContainer.new()
	root_vb.name = "DevConsoleRootVBox"
	root_vb.add_theme_constant_override("separation", 8)
	body_pad.add_child(root_vb)

	# 2. 嘉靖時刻欄
	var date_row := _add_ledger_row(root_vb, 0, false)
	var date_key := Label.new()
	date_key.text = "世界時序"
	date_key.add_theme_font_size_override("font_size", 13)
	date_key.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
	date_row.add_child(date_key)

	_tick_lbl = Label.new()
	_tick_lbl.name = "DevConsoleTickLabel"
	_tick_lbl.text = "T0 (0/24h)"
	_tick_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tick_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_tb.apply_numeric_font(_tick_lbl)
	_tick_lbl.add_theme_font_size_override("font_size", 13)
	_tick_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	date_row.add_child(_tick_lbl)

	_date_lbl = Label.new()
	_date_lbl.name = "DevConsoleDateLabel"
	_date_lbl.text = "嘉靖元年 正月初一（立春）子時 · 第1日"
	_date_lbl.add_theme_font_size_override("font_size", 13)
	_date_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_date_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root_vb.add_child(_date_lbl)

	# 3. 玩家庫銀與股東期初基準欄
	var silver_row := _add_ledger_row(root_vb, 1, true)
	var silver_key := Label.new()
	silver_key.text = "當前庫銀"
	silver_key.add_theme_font_size_override("font_size", 14)
	silver_key.add_theme_color_override("font_color", _assets.color_of("ledger_section_ink"))
	silver_row.add_child(silver_key)

	_silver_lbl = Label.new()
	_silver_lbl.name = "DevConsoleSilverLabel"
	_silver_lbl.text = "0.0 兩"
	_silver_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_silver_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_tb.apply_bold_numeric_font(_silver_lbl)
	_silver_lbl.add_theme_font_size_override("font_size", 16)
	_silver_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	silver_row.add_child(_silver_lbl)

	_opening_lbl = Label.new()
	_opening_lbl.name = "DevConsoleOpeningLabel"
	_opening_lbl.text = "期初股東本金基準：0.0 兩"
	_tb.apply_numeric_font(_opening_lbl)
	_opening_lbl.add_theme_font_size_override("font_size", 12)
	_opening_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	root_vb.add_child(_opening_lbl)

	# 4. 五大守恆與會計紅線即時狀態欄
	var red_row := _add_ledger_row(root_vb, 0, false)
	var red_key := Label.new()
	red_key.text = "五大紅線"
	red_key.add_theme_font_size_override("font_size", 13)
	red_key.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
	red_row.add_child(red_key)

	_redlines_lbl = Label.new()
	_redlines_lbl.name = "DevConsoleRedlinesLabel"
	_redlines_lbl.text = "待檢查"
	_redlines_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_redlines_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_tb.apply_bold_numeric_font(_redlines_lbl)
	_redlines_lbl.add_theme_font_size_override("font_size", 13)
	_redlines_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	red_row.add_child(_redlines_lbl)

	_redlines_detail_lbl = Label.new()
	_redlines_detail_lbl.name = "DevConsoleRedlinesDetailLabel"
	_redlines_detail_lbl.text = "金0 / 貨0 / 現0 / 艦0 / 城0 raw"
	_tb.apply_numeric_font(_redlines_detail_lbl)
	_redlines_detail_lbl.add_theme_font_size_override("font_size", 12)
	_redlines_detail_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	root_vb.add_child(_redlines_detail_lbl)

	# 5. 操作一：合規股東注資按鈕
	_btn_grant = Button.new()
	_btn_grant.name = "BtnDevGrantSilver"
	_btn_grant.text = "+1,000,000 兩庫銀（股東注資）"
	_btn_grant.custom_minimum_size = Vector2(0.0, GRANT_BTN_HEIGHT)
	_btn_grant.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_grant, [10, 6], "regular")
	_btn_grant.pressed.connect(_on_grant_pressed)
	root_vb.add_child(_btn_grant)

	var grant_note := Label.new()
	grant_note.text = "由火星池對稱調整期初與庫銀，不干擾營業損益帳冊"
	grant_note.add_theme_font_size_override("font_size", 12)
	grant_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	grant_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root_vb.add_child(grant_note)

	# 6. 操作二：快進天數按鈕組
	var step_row := HBoxContainer.new()
	step_row.name = "DevConsoleStepRow"
	step_row.add_theme_constant_override("separation", 8)
	root_vb.add_child(step_row)

	_btn_step_short = Button.new()
	_btn_step_short.name = "BtnDevStepShort"
	_btn_step_short.text = "+1 日 (24h)"
	_btn_step_short.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_step_short.custom_minimum_size = Vector2(0.0, STEP_BTN_HEIGHT)
	_btn_step_short.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_step_short, [8, 4], "regular")
	_btn_step_short.pressed.connect(_on_step_short_pressed)
	step_row.add_child(_btn_step_short)

	_btn_step_long = Button.new()
	_btn_step_long.name = "BtnDevStepLong"
	_btn_step_long.text = "+10 日"
	_btn_step_long.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_step_long.custom_minimum_size = Vector2(0.0, STEP_BTN_HEIGHT)
	_btn_step_long.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_step_long, [8, 4], "regular")
	_btn_step_long.pressed.connect(_on_step_long_pressed)
	step_row.add_child(_btn_step_long)

	# 7. 回饋與熱鍵提示
	_last_action_lbl = Label.new()
	_last_action_lbl.name = "DevConsoleStatusLabel"
	_last_action_lbl.text = "快捷鍵：反引號 ` 開關此測試司（正式發佈版自動關閉）"
	_last_action_lbl.add_theme_font_size_override("font_size", 12)
	_last_action_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_last_action_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root_vb.add_child(_last_action_lbl)


func _add_ledger_row(parent: VBoxContainer, row_idx: int, highlight: bool) -> HBoxContainer:
	var row_p := PanelContainer.new()
	row_p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(row_idx, highlight, 6, 4))
	parent.add_child(row_p)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	row_p.add_child(hb)
	return hb


func open_panel() -> void:
	if _session != null and not _session.is_dev_console_allowed():
		visible = false
		return
	visible = true
	refresh()
	move_to_front()


func close_panel() -> void:
	if not visible:
		return
	visible = false
	panel_closed.emit()


func toggle_panel() -> void:
	if visible:
		close_panel()
	else:
		open_panel()


func refresh() -> void:
	if _session == null:
		return
	var st: Dictionary = _session.build_dev_console_status()
	var allowed: bool = bool(st.get("allowed", false))
	var ready: bool = bool(st.get("ready", false))

	_short_days = int(st.get("step_short_days", DEFAULT_STEP_SHORT_DAYS))
	_long_days = int(st.get("step_long_days", DEFAULT_STEP_LONG_DAYS))
	var tpd: int = int(st.get("ticks_per_day", DEFAULT_TICKS_PER_DAY))
	var grant_txt: String = String(st.get("grant_taels_text", "1,000,000"))

	_date_lbl.text = String(st.get("date_text", "嘉靖元年 正月初一（立春）子時 · 第1日"))
	_tick_lbl.text = "第%d日 · T%d (%d/%dh)" % [
		int(st.get("day", 0)) + 1,
		int(st.get("tick", 0)),
		int(st.get("tick_in_day", 0)),
		tpd,
	]
	_silver_lbl.text = String(st.get("silver_text", "0.0 兩"))
	_opening_lbl.text = "期初股東本金基準：%s" % String(st.get("opening_silver_text", "0.0 兩"))

	var red: Dictionary = st.get("redlines", {}) as Dictionary
	var m_err: int = int(red.get("money_err_raw", -1))
	var g_err: int = int(red.get("goods_max_diff_raw", -1))
	var c_err: int = int(red.get("cash_max_diff_raw", -1))
	var f_err: int = int(red.get("fleet_max_diff_raw", -1))
	var l_err: int = int(red.get("lord_div_max_diff_raw", -1))
	var all_zero: bool = bool(st.get("integrity_ok", false))

	if not ready:
		_redlines_lbl.text = "未就緒"
		_redlines_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	elif all_zero:
		_redlines_lbl.text = "全數 0 raw（正常）"
		_redlines_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	else:
		_redlines_lbl.text = "偵測異常"
		_redlines_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	_redlines_detail_lbl.text = "金%d / 貨%d / 現%d / 艦%d / 城%d raw" % [m_err, g_err, c_err, f_err, l_err]

	if _btn_grant != null:
		_btn_grant.text = "+%s 兩庫銀（股東注資）" % grant_txt
		_btn_grant.disabled = not (allowed and ready)
	if _btn_step_short != null:
		_btn_step_short.text = "+%d 日 (%dh)" % [_short_days, _short_days * tpd]
		_btn_step_short.disabled = not (allowed and ready)
	if _btn_step_long != null:
		_btn_step_long.text = "+%d 日" % _long_days
		_btn_step_long.disabled = not (allowed and ready)


func trigger_grant_silver(taels: int = -1) -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "RuntimeError", "message": "會話未初始化"}
	var res: Dictionary = _session.execute_dev_grant_player_silver(taels)
	var msg: String = String(res.get("message", res.get("error", "")))
	if _last_action_lbl != null and not msg.is_empty():
		_last_action_lbl.text = msg
		var col_key: String = "profit_green" if bool(res.get("ok", false)) else "loss_red"
		_last_action_lbl.add_theme_color_override("font_color", _assets.color_of(col_key))
	refresh()
	if bool(res.get("ok", false)):
		world_state_mutated.emit(msg)
	return res


func trigger_step_days(days: int) -> void:
	if days <= 0 or _session == null or not _session.is_ready():
		return
	advance_days_requested.emit(days)


func set_status_message(msg: String, is_ok: bool = true) -> void:
	if _last_action_lbl == null:
		return
	_last_action_lbl.text = msg
	_last_action_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green" if is_ok else "loss_red"))


func _on_grant_pressed() -> void:
	trigger_grant_silver(-1)


func _on_step_short_pressed() -> void:
	trigger_step_days(_short_days)


func _on_step_long_pressed() -> void:
	trigger_step_days(_long_days)


func get_grant_button() -> Button:
	return _btn_grant


func get_step_short_button() -> Button:
	return _btn_step_short


func get_step_long_button() -> Button:
	return _btn_step_long


func get_close_button() -> Button:
	return _btn_close


func get_date_label() -> Label:
	return _date_lbl


func get_tick_label() -> Label:
	return _tick_lbl


func get_silver_label() -> Label:
	return _silver_lbl


func get_redlines_label() -> Label:
	return _redlines_lbl


func get_last_action_label() -> Label:
	return _last_action_lbl
