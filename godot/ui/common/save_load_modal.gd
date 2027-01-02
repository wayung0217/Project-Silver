extends Control
## G8C 批次三存讀檔管理彈窗（主選單與遊戲內共用，置中 1160×820）：
## 1. 換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UITabBar、UIInkDivider、UIPaperGridFrame、UISealBadge 與 UIMotion；
## 2. 支援 MODE_SAVE（僅遊戲內）與 MODE_LOAD（主選單與遊戲內皆可用），分頁呈現手動 10 格與自動 3 格；
## 3. 表面清零 (Esc)、slot_0 內部代號與管線符號，捲軸高度對齊整張卷宗卡高（clips=0）。

signal save_completed(slot_id: String, result: Dictionary)
signal load_completed(slot_id: String, result: Dictionary)
signal slots_changed()
signal modal_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const MODE_SAVE: String = "save"
const MODE_LOAD: String = "load"
const TAB_MANUAL: int = 0
const TAB_AUTO: int = 1
const ACTION_NONE: String = ""
const ACTION_OVERWRITE: String = "overwrite"
const ACTION_DELETE: String = "delete"
const ACTION_LOAD_INGAME: String = "load_ingame"
const ACTION_CLEANUP_INVALID: String = "cleanup_invalid"

const SLOT_ROW_H: int = 66
const SLOT_ROW_SEP: int = 6
const VISIBLE_SLOTS_SAVE: int = 6
const VISIBLE_SLOTS_LOAD: int = 7

## 視口安全夾限與確認小卡寬度限制。單位：px。來源：1280×720/1920×1080/2560×1440 跨解析度不破框規則
const MIN_FRAME_W: float = 640.0
const MIN_FRAME_H: float = 480.0
const VIEWPORT_CLAMP_MARGIN: float = 32.0
const CONFIRM_CARD_MAX_W: float = 500.0
const CONFIRM_CARD_MIN_W: float = 320.0
const CONFIRM_BODY_PAD_X: float = 100.0
const CONFIRM_VIEWPORT_MARGIN: float = 48.0
const FRAME_CHROME_BASE_H: float = 250.0
const FRAME_CHROME_LABEL_BAR_H: float = 44.0
const FRAME_CHROME_ERROR_BAR_H: float = 48.0

const INK_DARK: Color = Color("#1E1815")
const INK_SUB: Color = Color("#5C4938")
const INK_LOSS: Color = Color("#8E261E")

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _save_mgr: SaveSlotManager = null
var _session: GameSession = null
var _view_state_snapshot: Dictionary = {}
var _is_in_game: bool = false
var _mode: String = MODE_LOAD
var _active_tab: int = TAB_MANUAL

var _manual_slots: Array = []
var _auto_slots: Array = []
var _last_error: String = ""
var _show_invalid_slots: bool = false
var _pending_action: String = ACTION_NONE
var _pending_slot_id: String = ""
var _pending_label: String = ""
var _shown_row_count: int = 0

var _backdrop: ColorRect = null
var _frame_center: CenterContainer = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _tab_bar: UITabBar = null
var _label_bar: HBoxContainer = null
var _label_edit: LineEdit = null
var _error_panel: PanelContainer = null
var _error_lbl: Label = null
var _error_close_btn: Button = null
var _scroll: ScrollContainer = null
var _rows_box: VBoxContainer = null
var _row_widgets: Dictionary = {}

var _confirm_overlay: Control = null
var _confirm_dim: ColorRect = null
var _confirm_center: CenterContainer = null
var _confirm_card: PanelContainer = null
var _confirm_plaque: UIPlaqueHeader = null
var _confirm_body_lbl: Label = null
var _confirm_cancel_btn: Button = null
var _confirm_ok_btn: Button = null
var _confirm_layout_gen: int = 0

var _bg_focus_locked: bool = false
var _saved_bg_focus_modes: Dictionary = {}
var _saved_focus_owner: Control = null
var _viewport_bound: Viewport = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_save_mgr: SaveSlotManager) -> void:
	_assets = p_assets
	_tb = p_tb
	_save_mgr = p_save_mgr
	_build_ui()


