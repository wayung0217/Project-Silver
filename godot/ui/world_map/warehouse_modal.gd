extends Control
## G8D 批次二「本號商棧貨倉雙分頁彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 全面換裝 UI_Panel_Drawer_Main、UIPlaqueHeader（零跨窗捷徑鈕）、UITabBar、UIInkDivider、
##    UIPaperGridFrame（素雅無格宣紙底框）、UIPhysicalBar（物理貨艙木槽）、UISealBadge、雙色大漆調撥鈕與 UIMotion；
## 2. 分頁一【本港棧房與倉船調撥】：未設棧開立分號（須有駐港船隊，附二次確認），已設棧呈現 18 貨帳冊與免稅裝卸台；
## 3. 分頁二【十六港分號總覽】：一覽 16 港設棧狀態、庫存與自有實業，嚴守現場開棧迷霧並保留 M7-3 原地池化。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal navigate_modal_requested(modal_id: String, city_id: String)
signal fleet_selection_sync_requested(fleet_id: String)

const BigFrac = preload("res://core/num/big_frac.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const UICompactCoinButton = preload("res://ui/components/ui_compact_coin_button.gd")

const TAB_LOCAL: int = 0
const TAB_OVERVIEW: int = 1
const TAB_LABELS: PackedStringArray = [
	"本港棧房與倉船調撥",
	"十八港分號總覽",
]
const MONEY_DECIMALS: int = 2
const TRANSFER_BATCHES: Array = [1, 10, 50, 100, 0]
const FRAME_MARGIN_PX: int = 36
const GOOD_ICON_PX: int = 26
const SEL_ICON_PX: int = 38
const GOOD_ROW_H: int = 44
const GOOD_ROW_SEP: int = 3
const GOOD_VISIBLE_ROWS: int = 13
const OV_ROW_H: int = 42
const OV_ROW_SEP: int = 3
const OV_VISIBLE_ROWS: int = 12

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")
const CARD_BAMBOO_TINT := Color(0.95, 0.93, 0.89, 1.0)

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _city_id: String = ""
var _selected_fleet_id: String = ""
var _selected_good_id: String = ""
var _active_tab: int = TAB_LOCAL
var _filter_relevant_only: bool = false
var _confirming_establish: bool = false
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _status_badge_lbl: Label = null
var _ports_count_lbl: Label = null
var _btn_close: Button = null
var _tab_bar: UITabBar = null
var _tab_buttons: Array = []

var _page_local: VBoxContainer = null
var _unestablished_box: CenterContainer = null
var _est_card_title_lbl: Label = null
var _est_fee_lbl: Label = null
var _est_bal_lbl: Label = null
var _btn_establish: Button = null
var _est_confirm_row: HBoxContainer = null
var _btn_confirm_est: Button = null
var _btn_cancel_est: Button = null

var _established_split: HBoxContainer = null
var _local_summary_lbl: Label = null
var _btn_filter_toggle: Button = null
var _local_rows_scroll: ScrollContainer = null
var _local_rows_vbox: VBoxContainer = null
var _local_good_keys: Array = []
var _local_good_rows: Dictionary = {}
var _opt_docked_fleet: OptionButton = null
var _fleet_cargo_bar: UIPhysicalBar = null
var _fleet_info_lbl: Label = null
var _sel_good_icon: TextureRect = null
var _sel_good_name_lbl: Label = null
var _sel_good_flow_lbl: Label = null
var _sel_wh_qty_lbl: Label = null
var _sel_fl_qty_lbl: Label = null
var _sel_fl_avg_lbl: Label = null
var _load_buttons: Dictionary = {}
var _load_space_lbl: Label = null
var _unload_buttons: Dictionary = {}
var _fleet_hold_vbox: VBoxContainer = null

var _page_overview: VBoxContainer = null
var _overview_summary_lbl: Label = null
var _overview_scroll: ScrollContainer = null
var _overview_rows_vbox: VBoxContainer = null
var _overview_inspect_buttons: Dictionary = {}
var _overview_keys: Array = []
var _overview_rows: Dictionary = {}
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
	_backdrop.name = "WarehouseModalBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.warehouse_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "WarehouseModalFrame"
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
	_root_vbox.name = "WarehouseRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 置頂烏木嵌銅標題木匾（零跨窗跳轉大按鈕，僅留古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "本號商棧貨倉", "跨港倉儲 · 免稅調撥", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "WarehouseModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseWarehouseModal"
		_btn_close.tooltip_text = "關閉（Esc）"

	# 雙分頁青銅凸牌／胡桃木凹槽 ＋ 精簡商棧狀態條（零圓珠量表、零重複庫銀）
	var nav_row := HBoxContainer.new()
	nav_row.add_theme_constant_override("separation", 14)
	_root_vbox.add_child(nav_row)

	_tab_bar = UITabBar.new()
	_tab_bar.name = "WarehouseTabBar"
	_tab_bar.custom_minimum_size = Vector2(460.0, 38.0)
	_tab_bar.setup(_assets, _tb, [
		{"id": "local", "label": TAB_LABELS[0]},
		{"id": "overview", "label": TAB_LABELS[1]},
	], 0, false, 38, 16)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	nav_row.add_child(_tab_bar)
	_tab_buttons = _tab_bar.get_buttons()
	for i in range(_tab_buttons.size()):
		(_tab_buttons[i] as Button).name = "BtnWarehouseTab_%d" % i

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	nav_row.add_child(spacer)

	var st_card := _make_kpi_chip(nav_row, "分號狀態", "尚未設棧", INK_SUB)
	_status_badge_lbl = st_card["val"] as Label

	var ports_card := _make_kpi_chip(nav_row, "已設分號", "0 / 16", INK_BRONZE)
	_ports_count_lbl = ports_card["val"] as Label

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 0)
	_root_vbox.add_child(top_div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_child(body_stack)

	_build_page_local(body_stack)
	_build_page_overview(body_stack)

	_status_lbl = Label.new()
	_status_lbl.name = "WarehouseStatusLabel"
	_status_lbl.text = ""
	_status_lbl.visible = false
	_status_lbl.add_theme_font_size_override("font_size", 13)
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


func _make_hdr_lbl(txt: String, ratio: float, align: int) -> Label:
	var l := Label.new()
	l.text = txt
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.size_flags_stretch_ratio = ratio
	l.horizontal_alignment = align
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override("font", _tb.bold_font())
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", INK_DARK)
	return l


func _build_page_local(parent: Control) -> void:
	_page_local = VBoxContainer.new()
	_page_local.name = "PageWarehouseLocal"
	_page_local.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_local.add_theme_constant_override("separation", 8)
	parent.add_child(_page_local)

	# 態 A：未設棧開立面板（朱絲欄宣紙卡＋3 格權益微卡，零圓點）
	_unestablished_box = CenterContainer.new()
	_unestablished_box.name = "WarehouseUnestablishedBox"
	_unestablished_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_local.add_child(_unestablished_box)

	var est_grid := UIPaperGridFrame.new()
	est_grid.setup(_assets, _tb)
	est_grid.custom_minimum_size = Vector2(1080.0, 540.0)
	_unestablished_box.add_child(est_grid)

	var cvb: VBoxContainer = est_grid.body_container()
	cvb.add_theme_constant_override("separation", 14)

	_est_card_title_lbl = Label.new()
	_est_card_title_lbl.text = "設立本號商棧分號"
	_est_card_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_est_card_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_est_card_title_lbl.add_theme_font_size_override("font_size", 22)
	_est_card_title_lbl.add_theme_color_override("font_color", INK_DARK)
	cvb.add_child(_est_card_title_lbl)

	var fee_grid := GridContainer.new()
	fee_grid.columns = 2
	fee_grid.add_theme_constant_override("h_separation", 12)
	cvb.add_child(fee_grid)
	_est_fee_lbl = _make_stat_badge(fee_grid, "一次性開辦規費", "5,000.00 兩", INK_BRONZE)
	_est_bal_lbl = _make_stat_badge(fee_grid, "本號當前庫銀", "—", INK_DARK)

	var div_e := UIInkDivider.new()
	div_e.setup(_assets, 8, 0)
	cvb.add_child(div_e)

	var perks_row := HBoxContainer.new()
	perks_row.add_theme_constant_override("separation", 10)
	cvb.add_child(perks_row)
	for perk in [
		["直貿與調撥", "解鎖本港市場直貿與倉船免稅裝卸"],
		["無限容積", "商棧無倉容上限且無每日維護費"],
		["置產資格", "開放本港標準住宅與特產工坊立項"],
	]:
		var pc := PanelContainer.new()
		pc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pc.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
		perks_row.add_child(pc)
		var pvb := VBoxContainer.new()
		pvb.add_theme_constant_override("separation", 3)
		pc.add_child(pvb)
		var pt := Label.new()
		pt.text = String(perk[0])
		pt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		pt.add_theme_font_override("font", _tb.bold_font())
		pt.add_theme_font_size_override("font_size", 14)
		pt.add_theme_color_override("font_color", INK_DARK)
		pvb.add_child(pt)
		var pd := Label.new()
		pd.text = String(perk[1])
		pd.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		pd.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		pd.add_theme_font_size_override("font_size", 12)
		pd.add_theme_color_override("font_color", INK_SUB)
		pvb.add_child(pd)

	var act_center := CenterContainer.new()
	cvb.add_child(act_center)

	_btn_establish = Button.new()
	_btn_establish.name = "BtnEstablishWarehouse"
	_btn_establish.text = "開立本號商棧"
	_btn_establish.custom_minimum_size = Vector2(220.0, 42.0)
	_btn_establish.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_establish, [16, 6], "regular")
	UIMotion.attach_button_feedback(_btn_establish)
	_btn_establish.pressed.connect(_on_establish_clicked)
	act_center.add_child(_btn_establish)

	_est_confirm_row = HBoxContainer.new()
	_est_confirm_row.name = "EstablishConfirmRow"
	_est_confirm_row.visible = false
	_est_confirm_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_est_confirm_row.add_theme_constant_override("separation", 10)
	cvb.add_child(_est_confirm_row)

	var cf_lbl := Label.new()
	cf_lbl.text = "確定支付開辦規費設立本港商棧？"
	cf_lbl.add_theme_font_override("font", _tb.bold_font())
	cf_lbl.add_theme_font_size_override("font_size", 14)
	cf_lbl.add_theme_color_override("font_color", INK_LOSS)
	_est_confirm_row.add_child(cf_lbl)

	_btn_confirm_est = Button.new()
	_btn_confirm_est.name = "BtnConfirmEstablishWarehouse"
	_btn_confirm_est.text = "確認開立"
	_btn_confirm_est.custom_minimum_size = Vector2(116.0, 34.0)
	_btn_confirm_est.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_confirm_est, [12, 4], "regular")
	UIMotion.attach_button_feedback(_btn_confirm_est)
	_btn_confirm_est.pressed.connect(_on_confirm_establish_clicked)
	_est_confirm_row.add_child(_btn_confirm_est)

	_btn_cancel_est = Button.new()
	_btn_cancel_est.name = "BtnCancelEstablishWarehouse"
	_btn_cancel_est.text = "取消"
	_btn_cancel_est.custom_minimum_size = Vector2(88.0, 34.0)
	_btn_cancel_est.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_cancel_est, [10, 4], "regular")
	UIMotion.attach_button_feedback(_btn_cancel_est)
	_btn_cancel_est.pressed.connect(_on_cancel_establish_clicked)
	_est_confirm_row.add_child(_btn_cancel_est)

	# 態 B：已設棧雙欄（左朱絲帳冊 ＋ 右免稅裝卸台）
	_established_split = HBoxContainer.new()
	_established_split.name = "WarehouseEstablishedSplit"
	_established_split.visible = false
	_established_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_established_split.add_theme_constant_override("separation", 14)
	_page_local.add_child(_established_split)

	var left_grid := UIPaperGridFrame.new()
	left_grid.setup(_assets, _tb)
	left_grid.name = "WarehouseCounterPaperGrid"
	left_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_grid.size_flags_stretch_ratio = 1.72
	_established_split.add_child(left_grid)

	var left_col: VBoxContainer = left_grid.body_container()
	left_col.add_theme_constant_override("separation", 6)

	var left_top := HBoxContainer.new()
	left_top.add_theme_constant_override("separation", 10)
	left_col.add_child(left_top)

	var left_title := Label.new()
	left_title.text = "本港棧房存貨明細"
	left_title.add_theme_font_override("font", _tb.bold_font())
	left_title.add_theme_font_size_override("font_size", 15)
	left_title.add_theme_color_override("font_color", INK_DARK)
	left_top.add_child(left_title)

	_local_summary_lbl = Label.new()
	_local_summary_lbl.text = "總件數 0 件"
	_local_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_local_summary_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_local_summary_lbl.add_theme_font_size_override("font_size", 12)
	_local_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_local_summary_lbl)
	left_top.add_child(_local_summary_lbl)

	_btn_filter_toggle = Button.new()
	_btn_filter_toggle.name = "BtnToggleWhFilter"
	_btn_filter_toggle.text = "只看有貨/工坊"
	_btn_filter_toggle.custom_minimum_size = Vector2(138.0, 32.0)
	_btn_filter_toggle.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_filter_toggle, [10, 2])
	UIMotion.attach_button_feedback(_btn_filter_toggle)
	_btn_filter_toggle.pressed.connect(_on_filter_toggle_pressed)
	left_top.add_child(_btn_filter_toggle)

	var hdr_div_top := UIInkDivider.new()
	hdr_div_top.setup(_assets, 8, 0)
	left_col.add_child(hdr_div_top)

	var hbox_hdr := HBoxContainer.new()
	hbox_hdr.add_theme_constant_override("separation", 8)
	left_col.add_child(hbox_hdr)
	hbox_hdr.add_child(_make_hdr_lbl("貨品", 1.35, HORIZONTAL_ALIGNMENT_LEFT))
	hbox_hdr.add_child(_make_hdr_lbl("商棧庫存", 0.78, HORIZONTAL_ALIGNMENT_RIGHT))
	hbox_hdr.add_child(_make_hdr_lbl("含稅均價", 0.88, HORIZONTAL_ALIGNMENT_RIGHT))
	hbox_hdr.add_child(_make_hdr_lbl("帳面總值", 1.00, HORIZONTAL_ALIGNMENT_RIGHT))
	hbox_hdr.add_child(_make_hdr_lbl("工坊日流", 1.02, HORIZONTAL_ALIGNMENT_RIGHT))

	var hdr_div_bot := UIInkDivider.new()
	hdr_div_bot.setup(_assets, 8, 0)
	left_col.add_child(hdr_div_bot)

	_local_rows_scroll = ScrollContainer.new()
	_local_rows_scroll.name = "WarehouseGoodsScroll"
	_local_rows_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_local_rows_scroll.custom_minimum_size = Vector2(0.0, float(GOOD_VISIBLE_ROWS * (GOOD_ROW_H + GOOD_ROW_SEP) - GOOD_ROW_SEP))
	_local_rows_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(_local_rows_scroll)

	_local_rows_vbox = VBoxContainer.new()
	_local_rows_vbox.name = "WarehouseGoodsVBox"
	_local_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_local_rows_vbox.add_theme_constant_override("separation", GOOD_ROW_SEP)
	_tb.wrap_scroll_content(_local_rows_scroll, _local_rows_vbox, 14)

	# 右欄：停泊船隊免稅裝卸台（繼承全域胡桃木 OptionButton）
	var right_grid := UIPaperGridFrame.new()
	right_grid.setup(_assets, _tb)
	right_grid.name = "WarehouseTransferPaperGrid"
	right_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_grid.size_flags_stretch_ratio = 1.0
	_established_split.add_child(right_grid)

	var right_vb: VBoxContainer = right_grid.body_container()
	right_vb.add_theme_constant_override("separation", 10)

	var rt_title := Label.new()
	rt_title.text = "停泊船隊免稅裝卸台"
	rt_title.add_theme_font_override("font", _tb.bold_font())
	rt_title.add_theme_font_size_override("font_size", 15)
	rt_title.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(rt_title)

	var rt_div := UIInkDivider.new()
	rt_div.setup(_assets, 8, 0)
	right_vb.add_child(rt_div)

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	right_vb.add_child(fl_row)

	var fl_cap := Label.new()
	fl_cap.text = "停泊船隊"
	fl_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fl_cap.add_theme_font_size_override("font_size", 13)
	fl_cap.add_theme_color_override("font_color", INK_SUB)
	fl_row.add_child(fl_cap)

	_opt_docked_fleet = OptionButton.new()
	_opt_docked_fleet.name = "OptWhDockedFleet"
	_opt_docked_fleet.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_docked_fleet.custom_minimum_size = Vector2(0.0, 32.0)
	_opt_docked_fleet.add_theme_font_size_override("font_size", 14)
	_opt_docked_fleet.item_selected.connect(_on_fleet_selected)
	fl_row.add_child(_opt_docked_fleet)

	_fleet_cargo_bar = UIPhysicalBar.new()
	_fleet_cargo_bar.name = "WarehouseFleetCargoBar"
	_fleet_cargo_bar.setup(_assets, _tb, UIPhysicalBar.MODE_CARGO, 0, "0 / 0 格", "停泊船隊貨艙載量", 18, true, 76)
	right_vb.add_child(_fleet_cargo_bar)

	_fleet_info_lbl = Label.new()
	_fleet_info_lbl.text = "本港目前無我方停泊船隊"
	_fleet_info_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_fleet_info_lbl.add_theme_font_size_override("font_size", 12)
	_fleet_info_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_fleet_info_lbl)
	right_vb.add_child(_fleet_info_lbl)

	var sel_card := PanelContainer.new()
	sel_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
	right_vb.add_child(sel_card)

	var sel_vb := VBoxContainer.new()
	sel_vb.add_theme_constant_override("separation", 8)
	sel_card.add_child(sel_vb)

	var sel_top := HBoxContainer.new()
	sel_top.add_theme_constant_override("separation", 10)
	sel_vb.add_child(sel_top)

	var sel_slot := PanelContainer.new()
	sel_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4, CARD_BAMBOO_TINT))
	sel_top.add_child(sel_slot)

	_sel_good_icon = TextureRect.new()
	_sel_good_icon.custom_minimum_size = Vector2(SEL_ICON_PX, SEL_ICON_PX)
	_sel_good_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_sel_good_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_sel_good_icon.add_to_group("ui_decorative")
	sel_slot.add_child(_sel_good_icon)

	var sel_nm_vb := VBoxContainer.new()
	sel_nm_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sel_nm_vb.add_theme_constant_override("separation", 2)
	sel_top.add_child(sel_nm_vb)

	_sel_good_name_lbl = Label.new()
	_sel_good_name_lbl.text = "選定貨物"
	_sel_good_name_lbl.add_theme_font_override("font", _tb.bold_font())
	_sel_good_name_lbl.add_theme_font_size_override("font_size", 16)
	_sel_good_name_lbl.add_theme_color_override("font_color", INK_DARK)
	sel_nm_vb.add_child(_sel_good_name_lbl)

	_sel_good_flow_lbl = Label.new()
	_sel_good_flow_lbl.text = "工坊日流：—"
	_sel_good_flow_lbl.add_theme_font_size_override("font_size", 12)
	_sel_good_flow_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_sel_good_flow_lbl)
	sel_nm_vb.add_child(_sel_good_flow_lbl)

	var cmp_grid := GridContainer.new()
	cmp_grid.columns = 3
	cmp_grid.add_theme_constant_override("h_separation", 8)
	cmp_grid.add_theme_constant_override("v_separation", 6)
	sel_vb.add_child(cmp_grid)

	_sel_wh_qty_lbl = _make_stat_badge(cmp_grid, "商棧現存", "—", INK_DARK)
	_sel_fl_qty_lbl = _make_stat_badge(cmp_grid, "船艙現存", "—", INK_DARK)
	_sel_fl_avg_lbl = _make_stat_badge(cmp_grid, "船艙均價", "—", INK_DARK)

	var l_hdr := Label.new()
	l_hdr.text = "商棧裝船"
	l_hdr.tooltip_text = "倉船之間調撥不收貿易稅"
	l_hdr.add_theme_font_override("font", _tb.bold_font())
	l_hdr.add_theme_font_size_override("font_size", 14)
	l_hdr.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(l_hdr)

	var load_hb := HBoxContainer.new()
	load_hb.add_theme_constant_override("separation", 6)
	right_vb.add_child(load_hb)
	for q_v in TRANSFER_BATCHES:
		var q_amt: int = int(q_v)
		var btn_l := UICompactCoinButton.new()
		btn_l.name = "BtnLoad_%d" % q_amt
		btn_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_l.setup(_assets, _tb, "全裝" if q_amt == 0 else str(q_amt), false, "自商棧免稅裝載上船", 62, "UI_Btn_Trade_Buy_Plate", "UI_Icon_Cargo_Load")
		btn_l.pressed.connect(func() -> void: execute_transfer(q_amt, true))
		load_hb.add_child(btn_l)
		_load_buttons[q_amt] = btn_l

	_load_space_lbl = Label.new()
	_load_space_lbl.name = "LoadSpacePreviewLabel"
	_load_space_lbl.text = ""
	_load_space_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_load_space_lbl.add_theme_font_size_override("font_size", 12)
	_load_space_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_numeric_font(_load_space_lbl)
	right_vb.add_child(_load_space_lbl)

	var u_hdr := Label.new()
	u_hdr.text = "船艙卸棧"
	u_hdr.tooltip_text = "倉船之間調撥不收貿易稅"
	u_hdr.add_theme_font_override("font", _tb.bold_font())
	u_hdr.add_theme_font_size_override("font_size", 14)
	u_hdr.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(u_hdr)

	var unload_hb := HBoxContainer.new()
	unload_hb.add_theme_constant_override("separation", 6)
	right_vb.add_child(unload_hb)
	for q_v2 in TRANSFER_BATCHES:
		var q_amt2: int = int(q_v2)
		var btn_u := UICompactCoinButton.new()
		btn_u.name = "BtnUnload_%d" % q_amt2
		btn_u.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_u.setup(_assets, _tb, "全卸" if q_amt2 == 0 else str(q_amt2), false, "自船艙免稅卸入商棧", 62, "UI_Btn_Trade_Sell_Plate", "UI_Icon_Cargo_Unload")
		btn_u.pressed.connect(func() -> void: execute_transfer(q_amt2, false))
		unload_hb.add_child(btn_u)
		_unload_buttons[q_amt2] = btn_u

	var hold_div := UIInkDivider.new()
	hold_div.setup(_assets, 8, 0)
	right_vb.add_child(hold_div)

	var hold_hdr := Label.new()
	hold_hdr.text = "停泊船隊現載貨艙"
	hold_hdr.add_theme_font_override("font", _tb.bold_font())
	hold_hdr.add_theme_font_size_override("font_size", 14)
	hold_hdr.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(hold_hdr)

	var hold_scroll := ScrollContainer.new()
	hold_scroll.name = "WarehouseFleetHoldScroll"
	hold_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hold_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	hold_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(hold_scroll)

	_fleet_hold_vbox = VBoxContainer.new()
	_fleet_hold_vbox.name = "WarehouseFleetHoldVBox"
	_fleet_hold_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fleet_hold_vbox.add_theme_constant_override("separation", 4)
	_tb.wrap_scroll_content(hold_scroll, _fleet_hold_vbox, 14)


