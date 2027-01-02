extends Control
## G8C 批次一「造船塢修造與船隊編組彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 全面換裝 UI_Panel_Drawer_Main、UIPlaqueHeader、UITabBar、UIInkDivider、
##    UIPaperGridFrame、UIPhysicalBar、UISealBadge、StyleBoxTexture 紋理卡與 UIMotion；
## 2. 100% 保留全部 28 個 get_controls() 鍵名、公開方法／訊號及 M7-3 跨 Tick 原地池化契約；
## 3. 徹底清除 StyleBoxFlat 黑框、ColorRect 進度條、單字方印、管線符、11px 字級與禁用廢字。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal fleet_selection_sync_requested(fleet_id: String)

const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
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

const TAB_BUILD: int = 0
const TAB_FLEET_OPS: int = 1
const TAB_PROJECTS: int = 2
const TAB_LABELS: PackedStringArray = [
	"新船訂造與訂單",
	"修船與船隊編組",
	"港務疏浚與船廠擴建",
]

const FRAME_MARGIN_PX: int = 36
const CARD_BAMBOO_TINT: Color = Color(0.95, 0.93, 0.89, 1.0)
const CATALOG_SHIP_ICON_PX: int = 48
const OPS_SHIP_ICON_PX: int = 42
const PROJ_GOOD_ICON_PX: int = 24
const CATALOG_SCROLL_MAX_H: float = 592.0
const ORDERS_SCROLL_MAX_H: float = 560.0
const OPS_SCROLL_MAX_H: float = 470.0
const OPS_REORG_MAX_H: float = 340.0
const PROJ_MATS_MAX_H: float = 280.0

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _city_id: String = ""
var _selected_fleet_id: String = ""
var _active_tab: int = TAB_BUILD
var _pending_confirm_project_type: String = ""

var _base_frame_rect: Rect2 = Rect2(40.0, 12.0, 1480.0, 960.0)
var _viewport_bound: Viewport = null
var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _depth_badge_lbl: Label = null
var _tier_badge_lbl: Label = null
var _slipway_slots_wrap: HBoxContainer = null
var _slipway_count_lbl: Label = null
var _last_slipway_sig: String = ""
var _btn_close: Button = null
var _main_tab_bar: UITabBar = null
var _tab_buttons: Array = []

var _page_build: VBoxContainer = null
var _build_slot_summary_lbl: Label = null
var _governor_privilege_lbl: Label = null
var _catalog_scroll: ScrollContainer = null
var _catalog_list_box: VBoxContainer = null
var _orders_scroll: ScrollContainer = null
var _orders_list_box: VBoxContainer = null

var _page_fleet_ops: VBoxContainer = null
var _fleet_ops_empty_box: VBoxContainer = null
var _fleet_ops_body: HBoxContainer = null
var _ops_fleet_switcher_box: HBoxContainer = null
var _ops_selected_summary_lbl: Label = null
var _edit_ops_rename_fleet: LineEdit = null
var _ops_renaming_fleet_id: String = ""
var _ops_ships_scroll: ScrollContainer = null
var _ops_ships_box: VBoxContainer = null
var _btn_ops_repair: Button = null
var _opt_transfer_target: OptionButton = null
var _ops_reorg_scroll: ScrollContainer = null
var _ops_reorg_ships_box: VBoxContainer = null
var _opt_merge_target: OptionButton = null
var _btn_merge_fleet: Button = null

var _page_projects: VBoxContainer = null
var _proj_cards_box: HBoxContainer = null

var _catalog_buttons: Dictionary = {}
var _catalog_keys: Array = []
var _catalog_cards: Dictionary = {}
var _order_cards: Dictionary = {}
var _cancel_order_buttons: Dictionary = {}
var _order_supply_local_buttons: Dictionary = {}
var _order_procure_buttons: Dictionary = {}
var _order_procure_open_ids: Dictionary = {}
var _order_procure_needed_map: Dictionary = {}
var _order_procure_plan_cache: Dictionary = {}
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
var _status_banner_panel: PanelContainer = null
var _status_banner_lbl: Label = null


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
	_backdrop.name = "ShipyardModalBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.shipyard_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))
	_base_frame_rect = Rect2(fx, fy, fw, fh)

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
	_frame_panel.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Panel_Drawer_Main", [FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX, FRAME_MARGIN_PX])
	)
	add_child(_frame_panel)
	_apply_viewport_clamp()

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "ShipyardRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 10)
	_frame_panel.add_child(_root_vbox)

	# 頂部烏木嵌銅標題木匾（移除重複庫銀與跨窗市舶司捷徑，僅保留關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "官辦造船塢與港務司", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseShipyardModal"
		_btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	# 主分頁青銅凸牌／胡桃木凹槽
	_main_tab_bar = UITabBar.new()
	_main_tab_bar.name = "ShipyardMainTabBar"
	var tab_items: Array = []
	for i in range(TAB_LABELS.size()):
		tab_items.append({"id": str(i), "label": TAB_LABELS[i]})
	_main_tab_bar.setup(_assets, _tb, tab_items, TAB_BUILD, false, 40)
	_main_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	_root_vbox.add_child(_main_tab_bar)

	_tab_buttons = []
	var tb_list: Array[Button] = _main_tab_bar.get_buttons()
	for i in range(tb_list.size()):
		tb_list[i].name = "BtnShipyardTab_%d" % i
		_tab_buttons.append(tb_list[i])

	# 3 欄均衡摘要微卡條（港灣水深、船廠規模、船台空／忙圖示槽位）
	var strip := HBoxContainer.new()
	strip.name = "ShipyardSummaryStrip"
	strip.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(strip)

	_depth_badge_lbl = _make_summary_card(strip, "港灣水深", "深水良港", INK_PROFIT)
	_tier_badge_lbl = _make_summary_card(strip, "船廠規模", "小型船塢", INK_DARK)

	var slot_card := PanelContainer.new()
	slot_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slot_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 6, CARD_BAMBOO_TINT))
	strip.add_child(slot_card)
	var slot_vb := VBoxContainer.new()
	slot_vb.add_theme_constant_override("separation", 3)
	slot_card.add_child(slot_vb)
	var slot_t := Label.new()
	slot_t.text = "船台佔用"
	slot_t.add_theme_font_size_override("font_size", 12)
	slot_t.add_theme_color_override("font_color", INK_SUB)
	slot_vb.add_child(slot_t)
	var slot_hb := HBoxContainer.new()
	slot_hb.add_theme_constant_override("separation", 8)
	slot_vb.add_child(slot_hb)
	_slipway_slots_wrap = HBoxContainer.new()
	_slipway_slots_wrap.name = "SlipwaySlotsIconBox"
	_slipway_slots_wrap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slot_hb.add_child(_slipway_slots_wrap)
	_slipway_count_lbl = Label.new()
	_slipway_count_lbl.name = "SlipwayCountLabel"
	_slipway_count_lbl.text = "0 座（共 1 座）"
	_slipway_count_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_slipway_count_lbl.add_theme_font_size_override("font_size", 14)
	_slipway_count_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_slipway_count_lbl)
	slot_hb.add_child(_slipway_count_lbl)

	var div := UIInkDivider.new()
	div.setup(_assets, 8, 1)
	_root_vbox.add_child(div)

	_status_banner_panel = PanelContainer.new()
	_status_banner_panel.name = "ShipyardStatusBanner"
	_status_banner_panel.visible = false
	_status_banner_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_banner_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 6, CARD_BAMBOO_TINT))
	_root_vbox.add_child(_status_banner_panel)

	_status_banner_lbl = Label.new()
	_status_banner_lbl.name = "ShipyardStatusLabel"
	_status_banner_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_banner_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_banner_lbl.add_theme_font_override("font", _tb.bold_font())
	_status_banner_lbl.add_theme_font_size_override("font_size", 13)
	_status_banner_lbl.add_theme_color_override("font_color", INK_DARK)
	_status_banner_panel.add_child(_status_banner_lbl)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_child(body_stack)

	_build_page_build(body_stack)
	_build_page_fleet_ops(body_stack)
	_build_page_projects(body_stack)


func _make_summary_card(parent: Node, title_txt: String, init_val: String, val_col: Color) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 6, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	card.add_child(vb)
	var tl := Label.new()
	tl.text = title_txt
	tl.add_theme_font_size_override("font_size", 12)
	tl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(tl)
	var vl := Label.new()
	vl.text = init_val
	vl.add_theme_font_size_override("font_size", 15)
	vl.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(vl)
	vb.add_child(vl)
	return vl


func _make_section_title(parent: Node, txt: String) -> void:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_override("font", _tb.bold_font())
	l.add_theme_font_size_override("font_size", 15)
	l.add_theme_color_override("font_color", INK_DARK)
	parent.add_child(l)
	var d := UIInkDivider.new()
	d.setup(_assets, 8, 1)
	parent.add_child(d)


func _make_spec_badge(parent: Control, title_txt: String, val_txt: String) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 3, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 4)
	card.add_child(hb)
	var tl := Label.new()
	tl.text = title_txt
	tl.add_theme_font_size_override("font_size", 12)
	tl.add_theme_color_override("font_color", INK_SUB)
	hb.add_child(tl)
	var vl := Label.new()
	vl.text = val_txt
	vl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	vl.add_theme_font_size_override("font_size", 12)
	vl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(vl)
	hb.add_child(vl)
	return vl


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


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE:
		var vp: Viewport = get_viewport()
		if vp != null and vp != _viewport_bound:
			if _viewport_bound != null and is_instance_valid(_viewport_bound) and _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
				_viewport_bound.size_changed.disconnect(_apply_viewport_clamp)
			_viewport_bound = vp
			if not _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
				_viewport_bound.size_changed.connect(_apply_viewport_clamp)
		if _frame_panel != null:
			_apply_viewport_clamp()
	elif what == NOTIFICATION_EXIT_TREE:
		if _viewport_bound != null and is_instance_valid(_viewport_bound) and _viewport_bound.size_changed.is_connected(_apply_viewport_clamp):
			_viewport_bound.size_changed.disconnect(_apply_viewport_clamp)
		_viewport_bound = null
	elif what == NOTIFICATION_RESIZED and _frame_panel != null:
		_apply_viewport_clamp()


func _effective_viewport_size() -> Vector2:
	if is_inside_tree():
		var vp_sz: Vector2 = get_viewport_rect().size
		if vp_sz.x > 1.0 and vp_sz.y > 1.0:
			return vp_sz
	if size.x > 1.0 and size.y > 1.0:
		return size
	return Vector2(1280.0, 720.0)


func _apply_viewport_clamp() -> void:
	if _frame_panel == null:
		return
	var vp_sz: Vector2 = _effective_viewport_size()
	var avail_w: float = maxf(640.0, vp_sz.x - 32.0)
	var avail_h: float = maxf(420.0, vp_sz.y - 16.0)
	var target_w: float = minf(_base_frame_rect.size.x, avail_w)
	var target_h: float = minf(_base_frame_rect.size.y, avail_h)
	var tx: float = _base_frame_rect.position.x
	var ty: float = _base_frame_rect.position.y
	if tx + target_w > vp_sz.x - 16.0:
		tx = maxf(16.0, floorf((vp_sz.x - target_w) * 0.5))
	else:
		tx = maxf(16.0, tx)
	if ty + target_h > vp_sz.y - 8.0:
		ty = maxf(4.0, floorf((vp_sz.y - target_h) * 0.5))
	else:
		ty = maxf(4.0, ty)
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = tx
	_frame_panel.offset_top = ty
	_frame_panel.offset_right = tx + target_w
	_frame_panel.offset_bottom = ty + target_h
	_frame_panel.custom_minimum_size = Vector2(target_w, target_h)
	_frame_panel.pivot_offset = Vector2(target_w, target_h) * 0.5


func _snap_scroll_height(scroll: ScrollContainer, box: VBoxContainer, max_h: float) -> void:
	if scroll == null or box == null or not is_instance_valid(scroll) or not is_instance_valid(box):
		return
	if box.size.x < 100.0:
		return
	var sep: float = float(box.get_theme_constant("separation"))
	var total: float = 0.0
	var count: int = 0
	for ch in box.get_children():
		if ch is Control and (ch as Control).visible:
			var ch_h: float = maxf((ch as Control).size.y, (ch as Control).get_combined_minimum_size().y)
			total = ch_h if count == 0 else (total + sep + ch_h)
			count += 1
	if total <= 10.0:
		total = minf(max_h * 0.5, 160.0)
	if scroll == _catalog_scroll or scroll == _orders_scroll or scroll == _ops_ships_scroll or scroll == _ops_reorg_scroll:
		scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		var safe_floor: float = 120.0
		if absf(scroll.custom_minimum_size.y - safe_floor) >= 1.0:
			scroll.custom_minimum_size.y = safe_floor
		return
	var target_h: float = ceilf(minf(total, max_h))
	if absf(scroll.custom_minimum_size.y - target_h) >= 1.0:
		scroll.custom_minimum_size.y = target_h
	scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN


func _build_page_build(parent: Control) -> void:
	_page_build = VBoxContainer.new()
	_page_build.name = "PageShipyardBuild"
	_page_build.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_build.add_theme_constant_override("separation", 10)
	parent.add_child(_page_build)

	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 16)
	_page_build.add_child(split)

	# 左欄：可造史實七型
	var cat_card := UIPaperGridFrame.new()
	cat_card.setup(_assets, _tb)
	cat_card.name = "CatalogPaperGrid"
	cat_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cat_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cat_card.size_flags_stretch_ratio = 1.24
	split.add_child(cat_card)

	var left_col: VBoxContainer = cat_card.body_container()
	_make_section_title(left_col, "可造船型名錄（史實七型）")

	_catalog_scroll = ScrollContainer.new()
	_catalog_scroll.name = "ShipCatalogScroll"
	_catalog_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_catalog_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_catalog_scroll.custom_minimum_size = Vector2(0.0, 120.0)
	_catalog_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(_catalog_scroll)

	_catalog_list_box = VBoxContainer.new()
	_catalog_list_box.name = "ShipCatalogListBox"
	_catalog_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_catalog_list_box.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(_catalog_scroll, _catalog_list_box, 14)
	_catalog_list_box.resized.connect(func() -> void: call_deferred("_snap_build_scrolls"))

	var l_flex := Control.new()
	l_flex.visible = false
	l_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left_col.add_child(l_flex)

	# 右欄：本港船台與本號訂單
	var ord_card := UIPaperGridFrame.new()
	ord_card.setup(_assets, _tb)
	ord_card.name = "OrdersPaperGrid"
	ord_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ord_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	ord_card.size_flags_stretch_ratio = 1.0
	split.add_child(ord_card)

	var right_col: VBoxContainer = ord_card.body_container()
	_make_section_title(right_col, "本港船台與本號訂單")

	_build_slot_summary_lbl = Label.new()
	_build_slot_summary_lbl.name = "BuildSlotSummaryLabel"
	_build_slot_summary_lbl.text = "船台施工 0 座（共 1 座）　活躍訂單 0 單（上限 2 單）"
	_build_slot_summary_lbl.add_theme_font_size_override("font_size", 13)
	_build_slot_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_bold_numeric_font(_build_slot_summary_lbl)
	right_col.add_child(_build_slot_summary_lbl)

	_governor_privilege_lbl = Label.new()
	_governor_privilege_lbl.name = "GovernorShipyardPrivilegeLabel"
	_governor_privilege_lbl.visible = false
	_governor_privilege_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_governor_privilege_lbl.add_theme_font_size_override("font_size", 12)
	_governor_privilege_lbl.add_theme_color_override("font_color", INK_PROFIT)
	_tb.apply_bold_numeric_font(_governor_privilege_lbl)
	right_col.add_child(_governor_privilege_lbl)

	_orders_scroll = ScrollContainer.new()
	_orders_scroll.name = "ShipOrdersScroll"
	_orders_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_orders_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_orders_scroll.custom_minimum_size = Vector2(0.0, 120.0)
	_orders_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_col.add_child(_orders_scroll)

	_orders_list_box = VBoxContainer.new()
	_orders_list_box.name = "ShipOrdersListBox"
	_orders_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_orders_list_box.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(_orders_scroll, _orders_list_box, 14)
	_orders_list_box.resized.connect(func() -> void: call_deferred("_snap_build_scrolls"))

	var r_flex := Control.new()
	r_flex.visible = false
	r_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right_col.add_child(r_flex)


