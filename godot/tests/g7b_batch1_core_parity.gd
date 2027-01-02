extends SceneTree
## M7-2 (G7B) Batch 1 核心與存檔對照驗收測試：
##   1. 外港開立本號商棧（5,000 兩規費 -> MARS_POOL 與 non_fleet CapEx）、倉船雙軌成本互搬與修船禁止裝卸鎖；
##   2. 本號住宅立項、盤中自本港商棧與停泊船艙免稅直投建材（含原子扣減／撤單 PortBuyOrder）、竣工收租與方案 A 地租；
##   3. 本號工坊限特產＋啟用商品白名單（排除未啟用 cannons 與非特產）、必須設棧、專倉閉環生產與無冷卻六檔切換（100->60->0->100）及封存／復工；
##   4. 雙港自動循環航線（限價買賣、急單統銷、倉船裝卸、自動修船與固定上限環形日誌）；
##   5. 含外港商棧、在建工地（第 9 tick 盤中直投）、運作中玩家工坊與自動航線之存讀檔續跑 15 天（360 ticks）0 raw 精確對照，
##      以及移除 M7-2 自動航線新欄位之 v1 舊存檔向後相容載入與推進驗證。

const StrictJson = preload("res://core/io/strict_json.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Construction = preload("res://core/economy/construction.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const PlayerIndustryRules = preload("res://core/world/player_industry_rules.gd")
const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")

const PLAYER_ID: String = "player_1"
const FLEET_PRIMARY: String = "player_fleet_1"
const SHIP_PRIMARY: String = "player_ship_1"
const TEST_SEED: int = 42
const TEST_SAVE_UNIX: int = 1766200000
const TICKS_PER_DAY: int = 24
const MIDDAY_TARGET_TICK_IN_DAY: int = 9
const PARITY_RUN_DAYS: int = 15
const V1_ADVANCE_DAYS: int = 3
const EXPECTED_WAREHOUSE_FEE_TAELS: int = 5000
const EXPECTED_MAX_RECENT_LOGS: int = 20
const EXPECTED_PORT_COUNT: int = 18
const CAPACITY_TIER_FULL: int = 100
const CAPACITY_TIER_HIGH: int = 80
const CAPACITY_TIER_MID: int = 60
const CAPACITY_TIER_ZERO: int = 0
const INVALID_CAPACITY_TIER: int = 55
const SMALL_RING_LOG_CAP: int = 5
const RING_STRESS_ITEMS: int = 12
const MAX_WAIT_BUILD_DAYS: int = 20
const AUTO_ROUTE_TEST_DAYS: int = 10
const POST_COMPLETE_SETTLE_DAYS: int = 2
const TRANSFER_QTY_TEN: int = 10
const TRANSFER_QTY_FIVE: int = 5
const TRANSFER_QTY_TWO: int = 2
const PARTIAL_SUPPLY_ONE: int = 1
const AUTOROUTE_QTY_FIVE: int = 5

var _failed: int = 0


func _fail(msg: String) -> void:
	_failed += 1
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		var min_len: int = mini(actual.length(), expected.length())
		var diff_at: int = min_len
		for i in range(min_len):
			if actual[i] != expected[i]:
				diff_at = i
				break
		var a_snip: String = actual.substr(maxi(0, diff_at - 40), 160) if actual.length() > 260 else actual
		var e_snip: String = expected.substr(maxi(0, diff_at - 40), 160) if expected.length() > 260 else expected
		_fail("%s（diff_at=%d, len=%d/%d, actual='%s', expected='%s'）" % [msg, diff_at, actual.length(), expected.length(), a_snip, e_snip])


func _assert_redlines_zero(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功：%s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0 raw" % [label, rk])


func _build_test_world(home_port: String, ship_type_id: String, cash_text: String) -> Dictionary:
	var ov: Dictionary = {
		"seed_override": TEST_SEED,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": home_port,
			"fleet_id": FLEET_PRIMARY,
			"ship_id": SHIP_PRIMARY,
			"ship_type_id": ship_type_id,
			"starting_cash": cash_text,
			"create_home_warehouse": true,
		},
	}
	var res: Dictionary = WorldBuilder.load_and_build_world("", ov)
	_assert_true(bool(res.get("ok", false)), "建立測試世界應成功：%s" % String(res.get("error", "")))
	var built: Dictionary = res.get("built", {})
	if built.has("world") and built["world"] != null and built["world"].pirate_director() != null:
		built["world"].pirate_director().set_enabled(false)
	return built


func _canonical_world_json(world: World, label: String) -> String:
	var enc: Dictionary = WorldSave.encode_value(world.export_save_state())
	_assert_true(bool(enc.get("ok", false)), "%s 編碼世界快照應成功" % label)
	var js: Dictionary = StrictJson.stringify(enc["value"])
	_assert_true(bool(js.get("ok", false)), "%s StrictJson 序列化應成功" % label)
	return String(js.get("text", ""))


func _buy_into_warehouse(world: World, city_id: String, acct_ref: Array, wh: Warehouse, good_id: String, qty_raw: int) -> void:
	var sim = world.get_city(city_id)
	var mkt = sim.market()
	var led: Ledger = world.ledger()
	var idx: int = led.find_account(Ledger.AccountType.PLAYER, String(acct_ref[1]))
	var avail: int = mkt.max_buyable_quantity(good_id)
	var buy_q: int = mini(qty_raw, avail)
	if buy_q <= 0:
		return
	var rcpt: Dictionary = mkt.buy_from_city(world.active_round_index(), idx, good_id, buy_q, wh, null)
	_assert_true(not rcpt.is_empty(), "向 %s 市場買入 %s 入商棧應成功" % [city_id, good_id])
	if not rcpt.is_empty():
		var acc_r: Dictionary = world.accounting_engine().consume_events(rcpt.get("accounting_events", []))
		_assert_true(bool(acc_r.get("ok", false)), "市場直買入商棧記帳應成功")


func _sail_and_complete_at_port(world: World, fleet_id: String, dest_port_id: String, max_days: int = 12) -> bool:
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fleet_id)
	if fl == null:
		return false
	if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port_id:
		return true
	var max_ticks: int = max_days * TICKS_PER_DAY
	var ticks_used: int = 0
	if fl.status == Fleet.STATUS_DOCKED:
		var min_dep: int = fl.earliest_departure_tick(int(world.config()["port_min_stay_ticks"]))
		while world.current_tick() < min_dep and ticks_used < max_ticks:
			var t_res: Dictionary = world.advance_tick()
			if not bool(t_res.get("ok", false)):
				return false
			ticks_used += 1
		var dep_res: Dictionary = world.player_depart_fleet(fleet_id, dest_port_id)
		if not bool(dep_res.get("ok", false)):
			return false
	while ticks_used < max_ticks:
		var tr: Dictionary = world.advance_tick()
		if not bool(tr.get("ok", false)):
			return false
		ticks_used += 1
		if fl.status == Fleet.STATUS_DOCKED and String(fl.current_port_id) == dest_port_id:
			return true
	return false


