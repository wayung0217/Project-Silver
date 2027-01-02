extends Control
## G9C Stage 3「港口雙價市場」（路線 1B 單行銅牌快按，x=36, y=84, w=1496, h=964）：
## 1. 掛載於左中互斥舞台，嚴格位於右側安全線 x=1560 以內，絕不遮擋常駐 FleetSidebar；
## 2. 全面換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UITabBar、UIInkDivider、
##    UIPaperGridFrame（左與右中下採素雅雙重朱絲框，右上 30 日走勢圖獨用滿格方格紙）、UIBeadGauge、UISealBadge、UICompactCoinButton 與 UIMotion；
## 3. 保留三通道（市場⇄船艙 / 市場⇄商棧 / 商棧⇄船艙）、五檔單次量、4 篩選與 20 項啟用貨物原地預建列；
##    右欄重構為「基本面＋走勢圖」「持倉＋批量精算預覽」「外港前三排行＋特產產地」三卡，零重複現價、零舊四宮格。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(port_id: String)
signal open_broker_guild_requested(good_id: String)

const BigFrac = preload("res://core/num/big_frac.gd")
const Int128Math = preload("res://core/num/int128_math.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const UICompactCoinButton = preload("res://ui/components/ui_compact_coin_button.gd")
const PriceTrendChart = preload("res://ui/world_map/price_trend_chart.gd")

const FILTER_ALL: String = "all"
const FILTER_SPECIALTY: String = "specialty"
const FILTER_URGENT: String = "urgent"
const FILTER_STOCKED: String = "stocked"

const FILTER_KEYS: Array[String] = [FILTER_ALL, FILTER_SPECIALTY, FILTER_URGENT, FILTER_STOCKED]
const BATCH_OPTIONS: Array = [1, 10, 50, 100, 0]
const CHANNEL_KEYS: Array[String] = [
	GameSession.CHANNEL_MARKET_SHIP,
	GameSession.CHANNEL_MARKET_WH,
	GameSession.CHANNEL_WH_SHIP,
]

const GOOD_ICON_SIZE: int = 28
const INTEL_ICON_SIZE: int = 38
const SUPPLY_BEAD_COUNT: int = 4
const SUPPLY_BEAD_PX: int = 16
## 表頭右側補位寬度（對齊列區捲軸安全軌道）。單位：px。來源：AGENTS.md 第19條 14~16px
const HEADER_GUTTER_PX: int = 14
const BODY_SCROLL_GUTTER_PX: int = 14
const NO_OUTER_SCROLL_MIN_VP_H: float = 1000.0
const ROW_HEIGHT_PX: int = 54
const ROW_SEP_PX: int = 4
const ROW_PITCH_PX: int = ROW_HEIGHT_PX + ROW_SEP_PX
const DEFAULT_SCROLL_VISIBLE_ROWS: int = 9
const MIN_SCROLL_VISIBLE_ROWS: int = 6
const MIN_ROWS_SCROLL_H_PX: float = 260.0
const FRAME_SAFE_MARGIN_PX: float = 16.0
const MIN_FRAME_W_PX: float = 960.0
const MIN_FRAME_H_PX: float = 520.0
const COIN_BTN_MIN_W: int = 138
const PCT_DEN: int = 100
const FRAME_MARGIN_PX: int = 36
const EXT_RANK_SLOT_COUNT: int = 3
const QUOTE_DISPLAY_DECIMALS: int = 2
const INTEGRAL_PRICING_TOOLTIP: String = "連續積分計價說明：本市集採連續供需曲線積分計價，單次大宗交易與拆成多次小額交易之總銀兩完全相等，無須手動分批下單。"
const ZERO_DEMAND_FLOOR_TOOLTIP: String = "本港無居民或工坊消耗此貨，除急單外售入將按底價結算"

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#1F5E46")
const INK_LOSS := Color("#8E261E")
const INK_BLUE := Color("#2B5B84")
const INK_BRONZE := Color("#6E5229")
const INK_WORKSHOP_RAW := Color("#9C4A1A")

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

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _subtitle_lbl: Label = null

var _channel_tab_bar: UITabBar = null
var _btn_ch_mkt_ship: Button = null
var _btn_ch_mkt_wh: Button = null
var _btn_ch_wh_ship: Button = null
var _no_wh_hint_row: HBoxContainer = null
var _no_wh_hint_lbl: Label = null
var _btn_open_warehouse: Button = null

var _target_lbl: Label = null
var _cargo_bar: UIPhysicalBar = null
var _wh_cap_lbl: Label = null
var _urgent_wh_hint_lbl: Label = null
var _filter_tab_bar: UITabBar = null
var _batch_tab_bar: UITabBar = null
var _filter_buttons: Dictionary = {}
var _batch_buttons: Dictionary = {}

var _hdr_supply_lbl: Label = null
var _hdr_left_col_lbl: Label = null
var _hdr_act_buy_lbl: Label = null
var _hdr_act_sell_lbl: Label = null
var _hdr_right_col_lbl: Label = null
var _left_cap_lbl: Label = null
var _right_cap_lbl: Label = null
var _body_scroll: ScrollContainer = null
var _body_scroll_wrap: MarginContainer = null
var _body_split: HBoxContainer = null
var _rows_scroll: ScrollContainer = null
var _rows_vbox: VBoxContainer = null
var _counter_footer_lbl: Label = null
var _row_widgets: Dictionary = {}
var _ordered_good_ids: PackedStringArray = PackedStringArray()

# 右上卡：產品資訊卡（素宣紙，直出決策情報、零 [詳]、零盒中盒）
var _intel_icon: TextureRect = null
var _intel_title_lbl: Label = null
var _intel_spec_lbl: Label = null
var _intel_role_lbl: Label = null
var _intel_band_lbl: Label = null
var _intel_badges_box: VBoxContainer = null
var _intel_role_row: HBoxContainer = null
var _intel_role_slots: Dictionary = {}
var _intel_class_row: HBoxContainer = null
var _intel_class_slots: Dictionary = {}
var _intel_ws_note_lbl: Label = null
var _intel_base_val_lbl: Label = null
var _intel_prod_val_lbl: Label = null
var _intel_cons_val_lbl: Label = null
var _intel_cons_sub_lbl: Label = null
var _intel_breakdown_lbl: Label = null
var _intel_urgent_lbl: Label = null
var _trend_chart: PriceTrendChart = null

# 右下整合卡：當次交易精算與外港行情（素雅雙重朱絲框，減法重構）
var _preview_buy_row: HBoxContainer = null
var _preview_buy_lbl: Label = null
var _preview_buy_impact_tag: Label = null
var _preview_buy_sub_lbl: Label = null
var _preview_sell_row: HBoxContainer = null
var _preview_sell_lbl: Label = null
var _preview_sell_impact_tag: Label = null
var _preview_sell_sub_lbl: Label = null
var _preview_transfer_lbl: Label = null
var _broker_sell_title_lbl: Label = null
var _broker_sell_box: VBoxContainer = null
var _broker_buy_box: VBoxContainer = null
var _sell_rank_cards: Array = []
var _buy_rank_cards: Array = []
var _specialty_origin_lbl: Label = null



func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED and _frame_panel != null:
		_clamp_frame_to_stage()


func _clamp_frame_to_stage() -> void:
	if _frame_panel == null or _assets == null:
		return
	var rcfg: Dictionary = _assets.market_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var req_x: float = float(int(rcfg.get("x", 36)))
	var req_y: float = float(maxi(int(FRAME_SAFE_MARGIN_PX), int(rcfg.get("y", 84)) - top_h))
	var req_w: float = float(int(rcfg.get("w", 1496)))
	var req_h: float = float(int(rcfg.get("h", 964)))

	var stage_sz: Vector2 = size
	if stage_sz.x <= 1.0 or stage_sz.y <= 1.0:
		if is_inside_tree():
			var vp_sz: Vector2 = get_viewport_rect().size
			var sb_w: float = float(_assets.fleet_sidebar_width()) if _assets.has_method("fleet_sidebar_width") else 360.0
			stage_sz = Vector2(maxf(MIN_FRAME_W_PX, vp_sz.x - sb_w), maxf(MIN_FRAME_H_PX, vp_sz.y - float(top_h)))
		else:
			stage_sz = Vector2(req_w + req_x * 2.0, req_h + FRAME_SAFE_MARGIN_PX * 2.0)

	var max_w: float = maxf(640.0, stage_sz.x - FRAME_SAFE_MARGIN_PX * 2.0)
	var max_h: float = maxf(480.0, stage_sz.y - FRAME_SAFE_MARGIN_PX * 2.0)
	var lw: float = minf(req_w, max_w)
	var lh: float = minf(req_h, max_h)
	var lx: float = clampf(req_x, FRAME_SAFE_MARGIN_PX, maxf(FRAME_SAFE_MARGIN_PX, stage_sz.x - FRAME_SAFE_MARGIN_PX - lw))
	var ly: float = clampf(req_y, FRAME_SAFE_MARGIN_PX, maxf(FRAME_SAFE_MARGIN_PX, stage_sz.y - FRAME_SAFE_MARGIN_PX - lh))

	_frame_panel.offset_left = lx
	_frame_panel.offset_top = ly
	_frame_panel.offset_right = lx + lw
	_frame_panel.offset_bottom = ly + lh
	if _rows_scroll != null:
		_snap_market_scroll_height()
	if _body_scroll != null:
		_update_body_scroll_mode()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "MarketModalBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "MarketModalFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.clip_contents = false
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_frame_panel.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	add_child(_frame_panel)
	_clamp_frame_to_stage()

	var root_vb := VBoxContainer.new()
	root_vb.name = "MarketRootVBox"
	root_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(root_vb)

	# 置頂烏木嵌銅標題木匾（含牙行商會入口與古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "港口雙價市場", "港稅 —", true, false)
	_plaque.close_requested.connect(close_modal)
	root_vb.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_subtitle_lbl = _plaque.get_subtitle_label()
	_tb.apply_numeric_font(_subtitle_lbl)

	var close_btn: Button = _plaque.get_close_button()
	if close_btn != null:
		close_btn.tooltip_text = "關閉（Esc 或右鍵）"

	var hdr_row: HBoxContainer = _plaque.get_header_row()
	var btn_guild := Button.new()
	btn_guild.name = "BtnOpenBrokerGuild"
	btn_guild.text = "牙行商會"
	btn_guild.custom_minimum_size = Vector2(104.0, 34.0)
	btn_guild.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_guild.focus_mode = Control.FOCUS_NONE
	btn_guild.tooltip_text = "開啟十八港牙行行情與商會總覽"
	btn_guild.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_guild, [12, 5], "regular")
	UIMotion.attach_button_feedback(btn_guild)
	btn_guild.pressed.connect(func() -> void: open_broker_guild_requested.emit(_selected_good_id))
	hdr_row.add_child(btn_guild)
	if close_btn != null:
		hdr_row.move_child(btn_guild, close_btn.get_index())

	# 工具列第一排：三通道青銅凸牌／胡桃木凹槽 ＋ 五檔批量切換（無 × 符號）
	var bar1 := HBoxContainer.new()
	bar1.name = "MarketToolbarRow1"
	bar1.add_theme_constant_override("separation", 16)
	root_vb.add_child(bar1)

	_channel_tab_bar = UITabBar.new()
	_channel_tab_bar.name = "ChannelTabBar"
	_channel_tab_bar.custom_minimum_size = Vector2(468.0, 38.0)
	_channel_tab_bar.setup(_assets, _tb, [
		{"id": GameSession.CHANNEL_MARKET_SHIP, "label": "市場 ⇄ 船艙"},
		{"id": GameSession.CHANNEL_MARKET_WH, "label": "市場 ⇄ 商棧"},
		{"id": GameSession.CHANNEL_WH_SHIP, "label": "商棧 ⇄ 船艙"},
	], 0, false, 38, 12, 0.58)
	_channel_tab_bar.tab_changed.connect(func(_idx: int, tid: String) -> void: set_channel(tid))
	bar1.add_child(_channel_tab_bar)

	var ch_btns: Array[Button] = _channel_tab_bar.get_buttons()
	_btn_ch_mkt_ship = ch_btns[0]
	_btn_ch_mkt_wh = ch_btns[1]
	_btn_ch_wh_ship = ch_btns[2]
	_btn_ch_mkt_ship.name = "BtnChannelMarketShip"
	_btn_ch_mkt_wh.name = "BtnChannelMarketWh"
	_btn_ch_wh_ship.name = "BtnChannelWhShip"

	var spacer1 := Control.new()
	spacer1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar1.add_child(spacer1)

	var batch_lbl := Label.new()
	batch_lbl.text = "單次數量"
	batch_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	batch_lbl.add_theme_font_size_override("font_size", 13)
	batch_lbl.add_theme_color_override("font_color", INK_SUB)
	bar1.add_child(batch_lbl)

	var batch_items: Array = []
	for b_v in BATCH_OPTIONS:
		var bsz: int = int(b_v)
		batch_items.append({"id": str(bsz), "label": "最大" if bsz == 0 else str(bsz)})
	_batch_tab_bar = UITabBar.new()
	_batch_tab_bar.name = "BatchTabBar"
	_batch_tab_bar.custom_minimum_size = Vector2(360.0, 36.0)
	_batch_tab_bar.setup(_assets, _tb, batch_items, 1, true, 36, 6)
	_batch_tab_bar.tab_changed.connect(func(_idx: int, tid: String) -> void: set_batch_size(int(tid)))
	bar1.add_child(_batch_tab_bar)

	var b_btns: Array[Button] = _batch_tab_bar.get_buttons()
	for i in range(BATCH_OPTIONS.size()):
		var bsz2: int = int(BATCH_OPTIONS[i])
		b_btns[i].name = "BtnBatch_%d" % bsz2
		b_btns[i].add_theme_font_size_override("font_size", 14)
		_tb.apply_numeric_font(b_btns[i])
		_batch_buttons[bsz2] = b_btns[i]

	# 工具列第二排：篩選頁籤 ＋ 交易對象標題（容量木槽已移入左欄帳冊頂端）
	var bar2 := HBoxContainer.new()
	bar2.name = "MarketToolbarRow2"
	bar2.add_theme_constant_override("separation", 14)
	root_vb.add_child(bar2)

	_filter_tab_bar = UITabBar.new()
	_filter_tab_bar.name = "FilterTabBar"
	_filter_tab_bar.custom_minimum_size = Vector2(432.0, 34.0)
	_filter_tab_bar.setup(_assets, _tb, [
		{"id": FILTER_ALL, "label": "全部貨品"},
		{"id": FILTER_SPECIALTY, "label": "本港特產"},
		{"id": FILTER_URGENT, "label": "急單"},
		{"id": FILTER_STOCKED, "label": "自有庫存"},
	], 0, true, 34, 8)
	_filter_tab_bar.tab_changed.connect(func(_idx: int, tid: String) -> void: set_filter(tid))
	bar2.add_child(_filter_tab_bar)

	var f_btns: Array[Button] = _filter_tab_bar.get_buttons()
	var f_names: Array[String] = ["BtnFilterAll", "BtnFilterSpecialty", "BtnFilterUrgent", "BtnFilterStocked"]
	for i in range(FILTER_KEYS.size()):
		f_btns[i].name = f_names[i]
		f_btns[i].add_theme_font_size_override("font_size", 14)
		_filter_buttons[FILTER_KEYS[i]] = f_btns[i]

	var target_spacer := Control.new()
	target_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	target_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar2.add_child(target_spacer)

	_target_lbl = Label.new()
	_target_lbl.name = "ChannelTargetLabel"
	_target_lbl.text = "對象：—"
	_target_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_target_lbl.add_theme_font_override("font", _tb.bold_font())
	_target_lbl.add_theme_font_size_override("font_size", 14)
	_target_lbl.add_theme_color_override("font_color", INK_DARK)
	bar2.add_child(_target_lbl)

	_left_cap_lbl = Label.new()
	_left_cap_lbl.name = "LeftCapacityLabel"
	_left_cap_lbl.visible = false
	_left_cap_lbl.text = "市場現貨充裕"
	_left_cap_lbl.add_theme_font_size_override("font_size", 12)
	_left_cap_lbl.add_theme_color_override("font_color", INK_SUB)
	bar2.add_child(_left_cap_lbl)

	_right_cap_lbl = Label.new()
	_right_cap_lbl.name = "RightCapacityLabel"
	_right_cap_lbl.visible = false
	_right_cap_lbl.text = "船艙容積：—"
	_right_cap_lbl.add_theme_font_size_override("font_size", 12)
	_right_cap_lbl.add_theme_color_override("font_color", INK_SUB)
	bar2.add_child(_right_cap_lbl)

	# 提示列（僅在無商棧或商棧急單時浮現，無雜訊）
	_no_wh_hint_row = HBoxContainer.new()
	_no_wh_hint_row.name = "NoWarehouseHintRow"
	_no_wh_hint_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_no_wh_hint_row.add_theme_constant_override("separation", 10)
	_no_wh_hint_row.visible = false
	root_vb.add_child(_no_wh_hint_row)

	_no_wh_hint_lbl = Label.new()
	_no_wh_hint_lbl.name = "NoWarehouseHint"
	_no_wh_hint_lbl.text = "本港尚未設立本號商棧，商棧相關交易通道暫不可用"
	_no_wh_hint_lbl.visible = false
	_no_wh_hint_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_no_wh_hint_lbl.add_theme_font_size_override("font_size", 13)
	_no_wh_hint_lbl.add_theme_color_override("font_color", INK_LOSS)
	_no_wh_hint_row.add_child(_no_wh_hint_lbl)

	_btn_open_warehouse = Button.new()
	_btn_open_warehouse.name = "BtnOpenWarehouseFromMarket"
	_btn_open_warehouse.text = "設立商棧"
	_btn_open_warehouse.custom_minimum_size = Vector2(104.0, 30.0)
	_btn_open_warehouse.focus_mode = Control.FOCUS_NONE
	_btn_open_warehouse.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_open_warehouse, [10, 4], "regular")
	UIMotion.attach_button_feedback(_btn_open_warehouse)
	_btn_open_warehouse.pressed.connect(func() -> void:
		if not _port_id.is_empty():
			open_warehouse_requested.emit(_port_id)
	)
	_no_wh_hint_row.add_child(_btn_open_warehouse)

	_urgent_wh_hint_lbl = Label.new()
	_urgent_wh_hint_lbl.name = "WarehouseUrgentHint"
	_urgent_wh_hint_lbl.text = "商棧直售按市價結算，若欲交付港口急單請切換至船艙通道裝船出售"
	_urgent_wh_hint_lbl.visible = false
	_urgent_wh_hint_lbl.add_theme_font_size_override("font_size", 13)
	_urgent_wh_hint_lbl.add_theme_color_override("font_color", INK_LOSS)
	root_vb.add_child(_urgent_wh_hint_lbl)

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 2)
	root_vb.add_child(top_div)

	# 雙欄主體：左 1.48 素雅宣紙交易帳冊 ＋ 右 1.00 走勢圖與雙情報源
	# 外包可滾動容器以確保 1280×720 小視口下外框嚴格夾緊不破底（1080p/1440p 停用外捲軸且零預留軌道寬）
	_body_scroll = ScrollContainer.new()
	_body_scroll.name = "MarketBodyScroll"
	_body_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body_scroll.mouse_filter = Control.MOUSE_FILTER_PASS
	_body_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	root_vb.add_child(_body_scroll)

	_body_split = HBoxContainer.new()
	_body_split.name = "MarketSplitContainer"
	_body_split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body_split.add_theme_constant_override("separation", 16)
	_body_scroll_wrap = _tb.wrap_scroll_content(_body_scroll, _body_split, BODY_SCROLL_GUTTER_PX)
	if _body_scroll_wrap != null:
		_body_scroll_wrap.size_flags_vertical = Control.SIZE_EXPAND_FILL

	_build_left_counter_pane(_body_split)
	_build_right_intel_pane(_body_split)
	_update_body_scroll_mode()


