extends Control
## M7-3 批次二「⑤ 市舶司與市政公庫三分頁彈窗」（x=40, y=80, w=1480, h=960）：
## 1. 分頁一【公庫四帳與捐輸上貢】：城池／城主／市政公庫／政權四帳結餘與明細、本號捐輸三檔（附確認）、月度盈餘自動上貢政權；
## 2. 分頁二【市政貢獻與市長選舉】：本號五項市政貢獻明細、本號商號總聲望、真商號排行（玩家 vs AI 散商）與登記參選市長；
## 3. 分頁三【市長施政與公庫造港】：貿易港稅 0%–5% 核定（含 30 日冷卻）、公庫 20,000 兩底線與公庫撥款立項三項港務大工程。
## 全動態按鈕與表格列採用「鍵值／物件池原地更新」，走時跨 tick 絕不拆毀重建按鈕。

signal modal_closed()
signal world_state_mutated(status_msg: String)
signal open_warehouse_requested(city_id: String)
signal open_shipyard_projects_requested(city_id: String)

const PortProjects = preload("res://core/world/port_projects.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const TAB_TREASURY: int = 0
const TAB_ELECTION: int = 1
const TAB_GOVERNANCE: int = 2
const TAB_LABELS: PackedStringArray = [
	"公庫四帳與捐輸上貢",
	"市政貢獻與市長選舉",
	"市長施政與公庫造港",
]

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

var _frame_panel: PanelContainer = null
var _root_vbox: VBoxContainer = null
var _title_lbl: Label = null
var _mayor_badge_lbl: Label = null
var _treasury_badge_lbl: Label = null
var _tax_badge_lbl: Label = null
var _silver_badge_lbl: Label = null
var _btn_close: Button = null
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

var _tribute_summary_lbl: Label = null
var _tribute_empty_lbl: Label = null
var _tribute_log_rows: Array = []

var _page_election: VBoxContainer = null
var _mayor_status_lbl: Label = null
var _prestige_summary_lbl: Label = null
var _btn_register_mayor: Button = null
var _last_reg_style_state: int = -1
var _contrib_rows: Dictionary = {}
var _contrib_total_lbl: Label = null
var _contrib_hint_lbl: Label = null
var _leaderboard_empty_lbl: Label = null
var _leaderboard_rows: Array = []
var _elec_logs_empty_lbl: Label = null
var _elec_log_rows: Array = []

var _page_governance: VBoxContainer = null
var _gov_auth_lbl: Label = null
var _tax_status_lbl: Label = null
var _tax_btns_box: HBoxContainer = null
var _tax_keys: Array = []
var _tax_buttons: Dictionary = {}
var _tax_btn_styles: Dictionary = {}
var _tax_hint_lbl: Label = null

var _proj_floor_lbl: Label = null
var _btn_view_shipyard_projects: Button = null
var _proj_cards_box: HBoxContainer = null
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

	var backdrop := ColorRect.new()
	backdrop.name = "YamenTreasuryBackdrop"
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.70)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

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
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)
	_tb.attach_parchment_surface(_frame_panel, 5.0)
	_tb.attach_drop_shadow(_frame_panel, Vector2(8.0, 10.0), 22, Color(0.05, 0.04, 0.03, 0.62), 6)

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "YamenTreasuryRootVBox"
	_root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(_root_vbox)

	# 頂部烏木金邊壓頂橫匾
	var hdr: HBoxContainer = _tb.create_ebony_header_plaque(_root_vbox, 14, 9)
	hdr.add_theme_constant_override("separation", 10)

	_title_lbl = Label.new()
	_title_lbl.name = "YamenModalTitle"
	_title_lbl.text = "市舶司與市政公庫"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
	hdr.add_child(_title_lbl)

	_mayor_badge_lbl = _make_header_badge(hdr, "市長：懸缺", _assets.color_of("ebony_header_text"))
	_treasury_badge_lbl = _make_header_badge(hdr, "公庫 0.00 兩", _assets.color_of("hud_silver_gold"))
	_tax_badge_lbl = _make_header_badge(hdr, "港稅 2%", _assets.color_of("ebony_header_text"))
	_silver_badge_lbl = _make_header_badge(hdr, "庫銀 0.00 兩", _assets.color_of("hud_silver_gold"))

	_btn_close = Button.new()
	_btn_close.name = "BtnCloseYamenModal"
	_btn_close.text = "✕ 關閉 (Esc)"
	_btn_close.custom_minimum_size = Vector2(114.0, 32.0)
	_btn_close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tb.style_secondary_button(_btn_close, [10, 4], "regular")
	_btn_close.pressed.connect(close_modal)
	hdr.add_child(_btn_close)

	# 3 大分頁深木內凹卡槽
	var tab_bar: HBoxContainer = _tb.create_tab_well(_root_vbox, 6, 4, 6)
	tab_bar.name = "YamenMainTabBar"
	_tab_buttons.clear()
	for idx in range(TAB_LABELS.size()):
		var tb := Button.new()
		tb.name = "BtnYamenTab_%d" % idx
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

	_build_page_treasury(body_stack)
	_build_page_election(body_stack)
	_build_page_governance(body_stack)

	# 單一底部固定狀態列
	var bot_rule := ColorRect.new()
	bot_rule.custom_minimum_size = Vector2(0.0, 1.0)
	bot_rule.color = _assets.color_of("ledger_rule")
	_root_vbox.add_child(bot_rule)

	_status_lbl = Label.new()
	_status_lbl.name = "YamenBottomStatusLabel"
	_status_lbl.text = "市舶司掌本港四帳公庫稽查、月度盈餘上貢與市長選舉施政。"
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


func _make_acct_card(parent: HBoxContainer, title_txt: String, sub_txt: String) -> Dictionary:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 8, false))
	parent.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 3)
	card.add_child(vb)

	var k_lbl := Label.new()
	k_lbl.text = title_txt
	k_lbl.add_theme_font_override("font", _tb.bold_font())
	k_lbl.add_theme_font_size_override("font_size", 13)
	k_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	vb.add_child(k_lbl)

	var v_lbl := Label.new()
	v_lbl.text = "0.00 兩"
	v_lbl.add_theme_font_size_override("font_size", 18)
	v_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(v_lbl)
	vb.add_child(v_lbl)

	var s_lbl := Label.new()
	s_lbl.text = sub_txt
	s_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	s_lbl.add_theme_font_size_override("font_size", 11)
	s_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(s_lbl)
	vb.add_child(s_lbl)

	return {"card": card, "value": v_lbl, "sub": s_lbl}


