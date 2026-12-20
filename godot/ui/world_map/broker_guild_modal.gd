extends Control
## G8D 批次二「7. 牙行與商會情報三分頁彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 全面換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UITabBar、UIInkDivider、
##    UIPaperGridFrame（素雅無格雙重朱絲宣紙內框，零黑表頭）、UISealBadge 與 UIMotion；
## 2. 嚴守三級戰爭迷霧（駐留即時／已探明延遲／未探明遮蔽），拔除跨港隔空跳轉鈕；
## 3. 全動態按鈕、表格列與下拉選單採「鍵值／物件池原地更新」，跨 Tick 絕不拆毀重建。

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

const TAB_ARBITRAGE: int = 0
const TAB_BUY_ORDERS: int = 1
const TAB_OVERVIEW: int = 2
const TAB_LABELS: PackedStringArray = [
	"各地行情與套利",
	"駐港急單佈告欄",
	"十六港商情總覽",
]

const FRAME_MARGIN_PX: int = 36
const POOL_PRICE_ROWS: int = 16
const POOL_ARB_ROWS: int = 18
const POOL_OVERVIEW_ROWS: int = 16
const INITIAL_ORDER_POOL: int = 12
const TAB0_ROW_H: int = 34
const TAB0_ROW_SEP: int = 2
const TAB1_ROW_H: int = 42
const TAB1_ROW_SEP: int = 3
const TAB2_ROW_H: int = 35
const TAB2_ROW_SEP: int = 2

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")
const CARD_BAMBOO_TINT := Color(0.95, 0.93, 0.89, 1.0)

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _active_tab: int = TAB_ARBITRAGE
var _selected_good_id: String = ""
var _only_live_arbitrage: bool = false
var _order_good_filter: String = ""
var _last_data: Dictionary = {}
var _suppress_option_signals: bool = false

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _live_badge_lbl: Label = null
var _orders_badge_lbl: Label = null
var _btn_close: Button = null
var _tab_bar: UITabBar = null
var _tab_buttons: Array = []

var _page_arbitrage: VBoxContainer = null
var _opt_guild_good: OptionButton = null
var _btn_toggle_live: Button = null
var _last_live_toggle_state: int = -1
var _price_good_title_lbl: Label = null
var _price_rows: Array = []
var _arb_empty_card: PanelContainer = null
var _arb_empty_lbl: Label = null
var _arb_scroll: ScrollContainer = null
var _cov_live_lbl: Label = null
var _cov_delay_lbl: Label = null
var _cov_unk_lbl: Label = null
var _arb_rows: Array = []
var _arb_row_targets: Array = []
var _arb_route_buttons: Array = []

var _page_buy_orders: VBoxContainer = null
var _opt_order_good: OptionButton = null
var _order_count_lbl: Label = null
var _order_empty_lbl: Label = null
var _order_rows_vbox: VBoxContainer = null
var _order_rows: Array = []
var _order_row_targets: Array = []
var _order_focus_buttons: Array = []

