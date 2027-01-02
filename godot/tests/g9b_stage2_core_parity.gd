extends SceneTree
## G9B Stage 2 核心與存檔對照驗收測試：
##   1. 酒館水手池縮放與自然回補（與城市貧民人口脫鉤）、募兵安家銀入 MARS_POOL 與 OpEx.sailor_recruitment_raw、
##      缺員跛行航速倍率、低於 min_crew 禁航阻斷、海寇傳聞 pirate_rumors_for_port。
##   2. 軍械「配發即核銷」補給（商棧免稅優先＋市場補買含稅與 EVENT_MARKET_BUY 套用＋pending_armory 守恆 0 raw＋OpEx.armory_supply_raw）。
##   3. 1D 海戰對壘軸、雙邊同刻互沉零先手偏袒、三種彈藥（solid/chain/grape）效果、anti_boarding 鐵甲龜船（資料驅動）、
##      ESCAPED_STANDBY 不拆隊護航突圍與隨船貨物按艙容核銷、接舷耗械、生擒（capturable 且 < 8 艘）vs 擊沉鑿沉獎金、
##      破財議和（PIRATE_RANSOM -> MARS_POOL、40% 貨艙占比、48 時免劫護航）、GOV 零印鈔實支剿匪賞銀與聲望貢獻。
##   4. PirateDirector 威懾退避與剿滅後重生冷卻。
##   5. 戰中＋補械後 WorldSave 存讀檔（五大紅線 0 raw）、讀檔續跑 10 天與不中斷世界 0 誤差對照，
##      以及 "enabled": false 存讀檔往返保持測試。

