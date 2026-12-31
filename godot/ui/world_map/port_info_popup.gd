extends PanelContainer
## G8D 大海圖左上角「港口資訊浮窗」（x=18, y=80, w=316）：
## 1. 烏木嵌銅緊湊標題木匾右緣掛載城市狀態圖示列（設棧／急單／市長，滑鼠懸停顯詳情）；
## 2. 2×3 結構化規格微卡（管轄政權、港口深淺、貿易稅率、城市人口、官辦船塢；急單明細改由海圖急單符號懸停小卡呈現）；
## 3. 移除重複捷徑三鈕，底部保留唯一主行動鈕「進入城內」；
## 4. 駐港船隊改換升級版暗底嵌銅主副牌，全數採用「性質（數字）」表述並清零 ×N。

signal enter_city_requested(port_id: String)
signal depart_requested(port_id: String)
signal market_requested(port_id: String)
signal fleet_selected_requested(fleet_id: String)
signal popup_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const Fleet = preload("res://core/shipping/fleet.gd")

const POPUP_PAD_PX: int = 18
const POPUP_PAD_COMPACT_PX: int = 12
const VIEWPORT_MARGIN_PX: float = 12.0
const COMPACT_VP_H_THRESHOLD: float = 760.0
const SCROLL_GUTTER_PX: int = 14
const ENTER_BTN_HEIGHT: float = 36.0
const PLAYER_BADGE_H: float = 34.0
const MERCHANT_BADGE_H: float = 28.0
const STANDING_SHORT_NAMES: Array[String] = ["無階", "一階", "二階", "三階"]

const DEMO_COL_POOR: Color = Color("#806039")
const DEMO_COL_MIDDLE: Color = Color("#688286")
const DEMO_COL_RICH: Color = Color("#C7A366")
const DEMO_COL_ELITE: Color = Color("#6B3B5E")
const DEMO_COL_FRAME: Color = Color("#3A312B")
const DEMO_COL_BG: Color = Color("#EAE2D3")
const DEMO_COL_SEAM: Color = Color("#F7F2E7")


class PopRatioBar extends Control:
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
		var sum_c: int = _poor + _middle + _rich + _elite
		_total = total_override if total_override >= 0 else sum_c
		queue_redraw()

	func get_counts() -> Array[int]:
		return [_poor, _middle, _rich, _elite]

	func get_total() -> int:
		return _total

	func _draw() -> void:
		var w: float = size.x
		var h: float = size.y
		if w <= 2.0 or h <= 2.0:
			return
		var outer := Rect2(Vector2.ZERO, Vector2(w, h))
		draw_rect(outer, DEMO_COL_FRAME, true)
		var inner := Rect2(Vector2(1.0, 1.0), Vector2(maxf(0.0, w - 2.0), maxf(0.0, h - 2.0)))
		draw_rect(inner, DEMO_COL_BG, true)
		var denom: int = maxi(_total, _poor + _middle + _rich + _elite)
		if denom <= 0 or inner.size.x <= 1.0:
			return
		var vals: Array[int] = [_poor, _middle, _elite, _rich]
		var cols: Array[Color] = [DEMO_COL_POOR, DEMO_COL_MIDDLE, DEMO_COL_ELITE, DEMO_COL_RICH]
		var non_zero: int = 0
		for v in vals:
			if v > 0:
				non_zero += 1
		var seam_w: float = 1.0
		var usable_w: float = maxf(0.0, inner.size.x - float(maxi(0, non_zero - 1)) * seam_w)
		var cur_x: float = inner.position.x
		var drawn_segs: int = 0
		var active_rem: int = non_zero
		for i in range(4):
			if vals[i] <= 0:
				continue
			if drawn_segs > 0:
				draw_rect(Rect2(Vector2(cur_x, inner.position.y), Vector2(seam_w, inner.size.y)), DEMO_COL_SEAM, true)
				cur_x += seam_w
			var seg_w: float = 0.0
			if active_rem == 1:
				seg_w = maxf(0.0, (inner.position.x + inner.size.x) - cur_x)
			else:
				seg_w = clampf(roundf(usable_w * float(vals[i]) / float(denom)), 2.0, usable_w)
			if seg_w > 0.0:
				draw_rect(Rect2(Vector2(cur_x, inner.position.y), Vector2(seg_w, inner.size.y)), cols[i], true)
			cur_x += seg_w
			drawn_segs += 1
			active_rem -= 1
		# 左上 45° 受光柔邊與底緣內影
		draw_line(inner.position, Vector2(inner.end.x, inner.position.y), Color(1.0, 0.973, 0.922, 0.28), 1.0)
		draw_line(Vector2(inner.position.x, inner.end.y - 0.5), Vector2(inner.end.x, inner.end.y - 0.5), Color(0.133, 0.106, 0.090, 0.22), 1.0)

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _port_id: String = ""
var _selected_fleet_id: String = ""

var _popup_sb: StyleBoxTexture = null
var _root_vb: VBoxContainer = null
var _body_scroll: ScrollContainer = null
var _body_gutter: MarginContainer = null
var _body_vb: VBoxContainer = null
var _bot_div: UIInkDivider = null
var _act_row: HBoxContainer = null
var _last_vp_size: Vector2 = Vector2.ZERO
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _btn_depart: Button = null
var _btn_market: Button = null
var _btn_enter_city: Button = null
var _btn_close: Button = null
var _gov_lbl: Label = null
var _circle_lbl: Label = null
var _standing_lbl: Label = null
var _depth_lbl: Label = null
var _tax_lbl: Label = null
var _pop_lbl: Label = null
var _shipyard_lbl: Label = null
var _demo_sec: VBoxContainer = null
var _demo_pct_lbl: Label = null
var _demo_bar: PopRatioBar = null
var _demo_class_slots: Dictionary = {}
var _spec_row: HFlowContainer = null
var _urgent_box: PanelContainer = null
var _urgent_hdr_lbl: Label = null
var _urgent_items_lbl: Label = null
var _urgent_note_lbl: Label = null
var _btn_urgent_market: Button = null
var _fleets_box: VBoxContainer = null
var _card_sb: StyleBoxTexture = null
var _player_badge_sb: StyleBoxTexture = null
var _player_badge_hov_sb: StyleBoxTexture = null
var _merchant_badge_sb: StyleBoxTexture = null