func _build_page_fleet_ops(parent: Control) -> void:
	_page_fleet_ops = VBoxContainer.new()
	_page_fleet_ops.name = "PageShipyardFleetOps"
	_page_fleet_ops.visible = false
	_page_fleet_ops.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_fleet_ops.add_theme_constant_override("separation", 10)
	parent.add_child(_page_fleet_ops)

	_fleet_ops_empty_box = VBoxContainer.new()
	_fleet_ops_empty_box.name = "FleetOpsEmptyBox"
	_fleet_ops_empty_box.visible = false
	_fleet_ops_empty_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_fleet_ops_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_fleet_ops_empty_box.add_theme_constant_override("separation", 10)
	_page_fleet_ops.add_child(_fleet_ops_empty_box)

	var empty_tex := TextureRect.new()
	empty_tex.name = "FleetOpsEmptyVignette"
	empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_CargoDeck")
	empty_tex.custom_minimum_size = Vector2(156.0, 156.0)
	empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	empty_tex.add_to_group("ui_decorative")
	_fleet_ops_empty_box.add_child(empty_tex)

	var empty_ttl := Label.new()
	empty_ttl.name = "FleetOpsEmptyLabel"
	empty_ttl.text = "本港暫無本號泊船，請先派船隊駛入本港進塢"
	empty_ttl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_ttl.add_theme_font_size_override("font_size", 14)
	empty_ttl.add_theme_color_override("font_color", INK_SUB)
	_fleet_ops_empty_box.add_child(empty_ttl)

	_fleet_ops_body = HBoxContainer.new()
	_fleet_ops_body.name = "FleetOpsBody"
	_fleet_ops_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_fleet_ops_body.add_theme_constant_override("separation", 16)
	_page_fleet_ops.add_child(_fleet_ops_body)

	# 左欄：駐港船隊與單艦檢修
	var rep_card := UIPaperGridFrame.new()
	rep_card.setup(_assets, _tb)
	rep_card.name = "RepairPaperGrid"
	rep_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rep_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rep_card.size_flags_stretch_ratio = 1.05
	_fleet_ops_body.add_child(rep_card)

	var left_col: VBoxContainer = rep_card.body_container()
	_make_section_title(left_col, "駐港船隊與單艦檢修")

	_ops_fleet_switcher_box = HBoxContainer.new()
	_ops_fleet_switcher_box.name = "OpsFleetSwitcherBox"
	_ops_fleet_switcher_box.add_theme_constant_override("separation", 6)
	left_col.add_child(_ops_fleet_switcher_box)

	var sum_row := HBoxContainer.new()
	sum_row.add_theme_constant_override("separation", 8)
	left_col.add_child(sum_row)

	_ops_selected_summary_lbl = Label.new()
	_ops_selected_summary_lbl.name = "OpsSelectedSummaryLabel"
	_ops_selected_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ops_selected_summary_lbl.text = "—"
	_ops_selected_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ops_selected_summary_lbl.add_theme_font_size_override("font_size", 13)
	_ops_selected_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_ops_selected_summary_lbl)
	sum_row.add_child(_ops_selected_summary_lbl)

	var btn_ops_ren := Button.new()
	btn_ops_ren.name = "BtnOpsRenameFleet"
	btn_ops_ren.text = "題名"
	btn_ops_ren.tooltip_text = "為選中船隊自訂名稱（上限 10 字，留空可恢復預設番號）"
	btn_ops_ren.custom_minimum_size = Vector2(52.0, 26.0)
	btn_ops_ren.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_ops_ren.focus_mode = Control.FOCUS_NONE
	btn_ops_ren.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_ops_ren, [6, 2])
	UIMotion.attach_button_feedback(btn_ops_ren)
	btn_ops_ren.pressed.connect(_begin_ops_fleet_rename)
	sum_row.add_child(btn_ops_ren)

	_edit_ops_rename_fleet = LineEdit.new()
	_edit_ops_rename_fleet.name = "EditOpsRenameFleet"
	_edit_ops_rename_fleet.visible = false
	_edit_ops_rename_fleet.max_length = GameSession.FLEET_CUSTOM_NAME_MAX_CHARS
	_edit_ops_rename_fleet.placeholder_text = "輸入船隊名（上限 10 字，留空還原）"
	_edit_ops_rename_fleet.custom_minimum_size = Vector2(0.0, 30.0)
	_edit_ops_rename_fleet.add_theme_font_size_override("font_size", 14)
	_edit_ops_rename_fleet.add_theme_stylebox_override("normal", _tb.make_recessed_card_stylebox(8, 4))
	_edit_ops_rename_fleet.add_theme_stylebox_override("focus", _tb.make_recessed_card_stylebox(8, 4))
	_edit_ops_rename_fleet.add_theme_color_override("font_color", INK_DARK)
	_edit_ops_rename_fleet.text_submitted.connect(func(_t: String) -> void: _commit_ops_fleet_rename())
	_edit_ops_rename_fleet.focus_exited.connect(func() -> void:
		if not _ops_renaming_fleet_id.is_empty():
			_commit_ops_fleet_rename())
	_edit_ops_rename_fleet.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventKey and (ev as InputEventKey).pressed:
			var kc: Key = (ev as InputEventKey).keycode
			if kc == KEY_ESCAPE:
				_ops_renaming_fleet_id = ""
				_edit_ops_rename_fleet.visible = false
				_edit_ops_rename_fleet.accept_event()
			elif kc == KEY_QUOTELEFT:
				_edit_ops_rename_fleet.accept_event())
	left_col.add_child(_edit_ops_rename_fleet)

	_ops_ships_scroll = ScrollContainer.new()
	_ops_ships_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ops_ships_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_ops_ships_scroll.custom_minimum_size = Vector2(0.0, 120.0)
	_ops_ships_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left_col.add_child(_ops_ships_scroll)

	_ops_ships_box = VBoxContainer.new()
	_ops_ships_box.name = "OpsShipsBox"
	_ops_ships_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ops_ships_box.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(_ops_ships_scroll, _ops_ships_box, 14)

	var ops_l_flex := Control.new()
	ops_l_flex.visible = false
	ops_l_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left_col.add_child(ops_l_flex)

	_btn_ops_repair = Button.new()
	_btn_ops_repair.name = "BtnOpsRepairFleet"
	_btn_ops_repair.text = "常規進塢修船"
	_btn_ops_repair.custom_minimum_size = Vector2(0.0, 38.0)
	_btn_ops_repair.add_theme_font_override("font", _tb.bold_font())
	_btn_ops_repair.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_ops_repair, [12, 5], "regular")
	UIMotion.attach_button_feedback(_btn_ops_repair, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
	_btn_ops_repair.pressed.connect(func() -> void: repair_selected_fleet())
	left_col.add_child(_btn_ops_repair)

	# 右欄：拆隊、併隊與單艦調撥
	var reorg_card := UIPaperGridFrame.new()
	reorg_card.setup(_assets, _tb)
	reorg_card.name = "ReorgPaperGrid"
	reorg_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reorg_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	reorg_card.size_flags_stretch_ratio = 1.05
	_fleet_ops_body.add_child(reorg_card)

	var right_col: VBoxContainer = reorg_card.body_container()
	_make_section_title(right_col, "拆隊・併隊・單艦調撥台")

	var tr_hdr := HBoxContainer.new()
	tr_hdr.add_theme_constant_override("separation", 8)
	right_col.add_child(tr_hdr)

	var tr_lbl := Label.new()
	tr_lbl.text = "調撥目標船隊"
	tr_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tr_lbl.add_theme_font_size_override("font_size", 13)
	tr_lbl.add_theme_color_override("font_color", INK_DARK)
	tr_hdr.add_child(tr_lbl)

	_opt_transfer_target = OptionButton.new()
	_opt_transfer_target.name = "OptTransferTarget"
	_opt_transfer_target.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_transfer_target.custom_minimum_size = Vector2(0.0, 34.0)
	_opt_transfer_target.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_transfer_target)
	tr_hdr.add_child(_opt_transfer_target)

	_ops_reorg_scroll = ScrollContainer.new()
	_ops_reorg_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ops_reorg_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_ops_reorg_scroll.custom_minimum_size = Vector2(0.0, 120.0)
	_ops_reorg_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_col.add_child(_ops_reorg_scroll)

	_ops_reorg_ships_box = VBoxContainer.new()
	_ops_reorg_ships_box.name = "OpsReorgShipsBox"
	_ops_reorg_ships_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ops_reorg_ships_box.add_theme_constant_override("separation", 8)
	_tb.wrap_scroll_content(_ops_reorg_scroll, _ops_reorg_ships_box, 14)

	var ops_r_flex := Control.new()
	ops_r_flex.visible = false
	ops_r_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right_col.add_child(ops_r_flex)

	var merge_sep := UIInkDivider.new()
	merge_sep.setup(_assets, 8, 1)
	right_col.add_child(merge_sep)

	var merge_box := PanelContainer.new()
	merge_box.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
	right_col.add_child(merge_box)

	var merge_vb := VBoxContainer.new()
	merge_vb.add_theme_constant_override("separation", 8)
	merge_box.add_child(merge_vb)

	var mg_row := HBoxContainer.new()
	mg_row.add_theme_constant_override("separation", 8)
	merge_vb.add_child(mg_row)

	var mg_lbl := Label.new()
	mg_lbl.text = "全隊整併至"
	mg_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mg_lbl.add_theme_font_size_override("font_size", 13)
	mg_lbl.add_theme_color_override("font_color", INK_DARK)
	mg_row.add_child(mg_lbl)

	_opt_merge_target = OptionButton.new()
	_opt_merge_target.name = "OptMergeTarget"
	_opt_merge_target.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_merge_target.custom_minimum_size = Vector2(0.0, 34.0)
	_opt_merge_target.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_opt_merge_target)
	mg_row.add_child(_opt_merge_target)

	_btn_merge_fleet = Button.new()
	_btn_merge_fleet.name = "BtnMergeFleet"
	_btn_merge_fleet.text = "整併全隊"
	_btn_merge_fleet.custom_minimum_size = Vector2(118.0, 34.0)
	_btn_merge_fleet.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_merge_fleet, [10, 4], "regular")
	UIMotion.attach_button_feedback(_btn_merge_fleet, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
	_btn_merge_fleet.pressed.connect(_on_merge_fleet_pressed)
	mg_row.add_child(_btn_merge_fleet)

	var mg_note := Label.new()
	mg_note.text = "兩隊整併後合併雙軌貨本，原番號歸檔帳房總冊"
	mg_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	mg_note.add_theme_font_size_override("font_size", 12)
	mg_note.add_theme_color_override("font_color", INK_SUB)
	merge_vb.add_child(mg_note)


func _build_page_projects(parent: Control) -> void:
	_page_projects = VBoxContainer.new()
	_page_projects.name = "PageShipyardProjects"
	_page_projects.visible = false
	_page_projects.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_projects.add_theme_constant_override("separation", 12)
	parent.add_child(_page_projects)

	# 刪除與頂部重複的兩張「水深／船廠等級」大寬卡，直接呈現工程卡
	_proj_cards_box = HBoxContainer.new()
	_proj_cards_box.name = "PortProjectsCardsBox"
	_proj_cards_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_proj_cards_box.add_theme_constant_override("separation", 16)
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
	_set_status_banner("", false)
	_apply_viewport_clamp()
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	refresh()


func _set_status_banner(msg: String, is_error: bool) -> void:
	if _status_banner_panel == null or _status_banner_lbl == null:
		return
	var trimmed: String = msg.strip_edges()
	_status_banner_lbl.text = trimmed
	_status_banner_lbl.add_theme_color_override("font_color", INK_LOSS if is_error else INK_PROFIT)
	_status_banner_panel.visible = not trimmed.is_empty()


func close_modal() -> void:
	if not visible:
		return
	_pending_confirm_project_type = ""
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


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

	var port_zh: String = String(ov.get("name_zh", _city_id))
	var is_deep: bool = String(ov.get("harbor_depth", "")) == "deep"
	var slipways: int = maxi(1, int(ov.get("slipways", 1)))
	var building_cnt: int = int(ov.get("building_count", 0))
	_plaque.set_title("%s官辦造船塢" % port_zh, "")
	_depth_badge_lbl.text = String(ov.get("depth_label", "淺水泊港"))
	_depth_badge_lbl.add_theme_color_override("font_color", INK_PROFIT if is_deep else INK_BRONZE)
	_tier_badge_lbl.text = "%s（%d 台，%d 單）" % [
		String(ov.get("shipyard_tier_zh", "小型船塢")),
		slipways,
		int(ov.get("max_active_orders", 2)),
	]
	var slip_sig: String = "%d:%d" % [slipways, building_cnt]
	if slip_sig != _last_slipway_sig:
		_last_slipway_sig = slip_sig
		_clear_children(_slipway_slots_wrap)
		_slipway_slots_wrap.add_child(UIPhysicalBar.build_slipway_slots(_assets, slipways, building_cnt, 22))
	_slipway_count_lbl.text = "%d 座（共 %d 座）" % [building_cnt, slipways]

	_main_tab_bar.set_active_index(_active_tab, false)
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
	_build_slot_summary_lbl.text = "船台施工 %d 座（共 %d 座）　活躍訂單 %d 單（上限 %d 單）　餘 %d 槽　他號佔 %d 單" % [
		int(ov.get("building_count", 0)),
		int(ov.get("slipways", 1)),
		int(ov.get("active_order_count", 0)),
		int(ov.get("max_active_orders", 2)),
		int(ov.get("free_order_slots", 0)),
		int(ov.get("other_active_orders_count", 0)),
	]
	if _governor_privilege_lbl != null:
		var gov_badge: String = String(ov.get("governor_shipyard_badge_text", ""))
		_governor_privilege_lbl.visible = not gov_badge.is_empty()
		_governor_privilege_lbl.text = gov_badge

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
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
			_catalog_list_box.add_child(card)

			var vb := VBoxContainer.new()
			vb.add_theme_constant_override("separation", 6)
			card.add_child(vb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 10)
			vb.add_child(top_hb)

			var icon_slot := PanelContainer.new()
			icon_slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			icon_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4, CARD_BAMBOO_TINT))
			top_hb.add_child(icon_slot)

			var s_ico := TextureRect.new()
			s_ico.texture = _assets.get_ship_texture(stid)
			s_ico.custom_minimum_size = Vector2(CATALOG_SHIP_ICON_PX, CATALOG_SHIP_ICON_PX)
			s_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			s_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			s_ico.add_to_group("ui_decorative")
			icon_slot.add_child(s_ico)

			var head_vb := VBoxContainer.new()
			head_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			head_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			head_vb.add_theme_constant_override("separation", 2)
			top_hb.add_child(head_vb)

			var nm_hb := HBoxContainer.new()
			nm_hb.add_theme_constant_override("separation", 6)
			head_vb.add_child(nm_hb)

			var nm_lbl := Label.new()
			nm_lbl.text = String(r.get("name_zh", stid)).replace("／", "、").replace("/", "、")
			nm_lbl.add_theme_font_override("font", _tb.bold_font())
			nm_lbl.add_theme_font_size_override("font_size", 16)
			nm_lbl.add_theme_color_override("font_color", INK_DARK)
			nm_hb.add_child(nm_lbl)

			var role_s: String = String(r.get("ship_role", ""))
			var seal_txt: String = "戰船" if role_s == "warship" else ("武商" if role_s == "armed_trade" else "商船")
			var role_seal := UISealBadge.new()
			role_seal.setup(_assets, _tb, seal_txt, 36)
			nm_hb.add_child(role_seal)

			var draft_seal := UISealBadge.new()
			draft_seal.setup(_assets, _tb, "深水" if String(r.get("draft_class", "")) == "deep" else "淺水", 36)
			nm_hb.add_child(draft_seal)

			var act_vb := VBoxContainer.new()
			act_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			act_vb.add_theme_constant_override("separation", 4)
			top_hb.add_child(act_vb)

			var px_lbl := Label.new()
			px_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			px_lbl.add_theme_font_size_override("font_size", 14)
			px_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(px_lbl)
			act_vb.add_child(px_lbl)

			var btn_ord := Button.new()
			btn_ord.name = "BtnOrderShip_%s" % stid
			btn_ord.text = "預付訂造"
			btn_ord.custom_minimum_size = Vector2(108.0, 34.0)
			btn_ord.add_theme_font_size_override("font_size", 14)
			if can_ord:
				_tb.style_primary_button(btn_ord, [12, 4], "regular")
			else:
				_tb.style_secondary_button(btn_ord, [12, 4], "regular")
			UIMotion.attach_button_feedback(btn_ord)
			var captured_stid: String = stid
			btn_ord.pressed.connect(func() -> void: order_ship(captured_stid))
			act_vb.add_child(btn_ord)

			# 兩列各三格結構化規格微卡（純整數＋格/日，避免 GridContainer 觸發 KV>3）
			var spec_vb := VBoxContainer.new()
			spec_vb.add_theme_constant_override("separation", 4)
			vb.add_child(spec_vb)
			var spec_row1 := HBoxContainer.new()
			spec_row1.add_theme_constant_override("separation", 8)
			spec_vb.add_child(spec_row1)
			var spec_row2 := HBoxContainer.new()
			spec_row2.add_theme_constant_override("separation", 8)
			spec_vb.add_child(spec_row2)
			var sp_cap := _make_spec_badge(spec_row1, "艙容", "0 格")
			var sp_spd := _make_spec_badge(spec_row1, "航速", "每日 0 格")
			var sp_crew := _make_spec_badge(spec_row1, "水手", "0 人")
			var sp_hull := _make_spec_badge(spec_row2, "耐久", "0")
			var sp_gun := _make_spec_badge(spec_row2, "火炮", "0 門")
			var sp_days := _make_spec_badge(spec_row2, "工期", "0 天")

			var mat_lbl := Label.new()
			mat_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			mat_lbl.add_theme_font_size_override("font_size", 12)
			mat_lbl.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(mat_lbl)
			vb.add_child(mat_lbl)

			var short_lbl := Label.new()
			short_lbl.name = "ShipShortageWarn_%s" % stid
			short_lbl.visible = false
			short_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			short_lbl.add_theme_font_size_override("font_size", 12)
			short_lbl.add_theme_color_override("font_color", INK_BRONZE)
			_tb.apply_numeric_font(short_lbl)
			vb.add_child(short_lbl)

			var blk_lbl := Label.new()
			blk_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			blk_lbl.add_theme_font_size_override("font_size", 12)
			blk_lbl.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_numeric_font(blk_lbl)
			vb.add_child(blk_lbl)

			_catalog_buttons[stid] = btn_ord
			_catalog_cards[stid] = {
				"card": card,
				"nm_lbl": nm_lbl,
				"draft_seal": draft_seal,
				"sp_cap": sp_cap,
				"sp_spd": sp_spd,
				"sp_crew": sp_crew,
				"sp_hull": sp_hull,
				"sp_gun": sp_gun,
				"sp_days": sp_days,
				"mat_lbl": mat_lbl,
				"short_lbl": short_lbl,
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
		var bo2: Button = cr["btn_ord"]
		if bool(cr["last_can_ord"]) != can_ord2:
			cr["last_can_ord"] = can_ord2
			if can_ord2:
				_tb.style_primary_button(bo2, [12, 4], "regular")
			else:
				_tb.style_secondary_button(bo2, [12, 4], "regular")
		(cr["nm_lbl"] as Label).text = String(r2.get("name_zh", stid2)).replace("／", "、").replace("/", "、")
		(cr["draft_seal"] as UISealBadge).set_seal_text("深水" if String(r2.get("draft_class", "")) == "deep" else "淺水")
		(cr["sp_cap"] as Label).text = "%s 格" % String(r2.get("cargo_cap_text", "0"))
		var spd_s: String = String(r2.get("speed_text", "日航 0 格"))
		if spd_s.contains("格/日"):
			spd_s = "日航 " + spd_s.replace(" 格/日", " 格").replace("格/日", "格")
		(cr["sp_spd"] as Label).text = spd_s
		(cr["sp_crew"] as Label).text = "%d-%d 人" % [int(r2.get("min_crew", 0)), int(r2.get("max_crew", 0))]
		(cr["sp_hull"] as Label).text = String(r2.get("max_hull_text", "0"))
		(cr["sp_gun"] as Label).text = "%d 門" % int(r2.get("cannons", 0))
		(cr["sp_days"] as Label).text = "%d 天" % int(r2.get("total_build_days", 0))
		(cr["mat_lbl"] as Label).text = "需料：%s" % String(r2.get("materials_summary", ""))
		var block_txt2: String = String(r2.get("block_reason", ""))
		var short_lbl2: Label = cr.get("short_lbl", null) as Label
		var short_txt2: String = String(r2.get("shortage_warning_text", ""))
		var has_short2: bool = bool(r2.get("has_shortage", false)) and not short_txt2.is_empty()
		if short_lbl2 != null:
			short_lbl2.text = short_txt2
			# 僅在可下單（無其他封鎖原因）時於卡面顯性預警，避免槽位滿載時雙重警語擠壓留白
			short_lbl2.visible = has_short2 and block_txt2.is_empty()
		var blk2: Label = cr["blk_lbl"]
		blk2.visible = not block_txt2.is_empty()
		blk2.text = block_txt2
		var px_txt2: String = String(r2.get("prepaid_price_text", "0.00 兩"))
		var is_gd2: bool = bool(r2.get("is_governor_discount", false))
		var px_lbl2: Label = cr["px_lbl"] as Label
		px_lbl2.text = ("%s（%d 折）" % [px_txt2, int(r2.get("governor_shipyard_discount_pct", 85))]) if is_gd2 else px_txt2
		px_lbl2.add_theme_color_override("font_color", INK_PROFIT if is_gd2 else INK_DARK)
		px_lbl2.tooltip_text = "本號現任本港商首，享現金工料費折扣與船台優先插隊" if is_gd2 else ""
		bo2.disabled = not can_ord2
		bo2.tooltip_text = block_txt2 if not block_txt2.is_empty() else (short_txt2 if has_short2 else "預付訂金下單建造此船型")
		UIMotion.sync_button_state(bo2)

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
			_order_supply_local_buttons.clear()
			_order_procure_buttons.clear()
			_order_procure_open_ids.clear()
			_order_procure_needed_map.clear()
			_order_procure_plan_cache.clear()
			_claim_new_buttons.clear()
			_claim_into_buttons.clear()
			_claim_target_opts.clear()
			_order_row_cards.clear()
			_order_keys = []
			var empty_p := PanelContainer.new()
			empty_p.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(16, 14, CARD_BAMBOO_TINT))
			_orders_list_box.add_child(empty_p)
			var evb := VBoxContainer.new()
			evb.add_theme_constant_override("separation", 6)
			empty_p.add_child(evb)
			var elbl := Label.new()
			elbl.text = "本港船台目前閒置"
			elbl.add_theme_font_override("font", _tb.bold_font())
			elbl.add_theme_font_size_override("font_size", 15)
			elbl.add_theme_color_override("font_color", INK_DARK)
			evb.add_child(elbl)
			var esub := Label.new()
			esub.text = "自左側挑選船型訂造，依備料與船台排期施工"
			esub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			esub.add_theme_font_size_override("font_size", 13)
			esub.add_theme_color_override("font_color", INK_SUB)
			evb.add_child(esub)
		call_deferred("_snap_build_scrolls")
		return

	if new_o_keys != _order_keys or _order_row_cards.is_empty():
		_clear_children(_orders_list_box)
		_order_cards.clear()
		_cancel_order_buttons.clear()
		_order_supply_local_buttons.clear()
		_order_procure_buttons.clear()
		_order_procure_needed_map.clear()
		_order_procure_plan_cache.clear()
		_claim_new_buttons.clear()
		_claim_into_buttons.clear()
		_claim_target_opts.clear()
		_order_row_cards.clear()
		_order_keys = new_o_keys.duplicate()
		for o_i in range(p_orders.size()):
			var o: Dictionary = p_orders[o_i]
			var oid: String = String(o.get("order_id", ""))
			var can_claim: bool = bool(o.get("can_claim", false))

			var card := PanelContainer.new()
			card.name = "PlayerOrderCard_%s" % oid
			card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 10, CARD_BAMBOO_TINT))
			_orders_list_box.add_child(card)
			_order_cards[oid] = card

			var vb := VBoxContainer.new()
			vb.add_theme_constant_override("separation", 6)
			card.add_child(vb)

			var h_row := HBoxContainer.new()
			h_row.add_theme_constant_override("separation", 8)
			vb.add_child(h_row)

			var ttl_lbl := Label.new()
			ttl_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl_lbl.add_theme_font_override("font", _tb.bold_font())
			ttl_lbl.add_theme_font_size_override("font_size", 15)
			ttl_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(ttl_lbl)
			h_row.add_child(ttl_lbl)

			var st_seal := UISealBadge.new()
			st_seal.setup(_assets, _tb, "備料", 36)
			h_row.add_child(st_seal)

			var st_lbl := Label.new()
			st_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			st_lbl.add_theme_font_override("font", _tb.bold_font())
			st_lbl.add_theme_font_size_override("font_size", 12)
			h_row.add_child(st_lbl)

			var money_lbl := Label.new()
			money_lbl.add_theme_font_size_override("font_size", 12)
			money_lbl.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(money_lbl)
			vb.add_child(money_lbl)

			var mat_grid := GridContainer.new()
			mat_grid.name = "OrderMatGrid_%s" % oid
			mat_grid.columns = 2
			mat_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			mat_grid.add_theme_constant_override("h_separation", 8)
			mat_grid.add_theme_constant_override("v_separation", 6)
			vb.add_child(mat_grid)

			var ready_summary_lbl := Label.new()
			ready_summary_lbl.name = "OrderReadySummaryLabel_%s" % oid
			ready_summary_lbl.text = "新船已竣工驗收完畢，可選擇獨立成隊或併入本港既有船隊。"
			ready_summary_lbl.visible = false
			ready_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			ready_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ready_summary_lbl.add_theme_font_override("font", _tb.bold_font())
			ready_summary_lbl.add_theme_font_size_override("font_size", 14)
			ready_summary_lbl.add_theme_color_override("font_color", INK_PROFIT)
			vb.add_child(ready_summary_lbl)

			var mat_rows_c: Array = []
			for mr_v in (o.get("material_rows", []) as Array):
				var mr_init: Dictionary = mr_v
				var m_gid: String = String(mr_init.get("good_id", ""))
				var m_card := PanelContainer.new()
				m_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				m_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 5, CARD_BAMBOO_TINT))
				mat_grid.add_child(m_card)

				var m_vb := VBoxContainer.new()
				m_vb.add_theme_constant_override("separation", 3)
				m_card.add_child(m_vb)

				var mr_hb := HBoxContainer.new()
				mr_hb.add_theme_constant_override("separation", 6)
				m_vb.add_child(mr_hb)

				var m_ico := TextureRect.new()
				if not m_gid.is_empty():
					m_ico.texture = _assets.get_good_texture(m_gid)
				m_ico.custom_minimum_size = Vector2(20.0, 20.0)
				m_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				m_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				m_ico.add_to_group("ui_decorative")
				mr_hb.add_child(m_ico)

				var mg_lbl := Label.new()
				mg_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				mg_lbl.add_theme_font_override("font", _tb.bold_font())
				mg_lbl.add_theme_font_size_override("font_size", 12)
				mg_lbl.add_theme_color_override("font_color", INK_DARK)
				mr_hb.add_child(mg_lbl)

				var mq_lbl := Label.new()
				mq_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mq_lbl.add_theme_font_size_override("font_size", 12)
				mq_lbl.add_theme_color_override("font_color", INK_LOSS)
				_tb.apply_numeric_font(mq_lbl)
				mr_hb.add_child(mq_lbl)

				var m_bar := UIPhysicalBar.new()
				m_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "0%", "", 14, false, 44)
				m_vb.add_child(m_bar)

				var m_hint_lbl := Label.new()
				m_hint_lbl.visible = false
				m_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				m_hint_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				m_hint_lbl.add_theme_font_size_override("font_size", 12)
				m_hint_lbl.add_theme_color_override("font_color", INK_BRONZE)
				m_vb.add_child(m_hint_lbl)

				mat_rows_c.append({"mg_lbl": mg_lbl, "mq_lbl": mq_lbl, "m_bar": m_bar, "m_hint_lbl": m_hint_lbl})

			var missing_summary_panel := PanelContainer.new()
			missing_summary_panel.name = "OrderMissingSummaryPanel_%s" % oid
			missing_summary_panel.visible = false
			missing_summary_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			missing_summary_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 5, Color(0.95, 0.91, 0.82, 1.0)))
			vb.add_child(missing_summary_panel)

			var missing_summary_lbl := Label.new()
			missing_summary_lbl.name = "OrderMissingSummaryLabel_%s" % oid
			missing_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			missing_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			missing_summary_lbl.add_theme_font_size_override("font_size", 12)
			missing_summary_lbl.add_theme_color_override("font_color", INK_BRONZE)
			_tb.apply_numeric_font(missing_summary_lbl)
			missing_summary_panel.add_child(missing_summary_lbl)

			var bld_wrap := HBoxContainer.new()
			bld_wrap.add_theme_constant_override("separation", 8)
			vb.add_child(bld_wrap)
			var b_lbl := Label.new()
			b_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_lbl.add_theme_font_size_override("font_size", 12)
			b_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(b_lbl)
			bld_wrap.add_child(b_lbl)
			var b_bar := UIPhysicalBar.new()
			b_bar.custom_minimum_size = Vector2(180.0, 16.0)
			b_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "0%", "", 16, true, 44)
			bld_wrap.add_child(b_bar)

			var footer_hb := HBoxContainer.new()
			footer_hb.add_theme_constant_override("separation", 6)
			vb.add_child(footer_hb)

			var claim_hb := HBoxContainer.new()
			claim_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			claim_hb.add_theme_constant_override("separation", 6)
			footer_hb.add_child(claim_hb)

			var btn_new := Button.new()
			btn_new.name = "BtnClaimNewFleet_%s" % oid
			btn_new.text = "獨立成隊"
			btn_new.custom_minimum_size = Vector2(96.0, 34.0)
			btn_new.add_theme_font_size_override("font_size", 14)
			_tb.style_primary_button(btn_new, [10, 4], "compact")
			UIMotion.attach_button_feedback(btn_new)
			var cap_oid1: String = oid
			btn_new.pressed.connect(func() -> void: claim_order(cap_oid1, null))
			claim_hb.add_child(btn_new)

			var opt_t := OptionButton.new()
			opt_t.name = "OptClaimTarget_%s" % oid
			opt_t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			opt_t.custom_minimum_size = Vector2(108.0, 34.0)
			opt_t.add_theme_font_size_override("font_size", 14)
			_tb.apply_numeric_font(opt_t)
			claim_hb.add_child(opt_t)

			var btn_into := Button.new()
			btn_into.name = "BtnClaimIntoFleet_%s" % oid
			btn_into.text = "併入船隊"
			btn_into.custom_minimum_size = Vector2(96.0, 34.0)
			btn_into.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_into, [10, 4], "compact")
			UIMotion.attach_button_feedback(btn_into)
			var cap_oid2: String = oid
			btn_into.pressed.connect(func() -> void:
				var sel_idx: int = opt_t.selected
				var tfid: String = String(opt_t.get_item_metadata(sel_idx)) if sel_idx >= 0 and not opt_t.disabled else ""
				claim_order(cap_oid2, tfid)
			)
			claim_hb.add_child(btn_into)

			var gather_actions_hb := HBoxContainer.new()
			gather_actions_hb.visible = false
			gather_actions_hb.add_theme_constant_override("separation", 8)
			vb.add_child(gather_actions_hb)

			var btn_sup_loc := Button.new()
			btn_sup_loc.name = "BtnSupplyOrderLocal_%s" % oid
			btn_sup_loc.text = "從本港船艙或商棧交料"
			btn_sup_loc.visible = false
			btn_sup_loc.custom_minimum_size = Vector2(186.0, 34.0)
			btn_sup_loc.add_theme_font_size_override("font_size", 14)
			btn_sup_loc.tooltip_text = "將停港船艙或本號商棧持有的缺料直接出售交入船塢收購單，加速開工"
			_tb.style_primary_button(btn_sup_loc, [10, 4], "compact")
			UIMotion.attach_button_feedback(btn_sup_loc)
			var cap_oid_sup: String = oid
			btn_sup_loc.pressed.connect(func() -> void: _supply_order_local(cap_oid_sup))
			gather_actions_hb.add_child(btn_sup_loc)

			var btn_procure := Button.new()
			btn_procure.name = "BtnProcureOrder_%s" % oid
			btn_procure.text = "指派船隊採購缺料"
			btn_procure.visible = false
			btn_procure.custom_minimum_size = Vector2(160.0, 34.0)
			btn_procure.add_theme_font_size_override("font_size", 14)
			btn_procure.tooltip_text = "查看系統擬定的缺料採購航程，並指派一艘我方船隊前往採辦運回本港"
			_tb.style_secondary_button(btn_procure, [10, 4], "compact")
			UIMotion.attach_button_feedback(btn_procure)
			var cap_oid_proc: String = oid
			btn_procure.pressed.connect(func() -> void: _toggle_order_procure_panel(cap_oid_proc))
			gather_actions_hb.add_child(btn_procure)

			var procure_panel := PanelContainer.new()
			procure_panel.name = "OrderProcurePanel_%s" % oid
			procure_panel.visible = false
			procure_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			procure_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, Color(0.94, 0.90, 0.82, 1.0)))
			vb.add_child(procure_panel)

			var proc_vb := VBoxContainer.new()
			proc_vb.add_theme_constant_override("separation", 6)
			procure_panel.add_child(proc_vb)

			var proc_plan_lbl := Label.new()
			proc_plan_lbl.name = "OrderProcurePlanLabel_%s" % oid
			proc_plan_lbl.text = "採購計畫：查詢中……"
			proc_plan_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			proc_plan_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			proc_plan_lbl.add_theme_font_size_override("font_size", 12)
			proc_plan_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_numeric_font(proc_plan_lbl)
			proc_vb.add_child(proc_plan_lbl)

			var proc_fleet_opt := OptionButton.new()
			proc_fleet_opt.name = "OptProcureFleet_%s" % oid
			proc_fleet_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			proc_fleet_opt.custom_minimum_size = Vector2(0.0, 34.0)
			proc_fleet_opt.add_theme_font_size_override("font_size", 14)
			_tb.apply_numeric_font(proc_fleet_opt)
			proc_vb.add_child(proc_fleet_opt)

			var proc_btn_hb := HBoxContainer.new()
			proc_btn_hb.add_theme_constant_override("separation", 8)
			proc_vb.add_child(proc_btn_hb)

			var proc_sp := Control.new()
			proc_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			proc_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
			proc_btn_hb.add_child(proc_sp)

			var proc_close_btn := Button.new()
			proc_close_btn.name = "BtnProcureClose_%s" % oid
			proc_close_btn.text = "收起"
			proc_close_btn.custom_minimum_size = Vector2(72.0, 34.0)
			proc_close_btn.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(proc_close_btn, [10, 4], "compact")
			UIMotion.attach_button_feedback(proc_close_btn)
			proc_close_btn.pressed.connect(func() -> void: _set_order_procure_panel_open(cap_oid_proc, false))
			proc_btn_hb.add_child(proc_close_btn)

			var proc_confirm_btn := Button.new()
			proc_confirm_btn.name = "BtnProcureConfirm_%s" % oid
			proc_confirm_btn.text = "確認派出備料"
			proc_confirm_btn.custom_minimum_size = Vector2(132.0, 34.0)
			proc_confirm_btn.add_theme_font_size_override("font_size", 14)
			_tb.style_primary_button(proc_confirm_btn, [10, 4], "compact")
			UIMotion.attach_button_feedback(proc_confirm_btn)
			proc_confirm_btn.pressed.connect(func() -> void: _confirm_order_procure_dispatch(cap_oid_proc))
			proc_btn_hb.add_child(proc_confirm_btn)
			proc_fleet_opt.item_selected.connect(func(sel_i: int) -> void:
				var ok_sel: bool = sel_i >= 0 and (not proc_fleet_opt.disabled) and (not proc_fleet_opt.is_item_disabled(sel_i))
				var cached_ok: bool = bool((_order_procure_plan_cache.get(cap_oid_proc, {}) as Dictionary).get("ok", false))
				proc_confirm_btn.disabled = (not cached_ok) or (not ok_sel)
				UIMotion.sync_button_state(proc_confirm_btn)
			)

			var proc_msg_lbl := Label.new()
			proc_msg_lbl.name = "OrderProcureMsgLabel_%s" % oid
			proc_msg_lbl.visible = false
			proc_msg_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			proc_msg_lbl.add_theme_font_size_override("font_size", 12)
			proc_msg_lbl.add_theme_color_override("font_color", INK_LOSS)
			proc_vb.add_child(proc_msg_lbl)

			var cxl_spacer := Control.new()
			cxl_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cxl_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
			footer_hb.add_child(cxl_spacer)

			var btn_cxl := Button.new()
			btn_cxl.name = "BtnCancelOrder_%s" % oid
			btn_cxl.size_flags_horizontal = Control.SIZE_SHRINK_END
			btn_cxl.custom_minimum_size = Vector2(210.0, 34.0)
			btn_cxl.add_theme_font_size_override("font_size", 14)
			btn_cxl.tooltip_text = "尚未排上船台開工前可隨時解約，退還未購料款與工錢（已購實體建材不退）"
			_tb.style_danger_button(btn_cxl, [12, 4], "compact")
			UIMotion.attach_button_feedback(btn_cxl)
			_tb.apply_numeric_font(btn_cxl)
			var cap_oid3: String = oid
			btn_cxl.pressed.connect(func() -> void: cancel_order(cap_oid3))
			footer_hb.add_child(btn_cxl)

			var blk_cxl := Label.new()
			blk_cxl.add_theme_font_size_override("font_size", 12)
			blk_cxl.add_theme_color_override("font_color", INK_SUB)
			footer_hb.add_child(blk_cxl)

			_order_row_cards[oid] = {
				"card": card,
				"ttl_lbl": ttl_lbl,
				"st_seal": st_seal,
				"st_lbl": st_lbl,
				"money_lbl": money_lbl,
				"mat_grid": mat_grid,
				"ready_summary_lbl": ready_summary_lbl,
				"mat_rows": mat_rows_c,
				"missing_summary_panel": missing_summary_panel,
				"missing_summary_lbl": missing_summary_lbl,
				"bld_wrap": bld_wrap,
				"b_lbl": b_lbl,
				"b_bar": b_bar,
				"claim_hb": claim_hb,
				"btn_new": btn_new,
				"opt_t": opt_t,
				"btn_into": btn_into,
				"gather_actions_hb": gather_actions_hb,
				"btn_sup_loc": btn_sup_loc,
				"btn_procure": btn_procure,
				"procure_panel": procure_panel,
				"proc_plan_lbl": proc_plan_lbl,
				"proc_fleet_opt": proc_fleet_opt,
				"proc_confirm_btn": proc_confirm_btn,
				"proc_close_btn": proc_close_btn,
				"proc_msg_lbl": proc_msg_lbl,
				"btn_cxl": btn_cxl,
				"blk_cxl": blk_cxl,
				"last_can_claim": can_claim,
			}

	var ct_entries: Array = []
	for ct_v in claim_targets:
		var ct: Dictionary = ct_v
		ct_entries.append({
			"meta": String(ct["fleet_id"]),
			"label": "%s　艦船（%d）" % [String(ct["display_name"]), int(ct["ship_count"])],
			"disabled": false,
		})

	for o_i2 in range(p_orders.size()):
		var o2: Dictionary = p_orders[o_i2]
		var oid2: String = String(o2.get("order_id", ""))
		var can_claim2: bool = bool(o2.get("can_claim", false))
		var can_cancel2: bool = bool(o2.get("can_cancel", false))
		var o_status2: String = String(o2.get("status", ""))
		var is_gathering2: bool = (o_status2 == Shipbuilding.STATUS_GATHERING_MATERIALS)
		var is_pending_or_gathering2: bool = is_gathering2 or (o_status2 == Shipbuilding.STATUS_PENDING)
		var can_sup_loc2: bool = is_gathering2 and bool(o2.get("can_supply_local", false))
		var oc: Dictionary = _order_row_cards[oid2]

		(oc["ttl_lbl"] as Label).text = "第 %d 單　%s" % [o_i2 + 1, String(o2.get("ship_type_name_zh", "")).replace("／", "、").replace("/", "、")]
		var st_seal2: UISealBadge = oc["st_seal"]
		var is_pending2: bool = (o_status2 == Shipbuilding.STATUS_PENDING)
		st_seal2.set_seal_text("待領" if can_claim2 else ("在建" if o_status2 == Shipbuilding.STATUS_BUILDING else ("待啟" if is_pending2 else "備料")))
		var st_lbl2: Label = oc["st_lbl"]
		st_lbl2.text = String(o2.get("status_label", o_status2))
		st_lbl2.add_theme_color_override("font_color", INK_PROFIT if can_claim2 else INK_BRONZE)

		var m_str: String = "訂金 %s　已購料 %s" % [
			String(o2.get("prepaid_price_text", "0.00 兩")),
			String(o2.get("spent_material_cost_text", "0.00 兩")),
		]
		if bool(o2.get("has_escalated", false)):
			m_str += "　已追價"
		(oc["money_lbl"] as Label).text = m_str

		var mat_grid2: GridContainer = oc.get("mat_grid", null) as GridContainer
		if mat_grid2 != null:
			mat_grid2.visible = not can_claim2
		var ready_sum2: Label = oc.get("ready_summary_lbl", null) as Label
		if ready_sum2 != null:
			ready_sum2.visible = can_claim2
			if can_claim2:
				ready_sum2.text = "「%s」已竣工驗收完畢，可選擇獨立成隊或併入既有船隊。" % String(o2.get("ship_type_name_zh", "新船")).replace("／", "、").replace("/", "、")

		var mats2: Array = o2.get("material_rows", []) as Array
		var m_rows2: Array = oc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrc: Dictionary = m_rows2[mi]
			(mrc["mg_lbl"] as Label).text = String(mr2.get("name_zh", ""))
			var mq_lbl2: Label = mrc["mq_lbl"]
			mq_lbl2.text = "%s 件（需 %s 件）" % [String(mr2.get("received_text", "0")), String(mr2.get("required_text", "0"))]
			var m_pct2: int = clampi(int(mr2.get("ratio_bp", 0)) / 100, 0, 100)
			mq_lbl2.add_theme_color_override("font_color", INK_PROFIT if m_pct2 >= 100 else INK_LOSS)
			(mrc["m_bar"] as UIPhysicalBar).set_value(m_pct2, "%d%%" % m_pct2, "備料進度 %d%%" % m_pct2)
			var m_hint_lbl2: Label = mrc["m_hint_lbl"]
			var rem_raw2: int = int(mr2.get("remaining_raw", 0))
			if is_pending_or_gathering2 and rem_raw2 > 0:
				var sp_ports_txt: String = String(mr2.get("specialty_ports_text", "")).strip_edges()
				if is_pending2:
					if not sp_ports_txt.is_empty():
						m_hint_lbl2.text = "已收訂金排隊中，次日結算後即掛出收購單；建議來源港：%s" % sp_ports_txt
					else:
						m_hint_lbl2.text = "已收訂金排隊中，推進至次日結算後即掛出收購單並開工備料"
				elif not sp_ports_txt.is_empty():
					m_hint_lbl2.text = "缺料提示：建議來源港（%s）；購回賣入本港市場即可自動撥入開工" % sp_ports_txt
				else:
					m_hint_lbl2.text = "缺料提示：船塢已於本港掛出收購單，購回缺料賣入本港市場即可自動撥入開工"
				m_hint_lbl2.visible = true
			else:
				m_hint_lbl2.visible = false

		var is_bld: bool = (o_status2 == Shipbuilding.STATUS_BUILDING)
		(oc["bld_wrap"] as HBoxContainer).visible = is_bld
		if is_bld:
			(oc["b_lbl"] as Label).text = "施工尚餘 %d 天（共 %d 天）" % [
				int(o2.get("remaining_build_days", 0)),
				int(o2.get("total_build_days", 1)),
			]
			var b_pct: int = clampi(int(o2.get("build_progress_bp", 0)) / 100, 0, 100)
			(oc["b_bar"] as UIPhysicalBar).set_value(b_pct, "%d%%" % b_pct, "施工進度 %d%%" % b_pct)

		var claim_hb2: HBoxContainer = oc["claim_hb"]
		var gather_actions_hb2: HBoxContainer = oc["gather_actions_hb"]
		var btn_sup_loc2: Button = oc["btn_sup_loc"]
		var btn_procure2: Button = oc["btn_procure"]
		var procure_panel2: PanelContainer = oc["procure_panel"]
		var btn_cxl2: Button = oc["btn_cxl"]
		var blk_cxl2: Label = oc["blk_cxl"]
		claim_hb2.visible = can_claim2
		var has_raw_shortfall2: bool = false
		for mr_chk_v in mats2:
			if int((mr_chk_v as Dictionary).get("remaining_raw", 0)) > 0:
				has_raw_shortfall2 = true
				break
		var needed_units2: Dictionary = _calc_order_missing_after_wh(o2) if is_pending_or_gathering2 else {}
		var miss_txt2: String = _format_missing_materials_text(needed_units2, has_raw_shortfall2) if (not can_claim2 and is_pending_or_gathering2) else ""
		var miss_panel2: PanelContainer = oc.get("missing_summary_panel", null) as PanelContainer
		var miss_lbl2: Label = oc.get("missing_summary_lbl", null) as Label
		if miss_panel2 != null and miss_lbl2 != null:
			miss_panel2.visible = not miss_txt2.is_empty()
			miss_lbl2.text = miss_txt2
			miss_lbl2.add_theme_color_override("font_color", INK_LOSS if not needed_units2.is_empty() else INK_PROFIT)
		if is_pending_or_gathering2 and not needed_units2.is_empty():
			_order_procure_needed_map[oid2] = needed_units2
		else:
			_order_procure_needed_map.erase(oid2)
			_order_procure_open_ids.erase(oid2)
		var can_procure2: bool = (not can_claim2) and is_pending_or_gathering2 and (not needed_units2.is_empty())
		btn_sup_loc2.visible = (not can_claim2) and can_sup_loc2
		if btn_sup_loc2.visible:
			btn_sup_loc2.disabled = false
			UIMotion.sync_button_state(btn_sup_loc2)
			_order_supply_local_buttons[oid2] = btn_sup_loc2
		else:
			_order_supply_local_buttons.erase(oid2)
		btn_procure2.visible = can_procure2
		if can_procure2:
			btn_procure2.disabled = false
			btn_procure2.text = "收起備料指派" if bool(_order_procure_open_ids.get(oid2, false)) else "指派船隊採購缺料"
			UIMotion.sync_button_state(btn_procure2)
			_order_procure_buttons[oid2] = btn_procure2
		else:
			_order_procure_buttons.erase(oid2)
		gather_actions_hb2.visible = btn_sup_loc2.visible or btn_procure2.visible
		if can_procure2 and bool(_order_procure_open_ids.get(oid2, false)):
			procure_panel2.visible = true
			_refresh_order_procure_panel(oid2, oc)
		else:
			procure_panel2.visible = false
		btn_cxl2.visible = (not can_claim2) and can_cancel2
		blk_cxl2.visible = (not can_claim2) and (not can_cancel2)

		if can_claim2:
			var opt_t2: OptionButton = oc["opt_t"]
			var prev_ct: String = _selected_opt_meta(opt_t2)
			ThemeBuilder.sync_option_button_items(opt_t2, ct_entries, prev_ct, "暫無可併船隊")
			var btn_into2: Button = oc["btn_into"]
			btn_into2.disabled = claim_targets.is_empty()
			UIMotion.sync_button_state(btn_into2)
			_claim_new_buttons[oid2] = oc["btn_new"]
			_claim_into_buttons[oid2] = btn_into2
			_claim_target_opts[oid2] = opt_t2
			_cancel_order_buttons.erase(oid2)
		elif can_cancel2:
			btn_cxl2.text = "退單（退 %s）" % String(o2.get("refund_est_text", "0.00 兩"))
			btn_cxl2.tooltip_text = "尚未排上船台開工前可隨時解約，退還未購料款與工錢（已購實體建材不退）"
			UIMotion.sync_button_state(btn_cxl2)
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

	call_deferred("_snap_build_scrolls")


