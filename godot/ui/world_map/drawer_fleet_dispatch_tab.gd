extends VBoxContainer
## 右側焦點抽屜【倉船與派船出航】分頁：
## 1. 商棧倉庫開設與倉／船免稅雙向裝卸（照原均價移轉）；
## 2. 同港我方多船隊簡易併隊與多船分拆（均正確觸發會計歸檔）；
## 3. 15 座目的港航程試算：純整數航時、深吃水靠淺港駁船費與 +8 ticks 警示、紅線危船禁航攔截，以及海圖航線高亮預覽。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")

signal action_executed(status_msg: String)
signal route_highlight_requested(node_path: Array)

const TRANSFER_ICON_SLOT: int = 32
const TRANSFER_ICON_INNER: int = 28
const DEFAULT_TRANSFER_UNITS: int = 5
const MERGE_PREVIEW_MAX_ROWS: int = 2
const FLEET_ID_SPLIT_BASE: int = 2

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null

var _city_id: String = ""
var _fleet: Fleet.FleetInstance = null
var _selected_dest_id: String = ""
var _transfer_units: int = DEFAULT_TRANSFER_UNITS
var _last_status_msg: String = ""

var _scroll_box: VBoxContainer = null
var _wh_card: VBoxContainer = null
var _reorg_card: VBoxContainer = null
var _dest_box: GridContainer = null
var _preview_card: PanelContainer = null
var _preview_route_label: Label = null
var _preview_warn_label: Label = null
var _depart_btn: Button = null
var _status_label: Label = null


func setup(session: GameSession, assets: AssetProvider, themes: ThemeBuilder) -> void:
	_session = session
	_assets = assets
	_themes = themes
	_build_ui()


func _build_ui() -> void:
	add_theme_constant_override("separation", 8)
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)

	_scroll_box = VBoxContainer.new()
	_scroll_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll_box.add_theme_constant_override("separation", 8)
	scroll.add_child(_scroll_box)

	var wh_panel := PanelContainer.new()
	wh_panel.add_theme_stylebox_override("panel", _make_card_style())
	_scroll_box.add_child(wh_panel)
	_wh_card = VBoxContainer.new()
	_wh_card.add_theme_constant_override("separation", 6)
	wh_panel.add_child(_wh_card)

	var reorg_panel := PanelContainer.new()
	reorg_panel.add_theme_stylebox_override("panel", _make_card_style())
	_scroll_box.add_child(reorg_panel)
	_reorg_card = VBoxContainer.new()
	_reorg_card.add_theme_constant_override("separation", 6)
	reorg_panel.add_child(_reorg_card)

	var dest_panel := PanelContainer.new()
	dest_panel.add_theme_stylebox_override("panel", _make_card_style())
	_scroll_box.add_child(dest_panel)
	var dest_wrap := VBoxContainer.new()
	dest_wrap.add_theme_constant_override("separation", 6)
	dest_panel.add_child(dest_wrap)

	var dest_title := Label.new()
	dest_title.text = "選擇出航目的港"
	dest_title.add_theme_font_override("font", _themes.bold_font())
	dest_title.add_theme_font_size_override("font_size", 15)
	dest_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	dest_wrap.add_child(dest_title)

	_dest_box = GridContainer.new()
	_dest_box.columns = 3
	_dest_box.add_theme_constant_override("h_separation", 6)
	_dest_box.add_theme_constant_override("v_separation", 6)
	dest_wrap.add_child(_dest_box)

	_preview_card = PanelContainer.new()
	_preview_card.add_theme_stylebox_override("panel", _make_highlight_card_style())
	add_child(_preview_card)

	var pv_box := VBoxContainer.new()
	pv_box.add_theme_constant_override("separation", 6)
	_preview_card.add_child(pv_box)

	_preview_route_label = Label.new()
	_preview_route_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preview_route_label.add_theme_font_size_override("font_size", 14)
	_preview_route_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_themes.apply_numeric_font(_preview_route_label)
	pv_box.add_child(_preview_route_label)

	_preview_warn_label = Label.new()
	_preview_warn_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preview_warn_label.add_theme_font_size_override("font_size", 13)
	_preview_warn_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	_themes.apply_numeric_font(_preview_warn_label)
	pv_box.add_child(_preview_warn_label)

	_depart_btn = Button.new()
	_depart_btn.text = "拔錨啟航"
	_depart_btn.custom_minimum_size = Vector2(0, 42)
	_depart_btn.add_theme_font_size_override("font_size", 16)
	_themes.style_primary_button(_depart_btn)
	_depart_btn.pressed.connect(_on_depart_pressed)
	pv_box.add_child(_depart_btn)

	_status_label = Label.new()
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.add_theme_font_size_override("font_size", 13)
	_status_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	pv_box.add_child(_status_label)


