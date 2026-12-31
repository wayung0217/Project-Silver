extends Control
## G9C Stage 3「牙行商會總館三分頁彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 分頁一「天下供需與價位統計」：掛載共用 MacroStatsTableView（公簿 / 私簿 / 公私差）；
## 2. 分頁二「四海貨價與急單明細」：三子視圖（按貨品比價 / 按海港查閱 / 已知海港急單榜），
##    開局直出全 18 港基準商情（時效顯示 即時 / 市舶舊錄 / N 日前），十三要衝風聞錄維持目擊傳聞制，零 OptionButton、零 UIBeadGauge；
## 3. 分頁三「海疆海寇風聞」：【十三要衝海寇風聞錄】（嚴格非全知，獨立寬裕呈現）；
## 4. 全動態列與切換鈕採 M7-3 物件池原地更新，跨 Tick 絕不拆毀重建，全捲軸預留 16px 安全軌道。

signal modal_closed()
signal open_autoroute_requested(buy_city_id: String, sell_city_id: String, good_id: String)
signal focus_port_requested(city_id: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const MacroStatsTableView = preload("res://ui/world_map/macro_stats_table_view.gd")

const TAB_MACRO: int = 0
const TAB_DETAILS: int = 1
const TAB_CIRCLES: int = 2
const TAB_PROPERTY_ACQ: int = 3

# 兼容既有外部呼叫常數別名
const TAB_ARBITRAGE: int = TAB_MACRO
const TAB_BUY_ORDERS: int = TAB_DETAILS
const TAB_OVERVIEW: int = TAB_CIRCLES

const SUB_BY_GOOD: int = 0
const SUB_BY_PORT: int = 1
const SUB_ORDERS: int = 2

const TAB_LABELS: PackedStringArray = [
	"天下供需與價位統計",
	"四海貨價與急單明細",
	"海疆海寇風聞",
	"產權洽購",
]

const FRAME_MARGIN_PX: int = 36
const SCROLL_GUTTER_PX: int = 16
const ROW_H_PX: int = 34
const ROW_SEP_PX: int = 2
const INITIAL_ORDER_POOL: int = 12
const INITIAL_ACQ_POOL: int = 12
const CHOKEPOINT_POOL: int = 13

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_POS := Color("#1F5E46")
const INK_NEG := Color("#8E261E")
const INK_STALE := Color("#6E4E34")
const INK_BRONZE := Color("#6E5229")

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _active_tab: int = TAB_MACRO
var _details_subview: int = SUB_BY_GOOD
var _observer_port_id: String = ""
var _selected_good_id: String = ""
var _selected_port_id: String = ""
var _order_good_filter: String = ""
var _acq_kind_filter: String = ""
var _acq_port_id: String = ""
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _btn_close: Button = null
var _tab_bar: UITabBar = null
var _tab_buttons: Array = []

# 分頁一：宏觀統計共用表
var _page_macro: VBoxContainer = null
var _macro_table: MacroStatsTableView = null

# 分頁二：四海明細三子視圖
var _page_details: VBoxContainer = null
var _subview_bar: UITabBar = null
var _sub_by_good: VBoxContainer = null
var _sub_by_port: VBoxContainer = null
var _sub_orders: VBoxContainer = null

var _good_chips: Dictionary = {}
var _by_good_title_lbl: Label = null
var _by_good_rows: Array[Dictionary] = []

var _port_chips: Dictionary = {}
var _port_hdr_polity_lbl: Label = null
var _port_hdr_depth_lbl: Label = null
var _port_hdr_tax_lbl: Label = null
var _port_hdr_spec_lbl: Label = null
var _port_hdr_src_lbl: Label = null
var _by_port_rows: Array[Dictionary] = []

var _order_filter_chips: Dictionary = {}
var _order_count_lbl: Label = null
var _order_empty_lbl: Label = null
var _order_rows_vbox: VBoxContainer = null
var _order_rows: Array[Dictionary] = []
var _order_row_targets: Array[String] = []
var _order_focus_buttons: Array[Button] = []

# 分頁三：十三要衝海寇風聞（商圈商引已獨立為頂欄「舶圈商引總覽」彈窗）
var _page_circles: VBoxContainer = null
var _cp_rows: Array[Dictionary] = []
var _circle_cards: Array[Dictionary] = []

# 分頁四：產權洽購（僅限已有駐船或本號商棧之港口）
var _page_property_acq: VBoxContainer = null
var _acq_protection_lbl: Label = null
var _acq_kind_chips: Dictionary = {}
var _acq_port_chips: Dictionary = {}
var _acq_count_lbl: Label = null
var _acq_empty_box: VBoxContainer = null
var _acq_empty_lbl: Label = null
var _acq_status_lbl: Label = null
var _acq_rows_vbox: VBoxContainer = null
var _acq_rows: Array[Dictionary] = []
var _acq_row_targets: Array[Dictionary] = []

var _row_sb_empty: StyleBoxEmpty = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_init_row_styles()
	_build_ui()


func _init_row_styles() -> void:
	_row_sb_empty = StyleBoxEmpty.new()
	_row_sb_empty.content_margin_left = 8
	_row_sb_empty.content_margin_right = 8
	_row_sb_empty.content_margin_top = 3
	_row_sb_empty.content_margin_bottom = 3


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "BrokerGuildBackdrop"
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
	_frame_panel.name = "BrokerGuildModalFrame"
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
	_root_vbox.name = "BrokerGuildRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "牙行商會總館", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "BrokerGuildModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseBrokerGuildModal"
		_btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	_tab_bar = UITabBar.new()
	_tab_bar.name = "BrokerGuildMainTabBar"
	_tab_bar.custom_minimum_size = Vector2(920.0, 38.0)
	_tab_bar.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_tab_bar.setup(_assets, _tb, [
		{"id": "macro", "label": TAB_LABELS[0]},
		{"id": "details", "label": TAB_LABELS[1]},
		{"id": "circles", "label": TAB_LABELS[2]},
		{"id": "property_acq", "label": TAB_LABELS[3]},
	], 0, false, 38, 12)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	_root_vbox.add_child(_tab_bar)
	_tab_buttons = _tab_bar.get_buttons()
	for i in range(_tab_buttons.size()):
		(_tab_buttons[i] as Button).name = "BtnGuildTab_%d" % i

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 6, 0)
	_root_vbox.add_child(top_div)

	var pages_host := Control.new()
	pages_host.name = "BrokerGuildPagesHost"
	pages_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pages_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pages_host.clip_contents = true
	_root_vbox.add_child(pages_host)

	_build_tab_macro(pages_host)
	_build_tab_details(pages_host)
	_build_tab_circles(pages_host)
	_build_tab_property_acq(pages_host)


func _make_cell_lbl(txt: String, ratio: float, align_mode: HorizontalAlignment, fsz: int, col: Color, is_num: bool = false) -> Label:
	var l := Label.new()
	l.text = txt
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.size_flags_stretch_ratio = ratio
	l.horizontal_alignment = align_mode
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	l.add_theme_font_size_override("font_size", maxi(12, fsz))
	l.add_theme_color_override("font_color", col)
	if is_num:
		_tb.apply_numeric_font(l)
	return l


func _make_table_header(parent: Control, cols: Array) -> void:
	var top_d := UIInkDivider.new()
	top_d.setup(_assets, 4, 0)
	parent.add_child(top_d)

	var hm := MarginContainer.new()
	hm.add_theme_constant_override("margin_left", 8)
	hm.add_theme_constant_override("margin_right", 8 + SCROLL_GUTTER_PX)
	parent.add_child(hm)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	hm.add_child(hb)

	for c_v in cols:
		var c: Dictionary = c_v as Dictionary
		var l: Label = _make_cell_lbl(
			String(c["title"]),
			float(c.get("ratio", 1.0)),
			int(c.get("align", HORIZONTAL_ALIGNMENT_LEFT)) as HorizontalAlignment,
			13,
			INK_DARK
		)
		l.add_theme_font_override("font", _tb.bold_font())
		var tip_s: String = String(c.get("tooltip", ""))
		if not tip_s.is_empty():
			l.mouse_filter = Control.MOUSE_FILTER_PASS
			l.tooltip_text = tip_s
		hb.add_child(l)

	var bot_d := UIInkDivider.new()
	bot_d.setup(_assets, 4, 0)
	parent.add_child(bot_d)


