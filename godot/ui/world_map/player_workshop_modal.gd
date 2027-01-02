extends Control
## G34C「本號工坊實業彈窗」去 AI 感雙分頁重構（x=40, y=80, w=1480, h=960）：
## 1. 清空標題木匾目錄副標，移除空態三階定額地租教學整排卡與宣紙內層層灰底套框，改用 UIInkDivider 與三級留白；
## 2. 所有可見文字清零斜線、管道符、黑名單廢字與 .0 尾綴，規則收入 Tooltip；
## 3. 100% 保留全部 signals、get_controls() 既有鍵名、TAB_SINGLE/TAB_GROUP 雙分頁、覆寫模式與 M7-3 跨 Tick 物件池。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(city_id: String)
signal city_build_requested(city_id: String, kind: String, sub_id: String)

const BigFrac = preload("res://core/num/big_frac.gd")
const Market = preload("res://core/economy/market.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UIIncomeStatement = preload("res://ui/components/ui_income_statement.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")

const FRAME_MARGIN_PX: int = 36
const SCROLL_GUTTER_PX: int = 16
const TAB_SINGLE: int = 0
const TAB_GROUP: int = 1
const REBUILD_ICON_KEY: String = "UI_Icon_Workshop_Rebuild"
const REBUILD_ICON_MAX_PX: int = 18
const CARD_BAMBOO_TINT: Color = Color(0.95, 0.93, 0.89, 1.0)
const CARD_INNER_TINT: Color = Color(0.93, 0.89, 0.81, 1.0)
const CARD_DISTRESSED_TINT: Color = Color(0.95, 0.87, 0.85, 1.0)
const CARD_OK_TINT: Color = Color(0.86, 0.92, 0.85, 1.0)
const INK_DARK: Color = Color("#2B2623")
const INK_SUB: Color = Color("#5C4938")
const INK_PROFIT: Color = Color("#26593C")
const INK_LOSS: Color = Color("#8E261E")
const INK_BRONZE: Color = Color("#6E5229")

const WS_CLASS_LABELS_ZH: Dictionary = {
	Settlement.ResidentClass.POOR: "貧民",
	Settlement.ResidentClass.MIDDLE: "中產",
	Settlement.ResidentClass.ELITE: "精英",
	Settlement.ResidentClass.RICH: "富戶",
}

const REBUILD_ERROR_ZH: Dictionary = {
	"rebuild_disabled": "本世暫未開放工坊原地改建",
	"unknown_city": "查無此港口資料",
	"invalid_owner_type": "權屬身分不符，無法改建",
	"workshop_not_found": "查無原工坊資料，請重整後再試",
	"not_owner": "僅可改建本號自有工坊",
	"no_warehouse": "須先於本港設立本號商棧",
	"standing_tier_too_low": "於本貿易圈聲望不足，暫不可改建",
	"same_output_good": "目標品項與原工坊相同，請改選他項",
	"not_specialty_good": "此品項非本港特產，不可改建",
	"recipe_not_found": "查無此特產之工坊配方",
	"zone_disallowed": "原址地段不符目標工坊分區限制",
	"insufficient_funds": "本號現銀不足，無法支付改建規費",
	"insufficient_materials": "本港商棧建材不足，無法動工改建",
	"remaining_inventory": "原工坊仍有原料或成品未清",
	"has_inventory": "原工坊仍有原料或成品未清",
	"workshop_busy": "原工坊尚在施工或處理中",
	"rebuild_rejected": "暫不符合原地改建條件",
}

const DEFAULT_CAP_TIERS: Array = [100, 80, 60, 40, 20, 0]
const ACTIVE_CAP_STEPS: Array[int] = [20, 40, 60, 80, 100]
const CAP_TIER_CHENG_ZH: Dictionary = {
	100: "十成",
	80: "八成",
	60: "六成",
	40: "四成",
	20: "二成",
	0: "已封存",
}

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""
var _workshops_override: Variant = null
var _selected_fleet_id: String = ""
var _selected_ws_idx: int = 0
var _selected_ws_id: String = ""
var _active_tab_idx: int = TAB_SINGLE
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _count_lbl: Label = null
var _hire_bar: UIPhysicalBar = null
var _hire_status_lbl: Label = null
var _opex_margin_lbl: Label = null

var _no_wh_banner: PanelContainer = null
var _btn_go_wh: Button = null
var _tab_bar: UITabBar = null

# Tab 0: 本建築
var _single_panel: UIPaperGridFrame = null
var _empty_container: VBoxContainer = null
var _empty_plaque_lbl: Label = null
var _btn_empty_go_grp: Button = null
var _empty_stat_vals: Array[Label] = []
var _empty_idle_hint_lbl: Label = null
var _rx_day_tael: RegEx = null
var _rx_unit_tael: RegEx = null
var _rx_day_qty: RegEx = null
var _single_scroll: ScrollContainer = null
var _single_body: VBoxContainer = null
var _btn_ws_prev: Button = null
var _btn_ws_next: Button = null
var _opt_single_ws: OptionButton = null
var _single_index_lbl: Label = null
var _single_ico: TextureRect = null
var _single_title_lbl: Label = null
var _single_sub_lbl: Label = null
var _single_seal: UISealBadge = null
var _single_unit_formula_lbl: Label = null
var _single_unit_full_lbl: Label = null
var _single_spot_price_lbl: Label = null
var _single_unit_spread_lbl: Label = null
var _single_unit_note_lbl: Label = null
var _single_out_qty_lbl: Label = null
var _single_rev_lbl: Label = null
var _single_cost_lbl: Label = null
var _single_net_lbl: Label = null
var _single_diag_card: PanelContainer = null
var _single_diag_lbl: Label = null
var _single_worker_lbl: Label = null
var _single_worker_bar: UIPhysicalBar = null
var _single_cap_row: HBoxContainer = null
var _single_cap_buttons: Dictionary = {}
var _single_cap_minus_btn: Button = null
var _single_cap_plus_btn: Button = null
var _single_cap_value_lbl: Label = null
var _single_cap_last_pct: int = -1
var _single_cur_cap_pct: int = 100
var _single_moth_btn: Button = null
var _single_moth_last: bool = false
var _single_cur_moth: bool = false
var _single_cur_good_id: String = ""
var _single_group_hint_lbl: Label = null
var _single_mat_lbl: Label = null
var _single_supply_lbl: Label = null
var _single_btn_wh: Button = null
var _single_btn_rebuild: Button = null
var _single_btn_group: Button = null
var _single_rebuild_ui: Dictionary = {}
var _single_rebuild_expanded: bool = false
var _single_rebuild_for_ws_id: String = ""
var _single_rebuild_target_good_id: String = ""

# Tab 1: 同業群組（含群組總覽、立項建廠、在建工地與可併購工坊）
var _group_panel: Control = null
var _populated_scroll: ScrollContainer = null
var _group_outer_vbox: VBoxContainer = null
var _group_summary_lbl: Label = null
var _btn_toggle_new_build: Button = null
var _new_build_section: VBoxContainer = null
var _new_build_expanded: bool = false
var _sites_section: VBoxContainer = null
var _sites_div: UIInkDivider = null
var _group_empty_box: HBoxContainer = null
var _group_empty_lbl: Label = null
var _cards_vbox: VBoxContainer = null
var _capacity_buttons: Dictionary = {}
var _mothball_buttons: Dictionary = {}
var _group_rebuild_buttons: Dictionary = {}
var _group_rebuild_open_good: String = ""
var _group_rebuild_for_ws_id: String = ""
var _group_rebuild_target_good_id: String = ""
var _group_keys: Array = []
var _group_cards: Dictionary = {}
var _last_was_override: bool = false

var _buildable_vbox: VBoxContainer = null
var _build_buttons: Dictionary = {}
var _buildable_keys: Array = []
var _buildable_cards: Dictionary = {}
var _opt_supply_fleet: OptionButton = null
var _fleet_hint_lbl: Label = null
var _sites_vbox: VBoxContainer = null
var _supply_wh_buttons: Dictionary = {}
var _supply_fleet_buttons: Dictionary = {}
var _sites_keys: Array = []
var _site_cards: Dictionary = {}

var _acq_panel: UIPaperGridFrame = null
var _acq_hdr_lbl: Label = null
var _acq_toggle_btn: Button = null
var _acq_body_wrap: VBoxContainer = null
var _acq_expanded: bool = false
var _acq_scroll: ScrollContainer = null
var _acq_vbox: VBoxContainer = null
var _acq_empty_lbl: Label = null
var _acq_row_keys: Array = []
var _acq_row_cache: Dictionary = {}
var _acq_buttons: Dictionary = {}

var _status_lbl: Label = null

const HIGH_COST_CONFIRM_PCT: int = 30
const HIGH_COST_CONFIRM_ABS_TAELS: int = 5000
var _build_confirm_overlay: Control = null
var _build_confirm_dim: ColorRect = null
var _build_confirm_card: PanelContainer = null
var _build_confirm_body_lbl: Label = null
var _btn_build_confirm_yes: Button = null
var _btn_build_confirm_no: Button = null
var _pending_build_good_id: String = ""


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
	_backdrop.name = "PlayerWorkshopBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.player_workshop_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "PlayerWorkshopModalFrame"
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
	_root_vbox.name = "PlayerWorkshopRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 6)
	_frame_panel.add_child(_root_vbox)

	# 置頂烏木嵌銅標題木匾（僅城市名，無目錄副標，古銅關閉方扣）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "工坊實業", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "PlayerWorkshopTitle"
	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnClosePlayerWorkshop"
		btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	# 精簡 KPI 列（位於主木框上，不套娃於宣紙框內）
	var kpi_row := HBoxContainer.new()
	kpi_row.add_theme_constant_override("separation", 12)
	_root_vbox.add_child(kpi_row)

	_count_lbl = _make_kpi_pill(kpi_row, "實業概況", "自有工坊（0）　在建（0）", INK_DARK, 0.92)
	_count_lbl.name = "OwnedWorkshopCountLabel"

	var hire_card := PanelContainer.new()
	hire_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hire_card.size_flags_stretch_ratio = 1.16
	hire_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
	kpi_row.add_child(hire_card)
	var hire_hb := HBoxContainer.new()
	hire_hb.add_theme_constant_override("separation", 10)
	hire_card.add_child(hire_hb)
	var hire_cap := Label.new()
	hire_cap.text = "匠人聘僱"
	hire_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hire_cap.add_theme_font_size_override("font_size", 13)
	hire_cap.add_theme_color_override("font_color", INK_SUB)
	hire_hb.add_child(hire_cap)
	_hire_bar = UIPhysicalBar.new()
	_hire_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hire_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_hire_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "", "匠人聘僱達成率", 16, false, 0)
	hire_hb.add_child(_hire_bar)
	_hire_status_lbl = Label.new()
	_hire_status_lbl.text = "在職 0　編制 0 人"
	_hire_status_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hire_status_lbl.add_theme_font_size_override("font_size", 14)
	_hire_status_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_hire_status_lbl)
	hire_hb.add_child(_hire_status_lbl)

	_opex_margin_lbl = _make_kpi_pill(kpi_row, "日支與毛利", "支出 每日 0.00 兩　毛利 每日 0.00 兩", INK_DARK, 1.18)

	# 尚未設商棧引導列
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "WorkshopNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 4, CARD_BAMBOO_TINT))
	_root_vbox.add_child(_no_wh_banner)

	var nwh_hb := HBoxContainer.new()
	nwh_hb.add_theme_constant_override("separation", 12)
	_no_wh_banner.add_child(nwh_hb)

	var nwh_lbl := Label.new()
	nwh_lbl.text = "須先於本港設立本號商棧方可開辦特產工坊"
	nwh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nwh_lbl.add_theme_font_override("font", _tb.bold_font())
	nwh_lbl.add_theme_font_size_override("font_size", 14)
	nwh_lbl.add_theme_color_override("font_color", INK_LOSS)
	nwh_hb.add_child(nwh_lbl)

	_btn_go_wh = Button.new()
	_btn_go_wh.name = "BtnGoEstablishWarehouseWorkshop"
	_btn_go_wh.text = "前往商棧開立"
	_btn_go_wh.custom_minimum_size = Vector2(138.0, 32.0)
	_tb.style_compact_primary_button(_btn_go_wh, [12, 3])
	UIMotion.attach_button_feedback(_btn_go_wh)
	_btn_go_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	nwh_hb.add_child(_btn_go_wh)

	# 雙分頁：本建築 / 同業群組
	_tab_bar = UITabBar.new()
	_tab_bar.name = "WorkshopModalTabBar"
	_tab_bar.setup(_assets, _tb, [
		{"id": "single", "label": "本建築"},
		{"id": "group", "label": "同業群組"},
	], 0, true, 32, 15)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: switch_tab(idx))
	_root_vbox.add_child(_tab_bar)

	_build_tab_single()
	_build_tab_group()

	# 底部動態訊息列（初始留空）
	_status_lbl = Label.new()
	_status_lbl.name = "WorkshopStatusLabel"
	_status_lbl.text = ""
	_status_lbl.custom_minimum_size = Vector2(0.0, 20.0)
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _build_tab_single() -> void:
	_single_panel = UIPaperGridFrame.new()
	_single_panel.name = "WorkshopSinglePanel"
	_single_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_single_panel.setup(_assets, _tb, [])
	_root_vbox.add_child(_single_panel)

	var host: VBoxContainer = _single_panel.body_container()
	host.add_theme_constant_override("separation", 10)

	# 空置狀態容器（素宣落墨：印章徽記＋簡明標題＋一句引導語＋主按鈕，零灰框套娃、零說教廢卡）
	_empty_container = VBoxContainer.new()
	_empty_container.name = "WorkshopEmptyStateContainer"
	_empty_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_container.alignment = BoxContainer.ALIGNMENT_CENTER
	_empty_container.add_theme_constant_override("separation", 18)
	host.add_child(_empty_container)

	var empty_wrap := VBoxContainer.new()
	empty_wrap.custom_minimum_size = Vector2(1240.0, 0.0)
	empty_wrap.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	empty_wrap.alignment = BoxContainer.ALIGNMENT_CENTER
	empty_wrap.add_theme_constant_override("separation", 20)
	_empty_container.add_child(empty_wrap)

	var e_div_top := UIInkDivider.new()
	e_div_top.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_top)

	var e_icon_hb := HBoxContainer.new()
	e_icon_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	empty_wrap.add_child(e_icon_hb)
	var e_icon := TextureRect.new()
	e_icon.name = "WorkshopEmptyVignette"
	e_icon.texture = _assets.get_texture("UI_Empty_Vignette_DeedBox")
	e_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	e_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	e_icon.custom_minimum_size = Vector2(156.0, 156.0)
	e_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	e_icon.add_to_group("ui_decorative")
	e_icon_hb.add_child(e_icon)

	var e_title := Label.new()
	e_title.text = "暫無本號工坊實業"
	e_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	e_title.add_theme_font_override("font", _tb.bold_font())
	e_title.add_theme_font_size_override("font_size", 24)
	e_title.add_theme_color_override("font_color", INK_DARK)
	empty_wrap.add_child(e_title)

	_empty_plaque_lbl = Label.new()
	_empty_plaque_lbl.text = "本港尚無本號已落成工坊，可於「同業群組」建廠或併購"
	_empty_plaque_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_plaque_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_empty_plaque_lbl.add_theme_font_size_override("font_size", 16)
	_empty_plaque_lbl.add_theme_color_override("font_color", INK_SUB)
	empty_wrap.add_child(_empty_plaque_lbl)

	var go_grp_hb := HBoxContainer.new()
	go_grp_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	empty_wrap.add_child(go_grp_hb)
	_btn_empty_go_grp = Button.new()
	_btn_empty_go_grp.name = "BtnWorkshopEmptyGoGroup"
	_btn_empty_go_grp.text = "前往同業群組"
	_btn_empty_go_grp.tooltip_text = "切換至同業群組分頁立項建廠或併購現有工坊（封存停工亦須照繳定額地租）"
	_btn_empty_go_grp.custom_minimum_size = Vector2(220.0, 44.0)
	_btn_empty_go_grp.add_theme_font_size_override("font_size", 16)
	_tb.style_compact_primary_button(_btn_empty_go_grp, [20, 8])
	UIMotion.attach_button_feedback(_btn_empty_go_grp)
	_btn_empty_go_grp.pressed.connect(func() -> void: switch_tab(TAB_GROUP))
	go_grp_hb.add_child(_btn_empty_go_grp)

	var e_div_mid := UIInkDivider.new()
	e_div_mid.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_mid)

	var e_stats_row := HBoxContainer.new()
	e_stats_row.name = "WorkshopEmptyLiveStatsRow"
	e_stats_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e_stats_row.add_theme_constant_override("separation", 24)
	empty_wrap.add_child(e_stats_row)
	_empty_stat_vals.clear()
	_empty_idle_hint_lbl = null
	for cap_s in ["全城各類工坊", "本港閒置人力", "本號商棧", "本港特產品項"]:
		var svb := VBoxContainer.new()
		svb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		svb.alignment = BoxContainer.ALIGNMENT_CENTER
		svb.add_theme_constant_override("separation", 6)
		var cl := Label.new()
		cl.text = cap_s
		cl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		cl.add_theme_font_size_override("font_size", 14)
		cl.add_theme_color_override("font_color", INK_SUB)
		svb.add_child(cl)
		var vl := Label.new()
		vl.text = "—"
		vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		vl.add_theme_font_size_override("font_size", 22)
		vl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_bold_numeric_font(vl)
		svb.add_child(vl)
		_empty_stat_vals.append(vl)
		e_stats_row.add_child(svb)

	_empty_idle_hint_lbl = Label.new()
	_empty_idle_hint_lbl.name = "WorkshopIdleLaborHintLabel"
	_empty_idle_hint_lbl.visible = false
	_empty_idle_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# 單行全寬提示禁開自動換行，避免首幀寬度未定前逐字折行撐爆彈窗高度（m6_ui_smoke_runner 960px 斷言）
	_empty_idle_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
	_empty_idle_hint_lbl.add_theme_font_size_override("font_size", 13)
	_empty_idle_hint_lbl.add_theme_color_override("font_color", INK_BRONZE)
	empty_wrap.add_child(_empty_idle_hint_lbl)

	var e_div_bot := UIInkDivider.new()
	e_div_bot.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_bot)

	var e_tiers_row := HBoxContainer.new()
	e_tiers_row.name = "WorkshopEmptyTierStatsRow"
	e_tiers_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e_tiers_row.add_theme_constant_override("separation", 24)
	empty_wrap.add_child(e_tiers_row)
	for tc_i in range(3):
		var tvb := VBoxContainer.new()
		tvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tvb.alignment = BoxContainer.ALIGNMENT_CENTER
		tvb.add_theme_constant_override("separation", 6)
		var tl := Label.new()
		tl.text = ["一階工坊", "二階工坊", "三階工坊"][tc_i]
		tl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tl.add_theme_font_size_override("font_size", 14)
		tl.add_theme_color_override("font_color", INK_BRONZE)
		tvb.add_child(tl)
		var tvl := Label.new()
		tvl.text = "—"
		tvl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tvl.add_theme_font_size_override("font_size", 16)
		tvl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_numeric_font(tvl)
		tvb.add_child(tvl)
		_empty_stat_vals.append(tvl)
		e_tiers_row.add_child(tvb)

	var e_div_end := UIInkDivider.new()
	e_div_end.setup(_assets, 12, 2)
	empty_wrap.add_child(e_div_end)

	# 單棟診斷主內容（直接落墨素宣紙，零框中套框）
	_single_scroll = ScrollContainer.new()
	_single_scroll.name = "WorkshopSingleScroll"
	_single_scroll.visible = false
	_single_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_single_scroll.clip_contents = true
	_single_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	host.add_child(_single_scroll)

	_single_body = VBoxContainer.new()
	_single_body.name = "WorkshopSingleBody"
	_single_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_body.add_theme_constant_override("separation", 18)
	_tb.wrap_scroll_content(_single_scroll, _single_body, SCROLL_GUTTER_PX)

	# 頂部同城工坊切換列
	var nav_hb := HBoxContainer.new()
	nav_hb.add_theme_constant_override("separation", 10)
	_single_body.add_child(nav_hb)

	_single_ico = TextureRect.new()
	_single_ico.custom_minimum_size = Vector2(36.0, 36.0)
	_single_ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_single_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_single_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_single_ico.add_to_group("ui_decorative")
	nav_hb.add_child(_single_ico)

	var ttl_vb := VBoxContainer.new()
	ttl_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ttl_vb.add_theme_constant_override("separation", 2)
	nav_hb.add_child(ttl_vb)

	_single_title_lbl = Label.new()
	_single_title_lbl.text = "工坊診斷"
	_single_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_single_title_lbl.add_theme_font_size_override("font_size", 18)
	_single_title_lbl.add_theme_color_override("font_color", INK_DARK)
	ttl_vb.add_child(_single_title_lbl)

	_single_sub_lbl = Label.new()
	_single_sub_lbl.text = ""
	_single_sub_lbl.add_theme_font_size_override("font_size", 12)
	_single_sub_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_single_sub_lbl)
	ttl_vb.add_child(_single_sub_lbl)

	_single_seal = UISealBadge.new()
	_single_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_single_seal.setup(_assets, _tb, "開工", 36)
	nav_hb.add_child(_single_seal)

	_btn_ws_prev = Button.new()
	_btn_ws_prev.name = "BtnWsPrev"
	_btn_ws_prev.text = "上一棟"
	_btn_ws_prev.custom_minimum_size = Vector2(74.0, 34.0)
	_btn_ws_prev.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_ws_prev, [10, 4])
	UIMotion.attach_button_feedback(_btn_ws_prev)
	_btn_ws_prev.pressed.connect(func() -> void: _step_workshop(-1))
	nav_hb.add_child(_btn_ws_prev)

	_opt_single_ws = OptionButton.new()
	_opt_single_ws.name = "OptSingleWorkshop"
	_opt_single_ws.custom_minimum_size = Vector2(240.0, 34.0)
	_opt_single_ws.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_style_parchment_option_button(_opt_single_ws)
	_opt_single_ws.item_selected.connect(_on_single_ws_selected)
	nav_hb.add_child(_opt_single_ws)

	_btn_ws_next = Button.new()
	_btn_ws_next.name = "BtnWsNext"
	_btn_ws_next.text = "下一棟"
	_btn_ws_next.custom_minimum_size = Vector2(74.0, 34.0)
	_btn_ws_next.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_btn_ws_next, [10, 4])
	UIMotion.attach_button_feedback(_btn_ws_next)
	_btn_ws_next.pressed.connect(func() -> void: _step_workshop(1))
	nav_hb.add_child(_btn_ws_next)

	_single_index_lbl = Label.new()
	_single_index_lbl.text = "第 1 棟　共 1 棟"
	_single_index_lbl.custom_minimum_size = Vector2(104.0, 0.0)
	_single_index_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_single_index_lbl.add_theme_font_size_override("font_size", 13)
	_single_index_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_bold_numeric_font(_single_index_lbl)
	nav_hb.add_child(_single_index_lbl)

	var nav_div := UIInkDivider.new()
	nav_div.setup(_assets, 8, 2)
	_single_body.add_child(nav_div)

	# ── 第一段：運作概況（人力、開工成數步進器、單一封存/復工鈕、原料儲備） ──
	var c3_vb := VBoxContainer.new()
	c3_vb.name = "WorkshopSingleCapacityCard"
	c3_vb.add_theme_constant_override("separation", 8)
	_single_body.add_child(c3_vb)

	var c3_hdr_hb := HBoxContainer.new()
	c3_hdr_hb.add_theme_constant_override("separation", 12)
	c3_vb.add_child(c3_hdr_hb)
	var c3_hdr := Label.new()
	c3_hdr.text = "運作概況"
	c3_hdr.add_theme_font_override("font", _tb.bold_font())
	c3_hdr.add_theme_font_size_override("font_size", 15)
	c3_hdr.add_theme_color_override("font_color", INK_DARK)
	c3_hdr_hb.add_child(c3_hdr)
	_single_worker_lbl = Label.new()
	_single_worker_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_worker_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_single_worker_lbl.text = "在職 0　滿編 30 人"
	_single_worker_lbl.add_theme_font_size_override("font_size", 14)
	_single_worker_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_single_worker_lbl)
	c3_hdr_hb.add_child(_single_worker_lbl)

	_single_worker_bar = UIPhysicalBar.new()
	_single_worker_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_worker_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "0%", "工坊在職匠人比例", 18, false, 52)
	c3_vb.add_child(_single_worker_bar)

	_single_cap_row = HBoxContainer.new()
	_single_cap_row.add_theme_constant_override("separation", 10)
	c3_vb.add_child(_single_cap_row)

	var cap_lbl_title := Label.new()
	cap_lbl_title.text = "開工檔位"
	cap_lbl_title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap_lbl_title.add_theme_font_size_override("font_size", 13)
	cap_lbl_title.add_theme_color_override("font_color", INK_SUB)
	_single_cap_row.add_child(cap_lbl_title)

	_single_cap_minus_btn = Button.new()
	_single_cap_minus_btn.name = "BtnSingleWsCapMinus"
	_single_cap_minus_btn.text = "－"
	_single_cap_minus_btn.custom_minimum_size = Vector2(36.0, 32.0)
	_single_cap_minus_btn.add_theme_font_size_override("font_size", 15)
	_tb.style_compact_secondary_button(_single_cap_minus_btn, [6, 3])
	_single_cap_minus_btn.add_theme_color_override("font_disabled_color", Color("#8A7B6A"))
	UIMotion.attach_button_feedback(_single_cap_minus_btn)
	_single_cap_minus_btn.pressed.connect(func() -> void: _step_single_capacity(-1))
	_single_cap_row.add_child(_single_cap_minus_btn)

	_single_cap_value_lbl = Label.new()
	_single_cap_value_lbl.name = "LblSingleWsCapValue"
	_single_cap_value_lbl.text = "十成"
	_single_cap_value_lbl.custom_minimum_size = Vector2(68.0, 0.0)
	_single_cap_value_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_single_cap_value_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_single_cap_value_lbl.add_theme_font_size_override("font_size", 15)
	_single_cap_value_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_single_cap_value_lbl)
	_single_cap_row.add_child(_single_cap_value_lbl)

	_single_cap_plus_btn = Button.new()
	_single_cap_plus_btn.name = "BtnSingleWsCapPlus"
	_single_cap_plus_btn.text = "＋"
	_single_cap_plus_btn.custom_minimum_size = Vector2(36.0, 32.0)
	_single_cap_plus_btn.add_theme_font_size_override("font_size", 15)
	_tb.style_compact_secondary_button(_single_cap_plus_btn, [6, 3])
	_single_cap_plus_btn.add_theme_color_override("font_disabled_color", Color("#8A7B6A"))
	UIMotion.attach_button_feedback(_single_cap_plus_btn)
	_single_cap_plus_btn.pressed.connect(func() -> void: _step_single_capacity(1))
	_single_cap_row.add_child(_single_cap_plus_btn)

	var cap_sp := Control.new()
	cap_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_cap_row.add_child(cap_sp)

	_single_moth_btn = Button.new()
	_single_moth_btn.name = "BtnSingleWsMothball"
	_single_moth_btn.text = "封存停工"
	_single_moth_btn.custom_minimum_size = Vector2(106.0, 34.0)
	_tb.style_compact_danger_button(_single_moth_btn, [12, 4])
	UIMotion.attach_button_feedback(_single_moth_btn)
	_single_moth_btn.pressed.connect(func() -> void:
		if not _single_cur_good_id.is_empty():
			execute_toggle_mothball(_single_cur_good_id, not _single_cur_moth)
	)
	_single_cap_row.add_child(_single_moth_btn)

	_single_group_hint_lbl = Label.new()
	_single_group_hint_lbl.text = ""
	_single_group_hint_lbl.add_theme_font_size_override("font_size", 12)
	_single_group_hint_lbl.add_theme_color_override("font_color", INK_SUB)
	c3_vb.add_child(_single_group_hint_lbl)

	var mat_hb := HBoxContainer.new()
	mat_hb.add_theme_constant_override("separation", 18)
	c3_vb.add_child(mat_hb)

	_single_mat_lbl = Label.new()
	_single_mat_lbl.text = "每日原料：—"
	_single_mat_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_single_mat_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_single_mat_lbl.add_theme_font_size_override("font_size", 13)
	_single_mat_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_single_mat_lbl)
	mat_hb.add_child(_single_mat_lbl)

	_single_supply_lbl = Label.new()
	_single_supply_lbl.text = ""
	_single_supply_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_single_supply_lbl.add_theme_font_size_override("font_size", 12)
	_single_supply_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_single_supply_lbl)
	mat_hb.add_child(_single_supply_lbl)

	var mid_div := UIInkDivider.new()
	mid_div.setup(_assets, 8, 2)
	_single_body.add_child(mid_div)

	# ── 第二段：日收支帳目（雙欄精簡，缺料或停工時一行直白原因） ──
	var top_cards := HBoxContainer.new()
	top_cards.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_cards.add_theme_constant_override("separation", 28)
	_single_body.add_child(top_cards)

	var c1_vb := VBoxContainer.new()
	c1_vb.name = "WorkshopSingleUnitCostCard"
	c1_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c1_vb.size_flags_stretch_ratio = 1.04
	c1_vb.add_theme_constant_override("separation", 8)
	top_cards.add_child(c1_vb)

	var c1_hdr := Label.new()
	c1_hdr.text = "單位成本與市價"
	c1_hdr.mouse_filter = Control.MOUSE_FILTER_PASS
	c1_hdr.tooltip_text = "保本售價即單件完全成本（含原料、工資與地租攤提）"
	c1_hdr.add_theme_font_override("font", _tb.bold_font())
	c1_hdr.add_theme_font_size_override("font_size", 15)
	c1_hdr.add_theme_color_override("font_color", INK_DARK)
	c1_vb.add_child(c1_hdr)

	var c1_div := UIInkDivider.new()
	c1_div.setup(_assets, 8, 1)
	c1_vb.add_child(c1_div)

	_single_unit_formula_lbl = Label.new()
	_single_unit_formula_lbl.name = "WorkshopSingleUnitFormulaLabel"
	_single_unit_formula_lbl.text = "原料 0.00 ＋ 工資 0.00 ＋ 地租 0.00（每件 0.00 兩）"
	_single_unit_formula_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_single_unit_formula_lbl.add_theme_font_size_override("font_size", 14)
	_single_unit_formula_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_single_unit_formula_lbl)
	c1_vb.add_child(_single_unit_formula_lbl)

	var cmp_row := HBoxContainer.new()
	cmp_row.add_theme_constant_override("separation", 12)
	c1_vb.add_child(cmp_row)
	_single_unit_full_lbl = _make_big_stat_tile(cmp_row, "完全成本（保本價）", "每件 0.00 兩")
	_single_spot_price_lbl = _make_big_stat_tile(cmp_row, "本地現時市價", "每件 0.00 兩")
	_single_unit_spread_lbl = _make_big_stat_tile(cmp_row, "單件毛利空間", "每件 0.00 兩")

	_single_unit_note_lbl = Label.new()
	_single_unit_note_lbl.text = ""
	_single_unit_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_single_unit_note_lbl.add_theme_font_size_override("font_size", 12)
	_single_unit_note_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_single_unit_note_lbl)
	c1_vb.add_child(_single_unit_note_lbl)

	var c2_vb := VBoxContainer.new()
	c2_vb.name = "WorkshopSingleDailyPnlCard"
	c2_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c2_vb.size_flags_stretch_ratio = 1.0
	c2_vb.add_theme_constant_override("separation", 8)
	top_cards.add_child(c2_vb)

	var c2_hdr := Label.new()
	c2_hdr.text = "日收支帳目"
	c2_hdr.add_theme_font_override("font", _tb.bold_font())
	c2_hdr.add_theme_font_size_override("font_size", 15)
	c2_hdr.add_theme_color_override("font_color", INK_DARK)
	c2_vb.add_child(c2_hdr)

	var c2_div := UIInkDivider.new()
	c2_div.setup(_assets, 8, 1)
	c2_vb.add_child(c2_div)

	var pnl_grid := GridContainer.new()
	pnl_grid.columns = 2
	pnl_grid.add_theme_constant_override("h_separation", 16)
	pnl_grid.add_theme_constant_override("v_separation", 10)
	c2_vb.add_child(pnl_grid)

	_single_out_qty_lbl = _make_stat_badge_card(pnl_grid, "預計日產量")
	_single_rev_lbl = _make_stat_badge_card(pnl_grid, "預計日營收")
	_single_cost_lbl = _make_stat_badge_card(pnl_grid, "預計日總成本")
	_single_net_lbl = _make_stat_badge_card(pnl_grid, "預計日淨利")

	_single_diag_card = PanelContainer.new()
	_single_diag_card.add_theme_stylebox_override("panel", _make_empty_box(0, 2))
	_single_body.add_child(_single_diag_card)
	_single_diag_lbl = Label.new()
	_single_diag_lbl.name = "WorkshopSingleDiagLabel"
	_single_diag_lbl.text = ""
	_single_diag_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_single_diag_lbl.add_theme_font_size_override("font_size", 13)
	_single_diag_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_single_diag_lbl)
	_single_diag_card.add_child(_single_diag_lbl)

	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 8, 2)
	_single_body.add_child(bot_div)

	# ── 第三段：統一底部動作列（移除重複跳轉同業群組鈕） ──
	var c4_hb := HBoxContainer.new()
	c4_hb.name = "WorkshopSingleActionStrip"
	c4_hb.alignment = BoxContainer.ALIGNMENT_END
	c4_hb.add_theme_constant_override("separation", 12)
	_single_body.add_child(c4_hb)

	_single_btn_wh = Button.new()
	_single_btn_wh.name = "BtnSingleWsOpenWh"
	_single_btn_wh.text = "查看本港商棧"
	_single_btn_wh.custom_minimum_size = Vector2(132.0, 34.0)
	_single_btn_wh.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_compact_secondary_button(_single_btn_wh, [10, 4])
	UIMotion.attach_button_feedback(_single_btn_wh)
	_single_btn_wh.pressed.connect(func() -> void: open_warehouse_requested.emit(_city_id))
	c4_hb.add_child(_single_btn_wh)

	_single_btn_rebuild = _make_rebuild_entry_button("BtnSingleWsRebuild", _on_single_rebuild_pressed)
	c4_hb.add_child(_single_btn_rebuild)

	# 內嵌素宣紙「原地改建」展開列（零灰盒、零雙層彈窗）
	_single_rebuild_ui = _build_inline_rebuild_drawer(
		"WorkshopSingleRebuildDrawer",
		_on_single_rebuild_target_selected,
		_on_single_rebuild_confirm_pressed,
		_collapse_single_rebuild_drawer
	)
	_single_body.add_child(_single_rebuild_ui["root"] as VBoxContainer)