func _build_left_counter_pane(parent: Control) -> void:
	var grid_card := UIPaperGridFrame.new()
	grid_card.setup(_assets, _tb)
	grid_card.name = "MarketCounterPaperGrid"
	grid_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid_card.size_flags_stretch_ratio = 1.48
	parent.add_child(grid_card)

	var vb: VBoxContainer = grid_card.body_container()

	# 動態通道容量列（船艙使用 UIPhysicalBar 木箱條；商棧直貿僅顯示素雅文字）
	var cap_strip := HBoxContainer.new()
	cap_strip.name = "ChannelCapacityStrip"
	cap_strip.custom_minimum_size = Vector2(0.0, 26.0)
	cap_strip.add_theme_constant_override("separation", 10)
	vb.add_child(cap_strip)

	var cap_title := Label.new()
	cap_title.text = "載荷檢視"
	cap_title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap_title.add_theme_font_override("font", _tb.bold_font())
	cap_title.add_theme_font_size_override("font_size", 13)
	cap_title.add_theme_color_override("font_color", INK_SUB)
	cap_strip.add_child(cap_title)

	_cargo_bar = UIPhysicalBar.new()
	_cargo_bar.name = "MarketCargoPhysicalBar"
	_cargo_bar.setup(_assets, _tb, UIPhysicalBar.MODE_CARGO, 0, "0 格", "", 18, true, 88)
	cap_strip.add_child(_cargo_bar)

	_wh_cap_lbl = Label.new()
	_wh_cap_lbl.name = "MarketWhCapacityLabel"
	_wh_cap_lbl.text = "本港商棧存貨（不限容量）"
	_wh_cap_lbl.visible = false
	_wh_cap_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_wh_cap_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_wh_cap_lbl.add_theme_font_size_override("font_size", 13)
	_wh_cap_lbl.add_theme_color_override("font_color", INK_SUB)
	cap_strip.add_child(_wh_cap_lbl)

	var cap_div := UIInkDivider.new()
	cap_div.setup(_assets, 6, 0)
	vb.add_child(cap_div)

	# 古籍溫潤雙墨線表頭（均衡欄寬，零黑底 StyleBoxFlat）
	var hdr_row := HBoxContainer.new()
	hdr_row.name = "MarketCounterHeaderRow"
	hdr_row.custom_minimum_size = Vector2(0.0, 26.0)
	hdr_row.add_theme_constant_override("separation", 9)
	vb.add_child(hdr_row)

	var c1 := _make_hdr_lbl("貨品", 150.0, HORIZONTAL_ALIGNMENT_LEFT)
	_hdr_supply_lbl = _make_hdr_lbl("供需", 76.0, HORIZONTAL_ALIGNMENT_CENTER)
	_hdr_left_col_lbl = _make_hdr_lbl("港存", 68.0, HORIZONTAL_ALIGNMENT_RIGHT)
	_hdr_act_buy_lbl = _make_hdr_lbl("買入上船", 150.0, HORIZONTAL_ALIGNMENT_CENTER)
	_hdr_act_sell_lbl = _make_hdr_lbl("賣出交割", 150.0, HORIZONTAL_ALIGNMENT_CENTER)
	_hdr_right_col_lbl = _make_hdr_lbl("船艙", 76.0, HORIZONTAL_ALIGNMENT_RIGHT)
	for hl in [c1, _hdr_supply_lbl, _hdr_left_col_lbl, _hdr_act_buy_lbl, _hdr_act_sell_lbl, _hdr_right_col_lbl]:
		hdr_row.add_child(hl)
	# 表頭右側補捲軸軌道寬，與下方列欄位對齊（G12）
	var hdr_gutter := Control.new()
	hdr_gutter.custom_minimum_size = Vector2(float(HEADER_GUTTER_PX), 0.0)
	hdr_gutter.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hdr_row.add_child(hdr_gutter)

	var hdr_div := UIInkDivider.new()
	hdr_div.setup(_assets, 8, 1)
	vb.add_child(hdr_div)

	_rows_scroll = ScrollContainer.new()
	_rows_scroll.name = "MarketRowsScroll"
	_rows_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rows_scroll.custom_minimum_size = Vector2(0.0, float(4 * ROW_PITCH_PX - ROW_SEP_PX))
	_rows_scroll.mouse_filter = Control.MOUSE_FILTER_STOP
	_rows_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_rows_scroll.gui_input.connect(_on_rows_scroll_gui_input)
	vb.add_child(_rows_scroll)

	_rows_vbox = VBoxContainer.new()
	_rows_vbox.name = "MarketRowsVBox"
	_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_vbox.add_theme_constant_override("separation", ROW_SEP_PX)
	_tb.wrap_scroll_content(_rows_scroll, _rows_vbox, 14)

	var foot_div := UIInkDivider.new()
	foot_div.setup(_assets, 6, 1)
	vb.add_child(foot_div)

	_counter_footer_lbl = Label.new()
	_counter_footer_lbl.name = "MarketCounterFooter"
	_counter_footer_lbl.text = "點擊貨名切換右側走勢與牙行情報，價格皆已含稅費試算"
	_counter_footer_lbl.add_theme_font_size_override("font_size", 12)
	_counter_footer_lbl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(_counter_footer_lbl)

	_build_static_good_rows()


