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


func font_display_name() -> String:
	if _assets != null:
		return _assets.font_display_name(_font_source)
	return "系統明體回退"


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


func _apply_pressed_sink(sb: StyleBoxTexture) -> StyleBoxTexture:
	var copy_sb := sb.duplicate() as StyleBoxTexture
	copy_sb.content_margin_top = sb.content_margin_top + 1.0
	copy_sb.content_margin_bottom = maxf(1.0, sb.content_margin_bottom - 1.0)
	return copy_sb


func style_primary_button(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	var norm_sb: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(1.22, 1.18, 1.11, 1.0), variant)
	var hov_sb: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(1.30, 1.26, 1.18, 1.0), variant)
	var prs_base: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(1.08, 1.04, 0.97, 1.0), variant)
	btn.add_theme_stylebox_override("normal", norm_sb)
	btn.add_theme_stylebox_override("hover", hov_sb)
	btn.add_theme_stylebox_override("pressed", _apply_pressed_sink(prs_base))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Primary_Bronze_Normal", content_override, Color(0.86, 0.82, 0.76, 0.92), variant))
	var dark_ink: Color = _assets.color_of("bronze_primary_ink", Color("#1C1613"))
	btn.add_theme_font_override("font", _bold_font)
	btn.add_theme_color_override("font_color", dark_ink)
	btn.add_theme_color_override("font_hover_color", Color("#14100C"))
	btn.add_theme_color_override("font_pressed_color", dark_ink)
	btn.add_theme_color_override("font_disabled_color", Color("#3B312A"))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_primary_button(btn: Button, content_override: Variant = null) -> void:
	style_primary_button(btn, content_override, "compact")


func style_secondary_button(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	var norm_sb: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.0, 1.0, 1.0, 1.0), variant)
	var hov_sb: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.14, 1.10, 1.05, 1.0), variant)
	var prs_base: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.80, 0.78, 0.75, 1.0), variant)
	btn.add_theme_stylebox_override("normal", norm_sb)
	btn.add_theme_stylebox_override("hover", hov_sb)
	btn.add_theme_stylebox_override("pressed", _apply_pressed_sink(prs_base))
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
	var norm_sb: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.04, 0.60, 0.52, 1.0), variant)
	var hov_sb: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(1.12, 0.66, 0.58, 1.0), variant)
	var prs_base: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.88, 0.48, 0.42, 1.0), variant)
	btn.add_theme_stylebox_override("normal", norm_sb)
	btn.add_theme_stylebox_override("hover", hov_sb)
	btn.add_theme_stylebox_override("pressed", _apply_pressed_sink(prs_base))
	btn.add_theme_stylebox_override("disabled", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", content_override, Color(0.62, 0.60, 0.58, 0.72), variant))
	var ivory: Color = _assets.color_of("hud_text_ivory")
	btn.add_theme_color_override("font_color", ivory)
	btn.add_theme_color_override("font_hover_color", Color(0.99, 0.96, 0.91))
	btn.add_theme_color_override("font_pressed_color", Color(0.92, 0.86, 0.80))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_danger_button(btn: Button, content_override: Variant = null) -> void:
	style_danger_button(btn, content_override, "compact")


func _resolve_pad_pair(content_override: Variant, def_h: int, def_v: int) -> Vector2i:
	if content_override is Array:
		var arr: Array = content_override
		if arr.size() >= 2:
			return Vector2i(int(arr[0]), int(arr[1]))
	return Vector2i(def_h, def_v)


func _make_brass_tab_box(pad_h: int, pad_v: int, tint: Color, pressed_sink: bool = false) -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _assets.get_raised_brass_tab_texture()
	sb.draw_center = true
	sb.texture_margin_left = 4.0
	sb.texture_margin_right = 4.0
	sb.texture_margin_top = 4.0
	sb.texture_margin_bottom = 4.0
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v + (1 if pressed_sink else 0))
	sb.content_margin_bottom = float(maxi(1, pad_v - (1 if pressed_sink else 0)))
	sb.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	sb.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	sb.modulate_color = tint
	return sb


