extends Control
## M7-1 批次二「造船塢修造與船隊編組彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 分頁一【新船訂造與訂單】：動態列出全 7 款可造船型、資格檢核與不可造中文原因、下單／取消退單／獨立或併隊領船；
## 2. 分頁二【修船與船隊編組】：單艦耐久檢修、同港多艦拆出新隊、單艦直接調撥與兩隊整併（原隊歸檔）；
## 3. 分頁三【港務疏浚與船廠擴建】：港深與船廠三級對照、三項永久大工程捐資立項、雙軌籌料及船艙／商棧免稅直投。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal fleet_selection_sync_requested(fleet_id: String)
signal open_yamen_requested(city_id: String)

const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const TAB_BUILD: int = 0
const TAB_FLEET_OPS: int = 1
const TAB_PROJECTS: int = 2
const TAB_LABELS: PackedStringArray = [
	"新船訂造與訂單",
	"修船與船隊編組",
	"港務疏浚與船廠擴建",
]

const BASIS_POINTS_DEN_F: float = 10000.0
const CATALOG_SHIP_ICON_PX: int = 54
const OPS_SHIP_ICON_PX: int = 44
const PROJ_GOOD_ICON_PX: int = 24
const PROGRESS_BAR_H: float = 6.0

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _city_id: String = ""
var _selected_fleet_id: String = ""
var _active_tab: int = TAB_BUILD
var _pending_confirm_project_type: String = ""

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _depth_badge_lbl: Label = null
var _tier_badge_lbl: Label = null
var _silver_badge_lbl: Label = null
var _btn_open_yamen: Button = null
var _btn_close: Button = null
var _tab_buttons: Array = []

var _page_build: VBoxContainer = null
var _build_slot_summary_lbl: Label = null
var _catalog_list_box: VBoxContainer = null
var _orders_list_box: VBoxContainer = null

var _page_fleet_ops: VBoxContainer = null
var _fleet_ops_empty_box: VBoxContainer = null
var _fleet_ops_body: HBoxContainer = null
var _ops_fleet_switcher_box: HBoxContainer = null
var _ops_selected_summary_lbl: Label = null
var _ops_ships_box: VBoxContainer = null
var _btn_ops_repair: Button = null
var _opt_transfer_target: OptionButton = null
var _ops_reorg_ships_box: VBoxContainer = null
var _opt_merge_target: OptionButton = null
var _btn_merge_fleet: Button = null

var _page_projects: VBoxContainer = null
var _proj_infra_depth_lbl: Label = null
var _proj_infra_tier_lbl: Label = null
var _proj_cards_box: HBoxContainer = null

var _catalog_buttons: Dictionary = {}
var _catalog_keys: Array = []
var _catalog_cards: Dictionary = {}
var _order_cards: Dictionary = {}
var _cancel_order_buttons: Dictionary = {}
var _claim_new_buttons: Dictionary = {}
var _claim_into_buttons: Dictionary = {}
var _claim_target_opts: Dictionary = {}
var _order_keys: Array = []
var _order_row_cards: Dictionary = {}
var _ops_fleet_buttons: Dictionary = {}
var _ops_fleet_keys: Array = []
var _ops_fleet_rows: Dictionary = {}
var _split_buttons: Dictionary = {}
var _transfer_buttons: Dictionary = {}
var _ops_ship_keys: Array = []
var _ops_ship_rows: Dictionary = {}
var _ops_reorg_rows: Dictionary = {}
var _project_cards: Dictionary = {}
var _project_start_buttons: Dictionary = {}
var _project_confirm_buttons: Dictionary = {}
var _project_supply_fleet_buttons: Dictionary = {}
var _project_supply_wh_buttons: Dictionary = {}
var _project_supply_fleet_opts: Dictionary = {}
var _proj_keys: Array = []
var _proj_card_caches: Dictionary = {}
var _last_overview_data: Dictionary = {}
var _last_ops_data: Dictionary = {}
var _last_projects_data: Dictionary = {}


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
	backdrop.name = "ShipyardModalBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.70)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var rcfg: Dictionary = _assets.shipyard_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "ShipyardModalFrame"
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
	_root_vbox.name = "ShipyardRootVBox"
	_root_vbox.add_theme_constant_override("separation", 9)
	_frame_panel.add_child(_root_vbox)

	# 頂部深烏木金邊壓頂橫匾
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	var sy_seal := _tb.make_seal_stamp("塢", "bronze", 24)
	sy_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hdr.add_child(sy_seal)

	_title_lbl = Label.new()
	_title_lbl.name = "ShipyardModalTitle"
	_title_lbl.text = "官辦造船塢與港務司"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	hdr.add_child(_title_lbl)

	_depth_badge_lbl = _make_header_badge(hdr, "深水良港", Color(0.62, 0.89, 0.68))
	_tier_badge_lbl = _make_header_badge(hdr, "小型船塢", _assets.color_of("ebony_header_text"))
	_silver_badge_lbl = _make_header_badge(hdr, "庫銀 0.00 兩", _assets.color_of("hud_silver_gold"))

	_btn_open_yamen = Button.new()
	_btn_open_yamen.name = "BtnOpenYamen"
	_btn_open_yamen.text = "市舶司公庫"
	_btn_open_yamen.custom_minimum_size = Vector2(108.0, 32.0)
	_btn_open_yamen.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_compact_secondary_button(_btn_open_yamen, [10, 4])
	_btn_open_yamen.pressed.connect(func() -> void:
		if not _city_id.is_empty():
			open_yamen_requested.emit(_city_id)
	)
	hdr.add_child(_btn_open_yamen)

	_btn_close = Button.new()
	_btn_close.name = "BtnCloseShipyardModal"
	_btn_close.text = "✕ 關閉 (Esc)"
	_btn_close.custom_minimum_size = Vector2(114.0, 32.0)
	_btn_close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(_btn_close, [10, 4], "regular")
	_btn_close.pressed.connect(close_modal)
	hdr.add_child(_btn_close)

	# 3 大分頁深木內凹卡槽
	var tab_bar: HBoxContainer = _tb.create_tab_well(_root_vbox, 6, 4, 6)
	tab_bar.name = "ShipyardMainTabBar"
	_tab_buttons.clear()
	for idx in range(TAB_LABELS.size()):
		var tb := Button.new()
		tb.name = "BtnShipyardTab_%d" % idx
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

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_child(body_stack)

	_build_page_build(body_stack)
	_build_page_fleet_ops(body_stack)
	_build_page_projects(body_stack)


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


func _make_progress_bar_ref(parent: Node, ratio_bp: int, fill_color: Color) -> ColorRect:
	var bg := ColorRect.new()
	bg.custom_minimum_size = Vector2(0.0, PROGRESS_BAR_H)
	bg.color = _assets.color_of("good_slot_bg")
	bg.clip_contents = true
	parent.add_child(bg)

	var fill := ColorRect.new()
	fill.anchor_left = 0.0
	fill.anchor_top = 0.0
	fill.anchor_bottom = 1.0
	fill.anchor_right = float(clampi(ratio_bp, 0, 10000)) / BASIS_POINTS_DEN_F
	fill.color = fill_color
	bg.add_child(fill)
	return fill


func _make_progress_bar(parent: Node, ratio_bp: int, fill_color: Color) -> void:
	_make_progress_bar_ref(parent, ratio_bp, fill_color)


func _selected_opt_meta(opt: OptionButton) -> String:
	if opt == null or opt.disabled:
		return ""
	var idx: int = opt.selected
	if idx < 0 or idx >= opt.item_count:
		return ""
	return String(opt.get_item_metadata(idx))


func _clear_children(container: Node) -> void:
	if container == null:
		return
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.queue_free()


func _build_page_build(parent: Control) -> void:
	_page_build = VBoxContainer.new()
	_page_build.name = "PageShipyardBuild"
	_page_build.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_build.add_theme_constant_override("separation", 8)
	parent.add_child(_page_build)

	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 14)
	_page_build.add_child(split)

	# 左欄：全 7 款可造船型圖鑑
	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.32
	left_col.add_theme_constant_override("separation", 6)
	split.add_child(left_col)

	_tb.create_ledger_section_header(left_col, "可造船型名錄（史實七型）", "bronze_gold", "造")

	var cat_scroll := ScrollContainer.new()
	cat_scroll.name = "ShipCatalogScroll"
	cat_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cat_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(cat_scroll)

	_catalog_list_box = VBoxContainer.new()
	_catalog_list_box.name = "ShipCatalogListBox"
	_catalog_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_catalog_list_box.add_theme_constant_override("separation", 6)
	cat_scroll.add_child(_catalog_list_box)

	# 右欄：本港船台與本號訂單管理
	var right_wrap := PanelContainer.new()
	right_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_wrap.size_flags_stretch_ratio = 1.0
	right_wrap.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(12, 4, true))
	split.add_child(right_wrap)

	var right_col := VBoxContainer.new()
	right_col.add_theme_constant_override("separation", 6)
	right_wrap.add_child(right_col)

	_tb.create_ledger_section_header(right_col, "本港船台與本號訂單", "vermilion_red", "單")

	_build_slot_summary_lbl = Label.new()
	_build_slot_summary_lbl.name = "BuildSlotSummaryLabel"
	_build_slot_summary_lbl.text = "船台施工 0/1 座 ｜ 活躍訂單 0/2 單"
	_build_slot_summary_lbl.add_theme_font_size_override("font_size", 13)
	_build_slot_summary_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_bold_numeric_font(_build_slot_summary_lbl)
	right_col.add_child(_build_slot_summary_lbl)

	var ord_scroll := ScrollContainer.new()
	ord_scroll.name = "ShipOrdersScroll"
	ord_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	ord_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_col.add_child(ord_scroll)

	_orders_list_box = VBoxContainer.new()
	_orders_list_box.name = "ShipOrdersListBox"
	_orders_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_orders_list_box.add_theme_constant_override("separation", 8)
	ord_scroll.add_child(_orders_list_box)