func _format_slot_title(slot_id: String, is_auto: bool) -> String:
	if is_auto:
		var num_a: String = slot_id.trim_prefix("auto_")
		return "自動卷宗 %s" % num_a
	var num_m: String = slot_id.trim_prefix("slot_")
	return "手動卷宗 %s" % num_m


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "SaveLoadBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_backdrop)

	_frame_center = CenterContainer.new()
	_frame_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_frame_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_frame_center)

	var sz: Vector2i = _assets.save_load_modal_size()
	_frame_panel = PanelContainer.new()
	_frame_panel.name = "SaveLoadModalFrame"
	_frame_panel.custom_minimum_size = Vector2(float(sz.x), float(sz.y))
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	_frame_center.add_child(_frame_panel)
	if not resized.is_connected(_apply_viewport_clamp):
		resized.connect(_apply_viewport_clamp)
	_apply_viewport_clamp()

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "SaveLoadRootVBox"
	_root_vbox.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(_root_vbox)

	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "讀取存檔進度", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "SaveLoadTitleLabel"

	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnCloseSaveLoad"
		btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	var div_top := UIInkDivider.new()
	div_top.setup(_assets, 8, 1)
	_root_vbox.add_child(div_top)

	_tab_bar = UITabBar.new()
	_tab_bar.setup(_assets, _tb, [
		{"id": "manual", "label": "手動存檔（10 格）"},
		{"id": "auto", "label": "自動存檔（每 30 日輪替 3 格）"},
	], 0, false, 40)
	_tab_bar.tab_changed.connect(func(idx: int, _id: String) -> void: switch_tab(idx))
	_root_vbox.add_child(_tab_bar)

	_label_bar = HBoxContainer.new()
	_label_bar.name = "SaveLabelBar"
	_label_bar.add_theme_constant_override("separation", 10)
	_root_vbox.add_child(_label_bar)

	var lbl_prompt := Label.new()
	lbl_prompt.text = "存檔備註標題"
	lbl_prompt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl_prompt.add_theme_font_override("font", _tb.bold_font())
	lbl_prompt.add_theme_font_size_override("font_size", 14)
	lbl_prompt.add_theme_color_override("font_color", INK_DARK)
	_label_bar.add_child(lbl_prompt)

	_label_edit = LineEdit.new()
	_label_edit.name = "InputSaveLabel"
	_label_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label_edit.custom_minimum_size = Vector2(0.0, 34.0)
	_label_edit.placeholder_text = "可自訂備註（留空自動帶入商號與嘉靖紀年）"
	_label_edit.add_theme_font_size_override("font_size", 14)
	_label_bar.add_child(_label_edit)

	_error_panel = PanelContainer.new()
	_error_panel.name = "SaveLoadErrorBanner"
	_error_panel.visible = false
	_error_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, Color(1.0, 0.94, 0.91, 1.0)))
	_root_vbox.add_child(_error_panel)

	var err_hb := HBoxContainer.new()
	err_hb.add_theme_constant_override("separation", 8)
	_error_panel.add_child(err_hb)

	var err_seal := UISealBadge.new()
	err_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	err_seal.setup(_assets, _tb, "警示", 30)
	err_hb.add_child(err_seal)

	_error_lbl = Label.new()
	_error_lbl.name = "SaveLoadErrorText"
	_error_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_error_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_lbl.add_theme_font_override("font", _tb.bold_font())
	_error_lbl.add_theme_font_size_override("font_size", 13)
	_error_lbl.add_theme_color_override("font_color", INK_LOSS)
	err_hb.add_child(_error_lbl)

	_error_close_btn = Button.new()
	_error_close_btn.name = "BtnDismissSaveError"
	_error_close_btn.text = "關閉"
	_error_close_btn.custom_minimum_size = Vector2(68.0, 28.0)
	_error_close_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_error_close_btn.focus_mode = Control.FOCUS_NONE
	_error_close_btn.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_secondary_button(_error_close_btn, [8, 2])
	UIMotion.attach_button_feedback(_error_close_btn)
	_error_close_btn.pressed.connect(_clear_error)
	err_hb.add_child(_error_close_btn)

	var list_frame := UIPaperGridFrame.new()
	list_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list_frame.setup(_assets, _tb, [])
	_root_vbox.add_child(list_frame)

	_scroll = ScrollContainer.new()
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	list_frame.body_container().add_child(_scroll)

	_rows_box = VBoxContainer.new()
	_rows_box.name = "SaveSlotsRowsBox"
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_box.add_theme_constant_override("separation", SLOT_ROW_SEP)
	_tb.wrap_scroll_content(_scroll, _rows_box, 14)

	_build_confirm_overlay()


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE:
		var vp: Viewport = get_viewport()
		if vp != null and vp != _viewport_bound:
			if _viewport_bound != null and is_instance_valid(_viewport_bound) and _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
				_viewport_bound.size_changed.disconnect(_apply_viewport_clamp)
			_viewport_bound = vp
			if not _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
				_viewport_bound.size_changed.connect(_apply_viewport_clamp)
		_link_confirm_focus_neighbors()
		if _frame_panel != null:
			_apply_viewport_clamp()
	elif what == NOTIFICATION_EXIT_TREE:
		if _viewport_bound != null and is_instance_valid(_viewport_bound) and _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
			_viewport_bound.size_changed.disconnect(_apply_viewport_clamp)
		_viewport_bound = null
	elif what == NOTIFICATION_RESIZED and _frame_panel != null:
		_apply_viewport_clamp()


func _effective_viewport_size() -> Vector2:
	var fallback := Vector2(1280.0, 720.0)
	if _assets != null:
		var bsz: Vector2i = _assets.save_load_modal_size()
		fallback = Vector2(float(bsz.x), float(bsz.y))
	if is_inside_tree():
		var vp_sz: Vector2 = get_viewport_rect().size
		if vp_sz.x > 1.0 and vp_sz.y > 1.0:
			return vp_sz
	if size.x > 1.0 and size.y > 1.0:
		return size
	return fallback


func _apply_viewport_clamp() -> void:
	if _assets == null:
		return
	var vp_sz: Vector2 = _effective_viewport_size()
	var base_sz: Vector2i = _assets.save_load_modal_size()
	if _frame_panel != null:
		var target_w: float = minf(float(base_sz.x), maxf(MIN_FRAME_W, vp_sz.x - VIEWPORT_CLAMP_MARGIN))
		var target_h: float = minf(float(base_sz.y), maxf(MIN_FRAME_H, vp_sz.y - VIEWPORT_CLAMP_MARGIN))
		target_w = minf(target_w, maxf(320.0, vp_sz.x - 16.0))
		target_h = minf(target_h, maxf(240.0, vp_sz.y - 16.0))
		var target_min := Vector2(target_w, target_h)
		var changed: bool = _frame_panel.custom_minimum_size != target_min
		_frame_panel.custom_minimum_size = target_min
		if _scroll != null and _rows_box != null:
			_update_scroll_snap(_shown_row_count if _shown_row_count > 0 else _rows_box.get_child_count())
		if changed or _frame_panel.size.x > target_w + 1.0 or _frame_panel.size.y > target_h + 1.0:
			_frame_panel.reset_size()
			if _frame_center != null:
				_frame_center.queue_sort()
	if _confirm_card != null:
		var c_w: float = minf(CONFIRM_CARD_MAX_W, maxf(CONFIRM_CARD_MIN_W, vp_sz.x - CONFIRM_VIEWPORT_MARGIN))
		c_w = minf(c_w, maxf(240.0, vp_sz.x - 16.0))
		_confirm_card.custom_minimum_size = Vector2(c_w, 0.0)
		if _confirm_body_lbl != null:
			_confirm_body_lbl.custom_minimum_size = Vector2(maxf(180.0, c_w - CONFIRM_BODY_PAD_X), 0.0)
		if _confirm_overlay != null and _confirm_overlay.visible:
			_confirm_card.pivot_offset = _confirm_card.size * 0.5


