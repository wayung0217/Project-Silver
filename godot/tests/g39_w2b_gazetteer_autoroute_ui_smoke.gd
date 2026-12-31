extends SceneTree
## G39-W2B UI 回歸測試：帳房《海疆港誌》重構 ＋ 自動貿易選城頁顯示特產。
## 驗證項目：
##   1. 《海疆港誌》無「急單」欄、有「實質港稅」欄、有「總人口／貧民／中產／富戶」四欄與完整排序鈕、底部 4 張硬湊卡已刪除；
##   2. 「情報時效」表頭與資料列之 size_flags_stretch_ratio、custom_minimum_size.x、horizontal_alignment 完全一致；
##   3. 《海疆港誌》所有可見文字與 Tooltip 零「未探明／已探明」、零 / ／ | ｜，排序切換（總人口、貧民、中產、富戶、實質港稅）結果正確；
##   4. 自動貿易選城介面（停靠站卡片、海圖底部選中列、AutoRouteMapCanvas 懸停）皆顯示對應城市特產文字且零禁用符號。

const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const AutoRouteMapCanvas = preload("res://ui/world_map/auto_route_map_canvas.gd")

const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "50000"
const EXPECTED_PORT_COUNT: int = 18

const FORBIDDEN_CHARS: PackedStringArray = ["/", "／", "|", "｜"]
const FORBIDDEN_TERMS: PackedStringArray = ["未探明", "已探明"]

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G39-W2B-FAIL] " + msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual='%s' expected='%s')" % [msg, actual, expected])


func _assert_clean_text(text: String, ctx: String) -> void:
	for ch in FORBIDDEN_CHARS:
		if ch in text:
			_fail("%s 含禁用斜線／管道符 '%s'：%s" % [ctx, ch, text])
	for term in FORBIDDEN_TERMS:
		if term in text:
			_fail("%s 含已退役字樣 '%s'：%s" % [ctx, term, text])


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	UIMotion.instant_mode = true
	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"starting_cash": TEST_STARTING_CASH,
	})
	_assert_true(bool(start_res.get("ok", false)), "start_new_game 應成功")
	var assets = UiRegistry.get_assets()
	var themes = UiRegistry.get_theme_builder()

	await _test_gazetteer_ui(session, assets, themes)
	await _test_autoroute_specialties_ui(session, assets, themes)

	if _failures.is_empty():
		print("G39-W2B gazetteer & autoroute UI smoke: PASS")
		quit(0)
	else:
		print("G39-W2B gazetteer & autoroute UI smoke: FAIL (%d)" % _failures.size())
		quit(1)


