extends Control
## G9D Stage 4「自動循環航線」左三右七・雙分頁低點擊決策工作台（x=40, y=80, w=1480, h=960）。
## 嚴格遵循 G8D 六大器物契約：
##   1. UI_Panel_Drawer_Main 外殼＋UIPlaqueHeader＋素底 UIPaperGridFrame（絕不使用紅格方格紙）＋UITabBar；
##   2. 所有 ScrollContainer 右側預留 16px 獨立 Scroll Gutter；
##   3. UIPhysicalBar（耐久／貨艙）、UISealBadge（琥珀「駁」字印）、UIBeadGauge（僅限一級即時市場參照）、UIIncomeStatement（本航線累計損益）；
##   4. 保留全部既有公開方法相容性，並嚴守 M7-3 物件池原地更新與 LineEdit 聚焦防搶鍵保護。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal fleet_selection_sync_requested(fleet_id: String)
signal unload_non_route_cargo_requested(fleet_id: String, port_id: String)
signal sell_non_route_cargo_requested(fleet_id: String, port_id: String)

const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")
const UIIncomeStatement = preload("res://ui/components/ui_income_statement.gd")
const AutoRouteMapCanvas = preload("res://ui/world_map/auto_route_map_canvas.gd")

const DEFAULT_MODAL_X: int = 40
const DEFAULT_MODAL_Y: int = 80
const DEFAULT_MODAL_W: int = 1480
const DEFAULT_MODAL_H: int = 960
const FRAME_MARGIN_PX: int = 36
const LEFT_COL_WIDTH_PX: float = 446.0
const SCROLL_GUTTER_PX: int = 16
const SPEC_ICON_PX: int = 20
const SPEC_ICON_POOL_INIT: int = 8
const DEFAULT_STOP_ACTION_QTY_UNITS: int = 20
const MAX_ACTION_QTY_UNITS: int = 99999
const ROUTE_NAME_MAX_CHARS: int = 24
const QTY_INPUT_MAX_CHARS: int = 6
const PRICE_INPUT_MAX_CHARS: int = 14

const TAB_MAP: int = 0
const TAB_SCHEDULE: int = 1
const TAB_LOGISTICS: int = 2

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_AMBER := Color("#8A5418")
const INK_WARN_DARK := Color("#4A2B09")
const INK_BRONZE := Color("#6E5229")
const INK_DANGER := Color("#9A2B22")


class ActionStampGlyph extends Control:
	var _ch: String = "買"
	var _col: Color = Color("#26593C")
	var _font: Font = null

	func setup(ch: String, col: Color, p_font: Font) -> void:
		_ch = ch
		_col = col
		_font = p_font
		custom_minimum_size = Vector2(24.0, 24.0)
		size_flags_vertical = Control.SIZE_SHRINK_CENTER
		mouse_filter = Control.MOUSE_FILTER_PASS
		add_to_group("ui_decorative")

	func _draw() -> void:
		var r := Rect2(Vector2(0.5, 0.5), Vector2(size.x - 1.0, size.y - 1.0))
		draw_rect(r, Color(0.95, 0.92, 0.85, 0.90), true)
		draw_rect(r, _col, false, 1.3)
		if _font != null:
			var fsz: int = 13
			var ts: Vector2 = _font.get_string_size(_ch, HORIZONTAL_ALIGNMENT_CENTER, -1, fsz)
			var pos := Vector2((size.x - ts.x) * 0.5, size.y * 0.5 + fsz * 0.36)
			draw_string(_font, pos, _ch, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz, _col)
const CARD_BAMBOO_TINT := Color(0.95, 0.93, 0.89, 1.0)
const CARD_SELECTED_TINT := Color(0.88, 0.80, 0.65, 1.0)
const CARD_ZONE_TINT := Color(0.93, 0.90, 0.84, 1.0)
const AMBER_WARN_BG_TINT := Color(1.03, 0.92, 0.72, 1.0)

const REPAIR_THR_OPTS: Array = [50, 60, 65, 70, 80, 90]
const REPAIR_TGT_OPTS: Array = [80, 90, 95, 100]

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _fleet_id: String = ""
var _last_data: Dictionary = {}
var _dirty: bool = false
var _syncing_controls: bool = false
var _active_tab: int = TAB_MAP
var _selected_stop_idx: int = 0
var _template_panel_open: bool = false

var _draft_route_name: String = ""
var _draft_enabled: bool = false
var _draft_auto_repair_enabled: bool = true
var _draft_thr_pct: int = 70
var _draft_tgt_pct: int = 100
var _draft_crew_refill_mode: String = AutoRoute.CREW_REFILL_MIN
var _draft_auto_refill_armory: bool = false
var _draft_armory_max_price_text: String = "90.00"
var _draft_cash_floor_text: String = "0.00"
var _draft_auto_pause_empty: bool = false
var _draft_empty_threshold: int = 2
var _draft_stalled_stop_loss_thr: int = 0
var _draft_stalled_action: String = AutoRoute.DEFAULT_STALLED_ACTION
var _draft_combat_doctrine: String = AutoRoute.DEFAULT_COMBAT_DOCTRINE
var _draft_smart_hold_reserve: bool = true
var _draft_stops: Array = []

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _opt_fleet: OptionButton = null
var _btn_close: Button = null

# 左欄
var _hull_bar: UIPhysicalBar = null
var _cargo_bar: UIPhysicalBar = null
var _fleet_metrics_lbl: Label = null
var _edit_route_name: LineEdit = null
var _btn_smart_hold: Button = null
var _lbl_smart_hold_desc: Label = null
var _stops_chain_vbox: VBoxContainer = null
var _stop_chain_pool: Array = []
var _opt_add_port: OptionButton = null
var _btn_add_stop: Button = null
var _btn_clear: Button = null
var _lbl_loop_days: Label = null
var _lbl_loop_wages: Label = null
var _lbl_loop_lighterage: Label = null
var _lbl_loop_avg_net: Label = null
var _lbl_lighterage_warn: Label = null
var _btn_templates: Button = null
var _btn_save: Button = null
var _btn_toggle: Button = null
var _template_box: PanelContainer = null
var _edit_tpl_name: LineEdit = null
var _opt_tpl_pick: OptionButton = null
var _btn_tpl_save: Button = null
var _btn_tpl_apply: Button = null
var _btn_tpl_shuttle: Button = null

# 右欄三分頁
var _tab_bar: UITabBar = null
var _tab_pages_host: Control = null
var _page_map: VBoxContainer = null
var _page_schedule: VBoxContainer = null
var _page_logistics: VBoxContainer = null

# 分頁一：航圖選線
var _map_canvas: AutoRouteMapCanvas = null
var _lbl_map_summary_days: Label = null
var _lbl_map_summary_wages: Label = null
var _lbl_map_selected_stop: Label = null
var _map_sel_spec_row: HBoxContainer = null
var _map_sel_spec_icons: Array = []
var _map_sel_spec_none_lbl: Label = null
var _btn_map_edit_stop: Button = null
var _btn_map_move_up: Button = null
var _btn_map_move_dn: Button = null
var _btn_map_remove_stop: Button = null

# 分頁二：靠港裝卸排程
var _lbl_stop_title: Label = null
var _lbl_stop_meta: Label = null
var _chips_quick_row: HBoxContainer = null
var _chips_incoming_row: HFlowContainer = null
var _chips_specialty_row: HFlowContainer = null
var _quick_chip_buttons: Array = []
var _last_quick_chip_key: String = ""
var _btn_quick_sell_non_spec: Button = null
var _btn_quick_buy_spec: Button = null
var _lbl_quick_buy_feedback: Label = null
var _opt_other_good: OptionButton = null
var _btn_other_good_add: Button = null
var _upper_zone_vbox: VBoxContainer = null
var _lower_zone_vbox: VBoxContainer = null
var _lbl_cargo_est: Label = null
var _lbl_cargo_warn: Label = null
var _btn_add_unload: Button = null
var _btn_add_sell: Button = null
var _btn_add_load: Button = null
var _btn_add_buy: Button = null
var _ballast_warn_bar: PanelContainer = null
var _lbl_ballast_warn: Label = null
var _btn_fill_unsold_sell: Button = null
var _btn_unload_ballast: Button = null
var _btn_sell_ballast: Button = null
var _btn_pause_manual: Button = null
var _chain_scroll: ScrollContainer = null
var _schedule_scroll: ScrollContainer = null

# 分頁三：後勤整備與巡航日誌
var _chk_auto_repair: CheckBox = null
var _opt_repair_thr: OptionButton = null
var _opt_repair_tgt: OptionButton = null
var _opt_crew_refill: OptionButton = null
var _chk_auto_armory: CheckBox = null
var _edit_armory_px: LineEdit = null
var _edit_cash_floor: LineEdit = null
var _opt_doctrine: OptionButton = null
var _chk_empty_pause: CheckBox = null
var _opt_stalled_thr: OptionButton = null
var _opt_stalled_action: OptionButton = null
var _logs_vbox: VBoxContainer = null
var _log_empty_box: VBoxContainer = null
var _log_empty_lbl: Label = null
var _log_rows_pool: Array = []
var _income_stmt: UIIncomeStatement = null
var _btn_reset_pnl: Button = null
var _status_lbl: Label = null
var _error_banner: PanelContainer = null
var _error_banner_lbl: Label = null
var _btn_dismiss_error_banner: Button = null
var _current_error_sig: String = ""
var _dismissed_error_sig: String = ""
var _unsaved_overlay: Control = null
var _unsaved_backdrop: ColorRect = null
var _unsaved_frame: PanelContainer = null
var _base_frame_rect: Rect2 = Rect2(40.0, 12.0, 1480.0, 960.0)
var _viewport_bound: Viewport = null
var _last_schedule_key: String = ""
var _last_incoming_chip_key: String = ""
var _last_specialty_chip_key: String = ""
var _incoming_chip_buttons: Array = []
var _specialty_chip_buttons: Dictionary = {}
var _zone_min_hold_gen: int = 0
var _quote_ref_bindings: Array = []
var _est_bindings: Array = []


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE:
		var vp: Viewport = get_viewport()
		if vp != null and vp != _viewport_bound:
			if _viewport_bound != null and is_instance_valid(_viewport_bound) and _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
				_viewport_bound.size_changed.disconnect(_apply_viewport_clamp)
			_viewport_bound = vp
			if not _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
				_viewport_bound.size_changed.connect(_apply_viewport_clamp)
		if _frame_panel != null:
			_apply_viewport_clamp()
	elif what == NOTIFICATION_EXIT_TREE:
		if _viewport_bound != null and is_instance_valid(_viewport_bound) and _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
			_viewport_bound.size_changed.disconnect(_apply_viewport_clamp)
		_viewport_bound = null
	elif what == NOTIFICATION_RESIZED and _frame_panel != null:
		_apply_viewport_clamp()


func _effective_viewport_size() -> Vector2:
	if is_inside_tree():
		var vp_sz: Vector2 = get_viewport_rect().size
		if vp_sz.x > 1.0 and vp_sz.y > 1.0:
			var p_ctrl: Control = get_parent() as Control
			if p_ctrl != null and p_ctrl.size.x > 1.0 and p_ctrl.size.y > 1.0:
				return Vector2(minf(vp_sz.x, p_ctrl.size.x), minf(vp_sz.y, p_ctrl.size.y))
			return vp_sz
	if size.x > 1.0 and size.y > 1.0:
		return size
	return Vector2(1280.0, 720.0)


var _clamping_frame: bool = false


func _apply_viewport_clamp() -> void:
	if _frame_panel == null or _clamping_frame:
		return
	_clamping_frame = true
	var vp_sz: Vector2 = _effective_viewport_size()
	var avail_w: float = maxf(640.0, vp_sz.x - 32.0)
	var avail_h: float = maxf(420.0, vp_sz.y - 16.0)
	var target_w: float = minf(_base_frame_rect.size.x, avail_w)
	var target_h: float = minf(_base_frame_rect.size.y, avail_h)
	var tx: float = _base_frame_rect.position.x
	var ty: float = _base_frame_rect.position.y
	if tx + target_w > vp_sz.x - 16.0:
		tx = maxf(16.0, floorf((vp_sz.x - target_w) * 0.5))
	else:
		tx = maxf(16.0, tx)
	if ty + target_h > vp_sz.y - 8.0:
		ty = maxf(4.0, floorf((vp_sz.y - target_h) * 0.5))
	else:
		ty = maxf(4.0, ty)
	var target_sz := Vector2(target_w, target_h)
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.custom_minimum_size = target_sz
	if _frame_panel.size != target_sz:
		_frame_panel.reset_size()
	_frame_panel.offset_left = tx
	_frame_panel.offset_top = ty
	_frame_panel.offset_right = tx + target_w
	_frame_panel.offset_bottom = ty + target_h
	_frame_panel.size = target_sz
	_frame_panel.pivot_offset = target_sz * 0.5
	_clamping_frame = false


func _on_frame_panel_resized() -> void:
	if _clamping_frame or _frame_panel == null or not is_instance_valid(_frame_panel):
		return
	var target_sz: Vector2 = _frame_panel.custom_minimum_size
	if target_sz.x > 1.0 and target_sz.y > 1.0:
		if _frame_panel.size.x > target_sz.x + 0.5 or _frame_panel.size.y > target_sz.y + 0.5:
			call_deferred("_apply_viewport_clamp")


static func _clean_sep(raw: String) -> String:
	return raw.replace(" ／ ", "、").replace("／", "、").replace(" / ", "、").replace("/", "、").replace(" ｜ ", "　").replace("｜", "　").replace(" | ", "　").replace("|", "　").replace(" · ", "　").replace("• ", "").replace("•", "")


static func _make_empty_pad_style(h: int = 4, v: int = 4) -> StyleBoxEmpty:
	var sb := StyleBoxEmpty.new()
	sb.content_margin_left = float(h)
	sb.content_margin_right = float(h)
	sb.content_margin_top = float(v)
	sb.content_margin_bottom = float(v)
	return sb


func _make_gutter_scroll(parent: Control, inner_name: String, expand_v: bool = true) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if expand_v:
		sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	parent.add_child(sc)

	var mc := MarginContainer.new()
	mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mc.add_theme_constant_override("margin_right", SCROLL_GUTTER_PX)
	mc.add_theme_constant_override("margin_top", 2)
	mc.add_theme_constant_override("margin_bottom", 4)
	mc.add_theme_constant_override("margin_left", 2)
	sc.add_child(mc)

	var vb := VBoxContainer.new()
	vb.name = inner_name
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 6)
	mc.add_child(vb)
	return vb


func _make_label(txt: String, fs: int, col: Color, bold: bool = false) -> Label:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_size_override("font_size", fs)
	l.add_theme_color_override("font_color", col)
	if bold:
		_tb.apply_bold_numeric_font(l)
	else:
		_tb.apply_numeric_font(l)
	return l


func _make_btn(node_name: String, txt: String, min_w: float, min_h: float, is_primary: bool, on_press: Callable) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = txt
	b.custom_minimum_size = Vector2(min_w, min_h)
	b.add_theme_font_size_override("font_size", 14)
	if is_primary:
		_tb.style_primary_button(b)
	else:
		_tb.style_secondary_button(b)
	UIMotion.attach_button_feedback(b)
	b.pressed.connect(on_press)
	return b


func _make_icon_rect(asset_key: String, px: float) -> TextureRect:
	var tr := TextureRect.new()
	tr.custom_minimum_size = Vector2(px, px)
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.add_to_group("ui_decorative")
	if _assets != null:
		tr.texture = _assets.get_texture(asset_key)
	return tr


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
	_base_frame_rect = Rect2(fx, fy, fw, fh)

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
	_frame_panel.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	add_child(_frame_panel)
	_frame_panel.resized.connect(_on_frame_panel_resized)
	_apply_viewport_clamp()

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "AutoRouteRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "自動循環航線", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "AutoRouteModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseAutoRouteModal"
		_btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	var hdr_row: HBoxContainer = _plaque.get_header_row()
	var ar_tex: Texture2D = _assets.get_scaled_icon_texture("UI_Icon_Permit_AutoRoute", 20) if _assets != null else null
	if ar_tex != null:
		var ar_icon := TextureRect.new()
		ar_icon.name = "AutoRoutePermitIcon"
		ar_icon.texture = ar_tex
		ar_icon.custom_minimum_size = Vector2(20.0, 20.0)
		ar_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ar_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ar_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ar_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ar_icon.add_to_group("ui_decorative")
		hdr_row.add_child(ar_icon)
		hdr_row.move_child(ar_icon, 0)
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

	_btn_pause_manual = _make_btn(
		"BtnPauseRouteToManual",
		"暫停航線轉手動",
		126.0, 30.0, false,
		_on_pause_to_manual_pressed
	)
	_btn_pause_manual.visible = false
	_btn_pause_manual.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_pause_manual.add_theme_font_size_override("font_size", 14)
	_btn_pause_manual.tooltip_text = "暫停自動循環巡航，改由玩家手動派船調度"
	hdr_row.add_child(_btn_pause_manual)
	if _btn_close != null:
		hdr_row.move_child(_btn_pause_manual, _btn_close.get_index())

	var edit_ar_ren := LineEdit.new()
	edit_ar_ren.name = "EditAutoRouteRenameFleet"
	edit_ar_ren.visible = false
	edit_ar_ren.max_length = GameSession.FLEET_CUSTOM_NAME_MAX_CHARS
	edit_ar_ren.custom_minimum_size = Vector2(140.0, 30.0)
	edit_ar_ren.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	edit_ar_ren.add_theme_font_size_override("font_size", 14)
	edit_ar_ren.add_theme_stylebox_override("normal", _tb.make_recessed_card_stylebox(6, 3))
	edit_ar_ren.add_theme_stylebox_override("focus", _tb.make_recessed_card_stylebox(6, 3))
	edit_ar_ren.add_theme_color_override("font_color", INK_DARK)
	hdr_row.add_child(edit_ar_ren)
	if _btn_close != null:
		hdr_row.move_child(edit_ar_ren, _btn_close.get_index())

	var btn_ar_ren := Button.new()
	btn_ar_ren.name = "BtnAutoRouteRenameFleet"
	btn_ar_ren.text = "題名"
	btn_ar_ren.tooltip_text = "為當前船隊自訂名稱（上限 10 字，留空可恢復預設番號）"
	btn_ar_ren.custom_minimum_size = Vector2(52.0, 30.0)
	btn_ar_ren.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_ar_ren.focus_mode = Control.FOCUS_NONE
	btn_ar_ren.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_ar_ren, [6, 2])
	UIMotion.attach_button_feedback(btn_ar_ren)
	hdr_row.add_child(btn_ar_ren)
	if _btn_close != null:
		hdr_row.move_child(btn_ar_ren, _btn_close.get_index())

	var commit_ar_ren: Callable = func() -> void:
		if not edit_ar_ren.visible or _session == null or _fleet_id.is_empty():
			return
		var new_raw: String = edit_ar_ren.text
		edit_ar_ren.visible = false
		_opt_fleet.visible = true
		_session.set_fleet_custom_name(_fleet_id, new_raw)
		refresh()
		world_state_mutated.emit("")
	btn_ar_ren.pressed.connect(func() -> void:
		if _session == null or _fleet_id.is_empty():
			return
		var fl = _session.world().fleet_registry().get_fleet(_fleet_id)
		if fl == null:
			return
		_opt_fleet.visible = false
		edit_ar_ren.text = _session.fleet_display_name(fl)
		edit_ar_ren.visible = true
		edit_ar_ren.grab_focus()
		edit_ar_ren.select_all())
	edit_ar_ren.text_submitted.connect(func(_t: String) -> void: commit_ar_ren.call())
	# 延遲至點擊事件結算後才提交重排，避免點擊儲存／關閉等按鈕時被 focus_exited 吞掉首擊
	edit_ar_ren.focus_exited.connect(func() -> void: commit_ar_ren.call_deferred())
	edit_ar_ren.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventKey and (ev as InputEventKey).pressed:
			var kc: Key = (ev as InputEventKey).keycode
			if kc == KEY_ESCAPE:
				edit_ar_ren.visible = false
				_opt_fleet.visible = true
				edit_ar_ren.accept_event()
			elif kc == KEY_QUOTELEFT:
				edit_ar_ren.accept_event())

	var body_split := HBoxContainer.new()
	body_split.name = "AutoRouteSplitBody"
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 14)
	_root_vbox.add_child(body_split)

	_build_left_column(body_split)
	_build_right_column(body_split)

	_status_lbl = _make_label("", 13, INK_SUB)
	_status_lbl.name = "AutoRouteStatusLabel"
	_status_lbl.custom_minimum_size = Vector2(0.0, 22.0)
	_status_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_status_lbl.clip_text = true
	_status_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_status_lbl.visible = true
	_root_vbox.add_child(_status_lbl)

	_build_unsaved_dialog()


func _build_unsaved_dialog() -> void:
	_unsaved_overlay = Control.new()
	_unsaved_overlay.name = "AutoRouteUnsavedOverlay"
	_unsaved_overlay.visible = false
	_unsaved_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_unsaved_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_unsaved_overlay)

	_unsaved_backdrop = ColorRect.new()
	_unsaved_backdrop.name = "AutoRouteUnsavedBackdrop"
	_unsaved_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_unsaved_backdrop.color = UIMotion.BACKDROP_COLOR
	_unsaved_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_unsaved_backdrop.add_to_group("ui_decorative")
	_unsaved_overlay.add_child(_unsaved_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_unsaved_overlay.add_child(center)

	_unsaved_frame = PanelContainer.new()
	_unsaved_frame.name = "AutoRouteUnsavedFrame"
	_unsaved_frame.custom_minimum_size = Vector2(460.0, 220.0)
	_unsaved_frame.mouse_filter = Control.MOUSE_FILTER_STOP
	_unsaved_frame.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	center.add_child(_unsaved_frame)

	var uvb := VBoxContainer.new()
	uvb.add_theme_constant_override("separation", 12)
	_unsaved_frame.add_child(uvb)

	var u_plaque := UIPlaqueHeader.new()
	u_plaque.setup(_assets, _tb, "尚有未儲存變更", "", true, true)
	u_plaque.close_requested.connect(func() -> void: _unsaved_overlay.visible = false)
	if u_plaque.get_close_button() != null:
		u_plaque.get_close_button().tooltip_text = "關閉（Esc 或右鍵）"
	uvb.add_child(u_plaque)

	var u_msg := _make_label("此航線草稿尚有修改未儲存，確定要直接關閉視窗嗎？", 14, INK_DARK)
	u_msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	uvb.add_child(u_msg)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 8)
	uvb.add_child(btn_row)

	var btn_discard := _make_btn("BtnUnsavedDiscard", "捨棄變更", 104.0, 34.0, false, func() -> void:
		_unsaved_overlay.visible = false
		_dirty = false
		close_modal(true))
	btn_row.add_child(btn_discard)

	var btn_cancel := _make_btn("BtnUnsavedCancel", "繼續編輯", 104.0, 34.0, false, func() -> void:
		_unsaved_overlay.visible = false)
	btn_row.add_child(btn_cancel)

	var btn_save_close := _make_btn("BtnUnsavedSave", "儲存並關閉", 128.0, 34.0, true, func() -> void:
		_unsaved_overlay.visible = false
		var r: Dictionary = save_draft(null)
		if bool(r.get("ok", false)):
			close_modal(true))
	btn_save_close.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_row.add_child(btn_save_close)


