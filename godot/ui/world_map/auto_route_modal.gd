extends Control
## G8D 批次二「自動循環航線雙欄配置彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 全面換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UIInkDivider、UIPaperGridFrame（素雅無格底框）、
##    UIPhysicalBar（物理船體耐久與貨艙木槽）、UISealBadge 與 UIMotion；原生控制項繼承 ThemeBuilder 貼皮；
## 2. 完整保留雙港往復範本、多站點／純字串限價指令、自動修船門檻、環形日誌與 M7-3 跨 Tick 池化契約。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal fleet_selection_sync_requested(fleet_id: String)

const AutoRoute = preload("res://core/shipping/auto_route.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const DEFAULT_MODAL_X: int = 40
const DEFAULT_MODAL_Y: int = 80
const DEFAULT_MODAL_W: int = 1480
const DEFAULT_MODAL_H: int = 960
const FRAME_MARGIN_PX: int = 36
const LEFT_COL_WIDTH_PX: float = 430.0
const DEFAULT_STOP_ACTION_QTY_UNITS: int = 10
const MAX_ACTION_QTY_UNITS: int = 99999
const ROUTE_NAME_MAX_CHARS: int = 24
const QTY_INPUT_MAX_CHARS: int = 6
const PRICE_INPUT_MAX_CHARS: int = 14

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")
const CARD_BAMBOO_TINT := Color(0.95, 0.93, 0.89, 1.0)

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

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _opt_fleet: OptionButton = null
var _route_seal: UISealBadge = null
var _status_badge_lbl: Label = null
var _days_badge_lbl: Label = null
var _btn_close: Button = null

var _fleet_summary_lbl: Label = null
var _hull_bar: UIPhysicalBar = null
var _cargo_bar: UIPhysicalBar = null
var _target_port_lbl: Label = null
var _edit_route_name: LineEdit = null
var _btn_save: Button = null
var _btn_toggle: Button = null
var _btn_clear: Button = null

var _chk_auto_repair: CheckBox = null
var _opt_repair_thr: OptionButton = null
var _opt_repair_tgt: OptionButton = null
var _logs_vbox: VBoxContainer = null
var _log_empty_card: PanelContainer = null
var _log_empty_lbl: Label = null
var _log_rows_pool: Array = []
var _sum_stops_lbl: Label = null
var _sum_acts_lbl: Label = null
var _sum_repair_lbl: Label = null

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

	_backdrop = ColorRect.new()
	_backdrop.name = "AutoRouteModalBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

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
	_frame_panel.clip_contents = false
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_frame_panel.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	add_child(_frame_panel)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "AutoRouteRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 置頂烏木嵌銅標題木匾（內嵌胡桃木船隊下拉選單與古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "自動循環航線設定", "多港限價巡航 · 自動進塢檢修", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "AutoRouteModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseAutoRouteModal"
		_btn_close.tooltip_text = "關閉（Esc）"

	var hdr_row: HBoxContainer = _plaque.get_header_row()
	_opt_fleet = OptionButton.new()
	_opt_fleet.name = "OptAutoRouteFleet"
	_opt_fleet.custom_minimum_size = Vector2(220.0, 32.0)
	_opt_fleet.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_opt_fleet.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_fleet)
	_opt_fleet.item_selected.connect(_on_fleet_selected)
	hdr_row.add_child(_opt_fleet)
	if _btn_close != null:
		hdr_row.move_child(_opt_fleet, _btn_close.get_index())

	var body_split := HBoxContainer.new()
	body_split.name = "AutoRouteSplitBody"
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 14)
	_root_vbox.add_child(body_split)

	_build_left_column(body_split)
	_build_right_column(body_split)

	_status_lbl = Label.new()
	_status_lbl.name = "AutoRouteStatusLabel"
	_status_lbl.text = ""
	_status_lbl.visible = false
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _build_left_column(parent: HBoxContainer) -> void:
	var left_col := VBoxContainer.new()
	left_col.name = "AutoRouteLeftColumn"
	left_col.custom_minimum_size = Vector2(LEFT_COL_WIDTH_PX, 0.0)
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.add_theme_constant_override("separation", 10)
	parent.add_child(left_col)

	# 1. 船隊概況與航線總控卡
	var ctrl_card := PanelContainer.new()
	ctrl_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
	left_col.add_child(ctrl_card)

	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 8)
	ctrl_card.add_child(cvb)

	var state_row := HBoxContainer.new()
	state_row.add_theme_constant_override("separation", 8)
	cvb.add_child(state_row)

	_route_seal = UISealBadge.new()
	_route_seal.setup(_assets, _tb, "待設", 38)
	state_row.add_child(_route_seal)

	var st_meta_vb := VBoxContainer.new()
	st_meta_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	st_meta_vb.add_theme_constant_override("separation", 2)
	state_row.add_child(st_meta_vb)

	var st_top := HBoxContainer.new()
	st_top.add_theme_constant_override("separation", 8)
	st_meta_vb.add_child(st_top)

	_status_badge_lbl = Label.new()
	_status_badge_lbl.text = "未設定"
	_status_badge_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_badge_lbl.add_theme_font_override("font", _tb.bold_font())
	_status_badge_lbl.add_theme_font_size_override("font_size", 15)
	_status_badge_lbl.add_theme_color_override("font_color", INK_DARK)
	st_top.add_child(_status_badge_lbl)

	_days_badge_lbl = Label.new()
	_days_badge_lbl.text = "已行 0 日"
	_days_badge_lbl.add_theme_font_size_override("font_size", 13)
	_days_badge_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_bold_numeric_font(_days_badge_lbl)
	st_top.add_child(_days_badge_lbl)

	_fleet_summary_lbl = Label.new()
	_fleet_summary_lbl.text = "船隊：—"
	_fleet_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_fleet_summary_lbl.add_theme_font_size_override("font_size", 12)
	_fleet_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_fleet_summary_lbl)
	st_meta_vb.add_child(_fleet_summary_lbl)

	var bars_vb := VBoxContainer.new()
	bars_vb.add_theme_constant_override("separation", 6)
	cvb.add_child(bars_vb)

	_hull_bar = UIPhysicalBar.new()
	_hull_bar.name = "AutoRouteHullBar"
	_hull_bar.setup(_assets, _tb, UIPhysicalBar.MODE_HULL, 100, "100%", "船體耐久度", 18, true, 52)
	bars_vb.add_child(_hull_bar)

	_cargo_bar = UIPhysicalBar.new()
	_cargo_bar.name = "AutoRouteCargoBar"
	_cargo_bar.setup(_assets, _tb, UIPhysicalBar.MODE_CARGO, 0, "0 / 0 格", "貨艙載重", 18, true, 76)
	bars_vb.add_child(_cargo_bar)

	_target_port_lbl = Label.new()
	_target_port_lbl.text = "下一停靠港：—"
	_target_port_lbl.add_theme_font_size_override("font_size", 13)
	_target_port_lbl.add_theme_color_override("font_color", INK_DARK)
	cvb.add_child(_target_port_lbl)

	var nm_row := HBoxContainer.new()
	nm_row.add_theme_constant_override("separation", 8)
	cvb.add_child(nm_row)

	var nm_lbl := Label.new()
	nm_lbl.text = "航線名稱"
	nm_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	nm_lbl.add_theme_font_size_override("font_size", 13)
	nm_lbl.add_theme_color_override("font_color", INK_DARK)
	nm_row.add_child(nm_lbl)

	_edit_route_name = LineEdit.new()
	_edit_route_name.name = "EditAutoRouteName"
	_edit_route_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_edit_route_name.custom_minimum_size = Vector2(0.0, 34.0)
	_edit_route_name.max_length = ROUTE_NAME_MAX_CHARS
	_edit_route_name.placeholder_text = "輸入航線名稱"
	_edit_route_name.add_theme_font_size_override("font_size", 14)
	_edit_route_name.text_changed.connect(_on_route_name_changed)
	nm_row.add_child(_edit_route_name)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 8)
	cvb.add_child(btn_row)

	_btn_save = Button.new()
	_btn_save.name = "BtnSaveAutoRoute"
	_btn_save.text = "儲存航線"
	_btn_save.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_save.custom_minimum_size = Vector2(0.0, 36.0)
	_btn_save.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_save, [10, 4], "compact")
	UIMotion.attach_button_feedback(_btn_save)
	_btn_save.pressed.connect(func() -> void: save_draft())
	btn_row.add_child(_btn_save)

	_btn_toggle = Button.new()
	_btn_toggle.name = "BtnToggleAutoRoute"
	_btn_toggle.text = "啟用"
	_btn_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_toggle.custom_minimum_size = Vector2(0.0, 36.0)
	_btn_toggle.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_toggle, [10, 4], "compact")
	UIMotion.attach_button_feedback(_btn_toggle)
	_btn_toggle.pressed.connect(func() -> void: toggle_route_enabled())
	btn_row.add_child(_btn_toggle)

	_btn_clear = Button.new()
	_btn_clear.name = "BtnClearAutoRoute"
	_btn_clear.text = "清空"
	_btn_clear.custom_minimum_size = Vector2(78.0, 36.0)
	_btn_clear.add_theme_font_size_override("font_size", 14)
	_tb.style_danger_button(_btn_clear, [10, 4], "compact")
	UIMotion.attach_button_feedback(_btn_clear)
	_btn_clear.pressed.connect(func() -> void: clear_route())
	btn_row.add_child(_btn_clear)

	# 2. 自動進塢修船設置卡（繼承全域硃砂勾選框與胡桃木下拉）
	var rep_card := PanelContainer.new()
	rep_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	left_col.add_child(rep_card)

	var rvb := VBoxContainer.new()
	rvb.add_theme_constant_override("separation", 6)
	rep_card.add_child(rvb)

	_chk_auto_repair = CheckBox.new()
	_chk_auto_repair.name = "ChkAutoRepairEnabled"
	_chk_auto_repair.text = "進港時自動進塢修船"
	_chk_auto_repair.add_theme_font_size_override("font_size", 14)
	_chk_auto_repair.toggled.connect(_on_auto_repair_toggled)
	rvb.add_child(_chk_auto_repair)

	var rep_opt_row := HBoxContainer.new()
	rep_opt_row.add_theme_constant_override("separation", 8)
	rvb.add_child(rep_opt_row)

	var thr_lbl := Label.new()
	thr_lbl.text = "觸發 ≤"
	thr_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	thr_lbl.add_theme_font_size_override("font_size", 13)
	thr_lbl.add_theme_color_override("font_color", INK_SUB)
	rep_opt_row.add_child(thr_lbl)

	_opt_repair_thr = OptionButton.new()
	_opt_repair_thr.name = "OptRepairThreshold"
	_opt_repair_thr.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_repair_thr.custom_minimum_size = Vector2(0.0, 32.0)
	_opt_repair_thr.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_repair_thr)
	_opt_repair_thr.item_selected.connect(_on_repair_thr_selected)
	rep_opt_row.add_child(_opt_repair_thr)

	var tgt_lbl := Label.new()
	tgt_lbl.text = "修至"
	tgt_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tgt_lbl.add_theme_font_size_override("font_size", 13)
	tgt_lbl.add_theme_color_override("font_color", INK_SUB)
	rep_opt_row.add_child(tgt_lbl)

	_opt_repair_tgt = OptionButton.new()
	_opt_repair_tgt.name = "OptRepairTarget"
	_opt_repair_tgt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_repair_tgt.custom_minimum_size = Vector2(0.0, 32.0)
	_opt_repair_tgt.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_repair_tgt)
	_opt_repair_tgt.item_selected.connect(_on_repair_tgt_selected)
	rep_opt_row.add_child(_opt_repair_tgt)

	# 3. 近期航行與成交日誌（朱絲欄宣紙內框）
	var log_grid := UIPaperGridFrame.new()
	log_grid.setup(_assets, _tb)
	log_grid.name = "AutoRouteLogsPaperGrid"
	log_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.add_child(log_grid)

	var lvb: VBoxContainer = log_grid.body_container()
	lvb.add_theme_constant_override("separation", 6)

	var log_hdr := Label.new()
	log_hdr.text = "近期航行與成交日誌（併入船隊帳冊）"
	log_hdr.add_theme_font_override("font", _tb.bold_font())
	log_hdr.add_theme_font_size_override("font_size", 14)
	log_hdr.add_theme_color_override("font_color", INK_DARK)
	lvb.add_child(log_hdr)

	var log_div := UIInkDivider.new()
	log_div.setup(_assets, 8, 0)
	lvb.add_child(log_div)

	var log_scroll := ScrollContainer.new()
	log_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	log_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lvb.add_child(log_scroll)

	_logs_vbox = VBoxContainer.new()
	_logs_vbox.name = "AutoRouteLogsVBox"
	_logs_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_logs_vbox.add_theme_constant_override("separation", 4)
	_tb.wrap_scroll_content(log_scroll, _logs_vbox, 14)


