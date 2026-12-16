extends VBoxContainer
## 右側焦點抽屜【船塢修造】分頁：
## 1. 當前停泊船隊耐久狀態檢視、修船報價、常規進塢修船與紅線賒帳急救；
## 2. 港口造船廠等級／工位／船臺檢視、可建船型物理建材與預付訂金即時報價及下單；
## 3. 玩家在港造船訂單狀態追蹤、開工前（全額／扣已購耗材分段）退單，以及完工領船入隊。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")

signal action_executed(status_msg: String)

const HULL_GREEN_THRESHOLD_NUM: int = 7
const HULL_GREEN_THRESHOLD_DEN: int = 10
const HULL_RED_THRESHOLD_NUM: int = 1
const HULL_RED_THRESHOLD_DEN: int = 5
const SHIP_ICON_SIZE: int = 34

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null

var _city_id: String = ""
var _fleet: Fleet.FleetInstance = null
var _selected_ship_type_id: String = ""
var _last_sy_snap: Dictionary = {}
var _last_quote: Dictionary = {}
var _last_status_msg: String = ""

var _repair_ships_box: VBoxContainer = null
var _repair_quote_label: Label = null
var _repair_btn: Button = null
var _emergency_repair_btn: Button = null

var _sy_info_label: Label = null
var _ship_types_box: HBoxContainer = null
var _order_quote_label: Label = null
var _place_order_btn: Button = null

var _orders_box: VBoxContainer = null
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

	var scroll_vbox := VBoxContainer.new()
	scroll_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_vbox.add_theme_constant_override("separation", 8)
	scroll.add_child(scroll_vbox)

	var repair_panel := PanelContainer.new()
	repair_panel.add_theme_stylebox_override("panel", _make_card_style())
	scroll_vbox.add_child(repair_panel)

	var rep_box := VBoxContainer.new()
	rep_box.add_theme_constant_override("separation", 6)
	repair_panel.add_child(rep_box)

	var rep_title := Label.new()
	rep_title.text = "船塢進塢維修"
	rep_title.add_theme_font_override("font", _themes.bold_font())
	rep_title.add_theme_font_size_override("font_size", 15)
	rep_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	rep_box.add_child(rep_title)

	_repair_ships_box = VBoxContainer.new()
	_repair_ships_box.add_theme_constant_override("separation", 4)
	rep_box.add_child(_repair_ships_box)

	_repair_quote_label = Label.new()
	_repair_quote_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_repair_quote_label.add_theme_font_size_override("font_size", 13)
	_themes.apply_numeric_font(_repair_quote_label)
	rep_box.add_child(_repair_quote_label)

	var rep_btns := HBoxContainer.new()
	rep_btns.add_theme_constant_override("separation", 6)
	rep_box.add_child(rep_btns)

	_repair_btn = Button.new()
	_repair_btn.text = "進塢常規修船"
	_repair_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_repair_btn.custom_minimum_size = Vector2(0, 34)
	_repair_btn.add_theme_font_size_override("font_size", 14)
	_themes.style_secondary_button(_repair_btn)
	_repair_btn.pressed.connect(_on_repair_pressed)
	rep_btns.add_child(_repair_btn)

	_emergency_repair_btn = Button.new()
	_emergency_repair_btn.text = "紅線賒帳急救"
	_emergency_repair_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_emergency_repair_btn.custom_minimum_size = Vector2(0, 34)
	_emergency_repair_btn.add_theme_font_size_override("font_size", 14)
	_themes.style_secondary_button(_emergency_repair_btn)
	_emergency_repair_btn.pressed.connect(_on_emergency_repair_pressed)
	rep_btns.add_child(_emergency_repair_btn)

	var sy_panel := PanelContainer.new()
	sy_panel.add_theme_stylebox_override("panel", _make_card_style(true))
	scroll_vbox.add_child(sy_panel)

	var sy_box := VBoxContainer.new()
	sy_box.add_theme_constant_override("separation", 6)
	sy_panel.add_child(sy_box)

	var sy_title := Label.new()
	sy_title.text = "港口官辦／商辦造船廠"
	sy_title.add_theme_font_override("font", _themes.bold_font())
	sy_title.add_theme_font_size_override("font_size", 15)
	sy_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	sy_box.add_child(sy_title)

	_sy_info_label = Label.new()
	_sy_info_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_sy_info_label.add_theme_font_size_override("font_size", 13)
	_sy_info_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	_themes.apply_numeric_font(_sy_info_label)
	sy_box.add_child(_sy_info_label)

	var st_scroll := ScrollContainer.new()
	st_scroll.custom_minimum_size = Vector2(0, 46)
	st_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sy_box.add_child(st_scroll)

	_ship_types_box = HBoxContainer.new()
	_ship_types_box.add_theme_constant_override("separation", 6)
	st_scroll.add_child(_ship_types_box)

	_order_quote_label = Label.new()
	_order_quote_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_order_quote_label.add_theme_font_size_override("font_size", 13)
	_order_quote_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_themes.apply_numeric_font(_order_quote_label)
	sy_box.add_child(_order_quote_label)

	_place_order_btn = Button.new()
	_place_order_btn.text = "預付訂金下單造船"
	_place_order_btn.custom_minimum_size = Vector2(0, 38)
	_place_order_btn.add_theme_font_size_override("font_size", 15)
	_themes.style_primary_button(_place_order_btn)
	_place_order_btn.pressed.connect(_on_place_order_pressed)
	sy_box.add_child(_place_order_btn)

	var ord_panel := PanelContainer.new()
	ord_panel.add_theme_stylebox_override("panel", _make_card_style())
	scroll_vbox.add_child(ord_panel)

	var ord_wrap := VBoxContainer.new()
	ord_wrap.add_theme_constant_override("separation", 6)
	ord_panel.add_child(ord_wrap)

	var ord_title := Label.new()
	ord_title.text = "我方在建／待領造船單"
	ord_title.add_theme_font_override("font", _themes.bold_font())
	ord_title.add_theme_font_size_override("font_size", 15)
	ord_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	ord_wrap.add_child(ord_title)

	_orders_box = VBoxContainer.new()
	_orders_box.add_theme_constant_override("separation", 6)
	ord_wrap.add_child(_orders_box)

	_status_label = Label.new()
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.add_theme_font_size_override("font_size", 13)
	_status_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	add_child(_status_label)