func _build_left_column(parent: HBoxContainer) -> void:
	var left_col := VBoxContainer.new()
	left_col.name = "AutoRouteLeftColumn"
	left_col.custom_minimum_size = Vector2(LEFT_COL_WIDTH_PX, 0.0)
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.add_theme_constant_override("separation", 8)
	parent.add_child(left_col)

	# 單張素底朱絲宣紙內收斂為清爽三段（以 UIInkDivider 分隔，拆除多層凹陷盒套娃）
	var left_frame := UIPaperGridFrame.new()
	left_frame.name = "AutoRouteLeftPaperFrame"
	left_frame.setup(_assets, _tb, [], false)
	left_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.add_child(left_frame)

	var cvb := VBoxContainer.new()
	cvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cvb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cvb.add_theme_constant_override("separation", 8)
	left_frame.body_container().add_child(cvb)

	# 第 1 段：頂部精簡船隊條（無外層凹陷盒）
	var fleet_vb := VBoxContainer.new()
	fleet_vb.name = "LeftFleetCompactStrip"
	fleet_vb.add_theme_constant_override("separation", 6)
	cvb.add_child(fleet_vb)

	var hull_row := HBoxContainer.new()
	hull_row.add_theme_constant_override("separation", 6)
	var hull_cap := _make_label("船況", 12, INK_SUB, true)
	hull_cap.custom_minimum_size = Vector2(30.0, 0.0)
	hull_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hull_row.add_child(hull_cap)
	_hull_bar = UIPhysicalBar.new()
	_hull_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hull_bar.setup(_assets, _tb, UIPhysicalBar.MODE_HULL, 100, "100%", "船體耐久")
	hull_row.add_child(_hull_bar)
	fleet_vb.add_child(hull_row)

	var cargo_row := HBoxContainer.new()
	cargo_row.add_theme_constant_override("separation", 6)
	var cargo_cap := _make_label("艙容", 12, INK_SUB, true)
	cargo_cap.custom_minimum_size = Vector2(30.0, 0.0)
	cargo_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cargo_row.add_child(cargo_cap)
	_cargo_bar = UIPhysicalBar.new()
	_cargo_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cargo_bar.setup(_assets, _tb, UIPhysicalBar.MODE_CARGO, 0, "0 格", "貨艙載重")
	cargo_row.add_child(_cargo_bar)
	fleet_vb.add_child(cargo_row)
	_fleet_metrics_lbl = _make_label("水手（0） 火炮（0） 震懾（0）", 12, INK_SUB)
	fleet_vb.add_child(_fleet_metrics_lbl)

	var div_top := UIInkDivider.new()
	div_top.setup(_assets, 8, 2)
	cvb.add_child(div_top)

	# 第 2 段：中間環形站點鏈（保留 16px 捲軸軌道與 M7-3 池化）
	var nm_row := HBoxContainer.new()
	nm_row.add_theme_constant_override("separation", 6)
	cvb.add_child(nm_row)
	nm_row.add_child(_make_label("航線名", 13, INK_SUB, true))
	_edit_route_name = LineEdit.new()
	_edit_route_name.name = "EditRouteName"
	_edit_route_name.max_length = ROUTE_NAME_MAX_CHARS
	_edit_route_name.placeholder_text = "輸入航線名稱"
	_edit_route_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_edit_route_name.custom_minimum_size = Vector2(0.0, 30.0)
	_edit_route_name.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_edit_route_name)
	_edit_route_name.text_changed.connect(_on_route_name_changed)
	nm_row.add_child(_edit_route_name)

	_btn_clear = _make_btn("BtnClearStops", "清空站點", 84.0, 30.0, false, clear_route)
	nm_row.add_child(_btn_clear)

	var chain_hdr := HBoxContainer.new()
	chain_hdr.add_theme_constant_override("separation", 6)
	cvb.add_child(chain_hdr)
	chain_hdr.add_child(_make_label("環形停靠站鏈", 14, INK_DARK, true))
	var ch_sp := Control.new()
	ch_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chain_hdr.add_child(ch_sp)
	_btn_smart_hold = Button.new()
	_btn_smart_hold.name = "BtnSmartHoldReserve"
	_btn_smart_hold.text = "智慧留艙：開"
	_btn_smart_hold.custom_minimum_size = Vector2(142.0, 30.0)
	_btn_smart_hold.focus_mode = Control.FOCUS_NONE
	_btn_smart_hold.add_theme_font_size_override("font_size", 14)
	_btn_smart_hold.add_theme_constant_override("outline_size", 0)
	_btn_smart_hold.add_theme_constant_override("h_separation", 4)
	_btn_smart_hold.tooltip_text = "開啟時會預留中途賣貨騰出的空間，優先裝載高毛利貨品"
	UIMotion.attach_button_feedback(_btn_smart_hold)
	UIMotion.set_button_sfx(_btn_smart_hold, "")
	_btn_smart_hold.pressed.connect(_on_toggle_smart_hold_reserve)
	chain_hdr.add_child(_btn_smart_hold)

	_lbl_smart_hold_desc = _make_label("", 13, INK_BRONZE, false)
	_lbl_smart_hold_desc.name = "LblSmartHoldDesc"
	_lbl_smart_hold_desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lbl_smart_hold_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cvb.add_child(_lbl_smart_hold_desc)
	_sync_smart_hold_button_style()

	_stops_chain_vbox = _make_gutter_scroll(cvb, "StopsChainVBox", true)
	if _stops_chain_vbox != null and _stops_chain_vbox.get_parent() != null:
		_chain_scroll = _stops_chain_vbox.get_parent().get_parent() as ScrollContainer

	var map_add_hint := _make_label("點擊海圖港口即可加入航點", 12, INK_SUB)
	map_add_hint.name = "LblStopAddMapHint"
	map_add_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	cvb.add_child(map_add_hint)

	var div_bot := UIInkDivider.new()
	div_bot.setup(_assets, 8, 2)
	cvb.add_child(div_bot)

	# 第 3 段：底部單圈回本雙欄精簡行（無 2×2 凹陷盒）
	var bvb := VBoxContainer.new()
	bvb.name = "LeftLoopBreakevenRow"
	bvb.add_theme_constant_override("separation", 6)
	cvb.add_child(bvb)
	bvb.add_child(_make_label("單圈回本底線", 13, INK_BRONZE, true))

	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 6)
	bvb.add_child(grid)
	_lbl_loop_days = _make_metric_cell(grid, "單圈總耗時", "待排航線")
	_lbl_loop_wages = _make_metric_cell(grid, "單圈水手薪資", "0.00 兩")
	_lbl_loop_lighterage = _make_metric_cell(grid, "單圈駁船規費", "0.00 兩")
	_lbl_loop_avg_net = _make_metric_cell(grid, "近期趟均淨利", "尚無實績")

	_lbl_lighterage_warn = _make_label("", 12, INK_LOSS)
	_lbl_lighterage_warn.name = "LblLighterageWarning"
	_lbl_lighterage_warn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lbl_lighterage_warn.custom_minimum_size = Vector2(320.0, 0.0)
	_lbl_lighterage_warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lbl_lighterage_warn.visible = false
	bvb.add_child(_lbl_lighterage_warn)

	# 內嵌航線範本展開區（點擊「航線範本」切換顯示，去除額外凹陷外盒）
	_template_box = PanelContainer.new()
	_template_box.name = "TemplateDrawerBox"
	_template_box.visible = false
	_template_box.add_theme_stylebox_override("panel", _make_empty_pad_style(2, 4))
	cvb.add_child(_template_box)
	var tvb := VBoxContainer.new()
	tvb.add_theme_constant_override("separation", 6)
	_template_box.add_child(tvb)
	var tpl_div := UIInkDivider.new()
	tpl_div.setup(_assets, 8, 2)
	tvb.add_child(tpl_div)
	_btn_tpl_shuttle = _make_btn("BtnApplyShuttleTemplate", "一鍵套用雙港往返範本", 0.0, 30.0, true, _on_apply_shuttle_template_pressed)
	_btn_tpl_shuttle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_tpl_shuttle.tooltip_text = "快速建立包含買賣動作的雙港往返循環航線，套用後可再微調"
	tvb.add_child(_btn_tpl_shuttle)
	var t_save_row := HBoxContainer.new()
	t_save_row.add_theme_constant_override("separation", 6)
	tvb.add_child(t_save_row)
	_edit_tpl_name = LineEdit.new()
	_edit_tpl_name.placeholder_text = "新範本名稱"
	_edit_tpl_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_edit_tpl_name.custom_minimum_size = Vector2(0.0, 28.0)
	_tb.apply_numeric_font(_edit_tpl_name)
	t_save_row.add_child(_edit_tpl_name)
	_btn_tpl_save = _make_btn("BtnSaveTemplate", "存為範本", 90.0, 28.0, false, _on_save_template_pressed)
	# 防止在 LineEdit 聚焦狀態下單擊主按鈕時 focus_exited 搶先重排吞掉首擊
	if _btn_tpl_save != null:
		_btn_tpl_save.focus_mode = Control.FOCUS_NONE
	t_save_row.add_child(_btn_tpl_save)
	var t_app_row := HBoxContainer.new()
	t_app_row.add_theme_constant_override("separation", 6)
	tvb.add_child(t_app_row)
	_opt_tpl_pick = OptionButton.new()
	_opt_tpl_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_tpl_pick.custom_minimum_size = Vector2(0.0, 28.0)
	_opt_tpl_pick.clip_text = true
	_tb.apply_numeric_font(_opt_tpl_pick)
	t_app_row.add_child(_opt_tpl_pick)
	_btn_tpl_apply = _make_btn("BtnApplyTemplate", "套用覆蓋", 90.0, 28.0, false, _on_apply_template_pressed)
	t_app_row.add_child(_btn_tpl_apply)

	# 底端主控按鈕列
	var foot_row := HBoxContainer.new()
	foot_row.add_theme_constant_override("separation", 8)
	left_col.add_child(foot_row)
	_btn_templates = _make_btn("BtnOpenTemplates", "航線範本", 110.0, 38.0, false, _on_toggle_template_box)
	foot_row.add_child(_btn_templates)
	_btn_save = _make_btn("BtnSaveRoute", "儲存設定", 104.0, 38.0, false, func() -> void: save_draft(null))
	foot_row.add_child(_btn_save)
	_btn_toggle = _make_btn("BtnToggleRoute", "啟用自動巡航", 160.0, 38.0, true, toggle_route_enabled)
	_btn_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	foot_row.add_child(_btn_toggle)


func _make_metric_cell(parent: Node, cap_txt: String, init_val: String) -> Label:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 2)
	parent.add_child(vb)
	vb.add_child(_make_label(cap_txt, 12, INK_SUB))
	var vl := _make_label(init_val, 14, INK_DARK, true)
	vb.add_child(vl)
	return vl


func _build_right_column(parent: HBoxContainer) -> void:
	var right_col := VBoxContainer.new()
	right_col.name = "AutoRouteRightColumn"
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_theme_constant_override("separation", 8)
	parent.add_child(right_col)

	_tab_bar = UITabBar.new()
	_tab_bar.name = "AutoRouteTabBar"
	_tab_bar.setup(_assets, _tb, [
		{"id": "map", "label": "航圖選線"},
		{"id": "schedule", "label": "靠港裝卸排程"},
		{"id": "logistics", "label": "後勤整備與巡航日誌"},
	], TAB_MAP, false)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	right_col.add_child(_tab_bar)

	_error_banner = PanelContainer.new()
	_error_banner.name = "AutoRouteErrorBanner"
	_error_banner.visible = false
	_error_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_banner.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, Color(1.04, 0.86, 0.82, 1.0)))
	right_col.add_child(_error_banner)

	var err_hb := HBoxContainer.new()
	err_hb.add_theme_constant_override("separation", 8)
	_error_banner.add_child(err_hb)
	err_hb.add_child(_make_icon_rect("UI_Icon_Fleet_Damaged", 18.0))
	_error_banner_lbl = _make_label("", 14, INK_LOSS, true)
	_error_banner_lbl.name = "AutoRouteErrorBannerLabel"
	_error_banner_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_banner_lbl.custom_minimum_size = Vector2(0.0, 24.0)
	_error_banner_lbl.clip_text = false
	_error_banner_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	err_hb.add_child(_error_banner_lbl)
	_btn_dismiss_error_banner = _make_btn("BtnDismissErrorBanner", "知道了", 76.0, 28.0, false, _dismiss_error_banner)
	err_hb.add_child(_btn_dismiss_error_banner)

	_tab_pages_host = Control.new()
	_tab_pages_host.name = "AutoRouteTabPagesHost"
	_tab_pages_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_pages_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_child(_tab_pages_host)

	_build_tab_map(_tab_pages_host)
	_build_tab_schedule(_tab_pages_host)
	_build_tab_logistics(_tab_pages_host)


func _build_tab_map(host: Control) -> void:
	_page_map = VBoxContainer.new()
	_page_map.name = "PageMap"
	_page_map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_map.add_theme_constant_override("separation", 8)
	host.add_child(_page_map)

	# 頂部全線即時摘要條
	var sum_card := PanelContainer.new()
	sum_card.name = "MapSummaryStrip"
	sum_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	_page_map.add_child(sum_card)
	var sum_hb := HBoxContainer.new()
	sum_hb.add_theme_constant_override("separation", 16)
	sum_card.add_child(sum_hb)

	_lbl_map_summary_days = _make_label("單圈總航程：待排航線", 14, INK_DARK, true)
	_lbl_map_summary_days.name = "LblMapSummaryDays"
	sum_hb.add_child(_lbl_map_summary_days)
	_lbl_map_summary_wages = _make_label("預計每圈水手日薪：0.00 兩", 14, INK_BRONZE, true)
	_lbl_map_summary_wages.name = "LblMapSummaryWages"
	sum_hb.add_child(_lbl_map_summary_wages)
	var sum_sp := Control.new()
	sum_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sum_hb.add_child(sum_sp)
	var hint_lbl := _make_label("點擊海圖港口即可追加下一站或選中站點", 12, INK_SUB)
	sum_hb.add_child(hint_lbl)

	# 中段互動縮小海圖（素底朱絲框包裹＋右側素雅圖例欄，提升判讀與畫面呼吸感）
	var map_frame := UIPaperGridFrame.new()
	map_frame.name = "AutoRouteMapFrame"
	map_frame.setup(_assets, _tb, [], false)
	map_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_map.add_child(map_frame)

	var map_body_pad := MarginContainer.new()
	map_body_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_body_pad.size_flags_vertical = Control.SIZE_EXPAND_FILL
	map_body_pad.add_theme_constant_override("margin_left", 14)
	map_body_pad.add_theme_constant_override("margin_right", 14)
	map_body_pad.add_theme_constant_override("margin_top", 12)
	map_body_pad.add_theme_constant_override("margin_bottom", 12)
	map_frame.body_container().add_child(map_body_pad)

	var map_split := HBoxContainer.new()
	map_split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	map_split.add_theme_constant_override("separation", 18)
	map_body_pad.add_child(map_split)

	_map_canvas = AutoRouteMapCanvas.new()
	_map_canvas.name = "AutoRouteMapCanvas"
	_map_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_map_canvas.custom_minimum_size = Vector2(360.0, 260.0)
	_map_canvas.setup(_assets, _tb, _session)
	_map_canvas.port_add_requested.connect(func(pid: String) -> void: add_stop(pid))
	_map_canvas.stop_selected_on_map.connect(_on_stop_selected_on_map)
	map_split.add_child(_map_canvas)

	var legend_vb := VBoxContainer.new()
	legend_vb.name = "MapLegendColumn"
	legend_vb.custom_minimum_size = Vector2(210.0, 0.0)
	legend_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	legend_vb.add_theme_constant_override("separation", 12)
	map_split.add_child(legend_vb)

	legend_vb.add_child(_make_label("海圖圖例", 15, INK_BRONZE, true))
	var leg_div := UIInkDivider.new()
	leg_div.setup(_assets, 6, 2)
	legend_vb.add_child(leg_div)
	legend_vb.add_child(_make_label("深水港：大船直靠無加費", 13, INK_DARK))
	legend_vb.add_child(_make_label("淺水港：深吃水需駁船", 13, INK_AMBER))
	legend_vb.add_child(_make_label("綠環港：已設本號商棧", 13, INK_PROFIT))
	legend_vb.add_child(_make_label("圓標序號：循環停靠順序", 13, INK_DARK))

	var op_div := UIInkDivider.new()
	op_div.setup(_assets, 8, 2)
	legend_vb.add_child(op_div)
	legend_vb.add_child(_make_label("操作說明", 14, INK_BRONZE, true))
	var tip1 := _make_label("點選未入線港口，追加為下一站", 12, INK_SUB)
	tip1.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	legend_vb.add_child(tip1)
	var tip2 := _make_label("點選已入線港口，切換裝卸排程", 12, INK_SUB)
	tip2.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	legend_vb.add_child(tip2)

	# 底部選中站點操作條
	var foot_card := PanelContainer.new()
	foot_card.name = "MapSelectedStopBar"
	foot_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_ZONE_TINT))
	_page_map.add_child(foot_card)
	var f_hb := HBoxContainer.new()
	f_hb.add_theme_constant_override("separation", 8)
	foot_card.add_child(f_hb)

	_lbl_map_selected_stop = _make_label("尚未選中站點", 14, INK_DARK, true)
	_lbl_map_selected_stop.name = "LblMapSelectedStop"
	f_hb.add_child(_lbl_map_selected_stop)
	var sel_spec_bundle: Dictionary = _build_spec_icon_row("MapSelectedSpecIconsRow", "LblMapSelectedSpecNone")
	_map_sel_spec_row = sel_spec_bundle["row"] as HBoxContainer
	_map_sel_spec_row.custom_minimum_size = Vector2(0.0, 24.0)
	_map_sel_spec_row.visible = true
	_map_sel_spec_row.modulate = Color(1.0, 1.0, 1.0, 0.0)
	_map_sel_spec_icons = sel_spec_bundle["icons"] as Array
	_map_sel_spec_none_lbl = sel_spec_bundle["none_lbl"] as Label
	f_hb.add_child(_map_sel_spec_row)
	var f_sp := Control.new()
	f_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	f_hb.add_child(f_sp)
	_btn_map_move_up = _make_btn("BtnMapMoveStopUp", "前移", 72.0, 30.0, false, func() -> void: move_stop(_selected_stop_idx, -1))
	f_hb.add_child(_btn_map_move_up)
	_btn_map_move_dn = _make_btn("BtnMapMoveStopDown", "後移", 72.0, 30.0, false, func() -> void: move_stop(_selected_stop_idx, 1))
	f_hb.add_child(_btn_map_move_dn)
	_btn_map_remove_stop = _make_btn("BtnMapRemoveStop", "移除本站", 96.0, 30.0, false, func() -> void: delete_stop(_selected_stop_idx))
	f_hb.add_child(_btn_map_remove_stop)
	_btn_map_edit_stop = _make_btn("BtnMapEditStop", "編輯本站排程", 136.0, 30.0, true, func() -> void: set_active_tab(TAB_SCHEDULE))
	f_hb.add_child(_btn_map_edit_stop)