func _build_tab_group() -> void:
	_group_panel = VBoxContainer.new()
	_group_panel.name = "WorkshopGroupTabPanel"
	_group_panel.visible = false
	_group_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_group_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_group_panel.add_theme_constant_override("separation", 6)
	_root_vbox.add_child(_group_panel)

	var grp_shell := UIPaperGridFrame.new()
	grp_shell.name = "WorkshopGroupsSummaryFrame"
	grp_shell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grp_shell.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grp_shell.setup(_assets, _tb, [])
	_group_panel.add_child(grp_shell)

	_populated_scroll = ScrollContainer.new()
	_populated_scroll.name = "WorkshopPopulatedScroll"
	_populated_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_populated_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_populated_scroll.clip_contents = true
	_populated_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	grp_shell.body_container().add_child(_populated_scroll)

	_group_outer_vbox = VBoxContainer.new()
	_group_outer_vbox.name = "WorkshopGroupOuterVBox"
	_group_outer_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_group_outer_vbox.add_theme_constant_override("separation", 12)
	_tb.wrap_scroll_content(_populated_scroll, _group_outer_vbox, SCROLL_GUTTER_PX)

	# 頂部一行總覽＋單一新增營建入口按鈕
	var top_sum_hb := HBoxContainer.new()
	top_sum_hb.add_theme_constant_override("separation", 12)
	_group_outer_vbox.add_child(top_sum_hb)

	_group_summary_lbl = Label.new()
	_group_summary_lbl.name = "WorkshopGroupTopSummaryLabel"
	_group_summary_lbl.text = "本號現有清單"
	_group_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_group_summary_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_group_summary_lbl.add_theme_font_override("font", _tb.bold_font())
	_group_summary_lbl.add_theme_font_size_override("font_size", 15)
	_group_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	top_sum_hb.add_child(_group_summary_lbl)

	_btn_toggle_new_build = Button.new()
	_btn_toggle_new_build.name = "BtnWsToggleNewBuild"
	_btn_toggle_new_build.text = "新增營建"
	_btn_toggle_new_build.custom_minimum_size = Vector2(104.0, 32.0)
	_btn_toggle_new_build.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_btn_toggle_new_build, [12, 4])
	UIMotion.attach_button_feedback(_btn_toggle_new_build)
	_btn_toggle_new_build.pressed.connect(func() -> void:
		_new_build_expanded = not _new_build_expanded
		if _new_build_section != null:
			_new_build_section.visible = _new_build_expanded
		_btn_toggle_new_build.text = "收合營建" if _new_build_expanded else "新增營建"
	)
	top_sum_hb.add_child(_btn_toggle_new_build)

	# 折疊式新增營建區（特產工坊立項）
	_new_build_section = VBoxContainer.new()
	_new_build_section.name = "WorkshopNewBuildSection"
	_new_build_section.visible = false
	_new_build_section.add_theme_constant_override("separation", 8)
	_group_outer_vbox.add_child(_new_build_section)

	var bld_hdr := Label.new()
	bld_hdr.text = "本港特產工坊立項"
	bld_hdr.mouse_filter = Control.MOUSE_FILTER_PASS
	bld_hdr.tooltip_text = "僅本港特產商品可立項開辦工坊，封存停工亦須照繳定額地租"
	bld_hdr.add_theme_font_override("font", _tb.bold_font())
	bld_hdr.add_theme_font_size_override("font_size", 14)
	bld_hdr.add_theme_color_override("font_color", INK_BRONZE)
	_new_build_section.add_child(bld_hdr)

	_buildable_vbox = VBoxContainer.new()
	_buildable_vbox.name = "WorkshopBuildableVBox"
	_buildable_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_buildable_vbox.add_theme_constant_override("separation", 8)
	_new_build_section.add_child(_buildable_vbox)

	var r_div := UIInkDivider.new()
	r_div.setup(_assets, 8, 1)
	_group_outer_vbox.add_child(r_div)

	# 第一區：本號現有清單
	_group_empty_box = HBoxContainer.new()
	_group_empty_box.name = "WorkshopGroupEmptyBox"
	_group_empty_box.visible = false
	_group_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_group_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_group_empty_box.add_theme_constant_override("separation", 12)
	_group_outer_vbox.add_child(_group_empty_box)

	var grp_empty_tex := TextureRect.new()
	grp_empty_tex.name = "WorkshopGroupEmptyVignette"
	grp_empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_DeedBox")
	grp_empty_tex.custom_minimum_size = Vector2(56.0, 56.0)
	grp_empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	grp_empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	grp_empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	grp_empty_tex.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	grp_empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	grp_empty_tex.add_to_group("ui_decorative")
	_group_empty_box.add_child(grp_empty_tex)

	_group_empty_lbl = Label.new()
	_group_empty_lbl.name = "WorkshopGroupEmptyLabel"
	_group_empty_lbl.text = "本港尚無本號已落成工坊，可點右上「新增營建」或展開可收購坊肆"
	_group_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_group_empty_lbl.visible = false
	_group_empty_lbl.add_theme_font_size_override("font_size", 14)
	_group_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_group_empty_box.add_child(_group_empty_lbl)

	_cards_vbox = VBoxContainer.new()
	_cards_vbox.name = "WorkshopCardsVBox"
	_cards_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cards_vbox.add_theme_constant_override("separation", 10)
	_group_outer_vbox.add_child(_cards_vbox)

	# 第二區：在建工地（無在建項目時自動隱藏）
	_sites_div = UIInkDivider.new()
	_sites_div.setup(_assets, 8, 2)
	_sites_div.visible = false
	_group_outer_vbox.add_child(_sites_div)

	_sites_section = VBoxContainer.new()
	_sites_section.name = "WorkshopSitesSection"
	_sites_section.visible = false
	_sites_section.add_theme_constant_override("separation", 8)
	_group_outer_vbox.add_child(_sites_section)

	var s_hdr := Label.new()
	s_hdr.text = "在建工地"
	s_hdr.add_theme_font_override("font", _tb.bold_font())
	s_hdr.add_theme_font_size_override("font_size", 15)
	s_hdr.add_theme_color_override("font_color", INK_DARK)
	_sites_section.add_child(s_hdr)

	var fl_row := HBoxContainer.new()
	fl_row.add_theme_constant_override("separation", 8)
	_sites_section.add_child(fl_row)

	var fl_cap := Label.new()
	fl_cap.text = "投料船隊"
	fl_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fl_cap.add_theme_font_size_override("font_size", 13)
	fl_cap.add_theme_color_override("font_color", INK_SUB)
	fl_row.add_child(fl_cap)

	_opt_supply_fleet = OptionButton.new()
	_opt_supply_fleet.name = "OptWorkshopSupplyFleet"
	_opt_supply_fleet.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opt_supply_fleet.custom_minimum_size = Vector2(0.0, 32.0)
	_style_parchment_option_button(_opt_supply_fleet)
	_opt_supply_fleet.item_selected.connect(_on_supply_fleet_selected)
	fl_row.add_child(_opt_supply_fleet)

	_fleet_hint_lbl = Label.new()
	_fleet_hint_lbl.visible = false
	_fleet_hint_lbl.text = ""
	_fleet_hint_lbl.add_theme_font_size_override("font_size", 12)
	_fleet_hint_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_fleet_hint_lbl)
	_sites_section.add_child(_fleet_hint_lbl)

	_sites_vbox = VBoxContainer.new()
	_sites_vbox.name = "WorkshopSitesVBox"
	_sites_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sites_vbox.add_theme_constant_override("separation", 6)
	_sites_section.add_child(_sites_vbox)

	var acq_top_div := UIInkDivider.new()
	acq_top_div.setup(_assets, 8, 2)
	_group_outer_vbox.add_child(acq_top_div)

	# 第三區：可收購坊肆（預設收合折疊，點擊展開，保持外層節點 visible 相容既有測試）
	_acq_panel = UIPaperGridFrame.new()
	_acq_panel.name = "WorkshopAcquisitionPanel"
	_acq_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_panel.setup(_assets, _tb, [])
	_group_outer_vbox.add_child(_acq_panel)
	var acq_body: VBoxContainer = _acq_panel.body_container()
	acq_body.add_theme_constant_override("separation", 8)

	var acq_hdr_hb := HBoxContainer.new()
	acq_hdr_hb.add_theme_constant_override("separation", 12)
	acq_body.add_child(acq_hdr_hb)

	_acq_hdr_lbl = Label.new()
	_acq_hdr_lbl.text = "可收購坊肆（0 處）"
	_acq_hdr_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_hdr_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_acq_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_hdr_lbl.add_theme_font_size_override("font_size", 14)
	_acq_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	acq_hdr_hb.add_child(_acq_hdr_lbl)

	_acq_toggle_btn = Button.new()
	_acq_toggle_btn.name = "BtnToggleWorkshopAcq"
	_acq_toggle_btn.text = "展開"
	_acq_toggle_btn.custom_minimum_size = Vector2(78.0, 30.0)
	_acq_toggle_btn.add_theme_font_override("font", _tb.bold_font())
	_acq_toggle_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(_acq_toggle_btn, [12, 3])
	UIMotion.attach_button_feedback(_acq_toggle_btn)
	_acq_toggle_btn.pressed.connect(func() -> void:
		_acq_expanded = not _acq_expanded
		_sync_acq_collapse_ui()
	)
	acq_hdr_hb.add_child(_acq_toggle_btn)

	_acq_body_wrap = VBoxContainer.new()
	_acq_body_wrap.name = "WorkshopAcqBodyWrap"
	_acq_body_wrap.visible = false
	_acq_body_wrap.add_theme_constant_override("separation", 6)
	acq_body.add_child(_acq_body_wrap)

	_acq_empty_lbl = Label.new()
	_acq_empty_lbl.name = "WorkshopAcqEmptyLabel"
	_acq_empty_lbl.text = "本港暫無可併購之非本號工坊"
	_acq_empty_lbl.visible = false
	_acq_empty_lbl.add_theme_font_size_override("font_size", 13)
	_acq_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_acq_body_wrap.add_child(_acq_empty_lbl)

	_acq_vbox = VBoxContainer.new()
	_acq_vbox.name = "WorkshopAcqVBox"
	_acq_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_vbox.add_theme_constant_override("separation", 6)
	_acq_body_wrap.add_child(_acq_vbox)

	# 底部 24px 緩衝，消除末列半切
	var bottom_pad := Control.new()
	bottom_pad.name = "WorkshopGroupBottomPad"
	bottom_pad.custom_minimum_size = Vector2(0.0, 24.0)
	bottom_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_pad.add_to_group("ui_decorative")
	_group_outer_vbox.add_child(bottom_pad)


