extends VBoxContainer
## 右側焦點抽屜【市場雙價買賣】分頁：
## 1. 嚴格過濾僅顯示 18 項啟用交易貨物（排除白銀與未啟用軍火）；
## 2. 並列顯示普通市價、港口急單最高溢價與餘量、0–4 五段供需燈號與貨物圖示底格；
## 3. 全數買入上限、稅額與一鍵統銷損益預覽皆採核心純整數 API，零 float 商業運算。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Pricing = preload("res://core/economy/pricing.gd")

signal action_executed(status_msg: String)

const STEP_DEC_TEN: int = -10
const STEP_DEC_ONE: int = -1
const STEP_INC_ONE: int = 1
const STEP_INC_TEN: int = 10
const STEP_INC_FIFTY: int = 50
const DEFAULT_TRADE_UNITS: int = 10
const ICON_SLOT_SIZE: int = 40
const ICON_INNER_SIZE: int = 34
const PRICE_DECIMALS: int = 2
const BAND_LABELS: PackedStringArray = ["急缺", "偏缺", "均衡", "寬裕", "過剩"]

var _session: GameSession = null
var _assets: AssetProvider = null
var _themes: ThemeBuilder = null

var _city_id: String = ""
var _fleet: Fleet.FleetInstance = null
var _rows_cache: Array = []
var _selected_good_id: String = ""
var _qty_units: int = DEFAULT_TRADE_UNITS
var _last_status_msg: String = ""

var _fleet_cap_label: Label = null
var _rows_box: VBoxContainer = null
var _selected_good_label: Label = null
var _qty_edit: LineEdit = null
var _buy_preview_label: Label = null
var _sell_preview_label: Label = null
var _buy_btn: Button = null
var _sell_btn: Button = null
var _max_buy_btn: Button = null
var _all_held_btn: Button = null
var _status_label: Label = null


func setup(session: GameSession, assets: AssetProvider, themes: ThemeBuilder) -> void:
	_session = session
	_assets = assets
	_themes = themes
	_build_ui()


