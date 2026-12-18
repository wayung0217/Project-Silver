extends Control
## G6B Batch 2 存讀檔管理彈窗（主選單與遊戲內共用，置中 1160×820 烏木金邊九宮格）：
##   1. 支援 MODE_SAVE（僅遊戲內）與 MODE_LOAD（主選單與遊戲內皆可用）；
##   2. 分頁呈現「手動存檔（10 格）」與「自動存檔（3 格，唯讀不可手動覆寫／刪除）」；
##   3. 清單掃描僅讀取輕量 .meta.json 表頭，執行讀檔時經由 WorldSave 核驗 SHA-256 與五大 0 raw 紅線；
##   4. 內建遊戲內烏木金邊確認提示（覆寫／刪除／遊戲中讀檔警示），嚴禁系統原生彈窗。

signal save_completed(slot_id: String, result: Dictionary)
signal load_completed(slot_id: String, result: Dictionary)
signal slots_changed()
signal modal_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")

const MODE_SAVE: String = "save"
const MODE_LOAD: String = "load"
const TAB_MANUAL: int = 0
const TAB_AUTO: int = 1
const ACTION_NONE: String = ""
const ACTION_OVERWRITE: String = "overwrite"
const ACTION_DELETE: String = "delete"
const ACTION_LOAD_INGAME: String = "load_ingame"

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
var _pending_action: String = ACTION_NONE
var _pending_slot_id: String = ""
var _pending_label: String = ""

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _sub_lbl: Label = null
var _tab_manual_btn: Button = null
var _tab_auto_btn: Button = null
var _label_bar: HBoxContainer = null
var _label_edit: LineEdit = null
var _error_panel: PanelContainer = null
var _error_lbl: Label = null
var _rows_box: VBoxContainer = null
var _row_widgets: Dictionary = {}
var _confirm_overlay: Control = null
var _confirm_title_lbl: Label = null
var _confirm_body_lbl: Label = null
var _confirm_ok_btn: Button = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_save_mgr: SaveSlotManager) -> void:
	_assets = p_assets
	_tb = p_tb
	_save_mgr = p_save_mgr
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.68)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var sz: Vector2i = _assets.save_load_modal_size()
	_frame_panel = PanelContainer.new()
	_frame_panel.name = "SaveLoadModalFrame"
	_frame_panel.custom_minimum_size = Vector2(float(sz.x), float(sz.y))
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	center.add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.62), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "SaveLoadRootVBox"
	_root_vbox.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(_root_vbox)

	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 10)
	hdr.add_theme_constant_override("separation", 10)
	hdr.add_child(_tb.make_seal_stamp("檔", "bronze", 24))

	var title_col := VBoxContainer.new()
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_col.add_theme_constant_override("separation", 1)
	hdr.add_child(title_col)

	_title_lbl = Label.new()
	_title_lbl.name = "SaveLoadTitleLabel"
	_title_lbl.text = "讀取存檔進度"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	title_col.add_child(_title_lbl)

	_sub_lbl = Label.new()
	_sub_lbl.text = "純整數無損帳冊快照 · 讀檔自動校驗五大紅線"
	_sub_lbl.add_theme_font_size_override("font_size", 12)
	_sub_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_sub"))
	title_col.add_child(_sub_lbl)

	var btn_close := Button.new()
	btn_close.name = "BtnCloseSaveLoad"
	btn_close.text = "關閉 (Esc)"
	btn_close.custom_minimum_size = Vector2(104.0, 32.0)
	btn_close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(btn_close, [10, 4], "regular")
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	var tab_well: HBoxContainer = _tb.create_tab_well(_root_vbox, 6, 4, 6)
	_tab_manual_btn = Button.new()
	_tab_manual_btn.name = "BtnTabManualSaves"
	_tab_manual_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_manual_btn.custom_minimum_size = Vector2(0.0, 32.0)
	_tab_manual_btn.pressed.connect(switch_tab.bind(TAB_MANUAL))
	tab_well.add_child(_tab_manual_btn)

	_tab_auto_btn = Button.new()
	_tab_auto_btn.name = "BtnTabAutoSaves"
	_tab_auto_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_auto_btn.custom_minimum_size = Vector2(0.0, 32.0)
	_tab_auto_btn.pressed.connect(switch_tab.bind(TAB_AUTO))
	tab_well.add_child(_tab_auto_btn)

	_label_bar = HBoxContainer.new()
	_label_bar.name = "SaveLabelBar"
	_label_bar.add_theme_constant_override("separation", 8)
	_root_vbox.add_child(_label_bar)

	var lbl_prompt := Label.new()
	lbl_prompt.text = "存檔備註標題："
	lbl_prompt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl_prompt.add_theme_font_override("font", _tb.bold_font())
	lbl_prompt.add_theme_font_size_override("font_size", 14)
	lbl_prompt.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_label_bar.add_child(lbl_prompt)

	_label_edit = LineEdit.new()
	_label_edit.name = "InputSaveLabel"
	_label_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label_edit.custom_minimum_size = Vector2(0.0, 34.0)
	_label_edit.placeholder_text = "可自訂備註（留空自動帶入商號與嘉靖紀年）"
	_style_line_edit(_label_edit)
	_label_bar.add_child(_label_edit)

	_error_panel = PanelContainer.new()
	_error_panel.name = "SaveLoadErrorBanner"
	_error_panel.visible = false
	var err_sb := StyleBoxFlat.new()
	err_sb.bg_color = Color(0.95, 0.89, 0.86, 1.0)
	err_sb.border_color = _assets.color_of("vermilion_red")
	err_sb.border_width_left = 2
	err_sb.border_width_top = 1
	err_sb.border_width_right = 1
	err_sb.border_width_bottom = 1
	err_sb.content_margin_left = 10
	err_sb.content_margin_right = 10
	err_sb.content_margin_top = 6
	err_sb.content_margin_bottom = 6
	_error_panel.add_theme_stylebox_override("panel", err_sb)
	_root_vbox.add_child(_error_panel)

	var err_hb := HBoxContainer.new()
	err_hb.add_theme_constant_override("separation", 8)
	_error_panel.add_child(err_hb)
	err_hb.add_child(_tb.make_seal_stamp("誤", "vermilion", 18))

	_error_lbl = Label.new()
	_error_lbl.name = "SaveLoadErrorText"
	_error_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_lbl.add_theme_font_override("font", _tb.bold_font())
	_error_lbl.add_theme_font_size_override("font_size", 13)
	_error_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	err_hb.add_child(_error_lbl)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_root_vbox.add_child(scroll)

	_rows_box = VBoxContainer.new()
	_rows_box.name = "SaveSlotsRowsBox"
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_box.add_theme_constant_override("separation", 6)
	scroll.add_child(_rows_box)

	_build_confirm_overlay()


