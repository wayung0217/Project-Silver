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
const COMPACT_MIN_HEIGHT_PX: int = 44
const TITLE_FONT_SIZE: int = 24
const COMPACT_TITLE_FONT_SIZE: int = 18
const SUBTITLE_FONT_SIZE: int = 14
const COMPACT_SUBTITLE_FONT_SIZE: int = 12
const CLOSE_BTN_PX: int = 32
const COMPACT_CLOSE_BTN_PX: int = 28
const CLOSE_ICON_PX: int = 30
const COMPACT_CLOSE_ICON_PX: int = 26
const INNER_SEP_PX: int = 12
const COMPACT_INNER_SEP_PX: int = 8

var _row: HBoxContainer = null
var _title_box: VBoxContainer = null
var _title_lbl: Label = null
var _subtitle_lbl: Label = null
var _status_icons_box: HBoxContainer = null
var _status_icon_ids: Array = []
var _status_icon_nodes: Dictionary = {}
var _assets_ref: AssetProvider = null
var _close_btn: Button = null


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		title_text: String,
		subtitle_text: String = "",
		show_close: bool = true,
		compact: bool = false) -> void:
	name = "UIPlaqueHeader"
	_assets_ref = assets
	_status_icon_ids = []
	_status_icon_nodes.clear()
	var min_h: int = COMPACT_MIN_HEIGHT_PX if compact else MIN_HEIGHT_PX
	custom_minimum_size = Vector2(0.0, float(min_h))
	size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var safe: Array[int] = assets.frame_safe_inset(ASSET_KEY)
	var pad_h: int = 34 if compact else maxi(40, safe[0])
	var pad_v: int = 6 if compact else maxi(8, safe[1])
	var sb: StyleBoxTexture = assets.build_configured_stylebox(ASSET_KEY, [pad_h, pad_h, pad_v, pad_v])
	add_theme_stylebox_override("panel", sb)

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	_row = HBoxContainer.new()
	_row.name = "PlaqueRow"
	_row.add_theme_constant_override("separation", COMPACT_INNER_SEP_PX if compact else INNER_SEP_PX)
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
	_title_lbl.add_theme_font_size_override("font_size", COMPACT_TITLE_FONT_SIZE if compact else TITLE_FONT_SIZE)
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
	_subtitle_lbl.add_theme_font_size_override("font_size", COMPACT_SUBTITLE_FONT_SIZE if compact else SUBTITLE_FONT_SIZE)
	_subtitle_lbl.add_theme_color_override("font_color", assets.color_of("wood_well_text", Color("#EDE4D3")))
	_title_box.add_child(_subtitle_lbl)

	_status_icons_box = HBoxContainer.new()
	_status_icons_box.name = "StatusIconsRow"
	_status_icons_box.visible = false
	_status_icons_box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_status_icons_box.add_theme_constant_override("separation", 6)
	_row.add_child(_status_icons_box)

	if show_close:
		var cbtn_px: int = COMPACT_CLOSE_BTN_PX if compact else CLOSE_BTN_PX
		var cico_px: int = COMPACT_CLOSE_ICON_PX if compact else CLOSE_ICON_PX
		_close_btn = Button.new()
		_close_btn.name = "PlaqueCloseBtn"
		_close_btn.custom_minimum_size = Vector2(float(cbtn_px), float(cbtn_px))
		_close_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_close_btn.tooltip_text = "關閉（Esc 或右鍵）"
		_close_btn.icon = assets.get_scaled_icon_texture(CLOSE_ICON_KEY, cico_px)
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


func set_status_icons(icon_specs: Array, icon_px: int = 22) -> void:
	if _status_icons_box == null or _assets_ref == null:
		return
	var new_ids: Array = []
	for sp_v in icon_specs:
		var sp: Dictionary = sp_v
		new_ids.append(String(sp.get("id", "")))
	if new_ids.is_empty():
		_status_icons_box.visible = false
		if not _status_icon_ids.is_empty():
			for ch in _status_icons_box.get_children():
				_status_icons_box.remove_child(ch)
				ch.queue_free()
			_status_icon_ids = []
			_status_icon_nodes.clear()
		return
	_status_icons_box.visible = true
	if new_ids != _status_icon_ids:
		for ch in _status_icons_box.get_children():
			_status_icons_box.remove_child(ch)
			ch.queue_free()
		_status_icon_nodes.clear()
		_status_icon_ids = new_ids.duplicate()
		for sp_v in icon_specs:
			var sp: Dictionary = sp_v
			var iid: String = String(sp.get("id", ""))
			var tr := TextureRect.new()
			tr.name = "StatusIcon_%s" % iid
			tr.custom_minimum_size = Vector2(float(icon_px), float(icon_px))
			tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			tr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			tr.mouse_filter = Control.MOUSE_FILTER_PASS
			tr.add_to_group("ui_decorative")
			_status_icons_box.add_child(tr)
			_status_icon_nodes[iid] = tr
	for sp_v2 in icon_specs:
		var sp2: Dictionary = sp_v2
		var iid2: String = String(sp2.get("id", ""))
		var tr2: TextureRect = _status_icon_nodes.get(iid2, null) as TextureRect
		if tr2 != null:
			var ikey: String = String(sp2.get("icon_key", ""))
			if not ikey.is_empty():
				tr2.texture = _assets_ref.get_scaled_icon_texture(ikey, icon_px)
			tr2.tooltip_text = String(sp2.get("tooltip", ""))


func get_status_icons_box() -> HBoxContainer:
	return _status_icons_box


func set_title(title_text: String, subtitle_text: String = "") -> void:
	if _title_lbl != null:
		_title_lbl.text = title_text
	if _subtitle_lbl != null:
		_subtitle_lbl.text = subtitle_text
		_subtitle_lbl.visible = not subtitle_text.is_empty()


func set_title_alignment(align: HorizontalAlignment) -> void:
	if _title_lbl != null:
		_title_lbl.horizontal_alignment = align
	if _subtitle_lbl != null:
		_subtitle_lbl.horizontal_alignment = align


func get_title_label() -> Label:
	return _title_lbl


func get_subtitle_label() -> Label:
	return _subtitle_lbl


func get_header_row() -> HBoxContainer:
	return _row


func get_close_button() -> Button:
	return _close_btn