func _snap_build_scrolls() -> void:
	_snap_scroll_height(_catalog_scroll, _catalog_list_box, CATALOG_SCROLL_MAX_H)
	_snap_scroll_height(_orders_scroll, _orders_list_box, ORDERS_SCROLL_MAX_H)


func _style_fleet_chip(btn: Button, is_selected: bool) -> void:
	var key: String = "UI_Tab_Active_Bronze" if is_selected else "UI_Tab_Inactive_WoodWell"
	var norm_sb: StyleBoxTexture = _assets.build_configured_stylebox(key, [12, 12, 6, 6], Color(0.98, 0.96, 0.94, 1.0) if is_selected else Color.WHITE)
	var hov_sb: StyleBoxTexture = _assets.build_configured_stylebox(key, [12, 12, 6, 6], Color(1.08, 1.06, 1.02, 1.0))
	var fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB")) if is_selected else _assets.color_of("wood_well_text", Color("#EDE4D3"))
	btn.add_theme_stylebox_override("normal", norm_sb)
	btn.add_theme_stylebox_override("hover", hov_sb)
	btn.add_theme_stylebox_override("pressed", norm_sb)
	btn.add_theme_stylebox_override("disabled", norm_sb)
	btn.add_theme_color_override("font_color", fg)
	btn.add_theme_color_override("font_hover_color", fg)
	btn.add_theme_color_override("font_pressed_color", fg)
	btn.add_theme_font_override("font", _tb.bold_font() if is_selected else _tb.body_font())
	btn.add_theme_constant_override("outline_size", 0)
	UIMotion.sync_button_state(btn)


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
			btn_f.custom_minimum_size = Vector2(0.0, 34.0)
			btn_f.add_theme_font_size_override("font_size", 14)
			_tb.apply_numeric_font(btn_f)
			if is_sel:
				_style_fleet_chip(btn_f, true)
			else:
				_style_fleet_chip(btn_f, false)
			UIMotion.attach_button_feedback(btn_f)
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
		bf2.text = "%s（%d 艘）" % [String(fl_d2.get("display_name", fid2)), int(fl_d2.get("ship_count", 0))]
		if bool(fr["last_sel"]) != is_sel2:
			fr["last_sel"] = is_sel2
			_style_fleet_chip(bf2, is_sel2)

	_ops_selected_summary_lbl.text = "%s　耐久 %s　貨艙 %s 格（上限 %s 格，%s）　%s" % [
		String(sel.get("display_name", "")),
		String(sel.get("hull_pct_text", "100%")),
		String(sel.get("cargo_used_text", "0")).trim_suffix(".0"),
		String(sel.get("cargo_cap_text", "0")).trim_suffix(".0"),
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
			row_p.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
			_ops_ships_box.add_child(row_p)

			var shb := HBoxContainer.new()
			shb.add_theme_constant_override("separation", 10)
			row_p.add_child(shb)

			var ico := TextureRect.new()
			ico.texture = _assets.get_ship_texture(stid)
			ico.custom_minimum_size = Vector2(OPS_SHIP_ICON_PX, OPS_SHIP_ICON_PX)
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			ico.add_to_group("ui_decorative")
			shb.add_child(ico)

			var svb := VBoxContainer.new()
			svb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			svb.add_theme_constant_override("separation", 4)
			shb.add_child(svb)

			var top_line := HBoxContainer.new()
			top_line.add_theme_constant_override("separation", 8)
			svb.add_child(top_line)

			var snm := Label.new()
			snm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			snm.add_theme_font_override("font", _tb.bold_font())
			snm.add_theme_font_size_override("font_size", 14)
			snm.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(snm)
			top_line.add_child(snm)

			var hull_bar := UIPhysicalBar.new()
			hull_bar.custom_minimum_size = Vector2(180.0, 0.0)
			hull_bar.size_flags_horizontal = Control.SIZE_SHRINK_END
			hull_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hull_bar.setup(_assets, _tb, UIPhysicalBar.MODE_HULL, 100, "100%", "船體耐久", 16, true, 44)
			top_line.add_child(hull_bar)

			var stat_lbl := Label.new()
			stat_lbl.add_theme_font_size_override("font_size", 12)
			stat_lbl.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(stat_lbl)
			svb.add_child(stat_lbl)

			_ops_ship_rows[sid] = {"snm": snm, "hull_bar": hull_bar, "stat_lbl": stat_lbl}

			var rcard := PanelContainer.new()
			rcard.name = "ShipReorgRow_%s" % sid
			rcard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			rcard.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
			_ops_reorg_ships_box.add_child(rcard)

			var rhb := HBoxContainer.new()
			rhb.add_theme_constant_override("separation", 8)
			rcard.add_child(rhb)

			var r_vb := VBoxContainer.new()
			r_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			r_vb.add_theme_constant_override("separation", 2)
			rhb.add_child(r_vb)

			var r_nm := Label.new()
			r_nm.add_theme_font_override("font", _tb.bold_font())
			r_nm.add_theme_font_size_override("font_size", 14)
			r_nm.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(r_nm)
			r_vb.add_child(r_nm)

			var r_sub := Label.new()
			r_sub.add_theme_font_size_override("font_size", 12)
			r_sub.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(r_sub)
			r_vb.add_child(r_sub)

			var btn_sp := Button.new()
			btn_sp.name = "BtnSplitShip_%s" % sid
			btn_sp.text = "拆出新隊"
			btn_sp.custom_minimum_size = Vector2(96.0, 34.0)
			btn_sp.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_sp, [10, 4], "compact")
			UIMotion.attach_button_feedback(btn_sp, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
			var cap_sid_sp: String = sid
			btn_sp.pressed.connect(func() -> void: split_ship(_selected_fleet_id, cap_sid_sp))
			rhb.add_child(btn_sp)
			_split_buttons[sid] = btn_sp

			var btn_tr := Button.new()
			btn_tr.name = "BtnTransferShip_%s" % sid
			btn_tr.text = "調撥船隊"
			btn_tr.custom_minimum_size = Vector2(96.0, 34.0)
			btn_tr.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_tr, [10, 4], "compact")
			UIMotion.attach_button_feedback(btn_tr, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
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
	_btn_ops_repair.text = String(r_spec.get("label", "船況完好"))
	_btn_ops_repair.disabled = not bool(r_spec.get("enabled", false))
	_btn_ops_repair.tooltip_text = String(r_spec.get("tooltip_text", ""))
	_tb.apply_numeric_font(_btn_ops_repair)
	if bool(r_spec.get("is_danger", false)):
		_tb.style_danger_button(_btn_ops_repair, [12, 5], "regular")
	elif bool(r_spec.get("enabled", false)):
		_tb.style_primary_button(_btn_ops_repair, [12, 5], "regular")
	else:
		_tb.style_secondary_button(_btn_ops_repair, [12, 5], "regular")
	UIMotion.sync_button_state(_btn_ops_repair)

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
		var lbl_txt: String = "%s　艦船（%d）　餘艙 %s" % [
			String(td.get("display_name", t_fid)),
			int(td.get("ship_count", 0)),
			String(td.get("remaining_cargo_space_text", "0")),
		]
		if not t_rec:
			lbl_txt += "　維修中"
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
	ThemeBuilder.sync_option_button_items(_opt_transfer_target, target_entries, pick_tr, "暫無他隊停泊本港")
	ThemeBuilder.sync_option_button_items(_opt_merge_target, target_entries, pick_mg, "暫無他隊停泊本港")
	if valid_target_count <= 0:
		_opt_transfer_target.disabled = true
		_opt_merge_target.disabled = true

	var can_reorg: bool = bool(sel.get("can_reorganize", false))
	var can_split: bool = bool(sel.get("can_split", false))
	var can_transfer: bool = can_reorg and valid_target_count > 0

	for s_i2 in range(ships_arr.size()):
		var sh2: Dictionary = ships_arr[s_i2]
		var sid2: String = String(sh2.get("ship_id", ""))
		var stid2: String = String(sh2.get("ship_type_id", ""))
		var ship_label_zh: String = "第 %d 艦　%s" % [s_i2 + 1, String(sh2.get("type_name_zh", stid2)).replace("／", "、").replace("/", "、")]

		var sr_c: Dictionary = _ops_ship_rows[sid2]
		(sr_c["snm"] as Label).text = ship_label_zh
		(sr_c["stat_lbl"] as Label).text = "%s　艙容 %s 格　水手 %d 人（滿編 %d 人）　火炮 %d 門" % [
			String(sh2.get("draft_zh", "")),
			String(sh2.get("cargo_cap_text", "0")).trim_suffix(".0"),
			int(sh2.get("crew_count", 0)),
			int(sh2.get("max_crew", 0)),
			int(sh2.get("cannons", 0)),
		]
		var pct_str2: String = _session.format_frac_decimal(sh2.get("hull_bf", []), 3)
		var hull_pct_i: int = clampi(int(roundf((pct_str2.to_float() if pct_str2.is_valid_float() else 1.0) * 100.0)), 0, 100)
		var hull_txt2: String = String(sh2.get("hull_pct_text", "100%"))
		(sr_c["hull_bar"] as UIPhysicalBar).set_value(hull_pct_i, hull_txt2, "船體耐久 %s" % hull_txt2)

		var rr_c: Dictionary = _ops_reorg_rows[sid2]
		(rr_c["r_nm"] as Label).text = ship_label_zh
		(rr_c["r_sub"] as Label).text = "艙容 %s 格　耐久 %s" % [String(sh2.get("cargo_cap_text", "0")).trim_suffix(".0"), hull_txt2]
		var btn_sp2: Button = rr_c["btn_sp"]
		btn_sp2.disabled = not can_split
		UIMotion.sync_button_state(btn_sp2)
		var btn_tr2: Button = rr_c["btn_tr"]
		btn_tr2.disabled = not can_transfer
		var tr_flag: int = 1 if can_transfer else 0
		if int(rr_c["last_can_tr"]) != tr_flag:
			rr_c["last_can_tr"] = tr_flag
			if can_transfer:
				_tb.style_primary_button(btn_tr2, [10, 4], "compact")
			else:
				_tb.style_secondary_button(btn_tr2, [10, 4], "compact")
		UIMotion.sync_button_state(btn_tr2)

	_btn_merge_fleet.disabled = not can_transfer
	UIMotion.sync_button_state(_btn_merge_fleet)
	call_deferred("_snap_ops_scrolls")


func _snap_ops_scrolls() -> void:
	_snap_scroll_height(_ops_ships_scroll, _ops_ships_box, OPS_SCROLL_MAX_H)
	_snap_scroll_height(_ops_reorg_scroll, _ops_reorg_ships_box, OPS_REORG_MAX_H)


func _render_page_projects() -> void:
	var pd: Dictionary = _session.build_port_projects_ui_data(_city_id)
	_last_projects_data = pd
	if pd.is_empty():
		return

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

			var p_frame := UIPaperGridFrame.new()
			p_frame.setup(_assets, _tb)
			p_frame.name = "ProjectPaperGrid_%s" % pt
			p_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			p_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
			_proj_cards_box.add_child(p_frame)
			_project_cards[pt] = p_frame

			var cvb: VBoxContainer = p_frame.body_container()

			var c_hdr := HBoxContainer.new()
			c_hdr.add_theme_constant_override("separation", 8)
			cvb.add_child(c_hdr)

			var c_ttl := Label.new()
			c_ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			c_ttl.add_theme_font_override("font", _tb.bold_font())
			c_ttl.add_theme_font_size_override("font_size", 16)
			c_ttl.add_theme_color_override("font_color", INK_DARK)
			c_hdr.add_child(c_ttl)

			var st_seal := UISealBadge.new()
			st_seal.setup(_assets, _tb, "籌備", 36)
			c_hdr.add_child(st_seal)

			var ben_lbl := Label.new()
			ben_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			ben_lbl.add_theme_font_size_override("font_size", 12)
			ben_lbl.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(ben_lbl)
			cvb.add_child(ben_lbl)

			var fee_lbl := Label.new()
			fee_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			fee_lbl.add_theme_font_size_override("font_size", 13)
			fee_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(fee_lbl)
			cvb.add_child(fee_lbl)

			var rule := UIInkDivider.new()
			rule.setup(_assets, 8, 1)
			cvb.add_child(rule)

			var mats_scroll := ScrollContainer.new()
			mats_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			mats_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
			mats_scroll.custom_minimum_size = Vector2(0.0, 220.0)
			mats_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
			cvb.add_child(mats_scroll)

			var mats_vb := VBoxContainer.new()
			mats_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			mats_vb.add_theme_constant_override("separation", 8)
			_tb.wrap_scroll_content(mats_scroll, mats_vb, 14)

			var mat_rows_c: Array = []
			for mr_v in (pr.get("materials", []) as Array):
				var mr: Dictionary = mr_v
				var gid: String = String(mr.get("good_id", ""))
				var m_card := PanelContainer.new()
				m_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 6, CARD_BAMBOO_TINT))
				mats_vb.add_child(m_card)
				var m_row_vb := VBoxContainer.new()
				m_row_vb.add_theme_constant_override("separation", 4)
				m_card.add_child(m_row_vb)

				var top_m := HBoxContainer.new()
				top_m.add_theme_constant_override("separation", 6)
				m_row_vb.add_child(top_m)

				var g_ico := TextureRect.new()
				g_ico.texture = _assets.get_good_texture(gid)
				g_ico.custom_minimum_size = Vector2(PROJ_GOOD_ICON_PX, PROJ_GOOD_ICON_PX)
				g_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				g_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				g_ico.add_to_group("ui_decorative")
				top_m.add_child(g_ico)

				var g_nm := Label.new()
				g_nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				g_nm.add_theme_font_size_override("font_size", 13)
				g_nm.add_theme_color_override("font_color", INK_DARK)
				top_m.add_child(g_nm)

				var g_q := Label.new()
				g_q.add_theme_font_size_override("font_size", 13)
				g_q.add_theme_color_override("font_color", INK_DARK)
				_tb.apply_bold_numeric_font(g_q)
				top_m.add_child(g_q)

				var bot_m := HBoxContainer.new()
				bot_m.add_theme_constant_override("separation", 6)
				m_row_vb.add_child(bot_m)

				var m_bar := UIPhysicalBar.new()
				m_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				m_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				m_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "0%", "備料進度", 14, false, 44)
				bot_m.add_child(m_bar)

				var px_line := Label.new()
				px_line.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				px_line.add_theme_font_size_override("font_size", 12)
				px_line.add_theme_color_override("font_color", INK_SUB)
				_tb.apply_numeric_font(px_line)
				bot_m.add_child(px_line)
				mat_rows_c.append({"g_nm": g_nm, "g_q": g_q, "m_bar": m_bar, "px_line": px_line})

			var flex_p := Control.new()
			flex_p.size_flags_vertical = Control.SIZE_EXPAND_FILL
			flex_p.mouse_filter = Control.MOUSE_FILTER_IGNORE
			cvb.add_child(flex_p)

			var act_vb := VBoxContainer.new()
			act_vb.add_theme_constant_override("separation", 6)
			cvb.add_child(act_vb)

			var state_d: Dictionary = {
				"pt": pt,
				"pid": String(pr.get("project_id", "")),
				"last_can_start": -1,
				"last_has_fl": -1,
				"last_wh_ok": -1,
			}

			var box_confirm := VBoxContainer.new()
			box_confirm.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_confirm)
			var c_lbl := Label.new()
			c_lbl.add_theme_font_override("font", _tb.bold_font())
			c_lbl.add_theme_font_size_override("font_size", 12)
			c_lbl.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_bold_numeric_font(c_lbl)
			box_confirm.add_child(c_lbl)
			var c_hb := HBoxContainer.new()
			c_hb.add_theme_constant_override("separation", 6)
			box_confirm.add_child(c_hb)
			var btn_ok := Button.new()
			btn_ok.name = "BtnConfirmStartProject_%s" % pt
			btn_ok.text = "確認立項扣款"
			btn_ok.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_ok.custom_minimum_size = Vector2(0.0, 36.0)
			btn_ok.add_theme_font_size_override("font_size", 14)
			_tb.style_primary_button(btn_ok, [10, 4], "regular")
			UIMotion.attach_button_feedback(btn_ok)
			var cap_pt_ok: String = pt
			btn_ok.pressed.connect(func() -> void: start_port_project_direct(cap_pt_ok))
			c_hb.add_child(btn_ok)
			var btn_no := Button.new()
			btn_no.name = "BtnCancelStartProject_%s" % pt
			btn_no.text = "取消"
			btn_no.custom_minimum_size = Vector2(74.0, 36.0)
			btn_no.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_no, [10, 4], "regular")
			UIMotion.attach_button_feedback(btn_no)
			btn_no.pressed.connect(func() -> void:
				_pending_confirm_project_type = ""
				refresh()
			)
			c_hb.add_child(btn_no)

			var box_start := VBoxContainer.new()
			box_start.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_start)
			var btn_st := Button.new()
			btn_st.name = "BtnStartProject_%s" % pt
			btn_st.custom_minimum_size = Vector2(0.0, 38.0)
			btn_st.add_theme_font_size_override("font_size", 14)
			_tb.apply_numeric_font(btn_st)
			UIMotion.attach_button_feedback(btn_st, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
			var cap_pt_st: String = pt
			btn_st.pressed.connect(func() -> void:
				_pending_confirm_project_type = cap_pt_st
				refresh()
			)
			box_start.add_child(btn_st)
			var no_cash := Label.new()
			no_cash.text = "尚缺庫銀支付立項規費"
			no_cash.add_theme_font_size_override("font_size", 12)
			no_cash.add_theme_color_override("font_color", INK_LOSS)
			box_start.add_child(no_cash)

			var box_locked := VBoxContainer.new()
			box_locked.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_locked)
			var btn_lk := Button.new()
			btn_lk.name = "BtnStartProject_%s" % pt
			btn_lk.text = "前置未滿"
			btn_lk.disabled = true
			btn_lk.custom_minimum_size = Vector2(0.0, 36.0)
			btn_lk.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_lk, [10, 4], "regular")
			UIMotion.attach_button_feedback(btn_lk)
			box_locked.add_child(btn_lk)
			var lk_lbl := Label.new()
			lk_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			lk_lbl.add_theme_font_size_override("font_size", 12)
			lk_lbl.add_theme_color_override("font_color", INK_LOSS)
			box_locked.add_child(lk_lbl)

			var box_gather := VBoxContainer.new()
			box_gather.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_gather)
			var opt_f := OptionButton.new()
			opt_f.name = "OptSupplyFleet_%s" % pt
			opt_f.custom_minimum_size = Vector2(0.0, 34.0)
			opt_f.add_theme_font_size_override("font_size", 14)
			_tb.apply_numeric_font(opt_f)
			box_gather.add_child(opt_f)
			var sup_hb := HBoxContainer.new()
			sup_hb.add_theme_constant_override("separation", 6)
			box_gather.add_child(sup_hb)
			var btn_sf := Button.new()
			btn_sf.name = "BtnSupplyFromFleet_%s" % pt
			btn_sf.text = "船艙投料"
			btn_sf.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_sf.custom_minimum_size = Vector2(0.0, 34.0)
			btn_sf.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_sf, [8, 3], "compact")
			UIMotion.attach_button_feedback(btn_sf)
			btn_sf.pressed.connect(func() -> void:
				var sel_i: int = opt_f.selected
				var sel_fid: String = String(opt_f.get_item_metadata(sel_i)) if sel_i >= 0 and not opt_f.disabled else ""
				supply_project_from_fleet(String(state_d["pid"]), sel_fid)
			)
			sup_hb.add_child(btn_sf)
			var btn_sw := Button.new()
			btn_sw.name = "BtnSupplyFromWh_%s" % pt
			btn_sw.text = "商棧投料"
			btn_sw.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_sw.custom_minimum_size = Vector2(0.0, 34.0)
			btn_sw.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_sw, [8, 3], "compact")
			UIMotion.attach_button_feedback(btn_sw)
			btn_sw.pressed.connect(func() -> void: supply_project_from_warehouse(String(state_d["pid"])))
			sup_hb.add_child(btn_sw)
			var wh_hint := Label.new()
			wh_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			wh_hint.add_theme_font_size_override("font_size", 12)
			wh_hint.add_theme_color_override("font_color", INK_SUB)
			box_gather.add_child(wh_hint)

			var box_building := VBoxContainer.new()
			box_building.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_building)
			var bld_lbl := Label.new()
			bld_lbl.add_theme_font_override("font", _tb.bold_font())
			bld_lbl.add_theme_font_size_override("font_size", 13)
			bld_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(bld_lbl)
			box_building.add_child(bld_lbl)
			var bld_bar := UIPhysicalBar.new()
			bld_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			bld_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "0%", "工程施工進度", 16, true, 44)
			box_building.add_child(bld_bar)

			var box_done := VBoxContainer.new()
			box_done.add_theme_constant_override("separation", 6)
			act_vb.add_child(box_done)
			var done_plaque := PanelContainer.new()
			done_plaque.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, CARD_BAMBOO_TINT))
			box_done.add_child(done_plaque)
			var done_lbl := Label.new()
			done_lbl.text = "工程已竣工並永久生效"
			done_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			done_lbl.add_theme_font_override("font", _tb.bold_font())
			done_lbl.add_theme_font_size_override("font_size", 13)
			done_lbl.add_theme_color_override("font_color", INK_PROFIT)
			done_plaque.add_child(done_lbl)

			_proj_card_caches[pt] = {
				"card": p_frame,
				"c_ttl": c_ttl,
				"st_seal": st_seal,
				"ben_lbl": ben_lbl,
				"fee_lbl": fee_lbl,
				"rule": rule,
				"mats_scroll": mats_scroll,
				"mats_vb": mats_vb,
				"mat_rows": mat_rows_c,
				"flex_p": flex_p,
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
				"bld_bar": bld_bar,
				"box_done": box_done,
			}

	for p_v2 in projects:
		var pr2: Dictionary = p_v2
		var pt2: String = String(pr2.get("project_type", ""))
		var pid2: String = String(pr2.get("project_id", ""))
		var st_s2: String = String(pr2.get("status", ""))
		var pc: Dictionary = _proj_card_caches[pt2]
		var st_d: Dictionary = pc["state"]
		st_d["pid"] = pid2
		var is_completed: bool = (st_s2 == PortProjects.STATUS_COMPLETED)
		var p_frame2: UIPaperGridFrame = pc["card"] as UIPaperGridFrame
		p_frame2.size_flags_vertical = Control.SIZE_SHRINK_BEGIN if is_completed else Control.SIZE_EXPAND_FILL

		(pc["c_ttl"] as Label).text = String(pr2.get("display_name_zh", pt2))
		var seal_txt2: String = "竣工" if is_completed else (
			"施工" if st_s2 == PortProjects.STATUS_BUILDING else (
				"籌料" if st_s2 == PortProjects.STATUS_GATHERING_MATERIALS else (
					"待啟" if st_s2 == PortProjects.STATUS_AVAILABLE else "未開"
				)
			)
		)
		(pc["st_seal"] as UISealBadge).set_seal_text(seal_txt2)
		(pc["ben_lbl"] as Label).text = String(pr2.get("benefit_summary", ""))
		var spon_lbl2: String = String(pr2.get("sponsor_label", ""))
		var fee_lbl2: Label = pc["fee_lbl"] as Label
		fee_lbl2.visible = not is_completed
		fee_lbl2.text = "規費 %s　工期 %d 天%s" % [
			String(pr2.get("cash_fee_text", "0.00 兩")),
			int(pr2.get("build_days", 1)),
			("　" + spon_lbl2) if not spon_lbl2.is_empty() else "",
		]
		(pc["rule"] as Control).visible = not is_completed
		(pc["mats_scroll"] as ScrollContainer).visible = not is_completed
		(pc["flex_p"] as Control).visible = not is_completed

		var mats2: Array = pr2.get("materials", []) as Array
		var m_rows2: Array = pc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrc: Dictionary = m_rows2[mi]
			var gid2: String = String(mr2.get("good_id", ""))
			(mrc["g_nm"] as Label).text = String(mr2.get("name_zh", gid2))
			(mrc["g_q"] as Label).text = "%s 件（需 %s 件）" % [String(mr2.get("received_text", "0")), String(mr2.get("required_text", "0"))]
			var m_pct2: int = clampi(int(mr2.get("ratio_bp", 0)) / 100, 0, 100)
			(mrc["m_bar"] as UIPhysicalBar).set_value(m_pct2, "%d%%" % m_pct2, "備料 %d%%" % m_pct2)
			(mrc["px_line"] as Label).text = "急單 %s" % String(mr2.get("buy_order_price_text", "—"))

		var is_avail: bool = (st_s2 == PortProjects.STATUS_AVAILABLE)
		var can_start: bool = bool(pr2.get("can_start", false))
		var show_confirm: bool = is_avail and _pending_confirm_project_type == pt2 and can_start
		var show_start: bool = is_avail and not show_confirm
		var show_locked: bool = (st_s2 == PortProjects.STATUS_LOCKED_PREREQ)
		var show_gather: bool = (st_s2 == PortProjects.STATUS_GATHERING_MATERIALS)
		var show_build: bool = (st_s2 == PortProjects.STATUS_BUILDING)
		var p_card_ctrl: Control = pc["card"] as Control
		p_card_ctrl.size_flags_vertical = Control.SIZE_SHRINK_BEGIN if is_completed else Control.SIZE_EXPAND_FILL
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
			UIMotion.sync_button_state(btn_st2)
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
				var item_txt: String = "%s（%s）" % [String(fo.get("display_name", fid_s)), String(fo.get("supplyable_text", "0 件"))]
				if is_tr_funded:
					item_txt = "%s　公庫採購" % String(fo.get("display_name", fid_s))
				elif bool(fo.get("is_repairing", false)):
					item_txt = "%s　維修中" % String(fo.get("display_name", fid_s))
				fl_entries.append({"meta": fid_s, "label": item_txt, "disabled": not ok_sup})
				if ok_sup:
					has_usable_fl = true
					if first_usable_fl.is_empty():
						first_usable_fl = fid_s
					if fid_s == prev_fl_meta:
						prev_fl_usable = true
			var pick_fl_meta: String = prev_fl_meta if prev_fl_usable else first_usable_fl
			ThemeBuilder.sync_option_button_items(opt_f2, fl_entries, pick_fl_meta, "本港暫無泊船")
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
			UIMotion.sync_button_state(btn_sf2)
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
			UIMotion.sync_button_state(btn_sw2)
			_project_supply_wh_buttons[pt2] = btn_sw2
			var wh_hint2: Label = pc["wh_hint"]
			wh_hint2.visible = is_tr_funded or not wh_ok2
			wh_hint2.text = (
				"公庫工程禁私人免稅直投，請走公開市場急單"
				if is_tr_funded else String(pr2.get("warehouse_supply_disabled_reason", "商棧暫無對應建材"))
			)
		elif show_build:
			var rem_d: int = int(pr2.get("remaining_build_days", 0))
			var tot_d: int = int(pr2.get("build_days", 1))
			(pc["bld_lbl"] as Label).text = "施工尚餘 %d 天（共 %d 天）" % [rem_d, tot_d]
			var bp_pct: int = clampi(int(pr2.get("build_progress_bp", 0)) / 100, 0, 100)
			(pc["bld_bar"] as UIPhysicalBar).set_value(bp_pct, "%d%%" % bp_pct, "施工進度 %d%%" % bp_pct)

	call_deferred("_snap_project_scrolls")


