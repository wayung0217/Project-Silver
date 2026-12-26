extends Control
## G8C 批次三「開局籌備 · 商號立冊」彈窗（置中 1240×840）：
## 1. 換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UIInkDivider、UIPaperGridFrame、UISealBadge 與 UIMotion；
## 2. 清零國字編號、單字方印、管線符號、StyleBoxFlat 與表面 (Esc) 廢字；
## 3. 送出開局時自動綁定專屬 npc_name_seed，供散商名字池於本局隨機抽取並跨存讀檔鎖定。

signal launch_requested(seed_val: int, player_start_overrides: Dictionary)
signal cancelled()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const COL_LEFT_WIDTH: float = 436.0
const PORT_ROW_H: int = 34
const PORT_ROW_SEP: int = 4
const PORT_VISIBLE_ROWS: int = 7
const SHIP_ICON_SIZE: float = 52.0
const PORT_ICON_SIZE: float = 48.0
const SPEC_ICON_SIZE: float = 24.0
const FOOTER_BTN_W: float = 160.0
const FOOTER_BTN_H: float = 42.0
const STEP_BTN_W: float = 90.0
const STEP_BTN_H: float = 34.0

const INK_DARK: Color = Color("#1E1815")
const INK_SUB: Color = Color("#5C4938")
const INK_PROFIT: Color = Color("#26593C")
const INK_LOSS: Color = Color("#8E261E")

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _catalog: Dictionary = {}
var _defaults: Dictionary = {}

var _ports: Array = []
var _ports_by_id: Dictionary = {}
var _ships: Array = []
var _ships_by_id: Dictionary = {}
var _presets: Array = []
var _lighterage_extra_ticks: int = 8
var _lighterage_fee_text: String = "0.25"

var _selected_port_id: String = "hongkong"
var _selected_ship_id: String = "fuchuan"
var _active_preset_id: String = "steady"
var _npc_name_seed_override: int = 0
var _rng := RandomNumberGenerator.new()

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _firm_edit: LineEdit = null
var _port_list_box: VBoxContainer = null
var _port_buttons: Dictionary = {}
var _port_preview_icon: TextureRect = null
var _port_preview_title: Label = null
var _port_preview_sub: Label = null
var _port_circle_lbl: Label = null
var _port_depth_lbl: Label = null
var _port_tax_lbl: Label = null
var _port_preview_metrics: Label = null
var _port_specs_flow: HBoxContainer = null
var _preset_buttons: Dictionary = {}
var _silver_edit: LineEdit = null
var _silver_range_lbl: Label = null
var _ship_cards_box: HBoxContainer = null
var _ship_buttons: Dictionary = {}
var _ship_card_panels: Dictionary = {}
var _shallow_warning_panel: PanelContainer = null
var _shallow_warning_lbl: Label = null
var _shallow_warning_active: bool = false
var _seed_edit: LineEdit = null
var _seed_range_lbl: Label = null
var _error_lbl: Label = null
var _selected_rival_count: int = 8
var _selected_rival_preset_id: String = "humble"
var _selected_rival_aggression: String = "standard"
var _rival_count_buttons: Dictionary = {}
var _rival_preset_buttons: Dictionary = {}
var _rival_agg_buttons: Dictionary = {}


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_catalog: Dictionary = {}) -> void:
	_assets = p_assets
	_tb = p_tb
	if p_catalog.is_empty():
		var gs := GameSession.new()
		_catalog = gs.get_setup_catalog()
	else:
		_catalog = p_catalog.duplicate(true)
	_defaults = _catalog.get("defaults", GameSession.DEFAULT_DEFAULTS) as Dictionary
	_ports = _catalog.get("ports", []) as Array
	_ships = _catalog.get("ships", []) as Array
	_presets = _defaults.get("starting_presets", []) as Array
	_lighterage_extra_ticks = int(_catalog.get("lighterage_extra_ticks", 8))
	_lighterage_fee_text = String(_catalog.get("lighterage_fee_text", "0.25"))
	_ports_by_id.clear()
	for pv in _ports:
		var pd: Dictionary = pv as Dictionary
		_ports_by_id[String(pd["city_id"])] = pd
	_ships_by_id.clear()
	for sv in _ships:
		var sd: Dictionary = sv as Dictionary
		_ships_by_id[String(sd["ship_type_id"])] = sd
	_rng.randomize()
	_build_ui()
	_reset_to_defaults()


func _add_section_header(parent: Node, title_txt: String) -> void:
	_add_section_header_return(parent, title_txt)


