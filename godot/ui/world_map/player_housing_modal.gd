extends Control
## M7-2 批次二升級「⑧ 本號住宅物業彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 頂部橫匾：自有民居棟數／在建工地數、入住率圓環、每日淨租金 NOI、庫銀與關閉鈕；
## 2. 未設商棧提示列：附「前往商棧開立」快捷跳轉，未設棧時阻擋立項建房；
## 3. 左欄（三圈配額條 ＋ 新建標準住宅立項卡 ＋ 已落成民居四階層明細）｜右欄（在建工地雙源免稅直投）。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(city_id: String)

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
		custom_minimum_size = Vector2(54.0, 54.0)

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
		draw_arc(center, r, 0.0, TAU, 36, Color(0.28, 0.23, 0.19, 0.90), 5.0, true)
		if _ratio_bp > 0:
			var frac: float = float(_ratio_bp) / BASIS_POINTS_DEN_F
			var col: Color = Color(0.55, 0.85, 0.62) if _ratio_bp >= 5000 else Color(0.92, 0.72, 0.36)
			draw_arc(center, r, -PI * 0.5, -PI * 0.5 + TAU * frac, 36, col, 5.0, true)
		draw_string(
			_tb.numeric_font(),
			Vector2(0.0, center.y + 4.0),
			_pct_text,
			HORIZONTAL_ALIGNMENT_CENTER,
			size.x,
			11,
			Color(0.965, 0.890, 0.729)
		)


var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _buildings_override: Variant = null
var _selected_idx: int = 0
var _selected_fleet_id: String = ""
var _last_data: Dictionary = {}

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _owned_count_lbl: Label = null
var _occ_ring: OccupancyRingView = null
var _occ_detail_lbl: Label = null
var _noi_lbl: Label = null
var _silver_badge_lbl: Label = null

var _no_wh_banner: PanelContainer = null
var _btn_go_wh: Button = null

var _zone_quota_box: HBoxContainer = null
var _city_ref_lbl: Label = null
var _rent_sched_box: HBoxContainer = null
var _build_summary_lbl: Label = null
var _build_mats_lbl: Label = null
var _btn_build_housing: Button = null

var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _populated_container: VBoxContainer = null
var _switcher_box: HBoxContainer = null
var _single_title_lbl: Label = null
var _single_rows_box: VBoxContainer = null
var _single_totals_lbl: Label = null
var _summary_rows_box: VBoxContainer = null
var _summary_totals_lbl: Label = null