func _build_confirm_overlay() -> void:
	_confirm_overlay = Control.new()
	_confirm_overlay.name = "SaveLoadConfirmOverlay"
	_confirm_overlay.visible = false
	_confirm_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_confirm_overlay)

	_confirm_dim = ColorRect.new()
	_confirm_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_dim.color = UIMotion.BACKDROP_COLOR
	_confirm_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_confirm_overlay.add_child(_confirm_dim)

	_confirm_center = CenterContainer.new()
	_confirm_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_confirm_overlay.add_child(_confirm_center)

	_confirm_card = PanelContainer.new()
	_confirm_card.name = "SaveLoadConfirmFrame"
	_confirm_card.custom_minimum_size = Vector2(CONFIRM_CARD_MAX_W, 0.0)
	_confirm_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_confirm_card)
	_confirm_center.add_child(_confirm_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_confirm_card.add_child(vb)

	_confirm_plaque = UIPlaqueHeader.new()
	_confirm_plaque.setup(_assets, _tb, "確認操作", "", false, true)
	_confirm_plaque.set_title_alignment(HORIZONTAL_ALIGNMENT_CENTER)
	vb.add_child(_confirm_plaque)

	var c_div := UIInkDivider.new()
	c_div.setup(_assets, 8, 1)
	vb.add_child(c_div)

	_confirm_body_lbl = Label.new()
	_confirm_body_lbl.custom_minimum_size = Vector2(400.0, 0.0)
	_confirm_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_confirm_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_body_lbl.add_theme_font_size_override("font_size", 14)
	_confirm_body_lbl.add_theme_color_override("font_color", INK_DARK)
	vb.add_child(_confirm_body_lbl)

	var btn_hb := HBoxContainer.new()
	btn_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_hb.add_theme_constant_override("separation", 14)
	vb.add_child(btn_hb)

	_confirm_cancel_btn = Button.new()
	_confirm_cancel_btn.name = "BtnConfirmCancel"
	_confirm_cancel_btn.text = "取消"
	_confirm_cancel_btn.custom_minimum_size = Vector2(124.0, 36.0)
	_confirm_cancel_btn.focus_mode = Control.FOCUS_ALL
	_confirm_cancel_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_confirm_cancel_btn, [12, 4], "regular")
	UIMotion.attach_button_feedback(_confirm_cancel_btn)
	_confirm_cancel_btn.pressed.connect(cancel_pending_action)
	btn_hb.add_child(_confirm_cancel_btn)

	_confirm_ok_btn = Button.new()
	_confirm_ok_btn.name = "BtnConfirmProceed"
	_confirm_ok_btn.text = "確認"
	_confirm_ok_btn.custom_minimum_size = Vector2(124.0, 36.0)
	_confirm_ok_btn.focus_mode = Control.FOCUS_ALL
	_confirm_ok_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_confirm_ok_btn, [12, 4], "regular")
	UIMotion.attach_button_feedback(_confirm_ok_btn)
	_confirm_ok_btn.pressed.connect(func() -> void: confirm_pending_action())
	btn_hb.add_child(_confirm_ok_btn)

	_link_confirm_focus_neighbors()


func _link_confirm_focus_neighbors() -> void:
	if _confirm_cancel_btn == null or _confirm_ok_btn == null:
		return
	if not _confirm_cancel_btn.is_inside_tree() or not _confirm_ok_btn.is_inside_tree():
		return
	var cancel_path: NodePath = _confirm_cancel_btn.get_path()
	var ok_path: NodePath = _confirm_ok_btn.get_path()
	for prop_name in [
		"focus_neighbor_left",
		"focus_neighbor_right",
		"focus_neighbor_top",
		"focus_neighbor_bottom",
		"focus_next",
		"focus_previous",
	]:
		_confirm_cancel_btn.set(prop_name, ok_path)
		_confirm_ok_btn.set(prop_name, cancel_path)


func _lock_background_focus_recursive(node: Node) -> void:
	if node == null:
		return
	if node is Control:
		var ctrl: Control = node as Control
		var iid: int = ctrl.get_instance_id()
		if not _saved_bg_focus_modes.has(iid) and ctrl.focus_mode != Control.FOCUS_NONE:
			_saved_bg_focus_modes[iid] = {"node": ctrl, "mode": int(ctrl.focus_mode)}
		if ctrl.focus_mode != Control.FOCUS_NONE:
			ctrl.focus_mode = Control.FOCUS_NONE
	for ch in node.get_children():
		_lock_background_focus_recursive(ch)


func _lock_background_focus() -> void:
	if _bg_focus_locked:
		return
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	_saved_focus_owner = vp.gui_get_focus_owner() if vp != null else null
	_saved_bg_focus_modes.clear()
	if _frame_panel != null:
		_lock_background_focus_recursive(_frame_panel)
		if _saved_focus_owner != null and is_instance_valid(_saved_focus_owner) and _frame_panel.is_ancestor_of(_saved_focus_owner):
			_saved_focus_owner.release_focus()
	_bg_focus_locked = true


func _restore_background_focus(restore_owner: bool) -> void:
	for iid_v in _saved_bg_focus_modes:
		var rec: Dictionary = _saved_bg_focus_modes[iid_v] as Dictionary
		var ctrl_v: Variant = rec.get("node", null)
		if ctrl_v is Control and is_instance_valid(ctrl_v as Control):
			(ctrl_v as Control).focus_mode = int(rec.get("mode", Control.FOCUS_ALL)) as Control.FocusMode
	_saved_bg_focus_modes.clear()
	_bg_focus_locked = false
	var prev_owner: Control = _saved_focus_owner
	_saved_focus_owner = null
	if restore_owner and visible and prev_owner != null and is_instance_valid(prev_owner):
		if prev_owner.is_inside_tree() and prev_owner.is_visible_in_tree() and prev_owner.focus_mode != Control.FOCUS_NONE:
			prev_owner.grab_focus()


