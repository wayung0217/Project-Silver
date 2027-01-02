class_name UIPhysicalBar
extends HBoxContainer
## 專物專用物理木槽量表組件（G8D）：
## 外框統一使用 UI_Bar_Frame_WoodTrough 內凹烏木青銅槽，內嵌對應物理材質條與屬性頭標：
##   - MODE_HULL：堅木耐久條（>50% 原色青綠 / 21~50% 暖琥珀 / <=20% 暗朱紅危船警色）
##   - MODE_CARGO：貨艙木箱滿載條（純整數格數，精確小數體積置入 Tooltip）
##   - MODE_PROGRESS / MODE_RATIO：銅尺刻度條（施工備料 / 人口比率）

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const MODE_HULL: int = 0
const MODE_CARGO: int = 1
const MODE_PROGRESS: int = 2
const MODE_RATIO: int = 3
const MODE_SAIL: int = 4

const FRAME_KEY: String = "UI_Bar_Frame_WoodTrough"
const FILL_KEYS: Dictionary = {
	MODE_HULL: "UI_Bar_Fill_Hull_Timber",
	MODE_CARGO: "UI_Bar_Fill_Cargo_Crate",
	MODE_PROGRESS: "UI_Bar_Fill_Progress_Ruler",
	MODE_RATIO: "UI_Bar_Fill_Progress_Ruler",
	MODE_SAIL: "UI_Bar_Fill_Sail_Canvas",
}
const ICON_KEYS: Dictionary = {
	MODE_HULL: "UI_Icon_Stat_Hull",
	MODE_CARGO: "UI_Icon_Stat_Cargo",
	MODE_PROGRESS: "UI_Icon_Stat_Build",
	MODE_SAIL: "UI_Icon_Stat_Sail",
}
const HULL_COLOR_SAFE := Color(1.0, 1.0, 1.0, 1.0)
const HULL_COLOR_WARN := Color(1.06, 0.84, 0.46, 1.0)
const HULL_COLOR_DANGER := Color(0.95, 0.38, 0.32, 1.0)
const DEFAULT_MARKER_COLOR := Color("#2B2623")


class _ThresholdMarkerOverlay extends Control:
	var _markers: Array = []

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		add_to_group("ui_decorative")

	func set_markers(markers: Array) -> void:
		_markers = markers.duplicate(true)
		queue_redraw()

	func _draw() -> void:
		if _markers.is_empty() or size.x <= 2.0 or size.y <= 2.0:
			return
		for m_v in _markers:
			var pct: int = 0
			var col: Color = DEFAULT_MARKER_COLOR
			if m_v is Dictionary:
				var md: Dictionary = m_v as Dictionary
				pct = clampi(int(md.get("pct", 0)), 0, 100)
				var cv: Variant = md.get("color", null)
				if cv is Color:
					col = cv as Color
			else:
				pct = clampi(int(m_v), 0, 100)
			if pct <= 0 or pct >= 100:
				continue
			var x: float = clampf(roundf(size.x * float(pct) / 100.0), 1.0, size.x - 1.0)
			draw_line(Vector2(x, 0.0), Vector2(x, size.y), col, 1.5, false)

