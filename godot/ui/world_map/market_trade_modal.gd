extends Control
## M6 批次三「① 港口市場雙價交易彈窗」（x=36, y=84, w=1496, h=964）：
## 1. 掛載於左中互斥舞台，嚴格位於右側安全線 x=1560 以內，絕不遮擋常駐 FleetSidebar；
## 2. 左 2/3 單欄四燈雙價櫃檯：三通道（市場⇄船艙 / 市場⇄商棧 / 商棧⇄船艙）、無商棧嚴格置灰防呆、
##    五檔單次量夾制試算、4 篩選與 18 項啟用貨物預建列；
## 3. 右 1/3 貨品情報面板：選中貨物標題與五段燈號、30 天真實雙線走勢圖、本港牙行情報與玩家私簿分析。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(port_id: String)
signal open_broker_guild_requested(good_id: String)

const BigFrac = preload("res://core/num/big_frac.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const PriceTrendChart = preload("res://ui/world_map/price_trend_chart.gd")

const FILTER_ALL: String = "all"
const FILTER_SPECIALTY: String = "specialty"
const FILTER_URGENT: String = "urgent"
const FILTER_STOCKED: String = "stocked"

const BATCH_OPTIONS: Array = [1, 10, 50, 100, 0]
const ACTION_BTN_HEIGHT: float = 40.0
const GOOD_ICON_SIZE: int = 34
const INTEL_ICON_SIZE: int = 40
const LAMP_COUNT: int = 4
const LAMP_SIZE_PX: float = 9.0
const CAP_BAR_HEIGHT: float = 8.0
const CARGO_WARN_NUM: int = 80
const CARGO_CRIT_NUM: int = 95
const PCT_DEN: int = 100

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _port_id: String = ""
var _fleet_id: String = ""
var _channel: String = GameSession.CHANNEL_MARKET_SHIP
var _filter_key: String = FILTER_ALL
var _batch_size: int = 10
var _selected_good_id: String = ""
var _last_intel_snapshot: Dictionary = {}

var _frame_panel: PanelContainer = null
var _title_lbl: Label = null
var _subtitle_lbl: Label = null

var _btn_ch_mkt_ship: Button = null
var _btn_ch_mkt_wh: Button = null
var _btn_ch_wh_ship: Button = null
var _no_wh_hint_row: HBoxContainer = null
var _no_wh_hint_lbl: Label = null
var _btn_open_warehouse: Button = null

var _target_lbl: Label = null
var _urgent_wh_hint_lbl: Label = null
var _filter_buttons: Dictionary = {}
var _batch_buttons: Dictionary = {}

var _hdr_left_col_lbl: Label = null
var _hdr_act_buy_lbl: Label = null
var _hdr_act_sell_lbl: Label = null
var _hdr_right_col_lbl: Label = null
var _left_cap_lbl: Label = null
var _left_cap_fill: ColorRect = null
var _right_cap_lbl: Label = null
var _right_cap_fill: ColorRect = null

var _rows_vbox: VBoxContainer = null
var _row_widgets: Dictionary = {}
var _ordered_good_ids: PackedStringArray = PackedStringArray()

var _intel_icon: TextureRect = null
var _intel_title_lbl: Label = null
var _intel_spec_lbl: Label = null
var _intel_band_lbl: Label = null
var _intel_base_lbl: Label = null
var _intel_spot_lbl: Label = null
var _trend_chart: PriceTrendChart = null
var _chart_summary_lbl: Label = null
var _broker_sell_box: VBoxContainer = null
var _broker_buy_box: VBoxContainer = null
var _owner_summary_box: VBoxContainer = null
var _owner_advice_lbl: Label = null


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
	backdrop.name = "MarketModalBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.68)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var rcfg: Dictionary = _assets.market_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var lx: float = float(int(rcfg.get("x", 36)))
	var ly: float = float(maxi(4, int(rcfg.get("y", 84)) - top_h))
	var lw: float = float(int(rcfg.get("w", 1496)))
	var lh: float = float(int(rcfg.get("h", 964)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "MarketModalFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = lx
	_frame_panel.offset_top = ly
	_frame_panel.offset_right = lx + lw
	_frame_panel.offset_bottom = ly + lh
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.62), 6)

	var root_vb := VBoxContainer.new()
	root_vb.name = "MarketRootVBox"
	root_vb.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(root_vb)

	# 頂部烏木金邊壓頂橫匾
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(root_vb, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	var mkt_seal := _tb.make_seal_stamp("市", "vermilion", 24)
	mkt_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hdr.add_child(mkt_seal)

	var title_vb := VBoxContainer.new()
	title_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vb.add_theme_constant_override("separation", 2)
	hdr.add_child(title_vb)

	_title_lbl = Label.new()
	_title_lbl.name = "MarketModalTitle"
	_title_lbl.text = "港口雙價市場"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	title_vb.add_child(_title_lbl)

	_subtitle_lbl = Label.new()
	_subtitle_lbl.name = "MarketModalSubtitle"
	_subtitle_lbl.text = "港口水深與稅率"
	_subtitle_lbl.add_theme_font_size_override("font_size", 13)
	_subtitle_lbl.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	_tb.apply_numeric_font(_subtitle_lbl)
	title_vb.add_child(_subtitle_lbl)

	var btn_guild := Button.new()
	btn_guild.name = "BtnOpenBrokerGuild"
	btn_guild.text = "牙行商情"
	btn_guild.custom_minimum_size = Vector2(96.0, 32.0)
	btn_guild.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(btn_guild, [10, 4], "regular")
	btn_guild.pressed.connect(func() -> void: open_broker_guild_requested.emit(_selected_good_id))
	hdr.add_child(btn_guild)

	var btn_close := Button.new()
	btn_close.name = "BtnCloseMarketModal"
	btn_close.text = "關閉 (Esc)"
	btn_close.custom_minimum_size = Vector2(108.0, 32.0)
	btn_close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(btn_close, [10, 4], "regular")
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 1.0)
	div.color = _assets.color_of("ledger_rule")
	root_vb.add_child(div)

	# 雙欄主體：左 2/3 交易操作台 ＋ 右 1/3 貨品情報面板
	var body_split := HBoxContainer.new()
	body_split.name = "MarketSplitContainer"
	body_split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_split.add_theme_constant_override("separation", 12)
	root_vb.add_child(body_split)

	_build_left_counter_pane(body_split)
	_build_right_intel_pane(body_split)


func _build_left_counter_pane(parent: Control) -> void:
	var left_vb := VBoxContainer.new()
	left_vb.name = "LeftCounterPane"
	left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_vb.size_flags_stretch_ratio = 2.0
	left_vb.add_theme_constant_override("separation", 6)
	parent.add_child(left_vb)

	# 1. 頂部三通道沉入式暗木凹槽切換列（置中）
	var ch_center := CenterContainer.new()
	left_vb.add_child(ch_center)

	var ch_hb: HBoxContainer = _tb.create_tab_well(ch_center, 5, 3, 6)
	ch_hb.name = "ChannelSwitchBar"

	_btn_ch_mkt_ship = Button.new()
	_btn_ch_mkt_ship.name = "BtnChannelMarketShip"
	_btn_ch_mkt_ship.text = "市場 ⇄ 船艙"
	_btn_ch_mkt_ship.custom_minimum_size = Vector2(168.0, 30.0)
	_btn_ch_mkt_ship.add_theme_font_size_override("font_size", 13)
	_btn_ch_mkt_ship.pressed.connect(func() -> void: set_channel(GameSession.CHANNEL_MARKET_SHIP))
	ch_hb.add_child(_btn_ch_mkt_ship)

	_btn_ch_mkt_wh = Button.new()
	_btn_ch_mkt_wh.name = "BtnChannelMarketWh"
	_btn_ch_mkt_wh.text = "市場 ⇄ 商棧"
	_btn_ch_mkt_wh.custom_minimum_size = Vector2(168.0, 30.0)
	_btn_ch_mkt_wh.add_theme_font_size_override("font_size", 13)
	_btn_ch_mkt_wh.pressed.connect(func() -> void: set_channel(GameSession.CHANNEL_MARKET_WH))
	ch_hb.add_child(_btn_ch_mkt_wh)

	_btn_ch_wh_ship = Button.new()
	_btn_ch_wh_ship.name = "BtnChannelWhShip"
	_btn_ch_wh_ship.text = "商棧 ⇄ 船艙"
	_btn_ch_wh_ship.custom_minimum_size = Vector2(168.0, 30.0)
	_btn_ch_wh_ship.add_theme_font_size_override("font_size", 13)
	_btn_ch_wh_ship.pressed.connect(func() -> void: set_channel(GameSession.CHANNEL_WH_SHIP))
	ch_hb.add_child(_btn_ch_wh_ship)

	_no_wh_hint_row = HBoxContainer.new()
	_no_wh_hint_row.name = "NoWarehouseHintRow"
	_no_wh_hint_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_no_wh_hint_row.add_theme_constant_override("separation", 8)
	_no_wh_hint_row.visible = false
	left_vb.add_child(_no_wh_hint_row)

	_no_wh_hint_lbl = Label.new()
	_no_wh_hint_lbl.name = "NoWarehouseHint"
	_no_wh_hint_lbl.text = "本港尚未設立本號商棧，商棧相關通道已置灰"
	_no_wh_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_no_wh_hint_lbl.visible = false
	_no_wh_hint_lbl.add_theme_font_size_override("font_size", 12)
	_no_wh_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_no_wh_hint_row.add_child(_no_wh_hint_lbl)

	_btn_open_warehouse = Button.new()
	_btn_open_warehouse.name = "BtnOpenWarehouseFromMarket"
	_btn_open_warehouse.text = "前往開立商棧"
	_btn_open_warehouse.custom_minimum_size = Vector2(118.0, 26.0)
	_btn_open_warehouse.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_open_warehouse, [8, 2])
	_btn_open_warehouse.pressed.connect(func() -> void:
		if not _port_id.is_empty():
			open_warehouse_requested.emit(_port_id)
	)
	_no_wh_hint_row.add_child(_btn_open_warehouse)

	# 2. 對象顯示 ＋ 4 篩選凹槽鈕
	var ctrl_row := HBoxContainer.new()
	ctrl_row.add_theme_constant_override("separation", 8)
	left_vb.add_child(ctrl_row)

	_target_lbl = Label.new()
	_target_lbl.name = "ChannelTargetLabel"
	_target_lbl.text = "當前對象：—"
	_target_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_target_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_target_lbl.add_theme_font_override("font", _tb.bold_font())
	_target_lbl.add_theme_font_size_override("font_size", 14)
	_target_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	ctrl_row.add_child(_target_lbl)

	var flt_well: HBoxContainer = _tb.create_tab_well(ctrl_row, 4, 2, 4)
	var flt_specs: Array = [
		[FILTER_ALL, "全部 18 貨", "BtnFilterAll"],
		[FILTER_SPECIALTY, "特產", "BtnFilterSpecialty"],
		[FILTER_URGENT, "急單", "BtnFilterUrgent"],
		[FILTER_STOCKED, "現有貨", "BtnFilterStocked"],
	]
	for fs_v in flt_specs:
		var fs: Array = fs_v
		var f_key: String = String(fs[0])
		var fb := Button.new()
		fb.name = String(fs[2])
		fb.text = String(fs[1])
		fb.custom_minimum_size = Vector2(72.0, 26.0)
		fb.add_theme_font_size_override("font_size", 12)
		fb.pressed.connect(func() -> void: set_filter(f_key))
		flt_well.add_child(fb)
		_filter_buttons[f_key] = fb

	# 3. 單次量凹槽控制條 ＋ 2A 商棧急單提示
	var batch_row := HBoxContainer.new()
	batch_row.add_theme_constant_override("separation", 6)
	left_vb.add_child(batch_row)

	var b_prefix := Label.new()
	b_prefix.text = "單次量："
	b_prefix.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	b_prefix.add_theme_font_size_override("font_size", 13)
	b_prefix.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	batch_row.add_child(b_prefix)

	var batch_well: HBoxContainer = _tb.create_tab_well(batch_row, 4, 2, 4)
	for b_v in BATCH_OPTIONS:
		var bsz: int = int(b_v)
		var bb := Button.new()
		bb.name = "BtnBatch_%d" % bsz
		bb.text = "Max 全部" if bsz == 0 else "%d 件" % bsz
		bb.custom_minimum_size = Vector2(74.0 if bsz == 0 else 62.0, 26.0)
		bb.add_theme_font_size_override("font_size", 12)
		_tb.apply_numeric_font(bb)
		bb.pressed.connect(func() -> void: set_batch_size(bsz))
		batch_well.add_child(bb)
		_batch_buttons[bsz] = bb

	_urgent_wh_hint_lbl = Label.new()
	_urgent_wh_hint_lbl.name = "WarehouseUrgentHint"
	_urgent_wh_hint_lbl.text = "商棧直售按市價結算；欲交急單請先免稅裝船出售"
	_urgent_wh_hint_lbl.visible = false
	_urgent_wh_hint_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_urgent_wh_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_urgent_wh_hint_lbl.add_theme_font_size_override("font_size", 12)
	_urgent_wh_hint_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	batch_row.add_child(_urgent_wh_hint_lbl)

	# 4. 5 欄表頭與動態倉儲水位條
	var cap_row := HBoxContainer.new()
	cap_row.add_theme_constant_override("separation", 8)
	left_vb.add_child(cap_row)

	var left_cap_box := VBoxContainer.new()
	left_cap_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_cap_box.add_theme_constant_override("separation", 2)
	cap_row.add_child(left_cap_box)

	_left_cap_lbl = Label.new()
	_left_cap_lbl.name = "LeftCapacityLabel"
	_left_cap_lbl.text = "左側容量：∞ / ∞"
	_left_cap_lbl.add_theme_font_size_override("font_size", 12)
	_left_cap_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_left_cap_lbl)
	left_cap_box.add_child(_left_cap_lbl)

	var lbar_bg := ColorRect.new()
	lbar_bg.custom_minimum_size = Vector2(0.0, CAP_BAR_HEIGHT)
	lbar_bg.color = _assets.color_of("good_slot_bg")
	left_cap_box.add_child(lbar_bg)

	_left_cap_fill = ColorRect.new()
	_left_cap_fill.anchor_left = 0.0
	_left_cap_fill.anchor_top = 0.0
	_left_cap_fill.anchor_bottom = 1.0
	_left_cap_fill.anchor_right = 1.0
	_left_cap_fill.color = _assets.color_of("bronze_gold")
	lbar_bg.add_child(_left_cap_fill)

	var right_cap_box := VBoxContainer.new()
	right_cap_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_cap_box.add_theme_constant_override("separation", 2)
	cap_row.add_child(right_cap_box)

	_right_cap_lbl = Label.new()
	_right_cap_lbl.name = "RightCapacityLabel"
	_right_cap_lbl.text = "右側艙容：—"
	_right_cap_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_right_cap_lbl.add_theme_font_size_override("font_size", 12)
	_right_cap_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_right_cap_lbl)
	right_cap_box.add_child(_right_cap_lbl)

	var rbar_bg := ColorRect.new()
	rbar_bg.custom_minimum_size = Vector2(0.0, CAP_BAR_HEIGHT)
	rbar_bg.color = _assets.color_of("good_slot_bg")
	right_cap_box.add_child(rbar_bg)

	_right_cap_fill = ColorRect.new()
	_right_cap_fill.anchor_left = 0.0
	_right_cap_fill.anchor_top = 0.0
	_right_cap_fill.anchor_bottom = 1.0
	_right_cap_fill.anchor_right = 0.0
	_right_cap_fill.color = _assets.color_of("cargo_bar_green")
	rbar_bg.add_child(_right_cap_fill)

	# 5 欄表頭列
	var tbl_hdr := PanelContainer.new()
	var hdr_sb := StyleBoxFlat.new()
	hdr_sb.bg_color = _assets.color_of("ebony_wood")
	hdr_sb.border_color = _assets.color_of("bronze_gold")
	hdr_sb.border_width_bottom = 2
	hdr_sb.content_margin_left = 8.0
	hdr_sb.content_margin_right = 8.0
	hdr_sb.content_margin_top = 5.0
	hdr_sb.content_margin_bottom = 5.0
	tbl_hdr.add_theme_stylebox_override("panel", hdr_sb)
	left_vb.add_child(tbl_hdr)

	var hbox_hdr := HBoxContainer.new()
	hbox_hdr.add_theme_constant_override("separation", 8)
	tbl_hdr.add_child(hbox_hdr)

	var c1 := _make_hdr_lbl("貨品 / 供需四燈", 1.65, HORIZONTAL_ALIGNMENT_LEFT)
	_hdr_left_col_lbl = _make_hdr_lbl("市場現貨", 0.95, HORIZONTAL_ALIGNMENT_CENTER)
	_hdr_act_buy_lbl = _make_hdr_lbl("買入 / 裝船", 1.25, HORIZONTAL_ALIGNMENT_CENTER)
	_hdr_act_sell_lbl = _make_hdr_lbl("賣出 / 卸貨", 1.25, HORIZONTAL_ALIGNMENT_CENTER)
	_hdr_right_col_lbl = _make_hdr_lbl("船艙庫存", 0.95, HORIZONTAL_ALIGNMENT_RIGHT)
	for hl in [c1, _hdr_left_col_lbl, _hdr_act_buy_lbl, _hdr_act_sell_lbl, _hdr_right_col_lbl]:
		hbox_hdr.add_child(hl)

	var scroll := ScrollContainer.new()
	scroll.name = "MarketRowsScroll"
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_vb.add_child(scroll)

	_rows_vbox = VBoxContainer.new()
	_rows_vbox.name = "MarketRowsVBox"
	_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_vbox.add_theme_constant_override("separation", 4)
	scroll.add_child(_rows_vbox)

	_build_static_good_rows()


