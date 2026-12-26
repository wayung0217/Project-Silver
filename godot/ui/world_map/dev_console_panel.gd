extends PanelContainer
## M7-1 開發者測試司浮動面板（反引號 ` 開關，預設隱藏；僅非正式發佈版可呼出）：
## 1. 提供合規股東注資（MARS_POOL <-> PLAYER 期初與餘額對稱調整，五大紅線恆為 0）；
## 2. 提供 +1 日 / +10 日快速步進驗證，並即時顯示嘉靖紀年、當前庫銀與五大守恆自檢狀態。

signal world_state_mutated(status_msg: String)
signal advance_days_requested(days: int)
signal panel_closed()
## 沙盒觸發海戰後請上層關閉面板並開啟海戰戰術面板。
signal naval_battle_triggered(battle_id: String)

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const PANEL_X: float = 20.0
const PANEL_Y: float = 76.0
const PANEL_WIDTH: float = 360.0
const PANEL_WIDTH_TELEMETRY: float = 980.0
const TELEMETRY_SCROLL_H: float = 520.0
const TAB_TOOLS: int = 0
const TAB_CITIES: int = 1
const TAB_MACRO: int = 2
const OUTER_BORDER_W: int = 2
const OUTER_CORNER_R: int = 4
const OUTER_PAD: int = 3
const GRANT_BTN_HEIGHT: float = 40.0
const STEP_BTN_HEIGHT: float = 36.0
const CLOSE_BTN_SIZE: float = 26.0
const DEFAULT_GRANT_TAELS: int = 1000000
const DEFAULT_STEP_SHORT_DAYS: int = 1
const DEFAULT_STEP_LONG_DAYS: int = 10
## 海戰沙盒區塊（開發者測試用，不受正式 UI 契約約束）。
const SANDBOX_PRESETS: Array = [
	["light", "觸發海戰：單寇輕戰（蘭查蘭 1）"],
	["medium", "觸發海戰：雙寇中戰（蘭查蘭 1 ＋ 關船 1）"],
	["heavy", "觸發海戰：四寇大戰（蘭查蘭 2 ＋ 關船 2）"],
]
const SANDBOX_SECTION_TITLE: String = "Stage 2 海戰沙盒"
const DEFAULT_TICKS_PER_DAY: int = 24

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _active_tab: int = TAB_TOOLS
var _tab_buttons: Array = []
var _page_tools: VBoxContainer = null
var _page_cities: VBoxContainer = null
var _page_macro: VBoxContainer = null
var _cities_rows_box: VBoxContainer = null
var _macro_tracks_box: VBoxContainer = null
var _trader_rank_rows_box: VBoxContainer = null
var _telemetry_counts: Dictionary = {
	"city_rows": 0,
	"macro_track_rows": 0,
	"trader_rows": 0,
}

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
var _sbx_fleet_opt: OptionButton = null
var _sbx_type_opt: OptionButton = null
var _sbx_info_lbl: Label = null
var _sbx_btn_add: Button = null
var _sbx_btn_fill: Button = null
var _sbx_preset_btns: Dictionary = {}
var _sbx_fleet_ids: Array = []
var _sbx_selected_fleet_id: String = ""
## 由上層注入：回傳目前船隊欄選中船隊編號，供沙盒選擇器預設。
var fleet_hint_provider: Callable = Callable()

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
	badge_lbl.text = "試玩與遙測"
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

	# 分頁列：除錯工具 / 十六港四帳 / 天下商幫
	var tab_row := HBoxContainer.new()
	tab_row.name = "DevConsoleTabRow"
	tab_row.add_theme_constant_override("separation", 6)
	root_vb.add_child(tab_row)
	_tab_buttons.clear()
	var tab_names: PackedStringArray = ["除錯工具", "十八港四帳", "天下商幫"]
	for i in range(tab_names.size()):
		var tb_btn := Button.new()
		tb_btn.name = "BtnDevTab_%d" % i
		tb_btn.text = tab_names[i]
		tb_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb_btn.add_theme_font_size_override("font_size", 13)
		var captured_tab: int = i
		tb_btn.pressed.connect(func() -> void: set_active_tab(captured_tab))
		tab_row.add_child(tb_btn)
		_tab_buttons.append(tb_btn)

	# ---------- 分頁 0：原有除錯工具 ----------
	_page_tools = VBoxContainer.new()
	_page_tools.name = "DevPageTools"
	_page_tools.add_theme_constant_override("separation", 8)
	root_vb.add_child(_page_tools)

	var date_row := _add_ledger_row(_page_tools, 0, false)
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
	_page_tools.add_child(_date_lbl)

	var silver_row := _add_ledger_row(_page_tools, 1, true)
	var silver_key := Label.new()
	silver_key.text = "當前庫銀"
	silver_key.add_theme_font_size_override("font_size", 14)
	silver_key.add_theme_color_override("font_color", _assets.color_of("ledger_section_ink"))
	silver_row.add_child(silver_key)

	_silver_lbl = Label.new()
	_silver_lbl.name = "DevConsoleSilverLabel"
	_silver_lbl.text = "0.00 兩"
	_silver_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_silver_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_tb.apply_bold_numeric_font(_silver_lbl)
	_silver_lbl.add_theme_font_size_override("font_size", 16)
	_silver_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	silver_row.add_child(_silver_lbl)

	_opening_lbl = Label.new()
	_opening_lbl.name = "DevConsoleOpeningLabel"
	_opening_lbl.text = "期初股東本金基準：0.00 兩"
	_tb.apply_numeric_font(_opening_lbl)
	_opening_lbl.add_theme_font_size_override("font_size", 12)
	_opening_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_page_tools.add_child(_opening_lbl)

	var red_row := _add_ledger_row(_page_tools, 0, false)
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
	_page_tools.add_child(_redlines_detail_lbl)

	_btn_grant = Button.new()
	_btn_grant.name = "BtnDevGrantSilver"
	_btn_grant.text = "+1,000,000 兩庫銀（股東注資）"
	_btn_grant.custom_minimum_size = Vector2(0.0, GRANT_BTN_HEIGHT)
	_btn_grant.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_grant, [10, 6], "regular")
	_btn_grant.pressed.connect(_on_grant_pressed)
	_page_tools.add_child(_btn_grant)

	var grant_note := Label.new()
	grant_note.text = "由火星池對稱調整期初與庫銀，不干擾營業損益帳冊"
	grant_note.add_theme_font_size_override("font_size", 12)
	grant_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	grant_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_page_tools.add_child(grant_note)

	var step_row := HBoxContainer.new()
	step_row.name = "DevConsoleStepRow"
	step_row.add_theme_constant_override("separation", 8)
	_page_tools.add_child(step_row)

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

	_build_naval_sandbox_section()

	_last_action_lbl = Label.new()
	_last_action_lbl.name = "DevConsoleStatusLabel"
	_last_action_lbl.text = "快捷鍵：反引號 ` 開關此測試司（正式發佈版自動關閉）"
	_last_action_lbl.add_theme_font_size_override("font_size", 12)
	_last_action_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_last_action_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_page_tools.add_child(_last_action_lbl)

	# ---------- 分頁 1：十六港四帳遙測 ----------
	_page_cities = VBoxContainer.new()
	_page_cities.name = "DevPageCitiesTelemetry"
	_page_cities.visible = false
	_page_cities.add_theme_constant_override("separation", 6)
	root_vb.add_child(_page_cities)

	var c_scroll := ScrollContainer.new()
	c_scroll.custom_minimum_size = Vector2(0.0, TELEMETRY_SCROLL_H)
	c_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	c_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_page_cities.add_child(c_scroll)

	_cities_rows_box = VBoxContainer.new()
	_cities_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cities_rows_box.add_theme_constant_override("separation", 2)
	_tb.wrap_scroll_content(c_scroll, _cities_rows_box, 14)

	# ---------- 分頁 2：天下商幫與三大賽道遙測 ----------
	_page_macro = VBoxContainer.new()
	_page_macro.name = "DevPageMacroTelemetry"
	_page_macro.visible = false
	_page_macro.add_theme_constant_override("separation", 6)
	root_vb.add_child(_page_macro)

	var m_scroll := ScrollContainer.new()
	m_scroll.custom_minimum_size = Vector2(0.0, TELEMETRY_SCROLL_H)
	m_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	m_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	m_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_page_macro.add_child(m_scroll)

	var m_wrap := VBoxContainer.new()
	m_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	m_wrap.add_theme_constant_override("separation", 10)
	_tb.wrap_scroll_content(m_scroll, m_wrap, 14)

	var t_hdr := Label.new()
	t_hdr.text = "三大賽道對標（9 項）"
	t_hdr.add_theme_font_override("font", _tb.bold_font())
	t_hdr.add_theme_font_size_override("font_size", 14)
	t_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	m_wrap.add_child(t_hdr)

	_macro_tracks_box = VBoxContainer.new()
	_macro_tracks_box.add_theme_constant_override("separation", 2)
	m_wrap.add_child(_macro_tracks_box)

	var tr_hdr := Label.new()
	tr_hdr.text = "天下二十五商號排行（遙測）"
	tr_hdr.add_theme_font_override("font", _tb.bold_font())
	tr_hdr.add_theme_font_size_override("font_size", 14)
	tr_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	m_wrap.add_child(tr_hdr)

	_trader_rank_rows_box = VBoxContainer.new()
	_trader_rank_rows_box.add_theme_constant_override("separation", 2)
	m_wrap.add_child(_trader_rank_rows_box)

	_sync_tab_state()


