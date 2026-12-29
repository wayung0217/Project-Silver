extends SceneTree
## G9C Stage 3 雙簿宏觀統計、牙行三分頁、帳房商情私簿、市場精算與公開特產全閉環煙霧測試：
##   (a) Tick 0 公開 18 港特產（含 weapons / cannons）於四畫面可見，且 0 洩漏 tick==0 價格與未探明要衝海寇；
##   (b) 航行／設棧後 port:<city> 與 owner:player 公私資訊不對稱、牙行三分頁及海上帳房分頁三（商情私簿）皆運作且零「唯讀」；
##   (c) 市場右中卡批量 1 / 10 / 50 / 最大 精算預覽與實扣/實得銀兩 0 raw 吻合，右下卡外港前三排行嚴格不含本港；
##   (d) 跨 Tick M7-3 物件池 get_instance_id() 零重建，五大紅線皆 0 raw。

const Fleet = preload("res://core/shipping/fleet.gd")
const BrokerMacroStats = preload("res://core/shipping/broker_macro_stats.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const BrokerGuildModal = preload("res://ui/world_map/broker_guild_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const MacroStatsTableView = preload("res://ui/world_map/macro_stats_table_view.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const HOME_PORT: String = "hongkong"
const OUTER_PORT: String = "nagasaki"
const MING_OUTER_PORT: String = "yuegang"
const TEST_SEED: int = 42
const TEST_CASH: String = "200000"

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _assert_five_redlines(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0 raw" % [label, rk])


func _assert_no_readonly_or_pipes(node: Node, label: String) -> void:
	if node == null:
		return
	var txt: String = ""
	if node is Label:
		txt = (node as Label).text
	elif node is Button:
		txt = (node as Button).text
	if not txt.is_empty():
		for banned in ["唯讀", "|", "×", "Lv.", "trader_"]:
			if banned in txt:
				_fail("%s 含禁用字 '%s': '%s'" % [label, banned, txt])
	for ch in node.get_children():
		_assert_no_readonly_or_pipes(ch, label)


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	var session := GameSession.new()
	var init_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_CASH,
		"player_display_name": "銀海測試號",
	})
	_assert_true(bool(init_res.get("ok", false)), "開局應成功: %s" % String(init_res.get("error", "")))
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var scn: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen: Control = scn.instantiate() as Control
	root.add_child(screen)
	await process_frame
	await process_frame

	var world: World = session.world()
	var mkt_modal: MarketTradeModal = screen.call("get_market_modal") as MarketTradeModal
	var bg_modal: BrokerGuildModal = screen.call("get_broker_guild_modal") as BrokerGuildModal
	var acc_modal: AccountingModal = screen.call("get_accounting_modal") as AccountingModal
	var ar_modal: AutoRouteModal = screen.call("get_auto_route_modal") as AutoRouteModal

	# ── (a) Tick 0 公開 18 港特產與零洩漏 ──
	var all_cids: PackedStringArray = session.all_city_ids_sorted()
	_assert_eq_int(all_cids.size(), 18, "動態海圖應有 18 港")
	var goods: Array = session.active_goods_list()
	_assert_eq_int(goods.size(), 20, "活躍貨物應有 20 項")

	# 1. 港口浮窗：未探明外港長崎仍公開特產，且不可進入城內
	var pop_d: Dictionary = session.build_port_info_popup_data(OUTER_PORT)
	_assert_true(not bool(pop_d.get("can_enter_city", true)), "開局無船無棧長崎不可進入城內")
	_assert_true(not (pop_d.get("specialty_goods", []) as Array).is_empty(), "開局未探明港浮窗仍應公開特產")

	# 2. 自動航線下拉與停靠港：公開特產
	var pf1_id: String = "player_fleet_1"
	var ar_d: Dictionary = session.build_fleet_auto_route_ui_data(pf1_id)
	var found_opt_spec: bool = false
	for po_v in (ar_d.get("port_options", []) as Array):
		var po: Dictionary = po_v as Dictionary
		if String(po.get("city_id", "")) == OUTER_PORT and not String(po.get("specialty_names_text", "")).is_empty():
			found_opt_spec = true
	_assert_true(found_opt_spec, "自動航線選單應公開外港特產")
	screen.call("open_auto_route_modal", pf1_id)
	await process_frame
	_assert_true(ar_modal != null and ar_modal.visible, "AutoRouteModal 應可開啟")
	screen.call("close_active_modal")
	await process_frame

	# 3. 市場：公開特產產地（含 weapons / cannons 查詢不報錯）
	var wp_origins: Array = session.public_specialty_origin_ports("weapons")
	var cn_origins: Array = session.public_specialty_origin_ports("cannons")
	_assert_true(wp_origins is Array and cn_origins is Array, "兵器與火炮特產產地查詢應安全回傳")
	var rice_origins: Array = session.public_specialty_origin_ports("rice")
	_assert_true(not rice_origins.is_empty(), "稻米應具公開特產港")

	# 4. 牙行：未探明外港價格嚴格遮蔽，且十三要衝無偷讀未目擊海寇
	screen.call("open_broker_guild_modal", "rice", BrokerGuildModal.TAB_DETAILS)
	await process_frame
	bg_modal.set_details_subview(BrokerGuildModal.SUB_BY_GOOD)
	await process_frame
	var bg_prices: Array = bg_modal.get_last_data().get("price_rows", []) as Array
	var nag_row: Dictionary = {}
	for r_v in bg_prices:
		if String((r_v as Dictionary).get("city_id", "")) == OUTER_PORT:
			nag_row = r_v as Dictionary
	_assert_true(not nag_row.is_empty() and bool(nag_row.get("known", false)) and not bool(nag_row.get("is_live", true)) and String(nag_row.get("freshness_text", "")) == "開局快照" and "兩" in String(nag_row.get("price_text", "")), "G39-W1B: 開局長崎應顯示第 0 天基準快照且標示開局快照（actual=%s）" % str(nag_row))

	bg_modal.set_details_subview(BrokerGuildModal.SUB_BY_PORT)
	bg_modal.set_selected_port(OUTER_PORT)
	await process_frame
	var nag_det: Dictionary = bg_modal.get_last_data().get("port_detail", {}) as Dictionary
	_assert_true(not String(nag_det.get("specialties_text", "")).is_empty() and String(nag_det.get("specialties_text", "")) != "—", "牙行按海港查閱長崎應公開特產")
	_assert_true(bool(nag_det.get("known", false)) and not bool(nag_det.get("is_live", true)) and String(nag_det.get("freshness_text", "")) == "開局快照", "G39-W1B: 牙行按海港查閱長崎應為開局基準快照")

	bg_modal.set_active_tab(BrokerGuildModal.TAB_CIRCLES)
	await process_frame
	var rumors: Array = bg_modal.get_last_data().get("chokepoint_rumors", []) as Array
	var circles: Array = bg_modal.get_last_data().get("trade_circles", []) as Array
	_assert_eq_int(rumors.size(), 13, "十三要衝海寇風聞錄應有 13 筆")
	_assert_eq_int(circles.size(), 5, "五大通商圈總覽應有 5 圈")
	_assert_no_readonly_or_pipes(bg_modal, "BrokerGuildModal_TabCircles")

	# ── (b) 航行/設棧後雙簿不對稱 ＋ 帳房分頁三（商情私簿）於海上亦零「唯讀」 ──
	var bms: BrokerMacroStats = world.broker_macro_stats()
	var pf1: Fleet.FleetInstance = world.fleet_registry().get_fleet(pf1_id)
	var prev_port: String = String(pf1.current_port_id)
	pf1._current_port_id = MING_OUTER_PORT
	pf1._status = Fleet.STATUS_DOCKED
	var est_r: Dictionary = session.execute_establish_player_warehouse(MING_OUTER_PORT)
	_assert_true(bool(est_r.get("ok", false)), "停泊月港設商棧應成功: %s" % String(est_r.get("error", "")))
	pf1._current_port_id = prev_port
	pf1._status = Fleet.STATUS_SAILING
	for _d in range(3):
		session.step_day()

	var p_sum: Dictionary = bms.build_book_summary(world, BrokerMacroStats.port_book_id(HOME_PORT), BrokerMacroStats.PERIOD_CURRENT)
	var pl_sum: Dictionary = bms.build_book_summary(world, BrokerMacroStats.PLAYER_BOOK_ID, BrokerMacroStats.PERIOD_CURRENT)
	_assert_true(int((pl_sum["coverage"] as Dictionary)["known_ports"]) >= 2, "玩家私簿設棧後應覆蓋至少 2 港（香港與月港）")
	_assert_true(int((p_sum["coverage"] as Dictionary)["known_ports"]) >= 1, "香港公簿應至少覆蓋本港")

	bg_modal.set_active_tab(BrokerGuildModal.TAB_MACRO)
	await process_frame
	var mt: MacroStatsTableView = bg_modal.get_macro_table()
	_assert_true(mt != null, "牙行分頁一應掛載 MacroStatsTableView")
	var macro_ids_before: Array[int] = mt.row_pool_instance_ids()
	for sc in [MacroStatsTableView.SCOPE_PORT, MacroStatsTableView.SCOPE_PLAYER, MacroStatsTableView.SCOPE_DIFF]:
		mt.set_scope(sc, true)
		await process_frame
	_assert_no_readonly_or_pipes(bg_modal, "BrokerGuildModal_TabMacro")

	screen.call("open_accounting_modal", AccountingModal.TAB_PRIVATE_INTEL)
	await process_frame
	var acc_tbl: MacroStatsTableView = acc_modal.get_private_intel_table()
	_assert_true(acc_tbl != null and acc_tbl.scope_id() == MacroStatsTableView.SCOPE_PLAYER, "帳房分頁三應鎖定 owner:player 私簿")
	_assert_no_readonly_or_pipes(acc_modal, "AccountingModal_PrivateIntel")

	# ── (c) 市場批量 1 / 10 / 50 / 最大 精算預覽 0 raw 實扣吻合 ＋ 外港排行不含本港 ──
	pf1._current_port_id = HOME_PORT
	pf1._status = Fleet.STATUS_DOCKED
	screen.call("open_market_trade_modal", HOME_PORT, pf1_id, GameSession.CHANNEL_MARKET_SHIP)
	await process_frame

	var test_gid: String = "rice"
	mkt_modal.select_good(test_gid)
	await process_frame
	var snap_hk: Dictionary = mkt_modal.last_intel_snapshot()
	for bs_v in (snap_hk.get("broker_top_sell", []) as Array):
		_assert_true(String((bs_v as Dictionary).get("city_id", "")) != HOME_PORT, "市場高賣排行嚴格不含本港")
	for bb_v in (snap_hk.get("broker_top_buy", []) as Array):
		_assert_true(String((bb_v as Dictionary).get("city_id", "")) != HOME_PORT, "市場低買排行嚴格不含本港")
	_assert_true(not String(snap_hk.get("specialty_origin_text", "")).is_empty(), "市場右下卡應顯示公開特產產地")
	_assert_true(snap_hk.has("base_price_raw") and int(snap_hk["base_price_raw"]) > 0, "市場快照應含基準價 base_price_raw")

	for bsz in [1, 10, 50, 0]:
		mkt_modal.set_batch_size(bsz)
		await process_frame
		var pv_b: Dictionary = session.build_market_batch_preview(HOME_PORT, pf1, GameSession.CHANNEL_MARKET_SHIP, test_gid, bsz)
		if int(pv_b["buy_eff_units"]) > 0:
			var c_before: int = session.player_silver_raw()
			var r_buy: Dictionary = mkt_modal.execute_row_action(test_gid, true)
			_assert_true(bool(r_buy.get("ok", false)), "市場批量 %d 買入應成功" % bsz)
			_assert_eq_int(c_before - session.player_silver_raw(), int(pv_b["buy_total_raw"]), "批量 %d 買入實扣應 0 raw 吻合預覽" % bsz)
			var pv_s: Dictionary = session.build_market_batch_preview(HOME_PORT, pf1, GameSession.CHANNEL_MARKET_SHIP, test_gid, bsz)
			var c_before_s: int = session.player_silver_raw()
			var r_sell: Dictionary = mkt_modal.execute_row_action(test_gid, false)
			_assert_true(bool(r_sell.get("ok", false)), "市場批量 %d 賣出應成功" % bsz)
			_assert_eq_int(session.player_silver_raw() - c_before_s, int(pv_s["sell_net_cash_raw"]), "批量 %d 賣出實得應 0 raw 吻合預覽" % bsz)

	_assert_no_readonly_or_pipes(mkt_modal, "MarketTradeModal_G9C")

	# ── (d) 跨 Tick 物件池穩定性與五大紅線 ──
	screen.call("open_broker_guild_modal", "rice", BrokerGuildModal.TAB_MACRO)
	await process_frame
	for _tk in range(4):
		session.step_tick()
		screen.call("refresh_ui")
		await process_frame
	var macro_ids_after: Array[int] = bg_modal.get_macro_table().row_pool_instance_ids()
	_assert_eq_int(macro_ids_after.size(), macro_ids_before.size(), "跨 Tick 後宏觀統計列池數量不變")
	for i in range(mini(macro_ids_before.size(), macro_ids_after.size())):
		_assert_eq_int(macro_ids_after[i], macro_ids_before[i], "跨 Tick 後宏觀統計列 %d 不應重建" % i)

	_assert_five_redlines(world, "G9C Stage 3 全閉環收官")

	if screen.get_parent() != null:
		screen.get_parent().remove_child(screen)
	screen.free()

	if _failures.is_empty():
		print("[PASS] G9C Stage 3 雙簿宏觀統計、牙行三分頁、帳房私簿與市場精算煙霧測試全數通過")
		quit(0)
	else:
		printerr("[FAIL] G9C Stage 3 共失敗 %d 項" % _failures.size())
		quit(1)