func _build_tab_schedule(host: Control) -> void:
	_page_schedule = VBoxContainer.new()
	_page_schedule.name = "PageSchedule"
	_page_schedule.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_schedule.add_theme_constant_override("separation", 8)
	_page_schedule.visible = false
	host.add_child(_page_schedule)

	# 單張素底朱絲宣紙主框（頂部停靠站摘要與下方裝卸排程以 UIInkDivider 分隔，消除框中套框）
	var sched_frame := UIPaperGridFrame.new()
	sched_frame.setup(_assets, _tb, [], false)
	sched_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_schedule.add_child(sched_frame)

	var ch_vb := VBoxContainer.new()
	ch_vb.add_theme_constant_override("separation", 6)
	sched_frame.body_container().add_child(ch_vb)

	var st_hdr := HBoxContainer.new()
	st_hdr.add_theme_constant_override("separation", 10)
	ch_vb.add_child(st_hdr)
	_lbl_stop_title = _make_label("請選擇停靠站", 16, INK_DARK, true)
	st_hdr.add_child(_lbl_stop_title)
	_lbl_stop_meta = _make_label("", 12, INK_SUB)
	st_hdr.add_child(_lbl_stop_meta)
	var hdr_sp := Control.new()
	hdr_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	st_hdr.add_child(hdr_sp)
	_btn_quick_sell_non_spec = _make_btn("BtnQuickSellNonSpecialty", "一鍵加入非特產", 148.0, 28.0, false, _on_quick_sell_non_specialty)
	_btn_quick_sell_non_spec.tooltip_text = "將全海圖所有非本站特產之活躍商品一次加入本站自動賣出，自動去重"
	st_hdr.add_child(_btn_quick_sell_non_spec)
	_btn_quick_buy_spec = _make_btn("BtnQuickBuySpecialties", "一鍵買入當地特產", 150.0, 28.0, false, _on_quick_buy_local_specialties)
	_btn_quick_buy_spec.tooltip_text = "將本站所有特產加入自動買入，並為對端站自動配對賣出排程（若有多站）"
	st_hdr.add_child(_btn_quick_buy_spec)

	_lbl_quick_buy_feedback = _make_label("", 12, INK_SUB, false)
	_lbl_quick_buy_feedback.name = "LblQuickBuyFeedback"
	_lbl_quick_buy_feedback.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_lbl_quick_buy_feedback.clip_text = true
	_lbl_quick_buy_feedback.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_lbl_quick_buy_feedback.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lbl_quick_buy_feedback.visible = false
	ch_vb.add_child(_lbl_quick_buy_feedback)

	# 單行「小圖示＋短名」快捷加貨條 ＋ 右側加選貨品
	var quick_strip := HBoxContainer.new()
	quick_strip.name = "QuickAddGoodsStrip"
	quick_strip.add_theme_constant_override("separation", 6)
	ch_vb.add_child(quick_strip)

	var quick_scroll := ScrollContainer.new()
	quick_scroll.name = "QuickAddChipsScroll"
	quick_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	quick_scroll.custom_minimum_size = Vector2(0.0, 32.0)
	quick_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	quick_scroll.clip_contents = true
	quick_strip.add_child(quick_scroll)

	_chips_quick_row = HBoxContainer.new()
	_chips_quick_row.name = "QuickAddChipsRow"
	_chips_quick_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_chips_quick_row.add_theme_constant_override("separation", 6)
	quick_scroll.add_child(_chips_quick_row)

	_opt_other_good = OptionButton.new()
	_opt_other_good.custom_minimum_size = Vector2(108.0, 28.0)
	_opt_other_good.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_opt_other_good.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_other_good)
	quick_strip.add_child(_opt_other_good)
	_btn_other_good_add = _make_btn("BtnAddOtherGood", "加選貨品", 82.0, 28.0, false, _on_add_other_good_buy)
	_btn_other_good_add.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	quick_strip.add_child(_btn_other_good_add)

	_ballast_warn_bar = PanelContainer.new()
	_ballast_warn_bar.name = "BallastWarnBar"
	_ballast_warn_bar.visible = false
	_ballast_warn_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ballast_warn_bar.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, AMBER_WARN_BG_TINT))
	ch_vb.add_child(_ballast_warn_bar)

	var bw_hb := HBoxContainer.new()
	bw_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bw_hb.add_theme_constant_override("separation", 10)
	_ballast_warn_bar.add_child(bw_hb)

	_lbl_ballast_warn = _make_label("", 13, INK_WARN_DARK, true)
	_lbl_ballast_warn.name = "LblBallastWarn"
	_lbl_ballast_warn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lbl_ballast_warn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_lbl_ballast_warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	bw_hb.add_child(_lbl_ballast_warn)

	_btn_fill_unsold_sell = _make_btn(
		"BtnFillUnsoldSell",
		"補齊賣出項",
		112.0, 28.0, false,
		_on_fill_unsold_sell_pressed
	)
	_btn_fill_unsold_sell.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_fill_unsold_sell.tooltip_text = "將全航線尚無對應賣出或卸棧之來貨，以及船艙現有尚未排程賣出之餘貨，自動補入本站賣出排程"
	bw_hb.add_child(_btn_fill_unsold_sell)

	var ballast_act_hb := HBoxContainer.new()
	ballast_act_hb.name = "BallastQuickActionsRow"
	ballast_act_hb.add_theme_constant_override("separation", 0)
	ch_vb.add_child(ballast_act_hb)

	_btn_unload_ballast = _make_btn(
		"BtnUnloadBallastToWarehouse",
		"卸入本港商棧",
		132.0, 30.0, false,
		_on_unload_ballast_to_warehouse_pressed
	)
	_btn_unload_ballast.visible = false
	_tb.style_compact_secondary_button(_btn_unload_ballast, [10, 4])
	_btn_unload_ballast.tooltip_text = "本隊停泊於設有本號商棧之港口，可將非本航線排程之餘貨一次免稅卸入商棧"
	ballast_act_hb.add_child(_btn_unload_ballast)

	var ballast_sep := Control.new()
	ballast_sep.name = "BallastSafeDangerSpacer"
	ballast_sep.custom_minimum_size = Vector2(24.0, 0.0)
	ballast_sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ballast_sep.add_to_group("ui_decorative")
	ballast_act_hb.add_child(ballast_sep)

	_btn_sell_ballast = _make_btn(
		"BtnSellBallastToMarket",
		"市價出清",
		96.0, 30.0, false,
		_on_sell_ballast_to_market_pressed
	)
	_btn_sell_ballast.visible = false
	_tb.style_compact_danger_button(_btn_sell_ballast, [10, 4])
	_btn_sell_ballast.tooltip_text = "於本港市集一次賣出非本航線排程之壓艙餘貨，騰出艙位恢復周轉"
	ballast_act_hb.add_child(_btn_sell_ballast)

	var top_sched_div := UIInkDivider.new()
	top_sched_div.setup(_assets, 8, 2)
	sched_frame.body_container().add_child(top_sched_div)

	var sc_vb := _make_gutter_scroll(sched_frame.body_container(), "ScheduleActionsVBox", true)
	if sc_vb != null and sc_vb.get_parent() != null:
		_schedule_scroll = sc_vb.get_parent().get_parent() as ScrollContainer
	sc_vb.add_theme_constant_override("separation", 10)

	# 上半區：市集買賣（向公開市集買入或賣出）
	var up_hdr := HBoxContainer.new()
	up_hdr.add_theme_constant_override("separation", 8)
	sc_vb.add_child(up_hdr)
	up_hdr.add_child(_make_label("市集買賣", 15, INK_DARK, true))
	_lbl_cargo_est = _make_label("預估裝艙：0 格（總容 0 格，滿載 0%）", 13, INK_SUB, true)
	up_hdr.add_child(_lbl_cargo_est)
	var up_sp := Control.new()
	up_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	up_hdr.add_child(up_sp)
	_btn_add_buy = _make_btn("BtnAddBuy", "市場買入", 94.0, 28.0, false, func() -> void: _add_typed_action(AutoRoute.ACTION_BUY_FROM_MARKET))
	up_hdr.add_child(_btn_add_buy)
	_btn_add_sell = _make_btn("BtnAddSell", "市場賣出", 94.0, 28.0, false, func() -> void: _add_typed_action(AutoRoute.ACTION_SELL_TO_MARKET))
	up_hdr.add_child(_btn_add_sell)

	_lbl_cargo_warn = _make_label("", 12, INK_AMBER)
	_lbl_cargo_warn.name = "CargoWarnLabel"
	_lbl_cargo_warn.custom_minimum_size = Vector2(0.0, 20.0)
	_lbl_cargo_warn.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_lbl_cargo_warn.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sc_vb.add_child(_lbl_cargo_warn)

	_upper_zone_vbox = VBoxContainer.new()
	_upper_zone_vbox.name = "UpperMarketZoneVBox"
	_upper_zone_vbox.add_theme_constant_override("separation", 6)
	sc_vb.add_child(_upper_zone_vbox)

	var mid_div := UIInkDivider.new()
	mid_div.setup(_assets)
	sc_vb.add_child(mid_div)

	# 下半區：棧房調撥（從本號商棧裝船或卸入商棧）
	var lo_hdr := HBoxContainer.new()
	lo_hdr.add_theme_constant_override("separation", 8)
	sc_vb.add_child(lo_hdr)
	lo_hdr.add_child(_make_label("棧房調撥", 15, INK_DARK, true))
	lo_hdr.add_child(_make_label("免稅直通本號商棧與自家工坊", 12, INK_SUB))
	var lo_sp := Control.new()
	lo_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lo_hdr.add_child(lo_sp)
	_btn_add_load = _make_btn("BtnAddLoad", "商棧裝船", 94.0, 28.0, false, func() -> void: _add_typed_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE))
	lo_hdr.add_child(_btn_add_load)
	_btn_add_unload = _make_btn("BtnAddUnload", "卸入商棧", 94.0, 28.0, false, func() -> void: _add_typed_action(AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE))
	lo_hdr.add_child(_btn_add_unload)

	_lower_zone_vbox = VBoxContainer.new()
	_lower_zone_vbox.name = "LowerWarehouseZoneVBox"
	_lower_zone_vbox.add_theme_constant_override("separation", 6)
	sc_vb.add_child(_lower_zone_vbox)


func _build_tab_logistics(host: Control) -> void:
	_page_logistics = VBoxContainer.new()
	_page_logistics.name = "PageLogistics"
	_page_logistics.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_logistics.add_theme_constant_override("separation", 10)
	_page_logistics.visible = false
	host.add_child(_page_logistics)

	# 2x2 結構化後勤規格格
	var rules_grid := GridContainer.new()
	rules_grid.columns = 2
	rules_grid.add_theme_constant_override("h_separation", 10)
	rules_grid.add_theme_constant_override("v_separation", 10)
	_page_logistics.add_child(rules_grid)

	# 格 1：船塢自動保養
	var c1 := _make_logistics_cell(rules_grid, "船塢自動保養", "耐久低於門檻時自動進塢維修")
	_chk_auto_repair = CheckBox.new()
	_chk_auto_repair.text = "啟用自動保養"
	_chk_auto_repair.add_theme_font_size_override("font_size", 14)
	_chk_auto_repair.toggled.connect(func(v: bool) -> void:
		if _syncing_controls:
			return
		_draft_auto_repair_enabled = v
		_dirty = true)
	c1.add_child(_chk_auto_repair)
	var r1 := HBoxContainer.new()
	r1.add_theme_constant_override("separation", 8)
	c1.add_child(r1)
	r1.add_child(_make_label("觸發", 13, INK_SUB))
	_opt_repair_thr = OptionButton.new()
	_opt_repair_thr.custom_minimum_size = Vector2(90.0, 28.0)
	for p_v in REPAIR_THR_OPTS:
		_opt_repair_thr.add_item("%d%%" % int(p_v))
		_opt_repair_thr.set_item_metadata(_opt_repair_thr.item_count - 1, int(p_v))
	_opt_repair_thr.item_selected.connect(func(i: int) -> void:
		if _syncing_controls:
			return
		_draft_thr_pct = int(_opt_repair_thr.get_item_metadata(i))
		_dirty = true)
	r1.add_child(_opt_repair_thr)
	r1.add_child(_make_label("目標", 13, INK_SUB))
	_opt_repair_tgt = OptionButton.new()
	_opt_repair_tgt.custom_minimum_size = Vector2(90.0, 28.0)
	for p_v in REPAIR_TGT_OPTS:
		_opt_repair_tgt.add_item("%d%%" % int(p_v))
		_opt_repair_tgt.set_item_metadata(_opt_repair_tgt.item_count - 1, int(p_v))
	_opt_repair_tgt.item_selected.connect(func(i: int) -> void:
		if _syncing_controls:
			return
		_draft_tgt_pct = int(_opt_repair_tgt.get_item_metadata(i))
		_dirty = true)
	r1.add_child(_opt_repair_tgt)

	# 格 2：酒館自動補員
	var c2 := _make_logistics_cell(rules_grid, "酒館自動補員", "修船後赴酒館募兵，補足目標編制")
	_opt_crew_refill = OptionButton.new()
	_opt_crew_refill.custom_minimum_size = Vector2(200.0, 32.0)
	_opt_crew_refill.add_item("不補水手")
	_opt_crew_refill.set_item_metadata(0, AutoRoute.CREW_REFILL_NONE)
	_opt_crew_refill.add_item("最低航行編制")
	_opt_crew_refill.set_item_metadata(1, AutoRoute.CREW_REFILL_MIN)
	_opt_crew_refill.add_item("滿編作戰編制")
	_opt_crew_refill.set_item_metadata(2, AutoRoute.CREW_REFILL_MAX)
	_opt_crew_refill.item_selected.connect(func(i: int) -> void:
		if _syncing_controls:
			return
		_draft_crew_refill_mode = String(_opt_crew_refill.get_item_metadata(i))
		_dirty = true)
	c2.add_child(_opt_crew_refill)

	# 格 3：軍械自動補給
	var c3 := _make_logistics_cell(rules_grid, "軍械自動補給", "優先免稅調商棧武器，差額限價補購")
	_chk_auto_armory = CheckBox.new()
	_chk_auto_armory.text = "啟用自動補械"
	_chk_auto_armory.add_theme_font_size_override("font_size", 14)
	_chk_auto_armory.toggled.connect(func(v: bool) -> void:
		if _syncing_controls:
			return
		_draft_auto_refill_armory = v
		_dirty = true)
	c3.add_child(_chk_auto_armory)
	var r3 := HBoxContainer.new()
	r3.add_theme_constant_override("separation", 6)
	c3.add_child(r3)
	r3.add_child(_make_label("市價上限", 13, INK_SUB))
	_edit_armory_px = LineEdit.new()
	_edit_armory_px.custom_minimum_size = Vector2(110.0, 28.0)
	_edit_armory_px.max_length = PRICE_INPUT_MAX_CHARS
	_tb.apply_numeric_font(_edit_armory_px)
	_edit_armory_px.text_changed.connect(func(t: String) -> void:
		if _syncing_controls:
			return
		_draft_armory_max_price_text = t
		_dirty = true)
	r3.add_child(_edit_armory_px)
	r3.add_child(_make_label("兩", 13, INK_SUB))

	# 格 4：資金護欄與遇寇止血
	var c4 := _make_logistics_cell(rules_grid, "資金護欄與遇寇止血", "買貨補員不破底金，遇寇依準則自動應戰")
	var r4a := HBoxContainer.new()
	r4a.add_theme_constant_override("separation", 6)
	c4.add_child(r4a)
	r4a.add_child(_make_label("保命底金", 13, INK_SUB))
	_edit_cash_floor = LineEdit.new()
	_edit_cash_floor.custom_minimum_size = Vector2(110.0, 28.0)
	_edit_cash_floor.max_length = PRICE_INPUT_MAX_CHARS
	_tb.apply_numeric_font(_edit_cash_floor)
	_edit_cash_floor.text_changed.connect(func(t: String) -> void:
		if _syncing_controls:
			return
		_draft_cash_floor_text = t
		_dirty = true)
	r4a.add_child(_edit_cash_floor)
	r4a.add_child(_make_label("兩", 13, INK_SUB))

	var r4b := HBoxContainer.new()
	r4b.add_theme_constant_override("separation", 6)
	c4.add_child(r4b)
	_opt_doctrine = OptionButton.new()
	_opt_doctrine.custom_minimum_size = Vector2(146.0, 28.0)
	_opt_doctrine.add_item("護航撤退")
	_opt_doctrine.set_item_metadata(0, AutoRoute.COMBAT_DOCTRINE_ESCORT_RETREAT)
	_opt_doctrine.add_item("武裝迎擊")
	_opt_doctrine.set_item_metadata(1, AutoRoute.COMBAT_DOCTRINE_ARMED_ENGAGE)
	_opt_doctrine.add_item("破財議和")
	_opt_doctrine.set_item_metadata(2, AutoRoute.COMBAT_DOCTRINE_RANSOM_PARLEY)
	_opt_doctrine.item_selected.connect(func(i: int) -> void:
		if _syncing_controls:
			return
		_draft_combat_doctrine = String(_opt_doctrine.get_item_metadata(i))
		_dirty = true)
	r4b.add_child(_opt_doctrine)
	_chk_empty_pause = CheckBox.new()
	_chk_empty_pause.text = "連空 2 圈暫停"
	_chk_empty_pause.add_theme_font_size_override("font_size", 14)
	_chk_empty_pause.toggled.connect(func(v: bool) -> void:
		if _syncing_controls:
			return
		_draft_auto_pause_empty = v
		_dirty = true)
	r4b.add_child(_chk_empty_pause)

	var r4c := HBoxContainer.new()
	r4c.add_theme_constant_override("separation", 6)
	c4.add_child(r4c)
	r4c.add_child(_make_label("連滯止損", 13, INK_SUB))
	_opt_stalled_thr = OptionButton.new()
	_opt_stalled_thr.name = "OptStalledStopLossThreshold"
	_opt_stalled_thr.custom_minimum_size = Vector2(106.0, 28.0)
	_opt_stalled_thr.tooltip_text = "貨艙載貨連續多圈未賣出時自動觸發止損清倉或卸入商棧"
	for sl_pair in [[0, "關閉"], [2, "連滯 2 圈"], [3, "連滯 3 圈"], [4, "連滯 4 圈"]]:
		_opt_stalled_thr.add_item(String(sl_pair[1]))
		_opt_stalled_thr.set_item_metadata(_opt_stalled_thr.item_count - 1, int(sl_pair[0]))
	_opt_stalled_thr.item_selected.connect(func(i: int) -> void:
		if _syncing_controls:
			return
		_draft_stalled_stop_loss_thr = int(_opt_stalled_thr.get_item_metadata(i))
		_dirty = true)
	r4c.add_child(_opt_stalled_thr)
	_opt_stalled_action = OptionButton.new()
	_opt_stalled_action.name = "OptStalledStopLossAction"
	_opt_stalled_action.custom_minimum_size = Vector2(106.0, 28.0)
	_opt_stalled_action.tooltip_text = "達止損圈數時改採降價清倉或優先卸入本港商棧"
	_opt_stalled_action.add_item("降價清倉")
	_opt_stalled_action.set_item_metadata(0, AutoRoute.STALLED_ACTION_DROP_COST_FLOOR)
	_opt_stalled_action.add_item("優先卸棧")
	_opt_stalled_action.set_item_metadata(1, AutoRoute.STALLED_ACTION_UNLOAD_TO_WAREHOUSE)
	_opt_stalled_action.item_selected.connect(func(i: int) -> void:
		if _syncing_controls:
			return
		_draft_stalled_action = String(_opt_stalled_action.get_item_metadata(i))
		_dirty = true)
	r4c.add_child(_opt_stalled_action)

	# 下半部雙欄：成交簡誌 ＋ 標準 UIIncomeStatement 本航線損益表
	var bot_split := HBoxContainer.new()
	bot_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bot_split.add_theme_constant_override("separation", 10)
	_page_logistics.add_child(bot_split)

	var log_frame := UIPaperGridFrame.new()
	log_frame.setup(_assets, _tb, [], false)
	log_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	log_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bot_split.add_child(log_frame)
	var log_wrap := VBoxContainer.new()
	log_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	log_wrap.size_flags_vertical = Control.SIZE_EXPAND_FILL
	log_wrap.add_theme_constant_override("separation", 6)
	log_frame.body_container().add_child(log_wrap)
	log_wrap.add_child(_make_label("近期靠港成交簡誌", 15, INK_DARK, true))
	_log_empty_box = VBoxContainer.new()
	_log_empty_box.name = "RouteLogEmptyBox"
	_log_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_log_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_log_empty_box.add_theme_constant_override("separation", 6)
	log_wrap.add_child(_log_empty_box)

	var log_empty_tex := TextureRect.new()
	log_empty_tex.name = "RouteLogEmptyVignette"
	log_empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_RolledScroll")
	log_empty_tex.custom_minimum_size = Vector2(144.0, 144.0)
	log_empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	log_empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	log_empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	log_empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	log_empty_tex.add_to_group("ui_decorative")
	_log_empty_box.add_child(log_empty_tex)

	_log_empty_lbl = _make_label("尚無航線靠港成交紀錄", 14, INK_SUB)
	_log_empty_lbl.name = "RouteLogEmptyLabel"
	_log_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_log_empty_box.add_child(_log_empty_lbl)
	_logs_vbox = _make_gutter_scroll(log_wrap, "RecentRouteLogsVBox", true)

	var pnl_frame := UIPaperGridFrame.new()
	pnl_frame.setup(_assets, _tb, [], false)
	pnl_frame.custom_minimum_size = Vector2(360.0, 0.0)
	pnl_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bot_split.add_child(pnl_frame)
	var pnl_wrap := VBoxContainer.new()
	pnl_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pnl_wrap.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pnl_wrap.add_theme_constant_override("separation", 6)
	pnl_frame.body_container().add_child(pnl_wrap)
	var pnl_hdr := HBoxContainer.new()
	pnl_wrap.add_child(pnl_hdr)
	pnl_hdr.add_child(_make_label("本航線累計損益表", 15, INK_DARK, true))
	var pnl_sp := Control.new()
	pnl_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pnl_hdr.add_child(pnl_sp)
	_btn_reset_pnl = _make_btn("BtnResetRoutePnL", "重置統計", 86.0, 28.0, false, _on_reset_pnl_pressed)
	pnl_hdr.add_child(_btn_reset_pnl)

	_income_stmt = UIIncomeStatement.new()
	_income_stmt.setup(
		_assets, _tb, true,
		"營業收入", "減：貨物成本", "＝ 營業毛利", "減：營業費用", "＝ 營業淨利",
		"已完成圈數", true
	)
	_income_stmt.update_expense_breakdown([
		{"label": "交易商稅", "value_text": "0.00 兩"},
		{"label": "水手日薪", "value_text": "0.00 兩"},
		{"label": "船塢維修", "value_text": "0.00 兩"},
		{"label": "水手募費", "value_text": "0.00 兩"},
		{"label": "軍械補給", "value_text": "0.00 兩"},
		{"label": "駁船規費", "value_text": "0.00 兩"},
	])
	pnl_wrap.add_child(_income_stmt)


func _make_logistics_cell(parent: Node, title_txt: String, tip_txt: String) -> VBoxContainer:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.tooltip_text = tip_txt
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	card.add_child(vb)
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	vb.add_child(hdr)
	hdr.add_child(_make_label(title_txt, 14, INK_BRONZE, true))
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hdr.add_child(sp)
	if not tip_txt.is_empty():
		var info_lbl := _make_label("說明", 12, INK_SUB)
		info_lbl.tooltip_text = tip_txt
		info_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		info_lbl.mouse_default_cursor_shape = Control.CURSOR_HELP
		info_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		hdr.add_child(info_lbl)
	return vb


# ---------------------------------------------------------------- 公開生命週期與介面

func open_modal(p_fleet_id: String = "") -> void:
	if not p_fleet_id.is_empty():
		_fleet_id = p_fleet_id
	_dirty = false
	_current_error_sig = ""
	_dismissed_error_sig = ""
	_set_error_banner_visible(false)
	_clear_quick_buy_feedback()
	if _unsaved_overlay != null:
		_unsaved_overlay.visible = false
	_reload_from_session(true)
	_apply_viewport_clamp()
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func open_for_diagnose(p_fleet_id: String = "") -> void:
	open_modal(p_fleet_id)
	show_diagnostic_summary()


func show_diagnostic_summary() -> String:
	var diag_msg: String = "尚未找到可診斷的航線資訊"
	if _session != null and _session.has_method("build_auto_route_diagnostic_zh"):
		diag_msg = String(_session.call("build_auto_route_diagnostic_zh", _fleet_id))
	_set_status("【航線診斷】%s" % diag_msg, true, true)
	return diag_msg


func close_modal(force: bool = false) -> void:
	if not force and _dirty and _unsaved_overlay != null:
		_unsaved_overlay.visible = true
		return
	if _unsaved_overlay != null:
		_unsaved_overlay.visible = false
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit(), UIMotion.is_instant())


func set_fleet(p_fleet_id: String) -> void:
	_fleet_id = p_fleet_id
	_dirty = false
	_current_error_sig = ""
	_dismissed_error_sig = ""
	_set_error_banner_visible(false)
	_clear_quick_buy_feedback()
	if _unsaved_overlay != null:
		_unsaved_overlay.visible = false
	_selected_stop_idx = 0
	_reload_from_session(true)


func sync_selected_fleet(p_fleet_id: String) -> void:
	if p_fleet_id.is_empty() or p_fleet_id == _fleet_id:
		return
	set_fleet(p_fleet_id)


func set_active_tab(idx: int) -> void:
	var target: int = clampi(idx, TAB_MAP, TAB_LOGISTICS)
	if _tab_bar != null:
		_tab_bar.set_active_index(target, false)
	var old_p: Control = _page_of_tab(_active_tab)
	var new_p: Control = _page_of_tab(target)
	_active_tab = target
	if target == TAB_MAP:
		_render_map_tab()
	if old_p == new_p:
		if old_p != null:
			old_p.visible = true
		return
	UIMotion.switch_tab_content(old_p, new_p, UIMotion.is_instant())


func _page_of_tab(idx: int) -> Control:
	if idx == TAB_MAP:
		return _page_map
	if idx == TAB_SCHEDULE:
		return _page_schedule
	return _page_logistics


func get_active_tab() -> int:
	return _active_tab


func refresh() -> void:
	if _session == null or not visible:
		return
	_reload_from_session(not _dirty and not _is_text_input_focused())


func _is_text_input_focused() -> bool:
	var fo: Control = get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	return fo is LineEdit or fo is TextEdit


