extends SceneTree
## G37 專項自動化無頭煙霧測試：
## 1. MarketTradeModal 視口夾緊（1920×1080 與 1280×720，有商棧／無商棧）、UI_Banner_Toast_Notice 九宮格、
##    NewGameSetupModal Tab 1 18 港按鈕零裁切與 Tab 2 切換／展開三維微調 0.0 px 零跳動；
## 2. 全遊戲 UI 拔除「每件 1 格／佔 X 格／本批佔／買後餘」與斜線、新產品資訊卡與精算卡；
## 3. 全 18 港 30 日公開報價（含開局無狀態預熱 Day -29..0）與三層戰爭迷霧隔離；
## 4. AI 記錄器（開發者用）90 天逐位元決定性（OFF vs ON）、全檔零浮點 .jsonl 與 Day 30/60/90 discrepancy_raw == 0。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AIAuditLogger = preload("res://ui/services/ai_audit_logger.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")

const TEST_SEED: int = 20261228
const TEST_RIVALS: int = 12
const TEST_DIFF: String = "standard"
const TEST_LOG_PATH: String = "user://ai_audit_logs/_g37_smoke_test_audit.jsonl"

var _passed: int = 0
var _failed: int = 0
var _started: bool = false


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s" % msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	if got == want:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (got=%d, want=%d)" % [msg, got, want])


func _assert_near_zero(delta: float, msg: String, eps: float = 0.01) -> void:
	if absf(delta) <= eps:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (delta=%.3f)" % [msg, delta])


func _run_all() -> void:
	UIMotion.set_instant_mode(true)
	var assets := AssetProvider.new()
	var tb := ThemeBuilder.new(assets)
	root.theme = tb.theme()

	await _test_toast_slice_margins(assets)
	await _test_new_game_setup_layout_and_zero_jitter(assets, tb)
	await _test_market_clamp_and_ui_subtraction(assets, tb)
	await _test_price_history_warmup_and_fog()
	await _test_ai_audit_logger_90day_determinism_and_reconciliation()

	if FileAccess.file_exists(TEST_LOG_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_LOG_PATH))
	UiRegistry.clear()

	if _failed > 0:
		printerr("[FAIL] g37_ui_subtraction_history_and_ai_logger_smoke: %d failed / %d passed" % [_failed, _passed])
		quit(1)
	else:
		print("[PASS] g37_ui_subtraction_history_and_ai_logger_smoke: %d passed, 0 failed" % _passed)
		quit(0)


func _test_toast_slice_margins(assets: AssetProvider) -> void:
	var sm: Variant = assets.asset_entry("UI_Banner_Toast_Notice").get("slice_margins", null)
	_assert_true(sm is Array and (sm as Array).size() == 4, "UI_Banner_Toast_Notice 應具 4 維 slice_margins")
	if sm is Array and (sm as Array).size() == 4:
		var a: Array = sm
		_assert_eq_int(int(a[0]), 60, "toast slice_margins[0] left == 60")
		_assert_eq_int(int(a[1]), 24, "toast slice_margins[1] right == 24")
		_assert_eq_int(int(a[2]), 18, "toast slice_margins[2] top == 18")
		_assert_eq_int(int(a[3]), 18, "toast slice_margins[3] bottom == 18")
	var th: int = int(assets.manifest_config().get("steward_toast_height", 0))
	_assert_true(th >= 68 and th <= 84, "steward_toast_height 應介於 68..84px (got=%d)" % th)
	await process_frame