func _make_stat_badge(grid: GridContainer, cap_txt: String, init_val: String, val_col: Color) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, CARD_BAMBOO_TINT))
	grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = init_val
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _build_page_overview(parent: Control) -> void:
	_page_overview = VBoxContainer.new()
	_page_overview.name = "PageWarehouseOverview"
	_page_overview.visible = false
	_page_overview.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_overview.add_theme_constant_override("separation", 8)
	parent.add_child(_page_overview)

	var ov_grid := UIPaperGridFrame.new()
	ov_grid.setup(_assets, _tb)
	ov_grid.name = "WarehouseOverviewPaperGrid"
	ov_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ov_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_overview.add_child(ov_grid)

	var ov_vb: VBoxContainer = ov_grid.body_container()
	ov_vb.add_theme_constant_override("separation", 6)

	_overview_summary_lbl = Label.new()
	_overview_summary_lbl.text = "已設分號 0 / 18 港"
	_overview_summary_lbl.add_theme_font_size_override("font_size", 14)
	_overview_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_overview_summary_lbl)
	ov_vb.add_child(_overview_summary_lbl)

	var ov_div_t := UIInkDivider.new()
	ov_div_t.setup(_assets, 8, 0)
	ov_vb.add_child(ov_div_t)

	var ohb := HBoxContainer.new()
	ohb.add_theme_constant_override("separation", 10)
	ov_vb.add_child(ohb)
	ohb.add_child(_make_hdr_lbl("港口", 1.00, HORIZONTAL_ALIGNMENT_LEFT))
	ohb.add_child(_make_hdr_lbl("分號狀態", 0.78, HORIZONTAL_ALIGNMENT_CENTER))
	ohb.add_child(_make_hdr_lbl("庫存總件數", 0.90, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("商棧會計估值", 1.15, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("本號住宅（成/建）", 0.95, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("本號工坊（成/建）", 0.95, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("操作", 0.80, HORIZONTAL_ALIGNMENT_CENTER))

	var ov_div_b := UIInkDivider.new()
	ov_div_b.setup(_assets, 8, 0)
	ov_vb.add_child(ov_div_b)

	_overview_scroll = ScrollContainer.new()
	_overview_scroll.name = "WarehouseOverviewScroll"
	_overview_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_overview_scroll.custom_minimum_size = Vector2(0.0, float(OV_VISIBLE_ROWS * (OV_ROW_H + OV_ROW_SEP) - OV_ROW_SEP))
	_overview_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	ov_vb.add_child(_overview_scroll)

	_overview_rows_vbox = VBoxContainer.new()
	_overview_rows_vbox.name = "WarehouseOverviewVBox"
	_overview_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_overview_rows_vbox.add_theme_constant_override("separation", OV_ROW_SEP)
	_tb.wrap_scroll_content(_overview_scroll, _overview_rows_vbox, 14)


func _make_row_style(row_idx: int, is_selected: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if is_selected:
		sb.bg_color = Color(0.612, 0.478, 0.267, 0.16)
		sb.border_color = Color(0.612, 0.478, 0.267, 0.72)
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif (row_idx % 2) == 1:
		sb.bg_color = Color(0.55, 0.42, 0.24, 0.12)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.38)
		sb.border_width_bottom = 1
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = Color(0.71, 0.65, 0.54, 0.38)
		sb.border_width_bottom = 1
	sb.content_margin_left = 8.0
	sb.content_margin_right = 8.0
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	return sb


func open_modal(city_id: String, fleet_id: String = "", tab_idx: int = -1) -> void:
	_city_id = city_id
	_selected_fleet_id = fleet_id
	_confirming_establish = false
	if tab_idx >= TAB_LOCAL and tab_idx <= TAB_OVERVIEW:
		_active_tab = tab_idx
	else:
		_active_tab = TAB_LOCAL
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	refresh()


func close_modal() -> void:
	if not visible:
		return
	_confirming_establish = false
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func set_active_tab(tab_idx: int) -> void:
	_active_tab = clampi(tab_idx, TAB_LOCAL, TAB_OVERVIEW)
	_confirming_establish = false
	if visible:
		refresh()


func select_good(good_id: String) -> void:
	_selected_good_id = good_id
	if visible:
		refresh()


func select_fleet(fleet_id: String) -> void:
	_selected_fleet_id = fleet_id
	if visible:
		refresh()


func sync_selected_fleet(fleet_id: String) -> void:
	_selected_fleet_id = fleet_id
	if visible:
		refresh()


func _on_filter_toggle_pressed() -> void:
	_filter_relevant_only = not _filter_relevant_only
	if visible:
		refresh()


func _on_fleet_selected(idx: int) -> void:
	if _opt_docked_fleet == null or idx < 0:
		return
	var md: Variant = _opt_docked_fleet.get_item_metadata(idx)
	_selected_fleet_id = String(md)
	if not _selected_fleet_id.is_empty():
		fleet_selection_sync_requested.emit(_selected_fleet_id)
	if visible:
		refresh()


func _on_establish_clicked() -> void:
	_confirming_establish = true
	if visible:
		_render_local_page()


func _on_cancel_establish_clicked() -> void:
	_confirming_establish = false
	if visible:
		_render_local_page()


func _on_confirm_establish_clicked() -> void:
	execute_establish_warehouse()


func execute_establish_warehouse() -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	var res: Dictionary = _session.execute_establish_player_warehouse(_city_id)
	_confirming_establish = false
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已開立本號商棧"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_m: String = String(res.get("message", res.get("error", "開立商棧失敗")))
		_set_status(err_m, false)
	return res


func execute_transfer(qty: int, to_fleet: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	if _selected_fleet_id.is_empty():
		var no_f_msg: String = "本港暫無停泊我方船隊"
		_set_status(no_f_msg, false)
		return {"ok": false, "error": no_f_msg}
	if _selected_good_id.is_empty():
		var no_g_msg: String = "請先選取左側貨品"
		_set_status(no_g_msg, false)
		return {"ok": false, "error": no_g_msg}
	var res: Dictionary = _session.execute_warehouse_fleet_transfer(
		_city_id, _selected_fleet_id, _selected_good_id, qty, to_fleet
	)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Cargo_Transfer")
		var msg: String = String(res.get("message", "調撥完成"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_m: String = String(res.get("message", res.get("error", "調撥失敗")))
		_set_status(err_m, false)
	return res


func _switch_inspect_port(port_id: String) -> void:
	if port_id.is_empty():
		return
	_city_id = port_id
	_confirming_establish = false
	_active_tab = TAB_LOCAL
	refresh()


func _set_status(msg: String, ok_tone: bool) -> void:
	if _status_lbl == null:
		return
	var cleaned: String = _sanitize_copy(msg)
	_status_lbl.text = cleaned
	_status_lbl.visible = not cleaned.is_empty()
	_status_lbl.add_theme_color_override("font_color", INK_PROFIT if ok_tone else INK_LOSS)


func _sanitize_copy(raw: String) -> String:
	return raw.replace(" ｜ ", " · ").replace(" | ", " · ").replace("• ", "").replace("•", "").replace("就緒", "完備").replace("缺貨", "緊俏")


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_warehouse_modal_data(_city_id, _selected_fleet_id)
	if d.is_empty():
		return
	_last_data = d
	_selected_fleet_id = String(d.get("selected_fleet_id", ""))

	var g_rows: Array = d.get("good_rows", []) as Array
	if _selected_good_id.is_empty() and not g_rows.is_empty():
		_selected_good_id = String((g_rows[0] as Dictionary)["good_id"])

	var city_zh: String = String(d.get("name_zh", _city_id))
	var has_wh: bool = bool(d.get("has_warehouse", false))
	_plaque.set_title("%s · 本號商棧貨倉" % city_zh, "跨港倉儲 · 倉船調撥")
	_status_badge_lbl.text = String(d.get("status_label", "尚未設棧"))
	_status_badge_lbl.add_theme_color_override("font_color", INK_PROFIT if has_wh else INK_SUB)

	var est_cnt: int = int(d.get("established_count", 0))
	var tot_ports: int = maxi(1, int(d.get("total_ports", 16)))
	_ports_count_lbl.text = "%d / %d" % [est_cnt, tot_ports]

	_tab_bar.set_active_index(_active_tab, false)
	_page_local.visible = (_active_tab == TAB_LOCAL)
	_page_overview.visible = (_active_tab == TAB_OVERVIEW)
	if _active_tab == TAB_LOCAL:
		_render_local_page()
	else:
		_render_overview_page()


func _render_local_page() -> void:
	var d: Dictionary = _last_data
	var has_wh: bool = bool(d.get("has_warehouse", false))
	_unestablished_box.visible = not has_wh
	_established_split.visible = has_wh

	if not has_wh:
		_est_card_title_lbl.text = "設立%s本號商棧分號" % String(d.get("name_zh", _city_id))
		_est_fee_lbl.text = String(d.get("establish_fee_text", "5,000.00 兩"))
		_est_bal_lbl.text = String(d.get("player_silver_text", "0.00 兩"))
		var can_est: bool = bool(d.get("can_establish", false))
		var est_reason: String = String(d.get("establish_reason", "無法開立商棧"))
		_btn_establish.disabled = not can_est
		_btn_establish.tooltip_text = "" if can_est else est_reason
		_btn_establish.visible = not _confirming_establish
		_est_confirm_row.visible = can_est and _confirming_establish
		_btn_confirm_est.disabled = not can_est
		if not can_est:
			_set_status(est_reason, false)
		return

	_local_summary_lbl.text = "總件 %s · 成本 %s · 估值 %s" % [
		String(d.get("local_total_qty_text", "0 件")),
		String(d.get("local_total_book_text", "0.00 兩")),
		String(d.get("local_total_acct_text", "0.00 兩")),
	]
	_btn_filter_toggle.text = "顯示全部 20 貨" if _filter_relevant_only else "只看有貨/工坊"

	var rows: Array = d.get("good_rows", []) as Array
	var selected_row: Dictionary = {}
	var vis_rows: Array = []
	var new_g_keys: Array = []
	for r_v in rows:
		var r: Dictionary = r_v
		var gid: String = String(r["good_id"])
		if gid == _selected_good_id:
			selected_row = r
		if _filter_relevant_only and not bool(r.get("is_relevant", false)):
			continue
		vis_rows.append(r)
		new_g_keys.append(gid)

	if new_g_keys.is_empty():
		if not _local_good_keys.is_empty() or _local_rows_vbox.get_child_count() == 0:
			_clear_children(_local_rows_vbox)
			_local_good_rows.clear()
			_local_good_keys = []
			var empty_l := Label.new()
			empty_l.text = "本港商棧目前尚無存貨，亦無運轉中之自有工坊日流"
			empty_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			empty_l.add_theme_font_size_override("font_size", 13)
			empty_l.add_theme_color_override("font_color", INK_SUB)
			_local_rows_vbox.add_child(empty_l)
	else:
		if new_g_keys != _local_good_keys or _local_good_rows.is_empty():
			_clear_children(_local_rows_vbox)
			_local_good_rows.clear()
			_local_good_keys = new_g_keys.duplicate()
			for vi in range(vis_rows.size()):
				var vr: Dictionary = vis_rows[vi]
				var vgid: String = String(vr["good_id"])
				var vis_sel: bool = (vgid == _selected_good_id)

				var rp := PanelContainer.new()
				rp.name = "WhGoodRow_%s" % vgid
				rp.custom_minimum_size = Vector2(0.0, float(GOOD_ROW_H))
				rp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				rp.add_theme_stylebox_override("panel", _make_row_style(vi, vis_sel))
				rp.gui_input.connect(_on_good_row_gui_input.bind(vgid))
				_local_rows_vbox.add_child(rp)

				var hb := HBoxContainer.new()
				hb.add_theme_constant_override("separation", 8)
				hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
				rp.add_child(hb)

				var col1 := HBoxContainer.new()
				col1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				col1.size_flags_stretch_ratio = 1.35
				col1.add_theme_constant_override("separation", 6)
				col1.mouse_filter = Control.MOUSE_FILTER_IGNORE
				hb.add_child(col1)

				var islot := PanelContainer.new()
				islot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(2, 2, CARD_BAMBOO_TINT))
				islot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				islot.mouse_filter = Control.MOUSE_FILTER_IGNORE
				col1.add_child(islot)
				var ico := TextureRect.new()
				ico.texture = _assets.get_good_texture(vgid)
				ico.custom_minimum_size = Vector2(GOOD_ICON_PX, GOOD_ICON_PX)
				ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
				ico.add_to_group("ui_decorative")
				islot.add_child(ico)

				var nm_l := Label.new()
				nm_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				nm_l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				nm_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
				nm_l.add_theme_font_override("font", _tb.bold_font() if vis_sel else _tb.body_font())
				nm_l.add_theme_font_size_override("font_size", 14)
				nm_l.add_theme_color_override("font_color", INK_DARK)
				col1.add_child(nm_l)

				var seal := UISealBadge.new()
				seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				seal.setup(_assets, _tb, "存貨", 30)
				seal.visible = false
				col1.add_child(seal)

				var qty_l: Label = _make_tbl_num_lbl_ref(hb, 0.78)
				var avg_l: Label = _make_tbl_num_lbl_ref(hb, 0.88)
				var val_l: Label = _make_tbl_num_lbl_ref(hb, 1.00)
				var flow_l: Label = _make_tbl_num_lbl_ref(hb, 1.02)

				_local_good_rows[vgid] = {
					"row_idx": vi,
					"rp": rp,
					"nm_l": nm_l,
					"seal": seal,
					"qty_l": qty_l,
					"avg_l": avg_l,
					"val_l": val_l,
					"flow_l": flow_l,
					"last_sel": vis_sel,
				}

		for vr2_v in vis_rows:
			var vr2: Dictionary = vr2_v
			var vgid2: String = String(vr2["good_id"])
			var vis_sel2: bool = (vgid2 == _selected_good_id)
			var gr: Dictionary = _local_good_rows[vgid2]
			if bool(gr["last_sel"]) != vis_sel2:
				gr["last_sel"] = vis_sel2
				(gr["rp"] as PanelContainer).add_theme_stylebox_override("panel", _make_row_style(int(gr["row_idx"]), vis_sel2))
				(gr["nm_l"] as Label).add_theme_font_override("font", _tb.bold_font() if vis_sel2 else _tb.body_font())
			(gr["nm_l"] as Label).text = String(vr2["name_zh"])
			var has_stk: bool = bool(vr2["has_stock"])
			var f_sign: int = int(vr2.get("ws_flow_sign", 0))
			var seal2: UISealBadge = gr["seal"] as UISealBadge
			if f_sign > 0:
				seal2.set_seal_text("產出")
				seal2.visible = true
			elif f_sign < 0:
				seal2.set_seal_text("耗料")
				seal2.visible = true
			elif has_stk:
				seal2.set_seal_text("囤貨")
				seal2.visible = true
			else:
				seal2.visible = false

			var qty_l2: Label = gr["qty_l"]
			qty_l2.text = String(vr2["qty_text"])
			qty_l2.add_theme_color_override("font_color", INK_DARK if has_stk else INK_SUB)
			if has_stk:
				_tb.apply_bold_numeric_font(qty_l2)
			else:
				_tb.apply_numeric_font(qty_l2)
			var avg_l2: Label = gr["avg_l"]
			avg_l2.text = String(vr2["avg_cost_text"])
			avg_l2.add_theme_color_override("font_color", INK_SUB)
			var val_l2: Label = gr["val_l"]
			val_l2.text = String(vr2["book_value_text"])
			val_l2.add_theme_color_override("font_color", INK_DARK if has_stk else INK_SUB)
			var flow_l2: Label = gr["flow_l"]
			flow_l2.text = String(vr2["ws_flow_text"])
			flow_l2.add_theme_color_override("font_color", INK_PROFIT if f_sign > 0 else (INK_LOSS if f_sign < 0 else INK_SUB))
			if f_sign != 0:
				_tb.apply_bold_numeric_font(flow_l2)
			else:
				_tb.apply_numeric_font(flow_l2)

	# 右欄：船隊與選定貨品裝卸狀態
	var docked_fleets: Array = d.get("docked_fleets", []) as Array
	var active_fl: Dictionary = {}
	if docked_fleets.is_empty():
		ThemeBuilder.sync_option_button_items(_opt_docked_fleet, [], "", "（本港無停泊我方船隊）")
		_fleet_cargo_bar.set_value(0, "0 / 0 格", "本港無停泊我方船隊")
		_fleet_info_lbl.text = "請先派遣我方船隊靠港"
		_fleet_info_lbl.add_theme_color_override("font_color", INK_SUB)
	else:
		var fl_entries: Array = []
		for fl_v in docked_fleets:
			var fl_d: Dictionary = fl_v
			var fid: String = String(fl_d["fleet_id"])
			fl_entries.append({"meta": fid, "label": String(fl_d["display_name"]), "disabled": false})
			if fid == _selected_fleet_id:
				active_fl = fl_d
		if active_fl.is_empty():
			active_fl = docked_fleets[0]
			_selected_fleet_id = String(active_fl["fleet_id"])
		ThemeBuilder.sync_option_button_items(_opt_docked_fleet, fl_entries, _selected_fleet_id, "（本港無停泊我方船隊）")

		var used_s: String = String(active_fl["used_space_text"])
		var cap_s: String = String(active_fl["total_capacity_text"])
		var used_i: int = int(ceil(float(used_s.replace(",", ""))))
		var cap_i: int = maxi(1, int(floor(float(cap_s.replace(",", "")))))
		_fleet_cargo_bar.set_cargo_ints(used_i, cap_i, used_s)

		var rem_i: int = maxi(0, cap_i - used_i)
		var fl_info_txt: String = "%s · 剩餘艙位 %d 格" % [
			String(active_fl["ships_short"]),
			rem_i,
		]
		if bool(active_fl.get("is_repairing", false)):
			fl_info_txt += "\n船塢維修中（剩 %d 小時），暫緩裝卸" % int(active_fl.get("repair_rem_hours", 0))
			_fleet_info_lbl.add_theme_color_override("font_color", INK_LOSS)
		else:
			_fleet_info_lbl.add_theme_color_override("font_color", INK_SUB)
		_fleet_info_lbl.text = fl_info_txt

	if selected_row.is_empty() and not rows.is_empty():
		selected_row = rows[0]
		_selected_good_id = String(selected_row["good_id"])

	var fl_cargo: Dictionary = {}
	if not active_fl.is_empty() and not _selected_good_id.is_empty():
		fl_cargo = (active_fl.get("cargo_by_good", {}) as Dictionary).get(_selected_good_id, {}) as Dictionary

	if not selected_row.is_empty():
		_sel_good_icon.texture = _assets.get_good_texture(_selected_good_id)
		_sel_good_name_lbl.text = String(selected_row["name_zh"])
		_sel_good_flow_lbl.text = "工坊日流：%s" % String(selected_row["ws_flow_text"])
		_sel_wh_qty_lbl.text = "%s 件" % String(selected_row["qty_text"])
		_sel_wh_qty_lbl.tooltip_text = "含稅均價：%s" % String(selected_row["avg_cost_text"])
	else:
		_sel_good_name_lbl.text = "尚未選取貨品"
		_sel_good_flow_lbl.text = "—"
		_sel_wh_qty_lbl.text = "—"

	var can_fl: bool = not active_fl.is_empty() and bool(active_fl.get("can_transfer", false))
	var max_load_u: int = int(fl_cargo.get("max_load_units", 0)) if can_fl else 0
	var max_unload_u: int = int(fl_cargo.get("max_unload_units", 0)) if can_fl else 0
	var fl_qty_raw: int = int(fl_cargo.get("qty_raw", 0))
	if not active_fl.is_empty() and not fl_cargo.is_empty():
		_sel_fl_qty_lbl.text = "%s 件" % String(fl_cargo.get("qty_text", "0"))
		_sel_fl_avg_lbl.text = String(fl_cargo.get("avg_cost_text", "—"))
	else:
		_sel_fl_qty_lbl.text = "—"
		_sel_fl_avg_lbl.text = "—"

	for q_v in TRANSFER_BATCHES:
		var q_amt: int = int(q_v)
		var bl: UICompactCoinButton = _load_buttons[q_amt] as UICompactCoinButton
		var bu: UICompactCoinButton = _unload_buttons[q_amt] as UICompactCoinButton
		var l_dis: bool = (not can_fl) or (max_load_u <= 0)
		var u_dis: bool = (not can_fl) or (fl_qty_raw <= 0 if q_amt == 0 else max_unload_u <= 0)
		var l_tip: String = "自商棧裝載上船（可裝上限 %d 件）" % max_load_u if not l_dis else "暫無法裝載（請確認船隊與商棧庫存）"
		if not l_dis and not _selected_good_id.is_empty():
			var l_units: int = max_load_u if q_amt == 0 else mini(q_amt, max_load_u)
			l_tip += "\n裝 %d 件將佔 %d 格（%s）" % [
				l_units, _session.cargo_stack_cells_units(_selected_good_id, l_units),
				_session.format_cargo_space_per_unit_text(_selected_good_id)]
		var u_tip: String = "自船艙卸入商棧（可卸上限 %d 件）" % max_unload_u if not u_dis else "暫無法卸貨（請確認船隊持貨）"
		bl.set_coin_disabled(l_dis, l_tip)
		bu.set_coin_disabled(u_dis, u_tip)

	if _load_space_lbl != null:
		if selected_row.is_empty():
			_load_space_lbl.text = ""
		else:
			var unit_sp_txt: String = _session.format_cargo_space_per_unit_text(_selected_good_id)
			if can_fl and max_load_u > 0:
				_load_space_lbl.text = "單件 %s · 全裝 %d 件將佔 %d 格" % [
					unit_sp_txt, max_load_u, _session.cargo_stack_cells_units(_selected_good_id, max_load_u)]
			else:
				_load_space_lbl.text = "單件 %s" % unit_sp_txt

	if _fleet_hold_vbox != null:
		_clear_children(_fleet_hold_vbox)
		if active_fl.is_empty():
			var emp_c := PanelContainer.new()
			emp_c.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 12, CARD_BAMBOO_TINT))
			_fleet_hold_vbox.add_child(emp_c)
			var emp_l := Label.new()
			emp_l.text = "尚無停泊我方船隊"
			emp_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			emp_l.add_theme_font_size_override("font_size", 13)
			emp_l.add_theme_color_override("font_color", INK_SUB)
			emp_c.add_child(emp_l)
		else:
			var cargo_map: Dictionary = active_fl.get("cargo_by_good", {}) as Dictionary
			var held_list: Array = []
			for gr_v in rows:
				var gr_d: Dictionary = gr_v
				var gid_h: String = String(gr_d.get("good_id", ""))
				var hc: Dictionary = cargo_map.get(gid_h, {}) as Dictionary
				if int(hc.get("qty_raw", 0)) > 0:
					held_list.append({"good_id": gid_h, "name_zh": String(gr_d.get("name_zh", gid_h)), "qty_text": String(hc.get("qty_text", "0")), "avg_cost_text": String(hc.get("avg_cost_text", "—"))})
			if held_list.is_empty():
				var emp_c2 := PanelContainer.new()
				emp_c2.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 14, CARD_BAMBOO_TINT))
				_fleet_hold_vbox.add_child(emp_c2)
				var emp_vb := VBoxContainer.new()
				emp_vb.add_theme_constant_override("separation", 4)
				emp_c2.add_child(emp_vb)
				var emp_t := Label.new()
				emp_t.text = "本船隊貨艙目前空載"
				emp_t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				emp_t.add_theme_font_override("font", _tb.bold_font())
				emp_t.add_theme_font_size_override("font_size", 13)
				emp_t.add_theme_color_override("font_color", INK_DARK)
				emp_vb.add_child(emp_t)
				var emp_s := Label.new()
				emp_s.text = "選取左側貨品並點擊上方「商棧裝船」即可免稅裝載"
				emp_s.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				emp_s.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				emp_s.add_theme_font_size_override("font_size", 12)
				emp_s.add_theme_color_override("font_color", INK_SUB)
				emp_vb.add_child(emp_s)
			else:
				for hi in range(held_list.size()):
					var hd: Dictionary = held_list[hi]
					var hgid: String = String(hd["good_id"])
					var hrp := PanelContainer.new()
					hrp.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 5, CARD_BAMBOO_TINT))
					hrp.gui_input.connect(_on_good_row_gui_input.bind(hgid))
					_fleet_hold_vbox.add_child(hrp)
					var hhb := HBoxContainer.new()
					hhb.add_theme_constant_override("separation", 6)
					hhb.mouse_filter = Control.MOUSE_FILTER_IGNORE
					hrp.add_child(hhb)
					var hico := TextureRect.new()
					hico.texture = _assets.get_good_texture(hgid)
					hico.custom_minimum_size = Vector2(22.0, 22.0)
					hico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
					hico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
					hico.mouse_filter = Control.MOUSE_FILTER_IGNORE
					hico.add_to_group("ui_decorative")
					hhb.add_child(hico)
					var hnm := Label.new()
					hnm.text = String(hd["name_zh"])
					hnm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
					hnm.add_theme_font_size_override("font_size", 13)
					hnm.add_theme_color_override("font_color", INK_DARK)
					hhb.add_child(hnm)
					var hqty := Label.new()
					hqty.text = "%s 件" % String(hd["qty_text"])
					hqty.add_theme_font_size_override("font_size", 13)
					hqty.add_theme_color_override("font_color", INK_DARK)
					_tb.apply_bold_numeric_font(hqty)
					hhb.add_child(hqty)
					var havg := Label.new()
					havg.text = "均價 %s" % String(hd["avg_cost_text"])
					havg.custom_minimum_size = Vector2(104.0, 0.0)
					havg.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
					havg.add_theme_font_size_override("font_size", 12)
					havg.add_theme_color_override("font_color", INK_SUB)
					_tb.apply_numeric_font(havg)
					hhb.add_child(havg)


