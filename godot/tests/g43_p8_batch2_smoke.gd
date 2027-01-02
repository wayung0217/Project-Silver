extends SceneTree
## G43-P8 第二批專項無頭煙霧測試（經濟供需與官船漕運、AI 巨商智慧、海戰海盜兩階段戰術）

const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const RivalTycoonDirector = preload("res://core/shipping/rival_tycoon_director.gd")

var _fails: Array = []


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got=%d, want=%d)" % [msg, got, want])


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got=%s, want=%s)" % [msg, got, want])


func _make_session() -> GameSession:
	var s := GameSession.new()
	var r: Dictionary = s.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "500000",
		"player_display_name": "G43P8B2測試商號",
	})
	_assert_true(bool(r.get("ok", false)), "新局應成功: %s" % String(r.get("error", "")))
	UiRegistry.set_session(s)
	return s


func _test_task_a_official_staple_tier3() -> void:
	print("--- Task A: 官船 Tier 3 洩洪不受商業冷卻阻擋 + 特產 >24 天觸發 ---")
	var s: GameSession = _make_session()
	var w = s.world()
	var oss = w.official_staple_service()
	_assert_true(oss != null, "A: official_staple_service 應存在")
	_assert_eq_int(oss.official_trader_ids().size(), 21, "A: 官船路線應維持 21 條")
	var pair21: Array = oss.route_ports_of("official_staple_21")
	_assert_eq_str(String(pair21[0]), "yuegang", "A: staple_21 起點應為 yuegang")
	_assert_eq_str(String(pair21[1]), "melaka", "A: staple_21 終點應為 melaka")
	_assert_eq_int(BigFrac.cmp(oss._high_glut_specialty_trigger_days, BigFrac.from_int(24)), 0, "A: high_glut_specialty_trigger_days 應為 24")

	var qs: int = s.qty_scale()
	var ms: int = s.money_scale()
	var orig_city = w.get_city("melaka")
	var dest_city = w.get_city("yuegang")
	var orig_mkt = orig_city.market()
	var dest_mkt = dest_city.market()
	_assert_true(orig_mkt.is_specialty("tools"), "A: melaka 特產應含 tools")

	var orig_ref_bf: Array = (oss._stock_bundle(w, "melaka", "tools", qs)[2]) as Array
	var dest_ref_bf: Array = (oss._stock_bundle(w, "yuegang", "tools", qs)[2]) as Array
	var orig_wh = orig_city.city_warehouse()
	var dest_wh = dest_city.city_warehouse()
	var base_tools_if: PackedInt64Array = orig_mkt.price_model.base_price_of("tools")
	var base_tools_raw: int = Pricing.big_frac_to_money_raw(BigFrac.from_int_frac(base_tools_if), ms, FixedPoint.MoneyRounding.CITY_PAYS)

	var cur_orig_raw: int = orig_wh.quantity_of("tools")
	if cur_orig_raw > 0:
		orig_wh.withdraw("tools", cur_orig_raw)
	var target_orig_u: int = BigFrac.floor_int(BigFrac.mul(orig_ref_bf, BigFrac.from_int(26))) + 2
	orig_wh.deposit_with_total_cost("tools", target_orig_u * qs, target_orig_u * base_tools_raw, target_orig_u * base_tools_raw)

	var cur_dest_raw: int = dest_wh.quantity_of("tools")
	if cur_dest_raw > 0:
		dest_wh.withdraw("tools", cur_dest_raw)
	var target_dest_u: int = maxi(1, BigFrac.floor_int(BigFrac.mul(dest_ref_bf, BigFrac.from_int(6))))
	dest_wh.deposit_with_total_cost("tools", target_dest_u * qs, target_dest_u * base_tools_raw, target_dest_u * base_tools_raw)

	var fl = w.fleet_registry().get_fleet("official_staple_21_fleet")
	var cd_key: String = "official_staple_21|yuegang"
	oss._commercial_cooldown_until[cd_key] = 200

	var plan: Dictionary = oss._plan_loads(w, "melaka", "yuegang", fl, 100)
	var picks: Array = plan.get("picks", []) as Array
	var found_tools: bool = false
	for p_v in picks:
		if String((p_v as Dictionary).get("good_id", "")) == "tools":
			found_tools = true
			break
	if not found_tools:
		print("DEBUG TaskA orig_bundle=", oss._stock_bundle(w, "melaka", "tools", qs), " dest_bundle=", oss._stock_bundle(w, "yuegang", "tools", qs), " picks=", picks)
	_assert_true(found_tools, "A: 商業冷卻期間 >24天特產 tools 仍須觸發 Tier 3 洩洪")
	var t1_goods: Dictionary = plan.get("tier1_commercial_goods", {}) as Dictionary
	_assert_true(not t1_goods.has("tools"), "A: Tier 3 tools 不得標記為 Tier 1 商業救急")


