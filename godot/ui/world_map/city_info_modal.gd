extends Control
## G8C 批次二「10. 城情總覽彈窗」（嚴守 940×704 基準矩形與 safe_inset >= 34）：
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
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")

const FRAME_MARGIN_PX: int = 36
const CARD_BAMBOO_TINT: Color = Color(0.95, 0.93, 0.89, 1.0)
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
var _gov_badge_lbl: Label = null
var _depth_badge_lbl: Label = null
var _tax_badge_lbl: Label = null
var _pop_badge_lbl: Label = null
var _beds_badge_lbl: Label = null
var _pop_cards_grid: GridContainer = null
var _specialty_box: VBoxContainer = null
var _bldg_tiles_box: HBoxContainer = null
var _growth_guide_panel: PanelContainer = null
var _growth_guide_lbl: Label = null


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
	root_vb.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(root_vb)

	# 置頂烏木嵌銅標題木匾（含港口地標徽章與古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "城情總覽", "地方風物與商港規模", true, true)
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
		ico_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(3, 3, CARD_BAMBOO_TINT))
		hdr_row.add_child(ico_slot)
		hdr_row.move_child(ico_slot, 0)
		_port_icon = TextureRect.new()
		_port_icon.custom_minimum_size = Vector2(36.0, 36.0)
		_port_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_port_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_port_icon.add_to_group("ui_decorative")
		ico_slot.add_child(_port_icon)

	# 五格結構化規格條（所屬政權、港灣水深、實質港稅、常住人口、住宅床位）
	var kpi_row := HBoxContainer.new()
	kpi_row.name = "CityInfoSpecStrip"
	kpi_row.add_theme_constant_override("separation", 8)
	root_vb.add_child(kpi_row)

	_gov_badge_lbl = _make_kpi_card(kpi_row, "所屬政權", "—", "CityGovBadge")
	_depth_badge_lbl = _make_kpi_card(kpi_row, "港灣水深", "—", "CityDepthBadge")
	_tax_badge_lbl = _make_kpi_card(kpi_row, "實質港稅", "—", "CityTaxBadge")
	_pop_badge_lbl = _make_kpi_card(kpi_row, "常住人口", "0 人", "CityTotalPopBadge")
	_beds_badge_lbl = _make_kpi_card(kpi_row, "住宅床位", "—", "CityBedsBadge")

	# 本港養城要務動態指引條（不佔過多高度，嚴守 940×704 零溢位）
	_growth_guide_panel = PanelContainer.new()
	_growth_guide_panel.name = "CityGrowthGuideBanner"
	_growth_guide_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_growth_guide_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
	root_vb.add_child(_growth_guide_panel)

	_growth_guide_lbl = Label.new()
	_growth_guide_lbl.name = "CityGrowthGuideLabel"
	_growth_guide_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_growth_guide_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_growth_guide_lbl.add_theme_font_override("font", _tb.bold_font())
	_growth_guide_lbl.add_theme_font_size_override("font_size", 12)
	_growth_guide_lbl.add_theme_color_override("font_color", INK_DARK)
	_growth_guide_panel.add_child(_growth_guide_lbl)

	# 中段雙聯素底朱絲框
	var mid_split := HBoxContainer.new()
	mid_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid_split.add_theme_constant_override("separation", 10)
	root_vb.add_child(mid_split)

	# 左聯：城內人口與四階層民心（4 張單欄 3 行卡片 ＋ UIPhysicalBar，嚴禁 UIBeadGauge）
	var left_frame := UIPaperGridFrame.new()
	left_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_stretch_ratio = 1.18
	left_frame.setup(_assets, _tb, [])
	mid_split.add_child(left_frame)
	var lvb: VBoxContainer = left_frame.body_container()
	lvb.add_theme_constant_override("separation", 6)

	var l_hdr := Label.new()
	l_hdr.text = "城內人口與四階層民心"
	l_hdr.add_theme_font_override("font", _tb.bold_font())
	l_hdr.add_theme_font_size_override("font_size", 14)
	l_hdr.add_theme_color_override("font_color", INK_DARK)
	lvb.add_child(l_hdr)

	var l_div := UIInkDivider.new()
	l_div.setup(_assets, 8, 1)
	lvb.add_child(l_div)

	_pop_cards_grid = GridContainer.new()
	_pop_cards_grid.name = "PopulationClassCards"
	_pop_cards_grid.columns = 1
	_pop_cards_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_pop_cards_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_pop_cards_grid.add_theme_constant_override("h_separation", 8)
	_pop_cards_grid.add_theme_constant_override("v_separation", 6)
	lvb.add_child(_pop_cards_grid)

	# 右聯：本城特產與市價（保留全遊戲唯二合法之五態供需圓珠）
	var right_frame := UIPaperGridFrame.new()
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 0.88
	right_frame.setup(_assets, _tb, [])
	mid_split.add_child(right_frame)
	var rvb: VBoxContainer = right_frame.body_container()
	rvb.add_theme_constant_override("separation", 6)

	var r_hdr := Label.new()
	r_hdr.text = "本城特產與價位熱度"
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
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 6, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.name = val_name
	val.text = init_val
	val.clip_text = true
	val.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _tone_color_parchment(tone: String) -> Color:
	if tone == "danger":
		return Color("#9A2B22")
	if tone == "good":
		return Color("#26593C")
	if tone == "amber":
		return Color("#8C5D18")
	if tone == "muted":
		return INK_SUB
	return INK_DARK