func _add_section_header_return(parent: Node, title_txt: String) -> Label:
	var lbl := Label.new()
	lbl.text = title_txt
	lbl.add_theme_font_override("font", _tb.bold_font())
	lbl.add_theme_font_size_override("font_size", 15)
	lbl.add_theme_color_override("font_color", INK_DARK)
	parent.add_child(lbl)
	var div := UIInkDivider.new()
	div.setup(_assets, 8, 1)
	parent.add_child(div)
	return lbl


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "SetupBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var sz: Vector2i = _assets.new_game_setup_modal_size()
	_frame_panel = PanelContainer.new()
	_frame_panel.name = "NewGameSetupFrame"
	_frame_panel.custom_minimum_size = Vector2(float(sz.x), float(sz.y))
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	center.add_child(_frame_panel)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "SetupRootVBox"
	_root_vbox.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(_root_vbox)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "開局籌備 · 商號立冊", "自訂商號、開局母港、起步本金與民營商船座艦", true, false)
	plaque.close_requested.connect(_on_cancel_pressed)
	_root_vbox.add_child(plaque)
	var title_lbl: Label = plaque.get_title_label()
	if title_lbl != null:
		title_lbl.name = "SetupTitleLabel"
	var btn_hdr_close: Button = plaque.get_close_button()
	if btn_hdr_close != null:
		btn_hdr_close.name = "BtnSetupCloseTop"
		btn_hdr_close.tooltip_text = "返回主選單（Esc）"

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 1)
	_root_vbox.add_child(top_div)

	var cols := HBoxContainer.new()
	cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cols.add_theme_constant_override("separation", 18)
	_root_vbox.add_child(cols)

	# 左欄：商號名諱 ＋ 十八港開局母港與預覽（鎖定固定欄寬，切換 18 港 0 px 跳動）
	var left_col := VBoxContainer.new()
	left_col.name = "SetupLeftColumn"
	left_col.custom_minimum_size = Vector2(COL_LEFT_WIDTH, 0.0)
	left_col.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	left_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_col.clip_contents = true
	left_col.add_theme_constant_override("separation", 8)
	cols.add_child(left_col)

	_add_section_header(left_col, "本號商號名諱")
	var firm_row := HBoxContainer.new()
	firm_row.add_theme_constant_override("separation", 8)
	left_col.add_child(firm_row)

	_firm_edit = LineEdit.new()
	_firm_edit.name = "InputFirmName"
	_firm_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_firm_edit.custom_minimum_size = Vector2(0.0, 36.0)
	_firm_edit.max_length = int(_defaults.get("firm_name_max_chars", 16))
	_firm_edit.placeholder_text = "請輸入商號名諱"
	_firm_edit.add_theme_font_size_override("font_size", 14)
	firm_row.add_child(_firm_edit)

	var firm_hint := Label.new()
	firm_hint.text = "限 %d 字" % _firm_edit.max_length
	firm_hint.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	firm_hint.add_theme_font_size_override("font_size", 12)
	firm_hint.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(firm_hint)
	firm_row.add_child(firm_hint)

	_add_section_header(left_col, "開局母港（十八港任選）")

	var port_frame := UIPaperGridFrame.new()
	port_frame.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	port_frame.setup(_assets, _tb, [])
	left_col.add_child(port_frame)

	var port_scroll_h: float = float(PORT_VISIBLE_ROWS * PORT_ROW_H + (PORT_VISIBLE_ROWS - 1) * PORT_ROW_SEP)
	var port_scroll := ScrollContainer.new()
	port_scroll.custom_minimum_size = Vector2(0.0, port_scroll_h)
	port_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	port_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	port_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	port_frame.body_container().add_child(port_scroll)

	_port_list_box = VBoxContainer.new()
	_port_list_box.name = "PortSelectionList"
	_port_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_port_list_box.add_theme_constant_override("separation", PORT_ROW_SEP)
	_tb.wrap_scroll_content(port_scroll, _port_list_box, 14)

	for pv in _ports:
		var pd: Dictionary = pv as Dictionary
		var cid: String = String(pd["city_id"])
		var btn := Button.new()
		btn.name = "BtnPort_%s" % cid
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.custom_minimum_size = Vector2(0.0, float(PORT_ROW_H))
		btn.text = String(pd["name_zh"])
		btn.add_theme_font_size_override("font_size", 14)
		btn.clip_text = true
		btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		_tb.apply_numeric_font(btn)
		UIMotion.attach_button_feedback(btn)
		btn.pressed.connect(select_port.bind(cid))
		_port_list_box.add_child(btn)
		_port_buttons[cid] = btn

	var preview_card := PanelContainer.new()
	preview_card.name = "HomePortPreviewCard"
	preview_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	preview_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10))
	left_col.add_child(preview_card)

	var pv_vb := VBoxContainer.new()
	pv_vb.add_theme_constant_override("separation", 10)
	preview_card.add_child(pv_vb)

	var pv_top := HBoxContainer.new()
	pv_top.add_theme_constant_override("separation", 10)
	pv_vb.add_child(pv_top)

	var p_slot := PanelContainer.new()
	p_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	p_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4))
	pv_top.add_child(p_slot)

	_port_preview_icon = TextureRect.new()
	_port_preview_icon.custom_minimum_size = Vector2(PORT_ICON_SIZE, PORT_ICON_SIZE)
	_port_preview_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_port_preview_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_port_preview_icon.add_to_group("ui_decorative")
	p_slot.add_child(_port_preview_icon)

	var pv_hdr_col := VBoxContainer.new()
	pv_hdr_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pv_hdr_col.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pv_hdr_col.add_theme_constant_override("separation", 2)
	pv_top.add_child(pv_hdr_col)

	_port_preview_title = Label.new()
	_port_preview_title.add_theme_font_override("font", _tb.bold_font())
	_port_preview_title.add_theme_font_size_override("font_size", 18)
	_port_preview_title.add_theme_color_override("font_color", INK_DARK)
	pv_hdr_col.add_child(_port_preview_title)

	_port_circle_lbl = Label.new()
	_port_circle_lbl.name = "PortSpecCircleVal"
	_port_circle_lbl.add_theme_font_size_override("font_size", 12)
	_port_circle_lbl.add_theme_color_override("font_color", INK_SUB)
	pv_hdr_col.add_child(_port_circle_lbl)

	var pv_grid := GridContainer.new()
	pv_grid.name = "PortSpecGrid"
	pv_grid.columns = 2
	pv_grid.add_theme_constant_override("h_separation", 8)
	pv_grid.add_theme_constant_override("v_separation", 6)
	pv_vb.add_child(pv_grid)

	_port_preview_sub = _make_port_spec_value(pv_grid, "地方政權")
	_port_depth_lbl = _make_port_spec_value(pv_grid, "港口深淺")
	_port_depth_lbl.name = "PortSpecDepthVal"
	_port_tax_lbl = _make_port_spec_value(pv_grid, "開局基礎港稅")
	_port_tax_lbl.name = "PortSpecTaxVal"
	_port_preview_metrics = _make_port_spec_value(pv_grid, "開局人口")
	_port_preview_metrics.name = "HomePortPopLabel"

	var sp_tile := PanelContainer.new()
	sp_tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp_tile.custom_minimum_size = Vector2(0.0, 68.0)
	sp_tile.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8))
	pv_vb.add_child(sp_tile)
	var sp_vb := VBoxContainer.new()
	sp_vb.add_theme_constant_override("separation", 6)
	sp_tile.add_child(sp_vb)
	var sp_cap := Label.new()
	sp_cap.text = "特產物資（懸停圖示察看品名）"
	sp_cap.add_theme_font_size_override("font_size", 12)
	sp_cap.add_theme_color_override("font_color", INK_SUB)
	sp_vb.add_child(sp_cap)
	_port_specs_flow = HBoxContainer.new()
	_port_specs_flow.custom_minimum_size = Vector2(0.0, SPEC_ICON_SIZE + 10.0)
	_port_specs_flow.add_theme_constant_override("separation", 8)
	sp_vb.add_child(_port_specs_flow)

	var wh_note := Label.new()
	wh_note.text = "註：開局將於選定母港免費設立本號初始商棧"
	wh_note.custom_minimum_size = Vector2(0.0, 20.0)
	wh_note.add_theme_font_size_override("font_size", 12)
	wh_note.add_theme_color_override("font_color", INK_PROFIT)
	pv_vb.add_child(wh_note)

	# 右欄：起步預設、起始本金、純商船三選一、深船淺港警示、世局種子
	var right_col := VBoxContainer.new()
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_theme_constant_override("separation", 7)
	cols.add_child(right_col)

	_add_section_header(right_col, "起步規模與初始座艦（僅限民營商船）")

	var preset_hb := HBoxContainer.new()
	preset_hb.name = "StartingPresetsRow"
	preset_hb.add_theme_constant_override("separation", 8)
	right_col.add_child(preset_hb)

	for pr_v in _presets:
		var pr: Dictionary = pr_v as Dictionary
		var pid: String = String(pr["id"])
		var st_id: String = String(pr["ship_type_id"])
		var s_short: String = String((_ships_by_id.get(st_id, {}) as Dictionary).get("name_zh", st_id)).split("（")[0]
		var btn_p := Button.new()
		btn_p.name = "BtnPreset_%s" % pid
		btn_p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_p.custom_minimum_size = Vector2(0.0, 42.0)
		btn_p.text = "%s\n%s兩　%s" % [
			String(pr["name_zh"]),
			GameSession._insert_commas(String(pr["starting_silver"])),
			s_short,
		]
		btn_p.add_theme_font_size_override("font_size", 14)
		_tb.apply_numeric_font(btn_p)
		UIMotion.attach_button_feedback(btn_p)
		btn_p.pressed.connect(apply_preset.bind(pid))
		preset_hb.add_child(btn_p)
		_preset_buttons[pid] = btn_p

	var silver_row := HBoxContainer.new()
	silver_row.add_theme_constant_override("separation", 8)
	right_col.add_child(silver_row)

	var s_lbl := Label.new()
	s_lbl.text = "起始庫銀（兩）"
	s_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	s_lbl.add_theme_font_override("font", _tb.bold_font())
	s_lbl.add_theme_font_size_override("font_size", 14)
	s_lbl.add_theme_color_override("font_color", INK_DARK)
	silver_row.add_child(s_lbl)

	var step_str: String = String(_defaults.get("starting_silver_step", "5000"))
	var btn_minus := Button.new()
	btn_minus.name = "BtnSilverMinus"
	btn_minus.text = "-%s" % GameSession._insert_commas(step_str)
	btn_minus.custom_minimum_size = Vector2(STEP_BTN_W, STEP_BTN_H)
	btn_minus.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(btn_minus)
	_tb.style_secondary_button(btn_minus, [8, 4], "regular")
	UIMotion.attach_button_feedback(btn_minus)
	btn_minus.pressed.connect(_adjust_starting_silver.bind(-1))
	silver_row.add_child(btn_minus)

	_silver_edit = LineEdit.new()
	_silver_edit.name = "InputStartingSilver"
	_silver_edit.custom_minimum_size = Vector2(140.0, 34.0)
	_silver_edit.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_silver_edit.add_theme_font_size_override("font_size", 14)
	_tb.apply_bold_numeric_font(_silver_edit)
	_silver_edit.text_changed.connect(func(_t: String) -> void: _sync_preset_highlight_from_inputs())
	silver_row.add_child(_silver_edit)

	var btn_plus := Button.new()
	btn_plus.name = "BtnSilverPlus"
	btn_plus.text = "+%s" % GameSession._insert_commas(step_str)
	btn_plus.custom_minimum_size = Vector2(STEP_BTN_W, STEP_BTN_H)
	btn_plus.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(btn_plus)
	_tb.style_secondary_button(btn_plus, [8, 4], "regular")
	UIMotion.attach_button_feedback(btn_plus)
	btn_plus.pressed.connect(_adjust_starting_silver.bind(1))
	silver_row.add_child(btn_plus)

	_silver_range_lbl = Label.new()
	_silver_range_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_silver_range_lbl.add_theme_font_size_override("font_size", 12)
	_silver_range_lbl.add_theme_color_override("font_color", INK_SUB)
	_silver_range_lbl.text = "範圍 %s ~ %s 兩" % [
		GameSession._insert_commas(String(_defaults.get("starting_silver_min", "10000"))),
		GameSession._insert_commas(String(_defaults.get("starting_silver_max", "200000"))),
	]
	_tb.apply_numeric_font(_silver_range_lbl)
	silver_row.add_child(_silver_range_lbl)

	var ship_hdr_lbl := Label.new()
	ship_hdr_lbl.text = "初始座艦（僅限民營商船，排除重型武裝戰艦）"
	ship_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	ship_hdr_lbl.add_theme_font_size_override("font_size", 13)
	ship_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	right_col.add_child(ship_hdr_lbl)

	_ship_cards_box = HBoxContainer.new()
	_ship_cards_box.name = "ShipCardsRow"
	_ship_cards_box.add_theme_constant_override("separation", 10)
	right_col.add_child(_ship_cards_box)

	for sv in _ships:
		var sd: Dictionary = sv as Dictionary
		var st_id: String = String(sd["ship_type_id"])
		var card := PanelContainer.new()
		card.name = "ShipCard_%s" % st_id
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 10))
		_ship_cards_box.add_child(card)
		_ship_card_panels[st_id] = card

		var cvb := VBoxContainer.new()
		cvb.add_theme_constant_override("separation", 8)
		card.add_child(cvb)

		var top_hb := HBoxContainer.new()
		top_hb.add_theme_constant_override("separation", 8)
		cvb.add_child(top_hb)

		var s_slot := PanelContainer.new()
		s_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		s_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4))
		top_hb.add_child(s_slot)

		var s_tex := TextureRect.new()
		s_tex.texture = _assets.get_ship_texture(st_id)
		s_tex.custom_minimum_size = Vector2(SHIP_ICON_SIZE, SHIP_ICON_SIZE)
		s_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		s_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		s_tex.add_to_group("ui_decorative")
		s_slot.add_child(s_tex)

		var name_row := HBoxContainer.new()
		name_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_row.add_theme_constant_override("separation", 6)
		top_hb.add_child(name_row)

		var short_nm: String = String(sd["name_zh"]).split("（")[0]
		var s_name_lbl := Label.new()
		s_name_lbl.text = short_nm
		s_name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		s_name_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		s_name_lbl.add_theme_font_override("font", _tb.bold_font())
		s_name_lbl.add_theme_font_size_override("font_size", 16)
		s_name_lbl.add_theme_color_override("font_color", INK_DARK)
		name_row.add_child(s_name_lbl)

		var is_deep: bool = String(sd["draft_class"]) == "deep"
		var d_seal := UISealBadge.new()
		d_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		d_seal.setup(_assets, _tb, "深水" if is_deep else "淺水", 34)
		name_row.add_child(d_seal)

		var stat_grid := GridContainer.new()
		stat_grid.columns = 2
		stat_grid.add_theme_constant_override("h_separation", 6)
		stat_grid.add_theme_constant_override("v_separation", 4)
		cvb.add_child(stat_grid)
		_add_stat_tile(stat_grid, "艙容", "%s 格" % String(sd["cargo_capacity_text"]))
		_add_stat_tile(stat_grid, "水手", "%d 人" % int(sd["standard_crew"]))
		_add_stat_tile(stat_grid, "日航程", "%s 格/日" % String(sd["speed_per_day_text"]))
		_add_stat_tile(stat_grid, "火砲", "%d 門" % int(sd.get("cannons", 0)))

		var pick_btn := Button.new()
		pick_btn.name = "BtnShip_%s" % st_id
		pick_btn.text = "選用%s" % short_nm
		pick_btn.custom_minimum_size = Vector2(0.0, 34.0)
		pick_btn.add_theme_font_size_override("font_size", 14)
		UIMotion.attach_button_feedback(pick_btn)
		pick_btn.pressed.connect(select_ship.bind(st_id))
		cvb.add_child(pick_btn)
		_ship_buttons[st_id] = pick_btn

	# 深船配淺港即時暗朱紅駁船警示牌（固定預留高度，切換港口／船型 0 px 跳動）
	_shallow_warning_panel = PanelContainer.new()
	_shallow_warning_panel.name = "ShallowPortWarningBanner"
	_shallow_warning_panel.custom_minimum_size = Vector2(0.0, 48.0)
	_shallow_warning_panel.visible = true
	_shallow_warning_panel.modulate.a = 0.0
	_shallow_warning_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, Color(1.0, 0.94, 0.91, 1.0)))
	right_col.add_child(_shallow_warning_panel)

	var warn_hb := HBoxContainer.new()
	warn_hb.add_theme_constant_override("separation", 8)
	_shallow_warning_panel.add_child(warn_hb)
	var warn_seal := UISealBadge.new()
	warn_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	warn_seal.setup(_assets, _tb, "駁船", 32)
	warn_hb.add_child(warn_seal)

	_shallow_warning_lbl = Label.new()
	_shallow_warning_lbl.name = "ShallowWarningText"
	_shallow_warning_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_shallow_warning_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_shallow_warning_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_shallow_warning_lbl.add_theme_font_override("font", _tb.bold_font())
	_shallow_warning_lbl.add_theme_font_size_override("font_size", 13)
	_shallow_warning_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_shallow_warning_lbl)
	warn_hb.add_child(_shallow_warning_lbl)

	_add_section_header(right_col, "天下世局種子")
	var seed_row := HBoxContainer.new()
	seed_row.add_theme_constant_override("separation", 8)
	right_col.add_child(seed_row)

	var seed_lbl := Label.new()
	seed_lbl.text = "世局種子"
	seed_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	seed_lbl.add_theme_font_override("font", _tb.bold_font())
	seed_lbl.add_theme_font_size_override("font_size", 14)
	seed_lbl.add_theme_color_override("font_color", INK_DARK)
	seed_row.add_child(seed_lbl)

	_seed_edit = LineEdit.new()
	_seed_edit.name = "InputWorldSeed"
	_seed_edit.custom_minimum_size = Vector2(196.0, 34.0)
	_seed_edit.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_seed_edit.select_all_on_focus = true
	_seed_edit.add_theme_font_size_override("font_size", 14)
	_tb.apply_bold_numeric_font(_seed_edit)
	seed_row.add_child(_seed_edit)

	var btn_roll := Button.new()
	btn_roll.name = "BtnRollSeed"
	btn_roll.text = "隨機重骰"
	btn_roll.custom_minimum_size = Vector2(104.0, 34.0)
	btn_roll.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_roll, [10, 4], "regular")
	UIMotion.attach_button_feedback(btn_roll)
	btn_roll.pressed.connect(roll_random_seed)
	seed_row.add_child(btn_roll)

	_seed_range_lbl = Label.new()
	_seed_range_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_seed_range_lbl.add_theme_font_size_override("font_size", 12)
	_seed_range_lbl.add_theme_color_override("font_color", INK_SUB)
	_seed_range_lbl.text = "範圍 %d ~ %d" % [int(_defaults.get("seed_min", 1)), int(_defaults.get("seed_max", 2147483647))]
	_tb.apply_numeric_font(_seed_range_lbl)
	seed_row.add_child(_seed_range_lbl)

	var rival_hdr := _add_section_header_return(right_col, "同行競爭格局")
	rival_hdr.tooltip_text = "設定本局除十三支官督民生小漕船外之傳奇商號人數、起步家底與商戰風氣"

	var rival_card := PanelContainer.new()
	rival_card.name = "RivalSetupCard"
	rival_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8))
	right_col.add_child(rival_card)

	var rival_vb := VBoxContainer.new()
	rival_vb.add_theme_constant_override("separation", 6)
	rival_card.add_child(rival_vb)

	# Row 1: 同行字號 (4 / 6 / 8 / 12)
	var rc_row := HBoxContainer.new()
	rc_row.name = "RivalCountRow"
	rc_row.add_theme_constant_override("separation", 6)
	rival_vb.add_child(rc_row)
	var rc_lbl := Label.new()
	rc_lbl.text = "同行字號"
	rc_lbl.custom_minimum_size = Vector2(72.0, 0.0)
	rc_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	rc_lbl.add_theme_font_override("font", _tb.bold_font())
	rc_lbl.add_theme_font_size_override("font_size", 14)
	rc_lbl.add_theme_color_override("font_color", INK_DARK)
	rc_row.add_child(rc_lbl)
	var count_opts_raw: Array = _defaults.get("rival_count_options", [4, 6, 8, 12]) as Array
	var count_labels: Dictionary = {
		4: "四家（拓荒）",
		6: "六家",
		8: "八家（標準）",
		12: "十二家（爭霸）",
	}
	var count_tips: Dictionary = {
		4: "四家傳奇商號均衡分佈於四大流派，海路空間寬裕",
		6: "六家傳奇商號競逐主要航線",
		8: "八家傳奇商號齊聚（標準推薦），四大流派各兩家",
		12: "十二家傳奇商號盡數登場，爭霸東亞南洋五大商圈",
	}
	for cv in count_opts_raw:
		var c_int: int = int(cv)
		var b_rc := Button.new()
		b_rc.name = "BtnRivalCount_%d" % c_int
		b_rc.text = String(count_labels.get(c_int, "%d家" % c_int))
		b_rc.tooltip_text = String(count_tips.get(c_int, ""))
		b_rc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_rc.custom_minimum_size = Vector2(0.0, 31.0)
		b_rc.add_theme_font_size_override("font_size", 14)
		UIMotion.attach_button_feedback(b_rc)
		b_rc.pressed.connect(select_rival_count.bind(c_int))
		rc_row.add_child(b_rc)
		_rival_count_buttons[c_int] = b_rc

	# Row 2: 同行家底 (humble / steady / wealthy)
	var rp_row := HBoxContainer.new()
	rp_row.name = "RivalPresetRow"
	rp_row.add_theme_constant_override("separation", 6)
	rival_vb.add_child(rp_row)
	var rp_lbl := Label.new()
	rp_lbl.text = "同行家底"
	rp_lbl.custom_minimum_size = Vector2(72.0, 0.0)
	rp_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	rp_lbl.add_theme_font_override("font", _tb.bold_font())
	rp_lbl.add_theme_font_size_override("font_size", 14)
	rp_lbl.add_theme_color_override("font_color", INK_DARK)
	rp_row.add_child(rp_lbl)
	var rp_specs: Array = [
		{"id": "humble", "label": "白手起家", "tip": "同行自 20,000.00 兩與鳥船起步，與本號公平起跑"},
		{"id": "steady", "label": "穩健開局", "tip": "同行自 50,000.00 兩與福船起步，節奏穩健"},
		{"id": "wealthy", "label": "殷實世家", "tip": "同行自 100,000.00 兩與沙船起步，競爭更為激烈"},
	]
	for rps_v in rp_specs:
		var rps: Dictionary = rps_v as Dictionary
		var rpid: String = String(rps["id"])
		var b_rp := Button.new()
		b_rp.name = "BtnRivalPreset_%s" % rpid
		b_rp.text = String(rps["label"])
		b_rp.tooltip_text = String(rps["tip"])
		b_rp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_rp.custom_minimum_size = Vector2(0.0, 31.0)
		b_rp.add_theme_font_size_override("font_size", 14)
		UIMotion.attach_button_feedback(b_rp)
		b_rp.pressed.connect(select_rival_starting_preset.bind(rpid))
		rp_row.add_child(b_rp)
		_rival_preset_buttons[rpid] = b_rp

	# Row 3: 商戰風氣 (gentle / standard / cutthroat)
	var ra_row := HBoxContainer.new()
	ra_row.name = "RivalAggressionRow"
	ra_row.add_theme_constant_override("separation", 6)
	rival_vb.add_child(ra_row)
	var ra_lbl := Label.new()
	ra_lbl.text = "商戰風氣"
	ra_lbl.custom_minimum_size = Vector2(72.0, 0.0)
	ra_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ra_lbl.add_theme_font_override("font", _tb.bold_font())
	ra_lbl.add_theme_font_size_override("font_size", 14)
	ra_lbl.add_theme_color_override("font_color", INK_DARK)
	ra_row.add_child(ra_lbl)
	var ra_specs: Array = [
		{"id": "gentle", "label": "謙和", "tip": "同行擴船較緩，適合從容經營"},
		{"id": "standard", "label": "常態", "tip": "同行依盈餘循序擴編，節奏均衡"},
		{"id": "cutthroat", "label": "梟雄", "tip": "同行積極造船搶線，考驗運籌手腕"},
	]
	for ras_v in ra_specs:
		var ras: Dictionary = ras_v as Dictionary
		var raid: String = String(ras["id"])
		var b_ra := Button.new()
		b_ra.name = "BtnRivalAgg_%s" % raid
		b_ra.text = String(ras["label"])
		b_ra.tooltip_text = String(ras["tip"])
		b_ra.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_ra.custom_minimum_size = Vector2(0.0, 31.0)
		b_ra.add_theme_font_size_override("font_size", 14)
		UIMotion.attach_button_feedback(b_ra)
		b_ra.pressed.connect(select_rival_aggression.bind(raid))
		ra_row.add_child(b_ra)
		_rival_agg_buttons[raid] = b_ra

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_child(spacer)

	_error_lbl = Label.new()
	_error_lbl.name = "SetupErrorLabel"
	_error_lbl.custom_minimum_size = Vector2(0.0, 22.0)
	_error_lbl.visible = true
	_error_lbl.text = ""
	_error_lbl.add_theme_font_override("font", _tb.bold_font())
	_error_lbl.add_theme_font_size_override("font_size", 14)
	_error_lbl.add_theme_color_override("font_color", INK_LOSS)
	_root_vbox.add_child(_error_lbl)

	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 8, 2)
	_root_vbox.add_child(bot_div)

	var footer := HBoxContainer.new()
	footer.alignment = BoxContainer.ALIGNMENT_END
	footer.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(footer)

	var btn_cancel := Button.new()
	btn_cancel.name = "BtnSetupCancel"
	btn_cancel.text = "返回主選單"
	btn_cancel.custom_minimum_size = Vector2(FOOTER_BTN_W, FOOTER_BTN_H)
	btn_cancel.add_theme_font_size_override("font_size", 15)
	_tb.style_secondary_button(btn_cancel, [14, 6], "regular")
	UIMotion.attach_button_feedback(btn_cancel)
	btn_cancel.pressed.connect(_on_cancel_pressed)
	footer.add_child(btn_cancel)

	var btn_launch := Button.new()
	btn_launch.name = "BtnSetupLaunch"
	btn_launch.text = "啟航開局"
	btn_launch.custom_minimum_size = Vector2(FOOTER_BTN_W, FOOTER_BTN_H)
	btn_launch.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(btn_launch, [14, 6], "regular")
	UIMotion.attach_button_feedback(btn_launch)
	btn_launch.pressed.connect(func() -> void: submit_launch())
	footer.add_child(btn_launch)


