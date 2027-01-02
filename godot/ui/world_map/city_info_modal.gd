extends Control
## G34C「城情總覽」明代方志三段式重構（940×704 基準矩形，safe_inset >= 34）：
## 1. 標題木匾僅顯示城市名與政權／商圈（零目錄副標、零「·」／「／」／「｜」）；
## 2. 刪除底部說教橫幅，將五級港階升階條件與當前民生緊缺／在建床位診斷收入上段「五級港階印章」Tooltip；
## 3. 單張素底朱絲宣紙 UIPaperGridFrame 內以 UIInkDivider 分三段（零框中套框、零 StyleBoxFlat、砍 6 剩 3 實業規模）。

signal modal_closed()

const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const LivelihoodUIHelper = preload("res://ui/services/livelihood_ui_helper.gd")

const FRAME_MARGIN_PX: int = 36
const SCROLL_GUTTER_PX: int = 16
const INK_DARK: Color = Color("#2B2623")
const INK_SUB: Color = Color("#5C4938")
const INK_BRONZE: Color = Color("#6E5229")
const INK_GOOD: Color = Color("#26593C")
const INK_DANGER: Color = Color("#9A2B22")
const INK_AMBER: Color = Color("#8C5D18")
const DEMO_COL_POOR: Color = Color("#806039")
const DEMO_COL_MIDDLE: Color = Color("#688286")
const DEMO_COL_RICH: Color = Color("#C7A366")
const DEMO_COL_ELITE: Color = Color("#6B3B5E")
const DEMO_COL_FRAME: Color = Color("#3A312B")
const DEMO_COL_BG: Color = Color("#EAE2D3")
const DEMO_COL_SEAM: Color = Color("#F7F2E7")


class ThreeTierPopBar extends Control:
	var _poor: int = 0
	var _middle: int = 0
	var _rich: int = 0
	var _elite: int = 0
	var _total: int = 0

	func _init() -> void:
		custom_minimum_size = Vector2(0.0, 12.0)
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mouse_filter = Control.MOUSE_FILTER_PASS

	func set_counts(poor: int, middle: int, rich: int, total_override: int = -1, elite: int = 0) -> void:
		_poor = maxi(0, poor)
		_middle = maxi(0, middle)
		_rich = maxi(0, rich)
		_elite = maxi(0, elite)
		_total = total_override if total_override >= 0 else (_poor + _middle + _rich + _elite)
		queue_redraw()

	func get_counts() -> Array[int]:
		return [_poor, _middle, _rich, _elite]

	func _draw() -> void:
		var w: float = size.x
		var h: float = size.y
		if w <= 2.0 or h <= 2.0:
			return
		draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), DEMO_COL_FRAME, true)
		var inner := Rect2(Vector2(1.0, 1.0), Vector2(maxf(0.0, w - 2.0), maxf(0.0, h - 2.0)))
		draw_rect(inner, DEMO_COL_BG, true)
		var denom: int = maxi(_total, _poor + _middle + _rich + _elite)
		if denom <= 0 or inner.size.x <= 1.0:
			return
		var vals: Array[int] = [_poor, _middle, _elite, _rich]
		var cols: Array[Color] = [DEMO_COL_POOR, DEMO_COL_MIDDLE, DEMO_COL_ELITE, DEMO_COL_RICH]
		var nz: int = 0
		for v in vals:
			if v > 0:
				nz += 1
		var usable: float = maxf(0.0, inner.size.x - float(maxi(0, nz - 1)))
		var cur_x: float = inner.position.x
		var drawn: int = 0
		var rem: int = nz
		for i in range(4):
			if vals[i] <= 0:
				continue
			if drawn > 0:
				draw_rect(Rect2(Vector2(cur_x, inner.position.y), Vector2(1.0, inner.size.y)), DEMO_COL_SEAM, true)
				cur_x += 1.0
			var seg_w: float = maxf(0.0, inner.end.x - cur_x) if rem == 1 else clampf(roundf(usable * float(vals[i]) / float(denom)), 2.0, usable)
			draw_rect(Rect2(Vector2(cur_x, inner.position.y), Vector2(seg_w, inner.size.y)), cols[i], true)
			cur_x += seg_w
			drawn += 1
			rem -= 1
		draw_line(inner.position, Vector2(inner.end.x, inner.position.y), Color(1.0, 0.973, 0.922, 0.28), 1.0)
		draw_line(Vector2(inner.position.x, inner.end.y - 0.5), Vector2(inner.end.x, inner.end.y - 0.5), Color(0.133, 0.106, 0.090, 0.22), 1.0)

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

# 上段：港口定性摘要（4 項）
var _tier_summary_box: HBoxContainer = null
var _tier_seal: UISealBadge = null
var _tier_name_lbl: Label = null
var _depth_badge_lbl: Label = null
var _shipyard_badge_lbl: Label = null
var _tax_badge_lbl: Label = null

# 中段：民生與商力（左：四階層人口結構與住宅承載；右：核心特產與供需熱度）
var _pop_badge_lbl: Label = null
var _beds_badge_lbl: Label = null
var _livelihood_rules_badge: PanelContainer = null
var _demo_bar: ThreeTierPopBar = null
var _demo_pct_lbl: Label = null
var _demo_counts_lbl: Label = null
var _pop_cards_grid: GridContainer = null
var _pop_row_pool: Array[Dictionary] = []
var _specialty_box: VBoxContainer = null

