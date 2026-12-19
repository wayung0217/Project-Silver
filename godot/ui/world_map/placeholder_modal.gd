extends Control
## G8C 批次三通用「功能未開放／預留」古籍印匾彈窗（x=340, y=220, w=860, h=560）：
## 套用 UI_Panel_Drawer_Main、UIPlaqueHeader、UIInkDivider、UIPaperGridFrame、UISealBadge 與 UIMotion；
## 維持 UNOPENED_TITLES／SEALS／DESCRIPTIONS 歸零契約。

signal modal_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const UNOPENED_TITLES: Dictionary = {}
const UNOPENED_SEALS: Dictionary = {}
const UNOPENED_DESCRIPTIONS: Dictionary = {}

const INK_DARK: Color = Color("#1E1815")
const INK_SUB: Color = Color("#5C4938")

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _modal_id: String = ""

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _title_lbl: Label = null
var _seal_badge: UISealBadge = null
var _seal_lbl: Label = null
var _body_lbl: Label = null


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "PlaceholderBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.placeholder_modal_rect_cfg()
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg.get("x", 340)))
	var fy: float = float(maxi(4, int(rcfg.get("y", 220)) - top_h))
	var fw: float = float(int(rcfg.get("w", 860)))
	var fh: float = float(int(rcfg.get("h", 560)))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "PlaceholderModalFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = fx
	_frame_panel.offset_top = fy
	_frame_panel.offset_right = fx + fw
	_frame_panel.offset_bottom = fy + fh
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)

	var root_vb := VBoxContainer.new()
	root_vb.name = "PlaceholderRootVBox"
	root_vb.add_theme_constant_override("separation", 12)
	_frame_panel.add_child(root_vb)

	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "功能視窗", "港務與商會卷宗", true, false)
	_plaque.close_requested.connect(close_modal)
	root_vb.add_child(_plaque)
	_title_lbl = _plaque.get_title_label()
	_title_lbl.name = "PlaceholderModalTitle"

	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnClosePlaceholderModal"
		btn_close.tooltip_text = "關閉（Esc）"

	var div_top := UIInkDivider.new()
	div_top.setup(_assets, 8, 2)
	root_vb.add_child(div_top)

	var grid_frame := UIPaperGridFrame.new()
	grid_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid_frame.setup(_assets, _tb, [])
	root_vb.add_child(grid_frame)

	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid_frame.body_container().add_child(center)

	var seal_wrap := VBoxContainer.new()
	seal_wrap.alignment = BoxContainer.ALIGNMENT_CENTER
	seal_wrap.add_theme_constant_override("separation", 16)
	center.add_child(seal_wrap)

	var badge_holder := CenterContainer.new()
	seal_wrap.add_child(badge_holder)
	_seal_badge = UISealBadge.new()
	_seal_badge.setup(_assets, _tb, "未啟", 48)
	badge_holder.add_child(_seal_badge)

	_seal_lbl = Label.new()
	_seal_lbl.name = "PlaceholderSealLabel"
	_seal_lbl.text = "功能未開放"
	_seal_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_seal_lbl.add_theme_font_override("font", _tb.bold_font())
	_seal_lbl.add_theme_font_size_override("font_size", 24)
	_seal_lbl.add_theme_color_override("font_color", INK_DARK)
	seal_wrap.add_child(_seal_lbl)

	var inner_div := UIInkDivider.new()
	inner_div.custom_minimum_size = Vector2(360.0, 0.0)
	inner_div.setup(_assets, 8, 2)
	seal_wrap.add_child(inner_div)

	_body_lbl = Label.new()
	_body_lbl.name = "PlaceholderModalBody"
	_body_lbl.custom_minimum_size = Vector2(560.0, 0.0)
	_body_lbl.text = "此功能模組將於後續階段開放。"
	_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_lbl.add_theme_font_size_override("font_size", 15)
	_body_lbl.add_theme_color_override("font_color", INK_SUB)
	seal_wrap.add_child(_body_lbl)


func open_modal(modal_id: String, subtitle: String = "") -> void:
	_modal_id = modal_id
	var seal_txt: String = String(UNOPENED_SEALS.get(modal_id, "未啟"))
	if seal_txt.length() == 1:
		seal_txt = "未啟"
	if _seal_badge != null:
		_seal_badge.set_seal_text(seal_txt)
	var title_txt: String = String(UNOPENED_TITLES.get(modal_id, "功能視窗"))
	if _plaque != null:
		_plaque.set_title(title_txt, subtitle if not subtitle.is_empty() else "港務與商會卷宗")
	var base_desc: String = String(UNOPENED_DESCRIPTIONS.get(modal_id, "此功能模組將於後續批次開放。"))
	_body_lbl.text = base_desc if subtitle.is_empty() else ("%s\n（%s）" % [base_desc, subtitle])
	visible = true
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())


func close_modal() -> void:
	if not visible:
		return
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	)


func current_modal_id() -> String:
	return _modal_id


func get_frame_panel() -> PanelContainer:
	return _frame_panel


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"title_label": _title_lbl,
		"seal_label": _seal_lbl,
		"body_label": _body_lbl,
	}
