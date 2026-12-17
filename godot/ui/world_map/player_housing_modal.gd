extends Control
## M6 批次四「⑧ 玩家住宅物業彈窗」（x=300, y=168, w=940, h=704）：
## 1. 頂部橫匾：自有民居棟數、輕量入住率圓環（佔床/總床位）、每日淨租金 NOI（毛租金 − 方案 A 定額地租）；
## 2. 有自有住宅態：自有院落切換印牌列 ＋ 底部雙聯（選中單棟 4 階層入住與收益 vs 本城自有住宅彙總）；
## 3. 開局 0 棟空置態：明代木刻空置印匾 ＋ 三圈住宅剩餘可建床位配額（內城 100 / 外城 60 / 郊區 40）與四階層日租參考。

signal modal_closed()

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const BASIS_POINTS_DEN_F: float = 10000.0


class OccupancyRingView extends Control:
	var _ratio_bp: int = 0
	var _pct_text: String = "0.0%"
	var _assets: AssetProvider = null
	var _tb: ThemeBuilder = null

	func _init() -> void:
		custom_minimum_size = Vector2(58.0, 58.0)

	func set_ring_value(ratio_bp: int, pct_text: String, assets: AssetProvider, tb: ThemeBuilder) -> void:
		_ratio_bp = clampi(ratio_bp, 0, 10000)
		_pct_text = pct_text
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
			var col: Color = _assets.color_of("profit_green") if _ratio_bp >= 5000 else _assets.color_of("hull_amber")
			draw_arc(center, r, -PI * 0.5, -PI * 0.5 + TAU * frac, 36, col, 5.5, true)
		draw_string(
			_tb.numeric_font(),
			Vector2(0.0, center.y + 4.0),
			_pct_text,
			HORIZONTAL_ALIGNMENT_CENTER,
			size.x,
			11,
			_assets.color_of("charcoal_ink")
		)


var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _buildings_override: Variant = null
var _selected_idx: int = 0
var _last_data: Dictionary = {}

var _frame_panel: PanelContainer = null
var _title_lbl: Label = null
var _owned_count_lbl: Label = null
var _occ_ring: OccupancyRingView = null
var _occ_detail_lbl: Label = null
var _noi_lbl: Label = null

var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _zone_quota_box: HBoxContainer = null
var _empty_city_ref_lbl: Label = null
var _rent_sched_box: HBoxContainer = null