func _reload_from_session(sync_draft: bool) -> void:
	if _session == null:
		return
	var data: Dictionary = _session.build_fleet_auto_route_ui_data(_fleet_id)
	if not bool(data.get("ok", false)):
		_set_status(String(data.get("error", "讀取自動航線資料失敗")), true)
		return
	_last_data = data
	_fleet_id = String(data.get("fleet_id", _fleet_id))
	if sync_draft:
		_draft_route_name = String(data.get("route_name", ""))
		_draft_enabled = bool(data.get("enabled", false))
		_draft_auto_repair_enabled = bool(data.get("auto_repair_enabled", true))
		_draft_thr_pct = int(data.get("auto_repair_threshold_pct", 70))
		_draft_tgt_pct = int(data.get("auto_repair_target_pct", 100))
		_draft_crew_refill_mode = String(data.get("crew_refill_mode", AutoRoute.CREW_REFILL_MIN))
		_draft_auto_refill_armory = bool(data.get("auto_refill_armory", false))
		_draft_armory_max_price_text = String(data.get("armory_max_price_text", "90.00"))
		_draft_cash_floor_text = String(data.get("account_cash_reserve_floor_text", "0.00"))
		var def_pause_empty: bool = _default_auto_pause_empty()
		if bool(data.get("has_route", false)):
			_draft_auto_pause_empty = bool(data.get("auto_pause_on_empty_loops", def_pause_empty))
		else:
			_draft_auto_pause_empty = def_pause_empty
		_draft_empty_threshold = maxi(1, int(data.get("empty_loop_pause_threshold", 2)))
		_draft_stalled_stop_loss_thr = maxi(0, int(data.get("stalled_loops_stop_loss_threshold", 0)))
		var sa_s: String = String(data.get("stalled_loops_action", AutoRoute.DEFAULT_STALLED_ACTION))
		_draft_stalled_action = sa_s if AutoRoute.VALID_STALLED_ACTIONS.find(sa_s) >= 0 else AutoRoute.DEFAULT_STALLED_ACTION
		_draft_combat_doctrine = String(data.get("combat_doctrine", AutoRoute.DEFAULT_COMBAT_DOCTRINE))
		_draft_smart_hold_reserve = bool(data.get("smart_hold_reserve", true))
		_draft_stops = (data.get("stops", []) as Array).duplicate(true)
		_selected_stop_idx = clampi(_selected_stop_idx, 0, maxi(0, _draft_stops.size() - 1))

	_sync_smart_hold_button_style()
	_render_fleet_selector(data)
	_render_left_status(data)
	_render_port_options(data)
	_render_template_options(data)
	_sync_logistics_controls()
	_render_logs_and_pnl(data)
	if sync_draft or not _is_text_input_focused():
		_render_stop_chain()
		_render_schedule_tab()
		_render_map_tab()


func _render_fleet_selector(data: Dictionary) -> void:
	if _opt_fleet == null or _opt_fleet.get_popup().visible:
		return
	var fleets: Array = data.get("fleet_list", []) as Array
	var keys: PackedStringArray = PackedStringArray()
	for f_v in fleets:
		keys.append(String((f_v as Dictionary)["fleet_id"]))
	var same: bool = (_opt_fleet.item_count == keys.size())
	if same:
		for i in range(keys.size()):
			if String(_opt_fleet.get_item_metadata(i)) != keys[i]:
				same = false
				break
	_syncing_controls = true
	if not same:
		_opt_fleet.clear()
		for i in range(fleets.size()):
			var f_d: Dictionary = fleets[i] as Dictionary
			_opt_fleet.add_item("%s" % String(f_d["display_name"]))
			_opt_fleet.set_item_metadata(i, String(f_d["fleet_id"]))
	else:
		for i in range(fleets.size()):
			var new_nm: String = String((fleets[i] as Dictionary)["display_name"])
			if _opt_fleet.get_item_text(i) != new_nm:
				_opt_fleet.set_item_text(i, new_nm)
	for i in range(_opt_fleet.item_count):
		if String(_opt_fleet.get_item_metadata(i)) == _fleet_id:
			_opt_fleet.select(i)
			break
	_syncing_controls = false


func _render_left_status(data: Dictionary) -> void:
	if _hull_bar != null:
		var h_pct: int = int(data.get("hull_pct_int", 100))
		_hull_bar.set_value(h_pct, "%d%%" % h_pct, "全隊最低船體耐久百分比")
	if _cargo_bar != null:
		_cargo_bar.set_cargo_ints(
			int(data.get("cargo_used_int", 0)),
			int(data.get("cargo_cap_int", 1)),
			String(data.get("cargo_used_exact_text", "0"))
		)
	if _fleet_metrics_lbl != null:
		_fleet_metrics_lbl.text = "水手（%d） 火炮（%d） 震懾（%d）" % [
			int(data.get("crew_count", 0)),
			int(data.get("cannon_count", 0)),
			int(data.get("deterrence_int", 0)),
		]
	if _edit_route_name != null and not _edit_route_name.has_focus():
		_syncing_controls = true
		_edit_route_name.text = _draft_route_name
		_syncing_controls = false
	_render_loop_metrics()
	_sync_toggle_guard_and_pause_status(data)


func _draft_total_action_count() -> int:
	var cnt: int = 0
	for s_v in _draft_stops:
		cnt += ((s_v as Dictionary).get("actions", []) as Array).size()
	return cnt


func _collect_draft_warnings() -> PackedStringArray:
	var warns: PackedStringArray = PackedStringArray()
	if _session == null or _draft_stops.is_empty():
		return warns
	var n: int = _draft_stops.size()
	var sold_by_stop: Array = []
	for i in range(n):
		var st_sold: Dictionary = {}
		for a_v in ((_draft_stops[i] as Dictionary).get("actions", []) as Array):
			var act: Dictionary = a_v as Dictionary
			var atype: String = String(act.get("action_type", ""))
			if atype == AutoRoute.ACTION_SELL_TO_MARKET or atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
				var gid_s: String = String(act.get("good_id", ""))
				if not gid_s.is_empty():
					st_sold[gid_s] = true
		sold_by_stop.append(st_sold)
	for i in range(n):
		var st: Dictionary = _draft_stops[i] as Dictionary
		var pid: String = String(st.get("port_id", ""))
		var p_zh: String = _session.node_name_zh(pid)
		for a_v in (st.get("actions", []) as Array):
			var act: Dictionary = a_v as Dictionary
			var atype: String = String(act.get("action_type", ""))
			if atype != AutoRoute.ACTION_BUY_FROM_MARKET and atype != AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
				continue
			var gid: String = String(act.get("good_id", ""))
			var g_zh: String = _session.good_name_zh(gid)
			if atype == AutoRoute.ACTION_BUY_FROM_MARKET:
				var spot_r: int = _session.known_market_price_raw_for_port(pid, gid)
				if spot_r > 0:
					var p_res: Dictionary = _session.parse_price_limit_text_to_big_frac(String(act.get("price_limit_text", "")))
					if bool(p_res.get("ok", false)) and p_res.get("big_frac", null) != null:
						var BigFrac := preload("res://core/num/big_frac.gd")
						var lim_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(p_res["big_frac"] as Array, BigFrac.from_int(_session.money_scale())))
						if lim_raw < spot_r:
							warns.append("%s買入「%s」限價 %s 低於已知市價 %s" % [
								p_zh, g_zh,
								_session.format_money_raw(lim_raw, 2),
								_session.format_money_raw(spot_r, 2),
							])
			var has_other_exit: bool = false
			for j in range(n):
				if j == i:
					continue
				if (sold_by_stop[j] as Dictionary).has(gid):
					has_other_exit = true
					break
			if not has_other_exit:
				var act_lbl: String = "買入" if atype == AutoRoute.ACTION_BUY_FROM_MARKET else "裝船"
				warns.append("%s%s「%s」後其他各站皆無賣出或卸棧動作" % [p_zh, act_lbl, g_zh])
	return warns


func _validate_route_before_enable() -> String:
	if _draft_stops.size() < AutoRoute.MIN_ROUTE_STOPS:
		return "待完成設定：請至少排入 2 個停靠港"
	var has_any_act: bool = false
	var has_exit_act: bool = false
	var empty_stops: PackedStringArray = PackedStringArray()
	for i in range(_draft_stops.size()):
		var st: Dictionary = _draft_stops[i] as Dictionary
		var acts: Array = st.get("actions", []) as Array
		var p_zh: String = _session.node_name_zh(String(st.get("port_id", ""))) if _session != null else String(st.get("port_id", ""))
		if acts.is_empty():
			empty_stops.append("第 %d 站（%s）" % [i + 1, p_zh])
			continue
		has_any_act = true
		for a_v in acts:
			var atype: String = String((a_v as Dictionary).get("action_type", ""))
			if atype == AutoRoute.ACTION_SELL_TO_MARKET or atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
				has_exit_act = true
	if not has_any_act:
		return "待完成設定：請至少在任一站點設定 1 項買賣或裝卸動作"
	if not empty_stops.is_empty():
		return "待完成設定：%s尚未排入任何動作，請補齊後再啟用" % "、".join(empty_stops)
	if not has_exit_act:
		return "待完成設定：整條航線皆無賣出或卸棧動作，啟用後將會空轉，請先補齊賣出或卸棧"
	var info: Dictionary = _analyze_unsold_ballast_goods()
	var route_unsold: Array = info.get("route_unsold", []) as Array
	if not route_unsold.is_empty():
		var g_names: PackedStringArray = PackedStringArray()
		for gid_v in route_unsold:
			var gid_s: String = String(gid_v)
			g_names.append(_session.good_name_zh(gid_s) if _session != null else gid_s)
		return "待完成設定：「%s」尚無其他站點的賣出或卸棧去向，請先點「補齊賣出項」" % "、".join(g_names)
	return ""


func _sync_toggle_guard_and_pause_status(data: Dictionary) -> void:
	var guardrail_msg: String = _validate_route_before_enable()
	if _btn_toggle != null:
		if _draft_enabled:
			_btn_toggle.text = "暫停巡航"
			_btn_toggle.disabled = false
			_btn_toggle.tooltip_text = "暫停本船隊自動循環巡航"
		else:
			_btn_toggle.text = "啟用自動巡航"
			var can_en: bool = guardrail_msg.is_empty()
			_btn_toggle.disabled = not can_en
			_btn_toggle.tooltip_text = "儲存設定並啟用自動循環巡航" if can_en else guardrail_msg
	var pause_zh: String = String(data.get("last_pause_reason_zh", "")).strip_edges()
	var is_actually_enabled: bool = bool(data.get("enabled", false))
	if not _draft_enabled and not guardrail_msg.is_empty():
		_set_status(guardrail_msg, true, false)
	elif not is_actually_enabled and not pause_zh.is_empty():
		_set_status("已暫停（%s）" % pause_zh, true, false)
	elif not _dirty and is_actually_enabled:
		_set_status("已啟用", false, false)
	elif guardrail_msg.is_empty() and _current_error_sig.begins_with("待完成設定："):
		_set_status("航線設定齊備，可儲存並啟用自動巡航" if not _draft_enabled else "", false, false)


func _render_loop_metrics() -> void:
	if _session == null:
		return
	var pids: Array = []
	for s_v in _draft_stops:
		pids.append(String((s_v as Dictionary).get("port_id", "")))
	var lm: Dictionary = _session.compute_auto_route_loop_metrics(_fleet_id, pids)
	var days: int = int(lm.get("loop_total_days", -1))
	var has_lt_delay: bool = bool(lm.get("has_lighterage_delay", false))
	var lt_fee_raw: int = int(lm.get("loop_lighterage_fee_raw", 0))
	var lt_fee_txt: String = _session.format_money_raw(lt_fee_raw, 2)
	var wages_txt: String = "%s 兩" % _session.format_money_raw(int(lm.get("loop_sailor_wages_raw", 0)), 2)
	_lbl_loop_days.text = "待排航線" if days < 0 else ("%d 日" % days)
	_lbl_loop_wages.text = wages_txt
	_lbl_loop_lighterage.text = "%s 兩" % lt_fee_txt
	_lbl_loop_lighterage.add_theme_color_override("font_color", INK_LOSS if lt_fee_raw > 0 else INK_DARK)
	if _lbl_lighterage_warn != null:
		if lt_fee_raw > 0:
			_lbl_lighterage_warn.text = "深吃水大船停靠淺港每趟須付駁船費 %s 兩（短途低價貨易倒貼，宜滿載高價貨或改派淺水鳥船或沙船）" % lt_fee_txt
			_lbl_lighterage_warn.visible = true
		else:
			_lbl_lighterage_warn.text = ""
			_lbl_lighterage_warn.visible = false
	if _lbl_map_summary_days != null:
		if days < 0:
			_lbl_map_summary_days.text = "單圈總航程：待排航線"
		elif has_lt_delay:
			_lbl_map_summary_days.text = "單圈總航程：%d 日（含淺港駁船加時）" % days
		else:
			_lbl_map_summary_days.text = "單圈總航程：%d 日" % days
	if _lbl_map_summary_wages != null:
		_lbl_map_summary_wages.text = "預計每圈水手日薪：%s" % wages_txt
	var pnl: Dictionary = _last_data.get("route_pnl_bucket", {}) as Dictionary
	var loops: int = int(pnl.get("completed_loops", 0))
	if loops <= 0:
		_lbl_loop_avg_net.text = "尚無實績"
		_lbl_loop_avg_net.add_theme_color_override("font_color", INK_SUB)
	else:
		var avg_raw: int = int(pnl.get("avg_loop_net_profit_raw", 0))
		_lbl_loop_avg_net.text = "%s 兩" % _session.format_signed_money_raw(avg_raw, 2)
		_lbl_loop_avg_net.add_theme_color_override("font_color", INK_PROFIT if avg_raw >= 0 else INK_LOSS)


func _render_map_tab() -> void:
	if _map_canvas == null or _session == null or not _session.is_ready():
		return
	var stop_pids: PackedStringArray = PackedStringArray()
	for s_v in _draft_stops:
		stop_pids.append(String((s_v as Dictionary).get("port_id", "")))
	var legs: Array = []
	var n: int = stop_pids.size()
	if n >= 2 and _session.world() != null:
		var chart = _session.world().sea_chart()
		for i in range(n):
			var a_id: String = stop_pids[i]
			var b_id: String = stop_pids[(i + 1) % n]
			var sr: Dictionary = chart.shortest_route(a_id, b_id)
			if bool(sr.get("ok", false)):
				var np: PackedStringArray = PackedStringArray()
				for nid_v in ((sr["route"] as Dictionary).get("node_path", []) as Array):
					np.append(String(nid_v))
				if np.size() >= 2:
					legs.append(np)
	var spec_map: Dictionary = {}
	for p_v in (_last_data.get("port_options", []) as Array):
		var pd: Dictionary = p_v as Dictionary
		var cid: String = String(pd.get("city_id", ""))
		if not cid.is_empty():
			spec_map[cid] = _port_specialty_text_zh(pd)
	_map_canvas.set_port_specialties(spec_map)
	_map_canvas.set_route_state(stop_pids, legs, _selected_stop_idx, _draft_enabled)
	if _lbl_map_selected_stop != null:
		if n <= 0:
			_lbl_map_selected_stop.text = "尚未加入停靠站，請點擊海圖上任一港口"
			if _map_sel_spec_row != null:
				_map_sel_spec_row.modulate = Color(1.0, 1.0, 1.0, 0.0)
		else:
			var si: int = clampi(_selected_stop_idx, 0, n - 1)
			var pid: String = stop_pids[si]
			_lbl_map_selected_stop.text = "目前選中：第 %d 站　%s" % [si + 1, _session.node_name_zh(pid)]
			if _map_sel_spec_row != null:
				_map_sel_spec_row.modulate = Color(1.0, 1.0, 1.0, 1.0)
				_update_spec_icon_row(_map_sel_spec_icons, _map_sel_spec_none_lbl, _find_port_opt(pid))
	var has_sel: bool = (n > 0 and _selected_stop_idx >= 0 and _selected_stop_idx < n)
	if _btn_map_edit_stop != null:
		_btn_map_edit_stop.disabled = not has_sel
	if _btn_map_remove_stop != null:
		_btn_map_remove_stop.disabled = not has_sel
	if _btn_map_move_up != null:
		_btn_map_move_up.disabled = (not has_sel or _selected_stop_idx <= 0)
	if _btn_map_move_dn != null:
		_btn_map_move_dn.disabled = (not has_sel or _selected_stop_idx >= n - 1)


func _on_stop_selected_on_map(stop_idx: int) -> void:
	if stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var saved_scrolls: Vector2i = _save_scroll_positions()
	if stop_idx != _selected_stop_idx:
		_dismissed_error_sig = ""
		_clear_quick_buy_feedback()
	_selected_stop_idx = stop_idx
	_render_stop_chain()
	_render_schedule_tab()
	_render_map_tab()
	_restore_scroll_positions(saved_scrolls)


func _port_specialty_text_zh(p: Dictionary) -> String:
	var direct: String = String(p.get("specialty_text_zh", "")).strip_edges()
	if not direct.is_empty():
		return direct
	var names_raw: Variant = p.get("specialty_names_zh", null)
	if names_raw is Array:
		var psa := PackedStringArray()
		for nv in (names_raw as Array):
			var ns: String = String(nv).strip_edges()
			if not ns.is_empty():
				psa.append(ns)
		if not psa.is_empty():
			return "・".join(psa)
	var goods_raw: Variant = p.get("specialty_goods", null)
	if goods_raw is Array:
		var gpsa := PackedStringArray()
		for gv in (goods_raw as Array):
			if gv is Dictionary:
				var gnm: String = String((gv as Dictionary).get("name_zh", "")).strip_edges()
				if not gnm.is_empty():
					gpsa.append(gnm)
		if not gpsa.is_empty():
			return "・".join(gpsa)
	return "無"


func _render_port_options(data: Dictionary) -> void:
	if _opt_add_port == null or _opt_add_port.get_popup().visible:
		return
	var ports: Array = data.get("port_options", []) as Array
	var same: bool = (_opt_add_port.item_count == ports.size())
	if same:
		for i in range(ports.size()):
			var p_chk: Dictionary = ports[i] as Dictionary
			if String(_opt_add_port.get_item_metadata(i)) != String(p_chk["city_id"]):
				same = false
				break
	if not same:
		_opt_add_port.clear()
		for i in range(ports.size()):
			var p: Dictionary = ports[i] as Dictionary
			var wh_mark: String = "棧 " if bool(p.get("has_warehouse", false)) else ""
			var leg_d: int = int(p.get("leg_days_from_prev", 0))
			var day_txt: String = ("%d 日" % leg_d) if leg_d > 0 else "本港"
			var spec_txt: String = _port_specialty_text_zh(p)
			_opt_add_port.add_item("%s%s 稅 %s %s　特產：%s" % [wh_mark, String(p["name_zh"]), String(p.get("effective_tax_text", "0.00%")), day_txt, spec_txt])
			_opt_add_port.set_item_metadata(i, String(p["city_id"]))
			_opt_add_port.set_item_tooltip(i, "特產：%s" % spec_txt)


func _render_template_options(data: Dictionary) -> void:
	if _opt_tpl_pick == null or _opt_tpl_pick.get_popup().visible:
		return
	var tpls: Array = data.get("templates", []) as Array
	if tpls.is_empty():
		if _opt_tpl_pick.item_count != 1 or String(_opt_tpl_pick.get_item_metadata(0)) != "":
			_opt_tpl_pick.clear()
			_opt_tpl_pick.add_item("尚無可用範本")
			_opt_tpl_pick.set_item_metadata(0, "")
		_btn_tpl_apply.disabled = true
		return
	var same: bool = (_opt_tpl_pick.item_count == tpls.size())
	if same:
		for i in range(tpls.size()):
			var td: Dictionary = tpls[i] as Dictionary
			if String(_opt_tpl_pick.get_item_metadata(i)) != String(td.get("template_id", "")):
				same = false
				break
	if not same:
		_opt_tpl_pick.clear()
		for i in range(tpls.size()):
			var t: Dictionary = tpls[i] as Dictionary
			_opt_tpl_pick.add_item(String(t.get("name", "範本")))
			_opt_tpl_pick.set_item_metadata(i, String(t.get("template_id", "")))
	_btn_tpl_apply.disabled = false


func _sync_logistics_controls() -> void:
	_syncing_controls = true
	if _chk_auto_repair != null:
		_chk_auto_repair.button_pressed = _draft_auto_repair_enabled
	if _opt_repair_thr != null and not _opt_repair_thr.get_popup().visible:
		for i in range(_opt_repair_thr.item_count):
			if int(_opt_repair_thr.get_item_metadata(i)) == _draft_thr_pct:
				_opt_repair_thr.select(i)
				break
	if _opt_repair_tgt != null and not _opt_repair_tgt.get_popup().visible:
		for i in range(_opt_repair_tgt.item_count):
			if int(_opt_repair_tgt.get_item_metadata(i)) == _draft_tgt_pct:
				_opt_repair_tgt.select(i)
				break
	if _opt_crew_refill != null and not _opt_crew_refill.get_popup().visible:
		for i in range(_opt_crew_refill.item_count):
			if String(_opt_crew_refill.get_item_metadata(i)) == _draft_crew_refill_mode:
				_opt_crew_refill.select(i)
				break
	if _chk_auto_armory != null:
		_chk_auto_armory.button_pressed = _draft_auto_refill_armory
	if _edit_armory_px != null and not _edit_armory_px.has_focus():
		_edit_armory_px.text = _draft_armory_max_price_text
	if _edit_cash_floor != null and not _edit_cash_floor.has_focus():
		_edit_cash_floor.text = _draft_cash_floor_text
	if _opt_doctrine != null and not _opt_doctrine.get_popup().visible:
		for i in range(_opt_doctrine.item_count):
			if String(_opt_doctrine.get_item_metadata(i)) == _draft_combat_doctrine:
				_opt_doctrine.select(i)
				break
	if _chk_empty_pause != null:
		_chk_empty_pause.button_pressed = _draft_auto_pause_empty
	if _opt_stalled_thr != null and not _opt_stalled_thr.get_popup().visible:
		var found_sl: bool = false
		for i in range(_opt_stalled_thr.item_count):
			if int(_opt_stalled_thr.get_item_metadata(i)) == _draft_stalled_stop_loss_thr:
				_opt_stalled_thr.select(i)
				found_sl = true
				break
		if not found_sl:
			_opt_stalled_thr.select(0)
	if _opt_stalled_action != null and not _opt_stalled_action.get_popup().visible:
		for i in range(_opt_stalled_action.item_count):
			if String(_opt_stalled_action.get_item_metadata(i)) == _draft_stalled_action:
				_opt_stalled_action.select(i)
				break
	_syncing_controls = false


func _render_stop_chain() -> void:
	if _stops_chain_vbox == null:
		return
	var need: int = _draft_stops.size()
	# M7-3 物件池原地更新
	while _stop_chain_pool.size() < need:
		var slot: Dictionary = _create_stop_chain_card(_stop_chain_pool.size())
		_stop_chain_pool.append(slot)
	for i in range(_stop_chain_pool.size()):
		var slot: Dictionary = _stop_chain_pool[i] as Dictionary
		var card: PanelContainer = slot["card"] as PanelContainer
		if i >= need:
			card.visible = false
			continue
		card.visible = true
		var st: Dictionary = _draft_stops[i] as Dictionary
		var pid: String = String(st.get("port_id", ""))
		var is_sel: bool = (i == _selected_stop_idx)
		if is_sel:
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 6, CARD_SELECTED_TINT))
		else:
			card.add_theme_stylebox_override("panel", _make_empty_pad_style(8, 6))
		(slot["title"] as Label).text = "%d. %s" % [i + 1, _session.node_name_zh(pid)]
		var seal: UISealBadge = slot["seal"] as UISealBadge
		seal.visible = bool(_last_data.get("has_deep_draft_ship", false)) and _session.city_harbor_depth(pid) == "shallow"
		var sell_cnt: int = 0
		var buy_cnt: int = 0
		for a_v in (st.get("actions", []) as Array):
			var t: String = String((a_v as Dictionary).get("action_type", ""))
			if t == AutoRoute.ACTION_SELL_TO_MARKET or t == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
				sell_cnt += 1
			else:
				buy_cnt += 1
		var counts_lbl: Label = slot["counts"] as Label
		counts_lbl.text = "卸賣（%d） 裝買（%d）" % [sell_cnt, buy_cnt]
		counts_lbl.add_theme_color_override("font_color", INK_DARK if is_sel else INK_SUB)
		var p_opt: Dictionary = _find_port_opt(pid)
		_update_spec_icon_row(slot["spec_icons"] as Array, slot["spec_none_lbl"] as Label, p_opt)
		(slot["btn_up"] as Button).disabled = (i == 0)
		(slot["btn_dn"] as Button).disabled = (i == need - 1)