func _dismiss_confirm_overlay(restore_focus: bool) -> void:
	_confirm_layout_gen += 1
	if _confirm_overlay != null and _confirm_overlay.visible:
		if _confirm_card != null and is_instance_valid(_confirm_card):
			UIMotion.close_modal(_confirm_card, _confirm_dim, func() -> void:
				if _confirm_overlay != null:
					_confirm_overlay.visible = false
			, true)
		else:
			_confirm_overlay.visible = false
	elif _confirm_overlay != null:
		_confirm_overlay.visible = false
	if _bg_focus_locked or not _saved_bg_focus_modes.is_empty():
		_restore_background_focus(restore_focus)


func _input(event: InputEvent) -> void:
	if not visible or _confirm_overlay == null or not _confirm_overlay.visible:
		return
	if not (event is InputEventKey):
		return
	var ke: InputEventKey = event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	var cur: Control = vp.gui_get_focus_owner() if vp != null else null
	if ke.keycode == KEY_TAB:
		var target: Button = _confirm_cancel_btn
		if cur == _confirm_cancel_btn:
			target = _confirm_ok_btn
		elif cur == _confirm_ok_btn:
			target = _confirm_cancel_btn
		else:
			var def_btn: Button = _default_confirm_focus_btn()
			target = _confirm_cancel_btn if (ke.shift_pressed and def_btn == _confirm_ok_btn) else def_btn
		if target != null and is_instance_valid(target):
			target.grab_focus()
		if vp != null:
			vp.set_input_as_handled()
		return
	if ke.keycode == KEY_LEFT or ke.keycode == KEY_RIGHT:
		var lr_target: Button = _confirm_ok_btn if cur == _confirm_cancel_btn else _confirm_cancel_btn
		if lr_target != null and is_instance_valid(lr_target):
			lr_target.grab_focus()
		if vp != null:
			vp.set_input_as_handled()
		return
	if ke.keycode == KEY_ESCAPE or event.is_action_pressed("ui_cancel"):
		if vp != null:
			vp.set_input_as_handled()
		cancel_pending_action()
		return
	var kc: int = ke.keycode if ke.keycode != 0 else ke.physical_keycode
	if kc == KEY_ENTER or kc == KEY_KP_ENTER or event.is_action_pressed("ui_accept"):
		if vp != null:
			vp.set_input_as_handled()
		if cur == _confirm_ok_btn:
			confirm_pending_action()
		elif cur == _confirm_cancel_btn:
			cancel_pending_action()
		elif _pending_action == ACTION_DELETE or _pending_action == ACTION_CLEANUP_INVALID:
			var def_btn: Button = _default_confirm_focus_btn()
			if def_btn != null and is_instance_valid(def_btn):
				def_btn.grab_focus()
		elif _pending_action == ACTION_LOAD_INGAME or _pending_action == ACTION_OVERWRITE:
			confirm_pending_action()
		return


func open_modal(
		p_mode: String,
		p_session: GameSession,
		p_view_state: Dictionary = {},
		p_is_in_game: bool = false) -> void:
	_mode = MODE_SAVE if p_mode == MODE_SAVE else MODE_LOAD
	_session = p_session
	_view_state_snapshot = p_view_state.duplicate(true)
	_is_in_game = p_is_in_game
	_active_tab = TAB_MANUAL
	_pending_action = ACTION_NONE
	_pending_slot_id = ""
	_pending_label = ""
	_dismiss_confirm_overlay(false)
	_clear_error()
	if _label_edit != null:
		if _session != null and _session.is_ready():
			_label_edit.text = "%s · %s（%s）" % [
				_session.player_display_name(),
				_session.format_era_date_short(),
				_session.node_name_zh(_session.player_home_port_id()),
			]
		else:
			_label_edit.text = ""
	visible = true
	_apply_viewport_clamp()
	refresh_slots()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	_dismiss_confirm_overlay(false)
	_pending_action = ACTION_NONE
	_pending_slot_id = ""
	_pending_label = ""
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	)


func switch_tab(tab_idx: int) -> void:
	_active_tab = TAB_AUTO if tab_idx == TAB_AUTO else TAB_MANUAL
	_render_tabs_and_rows()


func refresh_slots() -> void:
	if _save_mgr == null:
		return
	_manual_slots = _save_mgr.list_manual_slots()
	_auto_slots = _save_mgr.list_auto_slots()
	_render_tabs_and_rows()


func _update_scroll_snap(row_count: int) -> void:
	if _scroll == null:
		return
	_shown_row_count = row_count
	var show_lbl: bool = (_mode == MODE_SAVE and _active_tab == TAB_MANUAL)
	var err_vis: bool = (_error_panel != null and _error_panel.visible)
	var max_vis: int = VISIBLE_SLOTS_SAVE if (show_lbl or err_vis) else VISIBLE_SLOTS_LOAD
	var frame_h: float = _frame_panel.custom_minimum_size.y if _frame_panel != null else float(_assets.save_load_modal_size().y)
	var chrome_h: float = FRAME_CHROME_BASE_H
	if show_lbl:
		chrome_h += FRAME_CHROME_LABEL_BAR_H
	if err_vis:
		chrome_h += FRAME_CHROME_ERROR_BAR_H
	var avail_h: float = maxf(float(SLOT_ROW_H), frame_h - chrome_h)
	var fit_rows: int = maxi(1, int((avail_h + float(SLOT_ROW_SEP)) / float(SLOT_ROW_H + SLOT_ROW_SEP)))
	max_vis = mini(max_vis, fit_rows)
	var vis_rows: int = maxi(1, mini(row_count, max_vis))
	var snap_h: float = float(vis_rows * SLOT_ROW_H + maxi(0, vis_rows - 1) * SLOT_ROW_SEP)
	_scroll.custom_minimum_size = Vector2(0.0, snap_h)
	_scroll.size = Vector2(_scroll.size.x, snap_h)