# 下段：全城實業規模（3 項核心實業）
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
	var fy: float = float(maxi(4, int(rcfg.get("y", 194)) - top_h))
	var fw: float = float(int(rcfg.get("w", 940)))
	var fh: float = float(int(rcfg.get("h", 660)))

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
	root_vb.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(root_vb)

	# 置頂烏木嵌銅標題木匾（僅城市名＋政權商圈，古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "城情", "", true, true)
	_plaque.close_requested.connect(close_modal)
	root_vb.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "CityInfoTitle"
	_gov_lbl = _plaque.get_subtitle_label()
	_gov_lbl.name = "CityInfoGovLabel"
	var close_btn: Button = _plaque.get_close_button()
	if close_btn != null:
		close_btn.name = "BtnCloseCityInfo"
		close_btn.tooltip_text = "關閉（Esc 或右鍵）"

	var hdr_row: HBoxContainer = _plaque.get_header_row()
	if hdr_row != null:
		_port_icon = TextureRect.new()
		_port_icon.custom_minimum_size = Vector2(34.0, 34.0)
		_port_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_port_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_port_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_port_icon.add_to_group("ui_decorative")
		hdr_row.add_child(_port_icon)
		hdr_row.move_child(_port_icon, 0)

	# 單張素底朱絲宣紙：明代方志三段式排版（零框中套框）
	var paper_frame := UIPaperGridFrame.new()
	paper_frame.name = "CityGazetteerPaperFrame"
	paper_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	paper_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	paper_frame.setup(_assets, _tb, [])
	root_vb.add_child(paper_frame)

	var body: VBoxContainer = paper_frame.body_container()
	body.add_theme_constant_override("separation", 10)

	# ── 上段：港口定性摘要（單排並列 4 項） ──
	var top_strip := HBoxContainer.new()
	top_strip.name = "CityInfoSpecStrip"
	top_strip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_strip.add_theme_constant_override("separation", 18)
	body.add_child(top_strip)

	# 1. 五級港階印章（承載完整升階條件、民生緊缺與在建床位診斷 Tooltip）
	_tier_summary_box = HBoxContainer.new()
	_tier_summary_box.name = "CityPortTierSealBox"
	_tier_summary_box.custom_minimum_size = Vector2(0.0, 40.0)
	_tier_summary_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tier_summary_box.mouse_filter = Control.MOUSE_FILTER_PASS
	_tier_summary_box.add_theme_constant_override("separation", 10)
	top_strip.add_child(_tier_summary_box)

	_tier_seal = UISealBadge.new()
	_tier_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tier_seal.setup(_assets, _tb, "商港", 40)
	_tier_seal.visible = false
	_tier_summary_box.add_child(_tier_seal)

	var tier_txt_vb := VBoxContainer.new()
	tier_txt_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	tier_txt_vb.mouse_filter = Control.MOUSE_FILTER_PASS
	tier_txt_vb.add_theme_constant_override("separation", 2)
	_tier_summary_box.add_child(tier_txt_vb)

	var tier_cap := Label.new()
	tier_cap.text = "港口等第"
	tier_cap.mouse_filter = Control.MOUSE_FILTER_PASS
	tier_cap.add_theme_font_size_override("font_size", 12)
	tier_cap.add_theme_color_override("font_color", INK_SUB)
	tier_txt_vb.add_child(tier_cap)

	_tier_name_lbl = Label.new()
	_tier_name_lbl.name = "CityPortTierLabel"
	_tier_name_lbl.text = "商港"
	_tier_name_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_tier_name_lbl.add_theme_font_override("font", _tb.bold_font())
	_tier_name_lbl.add_theme_font_size_override("font_size", 15)
	_tier_name_lbl.add_theme_color_override("font_color", INK_DARK)
	tier_txt_vb.add_child(_tier_name_lbl)

	# 2. 港灣水深
	_depth_badge_lbl = _make_summary_item(top_strip, "港灣水深", "—", "CityDepthBadge")
	# 3. 官辦船塢規模
	_shipyard_badge_lbl = _make_summary_item(top_strip, "官辦船塢", "—", "CityShipyardTierBadge")
	# 4. 實質港稅
	_tax_badge_lbl = _make_summary_item(top_strip, "實質港稅", "—", "CityTaxBadge")

	var div_top := UIInkDivider.new()
	div_top.setup(_assets, 8, 2)
	body.add_child(div_top)

	# ── 中段：民生與商力（左右雙欄，直接落墨於素宣紙） ──
	var mid_split := HBoxContainer.new()
	mid_split.name = "CityGazetteerMidSplit"
	mid_split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mid_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid_split.add_theme_constant_override("separation", 24)
	body.add_child(mid_split)

	# 左欄：四階層人口結構 ＋ 住宅承載概況（單次呈現，零斜線）
	var left_col := VBoxContainer.new()
	left_col.name = "CityPopColumn"
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.24
	left_col.add_theme_constant_override("separation", 8)
	mid_split.add_child(left_col)

	var l_hdr_row := HBoxContainer.new()
	l_hdr_row.add_theme_constant_override("separation", 10)
	left_col.add_child(l_hdr_row)

	var l_hdr := Label.new()
	l_hdr.text = "四階層人口結構"
	l_hdr.add_theme_font_override("font", _tb.bold_font())
	l_hdr.add_theme_font_size_override("font_size", 15)
	l_hdr.add_theme_color_override("font_color", INK_DARK)
	l_hdr_row.add_child(l_hdr)

	_livelihood_rules_badge = PanelContainer.new()
	_livelihood_rules_badge.name = "CityLivelihoodRulesBadge"
	_livelihood_rules_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_livelihood_rules_badge.mouse_filter = Control.MOUSE_FILTER_PASS
	var rules_sb := StyleBoxFlat.new()
	rules_sb.bg_color = Color(0.93, 0.89, 0.81, 0.55)
	rules_sb.border_color = INK_BRONZE
	rules_sb.set_border_width_all(1)
	rules_sb.set_corner_radius_all(2)
	rules_sb.content_margin_left = 6.0
	rules_sb.content_margin_right = 6.0
	rules_sb.content_margin_top = 1.0
	rules_sb.content_margin_bottom = 1.0
	_livelihood_rules_badge.add_theme_stylebox_override("panel", rules_sb)
	var rules_lbl := Label.new()
	rules_lbl.text = "民生法則"
	rules_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	rules_lbl.add_theme_font_override("font", _tb.bold_font())
	rules_lbl.add_theme_font_size_override("font_size", 12)
	rules_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_livelihood_rules_badge.add_child(rules_lbl)
	_livelihood_rules_badge.tooltip_text = LivelihoodUIHelper.build_livelihood_rules_tooltip({})
	l_hdr_row.add_child(_livelihood_rules_badge)

	var l_sp := Control.new()
	l_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l_hdr_row.add_child(l_sp)

	_pop_badge_lbl = Label.new()
	_pop_badge_lbl.name = "CityTotalPopBadge"
	_pop_badge_lbl.text = "常住 0 人"
	_pop_badge_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_pop_badge_lbl.add_theme_font_size_override("font_size", 13)
	_pop_badge_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_bold_numeric_font(_pop_badge_lbl)
	l_hdr_row.add_child(_pop_badge_lbl)

	_beds_badge_lbl = Label.new()
	_beds_badge_lbl.name = "CityBedsBadge"
	_beds_badge_lbl.text = "床位 0"
	_beds_badge_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_beds_badge_lbl.add_theme_font_size_override("font_size", 13)
	_beds_badge_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_beds_badge_lbl)
	l_hdr_row.add_child(_beds_badge_lbl)

	var l_div := UIInkDivider.new()
	l_div.setup(_assets, 8, 1)
	left_col.add_child(l_div)

	var demo_sum := VBoxContainer.new()
	demo_sum.name = "CityInfoThreeTierSummary"
	demo_sum.add_theme_constant_override("separation", 4)
	left_col.add_child(demo_sum)

	var demo_leg_row := HBoxContainer.new()
	demo_leg_row.add_theme_constant_override("separation", 8)
	demo_sum.add_child(demo_leg_row)

	var sw_row := HBoxContainer.new()
	sw_row.add_theme_constant_override("separation", 3)
	sw_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	demo_leg_row.add_child(sw_row)
	for sw_c in [DEMO_COL_POOR, DEMO_COL_MIDDLE, DEMO_COL_ELITE, DEMO_COL_RICH]:
		var sw := ColorRect.new()
		sw.color = sw_c
		sw.custom_minimum_size = Vector2(8.0, 8.0)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		sw.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sw.add_to_group("ui_decorative")
		sw_row.add_child(sw)

	_demo_counts_lbl = Label.new()
	_demo_counts_lbl.name = "CityInfoThreeTierCounts"
	_demo_counts_lbl.text = "貧 0　中 0　精 0　富 0"
	_demo_counts_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_demo_counts_lbl.add_theme_font_size_override("font_size", 12)
	_demo_counts_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_demo_counts_lbl)
	demo_leg_row.add_child(_demo_counts_lbl)

	_demo_pct_lbl = Label.new()
	_demo_pct_lbl.name = "CityInfoThreeTierPct"
	_demo_pct_lbl.text = "貧 0%　中 0%　精 0%　富 0%"
	_demo_pct_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_demo_pct_lbl.add_theme_font_size_override("font_size", 12)
	_demo_pct_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_demo_pct_lbl)
	demo_leg_row.add_child(_demo_pct_lbl)

	_demo_bar = ThreeTierPopBar.new()
	_demo_bar.name = "CityInfoThreeTierBar"
	demo_sum.add_child(_demo_bar)

	_pop_cards_grid = GridContainer.new()
	_pop_cards_grid.name = "PopulationClassCards"
	_pop_cards_grid.columns = 1
	_pop_cards_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_pop_cards_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_pop_cards_grid.add_theme_constant_override("h_separation", 8)
	_pop_cards_grid.add_theme_constant_override("v_separation", 10)
	left_col.add_child(_pop_cards_grid)

	# 右欄：本港核心特產圖示與供需熱度（唯一合法 UIBeadGauge 五態圓珠）
	var right_col := VBoxContainer.new()
	right_col.name = "CitySpecialtyColumn"
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.size_flags_stretch_ratio = 0.86
	right_col.add_theme_constant_override("separation", 8)
	mid_split.add_child(right_col)

	var r_hdr := Label.new()
	r_hdr.text = "本港核心特產"
	r_hdr.add_theme_font_override("font", _tb.bold_font())
	r_hdr.add_theme_font_size_override("font_size", 15)
	r_hdr.add_theme_color_override("font_color", INK_DARK)
	right_col.add_child(r_hdr)

	var r_div := UIInkDivider.new()
	r_div.setup(_assets, 8, 1)
	right_col.add_child(r_div)

	var r_scroll := ScrollContainer.new()
	r_scroll.name = "CitySpecialtiesScroll"
	r_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	r_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	r_scroll.clip_contents = true
	r_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_col.add_child(r_scroll)

	_specialty_box = VBoxContainer.new()
	_specialty_box.name = "CitySpecialtiesBox"
	_specialty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_specialty_box.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(r_scroll, _specialty_box, SCROLL_GUTTER_PX)

	var div_bot := UIInkDivider.new()
	div_bot.setup(_assets, 8, 2)
	body.add_child(div_bot)

	# ── 下段：全城實業規模（砍 6 剩 3，直接落墨素宣紙） ──
	var b_hdr := Label.new()
	b_hdr.text = "全城實業規模"
	b_hdr.add_theme_font_override("font", _tb.bold_font())
	b_hdr.add_theme_font_size_override("font_size", 15)
	b_hdr.add_theme_color_override("font_color", INK_DARK)
	body.add_child(b_hdr)

	_bldg_tiles_box = HBoxContainer.new()
	_bldg_tiles_box.name = "CityBuildingTiles"
	_bldg_tiles_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_bldg_tiles_box.add_theme_constant_override("separation", 24)
	body.add_child(_bldg_tiles_box)


