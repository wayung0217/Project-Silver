class_name UITabBar
extends HBoxContainer
## 成對青銅凸牌／胡桃木凹槽分頁籤列（UI_EXT_02a + UI_EXT_02b，等尺寸切換零抖動）。

signal tab_changed(index: int, tab_id: String)

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")

const ACTIVE_KEY: String = "UI_Tab_Active_Bronze"
const INACTIVE_KEY: String = "UI_Tab_Inactive_WoodWell"
const TAB_SEP_PX: int = 8
const TAB_HEIGHT_PX: int = 40
const TAB_PAD_H: int = 20
const TAB_PAD_V: int = 8
const TAB_FONT_SIZE: int = 15

const ACTIVE_TINT_NORMAL: Color = Color(0.98, 0.96, 0.94, 1.0)
const ACTIVE_TINT_SUBORDINATE: Color = Color(0.88, 0.86, 0.82, 1.0)
const INACTIVE_TINT: Color = Color(1.0, 1.0, 1.0, 1.0)

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _buttons: Array[Button] = []
var _tab_ids: PackedStringArray = PackedStringArray()
var _active_index: int = 0
var _subordinate: bool = false
var _pad_h: int = TAB_PAD_H
var _disabled_alpha: float = 0.35


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		tab_items: Array,
		active_idx: int = 0,
		subordinate: bool = false,
		tab_height_px: int = TAB_HEIGHT_PX,
		pad_h: int = TAB_PAD_H,
		disabled_alpha: float = 0.35) -> void:
	name = "UITabBar"
	_assets = assets
	_tb = tb
	_subordinate = subordinate
	_pad_h = pad_h
	_disabled_alpha = disabled_alpha
	add_theme_constant_override("separation", TAB_SEP_PX)

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()
	_buttons.clear()
	_tab_ids = PackedStringArray()

	var dis_tint := Color(0.76, 0.74, 0.70, _disabled_alpha)
	for i in range(tab_items.size()):
		var item_v: Variant = tab_items[i]
		var tid: String = str(i)
		var lbl: String = ""
		if item_v is Dictionary:
			var d: Dictionary = item_v as Dictionary
			tid = String(d.get("id", str(i)))
			lbl = String(d.get("label", tid))
		else:
			lbl = String(item_v)
		_tab_ids.append(tid)

		var btn := Button.new()
		btn.name = "Tab_%s" % tid
		btn.text = lbl
		btn.custom_minimum_size = Vector2(0.0, float(tab_height_px))
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.clip_text = true
		btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		btn.focus_mode = Control.FOCUS_NONE
		btn.add_theme_font_size_override("font_size", TAB_FONT_SIZE)
		btn.add_theme_constant_override("outline_size", 0)
		UIMotion.attach_button_feedback(btn, UIMotion.MODULATE_NORMAL, dis_tint)
		UIMotion.set_button_sfx(btn, "")
		btn.pressed.connect(_on_tab_pressed.bind(i))
		add_child(btn)
		_buttons.append(btn)

	set_active_index(clampi(active_idx, 0, maxi(0, _buttons.size() - 1)), false)


func set_active_index(idx: int, emit_sig: bool = false) -> void:
	if _buttons.is_empty():
		return
	_active_index = clampi(idx, 0, _buttons.size() - 1)
	var act_tint: Color = ACTIVE_TINT_SUBORDINATE if _subordinate else ACTIVE_TINT_NORMAL
	var act_sb: StyleBoxTexture = _assets.build_configured_stylebox(ACTIVE_KEY, [_pad_h, _pad_h, TAB_PAD_V, TAB_PAD_V], act_tint)
	var act_hov: StyleBoxTexture = _assets.build_configured_stylebox(ACTIVE_KEY, [_pad_h, _pad_h, TAB_PAD_V, TAB_PAD_V], Color(act_tint.r * 1.06, act_tint.g * 1.05, act_tint.b * 1.03, 1.0))
	var inact_sb: StyleBoxTexture = _assets.build_configured_stylebox(INACTIVE_KEY, [_pad_h, _pad_h, TAB_PAD_V, TAB_PAD_V], INACTIVE_TINT)
	var inact_hov: StyleBoxTexture = _assets.build_configured_stylebox(INACTIVE_KEY, [_pad_h, _pad_h, TAB_PAD_V, TAB_PAD_V], Color(1.12, 1.10, 1.05, 1.0))
	var act_fg: Color = _assets.color_of("bronze_tab_ink", Color("#FFF8EB"))
	var inact_fg: Color = _assets.color_of("wood_well_text", Color("#EDE4D3"))

	for i in range(_buttons.size()):
		var btn: Button = _buttons[i]
		var is_act: bool = (i == _active_index)
		btn.add_theme_stylebox_override("normal", act_sb if is_act else inact_sb)
		btn.add_theme_stylebox_override("hover", act_hov if is_act else inact_hov)
		btn.add_theme_stylebox_override("pressed", act_sb)
		btn.add_theme_stylebox_override("disabled", inact_sb)
		btn.add_theme_font_override("font", _tb.bold_font() if is_act else _tb.body_font())
		btn.add_theme_color_override("font_color", act_fg if is_act else inact_fg)
		btn.add_theme_color_override("font_hover_color", act_fg)
		btn.add_theme_color_override("font_pressed_color", act_fg)
		btn.add_theme_color_override("font_disabled_color", inact_fg)
		UIMotion.sync_button_state(btn)

	if emit_sig:
		tab_changed.emit(_active_index, String(_tab_ids[_active_index]))


func active_index() -> int:
	return _active_index


func get_tab_button(idx: int) -> Button:
	if idx < 0 or idx >= _buttons.size():
		return null
	return _buttons[idx]


func get_buttons() -> Array[Button]:
	return _buttons


func set_tab_disabled(idx: int, is_disabled: bool, tip: String = "") -> void:
	if idx < 0 or idx >= _buttons.size():
		return
	var btn: Button = _buttons[idx]
	btn.disabled = is_disabled
	if not tip.is_empty():
		btn.tooltip_text = tip
	UIMotion.sync_button_state(btn)


func set_tab_label(idx: int, label_text: String) -> void:
	if idx < 0 or idx >= _buttons.size():
		return
	_buttons[idx].text = label_text


func _on_tab_pressed(idx: int) -> void:
	if idx == _active_index:
		return
	AudioSvc.play_sfx_static("SFX_UI_TabWood" if _subordinate else "SFX_UI_PaperFlip")
	set_active_index(idx, true)