func _make_hdr_lbl(txt: String, ratio: float, align: int) -> Label:
	var l := Label.new()
	l.text = txt
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.size_flags_stretch_ratio = ratio
	l.horizontal_alignment = align
	l.add_theme_font_override("font", _tb.bold_font())
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", _assets.color_of("parchment_card"))
	return l


func _build_static_good_rows() -> void:
	_row_widgets.clear()
	var gid_arr: Array = []
	var goods: Array = _session.active_goods_list() if _session != null else []
	for idx in range(goods.size()):
		var g: Dictionary = goods[idx]
		var gid: String = String(g["good_id"])
		gid_arr.append(gid)

		var row_p := PanelContainer.new()
		row_p.name = "MarketRow_%s" % gid
		row_p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row_p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(idx, false, 8, 5))
		row_p.gui_input.connect(_on_row_gui_input.bind(gid))
		_rows_vbox.add_child(row_p)

		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		row_p.add_child(hb)

		# Col 1: 34x34 圖示 + 貨名/特產/急單印 + 4 格供需圓燈
		var col1 := HBoxContainer.new()
		col1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col1.size_flags_stretch_ratio = 1.65
		col1.add_theme_constant_override("separation", 8)
		hb.add_child(col1)

		var icon_slot := PanelContainer.new()
		_tb.style_good_icon_slot(icon_slot, 2)
		icon_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		col1.add_child(icon_slot)

		var icon := TextureRect.new()
		icon.texture = _assets.get_good_texture(gid)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = Vector2(GOOD_ICON_SIZE, GOOD_ICON_SIZE)
		icon_slot.add_child(icon)

		var name_vb := VBoxContainer.new()
		name_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_vb.add_theme_constant_override("separation", 3)
		col1.add_child(name_vb)

		var name_hb := HBoxContainer.new()
		name_hb.add_theme_constant_override("separation", 4)
		name_vb.add_child(name_hb)

		var name_lbl := Label.new()
		name_lbl.text = String(g.get("name_zh_tw", gid))
		name_lbl.add_theme_font_override("font", _tb.bold_font())
		name_lbl.add_theme_font_size_override("font_size", 14)
		name_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		name_hb.add_child(name_lbl)

		var star_lbl := Label.new()
		star_lbl.text = "★"
		star_lbl.visible = false
		star_lbl.add_theme_font_size_override("font_size", 13)
		star_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_gold"))
		name_hb.add_child(star_lbl)

		var urg_tag := _tb.make_seal_stamp("急", "vermilion", 18)
		urg_tag.visible = false
		urg_tag.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_hb.add_child(urg_tag)

		var lamp_hb := HBoxContainer.new()
		lamp_hb.name = "LampBox_%s" % gid
		lamp_hb.add_theme_constant_override("separation", 4)
		name_vb.add_child(lamp_hb)

		var lamps: Array = []
		for _li in range(LAMP_COUNT):
			var dot := ColorRect.new()
			dot.custom_minimum_size = Vector2(LAMP_SIZE_PX, LAMP_SIZE_PX)
			dot.color = _assets.color_of("lamp_off")
			lamp_hb.add_child(dot)
			lamps.append(dot)

		# Col 2: 左方庫存 ＋ 急單價明細
		var col2 := VBoxContainer.new()
		col2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col2.size_flags_stretch_ratio = 0.95
		col2.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		col2.add_theme_constant_override("separation", 1)
		hb.add_child(col2)

		var left_stk_lbl := Label.new()
		left_stk_lbl.text = "0 件"
		left_stk_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		left_stk_lbl.add_theme_font_size_override("font_size", 13)
		left_stk_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_numeric_font(left_stk_lbl)
		col2.add_child(left_stk_lbl)

		var urg_sub_lbl := Label.new()
		urg_sub_lbl.text = ""
		urg_sub_lbl.visible = false
		urg_sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		urg_sub_lbl.add_theme_font_size_override("font_size", 11)
		urg_sub_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
		_tb.apply_numeric_font(urg_sub_lbl)
		col2.add_child(urg_sub_lbl)

		# Col 3: 左行動鈕（買入 / 裝船）
		var btn_left := _make_dual_action_btn("BtnLeftAct_%s" % gid)
		btn_left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_left.size_flags_stretch_ratio = 1.25
		btn_left.pressed.connect(func() -> void: execute_row_action(gid, true))
		hb.add_child(btn_left)

		# Col 4: 右行動鈕（賣出 / 卸貨）
		var btn_right := _make_dual_action_btn("BtnRightAct_%s" % gid)
		btn_right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_right.size_flags_stretch_ratio = 1.25
		btn_right.pressed.connect(func() -> void: execute_row_action(gid, false))
		hb.add_child(btn_right)

		# Col 5: 右方庫存 ＋ 持倉均價
		var col5 := VBoxContainer.new()
		col5.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col5.size_flags_stretch_ratio = 0.95
		col5.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		col5.add_theme_constant_override("separation", 1)
		hb.add_child(col5)

		var right_stk_lbl := Label.new()
		right_stk_lbl.text = "0 件"
		right_stk_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		right_stk_lbl.add_theme_font_size_override("font_size", 13)
		right_stk_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_numeric_font(right_stk_lbl)
		col5.add_child(right_stk_lbl)

		var right_avg_lbl := Label.new()
		right_avg_lbl.text = "均價 —"
		right_avg_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		right_avg_lbl.add_theme_font_size_override("font_size", 11)
		right_avg_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_tb.apply_numeric_font(right_avg_lbl)
		col5.add_child(right_avg_lbl)

		_row_widgets[gid] = {
			"row_index": idx,
			"panel": row_p,
			"star_lbl": star_lbl,
			"urg_tag": urg_tag,
			"lamps": lamps,
			"left_stk_lbl": left_stk_lbl,
			"urg_sub_lbl": urg_sub_lbl,
			"btn_left": btn_left,
			"left_top_lbl": btn_left.get_node("DualBox/TopLbl"),
			"left_sub_lbl": btn_left.get_node("DualBox/SubLbl"),
			"btn_right": btn_right,
			"right_top_lbl": btn_right.get_node("DualBox/TopLbl"),
			"right_sub_lbl": btn_right.get_node("DualBox/SubLbl"),
			"right_stk_lbl": right_stk_lbl,
			"right_avg_lbl": right_avg_lbl,
		}
	_ordered_good_ids = PackedStringArray(gid_arr)
	if not _ordered_good_ids.is_empty():
		_selected_good_id = String(_ordered_good_ids[0])