func _make_summary_item(parent: HBoxContainer, cap_txt: String, init_val: String, val_name: String) -> Label:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.mouse_filter = Control.MOUSE_FILTER_PASS
	vb.add_theme_constant_override("separation", 2)
	parent.add_child(vb)

	var cap := Label.new()
	cap.text = cap_txt
	cap.mouse_filter = Control.MOUSE_FILTER_PASS
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)

	var val := Label.new()
	val.name = val_name
	val.text = init_val
	val.clip_text = true
	val.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	val.mouse_filter = Control.MOUSE_FILTER_PASS
	val.add_theme_font_size_override("font_size", 15)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _class_icon_key(cr: Dictionary) -> String:
	var ck: String = String(cr.get("class_key", "")).to_lower()
	match ck:
		"poor":
			return "UI_Icon_Class_Poor"
		"middle":
			return "UI_Icon_Class_Middle"
		"rich":
			return "UI_Icon_Class_Rich"
		"elite":
			return "UI_Icon_Class_Elite"
	var nm: String = String(cr.get("name_zh", ""))
	if nm.contains("貧"):
		return "UI_Icon_Class_Poor"
	if nm.contains("中"):
		return "UI_Icon_Class_Middle"
	if nm.contains("富"):
		return "UI_Icon_Class_Rich"
	if nm.contains("精") or nm.contains("士"):
		return "UI_Icon_Class_Elite"
	return ""


