extends PanelContainer
## M6 v7.2 大海圖左上角「港口資訊浮窗」（x=18, y=76, w=316）：
## 左鍵單擊港口即展開，提供港名、深淺水、政權管轄、貿易稅率、總人口、急單明細與駐港船隊捷徑；
## 點選「🏯 進城」切換進入城內景模式；點選駐港我方船隊標籤聯動右側 FleetSidebar 選中該隊。

signal enter_city_requested(port_id: String)
signal fleet_selected_requested(fleet_id: String)
signal popup_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const OUTER_BORDER_W: int = 2
const OUTER_CORNER_R: int = 4
const OUTER_PAD: int = 4
const ENTER_BTN_HEIGHT: float = 38.0

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _port_id: String = ""

var _title_lbl: Label = null
var _depth_tag_lbl: Label = null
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


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _make_outer_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("ebony_dark")
	sb.border_color = _assets.color_of("toast_border")
	sb.border_width_left = OUTER_BORDER_W
	sb.border_width_top = OUTER_BORDER_W
	sb.border_width_right = OUTER_BORDER_W
	sb.border_width_bottom = OUTER_BORDER_W
	sb.corner_radius_top_left = OUTER_CORNER_R
	sb.corner_radius_top_right = OUTER_CORNER_R
	sb.corner_radius_bottom_left = OUTER_CORNER_R
	sb.corner_radius_bottom_right = OUTER_CORNER_R
	sb.shadow_color = Color(0.0, 0.0, 0.0, 0.35)
	sb.shadow_size = 6
	sb.content_margin_left = float(OUTER_PAD)
	sb.content_margin_right = float(OUTER_PAD)
	sb.content_margin_top = float(OUTER_PAD)
	sb.content_margin_bottom = float(OUTER_PAD)
	return sb


func _make_solid_parchment_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("bronze_dark")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 2
	sb.corner_radius_top_right = 2
	sb.corner_radius_bottom_left = 2
	sb.corner_radius_bottom_right = 2
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 10.0
	sb.content_margin_bottom = 10.0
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
	add_theme_stylebox_override("panel", _make_outer_style())

	var inner := PanelContainer.new()
	inner.name = "PortPopupInnerParchment"
	inner.add_theme_stylebox_override("panel", _make_solid_parchment_style())
	add_child(inner)

	var root_vb := VBoxContainer.new()
	root_vb.name = "PortPopupRootVBox"
	root_vb.add_theme_constant_override("separation", 7)
	inner.add_child(root_vb)

	# 1. 標題列（⚓ 港名 ＋ 深淺港標籤 ＋ ✕）
	var hdr := HBoxContainer.new()
	hdr.name = "HeaderRow"
	hdr.add_theme_constant_override("separation", 6)
	root_vb.add_child(hdr)

	_title_lbl = Label.new()
	_title_lbl.name = "TitleLabel"
	_title_lbl.text = "⚓ 港口"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 18)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	hdr.add_child(_title_lbl)

	_depth_tag_lbl = Label.new()
	_depth_tag_lbl.name = "DepthTagLabel"
	_depth_tag_lbl.text = "深水港"
	_depth_tag_lbl.add_theme_font_override("font", _tb.bold_font())
	_depth_tag_lbl.add_theme_font_size_override("font_size", 13)
	_depth_tag_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	hdr.add_child(_depth_tag_lbl)

	_btn_close = Button.new()
	_btn_close.name = "BtnClosePopup"
	_btn_close.text = "✕"
	_btn_close.custom_minimum_size = Vector2(28.0, 28.0)
	_btn_close.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_secondary_button(_btn_close, [6, 2])
	_btn_close.pressed.connect(close_popup)
	hdr.add_child(_btn_close)

	# 2. 管轄政權
	_gov_lbl = Label.new()
	_gov_lbl.name = "GovLabel"
	_gov_lbl.text = "管轄：—"
	_gov_lbl.add_theme_font_size_override("font_size", 13)
	_gov_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	root_vb.add_child(_gov_lbl)

	var sep := ColorRect.new()
	sep.custom_minimum_size = Vector2(0.0, 1.0)
	sep.color = _assets.color_of("parchment_divider")
	root_vb.add_child(sep)

	# 3. 四格摘要卡（深淺／稅率／人口／急單）
	var grid := GridContainer.new()
	grid.name = "SummaryGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 5)
	root_vb.add_child(grid)

	_depth_lbl = _make_stat_cell(grid, 0, "港口深淺")
	_tax_lbl = _make_stat_cell(grid, 1, "貿易稅率")
	_pop_lbl = _make_stat_cell(grid, 2, "城市人口")
	_urgent_status_lbl = _make_stat_cell(grid, 3, "港口急單")

	# 4. 活躍急單需求明細
	_urgent_section = VBoxContainer.new()
	_urgent_section.name = "UrgentSection"
	_urgent_section.visible = false
	_urgent_section.add_theme_constant_override("separation", 3)
	root_vb.add_child(_urgent_section)

	var u_hdr := Label.new()
	u_hdr.text = "當前急單需求"
	u_hdr.add_theme_font_override("font", _tb.bold_font())
	u_hdr.add_theme_font_size_override("font_size", 13)
	u_hdr.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	_urgent_section.add_child(u_hdr)

	_urgent_rows_box = VBoxContainer.new()
	_urgent_rows_box.name = "UrgentRowsBox"
	_urgent_rows_box.add_theme_constant_override("separation", 2)
	_urgent_section.add_child(_urgent_rows_box)

	# 5. 駐港船隊標籤區
	var f_hdr := Label.new()
	f_hdr.text = "駐港船隊"
	f_hdr.add_theme_font_override("font", _tb.bold_font())
	f_hdr.add_theme_font_size_override("font_size", 13)
	f_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	root_vb.add_child(f_hdr)

	_fleets_box = VBoxContainer.new()
	_fleets_box.name = "DockedFleetsBox"
	_fleets_box.add_theme_constant_override("separation", 4)
	root_vb.add_child(_fleets_box)

	# 6. 底部全寬「進入城內」主按鈕
	var bot_sep := ColorRect.new()
	bot_sep.custom_minimum_size = Vector2(0.0, 1.0)
	bot_sep.color = _assets.color_of("parchment_divider")
	root_vb.add_child(bot_sep)

	_btn_enter_city = Button.new()
	_btn_enter_city.name = "BtnEnterCity"
	_btn_enter_city.text = "🏯 進入城內"
	_btn_enter_city.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_enter_city.custom_minimum_size = Vector2(0.0, ENTER_BTN_HEIGHT)
	_btn_enter_city.add_theme_font_override("font", _tb.bold_font())
	_btn_enter_city.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_enter_city, [12, 4], "regular")
	_btn_enter_city.pressed.connect(_on_enter_city_pressed)
	root_vb.add_child(_btn_enter_city)