# G13 物件池與渲染簽章守門（消除每小時 free/new）
var _last_render_sig: String = ""
var _spec_chip_pool: Array = []
var _fleet_btn_pool: Array = []
var _fleet_fog_lbl: Label = null
var _fleet_none_lbl: Label = null
var _merchant_badge: PanelContainer = null
var _merchant_lbl: Label = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()
	var vp: Viewport = get_viewport()
	if vp != null and not vp.size_changed.is_connected(_on_viewport_size_changed):
		vp.size_changed.connect(_on_viewport_size_changed)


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
	size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	mouse_filter = Control.MOUSE_FILTER_STOP
	_popup_sb = _make_popup_frame_style()
	add_theme_stylebox_override("panel", _popup_sb)
	_card_sb = _make_stat_card_style()
	_player_badge_sb = _assets.build_configured_stylebox("UI_Badge_Fleet_Player", [26, 26, 6, 6])
	_player_badge_hov_sb = _assets.build_configured_stylebox("UI_Badge_Fleet_Player", [26, 26, 6, 6], Color(1.12, 1.10, 1.04, 1.0))
	_merchant_badge_sb = _assets.build_configured_stylebox("UI_Badge_Fleet_Merchant", [16, 16, 4, 4])

	_root_vb = VBoxContainer.new()
	_root_vb.name = "PortPopupRootVBox"
	_root_vb.add_theme_constant_override("separation", 8)
	add_child(_root_vb)

	# 1. 烏木嵌銅緊湊標題木匾（內含城市狀態圖示列與關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "港口", "", true, true)
	_plaque.close_requested.connect(close_popup)
	_root_vb.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	if _title_lbl != null:
		_title_lbl.name = "TitleLabel"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnClosePopup"

	# 中段捲動區（高解析度下貼合內容無捲軸；1280×720 等矮視口下自動限制高度並啟動捲動，確保底部按鈕永不裁切）
	_body_scroll = ScrollContainer.new()
	_body_scroll.name = "PortPopupBodyScroll"
	_body_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body_scroll.mouse_filter = Control.MOUSE_FILTER_STOP
	_root_vb.add_child(_body_scroll)

	_body_gutter = MarginContainer.new()
	_body_gutter.name = "PortPopupScrollGutter"
	_body_gutter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_gutter.add_theme_constant_override("margin_right", 0)
	_body_scroll.add_child(_body_gutter)

	_body_vb = VBoxContainer.new()
	_body_vb.name = "PortPopupBodyVBox"
	_body_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_vb.add_theme_constant_override("separation", 8)
	_body_gutter.add_child(_body_vb)

	# 2. 2×3 對稱結構化規格微卡（政權與商圈合併一格，共六格）
	var grid := GridContainer.new()
	grid.name = "SummaryGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 8)
	grid.add_theme_constant_override("v_separation", 6)
	_body_vb.add_child(grid)

	_gov_lbl = _make_stat_cell(grid, "政權與商圈", "GovLabel")
	_circle_lbl = null
	_depth_lbl = _make_stat_cell(grid, "港口深淺", "DepthLabel")
	_tax_lbl = _make_stat_cell(grid, "實質港稅", "TaxLabel")
	_pop_lbl = _make_stat_cell(grid, "城市人口", "PopLabel")
	_shipyard_lbl = _make_stat_cell(grid, "官辦船塢", "ShipyardTierLabel")
	_standing_lbl = _make_stat_cell(grid, "商引階級", "StandingLabel")
	if _standing_lbl != null:
		_standing_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_standing_lbl.clip_text = false
		_standing_lbl.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		_standing_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	# 2a. 三階層人口分佈條（直接落墨宣紙，零嵌套灰框）
	_demo_sec = VBoxContainer.new()
	_demo_sec.name = "PortDemographicsSection"
	_demo_sec.mouse_filter = Control.MOUSE_FILTER_PASS
	_demo_sec.add_theme_constant_override("separation", 3)
	_body_vb.add_child(_demo_sec)

	var demo_top := HBoxContainer.new()
	demo_top.mouse_filter = Control.MOUSE_FILTER_PASS
	demo_top.add_theme_constant_override("separation", 4)
	_demo_sec.add_child(demo_top)

	var demo_cap := Label.new()
	demo_cap.text = "階層分佈"
	demo_cap.mouse_filter = Control.MOUSE_FILTER_PASS
	demo_cap.add_theme_font_size_override("font_size", 12)
	demo_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	demo_top.add_child(demo_cap)

	_demo_pct_lbl = Label.new()
	_demo_pct_lbl.name = "PortPopPctLabel"
	_demo_pct_lbl.text = "貧 0%　中 0%　精 0%　富 0%"
	_demo_pct_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_demo_pct_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_demo_pct_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_demo_pct_lbl.add_theme_font_size_override("font_size", 12)
	_demo_pct_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_demo_pct_lbl)
	demo_top.add_child(_demo_pct_lbl)

	_demo_bar = PopRatioBar.new()
	_demo_bar.name = "PortPopRatioBar"
	_demo_sec.add_child(_demo_bar)

	var demo_leg := HBoxContainer.new()
	demo_leg.name = "PortPopClassIconRow"
	demo_leg.mouse_filter = Control.MOUSE_FILTER_PASS
	demo_leg.add_theme_constant_override("separation", 6)
	_demo_sec.add_child(demo_leg)

	_demo_class_slots.clear()
	var pop_cls_defs: Array = [
		["poor", "PortPopPoor", "UI_Icon_Class_Poor", "貧民"],
		["middle", "PortPopMiddle", "UI_Icon_Class_Middle", "中產"],
		["elite", "PortPopElite", "UI_Icon_Class_Elite", "精英"],
		["rich", "PortPopRich", "UI_Icon_Class_Rich", "富戶"],
	]
	for pcd_v in pop_cls_defs:
		var pcd: Array = pcd_v as Array
		var ck: String = String(pcd[0])
		var pair := HBoxContainer.new()
		pair.name = "%sPair" % String(pcd[1])
		pair.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pair.mouse_filter = Control.MOUSE_FILTER_PASS
		pair.add_theme_constant_override("separation", 2)
		demo_leg.add_child(pair)

		var ic := TextureRect.new()
		ic.name = "%sIcon" % String(pcd[1])
		ic.texture = _assets.get_scaled_icon_texture(String(pcd[2]), 18)
		ic.custom_minimum_size = Vector2(18.0, 18.0)
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ic.add_to_group("ui_decorative")
		pair.add_child(ic)

		var cnt_l := Label.new()
		cnt_l.name = "%sCountLabel" % String(pcd[1])
		cnt_l.text = "0"
		cnt_l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		cnt_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cnt_l.add_theme_font_size_override("font_size", 12)
		cnt_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_numeric_font(cnt_l)
		pair.add_child(cnt_l)

		_demo_class_slots[ck] = {"pair": pair, "icon": ic, "label": cnt_l, "name_zh": String(pcd[3])}

	# 2b. 公開特產圖示列（非機密靜態資訊，全 18 港皆顯）
	_spec_row = HFlowContainer.new()
	_spec_row.name = "SpecialtyIconsRow"
	_spec_row.add_theme_constant_override("h_separation", 6)
	_spec_row.add_theme_constant_override("v_separation", 4)
	_body_vb.add_child(_spec_row)

	# 3. 公開急單摘要卡（嚴守戰爭迷霧：僅在允許查閱急單之港口顯示；港市捷徑鈕僅對可即時進港港口顯示）
	_urgent_box = PanelContainer.new()
	_urgent_box.name = "UrgentOrderSection"
	_urgent_box.visible = false
	_urgent_box.add_theme_stylebox_override("panel", _card_sb)
	_body_vb.add_child(_urgent_box)

	var urg_vb := VBoxContainer.new()
	urg_vb.add_theme_constant_override("separation", 4)
	_urgent_box.add_child(urg_vb)

	var urg_hdr_hb := HBoxContainer.new()
	urg_hdr_hb.add_theme_constant_override("separation", 6)
	urg_vb.add_child(urg_hdr_hb)

	var urg_ic := TextureRect.new()
	urg_ic.texture = _assets.get_scaled_icon_texture("UI_Icon_City_UrgentOrder", 18)
	urg_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	urg_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	urg_ic.custom_minimum_size = Vector2(18.0, 18.0)
	urg_ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	urg_ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	urg_ic.add_to_group("ui_decorative")
	urg_hdr_hb.add_child(urg_ic)

	_urgent_hdr_lbl = Label.new()
	_urgent_hdr_lbl.name = "UrgentOrderHeaderLabel"
	_urgent_hdr_lbl.text = "公開急單（0）"
	_urgent_hdr_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_urgent_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_urgent_hdr_lbl.add_theme_font_size_override("font_size", 13)
	_urgent_hdr_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	urg_hdr_hb.add_child(_urgent_hdr_lbl)

	_btn_urgent_market = Button.new()
	_btn_urgent_market.name = "BtnUrgentMarket"
	_btn_urgent_market.text = "前往港市"
	_btn_urgent_market.custom_minimum_size = Vector2(82.0, 28.0)
	_btn_urgent_market.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_urgent_market.focus_mode = Control.FOCUS_NONE
	_btn_urgent_market.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_urgent_market, [8, 2])
	UIMotion.attach_button_feedback(_btn_urgent_market)
	_btn_urgent_market.pressed.connect(_on_market_pressed)
	urg_hdr_hb.add_child(_btn_urgent_market)

	_urgent_items_lbl = Label.new()
	_urgent_items_lbl.name = "UrgentOrderItemsLabel"
	_urgent_items_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_urgent_items_lbl.add_theme_font_size_override("font_size", 12)
	_urgent_items_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_urgent_items_lbl)
	urg_vb.add_child(_urgent_items_lbl)

	_urgent_note_lbl = Label.new()
	_urgent_note_lbl.name = "UrgentOrderNoteLabel"
	_urgent_note_lbl.text = "運抵該港市集賣出即自動優先交單"
	_urgent_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_urgent_note_lbl.add_theme_font_size_override("font_size", 12)
	_urgent_note_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	urg_vb.add_child(_urgent_note_lbl)

	# 4. 駐港船隊標籤區（升級版主副牌）
	_add_clean_section_header(_body_vb, "駐港船隊", _assets.color_of("bronze_dark"))

	_fleets_box = VBoxContainer.new()
	_fleets_box.name = "DockedFleetsBox"
	_fleets_box.add_theme_constant_override("separation", 6)
	_body_vb.add_child(_fleets_box)

	# 5. 底部行動列（常駐底部不隨中段捲動；支援「派船前往」「港市交易」「進入城內」）
	_bot_div = UIInkDivider.new()
	_bot_div.setup(_assets, 8, 2)
	_root_vb.add_child(_bot_div)

	_act_row = HBoxContainer.new()
	_act_row.name = "PortActionRow"
	_act_row.add_theme_constant_override("separation", 6)
	_root_vb.add_child(_act_row)

	_btn_depart = Button.new()
	_btn_depart.name = "BtnDepartToPort"
	_btn_depart.text = "派船前往"
	_btn_depart.visible = false
	_btn_depart.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_depart.custom_minimum_size = Vector2(0.0, ENTER_BTN_HEIGHT)
	_btn_depart.focus_mode = Control.FOCUS_NONE
	_btn_depart.clip_text = true
	_btn_depart.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_btn_depart.add_theme_font_override("font", _tb.bold_font())
	_btn_depart.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_depart, [6, 4], "compact")
	UIMotion.attach_button_feedback(_btn_depart)
	_btn_depart.pressed.connect(_on_depart_pressed)
	_act_row.add_child(_btn_depart)

	_btn_market = Button.new()
	_btn_market.name = "BtnOpenPortMarket"
	_btn_market.text = "港市交易"
	_btn_market.visible = false
	_btn_market.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_market.custom_minimum_size = Vector2(0.0, ENTER_BTN_HEIGHT)
	_btn_market.focus_mode = Control.FOCUS_NONE
	_btn_market.add_theme_font_override("font", _tb.bold_font())
	_btn_market.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_market, [6, 4], "compact")
	UIMotion.attach_button_feedback(_btn_market)
	_btn_market.pressed.connect(_on_market_pressed)
	_act_row.add_child(_btn_market)

	_btn_enter_city = Button.new()
	_btn_enter_city.name = "BtnEnterCity"
	_btn_enter_city.text = "進入城內"
	_btn_enter_city.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_enter_city.custom_minimum_size = Vector2(0.0, ENTER_BTN_HEIGHT)
	_btn_enter_city.focus_mode = Control.FOCUS_NONE
	_btn_enter_city.add_theme_font_override("font", _tb.bold_font())
	_btn_enter_city.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_enter_city, [6, 4], "compact")
	UIMotion.attach_button_feedback(_btn_enter_city)
	_btn_enter_city.pressed.connect(_on_enter_city_pressed)
	_act_row.add_child(_btn_enter_city)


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
		ch.queue_free()