func _build_naval_sandbox_section() -> void:
	var title := Label.new()
	title.text = SANDBOX_SECTION_TITLE
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", _assets.color_of("ledger_section_ink"))
	_page_tools.add_child(title)

	_sbx_fleet_opt = OptionButton.new()
	_sbx_fleet_opt.name = "DevSandboxFleetOption"
	_sbx_fleet_opt.add_theme_font_size_override("font_size", 13)
	_sbx_fleet_opt.item_selected.connect(_on_sandbox_fleet_selected)
	_page_tools.add_child(_sbx_fleet_opt)

	_sbx_info_lbl = Label.new()
	_sbx_info_lbl.name = "DevSandboxInfoLabel"
	_sbx_info_lbl.add_theme_font_size_override("font_size", 12)
	_sbx_info_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_sbx_info_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_page_tools.add_child(_sbx_info_lbl)

	_sbx_type_opt = OptionButton.new()
	_sbx_type_opt.name = "DevSandboxShipTypeOption"
	_sbx_type_opt.add_theme_font_size_override("font_size", 13)
	for opt_v in _session.dev_naval_ship_type_options():
		var opt: Dictionary = opt_v
		_sbx_type_opt.add_item(String(opt["name"]))
		_sbx_type_opt.set_item_metadata(_sbx_type_opt.item_count - 1, String(opt["id"]))
	_page_tools.add_child(_sbx_type_opt)

	_sbx_btn_add = _make_sandbox_button("BtnDevSandboxAddShip", "＋加入此船至船隊")
	_sbx_btn_add.pressed.connect(_on_sandbox_add_pressed)
	_sbx_btn_fill = _make_sandbox_button("BtnDevSandboxFill", "一鍵補滿該隊水手＆軍械")
	_sbx_btn_fill.pressed.connect(_on_sandbox_fill_pressed)
	for pr_v in SANDBOX_PRESETS:
		var pr: Array = pr_v
		var b := _make_sandbox_button("BtnDevSandboxBattle_%s" % String(pr[0]), String(pr[1]))
		b.pressed.connect(_on_sandbox_battle_pressed.bind(String(pr[0])))
		_sbx_preset_btns[String(pr[0])] = b


