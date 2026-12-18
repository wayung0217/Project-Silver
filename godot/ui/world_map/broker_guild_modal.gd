extends Control
## M7-3 批次三「⑦ 牙行與商會情報三分頁彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 分頁一【跨港行情與套利排行】：18 項啟用商品快速篩選、16 港比價表（F2 鮮度：即時／X 日前／尚無情報）與套利航段推薦榜；
## 2. 分頁二【全海圖活躍急單佈告欄】：彙總全圖 16 港活躍急單，支援建材篩選，直接對照本號商棧與全船現貨；
## 3. 分頁三【十六港商情與市政總覽】：16 港政權、水深、船廠、港稅、特產、人口、商棧、市長與鮮度，並提供跳轉商棧／市舶司短鈕。
## 全動態按鈕、表格列與下拉選單均採「鍵值／物件池原地更新」，跨 tick 刷新絕不拆毀重建按鈕。

signal modal_closed()
signal open_market_requested(city_id: String, good_id: String)
signal open_autoroute_requested(buy_city_id: String, sell_city_id: String, good_id: String)
signal focus_port_requested(city_id: String)
signal open_warehouse_requested(city_id: String)
signal open_yamen_requested(city_id: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const TAB_ARBITRAGE: int = 0
const TAB_BUY_ORDERS: int = 1
const TAB_OVERVIEW: int = 2
const TAB_LABELS: PackedStringArray = [
	"跨港行情與套利排行",
	"全海圖活躍急單佈告欄",
	"十六港商情與市政總覽",
]

const POOL_PRICE_ROWS: int = 16
const POOL_ARB_ROWS: int = 18
const POOL_OVERVIEW_ROWS: int = 16
const INITIAL_ORDER_POOL: int = 12

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _active_tab: int = TAB_ARBITRAGE
var _last_styled_tab: int = -1
var _selected_good_id: String = ""
var _only_live_arbitrage: bool = false
var _order_good_filter: String = ""
var _last_data: Dictionary = {}
var _suppress_option_signals: bool = false

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _live_badge_lbl: Label = null
var _orders_badge_lbl: Label = null
var _silver_badge_lbl: Label = null
var _btn_close: Button = null
var _tab_buttons: Array = []

var _page_arbitrage: VBoxContainer = null
var _opt_guild_good: OptionButton = null
var _btn_toggle_live: Button = null
var _last_live_toggle_state: int = -1
var _price_good_title_lbl: Label = null
var _price_rows: Array = []
var _arb_empty_lbl: Label = null
var _arb_rows: Array = []
var _arb_row_targets: Array = []
var _arb_market_buttons: Array = []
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
var _overview_wh_buttons: Array = []
var _overview_yamen_buttons: Array = []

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
	backdrop.name = "BrokerGuildBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.70)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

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
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.62), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "BrokerGuildRootVBox"
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 頂部烏木金邊壓頂橫匾
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	_title_lbl = Label.new()
	_title_lbl.name = "BrokerGuildModalTitle"
	_title_lbl.text = "牙行與十六港商會情報總館"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	hdr.add_child(_title_lbl)

	_live_badge_lbl = _make_header_badge(hdr, "即時商情：0 / 16 港", _assets.color_of("ebony_header_text"))
	_orders_badge_lbl = _make_header_badge(hdr, "活躍急單：0 筆", _assets.color_of("ebony_header_sub"))
	_silver_badge_lbl = _make_header_badge(hdr, "庫銀 0.00 兩", _assets.color_of("hud_silver_gold"))

	_btn_close = Button.new()
	_btn_close.name = "BtnCloseBrokerGuildModal"
	_btn_close.text = "✕ 關閉 (Esc)"
	_btn_close.custom_minimum_size = Vector2(114.0, 32.0)
	_btn_close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(_btn_close, [10, 4], "regular")
	_btn_close.pressed.connect(close_modal)
	hdr.add_child(_btn_close)

	# 3 大分頁深木內凹卡槽
	var tab_bar: HBoxContainer = _tb.create_tab_well(_root_vbox, 6, 4, 6)
	tab_bar.name = "BrokerGuildMainTabBar"
	_tab_buttons.clear()
	for idx in range(TAB_LABELS.size()):
		var tb := Button.new()
		tb.name = "BtnGuildTab_%d" % idx
		tb.text = TAB_LABELS[idx]
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size = Vector2(0.0, 32.0)
		tb.add_theme_font_size_override("font_size", 14)
		var captured_idx: int = idx
		tb.pressed.connect(func() -> void: set_active_tab(captured_idx))
		tab_bar.add_child(tb)
		_tab_buttons.append(tb)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 1.0)
	div.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(div)

	var pages_host := Control.new()
	pages_host.name = "BrokerGuildPagesHost"
	pages_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pages_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pages_host.clip_contents = true
	_root_vbox.add_child(pages_host)

	_build_tab_arbitrage(pages_host)
	_build_tab_buy_orders(pages_host)
	_build_tab_overview(pages_host)

	var bot_div := ColorRect.new()
	bot_div.custom_minimum_size = Vector2(0.0, 1.0)
	bot_div.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(bot_div)

	var foot_hb := HBoxContainer.new()
	foot_hb.add_theme_constant_override("separation", 10)
	_root_vbox.add_child(foot_hb)

	_status_lbl = Label.new()
	_status_lbl.name = "GuildStatusLabel"
	_status_lbl.text = "駐點（商棧或停泊船隊）顯示即時現價；未駐點港口依牙行私簿快照顯示距今天數。"
	_status_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_lbl.clip_text = true
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_status_lbl)
	foot_hb.add_child(_status_lbl)