func _build_ui() -> void:
	add_theme_constant_override("separation", 8)
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	var cap_panel := PanelContainer.new()
	cap_panel.add_theme_stylebox_override("panel", _make_soft_card_style())
	add_child(cap_panel)

	_fleet_cap_label = Label.new()
	_fleet_cap_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_fleet_cap_label.add_theme_font_size_override("font_size", 15)
	_fleet_cap_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	_themes.apply_numeric_font(_fleet_cap_label)
	cap_panel.add_child(_fleet_cap_label)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)

	_rows_box = VBoxContainer.new()
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_box.add_theme_constant_override("separation", 6)
	scroll.add_child(_rows_box)

	var action_panel := PanelContainer.new()
	action_panel.add_theme_stylebox_override("panel", _make_action_panel_style())
	add_child(action_panel)

	var act_vbox := VBoxContainer.new()
	act_vbox.add_theme_constant_override("separation", 6)
	action_panel.add_child(act_vbox)

	_selected_good_label = Label.new()
	_selected_good_label.add_theme_font_override("font", _themes.bold_font())
	_selected_good_label.add_theme_font_size_override("font_size", 16)
	_selected_good_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	act_vbox.add_child(_selected_good_label)

	var qty_row := HBoxContainer.new()
	qty_row.add_theme_constant_override("separation", 4)
	act_vbox.add_child(qty_row)

	for delta in [STEP_DEC_TEN, STEP_DEC_ONE]:
		var step_btn := _make_step_button("%d" % delta, delta)
		qty_row.add_child(step_btn)

	_qty_edit = LineEdit.new()
	_qty_edit.text = str(_qty_units)
	_qty_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_qty_edit.custom_minimum_size = Vector2(68, 32)
	_qty_edit.add_theme_font_size_override("font_size", 15)
	_themes.apply_numeric_font(_qty_edit)
	_qty_edit.text_submitted.connect(_on_qty_text_committed)
	_qty_edit.focus_exited.connect(_on_qty_focus_exited)
	qty_row.add_child(_qty_edit)

	for delta in [STEP_INC_ONE, STEP_INC_TEN, STEP_INC_FIFTY]:
		var step_btn := _make_step_button("+%d" % delta, delta)
		qty_row.add_child(step_btn)

	_max_buy_btn = Button.new()
	_max_buy_btn.text = "最大買"
	_max_buy_btn.custom_minimum_size = Vector2(66, 32)
	_max_buy_btn.add_theme_font_size_override("font_size", 13)
	_themes.style_secondary_button(_max_buy_btn)
	_max_buy_btn.pressed.connect(_on_max_buy_pressed)
	qty_row.add_child(_max_buy_btn)

	_all_held_btn = Button.new()
	_all_held_btn.text = "全艙貨"
	_all_held_btn.custom_minimum_size = Vector2(66, 32)
	_all_held_btn.add_theme_font_size_override("font_size", 13)
	_themes.style_secondary_button(_all_held_btn)
	_all_held_btn.pressed.connect(_on_all_held_pressed)
	qty_row.add_child(_all_held_btn)

	_buy_preview_label = Label.new()
	_buy_preview_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_buy_preview_label.add_theme_font_size_override("font_size", 14)
	_themes.apply_numeric_font(_buy_preview_label)
	act_vbox.add_child(_buy_preview_label)

	_sell_preview_label = Label.new()
	_sell_preview_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_sell_preview_label.add_theme_font_size_override("font_size", 14)
	_themes.apply_numeric_font(_sell_preview_label)
	act_vbox.add_child(_sell_preview_label)

	var cta_row := HBoxContainer.new()
	cta_row.add_theme_constant_override("separation", 8)
	act_vbox.add_child(cta_row)

	_buy_btn = Button.new()
	_buy_btn.text = "買入上船"
	_buy_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_buy_btn.custom_minimum_size = Vector2(0, 40)
	_buy_btn.add_theme_font_size_override("font_size", 16)
	_themes.style_primary_button(_buy_btn)
	_buy_btn.pressed.connect(_on_buy_pressed)
	cta_row.add_child(_buy_btn)

	_sell_btn = Button.new()
	_sell_btn.text = "一鍵統銷卸貨"
	_sell_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sell_btn.custom_minimum_size = Vector2(0, 40)
	_sell_btn.add_theme_font_size_override("font_size", 16)
	_themes.style_primary_button(_sell_btn)
	_sell_btn.pressed.connect(_on_sell_pressed)
	cta_row.add_child(_sell_btn)

	_status_label = Label.new()
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.add_theme_font_size_override("font_size", 13)
	_status_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	act_vbox.add_child(_status_label)


func _make_step_button(label_txt: String, delta: int) -> Button:
	var btn := Button.new()
	btn.text = label_txt
	btn.custom_minimum_size = Vector2(40, 32)
	btn.add_theme_font_size_override("font_size", 13)
	_themes.style_secondary_button(btn)
	btn.pressed.connect(_on_step_pressed.bind(delta))
	return btn


func _make_soft_card_style(selected: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.92, 0.88, 0.80, 1.0) if selected else _assets.color_of("good_slot_bg")
	sb.border_color = _assets.color_of("bronze_gold") if selected else _assets.color_of("good_slot_border")
	var bw: int = 2 if selected else 1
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


func _make_action_panel_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.95, 0.92, 0.86, 1.0)
	sb.border_color = _assets.color_of("bronze_gold")
	sb.border_width_left = 2
	sb.border_width_top = 2
	sb.border_width_right = 2
	sb.border_width_bottom = 2
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb


func _make_slot_frame_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = _assets.color_of("good_slot_bg")
	sb.border_color = _assets.color_of("good_slot_border")
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 3
	sb.corner_radius_top_right = 3
	sb.corner_radius_bottom_left = 3
	sb.corner_radius_bottom_right = 3
	sb.content_margin_left = 2
	sb.content_margin_right = 2
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	return sb


func refresh(city_id: String, fleet: Fleet.FleetInstance) -> void:
	_city_id = city_id
	_fleet = fleet
	if _session == null or _city_id.is_empty():
		return
	_rows_cache = _session.get_port_trade_rows(_city_id, _fleet)
	if _selected_good_id.is_empty() and not _rows_cache.is_empty():
		_selected_good_id = String((_rows_cache[0] as Dictionary)["good_id"])
	_update_fleet_cap_header()
	_rebuild_rows()
	_refresh_action_bar()


func select_good(good_id: String) -> void:
	_selected_good_id = good_id
	_rebuild_rows()
	_refresh_action_bar()