func _add_stat_tile(parent: Node, cap_txt: String, val_txt: String) -> PanelContainer:
	var tile := PanelContainer.new()
	tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tile.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 5))
	parent.add_child(tile)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	tile.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = val_txt
	val.clip_text = true
	val.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return tile


func _make_port_spec_value(parent: Node, cap_txt: String) -> Label:
	var tile := PanelContainer.new()
	tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tile.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 6))
	parent.add_child(tile)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	tile.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = "—"
	val.clip_text = true
	val.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _reset_to_defaults() -> void:
	_clear_error()
	_npc_name_seed_override = 0
	_firm_edit.text = String(_defaults.get("player_display_name", "大明海商"))
	_seed_edit.text = str(int(_defaults.get("default_seed", 42)))
	var def_port: String = String(_defaults.get("home_port_id", "hongkong"))
	if not _ports_by_id.has(def_port) and not _ports.is_empty():
		def_port = String((_ports[0] as Dictionary)["city_id"])
	_selected_port_id = def_port
	_selected_rival_count = int(_defaults.get("default_rival_count", 8))
	if not _rival_count_buttons.has(_selected_rival_count):
		_selected_rival_count = 8
	_selected_rival_preset_id = String(_defaults.get("default_rival_starting_preset_id", "humble"))
	if not _rival_preset_buttons.has(_selected_rival_preset_id):
		_selected_rival_preset_id = "humble"
	_selected_rival_aggression = String(_defaults.get("default_rival_aggression", "standard"))
	if not _rival_agg_buttons.has(_selected_rival_aggression):
		_selected_rival_aggression = "standard"
	apply_preset("steady")


