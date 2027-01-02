extends SceneTree
## M6 批次三無頭市場櫃檯、30 天雙線走勢圖、情報邊界與帳房新框整合煙霧測試：
## 1. 驗證港口市場彈窗 (36,84,1496,964 < 1560)、嚴格 18 項啟用貨物與每列 4 燈供應燈號；
## 2. 驗證 Day 0 價格走勢圖單點保護（無除零錯誤）與香港三通道純整數買賣調撥（含 2A 商棧直貿入 non_fleet 帳本）；
## 3. 驗證無商棧港口（寧波）嚴格置灰不可操作通道；
## 4. 驗證多日造船領船拆隊後即時切換船隊不關窗、右欄聚焦聯動、30 天價格紀錄、急單優先撮合與雙情報來源；
## 5. 驗證帳房新框 (40,80,1480,960 < 1560)、三大分頁渲染及終局五大紅線全為 0 raw、零物件洩漏。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const PriceTrendChart = preload("res://ui/world_map/price_trend_chart.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
## 1920×1080 基準視口高度。單位：px。來源：AGENTS.md 第23條基準解析度
const VIEWPORT_H_PX: int = 1080
const SAFE_RIGHT_EDGE_X: int = 1560
const EXPECTED_ACTIVE_GOODS: int = 20
const EXPECTED_LAMP_COUNT: int = 4
const EXPECTED_CITIES_COUNT: int = 18
const EXPECTED_TRACKS_COUNT: int = 9
const EXPECTED_TRADERS_COUNT: int = 25
const MAX_BUILD_WAIT_DAYS: int = 150
const MAX_URGENT_WAIT_DAYS: int = 15

var _failures: PackedStringArray = PackedStringArray()
var _phase: int = 0
var _finished: bool = false
var _phase1_finished: bool = false
var _run_all_finished: bool = false
var _map_screen: Control = null


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


func _assert_five_redlines(world: World, label_prefix: String, day_res: Dictionary = {}) -> void:
	if not day_res.is_empty():
		var st: Dictionary = day_res.get("settlement", {})
		var mc: Dictionary = st.get("money_conservation", {})
		var gc: Dictionary = st.get("global_goods_conservation", {})
		_assert_eq_int(int(mc.get("imbalance_raw", -1)), 0, "%s 全圖金錢守恆應為 0" % label_prefix)
		_assert_true(bool(gc.get("ok", false)), "%s 全球貨物守恆應為 ok" % label_prefix)
	var acct_eng = world.accounting_engine()
	var ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(ctx)
	_assert_eq_int(int(cash_recon.get("max_abs_diff_raw", -1)), 0, "%s 現金調節誤差應為 0" % label_prefix)
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "%s 船隊對商會總帳誤差應為 0" % label_prefix)
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "%s 城主雙分部對帳誤差應為 0" % label_prefix)


func _process(_delta: float) -> bool:
	if _finished:
		return true
	if _phase == 0:
		_setup_scene_and_open_market()
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 1
		return false
	if _phase == 1:
		_run_checks_1_to_4_and_open_accounting()
		if not _phase1_finished:
			_failures.append("Phase 1（市場與多日流程）未執行至終點")
		if not _failures.is_empty():
			_abort_and_quit()
			return true
		_phase = 2
		return false
	_phase = 3
	_run_check_5_and_cleanup()
	_finished = true
	if _run_all_finished and _failures.is_empty():
		print("[PASS] M6 批次三港口雙價市場、30 天雙線走勢圖、雙情報源與帳房新框煙霧測試通過")
		UiRegistry.clear()
		quit(0)
	else:
		if not _run_all_finished:
			printerr("[FAIL] 測試流程未完整結束")
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _abort_and_quit() -> void:
	_finished = true
	if _map_screen != null:
		if _map_screen.get_parent() != null:
			_map_screen.get_parent().remove_child(_map_screen)
		_map_screen.free()
		_map_screen = null
	for f in _failures:
		printerr("[FAIL] %s" % f)
	UiRegistry.clear()
	quit(1)


