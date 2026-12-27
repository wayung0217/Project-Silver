extends Control
## G9B 戰報彈窗：結果、全形「性質（數字）」戰果、水手折損與軍械消耗（整數）、貨損、官府賞銀（0.00）、商圈聲望。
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
const SPACE_INTRA_PX: int = 10
const SPACE_INTER_PX: int = 20
const METRIC_COLS: int = 3
const COUNT_CARD_FS_PX: int = 20
const METRIC_CAP_FS_PX: int = 13
const METRIC_VAL_FS_PX: int = 17
const DEFAULT_SEAL_SIZE_PX: int = 96
const METRIC_ICON_PX: int = 18
const COUNT_ICON_PX: int = 20
const SUMMARY_CARD_SPARSE_MIN_H_PX: float = 280.0
const SPARSE_METRIC_THRESHOLD: int = 3

const SEAL_VICTORY_KEY: String = "UI_Seal_Battle_Victory"
const SEAL_DEFEAT_KEY: String = "UI_Seal_Battle_Defeat"

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _battle_id: String = ""

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _outcome_lbl: Label = null
var _outcome_seal: TextureRect = null
var _outcome_sub_lbl: Label = null
var _count_row: HBoxContainer = null
var _count_row2: HBoxContainer = null
var _count_cards: Array = []
var _count_lbls: Array = []
var _grid: GridContainer = null
var _metric_cards: Dictionary = {}
var _metric_lbls: Dictionary = {}
var _loot_card: PanelContainer = null
var _loot_lbl: Label = null
var _summary_lbl: Label = null

const COUNT_ICON_KEYS: Array[String] = [
	"UI_Icon_Fleet_Combat",
	"UI_Icon_Order_Board",
	"UI_Icon_Fleet_Damaged",
	"UI_Icon_Fleet_Repairing",
	"UI_Icon_Order_Retreat",
]