func _ensure_pop_row_pool(needed: int) -> void:
	while _pop_row_pool.size() < needed:
		var row_hb := HBoxContainer.new()
		row_hb.custom_minimum_size = Vector2(0.0, 32.0)
		row_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row_hb.alignment = BoxContainer.ALIGNMENT_CENTER
		row_hb.mouse_filter = Control.MOUSE_FILTER_PASS
		row_hb.add_theme_constant_override("separation", 8)
		_pop_cards_grid.add_child(row_hb)

		var c_icon := TextureRect.new()
		c_icon.name = "PopClassIcon"
		c_icon.custom_minimum_size = Vector2(20.0, 20.0)
		c_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		c_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		c_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		c_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		c_icon.add_to_group("ui_decorative")
		row_hb.add_child(c_icon)

		var c_nm := Label.new()
		c_nm.custom_minimum_size = Vector2(36.0, 0.0)
		c_nm.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		c_nm.mouse_filter = Control.MOUSE_FILTER_PASS
		c_nm.add_theme_font_override("font", _tb.bold_font())
		c_nm.add_theme_font_size_override("font_size", 14)
		c_nm.add_theme_color_override("font_color", INK_DARK)
		row_hb.add_child(c_nm)

		var c_cnt := Label.new()
		c_cnt.custom_minimum_size = Vector2(72.0, 0.0)
		c_cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		c_cnt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		c_cnt.mouse_filter = Control.MOUSE_FILTER_PASS
		c_cnt.add_theme_font_size_override("font_size", 13)
		c_cnt.add_theme_color_override("font_color", INK_SUB)
		_tb.apply_numeric_font(c_cnt)
		row_hb.add_child(c_cnt)

		var sat_bar := UIPhysicalBar.new()
		sat_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sat_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		sat_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "", "", 16, false, 60)
		row_hb.add_child(sat_bar)

		var c_tag := Label.new()
		c_tag.custom_minimum_size = Vector2(88.0, 0.0)
		c_tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		c_tag.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		c_tag.clip_text = true
		c_tag.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		c_tag.mouse_filter = Control.MOUSE_FILTER_PASS
		c_tag.add_theme_font_override("font", _tb.bold_font())
		c_tag.add_theme_font_size_override("font_size", 12)
		row_hb.add_child(c_tag)

		_pop_row_pool.append({
			"root": row_hb,
			"icon": c_icon,
			"name": c_nm,
			"count": c_cnt,
			"tag": c_tag,
			"bar": sat_bar,
		})


func _clean_text(raw: String) -> String:
	var s: String = raw
	s = s.replace("｜", "　")
	s = s.replace(" | ", "　")
	s = s.replace("|", "　")
	s = s.replace("／", "　")
	s = s.replace("/", "　")
	s = s.replace("•", "　")
	s = s.replace("·", "　")
	s = s.replace("・", "　")
	s = s.replace(" → ", "至")
	s = s.replace("→", "至")
	return s.strip_edges()


func _tone_color_parchment(tone: String) -> Color:
	if tone == "danger":
		return INK_DANGER
	if tone == "good":
		return INK_GOOD
	if tone == "amber":
		return INK_AMBER
	if tone == "muted":
		return INK_SUB
	return INK_DARK


