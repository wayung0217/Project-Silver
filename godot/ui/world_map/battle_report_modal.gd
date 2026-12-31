extends Control
## G34C 海戰軍報彈窗（明代軍報雙段公文排版）：
## 單張素底朱絲宣紙內直接落墨，拆除全頁同質灰方塊；保留全形「性質（數字）」戰果、整數水手軍械與兩位小數賞銀。
## 由商行訊息匣點擊開啟，戰後不強制彈出。

signal modal_closed()

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")

const SCROLL_GUTTER_PX: int = 14
const SPACE_MICRO_PX: int = 4
const SPACE_INTRA_PX: int = 6
const SPACE_INTER_PX: int = 10
const COL_GAP_PX: int = 32
const METRIC_GRID_COLS: int = 2
const METRIC_H_GAP_PX: int = 20
const METRIC_V_GAP_PX: int = 10
const COUNT_ROW_H_GAP_PX: int = 20
const COUNT_ROW_V_GAP_PX: int = 6
const COUNT_CARD_FS_PX: int = 17
const METRIC_CAP_FS_PX: int = 13
const METRIC_VAL_FS_PX: int = 20
const SECTION_TITLE_FS_PX: int = 15
const DEFAULT_SEAL_SIZE_PX: int = 92
const METRIC_ICON_PX: int = 18
const COUNT_ICON_PX: int = 20
const SUMMARY_SPARSE_MIN_H_PX: float = 0.0
const SPARSE_METRIC_THRESHOLD: int = 3
const INK_BRONZE: Color = Color("#6E5229")

const SEAL_VICTORY_KEY: String = "UI_Seal_Battle_Victory"
const SEAL_DEFEAT_KEY: String = "UI_Seal_Battle_Defeat"
const CLOSE_TOOLTIP_ZH: String = "關閉（Esc 或右鍵）"

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _battle_id: String = ""

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _hero_row: HBoxContainer = null
var _report_scroll: ScrollContainer = null
var _empty_box: VBoxContainer = null
var _outcome_lbl: Label = null
var _outcome_seal: TextureRect = null
var _outcome_sub_lbl: Label = null
var _count_row: HFlowContainer = null
var _count_items: Array = []
var _count_lbls: Array = []
var _upper_divider: UIInkDivider = null
var _columns_row: HBoxContainer = null
var _left_col: VBoxContainer = null
var _right_col: VBoxContainer = null
var _metric_cells: Dictionary = {}
var _metric_lbls: Dictionary = {}
var _loot_section: VBoxContainer = null
var _loot_lbl: Label = null
var _summary_divider: UIInkDivider = null
var _summary_title_lbl: Label = null
var _summary_lbl: Label = null

const COUNT_ICON_KEYS: Array[String] = [
	"UI_Icon_Fleet_Combat",
	"UI_Icon_Order_Board",
	"UI_Icon_Fleet_Damaged",
	"UI_Icon_Fleet_Repairing",
	"UI_Icon_Order_Retreat",
]

const LEFT_METRIC_DEFS: Array = [
	{"key": "merchant_crew_lost", "cap": "我方水手折損", "icon": "UI_Icon_Stat_Crew"},
	{"key": "pirate_crew_lost", "cap": "海寇水手折損", "icon": "UI_Icon_Naval_Crew"},
	{"key": "captured_crew_joined", "cap": "收編俘虜", "icon": "UI_Icon_Crew_Rookie"},
	{"key": "armory_spent_pts", "cap": "軍械消耗", "icon": "UI_Icon_Stat_Armory"},
]

const RIGHT_METRIC_DEFS: Array = [
	{"key": "bounty_text", "cap": "官府賞銀", "icon": "Icon_HUD_Currency_Silver"},
	{"key": "ransom_text", "cap": "議和贖金", "icon": "UI_Icon_Naval_Negotiate"},
	{"key": "cargo_lost_text", "cap": "貨物損失", "icon": "UI_Icon_Stat_Cargo"},
	{"key": "standing_points", "cap": "商圈聲望", "icon": "UI_Icon_Polity_Charter"},
]


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _make_icon_rect(icon_key: String, px: int) -> TextureRect:
	var ic := TextureRect.new()
	ic.texture = _assets.get_scaled_icon_texture(icon_key, px) if _assets != null else null
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.custom_minimum_size = Vector2(float(px), float(px))
	ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ic.add_to_group("ui_decorative")
	return ic