func _make_stat_cell(grid: GridContainer, idx: int, title_txt: String) -> Label:
	var cell := PanelContainer.new()
	cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cell.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(7, 5, false))
	grid.add_child(cell)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 1)
	cell.add_child(vb)

	var kl := Label.new()
	kl.text = title_txt
	kl.add_theme_font_size_override("font_size", 13)
	kl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(kl)

	var vl := Label.new()
	vl.text = "-"
	vl.add_theme_font_size_override("font_size", 15)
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
	visible = true
	refresh()


func close_popup() -> void:
	var was_open: bool = visible or not _port_id.is_empty()
	_port_id = ""
	visible = false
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
	_title_lbl.text = "⚓ %s" % city_zh
	_btn_enter_city.text = "🏯 進入【%s】城內" % city_zh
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
		_urgent_status_lbl.text = "🔥 有急單 (%d)" % urgents.size()
		_urgent_status_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
		_urgent_section.visible = true
		_clear_children(_urgent_rows_box)
		var max_rows: int = _assets.port_popup_max_urgent_rows()
		var show_cnt: int = mini(max_rows, urgents.size())
		for i in range(show_cnt):
			var u: Dictionary = urgents[i]
			var row_p := PanelContainer.new()
			row_p.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(i, false, 6, 3))
			_urgent_rows_box.add_child(row_p)

			var row_lbl := Label.new()
			row_lbl.text = String(u.get("display_text", ""))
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
			f_btn.text = "⛵ %s" % String(pf.get("display_name", fid))
			f_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			f_btn.custom_minimum_size = Vector2(0.0, 28.0)
			f_btn.add_theme_font_size_override("font_size", 13)
			_tb.style_compact_secondary_button(f_btn, [8, 2])
			f_btn.pressed.connect(func() -> void: fleet_selected_requested.emit(fid))
			_fleets_box.add_child(f_btn)

	var m_cnt: int = int(data.get("docked_merchant_count", 0))
	var m_lbl := Label.new()
	m_lbl.name = "MerchantFleetSummary"
	m_lbl.text = "商船隊 ×%d" % m_cnt
	m_lbl.add_theme_font_size_override("font_size", 13)
	m_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(m_lbl)
	_fleets_box.add_child(m_lbl)


func _on_enter_city_pressed() -> void:
	if not _port_id.is_empty():
		enter_city_requested.emit(_port_id)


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
		"btn_enter_city": _btn_enter_city,
		"btn_close": _btn_close,
	}