func _make_card_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("good_slot_bg")
	sb.border_color = _assets.color_of("good_slot_border")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb


func _make_highlight_card_style() -> StyleBoxFlat:
	var sb := _make_card_style()
	sb.bg_color = Color(0.95, 0.92, 0.86, 1.0)
	sb.border_color = _assets.color_of("bronze_gold")
	sb.border_width_left = 2
	sb.border_width_top = 2
	sb.border_width_right = 2
	sb.border_width_bottom = 2
	return sb


func _make_slot_frame_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("parchment_card")
	sb.border_color = _assets.color_of("good_slot_border")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.content_margin_left = 2
	sb.content_margin_right = 2
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	return sb


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func refresh(city_id: String, fleet: Fleet.FleetInstance) -> void:
	_city_id = city_id
	_fleet = fleet
	if _session == null or _city_id.is_empty():
		return
	if _selected_dest_id == _city_id or _selected_dest_id.is_empty():
		_selected_dest_id = _pick_default_destination()
	_rebuild_warehouse_card()
	_rebuild_reorg_card()
	_rebuild_destination_grid()
	_refresh_dispatch_preview()


func _pick_default_destination() -> String:
	var adj: Array = _session.world().sea_chart().neighbors(_city_id)
	for lane_v in adj:
		var ns: String = String((lane_v as Dictionary).get("to", ""))
		if not ns.is_empty() and _session.is_port_node(ns):
			return ns
	for cid in _session.all_city_ids_sorted():
		if String(cid) != _city_id:
			return String(cid)
	return ""


func select_destination(dest_port_id: String) -> void:
	if dest_port_id == _city_id:
		return
	_selected_dest_id = dest_port_id
	_rebuild_destination_grid()
	_refresh_dispatch_preview()


func selected_destination() -> String:
	return _selected_dest_id


func last_status_message() -> String:
	return _last_status_msg


func _rebuild_warehouse_card() -> void:
	_clear_children(_wh_card)
	var title := Label.new()
	title.text = "本港商棧與倉船互搬（免稅照原均價移轉）"
	title.add_theme_font_override("font", _themes.bold_font())
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_wh_card.add_child(title)

	var wh: Warehouse = _session.world().get_player_warehouse(_city_id, _session.player_id())
	if wh == null:
		var info := Label.new()
		info.text = "尚未在 %s 開設商棧貨倉" % _session.node_name_zh(_city_id)
		info.add_theme_font_size_override("font_size", 13)
		info.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_wh_card.add_child(info)

		var open_btn := Button.new()
		open_btn.text = "開設本港商棧貨倉"
		open_btn.custom_minimum_size = Vector2(0, 34)
		open_btn.add_theme_font_size_override("font_size", 14)
		_themes.style_secondary_button(open_btn)
		open_btn.pressed.connect(_on_create_warehouse_deferred)
		_wh_card.add_child(open_btn)
		return

	var batch_row := HBoxContainer.new()
	batch_row.add_theme_constant_override("separation", 6)
	_wh_card.add_child(batch_row)

	var batch_lbl := Label.new()
	batch_lbl.text = "單次裝卸批量："
	batch_lbl.add_theme_font_size_override("font_size", 13)
	batch_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	batch_row.add_child(batch_lbl)

	for u in [1, 5, 10, 50]:
		var b := Button.new()
		b.text = "%d" % u
		b.custom_minimum_size = Vector2(40, 26)
		b.add_theme_font_size_override("font_size", 12)
		if _transfer_units == u:
			_themes.style_primary_button(b)
		else:
			_themes.style_secondary_button(b)
		b.pressed.connect(_on_set_transfer_units_deferred.bind(u))
		batch_row.add_child(b)

	var wh_goods: Array = _session.player_warehouse_goods(_city_id)
	var wh_hdr := Label.new()
	wh_hdr.text = "商棧在倉貨物（%d 種）：" % wh_goods.size()
	wh_hdr.add_theme_font_size_override("font_size", 13)
	wh_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_wh_card.add_child(wh_hdr)

	var can_move: bool = _can_docked_fleet_transfer()
	if wh_goods.is_empty():
		var empty_w := Label.new()
		empty_w.text = "  （倉庫目前空置）"
		empty_w.add_theme_font_size_override("font_size", 12)
		empty_w.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_wh_card.add_child(empty_w)
	else:
		for item_v in wh_goods:
			var item: Dictionary = item_v
			var gid: String = String(item["good_id"])
			var q_raw: int = int(item["qty_raw"])
			_wh_card.add_child(_build_transfer_row(gid, q_raw, true, can_move))

	if _fleet != null:
		var hold_goods: PackedStringArray = _fleet.cargo_hold.list_active_goods()
		var fl_hdr := Label.new()
		fl_hdr.text = "船隊 %s 船艙現貨（%d 種）：" % [_fleet.fleet_id, hold_goods.size()]
		fl_hdr.add_theme_font_size_override("font_size", 13)
		fl_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_wh_card.add_child(fl_hdr)
		if hold_goods.is_empty():
			var empty_f := Label.new()
			empty_f.text = "  （船艙目前空置）"
			empty_f.add_theme_font_size_override("font_size", 12)
			empty_f.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
			_wh_card.add_child(empty_f)
		else:
			for gid_s in hold_goods:
				var gid: String = String(gid_s)
				var q_raw: int = _fleet.cargo_hold.quantity_of(gid)
				_wh_card.add_child(_build_transfer_row(gid, q_raw, false, can_move))