func _make_recessed_tab_box(bg_c: Color, border_c: Color, pad_h: int, pad_v: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg_c
	sb.border_color = border_c
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 2
	sb.corner_radius_top_right = 2
	sb.corner_radius_bottom_left = 2
	sb.corner_radius_bottom_right = 2
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func style_active_subtab(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	var def_h: int = 8 if variant == "compact" else 12
	var def_v: int = 2 if variant == "compact" else 5
	var pad: Vector2i = _resolve_pad_pair(content_override, def_h, def_v)
	btn.add_theme_stylebox_override("normal", _make_brass_tab_box(pad.x, pad.y, Color(1.0, 1.0, 1.0, 1.0), false))
	btn.add_theme_stylebox_override("hover", _make_brass_tab_box(pad.x, pad.y, Color(1.07, 1.05, 1.01, 1.0), false))
	btn.add_theme_stylebox_override("pressed", _make_brass_tab_box(pad.x, pad.y, Color(0.92, 0.90, 0.86, 1.0), true))
	btn.add_theme_stylebox_override("disabled", _make_recessed_tab_box(_assets.color_of("disabled_bg"), _assets.color_of("ebony_dark"), pad.x, pad.y))
	var act_ink: Color = _assets.color_of("tab_active_ink")
	btn.add_theme_color_override("font_color", act_ink)
	btn.add_theme_color_override("font_hover_color", act_ink)
	btn.add_theme_color_override("font_pressed_color", act_ink)
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_active_subtab(btn: Button, content_override: Variant = null) -> void:
	style_active_subtab(btn, content_override, "compact")


func style_inactive_subtab(btn: Button, content_override: Variant = null, variant: String = "regular") -> void:
	var def_h: int = 8 if variant == "compact" else 12
	var def_v: int = 2 if variant == "compact" else 5
	var pad: Vector2i = _resolve_pad_pair(content_override, def_h, def_v)
	var bg_in: Color = _assets.color_of("tab_inactive_bg")
	var bg_hov: Color = _assets.color_of("tab_inactive_hover")
	var bg_prs: Color = _assets.color_of("ebony_header_bg")
	var bd_in: Color = Color(0.29, 0.23, 0.19, 1.0)
	btn.add_theme_stylebox_override("normal", _make_recessed_tab_box(bg_in, bd_in, pad.x, pad.y))
	btn.add_theme_stylebox_override("hover", _make_recessed_tab_box(bg_hov, _assets.color_of("tab_well_lip"), pad.x, pad.y))
	btn.add_theme_stylebox_override("pressed", _make_recessed_tab_box(bg_prs, _assets.color_of("tab_well_shadow"), pad.x, pad.y))
	btn.add_theme_stylebox_override("disabled", _make_recessed_tab_box(Color(0.18, 0.15, 0.13, 0.80), _assets.color_of("tab_well_shadow"), pad.x, pad.y))
	btn.add_theme_color_override("font_color", _assets.color_of("tab_inactive_fg"))
	btn.add_theme_color_override("font_hover_color", _assets.color_of("hud_text_ivory"))
	btn.add_theme_color_override("font_pressed_color", _assets.color_of("ebony_header_text"))
	btn.add_theme_color_override("font_disabled_color", _assets.color_of("disabled_fg"))
	btn.add_theme_constant_override("outline_size", 0)


func style_compact_inactive_subtab(btn: Button, content_override: Variant = null) -> void:
	style_inactive_subtab(btn, content_override, "compact")


func style_parchment_panel(panel: PanelContainer, content_override: Variant = null) -> void:
	panel.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_Panel_Drawer_Main", content_override))


func style_topbar_panel(panel: PanelContainer, content_override: Variant = null) -> void:
	panel.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_HUD_TopBar_Base", content_override))


func style_ebony_plaque_banner(panel: PanelContainer, pad_h: int = 22, pad_v: int = 10) -> void:
	var sb: StyleBoxTexture = _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", [pad_h, pad_v], Color(1.0, 1.0, 1.0, 1.0), "full")
	panel.add_theme_stylebox_override("panel", sb)


func style_framed_parchment_box(panel: PanelContainer, pad_h: int = 12, pad_v: int = 10) -> void:
	panel.add_theme_stylebox_override("panel", make_recessed_card_stylebox(pad_h, pad_v))


func attach_parchment_surface(panel: PanelContainer, bleed_px: float = 5.0) -> void:
	if panel == null or _assets == null:
		return
	var existing: Node = panel.find_child("ParchmentSurfaceOverlay", false, false)
	if existing != null:
		return
	var overlay := ParchmentSurfaceOverlay.new()
	overlay.name = "ParchmentSurfaceOverlay"
	overlay.configure(_assets.get_parchment_fiber_texture(), bleed_px)
	panel.add_child(overlay)
	panel.move_child(overlay, 0)


func attach_drop_shadow(
		target: Control,
		shadow_offset: Vector2 = Vector2(6.0, 8.0),
		shadow_size: int = 16,
		shadow_color: Color = Color(0.071, 0.055, 0.043, 0.50),
		corner_r: int = 6) -> Panel:
	if target == null or target.get_parent() == null:
		return null
	var parent: Node = target.get_parent()
	var sh := Panel.new()
	sh.name = "%sDropShadow" % target.name
	sh.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sh.anchor_left = target.anchor_left
	sh.anchor_top = target.anchor_top
	sh.anchor_right = target.anchor_right
	sh.anchor_bottom = target.anchor_bottom
	sh.offset_left = target.offset_left + 1.0
	sh.offset_top = target.offset_top + 1.0
	sh.offset_right = target.offset_right - 1.0
	sh.offset_bottom = target.offset_bottom - 1.0
	sh.visible = target.visible

	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.06, 0.05, 0.90)
	sb.corner_radius_top_left = corner_r
	sb.corner_radius_top_right = corner_r
	sb.corner_radius_bottom_left = corner_r
	sb.corner_radius_bottom_right = corner_r
	sb.shadow_color = shadow_color
	sb.shadow_size = shadow_size
	sb.shadow_offset = shadow_offset
	sh.add_theme_stylebox_override("panel", sb)

	parent.add_child(sh)
	parent.move_child(sh, target.get_index())

	target.visibility_changed.connect(func() -> void:
		if is_instance_valid(sh) and is_instance_valid(target):
			sh.visible = target.visible)
	target.item_rect_changed.connect(func() -> void:
		if is_instance_valid(sh) and is_instance_valid(target):
			if target.size.x > 4.0 and target.size.y > 4.0:
				sh.position = target.position + Vector2(1.0, 1.0)
				sh.size = Vector2(maxf(2.0, target.size.x - 2.0), maxf(2.0, target.size.y - 2.0)))
	return sh


func create_tab_well(parent: Node, pad_h: int = 4, pad_v: int = 3, sep: int = 4) -> HBoxContainer:
	var well := RecessedTabWell.new()
	well.name = "RecessedTabWell"
	well.configure(_assets, pad_h, pad_v)
	parent.add_child(well)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", sep)
	well.add_child(hb)
	return hb


func wrap_scroll_content(scroll: ScrollContainer, content: Control, gutter_px: int = 14) -> MarginContainer:
	var mc := MarginContainer.new()
	mc.name = "ScrollGutterWrap"
	mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mc.add_theme_constant_override("margin_left", 0)
	mc.add_theme_constant_override("margin_top", 0)
	mc.add_theme_constant_override("margin_right", gutter_px)
	mc.add_theme_constant_override("margin_bottom", 0)
	scroll.add_child(mc)
	mc.add_child(content)
	return mc


func create_ebony_header_plaque(parent: Node, pad_h: int = 14, pad_v: int = 8) -> HBoxContainer:
	var plaque := PanelContainer.new()
	plaque.name = "EbonyHeaderPlaque"
	plaque.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("ebony_header_bg")
	sb.border_color = Color(0.09, 0.07, 0.06, 1.0)
	sb.border_width_left = 1
	sb.border_width_right = 1
	sb.content_margin_left = 0.0
	sb.content_margin_right = 0.0
	sb.content_margin_top = 0.0
	sb.content_margin_bottom = 0.0
	plaque.add_theme_stylebox_override("panel", sb)
	parent.add_child(plaque)

	var outer_vb := VBoxContainer.new()
	outer_vb.add_theme_constant_override("separation", 0)
	plaque.add_child(outer_vb)

	var top_hi := ColorRect.new()
	top_hi.custom_minimum_size = Vector2(0.0, 1.0)
	top_hi.color = _assets.color_of("ebony_header_top_hi")
	outer_vb.add_child(top_hi)

	var pad_box := MarginContainer.new()
	pad_box.add_theme_constant_override("margin_left", pad_h)
	pad_box.add_theme_constant_override("margin_right", pad_h)
	pad_box.add_theme_constant_override("margin_top", pad_v)
	pad_box.add_theme_constant_override("margin_bottom", pad_v)
	outer_vb.add_child(pad_box)

	var inner_hb := HBoxContainer.new()
	inner_hb.name = "HeaderPlaqueRow"
	inner_hb.add_theme_constant_override("separation", 10)
	pad_box.add_child(inner_hb)

	var bot_trim := ColorRect.new()
	bot_trim.custom_minimum_size = Vector2(0.0, 2.0)
	bot_trim.color = _assets.color_of("ebony_header_bot_bronze")
	outer_vb.add_child(bot_trim)
	return inner_hb


func make_seal_stamp(glyph: String, tone: String = "vermilion", size_px: int = 20) -> PanelContainer:
	var bg_key: String = "seal_vermilion_bg"
	var bd_key: String = "seal_vermilion_border"
	var fg_key: String = "seal_vermilion_fg"
	if tone == "bronze":
		bg_key = "seal_bronze_bg"
		bd_key = "seal_bronze_border"
		fg_key = "seal_bronze_fg"
	elif tone == "jade":
		bg_key = "seal_jade_bg"
		bd_key = "seal_jade_border"
		fg_key = "seal_vermilion_fg"
	elif tone == "ebony":
		bg_key = "seal_ebony_bg"
		bd_key = "seal_bronze_border"
		fg_key = "ebony_header_text"

	var seal := PanelContainer.new()
	seal.custom_minimum_size = Vector2(float(size_px), float(size_px))
	seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of(bg_key)
	sb.border_color = _assets.color_of(bd_key)
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 2
	sb.corner_radius_top_right = 2
	sb.corner_radius_bottom_left = 2
	sb.corner_radius_bottom_right = 2
	sb.content_margin_left = 1.0
	sb.content_margin_right = 1.0
	sb.content_margin_top = 0.0
	sb.content_margin_bottom = 1.0
	seal.add_theme_stylebox_override("panel", sb)

	var lbl := Label.new()
	lbl.text = glyph
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.add_theme_font_override("font", _bold_font)
	lbl.add_theme_font_size_override("font_size", clampi(size_px - 7, 10, 14))
	lbl.add_theme_color_override("font_color", _assets.color_of(fg_key))
	seal.add_child(lbl)
	return seal


func create_ledger_section_header(
		parent: Node,
		title_txt: String,
		accent_color_key: String = "vermilion_red",
		seal_glyph: String = "",
		trailing_ctrl: Control = null) -> VBoxContainer:
	var wrap := VBoxContainer.new()
	wrap.add_theme_constant_override("separation", 3)
	parent.add_child(wrap)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	wrap.add_child(hb)

	var bar := ColorRect.new()
	bar.custom_minimum_size = Vector2(3.0, 16.0)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.color = _assets.color_of(accent_color_key)
	hb.add_child(bar)

	if not seal_glyph.is_empty():
		var seal_tone: String = "vermilion" if accent_color_key == "vermilion_red" else "bronze"
		hb.add_child(make_seal_stamp(seal_glyph, seal_tone, 18))

	var lbl := Label.new()
	lbl.text = title_txt
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.add_theme_font_override("font", _bold_font)
	lbl.add_theme_font_size_override("font_size", 14)
	lbl.add_theme_color_override("font_color", _assets.color_of("ledger_section_ink"))
	hb.add_child(lbl)

	if trailing_ctrl != null:
		hb.add_child(trailing_ctrl)

	var rule := ColorRect.new()
	rule.custom_minimum_size = Vector2(0.0, 1.0)
	rule.color = _assets.color_of("ledger_rule")
	wrap.add_child(rule)
	return wrap


func make_ledger_row_style(row_idx: int, highlight: bool = false, pad_h: int = 6, pad_v: int = 4) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	if highlight:
		sb.bg_color = _assets.color_of("parchment_highlight_wash")
		sb.border_color = _assets.color_of("bronze_gold")
		sb.border_width_top = 1
		sb.border_width_bottom = 1
	elif (row_idx % 2) == 1:
		sb.bg_color = _assets.color_of("parchment_wash_tint")
		sb.border_color = _assets.color_of("ledger_hairline")
		sb.border_width_bottom = 1
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = _assets.color_of("ledger_hairline")
		sb.border_width_bottom = 1
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func make_ledger_column_style(pad_h: int = 8, pad_v: int = 4, with_left_rule: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	if with_left_rule:
		var r_c: Color = _assets.color_of("ledger_rule")
		sb.border_color = Color(r_c.r, r_c.g, r_c.b, 0.48)
		sb.border_width_left = 1
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func make_dark_header_badge_style(pad_h: int = 10, pad_v: int = 5) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.20, 0.157, 0.125, 1.0)
	sb.border_color = _assets.color_of("ebony_header_bot_bronze")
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


func make_parchment_inner_style(pad_h: int = 10, pad_v: int = 8, highlight: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_highlight_wash") if highlight else Color(0.0, 0.0, 0.0, 0.0)
	sb.border_color = _assets.color_of("bronze_gold") if highlight else _assets.color_of("ledger_rule")
	sb.border_width_left = 3 if highlight else 0
	sb.border_width_top = 1
	sb.border_width_right = 0
	sb.border_width_bottom = 1
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func make_ledger_section_style(pad_h: int = 2, pad_v: int = 6) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	sb.border_color = _assets.color_of("ledger_rule")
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
		sb.border_color = _assets.color_of("ledger_hairline")
		sb.border_width_bottom = 1
	else:
		sb.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		sb.border_color = _assets.color_of("ledger_hairline")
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

	var reg_loaded: Array = [null, ""] if force_system_fallback else _try_load_font_file_with_path(reg_paths)
	var bold_loaded: Array = [null, ""] if force_system_fallback else _try_load_font_file_with_path(bold_paths)
	var reg_file: Font = reg_loaded[0] as Font
	var reg_path: String = String(reg_loaded[1])
	var bold_file: Font = bold_loaded[0] as Font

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
		_font_source = _assets.font_source_from_path(reg_path)
	else:
		_body_font = sys_reg
		_bold_font = sys_bold
		_font_source = "system_fallback"
	_assets.set_font_source(_font_source)

	_numeric_font = FontVariation.new()
	_numeric_font.base_font = _body_font
	_numeric_font.opentype_features = {"tnum": 1}

	_bold_numeric_font = FontVariation.new()
	_bold_numeric_font.base_font = _bold_font
	_bold_numeric_font.opentype_features = {"tnum": 1}


func _try_load_font_file(paths: Array) -> Font:
	return _try_load_font_file_with_path(paths)[0] as Font


func _try_load_font_file_with_path(paths: Array) -> Array:
	for pv in paths:
		var rp: String = String(pv)
		if ResourceLoader.exists(rp):
			var loaded: Resource = ResourceLoader.load(rp)
			if loaded is Font:
				_configure_font_rendering(loaded as Font)
				return [loaded as Font, rp]
		var abs_path: String = ProjectSettings.globalize_path(rp)
		if FileAccess.file_exists(abs_path):
			var ff := FontFile.new()
			var err: int = ff.load_dynamic_font(abs_path)
			if err == OK:
				_configure_font_rendering(ff)
				return [ff, rp]
	return [null, ""]


func make_popup_panel_stylebox(pad_h: int = 8, pad_v: int = 6) -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _assets.get_parchment_popup_texture()
	sb.draw_center = true
	sb.texture_margin_left = 8.0
	sb.texture_margin_right = 8.0
	sb.texture_margin_top = 8.0
	sb.texture_margin_bottom = 8.0
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func make_popup_hover_stylebox() -> StyleBoxTexture:
	return _assets.build_configured_stylebox("UI_Tab_Active_Bronze", [12, 12, 5, 5], Color(0.92, 0.90, 0.86, 0.96))


func make_tooltip_panel_stylebox() -> StyleBoxTexture:
	return make_popup_panel_stylebox(10, 8)


func make_recessed_card_stylebox(pad_h: int = 12, pad_v: int = 10, tint: Color = Color(1.0, 1.0, 1.0, 1.0)) -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _assets.get_recessed_parchment_slot_texture()
	sb.draw_center = true
	sb.modulate_color = tint
	sb.texture_margin_left = 6.0
	sb.texture_margin_right = 6.0
	sb.texture_margin_top = 6.0
	sb.texture_margin_bottom = 6.0
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb


func make_line_edit_stylebox() -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _assets.get_recessed_parchment_slot_texture()
	sb.draw_center = true
	sb.texture_margin_left = 6.0
	sb.texture_margin_right = 6.0
	sb.texture_margin_top = 6.0
	sb.texture_margin_bottom = 6.0
	sb.content_margin_left = 10.0
	sb.content_margin_right = 10.0
	sb.content_margin_top = 6.0
	sb.content_margin_bottom = 6.0
	return sb


func _build_scrollbar_sb(vertical: bool, is_grabber: bool, state: String = "normal") -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _assets.get_scrollbar_grabber_texture(vertical, state) if is_grabber else _assets.get_scrollbar_track_texture(vertical)
	sb.draw_center = true
	sb.texture_margin_left = 2.0
	sb.texture_margin_right = 2.0
	sb.texture_margin_top = 2.0
	sb.texture_margin_bottom = 2.0
	sb.content_margin_left = 4.0 if vertical else 2.0
	sb.content_margin_right = 4.0 if vertical else 2.0
	sb.content_margin_top = 2.0 if vertical else 4.0
	sb.content_margin_bottom = 2.0 if vertical else 4.0
	return sb


func _build_theme() -> void:
	var th := Theme.new()
	th.default_font = _body_font
	th.default_font_size = FONT_SIZE_BASE

	var ink: Color = _assets.color_of("charcoal_ink", Color("#1E1815"))
	var body_ink := Color("#2B2623")
	var sub_ink: Color = _assets.color_of("secondary_ink", Color("#5C4938"))
	var paper_fg: Color = _assets.color_of("paper_tooltip_bg", Color("#F7F2E7"))
	var ivory: Color = _assets.color_of("hud_text_ivory", Color("#FFF8EB"))
	var ph_ink: Color = _assets.color_of("placeholder_ink", Color("#6E5C4B"))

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
	th.set_stylebox("hover", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(1.12, 1.10, 1.05, 1.0), "regular"))
	th.set_stylebox("pressed", "Button", _apply_pressed_sink(_assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(0.85, 0.83, 0.80, 1.0), "regular")))
	th.set_stylebox("disabled", "Button", _assets.build_configured_stylebox("UI_Btn_Secondary_Wood_Normal", null, Color(0.76, 0.74, 0.70, 0.42), "regular"))
	th.set_color("font_color", "Button", ivory)
	th.set_color("font_disabled_color", "Button", _assets.color_of("disabled_fg"))
	th.set_constant("outline_size", "Button", 0)
	th.set_color("font_color", "RichTextLabel", sub_ink)

	# OptionButton：內凹深胡桃木槽 + 青銅下拉箭頭
	var opt_norm: StyleBoxTexture = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [14, 28, 6, 6], Color(1.0, 1.0, 1.0, 1.0))
	var opt_hov: StyleBoxTexture = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [14, 28, 6, 6], Color(1.12, 1.10, 1.05, 1.0))
	var opt_prs: StyleBoxTexture = _apply_pressed_sink(_assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [14, 28, 6, 6], Color(0.85, 0.83, 0.80, 1.0)))
	var opt_dis: StyleBoxTexture = _assets.build_configured_stylebox("UI_Tab_Inactive_WoodWell", [14, 28, 6, 6], Color(0.76, 0.74, 0.70, 0.35))
	th.set_stylebox("normal", "OptionButton", opt_norm)
	th.set_stylebox("hover", "OptionButton", opt_hov)
	th.set_stylebox("pressed", "OptionButton", opt_prs)
	th.set_stylebox("disabled", "OptionButton", opt_dis)
	th.set_stylebox("focus", "OptionButton", StyleBoxEmpty.new())
	th.set_icon("arrow", "OptionButton", _assets.get_scaled_icon_texture("UI_Glyph_Dropdown_Arrow", 16))
	th.set_color("icon_normal_color", "OptionButton", Color(1.38, 1.32, 1.18, 1.0))
	th.set_color("icon_hover_color", "OptionButton", Color(1.50, 1.44, 1.28, 1.0))
	th.set_color("font_color", "OptionButton", paper_fg)
	th.set_color("font_hover_color", "OptionButton", ivory)
	th.set_color("font_pressed_color", "OptionButton", paper_fg)
	th.set_color("font_disabled_color", "OptionButton", _assets.color_of("disabled_fg"))
	th.set_font_size("font_size", "OptionButton", 15)
	th.set_constant("arrow_margin", "OptionButton", 10)

	# PopupMenu：溫潤舊竹紙底 + 青銅高光選中列 + 烏絲分隔線 + 硃砂毛筆勾記
	th.set_stylebox("panel", "PopupMenu", make_popup_panel_stylebox())
	th.set_stylebox("hover", "PopupMenu", make_popup_hover_stylebox())
	var pop_sep: StyleBoxTexture = _assets.build_configured_stylebox("UI_Divider_InkRule_Brush", [12, 12, 4, 4])
	th.set_stylebox("separator", "PopupMenu", pop_sep)
	th.set_icon("checked", "PopupMenu", _assets.get_checkbox_texture(true, false))
	th.set_icon("radio_checked", "PopupMenu", _assets.get_checkbox_texture(true, false))
	th.set_icon("unchecked", "PopupMenu", _assets.get_checkbox_texture(false, false))
	th.set_icon("radio_unchecked", "PopupMenu", _assets.get_checkbox_texture(false, false))
	th.set_icon("checked_disabled", "PopupMenu", _assets.get_checkbox_texture(true, true))
	th.set_icon("radio_checked_disabled", "PopupMenu", _assets.get_checkbox_texture(true, true))
	th.set_icon("unchecked_disabled", "PopupMenu", _assets.get_checkbox_texture(false, true))
	th.set_icon("radio_unchecked_disabled", "PopupMenu", _assets.get_checkbox_texture(false, true))
	th.set_color("font_color", "PopupMenu", body_ink)
	th.set_color("font_hover_color", "PopupMenu", ivory)
	th.set_color("font_disabled_color", "PopupMenu", ph_ink)
	th.set_font_size("font_size", "PopupMenu", 15)
	th.set_constant("v_separation", "PopupMenu", 6)
	th.set_constant("h_separation", "PopupMenu", 8)

	# CheckBox：深木小方槽 + 硃砂毛筆勾記
	var empty_cb := StyleBoxEmpty.new()
	empty_cb.content_margin_left = 4.0
	empty_cb.content_margin_right = 4.0
	empty_cb.content_margin_top = 4.0
	empty_cb.content_margin_bottom = 4.0
	th.set_stylebox("normal", "CheckBox", empty_cb)
	th.set_stylebox("hover", "CheckBox", empty_cb)
	th.set_stylebox("pressed", "CheckBox", empty_cb)
	th.set_stylebox("hover_pressed", "CheckBox", empty_cb)
	th.set_stylebox("disabled", "CheckBox", empty_cb)
	th.set_stylebox("focus", "CheckBox", empty_cb)
	th.set_icon("checked", "CheckBox", _assets.get_checkbox_texture(true, false))
	th.set_icon("unchecked", "CheckBox", _assets.get_checkbox_texture(false, false))
	th.set_icon("checked_disabled", "CheckBox", _assets.get_checkbox_texture(true, true))
	th.set_icon("unchecked_disabled", "CheckBox", _assets.get_checkbox_texture(false, true))
	th.set_color("font_color", "CheckBox", body_ink)
	th.set_color("font_hover_color", "CheckBox", ink)
	th.set_color("font_pressed_color", "CheckBox", ink)
	th.set_color("font_hover_pressed_color", "CheckBox", ink)
	th.set_color("font_disabled_color", "CheckBox", ph_ink)
	th.set_font_size("font_size", "CheckBox", 15)
	th.set_constant("h_separation", "CheckBox", 8)

	# LineEdit：內凹宣紙帳冊輸入格
	var le_sb: StyleBoxTexture = make_line_edit_stylebox()
	th.set_stylebox("normal", "LineEdit", le_sb)
	th.set_stylebox("focus", "LineEdit", le_sb)
	th.set_stylebox("read_only", "LineEdit", le_sb)
	th.set_color("font_color", "LineEdit", body_ink)
	th.set_color("font_placeholder_color", "LineEdit", ph_ink)
	th.set_color("caret_color", "LineEdit", body_ink)
	th.set_color("selection_color", "LineEdit", Color(0.61, 0.48, 0.27, 0.35))
	th.set_font_size("font_size", "LineEdit", 15)

	# VScrollBar / HScrollBar：纖細深烏木滑軌 + 做舊青銅滑塊
	th.set_stylebox("scroll", "VScrollBar", _build_scrollbar_sb(true, false))
	th.set_stylebox("grabber", "VScrollBar", _build_scrollbar_sb(true, true, "normal"))
	th.set_stylebox("grabber_highlight", "VScrollBar", _build_scrollbar_sb(true, true, "hover"))
	th.set_stylebox("grabber_pressed", "VScrollBar", _build_scrollbar_sb(true, true, "pressed"))
	th.set_stylebox("scroll", "HScrollBar", _build_scrollbar_sb(false, false))
	th.set_stylebox("grabber", "HScrollBar", _build_scrollbar_sb(false, true, "normal"))
	th.set_stylebox("grabber_highlight", "HScrollBar", _build_scrollbar_sb(false, true, "hover"))
	th.set_stylebox("grabber_pressed", "HScrollBar", _build_scrollbar_sb(false, true, "pressed"))

	# TooltipPanel / TooltipLabel：古宣紙小箋
	th.set_stylebox("panel", "TooltipPanel", make_tooltip_panel_stylebox())
	th.set_color("font_color", "TooltipLabel", body_ink)
	th.set_font("font", "TooltipLabel", _body_font)
	th.set_font_size("font_size", "TooltipLabel", 14)

	# HSeparator：毛筆墨線
	var hsep_sb := StyleBoxTexture.new()
	hsep_sb.texture = _assets.get_prescaled_ui_texture("UI_Divider_InkRule_Brush", 317, 10)
	hsep_sb.texture_margin_left = 22.0
	hsep_sb.texture_margin_right = 22.0
	hsep_sb.content_margin_top = 5.0
	hsep_sb.content_margin_bottom = 5.0
	th.set_stylebox("separator", "HSeparator", hsep_sb)
	th.set_constant("separation", "HSeparator", 10)

	_theme = th


