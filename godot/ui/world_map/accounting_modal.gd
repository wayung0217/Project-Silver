extends Control
## G8D / G34B「本號大帳房財務總冊 2.0」（x=40, y=80, w=1480, h=960）：
## 1. 四大主分頁：
##    - 分頁 0【本號財務】：常駐子分頁（總覽與走勢／財務報表／業務細項／地區生意）＋期間切換（近 30 日／近 1 年／開局至今）；
##    - 分頁 1【商情私簿】：掛載共用 MacroStatsTableView（私簿 8 欄含港口勾選框與快捷篩選，串接 build_filtered_private_intel_view）；
##    - 分頁 2【天下商號榜】：玩家本號與 22 家同行商號對標排行；
##    - 分頁 3【海疆港誌】：14 欄單一語意海疆港誌（含實質港稅與貧民／中產／富戶人口拆分）。
## 2. 全程零 UIBeadGauge、零盒中盒、零大型裸 StyleBoxFlat、素雅宣紙底框（僅歷史走勢圖使用紅格紙例外二）、16px 捲軸軌道、零黑名單符號。
## 3. 全動態列表採 M7-3 物件池原地更新，絕不跨 Tick _clear_children() / queue_free()。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIIncomeStatement = preload("res://ui/components/ui_income_statement.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const MacroStatsTableView = preload("res://ui/world_map/macro_stats_table_view.gd")
const PriceTrendChart = preload("res://ui/world_map/price_trend_chart.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")

signal modal_closed()
signal port_focus_requested(city_id: String)

const TAB_OVERVIEW: int = 0
const TAB_PLAYER: int = TAB_OVERVIEW
const TAB_FINANCE: int = TAB_OVERVIEW
const TAB_PRIVATE_INTEL: int = 1
const TAB_MERCHANTS: int = 2
const TAB_GAZETTE: int = 3
const TAB_MARKET_SHARE: int = 4

const TAB_LABELS: PackedStringArray = [
	"本號財務",
	"商情私簿",
	"天下商號榜",
	"海疆港誌",
	"貨殖市佔",
]

const MS_ROW_COUNT: int = 20
const MS_ROW_H: float = 42.0
const MS_EMPTY_VIGNETTE_KEY: String = "UI_Empty_Vignette_AbacusLedger"
const MS_EMPTY_VIGNETTE_SIZE: float = 104.0
const MS_SEAL_TOP_SIZE: float = 44.0
const MS_SEAL_ROW_SIZE: float = 24.0
const MS_DEFAULT_TITLE: String = "白身商賈"
const MS_SEAL_KEYS: Dictionary = {
	"city": "UI_Seal_Monopoly_City",
	"circle": "UI_Seal_Monopoly_Circle",
	"world": "UI_Seal_Monopoly_World",
}
const MS_COLUMNS: Array = [
	["貨品", 140, false, ""],
	["本號天下市佔", 160, true, ""],
	["單城最高", 140, true, ""],
	["商圈最高", 140, true, ""],
	["最高尊號", 230, false, ""],
	["主要領跑者", 260, false, ""],
]

const FIN_SUB_OVERVIEW: int = 0
const FIN_SUB_STATEMENTS: int = 1
const FIN_SUB_DETAILS: int = 2
const FIN_SUB_REGIONAL: int = 3

const FIN_SUB_LABELS: PackedStringArray = [
	"總覽與走勢",
	"財務報表",
	"業務細項",
	"地區生意",
]

const FIN_PERIOD_IDS: Array = [
	Accounting.PERIOD_DAYS_30,
	Accounting.PERIOD_DAYS_360,
	Accounting.PERIOD_ALL_TIME,
]
const FIN_PERIOD_LABELS: PackedStringArray = ["近 30 日", "近 1 年", "開局至今"]

const FIN_METRICS: Array = [
	{"id": "total_net_worth_raw", "label": "總身家", "decimals": 2, "unit": "兩", "allow_neg": true, "line": Color("#2B2623"), "node": Color("#9C7A44")},
	{"id": "daily_revenue_raw", "label": "營業收入", "decimals": 2, "unit": "兩", "allow_neg": false, "line": Color("#6E5229"), "node": Color("#9C7A44")},
	{"id": "daily_net_profit_raw", "label": "營業淨利", "decimals": 2, "unit": "兩", "allow_neg": true, "line": Color("#1F5E46"), "node": Color("#26593C")},
	{"id": "ship_count", "label": "艦船數", "decimals": 0, "unit": "艘", "allow_neg": false, "line": Color("#3A556E"), "node": Color("#5B7894")},
	{"id": "workshop_count", "label": "工坊數", "decimals": 0, "unit": "座", "allow_neg": false, "line": Color("#8A5428"), "node": Color("#B07640")},
	{"id": "housing_count", "label": "民居數", "decimals": 0, "unit": "棟", "allow_neg": false, "line": Color("#6C3B4E"), "node": Color("#935A70")},
]

const DET_MODE_FLEET: int = 0
const DET_MODE_WORKSHOP: int = 1
const DET_MODE_HOUSING: int = 2
const DET_MODE_LABELS: PackedStringArray = ["船隊表現", "工坊群組", "民居物業"]

const REG_SORT_NET: String = "net"
const REG_SORT_REV: String = "rev"
const REG_SORT_ASSET: String = "asset"
const REG_SORT_IDS: Array = [REG_SORT_NET, REG_SORT_REV, REG_SORT_ASSET]
const REG_SORT_LABELS: PackedStringArray = ["期內淨利", "期內收入", "據點資產"]

const DIVISION_ORDER: Array = [
	{"id": Accounting.DIVISION_FLEET, "label": "船隊貿易"},
	{"id": Accounting.DIVISION_WORKSHOP, "label": "實業工坊"},
	{"id": Accounting.DIVISION_HOUSING, "label": "民居租賃"},
	{"id": Accounting.DIVISION_WAREHOUSE_OTHER, "label": "商棧與其他"},
]

const FRAME_MARGIN_PX: int = 36
const MONEY_DECIMALS: int = 2
const PLAYER_ROW_H: float = 40.0
const PLAYER_ROW_SEP: float = 0.0
const RANK_SCROLL_GUTTER_PX: int = 16
const RANK_SCROLL_MIN_H_PX: float = 160.0
const SORT_BAR_ITEM_MIN_W_PX: int = 112
const SORT_ARROW_ICON_PX: int = 12
const PERIOD_BAR_ITEM_MIN_W_PX: int = 212
const RANK_ROW_DIV_H: float = 10.0
const TABLE_CARD_PAD_TOP_PX: int = 4
const TABLE_CARD_PAD_SIDE_PX: int = 8
const TABLE_CARD_PAD_BOTTOM_PX: int = 6
const MERCHANT_ROW_COUNT_HINT: int = 32
const GAZETTE_ROW_COUNT_HINT: int = 18
const INTERACTIVE_FONT_MIN_PX: int = 14

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_PROFIT := Color("#26593C")
const INK_LOSS := Color("#8E261E")
const INK_BRONZE := Color("#6E5229")
const CARD_KPI_TINT := Color(0.95, 0.93, 0.89, 1.0)
const PLAYER_ROW_BG := Color(0.557, 0.149, 0.118, 0.11)

const MERCHANT_PERIOD_IDS: Array = [GameSession.MERCHANT_PERIOD_YEAR, GameSession.MERCHANT_PERIOD_ALL]
const MERCHANT_PERIOD_LABELS: Array = ["近 1 年（360 日）", "開局至今（累計）"]
const MERCHANT_SORT_IDS: Array = [
	GameSession.MERCHANT_SORT_WEALTH, GameSession.MERCHANT_SORT_REVENUE, GameSession.MERCHANT_SORT_NET,
	GameSession.MERCHANT_SORT_FLEET, GameSession.MERCHANT_SORT_ASSETS,
]
const MERCHANT_SORT_LABELS: Array = ["總身家", "營業收入", "營業淨利", "船隊規模", "據點實業"]
const GAZETTE_SORT_IDS: Array = [
	GameSession.GAZETTE_SORT_POP_TOTAL,
	GameSession.GAZETTE_SORT_POP_POOR,
	GameSession.GAZETTE_SORT_POP_MIDDLE,
	GameSession.GAZETTE_SORT_POP_RICH,
	GameSession.GAZETTE_SORT_TAX_ASC,
	GameSession.GAZETTE_SORT_NAME,
]
const GAZETTE_SORT_LABELS: Array = ["總人口", "貧民", "中產", "富戶", "實質港稅", "港名"]

const MERCHANT_COLUMNS: Array = [
	["名次", 52, true, ""],
	["商號名稱", 196, false, ""],
	["主港", 120, false, ""],
	["總資產", 196, true, ""],
	["船隊規模", 132, true, ""],
	["貨棧數", 84, true, "UI_Icon_City_Warehouse"],
	["工坊數", 84, true, "UI_Icon_Building_Workshop"],
	["民居數", 84, true, "UI_Icon_Building_Housing"],
	["近月盈虧", 156, true, ""],
]
const MERCHANT_WEALTH_COL: int = 3
const MERCHANT_COUNT_COL_START: int = 5
const MERCHANT_COUNT_COL_END: int = 7
const MERCHANT_NET_COL: int = 8
const MERCHANT_ROW_H: float = 42.0
const MERCHANT_WEALTH_BASIS_NOTE: String = "總資產口徑：流動資金（現銀加存貨）加在建預付，加船隊與實業固定資產"

## 海疆港誌 14 欄（單一語意、零斜線、移除急單、補回實質港稅與貧民／中產／富戶拆分；總比例 1090，於 1440px 與 1920px 皆寬裕零截斷）
const GAZETTE_COLUMNS: Array = [
	["港口", 84, false],
	["政權", 80, false],
	["商圈", 72, false],
	["水深", 48, false],
	["船塢", 48, false],
	["規模", 58, false],
	["實質港稅", 68, true],
	["總人口", 74, true],
	["貧民", 68, true],
	["中產", 68, true],
	["精英與富戶", 84, true],
	["本號據點", 112, false],
	["情報時效", 124, false],
	["距母港", 122, true],
]
const GAZETTE_NAME_COL: int = 0
const GAZETTE_POLITY_COL: int = 1
const GAZETTE_CIRCLE_COL: int = 2
const GAZETTE_DEPTH_COL: int = 3
const GAZETTE_SHIPYARD_COL: int = 4
const GAZETTE_SCALE_COL: int = 5
const GAZETTE_TAX_COL: int = 6
const GAZETTE_POP_TOTAL_COL: int = 7
const GAZETTE_POP_POOR_COL: int = 8
const GAZETTE_POP_MIDDLE_COL: int = 9
const GAZETTE_POP_RICH_COL: int = 10
const GAZETTE_BRANCH_COL: int = 11
const GAZETTE_AGE_COL: int = 12
const GAZETTE_DIST_ACTION_COL: int = 13

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null
var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _main_tab_bar: UITabBar = null

var _active_tab: int = TAB_OVERVIEW
var _fin_subtab: int = FIN_SUB_OVERVIEW
var _fin_period_id: String = Accounting.PERIOD_DAYS_30
var _fin_metric_id: String = "total_net_worth_raw"
var _det_mode: int = DET_MODE_FLEET
var _reg_sort_id: String = REG_SORT_NET

var _last_report_data: Dictionary = {}
var _last_fin2_data: Dictionary = {}
var _rendered_counts: Dictionary = {
	"player_rows": 0,
	"tab_count": 5,
}

var _title_label: Label = null
var _date_label: Label = null
var _tab_buttons: Array = []

# ── 共用 StyleBox（零大型裸 StyleBoxFlat）──
var _row_sb_empty: StyleBoxEmpty = null
var _row_sb_player: StyleBoxFlat = null
var _chip_sb_norm: StyleBoxTexture = null
var _chip_sb_hov: StyleBoxTexture = null
var _chip_sb_act: StyleBoxTexture = null

# ── 分頁 0：本號財務（4 子分頁 + 期間）──
var _page_finance: VBoxContainer = null
var _fin_sub_bar: UITabBar = null
var _fin_period_bar: UITabBar = null

# 子分頁 0：總覽與走勢
var _sub_overview: VBoxContainer = null
var _ov_kpi_cards: Array = []
var _ov_metric_btns: Array = []
var _ov_chart_title_lbl: Label = null
var _ov_chart: PriceTrendChart = null
var _ov_chart_summary_lbl: Label = null

# 子分頁 1：財務報表
var _sub_statements: HBoxContainer = null
var _stmt_title_lbl: Label = null
var _income_stmt: UIIncomeStatement = null
var _non_op_note_lbl: Label = null
var _div_row_pool: Array = []
var _div_total_row: Dictionary = {}
var _asset_cells: Array = []

# 子分頁 2：業務細項
var _sub_details: VBoxContainer = null
var _det_switch_btns: Array = []
var _det_kpi_cards: Array = []
var _det_fleet_box: VBoxContainer = null
var _det_ws_box: VBoxContainer = null
var _det_house_box: VBoxContainer = null
var _det_fleet_pool: Array = []
var _det_fleet_empty: Label = null
var _det_ws_pool: Array = []
var _det_ws_empty: Label = null
var _det_house_pool: Array = []
var _det_house_empty: Label = null

# 子分頁 3：地區生意
var _sub_regional: VBoxContainer = null
var _reg_sort_bar: UITabBar = null
var _reg_kpi_cards: Array = []
var _reg_rows_vbox: VBoxContainer = null
var _reg_row_pool: Array = []
var _reg_empty_lbl: Label = null
var _reg_shared_row: Dictionary = {}
var _reg_total_row: Dictionary = {}
var _stmt_ratio_cards: Array = []
var _stmt_exp_bars: Array = []
var _stmt_asset_bars: Array = []

# ── 分頁 1：商情私簿 ──
var _page_private_intel: VBoxContainer = null
var _private_intel_table: MacroStatsTableView = null

# ── 分頁 2：天下商號榜 ──
var _page_merchants: VBoxContainer = null
var _merchant_rank_lbl: Label = null
var _merchant_note_lbl: Label = null
var _merchant_period_bar: UITabBar = null
var _merchant_sort_bar: UITabBar = null
var _merchant_period_id: String = GameSession.MERCHANT_PERIOD_YEAR
var _merchant_sort_key: String = GameSession.MERCHANT_SORT_WEALTH
var _merchant_rows: Array = []
var _merchant_pinned_div: UIInkDivider = null
var _merchant_pinned_row: Dictionary = {}
var _merchant_kpi_cards: Array = []

# ── 分頁 3：海疆港誌 ──
var _page_gazette: VBoxContainer = null
var _gazette_summary_lbl: Label = null
var _gazette_sort_bar: UITabBar = null
var _gazette_sort_key: String = GameSession.GAZETTE_SORT_POP_TOTAL
var _gazette_rows: Array = []

# ── 分頁 4：貨殖市佔 ──
var _page_market_share: VBoxContainer = null
var _ms_seal_icon: TextureRect = null
var _ms_title_lbl: Label = null
var _ms_title_sub_lbl: Label = null
var _ms_explored_lbl: Label = null
var _ms_world_state_lbl: Label = null
var _ms_empty_box: HBoxContainer = null
var _ms_empty_div: UIInkDivider = null
var _ms_rows: Array = []
var _ms_last_data: Dictionary = {}


func setup(session: GameSession, assets: AssetProvider, themes: ThemeBuilder) -> void:
	_session = session
	_assets = assets
	_themes = themes
	_row_sb_empty = StyleBoxEmpty.new()
	_row_sb_empty.content_margin_left = 8.0
	_row_sb_empty.content_margin_right = 8.0
	_row_sb_empty.content_margin_top = 3.0
	_row_sb_empty.content_margin_bottom = 3.0

	# 本號高亮列 alpha = 0.11 (< 120/255，不會觸發 flat 色塊警報)
	_row_sb_player = StyleBoxFlat.new()
	_row_sb_player.bg_color = PLAYER_ROW_BG
	_row_sb_player.border_color = Color(0.557, 0.149, 0.118, 0.65)
	_row_sb_player.border_width_top = 1
	_row_sb_player.border_width_bottom = 1
	_row_sb_player.content_margin_left = 8.0
	_row_sb_player.content_margin_right = 8.0
	_row_sb_player.content_margin_top = 3.0
	_row_sb_player.content_margin_bottom = 3.0

	_chip_sb_norm = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [8, 8, 3, 3], Color(0.95, 0.93, 0.90, 1.0))
	_chip_sb_hov = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [8, 8, 3, 3], Color(1.10, 1.08, 1.04, 1.0))
	_chip_sb_act = _assets.build_configured_stylebox("UI_Tab_Active_Bronze", [8, 8, 3, 3], Color(0.96, 0.92, 0.85, 1.0))

	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "ModalBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.accounting_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 40)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 80)) - top_h))
	var fw: float = float(int(rcfg.get("w", 1480)))
	var fh: float = float(int(rcfg.get("h", 960)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "ModalFramePanel"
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

	var root_vbox := VBoxContainer.new()
	root_vbox.name = "AccountingRootVBox"
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 8)
	_frame_panel.add_child(root_vbox)

	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _themes, "帳房財務總冊", "嘉靖紀年", true, false)
	_plaque.close_requested.connect(close_modal)
	root_vbox.add_child(_plaque)
	_title_label = _plaque.get_title_label()
	_date_label = _plaque.get_subtitle_label()
	_themes.apply_numeric_font(_date_label)

	var close_btn: Button = _plaque.get_close_button()
	if close_btn != null:
		close_btn.name = "BtnCloseModal"
		close_btn.tooltip_text = "關閉（Esc 或右鍵）"

	var hdr_row: HBoxContainer = _plaque.get_header_row()
	if hdr_row != null:
		var ledger_tex: Texture2D = _assets.get_scaled_icon_texture("UI_Icon_HUD_Ledger", 24)
		if ledger_tex != null:
			var ledger_ico := TextureRect.new()
			ledger_ico.name = "PlaqueLedgerIcon"
			ledger_ico.texture = ledger_tex
			ledger_ico.custom_minimum_size = Vector2(24.0, 24.0)
			ledger_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ledger_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			ledger_ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			ledger_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
			ledger_ico.add_to_group("ui_decorative")
			hdr_row.add_child(ledger_ico)
			hdr_row.move_child(ledger_ico, 0)

	# 4 主分頁青銅凸牌／胡桃木凹槽
	_main_tab_bar = UITabBar.new()
	_main_tab_bar.name = "AccountingMainTabBar"
	var items: Array = []
	for i in range(TAB_LABELS.size()):
		items.append({"id": str(i), "label": TAB_LABELS[i]})
	_main_tab_bar.setup(_assets, _themes, items, TAB_OVERVIEW, false, 40)
	_main_tab_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_active_tab(idx))
	root_vbox.add_child(_main_tab_bar)

	_tab_buttons = []
	var tbs: Array[Button] = _main_tab_bar.get_buttons()
	for i in range(tbs.size()):
		tbs[i].name = "BtnAccountingTab_%d" % i
		_tab_buttons.append(tbs[i])

	var div := UIInkDivider.new()
	div.setup(_assets, 6, 1)
	root_vbox.add_child(div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_child(body_stack)

	_build_page_finance(body_stack)
	_build_page_private_intel(body_stack)
	_build_page_merchants(body_stack)
	_build_page_gazette(body_stack)
	_build_page_market_share(body_stack)


# ──────────────────────────────────────────────────────────────────────
# 通用小工具
# ──────────────────────────────────────────────────────────────────────

func _div_round_i64(num: int, den: int) -> int:
	if den <= 0:
		return 0
	var neg: bool = num < 0
	var abs_n: int = absi(num)
	var q: int = (abs_n + (den / 2)) / den
	return -q if neg else q


func _profit_color(raw_val: int) -> Color:
	if raw_val > 0:
		return INK_PROFIT
	if raw_val < 0:
		return INK_LOSS
	return INK_DARK


func _sanitize_fleet_label(raw_lbl: String) -> String:
	if raw_lbl.begins_with("player_fleet_"):
		var suffix: String = raw_lbl.substr("player_fleet_".length())
		if suffix.is_valid_int():
			return "第 %d 船隊" % int(suffix)
		return "本號船隊"
	return raw_lbl


func _is_player_owner(oa: Array, p_ref: Array) -> bool:
	if oa.size() < 2 or p_ref.size() < 2:
		return false
	return String(oa[0]) == String(p_ref[0]) and String(oa[1]) == String(p_ref[1])


func _elapsed_days_for_period(period_id: String) -> int:
	if _session == null or _session.world() == null:
		return 1
	var elapsed: int = maxi(1, _session.world().current_day() + 1)
	if period_id == Accounting.PERIOD_DAYS_30:
		return mini(30, elapsed)
	if period_id == Accounting.PERIOD_DAYS_360:
		return mini(360, elapsed)
	return elapsed


func _make_section_title(parent: Node, txt: String, tip: String = "") -> Label:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_override("font", _themes.bold_font())
	l.add_theme_font_size_override("font_size", 15)
	l.add_theme_color_override("font_color", INK_DARK)
	if not tip.is_empty():
		l.tooltip_text = tip
		l.mouse_filter = Control.MOUSE_FILTER_STOP
	parent.add_child(l)
	var d := UIInkDivider.new()
	d.setup(_assets, 6, 1)
	parent.add_child(d)
	return l


func _make_cell(text_val: String, width_px: int, right_align: bool, col_override: Variant = null, bold: bool = false, is_header: bool = false, font_px: int = 13) -> Label:
	var lbl := Label.new()
	lbl.text = text_val
	lbl.custom_minimum_size = Vector2(float(width_px), 24.0)
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.size_flags_stretch_ratio = float(width_px)
	lbl.clip_text = true
	lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if right_align else HORIZONTAL_ALIGNMENT_LEFT
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.add_theme_font_size_override("font_size", font_px)
	if right_align and not is_header:
		if bold:
			_themes.apply_bold_numeric_font(lbl)
		else:
			_themes.apply_numeric_font(lbl)
	elif bold or is_header:
		lbl.add_theme_font_override("font", _themes.bold_font())
	if col_override is Color:
		lbl.add_theme_color_override("font_color", col_override as Color)
	else:
		lbl.add_theme_color_override("font_color", INK_DARK)
	return lbl


func _make_flat_row_wrap(cells: Array, min_h: float, sep_px: int = 8, divider_weight: int = 1, divider_alpha: float = 0.35) -> Dictionary:
	var wrap := VBoxContainer.new()
	wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_theme_constant_override("separation", 0)

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if min_h > 0.0:
		panel.custom_minimum_size = Vector2(0.0, min_h)
	panel.add_theme_stylebox_override("panel", _row_sb_empty)
	wrap.add_child(panel)

	var hb := HBoxContainer.new()
	hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_theme_constant_override("separation", sep_px)
	panel.add_child(hb)
	for c in cells:
		hb.add_child(c as Control)

	var dv: UIInkDivider = null
	if divider_weight > 0:
		dv = UIInkDivider.new()
		dv.setup(_assets, 2, divider_weight)
		dv.modulate = Color(1.0, 1.0, 1.0, divider_alpha)
		wrap.add_child(dv)

	return {"wrap": wrap, "panel": panel, "hbox": hb, "cells": cells, "divider": dv, "kind": "row"}


func _make_kpi_card_slot(grid: GridContainer, title_txt: String, tooltip_txt: String = "") -> Dictionary:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(14, 10, CARD_KPI_TINT))
	if not tooltip_txt.is_empty():
		card.tooltip_text = tooltip_txt
	grid.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 3)
	card.add_child(vb)

	var t_lbl := Label.new()
	t_lbl.text = title_txt
	t_lbl.add_theme_font_size_override("font_size", 12)
	t_lbl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(t_lbl)

	var v_lbl := Label.new()
	v_lbl.text = GameSession.NO_VALUE_DASH
	_themes.apply_bold_numeric_font(v_lbl)
	v_lbl.add_theme_font_size_override("font_size", 18)
	v_lbl.add_theme_color_override("font_color", INK_DARK)
	v_lbl.clip_text = true
	vb.add_child(v_lbl)

	var s_lbl := Label.new()
	s_lbl.text = ""
	s_lbl.add_theme_font_size_override("font_size", 12)
	s_lbl.add_theme_color_override("font_color", INK_SUB)
	s_lbl.clip_text = true
	_themes.apply_numeric_font(s_lbl)
	vb.add_child(s_lbl)

	return {"card": card, "title": t_lbl, "val": v_lbl, "sub": s_lbl}