var _mode: int = MODE_HULL
var _assets: AssetProvider = null
var _icon_rect: TextureRect = null
var _trough: PanelContainer = null
var _fill_rect: TextureRect = null
var _marker_overlay: _ThresholdMarkerOverlay = null
var _value_lbl: Label = null
var _interactive: bool = false
var _interactive_step_pct: int = 5
var _interactive_dragging: bool = false
var _interactive_callback: Callable = Callable()


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		mode: int,
		pct_int: int = 100,
		value_text: String = "",
		tip_text: String = "",
		bar_h: int = 18,
		show_icon: bool = true,
		value_min_w: int = 44) -> void:
	name = "UIPhysicalBar"
	_assets = assets
	_mode = mode
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 6)

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	var use_icon: bool = show_icon and ICON_KEYS.has(mode)
	if use_icon:
		var icon_px: int = maxi(18, bar_h + 2)
		_icon_rect = TextureRect.new()
		_icon_rect.name = "BarStatIcon"
		_icon_rect.texture = assets.get_scaled_icon_texture(String(ICON_KEYS[mode]), icon_px)
		_icon_rect.custom_minimum_size = Vector2(float(icon_px), float(icon_px))
		_icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_icon_rect.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_icon_rect.mouse_filter = Control.MOUSE_FILTER_PASS
		_icon_rect.add_to_group("ui_decorative")
		add_child(_icon_rect)

	var pad_t: int = maxi(3, int(round(float(bar_h) * 0.22)))
	var pad_b: int = maxi(3, int(round(float(bar_h) * 0.24)))
	_trough = PanelContainer.new()
	_trough.name = "BarWoodTrough"
	_trough.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_trough.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_trough.custom_minimum_size = Vector2(68.0, float(bar_h))
	_trough.clip_contents = true
	_trough.mouse_filter = Control.MOUSE_FILTER_PASS
	_trough.add_theme_stylebox_override(
		"panel",
		assets.build_configured_stylebox(FRAME_KEY, [6, 6, pad_t, pad_b])
	)
	add_child(_trough)

	var track := Control.new()
	track.name = "BarFillTrack"
	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track.size_flags_vertical = Control.SIZE_EXPAND_FILL
	track.clip_contents = true
	track.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_trough.add_child(track)

	_fill_rect = TextureRect.new()
	_fill_rect.name = "BarFillTexture"
	_fill_rect.texture = assets.get_texture(String(FILL_KEYS.get(mode, "UI_Bar_Fill_Progress_Ruler")))
	_fill_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_fill_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_fill_rect.anchor_left = 0.0
	_fill_rect.anchor_top = 0.0
	_fill_rect.anchor_bottom = 1.0
	_fill_rect.anchor_right = 1.0
	_fill_rect.offset_left = 0.0
	_fill_rect.offset_top = 0.0
	_fill_rect.offset_right = 0.0
	_fill_rect.offset_bottom = 0.0
	_fill_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fill_rect.add_to_group("ui_decorative")
	track.add_child(_fill_rect)

	_marker_overlay = _ThresholdMarkerOverlay.new()
	_marker_overlay.name = "BarThresholdMarkers"
	track.add_child(_marker_overlay)

	_value_lbl = Label.new()
	_value_lbl.name = "BarValueLabel"
	_value_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_value_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_value_lbl.custom_minimum_size = Vector2(float(value_min_w), 0.0)
	_value_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_value_lbl.add_theme_font_size_override("font_size", 12)
	_value_lbl.add_theme_color_override("font_color", assets.color_of("charcoal_ink", Color("#1E1815")))
	tb.apply_bold_numeric_font(_value_lbl)
	add_child(_value_lbl)

	set_value(pct_int, value_text, tip_text)


func set_value(pct_int: int, value_text: String, tip_text: String = "") -> void:
	var clamped: int = clampi(pct_int, 0, 100)
	if _fill_rect != null:
		_fill_rect.anchor_right = float(clamped) / 100.0
		_fill_rect.visible = (clamped > 0)
		if _mode == MODE_HULL:
			if clamped > 50:
				_fill_rect.modulate = HULL_COLOR_SAFE
			elif clamped > 20:
				_fill_rect.modulate = HULL_COLOR_WARN
			else:
				_fill_rect.modulate = HULL_COLOR_DANGER
		else:
			_fill_rect.modulate = Color(1.0, 1.0, 1.0, 1.0)
	if _value_lbl != null:
		_value_lbl.text = value_text
		_value_lbl.visible = not value_text.is_empty()
		if _mode == MODE_HULL and _assets != null:
			if clamped <= 20:
				_value_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red", Color("#8E261E")))
			elif clamped <= 50:
				_value_lbl.add_theme_color_override("font_color", Color("#7A4E14"))
			else:
				_value_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink", Color("#1E1815")))
	if not tip_text.is_empty():
		tooltip_text = tip_text
		if _trough != null:
			_trough.tooltip_text = tip_text
		if _icon_rect != null:
			_icon_rect.tooltip_text = tip_text