static func clamp_modal_rect_to_viewport(
		desired_rect: Rect2,
		viewport_size: Vector2,
		top_safe_y: float = 64.0,
		edge_margin: float = 12.0) -> Rect2:
	if viewport_size.x <= 0.0 or viewport_size.y <= 0.0:
		return desired_rect
	var min_x: float = edge_margin
	var max_x: float = maxf(min_x, viewport_size.x - edge_margin)
	var min_y: float = top_safe_y
	var max_y: float = maxf(min_y, viewport_size.y - edge_margin)
	if desired_rect.position.x >= min_x \
			and desired_rect.position.y >= min_y \
			and desired_rect.end.x <= max_x \
			and desired_rect.end.y <= max_y:
		return desired_rect
	var safe_w: float = maxf(0.0, max_x - min_x)
	var safe_h: float = maxf(0.0, max_y - min_y)
	var new_w: float = minf(desired_rect.size.x, safe_w)
	var new_h: float = minf(desired_rect.size.y, safe_h)
	var max_pos_x: float = maxf(min_x, max_x - new_w)
	var max_pos_y: float = maxf(min_y, max_y - new_h)
	var new_x: float = clampf(desired_rect.position.x, min_x, max_pos_x)
	var new_y: float = clampf(desired_rect.position.y, min_y, max_pos_y)
	return Rect2(Vector2(new_x, new_y), Vector2(new_w, new_h))


