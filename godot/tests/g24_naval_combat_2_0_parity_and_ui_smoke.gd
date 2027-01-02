extends SceneTree
## G24 海戰 2.0 引擎、動機導向 AI、白旗投降、失控漂流、存讀檔與獨立戰術倍速 UI 煙霧測試。

const StrictJson = preload("res://core/io/strict_json.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const HOME_PORT: String = "hongkong"
const PLAYER_ID: String = "player_1"
const SILK_GOOD: String = "silk"
const TEST_SEED: int = 42
const INIT_CASH_TEXT: String = "200000"
const HULL_SCALE: int = 100

var _started: bool = false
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
		printerr("[FAIL] %s (got=%d expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s (got=%s expected=%s)" % [msg, actual, expected])


func _assert_redlines_zero(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0 raw" % [label, rk])


func _build_world() -> Dictionary:
	var ov: Dictionary = {
		"seed_override": TEST_SEED,
		"pirate_director_enabled_override": false,
		"player_start": {
			"player_id": PLAYER_ID,
			"home_port_id": HOME_PORT,
			"starting_cash": INIT_CASH_TEXT,
			"fleet_id": "pf_g24_init",
			"ship_id": "ps_g24_init",
			"ship_type_id": "fuchuan",
			"create_home_warehouse": true,
		},
	}
	var br: Dictionary = WorldBuilder.load_and_build_world("", ov)
	_assert_true(bool(br.get("ok", false)), "load_and_build_world 失敗：%s" % String(br.get("error", "")))
	return br.get("built", {}) as Dictionary


func _new_player_fleet(world: World, fid: String, ships: Array) -> Fleet.FleetInstance:
	var led = world.ledger()
	var fl_reg: Fleet.FleetRegistry = world.fleet_registry()
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, PLAYER_ID)
	var p_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], PLAYER_ID]
	var r: Dictionary = fl_reg.create_fleet(fid, p_idx, p_acct, HOME_PORT, ships, world.sea_chart(), 0, HOME_PORT)
	_assert_true(bool(r.get("ok", false)), "建立測試船隊 %s 應成功" % fid)
	var fl: Fleet.FleetInstance = fl_reg.get_fleet(fid)
	fl.set_armory_pts(fl.armory_pts_cap)
	return fl