func _make_dual_action_btn(node_name: String) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = ""
	btn.custom_minimum_size = Vector2(0.0, ACTION_BTN_HEIGHT)
	btn.clip_contents = true

	var vb := VBoxContainer.new()
	vb.name = "DualBox"
	vb.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vb.offset_left = 4.0
	vb.offset_right = -4.0
	vb.offset_top = 3.0
	vb.offset_bottom = -3.0
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 0)
	btn.add_child(vb)

	var top_lbl := Label.new()
	top_lbl.name = "TopLbl"
	top_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	top_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_lbl.add_theme_font_override("font", _tb.bold_font())
	top_lbl.add_theme_font_size_override("font_size", 12)
	top_lbl.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory"))
	_tb.apply_bold_numeric_font(top_lbl)
	vb.add_child(top_lbl)

	var sub_lbl := Label.new()
	sub_lbl.name = "SubLbl"
	sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sub_lbl.add_theme_font_size_override("font_size", 10)
	sub_lbl.add_theme_color_override("font_color", Color(0.95, 0.90, 0.80))
	_tb.apply_numeric_font(sub_lbl)
	vb.add_child(sub_lbl)
	return btn


func _build_right_intel_pane(parent: Control) -> void:
	var col_wrap := PanelContainer.new()
	col_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col_wrap.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col_wrap.size_flags_stretch_ratio = 1.0
	col_wrap.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(12, 2, true))
	parent.add_child(col_wrap)

	var scroll := ScrollContainer.new()
	scroll.name = "RightIntelScroll"
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col_wrap.add_child(scroll)

	var vb := VBoxContainer.new()
	vb.name = "RightIntelPane"
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 10)
	scroll.add_child(vb)

	# 區域 1：選中貨品標題卡（淡墨高亮橫條）
	var c1 := _make_intel_highlight(vb, "IntelCard1Header")
	var h1 := HBoxContainer.new()
	h1.add_theme_constant_override("separation", 8)
	c1.add_child(h1)

	var islot := PanelContainer.new()
	_tb.style_good_icon_slot(islot, 3)
	islot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	h1.add_child(islot)

	_intel_icon = TextureRect.new()
	_intel_icon.custom_minimum_size = Vector2(INTEL_ICON_SIZE, INTEL_ICON_SIZE)
	_intel_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_intel_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	islot.add_child(_intel_icon)

	var tvb := VBoxContainer.new()
	tvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tvb.add_theme_constant_override("separation", 2)
	h1.add_child(tvb)

	var top_nm := HBoxContainer.new()
	top_nm.add_theme_constant_override("separation", 6)
	tvb.add_child(top_nm)

	_intel_title_lbl = Label.new()
	_intel_title_lbl.text = "貨品"
	_intel_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_intel_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_intel_title_lbl.add_theme_font_size_override("font_size", 17)
	_intel_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	top_nm.add_child(_intel_title_lbl)

	_intel_spec_lbl = Label.new()
	_intel_spec_lbl.text = "★ 本港特產"
	_intel_spec_lbl.visible = false
	_intel_spec_lbl.add_theme_font_size_override("font_size", 12)
	_intel_spec_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	top_nm.add_child(_intel_spec_lbl)

	_intel_band_lbl = Label.new()
	_intel_band_lbl.text = "2 均衡"
	_intel_band_lbl.add_theme_font_override("font", _tb.bold_font())
	_intel_band_lbl.add_theme_font_size_override("font_size", 12)
	top_nm.add_child(_intel_band_lbl)

	var px_hb := HBoxContainer.new()
	px_hb.add_theme_constant_override("separation", 12)
	tvb.add_child(px_hb)

	_intel_base_lbl = Label.new()
	_intel_base_lbl.text = "基準價：—"
	_intel_base_lbl.add_theme_font_size_override("font_size", 12)
	_intel_base_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_intel_base_lbl)
	px_hb.add_child(_intel_base_lbl)

	_intel_spot_lbl = Label.new()
	_intel_spot_lbl.text = "本港現價：—"
	_intel_spot_lbl.add_theme_font_size_override("font_size", 13)
	_intel_spot_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_intel_spot_lbl)
	px_hb.add_child(_intel_spot_lbl)

	# 區域 2：30 天雙線價格走勢圖
	var c2 := _make_intel_section(vb, "IntelCard2Chart", "30 天價格走勢圖", "vermilion_red", "勢")

	var leg := Label.new()
	leg.text = "紅實線：本港市場價 ｜ 藍虛線：玩家帳簿價 ｜ 金線：持倉均價"
	leg.add_theme_font_size_override("font_size", 11)
	leg.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	c2.add_child(leg)

	_trend_chart = PriceTrendChart.new()
	_trend_chart.name = "MarketPriceTrendChart"
	c2.add_child(_trend_chart)

	_chart_summary_lbl = Label.new()
	_chart_summary_lbl.text = "區間：—"
	_chart_summary_lbl.add_theme_font_size_override("font_size", 12)
	_chart_summary_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_chart_summary_lbl)
	c2.add_child(_chart_summary_lbl)

	# 區域 3：全圖供需分析 — 本港牙行情報
	var c3 := _make_intel_section(vb, "IntelCard3Broker", "全圖供需分析 — 本港牙行情報", "bronze_gold", "牙")

	var sell_lbl := Label.new()
	sell_lbl.text = "最高價緊缺港（建議出貨）："
	sell_lbl.add_theme_font_size_override("font_size", 12)
	sell_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	c3.add_child(sell_lbl)

	_broker_sell_box = VBoxContainer.new()
	_broker_sell_box.name = "BrokerTopSellBox"
	_broker_sell_box.add_theme_constant_override("separation", 2)
	c3.add_child(_broker_sell_box)

	var buy_lbl := Label.new()
	buy_lbl.text = "最低價充裕港（建議進貨）："
	buy_lbl.add_theme_font_size_override("font_size", 12)
	buy_lbl.add_theme_color_override("font_color", _assets.color_of("chart_owner_blue"))
	c3.add_child(buy_lbl)

	_broker_buy_box = VBoxContainer.new()
	_broker_buy_box.name = "BrokerTopBuyBox"
	_broker_buy_box.add_theme_constant_override("separation", 2)
	c3.add_child(_broker_buy_box)

	# 區域 4：全圖供需分析 — 玩家帳簿
	var c4 := _make_intel_section(vb, "IntelCard4Owner", "全圖供需分析 — 玩家帳簿", "vermilion_red", "簿")

	_owner_summary_box = VBoxContainer.new()
	_owner_summary_box.name = "OwnerLedgerSummaryBox"
	_owner_summary_box.add_theme_constant_override("separation", 3)
	c4.add_child(_owner_summary_box)

	_owner_advice_lbl = Label.new()
	_owner_advice_lbl.text = ""
	_owner_advice_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_owner_advice_lbl.add_theme_font_size_override("font_size", 12)
	_owner_advice_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	c4.add_child(_owner_advice_lbl)


