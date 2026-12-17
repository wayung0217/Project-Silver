extends Control
## M6 批次四「⑨ 玩家工坊實業彈窗」（x=280, y=160, w=980, h=720）：
## 1. 頂部橫匾：自有工坊間數、總匠人聘僱圓環（在職 / 有效編制，全數聘滿或尚缺 N 人）、日營運支出與預估鎖價毛利；
## 2. 有自有工坊態：產品貨圖徽章卡片列（T1/T2/T3、聘僱進度條、預估日產量）＋ 校正後四宮格成本損益卡
##    （鎖價原料成本／每日工資／方案 A 定額地租［停工封存照繳］／單件成本［0 產出顯示停產無產出防除零］＋鎖價毛利）；
## 3. 開局 0 座空置態：明代空置實業印匾 ＋ 本城特產圖示 ＋ T1/T2/T3 定額地租與 30 人標準編制參考。

signal modal_closed()

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const BASIS_POINTS_DEN_F: float = 10000.0


class HiringRingView extends Control:
	var _ratio_bp: int = 0
	var _label_text: String = "0/0"
	var _assets: AssetProvider = null
	var _tb: ThemeBuilder = null

	func _init() -> void:
		custom_minimum_size = Vector2(58.0, 58.0)

	func set_ring_value(ratio_bp: int, label_text: String, assets: AssetProvider, tb: ThemeBuilder) -> void:
		_ratio_bp = clampi(ratio_bp, 0, 10000)
		_label_text = label_text
		_assets = assets
		_tb = tb
		queue_redraw()

	func _draw() -> void:
		if _assets == null or _tb == null:
			return
		var center := size * 0.5
		var r: float = minf(size.x, size.y) * 0.40
		draw_arc(center, r, 0.0, TAU, 36, _assets.color_of("lamp_off"), 5.5, true)
		if _ratio_bp > 0:
			var frac: float = float(_ratio_bp) / BASIS_POINTS_DEN_F
			var col: Color = _assets.color_of("profit_green") if _ratio_bp >= 10000 else _assets.color_of("hull_amber")
			draw_arc(center, r, -PI * 0.5, -PI * 0.5 + TAU * frac, 36, col, 5.5, true)
		draw_string(
			_tb.numeric_font(),
			Vector2(0.0, center.y + 4.0),
			_label_text,
			HORIZONTAL_ALIGNMENT_CENTER,
			size.x,
			11,
			_assets.color_of("charcoal_ink")
		)


var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _workshops_override: Variant = null
var _last_data: Dictionary = {}

var _frame_panel: PanelContainer = null
var _title_lbl: Label = null
var _count_lbl: Label = null
var _hire_ring: HiringRingView = null
var _hire_status_lbl: Label = null
var _opex_margin_lbl: Label = null

var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _empty_spec_box: HBoxContainer = null
var _empty_tier_ref_box: HBoxContainer = null