const METRIC_DEFS: Array = [
	{"key": "merchant_crew_lost", "cap": "我方水手折損", "icon": "UI_Icon_Stat_Crew"},
	{"key": "pirate_crew_lost", "cap": "海寇水手折損", "icon": "UI_Icon_Naval_Crew"},
	{"key": "captured_crew_joined", "cap": "收編俘虜", "icon": "UI_Icon_Crew_Rookie"},
	{"key": "armory_spent_pts", "cap": "軍械消耗", "icon": "UI_Icon_Stat_Armory"},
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


func _build_ui() -> void:
	var shell: Dictionary = Kit.build_modal_shell(self, _assets, _tb, "battle_report_modal", "BattleReport", "海戰戰報", "")
	_backdrop = shell["backdrop"]
	_frame_panel = shell["frame"]
	_plaque = shell["plaque"]
	_plaque.close_requested.connect(close_modal)
	var body: VBoxContainer = shell["body"]
	body.add_theme_constant_override("separation", SPACE_INTRA_PX)

	var cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
	var seal_px: int = clampi(int(cfg.get("battle_report_seal_size_px", DEFAULT_SEAL_SIZE_PX)), 64, 128)

	# 頂部戰果標題區＋右側 96×96 戰勝／戰敗圓印（零重疊）
	var hero_row := HBoxContainer.new()
	hero_row.name = "BattleHeroRow"
	hero_row.add_theme_constant_override("separation", SPACE_INTRA_PX)
	body.add_child(hero_row)

	var hero_vb := VBoxContainer.new()
	hero_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hero_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hero_vb.add_theme_constant_override("separation", 4)
	hero_row.add_child(hero_vb)

	_outcome_lbl = Kit.make_label("", 26, Kit.INK_DARK, _tb, true)
	_outcome_lbl.name = "BattleOutcomeLabel"
	_outcome_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	hero_vb.add_child(_outcome_lbl)

	_outcome_sub_lbl = Kit.make_label("", 13, Kit.INK_SUB, _tb)
	_outcome_sub_lbl.name = "BattleOutcomeSubLabel"
	_outcome_sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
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

	_count_row = HBoxContainer.new()
	_count_row.name = "BattleCountRow"
	_count_row.add_theme_constant_override("separation", SPACE_INTRA_PX)
	body.add_child(_count_row)
	for i in range(3):
		var card := Kit.make_card(_tb)
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_count_row.add_child(card)
		var chb := HBoxContainer.new()
		chb.alignment = BoxContainer.ALIGNMENT_CENTER
		chb.add_theme_constant_override("separation", 6)
		card.add_child(chb)
		chb.add_child(_make_icon_rect(COUNT_ICON_KEYS[i], COUNT_ICON_PX))
		var lbl := Kit.make_label("", COUNT_CARD_FS_PX, Kit.INK_DARK, _tb, true)
		lbl.name = "BattleCountLabel_%d" % i
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		chb.add_child(lbl)
		_count_cards.append(card)
		_count_lbls.append(lbl)

	_count_row2 = HBoxContainer.new()
	_count_row2.name = "BattleCountRowSecondary"
	_count_row2.add_theme_constant_override("separation", SPACE_INTRA_PX)
	body.add_child(_count_row2)
	for i in range(3, 5):
		var card_s := Kit.make_card(_tb)
		card_s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_count_row2.add_child(card_s)
		var chb_s := HBoxContainer.new()
		chb_s.alignment = BoxContainer.ALIGNMENT_CENTER
		chb_s.add_theme_constant_override("separation", 6)
		card_s.add_child(chb_s)
		chb_s.add_child(_make_icon_rect(COUNT_ICON_KEYS[i], COUNT_ICON_PX))
		var lbl_s := Kit.make_label("", 17, Kit.INK_DARK, _tb, true)
		lbl_s.name = "BattleCountLabel_%d" % i
		lbl_s.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		chb_s.add_child(lbl_s)
		_count_cards.append(card_s)
		_count_lbls.append(lbl_s)

	var scroll := ScrollContainer.new()
	scroll.name = "BattleReportScroll"
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(scroll)
	var inner := VBoxContainer.new()
	inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inner.add_theme_constant_override("separation", SPACE_INTER_PX)
	_tb.wrap_scroll_content(scroll, inner, SCROLL_GUTTER_PX)

	_grid = GridContainer.new()
	_grid.columns = METRIC_COLS
	_grid.add_theme_constant_override("h_separation", SPACE_INTRA_PX)
	_grid.add_theme_constant_override("v_separation", SPACE_INTRA_PX)
	inner.add_child(_grid)
	for md_v in METRIC_DEFS:
		var md: Dictionary = md_v
		var mkey: String = String(md["key"])
		var card2 := Kit.make_card(_tb)
		card2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_grid.add_child(card2)
		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 4)
		card2.add_child(vb)
		var cap_hb := HBoxContainer.new()
		cap_hb.add_theme_constant_override("separation", 6)
		vb.add_child(cap_hb)
		cap_hb.add_child(_make_icon_rect(String(md["icon"]), METRIC_ICON_PX))
		cap_hb.add_child(Kit.make_label(String(md["cap"]), METRIC_CAP_FS_PX, Kit.INK_SUB, _tb))
		var val := Kit.make_label("", METRIC_VAL_FS_PX, Kit.INK_DARK, _tb, true)
		val.name = "BattleMetric_%s" % mkey
		vb.add_child(val)
		_metric_cards[mkey] = card2
		_metric_lbls[mkey] = val

	_loot_card = Kit.make_card(_tb)
	inner.add_child(_loot_card)
	_loot_lbl = Kit.make_label("", 14, Kit.INK_DARK, _tb)
	_loot_lbl.name = "BattleLootLabel"
	_loot_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_loot_card.add_child(_loot_lbl)

	var sum_card := Kit.make_card(_tb)
	sum_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sum_card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(14, 12, Color(0.89, 0.84, 0.74, 0.88)))
	inner.add_child(sum_card)
	_summary_lbl = Kit.make_label("", 14, Kit.INK_DARK, _tb)
	_summary_lbl.name = "BattleSummaryLabel"
	_summary_lbl.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_summary_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sum_card.add_child(_summary_lbl)


func open_modal(battle_id: String) -> void:
	_battle_id = battle_id
	refresh()
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	if _outcome_lbl != null and not _is_defeat_outcome(_outcome_lbl.text, ""):
		var ot: String = _outcome_lbl.text
		if ot.contains("勝") or ot.contains("捷") or ot.contains("俘") or ot.contains("擒") or ot.contains("潰") or ot.contains("剿"):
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


