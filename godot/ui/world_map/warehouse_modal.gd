extends Control
## 商棧貨倉三分頁彈窗（x=40, y=80, w=1480, h=960）：
## 1. 全面換裝 UI_Panel_Drawer_Main、UIPlaqueHeader（零跨窗捷徑鈕）、UITabBar、UIInkDivider、
##    UIPaperGridFrame（素雅無格宣紙底框）、UIPhysicalBar（物理貨艙木槽）、UISealBadge、雙色大漆調撥鈕與 UIMotion；
## 2. 分頁一【本港棧房與倉船調撥】：未設棧開立分號（須有駐港船隊，附二次確認），已設棧呈現 18 貨帳冊與免稅裝卸台；
## 3. 分頁二【本港掌櫃託管】：依工坊日耗與缺料設定自動買料／出貨規則、保本護欄與商號全局庫銀底線，採原地池化更新；
## 4. 分頁三【十八港分號總覽】：一覽 18 港設棧狀態、掌櫃託管品數、庫存與自有實業，嚴守現場開棧迷霧並保留 M7-3 原地池化。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal navigate_modal_requested(modal_id: String, city_id: String)
signal fleet_selection_sync_requested(fleet_id: String)
signal dispatch_fleet_to_port_requested(port_id: String)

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
const TAB_KEEPER: int = 1
const TAB_OVERVIEW: int = 2
const TAB_LABELS: PackedStringArray = [
	"本港棧房與倉船調撥",
	"本港掌櫃託管",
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
const KEEPER_ICON_PX: int = 28
const KEEPER_ROW_H: int = 86 # 保留既有常數供相容參考（單位：px）
const KEEPER_ROW_COLLAPSED_H: int = 58 # 未勾選買賣時收合列高（單位：px，待定視覺微調）
const KEEPER_ROW_EXPANDED_H: int = 120 # 勾選買或賣／保本暫存時展開列高（含囤倉上限列，單位：px）
const KEEPER_ROW_SEP: int = 6
const KEEPER_COL_GOOD_W: float = 144.0
const KEEPER_COL_FLOW_W: float = 184.0
const KEEPER_COL_PRICE_W: float = 172.0
const KEEPER_FLOOR_STEP_TAELS: int = 1000
const KEEPER_CAP_STEP_UNITS: int = 50 # 保本囤倉上限快捷步進（單位：件，待定佔位）
const KEEPER_CAP_DEFAULT_UNITS: int = 200 # 保本囤倉上限快捷預設值（單位：件，呼應 economy_rules.json default_max_stock_cap）
const KEEPER_SEAL_SIZE_PX: int = 40 # 四字 2x2 保本暫存朱印邊長（單位：px，符合 UISealBadge 36~48）
const REMOTE_SEAL_SIZE_PX: int = 38 # 遠港未泊船朱印邊長（單位：px）
const KEEPER_SCROLL_GUTTER_PX: int = 16
const OV_ROW_H: int = 42
const OV_ROW_SEP: int = 3
const OV_VISIBLE_ROWS: int = 12
const OV_ACT_COL_RATIO: float = 0.88 # 總覽操作欄寬比（單位：比例，容納切換檢視／派船前往鈕）
const OV_ACT_BTN_W: int = 96 # 總覽操作銅牌最小寬度（單位：px）
const HOARD_SEAL_MIN_UNITS: int = 50 # 商棧存貨加蓋「囤貨」朱印之最低件數門檻（避免極少量存貨也被蓋章，單位：件，待定佔位）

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
var _keeper_only_relevant: bool = false
var _confirming_establish: bool = false
var _last_data: Dictionary = {}
var _last_keeper_data: Dictionary = {}
var _last_keeper_floor_synced: String = ""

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
var _est_remote_guide_box: VBoxContainer = null
var _btn_est_dispatch_fleet: Button = null

var _established_split: HBoxContainer = null
var _local_summary_lbl: Label = null
var _btn_filter_toggle: Button = null
var _local_rows_scroll: ScrollContainer = null
var _local_rows_vbox: VBoxContainer = null
var _local_empty_box: VBoxContainer = null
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

var _page_keeper: VBoxContainer = null
var _keeper_unestablished_box: CenterContainer = null
var _keeper_est_title_lbl: Label = null
var _keeper_est_desc_lbl: Label = null
var _btn_keeper_go_establish: Button = null
var _btn_keeper_dispatch_fleet: Button = null
var _keeper_content_frame: UIPaperGridFrame = null
var _keeper_summary_lbl: Label = null
var _btn_keeper_apply_defaults: Button = null
var _btn_keeper_filter_toggle: Button = null
var _keeper_scroll: ScrollContainer = null
var _keeper_rows_vbox: VBoxContainer = null
var _keeper_keys: Array = []
var _keeper_rows: Dictionary = {}
var _keeper_floor_input: LineEdit = null
var _btn_keeper_floor_minus: Button = null
var _btn_keeper_floor_plus: Button = null
var _btn_keeper_floor_apply: Button = null

var _page_overview: VBoxContainer = null
var _overview_summary_lbl: Label = null
var _overview_scroll: ScrollContainer = null
var _overview_rows_vbox: VBoxContainer = null
var _overview_inspect_buttons: Dictionary = {}
var _overview_dispatch_buttons: Dictionary = {}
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
	_plaque.setup(_assets, _tb, "本號商棧貨倉", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "WarehouseModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseWarehouseModal"
		_btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	# 三分頁青銅凸牌／胡桃木凹槽 ＋ 精簡商棧狀態條（零圓珠量表、零重複庫銀）
	var nav_row := HBoxContainer.new()
	nav_row.add_theme_constant_override("separation", 14)
	_root_vbox.add_child(nav_row)

	_tab_bar = UITabBar.new()
	_tab_bar.name = "WarehouseTabBar"
	_tab_bar.custom_minimum_size = Vector2(640.0, 38.0)
	_tab_bar.setup(_assets, _tb, [
		{"id": "local", "label": TAB_LABELS[0]},
		{"id": "keeper", "label": TAB_LABELS[1]},
		{"id": "overview", "label": TAB_LABELS[2]},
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

	var ports_card := _make_kpi_chip(nav_row, "已設分號", "0（共 18）", INK_BRONZE)
	_ports_count_lbl = ports_card["val"] as Label

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 0)
	_root_vbox.add_child(top_div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_child(body_stack)

	_build_page_local(body_stack)
	_build_page_keeper(body_stack)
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
	cvb.add_theme_constant_override("separation", 12)

	var est_vignette := TextureRect.new()
	est_vignette.name = "WarehouseUnestablishedVignette"
	est_vignette.texture = _assets.get_texture("UI_Empty_Vignette_DeedBox")
	est_vignette.custom_minimum_size = Vector2(144.0, 144.0)
	est_vignette.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	est_vignette.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	est_vignette.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	est_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	est_vignette.add_to_group("ui_decorative")
	cvb.add_child(est_vignette)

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

	_est_remote_guide_box = VBoxContainer.new()
	_est_remote_guide_box.name = "WarehouseRemoteDispatchGuide"
	_est_remote_guide_box.visible = false
	_est_remote_guide_box.add_theme_constant_override("separation", 12)
	cvb.add_child(_est_remote_guide_box)

	var rg_card := PanelContainer.new()
	rg_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(16, 12, CARD_BAMBOO_TINT))
	_est_remote_guide_box.add_child(rg_card)

	var rg_hb := HBoxContainer.new()
	rg_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	rg_hb.add_theme_constant_override("separation", 12)
	rg_card.add_child(rg_hb)

	var rg_seal := UISealBadge.new()
	rg_seal.name = "RemoteNoFleetSeal"
	rg_seal.setup(_assets, _tb, "未泊", REMOTE_SEAL_SIZE_PX)
	rg_hb.add_child(rg_seal)

	var rg_txt_vb := VBoxContainer.new()
	rg_txt_vb.add_theme_constant_override("separation", 3)
	rg_hb.add_child(rg_txt_vb)

	var rg_title := Label.new()
	rg_title.name = "WarehouseRemoteGuideLabel"
	rg_title.text = "需派船停泊該港方可開立分棧"
	rg_title.add_theme_font_override("font", _tb.bold_font())
	rg_title.add_theme_font_size_override("font_size", 15)
	rg_title.add_theme_color_override("font_color", INK_LOSS)
	rg_txt_vb.add_child(rg_title)

	var rg_sub := Label.new()
	rg_sub.text = "本港無駐泊船隊，無法遠距設棧，可先調派靠港"
	rg_sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rg_sub.add_theme_font_size_override("font_size", 12)
	rg_sub.add_theme_color_override("font_color", INK_SUB)
	rg_txt_vb.add_child(rg_sub)

	var rg_btn_center := CenterContainer.new()
	_est_remote_guide_box.add_child(rg_btn_center)

	_btn_est_dispatch_fleet = Button.new()
	_btn_est_dispatch_fleet.name = "BtnDispatchFleetToPort"
	_btn_est_dispatch_fleet.text = "派船前往"
	_btn_est_dispatch_fleet.custom_minimum_size = Vector2(200.0, 42.0)
	_btn_est_dispatch_fleet.add_theme_font_size_override("font_size", 15)
	_btn_est_dispatch_fleet.tooltip_text = "調派我方船隊前往本港停泊，靠港後即可開立分棧"
	_tb.style_primary_button(_btn_est_dispatch_fleet, [16, 6], "regular")
	UIMotion.attach_button_feedback(_btn_est_dispatch_fleet)
	_btn_est_dispatch_fleet.pressed.connect(_on_dispatch_fleet_pressed.bind(""))
	rg_btn_center.add_child(_btn_est_dispatch_fleet)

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
	_btn_filter_toggle.text = "只看有貨或工坊"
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

	var local_rows_host := VBoxContainer.new()
	local_rows_host.name = "WarehouseGoodsHost"
	local_rows_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	local_rows_host.add_theme_constant_override("separation", 6)
	_tb.wrap_scroll_content(_local_rows_scroll, local_rows_host, 14)

	_local_empty_box = VBoxContainer.new()
	_local_empty_box.name = "WarehouseGoodsEmptyBox"
	_local_empty_box.visible = false
	_local_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_local_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_local_empty_box.add_theme_constant_override("separation", 8)
	local_rows_host.add_child(_local_empty_box)

	var local_empty_tex := TextureRect.new()
	local_empty_tex.name = "WarehouseGoodsEmptyVignette"
	local_empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_CargoDeck")
	local_empty_tex.custom_minimum_size = Vector2(148.0, 148.0)
	local_empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	local_empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	local_empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	local_empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	local_empty_tex.add_to_group("ui_decorative")
	_local_empty_box.add_child(local_empty_tex)

	var local_empty_lbl := Label.new()
	local_empty_lbl.name = "WarehouseGoodsEmptyLabel"
	local_empty_lbl.text = "本港商棧目前尚無存貨，亦無運轉中之自有工坊日流"
	local_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	local_empty_lbl.add_theme_font_size_override("font_size", 14)
	local_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_local_empty_box.add_child(local_empty_lbl)

	_local_rows_vbox = VBoxContainer.new()
	_local_rows_vbox.name = "WarehouseGoodsVBox"
	_local_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_local_rows_vbox.add_theme_constant_override("separation", GOOD_ROW_SEP)
	local_rows_host.add_child(_local_rows_vbox)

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
	_fleet_cargo_bar.setup(_assets, _tb, UIPhysicalBar.MODE_CARGO, 0, "0 格", "停泊船隊貨艙載量", 18, true, 76)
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


func _make_fixed_hdr_lbl(txt: String, min_w: float, align: int) -> Label:
	var l := Label.new()
	l.text = txt
	l.custom_minimum_size = Vector2(min_w, 0.0)
	l.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	l.horizontal_alignment = align
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override("font", _tb.bold_font())
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", INK_DARK)
	return l


func _build_page_keeper(parent: Control) -> void:
	_page_keeper = VBoxContainer.new()
	_page_keeper.name = "PageWarehouseKeeper"
	_page_keeper.visible = false
	_page_keeper.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_keeper.add_theme_constant_override("separation", 8)
	parent.add_child(_page_keeper)

	# 態 A：本港尚未設棧（與分頁一同風格宣紙引導卡）
	_keeper_unestablished_box = CenterContainer.new()
	_keeper_unestablished_box.name = "KeeperUnestablishedBox"
	_keeper_unestablished_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_keeper.add_child(_keeper_unestablished_box)

	var est_grid := UIPaperGridFrame.new()
	est_grid.setup(_assets, _tb)
	est_grid.custom_minimum_size = Vector2(880.0, 360.0)
	_keeper_unestablished_box.add_child(est_grid)

	var evb: VBoxContainer = est_grid.body_container()
	evb.alignment = BoxContainer.ALIGNMENT_CENTER
	evb.add_theme_constant_override("separation", 14)

	_keeper_est_title_lbl = Label.new()
	_keeper_est_title_lbl.text = "本港尚未開設分號"
	_keeper_est_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_keeper_est_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_keeper_est_title_lbl.add_theme_font_size_override("font_size", 22)
	_keeper_est_title_lbl.add_theme_color_override("font_color", INK_DARK)
	evb.add_child(_keeper_est_title_lbl)

	_keeper_est_desc_lbl = Label.new()
	_keeper_est_desc_lbl.name = "KeeperUnestablishedDescLabel"
	_keeper_est_desc_lbl.text = "須先開設本港分棧，方可委派掌櫃自動補料出貨"
	_keeper_est_desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_keeper_est_desc_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_keeper_est_desc_lbl.add_theme_font_size_override("font_size", 14)
	_keeper_est_desc_lbl.add_theme_color_override("font_color", INK_SUB)
	evb.add_child(_keeper_est_desc_lbl)

	var go_center := CenterContainer.new()
	evb.add_child(go_center)

	var go_hb := HBoxContainer.new()
	go_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	go_hb.add_theme_constant_override("separation", 12)
	go_center.add_child(go_hb)

	_btn_keeper_go_establish = Button.new()
	_btn_keeper_go_establish.name = "BtnKeeperGoEstablish"
	_btn_keeper_go_establish.text = "前往開設分號"
	_btn_keeper_go_establish.custom_minimum_size = Vector2(200.0, 40.0)
	_btn_keeper_go_establish.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_keeper_go_establish, [16, 6], "regular")
	UIMotion.attach_button_feedback(_btn_keeper_go_establish)
	_btn_keeper_go_establish.pressed.connect(func() -> void: set_active_tab(TAB_LOCAL))
	go_hb.add_child(_btn_keeper_go_establish)

	_btn_keeper_dispatch_fleet = Button.new()
	_btn_keeper_dispatch_fleet.name = "BtnKeeperDispatchFleet"
	_btn_keeper_dispatch_fleet.text = "派船前往"
	_btn_keeper_dispatch_fleet.visible = false
	_btn_keeper_dispatch_fleet.custom_minimum_size = Vector2(200.0, 40.0)
	_btn_keeper_dispatch_fleet.add_theme_font_size_override("font_size", 14)
	_btn_keeper_dispatch_fleet.tooltip_text = "調派我方船隊前往本港停泊，靠港後即可開立分棧"
	_tb.style_primary_button(_btn_keeper_dispatch_fleet, [16, 6], "regular")
	UIMotion.attach_button_feedback(_btn_keeper_dispatch_fleet)
	_btn_keeper_dispatch_fleet.pressed.connect(_on_dispatch_fleet_pressed.bind(""))
	go_hb.add_child(_btn_keeper_dispatch_fleet)

	# 態 B：已設棧掌櫃託管總表
	_keeper_content_frame = UIPaperGridFrame.new()
	_keeper_content_frame.setup(_assets, _tb)
	_keeper_content_frame.name = "WarehouseKeeperPaperGrid"
	_keeper_content_frame.visible = false
	_keeper_content_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_keeper_content_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_keeper.add_child(_keeper_content_frame)

	var kvb: VBoxContainer = _keeper_content_frame.body_container()
	kvb.add_theme_constant_override("separation", 6)

	# 頂部工具列：摘要 ＋ 一鍵套用工坊預設託管 ＋ 僅顯示相關／全部切換
	var toolbar := HBoxContainer.new()
	toolbar.name = "KeeperToolbar"
	toolbar.add_theme_constant_override("separation", 10)
	kvb.add_child(toolbar)

	_keeper_summary_lbl = Label.new()
	_keeper_summary_lbl.name = "KeeperSummaryLabel"
	_keeper_summary_lbl.text = "本港在職工坊 0 座　工地與船單缺料 0 項"
	_keeper_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_keeper_summary_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_keeper_summary_lbl.add_theme_font_size_override("font_size", 14)
	_keeper_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_keeper_summary_lbl)
	toolbar.add_child(_keeper_summary_lbl)

	_btn_keeper_apply_defaults = Button.new()
	_btn_keeper_apply_defaults.name = "BtnKeeperApplyDefaults"
	_btn_keeper_apply_defaults.text = "一鍵套用工坊預設託管"
	_btn_keeper_apply_defaults.custom_minimum_size = Vector2(204.0, 34.0)
	_btn_keeper_apply_defaults.add_theme_font_size_override("font_size", 14)
	_btn_keeper_apply_defaults.tooltip_text = "依本港在職工坊日耗與缺料狀況，自動填入建議之買料與出貨託管規則"
	_tb.style_compact_primary_button(_btn_keeper_apply_defaults, [12, 4])
	UIMotion.attach_button_feedback(_btn_keeper_apply_defaults)
	_btn_keeper_apply_defaults.pressed.connect(_on_keeper_apply_defaults_pressed)
	toolbar.add_child(_btn_keeper_apply_defaults)

	_btn_keeper_filter_toggle = Button.new()
	_btn_keeper_filter_toggle.name = "BtnKeeperFilterToggle"
	_btn_keeper_filter_toggle.text = "僅顯示相關貨品"
	_btn_keeper_filter_toggle.custom_minimum_size = Vector2(154.0, 34.0)
	_btn_keeper_filter_toggle.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_keeper_filter_toggle, [12, 4])
	UIMotion.attach_button_feedback(_btn_keeper_filter_toggle)
	_btn_keeper_filter_toggle.pressed.connect(_on_keeper_filter_toggle_pressed)
	toolbar.add_child(_btn_keeper_filter_toggle)

	var kh_div_t := UIInkDivider.new()
	kh_div_t.setup(_assets, 8, 0)
	kvb.add_child(kh_div_t)

	# 表頭列（與列卡片內邊距 8px ＋ 捲軸安全軌道 16px 對齊）
	var hdr_pad := MarginContainer.new()
	hdr_pad.add_theme_constant_override("margin_left", 8)
	hdr_pad.add_theme_constant_override("margin_right", 8 + KEEPER_SCROLL_GUTTER_PX)
	hdr_pad.add_theme_constant_override("margin_top", 0)
	hdr_pad.add_theme_constant_override("margin_bottom", 0)
	kvb.add_child(hdr_pad)

	var khb := HBoxContainer.new()
	khb.add_theme_constant_override("separation", 12)
	hdr_pad.add_child(khb)
	khb.add_child(_make_fixed_hdr_lbl("貨品", KEEPER_COL_GOOD_W, HORIZONTAL_ALIGNMENT_LEFT))
	khb.add_child(_make_fixed_hdr_lbl("庫存與工坊日流", KEEPER_COL_FLOW_W, HORIZONTAL_ALIGNMENT_LEFT))
	khb.add_child(_make_fixed_hdr_lbl("市價與保本", KEEPER_COL_PRICE_W, HORIZONTAL_ALIGNMENT_LEFT))
	khb.add_child(_make_hdr_lbl("自動買入（補料）", 1.0, HORIZONTAL_ALIGNMENT_LEFT))
	var hdr_sell: Label = _make_hdr_lbl("本棧鎖倉底線與賣出", 1.0, HORIZONTAL_ALIGNMENT_LEFT)
	hdr_sell.tooltip_text = "存量低於此線時，僅供本港自家工坊與工地領用，掌櫃不外賣，自動航線船隊亦不提走"
	khb.add_child(hdr_sell)

	var kh_div_b := UIInkDivider.new()
	kh_div_b.setup(_assets, 8, 0)
	kvb.add_child(kh_div_b)

	_keeper_scroll = ScrollContainer.new()
	_keeper_scroll.name = "WarehouseKeeperScroll"
	_keeper_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_keeper_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_keeper_scroll.custom_minimum_size = Vector2(0.0, float(7 * (KEEPER_ROW_COLLAPSED_H + KEEPER_ROW_SEP) - KEEPER_ROW_SEP))
	_keeper_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	kvb.add_child(_keeper_scroll)

	_keeper_rows_vbox = VBoxContainer.new()
	_keeper_rows_vbox.name = "WarehouseKeeperVBox"
	_keeper_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_keeper_rows_vbox.add_theme_constant_override("separation", KEEPER_ROW_SEP)
	_tb.wrap_scroll_content(_keeper_scroll, _keeper_rows_vbox, KEEPER_SCROLL_GUTTER_PX)

	var kf_div := UIInkDivider.new()
	kf_div.setup(_assets, 8, 0)
	kvb.add_child(kf_div)

	# 底部全局護欄列
	var floor_card := PanelContainer.new()
	floor_card.name = "KeeperCashFloorBar"
	floor_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	kvb.add_child(floor_card)

	var fhb := HBoxContainer.new()
	fhb.add_theme_constant_override("separation", 10)
	floor_card.add_child(fhb)

	var floor_cap := Label.new()
	floor_cap.text = "商號全局庫銀保護底線"
	floor_cap.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	floor_cap.add_theme_font_override("font", _tb.bold_font())
	floor_cap.add_theme_font_size_override("font_size", 14)
	floor_cap.add_theme_color_override("font_color", INK_DARK)
	fhb.add_child(floor_cap)

	_keeper_floor_input = LineEdit.new()
	_keeper_floor_input.name = "KeeperCashFloorInput"
	_keeper_floor_input.custom_minimum_size = Vector2(132.0, 34.0)
	_keeper_floor_input.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_keeper_floor_input.placeholder_text = "例如 5000"
	_keeper_floor_input.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_keeper_floor_input)
	_keeper_floor_input.text_submitted.connect(_on_keeper_floor_submitted)
	fhb.add_child(_keeper_floor_input)

	var unit_lbl := Label.new()
	unit_lbl.text = "兩"
	unit_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	unit_lbl.add_theme_font_size_override("font_size", 14)
	unit_lbl.add_theme_color_override("font_color", INK_DARK)
	fhb.add_child(unit_lbl)

	_btn_keeper_floor_minus = Button.new()
	_btn_keeper_floor_minus.name = "BtnKeeperFloorMinus"
	_btn_keeper_floor_minus.text = "-1,000"
	_btn_keeper_floor_minus.custom_minimum_size = Vector2(84.0, 34.0)
	_btn_keeper_floor_minus.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_keeper_floor_minus, [10, 4])
	UIMotion.attach_button_feedback(_btn_keeper_floor_minus)
	_btn_keeper_floor_minus.pressed.connect(func() -> void: _step_keeper_cash_floor(-KEEPER_FLOOR_STEP_TAELS))
	fhb.add_child(_btn_keeper_floor_minus)

	_btn_keeper_floor_plus = Button.new()
	_btn_keeper_floor_plus.name = "BtnKeeperFloorPlus"
	_btn_keeper_floor_plus.text = "+1,000"
	_btn_keeper_floor_plus.custom_minimum_size = Vector2(84.0, 34.0)
	_btn_keeper_floor_plus.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_keeper_floor_plus, [10, 4])
	UIMotion.attach_button_feedback(_btn_keeper_floor_plus)
	_btn_keeper_floor_plus.pressed.connect(func() -> void: _step_keeper_cash_floor(KEEPER_FLOOR_STEP_TAELS))
	fhb.add_child(_btn_keeper_floor_plus)

	_btn_keeper_floor_apply = Button.new()
	_btn_keeper_floor_apply.name = "BtnKeeperFloorApply"
	_btn_keeper_floor_apply.text = "套用"
	_btn_keeper_floor_apply.custom_minimum_size = Vector2(80.0, 34.0)
	_btn_keeper_floor_apply.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_btn_keeper_floor_apply, [12, 4])
	UIMotion.attach_button_feedback(_btn_keeper_floor_apply)
	_btn_keeper_floor_apply.pressed.connect(func() -> void: _commit_keeper_cash_floor(_keeper_floor_input.text))
	fhb.add_child(_btn_keeper_floor_apply)

	var floor_hint := Label.new()
	floor_hint.text = "所有分號共用・低於底線時暫停一切自動買料，自動賣貨不受影響"
	floor_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	floor_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	floor_hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	floor_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	floor_hint.add_theme_font_size_override("font_size", 12)
	floor_hint.add_theme_color_override("font_color", INK_SUB)
	fhb.add_child(floor_hint)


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
	ov_vb.add_theme_constant_override("separation", 8)

	_overview_summary_lbl = Label.new()
	_overview_summary_lbl.text = "已設分號 0 港（共 18 港）"
	_overview_summary_lbl.add_theme_font_size_override("font_size", 14)
	_overview_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_overview_summary_lbl)
	ov_vb.add_child(_overview_summary_lbl)

	var ov_div_t := UIInkDivider.new()
	ov_div_t.setup(_assets, 8, 2)
	ov_vb.add_child(ov_div_t)

	var ohb := HBoxContainer.new()
	ohb.add_theme_constant_override("separation", 10)
	ov_vb.add_child(ohb)
	ohb.add_child(_make_hdr_lbl("港口", 0.92, HORIZONTAL_ALIGNMENT_LEFT))
	ohb.add_child(_make_hdr_lbl("分號狀態", 0.72, HORIZONTAL_ALIGNMENT_CENTER))
	ohb.add_child(_make_hdr_lbl("掌櫃託管", 0.70, HORIZONTAL_ALIGNMENT_CENTER))
	ohb.add_child(_make_hdr_lbl("庫存總件數", 0.84, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("商棧會計估值", 1.10, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("本號住宅（已成 在建）", 1.00, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("本號工坊（已成 在建）", 1.00, HORIZONTAL_ALIGNMENT_RIGHT))
	ohb.add_child(_make_hdr_lbl("操作", OV_ACT_COL_RATIO, HORIZONTAL_ALIGNMENT_CENTER))

	var ov_div_b := UIInkDivider.new()
	ov_div_b.setup(_assets, 8, 2)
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


func _make_row_style(row_idx: int, is_selected: bool) -> StyleBox:
	if is_selected:
		return _tb.make_ledger_row_style(row_idx, true, 8, 4)
	if (row_idx % 2) == 1:
		return _tb.make_recessed_card_stylebox(8, 4, Color(0.90, 0.85, 0.76, 0.48))
	return _tb.make_recessed_card_stylebox(8, 4, Color(0.93, 0.89, 0.81, 0.30))


func open_modal(city_id: String, fleet_id: String = "", tab_idx: int = -1) -> void:
	_city_id = city_id
	_selected_fleet_id = fleet_id
	_confirming_establish = false
	if tab_idx >= TAB_LOCAL and tab_idx <= TAB_OVERVIEW:
		_active_tab = tab_idx
	else:
		_active_tab = TAB_LOCAL
	_set_status("", true)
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


func _on_dispatch_fleet_pressed(port_id: String = "") -> void:
	var target_pid: String = port_id if not port_id.is_empty() else _city_id
	if target_pid.is_empty():
		return
	AudioSvc.play_sfx_static("SFX_UI_ClickWood")
	dispatch_fleet_to_port_requested.emit(target_pid)


func execute_establish_warehouse() -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "尚未開啟"}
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
		return {"ok": false, "error": "尚未開啟"}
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
	_set_status("", true)
	refresh()


func _set_status(msg: String, ok_tone: bool) -> void:
	if _status_lbl == null:
		return
	var cleaned: String = _sanitize_copy(msg)
	_status_lbl.text = cleaned
	_status_lbl.visible = not cleaned.is_empty()
	_status_lbl.add_theme_color_override("font_color", INK_PROFIT if ok_tone else INK_LOSS)


func _sanitize_copy(raw: String) -> String:
	return raw.replace(" ｜ ", "　").replace("｜", "　").replace(" | ", "　").replace("|", "　").replace(" ／ ", "、").replace("／", "、").replace(" / ", "、").replace(" · ", "　").replace("• ", "").replace("•", "").replace("就緒", "完備").replace("缺貨", "緊俏")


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
	_plaque.set_title("%s本號商棧貨倉" % city_zh, "")
	_status_badge_lbl.text = String(d.get("status_label", "尚未設棧"))
	_status_badge_lbl.add_theme_color_override("font_color", INK_PROFIT if has_wh else INK_SUB)

	var est_cnt: int = int(d.get("established_count", 0))
	var tot_ports: int = maxi(1, int(d.get("total_ports", 18)))
	_ports_count_lbl.text = "%d（共 %d）" % [est_cnt, tot_ports]

	_tab_bar.set_active_index(_active_tab, false)
	_page_local.visible = (_active_tab == TAB_LOCAL)
	_page_keeper.visible = (_active_tab == TAB_KEEPER)
	_page_overview.visible = (_active_tab == TAB_OVERVIEW)
	if _active_tab == TAB_LOCAL:
		_render_local_page()
	elif _active_tab == TAB_KEEPER:
		_render_keeper_page()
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
		var has_docked: bool = bool(d.get("has_docked_fleet", false))
		var can_est: bool = bool(d.get("can_establish", false))
		var est_reason: String = String(d.get("establish_reason", "無法開立商棧"))
		if not has_docked:
			_est_remote_guide_box.visible = true
			_btn_establish.visible = false
			_est_confirm_row.visible = false
			_set_status("", true)
		else:
			_est_remote_guide_box.visible = false
			_btn_establish.disabled = not can_est
			_btn_establish.tooltip_text = "" if can_est else est_reason
			_btn_establish.visible = not _confirming_establish
			_est_confirm_row.visible = can_est and _confirming_establish
			_btn_confirm_est.disabled = not can_est
			if not can_est:
				_set_status(est_reason, false)
			elif _status_lbl != null and (_status_lbl.text.begins_with("須於「") or _status_lbl.text.begins_with("須派本號")):
				_set_status("", true)
		return
	if _status_lbl != null and (_status_lbl.text.begins_with("須於「") or _status_lbl.text.begins_with("須派本號")):
		_set_status("", true)

	_local_summary_lbl.text = "總件 %s　成本 %s　估值 %s" % [
		String(d.get("local_total_qty_text", "0 件")),
		String(d.get("local_total_book_text", "0.00 兩")),
		String(d.get("local_total_acct_text", "0.00 兩")),
	]
	_btn_filter_toggle.text = "顯示全部 20 貨" if _filter_relevant_only else "只看有貨或工坊"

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
		if _local_empty_box != null:
			_local_empty_box.visible = true
		_local_rows_vbox.visible = false
		if not _local_good_keys.is_empty():
			_clear_children(_local_rows_vbox)
			_local_good_rows.clear()
			_local_good_keys = []
	else:
		if _local_empty_box != null:
			_local_empty_box.visible = false
		_local_rows_vbox.visible = true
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
			elif int(vr2.get("qty_units", 0)) >= HOARD_SEAL_MIN_UNITS:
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
		_fleet_cargo_bar.set_value(0, "0 格", "本港無停泊我方船隊")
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
		var fl_info_txt: String = "%s　剩餘艙位 %d 格" % [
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
		var u_tip: String = "自船艙卸入商棧（可卸上限 %d 件）" % max_unload_u if not u_dis else "暫無法卸貨（請確認船隊持貨）"
		bl.set_coin_disabled(l_dis, l_tip)
		bu.set_coin_disabled(u_dis, u_tip)

	if _load_space_lbl != null:
		if selected_row.is_empty():
			_load_space_lbl.text = ""
		elif can_fl and max_load_u > 0:
			_load_space_lbl.text = "可裝載 %d 件" % max_load_u
		else:
			_load_space_lbl.text = ""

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


func _format_int_commas(v: int) -> String:
	var neg: bool = (v < 0)
	var s: String = str(absi(v))
	var out: String = ""
	var cnt: int = 0
	for i in range(s.length() - 1, -1, -1):
		if cnt > 0 and (cnt % 3) == 0:
			out = "," + out
		out = s.substr(i, 1) + out
		cnt += 1
	return ("-" + out) if neg else out


func _strip_tael_unit(raw: String) -> String:
	var t: String = raw.strip_edges()
	t = t.replace("兩", "").strip_edges()
	return t


func _ensure_tael_unit(raw: String) -> String:
	var bare: String = _strip_tael_unit(raw)
	if bare.is_empty():
		return "0.00 兩"
	return "%s 兩" % bare


func _clean_numeric_text(raw: String) -> String:
	return raw.strip_edges().replace(",", "").replace("兩", "").replace("件", "").strip_edges()


func _parse_non_neg_int_text(raw: String) -> int:
	var cleaned: String = _clean_numeric_text(raw)
	if cleaned.is_empty():
		return -1
	var dot_idx: int = cleaned.find(".")
	if dot_idx >= 0:
		cleaned = cleaned.substr(0, dot_idx)
	if cleaned.is_empty() or not cleaned.is_valid_int():
		return -1
	return maxi(0, cleaned.to_int())


func _make_keeper_row_style(row_idx: int, is_hold: bool) -> StyleBox:
	if is_hold:
		return _tb.make_parchment_inner_style(8, 6, true)
	if (row_idx % 2) == 1:
		return _tb.make_recessed_card_stylebox(8, 6, Color(0.90, 0.85, 0.76, 0.48))
	return _tb.make_recessed_card_stylebox(8, 6, Color(0.93, 0.89, 0.81, 0.30))


func _apply_keeper_opt_style(opt: OptionButton) -> void:
	if opt == null:
		return
	opt.add_theme_color_override("font_disabled_color", Color(0.32, 0.25, 0.18, 0.92))


func _apply_keeper_line_edit_state(le: LineEdit, rule_enabled: bool, is_custom: bool) -> void:
	if le == null:
		return
	var can_edit: bool = rule_enabled and is_custom
	le.editable = can_edit
	le.focus_mode = Control.FOCUS_ALL if can_edit else Control.FOCUS_NONE
	le.modulate = Color(1.0, 1.0, 1.0, 1.0) if can_edit else Color(0.95, 0.92, 0.85, 0.78)
	if can_edit:
		le.remove_theme_color_override("font_uneditable_color")
	else:
		le.add_theme_color_override("font_uneditable_color", Color(0.32, 0.25, 0.18, 0.95))


func _on_keeper_filter_toggle_pressed() -> void:
	_keeper_only_relevant = not _keeper_only_relevant
	if visible and _active_tab == TAB_KEEPER:
		_render_keeper_page()


func _on_keeper_apply_defaults_pressed() -> void:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	if not _session.has_method("apply_warehouse_keeper_workshop_defaults"):
		_set_status("掌櫃託管功能尚未載入", false)
		return
	var res: Dictionary = _session.apply_warehouse_keeper_workshop_defaults(_city_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已依本港工坊預設更新託管規則"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_status(String(res.get("message", res.get("error", "套用預設託管失敗"))), false)


func _on_keeper_floor_submitted(raw_txt: String) -> void:
	_commit_keeper_cash_floor(raw_txt)


func _step_keeper_cash_floor(delta_taels: int) -> void:
	if _keeper_floor_input == null:
		return
	var cur_i: int = _parse_non_neg_int_text(_keeper_floor_input.text)
	if cur_i < 0:
		cur_i = _parse_non_neg_int_text(String(_last_keeper_data.get("cash_reserve_floor_text", "0")))
	if cur_i < 0:
		cur_i = 0
	var next_i: int = maxi(0, cur_i + delta_taels)
	var next_s: String = str(next_i)
	_keeper_floor_input.text = _format_int_commas(next_i)
	_commit_keeper_cash_floor(next_s)


func _commit_keeper_cash_floor(raw_txt: String) -> void:
	if _session == null or not _session.is_ready():
		return
	if not _session.has_method("set_warehouse_keeper_cash_floor"):
		_set_status("庫銀底線設定功能尚未載入", false)
		return
	var cleaned: String = _clean_numeric_text(raw_txt)
	if cleaned.is_empty():
		cleaned = "0"
	var res: Dictionary = _session.set_warehouse_keeper_cash_floor(cleaned)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_UI_ClickWood")
		var msg: String = String(res.get("message", "已更新商號全局庫銀保護底線"))
		_set_status(msg, true)
		_last_keeper_floor_synced = cleaned
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_status(String(res.get("message", res.get("error", "庫銀底線數值格式有誤"))), false)


func _push_keeper_rule(gid: String, patch: Dictionary) -> void:
	if _session == null or not _session.is_ready() or _city_id.is_empty() or gid.is_empty():
		return
	if not _session.has_method("set_warehouse_keeper_rule"):
		_set_status("掌櫃託管規則功能尚未載入", false)
		return
	var res: Dictionary = _session.set_warehouse_keeper_rule(_city_id, gid, patch)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_UI_ClickWood")
		var msg: String = String(res.get("message", ""))
		if not msg.is_empty():
			_set_status(msg, true)
		_render_keeper_page()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_status(String(res.get("message", res.get("error", "更新託管規則失敗"))), false)
		_render_keeper_page()


func _on_keeper_buy_toggled(pressed: bool, gid: String) -> void:
	if not _keeper_rows.has(gid):
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	_push_keeper_rule(gid, {"buy_enabled": pressed})


func _on_keeper_sell_toggled(pressed: bool, gid: String) -> void:
	if not _keeper_rows.has(gid):
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	_push_keeper_rule(gid, {"sell_enabled": pressed})


func _on_keeper_buy_qty_mode_selected(idx: int, gid: String) -> void:
	if not _keeper_rows.has(gid) or idx < 0:
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	var opt: OptionButton = row_d["buy_qty_opt"] as OptionButton
	var mode: String = String(opt.get_item_metadata(idx))
	if mode.is_empty():
		return
	var patch: Dictionary = {"buy_qty_mode": mode}
	if mode == "custom":
		var le: LineEdit = row_d["buy_qty_le"] as LineEdit
		var v: int = _parse_non_neg_int_text(le.text)
		if v < 0:
			v = maxi(0, int(row_d.get("auto_buy_u", 0)))
		patch["buy_custom_target_units"] = v
	_push_keeper_rule(gid, patch)


func _on_keeper_buy_price_mode_selected(idx: int, gid: String) -> void:
	if not _keeper_rows.has(gid) or idx < 0:
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	var opt: OptionButton = row_d["buy_pr_opt"] as OptionButton
	var mode: String = String(opt.get_item_metadata(idx))
	if mode.is_empty():
		return
	var patch: Dictionary = {"buy_price_mode": mode}
	if mode == "custom":
		var le: LineEdit = row_d["buy_pr_le"] as LineEdit
		var txt: String = _clean_numeric_text(le.text)
		if txt.is_empty():
			txt = _clean_numeric_text(String(row_d.get("auto_buy_p", "0.00")))
		patch["buy_custom_max_price_text"] = txt
	_push_keeper_rule(gid, patch)


func _on_keeper_sell_keep_mode_selected(idx: int, gid: String) -> void:
	if not _keeper_rows.has(gid) or idx < 0:
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	var opt: OptionButton = row_d["sell_keep_opt"] as OptionButton
	var mode: String = String(opt.get_item_metadata(idx))
	if mode.is_empty():
		return
	var patch: Dictionary = {"sell_keep_mode": mode}
	if mode == "custom":
		var le: LineEdit = row_d["sell_keep_le"] as LineEdit
		var v: int = _parse_non_neg_int_text(le.text)
		if v < 0:
			v = maxi(0, int(row_d.get("auto_keep_u", 0)))
		patch["sell_custom_keep_units"] = v
	_push_keeper_rule(gid, patch)


func _on_keeper_sell_price_mode_selected(idx: int, gid: String) -> void:
	if not _keeper_rows.has(gid) or idx < 0:
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	var opt: OptionButton = row_d["sell_pr_opt"] as OptionButton
	var mode: String = String(opt.get_item_metadata(idx))
	if mode.is_empty():
		return
	var patch: Dictionary = {"sell_price_mode": mode}
	if mode == "custom":
		var le: LineEdit = row_d["sell_pr_le"] as LineEdit
		var txt: String = _clean_numeric_text(le.text)
		if txt.is_empty():
			txt = _clean_numeric_text(String(row_d.get("auto_sell_p", "0.00")))
		patch["sell_custom_min_price_text"] = txt
	_push_keeper_rule(gid, patch)


func _commit_keeper_int_field(gid: String, le_key: String, mode_val: String, last_key: String, patch_key: String) -> void:
	if not _keeper_rows.has(gid):
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	if String(row_d.get(mode_val, "auto")) != "custom":
		return
	var le: LineEdit = row_d[le_key] as LineEdit
	if le == null or not le.editable:
		return
	var cleaned: String = _clean_numeric_text(le.text)
	if cleaned == String(row_d.get(last_key, "")):
		return
	var parsed: int = _parse_non_neg_int_text(cleaned)
	if parsed < 0:
		_set_status("件數須為非負整數", false)
		return
	row_d[last_key] = str(parsed)
	_push_keeper_rule(gid, {patch_key: parsed})


func _commit_keeper_price_field(gid: String, le_key: String, mode_val: String, last_key: String, patch_key: String) -> void:
	if not _keeper_rows.has(gid):
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	if String(row_d.get(mode_val, "auto")) != "custom":
		return
	var le: LineEdit = row_d[le_key] as LineEdit
	if le == null or not le.editable:
		return
	var cleaned: String = _clean_numeric_text(le.text)
	if cleaned == String(row_d.get(last_key, "")):
		return
	if cleaned.is_empty():
		_set_status("單價不可為空", false)
		return
	row_d[last_key] = cleaned
	_push_keeper_rule(gid, {patch_key: cleaned})


func _set_keeper_max_stock_cap(gid: String, cap_units: int) -> void:
	if _session == null or not _session.is_ready() or _city_id.is_empty() or gid.is_empty():
		return
	var valid_cap: int = maxi(0, cap_units)
	if _keeper_rows.has(gid):
		(_keeper_rows[gid] as Dictionary)["last_cap_txt"] = str(valid_cap)
	_push_keeper_rule(gid, {"max_stock_cap": valid_cap})


func _step_keeper_max_stock_cap(gid: String, delta_units: int) -> void:
	if not _keeper_rows.has(gid):
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	var cur_cap: int = int(row_d.get("max_stock_cap", 0))
	var next_cap: int = maxi(0, cur_cap + delta_units)
	_set_keeper_max_stock_cap(gid, next_cap)


func _commit_keeper_max_stock_cap(gid: String, raw_txt: String) -> void:
	if not _keeper_rows.has(gid):
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	var cleaned: String = _clean_numeric_text(raw_txt)
	if cleaned == String(row_d.get("last_cap_txt", "")):
		return
	if cleaned.is_empty():
		cleaned = "0"
	var parsed: int = _parse_non_neg_int_text(cleaned)
	if parsed < 0:
		_set_status("保本囤倉上限須為非負整數（0 代表不限）", false)
		return
	_set_keeper_max_stock_cap(gid, parsed)


func _on_keeper_cap_preset_pressed(gid: String) -> void:
	if not _keeper_rows.has(gid):
		return
	var row_d: Dictionary = _keeper_rows[gid]
	if bool(row_d.get("syncing", false)):
		return
	var cur_cap: int = int(row_d.get("max_stock_cap", 0))
	var next_cap: int = 0 if cur_cap > 0 else KEEPER_CAP_DEFAULT_UNITS
	_set_keeper_max_stock_cap(gid, next_cap)


func _create_keeper_row(row_idx: int, gid: String) -> Dictionary:
	var rp := PanelContainer.new()
	rp.name = "WhKeeperRow_%s" % gid
	rp.custom_minimum_size = Vector2(0.0, float(KEEPER_ROW_COLLAPSED_H))
	rp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rp.add_theme_stylebox_override("panel", _make_keeper_row_style(row_idx, false))
	_keeper_rows_vbox.add_child(rp)

	var outer_vb := VBoxContainer.new()
	outer_vb.add_theme_constant_override("separation", 6)
	rp.add_child(outer_vb)

	var main_hb := HBoxContainer.new()
	main_hb.add_theme_constant_override("separation", 12)
	outer_vb.add_child(main_hb)

	# 欄一：貨品（圖示 ＋ 貨名 ＋ 保本暫存朱印／已自訂文字）
	var c1 := VBoxContainer.new()
	c1.custom_minimum_size = Vector2(KEEPER_COL_GOOD_W, 0.0)
	c1.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	c1.alignment = BoxContainer.ALIGNMENT_CENTER
	c1.add_theme_constant_override("separation", 4)
	main_hb.add_child(c1)

	var c1_top := HBoxContainer.new()
	c1_top.add_theme_constant_override("separation", 6)
	c1.add_child(c1_top)

	var islot := PanelContainer.new()
	islot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(2, 2, CARD_BAMBOO_TINT))
	islot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	c1_top.add_child(islot)

	var ico := TextureRect.new()
	ico.texture = _assets.get_good_texture(gid)
	ico.custom_minimum_size = Vector2(KEEPER_ICON_PX, KEEPER_ICON_PX)
	ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ico.add_to_group("ui_decorative")
	islot.add_child(ico)

	var name_lbl := Label.new()
	name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	name_lbl.add_theme_font_override("font", _tb.bold_font())
	name_lbl.add_theme_font_size_override("font_size", 15)
	name_lbl.add_theme_color_override("font_color", INK_DARK)
	c1_top.add_child(name_lbl)

	var c1_bot := HBoxContainer.new()
	c1_bot.visible = false
	c1_bot.add_theme_constant_override("separation", 6)
	c1.add_child(c1_bot)

	var hold_badge := UISealBadge.new()
	hold_badge.setup(_assets, _tb, "保本暫存", KEEPER_SEAL_SIZE_PX)
	hold_badge.name = "KeeperHoldBadge_%s" % gid
	hold_badge.tooltip_text = "市價低於保本下限，暫存待售"
	hold_badge.visible = false
	c1_bot.add_child(hold_badge)

	var touched_lbl := Label.new()
	touched_lbl.text = "已自訂"
	touched_lbl.visible = false
	touched_lbl.add_theme_font_size_override("font_size", 12)
	touched_lbl.add_theme_color_override("font_color", INK_BRONZE)
	c1_bot.add_child(touched_lbl)

	# 欄二：庫存與工坊日流
	var c2 := VBoxContainer.new()
	c2.custom_minimum_size = Vector2(KEEPER_COL_FLOW_W, 0.0)
	c2.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	c2.alignment = BoxContainer.ALIGNMENT_CENTER
	c2.add_theme_constant_override("separation", 4)
	main_hb.add_child(c2)

	var c2_top := HBoxContainer.new()
	c2_top.add_theme_constant_override("separation", 6)
	c2.add_child(c2_top)

	var stock_lbl := Label.new()
	stock_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stock_lbl.add_theme_font_size_override("font_size", 14)
	stock_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(stock_lbl)
	c2_top.add_child(stock_lbl)

	var shortfall_lbl := Label.new()
	shortfall_lbl.visible = false
	shortfall_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	shortfall_lbl.add_theme_font_size_override("font_size", 12)
	shortfall_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_bold_numeric_font(shortfall_lbl)
	c2_top.add_child(shortfall_lbl)

	var flow_lbl := Label.new()
	flow_lbl.add_theme_font_size_override("font_size", 12)
	flow_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(flow_lbl)
	c2.add_child(flow_lbl)

	# 欄三：市價與保本
	var c3 := VBoxContainer.new()
	c3.custom_minimum_size = Vector2(KEEPER_COL_PRICE_W, 0.0)
	c3.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	c3.alignment = BoxContainer.ALIGNMENT_CENTER
	c3.add_theme_constant_override("separation", 4)
	main_hb.add_child(c3)

	var mkt_lbl := Label.new()
	mkt_lbl.add_theme_font_size_override("font_size", 14)
	mkt_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(mkt_lbl)
	c3.add_child(mkt_lbl)

	var be_lbl := Label.new()
	be_lbl.add_theme_font_size_override("font_size", 12)
	be_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(be_lbl)
	c3.add_child(be_lbl)

	# 欄四：自動買入（補料）— 未啟用時收合為靜候文字
	var c4 := VBoxContainer.new()
	c4.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c4.alignment = BoxContainer.ALIGNMENT_CENTER
	c4.add_theme_constant_override("separation", 6)
	main_hb.add_child(c4)

	var b_row1 := HBoxContainer.new()
	b_row1.add_theme_constant_override("separation", 6)
	c4.add_child(b_row1)

	var buy_chk := CheckBox.new()
	buy_chk.name = "ChkKeeperBuy_%s" % gid
	buy_chk.text = "買入"
	buy_chk.custom_minimum_size = Vector2(74.0, 32.0)
	buy_chk.add_theme_font_size_override("font_size", 14)
	buy_chk.toggled.connect(_on_keeper_buy_toggled.bind(gid))
	b_row1.add_child(buy_chk)

	var buy_idle_lbl := Label.new()
	buy_idle_lbl.name = "LblKeeperBuyIdle_%s" % gid
	buy_idle_lbl.text = "未啟用自動買賣"
	buy_idle_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buy_idle_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	buy_idle_lbl.add_theme_font_size_override("font_size", 13)
	buy_idle_lbl.add_theme_color_override("font_color", INK_SUB)
	b_row1.add_child(buy_idle_lbl)

	var buy_qty_opt := OptionButton.new()
	buy_qty_opt.name = "OptKeeperBuyQty_%s" % gid
	buy_qty_opt.visible = false
	buy_qty_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buy_qty_opt.custom_minimum_size = Vector2(148.0, 32.0)
	buy_qty_opt.clip_text = true
	buy_qty_opt.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	buy_qty_opt.add_theme_font_size_override("font_size", 14)
	buy_qty_opt.item_selected.connect(_on_keeper_buy_qty_mode_selected.bind(gid))
	b_row1.add_child(buy_qty_opt)

	var buy_qty_le := LineEdit.new()
	buy_qty_le.name = "InputKeeperBuyQty_%s" % gid
	buy_qty_le.visible = false
	buy_qty_le.custom_minimum_size = Vector2(84.0, 32.0)
	buy_qty_le.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	buy_qty_le.placeholder_text = "目標件"
	buy_qty_le.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(buy_qty_le)
	buy_qty_le.text_submitted.connect(func(_t: String) -> void: _commit_keeper_int_field(gid, "buy_qty_le", "buy_qty_mode", "last_buy_qty_txt", "buy_custom_target_units"))
	buy_qty_le.focus_exited.connect(func() -> void: _commit_keeper_int_field(gid, "buy_qty_le", "buy_qty_mode", "last_buy_qty_txt", "buy_custom_target_units"))
	b_row1.add_child(buy_qty_le)

	var b_row2 := HBoxContainer.new()
	b_row2.visible = false
	b_row2.add_theme_constant_override("separation", 6)
	c4.add_child(b_row2)

	var b_pr_cap := Label.new()
	b_pr_cap.text = "買價上限"
	b_pr_cap.custom_minimum_size = Vector2(74.0, 0.0)
	b_pr_cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	b_pr_cap.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	b_pr_cap.add_theme_font_size_override("font_size", 12)
	b_pr_cap.add_theme_color_override("font_color", INK_SUB)
	b_row2.add_child(b_pr_cap)

	var buy_pr_opt := OptionButton.new()
	buy_pr_opt.name = "OptKeeperBuyPrice_%s" % gid
	buy_pr_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buy_pr_opt.custom_minimum_size = Vector2(148.0, 32.0)
	buy_pr_opt.clip_text = true
	buy_pr_opt.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	buy_pr_opt.add_theme_font_size_override("font_size", 14)
	buy_pr_opt.item_selected.connect(_on_keeper_buy_price_mode_selected.bind(gid))
	b_row2.add_child(buy_pr_opt)

	var buy_pr_le := LineEdit.new()
	buy_pr_le.name = "InputKeeperBuyPrice_%s" % gid
	buy_pr_le.custom_minimum_size = Vector2(84.0, 32.0)
	buy_pr_le.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	buy_pr_le.placeholder_text = "兩"
	buy_pr_le.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(buy_pr_le)
	buy_pr_le.text_submitted.connect(func(_t: String) -> void: _commit_keeper_price_field(gid, "buy_pr_le", "buy_price_mode", "last_buy_pr_txt", "buy_custom_max_price_text"))
	buy_pr_le.focus_exited.connect(func() -> void: _commit_keeper_price_field(gid, "buy_pr_le", "buy_price_mode", "last_buy_pr_txt", "buy_custom_max_price_text"))
	b_row2.add_child(buy_pr_le)

	# 欄五：自動賣出（出貨）— 未啟用時收合為靜候文字
	var c5 := VBoxContainer.new()
	c5.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c5.alignment = BoxContainer.ALIGNMENT_CENTER
	c5.add_theme_constant_override("separation", 6)
	main_hb.add_child(c5)

	var s_row1 := HBoxContainer.new()
	s_row1.add_theme_constant_override("separation", 6)
	c5.add_child(s_row1)

	var sell_chk := CheckBox.new()
	sell_chk.name = "ChkKeeperSell_%s" % gid
	sell_chk.text = "賣出"
	sell_chk.custom_minimum_size = Vector2(74.0, 32.0)
	sell_chk.add_theme_font_size_override("font_size", 14)
	sell_chk.toggled.connect(_on_keeper_sell_toggled.bind(gid))
	s_row1.add_child(sell_chk)

	var sell_idle_lbl := Label.new()
	sell_idle_lbl.name = "LblKeeperSellIdle_%s" % gid
	sell_idle_lbl.text = "靜候指派"
	sell_idle_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sell_idle_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	sell_idle_lbl.add_theme_font_size_override("font_size", 13)
	sell_idle_lbl.add_theme_color_override("font_color", INK_SUB)
	s_row1.add_child(sell_idle_lbl)

	var sell_keep_opt := OptionButton.new()
	sell_keep_opt.name = "OptKeeperSellKeep_%s" % gid
	sell_keep_opt.visible = false
	sell_keep_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sell_keep_opt.custom_minimum_size = Vector2(148.0, 32.0)
	sell_keep_opt.clip_text = true
	sell_keep_opt.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	sell_keep_opt.add_theme_font_size_override("font_size", 14)
	sell_keep_opt.item_selected.connect(_on_keeper_sell_keep_mode_selected.bind(gid))
	s_row1.add_child(sell_keep_opt)

	var sell_keep_le := LineEdit.new()
	sell_keep_le.name = "InputKeeperSellKeep_%s" % gid
	sell_keep_le.visible = false
	sell_keep_le.custom_minimum_size = Vector2(84.0, 32.0)
	sell_keep_le.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	sell_keep_le.placeholder_text = "鎖倉件"
	sell_keep_le.tooltip_text = "存量低於此線時，僅供本港自家工坊與工地領用，掌櫃不外賣，自動航線船隊亦不提走"
	sell_keep_le.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(sell_keep_le)
	sell_keep_le.text_submitted.connect(func(_t: String) -> void: _commit_keeper_int_field(gid, "sell_keep_le", "sell_keep_mode", "last_sell_keep_txt", "sell_custom_keep_units"))
	sell_keep_le.focus_exited.connect(func() -> void: _commit_keeper_int_field(gid, "sell_keep_le", "sell_keep_mode", "last_sell_keep_txt", "sell_custom_keep_units"))
	s_row1.add_child(sell_keep_le)

	var s_row2 := HBoxContainer.new()
	s_row2.visible = false
	s_row2.add_theme_constant_override("separation", 6)
	c5.add_child(s_row2)

	var s_pr_cap := Label.new()
	s_pr_cap.text = "賣價下限"
	s_pr_cap.custom_minimum_size = Vector2(74.0, 0.0)
	s_pr_cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	s_pr_cap.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	s_pr_cap.add_theme_font_size_override("font_size", 12)
	s_pr_cap.add_theme_color_override("font_color", INK_SUB)
	s_row2.add_child(s_pr_cap)

	var sell_pr_opt := OptionButton.new()
	sell_pr_opt.name = "OptKeeperSellPrice_%s" % gid
	sell_pr_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sell_pr_opt.custom_minimum_size = Vector2(148.0, 32.0)
	sell_pr_opt.clip_text = true
	sell_pr_opt.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	sell_pr_opt.add_theme_font_size_override("font_size", 14)
	sell_pr_opt.item_selected.connect(_on_keeper_sell_price_mode_selected.bind(gid))
	s_row2.add_child(sell_pr_opt)

	var sell_pr_le := LineEdit.new()
	sell_pr_le.name = "InputKeeperSellPrice_%s" % gid
	sell_pr_le.custom_minimum_size = Vector2(84.0, 32.0)
	sell_pr_le.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	sell_pr_le.placeholder_text = "兩"
	sell_pr_le.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(sell_pr_le)
	sell_pr_le.text_submitted.connect(func(_t: String) -> void: _commit_keeper_price_field(gid, "sell_pr_le", "sell_price_mode", "last_sell_pr_txt", "sell_custom_min_price_text"))
	sell_pr_le.focus_exited.connect(func() -> void: _commit_keeper_price_field(gid, "sell_pr_le", "sell_price_mode", "last_sell_pr_txt", "sell_custom_min_price_text"))
	s_row2.add_child(sell_pr_le)

	# 保本囤倉上限列（僅於該列展開買入／賣出／保本暫存時呈現，純整數件數，0 代表不限）
	var cap_row := HBoxContainer.new()
	cap_row.name = "KeeperCapRow_%s" % gid
	cap_row.visible = false
	cap_row.tooltip_text = "設為正整數時掌櫃達該件數即停止買入；設為 0 代表不限"
	cap_row.add_theme_constant_override("separation", 8)
	outer_vb.add_child(cap_row)

	var cap_spacer := Control.new()
	cap_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cap_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cap_row.add_child(cap_spacer)

	var cap_lbl := Label.new()
	cap_lbl.text = "保本囤倉上限"
	cap_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	cap_lbl.add_theme_font_size_override("font_size", 12)
	cap_lbl.add_theme_color_override("font_color", INK_SUB)
	cap_row.add_child(cap_lbl)

	var cap_minus_btn := Button.new()
	cap_minus_btn.name = "BtnKeeperCapMinus_%s" % gid
	cap_minus_btn.text = "-%d" % KEEPER_CAP_STEP_UNITS
	cap_minus_btn.custom_minimum_size = Vector2(56.0, 28.0)
	cap_minus_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(cap_minus_btn, [8, 2])
	UIMotion.attach_button_feedback(cap_minus_btn)
	cap_minus_btn.pressed.connect(func() -> void: _step_keeper_max_stock_cap(gid, -KEEPER_CAP_STEP_UNITS))
	cap_row.add_child(cap_minus_btn)

	var cap_le := LineEdit.new()
	cap_le.name = "InputKeeperCap_%s" % gid
	cap_le.custom_minimum_size = Vector2(82.0, 28.0)
	cap_le.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	cap_le.placeholder_text = "0=不限"
	cap_le.add_theme_font_size_override("font_size", 13)
	_tb.apply_numeric_font(cap_le)
	cap_le.text_submitted.connect(func(t: String) -> void: _commit_keeper_max_stock_cap(gid, t))
	cap_le.focus_exited.connect(func() -> void: _commit_keeper_max_stock_cap(gid, cap_le.text))
	cap_row.add_child(cap_le)

	var cap_plus_btn := Button.new()
	cap_plus_btn.name = "BtnKeeperCapPlus_%s" % gid
	cap_plus_btn.text = "+%d" % KEEPER_CAP_STEP_UNITS
	cap_plus_btn.custom_minimum_size = Vector2(56.0, 28.0)
	cap_plus_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(cap_plus_btn, [8, 2])
	UIMotion.attach_button_feedback(cap_plus_btn)
	cap_plus_btn.pressed.connect(func() -> void: _step_keeper_max_stock_cap(gid, KEEPER_CAP_STEP_UNITS))
	cap_row.add_child(cap_plus_btn)

	var cap_disp_lbl := Label.new()
	cap_disp_lbl.name = "KeeperCapDisp_%s" % gid
	cap_disp_lbl.text = "%s 件" % _format_int_commas(KEEPER_CAP_DEFAULT_UNITS)
	cap_disp_lbl.custom_minimum_size = Vector2(72.0, 0.0)
	cap_disp_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	cap_disp_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	cap_disp_lbl.add_theme_font_size_override("font_size", 12)
	cap_disp_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_bold_numeric_font(cap_disp_lbl)
	cap_row.add_child(cap_disp_lbl)

	var cap_preset_btn := Button.new()
	cap_preset_btn.name = "BtnKeeperCapPreset_%s" % gid
	cap_preset_btn.text = "設為不限"
	cap_preset_btn.custom_minimum_size = Vector2(92.0, 28.0)
	cap_preset_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(cap_preset_btn, [8, 2])
	UIMotion.attach_button_feedback(cap_preset_btn)
	cap_preset_btn.pressed.connect(func() -> void: _on_keeper_cap_preset_pressed(gid))
	cap_row.add_child(cap_preset_btn)

	return {
		"row_idx": row_idx,
		"rp": rp,
		"c1_bot": c1_bot,
		"name_lbl": name_lbl,
		"hold_badge": hold_badge,
		"touched_lbl": touched_lbl,
		"stock_lbl": stock_lbl,
		"shortfall_lbl": shortfall_lbl,
		"flow_lbl": flow_lbl,
		"mkt_lbl": mkt_lbl,
		"be_lbl": be_lbl,
		"buy_chk": buy_chk,
		"buy_idle_lbl": buy_idle_lbl,
		"buy_qty_opt": buy_qty_opt,
		"buy_qty_le": buy_qty_le,
		"b_row2": b_row2,
		"buy_pr_opt": buy_pr_opt,
		"buy_pr_le": buy_pr_le,
		"sell_chk": sell_chk,
		"sell_idle_lbl": sell_idle_lbl,
		"sell_keep_opt": sell_keep_opt,
		"sell_keep_le": sell_keep_le,
		"s_row2": s_row2,
		"sell_pr_opt": sell_pr_opt,
		"sell_pr_le": sell_pr_le,
		"cap_row": cap_row,
		"cap_minus_btn": cap_minus_btn,
		"cap_le": cap_le,
		"cap_plus_btn": cap_plus_btn,
		"cap_disp_lbl": cap_disp_lbl,
		"cap_preset_btn": cap_preset_btn,
		"last_hold": false,
		"last_expanded": false,
		"syncing": false,
		"buy_qty_mode": "auto",
		"buy_price_mode": "auto",
		"sell_keep_mode": "auto",
		"sell_price_mode": "auto",
		"auto_buy_u": 0,
		"auto_buy_p": "0.00",
		"auto_keep_u": 0,
		"auto_sell_p": "0.00",
		"max_stock_cap": KEEPER_CAP_DEFAULT_UNITS,
		"last_buy_qty_txt": "",
		"last_buy_pr_txt": "",
		"last_sell_keep_txt": "",
		"last_sell_pr_txt": "",
		"last_cap_txt": "",
	}


func _render_keeper_page() -> void:
	var has_wh: bool = bool(_last_data.get("has_warehouse", false))
	var city_zh: String = String(_last_data.get("name_zh", _city_id))
	var kd: Dictionary = {}
	if _session != null and _session.is_ready() and _session.has_method("build_warehouse_keeper_ui_data"):
		kd = _session.build_warehouse_keeper_ui_data(_city_id, _keeper_only_relevant)
		_last_keeper_data = kd
		if kd.has("has_warehouse"):
			has_wh = bool(kd["has_warehouse"])
		if not String(kd.get("city_name_zh", "")).is_empty():
			city_zh = String(kd["city_name_zh"])

	_keeper_unestablished_box.visible = not has_wh
	_keeper_content_frame.visible = has_wh
	if not has_wh:
		var has_docked: bool = bool(_last_data.get("has_docked_fleet", false))
		_keeper_est_title_lbl.text = "%s尚未開設分號" % city_zh
		if has_docked:
			_keeper_est_desc_lbl.text = "須先開設本港分棧，方可委派掌櫃自動補料出貨"
			_keeper_est_desc_lbl.add_theme_color_override("font_color", INK_SUB)
			_btn_keeper_go_establish.visible = true
			_btn_keeper_dispatch_fleet.visible = false
		else:
			_keeper_est_desc_lbl.text = "須先派船停泊開棧，方可委派掌櫃自動補料出貨"
			_keeper_est_desc_lbl.add_theme_color_override("font_color", INK_LOSS)
			_btn_keeper_go_establish.visible = false
			_btn_keeper_dispatch_fleet.visible = true
		return

	if kd.is_empty():
		_keeper_summary_lbl.text = "掌櫃託管資料暫未載入"
		return

	var ws_cnt: int = int(kd.get("active_workshop_count", 0))
	var sf_cnt: int = int(kd.get("shortfall_good_count", 0))
	var buf_days: int = int(kd.get("buffer_days", 0))
	if buf_days > 0:
		_keeper_summary_lbl.text = "本港在職工坊 %d 座　工地與船單缺料 %d 項　緩衝 %d 日" % [ws_cnt, sf_cnt, buf_days]
	else:
		_keeper_summary_lbl.text = "本港在職工坊 %d 座　工地與船單缺料 %d 項" % [ws_cnt, sf_cnt]
	_btn_keeper_filter_toggle.text = "顯示全部貨品" if _keeper_only_relevant else "僅顯示相關貨品"

	var floor_raw_txt: String = _clean_numeric_text(String(kd.get("cash_reserve_floor_text", "0.00")))
	if _keeper_floor_input != null and not _keeper_floor_input.has_focus():
		var disp_floor: String = _strip_tael_unit(String(kd.get("cash_reserve_floor_text", "0.00")))
		if _keeper_floor_input.text != disp_floor:
			_keeper_floor_input.text = disp_floor
		_last_keeper_floor_synced = floor_raw_txt

	var rows: Array = kd.get("rows", []) as Array
	var new_keys: Array = []
	for rv in rows:
		new_keys.append(String((rv as Dictionary).get("good_id", "")))

	if new_keys.is_empty():
		if not _keeper_keys.is_empty() or _keeper_rows_vbox.get_child_count() == 0:
			_keeper_rows.clear()
			_keeper_keys = []
			_clear_children(_keeper_rows_vbox)
			var emp_card := PanelContainer.new()
			emp_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(16, 20, CARD_BAMBOO_TINT))
			_keeper_rows_vbox.add_child(emp_card)
			var emp_lbl := Label.new()
			emp_lbl.text = "本港暫無工坊日流、存貨或缺料之相關貨品，可點擊右上「顯示全部貨品」檢視全部品項"
			emp_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			emp_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			emp_lbl.add_theme_font_size_override("font_size", 14)
			emp_lbl.add_theme_color_override("font_color", INK_SUB)
			emp_card.add_child(emp_lbl)
		return

	if new_keys != _keeper_keys or _keeper_rows.is_empty():
		_keeper_rows.clear()
		_keeper_keys = new_keys.duplicate()
		_clear_children(_keeper_rows_vbox)
		for i in range(rows.size()):
			var rd_init: Dictionary = rows[i]
			var gid_init: String = String(rd_init.get("good_id", ""))
			_keeper_rows[gid_init] = _create_keeper_row(i, gid_init)

	for rv2 in rows:
		var r: Dictionary = rv2
		var gid: String = String(r.get("good_id", ""))
		if not _keeper_rows.has(gid):
			continue
		var row_d: Dictionary = _keeper_rows[gid]
		row_d["syncing"] = true

		var is_hold: bool = bool(r.get("below_breakeven_hold", false))
		var is_touched: bool = bool(r.get("user_touched", false))
		var buy_on: bool = bool(r.get("buy_enabled", false))
		var sell_on: bool = bool(r.get("sell_enabled", false))
		var sell_keep_mode: String = String(r.get("sell_keep_mode", "auto"))
		var is_expanded: bool = buy_on or sell_on or is_hold or (sell_keep_mode == "custom")

		if bool(row_d["last_hold"]) != is_hold:
			row_d["last_hold"] = is_hold
			(row_d["rp"] as PanelContainer).add_theme_stylebox_override("panel", _make_keeper_row_style(int(row_d["row_idx"]), is_hold))

		if bool(row_d["last_expanded"]) != is_expanded:
			row_d["last_expanded"] = is_expanded
			(row_d["rp"] as PanelContainer).custom_minimum_size = Vector2(
				0.0, float(KEEPER_ROW_EXPANDED_H if is_expanded else KEEPER_ROW_COLLAPSED_H)
			)

		(row_d["name_lbl"] as Label).text = String(r.get("good_name_zh", gid))
		var hold_seal: UISealBadge = row_d["hold_badge"] as UISealBadge
		hold_seal.visible = is_hold
		(row_d["touched_lbl"] as Label).visible = (is_touched and not is_hold)
		(row_d["c1_bot"] as HBoxContainer).visible = (is_hold or is_touched)

		var stock_u: int = int(r.get("stock_units", 0))
		(row_d["stock_lbl"] as Label).text = "現存 %s 件" % _format_int_commas(stock_u)

		var sf_raw: int = int(r.get("build_shortfall_raw", 0))
		var sf_lbl: Label = row_d["shortfall_lbl"] as Label
		if sf_raw > 0:
			sf_lbl.visible = true
			sf_lbl.text = "待補 %s" % String(r.get("build_shortfall_text", "0"))
		else:
			sf_lbl.visible = false

		var in_txt: String = String(r.get("daily_input_text", "0"))
		var out_txt: String = String(r.get("daily_output_text", "0"))
		(row_d["flow_lbl"] as Label).text = "日耗 %s　日產 %s" % [in_txt, out_txt]

		var mkt_txt: String = _ensure_tael_unit(String(r.get("market_price_text", "0.00")))
		var auto_buy_p: String = _strip_tael_unit(String(r.get("auto_max_buy_price_text", "0.00")))
		var auto_sell_p: String = _strip_tael_unit(String(r.get("auto_min_sell_price_text", "0.00")))
		(row_d["mkt_lbl"] as Label).text = "市價 %s" % mkt_txt
		(row_d["be_lbl"] as Label).text = "買≤%s　賣≥%s" % [auto_buy_p, auto_sell_p]

		var buy_qty_mode: String = String(r.get("buy_qty_mode", "auto"))
		var auto_buy_u: int = int(r.get("auto_target_buy_units", 0))
		var buy_custom_u: int = int(r.get("buy_custom_target_units", auto_buy_u))
		var buy_pr_mode: String = String(r.get("buy_price_mode", "auto"))
		var buy_custom_p: String = _strip_tael_unit(String(r.get("buy_custom_max_price_text", auto_buy_p)))

		row_d["buy_qty_mode"] = buy_qty_mode
		row_d["buy_price_mode"] = buy_pr_mode
		row_d["auto_buy_u"] = auto_buy_u
		row_d["auto_buy_p"] = auto_buy_p

		var b_chk: CheckBox = row_d["buy_chk"] as CheckBox
		if b_chk.button_pressed != buy_on:
			b_chk.button_pressed = buy_on

		var b_idle_l: Label = row_d["buy_idle_lbl"] as Label
		var b_q_opt: OptionButton = row_d["buy_qty_opt"] as OptionButton
		var b_q_le: LineEdit = row_d["buy_qty_le"] as LineEdit
		var b_row2: HBoxContainer = row_d["b_row2"] as HBoxContainer
		b_idle_l.visible = not buy_on
		if not buy_on:
			b_idle_l.text = "未啟用自動買賣" if not is_expanded else "未啟用買入"
		b_q_opt.visible = buy_on
		b_q_le.visible = buy_on
		b_row2.visible = buy_on

		ThemeBuilder.sync_option_button_items(b_q_opt, [
			{"meta": "auto", "label": "自動（%s件）" % _format_int_commas(auto_buy_u), "disabled": false},
			{"meta": "custom", "label": "自訂", "disabled": false},
		], buy_qty_mode, "")
		b_q_opt.disabled = not buy_on
		_apply_keeper_opt_style(b_q_opt)
		b_q_opt.tooltip_text = "自動依工坊日耗與緩衝日數計算目標存量（%s 件）" % _format_int_commas(auto_buy_u)

		var b_q_disp: String = _format_int_commas(buy_custom_u if buy_qty_mode == "custom" else auto_buy_u)
		if not b_q_le.has_focus():
			b_q_le.text = b_q_disp
			row_d["last_buy_qty_txt"] = _clean_numeric_text(b_q_disp)
		_apply_keeper_line_edit_state(b_q_le, buy_on, buy_qty_mode == "custom")

		var b_p_opt: OptionButton = row_d["buy_pr_opt"] as OptionButton
		ThemeBuilder.sync_option_button_items(b_p_opt, [
			{"meta": "auto", "label": "自動（≤%s 兩）" % auto_buy_p, "disabled": false},
			{"meta": "custom", "label": "自訂", "disabled": false},
		], buy_pr_mode, "")
		b_p_opt.disabled = not buy_on
		_apply_keeper_opt_style(b_p_opt)
		b_p_opt.tooltip_text = "自動依保本上限買價計算（≤%s 兩）" % auto_buy_p

		var b_p_le: LineEdit = row_d["buy_pr_le"] as LineEdit
		var b_p_disp: String = buy_custom_p if buy_pr_mode == "custom" else auto_buy_p
		if not b_p_le.has_focus():
			b_p_le.text = b_p_disp
			row_d["last_buy_pr_txt"] = _clean_numeric_text(b_p_disp)
		_apply_keeper_line_edit_state(b_p_le, buy_on, buy_pr_mode == "custom")

		var auto_keep_u: int = int(r.get("auto_keep_sell_units", 0))
		var sell_custom_u: int = int(r.get("sell_custom_keep_units", auto_keep_u))
		var sell_pr_mode: String = String(r.get("sell_price_mode", "auto"))
		var sell_custom_p: String = _strip_tael_unit(String(r.get("sell_custom_min_price_text", auto_sell_p)))

		row_d["sell_keep_mode"] = sell_keep_mode
		row_d["sell_price_mode"] = sell_pr_mode
		row_d["auto_keep_u"] = auto_keep_u
		row_d["auto_sell_p"] = auto_sell_p

		var s_chk: CheckBox = row_d["sell_chk"] as CheckBox
		if s_chk.button_pressed != sell_on:
			s_chk.button_pressed = sell_on

		var s_idle_l: Label = row_d["sell_idle_lbl"] as Label
		var s_k_opt: OptionButton = row_d["sell_keep_opt"] as OptionButton
		var s_k_le: LineEdit = row_d["sell_keep_le"] as LineEdit
		var s_row2: HBoxContainer = row_d["s_row2"] as HBoxContainer
		var show_lock_ctrl: bool = sell_on or is_expanded
		s_idle_l.visible = not show_lock_ctrl
		if not show_lock_ctrl:
			s_idle_l.text = "靜候指派"
		s_k_opt.visible = show_lock_ctrl
		s_k_le.visible = show_lock_ctrl
		s_row2.visible = sell_on

		ThemeBuilder.sync_option_button_items(s_k_opt, [
			{"meta": "auto", "label": "鎖倉自動（%s件）" % _format_int_commas(auto_keep_u), "disabled": false},
			{"meta": "custom", "label": "本棧鎖倉底線", "disabled": false},
		], sell_keep_mode, "")
		s_k_opt.disabled = not show_lock_ctrl
		_apply_keeper_opt_style(s_k_opt)
		s_k_opt.tooltip_text = "存量低於此線時，僅供本港自家工坊與工地領用，掌櫃不外賣，自動航線船隊亦不提走"

		var s_k_disp: String = _format_int_commas(sell_custom_u if sell_keep_mode == "custom" else auto_keep_u)
		if not s_k_le.has_focus():
			s_k_le.text = s_k_disp
			row_d["last_sell_keep_txt"] = _clean_numeric_text(s_k_disp)
		_apply_keeper_line_edit_state(s_k_le, show_lock_ctrl, sell_keep_mode == "custom")

		var s_p_opt: OptionButton = row_d["sell_pr_opt"] as OptionButton
		ThemeBuilder.sync_option_button_items(s_p_opt, [
			{"meta": "auto", "label": "自動（≥%s 兩）" % auto_sell_p, "disabled": false},
			{"meta": "custom", "label": "自訂", "disabled": false},
		], sell_pr_mode, "")
		s_p_opt.disabled = not sell_on
		_apply_keeper_opt_style(s_p_opt)
		s_p_opt.tooltip_text = "自動依保本下限賣價計算（≥%s 兩）" % auto_sell_p

		var s_p_le: LineEdit = row_d["sell_pr_le"] as LineEdit
		var s_p_disp: String = sell_custom_p if sell_pr_mode == "custom" else auto_sell_p
		if not s_p_le.has_focus():
			s_p_le.text = s_p_disp
			row_d["last_sell_pr_txt"] = _clean_numeric_text(s_p_disp)
		_apply_keeper_line_edit_state(s_p_le, sell_on, sell_pr_mode == "custom")

		var cap_units: int = KEEPER_CAP_DEFAULT_UNITS
		if r.has("max_stock_cap"):
			cap_units = maxi(0, int(r["max_stock_cap"]))
		elif _session != null and _session.has_method("get_warehouse_keeper_max_stock_cap"):
			cap_units = maxi(0, _session.get_warehouse_keeper_max_stock_cap(_city_id, gid))
		row_d["max_stock_cap"] = cap_units

		var cap_row: HBoxContainer = row_d["cap_row"] as HBoxContainer
		cap_row.visible = is_expanded
		var cap_le: LineEdit = row_d["cap_le"] as LineEdit
		if not cap_le.has_focus():
			var cap_txt: String = str(cap_units)
			cap_le.text = cap_txt
			row_d["last_cap_txt"] = cap_txt
		var cap_disp_lbl: Label = row_d["cap_disp_lbl"] as Label
		var cap_minus_btn: Button = row_d["cap_minus_btn"] as Button
		var cap_preset_btn: Button = row_d["cap_preset_btn"] as Button
		if cap_units <= 0:
			cap_disp_lbl.text = "不限"
			cap_disp_lbl.add_theme_color_override("font_color", INK_SUB)
			cap_minus_btn.disabled = true
			cap_preset_btn.text = "設%d件" % KEEPER_CAP_DEFAULT_UNITS
		else:
			cap_disp_lbl.text = "%s 件" % _format_int_commas(cap_units)
			cap_disp_lbl.add_theme_color_override("font_color", INK_BRONZE)
			cap_minus_btn.disabled = false
			cap_preset_btn.text = "設為不限"

		row_d["syncing"] = false


func _render_overview_page() -> void:
	var d: Dictionary = _last_data
	_overview_summary_lbl.text = "已設分號 %d 港（共 %d 港）　全圖商棧會計估值合計 %s" % [
		int(d.get("established_count", 0)),
		int(d.get("total_ports", 18)),
		String(d.get("total_all_ports_value_text", "0.00 兩")),
	]
	var ports: Array = d.get("all_ports_overview", []) as Array
	var new_p_keys: Array = []
	for p_v in ports:
		new_p_keys.append(String((p_v as Dictionary)["city_id"]))

	if new_p_keys != _overview_keys or _overview_rows.is_empty():
		_clear_children(_overview_rows_vbox)
		_overview_inspect_buttons.clear()
		_overview_dispatch_buttons.clear()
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
			nm.size_flags_stretch_ratio = 0.92
			nm.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			nm.add_theme_font_override("font", _tb.bold_font() if is_cur else _tb.body_font())
			nm.add_theme_font_size_override("font_size", 14)
			nm.add_theme_color_override("font_color", INK_DARK)
			hb.add_child(nm)

			var st := Label.new()
			st.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			st.size_flags_stretch_ratio = 0.72
			st.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			st.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			st.add_theme_font_size_override("font_size", 13)
			hb.add_child(st)

			var kp_l := Label.new()
			kp_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			kp_l.size_flags_stretch_ratio = 0.70
			kp_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			kp_l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			kp_l.add_theme_font_size_override("font_size", 13)
			_tb.apply_numeric_font(kp_l)
			hb.add_child(kp_l)

			var stk_l: Label = _make_tbl_num_lbl_ref(hb, 0.84)
			var val_l: Label = _make_tbl_num_lbl_ref(hb, 1.10)
			var hs_l: Label = _make_tbl_num_lbl_ref(hb, 0.92)
			hs_l.add_theme_color_override("font_color", INK_DARK)
			var ws_l: Label = _make_tbl_num_lbl_ref(hb, 0.92)
			ws_l.add_theme_color_override("font_color", INK_DARK)

			var act_wrap := CenterContainer.new()
			act_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			act_wrap.size_flags_stretch_ratio = OV_ACT_COL_RATIO
			hb.add_child(act_wrap)

			var act_hb := HBoxContainer.new()
			act_hb.alignment = BoxContainer.ALIGNMENT_CENTER
			act_wrap.add_child(act_hb)

			var btn := UICompactCoinButton.new()
			btn.name = "BtnInspectPort_%s" % cid_p
			btn.setup(_assets, _tb, "切換檢視", false, "切換至該港商棧明細", OV_ACT_BTN_W)
			var cap_cid: String = cid_p
			btn.pressed.connect(func() -> void: _switch_inspect_port(cap_cid))
			act_hb.add_child(btn)
			_overview_inspect_buttons[cid_p] = btn

			var disp_btn := UICompactCoinButton.new()
			disp_btn.name = "BtnOverviewDispatchPort_%s" % cid_p
			disp_btn.visible = false
			disp_btn.setup(_assets, _tb, "派船前往", false, "需派船停泊該港方可開立分棧", OV_ACT_BTN_W)
			disp_btn.pressed.connect(func() -> void: _on_dispatch_fleet_pressed(cap_cid))
			act_hb.add_child(disp_btn)
			_overview_dispatch_buttons[cid_p] = disp_btn

			_overview_rows[cid_p] = {
				"row_idx": i,
				"rp": rp,
				"nm": nm,
				"st": st,
				"kp_l": kp_l,
				"stk_l": stk_l,
				"val_l": val_l,
				"hs_l": hs_l,
				"ws_l": ws_l,
				"btn": btn,
				"dispatch_btn": disp_btn,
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

		var kp_l2: Label = row_d["kp_l"] as Label
		if has_wh2 and p2.has("keeper_active_count"):
			var kp_cnt: int = int(p2.get("keeper_active_count", 0))
			kp_l2.text = "託管 %d 品" % kp_cnt
			kp_l2.add_theme_color_override("font_color", INK_PROFIT if kp_cnt > 0 else INK_SUB)
			if kp_cnt > 0:
				_tb.apply_bold_numeric_font(kp_l2)
			else:
				_tb.apply_numeric_font(kp_l2)
		else:
			kp_l2.text = "—"
			kp_l2.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(kp_l2)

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
		var disp_btn2: UICompactCoinButton = row_d["dispatch_btn"] as UICompactCoinButton
		var can_open_port: bool = has_wh2 or bool(p2.get("has_docked_fleet", false))
		btn2.visible = can_open_port
		disp_btn2.visible = not can_open_port
		if can_open_port:
			btn2.set_coin_disabled(false, "切換至該港商棧明細" if has_wh2 else "前往本港開立商棧分號")
		else:
			disp_btn2.set_coin_disabled(false, "需派船停泊該港方可開立分棧")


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
		"page_local": _page_local,
		"page_keeper": _page_keeper,
		"page_overview": _page_overview,
		"btn_establish": _btn_establish,
		"btn_confirm_establish": _btn_confirm_est,
		"btn_cancel_establish": _btn_cancel_est,
		"remote_guide_box": _est_remote_guide_box,
		"btn_est_dispatch_fleet": _btn_est_dispatch_fleet,
		"btn_filter_toggle": _btn_filter_toggle,
		"opt_docked_fleet": _opt_docked_fleet,
		"fleet_cargo_bar": _fleet_cargo_bar,
		"load_buttons": _load_buttons,
		"unload_buttons": _unload_buttons,
		"keeper_unestablished_box": _keeper_unestablished_box,
		"keeper_go_establish_btn": _btn_keeper_go_establish,
		"btn_keeper_dispatch_fleet": _btn_keeper_dispatch_fleet,
		"keeper_summary_label": _keeper_summary_lbl,
		"btn_keeper_apply_defaults": _btn_keeper_apply_defaults,
		"btn_keeper_filter_toggle": _btn_keeper_filter_toggle,
		"keeper_scroll": _keeper_scroll,
		"keeper_rows": _keeper_rows,
		"keeper_floor_input": _keeper_floor_input,
		"btn_keeper_floor_minus": _btn_keeper_floor_minus,
		"btn_keeper_floor_plus": _btn_keeper_floor_plus,
		"btn_keeper_floor_apply": _btn_keeper_floor_apply,
		"overview_inspect_buttons": _overview_inspect_buttons,
		"overview_dispatch_buttons": _overview_dispatch_buttons,
		"status_label": _status_lbl,
	}