func _build_spec_icon_row(row_name: String, none_name: String) -> Dictionary:
	var row := HBoxContainer.new()
	row.name = row_name
	row.add_theme_constant_override("separation", 4)
	row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.mouse_filter = Control.MOUSE_FILTER_PASS
	var pfx := _make_label("特產", 12, INK_DARK)
	pfx.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(pfx)
	var icons: Array = []
	for k in range(SPEC_ICON_POOL_INIT):
		var tr := TextureRect.new()
		tr.name = "%s_Icon_%d" % [row_name, k]
		tr.custom_minimum_size = Vector2(float(SPEC_ICON_PX), float(SPEC_ICON_PX))
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		tr.mouse_filter = Control.MOUSE_FILTER_PASS
		tr.visible = false
		tr.add_to_group("ui_decorative")
		row.add_child(tr)
		icons.append(tr)
	var none_lbl := _make_label("無", 12, INK_DARK)
	none_lbl.name = none_name
	none_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	none_lbl.visible = false
	row.add_child(none_lbl)
	return {"row": row, "icons": icons, "none_lbl": none_lbl}


func _update_spec_icon_row(icons: Array, none_lbl: Label, p_opt: Dictionary) -> void:
	var specs: Array = (p_opt.get("specialty_goods", []) as Array) if not p_opt.is_empty() else []
	if specs.size() > icons.size() and none_lbl != null and none_lbl.get_parent() != null:
		var row: Node = none_lbl.get_parent()
		var insert_idx: int = none_lbl.get_index()
		while icons.size() < specs.size():
			var extra_tr := TextureRect.new()
			extra_tr.name = "%s_Icon_%d" % [row.name, icons.size()]
			extra_tr.custom_minimum_size = Vector2(float(SPEC_ICON_PX), float(SPEC_ICON_PX))
			extra_tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			extra_tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			extra_tr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			extra_tr.mouse_filter = Control.MOUSE_FILTER_PASS
			extra_tr.visible = false
			extra_tr.add_to_group("ui_decorative")
			row.add_child(extra_tr)
			row.move_child(extra_tr, insert_idx)
			insert_idx += 1
			icons.append(extra_tr)
	var used: int = 0
	for k in range(icons.size()):
		var tr: TextureRect = icons[k] as TextureRect
		if k < specs.size():
			var sp_d: Dictionary = specs[k] as Dictionary
			var gid: String = String(sp_d.get("good_id", ""))
			var gnm: String = String(sp_d.get("name_zh", gid))
			var tex: Texture2D = _assets.get_good_texture(gid) if (_assets != null and not gid.is_empty()) else null
			tr.texture = tex
			tr.tooltip_text = gnm
			tr.set_meta("good_id", gid)
			tr.visible = (tex != null)
			if tr.visible:
				used += 1
		else:
			tr.visible = false
			tr.tooltip_text = ""
			tr.remove_meta("good_id")
	if none_lbl != null:
		none_lbl.visible = (used == 0)


func _create_stop_chain_card(idx: int) -> Dictionary:
	var card := PanelContainer.new()
	card.name = "StopChainCard_%d" % idx
	card.mouse_filter = Control.MOUSE_FILTER_STOP
	_stops_chain_vbox.add_child(card)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	card.add_child(hb)

	var sel_vb := VBoxContainer.new()
	sel_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sel_vb.add_theme_constant_override("separation", 2)
	hb.add_child(sel_vb)

	var top_r := HBoxContainer.new()
	top_r.add_theme_constant_override("separation", 4)
	sel_vb.add_child(top_r)
	var title_l := _make_label("", 14, INK_DARK, true)
	top_r.add_child(title_l)
	var seal := UISealBadge.new()
	seal.setup(_assets, _tb, "駁", 24)
	seal.tooltip_text = "本隊含深吃水船，停靠淺水港須付駁船規費"
	top_r.add_child(seal)
	var spec_bundle: Dictionary = _build_spec_icon_row("SpecIconsRow_%d" % idx, "LblStopSpecialtyNone_%d" % idx)
	sel_vb.add_child(spec_bundle["row"] as HBoxContainer)
	var counts_l := _make_label("", 12, INK_SUB)
	sel_vb.add_child(counts_l)

	var btn_sel := _make_btn("BtnSelStop_%d" % idx, "編輯", 50.0, 26.0, false, func() -> void:
		if idx != _selected_stop_idx:
			_dismissed_error_sig = ""
			_clear_quick_buy_feedback()
		_selected_stop_idx = idx
		_render_stop_chain()
		_render_schedule_tab()
		_render_map_tab())
	hb.add_child(btn_sel)
	var btn_up := _make_btn("BtnUpStop_%d" % idx, "上", 34.0, 26.0, false, func() -> void: move_stop(idx, -1))
	hb.add_child(btn_up)
	var btn_dn := _make_btn("BtnDnStop_%d" % idx, "下", 34.0, 26.0, false, func() -> void: move_stop(idx, 1))
	hb.add_child(btn_dn)
	var btn_del := _make_btn("BtnDelStop_%d" % idx, "刪", 34.0, 26.0, false, func() -> void: delete_stop(idx))
	hb.add_child(btn_del)
	return {
		"card": card,
		"title": title_l,
		"seal": seal,
		"spec_row": spec_bundle["row"],
		"spec_icons": spec_bundle["icons"],
		"spec_none_lbl": spec_bundle["none_lbl"],
		"counts": counts_l,
		"btn_up": btn_up,
		"btn_dn": btn_dn,
	}


func _clear_container(box: Node) -> void:
	for c in box.get_children():
		box.remove_child(c)
		c.queue_free()


func _refresh_quote_ref_bindings() -> void:
	for b_v in _quote_ref_bindings:
		var b: Dictionary = b_v as Dictionary
		var bg: UIBeadGauge = b.get("bead", null) as UIBeadGauge
		if bg == null or not is_instance_valid(bg):
			continue
		var qref: Dictionary = _session.auto_route_quote_reference(String(b["port_id"]), String(b["good_id"]))
		var has_b: bool = bool(qref.get("has_bead", false))
		bg.visible = has_b
		if has_b:
			var tip_txt: String = _clean_sep(String(qref.get("label", "")))
			bg.set_value_pct(int(qref.get("bead_pct", 50)), "")
			bg.tooltip_text = tip_txt


func _action_mode_of(act: Dictionary) -> String:
	var m: String = String(act.get("mode", "")).strip_edges().to_upper()
	if m == AutoRoute.ACTION_MODE_AUTO or m == AutoRoute.ACTION_MODE_FIXED or m == AutoRoute.ACTION_MODE_FULL:
		return m
	if bool(act.get("fill_up_enabled", false)):
		return AutoRoute.ACTION_MODE_AUTO
	if bool(act.get("unlimited_qty", false)):
		return AutoRoute.ACTION_MODE_FULL
	return AutoRoute.ACTION_MODE_AUTO


func _full_mode_label(atype: String) -> String:
	if atype == AutoRoute.ACTION_SELL_TO_MARKET:
		return "全賣"
	if atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
		return "全卸"
	return "裝滿"


func _sync_smart_hold_button_style() -> void:
	if _btn_smart_hold == null or _assets == null or _tb == null:
		return
	var on: bool = _draft_smart_hold_reserve
	var plate: String = "UI_Tab_Active_Bronze" if on else "UI_Tab_Inactive_WoodWell"
	var norm_sb: StyleBoxTexture = _assets.build_configured_stylebox(plate, [8, 8, 4, 4], UIMotion.MODULATE_NORMAL)
	var hov_sb: StyleBoxTexture = _assets.build_configured_stylebox(plate, [8, 8, 4, 4], UIMotion.MODULATE_HOVER)
	var fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB")) if on else _assets.color_of("wood_well_text", Color("#EDE4D3"))
	_btn_smart_hold.text = "智慧留艙：開" if on else "智慧留艙：關"
	_btn_smart_hold.add_theme_stylebox_override("normal", norm_sb)
	_btn_smart_hold.add_theme_stylebox_override("hover", hov_sb)
	_btn_smart_hold.add_theme_stylebox_override("pressed", norm_sb)
	_btn_smart_hold.add_theme_color_override("font_color", fg)
	_btn_smart_hold.add_theme_color_override("font_hover_color", fg)
	_btn_smart_hold.add_theme_color_override("font_pressed_color", fg)
	_btn_smart_hold.add_theme_font_override("font", _tb.bold_font() if on else _tb.body_font())
	_btn_smart_hold.icon = _assets.get_scaled_icon_texture("UI_Glyph_Check_Cinnabar", 14) if on else null
	_btn_smart_hold.tooltip_text = (
		"開啟中：計入中途賣貨騰出空間，優先裝滿高利潤貨品"
		if on else
		"已關閉：剩餘艙位依每格淨利由高到低裝滿"
	)
	if _lbl_smart_hold_desc != null:
		_lbl_smart_hold_desc.text = (
			"為後續站點依比例預留艙位"
			if on else
			"本站依每格淨利優先裝滿"
		)
		_lbl_smart_hold_desc.add_theme_color_override("font_color", INK_BRONZE if on else INK_SUB)


func _on_toggle_smart_hold_reserve() -> void:
	_draft_smart_hold_reserve = not _draft_smart_hold_reserve
	_dirty = true
	AudioSvc.play_sfx_static("SFX_UI_Click")
	_sync_smart_hold_button_style()
	_refresh_estimate_bindings()


func _update_cargo_est_bar(est_load_cells: int, cap_int: int, est_res: Dictionary) -> void:
	if _lbl_cargo_est == null or _lbl_cargo_warn == null:
		return
	var safe_cap: int = maxi(1, cap_int)
	var fill_pct: int = int(est_res.get("est_load_fill_pct_int", clampi((est_load_cells * 100) / safe_cap, 0, 100)))
	_lbl_cargo_est.text = "預估裝艙：%d 格（總容 %d 格，滿載 %d%%）" % [est_load_cells, cap_int, fill_pct]
	if est_load_cells > cap_int:
		_lbl_cargo_warn.text = "超出艙容，將按淨利順序裝滿即止"
	else:
		_lbl_cargo_warn.text = ""


func _refresh_estimate_bindings() -> void:
	if _session == null or _draft_stops.is_empty():
		return
	var si: int = clampi(_selected_stop_idx, 0, _draft_stops.size() - 1)
	var est_res: Dictionary = _session.estimate_auto_route_stop_plan(_fleet_id, get_draft_snapshot(), si)
	if not bool(est_res.get("ok", false)):
		return
	var plans: Array = est_res.get("action_plans", []) as Array
	for b_v in _est_bindings:
		var b: Dictionary = b_v as Dictionary
		var ai: int = int(b["action_idx"])
		var lbl: Label = b["label"] as Label
		if lbl == null or ai < 0 or ai >= plans.size():
			continue
		var pd: Dictionary = plans[ai] as Dictionary
		var est_q: int = int(pd.get("estimated_qty", 0))
		var tip: String = _clean_sep(String(pd.get("reason_tooltip", "")))
		lbl.text = "預估 %d 件" % est_q
		lbl.tooltip_text = tip
	# 同步更新上區「預估裝艙」與固定槽位提醒（嚴守 0 px 縱向零跳動）
	if _lbl_cargo_est != null:
		var cap_int: int = int(_last_data.get("cargo_cap_int", 1))
		var est_load_cells: int = 0
		var st_acts: Array = (_draft_stops[si] as Dictionary).get("actions", []) as Array
		for a_i in range(st_acts.size()):
			var act: Dictionary = st_acts[a_i] as Dictionary
			var atype: String = String(act.get("action_type", ""))
			if atype != AutoRoute.ACTION_BUY_FROM_MARKET and atype != AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
				continue
			if a_i < plans.size():
				est_load_cells += int((plans[a_i] as Dictionary).get("estimated_slots", 0))
		_update_cargo_est_bar(est_load_cells, cap_int, est_res)


func _compute_schedule_render_key() -> String:
	var parts: PackedStringArray = PackedStringArray()
	parts.append(_fleet_id)
	parts.append(str(_selected_stop_idx))
	parts.append(str(_draft_stops.size()))
	parts.append(str(int(_last_data.get("cargo_cap_int", 0))))
	parts.append("sh1" if _draft_smart_hold_reserve else "sh0")
	if not _draft_stops.is_empty():
		var si: int = clampi(_selected_stop_idx, 0, _draft_stops.size() - 1)
		var st: Dictionary = _draft_stops[si] as Dictionary
		var pid: String = String(st.get("port_id", ""))
		var p_opt: Dictionary = _find_port_opt(pid)
		parts.append(pid)
		parts.append("wh1" if bool(p_opt.get("has_warehouse", false)) else "wh0")
		for gid_in in _collect_incoming_goods_for_stop(si):
			parts.append("in:" + String(gid_in))
		for sp_v in (p_opt.get("specialty_goods", []) as Array).slice(0, 6):
			parts.append("sp:" + String((sp_v as Dictionary).get("good_id", "")))
		for a_v in (st.get("actions", []) as Array):
			var a: Dictionary = a_v as Dictionary
			parts.append("%s,%s,%s,%d,%d,%d,%s,%s" % [
				String(a.get("action_type", "")),
				String(a.get("good_id", "")),
				_action_mode_of(a),
				int(a.get("qty_units", 0)),
				int(a.get("safety_days", 0)),
				int(a.get("target_stock_units", 0)),
				"1" if bool(a.get("protect_cost_basis", false)) else "0",
				String(a.get("price_limit_text", "")),
			])
	return ";".join(parts)


func _default_auto_pause_empty() -> bool:
	if _session != null and _session.has_method("default_auto_pause_on_empty_loops"):
		return bool(_session.call("default_auto_pause_on_empty_loops"))
	return false


func _current_fleet_cargo_goods_map() -> Dictionary:
	var out: Dictionary = {}
	if _session == null or not _session.is_ready() or _fleet_id.is_empty():
		return out
	var w = _session.world()
	if w == null:
		return out
	var fl = w.fleet_registry().get_fleet(_fleet_id)
	if fl == null or fl.cargo_hold == null:
		return out
	var qs: int = maxi(1, _session.qty_scale())
	for gid_s in fl.cargo_hold.list_active_goods():
		var gid: String = String(gid_s)
		var q_raw: int = int(fl.cargo_hold.quantity_of(gid))
		if q_raw > 0:
			out[gid] = (q_raw + qs - 1) / qs
	return out


func _collect_incoming_goods_for_stop(stop_idx: int) -> Array:
	var incoming_gids: Array = []
	var n: int = _draft_stops.size()
	if n <= 0:
		return incoming_gids
	var si: int = clampi(stop_idx, 0, n - 1)
	# 彙總全航線所有其他站點之買入／裝船貨品（由前一站往回排序）
	for step in range(1, n):
		var other_idx: int = (si - step + n) % n
		for a_v in ((_draft_stops[other_idx] as Dictionary).get("actions", []) as Array):
			var a_d: Dictionary = a_v as Dictionary
			var at: String = String(a_d.get("action_type", ""))
			if at == AutoRoute.ACTION_BUY_FROM_MARKET or at == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
				var gid_in: String = String(a_d.get("good_id", ""))
				if not gid_in.is_empty() and not incoming_gids.has(gid_in):
					incoming_gids.append(gid_in)
	# 再補入當前船隊船艙內實存之非本站特產貨品
	var pid: String = String((_draft_stops[si] as Dictionary).get("port_id", ""))
	var p_opt: Dictionary = _find_port_opt(pid)
	var spec_set: Dictionary = {}
	for sp_v in (p_opt.get("specialty_goods", []) as Array):
		var sp_gid: String = String((sp_v as Dictionary).get("good_id", ""))
		if not sp_gid.is_empty():
			spec_set[sp_gid] = true
	var cargo_map: Dictionary = _current_fleet_cargo_goods_map()
	for cg_v in cargo_map.keys():
		var cg_id: String = String(cg_v)
		if not cg_id.is_empty() and not spec_set.has(cg_id) and not incoming_gids.has(cg_id):
			incoming_gids.append(cg_id)
	return incoming_gids


func _analyze_unsold_ballast_goods() -> Dictionary:
	var route_unsold: Array = []
	var cargo_unsold: Array = []
	var all_missing: Array = []
	var addable_at_cur: Array = []
	var n: int = _draft_stops.size()
	if n <= 0:
		return {
			"route_unsold": route_unsold,
			"cargo_unsold": cargo_unsold,
			"all_missing": all_missing,
			"addable_at_cur": addable_at_cur,
		}
	# 建立各站買入/裝船與賣出/卸棧集合
	var all_route_sold: Dictionary = {}
	var sold_by_stop: Array = []
	for i in range(n):
		var st_sold: Dictionary = {}
		for a_v in ((_draft_stops[i] as Dictionary).get("actions", []) as Array):
			var act: Dictionary = a_v as Dictionary
			var atype: String = String(act.get("action_type", ""))
			var gid: String = String(act.get("good_id", ""))
			if gid.is_empty():
				continue
			if atype == AutoRoute.ACTION_SELL_TO_MARKET or atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
				st_sold[gid] = true
				all_route_sold[gid] = true
		sold_by_stop.append(st_sold)
	# 檢測一：任一站點排有買入／裝船，在所有其他站點均無對應賣出／卸棧
	for i in range(n):
		for a_v in ((_draft_stops[i] as Dictionary).get("actions", []) as Array):
			var act: Dictionary = a_v as Dictionary
			var atype: String = String(act.get("action_type", ""))
			if atype != AutoRoute.ACTION_BUY_FROM_MARKET and atype != AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
				continue
			var gid: String = String(act.get("good_id", ""))
			if gid.is_empty() or route_unsold.has(gid):
				continue
			var has_other_exit: bool = false
			for j in range(n):
				if j == i:
					continue
				if (sold_by_stop[j] as Dictionary).has(gid):
					has_other_exit = true
					break
			if not has_other_exit:
				route_unsold.append(gid)
				if not all_missing.has(gid):
					all_missing.append(gid)
	# 檢測二：當前船艙內實存貨品，在全航線均未排入賣出／卸棧
	var cargo_map: Dictionary = _current_fleet_cargo_goods_map()
	for cg_v in cargo_map.keys():
		var cg_id: String = String(cg_v)
		if cg_id.is_empty() or all_route_sold.has(cg_id):
			continue
		if not cargo_unsold.has(cg_id):
			cargo_unsold.append(cg_id)
		if not all_missing.has(cg_id):
			all_missing.append(cg_id)
	var existing_at_cur: Dictionary = _stop_existing_goods_set()
	for mg_v in all_missing:
		var mg_id: String = String(mg_v)
		if not existing_at_cur.has(mg_id):
			addable_at_cur.append(mg_id)
	return {
		"route_unsold": route_unsold,
		"cargo_unsold": cargo_unsold,
		"all_missing": all_missing,
		"addable_at_cur": addable_at_cur,
	}


func _fleet_moored_warehouse_port_id() -> String:
	if _session == null or not _session.is_ready() or _fleet_id.is_empty():
		return ""
	var w = _session.world()
	if w == null:
		return ""
	var fl = w.fleet_registry().get_fleet(_fleet_id)
	if fl == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return ""
	var docked_pid: String = String(fl.current_port_id)
	if docked_pid.is_empty():
		return ""
	return docked_pid if _session.player_has_warehouse_at(docked_pid) else ""


func _fleet_moored_port_id() -> String:
	if _session == null or not _session.is_ready() or _fleet_id.is_empty():
		return ""
	var w = _session.world()
	if w == null:
		return ""
	var fl = w.fleet_registry().get_fleet(_fleet_id)
	if fl == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return ""
	return String(fl.current_port_id)


func _on_unload_ballast_to_warehouse_pressed() -> void:
	var docked_pid: String = _fleet_moored_warehouse_port_id()
	if docked_pid.is_empty() or _fleet_id.is_empty():
		return
	unload_non_route_cargo_requested.emit(_fleet_id, docked_pid)


func _on_sell_ballast_to_market_pressed() -> void:
	var docked_pid: String = _fleet_moored_port_id()
	if docked_pid.is_empty() or _fleet_id.is_empty():
		return
	sell_non_route_cargo_requested.emit(_fleet_id, docked_pid)


func _on_pause_to_manual_pressed() -> void:
	if _session == null or _fleet_id.is_empty():
		return
	var r: Dictionary = _session.execute_toggle_player_auto_route(_fleet_id, false)
	if bool(r.get("ok", false)):
		_draft_enabled = false
		_reload_from_session(true)
		_set_status("已暫停自動巡航，改由手動調度", false)
		world_state_mutated.emit("已暫停自動巡航轉手動")