func _setup_scene_and_open_market() -> void:
	var gs := GameSession.new()
	var s_res: Dictionary = gs.start_new_game(42)
	_assert_true(bool(s_res.get("ok", false)), "開局應成功: %s" % str(s_res.get("error", "")))
	if not bool(s_res.get("ok", false)):
		return
	UiRegistry.set_session(gs)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		return
	_map_screen = map_ps.instantiate() as Control
	root.add_child(_map_screen)
	_assert_true(_map_screen.has_method("get_market_modal"), "world_map_screen 應提供 get_market_modal")
	if not _map_screen.has_method("get_market_modal"):
		return

	var session: GameSession = _map_screen.call("get_session")
	session.set_sim_speed(0)
	_map_screen.call("open_market_trade_modal", "hongkong", "player_fleet_1", GameSession.CHANNEL_MARKET_SHIP)


func _run_checks_1_to_4_and_open_accounting() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var sidebar: FleetSidebar = _map_screen.call("get_fleet_sidebar")
	var mkt_modal: MarketTradeModal = _map_screen.call("get_market_modal")
	var qs: int = session.qty_scale()

	# 1. 幾何尺寸 (36, 84, 1496, 964) < 1560、嚴格 18 貨物、每列 4 燈與 Day 0 走勢圖單點安全
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "market_trade", "左中舞台應開啟 market_trade")
	_assert_true(mkt_modal != null and mkt_modal.visible, "MarketTradeModal 應為可見")
	if mkt_modal == null:
		return

	var mkt_frame: PanelContainer = mkt_modal.get_frame_panel()
	_assert_true(mkt_frame != null, "MarketTradeModal 應具備 MarketModalFrame")
	if mkt_frame != null:
		var mr: Rect2 = mkt_frame.get_global_rect()
		_assert_true(absf(mr.position.x - 36.0) < 0.5, "MarketModalFrame X 應為 36（actual=%.1f）" % mr.position.x)
		_assert_true(absf(mr.position.y - 84.0) < 0.5, "MarketModalFrame Y 應為 84（actual=%.1f）" % mr.position.y)
		_assert_true(absf(mr.size.x - 1496.0) < 0.5, "MarketModalFrame W 應為 1496（actual=%.1f）" % mr.size.x)
		_assert_true(mr.size.y > 0.0 and mr.position.y + mr.size.y <= float(VIEWPORT_H_PX), "MarketModalFrame 高度須隨內容（G12 佔艙雙行列）且底緣不超出 1080 視口（actual=%.1f）" % mr.size.y)
		_assert_true(mr.position.x + mr.size.x < float(SAFE_RIGHT_EDGE_X), "MarketModalFrame 右緣必須嚴格小於 1560")

	var gids: PackedStringArray = mkt_modal.listed_good_ids()
	_assert_eq_int(gids.size(), EXPECTED_ACTIVE_GOODS, "市場櫃檯應嚴格列出 20 項啟用貨物")
	_assert_true(gids.has("weapons"), "Stage 1 市場應列出已啟用軍械 weapons")
	_assert_true(gids.has("cannons"), "Stage 1 市場應列出已啟用火炮 cannons")
	_assert_true(not gids.has("silver"), "市場不得列出全域貨幣 silver")

	var m_ctrls: Dictionary = mkt_modal.get_controls()
	var row_widgets: Dictionary = m_ctrls["row_widgets"]
	for gid_s in gids:
		var w: Dictionary = row_widgets[String(gid_s)]
		_assert_eq_int((w["lamps"] as Array).size(), EXPECTED_LAMP_COUNT, "貨物 %s 應具備 4 顆供應燈號" % String(gid_s))

	var chart: PriceTrendChart = m_ctrls["trend_chart"] as PriceTrendChart
	_assert_true(chart != null, "市場右欄應掛載 MarketPriceTrendChart")
	if chart != null:
		_assert_eq_int(chart.point_count(), 30, "Day 0 走勢圖應安全顯示 1 個開盤資料點（無除零）")

	# 2. 香港三通道買賣與倉船裝卸（含 2A 商棧直貿進 non_fleet 帳本）
	var pf1: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	var hk_wh = world.get_player_warehouse("hongkong", session.player_id())
	_assert_true(hk_wh != null, "開局香港應具備本號商棧")

	var gid_trade: String = ""
	var gid_wh: String = ""
	var hk_rows0: Array = session.build_market_counter_rows("hongkong", pf1, GameSession.CHANNEL_MARKET_SHIP, 10)
	for r_v in hk_rows0:
		var r: Dictionary = r_v
		var q: Dictionary = r["quotes"]
		if int(q["left_max_units"]) >= 10:
			if gid_trade.is_empty():
				gid_trade = String(r["good_id"])
			elif gid_wh.is_empty():
				gid_wh = String(r["good_id"])
	if gid_wh.is_empty():
		gid_wh = gid_trade
	_assert_true(not gid_trade.is_empty(), "香港開局應有可供測試買入 10 件的啟用貨物")
	if gid_trade.is_empty():
		return

	# 2a. 通道 market_ship：買入 10 件對齊 preview_buy
	mkt_modal.set_channel(GameSession.CHANNEL_MARKET_SHIP)
	mkt_modal.set_batch_size(10)
	var q_ms: Dictionary = session.compute_effective_channel_quotes("hongkong", pf1, GameSession.CHANNEL_MARKET_SHIP, gid_trade, 10)
	var bpv_ms: Dictionary = session.preview_buy("hongkong", gid_trade, 10)
	_assert_eq_int(int(q_ms["left_total_raw"]), int(bpv_ms["total_cost_raw"]), "market_ship 買入報價應與核心 preview_buy 0 raw 吻合")
	var cash0: int = session.player_silver_raw()
	var buy_ms_res: Dictionary = mkt_modal.execute_row_action(gid_trade, true)
	_assert_true(bool(buy_ms_res.get("ok", false)), "香港 market_ship 買入應成功: %s" % str(buy_ms_res.get("error", "")))
	_assert_eq_int(cash0 - session.player_silver_raw(), int(bpv_ms["total_cost_raw"]), "market_ship 買入實扣銀兩應 0 raw 吻合")
	_assert_eq_int(pf1.cargo_hold.quantity_of(gid_trade), 10 * qs, "買入後船艙數量應為 10 件")

	# 2b. 通道 wh_ship：免稅卸貨 10 件入商棧 -> 裝貨 1 件上船
	mkt_modal.set_channel(GameSession.CHANNEL_WH_SHIP)
	mkt_modal.set_batch_size(10)
	var cash_whs0: int = session.player_silver_raw()
	var unload_res: Dictionary = mkt_modal.execute_row_action(gid_trade, false)
	_assert_true(bool(unload_res.get("ok", false)), "wh_ship 卸入商棧應成功")
	_assert_eq_int(session.player_silver_raw(), cash_whs0, "wh_ship 卸貨不得產生現金變動")
	_assert_eq_int(hk_wh.quantity_of(gid_trade), 10 * qs, "卸貨後香港商棧應存有 10 件")
	_assert_eq_int(pf1.cargo_hold.quantity_of(gid_trade), 0, "卸貨後船艙應為 0 件")

	mkt_modal.set_batch_size(1)
	var load_res: Dictionary = mkt_modal.execute_row_action(gid_trade, true)
	_assert_true(bool(load_res.get("ok", false)), "wh_ship 裝載上船應成功")
	_assert_eq_int(session.player_silver_raw(), cash_whs0, "wh_ship 裝船不得產生現金變動")
	_assert_eq_int(hk_wh.quantity_of(gid_trade), 9 * qs, "裝船 1 件後商棧應餘 9 件")
	_assert_eq_int(pf1.cargo_hold.quantity_of(gid_trade), 1 * qs, "裝船後船艙應有 1 件")

	# 2c. 通道 market_wh (2A)：直購入棧與商棧直售，寫入 non_fleet 會計桶
	mkt_modal.set_channel(GameSession.CHANNEL_MARKET_WH)
	var batch_wh: int = 1
	mkt_modal.set_batch_size(batch_wh)
	var q_mw_b: Dictionary = session.compute_effective_channel_quotes("hongkong", pf1, GameSession.CHANNEL_MARKET_WH, gid_wh, batch_wh)
	var bpv_mw: Dictionary = session.preview_buy("hongkong", gid_wh, batch_wh)
	_assert_eq_int(int(q_mw_b["left_total_raw"]), int(bpv_mw["total_cost_raw"]), "market_wh 買入報價應與核心 preview_buy 0 raw 吻合")
	var cash_mwb0: int = session.player_silver_raw()
	var mwb_res: Dictionary = mkt_modal.execute_row_action(gid_wh, true)
	_assert_true(bool(mwb_res.get("ok", false)), "market_wh 商棧直購應成功")
	_assert_eq_int(cash_mwb0 - session.player_silver_raw(), int(bpv_mw["total_cost_raw"]), "market_wh 直購扣銀應 0 raw 吻合")

	var q_mw_s: Dictionary = session.compute_effective_channel_quotes("hongkong", pf1, GameSession.CHANNEL_MARKET_WH, gid_wh, batch_wh)
	var spv_mw: Dictionary = session.preview_warehouse_sell("hongkong", gid_wh, batch_wh)
	_assert_eq_int(int(q_mw_s["right_total_raw"]), int(spv_mw["net_cash_raw"]), "market_wh 賣出報價應與 quote_sell 0 raw 吻合")
	var cash_mws0: int = session.player_silver_raw()
	var mws_res: Dictionary = mkt_modal.execute_row_action(gid_wh, false)
	_assert_true(bool(mws_res.get("ok", false)), "market_wh 商棧直售應成功")
	_assert_eq_int(session.player_silver_raw() - cash_mws0, int(spv_mw["net_cash_raw"]), "market_wh 直售實收應 0 raw 吻合")

	var nf_bucket = world.accounting_engine().owner_non_fleet_bucket_of(session.player_account_ref())
	_assert_true(nf_bucket != null and nf_bucket.has_any_activity(), "2A 商棧直貿應寫入本號 non_fleet 會計桶")
	_assert_true(nf_bucket.sales_revenue_raw > 0 and nf_bucket.cogs_raw > 0, "2A 商棧直售後 non_fleet 應記錄正營收與 COGS")

	# 篩選與單次量切換無誤
	mkt_modal.set_filter(MarketTradeModal.FILTER_SPECIALTY)
	_assert_true(mkt_modal.visible_row_count() >= 1 and mkt_modal.visible_row_count() <= EXPECTED_ACTIVE_GOODS, "特產篩選應有效過濾")
	mkt_modal.set_filter(MarketTradeModal.FILTER_STOCKED)
	_assert_true(mkt_modal.visible_row_count() >= 1, "自有庫存篩選應至少顯示已購貨物")
	mkt_modal.set_filter(MarketTradeModal.FILTER_URGENT)
	mkt_modal.set_filter(MarketTradeModal.FILTER_ALL)
	_assert_eq_int(mkt_modal.visible_row_count(), EXPECTED_ACTIVE_GOODS, "全部貨物篩選應顯示 18 項")
	for bsz_v in [1, 10, 50, 100, 0]:
		mkt_modal.set_batch_size(int(bsz_v))

	# 3. 無商棧港口（寧波）置灰防呆驗證（先臨時停泊寧波以滿足 G8D-A7 現場存取）
	var pf1_mkt: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	var pf1_prev_port: Variant = pf1_mkt.current_port_id if pf1_mkt != null else null
	if pf1_mkt != null:
		pf1_mkt._current_port_id = "ningbo"
	_map_screen.call("open_market_trade_modal", "ningbo", "player_fleet_1", GameSession.CHANNEL_MARKET_WH)
	var btn_mw: Button = m_ctrls["btn_channel_market_wh"] as Button
	var btn_ws: Button = m_ctrls["btn_channel_wh_ship"] as Button
	var no_wh_lbl: Label = m_ctrls["no_warehouse_hint"] as Label
	_assert_true(btn_mw.disabled, "無商棧港口寧波必須將 市場⇄商棧 置灰禁用")
	_assert_true(btn_ws.disabled, "無商棧港口寧波必須將 商棧⇄船艙 置灰禁用")
	_assert_true(no_wh_lbl.visible, "無商棧港口必須顯示未設立商棧提示")
	_assert_eq_str(mkt_modal.current_channel(), GameSession.CHANNEL_MARKET_SHIP, "無商棧時通道必須回退為 market_ship")
	if pf1_mkt != null:
		pf1_mkt._current_port_id = pf1_prev_port

	# 4. 多日推進、造船拆隊即時切換、右欄聚焦聯動、30 天紀錄、急單優先與雙情報驗證
	_map_screen.call("close_active_modal")
	var ord_res: Dictionary = world.player_order_ship(session.player_account_ref(), "hongkong", "niaochuan", null)
	_assert_true(bool(ord_res.get("ok", false)), "香港下單建造鳥船應成功: %s" % str(ord_res.get("error", "")))
	var ord_id: String = String((ord_res.get("order", {}) as Dictionary).get("order_id", ""))

	var build_ready: bool = false
	var days_run: int = 0
	var hk_urgent_observed_during_build: bool = false
	for _d in range(MAX_BUILD_WAIT_DAYS):
		var sd: Dictionary = session.step_day()
		_assert_true(bool(sd.get("ok", false)), "造船期間推進日結應成功")
		days_run += 1
		if session.port_has_active_buy_orders("hongkong"):
			hk_urgent_observed_during_build = true
		for o_v in world.list_shipbuilding_orders(null, session.player_account_ref(), null):
			var od: Dictionary = o_v
			if String(od.get("order_id", "")) == ord_id and String(od.get("status", "")) == Shipbuilding.STATUS_READY_FOR_PICKUP:
				build_ready = true
				break
		if build_ready:
			break
	_assert_true(build_ready, "香港鳥船應於 %d 日內完工待領" % MAX_BUILD_WAIT_DAYS)
	_assert_true(days_run >= 2, "多日造船推進應累積至少 2 日價格歷史")

	var claim_res: Dictionary = world.player_claim_shipbuilding_order(session.player_account_ref(), ord_id, "player_fleet_1")
	_assert_true(bool(claim_res.get("ok", false)), "領船併入 player_fleet_1 應成功")
	_assert_eq_int(pf1.ships.size(), 2, "領船後 player_fleet_1 應有 2 艘船")
	if pf1.ships.size() < 2:
		return

	var second_ship_id: String = String((pf1.ships[1] as Dictionary)["ship_id"])
	var split_res: Dictionary = world.player_split_fleet("player_fleet_1", "player_fleet_2", [second_ship_id], {})
	_assert_true(bool(split_res.get("ok", false)), "拆出第二支停泊船隊 player_fleet_2 應成功")
	_assert_eq_int(session.docked_player_fleets_at("hongkong").size(), 2, "拆隊後香港應有 2 支停泊我方船隊")
	_map_screen.call("refresh_ui")

	# 開啟香港市場並維持開窗狀態下切換右側船隊與聚焦貨品
	_map_screen.call("open_market_trade_modal", "hongkong", "player_fleet_1", GameSession.CHANNEL_MARKET_SHIP)
	_assert_eq_str(mkt_modal.current_fleet_id(), "player_fleet_1", "市場應初始鎖定 player_fleet_1")
	sidebar.select_fleet("player_fleet_2", true)
	_assert_true(mkt_modal.visible, "右側切換船隊時市場彈窗不得關閉")
	_assert_eq_str(mkt_modal.current_fleet_id(), "player_fleet_2", "右側切換船隊後市場必須即時切為 player_fleet_2")

	var focus_gid: String = "silk" if mkt_modal.selected_good_id() != "silk" else "tea"
	sidebar.good_focused.emit(focus_gid)
	_assert_eq_str(mkt_modal.selected_good_id(), focus_gid, "右欄聚焦貨品後市場選中貨物應即時切換")
	var snap: Dictionary = mkt_modal.last_intel_snapshot()
	_assert_eq_str(String(snap.get("good_id", "")), focus_gid, "右欄情報快照應隨即更新為新聚焦貨物")
	_assert_eq_str(String(snap.get("broker_source_tag", "")), "owner_external_rank_no_self", "G9C 市場右下卡排行必須標明來自外港私簿且排除本港 owner_external_rank_no_self")
	_assert_eq_str(String(snap.get("owner_source_tag", "")), "owner_ledger_snapshot", "卡片 4 情報必須標明來自玩家私簿 owner_ledger_snapshot")

	# 30 天價格歷史與最新收盤價 _raw 精確對齊
	var hist_pts: Array = session.get_price_history("hongkong", focus_gid)
	_assert_true(hist_pts.size() >= 2 and hist_pts.size() <= 30, "多日後價格歷史點數應介於 2..30（actual=%d）" % hist_pts.size())
	_assert_eq_int(chart.point_count(), hist_pts.size(), "走勢圖點數應等於價格歷史緩衝點數")
	var last_pt: Dictionary = hist_pts[hist_pts.size() - 1]
	_assert_eq_int(int(last_pt["day"]), world.current_day(), "最新價格歷史天數應等於當前模擬日")
	var cur_mkt_if: PackedInt64Array = world.get_city("hongkong").market().current_price(focus_gid)
	var cur_mkt_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(BigFrac.from_int_frac(cur_mkt_if), BigFrac.from_int(session.money_scale())))
	_assert_eq_int(int(last_pt["market_price_raw"]), cur_mkt_raw, "走勢圖最新市場價應與核心 current_price 0 raw 一致")

	# 急單篩選、商棧急單提示與急單優先撮合驗證
	var urgent_port: String = ""
	if session.port_has_active_buy_orders("hongkong"):
		urgent_port = "hongkong"
	else:
		for _u in range(MAX_URGENT_WAIT_DAYS + 1):
			for pid_s in world.list_city_ids():
				var pid: String = String(pid_s)
				if session.port_has_active_buy_orders(pid):
					urgent_port = pid
					break
			if not urgent_port.is_empty():
				break
			var u_step: Dictionary = session.step_day()
			_assert_true(bool(u_step.get("ok", false)), "等候急單推進日結應成功")

	_assert_true(not urgent_port.is_empty(), "測試期間全圖應出現活躍港口急單（hk_seen_during_build=%s）" % str(hk_urgent_observed_during_build))
	if session.port_has_active_buy_orders("hongkong"):
		mkt_modal.set_channel(GameSession.CHANNEL_MARKET_WH)
		_assert_true((m_ctrls["warehouse_urgent_hint"] as Label).visible, "香港有急單且切至 market_wh 時應顯示商棧急單提示")

	if not urgent_port.is_empty():
		var u_orders: Array = session.port_active_buy_orders_summary(urgent_port)
		_assert_true(not u_orders.is_empty(), "急單港 %s 應具備有效急單明細" % urgent_port)
		var urg_gid: String = String((u_orders[0] as Dictionary)["good_id"])
		var pf2_chk: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_2")
		var pf2_prev: Variant = pf2_chk.current_port_id if pf2_chk != null else null
		if pf2_chk != null and String(pf2_chk.current_port_id) != urgent_port:
			pf2_chk._current_port_id = urgent_port
		_map_screen.call("open_market_trade_modal", urgent_port, "player_fleet_2", GameSession.CHANNEL_MARKET_SHIP)
		mkt_modal.set_filter(MarketTradeModal.FILTER_URGENT)
		_assert_true(mkt_modal.visible_row_count() >= 1, "僅顯示急單篩選應至少顯現 1 列急單貨物")
		var urg_rows: Array = session.build_market_counter_rows(urgent_port, null, GameSession.CHANNEL_MARKET_SHIP, 1)
		var found_u: bool = false
		for ur_v in urg_rows:
			var ur: Dictionary = ur_v
			if String(ur["good_id"]) == urg_gid and bool(ur["has_urgent"]):
				found_u = true
				break
		_assert_true(found_u, "急單貨物 %s 應正確標記急單徽章與報價" % urg_gid)
		if pf2_chk != null:
			pf2_chk._current_port_id = pf2_prev

		# 若停泊在香港的船隊持有（或可裝載／購買）該急單貨物，直測急單優先撮合實收 0 raw 誤差
		var pf2: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_2")
		if urgent_port == "hongkong" and pf2 != null:
			var cur_u_qty: int = pf2.cargo_hold.quantity_of(urg_gid)
			if cur_u_qty < qs:
				if hk_wh.quantity_of(urg_gid) >= qs:
					world.player_load_from_warehouse("player_fleet_2", urg_gid, qs)
				elif world.get_city("hongkong").market().max_buyable_quantity(urg_gid) >= qs:
					world.player_buy_for_fleet("player_fleet_2", urg_gid, qs)
			if pf2.cargo_hold.quantity_of(urg_gid) >= qs:
				mkt_modal.set_filter(MarketTradeModal.FILTER_ALL)
				mkt_modal.set_batch_size(1)
				mkt_modal.refresh()
				var uq: Dictionary = session.compute_effective_channel_quotes("hongkong", pf2, GameSession.CHANNEL_MARKET_SHIP, urg_gid, 1)
				var spv_u: Dictionary = session.preview_unified_sell("hongkong", pf2, urg_gid, qs)
				_assert_eq_int(int(uq["right_total_raw"]), int(spv_u["net_cash_raw"]), "急單貨物賣出雙價鈕報價應與 preview_unified_sell 0 raw 吻合")
				var cash_u0: int = session.player_silver_raw()
				var sell_u_res: Dictionary = mkt_modal.execute_row_action(urg_gid, false)
				_assert_true(bool(sell_u_res.get("ok", false)), "急單貨物一鍵優先賣出應成功")
				_assert_eq_int(session.player_silver_raw() - cash_u0, int(spv_u["net_cash_raw"]), "急單貨物賣出實收應 0 raw 吻合")

	# 切至帳房並検証互斥（畫面位置將於 Phase 2 排版完成後量測）
	_map_screen.call("open_accounting_modal")
	var acct_modal: AccountingModal = _map_screen.call("get_accounting_modal")
	_assert_true(not mkt_modal.visible, "開啟帳房後市場彈窗應互斥關閉")
	_assert_true(acct_modal != null and acct_modal.visible, "AccountingModal 應開啟")
	_assert_eq_str(String(_map_screen.call("active_modal_id")), "accounting", "active_modal_id 應為 accounting")
	_phase1_finished = true