func _make_row_style(row_idx: int, pad_h: int = 8, pad_v: int = 6) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if (row_idx % 2) == 1:
		sb.bg_color = Color(0.55, 0.42, 0.24, 0.12)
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


func _resolve_port_tax_info(city_id: String, fallback_base_txt: String) -> Dictionary:
	if _session != null and _session.has_method("format_port_tax_summary"):
		var d_v: Variant = _session.call("format_port_tax_summary", city_id)
		if d_v is Dictionary and not (d_v as Dictionary).is_empty():
			return d_v as Dictionary
	var base_txt: String = _session.city_trade_tax_text(city_id) if _session != null else fallback_base_txt
	var eff_txt: String = _session.city_effective_trade_tax_text(city_id) if _session != null else base_txt
	var disc_txt: String = "原稅"
	var tier_zh: String = "無階"
	if _session != null:
		var st_info: Dictionary = _session.player_circle_standing_info(city_id)
		if not st_info.is_empty():
			disc_txt = String(st_info.get("tax_discount_zh", disc_txt))
			tier_zh = String(st_info.get("short_tier_name_zh", st_info.get("tier_name_zh", tier_zh)))
			var st_base: String = String(st_info.get("base_tax_pct_text", ""))
			var st_eff: String = String(st_info.get("effective_tax_pct_text", ""))
			if not st_base.is_empty():
				base_txt = st_base
			if not st_eff.is_empty():
				eff_txt = st_eff
	var short_txt: String = ("實質 %s（基 %s）" % [eff_txt, base_txt]) if base_txt == eff_txt else ("實質 %s（基 %s・%s）" % [eff_txt, base_txt, disc_txt])
	var tip_txt: String = ""
	if base_txt == eff_txt:
		tip_txt = "本港現行基礎港稅 %s（目前無商引折扣），實質買賣港稅 %s" % [base_txt, eff_txt]
	else:
		tip_txt = "本港現行基礎港稅 %s，本號於本商圈達%s商引享%s，實質買賣港稅 %s" % [base_txt, tier_zh, disc_txt, eff_txt]
	return {
		"short_text": short_txt,
		"tooltip_text": tip_txt,
		"effective_pct_text": eff_txt,
		"base_pct_text": base_txt,
		"discount_text": disc_txt,
	}


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_city_info_data(_city_id)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var tier: int = int(d.get("port_tier", 1))
	var tier_lbl: String = String(d.get("port_tier_label", "商港"))
	var gov_zh: String = String(d.get("gov_name_zh", "自由港"))
	var fog_tier: int = int(d.get("fog_tier", 1))
	var liv: Dictionary = d.get("livelihood", {}) as Dictionary
	var t_pop: int = int(liv.get("total_pop", d.get("total_population", 0)))
	var t_beds: int = int(liv.get("total_beds", d.get("total_beds", 0)))
	var v_beds: int = int(liv.get("vacant_beds", d.get("vacant_beds", maxi(0, t_beds - t_pop))))
	var is_full: bool = bool(liv.get("is_full", t_beds > 0 and t_pop >= t_beds))
	var age_days: int = int(liv.get("age_days", d.get("age_days", 0)))

	_port_icon.texture = _assets.get_port_texture(tier)
	_title_lbl.text = "%s · %s" % [String(d.get("name_zh", _city_id)), tier_lbl]
	_gov_lbl.text = "地方風物與商港規模"
	_gov_badge_lbl.text = gov_zh
	_depth_badge_lbl.text = String(d.get("depth_label_zh", "—"))
	var tax_info: Dictionary = _resolve_port_tax_info(_city_id, String(d.get("tax_text", "2%")))
	var tax_eff: String = String(tax_info.get("effective_pct_text", String(d.get("tax_text", "2%"))))
	var tax_base: String = String(tax_info.get("base_pct_text", tax_eff))
	var tax_tip: String = String(tax_info.get("tooltip_text", ""))
	_tax_badge_lbl.text = ("%s（基 %s）" % [tax_eff, tax_base]) if tax_eff != tax_base else ("%s（原稅）" % tax_base)
	_tax_badge_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_tax_badge_lbl.tooltip_text = tax_tip
	if _tax_badge_lbl.get_parent() != null and _tax_badge_lbl.get_parent().get_parent() is Control:
		(_tax_badge_lbl.get_parent().get_parent() as Control).tooltip_text = tax_tip

	if fog_tier == 3:
		_pop_badge_lbl.text = "未探明"
		_beds_badge_lbl.text = "—"
		_beds_badge_lbl.add_theme_color_override("font_color", INK_SUB)
		_beds_badge_lbl.tooltip_text = "未探明外港，親訪停泊或設棧後解鎖住宅床位"
	elif fog_tier == 2:
		_pop_badge_lbl.text = "%s 人（%d日前）" % [_session.format_int_comma(t_pop), age_days]
		if t_beds > 0:
			_beds_badge_lbl.text = "%s／%s 床" % [_session.format_int_comma(t_pop), _session.format_int_comma(t_beds)]
			_beds_badge_lbl.add_theme_color_override("font_color", Color("#9A2B22") if is_full else INK_DARK)
			_beds_badge_lbl.tooltip_text = "歷史探明（%d 日前）：當時總床位 %s 床、空置 %s 床" % [age_days, _session.format_int_comma(t_beds), _session.format_int_comma(v_beds)]
		else:
			_beds_badge_lbl.text = "—"
			_beds_badge_lbl.add_theme_color_override("font_color", INK_SUB)
			_beds_badge_lbl.tooltip_text = "該次歷史情報未記錄住宅床位"
	else:
		_pop_badge_lbl.text = String(d.get("total_population_text", "0 人"))
		_beds_badge_lbl.text = "%s／%s 床" % [_session.format_int_comma(t_pop), _session.format_int_comma(t_beds)]
		_beds_badge_lbl.add_theme_color_override("font_color", Color("#9A2B22") if is_full else INK_DARK)
		_beds_badge_lbl.tooltip_text = ("全城床位已滿，流民無法遷入，宜興建新宅" if is_full else ("全城空置 %s 床，可供新移民入住" % _session.format_int_comma(v_beds)))

	var gg: Dictionary = d.get("growth_guide", {}) as Dictionary
	if _growth_guide_panel != null and _growth_guide_lbl != null:
		var gg_txt: String = String(gg.get("headline", ""))
		var gg_tone: String = String(gg.get("tone", "normal"))
		_growth_guide_panel.visible = not gg_txt.is_empty()
		_growth_guide_lbl.text = gg_txt
		_growth_guide_lbl.tooltip_text = gg_txt
		_growth_guide_lbl.add_theme_color_override("font_color", _tone_color_parchment(gg_tone))

	_clear_children(_pop_cards_grid)
	var liv_rows: Array = liv.get("class_rows", []) as Array
	if liv_rows.is_empty():
		liv_rows = d.get("class_rows", []) as Array
	for c_i in range(liv_rows.size()):
		var cr: Dictionary = liv_rows[c_i]
		var sat_max: int = maxi(1, int(cr.get("sat_max", 100)))
		var sat_score: int = int(cr.get("sat_score", -1))
		var status_tag: String = String(cr.get("status_tag", "未探明"))
		var status_tone: String = String(cr.get("status_tone", "muted"))
		var line3_txt: String = String(cr.get("line3_text", "未探明（親訪或設棧後解鎖）"))
		var line3_alert: bool = bool(cr.get("line3_alert", false))
		var tip_txt: String = String(cr.get("tooltip_text", ""))
		var proc_lines: PackedStringArray = cr.get("procurement_lines", PackedStringArray()) as PackedStringArray
		if line3_alert and not proc_lines.is_empty():
			line3_txt = String(proc_lines[0])

		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.size_flags_vertical = Control.SIZE_EXPAND_FILL
		card.tooltip_text = tip_txt
		card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
		_pop_cards_grid.add_child(card)

		var cvb := VBoxContainer.new()
		cvb.alignment = BoxContainer.ALIGNMENT_CENTER
		cvb.mouse_filter = Control.MOUSE_FILTER_PASS
		cvb.add_theme_constant_override("separation", 3)
		card.add_child(cvb)

		# 第 1 行：階層名 人數（佔比%） ＋ 右側狀態短籤
		var chb := HBoxContainer.new()
		chb.mouse_filter = Control.MOUSE_FILTER_PASS
		chb.add_theme_constant_override("separation", 6)
		cvb.add_child(chb)

		var c_nm := Label.new()
		var cnt_val: int = int(cr.get("count", -1))
		if fog_tier == 1 and cnt_val >= 0:
			c_nm.text = "%s %s 人（%d%%）" % [String(cr.get("name_zh", "居民")), _session.format_int_comma(cnt_val), int(cr.get("pct_int", 0))]
		else:
			c_nm.text = String(cr.get("name_zh", "居民"))
		c_nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		c_nm.clip_text = true
		c_nm.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		c_nm.mouse_filter = Control.MOUSE_FILTER_PASS
		c_nm.add_theme_font_override("font", _tb.bold_font())
		c_nm.add_theme_font_size_override("font_size", 14)
		c_nm.add_theme_color_override("font_color", INK_DARK)
		chb.add_child(c_nm)

		var c_tag := Label.new()
		c_tag.text = status_tag
		c_tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		c_tag.mouse_filter = Control.MOUSE_FILTER_PASS
		c_tag.add_theme_font_override("font", _tb.bold_font())
		c_tag.add_theme_font_size_override("font_size", 12)
		c_tag.add_theme_color_override("font_color", _tone_color_parchment(status_tone))
		chb.add_child(c_tag)

		# 第 2 行：UIPhysicalBar（MODE_PROGRESS，0..100，嚴禁用 UIBeadGauge）
		var bar_pct: int = clampi((sat_score * 100) / sat_max, 0, 100) if sat_score >= 0 else 0
		var bar_txt: String = ("民心 %d／%d" % [sat_score, sat_max]) if sat_score >= 0 else "未探明"
		var sat_bar := UIPhysicalBar.new()
		sat_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, bar_pct, bar_txt, tip_txt, 15, false, 96)
		cvb.add_child(sat_bar)

		# 第 3 行：單行必需品日耗與產地指引（完整多品項清單置於卡片 Tooltip）
		var c_l3 := Label.new()
		c_l3.text = line3_txt
		c_l3.clip_text = true
		c_l3.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		c_l3.mouse_filter = Control.MOUSE_FILTER_PASS
		c_l3.add_theme_font_size_override("font_size", 12)
		c_l3.add_theme_color_override("font_color", Color("#9A2B22") if line3_alert else INK_SUB)
		cvb.add_child(c_l3)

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
		sp_grid.columns = 1
		sp_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sp_grid.add_theme_constant_override("h_separation", 8)
		sp_grid.add_theme_constant_override("v_separation", 6)
		_specialty_box.add_child(sp_grid)

		for s_i in range(specs.size()):
			var sp: Dictionary = specs[s_i]
			var sp_gid: String = String(sp["good_id"])
			var sp_name: String = String(sp["name_zh"])
			var sp_card := PanelContainer.new()
			sp_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sp_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 5, CARD_BAMBOO_TINT))
			sp_grid.add_child(sp_card)

			var svb := VBoxContainer.new()
			svb.add_theme_constant_override("separation", 3)
			sp_card.add_child(svb)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 6)
			svb.add_child(shb)

			var gslot := PanelContainer.new()
			gslot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(3, 3, CARD_BAMBOO_TINT))
			shb.add_child(gslot)

			var gico := TextureRect.new()
			gico.texture = _assets.get_good_texture(sp_gid)
			gico.custom_minimum_size = Vector2(24.0, 24.0)
			gico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			gico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			gico.add_to_group("ui_decorative")
			gslot.add_child(gico)

			var gnm := Label.new()
			gnm.text = sp_name
			gnm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			gnm.clip_text = true
			gnm.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			gnm.add_theme_font_override("font", _tb.bold_font())
			gnm.add_theme_font_size_override("font_size", 14)
			gnm.add_theme_color_override("font_color", INK_DARK)
			shb.add_child(gnm)

			var band: int = clampi(int(sp.get("band", 2)), 1, 4)
			var b_gauge := UIBeadGauge.new()
			b_gauge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			b_gauge.setup(_assets, _tb, band * 25, 4, 15, "", band)
			shb.add_child(b_gauge)

			var spot_txt: String = String(sp.get("spot_price_text", "—"))
			if spot_txt != "—" and not spot_txt.ends_with("兩"):
				spot_txt = "%s 兩" % spot_txt
			var base_bf: Array = _session.good_base_price_bf(sp_gid)
			var price_line: String = "現價 %s" % spot_txt
			if not base_bf.is_empty():
				var base_txt: String = _session.format_frac_decimal(base_bf, 2)
				if base_txt.contains("."):
					while base_txt.ends_with("0"):
						base_txt = base_txt.left(base_txt.length() - 1)
					if base_txt.ends_with("."):
						base_txt = base_txt.left(base_txt.length() - 1)
				if base_txt != "0":
					price_line = "現價 %s（基準 %s 兩）" % [spot_txt, base_txt]

			var px_lbl := Label.new()
			px_lbl.text = price_line
			px_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			px_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			px_lbl.clip_text = true
			px_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			px_lbl.add_theme_font_size_override("font_size", 13)
			px_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(px_lbl)
			svb.add_child(px_lbl)
			sp_card.tooltip_text = "%s　%s" % [sp_name, price_line]

	_clear_children(_bldg_tiles_box)
	var bc: Dictionary = d.get("building_counts", {})
	var housing_sub: String = "民居規模未探明"
	if fog_tier == 1:
		housing_sub = ("共 %s 床（已滿）" % _session.format_int_comma(t_beds)) if is_full else ("共 %s 床（空 %s）" % [_session.format_int_comma(t_beds), _session.format_int_comma(v_beds)])
	elif fog_tier == 2 and t_beds > 0:
		housing_sub = "共 %s 床（%d日前）" % [_session.format_int_comma(t_beds), age_days]
	var tile_specs: Array = [
		["民居院落", "%d 棟" % int(bc.get("housing", 0)) if fog_tier == 1 else "—", housing_sub],
		["各類工坊", "%d 間" % int(bc.get("workshop", 0)), "城營與商辦"],
		["商棧貨倉", "%d 座" % int(bc.get("warehouse", 1)), "公倉與本號" if int(bc.get("player_warehouse", 0)) > 0 else "僅市政公倉"],
		["造船塢", "%d 座" % int(bc.get("shipyard", 1)), String(bc.get("shipyard_tier_zh", "小型船廠"))],
		["港口市集", "%d 處" % int(bc.get("market", 1)), "商賈互市集散"],
		["牙行商會", "%d 館" % int(bc.get("broker_guild", 1)), "各地商情牙紀"],
	]
	for t_i in range(tile_specs.size()):
		var t: Array = tile_specs[t_i]
		var tile := PanelContainer.new()
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tile.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 6, CARD_BAMBOO_TINT))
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
		t_sub.clip_text = true
		t_sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		t_sub.add_theme_font_size_override("font_size", 12)
		t_sub.add_theme_color_override("font_color", Color("#9A2B22") if (t_i == 0 and fog_tier == 1 and is_full) else INK_SUB)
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
		"beds_badge_label": _beds_badge_lbl,
		"gov_badge_label": _gov_badge_lbl,
		"depth_badge_label": _depth_badge_lbl,
		"tax_badge_label": _tax_badge_lbl,
		"pop_cards_grid": _pop_cards_grid,
		"specialties_box": _specialty_box,
		"bldg_tiles_box": _bldg_tiles_box,
	}