func _test_new_game_setup_layout_and_zero_jitter(assets: AssetProvider, tb: ThemeBuilder) -> void:
	root.size = Vector2i(1920, 1080)
	var modal := NewGameSetupModal.new()
	root.add_child(modal)
	modal.setup(assets, tb, {})
	modal.open_modal(12345)
	for _i in range(4):
		await process_frame

	# Tab 1: 18 港按鈕底部未遭裁切且保有 >= 6px 餘白
	var frame: PanelContainer = modal.find_child("NewGameSetupFrame", true, false) as PanelContainer
	_assert_true(frame != null, "NewGameSetupFrame 應存在")
	var port_grid: GridContainer = modal.find_child("PortSelectionList", true, false) as GridContainer
	_assert_true(port_grid != null and port_grid.get_child_count() == 18, "PortSelectionList 應含 18 顆港口鈕")
	if frame != null and port_grid != null:
		var frame_bot: float = frame.get_global_rect().end.y
		var min_gap: float = 9999.0
		for ch in port_grid.get_children():
			var c: Control = ch as Control
			if c != null:
				min_gap = minf(min_gap, frame_bot - c.get_global_rect().end.y)
		_assert_true(min_gap >= 6.0, "Tab 1 全部 18 顆港口鈕底邊距框底應 >= 6px (min_gap=%.1f)" % min_gap)

	# Tab 2: 切換三種起步規模 & 展開/收合三維微調 -> 0.0 px 位移
	modal.select_tab(NewGameSetupModal.TAB_FIRM)
	for _i in range(4):
		await process_frame

	var preset_row: Node = modal.find_child("StartingPresetsRow", true, false)
	var left_d: Control = modal.find_child("FirmLeftDossier", true, false) as Control
	var right_d: Control = modal.find_child("FirmRightDossier", true, false) as Control
	_assert_true(preset_row is GridContainer, "StartingPresetsRow 應改為 GridContainer")
	_assert_true(left_d != null and right_d != null, "左右雙卷宗應存在")

	var p_btns: Array[Button] = []
	if preset_row != null:
		for ch in preset_row.get_children():
			if ch is Button:
				p_btns.append(ch as Button)
	_assert_eq_int(p_btns.size(), 3, "起步規模按鈕應為 3 顆")

	var base_p_rects: Array[Rect2] = []
	for pb in p_btns:
		base_p_rects.append(pb.get_global_rect())
	var base_left_r: Rect2 = left_d.get_global_rect() if left_d != null else Rect2()
	var base_right_r: Rect2 = right_d.get_global_rect() if right_d != null else Rect2()

	for pid in ["humble", "steady", "wealthy"]:
		modal.apply_preset(pid)
		for _j in range(3):
			await process_frame
		for idx in range(p_btns.size()):
			var cur_r: Rect2 = p_btns[idx].get_global_rect()
			_assert_near_zero(cur_r.position.x - base_p_rects[idx].position.x, "preset=%s btn[%d] X 零位移" % [pid, idx])
			_assert_near_zero(cur_r.size.x - base_p_rects[idx].size.x, "preset=%s btn[%d] W 零位移" % [pid, idx])

	modal.set_custom_dimensions_expanded(true)
	for _k in range(3):
		await process_frame
	if left_d != null and right_d != null:
		_assert_near_zero(left_d.get_global_rect().position.x - base_left_r.position.x, "展開三維微調左卷宗 X 零位移")
		_assert_near_zero(left_d.get_global_rect().size.x - base_left_r.size.x, "展開三維微調左卷宗 W 零位移")
		_assert_near_zero(right_d.get_global_rect().position.x - base_right_r.position.x, "展開三維微調右卷宗 X 零位移")
		_assert_near_zero(left_d.get_global_rect().position.y - base_left_r.position.y, "展開三維微調左卷宗 Y 零位移")

	modal.set_custom_dimensions_expanded(false)
	for _m in range(3):
		await process_frame
	if left_d != null and right_d != null:
		_assert_near_zero(left_d.get_global_rect().position.x - base_left_r.position.x, "收合三維微調左卷宗 X 零位移")
		_assert_near_zero(right_d.get_global_rect().position.x - base_right_r.position.x, "收合三維微調右卷宗 X 零位移")

	modal.queue_free()
	await process_frame


func _collect_visible_labels(node: Node, out: Array[String]) -> void:
	if node is CanvasItem and not (node as CanvasItem).visible:
		return
	if node is Label:
		var t: String = (node as Label).text
		if not t.is_empty():
			out.append(t)
	elif node is Button:
		var bt: String = (node as Button).text
		if not bt.is_empty():
			out.append(bt)
	for ch in node.get_children():
		_collect_visible_labels(ch, out)


func _first_fleet(sess: GameSession) -> Fleet.FleetInstance:
	var fls: Array = sess.all_player_fleets()
	return fls[0] as Fleet.FleetInstance if not fls.is_empty() else null