func _build_confirm_overlay() -> void:
	_confirm_overlay = Control.new()
	_confirm_overlay.name = "SaveLoadConfirmOverlay"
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
	card.custom_minimum_size = Vector2(480.0, 0.0)
	_tb.style_ebony_plaque_banner(card, 26, 20)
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
	_confirm_body_lbl.custom_minimum_size = Vector2(410.0, 0.0)
	_confirm_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_confirm_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_body_lbl.add_theme_font_size_override("font_size", 14)
	_confirm_body_lbl.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory"))
	vb.add_child(_confirm_body_lbl)

	var btn_hb := HBoxContainer.new()
	btn_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_hb.add_theme_constant_override("separation", 14)
	vb.add_child(btn_hb)

	var btn_cancel := Button.new()
	btn_cancel.name = "BtnConfirmCancel"
	btn_cancel.text = "取消"
	btn_cancel.custom_minimum_size = Vector2(120.0, 36.0)
	_tb.style_secondary_button(btn_cancel, [12, 4], "regular")
	btn_cancel.pressed.connect(cancel_pending_action)
	btn_hb.add_child(btn_cancel)

	_confirm_ok_btn = Button.new()
	_confirm_ok_btn.name = "BtnConfirmProceed"
	_confirm_ok_btn.text = "確認"
	_confirm_ok_btn.custom_minimum_size = Vector2(120.0, 36.0)
	_tb.style_primary_button(_confirm_ok_btn, [12, 4], "regular")
	_confirm_ok_btn.pressed.connect(func() -> void: confirm_pending_action())
	btn_hb.add_child(_confirm_ok_btn)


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
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	le.add_theme_stylebox_override("normal", sb)
	le.add_theme_stylebox_override("focus", sb)
	le.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	le.add_theme_color_override("caret_color", _assets.color_of("charcoal_ink"))
	le.add_theme_font_size_override("font_size", 14)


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
	_confirm_overlay.visible = false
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
	refresh_slots()