func _player_pnl_summary(world: World) -> Dictionary:
	var exact: Dictionary = world.accounting_engine().export_exact_summary(world.to_accounting_ctx())
	var pt: Variant = exact.get("player_total", null)
	if pt is Dictionary:
		return pt as Dictionary
	return {}


func _player_non_fleet_capex_cash_raw(world: World) -> int:
	var acc = world.accounting_engine()
	var nf_map: Dictionary = acc.get("_owner_non_fleet_buckets")
	var key: String = "player:%s" % PLAYER_ID
	if nf_map.has(key):
		return int(nf_map[key].capex_construction_cash_raw)
	return 0


func _supply_site_completely(world: World, p_acct: Array, city_id: String, project_id: String, fleet_id: String, use_fleet_too: bool) -> void:
	var sites_res: Dictionary = world.list_player_construction_sites(p_acct, city_id)
	_assert_true(bool(sites_res.get("ok", false)), "查詢 %s 在建工地應成功" % city_id)
	var target_site: Dictionary = {}
	for s_v in sites_res.get("sites", []):
		if String((s_v as Dictionary)["project_id"]) == project_id:
			target_site = s_v as Dictionary
			break
	_assert_true(not target_site.is_empty(), "應找到建案 %s" % project_id)
	var wh: Warehouse = world.get_player_warehouse(city_id, PLAYER_ID)
	_assert_true(wh != null, "直投工地前應持有 %s 商棧" % city_id)
	var sim = world.get_city(city_id)
	var qs: int = int(world.config()["qty_scale"])
	var mats: Array = target_site["materials"] as Array
	for idx in range(mats.size()):
		var m: Dictionary = mats[idx] as Dictionary
		var gid: String = String(m["good_id"])
		var short_q: int = int(m["shortfall_raw"])
		if short_q <= 0:
			continue
		if use_fleet_too and idx == mats.size() - 1:
			var partial_wh: int = mini(PARTIAL_SUPPLY_ONE * qs, short_q - 1)
			if partial_wh > 0:
				_buy_into_warehouse(world, city_id, p_acct, wh, gid, partial_wh)
				var sr1: Dictionary = world.player_supply_construction_site_material(
					p_acct, city_id, project_id, World.SUPPLY_SOURCE_WAREHOUSE, "", gid, partial_wh
				)
				_assert_true(bool(sr1.get("ok", false)), "從商棧部分直投 %s 應成功" % gid)
				_assert_eq_int(int(sr1.get("reduced_buy_order_qty_raw", -1)), partial_wh, "部分直投後急單須等額扣減")
			var rem_q: int = short_q - partial_wh
			var buy_fl_res: Dictionary = world.player_buy_for_fleet(fleet_id, gid, rem_q)
			_assert_true(bool(buy_fl_res.get("ok", false)), "自市場購料入船艙補餘料應成功：%s" % gid)
			var sr2: Dictionary = world.player_supply_construction_site_material(
				p_acct, city_id, project_id, World.SUPPLY_SOURCE_FLEET, fleet_id, gid, rem_q
			)
			_assert_true(bool(sr2.get("ok", false)), "從船艙補足餘料應成功：%s" % gid)
			_assert_eq_int(int(sr2.get("reduced_buy_order_qty_raw", -1)), rem_q, "船艙直投後急單餘量須等額扣減")
			_assert_true(bool(sr2.get("material_completed", false)), "最後一筆餘料補齊後工地應轉入料齊 BUILDING")
		else:
			if wh.quantity_of(gid) < short_q and sim.market().max_buyable_quantity(gid) >= (short_q - wh.quantity_of(gid)):
				_buy_into_warehouse(world, city_id, p_acct, wh, gid, short_q - wh.quantity_of(gid))
			var have_q: int = mini(short_q, wh.quantity_of(gid))
			if have_q > 0:
				var sr: Dictionary = world.player_supply_construction_site_material(
					p_acct, city_id, project_id, World.SUPPLY_SOURCE_WAREHOUSE, "", gid, have_q
				)
				_assert_true(bool(sr.get("ok", false)), "從商棧直投 %s 應成功" % gid)


