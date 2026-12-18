extends Control
## M7-2 批次二「本號商棧貨倉雙分頁彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 分頁一【本港棧房與倉船調撥】：未設棧時支援一次性規費開立分號（附防誤觸確認）；
##    已設棧時左欄呈現 18 貨庫存／含稅均價／帳面總值／工坊日流，右欄承接停泊船隊免稅裝卸；
## 2. 分頁二【十六港分號總覽】：一覽 16 港設棧狀態、庫存、估值與本號住宅／工坊數，支援一鍵切換檢視。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal navigate_modal_requested(modal_id: String, city_id: String)
signal fleet_selection_sync_requested(fleet_id: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const TAB_LOCAL: int = 0
const TAB_OVERVIEW: int = 1
const TAB_LABELS: PackedStringArray = [
	"本港棧房與倉船調撥",
	"十六港分號總覽",
]
const TRANSFER_BATCHES: Array = [1, 10, 50, 0]
const GOOD_ICON_PX: int = 28
const SEL_ICON_PX: int = 38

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

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _status_badge_lbl: Label = null
var _silver_badge_lbl: Label = null
var _btn_jump_market: Button = null
var _btn_jump_housing: Button = null
var _btn_jump_workshop: Button = null
var _btn_close: Button = null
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
var _local_rows_vbox: VBoxContainer = null
var _local_good_keys: Array = []
var _local_good_rows: Dictionary = {}
var _opt_docked_fleet: OptionButton = null
var _fleet_info_lbl: Label = null
var _sel_good_icon: TextureRect = null
var _sel_good_name_lbl: Label = null
var _sel_good_flow_lbl: Label = null
var _sel_wh_qty_lbl: Label = null
var _sel_fl_qty_lbl: Label = null
var _sel_fl_avg_lbl: Label = null
var _load_buttons: Dictionary = {}
var _unload_buttons: Dictionary = {}

var _page_overview: VBoxContainer = null
var _overview_summary_lbl: Label = null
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

	var backdrop := ColorRect.new()
	backdrop.name = "WarehouseModalBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.68)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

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
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.62), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "WarehouseRootVBox"
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 頂部烏木壓頂橫匾（去繁冗重複單字印章，保持簡潔）
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	_title_lbl = Label.new()
	_title_lbl.name = "WarehouseModalTitle"
	_title_lbl.text = "本號商棧貨倉"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	hdr.add_child(_title_lbl)

	_status_badge_lbl = _make_header_badge(hdr, "尚未設棧", _assets.color_of("ebony_header_sub"))
	_silver_badge_lbl = _make_header_badge(hdr, "庫銀 0.00 兩", _assets.color_of("hud_silver_gold"))

	_btn_jump_market = Button.new()
	_btn_jump_market.name = "BtnJumpMarket"
	_btn_jump_market.text = "前往市場"
	_btn_jump_market.custom_minimum_size = Vector2(92.0, 32.0)
	_btn_jump_market.add_theme_font_size_override("font_size", 13)
	_tb.style_secondary_button(_btn_jump_market, [10, 4], "regular")
	_btn_jump_market.pressed.connect(func() -> void: _request_jump("market_trade"))
	hdr.add_child(_btn_jump_market)

	_btn_jump_housing = Button.new()
	_btn_jump_housing.name = "BtnJumpHousing"
	_btn_jump_housing.text = "本號住宅"
	_btn_jump_housing.custom_minimum_size = Vector2(92.0, 32.0)
	_btn_jump_housing.add_theme_font_size_override("font_size", 13)
	_tb.style_secondary_button(_btn_jump_housing, [10, 4], "regular")
	_btn_jump_housing.pressed.connect(func() -> void: _request_jump("city_housing"))
	hdr.add_child(_btn_jump_housing)

	_btn_jump_workshop = Button.new()
	_btn_jump_workshop.name = "BtnJumpWorkshop"
	_btn_jump_workshop.text = "本號工坊"
	_btn_jump_workshop.custom_minimum_size = Vector2(92.0, 32.0)
	_btn_jump_workshop.add_theme_font_size_override("font_size", 13)
	_tb.style_secondary_button(_btn_jump_workshop, [10, 4], "regular")
	_btn_jump_workshop.pressed.connect(func() -> void: _request_jump("city_workshop"))
	hdr.add_child(_btn_jump_workshop)

	_btn_close = Button.new()
	_btn_close.name = "BtnCloseWarehouseModal"
	_btn_close.text = "✕"
	_btn_close.custom_minimum_size = Vector2(36.0, 32.0)
	_tb.style_secondary_button(_btn_close, [8, 4], "regular")
	_btn_close.pressed.connect(close_modal)
	hdr.add_child(_btn_close)

	# 雙分頁卡槽
	var tab_bar: HBoxContainer = _tb.create_tab_well(_root_vbox, 6, 4, 6)
	tab_bar.name = "WarehouseTabBar"
	_tab_buttons.clear()
	for i in range(TAB_LABELS.size()):
		var tb := Button.new()
		tb.name = "BtnWarehouseTab_%d" % i
		tb.text = TAB_LABELS[i]
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size = Vector2(0.0, 32.0)
		tb.add_theme_font_size_override("font_size", 14)
		var idx: int = i
		tb.pressed.connect(func() -> void: set_active_tab(idx))
		tab_bar.add_child(tb)
		_tab_buttons.append(tb)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 1.0)
	div.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_child(body_stack)

	_build_page_local(body_stack)
	_build_page_overview(body_stack)

	# 固定單行底部狀態列
	var bot_rule := ColorRect.new()
	bot_rule.custom_minimum_size = Vector2(0.0, 1.0)
	bot_rule.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(bot_rule)

	_status_lbl = Label.new()
	_status_lbl.name = "WarehouseStatusLabel"
	_status_lbl.text = "就緒"
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _make_header_badge(parent: Node, init_txt: String, fg_col: Color) -> Label:
	var pill := PanelContainer.new()
	pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pill.add_theme_stylebox_override("panel", _tb.make_dark_header_badge_style(10, 4))
	parent.add_child(pill)
	var lbl := Label.new()
	lbl.text = init_txt
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", fg_col)
	_tb.apply_bold_numeric_font(lbl)
	pill.add_child(lbl)
	return lbl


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