func _make_hdr_lbl(txt: String, min_w: float, align: int) -> Label:
	var l := Label.new()
	l.text = txt
	l.custom_minimum_size = Vector2(min_w, 24.0)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.size_flags_stretch_ratio = min_w
	l.horizontal_alignment = align
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override("font", _tb.bold_font())
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", INK_DARK)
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
		row_p.custom_minimum_size = Vector2(0.0, float(ROW_HEIGHT_PX))
		row_p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row_p.add_theme_stylebox_override("panel", _make_row_style(idx, false))
		row_p.gui_input.connect(_on_row_gui_input.bind(gid))
		_rows_vbox.add_child(row_p)

		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 9)
		row_p.add_child(hb)

		# Col 1: 貨物圖示 + 貨名 + 雙字小朱印（急單／特產）
		var col1 := HBoxContainer.new()
		col1.custom_minimum_size = Vector2(150.0, 0.0)
		col1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col1.size_flags_stretch_ratio = 150.0
		col1.add_theme_constant_override("separation", 6)
		hb.add_child(col1)

		var icon_slot := PanelContainer.new()
		icon_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(3, 3))
		icon_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		col1.add_child(icon_slot)

		var icon := TextureRect.new()
		icon.texture = _assets.get_good_texture(gid)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = Vector2(GOOD_ICON_SIZE, GOOD_ICON_SIZE)
		icon.add_to_group("ui_decorative")
		icon_slot.add_child(icon)

		var name_btn := Button.new()
		name_btn.name = "GoodNameBtn_%s" % gid
		name_btn.text = String(g.get("name_zh_tw", gid))
		name_btn.flat = true
		name_btn.focus_mode = Control.FOCUS_NONE
		name_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		name_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_btn.custom_minimum_size = Vector2(0.0, 28.0)
		name_btn.add_theme_font_override("font", _tb.bold_font())
		name_btn.add_theme_font_size_override("font_size", 14)
		name_btn.add_theme_color_override("font_color", INK_DARK)
		name_btn.add_theme_color_override("font_hover_color", INK_LOSS)
		name_btn.add_theme_color_override("font_pressed_color", INK_BRONZE)
		var empty_sb := StyleBoxEmpty.new()
		name_btn.add_theme_stylebox_override("normal", empty_sb)
		name_btn.add_theme_stylebox_override("hover", empty_sb)
		name_btn.add_theme_stylebox_override("pressed", empty_sb)
		name_btn.pressed.connect(func() -> void: select_good(gid))
		var name_vb := VBoxContainer.new()
		name_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_vb.add_theme_constant_override("separation", 0)
		col1.add_child(name_vb)
		name_vb.add_child(name_btn)

		var seal_badge := UISealBadge.new()
		seal_badge.name = "GoodSeal_%s" % gid
		seal_badge.setup(_assets, _tb, "特產", 36)
		seal_badge.visible = false
		col1.add_child(seal_badge)

		# Col 2: 四珠供需量表（僅市場通道顯示，移倉通道隱藏）
		var col2 := CenterContainer.new()
		col2.custom_minimum_size = Vector2(76.0, 0.0)
		col2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col2.size_flags_stretch_ratio = 76.0
		hb.add_child(col2)

		var supply_gauge := UIBeadGauge.new()
		supply_gauge.name = "SupplyGauge_%s" % gid
		supply_gauge.setup(_assets, _tb, 50, SUPPLY_BEAD_COUNT, SUPPLY_BEAD_PX, "")
		col2.add_child(supply_gauge)

		# Col 3: 左方（港口/商棧）庫存數量（純整數）
		var left_stk_lbl := Label.new()
		left_stk_lbl.text = "0 件"
		left_stk_lbl.custom_minimum_size = Vector2(68.0, 0.0)
		left_stk_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		left_stk_lbl.size_flags_stretch_ratio = 68.0
		left_stk_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		left_stk_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		left_stk_lbl.add_theme_font_size_override("font_size", 13)
		left_stk_lbl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_numeric_font(left_stk_lbl)
		hb.add_child(left_stk_lbl)

		# Col 4: 雙牌買入／裝船快按（下方淡墨副字：單件現價）
		var btn_left := UICompactCoinButton.new()
		btn_left.name = "BtnLeftAct_%s" % gid
		btn_left.custom_minimum_size = Vector2(float(COIN_BTN_MIN_W), 34.0)
		btn_left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_left.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		btn_left.setup(_assets, _tb, "—", true, "", COIN_BTN_MIN_W, "UI_Btn_Trade_Buy_Plate", "UI_Icon_Trade_Buy")
		btn_left.pressed.connect(func() -> void: execute_row_action(gid, true))
		var left_cell: Dictionary = _make_coin_cell(btn_left, "LeftSpot_%s" % gid)
		hb.add_child(left_cell["cell"] as Control)

		# Col 5: 雙牌賣出／卸倉快按（下方淡墨副字：單件現價）
		var btn_right := UICompactCoinButton.new()
		btn_right.name = "BtnRightAct_%s" % gid
		btn_right.custom_minimum_size = Vector2(float(COIN_BTN_MIN_W), 34.0)
		btn_right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_right.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		btn_right.setup(_assets, _tb, "—", true, "", COIN_BTN_MIN_W, "UI_Btn_Trade_Sell_Plate", "UI_Icon_Trade_Sell")
		btn_right.pressed.connect(func() -> void: execute_row_action(gid, false))
		var right_cell: Dictionary = _make_coin_cell(btn_right, "RightSpot_%s" % gid)
		hb.add_child(right_cell["cell"] as Control)

		# Col 6: 右方自持庫存（第一行件數；第二行 12px 淡墨持倉均價，空倉隱藏）
		var right_vb := VBoxContainer.new()
		right_vb.name = "RightHoldCell_%s" % gid
		right_vb.custom_minimum_size = Vector2(76.0, 0.0)
		right_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		right_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		right_vb.size_flags_stretch_ratio = 76.0
		right_vb.add_theme_constant_override("separation", 0)
		hb.add_child(right_vb)

		var right_stk_lbl := Label.new()
		right_stk_lbl.text = "0 件"
		right_stk_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		right_stk_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		right_stk_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		right_stk_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		right_stk_lbl.add_theme_font_size_override("font_size", 13)
		right_stk_lbl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_numeric_font(right_stk_lbl)
		right_vb.add_child(right_stk_lbl)

		var right_avg_lbl := Label.new()
		right_avg_lbl.name = "RightHoldAvg_%s" % gid
		right_avg_lbl.text = ""
		right_avg_lbl.visible = false
		right_avg_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		right_avg_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		right_avg_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		right_avg_lbl.add_theme_font_size_override("font_size", 12)
		right_avg_lbl.add_theme_color_override("font_color", INK_SUB)
		_tb.apply_numeric_font(right_avg_lbl)
		right_vb.add_child(right_avg_lbl)

		_row_widgets[gid] = {
			"row_index": idx,
			"panel": row_p,
			"name_btn": name_btn,
			"seal_badge": seal_badge,
			"supply_col": col2,
			"supply_gauge": supply_gauge,
			"lamps": supply_gauge.get_bead_nodes(),
			"left_stk_lbl": left_stk_lbl,
			"btn_left": btn_left,
			"btn_right": btn_right,
			"left_spot_lbl": left_cell["spot"],
			"right_spot_lbl": right_cell["spot"],
			"right_stk_lbl": right_stk_lbl,
			"right_avg_lbl": right_avg_lbl,
		}
	_ordered_good_ids = PackedStringArray(gid_arr)
	if not _ordered_good_ids.is_empty():
		_selected_good_id = String(_ordered_good_ids[0])


## G12：買賣快按下方緊鄰一行 12px 淡墨「單件現價」副字（批量衝擊 >= 5% 時改硃砂色）。
func _make_coin_cell(btn: UICompactCoinButton, spot_name: String) -> Dictionary:
	var cell := VBoxContainer.new()
	cell.custom_minimum_size = Vector2(float(COIN_BTN_MIN_W), 0.0)
	cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cell.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cell.size_flags_stretch_ratio = 150.0
	cell.add_theme_constant_override("separation", 0)
	cell.add_child(btn)
	var spot := Label.new()
	spot.name = spot_name
	spot.text = ""
	spot.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	spot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	spot.add_theme_font_size_override("font_size", 12)
	spot.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(spot)
	cell.add_child(spot)
	return {"cell": cell, "spot": spot}


func _make_row_style(row_idx: int, is_selected: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if is_selected:
		sb.bg_color = Color(0.612, 0.478, 0.267, 0.16)
		sb.border_color = Color(0.612, 0.478, 0.267, 0.72)
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif (row_idx % 2) == 1:
		sb.bg_color = Color(0.45, 0.34, 0.20, 0.06)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.38)
		sb.border_width_bottom = 1
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.38)
		sb.border_width_bottom = 1
	sb.content_margin_left = 6.0
	sb.content_margin_right = 6.0
	sb.content_margin_top = 3.0
	sb.content_margin_bottom = 3.0
	return sb


func _make_inline_metric_col(caption_txt: String, init_val: String, with_sub: bool = false) -> Dictionary:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 1)
	var cap := Label.new()
	cap.text = caption_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = init_val
	val.add_theme_font_override("font", _tb.bold_font())
	val.add_theme_font_size_override("font_size", 15)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	var sub_lbl: Label = null
	if with_sub:
		sub_lbl = Label.new()
		sub_lbl.text = ""
		sub_lbl.clip_text = true
		sub_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		sub_lbl.add_theme_font_size_override("font_size", 12)
		sub_lbl.add_theme_color_override("font_color", INK_SUB)
		_tb.apply_numeric_font(sub_lbl)
		vb.add_child(sub_lbl)
	return {"col": vb, "val": val, "sub": sub_lbl}