var _opt_supply_fleet: OptionButton = null
var _fleet_hint_lbl: Label = null
var _sites_vbox: VBoxContainer = null
var _supply_wh_buttons: Dictionary = {}
var _supply_fleet_buttons: Dictionary = {}
var _zone_quota_keys: Array = []
var _zone_quota_cards: Dictionary = {}
var _rent_sched_keys: Array = []
var _rent_sched_labels: Dictionary = {}
var _switcher_keys: Array = []
var _switcher_buttons: Array = []
var _last_switcher_sel: int = -1
var _class_table_caches: Dictionary = {}
var _site_keys: Array = []
var _site_cards: Dictionary = {}
var _status_lbl: Label = null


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
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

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
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.60), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "PlayerHousingRootVBox"
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 頂部烏木金邊壓頂橫匾（去多餘印章）
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	var title_vb := VBoxContainer.new()
	title_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vb.add_theme_constant_override("separation", 2)
	hdr.add_child(title_vb)

	_title_lbl = Label.new()
	_title_lbl.name = "PlayerHousingTitle"
	_title_lbl.text = "本號民居院落"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	title_vb.add_child(_title_lbl)

	_owned_count_lbl = Label.new()
	_owned_count_lbl.name = "OwnedHousingCountLabel"
	_owned_count_lbl.text = "自有民居：0 棟"
	_owned_count_lbl.add_theme_font_size_override("font_size", 13)
	_owned_count_lbl.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	_tb.apply_numeric_font(_owned_count_lbl)
	title_vb.add_child(_owned_count_lbl)

	var ring_card := PanelContainer.new()
	ring_card.add_theme_stylebox_override("panel", _tb.make_dark_header_badge_style(10, 4))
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
	r_cap.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	r_txt_vb.add_child(r_cap)
	_occ_detail_lbl = Label.new()
	_occ_detail_lbl.text = "0 / 0 人"
	_occ_detail_lbl.add_theme_font_size_override("font_size", 13)
	_occ_detail_lbl.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	_tb.apply_bold_numeric_font(_occ_detail_lbl)
	r_txt_vb.add_child(_occ_detail_lbl)

	var noi_card := PanelContainer.new()
	noi_card.add_theme_stylebox_override("panel", _tb.make_dark_header_badge_style(12, 6))
	hdr.add_child(noi_card)
	var nvb := VBoxContainer.new()
	nvb.add_theme_constant_override("separation", 1)
	noi_card.add_child(nvb)
	var ncap := Label.new()
	ncap.text = "每日淨租金 (NOI)"
	ncap.add_theme_font_size_override("font_size", 11)
	ncap.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	nvb.add_child(ncap)
	_noi_lbl = Label.new()
	_noi_lbl.name = "HousingNetNoiLabel"
	_noi_lbl.text = "0.00 兩/日"
	_noi_lbl.add_theme_font_size_override("font_size", 15)
	_noi_lbl.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	_tb.apply_bold_numeric_font(_noi_lbl)
	nvb.add_child(_noi_lbl)

	var silver_card := PanelContainer.new()
	silver_card.add_theme_stylebox_override("panel", _tb.make_dark_header_badge_style(10, 5))
	hdr.add_child(silver_card)
	_silver_badge_lbl = Label.new()
	_silver_badge_lbl.text = "庫銀 0.00 兩"
	_silver_badge_lbl.add_theme_font_size_override("font_size", 13)
	_silver_badge_lbl.add_theme_color_override("font_color", _assets.color_of("hud_silver_gold"))
	_tb.apply_bold_numeric_font(_silver_badge_lbl)
	silver_card.add_child(_silver_badge_lbl)

	var btn_close := Button.new()
	btn_close.name = "BtnClosePlayerHousing"
	btn_close.text = "✕"
	btn_close.custom_minimum_size = Vector2(36.0, 34.0)
	btn_close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(btn_close, [8, 4], "regular")
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	# 尚未設商棧引導列
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "HousingNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, true, 12, 7))
	_root_vbox.add_child(_no_wh_banner)

	var nwh_hb := HBoxContainer.new()
	nwh_hb.add_theme_constant_override("separation", 12)
	_no_wh_banner.add_child(nwh_hb)

	var nwh_lbl := Label.new()
	nwh_lbl.text = "須先於本港設立本號商棧方可置產建房"
	nwh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nwh_lbl.add_theme_font_override("font", _tb.bold_font())
	nwh_lbl.add_theme_font_size_override("font_size", 14)
	nwh_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	nwh_hb.add_child(nwh_lbl)

	_btn_go_wh = Button.new()
	_btn_go_wh.name = "BtnGoEstablishWarehouseHousing"
	_btn_go_wh.text = "前往商棧開立"
	_btn_go_wh.custom_minimum_size = Vector2(130.0, 30.0)
	_tb.style_primary_button(_btn_go_wh, [12, 4], "regular")
	_btn_go_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	nwh_hb.add_child(_btn_go_wh)

	# 主體雙欄：左欄（配額＋新建＋已落成明細）｜ 右欄（在建住宅工地免稅直投）
	var body_split := HBoxContainer.new()
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 14)
	_root_vbox.add_child(body_split)

	var left_scroll := ScrollContainer.new()
	left_scroll.name = "HousingLeftScroll"
	left_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_scroll.size_flags_stretch_ratio = 1.22
	left_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body_split.add_child(left_scroll)

	var left_vb := VBoxContainer.new()
	left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_vb.add_theme_constant_override("separation", 10)
	left_scroll.add_child(left_vb)

	_tb.create_ledger_section_header(left_vb, "本城三圈住宅配額與方案 A 地租", "bronze_gold", "")

	_zone_quota_box = HBoxContainer.new()
	_zone_quota_box.add_theme_constant_override("separation", 10)
	left_vb.add_child(_zone_quota_box)

	var ref_bar := PanelContainer.new()
	ref_bar.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, false, 10, 6))
	left_vb.add_child(ref_bar)
	var ref_vb := VBoxContainer.new()
	ref_vb.add_theme_constant_override("separation", 4)
	ref_bar.add_child(ref_vb)

	_city_ref_lbl = Label.new()
	_city_ref_lbl.text = "全城總佔床率參考：—"
	_city_ref_lbl.add_theme_font_size_override("font_size", 13)
	_city_ref_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_city_ref_lbl)
	ref_vb.add_child(_city_ref_lbl)

	_rent_sched_box = HBoxContainer.new()
	_rent_sched_box.add_theme_constant_override("separation", 10)
	ref_vb.add_child(_rent_sched_box)

	# 新建標準住宅立項卡
	_tb.create_ledger_section_header(left_vb, "新建標準住宅立項", "vermilion_red", "")

	var build_card := PanelContainer.new()
	build_card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, true, 12, 10))
	left_vb.add_child(build_card)

	var b_hb := HBoxContainer.new()
	b_hb.add_theme_constant_override("separation", 12)
	build_card.add_child(b_hb)

	var b_info_vb := VBoxContainer.new()
	b_info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_info_vb.add_theme_constant_override("separation", 4)
	b_hb.add_child(b_info_vb)

	_build_summary_lbl = Label.new()
	_build_summary_lbl.text = "標準住宅（40 床）｜ 工期 10 天"
	_build_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_build_summary_lbl.add_theme_font_override("font", _tb.bold_font())
	_build_summary_lbl.add_theme_font_size_override("font_size", 14)
	_build_summary_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_build_summary_lbl)
	b_info_vb.add_child(_build_summary_lbl)

	_build_mats_lbl = Label.new()
	_build_mats_lbl.text = "所需建材：—"
	_build_mats_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_build_mats_lbl.add_theme_font_size_override("font_size", 13)
	_build_mats_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_build_mats_lbl)
	b_info_vb.add_child(_build_mats_lbl)

	_btn_build_housing = Button.new()
	_btn_build_housing.name = "BtnBuildHousing"
	_btn_build_housing.text = "立項興建"
	_btn_build_housing.custom_minimum_size = Vector2(126.0, 38.0)
	_btn_build_housing.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_primary_button(_btn_build_housing, [12, 4], "regular")
	_btn_build_housing.pressed.connect(_on_build_housing_pressed)
	b_hb.add_child(_btn_build_housing)

	# 已落成自有民居區（兼容 M6 空置與有物業雙態）
	_tb.create_ledger_section_header(left_vb, "已落成自有民居明細", "bronze_gold", "")

	_empty_container = VBoxContainer.new()
	_empty_container.name = "HousingEmptyStateContainer"
	_empty_container.add_theme_constant_override("separation", 6)
	left_vb.add_child(_empty_container)

	var empty_p := PanelContainer.new()
	empty_p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, false, 12, 10))
	_empty_container.add_child(empty_p)
	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本號於本港尚無已落成自有民居 — 可於上方立項興建"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 14)
	_empty_plaque_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	empty_p.add_child(_empty_plaque_lbl)

	_populated_container = VBoxContainer.new()
	_populated_container.name = "HousingPopulatedStateContainer"
	_populated_container.visible = false
	_populated_container.add_theme_constant_override("separation", 8)
	left_vb.add_child(_populated_container)

	var sw_scroll := ScrollContainer.new()
	sw_scroll.custom_minimum_size = Vector2(0.0, 40.0)
	sw_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_populated_container.add_child(sw_scroll)

	_switcher_box = _tb.create_tab_well(sw_scroll, 4, 3, 6)

	var det_split := HBoxContainer.new()
	det_split.add_theme_constant_override("separation", 10)
	_populated_container.add_child(det_split)

	var single_card := PanelContainer.new()
	single_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	single_card.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(6, 4, false))
	det_split.add_child(single_card)
	var svb := VBoxContainer.new()
	svb.add_theme_constant_override("separation", 6)
	single_card.add_child(svb)

	_single_title_lbl = Label.new()
	_single_title_lbl.text = "選定院落明細"
	_single_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_single_title_lbl.add_theme_font_size_override("font_size", 14)
	_single_title_lbl.add_theme_color_override("font_color", _assets.color_of("ledger_section_ink"))
	svb.add_child(_single_title_lbl)

	var s_rule := ColorRect.new()
	s_rule.custom_minimum_size = Vector2(0.0, 1.0)
	s_rule.color = _assets.color_of("ledger_rule")
	svb.add_child(s_rule)

	_single_rows_box = VBoxContainer.new()
	_single_rows_box.add_theme_constant_override("separation", 2)
	svb.add_child(_single_rows_box)

	_single_totals_lbl = Label.new()
	_single_totals_lbl.text = "毛租金 / 地租\n淨租金"
	_single_totals_lbl.add_theme_font_size_override("font_size", 13)
	_single_totals_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_single_totals_lbl)
	svb.add_child(_single_totals_lbl)

	var sum_card := PanelContainer.new()
	sum_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sum_card.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(12, 4, true))
	det_split.add_child(sum_card)
	var mvb := VBoxContainer.new()
	mvb.add_theme_constant_override("separation", 6)
	sum_card.add_child(mvb)

	_tb.create_ledger_section_header(mvb, "本城自有住宅彙總（地段優先住滿制）", "bronze_gold", "")

	_summary_rows_box = VBoxContainer.new()
	_summary_rows_box.add_theme_constant_override("separation", 2)
	mvb.add_child(_summary_rows_box)

	_summary_totals_lbl = Label.new()
	_summary_totals_lbl.text = "合計毛租金 / 合計地租\n合計淨租金"
	_summary_totals_lbl.add_theme_font_size_override("font_size", 13)
	_summary_totals_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_summary_totals_lbl)
	mvb.add_child(_summary_totals_lbl)

	# 右欄：在建住宅工地與雙源直投
	var right_panel := PanelContainer.new()
	right_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_panel.size_flags_stretch_ratio = 0.88
	right_panel.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(14, 4, true))
	body_split.add_child(right_panel)

	var right_vb := VBoxContainer.new()
	right_vb.add_theme_constant_override("separation", 8)
	right_panel.add_child(right_vb)

	_tb.create_ledger_section_header(right_vb, "本港在建住宅工地（免稅直投）", "vermilion_red", "")

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	right_vb.add_child(fl_row)

	var fl_cap := Label.new()
	fl_cap.text = "投料船隊"
	fl_cap.add_theme_font_size_override("font_size", 13)
	fl_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	fl_row.add_child(fl_cap)

	_opt_supply_fleet = OptionButton.new()
	_opt_supply_fleet.name = "OptHousingSupplyFleet"
	_opt_supply_fleet.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_supply_fleet.custom_minimum_size = Vector2(0.0, 28.0)
	_opt_supply_fleet.item_selected.connect(_on_supply_fleet_selected)
	fl_row.add_child(_opt_supply_fleet)

	_fleet_hint_lbl = Label.new()
	_fleet_hint_lbl.text = ""
	_fleet_hint_lbl.add_theme_font_size_override("font_size", 12)
	_fleet_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_fleet_hint_lbl)
	right_vb.add_child(_fleet_hint_lbl)

	var sites_scroll := ScrollContainer.new()
	sites_scroll.name = "HousingSitesScroll"
	sites_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sites_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(sites_scroll)

	_sites_vbox = VBoxContainer.new()
	_sites_vbox.name = "HousingSitesVBox"
	_sites_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sites_vbox.add_theme_constant_override("separation", 8)
	sites_scroll.add_child(_sites_vbox)

	# 固定單行底部狀態列
	var bot_rule := ColorRect.new()
	bot_rule.custom_minimum_size = Vector2(0.0, 1.0)
	bot_rule.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(bot_rule)

	_status_lbl = Label.new()
	_status_lbl.name = "HousingStatusLabel"
	_status_lbl.text = "就緒"
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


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


