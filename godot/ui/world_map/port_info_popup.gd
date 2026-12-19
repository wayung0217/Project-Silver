extends PanelContainer
## M6 v7.2 大海圖左上角「港口資訊浮窗」（x=18, y=80, w=316）：
## 左鍵單擊港口即展開，採深烏木金邊壓頂橫匾＋無縫宣紙烏絲欄排版，提供港名、深淺水、政權管轄、貿易稅率、總人口、急單明細與駐港船隊捷徑；
## 點選底部全寬「進入城內」按鈕切換進入城內景模式；點選駐港我方船隊標籤聯動右側 FleetSidebar 選中該隊。

signal enter_city_requested(port_id: String)
signal open_warehouse_requested(port_id: String)
signal open_shipyard_requested(port_id: String)
signal open_yamen_requested(port_id: String)
signal fleet_selected_requested(fleet_id: String)
signal popup_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const POPUP_PAD_PX: int = 18
const ACTION_BTN_HEIGHT: float = 34.0
const ENTER_BTN_HEIGHT: float = 38.0
const FLEET_BTN_HEIGHT: float = 30.0

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _port_id: String = ""

var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _depth_tag_lbl: Label = null
var _btn_open_warehouse: Button = null
var _btn_open_shipyard: Button = null
var _btn_open_yamen: Button = null
var _btn_enter_city: Button = null
var _btn_close: Button = null
var _gov_lbl: Label = null
var _depth_lbl: Label = null
var _tax_lbl: Label = null
var _pop_lbl: Label = null
var _urgent_status_lbl: Label = null
var _urgent_section: VBoxContainer = null
var _urgent_rows_box: VBoxContainer = null
var _fleets_box: VBoxContainer = null
var _card_sb: StyleBoxTexture = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _make_popup_frame_style() -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _assets.get_parchment_popup_texture()
	sb.texture_margin_left = 16.0
	sb.texture_margin_top = 16.0
	sb.texture_margin_right = 16.0
	sb.texture_margin_bottom = 16.0
	sb.content_margin_left = float(POPUP_PAD_PX)
	sb.content_margin_top = float(POPUP_PAD_PX)
	sb.content_margin_right = float(POPUP_PAD_PX)
	sb.content_margin_bottom = float(POPUP_PAD_PX)
	return sb


func _make_stat_card_style() -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _assets.get_recessed_parchment_slot_texture()
	sb.texture_margin_left = 8.0
	sb.texture_margin_top = 8.0
	sb.texture_margin_right = 8.0
	sb.texture_margin_bottom = 8.0
	sb.content_margin_left = 8.0
	sb.content_margin_top = 6.0
	sb.content_margin_right = 8.0
	sb.content_margin_bottom = 6.0
	return sb


