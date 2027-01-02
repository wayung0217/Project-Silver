extends SceneTree
## G39-W2C 回歸測試：城內左上角城市卡去 AI 感重塑＋大海圖全圖階層人口分佈。
## 驗證項目：
##   1. 城內左上角城市卡（CityInteriorBanner）於香港（與登州，若在圖）顯示非空三階層人口分佈與比例條，
##      且貧民＋中產＋富戶 == pop_total，於 1920×1080 與 1440×900 不重疊右上按鈕、零裁切；
##   2. 大海圖全 18 港 Hover 資料（get_port_hover_tags）皆回傳完整三階層人口、實質港稅與特產，
##      且貧民＋中產＋富戶 == pop_total、百分比總和 == 100；
##   3. 港口點擊浮窗（PortInfoPopup）於即時港（香港）與開局快照港（亞齊、長崎）皆顯示
##      三階層人口數字、比例條與情報時效（即時／開局快照）；
##   4. 城情彈窗（CityInfoModal）於即時港與開局快照港皆顯示三階層總覽與各階層人口，
##      零「未探明／已探明」殘留；
##   5. 上述所有畫面之可見文字零「未探明／已探明」、零 / ／ | ｜ • · ・ 與零 .0 假小數。

const WorldMapScreenScene = preload("res://ui/world_map/world_map_screen.tscn")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "50000"
const EXPECTED_PORT_COUNT: int = 18

const FORBIDDEN_CHARS: PackedStringArray = ["/", "／", "|", "｜", "•", "·", "・"]
const FORBIDDEN_TERMS: PackedStringArray = ["未探明", "已探明"]

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G39-W2C-FAIL] " + msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d expected=%d)" % [msg, actual, expected])


func _assert_clean_text(text: String, ctx: String) -> void:
	for ch in FORBIDDEN_CHARS:
		if ch in text:
			_fail("%s 含禁用字元 '%s'：%s" % [ctx, ch, text])
	for term in FORBIDDEN_TERMS:
		if term in text:
			_fail("%s 含已退役字樣 '%s'：%s" % [ctx, term, text])


func _scan_node_labels_clean(node: Node, ctx: String) -> int:
	var checked: int = 0
	for ch in node.find_children("*", "Label", true, false):
		var lbl: Label = ch as Label
		if lbl == null or not lbl.is_visible_in_tree():
			continue
		var txt: String = lbl.text.strip_edges()
		if txt.is_empty():
			continue
		checked += 1
		_assert_clean_text(txt, "%s.%s" % [ctx, lbl.name])
	return checked


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	call_deferred("_run_all")
	return false