func sync_selected_fleet(fleet_id: String) -> void:
	_selected_fleet_id = fleet_id
	if visible:
		refresh()


func _on_supply_fleet_selected(idx: int) -> void:
	if _opt_supply_fleet == null or idx < 0:
		return
	_selected_fleet_id = String(_opt_supply_fleet.get_item_metadata(idx))
	if visible:
		_render_construction_sites()


func _on_build_housing_pressed() -> void:
	execute_build_housing()


func execute_build_housing() -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_build_player_housing(_city_id)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "已立項興建住宅"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "立項失敗")))
		_set_status(err_m, false)
	return res


func execute_supply_site(site_id: String, from_fleet: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_supply_construction_site(
		_city_id, site_id, from_fleet, _selected_fleet_id if from_fleet else ""
	)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "投料完成"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "投料失敗")))
		_set_status(err_m, false)
	return res


func _set_status(msg: String, ok_tone: bool) -> void:
	if _status_lbl == null:
		return
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override(
		"font_color",
		_assets.color_of("profit_green") if ok_tone else _assets.color_of("loss_red")
	)


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_player_housing_data(_city_id, _buildings_override)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var city_zh: String = String(d.get("name_zh", _city_id))
	var owned_cnt: int = int(d.get("owned_count", 0))
	var bld_cnt: int = int(d.get("building_count", 0))
	_title_lbl.text = "【%s】本號民居院落" % city_zh
	_owned_count_lbl.text = "自有民居：%d 棟 ｜ 在建：%d 處（每棟 40 床）" % [owned_cnt, bld_cnt]
	_occ_ring.set_ring_value(int(d.get("occupancy_ratio_bp", 0)), String(d.get("occupancy_pct_text", "0.0%")), _assets, _tb)
	_occ_detail_lbl.text = "%d / %d 人" % [int(d.get("total_occupied", 0)), int(d.get("total_beds", 0))]
	_noi_lbl.text = String(d.get("total_net_noi_text", "0.00 兩/日"))
	var noi_raw: int = int(d.get("total_net_noi_raw", 0))
	_noi_lbl.add_theme_color_override(
		"font_color",
		Color(0.58, 0.88, 0.65) if noi_raw > 0 else (Color(0.98, 0.56, 0.50) if noi_raw < 0 else Color(0.965, 0.890, 0.729))
	)
	_silver_badge_lbl.text = "庫銀 %s" % String(d.get("player_silver_text", "0.00 兩"))

	var has_wh: bool = bool(d.get("has_warehouse", false))
	_no_wh_banner.visible = not has_wh

	_render_quota_and_build_quote()

	if owned_cnt == 0:
		_empty_container.visible = true
		_populated_container.visible = false
		_empty_plaque_lbl.text = "本號於【%s】尚無已落成自有民居 — 可於上方立項興建" % city_zh
	else:
		_empty_container.visible = false
		_populated_container.visible = true
		_render_populated_state()

	_render_construction_sites()