func _style_parchment_option_button(opt: OptionButton) -> void:
	if opt == null or _tb == null:
		return
	var norm_sb: StyleBoxTexture = _tb.make_recessed_card_stylebox(8, 3, CARD_BAMBOO_TINT)
	var hov_sb: StyleBoxTexture = _tb.make_recessed_card_stylebox(8, 3, Color(0.98, 0.96, 0.92, 1.0))
	opt.add_theme_stylebox_override("normal", norm_sb)
	opt.add_theme_stylebox_override("hover", hov_sb)
	opt.add_theme_stylebox_override("pressed", hov_sb)
	opt.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	opt.add_theme_color_override("font_color", INK_BRONZE)
	opt.add_theme_color_override("font_hover_color", INK_DARK)
	opt.add_theme_color_override("font_pressed_color", INK_DARK)
	opt.add_theme_color_override("icon_normal_color", INK_BRONZE)
	opt.add_theme_color_override("icon_hover_color", INK_DARK)
	opt.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(opt)
	var pop: PopupMenu = opt.get_popup()
	if pop != null:
		pop.add_theme_stylebox_override("panel", _tb.make_popup_panel_stylebox(8, 6))
		pop.add_theme_color_override("font_color", INK_DARK)
		pop.add_theme_color_override("font_hover_color", INK_BRONZE)


func _step_single_capacity(delta: int) -> void:
	if _single_cur_good_id.is_empty() or _single_cur_moth:
		return
	var cur_idx: int = ACTIVE_CAP_STEPS.find(_single_cur_cap_pct)
	if cur_idx < 0:
		cur_idx = ACTIVE_CAP_STEPS.size() - 1
	var nxt_idx: int = clampi(cur_idx + delta, 0, ACTIVE_CAP_STEPS.size() - 1)
	if nxt_idx == cur_idx:
		return
	execute_set_capacity(_single_cur_good_id, ACTIVE_CAP_STEPS[nxt_idx])


func _sync_acq_collapse_ui() -> void:
	var n: int = _acq_row_keys.size()
	if _acq_hdr_lbl != null:
		_acq_hdr_lbl.text = "可收購坊肆（%d 處）" % n
	if _acq_toggle_btn != null:
		_acq_toggle_btn.text = "收合" if _acq_expanded else "展開"
	if _acq_body_wrap != null:
		_acq_body_wrap.visible = _acq_expanded


func _make_kpi_pill(parent: HBoxContainer, cap_txt: String, init_val: String, val_col: Color, stretch: float) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_stretch_ratio = stretch
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 5, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	card.add_child(hb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	hb.add_child(cap)
	var val := Label.new()
	val.text = init_val
	val.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 14)
	val.add_theme_color_override("font_color", val_col)
	_tb.apply_bold_numeric_font(val)
	hb.add_child(val)
	return val


func _make_big_stat_tile(parent: HBoxContainer, cap_txt: String, init_val: String) -> Label:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 3)
	parent.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.text = init_val
	val.add_theme_font_size_override("font_size", 15)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _make_stat_badge_card(grid: GridContainer, cap_txt: String) -> Label:
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 2)
	grid.add_child(vb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(cap)
	var val := Label.new()
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	val.add_theme_font_size_override("font_size", 15)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	vb.add_child(val)
	return val


func _ws_class_label_zh(cls_id: int, fallback: String = "貧民") -> String:
	return String(WS_CLASS_LABELS_ZH.get(cls_id, fallback))


func _make_empty_box(pad_h: int = 0, pad_v: int = 0) -> StyleBoxEmpty:
	var sb := StyleBoxEmpty.new()
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func _make_row_style(_row_idx: int, _highlight: bool = false, pad_h: int = 6, pad_v: int = 7) -> StyleBox:
	return _make_empty_box(pad_h, pad_v)


func _ensure_unit_regexes() -> void:
	if _rx_day_tael != null:
		return
	_rx_day_tael = RegEx.new()
	_rx_day_tael.compile("([+-]?[0-9,]+(?:\\.[0-9]+)?)\\s*兩\\s*[/／]\\s*日")
	_rx_unit_tael = RegEx.new()
	_rx_unit_tael.compile("([+-]?[0-9,]+(?:\\.[0-9]+)?)\\s*兩\\s*[/／]\\s*件")
	_rx_day_qty = RegEx.new()
	_rx_day_qty.compile("([+-]?[0-9,]+(?:\\.[0-9]+)?)\\s*件\\s*[/／]\\s*日")


func _clean_unit_text(raw: String) -> String:
	var s: String = raw
	if s.is_empty():
		return ""
	if "/" in s or "／" in s:
		_ensure_unit_regexes()
		s = _rx_day_tael.sub(s, "每日 $1 兩", true)
		s = _rx_unit_tael.sub(s, "每件 $1 兩", true)
		s = _rx_day_qty.sub(s, "每日 $1 件", true)
	s = s.replace("兩/日", "兩（每日）")
	s = s.replace("兩／日", "兩（每日）")
	s = s.replace("兩/件", "兩（每件）")
	s = s.replace("兩／件", "兩（每件）")
	s = s.replace("件/日", "件（每日）")
	s = s.replace("件／日", "件（每日）")
	s = s.replace("｜", "　")
	s = s.replace(" | ", "　")
	s = s.replace("|", "　")
	s = s.replace("／", "　")
	s = s.replace("/", "　")
	s = s.replace("•", "　")
	s = s.replace("（本港無停泊船隊）", "無可調用船隻")
	s = s.replace("無停泊船隊", "無可調用船隻")
	return s.strip_edges()


func open_modal(city_id: String, workshops_override: Variant = null, focus_workshop_id: String = "", initial_tab: int = -1) -> void:
	_city_id = city_id
	_workshops_override = workshops_override
	_selected_ws_id = focus_workshop_id
	_selected_ws_idx = 0
	cancel_pending_build()
	_collapse_rebuild_drawers()
	if initial_tab >= 0:
		_active_tab_idx = clampi(initial_tab, TAB_SINGLE, TAB_GROUP)
	else:
		_active_tab_idx = TAB_SINGLE
	visible = true
	refresh()
	switch_tab(_active_tab_idx)
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	cancel_pending_build()
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		_workshops_override = null
		_collapse_rebuild_drawers()
		modal_closed.emit()
	, UIMotion.is_instant())


func sync_selected_fleet(fleet_id: String) -> void:
	_selected_fleet_id = fleet_id
	if visible:
		refresh()


func select_workshop(idx: int) -> void:
	var rows: Array = _last_data.get("workshops", []) as Array
	if rows.is_empty():
		return
	_selected_ws_idx = clampi(idx, 0, rows.size() - 1)
	var new_id: String = String((rows[_selected_ws_idx] as Dictionary).get("workshop_id", ""))
	if new_id != _single_rebuild_for_ws_id:
		_collapse_single_rebuild_drawer()
	_selected_ws_id = new_id
	if visible:
		_render_single_building_tab()


func select_workshop_by_id(workshop_id: String) -> bool:
	if workshop_id.is_empty():
		return false
	var rows: Array = _last_data.get("workshops", []) as Array
	for i in range(rows.size()):
		if String((rows[i] as Dictionary).get("workshop_id", "")) == workshop_id:
			_selected_ws_idx = i
			if workshop_id != _single_rebuild_for_ws_id:
				_collapse_single_rebuild_drawer()
			_selected_ws_id = workshop_id
			if visible:
				_render_single_building_tab()
			return true
	return false


func get_selected_workshop_id() -> String:
	return _selected_ws_id


func active_tab() -> int:
	return _active_tab_idx


func _step_workshop(delta: int) -> void:
	var rows: Array = _last_data.get("workshops", []) as Array
	if rows.is_empty():
		return
	var next_i: int = (_selected_ws_idx + delta) % rows.size()
	if next_i < 0:
		next_i += rows.size()
	select_workshop(next_i)


func _on_single_ws_selected(idx: int) -> void:
	if _opt_single_ws == null or idx < 0:
		return
	var wid: String = String(_opt_single_ws.get_item_metadata(idx))
	if not select_workshop_by_id(wid):
		select_workshop(idx)


func _on_supply_fleet_selected(idx: int) -> void:
	if _opt_supply_fleet == null or idx < 0:
		return
	_selected_fleet_id = String(_opt_supply_fleet.get_item_metadata(idx))
	if visible:
		_render_construction_sites()


func _lookup_buildable_cost_info(good_id: String) -> Dictionary:
	var cost_raw: int = 0
	var gname_zh: String = _session.good_name_zh(good_id) if _session != null else good_id
	for opt_v in (_last_data.get("buildable_workshops", []) as Array):
		var opt: Dictionary = opt_v as Dictionary
		if String(opt.get("good_id", "")) == good_id:
			cost_raw = int(opt.get("cash_cost_raw", 0))
			if opt.has("good_name_zh"):
				gname_zh = String(opt["good_name_zh"])
			break
	if cost_raw <= 0 and _session != null and _session.world() != null:
		var q_v: Variant = _session.world().quote_player_workshop_construction(_session.player_account_ref(), _city_id, good_id)
		if q_v is Dictionary and bool((q_v as Dictionary).get("ok", false)):
			cost_raw = int((q_v as Dictionary).get("cash_cost_raw", 0))
	var cash_raw: int = _session.player_silver_raw() if _session != null else 0
	var m_scale: int = _session.money_scale() if _session != null else 10000
	var abs_thr_raw: int = HIGH_COST_CONFIRM_ABS_TAELS * m_scale
	var meets_abs: bool = cost_raw >= abs_thr_raw
	var meets_pct: bool = (cash_raw > 0) and (cost_raw * 100 >= cash_raw * HIGH_COST_CONFIRM_PCT)
	return {
		"good_id": good_id,
		"workshop_name": "%s工坊" % gname_zh,
		"cost_raw": cost_raw,
		"cash_raw": cash_raw,
		"remaining_cash_raw": cash_raw - cost_raw,
		"needs_confirm": (cost_raw > 0) and (meets_abs or meets_pct),
	}


func should_confirm_build_workshop(good_id: String) -> bool:
	return bool(_lookup_buildable_cost_info(good_id).get("needs_confirm", false))


func is_build_confirm_open() -> bool:
	return _build_confirm_overlay != null and _build_confirm_overlay.visible


func _ensure_build_confirm_overlay() -> void:
	if _build_confirm_overlay != null:
		return
	_build_confirm_overlay = Control.new()
	_build_confirm_overlay.name = "WorkshopBuildConfirmOverlay"
	_build_confirm_overlay.visible = false
	_build_confirm_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_confirm_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_build_confirm_overlay)

	_build_confirm_dim = ColorRect.new()
	_build_confirm_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_confirm_dim.color = UIMotion.BACKDROP_COLOR
	_build_confirm_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_build_confirm_dim.add_to_group("ui_decorative")
	_build_confirm_overlay.add_child(_build_confirm_dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_confirm_overlay.add_child(center)

	_build_confirm_card = PanelContainer.new()
	_build_confirm_card.name = "WorkshopBuildConfirmFrame"
	_build_confirm_card.custom_minimum_size = Vector2(460.0, 0.0)
	_build_confirm_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_build_confirm_card)
	center.add_child(_build_confirm_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_build_confirm_card.add_child(vb)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "大額建廠確認", "", false, true)
	plaque.set_title_alignment(HORIZONTAL_ALIGNMENT_CENTER)
	vb.add_child(plaque)

	var div_c := UIInkDivider.new()
	div_c.setup(_assets, 8, 1)
	vb.add_child(div_c)

	_build_confirm_body_lbl = Label.new()
	_build_confirm_body_lbl.name = "WorkshopBuildConfirmBody"
	_build_confirm_body_lbl.custom_minimum_size = Vector2(380.0, 0.0)
	_build_confirm_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_build_confirm_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_build_confirm_body_lbl.add_theme_font_size_override("font_size", 14)
	_build_confirm_body_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_build_confirm_body_lbl)
	vb.add_child(_build_confirm_body_lbl)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	hb.add_theme_constant_override("separation", 14)
	vb.add_child(hb)

	_btn_build_confirm_no = Button.new()
	_btn_build_confirm_no.name = "BtnBuildConfirmCancel"
	_btn_build_confirm_no.text = "再斟酌"
	_btn_build_confirm_no.custom_minimum_size = Vector2(124.0, 36.0)
	_btn_build_confirm_no.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_build_confirm_no, [12, 4], "regular")
	UIMotion.attach_button_feedback(_btn_build_confirm_no)
	_btn_build_confirm_no.pressed.connect(cancel_pending_build)
	hb.add_child(_btn_build_confirm_no)

	_btn_build_confirm_yes = Button.new()
	_btn_build_confirm_yes.name = "BtnBuildConfirmOk"
	_btn_build_confirm_yes.text = "確認立項"
	_btn_build_confirm_yes.custom_minimum_size = Vector2(124.0, 36.0)
	_btn_build_confirm_yes.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_build_confirm_yes, [12, 4], "regular")
	UIMotion.attach_button_feedback(_btn_build_confirm_yes)
	_btn_build_confirm_yes.pressed.connect(confirm_pending_build)
	hb.add_child(_btn_build_confirm_yes)


func request_build_workshop(good_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "介面籌備中"}
	var info: Dictionary = _lookup_buildable_cost_info(good_id)
	if not bool(info.get("needs_confirm", false)):
		return execute_build_workshop(good_id)
	_ensure_build_confirm_overlay()
	_pending_build_good_id = good_id
	var cost_txt: String = _session.format_money_raw(int(info["cost_raw"]), 2)
	var rem_txt: String = _session.format_signed_money_raw(int(info["remaining_cash_raw"]), 2)
	_build_confirm_body_lbl.text = "即將立項興建「%s」\n預計開工現金支出：%s 兩\n立項後剩餘庫銀：%s 兩\n確定要立即斥資立項嗎？" % [
		String(info["workshop_name"]),
		cost_txt,
		rem_txt,
	]
	_build_confirm_overlay.visible = true
	UIMotion.open_modal(_build_confirm_card, _build_confirm_dim, UIMotion.is_instant())
	if _btn_build_confirm_no != null and is_inside_tree():
		_btn_build_confirm_no.grab_focus()
	return {"ok": true, "pending_confirm": true, "info": info}


func confirm_pending_build() -> Dictionary:
	var gid: String = _pending_build_good_id
	cancel_pending_build()
	if gid.is_empty():
		return {"ok": false, "error": "無待確認項目"}
	return execute_build_workshop(gid)


func cancel_pending_build() -> void:
	_pending_build_good_id = ""
	if _build_confirm_overlay != null:
		_build_confirm_overlay.visible = false


func execute_build_workshop(good_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "介面籌備中"}
	var res: Dictionary = _session.execute_build_player_workshop(_city_id, good_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已立項建廠"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_m: String = String(res.get("message", res.get("error", "立項建廠失敗")))
		_set_status(err_m, false)
	return res


func execute_supply_site(site_id: String, from_fleet: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "介面籌備中"}
	var res: Dictionary = _session.execute_supply_construction_site(
		_city_id, site_id, from_fleet, _selected_fleet_id if from_fleet else ""
	)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Cargo_Transfer")
		var msg: String = String(res.get("message", "投料完成"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_m: String = String(res.get("message", res.get("error", "投料失敗")))
		_set_status(err_m, false)
	return res


func execute_set_capacity(good_id: String, pct: int) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "介面籌備中"}
	var res: Dictionary = _session.execute_set_player_workshop_capacity(_city_id, good_id, pct)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "產能已調整"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "調產失敗")))
		_set_status(err_m, false)
	return res