func _render_tabs_and_rows() -> void:
	if _plaque != null:
		_plaque.set_title(
			"儲存帳冊進度" if _mode == MODE_SAVE else "讀取存檔進度",
			""
		)
	if _tab_bar != null:
		var interval_d: int = _save_mgr.autosave_interval_days() if _save_mgr != null else 30
		_tab_bar.set_tab_label(TAB_MANUAL, "手動存檔（%d 格）" % _manual_slots.size())
		_tab_bar.set_tab_label(TAB_AUTO, "自動存檔（每 %d 日輪替 %d 格）" % [interval_d, _auto_slots.size()])
		_tab_bar.set_active_index(_active_tab, false)
	if _label_bar != null:
		_label_bar.visible = (_mode == MODE_SAVE and _active_tab == TAB_MANUAL)

	for idx in range(_rows_box.get_child_count() - 1, -1, -1):
		var ch: Node = _rows_box.get_child(idx)
		_rows_box.remove_child(ch)
		ch.queue_free()
	_row_widgets.clear()

	var list: Array = _manual_slots if _active_tab == TAB_MANUAL else _auto_slots
	if _active_tab == TAB_MANUAL:
		var normal_list: Array = []
		var invalid_list: Array = []
		for rec_v in list:
			var rec_d: Dictionary = rec_v as Dictionary
			var ex: bool = bool(rec_d.get("exists", false))
			var ok_c: bool = bool(rec_d.get("compatible", false))
			var bad_c: bool = bool(rec_d.get("corrupt", false))
			if ex and (bad_c or not ok_c):
				invalid_list.append(rec_d)
			else:
				normal_list.append(rec_d)
		for i in range(normal_list.size()):
			_build_slot_row(i, normal_list[i] as Dictionary)
		var shown_count: int = normal_list.size()
		if not invalid_list.is_empty():
			var grp_bar := HBoxContainer.new()
			grp_bar.name = "InvalidSavesHeaderBar"
			grp_bar.add_theme_constant_override("separation", 10)
			_rows_box.add_child(grp_bar)
			var toggle_btn := Button.new()
			toggle_btn.name = "BtnToggleInvalidSaves"
			toggle_btn.text = "%s 損毀或版本不符存檔（%d）" % ["收合" if _show_invalid_slots else "展開", invalid_list.size()]
			toggle_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			toggle_btn.custom_minimum_size = Vector2(0.0, 32.0)
			toggle_btn.focus_mode = Control.FOCUS_NONE
			toggle_btn.add_theme_font_size_override("font_size", 13)
			_tb.style_secondary_button(toggle_btn, [10, 4], "regular")
			UIMotion.attach_button_feedback(toggle_btn)
			toggle_btn.pressed.connect(func() -> void:
				_show_invalid_slots = not _show_invalid_slots
				_render_tabs_and_rows())
			grp_bar.add_child(toggle_btn)
			var clean_btn := Button.new()
			clean_btn.name = "BtnCleanupInvalidSaves"
			clean_btn.text = "一鍵清理過期存檔"
			clean_btn.custom_minimum_size = Vector2(156.0, 32.0)
			clean_btn.focus_mode = Control.FOCUS_NONE
			clean_btn.add_theme_font_size_override("font_size", 13)
			_tb.style_danger_button(clean_btn, [10, 4], "regular")
			UIMotion.attach_button_feedback(clean_btn)
			clean_btn.pressed.connect(func() -> void: execute_cleanup_invalid_slots())
			grp_bar.add_child(clean_btn)
			shown_count += 1
			if _show_invalid_slots:
				for j in range(invalid_list.size()):
					_build_slot_row(normal_list.size() + j, invalid_list[j] as Dictionary)
				shown_count += invalid_list.size()
		_update_scroll_snap(shown_count)
	else:
		for i in range(list.size()):
			var rec: Dictionary = list[i] as Dictionary
			_build_slot_row(i, rec)
		_update_scroll_snap(list.size())
	if _bg_focus_locked:
		_lock_background_focus_recursive(_rows_box)