func _test_market_clamp_and_ui_subtraction(assets: AssetProvider, tb: ThemeBuilder) -> void:
	var sess := GameSession.new()
	sess.set_ai_audit_logger_enabled(false, false)
	var st: Dictionary = sess.start_new_game(TEST_SEED, {"rival_count": 4, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(st.get("ok", false)), "開局成功")
	var home_pid: String = sess.player_home_port_id()
	var fl: Fleet.FleetInstance = _first_fleet(sess)
	var fid: String = fl.fleet_id if fl != null else ""

	# 測試雙解析度下 MarketTradeModal 視口夾緊
	var top_h: int = assets.hud_topbar_height()
	var sb_w: int = 360
	for res_v in [Vector2i(1920, 1080), Vector2i(1280, 720)]:
		var res: Vector2i = res_v
		var stage := Control.new()
		stage.position = Vector2(0.0, float(top_h))
		stage.size = Vector2(float(res.x - sb_w), float(res.y - top_h))
		root.add_child(stage)

		var mkt := MarketTradeModal.new()
		stage.add_child(mkt)
		mkt.setup(sess, assets, tb)
		mkt.open_modal(home_pid, fid, GameSession.CHANNEL_MARKET_SHIP)
		for _i in range(4):
			await process_frame

		var fp: PanelContainer = mkt.get_frame_panel()
		var fr: Rect2 = fp.get_rect()
		if res.y == 1080:
			_assert_true(fr.size.y <= 984.0, "1080p 下 MarketModalFrame 高度應 <= 984px (got=%.1f)" % fr.size.y)
		_assert_true(fr.position.y >= 0.0 and fr.end.y <= stage.size.y + 0.5, "%dx%d 下 MarketModalFrame 應完整落於 stage 內 (end.y=%.1f vs stage.y=%.1f)" % [res.x, res.y, fr.end.y, stage.size.y])

		# 除冗與新版面檢查（1080p 下執行）
		if res.y == 1080:
			var texts: Array[String] = []
			_collect_visible_labels(fp, texts)
			var joined: String = "\n".join(texts)
			_assert_true(not ("每件 1 格" in joined), "MarketTradeModal 禁出現『每件 1 格』")
			_assert_true(not ("單件 1 格" in joined), "MarketTradeModal 禁出現『單件 1 格』")
			_assert_true(not ("本批佔" in joined), "MarketTradeModal 禁出現『本批佔』")
			_assert_true(not ("買後餘" in joined), "MarketTradeModal 禁出現『買後餘』")
			_assert_true(not ("/" in joined) and not ("／" in joined), "MarketTradeModal 可見文案禁出現斜線")
			_assert_true(mkt.find_child("GoodDetailTooltipBadge", true, false) == null, "右上產品資訊卡應已移除 [詳] 標籤")
			_assert_true("當次交易精算與外港行情" in joined, "右下卡標題應為『當次交易精算與外港行情』")
			_assert_true("消耗拆解：" in joined, "右上卡應直出『消耗拆解：』")
			_assert_true("特產產地：" in joined, "右上卡應直出『特產產地：』")
			_assert_true(mkt.find_child("IntelIndustryRoleLabel", true, false) != null, "右上卡應顯示精簡消費定位標籤")
			# 動態特產產地核對（瓷器不應硬編碼寫死不存在之泉州，應反映真實特產港）
			var porc_origins: Array = sess.public_specialty_origin_ports("porcelain")
			var porc_names: PackedStringArray = PackedStringArray()
			for po_v in porc_origins:
				porc_names.append(String((po_v as Dictionary).get("name_zh", "")))
			_assert_true(not porc_names.has("泉州"), "瓷器特產產地應動態查詢而非硬編碼泉州")

			# 驗證 BatchPreview 與 CargoRow 除冗
			var pv: Dictionary = sess.build_market_batch_preview(home_pid, fl, GameSession.CHANNEL_MARKET_SHIP, "rice", 10)
			_assert_true(String(pv.get("buy_space_text", "")).is_empty(), "batch preview buy_space_text 應為空")
			_assert_true(String(pv.get("unit_space_text", "")).is_empty(), "batch preview unit_space_text 應為空")

		mkt.queue_free()
		stage.queue_free()
		await process_frame


func _test_price_history_warmup_and_fog() -> void:
	var sess := GameSession.new()
	sess.set_ai_audit_logger_enabled(false, false)
	var st: Dictionary = sess.start_new_game(TEST_SEED, {"rival_count": 4, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(st.get("ok", false)), "History 測試開局成功")
	var home_pid: String = sess.player_home_port_id()
	var sim_home: SingleCitySimulation = sess.world().get_city(home_pid)
	var day0_price_if: PackedInt64Array = sim_home.market().current_price("rice")
	var day0_raw: int = int(roundf(float(int(day0_price_if[0]) * sess.money_scale()) / float(maxi(1, int(day0_price_if[1])))))

	# Day 1 母港應已有 30 筆純整數歷史報價，末筆等於當日 market_price_raw
	var home_hist: Array = sess.get_price_history(home_pid, "rice")
	_assert_eq_int(home_hist.size(), 30, "新局第 1 日母港應有 30 筆歷史報價")
	if not home_hist.is_empty():
		var last_pt: Dictionary = home_hist[home_hist.size() - 1] as Dictionary
		_assert_eq_int(int(last_pt.get("market_price_raw", -1)), day0_raw, "母港末筆歷史報價應精確等於當日 market_price_raw")
		for pt_v in home_hist:
			var pt: Dictionary = pt_v as Dictionary
			_assert_true(typeof(pt.get("market_price_raw", null)) == TYPE_INT, "歷史報價 market_price_raw 必為純整數")

	# 未親訪且無商棧之外港應回傳空陣列 []
	var remote_pid: String = ""
	for cid_v in sess.all_city_ids_sorted():
		var cid: String = String(cid_v)
		if cid != home_pid and not sess.has_live_port_access(cid):
			remote_pid = cid
			break
	_assert_true(not remote_pid.is_empty(), "應存在未親訪外港")
	var unvisited_hist: Array = sess.get_price_history(remote_pid, "rice")
	_assert_eq_int(unvisited_hist.size(), 0, "未親訪且無商棧之外港歷史報價應為 []")

	# 派船實航前往未親訪外港（預設挑最近外港，最多 20 日內必達）-> 抵達後立即回傳 30 日公開歷史
	var fl: Fleet.FleetInstance = _first_fleet(sess)
	var dep_res: Dictionary = sess.player_depart_fleet_with_waypoints(fl.fleet_id, remote_pid)
	_assert_true(bool(dep_res.get("ok", false)), "實航派船前往 %s 應成功 (%s)" % [remote_pid, String(dep_res.get("error", ""))])
	for _d in range(30):
		sess.step_day()
		if sess.has_live_port_access(remote_pid):
			break
	_assert_true(sess.has_live_port_access(remote_pid), "實航抵達 %s 後應具即時駐船權限" % remote_pid)
	var visited_hist: Array = sess.get_price_history(remote_pid, "rice")
	_assert_eq_int(visited_hist.size(), 30, "首次抵達外港後應立即回傳 30 日公開歷史")
	var still_fog_pid: String = ""
	for cid_v2 in sess.all_city_ids_sorted():
		var cid2: String = String(cid_v2)
		if cid2 != home_pid and cid2 != remote_pid and not sess.has_live_port_access(cid2):
			still_fog_pid = cid2
			break
	if not still_fog_pid.is_empty():
		_assert_eq_int(sess.get_price_history(still_fog_pid, "rice").size(), 0, "仍未親訪之遠端港應持續回傳 []")


func _snapshot_world_state(sess: GameSession) -> Dictionary:
	var w: Variant = sess.world()
	var led: Ledger = sess.ledger()
	var accts: Array = []
	for i in range(led.account_count()):
		accts.append("%s:%s=%d" % [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(i)], led.account_entity_of(i), led.balance_of(i)])
	var stocks: Array = []
	var prices: Array = []
	for cid_v in sess.all_city_ids_sorted():
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = w.get_city(cid)
		var cwh: Variant = sim.city_warehouse()
		var mkt: Variant = sim.market()
		for g_v in sess.active_goods_list():
			var gid: String = String((g_v as Dictionary)["good_id"])
			stocks.append("%s:%s=%d" % [cid, gid, cwh.quantity_of(gid)])
			var pif: PackedInt64Array = mkt.current_price(gid)
			prices.append("%s:%s=%d/%d" % [cid, gid, int(pif[0]), int(pif[1])])
	return {"accts": accts, "stocks": stocks, "prices": prices}


func _test_ai_audit_logger_90day_determinism_and_reconciliation() -> void:
	if FileAccess.file_exists(TEST_LOG_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_LOG_PATH))

	# Run A: Logger OFF (90 days)
	var s_off := GameSession.new()
	s_off.set_ai_audit_logger_enabled(false, false)
	var ok_a: Dictionary = s_off.start_new_game(TEST_SEED, {"rival_count": TEST_RIVALS, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(ok_a.get("ok", false)), "90d OFF 開局成功")
	for _d in range(90):
		s_off.step_day()
	var snap_off: Dictionary = _snapshot_world_state(s_off)

	# Run B: Logger ON (90 days)
	var s_on := GameSession.new()
	s_on.ai_audit_logger().set_custom_output_path(TEST_LOG_PATH)
	s_on.set_ai_audit_logger_enabled(true, false)
	var ok_b: Dictionary = s_on.start_new_game(TEST_SEED, {"rival_count": TEST_RIVALS, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(ok_b.get("ok", false)), "90d ON 開局成功")
	for _d in range(90):
		s_on.step_day()
	s_on.flush_ai_audit_logger()
	var snap_on: Dictionary = _snapshot_world_state(s_on)

	_assert_true(snap_off["accts"] == snap_on["accts"], "90 日 OFF vs ON 全部帳戶現銀應 100% 逐位元一致")
	_assert_true(snap_off["stocks"] == snap_on["stocks"], "90 日 OFF vs ON 全城庫存應 100% 逐位元一致")
	_assert_true(snap_off["prices"] == snap_on["prices"], "90 日 OFF vs ON 全城市價應 100% 逐位元一致")

	# 驗證 .jsonl 檔案合法、全檔零浮點、含 session_init / ai_trade / monthly_silver_audit 且 discrepancy_raw == 0
	_assert_true(FileAccess.file_exists(TEST_LOG_PATH), ".jsonl 審計檔應已寫出")
	var f: FileAccess = FileAccess.open(TEST_LOG_PATH, FileAccess.READ)
	var content: String = f.get_as_text() if f != null else ""
	if f != null:
		f.close()
	var lines: PackedStringArray = content.split("\n", false)
	_assert_true(lines.size() > 10, ".jsonl 應含多筆紀錄 (got=%d)" % lines.size())

	var saw_init: bool = false
	var saw_trade: bool = false
	var audit_days_seen: Dictionary = {}
	var bad_float_lines: int = 0
	var bad_disc_count: int = 0
	var bad_intel_count: int = 0
	for ln in lines:
		var parsed: Dictionary = StrictJson.parse(ln, false)
		if not bool(parsed.get("ok", false)):
			bad_float_lines += 1
			continue
		var ev: Dictionary = parsed["value"] as Dictionary
		var ev_type: String = String(ev.get("ev", ""))
		if ev_type == "session_init":
			saw_init = true
		elif ev_type == "ai_trade":
			saw_trade = true
			var src: String = String(ev.get("intel_source", ""))
			if src != "live" and src != "owner_ledger" and src != "port_ledger":
				bad_intel_count += 1
			if typeof(ev.get("intel_age_days", null)) != TYPE_INT:
				bad_intel_count += 1
		elif ev_type == "monthly_silver_audit":
			var d_end: int = int(ev.get("period_end_day", 0))
			audit_days_seen[d_end] = int(audit_days_seen.get(d_end, 0)) + 1
			if int(ev.get("discrepancy_raw", -999)) != 0:
				bad_disc_count += 1

	_assert_eq_int(bad_float_lines, 0, ".jsonl 全檔嚴格零浮點數且每行皆為合法 JSON")
	_assert_true(saw_init, ".jsonl 應含 session_init")
	_assert_true(saw_trade, ".jsonl 應含至少 1 筆 ai_trade")
	_assert_eq_int(bad_intel_count, 0, "所有 ai_trade 皆應具合法 intel_source 與整數 intel_age_days")
	_assert_eq_int(bad_disc_count, 0, "Day 30/60/90 全部 monthly_silver_audit 之 discrepancy_raw 必須恆等於 0")
	_assert_true(audit_days_seen.has(30) and audit_days_seen.has(60) and audit_days_seen.has(90), "monthly_silver_audit 應涵蓋 Day 30、60、90")
	await process_frame