func _build_transfer_row(good_id: String, qty_raw: int, from_warehouse: bool, enabled: bool) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)

	var slot := PanelContainer.new()
	slot.custom_minimum_size = Vector2(TRANSFER_ICON_SLOT, TRANSFER_ICON_SLOT)
	slot.add_theme_stylebox_override("panel", _make_slot_frame_style())
	row.add_child(slot)

	var icon_r := TextureRect.new()
	icon_r.custom_minimum_size = Vector2(TRANSFER_ICON_INNER, TRANSFER_ICON_INNER)
	icon_r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon_r.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon_r.texture = _assets.get_good_texture(good_id)
	slot.add_child(icon_r)

	var lbl := Label.new()
	lbl.text = "%s：%s" % [_session.good_name_zh(good_id), _session.format_qty_raw(qty_raw)]
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_themes.apply_numeric_font(lbl)
	row.add_child(lbl)

	var btn_batch := Button.new()
	btn_batch.text = ("裝%d" if from_warehouse else "卸%d") % _transfer_units
	btn_batch.custom_minimum_size = Vector2(54, 28)
	btn_batch.add_theme_font_size_override("font_size", 12)
	btn_batch.disabled = not enabled
	_themes.style_secondary_button(btn_batch)
	if from_warehouse:
		btn_batch.pressed.connect(_on_load_deferred.bind(good_id, _transfer_units))
	else:
		btn_batch.pressed.connect(_on_unload_deferred.bind(good_id, _transfer_units))
	row.add_child(btn_batch)

	var btn_all := Button.new()
	btn_all.text = "全裝" if from_warehouse else "全卸"
	btn_all.custom_minimum_size = Vector2(52, 28)
	btn_all.add_theme_font_size_override("font_size", 12)
	btn_all.disabled = not enabled
	_themes.style_secondary_button(btn_all)
	if from_warehouse:
		btn_all.pressed.connect(_on_load_all_deferred.bind(good_id))
	else:
		btn_all.pressed.connect(_on_unload_all_deferred.bind(good_id))
	row.add_child(btn_all)
	return row