func _build_right_intel_pane(parent: Control) -> void:
	var right_vb := VBoxContainer.new()
	right_vb.name = "RightIntelPane"
	right_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_vb.size_flags_stretch_ratio = 1.0
	right_vb.add_theme_constant_override("separation", 4)
	parent.add_child(right_vb)

	# ── 框 1：產品資訊卡（素底雙紅欄宣紙、零 [詳]、零盒中盒、直出決策情報）──
	var trend_card := UIPaperGridFrame.new()
	trend_card.setup(_assets, _tb, [], false)
	trend_card.name = "TrendPaperGrid"
	trend_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_vb.add_child(trend_card)

	var tv: VBoxContainer = trend_card.body_container()
	tv.add_theme_constant_override("separation", 3)

	# 層 1：標題列（圖示 36×36 ＋ 貨名 ＋ 特產朱印 ｜ 右側：精簡消費定位 ＋ 供需色字）
	var hdr_hb := HBoxContainer.new()
	hdr_hb.add_theme_constant_override("separation", 8)
	tv.add_child(hdr_hb)

	_intel_icon = TextureRect.new()
	_intel_icon.custom_minimum_size = Vector2(36.0, 36.0)
	_intel_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_intel_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_intel_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_intel_icon.add_to_group("ui_decorative")
	hdr_hb.add_child(_intel_icon)

	_intel_title_lbl = Label.new()
	_intel_title_lbl.text = "貨品"
	_intel_title_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_intel_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_intel_title_lbl.add_theme_font_size_override("font_size", 16)
	_intel_title_lbl.add_theme_color_override("font_color", INK_DARK)
	hdr_hb.add_child(_intel_title_lbl)

	_intel_spec_lbl = Label.new()
	_intel_spec_lbl.name = "IntelSpecialtyBadge"
	_intel_spec_lbl.text = "特產"
	_intel_spec_lbl.visible = false
	_intel_spec_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_intel_spec_lbl.add_theme_font_override("font", _tb.bold_font())
	_intel_spec_lbl.add_theme_font_size_override("font_size", 12)
	_intel_spec_lbl.add_theme_color_override("font_color", INK_LOSS)
	hdr_hb.add_child(_intel_spec_lbl)

	var top_sp := Control.new()
	top_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hdr_hb.add_child(top_sp)

	_intel_role_lbl = Label.new()
	_intel_role_lbl.name = "IntelIndustryRoleLabel"
	_intel_role_lbl.text = ""
	_intel_role_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_intel_role_lbl.clip_text = true
	_intel_role_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_intel_role_lbl.add_theme_font_size_override("font_size", 12)
	_intel_role_lbl.add_theme_color_override("font_color", INK_SUB)
	hdr_hb.add_child(_intel_role_lbl)

	_intel_band_lbl = Label.new()
	_intel_band_lbl.text = "供需均衡"
	_intel_band_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_intel_band_lbl.add_theme_font_override("font", _tb.bold_font())
	_intel_band_lbl.add_theme_font_size_override("font_size", 13)
	_intel_band_lbl.add_theme_color_override("font_color", INK_SUB)
	hdr_hb.add_child(_intel_band_lbl)

	var div_m1 := UIInkDivider.new()
	div_m1.setup(_assets, 2, 0)
	tv.add_child(div_m1)

	# 雙排圖標徽章列（直接落墨素宣紙、零灰框、M7-3 固定預建槽位，懸停展開白話說明）
	_intel_badges_box = VBoxContainer.new()
	_intel_badges_box.name = "IntelConsumerPositionBox"
	_intel_badges_box.add_theme_constant_override("separation", 3)
	tv.add_child(_intel_badges_box)

	_intel_role_row = HBoxContainer.new()
	_intel_role_row.name = "IntelGoodRoleBadgesRow"
	_intel_role_row.add_theme_constant_override("separation", 10)
	_intel_badges_box.add_child(_intel_role_row)

	var role_defs: Array = [
		["necessity", "UI_Icon_GoodRole_Necessity", "必需", INK_PROFIT],
		["consumer", "UI_Icon_GoodRole_Consumer", "消費", INK_BLUE],
		["raw_material", "UI_Icon_GoodRole_RawMaterial", "原料", INK_LOSS],
		["shipbuilding", "UI_Icon_GoodRole_Shipbuilding", "造船", INK_WORKSHOP_RAW],
	]
	_intel_role_slots.clear()
	for rd_v in role_defs:
		var rd: Array = rd_v as Array
		var r_key: String = String(rd[0])
		var r_box := HBoxContainer.new()
		r_box.name = "IntelRoleBadge_%s" % r_key
		r_box.add_theme_constant_override("separation", 4)
		r_box.mouse_filter = Control.MOUSE_FILTER_PASS
		r_box.visible = false
		_intel_role_row.add_child(r_box)

		var r_ic := TextureRect.new()
		r_ic.texture = _assets.get_scaled_icon_texture(String(rd[1]), 16)
		r_ic.custom_minimum_size = Vector2(16.0, 16.0)
		r_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		r_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		r_ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		r_ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		r_ic.add_to_group("ui_decorative")
		r_box.add_child(r_ic)

		var r_lbl := Label.new()
		r_lbl.text = String(rd[2])
		r_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		r_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		r_lbl.add_theme_font_override("font", _tb.bold_font())
		r_lbl.add_theme_font_size_override("font_size", 12)
		r_lbl.add_theme_color_override("font_color", rd[3] as Color)
		r_box.add_child(r_lbl)

		_intel_role_slots[r_key] = {"box": r_box, "icon": r_ic, "label": r_lbl}

	_intel_class_row = HBoxContainer.new()
	_intel_class_row.name = "IntelClassBadgesRow"
	_intel_class_row.add_theme_constant_override("separation", 8)
	_intel_badges_box.add_child(_intel_class_row)

	var class_defs: Array = [
		["poor", "UI_Icon_Class_Poor", "貧民"],
		["middle", "UI_Icon_Class_Middle", "中產"],
		["rich", "UI_Icon_Class_Rich", "富戶"],
		["elite", "UI_Icon_Class_Elite", "精英"],
	]
	_intel_class_slots.clear()
	for cd_v in class_defs:
		var cd: Array = cd_v as Array
		var c_key: String = String(cd[0])
		var c_ic := TextureRect.new()
		c_ic.name = "IntelClassBadge_%s" % c_key
		c_ic.texture = _assets.get_scaled_icon_texture(String(cd[1]), 22)
		c_ic.custom_minimum_size = Vector2(22.0, 22.0)
		c_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		c_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		c_ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		c_ic.mouse_filter = Control.MOUSE_FILTER_PASS
		c_ic.visible = false
		c_ic.add_to_group("ui_decorative")
		_intel_class_row.add_child(c_ic)
		_intel_class_slots[c_key] = {"icon": c_ic, "name_zh": String(cd[2])}

	_intel_ws_note_lbl = Label.new()
	_intel_ws_note_lbl.name = "IntelWorkshopOnlyNoteLabel"
	_intel_ws_note_lbl.text = ""
	_intel_ws_note_lbl.visible = false
	_intel_ws_note_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_intel_ws_note_lbl.clip_text = true
	_intel_ws_note_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_intel_ws_note_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_intel_ws_note_lbl.add_theme_font_size_override("font_size", 12)
	_intel_ws_note_lbl.add_theme_color_override("font_color", INK_WORKSHOP_RAW)
	_intel_class_row.add_child(_intel_ws_note_lbl)

	# 層 2：核心三指標並排（3 等寬欄，無嵌套粗框）
	var stat_hb := HBoxContainer.new()
	stat_hb.name = "IntelCoreMetricsRow"
	stat_hb.add_theme_constant_override("separation", 12)
	tv.add_child(stat_hb)

	var base_col := _make_inline_metric_col("基準價", "—", false)
	_intel_base_val_lbl = base_col["val"] as Label
	stat_hb.add_child(base_col["col"] as Control)
	var prod_col := _make_inline_metric_col("本港日產", "—", false)
	_intel_prod_val_lbl = prod_col["val"] as Label
	stat_hb.add_child(prod_col["col"] as Control)
	var cons_col := _make_inline_metric_col("本港日耗", "—", true)
	_intel_cons_val_lbl = cons_col["val"] as Label
	_intel_cons_sub_lbl = cons_col["sub"] as Label
	stat_hb.add_child(cons_col["col"] as Control)

	# 層 3：消耗拆解直出列 ＋ 固定行高急缺槽位（零跳動）
	_intel_breakdown_lbl = Label.new()
	_intel_breakdown_lbl.name = "IntelConsBreakdownLabel"
	_intel_breakdown_lbl.text = "消耗拆解：—"
	_intel_breakdown_lbl.clip_text = true
	_intel_breakdown_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_intel_breakdown_lbl.add_theme_font_size_override("font_size", 12)
	_intel_breakdown_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_intel_breakdown_lbl)
	tv.add_child(_intel_breakdown_lbl)

	_intel_urgent_lbl = Label.new()
	_intel_urgent_lbl.name = "IntelLocalUrgentLabel"
	_intel_urgent_lbl.custom_minimum_size = Vector2(0.0, 16.0)
	_intel_urgent_lbl.visible = true
	_intel_urgent_lbl.clip_text = true
	_intel_urgent_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_intel_urgent_lbl.text = ""
	_intel_urgent_lbl.add_theme_font_override("font", _tb.bold_font())
	_intel_urgent_lbl.add_theme_font_size_override("font_size", 12)
	_intel_urgent_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_intel_urgent_lbl)
	tv.add_child(_intel_urgent_lbl)

	# 層 4：特產產地列（動態檢索 world_map.json 真實產地，單行淡墨）
	_specialty_origin_lbl = Label.new()
	_specialty_origin_lbl.name = "SpecialtyOriginPortsLabel"
	_specialty_origin_lbl.text = "特產產地：—"
	_specialty_origin_lbl.clip_text = true
	_specialty_origin_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_specialty_origin_lbl.add_theme_font_size_override("font_size", 12)
	_specialty_origin_lbl.add_theme_color_override("font_color", INK_SUB)
	tv.add_child(_specialty_origin_lbl)

	# ── 框 2：30 日價格走勢折線圖（唯一使用方格宣紙 UI_Chart_PaperGrid_Frame）──
	var chart_card := UIPaperGridFrame.new()
	chart_card.setup(_assets, _tb, [], true)
	chart_card.name = "TrendChartPaperGrid"
	chart_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chart_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chart_card.size_flags_stretch_ratio = 1.0
	right_vb.add_child(chart_card)
	var cv: VBoxContainer = chart_card.body_container()
	cv.add_theme_constant_override("separation", 2)

	var leg_lbl := Label.new()
	leg_lbl.text = "炭墨：市價　淡墨：基準　松石：帳簿　硃砂：均價"
	leg_lbl.add_theme_font_size_override("font_size", 12)
	leg_lbl.add_theme_color_override("font_color", INK_SUB)
	cv.add_child(leg_lbl)

	_trend_chart = PriceTrendChart.new()
	_trend_chart.name = "MarketPriceTrendChart"
	_trend_chart.custom_minimum_size = Vector2(0.0, 84.0)
	_trend_chart.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cv.add_child(_trend_chart)

	# ── 框 3：當次交易精算與外港行情（素雅雙重朱絲框，減法重構、零重複持倉雙框）──
	var bottom_card := UIPaperGridFrame.new()
	bottom_card.setup(_assets, _tb, [], false)
	bottom_card.name = "HoldingPreviewPaperGrid"
	bottom_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bottom_card.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	right_vb.add_child(bottom_card)

	var pv: VBoxContainer = bottom_card.body_container()
	pv.add_theme_constant_override("separation", 3)

	var pv_title := Label.new()
	pv_title.text = "當次交易精算與外港行情"
	pv_title.add_theme_font_override("font", _tb.bold_font())
	pv_title.add_theme_font_size_override("font_size", 14)
	pv_title.add_theme_color_override("font_color", INK_DARK)
	pv.add_child(pv_title)

	var div_p := UIInkDivider.new()
	div_p.setup(_assets, 2, 0)
	pv.add_child(div_p)

	# 1. 買入精算（兩行；單筆滑價 >= 5% 附短標籤「大單推價」）
	var buy_row_d: Dictionary = _make_preview_icon_row("UI_Icon_Trade_Buy", INK_PROFIT)
	_preview_buy_row = buy_row_d["row"] as HBoxContainer
	_preview_buy_row.name = "BatchPreviewBuyRow"
	var buy_vb := VBoxContainer.new()
	buy_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buy_vb.add_theme_constant_override("separation", 1)
	var buy_main_hb := HBoxContainer.new()
	buy_main_hb.add_theme_constant_override("separation", 6)
	_preview_buy_lbl = buy_row_d["label"] as Label
	_preview_buy_lbl.name = "BatchPreviewBuyLabel"
	_preview_buy_lbl.custom_minimum_size = Vector2(0.0, 17.0)
	_preview_buy_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview_buy_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_preview_buy_lbl.add_theme_font_size_override("font_size", 13)
	_tb.apply_bold_numeric_font(_preview_buy_lbl)
	_preview_buy_lbl.tooltip_text = INTEGRAL_PRICING_TOOLTIP
	_preview_buy_row.remove_child(_preview_buy_lbl)
	_preview_buy_row.add_child(buy_vb)
	buy_vb.add_child(buy_main_hb)
	buy_main_hb.add_child(_preview_buy_lbl)
	_preview_buy_impact_tag = Label.new()
	_preview_buy_impact_tag.name = "BuyImpactTag"
	_preview_buy_impact_tag.text = "大單推價"
	_preview_buy_impact_tag.visible = false
	_preview_buy_impact_tag.mouse_filter = Control.MOUSE_FILTER_PASS
	_preview_buy_impact_tag.tooltip_text = INTEGRAL_PRICING_TOOLTIP
	_preview_buy_impact_tag.add_theme_font_override("font", _tb.bold_font())
	_preview_buy_impact_tag.add_theme_font_size_override("font_size", 12)
	_preview_buy_impact_tag.add_theme_color_override("font_color", INK_LOSS)
	buy_main_hb.add_child(_preview_buy_impact_tag)
	_preview_buy_sub_lbl = Label.new()
	_preview_buy_sub_lbl.name = "BatchPreviewBuySubLabel"
	_preview_buy_sub_lbl.text = ""
	_preview_buy_sub_lbl.custom_minimum_size = Vector2(0.0, 15.0)
	_preview_buy_sub_lbl.clip_text = true
	_preview_buy_sub_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_preview_buy_sub_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_preview_buy_sub_lbl.add_theme_font_size_override("font_size", 12)
	_preview_buy_sub_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_preview_buy_sub_lbl)
	_preview_buy_sub_lbl.tooltip_text = INTEGRAL_PRICING_TOOLTIP
	buy_vb.add_child(_preview_buy_sub_lbl)
	pv.add_child(_preview_buy_row)

	# 2. 賣出精算（有貨兩行／無貨單行）
	var sell_row_d: Dictionary = _make_preview_icon_row("UI_Icon_Trade_Sell", INK_LOSS)
	_preview_sell_row = sell_row_d["row"] as HBoxContainer
	_preview_sell_row.name = "BatchPreviewSellRow"
	var sell_vb := VBoxContainer.new()
	sell_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sell_vb.add_theme_constant_override("separation", 1)
	var sell_main_hb := HBoxContainer.new()
	sell_main_hb.add_theme_constant_override("separation", 6)
	_preview_sell_lbl = sell_row_d["label"] as Label
	_preview_sell_lbl.name = "BatchPreviewSellLabel"
	_preview_sell_lbl.custom_minimum_size = Vector2(0.0, 17.0)
	_preview_sell_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview_sell_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_preview_sell_lbl.add_theme_font_size_override("font_size", 13)
	_tb.apply_bold_numeric_font(_preview_sell_lbl)
	_preview_sell_lbl.tooltip_text = INTEGRAL_PRICING_TOOLTIP
	_preview_sell_row.remove_child(_preview_sell_lbl)
	_preview_sell_row.add_child(sell_vb)
	sell_vb.add_child(sell_main_hb)
	sell_main_hb.add_child(_preview_sell_lbl)
	_preview_sell_impact_tag = Label.new()
	_preview_sell_impact_tag.name = "SellImpactTag"
	_preview_sell_impact_tag.text = "大單推價"
	_preview_sell_impact_tag.visible = false
	_preview_sell_impact_tag.mouse_filter = Control.MOUSE_FILTER_PASS
	_preview_sell_impact_tag.tooltip_text = INTEGRAL_PRICING_TOOLTIP
	_preview_sell_impact_tag.add_theme_font_override("font", _tb.bold_font())
	_preview_sell_impact_tag.add_theme_font_size_override("font_size", 12)
	_preview_sell_impact_tag.add_theme_color_override("font_color", INK_LOSS)
	sell_main_hb.add_child(_preview_sell_impact_tag)
	_preview_sell_sub_lbl = Label.new()
	_preview_sell_sub_lbl.name = "BatchPreviewSellSubLabel"
	_preview_sell_sub_lbl.text = ""
	_preview_sell_sub_lbl.custom_minimum_size = Vector2(0.0, 15.0)
	_preview_sell_sub_lbl.clip_text = true
	_preview_sell_sub_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_preview_sell_sub_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_preview_sell_sub_lbl.add_theme_font_size_override("font_size", 12)
	_preview_sell_sub_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_preview_sell_sub_lbl)
	_preview_sell_sub_lbl.tooltip_text = INTEGRAL_PRICING_TOOLTIP
	sell_vb.add_child(_preview_sell_sub_lbl)
	pv.add_child(_preview_sell_row)

	_preview_transfer_lbl = Label.new()
	_preview_transfer_lbl.name = "BatchPreviewTransferLabel"
	_preview_transfer_lbl.custom_minimum_size = Vector2(0.0, 18.0)
	_preview_transfer_lbl.visible = false
	_preview_transfer_lbl.clip_text = true
	_preview_transfer_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_preview_transfer_lbl.add_theme_font_size_override("font_size", 13)
	_preview_transfer_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_numeric_font(_preview_transfer_lbl)
	pv.add_child(_preview_transfer_lbl)

	var div_b := UIInkDivider.new()
	div_b.setup(_assets, 2, 0)
	pv.add_child(div_b)

	# 3. 已知外港前三排行（不含本港，嚴守戰爭迷霧）
	var broker_title := Label.new()
	broker_title.text = "已知外港前三排行（不含本港）"
	broker_title.add_theme_font_override("font", _tb.bold_font())
	broker_title.add_theme_font_size_override("font_size", 13)
	broker_title.add_theme_color_override("font_color", INK_DARK)
	pv.add_child(broker_title)

	var broker_split := HBoxContainer.new()
	broker_split.name = "ExtRankPaperGrid"
	broker_split.add_theme_constant_override("separation", 10)
	pv.add_child(broker_split)

	var sell_col := VBoxContainer.new()
	sell_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sell_col.add_theme_constant_override("separation", 2)
	broker_split.add_child(sell_col)

	var sell_lbl := Label.new()
	sell_lbl.name = "BrokerSellTitleLabel"
	sell_lbl.text = "已知實需高價宜售港"
	sell_lbl.add_theme_font_override("font", _tb.bold_font())
	sell_lbl.add_theme_font_size_override("font_size", 12)
	sell_lbl.add_theme_color_override("font_color", INK_PROFIT)
	sell_col.add_child(sell_lbl)
	_broker_sell_title_lbl = sell_lbl

	_broker_sell_box = VBoxContainer.new()
	_broker_sell_box.name = "BrokerTopSellBox"
	_broker_sell_box.custom_minimum_size = Vector2(0.0, 48.0)
	_broker_sell_box.add_theme_constant_override("separation", 2)
	sell_col.add_child(_broker_sell_box)

	var buy_col := VBoxContainer.new()
	buy_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buy_col.add_theme_constant_override("separation", 2)
	broker_split.add_child(buy_col)

	var buy_lbl := Label.new()
	buy_lbl.text = "已知低價宜購港"
	buy_lbl.add_theme_font_override("font", _tb.bold_font())
	buy_lbl.add_theme_font_size_override("font_size", 12)
	buy_lbl.add_theme_color_override("font_color", INK_BLUE)
	buy_col.add_child(buy_lbl)

	_broker_buy_box = VBoxContainer.new()
	_broker_buy_box.name = "BrokerTopBuyBox"
	_broker_buy_box.custom_minimum_size = Vector2(0.0, 48.0)
	_broker_buy_box.add_theme_constant_override("separation", 2)
	buy_col.add_child(_broker_buy_box)

	_sell_rank_cards.clear()
	_buy_rank_cards.clear()
	for i in range(EXT_RANK_SLOT_COUNT):
		var sc: Dictionary = _build_pooled_broker_card(_broker_sell_box, "SellRank_%d" % i)
		_sell_rank_cards.append(sc)
		var bc: Dictionary = _build_pooled_broker_card(_broker_buy_box, "BuyRank_%d" % i)
		_buy_rank_cards.append(bc)