static func _is_defeat_outcome(outcome_zh: String, outcome_code: String) -> bool:
	var c: String = outcome_code.to_lower()
	if c.contains("defeat") or c.contains("loss") or c.contains("retreat") or c.contains("flee") or c.contains("ransom") or c.contains("wiped") or c.contains("sunk") or c.contains("surrender"):
		return true
	if outcome_zh.contains("敗") or outcome_zh.contains("失利") or outcome_zh.contains("撤") or outcome_zh.contains("退") or outcome_zh.contains("議和") or outcome_zh.contains("贖") or outcome_zh.contains("沉沒") or outcome_zh.contains("全滅"):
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
	if _session == null or _battle_id.is_empty():
		if _outcome_seal != null:
			_outcome_seal.visible = false
		if _outcome_lbl != null:
			_outcome_lbl.text = "尚無戰報"
		if _outcome_sub_lbl != null:
			_outcome_sub_lbl.text = ""
		if _count_row != null:
			_count_row.visible = false
		if _count_row2 != null:
			_count_row2.visible = false
		if _grid != null:
			_grid.visible = false
		if _loot_card != null:
			_loot_card.visible = false
		if _summary_lbl != null:
			_summary_lbl.text = "目前尚無可查閱之海戰戰報紀錄。\n凡我方船隊於海上與海寇交鋒後，勝負印鑑、水手折損、貨損明細與贖金賞銀皆會自動歸檔於此。"
			var empty_card: Control = _summary_lbl.get_parent() as Control
			if empty_card != null:
				empty_card.custom_minimum_size.y = SUMMARY_CARD_SPARSE_MIN_H_PX
		return
	var v: Dictionary = _session.battle_report_view(_battle_id)
	if not bool(v.get("ok", false)):
		_outcome_lbl.text = "查無此戰報"
		if _outcome_sub_lbl != null:
			_outcome_sub_lbl.text = ""
		if _outcome_seal != null:
			_outcome_seal.visible = false
		_count_row.visible = false
		_count_row2.visible = false
		_grid.visible = false
		if _loot_card != null:
			_loot_card.visible = false
		_summary_lbl.text = "目前尚無可查閱之海戰戰報。"
		return

	var out_zh: String = String(v["outcome_zh"])
	var out_code: String = String(v.get("outcome_code", ""))
	_plaque.set_title("海戰戰報", "%s · %s" % [String(v["location_label"]), String(v["pirate_name"])])
	_outcome_lbl.text = out_zh
	var rounds_n: int = int(v.get("rounds", 0))
	if _outcome_sub_lbl != null:
		_outcome_sub_lbl.text = ("交鋒海域：%s　交戰回合：%d 回" % [String(v["location_label"]), rounds_n]) if rounds_n > 0 else ("交鋒海域：%s" % String(v["location_label"]))

	if _outcome_seal != null:
		var cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
		var seal_px: int = clampi(int(cfg.get("battle_report_seal_size_px", DEFAULT_SEAL_SIZE_PX)), 64, 128)
		var seal_key: String = SEAL_DEFEAT_KEY if _is_defeat_outcome(out_zh, out_code) else SEAL_VICTORY_KEY
		_outcome_seal.texture = _assets.get_scaled_icon_texture(seal_key, seal_px)
		_outcome_seal.visible = (_outcome_seal.texture != null)

	# 戰果計數列（自動隱藏數量為 0 的列）
	var rows: Array = v["count_rows"] as Array
	var any_row1: bool = false
	var any_row2: bool = false
	for i in range(_count_lbls.size()):
		var txt: String = String(rows[i]) if i < rows.size() else ""
		(_count_lbls[i] as Label).text = txt
		var show_c: bool = not _is_zero_count_row(txt)
		(_count_cards[i] as PanelContainer).visible = show_c
		if show_c:
			if i < 3:
				any_row1 = true
			else:
				any_row2 = true
	_count_row.visible = any_row1
	_count_row2.visible = any_row2

	# 細項指標卡（自動隱藏為 0／未發生的列）
	var mc_lost: int = int(v["merchant_crew_lost"])
	var pc_lost: int = int(v["pirate_crew_lost"])
	var cap_joined: int = int(v["captured_crew_joined"])
	var arm_pts: int = int(v["armory_spent_pts"])
	var bounty_txt: String = String(v["bounty_text"])
	var ransom_txt: String = String(v["ransom_text"])
	var cargo_lost_txt: String = String(v["cargo_lost_text"])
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
	var any_metric: bool = false
	var visible_metric_count: int = 0
	for mk_v in metric_vals.keys():
		var mk: String = String(mk_v)
		var info: Dictionary = metric_vals[mk] as Dictionary
		var show_m: bool = bool(info["show"])
		(_metric_lbls[mk] as Label).text = String(info["txt"])
		(_metric_cards[mk] as PanelContainer).visible = show_m
		if show_m:
			any_metric = true
			visible_metric_count += 1
	_grid.visible = any_metric

	var loot: Array = v["loot_rows"] as Array
	if _loot_card != null:
		_loot_card.visible = not loot.is_empty()
	_loot_lbl.text = ("貨損明細：%s" % "、".join(PackedStringArray(loot))) if not loot.is_empty() else ""

	if _summary_lbl != null:
		var sum_card_live: Control = _summary_lbl.get_parent() as Control
		if sum_card_live != null:
			sum_card_live.custom_minimum_size.y = SUMMARY_CARD_SPARSE_MIN_H_PX if (visible_metric_count <= SPARSE_METRIC_THRESHOLD and loot.is_empty()) else 0.0

	var lines: PackedStringArray = PackedStringArray()
	for l_v in (v["summary_lines"] as Array):
		lines.append(String(l_v))
	if lines.is_empty() and not any_metric:
		lines.append("目前尚無可查閱之海戰戰報紀錄。")
		lines.append("凡我方船隊於海上與海寇交鋒後，勝負印鑑、水手折損、貨損明細與贖金賞銀皆會自動歸檔於此。")
	_summary_lbl.text = "\n".join(lines)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"outcome_label": _outcome_lbl,
		"outcome_seal": _outcome_seal,
		"count_labels": _count_lbls,
		"metric_labels": _metric_lbls,
		"loot_label": _loot_lbl,
	}
