class_name FoundingBookletPanel
extends Control
## G40-P1 《商號立業手帖》兩冊式可收合里程碑手帖（純 G8D 器物積木，零浮點、零白銀膨脹獎勵）。
## 停駐於大海圖右下角、嚴格位於右側船隊欄左緣之外；
## 收合態為精緻朱印小書卷鈕；展開態為素宣雙重朱絲欄卷冊（UI_Frame_Paper_Plain_Ruled），
## 宣紙內僅以毛筆枯筆線與留白分隔（禁套灰框），已成項目落「已成」朱紅篆印。

signal collapse_changed(collapsed: bool)
signal volume_changed(vol: int)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")

const PANEL_WIDTH_PX: float = 446.0
const COLLAPSED_MIN_W_PX: float = 178.0
const COLLAPSED_H_PX: float = 38.0
const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_VERMILION := Color("#8E261E")
const INK_MUTED := Color("#5C4938")

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _collapsed: bool = false
var _last_data: Dictionary = {}
var _collapsed_btn: Button = null
var _expanded_frame: UIPaperGridFrame = null
var _title_lbl: Label = null
var _btn_collapse: Button = null
var _btn_vol1: Button = null
var _btn_vol2: Button = null
var _rows_vbox: VBoxContainer = null
var _row_widgets: Array[Dictionary] = []
var _all_done_bar: HBoxContainer = null
var _all_done_seal: UISealBadge = null
var _btn_stow: Button = null
var _anim_tweens: Array[Tween] = []