func _build_metric_column(parent: HBoxContainer, node_name: String, heading: String, defs: Array) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.name = node_name
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", SPACE_INTRA_PX)
	parent.add_child(col)

	var cap_lbl := Kit.make_label(heading, SECTION_TITLE_FS_PX, INK_BRONZE, _tb, true)
	col.add_child(cap_lbl)

	var div := HSeparator.new()
	div.mouse_filter = Control.MOUSE_FILTER_IGNORE
	div.add_to_group("ui_decorative")
	var div_sl := StyleBoxLine.new()
	div_sl.color = Color(0.36, 0.29, 0.22, 0.42)
	div_sl.thickness = 2
	div.add_theme_stylebox_override("separator", div_sl)
	col.add_child(div)

	var grid := GridContainer.new()
	grid.columns = METRIC_GRID_COLS
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", METRIC_H_GAP_PX)
	grid.add_theme_constant_override("v_separation", METRIC_V_GAP_PX)
	col.add_child(grid)

	for md_v in defs:
		var md: Dictionary = md_v
		var mkey: String = String(md["key"])
		var cell := VBoxContainer.new()
		cell.name = "BattleMetricCell_%s" % mkey
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell.add_theme_constant_override("separation", 4)
		grid.add_child(cell)

		var cap_hb := HBoxContainer.new()
		cap_hb.add_theme_constant_override("separation", SPACE_MICRO_PX)
		cell.add_child(cap_hb)
		cap_hb.add_child(_make_icon_rect(String(md["icon"]), METRIC_ICON_PX))
		cap_hb.add_child(Kit.make_label(String(md["cap"]), METRIC_CAP_FS_PX, Kit.INK_SUB, _tb))

		var val := Kit.make_label("", METRIC_VAL_FS_PX, Kit.INK_DARK, _tb, true)
		val.name = "BattleMetric_%s" % mkey
		val.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		cell.add_child(val)

		_metric_cells[mkey] = cell
		_metric_lbls[mkey] = val

	return col