func _make_intel_highlight(parent: Node, card_name: String) -> VBoxContainer:
	var p := PanelContainer.new()
	p.name = card_name
	p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, true, 8, 6))
	parent.add_child(p)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 4)
	p.add_child(vb)
	return vb


func _make_intel_section(parent: Node, sec_name: String, title_txt: String, accent_key: String, seal_glyph: String) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.name = sec_name
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 4)
	parent.add_child(vb)
	_tb.create_ledger_section_header(vb, title_txt, accent_key, seal_glyph)
	return vb


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func _on_row_gui_input(event: InputEvent, gid: String) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			select_good(gid)


func open_modal(port_id: String, fleet_id: String = "", preferred_channel: String = GameSession.CHANNEL_MARKET_SHIP) -> void:
	_port_id = port_id
	_fleet_id = fleet_id
	_channel = preferred_channel if not preferred_channel.is_empty() else GameSession.CHANNEL_MARKET_SHIP
	_ensure_valid_channel()
	visible = true
	refresh()


func close_modal() -> void:
	if not visible:
		return
	visible = false
	modal_closed.emit()


func switch_fleet(fleet_id: String) -> void:
	_fleet_id = fleet_id
	if visible:
		_ensure_valid_channel()
		refresh()


func select_good(good_id: String) -> void:
	if _row_widgets.has(good_id):
		_selected_good_id = good_id
		if visible:
			_refresh_row_highlights()
			_refresh_intel_panel()