func open_modal(reset_defaults: bool = true) -> void:
	if reset_defaults:
		_reset_to_defaults()
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		cancelled.emit()
	)


func _on_cancel_pressed() -> void:
	close_modal()


func set_firm_name(name_s: String) -> void:
	if _firm_edit != null:
		_firm_edit.text = name_s


func set_starting_silver(silver_str: String) -> void:
	if _silver_edit != null:
		_silver_edit.text = silver_str.strip_edges()
	_sync_preset_highlight_from_inputs()


func set_seed_value(seed_val: int) -> void:
	if _seed_edit != null:
		_seed_edit.text = str(seed_val)


func set_npc_name_seed(seed_val: int) -> void:
	_npc_name_seed_override = maxi(0, seed_val)


func roll_random_seed() -> int:
	var min_s: int = int(_defaults.get("seed_min", 1))
	var max_s: int = int(_defaults.get("seed_max", 2147483647))
	var rolled: int = _rng.randi_range(min_s, mini(max_s, 9999999))
	set_seed_value(rolled)
	return rolled


func _parse_int_strict(txt: String) -> Array:
	var s: String = txt.strip_edges().replace(",", "")
	if s.is_empty() or not s.is_valid_int():
		return [false, 0]
	return [true, int(s)]


func _adjust_starting_silver(dir_sign: int) -> void:
	var cur_r: Array = _parse_int_strict(_silver_edit.text)
	var def_val: int = int(String(_defaults.get("starting_silver", "50000")))
	var cur_v: int = int(cur_r[1]) if bool(cur_r[0]) else def_val
	var step_v: int = maxi(1, int(String(_defaults.get("starting_silver_step", "5000"))))
	var min_v: int = int(String(_defaults.get("starting_silver_min", "10000")))
	var max_v: int = int(String(_defaults.get("starting_silver_max", "200000")))
	var next_v: int = clampi(cur_v + dir_sign * step_v, min_v, max_v)
	set_starting_silver(str(next_v))