func set_selected_fleet_id(fleet_id: String) -> void:
	if _selected_fleet_id != fleet_id:
		_selected_fleet_id = fleet_id
		_last_render_sig = ""
		if visible:
			refresh()


func _resolve_selected_fleet_docked_port() -> String:
	if _session == null or not _session.is_ready() or _session.world() == null:
		return ""
	var fid: String = _selected_fleet_id
	var reg = _session.world().fleet_registry()
	var fl = reg.get_fleet(fid) if not fid.is_empty() else null
	if fl == null:
		var all_pf: Array = _session.all_player_fleets()
		if not all_pf.is_empty():
			fl = all_pf[0]
	if fl == null or fl.current_port_id == null:
		return ""
	if fl.status != Fleet.STATUS_DOCKED:
		return ""
	return String(fl.current_port_id)


func open_for_port(port_id: String) -> void:
	if port_id.is_empty():
		close_popup()
		return
	if _port_id != port_id:
		_last_render_sig = ""
	_port_id = port_id
	UIMotion.open_modal(self, null, UIMotion.is_instant())
	refresh()


func close_popup() -> void:
	var was_open: bool = visible or not _port_id.is_empty()
	_port_id = ""
	_last_render_sig = ""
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


func _ensure_fleet_static_nodes() -> void:
	var ivory_fg: Color = _assets.color_of("hud_text_ivory")
	if _fleet_fog_lbl == null:
		_fleet_fog_lbl = Label.new()
		_fleet_fog_lbl.name = "FogOfWarHintLabel"
		_fleet_fog_lbl.text = "請先派本號船隊停泊此港，即可進城並於商棧開立分棧"
		_fleet_fog_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_fleet_fog_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_fleet_fog_lbl.custom_minimum_size.x = maxf(160.0, float(_assets.port_popup_width()) - float(POPUP_PAD_PX) * 2.0)
		_fleet_fog_lbl.add_theme_font_size_override("font_size", 13)
		_fleet_fog_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_fleet_fog_lbl.visible = false
		_fleets_box.add_child(_fleet_fog_lbl)
	if _fleet_none_lbl == null:
		_fleet_none_lbl = Label.new()
		_fleet_none_lbl.text = "目前無我方船隊停泊"
		_fleet_none_lbl.add_theme_font_size_override("font_size", 13)
		_fleet_none_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_fleet_none_lbl.visible = false
		_fleets_box.add_child(_fleet_none_lbl)
	if _merchant_badge == null:
		_merchant_badge = PanelContainer.new()
		_merchant_badge.custom_minimum_size = Vector2(0.0, MERCHANT_BADGE_H)
		_merchant_badge.add_theme_stylebox_override("panel", _merchant_badge_sb)
		_merchant_badge.visible = false
		_fleets_box.add_child(_merchant_badge)
		_merchant_lbl = Label.new()
		_merchant_lbl.name = "MerchantFleetSummary"
		_merchant_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_merchant_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_merchant_lbl.add_theme_font_size_override("font_size", 12)
		_merchant_lbl.add_theme_color_override("font_color", ivory_fg)
		_tb.apply_numeric_font(_merchant_lbl)
		_merchant_badge.add_child(_merchant_lbl)


