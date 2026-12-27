extends Control
## G12 右鍵外港出航就地輕量確認小框（DepartureConfirmPopup）：
## 1. 不再鋪全螢幕暗幕，改為錨定於目標港口（或點擊處）正上方的素宣紙小框；自動夾制於視口與右側船隊欄之內，經 UIMotion 進出；
## 2. 顯示船隊名、起點 → 終點港、預計航程（純中文時長）、淺港駁船轉運加時與預估規費（0.00 兩），以及停泊整備／修船冷卻狀態；
## 3. 若處於冷卻期，禁用「確認出航」鈕並明確提示尚餘小時數；點小框外空白處或按 Esc 即取消；沿用 G10 既有點擊／出航／受阻音效。

signal confirm_requested()
signal cancel_requested()

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")

const POPUP_W_PX: int = 420
const ANCHOR_GAP_PX: int = 10
const VIEWPORT_MARGIN_PX: int = 8

const INK_DARK := Color("#2B2623")
const INK_SUB := Color("#5C4938")
const INK_LOSS := Color("#8E261E")
const INK_AMBER := Color("#8A5418")

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _frame_panel: UIPaperGridFrame = null
var _title_lbl: Label = null
var _fleet_lbl: Label = null
var _route_lbl: Label = null
var _voyage_lbl: Label = null
var _lighterage_lbl: Label = null
var _cooldown_lbl: Label = null
var _auto_route_warn_lbl: Label = null
var _btn_confirm: Button = null
var _btn_cancel: Button = null
var _payload: Dictionary = {}


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	visible = false
	name = "DepartureConfirmPopup"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	_frame_panel = UIPaperGridFrame.new()
	_frame_panel.setup(_assets, _tb)
	_frame_panel.name = "DepartureConfirmFrame"
	_frame_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_frame_panel.custom_minimum_size = Vector2(float(POPUP_W_PX), 0.0)
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_frame_panel)

	var vb: VBoxContainer = _frame_panel.body_container()
	vb.name = "DepartureConfirmVBox"
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 8)

	_title_lbl = Label.new()
	_title_lbl.name = "DepartureTitleLabel"
	_title_lbl.text = "拔錨出航確認"
	_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 18)
	_title_lbl.add_theme_color_override("font_color", INK_DARK)
	vb.add_child(_title_lbl)

	_fleet_lbl = Label.new()
	_fleet_lbl.name = "DepartureFleetLabel"
	_fleet_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_fleet_lbl.add_theme_font_size_override("font_size", 14)
	_fleet_lbl.add_theme_color_override("font_color", INK_SUB)
	vb.add_child(_fleet_lbl)

	var ivb := vb

	_route_lbl = Label.new()
	_route_lbl.name = "DepartureRouteLabel"
	_route_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_route_lbl.add_theme_font_override("font", _tb.bold_font())
	_route_lbl.add_theme_font_size_override("font_size", 16)
	_route_lbl.add_theme_color_override("font_color", INK_DARK)
	ivb.add_child(_route_lbl)

	_voyage_lbl = Label.new()
	_voyage_lbl.name = "DepartureVoyageLabel"
	_voyage_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_voyage_lbl.add_theme_font_size_override("font_size", 14)
	_voyage_lbl.add_theme_color_override("font_color", INK_SUB)
	_tb.apply_numeric_font(_voyage_lbl)
	ivb.add_child(_voyage_lbl)

	_lighterage_lbl = Label.new()
	_lighterage_lbl.name = "DepartureLighterageLabel"
	_lighterage_lbl.visible = false
	_lighterage_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lighterage_lbl.add_theme_font_size_override("font_size", 14)
	_lighterage_lbl.add_theme_color_override("font_color", INK_AMBER)
	_tb.apply_numeric_font(_lighterage_lbl)
	ivb.add_child(_lighterage_lbl)

	_cooldown_lbl = Label.new()
	_cooldown_lbl.name = "DepartureCooldownLabel"
	_cooldown_lbl.visible = false
	_cooldown_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_cooldown_lbl.add_theme_font_override("font", _tb.bold_font())
	_cooldown_lbl.add_theme_font_size_override("font_size", 14)
	_cooldown_lbl.add_theme_color_override("font_color", INK_LOSS)
	_tb.apply_numeric_font(_cooldown_lbl)
	ivb.add_child(_cooldown_lbl)

	_auto_route_warn_lbl = Label.new()
	_auto_route_warn_lbl.name = "DepartureAutoRouteWarnLabel"
	_auto_route_warn_lbl.visible = false
	_auto_route_warn_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auto_route_warn_lbl.add_theme_font_override("font", _tb.bold_font())
	_auto_route_warn_lbl.add_theme_font_size_override("font_size", 14)
	_auto_route_warn_lbl.add_theme_color_override("font_color", INK_LOSS)
	ivb.add_child(_auto_route_warn_lbl)

	var div := UIInkDivider.new()
	div.setup(_assets, 6, 1)
	vb.add_child(div)

	var btn_row := HBoxContainer.new()
	btn_row.alignment = BoxContainer.ALIGNMENT_END
	btn_row.add_theme_constant_override("separation", 12)
	vb.add_child(btn_row)

	_btn_cancel = Button.new()
	_btn_cancel.name = "BtnCancelDeparture"
	_btn_cancel.text = "取消"
	_btn_cancel.custom_minimum_size = Vector2(104.0, 36.0)
	_btn_cancel.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_cancel, [14, 6], "regular")
	UIMotion.attach_button_feedback(_btn_cancel)
	_btn_cancel.pressed.connect(func() -> void:
		close_popup(true))
	btn_row.add_child(_btn_cancel)

	_btn_confirm = Button.new()
	_btn_confirm.name = "BtnConfirmDeparture"
	_btn_confirm.text = "確認出航"
	_btn_confirm.custom_minimum_size = Vector2(128.0, 36.0)
	_btn_confirm.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_confirm, [16, 6])
	UIMotion.attach_button_feedback(_btn_confirm)
	_btn_confirm.pressed.connect(func() -> void:
		if _btn_confirm.disabled:
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
			return
		confirm_requested.emit())
	btn_row.add_child(_btn_confirm)