func _build_ui() -> void:
	visible = false
	var px: float = float(_assets.port_popup_x())
	var py: float = float(_assets.port_popup_y())
	var pw: float = float(_assets.port_popup_width())
	anchor_left = 0.0
	anchor_top = 0.0
	anchor_right = 0.0
	anchor_bottom = 0.0
	offset_left = px
	offset_top = py
	offset_right = px + pw
	offset_bottom = py
	custom_minimum_size = Vector2(pw, 0.0)
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", _make_popup_frame_style())
	_card_sb = _make_stat_card_style()

	var root_vb := VBoxContainer.new()
	root_vb.name = "PortPopupRootVBox"
	root_vb.add_theme_constant_override("separation", 8)
	add_child(root_vb)

	# 1. 烏木嵌銅緊湊標題木匾（內含關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "港口", "", true, true)
	_plaque.close_requested.connect(close_popup)
	root_vb.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	if _title_lbl != null:
		_title_lbl.name = "TitleLabel"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnClosePopup"

	# 2. 管轄政權與水深微牌列
	var meta_row := HBoxContainer.new()
	meta_row.name = "PortMetaRow"
	meta_row.add_theme_constant_override("separation", 8)
	root_vb.add_child(meta_row)

	var gov_card := PanelContainer.new()
	gov_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	gov_card.add_theme_stylebox_override("panel", _card_sb)
	meta_row.add_child(gov_card)

	_gov_lbl = Label.new()
	_gov_lbl.name = "GovLabel"
	_gov_lbl.text = "管轄：—"
	_gov_lbl.clip_text = true
	_gov_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_gov_lbl.add_theme_font_size_override("font_size", 13)
	_gov_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	gov_card.add_child(_gov_lbl)

	var depth_pill := PanelContainer.new()
	depth_pill.name = "DepthTagPill"
	depth_pill.add_theme_stylebox_override("panel", _card_sb)
	meta_row.add_child(depth_pill)

	_depth_tag_lbl = Label.new()
	_depth_tag_lbl.name = "DepthTagLabel"
	_depth_tag_lbl.text = "深水港"
	_depth_tag_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_depth_tag_lbl.add_theme_font_override("font", _tb.bold_font())
	_depth_tag_lbl.add_theme_font_size_override("font_size", 12)
	_depth_tag_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	depth_pill.add_child(_depth_tag_lbl)

	# 3. 2×2 StatBadge 微卡（取代舊清單列）
	var grid := GridContainer.new()
	grid.name = "SummaryGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 8)
	grid.add_theme_constant_override("v_separation", 6)
	root_vb.add_child(grid)

	_depth_lbl = _make_stat_cell(grid, "港口深淺")
	_tax_lbl = _make_stat_cell(grid, "貿易稅率")
	_pop_lbl = _make_stat_cell(grid, "城市人口")
	_urgent_status_lbl = _make_stat_cell(grid, "港口急單")

	# 4. 活躍急單需求明細
	_urgent_section = VBoxContainer.new()
	_urgent_section.name = "UrgentSection"
	_urgent_section.visible = false
	_urgent_section.add_theme_constant_override("separation", 4)
	root_vb.add_child(_urgent_section)

	_add_clean_section_header(_urgent_section, "當前急單需求", _assets.color_of("vermilion_red"))

	_urgent_rows_box = VBoxContainer.new()
	_urgent_rows_box.name = "UrgentRowsBox"
	_urgent_rows_box.add_theme_constant_override("separation", 4)
	_urgent_section.add_child(_urgent_rows_box)

	# 5. 駐港船隊標籤區
	_add_clean_section_header(root_vb, "駐港船隊", _assets.color_of("bronze_dark"))

	_fleets_box = VBoxContainer.new()
	_fleets_box.name = "DockedFleetsBox"
	_fleets_box.add_theme_constant_override("separation", 6)
	root_vb.add_child(_fleets_box)

	# 6. 毛筆分隔線與港口快捷操作
	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 8, 2)
	root_vb.add_child(bot_div)

	_btn_open_warehouse = Button.new()
	_btn_open_warehouse.name = "BtnOpenWarehouse"
	_btn_open_warehouse.text = "本號商棧"
	_btn_open_warehouse.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_open_warehouse.custom_minimum_size = Vector2(0.0, ACTION_BTN_HEIGHT)
	_btn_open_warehouse.focus_mode = Control.FOCUS_NONE
	_btn_open_warehouse.add_theme_font_override("font", _tb.bold_font())
	_btn_open_warehouse.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_open_warehouse, [10, 3], "regular")
	UIMotion.attach_button_feedback(_btn_open_warehouse)
	_btn_open_warehouse.pressed.connect(_on_open_warehouse_pressed)
	root_vb.add_child(_btn_open_warehouse)

	_btn_open_shipyard = Button.new()
	_btn_open_shipyard.name = "BtnOpenShipyard"
	_btn_open_shipyard.text = "造船塢"
	_btn_open_shipyard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_open_shipyard.custom_minimum_size = Vector2(0.0, ACTION_BTN_HEIGHT)
	_btn_open_shipyard.focus_mode = Control.FOCUS_NONE
	_btn_open_shipyard.add_theme_font_override("font", _tb.bold_font())
	_btn_open_shipyard.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_open_shipyard, [10, 3], "regular")
	UIMotion.attach_button_feedback(_btn_open_shipyard)
	_btn_open_shipyard.pressed.connect(_on_open_shipyard_pressed)
	root_vb.add_child(_btn_open_shipyard)

	_btn_open_yamen = Button.new()
	_btn_open_yamen.name = "BtnOpenYamen"
	_btn_open_yamen.text = "市舶司與公庫"
	_btn_open_yamen.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_open_yamen.custom_minimum_size = Vector2(0.0, ACTION_BTN_HEIGHT)
	_btn_open_yamen.focus_mode = Control.FOCUS_NONE
	_btn_open_yamen.add_theme_font_override("font", _tb.bold_font())
	_btn_open_yamen.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_open_yamen, [10, 3], "regular")
	UIMotion.attach_button_feedback(_btn_open_yamen)
	_btn_open_yamen.pressed.connect(_on_open_yamen_pressed)
	root_vb.add_child(_btn_open_yamen)

	_btn_enter_city = Button.new()
	_btn_enter_city.name = "BtnEnterCity"
	_btn_enter_city.text = "進入城內"
	_btn_enter_city.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_enter_city.custom_minimum_size = Vector2(0.0, ENTER_BTN_HEIGHT)
	_btn_enter_city.focus_mode = Control.FOCUS_NONE
	_btn_enter_city.add_theme_font_override("font", _tb.bold_font())
	_btn_enter_city.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_enter_city, [10, 4], "regular")
	UIMotion.attach_button_feedback(_btn_enter_city)
	_btn_enter_city.pressed.connect(_on_enter_city_pressed)
	root_vb.add_child(_btn_enter_city)