func _make_tbl_num_lbl_ref(parent: Node, ratio: float) -> Label:
	var lbl := Label.new()
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.size_flags_stretch_ratio = ratio
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", 13)
	_tb.apply_numeric_font(lbl)
	parent.add_child(lbl)
	return lbl


func _on_good_row_gui_input(event: InputEvent, gid: String) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			select_good(gid)


func _render_overview_page() -> void:
	var d: Dictionary = _last_data
	_overview_summary_lbl.text = "已設分號 %d / %d 港 · 全圖商棧會計估值合計 %s" % [
		int(d.get("established_count", 0)),
		int(d.get("total_ports", 16)),
		String(d.get("total_all_ports_value_text", "0.00 兩")),
	]
	var ports: Array = d.get("all_ports_overview", []) as Array
	var new_p_keys: Array = []
	for p_v in ports:
		new_p_keys.append(String((p_v as Dictionary)["city_id"]))

	if new_p_keys != _overview_keys or _overview_rows.is_empty():
		_clear_children(_overview_rows_vbox)
		_overview_inspect_buttons.clear()
		_overview_rows.clear()
		_overview_keys = new_p_keys.duplicate()
		for i in range(ports.size()):
			var p: Dictionary = ports[i]
			var cid_p: String = String(p["city_id"])
			var is_cur: bool = (cid_p == _city_id)
			var has_wh: bool = bool(p["has_warehouse"])
			var rp := PanelContainer.new()
			rp.name = "WhOverviewRow_%s" % cid_p
			rp.custom_minimum_size = Vector2(0.0, float(OV_ROW_H))
			rp.add_theme_stylebox_override("panel", _make_row_style(i, is_cur))
			_overview_rows_vbox.add_child(rp)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 10)
			rp.add_child(hb)

			var nm := Label.new()
			nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			nm.size_flags_stretch_ratio = 1.00
			nm.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			nm.add_theme_font_override("font", _tb.bold_font() if is_cur else _tb.body_font())
			nm.add_theme_font_size_override("font_size", 14)
			nm.add_theme_color_override("font_color", INK_DARK)
			hb.add_child(nm)

			var st := Label.new()
			st.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			st.size_flags_stretch_ratio = 0.78
			st.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			st.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			st.add_theme_font_size_override("font_size", 13)
			hb.add_child(st)

			var stk_l: Label = _make_tbl_num_lbl_ref(hb, 0.90)
			var val_l: Label = _make_tbl_num_lbl_ref(hb, 1.15)
			var hs_l: Label = _make_tbl_num_lbl_ref(hb, 0.95)
			hs_l.add_theme_color_override("font_color", INK_DARK)
			var ws_l: Label = _make_tbl_num_lbl_ref(hb, 0.95)
			ws_l.add_theme_color_override("font_color", INK_DARK)

			var act_wrap := CenterContainer.new()
			act_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			act_wrap.size_flags_stretch_ratio = 0.80
			hb.add_child(act_wrap)

			var btn := UICompactCoinButton.new()
			btn.name = "BtnInspectPort_%s" % cid_p
			btn.setup(_assets, _tb, "切換檢視", false, "切換至該港商棧明細", 92)
			var cap_cid: String = cid_p
			btn.pressed.connect(func() -> void: _switch_inspect_port(cap_cid))
			act_wrap.add_child(btn)
			_overview_inspect_buttons[cid_p] = btn
			_overview_rows[cid_p] = {
				"row_idx": i,
				"rp": rp,
				"nm": nm,
				"st": st,
				"stk_l": stk_l,
				"val_l": val_l,
				"hs_l": hs_l,
				"ws_l": ws_l,
				"btn": btn,
				"last_cur": is_cur,
				"last_has_wh": has_wh,
			}

	for p_v2 in ports:
		var p2: Dictionary = p_v2
		var cid2: String = String(p2["city_id"])
		var is_cur2: bool = (cid2 == _city_id)
		var has_wh2: bool = bool(p2["has_warehouse"])
		var row_d: Dictionary = _overview_rows[cid2]
		if bool(row_d["last_cur"]) != is_cur2:
			row_d["last_cur"] = is_cur2
			(row_d["rp"] as PanelContainer).add_theme_stylebox_override("panel", _make_row_style(int(row_d["row_idx"]), is_cur2))
			(row_d["nm"] as Label).add_theme_font_override("font", _tb.bold_font() if is_cur2 else _tb.body_font())
		row_d["last_has_wh"] = has_wh2

		(row_d["nm"] as Label).text = String(p2["name_zh"])
		var st2: Label = row_d["st"]
		st2.text = String(p2["status_text"])
		st2.add_theme_color_override("font_color", INK_PROFIT if has_wh2 else INK_SUB)
		if has_wh2:
			_tb.apply_bold_numeric_font(st2)
		else:
			_tb.apply_numeric_font(st2)

		var stk_l2: Label = row_d["stk_l"]
		stk_l2.text = String(p2["total_stock_text"])
		stk_l2.add_theme_color_override("font_color", INK_DARK if has_wh2 else INK_SUB)

		var val_l2: Label = row_d["val_l"]
		val_l2.text = String(p2["total_value_text"])
		val_l2.add_theme_color_override("font_color", INK_DARK if has_wh2 else INK_SUB)
		if has_wh2:
			_tb.apply_bold_numeric_font(val_l2)
		else:
			_tb.apply_numeric_font(val_l2)

		(row_d["hs_l"] as Label).text = String(p2["housing_text"])
		(row_d["ws_l"] as Label).text = String(p2["workshop_text"])
		var btn2: UICompactCoinButton = row_d["btn"] as UICompactCoinButton
		var can_open_port: bool = has_wh2 or bool(p2.get("has_docked_fleet", false))
		if can_open_port:
			btn2.set_coin_disabled(false, "切換至該港商棧明細" if has_wh2 else "前往本港開立商棧分號")
		else:
			btn2.set_coin_disabled(true, "須派本號船隊停泊當地，方可開立分棧")


func _clear_children(container: Node) -> void:
	if container == null:
		return
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.queue_free()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func current_city_id() -> String:
	return _city_id


func active_tab() -> int:
	return _active_tab


func last_data() -> Dictionary:
	return _last_data.duplicate(true)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"root_vbox": _root_vbox,
		"title_label": _title_lbl,
		"status_badge_label": _status_badge_lbl,
		"ports_count_label": _ports_count_lbl,
		"btn_close": _btn_close,
		"tab_buttons": _tab_buttons,
		"btn_establish": _btn_establish,
		"btn_confirm_establish": _btn_confirm_est,
		"btn_cancel_establish": _btn_cancel_est,
		"btn_filter_toggle": _btn_filter_toggle,
		"opt_docked_fleet": _opt_docked_fleet,
		"fleet_cargo_bar": _fleet_cargo_bar,
		"load_buttons": _load_buttons,
		"unload_buttons": _unload_buttons,
		"overview_inspect_buttons": _overview_inspect_buttons,
		"status_label": _status_lbl,
	}