func _ensure_spec_chip_slot(idx: int) -> Dictionary:
	while _spec_chip_pool.size() <= idx:
		var chip := PanelContainer.new()
		chip.add_theme_stylebox_override("panel", _card_sb)
		var chip_hb := HBoxContainer.new()
		chip_hb.add_theme_constant_override("separation", 4)
		chip.add_child(chip_hb)
		var g_ic := TextureRect.new()
		g_ic.custom_minimum_size = Vector2(20.0, 20.0)
		g_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		g_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		g_ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		g_ic.add_to_group("ui_decorative")
		chip_hb.add_child(g_ic)
		var g_lbl := Label.new()
		g_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		g_lbl.add_theme_font_size_override("font_size", 12)
		g_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		chip_hb.add_child(g_lbl)
		_spec_row.add_child(chip)
		_spec_chip_pool.append({"chip": chip, "icon": g_ic, "lbl": g_lbl, "gid": ""})
	return _spec_chip_pool[idx] as Dictionary


func _ensure_fleet_btn_slot(idx: int) -> Dictionary:
	var gold_fg: Color = _assets.color_of("hud_silver_gold")
	var ivory_fg: Color = _assets.color_of("hud_text_ivory")
	while _fleet_btn_pool.size() <= idx:
		var slot: Dictionary = {"fid": ""}
		var f_btn := Button.new()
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
		f_btn.pressed.connect(func() -> void:
			var tfid: String = String(slot.get("fid", ""))
			if not tfid.is_empty():
				fleet_selected_requested.emit(tfid))
		_fleets_box.add_child(f_btn)
		if _merchant_badge != null:
			_fleets_box.move_child(f_btn, _merchant_badge.get_index())
		slot["btn"] = f_btn
		_fleet_btn_pool.append(slot)
	return _fleet_btn_pool[idx] as Dictionary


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
	var short_txt: String = ("實質 %s（基 %s）" % [eff_txt, base_txt]) if base_txt == eff_txt else ("實質 %s（基 %s，%s）" % [eff_txt, base_txt, disc_txt])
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
	if not visible or _port_id.is_empty() or _session == null or not _session.is_ready():
		return
	var data: Dictionary = _session.build_port_info_popup_data(_port_id)
	if data.is_empty():
		return

	var city_zh: String = String(data.get("name_zh", _port_id))
	var can_enter: bool = bool(data.get("can_enter_city", true))
	var intel_status_txt: String = String(data.get("intel_status_text", ""))
	var urgents: Array = data.get("urgent_orders", [])
	var has_wh: bool = bool(data.get("has_player_warehouse", false))
	var is_mayor: bool = bool(data.get("is_player_mayor", false))
	var gtitle_zh: String = String(data.get("governor_title_zh", "特許商首"))
	var gov_txt: String = String(data.get("local_polity_label", data.get("gov_name_zh", "自由港")))
	var circle_txt: String = String(data.get("trade_circle_name_zh", "—"))
	var depth_txt: String = String(data.get("depth_label", "淺水港"))
	var tax_info: Dictionary = _resolve_port_tax_info(_port_id, String(data.get("tax_text", "2%")))
	var tax_eff: String = String(tax_info.get("effective_pct_text", String(data.get("tax_text", "2%"))))
	var tax_base: String = String(tax_info.get("base_pct_text", tax_eff))
	var tax_txt: String = ("%s（基 %s）" % [tax_eff, tax_base]) if tax_eff != tax_base else ("%s（原稅）" % tax_base)
	var tax_tip: String = String(tax_info.get("tooltip_text", ""))
	var pop_txt: String = String(data.get("population_text", "市舶舊錄")).replace("/", "　").replace("／", "　").replace("|", "　").replace("｜", "　")
	var pop_total: int = int(data.get("pop_total", data.get("population", 0)))
	var pop_poor: int = int(data.get("pop_poor", 0))
	var pop_mid: int = int(data.get("pop_middle", 0))
	var pop_rich: int = int(data.get("pop_rich", 0))
	var pop_elite: int = int(data.get("pop_elite", 0))
	var pop_rich_only: int = int(data.get("pop_rich_only", maxi(0, pop_rich - pop_elite)))
	var pop_poor_pct: int = int(data.get("pop_poor_pct", 0))
	var pop_mid_pct: int = int(data.get("pop_mid_pct", data.get("pop_middle_pct", 0)))
	var pop_rich_only_pct: int = int(data.get("pop_rich_only_pct", data.get("pop_rich_pct", 0)))
	var pop_elite_pct: int = int(data.get("pop_elite_pct", 0))
	var freshness_txt: String = String(data.get("freshness_text", "即時" if can_enter else "市舶舊錄"))
	if intel_status_txt.is_empty():
		intel_status_txt = freshness_txt
	var sy_txt: String = String(data.get("shipyard_tier_zh", "小型船塢"))
	var st_txt: String = ""
	var st_tip: String = ""
	if _standing_lbl != null:
		var st_info: Dictionary = _session.player_circle_standing_info(_port_id)
		var st_disp: Dictionary = _format_standing_display(st_info, tax_eff)
		st_txt = String(st_disp.get("text", ""))
		st_tip = String(st_disp.get("tooltip", ""))
	var specs: Array = data.get("specialty_goods", []) as Array
	var p_fleets: Array = data.get("docked_player_fleets", [])
	var m_cnt: int = int(data.get("docked_merchant_count", -1))

	var sel_docked_port: String = _resolve_selected_fleet_docked_port()
	var urg_sig: PackedStringArray = PackedStringArray()
	for u_v in urgents:
		if urg_sig.size() >= 5:
			break
		urg_sig.append(String((u_v as Dictionary).get("display_text", "")))
	var sig_parts: PackedStringArray = PackedStringArray([
		_port_id, city_zh, "1" if can_enter else "0", intel_status_txt,
		str(urgents.size()), ";".join(urg_sig), "1" if has_wh else "0", "1" if is_mayor else "0",
		gtitle_zh, gov_txt, circle_txt, depth_txt, tax_txt, tax_tip, pop_txt,
		"%d:%d:%d:%d:%d" % [pop_total, pop_poor, pop_mid, pop_rich_only, pop_elite],
		sy_txt, st_txt, st_tip, str(m_cnt),
		sel_docked_port,
	])
	for sg_v in specs:
		var sg_d: Dictionary = sg_v as Dictionary
		sig_parts.append("s:" + String(sg_d.get("good_id", "")))
	for pf_v in p_fleets:
		var pf_d: Dictionary = pf_v as Dictionary
		sig_parts.append("f:%s=%s" % [String(pf_d.get("fleet_id", "")), String(pf_d.get("display_name", ""))])
	var new_sig: String = "|".join(sig_parts)
	if new_sig == _last_render_sig:
		var cur_vp: Vector2 = get_viewport_rect().size
		if cur_vp != _last_vp_size:
			_clamp_to_viewport()
		return
	_last_render_sig = new_sig

	if _plaque != null:
		_plaque.set_title(city_zh, intel_status_txt)
		var status_icons: Array = []
		if has_wh:
			status_icons.append({
				"id": "warehouse",
				"icon_key": "UI_Icon_City_Warehouse",
				"tooltip": "本號已於此港設立商棧",
			})
		if not urgents.is_empty():
			var tip_lines: PackedStringArray = PackedStringArray(["本港現有 %d 項公開急單：" % urgents.size()])
			var tip_cap: int = mini(urgents.size(), 5)
			for ui in range(tip_cap):
				var ud: Dictionary = urgents[ui] as Dictionary
				var m_lbl: String = String(ud.get("standing_mult_text", ""))
				var m_sfx: String = ("　%s" % m_lbl) if not m_lbl.is_empty() else ""
				tip_lines.append("%s 尚缺 %s 件（每件收購 %s 兩%s）" % [
					String(ud.get("name_zh", "")),
					String(ud.get("qty_text", "0")),
					String(ud.get("unit_price_text", "0.00")),
					m_sfx,
				])
			if urgents.size() > tip_cap:
				tip_lines.append("另有 %d 項急單" % (urgents.size() - tip_cap))
			status_icons.append({
				"id": "urgent",
				"icon_key": "UI_Icon_City_UrgentOrder",
				"tooltip": "\n".join(tip_lines),
			})
		if can_enter and is_mayor:
			status_icons.append({
				"id": "governor",
				"icon_key": "UI_Icon_City_Governor",
				"tooltip": "本號現任本港%s" % gtitle_zh,
			})
		_plaque.set_status_icons(status_icons, 22)

	var fleet_at_this_port: bool = (not sel_docked_port.is_empty() and sel_docked_port == _port_id)
	var fleet_at_other_port: bool = (not sel_docked_port.is_empty() and sel_docked_port != _port_id)
	var has_any_docked: bool = not p_fleets.is_empty()
	var can_open_market: bool = fleet_at_this_port or has_any_docked or has_wh
	if _btn_depart != null:
		_btn_depart.visible = fleet_at_other_port
		_btn_depart.disabled = false
		_btn_depart.tooltip_text = "派當前選中船隊自%s啟航前往%s" % [_session.node_name_zh(sel_docked_port), city_zh] if fleet_at_other_port else ""
	if _btn_market != null:
		_btn_market.visible = can_open_market
		_btn_market.disabled = false
		_btn_market.tooltip_text = "開啟%s港市雙價交易" % city_zh
	var btn_pad_h: int = 4 if (fleet_at_other_port and can_open_market) else 6
	if _btn_depart != null:
		_tb.style_primary_button(_btn_depart, [btn_pad_h, 4], "compact")
	if _btn_market != null:
		_tb.style_secondary_button(_btn_market, [btn_pad_h, 4], "compact")
	_btn_enter_city.text = "進入城內"
	_btn_enter_city.disabled = not can_enter
	_btn_enter_city.tooltip_text = "" if can_enter else "請先派本號船隊停泊此港，即可進城並於商棧開立分棧"
	if fleet_at_other_port:
		_tb.style_secondary_button(_btn_enter_city, [btn_pad_h, 4], "compact")
	else:
		_tb.style_primary_button(_btn_enter_city, [btn_pad_h, 4], "compact")
	UIMotion.sync_button_state(_btn_enter_city)
	var gov_merged: String = gov_txt if (circle_txt.is_empty() or circle_txt == "—") else ("%s\n%s" % [gov_txt, circle_txt])
	_gov_lbl.text = gov_merged
	var gov_tip: String = "管轄政權：%s\n所屬商圈：%s" % [gov_txt, circle_txt]
	_gov_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_gov_lbl.tooltip_text = gov_tip
	if _gov_lbl.get_parent() != null and _gov_lbl.get_parent().get_parent() is Control:
		(_gov_lbl.get_parent().get_parent() as Control).tooltip_text = gov_tip
	_depth_lbl.text = depth_txt
	_tax_lbl.text = tax_txt
	_tax_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_tax_lbl.tooltip_text = tax_tip
	if _tax_lbl.get_parent() != null and _tax_lbl.get_parent().get_parent() is Control:
		(_tax_lbl.get_parent().get_parent() as Control).tooltip_text = tax_tip
	_pop_lbl.text = pop_txt
	var pop_tip: String = "總人口 %s 人　貧民 %s　中產 %s　精英 %s　富戶 %s　時效 %s" % [
		_session.format_int_comma(pop_total),
		_session.format_int_comma(pop_poor),
		_session.format_int_comma(pop_mid),
		_session.format_int_comma(pop_elite),
		_session.format_int_comma(pop_rich_only),
		freshness_txt,
	]
	_pop_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_pop_lbl.tooltip_text = pop_tip
	if _pop_lbl.get_parent() != null and _pop_lbl.get_parent().get_parent() is Control:
		(_pop_lbl.get_parent().get_parent() as Control).tooltip_text = pop_tip
	if _demo_bar != null:
		_demo_bar.set_counts(pop_poor, pop_mid, pop_rich_only, pop_total, pop_elite)
		_demo_bar.tooltip_text = pop_tip
	if _demo_pct_lbl != null:
		_demo_pct_lbl.text = "貧 %d%%　中 %d%%　精 %d%%　富 %d%%" % [pop_poor_pct, pop_mid_pct, pop_elite_pct, pop_rich_only_pct]
		_demo_pct_lbl.tooltip_text = pop_tip
	var cls4_vals: Dictionary = {
		"poor": pop_poor,
		"middle": pop_mid,
		"elite": pop_elite,
		"rich": pop_rich_only,
	}
	var cls4_pcts: Dictionary = {
		"poor": pop_poor_pct,
		"middle": pop_mid_pct,
		"elite": pop_elite_pct,
		"rich": pop_rich_only_pct,
	}
	for ck_v in ["poor", "middle", "elite", "rich"]:
		var ck: String = String(ck_v)
		if not _demo_class_slots.has(ck):
			continue
		var sd: Dictionary = _demo_class_slots[ck] as Dictionary
		var pair_n: HBoxContainer = sd["pair"] as HBoxContainer
		var cnt_n: Label = sd["label"] as Label
		var nm_zh: String = String(sd["name_zh"])
		var cv: int = int(cls4_vals.get(ck, 0))
		var cpct: int = int(cls4_pcts.get(ck, 0))
		cnt_n.text = _session.format_int_comma(cv)
		pair_n.tooltip_text = "%s %s 人（佔 %d%%）\n%s" % [nm_zh, _session.format_int_comma(cv), cpct, pop_tip]
	if _demo_sec != null:
		_demo_sec.tooltip_text = pop_tip
	_shipyard_lbl.text = sy_txt
	if _standing_lbl != null:
		_standing_lbl.text = st_txt
		_standing_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		_standing_lbl.tooltip_text = st_tip
		if _standing_lbl.get_parent() != null and _standing_lbl.get_parent().get_parent() is Control:
			(_standing_lbl.get_parent().get_parent() as Control).tooltip_text = st_tip

	# 公開急單摘要卡（嚴守戰爭迷霧：無急單或不可查閱則隱藏；港市捷徑僅對可即時進港港口顯示）
	if _urgent_box != null:
		var show_urgent: bool = (can_enter and not urgents.is_empty())
		_urgent_box.visible = show_urgent
		if show_urgent:
			_urgent_hdr_lbl.text = "公開急單（%d）" % urgents.size()
			var u_lines: PackedStringArray = PackedStringArray()
			var u_cap: int = mini(urgents.size(), 2)
			for ui in range(u_cap):
				var ud2: Dictionary = urgents[ui] as Dictionary
				u_lines.append("%s %s 件　每件 %s 兩" % [
					String(ud2.get("name_zh", "")),
					String(ud2.get("qty_text", "0")),
					String(ud2.get("unit_price_text", "0.00")),
				])
			if urgents.size() > u_cap:
				u_lines.append("另有 %d 項急單" % (urgents.size() - u_cap))
			_urgent_items_lbl.text = "\n".join(u_lines)
			_urgent_note_lbl.text = "運抵該港市集賣出即自動優先交單"
			if _btn_urgent_market != null:
				_btn_urgent_market.visible = can_open_market
				_btn_urgent_market.tooltip_text = "開啟%s港市雙價交易以優先交單" % city_zh
	if _spec_row != null:
		for si in range(specs.size()):
			var sg: Dictionary = specs[si] as Dictionary
			var gid: String = String(sg.get("good_id", ""))
			var sp_name: String = String(sg.get("name_zh", ""))
			var slot: Dictionary = _ensure_spec_chip_slot(si)
			var chip: PanelContainer = slot["chip"] as PanelContainer
			chip.visible = true
			chip.tooltip_text = "特產：%s" % sp_name
			if String(slot.get("gid", "")) != gid:
				slot["gid"] = gid
				(slot["icon"] as TextureRect).texture = _assets.get_good_texture(gid)
			(slot["lbl"] as Label).text = sp_name
		for si_hide in range(specs.size(), _spec_chip_pool.size()):
			((_spec_chip_pool[si_hide] as Dictionary)["chip"] as PanelContainer).visible = false

	_ensure_fleet_static_nodes()
	if not can_enter:
		_fleet_fog_lbl.text = "請先派本號船隊停泊此港，即可進城並於商棧開立分棧"
		_fleet_fog_lbl.visible = true
		_fleet_none_lbl.visible = false
		_merchant_badge.visible = false
		for slot_v in _fleet_btn_pool:
			((slot_v as Dictionary)["btn"] as Button).visible = false
		_clamp_to_viewport()
		call_deferred("_clamp_to_viewport")
		return

	_fleet_fog_lbl.visible = false
	_fleet_none_lbl.visible = p_fleets.is_empty()
	for fi in range(p_fleets.size()):
		var pf: Dictionary = p_fleets[fi] as Dictionary
		var fid: String = String(pf.get("fleet_id", ""))
		var fslot: Dictionary = _ensure_fleet_btn_slot(fi)
		fslot["fid"] = fid
		var f_btn: Button = fslot["btn"] as Button
		f_btn.name = "BtnPortFleet_%s" % fid
		f_btn.text = String(pf.get("display_name", fid))
		f_btn.visible = true
	for fi_hide in range(p_fleets.size(), _fleet_btn_pool.size()):
		((_fleet_btn_pool[fi_hide] as Dictionary)["btn"] as Button).visible = false

	if m_cnt >= 0:
		_merchant_badge.visible = true
		_merchant_lbl.text = "往來商船隊（%d）" % m_cnt
	else:
		_merchant_badge.visible = false

	_clamp_to_viewport()
	call_deferred("_clamp_to_viewport")