func _make_gutter_scroll(parent: Control, scroll_name: String) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.name = scroll_name
	sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	parent.add_child(sc)

	var pad := MarginContainer.new()
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_right", SCROLL_GUTTER_PX)
	sc.add_child(pad)

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", ROW_SEP_PX)
	pad.add_child(vb)
	return vb


func _make_chip_button(text_val: String, node_name: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text_val
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(56.0, 32.0)
	b.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(b, [10, 4], "regular")
	UIMotion.attach_button_feedback(b)
	b.pressed.connect(cb)
	return b


func _set_chip_active(btn: Button, is_active: bool) -> void:
	if btn == null:
		return
	if is_active:
		_tb.style_primary_button(btn, [10, 4], "bold")
	else:
		_tb.style_secondary_button(btn, [10, 4], "regular")


# ---------------------------------------------------------------- 分頁一：宏觀統計

func _build_tab_macro(host: Control) -> void:
	_page_macro = VBoxContainer.new()
	_page_macro.name = "PageMacroStats"
	_page_macro.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	host.add_child(_page_macro)

	_macro_table = MacroStatsTableView.new()
	_macro_table.name = "GuildMacroStatsTable"
	_macro_table.setup(_assets, _tb, true, MacroStatsTableView.SCOPE_PORT)
	_macro_table.state_changed.connect(func(_sc: String, _pd: String, _st: String) -> void: _refresh_tab_macro())
	_page_macro.add_child(_macro_table)


# ---------------------------------------------------------------- 分頁二：四海明細

func _build_tab_details(host: Control) -> void:
	_page_details = VBoxContainer.new()
	_page_details.name = "PageDetails"
	_page_details.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_details.add_theme_constant_override("separation", 8)
	_page_details.visible = false
	host.add_child(_page_details)

	_subview_bar = UITabBar.new()
	_subview_bar.name = "DetailsSubViewTabBar"
	_subview_bar.custom_minimum_size = Vector2(520.0, 34.0)
	_subview_bar.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_subview_bar.setup(_assets, _tb, [
		{"id": "by_good", "label": "按貨品比價"},
		{"id": "by_port", "label": "按海港查閱"},
		{"id": "orders", "label": "已知海港急單榜"},
	], 0, true, 34, 12)
	_subview_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_details_subview(idx))
	_page_details.add_child(_subview_bar)

	var sub_host := Control.new()
	sub_host.name = "DetailsSubHost"
	sub_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sub_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_details.add_child(sub_host)

	_build_sub_by_good(sub_host)
	_build_sub_by_port(sub_host)
	_build_sub_orders(sub_host)


func _build_sub_by_good(host: Control) -> void:
	_sub_by_good = VBoxContainer.new()
	_sub_by_good.name = "SubByGood"
	_sub_by_good.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_by_good.add_theme_constant_override("separation", 8)
	host.add_child(_sub_by_good)

	var chips := HFlowContainer.new()
	chips.name = "GoodChipsFlow"
	chips.add_theme_constant_override("h_separation", 6)
	chips.add_theme_constant_override("v_separation", 5)
	_sub_by_good.add_child(chips)

	_good_chips.clear()
	var goods: Array = _session.active_goods_list() if _session != null else []
	for g_v in goods:
		var g: Dictionary = g_v as Dictionary
		var gid: String = String(g["good_id"])
		var btn: Button = _make_chip_button(String(g.get("name_zh_tw", gid)), "BtnGoodChip_%s" % gid, func() -> void: set_selected_good(gid))
		chips.add_child(btn)
		_good_chips[gid] = btn
		if _selected_good_id.is_empty():
			_selected_good_id = gid

	var frame := UIPaperGridFrame.new()
	frame.name = "ByGoodPaperFrame"
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.clip_contents = true
	frame.setup(_assets, _tb, [], false)
	_sub_by_good.add_child(frame)

	var vb: VBoxContainer = frame.body_container()
	vb.add_theme_constant_override("separation", 4)

	_by_good_title_lbl = Label.new()
	_by_good_title_lbl.text = "各港報價對照"
	_by_good_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_by_good_title_lbl.add_theme_font_size_override("font_size", 14)
	_by_good_title_lbl.add_theme_color_override("font_color", INK_DARK)
	vb.add_child(_by_good_title_lbl)

	_make_table_header(vb, [
		{"title": "港口", "ratio": 0.95, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "水深", "ratio": 0.62, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "特產", "ratio": 0.55, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "來源", "ratio": 0.85, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "需求", "ratio": 0.90, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "參考市價", "ratio": 1.05, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "港存現貨", "ratio": 0.88, "align": HORIZONTAL_ALIGNMENT_RIGHT, "tooltip": "在場顯示實際可購量，舊錄顯示市舶總庫存"},
		{"title": "鮮度", "ratio": 0.80, "align": HORIZONTAL_ALIGNMENT_RIGHT},
	])

	var list_vb: VBoxContainer = _make_gutter_scroll(vb, "ByGoodScroll")
	list_vb.add_theme_constant_override("separation", 0)
	var port_cnt: int = _session.all_city_ids_sorted().size() if _session != null else 18
	_by_good_rows.clear()
	for i in range(port_cnt):
		var rp := PanelContainer.new()
		rp.name = "ByGoodRow_%d" % i
		rp.custom_minimum_size = Vector2(0.0, 26.0)
		rp.mouse_filter = Control.MOUSE_FILTER_PASS
		if (i % 2) == 1:
			rp.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 2, Color(0.90, 0.85, 0.76, 0.44)))
		else:
			rp.add_theme_stylebox_override("panel", _row_sb_empty)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		var l_port := _make_cell_lbl("—", 0.95, HORIZONTAL_ALIGNMENT_LEFT, 14, INK_DARK)
		var l_dep := _make_cell_lbl("—", 0.62, HORIZONTAL_ALIGNMENT_CENTER, 13, INK_SUB)
		var l_spec := _make_cell_lbl("", 0.55, HORIZONTAL_ALIGNMENT_CENTER, 13, INK_NEG)
		var l_src := _make_cell_lbl("—", 0.85, HORIZONTAL_ALIGNMENT_CENTER, 13, INK_SUB)
		var l_dem := _make_cell_lbl("—", 0.90, HORIZONTAL_ALIGNMENT_CENTER, 13, INK_SUB)
		var l_px := _make_cell_lbl("—", 1.05, HORIZONTAL_ALIGNMENT_RIGHT, 14, INK_DARK, true)
		var l_stk := _make_cell_lbl("—", 0.88, HORIZONTAL_ALIGNMENT_RIGHT, 14, INK_DARK, true)
		var l_fresh := _make_cell_lbl("—", 0.80, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_SUB)
		for l in [l_port, l_dep, l_spec, l_src, l_dem, l_px, l_stk, l_fresh]:
			hb.add_child(l)
		rp.add_child(hb)
		list_vb.add_child(rp)
		_by_good_rows.append({
			"panel": rp,
			"port": l_port,
			"dep": l_dep,
			"spec": l_spec,
			"src": l_src,
			"dem": l_dem,
			"px": l_px,
			"stk": l_stk,
			"fresh": l_fresh,
		})


