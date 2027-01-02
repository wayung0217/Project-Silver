extends Control
## G34C REQ-04「舶圈商引總覽」獨立彈窗：
## 1. 單張素底朱絲宣紙框（UIPaperGridFrame 預設無內格線模式），零套娃灰框；
## 2. 上段三欄精簡商引制度導覽（聲望累積、商引晉階、五圈分治，動態讀自 GameSession）；
## 3. 下段五大通商圈商引總覽（右側預留 16px 獨立捲軸軌道，固定 5 槽位 M7-3 池化原地更新）；
## 4. 顯示全五大通商圈 18 港概況（已駐留／設棧港顯示執政狀況，非在場港顯示市舶舊錄提示）。

signal modal_closed()
signal focus_port_requested(city_id: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")

const FRAME_MARGIN_PX: int = 36
const SCROLL_GUTTER_PX: int = 16
const CIRCLE_POOL: int = 5
const PORT_BTN_POOL: int = 8
const CREST_SIZE_PX: int = 44
const SEAL_SIZE_PX: int = 40

const CIRCLE_CREST_KEYS: Dictionary = {
	"circle_ming": "UI_Crest_Circle_Ming",
	"circle_japan": "UI_Crest_Circle_Japan",
	"circle_east_sea": "UI_Crest_Circle_EastSea",
	"circle_nanyang": "UI_Crest_Circle_Nanyang",
	"circle_western": "UI_Crest_Circle_Western",
}
const STANDING_SEAL_KEYS: Dictionary = {
	0: "UI_Seal_Standing_T0_None",
	1: "UI_Seal_Standing_T1_Trader",
	2: "UI_Seal_Standing_T2_Broker",
	3: "UI_Seal_Standing_T3_Chief",
}

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_POS := Color("#1F5E46")
const INK_NEG := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _focus_circle_id: String = ""
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _btn_close: Button = null
var _paper_frame: UIPaperGridFrame = null
var _rules_box: VBoxContainer = null
var _permit_sources_row: HBoxContainer = null
var _permit_source_slots: Dictionary = {}
var _rules_tier_summary_lbl: Label = null
var _scroll: ScrollContainer = null
var _circle_cards: Array[Dictionary] = []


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
	_backdrop.name = "TradeCirclePermitBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.broker_guild_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "TradeCirclePermitModalFrame"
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
	_frame_panel.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	add_child(_frame_panel)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "TradeCirclePermitRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(_root_vbox)

	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "舶圈商引總覽", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "TradeCirclePermitModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseTradeCirclePermitModal"
		_btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	_paper_frame = UIPaperGridFrame.new()
	_paper_frame.name = "TradeCirclePermitPaperFrame"
	_paper_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_paper_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_paper_frame.clip_contents = true
	_paper_frame.setup(_assets, _tb, [], false)
	_root_vbox.add_child(_paper_frame)

	var body_vb: VBoxContainer = _paper_frame.body_container()
	body_vb.add_theme_constant_override("separation", 10)

	# 上段：精簡單行「商引四大來源」圖標列 ＋ 1 行極簡晉階摘要（直接落墨素宣紙，無套娃灰框，M7-3 預建固定槽位）
	_rules_box = VBoxContainer.new()
	_rules_box.name = "TradeCircleRulesBox"
	_rules_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rules_box.add_theme_constant_override("separation", 6)
	body_vb.add_child(_rules_box)

	_permit_sources_row = HBoxContainer.new()
	_permit_sources_row.name = "PermitSourcesIconRow"
	_permit_sources_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_permit_sources_row.add_theme_constant_override("separation", 24)
	_rules_box.add_child(_permit_sources_row)

	var source_defs: Array = [
		["market_tax", "PermitSourceMarketTax", "UI_Icon_Permit_MarketTax", "跨港納稅", "跨港買賣納稅即時累積該商圈商引，稅額越高加點越多"],
		["urgent_order", "PermitSourceUrgentOrder", "UI_Icon_Permit_UrgentOrder", "官府急單", "交付港口急單獲 2 倍商引加成，救荒急單加成更高"],
		["auto_route", "PermitSourceAutoRoute", "UI_Icon_Permit_AutoRoute", "自動航線", "商隊跑自動航線每次成交結算皆會累積對應商圈商引"],
		["pirate_bounty", "PermitSourcePirateBounty", "UI_Icon_Permit_PirateBounty", "剿寇懸賞", "清剿海域海寇並回報懸賞可獲該商圈商引"],
	]
	_permit_source_slots.clear()
	for sd_v in source_defs:
		var sd: Array = sd_v as Array
		var s_key: String = String(sd[0])
		var slot_hb := _make_permit_source_item(
			_permit_sources_row,
			String(sd[1]),
			String(sd[2]),
			String(sd[3]),
			String(sd[4])
		)
		_permit_source_slots[s_key] = slot_hb

	_rules_tier_summary_lbl = Label.new()
	_rules_tier_summary_lbl.name = "PermitTierSummaryLabel"
	_rules_tier_summary_lbl.text = "五圈獨立核算　達二階（350 點）解鎖建坊立居，逐階享港稅減免與商首競逐"
	_rules_tier_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rules_tier_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rules_tier_summary_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_rules_tier_summary_lbl.add_theme_font_size_override("font_size", 12)
	_rules_tier_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_rules_tier_summary_lbl)
	_rules_box.add_child(_rules_tier_summary_lbl)

	var sec_div := UIInkDivider.new()
	sec_div.setup(_assets, 8, 2)
	body_vb.add_child(sec_div)

	# 下段：五大通商圈商引總覽（右側預留 16px 獨立捲軸安全軌道，固定 5 槽位 M7-3 池化）
	_scroll = ScrollContainer.new()
	_scroll.name = "TradeCirclesPermitScroll"
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.clip_contents = true
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body_vb.add_child(_scroll)

	var list_vb := VBoxContainer.new()
	list_vb.name = "TradeCirclesPermitList"
	list_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_vb.add_theme_constant_override("separation", 6)
	_tb.wrap_scroll_content(_scroll, list_vb, SCROLL_GUTTER_PX)

	_circle_cards.clear()
	for i in range(CIRCLE_POOL):
		var div_before: UIInkDivider = null
		if i > 0:
			div_before = UIInkDivider.new()
			div_before.setup(_assets, 8, 2)
			list_vb.add_child(div_before)

		var row_vb := VBoxContainer.new()
		row_vb.name = "TradeCircleRow_%d" % i
		row_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row_vb.add_theme_constant_override("separation", 6)
		list_vb.add_child(row_vb)

		var top_hb := HBoxContainer.new()
		top_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		top_hb.add_theme_constant_override("separation", 12)
		row_vb.add_child(top_hb)

		var crest := TextureRect.new()
		crest.name = "CircleCrest_%d" % i
		crest.custom_minimum_size = Vector2(float(CREST_SIZE_PX), float(CREST_SIZE_PX))
		crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		crest.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
		crest.add_to_group("ui_decorative")
		top_hb.add_child(crest)

		var seal := TextureRect.new()
		seal.name = "CircleTierSeal_%d" % i
		seal.custom_minimum_size = Vector2(float(SEAL_SIZE_PX), float(SEAL_SIZE_PX))
		seal.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		seal.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		seal.mouse_filter = Control.MOUSE_FILTER_IGNORE
		seal.add_to_group("ui_decorative")
		top_hb.add_child(seal)

		var head_vb := VBoxContainer.new()
		head_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		head_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		head_vb.add_theme_constant_override("separation", 2)
		top_hb.add_child(head_vb)

		var title_hb := HBoxContainer.new()
		title_hb.add_theme_constant_override("separation", 10)
		head_vb.add_child(title_hb)

		var nm_l := Label.new()
		nm_l.name = "CircleName_%d" % i
		nm_l.text = "—"
		nm_l.add_theme_font_override("font", _tb.bold_font())
		nm_l.add_theme_font_size_override("font_size", 16)
		nm_l.add_theme_color_override("font_color", INK_DARK)
		title_hb.add_child(nm_l)

		var focus_l := Label.new()
		focus_l.name = "CircleFocusTag_%d" % i
		focus_l.text = "目前關注"
		focus_l.visible = false
		focus_l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		focus_l.add_theme_font_override("font", _tb.bold_font())
		focus_l.add_theme_font_size_override("font_size", 12)
		focus_l.add_theme_color_override("font_color", INK_NEG)
		title_hb.add_child(focus_l)

		var meta_l := Label.new()
		meta_l.name = "CircleMeta_%d" % i
		meta_l.text = "稅率係數 1.00 倍　原稅　已設棧（0）"
		meta_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		meta_l.add_theme_font_size_override("font_size", 13)
		meta_l.add_theme_color_override("font_color", INK_SUB)
		_tb.apply_numeric_font(meta_l)
		head_vb.add_child(meta_l)

		var thr_l := Label.new()
		thr_l.name = "CircleThreshold_%d" % i
		thr_l.text = "現有 0 點　晉階 50 點"
		thr_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		thr_l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		thr_l.add_theme_font_size_override("font_size", 13)
		thr_l.add_theme_color_override("font_color", INK_BRONZE)
		_tb.apply_bold_numeric_font(thr_l)
		top_hb.add_child(thr_l)

		var prog_bar := UIPhysicalBar.new()
		prog_bar.name = "CirclePermitBar_%d" % i
		prog_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		prog_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "0 點", "", 16, false, 96)
		row_vb.add_child(prog_bar)

		var ports_flow := HFlowContainer.new()
		ports_flow.name = "CirclePortsFlow_%d" % i
		ports_flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ports_flow.add_theme_constant_override("h_separation", 8)
		ports_flow.add_theme_constant_override("v_separation", 6)
		row_vb.add_child(ports_flow)

		var port_btns: Array[Button] = []
		var port_targets: Array[String] = []
		for j in range(PORT_BTN_POOL):
			var pbtn := Button.new()
			pbtn.name = "BtnCirclePort_%d_%d" % [i, j]
			pbtn.text = "—"
			pbtn.visible = false
			pbtn.focus_mode = Control.FOCUS_NONE
			pbtn.custom_minimum_size = Vector2(78.0, 30.0)
			pbtn.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_secondary_button(pbtn, [10, 3])
			UIMotion.attach_button_feedback(pbtn)
			var cap_i: int = i
			var cap_j: int = j
			pbtn.pressed.connect(func() -> void: _on_port_button_pressed(cap_i, cap_j))
			ports_flow.add_child(pbtn)
			port_btns.append(pbtn)
			port_targets.append("")

		_circle_cards.append({
			"divider": div_before,
			"row": row_vb,
			"crest": crest,
			"crest_key": "",
			"seal": seal,
			"seal_key": "",
			"name": nm_l,
			"focus_tag": focus_l,
			"meta": meta_l,
			"threshold": thr_l,
			"bar": prog_bar,
			"ports_flow": ports_flow,
			"port_btns": port_btns,
			"port_targets": port_targets,
			"circle_id": "",
		})