var _populated_scroll: ScrollContainer = null
var _cards_vbox: VBoxContainer = null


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
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.65)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var rcfg: Dictionary = _assets.player_workshop_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 280)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 160)) - top_h))
	var fw: float = float(int(rcfg.get("w", 980)))
	var fh: float = float(int(rcfg.get("h", 720)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "PlayerWorkshopModalFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = fx
	_frame_panel.offset_top = fy
	_frame_panel.offset_right = fx + fw
	_frame_panel.offset_bottom = fy + fh
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel, [18, 18, 14, 14])
	add_child(_frame_panel)

	var page := PanelContainer.new()
	page.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(16, 12))
	_frame_panel.add_child(page)

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 10)
	page.add_child(root_vb)

	# 頂部橫匾
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 12)
	root_vb.add_child(hdr)

	var title_vb := VBoxContainer.new()
	title_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vb.add_theme_constant_override("separation", 2)
	hdr.add_child(title_vb)

	_title_lbl = Label.new()
	_title_lbl.name = "PlayerWorkshopTitle"
	_title_lbl.text = "⚒ 本號工坊實業"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 22)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	title_vb.add_child(_title_lbl)

	_count_lbl = Label.new()
	_count_lbl.text = "自有工坊：0 間（標準滿編 30 人/座）"
	_count_lbl.add_theme_font_size_override("font_size", 13)
	_count_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_count_lbl)
	title_vb.add_child(_count_lbl)

	var ring_card := PanelContainer.new()
	ring_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(8, 4, false))
	hdr.add_child(ring_card)
	var rhb := HBoxContainer.new()
	rhb.add_theme_constant_override("separation", 8)
	ring_card.add_child(rhb)

	_hire_ring = HiringRingView.new()
	_hire_ring.name = "WorkshopHiringRing"
	rhb.add_child(_hire_ring)

	var r_txt_vb := VBoxContainer.new()
	r_txt_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	rhb.add_child(r_txt_vb)
	var r_cap := Label.new()
	r_cap.text = "匠人聘僱"
	r_cap.add_theme_font_size_override("font_size", 11)
	r_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	r_txt_vb.add_child(r_cap)
	_hire_status_lbl = Label.new()
	_hire_status_lbl.text = "0 / 0 人"
	_hire_status_lbl.add_theme_font_size_override("font_size", 13)
	_hire_status_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_hire_status_lbl)
	r_txt_vb.add_child(_hire_status_lbl)

	var op_card := PanelContainer.new()
	op_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 6, true))
	hdr.add_child(op_card)
	var op_vb := VBoxContainer.new()
	op_vb.add_theme_constant_override("separation", 1)
	op_card.add_child(op_vb)
	var op_cap := Label.new()
	op_cap.text = "總營運支出 ／ 預估鎖價毛利"
	op_cap.add_theme_font_size_override("font_size", 11)
	op_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	op_vb.add_child(op_cap)
	_opex_margin_lbl = Label.new()
	_opex_margin_lbl.text = "0.0 兩/日 ／ 0.0 兩/日"
	_opex_margin_lbl.add_theme_font_size_override("font_size", 14)
	_opex_margin_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_opex_margin_lbl)
	op_vb.add_child(_opex_margin_lbl)

	var btn_close := Button.new()
	btn_close.name = "BtnClosePlayerWorkshop"
	btn_close.text = "✕"
	btn_close.custom_minimum_size = Vector2(38.0, 38.0)
	_tb.style_secondary_button(btn_close, [8, 4])
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 2.0)
	div.color = _assets.color_of("bronze_gold")
	root_vb.add_child(div)

	# 狀態 1：開局 0 座空置態
	_empty_container = VBoxContainer.new()
	_empty_container.name = "WorkshopEmptyStateContainer"
	_empty_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_container.add_theme_constant_override("separation", 12)
	root_vb.add_child(_empty_container)

	var plaque := PanelContainer.new()
	plaque.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(18, 20, true))
	_empty_container.add_child(plaque)
	var pvb := VBoxContainer.new()
	pvb.add_theme_constant_override("separation", 6)
	plaque.add_child(pvb)
	var p_seal := Label.new()
	p_seal.text = "【名下尚無工坊實業】"
	p_seal.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p_seal.add_theme_font_override("font", _tb.bold_font())
	p_seal.add_theme_font_size_override("font_size", 18)
	p_seal.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	pvb.add_child(p_seal)
	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本號尚無自有生產工坊 — 玩家手動建廠將於後續階段開放"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 15)
	_empty_plaque_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	pvb.add_child(_empty_plaque_lbl)

	var spec_hdr := Label.new()
	spec_hdr.text = "★ 本城特產產業參考"
	spec_hdr.add_theme_font_override("font", _tb.bold_font())
	spec_hdr.add_theme_font_size_override("font_size", 14)
	spec_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_empty_container.add_child(spec_hdr)

	_empty_spec_box = HBoxContainer.new()
	_empty_spec_box.add_theme_constant_override("separation", 10)
	_empty_container.add_child(_empty_spec_box)

	var lr_hdr := Label.new()
	lr_hdr.text = "📜 三級工坊方案 A 定額地租與標準編制參考（封存停工亦照繳）"
	lr_hdr.add_theme_font_override("font", _tb.bold_font())
	lr_hdr.add_theme_font_size_override("font_size", 14)
	lr_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_empty_container.add_child(lr_hdr)

	_empty_tier_ref_box = HBoxContainer.new()
	_empty_tier_ref_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_tier_ref_box.add_theme_constant_override("separation", 10)
	_empty_container.add_child(_empty_tier_ref_box)

	# 狀態 2：有自有工坊態
	_populated_scroll = ScrollContainer.new()
	_populated_scroll.name = "WorkshopPopulatedScroll"
	_populated_scroll.visible = false
	_populated_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_populated_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vb.add_child(_populated_scroll)

	_cards_vbox = VBoxContainer.new()
	_cards_vbox.name = "WorkshopCardsVBox"
	_cards_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cards_vbox.add_theme_constant_override("separation", 10)
	_populated_scroll.add_child(_cards_vbox)


func open_modal(city_id: String, workshops_override: Variant = null) -> void:
	_city_id = city_id
	_workshops_override = workshops_override
	visible = true
	refresh()