func set_qty_units(units: int) -> void:
	_qty_units = maxi(1, units)
	if _qty_edit != null:
		_qty_edit.text = str(_qty_units)
	_refresh_action_bar()


func qty_units() -> int:
	return _qty_units


func selected_good_id() -> String:
	return _selected_good_id


func get_row_count() -> int:
	return _rows_cache.size()


func listed_good_ids() -> PackedStringArray:
	var ids: Array = []
	for r_v in _rows_cache:
		ids.append(String((r_v as Dictionary)["good_id"]))
	return PackedStringArray(ids)


func last_status_message() -> String:
	return _last_status_msg


func _update_fleet_cap_header() -> void:
	if _fleet == null:
		_fleet_cap_label.text = "本港無停泊之我方船隊 — 目前為唯讀查價模式"
		_fleet_cap_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		return
	var now_tick: int = _session.world().current_tick()
	var used_txt: String = _session.format_frac_decimal(_session.fleet_used_cargo_space_big(_fleet), 1)
	var total_txt: String = _session.format_frac_decimal(_fleet.total_cargo_capacity, 1)
	var rem_txt: String = _session.format_frac_decimal(_session.fleet_remaining_cargo_space_big(_fleet), 1)
	if _fleet.is_repairing(now_tick):
		var rem_t: int = maxi(0, _fleet.repair_complete_tick - now_tick)
		_fleet_cap_label.text = "當前船隊 %s 進塢維修中（尚餘 %s） · 艙容 %s / %s" % [
			_fleet.fleet_id, _session.format_ticks_duration(rem_t), used_txt, total_txt
		]
		_fleet_cap_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
	else:
		_fleet_cap_label.text = "停泊船隊：%s · 已載 %s / %s（餘艙 %s）" % [
			_fleet.fleet_id, used_txt, total_txt, rem_txt
		]
		_fleet_cap_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))


func _clear_children(container: Node) -> void:
	for idx in range(container.get_child_count() - 1, -1, -1):
		var ch: Node = container.get_child(idx)
		container.remove_child(ch)
		ch.free()


