"""L4B 船體自然損耗與進港船塢維修完整單元與整合測試（嚴守動態船型紅線）。

覆蓋 `docs/design/economy_v12.md §11.H` 全部核對項，並嚴格使用自訂動態船型
（`fuchuan` / `shachuan` / `guangchuan` / `niaochuan`），絕不寫死既有預設船型 ID
或假設全遊戲僅有 3 種船型。
"""

from __future__ import annotations

import copy
import dataclasses
import sys
from fractions import Fraction
from pathlib import Path

import pytest

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    FleetHullTooDamagedError,
    FleetRegistry,
    FleetRepairInProgressError,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
)
from silver_sim.hull_repair import (
    HullHealthZone,
    HullRepairConfig,
    HullRepairManager,
    PortShipyard,
    RepairTriggerKind,
    classify_hull_zone,
    compute_hull_speed_multiplier,
    compute_repair_hours,
    compute_repair_ticks,
    compute_revenue_split_transfers,
    compute_ship_repair_cost,
    compute_voyage_hull_wear_ratio,
)
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    InsufficientFundsError,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType, VoyageState
from silver_sim.trader_advisor import MandateRole
from silver_sim.world_data import (
    DEFAULT_DOCKYARD_ENTITY_ID,
    ShipTypeData,
    TraderFleetInitData,
    TraderInitData,
    TraderShipInitData,
    WorldDataBundle,
    build_world_from_data,
    load_world_data,
    validate_world_data,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

MONEY_SCALE = 100
QTY_SCALE = 100
HULL_SCALE = 100
TICKS_PER_DAY = 24
PORT_MIN_STAY_TICKS = 8
MIN_VOYAGE_TICKS = 1
DEFAULT_CARGO_SPACE = Fraction(1, 1)


def _pct(num: int, den: int = 100) -> Fraction:
    return Fraction(num, den)


def _make_custom_ship_specs() -> dict[str, ShipTypeSpec]:
    """建立 4 種自訂動態船型（證明系統完全資料驅動，不依賴任何舊船型名稱或 3 船型假設）。"""
    return {
        "fuchuan": ShipTypeSpec(
            ship_type_id="fuchuan",
            speed_cells_per_tick=Fraction(2, 1),
            cargo_capacity=Fraction(120, 1),
            crew_wage_per_day=Fraction(14, 1),
            min_crew=7,
            standard_crew=14,
            max_crew=28,
            sailor_wage_per_day=Fraction(1, 1),
            max_hull=Fraction(100, 1),
            base_wear_rate_per_sailing_day=Fraction(7, 1000),
            rough_sea_wear_factor=Fraction(1, 1),
            base_price=Fraction(3500, 1),
        ),
        "shachuan": ShipTypeSpec(
            ship_type_id="shachuan",
            speed_cells_per_tick=Fraction(2, 1),
            cargo_capacity=Fraction(280, 1),
            crew_wage_per_day=Fraction(28, 1),
            min_crew=14,
            standard_crew=28,
            max_crew=56,
            sailor_wage_per_day=Fraction(1, 1),
            max_hull=Fraction(200, 1),
            base_wear_rate_per_sailing_day=Fraction(8, 1000),
            rough_sea_wear_factor=Fraction(1, 1),
            base_price=Fraction(12000, 1),
        ),
        "guangchuan": ShipTypeSpec(
            ship_type_id="guangchuan",
            speed_cells_per_tick=Fraction(2, 1),
            cargo_capacity=Fraction(550, 1),
            crew_wage_per_day=Fraction(45, 1),
            min_crew=22,
            standard_crew=45,
            max_crew=90,
            sailor_wage_per_day=Fraction(1, 1),
            max_hull=Fraction(350, 1),
            base_wear_rate_per_sailing_day=Fraction(10, 1000),
            rough_sea_wear_factor=Fraction(3, 2),
            base_price=Fraction(25000, 1),
        ),
        "niaochuan": ShipTypeSpec(
            ship_type_id="niaochuan",
            speed_cells_per_tick=Fraction(3, 1),
            cargo_capacity=Fraction(360, 1),
            crew_wage_per_day=Fraction(30, 1),
            min_crew=15,
            standard_crew=30,
            max_crew=60,
            sailor_wage_per_day=Fraction(1, 1),
            max_hull=Fraction(500, 1),
            base_wear_rate_per_sailing_day=Fraction(5, 1000),
            rough_sea_wear_factor=Fraction(4, 5),
            base_price=Fraction(18000, 1),
        ),
    }


def _load_custom_4type_bundle() -> WorldDataBundle:
    """載入世界資料並將全圖船型動態替換為 4 種自訂史實命名船型。"""
    base = load_world_data(DATA_DIR)
    by_tier: dict[int, ShipTypeData] = {}
    for st in base.ship_types:
        if st.tier is not None:
            by_tier.setdefault(st.tier, st)
    t1 = by_tier.get(1, base.ship_types[0])
    t2 = by_tier.get(2, base.ship_types[0])
    t3 = by_tier.get(3, base.ship_types[0])

    custom_types: tuple[ShipTypeData, ...] = (
        dataclasses.replace(
            t1,
            ship_type_id="fuchuan",
            name_zh_tw="福船",
            max_hull=Fraction(100, 1),
            base_wear_rate_per_sailing_day=Fraction(7, 1000),
            rough_sea_wear_factor=Fraction(1, 1),
            base_price=Fraction(3500, 1),
            reference_price=Fraction(3500, 1),
        ),
        dataclasses.replace(
            t2,
            ship_type_id="shachuan",
            name_zh_tw="沙船",
            max_hull=Fraction(200, 1),
            base_wear_rate_per_sailing_day=Fraction(8, 1000),
            rough_sea_wear_factor=Fraction(1, 1),
            base_price=Fraction(12000, 1),
            reference_price=Fraction(12000, 1),
        ),
        dataclasses.replace(
            t3,
            ship_type_id="guangchuan",
            name_zh_tw="廣船",
            max_hull=Fraction(350, 1),
            base_wear_rate_per_sailing_day=Fraction(10, 1000),
            rough_sea_wear_factor=Fraction(3, 2),
            base_price=Fraction(25000, 1),
            reference_price=Fraction(25000, 1),
        ),
        dataclasses.replace(
            t2,
            ship_type_id="niaochuan",
            name_zh_tw="鳥船",
            max_hull=Fraction(480, 1),
            base_wear_rate_per_sailing_day=Fraction(5, 1000),
            rough_sea_wear_factor=Fraction(4, 5),
            base_price=Fraction(18000, 1),
            reference_price=Fraction(18000, 1),
        ),
    )
    tier_to_custom = {1: "fuchuan", 2: "shachuan", 3: "guangchuan"}
    orig_tier_by_id: dict[str, int] = {
        st.ship_type_id: (st.tier if st.tier is not None else 2)
        for st in base.ship_types
    }

    new_traders: list[TraderInitData] = []
    ship_counter = 0
    for tr in base.world_map.traders:
        new_fleets: list[TraderFleetInitData] = []
        for fl in tr.fleets:
            new_ships: list[TraderShipInitData] = []
            for sh in fl.ships:
                if ship_counter % 7 == 0:
                    mapped_id = "niaochuan"
                else:
                    old_tier = orig_tier_by_id.get(sh.ship_type_id, 1)
                    mapped_id = tier_to_custom.get(old_tier, "fuchuan")
                ship_counter += 1
                new_ships.append(dataclasses.replace(sh, ship_type_id=mapped_id))
            new_fleets.append(dataclasses.replace(fl, ships=tuple(new_ships)))
        new_traders.append(dataclasses.replace(tr, fleets=tuple(new_fleets)))

    new_rules = base.rules
    if base.rules.trader_fleet_expansion is not None:
        exp_costs = {st.ship_type_id: st.base_price for st in custom_types}
        new_rules = dataclasses.replace(
            base.rules,
            trader_fleet_expansion=dataclasses.replace(
                base.rules.trader_fleet_expansion,
                ship_purchase_cost_by_type=exp_costs,
            ),
        )

    custom_bundle = dataclasses.replace(
        base,
        rules=new_rules,
        ship_types=custom_types,
        world_map=dataclasses.replace(base.world_map, traders=tuple(new_traders)),
    )
    assert validate_world_data(custom_bundle) == ()
    return custom_bundle


_CUSTOM_BUNDLE_CACHE: WorldDataBundle | None = None


def _cached_custom_bundle() -> WorldDataBundle:
    global _CUSTOM_BUNDLE_CACHE
    if _CUSTOM_BUNDLE_CACHE is None:
        _CUSTOM_BUNDLE_CACHE = _load_custom_4type_bundle()
    return _CUSTOM_BUNDLE_CACHE


def _build_two_port_repair_sandbox(
    *,
    player_cash_whole: int = 100000,
    config: HullRepairConfig | None = None,
    storm_mult_ab: Fraction = Fraction(1, 1),
    storm_mult_bc: Fraction = Fraction(5, 2),
) -> tuple[
    SeaChart,
    Ledger,
    FleetRegistry,
    HullRepairManager,
    dict[str, ShipTypeSpec],
    AccountId,
    AccountId,
    AccountId,
    AccountId,
]:
    """建立含港 A、暴風航點 W 與港 B 的極速測試沙盒（毫秒級）。"""
    cfg = config or HullRepairConfig()
    specs = _make_custom_ship_specs()
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("wp_storm", SeaNodeType.WAYPOINT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=(
            SeaLane("port_a", "wp_storm", Fraction(48, 1), sea_condition_wear_mult=storm_mult_ab),
            SeaLane("wp_storm", "port_a", Fraction(48, 1), sea_condition_wear_mult=storm_mult_ab),
            SeaLane("wp_storm", "port_b", Fraction(48, 1), sea_condition_wear_mult=storm_mult_bc),
            SeaLane("port_b", "wp_storm", Fraction(48, 1), sea_condition_wear_mult=storm_mult_bc),
        ),
    )
    ledger = Ledger(money_scale=MONEY_SCALE)
    player = AccountId(AccountType.PLAYER, "player_captain")
    dockyard = AccountId(AccountType.DOCKYARD, DEFAULT_DOCKYARD_ENTITY_ID)
    city_a = AccountId(AccountType.CITY, "port_a")
    city_b = AccountId(AccountType.CITY, "port_b")
    gov = AccountId(AccountType.GOV, "ming_gov")
    for acct, amt in (
        (player, Money.from_whole(player_cash_whole, MONEY_SCALE)),
        (dockyard, Money.zero(MONEY_SCALE)),
        (city_a, Money.from_whole(50000, MONEY_SCALE)),
        (city_b, Money.from_whole(50000, MONEY_SCALE)),
        (gov, Money.zero(MONEY_SCALE)),
    ):
        ledger.register_account(acct, amt)

    shipyards = {
        "port_a": PortShipyard(
            port_id="port_a",
            owner_account=dockyard,
            city_account=city_a,
            gov_account=gov,
            price_multiplier=cfg.default_dockyard_price_multiplier,
            speed_multiplier=cfg.default_dockyard_speed_multiplier,
            city_share=cfg.default_city_revenue_share,
            gov_share=cfg.default_gov_revenue_share,
            mars_share=cfg.default_mars_revenue_share,
            dockyard_share=cfg.default_dockyard_revenue_share,
            consume_materials=cfg.enable_consumable_materials,
        ),
        "port_b": PortShipyard(
            port_id="port_b",
            owner_account=dockyard,
            city_account=city_b,
            gov_account=gov,
            price_multiplier=cfg.default_dockyard_price_multiplier,
            speed_multiplier=cfg.default_dockyard_speed_multiplier,
            city_share=cfg.default_city_revenue_share,
            gov_share=cfg.default_gov_revenue_share,
            mars_share=cfg.default_mars_revenue_share,
            dockyard_share=cfg.default_dockyard_revenue_share,
            consume_materials=cfg.enable_consumable_materials,
        ),
    }
    mgr = HullRepairManager(
        config=cfg,
        shipyards_by_port=shipyards,
        ticks_per_day=TICKS_PER_DAY,
        money_scale=MONEY_SCALE,
    )
    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    return chart, ledger, reg, mgr, specs, player, dockyard, city_a, gov


def test_l4b_toggle_off_zero_regression_and_four_dynamic_ship_types() -> None:
    """驗證 L4B 總開關關閉時 100% 零回歸對齊，開啟時支援 4 種自訂動態船型並維持雙重守恆。"""
    bundle = _cached_custom_bundle()
    assert len(bundle.ship_types) == 4

    built_off = build_world_from_data(
        bundle,
        hull_wear_repair_enabled_override=False,
        seed_override=42,
    )
    no_hwr_bundle = dataclasses.replace(
        bundle,
        rules=dataclasses.replace(bundle.rules, hull_wear_repair=None),
    )
    built_none = build_world_from_data(no_hwr_bundle, seed_override=42)

    built_on = build_world_from_data(
        bundle,
        hull_wear_repair_enabled_override=True,
        seed_override=42,
    )

    assert built_off.hull_repair_manager is not None and not built_off.hull_repair_manager.enabled
    assert built_none.hull_repair_manager is None
    assert built_on.hull_repair_manager is not None and built_on.hull_repair_manager.enabled
    assert set(built_on.ship_types.keys()) == {"fuchuan", "shachuan", "guangchuan", "niaochuan"}

    for _ in range(4):
        rep_off = built_off.world.advance_day()
        rep_none = built_none.world.advance_day()
        rep_on = built_on.world.advance_day()
        assert rep_off.settlement.money_conservation.imbalance.raw == 0
        assert rep_on.settlement.money_conservation.imbalance.raw == 0
        assert all(
            r.imbalance.raw == 0
            for r in rep_on.settlement.global_goods_conservation.records
        )
        assert (
            rep_off.settlement.money_conservation.mars_pool_net.raw
            == rep_none.settlement.money_conservation.mars_pool_net.raw
        )

    # 總開關關閉時：與完全無 L4B 模組 100% 位元級一致，零 SHIP_REPAIR、船塢餘額恆 0、全船 100% 耐久
    assert not any(
        e.category is MoneyFlowCategory.SHIP_REPAIR for e in built_off.ledger.entries
    )
    for dy_acct in built_off.dockyard_accounts.values():
        assert (
            built_off.ledger.balance_of(dy_acct).raw
            == built_none.ledger.balance_of(dy_acct).raw
        )
    for cid in built_off.world.list_city_ids():
        assert (
            built_off.ledger.balance_of(built_off.city_accounts[cid]).raw
            == built_none.ledger.balance_of(built_none.city_accounts[cid]).raw
        )
        m_off = built_off.world.get_city(cid).market
        m_none = built_none.world.get_city(cid).market
        for gid in m_off.city_warehouse.list_goods():
            assert m_off.max_buyable_quantity(gid) == m_none.max_buyable_quantity(gid)
            assert m_off.current_price(gid) == m_none.current_price(gid)
    for fl in built_off.world.fleet_registry.list_fleets():
        assert fl.min_hull_ratio == Fraction(1, 1)

    # 總開關開啟時：4 天內必有船隊靠港磨損，且未觸發違規或帳號錯帳
    assert any(
        fl.min_hull_ratio < Fraction(1, 1)
        for fl in built_on.world.fleet_registry.list_fleets()
    )
    assert built_on.hull_repair_manager.telemetry.illegal_damaged_or_repairing_departure_count == 0


def test_arrival_event_voyage_wear_storm_segments_empty_equals_full_docked_zero_and_floor() -> None:
    """驗證靠港事件損耗、按航段海況倍率累加、空滿載等耗、停港 0 損耗與 10% 自然磨損保底。"""
    chart, ledger, reg, mgr, specs, player, _, _, _ = _build_two_port_repair_sandbox(
        storm_mult_ab=Fraction(1, 1),
        storm_mult_bc=Fraction(3, 1),
    )
    route = chart.shortest_route("port_a", "port_b")
    assert len(route.segments) == 2

    ship_empty = Ship("s_empty", specs["guangchuan"], hull_scale=HULL_SCALE)
    ship_full = Ship("s_full", specs["guangchuan"], hull_scale=HULL_SCALE)
    fl_empty = reg.create_fleet(
        fleet_id="fl_empty",
        owner_account=player,
        ships=(ship_empty,),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    fl_full = reg.create_fleet(
        fleet_id="fl_full",
        owner_account=player,
        ships=(ship_full,),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    fl_full.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(500, QTY_SCALE),
        Money.from_whole(1000, MONEY_SCALE),
        loaded_tick=0,
    )

    voy_e = reg.depart_fleet(
        fleet_id="fl_empty",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=10,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        min_voyage_ticks=MIN_VOYAGE_TICKS,
        hull_config=mgr.config,
    )
    voy_f = reg.depart_fleet(
        fleet_id="fl_full",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=10,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        min_voyage_ticks=MIN_VOYAGE_TICKS,
        hull_config=mgr.config,
    )
    # 總距離 96 格、航速 2 格/tick -> 48 ticks (2 天：段1=1天*1.0，段2=1天*3.0)
    # guangchuan base=0.01/day, rough=1.5 -> 0.01 * (1*1 + 1*3) * 1.5 = 0.06 (6%)
    expected_wear = compute_voyage_hull_wear_ratio(
        route,
        actual_voyage_ticks=48,
        ticks_per_day=TICKS_PER_DAY,
        ship_type=specs["guangchuan"],
    )
    assert expected_wear == Fraction(6, 100)

    # 在途前 47 tick 耐久完全不動（嚴守抵港瞬間事件結算，不逐時扣血）
    for step in range(47):
        assert not fl_empty.advance_voyage_tick(
            current_tick=11 + step, min_voyage_ticks=MIN_VOYAGE_TICKS
        )
        assert not fl_full.advance_voyage_tick(
            current_tick=11 + step, min_voyage_ticks=MIN_VOYAGE_TICKS
        )
        assert fl_empty.ships[0].effective_hull_raw == fl_empty.ships[0].max_hull_raw
        assert fl_full.ships[0].effective_hull_raw == fl_full.ships[0].max_hull_raw

    # 第 48 tick 靠港：執行靠港損耗結算
    assert fl_empty.advance_voyage_tick(current_tick=58, min_voyage_ticks=MIN_VOYAGE_TICKS)
    assert fl_full.advance_voyage_tick(current_tick=58, min_voyage_ticks=MIN_VOYAGE_TICKS)
    mgr.apply_arrival_wear(fl_empty, voy_e, current_tick=58)
    mgr.apply_arrival_wear(fl_full, voy_f, current_tick=58)
    assert fl_empty.ships[0].hull_ratio == Fraction(94, 100)
    assert fl_full.ships[0].hull_ratio == Fraction(94, 100)

    # 停港待機期間無任何自然損耗（在完整世界推日驗證靜止港內船零耐久流失）
    bundle = _cached_custom_bundle()
    built_docked = build_world_from_data(bundle, seed_override=99)
    idle_acct = AccountId(AccountType.PLAYER, "idle_docked_captain")
    built_docked.ledger.register_account(idle_acct, Money.from_whole(10000, MONEY_SCALE))
    idle_st = built_docked.ship_types["niaochuan"]
    fl_idle = built_docked.world.fleet_registry.create_fleet(
        fleet_id="fl_idle_docked",
        owner_account=idle_acct,
        ships=(Ship("s_idle_dock", idle_st, hull_scale=HULL_SCALE),),
        port_id=built_docked.world.list_city_ids()[0],
        sea_chart=built_docked.sea_chart,
        arrived_tick=0,
    )
    hull_before_dock_wait = fl_idle.ships[0].effective_hull_raw
    built_docked.world.advance_day()
    assert fl_idle.ships[0].effective_hull_raw == hull_before_dock_wait

    # 極端風暴下保底 10%：不沉船、不減水手、貨物 100% 完整
    damaged_storm_ship = Ship(
        "s_storm",
        specs["guangchuan"],
        crew_count=specs["guangchuan"].standard_crew,
        hull_scale=HULL_SCALE,
        current_hull_raw=int(Fraction(21, 100) * specs["guangchuan"].max_hull * HULL_SCALE),
    )
    fl_storm = reg.create_fleet(
        fleet_id="fl_storm",
        owner_account=player,
        ships=(damaged_storm_ship,),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    fl_storm.cargo_hold.deposit_with_total_cost(
        "silk",
        Quantity.from_whole(10, QTY_SCALE),
        Money.from_whole(500, MONEY_SCALE),
        loaded_tick=0,
    )
    extreme_chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=(
            SeaLane(
                "port_a",
                "port_b",
                Fraction(480, 1),
                sea_condition_wear_mult=Fraction(10, 1),
            ),
            SeaLane(
                "port_b",
                "port_a",
                Fraction(480, 1),
                sea_condition_wear_mult=Fraction(10, 1),
            ),
        ),
    )
    voy_storm = VoyageState.start(
        extreme_chart.shortest_route("port_a", "port_b"),
        departed_tick=100,
        speed_cells_per_tick=Fraction(2, 1),
        min_voyage_ticks=MIN_VOYAGE_TICKS,
    )
    mgr.apply_arrival_wear(fl_storm, voy_storm, current_tick=340)
    assert fl_storm.ships[0].hull_ratio == Fraction(1, 10)
    assert fl_storm.ships[0].effective_crew_count == specs["guangchuan"].standard_crew
    assert fl_storm.cargo_hold.quantity_of("silk") == Quantity.from_whole(10, QTY_SCALE)


def test_hull_health_zones_speed_multiplier_and_locked_voyage_speed() -> None:
    """驗證三段健康區間（>60% 全速、20–60% 線性降速至 50%、<=20% 禁航）與出航鎖定最慢船速。"""
    chart, ledger, reg, mgr, specs, player, _, _, _ = _build_two_port_repair_sandbox()
    cfg = mgr.config

    assert classify_hull_zone(_pct(100), cfg) is HullHealthZone.GREEN
    assert classify_hull_zone(_pct(61), cfg) is HullHealthZone.GREEN
    assert classify_hull_zone(_pct(60), cfg) is HullHealthZone.YELLOW
    assert classify_hull_zone(_pct(21), cfg) is HullHealthZone.YELLOW
    assert classify_hull_zone(_pct(20), cfg) is HullHealthZone.RED
    assert classify_hull_zone(_pct(10), cfg) is HullHealthZone.RED

    assert compute_hull_speed_multiplier(_pct(100), cfg) == Fraction(1, 1)
    assert compute_hull_speed_multiplier(_pct(60), cfg) == Fraction(1, 1)
    # 40% 在 [20%, 60%] 中點 -> 0.75 倍原速
    assert compute_hull_speed_multiplier(_pct(40), cfg) == Fraction(3, 4)
    assert compute_hull_speed_multiplier(_pct(20), cfg) == Fraction(1, 2)

    # 雙船混編：fast_ship (niaochuan, 原速 3) @ 80%, slow_ship (fuchuan, 原速 2) @ 40% (黃燈 0.75x -> 1.5 格/tick)
    fast_ship = Ship("s_fast", specs["niaochuan"], hull_scale=HULL_SCALE)
    slow_ship = Ship(
        "s_slow",
        specs["fuchuan"],
        hull_scale=HULL_SCALE,
        current_hull_raw=40 * HULL_SCALE,
    )
    mixed = reg.create_fleet(
        fleet_id="fl_mixed",
        owner_account=player,
        ships=(fast_ship, slow_ship),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    assert mgr.fleet_effective_speed(mixed) == Fraction(3, 2)

    # 出航鎖定 1.5 格/tick -> 96 格應剛好 64 ticks 到達
    voy = reg.depart_fleet(
        fleet_id="fl_mixed",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=20,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        min_voyage_ticks=MIN_VOYAGE_TICKS,
        hull_config=cfg,
    )
    assert voy.speed_cells_per_tick == Fraction(3, 2)
    assert voy.eta_ticks == 64

    # 紅燈 <= 20% 嚴禁出航並拋出 FleetHullTooDamagedError
    red_ship = Ship(
        "s_red",
        specs["fuchuan"],
        hull_scale=HULL_SCALE,
        current_hull_raw=20 * HULL_SCALE,
    )
    reg.create_fleet(
        fleet_id="fl_red",
        owner_account=player,
        ships=(red_ship,),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    with pytest.raises(FleetHullTooDamagedError):
        reg.depart_fleet(
            fleet_id="fl_red",
            destination_port_id="port_b",
            sea_chart=chart,
            current_tick=20,
            port_min_stay_ticks=PORT_MIN_STAY_TICKS,
            min_voyage_ticks=MIN_VOYAGE_TICKS,
            hull_config=cfg,
        )


def test_piecewise_continuous_repair_hours_ticks_and_anti_split_equivalence() -> None:
    """驗證連續三段積分工期關鍵值、防拆單嚴格可加性、船塢效率倍率與停塢照付水手日薪。"""
    cfg = HullRepairConfig()
    assert compute_repair_hours(_pct(70), _pct(100), cfg) == Fraction(15, 1)
    assert compute_repair_hours(_pct(60), _pct(100), cfg) == Fraction(20, 1)
    assert compute_repair_hours(_pct(40), _pct(100), cfg) == Fraction(100, 1)
    assert compute_repair_hours(_pct(30), _pct(100), cfg) == Fraction(140, 1)
    assert compute_repair_hours(_pct(20), _pct(100), cfg) == Fraction(180, 1)
    assert compute_repair_hours(_pct(10), _pct(100), cfg) == Fraction(240, 1)

    # 嚴格防拆單：任意分段積分總和與一次修到底精確相等
    chains = (
        (_pct(10), _pct(25), _pct(65), _pct(100)),
        (_pct(15), _pct(20), _pct(60), _pct(100)),
        (_pct(12), _pct(47), _pct(83), _pct(100)),
        (_pct(175, 1000), _pct(533, 1000), _pct(911, 1000)),
    )
    for chain in chains:
        total_single = compute_repair_hours(chain[0], chain[-1], cfg)
        split_sum = sum(
            (
                compute_repair_hours(chain[i], chain[i + 1], cfg)
                for i in range(len(chain) - 1)
            ),
            Fraction(0, 1),
        )
        assert split_sum == total_single

    # 船塢效率 2.0x 時工時減半並向上取整 tick
    half_h = compute_repair_hours(
        _pct(70), _pct(100), cfg, dockyard_speed_multiplier=Fraction(2, 1)
    )
    assert half_h == Fraction(15, 2)
    assert compute_repair_ticks(half_h, ticks_per_day=TICKS_PER_DAY) == 8

    # 進塢工期與停泊下限取 max；停塢期間水手日薪照常於每日第末 tick 扣除
    bundle = _cached_custom_bundle()
    built = build_world_from_data(bundle, seed_override=1)
    mgr = built.hull_repair_manager
    assert mgr is not None
    player_acct = AccountId(AccountType.PLAYER, "captain_wage_check")
    built.ledger.register_account(player_acct, Money.from_whole(20000, MONEY_SCALE))
    dock_port = built.world.list_city_ids()[0]
    st = built.ship_types["shachuan"]
    # 30% -> 100% 須 140 ticks (~5.83 天)；停塢修 140h 期間仍照常扣水手薪
    sh_damaged = Ship(
        "s_wage_test",
        st,
        hull_scale=cfg.hull_scale,
        current_hull_raw=int(Fraction(30, 100) * st.max_hull * cfg.hull_scale),
    )
    fl = built.world.fleet_registry.create_fleet(
        fleet_id="fl_player_wage",
        owner_account=player_acct,
        ships=(sh_damaged,),
        port_id=dock_port,
        sea_chart=built.sea_chart,
        arrived_tick=0,
    )
    bal_before_repair = built.ledger.balance_of(player_acct).raw
    rcpt = built.world.player_repair_fleet(fleet_id=fl.fleet_id)
    assert rcpt.repair_complete_tick == 140
    assert fl.earliest_departure_tick(PORT_MIN_STAY_TICKS) == 140
    repair_paid = rcpt.net_paid_cost.raw
    assert built.ledger.balance_of(player_acct).raw == bal_before_repair - repair_paid

    rep_day1 = built.world.advance_day()
    assert rep_day1.settlement.money_conservation.imbalance.raw == 0
    crew_entries = [
        e
        for e in built.ledger.entries
        if e.round_index == 1
        and e.category is MoneyFlowCategory.CREW_WAGE
        and e.from_account == player_acct
    ]
    expected_day_wage = Money.from_fraction(
        fl.crew_wage_per_day, MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
    ).raw
    assert sum(e.amount.raw for e in crew_entries) == expected_day_wage


def test_ship_repair_money_flow_dockyard_wallet_four_way_splits_and_self_repair() -> None:
    """驗證 SHIP_REPAIR 獨立船塢錢包 100% 入帳、零貿易稅、四方拆帳進位守恆與自營船塢零冗餘轉帳。"""
    chart, ledger, reg, mgr, specs, player, dockyard, city_a, gov = (
        _build_two_port_repair_sandbox(player_cash_whole=50000)
    )
    assert ledger.balance_of(dockyard).raw == 0

    direct_cost = compute_ship_repair_cost(
        _pct(70),
        _pct(100),
        specs["guangchuan"],
        mgr.config,
        dockyard_price_multiplier=Fraction(1, 1),
        money_scale=MONEY_SCALE,
    )
    assert direct_cost == Money.from_whole(1500, MONEY_SCALE)

    # 預設 100% 流向獨立 DOCKYARD 錢包，不課貿易稅
    sh = Ship(
        "s_fee",
        specs["guangchuan"],  # base_price = 25000; 20% = 5000 滿修費; 傷 30% -> 1500 元
        hull_scale=HULL_SCALE,
        current_hull_raw=int(Fraction(70, 100) * specs["guangchuan"].max_hull * HULL_SCALE),
    )
    fl = reg.create_fleet(
        fleet_id="fl_fee",
        owner_account=player,
        ships=(sh,),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    rcpt = mgr.execute_repair(
        fl,
        "port_a",
        ledger=ledger,
        round_index=1,
        current_tick=1,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        target_ratio=Fraction(1, 1),
        trigger_kind=RepairTriggerKind.MANUAL,
        expense_nature=ExpenseNature.ACTIVE,
    )
    assert rcpt.net_paid_cost == Money.from_whole(1500, MONEY_SCALE)
    assert ledger.balance_of(dockyard) == Money.from_whole(1500, MONEY_SCALE)
    assert ledger.balance_of(gov).raw == 0
    assert ledger.balance_of(city_a) == Money.from_whole(50000, MONEY_SCALE)
    assert not any(
        e.category is MoneyFlowCategory.TRADE_TAX for e in ledger.entries
    )
    assert ledger.verify_conservation().imbalance.raw == 0

    # 四方複雜比例拆帳＋不可整除金額尾數守恆（合計必須嚴格等於總費）
    split_sy = PortShipyard(
        port_id="port_split",
        owner_account=dockyard,
        city_account=city_a,
        gov_account=gov,
        price_multiplier=Fraction(1, 1),
        speed_multiplier=Fraction(1, 1),
        city_share=Fraction(3, 10),
        gov_share=Fraction(1, 3),
        mars_share=Fraction(1, 6),
        dockyard_share=Fraction(1, 5),
    )
    odd_cost = Money(raw=10037, scale=MONEY_SCALE)  # 100.37 元
    transfers = compute_revenue_split_transfers(odd_cost, split_sy)
    assert sum(m.raw for _, m in transfers) == odd_cost.raw
    assert MARS_POOL_ACCOUNT in {a for a, _ in transfers}

    # 業主自營船塢（fleet.owner_account == shipyard.owner_account）：不發自我轉帳但正常恢復耐久與鎖工期
    cfg = HullRepairConfig()
    self_mgr = HullRepairManager(
        config=cfg,
        shipyards_by_port={
            "port_a": PortShipyard(
                port_id="port_a",
                owner_account=player,
                city_account=city_a,
                gov_account=gov,
                price_multiplier=Fraction(1, 1),
                speed_multiplier=Fraction(1, 1),
                city_share=Fraction(0, 1),
                gov_share=Fraction(0, 1),
                mars_share=Fraction(0, 1),
                dockyard_share=Fraction(1, 1),
            )
        },
        ticks_per_day=TICKS_PER_DAY,
        money_scale=MONEY_SCALE,
    )
    sh_self = Ship(
        "s_self",
        specs["fuchuan"],
        hull_scale=HULL_SCALE,
        current_hull_raw=60 * HULL_SCALE,
    )
    fl_self = reg.create_fleet(
        fleet_id="fl_self",
        owner_account=player,
        ships=(sh_self,),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    entries_before = len(ledger.entries)
    self_rcpt = self_mgr.execute_repair(
        fl_self,
        "port_a",
        ledger=ledger,
        round_index=1,
        current_tick=5,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        target_ratio=Fraction(1, 1),
        trigger_kind=RepairTriggerKind.MANUAL,
        expense_nature=ExpenseNature.ACTIVE,
    )
    assert len(ledger.entries) == entries_before
    assert self_rcpt.revenue_transfers == ()
    assert fl_self.ships[0].hull_ratio == Fraction(1, 1)
    assert fl_self.repair_complete_tick == 25  # 60% -> 100% = 20h, 5 + 20 = 25


def test_manual_player_vs_auto_route_vs_tramp_ai_and_40pct_emergency_boundaries() -> None:
    """驗證手動不自動扣款/透支、AutoRoute 先賣再修再買與自訂門檻、散商 AI 周轉金暫緩與 40% 紅線掛帳。"""
    bundle = _cached_custom_bundle()
    built = build_world_from_data(bundle, seed_override=7)
    mgr = built.hull_repair_manager
    assert mgr is not None
    cfg = mgr.config

    ports = built.world.list_city_ids()
    p0, p1 = ports[0], ports[1]
    player_acct = AccountId(AccountType.PLAYER, "manual_vs_auto")
    built.ledger.register_account(player_acct, Money.from_whole(300, MONEY_SCALE))

    st_big = built.ship_types["guangchuan"]
    fl_manual = built.world.fleet_registry.create_fleet(
        fleet_id="fl_player_manual",
        owner_account=player_acct,
        ships=(
            Ship(
                "sh_player_red",
                st_big,
                hull_scale=cfg.hull_scale,
                current_hull_raw=int(Fraction(15, 100) * st_big.max_hull * cfg.hull_scale),
            ),
        ),
        port_id=p0,
        sea_chart=built.sea_chart,
        arrived_tick=0,
    )

    # 黃燈手動船隊（55%）：推進時鐘也絕不自動修船，且支援玩家主動指定部分修復目標（例如修至 80%）
    yellow_acct = AccountId(AccountType.PLAYER, "manual_yellow_captain")
    built.ledger.register_account(yellow_acct, Money.from_whole(50000, MONEY_SCALE))
    st_small = built.ship_types["fuchuan"]
    fl_manual_yellow = built.world.fleet_registry.create_fleet(
        fleet_id="fl_player_manual_yellow",
        owner_account=yellow_acct,
        ships=(
            Ship(
                "sh_player_yellow",
                st_small,
                hull_scale=cfg.hull_scale,
                current_hull_raw=int(Fraction(55, 100) * st_small.max_hull * cfg.hull_scale),
            ),
        ),
        port_id=p0,
        sea_chart=built.sea_chart,
        arrived_tick=0,
    )

    # 1. 手動玩家船隊絕不因推進時鐘而自動修船或自動透支
    built.world.advance_tick()
    assert not fl_manual.is_repairing(built.world.current_tick)
    assert built.ledger.balance_of(player_acct) == Money.from_whole(300, MONEY_SCALE)
    assert not fl_manual_yellow.is_repairing(built.world.current_tick)
    assert fl_manual_yellow.ships[0].hull_ratio == Fraction(55, 100)

    # 手動指定部分修復（55% -> 80%）
    part_rcpt = built.world.player_repair_fleet(
        fleet_id=fl_manual_yellow.fleet_id, target_ratio=Fraction(4, 5)
    )
    assert part_rcpt.trigger_kind is RepairTriggerKind.MANUAL
    assert fl_manual_yellow.ships[0].hull_ratio == Fraction(4, 5)

    # 錢不夠連修到 100% 或 40% 時：手動常規修船拒絕透支，僅允許手動緊急修至 40%
    with pytest.raises(InsufficientFundsError):
        built.world.player_repair_fleet(fleet_id=fl_manual.fleet_id)
    assert fl_manual.ships[0].hull_ratio == Fraction(15, 100)

    q = built.world.quote_fleet_repair(fleet_id=fl_manual.fleet_id, target_ratio=Fraction(4, 10))
    assert q.total_cost > Money.from_whole(300, MONEY_SCALE)
    em_rcpt = built.world.player_emergency_repair_fleet(fleet_id=fl_manual.fleet_id)
    assert em_rcpt.trigger_kind.name == "MANUAL_EMERGENCY"
    assert em_rcpt.passive_credit_used.raw > 0
    assert fl_manual.ships[0].hull_ratio == cfg.emergency_repair_target_ratio
    # 已脫離紅線（> 20%）後不可再次呼叫緊急賒帳 API
    with pytest.raises(ValueError):
        built.world.player_emergency_repair_fleet(fleet_id=fl_manual.fleet_id)

    # 2. PlayerAutoRoute：靠港「先賣貨 → 檢查自訂門檻自動維修 → 出塢再買貨」
    rich_player = AccountId(AccountType.PLAYER, "auto_route_captain")
    built.ledger.register_account(rich_player, Money.from_whole(60000, MONEY_SCALE))
    fl_auto = built.world.fleet_registry.create_fleet(
        fleet_id="fl_player_auto",
        owner_account=rich_player,
        ships=(
            Ship(
                "sh_auto",
                st_small,
                hull_scale=cfg.hull_scale,
                current_hull_raw=int(Fraction(65, 100) * st_small.max_hull * cfg.hull_scale),
            ),
        ),
        port_id=p0,
        sea_chart=built.sea_chart,
        arrived_tick=built.world.current_tick,
    )
    world_qty_scale = built.world.config.qty_scale
    market_p0 = built.world.get_city(p0).market
    buy_good = next(
        g
        for g in market_p0.city_warehouse.list_goods()
        if market_p0.max_buyable_quantity(g).raw >= 20 * world_qty_scale
    )
    built.world.player_buy_for_fleet(
        fleet_id=fl_auto.fleet_id,
        good_id=buy_good,
        quantity=Quantity.from_whole(10, world_qty_scale),
    )
    auto_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                p0,
                (
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id=buy_good,
                        quantity=Quantity.from_whole(10, world_qty_scale),
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id=buy_good,
                        quantity=Quantity.from_whole(10, world_qty_scale),
                    ),
                ),
            ),
            AutoRouteStop(p1, ()),
        ),
        sea_chart=built.sea_chart,
        auto_repair_enabled=True,
        auto_repair_threshold_ratio=Fraction(7, 10),
        auto_repair_target_ratio=Fraction(9, 10),
    )
    recs, next_port = execute_player_auto_route_at_port(
        fleet=fl_auto,
        auto_route=auto_route,
        market=market_p0,
        player_warehouse=None,
        ledger=built.ledger,
        round_index=built.world.active_round_index,
        current_tick=built.world.current_tick,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces=built.world.config.per_good_cargo_spaces,
        default_good_cargo_space=built.world.config.default_good_cargo_space,
        hull_repair_manager=mgr,
    )
    assert next_port is None
    assert len(recs) == 1 and recs[0].action_type is AutoRouteActionType.SELL_TO_MARKET
    assert fl_auto.cargo_hold.quantity_of(buy_good).raw == 0
    assert fl_auto.is_repairing(built.world.current_tick)
    assert fl_auto.ships[0].hull_ratio == Fraction(9, 10)
    # 出塢時刻一到才可執行買貨並取得下一站
    done_tick = fl_auto.repair_complete_tick
    recs2, next_port2 = execute_player_auto_route_at_port(
        fleet=fl_auto,
        auto_route=auto_route,
        market=market_p0,
        player_warehouse=None,
        ledger=built.ledger,
        round_index=built.world.active_round_index,
        current_tick=done_tick,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces=built.world.config.per_good_cargo_spaces,
        default_good_cargo_space=built.world.config.default_good_cargo_space,
        hull_repair_manager=mgr,
    )
    assert len(recs2) == 1 and recs2[0].action_type is AutoRouteActionType.BUY_FROM_MARKET
    assert fl_auto.cargo_hold.quantity_of(buy_good) == Quantity.from_whole(10, world_qty_scale)
    assert next_port2 == p1

    # 3. 散商 AI：常規保養受 2500 元周轉金保護暫緩，紅線則清倉並不足現金時被動掛帳保底 40%
    low_cash_built = build_world_from_data(
        bundle,
        initial_trader_cash_override=Fraction(2600, 1),
        seed_override=11,
    )
    lmgr = low_cash_built.hull_repair_manager
    assert lmgr is not None
    t_fleets = [
        fl
        for fl in low_cash_built.world.fleet_registry.list_fleets()
        if fl.owner_account.account_type is AccountType.TRADER
    ]
    tr_fl = next(fl for fl in t_fleets if len(fl.ships) == 1 and fl.current_port_id is not None)
    assert tr_fl.current_port_id is not None
    st_tr = tr_fl.ships[0].ship_type
    tr_fl.replace_ships(
        (
            tr_fl.ships[0].with_hull_raw(
                int(Fraction(65, 100) * st_tr.max_hull * lmgr.config.hull_scale)
            ),
        )
    )
    res_def = lmgr.try_auto_repair_fleet(
        tr_fl,
        tr_fl.current_port_id,
        ledger=low_cash_built.ledger,
        round_index=1,
        current_tick=1,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        allow_negative_buy=False,
    )
    assert res_def is None
    assert lmgr.telemetry.routine_repair_deferred_low_cash == 1
    assert tr_fl.ships[0].hull_ratio == Fraction(65, 100)

    # 換另名極貧散商（現金 200 元）持 15% 紅線船且帶貨進港 -> 先於本港清倉再以 PASSIVE 掛帳保底修至 40%
    broke_built = build_world_from_data(
        bundle,
        initial_trader_cash_override=Fraction(200, 1),
        seed_override=13,
    )
    bmgr = broke_built.hull_repair_manager
    assert bmgr is not None
    b_fl = next(
        fl
        for fl in broke_built.world.fleet_registry.list_fleets()
        if fl.owner_account.account_type is AccountType.TRADER
        and fl.current_port_id is not None
    )
    assert b_fl.current_port_id is not None
    b_port = b_fl.current_port_id
    broke_qty_scale = broke_built.world.config.qty_scale
    b_market = broke_built.world.get_city(b_port).market
    liqui_gid = next(
        g
        for g in b_market.city_warehouse.list_goods()
        if b_market.max_buyable_quantity(g).raw >= broke_qty_scale
        and (
            b_market.quote_buy(g, Quantity.from_whole(1, broke_qty_scale)).trade_amount
            + b_market.quote_buy(g, Quantity.from_whole(1, broke_qty_scale)).tax_amount
        )
        <= Money.from_whole(150, MONEY_SCALE)
    )
    fleet_buy_from_market(
        fleet=b_fl,
        market=b_market,
        round_index=1,
        current_tick=1,
        good_id=liqui_gid,
        quantity=Quantity.from_whole(1, broke_qty_scale),
        default_good_cargo_space=DEFAULT_CARGO_SPACE,
    )
    assert b_fl.cargo_hold.quantity_of(liqui_gid).raw > 0
    guang_spec = broke_built.ship_types["guangchuan"]
    b_fl.replace_ships(
        (
            Ship(
                "sh_broke_emergency",
                guang_spec,
                hull_scale=bmgr.config.hull_scale,
                current_hull_raw=int(Fraction(15, 100) * guang_spec.max_hull * bmgr.config.hull_scale),
            ),
        )
    )
    broke_built.trader_ai._initial_stagger_initialized = True
    broke_built.trader_ai._initial_start_tick.clear()
    broke_built.trader_ai.handle_docked_trader_fleet(
        broke_built.world,
        b_fl,
        b_port,
        current_tick=1,
    )
    assert b_fl.cargo_hold.quantity_of(liqui_gid).raw == 0
    assert b_fl.ships[0].hull_ratio == bmgr.config.emergency_repair_target_ratio
    assert b_fl.is_repairing(1)
    assert bmgr.telemetry.emergency_credit_repair_events == 1
    assert bmgr.telemetry.emergency_credit_total_raw > 0
    assert broke_built.ledger.balance_of(b_fl.owner_account).raw < 0
    assert broke_built.ledger.verify_conservation().imbalance.raw == 0


def test_multi_ship_fleet_repair_sync_and_split_merge_anti_exploit_locks() -> None:
    """驗證多船同隊進塢同步修滿（費用加總、工期取 max）、維修中禁出航/拆併及合併取 max 防重置冷卻。"""
    chart, ledger, reg, mgr, specs, player, dockyard, _, _ = _build_two_port_repair_sandbox(
        player_cash_whole=100000
    )
    sh1 = Ship(
        "s_mix_1",
        specs["fuchuan"],  # base=3500; full=700; 傷 45% -> 315 元; 5%黃(20h)+40%綠(20h) = 40h
        hull_scale=HULL_SCALE,
        current_hull_raw=55 * HULL_SCALE,
    )
    sh2 = Ship(
        "s_mix_2",
        specs["niaochuan"],  # max_hull=500, base=18000; full=3600; 傷 10% -> 360 元; 10%綠 = 5h
        hull_scale=HULL_SCALE,
        current_hull_raw=450 * HULL_SCALE,
    )
    fl = reg.create_fleet(
        fleet_id="fl_two",
        owner_account=player,
        ships=(sh1, sh2),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=0,
    )
    sh_other = Ship("s_other", specs["fuchuan"], hull_scale=HULL_SCALE)
    reg.create_fleet(
        fleet_id="fl_other",
        owner_account=player,
        ships=(sh_other,),
        port_id="port_a",
        sea_chart=chart,
        arrived_tick=1,
    )

    rcpt = mgr.execute_repair(
        fl,
        "port_a",
        ledger=ledger,
        round_index=1,
        current_tick=5,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        target_ratio=Fraction(1, 1),
        trigger_kind=RepairTriggerKind.MANUAL,
        expense_nature=ExpenseNature.ACTIVE,
    )
    assert rcpt.repaired_ship_count == 2
    assert rcpt.net_paid_cost == Money.from_whole(315 + 360, MONEY_SCALE)
    assert ledger.balance_of(dockyard) == Money.from_whole(675, MONEY_SCALE)
    assert all(s.hull_ratio == Fraction(1, 1) for s in fl.ships)
    # 最長工期 = 40 ticks（5 + 40 = 45）；sh2 只有 5 ticks（不取加總、取 max）
    assert rcpt.repair_complete_tick == 45
    assert fl.earliest_departure_tick(PORT_MIN_STAY_TICKS) == 45

    # 維修期間（tick 20 < 45）嚴禁出航、分隊、併隊
    with pytest.raises(FleetRepairInProgressError):
        reg.depart_fleet(
            fleet_id="fl_two",
            destination_port_id="port_b",
            sea_chart=chart,
            current_tick=20,
            port_min_stay_ticks=PORT_MIN_STAY_TICKS,
            min_voyage_ticks=MIN_VOYAGE_TICKS,
            hull_config=mgr.config,
        )
    with pytest.raises(FleetRepairInProgressError):
        reg.split_fleet(
            source_fleet_id="fl_two",
            new_fleet_id="fl_split",
            moved_ship_ids=("s_mix_2",),
            default_good_cargo_space=DEFAULT_CARGO_SPACE,
            current_tick=20,
        )
    with pytest.raises(FleetRepairInProgressError):
        reg.merge_fleets(
            target_fleet_id="fl_other",
            source_fleet_id="fl_two",
            current_tick=20,
            port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        )

    # 出塢（tick 45）後合併兩隊：合併後可離港時刻仍須保底取 max(45) 防重置冷卻
    merged = reg.merge_fleets(
        target_fleet_id="fl_other",
        source_fleet_id="fl_two",
        current_tick=45,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
    )
    assert merged.repair_complete_tick == 45
    assert merged.earliest_departure_tick(PORT_MIN_STAY_TICKS) == 45


def test_l2_advisor_mandate_circuit_breaker_exclusion_and_phase_profiling_timing() -> None:
    """驗證近 60 天營運淨利納入修船費、L2 顧問／班輪熔斷排除停塢工期，以及獨立計時 tick_hull_wear_and_repair。"""
    bundle = _cached_custom_bundle()
    built = build_world_from_data(bundle, seed_override=42)
    built.world.enable_phase_profiling()
    ai = built.trader_ai

    # 1. 近 60 天營運淨利扣減 SHIP_REPAIR
    trader_acct = sorted(built.trader_accounts.values())[0]
    dock_acct = next(iter(built.dockyard_accounts.values()))
    ai._advance_recent_operating_net_by_trader(built.world)
    built.ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.SHIP_REPAIR,
            from_account=trader_acct,
            to_account=dock_acct,
            amount=Money.from_whole(500, MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_operating_net_repair_deduction",
        ),
    )
    net_deltas = ai._advance_recent_operating_net_by_trader(built.world)
    assert net_deltas[trader_acct] == -Money.from_whole(500, MONEY_SCALE).raw

    # 2. 跑 3 天啟用 profiling，驗證 tick_hull_wear_and_repair 獨立入帳（不混入 tick_voyage）
    for _ in range(3):
        built.world.advance_day()
    snap = built.world.phase_timings_snapshot()
    assert "tick_hull_wear_and_repair" in snap
    assert snap["tick_hull_wear_and_repair"] > 0.0

    # 3. 班輪熔斷排除停塢維修工期（dock_anchor_tick = max(arrived_tick, repair_complete_tick)）
    ai.initialize_advisor_mandates(built.world, current_tick=built.world.current_tick)
    liner_fl = next(
        fl
        for fl in built.world.fleet_registry.list_fleets()
        if fl.owner_account.account_type is AccountType.TRADER
        and fl.current_port_id is not None
        and fl.fleet_id in ai._mandates
        and ai._mandates[fl.fleet_id].role is not MandateRole.OPPORTUNIST_ROAMER
    )
    assert liner_fl.current_port_id is not None
    prev_streak = ai._liner_unprofitable_streak.get(liner_fl.fleet_id, 0)
    repair_done = built.world.current_tick - 1
    liner_fl.set_dock_timing_state(
        arrived_tick=0,
        repair_complete_tick=repair_done,
        min_depart_tick_floor=repair_done,
    )
    tripped, _ = ai._record_liner_failure_and_maybe_replan(
        world=built.world,
        fleet=liner_fl,
        port_id=liner_fl.current_port_id,
        current_tick=built.world.current_tick,
    )
    assert not tripped
    assert ai._liner_unprofitable_streak.get(liner_fl.fleet_id, 0) == prev_streak


def test_scorecard_l4b_metrics_and_legacy_na_backward_compatibility() -> None:
    """驗證 acceptance_scorecard 完整萃取第六組 14 項、第一組／第五組／附表 L4B 欄位，並對舊版 JSON 顯示 N/A。"""
    if str(REPO_ROOT) not in sys.path:
        sys.path.insert(0, str(REPO_ROOT))
    from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown

    l4b_base = {
        "days": 360,
        "total_fleets": 66,
        "funded_subrun": {
            "days": 360,
            "initial_total_crew": 924,
            "final_total_crew": 924,
            "max_money_imbalance_raw": 0,
            "full_replay_money_imbalance_raw": 0,
            "max_goods_imbalance_raw": 0,
            "crew_mismatch_count": 0,
            "zombie_fleet_count": 0,
            "max_trader_pnl_diff_raw": 0,
            "fleet_time_mismatch_count": 0,
            "ship_repair_dockyard_wallet_diff_raw": 0,
            "illegal_damaged_or_repairing_departure_count": 0,
            "ms_per_day": 510.0,
            "elapsed_seconds": 183.6,
            "peak_memory_mb": 210.0,
            "phase_timings_seconds": {
                "tick_voyage": 4.0,
                "tick_hull_wear_and_repair": 0.45,
                "tick_trader_arrival_sell": 60.0,
            },
            "phase_timings_ms_per_day": {
                "tick_voyage": 11.11,
                "tick_hull_wear_and_repair": 1.25,
                "tick_trader_arrival_sell": 166.67,
            },
            "hull_repair_telemetry": {
                "dockyard_wallet_balance_whole": 185400.0,
                "repair_spend_vs_crew_wage_pct": 14.25,
                "repair_fleet_events": 120,
                "repair_ship_events": 145,
                "routine_repair_events": 116,
                "mandatory_repair_events": 4,
                "routine_repair_deferred_low_cash": 7,
                "emergency_credit_repair_events": 2,
                "emergency_credit_total_whole": 960.0,
                "min_observed_hull_pct": 18.5,
                "final_avg_hull_pct": 87.3,
                "yellow_slowed_departures": 19,
                "extra_repair_ship_days": 86.5,
                "extra_repair_ship_days_pct": 0.36,
            },
            "archetype_summaries": {
                "regional_staple": {
                    "count": 10,
                    "ships_added": 1,
                    "ship_repair_spend_whole": 84000.0,
                    "total_net_profit_whole": 500000.0,
                    "avg_net_profit_whole": 50000.0,
                    "weakest_final_balance_whole": 32000.0,
                    "liner_trade_dispatches": 1000,
                    "roamer_trade_dispatches": 500,
                }
            },
            "ship_type_load_summaries": [
                {"ship_type_id": "fuchuan", "fleet_count": 40, "cargo_capacity": 120.0},
                {"ship_type_id": "niaochuan", "fleet_count": 26, "cargo_capacity": 360.0},
            ],
            "city_reports": [
                {
                    "city_id": "quanzhou",
                    "name_zh_tw": "泉州",
                    "pop_start": 1000,
                    "pop_end": 1200,
                    "pops_start_by_class": {"poor": 800, "middle": 100, "elite": 50, "rich": 50},
                    "pops_end_by_class": {"poor": 900, "middle": 180, "elite": 60, "rich": 60},
                    "total_beds": 1500,
                    "rice_shortage_days": 0,
                    "salt_shortage_days": 0,
                    "active_workshops": 10,
                    "mothballed_workshops": 0,
                    "built_housing_count": 2,
                    "built_workshop_count": 1,
                }
            ],
            "trader_records": [
                {
                    "trader_id": "trader_a",
                    "initial_cash_whole": 22000.0,
                    "final_balance_whole": 45000.0,
                    "net_profit_whole": 23000.0,
                    "ship_repair_spend_whole": 1500.0,
                }
            ],
        },
    }
    legacy_l4a = copy.deepcopy(l4b_base)
    legacy_sub = legacy_l4a["funded_subrun"]
    assert isinstance(legacy_sub, dict)
    legacy_sub.pop("ship_repair_dockyard_wallet_diff_raw")
    legacy_sub.pop("illegal_damaged_or_repairing_departure_count")
    legacy_sub.pop("hull_repair_telemetry")
    legacy_sub["phase_timings_seconds"].pop("tick_hull_wear_and_repair")
    legacy_sub["phase_timings_ms_per_day"].pop("tick_hull_wear_and_repair")
    legacy_sub["archetype_summaries"]["regional_staple"].pop("ship_repair_spend_whole")

    sc = extract_scorecard(baseline_json=l4b_base, compare_baseline_json=legacy_l4a)
    md = format_scorecard_markdown(sc, has_compare=True)

    assert "六、船體損耗與船塢維修（L4B）" in md
    assert "獨立船塢錢包累計吸金" in md
    assert "額外停塢佔總船日" in md
    assert "紅線掛帳急救次數" in md
    assert "本次修船總支出(元)" in md
    assert "N/A" in md
    for forbidden in ("PASS", "WARN", "FAIL"):
        assert forbidden not in md
