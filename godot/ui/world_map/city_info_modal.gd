extends Control
## M6 批次四「⑩ 城市信息彈窗」（x=300, y=168, w=940, h=704）：
## 1. 頂部城池印匾：Lv1–Lv5 港口地標真圖、城名與管轄政權、總人口、港口深淺與貿易稅率；
## 2. 中段雙聯：左為 4 階層（貧民/中產/精英/富人）四色比例條與 4 張圖塊；右為本城啟用特產與 4 燈現價；
## 3. 底部：全城建築分佈 6 張明代木牌圖塊（民居／工坊／商棧／造船塢／市集／牙行）。

signal modal_closed()

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const LAMP_COUNT: int = 4
const LAMP_SIZE_PX: float = 8.0

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _last_data: Dictionary = {}

var _frame_panel: PanelContainer = null
var _port_icon: TextureRect = null
var _title_lbl: Label = null
var _gov_lbl: Label = null
var _pop_badge_lbl: Label = null
var _depth_tax_lbl: Label = null
var _pop_bar_box: HBoxContainer = null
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

	var backdrop := ColorRect.new()
	backdrop.name = "CityInfoBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.65)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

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
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel, [18, 18, 14, 14])
	add_child(_frame_panel)

	var page := PanelContainer.new()
	page.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(16, 12))
	_frame_panel.add_child(page)

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 10)
	page.add_child(root_vb)

	# 頂部城池印匾
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 12)
	root_vb.add_child(hdr)

	var ico_slot := PanelContainer.new()
	_tb.style_good_icon_slot(ico_slot, 4)
	hdr.add_child(ico_slot)

	_port_icon = TextureRect.new()
	_port_icon.custom_minimum_size = Vector2(54.0, 54.0)
	_port_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_port_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ico_slot.add_child(_port_icon)

	var title_vb := VBoxContainer.new()
	title_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vb.add_theme_constant_override("separation", 2)
	hdr.add_child(title_vb)

	_title_lbl = Label.new()
	_title_lbl.name = "CityInfoTitle"
	_title_lbl.text = "🏯 城市信息"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 22)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	title_vb.add_child(_title_lbl)

	_gov_lbl = Label.new()
	_gov_lbl.name = "CityInfoGovLabel"
	_gov_lbl.text = "管轄政權：—"
	_gov_lbl.add_theme_font_size_override("font_size", 13)
	_gov_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	title_vb.add_child(_gov_lbl)

	var badge_pop := PanelContainer.new()
	badge_pop.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 6, true))
	hdr.add_child(badge_pop)
	var bpop_vb := VBoxContainer.new()
	bpop_vb.add_theme_constant_override("separation", 1)
	badge_pop.add_child(bpop_vb)
	var bpop_cap := Label.new()
	bpop_cap.text = "城池總人口"
	bpop_cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	bpop_cap.add_theme_font_size_override("font_size", 11)
	bpop_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	bpop_vb.add_child(bpop_cap)
	_pop_badge_lbl = Label.new()
	_pop_badge_lbl.name = "CityTotalPopBadge"
	_pop_badge_lbl.text = "0 人"
	_pop_badge_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_pop_badge_lbl.add_theme_font_size_override("font_size", 16)
	_pop_badge_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_pop_badge_lbl)
	bpop_vb.add_child(_pop_badge_lbl)

	var badge_port := PanelContainer.new()
	badge_port.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 6, false))
	hdr.add_child(badge_port)
	var bport_vb := VBoxContainer.new()
	bport_vb.add_theme_constant_override("separation", 1)
	badge_port.add_child(bport_vb)
	var bport_cap := Label.new()
	bport_cap.text = "港深與貿易稅"
	bport_cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	bport_cap.add_theme_font_size_override("font_size", 11)
	bport_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	bport_vb.add_child(bport_cap)
	_depth_tax_lbl = Label.new()
	_depth_tax_lbl.name = "CityDepthTaxBadge"
	_depth_tax_lbl.text = "—"
	_depth_tax_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_depth_tax_lbl.add_theme_font_size_override("font_size", 14)
	_depth_tax_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_depth_tax_lbl)
	bport_vb.add_child(_depth_tax_lbl)

	var btn_close := Button.new()
	btn_close.name = "BtnCloseCityInfo"
	btn_close.text = "✕"
	btn_close.custom_minimum_size = Vector2(38.0, 38.0)
	_tb.style_secondary_button(btn_close, [8, 4])
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 2.0)
	div.color = _assets.color_of("bronze_gold")
	root_vb.add_child(div)

	# 中段雙聯面板
	var mid_split := HBoxContainer.new()
	mid_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid_split.add_theme_constant_override("separation", 12)
	root_vb.add_child(mid_split)

	# 左聯：4 階層人口結構
	var left_card := PanelContainer.new()
	left_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10))
	mid_split.add_child(left_card)

	var lvb := VBoxContainer.new()
	lvb.add_theme_constant_override("separation", 10)
	left_card.add_child(lvb)

	var lhdr := Label.new()
	lhdr.text = "👥 城內人口結構（四階層分佈）"
	lhdr.add_theme_font_override("font", _tb.bold_font())
	lhdr.add_theme_font_size_override("font_size", 15)
	lhdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	lvb.add_child(lhdr)

	_pop_bar_box = HBoxContainer.new()
	_pop_bar_box.name = "PopulationRatioBar"
	_pop_bar_box.custom_minimum_size = Vector2(0.0, 18.0)
	_pop_bar_box.add_theme_constant_override("separation", 2)
	lvb.add_child(_pop_bar_box)

	_pop_cards_grid = GridContainer.new()
	_pop_cards_grid.name = "PopulationClassCards"
	_pop_cards_grid.columns = 2
	_pop_cards_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_pop_cards_grid.add_theme_constant_override("h_separation", 8)
	_pop_cards_grid.add_theme_constant_override("v_separation", 8)
	lvb.add_child(_pop_cards_grid)

	# 右聯：本城特產與市價
	var right_card := PanelContainer.new()
	right_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10))
	mid_split.add_child(right_card)

	var rvb := VBoxContainer.new()
	rvb.add_theme_constant_override("separation", 8)
	right_card.add_child(rvb)

	var rhdr := Label.new()
	rhdr.text = "★ 本城特產與邊際市價"
	rhdr.add_theme_font_override("font", _tb.bold_font())
	rhdr.add_theme_font_size_override("font_size", 15)
	rhdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	rvb.add_child(rhdr)

	var r_scroll := ScrollContainer.new()
	r_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	r_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	rvb.add_child(r_scroll)

	_specialty_box = VBoxContainer.new()
	_specialty_box.name = "CitySpecialtiesBox"
	_specialty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_specialty_box.add_theme_constant_override("separation", 6)
	r_scroll.add_child(_specialty_box)

	# 底部：全城建築分佈 6 張明代木牌圖塊
	var bot_hdr := Label.new()
	bot_hdr.text = "🏯 全城建築分佈"
	bot_hdr.add_theme_font_override("font", _tb.bold_font())
	bot_hdr.add_theme_font_size_override("font_size", 15)
	bot_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	root_vb.add_child(bot_hdr)

	_bldg_tiles_box = HBoxContainer.new()
	_bldg_tiles_box.name = "CityBuildingTiles"
	_bldg_tiles_box.add_theme_constant_override("separation", 8)
	root_vb.add_child(_bldg_tiles_box)


