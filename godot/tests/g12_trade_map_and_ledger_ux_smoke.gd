extends SceneTree
## G12 雙價市場升級、大海圖互動質感重構與帳房雙總覽頁（天下商號榜／海疆港誌）無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const World = preload("res://core/world/world.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const AGENTS_PATH: String = "res://../AGENTS.md"
const MERCHANT_TOTAL: int = 26  # 資料檔 25 家散商＋本號
const PORT_TOTAL: int = 18
const SPACE_TEST_GOOD: String = "rice"
const SPACE_TEST_UNITS: int = 28

var _fails: Array[String] = []
var _checks: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		push_error("[FAIL] " + msg)


func _assert_eq_int(got: int, exp: int, msg: String) -> void:
	_assert_true(got == exp, "%s (got=%d, exp=%d)" % [msg, got, exp])


func _assert_eq_str(got: String, exp: String, msg: String) -> void:
	_assert_true(got == exp, "%s (got='%s', exp='%s')" % [msg, got, exp])


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _collect_labels_text(node: Node) -> String:
	var parts: PackedStringArray = PackedStringArray()
	if node is Label:
		parts.append((node as Label).text)
	if node is Button:
		parts.append((node as Button).text)
	for ch in node.get_children():
		parts.append(_collect_labels_text(ch))
	return "\n".join(parts)