var _populated_scroll: ScrollContainer = null
var _populated_container: VBoxContainer = null
var _switcher_box: HBoxContainer = null
var _single_title_lbl: Label = null
var _single_rows_box: VBoxContainer = null
var _single_totals_lbl: Label = null
var _summary_rows_box: VBoxContainer = null
var _summary_totals_lbl: Label = null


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

	var rcfg: Dictionary = _assets.player_housing_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 300)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 168)) - top_h))
	var fw: float = float(int(rcfg.get("w", 940)))
	var fh: float = float(int(rcfg.get("h", 704)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "PlayerHousingModalFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = fx
	_frame_panel.offset_top = fy
	_frame_panel.offset_right = fx + fw
	_frame_panel.offset_bottom = fy + fh
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_frame_panel.clip_contents = true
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
	_title_lbl.name = "PlayerHousingTitle"
	_title_lbl.text = "🏠 本號民居院落"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 22)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	title_vb.add_child(_title_lbl)

	_owned_count_lbl = Label.new()
	_owned_count_lbl.name = "OwnedHousingCountLabel"
	_owned_count_lbl.text = "自有民居：0 棟"
	_owned_count_lbl.add_theme_font_size_override("font_size", 13)
	_owned_count_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_owned_count_lbl)
	title_vb.add_child(_owned_count_lbl)

	var ring_card := PanelContainer.new()
	ring_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(8, 4, false))
	hdr.add_child(ring_card)
	var rhb := HBoxContainer.new()
	rhb.add_theme_constant_override("separation", 8)
	ring_card.add_child(rhb)

	_occ_ring = OccupancyRingView.new()
	_occ_ring.name = "HousingOccupancyRing"
	rhb.add_child(_occ_ring)

	var r_txt_vb := VBoxContainer.new()
	r_txt_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	rhb.add_child(r_txt_vb)
	var r_cap := Label.new()
	r_cap.text = "本號入住率"
	r_cap.add_theme_font_size_override("font_size", 11)
	r_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	r_txt_vb.add_child(r_cap)
	_occ_detail_lbl = Label.new()
	_occ_detail_lbl.text = "0 / 0 人"
	_occ_detail_lbl.add_theme_font_size_override("font_size", 13)
	_occ_detail_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_occ_detail_lbl)
	r_txt_vb.add_child(_occ_detail_lbl)

	var noi_card := PanelContainer.new()
	noi_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 6, true))
	hdr.add_child(noi_card)
	var nhb := HBoxContainer.new()
	nhb.add_theme_constant_override("separation", 8)
	noi_card.add_child(nhb)

	var silver_ico := TextureRect.new()
	silver_ico.texture = _assets.get_texture("Icon_HUD_Currency_Silver")
	silver_ico.custom_minimum_size = Vector2(28.0, 28.0)
	silver_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	silver_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	nhb.add_child(silver_ico)

	var nvb := VBoxContainer.new()
	nvb.add_theme_constant_override("separation", 1)
	nhb.add_child(nvb)
	var ncap := Label.new()
	ncap.text = "每日淨租金 (NOI)"
	ncap.add_theme_font_size_override("font_size", 11)
	ncap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	nvb.add_child(ncap)
	_noi_lbl = Label.new()
	_noi_lbl.name = "HousingNetNoiLabel"
	_noi_lbl.text = "0.00 兩/日"
	_noi_lbl.add_theme_font_size_override("font_size", 15)
	_noi_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_noi_lbl)
	nvb.add_child(_noi_lbl)

	var btn_close := Button.new()
	btn_close.name = "BtnClosePlayerHousing"
	btn_close.text = "✕"
	btn_close.custom_minimum_size = Vector2(38.0, 38.0)
	_tb.style_secondary_button(btn_close, [8, 4])
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 2.0)
	div.color = _assets.color_of("bronze_gold")
	root_vb.add_child(div)

	# 狀態 1：開局 0 棟空置態
	_empty_container = VBoxContainer.new()
	_empty_container.name = "HousingEmptyStateContainer"
	_empty_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_container.add_theme_constant_override("separation", 12)
	root_vb.add_child(_empty_container)

	var plaque_box := PanelContainer.new()
	plaque_box.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(18, 20, true))
	_empty_container.add_child(plaque_box)

	var p_vb := VBoxContainer.new()
	p_vb.add_theme_constant_override("separation", 6)
	plaque_box.add_child(p_vb)

	var p_seal := Label.new()
	p_seal.text = "【名下尚無恆產】"
	p_seal.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p_seal.add_theme_font_override("font", _tb.bold_font())
	p_seal.add_theme_font_size_override("font_size", 18)
	p_seal.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	p_vb.add_child(p_seal)

	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本號尚無自有民居院落 — 玩家置業營建將於後續階段開放"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 15)
	_empty_plaque_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	p_vb.add_child(_empty_plaque_lbl)

	var q_hdr := Label.new()
	q_hdr.text = "📍 本城三圈土地剩餘可建床位配額與方案 A 定額地租"
	q_hdr.add_theme_font_override("font", _tb.bold_font())
	q_hdr.add_theme_font_size_override("font_size", 14)
	q_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_empty_container.add_child(q_hdr)

	_zone_quota_box = HBoxContainer.new()
	_zone_quota_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_zone_quota_box.add_theme_constant_override("separation", 10)
	_empty_container.add_child(_zone_quota_box)

	var ref_card := PanelContainer.new()
	ref_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 8, false))
	_empty_container.add_child(ref_card)
	var ref_vb := VBoxContainer.new()
	ref_vb.add_theme_constant_override("separation", 6)
	ref_card.add_child(ref_vb)

	_empty_city_ref_lbl = Label.new()
	_empty_city_ref_lbl.text = "全城當前總佔床率參考：—"
	_empty_city_ref_lbl.add_theme_font_size_override("font_size", 13)
	_empty_city_ref_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_empty_city_ref_lbl)
	ref_vb.add_child(_empty_city_ref_lbl)

	_rent_sched_box = HBoxContainer.new()
	_rent_sched_box.add_theme_constant_override("separation", 10)
	ref_vb.add_child(_rent_sched_box)

	# 狀態 2：有自有住宅態（包入 ScrollContainer 防高度撐破 704 px）
	_populated_scroll = ScrollContainer.new()
	_populated_scroll.name = "HousingPopulatedScroll"
	_populated_scroll.visible = false
	_populated_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_populated_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vb.add_child(_populated_scroll)

	_populated_container = VBoxContainer.new()
	_populated_container.name = "HousingPopulatedStateContainer"
	_populated_container.visible = true
	_populated_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_populated_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_populated_container.add_theme_constant_override("separation", 10)
	_populated_scroll.add_child(_populated_container)

	var sw_scroll := ScrollContainer.new()
	sw_scroll.custom_minimum_size = Vector2(0.0, 44.0)
	sw_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_populated_container.add_child(sw_scroll)

	_switcher_box = HBoxContainer.new()
	_switcher_box.add_theme_constant_override("separation", 8)
	sw_scroll.add_child(_switcher_box)

	var det_split := HBoxContainer.new()
	det_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	det_split.add_theme_constant_override("separation", 12)
	_populated_container.add_child(det_split)

	var single_card := PanelContainer.new()
	single_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	single_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	single_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, false))
	det_split.add_child(single_card)
	var svb := VBoxContainer.new()
	svb.add_theme_constant_override("separation", 8)
	single_card.add_child(svb)

	_single_title_lbl = Label.new()
	_single_title_lbl.text = "選定院落明細"
	_single_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_single_title_lbl.add_theme_font_size_override("font_size", 15)
	_single_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	svb.add_child(_single_title_lbl)

	_single_rows_box = VBoxContainer.new()
	_single_rows_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_single_rows_box.add_theme_constant_override("separation", 4)
	svb.add_child(_single_rows_box)

	_single_totals_lbl = Label.new()
	_single_totals_lbl.text = "毛租金 / 地租\n淨租金"
	_single_totals_lbl.custom_minimum_size = Vector2(360.0, 0.0)
	_single_totals_lbl.add_theme_font_size_override("font_size", 13)
	_single_totals_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_single_totals_lbl)
	svb.add_child(_single_totals_lbl)

	var sum_card := PanelContainer.new()
	sum_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sum_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sum_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, true))
	det_split.add_child(sum_card)
	var mvb := VBoxContainer.new()
	mvb.add_theme_constant_override("separation", 8)
	sum_card.add_child(mvb)

	var sum_hdr := Label.new()
	sum_hdr.text = "本城自有住宅彙總（地段優先住滿制）"
	sum_hdr.add_theme_font_override("font", _tb.bold_font())
	sum_hdr.add_theme_font_size_override("font_size", 15)
	sum_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	mvb.add_child(sum_hdr)

	_summary_rows_box = VBoxContainer.new()
	_summary_rows_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_summary_rows_box.add_theme_constant_override("separation", 4)
	mvb.add_child(_summary_rows_box)

	_summary_totals_lbl = Label.new()
	_summary_totals_lbl.text = "合計毛租金 / 合計地租\n合計淨租金"
	_summary_totals_lbl.custom_minimum_size = Vector2(360.0, 0.0)
	_summary_totals_lbl.add_theme_font_size_override("font_size", 13)
	_summary_totals_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_summary_totals_lbl)
	mvb.add_child(_summary_totals_lbl)