func _format_standing_display(st_info: Dictionary, fallback_tax_eff: String) -> Dictionary:
	if st_info.is_empty():
		return {"text": "商引無階（%s）" % fallback_tax_eff, "tooltip": ""}
	var tier: int = clampi(int(st_info.get("tier", 0)), 0, STANDING_SHORT_NAMES.size() - 1)
	var short_tier_zh: String = String(st_info.get("short_tier_name_zh", STANDING_SHORT_NAMES[tier]))
	var pts: int = int(st_info.get("reputation_points", 0))
	var next_pts: int = int(st_info.get("next_tier_points", -1))
	var pts_to_next: int = int(st_info.get("points_to_next", maxi(0, next_pts - pts) if next_pts >= 0 else 0))
	var txt: String = ""
	if next_pts >= 0 and tier < STANDING_SHORT_NAMES.size() - 1:
		var next_tier_zh: String = STANDING_SHORT_NAMES[tier + 1]
		txt = "商引%s（%s）\n距%s尚差 %s 點" % [
			short_tier_zh,
			_session.format_int_comma(pts),
			next_tier_zh,
			_session.format_int_comma(pts_to_next),
		]
	else:
		txt = "商引%s（%s，已臻頂階）" % [short_tier_zh, _session.format_int_comma(pts)]
	var th_d: Dictionary = st_info.get("tier_thresholds_points", {}) as Dictionary
	var t2_pts: int = int(th_d.get("2", th_d.get(2, 350)))
	var earn_guide: String = "跨港成交納稅、交付港口急單、自動航線結算皆可累積商引，達二階（%s 點）即可於所屬商圈興建工坊與民居" % _session.format_int_comma(t2_pts)
	var base_tip: String = String(st_info.get("standing_formula_tooltip", ""))
	var full_tip: String = earn_guide if base_tip.is_empty() else (base_tip + "\n" + earn_guide)
	return {"text": txt, "tooltip": full_tip}