func _make_sandbox_button(nm: String, txt: String) -> Button:
	var b := Button.new()
	b.name = nm
	b.text = txt
	b.custom_minimum_size = Vector2(0.0, STEP_BTN_HEIGHT)
	b.add_theme_font_size_override("font_size", 13)
	_tb.style_secondary_button(b, [8, 4], "regular")
	_page_tools.add_child(b)
	return b


## 沙盒船隊選擇器：僅在船隊編號清單變動時重建選項（M7-3：不在展開時 clear）；平時只更新摘要。
func _refresh_naval_sandbox() -> void:
	if _sbx_fleet_opt == null or _session == null or not _session.is_ready():
		return
	var rows: Array = _session.dev_naval_fleet_rows()
	var ids: Array = []
	for r_v in rows:
		ids.append(String((r_v as Dictionary)["fleet_id"]))
	if ids != _sbx_fleet_ids and not _sbx_fleet_opt.get_popup().visible:
		_sbx_fleet_ids = ids
		if _sbx_selected_fleet_id.is_empty() or not ids.has(_sbx_selected_fleet_id):
			var hint: String = String(fleet_hint_provider.call()) if fleet_hint_provider.is_valid() else ""
			_sbx_selected_fleet_id = hint if ids.has(hint) else (String(ids[0]) if not ids.is_empty() else "")
		_sbx_fleet_opt.clear()
		for r_v in rows:
			_sbx_fleet_opt.add_item(String((r_v as Dictionary)["display_name"]))
		var sel_i: int = ids.find(_sbx_selected_fleet_id)
		if sel_i >= 0:
			_sbx_fleet_opt.select(sel_i)
	var sm: Dictionary = _session.dev_naval_fleet_summary(_sbx_selected_fleet_id)
	var ok: bool = bool(sm.get("ok", false))
	if ok:
		_sbx_info_lbl.text = "艦數（%d/%d）　水手 %d／%d 人　軍械 %d／%d 點%s" % [
			int(sm["ship_count"]), int(sm["max_ships"]), int(sm["crew"]), int(sm["max_crew"]),
			int(sm["armory_pts"]), int(sm["armory_cap"]), "　交戰中" if bool(sm["in_combat"]) else ""]
	else:
		_sbx_info_lbl.text = "無可選船隊"
	var allowed: bool = _session.is_dev_console_allowed() and ok
	_sbx_btn_add.disabled = not allowed
	_sbx_btn_fill.disabled = not allowed
	for k in _sbx_preset_btns:
		(_sbx_preset_btns[k] as Button).disabled = not allowed


