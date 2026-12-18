extends Control
## M7-2 批次三「自動循環航線雙欄配置彈窗」（x=40, y=80, w=1480, h=960）：
## 左欄呈現船隊摘要、航線命名與啟停清空控制、自動進塢修船門檻與近期 20 條環形日誌；
## 右欄提供雙港往復快捷範本與多站點／多指令（市場限價買賣、商棧免稅裝卸）編排。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal fleet_selection_sync_requested(fleet_id: String)

const AutoRoute = preload("res://core/shipping/auto_route.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const DEFAULT_MODAL_X: int = 40
const DEFAULT_MODAL_Y: int = 80
const DEFAULT_MODAL_W: int = 1480
const DEFAULT_MODAL_H: int = 960
const LEFT_COL_WIDTH_PX: float = 430.0
const DEFAULT_STOP_ACTION_QTY_UNITS: int = 10
const MAX_ACTION_QTY_UNITS: int = 99999
const ROUTE_NAME_MAX_CHARS: int = 24
const QTY_INPUT_MAX_CHARS: int = 6
const PRICE_INPUT_MAX_CHARS: int = 14

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _fleet_id: String = ""
var _last_data: Dictionary = {}
var _dirty: bool = false
var _syncing_controls: bool = false

var _draft_route_name: String = ""
var _draft_enabled: bool = false
var _draft_auto_repair_enabled: bool = true
var _draft_thr_pct: int = 60
var _draft_tgt_pct: int = 100
var _draft_stops: Array = []

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _opt_fleet: OptionButton = null
var _status_badge_lbl: Label = null
var _days_badge_lbl: Label = null
var _btn_close: Button = null

var _fleet_summary_lbl: Label = null
var _target_port_lbl: Label = null
var _edit_route_name: LineEdit = null
var _btn_save: Button = null
var _btn_toggle: Button = null
var _btn_clear: Button = null

var _chk_auto_repair: CheckBox = null
var _opt_repair_thr: OptionButton = null
var _opt_repair_tgt: OptionButton = null
var _logs_vbox: VBoxContainer = null
var _log_empty_lbl: Label = null
var _log_rows_pool: Array = []

var _opt_tpl_port_a: OptionButton = null
var _opt_tpl_port_b: OptionButton = null
var _opt_tpl_good_ab: OptionButton = null
var _opt_tpl_good_ba: OptionButton = null
var _btn_apply_tpl: Button = null
var _btn_add_stop: Button = null
var _stops_vbox: VBoxContainer = null
var _status_lbl: Label = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.name = "AutoRouteModalBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.68)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var rcfg: Dictionary = _assets.auto_route_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", DEFAULT_MODAL_X)))
	var fy: float = float(maxi(4, int(rcfg.get("y", DEFAULT_MODAL_Y)) - top_h))
	var fw: float = float(int(rcfg.get("w", DEFAULT_MODAL_W)))
	var fh: float = float(int(rcfg.get("h", DEFAULT_MODAL_H)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "AutoRouteModalFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = fx
	_frame_panel.offset_top = fy
	_frame_panel.offset_right = fx + fw
	_frame_panel.offset_bottom = fy + fh
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.62), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "AutoRouteRootVBox"
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 頂部烏木壓頂橫匾
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	_title_lbl = Label.new()
	_title_lbl.name = "AutoRouteModalTitle"
	_title_lbl.text = "自動循環航線設定"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	hdr.add_child(_title_lbl)

	_opt_fleet = OptionButton.new()
	_opt_fleet.name = "OptAutoRouteFleet"
	_opt_fleet.custom_minimum_size = Vector2(180.0, 30.0)
	_opt_fleet.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_secondary_button(_opt_fleet, [10, 3])
	_opt_fleet.item_selected.connect(_on_fleet_selected)
	hdr.add_child(_opt_fleet)

	_status_badge_lbl = _make_header_badge(hdr, "未設定", _assets.color_of("ebony_header_sub"))
	_days_badge_lbl = _make_header_badge(hdr, "已行 0 日", _assets.color_of("hud_silver_gold"))

	_btn_close = Button.new()
	_btn_close.name = "BtnCloseAutoRouteModal"
	_btn_close.text = "✕"
	_btn_close.custom_minimum_size = Vector2(36.0, 32.0)
	_tb.style_secondary_button(_btn_close, [8, 4], "regular")
	_btn_close.pressed.connect(close_modal)
	hdr.add_child(_btn_close)

	var body_split := HBoxContainer.new()
	body_split.name = "AutoRouteSplitBody"
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 14)
	_root_vbox.add_child(body_split)

	_build_left_column(body_split)
	_build_right_column(body_split)

	var bot_rule := ColorRect.new()
	bot_rule.custom_minimum_size = Vector2(0.0, 1.0)
	bot_rule.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(bot_rule)

	_status_lbl = Label.new()
	_status_lbl.name = "AutoRouteStatusLabel"
	_status_lbl.text = "就緒"
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _make_header_badge(parent: Node, init_txt: String, fg_col: Color) -> Label:
	var pill := PanelContainer.new()
	pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pill.add_theme_stylebox_override("panel", _tb.make_dark_header_badge_style(10, 4))
	parent.add_child(pill)
	var lbl := Label.new()
	lbl.text = init_txt
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", fg_col)
	_tb.apply_bold_numeric_font(lbl)
	pill.add_child(lbl)
	return lbl


func _style_line_edit(le: LineEdit) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("bronze_gold")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 2
	sb.corner_radius_top_left = 3
	sb.corner_radius_top_right = 3
	sb.corner_radius_bottom_left = 3
	sb.corner_radius_bottom_right = 3
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 3
	sb.content_margin_bottom = 3
	le.add_theme_stylebox_override("normal", sb)
	le.add_theme_stylebox_override("focus", sb)
	le.add_theme_stylebox_override("read_only", sb)
	le.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	le.add_theme_color_override("font_uneditable_color", _assets.color_of("disabled_fg"))
	le.add_theme_color_override("font_placeholder_color", _assets.color_of("secondary_ink"))
	le.add_theme_color_override("caret_color", _assets.color_of("charcoal_ink"))


func _style_checkbox(chk: CheckBox) -> void:
	var sb_empty := StyleBoxEmpty.new()
	sb_empty.content_margin_left = 4
	sb_empty.content_margin_right = 4
	sb_empty.content_margin_top = 2
	sb_empty.content_margin_bottom = 2
	chk.add_theme_stylebox_override("normal", sb_empty)
	chk.add_theme_stylebox_override("hover", sb_empty)
	chk.add_theme_stylebox_override("pressed", sb_empty)
	chk.add_theme_stylebox_override("hover_pressed", sb_empty)
	chk.add_theme_stylebox_override("focus", sb_empty)
	chk.add_theme_stylebox_override("disabled", sb_empty)
	chk.add_theme_constant_override("h_separation", 6)
	var ink: Color = _assets.color_of("charcoal_ink")
	chk.add_theme_color_override("font_color", ink)
	chk.add_theme_color_override("font_pressed_color", ink)
	chk.add_theme_color_override("font_hover_color", ink)
	chk.add_theme_color_override("font_hover_pressed_color", ink)
	chk.add_theme_color_override("font_focus_color", ink)
	chk.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))