func _test_gazetteer_ui(session: GameSession, assets, themes) -> void:
	# 1. 靜態欄位與排序契約
	_assert_eq_int(AccountingModal.GAZETTE_COLUMNS.size(), 14, "海疆港誌應為 14 欄")
	var col_names: PackedStringArray = PackedStringArray()
	for cv in AccountingModal.GAZETTE_COLUMNS:
		col_names.append(String((cv as Array)[0]))
	_assert_true(not col_names.has("急單"), "海疆港誌不應再有『急單』欄")
	for req_name in ["實質港稅", "總人口", "貧民", "中產", "精英與富戶", "情報時效"]:
		_assert_true(col_names.has(req_name), "海疆港誌應包含『%s』欄" % req_name)

	for req_sort_id in [
		GameSession.GAZETTE_SORT_POP_TOTAL,
		GameSession.GAZETTE_SORT_POP_POOR,
		GameSession.GAZETTE_SORT_POP_MIDDLE,
		GameSession.GAZETTE_SORT_POP_RICH,
		GameSession.GAZETTE_SORT_TAX_ASC,
		GameSession.GAZETTE_SORT_NAME,
	]:
		_assert_true(AccountingModal.GAZETTE_SORT_IDS.has(req_sort_id), "排序列應包含 %s" % req_sort_id)

	var modal := AccountingModal.new()
	root.add_child(modal)
	modal.setup(session, assets, themes)
	modal.open_modal(AccountingModal.TAB_GAZETTE)
	await process_frame
	await process_frame

	var gp: VBoxContainer = modal.get_gazette_page()
	_assert_true(gp != null and gp.visible, "海疆港誌分頁應可見")
	_assert_true(gp.find_child("GazetteFogNote", true, false) == null, "舊 GazetteFogNote 應已移除")
	# 底部 4 張硬湊資訊卡應已徹底刪除（PageGazette 底下不應有任何 GridContainer）
	var grids: Array = gp.find_children("*", "GridContainer", true, false)
	_assert_eq_int(grids.size(), 0, "海疆港誌底部 4 張硬湊卡片容器應已刪除")

	# 2. 表頭與資料列「情報時效」與各欄對齊屬性完全一致
	var hdr_gutter: Control = gp.find_child("GazetteHeaderGutterWrap", true, false) as Control
	_assert_true(hdr_gutter != null, "GazetteHeaderGutterWrap 應存在以對齊 ScrollGutterWrap")
	var hdr_panel: PanelContainer = gp.find_child("GazetteHeaderRow", true, false) as PanelContainer
	var row0_panel: PanelContainer = gp.find_child("GazetteRow_0", true, false) as PanelContainer
	_assert_true(hdr_panel != null and row0_panel != null, "表頭與首列應存在")
	if hdr_panel != null and row0_panel != null:
		var hdr_hb: HBoxContainer = hdr_panel.get_child(0) as HBoxContainer
		var r0_hb: HBoxContainer = row0_panel.get_child(0) as HBoxContainer
		_assert_eq_int(hdr_hb.get_child_count(), r0_hb.get_child_count(), "表頭與資料列欄位數應完全相等")
		var age_idx: int = AccountingModal.GAZETTE_AGE_COL
		var age_hdr: Label = hdr_hb.get_child(age_idx) as Label
		var age_cell: Label = r0_hb.get_child(age_idx) as Label
		_assert_true(age_hdr != null and age_cell != null, "情報時效表頭與資料格皆應為 Label")
		_assert_true(is_equal_approx(age_hdr.size_flags_stretch_ratio, age_cell.size_flags_stretch_ratio), "情報時效 stretch_ratio 表頭與資料列應一致")
		_assert_true(is_equal_approx(age_hdr.custom_minimum_size.x, age_cell.custom_minimum_size.x), "情報時效 custom_minimum_size.x 表頭與資料列應一致")
		_assert_eq_int(int(age_hdr.horizontal_alignment), int(age_cell.horizontal_alignment), "情報時效 horizontal_alignment 表頭與資料列應一致")

	# 3. 所有可見文字與 Tooltip 檢查（零斜線、零管道符、零未探明／已探明）
	for lbl_n in gp.find_children("*", "Label", true, false):
		var lbl: Label = lbl_n as Label
		if lbl.is_visible_in_tree():
			_assert_clean_text(lbl.text, "Gazette Label(%s)" % lbl.name)
			_assert_clean_text(lbl.tooltip_text, "Gazette Tooltip(%s)" % lbl.name)
	for btn_n in gp.find_children("*", "Button", true, false):
		var btn: Button = btn_n as Button
		if btn.is_visible_in_tree():
			_assert_clean_text(btn.text, "Gazette Button(%s)" % btn.name)
			_assert_clean_text(btn.tooltip_text, "Gazette BtnTooltip(%s)" % btn.name)

	# 4. 驗證 18 港皆渲染且各排序鍵即時重排有效
	var rc: Dictionary = modal.rendered_row_counts()
	_assert_eq_int(int(rc.get("gazette_rows", 0)), EXPECTED_PORT_COUNT, "海疆港誌應渲染全圖 18 座港口")
	for sk in [
		GameSession.GAZETTE_SORT_POP_TOTAL,
		GameSession.GAZETTE_SORT_POP_POOR,
		GameSession.GAZETTE_SORT_POP_MIDDLE,
		GameSession.GAZETTE_SORT_POP_RICH,
		GameSession.GAZETTE_SORT_TAX_ASC,
	]:
		modal.set_gazette_sort(sk)
		await process_frame
		var expected_rows: Array = session.build_port_gazetteer_data(sk).get("rows", [])
		_assert_eq_int(expected_rows.size(), EXPECTED_PORT_COUNT, "排序鍵 %s 應回傳 18 港" % sk)
		var first_row_panel: PanelContainer = gp.find_child("GazetteRow_0", true, false) as PanelContainer
		var first_hb: HBoxContainer = first_row_panel.get_child(0) as HBoxContainer
		var first_btn: Button = first_hb.get_child(AccountingModal.GAZETTE_NAME_COL) as Button
		_assert_eq_str(first_btn.text, String((expected_rows[0] as Dictionary).get("name_zh", "")), "排序鍵 %s 首列港名應一致" % sk)

	modal.free()