func set_channel(ch: String) -> void:
	_channel = ch
	_ensure_valid_channel()
	if visible:
		refresh()


func set_filter(flt: String) -> void:
	_filter_key = flt
	if visible:
		refresh()


func set_batch_size(sz: int) -> void:
	_batch_size = sz
	if visible:
		refresh()


func _active_docked_fleet() -> Fleet.FleetInstance:
	if _session == null or not _session.is_ready() or _port_id.is_empty():
		return null
	var world = _session.world()
	if not _fleet_id.is_empty():
		var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(_fleet_id)
		if fl != null and fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == _port_id:
			return fl
	return null


func _port_has_warehouse() -> bool:
	if _session == null or not _session.is_ready() or _port_id.is_empty():
		return false
	return _session.world().get_player_warehouse(_port_id, _session.player_id()) != null


func _ensure_valid_channel() -> void:
	var has_wh: bool = _port_has_warehouse()
	var has_fl: bool = _active_docked_fleet() != null
	if _channel == GameSession.CHANNEL_WH_SHIP:
		if not (has_wh and has_fl):
			_channel = GameSession.CHANNEL_MARKET_WH if has_wh else GameSession.CHANNEL_MARKET_SHIP
	elif _channel == GameSession.CHANNEL_MARKET_WH:
		if not has_wh:
			_channel = GameSession.CHANNEL_MARKET_SHIP
	elif _channel == GameSession.CHANNEL_MARKET_SHIP:
		if not has_fl and has_wh:
			_channel = GameSession.CHANNEL_MARKET_WH