func _update_ballast_warning() -> void:
	var wh_pid: String = _fleet_moored_warehouse_port_id()
	var moored_pid: String = _fleet_moored_port_id()
	var info: Dictionary = _analyze_unsold_ballast_goods() if not _draft_stops.is_empty() else {"route_unsold": [], "cargo_unsold": [], "addable_at_cur": []}
	var route_unsold: Array = info.get("route_unsold", []) as Array
	var cargo_unsold: Array = info.get("cargo_unsold", []) as Array
	var addable_at_cur: Array = info.get("addable_at_cur", []) as Array
	var e_loops: int = int(_last_data.get("consecutive_empty_loops", 0))
	var warn_thr: int = _session.empty_loop_warn_threshold() if (_session != null and _session.has_method("empty_loop_warn_threshold")) else 3
	var needs_rescue: bool = (not cargo_unsold.is_empty()) or (e_loops >= warn_thr)
	var show_rescue_btns: bool = needs_rescue or (not route_unsold.is_empty())
	if _btn_unload_ballast != null:
		_btn_unload_ballast.visible = show_rescue_btns
		_btn_unload_ballast.disabled = wh_pid.is_empty()
		if _btn_unload_ballast.visible:
			if not wh_pid.is_empty() and _session != null:
				_btn_unload_ballast.tooltip_text = "本隊停泊於「%s」（設有本號商棧），可將非排程餘貨免稅卸入商棧" % _session.node_name_zh(wh_pid)
			elif not moored_pid.is_empty() and _session != null:
				_btn_unload_ballast.tooltip_text = "本港（%s）未設本號商棧，靠泊設有商棧之港口後可免稅卸棧" % _session.node_name_zh(moored_pid)
			else:
				_btn_unload_ballast.tooltip_text = "本隊現正航行中或本港未設商棧，靠泊設有商棧之港口後可免稅卸棧"
		UIMotion.sync_button_state(_btn_unload_ballast)
	if _btn_sell_ballast != null:
		_btn_sell_ballast.visible = show_rescue_btns
		_btn_sell_ballast.disabled = moored_pid.is_empty()
		if _btn_sell_ballast.visible:
			if not moored_pid.is_empty() and _session != null:
				_btn_sell_ballast.tooltip_text = "於「%s」市集一次出清非排程餘貨，騰出艙容恢復周轉" % _session.node_name_zh(moored_pid)
			else:
				_btn_sell_ballast.tooltip_text = "本隊現正航行中，靠泊港口後即可一鍵出清非排程餘貨"
		UIMotion.sync_button_state(_btn_sell_ballast)
	if _btn_pause_manual != null:
		_btn_pause_manual.visible = bool(_last_data.get("enabled", false))
	if _ballast_warn_bar == null or _lbl_ballast_warn == null or _btn_fill_unsold_sell == null:
		return
	if _draft_stops.is_empty():
		_ballast_warn_bar.visible = false
		return
	if route_unsold.is_empty() and cargo_unsold.is_empty() and e_loops < warn_thr:
		_ballast_warn_bar.visible = false
		return
	var r_names: PackedStringArray = PackedStringArray()
	for gid_v in route_unsold:
		r_names.append(_session.good_name_zh(String(gid_v)) if _session != null else String(gid_v))
	var c_names: PackedStringArray = PackedStringArray()
	for gid_v in cargo_unsold:
		c_names.append(_session.good_name_zh(String(gid_v)) if _session != null else String(gid_v))
	var parts: PackedStringArray = PackedStringArray()
	if e_loops >= warn_thr:
		parts.append("連續 %d 圈未成交" % e_loops)
	if not r_names.is_empty():
		parts.append("%s未設賣出" % "、".join(r_names))
	if not c_names.is_empty():
		parts.append("艙內尚有%s" % "、".join(c_names))
	_lbl_ballast_warn.text = "提示：%s" % "、".join(parts)
	var all_unsold_pair: Array = []
	for gid_v in route_unsold:
		if not all_unsold_pair.has(String(gid_v)):
			all_unsold_pair.append(String(gid_v))
	for gid_v in cargo_unsold:
		if not all_unsold_pair.has(String(gid_v)):
			all_unsold_pair.append(String(gid_v))
	var can_pair_other: bool = (_draft_stops.size() >= 2 and not all_unsold_pair.is_empty())
	var can_fill: bool = (not addable_at_cur.is_empty()) or can_pair_other
	_btn_fill_unsold_sell.disabled = not can_fill
	if not addable_at_cur.is_empty():
		_btn_fill_unsold_sell.tooltip_text = "將以上 %d 項未排程賣出之貨品自動補入本站賣出排程" % addable_at_cur.size()
	elif can_pair_other:
		_btn_fill_unsold_sell.tooltip_text = "將以上 %d 項未配對貨品自動補入對端停靠站賣出排程" % all_unsold_pair.size()
	else:
		_btn_fill_unsold_sell.tooltip_text = "目前無可補齊之對端停靠站，請先新增第二座停靠港"
	_ballast_warn_bar.visible = true


func _on_fill_unsold_sell_pressed() -> void:
	if _draft_stops.is_empty():
		return
	var info: Dictionary = _analyze_unsold_ballast_goods()
	var addable: Array = info.get("addable_at_cur", []) as Array
	if not addable.is_empty():
		_quick_sell_goods(addable)
		AudioSvc.play_sfx_static("SFX_UI_Click")
		_set_status("已於本站補齊 %d 項未排程來貨與艙內餘貨自動賣出" % addable.size(), false)
		return
	var n: int = _draft_stops.size()
	if n < 2:
		_set_status("目前僅 1 座停靠站，請先新增對端停靠港後再補齊賣出", false)
		return
	var missing_all: Array = []
	for gv in (info.get("route_unsold", []) as Array):
		var gs: String = String(gv)
		if not gs.is_empty() and not missing_all.has(gs):
			missing_all.append(gs)
	for gv in (info.get("cargo_unsold", []) as Array):
		var gs: String = String(gv)
		if not gs.is_empty() and not missing_all.has(gs):
			missing_all.append(gs)
	if missing_all.is_empty():
		_set_status("所有已排程貨品皆已有賣出或卸棧去向", false)
		return
	var def_margin: int = int(_last_data.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS))
	var cur_si: int = clampi(_selected_stop_idx, 0, n - 1)
	var added_cnt: int = 0
	var added_names: PackedStringArray = PackedStringArray()
	for mg_v in missing_all:
		var gid: String = String(mg_v)
		var buy_stop_idx: int = -1
		for si in range(n):
			for a_v in ((_draft_stops[si] as Dictionary).get("actions", []) as Array):
				var ad: Dictionary = a_v as Dictionary
				var at: String = String(ad.get("action_type", ""))
				if String(ad.get("good_id", "")) == gid and (at == AutoRoute.ACTION_BUY_FROM_MARKET or at == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE):
					buy_stop_idx = si
					break
			if buy_stop_idx >= 0:
				break
		var target_si: int = -1
		for offset in range(1, n):
			var cand_si: int = ((buy_stop_idx if buy_stop_idx >= 0 else cur_si) + offset) % n
			var cand_acts: Array = (_draft_stops[cand_si] as Dictionary).get("actions", []) as Array
			var already_has_exit: bool = false
			for a_v in cand_acts:
				var ad: Dictionary = a_v as Dictionary
				var at: String = String(ad.get("action_type", ""))
				if String(ad.get("good_id", "")) == gid and (at == AutoRoute.ACTION_SELL_TO_MARKET or at == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE):
					already_has_exit = true
					break
			if not already_has_exit:
				target_si = cand_si
				break
		if target_si >= 0:
			var t_acts: Array = (_draft_stops[target_si] as Dictionary).get("actions", []) as Array
			t_acts.append({
				"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
				"good_id": gid,
				"mode": AutoRoute.ACTION_MODE_AUTO,
				"unlimited_qty": false,
				"qty_units": 0,
				"price_limit_text": "",
				"protect_cost_basis": false,
				"min_margin_bps": def_margin,
			})
			added_cnt += 1
			added_names.append(_session.good_name_zh(gid) if _session != null else gid)
	if added_cnt <= 0:
		_set_status("對端各站皆已包含上述貨品賣出或卸棧排程", false)
		return
	var saved_scrolls: Vector2i = _save_scroll_positions()
	_dirty = true
	AudioSvc.play_sfx_static("SFX_UI_Click")
	_render_stop_chain()
	_render_schedule_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_positions(saved_scrolls)
	_set_status("已自動於對端停靠站補齊 %d 項賣出排程（%s）" % [added_cnt, "、".join(added_names)], false)


func _stop_existing_goods_set(exclude_action_idx: int = -1) -> Dictionary:
	var out: Dictionary = {}
	if _draft_stops.is_empty():
		return out
	var si: int = clampi(_selected_stop_idx, 0, _draft_stops.size() - 1)
	var acts: Array = (_draft_stops[si] as Dictionary).get("actions", []) as Array
	for ai in range(acts.size()):
		if ai == exclude_action_idx:
			continue
		var gg: String = String((acts[ai] as Dictionary).get("good_id", ""))
		if not gg.is_empty():
			out[gg] = true
	return out


func _render_schedule_tab() -> void:
	if _lbl_stop_title == null:
		return
	if _opt_other_good != null and not _opt_other_good.get_popup().visible:
		var prev_sel_gid: String = ""
		if _opt_other_good.selected >= 0 and _opt_other_good.selected < _opt_other_good.item_count:
			prev_sel_gid = String(_opt_other_good.get_item_metadata(_opt_other_good.selected))
		var g_opts: Array = _last_data.get("good_options", []) as Array
		var used_set_top: Dictionary = _stop_existing_goods_set()
		_opt_other_good.clear()
		var first_avail_idx: int = -1
		var restored_idx: int = -1
		for i in range(g_opts.size()):
			var g: Dictionary = g_opts[i] as Dictionary
			var ggid: String = String(g["good_id"])
			var already_in: bool = used_set_top.has(ggid)
			_opt_other_good.add_item(("%s（已加入）" % String(g["name_zh"])) if already_in else String(g["name_zh"]))
			_opt_other_good.set_item_metadata(i, ggid)
			_opt_other_good.set_item_disabled(i, already_in)
			if not already_in:
				if first_avail_idx < 0:
					first_avail_idx = i
				if not prev_sel_gid.is_empty() and ggid == prev_sel_gid:
					restored_idx = i
		if restored_idx >= 0:
			_opt_other_good.select(restored_idx)
		elif first_avail_idx >= 0:
			_opt_other_good.select(first_avail_idx)

	var s_key: String = _compute_schedule_render_key()
	if s_key == _last_schedule_key:
		_refresh_quote_ref_bindings()
		_refresh_estimate_bindings()
		_update_ballast_warning()
		return
	_last_schedule_key = s_key
	_quote_ref_bindings.clear()
	_est_bindings.clear()

	if _draft_stops.is_empty():
		_last_quick_chip_key = ""
		_last_incoming_chip_key = ""
		_last_specialty_chip_key = ""
		_quick_chip_buttons.clear()
		_incoming_chip_buttons.clear()
		_specialty_chip_buttons.clear()
		if _chips_quick_row != null:
			_clear_container(_chips_quick_row)
		_clear_container(_upper_zone_vbox)
		_clear_container(_lower_zone_vbox)
		_upper_zone_vbox.custom_minimum_size.y = 0.0
		_lower_zone_vbox.custom_minimum_size.y = 0.0
		_lbl_stop_title.text = "尚未加入停靠站"
		_lbl_stop_meta.text = "請點擊左欄海圖港口排入至少 2 站"
		_lbl_cargo_est.text = "預估裝艙：0 格（總容 %d 格，滿載 0%%）" % int(_last_data.get("cargo_cap_int", 0))
		_lbl_cargo_warn.text = ""
		_update_ballast_warning()
		return

	_selected_stop_idx = clampi(_selected_stop_idx, 0, _draft_stops.size() - 1)
	var st: Dictionary = _draft_stops[_selected_stop_idx] as Dictionary
	var pid: String = String(st.get("port_id", ""))
	var p_opt: Dictionary = _find_port_opt(pid)
	var has_wh: bool = bool(p_opt.get("has_warehouse", false))
	_lbl_stop_title.text = "第 %d 站：%s" % [_selected_stop_idx + 1, _session.node_name_zh(pid)]
	_lbl_stop_meta.text = "商稅 %s，%s" % [String(p_opt.get("effective_tax_text", "0.00%")), ("已設商棧" if has_wh else "未設商棧")]

	_btn_add_unload.disabled = not has_wh
	_btn_add_unload.tooltip_text = "" if has_wh else "本港未設自家商棧，無法卸棧"
	_btn_add_load.disabled = not has_wh
	_btn_add_load.tooltip_text = "" if has_wh else "本港未設自家商棧，無法裝船"

	# 單行「小圖示＋短名」快捷加貨條（整合上站來貨＋本站特產）
	var incoming_gids: Array = _collect_incoming_goods_for_stop(_selected_stop_idx)
	var specs: Array = (p_opt.get("specialty_goods", []) as Array).slice(0, 6)
	var inc_id_parts: PackedStringArray = PackedStringArray()
	for g_in0 in incoming_gids:
		inc_id_parts.append(String(g_in0))
	var spec_id_parts: PackedStringArray = PackedStringArray()
	for sp_k in specs:
		spec_id_parts.append(String((sp_k as Dictionary).get("good_id", "")))
	var quick_key: String = "%s|%s|%s" % [pid, ",".join(inc_id_parts), ",".join(spec_id_parts)]
	var used_now: Dictionary = _stop_existing_goods_set()
	if quick_key != _last_quick_chip_key and _chips_quick_row != null:
		_last_quick_chip_key = quick_key
		_quick_chip_buttons.clear()
		_incoming_chip_buttons.clear()
		_specialty_chip_buttons.clear()
		_clear_container(_chips_quick_row)
		for g_in in incoming_gids:
			var g_s: String = String(g_in)
			var g_nm: String = _session.good_name_zh(g_s)
			var cb := _make_btn("ChipSell_%s" % g_s, g_nm, 0.0, 26.0, false, func() -> void: _quick_sell_goods([g_s]))
			cb.icon = _assets.get_good_texture(g_s)
			cb.expand_icon = true
			cb.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_secondary_button(cb, [6, 2])
			cb.add_theme_color_override("font_color", Color("#F8DFD6"))
			_chips_quick_row.add_child(cb)
			_quick_chip_buttons.append({"kind": "sell", "good_id": g_s, "btn": cb})
		for sp_v in specs:
			var sp: Dictionary = sp_v as Dictionary
			var sp_gid: String = String(sp.get("good_id", ""))
			var sp_nm: String = String(sp.get("name_zh", sp_gid))
			var sb := _make_btn("ChipBuy_%s" % sp_gid, sp_nm, 0.0, 26.0, false, func() -> void: _quick_buy_good(sp_gid))
			sb.icon = _assets.get_good_texture(sp_gid)
			sb.expand_icon = true
			sb.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_secondary_button(sb, [6, 2])
			sb.add_theme_color_override("font_color", Color("#EDF5E8"))
			_chips_quick_row.add_child(sb)
			_quick_chip_buttons.append({"kind": "buy", "good_id": sp_gid, "btn": sb})
	for q_entry_v in _quick_chip_buttons:
		var q_entry: Dictionary = q_entry_v as Dictionary
		var q_btn: Button = q_entry.get("btn", null) as Button
		if q_btn == null or not is_instance_valid(q_btn):
			continue
		var q_gid: String = String(q_entry.get("good_id", ""))
		var q_kind: String = String(q_entry.get("kind", "buy"))
		if used_now.has(q_gid):
			q_btn.tooltip_text = "此貨已在本站排程中"
		elif q_kind == "sell":
			q_btn.tooltip_text = "上站來貨：點擊加入自動賣出排程"
		else:
			q_btn.tooltip_text = "本站特產：點擊加入自動買入排程"
		UIMotion.sync_button_state(q_btn)

	# 暫鎖上下區高度避免 _clear_container 導致單幀塌陷與捲軸跳動
	_zone_min_hold_gen += 1
	var my_zone_gen: int = _zone_min_hold_gen
	if _upper_zone_vbox.size.y > 0.0:
		_upper_zone_vbox.custom_minimum_size.y = maxf(_upper_zone_vbox.custom_minimum_size.y, _upper_zone_vbox.size.y)
	if _lower_zone_vbox.size.y > 0.0:
		_lower_zone_vbox.custom_minimum_size.y = maxf(_lower_zone_vbox.custom_minimum_size.y, _lower_zone_vbox.size.y)
	_clear_container(_upper_zone_vbox)
	_clear_container(_lower_zone_vbox)

	# 預先向核心查詢當下迷霧視野的單站動態預估（與實跑共用同一引擎）
	var est_res: Dictionary = _session.estimate_auto_route_stop_plan(_fleet_id, get_draft_snapshot(), _selected_stop_idx) if _session != null else {}
	var plans: Array = est_res.get("action_plans", []) as Array

	# 上下雙區嚴格分流：上區「市集買賣」、下區「棧房調撥」
	var actions: Array = st.get("actions", []) as Array
	var mkt_cnt: int = 0
	var wh_cnt: int = 0
	var est_load_cells: int = 0
	var cap_int: int = int(_last_data.get("cargo_cap_int", 1))
	for a_idx in range(actions.size()):
		var act: Dictionary = actions[a_idx] as Dictionary
		var atype: String = String(act.get("action_type", ""))
		var plan_d: Dictionary = (plans[a_idx] as Dictionary) if a_idx < plans.size() else {}
		var row_ctrl: Control = _build_action_row(_selected_stop_idx, a_idx, act, pid, has_wh, plan_d)
		if atype == AutoRoute.ACTION_BUY_FROM_MARKET or atype == AutoRoute.ACTION_SELL_TO_MARKET:
			_upper_zone_vbox.add_child(row_ctrl)
			mkt_cnt += 1
		else:
			_lower_zone_vbox.add_child(row_ctrl)
			wh_cnt += 1
		if atype == AutoRoute.ACTION_BUY_FROM_MARKET or atype == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
			est_load_cells += int(plan_d.get("estimated_slots", 0))
	if mkt_cnt == 0:
		var empty_mkt_btn := _make_btn("BtnEmptyAddMarket", "+ 新增市集買賣", 148.0, 28.0, false, func() -> void: _add_typed_action(AutoRoute.ACTION_BUY_FROM_MARKET))
		empty_mkt_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		_tb.style_compact_secondary_button(empty_mkt_btn, [8, 3])
		_upper_zone_vbox.add_child(empty_mkt_btn)
	if wh_cnt == 0:
		var empty_wh_btn := _make_btn("BtnEmptyAddWarehouse", "+ 新增棧房調撥", 148.0, 28.0, false, func() -> void: _add_typed_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE))
		empty_wh_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		empty_wh_btn.disabled = not has_wh
		empty_wh_btn.tooltip_text = "" if has_wh else "本港未設自家商棧，無法調撥"
		_tb.style_compact_secondary_button(empty_wh_btn, [8, 3])
		_lower_zone_vbox.add_child(empty_wh_btn)

	call_deferred("_release_zone_min_heights", my_zone_gen)
	_update_cargo_est_bar(est_load_cells, cap_int, est_res)
	_update_ballast_warning()


func _build_mode_capsule(stop_idx: int, action_idx: int, atype: String, cur_mode: String) -> HBoxContainer:
	var cap := HBoxContainer.new()
	cap.name = "ModeCapsule_%d_%d" % [stop_idx, action_idx]
	cap.add_theme_constant_override("separation", 2)
	var auto_tip: String = "依下游已知情報缺口與本號工坊水位自動算量"
	if atype == AutoRoute.ACTION_BUY_FROM_MARKET:
		auto_tip = "掌櫃僅於本港市價低於划算門檻時買進，一旦買至市價漲達門檻或觸及智慧留艙上限即自動停手，絕不追高買貴"
	elif atype == AutoRoute.ACTION_SELL_TO_MARKET:
		auto_tip = "未勾選保本底線時依市價與市場吸收上限賣出，允許止損出清避免壓艙卡死；勾選保本底線則低於成本停售，尾貨留艙帶往下一站續賣"
	var modes: Array = [
		[AutoRoute.ACTION_MODE_AUTO, "自動", auto_tip],
		[AutoRoute.ACTION_MODE_FIXED, "定量", "手動鎖定單次固定整數件數（依設定件數執行）"],
		[AutoRoute.ACTION_MODE_FULL, _full_mode_label(atype), (
			"裝滿剩餘艙容（多站航線可能佔滿後續站點艙位）"
			if (atype == AutoRoute.ACTION_BUY_FROM_MARKET or atype == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE)
			else ("全賣船上可售貨量（仍自動保護下游棧房原料）" if atype == AutoRoute.ACTION_SELL_TO_MARKET else "將船上該貨全數卸入本港商棧")
		)],
	]
	for item_v in modes:
		var item: Array = item_v as Array
		var m_code: String = String(item[0])
		var m_lbl: String = String(item[1])
		var m_tip: String = String(item[2])
		var is_act: bool = (m_code == cur_mode)
		var btn := Button.new()
		btn.name = "BtnMode_%s_%d_%d" % [m_code, stop_idx, action_idx]
		btn.text = m_lbl
		btn.tooltip_text = m_tip
		btn.custom_minimum_size = Vector2(46.0, 26.0)
		btn.focus_mode = Control.FOCUS_NONE
		btn.add_theme_font_size_override("font_size", 14)
		btn.add_theme_constant_override("outline_size", 0)
		var plate: String = "UI_Tab_Active_Bronze" if is_act else "UI_Tab_Inactive_WoodWell"
		var norm_sb: StyleBoxTexture = _assets.build_configured_stylebox(plate, [6, 6, 3, 3], UIMotion.MODULATE_NORMAL)
		var hov_sb: StyleBoxTexture = _assets.build_configured_stylebox(plate, [6, 6, 3, 3], UIMotion.MODULATE_HOVER)
		var fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB")) if is_act else _assets.color_of("wood_well_text", Color("#EDE4D3"))
		btn.add_theme_stylebox_override("normal", norm_sb)
		btn.add_theme_stylebox_override("hover", hov_sb)
		btn.add_theme_stylebox_override("pressed", norm_sb)
		btn.add_theme_color_override("font_color", fg)
		btn.add_theme_color_override("font_hover_color", fg)
		btn.add_theme_color_override("font_pressed_color", fg)
		btn.add_theme_font_override("font", _tb.bold_font() if is_act else _tb.body_font())
		UIMotion.attach_button_feedback(btn)
		UIMotion.set_button_sfx(btn, "")
		btn.pressed.connect(func() -> void:
			var d: Dictionary = _draft_stops[stop_idx]["actions"][action_idx] as Dictionary
			if _action_mode_of(d) == m_code:
				return
			d["mode"] = m_code
			d["unlimited_qty"] = (m_code == AutoRoute.ACTION_MODE_FULL)
			if m_code == AutoRoute.ACTION_MODE_FIXED and int(d.get("qty_units", 0)) <= 0:
				d["qty_units"] = DEFAULT_STOP_ACTION_QTY_UNITS
			_dirty = true
			AudioSvc.play_sfx_static("SFX_UI_Click")
			_render_schedule_tab())
		cap.add_child(btn)
	return cap


func _format_limit_price_2dec(raw_txt: String) -> String:
	var s: String = raw_txt.strip_edges()
	if s.is_empty():
		return ""
	if not s.is_valid_float():
		return s
	var neg: bool = s.begins_with("-")
	if neg:
		s = s.substr(1)
	var dot: int = s.find(".")
	if dot < 0:
		return ("%s%s.00" % ["-" if neg else "", s])
	var int_part: String = s.substr(0, dot)
	var frac_part: String = s.substr(dot + 1)
	if int_part.is_empty():
		int_part = "0"
	if frac_part.length() == 0:
		frac_part = "00"
	elif frac_part.length() == 1:
		frac_part += "0"
	else:
		frac_part = frac_part.substr(0, 2)
	return "%s%s.%s" % ["-" if neg else "", int_part, frac_part]