func _snap_project_scrolls() -> void:
	for pt_k in _proj_card_caches:
		var pc: Dictionary = _proj_card_caches[pt_k]
		var sc: ScrollContainer = pc["mats_scroll"] as ScrollContainer
		if sc.visible:
			_snap_scroll_height(sc, pc["mats_vb"] as VBoxContainer, PROJ_MATS_MAX_H)


func _scroll_orders_to_bottom() -> void:
	if _orders_scroll == null:
		return
	var vb: ScrollBar = _orders_scroll.get_v_scroll_bar()
	if vb != null:
		_orders_scroll.scroll_vertical = int(vb.max_value)


func order_ship(ship_type_id: String) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_order_ship(_city_id, ship_type_id)
	var ok: bool = bool(res.get("ok", false))
	var msg: String = String(res.get("message", res.get("error", "")))
	AudioSvc.play_sfx_static("SFX_Stamp_Seal" if ok else "SFX_UI_BlockedWood")
	_set_status_banner(msg, not ok)
	refresh()
	if ok:
		call_deferred("_scroll_orders_to_bottom")
	world_state_mutated.emit(msg)
	return res


func _supply_order_local(order_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty() or order_id.is_empty():
		return {"ok": false, "error": "船塢尚未開啟"}
	var res: Dictionary = _session.execute_shipyard_supply_order_materials(_city_id, order_id)
	var msg: String = String(res.get("message", res.get("error", "")))
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Cargo_Load")
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
	refresh()
	if not msg.is_empty():
		world_state_mutated.emit(msg)
	return res


func _calc_order_needed_units(order_dict: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var qs: int = maxi(1, _session.qty_scale()) if _session != null else 1
	for mr_v in (order_dict.get("material_rows", []) as Array):
		var mr: Dictionary = mr_v
		var rem_raw: int = int(mr.get("remaining_raw", 0))
		var gid: String = String(mr.get("good_id", ""))
		if not gid.is_empty() and rem_raw > 0:
			out[gid] = int((rem_raw + qs - 1) / qs)
	return out


func _calc_order_missing_after_wh(order_dict: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var oid: String = String(order_dict.get("order_id", ""))
	if _session != null and not oid.is_empty() and _session.has_method("get_shipyard_order_missing_materials"):
		var api_v: Variant = _session.call("get_shipyard_order_missing_materials", _city_id, oid)
		if api_v is Dictionary:
			var api_d: Dictionary = api_v as Dictionary
			var src_map: Dictionary = api_d
			if api_d.has("missing_materials") and api_d["missing_materials"] is Dictionary:
				src_map = api_d["missing_materials"] as Dictionary
			elif api_d.has("items") and api_d["items"] is Dictionary:
				src_map = api_d["items"] as Dictionary
			for k_v in src_map:
				var k_s: String = String(k_v)
				var q_v: int = int(src_map[k_v])
				if not k_s.is_empty() and q_v > 0:
					out[k_s] = q_v
			return out
	for fld in ["missing_materials", "remaining_materials", "shortfall_items"]:
		if order_dict.has(fld) and order_dict[fld] is Dictionary:
			var fd: Dictionary = order_dict[fld] as Dictionary
			for fk_v in fd:
				var fk_s: String = String(fk_v)
				var fq_v: int = int(fd[fk_v])
				if not fk_s.is_empty() and fq_v > 0:
					out[fk_s] = fq_v
			return out
	var qs: int = maxi(1, _session.qty_scale()) if _session != null else 1
	for mr_v in (order_dict.get("material_rows", []) as Array):
		var mr: Dictionary = mr_v
		var gid: String = String(mr.get("good_id", ""))
		var rem_raw: int = int(mr.get("remaining_raw", 0))
		var wh_raw: int = int(mr.get("local_warehouse_qty_raw", 0))
		var net_raw: int = maxi(0, rem_raw - wh_raw)
		if not gid.is_empty() and net_raw > 0:
			out[gid] = int((net_raw + qs - 1) / qs)
	return out


func _format_missing_materials_text(missing_units: Dictionary, has_raw_shortfall: bool) -> String:
	if not missing_units.is_empty():
		var keys: Array = missing_units.keys()
		keys.sort()
		var parts: PackedStringArray = PackedStringArray()
		for k_v in keys:
			var gid: String = String(k_v)
			var qty: int = int(missing_units[k_v])
			if qty <= 0:
				continue
			var gname: String = _session.good_name_zh(gid) if _session != null else gid
			parts.append("%s（%d）" % [gname, qty])
		if not parts.is_empty():
			return "預計尚缺材料（已扣本港商棧庫存）：%s" % "、".join(parts)
	if has_raw_shortfall:
		return "預計尚缺材料（已扣本港商棧庫存）：本港商棧已備齊，待排期交料"
	return ""


static func _format_procurement_plan_text(opts: Dictionary) -> String:
	var target_name: String = String(opts.get("target_city_name_zh", ""))
	var source_plan: Array = opts.get("source_plan", []) as Array
	if source_plan.is_empty():
		var need_sum: String = String(opts.get("needed_summary_text", ""))
		if not need_sum.is_empty():
			return "採購計畫：尚缺 %s（暫無合適特產採購港）" % need_sum
		return "採購計畫：目前無可用採購路線"
	var port_order: Array = []
	var port_items: Dictionary = {}
	for sp_v in source_plan:
		var sp: Dictionary = sp_v
		var cname: String = String(sp.get("city_name_zh", sp.get("city_id", "")))
		var gname: String = String(sp.get("good_name_zh", sp.get("good_id", "")))
		var qty: int = int(sp.get("qty_units", 0))
		if cname.is_empty() or gname.is_empty() or qty <= 0:
			continue
		if not port_items.has(cname):
			port_order.append(cname)
			port_items[cname] = PackedStringArray()
		(port_items[cname] as PackedStringArray).append("%s %d" % [gname, qty])
	if port_order.is_empty():
		return "採購計畫：目前無可用採購路線"
	var segments: PackedStringArray = PackedStringArray()
	for pn_v in port_order:
		var pn: String = String(pn_v)
		segments.append("%s（%s）" % [pn, "、".join(port_items[pn] as PackedStringArray)])
	var arrow_tail: String = (" → %s" % target_name) if not target_name.is_empty() else ""
	return "採購計畫：%s%s" % [" → ".join(segments), arrow_tail]


func _toggle_order_procure_panel(order_id: String) -> void:
	var next_open: bool = not bool(_order_procure_open_ids.get(order_id, false))
	_set_order_procure_panel_open(order_id, next_open)


func _set_order_procure_panel_open(order_id: String, open_state: bool) -> void:
	_order_procure_open_ids[order_id] = open_state
	if not _order_row_cards.has(order_id):
		return
	var oc: Dictionary = _order_row_cards[order_id]
	var panel: PanelContainer = oc.get("procure_panel", null) as PanelContainer
	var btn_proc: Button = oc.get("btn_procure", null) as Button
	if btn_proc != null:
		btn_proc.text = "收起備料指派" if open_state else "指派船隊採購缺料"
	if panel != null:
		panel.visible = open_state
		if open_state:
			_refresh_order_procure_panel(order_id, oc)
	call_deferred("_snap_build_scrolls")
	if open_state:
		call_deferred("_scroll_procure_panel_into_view", order_id)


func _scroll_procure_panel_into_view(order_id: String) -> void:
	if not is_inside_tree():
		return
	await get_tree().process_frame
	if not is_inside_tree() or not visible:
		return
	if _orders_scroll == null or not is_instance_valid(_orders_scroll):
		return
	if not _order_row_cards.has(order_id):
		return
	if not bool(_order_procure_open_ids.get(order_id, false)):
		return
	_snap_build_scrolls()
	var oc: Dictionary = _order_row_cards[order_id]
	var panel: Control = oc.get("procure_panel", null) as Control
	var btn_cfm: Control = oc.get("proc_confirm_btn", null) as Control
	var target: Control = btn_cfm if (btn_cfm != null and is_instance_valid(btn_cfm) and btn_cfm.visible) else panel
	if panel == null or not is_instance_valid(panel) or not panel.visible:
		return
	if target == null or not is_instance_valid(target):
		return
	_orders_scroll.ensure_control_visible(target)
	var sc_rect: Rect2 = _orders_scroll.get_global_rect()
	var tg_rect: Rect2 = target.get_global_rect()
	var bottom_pad: float = 16.0
	var overflow_b: float = (tg_rect.position.y + tg_rect.size.y + bottom_pad) - (sc_rect.position.y + sc_rect.size.y)
	if overflow_b > 0.0:
		_orders_scroll.scroll_vertical += int(ceilf(overflow_b))


func _refresh_order_procure_panel(order_id: String, oc: Dictionary) -> void:
	var plan_lbl: Label = oc["proc_plan_lbl"] as Label
	var opt_fl: OptionButton = oc["proc_fleet_opt"] as OptionButton
	var btn_cfm: Button = oc["proc_confirm_btn"] as Button
	var msg_lbl: Label = oc["proc_msg_lbl"] as Label
	msg_lbl.visible = false
	msg_lbl.text = ""
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		plan_lbl.text = "採購計畫：船塢尚未開啟"
		btn_cfm.disabled = true
		UIMotion.sync_button_state(btn_cfm)
		return
	if not _session.has_method("list_procurement_dispatch_options"):
		plan_lbl.text = "採購計畫：目前版本尚未啟用船隊備料派班"
		ThemeBuilder.sync_option_button_items(opt_fl, [], "", "暫無可用船隊")
		btn_cfm.disabled = true
		UIMotion.sync_button_state(btn_cfm)
		return
	var needed_units: Dictionary = _order_procure_needed_map.get(order_id, {}) as Dictionary
	if needed_units.is_empty():
		plan_lbl.text = "採購計畫：本單已無缺料"
		ThemeBuilder.sync_option_button_items(opt_fl, [], "", "無須派船")
		btn_cfm.disabled = true
		UIMotion.sync_button_state(btn_cfm)
		return
	var opts: Dictionary = _session.list_procurement_dispatch_options(_city_id, needed_units)
	_order_procure_plan_cache[order_id] = opts
	plan_lbl.text = _format_procurement_plan_text(opts)
	var fleets: Array = opts.get("fleets", []) as Array
	var fl_entries: Array = []
	var has_assignable: bool = false
	for fl_v in fleets:
		var fl: Dictionary = fl_v
		var fid: String = String(fl.get("fleet_id", ""))
		var dname: String = String(fl.get("display_name", fid))
		var loc_txt: String = String(fl.get("location_text", "未知水域"))
		var has_rt: bool = bool(fl.get("has_active_route", false))
		var rt_name: String = String(fl.get("current_route_name", ""))
		var rt_lbl: String = rt_name if (has_rt and not rt_name.is_empty()) else "閒置"
		var can_a: bool = bool(fl.get("can_assign", false))
		var reason: String = String(fl.get("reason", ""))
		var entry_lbl: String = "%s（%s・%s）" % [dname, loc_txt, rt_lbl]
		if not can_a and not reason.is_empty():
			entry_lbl += "・%s" % reason
		if can_a:
			has_assignable = true
		fl_entries.append({
			"meta": fid,
			"label": entry_lbl,
			"disabled": not can_a,
		})
	var prev_fid: String = _selected_opt_meta(opt_fl)
	ThemeBuilder.sync_option_button_items(opt_fl, fl_entries, prev_fid, "暫無可用船隊")
	if not opt_fl.disabled and opt_fl.item_count > 0:
		if opt_fl.selected < 0 or opt_fl.is_item_disabled(opt_fl.selected):
			for fi in range(opt_fl.item_count):
				if not opt_fl.is_item_disabled(fi):
					opt_fl.select(fi)
					break
	var ok_opts: bool = bool(opts.get("ok", false))
	var sel_valid: bool = false
	if opt_fl.selected >= 0 and not opt_fl.disabled:
		sel_valid = not opt_fl.is_item_disabled(opt_fl.selected)
	btn_cfm.disabled = (not ok_opts) or (not has_assignable) or (not sel_valid)
	var block_reason: String = String(opts.get("block_reason", opts.get("error", opts.get("message", "")))).strip_edges()
	var wh_note: String = String(opts.get("warehouse_note", "")).strip_edges()
	if btn_cfm.disabled:
		if block_reason.is_empty():
			if not has_assignable:
				block_reason = "目前無可指派之船隊（請確認有船隊且非維修中）"
			elif not sel_valid:
				block_reason = "請先選擇一支可指派之船隊"
		btn_cfm.tooltip_text = block_reason
		if not block_reason.is_empty():
			msg_lbl.text = block_reason
			msg_lbl.add_theme_color_override("font_color", INK_LOSS)
			msg_lbl.visible = true
	else:
		btn_cfm.tooltip_text = "指派所選船隊自動前往建議來源港採購缺料"
		if not wh_note.is_empty():
			msg_lbl.text = wh_note
			msg_lbl.add_theme_color_override("font_color", INK_BRONZE)
			msg_lbl.visible = true
		else:
			msg_lbl.visible = false
	UIMotion.sync_button_state(btn_cfm)


func _confirm_order_procure_dispatch(order_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty() or not _order_row_cards.has(order_id):
		return {"ok": false, "error": "船塢尚未開啟"}
	if not _session.has_method("assign_fleet_procurement_route"):
		return {"ok": false, "error": "目前尚未啟用船隊備料派班"}
	var oc: Dictionary = _order_row_cards[order_id]
	var opt_fl: OptionButton = oc["proc_fleet_opt"] as OptionButton
	var msg_lbl: Label = oc["proc_msg_lbl"] as Label
	var fid: String = _selected_opt_meta(opt_fl)
	if fid.is_empty() or opt_fl.disabled:
		msg_lbl.text = "請先選擇一艘可用船隊"
		msg_lbl.add_theme_color_override("font_color", INK_LOSS)
		msg_lbl.visible = true
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		return {"ok": false, "error": "未選擇船隊"}
	var needed_units: Dictionary = _order_procure_needed_map.get(order_id, {}) as Dictionary
	var res: Dictionary = _session.assign_fleet_procurement_route(fid, _city_id, needed_units, "造船備料")
	var msg: String = String(res.get("message", res.get("error", "")))
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		_order_procure_open_ids[order_id] = false
		refresh()
		if not msg.is_empty():
			world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		msg_lbl.text = msg if not msg.is_empty() else "指派備料失敗"
		msg_lbl.add_theme_color_override("font_color", INK_LOSS)
		msg_lbl.visible = true
		if not msg.is_empty():
			world_state_mutated.emit(msg)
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
	var ok: bool = bool(res.get("ok", false))
	var msg: String = String(res.get("message", res.get("error", "")))
	if msg.is_empty():
		msg = "新船已竣工領取並編入船隊" if ok else "領取新船失敗，請確認目標船隊停泊於本港且未在維修中"
	if ok:
		AudioSvc.play_sfx_static("SFX_Ship_Launch")
		var assigned_fid: String = String(res.get("fleet_id", ""))
		if not assigned_fid.is_empty():
			_selected_fleet_id = assigned_fid
			fleet_selection_sync_requested.emit(assigned_fid)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
	_set_status_banner(msg, not ok)
	refresh()
	world_state_mutated.emit(msg)
	return res


func repair_selected_fleet() -> Dictionary:
	if _session == null or _selected_fleet_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_shipyard_repair_fleet(_selected_fleet_id)
	var ok: bool = bool(res.get("ok", false))
	var msg: String = String(res.get("message", res.get("error", "")))
	AudioSvc.play_sfx_static("SFX_Ship_Repair" if ok else "SFX_UI_BlockedWood")
	_set_status_banner(msg, not ok)
	refresh()
	world_state_mutated.emit(msg)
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
	AudioSvc.play_sfx_static("SFX_Stamp_Seal" if bool(res.get("ok", false)) else "SFX_UI_BlockedWood")
	refresh()
	world_state_mutated.emit(String(res.get("message", res.get("error", ""))))
	return res


func supply_project_from_fleet(project_id: String, fleet_id: String, good_id: String = "") -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_supply_port_project_from_fleet(_city_id, project_id, fleet_id, good_id)
	AudioSvc.play_sfx_static("SFX_Cargo_Transfer" if bool(res.get("ok", false)) else "SFX_UI_BlockedWood")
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


func _begin_ops_fleet_rename() -> void:
	if _session == null or _selected_fleet_id.is_empty() or _edit_ops_rename_fleet == null:
		return
	var fl = _session.world().fleet_registry().get_fleet(_selected_fleet_id)
	if fl == null:
		return
	_ops_renaming_fleet_id = _selected_fleet_id
	_edit_ops_rename_fleet.text = _session.fleet_display_name(fl)
	_edit_ops_rename_fleet.visible = true
	_edit_ops_rename_fleet.grab_focus()
	_edit_ops_rename_fleet.select_all()


func _commit_ops_fleet_rename() -> void:
	if _ops_renaming_fleet_id.is_empty() or _edit_ops_rename_fleet == null or _session == null:
		return
	var fid: String = _ops_renaming_fleet_id
	_ops_renaming_fleet_id = ""
	var new_raw: String = _edit_ops_rename_fleet.text
	_edit_ops_rename_fleet.visible = false
	_session.set_fleet_custom_name(fid, new_raw)
	refresh()
	world_state_mutated.emit("")