func execute_row_action(good_id: String, is_left_action: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _port_id.is_empty():
		return {"ok": false, "error": "市場尚未就緒"}
	_selected_good_id = good_id
	var fl: Fleet.FleetInstance = _active_docked_fleet()
	var fid: String = fl.fleet_id if fl != null else ""
	var res: Dictionary = _session.execute_market_channel_action(
		_port_id, fid, _channel, good_id, is_left_action, _batch_size
	)
	if bool(res.get("ok", false)):
		refresh()
		world_state_mutated.emit(String(res.get("message", "交易完成")))
	else:
		world_state_mutated.emit(String(res.get("error", "操作無法執行")))
	return res


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _port_id.is_empty():
		return
	var has_wh: bool = _port_has_warehouse()
	var fl: Fleet.FleetInstance = _active_docked_fleet()
	var has_fl: bool = (fl != null)

	var psum: Dictionary = _session.get_port_summary(_port_id)
	var depth_zh: String = "深水港" if String(psum.get("harbor_depth", "shallow")) == "deep" else "淺水港"
	var tax_txt: String = _session.city_trade_tax_text(_port_id)
	_title_lbl.text = "%s — 港口雙價市場" % String(psum.get("name_zh", _port_id))
	_subtitle_lbl.text = "%s · 貿易稅率 %s · 庫銀 %s" % [depth_zh, tax_txt, _session.format_player_silver_2dp()]

	_btn_ch_mkt_ship.disabled = not has_fl
	_btn_ch_mkt_wh.disabled = not has_wh
	_btn_ch_wh_ship.disabled = not (has_wh and has_fl)
	_no_wh_hint_row.visible = not has_wh
	_no_wh_hint_lbl.visible = not has_wh

	_style_channel_btn(_btn_ch_mkt_ship, _channel == GameSession.CHANNEL_MARKET_SHIP)
	_style_channel_btn(_btn_ch_mkt_wh, _channel == GameSession.CHANNEL_MARKET_WH)
	_style_channel_btn(_btn_ch_wh_ship, _channel == GameSession.CHANNEL_WH_SHIP)

	if _channel == GameSession.CHANNEL_MARKET_SHIP:
		_target_lbl.text = "當前對象：%s" % (_session.fleet_display_name(fl) if fl != null else "本港無停泊船隊（僅供看盤）")
		_hdr_left_col_lbl.text = "市場現貨"
		_hdr_act_buy_lbl.text = "買入上船（含稅）"
		_hdr_act_sell_lbl.text = "賣出（含急單優先）"
		_hdr_right_col_lbl.text = "船艙庫存"
	elif _channel == GameSession.CHANNEL_MARKET_WH:
		_target_lbl.text = "當前對象：%s本號商棧" % String(psum.get("name_zh", _port_id))
		_hdr_left_col_lbl.text = "市場現貨"
		_hdr_act_buy_lbl.text = "直購入棧（含稅）"
		_hdr_act_sell_lbl.text = "商棧直售（純市價）"
		_hdr_right_col_lbl.text = "商棧庫存"
	else:
		_target_lbl.text = "當前對象：本號商棧 ⇄ %s" % (_session.fleet_display_name(fl) if fl != null else "—")
		_hdr_left_col_lbl.text = "商棧庫存"
		_hdr_act_buy_lbl.text = "裝載上船 →"
		_hdr_act_sell_lbl.text = "← 卸入商棧"
		_hdr_right_col_lbl.text = "船艙庫存"

	for f_k in _filter_buttons:
		var fb: Button = _filter_buttons[f_k] as Button
		if String(f_k) == _filter_key:
			_tb.style_compact_active_subtab(fb, [8, 2])
		else:
			_tb.style_compact_inactive_subtab(fb, [8, 2])

	for b_k in _batch_buttons:
		var bb: Button = _batch_buttons[b_k] as Button
		if int(b_k) == _batch_size:
			_tb.style_compact_active_subtab(bb, [8, 2])
		else:
			_tb.style_compact_inactive_subtab(bb, [8, 2])

	_refresh_capacity_bars(fl)

	var rows: Array = _session.build_market_counter_rows(_port_id, fl, _channel, _batch_size)
	var any_urgent: bool = false
	var visible_idx: int = 0
	for r_v in rows:
		var r: Dictionary = r_v
		var gid: String = String(r["good_id"])
		var has_urg: bool = bool(r["has_urgent"])
		if has_urg:
			any_urgent = true
		var show_row: bool = true
		if _filter_key == FILTER_SPECIALTY:
			show_row = bool(r["is_specialty"])
		elif _filter_key == FILTER_URGENT:
			show_row = has_urg
		elif _filter_key == FILTER_STOCKED:
			show_row = bool(r["has_player_stock"])

		var w: Dictionary = _row_widgets[gid]
		var rp: PanelContainer = w["panel"] as PanelContainer
		rp.visible = show_row
		if show_row:
			visible_idx += 1
		(w["star_lbl"] as Label).visible = bool(r["is_specialty"])
		(w["urg_tag"] as Control).visible = has_urg
		_update_lamps(w["lamps"] as Array, int(r["band"]))
		(w["left_stk_lbl"] as Label).text = String(r["left_stock_text"])

		var u_sub: Label = w["urg_sub_lbl"] as Label
		if has_urg and _channel != GameSession.CHANNEL_WH_SHIP:
			u_sub.text = String(r["urgent_badge_text"])
			u_sub.visible = true
		else:
			u_sub.visible = false

		var q: Dictionary = r["quotes"]
		var bl: Button = w["btn_left"] as Button
		var br: Button = w["btn_right"] as Button
		bl.disabled = not bool(q["left_enabled"])
		br.disabled = not bool(q["right_enabled"])
		_tb.style_primary_button(bl, [8, 3], "regular")
		_tb.style_secondary_button(br, [8, 3], "regular")
		(w["left_top_lbl"] as Label).text = String(q["left_top_text"])
		(w["left_sub_lbl"] as Label).text = String(q["left_sub_text"])
		(w["right_top_lbl"] as Label).text = String(q["right_top_text"])
		(w["right_sub_lbl"] as Label).text = String(q["right_sub_text"])

		(w["right_stk_lbl"] as Label).text = String(r["right_stock_text"])
		(w["right_avg_lbl"] as Label).text = String(r["right_avg_cost_text"])

	_urgent_wh_hint_lbl.visible = (_channel == GameSession.CHANNEL_MARKET_WH and any_urgent)
	_refresh_row_highlights()
	_refresh_intel_panel()


func _style_channel_btn(btn: Button, is_selected: bool) -> void:
	if btn.disabled:
		_tb.style_secondary_button(btn, [10, 4], "regular")
	elif is_selected:
		_tb.style_active_subtab(btn, [10, 4], "regular")
	else:
		_tb.style_inactive_subtab(btn, [10, 4], "regular")


func _refresh_capacity_bars(fl: Fleet.FleetInstance) -> void:
	if _channel == GameSession.CHANNEL_WH_SHIP:
		_left_cap_lbl.text = "本號商棧容量：∞ / ∞"
	else:
		_left_cap_lbl.text = "港口市場庫存：∞ / ∞"
	_left_cap_fill.anchor_right = 1.0
	_left_cap_fill.color = _assets.color_of("bronze_gold")

	if _channel == GameSession.CHANNEL_MARKET_WH:
		_right_cap_lbl.text = "本號商棧容量：∞ / ∞"
		_right_cap_fill.anchor_right = 1.0
		_right_cap_fill.color = _assets.color_of("bronze_gold")
		return

	if fl == null:
		_right_cap_lbl.text = "船艙容積：無停泊船隊"
		_right_cap_fill.anchor_right = 0.0
		_right_cap_fill.color = _assets.color_of("lamp_off")
		return

	var used_bf: Array = _session.fleet_used_cargo_space_big(fl)
	var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
	var used_txt: String = _session.format_frac_decimal(used_bf, 1)
	var cap_txt: String = _session.format_frac_decimal(cap_bf, 0)
	var ratio_bf: Array = BigFrac.zero()
	if not BigFrac.is_zero(cap_bf):
		ratio_bf = BigFrac.div(used_bf, cap_bf)
	var pct_txt: String = _session.format_frac_pct(ratio_bf, 0)
	_right_cap_lbl.text = "船艙容積：%s / %s 格 (%s)" % [used_txt, cap_txt, pct_txt]

	var bar_col: Color = _assets.color_of("cargo_bar_green")
	if BigFrac.cmp(ratio_bf, BigFrac.make_ints(CARGO_CRIT_NUM, PCT_DEN)) >= 0:
		bar_col = _assets.color_of("cargo_bar_red")
	elif BigFrac.cmp(ratio_bf, BigFrac.make_ints(CARGO_WARN_NUM, PCT_DEN)) >= 0:
		bar_col = _assets.color_of("cargo_bar_amber")
	_right_cap_fill.color = bar_col

	var pct_str: String = _session.format_frac_decimal(ratio_bf, 4)
	_right_cap_fill.anchor_right = clampf(pct_str.to_float(), 0.0, 1.0)


func _update_lamps(lamps: Array, band: int) -> void:
	var lit_cnt: int = clampi(band, 0, LAMP_COUNT)
	var off_c: Color = _assets.color_of("lamp_off")
	var lit_c: Color = off_c
	if lit_cnt == 1:
		lit_c = _assets.color_of("lamp_1_red")
	elif lit_cnt == 2:
		lit_c = _assets.color_of("lamp_2_amber")
	elif lit_cnt == 3:
		lit_c = _assets.color_of("lamp_3_green")
	elif lit_cnt >= 4:
		lit_c = _assets.color_of("lamp_4_blue")
	for i in range(lamps.size()):
		var dot: ColorRect = lamps[i] as ColorRect
		dot.color = lit_c if i < lit_cnt else off_c


func _refresh_row_highlights() -> void:
	for gid_s in _ordered_good_ids:
		var gid: String = String(gid_s)
		var w: Dictionary = _row_widgets[gid]
		var rp: PanelContainer = w["panel"] as PanelContainer
		var is_sel: bool = (gid == _selected_good_id)
		rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(int(w["row_index"]), is_sel, 8, 5))