func close_modal() -> void:
	if _confirm_overlay != null:
		_confirm_overlay.visible = false
	_pending_action = ACTION_NONE
	if not visible:
		return
	visible = false
	modal_closed.emit()


func switch_tab(tab_idx: int) -> void:
	_active_tab = TAB_AUTO if tab_idx == TAB_AUTO else TAB_MANUAL
	_render_tabs_and_rows()


func refresh_slots() -> void:
	if _save_mgr == null:
		return
	_manual_slots = _save_mgr.list_manual_slots()
	_auto_slots = _save_mgr.list_auto_slots()
	_render_tabs_and_rows()


func _render_tabs_and_rows() -> void:
	if _title_lbl != null:
		_title_lbl.text = "儲存帳冊進度" if _mode == MODE_SAVE else "讀取存檔進度"
	if _tab_manual_btn != null:
		_tab_manual_btn.text = "手動存檔（%d 格）" % _manual_slots.size()
		if _active_tab == TAB_MANUAL:
			_tb.style_active_subtab(_tab_manual_btn, [12, 4], "regular")
		else:
			_tb.style_inactive_subtab(_tab_manual_btn, [12, 4], "regular")
	if _tab_auto_btn != null:
		var interval_d: int = _save_mgr.autosave_interval_days() if _save_mgr != null else 30
		_tab_auto_btn.text = "自動存檔（每 %d 日輪替 %d 格·唯讀）" % [interval_d, _auto_slots.size()]
		if _active_tab == TAB_AUTO:
			_tb.style_active_subtab(_tab_auto_btn, [12, 4], "regular")
		else:
			_tb.style_inactive_subtab(_tab_auto_btn, [12, 4], "regular")
	if _label_bar != null:
		_label_bar.visible = (_mode == MODE_SAVE and _active_tab == TAB_MANUAL)

	for idx in range(_rows_box.get_child_count() - 1, -1, -1):
		var ch: Node = _rows_box.get_child(idx)
		_rows_box.remove_child(ch)
		ch.free()
	_row_widgets.clear()

	var list: Array = _manual_slots if _active_tab == TAB_MANUAL else _auto_slots
	for i in range(list.size()):
		var rec: Dictionary = list[i] as Dictionary
		_build_slot_row(i, rec)