func open_modal(city_id: String, buildings_override: Variant = null) -> void:
	_city_id = city_id
	_buildings_override = buildings_override
	_selected_idx = 0
	visible = true
	refresh()


func close_modal() -> void:
	if not visible:
		return
	visible = false
	_buildings_override = null
	modal_closed.emit()


func select_building(idx: int) -> void:
	_selected_idx = maxi(0, idx)
	if visible:
		_render_populated_state()


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_player_housing_data(_city_id, _buildings_override)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var city_zh: String = String(d.get("name_zh", _city_id))
	var owned_cnt: int = int(d.get("owned_count", 0))
	_title_lbl.text = "🏠 【%s】本號民居院落" % city_zh
	_owned_count_lbl.text = "自有民居：%d 棟（每棟標準 40 床）" % owned_cnt
	_occ_ring.set_ring_value(int(d.get("occupancy_ratio_bp", 0)), String(d.get("occupancy_pct_text", "0.0%")), _assets, _tb)
	_occ_detail_lbl.text = "%d / %d 人" % [int(d.get("total_occupied", 0)), int(d.get("total_beds", 0))]
	_noi_lbl.text = String(d.get("total_net_noi_text", "0.00 兩/日"))
	var noi_raw: int = int(d.get("total_net_noi_raw", 0))
	_noi_lbl.add_theme_color_override(
		"font_color",
		_assets.color_of("profit_green") if noi_raw > 0 else (_assets.color_of("loss_red") if noi_raw < 0 else _assets.color_of("charcoal_ink"))
	)

	if owned_cnt == 0:
		_empty_container.visible = true
		_populated_scroll.visible = false
		_render_empty_state()
	else:
		_empty_container.visible = false
		_populated_scroll.visible = true
		_render_populated_state()