func _make_header_badge(parent: HBoxContainer, init_text: String, text_color: Color) -> Label:
	var pc := PanelContainer.new()
	pc.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.10, 0.08, 0.06, 0.55)
	sb.border_color = _assets.color_of("bronze_gold")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 3
	sb.corner_radius_top_right = 3
	sb.corner_radius_bottom_left = 3
	sb.corner_radius_bottom_right = 3
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 3
	sb.content_margin_bottom = 3
	pc.add_theme_stylebox_override("panel", sb)
	var lbl := Label.new()
	lbl.text = init_text
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", text_color)
	_tb.apply_bold_numeric_font(lbl)
	pc.add_child(lbl)
	parent.add_child(pc)
	return lbl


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
	l.add_theme_font_size_override("font_size", font_sz)
	l.add_theme_color_override("font_color", color_val)
	if is_numeric:
		_tb.apply_numeric_font(l)
	return l


func _make_table_header(parent: Control, cols: Array, font_sz: int = 12) -> void:
	var hdr_p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("ledger_zebra_dark")
	sb.border_color = _assets.color_of("ledger_rule_strong")
	sb.border_width_bottom = 1
	sb.content_margin_left = 6
	sb.content_margin_right = 6
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	hdr_p.add_theme_stylebox_override("panel", sb)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	for col_v in cols:
		var col: Dictionary = col_v
		var l: Label = _make_cell_lbl(
			String(col["title"]),
			float(col.get("w", 0.0)),
			int(col.get("align", HORIZONTAL_ALIGNMENT_LEFT)) as HorizontalAlignment,
			font_sz,
			_assets.color_of("ledger_label_ink"),
			false,
			bool(col.get("expand", false))
		)
		l.add_theme_font_override("font", _tb.bold_font())
		hb.add_child(l)
	hdr_p.add_child(hb)
	parent.add_child(hdr_p)