func execute_toggle_mothball(good_id: String, mothball: bool) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "介面籌備中"}
	var res: Dictionary = _session.execute_toggle_player_workshop_mothball(_city_id, good_id, mothball)
	if bool(res.get("ok", false)):
		var msg: String = String(res.get("message", "狀態已更新"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		var err_m: String = String(res.get("message", res.get("error", "切換失敗")))
		_set_status(err_m, false)
	return res


func _make_rebuild_entry_button(node_name: String, cb: Callable) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = "原地改建"
	btn.icon = _assets.get_texture(REBUILD_ICON_KEY)
	btn.expand_icon = true
	btn.add_theme_constant_override("icon_max_width", REBUILD_ICON_MAX_PX)
	btn.custom_minimum_size = Vector2(122.0, 34.0)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.add_theme_font_size_override("font_size", 14)
	btn.tooltip_text = "沿用原址地契改建為本港其他特產工坊"
	_tb.style_compact_secondary_button(btn, [10, 4])
	UIMotion.attach_button_feedback(btn)
	btn.pressed.connect(cb)
	return btn


func _build_inline_rebuild_drawer(
		node_name: String,
		on_target_selected: Callable,
		on_confirm: Callable,
		on_cancel: Callable) -> Dictionary:
	var root := VBoxContainer.new()
	root.name = node_name
	root.visible = false
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 8)

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 1)
	root.add_child(top_div)

	var hdr_hb := HBoxContainer.new()
	hdr_hb.add_theme_constant_override("separation", 12)
	root.add_child(hdr_hb)

	var title_l := Label.new()
	title_l.text = "原地改建方案"
	title_l.add_theme_font_override("font", _tb.bold_font())
	title_l.add_theme_font_size_override("font_size", 14)
	title_l.add_theme_color_override("font_color", INK_DARK)
	hdr_hb.add_child(title_l)

	var keep_l := Label.new()
	keep_l.name = "%s_KeepHint" % node_name
	keep_l.text = "沿用原址地契，免拆遷重選地格"
	keep_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	keep_l.add_theme_font_size_override("font_size", 12)
	keep_l.add_theme_color_override("font_color", INK_BRONZE)
	hdr_hb.add_child(keep_l)

	var sel_hb := HBoxContainer.new()
	sel_hb.add_theme_constant_override("separation", 10)
	root.add_child(sel_hb)

	var sel_cap := Label.new()
	sel_cap.text = "目標工坊"
	sel_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sel_cap.add_theme_font_size_override("font_size", 13)
	sel_cap.add_theme_color_override("font_color", INK_SUB)
	sel_hb.add_child(sel_cap)

	var opt := OptionButton.new()
	opt.name = "%s_TargetOpt" % node_name
	opt.custom_minimum_size = Vector2(280.0, 34.0)
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.item_selected.connect(on_target_selected)
	sel_hb.add_child(opt)

	var cost_l := Label.new()
	cost_l.name = "%s_CostLbl" % node_name
	cost_l.text = ""
	cost_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cost_l.add_theme_font_size_override("font_size", 13)
	cost_l.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(cost_l)
	root.add_child(cost_l)

	var mats_l := Label.new()
	mats_l.name = "%s_MatsLbl" % node_name
	mats_l.text = ""
	mats_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	mats_l.add_theme_font_size_override("font_size", 12)
	mats_l.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(mats_l)
	root.add_child(mats_l)

	var reason_l := Label.new()
	reason_l.name = "%s_ReasonLbl" % node_name
	reason_l.visible = false
	reason_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	reason_l.add_theme_font_override("font", _tb.bold_font())
	reason_l.add_theme_font_size_override("font_size", 13)
	reason_l.add_theme_color_override("font_color", INK_LOSS)
	root.add_child(reason_l)

	var act_hb := HBoxContainer.new()
	act_hb.add_theme_constant_override("separation", 10)
	root.add_child(act_hb)

	var act_sp := Control.new()
	act_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	act_hb.add_child(act_sp)

	var btn_cancel := Button.new()
	btn_cancel.name = "%s_BtnCancel" % node_name
	btn_cancel.text = "取消"
	btn_cancel.custom_minimum_size = Vector2(88.0, 34.0)
	btn_cancel.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_cancel, [12, 4])
	UIMotion.attach_button_feedback(btn_cancel)
	btn_cancel.pressed.connect(on_cancel)
	act_hb.add_child(btn_cancel)

	var btn_confirm := Button.new()
	btn_confirm.name = "%s_BtnConfirm" % node_name
	btn_confirm.text = "確認改建"
	btn_confirm.custom_minimum_size = Vector2(114.0, 34.0)
	btn_confirm.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(btn_confirm, [12, 4])
	UIMotion.attach_button_feedback(btn_confirm)
	btn_confirm.pressed.connect(on_confirm)
	act_hb.add_child(btn_confirm)

	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 8, 1)
	root.add_child(bot_div)

	return {
		"root": root,
		"keep_lbl": keep_l,
		"opt": opt,
		"cost_lbl": cost_l,
		"mats_lbl": mats_l,
		"reason_lbl": reason_l,
		"btn_confirm": btn_confirm,
		"btn_cancel": btn_cancel,
	}


func _call_preview_workshop_rebuild(city_id: String, old_workshop_id: String, target_good_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or city_id.is_empty() or old_workshop_id.is_empty() or target_good_id.is_empty():
		return {"ok": false, "can_rebuild": false, "error": "rebuild_rejected"}
	if _session.has_method("preview_player_workshop_rebuild"):
		var pv: Variant = _session.call("preview_player_workshop_rebuild", city_id, old_workshop_id, target_good_id)
		if pv is Dictionary:
			return (pv as Dictionary).duplicate(true)
	var w: Variant = _session.world()
	if w != null and w.has_method("quote_workshop_rebuild"):
		return (w.call("quote_workshop_rebuild", _session.player_account_ref(), city_id, old_workshop_id, target_good_id) as Dictionary).duplicate(true)
	return {"ok": false, "can_rebuild": false, "error": "rebuild_disabled"}


func _call_execute_workshop_rebuild(city_id: String, old_workshop_id: String, target_good_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or city_id.is_empty() or old_workshop_id.is_empty() or target_good_id.is_empty():
		return {"ok": false, "error": "rebuild_rejected"}
	if _session.has_method("execute_player_workshop_rebuild"):
		var ev: Variant = _session.call("execute_player_workshop_rebuild", city_id, old_workshop_id, target_good_id)
		if ev is Dictionary:
			return (ev as Dictionary).duplicate(true)
	var w: Variant = _session.world()
	if w != null and w.has_method("rebuild_workshop"):
		return (w.call("rebuild_workshop", _session.player_account_ref(), city_id, old_workshop_id, target_good_id) as Dictionary).duplicate(true)
	return {"ok": false, "error": "rebuild_disabled"}


func _is_player_owned_completed_workshop(workshop_id: String) -> bool:
	if _session == null or not _session.is_ready() or workshop_id.is_empty() or bool(_last_data.get("is_override_mode", false)):
		return false
	var w: Variant = _session.world()
	if w == null:
		return false
	var sim: SingleCitySimulation = w.get_city(_city_id)
	if sim == null:
		return false
	var pa_ref: Array = _session.player_account_ref()
	if pa_ref.size() < 2:
		return false
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.workshop_id == workshop_id:
			return ws.owner_account.size() >= 2 and String(ws.owner_account[0]) == String(pa_ref[0]) and String(ws.owner_account[1]) == String(pa_ref[1])
	return false


func _first_owned_workshop_id_for_good(good_id: String) -> String:
	if good_id.is_empty() or bool(_last_data.get("is_override_mode", false)):
		return ""
	for wr_v in (_last_data.get("workshops", []) as Array):
		var wr: Dictionary = wr_v
		if String(wr.get("output_good_id", "")) == good_id:
			var wid: String = String(wr.get("workshop_id", ""))
			if _is_player_owned_completed_workshop(wid):
				return wid
	return ""


func _list_rebuild_targets_for_workshop(old_workshop_id: String) -> Array:
	var out: Array = []
	var old_ws: SingleCitySimulation.WorkshopState = _find_workshop_state(old_workshop_id)
	if old_ws == null:
		return out
	var old_good: String = old_ws.output_good_id
	for opt_v in (_last_data.get("buildable_workshops", []) as Array):
		var o: Dictionary = opt_v
		var gid: String = String(o.get("output_good_id", ""))
		if gid.is_empty() or gid == old_good:
			continue
		var out_clean: String = _clean_unit_text(String(o.get("full_output_text", "")))
		out.append({
			"good_id": gid,
			"label": "%s工坊（%s　%s）" % [
				String(o.get("output_good_name_zh", _session.good_name_zh(gid))),
				String(o.get("tier_label", "初階")),
				out_clean if not out_clean.is_empty() else "特產工坊",
			],
		})
	return out


func _looks_like_error_code(s: String) -> bool:
	var trimmed: String = s.strip_edges()
	if trimmed.is_empty():
		return false
	for i in range(trimmed.length()):
		var ch: int = trimmed.unicode_at(i)
		var is_ascii_code: bool = (ch >= 97 and ch <= 122) or (ch >= 65 and ch <= 90) or (ch >= 48 and ch <= 57) or ch == 95
		if not is_ascii_code:
			return false
	return true


func _format_rebuild_reason_zh(res: Dictionary) -> String:
	var r_zh: String = String(res.get("reason_zh", "")).strip_edges()
	if not r_zh.is_empty() and not _looks_like_error_code(r_zh):
		return _clean_unit_text(r_zh)
	var msg: String = String(res.get("message", "")).strip_edges()
	if not msg.is_empty() and not _looks_like_error_code(msg):
		return _clean_unit_text(msg)
	var err_code: String = String(res.get("error", "")).strip_edges()
	if REBUILD_ERROR_ZH.has(err_code):
		return String(REBUILD_ERROR_ZH[err_code])
	return "暫不符合原地改建條件"


func _format_rebuild_materials_summary(quote: Dictionary) -> Dictionary:
	var wh: Warehouse = _session.world().get_player_warehouse(_city_id, _session.player_id()) if (_session != null and _session.world() != null) else null
	var parts: PackedStringArray = PackedStringArray()
	var has_short: bool = false
	var mat_rows_v: Variant = quote.get("material_rows", null)
	if mat_rows_v is Array and not (mat_rows_v as Array).is_empty():
		for mr_v in (mat_rows_v as Array):
			var mr: Dictionary = mr_v
			var mgid: String = String(mr.get("good_id", ""))
			var req_raw: int = int(mr.get("required_raw", 0))
			var have_raw: int = int(mr.get("warehouse_stock_raw", wh.quantity_of(mgid) if wh != null else 0))
			var short_raw: int = maxi(0, req_raw - have_raw)
			if short_raw > 0:
				has_short = true
			var mname: String = String(mr.get("name_zh", _session.good_name_zh(mgid)))
			var tail: String = ("（缺 %s 件）" % _session.format_qty_raw(short_raw, 0)) if short_raw > 0 else "（已齊）"
			parts.append("%s：現存 %s 件，需 %s 件%s" % [mname, _session.format_qty_raw(have_raw, 0), _session.format_qty_raw(req_raw, 0), tail])
	else:
		var req_map_v: Variant = quote.get("required_materials", {})
		if req_map_v is Dictionary:
			var req_map: Dictionary = req_map_v as Dictionary
			var keys: Array = req_map.keys()
			keys.sort()
			for k_v in keys:
				var mgid2: String = String(k_v)
				var req_raw2: int = int(req_map[k_v])
				var have_raw2: int = wh.quantity_of(mgid2) if wh != null else 0
				var short_raw2: int = maxi(0, req_raw2 - have_raw2)
				if short_raw2 > 0:
					has_short = true
				var mname2: String = _session.good_name_zh(mgid2)
				var tail2: String = ("（缺 %s 件）" % _session.format_qty_raw(short_raw2, 0)) if short_raw2 > 0 else "（已齊）"
				parts.append("%s：現存 %s 件，需 %s 件%s" % [mname2, _session.format_qty_raw(have_raw2, 0), _session.format_qty_raw(req_raw2, 0), tail2])
	var text: String = "本港商棧建材：無須額外建材" if parts.is_empty() else ("本港商棧建材：" + "　".join(parts))
	return {"text": _clean_unit_text(text), "has_shortfall": has_short}


func _render_rebuild_drawer_state(ui: Dictionary, old_workshop_id: String, preferred_target_good: String) -> String:
	var root: VBoxContainer = ui.get("root", null) as VBoxContainer
	if root == null:
		return ""
	var opt: OptionButton = ui["opt"] as OptionButton
	var keep_l: Label = ui["keep_lbl"] as Label
	var cost_l: Label = ui["cost_lbl"] as Label
	var mats_l: Label = ui["mats_lbl"] as Label
	var reason_l: Label = ui["reason_lbl"] as Label
	var btn_confirm: Button = ui["btn_confirm"] as Button

	if not _is_player_owned_completed_workshop(old_workshop_id):
		root.visible = false
		return ""

	var targets: Array = _list_rebuild_targets_for_workshop(old_workshop_id)
	var opt_entries: Array = []
	var selected_gid: String = ""
	for t_v in targets:
		var t: Dictionary = t_v
		var gid: String = String(t["good_id"])
		opt_entries.append({"meta": gid, "label": _clean_unit_text(String(t["label"])), "disabled": false})
		if gid == preferred_target_good:
			selected_gid = gid
	if selected_gid.is_empty() and not targets.is_empty():
		selected_gid = String((targets[0] as Dictionary)["good_id"])
	ThemeBuilder.sync_option_button_items(opt, opt_entries, selected_gid, "本港無其他可改建特產")

	keep_l.text = "沿用原址地契，免拆遷重選地格"
	if selected_gid.is_empty():
		cost_l.text = "本港尚無其他可改建之特產工坊品項"
		mats_l.text = ""
		reason_l.visible = true
		reason_l.text = "本港僅有一種特產配方，無法改建為其他工坊"
		reason_l.add_theme_color_override("font_color", INK_LOSS)
		btn_confirm.disabled = true
		UIMotion.sync_button_state(btn_confirm)
		root.visible = true
		return ""

	var quote: Dictionary = _call_preview_workshop_rebuild(_city_id, old_workshop_id, selected_gid)
	var dec: int = GameSession.HUD_SILVER_DECIMALS
	var ok_q: bool = bool(quote.get("ok", false))
	var can_rb: bool = ok_q and bool(quote.get("can_rebuild", false))
	var cash_raw: int = int(quote.get("cash_cost_raw", 0))
	var bal_raw: int = int(quote.get("balance_raw", _session.player_silver_raw()))
	var days: int = int(quote.get("build_days", 0))
	if ok_q:
		cost_l.text = "改建規費 %s 兩　本號現銀 %s 兩　工期 %d 天" % [
			_session.format_money_raw(cash_raw, dec),
			_session.format_money_raw(bal_raw, dec),
			days,
		]
	else:
		cost_l.text = "改建估價暫不可用"

	var gx: int = int(quote.get("fixed_gx", -1))
	var gy: int = int(quote.get("fixed_gy", -1))
	var facing: String = String(quote.get("fixed_facing", ""))
	if gx >= 0 and gy >= 0:
		keep_l.tooltip_text = "保留原址格位（%d，%d）與朝向" % [gx, gy] + (("（%s）" % facing) if not facing.is_empty() else "")
	else:
		keep_l.tooltip_text = "沿用原工坊地契與朝向，免拆遷重選地格"

	var mat_info: Dictionary = _format_rebuild_materials_summary(quote)
	mats_l.text = String(mat_info["text"])
	var has_short: bool = bool(mat_info["has_shortfall"])
	mats_l.add_theme_color_override("font_color", INK_LOSS if has_short else INK_SUB)

	if not can_rb:
		reason_l.visible = true
		reason_l.text = _format_rebuild_reason_zh(quote)
		reason_l.add_theme_color_override("font_color", INK_LOSS)
	elif has_short:
		reason_l.visible = true
		reason_l.text = "本港商棧建材尚有缺口，立項後須自商棧或船艙補齊建材方可動工"
		reason_l.add_theme_color_override("font_color", INK_BRONZE)
	else:
		reason_l.visible = false
		reason_l.text = ""

	btn_confirm.disabled = not can_rb
	btn_confirm.tooltip_text = ("確認原地改建為%s工坊" % _session.good_name_zh(selected_gid)) if can_rb else reason_l.text
	UIMotion.sync_button_state(btn_confirm)
	root.visible = true
	return selected_gid


func _collapse_single_rebuild_drawer() -> void:
	_single_rebuild_expanded = false
	_single_rebuild_for_ws_id = ""
	_single_rebuild_target_good_id = ""
	var root: VBoxContainer = _single_rebuild_ui.get("root", null) as VBoxContainer
	if root != null:
		root.visible = false


func _collapse_group_rebuild_drawer() -> void:
	_group_rebuild_open_good = ""
	_group_rebuild_for_ws_id = ""
	_group_rebuild_target_good_id = ""
	for gc_v in _group_cards.values():
		var gc: Dictionary = gc_v
		var rb_ui: Dictionary = gc.get("rebuild_ui", {}) as Dictionary
		var root: VBoxContainer = rb_ui.get("root", null) as VBoxContainer
		if root != null:
			root.visible = false


func _collapse_rebuild_drawers() -> void:
	_collapse_single_rebuild_drawer()
	_collapse_group_rebuild_drawer()


func _on_single_rebuild_pressed() -> void:
	if not _is_player_owned_completed_workshop(_selected_ws_id):
		return
	if _single_rebuild_expanded and _single_rebuild_for_ws_id == _selected_ws_id:
		_collapse_single_rebuild_drawer()
		return
	_single_rebuild_expanded = true
	_single_rebuild_for_ws_id = _selected_ws_id
	_single_rebuild_target_good_id = _render_rebuild_drawer_state(_single_rebuild_ui, _selected_ws_id, _single_rebuild_target_good_id)


func _on_single_rebuild_target_selected(idx: int) -> void:
	var opt: OptionButton = _single_rebuild_ui.get("opt", null) as OptionButton
	if opt == null or idx < 0:
		return
	_single_rebuild_target_good_id = String(opt.get_item_metadata(idx))
	_single_rebuild_target_good_id = _render_rebuild_drawer_state(_single_rebuild_ui, _single_rebuild_for_ws_id, _single_rebuild_target_good_id)


func _on_single_rebuild_confirm_pressed() -> void:
	if _single_rebuild_for_ws_id.is_empty() or _single_rebuild_target_good_id.is_empty():
		return
	execute_rebuild_workshop(_single_rebuild_for_ws_id, _single_rebuild_target_good_id)


func _on_group_rebuild_pressed(good_id: String) -> void:
	var wid: String = _first_owned_workshop_id_for_good(good_id)
	if wid.is_empty():
		return
	if _group_rebuild_open_good == good_id and _group_rebuild_for_ws_id == wid:
		_collapse_group_rebuild_drawer()
		return
	_collapse_group_rebuild_drawer()
	_group_rebuild_open_good = good_id
	_group_rebuild_for_ws_id = wid
	if _group_cards.has(good_id):
		var rb_ui: Dictionary = (_group_cards[good_id] as Dictionary).get("rebuild_ui", {}) as Dictionary
		_group_rebuild_target_good_id = _render_rebuild_drawer_state(rb_ui, wid, "")


func _on_group_rebuild_target_selected(good_id: String, idx: int) -> void:
	if not _group_cards.has(good_id):
		return
	var rb_ui: Dictionary = (_group_cards[good_id] as Dictionary).get("rebuild_ui", {}) as Dictionary
	var opt: OptionButton = rb_ui.get("opt", null) as OptionButton
	if opt == null or idx < 0:
		return
	_group_rebuild_target_good_id = String(opt.get_item_metadata(idx))
	_group_rebuild_target_good_id = _render_rebuild_drawer_state(rb_ui, _group_rebuild_for_ws_id, _group_rebuild_target_good_id)


func execute_rebuild_workshop(old_workshop_id: String, target_good_id: String) -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return {"ok": false, "error": "rebuild_rejected"}
	var res: Dictionary = _call_execute_workshop_rebuild(_city_id, old_workshop_id, target_good_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		_collapse_rebuild_drawers()
		var msg: String = _clean_unit_text(String(res.get("message", "")))
		if msg.is_empty() or _looks_like_error_code(msg):
			msg = "已原地立項改建為%s工坊（沿用原址地契）" % _session.good_name_zh(target_good_id)
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_zh: String = _format_rebuild_reason_zh(res)
		_set_status(err_zh, false)
	return res


func _compute_buildable_breakeven(city_id: String, good_id: String, opt_view: Dictionary, raw_opt: Dictionary) -> Dictionary:
	if _session == null or not _session.is_ready() or city_id.is_empty() or good_id.is_empty():
		return {"ok": false, "revealed": false}
	if not _session.has_live_port_access(city_id):
		return {"ok": false, "revealed": false}
	var w: Variant = _session.world()
	if w == null:
		return {"ok": false, "revealed": false}
	var sim: SingleCitySimulation = w.get_city(city_id)
	if sim == null:
		return {"ok": false, "revealed": false}
	var mkt: Market = sim.market()
	if mkt == null or raw_opt.is_empty():
		return {"ok": false, "revealed": true}
	var out_raw: int = int(raw_opt.get("full_output_qty_raw", opt_view.get("full_output_qty_raw", 0)))
	if out_raw <= 0:
		return {"ok": false, "revealed": true}
	var pa_ref: Array = _session.player_account_ref()
	var m_scale: int = maxi(1, _session.money_scale())
	var q_scale: int = maxi(1, _session.qty_scale())
	var out_qty_bf: Array = BigFrac.make_ints(out_raw, q_scale)
	var wcls: int = int(raw_opt.get("worker_class", opt_view.get("worker_class", Settlement.ResidentClass.POOR)))
	var req_workers: int = int(raw_opt.get("max_workers", opt_view.get("max_workers", 0)))
	var lr_raw: int = int(raw_opt.get("daily_land_rent_raw", opt_view.get("daily_land_rent_raw", 0)))

	var t_eff_if: PackedInt64Array = mkt.effective_trade_tax_rate(pa_ref)
	var t_eff_bf: Array = BigFrac.from_int_frac(t_eff_if) if not t_eff_if.is_empty() else BigFrac.zero()
	var inp_cost_bf: Array = BigFrac.zero()
	for pair_v in (raw_opt.get("full_input_demands", []) as Array):
		if pair_v is Array and (pair_v as Array).size() >= 2:
			var ig: String = String((pair_v as Array)[0])
			var iq_raw: int = int((pair_v as Array)[1])
			var ig_px_if: PackedInt64Array = mkt.current_price(ig)
			var ig_px_bf: Array = BigFrac.from_int_frac(ig_px_if) if not ig_px_if.is_empty() else BigFrac.zero()
			inp_cost_bf = BigFrac.add(inp_cost_bf, BigFrac.mul(BigFrac.make_ints(iq_raw, q_scale), ig_px_bf))
	var inp_taxed_bf: Array = BigFrac.mul(inp_cost_bf, BigFrac.add(BigFrac.one(), t_eff_bf))

	var sim_cfg: Dictionary = sim.config()
	var wages_map: Dictionary = sim_cfg.get("wages_by_class", {}) as Dictionary
	var w_unit_v: Variant = wages_map.get(wcls, wages_map.get(str(wcls), null))
	var w_unit_bf: Array = BigFrac.zero()
	if w_unit_v is Array and (w_unit_v as Array).size() == 2:
		w_unit_bf = w_unit_v as Array
	elif w_unit_v is PackedInt64Array and not (w_unit_v as PackedInt64Array).is_empty():
		w_unit_bf = BigFrac.from_int_frac(w_unit_v as PackedInt64Array)
	elif w_unit_v is int:
		w_unit_bf = BigFrac.make_ints(int(w_unit_v), m_scale)
	var wage_bf: Array = BigFrac.mul(BigFrac.from_int(req_workers), w_unit_bf)
	var rent_bf: Array = BigFrac.make_ints(lr_raw, m_scale)
	var total_cost_bf: Array = BigFrac.add(BigFrac.add(inp_taxed_bf, wage_bf), rent_bf)
	var breakeven_bf: Array = BigFrac.div(total_cost_bf, out_qty_bf)
	var spot_if: PackedInt64Array = mkt.current_price(good_id)
	var spot_bf: Array = BigFrac.from_int_frac(spot_if) if not spot_if.is_empty() else BigFrac.zero()
	var band: int = mkt.current_band(good_id)

	var breakeven_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(breakeven_bf, BigFrac.from_int(m_scale)))
	var spot_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(spot_bf, BigFrac.from_int(m_scale)))
	var below_breakeven: bool = BigFrac.cmp(spot_bf, breakeven_bf) < 0
	var is_glut: bool = (band == Pricing.BAND_4_GLUT)

	var dec: int = GameSession.HUD_SILVER_DECIMALS
	var be_txt: String = _session.format_frac_decimal(breakeven_bf, dec)
	var sp_txt: String = _session.format_frac_decimal(spot_bf, dec)
	var alert_txt: String = ""
	if below_breakeven and is_glut:
		alert_txt = "市價低於保本，本港貨滿價低"
	elif below_breakeven:
		alert_txt = "市價低於保本，建坊即虧"
	elif is_glut:
		alert_txt = "本港貨滿價低，慎防積壓"

	return {
		"ok": true,
		"revealed": true,
		"breakeven_raw": breakeven_raw,
		"spot_raw": spot_raw,
		"breakeven_text": "保本單價 每件 %s 兩" % be_txt,
		"spot_text": "本港市價 每件 %s 兩" % sp_txt,
		"compare_text": "保本單價 每件 %s 兩　本港市價 每件 %s 兩" % [be_txt, sp_txt],
		"below_breakeven": below_breakeven,
		"is_glut": is_glut,
		"band": band,
		"alert_text": alert_txt,
	}


func _set_status(msg: String, ok_tone: bool) -> void:
	if _status_lbl == null:
		return
	_status_lbl.text = _clean_unit_text(msg)
	_status_lbl.add_theme_color_override("font_color", INK_PROFIT if ok_tone else INK_LOSS)


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var d: Dictionary = _session.build_player_workshop_data(_city_id, _workshops_override)
	_last_data = d.duplicate(true)
	if d.is_empty():
		return

	var city_zh: String = String(d.get("name_zh", _city_id))
	var cnt: int = int(d.get("owned_count", 0))
	var bld_cnt: int = int(d.get("building_count", 0))
	_title_lbl.text = "%s　工坊實業" % city_zh
	_count_lbl.text = "自有工坊（%d）　在建（%d）" % [cnt, bld_cnt]

	var act_w: int = int(d.get("total_active_workers", 0))
	var eff_w: int = int(d.get("total_effective_max_workers", 0))
	var hire_bp: int = clampi(int(d.get("hire_ratio_bp", 0)), 0, 10000)
	var hire_pct: int = int(round(float(hire_bp) / 100.0))
	_hire_bar.set_value(hire_pct, "", "匠人聘僱達成率 %d%%" % hire_pct)
	var hire_sum: String = _clean_unit_text(String(d.get("hire_summary_text", "")))
	_hire_status_lbl.text = ("在職 %d　編制 %d 人（%s）" % [act_w, eff_w, hire_sum]) if not hire_sum.is_empty() else ("在職 %d　編制 %d 人" % [act_w, eff_w])
	_opex_margin_lbl.text = "支出 %s　毛利 %s" % [
		_clean_unit_text(String(d.get("total_daily_cost_text", "每日 0.00 兩"))),
		_clean_unit_text(String(d.get("total_est_margin_text", "每日 0.00 兩"))),
	]

	var has_wh: bool = bool(d.get("has_warehouse", false))
	_no_wh_banner.visible = not has_wh

	# Tab 0 與 Tab 1 皆維持原地刷新以確保 M7-3 跨 Tick 按鈕物件池不銷毀且立即可用
	_render_single_building_tab()
	_render_buildable_workshops()
	_render_construction_sites()
	if cnt == 0:
		if _group_empty_box != null:
			_group_empty_box.visible = true
		_group_empty_lbl.visible = true
		_collapse_rebuild_drawers()
		_clear_children(_cards_vbox)
		_capacity_buttons.clear()
		_mothball_buttons.clear()
		_group_rebuild_buttons.clear()
		_group_keys.clear()
		_group_cards.clear()
	else:
		if _group_empty_box != null:
			_group_empty_box.visible = false
		_group_empty_lbl.visible = false
		_render_populated_state()
	_render_acquisition_tab()


func _find_workshop_state(workshop_id: String) -> SingleCitySimulation.WorkshopState:
	if _workshops_override is Array:
		for ov_v in (_workshops_override as Array):
			if ov_v is SingleCitySimulation.WorkshopState:
				var ws_ov: SingleCitySimulation.WorkshopState = ov_v
				if ws_ov.workshop_id == workshop_id:
					return ws_ov
	if _session == null or _session.world() == null or _city_id.is_empty():
		return null
	var sim: SingleCitySimulation = _session.world().get_city(_city_id)
	if sim == null:
		return null
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.workshop_id == workshop_id:
			return ws
	return null


func _find_group_for_good(good_id: String) -> Dictionary:
	for g_v in (_last_data.get("workshop_groups", []) as Array):
		var g: Dictionary = g_v
		if String(g.get("output_good_id", "")) == good_id:
			return g
	return {}


func _compute_single_diagnostics(ws_row: Dictionary) -> Dictionary:
	var dec: int = GameSession.HUD_SILVER_DECIMALS
	var wid: String = String(ws_row.get("workshop_id", ""))
	var gid: String = String(ws_row.get("output_good_id", ""))
	var ws_obj: SingleCitySimulation.WorkshopState = _find_workshop_state(wid)
	var grp: Dictionary = _find_group_for_good(gid)

	var mat_raw: int = int(ws_row.get("mat_cost_raw", 0))
	var wage_raw: int = int(ws_row.get("wage_raw", 0))
	var lr_raw: int = int(ws_row.get("land_rent_raw", 0))
	var tot_raw: int = int(ws_row.get("total_cost_raw", mat_raw + wage_raw + lr_raw))
	var margin_raw: int = int(ws_row.get("est_margin_raw", 0))
	var rev_raw: int = tot_raw + margin_raw
	var act_w: int = int(ws_row.get("active_workers", 0))
	var eff_w: int = int(ws_row.get("effective_max_workers", 30))
	var max_w: int = ws_obj.max_workers if ws_obj != null else maxi(eff_w, 30)
	var is_moth: bool = (ws_obj.is_mothballed if ws_obj != null else false) or (String(ws_row.get("status_kind", "")) == "mothballed")
	var missing_w: int = int(ws_row.get("missing_workers", maxi(0, eff_w - act_w)))

	var m_scale: int = maxi(1, _session.money_scale())
	var q_scale: int = maxi(1, _session.qty_scale())
	var sim: SingleCitySimulation = _session.world().get_city(_city_id) if (_session != null and _session.world() != null) else null
	var mkt: Market = sim.market() if sim != null else null
	var wh: Warehouse = _session.world().get_player_warehouse(_city_id, _session.player_id()) if (_session != null and _session.world() != null) else null

	var spot_bf: Array = BigFrac.from_int_frac(mkt.current_price(gid)) if mkt != null else BigFrac.zero()
	var spot_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(spot_bf, BigFrac.from_int(m_scale)))
	var has_spot: bool = mkt != null

	var out_qty_bf: Array = BigFrac.zero()
	if ws_obj != null and not is_moth and act_w > 0 and max_w > 0:
		out_qty_bf = BigFrac.mul(
			BigFrac.make_ints(ws_obj.full_output_qty_raw, q_scale),
			BigFrac.make_ints(act_w, max_w)
		)

	var mat_bf: Array = BigFrac.make_ints(mat_raw, m_scale)
	var wage_bf: Array = BigFrac.make_ints(wage_raw, m_scale)
	var lr_bf: Array = BigFrac.make_ints(lr_raw, m_scale)
	var tot_bf: Array = BigFrac.make_ints(tot_raw, m_scale)

	var unit_mat_txt: String = "0.00"
	var unit_wage_txt: String = "0.00"
	var unit_lr_txt: String = "0.00"
	var unit_tot_txt: String = "0.00"
	var unit_spread_raw: int = 0
	var unit_spread_bf: Array = BigFrac.zero()
	var has_unit_cost: bool = false

	if not BigFrac.is_zero(out_qty_bf):
		has_unit_cost = true
		var u_mat_bf: Array = BigFrac.div(mat_bf, out_qty_bf)
		var u_wage_bf: Array = BigFrac.div(wage_bf, out_qty_bf)
		var u_lr_bf: Array = BigFrac.div(lr_bf, out_qty_bf)
		var u_tot_bf: Array = BigFrac.div(tot_bf, out_qty_bf)
		unit_mat_txt = _session.format_frac_decimal(u_mat_bf, dec)
		unit_wage_txt = _session.format_frac_decimal(u_wage_bf, dec)
		unit_lr_txt = _session.format_frac_decimal(u_lr_bf, dec)
		unit_tot_txt = _session.format_frac_decimal(u_tot_bf, dec)
		if has_spot:
			unit_spread_bf = BigFrac.sub(spot_bf, u_tot_bf)
			unit_spread_raw = BigFrac.round_half_to_even_int(BigFrac.mul(unit_spread_bf, BigFrac.from_int(m_scale)))

	# 檢查原料缺貨名稱
	var missing_mat_name: String = ""
	if ws_obj != null and wh != null and not is_moth:
		for rv in ws_obj.full_input_demands:
			var r_arr: Array = rv
			var in_gid: String = String(r_arr[0])
			if wh.quantity_of(in_gid) <= 0:
				missing_mat_name = _session.good_name_zh(in_gid)
				break

	var is_short_grp: bool = bool(grp.get("is_material_shortage", false))
	var diag_msg: String = ""
	var diag_tone: String = "ok"
	if is_moth:
		diag_msg = "封存停工中，每日照繳地租 %s 兩，復工前留意市價與備料" % _session.format_money_raw(lr_raw, dec)
		diag_tone = "neutral"
	elif act_w <= 0:
		diag_msg = "本港無待業市民可僱，宜增建民居並備足糧鹽吸納流民"
		diag_tone = "warn"
	elif not missing_mat_name.is_empty():
		diag_msg = "商棧缺%s原料，請採辦入棧或由外埠船隊轉運" % missing_mat_name
		diag_tone = "loss"
	elif is_short_grp:
		diag_msg = "本棧原料存量偏低（%s），建議及早補料" % String(grp.get("supply_days_text", "原料偏緊"))
		diag_tone = "loss"
	elif has_unit_cost and has_spot and unit_spread_raw < 0:
		var loss_per_unit: String = _session.format_money_raw(abs(unit_spread_raw), dec)
		diag_msg = "市價低於完全成本（每件虧 %s 兩），宜轉運外埠或降檔減虧" % loss_per_unit
		diag_tone = "loss"
	elif missing_w > 0:
		diag_msg = "缺員 %d 名（在職 %d　目標 %d 人）：須營建民居並供應必需品以吸引人口" % [missing_w, act_w, eff_w]
		diag_tone = "warn"
	else:
		diag_msg = "現價高於完全成本，產銷毛利為正"
		diag_tone = "ok"

	var cap_pct: int = int(grp.get("capacity_pct", 0 if is_moth else 100))
	var grp_cnt: int = int(grp.get("workshop_count", 1))
	var out_qty_int_disp: String = _clean_unit_text(String(ws_row.get("out_qty_text", "每日 0 件")))
	if not is_moth and not BigFrac.is_zero(out_qty_bf):
		var out_txt: String = _session.format_frac_decimal(out_qty_bf, 1)
		if out_txt.ends_with(".0"):
			out_txt = out_txt.substr(0, out_txt.length() - 2)
		out_qty_int_disp = "每日 +%s 件" % out_txt

	return {
		"has_unit_cost": has_unit_cost,
		"is_mothballed": is_moth,
		"unit_mat_txt": unit_mat_txt,
		"unit_wage_txt": unit_wage_txt,
		"unit_lr_txt": unit_lr_txt,
		"unit_tot_txt": unit_tot_txt,
		"has_spot": has_spot,
		"spot_raw": spot_raw,
		"spot_txt": "每件 %s 兩" % _session.format_frac_decimal(spot_bf, dec) if has_spot else "暫無市價",
		"unit_spread_raw": unit_spread_raw,
		"unit_spread_txt": ("每件 %s 兩" % _session.format_signed_money_raw(unit_spread_raw, dec)) if (has_unit_cost and has_spot) else "—",
		"rev_raw": rev_raw,
		"tot_raw": tot_raw,
		"margin_raw": margin_raw,
		"mat_raw": mat_raw,
		"wage_raw": wage_raw,
		"lr_raw": lr_raw,
		"act_w": act_w,
		"eff_w": eff_w,
		"max_w": max_w,
		"missing_w": missing_w,
		"out_qty_disp": out_qty_int_disp,
		"diag_msg": _clean_unit_text(diag_msg),
		"diag_tone": diag_tone,
		"cap_pct": cap_pct,
		"grp_cnt": grp_cnt,
		"supply_days_text": _clean_unit_text(String(grp.get("supply_days_text", "無須備料"))),
		"is_short_grp": is_short_grp,
	}