func _render_empty_state() -> void:
	var d: Dictionary = _last_data
	var city_zh: String = String(d.get("name_zh", _city_id))
	_empty_plaque_lbl.text = "本號於【%s】尚無自有民居院落 — 玩家置業營建將於後續階段開放" % city_zh

	_clear_children(_zone_quota_box)
	for zr_v in d.get("zone_quota_rows", []):
		var zr: Dictionary = zr_v
		var zcard := PanelContainer.new()
		zcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		zcard.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, false))
		_zone_quota_box.add_child(zcard)

		var zvb := VBoxContainer.new()
		zvb.add_theme_constant_override("separation", 5)
		zcard.add_child(zvb)

		var z_nm := Label.new()
		z_nm.text = String(zr["zone_label_zh"])
		z_nm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		z_nm.add_theme_font_override("font", _tb.bold_font())
		z_nm.add_theme_font_size_override("font_size", 16)
		z_nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		zvb.add_child(z_nm)

		var z_rem := Label.new()
		z_rem.text = "剩餘可建：%s" % String(zr["remaining_beds_text"])
		z_rem.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		z_rem.add_theme_font_size_override("font_size", 14)
		z_rem.add_theme_color_override("font_color", _assets.color_of("profit_green"))
		_tb.apply_bold_numeric_font(z_rem)
		zvb.add_child(z_rem)

		var z_use := Label.new()
		z_use.text = "已建 %s ／ 上限 %s" % [String(zr["used_text"]), String(zr["capacity_text"])]
		z_use.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		z_use.add_theme_font_size_override("font_size", 12)
		z_use.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_tb.apply_numeric_font(z_use)
		zvb.add_child(z_use)

		var z_lr := Label.new()
		z_lr.text = "方案 A 地租：%s" % String(zr["land_rent_text"])
		z_lr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		z_lr.add_theme_font_size_override("font_size", 12)
		z_lr.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
		_tb.apply_numeric_font(z_lr)
		zvb.add_child(z_lr)

	_empty_city_ref_lbl.text = "全城當前總佔床率參考：%s / %s 床（%s · 共 %d 棟民居）" % [
		_session.format_int_comma(int(d.get("city_occupied_beds", 0))),
		_session.format_int_comma(int(d.get("city_total_beds", 0))),
		String(d.get("city_occupancy_pct_text", "0.0%")),
		int(d.get("city_total_buildings", 0)),
	]
	_clear_children(_rent_sched_box)
	for rs_v in d.get("rent_schedule", []):
		var rs: Dictionary = rs_v
		var lbl := Label.new()
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.text = "%s：%s" % [String(rs["name_zh"]), String(rs["rate_text"])]
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", _assets.color_of(String(rs["color_key"])))
		_tb.apply_numeric_font(lbl)
		_rent_sched_box.add_child(lbl)


