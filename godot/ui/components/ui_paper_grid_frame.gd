class_name UIPaperGridFrame
extends PanelContainer
## 宣紙雙重朱絲欄帳冊內框（UI_EXT_06），可選配雙烏絲毛筆線夾住之古籍溫潤表頭列。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")

const PLAIN_ASSET_KEY: String = "UI_Frame_Paper_Plain_Ruled"
const CHART_ASSET_KEY: String = "UI_Chart_PaperGrid_Frame"
const ASSET_KEY: String = CHART_ASSET_KEY
const HEADER_FONT_SIZE: int = 14
const HEADER_GAP_PX: int = 8
const BODY_SEP_PX: int = 8

var _root_vbox: VBoxContainer = null
var _header_box: VBoxContainer = null
var _body_slot: VBoxContainer = null


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		header_columns: Array = [],
		with_chart_grid: bool = false) -> void:
	name = "UIPaperGridFrame"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var chosen_key: String = CHART_ASSET_KEY if with_chart_grid else PLAIN_ASSET_KEY
	var safe: Array[int] = assets.frame_safe_inset(chosen_key)
	var pl: int = maxi(28, safe[0])
	var pt: int = maxi(28, safe[1])
	var pr: int = maxi(28, safe[2])
	var pb: int = maxi(28, safe[3])
	var sb: StyleBoxTexture = assets.build_configured_stylebox(chosen_key, [pl, pr, pt, pb])
	add_theme_stylebox_override("panel", sb)

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	_root_vbox = VBoxContainer.new()
	_root_vbox.name = "PaperGridRoot"
	_root_vbox.add_theme_constant_override("separation", BODY_SEP_PX)
	add_child(_root_vbox)

	if not header_columns.is_empty():
		_header_box = VBoxContainer.new()
		_header_box.name = "AntiqueLedgerHeader"
		_header_box.add_theme_constant_override("separation", 2)
		_root_vbox.add_child(_header_box)

		var top_rule := UIInkDivider.new()
		top_rule.setup(assets, 8, 2)
		_header_box.add_child(top_rule)

		var hdr_row := HBoxContainer.new()
		hdr_row.name = "HeaderColumns"
		hdr_row.add_theme_constant_override("separation", HEADER_GAP_PX)
		_header_box.add_child(hdr_row)

		var ink: Color = Color("#2B2623")
		for col_v in header_columns:
			var col_lbl := Label.new()
			if col_v is Dictionary:
				var d: Dictionary = col_v as Dictionary
				col_lbl.text = String(d.get("text", ""))
				var mw: float = float(d.get("min_w", 0))
				if mw > 0.0:
					col_lbl.custom_minimum_size.x = mw
				if bool(d.get("expand", false)):
					col_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				col_lbl.horizontal_alignment = int(d.get("align", HORIZONTAL_ALIGNMENT_LEFT)) as HorizontalAlignment
			else:
				col_lbl.text = String(col_v)
				col_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			col_lbl.add_theme_font_override("font", tb.bold_font())
			col_lbl.add_theme_font_size_override("font_size", HEADER_FONT_SIZE)
			col_lbl.add_theme_color_override("font_color", ink)
			hdr_row.add_child(col_lbl)

		var bot_rule := UIInkDivider.new()
		bot_rule.setup(assets, 8, 2)
		_header_box.add_child(bot_rule)

	_body_slot = VBoxContainer.new()
	_body_slot.name = "PaperGridBody"
	_body_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_slot.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body_slot.add_theme_constant_override("separation", BODY_SEP_PX)
	_root_vbox.add_child(_body_slot)


func body_container() -> VBoxContainer:
	return _body_slot
