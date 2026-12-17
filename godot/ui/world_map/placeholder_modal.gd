extends Control
## M6 批次四統一「功能未開放」印匾彈窗（x=340, y=220, w=860, h=560）：
## 統一承接 5 個後續批次之功能入口（② 船塢、③ 自動航線、⑤ 市舶司衙門、⑥ 本號商棧、⑦ 牙行商會），
## 套用淡底重器九宮格框架與宣紙內頁正中央烏木金邊印匾「功能未開放」。

signal modal_closed()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const UNOPENED_TITLES: Dictionary = {
	"shipyard_fleet": "② 船塢修造與船隊編組",
	"dispatch_autoroute": "③ 派船出航與自動航線",
	"city_yamen_treasury": "⑤ 市舶司與市政公庫",
	"city_warehouse": "⑥ 本號商棧貨倉",
	"city_broker_guild": "⑦ 牙行與商會情報",
}

const UNOPENED_DESCRIPTIONS: Dictionary = {
	"shipyard_fleet": "造船下單、領船入隊與同港船隊編組整合介面將於後續階段開放。",
	"dispatch_autoroute": "全自動定期商業航線與多港循迴派單設定將於後續階段開放（手動出航請直接於大海圖右鍵點擊目的港）。",
	"city_yamen_treasury": "市舶司政令、市政公庫四帳稽查與上貢事務介面將於後續階段開放。",
	"city_warehouse": "本號各港商棧營建擴倉與盤點明細視窗將於後續階段開放（買賣調撥請開啟 ① 港口市場選擇商棧通道）。",
	"city_broker_guild": "全圖牙行會館遠期情報閱覽與商賈顧問介面將於後續階段開放。",
}

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _modal_id: String = ""

var _frame_panel: PanelContainer = null
var _title_lbl: Label = null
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

	var backdrop := ColorRect.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.08, 0.07, 0.06, 0.58)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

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
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel, [18, 18, 14, 14])
	add_child(_frame_panel)

	var page := PanelContainer.new()
	page.add_theme_stylebox_override("panel", _tb.make_parchment_inner_style(18, 14))
	_frame_panel.add_child(page)

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 12)
	page.add_child(root_vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	root_vb.add_child(hdr)

	_title_lbl = Label.new()
	_title_lbl.name = "PlaceholderModalTitle"
	_title_lbl.text = "功能視窗"
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	hdr.add_child(_title_lbl)

	var btn_close := Button.new()
	btn_close.name = "BtnClosePlaceholderModal"
	btn_close.text = "✕"
	btn_close.custom_minimum_size = Vector2(38.0, 36.0)
	_tb.style_secondary_button(btn_close, [8, 4])
	btn_close.pressed.connect(close_modal)
	hdr.add_child(btn_close)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0.0, 2.0)
	div.color = _assets.color_of("bronze_gold")
	root_vb.add_child(div)

	var center := CenterContainer.new()
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_child(center)

	var seal_wrap := VBoxContainer.new()
	seal_wrap.alignment = BoxContainer.ALIGNMENT_CENTER
	seal_wrap.add_theme_constant_override("separation", 18)
	center.add_child(seal_wrap)

	var plaque := PanelContainer.new()
	var plaque_sb := StyleBoxFlat.new()
	plaque_sb.bg_color = _assets.color_of("ebony_wood")
	plaque_sb.border_color = _assets.color_of("bronze_gold")
	plaque_sb.border_width_left = 3
	plaque_sb.border_width_top = 3
	plaque_sb.border_width_right = 3
	plaque_sb.border_width_bottom = 3
	plaque_sb.corner_radius_top_left = 6
	plaque_sb.corner_radius_top_right = 6
	plaque_sb.corner_radius_bottom_left = 6
	plaque_sb.corner_radius_bottom_right = 6
	plaque_sb.content_margin_left = 44.0
	plaque_sb.content_margin_right = 44.0
	plaque_sb.content_margin_top = 20.0
	plaque_sb.content_margin_bottom = 20.0
	plaque.add_theme_stylebox_override("panel", plaque_sb)
	plaque.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	seal_wrap.add_child(plaque)

	_seal_lbl = Label.new()
	_seal_lbl.name = "PlaceholderSealLabel"
	_seal_lbl.text = "功能未開放"
	_seal_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_seal_lbl.add_theme_font_override("font", _tb.bold_font())
	_seal_lbl.add_theme_font_size_override("font_size", 28)
	_seal_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_bright"))
	plaque.add_child(_seal_lbl)

	_body_lbl = Label.new()
	_body_lbl.name = "PlaceholderModalBody"
	_body_lbl.custom_minimum_size = Vector2(620.0, 0.0)
	_body_lbl.text = "此功能模組將於後續階段開放。"
	_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_lbl.add_theme_font_size_override("font_size", 15)
	_body_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	seal_wrap.add_child(_body_lbl)


func open_modal(modal_id: String, subtitle: String = "") -> void:
	_modal_id = modal_id
	_title_lbl.text = String(UNOPENED_TITLES.get(modal_id, "功能視窗"))
	var base_desc: String = String(UNOPENED_DESCRIPTIONS.get(modal_id, "此功能模組將於後續批次開放。"))
	_body_lbl.text = base_desc if subtitle.is_empty() else ("%s\n（%s）" % [base_desc, subtitle])
	visible = true


func close_modal() -> void:
	if not visible:
		return
	visible = false
	modal_closed.emit()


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