func setup(assets: AssetProvider, tb: ThemeBuilder) -> void:
	name = "FirstVoyageGuideBar"
	_assets = assets
	_tb = tb
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	grow_horizontal = Control.GROW_DIRECTION_BEGIN
	grow_vertical = Control.GROW_DIRECTION_BEGIN

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	# 收合態：精緻書卷朱印小鈕
	_collapsed_btn = Button.new()
	_collapsed_btn.name = "BtnExpandFoundingBooklet"
	_collapsed_btn.text = "立業手帖（0 之 4）"
	_collapsed_btn.icon = _assets.get_scaled_icon_texture("UI_Icon_Seal_Stamp", 20)
	_collapsed_btn.expand_icon = false
	_collapsed_btn.icon_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_collapsed_btn.custom_minimum_size = Vector2(COLLAPSED_MIN_W_PX, COLLAPSED_H_PX)
	_collapsed_btn.focus_mode = Control.FOCUS_NONE
	_collapsed_btn.tooltip_text = "展開《商號立業手帖》查看本號立業與貨殖里程碑"
	_collapsed_btn.add_theme_constant_override("h_separation", 6)
	_collapsed_btn.add_theme_font_override("font", _tb.bold_font())
	_collapsed_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_collapsed_btn, [14, 6], "compact")
	UIMotion.attach_button_feedback(_collapsed_btn)
	_collapsed_btn.pressed.connect(func() -> void:
		_set_collapsed_internal(false)
	)
	_collapsed_btn.anchor_left = 1.0
	_collapsed_btn.anchor_right = 1.0
	_collapsed_btn.anchor_top = 1.0
	_collapsed_btn.anchor_bottom = 1.0
	_collapsed_btn.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_collapsed_btn.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_collapsed_btn.offset_left = 0.0
	_collapsed_btn.offset_right = 0.0
	_collapsed_btn.offset_top = -COLLAPSED_H_PX
	_collapsed_btn.offset_bottom = 0.0
	add_child(_collapsed_btn)

	# 展開態：素宣雙重朱絲欄卷冊
	_expanded_frame = UIPaperGridFrame.new()
	_expanded_frame.name = "FoundingBookletExpandedFrame"
	_expanded_frame.setup(_assets, _tb, [], false)
	_expanded_frame.custom_minimum_size = Vector2(PANEL_WIDTH_PX, 0.0)
	_expanded_frame.mouse_filter = Control.MOUSE_FILTER_STOP
	_expanded_frame.anchor_left = 1.0
	_expanded_frame.anchor_right = 1.0
	_expanded_frame.anchor_top = 1.0
	_expanded_frame.anchor_bottom = 1.0
	_expanded_frame.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_expanded_frame.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_expanded_frame.offset_left = -PANEL_WIDTH_PX
	_expanded_frame.offset_right = 0.0
	_expanded_frame.offset_top = -360.0
	_expanded_frame.offset_bottom = 0.0
	add_child(_expanded_frame)

	var body: VBoxContainer = _expanded_frame.body_container()
	body.add_theme_constant_override("separation", 6)

	# 頂部標題列
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	body.add_child(hdr)

	var title_ico := TextureRect.new()
	title_ico.texture = _assets.get_scaled_icon_texture("UI_Icon_Seal_Stamp", 22)
	title_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	title_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	title_ico.custom_minimum_size = Vector2(22.0, 22.0)
	title_ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	title_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_ico.add_to_group("ui_decorative")
	hdr.add_child(title_ico)

	_title_lbl = Label.new()
	_title_lbl.text = "商號立業手帖"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 16)
	_title_lbl.add_theme_color_override("font_color", INK_DARK)
	hdr.add_child(_title_lbl)

	_btn_collapse = Button.new()
	_btn_collapse.name = "BtnCloseFirstVoyageGuide"
	_btn_collapse.text = "收合"
	_btn_collapse.custom_minimum_size = Vector2(64.0, 28.0)
	_btn_collapse.focus_mode = Control.FOCUS_NONE
	_btn_collapse.tooltip_text = "將《商號立業手帖》收合為右下角書卷鈕"
	_btn_collapse.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_collapse, [8, 2], "compact")
	UIMotion.attach_button_feedback(_btn_collapse)
	_btn_collapse.pressed.connect(func() -> void:
		_set_collapsed_internal(true)
	)
	hdr.add_child(_btn_collapse)

	# 上下冊切換頁籤
	var tab_row := HBoxContainer.new()
	tab_row.add_theme_constant_override("separation", 8)
	body.add_child(tab_row)

	_btn_vol1 = Button.new()
	_btn_vol1.name = "BtnBookletVol1"
	_btn_vol1.text = "上冊・開張立業"
	_btn_vol1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_vol1.custom_minimum_size = Vector2(0.0, 30.0)
	_btn_vol1.focus_mode = Control.FOCUS_NONE
	_btn_vol1.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_vol1, [8, 2], "compact")
	UIMotion.attach_button_feedback(_btn_vol1)
	_btn_vol1.pressed.connect(func() -> void:
		volume_changed.emit(1)
	)
	tab_row.add_child(_btn_vol1)

	_btn_vol2 = Button.new()
	_btn_vol2.name = "BtnBookletVol2"
	_btn_vol2.text = "待上冊印滿啟封"
	_btn_vol2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_vol2.custom_minimum_size = Vector2(0.0, 32.0)
	_btn_vol2.focus_mode = Control.FOCUS_NONE
	_btn_vol2.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_vol2, [8, 2], "compact")
	UIMotion.attach_button_feedback(_btn_vol2)
	_btn_vol2.pressed.connect(func() -> void:
		volume_changed.emit(2)
	)
	tab_row.add_child(_btn_vol2)

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 2)
	body.add_child(top_div)

	# 固定 4 列池化容器（M7-3 原地更新，禁跨 Tick 拆毀重建）
	_rows_vbox = VBoxContainer.new()
	_rows_vbox.name = "BookletMilestonesBox"
	_rows_vbox.add_theme_constant_override("separation", 4)
	body.add_child(_rows_vbox)

	_row_widgets.clear()
	for i in range(4):
		var rw_hb := HBoxContainer.new()
		rw_hb.name = "BookletMilestoneRow_%d" % (i + 1)
		rw_hb.add_theme_constant_override("separation", 10)
		rw_hb.alignment = BoxContainer.ALIGNMENT_CENTER
		_rows_vbox.add_child(rw_hb)

		var seal := UISealBadge.new()
		seal.setup(_assets, _tb, "未成", 40)
		rw_hb.add_child(seal)

		var txt_vb := VBoxContainer.new()
		txt_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		txt_vb.add_theme_constant_override("separation", 2)
		rw_hb.add_child(txt_vb)

		var title_line := HBoxContainer.new()
		title_line.add_theme_constant_override("separation", 6)
		txt_vb.add_child(title_line)

		var m_title := Label.new()
		m_title.name = "FirstVoyageStep_%d" % (i + 1)
		m_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		m_title.add_theme_font_override("font", _tb.bold_font())
		m_title.add_theme_font_size_override("font_size", 14)
		m_title.add_theme_color_override("font_color", INK_DARK)
		title_line.add_child(m_title)

		var m_date := Label.new()
		m_date.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		m_date.add_theme_font_size_override("font_size", 12)
		m_date.add_theme_color_override("font_color", INK_VERMILION)
		_tb.apply_numeric_font(m_date)
		title_line.add_child(m_date)

		var m_desc := Label.new()
		m_desc.custom_minimum_size = Vector2(PANEL_WIDTH_PX - 128.0, 0.0)
		m_desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		m_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		m_desc.add_theme_font_size_override("font_size", 12)
		m_desc.add_theme_color_override("font_color", INK_SUB)
		txt_vb.add_child(m_desc)

		var m_prog := Label.new()
		m_prog.add_theme_font_size_override("font_size", 12)
		m_prog.add_theme_color_override("font_color", INK_MUTED)
		_tb.apply_numeric_font(m_prog)
		txt_vb.add_child(m_prog)

		_row_widgets.append({
			"hbox": rw_hb,
			"seal": seal,
			"title": m_title,
			"date": m_date,
			"desc": m_desc,
			"prog": m_prog,
		})

		if i < 3:
			var div := UIInkDivider.new()
			div.setup(_assets, 8, 1)
			div.modulate = Color(1.0, 1.0, 1.0, 0.55)
			_rows_vbox.add_child(div)

	# 全八印圓滿列
	_all_done_bar = HBoxContainer.new()
	_all_done_bar.name = "BookletAllDoneBar"
	_all_done_bar.visible = false
	_all_done_bar.add_theme_constant_override("separation", 10)
	_all_done_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	body.add_child(_all_done_bar)

	_all_done_seal = UISealBadge.new()
	_all_done_seal.setup(_assets, _tb, "大業初成", 44)
	_all_done_bar.add_child(_all_done_seal)

	var done_lbl := Label.new()
	done_lbl.text = "八印齊備　商號根基已成"
	done_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	done_lbl.add_theme_font_override("font", _tb.bold_font())
	done_lbl.add_theme_font_size_override("font_size", 13)
	done_lbl.add_theme_color_override("font_color", INK_VERMILION)
	_all_done_bar.add_child(done_lbl)

	_btn_stow = Button.new()
	_btn_stow.name = "BtnStowBooklet"
	_btn_stow.text = "收入書匣（收合）"
	_btn_stow.custom_minimum_size = Vector2(138.0, 30.0)
	_btn_stow.focus_mode = Control.FOCUS_NONE
	_btn_stow.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_stow, [8, 2], "compact")
	UIMotion.attach_button_feedback(_btn_stow)
	_btn_stow.pressed.connect(func() -> void:
		_set_collapsed_internal(true)
	)
	_all_done_bar.add_child(_btn_stow)

	_apply_collapse_visibility(true)