func _build_page_treasury(parent: Control) -> void:
	_page_treasury = VBoxContainer.new()
	_page_treasury.name = "PageYamenTreasury"
	_page_treasury.visible = false
	_page_treasury.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_treasury.add_theme_constant_override("separation", 10)
	parent.add_child(_page_treasury)

	# 1. 四帳並陳總卡列
	var acct_row := HBoxContainer.new()
	acct_row.name = "FourAccountCardsRow"
	acct_row.add_theme_constant_override("separation", 10)
	_page_treasury.add_child(acct_row)

	var c1: Dictionary = _make_acct_card(acct_row, "城池日結專戶（CITY）", "居民日常供需暨物價調節周轉")
	_acct_city_lbl = c1["value"] as Label
	var c2: Dictionary = _make_acct_card(acct_row, "城主私庫（CITY_LORD）", "住宅／工坊雙分部業主結餘")
	_acct_lord_lbl = c2["value"] as Label
	var c3: Dictionary = _make_acct_card(acct_row, "市政公庫（CITY_TREASURY）", "收受港稅・地租・捐輸並支應公建")
	(c3["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 8, true))
	_acct_treasury_lbl = c3["value"] as Label
	_acct_treasury_detail_lbl = c3["sub"] as Label
	var c4: Dictionary = _make_acct_card(acct_row, "轄區政權庫（GOV）", "接收各港月度盈餘上貢")
	_acct_gov_lbl = c4["value"] as Label
	_acct_gov_sub_lbl = c4["sub"] as Label

	# 2. 未設本號商棧提示橫條（未設棧時顯示，附一鍵前往設棧）
	_no_wh_banner = PanelContainer.new()
	_no_wh_banner.name = "YamenNoWarehouseBanner"
	_no_wh_banner.visible = false
	_no_wh_banner.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 8, true))
	_page_treasury.add_child(_no_wh_banner)
	var nw_hb := HBoxContainer.new()
	nw_hb.add_theme_constant_override("separation", 10)
	_no_wh_banner.add_child(nw_hb)
	_no_wh_lbl = Label.new()
	_no_wh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_no_wh_lbl.text = "本港尚未設立本號商棧，須先開立分號商棧方可捐輸公庫與登記參選市長。"
	_no_wh_lbl.add_theme_font_size_override("font_size", 13)
	_no_wh_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	nw_hb.add_child(_no_wh_lbl)

	_btn_go_wh = Button.new()
	_btn_go_wh.name = "BtnGoWarehouse"
	_btn_go_wh.text = "前往商棧開立"
	_btn_go_wh.custom_minimum_size = Vector2(138.0, 32.0)
	_btn_go_wh.add_theme_font_size_override("font_size", 13)
	_tb.style_primary_button(_btn_go_wh, [12, 4], "regular")
	_btn_go_wh.pressed.connect(_on_go_warehouse_pressed)
	nw_hb.add_child(_btn_go_wh)

	# 3. 下段左右雙欄：左「捐輸公庫」｜右「月度盈餘上貢政權」
	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 14)
	_page_treasury.add_child(split)

	var left_card := PanelContainer.new()
	left_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(14, 10, false))
	split.add_child(left_card)
	var left_vb := VBoxContainer.new()
	left_vb.add_theme_constant_override("separation", 10)
	left_card.add_child(left_vb)

	_tb.create_ledger_section_header(left_vb, "本號捐輸市政公庫", "vermilion_red")
	_donate_rule_lbl = Label.new()
	_donate_rule_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_donate_rule_lbl.text = "由本號私庫實銀直入市政公庫（PLAYER -> CITY_TREASURY），立即換算為本港市政貢獻與商號聲望。"
	_donate_rule_lbl.add_theme_font_size_override("font_size", 13)
	_donate_rule_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_donate_rule_lbl)
	left_vb.add_child(_donate_rule_lbl)

	_donate_btns_box = HBoxContainer.new()
	_donate_btns_box.name = "DonateTiersButtonBox"
	_donate_btns_box.add_theme_constant_override("separation", 8)
	left_vb.add_child(_donate_btns_box)

	_donate_confirm_row = HBoxContainer.new()
	_donate_confirm_row.name = "DonateConfirmRow"
	_donate_confirm_row.visible = false
	_donate_confirm_row.add_theme_constant_override("separation", 8)
	left_vb.add_child(_donate_confirm_row)

	_donate_confirm_lbl = Label.new()
	_donate_confirm_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_donate_confirm_lbl.add_theme_font_override("font", _tb.bold_font())
	_donate_confirm_lbl.add_theme_font_size_override("font_size", 13)
	_donate_confirm_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	_tb.apply_bold_numeric_font(_donate_confirm_lbl)
	_donate_confirm_row.add_child(_donate_confirm_lbl)

	_btn_confirm_donate = Button.new()
	_btn_confirm_donate.name = "BtnConfirmDonate"
	_btn_confirm_donate.text = "確認捐輸"
	_btn_confirm_donate.custom_minimum_size = Vector2(110.0, 34.0)
	_btn_confirm_donate.add_theme_font_size_override("font_size", 13)
	_tb.style_primary_button(_btn_confirm_donate, [12, 4], "regular")
	_btn_confirm_donate.pressed.connect(_on_confirm_donate_pressed)
	_donate_confirm_row.add_child(_btn_confirm_donate)

	_btn_cancel_donate = Button.new()
	_btn_cancel_donate.name = "BtnCancelDonate"
	_btn_cancel_donate.text = "取消"
	_btn_cancel_donate.custom_minimum_size = Vector2(72.0, 34.0)
	_btn_cancel_donate.add_theme_font_size_override("font_size", 13)
	_tb.style_secondary_button(_btn_cancel_donate, [10, 4], "regular")
	_btn_cancel_donate.pressed.connect(func() -> void:
		_pending_donate_taels = 0
		refresh()
	)
	_donate_confirm_row.add_child(_btn_cancel_donate)

	_donate_hint_lbl = Label.new()
	_donate_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_donate_hint_lbl.add_theme_font_size_override("font_size", 12)
	_donate_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_donate_hint_lbl)
	left_vb.add_child(_donate_hint_lbl)

	var right_card := PanelContainer.new()
	right_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(14, 10, false))
	split.add_child(right_card)
	var right_vb := VBoxContainer.new()
	right_vb.add_theme_constant_override("separation", 8)
	right_card.add_child(right_vb)

	_tb.create_ledger_section_header(right_vb, "制度化月度盈餘上貢政權（公私分離）", "bronze_gold")
	_tribute_summary_lbl = Label.new()
	_tribute_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tribute_summary_lbl.add_theme_font_size_override("font_size", 13)
	_tribute_summary_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_tribute_summary_lbl)
	right_vb.add_child(_tribute_summary_lbl)

	var trib_hdr := _make_table_header_row(["上貢日期", "受貢政權", "上貢前公庫", "上貢銀額", "餘留公庫"])
	right_vb.add_child(trib_hdr)

	_tribute_empty_lbl = Label.new()
	_tribute_empty_lbl.text = "本港尚無月度盈餘上貢紀錄（結算時公庫高於保留底線始自動上貢）。"
	_tribute_empty_lbl.add_theme_font_size_override("font_size", 12)
	_tribute_empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	right_vb.add_child(_tribute_empty_lbl)

	_tribute_log_rows.clear()
	for i in range(POOL_TRIBUTE_LOGS):
		var row_r: Dictionary = _make_pooled_row(right_vb, i, [175, 110, 120, 110, 120], [false, false, true, true, true])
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
	top_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(14, 10, true))
	_page_election.add_child(top_card)
	var top_hb := HBoxContainer.new()
	top_hb.add_theme_constant_override("separation", 14)
	top_card.add_child(top_hb)

	_mayor_status_lbl = Label.new()
	_mayor_status_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mayor_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_mayor_status_lbl.add_theme_font_size_override("font_size", 13)
	_mayor_status_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_mayor_status_lbl)
	top_hb.add_child(_mayor_status_lbl)

	_prestige_summary_lbl = Label.new()
	_prestige_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_prestige_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prestige_summary_lbl.add_theme_font_size_override("font_size", 13)
	_prestige_summary_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_prestige_summary_lbl)
	top_hb.add_child(_prestige_summary_lbl)

	_btn_register_mayor = Button.new()
	_btn_register_mayor.name = "BtnRegisterMayor"
	_btn_register_mayor.text = "登記參選市長"
	_btn_register_mayor.custom_minimum_size = Vector2(168.0, 38.0)
	_btn_register_mayor.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_register_mayor.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_register_mayor, [12, 4], "regular")
	_btn_register_mayor.pressed.connect(_on_register_mayor_pressed)
	top_hb.add_child(_btn_register_mayor)

	# 2. 下段雙欄：左「本號五項市政貢獻」｜右「真實商號排行與評選公報」
	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 14)
	_page_election.add_child(split)

	var left_card := PanelContainer.new()
	left_card.custom_minimum_size = Vector2(460.0, 0.0)
	left_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(14, 10, false))
	split.add_child(left_card)
	var left_vb := VBoxContainer.new()
	left_vb.add_theme_constant_override("separation", 6)
	left_card.add_child(left_vb)

	_tb.create_ledger_section_header(left_vb, "本號本港市政貢獻五項明細", "vermilion_red")
	left_vb.add_child(_make_table_header_row(["貢獻來源", "實績累計", "折合點數"]))

	_contrib_rows.clear()
	var contrib_items: Array = [
		["don", "公庫私人捐輸"],
		["tax", "在港實繳港稅"],
		["rent", "方案 A 地租"],
		["bldg", "本港自有實業"],
		["proj", "市長任內竣工"],
	]
	for idx in range(contrib_items.size()):
		var pair: Array = contrib_items[idx] as Array
		var key_s: String = String(pair[0])
		var row_c: Dictionary = _make_pooled_row(left_vb, idx, [130, 165, 95], [false, true, true])
		((row_c["labels"] as Array)[0] as Label).text = String(pair[1])
		_contrib_rows[key_s] = row_c

	var tot_rule := ColorRect.new()
	tot_rule.custom_minimum_size = Vector2(0.0, 1.0)
	tot_rule.color = _assets.color_of("ledger_rule")
	left_vb.add_child(tot_rule)

	_contrib_total_lbl = Label.new()
	_contrib_total_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_contrib_total_lbl.add_theme_font_size_override("font_size", 15)
	_contrib_total_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_contrib_total_lbl)
	left_vb.add_child(_contrib_total_lbl)

	_contrib_hint_lbl = Label.new()
	_contrib_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_contrib_hint_lbl.add_theme_font_size_override("font_size", 12)
	_contrib_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_contrib_hint_lbl)
	left_vb.add_child(_contrib_hint_lbl)

	var right_card := PanelContainer.new()
	right_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(14, 10, false))
	split.add_child(right_card)
	var right_vb := VBoxContainer.new()
	right_vb.add_theme_constant_override("separation", 6)
	right_card.add_child(right_vb)

	_tb.create_ledger_section_header(right_vb, "本港參選商號貢獻排行（本號 vs 真實 AI 商號）", "bronze_gold")
	right_vb.add_child(_make_table_header_row(["名次", "商號 / 身分", "捐輸", "稅租", "實業", "總貢獻"]))

	_leaderboard_empty_lbl = Label.new()
	_leaderboard_empty_lbl.text = "尚無商號留存本港市政貢獻紀錄。"
	_leaderboard_empty_lbl.add_theme_font_size_override("font_size", 12)
	_leaderboard_empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	right_vb.add_child(_leaderboard_empty_lbl)

	var lb_scroll := ScrollContainer.new()
	lb_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lb_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vb.add_child(lb_scroll)
	var lb_box := VBoxContainer.new()
	lb_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lb_box.add_theme_constant_override("separation", 2)
	lb_scroll.add_child(lb_box)

	_leaderboard_rows.clear()
	for i in range(POOL_LEADERBOARD_ROWS):
		var lr: Dictionary = _make_pooled_row(lb_box, i, [52, 260, 74, 74, 74, 96], [false, false, true, true, true, true])
		_leaderboard_rows.append(lr)

	_tb.create_ledger_section_header(right_vb, "歷屆市長評選公報", "bronze_gold")
	_elec_logs_empty_lbl = Label.new()
	_elec_logs_empty_lbl.text = "本港尚無市長評選揭曉紀錄。"
	_elec_logs_empty_lbl.add_theme_font_size_override("font_size", 12)
	_elec_logs_empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	right_vb.add_child(_elec_logs_empty_lbl)

	_elec_log_rows.clear()
	for i in range(POOL_ELECTION_LOGS):
		var er: Dictionary = _make_pooled_row(right_vb, i, [175, 250, 96, 110], [false, false, true, true])
		_elec_log_rows.append(er)