func _style_option_parchment(opt: OptionButton) -> void:
	opt.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(opt, [8, 3])
	_tb.apply_numeric_font(opt)


func _build_left_column(parent: HBoxContainer) -> void:
	var left_col := VBoxContainer.new()
	left_col.name = "AutoRouteLeftColumn"
	left_col.custom_minimum_size = Vector2(LEFT_COL_WIDTH_PX, 0.0)
	left_col.add_theme_constant_override("separation", 10)
	parent.add_child(left_col)

	# 1. 船隊概況與航線總控卡
	var ctrl_card := PanelContainer.new()
	ctrl_card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, true, 12, 10))
	left_col.add_child(ctrl_card)

	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 8)
	ctrl_card.add_child(cvb)

	_fleet_summary_lbl = Label.new()
	_fleet_summary_lbl.text = "船隊：—"
	_fleet_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fleet_summary_lbl.custom_minimum_size = Vector2(LEFT_COL_WIDTH_PX - 28.0, 0.0)
	_fleet_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_fleet_summary_lbl.add_theme_font_size_override("font_size", 13)
	_fleet_summary_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_fleet_summary_lbl)
	cvb.add_child(_fleet_summary_lbl)

	_target_port_lbl = Label.new()
	_target_port_lbl.text = "下一停靠港：—"
	_target_port_lbl.add_theme_font_size_override("font_size", 13)
	_target_port_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	cvb.add_child(_target_port_lbl)

	var nm_row := HBoxContainer.new()
	nm_row.add_theme_constant_override("separation", 8)
	cvb.add_child(nm_row)

	var nm_lbl := Label.new()
	nm_lbl.text = "航線名稱："
	nm_lbl.add_theme_font_size_override("font_size", 13)
	nm_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	nm_row.add_child(nm_lbl)

	_edit_route_name = LineEdit.new()
	_edit_route_name.name = "EditAutoRouteName"
	_edit_route_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_edit_route_name.custom_minimum_size = Vector2(0.0, 32.0)
	_edit_route_name.max_length = ROUTE_NAME_MAX_CHARS
	_edit_route_name.placeholder_text = "輸入航線名稱"
	_edit_route_name.add_theme_font_size_override("font_size", 13)
	_style_line_edit(_edit_route_name)
	_edit_route_name.text_changed.connect(_on_route_name_changed)
	nm_row.add_child(_edit_route_name)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 8)
	cvb.add_child(btn_row)

	_btn_save = Button.new()
	_btn_save.name = "BtnSaveAutoRoute"
	_btn_save.text = "儲存航線"
	_btn_save.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_save.custom_minimum_size = Vector2(0.0, 34.0)
	_btn_save.add_theme_font_size_override("font_size", 13)
	_tb.style_primary_button(_btn_save, [10, 4], "compact")
	_btn_save.pressed.connect(func() -> void: save_draft())
	btn_row.add_child(_btn_save)

	_btn_toggle = Button.new()
	_btn_toggle.name = "BtnToggleAutoRoute"
	_btn_toggle.text = "啟用"
	_btn_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_toggle.custom_minimum_size = Vector2(0.0, 34.0)
	_btn_toggle.add_theme_font_size_override("font_size", 13)
	_tb.style_secondary_button(_btn_toggle, [10, 4], "compact")
	_btn_toggle.pressed.connect(func() -> void: toggle_route_enabled())
	btn_row.add_child(_btn_toggle)

	_btn_clear = Button.new()
	_btn_clear.name = "BtnClearAutoRoute"
	_btn_clear.text = "清空"
	_btn_clear.custom_minimum_size = Vector2(74.0, 34.0)
	_btn_clear.add_theme_font_size_override("font_size", 13)
	_tb.style_danger_button(_btn_clear, [10, 4], "compact")
	_btn_clear.pressed.connect(func() -> void: clear_route())
	btn_row.add_child(_btn_clear)

	# 2. 自動進塢修船設置卡
	var rep_card := PanelContainer.new()
	rep_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 9, false))
	left_col.add_child(rep_card)

	var rvb := VBoxContainer.new()
	rvb.add_theme_constant_override("separation", 6)
	rep_card.add_child(rvb)

	_chk_auto_repair = CheckBox.new()
	_chk_auto_repair.name = "ChkAutoRepairEnabled"
	_chk_auto_repair.text = "進港時自動進塢修船"
	_chk_auto_repair.add_theme_font_size_override("font_size", 13)
	_style_checkbox(_chk_auto_repair)
	_chk_auto_repair.toggled.connect(_on_auto_repair_toggled)
	rvb.add_child(_chk_auto_repair)

	var rep_opt_row := HBoxContainer.new()
	rep_opt_row.add_theme_constant_override("separation", 8)
	rvb.add_child(rep_opt_row)

	var thr_lbl := Label.new()
	thr_lbl.text = "觸發耐久 ≤"
	thr_lbl.add_theme_font_size_override("font_size", 12)
	thr_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	rep_opt_row.add_child(thr_lbl)

	_opt_repair_thr = OptionButton.new()
	_opt_repair_thr.name = "OptRepairThreshold"
	_opt_repair_thr.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_repair_thr.custom_minimum_size = Vector2(0.0, 28.0)
	_style_option_parchment(_opt_repair_thr)
	_opt_repair_thr.item_selected.connect(_on_repair_thr_selected)
	rep_opt_row.add_child(_opt_repair_thr)

	var tgt_lbl := Label.new()
	tgt_lbl.text = "修至"
	tgt_lbl.add_theme_font_size_override("font_size", 12)
	tgt_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	rep_opt_row.add_child(tgt_lbl)

	_opt_repair_tgt = OptionButton.new()
	_opt_repair_tgt.name = "OptRepairTarget"
	_opt_repair_tgt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_repair_tgt.custom_minimum_size = Vector2(0.0, 28.0)
	_style_option_parchment(_opt_repair_tgt)
	_opt_repair_tgt.item_selected.connect(_on_repair_tgt_selected)
	rep_opt_row.add_child(_opt_repair_tgt)

	# 3. 近期航行與成交日誌
	var log_card := PanelContainer.new()
	log_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	log_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 8, false))
	left_col.add_child(log_card)

	var lvb := VBoxContainer.new()
	lvb.add_theme_constant_override("separation", 6)
	log_card.add_child(lvb)

	var log_hdr := Label.new()
	log_hdr.text = "近期航行與成交日誌（收支已併入本船隊帳冊）"
	log_hdr.add_theme_font_override("font", _tb.bold_font())
	log_hdr.add_theme_font_size_override("font_size", 13)
	log_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	lvb.add_child(log_hdr)

	var log_div := ColorRect.new()
	log_div.custom_minimum_size = Vector2(0.0, 1.0)
	log_div.color = _assets.color_of("ledger_rule")
	lvb.add_child(log_div)

	var log_scroll := ScrollContainer.new()
	log_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	log_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lvb.add_child(log_scroll)

	_logs_vbox = VBoxContainer.new()
	_logs_vbox.name = "AutoRouteLogsVBox"
	_logs_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_logs_vbox.add_theme_constant_override("separation", 4)
	log_scroll.add_child(_logs_vbox)