func _build_sub_by_port(host: Control) -> void:
	_sub_by_port = VBoxContainer.new()
	_sub_by_port.name = "SubByPort"
	_sub_by_port.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_by_port.add_theme_constant_override("separation", 8)
	_sub_by_port.visible = false
	host.add_child(_sub_by_port)

	var p_chips := HFlowContainer.new()
	p_chips.name = "PortChipsFlow"
	p_chips.add_theme_constant_override("h_separation", 6)
	p_chips.add_theme_constant_override("v_separation", 5)
	_sub_by_port.add_child(p_chips)

	_port_chips.clear()
	var cids: PackedStringArray = _session.all_city_ids_sorted() if _session != null else PackedStringArray()
	for cid_v in cids:
		var cid: String = String(cid_v)
		var btn: Button = _make_chip_button(_session.node_name_zh(cid), "BtnPortChip_%s" % cid, func() -> void: set_selected_port(cid))
		p_chips.add_child(btn)
		_port_chips[cid] = btn
		if _selected_port_id.is_empty():
			_selected_port_id = cid

	var frame := UIPaperGridFrame.new()
	frame.name = "ByPortPaperFrame"
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.clip_contents = true
	frame.setup(_assets, _tb, [], false)
	_sub_by_port.add_child(frame)

	var vb: VBoxContainer = frame.body_container()
	vb.add_theme_constant_override("separation", 6)

	var hdr_grid := GridContainer.new()
	hdr_grid.name = "PortPublicHeaderGrid"
	hdr_grid.columns = 2
	hdr_grid.add_theme_constant_override("h_separation", 24)
	hdr_grid.add_theme_constant_override("v_separation", 6)
	vb.add_child(hdr_grid)

	_port_hdr_polity_lbl = _make_hdr_card(hdr_grid, "名號與商圈")
	_port_hdr_depth_lbl = _make_hdr_card(hdr_grid, "水文深淺")
	_port_hdr_tax_lbl = _make_hdr_card(hdr_grid, "關稅稅率")
	_port_hdr_spec_lbl = _make_hdr_card(hdr_grid, "公開特產")

	_port_hdr_src_lbl = Label.new()
	_port_hdr_src_lbl.text = "—"
	_port_hdr_src_lbl.add_theme_font_size_override("font_size", 12)
	_port_hdr_src_lbl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(_port_hdr_src_lbl)

	_make_table_header(vb, [
		{"title": "貨品", "ratio": 1.25, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "特產", "ratio": 0.65, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "基準價", "ratio": 1.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "參考市價", "ratio": 1.15, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "港存現貨", "ratio": 0.95, "align": HORIZONTAL_ALIGNMENT_RIGHT, "tooltip": "在場顯示實際可購量，舊錄顯示市舶總庫存"},
		{"title": "鮮度", "ratio": 0.9, "align": HORIZONTAL_ALIGNMENT_RIGHT},
	])

	var list_vb: VBoxContainer = _make_gutter_scroll(vb, "ByPortScroll")
	var good_cnt: int = _session.active_goods_list().size() if _session != null else 20
	_by_port_rows.clear()
	for i in range(good_cnt):
		var rp := PanelContainer.new()
		rp.name = "ByPortRow_%d" % i
		rp.custom_minimum_size = Vector2(0.0, float(ROW_H_PX))
		rp.add_theme_stylebox_override("panel", _row_sb_empty)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		var l_good := _make_cell_lbl("—", 1.25, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK)
		var l_spec := _make_cell_lbl("", 0.65, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_NEG)
		var l_base := _make_cell_lbl("—", 1.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_SUB, true)
		var l_px := _make_cell_lbl("—", 1.15, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_stk := _make_cell_lbl("—", 0.95, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_fresh := _make_cell_lbl("—", 0.9, HORIZONTAL_ALIGNMENT_RIGHT, 12, INK_SUB)
		for l in [l_good, l_spec, l_base, l_px, l_stk, l_fresh]:
			hb.add_child(l)
		rp.add_child(hb)
		list_vb.add_child(rp)
		_by_port_rows.append({
			"panel": rp,
			"good": l_good,
			"spec": l_spec,
			"base": l_base,
			"px": l_px,
			"stk": l_stk,
			"fresh": l_fresh,
		})


func _make_hdr_card(grid: GridContainer, cap_txt: String) -> Label:
	var hb := HBoxContainer.new()
	hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_theme_constant_override("separation", 10)
	grid.add_child(hb)
	var cl := Label.new()
	cl.text = cap_txt
	cl.add_theme_font_size_override("font_size", 12)
	cl.add_theme_color_override("font_color", INK_SUB)
	hb.add_child(cl)
	var vl := Label.new()
	vl.text = "—"
	vl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vl.clip_text = true
	vl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	vl.add_theme_font_override("font", _tb.bold_font())
	vl.add_theme_font_size_override("font_size", 13)
	vl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(vl)
	hb.add_child(vl)
	return vl


func _build_sub_orders(host: Control) -> void:
	_sub_orders = VBoxContainer.new()
	_sub_orders.name = "SubOrders"
	_sub_orders.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_orders.add_theme_constant_override("separation", 8)
	_sub_orders.visible = false
	host.add_child(_sub_orders)

	var flt_row := HBoxContainer.new()
	flt_row.add_theme_constant_override("separation", 10)
	_sub_orders.add_child(flt_row)

	var chips := HFlowContainer.new()
	chips.name = "OrderFilterChipsFlow"
	chips.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chips.add_theme_constant_override("h_separation", 6)
	chips.add_theme_constant_override("v_separation", 5)
	flt_row.add_child(chips)

	_order_filter_chips.clear()
	var btn_all: Button = _make_chip_button("全部", "BtnOrderFilter_all", func() -> void: set_order_good_filter(""))
	chips.add_child(btn_all)
	_order_filter_chips[""] = btn_all
	var goods: Array = _session.active_goods_list() if _session != null else []
	for g_v in goods:
		var g: Dictionary = g_v as Dictionary
		var gid: String = String(g["good_id"])
		var btn: Button = _make_chip_button(String(g.get("name_zh_tw", gid)), "BtnOrderFilter_%s" % gid, func() -> void: set_order_good_filter(gid))
		chips.add_child(btn)
		_order_filter_chips[gid] = btn

	_order_count_lbl = Label.new()
	_order_count_lbl.text = "已知急單（0）"
	_order_count_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_order_count_lbl.add_theme_font_size_override("font_size", 13)
	_order_count_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_numeric_font(_order_count_lbl)
	flt_row.add_child(_order_count_lbl)

	var frame := UIPaperGridFrame.new()
	frame.name = "OrdersPaperFrame"
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.clip_contents = true
	frame.setup(_assets, _tb, [], false)
	_sub_orders.add_child(frame)

	var vb: VBoxContainer = frame.body_container()
	vb.add_theme_constant_override("separation", 4)

	_make_table_header(vb, [
		{"title": "海港", "ratio": 0.9, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "貨品（尚缺）", "ratio": 1.15, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "類別", "ratio": 0.65, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "急單價", "ratio": 1.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "參考毛差", "ratio": 1.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "預估航日", "ratio": 0.8, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "鮮度", "ratio": 0.8, "align": HORIZONTAL_ALIGNMENT_RIGHT},
	])

	_order_rows_vbox = _make_gutter_scroll(vb, "OrdersScroll")
	_order_empty_lbl = Label.new()
	_order_empty_lbl.name = "OrdersEmptyLabel"
	_order_empty_lbl.text = "暫無符合條件之已知海港急單"
	_order_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_order_empty_lbl.add_theme_font_size_override("font_size", 14)
	_order_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_order_rows_vbox.add_child(_order_empty_lbl)

	_order_rows.clear()
	_order_row_targets.clear()
	_order_focus_buttons.clear()
	_ensure_order_pool(INITIAL_ORDER_POOL)


func _ensure_order_pool(needed: int) -> void:
	while _order_rows.size() < needed:
		var idx: int = _order_rows.size()
		var rp := PanelContainer.new()
		rp.name = "OrderRow_%d" % idx
		rp.custom_minimum_size = Vector2(0.0, float(ROW_H_PX + 2))
		rp.add_theme_stylebox_override("panel", _row_sb_empty)
		rp.visible = false
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		var l_port := _make_cell_lbl("—", 0.9, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK)
		var l_good := _make_cell_lbl("—", 1.15, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK, true)
		var l_kind := _make_cell_lbl("—", 0.65, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_BRONZE)
		var l_px := _make_cell_lbl("—", 1.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_mrg := _make_cell_lbl("—", 1.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_POS, true)
		var l_days := _make_cell_lbl("—", 0.8, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_SUB, true)
		var l_fresh := _make_cell_lbl("—", 0.8, HORIZONTAL_ALIGNMENT_RIGHT, 12, INK_SUB)
		for l in [l_port, l_good, l_kind, l_px, l_mrg, l_days, l_fresh]:
			hb.add_child(l)
		rp.add_child(hb)
		_order_rows_vbox.add_child(rp)
		_order_rows.append({
			"panel": rp,
			"port": l_port,
			"good": l_good,
			"kind": l_kind,
			"px": l_px,
			"mrg": l_mrg,
			"days": l_days,
			"fresh": l_fresh,
		})
		_order_row_targets.append("")


# ---------------------------------------------------------------- 分頁三：十三要衝海寇風聞

func _build_tab_circles(host: Control) -> void:
	_page_circles = VBoxContainer.new()
	_page_circles.name = "PageCirclesAndRumors"
	_page_circles.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_circles.add_theme_constant_override("separation", 10)
	_page_circles.visible = false
	host.add_child(_page_circles)

	# 獨立寬裕呈現【十三要衝海寇風聞錄】（嚴格非全知）
	var rumor_frame := UIPaperGridFrame.new()
	rumor_frame.name = "ChokepointRumorsFrame"
	rumor_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rumor_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rumor_frame.clip_contents = true
	rumor_frame.setup(_assets, _tb, [], false)
	_page_circles.add_child(rumor_frame)

	var rv: VBoxContainer = rumor_frame.body_container()
	rv.add_theme_constant_override("separation", 6)

	var hdr_hb := HBoxContainer.new()
	hdr_hb.add_theme_constant_override("separation", 10)
	rv.add_child(hdr_hb)

	var bounty_tex: Texture2D = _assets.get_scaled_icon_texture("UI_Icon_Permit_PirateBounty", 20) if _assets != null else null
	if bounty_tex != null:
		var bounty_icon := TextureRect.new()
		bounty_icon.name = "PirateBountyIcon"
		bounty_icon.texture = bounty_tex
		bounty_icon.custom_minimum_size = Vector2(20.0, 20.0)
		bounty_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bounty_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		bounty_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		bounty_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bounty_icon.add_to_group("ui_decorative")
		hdr_hb.add_child(bounty_icon)

	var r_title := Label.new()
	r_title.text = "十三要衝海寇風聞錄"
	r_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	r_title.add_theme_font_override("font", _tb.bold_font())
	r_title.add_theme_font_size_override("font_size", 16)
	r_title.add_theme_color_override("font_color", INK_DARK)
	hdr_hb.add_child(r_title)

	var r_hint := Label.new()
	r_hint.text = "共 13 處海上要衝　僅收錄酒館傳聞與親歷戰報"
	r_hint.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	r_hint.add_theme_font_size_override("font_size", 14)
	r_hint.add_theme_color_override("font_color", INK_SUB)
	hdr_hb.add_child(r_hint)

	var r_sub := Label.new()
	r_sub.text = "依三級迷霧動態更新：親歷戰報與酒館打探者始載海寇風聞，無傳聞者維持平靜記錄"
	r_sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	r_sub.add_theme_font_size_override("font_size", 14)
	r_sub.add_theme_color_override("font_color", INK_DARK)
	rv.add_child(r_sub)

	_make_table_header(rv, [
		{"title": "海上要衝", "ratio": 0.9, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "相鄰海道", "ratio": 1.35, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "近況風聞", "ratio": 1.65, "align": HORIZONTAL_ALIGNMENT_LEFT},
	])

	var cp_list_vb: VBoxContainer = _make_gutter_scroll(rv, "ChokepointRumorsScroll")
	cp_list_vb.add_theme_constant_override("separation", 0)
	_cp_rows.clear()
	for i in range(CHOKEPOINT_POOL):
		var rp := PanelContainer.new()
		rp.name = "ChokepointRow_%d" % i
		rp.custom_minimum_size = Vector2(0.0, 32.0)
		if (i % 2) == 1:
			rp.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 3, Color(0.90, 0.85, 0.76, 0.56)))
		else:
			rp.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 3, Color(0.95, 0.92, 0.86, 0.28)))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 12)
		var l_nm := _make_cell_lbl("—", 0.9, HORIZONTAL_ALIGNMENT_LEFT, 16, INK_DARK)
		l_nm.add_theme_font_override("font", _tb.bold_font())
		var l_nbr := _make_cell_lbl("—", 1.5, HORIZONTAL_ALIGNMENT_LEFT, 15, INK_DARK)
		var l_st := _make_cell_lbl("未有風聞", 1.5, HORIZONTAL_ALIGNMENT_LEFT, 15, INK_SUB)
		for l in [l_nm, l_nbr, l_st]:
			hb.add_child(l)
		rp.add_child(hb)
		cp_list_vb.add_child(rp)
		_cp_rows.append({"panel": rp, "name": l_nm, "nbr": l_nbr, "status": l_st})
	var cp_end_div := UIInkDivider.new()
	cp_end_div.setup(_assets, 10, 2)
	cp_list_vb.add_child(cp_end_div)

	var cp_stat_row := HBoxContainer.new()
	cp_stat_row.name = "ChokepointSummaryRow"
	cp_stat_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cp_stat_row.add_theme_constant_override("separation", 24)
	cp_list_vb.add_child(cp_stat_row)
	for c_cap in ["海上要衝總數", "海寇風聞海域", "尚無風聞海域"]:
		var cvb := VBoxContainer.new()
		cvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cvb.alignment = BoxContainer.ALIGNMENT_CENTER
		cvb.add_theme_constant_override("separation", 2)
		var cl := Label.new()
		cl.text = c_cap
		cl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		cl.add_theme_font_size_override("font_size", 13)
		cl.add_theme_color_override("font_color", INK_SUB)
		cvb.add_child(cl)
		var vl := Label.new()
		vl.name = "CpStat_%s" % c_cap
		vl.text = "—"
		vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		vl.add_theme_font_size_override("font_size", 18)
		vl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_bold_numeric_font(vl)
		cvb.add_child(vl)
		cp_stat_row.add_child(cvb)

	var cp_end_div2 := UIInkDivider.new()
	cp_end_div2.setup(_assets, 10, 2)
	cp_list_vb.add_child(cp_end_div2)

	var cp_foot_lbl := Label.new()
	cp_foot_lbl.text = "海疆十三要衝皆按三級迷霧更新，未親歷或無酒館傳聞者不予妄斷，可赴各港酒館打探"
	cp_foot_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	cp_foot_lbl.add_theme_font_size_override("font_size", 14)
	cp_foot_lbl.add_theme_color_override("font_color", INK_SUB)
	cp_list_vb.add_child(cp_foot_lbl)

	# 商圈商引總覽已獨立移至頂欄「舶圈商引總覽」彈窗，保留相容空陣列鍵
	_circle_cards.clear()