func _make_holding_cell(caption_txt: String, init_val: String) -> Dictionary:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 2))
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 1)
	card.add_child(vb)
	var tl := Label.new()
	tl.text = caption_txt
	tl.add_theme_font_size_override("font_size", 12)
	tl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(tl)
	var vl := Label.new()
	vl.text = init_val
	vl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vl.add_theme_font_size_override("font_size", 13)
	vl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(vl)
	vb.add_child(vl)
	return {"card": card, "val": vl}


func _make_preview_icon_row(icon_key: String, text_col: Color) -> Dictionary:
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	var ic := TextureRect.new()
	ic.texture = _assets.get_texture(icon_key)
	ic.custom_minimum_size = Vector2(18.0, 18.0)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ic.add_to_group("ui_decorative")
	hb.add_child(ic)
	var lbl := Label.new()
	lbl.text = "—"
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", text_col)
	_tb.apply_numeric_font(lbl)
	hb.add_child(lbl)
	return {"row": hb, "icon": ic, "label": lbl}


func _build_pooled_broker_card(box: VBoxContainer, node_name: String) -> Dictionary:
	var card := PanelContainer.new()
	card.name = node_name
	card.mouse_filter = Control.MOUSE_FILTER_PASS
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 3))
	box.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 1)
	card.add_child(vb)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 5)
	vb.add_child(row)
	var nl := Label.new()
	nl.text = ""
	nl.add_theme_font_override("font", _tb.bold_font())
	nl.add_theme_font_size_override("font_size", 12)
	nl.add_theme_color_override("font_color", INK_DARK)
	row.add_child(nl)
	var al := Label.new()
	al.text = ""
	al.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	al.clip_text = true
	al.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	al.add_theme_font_size_override("font_size", 12)
	al.add_theme_color_override("font_color", INK_SUB)
	row.add_child(al)
	var pl := Label.new()
	pl.text = ""
	pl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	pl.add_theme_font_size_override("font_size", 12)
	pl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(pl)
	row.add_child(pl)
	var dl := Label.new()
	dl.name = "DemandStatusLabel"
	dl.text = ""
	dl.clip_text = true
	dl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	dl.add_theme_font_size_override("font_size", 12)
	dl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(dl)
	return {"card": card, "name": nl, "price": pl, "age": al, "demand": dl}



func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.queue_free()


func _on_rows_scroll_gui_input(event: InputEvent) -> void:
	if _rows_scroll == null or not (event is InputEventMouseButton):
		return
	var mb: InputEventMouseButton = event as InputEventMouseButton
	if not mb.pressed:
		return
	if mb.button_index != MOUSE_BUTTON_WHEEL_UP and mb.button_index != MOUSE_BUTTON_WHEEL_DOWN:
		return
	var factor: float = mb.factor if mb.factor > 0.0 else 1.0
	var step: int = maxi(1, int(round(float(ROW_PITCH_PX) * factor)))
	var delta: int = -step if mb.button_index == MOUSE_BUTTON_WHEEL_UP else step
	var vsb: VScrollBar = _rows_scroll.get_v_scroll_bar()
	var max_scroll: int = maxi(0, int(round(vsb.max_value - vsb.page))) if vsb != null else 0
	_rows_scroll.scroll_vertical = clampi(_rows_scroll.scroll_vertical + delta, 0, max_scroll)
	_rows_scroll.accept_event()


func _update_body_scroll_mode() -> void:
	if _body_scroll == null or not is_instance_valid(_body_scroll):
		return
	var vp_sz: Vector2 = Vector2.ZERO
	if is_inside_tree():
		vp_sz = get_viewport_rect().size
	if vp_sz.y <= 1.0 and _frame_panel != null:
		vp_sz = Vector2(_frame_panel.offset_right - _frame_panel.offset_left, _frame_panel.offset_bottom - _frame_panel.offset_top)
	var content_min: Vector2 = _body_split.get_combined_minimum_size() if _body_split != null else Vector2.ZERO
	var avail_x: float = _body_scroll.size.x
	var avail_y: float = _body_scroll.size.y
	if _frame_panel != null:
		var frame_w: float = _frame_panel.offset_right - _frame_panel.offset_left
		var frame_h: float = _frame_panel.offset_bottom - _frame_panel.offset_top
		if avail_x <= 1.0:
			avail_x = maxf(0.0, frame_w - float(FRAME_MARGIN_PX * 2))
		if avail_y <= 1.0:
			avail_y = maxf(0.0, frame_h - 250.0)
	var fits_height: bool = (avail_y > 1.0 and content_min.y <= avail_y + 1.0)
	var disable_outer: bool = (vp_sz.y >= NO_OUTER_SCROLL_MIN_VP_H) or fits_height
	if disable_outer:
		_body_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		_body_scroll.scroll_vertical = 0
		if _body_scroll_wrap != null:
			_body_scroll_wrap.add_theme_constant_override("margin_right", 0)
		var vsb_off: VScrollBar = _body_scroll.get_v_scroll_bar()
		if vsb_off != null:
			vsb_off.visible = false
	else:
		_body_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		if _body_scroll_wrap != null:
			_body_scroll_wrap.add_theme_constant_override("margin_right", BODY_SCROLL_GUTTER_PX)
	var need_horiz: bool = (vp_sz.y < NO_OUTER_SCROLL_MIN_VP_H) and (content_min.x > avail_x + 1.0)
	if need_horiz:
		_body_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	else:
		_body_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		_body_scroll.scroll_horizontal = 0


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
	_clamp_frame_to_stage()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	refresh()
	call_deferred("_update_body_scroll_mode")


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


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
		return {"ok": false, "error": "市場尚未開啟"}
	_selected_good_id = good_id
	var fl: Fleet.FleetInstance = _active_docked_fleet()
	var fid: String = fl.fleet_id if fl != null else ""
	var res: Dictionary = _session.execute_market_channel_action(
		_port_id, fid, _channel, good_id, is_left_action, _batch_size
	)
	if bool(res.get("ok", false)):
		if _channel == GameSession.CHANNEL_WH_SHIP:
			AudioSvc.play_sfx_static("SFX_Cargo_Transfer")
		else:
			AudioSvc.play_sfx_static("SFX_Trade_Buy" if is_left_action else "SFX_Trade_Sell")
		refresh()
		world_state_mutated.emit(String(res.get("message", "交易完成")))
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		world_state_mutated.emit(String(res.get("error", "操作未執行")))
	return res