func apply_data(data: Dictionary) -> void:
	_last_data = data.duplicate(true)
	if data.is_empty():
		return
	var next_col: bool = bool(data.get("collapsed", _collapsed))
	_collapsed = next_col
	var badge_txt: String = String(data.get("summary_badge_text", "立業手帖（0 之 4）"))
	if _collapsed_btn != null:
		_collapsed_btn.text = badge_txt

	var v2_unlocked: bool = bool(data.get("volume2_unlocked", false))
	var active_vol: int = 2 if (int(data.get("active_volume", 1)) == 2 and v2_unlocked) else 1
	var v1_done: int = int(data.get("vol1_done", 0))
	var v1_total: int = int(data.get("vol1_total", 4))
	var v2_done: int = int(data.get("vol2_done", 0))
	var v2_total: int = int(data.get("vol2_total", 4))

	if _btn_vol1 != null:
		_btn_vol1.text = "上冊・開張立業（%d 之 %d）" % [v1_done, v1_total]
		_btn_vol1.disabled = false
		_btn_vol1.modulate = Color(1.0, 1.0, 1.0, 1.0)
		if active_vol == 1:
			_tb.style_primary_button(_btn_vol1, [8, 2], "compact")
		else:
			_tb.style_secondary_button(_btn_vol1, [8, 2], "compact")
	if _btn_vol2 != null:
		if v2_unlocked:
			_btn_vol2.text = "下冊・貨殖興業（%d 之 %d）" % [v2_done, v2_total]
			_btn_vol2.disabled = false
			_btn_vol2.modulate = Color(1.0, 1.0, 1.0, 1.0)
			if active_vol == 2:
				_tb.style_primary_button(_btn_vol2, [8, 2], "compact")
			else:
				_tb.style_secondary_button(_btn_vol2, [8, 2], "compact")
			_btn_vol2.tooltip_text = "檢視下冊《貨殖興業》中後期商戰里程碑"
		else:
			_btn_vol2.text = "待上冊印滿啟封"
			_btn_vol2.disabled = true
			_btn_vol2.modulate = Color(1.0, 1.0, 1.0, 1.0)
			_tb.style_secondary_button(_btn_vol2, [8, 2], "compact")
			_btn_vol2.add_theme_color_override("font_disabled_color", Color("#DFD3BD"))
			_btn_vol2.tooltip_text = "上冊四印全數蓋滿後自動翻頁解鎖"

	var rows: Array = (data.get("vol2_rows", []) if active_vol == 2 else data.get("vol1_rows", [])) as Array
	for i in range(_row_widgets.size()):
		var w: Dictionary = _row_widgets[i]
		var hb: HBoxContainer = w["hbox"] as HBoxContainer
		if i >= rows.size():
			hb.visible = false
			continue
		hb.visible = true
		var rd: Dictionary = rows[i] as Dictionary
		var achieved: bool = bool(rd.get("achieved", false))
		var is_new: bool = bool(rd.get("is_new", false))
		var seal: UISealBadge = w["seal"] as UISealBadge
		var title_l: Label = w["title"] as Label
		var date_l: Label = w["date"] as Label
		var desc_l: Label = w["desc"] as Label
		var prog_l: Label = w["prog"] as Label

		title_l.text = String(rd.get("title", ""))
		desc_l.text = String(rd.get("desc", ""))
		if achieved:
			seal.set_seal_text("已成")
			seal.modulate = Color(1.0, 1.0, 1.0, 1.0)
			title_l.add_theme_color_override("font_color", INK_VERMILION)
			var era_s: String = String(rd.get("achieved_era_date", ""))
			date_l.text = era_s if not era_s.is_empty() else "已落印"
			date_l.visible = true
			prog_l.text = String(rd.get("progress_text", ""))
			if is_new:
				_play_seal_stamp_anim(seal)
		else:
			seal.set_seal_text("未成")
			seal.modulate = Color(0.55, 0.50, 0.44, 0.42)
			title_l.add_theme_color_override("font_color", INK_DARK)
			date_l.text = ""
			date_l.visible = false
			prog_l.text = String(rd.get("progress_text", ""))

	if _all_done_bar != null:
		_all_done_bar.visible = bool(data.get("all_done", false))
	_apply_collapse_visibility(true)
	if _collapsed_btn != null and _collapsed_btn.visible:
		_collapsed_btn.reset_size()
		var cb_ms: Vector2 = _collapsed_btn.get_combined_minimum_size()
		var cb_w: float = maxf(COLLAPSED_MIN_W_PX, cb_ms.x)
		_collapsed_btn.offset_left = -cb_w
		_collapsed_btn.offset_right = 0.0
		_collapsed_btn.offset_top = -maxf(COLLAPSED_H_PX, cb_ms.y)
		_collapsed_btn.offset_bottom = 0.0
	if _expanded_frame != null and _expanded_frame.visible:
		_refit_expanded_frame()
		call_deferred("_refit_expanded_frame")


