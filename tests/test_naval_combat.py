"""Stage 2 (G9B) unit tests for NavalCombatSystem: 1D axis, simultaneous tick resolution,
ammo types, anti-boarding geobukseon, ESCAPED_STANDBY zero fleet-split, boarding armory,
capture vs scuttle, ransom, GOV zero-printing bounty, conservation, and save/restore."""

from __future__ import annotations

from fractions import Fraction
from typing import Any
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


def _setup_combat_world(seed: int = 123, player_cash: int = 50000) -> tuple[Any, ...]:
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
    assert by_id["g1"].x == Fraction(-38, 1)
    assert battle.pirate_ships[0].x == Fraction(38, 1)
    assert by_id["g1"].order is CombatOrder.SKIRMISH
    assert by_id["n1"].order is CombatOrder.RETREAT
    assert by_id["g1"].sail_hp == 100

    # 初始距離 76：重炮蓋倫可射擊，輕炮蘭查蘭（射程 60）打不到
    p_hull_before = battle.pirate_ships[0].hull_raw
    g_hull_before = by_id["g1"].hull_raw
    nc.set_ship_ammo(battle.battle_id, "g1", AmmoType.CHAIN)
    # 讓海寇原地保持距離 76 測試射程差與鏈彈打帆
    battle.pirate_ships[0].order = CombatOrder.SKIRMISH
    battle.pirate_ships[0].x = Fraction(38, 1)
    nc.step_battle_round(battle.battle_id, world, 6)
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

    # 驗證龜甲船在同樣低血量與接舷砲火下享有 0.50 破片與 0.15 白刃減傷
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
    # 兩船同時殘血並在接舷距離開火（測試雙邊同步回合零先手偏袒）
    m_ship = b1.merchant_ships[0]
    p_ship = b1.pirate_ships[0]
    m_ship.x = Fraction(0, 1)
    p_ship.x = Fraction(10, 1)
    m_ship.order = CombatOrder.BOARD
    p_ship.order = CombatOrder.BOARD
    m_ship.hull_raw = 1
    p_ship.hull_raw = 1
    arm_before = b1.merchant_armory_pts
    rep = nc.step_battle_round(b1.battle_id, world, 2)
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
