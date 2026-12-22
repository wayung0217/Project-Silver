class_name UIAudioSettingsGrid
extends VBoxContainer
## G10 器物化 2×2 音訊設定網格（嚴禁原生 HSlider）：
##   左上：主音量 ｜ 右上：背景配樂
##   左下：環境底噪 ｜ 右下：器物音效
## 每格採用：上行「名稱＋整數百分比（如 85%）」、下行「－ 銅扣 ＋ 可拖曳點擊之青銅尺木槽量表 ＋ ＋ 銅扣」。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UICompactCoinButton = preload("res://ui/components/ui_compact_coin_button.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const CHANNELS: Array = [
	{"id": "master", "label": "主音量", "tip": "調整整體音訊輸出音量"},
	{"id": "bgm", "label": "背景配樂", "tip": "調整主選單、海圖巡航與海戰配樂音量"},
	{"id": "ambience", "label": "環境底噪", "tip": "調整酒館等環境音音量"},
	{"id": "sfx", "label": "器物音效", "tip": "調整按鈕、商貿、航行與海戰音效音量"},
]

const INK_DARK: Color = Color("#1E1815")
const INK_VAL: Color = Color("#3A2B1D")
const CELL_PAD_H: int = 10
const CELL_PAD_V: int = 8

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _cells: Dictionary = {}
var _bars: Dictionary = {}
var _val_labels: Dictionary = {}
var _step_pct: int = 5
var _audio_override: Node = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_audio_override: Node = null, compact_mode: bool = false) -> void:
	name = "UIAudioSettingsGrid"
	_assets = p_assets
	_tb = p_tb
	_audio_override = p_audio_override
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 6 if compact_mode else 10)

	var am: Node = _get_audio()
	if am != null and am.has_method("get_volume_step_pct"):
		_step_pct = maxi(1, int(am.call("get_volume_step_pct")))

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()
	_cells.clear()
	_bars.clear()
	_val_labels.clear()

	var grid := GridContainer.new()
	grid.name = "AudioGrid2x2"
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 10 if compact_mode else 14)
	grid.add_theme_constant_override("v_separation", 6 if compact_mode else 10)
	add_child(grid)

	for ch_v in CHANNELS:
		var ch_info: Dictionary = ch_v as Dictionary
		var cid: String = String(ch_info["id"])
		var clabel: String = String(ch_info["label"])
		var ctip: String = String(ch_info["tip"])
		var cell: PanelContainer = _build_cell(cid, clabel, ctip, compact_mode)
		grid.add_child(cell)
		_cells[cid] = cell

	sync_from_audio()