func _rebuild_reorg_card() -> void:
	_clear_children(_reorg_card)
	var title := Label.new()
	title.text = "同港船隊編組（拆併與會計結清）"
	title.add_theme_font_override("font", _themes.bold_font())
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_reorg_card.add_child(title)

	if _fleet == null:
		var none_lbl := Label.new()
		none_lbl.text = "本港無停泊之我方船隊可編組"
		none_lbl.add_theme_font_size_override("font_size", 13)
		none_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_reorg_card.add_child(none_lbl)
		return

	var docked: Array = _session.docked_player_fleets_at(_city_id)
	var is_rep: bool = _fleet.is_repairing(_session.world().current_tick())
	var has_actions: bool = false

	if docked.size() >= 2:
		for other_v in docked:
			var other: Fleet.FleetInstance = other_v
			if other.fleet_id == _fleet.fleet_id:
				continue
			has_actions = true
			var m_btn := Button.new()
			m_btn.text = "將 %s（%d 艘）併入 %s" % [other.fleet_id, other.ships.size(), _fleet.fleet_id]
			m_btn.custom_minimum_size = Vector2(0, 30)
			m_btn.add_theme_font_size_override("font_size", 13)
			m_btn.disabled = is_rep or other.is_repairing(_session.world().current_tick())
			_themes.style_secondary_button(m_btn)
			m_btn.pressed.connect(_on_merge_deferred.bind(other.fleet_id))
			_reorg_card.add_child(m_btn)

	if _fleet.ships.size() >= 2:
		has_actions = true
		var s_btn := Button.new()
		var last_sh: Dictionary = _fleet.ships[_fleet.ships.size() - 1]
		s_btn.text = "將末艘 %s（%s）分拆獨立成隊" % [
			_session.ship_name_zh(String(last_sh["ship_type_id"])),
			String(last_sh["ship_id"]),
		]
		s_btn.custom_minimum_size = Vector2(0, 30)
		s_btn.add_theme_font_size_override("font_size", 13)
		s_btn.disabled = is_rep
		_themes.style_secondary_button(s_btn)
		s_btn.pressed.connect(_on_split_last_ship_deferred)
		_reorg_card.add_child(s_btn)

	if not has_actions:
		var info := Label.new()
		info.text = "當前僅 1 支單船船隊停泊本港（多隊或 2 艘以上時開放拆併）"
		info.add_theme_font_size_override("font_size", 12)
		info.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_reorg_card.add_child(info)


func _rebuild_destination_grid() -> void:
	_clear_children(_dest_box)
	for cid_v in _session.all_city_ids_sorted():
		var cid: String = String(cid_v)
		if cid == _city_id:
			continue
		var btn := Button.new()
		btn.text = _session.node_name_zh(cid)
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0, 30)
		btn.add_theme_font_size_override("font_size", 13)
		if cid == _selected_dest_id:
			_themes.style_primary_button(btn)
		else:
			_themes.style_secondary_button(btn)
		btn.pressed.connect(_on_select_dest_deferred.bind(cid))
		_dest_box.add_child(btn)


func _refresh_dispatch_preview() -> void:
	if _fleet == null:
		_preview_route_label.text = "本港無停泊之我方船隊可派發出航"
		_preview_warn_label.text = ""
		_depart_btn.disabled = true
		return
	if _selected_dest_id.is_empty():
		_preview_route_label.text = "請選擇出航目的港"
		_preview_warn_label.text = ""
		_depart_btn.disabled = true
		return

	var pv: Dictionary = _session.preview_dispatch(_fleet, _selected_dest_id)
	if not bool(pv.get("ok", false)):
		_preview_route_label.text = "航線試算失敗：%s" % String(pv.get("error", ""))
		_preview_warn_label.text = ""
		_depart_btn.disabled = true
		return

	var n_path: Array = pv.get("node_path", [])
	var names_arr: PackedStringArray = []
	for np_v in n_path:
		names_arr.append(_session.node_name_zh(String(np_v)))
	var route_txt: String = " → ".join(names_arr)
	var dist_txt: String = _session.format_frac_decimal(pv["total_distance_if"], 1)
	var eta_txt: String = _session.format_ticks_duration(int(pv["voyage_ticks"]))

	_preview_route_label.text = "預定航線：%s\n海程：%s 格  ·  預計航時：%s" % [route_txt, dist_txt, eta_txt]
	route_highlight_requested.emit(n_path)

	var warns: PackedStringArray = []
	var l_ticks: int = int(pv.get("lighterage_extra_ticks", 0))
	var l_fee: int = int(pv.get("lighterage_fee_raw", 0))
	if l_ticks > 0 or l_fee > 0:
		warns.append("⚠ 深吃水船靠泊淺港：需繳駁船費 %s 兩，抵港停泊延長 +%d 刻（%s）" % [
			_session.format_money_raw(l_fee), l_ticks, _session.format_ticks_duration(l_ticks)
		])
	var block: String = String(pv.get("block_reason", ""))
	if not block.is_empty():
		warns.append("⛔ 禁航提示：%s" % block)

	_preview_warn_label.text = "\n".join(warns)
	_depart_btn.disabled = not bool(pv.get("can_depart_now", false))