func _test_task_b_rival_director_g43() -> void:
	print("--- Task B: meat/spices/raw_silk 權重與 Template B 高單艙淨利選貨 ---")
	_assert_true(RivalTycoonDirector.PRIORITY_T2_T3_GOODS.has("meat"), "B: PRIORITY_T2_T3_GOODS 應含 meat")
	_assert_true((RivalTycoonDirector.DOCTRINE_GOOD_AFFINITY["industrial_monopolist"] as Dictionary).has("meat"), "B: industrial_monopolist 應含 meat")
	_assert_true((RivalTycoonDirector.DOCTRINE_GOOD_AFFINITY["industrial_monopolist"] as Dictionary).has("raw_silk"), "B: industrial_monopolist 應含 raw_silk")
	_assert_true((RivalTycoonDirector.DOCTRINE_GOOD_AFFINITY["ocean_galleon"] as Dictionary).has("spices"), "B: ocean_galleon 應含 spices")
	_assert_true((RivalTycoonDirector.DOCTRINE_GOOD_AFFINITY["ocean_galleon"] as Dictionary).has("meat"), "B: ocean_galleon 應含 meat")
	_assert_true((RivalTycoonDirector.DOCTRINE_GOOD_AFFINITY["speculative_clipper"] as Dictionary).has("spices"), "B: speculative_clipper 應含 spices")
	_assert_true((RivalTycoonDirector.DOCTRINE_GOOD_AFFINITY["speculative_clipper"] as Dictionary).has("raw_silk"), "B: speculative_clipper 應含 raw_silk")
	_assert_true((RivalTycoonDirector.DOCTRINE_GOOD_AFFINITY["bulk_lifeline"] as Dictionary).has("meat"), "B: bulk_lifeline 應含 meat")
	_assert_eq_int(RivalTycoonDirector.LINER_MAX_ONE_WAY_HOLD_NUM, 2, "B: LINER_MAX_ONE_WAY_HOLD_NUM 應為 2")
	_assert_eq_int(RivalTycoonDirector.LINER_MAX_ONE_WAY_HOLD_DEN, 3, "B: LINER_MAX_ONE_WAY_HOLD_DEN 應為 3")