func _build_right_column(parent: HBoxContainer) -> void:
	var right_col := VBoxContainer.new()
	right_col.name = "AutoRouteRightColumn"
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_theme_constant_override("separation", 8)
	parent.add_child(right_col)

	# 雙港往復快捷範本與站點總操作欄
	var tpl_card := PanelContainer.new()
	tpl_card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(1, false, 10, 8))
	right_col.add_child(tpl_card)

	var tvb := VBoxContainer.new()
	tvb.add_theme_constant_override("separation", 6)
	tpl_card.add_child(tvb)

	var tpl_row := HBoxContainer.new()
	tpl_row.add_theme_constant_override("separation", 6)
	tvb.add_child(tpl_row)

	var tpl_lbl := Label.new()
	tpl_lbl.text = "雙港範本"
	tpl_lbl.add_theme_font_override("font", _tb.bold_font())
	tpl_lbl.add_theme_font_size_override("font_size", 13)
	tpl_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	tpl_row.add_child(tpl_lbl)

	_opt_tpl_port_a = OptionButton.new()
	_opt_tpl_port_a.name = "OptTemplatePortA"
	_opt_tpl_port_a.custom_minimum_size = Vector2(118.0, 28.0)
	_style_option_parchment(_opt_tpl_port_a)
	tpl_row.add_child(_opt_tpl_port_a)

	var arrow_lbl := Label.new()
	arrow_lbl.text = "⇄"
	arrow_lbl.add_theme_font_size_override("font_size", 13)
	arrow_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	tpl_row.add_child(arrow_lbl)

	_opt_tpl_port_b = OptionButton.new()
	_opt_tpl_port_b.name = "OptTemplatePortB"
	_opt_tpl_port_b.custom_minimum_size = Vector2(118.0, 28.0)
	_style_option_parchment(_opt_tpl_port_b)
	tpl_row.add_child(_opt_tpl_port_b)

	var g1_lbl := Label.new()
	g1_lbl.text = "去程"
	g1_lbl.add_theme_font_size_override("font_size", 12)
	g1_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	tpl_row.add_child(g1_lbl)

	_opt_tpl_good_ab = OptionButton.new()
	_opt_tpl_good_ab.name = "OptTemplateGoodAB"
	_opt_tpl_good_ab.custom_minimum_size = Vector2(96.0, 28.0)
	_style_option_parchment(_opt_tpl_good_ab)
	tpl_row.add_child(_opt_tpl_good_ab)

	var g2_lbl := Label.new()
	g2_lbl.text = "回程"
	g2_lbl.add_theme_font_size_override("font_size", 12)
	g2_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	tpl_row.add_child(g2_lbl)

	_opt_tpl_good_ba = OptionButton.new()
	_opt_tpl_good_ba.name = "OptTemplateGoodBA"
	_opt_tpl_good_ba.custom_minimum_size = Vector2(110.0, 28.0)
	_style_option_parchment(_opt_tpl_good_ba)
	tpl_row.add_child(_opt_tpl_good_ba)

	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tpl_row.add_child(sp)

	_btn_apply_tpl = Button.new()
	_btn_apply_tpl.name = "BtnApplyShuttleTemplate"
	_btn_apply_tpl.text = "套用範本"
	_btn_apply_tpl.custom_minimum_size = Vector2(88.0, 30.0)
	_btn_apply_tpl.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_apply_tpl, [10, 3])
	_btn_apply_tpl.pressed.connect(_on_apply_template_pressed)
	tpl_row.add_child(_btn_apply_tpl)

	_btn_add_stop = Button.new()
	_btn_add_stop.name = "BtnAddStop"
	_btn_add_stop.text = "新增停靠港"
	_btn_add_stop.custom_minimum_size = Vector2(102.0, 30.0)
	_btn_add_stop.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_primary_button(_btn_add_stop, [10, 3])
	_btn_add_stop.pressed.connect(func() -> void: add_stop(""))
	tpl_row.add_child(_btn_add_stop)

	var note_lbl := Label.new()
	note_lbl.text = "單站執行序：賣出／卸棧 → 自動修船 → 買入／裝船 → 滿最短停泊時辰後啟航下一站（限價留空即不限價，可填小數如 15.50）"
	note_lbl.add_theme_font_size_override("font_size", 12)
	note_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	tvb.add_child(note_lbl)

	# 停靠港站點編排滾動區
	var stop_scroll := ScrollContainer.new()
	stop_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stop_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_col.add_child(stop_scroll)

	_stops_vbox = VBoxContainer.new()
	_stops_vbox.name = "AutoRouteStopsVBox"
	_stops_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_stops_vbox.add_theme_constant_override("separation", 8)
	stop_scroll.add_child(_stops_vbox)


func open_modal(p_fleet_id: String = "") -> void:
	_dirty = false
	if not p_fleet_id.is_empty():
		_fleet_id = p_fleet_id
	elif _fleet_id.is_empty():
		var fleets: Array = _session.all_player_fleets()
		if not fleets.is_empty():
			_fleet_id = String((fleets[0]).fleet_id)
	visible = true
	_reload_from_session(true)
	_set_status("請編排停靠港與限價指令後點擊「儲存航線」", false)


func close_modal() -> void:
	visible = false
	modal_closed.emit()


func set_fleet(p_fleet_id: String) -> void:
	if p_fleet_id.is_empty():
		return
	_fleet_id = p_fleet_id
	_dirty = false
	if visible:
		_reload_from_session(true)


func sync_selected_fleet(p_fleet_id: String) -> void:
	if not p_fleet_id.is_empty() and p_fleet_id != _fleet_id:
		set_fleet(p_fleet_id)


func refresh() -> void:
	if not visible:
		return
	_reload_from_session(false)


func _is_text_input_focused() -> bool:
	var vp: Viewport = get_viewport()
	if vp == null:
		return false
	var foc: Control = vp.gui_get_focus_owner()
	return foc != null and is_ancestor_of(foc) and (foc is LineEdit or foc is TextEdit)