func _make_chip_button(label_txt: String, on_press: Callable) -> Button:
	var btn := Button.new()
	btn.text = label_txt
	btn.custom_minimum_size = Vector2(0.0, 28.0)
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", 14)
	btn.add_theme_constant_override("outline_size", 0)
	UIMotion.attach_button_feedback(btn)
	btn.pressed.connect(on_press)
	_set_chip_active(btn, false)
	return btn


func _set_chip_active(btn: Button, is_act: bool) -> void:
	var act_fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB"))
	var inact_fg: Color = _assets.color_of("wood_well_text", Color("#EDE4D3"))
	btn.add_theme_stylebox_override("normal", _chip_sb_act if is_act else _chip_sb_norm)
	btn.add_theme_stylebox_override("hover", _chip_sb_act if is_act else _chip_sb_hov)
	btn.add_theme_stylebox_override("pressed", _chip_sb_act)
	btn.add_theme_color_override("font_color", act_fg if is_act else inact_fg)
	btn.add_theme_color_override("font_hover_color", act_fg)
	btn.add_theme_color_override("font_pressed_color", act_fg)


func _make_inset_body(card: UIPaperGridFrame) -> VBoxContainer:
	var mc := MarginContainer.new()
	mc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mc.add_theme_constant_override("margin_left", TABLE_CARD_PAD_SIDE_PX)
	mc.add_theme_constant_override("margin_right", TABLE_CARD_PAD_SIDE_PX)
	card.body_container().add_child(mc)
	var inner := VBoxContainer.new()
	inner.size_flags_vertical = Control.SIZE_EXPAND_FILL
	inner.add_theme_constant_override("separation", 4)
	mc.add_child(inner)
	return inner


func _make_pad(h_px: int) -> Control:
	var pad := Control.new()
	pad.custom_minimum_size = Vector2(0.0, float(h_px))
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return pad


func _add_header_gutter(hb: HBoxContainer) -> void:
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(float(RANK_SCROLL_GUTTER_PX), 0.0)
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_child(spacer)


func _make_scroll_box(parent: Control, scroll_name: String, row_sep: int = 0) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.name = scroll_name
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(0.0, RANK_SCROLL_MIN_H_PX)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	parent.add_child(scroll)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", row_sep)
	_themes.wrap_scroll_content(scroll, box, RANK_SCROLL_GUTTER_PX)
	return box


func _make_rank_scroll(parent: Control, scroll_name: String, row_h: float = PLAYER_ROW_H) -> VBoxContainer:
	var holder := VBoxContainer.new()
	holder.name = scroll_name + "Holder"
	holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	holder.add_theme_constant_override("separation", 0)
	parent.add_child(holder)
	var scroll := ScrollContainer.new()
	scroll.name = scroll_name
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(0.0, RANK_SCROLL_MIN_H_PX)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	holder.add_child(scroll)
	var snap_pad := Control.new()
	snap_pad.name = scroll_name + "SnapPad"
	snap_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	snap_pad.size_flags_vertical = Control.SIZE_SHRINK_END
	snap_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(snap_pad)
	holder.resized.connect(_snap_rank_scroll_height.bind(holder, snap_pad, row_h))
	_snap_rank_scroll_height.call_deferred(holder, snap_pad, row_h)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", int(PLAYER_ROW_SEP))
	_themes.wrap_scroll_content(scroll, box, RANK_SCROLL_GUTTER_PX)
	return box


func _snap_rank_scroll_height(holder: VBoxContainer, snap_pad: Control, row_h: float = PLAYER_ROW_H) -> void:
	if holder == null or snap_pad == null or not is_instance_valid(holder) or not is_instance_valid(snap_pad):
		return
	var avail: float = floorf(holder.size.y)
	if avail <= RANK_SCROLL_MIN_H_PX:
		snap_pad.custom_minimum_size.y = 0.0
		return
	var pitch: float = row_h + PLAYER_ROW_SEP
	var full_rows: int = maxi(1, int(floorf((avail + PLAYER_ROW_SEP) / pitch)))
	var target_h: float = float(full_rows) * pitch - PLAYER_ROW_SEP
	snap_pad.custom_minimum_size.y = maxf(0.0, avail - target_h)


# ──────────────────────────────────────────────────────────────────────
# 分頁 0：本號財務（Grand Ledger 2.0）
# ──────────────────────────────────────────────────────────────────────

func _build_page_finance(parent: Control) -> void:
	_page_finance = VBoxContainer.new()
	_page_finance.name = "PagePlayerFinance"
	_page_finance.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_finance.add_theme_constant_override("separation", 10)
	parent.add_child(_page_finance)

	# 常駐子導覽列：左 4 子分頁、右 3 期間
	var sub_bar := HBoxContainer.new()
	sub_bar.name = "FinanceSubBar"
	sub_bar.add_theme_constant_override("separation", 12)
	_page_finance.add_child(sub_bar)

	_fin_sub_bar = UITabBar.new()
	_fin_sub_bar.name = "FinanceSubTabBar"
	var sub_items: Array = []
	for i in range(FIN_SUB_LABELS.size()):
		sub_items.append({"id": str(i), "label": FIN_SUB_LABELS[i]})
	_fin_sub_bar.custom_minimum_size = Vector2(468.0, 32.0)
	_fin_sub_bar.setup(_assets, _themes, sub_items, _fin_subtab, true, 32, 12)
	_fin_sub_bar.tab_changed.connect(func(idx: int, _tid: String) -> void: set_finance_subtab(idx))
	sub_bar.add_child(_fin_sub_bar)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sub_bar.add_child(spacer)

	_fin_period_bar = UITabBar.new()
	_fin_period_bar.name = "FinancePeriodTabBar"
	var p_items: Array = []
	for i in range(FIN_PERIOD_IDS.size()):
		p_items.append({"id": String(FIN_PERIOD_IDS[i]), "label": FIN_PERIOD_LABELS[i]})
	_fin_period_bar.custom_minimum_size = Vector2(316.0, 32.0)
	_fin_period_bar.setup(_assets, _themes, p_items, 0, true, 32, 10)
	_fin_period_bar.tab_changed.connect(func(_idx: int, tid: String) -> void:
		_fin_period_id = tid
		_render_finance_page())
	sub_bar.add_child(_fin_period_bar)

	var sub_stack := Control.new()
	sub_stack.name = "FinanceSubStack"
	sub_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_finance.add_child(sub_stack)

	_build_fin_sub_overview(sub_stack)
	_build_fin_sub_statements(sub_stack)
	_build_fin_sub_details(sub_stack)
	_build_fin_sub_regional(sub_stack)


func _build_fin_sub_overview(parent: Control) -> void:
	_sub_overview = VBoxContainer.new()
	_sub_overview.name = "FinanceSubOverview"
	_sub_overview.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_overview.add_theme_constant_override("separation", 12)
	parent.add_child(_sub_overview)

	var kpi_grid := GridContainer.new()
	kpi_grid.name = "FinanceOverviewKPIGrid"
	kpi_grid.columns = 4
	kpi_grid.add_theme_constant_override("h_separation", 12)
	kpi_grid.add_theme_constant_override("v_separation", 8)
	_sub_overview.add_child(kpi_grid)

	_ov_kpi_cards = [
		_make_kpi_card_slot(kpi_grid, "總身家", "流動資金加固定資產與在建預付之全號身家"),
		_make_kpi_card_slot(kpi_grid, "期內營業淨利", "營業收入減貨物成本與各項營業費用"),
		_make_kpi_card_slot(kpi_grid, "期內營業收入", "含銷貨、租金與各類航運勞務淨額"),
		_make_kpi_card_slot(kpi_grid, "本號規模", "現役艦船、已設商棧與實業（工坊加民居）總數"),
	]

	# 紅格宣紙合法例外二：本號財務歷史走勢圖
	var chart_frame := UIPaperGridFrame.new()
	chart_frame.name = "FinanceTrendPaperFrame"
	chart_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chart_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chart_frame.setup(_assets, _themes, [], true)
	_sub_overview.add_child(chart_frame)

	var cb: VBoxContainer = chart_frame.body_container()
	cb.add_theme_constant_override("separation", 8)

	var c_hdr := HBoxContainer.new()
	c_hdr.add_theme_constant_override("separation", 8)
	cb.add_child(c_hdr)

	_ov_chart_title_lbl = Label.new()
	_ov_chart_title_lbl.text = "歷史走勢曲線"
	_ov_chart_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ov_chart_title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_ov_chart_title_lbl.mouse_filter = Control.MOUSE_FILTER_STOP
	_ov_chart_title_lbl.tooltip_text = "逐日終自動留存快照；開局至今超過 360 日後自動按區間彙整壓縮"
	_ov_chart_title_lbl.add_theme_font_override("font", _themes.bold_font())
	_ov_chart_title_lbl.add_theme_font_size_override("font_size", 15)
	_ov_chart_title_lbl.add_theme_color_override("font_color", INK_DARK)
	c_hdr.add_child(_ov_chart_title_lbl)

	_ov_metric_btns.clear()
	for i in range(FIN_METRICS.size()):
		var md: Dictionary = FIN_METRICS[i] as Dictionary
		var mid: String = String(md["id"])
		var btn: Button = _make_chip_button(String(md["label"]), func() -> void:
			_fin_metric_id = mid
			_render_finance_overview())
		btn.name = "BtnMetric_%s" % mid
		c_hdr.add_child(btn)
		_ov_metric_btns.append({"id": mid, "btn": btn})

	_ov_chart = PriceTrendChart.new()
	_ov_chart.name = "FinanceHistoryChart"
	_ov_chart.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_ov_chart.custom_minimum_size = Vector2(0.0, 280.0)
	cb.add_child(_ov_chart)

	var sum_div := UIInkDivider.new()
	sum_div.setup(_assets, 4, 1)
	cb.add_child(sum_div)

	_ov_chart_summary_lbl = Label.new()
	_ov_chart_summary_lbl.name = "FinanceChartSummaryLabel"
	_ov_chart_summary_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_ov_chart_summary_lbl.add_theme_font_size_override("font_size", 13)
	_ov_chart_summary_lbl.add_theme_color_override("font_color", INK_DARK)
	_themes.apply_bold_numeric_font(_ov_chart_summary_lbl)
	cb.add_child(_ov_chart_summary_lbl)


func _build_fin_sub_statements(parent: Control) -> void:
	_sub_statements = HBoxContainer.new()
	_sub_statements.name = "FinanceSubStatements"
	_sub_statements.visible = false
	_sub_statements.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_statements.add_theme_constant_override("separation", 14)
	parent.add_child(_sub_statements)

	# 左欄約 48%：正規縱向會計損益表（無外層盒中盒）
	var stmt_frame := UIPaperGridFrame.new()
	stmt_frame.name = "IncomeStatementPaperGrid"
	stmt_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stmt_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stmt_frame.size_flags_stretch_ratio = 0.48
	stmt_frame.setup(_assets, _themes, [], false)
	_sub_statements.add_child(stmt_frame)

	var sv: VBoxContainer = stmt_frame.body_container()
	sv.add_theme_constant_override("separation", 10)
	_stmt_title_lbl = _make_section_title(
		sv,
		"期內會計損益表",
		"本表依實收實付口徑按日彙整\n營業收入與貨物成本均為不含稅淨額，買賣商稅列支於貿易港稅\n造船、建房、開棧等資本支出獨立列示，不計入當期損益"
	)

	# card_tint 設為全透明，避免宣紙底框內出現盒中盒
	_income_stmt = UIIncomeStatement.new()
	_income_stmt.setup(
		_assets,
		_themes,
		false,
		"營業收入（銷貨與租工）",
		"減：貨物成本",
		"＝ 營業毛利",
		"減：營業費用合計",
		"＝ 營業淨利",
		"",
		true,
		Color(1.0, 1.0, 1.0, 0.0)
	)
	sv.add_child(_income_stmt)

	var no_div := UIInkDivider.new()
	no_div.setup(_assets, 4, 1)
	sv.add_child(no_div)

	_non_op_note_lbl = Label.new()
	_non_op_note_lbl.name = "NonOpSummaryLabel"
	_non_op_note_lbl.add_theme_font_size_override("font_size", 13)
	_non_op_note_lbl.add_theme_color_override("font_color", INK_SUB)
	_themes.apply_numeric_font(_non_op_note_lbl)
	sv.add_child(_non_op_note_lbl)

	var ratio_div := UIInkDivider.new()
	ratio_div.setup(_assets, 4, 2)
	sv.add_child(ratio_div)

	_make_section_title(sv, "損益比率與費用結構", "依據本期間營業收入與各項營業費用占比換算")
	var ratio_grid := GridContainer.new()
	ratio_grid.columns = 3
	ratio_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ratio_grid.add_theme_constant_override("h_separation", 10)
	ratio_grid.add_theme_constant_override("v_separation", 8)
	sv.add_child(ratio_grid)
	_stmt_ratio_cards.clear()
	_stmt_ratio_cards.append(_make_kpi_card_slot(ratio_grid, "毛利率"))
	_stmt_ratio_cards.append(_make_kpi_card_slot(ratio_grid, "費用率"))
	_stmt_ratio_cards.append(_make_kpi_card_slot(ratio_grid, "營業淨利率"))

	var exp_box := VBoxContainer.new()
	exp_box.add_theme_constant_override("separation", 8)
	sv.add_child(exp_box)
	_stmt_exp_bars.clear()
	var exp_defs: Array = ["航海與修繕", "港稅與駁船", "工坊與地租"]
	for ei in range(exp_defs.size()):
		var er := HBoxContainer.new()
		er.add_theme_constant_override("separation", 10)
		exp_box.add_child(er)
		var elbl := Label.new()
		elbl.text = String(exp_defs[ei])
		elbl.custom_minimum_size = Vector2(92.0, 0.0)
		elbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		elbl.add_theme_font_size_override("font_size", 14)
		elbl.add_theme_color_override("font_color", INK_SUB)
		er.add_child(elbl)
		var ebar := UIPhysicalBar.new()
		ebar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ebar.setup(_assets, _themes, UIPhysicalBar.MODE_RATIO, 0, "0%", "", 18, false, 48)
		er.add_child(ebar)
		var eamt := Label.new()
		eamt.text = "0.00 兩"
		eamt.custom_minimum_size = Vector2(118.0, 0.0)
		eamt.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		eamt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		eamt.add_theme_font_size_override("font_size", 14)
		eamt.add_theme_color_override("font_color", INK_DARK)
		_themes.apply_numeric_font(eamt)
		er.add_child(eamt)
		_stmt_exp_bars.append({"bar": ebar, "amt": eamt})

	var sv_spacer := Control.new()
	sv_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sv_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sv.add_child(sv_spacer)

	# 右欄約 52%：上＝四大業務分部損益表、下＝2×2 資產結構摘要
	var right_frame := UIPaperGridFrame.new()
	right_frame.name = "DivisionAndAssetsPaperGrid"
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_stretch_ratio = 0.52
	right_frame.setup(_assets, _themes, [], false)
	_sub_statements.add_child(right_frame)

	var rv: VBoxContainer = right_frame.body_container()
	rv.add_theme_constant_override("separation", 4)
	_make_section_title(rv, "四大業務分部盈虧", "四大分部合計與左表全號營業淨利嚴格對帳一致")

	var div_cols: Array = [
		["業務分部", 112, false],
		["營業收入", 112, true],
		["成本與費用", 112, true],
		["營業淨利", 116, true],
		["淨利佔比", 78, true],
	]
	var d_hdr_cells: Array = []
	for dc in div_cols:
		var h_lbl: Label = _make_cell(String(dc[0]), int(dc[1]), bool(dc[2]), INK_BRONZE, true, true, 12)
		if String(dc[0]) == "淨利佔比":
			h_lbl.tooltip_text = "各分部淨利佔全號營業淨利總額之比例；全號淨虧損或損益兩平時留空"
			h_lbl.mouse_filter = Control.MOUSE_FILTER_STOP
		d_hdr_cells.append(h_lbl)
	var d_hdr_d: Dictionary = _make_flat_row_wrap(d_hdr_cells, 24.0, 6, 2, 0.72)
	rv.add_child(d_hdr_d["wrap"] as Control)

	_div_row_pool.clear()
	for i in range(DIVISION_ORDER.size()):
		var cells: Array = [
			_make_cell(String((DIVISION_ORDER[i] as Dictionary)["label"]), 112, false, INK_DARK, true, false, 14),
			_make_cell("0.00", 112, true, INK_DARK, false, false, 14),
			_make_cell("0.00", 112, true, INK_DARK, false, false, 14),
			_make_cell("0.00", 116, true, INK_DARK, true, false, 14),
			_make_cell("—", 78, true, INK_SUB, false, false, 14),
		]
		var rw: Dictionary = _make_flat_row_wrap(cells, 30.0, 6, 1, 0.32)
		rv.add_child(rw["wrap"] as Control)
		_div_row_pool.append(rw)

	var dt_cells: Array = [
		_make_cell("全號合計", 112, false, INK_DARK, true, false, 14),
		_make_cell("0.00", 112, true, INK_DARK, true, false, 14),
		_make_cell("0.00", 112, true, INK_DARK, true, false, 14),
		_make_cell("0.00", 116, true, INK_DARK, true, false, 14),
		_make_cell("—", 78, true, INK_DARK, true, false, 14),
	]
	_div_total_row = _make_flat_row_wrap(dt_cells, 30.0, 6, 2, 0.72)
	rv.add_child(_div_total_row["wrap"] as Control)

	var mid_gap := Control.new()
	mid_gap.custom_minimum_size = Vector2(0.0, 4.0)
	mid_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rv.add_child(mid_gap)

	_make_section_title(rv, "全號資產結構摘要", "截至今刻之本號現銀、存貨、固定與在建資產估值")

	var inv_basis_lbl := Label.new()
	inv_basis_lbl.name = "InventoryValuationBasisNote"
	inv_basis_lbl.text = "存貨估值口徑：全船隊貨艙與各港商棧存貨皆依持有成本（未稅移動平均帳面成本）計價"
	inv_basis_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	inv_basis_lbl.add_theme_font_size_override("font_size", 12)
	inv_basis_lbl.add_theme_color_override("font_color", INK_SUB)
	rv.add_child(inv_basis_lbl)

	var asset_grid := GridContainer.new()
	asset_grid.columns = 2
	asset_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	asset_grid.add_theme_constant_override("h_separation", 10)
	asset_grid.add_theme_constant_override("v_separation", 6)
	rv.add_child(asset_grid)

	_asset_cells.clear()
	var a_titles: PackedStringArray = ["庫銀", "存貨估值", "固定與在建資產", "累計資本支出"]
	var a_tips: PackedStringArray = [
		"本號錢庫可動用現銀餘額",
		"全船隊貨艙與各港商棧存貨帳面價值合計",
		"現役艦船與實業固定資產估值，加上在建工程預付",
		"自開局以來用於造船、建房、工坊與開棧之累計資本支出",
	]
	for idx in range(4):
		var slot: Dictionary = _make_kpi_card_slot(asset_grid, a_titles[idx], a_tips[idx])
		var acard: PanelContainer = slot["card"] as PanelContainer
		acard.add_theme_stylebox_override("panel", _themes.make_recessed_card_stylebox(12, 6, CARD_KPI_TINT))
		(slot["val"] as Label).add_theme_font_size_override("font_size", 16)
		_asset_cells.append(slot)

	var ab_gap := Control.new()
	ab_gap.custom_minimum_size = Vector2(0.0, 2.0)
	ab_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rv.add_child(ab_gap)

	_make_section_title(rv, "資產構成占比", "依據本號現銀、存貨與固定在建資產總額計算占比")
	var ab_box := VBoxContainer.new()
	ab_box.add_theme_constant_override("separation", 4)
	rv.add_child(ab_box)
	_stmt_asset_bars.clear()
	var ab_defs: Array = ["庫銀占比", "存貨占比", "固定與在建"]
	for ai in range(ab_defs.size()):
		var ar := HBoxContainer.new()
		ar.add_theme_constant_override("separation", 10)
		ab_box.add_child(ar)
		var albl := Label.new()
		albl.text = String(ab_defs[ai])
		albl.custom_minimum_size = Vector2(92.0, 0.0)
		albl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		albl.add_theme_font_size_override("font_size", 14)
		albl.add_theme_color_override("font_color", INK_SUB)
		ar.add_child(albl)
		var abar := UIPhysicalBar.new()
		abar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		abar.setup(_assets, _themes, UIPhysicalBar.MODE_RATIO, 0, "0%", "", 16, false, 48)
		ar.add_child(abar)
		var aamt := Label.new()
		aamt.text = "0.00 兩"
		aamt.custom_minimum_size = Vector2(128.0, 0.0)
		aamt.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		aamt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		aamt.add_theme_font_size_override("font_size", 14)
		aamt.add_theme_color_override("font_color", INK_DARK)
		_themes.apply_numeric_font(aamt)
		ar.add_child(aamt)
		_stmt_asset_bars.append({"bar": abar, "amt": aamt})

	var rv_spacer := Control.new()
	rv_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rv_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rv.add_child(rv_spacer)