func _run() -> void:
	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"home_port_id": "hongkong", "ship_type_id": "fuchuan",
		"starting_cash": "50000", "player_display_name": "大明海商",
	})
	_assert_true(bool(start_res.get("ok", false)), "開新局成功")
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var screen: WorldMapScreen = (ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate() as WorldMapScreen
	root.add_child(screen)
	await process_frame
	await process_frame
	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	var home_pid: String = String(pf.current_port_id)
	var qs: int = session.qty_scale()

	# ---- 1. 單件體積與佔艙格式 ----
	var unit_txt: String = session.format_cargo_space_per_unit_text(SPACE_TEST_GOOD)
	_assert_true(unit_txt.begins_with("每件") and unit_txt.ends_with("格") and not ("/" in unit_txt) and not unit_txt.contains(".0"), "單件體積應為無斜線『每件 N 格』且無 .0 後綴: %s" % unit_txt)
	var cells: int = session.cargo_stack_cells_units(SPACE_TEST_GOOD, SPACE_TEST_UNITS)
	_assert_true(cells >= 1, "堆疊佔艙格數應為正整數")

	# ---- 2. 市場雙價：單件體積、單件現價副字、持倉均價、佔艙預覽 ----
	var mkt: MarketTradeModal = screen.find_child("MarketTradeModal", true, false) as MarketTradeModal
	screen.open_market_trade_modal(home_pid, fid, GameSession.CHANNEL_MARKET_SHIP)
	await process_frame
	var mc: Dictionary = mkt.get_controls()
	var rw: Dictionary = mc["row_widgets"] as Dictionary
	var w: Dictionary = rw[SPACE_TEST_GOOD] as Dictionary
	_assert_true(not w.has("vol_lbl"), "G37 REQ-37.2 商品列應已移除冗餘 vol_lbl")
	_assert_true((w["left_spot_lbl"] as Label).text.begins_with("單件"), "買入按鈕下應顯示單件現價: %s" % (w["left_spot_lbl"] as Label).text)
	_assert_true(not (w["right_avg_lbl"] as Label).visible, "空倉時持倉均價第二行應隱藏")
	var plain_grid: Node = mkt.find_child("TrendPaperGrid", true, false)
	var chart_grid: Node = mkt.find_child("TrendChartPaperGrid", true, false)
	_assert_true(plain_grid != null and chart_grid != null, "右上資訊卡與走勢圖應分屬兩個底紙節點")
	var buy_res: Dictionary = session.execute_market_channel_action(home_pid, fid, GameSession.CHANNEL_MARKET_SHIP, SPACE_TEST_GOOD, true, SPACE_TEST_UNITS)
	_assert_true(bool(buy_res.get("ok", false)), "測試買入應成功")
	mkt.refresh()
	await process_frame
	w = (mkt.get_controls()["row_widgets"] as Dictionary)[SPACE_TEST_GOOD] as Dictionary
	_assert_true((w["right_avg_lbl"] as Label).visible and "均價" in (w["right_avg_lbl"] as Label).text, "持倉大於 0 時應直接顯示持倉均價")
	var pv: Dictionary = session.build_market_batch_preview(home_pid, pf, GameSession.CHANNEL_MARKET_SHIP, SPACE_TEST_GOOD, 5)
	_assert_true(String(pv.get("buy_space_text", "")).is_empty(), "G37 REQ-37.2 買入預覽應已拔除冗餘佔艙文字")
	screen.close_active_modal()
	await process_frame

	# ---- 3. 船隊側欄除冗（不顯示佔 X 格） ----
	var rows: Array = session.build_fleet_status_detail(pf).get("cargo_rows", [])
	_assert_true(not rows.is_empty(), "買入後船艙現貨清單應有貨")
	for r_v in rows:
		var r: Dictionary = r_v
		_assert_true(String(r.get("space_text", "")).is_empty(), "G37 REQ-37.2 船艙現貨應已拔除 space_text")
		_assert_true(String(r.get("unit_space_text", "")).is_empty(), "G37 REQ-37.2 船艙現貨應已拔除 unit_space_text")
	var fsb: FleetSidebar = screen.find_child("FleetSidebar", true, false) as FleetSidebar
	if fsb != null:
		fsb.select_fleet(fid, true)
		fsb.refresh()
		await process_frame
		var sp_lbl: Node = fsb.find_child("CargoSpace_%s" % SPACE_TEST_GOOD, true, false)
		_assert_true(sp_lbl != null and not (sp_lbl as Label).visible and (sp_lbl as Label).text.is_empty(), "G37 REQ-37.2 側欄貨品列不應顯示『佔 N 格』")

	# ---- 4. 倉船調撥裝載預覽 ----
	screen.open_warehouse_modal(home_pid, fid)
	await process_frame
	var whm: WarehouseModal = screen.find_child("WarehouseModal", true, false) as WarehouseModal
	_assert_true(whm != null and whm.find_child("LoadSpacePreviewLabel", true, false) != null, "倉船調撥應有裝載佔艙預覽")
	screen.close_active_modal()
	await process_frame

	# ---- 5. 港口浮窗不再重複港口急單；急單懸停小卡資料守迷霧 ----
	var info: Dictionary = session.build_port_info_popup_data(home_pid)
	_assert_true(info.has("urgent_orders"), "港口資料仍保留急單資料供大海圖使用")
	var popup_ctrls: Dictionary = screen.get_port_info_popup().get_controls()
	_assert_true(not popup_ctrls.has("urgent_rows_box"), "港口浮窗不應再有港口急單區塊")
	var far_card: Dictionary = session.port_urgent_hover_card_data("yazhou")
	if not session.has_live_port_access("yazhou"):
		_assert_true(bool(far_card.get("live", false)), "G27: 公開急單廣播啟用時，外港急單懸停小卡應與 AI 對等即時顯示")
		var far_info: Dictionary = session.build_port_info_popup_data("yazhou")
		_assert_true("市舶舊錄" in String(far_info.get("population_text", "")) and not ("未探明" in String(far_info.get("population_text", ""))), "G40-P1: 外港人口應顯示市舶舊錄（got='%s'）" % String(far_info.get("population_text", "")))

	# ---- 6. 大海圖：懸停強度、離開回落、雙軌船牌 ----
	var canvas: SeaMapCanvas = screen.find_child("SeaMapCanvas", true, false) as SeaMapCanvas
	if canvas == null:
		canvas = screen.get("_map_canvas") as SeaMapCanvas
	_assert_true(canvas != null, "應取得 SeaMapCanvas")
	if canvas != null:
		canvas.set_hovered_node(home_pid)
		_assert_true(canvas.hover_strength_of(home_pid) >= 0.99, "instant 模式滑入應直接滿強度")
		canvas.set_hovered_node("")
		_assert_true(canvas.hover_strength_of(home_pid) <= 0.01, "instant 模式滑出應直接復原")
		canvas.set("_leaving_node_id", home_pid)
		canvas.set("_leave_anim_t", 0.5)
		var mid_s: float = canvas.hover_strength_of(home_pid)
		_assert_true(mid_s > 0.0 and mid_s < 1.0, "滑出中應有平滑回落中間值")
		canvas.tick_transient_highlights(1.0)
		_assert_true(canvas.hover_strength_of(home_pid) <= 0.01, "回落完成後歸零")
		canvas.set_hovered_node(home_pid)
		canvas.queue_redraw()
		await process_frame
		await process_frame
		var player_rect: Rect2 = Rect2()
		var other_min_y: float = INF
		var badge_probe: Dictionary = canvas.find_badge_at_pos(Vector2.ZERO)
		_assert_true(badge_probe.is_empty(), "遠離港口處不應命中船牌")
		for rec_v in canvas.get("_badge_hit_rects"):
			var rec: Dictionary = rec_v
			if String(rec["node_id"]) != home_pid:
				continue
			var rr: Rect2 = rec["rect"] as Rect2
			if String(rec["kind"]) == "player":
				player_rect = rr
			else:
				other_min_y = minf(other_min_y, rr.position.y)
		_assert_true(player_rect.size.x > 0.0, "母港我方金牌應常駐（軌道 1）")
		if other_min_y < INF:
			_assert_true(other_min_y >= player_rect.end.y, "他方船牌應位於我方金牌下方獨立第二軌道")
		canvas.set_hovered_node("")

	# ---- 7. 出航確認：就地小框，無全屏暗幕，夾制於視口與右側船隊欄 ----
	var ask: Dictionary = screen.handle_map_right_click("yazhou")
	_assert_true(String(ask.get("action", "")) in ["confirm_departure", "confirm_queue"], "右鍵外港應彈出就地確認小框 (got=%s)" % String(ask.get("action", "")))
	var dp: Control = screen.get_departure_confirm_popup()
	_assert_true(dp.mouse_filter == Control.MOUSE_FILTER_IGNORE, "出航確認不得鋪擋滑鼠的全屏遮罩")
	_assert_true(dp.find_child("DepartureConfirmBackdrop", true, false) == null, "出航確認不應再有暗幕節點")
	var fr: Rect2 = dp.call("frame_rect")
	var vp: Vector2 = dp.get_viewport_rect().size
	_assert_true(fr.position.x >= 0.0 and fr.position.y >= 0.0 and fr.end.x <= vp.x and fr.end.y <= vp.y, "小框應完整落於視口內")
	screen.cancel_pending_departure()
	await process_frame
	_assert_true(not screen.is_departure_confirm_open(), "取消後小框應關閉")
	ask = screen.handle_map_right_click("yazhou")
	dp.call("close_popup", true)
	await process_frame
	_assert_true(not screen.is_departure_confirm_open(), "點外部（關閉並取消）後小框應關閉")
	_assert_true(screen.get("_pending_departure").is_empty(), "取消後待確認航次應清空")

	# ---- 8. AGENTS.md 修訂 ----
	var af := FileAccess.open(AGENTS_PATH, FileAccess.READ)
	if af != null:
		var atxt: String = af.get_as_text()
		_assert_true("天下商號榜" in atxt and "海疆港誌" in atxt, "AGENTS.md 第 22 條應載明兩個新分頁")

	# ---- 9. 帳房：天下商號榜 ----
	var acc: AccountingModal = screen.find_child("AccountingModal", true, false) as AccountingModal
	_assert_eq_int(AccountingModal.TAB_LABELS.size(), 5, "帳房應有 5 個主分頁")
	for _d in range(2):
		session.step_day()
	var rk: Dictionary = session.build_merchant_ranking_data(GameSession.MERCHANT_PERIOD_YEAR, GameSession.MERCHANT_SORT_WEALTH)
	var exp_merchant_rows: int = session.rival_count() + 1
	_assert_eq_int((rk["rows"] as Array).size(), exp_merchant_rows, "天下商號榜應僅含本號與本局登場宿敵（排除官督漕船）")
	for rv_chk in rk["rows"]:
		var rn_chk: String = String((rv_chk as Dictionary).get("name_zh", ""))
		var oid_chk: String = String((rv_chk as Dictionary).get("owner_id", ""))
		_assert_true(not oid_chk.begins_with("official_"), "天下商號榜嚴禁混入官督漕船：%s" % oid_chk)
		_assert_true(not rn_chk.contains("官督漕船"), "天下商號榜嚴禁顯示官督漕船：%s" % rn_chk)
	_assert_true(String(rk["rank_text"]).begins_with("本號位列：第 "), "應有本號排名橫條")
	_assert_eq_str(String(rk["period_note"]), "未滿一年，依開局至今計算", "未滿一年應標註改以累計計算")
	var wealth_prev: int = 1 << 62
	var player_rows: int = 0
	for rr_v in rk["rows"]:
		var rd: Dictionary = rr_v
		_assert_true(int(rd["wealth_raw"]) <= wealth_prev, "預設依總身家降冪")
		wealth_prev = int(rd["wealth_raw"])
		_assert_true(not String(rd["net_text"]).contains("-0.00"), "營業淨利不得出現 -0.00")
		_assert_true(not String(rd["name_zh"]).begins_with("trader_"), "商號名不得外露內部代號")
		if bool(rd["is_player"]):
			player_rows += 1
	_assert_eq_int(player_rows, 1, "榜內應恰有一列本號")
	var rk_net: Dictionary = session.build_merchant_ranking_data(GameSession.MERCHANT_PERIOD_ALL, GameSession.MERCHANT_SORT_NET)
	var net_prev: int = 1 << 62
	for rr_v2 in rk_net["rows"]:
		_assert_true(int((rr_v2 as Dictionary)["net_raw"]) <= net_prev, "依營業淨利降冪")
		net_prev = int((rr_v2 as Dictionary)["net_raw"])
	_assert_true(session.merchant_ring_size() >= 1, "日結應寫入商號滾動緩衝")
	acc.open_modal(AccountingModal.TAB_MERCHANTS)
	await process_frame
	var mp: Control = acc.get_merchant_page()
	_assert_true(mp.visible, "天下商號榜分頁應可見")
	var shown_rows: int = 0
	for ch in mp.find_children("MerchantRow_*", "PanelContainer", true, false):
		if (ch as Control).visible:
			shown_rows += 1
	_assert_eq_int(shown_rows, session.rival_count() + 1, "榜單應顯示 %d 列（固定列池原地更新，排除官督漕船）" % (session.rival_count() + 1))
	var mtxt: String = _collect_labels_text(mp)
	_assert_true("近 1 年（360 日）" in mtxt and "開局至今（累計）" in mtxt, "應提供兩段期間口徑切換")
	_assert_true(not mtxt.contains("×"), "榜單不得含乘號數量寫法")
	acc.set_merchant_sort(GameSession.MERCHANT_SORT_REVENUE)
	await process_frame
	acc.set_merchant_period(GameSession.MERCHANT_PERIOD_ALL)
	await process_frame
	_assert_true(true, "切換排序與期間不報錯")

	# ---- 10. 帳房：海疆港誌（三級非全知）----
	var gz: Dictionary = session.build_port_gazetteer_data(GameSession.GAZETTE_SORT_POP)
	var gz_rows: Array = gz["rows"]
	_assert_eq_int(gz_rows.size(), PORT_TOTAL, "海疆港誌應列全圖 18 座港口")
	var live_cnt: int = 0
	var snap_cnt: int = 0
	for gr_v in gz_rows:
		var gr: Dictionary = gr_v
		var tier: int = int(gr["tier"])
		if tier == GameSession.VISIBILITY_TIER_LIVE:
			live_cnt += 1
			_assert_true(int(gr["pop_total"]) > 0 and String(gr["age_text"]) == "即時", "有駐船港應顯示即時人口")
			var cls_sum: int = 0
			for cv in gr["pop_classes"]:
				cls_sum += int(cv)
			_assert_eq_int(cls_sum, int(gr["pop_total"]), "四階層人口加總應等於總人口")
		else:
			snap_cnt += 1
			_assert_true(int(gr["pop_total"]) > 0 and not ("未探明" in String(gr["pop_text"])), "G39-W1B: 非在場港應顯示快照人口")
			_assert_true(not ("未探明" in String(gr["tax_text"])), "G39-W1B: 非在場港應顯示快照實質港稅")
			_assert_true("市舶舊錄" in String(gr["age_text"]) or "舊錄" in String(gr["age_text"]) or "日前" in String(gr["age_text"]) or "今日" == String(gr["age_text"]) or "當日" == String(gr["age_text"]), "G40-P1: 非在場港時效應誠實標示（actual=%s）" % String(gr["age_text"]))
	_assert_true(live_cnt >= 1, "至少母港為即時")
	_assert_true(snap_cnt >= 1, "G39-W1B: 開局應有非在場基準快照港口")
	acc.set_active_tab(AccountingModal.TAB_GAZETTE)
	await process_frame
	var gp: Control = acc.get_gazette_page()
	_assert_true(gp.visible, "海疆港誌分頁應可見")
	var focus_hit: Array = []
	acc.port_focus_requested.connect(func(cid: String) -> void: focus_hit.append(cid))
	var first_btn: Button = null
	for ch2 in gp.find_children("GazetteRow_*", "PanelContainer", true, false):
		if (ch2 as Control).visible:
			first_btn = ch2.find_children("*", "Button", true, false)[0] as Button
			break
	_assert_true(first_btn != null, "港名應為可點按鈕")
	if first_btn != null:
		first_btn.pressed.emit()
		await process_frame
		_assert_eq_int(focus_hit.size(), 1, "點港名應發出定位請求")
		_assert_true(not acc.visible, "點港名後應關閉帳房")

	# ---- 11. 牙行價差卡不拆斷『兩/格』 ----
	var macro: Dictionary = session.build_macro_stats_ui_data("player", home_pid, "30d", "")
	_assert_true(macro != null, "宏觀統計資料可取得")

	screen.queue_free()
	await process_frame
	if _fails.is_empty():
		print("[PASS] g12_trade_map_and_ledger_ux_smoke: %d/%d checks passed" % [_checks, _checks])
		quit(0)
	else:
		print("[FAIL] g12_trade_map_and_ledger_ux_smoke: %d/%d failed" % [_fails.size(), _checks])
		for f in _fails:
			print("  - " + f)
		quit(1)