func _reload_from_session(sync_draft: bool) -> void:
	if _session == null:
		return
	var data: Dictionary = _session.build_fleet_auto_route_ui_data(_fleet_id)
	if not bool(data.get("ok", false)):
		_set_status(String(data.get("error", "讀取航線失敗")), true)
		return
	_last_data = data
	_fleet_id = String(data.get("fleet_id", _fleet_id))

	_syncing_controls = true
	_render_fleet_selector(data)
	_render_left_live_status(data)
	_render_template_selectors(data)
	_render_repair_options(data)

	if sync_draft:
		_draft_route_name = String(data.get("route_name", ""))
		_draft_enabled = bool(data.get("enabled", false))
		_draft_auto_repair_enabled = bool(data.get("auto_repair_enabled", true))
		_draft_thr_pct = int(data.get("auto_repair_threshold_pct", 60))
		_draft_tgt_pct = int(data.get("auto_repair_target_pct", 100))
		_draft_stops = (data.get("stops", []) as Array).duplicate(true)
		_dirty = false
		_sync_draft_left_controls()
		_rebuild_stops_ui()
	_syncing_controls = false


func _render_fleet_selector(data: Dictionary) -> void:
	var fleets: Array = data.get("fleet_list", []) as Array
	var entries: Array = []
	for fl_v in fleets:
		var fl_d: Dictionary = fl_v as Dictionary
		var fid: String = String(fl_d.get("fleet_id", ""))
		var badge: Dictionary = fl_d.get("badge", {}) as Dictionary
		entries.append({
			"meta": fid,
			"label": "%s（%s）" % [String(fl_d.get("display_name", fid)), String(badge.get("label", ""))],
			"disabled": false,
		})
	ThemeBuilder.sync_option_button_items(_opt_fleet, entries, _fleet_id, "（無我方船隊）")


func _render_left_live_status(data: Dictionary) -> void:
	var has_route: bool = bool(data.get("has_route", false))
	var enabled: bool = bool(data.get("enabled", false))
	var status_txt: String = String(data.get("status_text", "未設定"))
	_status_badge_lbl.text = status_txt
	if has_route and enabled:
		_status_badge_lbl.add_theme_color_override("font_color", Color(0.58, 0.88, 0.65))
	elif has_route:
		_status_badge_lbl.add_theme_color_override("font_color", _assets.color_of("hud_silver_gold"))
	else:
		_status_badge_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_sub"))

	_days_badge_lbl.text = "已行 %d 日" % int(data.get("active_days", 0))
	_fleet_summary_lbl.text = "%s · %s · 耐久 %s · 艙位 %s" % [
		String(data.get("fleet_name", "")),
		String(data.get("location_text", "")),
		String(data.get("hull_pct_text", "100%")),
		String(data.get("cargo_text", "0 / 0 格")),
	]
	_target_port_lbl.text = "下一停靠港：%s" % String(data.get("current_target_port_zh", "—"))

	if has_route:
		_btn_toggle.text = "暫停" if enabled else "啟用"
		_btn_toggle.disabled = false
		_btn_clear.disabled = false
	else:
		_btn_toggle.text = "啟用"
		_btn_toggle.disabled = _draft_stops.size() < AutoRoute.MIN_ROUTE_STOPS
		_btn_clear.disabled = _draft_stops.is_empty()

	var logs: Array = data.get("recent_logs", []) as Array
	if _log_empty_lbl == null:
		_log_empty_lbl = Label.new()
		_log_empty_lbl.text = "尚無自動航線執行日誌"
		_log_empty_lbl.add_theme_font_size_override("font_size", 12)
		_log_empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_logs_vbox.add_child(_log_empty_lbl)

	if logs.is_empty():
		_log_empty_lbl.visible = true
		for pr_v in _log_rows_pool:
			((pr_v as Dictionary)["panel"] as PanelContainer).visible = false
	else:
		_log_empty_lbl.visible = false
		while _log_rows_pool.size() < logs.size():
			var idx_new: int = _log_rows_pool.size()
			var row_p := PanelContainer.new()
			row_p.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(idx_new, false, 6, 4))
			_logs_vbox.add_child(row_p)
			var lbl := Label.new()
			lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_numeric_font(lbl)
			row_p.add_child(lbl)
			_log_rows_pool.append({"panel": row_p, "lbl": lbl})

		for li in range(_log_rows_pool.size()):
			var slot: Dictionary = _log_rows_pool[li]
			var rp: PanelContainer = slot["panel"]
			if li >= logs.size():
				rp.visible = false
				continue
			rp.visible = true
			var entry: Dictionary = logs[li] as Dictionary
			var lbl2: Label = slot["lbl"]
			lbl2.text = String(entry.get("summary_text", ""))
			var delta_r: int = int(entry.get("cash_delta_raw", 0))
			if delta_r > 0:
				lbl2.add_theme_color_override("font_color", _assets.color_of("profit_green"))
			elif delta_r < 0:
				lbl2.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
			else:
				lbl2.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))


func _render_template_selectors(data: Dictionary) -> void:
	var prev_a: String = _selected_opt_meta(_opt_tpl_port_a)
	var prev_b: String = _selected_opt_meta(_opt_tpl_port_b)
	var prev_gab: String = _selected_opt_meta(_opt_tpl_good_ab)
	var prev_gba: String = _selected_opt_meta(_opt_tpl_good_ba)

	var ports: Array = data.get("port_options", []) as Array
	var def_pa: String = String(data.get("default_port_id", "hongkong"))
	var def_pb: String = "fuzhou" if def_pa != "fuzhou" else "ningbo"
	if not prev_a.is_empty():
		def_pa = prev_a
	if not prev_b.is_empty() and prev_b != def_pa:
		def_pb = prev_b

	var port_entries: Array = []
	var has_def_b: bool = false
	for po_v in ports:
		var po: Dictionary = po_v as Dictionary
		var pid: String = String(po["city_id"])
		var label: String = "%s（%s）" % [String(po["name_zh"]), String(po["depth_short"])]
		port_entries.append({"meta": pid, "label": label, "disabled": false})
		if pid == def_pb:
			has_def_b = true
	if (not has_def_b or def_pb == def_pa) and port_entries.size() > 1:
		for pe_v in port_entries:
			var pm: String = String((pe_v as Dictionary)["meta"])
			if pm != def_pa:
				def_pb = pm
				break

	ThemeBuilder.sync_option_button_items(_opt_tpl_port_a, port_entries, def_pa, "")
	ThemeBuilder.sync_option_button_items(_opt_tpl_port_b, port_entries, def_pb, "")

	var goods: Array = data.get("good_options", []) as Array
	var good_ab_entries: Array = []
	var good_ba_entries: Array = [{"meta": "", "label": "不帶回程貨", "disabled": false}]
	for go_v in goods:
		var go: Dictionary = go_v as Dictionary
		var gid: String = String(go["good_id"])
		var g_zh: String = String(go["name_zh"])
		good_ab_entries.append({"meta": gid, "label": g_zh, "disabled": false})
		good_ba_entries.append({"meta": gid, "label": g_zh, "disabled": false})

	ThemeBuilder.sync_option_button_items(_opt_tpl_good_ab, good_ab_entries, prev_gab, "")
	ThemeBuilder.sync_option_button_items(_opt_tpl_good_ba, good_ba_entries, prev_gba, "")


