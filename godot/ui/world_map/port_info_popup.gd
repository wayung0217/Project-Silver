extends PanelContainer
## G8D 大海圖左上角「港口資訊浮窗」（x=18, y=80, w=316）：
## 1. 烏木嵌銅緊湊標題木匾右緣掛載城市狀態圖示列（設棧／急單／市長，滑鼠懸停顯詳情）；
## 2. 2×3 結構化規格微卡（管轄政權、港口深淺、貿易稅率、城市人口、官辦船塢、港口急單）；
## 3. 移除重複捷徑三鈕，底部保留唯一主行動鈕「進入城內」；
## 4. 駐港船隊改換升級版暗底嵌銅主副牌，全數採用「性質（數字）」表述並清零 ×N。

signal enter_city_requested(port_id: String)
signal fleet_selected_requested(fleet_id: String)
signal popup_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const POPUP_PAD_PX: int = 18
const ENTER_BTN_HEIGHT: float = 38.0
const PLAYER_BADGE_H: float = 34.0
const MERCHANT_BADGE_H: float = 28.0

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _port_id: String = ""

var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _btn_enter_city: Button = null
var _btn_close: Button = null
var _gov_lbl: Label = null
var _circle_lbl: Label = null
var _standing_lbl: Label = null
var _depth_lbl: Label = null
var _tax_lbl: Label = null
var _pop_lbl: Label = null
var _shipyard_lbl: Label = null
var _urgent_status_lbl: Label = null
var _spec_row: HFlowContainer = null
var _urgent_section: VBoxContainer = null
var _urgent_rows_box: VBoxContainer = null
var _fleets_box: VBoxContainer = null
var _card_sb: StyleBoxTexture = null
var _player_badge_sb: StyleBoxTexture = null
var _player_badge_hov_sb: StyleBoxTexture = null
var _merchant_badge_sb: StyleBoxTexture = null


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
	_player_badge_sb = _assets.build_configured_stylebox("UI_Badge_Fleet_Player", [26, 26, 6, 6])
	_player_badge_hov_sb = _assets.build_configured_stylebox("UI_Badge_Fleet_Player", [26, 26, 6, 6], Color(1.12, 1.10, 1.04, 1.0))
	_merchant_badge_sb = _assets.build_configured_stylebox("UI_Badge_Fleet_Merchant", [16, 16, 4, 4])

	var root_vb := VBoxContainer.new()
	root_vb.name = "PortPopupRootVBox"
	root_vb.add_theme_constant_override("separation", 8)
	add_child(root_vb)

	# 1. 烏木嵌銅緊湊標題木匾（內含城市狀態圖示列與關閉方扣）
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

	# 2. 2×3 結構化規格微卡（唯一資料呈現，零重複）
	var grid := GridContainer.new()
	grid.name = "SummaryGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 8)
	grid.add_theme_constant_override("v_separation", 6)
	root_vb.add_child(grid)

	_gov_lbl = _make_stat_cell(grid, "地方政權", "GovLabel")
	_circle_lbl = _make_stat_cell(grid, "所屬商圈", "CircleLabel")
	_depth_lbl = _make_stat_cell(grid, "港口深淺", "DepthLabel")
	_tax_lbl = _make_stat_cell(grid, "基礎港稅", "TaxLabel")
	_pop_lbl = _make_stat_cell(grid, "城市人口", "PopLabel")
	_shipyard_lbl = _make_stat_cell(grid, "官辦船塢", "ShipyardTierLabel")
	_urgent_status_lbl = _make_stat_cell(grid, "港口急單", "UrgentStatusLabel")
	_standing_lbl = _make_stat_cell(grid, "商引階級", "StandingLabel")

	# 2b. 公開特產圖示列（非機密靜態資訊，全 18 港皆顯）
	_spec_row = HFlowContainer.new()
	_spec_row.name = "SpecialtyIconsRow"
	_spec_row.add_theme_constant_override("h_separation", 6)
	_spec_row.add_theme_constant_override("v_separation", 4)
	root_vb.add_child(_spec_row)

	# 3. 活躍急單需求明細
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

	# 4. 駐港船隊標籤區（升級版主副牌）
	_add_clean_section_header(root_vb, "駐港船隊", _assets.color_of("bronze_dark"))

	_fleets_box = VBoxContainer.new()
	_fleets_box.name = "DockedFleetsBox"
	_fleets_box.add_theme_constant_override("separation", 6)
	root_vb.add_child(_fleets_box)

	# 5. 唯一主行動鈕：進入城內
	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 8, 2)
	root_vb.add_child(bot_div)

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