func _make_permit_source_item(parent: HBoxContainer, item_name: String, icon_key: String, title_txt: String, tip_txt: String) -> HBoxContainer:
	var hb := HBoxContainer.new()
	hb.name = item_name
	hb.add_theme_constant_override("separation", 6)
	hb.mouse_filter = Control.MOUSE_FILTER_PASS
	hb.tooltip_text = tip_txt
	parent.add_child(hb)

	var ic := TextureRect.new()
	ic.texture = _assets.get_scaled_icon_texture(icon_key, 24)
	ic.custom_minimum_size = Vector2(24.0, 24.0)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ic.add_to_group("ui_decorative")
	hb.add_child(ic)

	var lb := Label.new()
	lb.text = title_txt
	lb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lb.add_theme_font_override("font", _tb.bold_font())
	lb.add_theme_font_size_override("font_size", 14)
	lb.add_theme_color_override("font_color", INK_DARK)
	hb.add_child(lb)
	return hb


func _on_port_button_pressed(circle_idx: int, port_idx: int) -> void:
	if circle_idx < 0 or circle_idx >= _circle_cards.size():
		return
	var targets: Array = _circle_cards[circle_idx].get("port_targets", []) as Array
	if port_idx < 0 or port_idx >= targets.size():
		return
	var cid: String = String(targets[port_idx])
	if cid.is_empty():
		return
	focus_port_requested.emit(cid)
	close_modal()


