extends Control
## G8C 批次二「5. 市舶司與市政公庫三分頁彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 換裝 UI_Panel_Drawer_Main、UIPlaqueHeader（古銅關閉方扣，零括號熱鍵）、UITabBar、
##    UIInkDivider、UIPaperGridFrame（素雅宣紙朱絲框）、UIPhysicalBar、UISealBadge 與 UIMotion；
## 2. 清零英文帳碼（CITY/CITY_LORD/CITY_TREASURY/GOV/PLAYER->）、黑表頭、[現任市長]、(Esc)、「調稅已就緒」與 ｜；
## 3. 保留核心 get_controls() 鍵名、「公私分離」公告與 M7-3 跨 Tick 原地池化（donate/tax/project/leaderboard）。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(city_id: String)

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
## 商圈特許徽記圖示邊長（px，UI 版面常數）
const CHARTER_ICON_PX: int = 22

const FRAME_MARGIN_PX: int = 36
const CARD_BAMBOO_TINT: Color = Color(0.95, 0.93, 0.89, 1.0)
const INK_DARK: Color = Color("#2B2623")
const INK_SUB: Color = Color("#5C4938")
const INK_PROFIT: Color = Color("#26593C")
const INK_LOSS: Color = Color("#8E261E")
const INK_BRONZE: Color = Color("#6E5229")

const TAB_TREASURY: int = 0
const TAB_ELECTION: int = 1
const TAB_GOVERNANCE: int = 2
const TAB_LABELS: PackedStringArray = [
	"公庫四帳與上貢",
	"商圈商引與商首榜",
	"商首施政與公庫造港",
]
const MONOPOLY_DEFAULT_TITLE: String = "白身商賈"
const MONOPOLY_SEAL_ICON_SIZE: float = 24.0
const MONOPOLY_SEAL_KEYS: Dictionary = {
	"city": "UI_Seal_Monopoly_City",
	"circle": "UI_Seal_Monopoly_Circle",
	"world": "UI_Seal_Monopoly_World",
}

const POOL_TRIBUTE_LOGS: int = 6
const POOL_LEADERBOARD_ROWS: int = 10
const POOL_ELECTION_LOGS: int = 6

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _city_id: String = ""
var _active_tab: int = TAB_TREASURY
var _last_styled_tab: int = -1
var _pending_donate_taels: int = 0
var _pending_project_type: String = ""
var _last_data: Dictionary = {}

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _mayor_badge_lbl: Label = null
var _tax_badge_lbl: Label = null
var _btn_close: BaseButton = null
var _tab_bar: UITabBar = null
var _tab_buttons: Array = []

var _page_treasury: VBoxContainer = null
var _acct_city_lbl: Label = null
var _acct_lord_lbl: Label = null
var _acct_treasury_lbl: Label = null
var _acct_treasury_detail_lbl: Label = null
var _acct_gov_lbl: Label = null
var _acct_gov_sub_lbl: Label = null
var _no_wh_banner: PanelContainer = null
var _no_wh_lbl: Label = null
var _btn_go_wh: Button = null

var _donate_hdr_lbl: Label = null
var _donate_rule_lbl: Label = null
var _donate_btns_box: HBoxContainer = null
var _donate_keys: Array = []
var _donate_buttons: Dictionary = {}
var _donate_btn_styles: Dictionary = {}
var _donate_confirm_row: HBoxContainer = null
var _donate_confirm_lbl: Label = null
var _btn_confirm_donate: Button = null
var _btn_cancel_donate: Button = null
var _donate_hint_lbl: Label = null
var _donate_note_txt: Label = null

var _tribute_hdr_lbl: Label = null
var _tribute_cap_lbl: Label = null
var _tribute_summary_lbl: Label = null
var _tribute_days_lbl: Label = null
var _tribute_empty_box: VBoxContainer = null
var _tribute_empty_lbl: Label = null
var _tribute_log_rows: Array = []

var _page_election: VBoxContainer = null
var _mayor_status_lbl: Label = null
var _monopoly_title_row: HBoxContainer = null
var _monopoly_seal_icon: TextureRect = null
var _monopoly_title_lbl: Label = null
var _prestige_summary_lbl: Label = null
var _btn_register_mayor: Button = null
var _last_reg_style_state: int = -1
var _contrib_hdr_lbl: Label = null
var _contrib_col_hdr_lbls: Array = []
var _contrib_rows: Dictionary = {}
var _contrib_total_lbl: Label = null
var _contrib_hint_lbl: Label = null
var _lb_hdr_lbl: Label = null
var _lb_col_hdr_lbls: Array = []
var _leaderboard_empty_lbl: Label = null
var _leaderboard_rows: Array = []
var _el_hdr_lbl: Label = null
var _elec_logs_empty_box: VBoxContainer = null
var _elec_logs_empty_lbl: Label = null
var _elec_log_rows: Array = []

var _page_governance: VBoxContainer = null
var _gov_auth_card: PanelContainer = null
var _gov_auth_lbl: Label = null
var _gov_priv_summary_lbl: Label = null
var _policy_row: HBoxContainer = null
var _tax_card: PanelContainer = null
var _tax_hdr_lbl: Label = null
var _tax_status_lbl: Label = null
var _tax_btns_box: HBoxContainer = null
var _tax_keys: Array = []
var _tax_buttons: Dictionary = {}
var _tax_btn_styles: Dictionary = {}
var _tax_hint_lbl: Label = null
var _lr_card: PanelContainer = null
var _lr_status_lbl: Label = null
var _lr_btns_box: HBoxContainer = null
var _lr_keys: Array = []
var _lr_buttons: Dictionary = {}
var _lr_btn_styles: Dictionary = {}
var _lr_hint_lbl: Label = null

var _proj_floor_lbl: Label = null
var _proj_headroom_bar: UIPhysicalBar = null
var _proj_cards_box: GridContainer = null
var _proj_keys: Array = []
var _project_cards: Dictionary = {}
var _project_card_caches: Dictionary = {}
var _project_start_buttons: Dictionary = {}
var _project_confirm_buttons: Dictionary = {}
var _project_cancel_buttons: Dictionary = {}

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
	_backdrop.name = "YamenTreasuryBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.yamen_treasury_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "YamenTreasuryModalFrame"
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

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "YamenTreasuryRootVBox"
	_root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 置頂烏木嵌銅標題木匾（含古銅關閉方扣，零括號熱鍵）
	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "市舶司與市政公庫", "", true, false)
	_plaque.close_requested.connect(close_modal)
	_root_vbox.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "YamenModalTitle"
	_btn_close = _plaque.get_close_button()
	if _btn_close != null:
		_btn_close.name = "BtnCloseYamenModal"
		_btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	# 三大分頁（青銅凸牌 vs 胡桃木凹槽）＋ 精簡微凹徽章列
	var nav_row := HBoxContainer.new()
	nav_row.add_theme_constant_override("separation", 10)
	_root_vbox.add_child(nav_row)

	_tab_bar = UITabBar.new()
	_tab_bar.name = "YamenMainTabBar"
	_tab_bar.custom_minimum_size = Vector2(690.0, 38.0)
	_tab_bar.setup(_assets, _tb, [
		{"id": "treasury", "label": TAB_LABELS[0]},
		{"id": "election", "label": TAB_LABELS[1]},
		{"id": "governance", "label": TAB_LABELS[2]},
	], 0, false, 38, 12)
	_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	nav_row.add_child(_tab_bar)
	_tab_buttons = _tab_bar.get_buttons()
	for idx in range(_tab_buttons.size()):
		(_tab_buttons[idx] as Button).name = "BtnYamenTab_%d" % idx

	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	nav_row.add_child(sp)

	var charter_icon := TextureRect.new()
	charter_icon.name = "YamenCharterBadgeIcon"
	charter_icon.texture = _assets.get_scaled_icon_texture("UI_Icon_Polity_Charter", CHARTER_ICON_PX)
	charter_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	charter_icon.custom_minimum_size = Vector2(CHARTER_ICON_PX, CHARTER_ICON_PX)
	charter_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	charter_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	charter_icon.add_to_group("ui_decorative")
	nav_row.add_child(charter_icon)
	_mayor_badge_lbl = _make_kpi_pill(nav_row, "商首：懸缺", INK_DARK)
	_tax_badge_lbl = _make_kpi_pill(nav_row, "實質港稅 2%", INK_DARK)

	var top_div := UIInkDivider.new()
	top_div.setup(_assets, 8, 1)
	_root_vbox.add_child(top_div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_stack.clip_contents = true
	_root_vbox.add_child(body_stack)

	_build_page_treasury(body_stack)
	_build_page_election(body_stack)
	_build_page_governance(body_stack)

	# 單一底部動態狀態列（初始留空，不印冗長說明）
	_status_lbl = Label.new()
	_status_lbl.name = "YamenBottomStatusLabel"
	_status_lbl.text = ""
	_status_lbl.custom_minimum_size = Vector2(0.0, 20.0)
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_status_lbl)
	_root_vbox.add_child(_status_lbl)


func _make_kpi_pill(parent: Node, init_txt: String, fg_col: Color) -> Label:
	var pill := PanelContainer.new()
	pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pill.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(9, 4, CARD_BAMBOO_TINT))
	parent.add_child(pill)
	var lbl := Label.new()
	lbl.text = init_txt
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", fg_col)
	_tb.apply_bold_numeric_font(lbl)
	pill.add_child(lbl)
	return lbl


func _make_acct_card(parent: HBoxContainer, title_txt: String, sub_txt: String, with_seal: String = "") -> Dictionary:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 3)
	card.add_child(vb)

	var top_r := HBoxContainer.new()
	top_r.add_theme_constant_override("separation", 6)
	vb.add_child(top_r)

	var k_lbl := Label.new()
	k_lbl.text = title_txt
	k_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	k_lbl.add_theme_font_override("font", _tb.bold_font())
	k_lbl.add_theme_font_size_override("font_size", 13)
	k_lbl.add_theme_color_override("font_color", INK_SUB)
	top_r.add_child(k_lbl)

	if not with_seal.is_empty():
		var seal := UISealBadge.new()
		seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		seal.setup(_assets, _tb, with_seal, 32)
		top_r.add_child(seal)

	var v_lbl := Label.new()
	v_lbl.text = "0.00 兩"
	v_lbl.add_theme_font_size_override("font_size", 18)
	v_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(v_lbl)
	vb.add_child(v_lbl)

	var s_lbl := Label.new()
	s_lbl.text = sub_txt
	s_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	s_lbl.add_theme_font_size_override("font_size", 12)
	s_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(s_lbl)
	vb.add_child(s_lbl)

	return {"card": card, "value": v_lbl, "sub": s_lbl}


const HDR_BAND_TINT: Color = Color(0.90, 0.85, 0.74, 1.0)
const ROW_HI_TINT: Color = Color(0.96, 0.89, 0.72, 1.0)
const ROW_ODD_TINT: Color = Color(0.95, 0.92, 0.85, 1.0)
const ROW_EVEN_TINT: Color = Color(0.99, 0.97, 0.92, 1.0)


func _make_dual_ink_header(cols: Array, widths: Array, out_labels: Array = [], right_pad_px: int = 0) -> VBoxContainer:
	var wrap := VBoxContainer.new()
	wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_theme_constant_override("separation", 2)

	var top_d := UIInkDivider.new()
	top_d.setup(_assets, 8, 0)
	wrap.add_child(top_d)

	var hm := MarginContainer.new()
	hm.add_theme_constant_override("margin_left", 8)
	hm.add_theme_constant_override("margin_right", 8 + right_pad_px)
	wrap.add_child(hm)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	hm.add_child(hb)
	for i in range(cols.size()):
		var lbl := Label.new()
		lbl.text = String(cols[i])
		var w_px: float = maxf(24.0, float(widths[i])) if i < widths.size() else 90.0
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.size_flags_stretch_ratio = w_px
		lbl.clip_text = true
		lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if i >= 2 else HORIZONTAL_ALIGNMENT_LEFT
		lbl.add_theme_font_override("font", _tb.bold_font())
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", INK_DARK)
		hb.add_child(lbl)
		out_labels.append(lbl)

	var bot_d := UIInkDivider.new()
	bot_d.setup(_assets, 8, 0)
	wrap.add_child(bot_d)
	return wrap


func _make_row_style(_row_idx: int, _highlight: bool = false, pad_h: int = 8, pad_v: int = 4) -> StyleBoxEmpty:
	var sb := StyleBoxEmpty.new()
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func _make_pooled_row(parent: Node, row_idx: int, widths: Array, right_aligns: Array, with_divider: bool = false) -> Dictionary:
	var div_node: UIInkDivider = null
	if with_divider and row_idx > 0:
		div_node = UIInkDivider.new()
		div_node.visible = false
		div_node.setup(_assets, 8, 0)
		parent.add_child(div_node)
	var p := PanelContainer.new()
	p.visible = false
	p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.add_theme_stylebox_override("panel", _make_row_style(row_idx, false, 8, 4))
	parent.add_child(p)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	p.add_child(hb)
	var lbls: Array = []
	for i in range(widths.size()):
		var lbl := Label.new()
		var w_px: float = maxf(24.0, float(widths[i]))
		var ra: bool = bool(right_aligns[i])
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.size_flags_stretch_ratio = w_px
		lbl.clip_text = true
		lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if ra else HORIZONTAL_ALIGNMENT_LEFT
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", INK_DARK)
		_tb.apply_numeric_font(lbl)
		hb.add_child(lbl)
		lbls.append(lbl)
	return {"panel": p, "divider": div_node, "labels": lbls, "row_idx": row_idx, "last_hi": false}