func _render_populated_state() -> void:
	var d: Dictionary = _last_data
	var buildings: Array = d.get("buildings", [])
	if buildings.is_empty():
		return
	_selected_idx = clampi(_selected_idx, 0, buildings.size() - 1)

	_clear_children(_switcher_box)
	for i in range(buildings.size()):
		var b: Dictionary = buildings[i]
		var sb_btn := Button.new()
		sb_btn.name = "BtnHouseIdx_%d" % i
		sb_btn.text = "%s｜%d/%d人 (%s)" % [
			String(b["zone_label_zh"]),
			int(b["occupied"]),
			int(b["beds"]),
			String(b["net_noi_text"]),
		]
		sb_btn.custom_minimum_size = Vector2(210.0, 34.0)
		if i == _selected_idx:
			_tb.style_active_subtab(sb_btn, [10, 4])
		else:
			_tb.style_inactive_subtab(sb_btn, [10, 4])
		_tb.apply_numeric_font(sb_btn)
		sb_btn.pressed.connect(func() -> void: select_building(i))
		_switcher_box.add_child(sb_btn)

	var sel_b: Dictionary = buildings[_selected_idx]
	_single_title_lbl.text = "院落 %s｜%s（%d / %d 人 · %s）" % [
		String(sel_b["building_id"]),
		String(sel_b["zone_label_zh"]),
		int(sel_b["occupied"]),
		int(sel_b["beds"]),
		String(sel_b["occupancy_pct_text"]),
	]
	_render_class_table(_single_rows_box, sel_b.get("class_breakdown", []))
	_single_totals_lbl.text = "每日毛租金 %s ｜ 方案 A 地租 %s\n單棟淨租金 %s" % [
		String(sel_b["gross_rent_text"]),
		String(sel_b["land_rent_text"]),
		String(sel_b["net_noi_text"]),
	]

	_render_class_table(_summary_rows_box, d.get("summary_by_class", []))
	_summary_totals_lbl.text = "合計毛租金 %s ｜ 合計地租 %s\n合計淨租金 %s" % [
		String(d.get("total_gross_rent_text", "0.0 兩")),
		String(d.get("total_land_rent_text", "-0.0 兩")),
		String(d.get("total_net_noi_text", "0.0 兩/日")),
	]


func _render_class_table(box: VBoxContainer, rows: Array) -> void:
	_clear_children(box)
	for i in range(rows.size()):
		var r: Dictionary = rows[i]
		var rp := PanelContainer.new()
		rp.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(i, false, 8, 5))
		box.add_child(rp)

		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		rp.add_child(hb)

		var sw := ColorRect.new()
		sw.custom_minimum_size = Vector2(8.0, 14.0)
		sw.color = _assets.color_of(String(r["color_key"]))
		hb.add_child(sw)

		var nm := Label.new()
		nm.text = String(r["name_zh"])
		nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nm.add_theme_font_override("font", _tb.bold_font())
		nm.add_theme_font_size_override("font_size", 13)
		nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		hb.add_child(nm)

		var rate_l := Label.new()
		rate_l.text = "%s/日" % String(r["rate_text"])
		rate_l.custom_minimum_size = Vector2(82.0, 0.0)
		rate_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		rate_l.add_theme_font_size_override("font_size", 12)
		rate_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_tb.apply_numeric_font(rate_l)
		hb.add_child(rate_l)

		var cnt_l := Label.new()
		cnt_l.text = "%d 人" % int(r["count"])
		cnt_l.custom_minimum_size = Vector2(64.0, 0.0)
		cnt_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		cnt_l.add_theme_font_size_override("font_size", 13)
		cnt_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_numeric_font(cnt_l)
		hb.add_child(cnt_l)

		var sub_l := Label.new()
		sub_l.text = String(r["subtotal_text"])
		sub_l.custom_minimum_size = Vector2(86.0, 0.0)
		sub_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		sub_l.add_theme_font_size_override("font_size", 13)
		sub_l.add_theme_color_override("font_color", _assets.color_of("profit_green"))
		_tb.apply_bold_numeric_font(sub_l)
		hb.add_child(sub_l)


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
		"owned_count_label": _owned_count_lbl,
		"noi_label": _noi_lbl,
		"empty_container": _empty_container,
		"populated_container": _populated_container,
		"switcher_box": _switcher_box,
		"single_totals_label": _single_totals_lbl,
		"summary_totals_label": _summary_totals_lbl,
	}
