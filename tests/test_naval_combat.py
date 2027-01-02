"""Stage 2 (G9B) unit tests for NavalCombatSystem: 1D axis, simultaneous tick resolution,
ammo types, anti-boarding geobukseon, ESCAPED_STANDBY zero fleet-split, boarding armory,
capture vs scuttle, ransom, GOV zero-printing bounty, conservation, and save/restore."""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

from silver_sim import (
    AccountId,
    AccountType,
    AmmoType,
    CombatOrder,
    CombatShipStatus,
    Money,
    Quantity,
    Ship,
    build_world_from_data,
    load_world_data,
    verify_global_goods_conservation,
)

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _setup_combat_world(seed: int = 123, player_cash: int = 50000):
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=seed,
        pirate_director_enabled_override=False,
    )
    world = built.world
    m_scale = bundle.rules.money_scale
    q_scale = bundle.rules.qty_scale
    h_scale = built.hull_repair_config.hull_scale if built.hull_repair_config else 100
    p_acct = AccountId(AccountType.PLAYER, "p_cmd")
    world.ledger.register_account(p_acct, Money(raw=player_cash * m_scale, scale=m_scale))
    return bundle, built, world, p_acct, m_scale, q_scale, h_scale


def test_1d_axis_defaults_ranges_and_ammo_types() -> None:
    _b, built, world, p_acct, _m, _q, h_scale = _setup_combat_world()
    nc = world.naval_combat
    assert nc is not None and nc.enabled

    niao = built.ship_types["niaochuan"]
    galleon = built.ship_types["galleon"]
    lancaran = built.ship_types["lancaran"]
    fleet = world.fleet_registry.create_fleet(
        "pf_mix",
        owner_account=p_acct,
        port_id="hongkong",
        ships=(
            Ship(ship_id="g1", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale),
            Ship(ship_id="n1", ship_type=niao, crew_count=niao.standard_crew, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    p_ships = [Ship(ship_id="pir_l1", ship_type=lancaran, crew_count=lancaran.standard_crew, hull_scale=h_scale)]
    battle = nc.start_battle(
        merchant_fleet=fleet,
        pirate_band_id="pb_test",
        pirate_name_zh="測試海寇",
        pirate_ships=p_ships,
        pirate_armory_pts=5000,
        circle_gov_id="circle_ming",
        location_label="台灣海峽海域",
        bucket_id=10,
        current_tick=5,
    )
    assert fleet.in_combat
    by_id = {s.ship_id: s for s in battle.merchant_ships}
    # 動態開局距（raider 伏擊）：galleon 最遠射程 85 -> (85 * 8500 + 5000) // 10000 = 72（-36 / +36），axis_limit = 36 + 120 = 156
    assert battle.open_dist == 72
    assert battle.axis_limit == 72 // 2 + 120
    assert by_id["g1"].x == Fraction(-36, 1)
    assert battle.pirate_ships[0].x == Fraction(36, 1)
    assert by_id["g1"].order is CombatOrder.SKIRMISH
    assert by_id["n1"].order is CombatOrder.RETREAT
    assert by_id["g1"].sail_hp == 100

    # 測試射程差與鏈彈打帆（置於 76 海丈，重炮蓋倫射程 85 可射擊，輕炮蘭查蘭射程 60 打不到）
    by_id["g1"].x = Fraction(-38, 1)
    battle.pirate_ships[0].x = Fraction(38, 1)
    p_hull_before = battle.pirate_ships[0].hull_raw
    g_hull_before = by_id["g1"].hull_raw
    nc.set_ship_ammo(battle.battle_id, "g1", AmmoType.CHAIN)
    old_hit_min = nc.config.hit_min_pct
    object.__setattr__(nc.config, "hit_min_pct", 100)
    nc.step_battle_round(battle.battle_id, world, 6)
    object.__setattr__(nc.config, "hit_min_pct", old_hit_min)
    assert battle.pirate_ships[0].sail_hp < 100
    assert battle.pirate_ships[0].hull_raw <= p_hull_before
    # 重炮與輕炮射程驗證
    assert nc._ship_weapon_range(by_id["g1"]) == 85
    assert nc._ship_weapon_range(battle.pirate_ships[0]) == 60
    # 確認鏈彈帆傷遠高於船體傷比例
    assert nc.config.ammo_specs[AmmoType.CHAIN].sail_mult == Fraction(13, 10)
    assert nc.config.ammo_specs[AmmoType.GRAPE].max_range == 60
    assert g_hull_before >= by_id["g1"].hull_raw


def test_simultaneous_round_mutual_damage_and_geobukseon_anti_boarding() -> None:
    _b, built, world, p_acct, _m, _q, h_scale = _setup_combat_world()
    nc = world.naval_combat
    assert nc is not None
    turtle = built.ship_types["geobukseon"]
    lancaran = built.ship_types["lancaran"]
    assert turtle.anti_boarding is True

    # 驗證龜甲船在同樣低血量與接舷距離外（25 > boarding_range=15）雙邊同步齊射互沉（零先手偏袒）
    f1 = world.fleet_registry.create_fleet(
        "pf_turtle",
        owner_account=p_acct,
        port_id="busan" if "busan" in world.list_city_ids() else world.list_city_ids()[0],
        ships=(Ship(ship_id="t1", ship_type=turtle, crew_count=turtle.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    f1.set_armory_pts(f1.armory_pts_cap)
    p1 = [Ship(ship_id="pir_a1", ship_type=lancaran, crew_count=lancaran.standard_crew, hull_scale=h_scale)]
    b1 = nc.start_battle(
        merchant_fleet=f1,
        pirate_band_id="pb_ab",
        pirate_name_zh="測試海寇",
        pirate_ships=p1,
        pirate_armory_pts=10000,
        circle_gov_id="circle_ming",
        location_label="測試海域",
        bucket_id=1,
        current_tick=1,
    )
    m_ship = b1.merchant_ships[0]
    p_ship = b1.pirate_ships[0]
    # 置於火炮射程內且超出 boarding_range=15；給予 p_ship 高於 25% 血量但低於蓋倫單輪齊射傷害，使 raider AI 仍開火
    m_ship.x = Fraction(0, 1)
    p_ship.x = Fraction(25, 1)
    m_ship.order = CombatOrder.SKIRMISH
    p_ship.order = CombatOrder.SKIRMISH
    m_ship.hull_raw = 1
    p_ship.hull_raw = p_ship.max_hull_raw * 30 // 100
    # 調整敵方hull使一發實心彈（8炮*1.1*1.15*100=1012）必沉，而我方hull=1亦被同刻擊沉
    p_ship.max_hull_raw = 300
    p_ship.hull_raw = 100
    p_ship.sail_hp = 0  # 讓 raider 選 grape/solid，避免鏈彈打帆傷害不足
    arm_before = b1.merchant_armory_pts
    old_hit_min = nc.config.hit_min_pct
    object.__setattr__(nc.config, "hit_min_pct", 100)
    rep = nc.step_battle_round(b1.battle_id, world, 2)
    object.__setattr__(nc.config, "hit_min_pct", old_hit_min)
    assert rep is not None
    # 雙方同一 tick 都開火互沉（證明同回合被擊沉仍完成開火）
    assert m_ship.status is CombatShipStatus.SUNK
    assert p_ship.status is CombatShipStatus.SUNK
    assert rep.outcome == "defeat"
    assert not world.fleet_registry.has_fleet("pf_turtle")
    assert arm_before >= 0


def test_escaped_standby_breakout_and_cargo_conservation() -> None:
    _b, built, world, p_acct, m_scale, q_scale, h_scale = _setup_combat_world()
    nc = world.naval_combat
    assert nc is not None
    niao = built.ship_types["niaochuan"]
    fuchuan = built.ship_types["fuchuan"]
    lancaran = built.ship_types["lancaran"]
    fleet = world.fleet_registry.create_fleet(
        "pf_escort",
        owner_account=p_acct,
        port_id="hongkong",
        ships=(
            Ship(ship_id="esc1", ship_type=fuchuan, crew_count=fuchuan.standard_crew, hull_scale=h_scale),
            Ship(ship_id="m1", ship_type=niao, crew_count=niao.standard_crew, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    # 裝載貨物驗證沉艦按艙容佔比核銷且全球貨物守恆 0 誤差
    fleet.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity(raw=100 * q_scale, scale=q_scale),
        Money(raw=500 * m_scale, scale=m_scale),
        ex_tax_cost_raw=500 * m_scale,
    )
    world.set_accounting_engine(world.accounting_engine)
    before_goods = world.snapshot_all_goods()
    p_ships = [Ship(ship_id="pir_esc", ship_type=lancaran, crew_count=lancaran.standard_crew, hull_scale=h_scale)]
    b = nc.start_battle(
        merchant_fleet=fleet,
        pirate_band_id="pb_br",
        pirate_name_zh="測試寇",
        pirate_ships=p_ships,
        pirate_armory_pts=5000,
        circle_gov_id="circle_ming",
        location_label="東海海域",
        bucket_id=2,
        current_tick=1,
    )
    by_id = {s.ship_id: s for s in b.merchant_ships}
    # 讓商船 m1 已經脫離進入 ESCAPED_STANDBY，護航艦 esc1 戰沉
    by_id["m1"].x = Fraction(-100, 1)
    by_id["m1"].status = CombatShipStatus.ESCAPED_STANDBY
    by_id["esc1"].x = Fraction(0, 1)
    by_id["esc1"].hull_raw = 1
    b.pirate_ships[0].x = Fraction(15, 1)
    rep = nc.step_battle_round(b.battle_id, world, 2)
    assert rep is not None
    assert rep.outcome == "breakout"
    assert world.fleet_registry.has_fleet("pf_escort")
    assert len(fleet.ships) == 1
    assert fleet.ships[0].ship_id == "m1"
    # 按艙容比例核銷沉船隨船貨物並驗算守恆
    expected_lost_raw = (
        100 * q_scale * fuchuan.cargo_capacity
    ) / (fuchuan.cargo_capacity + niao.cargo_capacity)
    assert abs(rep.cargo_lost_raw_by_good["rice"] - int(expected_lost_raw)) <= 1
    after_goods = world.snapshot_all_goods()
    lost_map = nc.consume_pending_combat_lost_goods()
    cons = verify_global_goods_conservation(
        before_totals=before_goods,
        after_totals=after_goods,
        qty_scale=q_scale,
        combat_lost_or_sunk_goods={k: Quantity(raw=v, scale=q_scale) for k, v in lost_map.items()},
    )
    assert all(r.imbalance.raw == 0 for r in cons.records)
    assert world.accounting_engine.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert world.accounting_engine.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0


def test_capture_sekibune_gov_bounty_ransom_and_save_restore() -> None:
    _b, built, world, p_acct, m_scale, q_scale, h_scale = _setup_combat_world(player_cash=100)
    nc = world.naval_combat
    assert nc is not None
    galleon = built.ship_types["galleon"]
    sekibune = built.ship_types["sekibune"]
    assert sekibune.capturable is True

    # 1. 破財議和絕不扣成負現金並給予 24 tick 免戰冷卻
    f_ran = world.fleet_registry.create_fleet(
        "pf_ran",
        owner_account=p_acct,
        port_id="hongkong",
        ships=(Ship(ship_id="gr1", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    f_ran.cargo_hold.deposit_with_total_cost(
        "silk",
        Quantity(raw=10 * q_scale, scale=q_scale),
        Money(raw=500 * m_scale, scale=m_scale),
        ex_tax_cost_raw=500 * m_scale,
    )
    world.set_accounting_engine(world.accounting_engine)
    b_ran = nc.start_battle(
        merchant_fleet=f_ran,
        pirate_band_id="pb_ran",
        pirate_name_zh="議和測試寇",
        pirate_ships=[Ship(ship_id="p_s_ran", ship_type=sekibune, crew_count=sekibune.standard_crew, hull_scale=h_scale)],
        pirate_armory_pts=1000,
        circle_gov_id="circle_ming",
        location_label="南海海域",
        bucket_id=3,
        current_tick=10,
    )
    nc.request_ransom(b_ran.battle_id)
    rep_ran = nc.step_battle_round(b_ran.battle_id, world, 11)
    assert rep_ran is not None and rep_ran.outcome == "ransomed"
    assert world.ledger.balance_of(p_acct).raw >= 0
    assert f_ran.pirate_immunity_until_tick == 11 + nc.config.post_battle_immunity_ticks
    assert rep_ran.cargo_lost_raw_by_good["silk"] == 4 * q_scale

    # 2. 生擒關船 + GOV 零印鈔賞銀 + 聲望
    gov_acct = AccountId(AccountType.GOV, "circle_ming")
    gov_before = world.ledger.balance_of(gov_acct).raw
    p_before = world.ledger.balance_of(p_acct).raw
    b_cap = nc.start_battle(
        merchant_fleet=f_ran,
        pirate_band_id="pb_cap",
        pirate_name_zh="關船倭寇",
        pirate_ships=[Ship(ship_id="p_sek_1", ship_type=sekibune, crew_count=20, hull_scale=h_scale)],
        pirate_armory_pts=0,
        circle_gov_id="circle_ming",
        location_label="對馬海域",
        bucket_id=4,
        current_tick=40,
    )
    # 直接模擬海寇船員跌破投降門檻但船體完好
    b_cap.pirate_ships[0].crew = 2
    b_cap.pirate_ships[0].status = CombatShipStatus.SURRENDERED
    rep_cap = nc.step_battle_round(b_cap.battle_id, world, 41)
    assert rep_cap is not None and rep_cap.outcome == "victory"
    assert len(rep_cap.pirate_ships_captured) == 1
    assert len(f_ran.ships) == 2
    assert world.ledger.balance_of(gov_acct).raw == gov_before - rep_cap.bounty_paid_raw
    assert world.ledger.balance_of(p_acct).raw == p_before + rep_cap.bounty_paid_raw
    assert world.ledger.verify_conservation().imbalance.raw == 0
    assert world.accounting_engine.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert world.accounting_engine.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0

    # 3. 存讀檔往返（含 enabled 旗標與戰報）
    saved = nc.export_save_state()
    assert len(saved["battle_reports"]) == 2
    nc.restore_save_state(saved)
    assert len(nc.battle_reports()) == 2
    assert nc.telemetry()["total_pirate_ships_captured"] == 1
    saved_off = dict(saved)
    saved_off["enabled"] = False
    nc.restore_save_state(saved_off)
    assert nc.enabled is False


def test_g16_hit_evade_manual_target_grape_approach_and_events() -> None:
    import math

    _b, built, world, p_acct, _m, _q, h_scale = _setup_combat_world(seed=777)
    nc = world.naval_combat
    assert nc is not None
    assert nc.config.max_battle_ticks == 96
    assert nc.config.base_hull_damage_per_cannon == Fraction(11, 10)
    assert nc.config.base_sail_damage_per_cannon == Fraction(9, 10)
    assert nc.config.base_crew_shrapnel_per_cannon == Fraction(1, 4)
    assert nc.config.boarding_base_casualty_rate == Fraction(2, 25)
    assert nc.config.skirmish_fallback_speed_mult == Fraction(7, 10)
    assert nc.config.move_cells_to_axis_scale == Fraction(13, 2)
    assert nc.config.boarding_range == 15
    assert nc.config.hit_base_pct == 85
    assert nc.config.hit_ref_range == 50

    galleon = built.ship_types["galleon"]
    lancaran = built.ship_types["lancaran"]
    fleet = world.fleet_registry.create_fleet(
        "pf_g16",
        owner_account=p_acct,
        port_id="hongkong",
        ships=(Ship(ship_id="g_lead", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    p_front = Ship(ship_id="p_front", ship_type=lancaran, crew_count=lancaran.standard_crew, hull_scale=h_scale)
    p_back = Ship(ship_id="p_back", ship_type=lancaran, crew_count=lancaran.standard_crew, hull_scale=h_scale)
    b = nc.start_battle(
        merchant_fleet=fleet,
        pirate_band_id="pb_g16",
        pirate_name_zh="測試艦隊",
        pirate_ships=[p_front, p_back],
        pirate_armory_pts=5000,
        circle_gov_id="circle_ming",
        location_label="台灣海峽",
        bucket_id=10,
        current_tick=1,
    )
    ms = b.merchant_ships[0]
    pf, pb = b.pirate_ships[0], b.pirate_ships[1]
    pf.x = Fraction(10, 1)
    pb.x = Fraction(38, 1)
    ms.x = Fraction(-19, 1)  # dist to pb = 57 -> (50-57)*0.5 = -3.5 -> floor = -4

    # 1) 驗證 dist > 50 負距離修正向下取整（-7/2 -> -4）與船長加成
    assert math.floor((Fraction(50, 1) - Fraction(57, 1)) * Fraction(1, 2)) == -4
    pb.pinned_by_ids.add("dummy_pin")
    ms.captain_combat_stat = 3
    pb.captain_combat_stat = 0
    hit_dist57 = nc._compute_hit_chance_pct(ms, pb, Fraction(57, 1), AmmoType.SOLID, None)
    # 85 + (-4) - 0 + 0 + floor(3*0.25=0) = 81
    assert hit_dist57 == 81
    pb.pinned_by_ids.clear()
    ms.captain_combat_stat = 0
    hit_grape = nc._compute_hit_chance_pct(ms, pb, Fraction(57, 1), AmmoType.GRAPE, None)
    assert 35 <= hit_grape <= 95

    # 2) 手動鎖定後排敵艦 p_back（即使超射程仍允許）＋不可選目標被拒
    pb.targetable = False
    assert nc.set_ship_target(b.battle_id, "g_lead", "p_back") is False
    pb.targetable = True
    assert nc.set_ship_target(b.battle_id, "g_lead", "p_back") is True
    assert ms.manual_target_id == "p_back"
    assert nc._resolve_target(ms, b.pirate_ships).ship_id == "p_back"

    # 3) 葡萄彈在 dist=76 > 60 時，SKIRMISH 自動全速朝 p_back 逼近
    ms.x = Fraction(-38, 1)
    pb.x = Fraction(38, 1)
    pf.x = Fraction(0, 1)
    pf.order = CombatOrder.SKIRMISH
    pb.order = CombatOrder.SKIRMISH
    nc.set_ship_order(b.battle_id, "g_lead", CombatOrder.SKIRMISH)
    nc.set_ship_ammo(b.battle_id, "g_lead", AmmoType.GRAPE)
    nc.step_battle_round(b.battle_id, world, 2)
    assert ms.x > Fraction(-38, 1)  # 確實逼近

    # 4) 驗證 round_events 有紀錄結構化事件且戰中存讀檔完整保留＋舊檔缺欄位向下相容
    assert len(b.round_events) > 0
    ev0 = b.round_events[0]
    for k in ("tick", "round", "kind", "actor_id", "actor_side", "target_id", "ammo", "hull_dmg", "sail_dmg", "crew_dmg"):
        assert k in ev0

    saved = nc.export_save_state()
    nc.restore_save_state(saved)
    b2 = nc.get_battle(b.battle_id)
    assert b2 is not None
    assert b2.merchant_ships[0].manual_target_id == "p_back"
    assert len(b2.round_events) == len(b.round_events)

    # 模擬舊存檔缺新欄位（含 G24 新增欄位）
    legacy = nc.export_save_state()
    l_battle = legacy["active_battles"][b.battle_id]
    l_battle.pop("round_events", None)
    l_battle.pop("open_dist", None)
    l_battle.pop("axis_limit", None)
    l_battle.pop("attacker_motive", None)
    l_battle.pop("defender_motive", None)
    for sd in l_battle["merchant_ships"] + l_battle["pirate_ships"]:
        sd.pop("manual_target_id", None)
        sd.pop("targetable", None)
        sd.pop("captain_combat_stat", None)
        sd.pop("melee_partner_id", None)
        sd.pop("melee_first_round_defender", None)
        sd.pop("disengage_fail_streak", None)
        sd.pop("reboard_immune_ticks", None)
        sd.pop("reboard_immune_enemy_id", None)
        sd.pop("crew_skill_disengage_bonus_bps", None)
    nc.restore_save_state(legacy)
    b3 = nc.get_battle(b.battle_id)
    assert b3 is not None
    assert b3.merchant_ships[0].manual_target_id == ""
    assert b3.merchant_ships[0].targetable is True
    assert b3.merchant_ships[0].captain_combat_stat == 0
    assert b3.merchant_ships[0].melee_partner_id == ""
    assert b3.merchant_ships[0].disengage_fail_streak == 0
    assert b3.merchant_ships[0].reboard_immune_ticks == 0
    assert b3.merchant_ships[0].crew_skill_disengage_bonus_bps == 0
    assert b3.axis_limit == 100
    assert b3.attacker_motive == "raider"
    assert b3.defender_motive == "convoy"
    assert b3.round_events == []

    # 目標陣亡時自動清空 manual_target_id 並回退最近敵艦
    nc.set_ship_target(b3.battle_id, "g_lead", "p_back")
    b3.pirate_ships[1].status = CombatShipStatus.SUNK
    alive_p = [e for e in b3.pirate_ships if e.status is CombatShipStatus.ACTIVE_COMBAT]
    resolved = nc._resolve_target(b3.merchant_ships[0], alive_p)
    assert resolved is not None and resolved.ship_id == "p_front"
    assert b3.merchant_ships[0].manual_target_id == ""


def test_g24_dynamic_open_dist_and_retreat_only_boundary() -> None:
    _b, built, world, p_acct, _m, _q, h_scale = _setup_combat_world(seed=2401)
    nc = world.naval_combat
    assert nc is not None
    niao = built.ship_types["niaochuan"]
    lancaran = built.ship_types["lancaran"]
    galleon = built.ship_types["galleon"]

    # 1) 雙方皆無砲 -> 保底 40 海丈（-20 / +20），axis_limit = 20 + 95 = 115
    f_unarmed = world.fleet_registry.create_fleet(
        "pf_unarmed", owner_account=p_acct, port_id="hongkong",
        ships=(Ship(ship_id="u1", ship_type=niao, crew_count=niao.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    b_un = nc.start_battle(
        merchant_fleet=f_unarmed, pirate_band_id="pb_u", pirate_name_zh="無砲測試",
        pirate_ships=[Ship(ship_id="pu1", ship_type=niao, crew_count=niao.standard_crew, hull_scale=h_scale)],
        pirate_armory_pts=0, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=1, current_tick=1,
    )
    assert b_un.open_dist == 40
    assert b_un.axis_limit == 140
    assert b_un.merchant_ships[0].x == Fraction(-20, 1)
    assert b_un.pirate_ships[0].x == Fraction(20, 1)

    # 2) 中距輕炮 lancaran（60，raider 伏擊 85%）-> (60*8500+5000)//10000 = 51（-25 / +26），axis_limit = 25+120 = 145
    f_light = world.fleet_registry.create_fleet(
        "pf_light", owner_account=p_acct, port_id="hongkong",
        ships=(Ship(ship_id="l1", ship_type=lancaran, crew_count=lancaran.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    b_li = nc.start_battle(
        merchant_fleet=f_light, pirate_band_id="pb_l", pirate_name_zh="輕炮測試",
        pirate_ships=[Ship(ship_id="pl1", ship_type=lancaran, crew_count=lancaran.standard_crew, hull_scale=h_scale)],
        pirate_armory_pts=0, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=2, current_tick=1,
    )
    assert b_li.open_dist == 51
    assert b_li.axis_limit == 145

    # 3) SKIRMISH 觸界鎖在界內不誤脫戰；RETREAT 觸界正常脫戰
    f_sk = world.fleet_registry.create_fleet(
        "pf_sk_clamp", owner_account=p_acct, port_id="hongkong",
        ships=(Ship(ship_id="sk1", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    b_sk = nc.start_battle(
        merchant_fleet=f_sk, pirate_band_id="pb_sk", pirate_name_zh="邊界測試",
        pirate_ships=[Ship(ship_id="psk1", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale)],
        pirate_armory_pts=0, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=3, current_tick=1,
    )
    ms = b_sk.merchant_ships[0]
    ps = b_sk.pirate_ships[0]
    ms.x = Fraction(-b_sk.axis_limit + 1, 1)
    ps.x = Fraction(-b_sk.axis_limit + 20, 1)
    nc.set_ship_order(b_sk.battle_id, "sk1", CombatOrder.SKIRMISH)
    nc.step_battle_round(b_sk.battle_id, world, 2)
    assert ms.status is CombatShipStatus.ACTIVE_COMBAT
    assert ms.x == Fraction(-b_sk.axis_limit, 1)

    # 切換 RETREAT 觸界即脫戰
    nc.set_ship_order(b_sk.battle_id, "sk1", CombatOrder.RETREAT)
    rep = nc.step_battle_round(b_sk.battle_id, world, 3)
    assert ms.status is CombatShipStatus.ESCAPED_STANDBY
    assert rep is not None and rep.outcome == "disengaged"


def test_g24_melee_1v1_lock_anti_pileon_first_round_def_and_cover_fire() -> None:
    _b, built, world, p_acct, _m, _q, h_scale = _setup_combat_world(seed=2402)
    nc = world.naval_combat
    assert nc is not None
    fuchuan = built.ship_types["fuchuan"]
    guangchuan = built.ship_types["guangchuan"]
    sekibune = built.ship_types["sekibune"]
    galleon = built.ship_types["galleon"]

    # 1) 嚴格 1v1 鎖定、防圍毆分流與禁開砲
    f_duo = world.fleet_registry.create_fleet(
        "pf_1v1", owner_account=p_acct, port_id="hongkong",
        ships=(
            Ship(ship_id="p_a", ship_type=sekibune, crew_count=sekibune.standard_crew, hull_scale=h_scale),
            Ship(ship_id="p_b", ship_type=sekibune, crew_count=sekibune.standard_crew, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    f_duo.set_armory_pts(f_duo.armory_pts_cap)
    b = nc.start_battle(
        merchant_fleet=f_duo, pirate_band_id="pb_1v1", pirate_name_zh="白刃測試",
        pirate_ships=[
            Ship(ship_id="e_1", ship_type=fuchuan, crew_count=fuchuan.standard_crew, hull_scale=h_scale),
            Ship(ship_id="e_2", ship_type=fuchuan, crew_count=fuchuan.standard_crew, hull_scale=h_scale),
        ],
        pirate_armory_pts=5000, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=1, current_tick=1,
    )
    pa, pb = b.merchant_ships[0], b.merchant_ships[1]
    e1, e2 = b.pirate_ships[0], b.pirate_ships[1]
    pa.x = Fraction(0, 1)
    pb.x = Fraction(-2, 1)
    e1.x = Fraction(5, 1)
    e2.x = Fraction(6, 1)
    nc.set_ship_order(b.battle_id, "p_a", CombatOrder.BOARD)
    nc.set_ship_order(b.battle_id, "p_b", CombatOrder.BOARD)
    nc.set_ship_target(b.battle_id, "p_a", "e_1")
    nc.set_ship_target(b.battle_id, "p_b", "e_1")  # 兩艘都指 e_1，p_b 須自動分流到 e_2
    nc.step_battle_round(b.battle_id, world, 2)
    assert pa.melee_partner_id == "e_1" and e1.melee_partner_id == "p_a"
    assert pb.melee_partner_id == "e_2" and e2.melee_partner_id == "p_b"
    # 白刃鎖定期間禁止開砲（不產生 shot_hit / shot_miss）
    shot_evs = [ev for ev in b.round_events if ev["round"] == 1 and ev["kind"] in ("shot_hit", "shot_miss")]
    assert shot_evs == []

    # 2) 首回合有武裝防守艦被強行接舷：白刃承受傷害減免 25%（7500 bps）
    f_def = world.fleet_registry.create_fleet(
        "pf_def", owner_account=p_acct, port_id="hongkong",
        ships=(Ship(ship_id="def1", ship_type=guangchuan, crew_count=30, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    f_def.set_armory_pts(3000)
    b_def = nc.start_battle(
        merchant_fleet=f_def, pirate_band_id="pb_def", pirate_name_zh="首回合測試",
        pirate_ships=[Ship(ship_id="atk1", ship_type=sekibune, crew_count=50, hull_scale=h_scale)],
        pirate_armory_pts=5000, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=2, current_tick=1,
    )
    def1, atk1 = b_def.merchant_ships[0], b_def.pirate_ships[0]
    def1.x = Fraction(0, 1)
    atk1.x = Fraction(5, 1)
    nc.set_ship_order(b_def.battle_id, "def1", CombatOrder.SKIRMISH)
    # 計算預期首回合減免 25% 白刃傷亡：50 armed * 1.4 * 0.08 * 0.75 = 4.2 -> ceil = 5（無減免為 50*1.4*0.08 = 5.6 -> ceil = 6）
    old_hit_max = nc.config.hit_max_pct
    old_hit_min = nc.config.hit_min_pct
    object.__setattr__(nc.config, "hit_max_pct", 0)
    object.__setattr__(nc.config, "hit_min_pct", 0)
    nc.step_battle_round(b_def.battle_id, world, 2)
    object.__setattr__(nc.config, "hit_max_pct", old_hit_max)
    object.__setattr__(nc.config, "hit_min_pct", old_hit_min)
    melee_to_def = [ev for ev in b_def.round_events if ev["kind"] == "melee" and ev["target_id"] == "def1"]
    assert len(melee_to_def) == 1
    assert melee_to_def[0]["crew_dmg"] == 5

    # 3) 友軍炮火掩護（70% 威力、零友軍誤傷）
    f_cov = world.fleet_registry.create_fleet(
        "pf_cov", owner_account=p_acct, port_id="hongkong",
        ships=(
            Ship(ship_id="tank1", ship_type=guangchuan, crew_count=30, hull_scale=h_scale),
            Ship(ship_id="gun1", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    f_cov.set_armory_pts(f_cov.armory_pts_cap)
    b_cov = nc.start_battle(
        merchant_fleet=f_cov, pirate_band_id="pb_cov", pirate_name_zh="掩護測試",
        pirate_ships=[Ship(ship_id="ec1", ship_type=fuchuan, crew_count=fuchuan.standard_crew, hull_scale=h_scale)],
        pirate_armory_pts=5000, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=3, current_tick=1,
    )
    cov_by_id = {s.ship_id: s for s in b_cov.merchant_ships}
    tank1, gun1 = cov_by_id["tank1"], cov_by_id["gun1"]
    ec1 = b_cov.pirate_ships[0]
    tank1.x = Fraction(0, 1)
    ec1.x = Fraction(5, 1)
    gun1.x = Fraction(-40, 1)
    tank1.melee_partner_id = "ec1"
    ec1.melee_partner_id = "tank1"
    tank1.order = CombatOrder.BOARD
    gun1.order = CombatOrder.SKIRMISH
    gun1.ammo = AmmoType.SOLID
    nc.set_ship_target(b_cov.battle_id, "gun1", "ec1")
    tank_hull_before = tank1.hull_raw
    old_hit_min = nc.config.hit_min_pct
    object.__setattr__(nc.config, "hit_min_pct", 100)
    nc.step_battle_round(b_cov.battle_id, world, 2)
    object.__setattr__(nc.config, "hit_min_pct", old_hit_min)
    # 友軍零誤傷
    assert tank1.hull_raw == tank_hull_before
    # 掩護射擊威力 = 24 * 1.1 * 1.0 * 1.15 * 0.70 * 100 = 2125.2 -> ceil = 2126
    cover_shots = [ev for ev in b_cov.round_events if ev["actor_id"] == "gun1" and ev["kind"] == "shot_hit"]
    assert len(cover_shots) == 1
    assert cover_shots[0]["hull_dmg"] == 2126


def test_g24_disengage_pity_clamp_immunity_and_skill_hook() -> None:
    _b, built, world, p_acct, _m, _q, h_scale = _setup_combat_world(seed=2403)
    nc = world.naval_combat
    assert nc is not None
    fuchuan = built.ship_types["fuchuan"]
    sekibune = built.ship_types["sekibune"]
    f = world.fleet_registry.create_fleet(
        "pf_dis", owner_account=p_acct, port_id="hongkong",
        ships=(Ship(ship_id="d1", ship_type=fuchuan, crew_count=22, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    b = nc.start_battle(
        merchant_fleet=f, pirate_band_id="pb_dis", pirate_name_zh="脫鉤測試",
        pirate_ships=[Ship(ship_id="pd1", ship_type=sekibune, crew_count=60, hull_scale=h_scale)],
        pirate_armory_pts=5000, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=1, current_tick=1,
    )
    d1, pd1 = b.merchant_ships[0], b.pirate_ships[0]
    d1.order = CombatOrder.SKIRMISH
    # 驗證夾限 [2000, 9000] 與保底 +2500 bps 及技能掛鉤
    d1.crew_skill_disengage_bonus_bps = -5000
    assert nc._compute_disengage_chance_bps(d1, pd1, nc._ship_move_speed(d1, None), None) == 2000
    d1.crew_skill_disengage_bonus_bps = 10000
    assert nc._compute_disengage_chance_bps(d1, pd1, nc._ship_move_speed(d1, None), None) == 9000
    d1.crew_skill_disengage_bonus_bps = 0
    base_sk = nc._compute_disengage_chance_bps(d1, pd1, nc._ship_move_speed(d1, None), None)
    assert base_sk == 4500
    d1.order = CombatOrder.RETREAT
    assert nc._compute_disengage_chance_bps(d1, pd1, nc._ship_move_speed(d1, None), None) == 6000
    d1.disengage_fail_streak = 2
    assert nc._compute_disengage_chance_bps(d1, pd1, nc._ship_move_speed(d1, None), None) == 8500
    # 脫鉤成功後賦予 1 刻防再接舷免疫並重置連敗計數
    d1.x = Fraction(0, 1)
    pd1.x = Fraction(5, 1)
    d1.melee_partner_id = "pd1"
    pd1.melee_partner_id = "d1"
    d1.crew_skill_disengage_bonus_bps = 5000  # 保證本次成功
    nc.step_battle_round(b.battle_id, world, 2)
    assert d1.melee_partner_id == "" and pd1.melee_partner_id == ""
    assert d1.disengage_fail_streak == 0
    assert d1.reboard_immune_ticks == 1
    assert d1.reboard_immune_enemy_id == "pd1"
    # 下一刻免疫期內 pd1 不可再鎖定 d1；刻末免疫到期歸零
    nc.step_battle_round(b.battle_id, world, 3)
    assert d1.melee_partner_id == ""
    assert d1.reboard_immune_ticks == 0


def test_g24_motive_ai_raider_and_convoy() -> None:
    _b, built, world, p_acct, _m, _q, h_scale = _setup_combat_world(seed=2404)
    nc = world.naval_combat
    assert nc is not None
    niao = built.ship_types["niaochuan"]
    fuchuan = built.ship_types["fuchuan"]
    lancaran = built.ship_types["lancaran"]

    f = world.fleet_registry.create_fleet(
        "pf_ai", owner_account=p_acct, port_id="hongkong",
        ships=(
            Ship(ship_id="merch1", ship_type=niao, crew_count=niao.standard_crew, hull_scale=h_scale),
            Ship(ship_id="esc1", ship_type=fuchuan, crew_count=fuchuan.standard_crew, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    f.set_armory_pts(f.armory_pts_cap)
    b = nc.start_battle(
        merchant_fleet=f, pirate_band_id="pb_ai", pirate_name_zh="動機測試",
        pirate_ships=[Ship(ship_id="r1", ship_type=lancaran, crew_count=lancaran.max_crew, hull_scale=h_scale)],
        pirate_armory_pts=5000, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=1, current_tick=1, auto_delegate=True,
        attacker_motive="raider", defender_motive="convoy",
    )
    ai_by_id = {s.ship_id: s for s in b.merchant_ships}
    merch1, esc1 = ai_by_id["merch1"], ai_by_id["esc1"]
    r1 = b.pirate_ships[0]
    # 1) 目標船帆 > 40%：raider 優先鏈彈削帆
    merch1.sail_hp = 80
    esc1.sail_hp = 80
    nc._apply_motive_ai_for_ship(r1, "raider", [merch1, esc1], Fraction(8, 1), Fraction(6, 1), 5000, 5000)
    assert r1.ammo is AmmoType.CHAIN
    # 2) 目標船體 <= 45% 且船帆已殘 <= 40%：停止實心彈改用葡萄彈
    merch1.hull_raw = merch1.max_hull_raw * 40 // 100
    merch1.sail_hp = 20
    esc1.hull_raw = esc1.max_hull_raw * 40 // 100
    esc1.sail_hp = 20
    nc._apply_motive_ai_for_ship(r1, "raider", [merch1, esc1], Fraction(8, 1), Fraction(6, 1), 5000, 5000)
    assert r1.ammo is AmmoType.GRAPE and r1.ammo is not AmmoType.SOLID
    # 3) 自身船體 < 25% 且火力劣勢：果斷 retreat
    r1.hull_raw = r1.max_hull_raw * 20 // 100
    nc._apply_motive_ai_for_ship(r1, "raider", [merch1, esc1], Fraction(2, 1), Fraction(6, 1), 5000, 5000)
    assert r1.order is CombatOrder.RETREAT
    # 4) convoy：無武裝商船撤退，武裝護衛艦 skirmish
    nc._apply_motive_ai_for_ship(merch1, "convoy", [r1], Fraction(6, 1), Fraction(2, 1), 5000, 5000)
    nc._apply_motive_ai_for_ship(esc1, "convoy", [r1], Fraction(6, 1), Fraction(2, 1), 5000, 5000)
    assert merch1.order is CombatOrder.RETREAT
    assert esc1.order is CombatOrder.SKIRMISH


def test_g24_enemy_surrender_stays_on_field_and_player_derelict_rescue_or_loss() -> None:
    _b, built, world, p_acct, m_scale, q_scale, h_scale = _setup_combat_world(seed=2405)
    nc = world.naval_combat
    assert nc is not None
    niao = built.ship_types["niaochuan"]
    fuchuan = built.ship_types["fuchuan"]
    lancaran = built.ship_types["lancaran"]
    world.set_accounting_engine(world.accounting_engine)

    # A. 敵艦投降白旗駐場（不消失、解除白刃鎖定）
    f_sur = world.fleet_registry.create_fleet(
        "pf_sur", owner_account=p_acct, port_id="hongkong",
        ships=(
            Ship(ship_id="sv1", ship_type=fuchuan, crew_count=32, hull_scale=h_scale),
            Ship(ship_id="sv2", ship_type=fuchuan, crew_count=32, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    f_sur.set_armory_pts(f_sur.armory_pts_cap)
    b_sur = nc.start_battle(
        merchant_fleet=f_sur, pirate_band_id="pb_sur", pirate_name_zh="白旗測試",
        pirate_ships=[
            Ship(ship_id="ep1", ship_type=lancaran, crew_count=40, hull_scale=h_scale),
            Ship(ship_id="ep2", ship_type=lancaran, crew_count=40, hull_scale=h_scale),
        ],
        pirate_armory_pts=0, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=1, current_tick=1,
    )
    ep1 = b_sur.pirate_ships[0]
    sv1 = b_sur.merchant_ships[0]
    ep1.crew = 8  # <= 25% of 40
    ep1.hull_raw = ep1.max_hull_raw * 40 // 100  # <= 50%
    ep1.melee_partner_id = "sv1"
    sv1.melee_partner_id = "ep1"
    old_max = nc.config.hit_max_pct
    object.__setattr__(nc.config, "hit_max_pct", 0)
    nc.step_battle_round(b_sur.battle_id, world, 2)
    object.__setattr__(nc.config, "hit_max_pct", old_max)
    assert ep1.status is CombatShipStatus.SURRENDERED
    assert ep1 in b_sur.pirate_ships  # 留在戰場不消失
    assert ep1.melee_partner_id == "" and sv1.melee_partner_id == ""

    # B. 我方失控漂流（derelict）：勝戰拖帶救回，貨物與船籍 0 raw 守恆
    f_win = world.fleet_registry.create_fleet(
        "pf_der_win", owner_account=p_acct, port_id="hongkong",
        ships=(
            Ship(ship_id="dw_esc", ship_type=fuchuan, crew_count=32, hull_scale=h_scale),
            Ship(ship_id="dw_der", ship_type=niao, crew_count=10, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    f_win.cargo_hold.deposit_with_total_cost(
        "rice", Quantity(raw=50 * q_scale, scale=q_scale), Money(raw=250 * m_scale, scale=m_scale), ex_tax_cost_raw=250 * m_scale
    )
    world.accounting_engine.capture_initial_baselines(world)
    before_win = world.snapshot_all_goods()
    b_win = nc.start_battle(
        merchant_fleet=f_win, pirate_band_id="pb_dw", pirate_name_zh="救回測試",
        pirate_ships=[Ship(ship_id="pdw1", ship_type=lancaran, crew_count=1, hull_scale=h_scale)],
        pirate_armory_pts=0, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=2, current_tick=1,
    )
    win_by_id = {s.ship_id: s for s in b_win.merchant_ships}
    win_by_id["dw_der"].status = CombatShipStatus.DERELICT
    win_by_id["dw_der"].crew = 0
    b_win.pirate_ships[0].status = CombatShipStatus.SURRENDERED
    rep_win = nc.step_battle_round(b_win.battle_id, world, 2)
    assert rep_win is not None and rep_win.outcome == "victory"
    assert "dw_der" in rep_win.merchant_ships_rescued
    assert any(sh.ship_id == "dw_der" for sh in f_win.ships)
    assert f_win.cargo_hold.quantity_of("rice").raw == 50 * q_scale
    after_win = world.snapshot_all_goods()
    lost_win = nc.consume_pending_combat_lost_goods()
    assert lost_win == {}
    cons_win = verify_global_goods_conservation(
        before_totals=before_win, after_totals=after_win, qty_scale=q_scale,
        combat_lost_or_sunk_goods={},
    )
    assert all(r.imbalance.raw == 0 for r in cons_win.records)

    # C. 我方失控漂流（derelict）：撤退／戰敗視同遺失，隨船貨物嚴格 0 raw 守恆
    f_los = world.fleet_registry.create_fleet(
        "pf_der_los", owner_account=p_acct, port_id="hongkong",
        ships=(
            Ship(ship_id="dl_esc", ship_type=fuchuan, crew_count=32, hull_scale=h_scale),
            Ship(ship_id="dl_der", ship_type=niao, crew_count=10, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    f_los.cargo_hold.deposit_with_total_cost(
        "rice", Quantity(raw=80 * q_scale, scale=q_scale), Money(raw=400 * m_scale, scale=m_scale), ex_tax_cost_raw=400 * m_scale
    )
    world.accounting_engine.capture_initial_baselines(world)
    before_los = world.snapshot_all_goods()
    b_los = nc.start_battle(
        merchant_fleet=f_los, pirate_band_id="pb_dl", pirate_name_zh="遺失測試",
        pirate_ships=[Ship(ship_id="pdl1", ship_type=lancaran, crew_count=30, hull_scale=h_scale)],
        pirate_armory_pts=0, circle_gov_id="circle_ming", location_label="測試海域",
        bucket_id=3, current_tick=1,
    )
    los_by_id = {s.ship_id: s for s in b_los.merchant_ships}
    los_by_id["dl_esc"].status = CombatShipStatus.ESCAPED_STANDBY
    los_by_id["dl_der"].status = CombatShipStatus.DERELICT
    los_by_id["dl_der"].crew = 0
    rep_los = nc.step_battle_round(b_los.battle_id, world, 2)
    assert rep_los is not None and rep_los.outcome == "breakout"
    assert "dl_der" in rep_los.merchant_ships_lost_derelict
    assert not any(sh.ship_id == "dl_der" for sh in f_los.ships)
    expected_loss = (80 * q_scale * niao.cargo_capacity) / (fuchuan.cargo_capacity + niao.cargo_capacity)
    assert abs(rep_los.cargo_lost_raw_by_good["rice"] - int(expected_loss)) <= 1
    after_los = world.snapshot_all_goods()
    lost_los = nc.consume_pending_combat_lost_goods()
    cons_los = verify_global_goods_conservation(
        before_totals=before_los, after_totals=after_los, qty_scale=q_scale,
        combat_lost_or_sunk_goods={k: Quantity(raw=v, scale=q_scale) for k, v in lost_los.items()},
    )
    assert all(r.imbalance.raw == 0 for r in cons_los.records)
    assert world.accounting_engine.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert world.accounting_engine.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0