func _render_single_building_tab() -> void:
	var d: Dictionary = _last_data
	var rows: Array = d.get("workshops", []) as Array
	var cnt: int = rows.size()
	if cnt == 0:
		_empty_container.visible = true
		_single_scroll.visible = false
		_render_empty_state()
		return

	_empty_container.visible = false
	_single_scroll.visible = true

	# 解析目前選定棟別索引
	var matched_idx: int = -1
	if not _selected_ws_id.is_empty():
		for i in range(cnt):
			if String((rows[i] as Dictionary).get("workshop_id", "")) == _selected_ws_id:
				matched_idx = i
				break
	if matched_idx >= 0:
		_selected_ws_idx = matched_idx
	else:
		_selected_ws_idx = clampi(_selected_ws_idx, 0, cnt - 1)
		_selected_ws_id = String((rows[_selected_ws_idx] as Dictionary).get("workshop_id", ""))

	# 更新切換下拉選單（M7-3 安全同步，禁止展開時 .clear()）
	var entries: Array = []
	for i in range(cnt):
		var wr: Dictionary = rows[i]
		var wid_i: String = String(wr.get("workshop_id", ""))
		entries.append({
			"meta": wid_i,
			"label": "第 %d 棟　%s工坊（%s）" % [i + 1, String(wr.get("output_good_name_zh", "")), String(wr.get("tier_label", "初階"))],
			"disabled": false,
		})
	ThemeBuilder.sync_option_button_items(_opt_single_ws, entries, _selected_ws_id, "暫無工坊")
	_btn_ws_prev.disabled = (cnt <= 1)
	_btn_ws_next.disabled = (cnt <= 1)
	UIMotion.sync_button_state(_btn_ws_prev)
	UIMotion.sync_button_state(_btn_ws_next)
	_single_index_lbl.text = "第 %d 棟　共 %d 棟" % [_selected_ws_idx + 1, cnt]

	var ws: Dictionary = rows[_selected_ws_idx]
	var gid: String = String(ws.get("output_good_id", ""))
	var diag: Dictionary = _compute_single_diagnostics(ws)
	var dec: int = GameSession.HUD_SILVER_DECIMALS
	var is_moth: bool = bool(diag["is_mothballed"])
	var wcls_zh: String = _ws_class_label_zh(int(ws.get("worker_class", 0)), String(ws.get("worker_class_name_zh", "貧民")))

	_single_cur_good_id = gid
	_single_cur_moth = is_moth

	_single_ico.texture = _assets.get_good_texture(gid)
	_single_title_lbl.text = "%s工坊（%s）" % [String(ws.get("output_good_name_zh", gid)), String(ws.get("tier_label", "初階"))]
	_single_sub_lbl.text = "所需匠人：%s　狀態：%s" % [wcls_zh, _clean_unit_text(String(ws.get("status_text", "運轉中")))]
	var seal_txt: String = "封存" if is_moth else ("待料" if bool(diag["is_short_grp"]) else ("滿產" if int(diag["cap_pct"]) >= 100 and int(diag["missing_w"]) == 0 else "開工"))
	_single_seal.set_seal_text(seal_txt)

	# 單位成本與售價對照
	if bool(diag["has_unit_cost"]):
		_single_unit_formula_lbl.text = "原料 %s ＋ 工資 %s ＋ 地租 %s（每件 %s 兩）" % [
			String(diag["unit_mat_txt"]),
			String(diag["unit_wage_txt"]),
			String(diag["unit_lr_txt"]),
			String(diag["unit_tot_txt"]),
		]
		_single_unit_full_lbl.text = "每件 %s 兩" % String(diag["unit_tot_txt"])
		_single_unit_note_lbl.text = "含原料、工資與固定地租攤提"
	else:
		_single_unit_formula_lbl.text = "停產無產出（定額地租每日照繳 %s 兩）" % _session.format_money_raw(int(diag["lr_raw"]), dec)
		_single_unit_full_lbl.text = _clean_unit_text(String(ws.get("unit_cost_text", "停產無產出")))
		_single_unit_note_lbl.text = "復工並有匠人到職後核算單件成本"

	_single_spot_price_lbl.text = String(diag["spot_txt"])
	var sp_raw: int = int(diag["unit_spread_raw"])
	_single_unit_spread_lbl.text = String(diag["unit_spread_txt"])
	_single_unit_spread_lbl.add_theme_color_override(
		"font_color",
		INK_PROFIT if (bool(diag["has_unit_cost"]) and sp_raw > 0) else (INK_LOSS if (bool(diag["has_unit_cost"]) and sp_raw < 0) else INK_DARK)
	)

	# 每日預計損益
	var out_col: Color = INK_SUB if is_moth else INK_PROFIT
	_single_out_qty_lbl.text = String(diag["out_qty_disp"])
	_single_out_qty_lbl.add_theme_color_override("font_color", out_col)
	_single_rev_lbl.text = "%s 兩" % _session.format_money_raw(int(diag["rev_raw"]), dec)
	_single_rev_lbl.add_theme_color_override("font_color", INK_DARK)
	_single_cost_lbl.text = "%s 兩" % _session.format_money_raw(int(diag["tot_raw"]), dec)
	_single_cost_lbl.tooltip_text = "原料 %s 兩　工資 %s 兩　地租 %s 兩" % [
		_session.format_money_raw(int(diag["mat_raw"]), dec),
		_session.format_money_raw(int(diag["wage_raw"]), dec),
		_session.format_money_raw(int(diag["lr_raw"]), dec),
	]
	var net_raw: int = int(diag["margin_raw"])
	_single_net_lbl.text = "每日 %s 兩" % _session.format_signed_money_raw(net_raw, dec)
	_single_net_lbl.add_theme_color_override("font_color", INK_PROFIT if net_raw > 0 else (INK_LOSS if net_raw < 0 else INK_DARK))

	_single_diag_lbl.text = String(diag["diag_msg"])
	var dtone: String = String(diag["diag_tone"])
	_single_diag_lbl.add_theme_color_override("font_color", INK_LOSS if dtone == "loss" else (INK_PROFIT if dtone == "ok" else (INK_BRONZE if dtone == "warn" else INK_SUB)))
	_single_diag_card.add_theme_stylebox_override("panel", _make_empty_box(0, 2))

	# 人力與產能檔位
	var act_w: int = int(diag["act_w"])
	var max_w: int = maxi(1, int(diag["max_w"]))
	var eff_w: int = int(diag["eff_w"])
	_single_worker_lbl.text = "在職 %d　滿編 %d 人（%s　目標 %d 人）" % [act_w, max_w, wcls_zh, eff_w]
	var w_pct: int = clampi(int(round(float(act_w) * 100.0 / float(max_w))), 0, 100)
	_single_worker_bar.set_value(w_pct, "%d%%" % w_pct, "在職 %d 名　滿編 %d 名%s匠人" % [act_w, max_w, wcls_zh])

	var cap_pct: int = int(diag["cap_pct"])
	_single_cur_cap_pct = cap_pct
	var is_ov: bool = bool(d.get("is_override_mode", false))
	if _single_cap_value_lbl != null:
		var cheng_txt: String = "已封存" if is_moth else String(CAP_TIER_CHENG_ZH.get(cap_pct, "十成"))
		_single_cap_value_lbl.text = cheng_txt
		_single_cap_value_lbl.add_theme_color_override("font_color", INK_SUB if is_moth else INK_DARK)
	if _single_cap_minus_btn != null:
		_single_cap_minus_btn.disabled = is_ov or is_moth or cap_pct <= ACTIVE_CAP_STEPS[0]
		UIMotion.sync_button_state(_single_cap_minus_btn)
	if _single_cap_plus_btn != null:
		_single_cap_plus_btn.disabled = is_ov or is_moth or cap_pct >= ACTIVE_CAP_STEPS[ACTIVE_CAP_STEPS.size() - 1]
		UIMotion.sync_button_state(_single_cap_plus_btn)

	if _single_moth_last != is_moth:
		_single_moth_last = is_moth
		_single_moth_btn.text = "啟用復工" if is_moth else "封存停工"
		if is_moth:
			_tb.style_compact_primary_button(_single_moth_btn, [12, 4])
		else:
			_tb.style_compact_danger_button(_single_moth_btn, [12, 4])
	_single_moth_btn.disabled = is_ov
	UIMotion.sync_button_state(_single_moth_btn)

	var grp_cnt: int = int(diag["grp_cnt"])
	_single_group_hint_lbl.text = (
		"本城共有 %s工坊（%d），調整檔位同步套用至同業群組" % [String(ws.get("output_good_name_zh", "")), grp_cnt]
		if grp_cnt > 1 else
		"本城目前僅有此座%s工坊，調整檔位立即生效" % String(ws.get("output_good_name_zh", ""))
	)

	# 原料與快捷列
	_single_mat_lbl.text = "每日原料：%s" % _clean_unit_text(String(ws.get("input_summary", "無（基礎採集）")))
	_single_supply_lbl.text = "商棧原料儲備：%s" % String(diag["supply_days_text"])
	_single_supply_lbl.add_theme_color_override("font_color", INK_LOSS if bool(diag["is_short_grp"]) else INK_SUB)

	var can_show_rebuild: bool = _is_player_owned_completed_workshop(_selected_ws_id)
	if _single_btn_rebuild != null:
		_single_btn_rebuild.visible = can_show_rebuild
	if not can_show_rebuild:
		_collapse_single_rebuild_drawer()
	elif _single_rebuild_expanded and _single_rebuild_for_ws_id == _selected_ws_id:
		_single_rebuild_target_good_id = _render_rebuild_drawer_state(_single_rebuild_ui, _selected_ws_id, _single_rebuild_target_good_id)
	else:
		_collapse_single_rebuild_drawer()