func _render_quota_and_build_quote() -> void:
	var d: Dictionary = _last_data
	var ring_counts: Dictionary = d.get("ring_counts", {}) as Dictionary
	var quota_rows: Array = d.get("zone_quota_rows", []) as Array
	var new_q_keys: Array = []
	for zr_v in quota_rows:
		new_q_keys.append(String((zr_v as Dictionary).get("zone_ring", "")))

	if new_q_keys != _zone_quota_keys or _zone_quota_cards.is_empty():
		_clear_children(_zone_quota_box)
		_zone_quota_cards.clear()
		_zone_quota_keys = new_q_keys.duplicate()
		for zi in range(quota_rows.size()):
			var zr: Dictionary = quota_rows[zi]
			var zkey: String = String(zr.get("zone_ring", ""))
			var zcard := PanelContainer.new()
			zcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			zcard.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(10, 6, zi > 0))
			_zone_quota_box.add_child(zcard)

			var zvb := VBoxContainer.new()
			zvb.add_theme_constant_override("separation", 3)
			zcard.add_child(zvb)

			var z_nm := Label.new()
			z_nm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_nm.add_theme_font_override("font", _tb.bold_font())
			z_nm.add_theme_font_size_override("font_size", 14)
			z_nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			zvb.add_child(z_nm)

			var z_rem := Label.new()
			z_rem.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_rem.add_theme_font_size_override("font_size", 13)
			z_rem.add_theme_color_override("font_color", _assets.color_of("profit_green"))
			_tb.apply_bold_numeric_font(z_rem)
			zvb.add_child(z_rem)

			var z_use := Label.new()
			z_use.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_use.add_theme_font_size_override("font_size", 12)
			z_use.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(z_use)
			zvb.add_child(z_use)

			var z_lr := Label.new()
			z_lr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			z_lr.add_theme_font_size_override("font_size", 12)
			z_lr.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
			_tb.apply_numeric_font(z_lr)
			zvb.add_child(z_lr)
			_zone_quota_cards[zkey] = {"z_nm": z_nm, "z_rem": z_rem, "z_use": z_use, "z_lr": z_lr}

	for zr_v2 in quota_rows:
		var zr2: Dictionary = zr_v2
		var zkey2: String = String(zr2.get("zone_ring", ""))
		var zc: Dictionary = _zone_quota_cards[zkey2]
		(zc["z_nm"] as Label).text = "%s（本號 %d 棟）" % [String(zr2["zone_label_zh"]), int(ring_counts.get(zkey2, 0))]
		(zc["z_rem"] as Label).text = "剩餘可建：%s" % String(zr2["remaining_beds_text"])
		(zc["z_use"] as Label).text = "已建 %s ／ 上限 %s" % [String(zr2["used_text"]), String(zr2["capacity_text"])]
		(zc["z_lr"] as Label).text = "地租 %s" % String(zr2["land_rent_text"])

	_city_ref_lbl.text = "全城佔床率：%s / %s 床（%s · 共 %d 棟）" % [
		_session.format_int_comma(int(d.get("city_occupied_beds", 0))),
		_session.format_int_comma(int(d.get("city_total_beds", 0))),
		String(d.get("city_occupancy_pct_text", "0.0%")),
		int(d.get("city_total_buildings", 0)),
	]
	var r_sched: Array = d.get("rent_schedule", []) as Array
	var new_r_keys: Array = []
	for rs_v in r_sched:
		new_r_keys.append(String((rs_v as Dictionary)["name_zh"]))
	if new_r_keys != _rent_sched_keys or _rent_sched_labels.is_empty():
		_clear_children(_rent_sched_box)
		_rent_sched_labels.clear()
		_rent_sched_keys = new_r_keys.duplicate()
		for rs_v2 in r_sched:
			var rs2: Dictionary = rs_v2
			var r_nm: String = String(rs2["name_zh"])
			var lbl := Label.new()
			lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_numeric_font(lbl)
			_rent_sched_box.add_child(lbl)
			_rent_sched_labels[r_nm] = lbl
	for rs_v3 in r_sched:
		var rs3: Dictionary = rs_v3
		var r_nm2: String = String(rs3["name_zh"])
		var r_lbl: Label = _rent_sched_labels[r_nm2]
		r_lbl.text = "%s：%s" % [r_nm2, String(rs3["rate_text"])]
		r_lbl.add_theme_color_override("font_color", _assets.color_of(String(rs3["color_key"])))

	var bq: Dictionary = d.get("build_quote", {}) as Dictionary
	if bq.is_empty():
		_btn_build_housing.disabled = true
		return
	_build_summary_lbl.text = "標準住宅（%d 床 · 將配 %s）｜ 規費 %s ｜ 工期 %d 天 ｜ 日地租 %s" % [
		int(bq.get("beds", 40)),
		String(bq.get("zone_label_zh", "內城")),
		String(bq.get("cash_cost_text", "—")),
		int(bq.get("build_days", 10)),
		String(bq.get("daily_land_rent_text", "—")),
	]
	_build_mats_lbl.text = "所需建材：%s" % String(bq.get("materials_summary_text", "—"))
	var can_bld: bool = bool(bq.get("can_build", false))
	_btn_build_housing.disabled = not can_bld
	if not can_bld and not String(bq.get("reason", "")).is_empty():
		_set_status(String(bq["reason"]), false)