func _build_ui() -> void:
	var shell: Dictionary = Kit.build_modal_shell(self, _assets, _tb, "battle_report_modal", "BattleReport", "海戰軍報", "")
	_backdrop = shell["backdrop"]
	_frame_panel = shell["frame"]
	_plaque = shell["plaque"]
	_plaque.close_requested.connect(close_modal)
	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.tooltip_text = CLOSE_TOOLTIP_ZH

	var body: VBoxContainer = shell["body"]
	body.add_theme_constant_override("separation", SPACE_INTRA_PX)

	var cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
	var seal_px: int = clampi(int(cfg.get("battle_report_seal_size_px", DEFAULT_SEAL_SIZE_PX)), 64, 128)

	var doc_pad := MarginContainer.new()
	doc_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	doc_pad.size_flags_vertical = Control.SIZE_EXPAND_FILL
	doc_pad.add_theme_constant_override("margin_left", 14)
	doc_pad.add_theme_constant_override("margin_right", 14)
	doc_pad.add_theme_constant_override("margin_top", 4)
	doc_pad.add_theme_constant_override("margin_bottom", 4)
	body.add_child(doc_pad)

	var doc_vb := VBoxContainer.new()
	doc_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	doc_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	doc_vb.add_theme_constant_override("separation", SPACE_INTRA_PX)
	doc_pad.add_child(doc_vb)

	# ── 空態：素宣中央定海羅盤水墨小景＋單行短題（跨刷常駐池化） ──
	_empty_box = VBoxContainer.new()
	_empty_box.name = "BattleEmptyStateBox"
	_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_empty_box.add_theme_constant_override("separation", 14)
	_empty_box.visible = false
	doc_vb.add_child(_empty_box)
	var empty_ico := TextureRect.new()
	empty_ico.name = "BattleEmptyCompassVignette"
	empty_ico.texture = _assets.get_texture("UI_Empty_Vignette_CalmCompass") if _assets != null else null
	empty_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	empty_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	empty_ico.custom_minimum_size = Vector2(248.0, 248.0)
	empty_ico.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	empty_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	empty_ico.add_to_group("ui_decorative")
	_empty_box.add_child(empty_ico)
	var empty_lbl := Kit.make_label("海域靜平，尚無可查閱之海戰軍報", 16, Kit.INK_DARK, _tb, true)
	empty_lbl.name = "BattleEmptyLabel"
	empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_box.add_child(empty_lbl)

	# ── 上段：捷報題頭與右側朱紅勝敗圓印（直接落墨於宣紙，零灰框套娃） ──
	var hero_row := HBoxContainer.new()
	hero_row.name = "BattleHeroRow"
	hero_row.add_theme_constant_override("separation", SPACE_INTRA_PX)
	doc_vb.add_child(hero_row)
	_hero_row = hero_row

	var hero_vb := VBoxContainer.new()
	hero_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hero_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hero_vb.add_theme_constant_override("separation", SPACE_MICRO_PX)
	hero_row.add_child(hero_vb)

	_outcome_lbl = Kit.make_label("", 28, Kit.INK_DARK, _tb, true)
	_outcome_lbl.name = "BattleOutcomeLabel"
	_outcome_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	hero_vb.add_child(_outcome_lbl)

	_outcome_sub_lbl = Kit.make_label("", 14, Kit.INK_SUB, _tb)
	_outcome_sub_lbl.name = "BattleOutcomeSubLabel"
	_outcome_sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_outcome_sub_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hero_vb.add_child(_outcome_sub_lbl)

	_outcome_seal = TextureRect.new()
	_outcome_seal.name = "BattleOutcomeSeal"
	_outcome_seal.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_outcome_seal.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_outcome_seal.custom_minimum_size = Vector2(float(seal_px), float(seal_px))
	_outcome_seal.size = Vector2(float(seal_px), float(seal_px))
	_outcome_seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_outcome_seal.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_outcome_seal.add_to_group("ui_decorative")
	_outcome_seal.visible = false
	hero_row.add_child(_outcome_seal)

	# 單行船隻戰果摘要橫排（圖示＋全形「性質（數字）」，零灰底小卡）
	_count_row = HFlowContainer.new()
	_count_row.name = "BattleCountRow"
	_count_row.add_theme_constant_override("h_separation", COUNT_ROW_H_GAP_PX)
	_count_row.add_theme_constant_override("v_separation", COUNT_ROW_V_GAP_PX)
	doc_vb.add_child(_count_row)
	for i in range(COUNT_ICON_KEYS.size()):
		var item := HBoxContainer.new()
		item.name = "BattleCountItem_%d" % i
		item.add_theme_constant_override("separation", SPACE_MICRO_PX)
		item.add_child(_make_icon_rect(COUNT_ICON_KEYS[i], COUNT_ICON_PX))
		var lbl := Kit.make_label("", COUNT_CARD_FS_PX, Kit.INK_DARK, _tb, true)
		lbl.name = "BattleCountLabel_%d" % i
		item.add_child(lbl)
		_count_row.add_child(item)
		_count_items.append(item)
		_count_lbls.append(lbl)

	_upper_divider = UIInkDivider.new()
	_upper_divider.setup(_assets, 8, 2)
	doc_vb.add_child(_upper_divider)

	# ── 下段：左右雙欄軍功折損 ＋ 底部戰況紀要 ──
	var scroll := ScrollContainer.new()
	scroll.name = "BattleReportScroll"
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	doc_vb.add_child(scroll)
	_report_scroll = scroll

	var inner := VBoxContainer.new()
	inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inner.add_theme_constant_override("separation", SPACE_INTER_PX)
	_tb.wrap_scroll_content(scroll, inner, SCROLL_GUTTER_PX)

	_columns_row = HBoxContainer.new()
	_columns_row.name = "BattleMetricsColumns"
	_columns_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_columns_row.add_theme_constant_override("separation", COL_GAP_PX)
	inner.add_child(_columns_row)

	_left_col = _build_metric_column(_columns_row, "BattleMetricsLeft", "兵員與軍械", LEFT_METRIC_DEFS)
	_right_col = _build_metric_column(_columns_row, "BattleMetricsRight", "賞銀與折損", RIGHT_METRIC_DEFS)

	_loot_section = VBoxContainer.new()
	_loot_section.name = "BattleLootSection"
	_loot_section.add_theme_constant_override("separation", SPACE_MICRO_PX)
	inner.add_child(_loot_section)
	var loot_div := HSeparator.new()
	loot_div.mouse_filter = Control.MOUSE_FILTER_IGNORE
	loot_div.add_to_group("ui_decorative")
	var loot_sl := StyleBoxLine.new()
	loot_sl.color = Color(0.36, 0.29, 0.22, 0.38)
	loot_sl.thickness = 2
	loot_div.add_theme_stylebox_override("separator", loot_sl)
	_loot_section.add_child(loot_div)
	_loot_lbl = Kit.make_label("", 14, Kit.INK_DARK, _tb)
	_loot_lbl.name = "BattleLootLabel"
	_loot_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_loot_section.add_child(_loot_lbl)

	_summary_divider = UIInkDivider.new()
	_summary_divider.setup(_assets, 8, 2)
	inner.add_child(_summary_divider)

	var sum_box := VBoxContainer.new()
	sum_box.name = "BattleSummarySection"
	sum_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sum_box.add_theme_constant_override("separation", SPACE_INTRA_PX)
	inner.add_child(sum_box)

	_summary_title_lbl = Kit.make_label("戰況紀要", SECTION_TITLE_FS_PX, INK_BRONZE, _tb, true)
	sum_box.add_child(_summary_title_lbl)

	_summary_lbl = Kit.make_label("", 14, Kit.INK_DARK, _tb)
	_summary_lbl.name = "BattleSummaryLabel"
	_summary_lbl.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_summary_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary_lbl.add_theme_constant_override("line_spacing", 1)
	sum_box.add_child(_summary_lbl)