func close_modal() -> void:
	if not visible:
		return
	visible = false
	_workshops_override = null
	modal_closed.emit()


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_player_workshop_data(_city_id, _workshops_override)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var city_zh: String = String(d.get("name_zh", _city_id))
	var cnt: int = int(d.get("owned_count", 0))
	var std_w: int = int(d.get("standard_max_workers", 30))
	_title_lbl.text = "⚒ 【%s】本號工坊實業" % city_zh
	_count_lbl.text = "自有工坊：%d 間（標準滿編 %d 人/棟）" % [cnt, std_w]

	var act_w: int = int(d.get("total_active_workers", 0))
	var eff_w: int = int(d.get("total_effective_max_workers", 0))
	_hire_ring.set_ring_value(int(d.get("hire_ratio_bp", 0)), "%d/%d" % [act_w, eff_w], _assets, _tb)
	_hire_status_lbl.text = "%d / %d 人（%s）" % [act_w, eff_w, String(d.get("hire_summary_text", ""))]
	_opex_margin_lbl.text = "支出 %s ／ 毛利 %s" % [String(d.get("total_daily_cost_text", "0.0 兩/日")), String(d.get("total_est_margin_text", "0.0 兩/日"))]

	if cnt == 0:
		_empty_container.visible = true
		_populated_scroll.visible = false
		_render_empty_state()
	else:
		_empty_container.visible = false
		_populated_scroll.visible = true
		_render_populated_state()


func _render_empty_state() -> void:
	var d: Dictionary = _last_data
	_empty_plaque_lbl.text = "本號於【%s】尚無自有生產工坊 — 玩家手動建廠將於後續階段開放" % String(d.get("name_zh", _city_id))

	_clear_children(_empty_spec_box)
	var specs: Array = d.get("specialties", [])
	if specs.is_empty():
		var none_l := Label.new()
		none_l.text = "本港尚無標註特產商品"
		none_l.add_theme_font_size_override("font_size", 13)
		none_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_empty_spec_box.add_child(none_l)
	else:
		for sp_v in specs:
			var sp: Dictionary = sp_v
			var sc := PanelContainer.new()
			sc.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 6, false))
			_empty_spec_box.add_child(sc)
			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 6)
			sc.add_child(shb)
			var ico := TextureRect.new()
			ico.texture = _assets.get_good_texture(String(sp["good_id"]))
			ico.custom_minimum_size = Vector2(28.0, 28.0)
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			shb.add_child(ico)
			var lbl := Label.new()
			lbl.text = "★ %s (%s)" % [String(sp["name_zh"]), String(sp["spot_price_text"])]
			lbl.add_theme_font_size_override("font_size", 13)
			lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_numeric_font(lbl)
			shb.add_child(lbl)

	_clear_children(_empty_tier_ref_box)
	for tr_v in d.get("tier_land_rents", []):
		var tr: Dictionary = tr_v
		var tcard := PanelContainer.new()
		tcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tcard.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, false))
		_empty_tier_ref_box.add_child(tcard)
		var tvb := VBoxContainer.new()
		tvb.add_theme_constant_override("separation", 4)
		tcard.add_child(tvb)
		var t1 := Label.new()
		t1.text = String(tr["tier_label"])
		t1.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t1.add_theme_font_override("font", _tb.bold_font())
		t1.add_theme_font_size_override("font_size", 15)
		t1.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		tvb.add_child(t1)
		var t2 := Label.new()
		t2.text = "方案 A 地租：%s" % String(tr["land_rent_text"])
		t2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t2.add_theme_font_size_override("font_size", 14)
		t2.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
		_tb.apply_bold_numeric_font(t2)
		tvb.add_child(t2)
		var t3 := Label.new()
		t3.text = "標準編制：%d 名匠人" % int(d.get("standard_max_workers", 30))
		t3.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t3.add_theme_font_size_override("font_size", 12)
		t3.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_tb.apply_numeric_font(t3)
		tvb.add_child(t3)