func open_modal(focus_circle_id: String = "") -> void:
	_focus_circle_id = focus_circle_id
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
	if not visible or _session == null or not _session.is_ready():
		return

	_refresh_rules_summary()

	var circles: Array = _session.build_broker_guild_trade_circles()
	_last_data["trade_circles"] = circles
	_last_data["focus_circle_id"] = _focus_circle_id

	for i in range(_circle_cards.size()):
		var c: Dictionary = _circle_cards[i]
		var row_vb: VBoxContainer = c["row"] as VBoxContainer
		var div_before: UIInkDivider = c.get("divider", null) as UIInkDivider
		if i >= circles.size():
			row_vb.visible = false
			if div_before != null:
				div_before.visible = false
			continue
		row_vb.visible = true
		if div_before != null:
			div_before.visible = true

		var d: Dictionary = circles[i] as Dictionary
		var cid: String = String(d.get("circle_id", ""))
		c["circle_id"] = cid
		var is_focused: bool = (not _focus_circle_id.is_empty()) and (cid == _focus_circle_id)

		var tier: int = clampi(int(d.get("tier", 0)), 0, 3)
		var tier_name_zh: String = String(d.get("tier_name_zh", "無階商戶"))
		var pts: int = int(d.get("points", 0))
		var next_pts: int = int(d.get("next_points", 50))
		var is_max_t: bool = bool(d.get("is_max_tier", tier >= 3))
		var pct: int = clampi(int(d.get("progress_pct", 100 if is_max_t else 0)), 0, 100)
		var tax_mult_txt: String = String(d.get("tax_multiplier_text", "1.00 倍"))
		var tax_disc_zh: String = String(d.get("tax_discount_zh", "原稅"))
		var priv_txt: String = String(d.get("privileges_text", "基礎通商"))
		var wh_txt: String = String(d.get("warehouse_count_text", "已設棧（0）"))
		var next_thr_txt: String = String(d.get("next_threshold_text", ""))
		if next_thr_txt.is_empty():
			next_thr_txt = (
				"現有 %s 點　已臻頂階" % _session.format_int_comma(pts)
				if is_max_t
				else "現有 %s 點　晉階 %s 點" % [_session.format_int_comma(pts), _session.format_int_comma(next_pts)]
			)

		var crest_key: String = String(CIRCLE_CREST_KEYS.get(cid, "UI_Crest_Circle_Ming"))
		if String(c.get("crest_key", "")) != crest_key:
			(c["crest"] as TextureRect).texture = _assets.get_texture(crest_key)
			c["crest_key"] = crest_key
		var seal_key: String = String(STANDING_SEAL_KEYS.get(tier, "UI_Seal_Standing_T0_None"))
		if String(c.get("seal_key", "")) != seal_key:
			(c["seal"] as TextureRect).texture = _assets.get_texture(seal_key)
			c["seal_key"] = seal_key

		var nm_l: Label = c["name"] as Label
		nm_l.text = String(d.get("name_zh", cid))
		nm_l.add_theme_color_override("font_color", INK_NEG if is_focused else INK_DARK)
		(c["focus_tag"] as Label).visible = is_focused

		(c["meta"] as Label).text = "%s　稅率係數 %s　%s　%s　%s" % [
			tier_name_zh,
			tax_mult_txt,
			tax_disc_zh,
			wh_txt,
			priv_txt,
		]
		var thr_l: Label = c["threshold"] as Label
		thr_l.text = next_thr_txt
		thr_l.add_theme_color_override("font_color", INK_POS if is_max_t else INK_BRONZE)

		var bar: UIPhysicalBar = c["bar"] as UIPhysicalBar
		var bar_val_txt: String = "已臻頂階" if is_max_t else ("%s 點" % _session.format_int_comma(pts))
		var bar_tip: String = next_thr_txt
		bar.set_value(pct, bar_val_txt, bar_tip)

		var members: Array = d.get("members", []) as Array
		var port_btns: Array = c["port_btns"] as Array
		var port_targets: Array = c["port_targets"] as Array
		for j in range(port_btns.size()):
			var pbtn: Button = port_btns[j] as Button
			if j >= members.size():
				pbtn.visible = false
				port_targets[j] = ""
				continue
			pbtn.visible = true
			var m: Dictionary = members[j] as Dictionary
			var port_id: String = String(m.get("city_id", ""))
			var port_nm: String = String(m.get("name_zh", port_id))
			var is_live: bool = bool(m.get("is_live", false))
			var head_txt: String = String(m.get("head_text", "市舶舊錄"))
			port_targets[j] = port_id
			if is_live:
				pbtn.text = "%s（%s）" % [port_nm, head_txt]
				pbtn.tooltip_text = "%s　%s　點擊定位至海港" % [port_nm, head_txt]
			else:
				pbtn.text = port_nm
				pbtn.tooltip_text = "%s　未駐船　點擊定位至海港" % port_nm