func _refresh_intel_panel() -> void:
	if _session == null or _port_id.is_empty() or _selected_good_id.is_empty():
		return
	var intel: Dictionary = _session.build_market_good_intel(_port_id, _selected_good_id)
	_last_intel_snapshot = intel.duplicate(true)
	if intel.is_empty():
		return

	_intel_icon.texture = _assets.get_good_texture(_selected_good_id)
	_intel_title_lbl.text = String(intel.get("name_zh", _selected_good_id))
	_intel_spec_lbl.visible = bool(intel.get("is_specialty", false))

	var band: int = int(intel.get("band", 2))
	_intel_band_lbl.text = String(intel.get("band_label", "2 均衡"))
	_intel_band_lbl.add_theme_color_override("font_color", _assets.color_of("band_%d" % band))

	_intel_base_lbl.text = "基準價：%s" % String(intel.get("base_price_text", "—"))
	_intel_spot_lbl.text = "本港現價：%s" % String(intel.get("spot_price_text", "—"))

	var hist_pts: Array = intel.get("history_points", [])
	_trend_chart.set_series(
		hist_pts,
		int(intel.get("money_scale", 100)),
		_assets,
		_tb,
		int(intel.get("player_weighted_avg_raw", -1))
	)
	_chart_summary_lbl.text = "區間 %s ~ %s ｜ 最新市場 %s / 帳簿 %s（共 %d 日）" % [
		String(intel.get("min_price_text", "—")),
		String(intel.get("max_price_text", "—")),
		String(intel.get("latest_market_text", "—")),
		String(intel.get("latest_owner_text", "—")),
		hist_pts.size(),
	]

	_clear_children(_broker_sell_box)
	var b_sell: Array = intel.get("broker_top_sell", [])
	if b_sell.is_empty():
		_add_intel_line(_broker_sell_box, "暫無外部牙行情報", "secondary_ink")
	else:
		for bs_v in b_sell:
			var bs: Dictionary = bs_v
			var urg_s: String = " [急單 %s]" % String(bs["urgent_price_text"]) if bool(bs["has_urgent"]) else ""
			var txt: String = "• %s：%s%s %s" % [String(bs["name_zh"]), String(bs["price_text"]), urg_s, String(bs["age_text"])]
			_add_intel_line(_broker_sell_box, txt, "profit_green" if bool(bs["has_urgent"]) else "charcoal_ink")

	_clear_children(_broker_buy_box)
	var b_buy: Array = intel.get("broker_top_buy", [])
	if b_buy.is_empty():
		_add_intel_line(_broker_buy_box, "暫無外部牙行情報", "secondary_ink")
	else:
		for bb_v in b_buy:
			var bb: Dictionary = bb_v
			var txt_b: String = "• %s：%s %s" % [String(bb["name_zh"]), String(bb["price_text"]), String(bb["age_text"])]
			_add_intel_line(_broker_buy_box, txt_b, "charcoal_ink")

	_clear_children(_owner_summary_box)
	var oh: Dictionary = intel.get("owner_highest", {})
	var ol: Dictionary = intel.get("owner_lowest", {})
	if not oh.is_empty():
		_add_intel_line(_owner_summary_box, "帳簿最高價：%s %s %s" % [String(oh["name_zh"]), String(oh["price_text"]), String(oh["age_text"])], "profit_green")
	else:
		_add_intel_line(_owner_summary_box, "帳簿最高價：暫無紀錄", "secondary_ink")
	if not ol.is_empty():
		_add_intel_line(_owner_summary_box, "帳簿最低價：%s %s %s" % [String(ol["name_zh"]), String(ol["price_text"]), String(ol["age_text"])], "chart_owner_blue")
	else:
		_add_intel_line(_owner_summary_box, "帳簿最低價：暫無紀錄", "secondary_ink")

	var hld: Dictionary = intel.get("holdings", {})
	_add_intel_line(
		_owner_summary_box,
		"本號總持倉：%s ｜ 加權均價：%s" % [String(hld.get("total_held_text", "0 件")), String(hld.get("weighted_avg_text", "—"))],
		"charcoal_ink"
	)
	_owner_advice_lbl.text = String(intel.get("spread_advice", ""))