func _rebuild_rows() -> void:
	_clear_children(_rows_box)
	var is_tradeable: bool = _can_fleet_trade()
	for r_v in _rows_cache:
		var r: Dictionary = r_v
		var gid: String = String(r["good_id"])
		var is_sel: bool = (gid == _selected_good_id)

		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", _make_soft_card_style(is_sel))
		_rows_box.add_child(card)

		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 8)
		card.add_child(hbox)

		var slot := PanelContainer.new()
		slot.custom_minimum_size = Vector2(ICON_SLOT_SIZE, ICON_SLOT_SIZE)
		slot.add_theme_stylebox_override("panel", _make_slot_frame_style())
		hbox.add_child(slot)

		var icon_rect := TextureRect.new()
		icon_rect.custom_minimum_size = Vector2(ICON_INNER_SIZE, ICON_INNER_SIZE)
		icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon_rect.texture = _assets.get_good_texture(gid)
		slot.add_child(icon_rect)

		var info_col := VBoxContainer.new()
		info_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info_col.add_theme_constant_override("separation", 2)
		hbox.add_child(info_col)

		var top_line := HBoxContainer.new()
		top_line.add_theme_constant_override("separation", 6)
		info_col.add_child(top_line)

		var name_lbl := Label.new()
		var spec_mark: String = " ★" if bool(r["is_specialty"]) else ""
		name_lbl.text = "%s%s" % [String(r["name_zh"]), spec_mark]
		name_lbl.add_theme_font_override("font", _themes.bold_font())
		name_lbl.add_theme_font_size_override("font_size", 15)
		name_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		top_line.add_child(name_lbl)

		var band: int = int(r["band"])
		var band_lbl := Label.new()
		var band_idx: int = clampi(band, 0, BAND_LABELS.size() - 1)
		band_lbl.text = "[%d %s]" % [band, BAND_LABELS[band_idx]]
		band_lbl.add_theme_font_size_override("font_size", 13)
		band_lbl.add_theme_color_override("font_color", _assets.color_of("band_%d" % band_idx))
		top_line.add_child(band_lbl)

		var stock_lbl := Label.new()
		stock_lbl.text = "庫 %s" % _session.format_qty_raw(int(r["stock_raw"]), 0)
		stock_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		stock_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		stock_lbl.add_theme_font_size_override("font_size", 13)
		stock_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_themes.apply_numeric_font(stock_lbl)
		top_line.add_child(stock_lbl)

		var price_line := HBoxContainer.new()
		price_line.add_theme_constant_override("separation", 8)
		info_col.add_child(price_line)

		var mkt_lbl := Label.new()
		mkt_lbl.text = "市價 %s" % _session.format_frac_decimal(r["normal_price_if"], PRICE_DECIMALS)
		mkt_lbl.add_theme_font_size_override("font_size", 13)
		mkt_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		_themes.apply_numeric_font(mkt_lbl)
		price_line.add_child(mkt_lbl)

		var urg_lbl := Label.new()
		var u_qty: int = int(r["urgent_qty_raw"])
		if u_qty > 0 and r["urgent_top_price"] != null:
			urg_lbl.text = "急單 %s ×%s" % [
				_session.format_frac_decimal(r["urgent_top_price"], PRICE_DECIMALS),
				_session.format_qty_raw(u_qty, 0),
			]
			urg_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green"))
		else:
			urg_lbl.text = "急單 -"
			urg_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		urg_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		urg_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		urg_lbl.add_theme_font_size_override("font_size", 13)
		_themes.apply_numeric_font(urg_lbl)
		price_line.add_child(urg_lbl)

		var held_raw: int = int(r["held_qty_raw"])
		if held_raw > 0:
			var held_lbl := Label.new()
			held_lbl.text = "船艙持有：%s（均本 %s 兩）" % [
				_session.format_qty_raw(held_raw),
				_session.format_frac_decimal(r["held_avg_cost_if"], PRICE_DECIMALS),
			]
			held_lbl.add_theme_font_size_override("font_size", 12)
			held_lbl.add_theme_color_override("font_color", _assets.color_of("bronze_gold"))
			_themes.apply_numeric_font(held_lbl)
			info_col.add_child(held_lbl)

		var btn_col := VBoxContainer.new()
		btn_col.add_theme_constant_override("separation", 4)
		hbox.add_child(btn_col)

		var pick_btn := Button.new()
		pick_btn.text = "已選" if is_sel else "選取"
		pick_btn.custom_minimum_size = Vector2(54, 28)
		pick_btn.add_theme_font_size_override("font_size", 12)
		if is_sel:
			_themes.style_primary_button(pick_btn)
		else:
			_themes.style_secondary_button(pick_btn)
		pick_btn.pressed.connect(_on_row_select_deferred.bind(gid))
		btn_col.add_child(pick_btn)

		if held_raw > 0:
			var qs_btn := Button.new()
			qs_btn.text = "全賣"
			qs_btn.custom_minimum_size = Vector2(54, 26)
			qs_btn.add_theme_font_size_override("font_size", 12)
			qs_btn.disabled = not is_tradeable
			_themes.style_secondary_button(qs_btn)
			qs_btn.pressed.connect(_on_row_sell_all_deferred.bind(gid))
			btn_col.add_child(qs_btn)


func _on_row_select_deferred(good_id: String) -> void:
	call_deferred("select_good", good_id)


func _on_row_sell_all_deferred(good_id: String) -> void:
	call_deferred("execute_sell_all_held", good_id)


func _can_fleet_trade() -> bool:
	if _session == null or _fleet == null:
		return false
	if _fleet.status != Fleet.STATUS_DOCKED or String(_fleet.current_port_id) != _city_id:
		return false
	return not _fleet.is_repairing(_session.world().current_tick())


func _find_row(good_id: String) -> Dictionary:
	for r_v in _rows_cache:
		var r: Dictionary = r_v
		if String(r["good_id"]) == good_id:
			return r
	return {}