func _build_page_treasury(parent: Control) -> void:
	_page_treasury = VBoxContainer.new()
	_page_treasury.name = "PageYamenTreasury"
	_page_treasury.visible = false
	_page_treasury.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_treasury.add_theme_constant_override("separation", 10)
	parent.add_child(_page_treasury)

	# 1. 四帳並陳總卡列（零內部英文帳碼）
	var acct_row := HBoxContainer.new()
	acct_row.name = "FourAccountCardsRow"
	acct_row.add_theme_constant_override("separation", 10)
	_page_treasury.add_child(acct_row)

	var c1: Dictionary = _make_acct_card(acct_row, "城池日結專戶", "居民日常供需暨物價調節周轉")
	_acct_city_lbl = c1["value"] as Label
	var c2: Dictionary = _make_acct_card(acct_row, "民間坊廂產籍", "本地庶民農坊與民居結餘")
	_acct_lord_lbl = c2["value"] as Label
	var c3: Dictionary = _make_acct_card(acct_row, "市政公庫", "收受港稅、地租與捐輸並支應公建", "公庫")
	_acct_treasury_lbl = c3["value"] as Label
	_acct_treasury_detail_lbl = c3["sub"] as Label
	var c4: Dictionary = _make_acct_card(acct_row, "轄區政權庫", "接收各港月度盈餘上貢")
	_acct_gov_lbl = c4["value"] as Label
	_acct_gov_sub_lbl = c4["sub"] as Label

	# 2. 未設本號商棧提示橫條
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "YamenNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	_page_treasury.add_child(_no_wh_banner)
	var nw_hb := HBoxContainer.new()
	nw_hb.add_theme_constant_override("separation", 10)
	_no_wh_banner.add_child(nw_hb)
	_no_wh_lbl = Label.new()
	_no_wh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_no_wh_lbl.text = "本港尚未設立本號商棧，須先開立分號商棧方可累積地方商首資格。"
	_no_wh_lbl.add_theme_font_size_override("font_size", 13)
	_no_wh_lbl.add_theme_color_override("font_color", INK_LOSS)
	nw_hb.add_child(_no_wh_lbl)

	_btn_go_wh = Button.new()
	_btn_go_wh.name = "BtnGoWarehouse"
	_btn_go_wh.text = "前往商棧開立"
	_btn_go_wh.custom_minimum_size = Vector2(138.0, 32.0)
	_tb.style_compact_primary_button(_btn_go_wh, [12, 4])
	UIMotion.attach_button_feedback(_btn_go_wh)
	_btn_go_wh.pressed.connect(_on_go_warehouse_pressed)
	nw_hb.add_child(_btn_go_wh)

	# 3. 下段左右雙聯朱絲欄宣紙內框：直接落墨素宣紙，以 UIInkDivider 分區（零套娃灰框）
	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 12)
	_page_treasury.add_child(split)

	var left_frame := UIPaperGridFrame.new()
	left_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_stretch_ratio = 0.86
	left_frame.clip_contents = true
	left_frame.setup(_assets, _tb, [])
	split.add_child(left_frame)
	var left_vb: VBoxContainer = left_frame.body_container()
	left_vb.add_theme_constant_override("separation", 10)

	_donate_hdr_lbl = Label.new()
	_donate_hdr_lbl.text = "公庫稅源與規費制度"
	_donate_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_donate_hdr_lbl.add_theme_font_size_override("font_size", 15)
	_donate_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	left_vb.add_child(_donate_hdr_lbl)

	var dl_div := UIInkDivider.new()
	dl_div.setup(_assets, 8, 1)
	left_vb.add_child(dl_div)

	var donate_vb := VBoxContainer.new()
	donate_vb.add_theme_constant_override("separation", 10)
	left_vb.add_child(donate_vb)

	_donate_rule_lbl = Label.new()
	_donate_rule_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_donate_rule_lbl.text = "本港公庫專收實質貿易港稅與定額地租，支應港務官採與公建；商號不得以私銀捐官買位。"
	_donate_rule_lbl.add_theme_font_size_override("font_size", 13)
	_donate_rule_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_donate_rule_lbl)
	donate_vb.add_child(_donate_rule_lbl)

	_donate_btns_box = HBoxContainer.new()
	_donate_btns_box.name = "DonateTiersButtonBox"
	_donate_btns_box.add_theme_constant_override("separation", 8)
	donate_vb.add_child(_donate_btns_box)

	_donate_confirm_row = HBoxContainer.new()
	_donate_confirm_row.name = "DonateConfirmRow"
	_donate_confirm_row.visible = false
	_donate_confirm_row.add_theme_constant_override("separation", 8)
	donate_vb.add_child(_donate_confirm_row)

	_donate_confirm_lbl = Label.new()
	_donate_confirm_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_donate_confirm_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_donate_confirm_lbl.add_theme_font_override("font", _tb.bold_font())
	_donate_confirm_lbl.add_theme_font_size_override("font_size", 13)
	_donate_confirm_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_bold_numeric_font(_donate_confirm_lbl)
	_donate_confirm_row.add_child(_donate_confirm_lbl)

	_btn_confirm_donate = Button.new()
	_btn_confirm_donate.name = "BtnConfirmDonate"
	_btn_confirm_donate.text = "確認捐輸"
	_btn_confirm_donate.custom_minimum_size = Vector2(110.0, 34.0)
	_tb.style_compact_primary_button(_btn_confirm_donate, [12, 4])
	UIMotion.attach_button_feedback(_btn_confirm_donate)
	_btn_confirm_donate.pressed.connect(_on_confirm_donate_pressed)
	_donate_confirm_row.add_child(_btn_confirm_donate)

	_btn_cancel_donate = Button.new()
	_btn_cancel_donate.name = "BtnCancelDonate"
	_btn_cancel_donate.text = "取消"
	_btn_cancel_donate.custom_minimum_size = Vector2(72.0, 34.0)
	_tb.style_compact_secondary_button(_btn_cancel_donate, [10, 4])
	UIMotion.attach_button_feedback(_btn_cancel_donate)
	_btn_cancel_donate.pressed.connect(func() -> void:
		_pending_donate_taels = 0
		refresh()
	)
	_donate_confirm_row.add_child(_btn_cancel_donate)

	_donate_hint_lbl = Label.new()
	_donate_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_donate_hint_lbl.add_theme_font_size_override("font_size", 12)
	_donate_hint_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_donate_hint_lbl)
	donate_vb.add_child(_donate_hint_lbl)

	var dn_div := UIInkDivider.new()
	dn_div.setup(_assets, 8, 2)
	left_vb.add_child(dn_div)

	var dn_vb := VBoxContainer.new()
	dn_vb.add_theme_constant_override("separation", 6)
	left_vb.add_child(dn_vb)
	var dn_hdr := Label.new()
	dn_hdr.text = "四帳分立與公私原則"
	dn_hdr.add_theme_font_override("font", _tb.bold_font())
	dn_hdr.add_theme_font_size_override("font_size", 13)
	dn_hdr.add_theme_color_override("font_color", INK_DARK)
	dn_vb.add_child(dn_hdr)
	_donate_note_txt = Label.new()
	_donate_note_txt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_donate_note_txt.text = "城池日結專戶、民間坊廂產籍、市政公庫與轄區政權庫四帳獨立記帳，互不混挪；公庫盈餘依季按制上貢政權，供港務疏浚與船廠擴建支用。"
	_donate_note_txt.add_theme_font_size_override("font_size", 12)
	_donate_note_txt.add_theme_color_override("font_color", INK_SUB)
	dn_vb.add_child(_donate_note_txt)

	# 右欄：季度盈餘上貢政權（保留「公私分離」公告，明細包入 16px 安全軌道 ScrollContainer）
	var right_frame := UIPaperGridFrame.new()
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 1.14
	right_frame.clip_contents = true
	right_frame.setup(_assets, _tb, [])
	split.add_child(right_frame)
	var right_vb: VBoxContainer = right_frame.body_container()
	right_vb.add_theme_constant_override("separation", 8)

	_tribute_hdr_lbl = Label.new()
	_tribute_hdr_lbl.text = "制度化季度盈餘上貢政權（公私分離）"
	_tribute_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_tribute_hdr_lbl.add_theme_font_size_override("font_size", 15)
	_tribute_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(_tribute_hdr_lbl)

	var tr_div := UIInkDivider.new()
	tr_div.setup(_assets, 8, 1)
	right_vb.add_child(tr_div)

	var trib_tvb := VBoxContainer.new()
	trib_tvb.add_theme_constant_override("separation", 6)
	right_vb.add_child(trib_tvb)
	var trib_hb := HBoxContainer.new()
	trib_hb.add_theme_constant_override("separation", 8)
	trib_tvb.add_child(trib_hb)
	_tribute_cap_lbl = Label.new()
	_tribute_cap_lbl.text = "距下次上貢結算"
	_tribute_cap_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tribute_cap_lbl.add_theme_font_size_override("font_size", 13)
	_tribute_cap_lbl.add_theme_color_override("font_color", INK_SUB)
	trib_hb.add_child(_tribute_cap_lbl)
	_tribute_days_lbl = Label.new()
	_tribute_days_lbl.text = "90 日"
	_tribute_days_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_tribute_days_lbl.add_theme_font_size_override("font_size", 15)
	_tribute_days_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_tb.apply_bold_numeric_font(_tribute_days_lbl)
	trib_hb.add_child(_tribute_days_lbl)

	_tribute_summary_lbl = Label.new()
	_tribute_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tribute_summary_lbl.add_theme_font_size_override("font_size", 13)
	_tribute_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_tribute_summary_lbl)
	trib_tvb.add_child(_tribute_summary_lbl)

	var trib_lvb := VBoxContainer.new()
	trib_lvb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	trib_lvb.add_theme_constant_override("separation", 6)
	right_vb.add_child(trib_lvb)

	var trib_hdr := _make_dual_ink_header(["上貢日期", "受貢商圈", "上貢前公庫", "上貢銀額", "餘留公庫"], [120, 96, 100, 92, 100], [], 16)
	trib_lvb.add_child(trib_hdr)

	_tribute_empty_box = VBoxContainer.new()
	_tribute_empty_box.name = "TributeEmptyBox"
	_tribute_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tribute_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_tribute_empty_box.add_theme_constant_override("separation", 6)
	trib_lvb.add_child(_tribute_empty_box)

	var trib_empty_tex := TextureRect.new()
	trib_empty_tex.name = "TributeEmptyVignette"
	trib_empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_RolledScroll")
	trib_empty_tex.custom_minimum_size = Vector2(144.0, 144.0)
	trib_empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	trib_empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	trib_empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	trib_empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	trib_empty_tex.add_to_group("ui_decorative")
	_tribute_empty_box.add_child(trib_empty_tex)

	_tribute_empty_lbl = Label.new()
	_tribute_empty_lbl.name = "TributeEmptyLabel"
	_tribute_empty_lbl.text = "本港尚無盈餘上貢紀錄。"
	_tribute_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_tribute_empty_lbl.add_theme_font_size_override("font_size", 14)
	_tribute_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_tribute_empty_box.add_child(_tribute_empty_lbl)

	var trib_scroll := ScrollContainer.new()
	trib_scroll.name = "YamenTributeLogsScroll"
	trib_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	trib_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	trib_scroll.clip_contents = true
	trib_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	trib_lvb.add_child(trib_scroll)
	var trib_rows_box := VBoxContainer.new()
	trib_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	trib_rows_box.add_theme_constant_override("separation", 2)
	_tb.wrap_scroll_content(trib_scroll, trib_rows_box, 16)

	_tribute_log_rows.clear()
	for i in range(POOL_TRIBUTE_LOGS):
		var row_r: Dictionary = _make_pooled_row(trib_rows_box, i, [120, 96, 100, 92, 100], [false, false, true, true, true], true)
		_tribute_log_rows.append(row_r)