func _build_right_column(parent: HBoxContainer) -> void:
	var right_col := VBoxContainer.new()
	right_col.name = "AutoRouteRightColumn"
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_theme_constant_override("separation", 10)
	parent.add_child(right_col)

	# 雙港往復快捷範本（兩列排版確保下拉寬裕不擠壓）
	var tpl_card := PanelContainer.new()
	tpl_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 9, CARD_BAMBOO_TINT))
	right_col.add_child(tpl_card)

	var tvb := VBoxContainer.new()
	tvb.add_theme_constant_override("separation", 7)
	tpl_card.add_child(tvb)

	var tpl_row1 := HBoxContainer.new()
	tpl_row1.add_theme_constant_override("separation", 8)
	tvb.add_child(tpl_row1)

	var tpl_lbl := Label.new()
	tpl_lbl.text = "雙港範本"
	tpl_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tpl_lbl.add_theme_font_override("font", _tb.bold_font())
	tpl_lbl.add_theme_font_size_override("font_size", 14)
	tpl_lbl.add_theme_color_override("font_color", INK_DARK)
	tpl_row1.add_child(tpl_lbl)

	_opt_tpl_port_a = OptionButton.new()
	_opt_tpl_port_a.name = "OptTemplatePortA"
	_opt_tpl_port_a.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_tpl_port_a.custom_minimum_size = Vector2(148.0, 32.0)
	_opt_tpl_port_a.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_tpl_port_a)
	tpl_row1.add_child(_opt_tpl_port_a)

	var arrow_lbl := Label.new()
	arrow_lbl.text = "⇄"
	arrow_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	arrow_lbl.add_theme_font_size_override("font_size", 15)
	arrow_lbl.add_theme_color_override("font_color", INK_BRONZE)
	tpl_row1.add_child(arrow_lbl)

	_opt_tpl_port_b = OptionButton.new()
	_opt_tpl_port_b.name = "OptTemplatePortB"
	_opt_tpl_port_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_tpl_port_b.custom_minimum_size = Vector2(148.0, 32.0)
	_opt_tpl_port_b.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_tpl_port_b)
	tpl_row1.add_child(_opt_tpl_port_b)

	var g1_lbl := Label.new()
	g1_lbl.text = "去程"
	g1_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	g1_lbl.add_theme_font_size_override("font_size", 13)
	g1_lbl.add_theme_color_override("font_color", INK_SUB)
	tpl_row1.add_child(g1_lbl)

	_opt_tpl_good_ab = OptionButton.new()
	_opt_tpl_good_ab.name = "OptTemplateGoodAB"
	_opt_tpl_good_ab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_tpl_good_ab.custom_minimum_size = Vector2(126.0, 32.0)
	_opt_tpl_good_ab.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_tpl_good_ab)
	tpl_row1.add_child(_opt_tpl_good_ab)

	var g2_lbl := Label.new()
	g2_lbl.text = "回程"
	g2_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	g2_lbl.add_theme_font_size_override("font_size", 13)
	g2_lbl.add_theme_color_override("font_color", INK_SUB)
	tpl_row1.add_child(g2_lbl)

	_opt_tpl_good_ba = OptionButton.new()
	_opt_tpl_good_ba.name = "OptTemplateGoodBA"
	_opt_tpl_good_ba.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_tpl_good_ba.custom_minimum_size = Vector2(138.0, 32.0)
	_opt_tpl_good_ba.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_tpl_good_ba)
	tpl_row1.add_child(_opt_tpl_good_ba)

	var tpl_row2 := HBoxContainer.new()
	tpl_row2.add_theme_constant_override("separation", 10)
	tvb.add_child(tpl_row2)

	var note_lbl := Label.new()
	note_lbl.text = "限價留空即不限價（如 15.50）"
	note_lbl.tooltip_text = "單站執行次序：賣出卸棧 → 自動修船 → 買入裝船 → 啟航下一站；限價留空即依市價成交"
	note_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	note_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	note_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	note_lbl.add_theme_font_size_override("font_size", 12)
	note_lbl.add_theme_color_override("font_color", INK_SUB)
	tpl_row2.add_child(note_lbl)

	_btn_apply_tpl = Button.new()
	_btn_apply_tpl.name = "BtnApplyShuttleTemplate"
	_btn_apply_tpl.text = "套用範本"
	_btn_apply_tpl.custom_minimum_size = Vector2(104.0, 32.0)
	_btn_apply_tpl.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_apply_tpl, [10, 3])
	UIMotion.attach_button_feedback(_btn_apply_tpl)
	_btn_apply_tpl.pressed.connect(_on_apply_template_pressed)
	tpl_row2.add_child(_btn_apply_tpl)

	_btn_add_stop = Button.new()
	_btn_add_stop.name = "BtnAddStop"
	_btn_add_stop.text = "新增停靠港"
	_btn_add_stop.custom_minimum_size = Vector2(118.0, 32.0)
	_btn_add_stop.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_btn_add_stop, [10, 3])
	UIMotion.attach_button_feedback(_btn_add_stop)
	_btn_add_stop.pressed.connect(func() -> void: add_stop(""))
	tpl_row2.add_child(_btn_add_stop)

	# 停靠港站點編排區（朱絲欄宣紙內框）
	var stops_grid := UIPaperGridFrame.new()
	stops_grid.setup(_assets, _tb)
	stops_grid.name = "AutoRouteStopsPaperGrid"
	stops_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stops_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_child(stops_grid)

	var st_vb: VBoxContainer = stops_grid.body_container()
	st_vb.add_theme_constant_override("separation", 6)

	var stops_hdr := Label.new()
	stops_hdr.text = "停靠港序與買賣裝卸指令"
	stops_hdr.add_theme_font_override("font", _tb.bold_font())
	stops_hdr.add_theme_font_size_override("font_size", 14)
	stops_hdr.add_theme_color_override("font_color", INK_DARK)
	st_vb.add_child(stops_hdr)

	var st_div := UIInkDivider.new()
	st_div.setup(_assets, 8, 0)
	st_vb.add_child(st_div)

	var sum_row := HBoxContainer.new()
	sum_row.name = "AutoRouteSummaryRow"
	sum_row.add_theme_constant_override("separation", 10)
	st_vb.add_child(sum_row)
	_sum_stops_lbl = _make_summary_card(sum_row, "已排停靠港", "0 港", INK_DARK)
	_sum_acts_lbl = _make_summary_card(sum_row, "買賣裝卸指令", "0 條", INK_BRONZE)
	_sum_repair_lbl = _make_summary_card(sum_row, "進塢修船", "未啟用", INK_PROFIT)

	var stop_scroll := ScrollContainer.new()
	stop_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stop_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	st_vb.add_child(stop_scroll)

	_stops_vbox = VBoxContainer.new()
	_stops_vbox.name = "AutoRouteStopsVBox"
	_stops_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_stops_vbox.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(stop_scroll, _stops_vbox, 14)