func _build_page_fleet_ops(parent: Control) -> void:
	_page_fleet_ops = VBoxContainer.new()
	_page_fleet_ops.name = "PageShipyardFleetOps"
	_page_fleet_ops.visible = false
	_page_fleet_ops.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_fleet_ops.add_theme_constant_override("separation", 8)
	parent.add_child(_page_fleet_ops)

	_fleet_ops_empty_box = VBoxContainer.new()
	_fleet_ops_empty_box.name = "FleetOpsEmptyBox"
	_fleet_ops_empty_box.visible = false
	_fleet_ops_empty_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_fleet_ops_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_page_fleet_ops.add_child(_fleet_ops_empty_box)

	var empty_plaque := PanelContainer.new()
	empty_plaque.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	empty_plaque.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(32, 22, true))
	_fleet_ops_empty_box.add_child(empty_plaque)

	var empty_vb := VBoxContainer.new()
	empty_vb.add_theme_constant_override("separation", 8)
	empty_plaque.add_child(empty_vb)

	var empty_ttl := Label.new()
	empty_ttl.text = "本港目前無本號停泊船隊"
	empty_ttl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_ttl.add_theme_font_override("font", _tb.bold_font())
	empty_ttl.add_theme_font_size_override("font_size", 18)
	empty_ttl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	empty_vb.add_child(empty_ttl)

	var empty_sub := Label.new()
	empty_sub.text = "在航或停泊外港船隊請先駛入本港，方可執行進塢修船與拆隊、併隊、單艦調撥。"
	empty_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_sub.add_theme_font_size_override("font_size", 14)
	empty_sub.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	empty_vb.add_child(empty_sub)

	_fleet_ops_body = HBoxContainer.new()
	_fleet_ops_body.name = "FleetOpsBody"
	_fleet_ops_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_fleet_ops_body.add_theme_constant_override("separation", 14)
	_page_fleet_ops.add_child(_fleet_ops_body)

	# 左欄：駐港船隊清單與單艦耐久檢修
	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.05
	left_col.add_theme_constant_override("separation", 7)
	_fleet_ops_body.add_child(left_col)

	_tb.create_ledger_section_header(left_col, "駐港船隊與單艦檢修", "bronze_gold", "修")

	_ops_fleet_switcher_box = HBoxContainer.new()
	_ops_fleet_switcher_box.name = "OpsFleetSwitcherBox"
	_ops_fleet_switcher_box.add_theme_constant_override("separation", 6)
	left_col.add_child(_ops_fleet_switcher_box)

	_ops_selected_summary_lbl = Label.new()
	_ops_selected_summary_lbl.name = "OpsSelectedSummaryLabel"
	_ops_selected_summary_lbl.text = "—"
	_ops_selected_summary_lbl.add_theme_font_size_override("font_size", 13)
	_ops_selected_summary_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_ops_selected_summary_lbl)
	left_col.add_child(_ops_selected_summary_lbl)

	var ships_scroll := ScrollContainer.new()
	ships_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	ships_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(ships_scroll)

	_ops_ships_box = VBoxContainer.new()
	_ops_ships_box.name = "OpsShipsBox"
	_ops_ships_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ops_ships_box.add_theme_constant_override("separation", 6)
	ships_scroll.add_child(_ops_ships_box)

	_btn_ops_repair = Button.new()
	_btn_ops_repair.name = "BtnOpsRepairFleet"
	_btn_ops_repair.text = "常規進塢修船"
	_btn_ops_repair.custom_minimum_size = Vector2(0.0, 38.0)
	_btn_ops_repair.add_theme_font_override("font", _tb.bold_font())
	_btn_ops_repair.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_ops_repair, [12, 4], "regular")
	_btn_ops_repair.pressed.connect(func() -> void: repair_selected_fleet())
	left_col.add_child(_btn_ops_repair)

	# 右欄：拆隊、單艦調撥與兩隊整併
	var right_wrap := PanelContainer.new()
	right_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_wrap.size_flags_stretch_ratio = 1.05
	right_wrap.add_theme_stylebox_override("panel", _tb.make_ledger_column_style(12, 4, true))
	_fleet_ops_body.add_child(right_wrap)

	var right_col := VBoxContainer.new()
	right_col.add_theme_constant_override("separation", 8)
	right_wrap.add_child(right_col)

	_tb.create_ledger_section_header(right_col, "拆隊・併隊・單艦調撥台", "vermilion_red", "編")

	var tr_hdr := HBoxContainer.new()
	tr_hdr.add_theme_constant_override("separation", 8)
	right_col.add_child(tr_hdr)

	var tr_lbl := Label.new()
	tr_lbl.text = "調撥目標船隊："
	tr_lbl.add_theme_font_size_override("font_size", 13)
	tr_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	tr_hdr.add_child(tr_lbl)

	_opt_transfer_target = OptionButton.new()
	_opt_transfer_target.name = "OptTransferTarget"
	_opt_transfer_target.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_transfer_target.custom_minimum_size = Vector2(0.0, 30.0)
	_opt_transfer_target.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_opt_transfer_target, [8, 2])
	_tb.apply_numeric_font(_opt_transfer_target)
	tr_hdr.add_child(_opt_transfer_target)

	var reorg_scroll := ScrollContainer.new()
	reorg_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	reorg_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_col.add_child(reorg_scroll)

	_ops_reorg_ships_box = VBoxContainer.new()
	_ops_reorg_ships_box.name = "OpsReorgShipsBox"
	_ops_reorg_ships_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ops_reorg_ships_box.add_theme_constant_override("separation", 6)
	reorg_scroll.add_child(_ops_reorg_ships_box)

	var merge_sep := ColorRect.new()
	merge_sep.custom_minimum_size = Vector2(0.0, 1.0)
	merge_sep.color = _assets.color_of("ledger_rule")
	right_col.add_child(merge_sep)

	var merge_box := PanelContainer.new()
	merge_box.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 8, false))
	right_col.add_child(merge_box)

	var merge_vb := VBoxContainer.new()
	merge_vb.add_theme_constant_override("separation", 6)
	merge_box.add_child(merge_vb)

	var mg_row := HBoxContainer.new()
	mg_row.add_theme_constant_override("separation", 8)
	merge_vb.add_child(mg_row)

	var mg_lbl := Label.new()
	mg_lbl.text = "全隊整併至："
	mg_lbl.add_theme_font_size_override("font_size", 13)
	mg_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	mg_row.add_child(mg_lbl)

	_opt_merge_target = OptionButton.new()
	_opt_merge_target.name = "OptMergeTarget"
	_opt_merge_target.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_merge_target.custom_minimum_size = Vector2(0.0, 30.0)
	_opt_merge_target.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_opt_merge_target, [8, 2])
	_tb.apply_numeric_font(_opt_merge_target)
	mg_row.add_child(_opt_merge_target)

	_btn_merge_fleet = Button.new()
	_btn_merge_fleet.name = "BtnMergeFleet"
	_btn_merge_fleet.text = "整併全隊併入目標船隊"
	_btn_merge_fleet.custom_minimum_size = Vector2(180.0, 32.0)
	_btn_merge_fleet.add_theme_font_size_override("font_size", 13)
	_tb.style_secondary_button(_btn_merge_fleet, [10, 4], "regular")
	_btn_merge_fleet.pressed.connect(_on_merge_fleet_pressed)
	mg_row.add_child(_btn_merge_fleet)

	var mg_note := Label.new()
	mg_note.text = "註：兩隊整併後將無損合併雙軌貨本，原船隊番號則安全退役並歸檔於帳房總冊。"
	mg_note.add_theme_font_size_override("font_size", 12)
	mg_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	merge_vb.add_child(mg_note)


func _build_page_projects(parent: Control) -> void:
	_page_projects = VBoxContainer.new()
	_page_projects.name = "PageShipyardProjects"
	_page_projects.visible = false
	_page_projects.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_projects.add_theme_constant_override("separation", 10)
	parent.add_child(_page_projects)

	# 頂部港務現況與規模效益橫欄
	var infra_hb := HBoxContainer.new()
	infra_hb.add_theme_constant_override("separation", 14)
	_page_projects.add_child(infra_hb)

	var depth_card := PanelContainer.new()
	depth_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	depth_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 8, false))
	infra_hb.add_child(depth_card)
	_proj_infra_depth_lbl = Label.new()
	_proj_infra_depth_lbl.name = "InfraDepthSummaryLabel"
	_proj_infra_depth_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_proj_infra_depth_lbl.add_theme_font_size_override("font_size", 13)
	_proj_infra_depth_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_proj_infra_depth_lbl)
	depth_card.add_child(_proj_infra_depth_lbl)

	var tier_card := PanelContainer.new()
	tier_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tier_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 8, false))
	infra_hb.add_child(tier_card)
	_proj_infra_tier_lbl = Label.new()
	_proj_infra_tier_lbl.name = "InfraTierSummaryLabel"
	_proj_infra_tier_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_proj_infra_tier_lbl.add_theme_font_size_override("font_size", 13)
	_proj_infra_tier_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_proj_infra_tier_lbl)
	tier_card.add_child(_proj_infra_tier_lbl)

	# 三張大工程並排畫牌
	_proj_cards_box = HBoxContainer.new()
	_proj_cards_box.name = "PortProjectsCardsBox"
	_proj_cards_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_proj_cards_box.add_theme_constant_override("separation", 12)
	_page_projects.add_child(_proj_cards_box)


func open_modal(city_id: String, fleet_id: String = "", tab_idx: int = -1) -> void:
	if city_id.is_empty():
		return
	_city_id = city_id
	if not fleet_id.is_empty():
		_selected_fleet_id = fleet_id
	_pending_confirm_project_type = ""
	if tab_idx >= TAB_BUILD and tab_idx <= TAB_PROJECTS:
		_active_tab = tab_idx
	visible = true
	refresh()


func close_modal() -> void:
	if not visible:
		return
	visible = false
	_pending_confirm_project_type = ""
	modal_closed.emit()


func set_active_tab(tab_idx: int) -> void:
	_active_tab = clampi(tab_idx, TAB_BUILD, TAB_PROJECTS)
	_pending_confirm_project_type = ""
	refresh()


func active_tab() -> int:
	return _active_tab


func current_city_id() -> String:
	return _city_id


func selected_fleet_id() -> String:
	return _selected_fleet_id


