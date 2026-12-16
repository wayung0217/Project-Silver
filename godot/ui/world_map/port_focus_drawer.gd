extends Control
## 右側按需滑出焦點抽屜外殼（510 px 寬）：
## 1. 貼齊頂部狀態列下方至螢幕底邊，採三層烏木青銅 9-Slice 外框＋柔和左向投影＋宣紙內頁（#F7F2E7）；
## 2. 選中頁籤採明度壓暗 ~15% 之青銅貼圖，保留底部確認按鈕最高視覺亮度；
## 3. 整合市場買賣、倉船出航、船塢修造與節點船隊 4 大分頁，對港口與海上節點自動切換情境。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const DrawerMarketTab = preload("res://ui/world_map/drawer_market_tab.gd")
const DrawerFleetDispatchTab = preload("res://ui/world_map/drawer_fleet_dispatch_tab.gd")
const DrawerShipyardTab = preload("res://ui/world_map/drawer_shipyard_tab.gd")
const DrawerNodeFleetsTab = preload("res://ui/world_map/drawer_node_fleets_tab.gd")

signal drawer_closed()
signal world_state_mutated(status_msg: String)
signal route_highlight_requested(node_path: Array, is_active: bool)

const TAB_MARKET: int = 0
const TAB_DISPATCH: int = 1
const TAB_SHIPYARD: int = 2
const TAB_FLEETS: int = 3

const SHADOW_WIDTH_PX: float = 16.0
const TOP_BAR_BOTTOM_PX: float = 62.0
const DEFAULT_DRAWER_WIDTH: int = 510
const TAB_LABELS: PackedStringArray = ["市場買賣", "倉船出航", "船塢修造", "節點船隊"]

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null

var _drawer_width: int = DEFAULT_DRAWER_WIDTH
var _node_id: String = ""
var _active_tab: int = TAB_MARKET
var _selected_fleet_id: String = ""
var _docked_fleet_ids: PackedStringArray = PackedStringArray()

var _frame_panel: PanelContainer = null
var _title_label: Label = null
var _subtitle_label: Label = null
var _fleet_bar: HBoxContainer = null
var _fleet_selector: OptionButton = null
var _fleet_hint_label: Label = null
var _tab_buttons: Array = []

var _market_tab: DrawerMarketTab = null
var _dispatch_tab: DrawerFleetDispatchTab = null
var _shipyard_tab: DrawerShipyardTab = null
var _fleets_tab: DrawerNodeFleetsTab = null


func setup(session: GameSession, assets: AssetProvider, themes: ThemeBuilder) -> void:
	_session = session
	_assets = assets
	_themes = themes
	_drawer_width = int(_assets.manifest_config().get("drawer_width", DEFAULT_DRAWER_WIDTH))
	_build_ui()