func _test_core_opening_and_boundary() -> void:
	var built: Dictionary = _build_world()
	var world: World = built["world"]
	var nc: NavalCombat = world.naval_combat()
	var st_map: Dictionary = built["ship_types"] as Dictionary
	var shachuan: Dictionary = st_map["shachuan"] as Dictionary
	var fuchuan: Dictionary = st_map["fuchuan"] as Dictionary

	# 1. 雙方無火砲保底 open_dist = 40，axis_limit = 20 + 120 = 140
	var m_un: Dictionary = Fleet.make_ship("un_m1", shachuan, int(shachuan["standard_crew"]), HULL_SCALE)["ship"]
	var p_un: Dictionary = Fleet.make_ship("un_p1", shachuan, int(shachuan["standard_crew"]), HULL_SCALE)["ship"]
	var fl_un: Fleet.FleetInstance = _new_player_fleet(world, "pf_unarmed", [m_un])
	var b_un: NavalCombat.BattleState = nc.start_battle(fl_un, "pb_un", "無砲海寇", [p_un], 0, "circle_ming", "外海", 1, 1, false)
	_assert_eq_int(b_un.open_dist, 40, "雙方無砲 open_dist 應保底為 40")
	_assert_eq_int(b_un.axis_limit, 140, "雙方無砲 axis_limit 應為 140")

	# 2. 有火砲動態距離（raider 伏擊 85%）：(85 * 8500 + 5000) // 10000 = 72，axis_limit = 36 + 120 = 156
	var m_ar: Dictionary = Fleet.make_ship("ar_m1", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var p_ar: Dictionary = Fleet.make_ship("ar_p1", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var fl_ar: Fleet.FleetInstance = _new_player_fleet(world, "pf_armed", [m_ar])
	var b_ar: NavalCombat.BattleState = nc.start_battle(fl_ar, "pb_ar", "砲艦海寇", [p_ar], 0, "circle_ming", "外海", 1, 1, false)
	_assert_eq_int(b_ar.open_dist, 72, "福船對峙 open_dist 應為 72")
	_assert_eq_int(b_ar.axis_limit, 156, "福船對峙 axis_limit 應為 156")

	# 3. skirmish 觸界鎖界不誤脫戰；retreat 觸界脫戰
	var ms: NavalCombat.CombatShipState = b_ar.merchant_ships[0] as NavalCombat.CombatShipState
	var ps: NavalCombat.CombatShipState = b_ar.pirate_ships[0] as NavalCombat.CombatShipState
	ms.x = BigFrac.from_int(-b_ar.axis_limit)
	ps.x = BigFrac.from_int(0)
	ms.order = NavalCombat.ORDER_SKIRMISH
	ps.order = NavalCombat.ORDER_SKIRMISH
	var rep1: Variant = nc.step_battle_round(b_ar.battle_id, world, 2)
	_assert_true(rep1 == null, "skirmish 觸及撤退界時不得誤判脫戰")
	_assert_true(BigFrac.cmp(ms.x, BigFrac.from_int(-b_ar.axis_limit)) >= 0, "skirmish 須鎖在邊界內")

	ms.x = BigFrac.from_int(-b_ar.axis_limit)
	ms.order = NavalCombat.ORDER_RETREAT
	var rep2: Variant = nc.step_battle_round(b_ar.battle_id, world, 3)
	_assert_true(rep2 != null and String((rep2 as Dictionary)["outcome"]) == "disengaged", "retreat 觸及撤退界應成功脫戰")
	_assert_redlines_zero(world, "opening_and_boundary")


func _test_melee_cover_disengage_and_ai() -> void:
	var built: Dictionary = _build_world()
	var world: World = built["world"]
	var nc: NavalCombat = world.naval_combat()
	var st_map: Dictionary = built["ship_types"] as Dictionary
	var fuchuan: Dictionary = st_map["fuchuan"] as Dictionary
	var sekibune: Dictionary = st_map["sekibune"] as Dictionary
	var cfg: Dictionary = nc.config()

	# 1. 參數確認
	_assert_eq_int(int(cfg["boarding_range"]), 15, "boarding_range 須為 15")
	_assert_eq_int(int(cfg["max_battle_ticks"]), 96, "max_battle_ticks 須為 96")
	_assert_true(BigFrac.cmp(cfg["boarding_base_casualty_rate"] as Array, BigFrac.make_ints(2, 25)) == 0, "melee_base_rate 須為 800 bps (2/25)")
	_assert_eq_int(int(cfg["first_round_boarding_defense_mult_bps"]), 7500, "首回合防禦減免 25% 須為 7500 bps")
	_assert_eq_int(int(cfg["ally_cover_fire_mult_bps"]), 7000, "友軍掩護射擊須為 7000 bps")
	_assert_eq_int(int(cfg["disengage_fail_pity_threshold"]), 2, "脫鉤保底連敗門檻須為 2")
	_assert_eq_int(int(cfg["disengage_fail_pity_bonus_bps"]), 2500, "脫鉤保底加成須為 2500 bps")
	_assert_eq_int(int(cfg["disengage_reboard_immunity_ticks"]), 1, "防再接舷免疫須為 1 刻")

	# 2. 1v1 白刃鎖定 + 防圍毆分流 + 友軍掩護零誤傷
	var s_m1: Dictionary = Fleet.make_ship("m_b1", sekibune, int(sekibune["max_crew"]), HULL_SCALE)["ship"]
	var s_m2: Dictionary = Fleet.make_ship("m_b2", sekibune, int(sekibune["max_crew"]), HULL_SCALE)["ship"]
	var s_m3: Dictionary = Fleet.make_ship("m_cov", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var e1: Dictionary = Fleet.make_ship("e_1", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var e2: Dictionary = Fleet.make_ship("e_2", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var fl: Fleet.FleetInstance = _new_player_fleet(world, "pf_melee", [s_m1, s_m2, s_m3])
	var b: NavalCombat.BattleState = nc.start_battle(fl, "pb_mel", "白刃海寇", [e1, e2], 0, "circle_ming", "外海", 1, 1, false, "raider", "convoy")
	var by_m: Dictionary = {}
	for s_v in b.merchant_ships:
		by_m[String(s_v.ship_id)] = s_v
	var by_e: Dictionary = {}
	for s_v in b.pirate_ships:
		by_e[String(s_v.ship_id)] = s_v
	var pm1: NavalCombat.CombatShipState = by_m["m_b1"]
	var pm2: NavalCombat.CombatShipState = by_m["m_b2"]
	var pcov: NavalCombat.CombatShipState = by_m["m_cov"]
	var pe1: NavalCombat.CombatShipState = by_e["e_1"]
	var pe2: NavalCombat.CombatShipState = by_e["e_2"]
	pm1.x = BigFrac.from_int(0)
	pm2.x = BigFrac.from_int(0)
	pcov.x = BigFrac.from_int(-40)
	pe1.x = BigFrac.from_int(5)
	pe2.x = BigFrac.from_int(6)
	pm1.order = NavalCombat.ORDER_BOARD
	pm2.order = NavalCombat.ORDER_BOARD
	pcov.order = NavalCombat.ORDER_SKIRMISH
	pcov.manual_target_id = "e_1"
	pe1.order = NavalCombat.ORDER_SKIRMISH
	pe2.order = NavalCombat.ORDER_SKIRMISH
	nc.step_battle_round(b.battle_id, world, 2)
	_assert_true(not pm1.melee_partner_id.is_empty() and not pm2.melee_partner_id.is_empty(), "兩艘衝鋒艦皆應各自鎖定 1v1 白刃目標")
	_assert_true(pm1.melee_partner_id != pm2.melee_partner_id, "防圍毆分流：兩艘衝鋒艦不得鎖定同一敵艦")
	_assert_eq_int(pcov.hull_raw, pcov.max_hull_raw, "掩護砲艦零友軍誤傷")

	# 3. 驗證脫鉤技能掛鉤與保底公式（固定同水手數且未觸頂航速差以驗證線性加成）
	var saved_pm1_crew: int = pm1.crew
	pm1.crew = pe1.crew
	pm1.disengage_fail_streak = 0
	pm1.crew_skill_disengage_bonus_bps = 0
	var ch0: int = nc._compute_disengage_chance_bps(pm1, pe1, BigFrac.from_int(3), null)
	pm1.crew_skill_disengage_bonus_bps = 1000
	var ch_skill: int = nc._compute_disengage_chance_bps(pm1, pe1, BigFrac.from_int(3), null)
	_assert_eq_int(ch_skill - ch0, 1000, "crew_skill_disengage_bonus_bps 掛鉤應線性加成")
	pm1.crew_skill_disengage_bonus_bps = 0
	pm1.disengage_fail_streak = 2
	var ch_pity: int = nc._compute_disengage_chance_bps(pm1, pe1, BigFrac.from_int(3), null)
	_assert_true(ch_pity >= ch0 + 2500 or ch_pity == 9000, "連敗 2 次應觸發 +2500 bps 保底（並受 9000 上限夾限）")
	pm1.crew = saved_pm1_crew

	# 4. raider 動機 AI：目標船體 <= 45% 停用實心彈
	var e_r: NavalCombat.CombatShipState = pe1
	e_r.hull_raw = e_r.max_hull_raw
	e_r.ammo = NavalCombat.AMMO_SOLID
	pm1.hull_raw = (pm1.max_hull_raw * 40) / 100
	nc._apply_motive_ai_for_ship(e_r, NavalCombat.MOTIVE_RAIDER, [pm1], BigFrac.from_int(10), BigFrac.from_int(10), 0, 0)
	_assert_true(e_r.ammo != NavalCombat.AMMO_SOLID, "raider 對船體 <=45% 獵物不得繼續使用實心彈")

	# 5. 戰中存讀檔（含白刃鎖定、連敗計數、防再接舷免疫）
	pm1.disengage_fail_streak = 2
	pm1.reboard_immune_ticks = 1
	pm1.reboard_immune_enemy_id = pe1.ship_id
	var snap: Dictionary = nc.export_save_state()
	var js: Dictionary = StrictJson.stringify(snap)
	_assert_true(bool(js.get("ok", false)), "海戰 2.0 存檔應通過 StrictJson 零浮點序列化")
	var parsed: Dictionary = StrictJson.parse(String(js.get("text", "")), false)
	_assert_true(bool(parsed.get("ok", false)), "海戰 2.0 存檔應可無損解析")
	nc.restore_save_state(parsed.get("value", {}) as Dictionary)
	var b_after: NavalCombat.BattleState = nc.get_battle(b.battle_id)
	var pm1_a: NavalCombat.CombatShipState = null
	for s_v in b_after.merchant_ships:
		if String(s_v.ship_id) == "m_b1":
			pm1_a = s_v
	_assert_true(pm1_a != null, "讀檔後應保留 m_b1")
	if pm1_a != null:
		_assert_eq_int(pm1_a.disengage_fail_streak, 2, "讀檔後連敗計數應無損還原")
		_assert_eq_int(pm1_a.reboard_immune_ticks, 1, "讀檔後防再接舷免疫應無損還原")
		_assert_eq_str(pm1_a.reboard_immune_enemy_id, pe1.ship_id, "讀檔後免疫對象應無損還原")
		_assert_true(not pm1_a.melee_partner_id.is_empty(), "讀檔後白刃鎖定應無損還原")


func _test_surrender_derelict_rescue_and_loss() -> void:
	var built: Dictionary = _build_world()
	var world: World = built["world"]
	var nc: NavalCombat = world.naval_combat()
	var st_map: Dictionary = built["ship_types"] as Dictionary
	var fuchuan: Dictionary = st_map["fuchuan"] as Dictionary
	var q_scale: int = int(world.config()["qty_scale"])
	var m_scale: int = int(world.config()["money_scale"])

	# Case A: 勝戰拖帶救回 derelict + 白旗敵艦駐場計入俘獲
	var m_esc: Dictionary = Fleet.make_ship("dr_esc", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var m_der: Dictionary = Fleet.make_ship("dr_der", fuchuan, 1, HULL_SCALE)["ship"]
	var fl_a: Fleet.FleetInstance = _new_player_fleet(world, "pf_rescue", [m_esc, m_der])
	fl_a.cargo_hold.deposit_with_total_cost(SILK_GOOD, 10 * q_scale, 1000 * m_scale, 1000 * m_scale)
	world._day_start_goods[SILK_GOOD] = int(world._day_start_goods.get(SILK_GOOD, 0)) + 10 * q_scale
	world.accounting_engine().capture_initial_baselines(world.to_accounting_ctx())
	var e_a: Dictionary = Fleet.make_ship("dr_e1", fuchuan, 1, HULL_SCALE)["ship"]
	var b_a: NavalCombat.BattleState = nc.start_battle(fl_a, "pb_dr_a", "投降海寇", [e_a], 0, "circle_ming", "外海", 1, 1, false)
	for s_v in b_a.merchant_ships:
		if String(s_v.ship_id) == "dr_der":
			s_v.crew = 0
			s_v.status = NavalCombat.SHIP_DERELICT
	var ea_s: NavalCombat.CombatShipState = b_a.pirate_ships[0] as NavalCombat.CombatShipState
	ea_s.crew = 0
	ea_s.status = NavalCombat.SHIP_SURRENDERED
	var rep_a: Variant = nc.step_battle_round(b_a.battle_id, world, 2)
	_assert_true(rep_a != null, "敵全降應立即結算勝戰")
	if rep_a != null:
		var ra: Dictionary = rep_a as Dictionary
		_assert_eq_str(String(ra["outcome"]), "victory", "敵全降應判 victory")
		_assert_eq_int((ra["merchant_ships_rescued"] as Array).size(), 1, "勝戰應拖帶救回 1 艘 derelict")
		_assert_eq_int((ra["merchant_ships_lost_derelict"] as Array).size(), 0, "勝戰不得遺失 derelict")
		_assert_eq_int(fl_a.cargo_hold.quantity_of(SILK_GOOD), 10 * q_scale, "勝戰拖帶救回貨物應 0 raw 保留")
	_assert_redlines_zero(world, "derelict_rescue")

	# Case B: 撤退／戰敗時 derelict 視同遺失並嚴格守恆扣貨
	var m_esc2: Dictionary = Fleet.make_ship("dl_esc", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var m_der2: Dictionary = Fleet.make_ship("dl_der", fuchuan, 1, HULL_SCALE)["ship"]
	var fl_b: Fleet.FleetInstance = _new_player_fleet(world, "pf_lost_dr", [m_esc2, m_der2])
	fl_b.cargo_hold.deposit_with_total_cost(SILK_GOOD, 10 * q_scale, 1000 * m_scale, 1000 * m_scale)
	world._day_start_goods[SILK_GOOD] = int(world._day_start_goods.get(SILK_GOOD, 0)) + 10 * q_scale
	world.accounting_engine().capture_initial_baselines(world.to_accounting_ctx())
	var e_b: Dictionary = Fleet.make_ship("dl_e1", fuchuan, int(fuchuan["standard_crew"]), HULL_SCALE)["ship"]
	var b_b: NavalCombat.BattleState = nc.start_battle(fl_b, "pb_dr_b", "追擊海寇", [e_b], 0, "circle_ming", "外海", 1, 1, false)
	for s_v in b_b.merchant_ships:
		if String(s_v.ship_id) == "dl_der":
			s_v.crew = 0
			s_v.status = NavalCombat.SHIP_DERELICT
		else:
			s_v.x = BigFrac.from_int(-b_b.axis_limit)
			s_v.order = NavalCombat.ORDER_RETREAT
	var rep_b: Variant = nc.step_battle_round(b_b.battle_id, world, 2)
	_assert_true(rep_b != null, "撤退脫界應結算")
	if rep_b != null:
		var rb: Dictionary = rep_b as Dictionary
		_assert_eq_int((rb["merchant_ships_lost_derelict"] as Array).size(), 1, "撤退時 derelict 應判遺失")
		_assert_eq_int(fl_b.cargo_hold.quantity_of(SILK_GOOD), 5 * q_scale, "兩艘同容船遺失 1 艘應精確核銷 50% 貨物")
	_assert_redlines_zero(world, "derelict_lost")


func _test_ui_controls_whiteflag_and_derelict() -> void:
	var session := GameSession.new()
	var sr: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": HOME_PORT,
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "白銀驗收行",
	})
	_assert_true(bool(sr.get("ok", false)), "UI 測試開局應成功")
	UiRegistry.set_session(session)
	session.set_sim_speed(3)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen: Node = map_ps.instantiate()
	root.add_child(screen)
	await process_frame

	var world: World = session.world()
	var nc: NavalCombat = world.naval_combat()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(session.player_initial_fleet_id())
	var st_f: Dictionary = (fl.ships[0] as Dictionary)["ship_type"] as Dictionary
	var m_extra: Dictionary = Fleet.make_ship("player_ship_der", st_f, 1, HULL_SCALE)["ship"]
	fl.replace_ships([fl.ships[0], m_extra])
	var e1: Dictionary = Fleet.make_ship("pir_act_1", st_f, int(st_f["standard_crew"]), HULL_SCALE)["ship"]
	var e2: Dictionary = Fleet.make_ship("pir_sur_1", st_f, 1, HULL_SCALE)["ship"]
	var b: NavalCombat.BattleState = nc.start_battle(fl, "pb_ui24", "白旗海寇", [e1, e2], 0, "circle_ming", "泉州外海", 1, world.current_tick(), false)
	for s_v in b.merchant_ships:
		if String(s_v.ship_id) == "player_ship_der":
			s_v.crew = 0
			s_v.status = NavalCombat.SHIP_DERELICT
	for s_v in b.pirate_ships:
		if String(s_v.ship_id) == "pir_sur_1":
			s_v.crew = 0
			s_v.status = NavalCombat.SHIP_SURRENDERED

	var tick_before: int = world.current_tick()
	screen.call("open_naval_combat_modal", b.battle_id)
	await process_frame
	var combat: Control = screen.call("get_naval_combat_modal") as Control
	var ctl: Dictionary = combat.call("get_controls") as Dictionary

	# 1. 開戰自動暫停 & 4 段倍速字級 >= 14px
	_assert_eq_int(int(combat.call("tactical_speed")), 0, "開戰視窗開啟時應預設自動暫停")
	var spd_btns: Dictionary = ctl["speed_btns"] as Dictionary
	_assert_eq_int(spd_btns.size(), 4, "應提供 4 段戰術倍速按鈕")
	for sc in [0, 1, 2, 3]:
		var btn: Button = spd_btns[sc] as Button
		_assert_true(btn != null and btn.get_theme_font_size("font_size") >= 14, "倍速鈕字級須 >= 14px")

	# 2. 戰術推演與大地圖時間軸完全解耦
	var intervals: Dictionary = session.naval_combat_speed_intervals_ms()
	_assert_eq_int(int(intervals["1"]), 1200, "慢速間隔須為 1200 ms")
	_assert_eq_int(int(intervals["2"]), 600, "正常間隔須為 600 ms")
	_assert_eq_int(int(intervals["3"]), 250, "快速間隔須為 250 ms")
	combat.call("set_tactical_speed", 3)
	combat.call("_step_tactical_clock", 260)
	_assert_eq_int(world.current_tick(), tick_before, "海戰戰術推演期間大地圖時鐘不得前進")
	_assert_true(b.rounds_elapsed >= 1, "戰術快轉應單獨推進海戰刻度")

	# 3. 白旗敵艦與失控漂流我艦表現驗證
	screen.call("refresh_ui")
	await process_frame
	var enemy_rows: Dictionary = (combat.call("get_controls") as Dictionary)["enemy_rows"] as Dictionary
	_assert_true(enemy_rows.has("pir_sur_1"), "投降敵艦應保留於戰場畫面")
	if enemy_rows.has("pir_sur_1"):
		var wf: TextureRect = (enemy_rows["pir_sur_1"] as Dictionary)["white_flag"] as TextureRect
		_assert_true(wf != null and wf.visible and wf.texture != null, "投降敵艦頭頂應顯示 UI_Naval_WhiteFlag")
		_assert_true(wf.tooltip_text.contains("已降伏"), "白旗懸停提示應標示已降伏")

	var cards: Dictionary = (combat.call("get_controls") as Dictionary)["cards"] as Dictionary
	_assert_true(cards.has("player_ship_der"), "失控漂流我艦應保留於戰場畫面")
	if cards.has("player_ship_der"):
		var db: Control = (cards["player_ship_der"] as Dictionary)["derelict_badge"] as Control
		_assert_true(db != null and db.visible, "失控漂流我艦應顯示狀態徽記")
		_assert_true(db.tooltip_text.contains("失控漂流"), "失控漂流提示應包含失控漂流")
		combat.call("_on_player_ship_clicked", "player_ship_der")
		_assert_true(not ((cards["player_ship_der"] as Dictionary)["palette"] as Control).visible, "失控漂流我艦不得展開指令盤")

	# 4. 戰報視窗含救回／失控遺失且禁 × 與 .0
	if nc.get_battle(b.battle_id) != null:
		for s_v in b.pirate_ships:
			s_v.crew = 0
			s_v.status = NavalCombat.SHIP_SURRENDERED
		nc.step_battle_round(b.battle_id, world, world.current_tick())
	var rid: String = session.latest_player_battle_report_id()
	_assert_true(not rid.is_empty(), "應產生戰報")
	screen.call("close_active_modal")
	screen.call("open_battle_report_modal", rid)
	await process_frame
	var rep_v: Dictionary = session.battle_report_view(rid)
	var rows: Array = rep_v.get("count_rows", []) as Array
	_assert_true(rows.size() == 5, "戰報應呈現 5 項全形計數卡（含救回與失控遺失）")
	for row_v in rows:
		var rs: String = String(row_v)
		_assert_true(not rs.contains("×") and not rs.contains(".0"), "戰報計數格式不得含乘號或 .0: %s" % rs)

	screen.call("close_active_modal")
	if screen.get_parent() == root:
		root.remove_child(screen)
	screen.free()
	UiRegistry.clear()
	await process_frame


func _run_all() -> void:
	_test_core_opening_and_boundary()
	_test_melee_cover_disengage_and_ai()
	_test_surrender_derelict_rescue_and_loss()
	await _test_ui_controls_whiteflag_and_derelict()
	print("[G24-Parity-And-UI-Smoke] passed=%d failed=%d" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false
