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
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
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


## 收緊短內容自適應浮窗高度：先鎖定內文寬度再量測最小包裹高度，防止換行 Label 在寬度歸零時暴衝至全螢幕高。
func fit_compact_to_width(target_w: float, max_h: float = 0.0) -> Vector2:
	anchor_left = 0.0
	anchor_top = 0.0
	anchor_right = 0.0
	anchor_bottom = 0.0
	size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	if _root_vbox != null:
		_root_vbox.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	if _body_slot != null:
		_body_slot.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	var sb: StyleBox = get_theme_stylebox("panel")
	var pad_l: float = sb.get_margin(SIDE_LEFT) if sb != null else 28.0
	var pad_r: float = sb.get_margin(SIDE_RIGHT) if sb != null else 28.0
	var inner_w: float = maxf(80.0, target_w - pad_l - pad_r)
	if _body_slot != null:
		_constrain_wrapped_labels(_body_slot, inner_w)
		_body_slot.update_minimum_size()
	if _root_vbox != null:
		_root_vbox.update_minimum_size()
	custom_minimum_size = Vector2(target_w, 0.0)
	update_minimum_size()
	reset_size()
	var ms: Vector2 = get_combined_minimum_size()
	var fit_w: float = maxf(target_w, ms.x)
	var fit_h: float = ms.y
	if max_h > 0.0:
		fit_h = minf(fit_h, max_h)
	size = Vector2(fit_w, fit_h)
	return size


func _constrain_wrapped_labels(node: Node, max_w: float) -> void:
	for ch in node.get_children():
		if ch is Label:
			var lbl: Label = ch as Label
			if lbl.autowrap_mode != TextServer.AUTOWRAP_OFF:
				lbl.custom_minimum_size.x = max_w
				lbl.size.x = max_w
				lbl.update_minimum_size()
		elif ch is Container:
			_constrain_wrapped_labels(ch, max_w)
			(ch as Container).update_minimum_size()