func apply_preset(preset_id: String) -> void:
	_active_preset_id = preset_id
	var chosen: Dictionary = {}
	for pr_v in _presets:
		var pr: Dictionary = pr_v as Dictionary
		if String(pr["id"]) == preset_id:
			chosen = pr
			break
	if chosen.is_empty() and not _presets.is_empty():
		chosen = _presets[0] as Dictionary
		_active_preset_id = String(chosen.get("id", ""))
	if not chosen.is_empty():
		if _silver_edit != null:
			_silver_edit.text = String(chosen.get("starting_silver", "50000"))
		var st_id: String = String(chosen.get("ship_type_id", "fuchuan"))
		if _ships_by_id.has(st_id):
			_selected_ship_id = st_id
	_refresh_selections()


func select_port(city_id: String) -> void:
	if _ports_by_id.has(city_id):
		_selected_port_id = city_id
		_refresh_selections()


func select_ship(ship_type_id: String) -> void:
	if _ships_by_id.has(ship_type_id):
		_selected_ship_id = ship_type_id
		_sync_preset_highlight_from_inputs()
		_refresh_selections()


func select_rival_count(count_val: int) -> void:
	if _rival_count_buttons.has(count_val):
		_selected_rival_count = count_val
		_refresh_selections()


func select_rival_starting_preset(preset_id: String) -> void:
	if _rival_preset_buttons.has(preset_id):
		_selected_rival_preset_id = preset_id
		_refresh_selections()