# ---------------------------------------------------------------- 分頁四：產權洽購（受迷霧保護＋永久護產公告）

func _build_tab_property_acq(host: Control) -> void:
	_page_property_acq = VBoxContainer.new()
	_page_property_acq.name = "PagePropertyAcq"
	_page_property_acq.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_property_acq.add_theme_constant_override("separation", 8)
	_page_property_acq.visible = false
	host.add_child(_page_property_acq)

	# 永久產權保護宣告橫幅
	var protect_banner := PanelContainer.new()
	protect_banner.name = "PropertyProtectionBanner"
	protect_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	protect_banner.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, Color(0.90, 0.94, 0.88, 1.0)))
	_page_property_acq.add_child(protect_banner)

	var pb_hb := HBoxContainer.new()
	pb_hb.add_theme_constant_override("separation", 10)
	protect_banner.add_child(pb_hb)

	var wh_acq_tex: Texture2D = _assets.get_scaled_icon_texture("UI_Icon_City_Warehouse", 20) if _assets != null else null
	if wh_acq_tex != null:
		var wh_acq_icon := TextureRect.new()
		wh_acq_icon.name = "PropertyAcqWarehouseIcon"
		wh_acq_icon.texture = wh_acq_tex
		wh_acq_icon.custom_minimum_size = Vector2(20.0, 20.0)
		wh_acq_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		wh_acq_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		wh_acq_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		wh_acq_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		wh_acq_icon.add_to_group("ui_decorative")
		pb_hb.add_child(wh_acq_icon)

	var seal := UISealBadge.new()
	seal.setup(_assets, _tb, "護產", 34)
	seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pb_hb.add_child(seal)

	var pb_vb := VBoxContainer.new()
	pb_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pb_vb.add_theme_constant_override("separation", 2)
	pb_hb.add_child(pb_vb)

	_acq_protection_lbl = Label.new()
	_acq_protection_lbl.name = "PropertyProtectionLabel"
	_acq_protection_lbl.text = "本號名下工坊與民宅受永久產權保護，同行商號不得強購"
	_acq_protection_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_acq_protection_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_protection_lbl.add_theme_font_size_override("font_size", 14)
	_acq_protection_lbl.add_theme_color_override("font_color", INK_POS)
	pb_vb.add_child(_acq_protection_lbl)

	var protect_sub := Label.new()
	protect_sub.text = "僅列已有我方駐船或商棧之港口可洽購同行與公產"
	protect_sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	protect_sub.add_theme_font_size_override("font_size", 12)
	protect_sub.add_theme_color_override("font_color", INK_SUB)
	pb_vb.add_child(protect_sub)

	# 篩選列：產業類別 + 計數
	var flt_row := HBoxContainer.new()
	flt_row.add_theme_constant_override("separation", 10)
	_page_property_acq.add_child(flt_row)

	var kind_hb := HBoxContainer.new()
	kind_hb.name = "AcqKindChipsBox"
	kind_hb.add_theme_constant_override("separation", 6)
	flt_row.add_child(kind_hb)

	_acq_kind_chips.clear()
	for spec in [
		{"id": "", "label": "全部"},
		{"id": "workshop", "label": "工坊"},
		{"id": "housing", "label": "民宅"},
	]:
		var kid: String = String(spec["id"])
		var kb: Button = _make_chip_button(
			String(spec["label"]),
			"BtnAcqKind_%s" % (kid if not kid.is_empty() else "all"),
			func() -> void: set_acq_kind_filter(kid)
		)
		kind_hb.add_child(kb)
		_acq_kind_chips[kid] = kb

	var flt_sp := Control.new()
	flt_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	flt_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	flt_row.add_child(flt_sp)

	_acq_count_lbl = Label.new()
	_acq_count_lbl.name = "AcqCountLabel"
	_acq_count_lbl.text = "可洽購產業（0）"
	_acq_count_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_acq_count_lbl.add_theme_font_size_override("font_size", 13)
	_acq_count_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_numeric_font(_acq_count_lbl)
	flt_row.add_child(_acq_count_lbl)

	# 預池化港口切換鈕（M7-3：僅顯示玩家目前有駐船或商棧之港口）
	var p_chips := HFlowContainer.new()
	p_chips.name = "AcqPortChipsFlow"
	p_chips.add_theme_constant_override("h_separation", 6)
	p_chips.add_theme_constant_override("v_separation", 5)
	_page_property_acq.add_child(p_chips)

	_acq_port_chips.clear()
	var cids: PackedStringArray = _session.all_city_ids_sorted() if _session != null else PackedStringArray()
	for cid_v in cids:
		var cid: String = String(cid_v)
		var btn: Button = _make_chip_button(_session.node_name_zh(cid), "BtnAcqPortChip_%s" % cid, func() -> void: set_acq_port_id(cid))
		btn.visible = false
		p_chips.add_child(btn)
		_acq_port_chips[cid] = btn

	var frame := UIPaperGridFrame.new()
	frame.name = "PropertyAcqPaperFrame"
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.clip_contents = true
	frame.setup(_assets, _tb, [], false)
	_page_property_acq.add_child(frame)

	var vb: VBoxContainer = frame.body_container()
	vb.add_theme_constant_override("separation", 4)

	_make_table_header(vb, [
		{"title": "類別", "ratio": 0.55, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "物業名稱與地段", "ratio": 1.45, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "原主產籍", "ratio": 0.95, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "估值標籤", "ratio": 0.75, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "洽購總價", "ratio": 0.90, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "操作", "ratio": 0.65, "align": HORIZONTAL_ALIGNMENT_CENTER},
	])

	_acq_rows_vbox = _make_gutter_scroll(vb, "PropertyAcqScroll")
	_acq_empty_box = VBoxContainer.new()
	_acq_empty_box.name = "PropertyAcqEmptyBox"
	_acq_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_acq_empty_box.add_theme_constant_override("separation", 8)
	_acq_rows_vbox.add_child(_acq_empty_box)

	var acq_empty_tex := TextureRect.new()
	acq_empty_tex.name = "PropertyAcqEmptyVignette"
	acq_empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_DeedBox")
	acq_empty_tex.custom_minimum_size = Vector2(148.0, 148.0)
	acq_empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	acq_empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	acq_empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	acq_empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	acq_empty_tex.add_to_group("ui_decorative")
	_acq_empty_box.add_child(acq_empty_tex)

	_acq_empty_lbl = Label.new()
	_acq_empty_lbl.name = "PropertyAcqEmptyLabel"
	_acq_empty_lbl.text = "本港暫無符合條件之可洽購同行或公產物業"
	_acq_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_acq_empty_lbl.add_theme_font_size_override("font_size", 14)
	_acq_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_acq_empty_box.add_child(_acq_empty_lbl)

	_acq_rows.clear()
	_acq_row_targets.clear()
	_ensure_acq_pool(INITIAL_ACQ_POOL)

	_acq_status_lbl = Label.new()
	_acq_status_lbl.name = "PropertyAcqStatusLabel"
	_acq_status_lbl.text = ""
	_acq_status_lbl.custom_minimum_size = Vector2(0.0, 20.0)
	_acq_status_lbl.add_theme_font_size_override("font_size", 13)
	_acq_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_acq_status_lbl)
	_page_property_acq.add_child(_acq_status_lbl)


