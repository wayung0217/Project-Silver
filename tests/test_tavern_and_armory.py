"""Stage 2 (G9B) unit tests for TavernManager, PortSailorPool, and armory write-off-on-equip."""

from __future__ import annotations

from fractions import Fraction
from typing import Any
from pathlib import Path

import pytest

from silver_sim import (
    AccountId,
    AccountType,
    FleetInCombatError,
    FleetInsufficientCrewError,
    Money,
    Quantity,
    Ship,
    WarehouseId,
    WarehouseOwnerType,
    build_world_from_data,
    load_world_data,
    verify_global_goods_conservation,
)

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _setup_player_fleet_with_cash(cash_taels: int = 20000) -> tuple[Any, ...]:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        pirate_director_enabled_override=False,
    )
    world = built.world
    ledger = built.ledger
    m_scale = bundle.rules.money_scale
    q_scale = bundle.rules.qty_scale
    h_scale = built.hull_repair_config.hull_scale if built.hull_repair_config else 100
    player_acct = AccountId(AccountType.PLAYER, "p1")
    ledger.register_account(player_acct, Money(raw=cash_taels * m_scale, scale=m_scale))
    home_port = "hongkong"
    spec = built.ship_types["guangchuan"]
    fleet = world.fleet_registry.create_fleet(
        "player_test_1",
        owner_account=player_acct,
        port_id=home_port,
        ships=(Ship(ship_id="p_s1", ship_type=spec, crew_count=spec.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    # 建置玩家商棧以驗證優先免稅撥用
    wh = world.get_city(home_port).warehouse_registry.create_warehouse(
        WarehouseId(city_id=home_port, owner_type=WarehouseOwnerType.PLAYER, owner_id="p1")
    )
    return built, world, player_acct, fleet, wh, home_port, m_scale, q_scale


def test_tavern_pool_scales_with_pop_and_does_not_deduct_residents() -> None:
    built, world, player_acct, fleet, _wh, port_id, m_scale, _q = _setup_player_fleet_with_cash()
    tv = world.tavern_manager
    assert tv is not None and tv.enabled
    city = world.get_city(port_id)
    pop_before = city.total_population
    pops_before = dict(city.populations)
    pool = tv.get_pool(port_id)
    assert pool is not None
    assert pool.cap >= tv.config.pool_cap_min
    assert pool.available == pool.cap

    # 先降員至低於 min_crew，再從酒館招募
    under = max(1, fleet.total_min_crew - 5)
    fleet.replace_ships((fleet.ships[0].with_crew_count(under),))
    bal_before = world.ledger.balance_of(player_acct).raw
    res = tv.recruit_sailors(world, fleet.fleet_id, 5, round_index=1)
    assert res["ok"] is True
    assert res["hired_count"] == 5
    assert fleet.total_crew == under + 5
    assert pool.available == pool.cap - 5
    assert world.ledger.balance_of(player_acct).raw == bal_before - tv.recruit_fee_raw_for(5)
    # 嚴格不扣減工坊 poor 或總居民人口
    assert city.total_population == pop_before
    assert dict(city.populations) == pops_before
    assert world.ledger.verify_conservation().imbalance.raw == 0
    recon = world.accounting_engine.verify_cash_reconciliation(world)
    assert recon.max_abs_diff_raw == 0
    f_recon = world.accounting_engine.verify_fleet_to_owner_reconciliation(world)
    assert f_recon.max_abs_diff_raw == 0
    # 日終自然回補
    tv.regen_daily_pools(world._cities)
    assert pool.available == min(pool.cap, pool.cap - 5 + pool.daily_regen)


def test_undercrew_limp_speed_floor_and_departure_blocked() -> None:
    built, world, _acct, fleet, _wh, port_id, _m, _q = _setup_player_fleet_with_cash()
    min_c = fleet.total_min_crew
    assert min_c > 4
    base_spd = fleet.ships[0].ship_type.speed_cells_per_tick

    # 降至極低人數 -> 航速倍率保底 0.50
    fleet.replace_ships((fleet.ships[0].with_crew_count(1),))
    assert fleet.crew_speed_multiplier(Fraction(1, 2)) == Fraction(1, 2)
    assert world.fleet_effective_speed(fleet) == base_spd * Fraction(1, 2)
    assert not fleet.has_min_crew_to_depart

    # 在港低於 sum(min_crew) 嚴格禁航
    with pytest.raises(FleetInsufficientCrewError):
        world.depart_fleet_with_hooks(
            fleet_id=fleet.fleet_id,
            destination_port_id="yuegang",
            current_tick=100,
        )

    # 補齊 min_crew 後可正常出航；交戰中禁航
    fleet.replace_ships((fleet.ships[0].with_crew_count(min_c),))
    assert fleet.has_min_crew_to_depart
    fleet.set_active_battle_id("battle_test_block")
    with pytest.raises(FleetInCombatError):
        world.depart_fleet_with_hooks(
            fleet_id=fleet.fleet_id,
            destination_port_id="yuegang",
            current_tick=100,
        )


def test_armory_warehouse_first_then_market_writeoff_and_conservation() -> None:
    built, world, player_acct, fleet, wh, port_id, m_scale, q_scale = _setup_player_fleet_with_cash(50000)
    tv = world.tavern_manager
    assert tv is not None
    city = world.get_city(port_id)
    # 預先在商棧存入 2 件 weapons，市場也補入足量 weapons，並重設會計期初存貨基準
    wh.deposit_with_total_cost(
        "weapons",
        Quantity(raw=2 * q_scale, scale=q_scale),
        Money(raw=100 * m_scale, scale=m_scale),
        accounting_cost_raw=100 * m_scale,
    )
    city.market.city_warehouse.deposit_with_total_cost(
        "weapons",
        Quantity(raw=20 * q_scale, scale=q_scale),
        Money(raw=1000 * m_scale, scale=m_scale),
        accounting_cost_raw=1000 * m_scale,
    )
    world.set_accounting_engine(world.accounting_engine)
    before_goods = world.snapshot_all_goods()
    # 補 4 件 weapons（2 件商棧免稅 + 2 件市場購買），均當場核銷進 armory_pts
    res = tv.supply_fleet_armory(
        world,
        fleet.fleet_id,
        4,
        max_unit_price_raw=500 * m_scale,
        round_index=1,
    )
    assert res["ok"] is True
    assert res["weapons_from_warehouse"] == 2
    assert res["weapons_from_market"] == 2
    assert fleet.armory_pts == 1200
    assert fleet.cargo_hold.quantity_of("weapons").raw == 0
    assert wh.quantity_of("weapons").raw == 0

    after_goods = world.snapshot_all_goods()
    armory_raw = tv.consume_pending_armory_consumed()
    assert armory_raw["weapons"] == 4 * q_scale
    cons = verify_global_goods_conservation(
        before_totals=before_goods,
        after_totals=after_goods,
        qty_scale=q_scale,
        armory_equipped_consumed={
            k: Quantity(raw=v, scale=q_scale) for k, v in armory_raw.items()
        },
    )
    assert all(r.imbalance.raw == 0 for r in cons.records)
    assert world.ledger.verify_conservation().imbalance.raw == 0
    assert world.accounting_engine.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert world.accounting_engine.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0

    # 測試單價上限護欄（設 1 raw 買不到市場貨）
    res_cap = tv.supply_fleet_armory(
        world, fleet.fleet_id, 2, max_unit_price_raw=1, round_index=1
    )
    assert res_cap["ok"] is False
    assert res_cap["error"] == "no_weapons_supplied"

    # 測試存讀檔往返
    snap = tv.export_save_state()
    tv.restore_save_state(snap)
    assert tv.total_armory_weapons_raw == 4 * q_scale


def test_auto_recruit_modes_and_pirate_rumors() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    tv = world.tavern_manager
    pd = world.pirate_director
    assert tv is not None and pd is not None
    player_acct = AccountId(AccountType.PLAYER, "p2")
    world.ledger.register_account(
        player_acct, Money(raw=30000 * bundle.rules.money_scale, scale=bundle.rules.money_scale)
    )
    spec = built.ship_types["guangchuan"]
    h_scale = built.hull_repair_config.hull_scale if built.hull_repair_config else 100
    fleet = world.fleet_registry.create_fleet(
        "p2_f1",
        owner_account=player_acct,
        port_id="yuegang",
        ships=(Ship(ship_id="p2_s1", ship_type=spec, crew_count=spec.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    fleet.replace_ships((fleet.ships[0].with_crew_count(max(1, fleet.total_min_crew - 3)),))
    fleet.set_auto_recruit_mode("off")
    tv.auto_resupply_docked_fleet(world, fleet, "yuegang", 1)
    assert fleet.total_crew == fleet.total_min_crew - 3

    fleet.set_auto_recruit_mode("min_crew")
    tv.auto_resupply_docked_fleet(world, fleet, "yuegang", 1)
    assert fleet.total_crew == fleet.total_min_crew

    fleet.set_auto_recruit_mode("max_crew")
    tv.auto_resupply_docked_fleet(world, fleet, "yuegang", 1)
    assert fleet.total_crew == fleet.total_max_crew

    # 月港鄰近台灣海峽（cp_tw_strait），酒館應可聽到海寇目擊傳聞
    rumors = tv.pirate_rumors_for_port(world, "yuegang")
    assert any(r["chokepoint_id"] == "cp_tw_strait" for r in rumors)