func _build_page_local(parent: Control) -> void:
	_page_local = VBoxContainer.new()
	_page_local.name = "PageWarehouseLocal"
	_page_local.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_local.add_theme_constant_override("separation", 8)
	parent.add_child(_page_local)

	# 態 A：未設棧開立面板
	_unestablished_box = CenterContainer.new()
	_unestablished_box.name = "WarehouseUnestablishedBox"
	_unestablished_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_local.add_child(_unestablished_box)

	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(700.0, 340.0)
	card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, true, 28, 22))
	_unestablished_box.add_child(card)

	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 12)
	card.add_child(cvb)

	_est_card_title_lbl = Label.new()
	_est_card_title_lbl.text = "設立本號商棧分號"
	_est_card_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_est_card_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_est_card_title_lbl.add_theme_font_size_override("font_size", 20)
	_est_card_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	cvb.add_child(_est_card_title_lbl)

	var fee_hb := HBoxContainer.new()
	fee_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	fee_hb.add_theme_constant_override("separation", 24)
	cvb.add_child(fee_hb)

	_est_fee_lbl = Label.new()
	_est_fee_lbl.text = "一次性開辦規費：5,000.00 兩"
	_est_fee_lbl.add_theme_font_size_override("font_size", 15)
	_est_fee_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
	_tb.apply_bold_numeric_font(_est_fee_lbl)
	fee_hb.add_child(_est_fee_lbl)

	_est_bal_lbl = Label.new()
	_est_bal_lbl.text = "本號當前庫銀：—"
	_est_bal_lbl.add_theme_font_size_override("font_size", 15)
	_est_bal_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_est_bal_lbl)
	fee_hb.add_child(_est_bal_lbl)

	var sep := ColorRect.new()
	sep.custom_minimum_size = Vector2(0.0, 1.0)
	sep.color = _assets.color_of("ledger_rule")
	cvb.add_child(sep)

	var perks_lbl := Label.new()
	perks_lbl.text = "開立權益說明：\n• 立即解鎖本港「市場 ⇄ 商棧」買賣與「商棧 ⇄ 船艙」免稅裝卸\n• 本港商棧無倉容上限、無每日維護費，供自有工坊直接領料入庫\n• 取得於本港立項興建標準住宅與特產工坊之置產資格"
	perks_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	perks_lbl.add_theme_font_size_override("font_size", 14)
	perks_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	cvb.add_child(perks_lbl)

	var act_center := CenterContainer.new()
	cvb.add_child(act_center)

	_btn_establish = Button.new()
	_btn_establish.name = "BtnEstablishWarehouse"
	_btn_establish.text = "開立本號商棧"
	_btn_establish.custom_minimum_size = Vector2(210.0, 42.0)
	_btn_establish.add_theme_font_size_override("font_size", 15)
	_tb.style_primary_button(_btn_establish, [16, 6], "regular")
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
	cf_lbl.add_theme_font_size_override("font_size", 14)
	cf_lbl.add_theme_color_override("font_color", _assets.color_of("vermilion_red"))
	_est_confirm_row.add_child(cf_lbl)

	_btn_confirm_est = Button.new()
	_btn_confirm_est.name = "BtnConfirmEstablishWarehouse"
	_btn_confirm_est.text = "確認開立"
	_btn_confirm_est.custom_minimum_size = Vector2(116.0, 34.0)
	_tb.style_primary_button(_btn_confirm_est, [12, 4], "regular")
	_btn_confirm_est.pressed.connect(_on_confirm_establish_clicked)
	_est_confirm_row.add_child(_btn_confirm_est)

	_btn_cancel_est = Button.new()
	_btn_cancel_est.name = "BtnCancelEstablishWarehouse"
	_btn_cancel_est.text = "取消"
	_btn_cancel_est.custom_minimum_size = Vector2(88.0, 34.0)
	_tb.style_secondary_button(_btn_cancel_est, [10, 4], "regular")
	_btn_cancel_est.pressed.connect(_on_cancel_establish_clicked)
	_est_confirm_row.add_child(_btn_cancel_est)

	# 態 B：已設棧雙欄
	_established_split = HBoxContainer.new()
	_established_split.name = "WarehouseEstablishedSplit"
	_established_split.visible = false
	_established_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_established_split.add_theme_constant_override("separation", 14)
	_page_local.add_child(_established_split)

	# 左欄：18 貨帳冊表
	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.85
	left_col.add_theme_constant_override("separation", 6)
	_established_split.add_child(left_col)

	var left_top := HBoxContainer.new()
	left_top.add_theme_constant_override("separation", 10)
	left_col.add_child(left_top)

	var left_title := Label.new()
	left_title.text = "本港棧房存貨明細"
	left_title.add_theme_font_override("font", _tb.bold_font())
	left_title.add_theme_font_size_override("font_size", 15)
	left_title.add_theme_color_override("font_color", _assets.color_of("ledger_section_ink"))
	left_top.add_child(left_title)

	_local_summary_lbl = Label.new()
	_local_summary_lbl.text = "總庫存：0 件"
	_local_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_local_summary_lbl.add_theme_font_size_override("font_size", 13)
	_local_summary_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_local_summary_lbl)
	left_top.add_child(_local_summary_lbl)

	_btn_filter_toggle = Button.new()
	_btn_filter_toggle.name = "BtnToggleWhFilter"
	_btn_filter_toggle.text = "只看有貨/工坊"
	_btn_filter_toggle.custom_minimum_size = Vector2(128.0, 28.0)
	_btn_filter_toggle.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_filter_toggle, [10, 2])
	_btn_filter_toggle.pressed.connect(_on_filter_toggle_pressed)
	left_top.add_child(_btn_filter_toggle)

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
	left_col.add_child(tbl_hdr)

	var hbox_hdr := HBoxContainer.new()
	hbox_hdr.add_theme_constant_override("separation", 8)
	tbl_hdr.add_child(hbox_hdr)
	hbox_hdr.add_child(_make_hdr_lbl("貨品", 1.35, HORIZONTAL_ALIGNMENT_LEFT))
	hbox_hdr.add_child(_make_hdr_lbl("商棧庫存", 0.80, HORIZONTAL_ALIGNMENT_RIGHT))
	hbox_hdr.add_child(_make_hdr_lbl("含稅均價", 0.90, HORIZONTAL_ALIGNMENT_RIGHT))
	hbox_hdr.add_child(_make_hdr_lbl("帳面總值", 1.00, HORIZONTAL_ALIGNMENT_RIGHT))
	hbox_hdr.add_child(_make_hdr_lbl("本地工坊日流", 1.05, HORIZONTAL_ALIGNMENT_RIGHT))

	var local_scroll := ScrollContainer.new()
	local_scroll.name = "WarehouseGoodsScroll"
	local_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	local_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(local_scroll)

	_local_rows_vbox = VBoxContainer.new()
	_local_rows_vbox.name = "WarehouseGoodsVBox"
	_local_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_local_rows_vbox.add_theme_constant_override("separation", 3)
	local_scroll.add_child(_local_rows_vbox)

	# 右欄：停泊船隊免稅裝卸台
	var right_panel := PanelContainer.new()
	right_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_panel.size_flags_stretch_ratio = 1.0
	right_panel.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(14, 4, true))
	_established_split.add_child(right_panel)

	var right_vb := VBoxContainer.new()
	right_vb.add_theme_constant_override("separation", 10)
	right_panel.add_child(right_vb)

	_tb.create_ledger_section_header(right_vb, "停泊船隊免稅裝卸台", "bronze_gold", "")

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	right_vb.add_child(fl_row)

	var fl_cap := Label.new()
	fl_cap.text = "停泊船隊"
	fl_cap.add_theme_font_size_override("font_size", 13)
	fl_cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	fl_row.add_child(fl_cap)

	_opt_docked_fleet = OptionButton.new()
	_opt_docked_fleet.name = "OptWhDockedFleet"
	_opt_docked_fleet.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_docked_fleet.custom_minimum_size = Vector2(0.0, 30.0)
	_opt_docked_fleet.item_selected.connect(_on_fleet_selected)
	fl_row.add_child(_opt_docked_fleet)

	_fleet_info_lbl = Label.new()
	_fleet_info_lbl.text = "本港目前無我方停泊船隊"
	_fleet_info_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_fleet_info_lbl.add_theme_font_size_override("font_size", 13)
	_fleet_info_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_fleet_info_lbl)
	right_vb.add_child(_fleet_info_lbl)

	var sel_card := PanelContainer.new()
	sel_card.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(0, true, 12, 10))
	right_vb.add_child(sel_card)

	var sel_vb := VBoxContainer.new()
	sel_vb.add_theme_constant_override("separation", 8)
	sel_card.add_child(sel_vb)

	var sel_top := HBoxContainer.new()
	sel_top.add_theme_constant_override("separation", 10)
	sel_vb.add_child(sel_top)

	var sel_slot := PanelContainer.new()
	_tb.style_good_icon_slot(sel_slot, 3)
	sel_top.add_child(sel_slot)

	_sel_good_icon = TextureRect.new()
	_sel_good_icon.custom_minimum_size = Vector2(SEL_ICON_PX, SEL_ICON_PX)
	_sel_good_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_sel_good_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	sel_slot.add_child(_sel_good_icon)

	var sel_nm_vb := VBoxContainer.new()
	sel_nm_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sel_nm_vb.add_theme_constant_override("separation", 2)
	sel_top.add_child(sel_nm_vb)

	_sel_good_name_lbl = Label.new()
	_sel_good_name_lbl.text = "選定貨物"
	_sel_good_name_lbl.add_theme_font_override("font", _tb.bold_font())
	_sel_good_name_lbl.add_theme_font_size_override("font_size", 16)
	_sel_good_name_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	sel_nm_vb.add_child(_sel_good_name_lbl)

	_sel_good_flow_lbl = Label.new()
	_sel_good_flow_lbl.text = "本地工坊日流：—"
	_sel_good_flow_lbl.add_theme_font_size_override("font_size", 12)
	_sel_good_flow_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_sel_good_flow_lbl)
	sel_nm_vb.add_child(_sel_good_flow_lbl)

	var cmp_grid := GridContainer.new()
	cmp_grid.columns = 2
	cmp_grid.add_theme_constant_override("h_separation", 12)
	cmp_grid.add_theme_constant_override("v_separation", 4)
	sel_vb.add_child(cmp_grid)

	_sel_wh_qty_lbl = _make_cmp_cell(cmp_grid, "商棧現存")
	_sel_fl_qty_lbl = _make_cmp_cell(cmp_grid, "船艙現存")
	_sel_fl_avg_lbl = _make_cmp_cell(cmp_grid, "船艙持倉均價")
	var tax_note_lbl := _make_cmp_cell(cmp_grid, "調撥稅費")
	tax_note_lbl.text = "免稅調撥"

	# 商棧 → 裝船
	_tb.create_ledger_section_header(right_vb, "商棧 → 裝船（免稅）", "bronze_gold", "")
	var load_hb := HBoxContainer.new()
	load_hb.add_theme_constant_override("separation", 6)
	right_vb.add_child(load_hb)
	for q_v in TRANSFER_BATCHES:
		var q_amt: int = int(q_v)
		var btn_l := Button.new()
		btn_l.name = "BtnLoad_%d" % q_amt
		btn_l.text = "全裝" if q_amt == 0 else "+%d" % q_amt
		btn_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_l.custom_minimum_size = Vector2(0.0, 34.0)
		_tb.style_primary_button(btn_l, [8, 4], "regular")
		_tb.apply_bold_numeric_font(btn_l)
		btn_l.pressed.connect(func() -> void: execute_transfer(q_amt, true))
		load_hb.add_child(btn_l)
		_load_buttons[q_amt] = btn_l

	# 船艙 → 卸棧
	_tb.create_ledger_section_header(right_vb, "船艙 → 卸棧（免稅）", "bronze_gold", "")
	var unload_hb := HBoxContainer.new()
	unload_hb.add_theme_constant_override("separation", 6)
	right_vb.add_child(unload_hb)
	for q_v2 in TRANSFER_BATCHES:
		var q_amt2: int = int(q_v2)
		var btn_u := Button.new()
		btn_u.name = "BtnUnload_%d" % q_amt2
		btn_u.text = "全卸" if q_amt2 == 0 else "+%d" % q_amt2
		btn_u.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn_u.custom_minimum_size = Vector2(0.0, 34.0)
		_tb.style_secondary_button(btn_u, [8, 4], "regular")
		_tb.apply_bold_numeric_font(btn_u)
		btn_u.pressed.connect(func() -> void: execute_transfer(q_amt2, false))
		unload_hb.add_child(btn_u)
		_unload_buttons[q_amt2] = btn_u