func sync_selected_fleet(fleet_id: String) -> void:
	if fleet_id.is_empty() or _session == null or not _session.is_ready():
		return
	_selected_fleet_id = fleet_id
	if not visible:
		return
	var fl = _session.world().fleet_registry().get_fleet(fleet_id)
	if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
		var port_s: String = String(fl.current_port_id)
		if not port_s.is_empty() and port_s != _city_id:
			_city_id = port_s
			_pending_confirm_project_type = ""
	refresh()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"root_vbox": _root_vbox,
		"title_label": _title_lbl,
		"depth_badge_label": _depth_badge_lbl,
		"tier_badge_label": _tier_badge_lbl,
		"silver_badge_label": _silver_badge_lbl,
		"btn_open_yamen": _btn_open_yamen,
		"btn_close": _btn_close,
		"tab_buttons": _tab_buttons,
		"catalog_buttons": _catalog_buttons,
		"order_cards": _order_cards,
		"cancel_order_buttons": _cancel_order_buttons,
		"claim_new_buttons": _claim_new_buttons,
		"claim_into_buttons": _claim_into_buttons,
		"claim_target_opts": _claim_target_opts,
		"ops_fleet_buttons": _ops_fleet_buttons,
		"btn_ops_repair": _btn_ops_repair,
		"split_buttons": _split_buttons,
		"transfer_buttons": _transfer_buttons,
		"opt_transfer_target": _opt_transfer_target,
		"opt_merge_target": _opt_merge_target,
		"btn_merge_fleet": _btn_merge_fleet,
		"project_cards": _project_cards,
		"project_start_buttons": _project_start_buttons,
		"project_confirm_buttons": _project_confirm_buttons,
		"project_supply_fleet_buttons": _project_supply_fleet_buttons,
		"project_supply_wh_buttons": _project_supply_wh_buttons,
		"project_supply_fleet_opts": _project_supply_fleet_opts,
	}


func last_overview_data() -> Dictionary:
	return _last_overview_data


func last_ops_data() -> Dictionary:
	return _last_ops_data


func last_projects_data() -> Dictionary:
	return _last_projects_data


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var ov: Dictionary = _session.build_shipyard_overview_data(_city_id)
	if ov.is_empty():
		return
	_last_overview_data = ov

	_title_lbl.text = "【%s】官辦造船塢與港務司" % String(ov.get("name_zh", _city_id))
	var is_deep: bool = String(ov.get("harbor_depth", "")) == "deep"
	_depth_badge_lbl.text = String(ov.get("depth_label", "淺水泊港"))
	_depth_badge_lbl.add_theme_color_override(
		"font_color",
		Color(0.62, 0.89, 0.68) if is_deep else Color(0.95, 0.72, 0.44)
	)
	_tier_badge_lbl.text = "%s (%d台·%d單)" % [
		String(ov.get("shipyard_tier_zh", "小型船塢")),
		int(ov.get("slipways", 1)),
		int(ov.get("max_active_orders", 2)),
	]
	_silver_badge_lbl.text = "庫銀 %s" % String(ov.get("player_silver_text", "0.00 兩"))

	for idx in range(_tab_buttons.size()):
		var b: Button = _tab_buttons[idx]
		if idx == _active_tab:
			_tb.style_active_subtab(b, [12, 5], "regular")
		else:
			_tb.style_inactive_subtab(b, [12, 5], "regular")

	_page_build.visible = (_active_tab == TAB_BUILD)
	_page_fleet_ops.visible = (_active_tab == TAB_FLEET_OPS)
	_page_projects.visible = (_active_tab == TAB_PROJECTS)

	if _active_tab == TAB_BUILD:
		_render_page_build(ov)
	elif _active_tab == TAB_FLEET_OPS:
		_render_page_fleet_ops()
	else:
		_render_page_projects()