func _refresh_action_bar() -> void:
	if _selected_good_id.is_empty():
		_selected_good_label.text = "未選取貨物"
		_buy_preview_label.text = ""
		_sell_preview_label.text = ""
		_buy_btn.disabled = true
		_sell_btn.disabled = true
		return

	var row: Dictionary = _find_row(_selected_good_id)
	var name_zh: String = String(row.get("name_zh", _session.good_name_zh(_selected_good_id)))
	var sp_txt: String = _session.format_frac_decimal(_session.good_cargo_space(_selected_good_id), 1)
	_selected_good_label.text = "%s（單件佔艙 %s）" % [name_zh, sp_txt]
	if _qty_edit != null and _qty_edit.text.to_int() != _qty_units:
		_qty_edit.text = str(_qty_units)

	var tradeable: bool = _can_fleet_trade()
	var max_buy: int = _session.compute_max_buy_units(_fleet, _city_id, _selected_good_id) if tradeable else 0
	_max_buy_btn.text = "最大買(%d)" % max_buy
	_max_buy_btn.disabled = not tradeable or max_buy <= 0

	var qs: int = _session.qty_scale()
	var held_raw: int = _fleet.cargo_hold.quantity_of(_selected_good_id) if _fleet != null else 0
	var held_units_ceil: int = (held_raw + qs - 1) / qs if held_raw > 0 else 0
	_all_held_btn.text = "全艙(%d)" % held_units_ceil
	_all_held_btn.disabled = not tradeable or held_raw <= 0

	var bp: Dictionary = _session.preview_buy(_city_id, _selected_good_id, _qty_units)
	if bool(bp.get("ok", false)):
		var total_pay: int = int(bp["total_cost_raw"])
		var can_afford: bool = total_pay <= _session.player_silver_raw()
		var can_fit: bool = _qty_units <= (_session.max_fleet_buy_units_by_space(_fleet, _selected_good_id) if _fleet != null else 0)
		_buy_preview_label.text = "買入試算：%s 兩（貨款 %s ＋ 稅 %s）" % [
			_session.format_money_raw(total_pay),
			_session.format_money_raw(int(bp["trade_amount_raw"])),
			_session.format_money_raw(int(bp["tax_amount_raw"])),
		]
		var buy_ok: bool = tradeable and can_afford and can_fit
		_buy_btn.disabled = not buy_ok
		if not tradeable:
			_buy_preview_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		elif not can_afford or not can_fit:
			_buy_preview_label.text += "［餘額或艙位不足］"
			_buy_preview_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		else:
			_buy_preview_label.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	else:
		_buy_preview_label.text = "買入試算：%s" % String(bp.get("error", ""))
		_buy_preview_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
		_buy_btn.disabled = true

	if _fleet != null and held_raw > 0:
		var req_sell_raw: int = mini(_qty_units * qs, held_raw)
		var sp: Dictionary = _session.preview_unified_sell(_city_id, _fleet, _selected_good_id, req_sell_raw)
		if bool(sp.get("ok", false)):
			var profit_raw: int = int(sp["est_profit_raw"])
			_sell_preview_label.text = "統銷試算（%s）：淨入 %s 兩［急單 %s＋市 %s，毛利 %s］" % [
				_session.format_qty_raw(int(sp["qty_raw"])),
				_session.format_money_raw(int(sp["net_cash_raw"])),
				_session.format_qty_raw(int(sp["urgent_qty_raw"])),
				_session.format_qty_raw(int(sp["market_qty_raw"])),
				_session.format_signed_money_raw(profit_raw),
			]
			var p_col: Color = _assets.color_of("profit_green") if profit_raw >= 0 else _assets.color_of("loss_red")
			_sell_preview_label.add_theme_color_override("font_color", p_col)
			_sell_btn.disabled = not tradeable
		else:
			_sell_preview_label.text = "統銷試算：%s" % String(sp.get("error", ""))
			_sell_preview_label.add_theme_color_override("font_color", _assets.color_of("loss_red"))
			_sell_btn.disabled = true
	else:
		_sell_preview_label.text = "統銷試算：當前船艙未持有 %s" % name_zh
		_sell_preview_label.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_sell_btn.disabled = true


func _on_step_pressed(delta: int) -> void:
	set_qty_units(_qty_units + delta)


func _on_qty_text_committed(new_text: String) -> void:
	if new_text.strip_edges().is_valid_int():
		set_qty_units(new_text.strip_edges().to_int())
	else:
		_qty_edit.text = str(_qty_units)


func _on_qty_focus_exited() -> void:
	_on_qty_text_committed(_qty_edit.text)


func _on_max_buy_pressed() -> void:
	if _fleet == null or _selected_good_id.is_empty():
		return
	var max_u: int = _session.compute_max_buy_units(_fleet, _city_id, _selected_good_id)
	if max_u > 0:
		set_qty_units(max_u)


