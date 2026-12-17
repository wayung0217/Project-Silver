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


func style_primary_button(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(1.0, 1.0, 1.0, 1.0), variant))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(1.09, 1.06, 1.01, 1.0), variant))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.86, 0.84, 0.80, 1.0), variant))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.68, 0.65, 0.62, 0.85), variant))
	var ivory: Color = _assets.color_of("hud_text_ivory")
	btn.add_theme_color_override("font_color", ivory)
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.99, 0.94))
	btn.add_theme_color_override("font_pressed_color", Color(0.92, 0.87, 0.78))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_primary_button(btn: Button, content_override: Variant = null) -> void:
	style_primary_button(btn, content_override, "compact")


func style_secondary_button(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.0, 1.0, 1.0, 1.0), variant))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.12, 1.08, 1.04, 1.0), variant))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.82, 0.80, 0.78, 1.0), variant))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.62, 0.60, 0.58, 0.72), variant))
	var ivory: Color = _assets.color_of("hud_text_ivory")
	btn.add_theme_color_override("font_color", ivory)
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.97, 0.90))
	btn.add_theme_color_override("font_pressed_color", Color(0.88, 0.83, 0.75))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_secondary_button(btn: Button, content_override: Variant = null) -> void:
	style_secondary_button(btn, content_override, "compact")


func style_danger_button(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.22, 0.54, 0.46, 1.0), variant))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.30, 0.62, 0.52, 1.0), variant))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.95, 0.42, 0.36, 1.0), variant))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.62, 0.60, 0.58, 0.72), variant))
	var ivory: Color = _assets.color_of("hud_text_ivory")
	btn.add_theme_color_override("font_color", ivory)
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.98, 0.95))
	btn.add_theme_color_override("font_pressed_color", Color(0.92, 0.86, 0.82))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_danger_button(btn: Button, content_override: Variant = null) -> void:
	style_danger_button(btn, content_override, "compact")


func style_active_subtab(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	btn.add_theme_stylebox_override("normal", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.86, 0.84, 0.80, 1.0), variant))
	btn.add_theme_stylebox_override("hover", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.92, 0.90, 0.86, 1.0), variant))
	btn.add_theme_stylebox_override("pressed", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.80, 0.78, 0.74, 1.0), variant))
	btn.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory"))
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.99, 0.94))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_active_subtab(btn: Button, content_override: Variant = null) -> void:
	style_active_subtab(btn, content_override, "compact")