func _make_card_style(accent: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.95, 0.92, 0.86, 1.0) if accent else _assets.color_of("good_slot_bg")
	sb.border_color = _assets.color_of("bronze_gold") if accent else _assets.color_of("good_slot_border")
	var bw: int = 2 if accent else 1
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
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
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
	_refresh_repair_section()
	_refresh_shipyard_section()
	_refresh_orders_section()


func select_ship_type(ship_type_id: String) -> void:
	_selected_ship_type_id = ship_type_id
	_refresh_shipyard_section()


func selected_ship_type_id() -> String:
	return _selected_ship_type_id


func buildable_ship_type_ids() -> PackedStringArray:
	return PackedStringArray(_last_sy_snap.get("buildable_ship_type_ids", []))


func last_shipyard_snapshot() -> Dictionary:
	return _last_sy_snap


func last_order_quote() -> Dictionary:
	return _last_quote


func last_status_message() -> String:
	return _last_status_msg


func get_player_orders() -> Array:
	if _session == null:
		return []
	return _session.world().list_shipbuilding_orders(null, _session.player_account_ref(), null)


func _hull_zone_color(hull_ratio: PackedInt64Array) -> Color:
	var green_min: PackedInt64Array = IntFrac.make(HULL_GREEN_THRESHOLD_NUM, HULL_GREEN_THRESHOLD_DEN)
	var red_max: PackedInt64Array = IntFrac.make(HULL_RED_THRESHOLD_NUM, HULL_RED_THRESHOLD_DEN)
	if IntFrac.cmp(hull_ratio, red_max) <= 0:
		return _assets.color_of("loss_red")
	if IntFrac.cmp(hull_ratio, green_min) >= 0:
		return _assets.color_of("profit_green")
	return _assets.color_of("band_1")