func _on_all_held_pressed() -> void:
	if _fleet == null or _selected_good_id.is_empty():
		return
	var held_raw: int = _fleet.cargo_hold.quantity_of(_selected_good_id)
	var qs: int = _session.qty_scale()
	if held_raw > 0:
		set_qty_units((held_raw + qs - 1) / qs)


func _on_buy_pressed() -> void:
	execute_buy_selected()


func _on_sell_pressed() -> void:
	execute_sell_selected()


func _set_status(msg: String, is_ok: bool) -> void:
	_last_status_msg = msg
	if _status_label != null:
		_status_label.text = msg
		_status_label.add_theme_color_override(
			"font_color",
			_assets.color_of("profit_green") if is_ok else _assets.color_of("loss_red")
		)


func execute_buy_selected() -> Dictionary:
	if not _can_fleet_trade() or _selected_good_id.is_empty():
		_set_status("目前不可執行買入操作", false)
		return {"ok": false, "error": _last_status_msg}
	var qty_raw_val: int = _qty_units * _session.qty_scale()
	var res: Dictionary = _session.world().player_buy_for_fleet(_fleet.fleet_id, _selected_good_id, qty_raw_val)
	if not bool(res.get("ok", false)):
		var err_msg: String = "買入失敗：%s" % String(res.get("error", "Unknown"))
		_set_status(err_msg, false)
		return res
	var q_info: Dictionary = (res["receipt"] as Dictionary)["quote"]
	var paid_raw: int = -int(q_info["net_cash_delta_raw"])
	var ok_msg: String = "已買入 %s %s，支出 %s 兩" % [
		_session.good_name_zh(_selected_good_id),
		_session.format_qty_raw(qty_raw_val),
		_session.format_money_raw(paid_raw),
	]
	_set_status(ok_msg, true)
	action_executed.emit(ok_msg)
	return res


func execute_sell_selected() -> Dictionary:
	if not _can_fleet_trade() or _selected_good_id.is_empty():
		_set_status("目前不可執行賣出操作", false)
		return {"ok": false, "error": _last_status_msg}
	var held_raw: int = _fleet.cargo_hold.quantity_of(_selected_good_id)
	var sell_raw: int = mini(_qty_units * _session.qty_scale(), held_raw)
	if sell_raw <= 0:
		_set_status("船艙未持有此貨物", false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().sell_fleet_cargo_at_port(_fleet.fleet_id, _selected_good_id, sell_raw)
	if not bool(res.get("ok", false)):
		var err_msg: String = "統銷失敗：%s" % String(res.get("error", "Unknown"))
		_set_status(err_msg, false)
		return res
	var net_raw: int = int(res.get("total_net_cash_delta_raw", 0))
	var sold_raw: int = int(res.get("total_sold_qty_raw", 0))
	var ok_msg: String = "已統銷 %s %s，淨收 %s 兩" % [
		_session.good_name_zh(_selected_good_id),
		_session.format_qty_raw(sold_raw),
		_session.format_money_raw(net_raw),
	]
	_set_status(ok_msg, true)
	action_executed.emit(ok_msg)
	return res


func execute_sell_all_held(good_id: String = "") -> Dictionary:
	var target_gid: String = good_id if not good_id.is_empty() else _selected_good_id
	if not _can_fleet_trade() or target_gid.is_empty():
		_set_status("目前不可執行全賣操作", false)
		return {"ok": false, "error": _last_status_msg}
	var held_raw: int = _fleet.cargo_hold.quantity_of(target_gid)
	if held_raw <= 0:
		_set_status("船艙未持有 %s" % _session.good_name_zh(target_gid), false)
		return {"ok": false, "error": _last_status_msg}
	var res: Dictionary = _session.world().sell_fleet_cargo_at_port(_fleet.fleet_id, target_gid, held_raw)
	if not bool(res.get("ok", false)):
		var err_msg: String = "全賣失敗：%s" % String(res.get("error", "Unknown"))
		_set_status(err_msg, false)
		return res
	var net_raw: int = int(res.get("total_net_cash_delta_raw", 0))
	var ok_msg: String = "已全賣 %s %s，淨收 %s 兩" % [
		_session.good_name_zh(target_gid),
		_session.format_qty_raw(int(res.get("total_sold_qty_raw", 0))),
		_session.format_money_raw(net_raw),
	]
	_set_status(ok_msg, true)
	action_executed.emit(ok_msg)
	return res