func open_popup(data: Dictionary, anchor_screen: Vector2 = Vector2.INF) -> void:
	_payload = data.duplicate(true)
	var mode: String = String(data.get("mode", "depart"))
	var fleet_name: String = String(data.get("fleet_name", "我方船隊"))
	var origin_zh: String = String(data.get("origin_zh", "—"))
	var dest_zh: String = String(data.get("destination_zh", "—"))
	var is_reroute: bool = bool(data.get("is_reroute", false))
	var voy_txt: String = String(data.get("voyage_text", "—"))
	var light_extra_h: int = int(data.get("lighterage_extra_hours", 0))
	var light_fee_raw: int = int(data.get("lighterage_fee_raw", 0))
	var light_fee_txt: String = String(data.get("lighterage_fee_text", "0.00"))
	var can_depart: bool = bool(data.get("can_depart_now", true))
	var cd_msg: String = String(data.get("cooldown_message", ""))
	var pauses_auto: bool = bool(data.get("pauses_auto_route", false))

	_fleet_lbl.text = fleet_name

	if light_fee_raw > 0 or light_extra_h > 0:
		_lighterage_lbl.visible = true
		_lighterage_lbl.add_theme_color_override("font_color", INK_LOSS)
		if light_extra_h > 0:
			_lighterage_lbl.text = "淺港駁船警示：加時 %d 小時。深吃水大船停靠淺港每趟須付駁船費 %s 兩（短途低價貨易倒貼，宜滿載高價貨或改派淺水鳥船或沙船）" % [light_extra_h, light_fee_txt]
		else:
			_lighterage_lbl.text = "淺港駁船警示：深吃水大船停靠淺港每趟須付駁船費 %s 兩（短途低價貨易倒貼，宜滿載高價貨或改派淺水鳥船或沙船）" % light_fee_txt
	else:
		_lighterage_lbl.visible = false
		_lighterage_lbl.add_theme_color_override("font_color", INK_AMBER)

	if mode == "queue":
		_title_lbl.text = "預約自動啟航"
		_route_lbl.text = "%s 往 %s%s" % [origin_zh, dest_zh, "（繞航）" if is_reroute else ""]
		_voyage_lbl.text = "預計航程：%s" % voy_txt
		var q_msg: String = String(data.get("queue_message", ""))
		if q_msg.is_empty():
			var act_lbl: String = String(data.get("active_activity_label", "作業中"))
			var rem_h: int = int(data.get("remaining_hours", 1))
			q_msg = "%s，尚餘 %d 小時。確認後將於完成時自動啟航。" % [act_lbl, rem_h]
		_cooldown_lbl.visible = true
		_cooldown_lbl.add_theme_color_override("font_color", INK_AMBER)
		_cooldown_lbl.text = q_msg
		_btn_confirm.text = "預約啟航"
		_btn_confirm.disabled = false
		_btn_confirm.tooltip_text = "預約於目前作業完成時自動啟航"
		if _auto_route_warn_lbl != null:
			_auto_route_warn_lbl.visible = pauses_auto
			_auto_route_warn_lbl.text = "自動啟航時將暫停本船隊自動航線"
	elif mode == "reroute":
		_title_lbl.text = "中途改道確認"
		_route_lbl.text = "改往 %s%s" % [dest_zh, "（繞航）" if is_reroute else ""]
		var branch: String = String(data.get("chosen_branch", "forward"))
		var pivot_zh: String = String(data.get("pivot_node_zh", "前方節點"))
		if branch == "turnaround":
			_voyage_lbl.text = "航路方案：原地掉頭折返（預計剩餘 %s）" % voy_txt
		else:
			_voyage_lbl.text = "航路方案：順行經 %s 轉向（預計剩餘 %s）" % [pivot_zh, voy_txt]
		_cooldown_lbl.visible = false
		_btn_confirm.text = "確認改道"
		_btn_confirm.disabled = false
		_btn_confirm.tooltip_text = "確認立即依新航路改道"
		if _auto_route_warn_lbl != null:
			_auto_route_warn_lbl.visible = pauses_auto
			_auto_route_warn_lbl.text = "改道將暫停本船隊自動航線"
	else:
		_title_lbl.text = "拔錨出航確認"
		_route_lbl.text = "%s 往 %s%s" % [origin_zh, dest_zh, "（繞航）" if is_reroute else ""]
		_voyage_lbl.text = "預計航程：%s" % voy_txt
		_cooldown_lbl.add_theme_color_override("font_color", INK_LOSS)
		if not can_depart and not cd_msg.is_empty():
			_cooldown_lbl.visible = true
			_cooldown_lbl.text = cd_msg
			_btn_confirm.text = "確認出航"
			_btn_confirm.disabled = true
			_btn_confirm.tooltip_text = cd_msg
		else:
			_cooldown_lbl.visible = false
			_btn_confirm.text = "確認出航"
			_btn_confirm.disabled = false
			_btn_confirm.tooltip_text = "確認立即拔錨啟航"
		if _auto_route_warn_lbl != null:
			_auto_route_warn_lbl.visible = pauses_auto
			_auto_route_warn_lbl.text = "出航將暫停本船隊自動航線"

	UIMotion.sync_button_state(_btn_confirm)
	visible = true
	var vp_h: float = get_viewport_rect().size.y
	var max_popup_h: float = maxf(240.0, vp_h * 0.65) if vp_h > 0.0 else 460.0
	_frame_panel.fit_compact_to_width(float(POPUP_W_PX), max_popup_h)
	place_above_anchor(anchor_screen)
	UIMotion.open_modal(_frame_panel, null, UIMotion.is_instant())