func _sandbox_report(res: Dictionary) -> void:
	var msg: String = String(res.get("message", ""))
	set_status_message(msg, bool(res.get("ok", false)))
	_refresh_naval_sandbox()
	if bool(res.get("ok", false)):
		world_state_mutated.emit(msg)


func _on_sandbox_fleet_selected(idx: int) -> void:
	if idx >= 0 and idx < _sbx_fleet_ids.size():
		_sbx_selected_fleet_id = String(_sbx_fleet_ids[idx])
	_refresh_naval_sandbox()


func _on_sandbox_add_pressed() -> void:
	var ti: int = _sbx_type_opt.selected
	if ti < 0:
		return
	trigger_sandbox_add_ship(_sbx_selected_fleet_id, String(_sbx_type_opt.get_item_metadata(ti)))


func _on_sandbox_fill_pressed() -> void:
	trigger_sandbox_fill(_sbx_selected_fleet_id)


func _on_sandbox_battle_pressed(preset: String) -> void:
	trigger_sandbox_battle(_sbx_selected_fleet_id, preset)


func trigger_sandbox_add_ship(fleet_id: String, ship_type_id: String) -> Dictionary:
	var res: Dictionary = _session.execute_dev_add_ship_to_fleet(fleet_id, ship_type_id)
	_sandbox_report(res)
	return res