func _build_tab_arbitrage(host: Control) -> void:
	_page_arbitrage = VBoxContainer.new()
	_page_arbitrage.name = "PageArbitrage"
	_page_arbitrage.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_arbitrage.add_theme_constant_override("separation", 8)
	host.add_child(_page_arbitrage)

	# 篩選工具列
	var tool_hb := HBoxContainer.new()
	tool_hb.add_theme_constant_override("separation", 10)
	_page_arbitrage.add_child(tool_hb)

	var good_cap := Label.new()
	good_cap.text = "比價商品："
	good_cap.add_theme_font_override("font", _tb.bold_font())
	good_cap.add_theme_font_size_override("font_size", 14)
	good_cap.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	tool_hb.add_child(good_cap)

	_opt_guild_good = OptionButton.new()
	_opt_guild_good.name = "OptGuildGood"
	_opt_guild_good.custom_minimum_size = Vector2(200.0, 30.0)
	_opt_guild_good.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_secondary_button(_opt_guild_good, [8, 3])
	_tb.apply_numeric_font(_opt_guild_good)
	_opt_guild_good.item_selected.connect(_on_guild_good_selected)
	tool_hb.add_child(_opt_guild_good)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tool_hb.add_child(spacer)

	_btn_toggle_live = Button.new()
	_btn_toggle_live.name = "BtnToggleLiveOnly"
	_btn_toggle_live.text = "套利範圍：全部已知"
	_btn_toggle_live.custom_minimum_size = Vector2(180.0, 30.0)
	_btn_toggle_live.add_theme_font_size_override("font_size", 13)
	_btn_toggle_live.pressed.connect(func() -> void: set_only_live(not _only_live_arbitrage))
	tool_hb.add_child(_btn_toggle_live)

	# 雙欄主區：左 16 港比價表 ｜ 右 套利航段推薦榜
	var split := HBoxContainer.new()
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 12)
	_page_arbitrage.add_child(split)

	# 左欄
	var left_vb := VBoxContainer.new()
	left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_vb.size_flags_stretch_ratio = 1.0
	left_vb.add_theme_constant_override("separation", 4)
	split.add_child(left_vb)

	var price_hdr_wrap: VBoxContainer = _tb.create_ledger_section_header(left_vb, "十六港比價（含稅買入／稅後賣出參考）")
	var price_hdr_hb: HBoxContainer = price_hdr_wrap.get_child(0) as HBoxContainer
	for ch in price_hdr_hb.get_children():
		if ch is Label:
			_price_good_title_lbl = ch as Label
			break
	_make_table_header(left_vb, [
		{"title": "港口", "w": 62.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "情報鮮度", "w": 78.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "參考買入", "w": 84.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "參考賣出", "w": 84.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "市庫", "w": 62.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "供需狀態", "w": 74.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "本棧", "w": 56.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "標記", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	])

	var price_scroll := ScrollContainer.new()
	price_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	price_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	price_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_vb.add_child(price_scroll)

	var price_list := VBoxContainer.new()
	price_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	price_list.add_theme_constant_override("separation", 2)
	price_scroll.add_child(price_list)

	_price_rows.clear()
	for idx in range(POOL_PRICE_ROWS):
		var rp := PanelContainer.new()
		rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(idx, false, 6, 4))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var c_ink: Color = _assets.color_of("charcoal_ink")
		var l_port := _make_cell_lbl("—", 62.0, HORIZONTAL_ALIGNMENT_LEFT, 13, c_ink)
		var l_fresh := _make_cell_lbl("—", 78.0, HORIZONTAL_ALIGNMENT_CENTER, 12, c_ink)
		var l_buy := _make_cell_lbl("—", 84.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, c_ink, true)
		var l_sell := _make_cell_lbl("—", 84.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, c_ink, true)
		var l_stk := _make_cell_lbl("—", 62.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, c_ink, true)
		var l_sup := _make_cell_lbl("—", 74.0, HORIZONTAL_ALIGNMENT_CENTER, 12, c_ink)
		var l_wh := _make_cell_lbl("—", 56.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, c_ink, true)
		var l_tag := _make_cell_lbl("", 0.0, HORIZONTAL_ALIGNMENT_CENTER, 12, _assets.color_of("secondary_ink"), false, true)
		hb.add_child(l_port)
		hb.add_child(l_fresh)
		hb.add_child(l_buy)
		hb.add_child(l_sell)
		hb.add_child(l_stk)
		hb.add_child(l_sup)
		hb.add_child(l_wh)
		hb.add_child(l_tag)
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

	# 右欄
	var right_vb := VBoxContainer.new()
	right_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_vb.size_flags_stretch_ratio = 1.08
	right_vb.add_theme_constant_override("separation", 4)
	split.add_child(right_vb)

	_tb.create_ledger_section_header(right_vb, "跨港套利航段推薦榜（按單位航時淨利排序）")
	_make_table_header(right_vb, [
		{"title": "商品", "w": 62.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "低買港 → 高賣港", "w": 116.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "淨利差", "w": 78.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "航程 / 時利", "w": 122.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "鮮度", "w": 116.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "快捷操作", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	])

	_arb_empty_lbl = Label.new()
	_arb_empty_lbl.name = "ArbEmptyLabel"
	_arb_empty_lbl.text = "目前篩選範圍內尚無正淨利差之跨港航段。"
	_arb_empty_lbl.visible = false
	_arb_empty_lbl.add_theme_font_size_override("font_size", 13)
	_arb_empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	right_vb.add_child(_arb_empty_lbl)

	var arb_scroll := ScrollContainer.new()
	arb_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	arb_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	arb_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(arb_scroll)

	var arb_list := VBoxContainer.new()
	arb_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	arb_list.add_theme_constant_override("separation", 2)
	arb_scroll.add_child(arb_list)

	_arb_rows.clear()
	_arb_row_targets.clear()
	_arb_market_buttons.clear()
	_arb_route_buttons.clear()
	for idx in range(POOL_ARB_ROWS):
		var rp := PanelContainer.new()
		rp.visible = false
		rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(idx, false, 6, 3))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var c_ink: Color = _assets.color_of("charcoal_ink")
		var l_good := _make_cell_lbl("—", 62.0, HORIZONTAL_ALIGNMENT_LEFT, 13, c_ink)
		var l_leg := _make_cell_lbl("—", 116.0, HORIZONTAL_ALIGNMENT_LEFT, 12, c_ink)
		var l_spread := _make_cell_lbl("—", 78.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, _assets.color_of("profit_jade"), true)
		var l_voy := _make_cell_lbl("—", 122.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, c_ink, true)
		var l_fresh := _make_cell_lbl("—", 116.0, HORIZONTAL_ALIGNMENT_CENTER, 11, _assets.color_of("secondary_ink"))

		var ops := HBoxContainer.new()
		ops.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ops.alignment = BoxContainer.ALIGNMENT_CENTER
		ops.add_theme_constant_override("separation", 4)

		var captured_i: int = idx
		var b_mkt := Button.new()
		b_mkt.name = "BtnArbMarket_%d" % idx
		b_mkt.text = "看市場"
		b_mkt.custom_minimum_size = Vector2(58.0, 24.0)
		b_mkt.add_theme_font_size_override("font_size", 11)
		_tb.style_compact_secondary_button(b_mkt, [6, 2])
		b_mkt.pressed.connect(func() -> void: _on_arb_market_pressed(captured_i))

		var b_rt := Button.new()
		b_rt.name = "BtnArbRoute_%d" % idx
		b_rt.text = "設航線"
		b_rt.custom_minimum_size = Vector2(58.0, 24.0)
		b_rt.add_theme_font_size_override("font_size", 11)
		_tb.style_compact_primary_button(b_rt, [6, 2])
		b_rt.pressed.connect(func() -> void: _on_arb_route_pressed(captured_i))

		ops.add_child(b_mkt)
		ops.add_child(b_rt)

		hb.add_child(l_good)
		hb.add_child(l_leg)
		hb.add_child(l_spread)
		hb.add_child(l_voy)
		hb.add_child(l_fresh)
		hb.add_child(ops)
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
		_arb_market_buttons.append(b_mkt)
		_arb_route_buttons.append(b_rt)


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
	flt_cap.text = "急單篩選："
	flt_cap.add_theme_font_override("font", _tb.bold_font())
	flt_cap.add_theme_font_size_override("font_size", 14)
	flt_cap.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	tool_hb.add_child(flt_cap)

	_opt_order_good = OptionButton.new()
	_opt_order_good.name = "OptBuyOrderGood"
	_opt_order_good.custom_minimum_size = Vector2(220.0, 30.0)
	_opt_order_good.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_secondary_button(_opt_order_good, [8, 3])
	_tb.apply_numeric_font(_opt_order_good)
	_opt_order_good.item_selected.connect(_on_order_filter_selected)
	tool_hb.add_child(_opt_order_good)

	_order_count_lbl = Label.new()
	_order_count_lbl.name = "OrderCountLabel"
	_order_count_lbl.text = "顯示 0 筆活躍急單"
	_order_count_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_order_count_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_order_count_lbl.add_theme_font_size_override("font_size", 13)
	_order_count_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_order_count_lbl)
	tool_hb.add_child(_order_count_lbl)

	_make_table_header(_page_buy_orders, [
		{"title": "港口", "w": 110.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "收購商品", "w": 110.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "急單收購單價", "w": 136.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "尚缺件數", "w": 120.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "委託類別", "w": 160.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "開單日", "w": 84.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "本港商棧現貨", "w": 120.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "全船隊在艙現貨", "w": 130.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "操作", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	], 13)

	_order_empty_lbl = Label.new()
	_order_empty_lbl.name = "OrderEmptyLabel"
	_order_empty_lbl.text = "目前全海圖無符合條件之活躍公開急單。"
	_order_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_order_empty_lbl.add_theme_font_size_override("font_size", 14)
	_order_empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_order_empty_lbl.visible = false
	_page_buy_orders.add_child(_order_empty_lbl)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_buy_orders.add_child(scroll)

	_order_rows_vbox = VBoxContainer.new()
	_order_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_order_rows_vbox.add_theme_constant_override("separation", 3)
	scroll.add_child(_order_rows_vbox)

	_order_rows.clear()
	_order_row_targets.clear()
	_order_focus_buttons.clear()
	_ensure_order_pool_size(INITIAL_ORDER_POOL)


func _ensure_order_pool_size(needed: int) -> void:
	while _order_rows.size() < needed:
		var idx: int = _order_rows.size()
		var rp := PanelContainer.new()
		rp.visible = false
		rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(idx, false, 6, 4))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var c_ink: Color = _assets.color_of("charcoal_ink")
		var l_city := _make_cell_lbl("—", 110.0, HORIZONTAL_ALIGNMENT_LEFT, 13, c_ink)
		var l_good := _make_cell_lbl("—", 110.0, HORIZONTAL_ALIGNMENT_LEFT, 13, c_ink)
		var l_price := _make_cell_lbl("—", 136.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, _assets.color_of("profit_jade"), true)
		var l_rem := _make_cell_lbl("—", 120.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, c_ink, true)
		var l_src := _make_cell_lbl("—", 160.0, HORIZONTAL_ALIGNMENT_CENTER, 12, _assets.color_of("secondary_ink"))
		var l_day := _make_cell_lbl("—", 84.0, HORIZONTAL_ALIGNMENT_RIGHT, 12, _assets.color_of("secondary_ink"), true)
		var l_wh := _make_cell_lbl("—", 120.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, c_ink, true)
		var l_ship := _make_cell_lbl("—", 130.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, c_ink, true)

		var ops := HBoxContainer.new()
		ops.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ops.alignment = BoxContainer.ALIGNMENT_CENTER

		var captured_i: int = idx
		var b_focus := Button.new()
		b_focus.name = "BtnOrderFocus_%d" % idx
		b_focus.text = "聚焦港口"
		b_focus.custom_minimum_size = Vector2(88.0, 26.0)
		b_focus.add_theme_font_size_override("font_size", 12)
		_tb.style_compact_primary_button(b_focus, [8, 2])
		b_focus.pressed.connect(func() -> void: _on_order_focus_pressed(captured_i))
		ops.add_child(b_focus)

		hb.add_child(l_city)
		hb.add_child(l_good)
		hb.add_child(l_price)
		hb.add_child(l_rem)
		hb.add_child(l_src)
		hb.add_child(l_day)
		hb.add_child(l_wh)
		hb.add_child(l_ship)
		hb.add_child(ops)
		rp.add_child(hb)
		_order_rows_vbox.add_child(rp)

		_order_rows.append({
			"panel": rp,
			"city": l_city,
			"good": l_good,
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

	_make_table_header(_page_overview, [
		{"title": "港口", "w": 74.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "所屬政權", "w": 96.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "水深", "w": 56.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "船廠階級", "w": 84.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "港稅", "w": 58.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "本港特產白名單", "w": 220.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "總人口", "w": 82.0, "align": HORIZONTAL_ALIGNMENT_RIGHT},
		{"title": "本號商棧", "w": 68.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "現任市長", "w": 170.0, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"title": "情報鮮度", "w": 84.0, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"title": "快捷跳轉", "w": 0.0, "align": HORIZONTAL_ALIGNMENT_CENTER, "expand": true},
	], 13)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_overview.add_child(scroll)

	var ov_list := VBoxContainer.new()
	ov_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ov_list.add_theme_constant_override("separation", 3)
	scroll.add_child(ov_list)

	_overview_rows.clear()
	_overview_row_targets.clear()
	_overview_wh_buttons.clear()
	_overview_yamen_buttons.clear()
	for idx in range(POOL_OVERVIEW_ROWS):
		var rp := PanelContainer.new()
		rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(idx, false, 6, 4))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var c_ink: Color = _assets.color_of("charcoal_ink")
		var l_port := _make_cell_lbl("—", 74.0, HORIZONTAL_ALIGNMENT_LEFT, 13, c_ink)
		l_port.add_theme_font_override("font", _tb.bold_font())
		var l_reg := _make_cell_lbl("—", 96.0, HORIZONTAL_ALIGNMENT_LEFT, 12, c_ink)
		var l_dep := _make_cell_lbl("—", 56.0, HORIZONTAL_ALIGNMENT_CENTER, 12, c_ink)
		var l_sy := _make_cell_lbl("—", 84.0, HORIZONTAL_ALIGNMENT_CENTER, 12, c_ink)
		var l_tax := _make_cell_lbl("—", 58.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, c_ink, true)
		var l_spec := _make_cell_lbl("—", 220.0, HORIZONTAL_ALIGNMENT_LEFT, 12, c_ink)
		var l_pop := _make_cell_lbl("—", 82.0, HORIZONTAL_ALIGNMENT_RIGHT, 13, c_ink, true)
		var l_wh := _make_cell_lbl("—", 68.0, HORIZONTAL_ALIGNMENT_CENTER, 12, c_ink)
		var l_mayor := _make_cell_lbl("—", 170.0, HORIZONTAL_ALIGNMENT_LEFT, 12, c_ink)
		var l_fresh := _make_cell_lbl("—", 84.0, HORIZONTAL_ALIGNMENT_CENTER, 12, c_ink)

		var ops := HBoxContainer.new()
		ops.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ops.alignment = BoxContainer.ALIGNMENT_CENTER
		ops.add_theme_constant_override("separation", 6)

		var captured_i: int = idx
		var b_wh := Button.new()
		b_wh.name = "BtnOverviewWh_%d" % idx
		b_wh.text = "商棧"
		b_wh.custom_minimum_size = Vector2(62.0, 26.0)
		b_wh.add_theme_font_size_override("font_size", 12)
		_tb.style_compact_secondary_button(b_wh, [8, 2])
		b_wh.pressed.connect(func() -> void: _on_overview_wh_pressed(captured_i))

		var b_ym := Button.new()
		b_ym.name = "BtnOverviewYamen_%d" % idx
		b_ym.text = "市舶司"
		b_ym.custom_minimum_size = Vector2(68.0, 26.0)
		b_ym.add_theme_font_size_override("font_size", 12)
		_tb.style_compact_primary_button(b_ym, [8, 2])
		b_ym.pressed.connect(func() -> void: _on_overview_yamen_pressed(captured_i))

		ops.add_child(b_wh)
		ops.add_child(b_ym)

		hb.add_child(l_port)
		hb.add_child(l_reg)
		hb.add_child(l_dep)
		hb.add_child(l_sy)
		hb.add_child(l_tax)
		hb.add_child(l_spec)
		hb.add_child(l_pop)
		hb.add_child(l_wh)
		hb.add_child(l_mayor)
		hb.add_child(l_fresh)
		hb.add_child(ops)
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
		_overview_wh_buttons.append(b_wh)
		_overview_yamen_buttons.append(b_ym)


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
	_sync_tab_visibility()
	refresh()


func close_modal() -> void:
	if not visible:
		return
	visible = false
	modal_closed.emit()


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
	if _last_styled_tab != _active_tab:
		_last_styled_tab = _active_tab
		for idx in range(_tab_buttons.size()):
			var b: Button = _tab_buttons[idx] as Button
			if idx == _active_tab:
				_tb.style_compact_active_subtab(b, [10, 4])
			else:
				_tb.style_compact_inactive_subtab(b, [10, 4])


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

	_live_badge_lbl.text = "即時商情：%d / %d 港" % [int(d.get("live_port_count", 0)), int(d.get("total_port_count", 0))]
	_orders_badge_lbl.text = "活躍急單：%d 筆" % int(d.get("active_buy_order_count", 0))
	_silver_badge_lbl.text = "庫銀 %s" % String(d.get("player_silver_text", "0.00 兩"))

	_refresh_tab_arbitrage(d)
	_refresh_tab_buy_orders(d)
	_refresh_tab_overview(d)


func _refresh_tab_arbitrage(d: Dictionary) -> void:
	var goods_list: Array = d.get("active_goods", []) as Array
	var good_entries: Array = []
	for g_v in goods_list:
		var gm: Dictionary = g_v
		good_entries.append({
			"key": String(gm.get("good_id", "")),
			"label": String(gm.get("name_zh", gm.get("good_id", ""))),
		})
	_suppress_option_signals = true
	ThemeBuilder.sync_option_button_items(_opt_guild_good, good_entries, _selected_good_id)
	_suppress_option_signals = false

	var live_state: int = 1 if _only_live_arbitrage else 0
	if _last_live_toggle_state != live_state:
		_last_live_toggle_state = live_state
		if _only_live_arbitrage:
			_btn_toggle_live.text = "套利範圍：僅即時港"
			_tb.style_compact_active_subtab(_btn_toggle_live, [10, 4])
		else:
			_btn_toggle_live.text = "套利範圍：全部已知"
			_tb.style_compact_secondary_button(_btn_toggle_live, [10, 4])

	_price_good_title_lbl.text = "「%s」十六港比價（含稅買入／稅後賣出參考）" % String(d.get("selected_good_name_zh", "—"))

	var c_ink: Color = _assets.color_of("charcoal_ink")
	var c_live: Color = _assets.color_of("profit_jade")
	var c_stale: Color = _assets.color_of("secondary_ink")
	var c_warn: Color = _assets.color_of("loss_crimson")
	var c_gold: Color = Color(0.55, 0.36, 0.12)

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
		(w["port"] as Label).text = String(r.get("name_zh", "—"))
		var flbl: Label = w["fresh"] as Label
		flbl.text = String(r.get("freshness_label", "尚無情報"))
		flbl.add_theme_color_override("font_color", c_live if is_live else (c_gold if known else c_stale))

		var b_lbl: Label = w["buy"] as Label
		b_lbl.text = String(r.get("buy_ref_text", "—"))
		b_lbl.add_theme_color_override("font_color", c_live if bool(r.get("is_best_buy", false)) else c_ink)

		var s_lbl: Label = w["sell"] as Label
		s_lbl.text = String(r.get("sell_ref_text", "—"))
		s_lbl.add_theme_color_override("font_color", c_warn if bool(r.get("is_best_sell", false)) else c_ink)

		(w["stk"] as Label).text = String(r.get("stock_text", "—"))
		(w["sup"] as Label).text = String(r.get("supply_status_text", "未知"))
		(w["wh"] as Label).text = String(r.get("player_wh_text", "—"))

		var tags: PackedStringArray = PackedStringArray()
		if bool(r.get("is_specialty", false)):
			tags.append("特")
		if bool(r.get("is_best_buy", false)):
			tags.append("最低買")
		if bool(r.get("is_best_sell", false)):
			tags.append("最高賣")
		(w["tag"] as Label).text = "·".join(tags)

	var a_rows: Array = d.get("arbitrage_rows", []) as Array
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
		(aw["voy"] as Label).text = "%s｜%s/時" % [String(ar.get("voyage_text", "—")), String(ar.get("profit_per_hr_text", "—"))]
		var af_lbl: Label = aw["fresh"] as Label
		af_lbl.text = String(ar.get("freshness_text", "—"))
		af_lbl.add_theme_color_override("font_color", c_live if bool(ar.get("both_live", false)) else c_stale)


func _refresh_tab_buy_orders(d: Dictionary) -> void:
	var flt_goods: Array = d.get("buy_order_filter_goods", []) as Array
	var entries: Array = []
	for fg_v in flt_goods:
		var fg: Dictionary = fg_v
		entries.append({
			"key": String(fg.get("good_id", "")),
			"label": String(fg.get("name_zh", "")),
		})
	_suppress_option_signals = true
	ThemeBuilder.sync_option_button_items(_opt_order_good, entries, _order_good_filter)
	_suppress_option_signals = false

	var o_rows: Array = d.get("buy_order_rows", []) as Array
	_order_count_lbl.text = "顯示 %d / %d 筆活躍急單" % [o_rows.size(), int(d.get("active_buy_order_count", 0))]
	_order_empty_lbl.visible = o_rows.is_empty()
	_ensure_order_pool_size(o_rows.size())

	var c_live: Color = _assets.color_of("profit_jade")
	var c_ink: Color = _assets.color_of("charcoal_ink")
	var c_stale: Color = _assets.color_of("secondary_ink")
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
		(ow["price"] as Label).text = String(o.get("unit_price_text", "—"))
		(ow["rem"] as Label).text = String(o.get("remaining_text", "—"))
		(ow["src"] as Label).text = String(o.get("source_label", "公開急單"))
		(ow["day"] as Label).text = "第 %d 日" % int(o.get("created_day", 1))
		var wh_lbl: Label = ow["wh"] as Label
		wh_lbl.text = String(o.get("player_wh_text", "—"))
		wh_lbl.add_theme_color_override("font_color", c_live if int(o.get("player_wh_units", 0)) > 0 else (c_ink if bool(o.get("has_warehouse", false)) else c_stale))
		var sh_lbl: Label = ow["ship"] as Label
		sh_lbl.text = String(o.get("player_ship_text", "0"))
		sh_lbl.add_theme_color_override("font_color", c_live if int(o.get("player_ship_units", 0)) > 0 else c_ink)


func _refresh_tab_overview(d: Dictionary) -> void:
	var ov_rows: Array = d.get("overview_rows", []) as Array
	var c_live: Color = _assets.color_of("profit_jade")
	var c_ink: Color = _assets.color_of("charcoal_ink")
	var c_stale: Color = _assets.color_of("secondary_ink")
	var c_gold: Color = Color(0.55, 0.36, 0.12)

	for idx in range(_overview_rows.size()):
		var ow: Dictionary = _overview_rows[idx]
		var rp: PanelContainer = ow["panel"] as PanelContainer
		if idx >= ov_rows.size():
			rp.visible = false
			_overview_row_targets[idx] = ""
			continue
		rp.visible = true
		var r: Dictionary = ov_rows[idx]
		_overview_row_targets[idx] = String(r.get("city_id", ""))
		(ow["port"] as Label).text = String(r.get("name_zh", "—"))
		(ow["reg"] as Label).text = String(r.get("regime_label", "—"))
		var dl: Label = ow["dep"] as Label
		dl.text = String(r.get("depth_label", "淺水"))
		dl.add_theme_color_override("font_color", c_live if bool(r.get("is_deep", false)) else c_ink)
		(ow["sy"] as Label).text = String(r.get("shipyard_tier_label", "小型船塢"))
		(ow["tax"] as Label).text = String(r.get("tax_rate_text", "0%"))
		(ow["spec"] as Label).text = String(r.get("specialties_text", "—"))
		(ow["pop"] as Label).text = String(r.get("population_text", "0"))
		var wl: Label = ow["wh"] as Label
		wl.text = String(r.get("warehouse_status_label", "未設"))
		wl.add_theme_color_override("font_color", c_live if bool(r.get("has_warehouse", false)) else c_stale)
		var ml: Label = ow["mayor"] as Label
		ml.text = String(r.get("mayor_label", "懸缺"))
		ml.add_theme_color_override("font_color", c_live if bool(r.get("is_player_mayor", false)) else c_ink)
		var fl: Label = ow["fresh"] as Label
		var is_live: bool = bool(r.get("is_live", false))
		var has_known: bool = (String(r.get("freshness", "unknown")) != "unknown")
		fl.text = String(r.get("freshness_label", "尚無情報"))
		fl.add_theme_color_override("font_color", c_live if is_live else (c_gold if has_known else c_stale))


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


func _on_arb_market_pressed(idx: int) -> void:
	if idx < 0 or idx >= _arb_row_targets.size():
		return
	var tgt: Dictionary = _arb_row_targets[idx]
	var buy_cid: String = String(tgt.get("buy_city_id", ""))
	var gid: String = String(tgt.get("good_id", ""))
	if buy_cid.is_empty():
		return
	open_market_requested.emit(buy_cid, gid)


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


func _on_overview_wh_pressed(idx: int) -> void:
	if idx < 0 or idx >= _overview_row_targets.size():
		return
	var cid: String = String(_overview_row_targets[idx])
	if cid.is_empty():
		return
	open_warehouse_requested.emit(cid)


func _on_overview_yamen_pressed(idx: int) -> void:
	if idx < 0 or idx >= _overview_row_targets.size():
		return
	var cid: String = String(_overview_row_targets[idx])
	if cid.is_empty():
		return
	open_yamen_requested.emit(cid)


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
		"arb_market_buttons": _arb_market_buttons,
		"arb_route_buttons": _arb_route_buttons,
		"opt_order_good": _opt_order_good,
		"order_focus_buttons": _order_focus_buttons,
		"overview_wh_buttons": _overview_wh_buttons,
		"overview_yamen_buttons": _overview_yamen_buttons,
		"status_label": _status_lbl,
	}