func _build_page_governance(parent: Control) -> void:
	_page_governance = VBoxContainer.new()
	_page_governance.name = "PageYamenGovernance"
	_page_governance.visible = false
	_page_governance.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_governance.add_theme_constant_override("separation", 10)
	parent.add_child(_page_governance)

	# 1. 權限橫幅
	var auth_card := PanelContainer.new()
	auth_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 8, true))
	_page_governance.add_child(auth_card)
	_gov_auth_lbl = Label.new()
	_gov_auth_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_gov_auth_lbl.add_theme_font_size_override("font_size", 13)
	_gov_auth_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_gov_auth_lbl)
	auth_card.add_child(_gov_auth_lbl)

	# 2. 政令一：核定本港貿易港稅（0%–5%）
	var tax_card := PanelContainer.new()
	tax_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(14, 10, false))
	_page_governance.add_child(tax_card)
	var tax_vb := VBoxContainer.new()
	tax_vb.add_theme_constant_override("separation", 8)
	tax_card.add_child(tax_vb)

	_tb.create_ledger_section_header(tax_vb, "政令一：核定本港貿易港稅（0%–5%）", "vermilion_red")
	var tax_hb := HBoxContainer.new()
	tax_hb.add_theme_constant_override("separation", 12)
	tax_vb.add_child(tax_hb)

	_tax_status_lbl = Label.new()
	_tax_status_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tax_status_lbl.add_theme_font_size_override("font_size", 14)
	_tax_status_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_bold_numeric_font(_tax_status_lbl)
	tax_hb.add_child(_tax_status_lbl)

	_tax_btns_box = HBoxContainer.new()
	_tax_btns_box.name = "MayorTaxButtonsBox"
	_tax_btns_box.add_theme_constant_override("separation", 6)
	tax_hb.add_child(_tax_btns_box)

	_tax_hint_lbl = Label.new()
	_tax_hint_lbl.add_theme_font_size_override("font_size", 12)
	_tax_hint_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_tb.apply_numeric_font(_tax_hint_lbl)
	tax_vb.add_child(_tax_hint_lbl)

	# 3. 政令二：公庫撥款發起港務大工程
	var proj_card := PanelContainer.new()
	proj_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	proj_card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(14, 10, false))
	_page_governance.add_child(proj_card)
	var proj_vb := VBoxContainer.new()
	proj_vb.add_theme_constant_override("separation", 8)
	proj_card.add_child(proj_vb)

	_btn_view_shipyard_projects = Button.new()
	_btn_view_shipyard_projects.name = "BtnViewShipyardProjects"
	_btn_view_shipyard_projects.text = "前往造船塢檢視工程進度"
	_btn_view_shipyard_projects.custom_minimum_size = Vector2(204.0, 28.0)
	_btn_view_shipyard_projects.add_theme_font_size_override("font_size", 12)
	_tb.style_compact_secondary_button(_btn_view_shipyard_projects, [10, 3])
	_btn_view_shipyard_projects.pressed.connect(func() -> void:
		if not _city_id.is_empty():
			open_shipyard_projects_requested.emit(_city_id)
	)
	_tb.create_ledger_section_header(proj_vb, "政令二：市政公庫撥款發起港務大工程", "bronze_gold", "", _btn_view_shipyard_projects)

	_proj_floor_lbl = Label.new()
	_proj_floor_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_proj_floor_lbl.add_theme_font_size_override("font_size", 13)
	_proj_floor_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_tb.apply_numeric_font(_proj_floor_lbl)
	proj_vb.add_child(_proj_floor_lbl)

	var lock_note := Label.new()
	lock_note.text = "公庫撥款工程僅於公開市場掛出建材急單採購，嚴禁以私人船艙或商棧免稅直投物料。"
	lock_note.add_theme_font_size_override("font_size", 12)
	lock_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	proj_vb.add_child(lock_note)

	_proj_cards_box = HBoxContainer.new()
	_proj_cards_box.name = "YamenTreasuryProjectsBox"
	_proj_cards_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_proj_cards_box.add_theme_constant_override("separation", 12)
	proj_vb.add_child(_proj_cards_box)