func _build_slot_row(row_idx: int, rec: Dictionary) -> void:
	var sid: String = String(rec.get("slot_id", ""))
	var is_auto: bool = bool(rec.get("is_auto", false))
	var exists: bool = bool(rec.get("exists", false))
	var compat: bool = bool(rec.get("compatible", false))
	var corrupt: bool = bool(rec.get("corrupt", false))
	var slot_title: String = _format_slot_title(sid, is_auto)

	var row_panel := PanelContainer.new()
	row_panel.name = "SlotRow_%s" % sid
	row_panel.custom_minimum_size = Vector2(0.0, float(SLOT_ROW_H))
	var tint: Color = Color(0.95, 0.93, 0.89, 1.0) if (row_idx % 2 == 0) else Color(0.92, 0.89, 0.83, 1.0)
	row_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, tint))
	_rows_box.add_child(row_panel)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	row_panel.add_child(hb)

	var seal_txt: String = "自動" if is_auto else ("損毀" if (exists and (corrupt or not compat)) else ("已存" if exists else "空卷"))
	var seal := UISealBadge.new()
	seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	seal.setup(_assets, _tb, seal_txt, 36)
	hb.add_child(seal)

	var info_col := VBoxContainer.new()
	info_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_col.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	info_col.add_theme_constant_override("separation", 2)
	hb.add_child(info_col)

	var top_lbl := Label.new()
	top_lbl.add_theme_font_override("font", _tb.bold_font())
	top_lbl.add_theme_font_size_override("font_size", 15)
	top_lbl.clip_text = true
	top_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_tb.apply_bold_numeric_font(top_lbl)

	var sub_lbl := Label.new()
	sub_lbl.add_theme_font_size_override("font_size", 12)
	sub_lbl.clip_text = true
	sub_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_tb.apply_numeric_font(sub_lbl)

	if not exists:
		top_lbl.text = "%s　尚無存檔紀錄" % slot_title
		top_lbl.add_theme_color_override("font_color", INK_SUB)
		sub_lbl.text = "自動存檔槽位僅由系統每滿期自動寫入" if is_auto else "可於此手動槽位寫入當前商號進度"
		sub_lbl.add_theme_color_override("font_color", INK_SUB)
	elif corrupt or not compat:
		top_lbl.text = "%s · %s（%s）" % [
			String(rec.get("save_label", slot_title)),
			String(rec.get("incompat_reason", "版本不符")),
			slot_title,
		]
		top_lbl.add_theme_color_override("font_color", INK_LOSS)
		sub_lbl.text = "商號：%s · 儲存時間：%s" % [
			String(rec.get("firm_name", "未知")),
			String(rec.get("saved_time_text", "-")),
		]
		sub_lbl.add_theme_color_override("font_color", INK_SUB)
	else:
		var tpd: int = maxi(1, int(rec.get("ticks_per_day", 24)))
		var hour_in_day: int = maxi(0, int(rec.get("tick_index", 0))) % tpd
		var display_day: int = int(rec.get("day_display", maxi(0, int(rec.get("day_index", 0))) + 1))
		top_lbl.text = String(rec.get("save_label", slot_title))
		top_lbl.add_theme_color_override("font_color", INK_DARK)
		sub_lbl.text = "商號：%s · 母港：%s · %s 第%d日 %02d:00 · 存於 %s" % [
			String(rec.get("firm_name", "大明海商")),
			String(rec.get("home_port_name_zh", "-")),
			String(rec.get("era_date_text", "")),
			display_day,
			hour_in_day,
			String(rec.get("saved_time_text", "")),
		]
		sub_lbl.add_theme_color_override("font_color", INK_SUB)

	info_col.add_child(top_lbl)
	info_col.add_child(sub_lbl)

	var stats_col := VBoxContainer.new()
	stats_col.custom_minimum_size = Vector2(204.0, 0.0)
	stats_col.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	stats_col.add_theme_constant_override("separation", 2)
	hb.add_child(stats_col)

	var silver_lbl := Label.new()
	silver_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	silver_lbl.add_theme_font_size_override("font_size", 14)
	_tb.apply_bold_numeric_font(silver_lbl)
	silver_lbl.text = ("庫銀：%s" % String(rec.get("player_silver_text", "0.00 兩"))) if (exists and not corrupt) else ""
	silver_lbl.add_theme_color_override("font_color", INK_DARK)
	stats_col.add_child(silver_lbl)

	var fleet_lbl := Label.new()
	fleet_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	fleet_lbl.add_theme_font_size_override("font_size", 12)
	_tb.apply_numeric_font(fleet_lbl)
	fleet_lbl.text = ("船隊（%d） · 艦船（%d）" % [int(rec.get("player_fleet_count", 0)), int(rec.get("player_ship_count", 0))]) if (exists and not corrupt) else ""
	fleet_lbl.add_theme_color_override("font_color", INK_SUB)
	stats_col.add_child(fleet_lbl)

	var btn_box := HBoxContainer.new()
	btn_box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_box.add_theme_constant_override("separation", 6)
	hb.add_child(btn_box)

	var row_btns: Dictionary = {}
	if _mode == MODE_SAVE:
		if not is_auto:
			var btn_save := Button.new()
			btn_save.name = "BtnSave_%s" % sid
			btn_save.text = "覆蓋儲存" if exists else "寫入此格"
			btn_save.custom_minimum_size = Vector2(96.0, 34.0)
			btn_save.focus_mode = Control.FOCUS_NONE
			btn_save.add_theme_font_size_override("font_size", 14)
			_tb.style_primary_button(btn_save, [10, 4], "regular")
			UIMotion.attach_button_feedback(btn_save)
			btn_save.pressed.connect(func() -> void: execute_save_to_slot(sid))
			btn_box.add_child(btn_save)
			row_btns["save"] = btn_save
		else:
			var ro_lbl := Label.new()
			ro_lbl.text = "系統輪替"
			ro_lbl.add_theme_font_size_override("font_size", 12)
			ro_lbl.add_theme_color_override("font_color", INK_SUB)
			btn_box.add_child(ro_lbl)
	else:
		var btn_load := Button.new()
		btn_load.name = "BtnLoad_%s" % sid
		btn_load.text = "載入"
		btn_load.custom_minimum_size = Vector2(82.0, 34.0)
		btn_load.focus_mode = Control.FOCUS_NONE
		btn_load.add_theme_font_size_override("font_size", 14)
		btn_load.disabled = not (exists and compat and not corrupt)
		_tb.style_primary_button(btn_load, [10, 4], "regular")
		UIMotion.attach_button_feedback(btn_load)
		btn_load.pressed.connect(func() -> void: execute_load_slot(sid))
		btn_box.add_child(btn_load)
		row_btns["load"] = btn_load

	if not is_auto and exists:
		var btn_del := Button.new()
		btn_del.name = "BtnDelete_%s" % sid
		btn_del.text = "刪除"
		btn_del.custom_minimum_size = Vector2(68.0, 34.0)
		btn_del.add_theme_font_size_override("font_size", 14)
		_tb.style_danger_button(btn_del, [8, 4], "regular")
		UIMotion.attach_button_feedback(btn_del)
		btn_del.pressed.connect(func() -> void: execute_delete_slot(sid))
		btn_box.add_child(btn_del)
		row_btns["delete"] = btn_del

	_row_widgets[sid] = row_btns


func _find_slot_rec(slot_id: String) -> Dictionary:
	for rec_v in _manual_slots:
		if String((rec_v as Dictionary).get("slot_id", "")) == slot_id:
			return rec_v as Dictionary
	for rec_v in _auto_slots:
		if String((rec_v as Dictionary).get("slot_id", "")) == slot_id:
			return rec_v as Dictionary
	return {}


func _set_error(msg: String) -> void:
	_last_error = msg
	if _error_lbl != null:
		_error_lbl.text = msg
	if _error_panel != null:
		_error_panel.visible = not msg.is_empty()
	var cnt: int = _shown_row_count if _shown_row_count > 0 else (_manual_slots if _active_tab == TAB_MANUAL else _auto_slots).size()
	_update_scroll_snap(cnt)