func trigger_sandbox_fill(fleet_id: String) -> Dictionary:
	var res: Dictionary = _session.execute_dev_fill_fleet_crew_armory(fleet_id)
	_sandbox_report(res)
	return res


func trigger_sandbox_battle(fleet_id: String, preset: String) -> Dictionary:
	var res: Dictionary = _session.execute_dev_trigger_pirate_battle(fleet_id, preset)
	_sandbox_report(res)
	if bool(res.get("ok", false)):
		close_panel()
		naval_battle_triggered.emit(String(res.get("battle_id", "")))
	return res


func select_sandbox_fleet(fleet_id: String) -> void:
	_sbx_selected_fleet_id = fleet_id
	_sbx_fleet_ids = []
	_refresh_naval_sandbox()


func _add_ledger_row(parent: VBoxContainer, row_idx: int, highlight: bool) -> HBoxContainer:
	var row_p := PanelContainer.new()
	row_p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(row_idx, highlight, 6, 4))
	parent.add_child(row_p)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	row_p.add_child(hb)
	return hb


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.queue_free()


func _sync_tab_state() -> void:
	var target_w: float = PANEL_WIDTH if _active_tab == TAB_TOOLS else PANEL_WIDTH_TELEMETRY
	custom_minimum_size = Vector2(target_w, 0.0)
	offset_right = PANEL_X + target_w
	if _page_tools != null:
		_page_tools.visible = (_active_tab == TAB_TOOLS)
	if _page_cities != null:
		_page_cities.visible = (_active_tab == TAB_CITIES)
	if _page_macro != null:
		_page_macro.visible = (_active_tab == TAB_MACRO)
	for i in range(_tab_buttons.size()):
		var b: Button = _tab_buttons[i] as Button
		if i == _active_tab:
			_tb.style_compact_primary_button(b, [6, 3])
		else:
			_tb.style_compact_secondary_button(b, [6, 3])


func set_active_tab(idx: int) -> void:
	_active_tab = clampi(idx, TAB_TOOLS, TAB_MACRO)
	_sync_tab_state()
	if _session != null and _session.is_ready():
		_refresh_telemetry()


func get_active_tab() -> int:
	return _active_tab


func get_telemetry_counts() -> Dictionary:
	return _telemetry_counts.duplicate()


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
	_silver_lbl.text = String(st.get("silver_text", "0.00 兩"))
	_opening_lbl.text = "期初股東本金基準：%s" % String(st.get("opening_silver_text", "0.00 兩"))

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

	if ready:
		_refresh_telemetry()
	_refresh_naval_sandbox()


func _make_tele_lbl(txt: String, w_px: int, right_align: bool, is_bold: bool = false) -> Label:
	var l := Label.new()
	l.text = txt
	l.custom_minimum_size = Vector2(float(w_px), 22.0)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.size_flags_stretch_ratio = float(w_px)
	l.clip_text = true
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if right_align else HORIZONTAL_ALIGNMENT_LEFT
	l.add_theme_font_size_override("font_size", 12)
	if is_bold:
		_tb.apply_bold_numeric_font(l)
	elif right_align:
		_tb.apply_numeric_font(l)
	l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	return l


func _add_tele_row(parent: VBoxContainer, row_idx: int, cells: Array, highlight: bool = false) -> void:
	var hb: HBoxContainer = _add_ledger_row(parent, row_idx, highlight)
	for c in cells:
		hb.add_child(c as Control)