func select_rival_aggression(agg_id: String) -> void:
	if _rival_agg_buttons.has(agg_id):
		_selected_rival_aggression = agg_id
		_refresh_selections()


func _sync_preset_highlight_from_inputs() -> void:
	_active_preset_id = ""
	var cur_s: String = _silver_edit.text.strip_edges().replace(",", "") if _silver_edit != null else ""
	for pr_v in _presets:
		var pr: Dictionary = pr_v as Dictionary
		if String(pr.get("starting_silver", "")) == cur_s and String(pr.get("ship_type_id", "")) == _selected_ship_id:
			_active_preset_id = String(pr.get("id", ""))
			break
	for pid_v in _preset_buttons:
		var pid: String = String(pid_v)
		var b: Button = _preset_buttons[pid_v] as Button
		if pid == _active_preset_id:
			_tb.style_primary_button(b, [8, 4], "regular")
		else:
			_tb.style_secondary_button(b, [8, 4], "regular")
		UIMotion.sync_button_state(b)


func _refresh_selections() -> void:
	for cid_v in _port_buttons:
		var cid: String = String(cid_v)
		var b: Button = _port_buttons[cid_v] as Button
		if cid == _selected_port_id:
			_tb.style_primary_button(b, [10, 4], "compact")
		else:
			_tb.style_secondary_button(b, [10, 4], "compact")
		UIMotion.sync_button_state(b)

	for pid_v in _preset_buttons:
		var pid: String = String(pid_v)
		var pb: Button = _preset_buttons[pid_v] as Button
		if pid == _active_preset_id:
			_tb.style_primary_button(pb, [8, 4], "regular")
		else:
			_tb.style_secondary_button(pb, [8, 4], "regular")
		UIMotion.sync_button_state(pb)

	for st_v in _ship_buttons:
		var st_id: String = String(st_v)
		var sb: Button = _ship_buttons[st_v] as Button
		var card: PanelContainer = _ship_card_panels[st_v] as PanelContainer
		var picked: bool = (st_id == _selected_ship_id)
		var tint: Color = Color(1.0, 0.96, 0.88, 1.0) if picked else Color(1.0, 1.0, 1.0, 1.0)
		card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 10, tint))
		if picked:
			_tb.style_primary_button(sb, [8, 4], "regular")
			sb.text = "已選定"
		else:
			_tb.style_secondary_button(sb, [8, 4], "regular")
			var short_nm: String = String((_ships_by_id.get(st_id, {}) as Dictionary).get("name_zh", st_id)).split("（")[0]
			sb.text = "選用%s" % short_nm
		UIMotion.sync_button_state(sb)

	for rcv in _rival_count_buttons:
		var b_rc: Button = _rival_count_buttons[rcv] as Button
		if int(rcv) == _selected_rival_count:
			_tb.style_primary_button(b_rc, [6, 3], "compact")
		else:
			_tb.style_secondary_button(b_rc, [6, 3], "compact")
		UIMotion.sync_button_state(b_rc)

	for rpv in _rival_preset_buttons:
		var b_rp: Button = _rival_preset_buttons[rpv] as Button
		if String(rpv) == _selected_rival_preset_id:
			_tb.style_primary_button(b_rp, [6, 3], "compact")
		else:
			_tb.style_secondary_button(b_rp, [6, 3], "compact")
		UIMotion.sync_button_state(b_rp)

	for rav in _rival_agg_buttons:
		var b_ra: Button = _rival_agg_buttons[rav] as Button
		if String(rav) == _selected_rival_aggression:
			_tb.style_primary_button(b_ra, [6, 3], "compact")
		else:
			_tb.style_secondary_button(b_ra, [6, 3], "compact")
		UIMotion.sync_button_state(b_ra)

	_refresh_port_preview()
	_refresh_shallow_warning()