func _sanitize_copy(raw: String) -> String:
	return raw.replace(" ｜ ", "　").replace("｜", "　").replace(" | ", "　").replace("|", "　").replace(" ／ ", "、").replace("／", "、").replace(" / ", "、").replace("兩/件", "兩（每件）").replace("格/件", "格（每件）").replace(" • ", " ").replace("• ", "").replace("•", "").replace("缺貨", "緊俏")


func _format_coin_text(is_left: bool, _q: Dictionary, eff_units: int, total_raw: int) -> String:
	if _channel == GameSession.CHANNEL_WH_SHIP:
		if eff_units > 0:
			return ("裝 %d" % eff_units) if is_left else ("卸 %d" % eff_units)
		return "—"
	if eff_units <= 0 or total_raw <= 0:
		return "—"
	var ms: int = maxi(1, _session.money_scale())
	var unit_bf: Array = BigFrac.div(BigFrac.make_ints(total_raw, ms), BigFrac.from_int(eff_units))
	return _session.format_frac_decimal(unit_bf, GameSession.HUD_SILVER_DECIMALS)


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
	var short_txt: String = ("實質 %s（基 %s）" % [eff_txt, base_txt]) if base_txt == eff_txt else ("實質 %s（基 %s・%s）" % [eff_txt, base_txt, disc_txt])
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


func _is_zero_demand_floor(sim_city: Variant, gid: String) -> bool:
	if sim_city == null:
		return false
	var mkt: Variant = sim_city.market()
	if mkt == null:
		return false
	var cons_if: PackedInt64Array = mkt.daily_consumption.get(gid, PackedInt64Array()) as PackedInt64Array
	if cons_if.size() >= 2 and BigFrac.sign_of(BigFrac.from_int_frac(cons_if)) > 0:
		return false
	var is_spec: bool = mkt.is_specialty(gid)
	var floor_bf: Array = mkt.price_model.floor_price_big(gid, is_spec)
	if floor_bf.is_empty():
		return false
	var spot_if: PackedInt64Array = mkt.current_price(gid)
	if spot_if.size() < 2:
		return false
	var spot_bf: Array = BigFrac.from_int_frac(spot_if)
	return BigFrac.cmp(spot_bf, floor_bf) <= 0


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _port_id.is_empty():
		return
	var has_wh: bool = _port_has_warehouse()
	var fl: Fleet.FleetInstance = _active_docked_fleet()
	var has_fl: bool = (fl != null)

	var psum: Dictionary = _session.get_port_summary(_port_id)
	var tax_info: Dictionary = _resolve_port_tax_info(_port_id, _session.city_trade_tax_text(_port_id))
	var tax_short_txt: String = String(tax_info.get("short_text", "實質 %s" % _session.city_effective_trade_tax_text(_port_id)))
	var tax_tip: String = String(tax_info.get("tooltip_text", _session.city_trade_tax_tooltip(_port_id)))
	var subtitle_txt: String = tax_short_txt if tax_short_txt.begins_with("港稅") else ("港稅：%s" % tax_short_txt)
	_plaque.set_title(
		"%s港口雙價市場" % String(psum.get("name_zh", _port_id)),
		subtitle_txt
	)
	var sub_lbl: Label = _plaque.get_subtitle_label()
	if sub_lbl != null:
		sub_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
		sub_lbl.tooltip_text = tax_tip
	_plaque.tooltip_text = tax_tip

	var ch_idx: int = CHANNEL_KEYS.find(_channel)
	_channel_tab_bar.set_active_index(maxi(0, ch_idx), false)
	_channel_tab_bar.set_tab_disabled(0, not has_fl, "本港暫無停泊我方船隊" if not has_fl else "市場與船艙直接買賣")
	_channel_tab_bar.set_tab_disabled(1, not has_wh, "本港尚未設立本號商棧" if not has_wh else "市場與本號商棧直貿")
	_channel_tab_bar.set_tab_disabled(2, not (has_wh and has_fl), "需同時具備商棧與停泊船隊" if not (has_wh and has_fl) else "商棧與船艙免稅調撥")

	_no_wh_hint_row.visible = not has_wh
	_no_wh_hint_lbl.visible = not has_wh

	var f_idx: int = FILTER_KEYS.find(_filter_key)
	_filter_tab_bar.set_active_index(maxi(0, f_idx), false)
	var b_idx: int = BATCH_OPTIONS.find(_batch_size)
	_batch_tab_bar.set_active_index(maxi(0, b_idx), false)

	var is_transfer_ch: bool = (_channel == GameSession.CHANNEL_WH_SHIP)
	if _hdr_supply_lbl != null:
		_hdr_supply_lbl.visible = not is_transfer_ch

	if _channel == GameSession.CHANNEL_MARKET_SHIP:
		_target_lbl.text = _session.fleet_display_name(fl) if fl != null else "僅供看盤"
		_hdr_left_col_lbl.text = "港存"
		_hdr_act_buy_lbl.text = "買入上船"
		_hdr_act_sell_lbl.text = "賣出交割"
		_hdr_right_col_lbl.text = "船艙"
	elif _channel == GameSession.CHANNEL_MARKET_WH:
		_target_lbl.text = "%s本號商棧" % String(psum.get("name_zh", _port_id))
		_hdr_left_col_lbl.text = "港存"
		_hdr_act_buy_lbl.text = "直購入棧"
		_hdr_act_sell_lbl.text = "商棧直售"
		_hdr_right_col_lbl.text = "商棧"
	else:
		_target_lbl.text = "商棧 ⇄ %s" % (_session.fleet_display_name(fl) if fl != null else "—")
		_hdr_left_col_lbl.text = "商棧"
		_hdr_act_buy_lbl.text = "裝載上船"
		_hdr_act_sell_lbl.text = "卸入商棧"
		_hdr_right_col_lbl.text = "船艙"

	_refresh_capacity_gauge(fl)

	var rows: Array = _session.build_market_counter_rows(_port_id, fl, _channel, _batch_size)
	var sim_city: Variant = _session.world().get_city(_port_id) if (_session.world() != null and not is_transfer_ch) else null
	var any_urgent: bool = false
	var visible_cnt: int = 0
	var first_visible_gid: String = ""
	var selected_is_visible: bool = false
	var left_icon_key: String = "UI_Icon_Cargo_Load" if is_transfer_ch else "UI_Icon_Trade_Buy"
	var right_icon_key: String = "UI_Icon_Cargo_Unload" if is_transfer_ch else "UI_Icon_Trade_Sell"
	for r_v in rows:
		var r: Dictionary = r_v
		var gid: String = String(r["good_id"])
		var has_urg: bool = bool(r["has_urgent"])
		var is_spec: bool = bool(r["is_specialty"])
		var is_zero_floor: bool = (not is_transfer_ch) and _is_zero_demand_floor(sim_city, gid)
		if has_urg:
			any_urgent = true
		var show_row: bool = true
		if _filter_key == FILTER_SPECIALTY:
			show_row = is_spec
		elif _filter_key == FILTER_URGENT:
			show_row = has_urg
		elif _filter_key == FILTER_STOCKED:
			show_row = bool(r["has_player_stock"])

		var w: Dictionary = _row_widgets[gid]
		var rp: PanelContainer = w["panel"] as PanelContainer
		rp.visible = show_row
		if show_row:
			visible_cnt += 1
			if first_visible_gid.is_empty():
				first_visible_gid = gid
			if gid == _selected_good_id:
				selected_is_visible = true

		var seal: UISealBadge = w["seal_badge"] as UISealBadge
		if has_urg:
			seal.set_seal_text("急單")
			seal.visible = true
		elif is_spec:
			seal.set_seal_text("特產")
			seal.visible = true
		else:
			seal.visible = false

		var sup_col: Control = w["supply_col"] as Control
		if sup_col != null:
			sup_col.visible = not is_transfer_ch
		_update_supply_gauge(w["supply_gauge"] as UIBeadGauge, int(r["band"]))
		var l_lbl: Label = w["left_stk_lbl"] as Label
		l_lbl.text = String(r["left_stock_text"])
		if has_urg and not is_transfer_ch:
			l_lbl.tooltip_text = String(r["urgent_badge_text"])
		else:
			l_lbl.tooltip_text = ""

		var q: Dictionary = r["quotes"]
		var bl: UICompactCoinButton = w["btn_left"] as UICompactCoinButton
		var br: UICompactCoinButton = w["btn_right"] as UICompactCoinButton
		bl.set_plate_style(_assets, "UI_Btn_Trade_Buy_Plate", left_icon_key)
		br.set_plate_style(_assets, "UI_Btn_Trade_Sell_Plate", right_icon_key)
		var l_en: bool = bool(q["left_enabled"])
		var r_en: bool = bool(q["right_enabled"])
		var l_tip: String = "%s\n%s" % [String(q["left_top_text"]), String(q["left_sub_text"])]
		var r_tip: String = "%s\n%s" % [String(q["right_top_text"]), String(q["right_sub_text"])]
		if has_urg and not is_transfer_ch:
			r_tip += "\n" + String(r["urgent_badge_text"])
		if is_zero_floor:
			r_tip += "\n" + ZERO_DEMAND_FLOOR_TOOLTIP
		bl.text = _format_coin_text(true, q, int(q["left_eff_units"]), int(q["left_total_raw"]))
		br.text = _format_coin_text(false, q, int(q["right_eff_units"]), int(q["right_total_raw"]))
		bl.set_coin_disabled(not l_en, l_tip)
		br.set_coin_disabled(not r_en, r_tip)

		var r_lbl: Label = w["right_stk_lbl"] as Label
		r_lbl.text = String(r["right_stock_text"])
		r_lbl.tooltip_text = String(r["right_avg_cost_text"])
		# G12：持倉均價直接上畫面（僅自持數量 > 0 時顯示第二行）
		var r_avg_lbl: Label = w["right_avg_lbl"] as Label
		var avg_only: String = String(r.get("right_avg_price_text", ""))
		r_avg_lbl.visible = int(r.get("right_stock_units", 0)) > 0 and not avg_only.is_empty()
		r_avg_lbl.text = avg_only
		r_avg_lbl.tooltip_text = String(r["right_avg_cost_text"])

		var ls_lbl: Label = w["left_spot_lbl"] as Label
		var rs_lbl: Label = w["right_spot_lbl"] as Label
		var right_spot_raw_txt: String = String(r.get("right_spot_text", ""))
		ls_lbl.text = String(r.get("left_spot_text", ""))
		ls_lbl.add_theme_color_override("font_color", INK_LOSS if bool(r.get("left_impact", false)) else INK_SUB)
		if is_zero_floor:
			rs_lbl.text = "無常規需求（底價）"
			rs_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
			rs_lbl.tooltip_text = ("%s\n%s" % [right_spot_raw_txt, ZERO_DEMAND_FLOOR_TOOLTIP]) if not right_spot_raw_txt.is_empty() else ZERO_DEMAND_FLOOR_TOOLTIP
			rs_lbl.add_theme_color_override("font_color", INK_BRONZE)
		else:
			rs_lbl.text = right_spot_raw_txt
			rs_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			rs_lbl.tooltip_text = ""
			rs_lbl.add_theme_color_override("font_color", INK_LOSS if bool(r.get("right_impact", false)) else INK_SUB)

	_urgent_wh_hint_lbl.visible = (_channel == GameSession.CHANNEL_MARKET_WH and any_urgent)
	_counter_footer_lbl.text = "貨品（%d）　四珠：少珠緊俏高價、多珠充裕低價　港存 0 件表示已售罄" % visible_cnt
	if not selected_is_visible and not first_visible_gid.is_empty():
		_selected_good_id = first_visible_gid
	_refresh_row_highlights()
	_refresh_intel_panel()
	_snap_market_scroll_height()
	_update_body_scroll_mode()