func _render_buildable_workshops() -> void:
	var opts: Array = _last_data.get("buildable_workshops", []) as Array
	var new_keys: Array = []
	for o_v in opts:
		new_keys.append(String((o_v as Dictionary)["output_good_id"]))

	if new_keys.is_empty():
		if not _buildable_keys.is_empty() or _buildable_vbox.get_child_count() == 0:
			_clear_children(_buildable_vbox)
			_build_buttons.clear()
			_buildable_cards.clear()
			_buildable_keys = []
			var none_l := Label.new()
			none_l.text = "本港尚無標註特產可供建廠"
			none_l.add_theme_font_size_override("font_size", 13)
			none_l.add_theme_color_override("font_color", INK_SUB)
			_buildable_vbox.add_child(none_l)
		return

	if new_keys != _buildable_keys or _buildable_cards.is_empty():
		_clear_children(_buildable_vbox)
		_build_buttons.clear()
		_buildable_cards.clear()
		_buildable_keys = new_keys.duplicate()
		for i in range(opts.size()):
			if i > 0:
				var b_sep := HSeparator.new()
				b_sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
				b_sep.add_to_group("ui_decorative")
				var b_sl := StyleBoxLine.new()
				b_sl.color = Color(0.36, 0.29, 0.22, 0.18)
				b_sl.thickness = 1
				b_sep.add_theme_stylebox_override("separator", b_sl)
				_buildable_vbox.add_child(b_sep)
			var o: Dictionary = opts[i]
			var gid: String = String(o["output_good_id"])

			var card_vb := VBoxContainer.new()
			card_vb.name = "BuildableWorkshopCard_%s" % gid
			card_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card_vb.add_theme_constant_override("separation", 0)
			_buildable_vbox.add_child(card_vb)

			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 8)
			card_vb.add_child(hb)

			var ico := TextureRect.new()
			ico.texture = _assets.get_good_texture(gid)
			ico.custom_minimum_size = Vector2(28.0, 28.0)
			ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			ico.add_to_group("ui_decorative")
			hb.add_child(ico)

			var vb := VBoxContainer.new()
			vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			vb.add_theme_constant_override("separation", 1)
			hb.add_child(vb)

			var r1 := Label.new()
			r1.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			r1.add_theme_font_override("font", _tb.bold_font())
			r1.add_theme_font_size_override("font_size", 13)
			r1.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(r1)
			vb.add_child(r1)

			var w_btn_hb := HBoxContainer.new()
			w_btn_hb.add_theme_constant_override("separation", 6)
			w_btn_hb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hb.add_child(w_btn_hb)

			var btn := Button.new()
			btn.name = "BtnBuildWorkshop_%s" % gid
			btn.text = "立項建廠"
			btn.custom_minimum_size = Vector2(86.0, 28.0)
			btn.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_primary_button(btn, [8, 2])
			UIMotion.attach_button_feedback(btn, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
			var cap_gid: String = gid
			btn.pressed.connect(func() -> void: request_build_workshop(cap_gid))
			w_btn_hb.add_child(btn)

			var btn_grid_w := Button.new()
			btn_grid_w.name = "BtnBuildWorkshopOnGrid_%s" % gid
			btn_grid_w.text = "選址"
			btn_grid_w.tooltip_text = "返回城內景並手持此特產工坊親自選址"
			btn_grid_w.custom_minimum_size = Vector2(58.0, 28.0)
			btn_grid_w.add_theme_font_size_override("font_size", 14)
			_tb.style_secondary_button(btn_grid_w, [8, 2], "full")
			UIMotion.attach_button_feedback(btn_grid_w, UIMotion.MODULATE_NORMAL, Color(0.92, 0.89, 0.84, 0.90))
			btn_grid_w.pressed.connect(func() -> void: city_build_requested.emit(_city_id, "workshop", cap_gid))
			w_btn_hb.add_child(btn_grid_w)

			var prof_row := HBoxContainer.new()
			prof_row.name = "WorkshopProfitPreviewRow_%s" % gid
			prof_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			prof_row.add_theme_constant_override("separation", 12)
			card_vb.add_child(prof_row)

			# 欄一：投入與建材（不足標紅，寬比加大防多行折疊）
			var mat_vb := VBoxContainer.new()
			mat_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			mat_vb.size_flags_stretch_ratio = 2.05
			mat_vb.add_theme_constant_override("separation", 0)
			prof_row.add_child(mat_vb)
			var mat_cap := Label.new()
			mat_cap.text = "投入與建材"
			mat_cap.add_theme_font_size_override("font_size", 12)
			mat_cap.add_theme_color_override("font_color", INK_BRONZE)
			mat_vb.add_child(mat_cap)
			var r2 := Label.new()
			r2.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			r2.add_theme_font_size_override("font_size", 12)
			r2.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(r2)
			mat_vb.add_child(r2)

			# 欄二：預估日產毛利（本地＋跨港）
			var lp_vb := VBoxContainer.new()
			lp_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lp_vb.size_flags_stretch_ratio = 1.15
			lp_vb.add_theme_constant_override("separation", 0)
			prof_row.add_child(lp_vb)
			var lp_cap := Label.new()
			lp_cap.text = "預估日產毛利"
			lp_cap.add_theme_font_size_override("font_size", 12)
			lp_cap.add_theme_color_override("font_color", INK_BRONZE)
			lp_vb.add_child(lp_cap)
			var lp_val := Label.new()
			lp_val.name = "LocalProfitVal_%s" % gid
			lp_val.text = "暫無估價"
			lp_val.add_theme_font_size_override("font_size", 13)
			lp_val.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_bold_numeric_font(lp_val)
			lp_vb.add_child(lp_val)
			var cp_val := Label.new()
			cp_val.name = "CrossPortProfitVal_%s" % gid
			cp_val.text = "暫無跨港估價"
			cp_val.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			cp_val.tooltip_text = "取得外港報價或市舶舊錄後，自動試算跨港銷地與自供參考日毛利"
			cp_val.add_theme_font_size_override("font_size", 12)
			cp_val.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(cp_val)
			lp_vb.add_child(cp_val)

			# 欄三：人力與地租
			var rent_vb := VBoxContainer.new()
			rent_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			rent_vb.size_flags_stretch_ratio = 0.72
			rent_vb.add_theme_constant_override("separation", 0)
			prof_row.add_child(rent_vb)
			var rent_cap := Label.new()
			rent_cap.text = "人力與地租"
			rent_cap.add_theme_font_size_override("font_size", 12)
			rent_cap.add_theme_color_override("font_color", INK_BRONZE)
			rent_vb.add_child(rent_cap)
			var rent_val := Label.new()
			rent_val.name = "WorkshopLaborRentVal_%s" % gid
			rent_val.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			rent_val.add_theme_font_size_override("font_size", 12)
			rent_val.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_numeric_font(rent_val)
			rent_vb.add_child(rent_val)

			var be_row := HBoxContainer.new()
			be_row.name = "WorkshopBreakevenRow_%s" % gid
			be_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			be_row.add_theme_constant_override("separation", 12)
			card_vb.add_child(be_row)

			var be_lbl := Label.new()
			be_lbl.name = "BreakevenCompareVal_%s" % gid
			be_lbl.text = "保本單價 每件 0.00 兩"
			be_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			be_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			be_lbl.add_theme_font_size_override("font_size", 13)
			be_lbl.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(be_lbl)
			be_row.add_child(be_lbl)

			var be_alert_lbl := Label.new()
			be_alert_lbl.name = "BreakevenAlertLbl_%s" % gid
			be_alert_lbl.visible = false
			be_alert_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			be_alert_lbl.add_theme_font_override("font", _tb.bold_font())
			be_alert_lbl.add_theme_font_size_override("font_size", 12)
			be_alert_lbl.add_theme_color_override("font_color", INK_LOSS)
			be_row.add_child(be_alert_lbl)

			var labor_note_lbl := Label.new()
			labor_note_lbl.name = "WorkshopLaborShortageHint_%s" % gid
			labor_note_lbl.visible = false
			labor_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			labor_note_lbl.add_theme_font_size_override("font_size", 12)
			labor_note_lbl.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_numeric_font(labor_note_lbl)
			card_vb.add_child(labor_note_lbl)

			_build_buttons[gid] = btn
			_buildable_cards[gid] = {
				"r1": r1,
				"r2": r2,
				"rent_val": rent_val,
				"lp_val": lp_val,
				"cp_val": cp_val,
				"be_lbl": be_lbl,
				"be_alert_lbl": be_alert_lbl,
				"labor_note_lbl": labor_note_lbl,
				"btn": btn,
				"grid_btn": btn_grid_w,
			}

	var first_block_reason: String = ""
	var dec: int = GameSession.HUD_SILVER_DECIMALS
	var is_port_live: bool = _session != null and _session.has_live_port_access(_city_id)
	var raw_opts_by_good: Dictionary = {}
	if is_port_live and _session.world() != null:
		var raw_list_r: Dictionary = _session.world().list_player_buildable_workshops(_session.player_account_ref(), _city_id)
		if bool(raw_list_r.get("ok", false)):
			for ro_v in (raw_list_r.get("options", []) as Array):
				var ro: Dictionary = ro_v
				raw_opts_by_good[String(ro.get("output_good_id", ""))] = ro
	for o_v2 in opts:
		var o2: Dictionary = o_v2
		var gid2: String = String(o2["output_good_id"])
		var can_b: bool = bool(o2.get("can_build", false))
		var reason_s: String = _clean_unit_text(String(o2.get("reason", "")))
		if not can_b and first_block_reason.is_empty():
			first_block_reason = reason_s
		var rec: Dictionary = _buildable_cards[gid2]
		var wcls_zh: String = _ws_class_label_zh(int(o2.get("worker_class", 0)), String(o2.get("worker_class_name_zh", "貧民")))
		var out_str_clean: String = _clean_unit_text(String(o2["full_output_text"]))
		if out_str_clean.begins_with("每日 "):
			out_str_clean = out_str_clean.substr(3)
		if out_str_clean.begins_with("日產 "):
			out_str_clean = out_str_clean.substr(3)
		(rec["r1"] as Label).text = "%s工坊（%s）　日產 %s　規費 %s　工期 %d 天" % [
			String(o2["output_good_name_zh"]),
			String(o2["tier_label"]),
			out_str_clean,
			_clean_unit_text(String(o2["cash_cost_text"])),
			int(o2["build_days"]),
		]
		var r2_lbl: Label = rec["r2"] as Label
		var mat_txt_clean: String = _clean_unit_text(String(o2["materials_summary_text"]))
		var mat_short: bool = ("不足" in reason_s) or ("建材" in reason_s) or ("缺" in reason_s)
		r2_lbl.text = "原料 %s\n建材 %s" % [
			_clean_unit_text(String(o2["inputs_summary_text"])),
			mat_txt_clean,
		]
		r2_lbl.add_theme_color_override("font_color", INK_LOSS if mat_short else INK_SUB)
		if rec.has("rent_val"):
			(rec["rent_val"] as Label).text = "%s %d 人\n地租 %s" % [
				wcls_zh,
				int(o2["max_workers"]),
				_clean_unit_text(String(o2["daily_land_rent_text"])),
			]

		var be_info: Dictionary = _compute_buildable_breakeven(_city_id, gid2, o2, raw_opts_by_good.get(gid2, {}) as Dictionary)
		var be_lbl2: Label = rec["be_lbl"] as Label
		var be_alert2: Label = rec["be_alert_lbl"] as Label
		if not bool(be_info.get("revealed", false)):
			be_lbl2.text = "暫缺本港市價，暫不試算保本單價"
			be_lbl2.add_theme_color_override("font_color", INK_SUB)
			be_alert2.visible = false
		elif bool(be_info.get("ok", false)):
			be_lbl2.text = String(be_info["compare_text"])
			be_lbl2.add_theme_color_override("font_color", INK_LOSS if bool(be_info.get("below_breakeven", false)) else INK_DARK)
			var alert_s: String = String(be_info.get("alert_text", ""))
			be_alert2.visible = not alert_s.is_empty()
			be_alert2.text = alert_s
			be_alert2.add_theme_color_override("font_color", INK_LOSS)
		else:
			be_lbl2.text = "暫無保本單價試算"
			be_lbl2.add_theme_color_override("font_color", INK_SUB)
			be_alert2.visible = false

		var prof_d: Dictionary = {}
		if is_port_live and _session != null and _session.has_method("estimate_workshop_build_profitability"):
			var pd_v: Variant = _session.call("estimate_workshop_build_profitability", _city_id, gid2)
			if pd_v is Dictionary:
				prof_d = pd_v as Dictionary

		var lp_lbl: Label = rec["lp_val"] as Label
		var local_txt: String = String(o2.get("local_est_profit_str", "")).strip_edges() if is_port_live else ""
		var local_raw: int = 0
		var has_local: bool = false
		if not local_txt.is_empty():
			has_local = true
			local_raw = int(o2.get("local_est_profit_raw", -1 if local_txt.begins_with("-") else 1))
			if not ("兩" in local_txt):
				local_txt = "每日 %s 兩" % local_txt
		elif bool(prof_d.get("ok", false)):
			has_local = true
			local_raw = int(prof_d.get("daily_net_raw", 0))
			var lp_s: String = String(prof_d.get("daily_gross_text", prof_d.get("daily_net_text", "0.00"))).strip_edges()
			local_txt = lp_s if ("兩" in lp_s) else ("每日 %s 兩" % lp_s)
		if has_local:
			lp_lbl.text = _clean_unit_text(local_txt)
			lp_lbl.add_theme_color_override("font_color", INK_PROFIT if local_raw > 0 else (INK_LOSS if local_raw < 0 else INK_DARK))
		else:
			lp_lbl.text = "暫無估價"
			lp_lbl.add_theme_color_override("font_color", INK_SUB)

		var cross_d: Dictionary = {}
		if _session != null and _session.has_method("get_workshop_cross_port_preview"):
			var cd_v: Variant = _session.call("get_workshop_cross_port_preview", _city_id, gid2)
			if cd_v is Dictionary:
				cross_d = cd_v as Dictionary
		var cp_lbl: Label = rec["cp_val"] as Label
		var cp_str: String = String(cross_d.get("cross_port_est_profit_str", o2.get("cross_port_est_profit_str", o2.get("cross_port_self_supply_profit_str", "")))).strip_edges()
		var cp_port: String = String(cross_d.get("best_export_port_name", cross_d.get("target_port_name_zh", o2.get("best_export_port_name", o2.get("cross_port_target_name_zh", ""))))).strip_edges()
		var cp_raw_present: bool = cross_d.has("daily_profit_raw") or cross_d.has("cross_port_daily_profit_raw") or o2.has("cross_port_daily_profit_raw")
		var cp_raw: int = int(cross_d.get("daily_profit_raw", cross_d.get("cross_port_daily_profit_raw", o2.get("cross_port_daily_profit_raw", 0))))
		if cp_str.is_empty() and cp_raw_present and _session != null:
			cp_str = "每日 %s 兩" % _session.format_signed_money_raw(cp_raw, dec)
		if not cp_str.is_empty():
			if not ("兩" in cp_str):
				cp_str = "每日 %s 兩" % cp_str
			cp_str = _clean_unit_text(cp_str)
			var disp_cp: String = ("%s（銷往%s）" % [cp_str, cp_port]) if (not cp_port.is_empty() and not (cp_port in cp_str)) else cp_str
			cp_lbl.text = disp_cp
			var is_neg_cp: bool = (cp_raw < 0) or cp_str.begins_with("-")
			var is_pos_cp: bool = (cp_raw > 0) or cp_str.begins_with("+")
			cp_lbl.add_theme_color_override("font_color", INK_PROFIT if is_pos_cp else (INK_LOSS if is_neg_cp else INK_DARK))
		else:
			var cp_fb: String = _clean_unit_text(String(cross_d.get("reason_zh", "")))
			cp_lbl.text = cp_fb if not cp_fb.is_empty() else "暫無跨港估價"
			cp_lbl.add_theme_color_override("font_color", INK_SUB)

		var labor_short: bool = bool(o2.get("labor_shortage", false))
		if not labor_short and o2.has("has_enough_workers"):
			labor_short = not bool(o2.get("has_enough_workers", true))
		if not labor_short and bool(prof_d.get("ok", false)) and prof_d.has("has_enough_workers"):
			labor_short = not bool(prof_d.get("has_enough_workers", true))
		var labor_lbl: Label = rec["labor_note_lbl"] as Label
		labor_lbl.visible = labor_short
		if labor_short:
			if prof_d.has("required_workers") and prof_d.has("idle_workers"):
				labor_lbl.text = "無充足閒置人力（需 %d 人，閒置 %d 人）：須營建民居並供應必需品以吸引人口" % [
					int(prof_d.get("required_workers", int(o2["max_workers"]))),
					int(prof_d.get("idle_workers", 0)),
				]
			else:
				labor_lbl.text = "無閒置人力：須營建民居並供應必需品以吸引人口"

		var btn2: Button = rec["btn"]
		btn2.disabled = not can_b
		btn2.tooltip_text = reason_s if not can_b else "立項興建本特產工坊"
		UIMotion.sync_button_state(btn2)
		var gbtn2: Button = rec.get("grid_btn", null) as Button
		if gbtn2 != null:
			gbtn2.disabled = not can_b
			gbtn2.tooltip_text = reason_s if not can_b else "切換至城內景並於空地選址興建本特產工坊"
			UIMotion.sync_button_state(gbtn2)

	if not first_block_reason.is_empty():
		_set_status(first_block_reason, false)


func _render_construction_sites() -> void:
	var d: Dictionary = _last_data
	var docked: Array = d.get("docked_fleets", []) as Array
	var active_fl: Dictionary = {}
	if docked.is_empty():
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, [], "", "無可調用船隻")
		_selected_fleet_id = ""
		_fleet_hint_lbl.visible = false
	else:
		var fleet_entries: Array = []
		for fl_v in docked:
			var fl_d: Dictionary = fl_v
			var fid: String = String(fl_d["fleet_id"])
			fleet_entries.append({"meta": fid, "label": _clean_unit_text(String(fl_d["display_name"])), "disabled": false})
			if fid == _selected_fleet_id:
				active_fl = fl_d
		if active_fl.is_empty():
			active_fl = docked[0]
			_selected_fleet_id = String(active_fl["fleet_id"])
		ThemeBuilder.sync_option_button_items(_opt_supply_fleet, fleet_entries, _selected_fleet_id, "無可調用船隻")
		if bool(active_fl.get("is_repairing", false)):
			_fleet_hint_lbl.visible = true
			_fleet_hint_lbl.text = "%s 正在船塢維修中（剩 %d 小時），暫不可投料" % [
				String(active_fl["display_name"]),
				int(active_fl.get("repair_rem_hours", 0)),
			]
			_fleet_hint_lbl.add_theme_color_override("font_color", INK_LOSS)
		else:
			_fleet_hint_lbl.visible = false

	var sites: Array = d.get("construction_sites", []) as Array
	var new_site_keys: Array = []
	for s_v in sites:
		var sd: Dictionary = s_v
		new_site_keys.append("%s:%d" % [String(sd["project_id"]), (sd.get("materials", []) as Array).size()])

	if new_site_keys.is_empty():
		if _sites_section != null:
			_sites_section.visible = false
		if _sites_div != null:
			_sites_div.visible = false
		if not _sites_keys.is_empty():
			_clear_children(_sites_vbox)
			_supply_wh_buttons.clear()
			_supply_fleet_buttons.clear()
			_site_cards.clear()
			_sites_keys = []
		return
	if _sites_section != null:
		_sites_section.visible = true
	if _sites_div != null:
		_sites_div.visible = true

	if new_site_keys != _sites_keys or _site_cards.is_empty():
		_clear_children(_sites_vbox)
		_supply_wh_buttons.clear()
		_supply_fleet_buttons.clear()
		_site_cards.clear()
		_sites_keys = new_site_keys.duplicate()
		for si in range(sites.size()):
			if si > 0:
				var s_sep := UIInkDivider.new()
				s_sep.setup(_assets, 8, 2)
				_sites_vbox.add_child(s_sep)
			var s: Dictionary = sites[si]
			var sid: String = String(s["project_id"])
			var is_gathering: bool = String(s["status"]) == "gathering_materials"

			var cvb := VBoxContainer.new()
			cvb.name = "WorkshopSiteCard_%s" % sid
			cvb.add_theme_constant_override("separation", 4)
			_sites_vbox.add_child(cvb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(top_hb)

			var seal := UISealBadge.new()
			seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			seal.setup(_assets, _tb, "待料" if is_gathering else "開工", 28)
			top_hb.add_child(seal)

			var ttl := Label.new()
			ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl.clip_text = true
			ttl.add_theme_font_override("font", _tb.bold_font())
			ttl.add_theme_font_size_override("font_size", 14)
			ttl.add_theme_color_override("font_color", INK_DARK)
			top_hb.add_child(ttl)

			var st_lbl := Label.new()
			st_lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_bold_numeric_font(st_lbl)
			top_hb.add_child(st_lbl)

			var mat_rows: Array = []
			for mr_v in (s.get("materials", []) as Array):
				var mr_init: Dictionary = mr_v
				var m_hb := HBoxContainer.new()
				m_hb.add_theme_constant_override("separation", 6)
				cvb.add_child(m_hb)

				var mico := TextureRect.new()
				mico.texture = _assets.get_good_texture(String(mr_init.get("good_id", "")))
				mico.custom_minimum_size = Vector2(20.0, 20.0)
				mico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				mico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				mico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				mico.add_to_group("ui_decorative")
				m_hb.add_child(mico)

				var mn := Label.new()
				mn.custom_minimum_size = Vector2(54.0, 0.0)
				mn.add_theme_font_size_override("font_size", 12)
				mn.add_theme_color_override("font_color", INK_DARK)
				m_hb.add_child(mn)

				var mp := Label.new()
				mp.custom_minimum_size = Vector2(68.0, 0.0)
				mp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mp.add_theme_font_size_override("font_size", 12)
				mp.add_theme_color_override("font_color", INK_DARK)
				_tb.apply_bold_numeric_font(mp)
				m_hb.add_child(mp)

				var mwh := Label.new()
				mwh.custom_minimum_size = Vector2(64.0, 0.0)
				mwh.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mwh.add_theme_font_size_override("font_size", 12)
				mwh.add_theme_color_override("font_color", INK_SUB)
				_tb.apply_numeric_font(mwh)
				m_hb.add_child(mwh)

				var mbo := Label.new()
				mbo.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				mbo.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				mbo.clip_text = true
				mbo.add_theme_font_size_override("font_size", 12)
				mbo.add_theme_color_override("font_color", INK_BRONZE)
				_tb.apply_numeric_font(mbo)
				m_hb.add_child(mbo)
				mat_rows.append({"mico": mico, "mn": mn, "mp": mp, "mwh": mwh, "mbo": mbo})

			var act_hb := HBoxContainer.new()
			act_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(act_hb)

			var b_wh := Button.new()
			b_wh.name = "BtnSupplyWsWh_%s" % sid
			b_wh.text = "商棧投料"
			b_wh.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_wh.custom_minimum_size = Vector2(0.0, 32.0)
			_tb.style_compact_primary_button(b_wh, [8, 3])
			UIMotion.attach_button_feedback(b_wh)
			var cap_sid_w: String = sid
			b_wh.pressed.connect(func() -> void: execute_supply_site(cap_sid_w, false))
			act_hb.add_child(b_wh)

			var b_fl := Button.new()
			b_fl.name = "BtnSupplyWsFleet_%s" % sid
			b_fl.text = "船艙投料"
			b_fl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_fl.custom_minimum_size = Vector2(0.0, 32.0)
			_tb.style_compact_secondary_button(b_fl, [8, 3])
			UIMotion.attach_button_feedback(b_fl)
			var cap_sid_f: String = sid
			b_fl.pressed.connect(func() -> void: execute_supply_site(cap_sid_f, true))
			act_hb.add_child(b_fl)

			_site_cards[sid] = {
				"card": cvb,
				"seal": seal,
				"ttl": ttl,
				"st_lbl": st_lbl,
				"mat_rows": mat_rows,
				"act_hb": act_hb,
				"b_wh": b_wh,
				"b_fl": b_fl,
				"last_gathering": is_gathering,
			}

	for s_v2 in sites:
		var s2: Dictionary = s_v2
		var sid2: String = String(s2["project_id"])
		var is_gathering2: bool = String(s2["status"]) == "gathering_materials"
		var sc: Dictionary = _site_cards[sid2]
		if bool(sc["last_gathering"]) != is_gathering2:
			(sc["seal"] as UISealBadge).set_seal_text("待料" if is_gathering2 else "開工")
			sc["last_gathering"] = is_gathering2
		(sc["ttl"] as Label).text = _clean_unit_text("%s　%s" % [String(s2["title_zh"]), String(s2["subtitle_zh"])])
		var st_lbl2: Label = sc["st_lbl"]
		st_lbl2.text = _clean_unit_text(String(s2["status_label"]))
		st_lbl2.add_theme_color_override("font_color", INK_LOSS if is_gathering2 else INK_PROFIT)
		var mats2: Array = s2.get("materials", []) as Array
		var m_rows2: Array = sc["mat_rows"]
		for mi in range(mini(mats2.size(), m_rows2.size())):
			var mr2: Dictionary = mats2[mi]
			var mrow: Dictionary = m_rows2[mi]
			(mrow["mico"] as TextureRect).texture = _assets.get_good_texture(String(mr2.get("good_id", "")))
			(mrow["mn"] as Label).text = String(mr2["name_zh"])
			var mp_l: Label = mrow["mp"]
			mp_l.text = _clean_unit_text(String(mr2["progress_text"]))
			mp_l.add_theme_color_override("font_color", INK_LOSS if int(mr2.get("shortfall_raw", 0)) > 0 else INK_PROFIT)
			(mrow["mwh"] as Label).text = "棧 %s" % _clean_unit_text(String(mr2["warehouse_stock_text"]))
			(mrow["mbo"] as Label).text = _clean_unit_text(String(mr2["buy_order_status_text"]))
		var act_hb2: HBoxContainer = sc["act_hb"]
		act_hb2.visible = is_gathering2
		var b_wh2: Button = sc["b_wh"]
		var b_fl2: Button = sc["b_fl"]
		if is_gathering2:
			b_wh2.disabled = not bool(s2.get("can_supply_from_warehouse", false))
			b_wh2.tooltip_text = "自商棧免稅投料" if not b_wh2.disabled else "商棧暫無所需建材"
			var fl_map2: Dictionary = s2.get("fleet_supply_map", {}) as Dictionary
			b_fl2.disabled = _selected_fleet_id.is_empty() or not bool(fl_map2.get(_selected_fleet_id, false))
			b_fl2.tooltip_text = "自船艙免稅投料" if not b_fl2.disabled else "選定船隊暫無所需建材"
			UIMotion.sync_button_state(b_wh2)
			UIMotion.sync_button_state(b_fl2)
			_supply_wh_buttons[sid2] = b_wh2
			_supply_fleet_buttons[sid2] = b_fl2
		else:
			_supply_wh_buttons.erase(sid2)
			_supply_fleet_buttons.erase(sid2)


func _render_empty_state() -> void:
	var d: Dictionary = _last_data
	var city_zh: String = String(d.get("name_zh", _city_id))
	_empty_plaque_lbl.text = "%s尚無本號已落成工坊，可於「同業群組」建廠或併購" % city_zh

	# 將三階工坊定額地租參考完整收入 Tooltip，畫面上保持留白純淨
	var lines: PackedStringArray = PackedStringArray()
	lines.append("三階工坊定額地租參考（封存停工亦照繳）：")
	var std_w: int = int(d.get("standard_max_workers", 30))
	for tr_v in (d.get("tier_land_rents", []) as Array):
		var tr: Dictionary = tr_v as Dictionary
		lines.append("%s　地租 %s　滿編 %d 名匠人" % [
			String(tr.get("tier_label", "")),
			_clean_unit_text(String(tr.get("land_rent_text", ""))),
			std_w,
		])
	var tip_txt: String = "\n".join(lines)
	_empty_plaque_lbl.tooltip_text = tip_txt
	if _btn_empty_go_grp != null:
		_btn_empty_go_grp.tooltip_text = tip_txt
	if _empty_stat_vals.size() >= 4:
		var city_info: Dictionary = _session.build_city_info_data(_city_id) if (_session != null and _session.has_method("build_city_info_data")) else {}
		var bc_d: Dictionary = city_info.get("building_counts", {}) as Dictionary
		var ws_cnt_total: int = int(bc_d.get("workshop", 0))
		var specs_arr: Array = city_info.get("specialties", city_info.get("specialty_rows", [])) as Array
		var idle_w_cnt: int = int(d.get("idle_workers", 0))
		_empty_stat_vals[0].text = "全城（%d）" % ws_cnt_total
		_empty_stat_vals[1].text = "%s 人" % _session.format_int_comma(idle_w_cnt)
		if idle_w_cnt <= 0:
			var idle_tip: String = "無閒置人力：須營建民居並供應必需品以吸引人口"
			_empty_stat_vals[1].add_theme_color_override("font_color", INK_LOSS)
			_empty_stat_vals[1].tooltip_text = idle_tip
			_empty_stat_vals[1].mouse_filter = Control.MOUSE_FILTER_PASS
			if _empty_idle_hint_lbl != null:
				_empty_idle_hint_lbl.text = idle_tip
				_empty_idle_hint_lbl.tooltip_text = idle_tip
				_empty_idle_hint_lbl.visible = true
		else:
			_empty_stat_vals[1].add_theme_color_override("font_color", INK_DARK)
			_empty_stat_vals[1].tooltip_text = "本港可立即受僱於新工坊之閒置人力"
			_empty_stat_vals[1].mouse_filter = Control.MOUSE_FILTER_PASS
			if _empty_idle_hint_lbl != null:
				_empty_idle_hint_lbl.text = ""
				_empty_idle_hint_lbl.visible = false
		_empty_stat_vals[2].text = "已設商棧" if bool(d.get("has_warehouse", false)) else "尚未設棧"
		_empty_stat_vals[3].text = "特產（%d）" % specs_arr.size()
	if _empty_stat_vals.size() >= 7:
		var t_rents: Array = d.get("tier_land_rents", []) as Array
		var std_w2: int = int(d.get("standard_max_workers", 30))
		for ti in range(3):
			if ti < t_rents.size():
				var tr2: Dictionary = t_rents[ti] as Dictionary
				var tr_rent: String = _clean_unit_text(String(tr2.get("land_rent_text", ""))).replace(" 坊·日", "").replace("坊·日", "").replace("·", "")
				_empty_stat_vals[4 + ti].text = "定額地租 %s\n滿編匠人 %d 人" % [tr_rent, std_w2]
			else:
				_empty_stat_vals[4 + ti].text = "—"


func _render_populated_state() -> void:
	if _group_summary_lbl != null:
		var ow_cnt: int = (_last_data.get("workshops", []) as Array).size() if bool(_last_data.get("is_override_mode", false)) else int(_last_data.get("owned_count", 0))
		var st_cnt: int = (_last_data.get("construction_sites", []) as Array).size()
		_group_summary_lbl.text = "本號現有清單（%d 棟）　在建（%d）" % [ow_cnt, st_cnt]
	if bool(_last_data.get("is_override_mode", false)):
		_collapse_group_rebuild_drawer()
		_clear_children(_cards_vbox)
		_capacity_buttons.clear()
		_mothball_buttons.clear()
		_group_rebuild_buttons.clear()
		_group_keys.clear()
		_group_cards.clear()
		_last_was_override = true
		_render_override_cards()
		return

	var groups: Array = _last_data.get("workshop_groups", []) as Array
	var cap_tiers: Array = _last_data.get("capacity_tiers_pct", DEFAULT_CAP_TIERS) as Array
	var new_g_keys: Array = []
	for g_v in groups:
		new_g_keys.append(String((g_v as Dictionary)["output_good_id"]))

	if _last_was_override or new_g_keys != _group_keys or _group_cards.is_empty():
		_last_was_override = false
		_collapse_group_rebuild_drawer()
		_clear_children(_cards_vbox)
		_capacity_buttons.clear()
		_mothball_buttons.clear()
		_group_rebuild_buttons.clear()
		_group_cards.clear()
		_group_keys = new_g_keys.duplicate()
		for i in range(groups.size()):
			if i > 0:
				var g_sep := UIInkDivider.new()
				g_sep.setup(_assets, 8, 3)
				_cards_vbox.add_child(g_sep)
			var g: Dictionary = groups[i]
			var gid: String = String(g["output_good_id"])
			var is_moth: bool = bool(g.get("is_mothballed", false))
			var cur_cap_pct: int = int(g.get("capacity_pct", 100))

			var vb := VBoxContainer.new()
			vb.name = "WorkshopGroupCard_%s" % gid
			vb.add_theme_constant_override("separation", 8)
			_cards_vbox.add_child(vb)

			var top_hb := HBoxContainer.new()
			top_hb.add_theme_constant_override("separation", 10)
			vb.add_child(top_hb)

			var ico := TextureRect.new()
			ico.texture = _assets.get_good_texture(gid)
			ico.custom_minimum_size = Vector2(32.0, 32.0)
			ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			ico.add_to_group("ui_decorative")
			top_hb.add_child(ico)

			var ttl_vb := VBoxContainer.new()
			ttl_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl_vb.add_theme_constant_override("separation", 2)
			top_hb.add_child(ttl_vb)

			var nm_l := Label.new()
			nm_l.add_theme_font_override("font", _tb.bold_font())
			nm_l.add_theme_font_size_override("font_size", 15)
			nm_l.add_theme_color_override("font_color", INK_DARK)
			_tb.apply_bold_numeric_font(nm_l)
			ttl_vb.add_child(nm_l)

			var sub_l := Label.new()
			sub_l.add_theme_font_size_override("font_size", 12)
			sub_l.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(sub_l)
			ttl_vb.add_child(sub_l)

			var st_seal := UISealBadge.new()
			st_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			st_seal.setup(_assets, _tb, "封存" if is_moth else "開工", 36)
			top_hb.add_child(st_seal)

			var st_l := Label.new()
			st_l.add_theme_font_override("font", _tb.bold_font())
			st_l.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(st_l)
			top_hb.add_child(st_l)

			var ops_grid := GridContainer.new()
			ops_grid.columns = 4
			ops_grid.add_theme_constant_override("h_separation", 16)
			ops_grid.add_theme_constant_override("v_separation", 6)
			vb.add_child(ops_grid)

			var stat_workers_val: Label = _make_stat_badge_card(ops_grid, "在職　有效　滿編")
			var stat_output_val: Label = _make_stat_badge_card(ops_grid, "合計預估日產")
			var stat_supply_val: Label = _make_stat_badge_card(ops_grid, "原料可撐天數")
			var stat_rent_val: Label = _make_stat_badge_card(ops_grid, "定額地租（停工照繳）")

			var cap_bar := UIPhysicalBar.new()
			cap_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cap_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0 if is_moth else cur_cap_pct, "開工 %d%%" % cur_cap_pct, "工坊排程開工率", 16, false, 72)
			vb.add_child(cap_bar)

			var mat_lbl := Label.new()
			mat_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			mat_lbl.add_theme_font_size_override("font_size", 12)
			mat_lbl.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(mat_lbl)
			vb.add_child(mat_lbl)

			var acct_stmt := UIIncomeStatement.new()
			acct_stmt.setup(_assets, _tb, false, "產出估值（收入）", "減：原料成本", "＝ 營業毛利", "減：工坊費用", "＝ 群組累計淨利", "", false, CARD_BAMBOO_TINT)
			vb.add_child(acct_stmt)

			var ctrl_hb := HBoxContainer.new()
			ctrl_hb.add_theme_constant_override("separation", 6)
			vb.add_child(ctrl_hb)

			var g_cap_map: Dictionary = {}
			for pct_v in cap_tiers:
				var pct: int = int(pct_v)
				var cb := Button.new()
				cb.name = "BtnWsCap_%s_%d" % [gid, pct]
				cb.text = "%d%%" % pct
				cb.custom_minimum_size = Vector2(62.0, 32.0)
				cb.add_theme_font_size_override("font_size", 14)
				if cur_cap_pct == pct:
					_tb.style_compact_active_subtab(cb, [8, 2])
				else:
					_tb.style_compact_secondary_button(cb, [8, 2])
				_tb.apply_bold_numeric_font(cb)
				UIMotion.attach_button_feedback(cb)
				var cap_g: String = gid
				var cap_p: int = pct
				cb.pressed.connect(func() -> void: execute_set_capacity(cap_g, cap_p))
				ctrl_hb.add_child(cb)
				g_cap_map[pct] = cb
			_capacity_buttons[gid] = g_cap_map

			var spacer := Control.new()
			spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ctrl_hb.add_child(spacer)

			var cap_rb_g: String = gid
			var rb_btn: Button = _make_rebuild_entry_button("BtnWsRebuild_%s" % gid, func() -> void: _on_group_rebuild_pressed(cap_rb_g))
			rb_btn.custom_minimum_size = Vector2(122.0, 32.0)
			ctrl_hb.add_child(rb_btn)
			_group_rebuild_buttons[gid] = rb_btn

			var card_state: Dictionary = {"cur_moth": is_moth, "last_moth": is_moth, "last_cap": cur_cap_pct}
			var mb := Button.new()
			mb.name = "BtnWsMothball_%s" % gid
			mb.text = "復工" if is_moth else "封存"
			mb.custom_minimum_size = Vector2(82.0, 32.0)
			if is_moth:
				_tb.style_compact_primary_button(mb, [10, 3])
			else:
				_tb.style_compact_danger_button(mb, [10, 3])
			UIMotion.attach_button_feedback(mb)
			var cap_g2: String = gid
			var cap_state: Dictionary = card_state
			mb.pressed.connect(func() -> void: execute_toggle_mothball(cap_g2, not bool(cap_state["cur_moth"])))
			ctrl_hb.add_child(mb)
			_mothball_buttons[gid] = mb

			var grp_rb_ui: Dictionary = _build_inline_rebuild_drawer(
				"WorkshopGroupRebuildDrawer_%s" % gid,
				func(sel_i: int) -> void: _on_group_rebuild_target_selected(cap_rb_g, sel_i),
				func() -> void:
					if not _group_rebuild_for_ws_id.is_empty() and not _group_rebuild_target_good_id.is_empty():
						execute_rebuild_workshop(_group_rebuild_for_ws_id, _group_rebuild_target_good_id),
				_collapse_group_rebuild_drawer
			)
			vb.add_child(grp_rb_ui["root"] as VBoxContainer)

			_group_cards[gid] = {
				"nm_l": nm_l,
				"sub_l": sub_l,
				"st_seal": st_seal,
				"st_l": st_l,
				"stat_workers_val": stat_workers_val,
				"stat_output_val": stat_output_val,
				"stat_supply_val": stat_supply_val,
				"stat_rent_val": stat_rent_val,
				"cap_bar": cap_bar,
				"mat_lbl": mat_lbl,
				"acct_stmt": acct_stmt,
				"cap_map": g_cap_map,
				"mb_btn": mb,
				"rb_btn": rb_btn,
				"rebuild_ui": grp_rb_ui,
				"state": card_state,
			}

	var dec: int = GameSession.HUD_SILVER_DECIMALS
	for g_v2 in groups:
		var g2: Dictionary = g_v2
		var gid2: String = String(g2["output_good_id"])
		var is_moth2: bool = bool(g2.get("is_mothballed", false))
		var is_short2: bool = bool(g2.get("is_material_shortage", false))
		var cur_cap_pct2: int = int(g2.get("capacity_pct", 100))
		var gc: Dictionary = _group_cards[gid2]
		var st_d: Dictionary = gc["state"]
		st_d["cur_moth"] = is_moth2

		if bool(st_d["last_moth"]) != is_moth2:
			st_d["last_moth"] = is_moth2
			var mb2: Button = gc["mb_btn"]
			mb2.text = "復工" if is_moth2 else "封存"
			if is_moth2:
				_tb.style_compact_primary_button(mb2, [10, 3])
			else:
				_tb.style_compact_danger_button(mb2, [10, 3])

		if int(st_d["last_cap"]) != cur_cap_pct2:
			st_d["last_cap"] = cur_cap_pct2
			var g_cap_map2: Dictionary = gc["cap_map"]
			for pct_k in g_cap_map2:
				var cb2: Button = g_cap_map2[pct_k]
				if int(pct_k) == cur_cap_pct2:
					_tb.style_compact_active_subtab(cb2, [8, 2])
				else:
					_tb.style_compact_secondary_button(cb2, [8, 2])

		var wcls_zh2: String = _ws_class_label_zh(int(g2.get("worker_class", 0)), String(g2.get("worker_class_name_zh", "貧民")))
		(gc["st_seal"] as UISealBadge).set_seal_text("封存" if is_moth2 else ("待料" if is_short2 else ("滿產" if cur_cap_pct2 >= 100 else "開工")))
		(gc["nm_l"] as Label).text = "%s工坊群組（%s　共 %d 棟）" % [
			String(g2["output_good_name_zh"]),
			String(g2["tier_label"]),
			int(g2["workshop_count"]),
		]
		(gc["sub_l"] as Label).text = "本棧成品 %s　當地現價 %s" % [
			_clean_unit_text(String(g2["warehouse_output_stock_text"])),
			_clean_unit_text(String(g2["spot_price_text"])),
		]
		var st_l2: Label = gc["st_l"]
		st_l2.text = _clean_unit_text(String(g2["status_label"]))
		st_l2.add_theme_color_override("font_color", INK_SUB if is_moth2 else (INK_LOSS if is_short2 else INK_PROFIT))

		var sw: Label = gc["stat_workers_val"]
		sw.text = "%d　%d　%d（%s）" % [
			int(g2["active_workers_sum"]),
			int(g2["effective_max_workers_sum"]),
			int(g2["max_workers_sum"]),
			wcls_zh2,
		]
		var so: Label = gc["stat_output_val"]
		so.text = _clean_unit_text(String(g2["est_daily_output_text"]))
		so.add_theme_color_override("font_color", INK_PROFIT if not is_moth2 else INK_SUB)

		var ss: Label = gc["stat_supply_val"]
		ss.text = _clean_unit_text(String(g2["supply_days_text"]))
		ss.add_theme_color_override("font_color", INK_LOSS if is_short2 else INK_DARK)

		(gc["stat_rent_val"] as Label).text = _clean_unit_text(String(g2["daily_land_rent_text"]))

		(gc["cap_bar"] as UIPhysicalBar).set_value(
			0 if is_moth2 else cur_cap_pct2,
			"開工 %d%%" % (0 if is_moth2 else cur_cap_pct2),
			"工坊排程開工率 %d%%" % (0 if is_moth2 else cur_cap_pct2)
		)

		(gc["mat_lbl"] as Label).text = "每日原料：%s" % _clean_unit_text(String(g2["inputs_summary_text"]))
		var out_raw: int = int(g2.get("acct_output_value_raw", 0))
		var in_raw: int = int(g2.get("acct_input_cost_raw", 0))
		var wages_raw: int = int(g2.get("acct_wages_paid_raw", 0))
		var lr_raw: int = int(g2.get("acct_land_rent_raw", 0))
		var gross_raw: int = out_raw - in_raw
		var opex_raw: int = wages_raw + lr_raw
		var net_raw: int = gross_raw - opex_raw
		var cogs_str: String = ("-" if in_raw > 0 else "") + "%s 兩" % _session.format_money_raw(in_raw, dec)
		var opex_str: String = ("-" if opex_raw > 0 else "") + "%s 兩" % _session.format_money_raw(opex_raw, dec)
		var exp_tip: String = "工資 %s　地租 %s" % [_clean_unit_text(String(g2["acct_wages_paid_text"])), _clean_unit_text(String(g2["acct_land_rent_text"]))]
		(gc["acct_stmt"] as UIIncomeStatement).update_values(
			"%s 兩" % _session.format_money_raw(out_raw, dec),
			cogs_str,
			"%s 兩" % _session.format_signed_money_raw(gross_raw, dec),
			opex_str,
			exp_tip,
			"%s 兩" % _session.format_signed_money_raw(net_raw, dec),
			1 if net_raw > 0 else (-1 if net_raw < 0 else 0),
			"",
			1 if gross_raw > 0 else (-1 if gross_raw < 0 else 0)
		)

		var owned_wid_g: String = _first_owned_workshop_id_for_good(gid2)
		var rb_btn2: Button = gc["rb_btn"] as Button
		rb_btn2.visible = not owned_wid_g.is_empty()
		var rb_ui2: Dictionary = gc["rebuild_ui"] as Dictionary
		if _group_rebuild_open_good == gid2 and not owned_wid_g.is_empty():
			if _group_rebuild_for_ws_id != owned_wid_g:
				_group_rebuild_for_ws_id = owned_wid_g
			_group_rebuild_target_good_id = _render_rebuild_drawer_state(rb_ui2, _group_rebuild_for_ws_id, _group_rebuild_target_good_id)
		else:
			var rb_root2: VBoxContainer = rb_ui2.get("root", null) as VBoxContainer
			if rb_root2 != null:
				rb_root2.visible = false
			if _group_rebuild_open_good == gid2:
				_group_rebuild_open_good = ""
				_group_rebuild_for_ws_id = ""
				_group_rebuild_target_good_id = ""


