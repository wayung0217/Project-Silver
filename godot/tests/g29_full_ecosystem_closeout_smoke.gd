extends SceneTree

## G29 收官驗收煙霧與 3 態互動截圖驗證：
## 1) Greenfield First（空地優先新建產能；空地尚存時不良資產抄底僅鎖定 tier >= 2）
## 2) execute_workshop_acquisition 當刻立即解綁孤兒 MerchantAutoRoute 並釋放商棧原料保留額度
## 3) 獨立商首分紅公庫底線 governor_dividend_treasury_floor == 5000 兩
## 4) 選擇性 --snap-dir=<path> 輸出 3 張關鍵互動實機截圖至 artifacts/：
##    - g29_acq_card_distressed.png
##    - g29_yamen_gov_player.png
##    - g29_yamen_gov_hostile.png

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")

var _passed: int = 0
var _failed: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[G29-FAIL] %s" % msg)


func _fund(led: Ledger, acct_ref: Array, amount_raw: int, day: int) -> void:
	var at: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(acct_ref[0]))
	var idx: int = led.find_account(at, String(acct_ref[1]))
	if idx < 0:
		led.register_account(at, String(acct_ref[1]), 0)
		idx = led.find_account(at, String(acct_ref[1]))
	led.transfer(day, Ledger.make_spec(Ledger.MoneyFlowCategory.RENT, Ledger.MARS_POOL_INDEX, idx, amount_raw, Ledger.ExpenseNature.PASSIVE, "g29_test_fund"))


func _parse_snap_dir() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--snap-dir="):
			return arg.trim_prefix("--snap-dir=")
	return ""