func _refresh_repair_section() -> void:
	_clear_children(_repair_ships_box)
	if _fleet == null or _fleet.status != Fleet.STATUS_DOCKED or String(_fleet.current_port_id) != _city_id:
		_repair_quote_label.text = "本港無停泊之我方船隊"
		_repair_quote_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_repair_btn.disabled = true
		_emergency_repair_btn.visible = false
		return

	for sh_v in _fleet.ships:
		var sh: Dictionary = sh_v
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		_repair_ships_box.add_child(row)

		var ic := TextureRect.new()
		ic.custom_minimum_size = Vector2(SHIP_ICON_SIZE, SHIP_ICON_SIZE)
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ic.texture = _assets.get_ship_texture(String(sh["ship_type_id"]))
		row.add_child(ic)

		var lbl := Label.new()
		lbl.text = "%s（%s）" % [
			_session.ship_name_zh(String(sh["ship_type_id"])),
			String(sh["ship_id"]),
		]
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.add_theme_font_size_override("font_size", 13)
		lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		row.add_child(lbl)

		var hr: PackedInt64Array = sh["hull_ratio"]
		var pct_lbl := Label.new()
		pct_lbl.text = "耐久 %s" % _session.format_frac_pct(hr, 1)
		pct_lbl.add_theme_font_size_override("font_size", 13)
		pct_lbl.add_theme_color_override("font_color", _hull_zone_color(hr))
		_themes.apply_numeric_font(pct_lbl)
		row.add_child(pct_lbl)

	var now_tick: int = _session.world().current_tick()
	if _fleet.is_repairing(now_tick):
		var rem_t: int = maxi(0, _fleet.repair_complete_tick - now_tick)
		_repair_quote_label.text = "目前正在船塢整修中，尚餘 %s" % _session.format_ticks_duration(rem_t)
		_repair_quote_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		_repair_btn.disabled = true
		_emergency_repair_btn.visible = false
		return

	var q_res: Dictionary = _session.world().quote_fleet_repair(_fleet.fleet_id)
	Int128Math.clear_error()
	if not bool(q_res.get("ok", false)):
		_repair_quote_label.text = "無法取得修船報價：%s" % String(q_res.get("error", ""))
		_repair_quote_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		_repair_btn.disabled = true
		_emergency_repair_btn.visible = false
		return

	var q: Dictionary = q_res["quote"]
	var rep_ships: int = int(q.get("repaired_ship_count", 0))
	var cost_raw: int = int(q.get("total_cost", 0))
	var ticks: int = int(q.get("fleet_repair_ticks", 0))
	if rep_ships == 0:
		_repair_quote_label.text = "全隊船體完好（100%），無須進塢維修"
		_repair_quote_label.add_theme_color_override("font_color", _assets.color_of("profit_green"))
		_repair_btn.disabled = true
		_emergency_repair_btn.visible = false
		return

	var silver_raw: int = _session.player_silver_raw()
	var need_red: bool = _session.world().fleet_requires_mandatory_repair(_fleet)
	var can_pay: bool = silver_raw >= cost_raw
	_repair_quote_label.text = "維修報價：%s 兩  ·  預計停塢 %s（%d 艘待修）" % [
		_session.format_money_raw(cost_raw), _session.format_ticks_duration(ticks), rep_ships
	]
	_repair_quote_label.add_theme_color_override(
		"font_color",
		_assets.color_of("charcoal_ink") if can_pay else _assets.color_of("loss_red")
	)
	_repair_btn.disabled = not can_pay
	_emergency_repair_btn.visible = need_red and not can_pay
	_emergency_repair_btn.disabled = not (need_red and not can_pay)