func _snap_market_scroll_height() -> void:
	if _rows_scroll == null or not is_instance_valid(_rows_scroll) or _frame_panel == null:
		return
	var frame_h: float = _frame_panel.offset_bottom - _frame_panel.offset_top
	var extra_hint_h: float = 0.0
	if _no_wh_hint_row != null and _no_wh_hint_row.visible:
		extra_hint_h += 38.0
	if _urgent_wh_hint_lbl != null and _urgent_wh_hint_lbl.visible:
		extra_hint_h += 26.0
	# 保守設定最小高度（確保 1280×720 不破底），實際顯示高度交由 SIZE_EXPAND_FILL 吃滿左欄至頁尾
	var avail_rows_h: float = maxf(float(4 * ROW_PITCH_PX - ROW_SEP_PX), frame_h - 420.0 - extra_hint_h)
	var min_rows: int = clampi(int((avail_rows_h + float(ROW_SEP_PX)) / float(ROW_PITCH_PX)), 4, MIN_SCROLL_VISIBLE_ROWS)
	_rows_scroll.custom_minimum_size.y = float(min_rows * ROW_PITCH_PX - ROW_SEP_PX)


func _refresh_capacity_gauge(fl: Fleet.FleetInstance) -> void:
	if _channel == GameSession.CHANNEL_MARKET_WH:
		_left_cap_lbl.text = "港口市場庫存：充裕"
		_right_cap_lbl.text = "本號商棧容量：不限"
		if _cargo_bar != null:
			_cargo_bar.visible = false
		if _wh_cap_lbl != null:
			_wh_cap_lbl.visible = true
		return
	if _wh_cap_lbl != null:
		_wh_cap_lbl.visible = false
	if _cargo_bar != null:
		_cargo_bar.visible = true
	if fl == null:
		_left_cap_lbl.text = "港口市場庫存：充裕"
		_right_cap_lbl.text = "船艙容積：暫無泊船"
		if _cargo_bar != null:
			_cargo_bar.set_value(0, "暫無泊船", "本港目前無我方停泊船隊")
		return
	var used_bf: Array = _session.fleet_used_cargo_space_big(fl)
	var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
	var used_int: int = maxi(0, BigFrac.ceil_int(used_bf))
	var cap_int: int = maxi(1, BigFrac.floor_int(cap_bf))
	var used_exact: String = _session.format_frac_decimal(used_bf, 2)
	_left_cap_lbl.text = "左側容量：充裕"
	_right_cap_lbl.text = "船艙 %d 件（上限 %d）" % [used_int, cap_int]
	if _cargo_bar != null:
		_cargo_bar.set_cargo_ints(used_int, cap_int, used_exact)


func _update_supply_gauge(gauge: UIBeadGauge, band: int) -> void:
	var lit: int = clampi(band, 0, SUPPLY_BEAD_COUNT)
	var pct: int = lit * 25
	var state_idx: int = clampi(lit, 1, 4)
	gauge.set_value_pct(pct, "", state_idx)


func _refresh_row_highlights() -> void:
	for gid_s in _ordered_good_ids:
		var gid: String = String(gid_s)
		var w: Dictionary = _row_widgets[gid]
		var rp: PanelContainer = w["panel"] as PanelContainer
		var is_sel: bool = (gid == _selected_good_id)
		rp.add_theme_stylebox_override("panel", _make_row_style(int(w["row_index"]), is_sel))


func _refresh_intel_panel() -> void:
	if _session == null or _port_id.is_empty() or _selected_good_id.is_empty():
		return
	var intel: Dictionary = _session.build_market_good_intel(_port_id, _selected_good_id)
	_last_intel_snapshot = intel.duplicate(true)
	if intel.is_empty():
		return

	# ── 框 1：產品資訊卡（4 層直出決策情報，零 [詳]、零盒中盒）──
	_intel_icon.texture = _assets.get_good_texture(_selected_good_id)
	_intel_title_lbl.text = String(intel.get("name_zh", _selected_good_id))
	_intel_spec_lbl.visible = bool(intel.get("is_specialty", false))
	var full_role_txt: String = String(intel.get("industry_role_text", "—"))
	_intel_title_lbl.tooltip_text = full_role_txt
	_intel_role_lbl.visible = false
	_intel_role_lbl.text = ""

	var nec_cls: Array = intel.get("necessity_classes", []) as Array
	var bon_cls: Array = intel.get("bonus_classes", []) as Array
	var cons_cls: Array = intel.get("consumer_classes", []) as Array
	var is_ship_mat: bool = bool(intel.get("is_shipbuilding_material", false))
	var ws_names_arr: Array = intel.get("consuming_workshop_names_zh", []) as Array
	var ws_names_join: PackedStringArray = PackedStringArray()
	for wn_v in ws_names_arr:
		ws_names_join.append(String(wn_v))
	var has_raw_mat: bool = not ws_names_join.is_empty()
	var has_nec: bool = not nec_cls.is_empty()
	var has_bon: bool = not bon_cls.is_empty()
	if not has_nec and not has_bon and not cons_cls.is_empty():
		has_bon = true

	var role_states: Dictionary = {
		"necessity": {
			"on": has_nec,
			"tip": "民生必需品：斷供將拉低對應階層滿意度",
		},
		"consumer": {
			"on": has_bon,
			"tip": "民生消費品：供應充足可提升滿意度並助晉升",
		},
		"raw_material": {
			"on": has_raw_mat,
			"tip": ("工坊原料：供%s耗用" % "、".join(ws_names_join)) if has_raw_mat else "工坊原料",
		},
		"shipbuilding": {
			"on": is_ship_mat,
			"tip": "造船建材：供各地船塢興造艦隻耗用",
		},
	}
	var any_role_on: bool = false
	for r_key_v in _intel_role_slots.keys():
		var rk: String = String(r_key_v)
		var slot_d: Dictionary = _intel_role_slots[rk] as Dictionary
		var r_box: HBoxContainer = slot_d["box"] as HBoxContainer
		var rs: Dictionary = role_states.get(rk, {}) as Dictionary
		var is_on: bool = bool(rs.get("on", false))
		r_box.visible = is_on
		r_box.tooltip_text = String(rs.get("tip", ""))
		if is_on:
			any_role_on = true
	if _intel_role_row != null:
		_intel_role_row.visible = any_role_on

	var any_cls_on: bool = false
	for c_key_v in ["poor", "middle", "rich", "elite"]:
		var ck: String = String(c_key_v)
		if not _intel_class_slots.has(ck):
			continue
		var c_slot: Dictionary = _intel_class_slots[ck] as Dictionary
		var c_ic: TextureRect = c_slot["icon"] as TextureRect
		var cls_zh: String = String(c_slot["name_zh"])
		var consumed: bool = cons_cls.has(ck)
		c_ic.visible = consumed
		if consumed:
			any_cls_on = true
			if nec_cls.has(ck):
				c_ic.tooltip_text = "%s必需品" % cls_zh
			elif bon_cls.has(ck):
				c_ic.tooltip_text = "%s消費品（助晉升）" % cls_zh
			else:
				c_ic.tooltip_text = "%s日常修繕耗用" % cls_zh
		else:
			c_ic.tooltip_text = ""

	if _intel_ws_note_lbl != null:
		if not any_cls_on:
			var ws_note_parts: PackedStringArray = PackedStringArray()
			for wn_s in ws_names_join:
				ws_note_parts.append(wn_s)
			if is_ship_mat:
				ws_note_parts.append("船塢")
			if not ws_note_parts.is_empty():
				_intel_ws_note_lbl.text = "%s用" % "、".join(ws_note_parts)
				_intel_ws_note_lbl.tooltip_text = "無居民直耗，供%s耗用" % "、".join(ws_note_parts)
			else:
				_intel_ws_note_lbl.text = "無居民直耗"
				_intel_ws_note_lbl.tooltip_text = "無居民直耗"
			_intel_ws_note_lbl.visible = true
		else:
			_intel_ws_note_lbl.visible = false
			_intel_ws_note_lbl.text = ""
			_intel_ws_note_lbl.tooltip_text = ""
	if _intel_class_row != null:
		_intel_class_row.visible = any_cls_on or (_intel_ws_note_lbl != null and _intel_ws_note_lbl.visible)
	var origin_txt: String = String(intel.get("specialty_origin_text", "各港工坊加工品"))
	_specialty_origin_lbl.text = "特產產地：%s" % origin_txt

	var band: int = int(intel.get("band", 2))
	_intel_band_lbl.text = String(intel.get("band_label", "供需均衡"))
	var band_col: Color = INK_SUB
	if band <= 1:
		band_col = INK_LOSS
	elif band == 2:
		band_col = INK_SUB
	elif band == 3:
		band_col = INK_PROFIT
	else:
		band_col = INK_BLUE
	_intel_band_lbl.add_theme_color_override("font_color", band_col)

	var prod_txt: String = String(intel.get("local_daily_prod_text", "0"))
	var cons_txt: String = String(intel.get("local_daily_cons_text", "0"))
	var no_cons: bool = bool(intel.get("local_no_consumption", true))
	var dos_days: int = int(intel.get("local_days_of_supply", 0))
	var supply_days_note: String = "無本地消耗" if no_cons else ("港存撐 %d 日" % dos_days)
	var res_cons_txt: String = String(intel.get("local_resident_cons_text", "0"))
	var ws_cons_txt: String = String(intel.get("local_workshop_cons_text", "0"))
	var ws_cons_raw: int = int(intel.get("local_workshop_cons_raw", 0))
	var ws_consumers_txt: String = String(intel.get("workshop_consumers_text", ""))
	if ws_cons_raw > 0 and not ws_consumers_txt.is_empty():
		_intel_breakdown_lbl.text = "消耗拆解：居民民生 %s 件　工坊原料 %s 件（%s用）" % [res_cons_txt, ws_cons_txt, ws_consumers_txt]
	else:
		_intel_breakdown_lbl.text = "消耗拆解：居民民生 %s 件　工坊原料 %s 件" % [res_cons_txt, ws_cons_txt]

	if _intel_base_val_lbl != null:
		_intel_base_val_lbl.text = String(intel.get("base_price_text", "—"))
	if _intel_prod_val_lbl != null:
		_intel_prod_val_lbl.text = "%s 件" % prod_txt
	if _intel_cons_val_lbl != null:
		_intel_cons_val_lbl.text = "%s 件" % cons_txt
		var sim_intel: Variant = _session.world().get_city(_port_id) if _session.world() != null else null
		if _is_zero_demand_floor(sim_intel, _selected_good_id):
			_intel_cons_val_lbl.tooltip_text = ZERO_DEMAND_FLOOR_TOOLTIP
		else:
			_intel_cons_val_lbl.tooltip_text = ""
	if _intel_cons_sub_lbl != null:
		_intel_cons_sub_lbl.text = supply_days_note

	var loc_urg_txt: String = String(intel.get("local_urgent_text", ""))
	_intel_urgent_lbl.visible = true
	if not loc_urg_txt.is_empty():
		_intel_urgent_lbl.text = loc_urg_txt
		_intel_urgent_lbl.add_theme_color_override("font_color", Color("#A63A2A"))
	else:
		var liv_urg_txt: String = String(intel.get("urgent_livelihood_text", ""))
		_intel_urgent_lbl.text = liv_urg_txt
		if not liv_urg_txt.is_empty():
			_intel_urgent_lbl.add_theme_color_override("font_color", Color("#A63A2A"))

	# ── 框 2：30 日價格走勢折線圖 ──
	var hist_pts: Array = intel.get("history_points", [])
	_trend_chart.set_series(
		hist_pts,
		int(intel.get("money_scale", 100)),
		_assets,
		_tb,
		int(intel.get("player_weighted_avg_raw", -1)),
		int(intel.get("base_price_raw", -1))
	)

	# ── 框 3：當次交易精算與外港行情（減法重構、零重複持倉雙框、零滑價教學牆）──
	var fl: Fleet.FleetInstance = _active_docked_fleet()
	var prev: Dictionary = _session.build_market_batch_preview(_port_id, fl, _channel, _selected_good_id, _batch_size)
	var is_tr: bool = (_channel == GameSession.CHANNEL_WH_SHIP)
	_preview_buy_row.visible = not is_tr
	_preview_sell_row.visible = not is_tr
	_preview_transfer_lbl.visible = is_tr
	if is_tr:
		_preview_transfer_lbl.text = String(prev.get("transfer_line_text", "—"))
	else:
		var pnl: Dictionary = _session.compute_trade_pnl_preview(_port_id, fl, _channel, _selected_good_id, _batch_size)
		var b_eff: int = int(pnl.get("buy_eff_units", 0))
		var s_eff: int = int(pnl.get("sell_eff_units", 0))
		var b_cost_raw: int = int(pnl.get("buy_total_raw", 0))
		var b_tax_raw: int = int(pnl.get("buy_tax_raw", 0))
		var s_rev_raw: int = int(pnl.get("sell_net_rev_raw", 0))
		var s_tax_raw: int = int(pnl.get("sell_tax_raw", 0))
		var s_acct_cogs_raw: int = int(pnl.get("sell_acct_cogs_raw", 0))
		var s_tot_cogs_raw: int = int(pnl.get("sell_total_cogs_raw", 0))
		var s_pnl_raw: int = int(pnl.get("sell_pnl_raw", 0))
		var s_pct_txt: String = String(pnl.get("sell_pnl_pct_text", "—"))
		var s_has_cost: bool = bool(pnl.get("sell_has_cost", false))
		var b_pa: String = String(pnl.get("buy_price_after_text", ""))
		var b_dev_pct: int = int(prev.get("buy_dev_pct", 0))
		var s_dev_pct: int = int(prev.get("sell_dev_pct", 0))

		if b_eff > 0:
			_preview_buy_lbl.text = "買入 %d 件含稅總支出：%s 兩" % [
				b_eff,
				_session.format_money_raw(b_cost_raw, QUOTE_DISPLAY_DECIMALS),
			]
			var buy_sub_parts: PackedStringArray = PackedStringArray([
				"折合單價 %s 兩（較基準 %s）" % [
					String(pnl.get("buy_unit_text", "0.00")),
					String(pnl.get("buy_vs_base_pct_text", "0%")),
				]
			])
			if not b_pa.is_empty():
				buy_sub_parts.append("買後市價升至 %s 兩" % b_pa)
			_preview_buy_sub_lbl.visible = true
			_preview_buy_sub_lbl.text = "　".join(buy_sub_parts)
			_preview_buy_impact_tag.visible = (b_dev_pct >= 5 and b_eff > 1)
			var buy_tip: String = "買入（批量 %d 件）　內含商稅 %s 兩　買入後持倉均價 %s 兩\n%s" % [
				b_eff,
				_session.format_money_raw(b_tax_raw, QUOTE_DISPLAY_DECIMALS),
				String(pnl.get("post_buy_avg_text", "0.00")),
				INTEGRAL_PRICING_TOOLTIP,
			]
			_preview_buy_lbl.tooltip_text = buy_tip
			_preview_buy_sub_lbl.tooltip_text = buy_tip
		else:
			var b_dis_reason: String = String(pnl.get("buy_disable_reason", "當前無可購量"))
			_preview_buy_lbl.text = "買入：當前無可購量"
			_preview_buy_sub_lbl.text = ""
			_preview_buy_sub_lbl.visible = false
			_preview_buy_impact_tag.visible = false
			_preview_buy_lbl.tooltip_text = "%s\n%s" % [b_dis_reason, INTEGRAL_PRICING_TOOLTIP]
			_preview_buy_sub_lbl.tooltip_text = INTEGRAL_PRICING_TOOLTIP

		if s_eff > 0:
			if s_has_cost:
				_preview_sell_lbl.text = "賣出 %d 件預估盈虧：%s 兩（%s）" % [
					s_eff,
					_session.format_signed_money_raw(s_pnl_raw, QUOTE_DISPLAY_DECIMALS),
					s_pct_txt,
				]
			else:
				_preview_sell_lbl.text = "賣出 %d 件預估盈虧：%s 兩" % [
					s_eff,
					_session.format_signed_money_raw(s_pnl_raw, QUOTE_DISPLAY_DECIMALS),
				]
			_preview_sell_sub_lbl.visible = true
			_preview_sell_sub_lbl.text = "扣稅實收 %s 兩　持倉成本 %s 兩" % [
				_session.format_money_raw(s_rev_raw, QUOTE_DISPLAY_DECIMALS),
				_session.format_money_raw(s_acct_cogs_raw, QUOTE_DISPLAY_DECIMALS),
			]
			_preview_sell_impact_tag.visible = (s_dev_pct >= 5 and s_eff > 1)
			var sell_tip: String = "賣出（批量 %d 件）　已扣商稅 %s 兩　會計持倉成本 %s 兩" % [
				s_eff,
				_session.format_money_raw(s_tax_raw, QUOTE_DISPLAY_DECIMALS),
				_session.format_money_raw(s_acct_cogs_raw, QUOTE_DISPLAY_DECIMALS),
			]
			if s_tot_cogs_raw != s_acct_cogs_raw:
				sell_tip += "\n含買稅與工資業務總成本：%s 兩" % _session.format_money_raw(s_tot_cogs_raw, QUOTE_DISPLAY_DECIMALS)
			sell_tip += "\n%s" % INTEGRAL_PRICING_TOOLTIP
			_preview_sell_lbl.tooltip_text = sell_tip
			_preview_sell_sub_lbl.tooltip_text = sell_tip
		else:
			_preview_sell_sub_lbl.text = ""
			_preview_sell_sub_lbl.visible = false
			_preview_sell_impact_tag.visible = false
			_preview_sell_lbl.text = "賣出：%s" % String(pnl.get("sell_disable_reason", "船艙未持有此貨"))
			_preview_sell_lbl.tooltip_text = INTEGRAL_PRICING_TOOLTIP
			_preview_sell_sub_lbl.tooltip_text = INTEGRAL_PRICING_TOOLTIP

		_preview_buy_lbl.add_theme_color_override("font_color", INK_PROFIT if b_eff > 0 else INK_SUB)
		_preview_buy_sub_lbl.add_theme_color_override("font_color", INK_SUB)
		_preview_sell_sub_lbl.add_theme_color_override("font_color", INK_SUB)
		if s_eff <= 0:
			_preview_sell_lbl.add_theme_color_override("font_color", INK_SUB)
		else:
			_preview_sell_lbl.add_theme_color_override("font_color", INK_PROFIT if s_pnl_raw >= 0 else INK_LOSS)

	# ── 框 3 下區：外港前三排行（原地更新，零重建；賣出推薦嚴格過濾無實需假高價港）──
	var has_outer: bool = bool(intel.get("has_outer_intel", false))
	var has_real_sell: bool = bool(intel.get("has_real_demand_sell_port", false))
	var sell_note_zh: String = String(intel.get("sell_recommendation_note_zh", "各外港暫無本地需求"))
	if sell_note_zh.is_empty():
		sell_note_zh = "各外港暫無本地需求"
	var raw_sell: Array = intel.get("broker_top_sell", []) as Array
	var b_sell: Array = []
	if has_real_sell:
		for s_it_v in raw_sell:
			var s_it: Dictionary = s_it_v as Dictionary
			if bool(s_it.get("has_real_demand", false)):
				b_sell.append(s_it)
	var b_buy: Array = (intel.get("broker_top_buy", []) as Array).duplicate()
	if _broker_sell_title_lbl != null:
		if has_real_sell and not b_sell.is_empty():
			_broker_sell_title_lbl.text = "已知實需高價宜售港"
			_broker_sell_title_lbl.add_theme_color_override("font_color", INK_PROFIT)
		else:
			_broker_sell_title_lbl.text = "已知高價宜售港（無實需）"
			_broker_sell_title_lbl.add_theme_color_override("font_color", INK_SUB)
	var sell_empty_t: String = sell_note_zh if not has_real_sell else ("各已知外港暫無實需" if has_outer else "尚無外港商訊")
	var sell_empty_s: String = "切忌運往無本地需求港" if not has_real_sell else ("可先派船探港或開展商訊" if has_outer else "待船隊親訪或郵袋傳回")
	_update_rank_pool(_sell_rank_cards, b_sell, has_outer, true, sell_empty_t, sell_empty_s)
	_update_rank_pool(_buy_rank_cards, b_buy, has_outer, false, "尚無外港商訊", "待船隊親訪或郵袋傳回")