func _build_fin_sub_details(parent: Control) -> void:
	_sub_details = VBoxContainer.new()
	_sub_details.name = "FinanceSubDetails"
	_sub_details.visible = false
	_sub_details.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_details.add_theme_constant_override("separation", 8)
	parent.add_child(_sub_details)

	var sw_row := HBoxContainer.new()
	sw_row.add_theme_constant_override("separation", 8)
	_sub_details.add_child(sw_row)

	_det_switch_btns.clear()
	for i in range(DET_MODE_LABELS.size()):
		var mode_i: int = i
		var btn: Button = _make_chip_button(DET_MODE_LABELS[i], func() -> void:
			_det_mode = mode_i
			_render_finance_details())
		btn.name = "BtnDetailMode_%d" % i
		btn.custom_minimum_size = Vector2(124.0, 30.0)
		sw_row.add_child(btn)
		_det_switch_btns.append(btn)

	var det_kpi_grid := GridContainer.new()
	det_kpi_grid.columns = 4
	det_kpi_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	det_kpi_grid.add_theme_constant_override("h_separation", 10)
	det_kpi_grid.add_theme_constant_override("v_separation", 8)
	_sub_details.add_child(det_kpi_grid)
	_det_kpi_cards.clear()
	for _k in range(4):
		_det_kpi_cards.append(_make_kpi_card_slot(det_kpi_grid, "—"))

	var det_card := UIPaperGridFrame.new()
	det_card.name = "FinanceDetailsPaperFrame"
	det_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	det_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	det_card.setup(_assets, _themes, [], false)
	_sub_details.add_child(det_card)

	var body: VBoxContainer = _make_inset_body(det_card)

	# 1) 船隊表現（7 欄）
	_det_fleet_box = VBoxContainer.new()
	_det_fleet_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_det_fleet_box.add_theme_constant_override("separation", 2)
	body.add_child(_det_fleet_box)

	var fl_hdr_cells: Array = [
		_make_cell("船隊", 180, false, INK_BRONZE, true, true),
		_make_cell("狀態", 104, false, INK_BRONZE, true, true),
		_make_cell("編制", 104, false, INK_BRONZE, true, true),
		_make_cell("期內收入", 136, true, INK_BRONZE, true, true),
		_make_cell("期內成本費用", 140, true, INK_BRONZE, true, true),
		_make_cell("期內淨利", 140, true, INK_BRONZE, true, true),
		_make_cell("日均淨利", 128, true, INK_BRONZE, true, true),
	]
	var fl_hdr_d: Dictionary = _make_flat_row_wrap(fl_hdr_cells, 30.0, 8, 2, 0.72)
	_add_header_gutter(fl_hdr_d["hbox"] as HBoxContainer)
	_det_fleet_box.add_child(fl_hdr_d["wrap"] as Control)
	var fl_scroll_box: VBoxContainer = _make_scroll_box(_det_fleet_box, "FinanceFleetDetailsScroll", 0)
	fl_scroll_box.name = "FinanceFleetRowsVBox"
	_det_fleet_empty = Label.new()
	_det_fleet_empty.text = "暫無船隊流水"
	_det_fleet_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_det_fleet_empty.add_theme_font_size_override("font_size", 14)
	_det_fleet_empty.add_theme_color_override("font_color", INK_SUB)
	_det_fleet_empty.visible = false
	fl_scroll_box.add_child(_det_fleet_empty)
	fl_scroll_box.set_meta("pool_parent", fl_scroll_box)

	# 2) 工坊群組（6 欄）
	_det_ws_box = VBoxContainer.new()
	_det_ws_box.visible = false
	_det_ws_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_det_ws_box.add_theme_constant_override("separation", 2)
	body.add_child(_det_ws_box)

	var ws_hdr_cells: Array = [
		_make_cell("港口", 140, false, INK_BRONZE, true, true),
		_make_cell("工坊群組", 176, false, INK_BRONZE, true, true),
		_make_cell("期內產出", 116, true, INK_BRONZE, true, true),
		_make_cell("期內營收", 148, true, INK_BRONZE, true, true),
		_make_cell("期內成本費用", 156, true, INK_BRONZE, true, true),
		_make_cell("期內淨利", 156, true, INK_BRONZE, true, true),
	]
	var ws_hdr_d: Dictionary = _make_flat_row_wrap(ws_hdr_cells, 30.0, 8, 2, 0.72)
	_add_header_gutter(ws_hdr_d["hbox"] as HBoxContainer)
	_det_ws_box.add_child(ws_hdr_d["wrap"] as Control)
	var ws_scroll_box: VBoxContainer = _make_scroll_box(_det_ws_box, "FinanceWorkshopDetailsScroll", 0)
	ws_scroll_box.name = "FinanceWorkshopRowsVBox"
	_det_ws_empty = Label.new()
	_det_ws_empty.text = "尚無工坊營運紀錄"
	_det_ws_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_det_ws_empty.add_theme_font_size_override("font_size", 14)
	_det_ws_empty.add_theme_color_override("font_color", INK_SUB)
	_det_ws_empty.visible = false
	ws_scroll_box.add_child(_det_ws_empty)

	# 3) 民居物業（6 欄；入住率使用 UIPhysicalBar MODE_RATIO）
	_det_house_box = VBoxContainer.new()
	_det_house_box.visible = false
	_det_house_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_det_house_box.add_theme_constant_override("separation", 2)
	body.add_child(_det_house_box)

	var hs_hdr_cells: Array = [
		_make_cell("港口", 140, false, INK_BRONZE, true, true),
		_make_cell("民居規模", 136, false, INK_BRONZE, true, true),
		_make_cell("入住率", 196, false, INK_BRONZE, true, true),
		_make_cell("租金收入", 148, true, INK_BRONZE, true, true),
		_make_cell("宅地地租", 140, true, INK_BRONZE, true, true),
		_make_cell("期內淨利", 156, true, INK_BRONZE, true, true),
	]
	var hs_hdr_d: Dictionary = _make_flat_row_wrap(hs_hdr_cells, 30.0, 8, 2, 0.72)
	_add_header_gutter(hs_hdr_d["hbox"] as HBoxContainer)
	_det_house_box.add_child(hs_hdr_d["wrap"] as Control)
	var hs_scroll_box: VBoxContainer = _make_scroll_box(_det_house_box, "FinanceHousingDetailsScroll", 0)
	hs_scroll_box.name = "FinanceHousingRowsVBox"
	_det_house_empty = Label.new()
	_det_house_empty.text = "尚無自有民居物業"
	_det_house_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_det_house_empty.add_theme_font_size_override("font_size", 14)
	_det_house_empty.add_theme_color_override("font_color", INK_SUB)
	_det_house_empty.visible = false
	hs_scroll_box.add_child(_det_house_empty)


func _build_fin_sub_regional(parent: Control) -> void:
	_sub_regional = VBoxContainer.new()
	_sub_regional.name = "FinanceSubRegional"
	_sub_regional.visible = false
	_sub_regional.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_regional.add_theme_constant_override("separation", 8)
	parent.add_child(_sub_regional)

	var tools := HBoxContainer.new()
	tools.add_theme_constant_override("separation", 8)
	_sub_regional.add_child(tools)
	var p_lbl := Label.new()
	p_lbl.text = "排序："
	p_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	p_lbl.add_theme_font_override("font", _themes.bold_font())
	p_lbl.add_theme_font_size_override("font_size", 13)
	p_lbl.add_theme_color_override("font_color", INK_SUB)
	tools.add_child(p_lbl)

	_reg_sort_bar = UITabBar.new()
	_reg_sort_bar.name = "RegionalSortTabBar"
	var r_items: Array = []
	for i in range(REG_SORT_IDS.size()):
		r_items.append({"id": String(REG_SORT_IDS[i]), "label": REG_SORT_LABELS[i]})
	_reg_sort_bar.custom_minimum_size = Vector2(316.0, 30.0)
	_reg_sort_bar.setup(_assets, _themes, r_items, 0, true, 30, 10)
	_reg_sort_bar.tab_changed.connect(func(_idx: int, tid: String) -> void:
		_reg_sort_id = tid
		_render_finance_regional())
	tools.add_child(_reg_sort_bar)

	var reg_card := UIPaperGridFrame.new()
	reg_card.name = "FinanceRegionalPaperFrame"
	reg_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reg_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	reg_card.setup(_assets, _themes, [], false)
	_sub_regional.add_child(reg_card)

	var body: VBoxContainer = _make_inset_body(reg_card)
	var reg_hdr_cells: Array = [
		_make_cell("港口", 112, false, INK_BRONZE, true, true),
		_make_cell("本號據點", 136, false, INK_BRONZE, true, true),
		_make_cell("存貨估值", 128, true, INK_BRONZE, true, true),
		_make_cell("工坊數", 76, true, INK_BRONZE, true, true),
		_make_cell("民居數", 76, true, INK_BRONZE, true, true),
		_make_cell("期內收入", 136, true, INK_BRONZE, true, true),
		_make_cell("期內成本費用", 142, true, INK_BRONZE, true, true),
		_make_cell("期內淨利", 142, true, INK_BRONZE, true, true),
	]
	var r_hdr_d: Dictionary = _make_flat_row_wrap(reg_hdr_cells, 30.0, 8, 2, 0.72)
	_add_header_gutter(r_hdr_d["hbox"] as HBoxContainer)
	body.add_child(r_hdr_d["wrap"] as Control)

	_reg_rows_vbox = _make_scroll_box(body, "FinanceRegionalRowsScroll", 0)
	_reg_empty_lbl = Label.new()
	_reg_empty_lbl.text = "尚無地區營運紀錄"
	_reg_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_reg_empty_lbl.add_theme_font_size_override("font_size", 14)
	_reg_empty_lbl.add_theme_color_override("font_color", INK_SUB)
	_reg_empty_lbl.visible = false
	_reg_rows_vbox.add_child(_reg_empty_lbl)

	var bot_div := UIInkDivider.new()
	bot_div.setup(_assets, 4, 2)
	body.add_child(bot_div)

	var sh_cells: Array = [
		_make_cell("跨海與船隊共用費用", 256, false, INK_SUB, true, false, 13),
		_make_cell("—", 128, true, INK_SUB, false, false, 13),
		_make_cell("—", 76, true, INK_SUB, false, false, 13),
		_make_cell("—", 76, true, INK_SUB, false, false, 13),
		_make_cell("0.00", 136, true, INK_DARK, false, false, 13),
		_make_cell("0.00", 142, true, INK_DARK, false, false, 13),
		_make_cell("0.00", 142, true, INK_DARK, true, false, 13),
	]
	_reg_shared_row = _make_flat_row_wrap(sh_cells, 32.0, 8, 1, 0.35)
	_add_header_gutter(_reg_shared_row["hbox"] as HBoxContainer)
	body.add_child(_reg_shared_row["wrap"] as Control)

	var tot_cells: Array = [
		_make_cell("全號合計", 256, false, INK_DARK, true, false, 13),
		_make_cell("—", 128, true, INK_DARK, true, false, 13),
		_make_cell("0", 76, true, INK_DARK, true, false, 13),
		_make_cell("0", 76, true, INK_DARK, true, false, 13),
		_make_cell("0.00", 136, true, INK_DARK, true, false, 13),
		_make_cell("0.00", 142, true, INK_DARK, true, false, 13),
		_make_cell("0.00", 142, true, INK_DARK, true, false, 13),
	]
	_reg_total_row = _make_flat_row_wrap(tot_cells, 34.0, 8, 2, 0.72)
	_add_header_gutter(_reg_total_row["hbox"] as HBoxContainer)
	body.add_child(_reg_total_row["wrap"] as Control)

	var reg_kpi_grid := GridContainer.new()
	reg_kpi_grid.columns = 4
	reg_kpi_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reg_kpi_grid.add_theme_constant_override("h_separation", 10)
	reg_kpi_grid.add_theme_constant_override("v_separation", 8)
	_sub_regional.add_child(reg_kpi_grid)
	_reg_kpi_cards.clear()
	_reg_kpi_cards.append(_make_kpi_card_slot(reg_kpi_grid, "布局港口"))
	_reg_kpi_cards.append(_make_kpi_card_slot(reg_kpi_grid, "據點存貨估值"))
	_reg_kpi_cards.append(_make_kpi_card_slot(reg_kpi_grid, "跨海共用費用"))
	_reg_kpi_cards.append(_make_kpi_card_slot(reg_kpi_grid, "全號營業淨利"))


# ──────────────────────────────────────────────────────────────────────
# 分頁 0 資料渲染（全數原地池化更新，M7-3）
# ──────────────────────────────────────────────────────────────────────

func _render_finance_page() -> void:
	if _session == null or not _session.is_ready():
		return
	_last_report_data = _session.build_accounting_report_data()
	_last_fin2_data = _session.build_player_finance_2_data(_fin_period_id, _fin_metric_id)
	if _fin_sub_bar != null:
		_fin_sub_bar.set_active_index(_fin_subtab, false)
	var p_idx: int = FIN_PERIOD_IDS.find(_fin_period_id)
	if p_idx >= 0 and _fin_period_bar != null:
		_fin_period_bar.set_active_index(p_idx, false)

	_sub_overview.visible = (_fin_subtab == FIN_SUB_OVERVIEW)
	_sub_statements.visible = (_fin_subtab == FIN_SUB_STATEMENTS)
	_sub_details.visible = (_fin_subtab == FIN_SUB_DETAILS)
	_sub_regional.visible = (_fin_subtab == FIN_SUB_REGIONAL)

	_render_finance_overview()
	_render_finance_statements()
	_render_finance_details()
	_render_finance_regional()


func _current_metric_meta() -> Dictionary:
	for md_v in FIN_METRICS:
		var md: Dictionary = md_v as Dictionary
		if String(md["id"]) == _fin_metric_id:
			return md
	return FIN_METRICS[0] as Dictionary


func _render_finance_overview() -> void:
	if _last_fin2_data.is_empty() or _last_report_data.is_empty():
		return
	var pl: Dictionary = _last_report_data.get("player_ledger", {}) as Dictionary
	var tot_b: Dictionary = _last_fin2_data.get("total_pnl", {}) as Dictionary
	var rev_raw: int = int(tot_b.get("total_revenue_raw", 0))
	var cogs_raw: int = int(tot_b.get("cogs_raw", 0))
	var net_raw: int = int(tot_b.get("operating_net_profit_raw", 0))

	var end_raw: int = int(pl.get("ending_cash_raw", 0))
	var inv_tot_raw: int = int(pl.get("total_inventory_raw", 0))
	var liquid_worth_raw: int = end_raw + inv_tot_raw
	var worth_liq_raw: int = int(pl.get("wealth_liquid_raw", liquid_worth_raw))
	var worth_cip_raw: int = int(pl.get("wealth_cip_raw", 0))
	var worth_fix_raw: int = int(pl.get("wealth_fixed_raw", 0))
	var total_worth_raw: int = int(pl.get("wealth_raw", liquid_worth_raw))
	if not (pl.has("wealth_liquid_raw") or pl.has("wealth_cip_raw") or pl.has("wealth_fixed_raw")):
		var rk_ov: Dictionary = _session.build_merchant_ranking_data(GameSession.MERCHANT_PERIOD_ALL, GameSession.MERCHANT_SORT_WEALTH)
		for rr_ov in rk_ov.get("rows", []) as Array:
			var rd_ov: Dictionary = rr_ov as Dictionary
			if bool(rd_ov.get("is_player", false)):
				worth_liq_raw = int(rd_ov.get("wealth_liquid_raw", liquid_worth_raw))
				worth_cip_raw = int(rd_ov.get("wealth_cip_raw", 0))
				worth_fix_raw = int(rd_ov.get("wealth_fixed_raw", 0))
				total_worth_raw = int(rd_ov.get("wealth_raw", worth_liq_raw + worth_cip_raw + worth_fix_raw))
				break

	var fleet_cnt: int = int(pl.get("fleet_count", 0))
	var ship_cnt: int = int(pl.get("ship_count", 0))
	var wh_cnt: int = int(pl.get("warehouse_count", 0))
	var ws_cnt: int = int(pl.get("workshop_count", 0))
	var house_cnt: int = int(pl.get("housing_count", 0))
	var estate_cnt: int = ws_cnt + house_cnt

	# 4 KPI 卡
	var k0: Dictionary = _ov_kpi_cards[0] as Dictionary
	(k0["val"] as Label).text = "%s 兩" % _session.format_money_raw(total_worth_raw, MONEY_DECIMALS)
	(k0["sub"] as Label).text = "流動 %s　固定與在建 %s" % [
		_session.format_money_raw(worth_liq_raw, MONEY_DECIMALS),
		_session.format_money_raw(worth_cip_raw + worth_fix_raw, MONEY_DECIMALS),
	]
	(k0["card"] as Control).tooltip_text = _build_net_worth_tooltip(worth_liq_raw, worth_cip_raw, worth_fix_raw, total_worth_raw)

	var k1: Dictionary = _ov_kpi_cards[1] as Dictionary
	(k1["val"] as Label).text = "%s 兩" % _session.format_signed_money_raw(net_raw, MONEY_DECIMALS)
	(k1["val"] as Label).add_theme_color_override("font_color", _profit_color(net_raw))
	var fin2_tot: Dictionary = _last_fin2_data.get("total_pnl", {}) as Dictionary
	var opex_raw_ov: int = int(fin2_tot.get("total_opex_raw", 0))
	var margin_txt: String = "淨利率 —"
	var margin_tip: String = ""
	if rev_raw > 0:
		var m_pct: int = _div_round_i64(net_raw * 100, rev_raw)
		if absi(m_pct) <= 200 and rev_raw >= 100 * _session.money_scale():
			margin_txt = "淨利率 %d%%" % m_pct
		else:
			margin_txt = "淨利率 —"
			margin_tip = "本期營收規模尚小，實算淨利率為 %d%%" % m_pct
	var pnl_lines: PackedStringArray = PackedStringArray()
	pnl_lines.append("營業收入：%s 兩" % _session.format_money_raw(rev_raw, MONEY_DECIMALS))
	pnl_lines.append("減　貨物成本：%s 兩" % _session.format_money_raw(cogs_raw, MONEY_DECIMALS))
	pnl_lines.append("減　營業費用：%s 兩" % _session.format_money_raw(opex_raw_ov, MONEY_DECIMALS))
	pnl_lines.append("　貿易港稅 %s　水手薪資 %s" % [
		_session.format_money_raw(int(fin2_tot.get("trade_tax_raw", 0)), MONEY_DECIMALS),
		_session.format_money_raw(int(fin2_tot.get("crew_wages_raw", 0)), MONEY_DECIMALS),
	])
	pnl_lines.append("　船體修繕 %s　淺港駁船 %s" % [
		_session.format_money_raw(int(fin2_tot.get("ship_repair_raw", 0)), MONEY_DECIMALS),
		_session.format_money_raw(int(fin2_tot.get("lighterage_fee_raw", 0)), MONEY_DECIMALS),
	])
	pnl_lines.append("　工坊工資 %s　宅地地租 %s" % [
		_session.format_money_raw(int(fin2_tot.get("workshop_wages_raw", 0)), MONEY_DECIMALS),
		_session.format_money_raw(int(fin2_tot.get("land_rent_raw", 0)), MONEY_DECIMALS),
	])
	pnl_lines.append("等於　營業淨利：%s 兩" % _session.format_signed_money_raw(net_raw, MONEY_DECIMALS))
	if not margin_tip.is_empty():
		pnl_lines.append(margin_tip)
	var full_pnl_tip: String = "\n".join(pnl_lines)
	(k1["sub"] as Label).text = "%s　費用 %s" % [margin_txt, _session.format_money_raw(opex_raw_ov, MONEY_DECIMALS)]
	(k1["sub"] as Label).tooltip_text = full_pnl_tip
	(k1["card"] as Control).tooltip_text = full_pnl_tip

	var k2: Dictionary = _ov_kpi_cards[2] as Dictionary
	(k2["val"] as Label).text = "%s 兩" % _session.format_money_raw(rev_raw, MONEY_DECIMALS)
	(k2["sub"] as Label).text = "貨本 %s　費用 %s" % [
		_session.format_money_raw(cogs_raw, MONEY_DECIMALS),
		_session.format_money_raw(opex_raw_ov, MONEY_DECIMALS),
	]
	(k2["card"] as Control).tooltip_text = full_pnl_tip

	var k3: Dictionary = _ov_kpi_cards[3] as Dictionary
	(k3["val"] as Label).text = "艦船（%d）　商棧（%d）　實業（%d）" % [ship_cnt, wh_cnt, estate_cnt]
	(k3["val"] as Label).add_theme_font_size_override("font_size", 15)
	(k3["sub"] as Label).text = "船隊（%d）　工坊（%d）　民居（%d）" % [fleet_cnt, ws_cnt, house_cnt]

	# 更新 6 指標鈕外觀，並重查選定指標之歷史曲線
	for entry_v in _ov_metric_btns:
		var ed: Dictionary = entry_v as Dictionary
		_set_chip_active(ed["btn"] as Button, String(ed["id"]) == _fin_metric_id)

	var fin2_m: Dictionary = _last_fin2_data
	if String(fin2_m.get("history_metric_id", "")) != _fin_metric_id:
		fin2_m = _session.build_player_finance_2_data(_fin_period_id, _fin_metric_id)
	var hist: Dictionary = fin2_m.get("history_series", {}) as Dictionary
	var pts: Array = hist.get("points", []) as Array
	var meta: Dictionary = _current_metric_meta()
	var dec: int = int(meta["decimals"])
	var unit_s: String = String(meta["unit"])
	var allow_neg: bool = bool(meta["allow_neg"])
	var m_scale: int = _session.money_scale() if dec > 0 else 1

	_ov_chart.set_primary_colors(meta["line"] as Color, meta["node"] as Color)
	_ov_chart.set_min_span_pct(5.0 if (_fin_metric_id == "total_net_worth_raw") else 0.0)
	_ov_chart.set_series(
		pts,
		m_scale,
		_assets,
		_themes,
		-1,
		-1,
		"尚無本號歷史紀錄",
		String(meta["label"]),
		"",
		dec,
		unit_s,
		allow_neg
	)

	var s_val: int = int(hist.get("start_value", 0))
	var e_val: int = int(hist.get("end_value", 0))
	var d_val: int = int(hist.get("delta_value", 0))
	if pts.is_empty():
		_ov_chart_summary_lbl.text = "尚無期內走勢資料"
		_ov_chart_summary_lbl.add_theme_color_override("font_color", INK_SUB)
	elif dec > 0:
		_ov_chart_summary_lbl.text = "期初 %s %s　期末 %s %s　期內增減 %s %s" % [
			_session.format_money_raw(s_val, dec), unit_s,
			_session.format_money_raw(e_val, dec), unit_s,
			_session.format_signed_money_raw(d_val, dec), unit_s,
		]
		_ov_chart_summary_lbl.add_theme_color_override("font_color", _profit_color(d_val))
	else:
		var d_prefix: String = "+" if d_val > 0 else ""
		_ov_chart_summary_lbl.text = "期初 %s %s　期末 %s %s　期內增減 %s%s %s" % [
			_session.format_int_comma(s_val), unit_s,
			_session.format_int_comma(e_val), unit_s,
			d_prefix, _session.format_int_comma(d_val), unit_s,
		]
		_ov_chart_summary_lbl.add_theme_color_override("font_color", _profit_color(d_val))


