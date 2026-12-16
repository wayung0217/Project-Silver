extends VBoxContainer
## 右側焦點抽屜【節點船隊總覽】分頁：
## 1. 點選港口、海上航道節點或 [我方 ×N]/[商 ×N] 籌碼時，展開該離散節點全部停泊與途經船隊；
## 2. 我方船隊置頂顯示船型編組、耐久、艙容與航行 ETA，點選可切回港口分頁或高亮航線；
## 3. 下方列出 AI 商號船隊（流派、主營號、船型與航向），並支援檢視 AI 在途航線。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const Fleet = preload("res://core/shipping/fleet.gd")

signal player_fleet_activated(fleet_id: String, port_id: String)
signal sailing_route_selected(node_path: Array)

const SHIP_ICON_SIZE: int = 36

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null

var _node_id: String = ""
var _summary_label: Label = null
var _list_box: VBoxContainer = null
var _last_player_count: int = 0
var _last_merchant_count: int = 0
var _last_hostile_count: int = 0


func setup(session: GameSession, assets: AssetProvider, themes: ThemeBuilder) -> void:
	_session = session
	_assets = assets
	_themes = themes
	_build_ui()


func _build_ui() -> void:
	add_theme_constant_override("separation", 8)
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	var hdr_card := PanelContainer.new()
	hdr_card.add_theme_stylebox_override("panel", _make_card_style(false))
	add_child(hdr_card)

	_summary_label = Label.new()
	_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary_label.add_theme_font_size_override("font_size", 14)
	_summary_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_themes.apply_numeric_font(_summary_label)
	hdr_card.add_child(_summary_label)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)

	_list_box = VBoxContainer.new()
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override("separation", 6)
	scroll.add_child(_list_box)


func _make_card_style(is_player: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.95, 0.92, 0.86, 1.0) if is_player else _assets.color_of("good_slot_bg")
	sb.border_color = _assets.color_of("bronze_gold") if is_player else _assets.color_of("good_slot_border")
	var bw: int = 2 if is_player else 1
	sb.border_width_left = bw
	sb.border_width_top = bw
	sb.border_width_right = bw
	sb.border_width_bottom = bw
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	return sb


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func refresh(node_id: String, _fleet: Fleet.FleetInstance = null) -> void:
	_node_id = node_id
	if _session == null or _node_id.is_empty():
		return
	var groups: Dictionary = _session.fleets_by_discrete_node()
	var grp: Dictionary = groups.get(_node_id, {"player_fleets": [], "merchant_fleets": [], "hostile_fleets": []})
	var p_fleets: Array = grp["player_fleets"]
	var m_fleets: Array = grp["merchant_fleets"]
	var h_fleets: Array = grp["hostile_fleets"]

	_last_player_count = p_fleets.size()
	_last_merchant_count = m_fleets.size()
	_last_hostile_count = h_fleets.size()

	_summary_label.text = "%s 周邊離散節點船隊：我方 %d 支 · 商會 %d 支 · 敵對 %d 支" % [
		_session.node_name_zh(_node_id),
		_last_player_count,
		_last_merchant_count,
		_last_hostile_count,
	]

	_clear_children(_list_box)

	var p_hdr := Label.new()
	p_hdr.text = "我方船隊（%d）" % p_fleets.size()
	p_hdr.add_theme_font_override("font", _themes.bold_font())
	p_hdr.add_theme_font_size_override("font_size", 15)
	p_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_list_box.add_child(p_hdr)

	if p_fleets.is_empty():
		var empty_p := Label.new()
		empty_p.text = "  此節點目前無我方船隊"
		empty_p.add_theme_font_size_override("font_size", 13)
		empty_p.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_list_box.add_child(empty_p)
	else:
		for fl_v in p_fleets:
			_add_fleet_card(fl_v as Fleet.FleetInstance, true)

	var m_hdr := Label.new()
	m_hdr.text = "民間與跨省商會船隊（%d）" % m_fleets.size()
	m_hdr.add_theme_font_override("font", _themes.bold_font())
	m_hdr.add_theme_font_size_override("font_size", 15)
	m_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_list_box.add_child(m_hdr)

	if m_fleets.is_empty():
		var empty_m := Label.new()
		empty_m.text = "  此節點目前無商會船隊"
		empty_m.add_theme_font_size_override("font_size", 13)
		empty_m.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_list_box.add_child(empty_m)
	else:
		for fl_v in m_fleets:
			_add_fleet_card(fl_v as Fleet.FleetInstance, false)

	if not h_fleets.is_empty():
		var h_hdr := Label.new()
		h_hdr.text = "敵對艦隊（%d）" % h_fleets.size()
		h_hdr.add_theme_font_override("font", _themes.bold_font())
		h_hdr.add_theme_font_size_override("font_size", 15)
		h_hdr.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		_list_box.add_child(h_hdr)
		for fl_v in h_fleets:
			_add_fleet_card(fl_v as Fleet.FleetInstance, false)