func _render_page_build(ov: Dictionary) -> void:
	_build_slot_summary_lbl.text = "船台施工 %d/%d 座 ｜ 活躍訂單 %d/%d 單（餘 %d 槽 ｜ 他號佔 %d 單）" % [
		int(ov.get("building_count", 0)),
		int(ov.get("slipways", 1)),
		int(ov.get("active_order_count", 0)),
		int(ov.get("max_active_orders", 2)),
		int(ov.get("free_order_slots", 0)),
		int(ov.get("other_active_orders_count", 0)),
	]

	var cat_rows: Array = ov.get("catalog_rows", []) as Array
	var new_cat_keys: Array = []
	for r_v in cat_rows:
		new_cat_keys.append(String((r_v as Dictionary).get("ship_type_id", "")))

	if new_cat_keys != _catalog_keys or _catalog_cards.is_empty():
		_clear_children(_catalog_list_box)
		_catalog_buttons.clear()
		_catalog_cards.clear()
		_catalog_keys = new_cat_keys.duplicate()
		for r_v in cat_rows:
			var r: Dictionary = r_v
			var stid: String = String(r.get("ship_type_id", ""))
			var can_ord: bool = bool(r.get("can_order", false))

			var card := PanelContainer.new()
			card.name = "ShipCatalogRow_%s" % stid
			card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 8, can_ord))
			_catalog_list_box.add_child(card)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 10)
			card.add_child(hb)

			var icon_slot := PanelContainer.new()
			icon_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			_tb.style_good_icon_slot(icon_slot, 3)
			hb.add_child(icon_slot)

			var s_ico := TextureRect.new()
			s_ico.texture = _assets.get_ship_texture(stid)
			s_ico.custom_minimum_size = Vector2(CATALOG_SHIP_ICON_PX, CATALOG_SHIP_ICON_PX)
			s_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			s_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon_slot.add_child(s_ico)

			var info_vb := VBoxContainer.new()
			info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			info_vb.add_theme_constant_override("separation", 3)
			hb.add_child(info_vb)

			var top_r := HBoxContainer.new()
			top_r.add_theme_constant_override("separation", 6)
			info_vb.add_child(top_r)

			var nm_lbl := Label.new()
			nm_lbl.text = String(r.get("name_zh", stid))
			nm_lbl.add_theme_font_override("font", _tb.bold_font())
			nm_lbl.add_theme_font_size_override("font_size", 15)
			nm_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			top_r.add_child(nm_lbl)

			var role_seal := _tb.make_seal_stamp(
				"戰" if String(r.get("ship_role", "")) == "warship" else ("武" if String(r.get("ship_role", "")) == "armed_trade" else "商"),
				"vermilion" if String(r.get("ship_role", "")) == "warship" else "bronze",
				18
			)
			top_r.add_child(role_seal)

			var tag_lbl := Label.new()
			tag_lbl.add_theme_font_size_override("font_size", 12)
			top_r.add_child(tag_lbl)

			var spec_lbl := Label.new()
			spec_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			spec_lbl.add_theme_font_size_override("font_size", 12)
			spec_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_numeric_font(spec_lbl)
			info_vb.add_child(spec_lbl)

			var mat_lbl := Label.new()
			mat_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			mat_lbl.add_theme_font_size_override("font_size", 12)
			mat_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(mat_lbl)
			info_vb.add_child(mat_lbl)

			var blk_lbl := Label.new()
			blk_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			blk_lbl.add_theme_font_size_override("font_size", 12)
			blk_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			_tb.apply_numeric_font(blk_lbl)
			info_vb.add_child(blk_lbl)

			var act_vb := VBoxContainer.new()
			act_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			act_vb.add_theme_constant_override("separation", 4)
			hb.add_child(act_vb)

			var px_lbl := Label.new()
			px_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			px_lbl.add_theme_font_size_override("font_size", 14)
			px_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(px_lbl)
			act_vb.add_child(px_lbl)

			var btn_ord := Button.new()
			btn_ord.name = "BtnOrderShip_%s" % stid
			btn_ord.text = "預付訂造"
			btn_ord.custom_minimum_size = Vector2(104.0, 32.0)
			btn_ord.add_theme_font_size_override("font_size", 13)
			if can_ord:
				_tb.style_primary_button(btn_ord, [10, 4], "regular")
			else:
				_tb.style_secondary_button(btn_ord, [10, 4], "regular")
			var captured_stid: String = stid
			btn_ord.pressed.connect(func() -> void: order_ship(captured_stid))
			act_vb.add_child(btn_ord)
			_catalog_buttons[stid] = btn_ord
			_catalog_cards[stid] = {
				"card": card,
				"nm_lbl": nm_lbl,
				"tag_lbl": tag_lbl,
				"spec_lbl": spec_lbl,
				"mat_lbl": mat_lbl,
				"blk_lbl": blk_lbl,
				"px_lbl": px_lbl,
				"btn_ord": btn_ord,
				"last_can_ord": can_ord,
			}

	for r_v2 in cat_rows:
		var r2: Dictionary = r_v2
		var stid2: String = String(r2.get("ship_type_id", ""))
		var can_ord2: bool = bool(r2.get("can_order", false))
		var cr: Dictionary = _catalog_cards[stid2]
		if bool(cr["last_can_ord"]) != can_ord2:
			cr["last_can_ord"] = can_ord2
			(cr["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 8, can_ord2))
			var bo2: Button = cr["btn_ord"]
			if can_ord2:
				_tb.style_primary_button(bo2, [10, 4], "regular")
			else:
				_tb.style_secondary_button(bo2, [10, 4], "regular")
		(cr["nm_lbl"] as Label).text = String(r2.get("name_zh", stid2))
		var tag2: Label = cr["tag_lbl"]
		tag2.text = "%s · %s" % [String(r2.get("role_zh", "")), String(r2.get("draft_zh", ""))]
		tag2.add_theme_color_override("font_color", _assets.color_of("loss_red") if String(r2.get("draft_class", "")) == "deep" else _assets.color_of("profit_green"))
		(cr["spec_lbl"] as Label).text = "艙容 %s 格 ｜ 航速 %s ｜ 水手 %d-%d 人 ｜ 耐久 %s ｜ 火炮 %d 門 ｜ 工期 %d 天" % [
			String(r2.get("cargo_cap_text", "0")),
			String(r2.get("speed_text", "0")),
			int(r2.get("min_crew", 0)),
			int(r2.get("max_crew", 0)),
			String(r2.get("max_hull_text", "0")),
			int(r2.get("cannons", 0)),
			int(r2.get("total_build_days", 0)),
		]
		(cr["mat_lbl"] as Label).text = "需料：%s" % String(r2.get("materials_summary", ""))
		var block_txt2: String = String(r2.get("block_reason", ""))
		var blk2: Label = cr["blk_lbl"]
		blk2.visible = not block_txt2.is_empty()
		blk2.text = block_txt2
		(cr["px_lbl"] as Label).text = String(r2.get("prepaid_price_text", "0.00 兩"))
		(cr["btn_ord"] as Button).disabled = not can_ord2

	var p_orders: Array = ov.get("player_orders", []) as Array
	var claim_targets: Array = ov.get("claim_target_fleets", []) as Array
	var new_o_keys: Array = []
	for o_v in p_orders:
		var od: Dictionary = o_v
		new_o_keys.append("%s:%d" % [String(od.get("order_id", "")), (od.get("material_rows", []) as Array).size()])

	if new_o_keys.is_empty():
		if not _order_keys.is_empty() or _orders_list_box.get_child_count() == 0:
			_clear_children(_orders_list_box)
			_order_cards.clear()
			_cancel_order_buttons.clear()
			_claim_new_buttons.clear()
			_claim_into_buttons.clear()
			_claim_target_opts.clear()
			_order_row_cards.clear()
			_order_keys = []
			var empty_p := PanelContainer.new()
			empty_p.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(16, 14, false))
			_orders_list_box.add_child(empty_p)
			var elbl := Label.new()
			elbl.text = "本港目前尚無本號造船訂單，可於左側挑選合資格船型預付訂造。"
			elbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			elbl.add_theme_font_size_override("font_size", 13)
			elbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			empty_p.add_child(elbl)
		return

	if new_o_keys != _order_keys or _order_row_cards.is_empty():
		_clear_children(_orders_list_box)
		_order_cards.clear()
		_cancel_order_buttons.clear()
		_claim_new_buttons.clear()
		_claim_into_buttons.clear()
		_claim_target_opts.clear()
		_order_row_cards.clear()
		_order_keys = new_o_keys.duplicate()
		for o_v in p_orders:
			var o: Dictionary = o_v
			var oid: String = String(o.get("order_id", ""))
			var can_claim: bool = bool(o.get("can_claim", false))

			var card := PanelContainer.new()
			card.name = "PlayerOrderCard_%s" % oid
			card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 8, can_claim))
			_orders_list_box.add_child(card)
			_order_cards[oid] = card

			var vb := VBoxContainer.new()
			vb.add_theme_constant_override("separation", 5)
			card.add_child(vb)

			var h_row := HBoxContainer.new()
			h_row.add_theme_constant_override("separation", 6)
			vb.add_child(h_row)

			var ttl_lbl := Label.new()
			ttl_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl_lbl.add_theme_font_override("font", _tb.bold_font())
			ttl_lbl.add_theme_font_size_override("font_size", 14)
			ttl_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(ttl_lbl)
			h_row.add_child(ttl_lbl)

			var st_lbl := Label.new()
			st_lbl.add_theme_font_override("font", _tb.bold_font())
			st_lbl.add_theme_font_size_override("font_size", 13)
			h_row.add_child(st_lbl)

			var money_lbl := Label.new()
			money_lbl.add_theme_font_size_override("font_size", 12)
			money_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(money_lbl)
			vb.add_child(money_lbl)

			var mat_rows_c: Array = []
			for _mr_v in (o.get("material_rows", []) as Array):
				var m_vb := VBoxContainer.new()
				m_vb.add_theme_constant_override("separation", 2)
				vb.add_child(m_vb)

				var mr_hb := HBoxContainer.new()
				mr_hb.add_theme_constant_override("separation", 6)
				m_vb.add_child(mr_hb)

				var mg_lbl := Label.new()
				mg_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				mg_lbl.add_theme_font_size_override("font_size", 12)
				mg_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				mr_hb.add_child(mg_lbl)

				var mq_lbl := Label.new()
				mq_lbl.add_theme_font_size_override("font_size", 12)
				mq_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				_tb.apply_numeric_font(mq_lbl)
				mr_hb.add_child(mq_lbl)

				var m_fill: ColorRect = _make_progress_bar_ref(m_vb, 0, _assets.color_of("bronze_gold"))
				mat_rows_c.append({"mg_lbl": mg_lbl, "mq_lbl": mq_lbl, "m_fill": m_fill})

			var bld_wrap := VBoxContainer.new()
			bld_wrap.add_theme_constant_override("separation", 3)
			vb.add_child(bld_wrap)
			var b_lbl := Label.new()
			b_lbl.add_theme_font_size_override("font_size", 12)
			b_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(b_lbl)
			bld_wrap.add_child(b_lbl)
			var b_fill: ColorRect = _make_progress_bar_ref(bld_wrap, 0, _assets.color_of("bronze_gold"))

			var footer_hb := HBoxContainer.new()
			footer_hb.add_theme_constant_override("separation", 6)
			vb.add_child(footer_hb)

			var claim_hb := HBoxContainer.new()
			claim_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			claim_hb.add_theme_constant_override("separation", 6)
			footer_hb.add_child(claim_hb)

			var btn_new := Button.new()
			btn_new.name = "BtnClaimNewFleet_%s" % oid
			btn_new.text = "獨立成隊領船"
			btn_new.custom_minimum_size = Vector2(118.0, 30.0)
			btn_new.add_theme_font_size_override("font_size", 12)
			_tb.style_primary_button(btn_new, [10, 4], "compact")
			var cap_oid1: String = oid
			btn_new.pressed.connect(func() -> void: claim_order(cap_oid1, null))
			claim_hb.add_child(btn_new)

			var opt_t := OptionButton.new()
			opt_t.name = "OptClaimTarget_%s" % oid
			opt_t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			opt_t.custom_minimum_size = Vector2(110.0, 30.0)
			opt_t.add_theme_font_size_override("font_size", 12)
			_tb.style_compact_secondary_button(opt_t, [8, 2])
			_tb.apply_numeric_font(opt_t)
			claim_hb.add_child(opt_t)

			var btn_into := Button.new()
			btn_into.name = "BtnClaimIntoFleet_%s" % oid
			btn_into.text = "併入停泊船隊"
			btn_into.custom_minimum_size = Vector2(112.0, 30.0)
			btn_into.add_theme_font_size_override("font_size", 12)
			_tb.style_secondary_button(btn_into, [10, 4], "compact")
			var cap_oid2: String = oid
			btn_into.pressed.connect(func() -> void:
				var sel_idx: int = opt_t.selected
				var tfid: String = String(opt_t.get_item_metadata(sel_idx)) if sel_idx >= 0 and not opt_t.disabled else ""
				claim_order(cap_oid2, tfid)
			)
			claim_hb.add_child(btn_into)

			var btn_cxl := Button.new()
			btn_cxl.name = "BtnCancelOrder_%s" % oid
			btn_cxl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_cxl.custom_minimum_size = Vector2(0.0, 30.0)
			btn_cxl.add_theme_font_size_override("font_size", 12)
			_tb.style_danger_button(btn_cxl, [10, 4], "compact")
			_tb.apply_numeric_font(btn_cxl)
			var cap_oid3: String = oid
			btn_cxl.pressed.connect(func() -> void: cancel_order(cap_oid3))
			footer_hb.add_child(btn_cxl)

			var blk_cxl := Label.new()
			blk_cxl.add_theme_font_size_override("font_size", 12)
			blk_cxl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			footer_hb.add_child(blk_cxl)

			_order_row_cards[oid] = {
				"card": card,
				"ttl_lbl": ttl_lbl,
				"st_lbl": st_lbl,
				"money_lbl": money_lbl,
				"mat_rows": mat_rows_c,
				"bld_wrap": bld_wrap,
				"b_lbl": b_lbl,
				"b_fill": b_fill,
				"claim_hb": claim_hb,
				"btn_new": btn_new,
				"opt_t": opt_t,
				"btn_into": btn_into,
				"btn_cxl": btn_cxl,
				"blk_cxl": blk_cxl,
				"last_can_claim": can_claim,
			}

	var ct_entries: Array = []
	for ct_v in claim_targets:
		var ct: Dictionary = ct_v
		ct_entries.append({
			"meta": String(ct["fleet_id"]),
			"label": "%s (%d艘)" % [String(ct["display_name"]), int(ct["ship_count"])],
			"disabled": false,
		})

	for o_v2 in p_orders:
		var o2: Dictionary = o_v2
		var oid2: String = String(o2.get("order_id", ""))
		var can_claim2: bool = bool(o2.get("can_claim", false))
		var can_cancel2: bool = bool(o2.get("can_cancel", false))
		var o_status2: String = String(o2.get("status", ""))
		var oc: Dictionary = _order_row_cards[oid2]

		if bool(oc["last_can_claim"]) != can_claim2:
			oc["last_can_claim"] = can_claim2
			(oc["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(10, 8, can_claim2))

		(oc["ttl_lbl"] as Label).text = "%s · %s" % [oid2, String(o2.get("ship_type_name_zh", ""))]
		var st_lbl2: Label = oc["st_lbl"]
		st_lbl2.text = String(o2.get("status_label", o_status2))
		st_lbl2.add_theme_color_override("font_color", _assets.color_of("profit_green") if can_claim2 else _assets.color_of("bronze_dark"))

		var m_str: String = "已付訂金：%s ｜ 已購料：%s" % [
			String(o2.get("prepaid_price_text", "0.00 兩")),
			String(o2.get("spent_material_cost_text", "0.00 兩")),
		]
		if bool(o2.get("has_escalated", false)):
			m_str += " ｜ 已觸發急單追價"
		(oc["money_lbl"] as Label).text = m_str

		var mats2: Array = o2.get("material_rows", []) as Array
		var m_rows2: Array = oc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrc: Dictionary = m_rows2[mi]
			(mrc["mg_lbl"] as Label).text = String(mr2.get("name_zh", ""))
			(mrc["mq_lbl"] as Label).text = "%s / %s 件（急單 %s）" % [
				String(mr2.get("received_text", "0")),
				String(mr2.get("required_text", "0")),
				String(mr2.get("buy_order_price_text", "—")),
			]
			var m_bp2: int = int(mr2.get("ratio_bp", 0))
			var mf2: ColorRect = mrc["m_fill"]
			mf2.anchor_right = float(clampi(m_bp2, 0, 10000)) / BASIS_POINTS_DEN_F
			mf2.color = _assets.color_of("profit_green") if m_bp2 >= 10000 else _assets.color_of("bronze_gold")

		var is_bld: bool = (o_status2 == Shipbuilding.STATUS_BUILDING)
		(oc["bld_wrap"] as VBoxContainer).visible = is_bld
		if is_bld:
			(oc["b_lbl"] as Label).text = "船台建造倒數：尚餘 %d / %d 天竣工" % [
				int(o2.get("remaining_build_days", 0)),
				int(o2.get("total_build_days", 1)),
			]
			(oc["b_fill"] as ColorRect).anchor_right = float(clampi(int(o2.get("build_progress_bp", 0)), 0, 10000)) / BASIS_POINTS_DEN_F

		var claim_hb2: HBoxContainer = oc["claim_hb"]
		var btn_cxl2: Button = oc["btn_cxl"]
		var blk_cxl2: Label = oc["blk_cxl"]
		claim_hb2.visible = can_claim2
		btn_cxl2.visible = (not can_claim2) and can_cancel2
		blk_cxl2.visible = (not can_claim2) and (not can_cancel2)

		if can_claim2:
			var opt_t2: OptionButton = oc["opt_t"]
			var prev_ct: String = _selected_opt_meta(opt_t2)
			ThemeBuilder.sync_option_button_items(opt_t2, ct_entries, prev_ct, "本港無可併入船隊")
			var btn_into2: Button = oc["btn_into"]
			btn_into2.disabled = claim_targets.is_empty()
			_claim_new_buttons[oid2] = oc["btn_new"]
			_claim_into_buttons[oid2] = btn_into2
			_claim_target_opts[oid2] = opt_t2
			_cancel_order_buttons.erase(oid2)
		elif can_cancel2:
			btn_cxl2.text = "取消退單（預估退 %s）" % String(o2.get("refund_est_text", "0.00 兩"))
			_cancel_order_buttons[oid2] = btn_cxl2
			_claim_new_buttons.erase(oid2)
			_claim_into_buttons.erase(oid2)
			_claim_target_opts.erase(oid2)
		else:
			blk_cxl2.text = String(o2.get("cancel_block_reason", ""))
			_cancel_order_buttons.erase(oid2)
			_claim_new_buttons.erase(oid2)
			_claim_into_buttons.erase(oid2)
			_claim_target_opts.erase(oid2)


func _render_page_fleet_ops() -> void:
	var ops: Dictionary = _session.build_shipyard_fleet_ops_data(_city_id, _selected_fleet_id)
	_last_ops_data = ops
	var docked: Array = ops.get("docked_fleets", []) as Array
	var has_fleets: bool = not docked.is_empty()
	_fleet_ops_empty_box.visible = not has_fleets
	_fleet_ops_body.visible = has_fleets

	if not has_fleets:
		return

	_selected_fleet_id = String(ops.get("selected_fleet_id", ""))
	var sel: Dictionary = ops.get("selected_fleet", {}) as Dictionary
	var other_targets: Array = ops.get("other_docked_targets", []) as Array

	var new_fk: Array = []
	for fl_v in docked:
		new_fk.append(String((fl_v as Dictionary).get("fleet_id", "")))

	if new_fk != _ops_fleet_keys or _ops_fleet_rows.is_empty():
		_clear_children(_ops_fleet_switcher_box)
		_ops_fleet_buttons.clear()
		_ops_fleet_rows.clear()
		_ops_fleet_keys = new_fk.duplicate()
		for fl_v in docked:
			var fl_d: Dictionary = fl_v
			var fid: String = String(fl_d.get("fleet_id", ""))
			var is_sel: bool = (fid == _selected_fleet_id)
			var btn_f := Button.new()
			btn_f.name = "BtnOpsFleet_%s" % fid
			btn_f.custom_minimum_size = Vector2(0.0, 28.0)
			btn_f.add_theme_font_size_override("font_size", 12)
			_tb.apply_numeric_font(btn_f)
			if is_sel:
				_tb.style_compact_active_subtab(btn_f, [10, 3])
			else:
				_tb.style_compact_inactive_subtab(btn_f, [10, 3])
			var cap_fid: String = fid
			btn_f.pressed.connect(func() -> void:
				_selected_fleet_id = cap_fid
				fleet_selection_sync_requested.emit(cap_fid)
				refresh()
			)
			_ops_fleet_switcher_box.add_child(btn_f)
			_ops_fleet_buttons[fid] = btn_f
			_ops_fleet_rows[fid] = {"btn": btn_f, "last_sel": is_sel}

	for fl_v2 in docked:
		var fl_d2: Dictionary = fl_v2
		var fid2: String = String(fl_d2.get("fleet_id", ""))
		var is_sel2: bool = (fid2 == _selected_fleet_id)
		var fr: Dictionary = _ops_fleet_rows[fid2]
		var bf2: Button = fr["btn"]
		bf2.text = "%s (%d艘)" % [String(fl_d2.get("display_name", fid2)), int(fl_d2.get("ship_count", 0))]
		if bool(fr["last_sel"]) != is_sel2:
			fr["last_sel"] = is_sel2
			if is_sel2:
				_tb.style_compact_active_subtab(bf2, [10, 3])
			else:
				_tb.style_compact_inactive_subtab(bf2, [10, 3])

	_ops_selected_summary_lbl.text = "%s ｜ 整體耐久 %s ｜ 貨艙 %s / %s 格 (%s) ｜ %s" % [
		String(sel.get("display_name", "")),
		String(sel.get("hull_pct_text", "100%")),
		String(sel.get("cargo_used_text", "0.0")),
		String(sel.get("cargo_cap_text", "0")),
		String(sel.get("cargo_fill_text", "0%")),
		String(sel.get("cooldown_text", "")),
	]

	var ships_arr: Array = sel.get("ships", []) as Array
	var new_sk: Array = []
	for sh_v in ships_arr:
		new_sk.append(String((sh_v as Dictionary).get("ship_id", "")))

	if new_sk != _ops_ship_keys or _ops_ship_rows.is_empty():
		_clear_children(_ops_ships_box)
		_clear_children(_ops_reorg_ships_box)
		_split_buttons.clear()
		_transfer_buttons.clear()
		_ops_ship_rows.clear()
		_ops_reorg_rows.clear()
		_ops_ship_keys = new_sk.duplicate()
		for sh_v in ships_arr:
			var sh: Dictionary = sh_v
			var sid: String = String(sh.get("ship_id", ""))
			var stid: String = String(sh.get("ship_type_id", ""))

			var row_p := PanelContainer.new()
			row_p.name = "ShipOpsRow_%s" % sid
			row_p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			row_p.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(8, 6, false))
			_ops_ships_box.add_child(row_p)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 8)
			row_p.add_child(shb)

			var ico := TextureRect.new()
			ico.texture = _assets.get_ship_texture(stid)
			ico.custom_minimum_size = Vector2(OPS_SHIP_ICON_PX, OPS_SHIP_ICON_PX)
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			shb.add_child(ico)

			var svb := VBoxContainer.new()
			svb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			svb.add_theme_constant_override("separation", 3)
			shb.add_child(svb)

			var top_line := HBoxContainer.new()
			top_line.add_theme_constant_override("separation", 6)
			svb.add_child(top_line)

			var snm := Label.new()
			snm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			snm.add_theme_font_override("font", _tb.bold_font())
			snm.add_theme_font_size_override("font_size", 13)
			snm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(snm)
			top_line.add_child(snm)

			var hp_lbl := Label.new()
			hp_lbl.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(hp_lbl)
			top_line.add_child(hp_lbl)

			var stat_lbl := Label.new()
			stat_lbl.add_theme_font_size_override("font_size", 12)
			stat_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(stat_lbl)
			svb.add_child(stat_lbl)

			var hull_fill: ColorRect = _make_progress_bar_ref(svb, 10000, _assets.color_of("hull_green"))
			_ops_ship_rows[sid] = {"snm": snm, "hp_lbl": hp_lbl, "stat_lbl": stat_lbl, "hull_fill": hull_fill}

			var rcard := PanelContainer.new()
			rcard.name = "ShipReorgRow_%s" % sid
			rcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			rcard.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(8, 6, false))
			_ops_reorg_ships_box.add_child(rcard)

			var rhb := HBoxContainer.new()
			rhb.add_theme_constant_override("separation", 6)
			rcard.add_child(rhb)

			var r_vb := VBoxContainer.new()
			r_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			r_vb.add_theme_constant_override("separation", 2)
			rhb.add_child(r_vb)

			var r_nm := Label.new()
			r_nm.add_theme_font_override("font", _tb.bold_font())
			r_nm.add_theme_font_size_override("font_size", 13)
			r_nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(r_nm)
			r_vb.add_child(r_nm)

			var r_sub := Label.new()
			r_sub.add_theme_font_size_override("font_size", 12)
			r_sub.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(r_sub)
			r_vb.add_child(r_sub)

			var btn_sp := Button.new()
			btn_sp.name = "BtnSplitShip_%s" % sid
			btn_sp.text = "拆出獨立新隊"
			btn_sp.custom_minimum_size = Vector2(106.0, 30.0)
			btn_sp.add_theme_font_size_override("font_size", 12)
			_tb.style_secondary_button(btn_sp, [8, 3], "compact")
			var cap_sid_sp: String = sid
			btn_sp.pressed.connect(func() -> void: split_ship(_selected_fleet_id, cap_sid_sp))
			rhb.add_child(btn_sp)
			_split_buttons[sid] = btn_sp

			var btn_tr := Button.new()
			btn_tr.name = "BtnTransferShip_%s" % sid
			btn_tr.text = "調撥至目標船隊"
			btn_tr.custom_minimum_size = Vector2(118.0, 30.0)
			btn_tr.add_theme_font_size_override("font_size", 12)
			_tb.style_secondary_button(btn_tr, [8, 3], "compact")
			var cap_sid_tr: String = sid
			btn_tr.pressed.connect(func() -> void:
				var s_idx: int = _opt_transfer_target.selected
				var tfid: String = String(_opt_transfer_target.get_item_metadata(s_idx)) if s_idx >= 0 and not _opt_transfer_target.disabled else ""
				transfer_ship(_selected_fleet_id, tfid, cap_sid_tr)
			)
			rhb.add_child(btn_tr)
			_transfer_buttons[sid] = btn_tr
			_ops_reorg_rows[sid] = {"r_nm": r_nm, "r_sub": r_sub, "btn_sp": btn_sp, "btn_tr": btn_tr, "last_can_tr": -1}

	var r_spec: Dictionary = sel.get("repair_spec", {}) as Dictionary
	_btn_ops_repair.text = String(r_spec.get("label", "滿耐久"))
	_btn_ops_repair.disabled = not bool(r_spec.get("enabled", false))
	_tb.apply_numeric_font(_btn_ops_repair)
	if bool(r_spec.get("is_danger", false)):
		_tb.style_danger_button(_btn_ops_repair, [12, 4], "regular")
	elif bool(r_spec.get("enabled", false)):
		_tb.style_primary_button(_btn_ops_repair, [12, 4], "regular")
	else:
		_tb.style_secondary_button(_btn_ops_repair, [12, 4], "regular")

	# 右欄：目標船隊下拉與單艦拆／轉操作
	var target_entries: Array = []
	var valid_target_count: int = 0
	var first_usable_meta: String = ""
	var prev_tr_meta: String = _selected_opt_meta(_opt_transfer_target)
	var prev_mg_meta: String = _selected_opt_meta(_opt_merge_target)
	var tr_still_usable: bool = false
	var mg_still_usable: bool = false
	for td_v in other_targets:
		var td: Dictionary = td_v
		var t_fid: String = String(td.get("fleet_id", ""))
		var t_rec: bool = bool(td.get("can_receive", false))
		var lbl_txt: String = "%s (%d艘·餘艙 %s)" % [
			String(td.get("display_name", t_fid)),
			int(td.get("ship_count", 0)),
			String(td.get("remaining_cargo_space_text", "0")),
		]
		if not t_rec:
			lbl_txt += " [維修中]"
		else:
			valid_target_count += 1
			if first_usable_meta.is_empty():
				first_usable_meta = t_fid
			if t_fid == prev_tr_meta:
				tr_still_usable = true
			if t_fid == prev_mg_meta:
				mg_still_usable = true
		target_entries.append({"meta": t_fid, "label": lbl_txt, "disabled": not t_rec})

	var pick_tr: String = prev_tr_meta if tr_still_usable else first_usable_meta
	var pick_mg: String = prev_mg_meta if mg_still_usable else first_usable_meta
	ThemeBuilder.sync_option_button_items(_opt_transfer_target, target_entries, pick_tr, "本港無其他停泊我方船隊")
	ThemeBuilder.sync_option_button_items(_opt_merge_target, target_entries, pick_mg, "本港無其他停泊我方船隊")
	if valid_target_count <= 0:
		_opt_transfer_target.disabled = true
		_opt_merge_target.disabled = true

	var can_reorg: bool = bool(sel.get("can_reorganize", false))
	var can_split: bool = bool(sel.get("can_split", false))
	var can_transfer: bool = can_reorg and valid_target_count > 0

	for sh_v2 in ships_arr:
		var sh2: Dictionary = sh_v2
		var sid2: String = String(sh2.get("ship_id", ""))
		var stid2: String = String(sh2.get("ship_type_id", ""))
		var zone2: String = String(sh2.get("hull_zone", "green"))
		var h_col2: Color = _assets.color_of("hull_green") if zone2 == "green" else (_assets.color_of("hull_amber") if zone2 == "amber" else _assets.color_of("hull_red"))

		var sr_c: Dictionary = _ops_ship_rows[sid2]
		(sr_c["snm"] as Label).text = "%s · %s" % [String(sh2.get("type_name_zh", stid2)), sid2]
		var hp_l2: Label = sr_c["hp_lbl"]
		hp_l2.text = String(sh2.get("hull_pct_text", "100%"))
		hp_l2.add_theme_color_override("font_color", h_col2)
		(sr_c["stat_lbl"] as Label).text = "%s ｜ 艙容 %s 格 ｜ 水手 %d/%d ｜ 火炮 %d 門" % [
			String(sh2.get("draft_zh", "")),
			String(sh2.get("cargo_cap_text", "0")),
			int(sh2.get("crew_count", 0)),
			int(sh2.get("max_crew", 0)),
			int(sh2.get("cannons", 0)),
		]
		var hf2: ColorRect = sr_c["hull_fill"]
		var pct_str2: String = _session.format_frac_decimal(sh2.get("hull_bf", []), 3)
		hf2.anchor_right = clampf(pct_str2.to_float(), 0.0, 1.0) if pct_str2.is_valid_float() else 1.0
		hf2.color = h_col2

		var rr_c: Dictionary = _ops_reorg_rows[sid2]
		(rr_c["r_nm"] as Label).text = "%s (%s)" % [String(sh2.get("type_name_zh", "")), sid2]
		(rr_c["r_sub"] as Label).text = "艙容 %s 格 ｜ 耐久 %s" % [String(sh2.get("cargo_cap_text", "0")), String(sh2.get("hull_pct_text", "100%"))]
		(rr_c["btn_sp"] as Button).disabled = not can_split
		var btn_tr2: Button = rr_c["btn_tr"]
		btn_tr2.disabled = not can_transfer
		var tr_flag: int = 1 if can_transfer else 0
		if int(rr_c["last_can_tr"]) != tr_flag:
			rr_c["last_can_tr"] = tr_flag
			if can_transfer:
				_tb.style_primary_button(btn_tr2, [8, 3], "compact")
			else:
				_tb.style_secondary_button(btn_tr2, [8, 3], "compact")

	_btn_merge_fleet.disabled = not can_transfer