func open_modal(battle_id: String, play_outcome_sfx: bool = false) -> void:
	_battle_id = battle_id
	refresh()
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant(), true)
	if play_outcome_sfx and _session != null and not _battle_id.is_empty():
		var rv_sfx: Dictionary = _session.battle_report_view(_battle_id)
		if String(rv_sfx.get("outcome_code", "")) == "victory":
			AudioSvc.play_sfx_static("SFX_Combat_Victory")


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func current_battle_id() -> String:
	return _battle_id


static func _sanitize_text(raw: String) -> String:
	return raw.replace(" ／ ", "、").replace("／", "、").replace(" / ", "、").replace("/", "、").replace(" ｜ ", "　").replace("｜", "　").replace(" | ", "　").replace("|", "　").replace(" · ", "　").replace("• ", "").replace("•", "")


static func _is_defeat_outcome(outcome_zh: String, outcome_code: String) -> bool:
	var c: String = outcome_code.to_lower()
	if c == "victory":
		return false
	if c == "breakout" or c == "disengaged" or c == "ransomed" or c.contains("defeat") or c.contains("loss") or c.contains("retreat") or c.contains("flee") or c.contains("ransom") or c.contains("wiped") or c.contains("sunk") or c.contains("surrender"):
		return true
	if outcome_zh.contains("敗") or outcome_zh.contains("失利") or outcome_zh.contains("突圍") or outcome_zh.contains("脫離") or outcome_zh.contains("撤") or outcome_zh.contains("退") or outcome_zh.contains("議和") or outcome_zh.contains("贖") or outcome_zh.contains("沉沒") or outcome_zh.contains("全滅") or outcome_zh.contains("覆沒"):
		return true
	return false


static func _is_zero_count_row(row_txt: String) -> bool:
	if row_txt.is_empty():
		return true
	if row_txt.contains("（0）"):
		return true
	return false


