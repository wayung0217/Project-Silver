extends RefCounted
## M6 視覺主題建構器：載入快取思源宋體（或系統繁中明體回退），
## 並組裝「淡底重器」立體斜角 StyleBox 與等寬數字（tnum）字體主題。

const AssetProvider = preload("res://ui/services/asset_provider.gd")

const SYSTEM_MING_FALLBACKS: PackedStringArray = [
	"Noto Serif CJK TC",
	"Source Han Serif TC",
	"PMingLiU",
	"MingLiU",
	"Noto Sans CJK TC",
	"WenQuanYi Zen Hei",
	"Microsoft JhengHei",
	"Sans-Serif",
]

const FONT_SIZE_BASE: int = 18
const FONT_SIZE_TITLE: int = 44
const FONT_SIZE_SUBTITLE: int = 20
const FONT_SIZE_HUD: int = 18

var _assets: AssetProvider = null
var _body_font: Font = null
var _bold_font: Font = null
var _numeric_font: FontVariation = null
var _bold_numeric_font: FontVariation = null
var _theme: Theme = null
var _font_source: String = "system_fallback"


func _init(p_assets: AssetProvider, p_force_system_fallback: bool = false) -> void:
	_assets = p_assets
	_init_fonts(p_force_system_fallback)
	_build_theme()


func font_source() -> String:
	return _font_source


func body_font() -> Font:
	return _body_font


func bold_font() -> Font:
	return _bold_font


func numeric_font() -> FontVariation:
	return _numeric_font


func bold_numeric_font() -> FontVariation:
	return _bold_numeric_font


func theme() -> Theme:
	return _theme


func apply_numeric_font(ctrl: Control) -> void:
	if _numeric_font != null:
		ctrl.add_theme_font_override("font", _numeric_font)


func apply_bold_numeric_font(ctrl: Control) -> void:
	if _bold_numeric_font != null:
		ctrl.add_theme_font_override("font", _bold_numeric_font)
	elif _bold_font != null:
		ctrl.add_theme_font_override("font", _bold_font)


func style_primary_button(btn: Button, content_override: Variant = null) -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(1.09, 1.06, 1.01, 1.0)))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.86, 0.84, 0.80, 1.0)))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.68, 0.65, 0.62, 0.85)))
	btn.add_theme_color_override("font_color", Color(0.98, 0.95, 0.88))
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.98, 0.92))
	btn.add_theme_color_override("font_pressed_color", Color(0.90, 0.86, 0.78))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))


func style_secondary_button(btn: Button, content_override: Variant = null) -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.12, 1.08, 1.04, 1.0)))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.82, 0.80, 0.78, 1.0)))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.62, 0.60, 0.58, 0.72)))
	btn.add_theme_color_override("font_color", Color(0.95, 0.91, 0.83))
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.96, 0.88))
	btn.add_theme_color_override("font_pressed_color", Color(0.85, 0.81, 0.74))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))


func style_danger_button(btn: Button, content_override: Variant = null) -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.22, 0.54, 0.46, 1.0)))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.30, 0.62, 0.52, 1.0)))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.95, 0.42, 0.36, 1.0)))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.62, 0.60, 0.58, 0.72)))
	btn.add_theme_color_override("font_color", Color(0.99, 0.95, 0.90))
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.98, 0.95))
	btn.add_theme_color_override("font_pressed_color", Color(0.92, 0.86, 0.82))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))


func style_active_subtab(btn: Button, content_override: Variant = null) -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.86, 0.84, 0.80, 1.0)))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.92, 0.90, 0.86, 1.0)))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.80, 0.78, 0.74, 1.0)))
	btn.add_theme_color_override("font_color", Color(0.98, 0.95, 0.88))


func style_inactive_subtab(btn: Button, content_override: Variant = null) -> void:
	style_secondary_button(btn, content_override)


func style_parchment_panel(panel: PanelContainer, content_override: Variant = null) -> void:
	panel.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_Panel_Drawer_Main", content_override))


func style_topbar_panel(panel: PanelContainer, content_override: Variant = null) -> void:
	panel.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_HUD_TopBar_Base", content_override))