func _build_page_election(parent: Control) -> void:
	_page_election = VBoxContainer.new()
	_page_election.name = "PageYamenElection"
	_page_election.visible = false
	_page_election.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_election.add_theme_constant_override("separation", 10)
	parent.add_child(_page_election)

	# 1. 頂部選情、任期與聲望總覽列
	var top_card := PanelContainer.new()
	top_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(14, 10, CARD_BAMBOO_TINT))
	_page_election.add_child(top_card)
	var top_hb := HBoxContainer.new()
	top_hb.add_theme_constant_override("separation", 14)
	top_card.add_child(top_hb)

	_mayor_status_lbl = Label.new()
	_mayor_status_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mayor_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_mayor_status_lbl.add_theme_font_size_override("font_size", 13)
	_mayor_status_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_mayor_status_lbl)
	top_hb.add_child(_mayor_status_lbl)

	var mono_right_vb := VBoxContainer.new()
	mono_right_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mono_right_vb.add_theme_constant_override("separation", 4)
	top_hb.add_child(mono_right_vb)

	_monopoly_title_row = HBoxContainer.new()
	_monopoly_title_row.name = "YamenMonopolyTitleRow"
	_monopoly_title_row.add_theme_constant_override("separation", 6)
	_monopoly_title_row.mouse_filter = Control.MOUSE_FILTER_STOP
	mono_right_vb.add_child(_monopoly_title_row)

	_monopoly_seal_icon = TextureRect.new()
	_monopoly_seal_icon.name = "YamenMonopolySealIcon"
	_monopoly_seal_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_monopoly_seal_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_monopoly_seal_icon.custom_minimum_size = Vector2(MONOPOLY_SEAL_ICON_SIZE, MONOPOLY_SEAL_ICON_SIZE)
	_monopoly_seal_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_monopoly_seal_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_monopoly_seal_icon.visible = false
	_monopoly_seal_icon.add_to_group("ui_decorative")
	_monopoly_title_row.add_child(_monopoly_seal_icon)

	_monopoly_title_lbl = Label.new()
	_monopoly_title_lbl.name = "YamenMonopolyTitleLabel"
	_monopoly_title_lbl.text = "貨殖尊號：%s" % MONOPOLY_DEFAULT_TITLE
	_monopoly_title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_monopoly_title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_monopoly_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_monopoly_title_lbl.add_theme_font_size_override("font_size", 14)
	_monopoly_title_lbl.add_theme_color_override("font_color", INK_DARK)
	_monopoly_title_row.add_child(_monopoly_title_lbl)

	_prestige_summary_lbl = Label.new()
	_prestige_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_prestige_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prestige_summary_lbl.add_theme_font_size_override("font_size", 13)
	_prestige_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_prestige_summary_lbl)
	mono_right_vb.add_child(_prestige_summary_lbl)

	_btn_register_mayor = Button.new()
	_btn_register_mayor.name = "BtnRegisterMayor"
	_btn_register_mayor.text = "登記爭取商首"
	_btn_register_mayor.custom_minimum_size = Vector2(168.0, 38.0)
	_btn_register_mayor.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_compact_primary_button(_btn_register_mayor, [12, 4])
	UIMotion.attach_button_feedback(_btn_register_mayor)
	_btn_register_mayor.pressed.connect(_on_register_mayor_pressed)
	top_hb.add_child(_btn_register_mayor)

	# 2. 下段雙聯朱絲欄宣紙內框：左「本港資格與考核」 右「候選商號排行與公報」（零套娃灰框）
	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 12)
	_page_election.add_child(split)

	var left_frame := UIPaperGridFrame.new()
	left_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_frame.size_flags_stretch_ratio = 0.85
	left_frame.clip_contents = true
	left_frame.setup(_assets, _tb, [])
	split.add_child(left_frame)
	var left_vb: VBoxContainer = left_frame.body_container()
	left_vb.add_theme_constant_override("separation", 8)

	_contrib_hdr_lbl = Label.new()
	_contrib_hdr_lbl.text = "本號本港資格與考核"
	_contrib_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_contrib_hdr_lbl.add_theme_font_size_override("font_size", 14)
	_contrib_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	left_vb.add_child(_contrib_hdr_lbl)

	var contrib_vb := VBoxContainer.new()
	contrib_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	contrib_vb.add_theme_constant_override("separation", 4)
	left_vb.add_child(contrib_vb)

	_contrib_col_hdr_lbls.clear()
	contrib_vb.add_child(_make_dual_ink_header(["考核項目", "目前狀態", "折合指標"], [110, 140, 88], _contrib_col_hdr_lbls))

	_contrib_rows.clear()
	var contrib_items: Array = [
		["don", "公庫捐輸"],
		["tax", "在港實繳港稅"],
		["rent", "定額地租"],
		["bldg", "本港商棧資格"],
		["proj", "公建督造"],
	]
	for idx in range(contrib_items.size()):
		var pair: Array = contrib_items[idx] as Array
		var key_s: String = String(pair[0])
		var row_c: Dictionary = _make_pooled_row(contrib_vb, idx, [110, 140, 88], [false, true, true], true)
		((row_c["labels"] as Array)[0] as Label).text = String(pair[1])
		_contrib_rows[key_s] = row_c

	var tot_div := UIInkDivider.new()
	tot_div.setup(_assets, 8, 1)
	contrib_vb.add_child(tot_div)

	_contrib_total_lbl = Label.new()
	_contrib_total_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_contrib_total_lbl.add_theme_font_size_override("font_size", 15)
	_contrib_total_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_contrib_total_lbl)
	contrib_vb.add_child(_contrib_total_lbl)

	_contrib_hint_lbl = Label.new()
	_contrib_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_contrib_hint_lbl.add_theme_font_size_override("font_size", 12)
	_contrib_hint_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_contrib_hint_lbl)
	contrib_vb.add_child(_contrib_hint_lbl)

	var permit_guide_lbl := Label.new()
	permit_guide_lbl.name = "YamenTradeCircleGuideLabel"
	permit_guide_lbl.text = "查閱五大商圈商引，請點擊頂欄商引按鈕。"
	permit_guide_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	permit_guide_lbl.add_theme_font_size_override("font_size", 12)
	permit_guide_lbl.add_theme_color_override("font_color", INK_BRONZE)
	contrib_vb.add_child(permit_guide_lbl)

	var right_frame := UIPaperGridFrame.new()
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 1.15
	right_frame.clip_contents = true
	right_frame.setup(_assets, _tb, [])
	split.add_child(right_frame)
	var right_vb: VBoxContainer = right_frame.body_container()
	right_vb.add_theme_constant_override("separation", 8)

	_lb_hdr_lbl = Label.new()
	_lb_hdr_lbl.text = "本港商首候選商號貢獻排行"
	_lb_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_lb_hdr_lbl.add_theme_font_size_override("font_size", 14)
	_lb_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	right_vb.add_child(_lb_hdr_lbl)

	var lb_cvb := VBoxContainer.new()
	lb_cvb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lb_cvb.size_flags_stretch_ratio = 1.3
	lb_cvb.add_theme_constant_override("separation", 4)
	right_vb.add_child(lb_cvb)

	_lb_col_hdr_lbls.clear()
	lb_cvb.add_child(_make_dual_ink_header(["名次", "商號與身分", "商引", "稅貢", "實業", "總考核"], [50, 180, 68, 68, 64, 86], _lb_col_hdr_lbls, 16))

	_leaderboard_empty_lbl = Label.new()
	_leaderboard_empty_lbl.text = "尚無商號留存本港商貿貢獻紀錄。"
	_leaderboard_empty_lbl.add_theme_font_size_override("font_size", 12)
	_leaderboard_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	lb_cvb.add_child(_leaderboard_empty_lbl)

	var lb_scroll := ScrollContainer.new()
	lb_scroll.name = "YamenLeaderboardScroll"
	lb_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lb_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lb_scroll.clip_contents = true
	lb_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lb_cvb.add_child(lb_scroll)
	var lb_box := VBoxContainer.new()
	lb_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lb_box.add_theme_constant_override("separation", 2)
	_tb.wrap_scroll_content(lb_scroll, lb_box, 16)

	_leaderboard_rows.clear()
	for i in range(POOL_LEADERBOARD_ROWS):
		var lr: Dictionary = _make_pooled_row(lb_box, i, [50, 180, 68, 68, 64, 86], [false, false, true, true, true, true], true)
		_leaderboard_rows.append(lr)

	var el_div := UIInkDivider.new()
	el_div.setup(_assets, 8, 2)
	right_vb.add_child(el_div)

	var el_vb := VBoxContainer.new()
	el_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	el_vb.size_flags_stretch_ratio = 0.7
	el_vb.add_theme_constant_override("separation", 4)
	right_vb.add_child(el_vb)

	_el_hdr_lbl = Label.new()
	_el_hdr_lbl.text = "歷屆商首委任公報"
	_el_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_el_hdr_lbl.add_theme_font_size_override("font_size", 14)
	_el_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	el_vb.add_child(_el_hdr_lbl)

	_elec_logs_empty_box = VBoxContainer.new()
	_elec_logs_empty_box.name = "ElecLogsEmptyBox"
	_elec_logs_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_elec_logs_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_elec_logs_empty_box.add_theme_constant_override("separation", 6)
	el_vb.add_child(_elec_logs_empty_box)

	var el_empty_tex := TextureRect.new()
	el_empty_tex.name = "ElecLogsEmptyVignette"
	el_empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_RolledScroll")
	el_empty_tex.custom_minimum_size = Vector2(144.0, 144.0)
	el_empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	el_empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	el_empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	el_empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	el_empty_tex.add_to_group("ui_decorative")
	_elec_logs_empty_box.add_child(el_empty_tex)

	_elec_logs_empty_lbl = Label.new()
	_elec_logs_empty_lbl.name = "ElecLogsEmptyLabel"
	_elec_logs_empty_lbl.text = "本港尚無商首委任揭曉紀錄。"
	_elec_logs_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_elec_logs_empty_lbl.add_theme_font_size_override("font_size", 14)
	_elec_logs_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_elec_logs_empty_box.add_child(_elec_logs_empty_lbl)

	var el_scroll := ScrollContainer.new()
	el_scroll.name = "YamenElectionLogsScroll"
	el_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	el_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	el_scroll.clip_contents = true
	el_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	el_vb.add_child(el_scroll)
	var el_box := VBoxContainer.new()
	el_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	el_box.add_theme_constant_override("separation", 2)
	_tb.wrap_scroll_content(el_scroll, el_box, 16)

	_elec_log_rows.clear()
	for i in range(POOL_ELECTION_LOGS):
		var er: Dictionary = _make_pooled_row(el_box, i, [130, 180, 88, 100], [false, false, true, true], true)
		_elec_log_rows.append(er)


func _make_proj_kpi_tile(parent: Node, cap_txt: String) -> Label:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 5, CARD_BAMBOO_TINT))
	parent.add_child(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	card.add_child(hb)
	var cap := Label.new()
	cap.text = cap_txt
	cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap.add_theme_font_size_override("font_size", 12)
	cap.add_theme_color_override("font_color", INK_SUB)
	hb.add_child(cap)
	var val := Label.new()
	val.text = "—"
	val.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 13)
	val.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(val)
	hb.add_child(val)
	return val


func _build_page_governance(parent: Control) -> void:
	_page_governance = VBoxContainer.new()
	_page_governance.name = "PageYamenGovernance"
	_page_governance.visible = false
	_page_governance.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_governance.add_theme_constant_override("separation", 10)
	parent.add_child(_page_governance)

	# 1. 權限與商首特權分紅橫幅
	_gov_auth_card = PanelContainer.new()
	_gov_auth_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	_page_governance.add_child(_gov_auth_card)
	var auth_vb := VBoxContainer.new()
	auth_vb.add_theme_constant_override("separation", 4)
	_gov_auth_card.add_child(auth_vb)
	_gov_auth_lbl = Label.new()
	_gov_auth_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_gov_auth_lbl.add_theme_font_size_override("font_size", 14)
	_gov_auth_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_gov_auth_lbl)
	auth_vb.add_child(_gov_auth_lbl)

	_gov_priv_summary_lbl = Label.new()
	_gov_priv_summary_lbl.name = "GovPrivilegeSummaryLabel"
	_gov_priv_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_gov_priv_summary_lbl.add_theme_font_size_override("font_size", 12)
	_gov_priv_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_bold_numeric_font(_gov_priv_summary_lbl)
	auth_vb.add_child(_gov_priv_summary_lbl)

	# 2. 轄港雙政令卡（並排：左＝外商公開市集關稅，右＝外商工坊行規地租）
	_policy_row = HBoxContainer.new()
	_policy_row.name = "GovernorPolicyCardsRow"
	_policy_row.add_theme_constant_override("separation", 10)
	_page_governance.add_child(_policy_row)

	_tax_card = PanelContainer.new()
	_tax_card.name = "GovernorTariffCard"
	_tax_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tax_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	_policy_row.add_child(_tax_card)
	var tax_vb := VBoxContainer.new()
	tax_vb.add_theme_constant_override("separation", 6)
	_tax_card.add_child(tax_vb)

	_tax_hdr_lbl = Label.new()
	_tax_hdr_lbl.text = "外商公開市集關稅"
	_tax_hdr_lbl.add_theme_font_override("font", _tb.bold_font())
	_tax_hdr_lbl.add_theme_font_size_override("font_size", 15)
	_tax_hdr_lbl.add_theme_color_override("font_color", INK_DARK)
	tax_vb.add_child(_tax_hdr_lbl)

	_tax_status_lbl = Label.new()
	_tax_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tax_status_lbl.add_theme_font_size_override("font_size", 13)
	_tax_status_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_tax_status_lbl)
	tax_vb.add_child(_tax_status_lbl)

	_tax_btns_box = HBoxContainer.new()
	_tax_btns_box.name = "MayorTaxButtonsBox"
	_tax_btns_box.add_theme_constant_override("separation", 6)
	tax_vb.add_child(_tax_btns_box)

	_tax_hint_lbl = Label.new()
	_tax_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tax_hint_lbl.add_theme_font_size_override("font_size", 12)
	_tax_hint_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_tax_hint_lbl)
	tax_vb.add_child(_tax_hint_lbl)

	_lr_card = PanelContainer.new()
	_lr_card.name = "GovernorLandRentCard"
	_lr_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lr_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 8, CARD_BAMBOO_TINT))
	_policy_row.add_child(_lr_card)
	var lr_vb := VBoxContainer.new()
	lr_vb.add_theme_constant_override("separation", 6)
	_lr_card.add_child(lr_vb)

	var lr_hdr := Label.new()
	lr_hdr.text = "外商工坊行規地租"
	lr_hdr.add_theme_font_override("font", _tb.bold_font())
	lr_hdr.add_theme_font_size_override("font_size", 15)
	lr_hdr.add_theme_color_override("font_color", INK_DARK)
	lr_vb.add_child(lr_hdr)

	_lr_status_lbl = Label.new()
	_lr_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lr_status_lbl.add_theme_font_size_override("font_size", 13)
	_lr_status_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_bold_numeric_font(_lr_status_lbl)
	lr_vb.add_child(_lr_status_lbl)

	_lr_btns_box = HBoxContainer.new()
	_lr_btns_box.name = "GovernorLandRentButtonsBox"
	_lr_btns_box.add_theme_constant_override("separation", 6)
	lr_vb.add_child(_lr_btns_box)

	_lr_hint_lbl = Label.new()
	_lr_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lr_hint_lbl.add_theme_font_size_override("font_size", 12)
	_lr_hint_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_lr_hint_lbl)
	lr_vb.add_child(_lr_hint_lbl)

	# 3. 公庫撥款發起港務大工程朱絲框
	var proj_frame := UIPaperGridFrame.new()
	proj_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	proj_frame.clip_contents = true
	proj_frame.setup(_assets, _tb, [])
	_page_governance.add_child(proj_frame)
	var proj_vb: VBoxContainer = proj_frame.body_container()
	proj_vb.add_theme_constant_override("separation", 8)

	var p_hdr := Label.new()
	p_hdr.text = "市政公庫撥款發起港務大工程"
	p_hdr.add_theme_font_override("font", _tb.bold_font())
	p_hdr.add_theme_font_size_override("font_size", 15)
	p_hdr.add_theme_color_override("font_color", INK_DARK)
	proj_vb.add_child(p_hdr)

	var floor_hb := HBoxContainer.new()
	floor_hb.add_theme_constant_override("separation", 12)
	proj_vb.add_child(floor_hb)

	_proj_floor_lbl = Label.new()
	_proj_floor_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_proj_floor_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_proj_floor_lbl.add_theme_font_size_override("font_size", 13)
	_proj_floor_lbl.add_theme_color_override("font_color", INK_DARK)
	_tb.apply_numeric_font(_proj_floor_lbl)
	floor_hb.add_child(_proj_floor_lbl)

	_proj_headroom_bar = UIPhysicalBar.new()
	_proj_headroom_bar.custom_minimum_size = Vector2(220.0, 0.0)
	_proj_headroom_bar.size_flags_horizontal = Control.SIZE_SHRINK_END
	_proj_headroom_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_proj_headroom_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "餘裕 0%", "公庫可動支餘裕比例", 16, false, 72)
	floor_hb.add_child(_proj_headroom_bar)

	var lock_note := Label.new()
	lock_note.text = "公庫撥款工程僅於公開市場掛出建材急單採購，嚴禁以私人船艙或商棧免稅直投物料。"
	lock_note.add_theme_font_size_override("font_size", 12)
	lock_note.add_theme_color_override("font_color", INK_SUB)
	proj_vb.add_child(lock_note)

	var proj_scroll := ScrollContainer.new()
	proj_scroll.name = "YamenTreasuryProjectsScroll"
	proj_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	proj_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	proj_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	proj_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	proj_vb.add_child(proj_scroll)

	var proj_gutter := MarginContainer.new()
	proj_gutter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	proj_gutter.add_theme_constant_override("margin_right", 16)
	proj_gutter.add_theme_constant_override("margin_bottom", 4)
	proj_scroll.add_child(proj_gutter)

	_proj_cards_box = GridContainer.new()
	_proj_cards_box.name = "YamenTreasuryProjectsBox"
	_proj_cards_box.columns = 3
	_proj_cards_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_proj_cards_box.add_theme_constant_override("h_separation", 10)
	_proj_cards_box.add_theme_constant_override("v_separation", 10)
	proj_gutter.add_child(_proj_cards_box)