func _ensure_acq_pool(needed: int) -> void:
	while _acq_rows.size() < needed:
		var idx: int = _acq_rows.size()
		var rp := PanelContainer.new()
		rp.name = "AcqRow_%d" % idx
		rp.custom_minimum_size = Vector2(0.0, float(ROW_H_PX + 4))
		rp.add_theme_stylebox_override("panel", _row_sb_empty)
		rp.visible = false

		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)

		var l_kind := _make_cell_lbl("—", 0.55, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_BRONZE)
		var l_title := _make_cell_lbl("—", 1.45, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK)
		var l_owner := _make_cell_lbl("—", 0.95, HORIZONTAL_ALIGNMENT_LEFT, 12, INK_SUB)
		var l_badge := _make_cell_lbl("—", 0.75, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_POS)
		var l_price := _make_cell_lbl("0.00 兩", 0.90, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)

		var act_wrap := HBoxContainer.new()
		act_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		act_wrap.size_flags_stretch_ratio = 0.65
		act_wrap.alignment = BoxContainer.ALIGNMENT_CENTER
		var btn_acq := Button.new()
		btn_acq.name = "BtnAcqRow_%d" % idx
		btn_acq.text = "洽購"
		btn_acq.focus_mode = Control.FOCUS_NONE
		btn_acq.custom_minimum_size = Vector2(76.0, 28.0)
		btn_acq.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		btn_acq.add_theme_font_size_override("font_size", 13)
		_tb.style_compact_primary_button(btn_acq, [10, 2])
		UIMotion.attach_button_feedback(btn_acq)
		var cap_idx: int = idx
		btn_acq.pressed.connect(func() -> void: _on_acq_row_pressed(cap_idx))
		act_wrap.add_child(btn_acq)

		for l in [l_kind, l_title, l_owner, l_badge, l_price]:
			hb.add_child(l)
		hb.add_child(act_wrap)
		rp.add_child(hb)
		_acq_rows_vbox.add_child(rp)

		_acq_rows.append({
			"panel": rp,
			"kind": l_kind,
			"title": l_title,
			"owner": l_owner,
			"badge": l_badge,
			"price": l_price,
			"btn": btn_acq,
		})
		_acq_row_targets.append({})