func apply_viewport_safe_clamp(
		modal: Control,
		desired_size: Vector2,
		top_safe_y: float = -1.0,
		edge_margin: float = 12.0) -> Rect2:
	if modal == null:
		return Rect2(Vector2.ZERO, desired_size)
	var eff_top_y: float = top_safe_y
	if eff_top_y < 0.0:
		eff_top_y = float(_assets.hud_topbar_height()) if _assets != null else 64.0
	var vp_size: Vector2 = Vector2(1920.0, 1080.0)
	if modal.is_inside_tree() and modal.get_viewport() != null:
		vp_size = modal.get_viewport_rect().size
	var desired_rect := Rect2(modal.position, desired_size)
	var clamped: Rect2 = clamp_modal_rect_to_viewport(desired_rect, vp_size, eff_top_y, edge_margin)
	if clamped != desired_rect:
		modal.position = clamped.position
		if modal.custom_minimum_size.x > clamped.size.x:
			modal.custom_minimum_size.x = clamped.size.x
		if modal.custom_minimum_size.y > clamped.size.y:
			modal.custom_minimum_size.y = clamped.size.y
		modal.size = clamped.size
	return clamped


static func sync_option_button_items(
		opt: OptionButton,
		entries: Array,
		selected_meta: String,
		empty_text: String = "") -> int:
	if opt == null:
		return -1
	var popup: PopupMenu = opt.get_popup()
	if popup != null and popup.visible:
		return opt.selected
	if entries.is_empty():
		var already_empty: bool = (opt.item_count == 1 and opt.disabled and opt.get_item_text(0) == empty_text)
		if not already_empty:
			opt.clear()
			if not empty_text.is_empty():
				opt.add_item(empty_text)
				opt.set_item_metadata(0, "")
		opt.disabled = true
		return opt.selected

	opt.disabled = false
	var same_keys: bool = (opt.item_count == entries.size())
	if same_keys:
		for i in range(entries.size()):
			var ed: Dictionary = entries[i] as Dictionary
			var cur_mv: Variant = opt.get_item_metadata(i)
			var cur_ms: String = "" if cur_mv == null else str(cur_mv)
			var tgt_ms: String = str(ed.get("meta", ""))
			if cur_ms != tgt_ms:
				same_keys = false
				break

	var sel_idx: int = 0
	var found_sel: bool = false
	if same_keys:
		for i in range(entries.size()):
			var ed: Dictionary = entries[i] as Dictionary
			var lbl: String = String(ed.get("label", ""))
			var meta_s: String = str(ed.get("meta", ""))
			var dis_v: bool = bool(ed.get("disabled", false))
			if opt.get_item_text(i) != lbl:
				opt.set_item_text(i, lbl)
			if opt.is_item_disabled(i) != dis_v:
				opt.set_item_disabled(i, dis_v)
			if not found_sel and meta_s == selected_meta:
				sel_idx = i
				found_sel = true
	else:
		opt.clear()
		for i in range(entries.size()):
			var ed: Dictionary = entries[i] as Dictionary
			var lbl: String = String(ed.get("label", ""))
			var meta_s: String = String(ed.get("meta", ""))
			var dis_v: bool = bool(ed.get("disabled", false))
			opt.add_item(lbl, i)
			opt.set_item_metadata(i, meta_s)
			opt.set_item_disabled(i, dis_v)
			if not found_sel and meta_s == selected_meta:
				sel_idx = i
				found_sel = true

	if opt.item_count > 0 and opt.selected != sel_idx:
		opt.select(sel_idx)
	return sel_idx