func _can_docked_fleet_transfer() -> bool:
	if _session == null or _fleet == null:
		return false
	if _fleet.status != Fleet.STATUS_DOCKED or String(_fleet.current_port_id) != _city_id:
		return false
	return not _fleet.is_repairing(_session.world().current_tick())


func _set_status(msg: String, is_ok: bool) -> void:
	_last_status_msg = msg
	if _status_label != null:
		_status_label.text = msg
		_status_label.add_theme_color_override(
			"font_color",
			_assets.color_of("profit_green") if is_ok else _assets.color_of("loss_red")
		)


func _on_create_warehouse_deferred() -> void:
	call_deferred("execute_create_warehouse")


func _on_set_transfer_units_deferred(u: int) -> void:
	call_deferred("set_transfer_units", u)


func _on_load_deferred(good_id: String, units: int) -> void:
	call_deferred("execute_load_from_warehouse", good_id, units)


func _on_unload_deferred(good_id: String, units: int) -> void:
	call_deferred("execute_unload_to_warehouse", good_id, units)


func _on_load_all_deferred(good_id: String) -> void:
	call_deferred("execute_load_all_from_warehouse", good_id)


func _on_unload_all_deferred(good_id: String) -> void:
	call_deferred("execute_unload_all_to_warehouse", good_id)


func _on_merge_deferred(other_fleet_id: String) -> void:
	call_deferred("execute_merge_fleet", other_fleet_id)


func _on_split_last_ship_deferred() -> void:
	call_deferred("execute_split_last_ship")


func _on_select_dest_deferred(cid: String) -> void:
	call_deferred("select_destination", cid)


func _on_depart_pressed() -> void:
	execute_depart(_selected_dest_id)


func set_transfer_units(units: int) -> void:
	_transfer_units = maxi(1, units)
	_rebuild_warehouse_card()


func execute_create_warehouse() -> Dictionary:
	if _session == null or _city_id.is_empty():
		return {"ok": false, "error": "無效港口"}
	var wh: Warehouse = _session.world().create_player_warehouse(_city_id, _session.player_id())
	if wh == null:
		_set_status("開設商棧貨倉失敗", false)
		return {"ok": false, "error": _last_status_msg}
	var msg: String = "已在 %s 開設商棧貨倉" % _session.node_name_zh(_city_id)
	_set_status(msg, true)
	action_executed.emit(msg)
	return {"ok": true}