func _make_cmp_cell(grid: GridContainer, cap_txt: String) -> Label:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 1)
	grid.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 11)
	cap.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(cap)
	var val := Label.new()
	val.text = "—"
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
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

	_overview_summary_lbl = Label.new()
	_overview_summary_lbl.text = "已設分號：0 / 16 港"
	_overview_summary_lbl.add_theme_font_size_override("font_size", 14)
	_overview_summary_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_overview_summary_lbl)
	_page_overview.add_child(_overview_summary_lbl)

	var ov_hdr := PanelContainer.new()
	var hdr_sb := StyleBoxFlat.new()
	hdr_sb.bg_color = _assets.color_of("ebony_wood")
	hdr_sb.border_color = _assets.color_of("bronze_gold")
	hdr_sb.border_width_bottom = 2
	hdr_sb.content_margin_left = 10.0
	hdr_sb.content_margin_right = 10.0
	hdr_sb.content_margin_top = 6.0
	hdr_sb.content_margin_bottom = 6.0
	ov_hdr.add_theme_stylebox_override("panel", hdr_sb)
	_page_overview.add_child(ov_hdr)

	var ohb := HBoxContainer.new()
	ohb.add_theme_constant_override("separation", 10)
	ov_hdr.add_child(ohb)
	ohb.add_child(_make_hdr_lbl("港口", 1.00, HORIZONTAL_ALIGNMENT_LEFT))
	ohb.add_child(_make_hdr_lbl("分號狀態", 0.75, HORIZONTAL_ALIGNMENT_CENTER))
	ohb.add_child(_make_hdr_lbl("庫存總件數", 0.90, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("商棧會計估值", 1.15, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("本號住宅 (成/建)", 0.95, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("本號工坊 (成/建)", 0.95, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("操作", 0.75, HORIZONTAL_ALIGNMENT_CENTER))

	var ov_scroll := ScrollContainer.new()
	ov_scroll.name = "WarehouseOverviewScroll"
	ov_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	ov_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_page_overview.add_child(ov_scroll)

	_overview_rows_vbox = VBoxContainer.new()
	_overview_rows_vbox.name = "WarehouseOverviewVBox"
	_overview_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_overview_rows_vbox.add_theme_constant_override("separation", 3)
	ov_scroll.add_child(_overview_rows_vbox)


func open_modal(city_id: String, fleet_id: String = "", tab_idx: int = -1) -> void:
	_city_id = city_id
	_selected_fleet_id = fleet_id
	_confirming_establish = false
	if tab_idx >= TAB_LOCAL and tab_idx <= TAB_OVERVIEW:
		_active_tab = tab_idx
	else:
		_active_tab = TAB_LOCAL
	visible = true
	refresh()


func close_modal() -> void:
	if not visible:
		return
	_confirming_establish = false
	visible = false
	modal_closed.emit()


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


func _request_jump(modal_id: String) -> void:
	if _city_id.is_empty():
		return
	navigate_modal_requested.emit(modal_id, _city_id)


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
		var msg: String = String(res.get("message", "已開立本號商棧"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "開立商棧失敗")))
		_set_status(err_m, false)
	return res


func execute_transfer(qty: int, to_fleet: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未就緒"}
	if _selected_fleet_id.is_empty():
		var no_f_msg: String = "本港目前無停泊船隊可調撥"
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
		var msg: String = String(res.get("message", "調撥完成"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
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
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override(
		"font_color",
		_assets.color_of("profit_green") if ok_tone else _assets.color_of("loss_red")
	)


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
	_title_lbl.text = "【%s】本號商棧貨倉" % city_zh
	_status_badge_lbl.text = String(d.get("status_label", "尚未設棧"))
	_status_badge_lbl.add_theme_color_override(
		"font_color",
		Color(0.58, 0.88, 0.65) if bool(d.get("has_warehouse", false)) else _assets.color_of("ebony_header_sub")
	)
	_silver_badge_lbl.text = "庫銀 %s" % String(d.get("player_silver_text", "0.00 兩"))

	for i in range(_tab_buttons.size()):
		var tb: Button = _tab_buttons[i] as Button
		if i == _active_tab:
			_tb.style_active_subtab(tb, [12, 4], "regular")
		else:
			_tb.style_inactive_subtab(tb, [12, 4], "regular")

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
		_est_card_title_lbl.text = "設立【%s】本號商棧分號" % String(d.get("name_zh", _city_id))
		_est_fee_lbl.text = "一次性開辦規費：%s" % String(d.get("establish_fee_text", "5,000.00 兩"))
		_est_bal_lbl.text = "本號當前庫銀：%s" % String(d.get("player_silver_text", "0.00 兩"))
		var can_est: bool = bool(d.get("can_establish", false))
		_btn_establish.disabled = not can_est
		_btn_establish.visible = not _confirming_establish
		_est_confirm_row.visible = can_est and _confirming_establish
		_btn_confirm_est.disabled = not can_est
		if not can_est:
			_set_status(String(d.get("establish_reason", "無法開立商棧")), false)
		return

	_local_summary_lbl.text = "總件數：%s ｜ 業務總成本：%s ｜ 會計估值：%s" % [
		String(d.get("local_total_qty_text", "0 件")),
		String(d.get("local_total_book_text", "0.00 兩")),
		String(d.get("local_total_acct_text", "0.00 兩")),
	]
	_btn_filter_toggle.text = "顯示全部 18 貨" if _filter_relevant_only else "只看有貨/工坊"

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
			empty_l.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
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
				rp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(vi, vis_sel, 8, 5))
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
				_tb.style_good_icon_slot(islot, 2)
				islot.mouse_filter = Control.MOUSE_FILTER_IGNORE
				col1.add_child(islot)
				var ico := TextureRect.new()
				ico.texture = _assets.get_good_texture(vgid)
				ico.custom_minimum_size = Vector2(GOOD_ICON_PX, GOOD_ICON_PX)
				ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
				islot.add_child(ico)

				var nm_l := Label.new()
				nm_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				nm_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
				nm_l.add_theme_font_override("font", _tb.bold_font() if vis_sel else _tb.body_font())
				nm_l.add_theme_font_size_override("font_size", 14)
				nm_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				col1.add_child(nm_l)

				var qty_l: Label = _make_tbl_num_lbl_ref(hb, 0.80)
				var avg_l: Label = _make_tbl_num_lbl_ref(hb, 0.90)
				var val_l: Label = _make_tbl_num_lbl_ref(hb, 1.00)
				var flow_l: Label = _make_tbl_num_lbl_ref(hb, 1.05)

				_local_good_rows[vgid] = {
					"row_idx": vi,
					"rp": rp,
					"nm_l": nm_l,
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
				(gr["rp"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_ledger_row_style(int(gr["row_idx"]), vis_sel2, 8, 5))
				(gr["nm_l"] as Label).add_theme_font_override("font", _tb.bold_font() if vis_sel2 else _tb.body_font())
			(gr["nm_l"] as Label).text = String(vr2["name_zh"])
			var has_stk: bool = bool(vr2["has_stock"])
			var qty_l2: Label = gr["qty_l"]
			qty_l2.text = String(vr2["qty_text"])
			qty_l2.add_theme_color_override("font_color", _assets.color_of("charcoal_ink" if has_stk else "secondary_ink"))
			if has_stk:
				_tb.apply_bold_numeric_font(qty_l2)
			else:
				_tb.apply_numeric_font(qty_l2)
			var avg_l2: Label = gr["avg_l"]
			avg_l2.text = String(vr2["avg_cost_text"])
			avg_l2.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			var val_l2: Label = gr["val_l"]
			val_l2.text = String(vr2["book_value_text"])
			val_l2.add_theme_color_override("font_color", _assets.color_of("charcoal_ink" if has_stk else "secondary_ink"))
			var f_sign: int = int(vr2.get("ws_flow_sign", 0))
			var f_col_k: String = "profit_green" if f_sign > 0 else ("bronze_dark" if f_sign < 0 else "secondary_ink")
			var flow_l2: Label = gr["flow_l"]
			flow_l2.text = String(vr2["ws_flow_text"])
			flow_l2.add_theme_color_override("font_color", _assets.color_of(f_col_k))
			if f_sign != 0:
				_tb.apply_bold_numeric_font(flow_l2)
			else:
				_tb.apply_numeric_font(flow_l2)

	# 右欄：船隊與選定貨品裝卸狀態
	var docked_fleets: Array = d.get("docked_fleets", []) as Array
	var active_fl: Dictionary = {}
	if docked_fleets.is_empty():
		ThemeBuilder.sync_option_button_items(_opt_docked_fleet, [], "", "（本港無停泊我方船隊）")
		_fleet_info_lbl.text = "本港無停泊我方船隊，請先派遣船隊入港"
		_fleet_info_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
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

		var fl_info_txt: String = "%s ｜ 艙容 %s / %s（剩 %s）" % [
			String(active_fl["ships_short"]),
			String(active_fl["used_space_text"]),
			String(active_fl["total_capacity_text"]),
			String(active_fl["remaining_space_text"]),
		]
		if bool(active_fl.get("is_repairing", false)):
			fl_info_txt += "\n船塢維修中（剩 %d 小時），暫不可裝卸貨物" % int(active_fl.get("repair_rem_hours", 0))
			_fleet_info_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		else:
			_fleet_info_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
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
		_sel_good_flow_lbl.text = "本地工坊日流：%s" % String(selected_row["ws_flow_text"])
		_sel_wh_qty_lbl.text = "%s 件（均 %s）" % [String(selected_row["qty_text"]), String(selected_row["avg_cost_text"])]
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
		var bl: Button = _load_buttons[q_amt] as Button
		var bu: Button = _unload_buttons[q_amt] as Button
		bl.disabled = (not can_fl) or (max_load_u <= 0)
		if q_amt == 0:
			bu.disabled = (not can_fl) or (fl_qty_raw <= 0)
		else:
			bu.disabled = (not can_fl) or (max_unload_u <= 0)


func _make_tbl_num_lbl_ref(parent: Node, ratio: float) -> Label:
	var lbl := Label.new()
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.size_flags_stretch_ratio = ratio
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", 13)
	_tb.apply_numeric_font(lbl)
	parent.add_child(lbl)
	return lbl


func _add_tbl_num_lbl(parent: Node, txt: String, ratio: float, col_key: String, is_bold: bool) -> void:
	var lbl := Label.new()
	lbl.text = txt
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.size_flags_stretch_ratio = ratio
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", _assets.color_of(col_key))
	if is_bold:
		_tb.apply_bold_numeric_font(lbl)
	else:
		_tb.apply_numeric_font(lbl)
	parent.add_child(lbl)


func _on_good_row_gui_input(event: InputEvent, gid: String) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			select_good(gid)


func _render_overview_page() -> void:
	var d: Dictionary = _last_data
	_overview_summary_lbl.text = "已設分號：%d / %d 港 ｜ 全圖商棧會計估值合計：%s" % [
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
			rp.add_theme_stylebox_override("panel", _tb.make_ledger_row_style(i, is_cur, 10, 5))
			_overview_rows_vbox.add_child(rp)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 10)
			rp.add_child(hb)

			var nm := Label.new()
			nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			nm.size_flags_stretch_ratio = 1.00
			nm.add_theme_font_override("font", _tb.bold_font() if is_cur else _tb.body_font())
			nm.add_theme_font_size_override("font_size", 14)
			nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			hb.add_child(nm)

			var st := Label.new()
			st.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			st.size_flags_stretch_ratio = 0.75
			st.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			st.add_theme_font_size_override("font_size", 13)
			hb.add_child(st)

			var stk_l: Label = _make_tbl_num_lbl_ref(hb, 0.90)
			var val_l: Label = _make_tbl_num_lbl_ref(hb, 1.15)
			var hs_l: Label = _make_tbl_num_lbl_ref(hb, 0.95)
			hs_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			var ws_l: Label = _make_tbl_num_lbl_ref(hb, 0.95)
			ws_l.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))

			var act_wrap := CenterContainer.new()
			act_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			act_wrap.size_flags_stretch_ratio = 0.75
			hb.add_child(act_wrap)

			var btn := Button.new()
			btn.name = "BtnInspectPort_%s" % cid_p
			btn.text = "切換檢視"
			btn.custom_minimum_size = Vector2(88.0, 26.0)
			btn.add_theme_font_size_override("font_size", 12)
			_tb.style_compact_primary_button(btn, [8, 2]) if not has_wh else _tb.style_compact_secondary_button(btn, [8, 2])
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
			(row_d["rp"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_ledger_row_style(int(row_d["row_idx"]), is_cur2, 10, 5))
			(row_d["nm"] as Label).add_theme_font_override("font", _tb.bold_font() if is_cur2 else _tb.body_font())
		if bool(row_d["last_has_wh"]) != has_wh2:
			row_d["last_has_wh"] = has_wh2
			var btn2: Button = row_d["btn"]
			_tb.style_compact_primary_button(btn2, [8, 2]) if not has_wh2 else _tb.style_compact_secondary_button(btn2, [8, 2])

		(row_d["nm"] as Label).text = String(p2["name_zh"])
		var st2: Label = row_d["st"]
		st2.text = String(p2["status_text"])
		st2.add_theme_color_override("font_color", _assets.color_of("profit_green" if has_wh2 else "secondary_ink"))
		if has_wh2:
			_tb.apply_bold_numeric_font(st2)
		else:
			_tb.apply_numeric_font(st2)

		var stk_l2: Label = row_d["stk_l"]
		stk_l2.text = String(p2["total_stock_text"])
		stk_l2.add_theme_color_override("font_color", _assets.color_of("charcoal_ink" if has_wh2 else "secondary_ink"))

		var val_l2: Label = row_d["val_l"]
		val_l2.text = String(p2["total_value_text"])
		val_l2.add_theme_color_override("font_color", _assets.color_of("charcoal_ink" if has_wh2 else "secondary_ink"))
		if has_wh2:
			_tb.apply_bold_numeric_font(val_l2)
		else:
			_tb.apply_numeric_font(val_l2)

		(row_d["hs_l"] as Label).text = String(p2["housing_text"])
		(row_d["ws_l"] as Label).text = String(p2["workshop_text"])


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
		"silver_badge_label": _silver_badge_lbl,
		"btn_jump_market": _btn_jump_market,
		"btn_jump_housing": _btn_jump_housing,
		"btn_jump_workshop": _btn_jump_workshop,
		"btn_close": _btn_close,
		"tab_buttons": _tab_buttons,
		"btn_establish": _btn_establish,
		"btn_confirm_establish": _btn_confirm_est,
		"btn_cancel_establish": _btn_cancel_est,
		"btn_filter_toggle": _btn_filter_toggle,
		"opt_docked_fleet": _opt_docked_fleet,
		"load_buttons": _load_buttons,
		"unload_buttons": _unload_buttons,
		"overview_inspect_buttons": _overview_inspect_buttons,
		"status_label": _status_lbl,
	}