func _render_repair_options(data: Dictionary) -> void:
	var thr_opts: Array = _assets.auto_route_repair_threshold_options_pct()
	var cur_thr: int = int(data.get("auto_repair_threshold_pct", _draft_thr_pct))
	if not thr_opts.has(cur_thr):
		thr_opts.append(cur_thr)
	if not thr_opts.has(_draft_thr_pct):
		thr_opts.append(_draft_thr_pct)
	thr_opts.sort()

	var tgt_opts: Array = _assets.auto_route_repair_target_options_pct()
	var cur_tgt: int = int(data.get("auto_repair_target_pct", _draft_tgt_pct))
	if not tgt_opts.has(cur_tgt):
		tgt_opts.append(cur_tgt)
	if not tgt_opts.has(_draft_tgt_pct):
		tgt_opts.append(_draft_tgt_pct)
	tgt_opts.sort()

	var thr_entries: Array = []
	for p_v in thr_opts:
		var p: int = int(p_v)
		thr_entries.append({"meta": str(p), "label": "%d%%" % p, "disabled": false})
	var tgt_entries: Array = []
	for pt_v in tgt_opts:
		var pt: int = int(pt_v)
		tgt_entries.append({"meta": str(pt), "label": "%d%%" % pt, "disabled": false})

	ThemeBuilder.sync_option_button_items(_opt_repair_thr, thr_entries, str(_draft_thr_pct), "")
	ThemeBuilder.sync_option_button_items(_opt_repair_tgt, tgt_entries, str(_draft_tgt_pct), "")
	_opt_repair_thr.disabled = not _draft_auto_repair_enabled
	_opt_repair_tgt.disabled = not _draft_auto_repair_enabled


func _sync_draft_left_controls() -> void:
	_edit_route_name.text = _draft_route_name
	_chk_auto_repair.button_pressed = _draft_auto_repair_enabled
	_opt_repair_thr.disabled = not _draft_auto_repair_enabled
	_opt_repair_tgt.disabled = not _draft_auto_repair_enabled
	for i in range(_opt_repair_thr.item_count):
		if int(_opt_repair_thr.get_item_metadata(i)) == _draft_thr_pct:
			_opt_repair_thr.select(i)
			break
	for j in range(_opt_repair_tgt.item_count):
		if int(_opt_repair_tgt.get_item_metadata(j)) == _draft_tgt_pct:
			_opt_repair_tgt.select(j)
			break