func _on_viewport_size_changed() -> void:
	if visible:
		_clamp_to_viewport()


func _clamp_to_viewport() -> void:
	if _assets == null or _root_vb == null or _body_scroll == null or _body_gutter == null or _body_vb == null:
		return
	var vp: Vector2 = get_viewport_rect().size
	if vp.x <= 1.0 or vp.y <= 1.0:
		vp = Vector2(1920.0, 1080.0)
	_last_vp_size = vp
	var compact: bool = vp.y <= COMPACT_VP_H_THRESHOLD
	var pad_px: int = POPUP_PAD_COMPACT_PX if compact else POPUP_PAD_PX
	var sep_px: int = 5 if compact else 8
	if _popup_sb != null:
		_popup_sb.content_margin_left = float(pad_px)
		_popup_sb.content_margin_top = float(pad_px)
		_popup_sb.content_margin_right = float(pad_px)
		_popup_sb.content_margin_bottom = float(pad_px)
	_root_vb.add_theme_constant_override("separation", sep_px)
	_body_vb.add_theme_constant_override("separation", sep_px)
	if _fleet_fog_lbl != null:
		_fleet_fog_lbl.custom_minimum_size.x = 0.0

	var px: float = float(_assets.port_popup_x())
	var py: float = float(_assets.port_popup_y())
	var pw: float = float(_assets.port_popup_width())
	var top_h: float = float(_assets.hud_topbar_height())
	var sb_w: float = float(_assets.fleet_sidebar_width())
	var max_left: float = maxf(VIEWPORT_MARGIN_PX, vp.x - sb_w - VIEWPORT_MARGIN_PX - pw)
	var left: float = clampf(px, VIEWPORT_MARGIN_PX, max_left)
	var safe_top: float = maxf(top_h + 6.0, (py - 6.0) if compact else py)
	safe_top = minf(safe_top, maxf(VIEWPORT_MARGIN_PX, vp.y - VIEWPORT_MARGIN_PX - 200.0))
	var max_popup_h: float = maxf(200.0, vp.y - VIEWPORT_MARGIN_PX - safe_top)

	var plaque_h: float = _plaque.get_combined_minimum_size().y if _plaque != null else 44.0
	var bot_div_h: float = _bot_div.get_combined_minimum_size().y if _bot_div != null else 10.0
	var act_row_h: float = _act_row.get_combined_minimum_size().y if _act_row != null else ENTER_BTN_HEIGHT
	var fixed_h: float = float(pad_px) * 2.0 + plaque_h + bot_div_h + act_row_h + float(sep_px) * 3.0
	var max_scroll_h: float = maxf(60.0, max_popup_h - fixed_h)

	_body_gutter.add_theme_constant_override("margin_right", 0)
	var content_h: float = _body_vb.get_combined_minimum_size().y
	var needs_scroll: bool = content_h > max_scroll_h + 1.0
	if needs_scroll:
		_body_gutter.add_theme_constant_override("margin_right", SCROLL_GUTTER_PX)
		_body_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		content_h = _body_vb.get_combined_minimum_size().y
	else:
		_body_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var scroll_h: float = minf(content_h, max_scroll_h)
	_body_scroll.custom_minimum_size = Vector2(0.0, scroll_h)
	var popup_h: float = minf(max_popup_h, fixed_h + scroll_h)

	offset_left = left
	offset_top = safe_top
	offset_right = left + pw
	offset_bottom = safe_top + popup_h
	custom_minimum_size = Vector2(pw, 0.0)
	size = Vector2(pw, popup_h)


func _on_enter_city_pressed() -> void:
	if not _port_id.is_empty():
		enter_city_requested.emit(_port_id)


func _on_depart_pressed() -> void:
	if not _port_id.is_empty():
		depart_requested.emit(_port_id)


func _on_market_pressed() -> void:
	if not _port_id.is_empty():
		market_requested.emit(_port_id)


func get_controls() -> Dictionary:
	return {
		"plaque": _plaque,
		"title_label": _title_lbl,
		"gov_label": _gov_lbl,
		"depth_label": _depth_lbl,
		"tax_label": _tax_lbl,
		"pop_label": _pop_lbl,
		"demographics_section": _demo_sec,
		"pop_ratio_bar": _demo_bar,
		"pop_pct_label": _demo_pct_lbl,
		"pop_class_slots": _demo_class_slots,
		"shipyard_label": _shipyard_lbl,
		"standing_label": _standing_lbl,
		"fleets_box": _fleets_box,
		"body_scroll": _body_scroll,
		"btn_depart": _btn_depart,
		"btn_market": _btn_market,
		"btn_urgent_market": _btn_urgent_market,
		"urgent_box": _urgent_box,
		"btn_enter_city": _btn_enter_city,
		"btn_close": _btn_close,
	}