const StrictJson = preload("res://core/io/strict_json.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Tavern = preload("res://core/world/tavern.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const PirateDirector = preload("res://core/world/pirate_director.gd")
const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")

const PLAYER_ID: String = "player_g9b"
const FLEET_ID: String = "pf_g9b_1"
const SHIP_ID_1: String = "ps_g9b_1"
const TEST_SEED: int = 101
const HOME_PORT: String = "hongkong"
const WEAPON_GOOD: String = "weapons"
const SILK_GOOD: String = "silk"
const INIT_CASH_TEXT: String = "200000"
const TEST_SAVE_UNIX: int = 1766300000
const CONTINUATION_DAYS: int = 10
const HULL_SCALE: int = 100
const DEFAULT_MAX_SHIPS: int = 8

var _failed: int = 0
var _passed: int = 0


func _pass(label: String) -> void:
	_passed += 1
	print("[PASS] %s" % label)


func _fail(msg: String) -> void:
	_failed += 1
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		var min_len: int = mini(actual.length(), expected.length())
		var first_diff: int = -1
		for i in range(min_len):
			if actual.unicode_at(i) != expected.unicode_at(i):
				first_diff = i
				break
		if first_diff < 0:
			first_diff = min_len
		var a_snip: String = actual.substr(maxi(0, first_diff - 40), 160) if actual.length() > 300 else actual
		var e_snip: String = expected.substr(maxi(0, first_diff - 40), 160) if expected.length() > 300 else expected
		_fail("%s (len=%d/%d, diff_at=%d, actual='%s', expected='%s')" % [msg, actual.length(), expected.length(), first_diff, a_snip, e_snip])


func _assert_redlines_zero(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功：%s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0 raw" % [label, rk])


func _pick_ship_type(ship_types: Dictionary, predicate: Callable) -> Dictionary:
	var keys: Array = ship_types.keys()
	keys.sort()
	for k in keys:
		var st: Dictionary = ship_types[k] as Dictionary
		if bool(predicate.call(st)):
			return st
	return {}


func _build_world(extra_overrides: Dictionary = {}) -> Dictionary:
	var ov: Dictionary = {
		"seed_override": TEST_SEED,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": HOME_PORT,
			"starting_cash": INIT_CASH_TEXT,
			"fleet_id": FLEET_ID,
			"ship_id": SHIP_ID_1,
			"ship_type_id": "fuchuan",
			"create_home_warehouse": true,
		},
	}
	for k in extra_overrides:
		ov[k] = extra_overrides[k]
	var br: Dictionary = WorldBuilder.load_and_build_world("", ov)
	_assert_true(bool(br.get("ok", false)), "load_and_build_world 失敗：%s" % String(br.get("error", "")))
	return br.get("built", {}) as Dictionary


func _test_tavern_and_armory() -> void:
	var built: Dictionary = _build_world({"pirate_director_enabled_override": false})
	var world: World = built["world"]
	var tv: Tavern = world.tavern_manager()
	var led: Ledger = world.ledger()
	var fl_reg: Fleet.FleetRegistry = world.fleet_registry()
	var fl: Fleet.FleetInstance = fl_reg.get_fleet(FLEET_ID)
	var acc = world.accounting_engine()
	var hk_sim = world.get_city(HOME_PORT)
	var q_scale: int = int(world.config()["qty_scale"])
	var m_scale: int = int(world.config()["money_scale"])

	# 0. 預先放入測試用武器並擷取會計初始基準，避免 recruit_sailors 後重覆覆寫現金基準
	var p_wh: Warehouse = world.get_player_warehouse(HOME_PORT, PLAYER_ID)
	p_wh.deposit_with_total_cost(WEAPON_GOOD, 2 * q_scale, 100 * m_scale, 100 * m_scale)
	# 對應更新 _day_start_goods 以維持盤中貨物基準守恆（模擬玩家既有商棧貨）
	world._day_start_goods[WEAPON_GOOD] = int(world._day_start_goods.get(WEAPON_GOOD, 0)) + 2 * q_scale
	hk_sim.city_warehouse().deposit_with_total_cost(WEAPON_GOOD, 10 * q_scale, 500 * m_scale, 500 * m_scale)
	world._day_start_goods[WEAPON_GOOD] = int(world._day_start_goods.get(WEAPON_GOOD, 0)) + 10 * q_scale
	acc.capture_initial_baselines(world.to_accounting_ctx())

	# 1. 水手池與城市貧民人口脫鉤 + 招募安家銀入 MARS_POOL + OpEx.sailor_recruitment_raw
	var poor_before: int = int(hk_sim.populations().get(0, 0))
	var pool_before: Dictionary = (tv.get_pool(HOME_PORT) as Dictionary).duplicate()
	_assert_true(int(pool_before["cap"]) >= 20, "酒館水手池上限應 >= pool_cap_min")

	var sh0: Dictionary = fl.ships[0] as Dictionary
	var st0: Dictionary = sh0["ship_type"] as Dictionary
	var min_c: int = int(st0["min_crew"])
	var max_c: int = int(st0["max_crew"])
	var under_c: int = maxi(1, min_c - 2)
	var swc: Dictionary = Fleet.ship_with_crew(sh0, under_c)
	_assert_true(bool(swc.get("ok", false)), "ship_with_crew 應成功")
	fl.replace_ships([swc["ship"]])
	_assert_true(not fl.has_min_crew_to_depart, "低於 min_crew 應無法出航")

	var normal_spd: PackedInt64Array = fl.speed_cells_per_tick
	var limp_spd: PackedInt64Array = world.fleet_effective_speed(fl)
	_assert_true(IntFrac.cmp(limp_spd, normal_spd) < 0, "缺員航速應低於正常航速")
	var dep_blk: Dictionary = world.depart_fleet_with_hooks(FLEET_ID, "yuegang", 10)
	_assert_true(not bool(dep_blk.get("ok", true)) and String(dep_blk.get("error", "")) == Fleet.ERR_INSUFFICIENT_CREW,
		"低於 min_crew 出航應回傳 ERR_INSUFFICIENT_CREW")

	var mars_idx: int = led.find_account(Ledger.AccountType.MARS_POOL, Ledger.MARS_POOL_ENTITY_ID)
	var mars_before: int = led.balance_of(mars_idx)
	var p_before: int = led.balance_of(fl.owner_account_idx)
	var hire_n: int = max_c - under_c
	var rec_r: Dictionary = tv.recruit_sailors(world, FLEET_ID, hire_n, "", 1)
	_assert_true(bool(rec_r.get("ok", false)), "recruit_sailors 應成功：%s" % String(rec_r.get("error", "")))
	var hired: int = int(rec_r["hired_count"])
	var cost_raw: int = int(rec_r["cost_raw"])
	_assert_true(hired > 0 and cost_raw > 0, "應募得水手並收取安家銀")
	_assert_eq_int(led.balance_of(mars_idx) - mars_before, cost_raw, "招募安家銀須轉入 MARS_POOL")
	_assert_eq_int(p_before - led.balance_of(fl.owner_account_idx), cost_raw, "招募安家銀須自船東錢包扣除")
	_assert_eq_int(int(hk_sim.populations().get(0, 0)), poor_before, "募兵嚴禁扣減城市貧民人口")
	var ob = acc.account_bucket_of(fl.owner_account_ref)
	_assert_eq_int(ob.sailor_recruitment_raw, cost_raw, "會計 OpEx.sailor_recruitment_raw 須精確相等")
	_assert_eq_int(int((tv.get_pool(HOME_PORT) as Dictionary)["available"]), int(pool_before["available"]) - hired, "水手池應減少 hired")

	# 2. 軍械「配發即核銷」補給（商棧優先免稅 + 市場補買含稅與 EVENT_MARKET_BUY）
	var arm_r: Dictionary = tv.supply_fleet_armory(world, FLEET_ID, 4, 200 * m_scale, 1)
	_assert_true(bool(arm_r.get("ok", false)), "supply_fleet_armory 應成功：%s" % String(arm_r.get("error", "")))
	_assert_eq_int(int(arm_r["weapons_from_warehouse"]), 2, "應優先從自家商棧免稅撥用 2 件武器")
	_assert_eq_int(int(arm_r["weapons_from_market"]), 2, "差額 2 件應從市場購買")
	_assert_eq_int(int(tv.pending_armory_consumed_raw().get(WEAPON_GOOD, 0)), 4 * q_scale, "4 件武器須全數登記至 pending_armory_consumed_raw")
	var ob_arm = acc.account_bucket_of(fl.owner_account_ref)
	_assert_true(ob_arm.armory_supply_raw > 0, "OpEx.armory_supply_raw 須 > 0")
	_assert_redlines_zero(world, "tavern_armory_midday")

	# 推進至日終確認水手池回補與日結守恆 0 raw
	var day_r: Dictionary = world.advance_day()
	_assert_true(bool(day_r.get("ok", false)), "酒館與軍械日結應成功：%s" % String(day_r.get("error", "")))
	_assert_true(tv.pending_armory_consumed_raw().is_empty(), "日結後 pending_armory 應已消費清空")
	_assert_true(int((tv.get_pool(HOME_PORT) as Dictionary)["available"]) >= int(pool_before["available"]) - hired, "日終水手池應自然回補")
	_assert_redlines_zero(world, "tavern_armory_eod")

	# 3. 驗證海寇傳聞
	var built_pd: Dictionary = _build_world({"pirate_director_enabled_override": true})
	var world_pd: World = built_pd["world"]
	var rumors: Array = world_pd.tavern_manager().pirate_rumors_for_port(world_pd, "yuegang")
	_assert_true(not rumors.is_empty(), "月港酒館應能聽到鄰近海寇傳聞")
	_pass("test_tavern_and_armory")


func _test_naval_combat_mechanics() -> void:
	var built: Dictionary = _build_world({"pirate_director_enabled_override": false})
	var world: World = built["world"]
	var nc: NavalCombat = world.naval_combat()
	var led: Ledger = world.ledger()
	var fl_reg: Fleet.FleetRegistry = world.fleet_registry()
	var st_map: Dictionary = built["ship_types"] as Dictionary
	var q_scale: int = int(world.config()["qty_scale"])
	var m_scale: int = int(world.config()["money_scale"])

	var st_anti: Dictionary = _pick_ship_type(st_map, func(st: Dictionary) -> bool: return bool(st.get("anti_boarding", false)))
	var st_cap: Dictionary = _pick_ship_type(st_map, func(st: Dictionary) -> bool: return bool(st.get("capturable", false)))
	var st_unarmed: Dictionary = _pick_ship_type(st_map, func(st: Dictionary) -> bool: return int(st.get("cannons", 0)) == 0)
	_assert_true(not st_anti.is_empty() and not st_cap.is_empty() and not st_unarmed.is_empty(), "資料驅動船型查詢須齊全")

	# A. 同時互沉（零先手偏袒）驗證（G24：白刃期間禁砲擊且 raider 殘血 <25% 會轉 retreat，改以距 25 失帆對轟驗證）
	var fl_m: Fleet.FleetInstance = fl_reg.get_fleet(FLEET_ID)
	var sh_m_low: Dictionary = Fleet.ship_with_hull_raw(fl_m.ships[0] as Dictionary, 100)["ship"]
	sh_m_low["max_hull_raw"] = 300
	fl_m.replace_ships([sh_m_low])
	var p_low: Dictionary = Fleet.make_ship("pir_low_1", st_cap, int(st_cap["standard_crew"]), HULL_SCALE, 100)["ship"]
	p_low["max_hull_raw"] = 300
	var b_sim: NavalCombat.BattleState = nc.start_battle(fl_m, "test_band_sim", "試戰海寇", [p_low], 0, "circle_ming", "試戰海域", 1, 1, false)
	var ms_sim: NavalCombat.CombatShipState = b_sim.merchant_ships[0] as NavalCombat.CombatShipState
	var ps_sim: NavalCombat.CombatShipState = b_sim.pirate_ships[0] as NavalCombat.CombatShipState
	ms_sim.x = BigFrac.from_int(0)
	ps_sim.x = BigFrac.from_int(25)
	ms_sim.sail_hp = 0
	ps_sim.sail_hp = 0
	ms_sim.order = NavalCombat.ORDER_SKIRMISH
	ps_sim.order = NavalCombat.ORDER_SKIRMISH
	var rep_sim: Variant = null
	for tick_i in range(2, 40):
		rep_sim = nc.step_battle_round(b_sim.battle_id, world, tick_i)
		if rep_sim != null:
			break
	_assert_true(rep_sim != null, "雙方殘血試戰應於回合內分出勝負")
	if rep_sim != null:
		var r_sim: Dictionary = rep_sim as Dictionary
		_assert_true((r_sim["pirate_ships_sunk"] as Array).size() == 1, "互沉測試中敵方應同時沉沒")
		_assert_true((r_sim["merchant_ships_sunk"] as Array).size() == 1, "互沉測試中我方應同時沉沒（零先手偏袒）")
		_assert_eq_str(String(r_sim["outcome"]), "defeat", "我方全滅結果應為 defeat")
		_assert_true(not fl_reg.has_fleet(FLEET_ID), "全滅後原船隊應被移除")

	# B. ESCAPED_STANDBY 零拆隊突圍 ＋ anti_boarding ＋ 三彈藥 ＋ 生擒 (< 8) ＋ GOV 零印鈔賞銀
	var s_esc: Dictionary = Fleet.make_ship("esc_anti_1", st_anti, int(st_anti["max_crew"]), HULL_SCALE)["ship"]
	var s_merch: Dictionary = Fleet.make_ship("esc_merch_1", st_unarmed, int(st_unarmed["standard_crew"]), HULL_SCALE)["ship"]
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var p_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], PLAYER_ID]
	var cf_r: Dictionary = fl_reg.create_fleet("pf_escort", p_idx, p_acct, HOME_PORT, [s_esc, s_merch], world.sea_chart(), 0, HOME_PORT)
	_assert_true(bool(cf_r.get("ok", false)), "建立護航船隊應成功")
	var fl_e: Fleet.FleetInstance = fl_reg.get_fleet("pf_escort")
	fl_e.set_armory_pts(fl_e.armory_pts_cap)
	# 放入貨物確認零損突圍不掉貨
	fl_e.cargo_hold.deposit_with_total_cost(SILK_GOOD, 10 * q_scale, 1000 * m_scale, 1000 * m_scale)
	world._day_start_goods[SILK_GOOD] = int(world._day_start_goods.get(SILK_GOOD, 0)) + 10 * q_scale

	# 測試鏈彈打帆／霰彈傷人（pirate 艦掛 15% 水手強制投降可生擒）
	var p_surr_ship: Dictionary = Fleet.make_ship("pir_cap_1", st_cap, maxi(1, int(st_cap["standard_crew"]) / 5), HULL_SCALE)["ship"]
	var b_win: NavalCombat.BattleState = nc.start_battle(fl_e, "test_band_win", "伏擊海寇", [p_surr_ship], 500, "circle_ming", "泉州外海", 2, 5, false)
	_assert_true(nc.set_ship_ammo(b_win.battle_id, "esc_anti_1", NavalCombat.AMMO_GRAPE), "切換霰彈應成功")
	_assert_true(nc.set_ship_order(b_win.battle_id, "esc_anti_1", NavalCombat.ORDER_BOARD), "護航艦接舷指令應成功")
	_assert_true(nc.set_ship_order(b_win.battle_id, "esc_merch_1", NavalCombat.ORDER_RETREAT), "商船撤退指令應成功")
	# 驗證鏈彈與實心彈可切換
	_assert_true(nc.set_ship_ammo(b_win.battle_id, "esc_anti_1", NavalCombat.AMMO_CHAIN), "切換鏈彈應成功")
	_assert_true(nc.set_ship_ammo(b_win.battle_id, "esc_anti_1", NavalCombat.AMMO_SOLID), "切換實心彈應成功")
	nc.set_ship_ammo(b_win.battle_id, "esc_anti_1", NavalCombat.AMMO_GRAPE)

	var gov_idx: int = led.find_account(Ledger.AccountType.GOV, "circle_ming")
	var gov_before: int = led.balance_of(gov_idx)
	var rep_win: Variant = null
	for t2 in range(6, 55):
		rep_win = nc.step_battle_round(b_win.battle_id, world, t2)
		if rep_win != null:
			break
	_assert_true(rep_win != null, "護航艦應能擊潰或逼降敵艦")
	if rep_win != null:
		var rw: Dictionary = rep_win as Dictionary
		_assert_eq_str(String(rw["outcome"]), "victory", "應取得勝利")
		_assert_true(fl_e.ships.size() >= 2, "不拆隊且可能生擒併入原隊（< 8 艘）")
		_assert_true(fl_e.ships.size() <= DEFAULT_MAX_SHIPS, "生擒後不得超過 8 艘上限")
		_assert_true(int(rw["bounty_paid_raw"]) <= maxi(0, gov_before), "GOV 剿匪賞銀絕不可超額印鈔")
		_assert_true(int(rw["standing_points_awarded"]) > 0, "剿匪勝仗須獎勵通商聲望")
		_assert_true(fl_e.pirate_immunity_until_tick > 0, "戰後須賦予免劫護航保護期")

	# C. 驗證破財議和（PIRATE_RANSOM -> MARS_POOL、40% 貨艙占比、48 時免劫）
	var s_ran: Dictionary = Fleet.make_ship("ran_m_1", st_unarmed, int(st_unarmed["standard_crew"]), HULL_SCALE)["ship"]
	fl_reg.create_fleet("pf_ransom", p_idx, p_acct, HOME_PORT, [s_ran], world.sea_chart(), 0, HOME_PORT)
	var fl_r: Fleet.FleetInstance = fl_reg.get_fleet("pf_ransom")
	fl_r.cargo_hold.deposit_with_total_cost(SILK_GOOD, 10 * q_scale, 2000 * m_scale, 2000 * m_scale)
	world._day_start_goods[SILK_GOOD] = int(world._day_start_goods.get(SILK_GOOD, 0)) + 10 * q_scale
	var p_ran: Dictionary = Fleet.make_ship("pir_ran_1", st_cap, int(st_cap["standard_crew"]), HULL_SCALE)["ship"]
	var b_ran: NavalCombat.BattleState = nc.start_battle(fl_r, "test_band_ran", "勒索海寇", [p_ran], 300, "circle_ming", "七洲洋", 3, 20, false)
	_assert_true(nc.request_ransom(b_ran.battle_id), "request_ransom 應成功")
	var mars_idx: int = led.find_account(Ledger.AccountType.MARS_POOL, Ledger.MARS_POOL_ENTITY_ID)
	var mars_b: int = led.balance_of(mars_idx)
	var rep_ran: Dictionary = nc.step_battle_round(b_ran.battle_id, world, 21) as Dictionary
	_assert_eq_str(String(rep_ran["outcome"]), "ransomed", "結果應為 ransomed")
	_assert_eq_int(int((rep_ran["cargo_lost_raw_by_good"] as Dictionary).get(SILK_GOOD, 0)), 4 * q_scale, "議和應獻出 40% 絲綢")
	_assert_eq_int(led.balance_of(mars_idx) - mars_b, int(rep_ran["ransom_cash_raw"]), "買路銀須轉入 MARS_POOL")
	var expected_imm_ticks: int = int(nc.config()["post_battle_immunity_ticks"])
	_assert_eq_int(fl_r.pirate_immunity_until_tick, 21 + expected_imm_ticks, "議和後須獲 %d 時免劫" % expected_imm_ticks)
	_assert_true(int(nc.pending_combat_lost_goods_raw().get(SILK_GOOD, 0)) == 4 * q_scale, "戰損貨物須記入 pending_combat_lost_goods_raw")
	_pass("test_naval_combat_mechanics")