func _refresh_port_preview() -> void:
	var pd: Dictionary = _ports_by_id.get(_selected_port_id, {}) as Dictionary
	if pd.is_empty():
		return
	var tier: int = int(pd.get("initial_tier", 1))
	_port_preview_icon.texture = _assets.get_port_texture(tier)
	var local_polity: String = String(pd.get("local_polity_label", pd.get("gov_name_zh", "")))
	_port_preview_title.text = String(pd["name_zh"])
	if _port_circle_lbl != null:
		_port_circle_lbl.text = String(pd.get("trade_circle_name_zh", ""))
	_port_preview_metrics.text = "%s 人" % GameSession._insert_commas(str(int(pd["initial_population"])))
	if _port_preview_sub != null:
		_port_preview_sub.text = local_polity
	if _port_depth_lbl != null:
		_port_depth_lbl.text = String(pd["harbor_depth_zh"])
	if _port_tax_lbl != null:
		var raw_tax_txt: String = String(pd["trade_tax_pct_text"])
		_port_tax_lbl.text = raw_tax_txt
		var home_tax_tip: String = "開局母港預設享一階商引八折優惠，首日實質交易港稅為 1.6%"
		if raw_tax_txt != "2%":
			home_tax_tip = "開局基礎港稅 %s；開局母港預設享一階商引八折優惠" % raw_tax_txt
		_port_tax_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		_port_tax_lbl.tooltip_text = home_tax_tip
		if _port_tax_lbl.get_parent() != null and _port_tax_lbl.get_parent().get_parent() is Control:
			(_port_tax_lbl.get_parent().get_parent() as Control).tooltip_text = home_tax_tip

	for idx in range(_port_specs_flow.get_child_count() - 1, -1, -1):
		var ch: Node = _port_specs_flow.get_child(idx)
		_port_specs_flow.remove_child(ch)
		ch.queue_free()

	var specs: Array = pd.get("specialty_goods", []) as Array
	if specs.is_empty():
		var none_lbl := Label.new()
		none_lbl.text = "無特定特產"
		none_lbl.add_theme_font_size_override("font_size", 12)
		none_lbl.add_theme_color_override("font_color", INK_SUB)
		_port_specs_flow.add_child(none_lbl)
	else:
		for sg_v in specs:
			var sg: Dictionary = sg_v as Dictionary
			var sp_name: String = String(sg["name_zh"])
			var slot := PanelContainer.new()
			slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			slot.tooltip_text = "本港特產：%s" % sp_name
			slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(5, 5))
			var gtex := TextureRect.new()
			gtex.texture = _assets.get_good_texture(String(sg["good_id"]))
			gtex.custom_minimum_size = Vector2(SPEC_ICON_SIZE, SPEC_ICON_SIZE)
			gtex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			gtex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			gtex.mouse_filter = Control.MOUSE_FILTER_IGNORE
			gtex.add_to_group("ui_decorative")
			slot.add_child(gtex)
			_port_specs_flow.add_child(slot)