# ---------------------------------------------------------------- 狀態與刷新

func _default_observer_port() -> String:
	if _session == null:
		return ""
	for fl_v in _session.all_player_fleets():
		if fl_v != null and fl_v.current_port_id != null:
			var pid: String = String(fl_v.current_port_id)
			if not pid.is_empty():
				return pid
	return _session.player_home_port_id()


func open_modal(opts: Dictionary = {}) -> void:
	var req_good: String = String(opts.get("good_id", ""))
	if not req_good.is_empty():
		_selected_good_id = req_good
	var req_obs: String = String(opts.get("observer_port_id", opts.get("city_id", opts.get("port_id", ""))))
	_observer_port_id = req_obs if not req_obs.is_empty() else _default_observer_port()
	if _selected_port_id.is_empty():
		_selected_port_id = _observer_port_id
	if _acq_port_id.is_empty():
		_acq_port_id = _observer_port_id
	if opts.has("tab_idx"):
		_active_tab = clampi(int(opts["tab_idx"]), TAB_MACRO, TAB_PROPERTY_ACQ)
	if opts.has("subview_idx"):
		_details_subview = clampi(int(opts["subview_idx"]), SUB_BY_GOOD, SUB_ORDERS)
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	refresh()


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func set_active_tab(idx: int) -> void:
	var old_tab: int = _active_tab
	_active_tab = clampi(idx, TAB_MACRO, TAB_PROPERTY_ACQ)
	if _tab_bar != null:
		_tab_bar.set_active_index(_active_tab, false)
	if visible:
		refresh()
		if old_tab != _active_tab:
			var pages: Array[Control] = [_page_macro, _page_details, _page_circles, _page_property_acq]
			if old_tab >= 0 and old_tab < pages.size() and pages[old_tab] != null and pages[_active_tab] != null:
				UIMotion.switch_tab_content(pages[old_tab], pages[_active_tab], UIMotion.is_instant())
	else:
		if _page_macro != null:
			_page_macro.visible = (_active_tab == TAB_MACRO)
		if _page_details != null:
			_page_details.visible = (_active_tab == TAB_DETAILS)
		if _page_circles != null:
			_page_circles.visible = (_active_tab == TAB_CIRCLES)
		if _page_property_acq != null:
			_page_property_acq.visible = (_active_tab == TAB_PROPERTY_ACQ)


func set_details_subview(idx: int) -> void:
	var old_sub: int = _details_subview
	_details_subview = clampi(idx, SUB_BY_GOOD, SUB_ORDERS)
	if _subview_bar != null:
		_subview_bar.set_active_index(_details_subview, false)
	if visible:
		_refresh_tab_details()
		if old_sub != _details_subview:
			var subs: Array[Control] = [_sub_by_good, _sub_by_port, _sub_orders]
			if old_sub >= 0 and old_sub < subs.size() and subs[old_sub] != null and subs[_details_subview] != null:
				UIMotion.switch_tab_content(subs[old_sub], subs[_details_subview], UIMotion.is_instant())
	else:
		if _sub_by_good != null:
			_sub_by_good.visible = (_details_subview == SUB_BY_GOOD)
		if _sub_by_port != null:
			_sub_by_port.visible = (_details_subview == SUB_BY_PORT)
		if _sub_orders != null:
			_sub_orders.visible = (_details_subview == SUB_ORDERS)


func set_selected_good(gid: String) -> void:
	_selected_good_id = gid
	if visible:
		_refresh_sub_by_good()


func set_selected_port(cid: String) -> void:
	_selected_port_id = cid
	if visible:
		_refresh_sub_by_port()


func set_order_good_filter(gid: String) -> void:
	_order_good_filter = gid
	if visible:
		_refresh_sub_orders()


func set_acq_kind_filter(kind: String) -> void:
	_acq_kind_filter = kind
	if visible:
		_refresh_tab_property_acq()


func set_acq_port_id(cid: String) -> void:
	_acq_port_id = cid
	if visible:
		_refresh_tab_property_acq()


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready():
		return
	if _observer_port_id.is_empty():
		_observer_port_id = _default_observer_port()
	if _selected_port_id.is_empty():
		_selected_port_id = _observer_port_id
	if _acq_port_id.is_empty():
		_acq_port_id = _observer_port_id
	if _selected_good_id.is_empty():
		var goods: Array = _session.active_goods_list()
		if not goods.is_empty():
			_selected_good_id = String((goods[0] as Dictionary)["good_id"])

	if _tab_bar != null:
		_tab_bar.set_active_index(_active_tab, false)
	_page_macro.visible = (_active_tab == TAB_MACRO)
	_page_details.visible = (_active_tab == TAB_DETAILS)
	_page_circles.visible = (_active_tab == TAB_CIRCLES)
	if _page_property_acq != null:
		_page_property_acq.visible = (_active_tab == TAB_PROPERTY_ACQ)

	var obs_nm: String = _session.node_name_zh(_observer_port_id) if not _observer_port_id.is_empty() else ""
	_plaque.set_title("牙行商會總館", obs_nm)

	_refresh_tab_macro()
	_refresh_tab_details()
	_refresh_tab_circles()
	if _active_tab == TAB_PROPERTY_ACQ:
		_refresh_tab_property_acq()


func _refresh_tab_macro() -> void:
	if _macro_table == null or _session == null:
		return
	var d: Dictionary = _session.build_macro_stats_ui_data(
		_macro_table.scope_id(),
		_observer_port_id,
		_macro_table.period_id(),
		_macro_table.selected_good_id()
	)
	_macro_table.set("_unknown_toggle_label_base", "其餘海港")
	_macro_table.update_data(d)
	_last_data["macro"] = d


func _refresh_tab_details() -> void:
	if _subview_bar != null:
		_subview_bar.set_active_index(_details_subview, false)
	_sub_by_good.visible = (_details_subview == SUB_BY_GOOD)
	_sub_by_port.visible = (_details_subview == SUB_BY_PORT)
	_sub_orders.visible = (_details_subview == SUB_ORDERS)
	_refresh_sub_by_good()
	_refresh_sub_by_port()
	_refresh_sub_orders()