func _build_slot_row(row_idx: int, rec: Dictionary) -> void:
	var sid: String = String(rec.get("slot_id", ""))
	var is_auto: bool = bool(rec.get("is_auto", false))
	var exists: bool = bool(rec.get("exists", false))
	var compat: bool = bool(rec.get("compatible", false))
	var corrupt: bool = bool(rec.get("corrupt", false))

	var row_panel := PanelContainer.new()
	row_panel.name = "SlotRow_%s" % sid
	row_panel.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(row_idx, exists and compat, 12, 8))
	_rows_box.add_child(row_panel)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	row_panel.add_child(hb)

	var badge_glyph: String = ("自%s" % sid.trim_prefix("auto_")) if is_auto else ("存%s" % sid.trim_prefix("slot_"))
	var badge_tone: String = "bronze" if is_auto else ("jade" if (exists and compat) else "ebony")
	hb.add_child(_tb.make_seal_stamp(badge_glyph, badge_tone, 32))

	var info_col := VBoxContainer.new()
	info_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_col.add_theme_constant_override("separation", 2)
	hb.add_child(info_col)

	var top_lbl := Label.new()
	top_lbl.add_theme_font_override("font", _tb.bold_font())
	top_lbl.add_theme_font_size_override("font_size", 15)
	_tb.apply_bold_numeric_font(top_lbl)

	var sub_lbl := Label.new()
	sub_lbl.add_theme_font_size_override("font_size", 12)
	_tb.apply_numeric_font(sub_lbl)

	if not exists:
		top_lbl.text = "%s · 尚無存檔紀錄" % sid
		top_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		sub_lbl.text = "自動存檔槽位僅由系統每滿期自動寫入" if is_auto else "可於此手動槽位寫入當前商號進度"
		sub_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	elif corrupt or not compat:
		top_lbl.text = "%s · %s（%s）" % [
			String(rec.get("save_label", sid)),
			String(rec.get("incompat_reason", "版本不符")),
			sid,
		]
		top_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
		sub_lbl.text = "商號：%s ｜ 儲存時間：%s" % [
			String(rec.get("firm_name", "未知")),
			String(rec.get("saved_time_text", "-")),
		]
		sub_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	else:
		var tpd: int = maxi(1, int(rec.get("ticks_per_day", 24)))
		var hour_in_day: int = maxi(0, int(rec.get("tick_index", 0))) % tpd
		top_lbl.text = String(rec.get("save_label", sid))
		top_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		sub_lbl.text = "商號：%s ｜ 母港：%s ｜ %s · 第%d日 %02d:00 ｜ 存於 %s" % [
			String(rec.get("firm_name", "大明海商")),
			String(rec.get("home_port_name_zh", "-")),
			String(rec.get("era_date_text", "")),
			int(rec.get("day_index", 0)),
			hour_in_day,
			String(rec.get("saved_time_text", "")),
		]
		sub_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))

	info_col.add_child(top_lbl)
	info_col.add_child(sub_lbl)

	var stats_col := VBoxContainer.new()
	stats_col.custom_minimum_size = Vector2(210.0, 0.0)
	stats_col.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	stats_col.add_theme_constant_override("separation", 2)
	hb.add_child(stats_col)

	var silver_lbl := Label.new()
	silver_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	silver_lbl.add_theme_font_size_override("font_size", 14)
	_tb.apply_bold_numeric_font(silver_lbl)
	silver_lbl.text = ("庫銀：%s" % String(rec.get("player_silver_text", "0.00 兩"))) if (exists and not corrupt) else ""
	silver_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	stats_col.add_child(silver_lbl)

	var fleet_lbl := Label.new()
	fleet_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	fleet_lbl.add_theme_font_size_override("font_size", 12)
	_tb.apply_numeric_font(fleet_lbl)
	fleet_lbl.text = ("船隊 %d 支 / 共 %d 艘" % [int(rec.get("player_fleet_count", 0)), int(rec.get("player_ship_count", 0))]) if (exists and not corrupt) else ""
	fleet_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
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
			_tb.style_primary_button(btn_save, [10, 4], "regular")
			btn_save.pressed.connect(func() -> void: execute_save_to_slot(sid))
			btn_box.add_child(btn_save)
			row_btns["save"] = btn_save
		else:
			var ro_lbl := Label.new()
			ro_lbl.text = "唯讀自動格"
			ro_lbl.add_theme_font_size_override("font_size", 12)
			ro_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			btn_box.add_child(ro_lbl)
	else:
		var btn_load := Button.new()
		btn_load.name = "BtnLoad_%s" % sid
		btn_load.text = "載入"
		btn_load.custom_minimum_size = Vector2(82.0, 34.0)
		btn_load.disabled = not (exists and compat and not corrupt)
		_tb.style_primary_button(btn_load, [10, 4], "regular")
		btn_load.pressed.connect(func() -> void: execute_load_slot(sid))
		btn_box.add_child(btn_load)
		row_btns["load"] = btn_load

	if not is_auto and exists:
		var btn_del := Button.new()
		btn_del.name = "BtnDelete_%s" % sid
		btn_del.text = "刪除"
		btn_del.custom_minimum_size = Vector2(68.0, 34.0)
		_tb.style_danger_button(btn_del, [8, 4], "regular")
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