func _build_action_row(stop_idx: int, action_idx: int, act: Dictionary, port_id: String, has_wh: bool, plan_d: Dictionary = {}) -> PanelContainer:
	var atype: String = String(act.get("action_type", AutoRoute.ACTION_BUY_FROM_MARKET))
	var gid: String = String(act.get("good_id", ""))
	var mode: String = _action_mode_of(act)
	var is_market: bool = (atype == AutoRoute.ACTION_BUY_FROM_MARKET or atype == AutoRoute.ACTION_SELL_TO_MARKET)
	var is_wh: bool = not is_market

	var card := PanelContainer.new()
	card.name = "ActionRow_%d_%d" % [stop_idx, action_idx]
	card.custom_minimum_size = Vector2(0.0, 34.0)
	card.add_theme_stylebox_override("panel", _make_empty_pad_style(4, 3))
	if is_wh and not has_wh:
		card.modulate = Color(1.0, 1.0, 1.0, 0.45)
		card.tooltip_text = "本港未設自家商棧，執行時將安全略過"

	var hb := HBoxContainer.new()
	hb.custom_minimum_size = Vector2(0.0, 28.0)
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	hb.add_theme_constant_override("separation", 6)
	card.add_child(hb)

	# 1. 單字朱文／墨印動作章（買／賣／取／存）
	var stamp_ch: String = "買"
	var stamp_col: Color = Color("#26593C")
	var stamp_tip: String = "市集買入"
	if atype == AutoRoute.ACTION_SELL_TO_MARKET:
		stamp_ch = "賣"
		stamp_col = INK_DANGER
		stamp_tip = "市集賣出"
	elif atype == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE:
		stamp_ch = "取"
		stamp_col = INK_BRONZE
		stamp_tip = "商棧裝船"
	elif atype == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE:
		stamp_ch = "存"
		stamp_col = INK_SUB
		stamp_tip = "卸入商棧"
	var stamp := ActionStampGlyph.new()
	stamp.name = "Stamp_%d_%d" % [stop_idx, action_idx]
	stamp.setup(stamp_ch, stamp_col, _tb.bold_font())
	stamp.tooltip_text = stamp_tip
	hb.add_child(stamp)

	# 2. 貨品 24px 圖示＋短名下拉
	var good_ico := TextureRect.new()
	good_ico.texture = _assets.get_good_texture(gid)
	good_ico.custom_minimum_size = Vector2(24.0, 24.0)
	good_ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	good_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	good_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	good_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	good_ico.add_to_group("ui_decorative")
	hb.add_child(good_ico)

	var opt_good := OptionButton.new()
	opt_good.custom_minimum_size = Vector2(92.0, 26.0)
	opt_good.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(opt_good)
	var g_opts: Array = _last_data.get("good_options", []) as Array
	var used_other: Dictionary = _stop_existing_goods_set(action_idx)
	for gi in range(g_opts.size()):
		var gd: Dictionary = g_opts[gi] as Dictionary
		var gg_id: String = String(gd["good_id"])
		var dup_in_stop: bool = used_other.has(gg_id)
		opt_good.add_item(("%s（已加）" % String(gd["name_zh"])) if dup_in_stop else String(gd["name_zh"]))
		opt_good.set_item_metadata(gi, gg_id)
		opt_good.set_item_disabled(gi, dup_in_stop)
		if gg_id == gid:
			opt_good.select(gi)
	opt_good.item_selected.connect(func(i: int) -> void:
		var picked: String = String(opt_good.get_item_metadata(i))
		if _stop_existing_goods_set(action_idx).has(picked):
			return
		(_draft_stops[stop_idx]["actions"][action_idx] as Dictionary)["good_id"] = picked
		_dirty = true
		_render_schedule_tab())
	hb.add_child(opt_good)

	# 3. 精簡模式切換（自動、定量、裝滿/全賣/全卸）＋ 定量同行輸入框
	hb.add_child(_build_mode_capsule(stop_idx, action_idx, atype, mode))

	if mode == AutoRoute.ACTION_MODE_FIXED:
		var e_qty := LineEdit.new()
		e_qty.name = "EditFixedQty_%d_%d" % [stop_idx, action_idx]
		e_qty.custom_minimum_size = Vector2(52.0, 26.0)
		e_qty.max_length = QTY_INPUT_MAX_CHARS
		e_qty.text = str(maxi(1, int(act.get("qty_units", DEFAULT_STOP_ACTION_QTY_UNITS))))
		_tb.apply_numeric_font(e_qty)
		e_qty.text_changed.connect(func(t: String) -> void:
			(_draft_stops[stop_idx]["actions"][action_idx] as Dictionary)["qty_units"] = clampi(int(t), 1, MAX_ACTION_QTY_UNITS)
			_dirty = true)
		hb.add_child(e_qty)

	# 4. 精簡預估（嚴格零斜線、零 ×N）
	var est_lbl: Label = null
	if mode == AutoRoute.ACTION_MODE_AUTO:
		var est_q: int = int(plan_d.get("estimated_qty", 0))
		est_lbl = _make_label("預估 %d 件" % est_q, 12, INK_SUB if est_q <= 0 else INK_DARK, true)
		est_lbl.name = "EstLabel_%d_%d" % [stop_idx, action_idx]
		est_lbl.custom_minimum_size = Vector2(76.0, 0.0)
		est_lbl.tooltip_text = _clean_sep(String(plan_d.get("reason_tooltip", "")))
		est_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		hb.add_child(est_lbl)
		_est_bindings.append({"action_idx": action_idx, "label": est_lbl})
	elif mode == AutoRoute.ACTION_MODE_FULL:
		var full_hint: String = "裝滿餘艙" if (atype == AutoRoute.ACTION_BUY_FROM_MARKET or atype == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE) else ("全賣可售" if atype == AutoRoute.ACTION_SELL_TO_MARKET else "全卸現貨")
		est_lbl = _make_label(full_hint, 12, INK_SUB)
		est_lbl.custom_minimum_size = Vector2(64.0, 0.0)
		est_lbl.tooltip_text = _clean_sep(String(plan_d.get("reason_tooltip", "")))
		est_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		hb.add_child(est_lbl)

	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(sp)

	# 5. 行內限價框（市集買賣適用，空值顯示淡墨「市價」，有值固定 0.00）＋ UIBeadGauge
	if is_market:
		var e_px := LineEdit.new()
		e_px.name = "EditLimitPx_%d_%d" % [stop_idx, action_idx]
		e_px.custom_minimum_size = Vector2(74.0, 26.0)
		e_px.max_length = PRICE_INPUT_MAX_CHARS
		e_px.placeholder_text = "市價"
		e_px.tooltip_text = "留空依市價成交；填入銀兩即為最高買價" if atype == AutoRoute.ACTION_BUY_FROM_MARKET else "留空依市價成交；填入銀兩即為最低賣價"
		var init_px: String = String(act.get("price_limit_text", ""))
		e_px.text = _format_limit_price_2dec(init_px) if not init_px.strip_edges().is_empty() else ""
		var px_sb := StyleBoxFlat.new()
		px_sb.bg_color = Color(0.93, 0.89, 0.82, 1.0)
		px_sb.border_color = Color(0.55, 0.45, 0.34, 0.85)
		px_sb.set_border_width_all(1)
		px_sb.set_corner_radius_all(2)
		px_sb.content_margin_left = 5.0
		px_sb.content_margin_right = 5.0
		px_sb.content_margin_top = 1.0
		px_sb.content_margin_bottom = 1.0
		e_px.add_theme_stylebox_override("normal", px_sb)
		var px_f := px_sb.duplicate() as StyleBoxFlat
		px_f.bg_color = Color(0.97, 0.94, 0.89, 1.0)
		px_f.border_color = INK_BRONZE
		e_px.add_theme_stylebox_override("focus", px_f)
		e_px.add_theme_color_override("font_color", INK_DARK)
		e_px.add_theme_color_override("font_placeholder_color", Color("#7C6D5E"))
		e_px.alignment = HORIZONTAL_ALIGNMENT_RIGHT
		_tb.apply_numeric_font(e_px)
		e_px.text_changed.connect(func(t: String) -> void:
			(_draft_stops[stop_idx]["actions"][action_idx] as Dictionary)["price_limit_text"] = t
			_dirty = true)
		var commit_px: Callable = func() -> void:
			var fmt: String = _format_limit_price_2dec(e_px.text)
			if fmt != e_px.text:
				e_px.text = fmt
				(_draft_stops[stop_idx]["actions"][action_idx] as Dictionary)["price_limit_text"] = fmt
		e_px.focus_exited.connect(commit_px)
		e_px.text_submitted.connect(func(_t: String) -> void: commit_px.call())
		hb.add_child(e_px)

		var qref: Dictionary = _session.auto_route_quote_reference(port_id, gid)
		var bg: UIBeadGauge = null
		if bool(qref.get("has_bead", false)):
			bg = UIBeadGauge.new()
			bg.setup(_assets, _tb, int(qref.get("bead_pct", 50)), 4, 12)
			bg.set_value_pct(int(qref.get("bead_pct", 50)), "")
			bg.tooltip_text = _clean_sep(String(qref.get("label", "")))
			bg.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hb.add_child(bg)
		_quote_ref_bindings.append({
			"port_id": port_id,
			"good_id": gid,
			"bead": bg,
		})
	else:
		var wh_tip_s: String = _clean_sep(String(plan_d.get("reason_tooltip", "")))
		if not wh_tip_s.is_empty():
			card.tooltip_text = wh_tip_s

	# 6. 古風單字刪除鈕「刪」
	var btn_rm := _make_btn("BtnRmAct_%d_%d" % [stop_idx, action_idx], "刪", 34.0, 26.0, false, func() -> void: remove_action(stop_idx, action_idx))
	btn_rm.add_theme_font_size_override("font_size", 14)
	hb.add_child(btn_rm)

	return card


func _render_logs_and_pnl(data: Dictionary) -> void:
	if _logs_vbox == null or _income_stmt == null:
		return
	var logs: Array = data.get("recent_logs", []) as Array
	if _log_empty_box != null:
		_log_empty_box.visible = logs.is_empty()
	_log_empty_lbl.visible = logs.is_empty()
	while _log_rows_pool.size() < logs.size():
		var rl := _make_label("", 12, INK_DARK)
		rl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_logs_vbox.add_child(rl)
		_log_rows_pool.append(rl)
	for i in range(_log_rows_pool.size()):
		var lbl: Label = _log_rows_pool[i] as Label
		if i < logs.size():
			lbl.visible = true
			lbl.text = _clean_sep(String((logs[i] as Dictionary).get("summary_text", "")))
		else:
			lbl.visible = false

	var pnl: Dictionary = data.get("route_pnl_bucket", {}) as Dictionary
	var rev_r: int = int(pnl.get("revenue_raw", 0))
	var cogs_r: int = int(pnl.get("cogs_raw", 0))
	var gp_r: int = int(pnl.get("gross_profit_raw", 0))
	var opex_r: int = int(pnl.get("operating_expenses_raw", 0))
	var net_r: int = int(pnl.get("operating_net_profit_raw", 0))
	var loops: int = int(pnl.get("completed_loops", 0))
	_income_stmt.update_expense_breakdown([
		{"label": "交易商稅", "value_text": "%s 兩" % _session.format_money_raw(int(pnl.get("trade_tax_raw", 0)), 2)},
		{"label": "水手日薪", "value_text": "%s 兩" % _session.format_money_raw(int(pnl.get("sailor_wages_raw", 0)), 2)},
		{"label": "船塢維修", "value_text": "%s 兩" % _session.format_money_raw(int(pnl.get("hull_repair_raw", 0)), 2)},
		{"label": "水手募費", "value_text": "%s 兩" % _session.format_money_raw(int(pnl.get("sailor_recruitment_raw", 0)), 2)},
		{"label": "軍械補給", "value_text": "%s 兩" % _session.format_money_raw(int(pnl.get("armory_supply_raw", 0)), 2)},
		{"label": "駁船規費", "value_text": "%s 兩" % _session.format_money_raw(int(pnl.get("lighterage_raw", 0)), 2)},
	])
	_income_stmt.update_values(
		"%s 兩" % _session.format_money_raw(rev_r, 2),
		"%s 兩" % _session.format_money_raw(cogs_r, 2),
		"%s 兩" % _session.format_signed_money_raw(gp_r, 2),
		"%s 兩" % _session.format_money_raw(opex_r, 2),
		"本航線累計營業費用明細",
		"%s 兩" % _session.format_signed_money_raw(net_r, 2),
		1 if net_r > 0 else (-1 if net_r < 0 else 0),
		"%d 圈" % loops,
		1 if gp_r > 0 else (-1 if gp_r < 0 else 0)
	)


# ---------------------------------------------------------------- 互動與草稿操作

func _find_port_opt(pid: String) -> Dictionary:
	for p_v in (_last_data.get("port_options", []) as Array):
		var p: Dictionary = p_v as Dictionary
		if String(p.get("city_id", "")) == pid:
			return p
	return {}


func _quick_sell_goods(gids: Array) -> void:
	if _draft_stops.is_empty():
		return
	var acts: Array = _draft_stops[_selected_stop_idx]["actions"] as Array
	var existing_goods: Dictionary = _stop_existing_goods_set()
	var added_cnt: int = 0
	for g_v in gids:
		var gid: String = String(g_v)
		if gid.is_empty() or existing_goods.has(gid):
			continue
		existing_goods[gid] = true
		acts.append({
			"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
			"good_id": gid,
			"mode": AutoRoute.ACTION_MODE_AUTO,
			"unlimited_qty": false,
			"qty_units": 0,
			"price_limit_text": "",
			"protect_cost_basis": false,
			"min_margin_bps": int(_last_data.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS)),
		})
		added_cnt += 1
	if added_cnt <= 0:
		_set_status("所選貨品已存在於本站排程中", false)
		return
	var saved_scrolls: Vector2i = _save_scroll_positions()
	_dirty = true
	_render_stop_chain()
	_render_schedule_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_positions(saved_scrolls)


func _quick_buy_good(gid: String) -> void:
	if _draft_stops.is_empty() or gid.is_empty():
		return
	if _stop_existing_goods_set().has(gid):
		_set_status("該貨品已存在於本站排程中", false)
		return
	var saved_scrolls: Vector2i = _save_scroll_positions()
	(_draft_stops[_selected_stop_idx]["actions"] as Array).append({
		"action_type": AutoRoute.ACTION_BUY_FROM_MARKET,
		"good_id": gid,
		"mode": AutoRoute.ACTION_MODE_AUTO,
		"unlimited_qty": false,
		"qty_units": 0,
		"price_limit_text": "",
		"protect_cost_basis": false,
		"min_margin_bps": int(_last_data.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS)),
	})
	_dirty = true
	_render_stop_chain()
	_render_schedule_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_positions(saved_scrolls)


func _apply_smart_buy_qty(stop_idx: int, action_idx: int) -> void:
	if _session == null or stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = _draft_stops[stop_idx]["actions"] as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	var d: Dictionary = acts[action_idx] as Dictionary
	d["mode"] = AutoRoute.ACTION_MODE_AUTO
	d["unlimited_qty"] = false
	_dirty = true
	AudioSvc.play_sfx_static("SFX_UI_Click")
	_render_schedule_tab()
	_set_status("已切換為自動動態算量", false)


func _apply_workshop_raw_floor(stop_idx: int, action_idx: int, reserve_units: int) -> void:
	if stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = _draft_stops[stop_idx]["actions"] as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	var d: Dictionary = acts[action_idx] as Dictionary
	d["mode"] = AutoRoute.ACTION_MODE_AUTO
	d["keep_floor_enabled"] = true
	d["keep_floor_units"] = maxi(1, reserve_units)
	_dirty = true
	AudioSvc.play_sfx_static("SFX_UI_Click")
	_render_schedule_tab()
	_set_status("已切換自動模式並保留工坊原料底倉：%d 件" % maxi(1, reserve_units), false)


func _on_quick_sell_non_specialty() -> void:
	if _draft_stops.is_empty():
		return
	var si: int = clampi(_selected_stop_idx, 0, _draft_stops.size() - 1)
	var st: Dictionary = _draft_stops[si] as Dictionary
	var cur_pid: String = String(st.get("port_id", ""))
	var p_opt: Dictionary = _find_port_opt(cur_pid)
	var spec_set: Dictionary = {}
	for sp_v in (p_opt.get("specialty_goods", []) as Array):
		spec_set[String((sp_v as Dictionary).get("good_id", ""))] = true

	var acts: Array = st["actions"] as Array
	var existing_goods: Dictionary = _stop_existing_goods_set()
	var g_opts: Array = _last_data.get("good_options", []) as Array
	var to_add: Array = []
	for g_v in g_opts:
		var gid: String = String((g_v as Dictionary).get("good_id", ""))
		if gid.is_empty() or spec_set.has(gid) or existing_goods.has(gid) or to_add.has(gid):
			continue
		to_add.append(gid)

	if to_add.is_empty():
		_set_status("所有非特產商品皆已在排程中", false)
		return
	var def_margin: int = int(_last_data.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS))
	for gid_v in to_add:
		acts.append({
			"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
			"good_id": String(gid_v),
			"mode": AutoRoute.ACTION_MODE_AUTO,
			"unlimited_qty": false,
			"qty_units": 0,
			"price_limit_text": "",
			"protect_cost_basis": false,
			"min_margin_bps": def_margin,
		})
	var saved_scrolls: Vector2i = _save_scroll_positions()
	_dirty = true
	AudioSvc.play_sfx_static("SFX_UI_Click")
	_render_stop_chain()
	_render_schedule_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_positions(saved_scrolls)
	_set_status("已補齊 %d 項非特產自動賣出排程" % to_add.size(), false)


func _on_quick_buy_local_specialties() -> void:
	if _draft_stops.is_empty() or _session == null:
		return
	var si: int = clampi(_selected_stop_idx, 0, _draft_stops.size() - 1)
	var st: Dictionary = _draft_stops[si] as Dictionary
	var acts: Array = st["actions"] as Array
	var sell_goods: Dictionary = {}
	var buy_goods: Dictionary = {}
	var wh_goods: Dictionary = {}
	for a_v in acts:
		var a_d: Dictionary = a_v as Dictionary
		var gid_a: String = String(a_d.get("good_id", ""))
		if gid_a.is_empty():
			continue
		var at: String = String(a_d.get("action_type", ""))
		if at == AutoRoute.ACTION_SELL_TO_MARKET:
			sell_goods[gid_a] = true
		elif at == AutoRoute.ACTION_BUY_FROM_MARKET:
			buy_goods[gid_a] = true
		else:
			wh_goods[gid_a] = true

	var cur_pid: String = String(st.get("port_id", ""))
	var p_opt: Dictionary = _find_port_opt(cur_pid)
	var specs: Array = p_opt.get("specialty_goods", []) as Array
	var seen: Dictionary = {}
	var to_add: Array = []
	var skipped_sell_names: PackedStringArray = PackedStringArray()
	var skipped_buy_names: PackedStringArray = PackedStringArray()
	var skipped_wh_names: PackedStringArray = PackedStringArray()
	for sp_v in specs:
		var sp_d: Dictionary = sp_v as Dictionary
		var gid: String = String(sp_d.get("good_id", ""))
		if gid.is_empty() or seen.has(gid):
			continue
		seen[gid] = true
		var g_nm: String = String(sp_d.get("name_zh", "")).strip_edges()
		if g_nm.is_empty():
			g_nm = _session.good_name_zh(gid)
		if sell_goods.has(gid):
			skipped_sell_names.append(g_nm)
		elif buy_goods.has(gid):
			skipped_buy_names.append(g_nm)
		elif wh_goods.has(gid):
			skipped_wh_names.append(g_nm)
		else:
			to_add.append(gid)

	if seen.is_empty():
		var empty_fb: String = "本站暫無可加入之特產"
		_set_quick_buy_feedback(empty_fb, INK_SUB)
		_set_status(empty_fb, false)
		return

	var def_margin: int = int(_last_data.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS))
	for gid_v in to_add:
		acts.append({
			"action_type": AutoRoute.ACTION_BUY_FROM_MARKET,
			"good_id": String(gid_v),
			"mode": AutoRoute.ACTION_MODE_AUTO,
			"unlimited_qty": false,
			"qty_units": 0,
			"price_limit_text": "",
			"protect_cost_basis": false,
			"min_margin_bps": def_margin,
		})
	var paired_cnt: int = 0
	var to_pair_goods: Array = []
	for gv_n in to_add:
		to_pair_goods.append(String(gv_n))
	for gid_ex in buy_goods.keys():
		var gs_ex: String = String(gid_ex)
		if seen.has(gs_ex) and not to_pair_goods.has(gs_ex):
			to_pair_goods.append(gs_ex)
	if _draft_stops.size() >= 2:
		var next_si: int = (si + 1) % _draft_stops.size()
		var next_acts: Array = (_draft_stops[next_si] as Dictionary).get("actions", []) as Array
		for gid_v in to_pair_goods:
			var gid_p: String = String(gid_v)
			var already_exit: bool = false
			for s_check in range(_draft_stops.size()):
				if s_check == si:
					continue
				for a_v in ((_draft_stops[s_check] as Dictionary).get("actions", []) as Array):
					var ad: Dictionary = a_v as Dictionary
					var at_c: String = String(ad.get("action_type", ""))
					if String(ad.get("good_id", "")) == gid_p and (at_c == AutoRoute.ACTION_SELL_TO_MARKET or at_c == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE):
						already_exit = true
						break
				if already_exit:
					break
			if not already_exit:
				next_acts.append({
					"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
					"good_id": gid_p,
					"mode": AutoRoute.ACTION_MODE_AUTO,
					"unlimited_qty": false,
					"qty_units": 0,
					"price_limit_text": "",
					"protect_cost_basis": false,
					"min_margin_bps": def_margin,
				})
				paired_cnt += 1

	if to_add.is_empty() and paired_cnt == 0:
		var all_skip_fb: String = ""
		if not skipped_sell_names.is_empty() and skipped_buy_names.is_empty() and skipped_wh_names.is_empty():
			all_skip_fb = "本站特產（%s）已排入賣出，故未重複加入買入" % "、".join(skipped_sell_names)
		elif not skipped_buy_names.is_empty() and skipped_sell_names.is_empty() and skipped_wh_names.is_empty():
			all_skip_fb = "本站特產（%s）已在買單排程中，未重複加入" % "、".join(skipped_buy_names)
		else:
			var reason_parts: PackedStringArray = PackedStringArray()
			if not skipped_sell_names.is_empty():
				reason_parts.append("已排入賣出（%s）" % "、".join(skipped_sell_names))
			if not skipped_buy_names.is_empty():
				reason_parts.append("已在買單（%s）" % "、".join(skipped_buy_names))
			if not skipped_wh_names.is_empty():
				reason_parts.append("已在棧房排程（%s）" % "、".join(skipped_wh_names))
			all_skip_fb = "本站特產未重複加入買入：%s" % "；".join(reason_parts)
		_set_quick_buy_feedback(all_skip_fb, INK_AMBER)
		_set_status(all_skip_fb, false)
		return
	var saved_scrolls: Vector2i = _save_scroll_positions()
	_dirty = true
	AudioSvc.play_sfx_static("SFX_UI_Click")
	_render_stop_chain()
	_render_schedule_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_positions(saved_scrolls)

	var fb: String = ""
	var fb_col: Color = INK_PROFIT
	var skip_parts: PackedStringArray = PackedStringArray()
	if not skipped_sell_names.is_empty():
		skip_parts.append("%d 項已排賣出" % skipped_sell_names.size())
	if not skipped_buy_names.is_empty():
		skip_parts.append("%d 項已在買單" % skipped_buy_names.size())
	if not skipped_wh_names.is_empty():
		skip_parts.append("%d 項已在棧房排程" % skipped_wh_names.size())
	var pair_suffix: String = "，並於下一站配對 %d 項自動賣出" % paired_cnt if paired_cnt > 0 else ""
	if to_add.is_empty():
		fb = "已為既有買入特產補齊下一站 %d 項自動賣出" % paired_cnt
	elif skip_parts.is_empty():
		fb = "已加入 %d 項本站特產買入%s" % [to_add.size(), pair_suffix]
	else:
		fb = "已加入 %d 項特產買入%s（另有 %s故略過）" % [to_add.size(), pair_suffix, "、".join(skip_parts)]
		fb_col = INK_AMBER
	_set_quick_buy_feedback(fb, fb_col)
	_set_status(fb, false)