func _render_finance_statements() -> void:
	if _last_fin2_data.is_empty() or _last_report_data.is_empty():
		return
	var pl: Dictionary = _last_report_data.get("player_ledger", {}) as Dictionary
	var owner_b: Dictionary = pl.get("owner_bucket", {}) as Dictionary
	var tot_b: Dictionary = _last_fin2_data.get("total_pnl", {}) as Dictionary
	var divs: Dictionary = _last_fin2_data.get("divisions", {}) as Dictionary

	var p_idx: int = FIN_PERIOD_IDS.find(_fin_period_id)
	var p_lbl: String = FIN_PERIOD_LABELS[p_idx] if p_idx >= 0 else "期內"
	if _stmt_title_lbl != null:
		_stmt_title_lbl.text = "%s會計損益表" % p_lbl

	var rev_raw: int = int(tot_b.get("total_revenue_raw", 0))
	var cogs_raw: int = int(tot_b.get("cogs_raw", 0))
	var gp_raw: int = int(tot_b.get("gross_profit_raw", 0))
	var opex_raw: int = int(tot_b.get("total_opex_raw", 0))
	var op_net_raw: int = int(tot_b.get("operating_net_profit_raw", 0))
	var non_op_raw: int = int(tot_b.get("non_operating_net_raw", 0)) - int(tot_b.get("non_operating_expense_raw", 0))

	if _income_stmt != null:
		_income_stmt.update_values(
			"%s 兩" % _session.format_money_raw(rev_raw, MONEY_DECIMALS),
			"%s 兩" % _session.format_signed_money_raw(-cogs_raw, MONEY_DECIMALS),
			"%s 兩" % _session.format_signed_money_raw(gp_raw, MONEY_DECIMALS),
			"%s 兩" % _session.format_signed_money_raw(-opex_raw, MONEY_DECIMALS),
			"含港稅、薪資、修船、駁船、工資與地租",
			"%s 兩" % _session.format_signed_money_raw(op_net_raw, MONEY_DECIMALS),
			1 if op_net_raw > 0 else (-1 if op_net_raw < 0 else 0),
			"",
			1 if gp_raw > 0 else (-1 if gp_raw < 0 else 0)
		)
		_income_stmt.update_expense_breakdown([
			{"label": "貿易港稅", "value_text": "%s 兩" % _session.format_signed_money_raw(-int(tot_b.get("trade_tax_raw", 0)), MONEY_DECIMALS)},
			{"label": "水手薪資", "value_text": "%s 兩" % _session.format_signed_money_raw(-int(tot_b.get("crew_wages_raw", 0)), MONEY_DECIMALS)},
			{"label": "船體修繕", "value_text": "%s 兩" % _session.format_signed_money_raw(-int(tot_b.get("ship_repair_raw", 0)), MONEY_DECIMALS)},
			{"label": "淺港駁船", "value_text": "%s 兩" % _session.format_signed_money_raw(-int(tot_b.get("lighterage_fee_raw", 0)), MONEY_DECIMALS)},
			{"label": "工坊工資", "value_text": "%s 兩" % _session.format_signed_money_raw(-int(tot_b.get("workshop_wages_raw", 0)), MONEY_DECIMALS)},
			{"label": "宅地地租", "value_text": "%s 兩" % _session.format_signed_money_raw(-int(tot_b.get("land_rent_raw", 0)), MONEY_DECIMALS)},
		])

	if _non_op_note_lbl != null:
		_non_op_note_lbl.text = "附註：業外淨收支 %s 兩　不計入營業淨利" % _session.format_signed_money_raw(non_op_raw, MONEY_DECIMALS)

	if _stmt_ratio_cards.size() >= 3:
		var gm_s: String = "%d%%" % _div_round_i64(gp_raw * 100, rev_raw) if rev_raw > 0 else "—"
		var opex_s: String = "%d%%" % _div_round_i64(opex_raw * 100, rev_raw) if rev_raw > 0 else "—"
		var nm_s: String = "%d%%" % _div_round_i64(op_net_raw * 100, rev_raw) if rev_raw > 0 else "—"
		var c_gm: Dictionary = _stmt_ratio_cards[0] as Dictionary
		(c_gm["val"] as Label).text = gm_s
		(c_gm["val"] as Label).add_theme_color_override("font_color", _profit_color(gp_raw))
		(c_gm["sub"] as Label).text = "毛利 %s" % _session.format_signed_money_raw(gp_raw, MONEY_DECIMALS)
		var c_ox: Dictionary = _stmt_ratio_cards[1] as Dictionary
		(c_ox["val"] as Label).text = opex_s
		(c_ox["val"] as Label).add_theme_color_override("font_color", INK_DARK)
		(c_ox["sub"] as Label).text = "費用 %s" % _session.format_money_raw(opex_raw, MONEY_DECIMALS)
		var c_nm: Dictionary = _stmt_ratio_cards[2] as Dictionary
		(c_nm["val"] as Label).text = nm_s
		(c_nm["val"] as Label).add_theme_color_override("font_color", _profit_color(op_net_raw))
		(c_nm["sub"] as Label).text = "淨利 %s" % _session.format_signed_money_raw(op_net_raw, MONEY_DECIMALS)

	if _stmt_exp_bars.size() >= 3:
		var exp_sail: int = int(tot_b.get("crew_wages_raw", 0)) + int(tot_b.get("ship_repair_raw", 0))
		var exp_tax: int = int(tot_b.get("trade_tax_raw", 0)) + int(tot_b.get("lighterage_fee_raw", 0))
		var exp_ind: int = int(tot_b.get("workshop_wages_raw", 0)) + int(tot_b.get("land_rent_raw", 0))
		var exp_vals: Array = [exp_sail, exp_tax, exp_ind]
		for ei in range(3):
			var ev: int = maxi(0, int(exp_vals[ei]))
			var pct: int = clampi(_div_round_i64(ev * 100, opex_raw), 0, 100) if opex_raw > 0 else 0
			var e_item: Dictionary = _stmt_exp_bars[ei] as Dictionary
			(e_item["bar"] as UIPhysicalBar).set_value(pct, "%d%%" % pct)
			(e_item["amt"] as Label).text = "%s 兩" % _session.format_money_raw(ev, MONEY_DECIMALS)

	# 右上：四大業務分部
	for i in range(DIVISION_ORDER.size()):
		var did: String = String((DIVISION_ORDER[i] as Dictionary)["id"])
		var db: Dictionary = divs.get(did, {}) as Dictionary
		var d_rev: int = int(db.get("total_revenue_raw", 0))
		var d_cost: int = int(db.get("cogs_raw", 0)) + int(db.get("total_opex_raw", 0))
		var d_net: int = int(db.get("operating_net_profit_raw", 0))
		var pct_s: String = "—"
		if op_net_raw > 0:
			pct_s = "%d%%" % _div_round_i64(d_net * 100, op_net_raw)
		var cells: Array = (_div_row_pool[i] as Dictionary)["cells"] as Array
		(cells[1] as Label).text = _session.format_money_raw(d_rev, MONEY_DECIMALS)
		(cells[2] as Label).text = _session.format_money_raw(d_cost, MONEY_DECIMALS)
		(cells[3] as Label).text = _session.format_signed_money_raw(d_net, MONEY_DECIMALS)
		(cells[3] as Label).add_theme_color_override("font_color", _profit_color(d_net))
		(cells[4] as Label).text = pct_s
		(cells[4] as Label).add_theme_color_override("font_color", INK_DARK if op_net_raw > 0 else INK_SUB)

	var dt_cells: Array = _div_total_row["cells"] as Array
	(dt_cells[1] as Label).text = _session.format_money_raw(rev_raw, MONEY_DECIMALS)
	(dt_cells[2] as Label).text = _session.format_money_raw(cogs_raw + opex_raw, MONEY_DECIMALS)
	(dt_cells[3] as Label).text = _session.format_signed_money_raw(op_net_raw, MONEY_DECIMALS)
	(dt_cells[3] as Label).add_theme_color_override("font_color", _profit_color(op_net_raw))
	(dt_cells[4] as Label).text = "100%" if op_net_raw > 0 else "—"

	# 右下：2×2 資產結構摘要
	var end_raw: int = int(pl.get("ending_cash_raw", 0))
	var wh_inv_raw: int = int(pl.get("warehouse_inventory_raw", 0))
	var cargo_inv_raw: int = int(pl.get("cargo_inventory_raw", 0))
	var inv_tot_raw: int = int(pl.get("total_inventory_raw", 0))
	var worth_cip_raw: int = int(pl.get("wealth_cip_raw", 0))
	var worth_fix_raw: int = int(pl.get("wealth_fixed_raw", 0))
	if not (pl.has("wealth_cip_raw") or pl.has("wealth_fixed_raw")):
		var rk_st: Dictionary = _session.build_merchant_ranking_data(GameSession.MERCHANT_PERIOD_ALL, GameSession.MERCHANT_SORT_WEALTH)
		for rr_st in rk_st.get("rows", []) as Array:
			var rd_st: Dictionary = rr_st as Dictionary
			if bool(rd_st.get("is_player", false)):
				worth_cip_raw = int(rd_st.get("wealth_cip_raw", 0))
				worth_fix_raw = int(rd_st.get("wealth_fixed_raw", 0))
				break
	var capex_raw: int = int(owner_b.get("total_capex_raw", 0))
	var wh_cnt: int = int(pl.get("warehouse_count", 0))
	var ws_cnt: int = int(pl.get("workshop_count", 0))
	var house_cnt: int = int(pl.get("housing_count", 0))

	if _asset_cells.size() >= 4:
		var a0: Dictionary = _asset_cells[0] as Dictionary
		(a0["val"] as Label).text = "%s 兩" % _session.format_money_raw(end_raw, MONEY_DECIMALS)
		(a0["sub"] as Label).text = "可動用現銀"
		var a1: Dictionary = _asset_cells[1] as Dictionary
		(a1["val"] as Label).text = "%s 兩" % _session.format_money_raw(inv_tot_raw, MONEY_DECIMALS)
		(a1["sub"] as Label).text = "商棧 %s　船艙 %s" % [
			_session.format_money_raw(wh_inv_raw, MONEY_DECIMALS),
			_session.format_money_raw(cargo_inv_raw, MONEY_DECIMALS),
		]
		var a2: Dictionary = _asset_cells[2] as Dictionary
		(a2["val"] as Label).text = "%s 兩" % _session.format_money_raw(worth_fix_raw + worth_cip_raw, MONEY_DECIMALS)
		(a2["sub"] as Label).text = "固定 %s　在建 %s" % [
			_session.format_money_raw(worth_fix_raw, MONEY_DECIMALS),
			_session.format_money_raw(worth_cip_raw, MONEY_DECIMALS),
		]
		var a3: Dictionary = _asset_cells[3] as Dictionary
		(a3["val"] as Label).text = "%s 兩" % _session.format_money_raw(capex_raw, MONEY_DECIMALS)
		(a3["sub"] as Label).text = "商棧（%d）　工坊（%d）　民居（%d）" % [wh_cnt, ws_cnt, house_cnt]

	if _stmt_asset_bars.size() >= 3:
		var fix_cip_raw: int = worth_fix_raw + worth_cip_raw
		var asset_base_raw: int = maxi(0, end_raw) + maxi(0, inv_tot_raw) + maxi(0, fix_cip_raw)
		var asset_vals: Array = [maxi(0, end_raw), maxi(0, inv_tot_raw), maxi(0, fix_cip_raw)]
		for ai in range(3):
			var ab_ent: Dictionary = _stmt_asset_bars[ai] as Dictionary
			var a_v: int = int(asset_vals[ai])
			var a_pct: int = _div_round_i64(a_v * 100, asset_base_raw) if asset_base_raw > 0 else 0
			(ab_ent["bar"] as UIPhysicalBar).set_value(clampi(a_pct, 0, 100), "%d%%" % clampi(a_pct, 0, 100))
			(ab_ent["amt"] as Label).text = "%s 兩" % _session.format_money_raw(a_v, MONEY_DECIMALS)


func _render_finance_details() -> void:
	if _last_fin2_data.is_empty():
		return
	for i in range(_det_switch_btns.size()):
		_set_chip_active(_det_switch_btns[i] as Button, i == _det_mode)
	_det_fleet_box.visible = (_det_mode == DET_MODE_FLEET)
	_det_ws_box.visible = (_det_mode == DET_MODE_WORKSHOP)
	_det_house_box.visible = (_det_mode == DET_MODE_HOUSING)

	var fl_rows: Array = _last_fin2_data.get("fleet_details", []) as Array
	var ws_rows: Array = _last_fin2_data.get("workshop_details", []) as Array
	var hs_rows: Array = _last_fin2_data.get("housing_details", []) as Array
	_render_det_fleets(fl_rows)
	_render_det_workshops(ws_rows)
	_render_det_housings(hs_rows)
	if _det_kpi_cards.size() >= 4:
		var days_d: int = _elapsed_days_for_period(_fin_period_id)
		var titles: Array = []
		var vals: Array = []
		var subs: Array = []
		var cols: Array = [INK_DARK, INK_DARK, INK_DARK, INK_DARK]
		if _det_mode == DET_MODE_FLEET:
			var act_cnt: int = 0
			var fl_net: int = 0
			var tot_ships: int = 0
			for fv in fl_rows:
				var fd: Dictionary = fv as Dictionary
				if not bool(fd.get("is_retired", false)):
					act_cnt += 1
				fl_net += int(fd.get("operating_net_profit_raw", 0))
			for fobj_v in _session.all_player_fleets():
				tot_ships += (fobj_v as Fleet.FleetInstance).ships.size()
			var avg_d: int = _div_round_i64(fl_net, maxi(1, days_d))
			titles = ["在役船隊", "總艦船數", "船隊期內淨利", "日均總淨利"]
			vals = ["%d 隊" % act_cnt, "艦船（%d）" % tot_ships, "%s 兩" % _session.format_signed_money_raw(fl_net, MONEY_DECIMALS), "%s 兩" % _session.format_signed_money_raw(avg_d, MONEY_DECIMALS)]
			subs = ["含歸檔紀錄共 %d 隊" % fl_rows.size(), "本號在冊艦隊編制", "期內合計盈虧", "依期內 %d 日均攤" % maxi(1, days_d)]
			cols = [INK_DARK, INK_DARK, _profit_color(fl_net), _profit_color(avg_d)]
		elif _det_mode == DET_MODE_WORKSHOP:
			var ws_tot_cnt: int = 0
			var ws_rev: int = 0
			var ws_net: int = 0
			for wv in ws_rows:
				var wd: Dictionary = wv as Dictionary
				ws_tot_cnt += int(wd.get("workshop_count", 0))
				ws_rev += int(wd.get("total_revenue_raw", 0))
				ws_net += int(wd.get("operating_net_profit_raw", 0))
			titles = ["工坊群組數", "在營工坊數", "期內總營收", "工坊期內淨利"]
			vals = ["%d 組" % ws_rows.size(), "工坊（%d）" % ws_tot_cnt, "%s 兩" % _session.format_money_raw(ws_rev, MONEY_DECIMALS), "%s 兩" % _session.format_signed_money_raw(ws_net, MONEY_DECIMALS)]
			subs = ["依港與配方分組", "本號全海圖在營工坊", "產出入帳估值", "扣除原料工資與地租"]
			cols = [INK_DARK, INK_DARK, INK_DARK, _profit_color(ws_net)]
		else:
			var hs_tot_cnt: int = 0
			var occ_sum: int = 0
			var hs_net: int = 0
			for hv in hs_rows:
				var hd: Dictionary = hv as Dictionary
				hs_tot_cnt += int(hd.get("housing_count", 0))
				occ_sum += int(hd.get("occupancy_pct", 0))
				hs_net += int(hd.get("operating_net_profit_raw", 0))
			var avg_occ: int = _div_round_i64(occ_sum, hs_rows.size()) if not hs_rows.is_empty() else 0
			titles = ["有宅港口數", "在營民居數", "平均入住率", "民居期內淨利"]
			vals = ["%d 港" % hs_rows.size(), "民居（%d）" % hs_tot_cnt, "%d%%" % avg_occ, "%s 兩" % _session.format_signed_money_raw(hs_net, MONEY_DECIMALS)]
			subs = ["本號持宅港口", "本號全海圖住宅總數", "依有宅港平均", "租金扣除宅地地租"]
			cols = [INK_DARK, INK_DARK, INK_PROFIT if avg_occ >= 70 else INK_DARK, _profit_color(hs_net)]
		for ki in range(4):
			var kc: Dictionary = _det_kpi_cards[ki] as Dictionary
			(kc["title"] as Label).text = String(titles[ki])
			(kc["val"] as Label).text = String(vals[ki])
			(kc["val"] as Label).add_theme_color_override("font_color", cols[ki] as Color)
			(kc["sub"] as Label).text = String(subs[ki])


func _render_det_fleets(rows: Array) -> void:
	var scroll_box: VBoxContainer = _det_fleet_empty.get_parent() as VBoxContainer
	var fleet_by_id: Dictionary = {}
	for fl_v in _session.all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		fleet_by_id[fl.fleet_id] = fl
	var days_n: int = _elapsed_days_for_period(_fin_period_id)

	while _det_fleet_pool.size() < rows.size():
		var cells: Array = [
			_make_cell("", 180, false, INK_DARK, true),
			_make_cell("", 104, false, INK_SUB),
			_make_cell("", 104, false, INK_DARK),
			_make_cell("", 136, true),
			_make_cell("", 140, true),
			_make_cell("", 140, true, INK_DARK, true),
			_make_cell("", 128, true),
		]
		var rw: Dictionary = _make_flat_row_wrap(cells, 36.0, 8, 1, 0.32)
		scroll_box.add_child(rw["wrap"] as Control)
		_det_fleet_pool.append(rw)

	_det_fleet_empty.visible = rows.is_empty()
	for i in range(_det_fleet_pool.size()):
		var rw: Dictionary = _det_fleet_pool[i] as Dictionary
		var wrap: Control = rw["wrap"] as Control
		if i >= rows.size():
			wrap.visible = false
			continue
		wrap.visible = true
		var r: Dictionary = rows[i] as Dictionary
		var fid: String = String(r.get("fleet_id", ""))
		var is_ret: bool = bool(r.get("is_retired", false))
		var nm_txt: String = "退役歸檔船隊"
		var st_txt: String = "已歸檔"
		var comp_txt: String = "—"
		if not is_ret:
			var fl_obj: Fleet.FleetInstance = fleet_by_id.get(fid, null) as Fleet.FleetInstance
			if fl_obj != null:
				nm_txt = _session.fleet_display_name(fl_obj)
				var badge: Dictionary = _session.fleet_status_badge(fl_obj)
				st_txt = String(badge.get("label", "停泊"))
				comp_txt = "艦船（%d）" % fl_obj.ships.size()
			else:
				nm_txt = _sanitize_fleet_label(fid)
				st_txt = "已解編"
		var rev_r: int = int(r.get("total_revenue_raw", 0))
		var cost_r: int = int(r.get("cogs_raw", 0)) + int(r.get("total_opex_raw", 0))
		var net_r: int = int(r.get("operating_net_profit_raw", 0))
		var avg_r: int = _div_round_i64(net_r, days_n)

		var cells: Array = rw["cells"] as Array
		(cells[0] as Label).text = nm_txt
		(cells[1] as Label).text = st_txt
		(cells[2] as Label).text = comp_txt
		(cells[3] as Label).text = _session.format_money_raw(rev_r, MONEY_DECIMALS)
		(cells[4] as Label).text = _session.format_money_raw(cost_r, MONEY_DECIMALS)
		(cells[5] as Label).text = _session.format_signed_money_raw(net_r, MONEY_DECIMALS)
		(cells[5] as Label).add_theme_color_override("font_color", _profit_color(net_r))
		(cells[6] as Label).text = _session.format_signed_money_raw(avg_r, MONEY_DECIMALS)
		(cells[6] as Label).add_theme_color_override("font_color", _profit_color(avg_r))
	_rendered_counts["player_rows"] = rows.size()


func _render_det_workshops(rows: Array) -> void:
	var scroll_box: VBoxContainer = _det_ws_empty.get_parent() as VBoxContainer
	var p_ref: Array = _session.player_account_ref()
	var w = _session.world()
	var qs: int = maxi(1, _session.qty_scale())
	var live_counts: Dictionary = {}
	if w != null:
		for cid_v in _session.all_city_ids_sorted():
			var cid: String = String(cid_v)
			var sim: SingleCitySimulation = w.get_city(cid)
			if sim == null:
				continue
			for ws_v in sim.workshops():
				var ws: SingleCitySimulation.WorkshopState = ws_v
				if _is_player_owner(ws.owner_account, p_ref):
					var k: String = "%s::%s" % [cid, ws.recipe_id]
					live_counts[k] = int(live_counts.get(k, 0)) + 1

	while _det_ws_pool.size() < rows.size():
		var cells: Array = [
			_make_cell("", 140, false, INK_DARK, true),
			_make_cell("", 176, false, INK_DARK),
			_make_cell("", 116, true),
			_make_cell("", 148, true),
			_make_cell("", 156, true),
			_make_cell("", 156, true, INK_DARK, true),
		]
		var rw: Dictionary = _make_flat_row_wrap(cells, 36.0, 8, 1, 0.32)
		scroll_box.add_child(rw["wrap"] as Control)
		_det_ws_pool.append(rw)

	_det_ws_empty.visible = rows.is_empty()
	for i in range(_det_ws_pool.size()):
		var rw: Dictionary = _det_ws_pool[i] as Dictionary
		var wrap: Control = rw["wrap"] as Control
		if i >= rows.size():
			wrap.visible = false
			continue
		wrap.visible = true
		var r: Dictionary = rows[i] as Dictionary
		var cid: String = String(r.get("city_id", ""))
		var rec_id: String = String(r.get("recipe_id", ""))
		var out_gid: String = String(r.get("output_good_id", ""))
		var cnt: int = int(live_counts.get("%s::%s" % [cid, rec_id], 0))
		var out_qty: int = int(r.get("output_qty_raw", 0)) / qs
		var rev_r: int = int(r.get("internal_output_value_raw", 0))
		var cost_r: int = int(r.get("internal_input_cost_raw", 0)) + int(r.get("wages_paid_raw", 0)) + int(r.get("land_rent_raw", 0)) + int(r.get("mothball_maintenance_raw", 0))
		var net_r: int = int(r.get("net_profit_raw", 0))

		var cells: Array = rw["cells"] as Array
		(cells[0] as Label).text = _session.node_name_zh(cid)
		(cells[1] as Label).text = "%s坊（%d）" % [_session.good_name_zh(out_gid), cnt]
		(cells[2] as Label).text = "%s 件" % _session.format_int_comma(out_qty)
		(cells[3] as Label).text = _session.format_money_raw(rev_r, MONEY_DECIMALS)
		(cells[4] as Label).text = _session.format_money_raw(cost_r, MONEY_DECIMALS)
		(cells[5] as Label).text = _session.format_signed_money_raw(net_r, MONEY_DECIMALS)
		(cells[5] as Label).add_theme_color_override("font_color", _profit_color(net_r))