var _page_overview: VBoxContainer = null
var _overview_rows: Array = []
var _overview_row_targets: Array = []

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
	_frame_panel.clip_contents = false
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

	# 置頂烏木嵌銅標題木匾（含古銅關閉方扣，零括號熱鍵）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "牙行商會總館", "僅匯總駐留港即時與已探明港之延遲商情", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "BrokerGuildModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseBrokerGuildModal"
		_btn_close.tooltip_text = "關閉（Esc）"

	# 主分頁青銅凸牌／胡桃木凹槽 ＋ 精簡商會 KPI 列（零圓珠量表、零重複庫銀）
	var nav_row := HBoxContainer.new()
	nav_row.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(nav_row)

	_tab_bar = UITabBar.new()
	_tab_bar.name = "BrokerGuildMainTabBar"
	_tab_bar.custom_minimum_size = Vector2(620.0, 38.0)
	_tab_bar.setup(_assets, _tb, [
		{"id": "arbitrage", "label": TAB_LABELS[0]},
		{"id": "orders", "label": TAB_LABELS[1]},
		{"id": "overview", "label": TAB_LABELS[2]},
	], 0, false, 38, 12)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	nav_row.add_child(_tab_bar)
	_tab_buttons = _tab_bar.get_buttons()
	for i in range(_tab_buttons.size()):
		(_tab_buttons[i] as Button).name = "BtnGuildTab_%d" % i

	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	nav_row.add_child(sp)

	var live_chip := _make_kpi_chip(nav_row, "已探明港口", "0 / 16", INK_PROFIT)
	_live_badge_lbl = live_chip["val"] as Label

	var ord_chip := _make_kpi_chip(nav_row, "駐港急單", "0 筆", INK_BRONZE)
	_orders_badge_lbl = ord_chip["val"] as Label

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 0)
	_root_vbox.add_child(top_div)

	var pages_host := Control.new()
	pages_host.name = "BrokerGuildPagesHost"
	pages_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pages_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pages_host.clip_contents = true
	_root_vbox.add_child(pages_host)

	_build_tab_arbitrage(pages_host)
	_build_tab_buy_orders(pages_host)
	_build_tab_overview(pages_host)

	_status_lbl = Label.new()
	_status_lbl.name = "GuildStatusLabel"
	_status_lbl.text = "駐留港顯示即時現價；已探明外港依牙行郵袋顯示距今天數；未探明港口暫隱市價與急單。"
	_status_lbl.clip_text = true
	_status_lbl.add_theme_font_size_override("font_size", 12)
	_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _make_kpi_chip(parent: Node, cap_txt: String, val_txt: String, val_col: Color) -> Dictionary:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 4, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	card.add_child(hb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	hb.add_child(cap)
	var val := Label.new()
	val.text = val_txt
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	hb.add_child(val)
	return {"card": card, "val": val}


func _make_cell_lbl(text_val: String, width_px: float, align_mode: HorizontalAlignment, font_sz: int, color_val: Color, is_numeric: bool = false, expand_h: bool = false) -> Label:
	var l := Label.new()
	l.text = text_val
	if width_px > 0.0:
		l.custom_minimum_size = Vector2(width_px, 0.0)
	if expand_h:
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.horizontal_alignment = align_mode
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.clip_text = true
	l.add_theme_font_size_override("font_size", maxi(12, font_sz))
	l.add_theme_color_override("font_color", color_val)
	if is_numeric:
		_tb.apply_numeric_font(l)
	return l


func _make_dual_ink_header(parent: Control, cols: Array, font_sz: int = 12) -> void:
	var top_d := UIInkDivider.new()
	top_d.setup(_assets, 8, 0)
	parent.add_child(top_d)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	for col_v in cols:
		var col: Dictionary = col_v
		var l: Label = _make_cell_lbl(
			String(col["title"]),
			float(col.get("w", 0.0)),
			int(col.get("align", HORIZONTAL_ALIGNMENT_LEFT)) as HorizontalAlignment,
			maxi(12, font_sz),
			INK_DARK,
			false,
			bool(col.get("expand", false))
		)
		l.add_theme_font_override("font", _tb.bold_font())
		hb.add_child(l)
	parent.add_child(hb)

	var bot_d := UIInkDivider.new()
	bot_d.setup(_assets, 8, 0)
	parent.add_child(bot_d)


func _make_row_style(row_idx: int, highlight: bool = false, pad_h: int = 6, pad_v: int = 3) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if highlight:
		sb.bg_color = Color(0.612, 0.478, 0.267, 0.14)
		sb.border_color = Color(0.612, 0.478, 0.267, 0.65)
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif (row_idx % 2) == 1:
		sb.bg_color = Color(0.55, 0.42, 0.24, 0.12)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.34)
		sb.border_width_bottom = 1
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.34)
		sb.border_width_bottom = 1
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func _build_tab_arbitrage(host: Control) -> void:
	_page_arbitrage = VBoxContainer.new()
	_page_arbitrage.name = "PageArbitrage"
	_page_arbitrage.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_arbitrage.add_theme_constant_override("separation", 8)
	host.add_child(_page_arbitrage)

	var tool_hb := HBoxContainer.new()
	tool_hb.add_theme_constant_override("separation", 10)
	_page_arbitrage.add_child(tool_hb)

	var good_cap := Label.new()
	good_cap.text = "比價商品"
	good_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	good_cap.add_theme_font_override("font", _tb.bold_font())
	good_cap.add_theme_font_size_override("font_size", 14)
	good_cap.add_theme_color_override("font_color", INK_DARK)
	tool_hb.add_child(good_cap)

	_opt_guild_good = OptionButton.new()
	_opt_guild_good.name = "OptGuildGood"
	_opt_guild_good.custom_minimum_size = Vector2(210.0, 32.0)
	_opt_guild_good.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_guild_good)
	_opt_guild_good.item_selected.connect(_on_guild_good_selected)
	tool_hb.add_child(_opt_guild_good)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tool_hb.add_child(spacer)

	_btn_toggle_live = Button.new()
	_btn_toggle_live.name = "BtnToggleLiveOnly"
	_btn_toggle_live.text = "套利範圍：全部已知"
	_btn_toggle_live.custom_minimum_size = Vector2(216.0, 34.0)
	_btn_toggle_live.add_theme_font_size_override("font_size", 14)
	UIMotion.attach_button_feedback(_btn_toggle_live)
	_btn_toggle_live.pressed.connect(func() -> void: set_only_live(not _only_live_arbitrage))
	tool_hb.add_child(_btn_toggle_live)

	var split := HBoxContainer.new()
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 12)
	_page_arbitrage.add_child(split)

	# 左欄：16 港比價朱絲框
	var left_grid := UIPaperGridFrame.new()
	left_grid.setup(_assets, _tb)
	left_grid.name = "BrokerPricePaperGrid"
	left_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_grid.size_flags_stretch_ratio = 1.0
	split.add_child(left_grid)

	var left_vb: VBoxContainer = left_grid.body_container()
	left_vb.add_theme_constant_override("separation", 4)

	_price_good_title_lbl = Label.new()
	_price_good_title_lbl.text = "十六港比價（含稅買入／稅後賣出參考）"
	_price_good_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_price_good_title_lbl.add_theme_font_size_override("font_size", 14)
	_price_good_title_lbl.add_theme_color_override("font_color", INK_DARK)
	left_vb.add_child(_price_good_title_lbl)

	_make_dual_ink_header(left_vb, [
		{"title": "港口", "w": 54.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "鮮度", "w": 72.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "參考買入", "w": 74.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "參考賣出", "w": 74.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "市庫", "w": 54.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "供需", "w": 66.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "本棧", "w": 48.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "標記", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	])

	var price_scroll := ScrollContainer.new()
	price_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	price_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	price_scroll.custom_minimum_size = Vector2(0.0, float(16 * (TAB0_ROW_H + TAB0_ROW_SEP) - TAB0_ROW_SEP))
	price_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_vb.add_child(price_scroll)

	var price_list := VBoxContainer.new()
	price_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	price_list.add_theme_constant_override("separation", TAB0_ROW_SEP)
	_tb.wrap_scroll_content(price_scroll, price_list, 14)

	_price_rows.clear()
	for idx in range(POOL_PRICE_ROWS):
		var rp := PanelContainer.new()
		rp.custom_minimum_size = Vector2(0.0, float(TAB0_ROW_H))
		rp.add_theme_stylebox_override("panel", _make_row_style(idx, false, 6, 3))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var l_port := _make_cell_lbl("—", 54.0, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK)
		var l_fresh := _make_cell_lbl("—", 72.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_DARK)
		var l_buy := _make_cell_lbl("—", 74.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_sell := _make_cell_lbl("—", 74.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_stk := _make_cell_lbl("—", 54.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, INK_DARK, true)
		var l_sup := _make_cell_lbl("—", 66.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_DARK)
		var l_wh := _make_cell_lbl("—", 48.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, INK_DARK, true)
		var l_tag := _make_cell_lbl("", 0.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_SUB, false, true)
		for l in [l_port, l_fresh, l_buy, l_sell, l_stk, l_sup, l_wh, l_tag]:
			hb.add_child(l)
		rp.add_child(hb)
		price_list.add_child(rp)
		_price_rows.append({
			"panel": rp,
			"port": l_port,
			"fresh": l_fresh,
			"buy": l_buy,
			"sell": l_sell,
			"stk": l_stk,
			"sup": l_sup,
			"wh": l_wh,
			"tag": l_tag,
		})

	# 右欄：跨港套利航段推薦榜朱絲框
	var right_grid := UIPaperGridFrame.new()
	right_grid.setup(_assets, _tb)
	right_grid.name = "BrokerArbPaperGrid"
	right_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_grid.size_flags_stretch_ratio = 1.12
	split.add_child(right_grid)

	var right_vb: VBoxContainer = right_grid.body_container()
	right_vb.add_theme_constant_override("separation", 4)

	var arb_title := Label.new()
	arb_title.text = "跨港套利航段推薦榜（按單位航時淨利排序）"
	arb_title.add_theme_font_override("font", _tb.bold_font())
	arb_title.add_theme_font_size_override("font_size", 14)
	arb_title.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(arb_title)

	_make_dual_ink_header(right_vb, [
		{"title": "商品", "w": 56.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "低買 → 高賣", "w": 122.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "淨利差", "w": 78.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "航程 · 時利", "w": 134.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "鮮度", "w": 114.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "航線", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	])

	_arb_empty_card = PanelContainer.new()
	_arb_empty_card.name = "ArbEmptyCard"
	_arb_empty_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(18, 16, CARD_BAMBOO_TINT))
	_arb_empty_card.visible = false
	right_vb.add_child(_arb_empty_card)

	var aec_vb := VBoxContainer.new()
	aec_vb.add_theme_constant_override("separation", 6)
	_arb_empty_card.add_child(aec_vb)

	var aec_title := Label.new()
	aec_title.text = "尚無跨港套利航段"
	aec_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	aec_title.add_theme_font_override("font", _tb.bold_font())
	aec_title.add_theme_font_size_override("font_size", 15)
	aec_title.add_theme_color_override("font_color", INK_DARK)
	aec_vb.add_child(aec_title)

	_arb_empty_lbl = Label.new()
	_arb_empty_lbl.name = "ArbEmptyLabel"
	_arb_empty_lbl.text = "目前僅掌握單港商情，待船隊走訪他港或牙行郵袋傳回後，自動依單位航時淨利排序。"
	_arb_empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_arb_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_arb_empty_lbl.add_theme_font_size_override("font_size", 13)
	_arb_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	aec_vb.add_child(_arb_empty_lbl)

	_arb_scroll = ScrollContainer.new()
	_arb_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_arb_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_arb_scroll.custom_minimum_size = Vector2(0.0, float(13 * (TAB0_ROW_H + TAB0_ROW_SEP) - TAB0_ROW_SEP))
	_arb_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(_arb_scroll)

	var arb_list := VBoxContainer.new()
	arb_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	arb_list.add_theme_constant_override("separation", TAB0_ROW_SEP)
	_tb.wrap_scroll_content(_arb_scroll, arb_list, 14)

	_arb_rows.clear()
	_arb_row_targets.clear()
	_arb_route_buttons.clear()
	for idx in range(POOL_ARB_ROWS):
		var rp := PanelContainer.new()
		rp.visible = false
		rp.custom_minimum_size = Vector2(0.0, float(TAB0_ROW_H))
		rp.add_theme_stylebox_override("panel", _make_row_style(idx, false, 6, 3))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var l_good := _make_cell_lbl("—", 56.0, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK)
		var l_leg := _make_cell_lbl("—", 122.0, HORIZONTAL_ALIGNMENT_LEFT, 12, INK_DARK)
		var l_spread := _make_cell_lbl("—", 78.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_PROFIT, true)
		var l_voy := _make_cell_lbl("—", 134.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, INK_DARK, true)
		var l_fresh := _make_cell_lbl("—", 114.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_SUB)

		var ops := HBoxContainer.new()
		ops.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ops.alignment = BoxContainer.ALIGNMENT_CENTER

		var captured_i: int = idx
		var b_rt := Button.new()
		b_rt.name = "BtnArbRoute_%d" % idx
		b_rt.text = "設航線"
		b_rt.custom_minimum_size = Vector2(78.0, 28.0)
		b_rt.add_theme_font_size_override("font_size", 14)
		_tb.style_compact_primary_button(b_rt, [8, 1])
		UIMotion.attach_button_feedback(b_rt)
		b_rt.pressed.connect(func() -> void: _on_arb_route_pressed(captured_i))
		ops.add_child(b_rt)

		for c in [l_good, l_leg, l_spread, l_voy, l_fresh, ops]:
			hb.add_child(c)
		rp.add_child(hb)
		arb_list.add_child(rp)

		_arb_rows.append({
			"panel": rp,
			"good": l_good,
			"leg": l_leg,
			"spread": l_spread,
			"voy": l_voy,
			"fresh": l_fresh,
		})
		_arb_row_targets.append({})
		_arb_route_buttons.append(b_rt)

	var arb_spacer := Control.new()
	arb_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	arb_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right_vb.add_child(arb_spacer)

	var cov_div := UIInkDivider.new()
	cov_div.setup(_assets, 8, 0)
	right_vb.add_child(cov_div)

	var cov_hdr := Label.new()
	cov_hdr.text = "情報覆蓋概覽"
	cov_hdr.add_theme_font_override("font", _tb.bold_font())
	cov_hdr.add_theme_font_size_override("font_size", 13)
	cov_hdr.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(cov_hdr)

	var cov_row := HBoxContainer.new()
	cov_row.add_theme_constant_override("separation", 10)
	right_vb.add_child(cov_row)
	_cov_live_lbl = _make_cov_card(cov_row, "即時駐留港", "0 港", INK_PROFIT)
	_cov_delay_lbl = _make_cov_card(cov_row, "延遲郵袋港", "0 港", INK_BRONZE)
	_cov_unk_lbl = _make_cov_card(cov_row, "未探明外港", "0 港", INK_SUB)


func _make_cov_card(parent: Node, cap_txt: String, init_val: String, val_col: Color) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = init_val
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	val.add_theme_font_size_override("font_size", 15)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _build_tab_buy_orders(host: Control) -> void:
	_page_buy_orders = VBoxContainer.new()
	_page_buy_orders.name = "PageBuyOrders"
	_page_buy_orders.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_buy_orders.add_theme_constant_override("separation", 8)
	_page_buy_orders.visible = false
	host.add_child(_page_buy_orders)

	var tool_hb := HBoxContainer.new()
	tool_hb.add_theme_constant_override("separation", 10)
	_page_buy_orders.add_child(tool_hb)

	var flt_cap := Label.new()
	flt_cap.text = "急單篩選"
	flt_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	flt_cap.add_theme_font_override("font", _tb.bold_font())
	flt_cap.add_theme_font_size_override("font_size", 14)
	flt_cap.add_theme_color_override("font_color", INK_DARK)
	tool_hb.add_child(flt_cap)

	_opt_order_good = OptionButton.new()
	_opt_order_good.name = "OptBuyOrderGood"
	_opt_order_good.custom_minimum_size = Vector2(220.0, 32.0)
	_opt_order_good.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_order_good)
	_opt_order_good.item_selected.connect(_on_order_filter_selected)
	tool_hb.add_child(_opt_order_good)

	_order_count_lbl = Label.new()
	_order_count_lbl.name = "OrderCountLabel"
	_order_count_lbl.text = "顯示 0 筆駐港急單"
	_order_count_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_order_count_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_order_count_lbl.add_theme_font_size_override("font_size", 13)
	_order_count_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_order_count_lbl)
	tool_hb.add_child(_order_count_lbl)

	var ord_grid := UIPaperGridFrame.new()
	ord_grid.setup(_assets, _tb)
	ord_grid.name = "BrokerOrdersPaperGrid"
	ord_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ord_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_buy_orders.add_child(ord_grid)

	var ovb: VBoxContainer = ord_grid.body_container()
	ovb.add_theme_constant_override("separation", 4)

	_make_dual_ink_header(ovb, [
		{"title": "港口", "w": 100.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "收購商品", "w": 130.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "急單單價", "w": 124.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "尚缺件數", "w": 116.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "委託類別", "w": 152.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "開單日", "w": 84.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "本港商棧", "w": 116.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "在艙現貨", "w": 122.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "操作", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	], 13)

	_order_empty_lbl = Label.new()
	_order_empty_lbl.name = "OrderEmptyLabel"
	_order_empty_lbl.text = "本號駐留港口目前無急單。"
	_order_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_order_empty_lbl.add_theme_font_size_override("font_size", 14)
	_order_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_order_empty_lbl.visible = false
	ovb.add_child(_order_empty_lbl)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	ovb.add_child(scroll)

	_order_rows_vbox = VBoxContainer.new()
	_order_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_order_rows_vbox.add_theme_constant_override("separation", TAB1_ROW_SEP)
	_tb.wrap_scroll_content(scroll, _order_rows_vbox, 14)

	_order_rows.clear()
	_order_row_targets.clear()
	_order_focus_buttons.clear()
	_ensure_order_pool_size(INITIAL_ORDER_POOL)


func _ensure_order_pool_size(needed: int) -> void:
	while _order_rows.size() < needed:
		var idx: int = _order_rows.size()
		var rp := PanelContainer.new()
		rp.visible = false
		rp.custom_minimum_size = Vector2(0.0, float(TAB1_ROW_H))
		rp.add_theme_stylebox_override("panel", _make_row_style(idx, false, 6, 3))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var l_city := _make_cell_lbl("—", 100.0, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK)

		var g_wrap := HBoxContainer.new()
		g_wrap.custom_minimum_size = Vector2(130.0, 0.0)
		g_wrap.add_theme_constant_override("separation", 4)
		var seal := UISealBadge.new()
		seal.setup(_assets, _tb, "急單", 30)
		g_wrap.add_child(seal)
		var l_good := _make_cell_lbl("—", 0.0, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK, false, true)
		g_wrap.add_child(l_good)

		var l_price := _make_cell_lbl("—", 124.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_PROFIT, true)
		var l_rem := _make_cell_lbl("—", 116.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_src := _make_cell_lbl("—", 152.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_SUB)
		var l_day := _make_cell_lbl("—", 84.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, INK_SUB, true)
		var l_wh := _make_cell_lbl("—", 116.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_ship := _make_cell_lbl("—", 122.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)

		var ops := HBoxContainer.new()
		ops.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ops.alignment = BoxContainer.ALIGNMENT_CENTER

		var captured_i: int = idx
		var b_focus := Button.new()
		b_focus.name = "BtnOrderFocus_%d" % idx
		b_focus.text = "聚焦港口"
		b_focus.custom_minimum_size = Vector2(96.0, 30.0)
		b_focus.add_theme_font_size_override("font_size", 14)
		_tb.style_compact_primary_button(b_focus, [8, 2])
		UIMotion.attach_button_feedback(b_focus)
		b_focus.pressed.connect(func() -> void: _on_order_focus_pressed(captured_i))
		ops.add_child(b_focus)

		for c in [l_city, g_wrap, l_price, l_rem, l_src, l_day, l_wh, l_ship, ops]:
			hb.add_child(c)
		rp.add_child(hb)
		_order_rows_vbox.add_child(rp)

		_order_rows.append({
			"panel": rp,
			"city": l_city,
			"good": l_good,
			"seal": seal,
			"price": l_price,
			"rem": l_rem,
			"src": l_src,
			"day": l_day,
			"wh": l_wh,
			"ship": l_ship,
		})
		_order_row_targets.append("")
		_order_focus_buttons.append(b_focus)


func _build_tab_overview(host: Control) -> void:
	_page_overview = VBoxContainer.new()
	_page_overview.name = "PageOverview"
	_page_overview.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_overview.add_theme_constant_override("separation", 6)
	_page_overview.visible = false
	host.add_child(_page_overview)

	var ov_grid := UIPaperGridFrame.new()
	ov_grid.setup(_assets, _tb)
	ov_grid.name = "BrokerOverviewPaperGrid"
	ov_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ov_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_overview.add_child(ov_grid)

	var ov_vb: VBoxContainer = ov_grid.body_container()
	ov_vb.add_theme_constant_override("separation", 4)

	_make_dual_ink_header(ov_vb, [
		{"title": "港口", "w": 78.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "所屬政權", "w": 110.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "水深", "w": 64.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "船廠階級", "w": 96.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "港稅", "w": 68.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "本港特產", "w": 268.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "總人口", "w": 96.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "商棧", "w": 76.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "現任市長", "w": 210.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "情報狀態", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	], 13)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	ov_vb.add_child(scroll)

	var ov_list := VBoxContainer.new()
	ov_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ov_list.add_theme_constant_override("separation", TAB2_ROW_SEP)
	_tb.wrap_scroll_content(scroll, ov_list, 14)

	_overview_rows.clear()
	_overview_row_targets.clear()
	for idx in range(POOL_OVERVIEW_ROWS):
		var rp := PanelContainer.new()
		rp.custom_minimum_size = Vector2(0.0, float(TAB2_ROW_H))
		rp.add_theme_stylebox_override("panel", _make_row_style(idx, false, 6, 3))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var l_port := _make_cell_lbl("—", 78.0, HORIZONTAL_ALIGNMENT_LEFT, 13, INK_DARK)
		l_port.add_theme_font_override("font", _tb.bold_font())
		var l_reg := _make_cell_lbl("—", 110.0, HORIZONTAL_ALIGNMENT_LEFT, 12, INK_DARK)
		var l_dep := _make_cell_lbl("—", 64.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_DARK)
		var l_sy := _make_cell_lbl("—", 96.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_DARK)
		var l_tax := _make_cell_lbl("—", 68.0, HORIZONTAL_ALIGNMENT_CENTER, 13, INK_DARK, true)
		var l_spec := _make_cell_lbl("—", 268.0, HORIZONTAL_ALIGNMENT_LEFT, 12, INK_DARK)
		var l_pop := _make_cell_lbl("—", 96.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, INK_DARK, true)
		var l_wh := _make_cell_lbl("—", 76.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_DARK)
		var l_mayor := _make_cell_lbl("—", 210.0, HORIZONTAL_ALIGNMENT_LEFT, 12, INK_DARK)
		var l_fresh := _make_cell_lbl("—", 0.0, HORIZONTAL_ALIGNMENT_CENTER, 12, INK_DARK, false, true)

		for c in [l_port, l_reg, l_dep, l_sy, l_tax, l_spec, l_pop, l_wh, l_mayor, l_fresh]:
			hb.add_child(c)
		rp.add_child(hb)
		ov_list.add_child(rp)

		_overview_rows.append({
			"panel": rp,
			"port": l_port,
			"reg": l_reg,
			"dep": l_dep,
			"sy": l_sy,
			"tax": l_tax,
			"spec": l_spec,
			"pop": l_pop,
			"wh": l_wh,
			"mayor": l_mayor,
			"fresh": l_fresh,
		})
		_overview_row_targets.append("")


# ---------------------------------------------------------------- 公開操作介面

func open_modal(opts: Dictionary = {}) -> void:
	if opts.has("good_id") and not String(opts["good_id"]).is_empty():
		_selected_good_id = String(opts["good_id"])
	if opts.has("only_live"):
		_only_live_arbitrage = bool(opts["only_live"])
	if opts.has("order_good_filter"):
		_order_good_filter = String(opts["order_good_filter"])
	var tab_i: int = int(opts.get("tab_idx", -1))
	if tab_i >= TAB_ARBITRAGE and tab_i <= TAB_OVERVIEW:
		_active_tab = tab_i
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	_sync_tab_visibility()
	refresh()


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func set_active_tab(idx: int) -> void:
	_active_tab = clampi(idx, TAB_ARBITRAGE, TAB_OVERVIEW)
	_sync_tab_visibility()
	refresh()


func select_good(good_id: String) -> void:
	_selected_good_id = good_id
	refresh()


func set_only_live(flag: bool) -> void:
	_only_live_arbitrage = flag
	refresh()


func set_order_good_filter(good_id: String) -> void:
	_order_good_filter = good_id
	refresh()


func _sync_tab_visibility() -> void:
	if _page_arbitrage != null:
		_page_arbitrage.visible = (_active_tab == TAB_ARBITRAGE)
	if _page_buy_orders != null:
		_page_buy_orders.visible = (_active_tab == TAB_BUY_ORDERS)
	if _page_overview != null:
		_page_overview.visible = (_active_tab == TAB_OVERVIEW)
	if _tab_bar != null:
		_tab_bar.set_active_index(_active_tab, false)


func refresh() -> void:
	if _session == null or not _session.is_ready():
		return
	var d: Dictionary = _session.build_broker_guild_ui_data(
		_selected_good_id,
		_only_live_arbitrage,
		_order_good_filter
	)
	_last_data = d
	if not bool(d.get("ok", false)):
		return
	_selected_good_id = String(d.get("selected_good_id", _selected_good_id))
	_sync_tab_visibility()

	var live_cnt: int = int(d.get("live_port_count", 0))
	var known_cnt: int = int(d.get("known_port_count", live_cnt))
	var tot_cnt: int = maxi(1, int(d.get("total_port_count", 16)))
	_live_badge_lbl.text = "%d / %d" % [known_cnt, tot_cnt]
	_live_badge_lbl.tooltip_text = "即時駐點：%d · 已探明：%d · 總港：%d" % [live_cnt, known_cnt, tot_cnt]
	_orders_badge_lbl.text = "%d 筆" % int(d.get("active_buy_order_count", 0))

	_refresh_tab_arbitrage(d)
	_refresh_tab_buy_orders(d)
	_refresh_tab_overview(d)


func _refresh_tab_arbitrage(d: Dictionary) -> void:
	var goods_list: Array = d.get("active_goods", []) as Array
	var good_entries: Array = []
	for g_v in goods_list:
		var gm: Dictionary = g_v
		var gid: String = String(gm.get("good_id", ""))
		good_entries.append({
			"meta": gid,
			"label": _session.good_name_zh(gid),
		})
	_suppress_option_signals = true
	ThemeBuilder.sync_option_button_items(_opt_guild_good, good_entries, _selected_good_id)
	_suppress_option_signals = false

	var live_state: int = 1 if _only_live_arbitrage else 0
	if _last_live_toggle_state != live_state:
		_last_live_toggle_state = live_state
		if _only_live_arbitrage:
			_btn_toggle_live.text = "套利範圍：僅即時港"
			_tb.style_compact_primary_button(_btn_toggle_live, [10, 4])
		else:
			_btn_toggle_live.text = "套利範圍：全部已知"
			_tb.style_compact_secondary_button(_btn_toggle_live, [10, 4])

	_price_good_title_lbl.text = "「%s」十六港比價（含稅買入／稅後賣出參考）" % String(d.get("selected_good_name_zh", "—"))

	var p_rows: Array = d.get("price_rows", []) as Array
	for idx in range(_price_rows.size()):
		var w: Dictionary = _price_rows[idx]
		var rp: PanelContainer = w["panel"] as PanelContainer
		if idx >= p_rows.size():
			rp.visible = false
			continue
		rp.visible = true
		var r: Dictionary = p_rows[idx]
		var is_live: bool = bool(r.get("is_live", false))
		var known: bool = bool(r.get("known", false))
		var vis_tier: int = int(r.get("visibility_tier", 1 if is_live else (2 if known else 3)))
		(w["port"] as Label).text = String(r.get("name_zh", "—"))
		var flbl: Label = w["fresh"] as Label
		flbl.text = String(r.get("freshness_label", "未探明"))
		flbl.add_theme_color_override("font_color", INK_PROFIT if is_live else (INK_BRONZE if known else INK_SUB))

		var b_lbl: Label = w["buy"] as Label
		var s_lbl: Label = w["sell"] as Label
		var stk_lbl: Label = w["stk"] as Label
		var sup_lbl: Label = w["sup"] as Label
		var wh_lbl: Label = w["wh"] as Label
		var tag_lbl: Label = w["tag"] as Label

		if vis_tier == 3 or not known:
			b_lbl.text = "—"
			b_lbl.add_theme_color_override("font_color", INK_SUB)
			s_lbl.text = "—"
			s_lbl.add_theme_color_override("font_color", INK_SUB)
			stk_lbl.text = "—"
			stk_lbl.add_theme_color_override("font_color", INK_SUB)
			sup_lbl.text = "未探明"
			sup_lbl.add_theme_color_override("font_color", INK_SUB)
			wh_lbl.text = "—"
			wh_lbl.add_theme_color_override("font_color", INK_SUB)
			tag_lbl.text = ""
			continue

		b_lbl.text = String(r.get("buy_ref_text", "—"))
		b_lbl.add_theme_color_override("font_color", INK_PROFIT if bool(r.get("is_best_buy", false)) else INK_DARK)

		s_lbl.text = String(r.get("sell_ref_text", "—"))
		s_lbl.add_theme_color_override("font_color", INK_LOSS if bool(r.get("is_best_sell", false)) else INK_DARK)

		stk_lbl.text = String(r.get("stock_text", "—"))
		stk_lbl.add_theme_color_override("font_color", INK_DARK)
		sup_lbl.text = String(r.get("supply_status_text", "—"))
		sup_lbl.add_theme_color_override("font_color", INK_DARK)
		wh_lbl.text = String(r.get("player_wh_text", "—"))
		wh_lbl.add_theme_color_override("font_color", INK_DARK)

		var tags: PackedStringArray = PackedStringArray()
		if bool(r.get("is_specialty", false)):
			tags.append("特產")
		if bool(r.get("is_best_buy", false)):
			tags.append("最低買")
		if bool(r.get("is_best_sell", false)):
			tags.append("最高賣")
		tag_lbl.text = "·".join(tags)

	var live_cnt_c: int = 0
	var delay_cnt_c: int = 0
	var unk_cnt_c: int = 0
	for pr_v in p_rows:
		var pr_d: Dictionary = pr_v
		var vt: int = int(pr_d.get("visibility_tier", 1 if bool(pr_d.get("is_live", false)) else (2 if bool(pr_d.get("known", false)) else 3)))
		if vt == 1:
			live_cnt_c += 1
		elif vt == 2:
			delay_cnt_c += 1
		else:
			unk_cnt_c += 1
	if _cov_live_lbl != null:
		_cov_live_lbl.text = "%d 港" % live_cnt_c
	if _cov_delay_lbl != null:
		_cov_delay_lbl.text = "%d 港" % delay_cnt_c
	if _cov_unk_lbl != null:
		_cov_unk_lbl.text = "%d 港" % unk_cnt_c

	var a_rows: Array = d.get("arbitrage_rows", []) as Array
	if _arb_empty_card != null:
		_arb_empty_card.visible = a_rows.is_empty()
	if _arb_scroll != null:
		_arb_scroll.visible = not a_rows.is_empty()
	_arb_empty_lbl.visible = a_rows.is_empty()
	for idx in range(_arb_rows.size()):
		var aw: Dictionary = _arb_rows[idx]
		var arp: PanelContainer = aw["panel"] as PanelContainer
		if idx >= a_rows.size():
			arp.visible = false
			_arb_row_targets[idx] = {}
			continue
		arp.visible = true
		var ar: Dictionary = a_rows[idx]
		_arb_row_targets[idx] = {
			"buy_city_id": String(ar.get("buy_city_id", "")),
			"sell_city_id": String(ar.get("sell_city_id", "")),
			"good_id": String(ar.get("good_id", "")),
		}
		(aw["good"] as Label).text = String(ar.get("good_name_zh", "—"))
		(aw["leg"] as Label).text = "%s → %s" % [String(ar.get("buy_city_name", "")), String(ar.get("sell_city_name", ""))]
		(aw["spread"] as Label).text = String(ar.get("spread_text", "—"))
		(aw["voy"] as Label).text = "%s · %s/時" % [String(ar.get("voyage_text", "—")), String(ar.get("profit_per_hr_text", "—"))]
		var af_lbl: Label = aw["fresh"] as Label
		af_lbl.text = String(ar.get("freshness_text", "—"))
		af_lbl.add_theme_color_override("font_color", INK_PROFIT if bool(ar.get("both_live", false)) else INK_SUB)


func _refresh_tab_buy_orders(d: Dictionary) -> void:
	var flt_goods: Array = d.get("buy_order_filter_goods", []) as Array
	var entries: Array = []
	for fg_v in flt_goods:
		var fg: Dictionary = fg_v
		entries.append({
			"meta": String(fg.get("good_id", "")),
			"label": String(fg.get("name_zh", "")),
		})
	_suppress_option_signals = true
	ThemeBuilder.sync_option_button_items(_opt_order_good, entries, _order_good_filter)
	_suppress_option_signals = false

	var o_rows: Array = d.get("buy_order_rows", []) as Array
	_order_count_lbl.text = "顯示 %d / %d 筆駐港急單" % [o_rows.size(), int(d.get("active_buy_order_count", 0))]
	_order_empty_lbl.visible = o_rows.is_empty()
	_ensure_order_pool_size(o_rows.size())

	for idx in range(_order_rows.size()):
		var ow: Dictionary = _order_rows[idx]
		var orp: PanelContainer = ow["panel"] as PanelContainer
		if idx >= o_rows.size():
			orp.visible = false
			_order_row_targets[idx] = ""
			continue
		orp.visible = true
		var o: Dictionary = o_rows[idx]
		_order_row_targets[idx] = String(o.get("city_id", ""))
		(ow["city"] as Label).text = String(o.get("city_name_zh", "—"))
		(ow["good"] as Label).text = String(o.get("good_name_zh", "—"))
		var src_lbl: String = String(o.get("source_label", "公開急單"))
		var seal_n: UISealBadge = ow["seal"] as UISealBadge
		seal_n.set_seal_text("委辦" if "造" in src_lbl else "急單")
		(ow["price"] as Label).text = String(o.get("unit_price_text", "—"))
		(ow["rem"] as Label).text = String(o.get("remaining_text", "—"))
		(ow["src"] as Label).text = src_lbl
		(ow["day"] as Label).text = "第 %d 日" % int(o.get("created_day", 1))
		var wh_lbl: Label = ow["wh"] as Label
		wh_lbl.text = String(o.get("player_wh_text", "—"))
		wh_lbl.add_theme_color_override("font_color", INK_PROFIT if int(o.get("player_wh_units", 0)) > 0 else (INK_DARK if bool(o.get("has_warehouse", false)) else INK_SUB))
		var sh_lbl: Label = ow["ship"] as Label
		sh_lbl.text = String(o.get("player_ship_text", "0"))
		sh_lbl.add_theme_color_override("font_color", INK_PROFIT if int(o.get("player_ship_units", 0)) > 0 else INK_DARK)


func _refresh_tab_overview(d: Dictionary) -> void:
	var ov_rows: Array = d.get("overview_rows", []) as Array
	for idx in range(_overview_rows.size()):
		var ow: Dictionary = _overview_rows[idx]
		var rp: PanelContainer = ow["panel"] as PanelContainer
		if idx >= ov_rows.size():
			rp.visible = false
			_overview_row_targets[idx] = ""
			continue
		rp.visible = true
		var r: Dictionary = ov_rows[idx]
		var is_live: bool = bool(r.get("is_live", false))
		var has_known: bool = (String(r.get("freshness", "unknown")) != "unknown")
		var vis_tier: int = int(r.get("visibility_tier", 1 if is_live else (2 if has_known else 3)))
		_overview_row_targets[idx] = String(r.get("city_id", ""))
		(ow["port"] as Label).text = String(r.get("name_zh", "—"))
		(ow["reg"] as Label).text = String(r.get("regime_label", "—"))
		var dl: Label = ow["dep"] as Label
		dl.text = String(r.get("depth_label", "淺水"))
		dl.add_theme_color_override("font_color", INK_PROFIT if bool(r.get("is_deep", false)) else INK_DARK)
		(ow["sy"] as Label).text = String(r.get("shipyard_tier_label", "小型船塢"))
		(ow["tax"] as Label).text = String(r.get("tax_rate_text", "0%"))
		var spec_l: Label = ow["spec"] as Label
		var pop_l: Label = ow["pop"] as Label
		var wl: Label = ow["wh"] as Label
		var ml: Label = ow["mayor"] as Label
		var fl: Label = ow["fresh"] as Label

		wl.text = String(r.get("warehouse_status_label", "未設"))
		wl.add_theme_color_override("font_color", INK_PROFIT if bool(r.get("has_warehouse", false)) else INK_SUB)

		if vis_tier == 3:
			spec_l.text = "未探明"
			spec_l.add_theme_color_override("font_color", INK_SUB)
			pop_l.text = "未探明"
			pop_l.add_theme_color_override("font_color", INK_SUB)
			ml.text = "未探明"
			ml.add_theme_color_override("font_color", INK_SUB)
			fl.text = String(r.get("freshness_label", "未探明"))
			fl.add_theme_color_override("font_color", INK_SUB)
		elif vis_tier == 2:
			spec_l.text = String(r.get("specialties_text", "—"))
			spec_l.add_theme_color_override("font_color", INK_DARK)
			pop_l.text = String(r.get("population_text", "待探"))
			pop_l.add_theme_color_override("font_color", INK_SUB)
			ml.text = String(r.get("mayor_label", "待探"))
			ml.add_theme_color_override("font_color", INK_SUB)
			fl.text = String(r.get("freshness_label", "延遲情報"))
			fl.add_theme_color_override("font_color", INK_BRONZE)
		else:
			spec_l.text = String(r.get("specialties_text", "—"))
			spec_l.add_theme_color_override("font_color", INK_DARK)
			pop_l.text = String(r.get("population_text", "0"))
			pop_l.add_theme_color_override("font_color", INK_DARK)
			ml.text = String(r.get("mayor_label", "懸缺"))
			ml.add_theme_color_override("font_color", INK_PROFIT if bool(r.get("is_player_mayor", false)) else INK_DARK)
			fl.text = String(r.get("freshness_label", "即時"))
			fl.add_theme_color_override("font_color", INK_PROFIT)


# ---------------------------------------------------------------- 控制項事件

func _on_guild_good_selected(idx: int) -> void:
	if _suppress_option_signals or _opt_guild_good == null:
		return
	var meta: Variant = _opt_guild_good.get_item_metadata(idx)
	_selected_good_id = String(meta) if meta != null else ""
	refresh()


func _on_order_filter_selected(idx: int) -> void:
	if _suppress_option_signals or _opt_order_good == null:
		return
	var meta: Variant = _opt_order_good.get_item_metadata(idx)
	_order_good_filter = String(meta) if meta != null else ""
	refresh()


func _on_arb_route_pressed(idx: int) -> void:
	if idx < 0 or idx >= _arb_row_targets.size():
		return
	var tgt: Dictionary = _arb_row_targets[idx]
	var buy_cid: String = String(tgt.get("buy_city_id", ""))
	var sell_cid: String = String(tgt.get("sell_city_id", ""))
	var gid: String = String(tgt.get("good_id", ""))
	if buy_cid.is_empty() or sell_cid.is_empty():
		return
	open_autoroute_requested.emit(buy_cid, sell_cid, gid)


func _on_order_focus_pressed(idx: int) -> void:
	if idx < 0 or idx >= _order_row_targets.size():
		return
	var cid: String = String(_order_row_targets[idx])
	if cid.is_empty():
		return
	focus_port_requested.emit(cid)


# ---------------------------------------------------------------- 測試與稽核介面

func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_last_data() -> Dictionary:
	return _last_data


func get_active_tab() -> int:
	return _active_tab


func get_controls() -> Dictionary:
	return {
		"btn_close": _btn_close,
		"tab_buttons": _tab_buttons,
		"opt_guild_good": _opt_guild_good,
		"btn_toggle_live": _btn_toggle_live,
		"arb_route_buttons": _arb_route_buttons,
		"opt_order_good": _opt_order_good,
		"order_focus_buttons": _order_focus_buttons,
		"status_label": _status_lbl,
	}