func _rebuild_stops_ui() -> void:
	for child in _stops_vbox.get_children():
		_stops_vbox.remove_child(child)
		child.free()

	if _draft_stops.is_empty():
		var empty_p := PanelContainer.new()
		empty_p.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(16, 18, false))
		_stops_vbox.add_child(empty_p)
		var empty_lbl := Label.new()
		empty_lbl.text = "尚未配置停靠港。可使用上方「套用範本」一鍵建立雙港循環，或點擊「新增停靠港」逐站編排。"
		empty_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty_lbl.add_theme_font_size_override("font_size", 14)
		empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		empty_p.add_child(empty_lbl)
		_update_toggle_clear_buttons()
		return

	var port_opts: Array = _last_data.get("port_options", []) as Array
	var good_opts: Array = _last_data.get("good_options", []) as Array
	var act_opts: Array = _last_data.get("action_options", []) as Array
	var n_stops: int = _draft_stops.size()

	for s_idx in range(n_stops):
		var st: Dictionary = _draft_stops[s_idx] as Dictionary
		var pid: String = String(st.get("port_id", ""))
		var port_meta: Dictionary = _find_port_option(port_opts, pid)
		var has_wh: bool = bool(port_meta.get("has_warehouse", false))
		var light_warn: bool = bool(port_meta.get("lighterage_warn", false))

		var stop_card := PanelContainer.new()
		stop_card.name = "AutoRouteStopCard_%d" % s_idx
		stop_card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(s_idx, false, 10, 8))
		_stops_vbox.add_child(stop_card)

		var svb := VBoxContainer.new()
		svb.add_theme_constant_override("separation", 6)
		stop_card.add_child(svb)

		var hdr_row := HBoxContainer.new()
		hdr_row.add_theme_constant_override("separation", 6)
		svb.add_child(hdr_row)

		var idx_lbl := Label.new()
		idx_lbl.text = "第 %d 站" % (s_idx + 1)
		idx_lbl.custom_minimum_size = Vector2(54.0, 0.0)
		idx_lbl.add_theme_font_size_override("font_size", 13)
		idx_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_bold_numeric_font(idx_lbl)
		hdr_row.add_child(idx_lbl)

		var opt_port := OptionButton.new()
		opt_port.name = "OptStopPort_%d" % s_idx
		opt_port.custom_minimum_size = Vector2(146.0, 28.0)
		_style_option_parchment(opt_port)
		var p_sel: int = 0
		for pi in range(port_opts.size()):
			var po: Dictionary = port_opts[pi] as Dictionary
			var p_cid: String = String(po["city_id"])
			opt_port.add_item("%s（%s）" % [String(po["name_zh"]), String(po["depth_short"])])
			opt_port.set_item_metadata(pi, p_cid)
			if p_cid == pid:
				p_sel = pi
		if opt_port.item_count > 0:
			opt_port.select(p_sel)
		var cap_si: int = s_idx
		opt_port.item_selected.connect(func(item_i: int) -> void: _on_stop_port_selected(cap_si, opt_port, item_i))
		hdr_row.add_child(opt_port)

		var wh_lbl := Label.new()
		wh_lbl.text = "有商棧" if has_wh else "無商棧"
		wh_lbl.add_theme_font_size_override("font_size", 12)
		wh_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green") if has_wh else _assets.color_of("secondary_ink"))
		hdr_row.add_child(wh_lbl)

		if light_warn:
			var warn_lbl := Label.new()
			warn_lbl.text = "深船淺港駁運"
			warn_lbl.add_theme_font_size_override("font_size", 12)
			warn_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
			hdr_row.add_child(warn_lbl)

		var sp := Control.new()
		sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hdr_row.add_child(sp)

		var btn_up := Button.new()
		btn_up.name = "BtnStopUp_%d" % s_idx
		btn_up.text = "上移"
		btn_up.custom_minimum_size = Vector2(54.0, 26.0)
		btn_up.add_theme_font_size_override("font_size", 12)
		btn_up.disabled = (s_idx == 0)
		_tb.style_compact_secondary_button(btn_up, [6, 2])
		btn_up.pressed.connect(func() -> void: move_stop(cap_si, -1))
		hdr_row.add_child(btn_up)

		var btn_dn := Button.new()
		btn_dn.name = "BtnStopDown_%d" % s_idx
		btn_dn.text = "下移"
		btn_dn.custom_minimum_size = Vector2(54.0, 26.0)
		btn_dn.add_theme_font_size_override("font_size", 12)
		btn_dn.disabled = (s_idx == n_stops - 1)
		_tb.style_compact_secondary_button(btn_dn, [6, 2])
		btn_dn.pressed.connect(func() -> void: move_stop(cap_si, 1))
		hdr_row.add_child(btn_dn)

		var btn_add_act := Button.new()
		btn_add_act.name = "BtnAddStopAction_%d" % s_idx
		btn_add_act.text = "新增指令"
		btn_add_act.custom_minimum_size = Vector2(78.0, 26.0)
		btn_add_act.add_theme_font_size_override("font_size", 12)
		_tb.style_compact_secondary_button(btn_add_act, [8, 2])
		btn_add_act.pressed.connect(func() -> void: add_action(cap_si))
		hdr_row.add_child(btn_add_act)

		var btn_del := Button.new()
		btn_del.name = "BtnDeleteStop_%d" % s_idx
		btn_del.text = "刪除站"
		btn_del.custom_minimum_size = Vector2(68.0, 26.0)
		btn_del.add_theme_font_size_override("font_size", 12)
		_tb.style_compact_danger_button(btn_del, [8, 2])
		btn_del.pressed.connect(func() -> void: delete_stop(cap_si))
		hdr_row.add_child(btn_del)

		var acts: Array = st.get("actions", []) as Array
		if acts.is_empty():
			var no_act_lbl := Label.new()
			no_act_lbl.text = "此站無買賣裝卸指令（僅停靠與依設定檢修）"
			no_act_lbl.add_theme_font_size_override("font_size", 12)
			no_act_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			svb.add_child(no_act_lbl)
			continue

		for a_idx in range(acts.size()):
			var act: Dictionary = acts[a_idx] as Dictionary
			var a_row := HBoxContainer.new()
			a_row.add_theme_constant_override("separation", 6)
			svb.add_child(a_row)

			var a_num := Label.new()
			a_num.text = "%d." % (a_idx + 1)
			a_num.custom_minimum_size = Vector2(22.0, 0.0)
			a_num.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			a_num.add_theme_font_size_override("font_size", 12)
			a_num.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(a_num)
			a_row.add_child(a_num)

			var opt_atype := OptionButton.new()
			opt_atype.name = "OptActionType_%d_%d" % [s_idx, a_idx]
			opt_atype.custom_minimum_size = Vector2(104.0, 28.0)
			_style_option_parchment(opt_atype)
			var cur_at: String = String(act.get("action_type", AutoRoute.ACTION_BUY_FROM_MARKET))
			var at_sel: int = 0
			for ti in range(act_opts.size()):
				var ao: Dictionary = act_opts[ti] as Dictionary
				var at_val: String = String(ao["action_type"])
				opt_atype.add_item(String(ao["label"]))
				opt_atype.set_item_metadata(ti, at_val)
				if at_val == cur_at:
					at_sel = ti
			if opt_atype.item_count > 0:
				opt_atype.select(at_sel)
			var cap_ai: int = a_idx
			opt_atype.item_selected.connect(func(item_i: int) -> void: _on_action_type_selected(cap_si, cap_ai, opt_atype, item_i))
			a_row.add_child(opt_atype)

			var opt_good := OptionButton.new()
			opt_good.name = "OptActionGood_%d_%d" % [s_idx, a_idx]
			opt_good.custom_minimum_size = Vector2(104.0, 28.0)
			_style_option_parchment(opt_good)
			var cur_gid: String = String(act.get("good_id", ""))
			var g_sel: int = 0
			for gi in range(good_opts.size()):
				var go: Dictionary = good_opts[gi] as Dictionary
				var gv: String = String(go["good_id"])
				opt_good.add_item(String(go["name_zh"]))
				opt_good.set_item_metadata(gi, gv)
				if gv == cur_gid:
					g_sel = gi
			if opt_good.item_count > 0:
				opt_good.select(g_sel)
			opt_good.item_selected.connect(func(item_i: int) -> void: _on_action_good_selected(cap_si, cap_ai, opt_good, item_i))
			a_row.add_child(opt_good)

			var is_unlim: bool = bool(act.get("unlimited_qty", true))
			var chk_unlim := CheckBox.new()
			chk_unlim.name = "ChkActionUnlimited_%d_%d" % [s_idx, a_idx]
			chk_unlim.text = "不限"
			chk_unlim.button_pressed = is_unlim
			chk_unlim.add_theme_font_size_override("font_size", 12)
			_style_checkbox(chk_unlim)
			a_row.add_child(chk_unlim)

			var edit_qty := LineEdit.new()
			edit_qty.name = "EditActionQty_%d_%d" % [s_idx, a_idx]
			edit_qty.custom_minimum_size = Vector2(72.0, 28.0)
			edit_qty.max_length = QTY_INPUT_MAX_CHARS
			edit_qty.alignment = HORIZONTAL_ALIGNMENT_RIGHT
			edit_qty.placeholder_text = "件數"
			var q_u: int = int(act.get("qty_units", DEFAULT_STOP_ACTION_QTY_UNITS))
			edit_qty.text = "" if is_unlim else str(maxi(1, q_u))
			edit_qty.editable = not is_unlim
			edit_qty.add_theme_font_size_override("font_size", 12)
			_tb.apply_numeric_font(edit_qty)
			_style_line_edit(edit_qty)
			edit_qty.text_changed.connect(func(new_t: String) -> void: _on_action_qty_changed(cap_si, cap_ai, new_t))
			a_row.add_child(edit_qty)

			chk_unlim.toggled.connect(func(pressed_v: bool) -> void:
				_on_action_unlimited_toggled(cap_si, cap_ai, pressed_v, edit_qty)
			)

			var uses_px: bool = (cur_at == AutoRoute.ACTION_BUY_FROM_MARKET or cur_at == AutoRoute.ACTION_SELL_TO_MARKET)
			var px_lbl := Label.new()
			px_lbl.text = "上限" if cur_at == AutoRoute.ACTION_BUY_FROM_MARKET else ("底價" if cur_at == AutoRoute.ACTION_SELL_TO_MARKET else "免稅")
			px_lbl.custom_minimum_size = Vector2(30.0, 0.0)
			px_lbl.add_theme_font_size_override("font_size", 12)
			px_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			a_row.add_child(px_lbl)

			var edit_px := LineEdit.new()
			edit_px.name = "EditActionPrice_%d_%d" % [s_idx, a_idx]
			edit_px.custom_minimum_size = Vector2(88.0, 28.0)
			edit_px.max_length = PRICE_INPUT_MAX_CHARS
			edit_px.alignment = HORIZONTAL_ALIGNMENT_RIGHT
			edit_px.editable = uses_px
			edit_px.placeholder_text = "不限價" if uses_px else "—"
			edit_px.text = String(act.get("price_limit_text", "")) if uses_px else ""
			edit_px.add_theme_font_size_override("font_size", 12)
			_tb.apply_numeric_font(edit_px)
			_style_line_edit(edit_px)
			edit_px.text_changed.connect(func(new_t: String) -> void: _on_action_price_changed(cap_si, cap_ai, new_t))
			a_row.add_child(edit_px)

			var btn_rm_act := Button.new()
			btn_rm_act.name = "BtnRemoveAction_%d_%d" % [s_idx, a_idx]
			btn_rm_act.text = "移除"
			btn_rm_act.custom_minimum_size = Vector2(54.0, 26.0)
			btn_rm_act.add_theme_font_size_override("font_size", 12)
			_tb.style_compact_secondary_button(btn_rm_act, [6, 2])
			btn_rm_act.pressed.connect(func() -> void: remove_action(cap_si, cap_ai))
			a_row.add_child(btn_rm_act)

	_update_toggle_clear_buttons()


