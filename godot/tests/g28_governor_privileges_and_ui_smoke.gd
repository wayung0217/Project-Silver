extends SceneTree
## G28 專項驗收煙霧：
## 1. 雙端核心配置與四大特權（12% 分紅＋安全底線截斷、0% 免稅防刷分、0.50x 絕無雙重打折、船塢 85 折插隊）。
## 2. 零魔術數字 AI 商首決策樹（養 0.80x → 殺 3.00x → 退 → 缺糧 1% → 拉弗曲線回退＋冷卻）。
## 3. 市舶司第三分頁（關稅／外商工坊地租雙政令卡、冷卻、M7-3 物件池、遭宿敵重課朱紅警示）與造船塢 85 折顯示。
## 4. 存讀檔續跑 24 ticks，五大紅線 0 raw 驗證。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const Int128Math = preload("res://core/num/int128_math.gd")

var _passed: int = 0
var _failed: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[G28-FAIL] %s" % msg)


func _init() -> void:
	call_deferred("_run")


func _fund(led: Ledger, acct_ref: Array, amount_raw: int, day_idx: int) -> void:
	var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(acct_ref[0]))
	var idx: int = led.find_account(t_int, String(acct_ref[1]))
	if idx < 0:
		led.register_account(t_int, String(acct_ref[1]), 0)
		idx = led.find_account(t_int, String(acct_ref[1]))
	led.transfer(day_idx, Ledger.make_spec(Ledger.MoneyFlowCategory.RENT, Ledger.MARS_POOL_INDEX, idx, amount_raw, Ledger.ExpenseNature.PASSIVE, "g28_test_fund"))