func set_cargo_ints(used_int: int, cap_int: int, exact_used_text: String = "") -> void:
	var pct: int = clampi(int(used_int * 100 / maxi(1, cap_int)), 0, 100)
	var disp: String = "%d 格（限 %d）" % [used_int, cap_int]
	var tip: String = (
		"已用艙容：%s 格（顯示取整為 %d 格，總容 %d 格）" % [exact_used_text, used_int, cap_int]
		if not exact_used_text.is_empty()
		else "已用艙容：%d 格（總容 %d 格）" % [used_int, cap_int]
	)
	set_value(pct, disp, tip)


func set_threshold_markers(markers: Array) -> void:
	if _marker_overlay != null:
		_marker_overlay.set_markers(markers)


func get_threshold_markers_overlay() -> Control:
	return _marker_overlay


func get_value_label() -> Label:
	return _value_lbl


func enable_interactive_ratio(step_pct: int, on_changed: Callable) -> void:
	_interactive = true
	_interactive_step_pct = maxi(1, step_pct)
	_interactive_callback = on_changed
	if _trough != null:
		_trough.mouse_filter = Control.MOUSE_FILTER_STOP
		_trough.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		if not _trough.gui_input.is_connected(_on_trough_gui_input):
			_trough.gui_input.connect(_on_trough_gui_input)


func set_ratio_from_local_x(local_x: float, emit_callback: bool = true, is_release: bool = true) -> int:
	if _trough == null:
		return 0
	var w: float = maxf(1.0, _trough.size.x)
	var ratio: float = clampf(local_x / w, 0.0, 1.0)
	var step: int = maxi(1, _interactive_step_pct)
	var pct: int = clampi(int(round((ratio * 100.0) / float(step))) * step, 0, 100)
	set_value(pct, "")
	if emit_callback and _interactive_callback.is_valid():
		_interactive_callback.call(pct, is_release)
	return pct


func _on_trough_gui_input(ev: InputEvent) -> void:
	if not _interactive or _trough == null:
		return
	if ev is InputEventMouseButton:
		var mb: InputEventMouseButton = ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_interactive_dragging = true
				set_ratio_from_local_x(mb.position.x, true, false)
				_trough.accept_event()
			elif _interactive_dragging:
				_interactive_dragging = false
				set_ratio_from_local_x(mb.position.x, true, true)
				_trough.accept_event()
	elif ev is InputEventMouseMotion and _interactive_dragging:
		var mm: InputEventMouseMotion = ev as InputEventMouseMotion
		set_ratio_from_local_x(mm.position.x, true, false)
		_trough.accept_event()


static func build_slipway_slots(assets: AssetProvider, total_slots: int, busy_slots: int, icon_px: int = 22) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.name = "SlipwaySlotsRow"
	row.add_theme_constant_override("separation", 4)
	row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var safe_total: int = maxi(0, total_slots)
	var safe_busy: int = clampi(busy_slots, 0, safe_total)
	row.tooltip_text = "船台占用：%d 座（共 %d 座）" % [safe_busy, safe_total]
	for i in range(safe_total):
		var is_busy: bool = (i < safe_busy)
		var icon := TextureRect.new()
		icon.name = "SlipwaySlot_%d" % i
		icon.texture = assets.get_scaled_icon_texture(
			"UI_Icon_Slipway_Busy" if is_busy else "UI_Icon_Slipway_Empty",
			icon_px
		)
		icon.custom_minimum_size = Vector2(float(icon_px), float(icon_px))
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.mouse_filter = Control.MOUSE_FILTER_PASS
		icon.tooltip_text = "船台 %d：占用施工中" % (i + 1) if is_busy else "船台 %d：空閒可用" % (i + 1)
		icon.add_to_group("ui_decorative")
		row.add_child(icon)
	return row