func _refresh_sub_by_good() -> void:
	for gid_k in _good_chips:
		_set_chip_active(_good_chips[gid_k] as Button, String(gid_k) == _selected_good_id)
	var rows: Array = _session.build_broker_guild_v2_prices_by_good(_selected_good_id, _observer_port_id)
	_by_good_title_lbl.text = "%s　各港報價對照（佔艙 %s）" % [_session.good_name_zh(_selected_good_id), _session.format_cargo_space_text(_selected_good_id)]
	_last_data["price_rows"] = rows
	for i in range(_by_good_rows.size()):
		var w: Dictionary = _by_good_rows[i]
		var rp: PanelContainer = w["panel"] as PanelContainer
		if i >= rows.size():
			rp.visible = false
			continue
		rp.visible = true
		var r: Dictionary = rows[i] as Dictionary
		var fcol: Color = r.get("freshness_color", INK_SUB) as Color
		var has_dem: bool = bool(r.get("has_real_demand", true))
		var dem_status: String = String(r.get("demand_status_zh", "—"))
		var port_lbl: Label = w["port"] as Label
		port_lbl.text = String(r.get("name_zh", "—"))
		port_lbl.add_theme_color_override("font_color", INK_DARK if has_dem else INK_SUB)
		(w["dep"] as Label).text = String(r.get("depth_label", "—"))
		(w["spec"] as Label).text = "特產" if bool(r.get("is_specialty", false)) else ""
		(w["src"] as Label).text = String(r.get("source_label", "市舶舊錄"))
		var deml: Label = w.get("dem", null) as Label
		if deml != null:
			var dem_units: int = int(r.get("est_daily_demand_units", 0))
			if has_dem and dem_units > 0:
				deml.text = "%s（日耗 %d）" % [dem_status, dem_units]
			else:
				deml.text = dem_status
			if not has_dem:
				deml.add_theme_color_override("font_color", INK_SUB)
			elif dem_status == "需求旺盛":
				deml.add_theme_color_override("font_color", INK_POS)
			else:
				deml.add_theme_color_override("font_color", INK_DARK if dem_status == "需求平穩" else INK_SUB)
		var pxl: Label = w["px"] as Label
		pxl.text = String(r.get("price_text", "暫無報價"))
		pxl.add_theme_color_override("font_color", (INK_DARK if has_dem else INK_SUB) if bool(r.get("known", false)) else INK_SUB)
		var stkl: Label = w["stk"] as Label
		stkl.text = String(r.get("stock_text", "暫無報價"))
		stkl.add_theme_color_override("font_color", INK_DARK if bool(r.get("known", false)) else INK_SUB)
		var frl: Label = w["fresh"] as Label
		frl.text = String(r.get("freshness_text", "市舶舊錄"))
		frl.add_theme_color_override("font_color", fcol)
		rp.tooltip_text = "" if has_dem else "此港無本地需求，運去恐難脫手"


func _refresh_sub_by_port() -> void:
	for cid_k in _port_chips:
		_set_chip_active(_port_chips[cid_k] as Button, String(cid_k) == _selected_port_id)
	var d: Dictionary = _session.build_broker_guild_v2_port_detail(_selected_port_id, _observer_port_id)
	_last_data["port_detail"] = d
	if d.is_empty():
		return
	_port_hdr_polity_lbl.text = String(d.get("polity_circle_text", "—"))
	_port_hdr_depth_lbl.text = String(d.get("depth_text", "—"))
	_port_hdr_tax_lbl.text = String(d.get("tax_text", "—"))
	_port_hdr_spec_lbl.text = String(d.get("specialties_text", "—"))
	_port_hdr_src_lbl.text = "市情來源：%s" % String(d.get("source_label", "市舶舊錄"))
	var rows: Array = d.get("rows", []) as Array
	for i in range(_by_port_rows.size()):
		var w: Dictionary = _by_port_rows[i]
		var rp: PanelContainer = w["panel"] as PanelContainer
		if i >= rows.size():
			rp.visible = false
			continue
		rp.visible = true
		var r: Dictionary = rows[i] as Dictionary
		var fcol: Color = r.get("freshness_color", INK_SUB) as Color
		(w["good"] as Label).text = String(r.get("name_zh", "—"))
		(w["spec"] as Label).text = "特產" if bool(r.get("is_specialty", false)) else ""
		(w["base"] as Label).text = String(r.get("base_price_text", "—"))
		var pxl: Label = w["px"] as Label
		var px_txt: String = String(r.get("price_text", "暫無報價"))
		pxl.text = px_txt
		pxl.add_theme_color_override("font_color", INK_DARK if px_txt != "暫無報價" else INK_SUB)
		var stkl: Label = w["stk"] as Label
		var stk_txt: String = String(r.get("stock_text", "暫無報價"))
		stkl.text = stk_txt
		stkl.add_theme_color_override("font_color", INK_DARK if stk_txt != "暫無報價" else INK_SUB)
		var frl: Label = w["fresh"] as Label
		frl.text = String(r.get("freshness_text", "市舶舊錄"))
		frl.add_theme_color_override("font_color", fcol)


func _refresh_sub_orders() -> void:
	for fk in _order_filter_chips:
		_set_chip_active(_order_filter_chips[fk] as Button, String(fk) == _order_good_filter)
	var rows: Array = _session.build_broker_guild_v2_buy_orders(_observer_port_id, _order_good_filter)
	_last_data["buy_order_rows"] = rows
	_order_count_lbl.text = "已知急單（%d）" % rows.size()
	_order_empty_lbl.visible = rows.is_empty()
	_ensure_order_pool(rows.size())
	for i in range(_order_rows.size()):
		var w: Dictionary = _order_rows[i]
		var rp: PanelContainer = w["panel"] as PanelContainer
		if i >= rows.size():
			rp.visible = false
			_order_row_targets[i] = ""
			continue
		rp.visible = true
		var r: Dictionary = rows[i] as Dictionary
		_order_row_targets[i] = String(r.get("city_id", ""))
		(w["port"] as Label).text = String(r.get("city_name_zh", "—"))
		(w["good"] as Label).text = String(r.get("good_label", "—"))
		(w["kind"] as Label).text = String(r.get("kind_label", "—"))
		(w["px"] as Label).text = String(r.get("unit_price_text", "—"))
		var mrg_l: Label = w["mrg"] as Label
		mrg_l.text = String(r.get("margin_text", "—"))
		mrg_l.add_theme_color_override("font_color", INK_POS if int(r.get("margin_raw", 0)) >= 0 else INK_NEG)
		(w["days"] as Label).text = String(r.get("voyage_text", "—"))
		var frl: Label = w["fresh"] as Label
		frl.text = String(r.get("freshness_text", "—"))
		frl.add_theme_color_override("font_color", r.get("freshness_color", INK_SUB) as Color)


func _refresh_tab_circles() -> void:
	var rumors: Array = _session.build_broker_guild_chokepoint_rumors(_observer_port_id)
	_last_data["chokepoint_rumors"] = rumors
	var active_rumor_cnt: int = 0
	for i in range(_cp_rows.size()):
		var w: Dictionary = _cp_rows[i]
		var rp: PanelContainer = w["panel"] as PanelContainer
		if i >= rumors.size():
			rp.visible = false
			continue
		rp.visible = true
		var r: Dictionary = rumors[i] as Dictionary
		(w["name"] as Label).text = String(r.get("name_zh", "—"))
		(w["nbr"] as Label).text = String(r.get("neighbors_text", "—"))
		var st_l: Label = w["status"] as Label
		var st_txt: String = String(r.get("status_text", "未有風聞"))
		st_l.text = st_txt
		st_l.add_theme_color_override("font_color", r.get("status_color", INK_SUB) as Color)
		if bool(r.get("has_intel", false)) or (st_txt != "未有風聞" and not st_txt.is_empty()):
			active_rumor_cnt += 1
	var total_cp: int = rumors.size()
	var calm_cp: int = maxi(0, total_cp - active_rumor_cnt)
	var l_tot: Label = _page_circles.find_child("CpStat_海上要衝總數", true, false) as Label
	var l_act: Label = _page_circles.find_child("CpStat_海寇風聞海域", true, false) as Label
	var l_calm: Label = _page_circles.find_child("CpStat_尚無風聞海域", true, false) as Label
	if l_tot != null:
		l_tot.text = "要衝（%d）" % total_cp
	if l_act != null:
		l_act.text = "風聞（%d）" % active_rumor_cnt
		l_act.add_theme_color_override("font_color", INK_NEG if active_rumor_cnt > 0 else INK_SUB)
	if l_calm != null:
		l_calm.text = "平靜（%d）" % calm_cp


func _is_port_live_visible(cid: String) -> bool:
	if _session == null or cid.is_empty():
		return false
	var w_obj = _session.world()
	var has_wh: bool = (w_obj != null and w_obj.has_player_warehouse(cid, _session.player_id()))
	var has_dock: bool = not _session.docked_player_fleets_at(cid).is_empty()
	return has_wh or has_dock