func make_parchment_inner_style(pad_h: int = 10, pad_v: int = 8, highlight: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("net_profit_highlight") if highlight else _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("bronze_gold") if highlight else _assets.color_of("good_slot_border")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 3
	sb.corner_radius_top_right = 3
	sb.corner_radius_bottom_left = 3
	sb.corner_radius_bottom_right = 3
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func make_zebra_row_style(row_idx: int, highlight: bool = false, pad_h: int = 8, pad_v: int = 5) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if highlight:
		sb.bg_color = _assets.color_of("net_profit_highlight")
		sb.border_color = _assets.color_of("bronze_gold")
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif (row_idx % 2) == 1:
		sb.bg_color = _assets.color_of("parchment_zebra")
	else:
		sb.bg_color = _assets.color_of("parchment_card")
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func style_good_icon_slot(panel: PanelContainer, pad: int = 3) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("good_slot_bg")
	sb.border_color = _assets.color_of("good_slot_border")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 2
	sb.corner_radius_top_right = 2
	sb.corner_radius_bottom_left = 2
	sb.corner_radius_bottom_right = 2
	sb.content_margin_left = float(pad)
	sb.content_margin_right = float(pad)
	sb.content_margin_top = float(pad)
	sb.content_margin_bottom = float(pad)
	panel.add_theme_stylebox_override("panel", sb)


func _init_fonts(force_system_fallback: bool = false) -> void:
	var cfg: Dictionary = _assets.manifest_config()
	var reg_paths: Array = cfg.get("font_cache_paths", [])
	var bold_paths: Array = cfg.get("font_bold_cache_paths", [])

	var reg_file: Font = null if force_system_fallback else _try_load_font_file(reg_paths)
	var bold_file: Font = null if force_system_fallback else _try_load_font_file(bold_paths)

	var sys_reg := SystemFont.new()
	sys_reg.font_names = SYSTEM_MING_FALLBACKS
	sys_reg.font_weight = 400

	var sys_bold := SystemFont.new()
	sys_bold.font_names = SYSTEM_MING_FALLBACKS
	sys_bold.font_weight = 700

	if reg_file != null:
		_body_font = reg_file
		_bold_font = bold_file if bold_file != null else reg_file
		_font_source = "cached_noto_serif"
	else:
		_body_font = sys_reg
		_bold_font = sys_bold
		_font_source = "system_fallback"

	_numeric_font = FontVariation.new()
	_numeric_font.base_font = _body_font
	_numeric_font.opentype_features = {"tnum": 1}

	_bold_numeric_font = FontVariation.new()
	_bold_numeric_font.base_font = _bold_font
	_bold_numeric_font.opentype_features = {"tnum": 1}


func _try_load_font_file(paths: Array) -> Font:
	for pv in paths:
		var rp: String = String(pv)
		if ResourceLoader.exists(rp):
			var loaded: Resource = ResourceLoader.load(rp)
			if loaded is Font:
				return loaded as Font
		var abs_path: String = ProjectSettings.globalize_path(rp)
		if FileAccess.file_exists(abs_path):
			var ff := FontFile.new()
			var err: int = ff.load_dynamic_font(abs_path)
			if err == OK:
				return ff
	return null


func _build_theme() -> void:
	var th := Theme.new()
	th.default_font = _body_font
	th.default_font_size = FONT_SIZE_BASE

	var ink: Color = _assets.color_of("charcoal_ink")
	var sub_ink: Color = _assets.color_of("secondary_ink")
	th.set_color("font_color", "Label", ink)
	th.set_color("font_shadow_color", "Label", Color(1.0, 0.98, 0.94, 0.45))
	th.set_font("font", "Label", _body_font)
	th.set_font_size("font_size", "Label", FONT_SIZE_BASE)

	th.set_stylebox("panel", "PanelContainer", _assets.build_configured_stylebox("UI_Panel_Drawer_Main", [20, 16]))
	th.set_stylebox("normal", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [14, 6]))
	th.set_stylebox("hover", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [14, 6], Color(1.12, 1.08, 1.04)))
	th.set_stylebox("pressed", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [14, 6], Color(0.84, 0.80, 0.78)))
	th.set_stylebox("disabled", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [14, 6], Color(0.62, 0.60, 0.58, 0.72)))
	th.set_color("font_color", "Button", Color(0.96, 0.92, 0.84))
	th.set_color("font_disabled_color", "Button", _assets.color_of("disabled_fg"))
	th.set_color("font_color", "RichTextLabel", sub_ink)

	_theme = th