func _test_task_c_naval_combat_two_stage() -> void:
	print("--- Task C: 伏擊開戰距 51 海丈、快船航速、鏈彈攔截與護航游鬥 ---")
	var s: GameSession = _make_session()
	var w = s.world()
	var nc = w.naval_combat()
	_assert_true(nc != null, "C: naval_combat 應存在")
	var nc_cfg: Dictionary = nc.config()
	_assert_eq_int(int(nc_cfg["raider_open_dist_range_mult_bps"]), 8500, "C: raider_open_dist_range_mult_bps 應為 8500")
	_assert_eq_int(int(nc_cfg["retreat_axis_pad"]), 120, "C: retreat_axis_pad 應為 120")

	var wb := preload("res://core/world/world_builder.gd")
	var br: Dictionary = wb.load_and_build_world("res://../data", {"seed_override": 42})
	var st_map: Dictionary = (br["built"] as Dictionary)["ship_types"] as Dictionary
	var lanc_spd: Array = BigFrac.from_int_frac((st_map["lancaran"] as Dictionary)["speed_cells_per_tick"] as PackedInt64Array)
	var seki_spd: Array = BigFrac.from_int_frac((st_map["sekibune"] as Dictionary)["speed_cells_per_tick"] as PackedInt64Array)
	_assert_eq_int(BigFrac.cmp(lanc_spd, BigFrac.make_ints(165, 100)), 0, "C: lancaran speed 應為 1.65")
	_assert_eq_int(BigFrac.cmp(seki_spd, BigFrac.make_ints(170, 100)), 0, "C: sekibune speed 應為 1.70")

	var fl_reg = w.fleet_registry()
	var led = w.ledger()
	var p_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], s.player_id()]
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, s.player_id())

	# 情境 1：單艘鳥船遇 lancaran 伏擊
	var m_ship: Dictionary = Fleet.make_ship("m_niao_1", st_map["niaochuan"] as Dictionary, int((st_map["niaochuan"] as Dictionary)["min_crew"]), 100)["ship"]
	var r1: Dictionary = fl_reg.create_fleet("fl_b2_niao", p_idx, p_acct, "hongkong", [m_ship], w.sea_chart(), 0, "hongkong")
	_assert_true(bool(r1.get("ok", false)), "C: 建立 fl_b2_niao 應成功")
	var m_fleet = fl_reg.get_fleet("fl_b2_niao")
	var p_ship: Dictionary = Fleet.make_ship("p_lanc_1", st_map["lancaran"] as Dictionary, int((st_map["lancaran"] as Dictionary)["max_crew"]), 100)["ship"]
	var b1 = nc.start_battle(m_fleet, "band_b2", "測試海寇", [p_ship], 0, "gov_ming", "測試海域", 0, 1, true, NavalCombat.MOTIVE_RAIDER, NavalCombat.MOTIVE_CONVOY)
	_assert_eq_int(b1.open_dist, 51, "C: raider 伏擊開戰距離應為 51")
	_assert_eq_int(b1.axis_limit, 145, "C: axis_limit 應為 51/2 + 120 = 145")

	nc.step_battle_round(b1.battle_id, w, 1)
	var ps1 = b1.pirate_ships[0]
	_assert_eq_str(String(ps1.ammo), NavalCombat.AMMO_CHAIN, "C: 第 1 回合海盜應改用鏈彈削帆")
	var found_chain_log: bool = false
	for ln in b1.logs:
		var ls: String = String(ln)
		if ls.contains("改以鏈彈截帆追擊"):
			found_chain_log = true
		_assert_true(not ls.contains("/") and not ls.contains("／") and not ls.contains("|") and not ls.contains("｜"), "C: 戰報禁含斜線與管道符: %s" % ls)
	_assert_true(found_chain_log, "C: 戰報應含 改以鏈彈截帆追擊")

	# 情境 2：海盜遇帶炮強敵且接舷劣勢改採 SKIRMISH + CHAIN 游鬥
	var g_ship: Dictionary = Fleet.make_ship("m_guang_1", st_map["guangchuan"] as Dictionary, int((st_map["guangchuan"] as Dictionary)["max_crew"]), 100)["ship"]
	var r2: Dictionary = fl_reg.create_fleet("fl_b2_convoy", p_idx, p_acct, "hongkong", [g_ship], w.sea_chart(), 0, "hongkong")
	_assert_true(bool(r2.get("ok", false)), "C: 建立 fl_b2_convoy 應成功")
	var m_fleet2 = fl_reg.get_fleet("fl_b2_convoy")
	var p_ship2: Dictionary = Fleet.make_ship("p_seki_1", st_map["sekibune"] as Dictionary, maxi(1, int((st_map["sekibune"] as Dictionary)["min_crew"])), 100)["ship"]
	var b2 = nc.start_battle(m_fleet2, "band_b2_2", "測試倭寇", [p_ship2], 0, "gov_ming", "測試外海", 0, 10, true, NavalCombat.MOTIVE_RAIDER, NavalCombat.MOTIVE_CONVOY)
	var ps2 = b2.pirate_ships[0]
	var ms2 = b2.merchant_ships[0]
	ps2.x = BigFrac.from_int(25)
	ps2.crew = 5
	ms2.x = BigFrac.from_int(-25)
	ms2.crew = int((st_map["guangchuan"] as Dictionary)["max_crew"])
	nc._apply_motive_ai_for_ship(ps2, NavalCombat.MOTIVE_RAIDER, [ms2], BigFrac.from_int(4), BigFrac.from_int(12), 0, 0, b2.logs)
	_assert_eq_str(String(ps2.order), NavalCombat.ORDER_SKIRMISH, "C: 遇帶炮強敵且接舷劣勢應採 SKIRMISH")
	_assert_eq_str(String(ps2.ammo), NavalCombat.AMMO_CHAIN, "C: 控距游鬥應打鏈彈")
	var found_skirmish_log: bool = false
	for ln2 in b2.logs:
		if String(ln2).contains("控距游鬥，改以鏈彈削帆"):
			found_skirmish_log = true
	_assert_true(found_skirmish_log, "C: 戰報應含 控距游鬥，改以鏈彈削帆")


func _run() -> void:
	_test_task_a_official_staple_tier3()
	_test_task_b_rival_director_g43()
	_test_task_c_naval_combat_two_stage()
	if _fails.is_empty():
		print("[PASS] G43-P8 Batch 2 smoke all 3 suites passed!")
		quit(0)
	else:
		print("[FAIL] G43-P8 Batch 2 smoke failed (%d): %s" % [_fails.size(), str(_fails)])
		quit(1)