func _sanitize_owner_label_zh(raw_lbl: String) -> String:
	var s: String = raw_lbl.strip_edges()
	if s.is_empty():
		return "民間坊廂產籍"
	var low: String = s.to_lower()
	if ("trader_" in low) or ("player_" in low) or ("ai_" in low):
		return "同行商號" if ("trader_" in low) else "民間坊廂產籍"
	return s


func _refresh_tab_property_acq() -> void:
	if _page_property_acq == null or _session == null or not _session.is_ready():
		return
	for fk in _acq_kind_chips:
		_set_chip_active(_acq_kind_chips[fk] as Button, String(fk) == _acq_kind_filter)

	# 僅開放玩家目前有駐船或本號商棧之港口（嚴守非全知邊界＋M7-3 僅切可見性不拆毀節點）
	var live_ports: Array[String] = []
	for cid_k in _acq_port_chips:
		var cid_s: String = String(cid_k)
		var is_live: bool = _is_port_live_visible(cid_s)
		var pbtn: Button = _acq_port_chips[cid_k] as Button
		pbtn.visible = is_live
		if is_live:
			live_ports.append(cid_s)
	if live_ports.is_empty():
		_acq_port_id = ""
	elif not live_ports.has(_acq_port_id):
		_acq_port_id = _observer_port_id if live_ports.has(_observer_port_id) else live_ports[0]
	for cid_k2 in _acq_port_chips:
		var cid_s2: String = String(cid_k2)
		_set_chip_active(_acq_port_chips[cid_k2] as Button, cid_s2 == _acq_port_id)

	var combined_rows: Array = []
	if not _acq_port_id.is_empty() and _session.has_method("list_acquirable_properties"):
		var kinds_to_query: Array[String] = []
		if _acq_kind_filter.is_empty():
			kinds_to_query = ["workshop", "housing"]
		else:
			kinds_to_query = [_acq_kind_filter]
		for pk in kinds_to_query:
			var fetched: Variant = _session.call("list_acquirable_properties", _acq_port_id, pk)
			if fetched is Array:
				for rv in (fetched as Array):
					var rd: Dictionary = (rv as Dictionary).duplicate()
					rd["_acq_kind"] = pk
					rd["_acq_city_id"] = _acq_port_id
					combined_rows.append(rd)

	_last_data["property_acq_rows"] = combined_rows
	var port_zh: String = _session.node_name_zh(_acq_port_id) if not _acq_port_id.is_empty() else "無駐留港"
	if _acq_count_lbl != null:
		_acq_count_lbl.text = "%s可洽購產業（%d）" % [port_zh, combined_rows.size()]
	if _acq_empty_box != null:
		_acq_empty_box.visible = combined_rows.is_empty()
	if _acq_empty_lbl != null:
		_acq_empty_lbl.visible = combined_rows.is_empty()
		if _acq_port_id.is_empty():
			_acq_empty_lbl.text = "目前尚無駐船或本號商棧之港口，請先派船停泊或設立商棧"
		else:
			_acq_empty_lbl.text = "%s暫無符合條件之可洽購同行或公產物業" % port_zh

	_ensure_acq_pool(combined_rows.size())
	for i in range(_acq_rows.size()):
		var w: Dictionary = _acq_rows[i]
		var rp: PanelContainer = w["panel"] as PanelContainer
		if i >= combined_rows.size():
			rp.visible = false
			_acq_row_targets[i] = {}
			continue
		rp.visible = true
		var r: Dictionary = combined_rows[i] as Dictionary
		var pk_s: String = String(r.get("_acq_kind", "workshop"))
		var city_s: String = String(r.get("_acq_city_id", _acq_port_id))
		var tid_s: String = String(r.get("target_id", ""))
		var can_b: bool = bool(r.get("can_acquire", false))
		var reject_zh: String = String(r.get("reject_reason_zh", "暫不符合收購條件")).strip_edges()
		var is_dist: bool = bool(r.get("is_distressed", false))
		var title_s: String = String(r.get("title_zh", "工坊" if pk_s == "workshop" else "民宅"))
		var zone_s: String = String(r.get("zone_label_zh", "")).strip_edges()
		if not zone_s.is_empty() and not (zone_s in title_s):
			title_s = "%s（%s）" % [title_s, zone_s]
		var px_txt: String = String(r.get("final_price_text", "0.00 兩"))
		_acq_row_targets[i] = {
			"city_id": city_s,
			"kind": pk_s,
			"target_id": tid_s,
			"can_acquire": can_b,
		}
		(w["kind"] as Label).text = "工坊" if pk_s == "workshop" else "民宅"
		(w["title"] as Label).text = title_s
		(w["owner"] as Label).text = _sanitize_owner_label_zh(String(r.get("owner_label_zh", "")))
		var bl: Label = w["badge"] as Label
		bl.text = String(r.get("valuation_badge_zh", "收益估值"))
		bl.add_theme_color_override("font_color", INK_NEG if is_dist else INK_POS)
		(w["price"] as Label).text = px_txt
		var b_btn: Button = w["btn"] as Button
		b_btn.disabled = not can_b
		b_btn.text = "洽購"
		b_btn.tooltip_text = ("斥資 %s 立即過戶" % px_txt) if can_b else reject_zh
		UIMotion.sync_button_state(b_btn)


func _on_acq_row_pressed(row_idx: int) -> void:
	if _session == null or row_idx < 0 or row_idx >= _acq_row_targets.size():
		return
	var tgt: Dictionary = _acq_row_targets[row_idx]
	var city_s: String = String(tgt.get("city_id", ""))
	var pk_s: String = String(tgt.get("kind", ""))
	var tid_s: String = String(tgt.get("target_id", ""))
	if city_s.is_empty() or pk_s.is_empty() or tid_s.is_empty():
		return
	if not _session.has_method("execute_property_acquisition"):
		return
	var res: Dictionary = _session.execute_property_acquisition(city_s, pk_s, tid_s)
	if _acq_status_lbl != null:
		if bool(res.get("ok", false)):
			_acq_status_lbl.text = String(res.get("message", "已完成產權過戶"))
			_acq_status_lbl.add_theme_color_override("font_color", INK_POS)
		else:
			_acq_status_lbl.text = String(res.get("message", res.get("error", "暫不符合收購條件")))
			_acq_status_lbl.add_theme_color_override("font_color", INK_NEG)
	_refresh_tab_property_acq()


# ---------------------------------------------------------------- 測試與稽核介面

func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_last_data() -> Dictionary:
	return _last_data


func get_active_tab() -> int:
	return _active_tab


func get_details_subview() -> int:
	return _details_subview


func get_macro_table() -> MacroStatsTableView:
	return _macro_table


func get_good_chip_ids() -> Array[int]:
	var ids: Array[int] = []
	for k in _good_chips:
		ids.append((_good_chips[k] as Button).get_instance_id())
	return ids


func get_port_chip_ids() -> Array[int]:
	var ids: Array[int] = []
	for k in _port_chips:
		ids.append((_port_chips[k] as Button).get_instance_id())
	return ids


func get_controls() -> Dictionary:
	return {
		"btn_close": _btn_close,
		"tab_buttons": _tab_buttons,
		"macro_table": _macro_table,
		"subview_bar": _subview_bar,
		"good_chips": _good_chips,
		"port_chips": _port_chips,
		"order_filter_chips": _order_filter_chips,
		"by_good_rows": _by_good_rows,
		"by_port_rows": _by_port_rows,
		"order_rows": _order_rows,
		"chokepoint_rows": _cp_rows,
		"circle_cards": _circle_cards,
		"acq_kind_chips": _acq_kind_chips,
		"acq_port_chips": _acq_port_chips,
		"acq_rows": _acq_rows,
		"property_protection_label": _acq_protection_lbl,
	}
