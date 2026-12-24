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

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _battle_id: String = ""

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _outcome_lbl: Label = null
var _count_row: HBoxContainer = null
var _count_lbls: Array = []
var _grid: GridContainer = null
var _metric_lbls: Dictionary = {}
var _loot_lbl: Label = null
var _summary_lbl: Label = null

const METRIC_DEFS: Array = [
	{"key": "merchant_crew_lost", "cap": "我方水手折損"},
	{"key": "pirate_crew_lost", "cap": "海寇水手折損"},
	{"key": "captured_crew_joined", "cap": "收編俘虜"},
	{"key": "armory_spent_pts", "cap": "軍械消耗"},
	{"key": "bounty_text", "cap": "官府賞銀"},
	{"key": "ransom_text", "cap": "議和贖金"},
	{"key": "cargo_lost_text", "cap": "貨物損失"},
	{"key": "standing_points", "cap": "商圈聲望"},
]


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	var shell: Dictionary = Kit.build_modal_shell(self, _assets, _tb, "battle_report_modal", "BattleReport", "海戰戰報", "")
	_backdrop = shell["backdrop"]
	_frame_panel = shell["frame"]
	_plaque = shell["plaque"]
	_plaque.close_requested.connect(close_modal)
	var body: VBoxContainer = shell["body"]
	body.add_theme_constant_override("separation", SPACE_INTRA_PX)

	_outcome_lbl = Kit.make_label("", 26, Kit.INK_DARK, _tb, true)
	_outcome_lbl.name = "BattleOutcomeLabel"
	_outcome_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(_outcome_lbl)

	_count_row = HBoxContainer.new()
	_count_row.name = "BattleCountRow"
	_count_row.add_theme_constant_override("separation", SPACE_INTRA_PX)
	body.add_child(_count_row)
	for i in range(3):
		var card := Kit.make_card(_tb)
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_count_row.add_child(card)
		var lbl := Kit.make_label("", COUNT_CARD_FS_PX, Kit.INK_DARK, _tb, true)
		lbl.name = "BattleCountLabel_%d" % i
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		card.add_child(lbl)
		_count_lbls.append(lbl)

	var count_row2 := HBoxContainer.new()
	count_row2.name = "BattleCountRowSecondary"
	count_row2.add_theme_constant_override("separation", SPACE_INTRA_PX)
	body.add_child(count_row2)
	for i in range(3, 5):
		var card_s := Kit.make_card(_tb)
		card_s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		count_row2.add_child(card_s)
		var lbl_s := Kit.make_label("", 17, Kit.INK_DARK, _tb, true)
		lbl_s.name = "BattleCountLabel_%d" % i
		lbl_s.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		card_s.add_child(lbl_s)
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
		var card2 := Kit.make_card(_tb)
		_grid.add_child(card2)
		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 4)
		card2.add_child(vb)
		vb.add_child(Kit.make_label(String(md["cap"]), METRIC_CAP_FS_PX, Kit.INK_SUB, _tb))
		var val := Kit.make_label("", METRIC_VAL_FS_PX, Kit.INK_DARK, _tb, true)
		val.name = "BattleMetric_%s" % String(md["key"])
		vb.add_child(val)
		_metric_lbls[String(md["key"])] = val

	var loot_card := Kit.make_card(_tb)
	inner.add_child(loot_card)
	_loot_lbl = Kit.make_label("", 14, Kit.INK_DARK, _tb)
	_loot_lbl.name = "BattleLootLabel"
	_loot_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	loot_card.add_child(_loot_lbl)

	var sum_card := Kit.make_card(_tb)
	inner.add_child(sum_card)
	_summary_lbl = Kit.make_label("", 14, Kit.INK_SUB, _tb)
	_summary_lbl.name = "BattleSummaryLabel"
	_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sum_card.add_child(_summary_lbl)


func open_modal(battle_id: String) -> void:
	_battle_id = battle_id
	refresh()
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	if _outcome_lbl != null:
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


func refresh() -> void:
	if _session == null or _battle_id.is_empty():
		return
	var v: Dictionary = _session.battle_report_view(_battle_id)
	if not bool(v.get("ok", false)):
		_outcome_lbl.text = "查無此戰報"
		return
	_plaque.set_title("海戰戰報", "%s · %s" % [String(v["location_label"]), String(v["pirate_name"])])
	_outcome_lbl.text = String(v["outcome_zh"])
	var rows: Array = v["count_rows"] as Array
	for i in range(_count_lbls.size()):
		(_count_lbls[i] as Label).text = String(rows[i]) if i < rows.size() else ""
	(_metric_lbls["merchant_crew_lost"] as Label).text = "%d 人" % int(v["merchant_crew_lost"])
	(_metric_lbls["pirate_crew_lost"] as Label).text = "%d 人" % int(v["pirate_crew_lost"])
	(_metric_lbls["captured_crew_joined"] as Label).text = "%d 人" % int(v["captured_crew_joined"])
	(_metric_lbls["armory_spent_pts"] as Label).text = "%d 點" % int(v["armory_spent_pts"])
	(_metric_lbls["bounty_text"] as Label).text = String(v["bounty_text"])
	(_metric_lbls["ransom_text"] as Label).text = String(v["ransom_text"])
	(_metric_lbls["cargo_lost_text"] as Label).text = String(v["cargo_lost_text"])
	(_metric_lbls["standing_points"] as Label).text = "+%d 點" % int(v["standing_points"])
	var loot: Array = v["loot_rows"] as Array
	_loot_lbl.text = ("貨損明細：%s" % "、".join(PackedStringArray(loot))) if not loot.is_empty() else "本戰無貨物損失。"
	var lines: PackedStringArray = PackedStringArray()
	for l_v in (v["summary_lines"] as Array):
		lines.append(String(l_v))
	_summary_lbl.text = "\n".join(lines)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"outcome_label": _outcome_lbl,
		"count_labels": _count_lbls,
		"metric_labels": _metric_lbls,
		"loot_label": _loot_lbl,
	}