func _test_pirate_director_and_saveload() -> void:
	# 1. PirateDirector 威懾退避與重生冷卻
	var built: Dictionary = _build_world({"pirate_director_enabled_override": true})
	var world: World = built["world"]
	var pd: PirateDirector = world.pirate_director()
	pd.ensure_initialized(world)
	var active_b: Array = pd.list_active_bands()
	_assert_true(active_b.size() == int(pd.config()["target_active_bands"]), "活躍海寇股數須等於 target_active_bands")
	var b0: PirateDirector.PirateBand = active_b[0] as PirateDirector.PirateBand
	pd.on_battle_finished(b0.band_id, true, 10)
	_assert_true(not b0.active, "被剿滅海寇須暫時離場")
	_assert_eq_int(b0.respawn_at_tick, 10 + int(pd.config()["respawn_cooldown_ticks"]), "海寇重生時刻須符合 respawn_cooldown_ticks")

	# 2. 戰中＋補械後 WorldSave 存讀檔 0 raw ＆ 續跑 10 天 0 誤差對照
	var tv: Tavern = world.tavern_manager()
	var nc: NavalCombat = world.naval_combat()
	var hk_sim = world.get_city(HOME_PORT)
	var q_scale: int = int(world.config()["qty_scale"])
	var m_scale: int = int(world.config()["money_scale"])
	hk_sim.city_warehouse().deposit_with_total_cost(WEAPON_GOOD, 10 * q_scale, 500 * m_scale, 500 * m_scale)
	world._day_start_goods[WEAPON_GOOD] = int(world._day_start_goods.get(WEAPON_GOOD, 0)) + 10 * q_scale
	world.accounting_engine().capture_initial_baselines(world.to_accounting_ctx())
	var arm_r: Dictionary = tv.supply_fleet_armory(world, FLEET_ID, 2, 200 * m_scale, 1)
	_assert_true(bool(arm_r.get("ok", false)), "存檔前補械應成功")

	# 開啟一場未結束海戰（停在戰中）
	var fl_p: Fleet.FleetInstance = world.fleet_registry().get_fleet(FLEET_ID)
	var b_mid: NavalCombat.BattleState = nc.start_battle(fl_p, b0.band_id, b0.name_zh_tw, b0.ships.duplicate(), b0.armory_pts, b0.circle_gov_id, "海門外", 5, world.current_tick(), false)
	nc.step_battle_round(b_mid.battle_id, world, world.current_tick() + 1)
	_assert_redlines_zero(world, "pre_save_mid_battle_armory")

	var exp_r: Dictionary = WorldSave.export_world_save(built, {"saved_unix_sec": TEST_SAVE_UNIX, "seed": TEST_SEED}, {})
	_assert_true(bool(exp_r.get("ok", false)), "戰中存檔應成功：%s" % String(exp_r.get("error", "")))
	var save_json: String = String(exp_r["json_text"])
	var loaded_r: Dictionary = WorldSave.load_world_from_json(save_json)
	_assert_true(bool(loaded_r.get("ok", false)), "戰中讀檔應成功：%s" % String(loaded_r.get("error", "")))
	var world_b: World = (loaded_r["built"] as Dictionary)["world"]
	_assert_eq_int(world_b.naval_combat().active_battles().size(), 1, "讀檔後應完整保留 1 場進行中海戰")
	_assert_eq_int(int(world_b.tavern_manager().pending_armory_consumed_raw().get(WEAPON_GOOD, 0)), 2 * q_scale, "讀檔後應保留 pending_armory_consumed_raw")
	_assert_redlines_zero(world_b, "post_load_mid_battle_armory")

	for _d in range(CONTINUATION_DAYS):
		var ra: Dictionary = world.advance_day()
		var rb: Dictionary = world_b.advance_day()
		_assert_true(bool(ra.get("ok", false)) and bool(rb.get("ok", false)), "續跑第 %d 日應雙雙成功" % _d)
	var p_idx_a: int = world.ledger().find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var p_idx_b: int = world_b.ledger().find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	_assert_eq_int(world.ledger().balance_of(p_idx_a),
		world_b.ledger().balance_of(p_idx_b),
		"續跑 10 天後玩家餘額應 0 raw 一致")
	_assert_eq_int(world.naval_combat().battle_reports().size(), world_b.naval_combat().battle_reports().size(),
		"續跑 10 天後戰報數應完全一致")
	var enc_a: Dictionary = WorldSave.encode_value(world.export_save_state())
	var enc_b: Dictionary = WorldSave.encode_value(world_b.export_save_state())
	_assert_true(bool(enc_a.get("ok", false)) and bool(enc_b.get("ok", false)), "export_save_state encode_value 應雙雙成功")
	var js_a: Dictionary = StrictJson.stringify(enc_a.get("value", {}))
	var js_b: Dictionary = StrictJson.stringify(enc_b.get("value", {}))
	_assert_true(bool(js_a.get("ok", false)) and bool(js_b.get("ok", false)), "StrictJson.stringify 應雙雙成功")
	_assert_eq_str(String(js_b.get("text", "")), String(js_a.get("text", "")), "續跑 10 天後雙世界完整狀態應 0 誤差一致")

	# 3. 驗證 "enabled": false 存讀檔往返保持
	var built_off: Dictionary = _build_world({
		"tavern_enabled_override": false,
		"naval_combat_enabled_override": false,
		"pirate_director_enabled_override": false,
	})
	var world_off: World = built_off["world"]
	var exp_off: Dictionary = WorldSave.export_world_save(built_off, {"saved_unix_sec": TEST_SAVE_UNIX, "seed": TEST_SEED}, {})
	_assert_true(bool(exp_off.get("ok", false)), "停用三子系統存檔應成功")
	var load_off: Dictionary = WorldSave.load_world_from_json(String(exp_off["json_text"]))
	_assert_true(bool(load_off.get("ok", false)), "停用三子系統讀檔應成功")
	var world_off_b: World = (load_off["built"] as Dictionary)["world"]
	_assert_true(not world_off_b.tavern_manager().enabled(), "讀檔後 tavern.enabled 須維持 false")
	_assert_true(not world_off_b.naval_combat().enabled(), "讀檔後 naval_combat.enabled 須維持 false")
	_assert_true(not world_off_b.pirate_director().enabled(), "讀檔後 pirate_director.enabled 須維持 false")
	_pass("test_pirate_director_and_saveload")