func _clear_error() -> void:
	_set_error("")


func _show_confirm(action: String, slot_id: String, title_txt: String, body_txt: String, ok_text: String, extra_label: String = "") -> void:
	_pending_action = action
	_pending_slot_id = slot_id
	_pending_label = extra_label
	_confirm_title_lbl.text = title_txt
	_confirm_body_lbl.text = body_txt
	_confirm_ok_btn.text = ok_text
	_confirm_overlay.visible = true


func cancel_pending_action() -> void:
	_pending_action = ACTION_NONE
	_pending_slot_id = ""
	_pending_label = ""
	if _confirm_overlay != null:
		_confirm_overlay.visible = false


func confirm_pending_action() -> Dictionary:
	var act: String = _pending_action
	var sid: String = _pending_slot_id
	var lbl: String = _pending_label
	cancel_pending_action()
	if act == ACTION_OVERWRITE:
		return execute_save_to_slot(sid, lbl, true)
	if act == ACTION_DELETE:
		return execute_delete_slot(sid, true)
	if act == ACTION_LOAD_INGAME:
		return execute_load_slot(sid, true)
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
		_show_confirm(
			ACTION_OVERWRITE,
			slot_id,
			"確認覆蓋既有存檔",
			"槽位 %s 已有存檔「%s」，確定要覆蓋嗎？" % [slot_id, String(rec.get("save_label", slot_id))],
			"確認覆蓋",
			use_lbl
		)
		return {"ok": false, "pending_confirm": true}

	var res: Dictionary = _save_mgr.save_to_slot(_session, slot_id, use_lbl, _view_state_snapshot)
	if not bool(res.get("ok", false)):
		_set_error(String(res.get("error", "寫入存檔失敗")))
		return res
	refresh_slots()
	slots_changed.emit()
	save_completed.emit(slot_id, res)
	return res


func execute_load_slot(slot_id: String, skip_confirm: bool = false) -> Dictionary:
	_clear_error()
	if _save_mgr == null:
		_set_error("存檔管理服務尚未就緒")
		return {"ok": false, "error": _last_error}

	var rec: Dictionary = _find_slot_rec(slot_id)
	if not skip_confirm and _is_in_game and bool(rec.get("exists", false)):
		_show_confirm(
			ACTION_LOAD_INGAME,
			slot_id,
			"確認讀取存檔",
			"確定要讀取「%s」？目前進行中尚未儲存的進度將會遺失。" % String(rec.get("save_label", slot_id)),
			"確認載入"
		)
		return {"ok": false, "pending_confirm": true}

	var target_session: GameSession = _session if (_is_in_game and _session != null) else GameSession.new()
	var res: Dictionary = _save_mgr.load_from_slot(target_session, slot_id)
	if not bool(res.get("ok", false)):
		_set_error("讀取失敗（現役進度未受影響）：%s" % String(res.get("error", "存檔驗證未通過")))
		return res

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
		_show_confirm(
			ACTION_DELETE,
			slot_id,
			"確認刪除存檔",
			"確定要永久刪除 %s（%s）嗎？此操作無法復原。" % [slot_id, String(rec.get("save_label", slot_id))],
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