func _refresh_shipyard_section() -> void:
	_clear_children(_ship_types_box)
	var sy_res: Dictionary = _session.world().inspect_shipyard(_city_id)
	Int128Math.clear_error()
	if not bool(sy_res.get("ok", false)):
		_last_sy_snap = {}
		_sy_info_label.text = "本港暫無開放造船設施"
		_order_quote_label.text = ""
		_place_order_btn.disabled = true
		return

	var snap: Dictionary = sy_res["snapshot"]
	_last_sy_snap = snap
	var tier_map: Dictionary = {"small": "小型船塢", "medium": "中型船廠", "large": "大型造船廠"}
	var depth_txt: String = "深水港" if String(snap.get("harbor_depth", "shallow")) == "deep" else "淺灘港"
	_sy_info_label.text = "%s（%s） · 工位 %d/%d（空餘 %d） · 船臺在建 %d/%d · 造價×%s" % [
		String(tier_map.get(String(snap.get("tier", "small")), "船塢")),
		depth_txt,
		int(snap.get("active_order_count", 0)),
		int(snap.get("max_active_orders", 0)),
		int(snap.get("free_order_slots", 0)),
		int(snap.get("building_count", 0)),
		int(snap.get("slipways", 0)),
		_session.format_frac_decimal(snap.get("price_multiplier", [1, 1]), 2),
	]

	var buildables: PackedStringArray = PackedStringArray(snap.get("buildable_ship_type_ids", []))
	if buildables.is_empty():
		_selected_ship_type_id = ""
		_last_quote = {}
		_order_quote_label.text = "本港無可接造船型"
		_place_order_btn.disabled = true
		return

	if _selected_ship_type_id.is_empty() or not buildables.has(_selected_ship_type_id):
		_selected_ship_type_id = String(buildables[0])

	for stid_s in buildables:
		var stid: String = String(stid_s)
		var btn := Button.new()
		btn.text = _session.ship_name_zh(stid)
		btn.custom_minimum_size = Vector2(78, 34)
		btn.add_theme_font_size_override("font_size", 13)
		if stid == _selected_ship_type_id:
			_themes.style_primary_button(btn)
		else:
			_themes.style_secondary_button(btn)
		btn.pressed.connect(_on_select_ship_type_deferred.bind(stid))
		_ship_types_box.add_child(btn)

	var q_res: Dictionary = _session.world().quote_shipbuilding_order(_city_id, _selected_ship_type_id)
	Int128Math.clear_error()
	if not bool(q_res.get("ok", false)):
		_last_quote = {}
		_order_quote_label.text = "無法取得造船報價"
		_place_order_btn.disabled = true
		return

	var q: Dictionary = q_res["quote"]
	_last_quote = q
	var mats_parts: PackedStringArray = []
	for pair_v in q.get("physical_materials", []):
		var pair: Array = pair_v
		mats_parts.append("%s×%s" % [
			_session.good_name_zh(String(pair[0])),
			_session.format_qty_raw(int(pair[1]), 0),
		])
	var mats_txt: String = "、".join(mats_parts) if not mats_parts.is_empty() else "無"
	var prepaid_raw: int = int(q.get("prepaid_price_raw", 0))
	var ord_est_raw: int = int(q.get("estimated_ordnance_outsource_cost_raw", 0))
	var ord_txt: String = " · 軍械外購約 %s 兩" % _session.format_money_raw(ord_est_raw, 0) if ord_est_raw > 0 else ""

	_order_quote_label.text = "%s  ·  預付訂金：%s 兩  ·  基準工期：%d 日%s\n實體建材：%s" % [
		_session.ship_name_zh(_selected_ship_type_id),
		_session.format_money_raw(prepaid_raw),
		int(q.get("total_build_days", 0)),
		ord_txt,
		mats_txt,
	]
	var free_slots: int = int(snap.get("free_order_slots", 0))
	var can_order: bool = bool(q.get("eligible", false)) and free_slots > 0 and _session.player_silver_raw() >= prepaid_raw
	_place_order_btn.disabled = not can_order
	if free_slots <= 0:
		_order_quote_label.text += "\n⛔ 本港船廠訂單工位已滿"
		_order_quote_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	elif _session.player_silver_raw() < prepaid_raw:
		_order_quote_label.text += "\n⛔ 庫銀不足預付訂金"
		_order_quote_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	else:
		_order_quote_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))