func _build_ui() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 1.0
	offset_left = -float(_drawer_width) - SHADOW_WIDTH_PX
	offset_right = 0.0
	offset_top = TOP_BAR_BOTTOM_PX
	offset_bottom = 0.0

	var shadow_rect := TextureRect.new()
	shadow_rect.name = "DrawerLeftShadow"
	shadow_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shadow_rect.anchor_left = 0.0
	shadow_rect.anchor_right = 0.0
	shadow_rect.anchor_top = 0.0
	shadow_rect.anchor_bottom = 1.0
	shadow_rect.offset_left = 0.0
	shadow_rect.offset_right = SHADOW_WIDTH_PX
	shadow_rect.offset_top = 0.0
	shadow_rect.offset_bottom = 0.0
	shadow_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	shadow_rect.stretch_mode = TextureRect.STRETCH_SCALE
	shadow_rect.texture = _build_shadow_texture()
	add_child(shadow_rect)

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "DrawerFramePanel"
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_right = 1.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_bottom = 1.0
	_frame_panel.offset_left = SHADOW_WIDTH_PX
	_frame_panel.offset_right = 0.0
	_frame_panel.offset_top = 0.0
	_frame_panel.offset_bottom = 0.0
	_frame_panel.add_theme_stylebox_override("panel", _assets.build_patch_stylebox("UI_Panel_Drawer_Main", 26, 26, 12, 12))
	add_child(_frame_panel)

	var inner_page := PanelContainer.new()
	inner_page.add_theme_stylebox_override("panel", _make_parchment_page_style())
	_frame_panel.add_child(inner_page)

	var root_vbox := VBoxContainer.new()
	root_vbox.add_theme_constant_override("separation", 8)
	inner_page.add_child(root_vbox)

	var header_row := HBoxContainer.new()
	header_row.add_theme_constant_override("separation", 8)
	root_vbox.add_child(header_row)

	_title_label = Label.new()
	_title_label.name = "DrawerTitleLabel"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.add_theme_font_override("font", _themes.bold_font())
	_title_label.add_theme_font_size_override("font_size", 22)
	_title_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	header_row.add_child(_title_label)

	var close_btn := Button.new()
	close_btn.name = "BtnCloseDrawer"
	close_btn.text = "✕"
	close_btn.custom_minimum_size = Vector2(36, 34)
	_themes.style_secondary_button(close_btn)
	close_btn.pressed.connect(close_drawer)
	header_row.add_child(close_btn)

	_subtitle_label = Label.new()
	_subtitle_label.name = "DrawerSubtitleLabel"
	_subtitle_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_subtitle_label.add_theme_font_size_override("font_size", 13)
	_subtitle_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_themes.apply_numeric_font(_subtitle_label)
	root_vbox.add_child(_subtitle_label)

	_fleet_bar = HBoxContainer.new()
	_fleet_bar.add_theme_constant_override("separation", 6)
	root_vbox.add_child(_fleet_bar)

	var fl_prefix := Label.new()
	fl_prefix.text = "操作船隊："
	fl_prefix.add_theme_font_size_override("font_size", 13)
	fl_prefix.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_fleet_bar.add_child(fl_prefix)

	_fleet_selector = OptionButton.new()
	_fleet_selector.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fleet_selector.custom_minimum_size = Vector2(0, 30)
	_fleet_selector.add_theme_font_size_override("font_size", 13)
	_themes.style_secondary_button(_fleet_selector)
	_fleet_selector.item_selected.connect(_on_fleet_option_selected)
	_fleet_bar.add_child(_fleet_selector)

	_fleet_hint_label = Label.new()
	_fleet_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fleet_hint_label.add_theme_font_size_override("font_size", 13)
	_fleet_hint_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_fleet_bar.add_child(_fleet_hint_label)

	var tab_bar := HBoxContainer.new()
	tab_bar.add_theme_constant_override("separation", 4)
	root_vbox.add_child(tab_bar)

	_tab_buttons.clear()
	for idx in range(TAB_LABELS.size()):
		var tb := Button.new()
		tb.text = TAB_LABELS[idx]
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size = Vector2(0, 34)
		tb.add_theme_font_size_override("font_size", 14)
		tb.pressed.connect(_on_tab_pressed.bind(idx))
		tab_bar.add_child(tb)
		_tab_buttons.append(tb)

	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0, 2)
	div.color = _assets.color_of("bronze_gold")
	root_vbox.add_child(div)

	var body_stack := Control.new()
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_child(body_stack)

	_market_tab = DrawerMarketTab.new()
	_market_tab.name = "DrawerMarketTab"
	_market_tab.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body_stack.add_child(_market_tab)
	_market_tab.setup(_session, _assets, _themes)
	_market_tab.action_executed.connect(_on_tab_action_executed)

	_dispatch_tab = DrawerFleetDispatchTab.new()
	_dispatch_tab.name = "DrawerFleetDispatchTab"
	_dispatch_tab.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body_stack.add_child(_dispatch_tab)
	_dispatch_tab.setup(_session, _assets, _themes)
	_dispatch_tab.action_executed.connect(_on_tab_action_executed)
	_dispatch_tab.route_highlight_requested.connect(_on_dispatch_route_highlight)

	_shipyard_tab = DrawerShipyardTab.new()
	_shipyard_tab.name = "DrawerShipyardTab"
	_shipyard_tab.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body_stack.add_child(_shipyard_tab)
	_shipyard_tab.setup(_session, _assets, _themes)
	_shipyard_tab.action_executed.connect(_on_tab_action_executed)

	_fleets_tab = DrawerNodeFleetsTab.new()
	_fleets_tab.name = "DrawerNodeFleetsTab"
	_fleets_tab.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body_stack.add_child(_fleets_tab)
	_fleets_tab.setup(_session, _assets, _themes)
	_fleets_tab.player_fleet_activated.connect(_on_player_fleet_activated)
	_fleets_tab.sailing_route_selected.connect(_on_active_route_selected)