func _refresh_telemetry() -> void:
	if _session == null or not _session.is_ready():
		return
	var rpt: Dictionary = _session.build_accounting_report_data()
	if rpt.is_empty():
		return

	_clear_children(_cities_rows_box)
	var cw: Array[int] = [132, 92, 92, 92, 92, 92, 92, 92, 92, 92]
	_add_tele_row(_cities_rows_box, 0, [
		_make_tele_lbl("港口（級／棟）", cw[0], false, true),
		_make_tele_lbl("城主現銀", cw[1], true, true),
		_make_tele_lbl("工坊營收", cw[2], true, true),
		_make_tele_lbl("工坊純利", cw[3], true, true),
		_make_tele_lbl("住宅房租", cw[4], true, true),
		_make_tele_lbl("住宅淨利", cw[5], true, true),
		_make_tele_lbl("城主純利", cw[6], true, true),
		_make_tele_lbl("公庫地租", cw[7], true, true),
		_make_tele_lbl("公庫稅收", cw[8], true, true),
		_make_tele_lbl("公庫公帑", cw[9], true, true),
	], true)
	var cities_rows: Array = rpt.get("cities_rows", []) as Array
	for idx in range(cities_rows.size()):
		var c: Dictionary = cities_rows[idx] as Dictionary
		_add_tele_row(_cities_rows_box, idx, [
			_make_tele_lbl("%s（Lv%d·%d棟）" % [String(c["name_zh"]), int(c["tier"]), int(c["total_buildings"])], cw[0], false),
			_make_tele_lbl(_session.format_money_raw(int(c["cl_cash_end_raw"]), 2), cw[1], true),
			_make_tele_lbl(_session.format_money_raw(int(c["ws_rev_raw"]), 2), cw[2], true),
			_make_tele_lbl(_session.format_signed_money_raw(int(c["ws_net_raw"]), 2), cw[3], true),
			_make_tele_lbl(_session.format_money_raw(int(c["h_rent_raw"]), 2), cw[4], true),
			_make_tele_lbl(_session.format_signed_money_raw(int(c["h_net_raw"]), 2), cw[5], true),
			_make_tele_lbl(_session.format_signed_money_raw(int(c["cl_combined_net_raw"]), 2), cw[6], true, true),
			_make_tele_lbl(_session.format_money_raw(int(c["ct_land_rent_raw"]), 2), cw[7], true),
			_make_tele_lbl(_session.format_money_raw(int(c["ct_trade_tax_raw"]), 2), cw[8], true),
			_make_tele_lbl(_session.format_money_raw(int(c["ct_cash_end_raw"]), 2), cw[9], true, true),
		])
	_telemetry_counts["city_rows"] = cities_rows.size()

	_clear_children(_macro_tracks_box)
	_clear_children(_trader_rank_rows_box)
	var macro: Dictionary = rpt.get("macro_benchmarks", {}) as Dictionary
	var tb: Dictionary = macro.get("three_track", {}) as Dictionary
	var tb_ship: Dictionary = tb.get("shipping", {}) as Dictionary
	var tb_ws: Dictionary = tb.get("workshops", {}) as Dictionary
	var tb_h: Dictionary = tb.get("housing", {}) as Dictionary
	var tw: Array[int] = [200, 140, 140, 110, 110, 120]
	_add_tele_row(_macro_tracks_box, 0, [
		_make_tele_lbl("經營賽道", tw[0], false, true),
		_make_tele_lbl("總營收", tw[1], true, true),
		_make_tele_lbl("營業純利", tw[2], true, true),
		_make_tele_lbl("純利率", tw[3], true, true),
		_make_tele_lbl("年化回報", tw[4], true, true),
		_make_tele_lbl("回本年數", tw[5], true, true),
	], true)
	var track_defs: Array = [
		["開船貿易（25 商）", tb_ship, "operating_net_profit_raw", "total_revenue_raw", "operating_net_margin_pct_pair"],
		["工坊基礎（T1）", tb_ws.get("T1", {}), "operating_net_profit_raw", "total_revenue_raw", "operating_net_margin_pct_pair"],
		["工坊中階（T2）", tb_ws.get("T2", {}), "operating_net_profit_raw", "total_revenue_raw", "operating_net_margin_pct_pair"],
		["工坊高階（T3）", tb_ws.get("T3", {}), "operating_net_profit_raw", "total_revenue_raw", "operating_net_margin_pct_pair"],
		["工坊合計", tb_ws.get("total", {}), "operating_net_profit_raw", "total_revenue_raw", "operating_net_margin_pct_pair"],
		["住宅內城圈", tb_h.get("inner_core", {}), "net_rent_profit_raw", "rent_income_raw", "net_rent_margin_pct_pair"],
		["住宅外城圈", tb_h.get("city_outer", {}), "net_rent_profit_raw", "rent_income_raw", "net_rent_margin_pct_pair"],
		["住宅郊區圈", tb_h.get("suburb", {}), "net_rent_profit_raw", "rent_income_raw", "net_rent_margin_pct_pair"],
		["住宅合計", tb_h.get("total", {}), "net_rent_profit_raw", "rent_income_raw", "net_rent_margin_pct_pair"],
	]
	for ti in range(track_defs.size()):
		var td: Array = track_defs[ti] as Array
		var d_obj: Dictionary = td[1] as Dictionary
		_add_tele_row(_macro_tracks_box, ti, [
			_make_tele_lbl(String(td[0]), tw[0], false),
			_make_tele_lbl(_session.format_money_raw(int(d_obj.get(String(td[3]), 0)), 2), tw[1], true),
			_make_tele_lbl(_session.format_signed_money_raw(int(d_obj.get(String(td[2]), 0)), 2), tw[2], true),
			_make_tele_lbl(_session.format_pair_value(d_obj.get(String(td[4]), null), 1, "%"), tw[3], true),
			_make_tele_lbl(_session.format_pair_value(d_obj.get("annualized_capex_roi_pct_pair", null), 1, "%"), tw[4], true),
			_make_tele_lbl(_session.format_pair_value(d_obj.get("static_payback_years_pair", null), 1, " 年"), tw[5], true),
		])
	_telemetry_counts["macro_track_rows"] = track_defs.size()

	var rw: Array[int] = [56, 170, 126, 96, 140, 140, 140]
	_add_tele_row(_trader_rank_rows_box, 0, [
		_make_tele_lbl("名次", rw[0], true, true),
		_make_tele_lbl("商號名稱", rw[1], false, true),
		_make_tele_lbl("流派", rw[2], false, true),
		_make_tele_lbl("隊 / 船", rw[3], true, true),
		_make_tele_lbl("期末庫銀", rw[4], true, true),
		_make_tele_lbl("銷貨營收", rw[5], true, true),
		_make_tele_lbl("營業純利", rw[6], true, true),
	], true)
	var ranks: Array = macro.get("trader_rankings", []) as Array
	for ri in range(ranks.size()):
		var tr_d: Dictionary = ranks[ri] as Dictionary
		var tbd: Dictionary = tr_d.get("bucket", {}) as Dictionary
		_add_tele_row(_trader_rank_rows_box, ri, [
			_make_tele_lbl("#%d" % (ri + 1), rw[0], true),
			_make_tele_lbl(String(tr_d.get("display_name", "")), rw[1], false),
			_make_tele_lbl(String(tr_d.get("archetype_label", "")), rw[2], false),
			_make_tele_lbl("%d / %d" % [int(tr_d.get("fleet_count", 0)), int(tr_d.get("ship_count", 0))], rw[3], true),
			_make_tele_lbl(_session.format_money_raw(int(tr_d.get("cash_end_raw", 0)), 2), rw[4], true),
			_make_tele_lbl(_session.format_money_raw(int(tbd.get("total_revenue_raw", 0)), 2), rw[5], true),
			_make_tele_lbl(_session.format_signed_money_raw(int(tbd.get("operating_net_profit_raw", 0)), 2), rw[6], true, true),
		])
	_telemetry_counts["trader_rows"] = ranks.size()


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