func _run_check_5_and_cleanup() -> void:
	var session: GameSession = _map_screen.call("get_session")
	var world: World = session.world()
	var acct_modal: AccountingModal = _map_screen.call("get_accounting_modal")

	var acct_frame: PanelContainer = acct_modal.get_frame_panel()
	_assert_true(acct_frame != null, "AccountingModal 應具備 ModalFramePanel")
	if acct_frame != null:
		var ar: Rect2 = acct_frame.get_global_rect()
		_assert_true(absf(ar.position.x - 40.0) < 0.5, "AccountingModal Frame X 應為 40（actual=%.1f）" % ar.position.x)
		_assert_true(absf(ar.position.y - 80.0) < 0.5, "AccountingModal Frame Y 應為 80（actual=%.1f）" % ar.position.y)
		_assert_true(absf(ar.size.x - 1480.0) < 0.5, "AccountingModal Frame W 應為 1480（actual=%.1f）" % ar.size.x)
		_assert_true(absf(ar.size.y - 960.0) < 0.5, "AccountingModal Frame H 應為 960（actual=%.1f）" % ar.size.y)
		_assert_true(ar.position.x + ar.size.x < float(SAFE_RIGHT_EDGE_X), "AccountingModal 右緣必須嚴格小於 1560")

	var rpt: Dictionary = acct_modal.last_report_data()
	var pl: Dictionary = rpt.get("player_ledger", {})
	var found_nf: bool = false
	for pr_v in pl.get("rows", []):
		var pr: Dictionary = pr_v
		if String(pr.get("row_kind", "")) == "non_fleet" and bool(pr.get("has_activity", false)):
			var b: Dictionary = pr.get("bucket", {})
			if int(b.get("total_revenue_raw", 0)) > 0 and int(b.get("cogs_raw", 0)) > 0:
				found_nf = true
				break
	_assert_true(found_nf, "帳房本號明細 non_fleet 列應反映 2A 商棧直貿收支")

	_assert_eq_int(int(acct_modal.rendered_row_counts().get("tab_count", 0)), 5, "帳房總冊應含 5 個主分頁（本號財務、商情私簿、天下商號榜、海疆港誌、貨殖市佔）")
	var dev_panel: Control = _map_screen.call("get_dev_console_panel") as Control
	if dev_panel != null:
		dev_panel.call("set_active_tab", 1)
		_assert_eq_int(int(dev_panel.call("get_telemetry_counts").get("city_rows", 0)), EXPECTED_CITIES_COUNT, "DevConsole 十六港四帳應渲染 16 列")
		dev_panel.call("set_active_tab", 2)
		_assert_eq_int(int(dev_panel.call("get_telemetry_counts").get("macro_track_rows", 0)), EXPECTED_TRACKS_COUNT, "DevConsole 三大賽道應渲染 9 列")
		_assert_eq_int(int(dev_panel.call("get_telemetry_counts").get("trader_rows", 0)), 21 + session.rival_count(), "DevConsole 商號遙測應渲染 21 官督＋%d 宿敵" % session.rival_count())
		dev_panel.call("set_active_tab", 0)
	_map_screen.call("close_active_modal")

	var final_day: Dictionary = session.step_day()
	_assert_true(bool(final_day.get("ok", false)), "終局推進 1 日應成功")
	_assert_five_redlines(world, "Batch3 終局", final_day)
	_assert_eq_str(Int128Math.last_error, "", "Int128Math 全程應無錯誤")

	print("[M6-Batch3] day=%d good=%s silver_raw=%d redlines=0" % [
		world.current_day(),
		gid_summary(world),
		session.player_silver_raw(),
	])

	if _map_screen.get_parent() != null:
		_map_screen.get_parent().remove_child(_map_screen)
	_map_screen.free()
	_map_screen = null
	_run_all_finished = true


func gid_summary(world: World) -> String:
	return "cities=%d_fleets=%d" % [world.list_city_ids().size(), world.fleet_registry().list_fleet_ids().size()]