func open_modal(city_id: String, tab_idx: int = -1) -> void:
	if city_id.is_empty():
		return
	_city_id = city_id
	_pending_donate_taels = 0
	_pending_project_type = ""
	if tab_idx >= TAB_TREASURY and tab_idx <= TAB_GOVERNANCE:
		_active_tab = tab_idx
	visible = true
	refresh()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		_pending_donate_taels = 0
		_pending_project_type = ""
		modal_closed.emit()
	, UIMotion.is_instant())


func set_active_tab(tab_idx: int) -> void:
	var old_tab: int = _active_tab
	_active_tab = clampi(tab_idx, TAB_TREASURY, TAB_GOVERNANCE)
	_pending_donate_taels = 0
	_pending_project_type = ""
	if _tab_bar != null:
		_tab_bar.set_active_index(_active_tab, false)
	refresh()
	if old_tab != _active_tab and visible:
		var pages: Array[Control] = [_page_treasury, _page_election, _page_governance]
		UIMotion.switch_tab_content(pages[old_tab], pages[_active_tab], UIMotion.is_instant())


func active_tab() -> int:
	return _active_tab


func current_city_id() -> String:
	return _city_id


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_root_vbox() -> VBoxContainer:
	return _root_vbox


func last_data() -> Dictionary:
	return _last_data


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"root_vbox": _root_vbox,
		"title_label": _title_lbl,
		"mayor_badge_label": _mayor_badge_lbl,
		"monopoly_title_seal": _monopoly_seal_icon,
		"monopoly_title_label": _monopoly_title_lbl,
		"tax_badge_label": _tax_badge_lbl,
		"btn_close": _btn_close,
		"tab_buttons": _tab_buttons,
		"no_wh_banner": _no_wh_banner,
		"btn_go_warehouse": _btn_go_wh,
		"donate_buttons": _donate_buttons,
		"btn_confirm_donate": _btn_confirm_donate,
		"btn_cancel_donate": _btn_cancel_donate,
		"btn_register_mayor": _btn_register_mayor,
		"leaderboard_rows": _leaderboard_rows,
		"tax_buttons": _tax_buttons,
		"land_rent_buttons": _lr_buttons,
		"gov_priv_summary_label": _gov_priv_summary_lbl,
		"project_cards": _project_cards,
		"project_start_buttons": _project_start_buttons,
		"project_confirm_buttons": _project_confirm_buttons,
		"project_cancel_buttons": _project_cancel_buttons,
		"status_label": _status_lbl,
	}


func set_status_message(msg: String, is_ok: bool = true) -> void:
	if _status_lbl == null:
		return
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override("font_color", INK_PROFIT if is_ok else INK_LOSS)


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var yd: Dictionary = _session.build_city_yamen_treasury_ui_data(_city_id)
	if yd.is_empty():
		return
	_last_data = yd

	var is_polity: bool = (String(yd.get("governance_mode", "")) == "polity_governance")
	var gov_title: String = String(yd.get("governor_title_zh", "商首"))
	_plaque.set_title("市舶司與市政公庫", String(yd.get("name_zh", _city_id)))
	var is_p_gov: bool = bool(yd.get("is_player_governor", yd.get("is_player_mayor", false)))
	_mayor_badge_lbl.text = "%s：%s" % [gov_title, String(yd.get("governor_display_name", "懸缺"))]
	_mayor_badge_lbl.add_theme_color_override("font_color", INK_PROFIT if is_p_gov else INK_DARK)
	_tax_badge_lbl.text = "實質港稅 %s" % String(yd.get("trade_tax_text", "2%"))

	if _last_styled_tab != _active_tab:
		_last_styled_tab = _active_tab
		if _tab_bar != null:
			_tab_bar.set_active_index(_active_tab, false)

	_page_treasury.visible = (_active_tab == TAB_TREASURY)
	_page_election.visible = (_active_tab == TAB_ELECTION)
	_page_governance.visible = (_active_tab == TAB_GOVERNANCE)

	_render_page_treasury(yd, is_polity)
	_render_page_election(yd, is_polity)
	_render_page_governance(yd, is_polity)


func _render_page_treasury(yd: Dictionary, is_polity: bool = false) -> void:
	_acct_city_lbl.text = String(yd.get("city_balance_text", "0.00 兩"))
	_acct_lord_lbl.text = String(yd.get("city_lord_balance_text", "0.00 兩"))
	_acct_treasury_lbl.text = String(yd.get("treasury_balance_text", "0.00 兩"))
	_acct_treasury_detail_lbl.text = "港稅 %s　地租 %s\n公建 %s　捐貢 %s" % [
		String(yd.get("treasury_tax_income_text", "0.00 兩")),
		String(yd.get("treasury_land_rent_income_text", "0.00 兩")),
		String(yd.get("treasury_capex_text", "0.00 兩")),
		String(yd.get("treasury_non_op_net_text", "0.00 兩")),
	]
	_acct_gov_lbl.text = String(yd.get("gov_balance_text", "0.00 兩"))
	_acct_gov_sub_lbl.text = "%s累計收受各港上貢：%s" % [
		String(yd.get("gov_name_zh", "")),
		String(yd.get("total_gov_tribute_text", "0.00 兩")),
	]

	var has_wh: bool = bool(yd.get("has_warehouse", false))
	_no_wh_banner.visible = not has_wh
	var gov_title: String = String(yd.get("governor_title_zh", "商首"))
	if is_polity:
		_no_wh_lbl.text = "本港尚未設立本號商棧，須先開立分號商棧方可取得「%s」委任資格。" % gov_title
	else:
		_no_wh_lbl.text = "本港尚未設立本號商棧，須先開立分號商棧方可捐輸公庫與登記參選。"

	var don_opts: Array = yd.get("donation_options", []) as Array
	var show_donate_ui: bool = (not is_polity) and (not don_opts.is_empty())
	_donate_btns_box.visible = show_donate_ui
	if is_polity:
		_donate_hdr_lbl.text = "公庫稅源與規費制度"
		_donate_rule_lbl.text = "本港公庫專收貿易港稅與定額地租，供港務疏浚與官辦採購支用；商號須憑商圈商引與實際貿易貢獻取得資格，不得以私銀捐輸買位。"
		_donate_confirm_row.visible = false
		_pending_donate_taels = 0
		_donate_hint_lbl.text = "所屬商圈：%s　地方政權：%s" % [
			String(yd.get("trade_circle_name_zh", "")),
			String(yd.get("local_polity_label", yd.get("gov_name_zh", ""))),
		]
		_donate_note_txt.text = "城池日結專戶、民間坊廂產籍、市政公庫與轄區商圈庫四帳獨立記帳，互不混挪；盈餘依季按制自動上貢政權。"
	else:
		_donate_hdr_lbl.text = "本號捐輸市政公庫"
		_donate_rule_lbl.text = "由本號私庫實銀直入本港市政公庫，立即換算為本港市政貢獻與商號總聲望。"
		_donate_note_txt.text = "城池日結專戶、民間坊廂產籍、市政公庫與轄區政權庫四帳獨立記帳，互不混挪；私人捐輸僅由本號庫銀直入市政公庫。"
		var new_dkeys: Array = []
		for d_v in don_opts:
			new_dkeys.append(int((d_v as Dictionary).get("amount_taels", 0)))
		if new_dkeys != _donate_keys:
			for idx in range(_donate_btns_box.get_child_count() - 1, -1, -1):
				var ch: Node = _donate_btns_box.get_child(idx)
				_donate_btns_box.remove_child(ch)
				ch.queue_free()
			_donate_buttons.clear()
			_donate_btn_styles.clear()
			_donate_keys = new_dkeys.duplicate()
			for d_v in don_opts:
				var d_d: Dictionary = d_v
				var taels: int = int(d_d.get("amount_taels", 0))
				var btn := Button.new()
				btn.name = "BtnDonateTier_%d" % taels
				btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				btn.custom_minimum_size = Vector2(0.0, 38.0)
				btn.add_theme_font_size_override("font_size", 14)
				_tb.apply_bold_numeric_font(btn)
				UIMotion.attach_button_feedback(btn)
				var cap_taels: int = taels
				btn.pressed.connect(func() -> void:
					_pending_donate_taels = cap_taels
					refresh()
				)
				_donate_btns_box.add_child(btn)
				_donate_buttons[taels] = btn
				_donate_btn_styles[taels] = -1

		var first_dis_msg: String = ""
		var pending_opt: Dictionary = {}
		for d_v2 in don_opts:
			var d2: Dictionary = d_v2
			var taels2: int = int(d2.get("amount_taels", 0))
			var can_d: bool = bool(d2.get("can_donate", false))
			var pts2: int = int(d2.get("est_points", 0))
			var btn2: Button = _donate_buttons.get(taels2, null) as Button
			if btn2 == null:
				continue
			btn2.text = "捐 %s（+%s點）" % [String(d2.get("amount_text", "")), _session.format_int_comma(pts2)]
			btn2.disabled = not can_d
			var dis_r: String = String(d2.get("disabled_reason", ""))
			btn2.tooltip_text = dis_r if not can_d else "經二次確認後捐入本港公庫"
			var want_st: int = 1 if can_d else 0
			if int(_donate_btn_styles.get(taels2, -1)) != want_st:
				_donate_btn_styles[taels2] = want_st
				if can_d:
					_tb.style_compact_primary_button(btn2, [10, 4])
				else:
					_tb.style_compact_secondary_button(btn2, [10, 4])
			UIMotion.sync_button_state(btn2)
			if not can_d and first_dis_msg.is_empty():
				first_dis_msg = dis_r
			if taels2 == _pending_donate_taels and can_d:
				pending_opt = d2

		if _pending_donate_taels > 0 and not pending_opt.is_empty():
			_donate_confirm_row.visible = true
			_donate_confirm_lbl.text = "確認自本號庫銀捐輸 %s 予%s公庫（+%s 貢獻點）？" % [
				String(pending_opt.get("amount_text", "")),
				String(yd.get("name_zh", "")),
				_session.format_int_comma(int(pending_opt.get("est_points", 0))),
			]
		else:
			_pending_donate_taels = 0
			_donate_confirm_row.visible = false

		var clean_dis_msg: String = first_dis_msg.replace("本號庫銀不足", "本號餘銀未足").replace("銀不足", "銀未足")
		_donate_hint_lbl.text = clean_dis_msg if not clean_dis_msg.is_empty() else "點選上方捐輸檔位，經二次確認後即時入帳公庫並計入地方貢獻。"

	var trib_intv: int = maxi(1, int(yd.get("tribute_interval_days", 90 if is_polity else 30)))
	var trib_rem: int = clampi(int(yd.get("days_until_next_tribute", trib_intv)), 0, trib_intv)
	_tribute_hdr_lbl.text = "制度化季度盈餘上貢政權（公私分離）" if trib_intv >= 60 else "制度化週期盈餘上貢政權（公私分離）"
	_tribute_cap_lbl.text = "距下次季度上貢" if trib_intv >= 60 else "距下次上貢結算"
	_tribute_days_lbl.text = "%d 日" % trib_rem

	_tribute_summary_lbl.text = (
		"週期每 %d 日結算　保留底線 %s　超額上貢率 %d%%\n"
		+ "本期預估上貢 %s　本港累計上貢 %s\n"
		+ "公私分離原則：公庫依制自動上貢政權，嚴禁以公庫公帑為本號刷取私人聲望。"
	) % [
		trib_intv,
		String(yd.get("tribute_reserve_floor_text", "50,000.00 兩")),
		int(yd.get("tribute_surplus_pct", 22 if is_polity else 10)),
		String(yd.get("next_estimated_tribute_text", "0.00 兩")),
		String(yd.get("total_city_tribute_text", "0.00 兩")),
	]

	var t_logs: Array = yd.get("recent_tribute_logs", []) as Array
	if _tribute_empty_box != null:
		_tribute_empty_box.visible = t_logs.is_empty()
	_tribute_empty_lbl.visible = t_logs.is_empty()
	for i in range(POOL_TRIBUTE_LOGS):
		var rr: Dictionary = _tribute_log_rows[i]
		var p: PanelContainer = rr["panel"] as PanelContainer
		var d_node: UIInkDivider = rr.get("divider", null) as UIInkDivider
		if i >= t_logs.size():
			p.visible = false
			if d_node != null:
				d_node.visible = false
			continue
		p.visible = true
		if d_node != null:
			d_node.visible = true
		var tl: Dictionary = t_logs[i] as Dictionary
		var lbls: Array = rr["labels"] as Array
		(lbls[0] as Label).text = String(tl.get("date_text", ""))
		(lbls[1] as Label).text = String(tl.get("gov_name_zh", ""))
		(lbls[2] as Label).text = String(tl.get("treasury_before_text", ""))
		(lbls[3] as Label).text = String(tl.get("tribute_text", ""))
		(lbls[4] as Label).text = String(tl.get("treasury_after_text", ""))


func _fmt_bps_pct(bps: int) -> String:
	var tenths: int = (maxi(0, bps) + 5) / 10
	return "%d.%d%%" % [tenths / 10, tenths % 10]


func _resolve_monopoly_title() -> Dictionary:
	if _session == null:
		return {"has_title": false, "tier": "", "title_zh": MONOPOLY_DEFAULT_TITLE, "share_bps": 0, "seal_asset_key": "", "all_titles": []}
	if _session.has_method("player_representative_monopoly_title"):
		var raw_v: Variant = _session.call("player_representative_monopoly_title")
		if raw_v is Dictionary:
			return raw_v as Dictionary
	var w: Variant = _session.world()
	if w == null or not w.has_method("get_merchant_title_summary"):
		return {"has_title": false, "tier": "", "title_zh": MONOPOLY_DEFAULT_TITLE, "share_bps": 0, "seal_asset_key": "", "all_titles": []}
	var pref: Array = _session.player_account_ref()
	var owner_key: String = "%s:%s" % [String(pref[0]), String(pref[1])] if pref.size() >= 2 else ""
	var summ: Dictionary = w.call("get_merchant_title_summary", owner_key) as Dictionary
	var htier: String = String(summ.get("highest_tier", "none"))
	var all_t: Array = []
	for pair in [["world_titles", "world"], ["circle_titles", "circle"], ["city_titles", "city"]]:
		for item_v in (summ.get(String(pair[0]), []) as Array):
			var it: Dictionary = item_v as Dictionary
			var lv: String = String(pair[1])
			all_t.append({"tier": lv, "title_zh": String(it.get("title", "")), "share_bps": int(it.get("share_bps", 0)), "seal_asset_key": String(MONOPOLY_SEAL_KEYS.get(lv, ""))})
	var has_t: bool = htier in ["city", "circle", "world"] and not all_t.is_empty()
	var top: Dictionary = (all_t[0] as Dictionary) if has_t else {}
	return {
		"has_title": has_t,
		"tier": htier if has_t else "",
		"title_zh": String(summ.get("primary_title", MONOPOLY_DEFAULT_TITLE)) if has_t else MONOPOLY_DEFAULT_TITLE,
		"share_bps": int(top.get("share_bps", 0)),
		"seal_asset_key": String(MONOPOLY_SEAL_KEYS.get(htier, "")) if has_t else "",
		"all_titles": all_t,
	}


func _refresh_monopoly_title() -> String:
	var info: Dictionary = _resolve_monopoly_title()
	var has_t: bool = bool(info.get("has_title", false))
	var tier: String = String(info.get("tier", ""))
	var t_zh: String = String(info.get("title_zh", "")).strip_edges()
	if not has_t or t_zh.is_empty():
		t_zh = MONOPOLY_DEFAULT_TITLE
		if _monopoly_seal_icon != null:
			_monopoly_seal_icon.visible = false
			_monopoly_seal_icon.texture = null
		if _monopoly_title_lbl != null:
			_monopoly_title_lbl.text = "貨殖尊號：%s" % t_zh
			_monopoly_title_lbl.add_theme_color_override("font_color", INK_DARK)
		if _monopoly_title_row != null:
			_monopoly_title_row.tooltip_text = "貨殖尊號：%s\n興建自有工坊並按日量產後，可依單城、商圈與天下產能市佔獲頒尊號" % t_zh
		return t_zh
	var seal_key: String = String(info.get("seal_asset_key", ""))
	if seal_key.is_empty():
		seal_key = String(MONOPOLY_SEAL_KEYS.get(tier, ""))
	var seal_tex: Texture2D = _assets.get_scaled_icon_texture(seal_key, int(MONOPOLY_SEAL_ICON_SIZE)) if (_assets != null and not seal_key.is_empty()) else null
	if _monopoly_seal_icon != null:
		_monopoly_seal_icon.texture = seal_tex
		_monopoly_seal_icon.visible = (seal_tex != null)
	if _monopoly_title_lbl != null:
		_monopoly_title_lbl.text = "貨殖尊號：%s" % t_zh
		_monopoly_title_lbl.add_theme_color_override("font_color", INK_LOSS)
	if _monopoly_title_row != null:
		var lines: PackedStringArray = PackedStringArray()
		var top_bps: int = int(info.get("share_bps", 0))
		var scope_zh: String = String(info.get("scope_name_zh", ""))
		var head: String = "貨殖尊號：%s" % t_zh
		if not scope_zh.is_empty():
			head += "（%s，市佔 %s）" % [scope_zh, _fmt_bps_pct(top_bps)]
		elif top_bps > 0:
			head += "（市佔 %s）" % _fmt_bps_pct(top_bps)
		lines.append(head)
		var all_t: Array = info.get("all_titles", []) as Array
		if all_t.size() > 1:
			lines.append("已領尊號（%d）：" % all_t.size())
			for ent_v in all_t:
				if ent_v is Dictionary:
					var ent: Dictionary = ent_v as Dictionary
					var et: String = String(ent.get("title_zh", ent.get("title", "")))
					if not et.is_empty():
						lines.append("　%s（%s）" % [et, _fmt_bps_pct(int(ent.get("share_bps", 0)))])
		_monopoly_title_row.tooltip_text = "\n".join(lines)
	return t_zh


func _render_page_election(yd: Dictionary, is_polity: bool = false) -> void:
	var mono_title_zh: String = _refresh_monopoly_title()
	var gov_title: String = String(yd.get("governor_title_zh", "商首"))
	var is_p_gov: bool = bool(yd.get("is_player_governor", yd.get("is_player_mayor", false)))
	var gov_disp: String = String(yd.get("governor_display_name", "懸缺"))
	var pr: Dictionary = yd.get("prestige", {}) as Dictionary
	var m_cities: PackedStringArray = pr.get("mayor_cities_zh", PackedStringArray()) as PackedStringArray
	var dec: int = GameSession.HUD_SILVER_DECIMALS

	if is_polity:
		var st_info: Dictionary = yd.get("standing", {}) as Dictionary
		var rev_intv: int = maxi(1, int(yd.get("review_interval_days", 180)))
		var rev_rem: int = int(yd.get("days_until_review", rev_intv))
		var min_pts: int = int(yd.get("min_election_points", 1200))
		_mayor_status_lbl.text = "現任%s：%s\n所屬商圈：%s（距下次評議尚餘 %d 日）\n委任門檻：%s 點商引並於本港設有商棧" % [
			gov_title,
			gov_disp,
			String(yd.get("trade_circle_name_zh", "")),
			rev_rem,
			_session.format_int_comma(min_pts),
		]
		var st_prog: String = String(st_info.get("progress_text", "%s（%s 點）" % [String(st_info.get("tier_name_zh", "商旅")), _session.format_int_comma(int(st_info.get("reputation_points", 0)))])).replace("／", " 晉階 ")
		var st_next_pts: int = int(st_info.get("next_tier_points", -1))
		var st_need_pts: int = int(st_info.get("points_to_next", 0))
		var st_need_suffix: String = ("（距下一階尚差 %s 點）" % _session.format_int_comma(st_need_pts)) if st_next_pts >= 0 else "（已達最高階）"
		var taels_per_pt: int = int(st_info.get("trade_taels_per_point_int", 0))
		var cw_txt_d: Dictionary = st_info.get("contribution_weights_text", {}) as Dictionary
		var w_cs_t: String = String(cw_txt_d.get("buy_order_city_or_ship", "1.5"))
		var w_or_t: String = String(cw_txt_d.get("buy_order_official_routine", "2.0"))
		var w_oe_t: String = String(cw_txt_d.get("buy_order_official_emergency", "4.0"))
		_prestige_summary_lbl.text = "本號商引階級：%s%s\n減稅優惠：%s　本港實質港稅：%s\n現任商首港口：%s" % [
			st_prog,
			st_need_suffix,
			String(st_info.get("discount_pct_text", "0%")),
			String(st_info.get("effective_tax_pct_text", yd.get("trade_tax_text", "2%"))),
			"、".join(m_cities) if not m_cities.is_empty() else "尚無",
		]
		_btn_register_mayor.visible = false
		_contrib_hdr_lbl.text = "本號本港資格與考核"
		if _contrib_col_hdr_lbls.size() >= 3:
			(_contrib_col_hdr_lbls[0] as Label).text = "考核項目"
			(_contrib_col_hdr_lbls[1] as Label).text = "目前狀態"
			(_contrib_col_hdr_lbls[2] as Label).text = "折合指標"
		_lb_hdr_lbl.text = "本港商首候選商號貢獻排行"
		if _lb_col_hdr_lbls.size() >= 6:
			(_lb_col_hdr_lbls[2] as Label).text = "商引階"
			(_lb_col_hdr_lbls[3] as Label).text = "稅貢點"
			(_lb_col_hdr_lbls[4] as Label).text = "資格"
			(_lb_col_hdr_lbls[5] as Label).text = "考核點"
		_el_hdr_lbl.text = "歷屆商首委任公報"
		_elec_logs_empty_lbl.text = "本港尚無商首委任揭曉紀錄。"

		var has_wh: bool = bool(yd.get("has_warehouse", false))
		var r_don: Dictionary = _contrib_rows["don"]
		((r_don["labels"] as Array)[0] as Label).text = "商圈商引階級"
		((r_don["labels"] as Array)[1] as Label).text = st_prog
		((r_don["labels"] as Array)[2] as Label).text = ("尚差 %s 點" % _session.format_int_comma(st_need_pts)) if st_next_pts >= 0 else "已滿階"
		_set_pooled_row_visible(r_don, true)

		var r_tax: Dictionary = _contrib_rows["tax"]
		((r_tax["labels"] as Array)[0] as Label).text = "本港累計貢獻"
		((r_tax["labels"] as Array)[1] as Label).text = "%s 點" % _session.format_int_comma(int(st_info.get("port_contribution_points", 0)))
		((r_tax["labels"] as Array)[2] as Label).text = "居首優選"
		_set_pooled_row_visible(r_tax, true)

		var r_rent: Dictionary = _contrib_rows["rent"]
		((r_rent["labels"] as Array)[0] as Label).text = "商圈稅率減免"
		((r_rent["labels"] as Array)[1] as Label).text = "基礎 %s" % String(st_info.get("base_tax_pct_text", "2%"))
		((r_rent["labels"] as Array)[2] as Label).text = "實質 %s" % String(st_info.get("effective_tax_pct_text", "2%"))
		_set_pooled_row_visible(r_rent, true)

		var r_bldg: Dictionary = _contrib_rows["bldg"]
		((r_bldg["labels"] as Array)[0] as Label).text = "本港商棧資格"
		((r_bldg["labels"] as Array)[1] as Label).text = "已設商棧" if has_wh else "未設商棧"
		((r_bldg["labels"] as Array)[2] as Label).text = "合規" if has_wh else "待立"
		_set_pooled_row_visible(r_bldg, true)

		var r_proj: Dictionary = _contrib_rows["proj"]
		((r_proj["labels"] as Array)[0] as Label).text = "評議週期"
		((r_proj["labels"] as Array)[1] as Label).text = "每 %d 日" % rev_intv
		((r_proj["labels"] as Array)[2] as Label).text = "餘 %d 日" % rev_rem
		_set_pooled_row_visible(r_proj, true)

		_contrib_total_lbl.text = "本港商首考核點數：%s 點" % _session.format_int_comma(int(st_info.get("port_contribution_points", 0)))
		var earn_guide: String = (
			("本港市集每買賣約 %s 兩獲 +1 點商引；城建與船塢急單 %s 倍、官府常規採辦 %s 倍、官府救荒急單 %s 倍。" % [
				_session.format_int_comma(taels_per_pt), w_cs_t, w_or_t, w_oe_t
			])
			if taels_per_pt > 0
			else ("城建與船塢急單 %s 倍、官府常規採辦 %s 倍、官府救荒急單 %s 倍。" % [w_cs_t, w_or_t, w_oe_t])
		)
		_contrib_hint_lbl.text = earn_guide
		_contrib_hint_lbl.tooltip_text = String(st_info.get("standing_formula_tooltip", ""))
	else:
		var term: Dictionary = yd.get("mayor_term", {}) as Dictionary
		var elec: Dictionary = yd.get("election", {}) as Dictionary
		var term_txt: String = "尚無現任%s（空缺登記後 %d 日評選揭曉）" % [gov_title, int(yd.get("vacant_election_days", 7))]
		if not term.is_empty():
			term_txt = "任期至 %s（尚餘 %d 日　任內公建竣工 %d 項）" % [
				String(term.get("term_end_date_text", "")),
				int(term.get("remaining_days", 0)),
				int(term.get("projects_completed", 0)),
			]
		var elec_txt: String = "目前無進行中評議（門檻 %s 點，週期 %d 日）" % [
			_session.format_int_comma(int(yd.get("min_election_points", 50))),
			int(yd.get("challenge_election_days", 14)),
		]
		if bool(elec.get("is_open", false)):
			elec_txt = "評議進行中：尚餘 %d 日揭曉（已入榜 %d 方，本號%s）" % [
				int(elec.get("remaining_days", 0)),
				int(elec.get("candidates_count", 0)),
				"已入榜" if bool(elec.get("player_registered", false)) else "未登記",
			]
		_mayor_status_lbl.text = "現任%s：%s\n%s\n%s" % [gov_title, gov_disp, term_txt, elec_txt]

		var next_pts: int = int(pr.get("next_level_points", -1))
		var next_s: String = (
			"距下一階差 %s 點" % _session.format_int_comma(int(pr.get("points_to_next", 0)))
			if next_pts >= 0 else "已達最高階位"
		)
		_prestige_summary_lbl.text = "本號尊號：%s（%s 點　%s）\n現任商首港口：%s" % [
			mono_title_zh,
			_session.format_int_comma(int(pr.get("total_points", 0))),
			next_s,
			"、".join(m_cities) if not m_cities.is_empty() else "尚無",
		]

		_btn_register_mayor.visible = true
		var can_reg: bool = bool(yd.get("can_register_mayor", false))
		_btn_register_mayor.disabled = not can_reg
		if is_p_gov:
			_btn_register_mayor.text = "現任本港%s" % gov_title
		elif bool(elec.get("is_open", false)) and bool(elec.get("player_registered", false)):
			_btn_register_mayor.text = "已登記靜候揭曉"
		else:
			_btn_register_mayor.text = "登記爭取%s" % gov_title
		var reg_st: int = 1 if can_reg else 0
		if _last_reg_style_state != reg_st:
			_last_reg_style_state = reg_st
			if can_reg:
				_tb.style_compact_primary_button(_btn_register_mayor, [12, 4])
			else:
				_tb.style_compact_secondary_button(_btn_register_mayor, [12, 4])
		UIMotion.sync_button_state(_btn_register_mayor)

		var pc: Dictionary = yd.get("player_contribution", {}) as Dictionary
		var don_row: Dictionary = _contrib_rows["don"]
		((don_row["labels"] as Array)[0] as Label).text = "公庫私人捐輸"
		((don_row["labels"] as Array)[1] as Label).text = "%s 兩" % _session.format_money_raw(int(pc.get("donations_raw", 0)), dec)
		((don_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("donation_points", 0)))
		_set_pooled_row_visible(don_row, true)

		var tax_row: Dictionary = _contrib_rows["tax"]
		((tax_row["labels"] as Array)[0] as Label).text = "在港實繳港稅"
		((tax_row["labels"] as Array)[1] as Label).text = "%s 兩" % _session.format_money_raw(int(pc.get("trade_tax_raw", 0)), dec)
		((tax_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("tax_points", 0)))
		_set_pooled_row_visible(tax_row, true)

		var rent_row: Dictionary = _contrib_rows["rent"]
		((rent_row["labels"] as Array)[0] as Label).text = "定額地租"
		((rent_row["labels"] as Array)[1] as Label).text = "%s 兩" % _session.format_money_raw(int(pc.get("land_rent_raw", 0)), dec)
		((rent_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("land_rent_points", 0)))
		_set_pooled_row_visible(rent_row, true)

		var bldg_row: Dictionary = _contrib_rows["bldg"]
		((bldg_row["labels"] as Array)[0] as Label).text = "本港自有實業"
		((bldg_row["labels"] as Array)[1] as Label).text = "%d 宅　%d 坊" % [int(pc.get("owned_houses", 0)), int(pc.get("owned_workshops", 0))]
		((bldg_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("building_points", 0)))
		_set_pooled_row_visible(bldg_row, true)

		var proj_row: Dictionary = _contrib_rows["proj"]
		((proj_row["labels"] as Array)[0] as Label).text = "公建督造"
		((proj_row["labels"] as Array)[1] as Label).text = "任內竣工"
		((proj_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("project_points", 0)))
		_set_pooled_row_visible(proj_row, true)

		_contrib_total_lbl.text = "本港貢獻合計：%s 點" % _session.format_int_comma(int(pc.get("total_points", 0)))
		var reg_dis: String = String(yd.get("register_disabled_reason", ""))
		_contrib_hint_lbl.text = reg_dis if not reg_dis.is_empty() else "本港貢獻已達門檻，可立即登記爭取本港%s。" % gov_title

	var lb: Array = yd.get("leaderboard", []) as Array
	_leaderboard_empty_lbl.visible = lb.is_empty()
	for i in range(POOL_LEADERBOARD_ROWS):
		var lr: Dictionary = _leaderboard_rows[i]
		if i >= lb.size():
			_set_pooled_row_visible(lr, false)
			continue
		_set_pooled_row_visible(lr, true)
		var item: Dictionary = lb[i] as Dictionary
		var want_hi: bool = bool(item.get("is_player", false))
		var lbls: Array = lr["labels"] as Array
		if bool(lr["last_hi"]) != want_hi:
			lr["last_hi"] = want_hi
			var row_col: Color = INK_PROFIT if want_hi else INK_DARK
			for l_v in lbls:
				var rl: Label = l_v as Label
				rl.add_theme_color_override("font_color", row_col)
				if want_hi:
					_tb.apply_bold_numeric_font(rl)
				else:
					_tb.apply_numeric_font(rl)
		var nm_txt: String = String(item.get("display_name", ""))
		if bool(item.get("is_incumbent", false)):
			nm_txt += "（現任）"
		(lbls[0] as Label).text = "第%d" % int(item.get("rank", i + 1))
		(lbls[1] as Label).text = nm_txt
		if is_polity:
			var t_idx: int = clampi(int(item.get("tier", 0)), 0, GameSession.STANDING_TIER_NAMES_ZH.size() - 1)
			(lbls[2] as Label).text = GameSession.STANDING_TIER_NAMES_ZH[t_idx]
			(lbls[3] as Label).text = _session.format_int_comma(int(item.get("tax_points", 0)))
			(lbls[4] as Label).text = "達標" if int(item.get("tier", 0)) >= int(yd.get("min_governor_tier", 3)) else "未滿"
			(lbls[5] as Label).text = "%s 點" % _session.format_int_comma(int(item.get("total_points", 0)))
		else:
			var tax_rent_pts: int = int(item.get("tax_points", 0)) + int(item.get("land_rent_points", 0))
			var bldg_proj_pts: int = int(item.get("building_points", 0)) + int(item.get("project_points", 0))
			(lbls[2] as Label).text = _session.format_int_comma(int(item.get("donation_points", 0)))
			(lbls[3] as Label).text = _session.format_int_comma(tax_rent_pts)
			(lbls[4] as Label).text = _session.format_int_comma(bldg_proj_pts)
			(lbls[5] as Label).text = "%s 點" % _session.format_int_comma(int(item.get("total_points", 0)))

	var e_logs: Array = yd.get("recent_election_logs", []) as Array
	if _elec_logs_empty_box != null:
		_elec_logs_empty_box.visible = e_logs.is_empty()
	_elec_logs_empty_lbl.visible = e_logs.is_empty()
	for j in range(POOL_ELECTION_LOGS):
		var er: Dictionary = _elec_log_rows[j]
		if j >= e_logs.size():
			_set_pooled_row_visible(er, false)
			continue
		_set_pooled_row_visible(er, true)
		var el: Dictionary = e_logs[j] as Dictionary
		var elbls: Array = er["labels"] as Array
		(elbls[0] as Label).text = String(el.get("date_text", ""))
		(elbls[1] as Label).text = "%s%s" % [
			String(el.get("winner_name", "")),
			"（屆滿續評）" if bool(el.get("is_term_renewal", false)) else "",
		]
		(elbls[2] as Label).text = "%d 方入選" % int(el.get("candidate_count", 0))
		(elbls[3] as Label).text = "%s 點委任" % _session.format_int_comma(int(el.get("winner_points", 0)))


func _set_pooled_row_visible(row: Dictionary, is_vis: bool) -> void:
	var rp: PanelContainer = row.get("panel", null) as PanelContainer
	if rp != null:
		rp.visible = is_vis
	var dv: UIInkDivider = row.get("divider", null) as UIInkDivider
	if dv != null:
		dv.visible = is_vis


func _render_page_governance(yd: Dictionary, is_polity: bool = false) -> void:
	var gov_title: String = String(yd.get("governor_title_zh", "商首"))
	var is_p_gov: bool = bool(yd.get("is_player_governor", yd.get("is_player_mayor", false)))
	var tax_cd_rem: int = int(yd.get("tax_cooldown_remaining_days", 0))
	var pol_cd_rem: int = int(yd.get("policy_cooldown_remaining_days", tax_cd_rem))
	var pol_cd_days: int = maxi(1, int(yd.get("policy_cooldown_days", yd.get("tax_cooldown_days", 15))))
	var is_hostile: bool = bool(yd.get("is_player_under_hostile_policy", false))
	var div_pct: int = int(yd.get("dividend_rate_pct", 12))
	var sy_disc_pct: int = int(yd.get("shipyard_discount_pct", 85))
	var self_lr_pct: int = int(yd.get("self_land_rent_discount_pct", 50))
	var self_lr_zhe: int = int(self_lr_pct / 10)
	var days_rev: int = int(yd.get("days_until_review", 0))

	if _gov_auth_card != null:
		var use_hostile_tint: bool = is_polity and (not is_p_gov) and is_hostile
		_gov_auth_card.add_theme_stylebox_override(
			"panel",
			_tb.make_recessed_card_stylebox(12, 8, Color("#F2DED8") if use_hostile_tint else CARD_BAMBOO_TINT)
		)

	if is_polity:
		if is_p_gov:
			_gov_auth_lbl.text = "%s職權已啟用：本號現任%s%s，可核定外商關稅與工坊地租，並授權公庫造港。" % [
				gov_title,
				String(yd.get("name_zh", "")),
				gov_title,
			]
			_gov_auth_lbl.add_theme_color_override("font_color", INK_PROFIT)
			if _gov_priv_summary_lbl != null:
				_gov_priv_summary_lbl.text = "本港免商稅 0%%　本號地租 %d 折　船塢優先插隊與工料 %d 折　每日稅租 %d%% 分紅（本任期 %s　累計 %s）" % [
					self_lr_zhe,
					sy_disc_pct,
					div_pct,
					String(yd.get("term_dividend_text", "0.00 兩")),
					String(yd.get("city_total_dividend_text", "0.00 兩")),
				]
				_gov_priv_summary_lbl.add_theme_color_override("font_color", INK_PROFIT)
		else:
			_gov_auth_lbl.text = "現任%s：%s　下次評議尚餘 %d 日　累計已發稅租分紅 %s" % [
				gov_title,
				String(yd.get("governor_display_name", "懸缺")),
				days_rev,
				String(yd.get("city_total_dividend_text", "0.00 兩")),
			]
			_gov_auth_lbl.add_theme_color_override("font_color", INK_SUB)
			if _gov_priv_summary_lbl != null:
				if is_hostile:
					_gov_priv_summary_lbl.text = "警示：現任%s正實施高壓稅租（關稅 %s　外商工坊地租 %s），可衝高本港貢獻奪回%s反制。" % [
						gov_title,
						String(yd.get("current_tariff_pct_text", "2%")),
						String(yd.get("current_non_gov_ws_mult_text", "1.00 倍")),
						gov_title,
					]
					_gov_priv_summary_lbl.add_theme_color_override("font_color", INK_LOSS)
				else:
					_gov_priv_summary_lbl.text = "主政特權：本港免商稅 0%%　本號地租 %d 折　船塢優先插隊與工料 %d 折　每日稅租 %d%% 分紅" % [
						self_lr_zhe,
						sy_disc_pct,
						div_pct,
					]
					_gov_priv_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	elif is_p_gov:
		_gov_auth_lbl.text = "%s職權已啟用：本號現為%s%s，可核定本港貿易港稅（每 %d 日限調整一次）並代市政公庫撥款發起港務工程。" % [
			gov_title,
			String(yd.get("name_zh", "")),
			gov_title,
			int(yd.get("tax_cooldown_days", 30)),
		]
		_gov_auth_lbl.add_theme_color_override("font_color", INK_PROFIT)
		if _gov_priv_summary_lbl != null:
			_gov_priv_summary_lbl.text = ""
	else:
		_gov_auth_lbl.text = "目前尚無施政權限（現任%s：%s）；請先累積本港貢獻並獲委任。" % [
			gov_title,
			String(yd.get("governor_display_name", "懸缺")),
		]
		_gov_auth_lbl.add_theme_color_override("font_color", INK_SUB)
		if _gov_priv_summary_lbl != null:
			_gov_priv_summary_lbl.text = ""

	if _gov_priv_summary_lbl != null:
		_gov_priv_summary_lbl.visible = not _gov_priv_summary_lbl.text.is_empty()

	var cur_tariff_bp: int = int(yd.get("current_tariff_bp", 200))
	var cur_ws_mult_pct: int = int(yd.get("current_non_gov_ws_mult_pct", 100))

	if is_polity:
		var t_opts_p: Array = yd.get("tariff_options", []) as Array
		var w_opts_p: Array = yd.get("workshop_land_rent_options", []) as Array
		if _policy_row != null:
			_policy_row.visible = (not t_opts_p.is_empty()) or (not w_opts_p.is_empty())
		if _tax_card != null:
			_tax_card.visible = not t_opts_p.is_empty()
		if _tax_hdr_lbl != null:
			_tax_hdr_lbl.text = "外商公開市集關稅"
		if _lr_card != null:
			_lr_card.visible = not w_opts_p.is_empty()

		if not t_opts_p.is_empty():
			_tax_status_lbl.text = "現行 %s　%s" % [
				String(yd.get("current_tariff_pct_text", "2%")),
				("冷卻尚餘 %d 日" % pol_cd_rem) if pol_cd_rem > 0 else "可調整",
			]
			var new_tkeys_p: Array = []
			for to_vp in t_opts_p:
				new_tkeys_p.append(int((to_vp as Dictionary).get("rate_bp", 0)))
			if new_tkeys_p != _tax_keys:
				for idx in range(_tax_btns_box.get_child_count() - 1, -1, -1):
					var ch: Node = _tax_btns_box.get_child(idx)
					_tax_btns_box.remove_child(ch)
					ch.queue_free()
				_tax_buttons.clear()
				_tax_btn_styles.clear()
				_tax_keys = new_tkeys_p.duplicate()
				for to_vp in t_opts_p:
					var td: Dictionary = to_vp
					var bp: int = int(td.get("rate_bp", 0))
					var btn := Button.new()
					btn.name = "BtnTaxBp_%d" % bp
					btn.custom_minimum_size = Vector2(96.0, 32.0)
					btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
					btn.add_theme_font_size_override("font_size", 14)
					_tb.apply_bold_numeric_font(btn)
					UIMotion.attach_button_feedback(btn)
					var cap_bp: int = bp
					btn.pressed.connect(func() -> void: set_governor_port_policy(cap_bp, int(_last_data.get("current_non_gov_ws_mult_pct", 100))))
					_tax_btns_box.add_child(btn)
					_tax_buttons[bp] = btn
					_tax_btn_styles[bp] = -1
			var first_t_dis: String = ""
			for to_vp2 in t_opts_p:
				var td2: Dictionary = to_vp2
				var bp2: int = int(td2.get("rate_bp", 0))
				var is_cur_t: bool = bool(td2.get("is_current", false))
				var can_app_t: bool = bool(td2.get("can_apply", false))
				var tb2: Button = _tax_buttons.get(bp2, null) as Button
				if tb2 == null:
					continue
				tb2.text = String(td2.get("label_zh", ""))
				tb2.disabled = not can_app_t
				var dis_rt: String = String(td2.get("disabled_reason", ""))
				tb2.tooltip_text = dis_rt if (not can_app_t and not is_cur_t) else ("現行關稅" if is_cur_t else "切換外商關稅並同步寫入本港市集")
				var st_c: int = 2 if is_cur_t else (1 if can_app_t else 0)
				if int(_tax_btn_styles.get(bp2, -1)) != st_c:
					_tax_btn_styles[bp2] = st_c
					if is_cur_t:
						_tb.style_compact_active_subtab(tb2, [8, 4])
					elif can_app_t:
						_tb.style_compact_primary_button(tb2, [8, 4])
					else:
						_tb.style_compact_secondary_button(tb2, [8, 4])
				UIMotion.sync_button_state(tb2)
				if not can_app_t and not is_cur_t and first_t_dis.is_empty():
					first_t_dis = dis_rt
			_tax_hint_lbl.text = first_t_dis if not first_t_dis.is_empty() else ("調整後進入 %d 日冷卻（本號豁免商稅）。" % pol_cd_days)

		if not w_opts_p.is_empty():
			var ws_cnt_p: int = int(yd.get("non_gov_workshop_count", 0))
			_lr_status_lbl.text = "現行 %s　外商工坊（%d）預估日租 %s" % [
				String(yd.get("current_non_gov_ws_mult_text", "1.00 倍")),
				ws_cnt_p,
				String(yd.get("est_daily_non_gov_ws_rent_text", "0.00 兩")),
			]
			var new_wkeys: Array = []
			for wo_v in w_opts_p:
				new_wkeys.append(int((wo_v as Dictionary).get("mult_pct", 100)))
			if new_wkeys != _lr_keys:
				for idx in range(_lr_btns_box.get_child_count() - 1, -1, -1):
					var ch_w: Node = _lr_btns_box.get_child(idx)
					_lr_btns_box.remove_child(ch_w)
					ch_w.queue_free()
				_lr_buttons.clear()
				_lr_btn_styles.clear()
				_lr_keys = new_wkeys.duplicate()
				for wo_v in w_opts_p:
					var wd: Dictionary = wo_v
					var mpct: int = int(wd.get("mult_pct", 100))
					var wbtn := Button.new()
					wbtn.name = "BtnWsLandRentPct_%d" % mpct
					wbtn.custom_minimum_size = Vector2(96.0, 32.0)
					wbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
					wbtn.add_theme_font_size_override("font_size", 14)
					_tb.apply_bold_numeric_font(wbtn)
					UIMotion.attach_button_feedback(wbtn)
					var cap_mpct: int = mpct
					wbtn.pressed.connect(func() -> void: set_governor_port_policy(int(_last_data.get("current_tariff_bp", 200)), cap_mpct))
					_lr_btns_box.add_child(wbtn)
					_lr_buttons[mpct] = wbtn
					_lr_btn_styles[mpct] = -1
			var first_w_dis: String = ""
			for wo_v2 in w_opts_p:
				var wd2: Dictionary = wo_v2
				var mpct2: int = int(wd2.get("mult_pct", 100))
				var is_cur_w: bool = bool(wd2.get("is_current", false))
				var can_app_w: bool = bool(wd2.get("can_apply", false))
				var wb2: Button = _lr_buttons.get(mpct2, null) as Button
				if wb2 == null:
					continue
				wb2.text = String(wd2.get("label_zh", ""))
				wb2.disabled = not can_app_w
				var dis_rw: String = String(wd2.get("disabled_reason", ""))
				wb2.tooltip_text = dis_rw if (not can_app_w and not is_cur_w) else ("現行行規地租" if is_cur_w else "調整非商首私家工坊地租倍率（外商民宅維持平徵）")
				var st_cw: int = 2 if is_cur_w else (1 if can_app_w else 0)
				if int(_lr_btn_styles.get(mpct2, -1)) != st_cw:
					_lr_btn_styles[mpct2] = st_cw
					if is_cur_w:
						_tb.style_compact_active_subtab(wb2, [8, 4])
					elif can_app_w:
						_tb.style_compact_primary_button(wb2, [8, 4])
					else:
						_tb.style_compact_secondary_button(wb2, [8, 4])
				UIMotion.sync_button_state(wb2)
				if not can_app_w and not is_cur_w and first_w_dis.is_empty():
					first_w_dis = dis_rw
			_lr_hint_lbl.text = first_w_dis if not first_w_dis.is_empty() else ("僅課外商私家工坊，外商民宅維持平徵（本號地租 %d 折）。" % self_lr_zhe)
	else:
		var tax_opts: Array = yd.get("tax_options", []) as Array
		if _lr_card != null:
			_lr_card.visible = false
		if _policy_row != null:
			_policy_row.visible = not tax_opts.is_empty()
		if _tax_card != null:
			_tax_card.visible = not tax_opts.is_empty()
		if _tax_hdr_lbl != null:
			_tax_hdr_lbl.text = "核定本港貿易港稅（0%–5%）"

		if not tax_opts.is_empty():
			_tax_status_lbl.text = "現行貿易港稅 %s　%s" % [
				String(yd.get("trade_tax_text", "2%")),
				("冷卻尚餘 %d 日" % tax_cd_rem) if tax_cd_rem > 0 else "可調整稅率",
			]

			var new_tkeys: Array = []
			for to_v in tax_opts:
				new_tkeys.append(int((to_v as Dictionary).get("rate_pct", 0)))
			if new_tkeys != _tax_keys:
				for idx in range(_tax_btns_box.get_child_count() - 1, -1, -1):
					var ch: Node = _tax_btns_box.get_child(idx)
					_tax_btns_box.remove_child(ch)
					ch.queue_free()
				_tax_buttons.clear()
				_tax_btn_styles.clear()
				_tax_keys = new_tkeys.duplicate()
				for to_v in tax_opts:
					var pct: int = int((to_v as Dictionary).get("rate_pct", 0))
					var btn := Button.new()
					btn.name = "BtnTaxPct_%d" % pct
					btn.custom_minimum_size = Vector2(90.0, 34.0)
					btn.add_theme_font_size_override("font_size", 14)
					_tb.apply_bold_numeric_font(btn)
					UIMotion.attach_button_feedback(btn)
					var cap_pct: int = pct
					btn.pressed.connect(func() -> void: set_trade_tax_rate(cap_pct))
					_tax_btns_box.add_child(btn)
					_tax_buttons[pct] = btn
					_tax_btn_styles[pct] = -1

			var first_tax_dis: String = ""
			for to_v2 in tax_opts:
				var t2: Dictionary = to_v2
				var pct2: int = int(t2.get("rate_pct", 0))
				var is_cur: bool = bool(t2.get("is_current", false))
				var can_app: bool = bool(t2.get("can_apply", false))
				var tb2: Button = _tax_buttons.get(pct2, null) as Button
				if tb2 == null:
					continue
				tb2.text = "%d%%（現行）" % pct2 if is_cur else "%d%%" % pct2
				tb2.disabled = not can_app
				var dis_r: String = String(t2.get("disabled_reason", ""))
				tb2.tooltip_text = dis_r if (not can_app and not is_cur) else ("現行稅率" if is_cur else "將港稅調整為 %d%%" % pct2)
				var st_code: int = 2 if is_cur else (1 if can_app else 0)
				if int(_tax_btn_styles.get(pct2, -1)) != st_code:
					_tax_btn_styles[pct2] = st_code
					if is_cur:
						_tb.style_compact_active_subtab(tb2, [10, 4])
					elif can_app:
						_tb.style_compact_primary_button(tb2, [10, 4])
					else:
						_tb.style_compact_secondary_button(tb2, [10, 4])
				UIMotion.sync_button_state(tb2)
				if not can_app and not is_cur and first_tax_dis.is_empty():
					first_tax_dis = dis_r

			_tax_hint_lbl.text = first_tax_dis if not first_tax_dis.is_empty() else "點選目標稅率立即生效（調整後進入 30 日冷卻期）。"
	var _unused_bp: int = cur_tariff_bp
	var _unused_wp: int = cur_ws_mult_pct

	var head_s: String = String(yd.get("treasury_spendable_headroom_text", "0.00 兩"))
	var floor_s: String = String(yd.get("project_reserve_floor_text", "20,000.00 兩"))
	_proj_floor_lbl.text = "公庫結餘 %s　保留底線 %s　本次可動支餘裕 %s" % [
		String(yd.get("treasury_balance_text", "0.00 兩")),
		floor_s,
		head_s,
	]
	var head_f: float = float(head_s.replace("兩", "").replace(",", "").strip_edges())
	var floor_f: float = maxf(1.0, float(floor_s.replace("兩", "").replace(",", "").strip_edges()))
	var head_pct: int = clampi(int(round(head_f * 100.0 / floor_f)), 0, 100)
	_proj_headroom_bar.set_value(head_pct, "餘裕 %d%%" % head_pct, "公庫可動支餘裕 %d%%" % head_pct)

	var t_projs: Array = yd.get("treasury_projects", []) as Array
	var new_pkeys: Array = []
	for p_v in t_projs:
		new_pkeys.append(String((p_v as Dictionary).get("project_type", "")))
	if new_pkeys != _proj_keys:
		for idx in range(_proj_cards_box.get_child_count() - 1, -1, -1):
			var ch: Node = _proj_cards_box.get_child(idx)
			_proj_cards_box.remove_child(ch)
			ch.queue_free()
		_project_cards.clear()
		_project_card_caches.clear()
		_project_start_buttons.clear()
		_project_confirm_buttons.clear()
		_project_cancel_buttons.clear()
		_proj_keys = new_pkeys.duplicate()

		for p_v in t_projs:
			var pr: Dictionary = p_v
			var pt: String = String(pr.get("project_type", ""))
			var card := PanelContainer.new()
			card.name = "YamenProjCard_%s" % pt
			card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
			card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_BAMBOO_TINT))
			_proj_cards_box.add_child(card)
			_project_cards[pt] = card

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 5)
			card.add_child(cvb)

			var hdr_hb := HBoxContainer.new()
			hdr_hb.add_theme_constant_override("separation", 8)
			cvb.add_child(hdr_hb)

			var p_seal := UISealBadge.new()
			p_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			p_seal.setup(_assets, _tb, "待辦", 32)
			hdr_hb.add_child(p_seal)

			var ttl := Label.new()
			ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			ttl.add_theme_font_override("font", _tb.bold_font())
			ttl.add_theme_font_size_override("font_size", 14)
			ttl.add_theme_color_override("font_color", INK_DARK)
			hdr_hb.add_child(ttl)

			var st_lbl := Label.new()
			st_lbl.add_theme_font_override("font", _tb.bold_font())
			st_lbl.add_theme_font_size_override("font_size", 12)
			hdr_hb.add_child(st_lbl)

			var ben := Label.new()
			ben.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			ben.add_theme_font_size_override("font_size", 12)
			ben.add_theme_color_override("font_color", INK_SUB)
			_tb.apply_numeric_font(ben)
			cvb.add_child(ben)

			var p_div := UIInkDivider.new()
			p_div.setup(_assets, 8, 1)
			cvb.add_child(p_div)

			var kpi_grid := GridContainer.new()
			kpi_grid.columns = 2
			kpi_grid.add_theme_constant_override("h_separation", 8)
			kpi_grid.add_theme_constant_override("v_separation", 6)
			cvb.add_child(kpi_grid)

			var fee_card := _make_proj_kpi_tile(kpi_grid, "工程規費")
			var days_card := _make_proj_kpi_tile(kpi_grid, "標準工期")
			var post_card := _make_proj_kpi_tile(cvb, "撥款後公庫結餘")
			var post_panel: Control = post_card.get_parent().get_parent() as Control

			var mat_hdr := Label.new()
			mat_hdr.text = "所需建材與籌備進度"
			mat_hdr.add_theme_font_override("font", _tb.bold_font())
			mat_hdr.add_theme_font_size_override("font_size", 13)
			mat_hdr.add_theme_color_override("font_color", INK_DARK)
			cvb.add_child(mat_hdr)

			var mat_grid := GridContainer.new()
			mat_grid.columns = 2
			mat_grid.add_theme_constant_override("h_separation", 8)
			mat_grid.add_theme_constant_override("v_separation", 6)
			cvb.add_child(mat_grid)

			var mat_slots: Array = []
			for _ms_i in range((pr.get("materials", []) as Array).size()):
				var ms_card := PanelContainer.new()
				ms_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				ms_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 6, CARD_BAMBOO_TINT))
				mat_grid.add_child(ms_card)
				var ms_vb := VBoxContainer.new()
				ms_vb.add_theme_constant_override("separation", 4)
				ms_card.add_child(ms_vb)
				var ms_top := HBoxContainer.new()
				ms_top.add_theme_constant_override("separation", 6)
				ms_vb.add_child(ms_top)
				var m_slot := PanelContainer.new()
				m_slot.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(4, 4, CARD_BAMBOO_TINT))
				ms_top.add_child(m_slot)
				var m_ico := TextureRect.new()
				m_ico.custom_minimum_size = Vector2(24.0, 24.0)
				m_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				m_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				m_ico.add_to_group("ui_decorative")
				m_slot.add_child(m_ico)
				var m_nm := Label.new()
				m_nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				m_nm.add_theme_font_override("font", _tb.bold_font())
				m_nm.add_theme_font_size_override("font_size", 13)
				m_nm.add_theme_color_override("font_color", INK_DARK)
				ms_top.add_child(m_nm)
				var m_qty := Label.new()
				m_qty.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				m_qty.add_theme_font_size_override("font_size", 13)
				_tb.apply_bold_numeric_font(m_qty)
				ms_top.add_child(m_qty)
				var m_bar := UIPhysicalBar.new()
				m_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				m_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "", "備料進度", 14, false, 0)
				ms_vb.add_child(m_bar)
				mat_slots.append({"ico": m_ico, "nm": m_nm, "qty": m_qty, "bar": m_bar})

			var p_spacer := Control.new()
			p_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
			cvb.add_child(p_spacer)

			var prog_card := PanelContainer.new()
			prog_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, CARD_BAMBOO_TINT))
			cvb.add_child(prog_card)
			var prog_hb := HBoxContainer.new()
			prog_hb.add_theme_constant_override("separation", 8)
			prog_card.add_child(prog_hb)
			var prog_cap := Label.new()
			prog_cap.text = "總體進度"
			prog_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			prog_cap.add_theme_font_size_override("font_size", 12)
			prog_cap.add_theme_color_override("font_color", INK_SUB)
			prog_hb.add_child(prog_cap)
			var prog_bar := UIPhysicalBar.new()
			prog_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			prog_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			prog_bar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "0%", "工程總體進度", 16, true, 76)
			prog_hb.add_child(prog_bar)

			var box_confirm := VBoxContainer.new()
			box_confirm.add_theme_constant_override("separation", 6)
			cvb.add_child(box_confirm)
			var c_lbl := Label.new()
			c_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			c_lbl.add_theme_font_override("font", _tb.bold_font())
			c_lbl.add_theme_font_size_override("font_size", 12)
			c_lbl.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_bold_numeric_font(c_lbl)
			box_confirm.add_child(c_lbl)
			var c_hb := HBoxContainer.new()
			c_hb.add_theme_constant_override("separation", 6)
			box_confirm.add_child(c_hb)
			var btn_ok := Button.new()
			btn_ok.name = "BtnConfirmTreasuryProj_%s" % pt
			btn_ok.text = "確認公庫撥款"
			btn_ok.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_ok.custom_minimum_size = Vector2(0.0, 34.0)
			_tb.style_compact_primary_button(btn_ok, [10, 4])
			UIMotion.attach_button_feedback(btn_ok)
			var cap_pt_ok: String = pt
			btn_ok.pressed.connect(func() -> void: start_treasury_project(cap_pt_ok))
			c_hb.add_child(btn_ok)
			_project_confirm_buttons[pt] = btn_ok
			var btn_no := Button.new()
			btn_no.name = "BtnCancelTreasuryProj_%s" % pt
			btn_no.text = "取消"
			btn_no.custom_minimum_size = Vector2(72.0, 34.0)
			_tb.style_compact_secondary_button(btn_no, [10, 4])
			UIMotion.attach_button_feedback(btn_no)
			btn_no.pressed.connect(func() -> void:
				_pending_project_type = ""
				refresh()
			)
			c_hb.add_child(btn_no)
			_project_cancel_buttons[pt] = btn_no

			var box_start := VBoxContainer.new()
			box_start.add_theme_constant_override("separation", 4)
			cvb.add_child(box_start)
			var btn_st := Button.new()
			btn_st.name = "BtnStartTreasuryProj_%s" % pt
			btn_st.custom_minimum_size = Vector2(0.0, 36.0)
			_tb.apply_bold_numeric_font(btn_st)
			UIMotion.attach_button_feedback(btn_st)
			var cap_pt_st: String = pt
			btn_st.pressed.connect(func() -> void:
				_pending_project_type = cap_pt_st
				refresh()
			)
			box_start.add_child(btn_st)
			_project_start_buttons[pt] = btn_st
			var dis_lbl := Label.new()
			dis_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			dis_lbl.add_theme_font_size_override("font_size", 12)
			dis_lbl.add_theme_color_override("font_color", INK_LOSS)
			_tb.apply_numeric_font(dis_lbl)
			box_start.add_child(dis_lbl)

			var other_lbl := Label.new()
			other_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			other_lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_bold_numeric_font(other_lbl)
			cvb.add_child(other_lbl)

			_project_card_caches[pt] = {
				"card": card,
				"p_seal": p_seal,
				"ttl": ttl,
				"st_lbl": st_lbl,
				"ben": ben,
				"p_div": p_div,
				"kpi_grid": kpi_grid,
				"fee_val": fee_card,
				"days_val": days_card,
				"post_panel": post_panel,
				"post_val": post_card,
				"mat_hdr": mat_hdr,
				"mat_grid": mat_grid,
				"mat_slots": mat_slots,
				"p_spacer": p_spacer,
				"prog_card": prog_card,
				"prog_bar": prog_bar,
				"box_confirm": box_confirm,
				"c_lbl": c_lbl,
				"box_start": box_start,
				"btn_st": btn_st,
				"dis_lbl": dis_lbl,
				"other_lbl": other_lbl,
				"last_btn_st": -1,
			}

	for p_v2 in t_projs:
		var pr2: Dictionary = p_v2
		var pt2: String = String(pr2.get("project_type", ""))
		var st_s: String = String(pr2.get("status", ""))
		var pc: Dictionary = _project_card_caches[pt2]
		var can_start_t: bool = bool(pr2.get("can_start_treasury", false))
		var is_done: bool = (st_s == PortProjects.STATUS_COMPLETED)

		var mats2: Array = pr2.get("materials", []) as Array
		var show_mats: bool = (not is_done) and (not mats2.is_empty())
		(pc["card"] as PanelContainer).size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		(pc["p_div"] as Control).visible = not is_done
		(pc["kpi_grid"] as Control).visible = not is_done
		(pc["post_panel"] as Control).visible = not is_done
		(pc["mat_hdr"] as Control).visible = show_mats
		(pc["mat_grid"] as Control).visible = show_mats
		(pc["p_spacer"] as Control).visible = false
		(pc["prog_card"] as Control).visible = show_mats

		var seal_txt: String = "竣工" if is_done else ("採料" if st_s == PortProjects.STATUS_GATHERING_MATERIALS else ("施工" if st_s == PortProjects.STATUS_BUILDING else ("待辦" if st_s == PortProjects.STATUS_AVAILABLE else "未解")))
		(pc["p_seal"] as UISealBadge).set_seal_text(seal_txt)
		(pc["ttl"] as Label).text = String(pr2.get("display_name_zh", pt2))
		var st_l2: Label = pc["st_lbl"] as Label
		var spon_s: String = String(pr2.get("sponsor_label", ""))
		var st_label_txt: String = String(pr2.get("status_label", pr2.get("status_label_zh", st_s)))
		st_l2.text = "%s（%s）" % [st_label_txt, spon_s] if not spon_s.is_empty() else st_label_txt
		var st_col: Color = INK_PROFIT if is_done else (INK_BRONZE if st_s != PortProjects.STATUS_LOCKED_PREREQ else INK_SUB)
		st_l2.add_theme_color_override("font_color", st_col)
		var ben_txt: String = String(pr2.get("benefit_summary", ""))
		(pc["ben"] as Label).text = ben_txt if not ben_txt.is_empty() else ("由市政公庫撥款發起之港務建設工程" if is_polity else "")

		(pc["fee_val"] as Label).text = String(pr2.get("cash_fee_text", "0.00 兩"))
		(pc["days_val"] as Label).text = "%d 天" % int(pr2.get("build_days", 1))
		var post_s: String = String(pr2.get("post_fee_balance_text", "0.00 兩"))
		var post_l: Label = pc["post_val"] as Label
		post_l.text = post_s
		post_l.add_theme_color_override("font_color", INK_LOSS if post_s.begins_with("-") else INK_PROFIT)

		var m_slots2: Array = pc["mat_slots"] as Array
		var tot_req: float = 0.0
		var tot_rec: float = 0.0
		for mi in range(mini(mats2.size(), m_slots2.size())):
			var mr: Dictionary = mats2[mi]
			var ms: Dictionary = m_slots2[mi]
			(ms["ico"] as TextureRect).texture = _assets.get_good_texture(String(mr.get("good_id", "")))
			(ms["nm"] as Label).text = String(mr.get("name_zh", ""))
			var rec_s: String = String(mr.get("received_text", "0"))
			var req_s: String = String(mr.get("required_text", "0"))
			var rec_f: float = float(rec_s.replace(",", ""))
			var req_f: float = maxf(1.0, float(req_s.replace(",", "")))
			tot_rec += minf(rec_f, req_f)
			tot_req += req_f
			var m_pct: int = clampi(int(round(rec_f * 100.0 / req_f)), 0, 100)
			var ql: Label = ms["qty"] as Label
			ql.text = "已備 %s　需 %s" % [rec_s, req_s]
			ql.add_theme_color_override("font_color", INK_PROFIT if m_pct >= 100 else INK_LOSS)
			(ms["bar"] as UIPhysicalBar).set_value(m_pct, "", "備料 %d%%" % m_pct)

		var pb: UIPhysicalBar = pc["prog_bar"] as UIPhysicalBar
		if is_done:
			pb.set_value(100, "已竣工", "100% 已竣工")
		elif st_s == PortProjects.STATUS_BUILDING:
			var b_days: int = maxi(1, int(pr2.get("build_days", 1)))
			var rem_d: int = clampi(int(pr2.get("remaining_build_days", 0)), 0, b_days)
			var b_pct: int = clampi(int(round(float(b_days - rem_d) * 100.0 / float(b_days))), 0, 100)
			pb.set_value(b_pct, "施工 %d%%" % b_pct, "施工進度 %d%%" % b_pct)
		else:
			var m_all_pct: int = clampi(int(round(tot_rec * 100.0 / maxf(1.0, tot_req))), 0, 100)
			pb.set_value(m_all_pct, "籌料 %d%%" % m_all_pct, "備料進度 %d%%" % m_all_pct)

		var is_avail: bool = (st_s == PortProjects.STATUS_AVAILABLE)
		var show_confirm: bool = is_avail and can_start_t and _pending_project_type == pt2
		var show_start: bool = is_avail and not show_confirm
		(pc["box_confirm"] as VBoxContainer).visible = show_confirm
		(pc["box_start"] as VBoxContainer).visible = show_start
		(pc["other_lbl"] as Label).visible = not is_avail

		if show_confirm:
			(pc["c_lbl"] as Label).text = "確認授權公庫撥款 %s 立項？（僅走公開市場急單採購，禁私人直投）" % String(pr2.get("cash_fee_text", ""))
		elif show_start:
			var btn_s2: Button = pc["btn_st"] as Button
			btn_s2.text = ("授權公庫撥款（%s）" if is_polity else "公庫撥款立項（%s）") % String(pr2.get("cash_fee_text", ""))
			btn_s2.disabled = not can_start_t
			var dis_r2: String = String(pr2.get("treasury_disabled_reason", "")).replace("銀不足", "銀未足")
			btn_s2.tooltip_text = dis_r2 if not can_start_t else "授權本港市政公庫撥款立項"
			var want_bs: int = 1 if can_start_t else 0
			if int(pc["last_btn_st"]) != want_bs:
				pc["last_btn_st"] = want_bs
				if can_start_t:
					_tb.style_compact_primary_button(btn_s2, [10, 4])
				else:
					_tb.style_compact_secondary_button(btn_s2, [10, 4])
			UIMotion.sync_button_state(btn_s2)
			var dis_l2: Label = pc["dis_lbl"] as Label
			dis_l2.visible = not can_start_t and not dis_r2.is_empty()
			dis_l2.text = dis_r2
		else:
			var ol: Label = pc["other_lbl"] as Label
			if st_s == PortProjects.STATUS_LOCKED_PREREQ:
				ol.text = String(pr2.get("locked_reason", "前置條件未滿"))
				ol.add_theme_color_override("font_color", INK_LOSS)
			elif st_s == PortProjects.STATUS_GATHERING_MATERIALS:
				ol.text = "正在籌集建材（%s）　%s" % [
					"公開採購中，禁私人免稅直投" if bool(pr2.get("is_treasury_funded", false)) else "私人捐資工地",
					spon_s,
				]
				ol.add_theme_color_override("font_color", INK_BRONZE)
			elif st_s == PortProjects.STATUS_BUILDING:
				ol.text = "工地施工倒數：尚餘 %d 天竣工（總工期 %d 天）" % [
					int(pr2.get("remaining_build_days", 0)),
					int(pr2.get("build_days", 1)),
				]
				ol.add_theme_color_override("font_color", INK_DARK)
			else:
				ol.text = "工程已竣工並永久生效"
				ol.add_theme_color_override("font_color", INK_PROFIT)


func _on_go_warehouse_pressed() -> void:
	if _city_id.is_empty():
		return
	open_warehouse_requested.emit(_city_id)


func _on_confirm_donate_pressed() -> void:
	if _pending_donate_taels <= 0:
		return
	donate_to_city_treasury(_pending_donate_taels)


func _on_register_mayor_pressed() -> void:
	register_mayor_election()


func donate_to_city_treasury(amount_taels: int) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	_pending_donate_taels = 0
	var res: Dictionary = _session.execute_donate_to_city_treasury(_city_id, amount_taels)
	AudioSvc.play_sfx_static("SFX_Stamp_Seal" if bool(res.get("ok", false)) else "SFX_UI_BlockedWood")
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res


func register_mayor_election() -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_register_mayor_election(_city_id)
	AudioSvc.play_sfx_static("SFX_Stamp_Seal" if bool(res.get("ok", false)) else "SFX_UI_BlockedWood")
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res


func set_trade_tax_rate(rate_pct: int) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_mayor_set_trade_tax_rate(_city_id, rate_pct)
	AudioSvc.play_sfx_static("SFX_Stamp_Seal" if bool(res.get("ok", false)) else "SFX_UI_BlockedWood")
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res


func set_governor_port_policy(tariff_bp: int, non_gov_ws_mult_pct: int) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_governor_set_port_policy(_city_id, tariff_bp, non_gov_ws_mult_pct)
	AudioSvc.play_sfx_static("SFX_Stamp_Seal" if bool(res.get("ok", false)) else "SFX_UI_BlockedWood")
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res


func start_treasury_project(project_type: String) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	_pending_project_type = ""
	var res: Dictionary = _session.execute_mayor_start_port_project(_city_id, project_type)
	AudioSvc.play_sfx_static("SFX_Stamp_Seal" if bool(res.get("ok", false)) else "SFX_UI_BlockedWood")
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res