func _make_table_header_row(cols: Array) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("ebony_wood")
	sb.content_margin_left = 8.0
	sb.content_margin_right = 8.0
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	p.add_theme_stylebox_override("panel", sb)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	p.add_child(hb)
	for i in range(cols.size()):
		var lbl := Label.new()
		lbl.text = String(cols[i])
		if i == 0 or i == 1:
			lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		else:
			lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			lbl.custom_minimum_size = Vector2(88.0, 0.0)
		lbl.add_theme_font_override("font", _tb.bold_font())
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_text"))
		hb.add_child(lbl)
	return p


func _make_pooled_row(parent: Node, row_idx: int, widths: Array, right_aligns: Array) -> Dictionary:
	var p := PanelContainer.new()
	p.visible = false
	p.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(row_idx, false, 8, 4))
	parent.add_child(p)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	p.add_child(hb)
	var lbls: Array = []
	for i in range(widths.size()):
		var lbl := Label.new()
		var w_px: int = int(widths[i])
		var ra: bool = bool(right_aligns[i])
		if i == 1 and widths.size() >= 5:
			lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		else:
			lbl.custom_minimum_size = Vector2(float(w_px), 0.0)
		lbl.clip_text = true
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if ra else HORIZONTAL_ALIGNMENT_LEFT
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_tb.apply_numeric_font(lbl)
		hb.add_child(lbl)
		lbls.append(lbl)
	return {"panel": p, "labels": lbls, "row_idx": row_idx, "last_hi": false}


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


func close_modal() -> void:
	if not visible:
		return
	visible = false
	_pending_donate_taels = 0
	_pending_project_type = ""
	modal_closed.emit()


func set_active_tab(tab_idx: int) -> void:
	_active_tab = clampi(tab_idx, TAB_TREASURY, TAB_GOVERNANCE)
	_pending_donate_taels = 0
	_pending_project_type = ""
	refresh()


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
		"treasury_badge_label": _treasury_badge_lbl,
		"tax_badge_label": _tax_badge_lbl,
		"silver_badge_label": _silver_badge_lbl,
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
		"project_cards": _project_cards,
		"project_start_buttons": _project_start_buttons,
		"project_confirm_buttons": _project_confirm_buttons,
		"project_cancel_buttons": _project_cancel_buttons,
		"btn_view_shipyard_projects": _btn_view_shipyard_projects,
		"status_label": _status_lbl,
	}


func set_status_message(msg: String, is_ok: bool = true) -> void:
	if _status_lbl == null:
		return
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override(
		"font_color",
		_assets.color_of("profit_green") if is_ok else _assets.color_of("loss_red")
	)