func _render_det_housings(rows: Array) -> void:
	var scroll_box: VBoxContainer = _det_house_empty.get_parent() as VBoxContainer
	while _det_house_pool.size() < rows.size():
		var occ_bar := UIPhysicalBar.new()
		occ_bar.setup(_assets, _themes, UIPhysicalBar.MODE_RATIO, 0, "0%", "", 16, false, 42)
		occ_bar.custom_minimum_size = Vector2(196.0, 22.0)
		occ_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		occ_bar.size_flags_stretch_ratio = 196.0
		occ_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var cells: Array = [
			_make_cell("", 140, false, INK_DARK, true),
			_make_cell("", 136, false, INK_DARK),
			occ_bar,
			_make_cell("", 148, true),
			_make_cell("", 140, true),
			_make_cell("", 156, true, INK_DARK, true),
		]
		var rw: Dictionary = _make_flat_row_wrap(cells, 36.0, 8, 1, 0.32)
		rw["occ_bar"] = occ_bar
		scroll_box.add_child(rw["wrap"] as Control)
		_det_house_pool.append(rw)

	_det_house_empty.visible = rows.is_empty()
	for i in range(_det_house_pool.size()):
		var rw: Dictionary = _det_house_pool[i] as Dictionary
		var wrap: Control = rw["wrap"] as Control
		if i >= rows.size():
			wrap.visible = false
			continue
		wrap.visible = true
		var r: Dictionary = rows[i] as Dictionary
		var cid: String = String(r.get("city_id", ""))
		var b_cnt: int = int(r.get("building_count", 0))
		var beds: int = int(r.get("total_beds", 0))
		var occ: int = int(r.get("occupied_residents", 0))
		var pct: int = clampi(int(r.get("occupancy_pct", 0)), 0, 100)
		var rent_r: int = int(r.get("rent_revenue_raw", 0))
		var lr_r: int = int(r.get("land_rent_raw", 0))
		var net_r: int = int(r.get("net_profit_raw", 0))

		var cells: Array = rw["cells"] as Array
		(cells[0] as Label).text = _session.node_name_zh(cid)
		(cells[1] as Label).text = "民居（%d）" % b_cnt
		var bar: UIPhysicalBar = rw["occ_bar"] as UIPhysicalBar
		bar.set_value(pct, "%d%%" % pct, "已入住 %s 人（共 %s 床位）" % [_session.format_int_comma(occ), _session.format_int_comma(beds)])
		(cells[3] as Label).text = _session.format_money_raw(rent_r, MONEY_DECIMALS)
		(cells[4] as Label).text = _session.format_money_raw(lr_r, MONEY_DECIMALS)
		(cells[5] as Label).text = _session.format_signed_money_raw(net_r, MONEY_DECIMALS)
		(cells[5] as Label).add_theme_color_override("font_color", _profit_color(net_r))


func _render_finance_regional() -> void:
	if _last_fin2_data.is_empty():
		return
	var rs_idx: int = REG_SORT_IDS.find(_reg_sort_id)
	if rs_idx >= 0 and _reg_sort_bar != null:
		_reg_sort_bar.set_active_index(rs_idx, false)

	var reg_ports: Dictionary = _last_fin2_data.get("regional_ports", {}) as Dictionary
	var cs: Dictionary = _last_fin2_data.get("cross_sea_shared", {}) as Dictionary
	var tot_b: Dictionary = _last_fin2_data.get("total_pnl", {}) as Dictionary
	var w = _session.world()
	var p_ref: Array = _session.player_account_ref()

	var items: Array = []
	var tot_ws: int = 0
	var tot_hs: int = 0
	for cid_v in _session.all_city_ids_sorted():
		var cid: String = String(cid_v)
		var pb: Dictionary = reg_ports.get(cid, {}) as Dictionary
		var has_wh: bool = _session.player_has_warehouse_at(cid)
		var inv_raw: int = 0
		var ws_c: int = 0
		var hs_c: int = 0
		if w != null:
			var wh: Warehouse = w.get_player_warehouse(cid, _session.player_id())
			if wh != null:
				inv_raw = wh.total_accounting_inventory_value_raw()
			var sim: SingleCitySimulation = w.get_city(cid)
			if sim != null:
				for ws_v in sim.workshops():
					if _is_player_owner((ws_v as SingleCitySimulation.WorkshopState).owner_account, p_ref):
						ws_c += 1
				for hs_v in sim.housing_buildings():
					if _is_player_owner((hs_v as SingleCitySimulation.HousingBuildingSpec).owner_account, p_ref):
						hs_c += 1
		tot_ws += ws_c
		tot_hs += hs_c
		var rev_r: int = int(pb.get("total_revenue_raw", 0))
		var cost_r: int = int(pb.get("cogs_raw", 0)) + int(pb.get("total_opex_raw", 0))
		var net_r: int = int(pb.get("operating_net_profit_raw", 0))
		if not has_wh and ws_c == 0 and hs_c == 0 and rev_r == 0 and cost_r == 0 and net_r == 0:
			continue
		var marks: PackedStringArray = PackedStringArray()
		if has_wh:
			marks.append("商棧")
		if ws_c > 0:
			marks.append("工坊")
		if hs_c > 0:
			marks.append("民居")
		items.append({
			"city_id": cid,
			"name_zh": _session.node_name_zh(cid),
			"marks_txt": "、".join(marks) if not marks.is_empty() else "無",
			"inv_raw": inv_raw,
			"ws_c": ws_c,
			"hs_c": hs_c,
			"rev_raw": rev_r,
			"cost_raw": cost_r,
			"net_raw": net_r,
		})

	items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ka: int = int(a["net_raw"])
		var kb: int = int(b["net_raw"])
		if _reg_sort_id == REG_SORT_REV:
			ka = int(a["rev_raw"])
			kb = int(b["rev_raw"])
		elif _reg_sort_id == REG_SORT_ASSET:
			ka = int(a["inv_raw"])
			kb = int(b["inv_raw"])
		if ka != kb:
			return ka > kb
		return String(a["city_id"]) < String(b["city_id"]))

	while _reg_row_pool.size() < items.size():
		var cells: Array = [
			_make_cell("", 112, false, INK_DARK, true),
			_make_cell("", 136, false, INK_SUB),
			_make_cell("", 128, true),
			_make_cell("", 76, true),
			_make_cell("", 76, true),
			_make_cell("", 136, true),
			_make_cell("", 142, true),
			_make_cell("", 142, true, INK_DARK, true),
		]
		var rw: Dictionary = _make_flat_row_wrap(cells, 34.0, 8, 1, 0.32)
		_reg_rows_vbox.add_child(rw["wrap"] as Control)
		_reg_row_pool.append(rw)

	_reg_empty_lbl.visible = items.is_empty()
	for i in range(_reg_row_pool.size()):
		var rw: Dictionary = _reg_row_pool[i] as Dictionary
		var wrap: Control = rw["wrap"] as Control
		if i >= items.size():
			wrap.visible = false
			continue
		wrap.visible = true
		var it: Dictionary = items[i] as Dictionary
		var cells: Array = rw["cells"] as Array
		(cells[0] as Label).text = String(it["name_zh"])
		(cells[1] as Label).text = String(it["marks_txt"])
		(cells[2] as Label).text = _session.format_money_raw(int(it["inv_raw"]), MONEY_DECIMALS)
		(cells[3] as Label).text = _session.format_int_comma(int(it["ws_c"]))
		(cells[4] as Label).text = _session.format_int_comma(int(it["hs_c"]))
		(cells[5] as Label).text = _session.format_money_raw(int(it["rev_raw"]), MONEY_DECIMALS)
		(cells[6] as Label).text = _session.format_money_raw(int(it["cost_raw"]), MONEY_DECIMALS)
		var net_r: int = int(it["net_raw"])
		(cells[7] as Label).text = _session.format_signed_money_raw(net_r, MONEY_DECIMALS)
		(cells[7] as Label).add_theme_color_override("font_color", _profit_color(net_r))

	# 固定底部列：跨海共用 ＋ 全號合計
	var cs_rev: int = int(cs.get("total_revenue_raw", 0))
	var cs_cost: int = int(cs.get("cogs_raw", 0)) + int(cs.get("total_opex_raw", 0))
	var cs_net: int = int(cs.get("operating_net_profit_raw", 0))
	var sh_cells: Array = _reg_shared_row["cells"] as Array
	(sh_cells[4] as Label).text = _session.format_money_raw(cs_rev, MONEY_DECIMALS)
	(sh_cells[5] as Label).text = _session.format_money_raw(cs_cost, MONEY_DECIMALS)
	(sh_cells[6] as Label).text = _session.format_signed_money_raw(cs_net, MONEY_DECIMALS)
	(sh_cells[6] as Label).add_theme_color_override("font_color", _profit_color(cs_net))

	var t_rev: int = int(tot_b.get("total_revenue_raw", 0))
	var t_cost: int = int(tot_b.get("cogs_raw", 0)) + int(tot_b.get("total_opex_raw", 0))
	var t_net: int = int(tot_b.get("operating_net_profit_raw", 0))
	var tt_cells: Array = _reg_total_row["cells"] as Array
	(tt_cells[2] as Label).text = _session.format_int_comma(tot_ws)
	(tt_cells[3] as Label).text = _session.format_int_comma(tot_hs)
	(tt_cells[4] as Label).text = _session.format_money_raw(t_rev, MONEY_DECIMALS)
	(tt_cells[5] as Label).text = _session.format_money_raw(t_cost, MONEY_DECIMALS)
	(tt_cells[6] as Label).text = _session.format_signed_money_raw(t_net, MONEY_DECIMALS)
	(tt_cells[6] as Label).add_theme_color_override("font_color", _profit_color(t_net))
	if _reg_kpi_cards.size() >= 4:
		var tot_inv: int = 0
		for it_v in items:
			tot_inv += int((it_v as Dictionary).get("inv_raw", 0))
		var rc0: Dictionary = _reg_kpi_cards[0] as Dictionary
		(rc0["val"] as Label).text = "%d 港" % items.size()
		(rc0["sub"] as Label).text = "工坊（%d）　民居（%d）" % [tot_ws, tot_hs]
		var rc1: Dictionary = _reg_kpi_cards[1] as Dictionary
		(rc1["val"] as Label).text = "%s 兩" % _session.format_money_raw(tot_inv, MONEY_DECIMALS)
		(rc1["sub"] as Label).text = "各港商棧在倉總估值"
		var rc2: Dictionary = _reg_kpi_cards[2] as Dictionary
		(rc2["val"] as Label).text = "%s 兩" % _session.format_signed_money_raw(cs_net, MONEY_DECIMALS)
		(rc2["val"] as Label).add_theme_color_override("font_color", _profit_color(cs_net))
		(rc2["sub"] as Label).text = "跨海與船隊共用盈虧"
		var rc3: Dictionary = _reg_kpi_cards[3] as Dictionary
		(rc3["val"] as Label).text = "%s 兩" % _session.format_signed_money_raw(t_net, MONEY_DECIMALS)
		(rc3["val"] as Label).add_theme_color_override("font_color", _profit_color(t_net))
		(rc3["sub"] as Label).text = "與損益表 0 誤差勾稽"


# ──────────────────────────────────────────────────────────────────────
# 分頁 1：商情私簿（共用 MacroStatsTableView + filtered provider）
# ──────────────────────────────────────────────────────────────────────

func _build_page_private_intel(parent: Control) -> void:
	_page_private_intel = VBoxContainer.new()
	_page_private_intel.name = "PagePrivateIntel"
	_page_private_intel.visible = false
	_page_private_intel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_private_intel.add_theme_constant_override("separation", 8)
	parent.add_child(_page_private_intel)

	_private_intel_table = MacroStatsTableView.new()
	_private_intel_table.name = "AccountingPrivateIntelTable"
	_private_intel_table.setup(_assets, _themes, false, MacroStatsTableView.SCOPE_PLAYER)
	_private_intel_table.set_private_intel_provider(
		func(gid: String, sel_ports: Array, pid: String) -> Dictionary:
			if _session == null:
				return {"ok": false}
			return _session.build_filtered_private_intel_view(gid, sel_ports, pid),
		func(city_id: String) -> String:
			if _session == null:
				return city_id
			return _session.node_name_zh(city_id)
	)
	_private_intel_table.state_changed.connect(func(_sc: String, _pr: String, _st: String) -> void:
		_render_private_intel_page()
	)
	_page_private_intel.add_child(_private_intel_table)


func _render_private_intel_page() -> void:
	if _session == null or _private_intel_table == null:
		return
	var data: Dictionary = _session.build_macro_stats_ui_data(
		MacroStatsTableView.SCOPE_PLAYER,
		_session.player_home_port_id(),
		_private_intel_table.period_id(),
		_private_intel_table.selected_good_id()
	)
	data["qty_scale"] = _session.qty_scale()
	var rows: Array = data.get("port_rows", []) as Array
	for rv in rows:
		var pr: Dictionary = rv as Dictionary
		var pid: String = String(pr.get("port_id", ""))
		pr["has_warehouse"] = _session.player_has_warehouse_at(pid)
	_private_intel_table.update_data(data)


func get_private_intel_table() -> MacroStatsTableView:
	return _private_intel_table


# ──────────────────────────────────────────────────────────────────────
# 公開生命週期與頁籤 API
# ──────────────────────────────────────────────────────────────────────

func open_modal(initial_tab: int = 0, initial_subtab: int = 0) -> void:
	if initial_tab >= TAB_OVERVIEW and initial_tab <= TAB_MARKET_SHARE:
		_active_tab = initial_tab
	if initial_subtab >= FIN_SUB_OVERVIEW and initial_subtab <= FIN_SUB_REGIONAL:
		_fin_subtab = initial_subtab
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	refresh()


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func toggle_modal() -> void:
	if visible:
		close_modal()
	else:
		open_modal()


func set_active_tab(tab_idx: int) -> void:
	_active_tab = clampi(tab_idx, TAB_OVERVIEW, TAB_MARKET_SHARE)
	if visible:
		_sync_tab_visibility()
		_render_active_page()


func set_finance_subtab(sub_idx: int) -> void:
	_fin_subtab = clampi(sub_idx, FIN_SUB_OVERVIEW, FIN_SUB_REGIONAL)
	if visible and _active_tab == TAB_OVERVIEW:
		_render_finance_page()


func active_tab() -> int:
	return _active_tab


func finance_subtab() -> int:
	return _fin_subtab


func last_report_data() -> Dictionary:
	return _last_report_data


func rendered_row_counts() -> Dictionary:
	return _rendered_counts.duplicate()


func refresh() -> void:
	if _session == null or not _session.is_ready():
		return
	_plaque.set_title(
		"%s　帳房財務總冊" % _session.player_display_name(),
		_session.format_jiajing_datetime()
	)
	_sync_tab_visibility()
	_render_active_page()


func _sync_tab_visibility() -> void:
	_main_tab_bar.set_active_index(_active_tab, false)
	_page_finance.visible = (_active_tab == TAB_OVERVIEW)
	if _page_private_intel != null:
		_page_private_intel.visible = (_active_tab == TAB_PRIVATE_INTEL)
	if _page_merchants != null:
		_page_merchants.visible = (_active_tab == TAB_MERCHANTS)
	if _page_gazette != null:
		_page_gazette.visible = (_active_tab == TAB_GAZETTE)
	if _page_market_share != null:
		_page_market_share.visible = (_active_tab == TAB_MARKET_SHARE)


func _render_active_page() -> void:
	if _session == null or not _session.is_ready():
		return
	_rendered_counts["tab_count"] = TAB_LABELS.size()
	if _active_tab == TAB_MERCHANTS:
		_render_merchants_page()
		return
	if _active_tab == TAB_GAZETTE:
		_render_gazette_page()
		return
	if _active_tab == TAB_MARKET_SHARE:
		_render_market_share_page()
		return
	if _active_tab == TAB_PRIVATE_INTEL:
		_render_private_intel_page()
		return
	_render_finance_page()


# ──────────────────────────────────────────────────────────────────────
# 分頁 2：天下商號榜 ／ 分頁 3：海疆港誌（11 欄單一語意）
# ──────────────────────────────────────────────────────────────────────

func _make_prefix_label(parent: Control, txt: String) -> Label:
	var lbl := Label.new()
	lbl.text = txt
	lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl.add_theme_font_override("font", _themes.bold_font())
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", INK_SUB)
	parent.add_child(lbl)
	return lbl


func _make_short_v_divider(parent: Control) -> void:
	var slot := Control.new()
	slot.name = "ShortInkVDivider"
	slot.custom_minimum_size = Vector2(10.0, 24.0)
	slot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	slot.add_to_group("ui_decorative")
	parent.add_child(slot)
	var dv := UIInkDivider.new()
	dv.setup(_assets, 8, 0)
	dv.custom_minimum_size = Vector2(24.0, 8.0)
	dv.size = Vector2(24.0, 8.0)
	dv.position = Vector2(9.0, 0.0)
	dv.rotation_degrees = 90.0
	dv.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dv.add_to_group("ui_decorative")
	slot.add_child(dv)


func _ensure_sort_arrow_icon(btn: Button) -> TextureRect:
	var existing: TextureRect = btn.get_node_or_null("SortArrowIcon") as TextureRect
	if existing != null:
		return existing
	var tex: Texture2D = _assets.get_scaled_icon_texture("UI_Glyph_Dropdown_Arrow", SORT_ARROW_ICON_PX)
	if tex == null:
		return null
	var ic := TextureRect.new()
	ic.name = "SortArrowIcon"
	ic.texture = tex
	ic.custom_minimum_size = Vector2(float(SORT_ARROW_ICON_PX), float(SORT_ARROW_ICON_PX))
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.anchor_left = 1.0
	ic.anchor_right = 1.0
	ic.anchor_top = 0.5
	ic.anchor_bottom = 0.5
	ic.offset_left = -float(SORT_ARROW_ICON_PX + 8)
	ic.offset_right = -8.0
	ic.offset_top = -float(SORT_ARROW_ICON_PX) * 0.5
	ic.offset_bottom = float(SORT_ARROW_ICON_PX) * 0.5
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ic.add_to_group("ui_decorative")
	btn.add_child(ic)
	return ic


func _refresh_sort_bar_arrows(bar: UITabBar, labels: Array, ids: Array, active_id: String, ascending: bool = false) -> void:
	if bar == null:
		return
	var buttons: Array[Button] = bar.get_buttons()
	for i in range(labels.size()):
		var is_act: bool = (String(ids[i]) == active_id)
		bar.set_tab_label(i, String(labels[i]))
		if i < buttons.size():
			var ic: TextureRect = _ensure_sort_arrow_icon(buttons[i])
			if ic != null:
				ic.visible = is_act
				ic.flip_v = ascending


func _make_sort_bar(parent: Control, name_s: String, labels: Array, ids: Array, on_pick: Callable) -> UITabBar:
	var bar := UITabBar.new()
	bar.name = name_s
	var items: Array = []
	for i in range(labels.size()):
		items.append({"id": String(ids[i]), "label": String(labels[i])})
	bar.setup(_assets, _themes, items, 0, false, 34)
	bar.custom_minimum_size = Vector2(float(SORT_BAR_ITEM_MIN_W_PX * labels.size()), 34.0)
	bar.tab_changed.connect(func(idx: int, _tid: String) -> void: on_pick.call(idx))
	parent.add_child(bar)
	return bar


func _header_cells(cols: Array, tips_map: Dictionary = {}) -> Array:
	var out: Array = []
	var count_tips: Dictionary = {
		"貨棧數": "貨棧據點數",
		"工坊數": "實業工坊數",
		"民居數": "民居院落數",
	}
	for c in cols:
		var lbl_txt: String = String(c[0])
		var w_px: int = int(c[1])
		var is_right: bool = bool(c[2])
		var icon_key: String = String(c[3]) if c.size() >= 4 else ""
		if not icon_key.is_empty():
			var tex: Texture2D = _assets.get_texture(icon_key)
			if tex != null:
				var wrap := CenterContainer.new()
				wrap.custom_minimum_size = Vector2(float(w_px), 24.0)
				wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				wrap.size_flags_stretch_ratio = float(w_px)
				wrap.tooltip_text = String(count_tips.get(lbl_txt, lbl_txt))
				wrap.mouse_filter = Control.MOUSE_FILTER_STOP
				var ihb := HBoxContainer.new()
				ihb.alignment = BoxContainer.ALIGNMENT_CENTER
				ihb.add_theme_constant_override("separation", 3)
				ihb.mouse_filter = Control.MOUSE_FILTER_IGNORE
				var ic := TextureRect.new()
				ic.texture = tex
				ic.custom_minimum_size = Vector2(16.0, 16.0)
				ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
				ic.add_to_group("ui_decorative")
				ihb.add_child(ic)
				var ilbl := Label.new()
				ilbl.text = lbl_txt
				ilbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				ilbl.add_theme_font_override("font", _themes.bold_font())
				ilbl.add_theme_font_size_override("font_size", 13)
				ilbl.add_theme_color_override("font_color", INK_BRONZE)
				ilbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
				ihb.add_child(ilbl)
				wrap.add_child(ihb)
				out.append(wrap)
				continue
		var cell: Label = _make_cell(lbl_txt, w_px, is_right, INK_BRONZE, true, true, 12)
		if count_tips.has(lbl_txt):
			cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			cell.tooltip_text = String(count_tips[lbl_txt])
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif tips_map.has(lbl_txt):
			cell.tooltip_text = String(tips_map[lbl_txt])
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif lbl_txt == "總資產":
			cell.tooltip_text = MERCHANT_WEALTH_BASIS_NOTE
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif lbl_txt == "總人口":
			cell.tooltip_text = "全港居民總數（懸停各列可檢視各階層人數佔比與時效）"
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif lbl_txt == "貧民":
			cell.tooltip_text = "貧民階層人數（主食與日用消耗主力）"
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif lbl_txt == "中產":
			cell.tooltip_text = "中產階層人數（日用品與民生商貨主力）"
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif lbl_txt == "精英與富戶" or lbl_txt == "富戶":
			cell.tooltip_text = "精英與富戶合計人數（奢侈品與高價商貨主力）"
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif lbl_txt == "實質港稅":
			cell.tooltip_text = "本港貿易實質稅率（含政權與港區加減成）"
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		elif lbl_txt == "近月盈虧":
			cell.tooltip_text = "依上方統計區間顯示營業淨利；懸停數值列可檢視營業收入"
			cell.mouse_filter = Control.MOUSE_FILTER_STOP
		if lbl_txt in ["水深", "船塢", "規模", "本號據點", "情報時效"]:
			cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		out.append(cell)
	return out


func _set_row_kind(entry: Dictionary, kind: String) -> void:
	if String(entry["kind"]) == kind:
		return
	entry["kind"] = kind
	var p: PanelContainer = entry["panel"] as PanelContainer
	p.add_theme_stylebox_override("panel", _row_sb_player if kind == "player" else _row_sb_empty)


func _set_signed_cell(lbl: Label, raw_val: int, txt: String) -> void:
	lbl.text = txt
	lbl.add_theme_color_override("font_color", _profit_color(raw_val))


func _merchant_cash_raw(owner_id: String, is_player: bool) -> int:
	if _session == null or owner_id.is_empty():
		return 0
	var ldg: Ledger = _session.ledger()
	if ldg == null:
		return 0
	var acct_type: int = Ledger.AccountType.PLAYER if is_player else Ledger.AccountType.TRADER
	var idx: int = ldg.find_account(acct_type, owner_id)
	return ldg.balance_of(idx) if idx >= 0 else 0


func _build_net_worth_tooltip(liq_raw: int, cip_raw: int, fix_raw: int, total_raw: int, cash_raw: int = -1) -> String:
	var lines: PackedStringArray = PackedStringArray()
	lines.append("總資產構成（流動資金加在建預付加固定資產）")
	if cash_raw >= 0:
		lines.append("現銀餘額：%s 兩" % _session.format_money_raw(cash_raw, MONEY_DECIMALS))
	lines.append("流動資金（現銀加存貨）：%s 兩" % _session.format_money_raw(liq_raw, MONEY_DECIMALS))
	lines.append("在建預付：%s 兩" % _session.format_money_raw(cip_raw, MONEY_DECIMALS))
	lines.append("固定資產（船隊與實業）：%s 兩" % _session.format_money_raw(fix_raw, MONEY_DECIMALS))
	lines.append("總資產合計：%s 兩" % _session.format_money_raw(total_raw, MONEY_DECIMALS))
	return "\n".join(lines)