func _build_cell(cid: String, clabel: String, ctip: String, compact_mode: bool) -> PanelContainer:
	var card := PanelContainer.new()
	card.name = "AudioCell_" + cid
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.tooltip_text = ctip
	card.add_theme_stylebox_override(
		"panel",
		_tb.make_recessed_card_stylebox(CELL_PAD_H, 5 if compact_mode else CELL_PAD_V, Color(0.95, 0.93, 0.89, 1.0))
	)

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 4 if compact_mode else 6)
	card.add_child(vb)

	var top_row := HBoxContainer.new()
	top_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_row.add_theme_constant_override("separation", 6)
	vb.add_child(top_row)

	var name_lbl := Label.new()
	name_lbl.name = "AudioName_" + cid
	name_lbl.text = clabel
	name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_lbl.add_theme_font_override("font", _tb.bold_font())
	name_lbl.add_theme_font_size_override("font_size", 14)
	name_lbl.add_theme_color_override("font_color", INK_DARK)
	top_row.add_child(name_lbl)

	var pct_lbl := Label.new()
	pct_lbl.name = "AudioPct_" + cid
	pct_lbl.text = "80%"
	pct_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	pct_lbl.custom_minimum_size = Vector2(46.0, 0.0)
	pct_lbl.add_theme_font_size_override("font_size", 14)
	pct_lbl.add_theme_color_override("font_color", INK_VAL)
	_tb.apply_bold_numeric_font(pct_lbl)
	top_row.add_child(pct_lbl)
	_val_labels[cid] = pct_lbl

	var ctrl_row := HBoxContainer.new()
	ctrl_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ctrl_row.add_theme_constant_override("separation", 6)
	vb.add_child(ctrl_row)

	var btn_minus := UICompactCoinButton.new()
	btn_minus.name = "BtnVolMinus_" + cid
	btn_minus.setup(_assets, _tb, "－", false, "降低 %s（%d%%）" % [clabel, _step_pct], 36)
	btn_minus.custom_minimum_size = Vector2(36.0, 30.0 if compact_mode else 34.0)
	UIMotion.set_button_sfx(btn_minus, "")
	btn_minus.pressed.connect(_on_step_pressed.bind(cid, -_step_pct))
	ctrl_row.add_child(btn_minus)

	var bar := UIPhysicalBar.new()
	bar.name = "AudioBar_" + cid
	bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 80, "", ctip, 18 if compact_mode else 20, false, 0)
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.enable_interactive_ratio(_step_pct, func(new_pct: int, is_release: bool) -> void:
		_apply_channel_volume(cid, new_pct, cid == "sfx" and is_release)
	)
	ctrl_row.add_child(bar)
	_bars[cid] = bar

	var btn_plus := UICompactCoinButton.new()
	btn_plus.name = "BtnVolPlus_" + cid
	btn_plus.setup(_assets, _tb, "＋", false, "提高 %s（%d%%）" % [clabel, _step_pct], 36)
	btn_plus.custom_minimum_size = Vector2(36.0, 30.0 if compact_mode else 34.0)
	UIMotion.set_button_sfx(btn_plus, "")
	btn_plus.pressed.connect(_on_step_pressed.bind(cid, _step_pct))
	ctrl_row.add_child(btn_plus)

	return card


func _get_audio() -> Node:
	if _audio_override != null and is_instance_valid(_audio_override):
		return _audio_override
	return AudioSvc.get_instance()


func _on_step_pressed(cid: String, delta_pct: int) -> void:
	var am: Node = _get_audio()
	var cur: int = 80
	if am != null and am.has_method("get_volume_pct"):
		cur = int(am.call("get_volume_pct", cid))
	elif _val_labels.has(cid):
		cur = int((_val_labels[cid] as Label).text.replace("%", ""))
	var target: int = clampi(cur + delta_pct, 0, 100)
	_apply_channel_volume(cid, target, cid == "sfx")


func _apply_channel_volume(cid: String, pct: int, preview_sfx: bool) -> void:
	var clamped: int = clampi(pct, 0, 100)
	var am: Node = _get_audio()
	if am != null and am.has_method("set_volume_pct"):
		am.call("set_volume_pct", cid, clamped, true)
		if preview_sfx and am.has_method("play_sfx"):
			am.call("play_sfx", "SFX_UI_BronzeClick", "")
	elif preview_sfx:
		AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	_update_cell_visual(cid, clamped)


func _update_cell_visual(cid: String, pct: int) -> void:
	var clamped: int = clampi(pct, 0, 100)
	if _val_labels.has(cid):
		(_val_labels[cid] as Label).text = "%d%%" % clamped
	if _bars.has(cid):
		(_bars[cid] as UIPhysicalBar).set_value(clamped, "")


func sync_from_audio() -> void:
	var am: Node = _get_audio()
	for ch_v in CHANNELS:
		var cid: String = String((ch_v as Dictionary)["id"])
		var pct: int = 80
		if am != null and am.has_method("get_volume_pct"):
			pct = int(am.call("get_volume_pct", cid))
		_update_cell_visual(cid, pct)


func get_bar(cid: String) -> UIPhysicalBar:
	return _bars.get(cid, null) as UIPhysicalBar


func get_value_label(cid: String) -> Label:
	return _val_labels.get(cid, null) as Label