func _build_shadow_texture() -> GradientTexture2D:
	var grad := Gradient.new()
	grad.set_color(0, Color(0.0, 0.0, 0.0, 0.0))
	grad.set_color(1, _assets.color_of("drawer_shadow"))
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.width = 16
	tex.height = 4
	tex.fill_from = Vector2(0.0, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	return tex


func _make_parchment_page_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("good_slot_border")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 3
	sb.corner_radius_top_right = 3
	sb.corner_radius_bottom_left = 3
	sb.corner_radius_bottom_right = 3
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 10
	sb.content_margin_bottom = 10
	return sb


func _style_active_tab(btn: Button) -> void:
	# 選中頁籤採青銅金母圖並壓暗約 15% 明度，將最高視覺亮點留給底部確認按鈕
	var darkened_tint := Color(0.84, 0.80, 0.74, 1.0)
	btn.add_theme_stylebox_override("normal", _assets.build_patch_stylebox("UI_Btn_Primary_Bronze_Normal", 16, 10, 12, 8, darkened_tint))
	btn.add_theme_stylebox_override("hover", _assets.build_patch_stylebox("UI_Btn_Primary_Bronze_Normal", 16, 10, 12, 8, Color(0.90, 0.86, 0.80, 1.0)))
	btn.add_theme_stylebox_override("pressed", _assets.build_patch_stylebox("UI_Btn_Primary_Bronze_Normal", 16, 10, 12, 8, Color(0.76, 0.72, 0.66, 1.0)))
	btn.add_theme_color_override("font_color", Color(0.98, 0.94, 0.86))


func open_for_node(node_id: String, initial_tab: int = -1, preferred_fleet_id: String = "") -> void:
	if _session == null or node_id.is_empty():
		close_drawer()
		return
	var same_node: bool = (_node_id == node_id and visible)
	_node_id = node_id
	if not preferred_fleet_id.is_empty():
		_selected_fleet_id = preferred_fleet_id
	elif not same_node:
		_selected_fleet_id = ""

	var is_port: bool = _session.is_port_node(_node_id)
	if initial_tab >= TAB_MARKET and initial_tab <= TAB_FLEETS:
		_active_tab = initial_tab if is_port else TAB_FLEETS
	elif not is_port:
		_active_tab = TAB_FLEETS
	elif not same_node:
		_active_tab = TAB_MARKET

	visible = true
	refresh()


func close_drawer() -> void:
	if not visible and _node_id.is_empty():
		return
	visible = false
	_node_id = ""
	route_highlight_requested.emit([], false)
	drawer_closed.emit()


func set_active_tab(tab_idx: int) -> void:
	if _session == null or _node_id.is_empty():
		return
	var is_port: bool = _session.is_port_node(_node_id)
	if not is_port:
		_active_tab = TAB_FLEETS
	else:
		_active_tab = clampi(tab_idx, TAB_MARKET, TAB_FLEETS)
	refresh()


func select_fleet(fleet_id: String) -> void:
	_selected_fleet_id = fleet_id
	refresh()


func current_node_id() -> String:
	return _node_id


func active_tab() -> int:
	return _active_tab


func selected_fleet_id() -> String:
	return _selected_fleet_id


func selected_fleet() -> Fleet.FleetInstance:
	if _session == null or _selected_fleet_id.is_empty():
		return null
	var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(_selected_fleet_id)
	return fl


func header_title_text() -> String:
	return _title_label.text if _title_label != null else ""


func get_market_tab() -> DrawerMarketTab:
	return _market_tab


func get_dispatch_tab() -> DrawerFleetDispatchTab:
	return _dispatch_tab


func get_shipyard_tab() -> DrawerShipyardTab:
	return _shipyard_tab


func get_fleets_tab() -> DrawerNodeFleetsTab:
	return _fleets_tab


func refresh() -> void:
	if not visible or _session == null or _node_id.is_empty():
		return
	var is_port: bool = _session.is_port_node(_node_id)
	_sync_header(is_port)
	var fl: Fleet.FleetInstance = _sync_fleet_selector(is_port)
	_sync_tabs(is_port)

	_market_tab.visible = (_active_tab == TAB_MARKET and is_port)
	_dispatch_tab.visible = (_active_tab == TAB_DISPATCH and is_port)
	_shipyard_tab.visible = (_active_tab == TAB_SHIPYARD and is_port)
	_fleets_tab.visible = (_active_tab == TAB_FLEETS or not is_port)

	if _market_tab.visible:
		_market_tab.refresh(_node_id, fl)
	elif _dispatch_tab.visible:
		_dispatch_tab.refresh(_node_id, fl)
	elif _shipyard_tab.visible:
		_shipyard_tab.refresh(_node_id, fl)
	elif _fleets_tab.visible:
		_fleets_tab.refresh(_node_id, fl)


func _sync_header(is_port: bool) -> void:
	if is_port:
		var ps: Dictionary = _session.get_port_summary(_node_id)
		var total_bld: int = int(ps.get("housing_count", 0)) + int(ps.get("workshop_count", 0))
		var depth_zh: String = "深水" if String(ps.get("harbor_depth", "")) == "deep" else "淺灘"
		var tax_txt: String = _session.format_frac_pct(ps.get("trade_tax_rate", [0, 1]), 1)
		_title_label.text = "%s（Lv%d %s）" % [
			String(ps.get("name_zh", _node_id)),
			int(ps.get("tier", 1)),
			String(ps.get("tier_label", "商港")),
		]
		_subtitle_label.text = "%s港 · 總建築 %d 棟 · 人口 %d · 稅率 %s · 急單 %d" % [
			depth_zh,
			total_bld,
			int(ps.get("population", 0)),
			tax_txt,
			int(ps.get("buy_order_count", 0)),
		]
	else:
		var groups: Dictionary = _session.fleets_by_discrete_node()
		var grp: Dictionary = groups.get(_node_id, {"player_fleets": [], "merchant_fleets": [], "hostile_fleets": []})
		var total_f: int = (grp["player_fleets"] as Array).size() + (grp["merchant_fleets"] as Array).size() + (grp["hostile_fleets"] as Array).size()
		_title_label.text = "%s（海上航道節點）" % _session.node_name_zh(_node_id)
		_subtitle_label.text = "離散海上航道要衝 · 周邊總船隊 %d 支" % total_f


func _sync_fleet_selector(is_port: bool) -> Fleet.FleetInstance:
	if not is_port:
		_fleet_bar.visible = false
		_selected_fleet_id = ""
		_docked_fleet_ids = PackedStringArray()
		return null

	_fleet_bar.visible = true
	var docked: Array = _session.docked_player_fleets_at(_node_id)
	var id_arr: Array = []
	for fl_v in docked:
		id_arr.append((fl_v as Fleet.FleetInstance).fleet_id)
	_docked_fleet_ids = PackedStringArray(id_arr)

	_fleet_selector.clear()
	if docked.is_empty():
		_fleet_selector.visible = false
		_fleet_hint_label.visible = true
		_fleet_hint_label.text = "本港無停泊我方船隊（唯讀檢視）"
		_selected_fleet_id = ""
		return null

	_fleet_selector.visible = true
	_fleet_hint_label.visible = false
	var active_idx: int = 0
	for i in range(docked.size()):
		var fl: Fleet.FleetInstance = docked[i]
		var rem_txt: String = _session.format_frac_decimal(_session.fleet_remaining_cargo_space_big(fl), 1)
		_fleet_selector.add_item("%s（%d艘 · 餘艙%s）" % [fl.fleet_id, fl.ships.size(), rem_txt], i)
		if fl.fleet_id == _selected_fleet_id:
			active_idx = i
	_fleet_selector.select(active_idx)
	var chosen: Fleet.FleetInstance = docked[active_idx]
	_selected_fleet_id = chosen.fleet_id
	return chosen


func _sync_tabs(is_port: bool) -> void:
	for idx in range(_tab_buttons.size()):
		var btn: Button = _tab_buttons[idx]
		var allow: bool = is_port or (idx == TAB_FLEETS)
		btn.disabled = not allow
		if idx == _active_tab and allow:
			_style_active_tab(btn)
		else:
			_themes.style_secondary_button(btn)


func _on_tab_pressed(tab_idx: int) -> void:
	set_active_tab(tab_idx)


func _on_fleet_option_selected(idx: int) -> void:
	if idx >= 0 and idx < _docked_fleet_ids.size():
		select_fleet(String(_docked_fleet_ids[idx]))


func _on_tab_action_executed(status_msg: String) -> void:
	world_state_mutated.emit(status_msg)


func _on_dispatch_route_highlight(node_path: Array) -> void:
	var is_act: bool = false
	var fl: Fleet.FleetInstance = selected_fleet()
	if fl != null and fl.status == Fleet.STATUS_SAILING:
		is_act = true
	route_highlight_requested.emit(node_path, is_act)


func _on_player_fleet_activated(fleet_id: String, port_id: String) -> void:
	if not port_id.is_empty():
		open_for_node(port_id, TAB_MARKET, fleet_id)


func _on_active_route_selected(node_path: Array) -> void:
	route_highlight_requested.emit(node_path, true)
