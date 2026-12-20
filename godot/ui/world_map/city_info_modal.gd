extends Control
## G8C 批次二「10. 城市信息彈窗」（嚴守 940×704 基準矩形與 safe_inset >= 34）：
## 1. 換裝 UI_Panel_Drawer_Main、UIPlaqueHeader（古銅關閉方扣，零括號熱鍵）、UIInkDivider、
##    UIPaperGridFrame（朱絲欄宣紙內框）、UIBeadGauge（算珠量表）與 UIMotion；
## 2. 移除 [城][民][產][建] 單字方印與 ColorRect 比例條／LED 燈號，統一改為高對比墨色與算珠；
## 3. 保留完整 7 項 get_controls() 鍵名與既有公開介面契約。

signal modal_closed()

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")

const FRAME_MARGIN_PX: int = 36
const INK_DARK: Color = Color("#2B2623")
const INK_SUB: Color = Color("#5C4938")
const INK_BRONZE: Color = Color("#6E5229")

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _port_icon: TextureRect = null
var _title_lbl: Label = null
var _gov_lbl: Label = null
var _pop_badge_lbl: Label = null
var _depth_tax_lbl: Label = null
var _pop_cards_grid: GridContainer = null
var _specialty_box: VBoxContainer = null
var _bldg_tiles_box: HBoxContainer = null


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
	_backdrop.name = "CityInfoBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.city_info_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 300)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 168)) - top_h))
	var fw: float = float(int(rcfg.get("w", 940)))
	var fh: float = float(int(rcfg.get("h", 704)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "CityInfoModalFrame"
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

	var root_vb := VBoxContainer.new()
	root_vb.name = "CityInfoRootVBox"
	root_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_theme_constant_override("separation", 6)
	_frame_panel.add_child(root_vb)

	# 置頂烏木嵌銅標題木匾（含港口地標徽章與古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "城市信息", "管轄政權：—", true, true)
	_plaque.close_requested.connect(close_modal)
	root_vb.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "CityInfoTitle"
	_gov_lbl = _plaque.get_subtitle_label()
	_gov_lbl.name = "CityInfoGovLabel"
	var close_btn: Button = _plaque.get_close_button()
	if close_btn != null:
		close_btn.name = "BtnCloseCityInfo"
		close_btn.tooltip_text = "關閉（Esc）"

	var hdr_row: HBoxContainer = _plaque.get_header_row()
	if hdr_row != null:
		var ico_slot := PanelContainer.new()
		ico_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ico_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(2, 2))
		hdr_row.add_child(ico_slot)
		hdr_row.move_child(ico_slot, 0)
		_port_icon = TextureRect.new()
		_port_icon.custom_minimum_size = Vector2(36.0, 36.0)
		_port_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_port_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_port_icon.add_to_group("ui_decorative")
		ico_slot.add_child(_port_icon)

	# 精簡 KPI 徽章列
	var kpi_row := HBoxContainer.new()
	kpi_row.add_theme_constant_override("separation", 10)
	root_vb.add_child(kpi_row)

	_pop_badge_lbl = _make_kpi_card(kpi_row, "城池總人口", "0 人", "CityTotalPopBadge")
	_depth_tax_lbl = _make_kpi_card(kpi_row, "港深與貿易稅", "—", "CityDepthTaxBadge")

	# 中段雙聯朱絲欄宣紙內框
	var mid_split := HBoxContainer.new()
	mid_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid_split.add_theme_constant_override("separation", 10)
	root_vb.add_child(mid_split)

	# 左聯：四階層人口結構（2×2 紋理微卡 ＋ 五態算珠）
	var left_frame := UIPaperGridFrame.new()
	left_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_stretch_ratio = 1.04
	left_frame.setup(_assets, _tb, [])
	mid_split.add_child(left_frame)
	var lvb: VBoxContainer = left_frame.body_container()
	lvb.add_theme_constant_override("separation", 8)

	var l_hdr := Label.new()
	l_hdr.text = "城內人口結構（四階層分佈）"
	l_hdr.add_theme_font_override("font", _tb.bold_font())
	l_hdr.add_theme_font_size_override("font_size", 14)
	l_hdr.add_theme_color_override("font_color", INK_DARK)
	lvb.add_child(l_hdr)

	var l_div := UIInkDivider.new()
	l_div.setup(_assets, 8, 1)
	lvb.add_child(l_div)

	_pop_cards_grid = GridContainer.new()
	_pop_cards_grid.name = "PopulationClassCards"
	_pop_cards_grid.columns = 2
	_pop_cards_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_pop_cards_grid.add_theme_constant_override("h_separation", 8)
	_pop_cards_grid.add_theme_constant_override("v_separation", 8)
	lvb.add_child(_pop_cards_grid)

	# 右聯：本城特產與市價（朱絲欄 ＋ 算珠價位帶）
	var right_frame := UIPaperGridFrame.new()
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 0.96
	right_frame.setup(_assets, _tb, [])
	mid_split.add_child(right_frame)
	var rvb: VBoxContainer = right_frame.body_container()
	rvb.add_theme_constant_override("separation", 8)

	var r_hdr := Label.new()
	r_hdr.text = "本城特產與邊際市價"
	r_hdr.add_theme_font_override("font", _tb.bold_font())
	r_hdr.add_theme_font_size_override("font_size", 14)
	r_hdr.add_theme_color_override("font_color", INK_DARK)
	rvb.add_child(r_hdr)

	var r_div := UIInkDivider.new()
	r_div.setup(_assets, 8, 1)
	rvb.add_child(r_div)

	var r_scroll := ScrollContainer.new()
	r_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	r_scroll.clip_contents = true
	r_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	rvb.add_child(r_scroll)

	_specialty_box = VBoxContainer.new()
	_specialty_box.name = "CitySpecialtiesBox"
	_specialty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_specialty_box.add_theme_constant_override("separation", 6)
	_tb.wrap_scroll_content(r_scroll, _specialty_box, 14)

	var mid_div := UIInkDivider.new()
	mid_div.setup(_assets, 8, 1)
	root_vb.add_child(mid_div)

	# 底部：全城建築分佈 6 張微凹統計卡
	var b_hdr := Label.new()
	b_hdr.text = "全城建築分佈"
	b_hdr.add_theme_font_override("font", _tb.bold_font())
	b_hdr.add_theme_font_size_override("font_size", 14)
	b_hdr.add_theme_color_override("font_color", INK_DARK)
	root_vb.add_child(b_hdr)

	_bldg_tiles_box = HBoxContainer.new()
	_bldg_tiles_box.name = "CityBuildingTiles"
	_bldg_tiles_box.add_theme_constant_override("separation", 8)
	root_vb.add_child(_bldg_tiles_box)


func _make_kpi_card(parent: HBoxContainer, cap_txt: String, init_val: String, val_name: String) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 6))
	parent.add_child(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	card.add_child(hb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap.add_theme_font_size_override("font_size", 13)
	cap.add_theme_color_override("font_color", INK_SUB)
	hb.add_child(cap)
	var val := Label.new()
	val.name = val_name
	val.text = init_val
	val.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 15)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	hb.add_child(val)
	return val


func _make_row_style(row_idx: int, pad_h: int = 8, pad_v: int = 6) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if (row_idx % 2) == 1:
		sb.bg_color = Color(0.45, 0.34, 0.20, 0.06)
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	sb.border_color = Color(0.71, 0.65, 0.54, 0.34)
	sb.border_width_bottom = 1
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func open_modal(city_id: String) -> void:
	_city_id = city_id
	visible = true
	refresh()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_city_info_data(_city_id)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var tier: int = int(d.get("port_tier", 1))
	_port_icon.texture = _assets.get_port_texture(tier)
	_title_lbl.text = "%s（Lv.%d 港口）" % [String(d.get("name_zh", _city_id)), tier]
	_gov_lbl.text = "管轄政權：%s" % String(d.get("gov_name_zh", "自由港"))
	_pop_badge_lbl.text = String(d.get("total_population_text", "0 人"))
	_depth_tax_lbl.text = "%s · 稅率 %s" % [String(d.get("depth_label_zh", "")), String(d.get("tax_text", "2%"))]

	_clear_children(_pop_cards_grid)
	var class_rows: Array = d.get("class_rows", [])
	for c_i in range(class_rows.size()):
		var cr: Dictionary = class_rows[c_i]
		var bp: int = clampi(int(cr.get("ratio_bp", 0)), 0, 10000)
		var pct_int: int = int(round(float(bp) / 100.0))

		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.size_flags_vertical = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8))
		_pop_cards_grid.add_child(card)

		var cvb := VBoxContainer.new()
		cvb.alignment = BoxContainer.ALIGNMENT_CENTER
		cvb.add_theme_constant_override("separation", 5)
		card.add_child(cvb)

		var chb := HBoxContainer.new()
		chb.add_theme_constant_override("separation", 6)
		cvb.add_child(chb)

		var c_nm := Label.new()
		c_nm.text = String(cr["name_zh"])
		c_nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		c_nm.add_theme_font_override("font", _tb.bold_font())
		c_nm.add_theme_font_size_override("font_size", 14)
		c_nm.add_theme_color_override("font_color", INK_DARK)
		chb.add_child(c_nm)

		var c_pct := Label.new()
		c_pct.text = String(cr["pct_text"])
		c_pct.add_theme_font_size_override("font_size", 13)
		c_pct.add_theme_color_override("font_color", INK_SUB)
		_tb.apply_numeric_font(c_pct)
		chb.add_child(c_pct)

		var c_cnt := Label.new()
		c_cnt.text = String(cr["count_text"])
		c_cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		c_cnt.add_theme_font_size_override("font_size", 18)
		c_cnt.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_bold_numeric_font(c_cnt)
		cvb.add_child(c_cnt)

		var gauge := UIBeadGauge.new()
		var bead_state: int = clampi(c_i + 1, 1, 4)
		gauge.setup(_assets, _tb, pct_int, 5, 16, "", bead_state)
		cvb.add_child(gauge)

	_clear_children(_specialty_box)
	var specs: Array = d.get("specialties", [])
	if specs.is_empty():
		var e_lbl := Label.new()
		e_lbl.text = "本港尚無標註特產商品"
		e_lbl.add_theme_font_size_override("font_size", 13)
		e_lbl.add_theme_color_override("font_color", INK_SUB)
		_specialty_box.add_child(e_lbl)
	else:
		var sp_grid := GridContainer.new()
		sp_grid.columns = 2
		sp_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sp_grid.add_theme_constant_override("h_separation", 8)
		sp_grid.add_theme_constant_override("v_separation", 8)
		_specialty_box.add_child(sp_grid)

		for s_i in range(specs.size()):
			var sp: Dictionary = specs[s_i]
			var sp_card := PanelContainer.new()
			sp_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sp_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 7))
			sp_grid.add_child(sp_card)

			var svb := VBoxContainer.new()
			svb.add_theme_constant_override("separation", 5)
			sp_card.add_child(svb)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 6)
			svb.add_child(shb)

			var gslot := PanelContainer.new()
			gslot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(2, 2))
			shb.add_child(gslot)

			var gico := TextureRect.new()
			gico.texture = _assets.get_good_texture(String(sp["good_id"]))
			gico.custom_minimum_size = Vector2(26.0, 26.0)
			gico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			gico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			gico.add_to_group("ui_decorative")
			gslot.add_child(gico)

			var gnm := Label.new()
			gnm.text = "★ %s" % String(sp["name_zh"])
			gnm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			gnm.clip_text = true
			gnm.add_theme_font_override("font", _tb.bold_font())
			gnm.add_theme_font_size_override("font_size", 14)
			gnm.add_theme_color_override("font_color", INK_DARK)
			shb.add_child(gnm)

			var bot_hb := HBoxContainer.new()
			bot_hb.add_theme_constant_override("separation", 6)
			svb.add_child(bot_hb)

			var band: int = clampi(int(sp.get("band", 2)), 1, 4)
			var b_gauge := UIBeadGauge.new()
			b_gauge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			b_gauge.setup(_assets, _tb, band * 25, 4, 15, "", band)
			bot_hb.add_child(b_gauge)

			var px_lbl := Label.new()
			px_lbl.text = String(sp["spot_price_text"])
			px_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			px_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			px_lbl.add_theme_font_size_override("font_size", 14)
			px_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(px_lbl)
			bot_hb.add_child(px_lbl)

	_clear_children(_bldg_tiles_box)
	var bc: Dictionary = d.get("building_counts", {})
	var tile_specs: Array = [
		["民居院落", "%d 棟" % int(bc.get("housing", 0)), "含三圈住宅"],
		["各類工坊", "%d 間" % int(bc.get("workshop", 0)), "城營／私營"],
		["商棧貨倉", "%d 座" % int(bc.get("warehouse", 1)), "公倉＋本號" if int(bc.get("player_warehouse", 0)) > 0 else "僅市政公倉"],
		["造船塢", "%d 座" % int(bc.get("shipyard", 1)), String(bc.get("shipyard_tier_zh", "小型船廠"))],
		["港口市集", "%d 處" % int(bc.get("market", 1)), "五段曲線交易"],
		["牙行商會", "%d 館" % int(bc.get("broker_guild", 1)), "延遲郵袋情報"],
	]
	for t_i in range(tile_specs.size()):
		var t: Array = tile_specs[t_i]
		var tile := PanelContainer.new()
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tile.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 6))
		_bldg_tiles_box.add_child(tile)

		var tvb := VBoxContainer.new()
		tvb.add_theme_constant_override("separation", 2)
		tile.add_child(tvb)

		var t_nm := Label.new()
		t_nm.text = String(t[0])
		t_nm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t_nm.add_theme_font_override("font", _tb.bold_font())
		t_nm.add_theme_font_size_override("font_size", 13)
		t_nm.add_theme_color_override("font_color", INK_DARK)
		tvb.add_child(t_nm)

		var t_cnt := Label.new()
		t_cnt.text = String(t[1])
		t_cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t_cnt.add_theme_font_size_override("font_size", 18)
		t_cnt.add_theme_color_override("font_color", INK_BRONZE)
		_tb.apply_bold_numeric_font(t_cnt)
		tvb.add_child(t_cnt)

		var t_sub := Label.new()
		t_sub.text = String(t[2])
		t_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t_sub.add_theme_font_size_override("font_size", 12)
		t_sub.add_theme_color_override("font_color", INK_SUB)
		tvb.add_child(t_sub)


func _clear_children(node: Node) -> void:
	for ch in node.get_children():
		node.remove_child(ch)
		ch.queue_free()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func last_data() -> Dictionary:
	return _last_data.duplicate(true)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"title_label": _title_lbl,
		"pop_badge_label": _pop_badge_lbl,
		"depth_tax_label": _depth_tax_lbl,
		"pop_cards_grid": _pop_cards_grid,
		"specialties_box": _specialty_box,
		"bldg_tiles_box": _bldg_tiles_box,
	}
