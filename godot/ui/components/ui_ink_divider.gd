class_name UIInkDivider
extends MarginContainer
## 毛筆枯筆墨線分隔器（UI_EXT_05，水平 3-Slice 保留兩端起收筆鋒）。

const AssetProvider = preload("res://ui/services/asset_provider.gd")

const ASSET_KEY: String = "UI_Divider_InkRule_Brush"
const PRESCALE_W: int = 317
const DEFAULT_HEIGHT_PX: int = 10
const SLICE_MARGIN_H: int = 22
const DEFAULT_PAD_V: int = 4

var _patch: NinePatchRect = null


func setup(
		assets: AssetProvider,
		line_height_px: int = DEFAULT_HEIGHT_PX,
		pad_v_px: int = DEFAULT_PAD_V) -> void:
	name = "UIInkDivider"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var h_eff: int = clampi(line_height_px, 8, 12)
	add_theme_constant_override("margin_top", pad_v_px)
	add_theme_constant_override("margin_bottom", pad_v_px)
	add_theme_constant_override("margin_left", 0)
	add_theme_constant_override("margin_right", 0)

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	_patch = NinePatchRect.new()
	_patch.name = "InkRulePatch"
	_patch.texture = assets.get_prescaled_ui_texture(ASSET_KEY, PRESCALE_W, h_eff)
	_patch.patch_margin_left = SLICE_MARGIN_H
	_patch.patch_margin_right = SLICE_MARGIN_H
	_patch.patch_margin_top = 0
	_patch.patch_margin_bottom = 0
	_patch.axis_stretch_horizontal = NinePatchRect.AXIS_STRETCH_MODE_STRETCH
	_patch.axis_stretch_vertical = NinePatchRect.AXIS_STRETCH_MODE_STRETCH
	_patch.custom_minimum_size = Vector2(0.0, float(h_eff))
	_patch.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_patch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_patch.add_to_group("ui_decorative")
	add_child(_patch)