func _test_1_warehouse_and_repair_lock() -> void:
	var cfg_res: Dictionary = PlayerIndustryRules.load_config()
	_assert_true(bool(cfg_res.get("ok", false)), "載入 m7_m72_rules.json 應成功")
	var pir: Dictionary = cfg_res.get("config", {}) as Dictionary
	_assert_eq_int(int(pir.get("outport_warehouse_establish_fee_taels", -1)), EXPECTED_WAREHOUSE_FEE_TAELS, "外港商棧規費應為 5000 兩")
	_assert_true(bool(pir.get("player_workshop_ignore_ai_cooldown", false)), "玩家工坊應設定無 AI 冷卻")
	_assert_eq_int(int((pir["auto_route"] as Dictionary)["max_recent_logs"]), EXPECTED_MAX_RECENT_LOGS, "環形日誌預設上限應為 20")

	var built: Dictionary = _build_test_world("hongkong", "fuchuan", "100000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var ms: int = int(world.config()["money_scale"])
	var qs: int = int(world.config()["qty_scale"])
	var led: Ledger = world.ledger()
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, PLAYER_ID)

	# 重複開棧於香港必須被攔截
	var q_hk: Dictionary = world.quote_establish_player_warehouse(p_acct, "hongkong")
	_assert_true(bool(q_hk.get("ok", false)) and bool(q_hk["already_exists"]) and not bool(q_hk["can_establish"]), "香港已有商棧不可重複開立")
	var dup_res: Dictionary = world.player_establish_warehouse(p_acct, "hongkong")
	_assert_true(not bool(dup_res.get("ok", false)), "重複開立香港商棧必須失敗")

	# 資金不足開立福州商棧應被攔截
	var poor_built: Dictionary = _build_test_world("hongkong", "niaochuan", "100")
	var poor_world: World = poor_built["world"]
	var poor_res: Dictionary = poor_world.player_establish_warehouse(poor_built["player_account"], "yazhou")
	_assert_true(not bool(poor_res.get("ok", false)), "庫銀 100 兩不可開立 5,000 兩外港商棧")

	# 正常開立福州商棧
	var bal_before: int = led.balance_of(p_idx)
	var capex_before: int = int(_player_pnl_summary(world).get("capex_construction_cash_raw", 0))
	var nf_capex_before: int = _player_non_fleet_capex_cash_raw(world)
	var q_fz: Dictionary = world.quote_establish_player_warehouse(p_acct, "yazhou")
	_assert_true(bool(q_fz.get("ok", false)) and bool(q_fz["can_establish"]), "福州開立商棧報價應可開立")
	_assert_eq_int(int(q_fz["establish_fee_raw"]), EXPECTED_WAREHOUSE_FEE_TAELS * ms, "開棧費 raw 應為 5000 * money_scale")

	var est_res: Dictionary = world.player_establish_warehouse(p_acct, "yazhou")
	_assert_true(bool(est_res.get("ok", false)), "福州開立本號商棧應成功")
	_assert_eq_int(led.balance_of(p_idx), bal_before - EXPECTED_WAREHOUSE_FEE_TAELS * ms, "開棧後玩家餘額應實扣 5,000 兩")
	var capex_after: int = int(_player_pnl_summary(world).get("capex_construction_cash_raw", 0))
	var nf_capex_after: int = _player_non_fleet_capex_cash_raw(world)
	_assert_eq_int(capex_after - capex_before, EXPECTED_WAREHOUSE_FEE_TAELS * ms, "開棧費須記入玩家總帳 capex_construction_cash_raw")
	_assert_eq_int(nf_capex_after - nf_capex_before, EXPECTED_WAREHOUSE_FEE_TAELS * ms, "開棧費須記入 non_fleet 分部 capex_construction_cash_raw")
	_assert_true(world.get_player_warehouse("yazhou", PLAYER_ID) != null, "開棧後應立即取得福州玩家商棧")
	_assert_redlines_zero(world, "Suite1 開立福州商棧後")

	# 檢查 16 港摘要表
	var sum_res: Dictionary = world.list_player_warehouses_summary(p_acct)
	_assert_true(bool(sum_res.get("ok", false)), "查詢 16 港商棧總覽應成功")
	_assert_eq_int(int(sum_res["total_ports"]), EXPECTED_PORT_COUNT, "商棧總覽應涵蓋全圖 16 港")
	_assert_eq_int(int(sum_res["established_count"]), 2, "目前應已設立香港與福州共 2 座商棧")

	# 倉船雙軌成本互搬（香港買鹽 -> 卸 5 進香港商棧 -> 裝 2 回船艙）
	_assert_true(bool(world.player_buy_for_fleet(FLEET_PRIMARY, "salt", TRANSFER_QTY_TEN * qs).get("ok", false)), "香港買 10 單位鹽入船艙應成功")
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_PRIMARY)
	var hold_cost_10: int = fl.cargo_hold.total_cost_of("salt")
	var hold_extax_10: int = fl.cargo_hold.ex_tax_cost_raw_of("salt")
	_assert_true(hold_cost_10 > hold_extax_10, "含稅進貨總成本應大於未稅成本")

	_assert_true(bool(world.player_unload_to_warehouse(FLEET_PRIMARY, "salt", TRANSFER_QTY_FIVE * qs).get("ok", false)), "卸貨 5 單位進香港商棧應成功")
	var hk_wh: Warehouse = world.get_player_warehouse("hongkong", PLAYER_ID)
	_assert_eq_int(hk_wh.quantity_of("salt"), TRANSFER_QTY_FIVE * qs, "香港商棧應有 5 單位鹽")
	_assert_eq_int(
		fl.cargo_hold.total_cost_of("salt") + hk_wh.total_cost_of("salt"),
		hold_cost_10,
		"倉船互搬總業務成本總和必須守恆"
	)
	_assert_eq_int(
		fl.cargo_hold.ex_tax_cost_raw_of("salt") + hk_wh.accounting_cost_raw_of("salt"),
		hold_extax_10,
		"倉船互搬總未稅成本總和必須守恆"
	)

	_assert_true(bool(world.player_load_from_warehouse(FLEET_PRIMARY, "salt", TRANSFER_QTY_TWO * qs).get("ok", false)), "自香港商棧回裝 2 單位進船艙應成功")
	_assert_eq_int(hk_wh.quantity_of("salt"), (TRANSFER_QTY_FIVE - TRANSFER_QTY_TWO) * qs, "回裝後香港商棧應剩 3 單位鹽")
	_assert_redlines_zero(world, "Suite1 倉船雙向轉移後")

	# 航行至福州承接自然耗損，開修後驗證「修船期間禁止倉船裝卸鎖」
	_assert_true(_sail_and_complete_at_port(world, FLEET_PRIMARY, "yazhou", 12), "航行至福州停泊應成功")
	var rep_q: Dictionary = world.quote_fleet_repair(FLEET_PRIMARY)
	if bool(rep_q.get("ok", false)) and bool((rep_q["quote"] as Dictionary).get("can_repair", false)):
		var rep_res: Dictionary = world.player_repair_fleet(FLEET_PRIMARY)
		_assert_true(bool(rep_res.get("ok", false)), "福州手動修船應成功進入維修中")
		_assert_true(fl.is_repairing(world.current_tick()), "開修後該 tick 應處於維修中")
		var lock_unload: Dictionary = world.player_unload_to_warehouse(FLEET_PRIMARY, "salt", 1 * qs)
		_assert_true(not bool(lock_unload.get("ok", false)), "維修中應拒絕卸貨進商棧")
		_assert_eq_str(String(lock_unload.get("error", "")), Fleet.ERR_REPAIR_IN_PROGRESS, "維修中卸貨錯誤碼應為 FleetRepairInProgressError")
		# 先將一點鹽備入福州商棧，測試修船中裝貨同樣鎖住
		_buy_into_warehouse(world, "yazhou", p_acct, world.get_player_warehouse("yazhou", PLAYER_ID), "tea", 1 * qs)
		var lock_load: Dictionary = world.player_load_from_warehouse(FLEET_PRIMARY, "tea", 1 * qs)
		_assert_true(not bool(lock_load.get("ok", false)), "維修中應拒絕自商棧裝貨")
		_assert_eq_str(String(lock_load.get("error", "")), Fleet.ERR_REPAIR_IN_PROGRESS, "維修中裝貨錯誤碼應為 FleetRepairInProgressError")
		# 推進至修船結束後再確認解鎖成功
		while fl.is_repairing(world.current_tick()):
			_assert_true(bool(world.advance_tick().get("ok", false)), "推進修船時數應成功")
		_assert_true(bool(world.player_unload_to_warehouse(FLEET_PRIMARY, "salt", 1 * qs).get("ok", false)), "修船完畢後卸貨應立即解鎖")
		_assert_redlines_zero(world, "Suite1 修船鎖解除與卸貨後")


