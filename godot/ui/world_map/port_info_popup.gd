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
const GameSession = preload("res://ui/services/game_session.gd")

const OUTER_BORDER_W: int = 2
const OUTER_CORNER_R: int = 4
const OUTER_PAD: int = 3
const SHIPYARD_BTN_HEIGHT: float = 34.0
const ENTER_BTN_HEIGHT: float = 38.0

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _port_id: String = ""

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
	sb.content_margin_left = 0.0
	sb.content_margin_right = 0.0
	sb.content_margin_top = 0.0
	sb.content_margin_bottom = 0.0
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
	_tb.attach_drop_shadow(self, Vector2(6.0, 8.0), 16, Color(0.071, 0.055, 0.043, 0.50), OUTER_CORNER_R)

	var inner := PanelContainer.new()
	inner.name = "PortPopupInnerParchment"
	inner.clip_contents = true
	inner.add_theme_stylebox_override("panel", _make_solid_parchment_style())
	add_child(inner)
	_tb.attach_parchment_surface(inner, 0.0)

	var shell_vb := VBoxContainer.new()
	shell_vb.name = "PortPopupShellVBox"
	shell_vb.add_theme_constant_override("separation", 0)
	inner.add_child(shell_vb)

	# 1. 深烏木金邊壓頂橫匾（印章 ＋ 港名 ＋ 深淺港標籤 ＋ ✕）
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(shell_vb, 10, 7)
	hdr.add_theme_constant_override("separation", 6)
	hdr.add_child(_tb.make_seal_stamp("港", "bronze", 22))

	_title_lbl = Label.new()
	_title_lbl.name = "TitleLabel"
	_title_lbl.text = "港口"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 19)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	hdr.add_child(_title_lbl)

	_depth_tag_lbl = Label.new()
	_depth_tag_lbl.name = "DepthTagLabel"
	_depth_tag_lbl.text = "深水港"
	_depth_tag_lbl.add_theme_font_override("font", _tb.bold_font())
	_depth_tag_lbl.add_theme_font_size_override("font_size", 12)
	_depth_tag_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_sub"))
	hdr.add_child(_depth_tag_lbl)

	_btn_close = Button.new()
	_btn_close.name = "BtnClosePopup"
	_btn_close.text = "✕"
	_btn_close.custom_minimum_size = Vector2(26.0, 26.0)
	_btn_close.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_close, [4, 2])
	_btn_close.pressed.connect(close_popup)
	hdr.add_child(_btn_close)

	var body_pad := MarginContainer.new()
	body_pad.add_theme_constant_override("margin_left", 12)
	body_pad.add_theme_constant_override("margin_right", 12)
	body_pad.add_theme_constant_override("margin_top", 9)
	body_pad.add_theme_constant_override("margin_bottom", 10)
	shell_vb.add_child(body_pad)

	var root_vb := VBoxContainer.new()
	root_vb.name = "PortPopupRootVBox"
	root_vb.add_theme_constant_override("separation", 8)
	body_pad.add_child(root_vb)

	# 2. 管轄政權（古籍烏絲橫欄）
	var gov_p := PanelContainer.new()
	gov_p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, false, 2, 3))
	root_vb.add_child(gov_p)
	_gov_lbl = Label.new()
	_gov_lbl.name = "GovLabel"
	_gov_lbl.text = "管轄：—"
	_gov_lbl.add_theme_font_size_override("font_size", 13)
	_gov_lbl.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
	gov_p.add_child(_gov_lbl)

	# 3. 四項指標（去 1px 封閉盒，改為 2×2 古籍橫欄）
	var grid := GridContainer.new()
	grid.name = "SummaryGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 4)
	root_vb.add_child(grid)

	_depth_lbl = _make_stat_cell(grid, 0, "港口深淺")
	_tax_lbl = _make_stat_cell(grid, 1, "貿易稅率")
	_pop_lbl = _make_stat_cell(grid, 2, "城市人口")
	_urgent_status_lbl = _make_stat_cell(grid, 3, "港口急單")

	# 4. 活躍急單需求明細
	_urgent_section = VBoxContainer.new()
	_urgent_section.name = "UrgentSection"
	_urgent_section.visible = false
	_urgent_section.add_theme_constant_override("separation", 4)
	root_vb.add_child(_urgent_section)

	_tb.create_ledger_section_header(_urgent_section, "當前急單需求", "vermilion_red", "急")

	_urgent_rows_box = VBoxContainer.new()
	_urgent_rows_box.name = "UrgentRowsBox"
	_urgent_rows_box.add_theme_constant_override("separation", 2)
	_urgent_section.add_child(_urgent_rows_box)

	# 5. 駐港船隊標籤區
	_tb.create_ledger_section_header(_urgent_section.get_parent(), "駐港船隊", "bronze_gold", "泊")

	_fleets_box = VBoxContainer.new()
	_fleets_box.name = "DockedFleetsBox"
	_fleets_box.add_theme_constant_override("separation", 4)
	root_vb.add_child(_fleets_box)

	# 6. 底部全寬「進入城內」主按鈕
	var bot_sep := ColorRect.new()
	bot_sep.custom_minimum_size = Vector2(0.0, 1.0)
	bot_sep.color = _assets.color_of("ledger_rule")
	root_vb.add_child(bot_sep)

	_btn_open_warehouse = Button.new()
	_btn_open_warehouse.name = "BtnOpenWarehouse"
	_btn_open_warehouse.text = "本號商棧"
	_btn_open_warehouse.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_open_warehouse.custom_minimum_size = Vector2(0.0, SHIPYARD_BTN_HEIGHT)
	_btn_open_warehouse.add_theme_font_override("font", _tb.bold_font())
	_btn_open_warehouse.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_open_warehouse, [10, 3], "regular")
	_btn_open_warehouse.pressed.connect(_on_open_warehouse_pressed)
	root_vb.add_child(_btn_open_warehouse)

	_btn_open_shipyard = Button.new()
	_btn_open_shipyard.name = "BtnOpenShipyard"
	_btn_open_shipyard.text = "造船塢"
	_btn_open_shipyard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_open_shipyard.custom_minimum_size = Vector2(0.0, SHIPYARD_BTN_HEIGHT)
	_btn_open_shipyard.add_theme_font_override("font", _tb.bold_font())
	_btn_open_shipyard.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_open_shipyard, [10, 3], "regular")
	_btn_open_shipyard.pressed.connect(_on_open_shipyard_pressed)
	root_vb.add_child(_btn_open_shipyard)

	_btn_open_yamen = Button.new()
	_btn_open_yamen.name = "BtnOpenYamen"
	_btn_open_yamen.text = "市舶司與公庫"
	_btn_open_yamen.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_open_yamen.custom_minimum_size = Vector2(0.0, SHIPYARD_BTN_HEIGHT)
	_btn_open_yamen.add_theme_font_override("font", _tb.bold_font())
	_btn_open_yamen.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_open_yamen, [10, 3], "regular")
	_btn_open_yamen.pressed.connect(_on_open_yamen_pressed)
	root_vb.add_child(_btn_open_yamen)

	_btn_enter_city = Button.new()
	_btn_enter_city.name = "BtnEnterCity"
	_btn_enter_city.text = "進入城內"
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
	cell.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, false, 2, 4))
	grid.add_child(cell)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 1)
	cell.add_child(vb)

	var kl := Label.new()
	kl.text = title_txt
	kl.add_theme_font_size_override("font_size", 13)
	kl.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
	vb.add_child(kl)

	var vl := Label.new()
	vl.text = "-"
	vl.add_theme_font_size_override("font_size", 15)
	vl.add_theme_color_override("font_color", _assets.color_of("ledger_value_ink"))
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
	_title_lbl.text = city_zh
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
		_urgent_status_lbl.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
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
			row_p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(i, false, 4, 3))
			_urgent_rows_box.add_child(row_p)

			var row_lbl := Label.new()
			row_lbl.text = String(u.get("display_text", ""))
			row_lbl.add_theme_font_size_override("font_size", 13)
			row_lbl.add_theme_color_override("font_color", _assets.color_of("ledger_value_ink"))
			_tb.apply_numeric_font(row_lbl)
			row_p.add_child(row_lbl)
		if urgents.size() > show_cnt:
			var more_lbl := Label.new()
			more_lbl.text = "… 另有 %d 項急單" % (urgents.size() - show_cnt)
			more_lbl.add_theme_font_size_override("font_size", 12)
			more_lbl.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
			_urgent_rows_box.add_child(more_lbl)

	_clear_children(_fleets_box)
	var p_fleets: Array = data.get("docked_player_fleets", [])
	if p_fleets.is_empty():
		var none_lbl := Label.new()
		none_lbl.text = "目前無我方船隊停泊"
		none_lbl.add_theme_font_size_override("font_size", 13)
		none_lbl.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
		_fleets_box.add_child(none_lbl)
	else:
		for pf_v in p_fleets:
			var pf: Dictionary = pf_v
			var fid: String = String(pf.get("fleet_id", ""))
			var f_btn := Button.new()
			f_btn.name = "BtnPortFleet_%s" % fid
			f_btn.text = String(pf.get("display_name", fid))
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
	m_lbl.add_theme_color_override("font_color", _assets.color_of("ledger_label_ink"))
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