func _build_page_merchants(parent: Control) -> void:
	_page_merchants = VBoxContainer.new()
	_page_merchants.name = "PageMerchants"
	_page_merchants.visible = false
	_page_merchants.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_merchants.add_theme_constant_override("separation", 6)
	parent.add_child(_page_merchants)

	_merchant_rank_lbl = Label.new()
	_merchant_rank_lbl.name = "MerchantRankBar"
	_merchant_rank_lbl.add_theme_font_override("font", _themes.bold_font())
	_merchant_rank_lbl.add_theme_font_size_override("font_size", 18)
	_merchant_rank_lbl.add_theme_color_override("font_color", INK_LOSS)
	_page_merchants.add_child(_merchant_rank_lbl)

	var tools_row := HBoxContainer.new()
	tools_row.add_theme_constant_override("separation", 8)
	_page_merchants.add_child(tools_row)
	_make_prefix_label(tools_row, "區間：")
	_merchant_period_bar = _make_sort_bar(tools_row, "MerchantPeriodBar", MERCHANT_PERIOD_LABELS, MERCHANT_PERIOD_IDS, func(i: int) -> void:
		_merchant_period_id = String(MERCHANT_PERIOD_IDS[i])
		_render_merchants_page())
	_merchant_period_bar.custom_minimum_size.x = float(PERIOD_BAR_ITEM_MIN_W_PX * MERCHANT_PERIOD_LABELS.size())
	var tools_gap := Control.new()
	tools_gap.custom_minimum_size = Vector2(16.0, 0.0)
	tools_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tools_row.add_child(tools_gap)
	_make_prefix_label(tools_row, "排序：")
	_merchant_sort_bar = _make_sort_bar(tools_row, "MerchantSortBar", MERCHANT_SORT_LABELS, MERCHANT_SORT_IDS, func(i: int) -> void:
		_merchant_sort_key = String(MERCHANT_SORT_IDS[i])
		_render_merchants_page())
	_refresh_sort_bar_arrows(_merchant_sort_bar, MERCHANT_SORT_LABELS, MERCHANT_SORT_IDS, _merchant_sort_key)

	_merchant_note_lbl = Label.new()
	_merchant_note_lbl.name = "MerchantPeriodNote"
	_merchant_note_lbl.custom_minimum_size = Vector2(0.0, 18.0)
	_merchant_note_lbl.visible = true
	_merchant_note_lbl.add_theme_font_size_override("font_size", 12)
	_merchant_note_lbl.add_theme_color_override("font_color", INK_SUB)
	_page_merchants.add_child(_merchant_note_lbl)

	var card := UIPaperGridFrame.new()
	card.setup(_assets, _themes)
	card.name = "MerchantPaperFrame"
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_merchants.add_child(card)
	var body: VBoxContainer = _make_inset_body(card)
	body.add_child(_make_pad(TABLE_CARD_PAD_TOP_PX))

	var m_hdr_d: Dictionary = _make_flat_row_wrap(_header_cells(MERCHANT_COLUMNS), 30.0, 10, 2, 0.72)
	(m_hdr_d["panel"] as PanelContainer).name = "MerchantHeaderRow"
	_add_header_gutter(m_hdr_d["hbox"] as HBoxContainer)
	body.add_child(m_hdr_d["wrap"] as Control)

	var rows_box: VBoxContainer = _make_rank_scroll(body, "MerchantRowsScroll", MERCHANT_ROW_H + RANK_ROW_DIV_H)
	var m_scroll: ScrollContainer = body.get_node_or_null("MerchantRowsScroll") as ScrollContainer
	if m_scroll != null and m_scroll.get_v_scroll_bar() != null:
		m_scroll.get_v_scroll_bar().value_changed.connect(func(_v: float) -> void: _sync_merchant_pinned_visibility())
		m_scroll.resized.connect(_sync_merchant_pinned_visibility)
	body.add_child(_make_pad(TABLE_CARD_PAD_BOTTOM_PX))
	for r in range(MERCHANT_ROW_COUNT_HINT):
		var cells: Array = []
		var w_top: Label = null
		var w_sub: Label = null
		for ci in range(MERCHANT_COLUMNS.size()):
			var c: Array = MERCHANT_COLUMNS[ci]
			if ci == MERCHANT_WEALTH_COL:
				var w_box := VBoxContainer.new()
				w_box.name = "WealthCell"
				w_box.custom_minimum_size = Vector2(float(c[1]), 38.0)
				w_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				w_box.size_flags_stretch_ratio = float(c[1])
				w_box.alignment = BoxContainer.ALIGNMENT_CENTER
				w_box.add_theme_constant_override("separation", 0)
				w_box.mouse_filter = Control.MOUSE_FILTER_STOP
				w_top = Label.new()
				w_top.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				w_top.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				w_top.clip_text = true
				w_top.add_theme_font_size_override("font_size", 13)
				w_top.add_theme_color_override("font_color", INK_DARK)
				_themes.apply_bold_numeric_font(w_top)
				w_top.mouse_filter = Control.MOUSE_FILTER_IGNORE
				w_box.add_child(w_top)
				w_sub = Label.new()
				w_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				w_sub.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				w_sub.clip_text = true
				w_sub.add_theme_font_size_override("font_size", 12)
				w_sub.add_theme_color_override("font_color", INK_SUB)
				_themes.apply_numeric_font(w_sub)
				w_sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
				w_box.add_child(w_sub)
				cells.append(w_box)
			else:
				var cell: Label = _make_cell("", int(c[1]), bool(c[2]))
				if ci >= MERCHANT_COUNT_COL_START and ci <= MERCHANT_COUNT_COL_END:
					cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				if ci == 1 or ci == 2 or ci == 4 or ci == MERCHANT_NET_COL:
					cell.mouse_filter = Control.MOUSE_FILTER_STOP
				cells.append(cell)
		var rw: Dictionary = _make_flat_row_wrap(cells, MERCHANT_ROW_H, 10, 1, 0.30)
		var panel: PanelContainer = rw["panel"] as PanelContainer
		panel.name = "MerchantRow_%d" % r
		panel.mouse_filter = Control.MOUSE_FILTER_PASS
		(rw["wrap"] as Control).visible = false
		rows_box.add_child(rw["wrap"] as Control)
		rw["wealth_top"] = w_top
		rw["wealth_sub"] = w_sub
		_merchant_rows.append(rw)

	# 若本號跌出前 8 名，固定於榜尾顯示本號高亮現況列
	_merchant_pinned_div = UIInkDivider.new()
	_merchant_pinned_div.setup(_assets, 4, 2)
	_merchant_pinned_div.visible = false
	body.add_child(_merchant_pinned_div)
	var p_cells: Array = []
	var pw_top: Label = null
	var pw_sub: Label = null
	for ci in range(MERCHANT_COLUMNS.size()):
		var c: Array = MERCHANT_COLUMNS[ci]
		if ci == MERCHANT_WEALTH_COL:
			var pw_box := VBoxContainer.new()
			pw_box.name = "PinnedWealthCell"
			pw_box.custom_minimum_size = Vector2(float(c[1]), 38.0)
			pw_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			pw_box.size_flags_stretch_ratio = float(c[1])
			pw_box.alignment = BoxContainer.ALIGNMENT_CENTER
			pw_box.add_theme_constant_override("separation", 0)
			pw_box.mouse_filter = Control.MOUSE_FILTER_STOP
			pw_top = Label.new()
			pw_top.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			pw_top.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			pw_top.clip_text = true
			pw_top.add_theme_font_size_override("font_size", 13)
			pw_top.add_theme_color_override("font_color", INK_DARK)
			_themes.apply_bold_numeric_font(pw_top)
			pw_top.mouse_filter = Control.MOUSE_FILTER_IGNORE
			pw_box.add_child(pw_top)
			pw_sub = Label.new()
			pw_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			pw_sub.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			pw_sub.clip_text = true
			pw_sub.add_theme_font_size_override("font_size", 12)
			pw_sub.add_theme_color_override("font_color", INK_SUB)
			_themes.apply_numeric_font(pw_sub)
			pw_sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
			pw_box.add_child(pw_sub)
			p_cells.append(pw_box)
		else:
			var p_cell: Label = _make_cell("", int(c[1]), bool(c[2]))
			if ci >= MERCHANT_COUNT_COL_START and ci <= MERCHANT_COUNT_COL_END:
				p_cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			if ci == 1 or ci == 2 or ci == 4 or ci == MERCHANT_NET_COL:
				p_cell.mouse_filter = Control.MOUSE_FILTER_STOP
			p_cells.append(p_cell)
	_merchant_pinned_row = _make_flat_row_wrap(p_cells, MERCHANT_ROW_H, 10, 0, 0.0)
	_add_header_gutter(_merchant_pinned_row["hbox"] as HBoxContainer)
	var p_panel: PanelContainer = _merchant_pinned_row["panel"] as PanelContainer
	p_panel.name = "MerchantPinnedPlayerRow"
	p_panel.mouse_filter = Control.MOUSE_FILTER_PASS
	_set_row_kind(_merchant_pinned_row, "player")
	(_merchant_pinned_row["wrap"] as Control).visible = false
	_merchant_pinned_row["wealth_top"] = pw_top
	_merchant_pinned_row["wealth_sub"] = pw_sub
	body.add_child(_merchant_pinned_row["wrap"] as Control)

	var kpi_grid := GridContainer.new()
	kpi_grid.name = "MerchantSummaryStrip"
	kpi_grid.columns = 4
	kpi_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	kpi_grid.add_theme_constant_override("h_separation", 12)
	kpi_grid.add_theme_constant_override("v_separation", 8)
	_page_merchants.add_child(kpi_grid)
	var kpi_titles: PackedStringArray = ["榜首商號", "與榜首身家差", "本號對比同業淨利", "群雄平均規模"]
	for kt in kpi_titles:
		_merchant_kpi_cards.append(_make_kpi_card_slot(kpi_grid, kt))

	var wealth_basis_lbl := Label.new()
	wealth_basis_lbl.name = "MerchantWealthBasisNote"
	wealth_basis_lbl.custom_minimum_size = Vector2(0.0, 18.0)
	wealth_basis_lbl.text = MERCHANT_WEALTH_BASIS_NOTE
	wealth_basis_lbl.add_theme_font_size_override("font_size", 12)
	wealth_basis_lbl.add_theme_color_override("font_color", INK_SUB)
	_page_merchants.add_child(wealth_basis_lbl)


func _render_merchants_page() -> void:
	if _session == null or _page_merchants == null:
		return
	_refresh_sort_bar_arrows(_merchant_sort_bar, MERCHANT_SORT_LABELS, MERCHANT_SORT_IDS, _merchant_sort_key)
	var data: Dictionary = _session.build_merchant_ranking_data(_merchant_period_id, _merchant_sort_key)
	var rows: Array = data.get("rows", [])
	_merchant_rank_lbl.text = String(data.get("rank_text", "")).replace("·", "　").replace("・", "　")
	_merchant_note_lbl.text = String(data.get("period_note", "")).replace("·", "　").replace("・", "　").replace("。", "")
	_merchant_note_lbl.visible = true
	for i in range(_merchant_rows.size()):
		var ent: Dictionary = _merchant_rows[i] as Dictionary
		var wrap: Control = ent["wrap"] as Control
		var panel: PanelContainer = ent["panel"] as PanelContainer
		if i >= rows.size():
			wrap.visible = false
			panel.visible = false
			continue
		var rd: Dictionary = rows[i] as Dictionary
		wrap.visible = true
		panel.visible = true
		var is_p: bool = bool(rd["is_player"])
		var owner_id: String = String(rd.get("owner_id", ""))
		_set_row_kind(ent, "player" if is_p else "row")
		var cells: Array = ent["cells"] as Array
		var wealth_raw: int = int(rd.get("wealth_raw", 0))
		var cash_raw: int = _merchant_cash_raw(owner_id, is_p)
		var has_bd: bool = (
			rd.has("wealth_liquid_raw")
			or rd.has("wealth_cip_raw")
			or rd.has("wealth_fixed_raw")
		)
		var liq_raw: int = int(rd.get("wealth_liquid_raw", wealth_raw if not has_bd else 0))
		var cip_raw: int = int(rd.get("wealth_cip_raw", 0))
		var fix_raw: int = int(rd.get("wealth_fixed_raw", 0))
		var name_zh: String = String(rd.get("name_zh", ""))
		var home_zh: String = String(rd.get("home_port_zh", GameSession.NO_VALUE_DASH))
		var circle_zh: String = String(rd.get("circle_zh", GameSession.NO_VALUE_DASH))
		var title_txt: String = String(rd.get("title_text", GameSession.NO_VALUE_DASH))
		var ships_i: int = int(rd.get("ships", 0))
		var cap_i: int = int(rd.get("capacity", 0))
		var ships_txt: String = String(rd.get("ship_count_text", _session.format_int_comma(ships_i)))
		var cap_txt: String = String(rd.get("capacity_text", _session.format_int_comma(cap_i)))

		(cells[0] as Label).text = str(int(rd["rank"]))
		var nm_lbl: Label = cells[1] as Label
		nm_lbl.text = ("【本號】" + name_zh) if is_p else name_zh
		nm_lbl.tooltip_text = "%s\n商譽頭銜：%s" % [name_zh, title_txt]
		var home_lbl: Label = cells[2] as Label
		home_lbl.text = home_zh
		home_lbl.tooltip_text = "主港：%s\n所屬商圈：%s" % [home_zh, circle_zh]

		var wealth_cell: Control = cells[MERCHANT_WEALTH_COL] as Control
		var w_top: Label = ent.get("wealth_top", null) as Label
		var w_sub: Label = ent.get("wealth_sub", null) as Label
		if w_top != null:
			w_top.text = String(rd.get("wealth_text", _session.format_money_raw(wealth_raw, MONEY_DECIMALS)))
		if w_sub != null:
			w_sub.text = "現銀 %s" % _session.format_money_raw(cash_raw, MONEY_DECIMALS)
		wealth_cell.mouse_filter = Control.MOUSE_FILTER_STOP
		wealth_cell.tooltip_text = _build_net_worth_tooltip(liq_raw, cip_raw, fix_raw, wealth_raw, cash_raw)

		var fleet_lbl: Label = cells[4] as Label
		fleet_lbl.text = "%s 艘　%s 格" % [ships_txt, cap_txt]
		fleet_lbl.tooltip_text = "艦船（%s）\n總艙容：%s 格" % [ships_txt, cap_txt]
		(cells[5] as Label).text = str(int(rd.get("warehouses", 0)))
		(cells[6] as Label).text = str(int(rd.get("workshops", 0)))
		(cells[7] as Label).text = str(int(rd.get("housings", 0)))

		var net_lbl: Label = cells[MERCHANT_NET_COL] as Label
		_set_signed_cell(net_lbl, int(rd["net_raw"]), String(rd["net_text"]))
		net_lbl.tooltip_text = "營業收入：%s 兩\n營業淨利：%s 兩" % [String(rd.get("revenue_text", "0.00")), String(rd.get("net_text", "0.00"))]
		(panel as Control).tooltip_text = "%s　主港 %s" % [name_zh, home_zh]
	_rendered_counts["merchant_rows"] = rows.size()

	if _merchant_kpi_cards.size() >= 4:
		var leader_rd: Dictionary = {}
		var player_rd: Dictionary = {}
		var total_net_raw: int = 0
		var peer_cnt: int = 0
		var peer_ships: int = 0
		var peer_cap: int = 0
		var peer_props: int = 0
		for rv in rows:
			var r_d: Dictionary = rv as Dictionary
			if leader_rd.is_empty() or int(r_d.get("wealth_raw", 0)) > int(leader_rd.get("wealth_raw", 0)):
				leader_rd = r_d
			if bool(r_d.get("is_player", false)):
				player_rd = r_d
			else:
				peer_cnt += 1
				total_net_raw += int(r_d.get("net_raw", 0))
				peer_ships += int(r_d.get("ships", 0))
				peer_cap += int(r_d.get("capacity", 0))
				peer_props += int(r_d.get("warehouses", 0)) + int(r_d.get("workshops", 0)) + int(r_d.get("housings", 0))
		var c0: Dictionary = _merchant_kpi_cards[0] as Dictionary
		if not leader_rd.is_empty():
			(c0["val"] as Label).text = String(leader_rd.get("name_zh", GameSession.NO_VALUE_DASH))
			(c0["sub"] as Label).text = "總身家 %s 兩" % _session.format_money_raw(int(leader_rd.get("wealth_raw", 0)), MONEY_DECIMALS)
		var c1: Dictionary = _merchant_kpi_cards[1] as Dictionary
		if not leader_rd.is_empty() and not player_rd.is_empty():
			var gap_raw: int = int(player_rd.get("wealth_raw", 0)) - int(leader_rd.get("wealth_raw", 0))
			if String(player_rd.get("name_zh", "")) == String(leader_rd.get("name_zh", "")) and gap_raw == 0:
				(c1["val"] as Label).text = "本號暫居榜首"
				(c1["val"] as Label).add_theme_color_override("font_color", INK_PROFIT)
				(c1["sub"] as Label).text = "共 %d 家同業競逐" % rows.size()
			else:
				(c1["val"] as Label).text = "%s 兩" % _session.format_signed_money_raw(gap_raw, MONEY_DECIMALS)
				(c1["val"] as Label).add_theme_color_override("font_color", INK_LOSS if gap_raw < 0 else INK_PROFIT)
				(c1["sub"] as Label).text = "本號現居第 %d 名" % int(player_rd.get("rank", 0))
		var c2: Dictionary = _merchant_kpi_cards[2] as Dictionary
		if peer_cnt > 0 and not player_rd.is_empty():
			var p_net_raw: int = int(player_rd.get("net_raw", 0))
			var avg_net_raw: int = total_net_raw / peer_cnt
			(c2["val"] as Label).text = "%s 兩" % _session.format_signed_money_raw(p_net_raw, MONEY_DECIMALS)
			(c2["val"] as Label).add_theme_color_override("font_color", _profit_color(p_net_raw))
			(c2["sub"] as Label).text = "同業均值 %s 兩" % _session.format_signed_money_raw(avg_net_raw, MONEY_DECIMALS)
		var c3: Dictionary = _merchant_kpi_cards[3] as Dictionary
		if peer_cnt > 0:
			(c3["val"] as Label).text = "%d 艘　%d 格" % [peer_ships / peer_cnt, peer_cap / peer_cnt]
			(c3["sub"] as Label).text = "同業平均實業 %d 處" % (peer_props / peer_cnt)
	if not _merchant_pinned_row.is_empty():
		var pin_wrap: Control = _merchant_pinned_row["wrap"] as Control
		var pin_panel: PanelContainer = _merchant_pinned_row["panel"] as PanelContainer
		var p_row_data: Dictionary = {}
		var p_row_idx: int = -1
		for ri_p in range(rows.size()):
			var rdp: Dictionary = rows[ri_p] as Dictionary
			if bool(rdp.get("is_player", false)):
				p_row_data = rdp
				p_row_idx = ri_p
				break
		var show_pin: bool = (not p_row_data.is_empty()) and p_row_idx >= 8
		if _merchant_pinned_div != null:
			_merchant_pinned_div.visible = show_pin
		pin_wrap.visible = show_pin
		pin_panel.visible = show_pin
		if show_pin:
			var p_cells_arr: Array = _merchant_pinned_row["cells"] as Array
			var p_owner_id: String = String(p_row_data.get("owner_id", ""))
			var p_w_raw: int = int(p_row_data.get("wealth_raw", 0))
			var p_c_raw: int = _merchant_cash_raw(p_owner_id, true)
			var p_name_zh: String = String(p_row_data.get("name_zh", ""))
			var p_home_zh: String = String(p_row_data.get("home_port_zh", GameSession.NO_VALUE_DASH))
			var p_ships_txt: String = String(p_row_data.get("ship_count_text", _session.format_int_comma(int(p_row_data.get("ships", 0)))))
			var p_cap_txt: String = String(p_row_data.get("capacity_text", _session.format_int_comma(int(p_row_data.get("capacity", 0)))))
			(p_cells_arr[0] as Label).text = str(int(p_row_data["rank"]))
			(p_cells_arr[1] as Label).text = "【本號】" + p_name_zh
			(p_cells_arr[2] as Label).text = p_home_zh
			var pin_wt: Label = _merchant_pinned_row.get("wealth_top", null) as Label
			var pin_ws: Label = _merchant_pinned_row.get("wealth_sub", null) as Label
			if pin_wt != null:
				pin_wt.text = String(p_row_data.get("wealth_text", _session.format_money_raw(p_w_raw, MONEY_DECIMALS)))
			if pin_ws != null:
				pin_ws.text = "現銀 %s" % _session.format_money_raw(p_c_raw, MONEY_DECIMALS)
			(p_cells_arr[4] as Label).text = "%s 艘　%s 格" % [p_ships_txt, p_cap_txt]
			(p_cells_arr[5] as Label).text = str(int(p_row_data.get("warehouses", 0)))
			(p_cells_arr[6] as Label).text = str(int(p_row_data.get("workshops", 0)))
			(p_cells_arr[7] as Label).text = str(int(p_row_data.get("housings", 0)))
			_set_signed_cell(p_cells_arr[MERCHANT_NET_COL] as Label, int(p_row_data["net_raw"]), String(p_row_data["net_text"]))
			pin_panel.tooltip_text = "本號位列第 %d 名　主港 %s" % [int(p_row_data["rank"]), p_home_zh]
		_merchant_pinned_row["player_idx"] = p_row_idx
		_merchant_pinned_row["eligible"] = show_pin
		call_deferred("_sync_merchant_pinned_visibility")
	else:
		_merchant_pinned_row["eligible"] = false


func _sync_merchant_pinned_visibility() -> void:
	if _merchant_pinned_row.is_empty():
		return
	var pin_wrap: Control = _merchant_pinned_row["wrap"] as Control
	var pin_panel: PanelContainer = _merchant_pinned_row["panel"] as PanelContainer
	if not bool(_merchant_pinned_row.get("eligible", false)):
		if _merchant_pinned_div != null:
			_merchant_pinned_div.visible = false
		pin_wrap.visible = false
		pin_panel.visible = false
		return
	var p_visible_in_scroll: bool = false
	var m_scroll: ScrollContainer = _page_merchants.find_child("MerchantRowsScroll", true, false) as ScrollContainer if _page_merchants != null else null
	if m_scroll != null and m_scroll.is_visible_in_tree():
		var p_idx: int = int(_merchant_pinned_row.get("player_idx", -1))
		if p_idx >= 0 and p_idx < _merchant_rows.size():
			var p_rw: Dictionary = _merchant_rows[p_idx] as Dictionary
			var p_row_wrap: Control = p_rw.get("wrap", null) as Control
			if p_row_wrap != null and p_row_wrap.visible:
				var sv_rect: Rect2 = m_scroll.get_global_rect()
				var pr_rect: Rect2 = p_row_wrap.get_global_rect()
				if sv_rect.size.y > 4.0 and pr_rect.size.y > 4.0:
					if pr_rect.position.y >= sv_rect.position.y - 2.0 and pr_rect.end.y <= sv_rect.end.y + 2.0:
						p_visible_in_scroll = true
	var should_show: bool = not p_visible_in_scroll
	if _merchant_pinned_div != null:
		_merchant_pinned_div.visible = should_show
	pin_wrap.visible = should_show
	pin_panel.visible = should_show


