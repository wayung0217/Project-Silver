class_name UIPlaqueHeader
extends PanelContainer
## 烏木嵌銅置頂標題木匾（UI_EXT_01 + 選配 UI_Icon_Close_Bronze）。

signal close_requested

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const ASSET_KEY: String = "UI_Plaque_Header_Ebony"
const CLOSE_ICON_KEY: String = "UI_Icon_Close_Bronze"
const MIN_HEIGHT_PX: int = 56
const TITLE_FONT_SIZE: int = 24
const SUBTITLE_FONT_SIZE: int = 14
const CLOSE_BTN_PX: int = 32
const CLOSE_ICON_PX: int = 30
const INNER_SEP_PX: int = 12

var _row: HBoxContainer = null
var _title_box: VBoxContainer = null
var _title_lbl: Label = null
var _subtitle_lbl: Label = null
var _close_btn: Button = null


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		title_text: String,
		subtitle_text: String = "",
		show_close: bool = true) -> void:
	name = "UIPlaqueHeader"
	custom_minimum_size = Vector2(0.0, float(MIN_HEIGHT_PX))
	size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var safe: Array[int] = assets.frame_safe_inset(ASSET_KEY)
	var pad_h: int = maxi(40, safe[0])
	var pad_v: int = maxi(8, safe[1])
	var sb: StyleBoxTexture = assets.build_configured_stylebox(ASSET_KEY, [pad_h, pad_h, pad_v, pad_v])
	add_theme_stylebox_override("panel", sb)

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	_row = HBoxContainer.new()
	_row.name = "PlaqueRow"
	_row.add_theme_constant_override("separation", INNER_SEP_PX)
	add_child(_row)

	_title_box = VBoxContainer.new()
	_title_box.name = "TitleStack"
	_title_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_title_box.add_theme_constant_override("separation", 2)
	_row.add_child(_title_box)

	_title_lbl = Label.new()
	_title_lbl.name = "PlaqueTitle"
	_title_lbl.text = title_text
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.clip_text = true
	_title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_title_lbl.add_theme_font_override("font", tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", TITLE_FONT_SIZE)
	_title_lbl.add_theme_color_override("font_color", assets.color_of("hud_text_ivory", Color("#FFF8EB")))
	_title_box.add_child(_title_lbl)

	_subtitle_lbl = Label.new()
	_subtitle_lbl.name = "PlaqueSubtitle"
	_subtitle_lbl.text = subtitle_text
	_subtitle_lbl.visible = not subtitle_text.is_empty()
	_subtitle_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtitle_lbl.clip_text = true
	_subtitle_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_subtitle_lbl.add_theme_font_override("font", tb.body_font())
	_subtitle_lbl.add_theme_font_size_override("font_size", SUBTITLE_FONT_SIZE)
	_subtitle_lbl.add_theme_color_override("font_color", assets.color_of("wood_well_text", Color("#EDE4D3")))
	_title_box.add_child(_subtitle_lbl)

	if show_close:
		_close_btn = Button.new()
		_close_btn.name = "PlaqueCloseBtn"
		_close_btn.custom_minimum_size = Vector2(float(CLOSE_BTN_PX), float(CLOSE_BTN_PX))
		_close_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_close_btn.tooltip_text = "關閉"
		_close_btn.icon = assets.get_scaled_icon_texture(CLOSE_ICON_KEY, CLOSE_ICON_PX)
		_close_btn.expand_icon = true
		_close_btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_close_btn.focus_mode = Control.FOCUS_NONE
		var empty_sb := StyleBoxEmpty.new()
		_close_btn.add_theme_stylebox_override("normal", empty_sb)
		_close_btn.add_theme_stylebox_override("hover", empty_sb)
		_close_btn.add_theme_stylebox_override("pressed", empty_sb)
		_close_btn.add_theme_stylebox_override("disabled", empty_sb)
		_close_btn.add_theme_stylebox_override("focus", empty_sb)
		UIMotion.attach_button_feedback(_close_btn)
		_close_btn.pressed.connect(func() -> void: close_requested.emit())
		_row.add_child(_close_btn)


func set_title(title_text: String, subtitle_text: String = "") -> void:
	if _title_lbl != null:
		_title_lbl.text = title_text
	if _subtitle_lbl != null:
		_subtitle_lbl.text = subtitle_text
		_subtitle_lbl.visible = not subtitle_text.is_empty()


func get_close_button() -> Button:
	return _close_btn