func _add_stat_pair(grid: GridContainer, cap_txt: String, val_txt: String, val_col: Color) -> void:
	var val: Label = _make_stat_badge_card(grid, cap_txt)
	val.text = _clean_unit_text(val_txt)
	val.add_theme_color_override("font_color", val_col)


func _render_override_cards() -> void:
	var rows: Array = _last_data.get("workshops", []) as Array
	for i in range(rows.size()):
		if i > 0:
			var o_sep := UIInkDivider.new()
			o_sep.setup(_assets, 8, 2)
			_cards_vbox.add_child(o_sep)
		var ws: Dictionary = rows[i]
		var main_vb := VBoxContainer.new()
		main_vb.name = "WorkshopCard_%d" % i
		main_vb.add_theme_constant_override("separation", 8)
		_cards_vbox.add_child(main_vb)

		var top_hb := HBoxContainer.new()
		top_hb.add_theme_constant_override("separation", 8)
		main_vb.add_child(top_hb)

		var ico := TextureRect.new()
		ico.texture = _assets.get_good_texture(String(ws["output_good_id"]))
		ico.custom_minimum_size = Vector2(32.0, 32.0)
		ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ico.add_to_group("ui_decorative")
		top_hb.add_child(ico)

		var info_vb := VBoxContainer.new()
		info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info_vb.add_theme_constant_override("separation", 2)
		top_hb.add_child(info_vb)

		var nm_hb := HBoxContainer.new()
		nm_hb.add_theme_constant_override("separation", 8)
		info_vb.add_child(nm_hb)
		var nm_l := Label.new()
		nm_l.text = "%s工坊（%s）" % [String(ws["output_good_name_zh"]), String(ws["tier_label"])]
		nm_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nm_l.add_theme_font_override("font", _tb.bold_font())
		nm_l.add_theme_font_size_override("font_size", 15)
		nm_l.add_theme_color_override("font_color", INK_DARK)
		nm_hb.add_child(nm_l)

		var st_l := Label.new()
		st_l.text = _clean_unit_text(String(ws["status_text"]))
		var sk: String = String(ws["status_kind"])
		var st_c: Color = INK_PROFIT if sk == "full" else (INK_SUB if sk == "mothballed" else INK_LOSS)
		st_l.add_theme_font_override("font", _tb.bold_font())
		st_l.add_theme_font_size_override("font_size", 13)
		st_l.add_theme_color_override("font_color", st_c)
		nm_hb.add_child(st_l)

		var out_l := Label.new()
		out_l.text = "預估日產 %s　耗料 %s" % [_clean_unit_text(String(ws["out_qty_text"])), _clean_unit_text(String(ws["input_summary"]))]
		out_l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		out_l.add_theme_font_size_override("font_size", 12)
		out_l.add_theme_color_override("font_color", INK_SUB)
		_tb.apply_numeric_font(out_l)
		info_vb.add_child(out_l)

		var quad_grid := GridContainer.new()
		quad_grid.columns = 2
		quad_grid.add_theme_constant_override("h_separation", 16)
		quad_grid.add_theme_constant_override("v_separation", 6)
		main_vb.add_child(quad_grid)

		_add_stat_pair(quad_grid, "當日鎖價原料成本", String(ws["mat_cost_text"]), INK_DARK)
		_add_stat_pair(quad_grid, "每日工資支出", String(ws["wage_text"]), INK_DARK)
		_add_stat_pair(quad_grid, "定額地租（停工照繳）", String(ws["land_rent_text"]), INK_BRONZE)
		var m_raw: int = int(ws["est_margin_raw"])
		var m_col: Color = INK_PROFIT if m_raw > 0 else (INK_LOSS if m_raw < 0 else INK_DARK)
		_add_stat_pair(quad_grid, "單件成本　鎖價毛利", "%s　%s" % [String(ws["unit_cost_text"]), String(ws["est_margin_text"])], m_col)


func _clear_children(node: Node) -> void:
	if node == null:
		return
	for ch in node.get_children():
		node.remove_child(ch)
		ch.queue_free()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func last_data() -> Dictionary:
	return _last_data.duplicate(true)


func is_empty_state() -> bool:
	return int(_last_data.get("owned_count", 0)) == 0


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"root_vbox": _root_vbox,
		"title_label": _title_lbl,
		"count_label": _count_lbl,
		"empty_container": _empty_container,
		"populated_scroll": _populated_scroll,
		"cards_vbox": _cards_vbox,
		"btn_go_warehouse": _btn_go_wh,
		"build_buttons": _build_buttons,
		"opt_supply_fleet": _opt_supply_fleet,
		"supply_wh_buttons": _supply_wh_buttons,
		"supply_fleet_buttons": _supply_fleet_buttons,
		"capacity_buttons": _capacity_buttons,
		"mothball_buttons": _mothball_buttons,
		"status_label": _status_lbl,
		"tab_bar": _tab_bar,
		"single_panel": _single_panel,
		"group_panel": _group_panel,
		"opt_single_workshop": _opt_single_ws,
		"single_cap_buttons": _single_cap_buttons,
		"single_cap_minus_button": _single_cap_minus_btn,
		"single_cap_plus_button": _single_cap_plus_btn,
		"single_cap_value_label": _single_cap_value_lbl,
		"single_mothball_button": _single_moth_btn,
		"single_diag_label": _single_diag_lbl,
		"single_unit_cost_label": _single_unit_formula_lbl,
		"single_daily_pnl_label": _single_net_lbl,
		"single_rebuild_button": _single_btn_rebuild,
		"single_rebuild_ui": _single_rebuild_ui,
		"group_rebuild_buttons": _group_rebuild_buttons,
		"buildable_cards": _buildable_cards,
		"acq_panel": _acq_panel,
		"acq_toggle_button": _acq_toggle_btn,
		"acq_body_wrap": _acq_body_wrap,
		"btn_toggle_new_build": _btn_toggle_new_build,
		"new_build_section": _new_build_section,
		"acq_buttons": _acq_buttons,
		"acq_rows": _acq_row_cache,
	}


func switch_tab(tab_idx: int) -> void:
	_active_tab_idx = clampi(tab_idx, TAB_SINGLE, TAB_GROUP)
	if _tab_bar != null:
		_tab_bar.set_active_index(_active_tab_idx, false)
	if _single_panel != null:
		_single_panel.visible = (_active_tab_idx == TAB_SINGLE)
	if _group_panel != null:
		_group_panel.visible = (_active_tab_idx == TAB_GROUP)
	if _active_tab_idx == TAB_GROUP:
		_render_acquisition_tab()


func execute_acquire_property(target_id: String) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "session_not_ready"}
	var res: Dictionary = _session.execute_property_acquisition(_city_id, "workshop", target_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已完成工坊過戶"))
		_set_status(msg, true)
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_set_status(String(res.get("message", res.get("error", "暫不符合收購條件"))), false)
	return res


func _render_acquisition_tab() -> void:
	if _session == null or _acq_vbox == null or _city_id.is_empty():
		return
	var rows: Array = _session.list_acquirable_properties(_city_id, "workshop")
	_acq_empty_lbl.visible = rows.is_empty()
	_acq_vbox.visible = not rows.is_empty()
	if rows.is_empty():
		_acq_row_keys = []
		_sync_acq_collapse_ui()
		return
	var new_keys: Array = []
	for rv in rows:
		new_keys.append(String((rv as Dictionary).get("target_id", "")))
	if new_keys != _acq_row_keys:
		_clear_children(_acq_vbox)
		_acq_row_cache.clear()
		_acq_buttons.clear()
		_acq_row_keys = new_keys.duplicate()
		for i in range(rows.size()):
			if i > 0:
				var a_div := UIInkDivider.new()
				a_div.setup(_assets, 8, 1)
				_acq_vbox.add_child(a_div)
			var d: Dictionary = rows[i]
			var tid: String = String(d.get("target_id", ""))
			var card := PanelContainer.new()
			card.name = "AcqWsRow_%d" % i
			card.add_theme_stylebox_override("panel", _make_row_style(i, bool(d.get("is_distressed", false)), 6, 8))
			_acq_vbox.add_child(card)
			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 12)
			card.add_child(hb)
			var info_vb := VBoxContainer.new()
			info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			info_vb.add_theme_constant_override("separation", 2)
			hb.add_child(info_vb)
			var lbl_t := Label.new()
			lbl_t.add_theme_font_override("font", _tb.bold_font())
			lbl_t.add_theme_font_size_override("font_size", 14)
			lbl_t.add_theme_color_override("font_color", INK_DARK)
			info_vb.add_child(lbl_t)
			var lbl_s := Label.new()
			lbl_s.add_theme_font_size_override("font_size", 12)
			lbl_s.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(lbl_s)
			info_vb.add_child(lbl_s)
			var tag_pill := PanelContainer.new()
			tag_pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			tag_pill.add_theme_stylebox_override("panel", _make_empty_box(4, 2))
			hb.add_child(tag_pill)
			var lbl_tag := Label.new()
			lbl_tag.add_theme_font_override("font", _tb.bold_font())
			lbl_tag.add_theme_font_size_override("font_size", 12)
			tag_pill.add_child(lbl_tag)
			var lbl_px := Label.new()
			lbl_px.custom_minimum_size = Vector2(138.0, 0.0)
			lbl_px.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			lbl_px.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			lbl_px.add_theme_font_override("font", _tb.bold_font())
			lbl_px.add_theme_font_size_override("font_size", 14)
			lbl_px.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_bold_numeric_font(lbl_px)
			hb.add_child(lbl_px)
			var btn := Button.new()
			btn.name = "BtnAcqWs_%s" % tid
			btn.custom_minimum_size = Vector2(96.0, 32.0)
			btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			btn.add_theme_font_size_override("font_size", 14)
			_tb.style_compact_primary_button(btn, [12, 4])
			UIMotion.attach_button_feedback(btn)
			var cap_tid: String = tid
			btn.pressed.connect(func() -> void: execute_acquire_property(cap_tid))
			hb.add_child(btn)
			_acq_buttons[tid] = btn
			_acq_row_cache[tid] = {
				"card": card,
				"title": lbl_t,
				"sub": lbl_s,
				"pill": tag_pill,
				"tag": lbl_tag,
				"price": lbl_px,
				"btn": btn,
			}
	for i in range(rows.size()):
		var r: Dictionary = rows[i]
		var tid2: String = String(r.get("target_id", ""))
		if not _acq_row_cache.has(tid2):
			continue
		var cache: Dictionary = _acq_row_cache[tid2]
		var is_dist: bool = bool(r.get("is_distressed", false))
		(cache["card"] as PanelContainer).add_theme_stylebox_override("panel", _make_row_style(i, is_dist, 6, 8))
		(cache["title"] as Label).text = _clean_unit_text("%s　%s" % [String(r.get("title_zh", "工坊")), String(r.get("owner_label_zh", "民間坊廂產籍"))])
		(cache["sub"] as Label).text = _clean_unit_text("%s　%s　%s" % [String(r.get("zone_label_zh", "")), String(r.get("status_label_zh", "")), String(r.get("premium_label_zh", ""))])
		var tl: Label = cache["tag"] as Label
		tl.text = _clean_unit_text(String(r.get("valuation_badge_zh", "收益估值")))
		tl.add_theme_color_override("font_color", INK_LOSS if is_dist else INK_PROFIT)
		(cache["price"] as Label).text = _clean_unit_text(String(r.get("final_price_text", "0.00 兩")))
		var can_b: bool = bool(r.get("can_acquire", false))
		var b_btn: Button = cache["btn"] as Button
		b_btn.disabled = not can_b
		var r_zh: String = _clean_unit_text(String(r.get("reject_reason_zh", "")))
		b_btn.text = "收購"
		b_btn.tooltip_text = ("斥資 %s 立即過戶" % _clean_unit_text(String(r.get("final_price_text", "0.00 兩")))) if can_b else r_zh
		UIMotion.sync_button_state(b_btn)
	_sync_acq_collapse_ui()