func _build_page_gazette(parent: Control) -> void:
	_page_gazette = VBoxContainer.new()
	_page_gazette.name = "PageGazette"
	_page_gazette.visible = false
	_page_gazette.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_gazette.add_theme_constant_override("separation", 6)
	parent.add_child(_page_gazette)

	_gazette_summary_lbl = Label.new()
	_gazette_summary_lbl.name = "GazetteSummaryBar"
	_gazette_summary_lbl.add_theme_font_override("font", _themes.bold_font())
	_gazette_summary_lbl.add_theme_font_size_override("font_size", 18)
	_gazette_summary_lbl.add_theme_color_override("font_color", INK_BRONZE)
	_page_gazette.add_child(_gazette_summary_lbl)

	var tools_row := HBoxContainer.new()
	tools_row.add_theme_constant_override("separation", 8)
	_page_gazette.add_child(tools_row)
	_make_prefix_label(tools_row, "排序：")
	_gazette_sort_bar = _make_sort_bar(tools_row, "GazetteSortBar", GAZETTE_SORT_LABELS, GAZETTE_SORT_IDS, func(i: int) -> void:
		_gazette_sort_key = String(GAZETTE_SORT_IDS[i])
		_render_gazette_page())
	_refresh_sort_bar_arrows(_gazette_sort_bar, GAZETTE_SORT_LABELS, GAZETTE_SORT_IDS, _gazette_sort_key, _gazette_sort_key == GameSession.GAZETTE_SORT_TAX_ASC or _gazette_sort_key == GameSession.GAZETTE_SORT_NAME)

	var card := UIPaperGridFrame.new()
	card.setup(_assets, _themes)
	card.name = "GazettePaperFrame"
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_gazette.add_child(card)
	var body: VBoxContainer = _make_inset_body(card)
	body.add_child(_make_pad(TABLE_CARD_PAD_TOP_PX))

	var gz_tips: Dictionary = {
		"精英與富戶": "精英與富戶合計人數",
		"情報時效": "有駐船或設棧之港顯示即時；曾造訪或郵袋傳回者顯示距今日數；其餘港口顯示市舶舊錄",
		"距母港": "最短海路格數；點右側定位或港名可回大海圖居中查看",
	}
	var g_hdr_d: Dictionary = _make_flat_row_wrap(_header_cells(GAZETTE_COLUMNS, gz_tips), 30.0, 4, 2, 0.72)
	(g_hdr_d["panel"] as PanelContainer).name = "GazetteHeaderRow"
	var g_hdr_gutter := MarginContainer.new()
	g_hdr_gutter.name = "GazetteHeaderGutterWrap"
	g_hdr_gutter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	g_hdr_gutter.add_theme_constant_override("margin_left", 0)
	g_hdr_gutter.add_theme_constant_override("margin_top", 0)
	g_hdr_gutter.add_theme_constant_override("margin_right", RANK_SCROLL_GUTTER_PX)
	g_hdr_gutter.add_theme_constant_override("margin_bottom", 0)
	g_hdr_gutter.add_child(g_hdr_d["wrap"] as Control)
	body.add_child(g_hdr_gutter)

	var rows_box: VBoxContainer = _make_rank_scroll(body, "GazetteRowsScroll", PLAYER_ROW_H + RANK_ROW_DIV_H)
	body.add_child(_make_pad(TABLE_CARD_PAD_BOTTOM_PX))

	for r in range(GAZETTE_ROW_COUNT_HINT):
		var cells: Array = []
		var dist_lbl: Label = null
		var locate_btn: Button = null
		for ci in range(GAZETTE_COLUMNS.size()):
			var c: Array = GAZETTE_COLUMNS[ci]
			if ci == GAZETTE_NAME_COL:
				var btn := Button.new()
				btn.flat = true
				btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
				btn.custom_minimum_size = Vector2(float(c[1]), 24.0)
				btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				btn.size_flags_stretch_ratio = float(c[1])
				btn.clip_text = true
				btn.add_theme_font_override("font", _themes.bold_font())
				btn.add_theme_font_size_override("font_size", INTERACTIVE_FONT_MIN_PX)
				btn.add_theme_color_override("font_color", INK_BRONZE)
				btn.add_theme_color_override("font_hover_color", INK_LOSS)
				btn.set_meta("city_id", "")
				btn.pressed.connect(_on_gazette_port_pressed.bind(btn))
				cells.append(btn)
			elif ci == GAZETTE_DIST_ACTION_COL:
				var da_box := HBoxContainer.new()
				da_box.custom_minimum_size = Vector2(float(c[1]), 24.0)
				da_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				da_box.size_flags_stretch_ratio = float(c[1])
				da_box.alignment = BoxContainer.ALIGNMENT_END
				da_box.add_theme_constant_override("separation", 6)
				da_box.mouse_filter = Control.MOUSE_FILTER_PASS
				dist_lbl = Label.new()
				dist_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				dist_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				dist_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				dist_lbl.clip_text = true
				dist_lbl.add_theme_font_size_override("font_size", 13)
				dist_lbl.add_theme_color_override("font_color", INK_DARK)
				_themes.apply_numeric_font(dist_lbl)
				dist_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
				da_box.add_child(dist_lbl)
				locate_btn = Button.new()
				locate_btn.flat = true
				locate_btn.text = "定位"
				locate_btn.custom_minimum_size = Vector2(44.0, 24.0)
				locate_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				locate_btn.add_theme_font_override("font", _themes.bold_font())
				locate_btn.add_theme_font_size_override("font_size", INTERACTIVE_FONT_MIN_PX)
				locate_btn.add_theme_color_override("font_color", INK_BRONZE)
				locate_btn.add_theme_color_override("font_hover_color", INK_LOSS)
				locate_btn.set_meta("city_id", "")
				locate_btn.pressed.connect(_on_gazette_port_pressed.bind(locate_btn))
				da_box.add_child(locate_btn)
				cells.append(da_box)
			else:
				var cell: Label = _make_cell("", int(c[1]), bool(c[2]), null, false, false, 12)
				if ci in [GAZETTE_DEPTH_COL, GAZETTE_SHIPYARD_COL, GAZETTE_SCALE_COL, GAZETTE_BRANCH_COL, GAZETTE_AGE_COL]:
					cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				cell.mouse_filter = Control.MOUSE_FILTER_STOP
				cells.append(cell)
		var rw: Dictionary = _make_flat_row_wrap(cells, PLAYER_ROW_H, 4, 1, 0.30)
		var panel: PanelContainer = rw["panel"] as PanelContainer
		panel.name = "GazetteRow_%d" % r
		panel.mouse_filter = Control.MOUSE_FILTER_PASS
		(rw["wrap"] as Control).visible = false
		rows_box.add_child(rw["wrap"] as Control)
		rw["dist_lbl"] = dist_lbl
		rw["locate_btn"] = locate_btn
		_gazette_rows.append(rw)


func _on_gazette_port_pressed(btn: Button) -> void:
	var cid: String = String(btn.get_meta("city_id", ""))
	if cid.is_empty():
		return
	close_modal()
	port_focus_requested.emit(cid)


func _gazette_scale_label(city_id: String) -> String:
	var tier_int: int = _session.get_port_tier(city_id)
	var labels_dict: Dictionary = _session.tier_rules().get("tier_labels", {}) as Dictionary
	return String(labels_dict.get(str(tier_int), "商港"))


func _gazette_dist_text(home_pid: String, city_id: String) -> String:
	if city_id == home_pid:
		return "母港"
	var w = _session.world()
	if w != null:
		var mn = w.maritime_network()
		if mn != null:
			var dist_v: Variant = mn.shortest_distance_cells_int(home_pid, city_id)
			if dist_v is int:
				return "%s 格" % _session.format_int_comma(int(dist_v))
	return GameSession.NO_VALUE_DASH


func _render_gazette_page() -> void:
	if _session == null or _page_gazette == null:
		return
	var is_asc: bool = (_gazette_sort_key == GameSession.GAZETTE_SORT_TAX_ASC or _gazette_sort_key == GameSession.GAZETTE_SORT_NAME)
	_refresh_sort_bar_arrows(_gazette_sort_bar, GAZETTE_SORT_LABELS, GAZETTE_SORT_IDS, _gazette_sort_key, is_asc)
	var data: Dictionary = _session.build_port_gazetteer_data(_gazette_sort_key)
	var rows: Array = data.get("rows", [])
	var home_pid: String = _session.player_home_port_id()
	var live_cnt: int = 0
	var branch_cnt: int = 0
	for rv in rows:
		var r_d: Dictionary = rv as Dictionary
		if bool(r_d.get("is_live", false)) or int(r_d.get("tier", 0)) == GameSession.VISIBILITY_TIER_LIVE:
			live_cnt += 1
		if bool(r_d.get("has_warehouse", false)) or bool(r_d.get("has_workshop", false)) or bool(r_d.get("has_housing", false)):
			branch_cnt += 1
	for i in range(_gazette_rows.size()):
		var ent: Dictionary = _gazette_rows[i] as Dictionary
		var wrap: Control = ent["wrap"] as Control
		if i >= rows.size():
			wrap.visible = false
			continue
		var rd: Dictionary = rows[i] as Dictionary
		wrap.visible = true
		var panel: PanelContainer = ent["panel"] as PanelContainer
		var cells: Array = ent["cells"] as Array
		var cid: String = String(rd["city_id"])
		var is_p_port: bool = (cid == home_pid) or bool(rd["has_warehouse"]) or bool(rd["has_workshop"]) or bool(rd["has_housing"])
		_set_row_kind(ent, "player" if is_p_port else "row")
		var port_name: String = String(rd["name_zh"])
		var depth_short: String = String(rd.get("depth_short", rd.get("depth_zh", "")))
		var depth_zh: String = String(rd.get("depth_zh", depth_short))
		var sy_short: String = String(rd.get("shipyard_short", "無"))
		var circle_zh: String = String(rd["circle_zh"])
		if circle_zh.ends_with("商圈"):
			circle_zh = circle_zh.trim_suffix("商圈")
		var polity_zh: String = _session.city_local_polity_label(cid)
		var spec_txt: String = String(rd.get("specialty_text", GameSession.NO_VALUE_DASH))
		var tax_txt: String = String(rd.get("tax_text", GameSession.NO_VALUE_DASH))
		var age_txt: String = String(rd.get("freshness_text", rd.get("age_text", "市舶舊錄")))
		if age_txt.is_empty():
			age_txt = "市舶舊錄"

		# 0: 港口
		var nm: Button = cells[GAZETTE_NAME_COL] as Button
		nm.set_meta("city_id", cid)
		nm.text = port_name
		nm.tooltip_text = "前往大海圖定位 %s\n特產：%s" % [port_name, spec_txt]

		# 1: 政權
		var polity_lbl: Label = cells[GAZETTE_POLITY_COL] as Label
		polity_lbl.text = polity_zh
		polity_lbl.tooltip_text = "所屬政權：%s" % polity_zh

		# 2: 商圈（已去除重複「商圈」後綴）
		var circle_lbl: Label = cells[GAZETTE_CIRCLE_COL] as Label
		circle_lbl.text = circle_zh
		circle_lbl.tooltip_text = "所屬商圈：%s商圈" % circle_zh if not circle_zh.is_empty() else ""

		# 3: 水深
		var depth_lbl: Label = cells[GAZETTE_DEPTH_COL] as Label
		depth_lbl.text = depth_short
		depth_lbl.add_theme_color_override("font_color", INK_DARK)
		depth_lbl.tooltip_text = "港灣水深：%s" % depth_zh

		# 4: 船塢
		var sy_lbl: Label = cells[GAZETTE_SHIPYARD_COL] as Label
		sy_lbl.text = sy_short
		sy_lbl.add_theme_color_override("font_color", INK_DARK)
		sy_lbl.tooltip_text = "船塢規模：%s" % sy_short

		# 5: 規模
		var scale_lbl: Label = cells[GAZETTE_SCALE_COL] as Label
		var scale_zh: String = _gazette_scale_label(cid)
		scale_lbl.text = scale_zh
		scale_lbl.add_theme_color_override("font_color", INK_DARK)
		scale_lbl.tooltip_text = "港埠規模：%s\n情報時效：%s" % [scale_zh, age_txt]

		# 6: 實質港稅
		var tax_lbl: Label = cells[GAZETTE_TAX_COL] as Label
		tax_lbl.text = tax_txt
		tax_lbl.add_theme_color_override("font_color", INK_DARK)
		var tax_sum: Dictionary = _session.format_port_tax_summary(cid)
		var tax_tip_s: String = String(tax_sum.get("tooltip_text", ""))
		tax_lbl.tooltip_text = tax_tip_s if not tax_tip_s.is_empty() else ("實質貿易港稅：%s" % tax_txt)

		# 7..10: 人口拆分（總人口、貧民、中產、富戶）
		var pop_tot: int = int(rd.get("pop_total", 0))
		var pop_poor: int = int(rd.get("pop_poor", 0))
		var pop_mid: int = int(rd.get("pop_middle", 0))
		var pop_rich: int = int(rd.get("pop_rich", rd.get("rich_count", 0)))
		var poor_pct: int = int(rd.get("pop_poor_pct", 0))
		var mid_pct: int = int(rd.get("pop_middle_pct", 0))
		var rich_pct: int = int(rd.get("pop_rich_pct", 0))
		var demo_tip_lines: PackedStringArray = PackedStringArray()
		demo_tip_lines.append("人口階層明細（%s）" % age_txt)
		demo_tip_lines.append("貧民：%s（%d%%）" % [_session.format_int_comma(pop_poor), poor_pct])
		demo_tip_lines.append("中產：%s（%d%%）" % [_session.format_int_comma(pop_mid), mid_pct])
		demo_tip_lines.append("富戶：%s（%d%%）" % [_session.format_int_comma(pop_rich), rich_pct])
		var demo_tip: String = "\n".join(demo_tip_lines)

		var pop_tot_lbl: Label = cells[GAZETTE_POP_TOTAL_COL] as Label
		pop_tot_lbl.text = _session.format_int_comma(pop_tot)
		pop_tot_lbl.add_theme_color_override("font_color", INK_DARK)
		pop_tot_lbl.tooltip_text = demo_tip

		var pop_poor_lbl: Label = cells[GAZETTE_POP_POOR_COL] as Label
		pop_poor_lbl.text = _session.format_int_comma(pop_poor)
		pop_poor_lbl.add_theme_color_override("font_color", INK_SUB)
		pop_poor_lbl.tooltip_text = "貧民：%s 人（佔 %d%%）" % [_session.format_int_comma(pop_poor), poor_pct]

		var pop_mid_lbl: Label = cells[GAZETTE_POP_MIDDLE_COL] as Label
		pop_mid_lbl.text = _session.format_int_comma(pop_mid)
		pop_mid_lbl.add_theme_color_override("font_color", INK_DARK)
		pop_mid_lbl.tooltip_text = "中產：%s 人（佔 %d%%）" % [_session.format_int_comma(pop_mid), mid_pct]

		var pop_rich_lbl: Label = cells[GAZETTE_POP_RICH_COL] as Label
		pop_rich_lbl.text = _session.format_int_comma(pop_rich)
		pop_rich_lbl.add_theme_color_override("font_color", INK_BRONZE if pop_rich > 0 else INK_SUB)
		pop_rich_lbl.tooltip_text = "精英與富戶合計：%s 人（佔 %d%%）" % [_session.format_int_comma(pop_rich), rich_pct]

		# 11: 本號據點
		var br_lbl: Label = cells[GAZETTE_BRANCH_COL] as Label
		var marks: PackedStringArray = PackedStringArray()
		if bool(rd["has_warehouse"]):
			marks.append("商棧")
		if bool(rd["has_workshop"]):
			marks.append("工坊")
		if bool(rd["has_housing"]):
			marks.append("民居")
		if marks.is_empty():
			br_lbl.text = "無"
			br_lbl.add_theme_color_override("font_color", INK_SUB)
			br_lbl.tooltip_text = "本號尚未於此港設據點"
		else:
			var m_str: String = "、".join(marks)
			br_lbl.text = m_str
			br_lbl.add_theme_color_override("font_color", INK_PROFIT if bool(rd["has_warehouse"]) else INK_DARK)
			br_lbl.tooltip_text = "本號已設：%s" % m_str

		# 12: 情報時效（僅顯示 即時、市舶舊錄、N 日前）
		var age_lbl: Label = cells[GAZETTE_AGE_COL] as Label
		age_lbl.text = age_txt
		age_lbl.add_theme_color_override("font_color", INK_PROFIT if age_txt == "即時" else INK_BRONZE)
		age_lbl.tooltip_text = "情報時效：%s" % age_txt

		# 13: 距母港
		var dist_lbl: Label = ent.get("dist_lbl", null) as Label
		if dist_lbl != null:
			dist_lbl.text = _gazette_dist_text(home_pid, cid)
			dist_lbl.add_theme_color_override("font_color", INK_BRONZE if cid == home_pid else INK_DARK)
		var loc_btn: Button = ent.get("locate_btn", null) as Button
		if loc_btn != null:
			loc_btn.set_meta("city_id", cid)
			loc_btn.tooltip_text = "前往大海圖定位 %s" % port_name

		(panel as Control).tooltip_text = "%s　%s　特產：%s" % [port_name, depth_zh, spec_txt]
	_rendered_counts["gazette_rows"] = rows.size()
	if _gazette_summary_lbl != null:
		_gazette_summary_lbl.text = "海疆輿圖：共 %d 座海港　即時情報 %d 港　本號設點 %d 港" % [rows.size(), live_cnt, branch_cnt]


func get_merchant_page() -> VBoxContainer:
	return _page_merchants


func get_gazette_page() -> VBoxContainer:
	return _page_gazette


func set_merchant_period(period_id: String) -> void:
	_merchant_period_id = period_id
	var idx: int = MERCHANT_PERIOD_IDS.find(period_id)
	if idx >= 0 and _merchant_period_bar != null:
		_merchant_period_bar.set_active_index(idx, false)
	if visible and _active_tab == TAB_MERCHANTS:
		_render_merchants_page()


func set_merchant_sort(sort_key: String) -> void:
	_merchant_sort_key = sort_key
	var idx: int = MERCHANT_SORT_IDS.find(sort_key)
	if idx >= 0 and _merchant_sort_bar != null:
		_merchant_sort_bar.set_active_index(idx, false)
	if visible and _active_tab == TAB_MERCHANTS:
		_render_merchants_page()


func set_gazette_sort(sort_key: String) -> void:
	var norm_key: String = sort_key
	if norm_key == GameSession.GAZETTE_SORT_POP:
		norm_key = GameSession.GAZETTE_SORT_POP_TOTAL
	elif norm_key == GameSession.GAZETTE_SORT_RICH:
		norm_key = GameSession.GAZETTE_SORT_POP_RICH
	elif norm_key == GameSession.GAZETTE_SORT_TAX:
		norm_key = GameSession.GAZETTE_SORT_TAX_ASC
	_gazette_sort_key = norm_key
	var idx: int = GAZETTE_SORT_IDS.find(norm_key)
	if idx >= 0 and _gazette_sort_bar != null:
		_gazette_sort_bar.set_active_index(idx, false)
	if visible and _active_tab == TAB_GAZETTE:
		_render_gazette_page()


func get_frame_panel() -> PanelContainer:
	return _frame_panel


# ──────────────────────────────────────────────────────────────────────
# 分頁 4：貨殖市佔（REQ-01 固定 20 列物件池・三級迷霧・空狀態插畫）
# ──────────────────────────────────────────────────────────────────────

func _fmt_bps_pct(bps: int) -> String:
	var tenths: int = (maxi(0, bps) + 5) / 10
	return "%d.%d%%" % [tenths / 10, tenths % 10]