func _short_depth_zh(harbor_depth: String, fallback_lbl: String) -> String:
	if harbor_depth == "deep" or "深水" in fallback_lbl:
		return "深水"
	if harbor_depth == "shallow" or "淺水" in fallback_lbl:
		return "淺水"
	return _clean_text(fallback_lbl)


func _shipyard_scale_zh(raw_lbl: String) -> String:
	var s: String = _clean_text(raw_lbl)
	s = s.replace("船廠", "船塢")
	if s.is_empty():
		return "小型船塢"
	return s


func _is_player_owner(owner_acct: Variant) -> bool:
	if _session == null or not (owner_acct is Array):
		return false
	var p_ref: Array = _session.player_account_ref()
	var o_arr: Array = owner_acct as Array
	if p_ref.size() < 2 or o_arr.size() < 2:
		return false
	return String(o_arr[0]) == String(p_ref[0]) and String(o_arr[1]) == String(p_ref[1])


func _count_player_buildings(city_id: String) -> Dictionary:
	var p_housing: int = 0
	var p_workshop: int = 0
	if _session != null and _session.world() != null:
		var sim: SingleCitySimulation = _session.world().get_city(city_id)
		if sim != null:
			for hb_v in sim.housing_buildings():
				var hb: SingleCitySimulation.HousingBuildingSpec = hb_v
				if _is_player_owner(hb.owner_account):
					p_housing += 1
			for ws_v in sim.workshops():
				var ws: SingleCitySimulation.WorkshopState = ws_v
				if _is_player_owner(ws.owner_account):
					p_workshop += 1
	return {"housing": p_housing, "workshop": p_workshop}