func _render_populated_state() -> void:
	_clear_children(_cards_vbox)
	var rows: Array = _last_data.get("workshops", [])
	for i in range(rows.size()):
		var ws: Dictionary = rows[i]
		var card := PanelContainer.new()
		card.name = "WorkshopCard_%d" % i
		card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, false))
		_cards_vbox.add_child(card)

		var main_hb := HBoxContainer.new()
		main_hb.add_theme_constant_override("separation", 12)
		card.add_child(main_hb)

		# 左側：大尺寸產品徽章＋匠人聘僱進度條
		var left_vb := VBoxContainer.new()
		left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		left_vb.size_flags_stretch_ratio = 1.05
		left_vb.add_theme_constant_override("separation", 6)
		main_hb.add_child(left_vb)

		var top_hb := HBoxContainer.new()
		top_hb.add_theme_constant_override("separation", 8)
		left_vb.add_child(top_hb)

		var islot := PanelContainer.new()
		_tb.style_good_icon_slot(islot, 4)
		top_hb.add_child(islot)
		var ico := TextureRect.new()
		ico.texture = _assets.get_good_texture(String(ws["output_good_id"]))
		ico.custom_minimum_size = Vector2(44.0, 44.0)
		ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		islot.add_child(ico)

		var info_vb := VBoxContainer.new()
		info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info_vb.add_theme_constant_override("separation", 2)
		top_hb.add_child(info_vb)

		var nm_hb := HBoxContainer.new()
		nm_hb.add_theme_constant_override("separation", 6)
		info_vb.add_child(nm_hb)
		var nm_l := Label.new()
		nm_l.text = "%s工坊 (%s)" % [String(ws["output_good_name_zh"]), String(ws["tier_label"])]
		nm_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nm_l.add_theme_font_override("font", _tb.bold_font())
		nm_l.add_theme_font_size_override("font_size", 16)
		nm_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		nm_hb.add_child(nm_l)

		var st_l := Label.new()
		st_l.text = String(ws["status_text"])
		var sk: String = String(ws["status_kind"])
		var st_c: Color = _assets.color_of("profit_green") if sk == "full" else (_assets.color_of("badge_mothballed") if sk == "mothballed" else _assets.color_of("loss_red"))
		st_l.add_theme_font_override("font", _tb.bold_font())
		st_l.add_theme_font_size_override("font_size", 13)
		st_l.add_theme_color_override("font_color", st_c)
		nm_hb.add_child(st_l)

		var out_l := Label.new()
		out_l.text = "預估日產量：%s ｜ 耗料：%s" % [String(ws["out_qty_text"]), String(ws["input_summary"])]
		out_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		out_l.add_theme_font_size_override("font_size", 12)
		out_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_tb.apply_numeric_font(out_l)
		info_vb.add_child(out_l)

		var w_lbl := Label.new()
		w_lbl.text = "%s匠人：%d / %d 人" % [String(ws["worker_class_name_zh"]), int(ws["active_workers"]), int(ws["effective_max_workers"])]
		w_lbl.add_theme_font_size_override("font_size", 12)
		w_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_numeric_font(w_lbl)
		left_vb.add_child(w_lbl)

		var bar_bg := ColorRect.new()
		bar_bg.custom_minimum_size = Vector2(0.0, 8.0)
		bar_bg.color = _assets.color_of("good_slot_bg")
		left_vb.add_child(bar_bg)
		var bar_fill := ColorRect.new()
		bar_fill.anchor_left = 0.0
		bar_fill.anchor_top = 0.0
		bar_fill.anchor_bottom = 1.0
		bar_fill.anchor_right = clampf(float(int(ws["hire_ratio_bp"])) / BASIS_POINTS_DEN_F, 0.0, 1.0)
		bar_fill.color = st_c
		bar_bg.add_child(bar_fill)

		# 右側：校正後四宮格成本損益卡
		var quad_grid := GridContainer.new()
		quad_grid.columns = 2
		quad_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		quad_grid.size_flags_stretch_ratio = 1.15
		quad_grid.add_theme_constant_override("h_separation", 6)
		quad_grid.add_theme_constant_override("v_separation", 6)
		main_hb.add_child(quad_grid)

		_add_quad_cell(quad_grid, "當日鎖價原料成本", String(ws["mat_cost_text"]), _assets.color_of("charcoal_ink"))
		_add_quad_cell(quad_grid, "每日工資支出", String(ws["wage_text"]), _assets.color_of("charcoal_ink"))
		_add_quad_cell(quad_grid, "方案 A 定額地租（停工照繳）", String(ws["land_rent_text"]), _assets.color_of("bronze_dark"))
		var m_raw: int = int(ws["est_margin_raw"])
		var m_col: Color = _assets.color_of("profit_green") if m_raw > 0 else (_assets.color_of("loss_red") if m_raw < 0 else _assets.color_of("charcoal_ink"))
		_add_quad_cell(quad_grid, "單件成本 ／ 鎖價毛利", "%s ｜ %s" % [String(ws["unit_cost_text"]), String(ws["est_margin_text"])], m_col)


func _add_quad_cell(grid: GridContainer, cap_txt: String, val_txt: String, val_col: Color) -> void:
	var cell := PanelContainer.new()
	cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cell.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(0, false, 8, 5))
	grid.add_child(cell)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	cell.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 11)
	cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(cap)
	var val := Label.new()
	val.text = val_txt
	val.add_theme_font_size_override("font_size", 13)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)


func _clear_children(node: Node) -> void:
	for ch in node.get_children():
		node.remove_child(ch)
		ch.queue_free()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func last_data() -> Dictionary:
	return _last_data.duplicate(true)


func is_empty_state() -> bool:
	return int(_last_data.get("owned_count", 0)) == 0


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"title_label": _title_lbl,
		"count_label": _count_lbl,
		"empty_container": _empty_container,
		"populated_scroll": _populated_scroll,
		"cards_vbox": _cards_vbox,
	}