func _build_page_market_share(parent: Control) -> void:
	_page_market_share = VBoxContainer.new()
	_page_market_share.name = "PageMarketShare"
	_page_market_share.visible = false
	_page_market_share.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_market_share.add_theme_constant_override("separation", 8)
	parent.add_child(_page_market_share)

	# 頂部素宣紙摘要帶（零盒中盒，以留白與墨線建立層級）
	var summary_hb := HBoxContainer.new()
	summary_hb.name = "MarketShareSummaryStrip"
	summary_hb.add_theme_constant_override("separation", 14)
	_page_market_share.add_child(summary_hb)

	_ms_seal_icon = TextureRect.new()
	_ms_seal_icon.name = "MarketShareRepSeal"
	_ms_seal_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_ms_seal_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_ms_seal_icon.custom_minimum_size = Vector2(MS_SEAL_TOP_SIZE, MS_SEAL_TOP_SIZE)
	_ms_seal_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_ms_seal_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ms_seal_icon.visible = false
	_ms_seal_icon.add_to_group("ui_decorative")
	summary_hb.add_child(_ms_seal_icon)

	var title_vb := VBoxContainer.new()
	title_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vb.add_theme_constant_override("separation", 2)
	summary_hb.add_child(title_vb)

	_ms_title_lbl = Label.new()
	_ms_title_lbl.name = "MarketShareRepTitle"
	_ms_title_lbl.text = "本號代表尊號：%s" % MS_DEFAULT_TITLE
	_ms_title_lbl.add_theme_font_override("font", _themes.bold_font())
	_ms_title_lbl.add_theme_font_size_override("font_size", 18)
	_ms_title_lbl.add_theme_color_override("font_color", INK_DARK)
	title_vb.add_child(_ms_title_lbl)

	_ms_title_sub_lbl = Label.new()
	_ms_title_sub_lbl.name = "MarketShareRepSubtitle"
	_ms_title_sub_lbl.text = "依各港已落成啟用之工坊額定日產能按日結算"
	_ms_title_sub_lbl.add_theme_font_size_override("font_size", 13)
	_ms_title_sub_lbl.add_theme_color_override("font_color", INK_SUB)
	title_vb.add_child(_ms_title_sub_lbl)

	var right_meta := VBoxContainer.new()
	right_meta.alignment = BoxContainer.ALIGNMENT_CENTER
	right_meta.add_theme_constant_override("separation", 2)
	summary_hb.add_child(right_meta)

	_ms_explored_lbl = Label.new()
	_ms_explored_lbl.name = "MarketShareExploredCount"
	_ms_explored_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_themes.apply_bold_numeric_font(_ms_explored_lbl)
	_ms_explored_lbl.add_theme_font_size_override("font_size", 15)
	_ms_explored_lbl.add_theme_color_override("font_color", INK_BRONZE)
	right_meta.add_child(_ms_explored_lbl)

	_ms_world_state_lbl = Label.new()
	_ms_world_state_lbl.name = "MarketShareWorldState"
	_ms_world_state_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_ms_world_state_lbl.add_theme_font_size_override("font_size", 13)
	_ms_world_state_lbl.add_theme_color_override("font_color", INK_SUB)
	right_meta.add_child(_ms_world_state_lbl)

	var card := UIPaperGridFrame.new()
	card.setup(_assets, _themes)
	card.name = "MarketSharePaperFrame"
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_page_market_share.add_child(card)
	var body: VBoxContainer = _make_inset_body(card)
	body.add_child(_make_pad(TABLE_CARD_PAD_TOP_PX))

	# 開局尚無自有工坊之空狀態算盤帳冊插畫（直接鋪陳於素宣紙上，無灰底框）
	_ms_empty_box = HBoxContainer.new()
	_ms_empty_box.name = "MarketShareEmptyVignetteBox"
	_ms_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_ms_empty_box.add_theme_constant_override("separation", 18)
	_ms_empty_box.visible = false
	body.add_child(_ms_empty_box)

	var vig_tex := TextureRect.new()
	vig_tex.name = "MarketShareEmptyVignetteIcon"
	vig_tex.texture = _assets.get_texture(MS_EMPTY_VIGNETTE_KEY)
	vig_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	vig_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	vig_tex.custom_minimum_size = Vector2(MS_EMPTY_VIGNETTE_SIZE, MS_EMPTY_VIGNETTE_SIZE)
	vig_tex.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	vig_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vig_tex.add_to_group("ui_decorative")
	_ms_empty_box.add_child(vig_tex)

	var vig_vb := VBoxContainer.new()
	vig_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vig_vb.add_theme_constant_override("separation", 4)
	_ms_empty_box.add_child(vig_vb)

	var vig_title := Label.new()
	vig_title.text = "尚未開坊量產"
	vig_title.add_theme_font_override("font", _themes.bold_font())
	vig_title.add_theme_font_size_override("font_size", 16)
	vig_title.add_theme_color_override("font_color", INK_BRONZE)
	vig_vb.add_child(vig_title)

	var vig_desc := Label.new()
	vig_desc.text = "尚未興建自有工坊，築坊量產後將按日結算貨殖市佔與商幫尊號"
	vig_desc.add_theme_font_size_override("font_size", 14)
	vig_desc.add_theme_color_override("font_color", INK_SUB)
	vig_vb.add_child(vig_desc)

	_ms_empty_div = UIInkDivider.new()
	_ms_empty_div.setup(_assets, 4, 1)
	_ms_empty_div.modulate = Color(1.0, 1.0, 1.0, 0.45)
	_ms_empty_div.visible = false
	body.add_child(_ms_empty_div)

	var ms_tips: Dictionary = {
		"本號天下市佔": "本號於全圖各港已落成啟用工坊之額定日產能總佔比",
		"單城最高": "取全圖港口中本號單城產能佔比最高者，懸停可查看港名",
		"商圈最高": "取五大商圈中本號產能佔比最高者，懸停可查看商圈名",
		"最高尊號": "依單城獨佔、商圈霸主與天下大戶三階頒發專屬印章與尊號",
		"主要領跑者": "依全圖各港啟用工坊之額定日產能結算；並列第一或公營居首時尊號從缺",
	}
	var ms_hdr_cells: Array = _header_cells(MS_COLUMNS, ms_tips)
	var hdr_gap := Control.new()
	hdr_gap.custom_minimum_size = Vector2(24.0, 0.0)
	hdr_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ms_hdr_cells.insert(4, hdr_gap)
	var hdr_d: Dictionary = _make_flat_row_wrap(ms_hdr_cells, 30.0, 10, 2, 0.72)
	(hdr_d["panel"] as PanelContainer).name = "MarketShareHeaderRow"
	_add_header_gutter(hdr_d["hbox"] as HBoxContainer)
	body.add_child(hdr_d["wrap"] as Control)

	var rows_box: VBoxContainer = _make_rank_scroll(body, "MarketShareRowsScroll", MS_ROW_H + RANK_ROW_DIV_H)
	body.add_child(_make_pad(TABLE_CARD_PAD_BOTTOM_PX))

	_ms_rows.clear()
	for r in range(MS_ROW_COUNT):
		var good_lbl: Label = _make_cell("", int(MS_COLUMNS[0][1]), false, INK_DARK, true, false, 14)
		var world_lbl: Label = _make_cell("", int(MS_COLUMNS[1][1]), true, INK_DARK, false, false, 14)
		world_lbl.mouse_filter = Control.MOUSE_FILTER_STOP
		var city_lbl: Label = _make_cell("", int(MS_COLUMNS[2][1]), true, INK_SUB, false, false, 14)
		city_lbl.mouse_filter = Control.MOUSE_FILTER_STOP
		var circle_lbl: Label = _make_cell("", int(MS_COLUMNS[3][1]), true, INK_SUB, false, false, 14)
		circle_lbl.mouse_filter = Control.MOUSE_FILTER_STOP
		var row_gap := Control.new()
		row_gap.custom_minimum_size = Vector2(24.0, 0.0)
		row_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE

		var title_wrap := HBoxContainer.new()
		title_wrap.custom_minimum_size = Vector2(float(MS_COLUMNS[4][1]), 26.0)
		title_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		title_wrap.size_flags_stretch_ratio = float(MS_COLUMNS[4][1])
		title_wrap.add_theme_constant_override("separation", 6)
		title_wrap.mouse_filter = Control.MOUSE_FILTER_STOP

		var seal_ico := TextureRect.new()
		seal_ico.name = "SealIcon_%d" % r
		seal_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		seal_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		seal_ico.custom_minimum_size = Vector2(MS_SEAL_ROW_SIZE, MS_SEAL_ROW_SIZE)
		seal_ico.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		seal_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
		seal_ico.visible = false
		seal_ico.add_to_group("ui_decorative")
		title_wrap.add_child(seal_ico)

		var title_lbl := Label.new()
		title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		title_lbl.clip_text = true
		title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		title_lbl.add_theme_font_size_override("font_size", 14)
		title_lbl.add_theme_color_override("font_color", INK_SUB)
		title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		title_wrap.add_child(title_lbl)

		var leader_lbl: Label = _make_cell("", int(MS_COLUMNS[5][1]), false, INK_SUB, false, false, 14)
		leader_lbl.mouse_filter = Control.MOUSE_FILTER_STOP

		var rw: Dictionary = _make_flat_row_wrap(
			[good_lbl, world_lbl, city_lbl, circle_lbl, row_gap, title_wrap, leader_lbl],
			MS_ROW_H, 10, 1, 0.30
		)
		var panel: PanelContainer = rw["panel"] as PanelContainer
		panel.name = "MarketShareRow_%d" % r
		panel.mouse_filter = Control.MOUSE_FILTER_PASS
		(rw["wrap"] as Control).visible = false
		rows_box.add_child(rw["wrap"] as Control)
		rw["good_lbl"] = good_lbl
		rw["world_lbl"] = world_lbl
		rw["city_lbl"] = city_lbl
		rw["circle_lbl"] = circle_lbl
		rw["title_wrap"] = title_wrap
		rw["seal_ico"] = seal_ico
		rw["title_lbl"] = title_lbl
		rw["leader_lbl"] = leader_lbl
		_ms_rows.append(rw)


func _owner_key_display_name(owner_key: String, player_key: String) -> String:
	if owner_key.is_empty():
		return ""
	if owner_key == player_key:
		return _session.player_display_name()
	if owner_key.begins_with("trader:"):
		return _session.trader_display_name(owner_key.substr(7))
	return "官營作坊"


func _resolve_market_share_data() -> Dictionary:
	if _session.has_method("build_market_share_ui_data"):
		var raw_v: Variant = _session.call("build_market_share_ui_data")
		if raw_v is Dictionary and bool((raw_v as Dictionary).get("ok", false)):
			return raw_v as Dictionary
	var w: Variant = _session.world()
	if w == null:
		return {"ok": false, "goods_rows": [], "has_any_player_production": false}
	var pref: Array = _session.player_account_ref()
	var pkey: String = "%s:%s" % [String(pref[0]), String(pref[1])] if pref.size() >= 2 else ""
	var snap: Dictionary = w.call("get_market_share_snapshot") as Dictionary if w.has_method("get_market_share_snapshot") else {}
	var summ: Dictionary = w.call("get_merchant_title_summary", pkey) as Dictionary if w.has_method("get_merchant_title_summary") else {}
	var ms_eng: Variant = w.call("market_share_engine") if w.has_method("market_share_engine") else null
	var all_cids: Array = w.list_city_ids()
	var explored_ids: Array = []
	var explored_map: Dictionary = {}
	for cid_v in all_cids:
		var cid: String = String(cid_v)
		if _session.has_known_port_intel(cid):
			explored_ids.append(cid)
			explored_map[cid] = true
	var world_rev: bool = bool(ms_eng.call("is_world_revealed", explored_ids)) if ms_eng != null else false
	var all_t: Array = []
	for pair in [["world_titles", "world"], ["circle_titles", "circle"], ["city_titles", "city"]]:
		for it_v in (summ.get(String(pair[0]), []) as Array):
			var it: Dictionary = it_v as Dictionary
			var lv: String = String(pair[1])
			all_t.append({"tier": lv, "title_zh": String(it.get("title", "")), "good_id": String(it.get("good_id", "")), "share_bps": int(it.get("share_bps", 0)), "seal_asset_key": String(MS_SEAL_KEYS.get(lv, ""))})
	var htier: String = String(summ.get("highest_tier", "none"))
	var has_rep: bool = htier in ["city", "circle", "world"] and not all_t.is_empty()
	var rep_top: Dictionary = (all_t[0] as Dictionary) if has_rep else {}
	var rep_title: Dictionary = {
		"has_title": has_rep,
		"tier": htier if has_rep else "",
		"title_zh": String(summ.get("primary_title", MS_DEFAULT_TITLE)) if has_rep else MS_DEFAULT_TITLE,
		"good_id": String(rep_top.get("good_id", "")),
		"share_bps": int(rep_top.get("share_bps", 0)),
		"seal_asset_key": String(MS_SEAL_KEYS.get(htier, "")) if has_rep else "",
		"all_titles": all_t,
	}
	var best_by_good: Dictionary = {}
	for ent_v in all_t:
		var ent: Dictionary = ent_v as Dictionary
		var egid: String = String(ent.get("good_id", ""))
		if not egid.is_empty() and not best_by_good.has(egid):
			best_by_good[egid] = ent
	var has_any_prod: bool = false
	for cid_v in all_cids:
		var sim: Variant = w.get_city(String(cid_v))
		if sim == null:
			continue
		for ws in sim.workshops():
			if not bool(ws.is_mothballed) and int(ws.full_output_qty_raw) > 0 and _is_player_owner(ws.owner_account, pref):
				has_any_prod = true
				break
		if has_any_prod:
			break
	var city_tbls: Dictionary = snap.get("city_tables", {}) as Dictionary
	var cir_tbls: Dictionary = snap.get("circle_tables", {}) as Dictionary
	var world_tbls: Dictionary = snap.get("world_tables", {}) as Dictionary
	var goods_rows: Array = []
	for gid_v in _session.active_goods_list():
		var gid: String = String((gid_v as Dictionary).get("good_id", "")) if gid_v is Dictionary else String(gid_v)
		if gid.is_empty():
			continue
		var g_zh: String = _session.good_name_zh(gid)
		var c_shares: Array = []
		for cid_v in city_tbls:
			var cid_s: String = String(cid_v)
			if not explored_map.has(cid_s):
				continue
			var cg: Dictionary = (city_tbls[cid_v] as Dictionary).get(gid, {}) as Dictionary
			if cg.is_empty():
				continue
			var pc_bps: int = _share_bps_from_rec(cg, pkey)
			if pc_bps > 0:
				c_shares.append({"city_id": cid_s, "city_name_zh": _session.node_name_zh(cid_s), "share_bps": pc_bps})
		var cir_shares: Array = []
		for cir_v in cir_tbls:
			var cir_s: String = String(cir_v)
			if ms_eng == null or not bool(ms_eng.call("is_circle_revealed", explored_ids, cir_s)):
				continue
			var crg: Dictionary = (cir_tbls[cir_v] as Dictionary).get(gid, {}) as Dictionary
			if crg.is_empty():
				continue
			var pr_bps: int = _share_bps_from_rec(crg, pkey)
			if pr_bps > 0:
				cir_shares.append({"circle_id": cir_s, "circle_name_zh": String(GameSession.TRADE_CIRCLE_NAMES_ZH.get(cir_s, cir_s)), "share_bps": pr_bps})
		var wg: Dictionary = world_tbls.get(gid, {}) as Dictionary
		var pw_bps: int = _share_bps_from_rec(wg, pkey) if world_rev else 0
		var ld_key: String = String(wg.get("top_owner_key", "")) if world_rev else ""
		var ld_bps: int = int(wg.get("top_share_bps", 0)) if world_rev else 0
		var is_tied: bool = bool(wg.get("is_tied_top", false)) if world_rev else false
		var b_ent: Dictionary = best_by_good.get(gid, {}) as Dictionary
		goods_rows.append({
			"good_id": gid,
			"good_name_zh": g_zh,
			"player_city_shares": c_shares,
			"player_circle_shares": cir_shares,
			"player_world_share_bps": pw_bps,
			"highest_tier": String(b_ent.get("tier", "")),
			"highest_title_zh": String(b_ent.get("title_zh", "")),
			"seal_asset_key": String(b_ent.get("seal_asset_key", "")),
			"has_any_share": (pw_bps > 0) or (not c_shares.is_empty()) or (not cir_shares.is_empty()),
			"world_revealed": world_rev,
			"leader_name_zh": _owner_key_display_name(ld_key, pkey) if (world_rev and not is_tied) else "",
			"leader_share_bps": ld_bps if world_rev else 0,
			"is_tied_top": is_tied,
		})
	return {
		"ok": true,
		"day": int(w.current_day()),
		"player_owner_key": pkey,
		"representative_title": rep_title,
		"world_revealed": world_rev,
		"explored_port_count": explored_ids.size(),
		"total_port_count": all_cids.size(),
		"goods_rows": goods_rows,
		"has_any_player_production": has_any_prod,
	}


func _share_bps_from_rec(rec: Dictionary, owner_key: String) -> int:
	if rec.is_empty() or owner_key.is_empty():
		return 0
	var ranks: Variant = rec.get("rankings", null)
	if ranks is Array:
		for r_v in (ranks as Array):
			if r_v is Dictionary and String((r_v as Dictionary).get("owner_key", "")) == owner_key:
				return int((r_v as Dictionary).get("share_bps", 0))
	return 0


func _best_scope_share(raw_shares: Variant, scope_key: String) -> Dictionary:
	var best_bps: int = 0
	var best_name: String = ""
	if raw_shares is Array:
		for it_v in (raw_shares as Array):
			if it_v is Dictionary:
				var it: Dictionary = it_v as Dictionary
				var bps: int = int(it.get("share_bps", 0))
				if bps > best_bps:
					best_bps = bps
					best_name = String(it.get(scope_key, it.get("scope_name_zh", "")))
	elif raw_shares is Dictionary:
		for k_v in (raw_shares as Dictionary):
			var val_v: Variant = (raw_shares as Dictionary)[k_v]
			var bps2: int = int(val_v.get("share_bps", 0)) if val_v is Dictionary else int(val_v)
			if bps2 > best_bps:
				best_bps = bps2
				best_name = String(val_v.get(scope_key, k_v)) if val_v is Dictionary else String(k_v)
	return {"bps": best_bps, "name": best_name}


func _render_market_share_page() -> void:
	if _page_market_share == null or _session == null or not _session.is_ready():
		return
	var data: Dictionary = _resolve_market_share_data()
	_ms_last_data = data
	var rep: Dictionary = data.get("representative_title", {}) as Dictionary
	var has_rep: bool = bool(rep.get("has_title", false))
	var rep_tier: String = String(rep.get("tier", ""))
	var rep_title: String = String(rep.get("title_zh", "")).strip_edges()
	if not has_rep or rep_title.is_empty():
		rep_title = MS_DEFAULT_TITLE
		_ms_seal_icon.visible = false
		_ms_seal_icon.texture = null
		_ms_title_lbl.text = "本號代表尊號：%s" % rep_title
		_ms_title_lbl.add_theme_color_override("font_color", INK_DARK)
	else:
		var rep_seal_key: String = String(rep.get("seal_asset_key", ""))
		if rep_seal_key.is_empty():
			rep_seal_key = String(MS_SEAL_KEYS.get(rep_tier, ""))
		var rep_tex: Texture2D = _assets.get_scaled_icon_texture(rep_seal_key, int(MS_SEAL_TOP_SIZE)) if not rep_seal_key.is_empty() else null
		_ms_seal_icon.texture = rep_tex
		_ms_seal_icon.visible = (rep_tex != null)
		_ms_title_lbl.text = "本號代表尊號：%s" % rep_title
		_ms_title_lbl.add_theme_color_override("font_color", INK_LOSS)

	var all_t: Array = rep.get("all_titles", []) as Array
	if has_rep and not all_t.is_empty():
		var c_w: int = 0
		var c_cir: int = 0
		var c_city: int = 0
		for t_v in all_t:
			if t_v is Dictionary:
				var tl: String = String((t_v as Dictionary).get("tier", ""))
				if tl == "world":
					c_w += 1
				elif tl == "circle":
					c_cir += 1
				elif tl == "city":
					c_city += 1
		_ms_title_sub_lbl.text = "已領天下（%d）　商圈（%d）　單城（%d）" % [c_w, c_cir, c_city]
	else:
		_ms_title_sub_lbl.text = "依各港已落成啟用之工坊額定日產能按日結算"

	var explored_cnt: int = int(data.get("explored_port_count", 0))
	var total_cnt: int = int(data.get("total_port_count", 18))
	var world_rev: bool = bool(data.get("world_revealed", false))
	_ms_explored_lbl.text = "全圖港口（%d）" % total_cnt
	_ms_explored_lbl.tooltip_text = "全圖共 %d 座港口均已納入市佔統計" % total_cnt
	_ms_world_state_lbl.text = "天下海圖：全圖已錄"

	var has_prod: bool = bool(data.get("has_any_player_production", false))
	_ms_empty_box.visible = not has_prod
	_ms_empty_div.visible = not has_prod

	var rows: Array = data.get("goods_rows", []) as Array
	var vis_cnt: int = 0
	for i in range(_ms_rows.size()):
		var rw: Dictionary = _ms_rows[i] as Dictionary
		var wrap: Control = rw["wrap"] as Control
		if i >= rows.size():
			wrap.visible = false
			continue
		vis_cnt += 1
		wrap.visible = true
		var rd: Dictionary = rows[i] as Dictionary
		var row_rev: bool = bool(rd.get("world_revealed", world_rev))
		var g_lbl: Label = rw["good_lbl"] as Label
		var w_lbl: Label = rw["world_lbl"] as Label
		var c_lbl: Label = rw["city_lbl"] as Label
		var cir_lbl: Label = rw["circle_lbl"] as Label
		var t_wrap: HBoxContainer = rw["title_wrap"] as HBoxContainer
		var s_ico: TextureRect = rw["seal_ico"] as TextureRect
		var t_lbl: Label = rw["title_lbl"] as Label
		var l_lbl: Label = rw["leader_lbl"] as Label

		g_lbl.text = String(rd.get("good_name_zh", String(rd.get("good_id", ""))))

		var pw_bps: int = int(rd.get("player_world_share_bps", 0))
		if pw_bps > 0:
			w_lbl.text = _fmt_bps_pct(pw_bps)
			w_lbl.add_theme_color_override("font_color", INK_PROFIT)
			w_lbl.tooltip_text = "本號天下產能市佔：%s" % _fmt_bps_pct(pw_bps)
		else:
			w_lbl.text = "未建坊"
			w_lbl.add_theme_color_override("font_color", INK_SUB)
			w_lbl.tooltip_text = "本號尚未於此品類興建啟用中之工坊"

		var best_c: Dictionary = _best_scope_share(rd.get("player_city_shares", []), "city_name_zh")
		if int(best_c["bps"]) > 0:
			c_lbl.text = _fmt_bps_pct(int(best_c["bps"]))
			c_lbl.add_theme_color_override("font_color", INK_DARK)
			c_lbl.tooltip_text = "%s：%s" % [String(best_c["name"]), _fmt_bps_pct(int(best_c["bps"]))]
		else:
			c_lbl.text = GameSession.NO_VALUE_DASH
			c_lbl.add_theme_color_override("font_color", INK_SUB)
			c_lbl.tooltip_text = ""

		var best_cir: Dictionary = _best_scope_share(rd.get("player_circle_shares", []), "circle_name_zh")
		if int(best_cir["bps"]) > 0:
			cir_lbl.text = _fmt_bps_pct(int(best_cir["bps"]))
			cir_lbl.add_theme_color_override("font_color", INK_DARK)
			cir_lbl.tooltip_text = "%s：%s" % [String(best_cir["name"]), _fmt_bps_pct(int(best_cir["bps"]))]
		else:
			cir_lbl.text = GameSession.NO_VALUE_DASH
			cir_lbl.add_theme_color_override("font_color", INK_SUB)
			cir_lbl.tooltip_text = ""

		var htier: String = String(rd.get("highest_tier", ""))
		var htitle: String = String(rd.get("highest_title_zh", "")).strip_edges()
		var has_row_title: bool = htier in ["city", "circle", "world"] and not htitle.is_empty()
		if has_row_title:
			var rkey: String = String(rd.get("seal_asset_key", ""))
			if rkey.is_empty():
				rkey = String(MS_SEAL_KEYS.get(htier, ""))
			var rtex: Texture2D = _assets.get_scaled_icon_texture(rkey, int(MS_SEAL_ROW_SIZE)) if not rkey.is_empty() else null
			s_ico.texture = rtex
			s_ico.visible = (rtex != null)
			t_lbl.text = htitle
			t_lbl.add_theme_font_override("font", _themes.bold_font())
			t_lbl.add_theme_color_override("font_color", INK_LOSS if htier == "world" else INK_BRONZE)
			t_wrap.tooltip_text = "本品類最高尊號：%s" % htitle
		else:
			s_ico.texture = null
			s_ico.visible = false
			t_lbl.text = GameSession.NO_VALUE_DASH
			t_lbl.add_theme_font_override("font", _themes.body_font())
			t_lbl.add_theme_color_override("font_color", INK_SUB)
			t_wrap.tooltip_text = ""

		var panel: PanelContainer = rw["panel"] as PanelContainer
		panel.add_theme_stylebox_override("panel", _row_sb_player if has_row_title else _row_sb_empty)

		if bool(rd.get("is_tied_top", false)):
			l_lbl.text = "從缺（並列）"
			l_lbl.add_theme_color_override("font_color", INK_SUB)
			l_lbl.tooltip_text = "產能並列第一，依制尊號從缺"
		else:
			var lname: String = String(rd.get("leader_name_zh", "")).strip_edges()
			var lbps: int = int(rd.get("leader_share_bps", 0))
			if not lname.is_empty() and lbps > 0:
				l_lbl.text = "%s　%s" % [lname, _fmt_bps_pct(lbps)]
				l_lbl.add_theme_color_override("font_color", INK_DARK)
				l_lbl.tooltip_text = "主要領跑者：%s（%s）" % [lname, _fmt_bps_pct(lbps)]
			else:
				l_lbl.text = "尚無產能"
				l_lbl.add_theme_color_override("font_color", INK_SUB)
				l_lbl.tooltip_text = ""

	_rendered_counts["market_share_rows"] = _ms_rows.size()
	_rendered_counts["market_share_visible_rows"] = vis_cnt


func get_market_share_page() -> VBoxContainer:
	return _page_market_share


func get_market_share_row_pool() -> Array:
	return _ms_rows


func get_market_share_empty_box() -> Control:
	return _ms_empty_box


func get_market_share_last_data() -> Dictionary:
	return _ms_last_data