func execute_load_from_warehouse(good_id: String, units: int) -> Dictionary:
	if not _can_docked_fleet_transfer():
		_set_status("當前船隊不可進行倉船裝卸", false)
		return {"ok": false, "error": _last_status_msg}
	var wh: Warehouse = _session.world().get_player_warehouse(_city_id, _session.player_id())
	if wh == null:
		_set_status("本港尚未開設商棧貨倉", false)
		return {"ok": false, "error": _last_status_msg}
	var wh_raw: int = wh.quantity_of(good_id)
	var qs: int = _session.qty_scale()
	var max_u: int = _session.max_fleet_units_for_transfer(_fleet, good_id, wh_raw)
	var take_raw: int = mini(units * qs, mini(wh_raw, max_u * qs))
	if take_raw <= 0:
		_set_status("倉庫無存貨或船艙剩餘空間不足", false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().player_load_from_warehouse(_fleet.fleet_id, good_id, take_raw)
	if not bool(res.get("ok", false)):
		_set_status("裝船失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "已自倉庫裝船 %s %s" % [_session.good_name_zh(good_id), _session.format_qty_raw(take_raw)]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_load_all_from_warehouse(good_id: String) -> Dictionary:
	if not _can_docked_fleet_transfer():
		return {"ok": false, "error": "當前船隊不可進行倉船裝卸"}
	var wh: Warehouse = _session.world().get_player_warehouse(_city_id, _session.player_id())
	if wh == null:
		return {"ok": false, "error": "未開倉庫"}
	var wh_raw: int = wh.quantity_of(good_id)
	var fit_units: int = _session.max_fleet_buy_units_by_space(_fleet, good_id)
	var take_raw: int = mini(wh_raw, fit_units * _session.qty_scale())
	if take_raw <= 0:
		_set_status("倉庫無貨或艙容不足", false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().player_load_from_warehouse(_fleet.fleet_id, good_id, take_raw)
	if not bool(res.get("ok", false)):
		_set_status("全裝失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "已全裝入艙 %s %s" % [_session.good_name_zh(good_id), _session.format_qty_raw(take_raw)]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_unload_to_warehouse(good_id: String, units: int) -> Dictionary:
	if not _can_docked_fleet_transfer():
		_set_status("當前船隊不可進行倉船裝卸", false)
		return {"ok": false, "error": _last_status_msg}
	var wh: Warehouse = _session.world().get_player_warehouse(_city_id, _session.player_id())
	if wh == null:
		_set_status("請先開設本港商棧貨倉", false)
		return {"ok": false, "error": _last_status_msg}
	var held_raw: int = _fleet.cargo_hold.quantity_of(good_id)
	var unload_raw: int = mini(units * _session.qty_scale(), held_raw)
	if unload_raw <= 0:
		_set_status("船艙無此貨物可卸", false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().player_unload_to_warehouse(_fleet.fleet_id, good_id, unload_raw)
	if not bool(res.get("ok", false)):
		_set_status("卸倉失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "已卸入商棧倉庫 %s %s" % [_session.good_name_zh(good_id), _session.format_qty_raw(unload_raw)]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_unload_all_to_warehouse(good_id: String) -> Dictionary:
	if not _can_docked_fleet_transfer():
		return {"ok": false, "error": "當前船隊不可裝卸"}
	var held_raw: int = _fleet.cargo_hold.quantity_of(good_id)
	if held_raw <= 0:
		return {"ok": false, "error": "船艙無此貨物"}
	var res: Dictionary = _session.world().player_unload_to_warehouse(_fleet.fleet_id, good_id, held_raw)
	if not bool(res.get("ok", false)):
		_set_status("全卸失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "已全卸入商棧倉庫 %s %s" % [_session.good_name_zh(good_id), _session.format_qty_raw(held_raw)]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_merge_fleet(source_fleet_id: String) -> Dictionary:
	if _fleet == null:
		return {"ok": false, "error": "無主船隊"}
	var res: Dictionary = _session.world().player_merge_fleets(_fleet.fleet_id, source_fleet_id)
	if not bool(res.get("ok", false)):
		_set_status("併隊失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "已將 %s 併入 %s" % [source_fleet_id, _fleet.fleet_id]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_split_last_ship() -> Dictionary:
	if _fleet == null or _fleet.ships.size() < 2:
		return {"ok": false, "error": "船隊不足兩艘船"}
	var reg: Fleet.FleetRegistry = _session.world().fleet_registry()
	var seq: int = FLEET_ID_SPLIT_BASE
	var new_fid: String = "player_fleet_%d" % seq
	while reg.list_fleet_ids().has(new_fid):
		seq += 1
		new_fid = "player_fleet_%d" % seq
	var last_sid: String = String((_fleet.ships[_fleet.ships.size() - 1] as Dictionary)["ship_id"])
	var res: Dictionary = _session.world().player_split_fleet(_fleet.fleet_id, new_fid, [last_sid], {})
	if not bool(res.get("ok", false)):
		_set_status("分拆失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "已分拆出新船隊 %s（船隻 %s）" % [new_fid, last_sid]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_depart(dest_port_id: String = "") -> Dictionary:
	var target: String = dest_port_id if not dest_port_id.is_empty() else _selected_dest_id
	if _fleet == null or target.is_empty():
		_set_status("請選擇有效停泊船隊與目的港", false)
		return {"ok": false, "error": _last_status_msg}
	var pv: Dictionary = _session.preview_dispatch(_fleet, target)
	var res: Dictionary = _session.world().player_depart_fleet(_fleet.fleet_id, target)
	if not bool(res.get("ok", false)):
		_set_status("啟航失敗：%s" % String(res.get("error", "")), false)
		return res
	var n_path: Array = pv.get("node_path", [])
	route_highlight_requested.emit(n_path)
	var msg: String = "%s 拔錨啟航前往 %s" % [_fleet.fleet_id, _session.node_name_zh(target)]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res