func _add_intel_line(box: VBoxContainer, txt: String, col_key: String) -> void:
	var lbl := Label.new()
	lbl.text = txt
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", _assets.color_of(col_key))
	_tb.apply_numeric_font(lbl)
	box.add_child(lbl)


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func listed_good_ids() -> PackedStringArray:
	return _ordered_good_ids


func visible_row_count() -> int:
	var cnt: int = 0
	for gid_s in _ordered_good_ids:
		var w: Dictionary = _row_widgets[String(gid_s)]
		if (w["panel"] as PanelContainer).visible:
			cnt += 1
	return cnt


func selected_good_id() -> String:
	return _selected_good_id


func current_channel() -> String:
	return _channel


func current_port_id() -> String:
	return _port_id


func current_fleet_id() -> String:
	return _fleet_id


func last_intel_snapshot() -> Dictionary:
	return _last_intel_snapshot.duplicate(true)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"title_label": _title_lbl,
		"subtitle_label": _subtitle_lbl,
		"btn_channel_market_ship": _btn_ch_mkt_ship,
		"btn_channel_market_wh": _btn_ch_mkt_wh,
		"btn_channel_wh_ship": _btn_ch_wh_ship,
		"no_warehouse_hint": _no_wh_hint_lbl,
		"btn_open_warehouse": _btn_open_warehouse,
		"target_label": _target_lbl,
		"warehouse_urgent_hint": _urgent_wh_hint_lbl,
		"left_capacity_label": _left_cap_lbl,
		"right_capacity_label": _right_cap_lbl,
		"filter_buttons": _filter_buttons,
		"batch_buttons": _batch_buttons,
		"rows_vbox": _rows_vbox,
		"row_widgets": _row_widgets,
		"trend_chart": _trend_chart,
		"chart_summary_label": _chart_summary_lbl,
		"broker_sell_box": _broker_sell_box,
		"broker_buy_box": _broker_buy_box,
		"owner_summary_box": _owner_summary_box,
		"owner_advice_label": _owner_advice_lbl,
	}
