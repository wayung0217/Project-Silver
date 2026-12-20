class_name UIIncomeStatement
extends PanelContainer
## 正規縱向會計損益表組件（G8D）：
## 嚴格依序呈現：營業收入 → 減：貨物成本 → 營業毛利 → 減：營業費用 → 營業淨利，
## 並於下方微幅隔開放置非期間損益結算之參考附註（如「水手日薪：20.00 兩／日」）。
## 契約保護：RowNetProfit 與 RowCrewDailyWage 同屬 IncomeStatementVBox 直接子節點，
## 且 RowNetProfit.get_index() < RowCrewDailyWage.get_index()，全程支援跨 Tick 原地更新。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")

const COL_PROFIT_HEX: String = "#26593C"
const COL_LOSS_HEX: String = "#8E261E"

var _assets: AssetProvider = null
var _vbox: VBoxContainer = null
var _val_revenue: Label = null
var _val_cogs: Label = null
var _val_gross: Label = null
var _row_expenses: HBoxContainer = null
var _val_expenses: Label = null
var _val_net: Label = null
var _note_spacer: Control = null
var _note_divider: UIInkDivider = null
var _row_note: HBoxContainer = null
var _lbl_note_key: Label = null
var _val_note: Label = null
var _exp_breakdown_rows: Array = []


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		show_note: bool = true,
		revenue_label: String = "貿易營收",
		cogs_label: String = "減：貨物成本",
		gross_label: String = "＝ 營業毛利",
		expenses_label: String = "減：營業費用",
		net_label: String = "＝ 營業淨利",
		note_label: String = "附註 · 水手日薪",
		expanded_expenses: bool = false,
		card_tint: Color = Color.WHITE) -> void:
	name = "UIIncomeStatement"
	_assets = assets
	_exp_breakdown_rows.clear()
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_stylebox_override("panel", tb.make_recessed_card_stylebox(10, 8, card_tint))

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()

	_vbox = VBoxContainer.new()
	_vbox.name = "IncomeStatementVBox"
	_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_vbox.add_theme_constant_override("separation", 5 if expanded_expenses else 4)
	add_child(_vbox)

	var ink: Color = assets.color_of("charcoal_ink", Color("#1E1815"))
	var sec_ink: Color = assets.color_of("secondary_ink", Color("#5C4938"))

	var rev_pair: Array = _make_row("RowRevenue", revenue_label, ink, tb, false, 14 if expanded_expenses else 13)
	_val_revenue = rev_pair[1] as Label

	var cogs_pair: Array = _make_row("RowCOGS", cogs_label, sec_ink, tb, false, 14 if expanded_expenses else 13)
	_val_cogs = cogs_pair[1] as Label

	var div_gross := UIInkDivider.new()
	div_gross.name = "DividerGross"
	div_gross.setup(assets, 6, 1)
	_vbox.add_child(div_gross)

	var gross_pair: Array = _make_row("RowGrossProfit", gross_label, ink, tb, true, 14 if expanded_expenses else 13)
	_val_gross = gross_pair[1] as Label

	var exp_pair: Array = _make_row("RowExpenses", expenses_label, sec_ink, tb, false, 14 if expanded_expenses else 13)
	_row_expenses = exp_pair[0] as HBoxContainer
	_val_expenses = exp_pair[1] as Label
	_row_expenses.mouse_filter = Control.MOUSE_FILTER_PASS

	if expanded_expenses:
		# 雙欄各 3 項（共 6 項營業費用細目），避免單一 VBoxContainer 連續超過 3 行 KV
		var exp_hb := HBoxContainer.new()
		exp_hb.name = "ExpenseBreakdownHBox"
		exp_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		exp_hb.add_theme_constant_override("separation", 18)
		_vbox.add_child(exp_hb)

		var col_l := VBoxContainer.new()
		col_l.name = "ExpenseColLeft"
		col_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col_l.add_theme_constant_override("separation", 3)
		exp_hb.add_child(col_l)

		var col_r := VBoxContainer.new()
		col_r.name = "ExpenseColRight"
		col_r.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col_r.add_theme_constant_override("separation", 3)
		exp_hb.add_child(col_r)

		var default_keys: PackedStringArray = [
			"貿易港稅", "水手薪資", "船體修繕",
			"淺港駁船", "工坊工資", "宅地地租",
		]
		for i in range(6):
			var par_col: VBoxContainer = col_l if i < 3 else col_r
			var sub_pair: Array = _make_row_into(par_col, "RowExpItem_%d" % i, "  " + default_keys[i], sec_ink, tb, false, 12)
			_exp_breakdown_rows.append({"key": (sub_pair[0] as HBoxContainer).get_child(0) as Label, "val": sub_pair[1] as Label})

	var div_net := UIInkDivider.new()
	div_net.name = "DividerNet"
	div_net.setup(assets, 6, 2)
	_vbox.add_child(div_net)

	var net_pair: Array = _make_row("RowNetProfit", net_label, ink, tb, true, 15 if expanded_expenses else 14)
	_val_net = net_pair[1] as Label

	_note_spacer = Control.new()
	_note_spacer.name = "SpacerNote"
	_note_spacer.custom_minimum_size = Vector2(0.0, 6.0)
	_note_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_note_spacer.visible = show_note
	_vbox.add_child(_note_spacer)

	_note_divider = UIInkDivider.new()
	_note_divider.name = "DividerNote"
	_note_divider.setup(assets, 6, 1)
	_note_divider.visible = show_note
	_vbox.add_child(_note_divider)

	var note_pair: Array = _make_row("RowCrewDailyWage", note_label, sec_ink, tb, false, 12)
	_row_note = note_pair[0] as HBoxContainer
	_lbl_note_key = _row_note.get_child(0) as Label
	_val_note = note_pair[1] as Label
	_row_note.visible = show_note