func refresh() -> void:
	if not visible or _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var yd: Dictionary = _session.build_city_yamen_treasury_ui_data(_city_id)
	if yd.is_empty():
		return
	_last_data = yd

	_title_lbl.text = "【%s】市舶司與市政公庫（%s）" % [
		String(yd.get("name_zh", _city_id)),
		String(yd.get("gov_name_zh", "")),
	]
	var is_p_mayor: bool = bool(yd.get("is_player_mayor", false))
	_mayor_badge_lbl.text = "市長：%s" % String(yd.get("governor_display_name", "懸缺"))
	_mayor_badge_lbl.add_theme_color_override(
		"font_color",
		Color(0.62, 0.89, 0.68) if is_p_mayor else _assets.color_of("ebony_header_text")
	)
	_treasury_badge_lbl.text = "公庫 %s" % String(yd.get("treasury_balance_text", "0.00 兩"))
	_tax_badge_lbl.text = "港稅 %s" % String(yd.get("trade_tax_text", "2%"))
	_silver_badge_lbl.text = "庫銀 %s" % String(yd.get("player_silver_text", "0.00 兩"))

	if _last_styled_tab != _active_tab:
		_last_styled_tab = _active_tab
		for idx in range(_tab_buttons.size()):
			var tb: Button = _tab_buttons[idx]
			if idx == _active_tab:
				_tb.style_active_subtab(tb, [12, 5], "regular")
			else:
				_tb.style_inactive_subtab(tb, [12, 5], "regular")

	_page_treasury.visible = (_active_tab == TAB_TREASURY)
	_page_election.visible = (_active_tab == TAB_ELECTION)
	_page_governance.visible = (_active_tab == TAB_GOVERNANCE)

	_render_page_treasury(yd)
	_render_page_election(yd)
	_render_page_governance(yd)