func _update_rank_pool(pool: Array, items: Array, has_outer: bool, is_sell: bool, empty_title: String = "尚無外港商訊", empty_sub: String = "待船隊親訪或郵袋傳回") -> void:
	var sorted_items: Array = items.duplicate()
	if is_sell:
		sorted_items.sort_custom(func(a_v: Variant, b_v: Variant) -> bool:
			var a: Dictionary = a_v as Dictionary
			var b: Dictionary = b_v as Dictionary
			var ad: bool = bool(a.get("has_real_demand", false))
			var bd: bool = bool(b.get("has_real_demand", false))
			if ad != bd:
				return ad
			return false)
	var show_empty: bool = (not has_outer or sorted_items.is_empty())
	for i in range(pool.size()):
		var slot: Dictionary = pool[i] as Dictionary
		var card: PanelContainer = slot["card"] as PanelContainer
		var nl: Label = slot["name"] as Label
		var pl: Label = slot["price"] as Label
		var al: Label = slot["age"] as Label
		var dl: Label = slot.get("demand", null) as Label
		if show_empty:
			if i == 0:
				card.visible = true
				nl.text = empty_title
				nl.add_theme_color_override("font_color", INK_SUB)
				pl.text = ""
				al.text = ""
				if dl != null:
					dl.text = empty_sub
					dl.add_theme_color_override("font_color", INK_SUB)
				card.tooltip_text = "%s\n%s" % [empty_title, empty_sub]
			else:
				card.visible = false
			continue
		if i >= sorted_items.size():
			card.visible = false
			continue
		var it: Dictionary = sorted_items[i] as Dictionary
		card.visible = true
		nl.text = String(it.get("name_zh", "—"))
		var px_s: String = String(it.get("price_text", "—"))
		var has_urg: bool = (is_sell and bool(it.get("has_urgent", false)))
		if has_urg:
			px_s = "%s 急" % String(it.get("urgent_price_text", px_s))
		pl.text = px_s
		al.text = String(it.get("age_text", ""))
		if not is_sell:
			# 買入推薦：宜購產地／低價港以現貨量為主，絕不可因無本地消費需求而塗灰或誤警告難脫手
			var stock_u: int = int(it.get("stock_units", 0))
			nl.add_theme_color_override("font_color", INK_DARK)
			pl.add_theme_color_override("font_color", INK_BLUE)
			al.add_theme_color_override("font_color", INK_SUB)
			var stk_txt: String = ("港存現貨 %d 件" % stock_u) if stock_u > 0 else "低價宜購港"
			if dl != null:
				dl.text = stk_txt
				dl.add_theme_color_override("font_color", INK_BLUE if stock_u > 0 else INK_SUB)
			card.tooltip_text = "%s　%s　%s" % [nl.text, px_s, stk_txt]
			continue
		var has_dem: bool = bool(it.get("has_real_demand", false))
		var dem_status: String = String(it.get("demand_status_zh", "無本地需求"))
		var dem_units: int = int(it.get("est_daily_demand_units", 0))
		if has_dem:
			nl.add_theme_color_override("font_color", INK_DARK)
			pl.add_theme_color_override("font_color", INK_PROFIT)
			al.add_theme_color_override("font_color", INK_SUB)
			var dem_txt: String = ("%s（日耗 %d 件）" % [dem_status, dem_units]) if dem_units > 0 else dem_status
			if dl != null:
				dl.text = dem_txt
				dl.add_theme_color_override("font_color", INK_PROFIT if dem_status == "需求旺盛" else INK_SUB)
			card.tooltip_text = "%s　%s　%s" % [nl.text, px_s, dem_txt]
		else:
			nl.add_theme_color_override("font_color", INK_SUB)
			pl.add_theme_color_override("font_color", INK_SUB)
			al.add_theme_color_override("font_color", INK_SUB)
			if dl != null:
				dl.text = "無本地需求（恐難脫手）"
				dl.add_theme_color_override("font_color", INK_SUB)
			card.tooltip_text = "此港無本地需求，運去恐難脫手"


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
		"preview_buy_label": _preview_buy_lbl,
		"preview_buy_sub_label": _preview_buy_sub_lbl,
		"preview_sell_label": _preview_sell_lbl,
		"preview_sell_sub_label": _preview_sell_sub_lbl,
		"preview_transfer_label": _preview_transfer_lbl,
		"broker_sell_title_label": _broker_sell_title_lbl,
		"broker_sell_box": _broker_sell_box,
		"broker_buy_box": _broker_buy_box,
		"consumer_position_row": _intel_role_row,
		"role_badges_row": _intel_role_row,
		"role_badge_slots": _intel_role_slots,
		"class_badges_row": _intel_class_row,
		"class_badge_slots": _intel_class_slots,
		"workshop_only_note_label": _intel_ws_note_lbl,
		"specialty_origin_label": _specialty_origin_lbl,
	}