static func _is_zero_money_text(txt: String) -> bool:
	var s: String = txt.strip_edges()
	return s.is_empty() or s == "0.00 兩" or s == "+0.00 兩" or s == "-0.00 兩" or s == "0 兩"


func refresh() -> void:
	if _plaque != null:
		_plaque.set_title("海戰軍報", "")
	if _session == null or _battle_id.is_empty():
		if _empty_box != null:
			_empty_box.visible = true
		if _hero_row != null:
			_hero_row.visible = false
		if _outcome_seal != null:
			_outcome_seal.visible = false
		if _outcome_lbl != null:
			_outcome_lbl.text = ""
		if _outcome_sub_lbl != null:
			_outcome_sub_lbl.text = ""
		if _count_row != null:
			_count_row.visible = false
		if _upper_divider != null:
			_upper_divider.visible = false
		if _report_scroll != null:
			_report_scroll.visible = false
		if _columns_row != null:
			_columns_row.visible = false
		if _loot_section != null:
			_loot_section.visible = false
		if _summary_lbl != null:
			_summary_lbl.text = ""
			_summary_lbl.custom_minimum_size.y = SUMMARY_SPARSE_MIN_H_PX
		return

	var v: Dictionary = _session.battle_report_view(_battle_id)
	if not bool(v.get("ok", false)):
		if _empty_box != null:
			_empty_box.visible = true
		if _hero_row != null:
			_hero_row.visible = false
		_outcome_lbl.text = ""
		if _outcome_sub_lbl != null:
			_outcome_sub_lbl.text = ""
		if _outcome_seal != null:
			_outcome_seal.visible = false
		_count_row.visible = false
		if _upper_divider != null:
			_upper_divider.visible = false
		if _report_scroll != null:
			_report_scroll.visible = false
		_columns_row.visible = false
		if _loot_section != null:
			_loot_section.visible = false
		_summary_lbl.text = ""
		_summary_lbl.custom_minimum_size.y = SUMMARY_SPARSE_MIN_H_PX
		return

	if _empty_box != null:
		_empty_box.visible = false
	if _hero_row != null:
		_hero_row.visible = true
	if _upper_divider != null:
		_upper_divider.visible = true
	if _report_scroll != null:
		_report_scroll.visible = true

	var out_zh: String = _sanitize_text(String(v["outcome_zh"]))
	var out_code: String = String(v.get("outcome_code", ""))
	var loc_zh: String = _sanitize_text(String(v["location_label"]))
	var pirate_zh: String = _sanitize_text(String(v["pirate_name"]))
	var rounds_n: int = int(v.get("rounds", 0))

	_outcome_lbl.text = out_zh
	var sub_parts: PackedStringArray = PackedStringArray()
	if not loc_zh.is_empty():
		sub_parts.append("交鋒海域：%s" % loc_zh)
	if not pirate_zh.is_empty():
		sub_parts.append("敵首：%s" % pirate_zh)
	if rounds_n > 0:
		sub_parts.append("交戰時長：%d 刻" % rounds_n)
	if _outcome_sub_lbl != null:
		_outcome_sub_lbl.text = "　".join(sub_parts)

	if _outcome_seal != null:
		var cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
		var seal_px: int = clampi(int(cfg.get("battle_report_seal_size_px", DEFAULT_SEAL_SIZE_PX)), 64, 128)
		var seal_key: String = SEAL_DEFEAT_KEY if _is_defeat_outcome(out_zh, out_code) else SEAL_VICTORY_KEY
		_outcome_seal.texture = _assets.get_scaled_icon_texture(seal_key, seal_px)
		_outcome_seal.visible = (_outcome_seal.texture != null)

	# 單行戰果計數摘要（自動隱藏數量為 0 的項）
	var rows: Array = v["count_rows"] as Array
	var any_count: bool = false
	for i in range(_count_lbls.size()):
		var txt: String = _sanitize_text(String(rows[i])) if i < rows.size() else ""
		(_count_lbls[i] as Label).text = txt
		var show_c: bool = not _is_zero_count_row(txt)
		(_count_items[i] as Control).visible = show_c
		if show_c:
			any_count = true
	_count_row.visible = any_count

	# 左右雙欄細項指標（直接落墨於宣紙，自動隱藏為 0 或未發生的項）
	var mc_lost: int = int(v["merchant_crew_lost"])
	var pc_lost: int = int(v["pirate_crew_lost"])
	var cap_joined: int = int(v["captured_crew_joined"])
	var arm_pts: int = int(v["armory_spent_pts"])
	var bounty_txt: String = _sanitize_text(String(v["bounty_text"]))
	var ransom_txt: String = _sanitize_text(String(v["ransom_text"]))
	var cargo_lost_txt: String = _sanitize_text(String(v["cargo_lost_text"]))
	var stand_pts: int = int(v["standing_points"])

	var metric_vals: Dictionary = {
		"merchant_crew_lost": {"txt": "%d 人" % mc_lost, "show": mc_lost > 0},
		"pirate_crew_lost": {"txt": "%d 人" % pc_lost, "show": pc_lost > 0},
		"captured_crew_joined": {"txt": "%d 人" % cap_joined, "show": cap_joined > 0},
		"armory_spent_pts": {"txt": "%d 點" % arm_pts, "show": arm_pts > 0},
		"bounty_text": {"txt": bounty_txt, "show": not _is_zero_money_text(bounty_txt)},
		"ransom_text": {"txt": ransom_txt, "show": bool(v.get("ransom_paid", false)) and not _is_zero_money_text(ransom_txt)},
		"cargo_lost_text": {"txt": cargo_lost_txt, "show": not _is_zero_money_text(cargo_lost_txt)},
		"standing_points": {"txt": "+%d 點" % stand_pts, "show": stand_pts > 0},
	}
	var any_left: bool = false
	for md_v in LEFT_METRIC_DEFS:
		var mk: String = String((md_v as Dictionary)["key"])
		var info: Dictionary = metric_vals[mk] as Dictionary
		var show_m: bool = bool(info["show"])
		(_metric_lbls[mk] as Label).text = String(info["txt"])
		(_metric_cells[mk] as Control).visible = show_m
		if show_m:
			any_left = true
	var any_right: bool = false
	for md_v in RIGHT_METRIC_DEFS:
		var mk: String = String((md_v as Dictionary)["key"])
		var info: Dictionary = metric_vals[mk] as Dictionary
		var show_m: bool = bool(info["show"])
		(_metric_lbls[mk] as Label).text = String(info["txt"])
		(_metric_cells[mk] as Control).visible = show_m
		if show_m:
			any_right = true

	var visible_metric_count: int = 0
	for mk_v in metric_vals.keys():
		if bool((metric_vals[mk_v] as Dictionary)["show"]):
			visible_metric_count += 1

	_left_col.visible = any_left
	_right_col.visible = any_right
	_columns_row.visible = any_left or any_right

	var loot: Array = v["loot_rows"] as Array
	if _loot_section != null:
		_loot_section.visible = not loot.is_empty()
	var clean_loot: PackedStringArray = PackedStringArray()
	for lr_v in loot:
		clean_loot.append(_sanitize_text(String(lr_v)))
	_loot_lbl.text = ("貨損明細：%s" % "、".join(clean_loot)) if not clean_loot.is_empty() else ""

	var lines: PackedStringArray = PackedStringArray()
	for l_v in (v["summary_lines"] as Array):
		lines.append(_sanitize_text(String(l_v)))
	if lines.is_empty():
		if visible_metric_count == 0 and clean_loot.is_empty():
			lines.append("本役雙方交鋒即歇，無明顯折損與貨損紀錄")
		else:
			lines.append("本役軍功、折損與賞銀業已登冊歸檔")
	_summary_lbl.text = "\n".join(lines)
	_summary_lbl.custom_minimum_size.y = SUMMARY_SPARSE_MIN_H_PX if (visible_metric_count <= SPARSE_METRIC_THRESHOLD and clean_loot.is_empty()) else 0.0


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"outcome_label": _outcome_lbl,
		"outcome_seal": _outcome_seal,
		"count_labels": _count_lbls,
		"metric_labels": _metric_lbls,
		"loot_label": _loot_lbl,
	}