func _refresh_shallow_warning() -> void:
	var pd: Dictionary = _ports_by_id.get(_selected_port_id, {}) as Dictionary
	var sd: Dictionary = _ships_by_id.get(_selected_ship_id, {}) as Dictionary
	var show_warn: bool = String(sd.get("draft_class", "")) == "deep" and String(pd.get("harbor_depth", "")) == "shallow"
	_shallow_warning_active = show_warn
	_shallow_warning_panel.visible = true
	_shallow_warning_panel.modulate.a = 1.0 if show_warn else 0.0
	if show_warn:
		var ship_short: String = String(sd.get("name_zh", _selected_ship_id)).split("（")[0]
		_shallow_warning_lbl.text = "注意：%s屬深吃水大船，進出淺水母港每次須額外停泊 %d 小時並繳納淺港駁船費（%s 兩/艙格）" % [
			ship_short,
			_lighterage_extra_ticks,
			_lighterage_fee_text,
		]
	else:
		_shallow_warning_lbl.text = ""


func _set_error(msg: String) -> void:
	if _error_lbl != null:
		_error_lbl.text = msg
		_error_lbl.visible = true


func _clear_error() -> void:
	_set_error("")


func get_ship_buttons() -> Dictionary:
	return _ship_buttons


func get_port_buttons() -> Dictionary:
	return _port_buttons


func is_shallow_warning_visible() -> bool:
	return _shallow_warning_active


func shallow_warning_text() -> String:
	return _shallow_warning_lbl.text if _shallow_warning_lbl != null else ""


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_rival_count_buttons() -> Dictionary:
	return _rival_count_buttons


func get_rival_preset_buttons() -> Dictionary:
	return _rival_preset_buttons


func get_rival_aggression_buttons() -> Dictionary:
	return _rival_agg_buttons


func get_current_config() -> Dictionary:
	var s_res: Array = _parse_int_strict(_silver_edit.text if _silver_edit != null else "")
	var seed_res: Array = _parse_int_strict(_seed_edit.text if _seed_edit != null else "")
	var firm: String = _firm_edit.text.strip_edges() if _firm_edit != null else ""
	return {
		"firm_name": firm,
		"home_port_id": _selected_port_id,
		"ship_type_id": _selected_ship_id,
		"starting_cash": str(int(s_res[1])) if bool(s_res[0]) else (_silver_edit.text.strip_edges() if _silver_edit != null else ""),
		"seed": int(seed_res[1]) if bool(seed_res[0]) else -1,
		"rival_count": _selected_rival_count,
		"rival_starting_preset_id": _selected_rival_preset_id,
		"rival_aggression": _selected_rival_aggression,
	}


func submit_launch() -> Dictionary:
	_clear_error()
	var firm: String = _firm_edit.text.strip_edges() if _firm_edit != null else ""
	if firm.is_empty():
		_set_error("商號名諱不可空白，請輸入貴號名稱。")
		return {"ok": false, "error": _error_lbl.text}

	var s_res: Array = _parse_int_strict(_silver_edit.text if _silver_edit != null else "")
	if not bool(s_res[0]):
		_set_error("起始庫銀須為有效正整數。")
		return {"ok": false, "error": _error_lbl.text}
	var silver_i: int = int(s_res[1])
	var min_s: int = int(String(_defaults.get("starting_silver_min", "10000")))
	var max_s: int = int(String(_defaults.get("starting_silver_max", "200000")))
	if silver_i < min_s or silver_i > max_s:
		_set_error("起始庫銀須介於 %s 與 %s 兩之間。" % [
			GameSession._insert_commas(str(min_s)),
			GameSession._insert_commas(str(max_s)),
		])
		return {"ok": false, "error": _error_lbl.text}

	var seed_res: Array = _parse_int_strict(_seed_edit.text if _seed_edit != null else "")
	if not bool(seed_res[0]):
		_set_error("天下世局種子須為有效整數。")
		return {"ok": false, "error": _error_lbl.text}
	var seed_i: int = int(seed_res[1])
	var min_seed: int = int(_defaults.get("seed_min", 1))
	var max_seed: int = int(_defaults.get("seed_max", 2147483647))
	if seed_i < min_seed or seed_i > max_seed:
		_set_error("世局種子須介於 %d 與 %d 之間。" % [min_seed, max_seed])
		return {"ok": false, "error": _error_lbl.text}

	var npc_seed_val: int = _npc_name_seed_override if _npc_name_seed_override > 0 else _rng.randi_range(min_seed, max_seed)
	var overrides: Dictionary = {
		"firm_name": firm,
		"home_port_id": _selected_port_id,
		"ship_type_id": _selected_ship_id,
		"starting_cash": str(silver_i),
		"enforce_setup_bounds": true,
		"npc_name_seed": npc_seed_val,
		"rival_count": _selected_rival_count,
		"rival_starting_preset_id": _selected_rival_preset_id,
		"rival_aggression": _selected_rival_aggression,
	}
	launch_requested.emit(seed_i, overrides)
	return {"ok": true, "seed": seed_i, "overrides": overrides}