class ParchmentSurfaceOverlay extends Control:
	var _fiber_tex: Texture2D = null
	var _bleed: float = 5.0

	func configure(p_tex: Texture2D, p_bleed: float) -> void:
		_fiber_tex = p_tex
		_bleed = p_bleed
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		size_flags_vertical = Control.SIZE_EXPAND_FILL

	func _draw() -> void:
		if _fiber_tex == null or size.x <= 2.0 or size.y <= 2.0:
			return
		var r := Rect2(Vector2(-_bleed, -_bleed), Vector2(size.x + _bleed * 2.0, size.y + _bleed * 2.0))
		draw_texture_rect(_fiber_tex, r, true)
		var v_steps: Array = [
			[3.0, 0.13],
			[6.0, 0.08],
			[10.0, 0.04],
			[14.0, 0.02],
		]
		var inset_prev: float = 0.0
		for st_v in v_steps:
			var d: float = float((st_v as Array)[0])
			var a: float = float((st_v as Array)[1])
			var strip_w: float = d - inset_prev
			var c := Color(0.42, 0.31, 0.18, a)
			draw_rect(Rect2(r.position.x + inset_prev, r.position.y + inset_prev, r.size.x - inset_prev * 2.0, strip_w), c, true)
			draw_rect(Rect2(r.position.x + inset_prev, r.end.y - d, r.size.x - inset_prev * 2.0, strip_w), c, true)
			draw_rect(Rect2(r.position.x + inset_prev, r.position.y + d, strip_w, maxf(0.0, r.size.y - d * 2.0)), c, true)
			draw_rect(Rect2(r.end.x - d, r.position.y + d, strip_w, maxf(0.0, r.size.y - d * 2.0)), c, true)
			inset_prev = d