func _status_zh(st: String) -> String:
	match st:
		Shipbuilding.STATUS_PENDING:
			return "待啟動(當刻可全退)"
		Shipbuilding.STATUS_GATHERING_MATERIALS:
			return "籌料備料中"
		Shipbuilding.STATUS_WAITING_SLIPWAY:
			return "待上船臺"
		Shipbuilding.STATUS_BUILDING:
			return "船臺建造中"
		Shipbuilding.STATUS_READY_FOR_PICKUP:
			return "已完工待領"
		Shipbuilding.STATUS_CLAIMED:
			return "已領船"
		Shipbuilding.STATUS_CANCELLED:
			return "已退單"
		_:
			return st


func _refresh_orders_section() -> void:
	_clear_children(_orders_box)
	var all_orders: Array = get_player_orders()
	if all_orders.is_empty():
		var none_lbl := Label.new()
		none_lbl.text = "目前無我方造船訂單紀錄"
		none_lbl.add_theme_font_size_override("font_size", 12)
		none_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_orders_box.add_child(none_lbl)
		return

	var sorted_orders: Array = all_orders.duplicate()
	sorted_orders.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var a_here: bool = String(a["port_id"]) == _city_id
		var b_here: bool = String(b["port_id"]) == _city_id
		if a_here != b_here:
			return a_here
		return int(a["created_seq"]) > int(b["created_seq"]))

	for ord_v in sorted_orders:
		var o: Dictionary = ord_v
		var oid: String = String(o["order_id"])
		var opid: String = String(o["port_id"])
		var ost: String = String(o["status"])
		if ost == Shipbuilding.STATUS_CANCELLED or ost == Shipbuilding.STATUS_CLAIMED:
			continue

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		_orders_box.add_child(row)

		var lbl := Label.new()
		lbl.text = "[%s] %s · %s · %s (餘%d日)" % [
			_session.node_name_zh(opid),
			_session.ship_name_zh(String(o["ship_type_id"])),
			_status_zh(ost),
			oid,
			int(o["remaining_build_days"]),
		]
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_themes.apply_numeric_font(lbl)
		row.add_child(lbl)

		if Shipbuilding.CANCELLABLE_STATUSES.find(ost) >= 0:
			var c_btn := Button.new()
			c_btn.text = "退單"
			c_btn.custom_minimum_size = Vector2(56, 28)
			c_btn.add_theme_font_size_override("font_size", 12)
			_themes.style_secondary_button(c_btn)
			c_btn.pressed.connect(_on_cancel_order_deferred.bind(oid))
			row.add_child(c_btn)
		elif ost == Shipbuilding.STATUS_READY_FOR_PICKUP and opid == _city_id:
			var cl_btn := Button.new()
			cl_btn.text = "領船"
			cl_btn.custom_minimum_size = Vector2(56, 28)
			cl_btn.add_theme_font_size_override("font_size", 12)
			_themes.style_primary_button(cl_btn)
			cl_btn.pressed.connect(_on_claim_order_deferred.bind(oid))
			row.add_child(cl_btn)


func _set_status(msg: String, is_ok: bool) -> void:
	_last_status_msg = msg
	if _status_label != null:
		_status_label.text = msg
		_status_label.add_theme_color_override(
			"font_color",
			_assets.color_of("profit_green") if is_ok else _assets.color_of("loss_red")
		)


func _on_select_ship_type_deferred(stid: String) -> void:
	call_deferred("select_ship_type", stid)


func _on_repair_pressed() -> void:
	execute_repair()