func _clear_error() -> void:
	_set_error("")


func _center_and_clamp_confirm_card(force_resize: bool = false) -> void:
	if _confirm_overlay == null or _confirm_card == null:
		return
	var overlay_sz: Vector2 = _confirm_overlay.size
	if overlay_sz.x <= 1.0 or overlay_sz.y <= 1.0:
		overlay_sz = _effective_viewport_size()
	if force_resize:
		_confirm_card.reset_size()
		_confirm_card.update_minimum_size()
	var card_min: Vector2 = _confirm_card.get_combined_minimum_size()
	var target_w: float = minf(maxf(_confirm_card.custom_minimum_size.x, card_min.x), maxf(240.0, overlay_sz.x - VIEWPORT_CLAMP_MARGIN))
	var target_h: float = minf(maxf(_confirm_card.custom_minimum_size.y, card_min.y), maxf(140.0, overlay_sz.y - VIEWPORT_CLAMP_MARGIN))
	var final_sz := Vector2(target_w, target_h)
	if force_resize or _confirm_card.size.x < target_w - 1.0 or _confirm_card.size.y < target_h - 1.0 or _confirm_card.size.x > overlay_sz.x or _confirm_card.size.y > overlay_sz.y:
		_confirm_card.size = final_sz
	var target_pos: Vector2 = ((overlay_sz - _confirm_card.size) * 0.5).floor()
	target_pos.x = clampf(target_pos.x, 0.0, maxf(0.0, overlay_sz.x - _confirm_card.size.x))
	target_pos.y = clampf(target_pos.y, 0.0, maxf(0.0, overlay_sz.y - _confirm_card.size.y))
	_confirm_card.position = target_pos
	_confirm_card.pivot_offset = _confirm_card.size * 0.5
	if _confirm_cancel_btn != null and is_instance_valid(_confirm_cancel_btn):
		_confirm_cancel_btn.pivot_offset = _confirm_cancel_btn.size * 0.5
	if _confirm_ok_btn != null and is_instance_valid(_confirm_ok_btn):
		_confirm_ok_btn.pivot_offset = _confirm_ok_btn.size * 0.5


func _default_confirm_focus_btn() -> Button:
	if _pending_action == ACTION_DELETE or _pending_action == ACTION_CLEANUP_INVALID:
		return _confirm_cancel_btn
	return _confirm_ok_btn


func _sync_confirm_layout_after_frame(gen: int) -> void:
	if gen != _confirm_layout_gen:
		return
	if _confirm_overlay == null or not _confirm_overlay.visible or _confirm_card == null:
		return
	var overlay_sz: Vector2 = _confirm_overlay.size
	if overlay_sz.x <= 1.0 or overlay_sz.y <= 1.0:
		overlay_sz = _effective_viewport_size()
	var card_min: Vector2 = _confirm_card.get_combined_minimum_size()
	var target_w: float = minf(maxf(_confirm_card.custom_minimum_size.x, card_min.x), maxf(240.0, overlay_sz.x - VIEWPORT_CLAMP_MARGIN))
	var target_h: float = minf(maxf(_confirm_card.custom_minimum_size.y, card_min.y), maxf(140.0, overlay_sz.y - VIEWPORT_CLAMP_MARGIN))
	var size_changed: bool = (absf(_confirm_card.size.x - target_w) > 1.0) or (absf(_confirm_card.size.y - target_h) > 1.0)
	var out_of_bounds: bool = (_confirm_card.size.x > overlay_sz.x + 1.0) or (_confirm_card.size.y > overlay_sz.y + 1.0)
	if size_changed or out_of_bounds:
		_center_and_clamp_confirm_card(false)
	_link_confirm_focus_neighbors()
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	var cur: Control = vp.gui_get_focus_owner() if vp != null else null
	if cur != _confirm_cancel_btn and cur != _confirm_ok_btn:
		var def_btn: Button = _default_confirm_focus_btn()
		if def_btn != null and is_instance_valid(def_btn) and def_btn.is_visible_in_tree():
			def_btn.grab_focus()


func _show_confirm(action: String, slot_id: String, title_txt: String, body_txt: String, ok_text: String, extra_label: String = "") -> void:
	_confirm_layout_gen += 1
	var my_gen: int = _confirm_layout_gen
	_pending_action = action
	_pending_slot_id = slot_id
	_pending_label = extra_label
	_confirm_plaque.set_title(title_txt, "")
	_confirm_body_lbl.text = body_txt
	_confirm_ok_btn.text = ok_text
	_apply_viewport_clamp()
	_lock_background_focus()
	_confirm_overlay.visible = true
	if _confirm_center != null:
		_confirm_center.queue_sort()
	_center_and_clamp_confirm_card(true)
	_confirm_card.pivot_offset = _confirm_card.size * 0.5
	UIMotion.open_modal(_confirm_card, _confirm_dim, UIMotion.is_instant())
	_link_confirm_focus_neighbors()
	var init_focus: Button = _default_confirm_focus_btn()
	if is_inside_tree() and init_focus != null and is_instance_valid(init_focus):
		init_focus.grab_focus()
	call_deferred("_sync_confirm_layout_after_frame", my_gen)


func cancel_pending_action() -> void:
	_pending_action = ACTION_NONE
	_pending_slot_id = ""
	_pending_label = ""
	_dismiss_confirm_overlay(true)


func confirm_pending_action() -> Dictionary:
	var act: String = _pending_action
	var sid: String = _pending_slot_id
	var lbl: String = _pending_label
	_pending_action = ACTION_NONE
	_pending_slot_id = ""
	_pending_label = ""
	_dismiss_confirm_overlay(false)
	if act == ACTION_OVERWRITE:
		return execute_save_to_slot(sid, lbl, true)
	if act == ACTION_DELETE:
		return execute_delete_slot(sid, true)
	if act == ACTION_LOAD_INGAME:
		return execute_load_slot(sid, true)
	if act == ACTION_CLEANUP_INVALID:
		return execute_cleanup_invalid_slots(true)
	return {"ok": false, "error": "無待確認操作"}