func _make_summary_card(parent: Node, cap_txt: String, init_val: String, val_col: Color) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 7, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = init_val
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func open_modal(p_fleet_id: String = "") -> void:
	_dirty = false
	if not p_fleet_id.is_empty():
		_fleet_id = p_fleet_id
	elif _fleet_id.is_empty():
		var fleets: Array = _session.all_player_fleets()
		if not fleets.is_empty():
			_fleet_id = String((fleets[0]).fleet_id)
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	_reload_from_session(true)
	_set_status("請編排停靠港與限價指令後點擊「儲存航線」", false)


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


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
		_route_seal.set_seal_text("巡航")
		_status_badge_lbl.add_theme_color_override("font_color", INK_PROFIT)
	elif has_route:
		_route_seal.set_seal_text("停航")
		_status_badge_lbl.add_theme_color_override("font_color", INK_BRONZE)
	else:
		_route_seal.set_seal_text("待設")
		_status_badge_lbl.add_theme_color_override("font_color", INK_SUB)

	_days_badge_lbl.text = "已行 %d 日" % int(data.get("active_days", 0))
	_fleet_summary_lbl.text = "%s · %s" % [
		String(data.get("fleet_name", "")),
		String(data.get("location_text", "")),
	]

	var hull_pct: int = clampi(int(data.get("hull_pct_int", 100)), 0, 100)
	_hull_bar.set_value(hull_pct, "%d%%" % hull_pct, "船體耐久度：%d%%" % hull_pct)

	var c_used_i: int = int(data.get("cargo_used_int", 0))
	var c_cap_i: int = int(data.get("cargo_cap_int", 0))
	var c_exact: String = String(data.get("cargo_used_exact_text", ""))
	_cargo_bar.set_cargo_ints(c_used_i, maxi(1, c_cap_i), c_exact)

	_target_port_lbl.text = "下一停靠港：%s" % String(data.get("current_target_port_zh", "—"))
	_update_toggle_clear_buttons()

	var logs: Array = data.get("recent_logs", []) as Array
	if _log_empty_card == null:
		_log_empty_card = PanelContainer.new()
		_log_empty_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 12, CARD_BAMBOO_TINT))
		_logs_vbox.add_child(_log_empty_card)
		_log_empty_lbl = Label.new()
		_log_empty_lbl.text = "尚無自動航線執行日誌"
		_log_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_log_empty_lbl.add_theme_font_size_override("font_size", 12)
		_log_empty_lbl.add_theme_color_override("font_color", INK_SUB)
		_log_empty_card.add_child(_log_empty_lbl)

	if logs.is_empty():
		_log_empty_card.visible = true
		for pr_v in _log_rows_pool:
			((pr_v as Dictionary)["panel"] as PanelContainer).visible = false
	else:
		_log_empty_card.visible = false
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
			lbl2.text = _sanitize_copy(String(entry.get("summary_text", "")))
			var delta_r: int = int(entry.get("cash_delta_raw", 0))
			if delta_r > 0:
				lbl2.add_theme_color_override("font_color", INK_PROFIT)
			elif delta_r < 0:
				lbl2.add_theme_color_override("font_color", INK_LOSS)
			else:
				lbl2.add_theme_color_override("font_color", INK_DARK)


func _render_template_selectors(data: Dictionary) -> void:
	var prev_a: String = _selected_opt_meta(_opt_tpl_port_a)
	var prev_b: String = _selected_opt_meta(_opt_tpl_port_b)
	var prev_gab: String = _selected_opt_meta(_opt_tpl_good_ab)
	var prev_gba: String = _selected_opt_meta(_opt_tpl_good_ba)

	var ports: Array = data.get("port_options", []) as Array
	var def_pa: String = String(data.get("default_port_id", "hongkong"))
	var def_pb: String = "yuegang" if def_pa != "yuegang" else "ningbo"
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

	var total_acts: int = 0
	for st_cnt_v in _draft_stops:
		total_acts += ((st_cnt_v as Dictionary).get("actions", []) as Array).size()
	if _sum_stops_lbl != null:
		_sum_stops_lbl.text = "%d 港" % _draft_stops.size()
	if _sum_acts_lbl != null:
		_sum_acts_lbl.text = "%d 條" % total_acts
	if _sum_repair_lbl != null:
		_sum_repair_lbl.text = ("≤ %d%% 修至 %d%%" % [_draft_thr_pct, _draft_tgt_pct]) if _draft_auto_repair_enabled else "未啟用"

	if _draft_stops.is_empty():
		var empty_p := PanelContainer.new()
		empty_p.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(18, 18, CARD_BAMBOO_TINT))
		_stops_vbox.add_child(empty_p)
		var emp_vb := VBoxContainer.new()
		emp_vb.add_theme_constant_override("separation", 12)
		empty_p.add_child(emp_vb)
		var emp_title := Label.new()
		emp_title.text = "尚未配置自動循環航線"
		emp_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		emp_title.add_theme_font_override("font", _tb.bold_font())
		emp_title.add_theme_font_size_override("font_size", 16)
		emp_title.add_theme_color_override("font_color", INK_DARK)
		emp_vb.add_child(emp_title)
		var empty_lbl := Label.new()
		empty_lbl.text = "可使用上方「套用範本」建立雙港往復線，或點擊「新增停靠港」逐站編排。"
		empty_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty_lbl.add_theme_font_size_override("font_size", 13)
		empty_lbl.add_theme_color_override("font_color", INK_SUB)
		emp_vb.add_child(empty_lbl)
		var guide_hb := HBoxContainer.new()
		guide_hb.add_theme_constant_override("separation", 10)
		emp_vb.add_child(guide_hb)
		for g_item in [
			["雙港往復範本", "選定起迄兩港與去回貨物，一鍵生成循環航段"],
			["逐站買賣限價", "每站可設多筆買賣裝卸指令，留空即按市價"],
			["進港自動修船", "船體低於門檻時於靠港自動進塢檢修"],
		]:
			var gc := PanelContainer.new()
			gc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			gc.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
			guide_hb.add_child(gc)
			var gvb := VBoxContainer.new()
			gvb.add_theme_constant_override("separation", 3)
			gc.add_child(gvb)
			var gt := Label.new()
			gt.text = String(g_item[0])
			gt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			gt.add_theme_font_override("font", _tb.bold_font())
			gt.add_theme_font_size_override("font_size", 13)
			gt.add_theme_color_override("font_color", INK_DARK)
			gvb.add_child(gt)
			var gd := Label.new()
			gd.text = String(g_item[1])
			gd.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			gd.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			gd.add_theme_font_size_override("font_size", 12)
			gd.add_theme_color_override("font_color", INK_SUB)
			gvb.add_child(gd)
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
		stop_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
		_stops_vbox.add_child(stop_card)

		var svb := VBoxContainer.new()
		svb.add_theme_constant_override("separation", 6)
		stop_card.add_child(svb)

		var hdr_row := HBoxContainer.new()
		hdr_row.add_theme_constant_override("separation", 8)
		svb.add_child(hdr_row)

		var idx_lbl := Label.new()
		idx_lbl.text = "第 %d 站" % (s_idx + 1)
		idx_lbl.custom_minimum_size = Vector2(56.0, 0.0)
		idx_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		idx_lbl.add_theme_font_size_override("font_size", 14)
		idx_lbl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_bold_numeric_font(idx_lbl)
		hdr_row.add_child(idx_lbl)

		var opt_port := OptionButton.new()
		opt_port.name = "OptStopPort_%d" % s_idx
		opt_port.custom_minimum_size = Vector2(158.0, 32.0)
		opt_port.add_theme_font_size_override("font_size", 14)
		_tb.apply_numeric_font(opt_port)
		var p_entries: Array = []
		for po_v in port_opts:
			var po: Dictionary = po_v as Dictionary
			p_entries.append({
				"meta": String(po["city_id"]),
				"label": "%s（%s）" % [String(po["name_zh"]), String(po["depth_short"])],
				"disabled": false,
			})
		ThemeBuilder.sync_option_button_items(opt_port, p_entries, pid, "")
		var cap_si: int = s_idx
		opt_port.item_selected.connect(func(item_i: int) -> void: _on_stop_port_selected(cap_si, opt_port, item_i))
		hdr_row.add_child(opt_port)

		if has_wh:
			var wh_seal := UISealBadge.new()
			wh_seal.setup(_assets, _tb, "有棧", 34)
			hdr_row.add_child(wh_seal)
		if light_warn:
			var lt_seal := UISealBadge.new()
			lt_seal.setup(_assets, _tb, "駁運", 34)
			hdr_row.add_child(lt_seal)

		var sp := Control.new()
		sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hdr_row.add_child(sp)

		var btn_up := _make_stop_btn("BtnStopUp_%d" % s_idx, "上移", 56.0, false, false, func() -> void: move_stop(cap_si, -1))
		btn_up.disabled = (s_idx == 0)
		hdr_row.add_child(btn_up)

		var btn_dn := _make_stop_btn("BtnStopDown_%d" % s_idx, "下移", 56.0, false, false, func() -> void: move_stop(cap_si, 1))
		btn_dn.disabled = (s_idx == n_stops - 1)
		hdr_row.add_child(btn_dn)

		hdr_row.add_child(_make_stop_btn("BtnAddStopAction_%d" % s_idx, "新增指令", 84.0, false, false, func() -> void: add_action(cap_si)))
		hdr_row.add_child(_make_stop_btn("BtnDeleteStop_%d" % s_idx, "刪除站", 72.0, false, true, func() -> void: delete_stop(cap_si)))

		var spec_lbl := Label.new()
		spec_lbl.name = "AutoRouteStopSpec_%d" % s_idx
		spec_lbl.text = "本港特產：%s" % String(port_meta.get("specialty_names_text", "—"))
		spec_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		spec_lbl.add_theme_font_size_override("font_size", 12)
		spec_lbl.add_theme_color_override("font_color", INK_SUB)
		svb.add_child(spec_lbl)

		var acts: Array = st.get("actions", []) as Array
		if acts.is_empty():
			var no_act_lbl := Label.new()
			no_act_lbl.text = "此站無買賣裝卸指令（僅停靠與依設定檢修）"
			no_act_lbl.add_theme_font_size_override("font_size", 12)
			no_act_lbl.add_theme_color_override("font_color", INK_SUB)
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
			a_num.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			a_num.add_theme_font_size_override("font_size", 12)
			a_num.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(a_num)
			a_row.add_child(a_num)

			var opt_atype := OptionButton.new()
			opt_atype.name = "OptActionType_%d_%d" % [s_idx, a_idx]
			opt_atype.custom_minimum_size = Vector2(118.0, 30.0)
			opt_atype.add_theme_font_size_override("font_size", 14)
			var cur_at: String = String(act.get("action_type", AutoRoute.ACTION_BUY_FROM_MARKET))
			var at_entries: Array = []
			for ao_v in act_opts:
				var ao: Dictionary = ao_v as Dictionary
				at_entries.append({"meta": String(ao["action_type"]), "label": String(ao["label"]), "disabled": false})
			ThemeBuilder.sync_option_button_items(opt_atype, at_entries, cur_at, "")
			var cap_ai: int = a_idx
			opt_atype.item_selected.connect(func(item_i: int) -> void: _on_action_type_selected(cap_si, cap_ai, opt_atype, item_i))
			a_row.add_child(opt_atype)

			var opt_good := OptionButton.new()
			opt_good.name = "OptActionGood_%d_%d" % [s_idx, a_idx]
			opt_good.custom_minimum_size = Vector2(114.0, 30.0)
			opt_good.add_theme_font_size_override("font_size", 14)
			var cur_gid: String = String(act.get("good_id", ""))
			var g_entries: Array = []
			for go_v in good_opts:
				var go: Dictionary = go_v as Dictionary
				g_entries.append({"meta": String(go["good_id"]), "label": String(go["name_zh"]), "disabled": false})
			ThemeBuilder.sync_option_button_items(opt_good, g_entries, cur_gid, "")
			opt_good.item_selected.connect(func(item_i: int) -> void: _on_action_good_selected(cap_si, cap_ai, opt_good, item_i))
			a_row.add_child(opt_good)

			var is_unlim: bool = bool(act.get("unlimited_qty", true))
			var chk_unlim := CheckBox.new()
			chk_unlim.name = "ChkActionUnlimited_%d_%d" % [s_idx, a_idx]
			chk_unlim.text = "不限"
			chk_unlim.button_pressed = is_unlim
			chk_unlim.add_theme_font_size_override("font_size", 14)
			a_row.add_child(chk_unlim)

			var edit_qty := LineEdit.new()
			edit_qty.name = "EditActionQty_%d_%d" % [s_idx, a_idx]
			edit_qty.custom_minimum_size = Vector2(72.0, 30.0)
			edit_qty.max_length = QTY_INPUT_MAX_CHARS
			edit_qty.alignment = HORIZONTAL_ALIGNMENT_RIGHT
			edit_qty.placeholder_text = "件數"
			var q_u: int = int(act.get("qty_units", DEFAULT_STOP_ACTION_QTY_UNITS))
			edit_qty.text = "" if is_unlim else str(maxi(1, q_u))
			edit_qty.editable = not is_unlim
			edit_qty.add_theme_font_size_override("font_size", 14)
			_tb.apply_numeric_font(edit_qty)
			edit_qty.text_changed.connect(func(new_t: String) -> void: _on_action_qty_changed(cap_si, cap_ai, new_t))
			a_row.add_child(edit_qty)

			chk_unlim.toggled.connect(func(pressed_v: bool) -> void:
				_on_action_unlimited_toggled(cap_si, cap_ai, pressed_v, edit_qty)
			)

			var uses_px: bool = (cur_at == AutoRoute.ACTION_BUY_FROM_MARKET or cur_at == AutoRoute.ACTION_SELL_TO_MARKET)
			var px_lbl := Label.new()
			px_lbl.text = "上限" if cur_at == AutoRoute.ACTION_BUY_FROM_MARKET else ("底價" if cur_at == AutoRoute.ACTION_SELL_TO_MARKET else "免稅")
			px_lbl.custom_minimum_size = Vector2(32.0, 0.0)
			px_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			px_lbl.add_theme_font_size_override("font_size", 12)
			px_lbl.add_theme_color_override("font_color", INK_SUB)
			a_row.add_child(px_lbl)

			var edit_px := LineEdit.new()
			edit_px.name = "EditActionPrice_%d_%d" % [s_idx, a_idx]
			edit_px.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			edit_px.custom_minimum_size = Vector2(88.0, 30.0)
			edit_px.max_length = PRICE_INPUT_MAX_CHARS
			edit_px.alignment = HORIZONTAL_ALIGNMENT_RIGHT
			edit_px.editable = uses_px
			edit_px.placeholder_text = "不限價" if uses_px else "—"
			var raw_px_txt: String = String(act.get("price_limit_text", "")) if uses_px else ""
			edit_px.text = _format_price_limit_display_2dp(raw_px_txt) if uses_px else ""
			edit_px.add_theme_font_size_override("font_size", 14)
			_tb.apply_numeric_font(edit_px)
			edit_px.text_changed.connect(func(new_t: String) -> void: _on_action_price_changed(cap_si, cap_ai, new_t))
			edit_px.focus_exited.connect(func() -> void: _on_action_price_commit_2dp(cap_si, cap_ai, edit_px))
			edit_px.text_submitted.connect(func(_new_t: String) -> void: _on_action_price_commit_2dp(cap_si, cap_ai, edit_px))
			a_row.add_child(edit_px)

			a_row.add_child(_make_stop_btn("BtnRemoveAction_%d_%d" % [s_idx, a_idx], "移除", 58.0, false, false, func() -> void: remove_action(cap_si, cap_ai)))

	_update_toggle_clear_buttons()


func _make_stop_btn(node_name: String, txt: String, min_w: float, is_primary: bool, is_danger: bool, on_press: Callable) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = txt
	btn.custom_minimum_size = Vector2(min_w, 30.0)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.add_theme_font_size_override("font_size", 14)
	if is_danger:
		_tb.style_compact_danger_button(btn, [6, 2])
	elif is_primary:
		_tb.style_compact_primary_button(btn, [6, 2])
	else:
		_tb.style_compact_secondary_button(btn, [6, 2])
	UIMotion.attach_button_feedback(btn)
	btn.pressed.connect(on_press)
	return btn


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


func _format_price_limit_display_2dp(raw_txt: String) -> String:
	var s: String = raw_txt.strip_edges()
	if s.is_empty():
		return ""
	var dot_idx: int = s.find(".")
	if dot_idx >= 0:
		if s.find(".", dot_idx + 1) >= 0:
			return s
		var ip: String = s.substr(0, dot_idx)
		var fp: String = s.substr(dot_idx + 1)
		if ip.is_empty():
			ip = "0"
		if not ip.is_valid_int() or not (fp.is_empty() or fp.is_valid_int()):
			return s
		if int(ip) < 0:
			return s
		if fp.length() == 0:
			return "%s.00" % ip
		if fp.length() == 1:
			return "%s.%s0" % [ip, fp]
		return "%s.%s" % [ip, fp]
	if not s.is_valid_int() or int(s) < 0:
		return s
	return "%s.00" % s


func _on_action_price_commit_2dp(stop_idx: int, action_idx: int, edit_px: LineEdit) -> void:
	if _syncing_controls or edit_px == null or not edit_px.editable:
		return
	var fmt_txt: String = _format_price_limit_display_2dp(edit_px.text)
	if edit_px.text != fmt_txt:
		_syncing_controls = true
		edit_px.text = fmt_txt
		_syncing_controls = false
	if stop_idx >= 0 and stop_idx < _draft_stops.size():
		var acts: Array = (_draft_stops[stop_idx] as Dictionary).get("actions", []) as Array
		if action_idx >= 0 and action_idx < acts.size():
			(acts[action_idx] as Dictionary)["price_limit_text"] = fmt_txt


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


func _sanitize_copy(raw: String) -> String:
	return raw.replace(" ｜ ", " · ").replace(" | ", " · ").replace("• ", "").replace("•", "").replace("就緒", "完備").replace("缺貨", "緊俏")


func _set_status(msg: String, is_err: bool) -> void:
	if _status_lbl == null:
		return
	var cleaned: String = _sanitize_copy(msg)
	_status_lbl.text = cleaned
	_status_lbl.visible = not cleaned.is_empty()
	_status_lbl.add_theme_color_override("font_color", INK_LOSS if is_err else INK_SUB)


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
