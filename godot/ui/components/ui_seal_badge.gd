class_name UISealBadge
extends Control
## 古籍斑駁小朱印動態疊字徽章（UI_Icon_Seal_Stamp + 2 字或 4 字 2×2 篆印排布）。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const ASSET_KEY: String = "UI_Icon_Seal_Stamp"
const DEFAULT_SIZE_PX: int = 44
const MIN_SIZE_PX: int = 36
const MAX_SIZE_PX: int = 48
const FONT_SIZE_2CHAR: int = 14
const FONT_SIZE_4CHAR: int = 12
const LINE_SPACING_4CHAR: int = -2

var _stamp_bg: TextureRect = null
var _lbl: Label = null


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		seal_text: String,
		size_px: int = DEFAULT_SIZE_PX) -> void:
	name = "UISealBadge"
	var sz: int = clampi(size_px, MIN_SIZE_PX, MAX_SIZE_PX)
	custom_minimum_size = Vector2(float(sz), float(sz))
	size = Vector2(float(sz), float(sz))
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	_stamp_bg = TextureRect.new()
	_stamp_bg.name = "SealFrameTexture"
	_stamp_bg.texture = assets.get_scaled_icon_texture(ASSET_KEY, sz)
	_stamp_bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_stamp_bg.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_stamp_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_stamp_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stamp_bg.add_to_group("ui_decorative")
	add_child(_stamp_bg)

	_lbl = Label.new()
	_lbl.name = "SealGlyphText"
	_lbl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_lbl.add_theme_font_override("font", tb.bold_font())
	_lbl.add_theme_color_override("font_color", assets.color_of("seal_stamp_ink", Color("#8E261E")))
	_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_lbl)

	set_seal_text(seal_text)


func set_seal_text(raw_text: String) -> void:
	if _lbl == null:
		return
	var s: String = raw_text.strip_edges()
	if s.length() >= 4:
		_lbl.text = "%s\n%s" % [s.substr(0, 2), s.substr(2, 2)]
		_lbl.add_theme_font_size_override("font_size", FONT_SIZE_4CHAR)
		_lbl.add_theme_constant_override("line_spacing", LINE_SPACING_4CHAR)
	else:
		_lbl.text = s
		_lbl.add_theme_font_size_override("font_size", FONT_SIZE_2CHAR)
		_lbl.add_theme_constant_override("line_spacing", 0)