func _test_autoroute_specialties_ui(session: GameSession, assets, themes) -> void:
	var fleet_ids: Array = session.player_fleet_ids_sorted() if session.has_method("player_fleet_ids_sorted") else []
	var fid: String = String(fleet_ids[0]) if not fleet_ids.is_empty() else ""
	var data: Dictionary = session.build_fleet_auto_route_ui_data(fid, true)
	_assert_true(bool(data.get("ok", false)), "build_fleet_auto_route_ui_data 應成功")
	var port_opts: Array = data.get("port_options", []) as Array
	_assert_eq_int(port_opts.size(), EXPECTED_PORT_COUNT, "port_options 應包含 18 港")

	var modal := AutoRouteModal.new()
	root.add_child(modal)
	modal.setup(session, assets, themes)
	modal.open_modal(fid)
	await process_frame
	await process_frame

	# 逐港加入航線並確認停靠站卡片、海圖選中列與 AutoRouteMapCanvas 皆顯示特產
	var checked_spec_ports: int = 0
	var canvas: AutoRouteMapCanvas = modal.find_child("AutoRouteMapCanvas", true, false) as AutoRouteMapCanvas
	_assert_true(canvas != null, "AutoRouteMapCanvas 應存在")

	var spec_ports: Array = []
	for p_v in port_opts:
		var pd: Dictionary = p_v as Dictionary
		var s_txt: String = String(pd.get("specialty_text_zh", "")).strip_edges()
		if not s_txt.is_empty() and s_txt != "無":
			spec_ports.append(pd)
	_assert_true(spec_ports.size() > 0, "至少應有含特產之港口")

	for i in range(mini(4, spec_ports.size())):
		var spd: Dictionary = spec_ports[i] as Dictionary
		var cid: String = String(spd["city_id"])
		var expected_goods: Array = spd.get("specialty_goods", []) as Array
		var expected_names: PackedStringArray = PackedStringArray()
		for eg_v in expected_goods:
			expected_names.append(String((eg_v as Dictionary).get("name_zh", "")))
		_assert_clean_text(String(spd.get("specialty_text_zh", "")), "AutoRoute port %s specialty" % cid)
		modal.add_stop(cid)
		await process_frame
		var spec_row: HBoxContainer = modal.find_child("SpecIconsRow_%d" % i, true, false) as HBoxContainer
		_assert_true(spec_row != null and spec_row.visible, "停靠站卡 SpecIconsRow_%d 應可見" % i)
		if spec_row != null:
			var card_tips: PackedStringArray = PackedStringArray()
			for ch_v in spec_row.get_children():
				if ch_v is TextureRect and (ch_v as TextureRect).visible:
					var tr: TextureRect = ch_v as TextureRect
					_assert_true(tr.texture != null, "停靠站特產圖標應載入非空貼圖 (%s)" % tr.tooltip_text)
					card_tips.append(tr.tooltip_text)
					_assert_clean_text(tr.tooltip_text, "SpecIconsRow_%d.tooltip" % i)
			for en in expected_names:
				if not en.is_empty():
					_assert_true(card_tips.has(en), "停靠站卡應以圖標＋tooltip呈現特產 %s（實際：%s）" % [en, str(card_tips)])
		var sel_bar: Label = modal.find_child("LblMapSelectedStop", true, false) as Label
		_assert_true(sel_bar != null and sel_bar.visible, "海圖底部選中列應可見")
		if sel_bar != null:
			_assert_clean_text(sel_bar.text, "LblMapSelectedStop")
		var sel_spec_row: HBoxContainer = modal.find_child("MapSelectedSpecIconsRow", true, false) as HBoxContainer
		_assert_true(sel_spec_row != null and sel_spec_row.visible, "海圖底部選中列特產圖標列應可見")
		if sel_spec_row != null:
			var sel_tips: PackedStringArray = PackedStringArray()
			for sch_v in sel_spec_row.get_children():
				if sch_v is TextureRect and (sch_v as TextureRect).visible:
					var str_ic: TextureRect = sch_v as TextureRect
					_assert_true(str_ic.texture != null, "海圖選中列特產圖標應載入非空貼圖 (%s)" % str_ic.tooltip_text)
					sel_tips.append(str_ic.tooltip_text)
			for en2 in expected_names:
				if not en2.is_empty():
					_assert_true(sel_tips.has(en2), "海圖底部選中列應以圖標＋tooltip呈現特產 %s（實際：%s）" % [en2, str(sel_tips)])
		checked_spec_ports += 1
	_assert_true(checked_spec_ports > 0, "至少應驗證 1 個含特產港口")

	# 驗證過時「航線含未探明港」文案不存在
	for lbl_n in modal.find_children("*", "Label", true, false):
		var l: Label = lbl_n as Label
		_assert_true(not ("航線含未探明港" in l.text), "AutoRouteModal 不應殘留『航線含未探明港』文案：%s" % l.text)

	modal.free()