func _add_clean_section_header(parent: Control, title_txt: String, ink_col: Color) -> void:
	var div := UIInkDivider.new()
	div.setup(_assets, 8, 2)
	parent.add_child(div)
	var lbl := Label.new()
	lbl.text = title_txt
	lbl.add_theme_font_override("font", _tb.bold_font())
	lbl.add_theme_font_size_override("font_size", 14)
	lbl.add_theme_color_override("font_color", ink_col)
	parent.add_child(lbl)


func _make_stat_cell(grid: GridContainer, title_txt: String) -> Label:
	var cell := PanelContainer.new()
	cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cell.add_theme_stylebox_override("panel", _card_sb)
	grid.add_child(cell)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	cell.add_child(vb)

	var kl := Label.new()
	kl.text = title_txt
	kl.add_theme_font_size_override("font_size", 12)
	kl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(kl)

	var vl := Label.new()
	vl.text = "-"
	vl.add_theme_font_size_override("font_size", 14)
	vl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(vl)
	vb.add_child(vl)
	return vl


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func open_for_port(port_id: String) -> void:
	if port_id.is_empty():
		close_popup()
		return
	_port_id = port_id
	UIMotion.open_modal(self, null, UIMotion.is_instant())
	refresh()


func close_popup() -> void:
	var was_open: bool = visible or not _port_id.is_empty()
	_port_id = ""
	if UIMotion.is_instant():
		visible = false
		scale = Vector2.ONE
		modulate.a = 1.0
	else:
		UIMotion.close_modal(self, null, Callable(), false)
	if was_open:
		popup_closed.emit()


func current_port_id() -> String:
	return _port_id


