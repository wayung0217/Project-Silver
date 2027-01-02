class_name UICompactCoinButton
extends Button
## 路線 1B 單行緊湊交易銅牌快按（UI_EXT_03，單一母圖衍生三態與 0.35 淡空槽 Disabled）。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const DEFAULT_ASSET_KEY: String = "UI_Btn_Trade_Compact_Coin"
const ASSET_KEY: String = DEFAULT_ASSET_KEY
const MIN_HEIGHT_PX: int = 34
const DEFAULT_MIN_WIDTH_PX: int = 68
const PAD_H: int = 12
const PAD_V: int = 6
const COIN_FONT_SIZE: int = 14
const COIN_ICON_PX: int = 16

var _plate_key: String = DEFAULT_ASSET_KEY
var _icon_key: String = ""


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		label_text: String,
		is_disabled: bool = false,
		tip: String = "",
		min_w_px: int = 0,
		plate_key: String = DEFAULT_ASSET_KEY,
		icon_key: String = "") -> void:
	text = label_text
	tooltip_text = tip
	var target_w: float = maxf(custom_minimum_size.x, float(min_w_px if min_w_px > 0 else DEFAULT_MIN_WIDTH_PX))
	custom_minimum_size = Vector2(target_w, maxf(custom_minimum_size.y, float(MIN_HEIGHT_PX)))
	focus_mode = Control.FOCUS_NONE
	clip_text = false

	var fg: Color = assets.color_of("hud_text_ivory", Color("#FFF8EB"))
	tb.apply_bold_numeric_font(self)
	add_theme_font_size_override("font_size", COIN_FONT_SIZE)
	add_theme_color_override("font_color", fg)
	add_theme_color_override("font_hover_color", fg)
	add_theme_color_override("font_pressed_color", assets.color_of("wood_well_text", Color("#EDE4D3")))
	add_theme_color_override("font_disabled_color", fg)
	add_theme_constant_override("outline_size", 0)
	add_theme_constant_override("h_separation", 4)
	expand_icon = false

	_plate_key = ""
	_icon_key = "__unset__"
	set_plate_style(assets, plate_key, icon_key)

	disabled = is_disabled
	UIMotion.attach_button_feedback(self)
	UIMotion.set_button_sfx(self, "")


func set_plate_style(assets: AssetProvider, plate_key: String, icon_key: String = "") -> void:
	if assets == null:
		return
	var eff_plate: String = plate_key if (not plate_key.is_empty() and not assets.asset_entry(plate_key).is_empty()) else DEFAULT_ASSET_KEY
	if eff_plate != _plate_key:
		_plate_key = eff_plate
		var norm_sb: StyleBoxTexture = assets.build_configured_stylebox(eff_plate, [PAD_H, PAD_H, PAD_V, PAD_V], UIMotion.MODULATE_NORMAL)
		var hov_sb: StyleBoxTexture = assets.build_configured_stylebox(eff_plate, [PAD_H, PAD_H, PAD_V, PAD_V], UIMotion.MODULATE_HOVER)
		var prs_sb: StyleBoxTexture = assets.build_configured_stylebox(eff_plate, [PAD_H, PAD_H, PAD_V + 1, maxi(1, PAD_V - 1)], UIMotion.MODULATE_PRESSED)
		add_theme_stylebox_override("normal", norm_sb)
		add_theme_stylebox_override("hover", hov_sb)
		add_theme_stylebox_override("pressed", prs_sb)
		add_theme_stylebox_override("disabled", norm_sb)
	if icon_key != _icon_key:
		_icon_key = icon_key
		if icon_key.is_empty():
			icon = null
		else:
			icon = assets.get_scaled_icon_texture(icon_key, COIN_ICON_PX)


func set_coin_disabled(is_disabled: bool, tip: String = "") -> void:
	disabled = is_disabled
	if not tip.is_empty():
		tooltip_text = tip
	UIMotion.sync_button_state(self)
