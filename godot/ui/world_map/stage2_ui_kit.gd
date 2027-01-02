extends RefCounted
## G9B Stage 2 Batch 3 共用小工具：彈窗外殼、圖示、不可操作鈕淡空槽慣例（皆繼承 ThemeBuilder，不裸寫樣式）。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")

## 不可操作按鈕透明度（百分比整數；契約 0.30～0.35）。
const DISABLED_ALPHA_PCT: int = 32
const PCT_DEN: int = 100
## 外殼內部垂直間距（組間 px）。
const SHELL_SEP_PX: int = 10
## 圖示預設邊長（px）。
const ICON_PX_DEFAULT: int = 22
## 墨色（與既有彈窗一致，非純黑）。
const INK_DARK: Color = Color("#1E1815")
const INK_SUB: Color = Color("#5C4938")
const INK_PROFIT: Color = Color("#2F5D3A")
const INK_LOSS: Color = Color("#8B2E22")
## 卡片底色微染（與其他彈窗一致）。
const CARD_TINT: Color = Color(0.95, 0.93, 0.89, 1.0)
const CARD_PAD_H: int = 12
const CARD_PAD_V: int = 8


## 建立「備齊遮罩＋羊皮外框＋印匾標題＋素宣紙內框」之標準彈窗外殼。
static func build_modal_shell(host: Control, assets: AssetProvider, tb: ThemeBuilder,
		cfg_prefix: String, node_prefix: String, title: String, subtitle: String) -> Dictionary:
	host.visible = false
	host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	host.mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.name = "%sBackdrop" % node_prefix
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = UIMotion.BACKDROP_COLOR
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	backdrop.add_to_group("ui_decorative")
	host.add_child(backdrop)

	var rcfg: Dictionary = assets.modal_rect_cfg_by_prefix(cfg_prefix)
	var top_h: int = assets.hud_topbar_height()
	var fx: float = float(int(rcfg["x"]))
	var fy: float = float(maxi(4, int(rcfg["y"]) - top_h))
	var fw: float = float(int(rcfg["w"]))
	var fh: float = float(int(rcfg["h"]))

	var frame := PanelContainer.new()
	frame.name = "%sFrame" % node_prefix
	frame.anchor_left = 0.0
	frame.anchor_top = 0.0
	frame.anchor_right = 0.0
	frame.anchor_bottom = 0.0
	frame.offset_left = fx
	frame.offset_top = fy
	frame.offset_right = fx + fw
	frame.offset_bottom = fy + fh
	frame.clip_contents = true
	frame.mouse_filter = Control.MOUSE_FILTER_STOP
	tb.style_parchment_panel(frame)
	host.add_child(frame)

	var root_vb := VBoxContainer.new()
	root_vb.name = "%sRootVBox" % node_prefix
	root_vb.add_theme_constant_override("separation", SHELL_SEP_PX)
	frame.add_child(root_vb)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(assets, tb, title, subtitle, true, false)
	root_vb.add_child(plaque)
	var btn_close: Button = plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnClose%s" % node_prefix
		btn_close.tooltip_text = "關閉（Esc 或右鍵）"

	var div_top := UIInkDivider.new()
	div_top.setup(assets, 8, 2)
	root_vb.add_child(div_top)

	var paper := UIPaperGridFrame.new()
	paper.size_flags_vertical = Control.SIZE_EXPAND_FILL
	paper.setup(assets, tb, [])
	root_vb.add_child(paper)

	return {
		"backdrop": backdrop,
		"frame": frame,
		"root_vb": root_vb,
		"plaque": plaque,
		"paper": paper,
		"body": paper.body_container(),
	}


static func icon_rect(assets: AssetProvider, key: String, px: int = ICON_PX_DEFAULT) -> TextureRect:
	var tr := TextureRect.new()
	tr.name = "Icon_%s" % key
	tr.texture = assets.get_scaled_icon_texture(key, px)
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.custom_minimum_size = Vector2(float(px), float(px))
	tr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tr.add_to_group("ui_decorative")
	return tr


static func disabled_tint() -> Color:
	return Color(0.76, 0.74, 0.70, float(DISABLED_ALPHA_PCT) / float(PCT_DEN))


## 設定按鈕可否操作：不可操作時降透明度並將原因僅放 Tooltip；狀態未變時不重置（避免每刻抖動）。
static func set_btn_enabled(btn: Button, enabled: bool, reason: String = "") -> void:
	var want_disabled: bool = not enabled
	var tip: String = reason if want_disabled else ""
	if btn.disabled == want_disabled and btn.tooltip_text == tip:
		return
	btn.disabled = want_disabled
	btn.tooltip_text = tip
	UIMotion.sync_button_state(btn)


static func attach_feedback(btn: Button) -> void:
	UIMotion.attach_button_feedback(btn, UIMotion.MODULATE_NORMAL, disabled_tint())


static func make_label(text: String, size_px: int, color: Color, tb: ThemeBuilder, bold: bool = false) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.add_theme_font_size_override("font_size", size_px)
	lbl.add_theme_color_override("font_color", color)
	if bold:
		lbl.add_theme_font_override("font", tb.bold_font())
	return lbl


static func make_card(tb: ThemeBuilder) -> PanelContainer:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", tb.make_recessed_card_stylebox(CARD_PAD_H, CARD_PAD_V, CARD_TINT))
	return card