func _render_page_treasury(yd: Dictionary) -> void:
	_acct_city_lbl.text = String(yd.get("city_balance_text", "0.00 兩"))
	_acct_lord_lbl.text = String(yd.get("city_lord_balance_text", "0.00 兩"))
	_acct_treasury_lbl.text = String(yd.get("treasury_balance_text", "0.00 兩"))
	_acct_treasury_detail_lbl.text = "港稅 %s ｜ 地租 %s ｜ 公庫工程 %s ｜ 捐貢淨額 %s" % [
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

	var don_opts: Array = yd.get("donation_options", []) as Array
	var new_dkeys: Array = []
	for d_v in don_opts:
		new_dkeys.append(int((d_v as Dictionary).get("amount_taels", 0)))
	if new_dkeys != _donate_keys:
		for idx in range(_donate_btns_box.get_child_count() - 1, -1, -1):
			var ch: Node = _donate_btns_box.get_child(idx)
			_donate_btns_box.remove_child(ch)
			ch.free()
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
			btn.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(btn)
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
		btn2.text = "捐 %s (+%s點)" % [String(d2.get("amount_text", "")), _session.format_int_comma(pts2)]
		btn2.disabled = not can_d
		var want_st: int = 1 if can_d else 0
		if int(_donate_btn_styles.get(taels2, -1)) != want_st:
			_donate_btn_styles[taels2] = want_st
			if can_d:
				_tb.style_primary_button(btn2, [10, 4], "regular")
			else:
				_tb.style_secondary_button(btn2, [10, 4], "regular")
		if not can_d and first_dis_msg.is_empty():
			first_dis_msg = String(d2.get("disabled_reason", ""))
		if taels2 == _pending_donate_taels and can_d:
			pending_opt = d2

	if _pending_donate_taels > 0 and not pending_opt.is_empty():
		_donate_confirm_row.visible = true
		_donate_confirm_lbl.text = "確認自本號庫銀捐輸 %s 予【%s】公庫（+%s 貢獻點）？" % [
			String(pending_opt.get("amount_text", "")),
			String(yd.get("name_zh", "")),
			_session.format_int_comma(int(pending_opt.get("est_points", 0))),
		]
	else:
		_pending_donate_taels = 0
		_donate_confirm_row.visible = false

	_donate_hint_lbl.text = first_dis_msg if not first_dis_msg.is_empty() else "點選上方捐輸檔位，經二次確認後即時入帳公庫並計入市政貢獻。"

	_tribute_summary_lbl.text = (
		"上貢週期：每 %d 日日結自動執行 ｜ 公庫保留底線：%s ｜ 超額上貢率：%d%%\n"
		+ "距離下次上貢：%d 日 ｜ 本期預估上貢：%s ｜ 本港累計上貢：%s\n"
		+ "公私分離鐵律：公庫依制自動上貢政權，嚴禁以公庫公帑為本號刷取私人聲望。"
	) % [
		int(yd.get("tribute_interval_days", 30)),
		String(yd.get("tribute_reserve_floor_text", "50,000 兩")),
		int(yd.get("tribute_surplus_pct", 10)),
		int(yd.get("days_until_next_tribute", 30)),
		String(yd.get("next_estimated_tribute_text", "0.00 兩")),
		String(yd.get("total_city_tribute_text", "0.00 兩")),
	]

	var t_logs: Array = yd.get("recent_tribute_logs", []) as Array
	_tribute_empty_lbl.visible = t_logs.is_empty()
	for i in range(POOL_TRIBUTE_LOGS):
		var rr: Dictionary = _tribute_log_rows[i]
		var p: PanelContainer = rr["panel"] as PanelContainer
		if i >= t_logs.size():
			p.visible = false
			continue
		p.visible = true
		var tl: Dictionary = t_logs[i] as Dictionary
		var lbls: Array = rr["labels"] as Array
		(lbls[0] as Label).text = String(tl.get("date_text", ""))
		(lbls[1] as Label).text = String(tl.get("gov_name_zh", ""))
		(lbls[2] as Label).text = String(tl.get("treasury_before_text", ""))
		(lbls[3] as Label).text = String(tl.get("tribute_text", ""))
		(lbls[4] as Label).text = String(tl.get("treasury_after_text", ""))


func _render_page_election(yd: Dictionary) -> void:
	var is_p_mayor: bool = bool(yd.get("is_player_mayor", false))
	var gov_disp: String = String(yd.get("governor_display_name", "懸缺"))
	var term: Dictionary = yd.get("mayor_term", {}) as Dictionary
	var elec: Dictionary = yd.get("election", {}) as Dictionary
	var term_txt: String = "尚無現任市長（空缺登記後 %d 日評選揭曉）" % int(yd.get("vacant_election_days", 7))
	if not term.is_empty():
		term_txt = "任期至 %s（尚餘 %d 日 ｜ 任內公建竣工 %d 項）" % [
			String(term.get("term_end_date_text", "")),
			int(term.get("remaining_days", 0)),
			int(term.get("projects_completed", 0)),
		]
	var elec_txt: String = "目前無進行中評選（參選門檻 %s 點，挑戰選期 %d 日）" % [
		_session.format_int_comma(int(yd.get("min_election_points", 50))),
		int(yd.get("challenge_election_days", 14)),
	]
	if bool(elec.get("is_open", false)):
		elec_txt = "評選進行中：尚餘 %d 日揭曉（已登記 %d 方，本號%s）" % [
			int(elec.get("remaining_days", 0)),
			int(elec.get("candidates_count", 0)),
			"已入榜" if bool(elec.get("player_registered", false)) else "未登記",
		]
	_mayor_status_lbl.text = "現任市長：%s\n%s\n%s" % [gov_disp, term_txt, elec_txt]

	var pr: Dictionary = yd.get("prestige", {}) as Dictionary
	var next_pts: int = int(pr.get("next_level_points", -1))
	var next_s: String = (
		"距下一階差 %s 點" % _session.format_int_comma(int(pr.get("points_to_next", 0)))
		if next_pts >= 0 else "已達最高階位"
	)
	var m_cities: PackedStringArray = pr.get("mayor_cities_zh", PackedStringArray()) as PackedStringArray
	_prestige_summary_lbl.text = "本號總聲望：%s（%s 點 ｜ %s）\n現任市長港口：%s" % [
		String(pr.get("display_label", "初涉海貿 (Lv.1)")),
		_session.format_int_comma(int(pr.get("total_points", 0))),
		next_s,
		"、".join(m_cities) if not m_cities.is_empty() else "尚無",
	]

	var can_reg: bool = bool(yd.get("can_register_mayor", false))
	_btn_register_mayor.disabled = not can_reg
	if is_p_mayor:
		_btn_register_mayor.text = "現任本港市長"
	elif bool(elec.get("is_open", false)) and bool(elec.get("player_registered", false)):
		_btn_register_mayor.text = "已登記靜候揭曉"
	else:
		_btn_register_mayor.text = "登記參選市長"
	var reg_st: int = 1 if can_reg else 0
	if _last_reg_style_state != reg_st:
		_last_reg_style_state = reg_st
		if can_reg:
			_tb.style_primary_button(_btn_register_mayor, [12, 4], "regular")
		else:
			_tb.style_secondary_button(_btn_register_mayor, [12, 4], "regular")

	var pc: Dictionary = yd.get("player_contribution", {}) as Dictionary
	var don_row: Dictionary = _contrib_rows["don"]
	((don_row["labels"] as Array)[1] as Label).text = "%s 兩" % _session.format_money_raw(int(pc.get("donations_raw", 0)), 0)
	((don_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("donation_points", 0)))
	((don_row["panel"] as PanelContainer)).visible = true

	var tax_row: Dictionary = _contrib_rows["tax"]
	((tax_row["labels"] as Array)[1] as Label).text = "%s 兩" % _session.format_money_raw(int(pc.get("trade_tax_raw", 0)), 0)
	((tax_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("tax_points", 0)))
	((tax_row["panel"] as PanelContainer)).visible = true

	var rent_row: Dictionary = _contrib_rows["rent"]
	((rent_row["labels"] as Array)[1] as Label).text = "%s 兩" % _session.format_money_raw(int(pc.get("land_rent_raw", 0)), 0)
	((rent_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("land_rent_points", 0)))
	((rent_row["panel"] as PanelContainer)).visible = true

	var bldg_row: Dictionary = _contrib_rows["bldg"]
	((bldg_row["labels"] as Array)[1] as Label).text = "%d 宅 / %d 坊" % [int(pc.get("owned_houses", 0)), int(pc.get("owned_workshops", 0))]
	((bldg_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("building_points", 0)))
	((bldg_row["panel"] as PanelContainer)).visible = true

	var proj_row: Dictionary = _contrib_rows["proj"]
	((proj_row["labels"] as Array)[1] as Label).text = "市長督造"
	((proj_row["labels"] as Array)[2] as Label).text = "%s 點" % _session.format_int_comma(int(pc.get("project_points", 0)))
	((proj_row["panel"] as PanelContainer)).visible = true

	_contrib_total_lbl.text = "本港市政貢獻合計：%s 點" % _session.format_int_comma(int(pc.get("total_points", 0)))
	var reg_dis: String = String(yd.get("register_disabled_reason", ""))
	_contrib_hint_lbl.text = reg_dis if not reg_dis.is_empty() else "本港市政貢獻已達參選門檻，可立即登記角逐本港市長。"

	var lb: Array = yd.get("leaderboard", []) as Array
	_leaderboard_empty_lbl.visible = lb.is_empty()
	for i in range(POOL_LEADERBOARD_ROWS):
		var lr: Dictionary = _leaderboard_rows[i]
		var p: PanelContainer = lr["panel"] as PanelContainer
		if i >= lb.size():
			p.visible = false
			continue
		p.visible = true
		var item: Dictionary = lb[i] as Dictionary
		var want_hi: bool = bool(item.get("is_player", false))
		if bool(lr["last_hi"]) != want_hi:
			lr["last_hi"] = want_hi
			p.add_theme_stylebox_override("panel", _tb.make_zebra_row_style(int(lr["row_idx"]), want_hi, 8, 4))
		var nm_txt: String = String(item.get("display_name", ""))
		if bool(item.get("is_incumbent", false)):
			nm_txt += " [現任市長]"
		var tax_rent_pts: int = int(item.get("tax_points", 0)) + int(item.get("land_rent_points", 0))
		var bldg_proj_pts: int = int(item.get("building_points", 0)) + int(item.get("project_points", 0))
		var lbls: Array = lr["labels"] as Array
		(lbls[0] as Label).text = "第%d" % int(item.get("rank", i + 1))
		(lbls[1] as Label).text = nm_txt
		(lbls[2] as Label).text = _session.format_int_comma(int(item.get("donation_points", 0)))
		(lbls[3] as Label).text = _session.format_int_comma(tax_rent_pts)
		(lbls[4] as Label).text = _session.format_int_comma(bldg_proj_pts)
		(lbls[5] as Label).text = "%s 點" % _session.format_int_comma(int(item.get("total_points", 0)))

	var e_logs: Array = yd.get("recent_election_logs", []) as Array
	_elec_logs_empty_lbl.visible = e_logs.is_empty()
	for j in range(POOL_ELECTION_LOGS):
		var er: Dictionary = _elec_log_rows[j]
		var ep: PanelContainer = er["panel"] as PanelContainer
		if j >= e_logs.size():
			ep.visible = false
			continue
		ep.visible = true
		var el: Dictionary = e_logs[j] as Dictionary
		var elbls: Array = er["labels"] as Array
		(elbls[0] as Label).text = String(el.get("date_text", ""))
		(elbls[1] as Label).text = "%s%s" % [
			String(el.get("winner_name", "")),
			"（屆滿連任評選）" if bool(el.get("is_term_renewal", false)) else "",
		]
		(elbls[2] as Label).text = "%d 方競選" % int(el.get("candidate_count", 0))
		(elbls[3] as Label).text = "%s 點當選" % _session.format_int_comma(int(el.get("winner_points", 0)))


func _render_page_governance(yd: Dictionary) -> void:
	var is_p_mayor: bool = bool(yd.get("is_player_mayor", false))
	var tax_cd_rem: int = int(yd.get("tax_cooldown_remaining_days", 0))
	if is_p_mayor:
		_gov_auth_lbl.text = "市長職權已啟用：本號現為【%s】市長，可核定本港貿易港稅（每 %d 日限調整一次）並代市政公庫撥款發起港務工程。" % [
			String(yd.get("name_zh", "")),
			int(yd.get("tax_cooldown_days", 30)),
		]
		_gov_auth_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
	else:
		_gov_auth_lbl.text = "目前尚無施政權限（現任市長：%s）；請先於分頁二累積市政貢獻並當選市長。" % String(yd.get("governor_display_name", "懸缺"))
		_gov_auth_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))

	_tax_status_lbl.text = "現行貿易港稅：%s ｜ %s" % [
		String(yd.get("trade_tax_text", "2%")),
		("冷卻尚餘 %d 日" % tax_cd_rem) if tax_cd_rem > 0 else "調稅已就緒",
	]

	var tax_opts: Array = yd.get("tax_options", []) as Array
	var new_tkeys: Array = []
	for to_v in tax_opts:
		new_tkeys.append(int((to_v as Dictionary).get("rate_pct", 0)))
	if new_tkeys != _tax_keys:
		for idx in range(_tax_btns_box.get_child_count() - 1, -1, -1):
			var ch: Node = _tax_btns_box.get_child(idx)
			_tax_btns_box.remove_child(ch)
			ch.free()
		_tax_buttons.clear()
		_tax_btn_styles.clear()
		_tax_keys = new_tkeys.duplicate()
		for to_v in tax_opts:
			var pct: int = int((to_v as Dictionary).get("rate_pct", 0))
			var btn := Button.new()
			btn.name = "BtnTaxPct_%d" % pct
			btn.custom_minimum_size = Vector2(78.0, 34.0)
			btn.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(btn)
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
		tb2.text = "%d%% (現行)" % pct2 if is_cur else "%d%%" % pct2
		tb2.disabled = not can_app
		var st_code: int = 2 if is_cur else (1 if can_app else 0)
		if int(_tax_btn_styles.get(pct2, -1)) != st_code:
			_tax_btn_styles[pct2] = st_code
			if is_cur:
				_tb.style_active_subtab(tb2, [10, 4], "regular")
			elif can_app:
				_tb.style_primary_button(tb2, [10, 4], "regular")
			else:
				_tb.style_secondary_button(tb2, [10, 4], "regular")
		if not can_app and not is_cur and first_tax_dis.is_empty():
			first_tax_dis = String(t2.get("disabled_reason", ""))

	_tax_hint_lbl.text = first_tax_dis if not first_tax_dis.is_empty() else "點選目標稅率立即生效（調整後進入 30 日冷卻期）。"

	_proj_floor_lbl.text = "公庫結餘：%s ｜ 撥款後須保留底線：%s ｜ 本次最高可動支餘裕：%s" % [
		String(yd.get("treasury_balance_text", "0.00 兩")),
		String(yd.get("project_reserve_floor_text", "20,000 兩")),
		String(yd.get("treasury_spendable_headroom_text", "0.00 兩")),
	]

	var t_projs: Array = yd.get("treasury_projects", []) as Array
	var new_pkeys: Array = []
	for p_v in t_projs:
		new_pkeys.append(String((p_v as Dictionary).get("project_type", "")))
	if new_pkeys != _proj_keys:
		for idx in range(_proj_cards_box.get_child_count() - 1, -1, -1):
			var ch: Node = _proj_cards_box.get_child(idx)
			_proj_cards_box.remove_child(ch)
			ch.free()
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
			card.size_flags_vertical = Control.SIZE_EXPAND_FILL
			card.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, false))
			_proj_cards_box.add_child(card)
			_project_cards[pt] = card

			var cvb := VBoxContainer.new()
			cvb.add_theme_constant_override("separation", 6)
			card.add_child(cvb)

			var hdr_hb := HBoxContainer.new()
			hdr_hb.add_theme_constant_override("separation", 6)
			cvb.add_child(hdr_hb)
			var ttl := Label.new()
			ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ttl.add_theme_font_override("font", _tb.bold_font())
			ttl.add_theme_font_size_override("font_size", 15)
			ttl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			hdr_hb.add_child(ttl)
			var st_lbl := Label.new()
			st_lbl.add_theme_font_override("font", _tb.bold_font())
			st_lbl.add_theme_font_size_override("font_size", 12)
			hdr_hb.add_child(st_lbl)

			var ben := Label.new()
			ben.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			ben.add_theme_font_size_override("font_size", 12)
			ben.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_tb.apply_numeric_font(ben)
			cvb.add_child(ben)

			var meta := Label.new()
			meta.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			meta.size_flags_vertical = Control.SIZE_EXPAND_FILL
			meta.add_theme_font_size_override("font_size", 12)
			meta.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			_tb.apply_numeric_font(meta)
			cvb.add_child(meta)

			# Action branches (persistent, never destroyed across ticks)
			var box_confirm := VBoxContainer.new()
			box_confirm.add_theme_constant_override("separation", 6)
			cvb.add_child(box_confirm)
			var c_lbl := Label.new()
			c_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			c_lbl.add_theme_font_override("font", _tb.bold_font())
			c_lbl.add_theme_font_size_override("font_size", 12)
			c_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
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
			btn_ok.add_theme_font_size_override("font_size", 13)
			_tb.style_primary_button(btn_ok, [10, 4], "regular")
			var cap_pt_ok: String = pt
			btn_ok.pressed.connect(func() -> void: start_treasury_project(cap_pt_ok))
			c_hb.add_child(btn_ok)
			_project_confirm_buttons[pt] = btn_ok
			var btn_no := Button.new()
			btn_no.name = "BtnCancelTreasuryProj_%s" % pt
			btn_no.text = "取消"
			btn_no.custom_minimum_size = Vector2(72.0, 34.0)
			btn_no.add_theme_font_size_override("font_size", 13)
			_tb.style_secondary_button(btn_no, [10, 4], "regular")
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
			btn_st.add_theme_font_size_override("font_size", 13)
			_tb.apply_bold_numeric_font(btn_st)
			var cap_pt_st: String = pt
			btn_st.pressed.connect(func() -> void:
				_pending_project_type = cap_pt_st
				refresh()
			)
			box_start.add_child(btn_st)
			_project_start_buttons[pt] = btn_st
			var dis_lbl := Label.new()
			dis_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			dis_lbl.add_theme_font_size_override("font_size", 11)
			dis_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			_tb.apply_numeric_font(dis_lbl)
			box_start.add_child(dis_lbl)

			var other_lbl := Label.new()
			other_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			other_lbl.add_theme_font_size_override("font_size", 12)
			_tb.apply_bold_numeric_font(other_lbl)
			cvb.add_child(other_lbl)

			_project_card_caches[pt] = {
				"card": card,
				"ttl": ttl,
				"st_lbl": st_lbl,
				"ben": ben,
				"meta": meta,
				"box_confirm": box_confirm,
				"c_lbl": c_lbl,
				"box_start": box_start,
				"btn_st": btn_st,
				"dis_lbl": dis_lbl,
				"other_lbl": other_lbl,
				"last_hi": false,
				"last_btn_st": -1,
			}

	for p_v2 in t_projs:
		var pr2: Dictionary = p_v2
		var pt2: String = String(pr2.get("project_type", ""))
		var st_s: String = String(pr2.get("status", ""))
		var pc: Dictionary = _project_card_caches[pt2]
		var can_start_t: bool = bool(pr2.get("can_start_treasury", false))
		var is_active_p: bool = (st_s == PortProjects.STATUS_GATHERING_MATERIALS or st_s == PortProjects.STATUS_BUILDING)
		var want_hi: bool = can_start_t or is_active_p
		if bool(pc["last_hi"]) != want_hi:
			pc["last_hi"] = want_hi
			(pc["card"] as PanelContainer).add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(12, 10, want_hi))

		(pc["ttl"] as Label).text = String(pr2.get("display_name_zh", pt2))
		var st_l2: Label = pc["st_lbl"] as Label
		var spon_s: String = String(pr2.get("sponsor_label", ""))
		st_l2.text = "%s（%s）" % [String(pr2.get("status_label", st_s)), spon_s] if not spon_s.is_empty() else String(pr2.get("status_label", st_s))
		var st_col: Color = _assets.color_of("profit_green") if st_s == PortProjects.STATUS_COMPLETED else (_assets.color_of("bronze_dark") if st_s != PortProjects.STATUS_LOCKED_PREREQ else _assets.color_of("secondary_ink"))
		st_l2.add_theme_color_override("font_color", st_col)
		(pc["ben"] as Label).text = String(pr2.get("benefit_summary", ""))

		var mat_parts: PackedStringArray = PackedStringArray()
		for mr_v in (pr2.get("materials", []) as Array):
			var mr: Dictionary = mr_v
			mat_parts.append("%s %s/%s" % [
				String(mr.get("name_zh", "")),
				String(mr.get("received_text", "0")),
				String(mr.get("required_text", "0")),
			])
		(pc["meta"] as Label).text = "工程規費：%s ｜ 工期：%d 天\n扣費後公庫：%s\n建材需求：%s" % [
			String(pr2.get("cash_fee_text", "0.00 兩")),
			int(pr2.get("build_days", 1)),
			String(pr2.get("post_fee_balance_text", "0.00 兩")),
			"、".join(mat_parts),
		]

		var is_avail: bool = (st_s == PortProjects.STATUS_AVAILABLE)
		var show_confirm: bool = is_avail and can_start_t and _pending_project_type == pt2
		var show_start: bool = is_avail and not show_confirm
		(pc["box_confirm"] as VBoxContainer).visible = show_confirm
		(pc["box_start"] as VBoxContainer).visible = show_start
		(pc["other_lbl"] as Label).visible = not is_avail

		if show_confirm:
			(pc["c_lbl"] as Label).text = "確認代公庫撥款 %s 立項？（僅走公開市場急單採購，禁私人直投）" % String(pr2.get("cash_fee_text", ""))
		elif show_start:
			var btn_s2: Button = pc["btn_st"] as Button
			btn_s2.text = "公庫撥款立項（%s）" % String(pr2.get("cash_fee_text", ""))
			btn_s2.disabled = not can_start_t
			var want_bs: int = 1 if can_start_t else 0
			if int(pc["last_btn_st"]) != want_bs:
				pc["last_btn_st"] = want_bs
				if can_start_t:
					_tb.style_primary_button(btn_s2, [10, 4], "regular")
				else:
					_tb.style_secondary_button(btn_s2, [10, 4], "regular")
			var dis_r2: String = String(pr2.get("treasury_disabled_reason", ""))
			var dis_l2: Label = pc["dis_lbl"] as Label
			dis_l2.visible = not can_start_t and not dis_r2.is_empty()
			dis_l2.text = dis_r2
		else:
			var ol: Label = pc["other_lbl"] as Label
			if st_s == PortProjects.STATUS_LOCKED_PREREQ:
				ol.text = String(pr2.get("locked_reason", "前置條件未滿"))
				ol.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			elif st_s == PortProjects.STATUS_GATHERING_MATERIALS:
				ol.text = "正在籌集建材（%s）— %s" % [
					"公開採購中，禁私人免稅直投" if bool(pr2.get("is_treasury_funded", false)) else "私人捐資工地",
					spon_s,
				]
				ol.add_theme_color_override("font_color", _assets.color_of("bronze_dark"))
			elif st_s == PortProjects.STATUS_BUILDING:
				ol.text = "工地施工倒數：尚餘 %d / %d 天竣工" % [
					int(pr2.get("remaining_build_days", 0)),
					int(pr2.get("build_days", 1)),
				]
				ol.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
			else:
				ol.text = "工程已竣工並永久生效"
				ol.add_theme_color_override("font_color", _assets.color_of("profit_green"))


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
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res


func register_mayor_election() -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_register_mayor_election(_city_id)
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res


func set_trade_tax_rate(rate_pct: int) -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "NotReady"}
	var res: Dictionary = _session.execute_mayor_set_trade_tax_rate(_city_id, rate_pct)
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
	var msg: String = String(res.get("message", res.get("error", "")))
	set_status_message(msg, bool(res.get("ok", false)))
	refresh()
	world_state_mutated.emit(msg)
	return res