func _make_stat_cell(grid: GridContainer, title_txt: String, val_name: String) -> Label:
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
	vl.name = val_name
	vl.text = "—"
	vl.clip_text = true
	vl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	vl.add_theme_font_size_override("font_size", 13)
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
	var can_enter: bool = bool(data.get("can_enter_city", true))
	var intel_status_txt: String = String(data.get("intel_status_text", ""))
	var urgents: Array = data.get("urgent_orders", [])
	if _plaque != null:
		_plaque.set_title(city_zh, "")
		var status_icons: Array = []
		if bool(data.get("has_player_warehouse", false)):
			status_icons.append({
				"id": "warehouse",
				"icon_key": "UI_Icon_City_Warehouse",
				"tooltip": "本號已於此港設立商棧",
			})
		if can_enter and not urgents.is_empty():
			status_icons.append({
				"id": "urgent",
				"icon_key": "UI_Icon_City_UrgentOrder",
				"tooltip": "本港現有 %d 項公庫急單" % urgents.size(),
			})
		if can_enter and bool(data.get("is_player_mayor", false)):
			var gtitle_zh: String = String(data.get("governor_title_zh", "特許商首"))
			status_icons.append({
				"id": "governor",
				"icon_key": "UI_Icon_City_Governor",
				"tooltip": "本號現任本港%s" % gtitle_zh,
			})
		_plaque.set_status_icons(status_icons, 22)

	_btn_enter_city.text = "進入城內"
	_btn_enter_city.disabled = not can_enter
	_btn_enter_city.tooltip_text = "" if can_enter else "須有本號船隊停泊或已設商棧方可進入城內"
	_gov_lbl.text = String(data.get("local_polity_label", data.get("gov_name_zh", "自由港")))
	if _circle_lbl != null:
		_circle_lbl.text = String(data.get("trade_circle_name_zh", "—"))
	_depth_lbl.text = String(data.get("depth_label", "淺水港"))
	_tax_lbl.text = String(data.get("tax_text", "2%"))
	_pop_lbl.text = String(data.get("population_text", "未探明")) if can_enter else "未探明"
	_shipyard_lbl.text = String(data.get("shipyard_tier_zh", "小型船塢"))
	if _standing_lbl != null:
		var st_info: Dictionary = _session.player_circle_standing_info(_port_id)
		_standing_lbl.text = "%s · %s" % [String(st_info.get("tier_name_zh", "無階")), String(st_info.get("effective_tax_pct_text", data.get("tax_text", "2%")))]
	if _spec_row != null:
		_clear_children(_spec_row)
		var specs: Array = data.get("specialty_goods", []) as Array
		for sg_v in specs:
			var sg: Dictionary = sg_v as Dictionary
			var chip := PanelContainer.new()
			var sp_name: String = String(sg.get("name_zh", ""))
			chip.tooltip_text = "特產：%s" % sp_name
			chip.add_theme_stylebox_override("panel", _card_sb)
			var chip_hb := HBoxContainer.new()
			chip_hb.add_theme_constant_override("separation", 4)
			chip.add_child(chip_hb)
			var g_ic := TextureRect.new()
			g_ic.texture = _assets.get_good_texture(String(sg.get("good_id", "")))
			g_ic.custom_minimum_size = Vector2(20.0, 20.0)
			g_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			g_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			g_ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			g_ic.add_to_group("ui_decorative")
			chip_hb.add_child(g_ic)
			var g_lbl := Label.new()
			g_lbl.text = sp_name
			g_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			g_lbl.add_theme_font_size_override("font_size", 12)
			g_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			chip_hb.add_child(g_lbl)
			_spec_row.add_child(chip)

	if not can_enter:
		_urgent_status_lbl.text = intel_status_txt if not intel_status_txt.is_empty() else "尚未派船造訪"
		_urgent_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_urgent_section.visible = false
		_clear_children(_urgent_rows_box)
	elif urgents.is_empty():
		_urgent_status_lbl.text = "無急單"
		_urgent_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_urgent_section.visible = false
		_clear_children(_urgent_rows_box)
	else:
		_urgent_status_lbl.text = "有急單（%d）" % urgents.size()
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
	var gold_fg: Color = _assets.color_of("hud_silver_gold")
	var ivory_fg: Color = _assets.color_of("hud_text_ivory")
	if not can_enter:
		var fog_lbl := Label.new()
		fog_lbl.name = "FogOfWarHintLabel"
		fog_lbl.text = "須派船停泊或設棧方可探明港情"
		fog_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		fog_lbl.add_theme_font_size_override("font_size", 13)
		fog_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_fleets_box.add_child(fog_lbl)
		return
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
			f_btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
			f_btn.clip_text = true
			f_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			f_btn.custom_minimum_size = Vector2(0.0, PLAYER_BADGE_H)
			f_btn.focus_mode = Control.FOCUS_NONE
			f_btn.add_theme_font_override("font", _tb.bold_font())
			f_btn.add_theme_font_size_override("font_size", 14)
			f_btn.add_theme_color_override("font_color", gold_fg)
			f_btn.add_theme_color_override("font_hover_color", ivory_fg)
			f_btn.add_theme_color_override("font_pressed_color", ivory_fg)
			f_btn.add_theme_stylebox_override("normal", _player_badge_sb)
			f_btn.add_theme_stylebox_override("hover", _player_badge_hov_sb)
			f_btn.add_theme_stylebox_override("pressed", _player_badge_sb)
			f_btn.add_theme_stylebox_override("focus", _player_badge_sb)
			UIMotion.attach_button_feedback(f_btn)
			f_btn.pressed.connect(func() -> void: fleet_selected_requested.emit(fid))
			_fleets_box.add_child(f_btn)

	var m_cnt: int = int(data.get("docked_merchant_count", -1))
	if m_cnt >= 0:
		var m_badge := PanelContainer.new()
		m_badge.custom_minimum_size = Vector2(0.0, MERCHANT_BADGE_H)
		m_badge.add_theme_stylebox_override("panel", _merchant_badge_sb)
		_fleets_box.add_child(m_badge)

		var m_lbl := Label.new()
		m_lbl.name = "MerchantFleetSummary"
		m_lbl.text = "往來商船隊（%d）" % m_cnt
		m_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		m_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		m_lbl.add_theme_font_size_override("font_size", 12)
		m_lbl.add_theme_color_override("font_color", ivory_fg)
		_tb.apply_numeric_font(m_lbl)
		m_badge.add_child(m_lbl)


func _on_enter_city_pressed() -> void:
	if not _port_id.is_empty():
		enter_city_requested.emit(_port_id)


func get_controls() -> Dictionary:
	return {
		"plaque": _plaque,
		"title_label": _title_lbl,
		"gov_label": _gov_lbl,
		"depth_label": _depth_lbl,
		"tax_label": _tax_lbl,
		"pop_label": _pop_lbl,
		"shipyard_label": _shipyard_lbl,
		"urgent_status_label": _urgent_status_lbl,
		"urgent_rows_box": _urgent_rows_box,
		"fleets_box": _fleets_box,
		"btn_enter_city": _btn_enter_city,
		"btn_close": _btn_close,
	}
