extends SceneTree

## 《白銀世紀》G27 宿敵實業大商號總管、全圖急單即時廣播與商號榜修正煙霧測試。

const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const RivalFleetEvolver = preload("res://core/shipping/rival_fleet_evolver.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

var _passed: int = 0
var _failed: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s" % msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (actual=%d expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (actual=%s expected=%s)" % [msg, actual, expected])


func _assert_five_redlines(world: World, label: String) -> void:
	var vr: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(vr.get("ok", false)), "%s 五大紅線自檢須通過 (%s)" % [label, str(vr.get("error", ""))])


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	UIMotion.instant_mode = true
	var session := GameSession.new()
	var s_res: Dictionary = session.start_new_game(42, {
		"rival_count": 4,
		"rival_starting_preset_id": "wealthy",
	})
	_assert_true(bool(s_res.get("ok", false)), "GameSession 初始化成功")
	if not bool(s_res.get("ok", false)):
		quit(1)
		return
	var built: Dictionary = session._built
	var world: World = session.world()
	var dir = world.rival_tycoon_director()
	_assert_true(dir != null, "World 應掛載 RivalTycoonDirector")
	_assert_true(bool(dir.enabled()), "RivalTycoonDirector 預設啟用")

	var rival_ids: Array = dir.active_rival_ids()
	_assert_eq_int(rival_ids.size(), 4, "應有 4 家宿敵")
	var tid: String = String(rival_ids[0])
	var t_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], tid]
	var m_scale: int = int(world.config()["money_scale"])
	var q_scale: int = int(world.config()["qty_scale"])
	var cids: PackedStringArray = world.list_city_ids()
	var home_port: String = String(dir._rival_home_ports.get(tid, cids[0]))
	var player_home: String = String(session.player_home_port_id())
	var far_port: String = ""
	for cid_s in cids:
		if cid_s != home_port and cid_s != player_home and not session.has_live_port_access(cid_s):
			far_port = cid_s
			break
	if far_port.is_empty():
		far_port = cids[0] if cids[0] != home_port else cids[1]

	# 1. 開立 TRADER 私家商棧並驗證規費繳入市政公庫與會計 0 raw
	var fee_raw: int = 5000 * m_scale
	var est_res: Dictionary = world.establish_trader_warehouse(tid, home_port, fee_raw)
	_assert_true(bool(est_res.get("ok", false)), "宿敵應可開立私家商棧")
	var t_wh: Warehouse = world.get_trader_warehouse(home_port, tid)
	_assert_true(t_wh != null, "get_trader_warehouse 應能取回 TRADER 私倉")
	if t_wh != null:
		_assert_eq_int(t_wh.owner_type, Warehouse.OwnerType.TRADER, "私倉 owner_type 應為 TRADER")
	_assert_true(world.get_player_warehouse(home_port, tid) == null, "get_player_warehouse 不應誤回 TRADER 私倉")
	_assert_five_redlines(world, "建立TRADER私倉後")

	# 2. 在 far_port 掛一筆 TRADER 營建公開急單，驗證全圖即時廣播＋商號營建標籤＋迷霧守門
	var far_sim = world.get_city(far_port)
	var far_bo: BuyOrders = far_sim.buy_order_book()
	var ord: Dictionary = BuyOrders.make_order(
		"g27_test_trader_order", far_port, t_acct, BuyOrders.PURPOSE_CONSTRUCTION,
		"g27_proj_1", "timber", 5 * q_scale, [20, 1], 1, 0, null, null, "workshop"
	)
	_assert_true(not ord.is_empty(), "TRADER 營建急單建立成功")
	var bo_res: Dictionary = far_bo.add_order(ord)
	_assert_true(not bo_res.is_empty(), "TRADER 應可合法掛出公開營建急單")

	var hover_d: Dictionary = session.port_urgent_hover_card_data(far_port)
	_assert_true(bool(hover_d.get("live", false)), "全圖廣播啟用時，未駐留港口急單懸停小卡 live=true")
	var found_trader_issuer: bool = false
	for r_v in (hover_d.get("rows", []) as Array):
		if String((r_v as Dictionary).get("issuer_text", "")) == "商號營建":
			found_trader_issuer = true
			break
	_assert_true(found_trader_issuer, "懸停小卡應明確區分「商號營建」發單方標籤")

	var pop_d: Dictionary = session.build_port_info_popup_data(far_port)
	_assert_true(not (pop_d.get("urgent_orders", []) as Array).is_empty(), "未駐留港口浮窗資料應帶公開急單摘要")
	if not session.has_live_port_access(far_port):
		_assert_true(not bool(pop_d.get("can_enter_city", true)), "公開急單廣播不可解鎖進入城內")
		_assert_true("開局快照" in String(pop_d.get("population_text", "")) and not ("未探明" in String(pop_d.get("population_text", ""))), "G39-W1B: 外港人口應顯示開局基準快照（actual=%s）" % String(pop_d.get("population_text", "")))

	# 3. 驗證天下商號榜修正：不再漏算 TRADER 私家商棧數與庫存估值
	var rank_d: Dictionary = session.build_merchant_ranking_data(GameSession.MERCHANT_PERIOD_ALL, GameSession.MERCHANT_SORT_ASSETS)
	var found_rank_wh: bool = false
	for mr_v in (rank_d.get("rows", []) as Array):
		var mr: Dictionary = mr_v
		if String(mr.get("owner_id", "")) == tid:
			found_rank_wh = (int(mr.get("warehouses", 0)) >= 1)
			break
	_assert_true(found_rank_wh, "天下商號榜應正確計入宿敵 TRADER 私家商棧數量")

	# 4. 驗證城市資訊商棧總數計入 TRADER 私倉 & 即時視野城內視圖建築顯示宿敵商號字號
	var city_info: Dictionary = session.build_city_info_data(home_port)
	_assert_true(int((city_info.get("building_counts", {}) as Dictionary).get("warehouse", 0)) >= 2, "城市資訊商棧總數應計入 TRADER 私倉")
	if session.has_live_port_access(player_home):
		world.establish_trader_warehouse(tid, player_home, fee_raw)
		var view_d: Dictionary = session.city_grid_snapshot(player_home)
		var found_trader_bldg: bool = false
		var exp_short: String = session.trader_short_name(tid)
		for bv in (view_d.get("buildings", []) as Array):
			var bd: Dictionary = bv
			if String(bd.get("owner_id", "")) == tid and String(bd.get("owner_label_zh", "")) == exp_short:
				found_trader_bldg = true
				break
		_assert_true(found_trader_bldg, "即時視野城內宿敵建築應顯示商號字號 (%s)" % exp_short)

	# 5. 驗證雙軌 MerchantAutoRoute 可合法掛載至 TRADER 船隊並參與存讀檔閉環
	var fl_t = null
	for fl_v in world.fleet_registry().list_fleets():
		if String(fl_v.owner_account_ref[0]) == "trader" and String(fl_v.owner_account_ref[1]) == tid:
			fl_t = fl_v
			break
	_assert_true(fl_t != null, "應找到宿敵船隊")
	if fl_t != null:
		var stops: Array = [
			AutoRoute.make_stop(home_port, [AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, "rice")]),
			AutoRoute.make_stop(far_port, [AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, "rice")]),
		]
		var ctrl = AutoRoute.create_route(stops, world.sea_chart(), 0, true)
		_assert_true(ctrl != null, "建立 TRADER MerchantAutoRoute 成功")
		var sr: Dictionary = world.set_merchant_auto_route(fl_t.fleet_id, ctrl)
		_assert_true(bool(sr.get("ok", false)), "掛載 TRADER MerchantAutoRoute 成功")

	# 6. 存讀檔閉環＋續跑 24 ticks (1 天) 五大紅線全 0 raw
	var save_res: Dictionary = WorldSave.export_world_save(built)
	_assert_true(bool(save_res.get("ok", false)), "WorldSave 匯出成功 (%s)" % str(save_res.get("error", "")))
	if bool(save_res.get("ok", false)):
		var load_res: Dictionary = WorldSave.load_world_from_save_dict(save_res["save_dict"])
		_assert_true(bool(load_res.get("ok", false)), "WorldSave 還原成功 (%s)" % str(load_res.get("error", "")))
		if bool(load_res.get("ok", false)):
			var w2: World = load_res["built"]["world"]
			_assert_true(w2.get_trader_warehouse(home_port, tid) != null, "讀檔後 TRADER 私倉完整保留")
			if fl_t != null:
				_assert_true(w2.get_player_auto_route(fl_t.fleet_id) != null, "讀檔後 TRADER auto_route 完整保留")
			for _t in range(24):
				var tr: Dictionary = w2.advance_tick()
				_assert_true(bool(tr.get("ok", false)), "讀檔後續跑 tick 成功")
			_assert_five_redlines(w2, "存讀檔續跑24 ticks後")

	# 7. 驗證共用周轉金硬護欄
	var BigFracScript = preload("res://core/num/big_frac.gd")
	var g_chk: Dictionary = RivalFleetEvolver.compute_rival_capital_guard(world, tid, BigFracScript.from_int(2500), BigFracScript.from_int(15000))
	_assert_true(g_chk.has("floor_bf") and g_chk.has("available_bf"), "共用周轉金護欄回傳完整")

	print("[G27-SMOKE] passed=%d failed=%d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