func _refit_expanded_frame() -> void:
	if _expanded_frame == null or not _expanded_frame.visible:
		return
	_expanded_frame.size.x = PANEL_WIDTH_PX
	_expanded_frame.reset_size()
	var ms: Vector2 = _expanded_frame.get_combined_minimum_size()
	var w_eff: float = maxf(PANEL_WIDTH_PX, ms.x)
	var h_eff: float = clampf(ms.y, 260.0, 440.0)
	_expanded_frame.offset_left = -w_eff
	_expanded_frame.offset_right = 0.0
	_expanded_frame.offset_top = -h_eff
	_expanded_frame.offset_bottom = 0.0
	_expanded_frame.size = Vector2(w_eff, h_eff)


func _play_seal_stamp_anim(seal: UISealBadge) -> void:
	if seal == null or UIMotion.is_instant():
		if seal != null:
			seal.scale = Vector2.ONE
		return
	seal.pivot_offset = seal.size * 0.5
	seal.scale = Vector2(1.48, 1.48)
	var tw: Tween = seal.create_tween()
	tw.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(seal, "scale", Vector2.ONE, 0.24)
	_anim_tweens.append(tw)


func _set_collapsed_internal(col: bool) -> void:
	_collapsed = col
	_apply_collapse_visibility(UIMotion.is_instant())
	collapse_changed.emit(col)


func _apply_collapse_visibility(instant: bool) -> void:
	if _collapsed_btn != null:
		_collapsed_btn.visible = _collapsed
	if _expanded_frame != null:
		if _collapsed:
			_expanded_frame.visible = false
		else:
			_expanded_frame.visible = true
			if instant:
				_expanded_frame.modulate.a = 1.0
				_expanded_frame.scale = Vector2.ONE
			else:
				_expanded_frame.pivot_offset = _expanded_frame.size
				_expanded_frame.modulate.a = 0.0
				var tw: Tween = _expanded_frame.create_tween()
				tw.tween_property(_expanded_frame, "modulate:a", 1.0, 0.16)
				_anim_tweens.append(tw)


func is_collapsed() -> bool:
	return _collapsed


func get_expanded_panel() -> Control:
	return _expanded_frame


func get_collapsed_button() -> Button:
	return _collapsed_btn


func get_last_data() -> Dictionary:
	return _last_data.duplicate(true)