func _test_2_housing_supply_and_completion() -> void:
	var built: Dictionary = _build_test_world("hongkong", "fuchuan", "300000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]

	# 未在寧波開棧，建房必須被攔截
	var no_wh_h: Dictionary = world.player_build_housing(p_acct, "ningbo")
	_assert_true(not bool(no_wh_h.get("ok", false)), "無商棧之港口不可興建住宅")
	_assert_eq_str(String(no_wh_h.get("error", "")), World.ERR_PERMISSION, "無商棧建房錯誤碼應為 PermissionError")

	# 資金不足之測試世界不可建房
	var poor_built: Dictionary = _build_test_world("hongkong", "niaochuan", "1")
	var poor_h: Dictionary = (poor_built["world"] as World).player_build_housing(poor_built["player_account"], "hongkong")
	_assert_true(not bool(poor_h.get("ok", false)), "庫銀不足時不可興建住宅")
	_assert_eq_str(String(poor_h.get("error", "")), World.ERR_INSUFFICIENT_FUNDS, "庫銀不足建房錯誤碼應為 InsufficientFundsError")

	# 在福州開立商棧並啟動住宅建案
	_assert_true(bool(world.player_establish_warehouse(p_acct, "yazhou").get("ok", false)), "福州開棧應成功")
	_assert_true(_sail_and_complete_at_port(world, FLEET_PRIMARY, "yazhou", 12), "帆船赴福州停泊應成功")

	var q_h: Dictionary = world.quote_player_housing_construction(p_acct, "yazhou")
	_assert_true(bool(q_h.get("ok", false)) and bool(q_h["can_build"]), "福州商棧齊備應可報價建房")
	var start_h: Dictionary = world.player_build_housing(p_acct, "yazhou")
	_assert_true(bool(start_h.get("ok", false)), "福州住宅立項應成功")
	var proj: Dictionary = start_h["project"]
	var pid: String = String(proj["project_id"])
	_assert_eq_str(String(proj["status"]), Construction.STATUS_GATHERING_MATERIALS, "剛立項住宅應在籌料階段並掛出急單")

	# 核驗 buy_order_book 確實有對應急單
	var fz_sim = world.get_city("yazhou")
	var bo_book = fz_sim.buy_order_book()
	var oid_list: Array = []
	for pair in proj["buy_order_ids"]:
		if pair[1] != null:
			oid_list.append(String(pair[1]))
			_assert_true(bo_book.has_order(String(pair[1])), "住宅籌料急單應已掛入港口收購簿")
	_assert_true(not oid_list.is_empty(), "空倉開建住宅應掛出建材急單")

	# 推進至盤中第 9 tick，混合自福州商棧與停泊船艙直投完料
	while (world.current_tick() % TICKS_PER_DAY) != MIDDAY_TARGET_TICK_IN_DAY:
		_assert_true(bool(world.advance_tick().get("ok", false)), "推進至第 9 tick 應成功")
	_supply_site_completely(world, p_acct, "yazhou", pid, FLEET_PRIMARY, true)

	# 確認所有綁定急單已原子撤單歸零，防止 AI 商船重複交貨破帳
	for oid_s in oid_list:
		_assert_true(not bo_book.has_order(oid_s), "料齊後綁定急單 %s 必須已被撤單移除" % oid_s)
	_assert_redlines_zero(world, "Suite2 盤中第 9 tick 住宅料齊轉入施工")

	# 推進至住宅完工
	var buildings_before: int = fz_sim.housing_buildings().size()
	for _d in range(MAX_WAIT_BUILD_DAYS):
		_assert_true(bool(world.advance_day().get("ok", false)), "住宅施工推進日結應成功")
		if fz_sim.housing_buildings().size() > buildings_before:
			break
	_assert_true(fz_sim.housing_buildings().size() > buildings_before, "玩家住宅應按期落成進入城市")

	# 確認能找到玩家所屬住宅且在後續結算產生房租收入與地租
	var found_player_house: bool = false
	for hb_v in fz_sim.housing_buildings():
		var hb = hb_v
		if String(hb.owner_account[0]) == "player" and String(hb.owner_account[1]) == PLAYER_ID:
			found_player_house = true
			break
	_assert_true(found_player_house, "落成後住宅持有人應為 player:player_1")

	for _d2 in range(POST_COMPLETE_SETTLE_DAYS):
		_assert_true(bool(world.advance_day().get("ok", false)), "住宅落成後續跑收租應成功")
	var pnl: Dictionary = _player_pnl_summary(world)
	_assert_true(int(pnl.get("rent_income_raw", 0)) > 0, "玩家住宅落成後應產生真實房租收入")
	_assert_true(int(pnl.get("land_rent_raw", 0)) > 0, "啟用方案 A 地租時玩家住宅應實扣每日地租")
	_assert_redlines_zero(world, "Suite2 住宅完工收租與繳納地租後")


func _test_3_workshop_whitelist_and_control() -> void:
	var built: Dictionary = _build_test_world("hongkong", "fuchuan", "400000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]

	# 香港白名單檢核：禁非特產 (silk)；Stage1_G9A 後 cannons 已正式啟用且為香港特產
	var non_spec: Dictionary = world.quote_player_workshop_construction(p_acct, "hongkong", "silk")
	_assert_true(not bool(non_spec.get("ok", false)), "香港不可興建非特產 silk 工坊")
	var cannons_q: Dictionary = world.quote_player_workshop_construction(p_acct, "hongkong", "cannons")
	_assert_true(bool(cannons_q.get("ok", false)), "Stage1_G9A 已啟用商品 cannons 且屬香港特產應可報價興建工坊")
	var list_hk: Dictionary = world.list_player_buildable_workshops(p_acct, "hongkong")
	_assert_true(bool(list_hk.get("ok", false)), "查詢香港可建工坊應成功")
	var opt_ids: Array = []
	for opt_v in list_hk["options"]:
		opt_ids.append(String((opt_v as Dictionary)["output_good_id"]))
	_assert_true(opt_ids.has("salt"), "香港可建工坊應包含 salt")
	_assert_true(opt_ids.has("cannons"), "Stage1_G9A 後香港可建工坊列表應包含 cannons")
	_assert_true(not opt_ids.has("silk"), "香港可建工坊列表不得暴露非特產 silk")

	# 寧波無商棧不可建廠
	var no_wh_ws: Dictionary = world.player_build_workshop(p_acct, "ningbo", "tea")
	_assert_true(not bool(no_wh_ws.get("ok", false)), "無商棧港口不可興建工坊")

	# 安平（dist=36，貧民勞力餘量充裕）開棧並興建木材 timber 工坊（免前置原料、專倉閉環生產）
	_assert_true(bool(world.player_establish_warehouse(p_acct, "anping").get("ok", false)), "安平開棧應成功")
	_assert_true(_sail_and_complete_at_port(world, FLEET_PRIMARY, "anping", 12), "赴安平停泊應成功")

	var ws_start: Dictionary = world.player_build_workshop(p_acct, "anping", "timber")
	_assert_true(bool(ws_start.get("ok", false)), "安平特產 timber 工坊立項應成功")
	var ws_pid: String = String((ws_start["project"] as Dictionary)["project_id"])
	_supply_site_completely(world, p_acct, "anping", ws_pid, FLEET_PRIMARY, true)

	for _d in range(MAX_WAIT_BUILD_DAYS):
		_assert_true(bool(world.advance_day().get("ok", false)), "工坊施工日結應成功")
		var grp_chk: Dictionary = world.inspect_player_workshop_groups(p_acct, "anping")
		if not (grp_chk["groups"] as Array).is_empty():
			break

	var grp1: Dictionary = world.inspect_player_workshop_groups(p_acct, "anping")
	_assert_true(not (grp1["groups"] as Array).is_empty(), "玩家工坊應如期落成")
	var g_info: Dictionary = (grp1["groups"] as Array)[0]
	_assert_eq_int(int(g_info["capacity_pct"]), CAPACITY_TIER_FULL, "落成初期工坊應為 100% 滿產")
	var ws_id: String = String(((g_info["workshops"] as Array)[0] as Dictionary)["workshop_id"])

	# 先清空（或記下）玩家商棧當下木材庫存，跑 2 天驗證產出專倉入庫與地租／工資計入
	var fz_wh: Warehouse = world.get_player_warehouse("anping", PLAYER_ID)
	var stock_before: int = fz_wh.quantity_of("timber")
	var acct_before: int = fz_wh.accounting_cost_raw_of("timber")
	var lr_before: int = int(_player_pnl_summary(world).get("land_rent_raw", 0))
	for _p in range(POST_COMPLETE_SETTLE_DAYS):
		_assert_true(bool(world.advance_day().get("ok", false)), "玩家工坊開工日結應成功")
	var stock_after: int = fz_wh.quantity_of("timber")
	_assert_true(stock_after > stock_before, "玩家工坊產出之 timber 須直接入玩家商棧（閉環不丟進城倉）")
	_assert_true(fz_wh.accounting_cost_raw_of("timber") > acct_before, "G33 吸收成本制：產出期間工資與地租須資本化計入商棧存貨成本")
	var lr_delta: int = int(_player_pnl_summary(world).get("land_rent_raw", 0)) - lr_before
	_assert_true(lr_delta > 0 and lr_delta < 1600, "G33 防雙重扣費：第 1 日招工空轉地租列 OpEx（800），第 2 日有產出地租資本化不重複列 OpEx（actual=%d）" % lr_delta)
	_assert_redlines_zero(world, "Suite3 玩家工坊閉環生產後")

	# 測試無冷卻六檔產能連續單日切換：100 -> 60 -> 0 -> 100（非法 55 檔須拒絕）
	var bad_cap: Dictionary = world.player_set_workshop_capacity(p_acct, "anping", "timber", INVALID_CAPACITY_TIER)
	_assert_true(not bool(bad_cap.get("ok", false)), "不在六檔內的產能數值（55%）應被拒絕")

	var cap60: Dictionary = world.player_set_workshop_capacity(p_acct, "anping", "timber", CAPACITY_TIER_MID)
	_assert_true(bool(cap60.get("ok", false)), "調降至 60% 產能應立即成功（無 AI 冷卻）")
	var grp60: Dictionary = (world.inspect_player_workshop_groups(p_acct, "anping")["groups"] as Array)[0]
	_assert_eq_int(int(grp60["capacity_pct"]), CAPACITY_TIER_MID, "群組產能應立即反映為 60%")
	_assert_true(bool(world.advance_day().get("ok", false)), "60% 產能日結應成功")

	# 次日直接切至 0% 封存，再驗證停產期間商棧木材不增加但照繳地租
	var cap0: Dictionary = world.player_set_workshop_capacity(p_acct, "anping", "timber", CAPACITY_TIER_ZERO)
	_assert_true(bool(cap0.get("ok", false)), "次日直接調至 0% 封存應立即成功（無冷卻）")
	var grp0: Dictionary = (world.inspect_player_workshop_groups(p_acct, "anping")["groups"] as Array)[0]
	_assert_eq_int(int(grp0["capacity_pct"]), CAPACITY_TIER_ZERO, "切至 0% 後產能應為 0%")
	_assert_eq_int(int(grp0["mothballed_count"]), 1, "切至 0% 後應立即標記封存")
	var stock_moth_before: int = fz_wh.quantity_of("timber")
	var lr_moth_before: int = int(_player_pnl_summary(world).get("land_rent_raw", 0))
	_assert_true(bool(world.advance_day().get("ok", false)), "0% 封存日結應成功")
	_assert_eq_int(fz_wh.quantity_of("timber"), stock_moth_before, "封存當日工坊不應新增產出")
	_assert_true(int(_player_pnl_summary(world).get("land_rent_raw", 0)) > lr_moth_before, "封存期間仍須依方案 A 照繳地租")

	# 次日直接無冷卻復工至 100%（首日於 Step 7 復招工人，次日產出正式入庫）
	var cap100: Dictionary = world.player_set_workshop_capacity(p_acct, "anping", "timber", CAPACITY_TIER_FULL)
	_assert_true(bool(cap100.get("ok", false)), "次日無冷卻直接回復 100% 應成功")
	var grp100: Dictionary = (world.inspect_player_workshop_groups(p_acct, "anping")["groups"] as Array)[0]
	_assert_eq_int(int(grp100["capacity_pct"]), CAPACITY_TIER_FULL, "復工後應回復 100%")
	for _r_idx in range(POST_COMPLETE_SETTLE_DAYS):
		_assert_true(bool(world.advance_day().get("ok", false)), "復工後營運日結應成功")
	var grp_rehired: Dictionary = (world.inspect_player_workshop_groups(p_acct, "anping")["groups"] as Array)[0]
	_assert_true(int(grp_rehired["active_workers_sum"]) > 0, "復工後應於 Step 7 重新招募到工人")
	_assert_true(fz_wh.quantity_of("timber") > stock_moth_before, "復工後次日玩家商棧應恢復木材入庫")

	# 測試單棟封存與復工包裝及他方工坊權限保護
	var fz_sim = world.get_city("anping")
	var ai_ws_id: String = ""
	for w_v in fz_sim.workshops():
		var w = w_v
		if String(w.owner_account[0]) != "player":
			ai_ws_id = w.workshop_id
			break
	if not ai_ws_id.is_empty():
		var steal_res: Dictionary = world.player_mothball_workshop(p_acct, "anping", ai_ws_id)
		_assert_true(not bool(steal_res.get("ok", false)), "玩家不可封存城主或他人所屬工坊")
	_assert_true(bool(world.player_mothball_workshop(p_acct, "anping", ws_id).get("ok", false)), "封存本號單棟工坊應成功")
	_assert_true(bool(world.player_reopen_workshop(p_acct, "anping", ws_id).get("ok", false)), "復工本號單棟工坊應成功")
	_assert_redlines_zero(world, "Suite3 六檔調產與單棟封存復工完成")


func _test_4_auto_route_and_logs() -> void:
	var built: Dictionary = _build_test_world("hongkong", "fuchuan", "150000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var qs: int = int(world.config()["qty_scale"])

	_assert_true(bool(world.player_establish_warehouse(p_acct, "yazhou").get("ok", false)), "福州開棧應成功")
	var hk_wh: Warehouse = world.get_player_warehouse("hongkong", PLAYER_ID)
	_buy_into_warehouse(world, "hongkong", p_acct, hk_wh, "salt", AUTOROUTE_QTY_FIVE * qs)

	var cfg_res: Dictionary = world.configure_player_auto_route(FLEET_PRIMARY, {
		"route_name": "閩港鹽木循環線",
		"enabled": true,
		"auto_repair_enabled": true,
		"stops": [
			{
				"port_id": "hongkong",
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "timber", "quantity_raw": null, "price_limit": null},
					{"action_type": AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "good_id": "salt", "quantity_raw": AUTOROUTE_QTY_FIVE * qs, "price_limit": null},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "salt", "quantity_raw": AUTOROUTE_QTY_FIVE * qs, "price_limit": "50"},
				],
			},
			{
				"port_id": "yazhou",
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "salt", "quantity_raw": null, "price_limit": null},
					{"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, "good_id": "salt", "quantity_raw": AUTOROUTE_QTY_FIVE * qs, "price_limit": null},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "timber", "quantity_raw": AUTOROUTE_QTY_FIVE * qs, "price_limit": "50"},
				],
			},
		],
	})
	_assert_true(bool(cfg_res.get("ok", false)), "設定雙港自動循環航線應成功：%s" % String(cfg_res.get("error", "")))
	var ar_info: Dictionary = cfg_res["auto_route"]
	_assert_eq_str(String(ar_info["route_name"]), "閩港鹽木循環線", "自動航線名稱應相符")
	_assert_eq_int(int(ar_info["activated_day"]), world.active_round_index(), "啟用時應記錄 activated_day")
	_assert_eq_int(int(ar_info["max_recent_logs"]), EXPECTED_MAX_RECENT_LOGS, "預設環形日誌上限應由設定檔載入為 20")

	for _d in range(AUTO_ROUTE_TEST_DAYS):
		_assert_true(bool(world.advance_day().get("ok", false)), "自動航線 10 天巡航推進應成功")

	var insp: Dictionary = world.inspect_player_auto_route(FLEET_PRIMARY)
	_assert_true(bool(insp.get("ok", false)) and bool(insp.get("has_route", false)), "查詢玩家自動航線應存在")
	var logs: Array = (insp["auto_route"] as Dictionary)["recent_logs"] as Array
	_assert_true(logs.size() >= 2 and logs.size() <= EXPECTED_MAX_RECENT_LOGS, "自動航線應產出日誌且不超過 20 條（actual=%d）" % logs.size())

	# 驗證暫停／復航與環形緩衝裁剪上限
	_assert_true(bool(world.pause_player_auto_route(FLEET_PRIMARY).get("ok", false)), "暫停自動航線應成功")
	_assert_true(bool(world.resume_player_auto_route(FLEET_PRIMARY).get("ok", false)), "恢復自動航線應成功")
	var ctrl: AutoRoute.RouteController = world.get_player_auto_route(FLEET_PRIMARY)
	ctrl.set_max_recent_logs(SMALL_RING_LOG_CAP)
	for i in range(RING_STRESS_ITEMS):
		ctrl.append_log_entry({"day_index": i + 1, "tick_index": i, "event": World.AUTO_ROUTE_LOG_ACTION, "qty_raw": i + 1})
	_assert_eq_int(ctrl.recent_logs().size(), SMALL_RING_LOG_CAP, "環形日誌緩衝應嚴格裁剪至 max_recent_logs 上限")
	_assert_redlines_zero(world, "Suite4 自動航線運行與環形日誌檢核後")