func _on_emergency_repair_pressed() -> void:
	execute_emergency_repair()


func _on_place_order_pressed() -> void:
	execute_place_order(_selected_ship_type_id)


func _on_cancel_order_deferred(oid: String) -> void:
	call_deferred("execute_cancel_order", oid)


func _on_claim_order_deferred(oid: String) -> void:
	call_deferred("execute_claim_order", oid)


func execute_repair() -> Dictionary:
	if _fleet == null:
		_set_status("無可修船隊", false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().player_repair_fleet(_fleet.fleet_id)
	if not bool(res.get("ok", false)):
		_set_status("修船失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "%s 已進塢維修" % _fleet.fleet_id
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_emergency_repair() -> Dictionary:
	if _fleet == null:
		_set_status("無可救急船隊", false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().player_emergency_repair_fleet(_fleet.fleet_id)
	if not bool(res.get("ok", false)):
		_set_status("紅線急救失敗：%s" % String(res.get("error", "")), false)
		return res
	var msg: String = "%s 已完成紅線賒帳急救維修" % _fleet.fleet_id
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_place_order(ship_type_id: String = "") -> Dictionary:
	var stid: String = ship_type_id if not ship_type_id.is_empty() else _selected_ship_type_id
	if _session == null or _city_id.is_empty() or stid.is_empty():
		_set_status("請選擇有效造船廠與船型", false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().player_order_ship(_session.player_account_ref(), _city_id, stid, null)
	if not bool(res.get("ok", false)):
		_set_status("下單失敗：%s" % String(res.get("error", "")), false)
		return res
	var ord_d: Dictionary = res.get("order", {})
	var oid: String = String(ord_d.get("order_id", res.get("order_id", "")))
	var msg: String = "已在 %s 下單建造 %s（單號 %s）" % [
		_session.node_name_zh(_city_id), _session.ship_name_zh(stid), oid
	]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_cancel_order(order_id: String) -> Dictionary:
	if _session == null or order_id.is_empty():
		return {"ok": false, "error": "無效訂單編號"}
	var res: Dictionary = _session.world().player_cancel_shipbuilding_order(_session.player_account_ref(), order_id)
	if not bool(res.get("ok", false)):
		_set_status("退單失敗：%s" % String(res.get("error", "")), false)
		return res
	var rcpt: Dictionary = res.get("receipt", {})
	var refund_raw: int = int(rcpt.get("refund_amount_raw", 0))
	var msg: String = "已取消造船單 %s，退回訂金 %s 兩" % [order_id, _session.format_money_raw(refund_raw)]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res


func execute_claim_order(order_id: String, target_fleet_id: Variant = null) -> Dictionary:
	if _session == null or order_id.is_empty():
		return {"ok": false, "error": "無效訂單編號"}
	var resolved_target: Variant = target_fleet_id
	if resolved_target == null:
		if _fleet != null and _fleet.status == Fleet.STATUS_DOCKED and String(_fleet.current_port_id) == _city_id:
			if not _fleet.is_repairing(_session.world().current_tick()):
				resolved_target = _fleet.fleet_id
	elif resolved_target is String and (resolved_target as String).is_empty():
		resolved_target = null
	var res: Dictionary = _session.world().player_claim_shipbuilding_order(
		_session.player_account_ref(), order_id, resolved_target, null
	)
	if not bool(res.get("ok", false)):
		_set_status("領船失敗：%s" % String(res.get("error", "")), false)
		return res
	var rcpt: Dictionary = res.get("receipt", {})
	var joined: bool = not bool(rcpt.get("created_new_fleet", true))
	var msg: String = ("已領取新船併入船隊：%s（%s）" if joined else "已領取新船成隊：%s（%s）") % [
		String(rcpt.get("fleet_id", "")), _session.ship_name_zh(String(rcpt.get("ship_type_id", "")))
	]
	_set_status(msg, true)
	action_executed.emit(msg)
	return res