func _on_add_other_good_buy() -> void:
	if _opt_other_good == null or _opt_other_good.selected < 0:
		return
	if _opt_other_good.is_item_disabled(_opt_other_good.selected):
		_set_status("該貨品已存在於本站排程中", false)
		return
	_quick_buy_good(String(_opt_other_good.get_item_metadata(_opt_other_good.selected)))


func _add_typed_action(atype: String) -> void:
	if _draft_stops.is_empty():
		return
	var g_opts: Array = _last_data.get("good_options", []) as Array
	var existing_goods: Dictionary = _stop_existing_goods_set()
	var gid: String = ""
	for g_v in g_opts:
		var cand: String = String((g_v as Dictionary).get("good_id", ""))
		if not cand.is_empty() and not existing_goods.has(cand):
			gid = cand
			break
	if gid.is_empty():
		_set_status("本站已排滿全部可交易商品", false)
		return
	(_draft_stops[_selected_stop_idx]["actions"] as Array).append({
		"action_type": atype,
		"good_id": gid,
		"mode": AutoRoute.ACTION_MODE_AUTO,
		"unlimited_qty": false,
		"qty_units": 0,
		"safety_days": 0,
		"target_stock_units": 0,
		"price_limit_text": "",
		"fill_up_enabled": false,
		"fill_up_to_units": 0,
		"keep_floor_enabled": false,
		"keep_floor_units": 0,
		"protect_cost_basis": false,
		"min_margin_bps": int(_last_data.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS)),
	})
	_dirty = true
	_render_stop_chain()
	_render_schedule_tab()
	_sync_toggle_guard_and_pause_status(_last_data)


func _nudge_action_price(stop_idx: int, action_idx: int, pct_delta: int) -> void:
	var d: Dictionary = _draft_stops[stop_idx]["actions"][action_idx] as Dictionary
	var p_res: Dictionary = _session.parse_price_limit_text_to_big_frac(String(d.get("price_limit_text", "")))
	if not bool(p_res.get("ok", false)) or p_res.get("big_frac", null) == null:
		return
	var BigFrac := preload("res://core/num/big_frac.gd")
	var bf: Array = p_res["big_frac"] as Array
	var scaled_bf: Array = BigFrac.mul(bf, BigFrac.make_ints(100 + pct_delta, 100))
	var next_cents: int = maxi(1, BigFrac.round_half_to_even_int(BigFrac.mul(scaled_bf, BigFrac.from_int(100))))
	d["price_limit_text"] = "%d.%02d" % [next_cents / 100, next_cents % 100]
	_dirty = true
	_render_schedule_tab()


func _on_fleet_selected(idx: int) -> void:
	if _syncing_controls or idx < 0:
		return
	var fid: String = String(_opt_fleet.get_item_metadata(idx))
	if not fid.is_empty() and fid != _fleet_id:
		set_fleet(fid)
		fleet_selection_sync_requested.emit(fid)


func _on_route_name_changed(new_txt: String) -> void:
	if _syncing_controls:
		return
	_draft_route_name = new_txt
	_dirty = true


func _on_toggle_template_box() -> void:
	_template_panel_open = not _template_panel_open
	if _template_box != null:
		_template_box.visible = _template_panel_open


func _on_save_template_pressed() -> void:
	var nm: String = _edit_tpl_name.text.strip_edges() if _edit_tpl_name != null else ""
	if nm.is_empty():
		nm = _draft_route_name
	var r: Dictionary = _session.save_auto_route_template(nm, get_draft_snapshot())
	if bool(r.get("ok", false)):
		_set_status(String(r["message"]), false)
		_edit_tpl_name.text = ""
		_reload_from_session(false)
	else:
		_set_status(String(r.get("error", "儲存範本失敗")), true, true)


func _on_apply_template_pressed() -> void:
	if _opt_tpl_pick == null or _opt_tpl_pick.selected < 0:
		return
	var tid: String = String(_opt_tpl_pick.get_item_metadata(_opt_tpl_pick.selected))
	if tid.is_empty():
		return
	for t_v in (_last_data.get("templates", []) as Array):
		var t: Dictionary = t_v as Dictionary
		if String(t.get("template_id", "")) == tid:
			var sp: Dictionary = t.get("spec", {}) as Dictionary
			_draft_stops = (sp.get("stops", []) as Array).duplicate(true)
			_draft_auto_repair_enabled = bool(sp.get("auto_repair_enabled", true))
			_draft_thr_pct = int(sp.get("auto_repair_threshold_pct", 70))
			_draft_tgt_pct = int(sp.get("auto_repair_target_pct", 100))
			_draft_crew_refill_mode = String(sp.get("crew_refill_mode", AutoRoute.CREW_REFILL_MIN))
			_draft_auto_refill_armory = bool(sp.get("auto_refill_armory", false))
			_draft_armory_max_price_text = String(sp.get("armory_max_price_text", "90.00"))
			_draft_cash_floor_text = String(sp.get("account_cash_reserve_floor_text", "0.00"))
			_draft_auto_pause_empty = bool(sp.get("auto_pause_on_empty_loops", _default_auto_pause_empty()))
			_draft_stalled_stop_loss_thr = maxi(0, int(sp.get("stalled_loops_stop_loss_threshold", 0)))
			var tpl_sa: String = String(sp.get("stalled_loops_action", AutoRoute.DEFAULT_STALLED_ACTION))
			_draft_stalled_action = tpl_sa if AutoRoute.VALID_STALLED_ACTIONS.find(tpl_sa) >= 0 else AutoRoute.DEFAULT_STALLED_ACTION
			_draft_combat_doctrine = String(sp.get("combat_doctrine", AutoRoute.DEFAULT_COMBAT_DOCTRINE))
			_draft_smart_hold_reserve = bool(sp.get("smart_hold_reserve", true))
			_selected_stop_idx = 0
			_clear_quick_buy_feedback()
			_dirty = true
			_last_schedule_key = ""
			_sync_smart_hold_button_style()
			_sync_logistics_controls()
			_render_stop_chain()
			_render_schedule_tab()
			_render_loop_metrics()
			_render_map_tab()
			_sync_toggle_guard_and_pause_status(_last_data)
			# 套用範本覆蓋航線時歸零統計；若存檔失敗保留錯誤橫幅
			var sr: Dictionary = save_draft(false, false)
			if bool(sr.get("ok", false)):
				var tpl_nm: String = String(t.get("name", ""))
				if _draft_enabled:
					_set_status("已套用航線範本「%s」並重置統計（巡航運行中，新航線已生效）" % tpl_nm, false)
				else:
					_set_status("已套用航線範本「%s」（目前暫停中，請點啟用以發船）" % tpl_nm, false)
			return


func _on_reset_pnl_pressed() -> void:
	var r: Dictionary = _session.execute_reset_auto_route_pnl(_fleet_id)
	if bool(r.get("ok", false)):
		_set_status(String(r["message"]), false)
		_reload_from_session(false)
	else:
		_set_status(String(r.get("error", "重置失敗")), true, true)


func _on_apply_shuttle_template_pressed() -> void:
	apply_shuttle_template()
	var enough_stops: bool = _draft_stops.size() >= AutoRoute.MIN_ROUTE_STOPS
	var enough_acts: bool = _draft_total_action_count() > 0
	if enough_stops and enough_acts:
		_set_status("已套用雙港往返範本，可檢視排程後點擊「啟用自動巡航」", false)


func apply_shuttle_template(port_a: String = "", port_b: String = "", good_ab: String = "", good_ba: String = "") -> void:
	var pa: String = port_a if not port_a.is_empty() else String(_last_data.get("default_port_id", ""))
	var pb: String = port_b
	if pb.is_empty():
		for p_v in (_last_data.get("port_options", []) as Array):
			var cid: String = String((p_v as Dictionary).get("city_id", ""))
			if cid != pa:
				pb = cid
				break
	var tpl: Dictionary = _session.build_auto_route_shuttle_template(pa, pb, good_ab, good_ba)
	if not bool(tpl.get("ok", false)):
		_set_status(String(tpl.get("error", "套用雙港範本失敗")), true, true)
		return
	_draft_stops = (tpl.get("stops", []) as Array).duplicate(true)
	_draft_auto_pause_empty = _default_auto_pause_empty()
	_selected_stop_idx = 0
	_dirty = true
	_last_schedule_key = ""
	_sync_logistics_controls()
	_render_stop_chain()
	_render_schedule_tab()
	_render_loop_metrics()
	_render_map_tab()
	_sync_toggle_guard_and_pause_status(_last_data)


func _restore_scroll_y(sc: ScrollContainer, y_val: int) -> void:
	if sc == null or not is_instance_valid(sc):
		return
	var vb: VScrollBar = sc.get_v_scroll_bar()
	var max_y: int = maxi(0, int(vb.max_value - vb.page)) if vb != null else y_val
	sc.scroll_vertical = clampi(y_val, 0, max_y)


func _release_zone_min_heights(gen: int) -> void:
	if gen != _zone_min_hold_gen:
		return
	if _upper_zone_vbox != null and is_instance_valid(_upper_zone_vbox):
		_upper_zone_vbox.custom_minimum_size.y = 0.0
	if _lower_zone_vbox != null and is_instance_valid(_lower_zone_vbox):
		_lower_zone_vbox.custom_minimum_size.y = 0.0


func _save_scroll_positions() -> Vector2i:
	var cy: int = _chain_scroll.scroll_vertical if (_chain_scroll != null and is_instance_valid(_chain_scroll)) else 0
	var sy: int = _schedule_scroll.scroll_vertical if (_schedule_scroll != null and is_instance_valid(_schedule_scroll)) else 0
	return Vector2i(cy, sy)


func _restore_scroll_positions(saved: Vector2i) -> void:
	_restore_scroll_y(_chain_scroll, saved.x)
	_restore_scroll_y(_schedule_scroll, saved.y)
	call_deferred("_restore_scroll_y", _chain_scroll, saved.x)
	call_deferred("_restore_scroll_y", _schedule_scroll, saved.y)


func add_stop(port_id: String = "") -> void:
	var pid: String = port_id
	if pid.is_empty() and _opt_add_port != null and _opt_add_port.selected >= 0:
		pid = String(_opt_add_port.get_item_metadata(_opt_add_port.selected))
	if pid.is_empty():
		return
	var saved_scrolls: Vector2i = _save_scroll_positions()
	_draft_stops.append({"port_id": pid, "actions": []})
	_selected_stop_idx = _draft_stops.size() - 1
	_dirty = true
	_render_stop_chain()
	_render_schedule_tab()
	_render_loop_metrics()
	_render_map_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_positions(saved_scrolls)


func move_stop(idx: int, delta: int) -> void:
	var tgt: int = idx + delta
	if idx < 0 or idx >= _draft_stops.size() or tgt < 0 or tgt >= _draft_stops.size():
		return
	var tmp: Variant = _draft_stops[idx]
	_draft_stops[idx] = _draft_stops[tgt]
	_draft_stops[tgt] = tmp
	_selected_stop_idx = tgt
	_dirty = true
	_render_stop_chain()
	_render_schedule_tab()
	_render_loop_metrics()
	_render_map_tab()


func delete_stop(idx: int) -> void:
	if idx < 0 or idx >= _draft_stops.size():
		return
	var saved_chain_y: int = _chain_scroll.scroll_vertical if _chain_scroll != null else 0
	var saved_sched_y: int = _schedule_scroll.scroll_vertical if _schedule_scroll != null else 0
	_draft_stops.remove_at(idx)
	_selected_stop_idx = clampi(_selected_stop_idx, 0, maxi(0, _draft_stops.size() - 1))
	_dirty = true
	_render_stop_chain()
	_render_schedule_tab()
	_render_loop_metrics()
	_render_map_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_y(_chain_scroll, saved_chain_y)
	_restore_scroll_y(_schedule_scroll, saved_sched_y)
	call_deferred("_restore_scroll_y", _chain_scroll, saved_chain_y)
	call_deferred("_restore_scroll_y", _schedule_scroll, saved_sched_y)


func add_action(stop_idx: int) -> void:
	if stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	_selected_stop_idx = stop_idx
	_add_typed_action(AutoRoute.ACTION_BUY_FROM_MARKET)


func remove_action(stop_idx: int, action_idx: int) -> void:
	if stop_idx < 0 or stop_idx >= _draft_stops.size():
		return
	var acts: Array = _draft_stops[stop_idx]["actions"] as Array
	if action_idx < 0 or action_idx >= acts.size():
		return
	var saved_sched_y: int = _schedule_scroll.scroll_vertical if _schedule_scroll != null else 0
	acts.remove_at(action_idx)
	_dirty = true
	_render_stop_chain()
	_render_schedule_tab()
	_sync_toggle_guard_and_pause_status(_last_data)
	_restore_scroll_y(_schedule_scroll, saved_sched_y)
	call_deferred("_restore_scroll_y", _schedule_scroll, saved_sched_y)


func save_draft(force_enable: Variant = null, preserve_pnl: bool = true) -> Dictionary:
	var target_en: bool = _draft_enabled if force_enable == null else bool(force_enable)
	if target_en:
		var block_msg: String = _validate_route_before_enable()
		if not block_msg.is_empty():
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
			_set_status(block_msg, true, true)
			return {"ok": false, "error": block_msg}
	var warns: PackedStringArray = _collect_draft_warnings()
	var spec: Dictionary = get_draft_snapshot()
	spec["enabled"] = target_en
	spec["preserve_pnl"] = preserve_pnl
	var r: Dictionary = _session.execute_save_player_auto_route(_fleet_id, spec)
	if not bool(r.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_status(String(r.get("error", "儲存航線失敗")), true, true)
		return r
	if target_en:
		AudioSvc.play_sfx_static("SFX_Ship_Depart")
	_dirty = false
	_draft_enabled = target_en
	_reload_from_session(true)
	var base_msg: String = String(r.get("message", "已儲存自動航線"))
	if not target_en:
		var draft_msg: String = "已儲存航線草稿（目前為暫停狀態，點擊「啟用自動巡航」即可出航）"
		if not warns.is_empty():
			_set_status("%s（提醒：%s）" % [draft_msg, "；".join(warns)], false)
		else:
			_set_status(draft_msg, false)
	elif not warns.is_empty():
		_set_status("%s（提醒：%s）" % [base_msg, "；".join(warns)], false)
	else:
		_set_status(base_msg, false)
	world_state_mutated.emit(base_msg)
	return r


func toggle_route_enabled() -> Dictionary:
	if _dirty or not bool(_last_data.get("has_route", false)):
		return save_draft(not _draft_enabled, true)
	var r: Dictionary = _session.execute_toggle_player_auto_route(_fleet_id, not _draft_enabled)
	if not bool(r.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_status(String(r.get("error", "切換狀態失敗")), true, true)
		return r
	_draft_enabled = bool(r.get("enabled", _draft_enabled))
	if _draft_enabled:
		AudioSvc.play_sfx_static("SFX_Ship_Depart")
	_reload_from_session(true)
	_set_status(String(r.get("message", "")), false)
	world_state_mutated.emit(String(r.get("message", "")))
	return r


func clear_route() -> Dictionary:
	var r: Dictionary = _session.execute_clear_player_auto_route(_fleet_id)
	if not bool(r.get("ok", false)):
		_set_status(String(r.get("error", "清空失敗")), true, true)
		return r
	_draft_stops = []
	_draft_enabled = false
	_draft_auto_pause_empty = _default_auto_pause_empty()
	_dirty = false
	_selected_stop_idx = 0
	_dismissed_error_sig = ""
	_clear_quick_buy_feedback()
	_reload_from_session(true)
	_set_status(String(r.get("message", "已清空站點")), false)
	world_state_mutated.emit(String(r.get("message", "")))
	return r


func _dismiss_error_banner() -> void:
	var sig: String = _current_error_sig.strip_edges()
	if sig.is_empty() and _error_banner_lbl != null:
		sig = _error_banner_lbl.text.strip_edges()
	_dismissed_error_sig = sig
	_set_error_banner_visible(false)


func _set_error_banner_visible(should_show: bool) -> void:
	if _error_banner == null or not is_instance_valid(_error_banner):
		return
	if _error_banner.has_meta(UIMotion.META_TWEEN):
		var old_v: Variant = _error_banner.get_meta(UIMotion.META_TWEEN)
		if old_v is Tween:
			var old_tw: Tween = old_v as Tween
			if old_tw.is_valid():
				old_tw.kill()
		_error_banner.remove_meta(UIMotion.META_TWEEN)
	if should_show:
		_error_banner.visible = true
		if UIMotion.is_instant() or not _error_banner.is_inside_tree():
			_error_banner.modulate = Color(1.0, 1.0, 1.0, 1.0)
			return
		_error_banner.modulate = Color(1.0, 1.0, 1.0, 0.0)
		var tw: Tween = _error_banner.create_tween()
		if tw != null:
			tw.set_trans(Tween.TRANS_QUAD)
			tw.set_ease(Tween.EASE_OUT)
			tw.tween_property(_error_banner, "modulate:a", 1.0, UIMotion.TAB_IN_SEC)
			_error_banner.set_meta(UIMotion.META_TWEEN, tw)
		else:
			_error_banner.modulate = Color(1.0, 1.0, 1.0, 1.0)
	else:
		if not _error_banner.visible:
			_error_banner.modulate = Color(1.0, 1.0, 1.0, 1.0)
			return
		if UIMotion.is_instant() or not _error_banner.is_inside_tree():
			_error_banner.visible = false
			_error_banner.modulate = Color(1.0, 1.0, 1.0, 1.0)
			return
		var tw_out: Tween = _error_banner.create_tween()
		if tw_out != null:
			tw_out.set_trans(Tween.TRANS_QUAD)
			tw_out.set_ease(Tween.EASE_IN)
			tw_out.tween_property(_error_banner, "modulate:a", 0.0, UIMotion.TAB_OUT_SEC)
			tw_out.chain().tween_callback(func() -> void:
				if is_instance_valid(_error_banner):
					_error_banner.visible = false
					_error_banner.modulate = Color(1.0, 1.0, 1.0, 1.0))
			_error_banner.set_meta(UIMotion.META_TWEEN, tw_out)
		else:
			_error_banner.visible = false
			_error_banner.modulate = Color(1.0, 1.0, 1.0, 1.0)


func _set_quick_buy_feedback(msg: String, col: Color) -> void:
	if _lbl_quick_buy_feedback == null:
		return
	var clean_m: String = _clean_sep(msg)
	_lbl_quick_buy_feedback.text = clean_m
	_lbl_quick_buy_feedback.tooltip_text = clean_m
	_lbl_quick_buy_feedback.add_theme_color_override("font_color", col)
	_lbl_quick_buy_feedback.visible = not clean_m.is_empty()


func _clear_quick_buy_feedback() -> void:
	if _lbl_quick_buy_feedback == null:
		return
	_lbl_quick_buy_feedback.text = ""
	_lbl_quick_buy_feedback.tooltip_text = ""
	_lbl_quick_buy_feedback.visible = false


func _set_status(msg: String, is_err: bool, force_show: bool = false) -> void:
	var clean_msg: String = msg.strip_edges()
	if _status_lbl != null:
		_status_lbl.text = msg
		_status_lbl.tooltip_text = msg
		_status_lbl.visible = true
		_status_lbl.add_theme_color_override("font_color", INK_LOSS if is_err else INK_PROFIT)
	if _error_banner != null and _error_banner_lbl != null:
		if is_err and not clean_msg.is_empty():
			_current_error_sig = clean_msg
			if force_show:
				_dismissed_error_sig = ""
			elif clean_msg == _dismissed_error_sig:
				return
			elif not _dismissed_error_sig.is_empty() and clean_msg != _dismissed_error_sig:
				_dismissed_error_sig = ""
			_error_banner_lbl.text = msg
			_error_banner_lbl.tooltip_text = msg
			if not _error_banner.visible:
				_set_error_banner_visible(true)
		elif not is_err:
			_current_error_sig = ""
			_set_error_banner_visible(false)


# ---------------------------------------------------------------- 公開查詢 API（相容既有測試）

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
		"crew_refill_mode": _draft_crew_refill_mode,
		"auto_refill_armory": _draft_auto_refill_armory,
		"armory_max_price_text": _draft_armory_max_price_text,
		"account_cash_reserve_floor_text": _draft_cash_floor_text,
		"auto_pause_on_empty_loops": _draft_auto_pause_empty,
		"empty_loop_pause_threshold": _draft_empty_threshold,
		"stalled_loops_stop_loss_threshold": _draft_stalled_stop_loss_thr,
		"stalled_loops_action": _draft_stalled_action,
		"combat_doctrine": _draft_combat_doctrine,
		"smart_hold_reserve": _draft_smart_hold_reserve,
		"stops": _draft_stops.duplicate(true),
	}


func get_controls() -> Dictionary:
	return {
		"opt_fleet": _opt_fleet,
		"edit_route_name": _edit_route_name,
		"btn_smart_hold": _btn_smart_hold,
		"lbl_smart_hold_desc": _lbl_smart_hold_desc,
		"btn_save": _btn_save,
		"btn_toggle": _btn_toggle,
		"btn_clear": _btn_clear,
		"btn_templates": _btn_templates,
		"btn_add_stop": _btn_add_stop,
		"btn_close": _btn_close,
		"tab_bar": _tab_bar,
		"chk_auto_repair": _chk_auto_repair,
		"opt_repair_thr": _opt_repair_thr,
		"opt_repair_tgt": _opt_repair_tgt,
		"opt_crew_refill": _opt_crew_refill,
		"chk_auto_armory": _chk_auto_armory,
		"edit_armory_px": _edit_armory_px,
		"edit_cash_floor": _edit_cash_floor,
		"opt_doctrine": _opt_doctrine,
		"chk_empty_pause": _chk_empty_pause,
		"opt_stalled_thr": _opt_stalled_thr,
		"opt_stalled_action": _opt_stalled_action,
		"income_stmt": _income_stmt,
		"btn_reset_pnl": _btn_reset_pnl,
		"hull_bar": _hull_bar,
		"cargo_bar": _cargo_bar,
		"logs_vbox": _logs_vbox,
		"stops_chain_vbox": _stops_chain_vbox,
		"status_lbl": _status_lbl,
		"error_banner": _error_banner,
		"error_banner_lbl": _error_banner_lbl,
		"btn_dismiss_error_banner": _btn_dismiss_error_banner,
		"dismissed_error_sig": _dismissed_error_sig,
		"unsaved_overlay": _unsaved_overlay,
		"map_canvas": _map_canvas,
		"btn_quick_sell_non_spec": _btn_quick_sell_non_spec,
		"btn_quick_buy_spec": _btn_quick_buy_spec,
		"lbl_quick_buy_feedback": _lbl_quick_buy_feedback,
		"quick_buy_feedback_text": _lbl_quick_buy_feedback.text if _lbl_quick_buy_feedback != null else "",
		"lbl_map_summary_days": _lbl_map_summary_days,
		"lbl_map_summary_wages": _lbl_map_summary_wages,
		"lbl_map_selected_stop": _lbl_map_selected_stop,
		"btn_map_edit_stop": _btn_map_edit_stop,
		"ballast_warn_bar": _ballast_warn_bar,
		"lbl_ballast_warn": _lbl_ballast_warn,
		"btn_fill_unsold_sell": _btn_fill_unsold_sell,
		"btn_unload_ballast": _btn_unload_ballast,
		"btn_sell_ballast": _btn_sell_ballast,
		"btn_pause_manual": _btn_pause_manual,
	}