func _render_populated_state() -> void:
	var d: Dictionary = _last_data
	var buildings: Array = d.get("buildings", [])
	if buildings.is_empty():
		return
	_selected_idx = clampi(_selected_idx, 0, buildings.size() - 1)

	var new_b_keys: Array = []
	for b_v in buildings:
		new_b_keys.append(String((b_v as Dictionary).get("building_id", "")))

	if new_b_keys != _switcher_keys or _switcher_buttons.size() != buildings.size():
		_clear_children(_switcher_box)
		_switcher_buttons.clear()
		_switcher_keys = new_b_keys.duplicate()
		_last_switcher_sel = -1
		for i in range(buildings.size()):
			var sb_btn := Button.new()
			sb_btn.name = "BtnHouseIdx_%d" % i
			sb_btn.custom_minimum_size = Vector2(200.0, 26.0)
			_tb.apply_numeric_font(sb_btn)
			var cap_i: int = i
			sb_btn.pressed.connect(func() -> void: select_building(cap_i))
			_switcher_box.add_child(sb_btn)
			_switcher_buttons.append(sb_btn)

	var sel_changed: bool = (_last_switcher_sel != _selected_idx)
	_last_switcher_sel = _selected_idx
	for i2 in range(buildings.size()):
		var b: Dictionary = buildings[i2]
		var sb_btn2: Button = _switcher_buttons[i2]
		sb_btn2.text = "%s｜%d/%d人 (%s)" % [
			String(b["zone_label_zh"]),
			int(b["occupied"]),
			int(b["beds"]),
			String(b["net_noi_text"]),
		]
		if sel_changed:
			if i2 == _selected_idx:
				_tb.style_compact_active_subtab(sb_btn2, [10, 2])
			else:
				_tb.style_compact_inactive_subtab(sb_btn2, [10, 2])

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
	var cache: Dictionary = _class_table_caches.get(box, {}) as Dictionary
	var cached_keys: Array = cache.get("keys", []) as Array
	var cached_rows: Array = cache.get("rows", []) as Array
	var new_keys: Array = []
	for r_v in rows:
		new_keys.append(String((r_v as Dictionary).get("name_zh", "")))

	if new_keys != cached_keys or cached_rows.size() != rows.size():
		_clear_children(box)
		cached_rows = []
		for i in range(rows.size()):
			var r: Dictionary = rows[i]
			var rp := PanelContainer.new()
			rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(i, false, 8, 4))
			box.add_child(rp)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 6)
			rp.add_child(hb)

			var sw := ColorRect.new()
			sw.custom_minimum_size = Vector2(7.0, 13.0)
			sw.color = _assets.color_of(String(r["color_key"]))
			hb.add_child(sw)

			var nm := Label.new()
			nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			nm.add_theme_font_override("font", _tb.bold_font())
			nm.add_theme_font_size_override("font_size", 13)
			nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			hb.add_child(nm)

			var rate_l := Label.new()
			rate_l.custom_minimum_size = Vector2(74.0, 0.0)
			rate_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			rate_l.add_theme_font_size_override("font_size", 12)
			rate_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(rate_l)
			hb.add_child(rate_l)

			var cnt_l := Label.new()
			cnt_l.custom_minimum_size = Vector2(54.0, 0.0)
			cnt_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			cnt_l.add_theme_font_size_override("font_size", 13)
			cnt_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_numeric_font(cnt_l)
			hb.add_child(cnt_l)

			var sub_l := Label.new()
			sub_l.custom_minimum_size = Vector2(78.0, 0.0)
			sub_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			sub_l.add_theme_font_size_override("font_size", 13)
			sub_l.add_theme_color_override("font_color", _assets.color_of("profit_green"))
			_tb.apply_bold_numeric_font(sub_l)
			hb.add_child(sub_l)
			cached_rows.append({"sw": sw, "nm": nm, "rate_l": rate_l, "cnt_l": cnt_l, "sub_l": sub_l})
		_class_table_caches[box] = {"keys": new_keys.duplicate(), "rows": cached_rows}

	for i2 in range(rows.size()):
		var r2: Dictionary = rows[i2]
		var cr: Dictionary = cached_rows[i2]
		(cr["sw"] as ColorRect).color = _assets.color_of(String(r2["color_key"]))
		(cr["nm"] as Label).text = String(r2["name_zh"])
		(cr["rate_l"] as Label).text = "%s/日" % String(r2["rate_text"])
		(cr["cnt_l"] as Label).text = "%d 人" % int(r2["count"])
		(cr["sub_l"] as Label).text = String(r2["subtotal_text"])


func _render_construction_sites() -> void:
	var d: Dictionary = _last_data
	var docked: Array = d.get("docked_fleets", []) as Array
	var active_fl: Dictionary = {}
	if docked.is_empty():
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, [], "", "（本港無停泊船隊）")
		_selected_fleet_id = ""
		_fleet_hint_lbl.text = "無停泊船隊，暫僅可由商棧投料"
		_fleet_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	else:
		var fleet_entries: Array = []
		for fl_v in docked:
			var fl_d: Dictionary = fl_v
			var fid: String = String(fl_d["fleet_id"])
			fleet_entries.append({"meta": fid, "label": String(fl_d["display_name"]), "disabled": false})
			if fid == _selected_fleet_id:
				active_fl = fl_d
		if active_fl.is_empty():
			active_fl = docked[0]
			_selected_fleet_id = String(active_fl["fleet_id"])
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, fleet_entries, _selected_fleet_id, "（本港無停泊船隊）")
		if bool(active_fl.get("is_repairing", false)):
			_fleet_hint_lbl.text = "%s 正在船塢維修中（剩 %d 小時），暫不可投料" % [
				String(active_fl["display_name"]),
				int(active_fl.get("repair_rem_hours", 0)),
			]
			_fleet_hint_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		else:
			_fleet_hint_lbl.text = "可免稅補料之選定船隊：%s" % String(active_fl["display_name"])
			_fleet_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))

	var sites: Array = d.get("construction_sites", []) as Array
	var new_site_keys: Array = []
	for s_v in sites:
		var sd: Dictionary = s_v
		new_site_keys.append("%s:%d" % [String(sd["project_id"]), (sd.get("materials", []) as Array).size()])

	if new_site_keys.is_empty():
		if not _site_keys.is_empty() or _sites_vbox.get_child_count() == 0:
			_clear_children(_sites_vbox)
			_supply_wh_buttons.clear()
			_supply_fleet_buttons.clear()
			_site_cards.clear()
			_site_keys = []
			var none_l := Label.new()
			none_l.text = "本港目前無進行中之住宅建案工地"
			none_l.add_theme_font_size_override("font_size", 13)
			none_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_sites_vbox.add_child(none_l)
		return

	if new_site_keys != _site_keys or _site_cards.is_empty():
		_clear_children(_sites_vbox)
		_supply_wh_buttons.clear()
		_supply_fleet_buttons.clear()
		_site_cards.clear()
		_site_keys = new_site_keys.duplicate()
		for si in range(sites.size()):
			var s: Dictionary = sites[si]
			var sid: String = String(s["project_id"])
			var is_gathering: bool = String(s["status"]) == "gathering_materials"

			var card := PanelContainer.new()
			card.name = "HousingSiteCard_%s" % sid
			card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(si, is_gathering, 10, 8))
			_sites_vbox.add_child(card)

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 6)
			card.add_child(cvb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(top_hb)

			var ttl := Label.new()
			ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl.add_theme_font_override("font", _tb.bold_font())
			ttl.add_theme_font_size_override("font_size", 14)
			ttl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			top_hb.add_child(ttl)

			var st_lbl := Label.new()
			st_lbl.add_theme_font_override("font", _tb.bold_font())
			st_lbl.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(st_lbl)
			top_hb.add_child(st_lbl)

			var mat_rows: Array = []
			for _mr_v in (s.get("materials", []) as Array):
				var m_hb := HBoxContainer.new()
				m_hb.add_theme_constant_override("separation", 8)
				cvb.add_child(m_hb)

				var mn := Label.new()
				mn.custom_minimum_size = Vector2(56.0, 0.0)
				mn.add_theme_font_size_override("font_size", 13)
				mn.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				m_hb.add_child(mn)

				var mp := Label.new()
				mp.custom_minimum_size = Vector2(68.0, 0.0)
				mp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mp.add_theme_font_size_override("font_size", 13)
				mp.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				_tb.apply_bold_numeric_font(mp)
				m_hb.add_child(mp)

				var mwh := Label.new()
				mwh.custom_minimum_size = Vector2(72.0, 0.0)
				mwh.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mwh.add_theme_font_size_override("font_size", 12)
				mwh.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
				_tb.apply_numeric_font(mwh)
				m_hb.add_child(mwh)

				var mbo := Label.new()
				mbo.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				mbo.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mbo.add_theme_font_size_override("font_size", 12)
				mbo.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
				_tb.apply_numeric_font(mbo)
				m_hb.add_child(mbo)
				mat_rows.append({"mn": mn, "mp": mp, "mwh": mwh, "mbo": mbo})

			var act_hb := HBoxContainer.new()
			act_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(act_hb)

			var b_wh := Button.new()
			b_wh.name = "BtnSupplyHousingWh_%s" % sid
			b_wh.text = "商棧投料"
			b_wh.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_wh.custom_minimum_size = Vector2(0.0, 30.0)
			_tb.style_compact_primary_button(b_wh, [10, 3])
			var cap_sid_w: String = sid
			b_wh.pressed.connect(func() -> void: execute_supply_site(cap_sid_w, false))
			act_hb.add_child(b_wh)

			var b_fl := Button.new()
			b_fl.name = "BtnSupplyHousingFleet_%s" % sid
			b_fl.text = "船艙投料"
			b_fl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_fl.custom_minimum_size = Vector2(0.0, 30.0)
			_tb.style_compact_secondary_button(b_fl, [10, 3])
			var cap_sid_f: String = sid
			b_fl.pressed.connect(func() -> void: execute_supply_site(cap_sid_f, true))
			act_hb.add_child(b_fl)

			_site_cards[sid] = {
				"row_idx": si,
				"card": card,
				"ttl": ttl,
				"st_lbl": st_lbl,
				"mat_rows": mat_rows,
				"act_hb": act_hb,
				"b_wh": b_wh,
				"b_fl": b_fl,
				"last_gathering": is_gathering,
			}

	for s_v2 in sites:
		var s2: Dictionary = s_v2
		var sid2: String = String(s2["project_id"])
		var is_gathering2: bool = String(s2["status"]) == "gathering_materials"
		var sc: Dictionary = _site_cards[sid2]
		if bool(sc["last_gathering"]) != is_gathering2:
			(sc["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_ledger_row_style(int(sc["row_idx"]), is_gathering2, 10, 8))
			sc["last_gathering"] = is_gathering2
		(sc["ttl"] as Label).text = "%s · %s" % [String(s2["title_zh"]), String(s2["subtitle_zh"])]
		var st_lbl2: Label = sc["st_lbl"]
		st_lbl2.text = String(s2["status_label"])
		st_lbl2.add_theme_color_override("font_color", _assets.color_of("vermilion_red" if is_gathering2 else "profit_green"))
		var mats2: Array = s2.get("materials", []) as Array
		var m_rows2: Array = sc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrow: Dictionary = m_rows2[mi]
			(mrow["mn"] as Label).text = String(mr2["name_zh"])
			(mrow["mp"] as Label).text = String(mr2["progress_text"])
			(mrow["mwh"] as Label).text = "棧存 %s" % String(mr2["warehouse_stock_text"])
			(mrow["mbo"] as Label).text = String(mr2["buy_order_status_text"])
		var act_hb2: HBoxContainer = sc["act_hb"]
		act_hb2.visible = is_gathering2
		var b_wh2: Button = sc["b_wh"]
		var b_fl2: Button = sc["b_fl"]
		if is_gathering2:
			b_wh2.disabled = not bool(s2.get("can_supply_from_warehouse", false))
			var fl_map2: Dictionary = s2.get("fleet_supply_map", {}) as Dictionary
			b_fl2.disabled = _selected_fleet_id.is_empty() or not bool(fl_map2.get(_selected_fleet_id, false))
			_supply_wh_buttons[sid2] = b_wh2
			_supply_fleet_buttons[sid2] = b_fl2
		else:
			_supply_wh_buttons.erase(sid2)
			_supply_fleet_buttons.erase(sid2)


func _clear_children(node: Node) -> void:
	if node == null:
		return
	for ch in node.get_children():
		node.remove_child(ch)
		ch.queue_free()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func last_data() -> Dictionary:
	return _last_data.duplicate(true)


func is_empty_state() -> bool:
	return int(_last_data.get("owned_count", 0)) == 0


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"root_vbox": _root_vbox,
		"title_label": _title_lbl,
		"owned_count_label": _owned_count_lbl,
		"noi_label": _noi_lbl,
		"empty_container": _empty_container,
		"populated_container": _populated_container,
		"switcher_box": _switcher_box,
		"single_totals_label": _single_totals_lbl,
		"summary_totals_label": _summary_totals_lbl,
		"btn_build_housing": _btn_build_housing,
		"btn_go_warehouse": _btn_go_wh,
		"opt_supply_fleet": _opt_supply_fleet,
		"supply_wh_buttons": _supply_wh_buttons,
		"supply_fleet_buttons": _supply_fleet_buttons,
		"status_label": _status_lbl,
	}