func _make_row(
		node_name: String,
		key_txt: String,
		key_color: Color,
		tb: ThemeBuilder,
		is_bold: bool,
		font_px: int) -> Array:
	return _make_row_into(_vbox, node_name, key_txt, key_color, tb, is_bold, font_px)


func _make_row_into(
		parent_box: VBoxContainer,
		node_name: String,
		key_txt: String,
		key_color: Color,
		tb: ThemeBuilder,
		is_bold: bool,
		font_px: int) -> Array:
	var hb := HBoxContainer.new()
	hb.name = node_name
	hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_theme_constant_override("separation", 6)
	parent_box.add_child(hb)

	var kl := Label.new()
	kl.text = key_txt
	kl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	kl.clip_text = true
	kl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	if is_bold:
		kl.add_theme_font_override("font", tb.bold_font())
	kl.add_theme_font_size_override("font_size", font_px)
	kl.add_theme_color_override("font_color", key_color)
	hb.add_child(kl)

	var vl := Label.new()
	vl.text = "0.00 兩"
	vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	vl.add_theme_font_size_override("font_size", font_px)
	if is_bold:
		tb.apply_bold_numeric_font(vl)
	else:
		tb.apply_numeric_font(vl)
	vl.add_theme_color_override("font_color", key_color)
	hb.add_child(vl)
	return [hb, vl]


func update_expense_breakdown(items: Array) -> void:
	for i in range(mini(items.size(), _exp_breakdown_rows.size())):
		var entry: Dictionary = _exp_breakdown_rows[i] as Dictionary
		var item: Dictionary = items[i] as Dictionary
		var kl: Label = entry.get("key", null) as Label
		var vl: Label = entry.get("val", null) as Label
		if kl != null and item.has("label"):
			kl.text = "  " + String(item["label"])
		if vl != null and item.has("value_text"):
			vl.text = String(item["value_text"])


func set_row_labels(
		rev_lbl: String,
		cogs_lbl: String,
		gp_lbl: String,
		opex_lbl: String,
		net_lbl: String) -> void:
	if _vbox == null:
		return
	var pairs: Array = [
		["RowRevenue", rev_lbl],
		["RowCOGS", cogs_lbl],
		["RowGrossProfit", gp_lbl],
		["RowExpenses", opex_lbl],
		["RowNetProfit", net_lbl],
	]
	for p_v in pairs:
		var p: Array = p_v
		var row_n: Node = _vbox.get_node_or_null(String(p[0]))
		if row_n != null and row_n.get_child_count() > 0:
			var kl: Label = row_n.get_child(0) as Label
			if kl != null:
				kl.text = String(p[1])


func update_values(
		revenue_text: String,
		cogs_text: String,
		gross_text: String,
		expenses_text: String,
		expenses_tip: String,
		net_text: String,
		net_sign_int: int,
		note_value_text: String = "",
		gross_sign_int: int = 0) -> void:
	var ink: Color = _assets.color_of("charcoal_ink", Color("#1E1815")) if _assets != null else Color("#1E1815")
	var profit_c: Color = Color(COL_PROFIT_HEX)
	var loss_c: Color = Color(COL_LOSS_HEX)
	if _val_revenue != null:
		_val_revenue.text = revenue_text
	if _val_cogs != null:
		_val_cogs.text = cogs_text
	if _val_gross != null:
		_val_gross.text = gross_text
		_val_gross.add_theme_color_override("font_color", profit_c if gross_sign_int > 0 else (loss_c if gross_sign_int < 0 else ink))
	if _val_expenses != null:
		_val_expenses.text = expenses_text
	if _row_expenses != null:
		_row_expenses.tooltip_text = expenses_tip
	if _val_net != null:
		_val_net.text = net_text
		_val_net.add_theme_color_override("font_color", profit_c if net_sign_int > 0 else (loss_c if net_sign_int < 0 else ink))
	if _val_note != null and not note_value_text.is_empty():
		_val_note.text = note_value_text