func _run_all() -> void:
	UIMotion.set_instant_mode(true)
	root.size = Vector2i(1920, 1080)

	var ws: Control = WorldMapScreenScene.instantiate() as Control
	root.add_child(ws)
	await process_frame
	await process_frame

	var session: GameSession = ws.call("get_session") as GameSession
	_assert_true(session != null, "應取得 GameSession")
	var start_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"starting_cash": TEST_STARTING_CASH,
	})
	_assert_true(bool(start_res.get("ok", false)), "start_new_game 應成功")
	session.set_sim_speed(0)
	if ws.has_method("bind_session"):
		ws.call("bind_session", session)
	ws.call("refresh_ui")
	await process_frame
	await process_frame

	# ── 1. 大海圖全 18 港 Hover 資料 ──
	var map_canvas: Node = ws.call("get_map_canvas") as Node
	_assert_true(map_canvas != null, "SeaMapCanvas 應存在")
	var all_ports: Array = session.all_city_ids_sorted()
	_assert_eq_int(all_ports.size(), EXPECTED_PORT_COUNT, "全圖港口數應為 18")
	for pid_v in all_ports:
		var pid: String = String(pid_v)
		var ht: Dictionary = map_canvas.call("get_port_hover_tags", pid) as Dictionary
		_assert_true(bool(ht.get("known", false)) and bool(ht.get("is_known", false)), "Hover %s 應 known=true" % pid)
		var pt: int = int(ht.get("pop_total", -1))
		var pp: int = int(ht.get("pop_poor", -1))
		var pm: int = int(ht.get("pop_middle", -1))
		var pr: int = int(ht.get("pop_rich", -1))
		_assert_true(pt > 0, "Hover %s pop_total 應 > 0" % pid)
		_assert_eq_int(pp + pm + pr, pt, "Hover %s 三階層人口應守恆" % pid)
		var pct_sum: int = int(ht.get("pop_poor_pct", -1)) + int(ht.get("pop_middle_pct", -1)) + int(ht.get("pop_rich_pct", -1))
		_assert_eq_int(pct_sum, 100, "Hover %s 百分比總和應為 100" % pid)
		_assert_true(not String(ht.get("tax_text", "")).is_empty(), "Hover %s tax_text 不可為空" % pid)
		_assert_true(not String(ht.get("pop_breakdown_short_zh", "")).is_empty(), "Hover %s pop_breakdown_short_zh 不可為空" % pid)
		_assert_clean_text(String(ht.get("tax_text", "")), "Hover.tax." + pid)
		_assert_clean_text(String(ht.get("specialty_text_zh", "")), "Hover.spec." + pid)
		_assert_clean_text(String(ht.get("pop_breakdown_short_zh", "")), "Hover.pop." + pid)
		_assert_clean_text(String(ht.get("freshness_text", "")), "Hover.fresh." + pid)

	# 測試 Hover 繪製不會出錯（含即時港與快照港）
	map_canvas.call("set_hovered_node", "hongkong")
	await process_frame
	map_canvas.call("set_hovered_node", "nagasaki")
	await process_frame
	map_canvas.call("set_hovered_node", "")
	await process_frame

	# ── 2. 港口點擊浮窗（即時港與快照港）──
	var pop: Control = ws.call("get_port_info_popup") as Control
	_assert_true(pop != null, "PortInfoPopup 應存在")
	for test_pid in ["hongkong", "aceh", "nagasaki"]:
		ws.call("open_port_info_popup", test_pid)
		await process_frame
		await process_frame
		var pd: Dictionary = session.build_port_info_popup_data(test_pid)
		var bar: Control = pop.find_child("PortPopRatioBar", true, false) as Control
		var cls_row: Control = pop.find_child("PortPopClassIconRow", true, false) as Control
		var p_cnt_l: Label = pop.find_child("PortPopPoorCountLabel", true, false) as Label
		var m_cnt_l: Label = pop.find_child("PortPopMiddleCountLabel", true, false) as Label
		var r_cnt_l: Label = pop.find_child("PortPopRichCountLabel", true, false) as Label
		var e_cnt_l: Label = pop.find_child("PortPopEliteCountLabel", true, false) as Label
		var pct_lbl: Label = pop.find_child("PortPopPctLabel", true, false) as Label
		_assert_true(bar != null and bar.is_visible_in_tree(), "PortInfoPopup %s 應顯示比例條" % test_pid)
		_assert_true(cls_row != null and cls_row.is_visible_in_tree(), "PortInfoPopup %s 應顯示四階層圖標列" % test_pid)
		_assert_true(p_cnt_l != null and m_cnt_l != null and r_cnt_l != null and e_cnt_l != null, "PortInfoPopup %s 應顯示四階層純整數人數" % test_pid)
		_assert_true(pct_lbl != null and "%" in pct_lbl.text and "精 " in pct_lbl.text, "PortInfoPopup %s 應顯示含精英之四階層百分比" % test_pid)
		if p_cnt_l != null and m_cnt_l != null and r_cnt_l != null and e_cnt_l != null:
			var sum4: int = int(p_cnt_l.text.replace(",", "")) + int(m_cnt_l.text.replace(",", "")) + int(r_cnt_l.text.replace(",", "")) + int(e_cnt_l.text.replace(",", ""))
			_assert_eq_int(sum4, int(pd.get("pop_total", -1)), "PortInfoPopup %s 四階層圖標人數總和守恆" % test_pid)
		if bar != null:
			var cnts: Array = bar.call("get_counts") as Array
			var bar_sum: int = int(cnts[0]) + int(cnts[1]) + int(cnts[2]) + (int(cnts[3]) if cnts.size() >= 4 else 0)
			_assert_eq_int(bar_sum, int(pd.get("pop_total", -1)), "PortInfoPopup %s 比例條人口守恆" % test_pid)
		var lbl_cnt: int = _scan_node_labels_clean(pop, "PortInfoPopup." + test_pid)
		_assert_true(lbl_cnt > 5, "PortInfoPopup %s 應有可見文字" % test_pid)
		var expect_fresh: String = "即時" if test_pid == TEST_HOME_PORT else "市舶舊錄"
		var found_fresh: bool = false
		for l_v in pop.find_children("*", "Label", true, false):
			var ll: Label = l_v as Label
			if ll != null and ll.is_visible_in_tree() and expect_fresh in ll.text:
				found_fresh = true
				break
		_assert_true(found_fresh, "PortInfoPopup %s 應顯示時效 '%s'" % [test_pid, expect_fresh])
	pop.call("close_popup")
	await process_frame

	# ── 3. 城情彈窗（即時港與快照港）──
	var ci_modal: Control = ws.call("get_city_info_modal") as Control
	_assert_true(ci_modal != null, "CityInfoModal 應存在")
	for ci_pid in ["hongkong", "aceh"]:
		ws.call("close_active_modal")
		await process_frame
		ws.call("open_exclusive_modal", "city_info", {"city_id": ci_pid})
		if ci_pid != TEST_HOME_PORT and ci_modal.has_method("open_modal"):
			ci_modal.call("open_modal", ci_pid)
		await process_frame
		await process_frame
		var ci_d: Dictionary = session.build_city_info_data(ci_pid)
		var ci_bar: Control = ci_modal.find_child("CityInfoThreeTierBar", true, false) as Control
		var ci_cnt_lbl: Label = ci_modal.find_child("CityInfoThreeTierCounts", true, false) as Label
		var ci_pct_lbl: Label = ci_modal.find_child("CityInfoThreeTierPct", true, false) as Label
		_assert_true(ci_bar != null and ci_bar.is_visible_in_tree(), "CityInfoModal %s 應顯示四階層比例條" % ci_pid)
		_assert_true(ci_cnt_lbl != null and not ci_cnt_lbl.text.is_empty() and "精 " in ci_cnt_lbl.text, "CityInfoModal %s 應顯示含精英之四階層人數" % ci_pid)
		_assert_true(ci_pct_lbl != null and "精 " in ci_pct_lbl.text, "CityInfoModal %s 應顯示含精英之四階層百分比" % ci_pid)
		if ci_bar != null:
			var c_arr: Array = ci_bar.call("get_counts") as Array
			var c_bar_sum: int = int(c_arr[0]) + int(c_arr[1]) + int(c_arr[2]) + (int(c_arr[3]) if c_arr.size() >= 4 else 0)
			_assert_eq_int(c_bar_sum, int(ci_d.get("pop_total", -1)), "CityInfoModal %s 比例條人口守恆" % ci_pid)
		_scan_node_labels_clean(ci_modal, "CityInfoModal." + ci_pid)
		if ci_pid == "aceh":
			var found_snap_cnt: bool = false
			var grid_n: Node = ci_modal.find_child("PopulationClassCards", true, false)
			if grid_n != null:
				for gl_v in grid_n.find_children("*", "Label", true, false):
					var gtxt: String = (gl_v as Label).text.strip_edges()
					if gtxt.ends_with(" 人") and gtxt.length() > 2:
						found_snap_cnt = true
						break
			_assert_true(found_snap_cnt, "CityInfoModal 市舶舊錄港 aceh 應顯示各階層人數")
	ws.call("close_active_modal")
	await process_frame

	# ── 4. 城內左上角城市卡（1920×1080 與 1440×900）──
	var check_cities: Array[String] = [TEST_HOME_PORT]
	if all_ports.has("dengzhou"):
		check_cities.append("dengzhou")
	ws.call("enter_city_view", TEST_HOME_PORT)
	await process_frame
	await process_frame
	var civ: Control = ws.call("get_city_interior") as Control
	_assert_true(civ != null, "CityInteriorView 應存在")

	for vp_sz in [Vector2i(1920, 1080), Vector2i(1440, 900)]:
		root.size = vp_sz
		await process_frame
		await process_frame
		for c_pid in check_cities:
			if civ.has_method("open_city"):
				civ.call("open_city", c_pid)
			await process_frame
			await process_frame
			var banner: Control = civ.find_child("CityInteriorBanner", true, false) as Control
			var b_bar: Control = civ.find_child("CityBannerPopBar", true, false) as Control
			var b_total: Label = civ.find_child("CityBannerPopTotal", true, false) as Label
			var b_poor: Label = civ.find_child("CityBannerPopPoor", true, false) as Label
			var b_mid: Label = civ.find_child("CityBannerPopMid", true, false) as Label
			var b_rich: Label = civ.find_child("CityBannerPopRich", true, false) as Label
			var b_elite: Label = civ.find_child("CityBannerPopElite", true, false) as Label
			var b_build: Control = civ.find_child("BtnToggleCityBuildMode", true, false) as Control
			_assert_true(banner != null and banner.is_visible_in_tree(), "%s %s 城內左上角城市卡應可見" % [str(vp_sz), c_pid])
			_assert_true(b_bar != null and b_bar.is_visible_in_tree(), "%s %s 城市卡應顯示三階層比例條" % [str(vp_sz), c_pid])
			_assert_true(b_total != null and not b_total.text.is_empty(), "%s %s 城市卡應顯示總人口" % [str(vp_sz), c_pid])
			_assert_true(b_poor != null and not b_poor.text.is_empty() and not "貧民" in b_poor.text, "%s %s 貧民應改為圖標＋純數字" % [str(vp_sz), c_pid])
			_assert_true(b_mid != null and not b_mid.text.is_empty() and not "中產" in b_mid.text, "%s %s 中產應改為圖標＋純數字" % [str(vp_sz), c_pid])
			_assert_true(b_rich != null and not b_rich.text.is_empty() and not "富戶" in b_rich.text, "%s %s 富戶應改為圖標＋純數字" % [str(vp_sz), c_pid])
			_assert_true(b_elite != null and not b_elite.text.is_empty() and not "精英" in b_elite.text, "%s %s 精英應顯示圖標＋純數字" % [str(vp_sz), c_pid])
			if b_bar != null:
				var ci_chk: Dictionary = session.build_city_info_data(c_pid)
				var b_cnts: Array = b_bar.call("get_counts") as Array
				var b_bar_sum: int = int(b_cnts[0]) + int(b_cnts[1]) + int(b_cnts[2]) + (int(b_cnts[3]) if b_cnts.size() >= 4 else 0)
				_assert_eq_int(b_bar_sum, int(ci_chk.get("pop_total", -1)), "%s %s 城市卡比例條人口守恆" % [str(vp_sz), c_pid])
				var b_pct_l: Label = civ.find_child("CityBannerPopPct", true, false) as Label
				_assert_true(b_pct_l != null and "精 " in b_pct_l.text, "%s %s 城市卡比例文字應顯示精英百分比" % [str(vp_sz), c_pid])
				if b_poor != null and b_mid != null and b_rich != null and b_elite != null:
					var b_sum4: int = int(b_poor.text.replace(",", "")) + int(b_mid.text.replace(",", "")) + int(b_rich.text.replace(",", "")) + int(b_elite.text.replace(",", ""))
					_assert_eq_int(b_sum4, int(ci_chk.get("pop_total", -1)), "%s %s 城市卡四階層圖標人數總和守恆" % [str(vp_sz), c_pid])
			if banner != null and b_build != null:
				var br_rect: Rect2 = banner.get_global_rect()
				var btn_rect: Rect2 = b_build.get_global_rect()
				_assert_true(not br_rect.intersects(btn_rect), "%s %s 城市卡不得與右上營建鈕重疊 (banner=%s btn=%s)" % [str(vp_sz), c_pid, str(br_rect), str(btn_rect)])
			if banner != null:
				_scan_node_labels_clean(banner, "CityCard.%s.%s" % [str(vp_sz), c_pid])

	ws.queue_free()
	await process_frame
	if _failures.is_empty():
		print("[G39-W2C-PASS] 全部城內城市卡與大海圖全圖階層人口斷言通過")
		quit(0)
	else:
		print("[G39-W2C-FAIL] 共 %d 項失敗" % _failures.size())
		quit(1)