func _render_page_projects() -> void:
	var pd: Dictionary = _session.build_port_projects_ui_data(_city_id)
	_last_projects_data = pd
	if pd.is_empty():
		return

	var specs_sum: Dictionary = pd.get("specs_summary", {}) as Dictionary
	var tiers_d: Dictionary = specs_sum.get("tiers", {}) as Dictionary
	var sm: Dictionary = tiers_d.get("small", {}) as Dictionary
	var md: Dictionary = tiers_d.get("medium", {}) as Dictionary
	var lg: Dictionary = tiers_d.get("large", {}) as Dictionary
	var is_deep: bool = String(pd.get("harbor_depth", "")) == "deep"

	if is_deep:
		_proj_infra_depth_lbl.text = "航道水深：深水良港\n深吃水船停泊免收駁船費且免延誤，並已符合擴建大型船廠前提。"
	else:
		_proj_infra_depth_lbl.text = "航道水深：淺水泊港\n深吃水船靠泊須負擔 +%dh 延誤與 %s 駁船費；疏浚為深水港後永久免除。" % [
			int(specs_sum.get("lighterage_extra_hours", 8)),
			String(specs_sum.get("lighterage_fee_text", "0.25 兩/格")),
		]

	_proj_infra_tier_lbl.text = "船廠現況：%s\n規模階梯：小(%d台/%d單) → 中(%d台/%d單) → 大(%d台/%d單)" % [
		String(pd.get("shipyard_tier_zh", "小型船塢")),
		int(sm.get("slipways", 1)),
		int(sm.get("max_active_orders", 2)),
		int(md.get("slipways", 2)),
		int(md.get("max_active_orders", 3)),
		int(lg.get("slipways", 3)),
		int(lg.get("max_active_orders", 5)),
	]

	var projects: Array = pd.get("projects", []) as Array
	var new_pk: Array = []
	for p_v in projects:
		var pr0: Dictionary = p_v
		new_pk.append("%s:%d" % [String(pr0.get("project_type", "")), (pr0.get("materials", []) as Array).size()])

	if new_pk != _proj_keys or _proj_card_caches.is_empty():
		_clear_children(_proj_cards_box)
		_project_cards.clear()
		_project_start_buttons.clear()
		_project_confirm_buttons.clear()
		_project_supply_fleet_buttons.clear()
		_project_supply_wh_buttons.clear()
		_project_supply_fleet_opts.clear()
		_proj_card_caches.clear()
		_proj_keys = new_pk.duplicate()

		for p_v in projects:
			var pr: Dictionary = p_v
			var pt: String = String(pr.get("project_type", ""))
			var st_s: String = String(pr.get("status", ""))
			var is_active_p: bool = (st_s == PortProjects.STATUS_GATHERING_MATERIALS or st_s == PortProjects.STATUS_BUILDING)
			var init_hi: bool = is_active_p or st_s == PortProjects.STATUS_AVAILABLE

			var card := PanelContainer.new()
			card.name = "ProjectCard_%s" % pt
			card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card.size_flags_vertical = Control.SIZE_EXPAND_FILL
			card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, init_hi))
			_proj_cards_box.add_child(card)
			_project_cards[pt] = card

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 7)
			card.add_child(cvb)

			var c_hdr := HBoxContainer.new()
			c_hdr.add_theme_constant_override("separation", 6)
			cvb.add_child(c_hdr)

			var c_ttl := Label.new()
			c_ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			c_ttl.add_theme_font_override("font", _tb.bold_font())
			c_ttl.add_theme_font_size_override("font_size", 16)
			c_ttl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			c_hdr.add_child(c_ttl)

			var st_pill := Label.new()
			st_pill.add_theme_font_override("font", _tb.bold_font())
			st_pill.add_theme_font_size_override("font_size", 12)
			c_hdr.add_child(st_pill)

			var ben_lbl := Label.new()
			ben_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			ben_lbl.add_theme_font_size_override("font_size", 12)
			ben_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(ben_lbl)
			cvb.add_child(ben_lbl)

			var fee_lbl := Label.new()
			fee_lbl.add_theme_font_size_override("font_size", 13)
			fee_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(fee_lbl)
			cvb.add_child(fee_lbl)

			var rule := ColorRect.new()
			rule.custom_minimum_size = Vector2(0.0, 1.0)
			rule.color = _assets.color_of("ledger_rule")
			cvb.add_child(rule)

			var mats_scroll := ScrollContainer.new()
			mats_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
			mats_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
			cvb.add_child(mats_scroll)

			var mats_vb := VBoxContainer.new()
			mats_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			mats_vb.add_theme_constant_override("separation", 6)
			mats_scroll.add_child(mats_vb)

			var mat_rows_c: Array = []
			for mr_v in (pr.get("materials", []) as Array):
				var mr: Dictionary = mr_v
				var gid: String = String(mr.get("good_id", ""))
				var m_row_vb := VBoxContainer.new()
				m_row_vb.add_theme_constant_override("separation", 2)
				mats_vb.add_child(m_row_vb)

				var top_m := HBoxContainer.new()
				top_m.add_theme_constant_override("separation", 6)
				m_row_vb.add_child(top_m)

				var g_slot := PanelContainer.new()
				_tb.style_good_icon_slot(g_slot, 2)
				top_m.add_child(g_slot)
				var g_ico := TextureRect.new()
				g_ico.texture = _assets.get_good_texture(gid)
				g_ico.custom_minimum_size = Vector2(PROJ_GOOD_ICON_PX, PROJ_GOOD_ICON_PX)
				g_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				g_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				g_slot.add_child(g_ico)

				var g_nm := Label.new()
				g_nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				g_nm.add_theme_font_size_override("font_size", 13)
				g_nm.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				top_m.add_child(g_nm)

				var g_q := Label.new()
				g_q.add_theme_font_size_override("font_size", 13)
				g_q.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
				_tb.apply_bold_numeric_font(g_q)
				top_m.add_child(g_q)

				var m_fill: ColorRect = _make_progress_bar_ref(m_row_vb, 0, _assets.color_of("bronze_gold"))

				var px_line := Label.new()
				px_line.add_theme_font_size_override("font_size", 11)
				px_line.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
				_tb.apply_numeric_font(px_line)
				m_row_vb.add_child(px_line)
				mat_rows_c.append({"g_nm": g_nm, "g_q": g_q, "m_fill": m_fill, "px_line": px_line})

			var act_vb := VBoxContainer.new()
			act_vb.add_theme_constant_override("separation", 6)
			cvb.add_child(act_vb)

			var state_d: Dictionary = {
				"pt": pt,
				"pid": String(pr.get("project_id", "")),
				"last_hi": init_hi,
				"last_can_start": -1,
				"last_has_fl": -1,
				"last_wh_ok": -1,
			}

			# Sub-branch 1: STATUS_AVAILABLE (Confirm)
			var box_confirm := VBoxContainer.new()
			box_confirm.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_confirm)
			var c_lbl := Label.new()
			c_lbl.add_theme_font_override("font", _tb.bold_font())
			c_lbl.add_theme_font_size_override("font_size", 12)
			c_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			_tb.apply_bold_numeric_font(c_lbl)
			box_confirm.add_child(c_lbl)
			var c_hb := HBoxContainer.new()
			c_hb.add_theme_constant_override("separation", 6)
			box_confirm.add_child(c_hb)
			var btn_ok := Button.new()
			btn_ok.name = "BtnConfirmStartProject_%s" % pt
			btn_ok.text = "確認立項扣款"
			btn_ok.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_ok.custom_minimum_size = Vector2(0.0, 34.0)
			btn_ok.add_theme_font_size_override("font_size", 13)
			_tb.style_primary_button(btn_ok, [10, 4], "regular")
			var cap_pt_ok: String = pt
			btn_ok.pressed.connect(func() -> void: start_port_project_direct(cap_pt_ok))
			c_hb.add_child(btn_ok)
			var btn_no := Button.new()
			btn_no.name = "BtnCancelStartProject_%s" % pt
			btn_no.text = "取消"
			btn_no.custom_minimum_size = Vector2(74.0, 34.0)
			btn_no.add_theme_font_size_override("font_size", 13)
			_tb.style_secondary_button(btn_no, [10, 4], "regular")
			btn_no.pressed.connect(func() -> void:
				_pending_confirm_project_type = ""
				refresh()
			)
			c_hb.add_child(btn_no)

			# Sub-branch 2: STATUS_AVAILABLE (Start)
			var box_start := VBoxContainer.new()
			box_start.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_start)
			var btn_st := Button.new()
			btn_st.name = "BtnStartProject_%s" % pt
			btn_st.custom_minimum_size = Vector2(0.0, 36.0)
			btn_st.add_theme_font_size_override("font_size", 13)
			_tb.apply_numeric_font(btn_st)
			var cap_pt_st: String = pt
			btn_st.pressed.connect(func() -> void:
				_pending_confirm_project_type = cap_pt_st
				refresh()
			)
			box_start.add_child(btn_st)
			var no_cash := Label.new()
			no_cash.text = "庫銀不足，無法繳納立項規費"
			no_cash.add_theme_font_size_override("font_size", 12)
			no_cash.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			box_start.add_child(no_cash)

			# Sub-branch 3: STATUS_LOCKED_PREREQ
			var box_locked := VBoxContainer.new()
			box_locked.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_locked)
			var btn_lk := Button.new()
			btn_lk.name = "BtnStartProject_%s" % pt
			btn_lk.text = "前置條件未滿"
			btn_lk.disabled = true
			btn_lk.custom_minimum_size = Vector2(0.0, 34.0)
			btn_lk.add_theme_font_size_override("font_size", 13)
			_tb.style_secondary_button(btn_lk, [10, 4], "regular")
			box_locked.add_child(btn_lk)
			var lk_lbl := Label.new()
			lk_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			lk_lbl.add_theme_font_size_override("font_size", 12)
			lk_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			box_locked.add_child(lk_lbl)

			# Sub-branch 4: STATUS_GATHERING_MATERIALS
			var box_gather := VBoxContainer.new()
			box_gather.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_gather)
			var opt_f := OptionButton.new()
			opt_f.name = "OptSupplyFleet_%s" % pt
			opt_f.custom_minimum_size = Vector2(0.0, 30.0)
			opt_f.add_theme_font_size_override("font_size", 12)
			_tb.style_compact_secondary_button(opt_f, [8, 2])
			_tb.apply_numeric_font(opt_f)
			box_gather.add_child(opt_f)
			var sup_hb := HBoxContainer.new()
			sup_hb.add_theme_constant_override("separation", 6)
			box_gather.add_child(sup_hb)
			var btn_sf := Button.new()
			btn_sf.name = "BtnSupplyFromFleet_%s" % pt
			btn_sf.text = "船艙免稅投料"
			btn_sf.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_sf.custom_minimum_size = Vector2(0.0, 32.0)
			btn_sf.add_theme_font_size_override("font_size", 12)
			_tb.style_secondary_button(btn_sf, [8, 3], "compact")
			btn_sf.pressed.connect(func() -> void:
				var sel_i: int = opt_f.selected
				var sel_fid: String = String(opt_f.get_item_metadata(sel_i)) if sel_i >= 0 and not opt_f.disabled else ""
				supply_project_from_fleet(String(state_d["pid"]), sel_fid)
			)
			sup_hb.add_child(btn_sf)
			var btn_sw := Button.new()
			btn_sw.name = "BtnSupplyFromWh_%s" % pt
			btn_sw.text = "商棧免稅投料"
			btn_sw.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_sw.custom_minimum_size = Vector2(0.0, 32.0)
			btn_sw.add_theme_font_size_override("font_size", 12)
			_tb.style_secondary_button(btn_sw, [8, 3], "compact")
			btn_sw.pressed.connect(func() -> void: supply_project_from_warehouse(String(state_d["pid"])))
			sup_hb.add_child(btn_sw)
			var wh_hint := Label.new()
			wh_hint.add_theme_font_size_override("font_size", 11)
			wh_hint.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			box_gather.add_child(wh_hint)

			# Sub-branch 5: STATUS_BUILDING
			var box_building := VBoxContainer.new()
			box_building.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_building)
			var bld_lbl := Label.new()
			bld_lbl.add_theme_font_override("font", _tb.bold_font())
			bld_lbl.add_theme_font_size_override("font_size", 13)
			bld_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_bold_numeric_font(bld_lbl)
			box_building.add_child(bld_lbl)
			var bld_fill: ColorRect = _make_progress_bar_ref(box_building, 0, _assets.color_of("bronze_gold"))

			# Sub-branch 6: STATUS_COMPLETED
			var box_done := VBoxContainer.new()
			box_done.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_done)
			var done_plaque := PanelContainer.new()
			done_plaque.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(8, 6, true))
			box_done.add_child(done_plaque)
			var done_lbl := Label.new()
			done_lbl.text = "工程已竣工並永久生效"
			done_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			done_lbl.add_theme_font_override("font", _tb.bold_font())
			done_lbl.add_theme_font_size_override("font_size", 13)
			done_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
			done_plaque.add_child(done_lbl)

			_proj_card_caches[pt] = {
				"card": card,
				"c_ttl": c_ttl,
				"st_pill": st_pill,
				"ben_lbl": ben_lbl,
				"fee_lbl": fee_lbl,
				"mat_rows": mat_rows_c,
				"state": state_d,
				"box_confirm": box_confirm,
				"c_lbl": c_lbl,
				"btn_ok": btn_ok,
				"box_start": box_start,
				"btn_st": btn_st,
				"no_cash": no_cash,
				"box_locked": box_locked,
				"btn_lk": btn_lk,
				"lk_lbl": lk_lbl,
				"box_gather": box_gather,
				"opt_f": opt_f,
				"btn_sf": btn_sf,
				"btn_sw": btn_sw,
				"wh_hint": wh_hint,
				"box_building": box_building,
				"bld_lbl": bld_lbl,
				"bld_fill": bld_fill,
				"box_done": box_done,
			}

	for p_v2 in projects:
		var pr2: Dictionary = p_v2
		var pt2: String = String(pr2.get("project_type", ""))
		var pid2: String = String(pr2.get("project_id", ""))
		var st_s2: String = String(pr2.get("status", ""))
		var is_active2: bool = (st_s2 == PortProjects.STATUS_GATHERING_MATERIALS or st_s2 == PortProjects.STATUS_BUILDING)
		var is_done2: bool = (st_s2 == PortProjects.STATUS_COMPLETED)
		var want_hi: bool = is_active2 or st_s2 == PortProjects.STATUS_AVAILABLE

		var pc: Dictionary = _proj_card_caches[pt2]
		var st_d: Dictionary = pc["state"]
		st_d["pid"] = pid2

		if bool(st_d["last_hi"]) != want_hi:
			st_d["last_hi"] = want_hi
			(pc["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, want_hi))

		(pc["c_ttl"] as Label).text = String(pr2.get("display_name_zh", pt2))
		var st_pill2: Label = pc["st_pill"]
		st_pill2.text = String(pr2.get("status_label", st_s2))
		var st_col2: Color = _assets.color_of("profit_green") if is_done2 else (_assets.color_of("bronze_dark") if st_s2 != PortProjects.STATUS_LOCKED_PREREQ else _assets.color_of("secondary_ink"))
		st_pill2.add_theme_color_override("font_color", st_col2)
		(pc["ben_lbl"] as Label).text = String(pr2.get("benefit_summary", ""))
		var spon_lbl2: String = String(pr2.get("sponsor_label", ""))
		(pc["fee_lbl"] as Label).text = "立項規費：%s ｜ 固定工期：%d 天%s" % [
			String(pr2.get("cash_fee_text", "0.00 兩")),
			int(pr2.get("build_days", 1)),
			(" ｜ " + spon_lbl2) if not spon_lbl2.is_empty() else "",
		]

		var mats2: Array = pr2.get("materials", []) as Array
		var m_rows2: Array = pc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrc: Dictionary = m_rows2[mi]
			var gid2: String = String(mr2.get("good_id", ""))
			(mrc["g_nm"] as Label).text = String(mr2.get("name_zh", gid2))
			(mrc["g_q"] as Label).text = "%s / %s 件" % [String(mr2.get("received_text", "0")), String(mr2.get("required_text", "0"))]
			var m_bp2: int = int(mr2.get("ratio_bp", 0))
			var mf2: ColorRect = mrc["m_fill"]
			mf2.anchor_right = float(clampi(m_bp2, 0, 10000)) / BASIS_POINTS_DEN_F
			mf2.color = _assets.color_of("profit_green") if m_bp2 >= 10000 else _assets.color_of("bronze_gold")
			(mrc["px_line"] as Label).text = "工地急單收購價：%s" % String(mr2.get("buy_order_price_text", "—"))

		var is_avail: bool = (st_s2 == PortProjects.STATUS_AVAILABLE)
		var can_start: bool = bool(pr2.get("can_start", false))
		var show_confirm: bool = is_avail and _pending_confirm_project_type == pt2 and can_start
		var show_start: bool = is_avail and not show_confirm
		var show_locked: bool = (st_s2 == PortProjects.STATUS_LOCKED_PREREQ)
		var show_gather: bool = (st_s2 == PortProjects.STATUS_GATHERING_MATERIALS)
		var show_build: bool = (st_s2 == PortProjects.STATUS_BUILDING)
		var show_done: bool = (not is_avail and not show_locked and not show_gather and not show_build)

		(pc["box_confirm"] as VBoxContainer).visible = show_confirm
		(pc["box_start"] as VBoxContainer).visible = show_start
		(pc["box_locked"] as VBoxContainer).visible = show_locked
		(pc["box_gather"] as VBoxContainer).visible = show_gather
		(pc["box_building"] as VBoxContainer).visible = show_build
		(pc["box_done"] as VBoxContainer).visible = show_done

		_project_confirm_buttons.erase(pt2)
		_project_start_buttons.erase(pt2)
		_project_supply_fleet_opts.erase(pt2)
		_project_supply_fleet_buttons.erase(pt2)
		_project_supply_wh_buttons.erase(pt2)

		if show_confirm:
			(pc["c_lbl"] as Label).text = "確認自本號庫銀捐資立項（%s）？" % String(pr2.get("cash_fee_text", ""))
			_project_confirm_buttons[pt2] = pc["btn_ok"]
		elif show_start:
			var btn_st2: Button = pc["btn_st"]
			btn_st2.text = "捐資立項（%s）" % String(pr2.get("cash_fee_text", ""))
			btn_st2.disabled = not can_start
			var cs_flag: int = 1 if can_start else 0
			if int(st_d["last_can_start"]) != cs_flag:
				st_d["last_can_start"] = cs_flag
				if can_start:
					_tb.style_primary_button(btn_st2, [10, 4], "regular")
				else:
					_tb.style_secondary_button(btn_st2, [10, 4], "regular")
			(pc["no_cash"] as Label).visible = not bool(pr2.get("can_afford_fee", false))
			_project_start_buttons[pt2] = btn_st2
		elif show_locked:
			(pc["lk_lbl"] as Label).text = String(pr2.get("locked_reason", "尚未達成前置條件"))
			_project_start_buttons[pt2] = pc["btn_lk"]
		elif show_gather:
			var is_tr_funded: bool = bool(pr2.get("is_treasury_funded", false))
			var fl_opts: Array = pr2.get("fleet_supply_options", []) as Array
			var opt_f2: OptionButton = pc["opt_f"]
			var prev_fl_meta: String = _selected_opt_meta(opt_f2)
			var fl_entries: Array = []
			var first_usable_fl: String = ""
			var prev_fl_usable: bool = false
			var has_usable_fl: bool = false
			for fo_v in fl_opts:
				var fo: Dictionary = fo_v
				var fid_s: String = String(fo.get("fleet_id", ""))
				var ok_sup: bool = (not is_tr_funded) and bool(fo.get("can_supply", false))
				var item_txt: String = "%s (%s)" % [String(fo.get("display_name", fid_s)), String(fo.get("supplyable_text", "0 件"))]
				if is_tr_funded:
					item_txt = "%s [公庫工程限公開採購]" % String(fo.get("display_name", fid_s))
				elif bool(fo.get("is_repairing", false)):
					item_txt = "%s [維修中]" % String(fo.get("display_name", fid_s))
				fl_entries.append({"meta": fid_s, "label": item_txt, "disabled": not ok_sup})
				if ok_sup:
					has_usable_fl = true
					if first_usable_fl.is_empty():
						first_usable_fl = fid_s
					if fid_s == prev_fl_meta:
						prev_fl_usable = true
			var pick_fl_meta: String = prev_fl_meta if prev_fl_usable else first_usable_fl
			ThemeBuilder.sync_option_button_items(opt_f2, fl_entries, pick_fl_meta, "本港無停泊船隊")
			if is_tr_funded:
				opt_f2.disabled = true
			_project_supply_fleet_opts[pt2] = opt_f2

			var btn_sf2: Button = pc["btn_sf"]
			var can_fl_sup: bool = (not is_tr_funded) and has_usable_fl
			btn_sf2.disabled = not can_fl_sup
			var fl_flag: int = 1 if can_fl_sup else 0
			if int(st_d["last_has_fl"]) != fl_flag:
				st_d["last_has_fl"] = fl_flag
				if can_fl_sup:
					_tb.style_primary_button(btn_sf2, [8, 3], "compact")
				else:
					_tb.style_secondary_button(btn_sf2, [8, 3], "compact")
			_project_supply_fleet_buttons[pt2] = btn_sf2

			var wh_ok2: bool = (not is_tr_funded) and bool(pr2.get("warehouse_can_supply", false))
			var btn_sw2: Button = pc["btn_sw"]
			btn_sw2.disabled = not wh_ok2
			var wh_flag: int = 1 if wh_ok2 else 0
			if int(st_d["last_wh_ok"]) != wh_flag:
				st_d["last_wh_ok"] = wh_flag
				if wh_ok2:
					_tb.style_primary_button(btn_sw2, [8, 3], "compact")
				else:
					_tb.style_secondary_button(btn_sw2, [8, 3], "compact")
			_project_supply_wh_buttons[pt2] = btn_sw2
			var wh_hint2: Label = pc["wh_hint"]
			wh_hint2.visible = is_tr_funded or not wh_ok2
			wh_hint2.text = (
				"公庫工程禁私人免稅直投，請走公開市場急單"
				if is_tr_funded else String(pr2.get("warehouse_supply_disabled_reason", "商棧無法投料"))
			)
		elif show_build:
			var rem_d: int = int(pr2.get("remaining_build_days", 0))
			var tot_d: int = int(pr2.get("build_days", 1))
			(pc["bld_lbl"] as Label).text = "工地施工倒數：尚餘 %d / %d 天竣工" % [rem_d, tot_d]
			(pc["bld_fill"] as ColorRect).anchor_right = float(clampi(int(pr2.get("build_progress_bp", 0)), 0, 10000)) / BASIS_POINTS_DEN_F


func order_ship(ship_type_id: String) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_order_ship(_city_id, ship_type_id)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func cancel_order(order_id: String) -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_cancel_order(order_id)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func claim_order(order_id: String, target_fleet_id: Variant = null) -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_claim_order(order_id, target_fleet_id)
	if bool(res.get("ok", false)):
		var assigned_fid: String = String(res.get("fleet_id", ""))
		if not assigned_fid.is_empty():
			_selected_fleet_id = assigned_fid
			fleet_selection_sync_requested.emit(assigned_fid)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func repair_selected_fleet() -> Dictionary:
	if _session == null or _selected_fleet_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_repair_fleet(_selected_fleet_id)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func split_ship(source_fleet_id: String, ship_id: String) -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_split_ship(source_fleet_id, ship_id)
	if bool(res.get("ok", false)):
		var nfid: String = String(res.get("new_fleet_id", ""))
		if not nfid.is_empty():
			_selected_fleet_id = nfid
			fleet_selection_sync_requested.emit(nfid)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func transfer_ship(source_fleet_id: String, target_fleet_id: String, ship_id: String, cargo_transfers: Dictionary = {}) -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_transfer_ship(source_fleet_id, target_fleet_id, ship_id, cargo_transfers)
	if bool(res.get("ok", false)) and bool(res.get("source_retired", false)):
		_selected_fleet_id = target_fleet_id
		fleet_selection_sync_requested.emit(target_fleet_id)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func merge_fleets(source_fleet_id: String, target_fleet_id: String) -> Dictionary:
	if _session == null:
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_merge_fleets(source_fleet_id, target_fleet_id)
	if bool(res.get("ok", false)):
		_selected_fleet_id = target_fleet_id
		fleet_selection_sync_requested.emit(target_fleet_id)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func _on_merge_fleet_pressed() -> void:
	if _opt_merge_target == null:
		return
	var s_idx: int = _opt_merge_target.selected
	var tfid: String = String(_opt_merge_target.get_item_metadata(s_idx)) if s_idx >= 0 else ""
	merge_fleets(_selected_fleet_id, tfid)


func start_port_project_direct(project_type: String) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	_pending_confirm_project_type = ""
	var res: Dictionary = _session.execute_start_port_project(_city_id, project_type)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func supply_project_from_fleet(project_id: String, fleet_id: String, good_id: String = "") -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_supply_port_project_from_fleet(_city_id, project_id, fleet_id, good_id)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func supply_project_from_warehouse(project_id: String, good_id: String = "") -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_supply_port_project_from_warehouse(_city_id, project_id, good_id)
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res