func _wait_frames(n: int) -> void:
	for _i in range(n):
		await process_frame


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	UIMotion.instant_mode = true
	var snap_dir: String = _parse_snap_dir()

	var assets: AssetProvider = AssetProvider.new()
	var tb: ThemeBuilder = ThemeBuilder.new(assets)
	var session: GameSession = GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"player_company_name": "東寧行",
		"home_port_id": "yuegang",
		"starting_preset_id": "wealthy",
		"rival_count": 8,
	})
	_assert_true(bool(start_res.get("ok", false)), "start_new_game ok")
	var w = session.world()
	var led: Ledger = w.ledger()
	var pg = w.polity_governance()
	var rtd = w.rival_tycoon_director()
	var m_scale: int = int(w.config()["money_scale"])
	var q_scale: int = int(w.config()["qty_scale"])
	_assert_true(pg != null and rtd != null, "pg and rtd present")

	# 1. 驗證獨立商首分紅公庫底線 == 5,000 兩
	var floor_raw: int = Pricing.big_frac_to_money_raw(pg.config()["governor_dividend_treasury_floor"] as Array, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	_assert_true(floor_raw == 5000 * m_scale, "governor_dividend_treasury_floor == 5000 taels")

	# 2. 驗證 Greenfield First 設定與空地抄底門檻（T1 封鎖、T2+ 放行）
	# G39 起預設標準難度關閉 AI 主動收購，此單元測試局部開啟以驗證 Greenfield First 門檻與孤兒專線解綁邏輯
	rtd._property_acquisition_enabled = true
	var rival_ids: Array = rtd.active_rival_ids()
	_assert_true(rival_ids.size() >= 2, "at least 2 active rivals")
	var buyer_id: String = String(rival_ids[0])
	var seller_id: String = String(rival_ids[1])
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var buyer_ref: Array = [trader_type, buyer_id]
	var seller_ref: Array = [trader_type, seller_id]
	_fund(led, buyer_ref, 2000000 * m_scale, 0)

	var city_id: String = ""
	var t1_ws = null
	var t2_ws = null
	var city_ids: Array = w.list_city_ids()
	city_ids.sort()
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		if w.city_grid_of(cid) == null or not bool(rtd._city_grid_has_buildable_plot(w, cid, "workshop")):
			continue
		var sim_c = w.get_city(cid)
		var f_t1 = null
		var f_t2 = null
		for ws in sim_c.workshops():
			var wt: String = String(ws.owner_account[0])
			if wt != "city" and wt != "city_lord" and wt != "city_treasury":
				continue
			if f_t1 == null and int(ws.tier) == 1 and (String(ws.output_good_id) == "salt" or String(ws.output_good_id) == "tea"):
				f_t1 = ws
			elif f_t2 == null and int(ws.tier) >= 2 and (not ws.full_input_demands.is_empty()) and rtd.PRIORITY_T2_T3_GOODS.has(String(ws.output_good_id)) and bool(rtd._has_viable_input_supply(w, buyer_id, cid, String(ws.output_good_id), int(ws.full_output_qty_raw), ws.full_input_demands, int(ws.worker_class), int(ws.max_workers), int(ws.tier), BigFrac.from_int(2000000))):
				f_t2 = ws
		if f_t1 != null and f_t2 != null:
			city_id = cid
			t1_ws = f_t1
			t2_ws = f_t2
			break
	_assert_true(not city_id.is_empty() and t1_ws != null and t2_ws != null, "found test city with land + T1 + T2+")

	var sim = w.get_city(city_id)
	var b_wh_res: Dictionary = w.establish_trader_warehouse(buyer_id, city_id, 0)
	var s_wh_res: Dictionary = w.establish_trader_warehouse(seller_id, city_id, 0)
	var b_wh = w.get_trader_warehouse(city_id, buyer_id)
	var s_wh = w.get_trader_warehouse(city_id, seller_id)
	_assert_true(bool(b_wh_res.get("ok", false)) and bool(s_wh_res.get("ok", false)) and b_wh != null and s_wh != null, "trader warehouses established")
	pg.record_contribution(city_id, buyer_ref, 50000 * m_scale, "market_trade")

	var third_id: String = String(rival_ids[2])
	var third_ref: Array = [trader_type, third_id]
	var t_wh_res: Dictionary = w.establish_trader_warehouse(third_id, city_id, 0)
	var t_wh_ref: Array = ["trader", city_id, third_id]
	_assert_true(bool(t_wh_res.get("ok", false)), "third trader warehouse established")

	# 讓 t1_ws 過冷卻停工淪為 nav_floor；其他所有 T2+ 暫移給 third_ref 並留在冷卻期內，確保 seller_ref 之後僅持有 t2_ws 單一工坊
	var s_wh_ref: Array = ["trader", city_id, seller_id]
	sim.transfer_workshop_ownership(String(t1_ws.workshop_id), seller_ref, s_wh_ref, 0)
	sim.mothball_workshop(String(t1_ws.workshop_id), 1)
	for ws2 in sim.workshops():
		if int(ws2.tier) >= 2:
			sim.transfer_workshop_ownership(String(ws2.workshop_id), third_ref, t_wh_ref, 99)
	w._current_day = 100
	var q_t1: Dictionary = w.quote_workshop_acquisition(buyer_ref, city_id, String(t1_ws.workshop_id))
	_assert_true(bool(q_t1.get("can_acquire", false)) and String(q_t1.get("valuation_basis", "")) == "nav_floor", "T1 ws is distressed nav_floor")
	var ports_arr: Array[String] = [city_id]
	var bought_t1: bool = bool(rtd._try_acquire_property(w, buyer_id, ports_arr, BigFrac.from_int(1500000), true))
	_assert_true(not bought_t1, "Greenfield First blocks T1 distressed M&A when land available")

	# 3. 驗證 T2+ 淪為不良資產時可精準狙擊，且當刻立即解除原業主孤兒專線並釋放原料保留額度
	sim.transfer_workshop_ownership(String(t2_ws.workshop_id), seller_ref, s_wh_ref, 0)
	sim.mothball_workshop(String(t2_ws.workshop_id), 1)
	var in_gid: String = String((t2_ws.full_input_demands[0] as Array)[0])
	var out_gid: String = String(t2_ws.output_good_id)
	s_wh.deposit_unit_money(in_gid, 20 * q_scale, 0)

	var seller_fleet: Fleet.FleetInstance = null
	for fl_v in w.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == seller_id:
			seller_fleet = fl
			break
	_assert_true(seller_fleet != null, "found seller fleet")
	var other_port: String = ""
	for cid_v2 in city_ids:
		if String(cid_v2) != city_id:
			other_port = String(cid_v2)
			break
	var stops: Array = [
		AutoRoute.make_stop(other_port, [
			AutoRoute.make_action(AutoRoute.ACTION_SELL_TO_MARKET, out_gid),
			AutoRoute.make_action(AutoRoute.ACTION_BUY_FROM_MARKET, in_gid),
		]),
		AutoRoute.make_stop(city_id, [
			AutoRoute.make_action(AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE, in_gid),
			AutoRoute.make_action(AutoRoute.ACTION_LOAD_FROM_WAREHOUSE, out_gid),
		]),
	]
	var ctrl_new = AutoRoute.create_route(stops, w.sea_chart(), 0, true)
	w.set_merchant_auto_route(seller_fleet.fleet_id, ctrl_new)
	_assert_true(w.get_player_auto_route(seller_fleet.fleet_id) != null, "orphan candidate liner attached")

	var bought_t2: bool = bool(rtd._try_acquire_property(w, buyer_id, ports_arr, BigFrac.from_int(1500000), true))
	_assert_true(bought_t2, "Greenfield First allows T2+ distressed snipe when land available")
	_assert_true(w.get_player_auto_route(seller_fleet.fleet_id) == null, "orphan liner detached IMMEDIATELY on workshop loss")
	_assert_true(int(rtd.telemetry()["orphan_liners_detached"]) >= 1, "orphan_liners_detached telemetry incremented")

	# 驗證每日餘料清倉不再保留失去之工坊原料
	var before_raw: int = s_wh.quantity_of(in_gid)
	rtd._clear_private_warehouse_surplus(w, seller_id, 100)
	_assert_true(s_wh.quantity_of(in_gid) < before_raw, "former owner warehouse surplus cleared after losing workshop")

	# 3b. 驗證新業主復工後每日自當地公開市集補購原料入私倉，且清倉不回賣備料額度、守恆 0 raw
	sim.reopen_workshop(String(t2_ws.workshop_id), 100)
	var b_before: int = b_wh.quantity_of(in_gid)
	rtd._procure_private_warehouse_inputs(w, buyer_id, 100)
	var b_after: int = b_wh.quantity_of(in_gid)
	_assert_true(b_after > b_before, "new owner daily local input procurement fills private warehouse")
	_assert_true(int(rtd.telemetry()["private_inputs_procured_qty_raw"]) > 0, "private_inputs_procured_qty_raw telemetry incremented")
	rtd._clear_private_warehouse_surplus(w, buyer_id, 100)
	_assert_true(b_wh.quantity_of(in_gid) == b_after, "surplus clear preserves freshly procured input buffer")
	_assert_true(led.assert_conservation(), "ledger conservation holds after private input procurement")

	# 4. 可選互動態實機截圖輸出（僅在提供 --snap-dir= 時執行）
	if not snap_dir.is_empty():
		DirAccess.make_dir_recursive_absolute(snap_dir)
		root.size = Vector2i(1920, 1080)
		var vp_bg: ColorRect = ColorRect.new()
		vp_bg.color = Color("#0E0A07")
		vp_bg.size = Vector2(1920.0, 1080.0)
		root.add_child(vp_bg)

		var p_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], session.player_id()]
		var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, session.player_id())
		led.inject_shareholder_capital(p_idx, 900000 * m_scale)
		w.create_player_warehouse(city_id, session.player_id())
		pg.record_contribution(city_id, p_ref, 80000 * m_scale, "market_trade")

		# 截圖 1：城內視圖點擊外商不良資產工坊開啟「產權併購估價卡（含雙軌估值與不良抄底標籤）」
		var civ: CityInteriorView = CityInteriorView.new()
		root.add_child(civ)
		civ.position = Vector2.ZERO
		civ.size = Vector2(1920.0, 1080.0)
		civ.setup(session, assets, tb)
		civ.open_city(city_id)
		await _wait_frames(3)
		var dist_ws_id: String = String(t1_ws.workshop_id)
		var acq_open: Dictionary = civ.open_acquisition_card("workshop", dist_ws_id)
		_assert_true(bool(acq_open.get("ok", false)), "acquisition card opened for snapshot")
		await _wait_frames(4)
		var img1: Image = root.get_texture().get_image()
		var p1: String = snap_dir.path_join("g29_acq_card_distressed.png")
		_assert_true(img1 != null and img1.save_png(p1) == OK, "saved snapshot 1: %s" % p1)
		civ.visible = false

		# 注資公庫以呈現真實非零商首分紅（公庫 85,000 兩 > 5,000 兩分紅安全底線）
		var tr_ref: Array = sim.municipal_treasury_account()
		_fund(led, tr_ref, 85000 * m_scale, 180)
		w.accounting_engine().record_land_rent_transfer([Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID], tr_ref, 85000 * m_scale)
		pg.run_governor_review(w.world_ctx(), 180)
		pg.record_daily_city_tax(city_id, 15000 * m_scale)
		pg.record_daily_land_rent(city_id, 10000 * m_scale)
		var div_paid: Array = pg.settle_daily_governor_dividends(w.world_ctx(), 181)
		_assert_true(div_paid.size() == 1 and int((div_paid[0] as Dictionary)["payout_raw"]) >= 3000 * m_scale, "dividend 12% of >=25k >= 3,000 taels")

		var yamen: YamenTreasuryModal = YamenTreasuryModal.new()
		root.add_child(yamen)
		yamen.size = Vector2(1480.0, 960.0)
		yamen.position = Vector2(220.0, 60.0)
		yamen.setup(session, assets, tb)

		# 截圖 2：市舶司第三分頁「本號現任商首主政態（雙政令三檔按鈕啟用＋累計分紅顯示）」
		yamen.open_modal(city_id, YamenTreasuryModal.TAB_GOVERNANCE)
		await _wait_frames(4)
		var img2: Image = root.get_texture().get_image()
		var p2: String = snap_dir.path_join("g29_yamen_gov_player.png")
		_assert_true(img2 != null and img2.save_png(p2) == OK, "saved snapshot 2: %s" % p2)

		# 截圖 3：市舶司第三分頁「遭宿敵商首開 3.0x 重課／4% 重關之朱紅警示態」
		pg.set_governor(city_id, seller_ref)
		pg._policy_cooldown_exempt[city_id] = true
		pg.set_governor_port_policy(w.world_ctx(), seller_ref, city_id, BigFrac.make_ints(1, 25), BigFrac.from_int(3), w.active_round_index())
		yamen.refresh()
		await _wait_frames(4)
		var img3: Image = root.get_texture().get_image()
		var p3: String = snap_dir.path_join("g29_yamen_gov_hostile.png")
		_assert_true(img3 != null and img3.save_png(p3) == OK, "saved snapshot 3: %s" % p3)

		yamen.queue_free()
		civ.queue_free()
		vp_bg.queue_free()

	# 5. G29B 雙端配置一致性、T3 預瞻晉升勞力池與 80% 空殼護欄、30 日短跑驗證
	var g29b_res: Dictionary = preload("res://core/world/world_builder.gd").load_and_build_world("", {"seed_override": 42})
	_assert_true(bool(g29b_res.get("ok", false)), "g29b default WorldBuilder build ok")
	var g29b_built: Dictionary = g29b_res["built"]
	var g29b_w = g29b_built["world"]
	var g29b_rtd = g29b_built["rival_tycoon_director"]
	var g29b_pg = g29b_built["polity_governance"]
	var g29b_rids: Array = g29b_rtd.active_rival_ids()
	_assert_true(g29b_rids.size() == 12, "g29b default rival_count == 12")
	_assert_true(g29b_rids.has("rival_anping_chen") and g29b_rids.has("rival_yuegang_lin"), "g29b default rival IDs match Python")
	_assert_true(bool(g29b_rtd._prefer_greenfield_when_land_available) == true, "g29b prefer_greenfield wired")
	_assert_true(int(g29b_rtd._opportunistic_mna_min_tier_when_land_available) == 2, "g29b mna min tier wired")
	_assert_true(bool(g29b_rtd._use_active_workers_for_greenfield_check) == true, "g29b use_active_workers wired")
	_assert_true(int(g29b_rtd._workshop_input_buffer_days) == 2, "g29b workshop_input_buffer_days wired")
	var g29b_floor_raw: int = Pricing.big_frac_to_money_raw(g29b_pg.config()["governor_dividend_treasury_floor"] as Array, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	_assert_true(g29b_floor_raw == 5000 * m_scale, "g29b governor_dividend_treasury_floor wired")
	var SettlementMod = preload("res://core/economy/settlement.gd")
	var yg_sim = g29b_w.get_city("yuegang")
	var elite_ws_g = null
	for ws_g in yg_sim.workshops():
		if int(ws_g.worker_class) == SettlementMod.ResidentClass.ELITE and not ws_g.is_mothballed:
			if elite_ws_g == null:
				elite_ws_g = ws_g
			yg_sim.mothball_workshop(String(ws_g.workshop_id), 0)
	var saved_pops: Dictionary = yg_sim._populations.duplicate()
	var saved_sats: Dictionary = yg_sim._satisfactions.duplicate()
	var mig_thr_g: Array = (yg_sim.config()["satisfaction_config"] as Dictionary)["migration_threshold"] as Array
	yg_sim._populations[SettlementMod.ResidentClass.ELITE] = 0
	yg_sim._populations[SettlementMod.ResidentClass.MIDDLE] = 100
	yg_sim._satisfactions[SettlementMod.ResidentClass.MIDDLE] = mig_thr_g
	_assert_true(bool(g29b_rtd._can_build_greenfield_for_class(g29b_w, yg_sim, SettlementMod.ResidentClass.ELITE, 30)), "g29b elite lookahead unlocks when middle sat >= threshold")
	yg_sim._satisfactions[SettlementMod.ResidentClass.MIDDLE] = BigFrac.sub(mig_thr_g, BigFrac.from_int(1))
	# G43-P7 統一勞力池：全城可就業人口（貧+中+精）餘裕充足且稼動率 >= 80% 時，不再受中產滿意度預瞻卡死
	_assert_true(bool(g29b_rtd._can_build_greenfield_for_class(g29b_w, yg_sim, SettlementMod.ResidentClass.ELITE, 30)), "g29b unified labor pool allows build when total pool has surplus")
	yg_sim._satisfactions[SettlementMod.ResidentClass.MIDDLE] = mig_thr_g
	if elite_ws_g != null:
		var ews_id: String = String(elite_ws_g.workshop_id)
		yg_sim.reopen_workshop(ews_id, 0)
		var saved_active: Array = []
		for ws_chk in yg_sim.workshops():
			saved_active.append(ws_chk.active_workers)
			if not ws_chk.is_mothballed:
				ws_chk.active_workers = 0
		_assert_true(not bool(g29b_rtd._can_build_greenfield_for_class(g29b_w, yg_sim, SettlementMod.ResidentClass.ELITE, 30)), "g29b empty-shell guard blocks when citywide occupancy < 80%")
		yg_sim._populations = saved_pops.duplicate()
		for ws_chk in yg_sim.workshops():
			if not ws_chk.is_mothballed:
				ws_chk.active_workers = int(ws_chk.effective_max_workers())
		_assert_true(bool(g29b_rtd._can_build_greenfield_for_class(g29b_w, yg_sim, SettlementMod.ResidentClass.ELITE, 30)), "g29b empty-shell guard passes when citywide occupancy >= 80%")
	# 還原後再跑 30 天（以獨立新世界避免上述測試狀態污染）
	var g29b_30_res: Dictionary = preload("res://core/world/world_builder.gd").load_and_build_world("", {"seed_override": 42})
	var g29b_30_w = g29b_30_res["built"]["world"]
	var g29b_30_rtd = g29b_30_res["built"]["rival_tycoon_director"]
	for _d30 in range(30):
		for _t30 in range(24):
			g29b_30_w.advance_tick()
	_assert_true(g29b_30_w.ledger().assert_conservation(), "g29b 30d ledger conservation holds")
	var cls_tot: Dictionary = {0: 0, 1: 0, 2: 0, 3: 0}
	for cid30 in g29b_30_w.list_city_ids():
		var ps30: Dictionary = g29b_30_w.get_city(cid30).populations()
		for ck in [SettlementMod.ResidentClass.POOR, SettlementMod.ResidentClass.MIDDLE, SettlementMod.ResidentClass.ELITE, SettlementMod.ResidentClass.RICH]:
			cls_tot[ck] = int(cls_tot[ck]) + int(ps30.get(ck, 0))
	_assert_true(int(cls_tot[SettlementMod.ResidentClass.POOR]) > 0 and int(cls_tot[SettlementMod.ResidentClass.MIDDLE]) > 0 and int(cls_tot[SettlementMod.ResidentClass.ELITE]) > 0 and int(cls_tot[SettlementMod.ResidentClass.RICH]) > 0, "g29b 30d all 4 classes > 0: %s" % str(cls_tot))
	g29b_30_rtd.on_day_end(g29b_30_w, 45, 45 * 24)
	_assert_true(int(g29b_30_rtd.telemetry()["warehouses_established"]) > 0, "g29b 30d+review45 rivals established warehouses")
	# 驗證 G29B 富戶兩大新開關與綠地零魔術數字欄位已同步接入 GDScript
	var g29b_sat_cfg: Dictionary = yg_sim.config()["satisfaction_config"] as Dictionary
	var g29b_pop_cfg: Dictionary = yg_sim.config()["population_flow_config"] as Dictionary
	_assert_true(bool(g29b_sat_cfg.get("rich_inherit_elite_consumer_quorum", false)) == true, "g29b rich_inherit_elite_consumer_quorum wired == true")
	_assert_true(bool(g29b_pop_cfg.get("rich_can_leave_city_directly", true)) == false, "g29b rich_can_leave_city_directly wired == false")
	_assert_true(int(g29b_rtd._greenfield_max_workshops_per_city) == int(g29b_rtd.resolved_industry_profile()["greenfield_max_workshops_per_city"]), "g29b greenfield_max_workshops_per_city wired to resolved profile")
	_assert_true(int(g29b_rtd._greenfield_max_price_band) == 2, "g29b greenfield_max_price_band wired")
	_assert_true(int(g29b_rtd._greenfield_shortage_band_threshold) == 1, "g29b greenfield_shortage_band_threshold wired")
	_assert_true(bool(g29b_rtd._greenfield_require_shortage_or_high_price) == false, "g29b greenfield_require_shortage_or_high_price wired")
	var PopMod = preload("res://core/economy/population.gd")
	var all_g_q: Array = ["rice", "salt", "tea", "sugar", "meat", "liquor", "tools", "cloth", "porcelain", "silk", "lacquerware", "spices"]
	var recs_3of4: Array = []
	var recs_2of4: Array = []
	var recs_miss_base: Array = []
	for gq in all_g_q:
		recs_3of4.append({"resident_class": SettlementMod.ResidentClass.RICH, "good_id": gq, "satisfied": gq != "lacquerware"})
		recs_2of4.append({"resident_class": SettlementMod.ResidentClass.RICH, "good_id": gq, "satisfied": gq != "lacquerware" and gq != "porcelain"})
		recs_miss_base.append({"resident_class": SettlementMod.ResidentClass.RICH, "good_id": gq, "satisfied": gq != "cloth"})
	var g29b_pen: Dictionary = yg_sim.config()["necessity_shortage_penalties"] as Dictionary
	var g29b_bon: Dictionary = yg_sim.config()["consumer_good_bonuses"] as Dictionary
	var rq_pop: Dictionary = {SettlementMod.ResidentClass.RICH: 10}
	var rq_sat: Dictionary = {SettlementMod.ResidentClass.RICH: BigFrac.from_int(60)}
	var rq_r1: Dictionary = PopMod.update_class_satisfactions(rq_pop, rq_sat, recs_3of4, g29b_pen, g29b_bon, g29b_sat_cfg)
	var rq_r2: Dictionary = PopMod.update_class_satisfactions(rq_pop, rq_sat, recs_2of4, g29b_pen, g29b_bon, g29b_sat_cfg)
	var rq_r3: Dictionary = PopMod.update_class_satisfactions(rq_pop, rq_sat, recs_miss_base, g29b_pen, g29b_bon, g29b_sat_cfg)
	_assert_true(bool(rq_r1["ok"]) and BigFrac.cmp(rq_r1["satisfactions"][SettlementMod.ResidentClass.RICH], BigFrac.from_int(65)) == 0, "g29b GDScript rich quorum 3/4 T3 rises 60->65")
	# G43-P7 T2 4選3 / T3 4選2 Quorum：2/4 T3 + 4/4 T2 亦達滿分 100（60->65）；3/4 T2 + 4/4 T3 亦達滿分 100（60->65）
	_assert_true(bool(rq_r2["ok"]) and BigFrac.cmp(rq_r2["satisfactions"][SettlementMod.ResidentClass.RICH], BigFrac.from_int(65)) == 0, "g29b GDScript rich quorum 2/4 T3 rises 60->65")
	_assert_true(bool(rq_r3["ok"]) and BigFrac.cmp(rq_r3["satisfactions"][SettlementMod.ResidentClass.RICH], BigFrac.from_int(65)) == 0, "g29b GDScript rich quorum 3/4 T2 rises 60->65")
	var pf_a_res: Dictionary = PopMod.run_daily_population_flow(
		{SettlementMod.ResidentClass.POOR: 100, SettlementMod.ResidentClass.MIDDLE: 0, SettlementMod.ResidentClass.ELITE: 0, SettlementMod.ResidentClass.RICH: 20},
		{SettlementMod.ResidentClass.POOR: BigFrac.from_int(60), SettlementMod.ResidentClass.MIDDLE: BigFrac.from_int(60), SettlementMod.ResidentClass.ELITE: BigFrac.from_int(60), SettlementMod.ResidentClass.RICH: BigFrac.zero()},
		200,
		[],
		g29b_pop_cfg,
		PopMod.zero_remainders())
	var pf_a_rep: Dictionary = pf_a_res.get("report", {}) as Dictionary
	_assert_true(bool(pf_a_res["ok"]) and int(pf_a_rep["left_by_class"][SettlementMod.ResidentClass.RICH]) == 0 and int(pf_a_rep["demoted_rich_to_elite"]) >= 0, "g29b GDScript Scheme A rich_can_leave_city_directly==false => left[RICH]==0")
	var _unused_saved: Array = [saved_pops, saved_sats]

	print("[G29-CLOSEOUT-SMOKE] passed=%d failed=%d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