func _test_g16_v1_naval_rules() -> void:
	var built: Dictionary = _build_world({"pirate_director_enabled_override": false})
	var world: World = built["world"]
	var nc: NavalCombat = world.naval_combat()
	var led: Ledger = world.ledger()
	var fl_reg: Fleet.FleetRegistry = world.fleet_registry()
	var st_map: Dictionary = built["ship_types"] as Dictionary
	var galleon: Dictionary = st_map["galleon"] as Dictionary
	var lancaran: Dictionary = st_map["lancaran"] as Dictionary
	var cfg: Dictionary = nc.config()
	_assert_eq_int(int(cfg["max_battle_ticks"]), 96, "G16 max_battle_ticks 須為 96")
	_assert_eq_int(int(cfg["hit_base_pct"]), 85, "G16 hit_base_pct 須為 85")
	_assert_eq_int(int(cfg["hit_ref_range"]), 50, "G16 hit_ref_range 須為 50")
	_assert_eq_int(BigFrac.floor_int(BigFrac.make_ints(-7, 2)), -4, "BigFrac.floor_int(-7/2) 須為 -4")

	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var p_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], PLAYER_ID]
	var s_g: Dictionary = Fleet.make_ship("g_lead", galleon, int(galleon["standard_crew"]), HULL_SCALE)["ship"]
	fl_reg.create_fleet("pf_g16", p_idx, p_acct, HOME_PORT, [s_g], world.sea_chart(), 0, HOME_PORT)
	var fl_g: Fleet.FleetInstance = fl_reg.get_fleet("pf_g16")
	var pf: Dictionary = Fleet.make_ship("p_front", lancaran, int(lancaran["standard_crew"]), HULL_SCALE)["ship"]
	var pb: Dictionary = Fleet.make_ship("p_back", lancaran, int(lancaran["standard_crew"]), HULL_SCALE)["ship"]
	var b: NavalCombat.BattleState = nc.start_battle(fl_g, "pb_g16", "試戰艦隊", [pf, pb], 5000, "circle_ming", "台灣海峽", 10, 1, false)
	var ms: NavalCombat.CombatShipState = b.merchant_ships[0] as NavalCombat.CombatShipState
	var ps_front: NavalCombat.CombatShipState = b.pirate_ships[0] as NavalCombat.CombatShipState
	var ps_back: NavalCombat.CombatShipState = b.pirate_ships[1] as NavalCombat.CombatShipState

	# 1) 負距離修正 floor(-7/2) = -4（含 pinned 迴避归零 + captain stat 3 -> floor(0.75)=0）
	ps_back.pinned_by_ids["dummy"] = true
	ms.captain_combat_stat = 3
	ps_back.captain_combat_stat = 0
	var hit_57: int = nc._compute_hit_chance_pct(ms, ps_back, BigFrac.from_int(57), NavalCombat.AMMO_SOLID, null)
	_assert_eq_int(hit_57, 81, "dist=57 命中率應為 81（85 - 4）")
	ps_back.pinned_by_ids.clear()
	ms.captain_combat_stat = 0

	# 2) 手動鎖定後排敵艦與不可選阻斷
	ps_back.targetable = false
	_assert_true(not nc.set_ship_target(b.battle_id, "g_lead", "p_back"), "不可選敵艦不應允許手動鎖定")
	ps_back.targetable = true
	_assert_true(nc.set_ship_target(b.battle_id, "g_lead", "p_back"), "超射程可選敵艦應允許手動鎖定")
	_assert_eq_str(ms.manual_target_id, "p_back", "manual_target_id 須寫入 p_back")

	# 3) 葡萄彈 dist=76 > 60 時自動全速逼近
	ms.x = BigFrac.from_int(-38)
	ps_front.x = BigFrac.from_int(0)
	ps_back.x = BigFrac.from_int(38)
	ps_front.order = NavalCombat.ORDER_SKIRMISH
	ps_back.order = NavalCombat.ORDER_SKIRMISH
	nc.set_ship_order(b.battle_id, "g_lead", NavalCombat.ORDER_SKIRMISH)
	nc.set_ship_ammo(b.battle_id, "g_lead", NavalCombat.AMMO_GRAPE)
	nc.step_battle_round(b.battle_id, world, 2)
	_assert_true(BigFrac.cmp(ms.x, BigFrac.from_int(-38)) > 0, "葡萄彈超射程時應自動逼近鎖定目標")
	_assert_true(not b.round_events.is_empty(), "每 Tick 結算後 round_events 應有紀錄")

	# 4) 舊存檔缺欄位向下相容
	var legacy: Dictionary = nc.export_save_state()
	var lb: Dictionary = (legacy["active_battles"] as Dictionary)[b.battle_id] as Dictionary
	lb.erase("round_events")
	for sd_v in (lb["merchant_ships"] as Array) + (lb["pirate_ships"] as Array):
		var sd: Dictionary = sd_v as Dictionary
		sd.erase("manual_target_id")
		sd.erase("targetable")
		sd.erase("captain_combat_stat")
	nc.restore_save_state(legacy)
	var b3: NavalCombat.BattleState = nc.get_battle(b.battle_id)
	var ms3: NavalCombat.CombatShipState = b3.merchant_ships[0] as NavalCombat.CombatShipState
	_assert_eq_str(ms3.manual_target_id, "", "舊存檔缺 manual_target_id 應回退空字串")
	_assert_true(ms3.targetable, "舊存檔缺 targetable 應回退 true")
	_assert_eq_int(ms3.captain_combat_stat, 0, "舊存檔缺 captain_combat_stat 應回退 0")
	_assert_eq_int(b3.round_events.size(), 0, "舊存檔缺 round_events 應回退空陣列")

	# 目標沉沒時自動回退最近敵艦
	nc.set_ship_target(b3.battle_id, "g_lead", "p_back")
	(b3.pirate_ships[1] as NavalCombat.CombatShipState).status = NavalCombat.SHIP_SUNK
	var rt: NavalCombat.CombatShipState = nc._resolve_target(ms3, [b3.pirate_ships[0]])
	_assert_eq_str(rt.ship_id, "p_front", "鎖定目標離場後應回退最近敵艦")
	_assert_eq_str(ms3.manual_target_id, "", "回退後 manual_target_id 應自動清空")
	_pass("test_g16_v1_naval_rules")


func _init() -> void:
	_test_tavern_and_armory()
	_test_naval_combat_mechanics()
	_test_pirate_director_and_saveload()
	_test_g16_v1_naval_rules()
	print("[G9B-Stage2-Parity] passed=%d failed=%d" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)