class RecessedTabWell extends PanelContainer:
	var _shadow_c := Color(0.071, 0.055, 0.043, 1.0)
	var _lip_c := Color(0.490, 0.388, 0.251, 1.0)

	func configure(p_assets: AssetProvider, pad_h: int, pad_v: int) -> void:
		_shadow_c = p_assets.color_of("tab_well_shadow")
		_lip_c = p_assets.color_of("tab_well_lip")
		var sb := StyleBoxFlat.new()
		sb.bg_color = p_assets.color_of("tab_well_bg")
		sb.corner_radius_top_left = 3
		sb.corner_radius_top_right = 3
		sb.corner_radius_bottom_left = 3
		sb.corner_radius_bottom_right = 3
		sb.content_margin_left = float(pad_h)
		sb.content_margin_right = float(pad_h)
		sb.content_margin_top = float(pad_v)
		sb.content_margin_bottom = float(pad_v)
		add_theme_stylebox_override("panel", sb)

	func _draw() -> void:
		if size.x <= 4.0 or size.y <= 4.0:
			return
		draw_rect(Rect2(0.0, 0.0, size.x, 2.0), _shadow_c, true)
		draw_rect(Rect2(0.0, 2.0, 2.0, size.y - 2.0), _shadow_c, true)
		draw_rect(Rect2(1.0, size.y - 1.0, size.x - 1.0, 1.0), _lip_c, true)
		draw_rect(Rect2(size.x - 1.0, 1.0, 1.0, size.y - 1.0), _lip_c, true)