## 將小框置於錨點正上方（空間不足則改置下方），並夾制於視口與右側船隊欄之內
func place_above_anchor(anchor_screen: Vector2) -> void:
	var vp: Vector2 = get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		return
	var max_popup_h: float = maxf(240.0, vp.y * 0.65)
	var sz: Vector2 = _frame_panel.fit_compact_to_width(float(POPUP_W_PX), max_popup_h)
	var right_limit: float = vp.x - float(_assets.fleet_sidebar_width()) - float(VIEWPORT_MARGIN_PX)
	var top_limit: float = float(_assets.hud_topbar_height()) + float(VIEWPORT_MARGIN_PX)
	var pos := Vector2.ZERO
	if anchor_screen.is_finite():
		pos = Vector2(anchor_screen.x - sz.x * 0.5, anchor_screen.y - sz.y - float(ANCHOR_GAP_PX))
		if pos.y < top_limit:
			pos.y = anchor_screen.y + float(ANCHOR_GAP_PX) * 4.0
	else:
		pos = Vector2((vp.x - sz.x) * 0.5, (vp.y - sz.y) * 0.5)
	pos.x = clampf(pos.x, float(VIEWPORT_MARGIN_PX), maxf(float(VIEWPORT_MARGIN_PX), right_limit - sz.x))
	pos.y = clampf(pos.y, top_limit, maxf(top_limit, vp.y - sz.y - float(VIEWPORT_MARGIN_PX)))
	_frame_panel.position = pos


func frame_rect() -> Rect2:
	return Rect2(_frame_panel.position, _frame_panel.size)


func _input(event: InputEvent) -> void:
	if not visible or not (event is InputEventMouseButton):
		return
	var mb: InputEventMouseButton = event as InputEventMouseButton
	if not mb.pressed or mb.button_index != MOUSE_BUTTON_LEFT:
		return
	if frame_rect().has_point(get_local_mouse_position()):
		return
	close_popup(true)


func close_popup(emit_cancel: bool = false) -> void:
	if not visible:
		return
	if emit_cancel:
		cancel_requested.emit()
	UIMotion.close_modal(_frame_panel, null, func() -> void:
		visible = false
	, UIMotion.is_instant())


func get_payload() -> Dictionary:
	return _payload.duplicate(true)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"title_lbl": _title_lbl,
		"fleet_lbl": _fleet_lbl,
		"route_lbl": _route_lbl,
		"voyage_lbl": _voyage_lbl,
		"lighterage_lbl": _lighterage_lbl,
		"cooldown_lbl": _cooldown_lbl,
		"auto_route_warn_lbl": _auto_route_warn_lbl,
		"btn_confirm": _btn_confirm,
		"btn_cancel": _btn_cancel,
	}