func open_modal(city_id: String) -> void:
	_city_id = city_id
	visible = true
	refresh()


func close_modal() -> void:
	if not visible:
		return
	visible = false
	modal_closed.emit()


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_city_info_data(_city_id)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var tier: int = int(d.get("port_tier", 1))
	_port_icon.texture = _assets.get_port_texture(tier)
	_title_lbl.text = "🏯 %s（Lv.%d 港口總覽）" % [String(d.get("name_zh", _city_id)), tier]
	_gov_lbl.text = "管轄政權：%s" % String(d.get("gov_name_zh", "自由港"))
	_pop_badge_lbl.text = String(d.get("total_population_text", "0 人"))
	_depth_tax_lbl.text = "%s · 稅率 %s" % [String(d.get("depth_label_zh", "")), String(d.get("tax_text", "2%"))]

	_clear_children(_pop_bar_box)
	_clear_children(_pop_cards_grid)
	for cr_v in d.get("class_rows", []):
		var cr: Dictionary = cr_v
		var c_col: Color = _assets.color_of(String(cr["color_key"]))
		var seg := ColorRect.new()
		seg.color = c_col
		seg.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		seg.size_flags_stretch_ratio = float(maxi(50, int(cr["ratio_bp"])))
		_pop_bar_box.add_child(seg)

		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.size_flags_vertical = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(0, false, 10, 8))
		_pop_cards_grid.add_child(card)

		var cvb := VBoxContainer.new()
		cvb.add_theme_constant_override("separation", 3)
		card.add_child(cvb)

		var chb := HBoxContainer.new()
		chb.add_theme_constant_override("separation", 6)
		cvb.add_child(chb)

		var sw := ColorRect.new()
		sw.custom_minimum_size = Vector2(10.0, 14.0)
		sw.color = c_col
		chb.add_child(sw)

		var c_nm := Label.new()
		c_nm.text = String(cr["name_zh"])
		c_nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		c_nm.add_theme_font_override("font", _tb.bold_font())
		c_nm.add_theme_font_size_override("font_size", 14)
		c_nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		chb.add_child(c_nm)

		var c_pct := Label.new()
		c_pct.text = String(cr["pct_text"])
		c_pct.add_theme_font_size_override("font_size", 13)
		c_pct.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_tb.apply_numeric_font(c_pct)
		chb.add_child(c_pct)

		var c_cnt := Label.new()
		c_cnt.text = String(cr["count_text"])
		c_cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		c_cnt.add_theme_font_size_override("font_size", 18)
		c_cnt.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_bold_numeric_font(c_cnt)
		cvb.add_child(c_cnt)

	_clear_children(_specialty_box)
	var specs: Array = d.get("specialties", [])
	if specs.is_empty():
		var e_lbl := Label.new()
		e_lbl.text = "本港尚無標註特產商品"
		e_lbl.add_theme_font_size_override("font_size", 13)
		e_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_specialty_box.add_child(e_lbl)
	else:
		for s_i in range(specs.size()):
			var sp: Dictionary = specs[s_i]
			var sp_row := PanelContainer.new()
			sp_row.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(s_i, false, 8, 5))
			_specialty_box.add_child(sp_row)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 8)
			sp_row.add_child(shb)

			var gslot := PanelContainer.new()
			_tb.style_good_icon_slot(gslot, 2)
			shb.add_child(gslot)

			var gico := TextureRect.new()
			gico.texture = _assets.get_good_texture(String(sp["good_id"]))
			gico.custom_minimum_size = Vector2(28.0, 28.0)
			gico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			gico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			gslot.add_child(gico)

			var gnm := Label.new()
			gnm.text = "★ %s" % String(sp["name_zh"])
			gnm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			gnm.add_theme_font_override("font", _tb.bold_font())
			gnm.add_theme_font_size_override("font_size", 14)
			gnm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			shb.add_child(gnm)

			var lamps_hb := HBoxContainer.new()
			lamps_hb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			lamps_hb.add_theme_constant_override("separation", 2)
			shb.add_child(lamps_hb)
			_add_lamps(lamps_hb, int(sp.get("band", 2)))

			var px_lbl := Label.new()
			px_lbl.text = String(sp["spot_price_text"])
			px_lbl.custom_minimum_size = Vector2(88.0, 0.0)
			px_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			px_lbl.add_theme_font_size_override("font_size", 14)
			px_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(px_lbl)
			shb.add_child(px_lbl)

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
	for t_v in tile_specs:
		var t: Array = t_v
		var tile := PanelContainer.new()
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tile.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(8, 8, false))
		_bldg_tiles_box.add_child(tile)

		var tvb := VBoxContainer.new()
		tvb.add_theme_constant_override("separation", 2)
		tile.add_child(tvb)

		var t_nm := Label.new()
		t_nm.text = String(t[0])
		t_nm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t_nm.add_theme_font_override("font", _tb.bold_font())
		t_nm.add_theme_font_size_override("font_size", 13)
		t_nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		tvb.add_child(t_nm)

		var t_cnt := Label.new()
		t_cnt.text = String(t[1])
		t_cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t_cnt.add_theme_font_size_override("font_size", 19)
		t_cnt.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
		_tb.apply_bold_numeric_font(t_cnt)
		tvb.add_child(t_cnt)

		var t_sub := Label.new()
		t_sub.text = String(t[2])
		t_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t_sub.add_theme_font_size_override("font_size", 11)
		t_sub.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		tvb.add_child(t_sub)


func _add_lamps(parent: HBoxContainer, band: int) -> void:
	var lit_cnt: int = clampi(band, 0, LAMP_COUNT)
	var off_c: Color = _assets.color_of("lamp_off")
	var lit_c: Color = off_c
	if lit_cnt == 1:
		lit_c = _assets.color_of("lamp_1_red")
	elif lit_cnt == 2:
		lit_c = _assets.color_of("lamp_2_amber")
	elif lit_cnt == 3:
		lit_c = _assets.color_of("lamp_3_green")
	elif lit_cnt >= 4:
		lit_c = _assets.color_of("lamp_4_blue")
	for i in range(LAMP_COUNT):
		var d := ColorRect.new()
		d.custom_minimum_size = Vector2(LAMP_SIZE_PX, LAMP_SIZE_PX)
		d.color = lit_c if i < lit_cnt else off_c
		parent.add_child(d)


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