func _build_tier_tooltip(d: Dictionary, gg: Dictionary) -> String:
	var tier: int = clampi(int(d.get("port_tier", 1)), 1, 5)
	var rules: Dictionary = _session.tier_rules() if _session != null else {}
	var labels: Dictionary = rules.get("tier_labels", {}) as Dictionary
	var cur_lbl: String = String(d.get("port_tier_label", labels.get(str(tier), "商港")))
	var lines: PackedStringArray = PackedStringArray()
	lines.append("當前港階：%s（五級港階第 %d 階）" % [cur_lbl, tier])

	if tier >= 5:
		lines.append("已達最高港階「%s」" % cur_lbl)
	else:
		var nxt: int = tier + 1
		var nxt_lbl: String = String(labels.get(str(nxt), "高階商港"))
		var conds: PackedStringArray = PackedStringArray()
		if nxt == 2:
			conds.append("全城建築滿 %d 處" % int(rules.get("lv2_min_total_buildings", 50)))
		elif nxt == 3:
			conds.append("全城建築滿 %d 處" % int(rules.get("lv3_min_total_buildings", 90)))
			conds.append("中高階工坊滿 %d 座" % int(rules.get("lv3_min_t2_t3_workshops", 1)))
			conds.append("官辦船塢達中型以上")
		elif nxt == 4:
			conds.append("全城建築滿 %d 處" % int(rules.get("lv4_min_total_buildings", 130)))
			conds.append("外城民居滿 %d 棟" % int(rules.get("lv4_min_outer_ring_housing", 1)))
		elif nxt == 5:
			conds.append("全城建築滿 %d 處" % int(rules.get("lv5_min_total_buildings", 180)))
			conds.append("外城民居滿 %d 棟" % int(rules.get("lv5_min_outer_ring_housing", 30)))
			conds.append("郊野民居滿 %d 棟" % int(rules.get("lv5_min_suburb_housing", 1)))
			conds.append("官辦船塢達大型")
		lines.append("升階至「%s」條件：%s" % [nxt_lbl, "、".join(conds)])

	var gg_hl: String = _clean_text(String(gg.get("headline", "")))
	if not gg_hl.is_empty():
		lines.append("")
		lines.append("養城診斷：%s" % gg_hl)

	var ph: Dictionary = gg.get("pending_housing", {}) as Dictionary
	var ph_txt: String = _clean_text(String(ph.get("summary_text", "")))
	if not ph_txt.is_empty() and not (ph_txt in gg_hl):
		lines.append(ph_txt)
	return "\n".join(lines)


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
	var tip_txt: String = ""
	if base_txt == eff_txt:
		tip_txt = "本港基礎港稅 %s，目前無商引折扣，實質港稅 %s" % [base_txt, eff_txt]
	else:
		tip_txt = "本港基礎港稅 %s，本號於本商圈達%s商引享%s，實質港稅 %s" % [base_txt, tier_zh, disc_txt, eff_txt]
	return {
		"tooltip_text": tip_txt,
		"effective_pct_text": eff_txt,
		"base_pct_text": base_txt,
		"discount_text": disc_txt,
	}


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
	var tier_lbl: String = _clean_text(String(d.get("port_tier_label", "商港")))
	var gov_zh: String = _clean_text(String(d.get("gov_name_zh", "自由港")))
	var circle_zh: String = _clean_text(_session.city_trade_circle_name_zh(_city_id))
	var fog_tier: int = int(d.get("fog_tier", 1))
	var liv: Dictionary = d.get("livelihood", {}) as Dictionary
	var t_pop: int = int(liv.get("total_pop", d.get("total_population", 0)))
	var t_beds: int = int(liv.get("total_beds", d.get("total_beds", 0)))
	var v_beds: int = int(liv.get("vacant_beds", d.get("vacant_beds", maxi(0, t_beds - t_pop))))
	var is_full: bool = bool(liv.get("is_full", t_beds > 0 and t_pop >= t_beds))
	var age_days: int = int(liv.get("age_days", d.get("age_days", 0)))
	var gg: Dictionary = d.get("growth_guide", {}) as Dictionary
	var bc: Dictionary = d.get("building_counts", {}) as Dictionary

	var is_live: bool = bool(d.get("is_live", fog_tier == 1))
	var freshness_txt: String = _clean_text(String(d.get("freshness_text", "即時" if is_live else "市舶舊錄")))
	var pop_total_d: int = int(d.get("pop_total", t_pop))
	var pop_poor_d: int = int(d.get("pop_poor", 0))
	var pop_mid_d: int = int(d.get("pop_middle", 0))
	var pop_rich_d: int = int(d.get("pop_rich", 0))
	var pop_elite_d: int = int(d.get("pop_elite", 0))
	var pop_rich_only_d: int = int(d.get("pop_rich_only", maxi(0, pop_rich_d - pop_elite_d)))
	var pop_poor_pct_d: int = int(d.get("pop_poor_pct", 0))
	var pop_mid_pct_d: int = int(d.get("pop_mid_pct", d.get("pop_middle_pct", 0)))
	var pop_rich_only_pct_d: int = int(d.get("pop_rich_only_pct", d.get("pop_rich_pct", 0)))
	var pop_elite_pct_d: int = int(d.get("pop_elite_pct", 0))
	var pop_short_d: String = _clean_text(String(d.get("pop_breakdown_short_zh", "貧 0　中 0　精 0　富 0")))

	# 標題橫匾：城市名與「政權　商圈」（非即時加註快照時效）
	_port_icon.texture = _assets.get_port_texture(tier)
	var sub_parts: PackedStringArray = PackedStringArray([gov_zh])
	if not circle_zh.is_empty():
		sub_parts.append(circle_zh)
	if not is_live and not freshness_txt.is_empty():
		sub_parts.append(freshness_txt)
	_plaque.set_title(String(d.get("name_zh", _city_id)), "　".join(sub_parts))

	# 上段 4 項定性摘要
	var tier_tip: String = _build_tier_tooltip(d, gg)
	_tier_seal.set_seal_text(tier_lbl)
	_tier_seal.tooltip_text = tier_tip
	_tier_name_lbl.text = tier_lbl
	_tier_name_lbl.add_theme_color_override("font_color", _tone_color_parchment(String(gg.get("tone", "normal"))))
	_tier_summary_box.tooltip_text = tier_tip
	_tier_name_lbl.tooltip_text = tier_tip

	var depth_raw: String = String(d.get("harbor_depth", ""))
	var depth_full: String = _clean_text(String(d.get("depth_label_zh", "深水")))
	_depth_badge_lbl.text = _short_depth_zh(depth_raw, depth_full)
	_depth_badge_lbl.tooltip_text = "淺水泊港，大型吃水艦船須轉乘駁船靠岸" if _depth_badge_lbl.text == "淺水" else "深水良港，各型商艦皆可直靠"

	var sy_zh: String = _shipyard_scale_zh(String(bc.get("shipyard_tier_zh", "小型船塢")))
	_shipyard_badge_lbl.text = sy_zh
	_shipyard_badge_lbl.tooltip_text = "官辦造船塢規模：%s" % sy_zh

	var tax_info: Dictionary = _resolve_port_tax_info(_city_id, String(d.get("tax_text", "2%")))
	var tax_eff: String = _clean_text(String(tax_info.get("effective_pct_text", String(d.get("tax_text", "2%")))))
	var tax_tip: String = _clean_text(String(tax_info.get("tooltip_text", "")))
	_tax_badge_lbl.text = tax_eff
	_tax_badge_lbl.tooltip_text = tax_tip
	if _tax_badge_lbl.get_parent() is Control:
		(_tax_badge_lbl.get_parent() as Control).tooltip_text = tax_tip

	# 中段左欄：住宅承載概況（單次呈現，零斜線、對齊開局基準快照）
	if not is_live:
		var lbl_fresh: String = freshness_txt if not freshness_txt.is_empty() else ("市舶舊錄" if age_days <= 0 else "%d日前" % age_days)
		_pop_badge_lbl.text = "常住 %s 人（%s）" % [_session.format_int_comma(pop_total_d), lbl_fresh]
		_beds_badge_lbl.visible = (t_beds > 0)
		_beds_badge_lbl.text = ("床位 %s" % _session.format_int_comma(t_beds)) if t_beds > 0 else ""
		_beds_badge_lbl.add_theme_color_override("font_color", INK_DANGER if is_full else INK_DARK)
		_beds_badge_lbl.tooltip_text = "%s：總床位 %s、空置 %s" % [lbl_fresh, _session.format_int_comma(t_beds), _session.format_int_comma(v_beds)]
		_pop_badge_lbl.tooltip_text = "人口基準來源：%s（親訪停泊或設棧後轉為即時資料）" % lbl_fresh
	else:
		_pop_badge_lbl.text = "常住 %s 人" % _session.format_int_comma(t_pop)
		_beds_badge_lbl.visible = true
		_beds_badge_lbl.text = "床位 %s" % _session.format_int_comma(t_beds)
		_beds_badge_lbl.add_theme_color_override("font_color", INK_DANGER if is_full else INK_DARK)
		_beds_badge_lbl.tooltip_text = (
			"全城床位已滿，流民無處安頓，宜興建新宅"
			if is_full
			else "全城空置 %s 床，可供新移民入住" % _session.format_int_comma(v_beds)
		)

	var demo_tip_d: String = "總人口 %s 人　貧民 %s（%d%%）　中產 %s（%d%%）　精英 %s（%d%%）　富戶 %s（%d%%）" % [
		_session.format_int_comma(pop_total_d),
		_session.format_int_comma(pop_poor_d), pop_poor_pct_d,
		_session.format_int_comma(pop_mid_d), pop_mid_pct_d,
		_session.format_int_comma(pop_elite_d), pop_elite_pct_d,
		_session.format_int_comma(pop_rich_only_d), pop_rich_only_pct_d,
	]
	if _demo_bar != null:
		_demo_bar.set_counts(pop_poor_d, pop_mid_d, pop_rich_only_d, pop_total_d, pop_elite_d)
		_demo_bar.tooltip_text = demo_tip_d
	if _demo_counts_lbl != null:
		_demo_counts_lbl.text = pop_short_d
		_demo_counts_lbl.tooltip_text = demo_tip_d
		_demo_counts_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	if _demo_pct_lbl != null:
		_demo_pct_lbl.text = "貧 %d%%　中 %d%%　精 %d%%　富 %d%%" % [pop_poor_pct_d, pop_mid_pct_d, pop_elite_pct_d, pop_rich_only_pct_d]
		_demo_pct_lbl.tooltip_text = demo_tip_d
		_demo_pct_lbl.mouse_filter = Control.MOUSE_FILTER_PASS

	# 中段左欄：四階層人口結構（單行精簡＋民心條保級線／晉升線刻度）
	if _livelihood_rules_badge != null:
		_livelihood_rules_badge.tooltip_text = LivelihoodUIHelper.build_livelihood_rules_tooltip(liv.get("thresholds", {}) as Dictionary)
	var liv_rows: Array = liv.get("class_rows", []) as Array
	if liv_rows.is_empty():
		liv_rows = d.get("class_rows", []) as Array
	var liv_th: Dictionary = liv.get("thresholds", {}) as Dictionary
	var th_sat_max: int = maxi(1, int(liv_th.get("sat_max", 100)))
	var th_leave: int = int(liv_th.get("leave_threshold", 30))
	var th_mig: int = int(liv_th.get("migration_threshold", 60))
	_ensure_pop_row_pool(liv_rows.size())
	for p_i in range(_pop_row_pool.size()):
		var slot: Dictionary = _pop_row_pool[p_i]
		var row_hb: HBoxContainer = slot["root"] as HBoxContainer
		if p_i >= liv_rows.size():
			row_hb.visible = false
			continue
		row_hb.visible = true
		var cr: Dictionary = liv_rows[p_i]
		var sat_max: int = maxi(1, int(cr.get("sat_max", th_sat_max)))
		var sat_score: int = int(cr.get("sat_score", -1))
		var status_tag: String = _clean_text(String(cr.get("short_status_zh", cr.get("status_tag", "市舶舊錄"))))
		var status_tone: String = String(cr.get("status_tone", "muted"))
		var tip_txt: String = _clean_text(String(cr.get("tooltip_text", "")))
		var hold_pct: int = int(cr.get("hold_line_pct", clampi((th_leave * 100) / sat_max, 0, 100)))
		var prom_pct: int = int(cr.get("promote_line_pct", clampi((th_mig * 100) / sat_max, 0, 100)))

		row_hb.tooltip_text = tip_txt

		var c_icon: TextureRect = slot["icon"] as TextureRect
		var icon_key: String = _class_icon_key(cr)
		var icon_tex: Texture2D = _assets.get_scaled_icon_texture(icon_key, 20) if (not icon_key.is_empty() and _assets != null) else null
		if icon_tex != null:
			c_icon.texture = icon_tex
			c_icon.visible = true
		else:
			c_icon.visible = false

		var c_nm: Label = slot["name"] as Label
		c_nm.text = String(cr.get("name_zh", "居民"))
		c_nm.tooltip_text = tip_txt

		var c_cnt: Label = slot["count"] as Label
		var cnt_val: int = int(cr.get("count", -1))
		c_cnt.text = ("%s 人" % _session.format_int_comma(cnt_val)) if cnt_val >= 0 else "—"
		c_cnt.tooltip_text = tip_txt

		var bar_pct: int = clampi((sat_score * 100) / sat_max, 0, 100) if sat_score >= 0 else 0
		var bar_txt: String = ("民心 %d" % sat_score) if sat_score >= 0 else "—"
		var sat_bar: UIPhysicalBar = slot["bar"] as UIPhysicalBar
		sat_bar.set_value(bar_pct, bar_txt, tip_txt)
		sat_bar.set_threshold_markers([
			{"pct": hold_pct, "color": Color(0.169, 0.149, 0.137, 0.85)},
			{"pct": prom_pct, "color": Color(0.169, 0.149, 0.137, 0.85)},
		])

		var c_tag: Label = slot["tag"] as Label
		c_tag.text = status_tag
		c_tag.tooltip_text = tip_txt
		c_tag.add_theme_color_override("font_color", _tone_color_parchment(status_tone))

	# 中段右欄：核心特產圖示與供需熱度（唯一合法 UIBeadGauge，零灰底套框、銀兩固定兩位小數）
	_clear_children(_specialty_box)
	var specs: Array = d.get("specialties", []) as Array
	if specs.is_empty():
		var e_lbl := Label.new()
		e_lbl.text = "本港暫無標註特產"
		e_lbl.add_theme_font_size_override("font_size", 13)
		e_lbl.add_theme_color_override("font_color", INK_SUB)
		_specialty_box.add_child(e_lbl)
	else:
		for s_i in range(specs.size()):
			if s_i > 0:
				var sp_div := UIInkDivider.new()
				sp_div.setup(_assets, 8, 1)
				_specialty_box.add_child(sp_div)
			var sp: Dictionary = specs[s_i]
			var sp_gid: String = String(sp["good_id"])
			var sp_name: String = String(sp["name_zh"])

			var svb := VBoxContainer.new()
			svb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			svb.mouse_filter = Control.MOUSE_FILTER_PASS
			svb.add_theme_constant_override("separation", 4)
			_specialty_box.add_child(svb)

			var shb := HBoxContainer.new()
			shb.mouse_filter = Control.MOUSE_FILTER_PASS
			shb.add_theme_constant_override("separation", 8)
			svb.add_child(shb)

			var gico := TextureRect.new()
			gico.texture = _assets.get_good_texture(sp_gid)
			gico.custom_minimum_size = Vector2(26.0, 26.0)
			gico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			gico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			gico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			gico.add_to_group("ui_decorative")
			shb.add_child(gico)

			var gnm := Label.new()
			gnm.text = sp_name
			gnm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			gnm.clip_text = true
			gnm.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			gnm.add_theme_font_override("font", _tb.bold_font())
			gnm.add_theme_font_size_override("font_size", 14)
			gnm.add_theme_color_override("font_color", INK_DARK)
			shb.add_child(gnm)

			var band: int = clampi(int(sp.get("band", 2)), 0, 4)
			var b_gauge := UIBeadGauge.new()
			b_gauge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			b_gauge.setup(_assets, _tb, band * 25, 4, 15, String(sp.get("band_label", "")), band)
			shb.add_child(b_gauge)

			var spot_txt: String = _clean_text(String(sp.get("spot_price_text", "—")))
			if spot_txt != "—" and not spot_txt.ends_with("兩"):
				spot_txt = "%s 兩" % spot_txt
			var base_bf: Array = _session.good_base_price_bf(sp_gid)
			var price_line: String = "現價 %s" % spot_txt
			if not base_bf.is_empty():
				var base_txt: String = _session.format_frac_decimal(base_bf, GameSession.HUD_SILVER_DECIMALS)
				if base_txt != "0.00":
					price_line = "現價 %s　基準 %s 兩" % [spot_txt, base_txt]

			var px_lbl := Label.new()
			px_lbl.text = price_line
			px_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			px_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			px_lbl.clip_text = true
			px_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			px_lbl.add_theme_font_size_override("font_size", 13)
			px_lbl.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_bold_numeric_font(px_lbl)
			svb.add_child(px_lbl)
			svb.tooltip_text = "%s　%s" % [sp_name, price_line]

	# 下段：全城實業規模（砍 6 剩 3，直接落墨素宣紙，全形空格分隔）
	_clear_children(_bldg_tiles_box)
	var p_cnts: Dictionary = _count_player_buildings(_city_id)
	var total_hs: int = int(bc.get("housing", 0))
	var player_hs: int = int(p_cnts["housing"])
	var total_ws: int = int(bc.get("workshop", 0))
	var player_ws: int = int(p_cnts["workshop"])
	var total_wh: int = int(bc.get("warehouse", 1))
	var player_wh: int = int(bc.get("player_warehouse", 0))

	var hs_line: String = "全城（%d）　本號（%d）" % [total_hs, player_hs]
	var ws_line: String = "全城（%d）　本號（%d）" % [total_ws, player_ws]
	var wh_line: String = "全城（%d）　本號（%d）" % [total_wh, player_wh]

	var core_specs: Array = [
		["民居院落", hs_line, "已滿額" if (fog_tier == 1 and is_full) else ""],
		["各類工坊", ws_line, ""],
		["商棧貨倉", wh_line, ""],
	]
	for t_i in range(core_specs.size()):
		var t: Array = core_specs[t_i]
		var tvb := VBoxContainer.new()
		tvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tvb.add_theme_constant_override("separation", 4)
		_bldg_tiles_box.add_child(tvb)

		var t_nm := Label.new()
		t_nm.text = String(t[0])
		t_nm.add_theme_font_override("font", _tb.bold_font())
		t_nm.add_theme_font_size_override("font_size", 14)
		t_nm.add_theme_color_override("font_color", INK_DARK)
		tvb.add_child(t_nm)

		var t_cnt := Label.new()
		t_cnt.text = String(t[1])
		t_cnt.add_theme_font_size_override("font_size", 14)
		t_cnt.add_theme_color_override("font_color", INK_DANGER if (t_i == 0 and fog_tier == 1 and is_full) else INK_BRONZE)
		_tb.apply_bold_numeric_font(t_cnt)
		tvb.add_child(t_cnt)
		if t_i == 0 and fog_tier == 1 and is_full:
			tvb.tooltip_text = "全城床位已滿，宜興建民居擴充承載上限"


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
		"demo_bar": _demo_bar,
		"demo_counts_label": _demo_counts_lbl,
		"demo_pct_label": _demo_pct_lbl,
		"gov_badge_label": _gov_lbl,
		"depth_badge_label": _depth_badge_lbl,
		"shipyard_badge_label": _shipyard_badge_lbl,
		"tax_badge_label": _tax_badge_lbl,
		"port_tier_seal": _tier_seal,
		"pop_cards_grid": _pop_cards_grid,
		"livelihood_rules_badge": _livelihood_rules_badge,
		"specialties_box": _specialty_box,
		"bldg_tiles_box": _bldg_tiles_box,
	}