func fleet_counts() -> Dictionary:
	return {
		"player": _last_player_count,
		"merchant": _last_merchant_count,
		"hostile": _last_hostile_count,
	}


func _compose_ships_text(fl: Fleet.FleetInstance) -> String:
	var counts: Dictionary = {}
	for sh_v in fl.ships:
		var stid: String = String((sh_v as Dictionary)["ship_type_id"])
		counts[stid] = int(counts.get(stid, 0)) + 1
	var parts: PackedStringArray = []
	for stid_v in counts:
		parts.append("%s×%d" % [_session.ship_name_zh(String(stid_v)), int(counts[stid_v])])
	return "、".join(parts)


func _add_fleet_card(fl: Fleet.FleetInstance, is_player: bool) -> void:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _make_card_style(is_player))
	_list_box.add_child(card)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	card.add_child(hbox)

	var flag_stype: String = String((fl.ships[0] as Dictionary)["ship_type_id"])
	var ic := TextureRect.new()
	ic.custom_minimum_size = Vector2(SHIP_ICON_SIZE, SHIP_ICON_SIZE)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.texture = _assets.get_ship_texture(flag_stype)
	hbox.add_child(ic)

	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", 2)
	hbox.add_child(col)

	var owner_id: String = String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])
	var title_txt: String = fl.fleet_id if is_player else "%s · %s" % [_session.trader_display_name(owner_id), fl.fleet_id]
	var title_lbl := Label.new()
	title_lbl.text = title_txt
	title_lbl.add_theme_font_override("font", _themes.bold_font())
	title_lbl.add_theme_font_size_override("font_size", 14)
	title_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	col.add_child(title_lbl)

	var comp_lbl := Label.new()
	comp_lbl.text = "編組：%s · 最低耐久 %s" % [
		_compose_ships_text(fl),
		_session.format_frac_pct(fl.min_hull_ratio, 1),
	]
	comp_lbl.add_theme_font_size_override("font_size", 12)
	comp_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_themes.apply_numeric_font(comp_lbl)
	col.add_child(comp_lbl)

	var now_tick: int = _session.world().current_tick()
	var status_lbl := Label.new()
	status_lbl.add_theme_font_size_override("font_size", 12)
	_themes.apply_numeric_font(status_lbl)

	var action_btn: Button = null
	if fl.status == Fleet.STATUS_DOCKED:
		var port_s: String = String(fl.current_port_id)
		if fl.is_repairing(now_tick):
			var rem_r: int = maxi(0, fl.repair_complete_tick - now_tick)
			status_lbl.text = "進塢維修於 %s（尚餘 %s）" % [_session.node_name_zh(port_s), _session.format_ticks_duration(rem_r)]
			status_lbl.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		else:
			status_lbl.text = "停泊於 %s · 載重 %s / %s" % [
				_session.node_name_zh(port_s),
				_session.format_frac_decimal(_session.fleet_used_cargo_space_big(fl), 1),
				_session.format_frac_decimal(fl.total_cargo_capacity, 1),
			]
			status_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
		if is_player:
			action_btn = Button.new()
			action_btn.text = "操作"
			action_btn.custom_minimum_size = Vector2(56, 30)
			action_btn.add_theme_font_size_override("font_size", 12)
			_themes.style_primary_button(action_btn)
			action_btn.pressed.connect(_on_activate_player_deferred.bind(fl.fleet_id, port_s))
	else:
		var voy_v: Variant = fl.voyage
		if voy_v is Dictionary:
			var voy: Dictionary = voy_v
			var route: Dictionary = voy.get("route", {})
			var dest_id: String = String(route.get("destination", ""))
			var eta_t: int = int(voy.get("eta", 0))
			status_lbl.text = "航行往 %s（餘 %s）" % [
				_session.node_name_zh(dest_id),
				_session.format_ticks_duration(eta_t),
			]
			status_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_gold"))
			var n_path: Array = route.get("node_path", [])
			if not n_path.is_empty():
				action_btn = Button.new()
				action_btn.text = "航線"
				action_btn.custom_minimum_size = Vector2(56, 30)
				action_btn.add_theme_font_size_override("font_size", 12)
				_themes.style_secondary_button(action_btn)
				action_btn.pressed.connect(_on_route_selected_deferred.bind(n_path))

	col.add_child(status_lbl)
	if action_btn != null:
		hbox.add_child(action_btn)


func _on_activate_player_deferred(fleet_id: String, port_id: String) -> void:
	call_deferred("_emit_player_fleet_activated", fleet_id, port_id)


func _emit_player_fleet_activated(fleet_id: String, port_id: String) -> void:
	player_fleet_activated.emit(fleet_id, port_id)


func _on_route_selected_deferred(node_path: Array) -> void:
	call_deferred("_emit_sailing_route", node_path)


func _emit_sailing_route(node_path: Array) -> void:
	sailing_route_selected.emit(node_path)