func _update_toggle_clear_buttons() -> void:
	var has_route: bool = bool(_last_data.get("has_route", false))
	var enabled: bool = bool(_last_data.get("enabled", false))
	if has_route:
		_btn_toggle.text = "暫停" if enabled else "啟用"
		_btn_toggle.disabled = false
		_btn_clear.disabled = false
	else:
		_btn_toggle.text = "啟用"
		_btn_toggle.disabled = _draft_stops.size() < AutoRoute.MIN_ROUTE_STOPS
		_btn_clear.disabled = _draft_stops.is_empty()


func _find_port_option(port_opts: Array, pid: String) -> Dictionary:
	for po_v in port_opts:
		var po: Dictionary = po_v as Dictionary
		if String(po.get("city_id", "")) == pid:
			return po
	return {}


func _selected_opt_meta(opt: OptionButton) -> String:
	if opt == null or opt.item_count <= 0 or opt.selected < 0:
		return ""
	var md: Variant = opt.get_item_metadata(opt.selected)
	return String(md) if md != null else ""


func _on_fleet_selected(idx: int) -> void:
	if _syncing_controls:
		return
	var fid: String = String(_opt_fleet.get_item_metadata(idx))
	if fid.is_empty() or fid == _fleet_id:
		return
	set_fleet(fid)
	fleet_selection_sync_requested.emit(fid)


func _on_route_name_changed(new_txt: String) -> void:
	if _syncing_controls:
		return
	_draft_route_name = new_txt
	_dirty = true


func _on_auto_repair_toggled(pressed_v: bool) -> void:
	if _syncing_controls:
		return
	_draft_auto_repair_enabled = pressed_v
	_opt_repair_thr.disabled = not pressed_v
	_opt_repair_tgt.disabled = not pressed_v
	_dirty = true


func _on_repair_thr_selected(idx: int) -> void:
	if _syncing_controls:
		return
	_draft_thr_pct = int(_opt_repair_thr.get_item_metadata(idx))
	_dirty = true


func _on_repair_tgt_selected(idx: int) -> void:
	if _syncing_controls:
		return
	_draft_tgt_pct = int(_opt_repair_tgt.get_item_metadata(idx))
	_dirty = true


func _on_apply_template_pressed() -> void:
	var pa: String = _selected_opt_meta(_opt_tpl_port_a)
	var pb: String = _selected_opt_meta(_opt_tpl_port_b)
	var gab: String = _selected_opt_meta(_opt_tpl_good_ab)
	var gba: String = _selected_opt_meta(_opt_tpl_good_ba)
	apply_shuttle_template(pa, pb, gab, gba)


func apply_shuttle_template(port_a: String = "", port_b: String = "", good_ab: String = "", good_ba: String = "") -> void:
	if _session == null:
		return
	var res: Dictionary = _session.build_auto_route_shuttle_template(port_a, port_b, good_ab, good_ba)
	if not bool(res.get("ok", false)):
		_set_status(String(res.get("error", "套用雙港範本失敗")), true)
		return
	_draft_stops = (res.get("stops", []) as Array).duplicate(true)
	if _draft_route_name.strip_edges().is_empty() or _draft_route_name.begins_with("自動航線"):
		_draft_route_name = String(res.get("route_name_suggestion", _draft_route_name))
		_syncing_controls = true
		_edit_route_name.text = _draft_route_name
		_syncing_controls = false
	_dirty = true
	_rebuild_stops_ui()
	_set_status("已套用雙港往復範本，可微調件數與限價後儲存", false)


func add_stop(port_id: String = "") -> void:
	var port_opts: Array = _last_data.get("port_options", []) as Array
	if port_opts.is_empty():
		return
	var pick_pid: String = port_id.strip_edges()
	if pick_pid.is_empty():
		var last_pid: String = String((_draft_stops.back() as Dictionary).get("port_id", "")) if not _draft_stops.is_empty() else ""
		for po_v in port_opts:
			var cand: String = String((po_v as Dictionary).get("city_id", ""))
			if cand != last_pid:
				pick_pid = cand
				break
		if pick_pid.is_empty():
			pick_pid = String((port_opts[0] as Dictionary).get("city_id", "hongkong"))
	_draft_stops.append({
		"stop_index": _draft_stops.size(),
		"port_id": pick_pid,
		"actions": [],
	})
	_dirty = true
	_rebuild_stops_ui()
	_set_status("已新增停靠港「%s」" % _session.node_name_zh(pick_pid), false)


func move_stop(idx: int, delta: int) -> void:
	var target: int = idx + delta
	if idx < 0 or idx >= _draft_stops.size() or target < 0 or target >= _draft_stops.size():
		return
	var tmp: Variant = _draft_stops[idx]
	_draft_stops[idx] = _draft_stops[target]
	_draft_stops[target] = tmp
	_dirty = true
	_rebuild_stops_ui()


func delete_stop(idx: int) -> void:
	if idx < 0 or idx >= _draft_stops.size():
		return
	_draft_stops.remove_at(idx)
	_dirty = true
	_rebuild_stops_ui()


func add_action(stop_idx: int) -> void:
	if stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var good_opts: Array = _last_data.get("good_options", []) as Array
	var def_gid: String = String((good_opts[0] as Dictionary).get("good_id", "grain")) if not good_opts.is_empty() else "grain"
	var st: Dictionary = _draft_stops[stop_idx] as Dictionary
	var acts: Array = st.get("actions", []) as Array
	acts.append({
		"action_type": AutoRoute.ACTION_BUY_FROM_MARKET,
		"good_id": def_gid,
		"unlimited_qty": true,
		"qty_units": DEFAULT_STOP_ACTION_QTY_UNITS,
		"price_limit_text": "",
	})
	st["actions"] = acts
	_dirty = true
	_rebuild_stops_ui()