func style_inactive_subtab(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	style_secondary_button(btn, content_override, variant)


func style_compact_inactive_subtab(btn: Button, content_override: Variant = null) -> void:
	style_secondary_button(btn, content_override, "compact")


func style_parchment_panel(panel: PanelContainer, content_override: Variant = null) -> void:
	panel.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_Panel_Drawer_Main", content_override))


func style_topbar_panel(panel: PanelContainer, content_override: Variant = null) -> void:
	panel.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_HUD_TopBar_Base", content_override))


func style_ebony_plaque_banner(panel: PanelContainer, pad_h: int = 22, pad_v: int = 10) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("toast_bg")
	sb.border_color = _assets.color_of("toast_border")
	sb.border_width_left = 2
	sb.border_width_top = 2
	sb.border_width_right = 2
	sb.border_width_bottom = 2
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.shadow_color = Color(0.0, 0.0, 0.0, 0.42)
	sb.shadow_size = 6
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	panel.add_theme_stylebox_override("panel", sb)


func style_framed_parchment_box(panel: PanelContainer, pad_h: int = 12, pad_v: int = 10) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("ebony_wood")
	sb.border_width_left = 3
	sb.border_width_top = 3
	sb.border_width_right = 3
	sb.border_width_bottom = 3
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.shadow_color = Color(0.0, 0.0, 0.0, 0.28)
	sb.shadow_size = 4
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	panel.add_theme_stylebox_override("panel", sb)


func make_parchment_inner_style(pad_h: int = 10, pad_v: int = 8, highlight: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_highlight_wash") if highlight else _assets.color_of("parchment_card_wash")
	sb.border_color = _assets.color_of("bronze_gold") if highlight else _assets.color_of("parchment_divider")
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


func make_ledger_section_style(pad_h: int = 2, pad_v: int = 6) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	sb.border_color = _assets.color_of("parchment_divider")
	sb.border_width_left = 0
	sb.border_width_right = 0
	sb.border_width_top = 1
	sb.border_width_bottom = 0
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func make_zebra_row_style(row_idx: int, highlight: bool = false, pad_h: int = 8, pad_v: int = 5) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if highlight:
		sb.bg_color = _assets.color_of("parchment_highlight_wash")
		sb.border_color = _assets.color_of("bronze_gold")
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif (row_idx % 2) == 1:
		sb.bg_color = _assets.color_of("parchment_wash_tint")
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		var div_c: Color = _assets.color_of("parchment_divider")
		sb.border_color = Color(div_c.r, div_c.g, div_c.b, 0.30)
		sb.border_width_bottom = 1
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


func _configure_font_rendering(f: Font) -> void:
	if f is FontFile:
		var ff := f as FontFile
		ff.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
		ff.hinting = TextServer.HINTING_LIGHT
		ff.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
		ff.oversampling = 0.0
	elif f is SystemFont:
		var sf := f as SystemFont
		sf.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
		sf.hinting = TextServer.HINTING_LIGHT
		sf.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
		sf.oversampling = 0.0


func _init_fonts(force_system_fallback: bool = false) -> void:
	var cfg: Dictionary = _assets.manifest_config()
	var reg_paths: Array = cfg.get("font_cache_paths", [])
	var bold_paths: Array = cfg.get("font_bold_cache_paths", [])

	var reg_file: Font = null if force_system_fallback else _try_load_font_file(reg_paths)
	var bold_file: Font = null if force_system_fallback else _try_load_font_file(bold_paths)

	var sys_reg := SystemFont.new()
	sys_reg.font_names = SYSTEM_MING_FALLBACKS
	sys_reg.font_weight = 400
	_configure_font_rendering(sys_reg)

	var sys_bold := SystemFont.new()
	sys_bold.font_names = SYSTEM_MING_FALLBACKS
	sys_bold.font_weight = 700
	_configure_font_rendering(sys_bold)

	if reg_file != null:
		_body_font = reg_file
		_bold_font = bold_file if bold_file != null else reg_file
		_configure_font_rendering(_body_font)
		_configure_font_rendering(_bold_font)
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
				_configure_font_rendering(loaded as Font)
				return loaded as Font
		var abs_path: String = ProjectSettings.globalize_path(rp)
		if FileAccess.file_exists(abs_path):
			var ff := FontFile.new()
			var err: int = ff.load_dynamic_font(abs_path)
			if err == OK:
				_configure_font_rendering(ff)
				return ff
	return null


func _build_theme() -> void:
	var th := Theme.new()
	th.default_font = _body_font
	th.default_font_size = FONT_SIZE_BASE

	var ink: Color = _assets.color_of("charcoal_ink")
	var sub_ink: Color = _assets.color_of("secondary_ink")
	th.set_color("font_color", "Label", ink)
	th.set_color("font_shadow_color", "Label", Color(0.0, 0.0, 0.0, 0.0))
	th.set_constant("shadow_offset_x", "Label", 0)
	th.set_constant("shadow_offset_y", "Label", 0)
	th.set_constant("shadow_outline_size", "Label", 0)
	th.set_constant("outline_size", "Label", 0)
	th.set_font("font", "Label", _body_font)
	th.set_font_size("font_size", "Label", FONT_SIZE_BASE)

	th.set_stylebox("panel", "PanelContainer", _assets.build_configured_stylebox("UI_Panel_Drawer_Main"))
	th.set_stylebox("normal", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(1.0, 1.0, 1.0, 1.0), "regular"))
	th.set_stylebox("hover", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(1.12, 1.08, 1.04, 1.0), "regular"))
	th.set_stylebox("pressed", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(0.84, 0.80, 0.78, 1.0), "regular"))
	th.set_stylebox("disabled", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(0.62, 0.60, 0.58, 0.72), "regular"))
	th.set_color("font_color", "Button", _assets.color_of("hud_text_ivory"))
	th.set_color("font_disabled_color", "Button", _assets.color_of("disabled_fg"))
	th.set_constant("outline_size", "Button", 0)
	th.set_color("font_color", "RichTextLabel", sub_ink)

	_theme = th