func execute_save_to_slot(slot_id: String, custom_label: String = "", skip_confirm: bool = false) -> Dictionary:
	_clear_error()
	if _save_mgr == null or _session == null or not _session.is_ready():
		_set_error("尚無進行中的遊戲可存檔")
		return {"ok": false, "error": _last_error}
	if _save_mgr.is_auto_slot(slot_id):
		_set_error("自動存檔槽位不可手動覆寫")
		return {"ok": false, "error": _last_error}

	var use_lbl: String = custom_label.strip_edges()
	if use_lbl.is_empty() and _label_edit != null:
		use_lbl = _label_edit.text.strip_edges()

	var rec: Dictionary = _find_slot_rec(slot_id)
	if not skip_confirm and bool(rec.get("exists", false)):
		var disp_slot: String = _format_slot_title(slot_id, _save_mgr.is_auto_slot(slot_id))
		_show_confirm(
			ACTION_OVERWRITE,
			slot_id,
			"確認覆蓋既有存檔",
			"%s 已有存檔「%s」，確定要覆蓋嗎？" % [disp_slot, String(rec.get("save_label", disp_slot))],
			"確認覆蓋",
			use_lbl
		)
		return {"ok": false, "pending_confirm": true}

	var res: Dictionary = _save_mgr.save_to_slot(_session, slot_id, use_lbl, _view_state_snapshot)
	if not bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_error(String(res.get("error", "寫入存檔失敗")))
		return res
	AudioSvc.play_sfx_static("SFX_Stamp_Seal")
	refresh_slots()
	if not bool(res.get("integrity_ok", true)):
		var warn_zh: String = String(res.get("integrity_warning_zh", "五大守恆與會計紅線告警"))
		_set_error("存檔已寫入成功，但偵測到帳務不平告警：%s（可按右側「關閉」繼續遊玩）" % warn_zh)
	slots_changed.emit()
	save_completed.emit(slot_id, res)
	return res


func execute_cleanup_invalid_slots(skip_confirm: bool = false) -> Dictionary:
	_clear_error()
	if _save_mgr == null:
		_set_error("存檔管理服務尚未就緒")
		return {"ok": false, "error": _last_error}
	var bad_cnt: int = 0
	for rec_v in _manual_slots:
		var rec_d: Dictionary = rec_v as Dictionary
		if bool(rec_d.get("exists", false)) and (bool(rec_d.get("corrupt", false)) or not bool(rec_d.get("compatible", false))):
			bad_cnt += 1
	if bad_cnt <= 0:
		return {"ok": true, "removed_count": 0}
	if not skip_confirm:
		_show_confirm(
			ACTION_CLEANUP_INVALID,
			"",
			"確認清理過期存檔",
			"確定要永久清除 %d 個損毀或版本不符的手動存檔嗎？正常存檔與自動存檔不受影響。" % bad_cnt,
			"確認清理"
		)
		return {"ok": false, "pending_confirm": true}
	var cr: Dictionary = _save_mgr.cleanup_invalid_manual_slots()
	_show_invalid_slots = false
	refresh_slots()
	slots_changed.emit()
	if not bool(cr.get("ok", false)):
		_set_error("部分過期存檔清理失敗，請確認檔案權限")
	return cr


func execute_load_slot(slot_id: String, skip_confirm: bool = false) -> Dictionary:
	_clear_error()
	if _save_mgr == null:
		_set_error("存檔管理服務尚未就緒")
		return {"ok": false, "error": _last_error}

	var rec: Dictionary = _find_slot_rec(slot_id)
	if not skip_confirm and _is_in_game and bool(rec.get("exists", false)):
		var disp_slot: String = _format_slot_title(slot_id, _save_mgr.is_auto_slot(slot_id))
		_show_confirm(
			ACTION_LOAD_INGAME,
			slot_id,
			"確認讀取存檔",
			"確定要讀取「%s」？目前進行中尚未儲存的進度將會遺失。" % String(rec.get("save_label", disp_slot)),
			"確認載入"
		)
		return {"ok": false, "pending_confirm": true}

	if _error_panel != null and _error_lbl != null:
		_error_lbl.text = "載入海圖中…"
		_error_lbl.add_theme_color_override("font_color", INK_DARK)
		_error_panel.visible = true
	var target_session: GameSession = _session if (_is_in_game and _session != null) else GameSession.new()
	var res: Dictionary = _save_mgr.load_from_slot(target_session, slot_id)
	if not bool(res.get("ok", false)):
		_set_error("讀取失敗（現役進度未受影響）：%s" % String(res.get("error", "存檔驗證未通過")))
		return res
	_clear_error()

	res["session"] = target_session
	load_completed.emit(slot_id, res)
	return res


func execute_delete_slot(slot_id: String, skip_confirm: bool = false) -> Dictionary:
	_clear_error()
	if _save_mgr == null:
		_set_error("存檔管理服務尚未就緒")
		return {"ok": false, "error": _last_error}
	if _save_mgr.is_auto_slot(slot_id):
		_set_error("自動存檔槽不可手動刪除")
		return {"ok": false, "error": _last_error}

	var rec: Dictionary = _find_slot_rec(slot_id)
	if not skip_confirm:
		var disp_slot: String = _format_slot_title(slot_id, _save_mgr.is_auto_slot(slot_id))
		_show_confirm(
			ACTION_DELETE,
			slot_id,
			"確認刪除存檔",
			"確定要永久刪除 %s（%s）嗎？此操作無法復原。" % [disp_slot, String(rec.get("save_label", disp_slot))],
			"確認刪除"
		)
		return {"ok": false, "pending_confirm": true}

	var res: Dictionary = _save_mgr.delete_slot(slot_id)
	if not bool(res.get("ok", false)):
		_set_error(String(res.get("error", "刪除失敗")))
		return res
	refresh_slots()
	slots_changed.emit()
	return res


func last_error_message() -> String:
	return _last_error


func get_slot_rows() -> Dictionary:
	return _row_widgets


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox
