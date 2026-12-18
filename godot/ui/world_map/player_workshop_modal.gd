extends Control
## M7-2 批次二升級「⑨ 本號工坊實業彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 頂部橫匾：自有工坊間數／在建工地數、匠人聘僱圓環、營運支出／預估毛利、庫銀與關閉鈕；
## 2. 未設商棧提示列：附「前往商棧開立」快捷跳轉，未設棧時阻擋立項建廠；
## 3. 左欄（本港特產工坊白名單立項 ＋ 在建工坊工地雙源直投）｜右欄（按商號群組六檔產能調節、封存／復工與原料可撐天數）。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(city_id: String)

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
		custom_minimum_size = Vector2(54.0, 54.0)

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
		draw_arc(center, r, 0.0, TAU, 36, Color(0.28, 0.23, 0.19, 0.90), 5.0, true)
		if _ratio_bp > 0:
			var frac: float = float(_ratio_bp) / BASIS_POINTS_DEN_F
			var col: Color = Color(0.55, 0.85, 0.62) if _ratio_bp >= 10000 else Color(0.92, 0.72, 0.36)
			draw_arc(center, r, -PI * 0.5, -PI * 0.5 + TAU * frac, 36, col, 5.0, true)
		draw_string(
			_tb.numeric_font(),
			Vector2(0.0, center.y + 4.0),
			_label_text,
			HORIZONTAL_ALIGNMENT_CENTER,
			size.x,
			11,
			Color(0.965, 0.890, 0.729)
		)


var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _workshops_override: Variant = null
var _selected_fleet_id: String = ""
var _last_data: Dictionary = {}

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _count_lbl: Label = null
var _hire_ring: HiringRingView = null
var _hire_status_lbl: Label = null
var _opex_margin_lbl: Label = null
var _silver_badge_lbl: Label = null

var _no_wh_banner: PanelContainer = null
var _btn_go_wh: Button = null

var _buildable_vbox: VBoxContainer = null
var _build_buttons: Dictionary = {}
var _buildable_keys: Array = []
var _buildable_cards: Dictionary = {}
var _opt_supply_fleet: OptionButton = null
var _fleet_hint_lbl: Label = null
var _sites_vbox: VBoxContainer = null
var _supply_wh_buttons: Dictionary = {}
var _supply_fleet_buttons: Dictionary = {}
var _sites_keys: Array = []
var _site_cards: Dictionary = {}

var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _empty_tier_ref_box: HBoxContainer = null
var _empty_tier_rows: Array = []
var _populated_scroll: ScrollContainer = null
var _cards_vbox: VBoxContainer = null
var _capacity_buttons: Dictionary = {}
var _mothball_buttons: Dictionary = {}
var _group_keys: Array = []
var _group_cards: Dictionary = {}
var _last_was_override: bool = false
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

	var rcfg: Dictionary = _assets.player_workshop_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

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
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.60), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "PlayerWorkshopRootVBox"
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 頂部烏木金邊壓頂橫匾（去重複印章）
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	var title_vb := VBoxContainer.new()
	title_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vb.add_theme_constant_override("separation", 2)
	hdr.add_child(title_vb)

	_title_lbl = Label.new()
	_title_lbl.name = "PlayerWorkshopTitle"
	_title_lbl.text = "本號工坊實業"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	title_vb.add_child(_title_lbl)

	_count_lbl = Label.new()
	_count_lbl.text = "自有工坊：0 間（標準滿編 30 人/座）"
	_count_lbl.add_theme_font_size_override("font_size", 13)
	_count_lbl.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	_tb.apply_numeric_font(_count_lbl)
	title_vb.add_child(_count_lbl)

	var ring_card := PanelContainer.new()
	ring_card.add_theme_stylebox_override("panel", _tb.make_dark_header_badge_style(10, 4))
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
	r_cap.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	r_txt_vb.add_child(r_cap)
	_hire_status_lbl = Label.new()
	_hire_status_lbl.text = "0 / 0 人"
	_hire_status_lbl.add_theme_font_size_override("font_size", 13)
	_hire_status_lbl.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	_tb.apply_bold_numeric_font(_hire_status_lbl)
	r_txt_vb.add_child(_hire_status_lbl)

	var op_card := PanelContainer.new()
	op_card.add_theme_stylebox_override("panel", _tb.make_dark_header_badge_style(12, 6))
	hdr.add_child(op_card)
	var op_vb := VBoxContainer.new()
	op_vb.add_theme_constant_override("separation", 1)
	op_card.add_child(op_vb)
	var op_cap := Label.new()
	op_cap.text = "日營運支出 ／ 預估鎖價毛利"
	op_cap.add_theme_font_size_override("font_size", 11)
	op_cap.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	op_vb.add_child(op_cap)
	_opex_margin_lbl = Label.new()
	_opex_margin_lbl.text = "0.0 兩/日 ／ 0.0 兩/日"
	_opex_margin_lbl.add_theme_font_size_override("font_size", 14)
	_opex_margin_lbl.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	_tb.apply_bold_numeric_font(_opex_margin_lbl)
	op_vb.add_child(_opex_margin_lbl)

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
	btn_close.name = "BtnClosePlayerWorkshop"
	btn_close.text = "✕"
	btn_close.custom_minimum_size = Vector2(36.0, 34.0)
	btn_close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(btn_close, [8, 4], "regular")
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	# 尚未設商棧引導列
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "WorkshopNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, true, 12, 7))
	_root_vbox.add_child(_no_wh_banner)

	var nwh_hb := HBoxContainer.new()
	nwh_hb.add_theme_constant_override("separation", 12)
	_no_wh_banner.add_child(nwh_hb)

	var nwh_lbl := Label.new()
	nwh_lbl.text = "須先於本港設立本號商棧方可開辦特產工坊"
	nwh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nwh_lbl.add_theme_font_override("font", _tb.bold_font())
	nwh_lbl.add_theme_font_size_override("font_size", 14)
	nwh_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	nwh_hb.add_child(nwh_lbl)

	_btn_go_wh = Button.new()
	_btn_go_wh.name = "BtnGoEstablishWarehouseWorkshop"
	_btn_go_wh.text = "前往商棧開立"
	_btn_go_wh.custom_minimum_size = Vector2(130.0, 30.0)
	_tb.style_primary_button(_btn_go_wh, [12, 4], "regular")
	_btn_go_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	nwh_hb.add_child(_btn_go_wh)

	# 主體雙欄：左欄（特產白名單建廠 ＋ 在建工地直投）｜右欄（群組營運與六檔調產）
	var body_split := HBoxContainer.new()
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 14)
	_root_vbox.add_child(body_split)

	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 0.92
	left_col.add_theme_constant_override("separation", 8)
	body_split.add_child(left_col)

	_tb.create_ledger_section_header(left_col, "本港特產工坊立項（限特產白名單）", "bronze_gold", "")

	var bld_scroll := ScrollContainer.new()
	bld_scroll.name = "WorkshopBuildableScroll"
	bld_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bld_scroll.size_flags_stretch_ratio = 1.05
	bld_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(bld_scroll)

	_buildable_vbox = VBoxContainer.new()
	_buildable_vbox.name = "WorkshopBuildableVBox"
	_buildable_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_buildable_vbox.add_theme_constant_override("separation", 6)
	bld_scroll.add_child(_buildable_vbox)

	_tb.create_ledger_section_header(left_col, "本港在建工坊工地（免稅直投）", "vermilion_red", "")

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	left_col.add_child(fl_row)

	var fl_cap := Label.new()
	fl_cap.text = "投料船隊"
	fl_cap.add_theme_font_size_override("font_size", 13)
	fl_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	fl_row.add_child(fl_cap)

	_opt_supply_fleet = OptionButton.new()
	_opt_supply_fleet.name = "OptWorkshopSupplyFleet"
	_opt_supply_fleet.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_supply_fleet.custom_minimum_size = Vector2(0.0, 28.0)
	_opt_supply_fleet.item_selected.connect(_on_supply_fleet_selected)
	fl_row.add_child(_opt_supply_fleet)

	_fleet_hint_lbl = Label.new()
	_fleet_hint_lbl.text = ""
	_fleet_hint_lbl.add_theme_font_size_override("font_size", 12)
	_fleet_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_fleet_hint_lbl)
	left_col.add_child(_fleet_hint_lbl)

	var sites_scroll := ScrollContainer.new()
	sites_scroll.name = "WorkshopSitesScroll"
	sites_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sites_scroll.size_flags_stretch_ratio = 0.95
	sites_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(sites_scroll)

	_sites_vbox = VBoxContainer.new()
	_sites_vbox.name = "WorkshopSitesVBox"
	_sites_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sites_vbox.add_theme_constant_override("separation", 6)
	sites_scroll.add_child(_sites_vbox)

	# 右欄：群組營運與六檔調產台
	var right_panel := PanelContainer.new()
	right_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_panel.size_flags_stretch_ratio = 1.08
	right_panel.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(14, 4, true))
	body_split.add_child(right_panel)

	var right_vb := VBoxContainer.new()
	right_vb.add_theme_constant_override("separation", 8)
	right_panel.add_child(right_vb)

	_tb.create_ledger_section_header(right_vb, "自有工坊營運與六檔產能調節（隨時生效，無冷卻）", "bronze_gold", "")

	_empty_container = VBoxContainer.new()
	_empty_container.name = "WorkshopEmptyStateContainer"
	_empty_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_container.add_theme_constant_override("separation", 10)
	right_vb.add_child(_empty_container)

	var plaque := PanelContainer.new()
	plaque.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, false, 14, 12))
	_empty_container.add_child(plaque)
	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本號於本港尚無已落成工坊 — 請於左側特產名錄立項建廠"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 14)
	_empty_plaque_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	plaque.add_child(_empty_plaque_lbl)

	_tb.create_ledger_section_header(_empty_container, "三級工坊方案 A 定額地租參考（封存停工亦照繳）", "vermilion_red", "")

	_empty_tier_ref_box = HBoxContainer.new()
	_empty_tier_ref_box.add_theme_constant_override("separation", 10)
	_empty_container.add_child(_empty_tier_ref_box)

	_populated_scroll = ScrollContainer.new()
	_populated_scroll.name = "WorkshopPopulatedScroll"
	_populated_scroll.visible = false
	_populated_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_populated_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(_populated_scroll)

	_cards_vbox = VBoxContainer.new()
	_cards_vbox.name = "WorkshopCardsVBox"
	_cards_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cards_vbox.add_theme_constant_override("separation", 10)
	_populated_scroll.add_child(_cards_vbox)

	# 固定單行底部狀態列
	var bot_rule := ColorRect.new()
	bot_rule.custom_minimum_size = Vector2(0.0, 1.0)
	bot_rule.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(bot_rule)

	_status_lbl = Label.new()
	_status_lbl.name = "WorkshopStatusLabel"
	_status_lbl.text = "就緒"
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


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


func execute_build_workshop(good_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_build_player_workshop(_city_id, good_id)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "已立項建廠"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "立項建廠失敗")))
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


func execute_set_capacity(good_id: String, pct: int) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_set_player_workshop_capacity(_city_id, good_id, pct)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "產能已調整"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "調產失敗")))
		_set_status(err_m, false)
	return res


func execute_toggle_mothball(good_id: String, mothball: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_toggle_player_workshop_mothball(_city_id, good_id, mothball)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "狀態已更新"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "切換失敗")))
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
	var d: Dictionary = _session.build_player_workshop_data(_city_id, _workshops_override)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var city_zh: String = String(d.get("name_zh", _city_id))
	var cnt: int = int(d.get("owned_count", 0))
	var bld_cnt: int = int(d.get("building_count", 0))
	var std_w: int = int(d.get("standard_max_workers", 30))
	_title_lbl.text = "【%s】本號工坊實業" % city_zh
	_count_lbl.text = "自有工坊：%d 間 ｜ 在建：%d 處（標準滿編 %d 人/棟）" % [cnt, bld_cnt, std_w]

	var act_w: int = int(d.get("total_active_workers", 0))
	var eff_w: int = int(d.get("total_effective_max_workers", 0))
	_hire_ring.set_ring_value(int(d.get("hire_ratio_bp", 0)), "%d/%d" % [act_w, eff_w], _assets, _tb)
	_hire_status_lbl.text = "%d / %d 人（%s）" % [act_w, eff_w, String(d.get("hire_summary_text", ""))]
	_opex_margin_lbl.text = "支出 %s ／ 毛利 %s" % [String(d.get("total_daily_cost_text", "0.0 兩/日")), String(d.get("total_est_margin_text", "0.0 兩/日"))]
	_silver_badge_lbl.text = "庫銀 %s" % String(d.get("player_silver_text", "0.00 兩"))

	var has_wh: bool = bool(d.get("has_warehouse", false))
	_no_wh_banner.visible = not has_wh

	_render_buildable_workshops()
	_render_construction_sites()

	if cnt == 0:
		_empty_container.visible = true
		_populated_scroll.visible = false
		_render_empty_state()
	else:
		_empty_container.visible = false
		_populated_scroll.visible = true
		_render_populated_state()


func _render_buildable_workshops() -> void:
	var opts: Array = _last_data.get("buildable_workshops", []) as Array
	var new_keys: Array = []
	for o_v in opts:
		new_keys.append(String((o_v as Dictionary)["output_good_id"]))

	if new_keys.is_empty():
		if not _buildable_keys.is_empty() or _buildable_vbox.get_child_count() == 0:
			_clear_children(_buildable_vbox)
			_build_buttons.clear()
			_buildable_cards.clear()
			_buildable_keys = []
			var none_l := Label.new()
			none_l.text = "本港尚無標註特產可供建廠"
			none_l.add_theme_font_size_override("font_size", 13)
			none_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_buildable_vbox.add_child(none_l)
		return

	if new_keys != _buildable_keys or _buildable_cards.is_empty():
		_clear_children(_buildable_vbox)
		_build_buttons.clear()
		_buildable_cards.clear()
		_buildable_keys = new_keys.duplicate()
		for i in range(opts.size()):
			var o: Dictionary = opts[i]
			var gid: String = String(o["output_good_id"])

			var card := PanelContainer.new()
			card.name = "BuildableWorkshopCard_%s" % gid
			card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(i, false, 10, 7))
			_buildable_vbox.add_child(card)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 10)
			card.add_child(hb)

			var islot := PanelContainer.new()
			_tb.style_good_icon_slot(islot, 3)
			islot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hb.add_child(islot)
			var ico := TextureRect.new()
			ico.texture = _assets.get_good_texture(gid)
			ico.custom_minimum_size = Vector2(34.0, 34.0)
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			islot.add_child(ico)

			var vb := VBoxContainer.new()
			vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			vb.add_theme_constant_override("separation", 2)
			hb.add_child(vb)

			var r1 := Label.new()
			r1.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			r1.add_theme_font_override("font", _tb.bold_font())
			r1.add_theme_font_size_override("font_size", 13)
			r1.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(r1)
			vb.add_child(r1)

			var r2 := Label.new()
			r2.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			r2.add_theme_font_size_override("font_size", 12)
			r2.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(r2)
			vb.add_child(r2)

			var btn := Button.new()
			btn.name = "BtnBuildWorkshop_%s" % gid
			btn.text = "立項建廠"
			btn.custom_minimum_size = Vector2(96.0, 32.0)
			btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			_tb.style_compact_primary_button(btn, [10, 4])
			var cap_gid: String = gid
			btn.pressed.connect(func() -> void: execute_build_workshop(cap_gid))
			hb.add_child(btn)
			_build_buttons[gid] = btn
			_buildable_cards[gid] = {"r1": r1, "r2": r2, "btn": btn}

	var first_block_reason: String = ""
	for o_v2 in opts:
		var o2: Dictionary = o_v2
		var gid2: String = String(o2["output_good_id"])
		var can_b: bool = bool(o2.get("can_build", false))
		if not can_b and first_block_reason.is_empty():
			first_block_reason = String(o2.get("reason", ""))
		var rec: Dictionary = _buildable_cards[gid2]
		(rec["r1"] as Label).text = "%s工坊 (%s · %s%d人) ｜ 日產 %s ｜ 規費 %s" % [
			String(o2["output_good_name_zh"]),
			String(o2["tier_label"]),
			String(o2["worker_class_name_zh"]),
			int(o2["max_workers"]),
			String(o2["full_output_text"]),
			String(o2["cash_cost_text"]),
		]
		(rec["r2"] as Label).text = "原料：%s ｜ 建材：%s ｜ 工期 %d天 · 地租 %s" % [
			String(o2["inputs_summary_text"]),
			String(o2["materials_summary_text"]),
			int(o2["build_days"]),
			String(o2["daily_land_rent_text"]),
		]
		(rec["btn"] as Button).disabled = not can_b

	if not first_block_reason.is_empty():
		_set_status(first_block_reason, false)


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
		if not _sites_keys.is_empty() or _sites_vbox.get_child_count() == 0:
			_clear_children(_sites_vbox)
			_supply_wh_buttons.clear()
			_supply_fleet_buttons.clear()
			_site_cards.clear()
			_sites_keys = []
			var none_l := Label.new()
			none_l.text = "本港目前無進行中之工坊建案工地"
			none_l.add_theme_font_size_override("font_size", 13)
			none_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_sites_vbox.add_child(none_l)
		return

	if new_site_keys != _sites_keys or _site_cards.is_empty():
		_clear_children(_sites_vbox)
		_supply_wh_buttons.clear()
		_supply_fleet_buttons.clear()
		_site_cards.clear()
		_sites_keys = new_site_keys.duplicate()
		for si in range(sites.size()):
			var s: Dictionary = sites[si]
			var sid: String = String(s["project_id"])
			var is_gathering: bool = String(s["status"]) == "gathering_materials"

			var card := PanelContainer.new()
			card.name = "WorkshopSiteCard_%s" % sid
			card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(si, is_gathering, 10, 8))
			_sites_vbox.add_child(card)

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 5)
			card.add_child(cvb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(top_hb)

			var ttl := Label.new()
			ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl.add_theme_font_override("font", _tb.bold_font())
			ttl.add_theme_font_size_override("font_size", 13)
			ttl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			top_hb.add_child(ttl)

			var st_lbl := Label.new()
			st_lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_bold_numeric_font(st_lbl)
			top_hb.add_child(st_lbl)

			var mat_rows: Array = []
			for _mr_v in (s.get("materials", []) as Array):
				var m_hb := HBoxContainer.new()
				m_hb.add_theme_constant_override("separation", 6)
				cvb.add_child(m_hb)

				var mn := Label.new()
				mn.custom_minimum_size = Vector2(52.0, 0.0)
				mn.add_theme_font_size_override("font_size", 12)
				mn.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				m_hb.add_child(mn)

				var mp := Label.new()
				mp.custom_minimum_size = Vector2(62.0, 0.0)
				mp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mp.add_theme_font_size_override("font_size", 12)
				mp.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				_tb.apply_bold_numeric_font(mp)
				m_hb.add_child(mp)

				var mwh := Label.new()
				mwh.custom_minimum_size = Vector2(58.0, 0.0)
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
			b_wh.name = "BtnSupplyWsWh_%s" % sid
			b_wh.text = "商棧投料"
			b_wh.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_wh.custom_minimum_size = Vector2(0.0, 28.0)
			_tb.style_compact_primary_button(b_wh, [8, 2])
			var cap_sid_w: String = sid
			b_wh.pressed.connect(func() -> void: execute_supply_site(cap_sid_w, false))
			act_hb.add_child(b_wh)

			var b_fl := Button.new()
			b_fl.name = "BtnSupplyWsFleet_%s" % sid
			b_fl.text = "船艙投料"
			b_fl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_fl.custom_minimum_size = Vector2(0.0, 28.0)
			_tb.style_compact_secondary_button(b_fl, [8, 2])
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
			(mrow["mwh"] as Label).text = "棧 %s" % String(mr2["warehouse_stock_text"])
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


func _render_empty_state() -> void:
	var d: Dictionary = _last_data
	_empty_plaque_lbl.text = "本號於【%s】尚無已落成生產工坊 — 可於左側特產名錄立項建廠" % String(d.get("name_zh", _city_id))

	var tier_rents: Array = d.get("tier_land_rents", []) as Array
	if _empty_tier_rows.size() != tier_rents.size():
		_clear_children(_empty_tier_ref_box)
		_empty_tier_rows.clear()
		for ti in range(tier_rents.size()):
			var tcard := PanelContainer.new()
			tcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			tcard.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(10, 6, ti > 0))
			_empty_tier_ref_box.add_child(tcard)
			var tvb := VBoxContainer.new()
			tvb.add_theme_constant_override("separation", 3)
			tcard.add_child(tvb)
			var t1 := Label.new()
			t1.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			t1.add_theme_font_override("font", _tb.bold_font())
			t1.add_theme_font_size_override("font_size", 14)
			t1.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			tvb.add_child(t1)
			var t2 := Label.new()
			t2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			t2.add_theme_font_size_override("font_size", 13)
			t2.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
			_tb.apply_bold_numeric_font(t2)
			tvb.add_child(t2)
			var t3 := Label.new()
			t3.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			t3.add_theme_font_size_override("font_size", 12)
			t3.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(t3)
			tvb.add_child(t3)
			_empty_tier_rows.append({"t1": t1, "t2": t2, "t3": t3})

	for ti2 in range(tier_rents.size()):
		var tr: Dictionary = tier_rents[ti2]
		var r_row: Dictionary = _empty_tier_rows[ti2]
		(r_row["t1"] as Label).text = String(tr["tier_label"])
		(r_row["t2"] as Label).text = "地租：%s" % String(tr["land_rent_text"])
		(r_row["t3"] as Label).text = "滿編 %d 名匠人" % int(d.get("standard_max_workers", 30))


func _make_stat_pair_ref(grid: GridContainer, cap_txt: String) -> Label:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 1)
	grid.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 11)
	cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(cap)
	var val := Label.new()
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 13)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _render_populated_state() -> void:
	if bool(_last_data.get("is_override_mode", false)):
		_clear_children(_cards_vbox)
		_capacity_buttons.clear()
		_mothball_buttons.clear()
		_group_keys.clear()
		_group_cards.clear()
		_last_was_override = true
		_render_override_cards()
		return

	var groups: Array = _last_data.get("workshop_groups", []) as Array
	var cap_tiers: Array = _last_data.get("capacity_tiers_pct", [100, 80, 60, 40, 20, 0]) as Array
	var new_g_keys: Array = []
	for g_v in groups:
		new_g_keys.append(String((g_v as Dictionary)["output_good_id"]))

	if _last_was_override or new_g_keys != _group_keys or _group_cards.is_empty():
		_last_was_override = false
		_clear_children(_cards_vbox)
		_capacity_buttons.clear()
		_mothball_buttons.clear()
		_group_cards.clear()
		_group_keys = new_g_keys.duplicate()
		for i in range(groups.size()):
			var g: Dictionary = groups[i]
			var gid: String = String(g["output_good_id"])
			var is_moth: bool = bool(g.get("is_mothballed", false))
			var cur_cap_pct: int = int(g.get("capacity_pct", 100))

			var card := PanelContainer.new()
			card.name = "WorkshopGroupCard_%s" % gid
			card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(i, not is_moth, 12, 10))
			_cards_vbox.add_child(card)

			var vb := VBoxContainer.new()
			vb.add_theme_constant_override("separation", 7)
			card.add_child(vb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 10)
			vb.add_child(top_hb)

			var islot := PanelContainer.new()
			_tb.style_good_icon_slot(islot, 3)
			top_hb.add_child(islot)
			var ico := TextureRect.new()
			ico.texture = _assets.get_good_texture(gid)
			ico.custom_minimum_size = Vector2(36.0, 36.0)
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			islot.add_child(ico)

			var ttl_vb := VBoxContainer.new()
			ttl_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl_vb.add_theme_constant_override("separation", 2)
			top_hb.add_child(ttl_vb)

			var nm_l := Label.new()
			nm_l.add_theme_font_override("font", _tb.bold_font())
			nm_l.add_theme_font_size_override("font_size", 15)
			nm_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(nm_l)
			ttl_vb.add_child(nm_l)

			var sub_l := Label.new()
			sub_l.add_theme_font_size_override("font_size", 12)
			sub_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(sub_l)
			ttl_vb.add_child(sub_l)

			var st_l := Label.new()
			st_l.add_theme_font_override("font", _tb.bold_font())
			st_l.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(st_l)
			top_hb.add_child(st_l)

			var ops_grid := GridContainer.new()
			ops_grid.columns = 3
			ops_grid.add_theme_constant_override("h_separation", 12)
			ops_grid.add_theme_constant_override("v_separation", 4)
			vb.add_child(ops_grid)

			var stat_workers_val: Label = _make_stat_pair_ref(ops_grid, "在職 / 有效編制 / 滿編")
			var stat_output_val: Label = _make_stat_pair_ref(ops_grid, "預估日產量")
			var stat_supply_val: Label = _make_stat_pair_ref(ops_grid, "本棧原料可撐天數")

			var mat_lbl := Label.new()
			mat_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			mat_lbl.add_theme_font_size_override("font_size", 12)
			mat_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(mat_lbl)
			vb.add_child(mat_lbl)

			var acct_lbl := Label.new()
			acct_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			acct_lbl.add_theme_font_size_override("font_size", 12)
			acct_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_numeric_font(acct_lbl)
			vb.add_child(acct_lbl)

			var ctrl_hb := HBoxContainer.new()
			ctrl_hb.add_theme_constant_override("separation", 6)
			vb.add_child(ctrl_hb)

			var cap_well: HBoxContainer = _tb.create_tab_well(ctrl_hb, 4, 2, 4)
			var g_cap_map: Dictionary = {}
			for pct_v in cap_tiers:
				var pct: int = int(pct_v)
				var cb := Button.new()
				cb.name = "BtnWsCap_%s_%d" % [gid, pct]
				cb.text = "%d%%" % pct
				cb.custom_minimum_size = Vector2(54.0, 26.0)
				cb.add_theme_font_size_override("font_size", 12)
				if cur_cap_pct == pct:
					_tb.style_compact_active_subtab(cb, [8, 2])
				else:
					_tb.style_compact_inactive_subtab(cb, [8, 2])
				_tb.apply_bold_numeric_font(cb)
				var cap_g: String = gid
				var cap_p: int = pct
				cb.pressed.connect(func() -> void: execute_set_capacity(cap_g, cap_p))
				cap_well.add_child(cb)
				g_cap_map[pct] = cb
			_capacity_buttons[gid] = g_cap_map

			var spacer := Control.new()
			spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ctrl_hb.add_child(spacer)

			var card_state: Dictionary = {"cur_moth": is_moth, "last_moth": is_moth, "last_cap": cur_cap_pct}
			var mb := Button.new()
			mb.name = "BtnWsMothball_%s" % gid
			mb.text = "復工" if is_moth else "封存"
			mb.custom_minimum_size = Vector2(78.0, 28.0)
			if is_moth:
				_tb.style_compact_primary_button(mb, [10, 3])
			else:
				_tb.style_compact_danger_button(mb, [10, 3])
			var cap_g2: String = gid
			var cap_state: Dictionary = card_state
			mb.pressed.connect(func() -> void: execute_toggle_mothball(cap_g2, not bool(cap_state["cur_moth"])))
			ctrl_hb.add_child(mb)
			_mothball_buttons[gid] = mb

			_group_cards[gid] = {
				"row_idx": i,
				"card": card,
				"nm_l": nm_l,
				"sub_l": sub_l,
				"st_l": st_l,
				"stat_workers_val": stat_workers_val,
				"stat_output_val": stat_output_val,
				"stat_supply_val": stat_supply_val,
				"mat_lbl": mat_lbl,
				"acct_lbl": acct_lbl,
				"cap_map": g_cap_map,
				"mb_btn": mb,
				"state": card_state,
			}

	for g_v2 in groups:
		var g2: Dictionary = g_v2
		var gid2: String = String(g2["output_good_id"])
		var is_moth2: bool = bool(g2.get("is_mothballed", false))
		var cur_cap_pct2: int = int(g2.get("capacity_pct", 100))
		var gc: Dictionary = _group_cards[gid2]
		var st_d: Dictionary = gc["state"]
		st_d["cur_moth"] = is_moth2

		if bool(st_d["last_moth"]) != is_moth2:
			st_d["last_moth"] = is_moth2
			(gc["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_ledger_row_style(int(gc["row_idx"]), not is_moth2, 12, 10))
			var mb2: Button = gc["mb_btn"]
			mb2.text = "復工" if is_moth2 else "封存"
			if is_moth2:
				_tb.style_compact_primary_button(mb2, [10, 3])
			else:
				_tb.style_compact_danger_button(mb2, [10, 3])

		if int(st_d["last_cap"]) != cur_cap_pct2:
			st_d["last_cap"] = cur_cap_pct2
			var g_cap_map2: Dictionary = gc["cap_map"]
			for pct_k in g_cap_map2:
				var cb2: Button = g_cap_map2[pct_k]
				if int(pct_k) == cur_cap_pct2:
					_tb.style_compact_active_subtab(cb2, [8, 2])
				else:
					_tb.style_compact_inactive_subtab(cb2, [8, 2])

		(gc["nm_l"] as Label).text = "%s工坊群組 (%s · 共 %d 棟)" % [
			String(g2["output_good_name_zh"]),
			String(g2["tier_label"]),
			int(g2["workshop_count"]),
		]
		(gc["sub_l"] as Label).text = "本棧成品庫存：%s ｜ 當地現價 %s ｜ 方案 A 地租 %s" % [
			String(g2["warehouse_output_stock_text"]),
			String(g2["spot_price_text"]),
			String(g2["daily_land_rent_text"]),
		]
		var st_l2: Label = gc["st_l"]
		st_l2.text = String(g2["status_label"])
		var st_col2: Color = _assets.color_of("badge_mothballed") if is_moth2 else (_assets.color_of("loss_red") if bool(g2.get("is_material_shortage", false)) else _assets.color_of("profit_green"))
		st_l2.add_theme_color_override("font_color", st_col2)

		var sw: Label = gc["stat_workers_val"]
		sw.text = "%d / %d / %d 名%s" % [
			int(g2["active_workers_sum"]),
			int(g2["effective_max_workers_sum"]),
			int(g2["max_workers_sum"]),
			String(g2["worker_class_name_zh"]),
		]
		sw.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))

		var so: Label = gc["stat_output_val"]
		so.text = String(g2["est_daily_output_text"])
		so.add_theme_color_override("font_color", _assets.color_of("profit_green" if not is_moth2 else "secondary_ink"))

		var ss: Label = gc["stat_supply_val"]
		ss.text = String(g2["supply_days_text"])
		ss.add_theme_color_override("font_color", _assets.color_of("loss_red" if bool(g2.get("is_material_shortage", false)) else "charcoal_ink"))

		(gc["mat_lbl"] as Label).text = "每日原料需求：%s" % String(g2["inputs_summary_text"])
		(gc["acct_lbl"] as Label).text = "會計累計｜產出 %s（轉價 %s）｜ 原料 %s ｜ 工資 %s ｜ 地租 %s ｜ 合計成本 %s" % [
			String(g2["acct_output_qty_text"]),
			String(g2["acct_output_value_text"]),
			String(g2["acct_input_cost_text"]),
			String(g2["acct_wages_paid_text"]),
			String(g2["acct_land_rent_text"]),
			String(g2["acct_total_production_cost_text"]),
		]


func _add_stat_pair(grid: GridContainer, cap_txt: String, val_txt: String, col_key: String) -> void:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 1)
	grid.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 11)
	cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(cap)
	var val := Label.new()
	val.text = val_txt
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 13)
	val.add_theme_color_override("font_color", _assets.color_of(col_key))
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)


func _render_override_cards() -> void:
	var rows: Array = _last_data.get("workshops", []) as Array
	for i in range(rows.size()):
		var ws: Dictionary = rows[i]
		var card := PanelContainer.new()
		card.name = "WorkshopCard_%d" % i
		card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(i, false, 12, 10))
		_cards_vbox.add_child(card)

		var main_hb := HBoxContainer.new()
		main_hb.add_theme_constant_override("separation", 12)
		card.add_child(main_hb)

		var left_vb := VBoxContainer.new()
		left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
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
		ico.custom_minimum_size = Vector2(40.0, 40.0)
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
		nm_l.add_theme_font_size_override("font_size", 15)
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

		var quad_grid := GridContainer.new()
		quad_grid.columns = 2
		quad_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		quad_grid.add_theme_constant_override("h_separation", 10)
		quad_grid.add_theme_constant_override("v_separation", 4)
		main_hb.add_child(quad_grid)

		_add_stat_pair(quad_grid, "當日鎖價原料成本", String(ws["mat_cost_text"]), "charcoal_ink")
		_add_stat_pair(quad_grid, "每日工資支出", String(ws["wage_text"]), "charcoal_ink")
		_add_stat_pair(quad_grid, "方案 A 定額地租（停工照繳）", String(ws["land_rent_text"]), "bronze_dark")
		var m_raw: int = int(ws["est_margin_raw"])
		var m_col_k: String = "profit_green" if m_raw > 0 else ("loss_red" if m_raw < 0 else "charcoal_ink")
		_add_stat_pair(quad_grid, "單件成本 ／ 鎖價毛利", "%s ｜ %s" % [String(ws["unit_cost_text"]), String(ws["est_margin_text"])], m_col_k)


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
		"count_label": _count_lbl,
		"empty_container": _empty_container,
		"populated_scroll": _populated_scroll,
		"cards_vbox": _cards_vbox,
		"btn_go_warehouse": _btn_go_wh,
		"build_buttons": _build_buttons,
		"opt_supply_fleet": _opt_supply_fleet,
		"supply_wh_buttons": _supply_wh_buttons,
		"supply_fleet_buttons": _supply_fleet_buttons,
		"capacity_buttons": _capacity_buttons,
		"mothball_buttons": _mothball_buttons,
		"status_label": _status_lbl,
	}