func remove_action(stop_idx: int, action_idx: int) -> void:
	if stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var st: Dictionary = _draft_stops[stop_idx] as Dictionary
	var acts: Array = st.get("actions", []) as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	acts.remove_at(action_idx)
	st["actions"] = acts
	_dirty = true
	_rebuild_stops_ui()


func _on_stop_port_selected(stop_idx: int, opt: OptionButton, item_i: int) -> void:
	if _syncing_controls or stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var pid: String = String(opt.get_item_metadata(item_i))
	(_draft_stops[stop_idx] as Dictionary)["port_id"] = pid
	_dirty = true
	_rebuild_stops_ui()


func _on_action_type_selected(stop_idx: int, action_idx: int, opt: OptionButton, item_i: int) -> void:
	if _syncing_controls or stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = (_draft_stops[stop_idx] as Dictionary).get("actions", []) as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	var at_val: String = String(opt.get_item_metadata(item_i))
	(acts[action_idx] as Dictionary)["action_type"] = at_val
	_dirty = true
	_rebuild_stops_ui()


func _on_action_good_selected(stop_idx: int, action_idx: int, opt: OptionButton, item_i: int) -> void:
	if _syncing_controls or stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = (_draft_stops[stop_idx] as Dictionary).get("actions", []) as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	(acts[action_idx] as Dictionary)["good_id"] = String(opt.get_item_metadata(item_i))
	_dirty = true


func _on_action_unlimited_toggled(stop_idx: int, action_idx: int, pressed_v: bool, edit_qty: LineEdit) -> void:
	if _syncing_controls or stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = (_draft_stops[stop_idx] as Dictionary).get("actions", []) as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	var act: Dictionary = acts[action_idx] as Dictionary
	act["unlimited_qty"] = pressed_v
	edit_qty.editable = not pressed_v
	if pressed_v:
		edit_qty.text = ""
	else:
		var q_u: int = int(act.get("qty_units", 0))
		if q_u <= 0:
			q_u = DEFAULT_STOP_ACTION_QTY_UNITS
			act["qty_units"] = q_u
		edit_qty.text = str(q_u)
	_dirty = true


func _on_action_qty_changed(stop_idx: int, action_idx: int, new_txt: String) -> void:
	if _syncing_controls or stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = (_draft_stops[stop_idx] as Dictionary).get("actions", []) as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	var s: String = new_txt.strip_edges()
	var parsed: int = 0
	if not s.is_empty() and s.is_valid_int():
		parsed = clampi(int(s), 0, MAX_ACTION_QTY_UNITS)
	(acts[action_idx] as Dictionary)["qty_units"] = parsed
	_dirty = true


func _on_action_price_changed(stop_idx: int, action_idx: int, new_txt: String) -> void:
	if _syncing_controls or stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = (_draft_stops[stop_idx] as Dictionary).get("actions", []) as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	(acts[action_idx] as Dictionary)["price_limit_text"] = new_txt.strip_edges()
	_dirty = true


func save_draft(force_enable: Variant = null) -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "工作階段尚未建立"}
	var target_en: bool = _draft_enabled if force_enable == null else bool(force_enable)
	var ui_spec: Dictionary = {
		"route_name": _draft_route_name,
		"enabled": target_en,
		"auto_repair_enabled": _draft_auto_repair_enabled,
		"auto_repair_threshold_pct": _draft_thr_pct,
		"auto_repair_target_pct": _draft_tgt_pct,
		"stops": _draft_stops,
	}
	var res: Dictionary = _session.execute_save_player_auto_route(_fleet_id, ui_spec)
	if not bool(res.get("ok", false)):
		var err: String = String(res.get("error", "儲存航線失敗"))
		_set_status(err, true)
		return res
	_dirty = false
	_reload_from_session(true)
	var msg: String = String(res.get("message", "已儲存自動航線"))
	_set_status(msg, false)
	world_state_mutated.emit(msg)
	return res


func toggle_route_enabled() -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "工作階段尚未建立"}
	var has_route: bool = bool(_last_data.get("has_route", false))
	if not has_route or _dirty:
		var target_en: bool = true if not has_route else (not _draft_enabled)
		return save_draft(target_en)
	var res: Dictionary = _session.execute_toggle_player_auto_route(_fleet_id)
	if not bool(res.get("ok", false)):
		var err: String = String(res.get("error", "切換航線失敗"))
		_set_status(err, true)
		return res
	_dirty = false
	_reload_from_session(true)
	var msg: String = String(res.get("message", "已切換自動航線狀態"))
	_set_status(msg, false)
	world_state_mutated.emit(msg)
	return res


func clear_route() -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "工作階段尚未建立"}
	var has_route: bool = bool(_last_data.get("has_route", false))
	if not has_route:
		_draft_stops.clear()
		_draft_enabled = false
		_dirty = false
		_rebuild_stops_ui()
		_set_status("已清空草稿站點", false)
		return {"ok": true, "message": "已清空草稿站點"}
	var res: Dictionary = _session.execute_clear_player_auto_route(_fleet_id)
	if not bool(res.get("ok", false)):
		var err: String = String(res.get("error", "清空航線失敗"))
		_set_status(err, true)
		return res
	_dirty = false
	_reload_from_session(true)
	var msg: String = String(res.get("message", "已清空自動航線"))
	_set_status(msg, false)
	world_state_mutated.emit(msg)
	return res


func _set_status(msg: String, is_err: bool) -> void:
	if _status_lbl == null:
		return
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override(
		"font_color",
		_assets.color_of("vermilion_red") if is_err else _assets.color_of("secondary_ink")
	)


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_draft_snapshot() -> Dictionary:
	return {
		"fleet_id": _fleet_id,
		"route_name": _draft_route_name,
		"enabled": _draft_enabled,
		"auto_repair_enabled": _draft_auto_repair_enabled,
		"auto_repair_threshold_pct": _draft_thr_pct,
		"auto_repair_target_pct": _draft_tgt_pct,
		"stops": _draft_stops.duplicate(true),
		"dirty": _dirty,
	}


func get_controls() -> Dictionary:
	return {
		"opt_fleet": _opt_fleet,
		"edit_route_name": _edit_route_name,
		"btn_save": _btn_save,
		"btn_toggle": _btn_toggle,
		"btn_clear": _btn_clear,
		"chk_auto_repair": _chk_auto_repair,
		"opt_repair_thr": _opt_repair_thr,
		"opt_repair_tgt": _opt_repair_tgt,
		"opt_tpl_port_a": _opt_tpl_port_a,
		"opt_tpl_port_b": _opt_tpl_port_b,
		"opt_tpl_good_ab": _opt_tpl_good_ab,
		"opt_tpl_good_ba": _opt_tpl_good_ba,
		"btn_apply_tpl": _btn_apply_tpl,
		"btn_add_stop": _btn_add_stop,
		"stops_vbox": _stops_vbox,
		"logs_vbox": _logs_vbox,
		"status_lbl": _status_lbl,
		"close_btn": _btn_close,
	}