func _refresh_rules_summary() -> void:
	var rules: Dictionary = {}
	if _session != null and _session.has_method("build_trade_circle_rules_summary"):
		var fetched: Variant = _session.call("build_trade_circle_rules_summary")
		if fetched is Dictionary:
			rules = fetched as Dictionary
	_last_data["rules_summary"] = rules

	var div_txt: String = String(rules.get("divisor_taels_text", "300"))
	var w_or_txt: String = String(rules.get("w_official_routine_text", "2"))
	var w_oe_txt: String = String(rules.get("w_official_emergency_text", "4"))
	var full_tip: String = String(rules.get("full_tooltip", "")).replace("。", "")

	var t_map: Dictionary = rules.get("tier_thresholds_points", {}) as Dictionary
	var t1: int = int(t_map.get("1", t_map.get(1, 50)))
	var t2: int = int(t_map.get("2", t_map.get(2, 350)))
	var t3: int = int(t_map.get("3", t_map.get(3, 1200)))

	if _permit_source_slots.has("market_tax"):
		(_permit_source_slots["market_tax"] as HBoxContainer).tooltip_text = "跨港買賣納稅即時累積該商圈商引，每滿 %s 兩稅額積一點" % div_txt
	if _permit_source_slots.has("urgent_order"):
		(_permit_source_slots["urgent_order"] as HBoxContainer).tooltip_text = "交付港口急單獲 %s 倍商引加成，救荒急單享 %s 倍加成" % [w_or_txt, w_oe_txt]
	if _permit_source_slots.has("auto_route"):
		(_permit_source_slots["auto_route"] as HBoxContainer).tooltip_text = "商隊跑自動航線每次成交結算皆會累積對應商圈商引"
	if _permit_source_slots.has("pirate_bounty"):
		(_permit_source_slots["pirate_bounty"] as HBoxContainer).tooltip_text = "清剿海域海寇並回報懸賞可獲該商圈商引"

	if _rules_tier_summary_lbl != null:
		_rules_tier_summary_lbl.text = "五圈獨立核算　達二階（%s 點）解鎖建坊立居，逐階享港稅減免與商首競逐" % _session.format_int_comma(t2)
		var tier_tip: String = "一階（%s 點）可設商棧　二階（%s 點）可置產與造艦　三階（%s 點）可競逐特許商首" % [
			_session.format_int_comma(t1),
			_session.format_int_comma(t2),
			_session.format_int_comma(t3),
		]
		if not full_tip.is_empty():
			_rules_tier_summary_lbl.tooltip_text = "%s\n%s" % [tier_tip, full_tip]
		else:
			_rules_tier_summary_lbl.tooltip_text = tier_tip


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_last_data() -> Dictionary:
	return _last_data


func get_controls() -> Dictionary:
	return {
		"frame": _frame_panel,
		"frame_panel": _frame_panel,
		"root_vbox": _root_vbox,
		"plaque": _plaque,
		"title_label": _title_lbl,
		"rules_box": _rules_box,
		"permit_sources_row": _permit_sources_row,
		"permit_source_slots": _permit_source_slots,
		"tier_summary_label": _rules_tier_summary_lbl,
		"circle_cards": _circle_cards,
		"scroll": _scroll,
		"btn_close": _btn_close,
	}