func _test_5_15d_save_load_parity_and_v1() -> void:
	var built: Dictionary = _build_test_world("hongkong", "fuchuan", "500000")
	if built.is_empty():
		return
	var world: World = built["world"]
	var p_acct: Array = built["player_account"]
	var qs: int = int(world.config()["qty_scale"])

	# 1. 建立外港商棧（福州），並於香港興建一座鹽坊至落成並調為 80% 產能
	_assert_true(bool(world.player_establish_warehouse(p_acct, "yazhou").get("ok", false)), "Suite5 福州開棧應成功")
	var ws_start: Dictionary = world.player_build_workshop(p_acct, "hongkong", "salt")
	_assert_true(bool(ws_start.get("ok", false)), "Suite5 香港鹽坊立項應成功")
	var hk_ws_pid: String = String((ws_start["project"] as Dictionary)["project_id"])
	_supply_site_completely(world, p_acct, "hongkong", hk_ws_pid, FLEET_PRIMARY, false)
	for _d in range(MAX_WAIT_BUILD_DAYS):
		_assert_true(bool(world.advance_day().get("ok", false)), "Suite5 鹽坊施工日結應成功")
		if not (world.inspect_player_workshop_groups(p_acct, "hongkong")["groups"] as Array).is_empty():
			break
	_assert_true(bool(world.player_set_workshop_capacity(p_acct, "hongkong", "salt", CAPACITY_TIER_HIGH).get("ok", false)), "Suite5 香港鹽坊設為 80% 應成功")

	# 2. 於福州發起住宅（維持籌料中），並為船隊設定香港<->福州自動航線
	var h_res: Dictionary = world.player_build_housing(p_acct, "yazhou")
	_assert_true(bool(h_res.get("ok", false)), "Suite5 福州住宅立項應成功")
	var fz_h_pid: String = String((h_res["project"] as Dictionary)["project_id"])

	var ar_res: Dictionary = world.configure_player_auto_route(FLEET_PRIMARY, {
		"route_name": "存讀檔驗證線",
		"enabled": true,
		"auto_repair_enabled": true,
		"stops": [
			{
				"port_id": "hongkong",
				"actions": [
					{"action_type": AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, "good_id": "salt", "quantity_raw": AUTOROUTE_QTY_FIVE * qs, "price_limit": null},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "salt", "quantity_raw": AUTOROUTE_QTY_FIVE * qs, "price_limit": "50"},
				],
			},
			{
				"port_id": "yazhou",
				"actions": [
					{"action_type": AutoRoute.ACTION_SELL_TO_MARKET, "good_id": "salt", "quantity_raw": null, "price_limit": null},
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "timber", "quantity_raw": AUTOROUTE_QTY_FIVE * qs, "price_limit": "50"},
				],
			},
		],
	})
	_assert_true(bool(ar_res.get("ok", false)), "Suite5 設定自動航線應成功")

	# 3. 推進 1 天並停於次日盤中第 9 tick，於福州投料 1 件 timber 製造盤中 _pending_construction_consumed_raw
	for _t_pre in range(TICKS_PER_DAY):
		_assert_true(bool(world.advance_tick().get("ok", false)), "Suite5 預推進 1 天應成功")
	for _t_mid in range(MIDDAY_TARGET_TICK_IN_DAY):
		_assert_true(bool(world.advance_tick().get("ok", false)), "Suite5 推進至第 9 tick 應成功")
	_assert_eq_int(world.current_tick() % TICKS_PER_DAY, MIDDAY_TARGET_TICK_IN_DAY, "存檔前應精確停於第 9 tick")

	var fz_wh: Warehouse = world.get_player_warehouse("yazhou", PLAYER_ID)
	_buy_into_warehouse(world, "yazhou", p_acct, fz_wh, "timber", PARTIAL_SUPPLY_ONE * qs)
	var mid_sup: Dictionary = world.player_supply_construction_site_material(
		p_acct, "yazhou", fz_h_pid, World.SUPPLY_SOURCE_WAREHOUSE, "", "timber", PARTIAL_SUPPLY_ONE * qs
	)
	_assert_true(bool(mid_sup.get("ok", false)), "盤中第 9 tick 投料 1 單位 timber 應成功")
	_assert_redlines_zero(world, "Suite5 盤中第 9 tick 存檔前")

	# 4. 匯出存檔並還原為全新世界實例，立即比對 0 raw 等價與結構欄位
	var exp_res: Dictionary = WorldSave.export_world_save(
		built,
		{
			"save_label": "G7B_Midday_Parity",
			"save_kind": "manual",
			"saved_unix_sec": TEST_SAVE_UNIX,
			"seed": TEST_SEED,
			"initial_ship_type_id": "fuchuan",
		},
		{}
	)
	_assert_true(bool(exp_res.get("ok", false)), "Suite5 匯出存檔應成功：%s" % String(exp_res.get("error", "")))
	var save_json: String = String(exp_res["json_text"])
	var load_res: Dictionary = WorldSave.load_world_from_json(save_json)
	_assert_true(bool(load_res.get("ok", false)), "Suite5 自 JSON 還原世界應成功：%s" % String(load_res.get("error", "")))
	var restored_world: World = (load_res["built"] as Dictionary)["world"]

	_assert_eq_str(_canonical_world_json(restored_world, "剛還原"), _canonical_world_json(world, "原存檔"), "剛還原狀態須逐位元等價")
	var r_grp: Dictionary = (restored_world.inspect_player_workshop_groups(p_acct, "hongkong")["groups"] as Array)[0]
	_assert_eq_int(int(r_grp["capacity_pct"]), CAPACITY_TIER_HIGH, "還原後香港鹽坊產能應維持 80%")
	var r_ar: Dictionary = restored_world.inspect_player_auto_route(FLEET_PRIMARY)["auto_route"]
	_assert_eq_str(String(r_ar["route_name"]), "存讀檔驗證線", "還原後自動航線名稱應維持")
	_assert_eq_int(int(r_ar["activated_day"]), int((world.inspect_player_auto_route(FLEET_PRIMARY)["auto_route"] as Dictionary)["activated_day"]), "還原後 activated_day 應維持")

	# 5. 原版與還原版同步推進 15 整天（360 ticks），驗證 0 raw 零漂移與五大紅線全 0
	var total_ticks: int = PARITY_RUN_DAYS * TICKS_PER_DAY
	for _t in range(total_ticks):
		_assert_true(bool(world.advance_tick().get("ok", false)), "原世界續跑 15 天應成功")
		_assert_true(bool(restored_world.advance_tick().get("ok", false)), "還原世界續跑 15 天應成功")
	_assert_redlines_zero(world, "Suite5 原世界續跑 15 天後")
	_assert_redlines_zero(restored_world, "Suite5 還原世界續跑 15 天後")
	_assert_eq_str(
		_canonical_world_json(restored_world, "還原續跑15天"),
		_canonical_world_json(world, "原版續跑15天"),
		"盤中第 9 tick 存讀檔續跑 15 天（360 ticks）全狀態須 0 raw 逐位元一致"
	)

	# 6. 移除 M7-2 自動航線 4 個新鍵模擬 v1 舊存檔載入與推進 3 天
	var v1_dict: Dictionary = (exp_res["save_dict"] as Dictionary).duplicate(true)
	var routes_map: Dictionary = (v1_dict["world_state"] as Dictionary).get("auto_routes", {}) as Dictionary
	for fid_k in routes_map:
		var r_d: Dictionary = routes_map[fid_k] as Dictionary
		r_d.erase("route_name")
		r_d.erase("activated_day")
		r_d.erase("max_recent_logs")
		r_d.erase("recent_logs")
	var v1_json: String = String(StrictJson.stringify(v1_dict)["text"])
	var v1_load: Dictionary = WorldSave.load_world_from_json(v1_json)
	_assert_true(bool(v1_load.get("ok", false)), "剝除 M7-2 自動航線新鍵之 v1 舊存檔應能相容載入：%s" % String(v1_load.get("error", "")))
	var v1_world: World = (v1_load["built"] as Dictionary)["world"]
	var v1_ar: Dictionary = v1_world.inspect_player_auto_route(FLEET_PRIMARY)["auto_route"]
	_assert_eq_str(String(v1_ar["route_name"]), "", "v1 舊存檔載入後 route_name 應回落空字串")
	_assert_eq_int(int(v1_ar["activated_day"]), AutoRoute.UNSET_ACTIVATED_DAY, "v1 舊存檔載入後 activated_day 應回落 -1")
	_assert_eq_int(int(v1_ar["max_recent_logs"]), EXPECTED_MAX_RECENT_LOGS, "v1 舊存檔載入後 max_recent_logs 應回落 20")
	for _d2 in range(V1_ADVANCE_DAYS):
		_assert_true(bool(v1_world.advance_day().get("ok", false)), "v1 舊存檔載入後續跑 3 天應成功")
	_assert_redlines_zero(v1_world, "Suite5 v1 舊存檔相容續跑 3 天後")


func _initialize() -> void:
	_test_1_warehouse_and_repair_lock()
	_test_2_housing_supply_and_completion()
	_test_3_workshop_whitelist_and_control()
	_test_4_auto_route_and_logs()
	_test_5_15d_save_load_parity_and_v1()

	if _failed > 0:
		printerr("[G7B-Batch1] 失敗項目數：%d" % _failed)
		quit(1)
		return
	print("[PASS] G7B Batch 1（外港商棧開立與修船鎖＋住宅建案雙源直投原子撤單＋特產工坊閉環六檔無冷卻＋自動航線環形日誌＋15 天第 9 tick 0 raw 對照與 v1 相容）全部通過")
	quit(0)