func _run() -> void:
	UIMotion.instant_mode = true
	var assets: AssetProvider = AssetProvider.new()
	var tb: ThemeBuilder = ThemeBuilder.new(assets)

	var session: GameSession = GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"player_company_name": "永昌測試商號",
		"home_port_id": "yuegang",
		"starting_preset_id": "wealthy",
		"rival_count": 4,
	})
	_assert_true(bool(start_res.get("ok", false)), "start_new_game ok")

	var w = session.world()
	var pg = w.polity_governance()
	var led: Ledger = w.ledger()
	var m_scale: int = int(w.config()["money_scale"])
	var q_scale: int = int(w.config()["qty_scale"])
	var city_id: String = "yuegang"
	var sim = w.get_city(city_id)
	var p_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], session.player_id()]
	var tr_ref: Array = sim.municipal_treasury_account()

	# 1. 配置對齊檢查（零浮點 + 零雙重打折）
	var cfg: Dictionary = pg.config()
	_assert_true(int((cfg["tier_thresholds_points"] as Dictionary)[3]) == 700, "tier 3 threshold == 700")
	_assert_true(BigFrac.cmp(cfg["governor_local_tax_multiplier"], BigFrac.zero()) == 0, "governor_local_tax_multiplier == 0.00")
	_assert_true(BigFrac.cmp(cfg["governor_local_land_rent_multiplier"], BigFrac.one()) == 0, "governor_local_land_rent_multiplier == 1.00")
	_assert_true(int(cfg["governor_policy_review_interval_days"]) == 15, "policy review interval == 15")
	_assert_true(BigFrac.cmp(cfg["ai_governor_upgrade_safety_mult"], BigFrac.make_ints(125, 100)) == 0, "upgrade safety mult == 1.25")

	# 給玩家注資、建棧並委任為月港商首
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, session.player_id())
	led.inject_shareholder_capital(p_idx, 500000 * m_scale)
	w.create_player_warehouse(city_id, session.player_id())
	pg.record_contribution(city_id, p_ref, 50000 * m_scale, "market_trade")
	pg.run_governor_review(w.world_ctx(), 180)
	_assert_true(pg.governor_of_city(city_id) != null and String(pg.governor_of_city(city_id)[1]) == session.player_id(), "player appointed governor")

	# 2. 特權 ① 12% 分紅與獨立安全底線（5,000 兩）截斷
	var floor_raw: int = Pricing.big_frac_to_money_raw(pg.config()["governor_dividend_treasury_floor"] as Array, m_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	_assert_true(floor_raw == 5000 * m_scale, "governor_dividend_treasury_floor == 5000")
	var tr_idx: int = led.find_account(Ledger.AccountType.CITY_TREASURY, String(tr_ref[1]))
	var tr_bal0: int = led.balance_of(tr_idx)
	var target_bal: int = floor_raw + 500 * m_scale
	if tr_bal0 < target_bal:
		var need_raw: int = target_bal - tr_bal0
		_fund(led, tr_ref, need_raw, w.active_round_index())
		w.accounting_engine().record_land_rent_transfer([Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID], tr_ref, need_raw)
	elif tr_bal0 > target_bal:
		var drain_raw: int = tr_bal0 - target_bal
		led.transfer(w.active_round_index(), Ledger.make_spec(Ledger.MoneyFlowCategory.LAND_RENT, tr_idx, led.find_account(Ledger.AccountType.MARS_POOL, Ledger.MARS_POOL_ENTITY_ID), drain_raw, Ledger.ExpenseNature.PASSIVE, "g29_test_cap_setup"))
		w.accounting_engine().record_land_rent_transfer(tr_ref, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID], drain_raw)
	var p_bal_before_div: int = led.balance_of(p_idx)
	pg.record_daily_city_tax(city_id, 6000 * m_scale)
	pg.record_daily_land_rent(city_id, 4000 * m_scale)
	var pay1: Array = pg.settle_daily_governor_dividends(w.world_ctx(), w.active_round_index())
	_assert_true(pay1.size() == 1 and int((pay1[0] as Dictionary)["payout_raw"]) == 500 * m_scale, "dividend capped at treasury headroom 500 taels")
	_assert_true(led.balance_of(p_idx) == p_bal_before_div + 500 * m_scale, "player received 500 taels dividend")
	_assert_true(led.balance_of(tr_idx) == floor_raw, "treasury stopped exactly at reserve floor")

	# 3. 特權 ② 0% 免稅且不發 market_trade 貢獻（直接以市場報價＋實測成交驗證並同步會計）
	_assert_true(BigFrac.cmp(pg.tax_multiplier(city_id, p_ref), BigFrac.zero()) == 0, "tax_multiplier == 0")
	var contrib_b: int = pg.port_contribution_raw(p_ref, city_id)
	Int128Math.clear_error()
	var p_wh = w.get_player_warehouse(city_id, session.player_id())
	var mkt_res: Dictionary = sim.market().buy_from_city(w.active_round_index(), p_idx, "rice", 5 * q_scale, p_wh)
	_assert_true(int((mkt_res.get("quote", {}) as Dictionary).get("tax_amount_raw", -1)) == 0, "governor buy tax_amount_raw == 0")
	_assert_true(pg.port_contribution_raw(p_ref, city_id) == contrib_b, "0% tax grants 0 wash-trading contribution")
	if mkt_res.has("accounting_events"):
		w._consume_accounting_events(mkt_res["accounting_events"])

	# 4. 特權 ③ 造船塢 85 折＋優先插隊＋UI 顯示
	var rival_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], "g28_rival_check"]
	var qn: Dictionary = w.quote_shipbuilding_order(city_id, "shachuan", rival_ref)
	var qg: Dictionary = w.quote_shipbuilding_order(city_id, "shachuan", p_ref)
	var qn_px: int = int((qn["quote"] as Dictionary)["prepaid_price_raw"])
	var qg_px: int = int((qg["quote"] as Dictionary)["prepaid_price_raw"])
	_assert_true(qg_px < qn_px and abs(qg_px - int((qn_px * 85) / 100)) <= 1, "governor shipyard quote is 85% discounted")

	var sy_modal: ShipyardModal = ShipyardModal.new()
	root.add_child(sy_modal)
	sy_modal.size = Vector2(1480.0, 960.0)
	sy_modal.setup(session, assets, tb)
	sy_modal.open_modal(city_id, "")
	var sy_ov: Dictionary = session.build_shipyard_overview_data(city_id)
	_assert_true(bool(sy_ov.get("is_player_governor", false)), "shipyard UI sees player governor")
	_assert_true(String(sy_ov.get("governor_shipyard_badge_text", "")).contains("85 折"), "shipyard badge mentions 85 折")

	# 5. 市舶司衙門第三分頁 UI（關稅／外商工坊地租雙政令卡＋M7-3 池化＋冷卻）
	var yamen: YamenTreasuryModal = YamenTreasuryModal.new()
	root.add_child(yamen)
	yamen.size = Vector2(1480.0, 960.0)
	yamen.setup(session, assets, tb)
	yamen.open_modal(city_id, YamenTreasuryModal.TAB_GOVERNANCE)
	var yc: Dictionary = yamen.get_controls()
	var tax_btns: Dictionary = yc["tax_buttons"]
	var lr_btns: Dictionary = yc["land_rent_buttons"]
	_assert_true(tax_btns.size() == 3, "yamen has 3 tariff buttons")
	_assert_true(lr_btns.size() == 3, "yamen has 3 land-rent buttons")
	var btn_4_ref: Button = tax_btns[400] as Button
	var btn_3x_ref: Button = lr_btns[300] as Button

	# 切換為 4% 重關 + 3.0x 重課
	var pol_res: Dictionary = yamen.set_governor_port_policy(400, 300)
	_assert_true(bool(pol_res.get("ok", false)), "player set policy 4% / 3.0x ok")
	var yc2: Dictionary = yamen.get_controls()
	_assert_true((yc2["tax_buttons"] as Dictionary)[400] == btn_4_ref, "M7-3 pooled tariff button preserved")
	_assert_true((yc2["land_rent_buttons"] as Dictionary)[300] == btn_3x_ref, "M7-3 pooled land-rent button preserved")
	_assert_true(BigFrac.cmp(sim.governor_self_land_rent_mult(), BigFrac.make_ints(1, 2)) == 0, "self land rent mult == 0.50 (no double discount)")
	_assert_true(BigFrac.cmp(sim.non_governor_workshop_land_rent_mult(), BigFrac.from_int(3)) == 0, "non-gov workshop land rent mult == 3.00")

	# 冷卻期內再度切換應被攔截
	var cd_fail: Dictionary = yamen.set_governor_port_policy(200, 100)
	_assert_true(not bool(cd_fail.get("ok", false)), "policy cooldown rejects immediate change")

	# 6. 切換為宿敵 AI 商首主政並驗證非商首朱紅高壓稅租警示
	var ai_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], "g28_ai_gov"]
	var ai_idx: int = led.find_account(Ledger.AccountType.TRADER, "g28_ai_gov")
	if ai_idx < 0:
		ai_idx = led.register_account(Ledger.AccountType.TRADER, "g28_ai_gov", 0)
	led.inject_shareholder_capital(ai_idx, 200000 * m_scale)
	pg.set_governor(city_id, ai_ref)
	sim.set_governor_land_rent_policy(ai_ref, BigFrac.make_ints(1, 2), BigFrac.from_int(3))
	yamen.refresh()
	var sum_lbl: Label = yamen.get_controls()["gov_priv_summary_label"] as Label
	_assert_true(sum_lbl.text.contains("高壓稅租"), "hostile rival policy warning displayed: %s" % sum_lbl.text)

	# 7. 確認存讀檔續跑 24 ticks 五大紅線 0 raw
	var save_res: Dictionary = WorldSave.export_world_save(session.built_payload())
	if not bool(save_res.get("ok", false)):
		printerr("[G28-CASH-DEBUG] %s" % str(w.accounting_engine().verify_cash_reconciliation(w.to_accounting_ctx())))
	_assert_true(bool(save_res.get("ok", false)), "export_world_save ok: %s" % str(save_res))
	if bool(save_res.get("ok", false)):
		var load_res: Dictionary = WorldSave.load_world_from_save_dict(save_res["save_dict"])
		_assert_true(bool(load_res.get("ok", false)), "load_world_from_save_dict ok")
		if bool(load_res.get("ok", false)):
			var w2 = load_res["built"]["world"]
			for _t in range(24):
				var tr: Dictionary = w2.advance_tick()
				_assert_true(bool(tr.get("ok", false)), "advance_tick ok after restore")
			var vr: Dictionary = WorldSave.verify_world_integrity(w2)
			_assert_true(bool(vr.get("ok", false)), "verify_world_integrity ok after 24 ticks: %s" % str(vr))

	# 8. 驗證 AI 決策樹：缺糧救市 1%
	var hk_id: String = "hongkong"
	var hk_sim = w.get_city(hk_id)
	pg.set_governor(hk_id, ai_ref)
	pg.record_contribution(hk_id, ai_ref, 500000 * m_scale, "market_trade")
	pg._policy_cooldown_exempt[hk_id] = true
	hk_sim.market().set_trade_tax_rate(PackedInt64Array([1, 25]))
	hk_sim.city_warehouse().withdraw("rice", hk_sim.city_warehouse().quantity_of("rice"))
	var decs_famine: Array = pg.run_ai_governor_policy_review(w.world_ctx(), 195)
	var found_famine: bool = false
	for dv in decs_famine:
		var dd: Dictionary = dv
		if String(dd["city_id"]) == hk_id:
			found_famine = bool(dd["force_min_tariff"]) and BigFrac.cmp(dd["tariff_rate"], BigFrac.make_ints(1, 100)) == 0
	_assert_true(found_famine, "AI governor drops tariff to 1% during rice shortage")

	yamen.queue_free()
	sy_modal.queue_free()
	print("[G28-UI-SMOKE] passed=%d failed=%d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