func refresh() -> void:
	if not visible or _port_id.is_empty() or _session == null or not _session.is_ready():
		return
	var data: Dictionary = _session.build_port_info_popup_data(_port_id)
	if data.is_empty():
		return

	var city_zh: String = String(data.get("name_zh", _port_id))
	if _plaque != null:
		_plaque.set_title(city_zh, "")
	if _btn_open_warehouse != null:
		_btn_open_warehouse.text = "本號商棧 · 已設棧" if bool(data.get("has_player_warehouse", false)) else "本號商棧 · 尚未設棧"
	if _btn_open_shipyard != null:
		_btn_open_shipyard.text = "造船塢 · %s" % String(data.get("shipyard_tier_zh", "小型船塢"))
	if _btn_open_yamen != null:
		_btn_open_yamen.text = "市舶司 · 本號市長" if bool(data.get("is_player_mayor", false)) else "市舶司與公庫"
	_btn_enter_city.text = "進入【%s】城內" % city_zh
	var d_lbl: String = String(data.get("depth_label", "淺水港"))
	_depth_tag_lbl.text = d_lbl
	_gov_lbl.text = "管轄：%s" % String(data.get("gov_name_zh", "自由港"))

	_depth_lbl.text = d_lbl
	_tax_lbl.text = String(data.get("tax_text", "2%"))
	_pop_lbl.text = String(data.get("population_text", "0 人"))

	var urgents: Array = data.get("urgent_orders", [])
	if urgents.is_empty():
		_urgent_status_lbl.text = "無急單"
		_urgent_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_urgent_section.visible = false
		_clear_children(_urgent_rows_box)
	else:
		_urgent_status_lbl.text = "有急單 (%d)" % urgents.size()
		_urgent_status_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
		_urgent_section.visible = true
		_clear_children(_urgent_rows_box)
		var max_rows: int = _assets.port_popup_max_urgent_rows()
		var show_cnt: int = mini(max_rows, urgents.size())
		for i in range(show_cnt):
			var u: Dictionary = urgents[i]
			var row_p := PanelContainer.new()
			row_p.add_theme_stylebox_override("panel", _card_sb)
			_urgent_rows_box.add_child(row_p)

			var row_lbl := Label.new()
			row_lbl.text = String(u.get("display_text", ""))
			row_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			row_lbl.add_theme_font_size_override("font_size", 13)
			row_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_numeric_font(row_lbl)
			row_p.add_child(row_lbl)
		if urgents.size() > show_cnt:
			var more_lbl := Label.new()
			more_lbl.text = "… 另有 %d 項急單" % (urgents.size() - show_cnt)
			more_lbl.add_theme_font_size_override("font_size", 12)
			more_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_urgent_rows_box.add_child(more_lbl)

	_clear_children(_fleets_box)
	var p_fleets: Array = data.get("docked_player_fleets", [])
	if p_fleets.is_empty():
		var none_lbl := Label.new()
		none_lbl.text = "目前無我方船隊停泊"
		none_lbl.add_theme_font_size_override("font_size", 13)
		none_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_fleets_box.add_child(none_lbl)
	else:
		for pf_v in p_fleets:
			var pf: Dictionary = pf_v
			var fid: String = String(pf.get("fleet_id", ""))
			var f_btn := Button.new()
			f_btn.name = "BtnPortFleet_%s" % fid
			f_btn.text = String(pf.get("display_name", fid))
			f_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			f_btn.clip_text = true
			f_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			f_btn.custom_minimum_size = Vector2(0.0, FLEET_BTN_HEIGHT)
			f_btn.focus_mode = Control.FOCUS_NONE
			f_btn.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_secondary_button(f_btn, [8, 2])
			UIMotion.attach_button_feedback(f_btn)
			f_btn.pressed.connect(func() -> void: fleet_selected_requested.emit(fid))
			_fleets_box.add_child(f_btn)

	var m_cnt: int = int(data.get("docked_merchant_count", 0))
	var m_lbl := Label.new()
	m_lbl.name = "MerchantFleetSummary"
	m_lbl.text = "往來商船隊 ×%d" % m_cnt
	m_lbl.add_theme_font_size_override("font_size", 12)
	m_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(m_lbl)
	_fleets_box.add_child(m_lbl)


func _on_enter_city_pressed() -> void:
	if not _port_id.is_empty():
		enter_city_requested.emit(_port_id)


func _on_open_warehouse_pressed() -> void:
	if not _port_id.is_empty():
		open_warehouse_requested.emit(_port_id)


func _on_open_shipyard_pressed() -> void:
	if not _port_id.is_empty():
		open_shipyard_requested.emit(_port_id)


func _on_open_yamen_pressed() -> void:
	if not _port_id.is_empty():
		open_yamen_requested.emit(_port_id)


func get_controls() -> Dictionary:
	return {
		"title_label": _title_lbl,
		"depth_tag_label": _depth_tag_lbl,
		"gov_label": _gov_lbl,
		"depth_label": _depth_lbl,
		"tax_label": _tax_lbl,
		"pop_label": _pop_lbl,
		"urgent_status_label": _urgent_status_lbl,
		"urgent_rows_box": _urgent_rows_box,
		"fleets_box": _fleets_box,
		"btn_open_warehouse": _btn_open_warehouse,
		"btn_open_shipyard": _btn_open_shipyard,
		"btn_open_yamen": _btn_open_yamen,
		"btn_enter_city": _btn_enter_city,
		"btn_close": _btn_close,
	}
