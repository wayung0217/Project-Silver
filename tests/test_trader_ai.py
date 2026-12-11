"""測試 L2 階段四跨城散商 AI：雙端曲線深度混裝、7A 剩貨漸進讓價與斬倉、7B 空船調度與減重機制。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.construction import (
    ConstructionRulesConfig,
    ConstructionStatus,
    HousingZoneQuota,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    CargoLotAge,
    FleetRegistry,
    FleetStatus,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
)
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType, VoyageState
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.trader_advisor import (
    FleetMandate,
    MandateRole,
    MerchantArchetype,
    TraderAdvisorConfig,
)
from silver_sim.trader_ai import (
    CityMarketIntel,
    FleetExpansionConfig,
    MarketIntelProvider,
    RealtimeMarketIntelProvider,
    TraderAIConfig,
    TrampTraderAI,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000
TEST_TICKS_PER_DAY = 24
TEST_TAX_RATE = Fraction(2, 100)


def _profile(base: int, elasticity: Fraction) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 5),
        price_ceiling=Fraction(base * 5, 2),
        elasticity=elasticity,
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _trader_ai_config(
    *,
    min_dispatch_profit: Fraction = Fraction(1, 1),
    min_dispatch_roi: Fraction = Fraction(1, 100),
    idle_recheck_ticks: int = 6,
    hop_discount_step: Fraction = Fraction(5, 100),
    min_discount_floor_ratio: Fraction = Fraction(50, 100),
    max_cargo_hops: int = 3,
    max_cargo_hold_ticks: int = 336,
) -> TraderAIConfig:
    return TraderAIConfig(
        min_dispatch_profit=min_dispatch_profit,
        min_dispatch_roi=min_dispatch_roi,
        idle_recheck_ticks=idle_recheck_ticks,
        hop_discount_step=hop_discount_step,
        min_discount_floor_ratio=min_discount_floor_ratio,
        max_cargo_hops=max_cargo_hops,
        max_cargo_hold_ticks=max_cargo_hold_ticks,
    )


def _world_config(*, port_min_stay_ticks: int = 0) -> WorldSimulationConfig:
    return WorldSimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        ticks_per_day=TEST_TICKS_PER_DAY,
        port_min_stay_ticks=port_min_stay_ticks,
        min_voyage_ticks=1,
        default_good_cargo_space=Fraction(1, 1),
    )


def _city_sim_config(
    *,
    per_capita_poor: dict[str, Fraction],
    shortage_penalties_poor: dict[str, Fraction],
) -> CitySimulationConfig:
    return CitySimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        trade_tax_rate=TEST_TAX_RATE,
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption={ResidentClass.POOR: per_capita_poor},
        necessity_shortage_penalties={ResidentClass.POOR: shortage_penalties_poor},
        consumer_good_bonuses={},
        wages_by_class={ResidentClass.POOR: Fraction(1, 1)},
        rents_by_class={ResidentClass.POOR: Fraction(1, 2)},
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction(100, 1),
            base_cap=Fraction(80, 1),
            migration_threshold=Fraction(60, 1),
            rise_step=Fraction(5, 1),
            fall_step=Fraction(2, 1),
            shortage_min_speed_ratio=Fraction(10, 100),
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=Fraction(100, 1),
            migration_threshold=Fraction(60, 1),
            leave_threshold=Fraction(30, 1),
            rich_demote_threshold=Fraction(40, 1),
            daily_upgrade_rate_cap=Fraction(10, 100),
            daily_unemployed_demote_ratio=Fraction(1, 1),
            migration_speed_per_point=Fraction(0, 1),
            unemployed_poor_migration_threshold=10,
            leave_speed_per_point=Fraction(1, 100),
            rich_demote_speed_per_point=Fraction(1, 100),
            poor_floor_vacancy_ratio=Fraction(50, 100),
        ),
    )


def _test_construction_rules(
    *,
    price_multiplier: Fraction,
    city_safety_reserve_days: Fraction = Fraction(5, 1),
) -> ConstructionRulesConfig:
    return ConstructionRulesConfig(
        city_safety_reserve_days=city_safety_reserve_days,
        buy_order_price_multiplier=price_multiplier,
        player_safety_reserve_days=Fraction(0, 1),
        city_wallet_gate_enabled=False,
        housing_buy_order_priority_rank=0,
        workshop_buy_order_priority_rank=1,
    )


def _test_housing_quota() -> HousingZoneQuota:
    return HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=200,
        city_outer_bed_capacity=200,
        initial_inner_used_beds=20,
        initial_outer_used_beds=0,
        initial_suburb_used_beds=0,
    )


def _build_city(
    *,
    city_id: str,
    ledger: Ledger,
    gov: AccountId,
    sim_cfg: CitySimulationConfig,
    price_model: FiveBandPriceModel,
    tracked_goods: tuple[str, ...],
    specialty_goods: frozenset[str],
    initial_stocks_whole: dict[str, int],
    poor_pop: int,
    workshops: tuple[tuple[str, str, int], ...] = (),
    construction_rules: ConstructionRulesConfig | None = None,
    housing_zone_quota: HousingZoneQuota | None = None,
) -> SingleCitySimulation:
    """建立測試用單城模擬（workshops 元素為 (ws_id, output_good_id, output_whole)）。"""
    c_acct = AccountId(AccountType.CITY, city_id)
    ledger.register_account(c_acct, Money.zero(TEST_MONEY_SCALE))
    wh_reg = WarehouseRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    wid = WarehouseId(WarehouseOwnerType.CITY, city_id, city_id)
    wh = wh_reg.create_warehouse(wid)
    for gid in tracked_goods:
        whole = initial_stocks_whole.get(gid, 0)
        if whole > 0:
            wh.initialize_cold_start(
                gid,
                Quantity.from_whole(whole, TEST_QTY_SCALE),
                Money.from_whole(10, TEST_MONEY_SCALE),
            )
    ws_count = len(workshops)
    workers_each = poor_pop // ws_count if ws_count > 0 else 0
    ws_objs = tuple(
        WorkshopState(
            workshop_id=ws_id,
            owner_account=c_acct,
            warehouse_id=wid,
            worker_class=ResidentClass.POOR,
            active_workers=workers_each,
            max_workers=max(1, workers_each),
            is_mothballed=False,
            output_good_id=out_gid,
            full_output_qty=Quantity.from_whole(out_whole, TEST_QTY_SCALE),
        )
        for ws_id, out_gid, out_whole in workshops
    )
    return SingleCitySimulation(
        city_id=city_id,
        config=sim_cfg,
        price_model=price_model,
        tracked_goods=tracked_goods,
        specialty_goods=specialty_goods,
        initial_populations={ResidentClass.POOR: poor_pop},
        initial_satisfactions={ResidentClass.POOR: Fraction(70, 1)},
        housing_buildings=(
            HousingBuildingSpec(
                f"h_{city_id}", c_acct, beds=max(poor_pop * 2, 10), location_score=100
            ),
        ),
        workshops=ws_objs,
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=wh,
        housing_zone_quota=housing_zone_quota,
        construction_rules=construction_rules,
    )


def test_luxury_market_depth_limit_and_staple_cargo_mix() -> None:
    """高彈性珠寶按市場深度精準停於 q* 不自砸虧損，餘艙順載低彈性糧食並雙雙獲利。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 4)),
            "jewelry": _profile(100, Fraction(2, 1)),
        }
    )
    cfg_a = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1), "jewelry": Fraction(1, 10)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cfg_b = _city_sim_config(
        per_capita_poor={"grain": Fraction(2, 1), "jewelry": Fraction(1, 10)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_a,
            price_model=model,
            tracked_goods=("grain", "jewelry"),
            specialty_goods=frozenset({"grain", "jewelry"}),
            initial_stocks_whole={"grain": 600, "jewelry": 60},
            poor_pop=10,
            workshops=(
                ("ws_grain", "grain", 20),
                ("ws_jewel", "jewelry", 2),
            ),
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_b,
            price_model=model,
            tracked_goods=("grain", "jewelry"),
            specialty_goods=frozenset(),
            initial_stocks_whole={},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(200, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_t1",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(config=_trader_ai_config())
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # Tick 1：應同時裝載適量珠寶（不滿艙塞爆）與大宗糧食並起航往 port_b
    world.advance_tick()
    assert fleet.status is FleetStatus.SAILING
    jewel_loaded = fleet.cargo_hold.quantity_of("jewelry")
    grain_loaded = fleet.cargo_hold.quantity_of("grain")
    assert jewel_loaded.raw > 0
    assert jewel_loaded < Quantity.from_whole(30, TEST_QTY_SCALE)
    assert grain_loaded > Quantity.from_whole(150, TEST_QTY_SCALE)
    assert (jewel_loaded + grain_loaded) <= Quantity.from_whole(200, TEST_QTY_SCALE)

    # Tick 2：航行中（距離 4 / 航速 2 = 2 tick）
    evals_after_depart = ai.telemetry.decision_evaluations
    world.advance_tick()
    assert fleet.status is FleetStatus.SAILING
    assert ai.telemetry.decision_evaluations == evals_after_depart

    # Tick 3：靠港 port_b 並全部賣出獲利
    bal_before_arrival = ledger.balance_of(trader)
    world.advance_tick()
    # 確認兩項商品賣出實收總和大於各自進貨成本
    sold_proceeds = ledger.balance_of(trader) - bal_before_arrival
    # 注：若靠港賣清後又立即反向評估（應無利可圖而觸發 7B 或怠速），確認進 port_b 前貨艙的賣出至少在帳本可驗
    market_sells = [
        e
        for e in ledger.entries
        if e.category is MoneyFlowCategory.MARKET_TRADE
        and e.to_account == trader
    ]
    sell_jewel = sum(e.amount.raw for e in market_sells if e.memo == "sell:jewelry")
    sell_grain = sum(e.amount.raw for e in market_sells if e.memo == "sell:grain")
    sell_taxes = sum(
        e.amount.raw
        for e in ledger.entries
        if e.category is MoneyFlowCategory.TRADE_TAX
        and e.from_account == trader
        and "sell_tax:" in e.memo
    )
    buy_jewel = sum(
        e.amount.raw
        for e in ledger.entries
        if e.category is MoneyFlowCategory.MARKET_TRADE
        and e.from_account == trader
        and e.memo == "buy:jewelry"
    )
    buy_grain = sum(
        e.amount.raw
        for e in ledger.entries
        if e.category is MoneyFlowCategory.MARKET_TRADE
        and e.from_account == trader
        and e.memo == "buy:grain"
    )
    buy_taxes = sum(
        e.amount.raw
        for e in ledger.entries
        if e.category is MoneyFlowCategory.TRADE_TAX
        and e.from_account == trader
        and "buy_tax:" in e.memo
    )
    assert sold_proceeds.raw > 0 or (sell_jewel + sell_grain > buy_jewel + buy_grain)
    assert sell_jewel > buy_jewel
    assert sell_grain > buy_grain
    assert (sell_jewel + sell_grain - sell_taxes) > (
        buy_jewel + buy_grain + buy_taxes
    )

    # 推進至滿日結算，驗證雙重守恆零誤差
    for _ in range(TEST_TICKS_PER_DAY - 3):
        world.advance_tick()
    assert ledger.verify_conservation().imbalance.raw == 0


def test_minimum_dispatch_threshold_decoupled_from_fixed_crew_wages() -> None:
    """即使固定船員日薪高於單趟預期淨利，仍不得攔阻薄利必需品出航。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(10000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 4))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 5},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="heavy_crew_ship",
        speed_cells_per_tick=Fraction(1, 1),
        cargo_capacity=Fraction(40, 1),
        crew_wage_per_day=Fraction(2000, 1),  # 遠高於 40 糧單趟淨利（約 300）
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_wage",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(
        config=_trader_ai_config(
            min_dispatch_profit=Fraction(5, 1),
            min_dispatch_roi=Fraction(1, 100),
        )
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    world.advance_tick()
    assert fleet.status is FleetStatus.SAILING
    assert ai.telemetry.trade_dispatches == 1


def test_quick_reject_and_zero_scan_while_sailing() -> None:
    """驗證 2 次乘法快篩有生效，且航行期間完全不掃描市場。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(10, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(10000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 4)),
            "timber": _profile(20, Fraction(1, 2)),
        }
    )
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1), "timber": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "timber"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 400, "timber": 100},  # timber 缺口不在 port_b
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "timber"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 0, "timber": 500},  # port_b 缺 grain 但過剩 timber
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="sloops",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(10, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f1",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(config=_trader_ai_config())
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # Tick 1：評分決定出航並過濾掉 timber（快篩跳過）
    world.advance_tick()
    assert fleet.status is FleetStatus.SAILING
    assert ai.telemetry.quick_reject_skips >= 1
    evals_t1 = ai.telemetry.decision_evaluations
    rejects_t1 = ai.telemetry.quick_reject_skips

    # Ticks 2..5（總距 10 / 速度 2 = 5 tick，於 Tick 6 才抵港）：航行中不得新增任何市場掃描
    for _ in range(4):
        world.advance_tick()
        assert fleet.status is FleetStatus.SAILING
        assert ai.telemetry.decision_evaluations == evals_t1
        assert ai.telemetry.quick_reject_skips == rejects_t1


def test_two_ship_race_partial_break_even_sell_and_leftover_routing() -> None:
    """兩船同購後競速到港：先到船吃滿市場壓價，後到船依 100% 成本賣出保本量、剩貨轉運下港。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
            SeaNode("port_c", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "port_b", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_b", "port_c", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_a", "port_c", Fraction(10, 1)),
        ),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    t1 = AccountId(AccountType.TRADER, "trader_1")
    t2 = AccountId(AccountType.TRADER, "trader_2")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(t1, Money.from_whole(10000, TEST_MONEY_SCALE))
    ledger.register_account(t2, Money.from_whole(10000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"tools": _profile(40, Fraction(1, 1))})
    cfg = _city_sim_config(
        per_capita_poor={"tools": Fraction(1, 1)},
        shortage_penalties_poor={"tools": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("tools",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"tools": 250},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("tools",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"tools": 10},
            poor_pop=10,
        ),
        "port_c": _build_city(
            city_id="port_c",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("tools",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"tools": 0},  # port_c 嚴重缺 tools，準備承接剩貨分流
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="brig",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(80, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f1 = fleets.create_fleet(
        "f1_early",
        owner_account=t1,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    f2 = fleets.create_fleet(
        "f2_late",
        owner_account=t2,
        port_id="port_a",
        ships=(Ship("s2", ship_spec),),
        sea_chart=chart,
    )
    # 預先於進場前讓 f1 先在相對低價買 60、f2 隨後在較高價買 80，使 f2 成本明顯高於 f1
    fleet_buy_from_market(
        fleet=f1,
        market=cities["port_a"].market,
        round_index=1,
        current_tick=0,
        good_id="tools",
        quantity=Quantity.from_whole(60, TEST_QTY_SCALE),
        default_good_cargo_space=Fraction(1, 1),
    )
    fleet_buy_from_market(
        fleet=f2,
        market=cities["port_a"].market,
        round_index=1,
        current_tick=0,
        good_id="tools",
        quantity=Quantity.from_whole(80, TEST_QTY_SCALE),
        default_good_cargo_space=Fraction(1, 1),
    )
    f2_cost_per_unit = f2.cargo_hold.avg_unit_cost_of("tools")
    # f2 在 port_a 已買於較高段位（庫存 190 -> 110），再以相同 2 tick 航距同時出發搶 port_b
    fleets.depart_fleet(
        fleet_id="f1_early",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=0,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
    )
    fleets.depart_fleet(
        fleet_id="f2_late",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=0,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
    )

    ai = TrampTraderAI(config=_trader_ai_config())
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # Tick 1：抵達 port_b（距 2 / 速 2 = 1 tick）
    # f1_early 先排進港，賣清 60 tools，使 port_b 庫存升至 70；
    # 接著 f2_late 處理靠港時應只賣出仍 >= 100% 成本的保本量，剩貨留在船艙，
    # 並納入 port_b -> port_c 評分開往 port_c 賣給更高出價的 port_c！
    world.advance_tick()
    f2_leftover_at_b = f2.cargo_hold.quantity_of("tools")
    assert Quantity.zero(TEST_QTY_SCALE) < f2_leftover_at_b < Quantity.from_whole(
        80, TEST_QTY_SCALE
    )
    assert f2.status is FleetStatus.SAILING
    assert f2.voyage is not None
    assert f2.voyage.route.destination_port_id == "port_c"
    lot_age = f2.cargo_hold.lot_age_of("tools")
    assert lot_age is not None
    assert lot_age.hops_held == 1

    # 檢驗 f2 於 port_b 部分賣出確實維持 >= 100% 成本底線
    f2_sell_b = [
        e
        for e in ledger.entries
        if e.category is MoneyFlowCategory.MARKET_TRADE
        and e.from_account == AccountId(AccountType.CITY, "port_b")
        and e.to_account == t2
    ]
    f2_tax_b = [
        e
        for e in ledger.entries
        if e.category is MoneyFlowCategory.TRADE_TAX
        and e.from_account == t2
        and e.memo == "sell_tax:tools"
    ]
    sold_qty_b = Quantity.from_whole(80, TEST_QTY_SCALE) - f2_leftover_at_b
    net_at_b = Money(
        raw=sum(e.amount.raw for e in f2_sell_b) - sum(e.amount.raw for e in f2_tax_b),
        scale=TEST_MONEY_SCALE,
    )
    assert net_at_b.to_fraction() >= sold_qty_b.to_fraction() * f2_cost_per_unit

    # Tick 2：f2 抵達 port_c 並順勢出清剩貨
    world.advance_tick()
    assert f2.cargo_hold.quantity_of("tools").raw < f2_leftover_at_b.raw


def test_progressive_hop_discount_floor_allows_second_hop_discount_sale() -> None:
    """驗證 hops_held == 2 時讓價底線放寬為 (1 - hop_discount_step) × 平均成本。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(1000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            # daily=10, stock=100 (d=10) -> P=10.25 -> 扣2%稅實收=10.045，高於 9.5 讓價底線但低於 11.0 成本
            initial_stocks_whole={"grain": 100},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 100},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_disc",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
        arrived_tick=1,
    )
    # 預先塞入 20 單位、含稅平均成本 = 11.0（共 220）、已跳 2 站（hops_held = 2）
    # 讓價 step = 15% => hops=2 時底線 = 11.0 * 0.85 = 9.35（< 10.045），因此到港先賣必啟動！
    fleet.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(20, TEST_QTY_SCALE),
        Money.from_whole(220, TEST_MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=2, first_loaded_tick=0),
    )
    ai = TrampTraderAI(
        config=_trader_ai_config(
            hop_discount_step=Fraction(15, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=4,
        )
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    ai.handle_docked_trader_fleet(world, fleet, "port_a", current_tick=1)
    assert fleet.cargo_hold.quantity_of("grain").raw < Quantity.from_whole(
        20, TEST_QTY_SCALE
    ).raw
    assert ai.telemetry.stop_loss_local_liquidations == 0  # 靠漸進讓價賣出，不是強制斬倉


def test_stop_loss_max_hops_max_hold_ticks_and_zero_consumption_relocation() -> None:
    """驗證 7A 雙條件強制斬倉：有消耗城就地出清、0 消耗地板城改赴有需求高價城出清。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_zero", SeaNodeType.PORT),
            SeaNode("port_need", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_zero", "port_need", Fraction(4, 1)),
    )
    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )

    # 子案 A：在 0 消耗城超過 max_cargo_hops，但 port_need 消耗 > 0 且淨售價更高 -> 駛往 port_need 清倉
    ledger_a = Ledger(money_scale=TEST_MONEY_SCALE)
    gov_a = AccountId(AccountType.GOV, "gov")
    tr_a = AccountId(AccountType.TRADER, "trader_a")
    ledger_a.register_account(gov_a, Money.zero(TEST_MONEY_SCALE))
    ledger_a.register_account(tr_a, Money.from_whole(1000, TEST_MONEY_SCALE))

    cfg_zero = _city_sim_config(per_capita_poor={}, shortage_penalties_poor={})
    cfg_need = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities_a = {
        "port_zero": _build_city(
            city_id="port_zero",
            ledger=ledger_a,
            gov=gov_a,
            sim_cfg=cfg_zero,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 20},
            poor_pop=0,
        ),
        "port_need": _build_city(
            city_id="port_need",
            ledger=ledger_a,
            gov=gov_a,
            sim_cfg=cfg_need,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 100},  # price ~10.25 >> floor 2.0
            poor_pop=10,
        ),
    }
    fleets_a = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f_a = fleets_a.create_fleet(
        "f_reloc",
        owner_account=tr_a,
        port_id="port_zero",
        ships=(Ship("sa", ship_spec),),
        sea_chart=chart,
        arrived_tick=1,
    )
    f_a.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(20, TEST_QTY_SCALE),
        Money.from_whole(500, TEST_MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=3, first_loaded_tick=0),
    )
    ai_a = TrampTraderAI(config=_trader_ai_config(max_cargo_hops=3))
    world_a = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger_a,
        cities=cities_a,
        fleet_registry=fleets_a,
        trader_ai_handler=ai_a,
    )
    world_a.advance_tick()  # Tick 1：port_zero 不得低價地板傾銷，應直接調度前往 port_need
    assert ai_a.telemetry.stop_loss_relocation_dispatches == 1
    assert ai_a.telemetry.stop_loss_local_liquidations == 0
    assert f_a.status is FleetStatus.SAILING
    assert f_a.voyage is not None and f_a.voyage.route.destination_port_id == "port_need"

    world_a.advance_tick()  # Tick 2：抵達 port_need，無條件一次清倉
    assert f_a.cargo_hold.quantity_of("grain").raw == 0
    assert ai_a.telemetry.stop_loss_local_liquidations == 1

    # 子案 B：觸發 max_cargo_hold_ticks（即使 hops_held == 1）於有消耗城就地無條件出清
    ledger_b = Ledger(money_scale=TEST_MONEY_SCALE)
    gov_b = AccountId(AccountType.GOV, "gov")
    tr_b = AccountId(AccountType.TRADER, "trader_b")
    ledger_b.register_account(gov_b, Money.zero(TEST_MONEY_SCALE))
    ledger_b.register_account(tr_b, Money.from_whole(1000, TEST_MONEY_SCALE))
    cities_b = {
        "port_zero": _build_city(
            city_id="port_zero",
            ledger=ledger_b,
            gov=gov_b,
            sim_cfg=cfg_need,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 200},
            poor_pop=10,
        ),
        "port_need": _build_city(
            city_id="port_need",
            ledger=ledger_b,
            gov=gov_b,
            sim_cfg=cfg_need,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 200},
            poor_pop=10,
        ),
    }
    fleets_b = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f_b = fleets_b.create_fleet(
        "f_age",
        owner_account=tr_b,
        port_id="port_zero",
        ships=(Ship("sb", ship_spec),),
        sea_chart=chart,
        arrived_tick=400,
    )
    f_b.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(20, TEST_QTY_SCALE),
        Money.from_whole(500, TEST_MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=0),
    )
    ai_b = TrampTraderAI(config=_trader_ai_config(max_cargo_hold_ticks=336))
    world_b = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger_b,
        cities=cities_b,
        fleet_registry=fleets_b,
        trader_ai_handler=ai_b,
    )
    ai_b.handle_docked_trader_fleet(world_b, f_b, "port_zero", current_tick=400)
    assert f_b.cargo_hold.quantity_of("grain").raw == 0
    assert ai_b.telemetry.stop_loss_local_liquidations == 1

    # 子案 C：0 消耗城但全海圖無任何扣稅賣價更高且有消耗的港口 -> 就地直接出清（防無限空轉）
    ledger_c = Ledger(money_scale=TEST_MONEY_SCALE)
    gov_c = AccountId(AccountType.GOV, "gov")
    tr_c = AccountId(AccountType.TRADER, "trader_c")
    ledger_c.register_account(gov_c, Money.zero(TEST_MONEY_SCALE))
    ledger_c.register_account(tr_c, Money.from_whole(1000, TEST_MONEY_SCALE))
    cities_c = {
        pid: _build_city(
            city_id=pid,
            ledger=ledger_c,
            gov=gov_c,
            sim_cfg=cfg_zero,  # 全圖皆 0 消耗地板價
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 20},
            poor_pop=0,
        )
        for pid in ("port_zero", "port_need")
    }
    fleets_c = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f_c = fleets_c.create_fleet(
        "f_local_zero",
        owner_account=tr_c,
        port_id="port_zero",
        ships=(Ship("sc", ship_spec),),
        sea_chart=chart,
        arrived_tick=1,
    )
    f_c.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(20, TEST_QTY_SCALE),
        Money.from_whole(500, TEST_MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=3, first_loaded_tick=0),
    )
    ai_c = TrampTraderAI(config=_trader_ai_config(max_cargo_hops=3))
    world_c = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger_c,
        cities=cities_c,
        fleet_registry=fleets_c,
        trader_ai_handler=ai_c,
    )
    world_c.advance_tick()
    assert f_c.cargo_hold.quantity_of("grain").raw == 0
    assert ai_c.telemetry.stop_loss_local_liquidations == 1
    assert ai_c.telemetry.stop_loss_relocation_dispatches == 0



def test_stop_loss_cargo_blocked_deadlock_prevents_zombie_fleet() -> None:
    """條件 (2) 剩貨佔艙卡死全無賺錢航線時，觸發強制斬倉清艙防僵屍船。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(1000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 200},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 250},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(20, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_deadlock",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
        arrived_tick=1,
    )
    # 僅 1 跳未逾齡，卻把整艘船塞滿高成本虧損貨，導致兩港價格皆低於其底線而卡死
    fleet.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(20, TEST_QTY_SCALE),
        Money.from_whole(500, TEST_MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=0),
    )
    ai = TrampTraderAI(config=_trader_ai_config(max_cargo_hops=5))
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    world.advance_tick()
    assert fleet.cargo_hold.quantity_of("grain").raw == 0
    assert ai.telemetry.stop_loss_local_liquidations == 1


def test_empty_ship_repositioning_7b_and_idle_cooldown() -> None:
    """驗證 7B 空船計入空跑時間跨海前往最優產地，及全圖無利潤時進入待機冷卻。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_consumer", SeaNodeType.PORT),
            SeaNode("port_near_farm", SeaNodeType.PORT),
            SeaNode("port_far_farm", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane(
                "port_consumer", "port_near_farm", Fraction(2, 1)
            ),
            *SeaChart.bidirectional_lane(
                "port_consumer", "port_far_farm", Fraction(20, 1)
            ),
        ),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(10000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 4))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    # consumer 缺糧無貨可出口；兩個產地都產便宜糧，但近產地總航時 (2+2=4) 大勝遠產地 (20+20=40)
    cities = {
        "port_consumer": _build_city(
            city_id="port_consumer",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={},
            poor_pop=10,
        ),
        "port_near_farm": _build_city(
            city_id="port_near_farm",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "port_far_farm": _build_city(
            city_id="port_far_farm",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_repo",
        owner_account=trader,
        port_id="port_consumer",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(config=_trader_ai_config(idle_recheck_ticks=6))
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # Tick 1：於純消費港空船出發前往距離較近、每小時分數更高的 port_near_farm
    world.advance_tick()
    assert fleet.status is FleetStatus.SAILING
    assert fleet.voyage is not None
    assert fleet.voyage.route.destination_port_id == "port_near_farm"
    assert ai.telemetry.reposition_dispatches == 1

    # Tick 2：抵 port_near_farm 買糧後起航返回 port_consumer
    world.advance_tick()
    assert fleet.cargo_hold.quantity_of("grain") == Quantity.from_whole(
        50, TEST_QTY_SCALE
    )
    assert fleet.status is FleetStatus.SAILING
    assert fleet.voyage is not None
    assert fleet.voyage.route.destination_port_id == "port_consumer"
    assert ai.telemetry.trade_dispatches == 1

    # 子案 B：全圖皆過剩飽和 -> 觸發待機冷卻，冷卻期間跳過重複掃描
    ledger_sat = Ledger(money_scale=TEST_MONEY_SCALE)
    gov_s = AccountId(AccountType.GOV, "gov")
    tr_s = AccountId(AccountType.TRADER, "trader_s")
    ledger_sat.register_account(gov_s, Money.zero(TEST_MONEY_SCALE))
    ledger_sat.register_account(tr_s, Money.from_whole(1000, TEST_MONEY_SCALE))
    cities_sat = {
        pid: _build_city(
            city_id=pid,
            ledger=ledger_sat,
            gov=gov_s,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        )
        for pid in ("port_consumer", "port_near_farm", "port_far_farm")
    }
    fleets_sat = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f_sat = fleets_sat.create_fleet(
        "f_idle",
        owner_account=tr_s,
        port_id="port_consumer",
        ships=(Ship("ss", ship_spec),),
        sea_chart=chart,
    )
    ai_sat = TrampTraderAI(config=_trader_ai_config(idle_recheck_ticks=6))
    world_sat = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger_sat,
        cities=cities_sat,
        fleet_registry=fleets_sat,
        trader_ai_handler=ai_sat,
    )

    world_sat.advance_tick()  # tick=1：全圖無利潤，評估 1 次後設定下次重查於 tick=7
    assert f_sat.status is FleetStatus.DOCKED
    assert ai_sat.telemetry.decision_evaluations == 1
    for _ in range(5):  # ticks 2..6：冷卻期直接跳過
        world_sat.advance_tick()
    assert ai_sat.telemetry.decision_evaluations == 1
    assert ai_sat.telemetry.idle_cooldown_skips == 5

    world_sat.advance_tick()  # tick=7：冷卻到期，重新掃描一次
    assert ai_sat.telemetry.decision_evaluations == 2


def test_trader_allow_negative_buy_false_and_true() -> None:
    """驗證散商主動買貨透支開關關閉／開啟時資金約束、最低谷紀錄與雙重守恆。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 4))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(100, 1),
        crew_wage_per_day=Fraction(50, 1),
    )

    # 1. 關閉透支且餘額僅 40 元（只夠買約 19.6 單位地板價糧，無法滿載 100 單位）
    ledger_no = Ledger(money_scale=TEST_MONEY_SCALE, trader_allow_negative_buy=False)
    gov_no = AccountId(AccountType.GOV, "gov")
    tr_no = AccountId(AccountType.TRADER, "tr_no")
    ledger_no.register_account(gov_no, Money.zero(TEST_MONEY_SCALE))
    ledger_no.register_account(tr_no, Money.from_whole(40, TEST_MONEY_SCALE))
    cities_no = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger_no,
            gov=gov_no,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger_no,
            gov=gov_no,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={},
            poor_pop=10,
        ),
    }
    fleets_no = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f_no = fleets_no.create_fleet(
        "f_no",
        owner_account=tr_no,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    world_no = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger_no,
        cities=cities_no,
        fleet_registry=fleets_no,
        trader_ai_handler=TrampTraderAI(config=_trader_ai_config()),
    )
    world_no.advance_tick()
    assert ledger_no.balance_of(tr_no).raw >= 0
    assert Quantity.zero(TEST_QTY_SCALE) < f_no.cargo_hold.quantity_of(
        "grain"
    ) < Quantity.from_whole(30, TEST_QTY_SCALE)

    # 2. 現金僅 10 元但開啟透支 -> 直接滿載 100 單位、餘額轉負並精準記錄最低谷
    ledger_yes = Ledger(money_scale=TEST_MONEY_SCALE, trader_allow_negative_buy=True)
    gov_yes = AccountId(AccountType.GOV, "gov")
    tr_yes = AccountId(AccountType.TRADER, "tr_yes")
    ledger_yes.register_account(gov_yes, Money.zero(TEST_MONEY_SCALE))
    ledger_yes.register_account(tr_yes, Money.from_whole(10, TEST_MONEY_SCALE))
    cities_yes = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger_yes,
            gov=gov_yes,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger_yes,
            gov=gov_yes,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={},
            poor_pop=10,
        ),
    }
    fleets_yes = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f_yes = fleets_yes.create_fleet(
        "f_yes",
        owner_account=tr_yes,
        port_id="port_a",
        ships=(Ship("s2", ship_spec),),
        sea_chart=chart,
    )
    world_yes = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger_yes,
        cities=cities_yes,
        fleet_registry=fleets_yes,
        trader_ai_handler=TrampTraderAI(config=_trader_ai_config()),
    )
    world_yes.advance_tick()
    assert f_yes.cargo_hold.quantity_of("grain") == Quantity.from_whole(
        100, TEST_QTY_SCALE
    )
    assert ledger_yes.balance_of(tr_yes).raw < 0
    assert ledger_yes.min_balance_of(tr_yes).raw < 0
    for _ in range(TEST_TICKS_PER_DAY - 1):
        world_yes.advance_tick()
    assert ledger_yes.verify_conservation().imbalance.raw == 0


def test_pluggable_market_intel_provider_overrides_decisions() -> None:
    """替換 MarketIntelProvider 即可讓散商依自訂／延遲情報決策（預留 F2 牙行介面）。"""

    class _StaleFakeShortageIntel(MarketIntelProvider):
        def __init__(self) -> None:
            self._rt = RealtimeMarketIntelProvider()

        def get_city_intel(
            self,
            world: MultiCityWorld,
            city_id: str,
            *,
            observer_port_id: str,
            current_tick: int,
        ) -> CityMarketIntel:
            live = self._rt.get_city_intel(
                world,
                city_id,
                observer_port_id=observer_port_id,
                current_tick=current_tick,
            )
            if city_id == "port_b":
                # 偽造假情報：讓散商誤以為 port_b 完全缺糧（實際 port_b 倉庫滿倉）
                return CityMarketIntel(
                    city_id=live.city_id,
                    qty_scale=live.qty_scale,
                    money_scale=live.money_scale,
                    trade_tax_rate=live.trade_tax_rate,
                    price_model=live.price_model,
                    daily_consumption=live.daily_consumption,
                    specialty_goods=live.specialty_goods,
                    stocks_by_good={"grain": Quantity.zero(live.qty_scale)},
                    observed_tick=0,
                )
            return live

        def get_all_city_intel(
            self,
            world: MultiCityWorld,
            *,
            observer_port_id: str,
            current_tick: int,
        ) -> dict[str, CityMarketIntel]:
            return {
                cid: self.get_city_intel(
                    world,
                    cid,
                    observer_port_id=observer_port_id,
                    current_tick=current_tick,
                )
                for cid in world.list_city_ids()
            }

    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(1000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 4))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        pid: _build_city(
            city_id=pid,
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 600},  # 實際上兩港完全相同且過剩
            poor_pop=10,
        )
        for pid in ("port_a", "port_b")
    }
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_stale",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(
        config=_trader_ai_config(),
        intel_provider=_StaleFakeShortageIntel(),
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    world.advance_tick()
    assert fleet.status is FleetStatus.SAILING
    assert fleet.voyage is not None and fleet.voyage.route.destination_port_id == "port_b"
    assert ai.telemetry.trade_dispatches == 1


def test_disconnected_route_skipped_and_port_min_stay_respected() -> None:
    """不可達孤島安全跳過，且靠港最低停泊 tick > 0 時到港賣貨僅執行一次並等期滿才出航。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
            SeaNode("port_island", SeaNodeType.PORT),  # 無任何航道相連
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(1000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 4))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={},
            poor_pop=10,
        ),
        "port_island": _build_city(
            city_id="port_island",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_stay",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
        arrived_tick=0,
    )
    # 預先於船艙放入 10 單位糧食（假定 hops=0 經停到港改為 hops=1），驗證靠港賣出只在抵港當 tick 觸發一次
    fleet.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(10, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=0),
    )
    ai = TrampTraderAI(config=_trader_ai_config())
    world = MultiCityWorld(
        config=_world_config(port_min_stay_ticks=2),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # Tick 1：stay_elapsed = 1 < 2，不得評估離港，若港 b 抵港賣出也只會執行一次
    world.advance_tick()
    assert fleet in fleets.docked_fleets_at_port("port_a")
    assert ai.telemetry.decision_evaluations == 0

    # Tick 2：stay_elapsed = 2 == 2，安全跳過 port_island 並買貨駛往 port_b
    world.advance_tick()
    assert fleet not in fleets.docked_fleets_at_port("port_a")
    assert fleet.voyage is not None
    assert fleet.voyage.route.destination_port_id == "port_b"
    assert ai.telemetry.trade_dispatches == 1

    # Tick 3：抵達 port_b（距 4 / 速 4 = 1 tick），到港當 tick（arrived_tick=3）即執行賣貨，但須停泊滿 2 tick（tick=5）才可離港
    world.advance_tick()
    assert fleet in fleets.docked_fleets_at_port("port_b")
    assert fleet.cargo_hold.quantity_of("grain").raw == 0
    evals_at_b_arrival = ai.telemetry.decision_evaluations
    world.advance_tick()  # tick=4, stay_elapsed=1 < 2 -> 不離港不評估
    assert fleet in fleets.docked_fleets_at_port("port_b")
    assert ai.telemetry.decision_evaluations == evals_at_b_arrival


def test_multigood_tight_cash_budget_scaling_and_fallback_price_model() -> None:
    """驗證多貨物缺現金時依邊際軌跡等比例／最高邊際填補，以及可抽換非五段價格模型保底路徑。"""
    from silver_sim.pricing import PriceBand, PriceModel
    from silver_sim.trader_ai import build_good_marginal_segments, plan_trade_route

    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE, trader_allow_negative_buy=False)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_tight")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    # 故意只給 250 元現金（遠低於滿倉 200 單位珠寶＋香料成本）
    ledger.register_account(trader, Money.from_whole(250, TEST_MONEY_SCALE))

    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 4)),
            "jewelry": _profile(100, Fraction(2, 1)),
        }
    )
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1), "jewelry": Fraction(1, 5)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "jewelry"),
            specialty_goods=frozenset({"grain", "jewelry"}),
            initial_stocks_whole={"grain": 600, "jewelry": 60},
            poor_pop=10,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "jewelry"),
            specialty_goods=frozenset(),
            initial_stocks_whole={},
            poor_pop=10,
        ),
    }
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(200, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_tight",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(config=_trader_ai_config())
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    world.advance_tick()
    assert fleet.voyage is not None
    assert ledger.balance_of(trader).raw >= 0
    assert fleet.cargo_hold.quantity_of("jewelry").raw > 0

    # 自訂可抽換 PriceModel（線性簡單遞減）驗證非 FiveBandPriceModel 二分搜尋保底分支
    class _LinearTestModel(PriceModel):
        def price_at(
            self,
            good_id: str,  # noqa: ARG002
            stock: Quantity,
            daily_consumption: Fraction,  # noqa: ARG002
            *,
            is_specialty: bool,  # noqa: ARG002
        ) -> Fraction:
            return max(Fraction(2, 1), Fraction(25, 1) - stock.to_fraction() / Fraction(10, 1))

        def band_at(
            self,
            good_id: str,  # noqa: ARG002
            stock: Quantity,  # noqa: ARG002
            daily_consumption: Fraction,  # noqa: ARG002
            *,
            is_specialty: bool,  # noqa: ARG002
        ) -> PriceBand:
            return PriceBand.BAND_2_EQUILIBRIUM

        def trade_value(
            self,
            good_id: str,
            stock_before: Quantity,
            stock_after: Quantity,
            daily_consumption: Fraction,
            *,
            is_specialty: bool,
        ) -> Fraction:
            p0 = self.price_at(good_id, stock_before, daily_consumption, is_specialty=is_specialty)
            p1 = self.price_at(good_id, stock_after, daily_consumption, is_specialty=is_specialty)
            return (p0 + p1) * Fraction(1, 2) * abs(stock_after.to_fraction() - stock_before.to_fraction())

    rt = RealtimeMarketIntelProvider()
    live_a = rt.get_city_intel(world, "port_a", observer_port_id="port_a", current_tick=1)
    live_b = rt.get_city_intel(world, "port_b", observer_port_id="port_a", current_tick=1)
    custom_model = _LinearTestModel()
    intel_a = CityMarketIntel(
        city_id="port_a",
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
        trade_tax_rate=TEST_TAX_RATE,
        price_model=custom_model,
        daily_consumption=live_a.daily_consumption,
        specialty_goods=frozenset(),
        stocks_by_good={"grain": Quantity.from_whole(200, TEST_QTY_SCALE)},
        observed_tick=1,
    )
    intel_b = CityMarketIntel(
        city_id="port_b",
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
        trade_tax_rate=TEST_TAX_RATE,
        price_model=custom_model,
        daily_consumption=live_b.daily_consumption,
        specialty_goods=frozenset(),
        stocks_by_good={"grain": Quantity.from_whole(10, TEST_QTY_SCALE)},
        observed_tick=1,
    )
    segs, rejected = build_good_marginal_segments(
        origin_intel=intel_a,
        dest_intel=intel_b,
        good_id="grain",
        dest_stock_offset=None,
        max_space_qty=Fraction(200, 1),
        unit_space=Fraction(1, 1),
    )
    assert not rejected and len(segs) == 1
    plan = plan_trade_route(
        origin_intel=intel_a,
        dest_intel=intel_b,
        travel_ticks=2,
        remaining_cargo_space=Fraction(200, 1),
        available_cash=Money.from_whole(5000, TEST_MONEY_SCALE),
        unlimited_cash=False,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1, 1),
        leftover_goods=None,
        config=_trader_ai_config(),
    )
    assert plan.qualifies
    assert plan.expected_net_profit.raw > 0


def test_no_loss_discount_dump_at_source_port_when_destination_pays_above_buy_gross() -> None:
    """剩貨未超站數／天數時，若在便宜產地靠港且他港賣價高於本地買價，不得折價虧本倒貨再買回。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_origin", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_origin", "port_dest", Fraction(4, 1)),
    )
    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(15, 1)},
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_guard")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(10000, TEST_MONEY_SCALE))

    cities = {
        "port_origin": _build_city(
            city_id="port_origin",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 200},
            poor_pop=10,
        ),
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 5},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleet = fleets.create_fleet(
        "f_guard",
        owner_account=trader,
        port_id="port_origin",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
        arrived_tick=1,
    )
    qty_20 = Quantity.from_whole(20, TEST_QTY_SCALE)
    fleet.cargo_hold.deposit_with_total_cost(
        "grain",
        qty_20,
        Money.from_whole(220, TEST_MONEY_SCALE),  # 含稅成本 11.0（高於當地約 9.5 賣價）
        source_lot_age=CargoLotAge(hops_held=2, first_loaded_tick=0),
    )

    ai = TrampTraderAI(
        config=_trader_ai_config(
            hop_discount_step=Fraction(15, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=4,
        )
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    ai.handle_docked_trader_fleet(world, fleet, "port_origin", current_tick=1)
    origin_sell_entries = [
        e
        for e in ledger.entries
        if e.category == MoneyFlowCategory.MARKET_TRADE
        and e.from_account.entity_id == "port_origin"
        and e.to_account == trader
    ]
    assert origin_sell_entries == []
    assert fleet.status is FleetStatus.SAILING
    assert (
        fleet.voyage is not None
        and fleet.voyage.route.destination_port_id == "port_dest"
    )
    assert fleet.cargo_hold.quantity_of("grain").raw >= qty_20.raw


def test_initial_stagger_seed_spreads_same_port_fleets_deterministically() -> None:
    """同港出發船隊應依確定性種子分散於指定時段開張，同種子完全重現、不同種子分布不同。"""

    def _run_seed(seed: int) -> dict[str, int]:
        chart = SeaChart(
            nodes=(
                SeaNode("port_a", SeaNodeType.PORT),
                SeaNode("port_b", SeaNodeType.PORT),
            ),
            lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1)),
        )
        model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
        cfg = _city_sim_config(
            per_capita_poor={"grain": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(15, 1)},
        )
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain",),
                specialty_goods=frozenset({"grain"}),
                initial_stocks_whole={"grain": 600},
                poor_pop=10,
            ),
            "port_b": _build_city(
                city_id="port_b",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain",),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 2},
                poor_pop=20,
            ),
        }
        ship_spec = ShipTypeSpec(
            ship_type_id="cog",
            speed_cells_per_tick=Fraction(4, 1),
            cargo_capacity=Fraction(50, 1),
            crew_wage_per_day=Fraction(5, 1),
        )
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        for idx in range(1, 4):
            acct = AccountId(AccountType.TRADER, f"t_{idx}")
            ledger.register_account(acct, Money.from_whole(10000, TEST_MONEY_SCALE))
            fleets.create_fleet(
                f"f_{idx}",
                owner_account=acct,
                port_id="port_a",
                ships=(Ship(f"s_{idx}", ship_spec),),
                sea_chart=chart,
                arrived_tick=0,
            )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(1, 1),
                min_dispatch_roi=Fraction(1, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                initial_stagger_max_ticks=12,
                initial_stagger_seed=seed,
            )
        )
        world = MultiCityWorld(
            config=_world_config(),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        depart_ticks: dict[str, int] = {}
        for tick_num in range(1, 13):
            world.advance_tick()
            for idx in range(1, 4):
                fid = f"f_{idx}"
                if (
                    fid not in depart_ticks
                    and fleets.get_fleet(fid).status is FleetStatus.SAILING
                ):
                    depart_ticks[fid] = tick_num
        return depart_ticks

    s42_a = _run_seed(42)
    s42_b = _run_seed(42)
    s99 = _run_seed(99)

    assert s42_a == s42_b
    assert set(s42_a.keys()) == {"f_1", "f_2", "f_3"}
    assert all(1 <= t <= 12 for t in s42_a.values())
    assert len(set(s42_a.values())) == 3
    assert set(s99.keys()) == {"f_1", "f_2", "f_3"}
    assert all(1 <= t <= 12 for t in s99.values())
    assert len(set(s99.values())) == 3
    assert s42_a != s99


# === 七、L3A-3 停港分母、空船同場比價、母港避撞與在途預期抗扎堆測試 ===


def test_include_port_stay_in_score_favors_longer_higher_margin_route() -> None:
    """納入停港天數作分母後，高利稍遠航線可勝過短程低利刷單。"""

    def _dispatch_target(include_stay: bool) -> str | None:
        chart = SeaChart(
            nodes=(
                SeaNode("port_a", SeaNodeType.PORT),
                SeaNode("port_b", SeaNodeType.PORT),
                SeaNode("port_c", SeaNodeType.PORT),
            ),
            lanes=(
                SeaChart.bidirectional_lane("port_a", "port_b", Fraction(2, 1))
                + SeaChart.bidirectional_lane("port_a", "port_c", Fraction(12, 1))
            ),
        )
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        trader = AccountId(AccountType.TRADER, "trader_1")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))

        model = FiveBandPriceModel(
            {
                "grain": _profile(10, Fraction(1, 2)),
                "spices": _profile(40, Fraction(8, 10)),
            }
        )
        cfg = _city_sim_config(
            per_capita_poor={"grain": Fraction(1, 1), "spices": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(10, 1)},
        )
        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "spices"),
                specialty_goods=frozenset({"grain", "spices"}),
                initial_stocks_whole={"grain": 600, "spices": 600},
                poor_pop=10,
            ),
            "port_b": _build_city(
                city_id="port_b",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "spices"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 5, "spices": 400},
                poor_pop=30,
            ),
            "port_c": _build_city(
                city_id="port_c",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "spices"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 400, "spices": 5},
                poor_pop=30,
            ),
        }
        ship_spec = ShipTypeSpec(
            ship_type_id="cog",
            speed_cells_per_tick=Fraction(2, 1),
            cargo_capacity=Fraction(25, 1),
            crew_wage_per_day=Fraction(2, 1),
        )
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        fleet = fleets.create_fleet(
            "f_stay",
            owner_account=trader,
            port_id="port_a",
            ships=(Ship("s_stay", ship_spec),),
            sea_chart=chart,
            arrived_tick=0,
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(5, 1),
                min_dispatch_roi=Fraction(1, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                include_port_stay_in_score=include_stay,
                compare_empty_reposition_against_local=True,
            )
        )
        world = MultiCityWorld(
            config=_world_config(port_min_stay_ticks=8),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        for _ in range(10):
            world.advance_tick()
            if fleet.voyage is not None:
                return fleet.voyage.route.destination_port_id
        return None

    assert _dispatch_target(False) == "port_b"
    assert _dispatch_target(True) == "port_c"


def test_compare_empty_reposition_against_local_chooses_lucrative_hub() -> None:
    """開啟空船與當地有貨同場比價後，遠港暴利空調可勝過當地蠅頭小利。"""

    def _run(compare_empty: bool) -> tuple[str | None, int]:
        chart = SeaChart(
            nodes=(
                SeaNode("port_a", SeaNodeType.PORT),
                SeaNode("port_b", SeaNodeType.PORT),
                SeaNode("port_c", SeaNodeType.PORT),
            ),
            lanes=(
                SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1))
                + SeaChart.bidirectional_lane("port_b", "port_c", Fraction(4, 1))
            ),
        )
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        trader = AccountId(AccountType.TRADER, "trader_1")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))

        model = FiveBandPriceModel(
            {
                "grain": _profile(10, Fraction(4, 10)),
                "silk": _profile(80, Fraction(9, 10)),
            }
        )
        cfg = _city_sim_config(
            per_capita_poor={"grain": Fraction(1, 1), "silk": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(10, 1)},
        )
        # port_a -> port_c 只有微量 grain 差價（僅勉強過門檻），但 port_b -> port_c 有大量 silk 差價
        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "silk"),
                specialty_goods=frozenset({"grain"}),
                initial_stocks_whole={"grain": 280, "silk": 200},
                poor_pop=10,
            ),
            "port_b": _build_city(
                city_id="port_b",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "silk"),
                specialty_goods=frozenset({"silk"}),
                initial_stocks_whole={"grain": 300, "silk": 800},
                poor_pop=10,
            ),
            "port_c": _build_city(
                city_id="port_c",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "silk"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 100, "silk": 5},
                poor_pop=25,
            ),
        }
        ship_spec = ShipTypeSpec(
            ship_type_id="cog",
            speed_cells_per_tick=Fraction(4, 1),
            cargo_capacity=Fraction(80, 1),
            crew_wage_per_day=Fraction(2, 1),
        )
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        fleet = fleets.create_fleet(
            "f_empty",
            owner_account=trader,
            port_id="port_a",
            ships=(Ship("s_empty", ship_spec),),
            sea_chart=chart,
            arrived_tick=0,
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(5, 1),
                min_dispatch_roi=Fraction(1, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                include_port_stay_in_score=True,
                compare_empty_reposition_against_local=compare_empty,
            )
        )
        world = MultiCityWorld(
            config=_world_config(port_min_stay_ticks=8),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        dest: str | None = None
        for _ in range(10):
            world.advance_tick()
            if fleet.voyage is not None:
                dest = fleet.voyage.route.destination_port_id
                break
        snap = ai.fleet_telemetry_snapshot()["f_empty"]
        return dest, snap.empty_reposition_dispatches

    _, empty_off = _run(False)
    dest_on, empty_on = _run(True)
    assert empty_off == 0
    assert dest_on == "port_b"
    assert empty_on == 1


def test_home_port_fleet_round_trip_shortage_priority_and_no_charity() -> None:
    """歸屬母港商隊優先往返補給母港缺口，但面對無利可圖行情時拒絕賠本做公益。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
            SeaNode("port_c", SeaNodeType.PORT),
        ),
        lanes=(
            SeaChart.bidirectional_lane("port_a", "port_b", Fraction(4, 1))
            + SeaChart.bidirectional_lane("port_a", "port_c", Fraction(4, 1))
        ),
    )

    def _run_case(*, charity_only: bool) -> tuple[str | None, int, int]:
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        trader = AccountId(AccountType.TRADER, "trader_1")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))

        model = FiveBandPriceModel(
            {
                "grain": _profile(10, Fraction(5, 10)),
                "tea": _profile(20, Fraction(6, 10)),
            }
        )
        cfg = _city_sim_config(
            per_capita_poor={"grain": Fraction(2, 1), "tea": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(10, 1)},
        )
        if charity_only:
            # port_a grain 過剩廉價、port_b grain 比 port_a 更便宜，往返皆無利可圖
            stocks_a = {"grain": 2000, "tea": 2000}
            stocks_b = {"grain": 2000, "tea": 2000}
            stocks_c = {"grain": 2000, "tea": 2000}
        else:
            # port_a 嚴重缺 grain 且富產 tea；port_b 富產 grain、缺 tea（可高利回程補母港）
            # port_c 僅稍微收購 tea、無 grain 可買回 port_a
            stocks_a = {"grain": 5, "tea": 600}
            stocks_b = {"grain": 1000, "tea": 10}
            stocks_c = {"grain": 5, "tea": 8}

        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "tea"),
                specialty_goods=frozenset({"tea"}),
                initial_stocks_whole=stocks_a,
                poor_pop=20,
            ),
            "port_b": _build_city(
                city_id="port_b",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "tea"),
                specialty_goods=frozenset({"grain"}),
                initial_stocks_whole=stocks_b,
                poor_pop=20,
            ),
            "port_c": _build_city(
                city_id="port_c",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "tea"),
                specialty_goods=frozenset(),
                initial_stocks_whole=stocks_c,
                poor_pop=20,
            ),
        }
        ship_spec = ShipTypeSpec(
            ship_type_id="cog",
            speed_cells_per_tick=Fraction(4, 1),
            cargo_capacity=Fraction(80, 1),
            crew_wage_per_day=Fraction(2, 1),
        )
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        fleet = fleets.create_fleet(
            "f_home",
            owner_account=trader,
            port_id="port_a",
            ships=(Ship("s_home", ship_spec),),
            sea_chart=chart,
            arrived_tick=0,
            home_port_id="port_a",
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(10, 1),
                min_dispatch_roi=Fraction(2, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                include_port_stay_in_score=True,
                compare_empty_reposition_against_local=True,
                in_transit_cargo_discount_ratio=Fraction(85, 100),
                planned_return_reservation_ratio=Fraction(85, 100),
                home_port_return_priority_multiplier=Fraction(3, 1),
                home_port_max_away_hops=2,
            )
        )
        world = MultiCityWorld(
            config=_world_config(port_min_stay_ticks=4),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        first_dest: str | None = None
        for _ in range(30):
            world.advance_tick()
            if first_dest is None and fleet.voyage is not None:
                first_dest = fleet.voyage.route.destination_port_id
        snap = ai.fleet_telemetry_snapshot()["f_home"]
        return first_dest, snap.trade_dispatches, snap.home_arrivals

    dest_ok, dispatches_ok, home_arr_ok = _run_case(charity_only=False)
    assert dest_ok == "port_b"
    assert dispatches_ok >= 2
    assert home_arr_ok >= 1

    dest_charity, dispatches_charity, _ = _run_case(charity_only=True)
    assert dest_charity is None
    assert dispatches_charity == 0


def test_two_home_port_fleets_avoid_collision_via_planned_return_reservation() -> None:
    """同母港兩支船隊透過去程採購＋回程預約保護，同 tick 分散駛往不同港口。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
            SeaNode("port_c", SeaNodeType.PORT),
        ),
        lanes=(
            SeaChart.bidirectional_lane("port_a", "port_b", Fraction(8, 1))
            + SeaChart.bidirectional_lane("port_a", "port_c", Fraction(8, 1))
        ),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    t1 = AccountId(AccountType.TRADER, "trader_1")
    t2 = AccountId(AccountType.TRADER, "trader_2")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(t1, Money.from_whole(50000, TEST_MONEY_SCALE))
    ledger.register_account(t2, Money.from_whole(50000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel(
        {
            "grain": _profile(12, Fraction(6, 10)),
            "tea": _profile(25, Fraction(8, 10)),
            "salt": _profile(25, Fraction(8, 10)),
        }
    )
    cfg = _city_sim_config(
        per_capita_poor={
            "grain": Fraction(1, 1),
            "tea": Fraction(1, 1),
            "salt": Fraction(1, 1),
        },
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "tea", "salt"),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 1000, "tea": 5, "salt": 5},
            poor_pop=15,
        ),
        # port_b 僅供 1 船量級茶葉且缺糧（略優於 port_c，確保無預約時兩船都會選 port_b）
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "tea", "salt"),
            specialty_goods=frozenset({"tea"}),
            initial_stocks_whole={"grain": 5, "tea": 260, "salt": 150},
            poor_pop=10,
        ),
        # port_c 供鹽且缺糧（留給第 2 船接手）
        "port_c": _build_city(
            city_id="port_c",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "tea", "salt"),
            specialty_goods=frozenset({"salt"}),
            initial_stocks_whole={"grain": 5, "tea": 150, "salt": 250},
            poor_pop=10,
        ),
    }
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(80, 1),
        crew_wage_per_day=Fraction(2, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f1 = fleets.create_fleet(
        "f_home_1",
        owner_account=t1,
        port_id="port_a",
        ships=(Ship("s_home_1", ship_spec),),
        sea_chart=chart,
        arrived_tick=0,
        home_port_id="port_a",
    )
    f2 = fleets.create_fleet(
        "f_home_2",
        owner_account=t2,
        port_id="port_a",
        ships=(Ship("s_home_2", ship_spec),),
        sea_chart=chart,
        arrived_tick=0,
        home_port_id="port_a",
    )
    ai = TrampTraderAI(
        config=TraderAIConfig(
            min_dispatch_profit=Fraction(10, 1),
            min_dispatch_roi=Fraction(2, 100),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(5, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=3,
            max_cargo_hold_ticks=336,
            include_port_stay_in_score=True,
            compare_empty_reposition_against_local=True,
            in_transit_cargo_discount_ratio=Fraction(85, 100),
            planned_return_reservation_ratio=Fraction(85, 100),
            home_port_return_priority_multiplier=Fraction(2, 1),
            home_port_max_away_hops=2,
        )
    )
    world = MultiCityWorld(
        config=_world_config(port_min_stay_ticks=4),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    for _ in range(5):
        world.advance_tick()
    assert f1.status is FleetStatus.SAILING and f1.voyage is not None
    assert f2.status is FleetStatus.SAILING and f2.voyage is not None
    assert {f1.voyage.route.destination_port_id, f2.voyage.route.destination_port_id} == {
        "port_b",
        "port_c",
    }


def test_in_transit_cargo_discount_ratio_reduces_herding() -> None:
    """前船已滿載在途補缺口時，開啟在途折扣可讓後船自動分流他港避免扎堆。"""

    def _second_fleet_dest(discount_ratio: Fraction) -> str | None:
        chart = SeaChart(
            nodes=(
                SeaNode("port_a", SeaNodeType.PORT),
                SeaNode("port_b", SeaNodeType.PORT),
                SeaNode("port_c", SeaNodeType.PORT),
            ),
            lanes=(
                SeaChart.bidirectional_lane("port_a", "port_b", Fraction(16, 1))
                + SeaChart.bidirectional_lane("port_a", "port_c", Fraction(16, 1))
            ),
        )
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        t1 = AccountId(AccountType.TRADER, "trader_1")
        t2 = AccountId(AccountType.TRADER, "trader_2")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(t1, Money.from_whole(50000, TEST_MONEY_SCALE))
        ledger.register_account(t2, Money.from_whole(50000, TEST_MONEY_SCALE))

        model = FiveBandPriceModel(
            {
                "grain": _profile(20, Fraction(8, 10)),
                "salt": _profile(20, Fraction(8, 10)),
            }
        )
        cfg = _city_sim_config(
            per_capita_poor={"grain": Fraction(1, 1), "salt": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(10, 1)},
        )
        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "salt"),
                specialty_goods=frozenset({"grain", "salt"}),
                initial_stocks_whole={"grain": 2000, "salt": 2000},
                poor_pop=10,
            ),
            # port_b 本就缺 grain，若已有一船帶了 80 grain 在途則不再急需
            "port_b": _build_city(
                city_id="port_b",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "salt"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 5, "salt": 500},
                poor_pop=10,
            ),
            # port_c 缺 salt（略次於未扣在途前的 port_b）
            "port_c": _build_city(
                city_id="port_c",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain", "salt"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 500, "salt": 6},
                poor_pop=10,
            ),
        }
        ship_spec = ShipTypeSpec(
            ship_type_id="cog",
            speed_cells_per_tick=Fraction(2, 1),
            cargo_capacity=Fraction(80, 1),
            crew_wage_per_day=Fraction(2, 1),
        )
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        f1 = fleets.create_fleet(
            "f_sail_1",
            owner_account=t1,
            port_id="port_a",
            ships=(Ship("s_sail_1", ship_spec),),
            sea_chart=chart,
            arrived_tick=0,
        )
        # 讓 f1 先裝上 80 grain 並出發往 port_b
        fleet_buy_from_market(
            fleet=f1,
            market=cities["port_a"].market,
            round_index=1,
            current_tick=0,
            good_id="grain",
            quantity=Quantity.from_whole(80, TEST_QTY_SCALE),
            default_good_cargo_space=Fraction(1, 1),
        )
        route_ab = chart.shortest_route("port_a", "port_b")
        f1.start_voyage(
            VoyageState.start(
                route_ab,
                departed_tick=0,
                speed_cells_per_tick=f1.speed_cells_per_tick,
                min_voyage_ticks=1,
            )
        )
        f2 = fleets.create_fleet(
            "f_sail_2",
            owner_account=t2,
            port_id="port_a",
            ships=(Ship("s_sail_2", ship_spec),),
            sea_chart=chart,
            arrived_tick=0,
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(5, 1),
                min_dispatch_roi=Fraction(1, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                in_transit_cargo_discount_ratio=discount_ratio,
            )
        )
        world = MultiCityWorld(
            config=_world_config(port_min_stay_ticks=4),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        for _ in range(5):
            world.advance_tick()
            if f2.voyage is not None:
                return f2.voyage.route.destination_port_id
        return None

    assert _second_fleet_dest(Fraction(0, 1)) == "port_b"
    assert _second_fleet_dest(Fraction(85, 100)) == "port_c"


def test_reposition_piggyback_cargo_loads_profitable_first_leg_instead_of_empty() -> None:
    """7B 決定經 X 搶佔高利航線時，若首段 A->X 本身即有達標獲利貨物，啟用順路帶貨應改載出發而非放空。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_x", SeaNodeType.PORT),
            SeaNode("port_y", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "port_x", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_x", "port_y", Fraction(2, 1)),
        ),
    )
    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 4)),
            "silk": _profile(100, Fraction(1, 4)),
        }
    )
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )

    def _run_case(allow_piggyback: bool) -> tuple[int, int, int, int, int]:
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        trader = AccountId(AccountType.TRADER, "trader_1")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))
        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=_city_sim_config(
                    per_capita_poor={
                        "grain": Fraction(1, 1),
                        "silk": Fraction(1, 10),
                    },
                    shortage_penalties_poor={"grain": Fraction(10, 1)},
                ),
                price_model=model,
                tracked_goods=("grain", "silk"),
                specialty_goods=frozenset({"grain"}),
                initial_stocks_whole={"grain": 400, "silk": 0},
                poor_pop=10,
            ),
            "port_x": _build_city(
                city_id="port_x",
                ledger=ledger,
                gov=gov,
                sim_cfg=_city_sim_config(
                    per_capita_poor={
                        "grain": Fraction(2, 1),
                        "silk": Fraction(1, 10),
                    },
                    shortage_penalties_poor={"grain": Fraction(10, 1)},
                ),
                price_model=model,
                tracked_goods=("grain", "silk"),
                specialty_goods=frozenset({"silk"}),
                initial_stocks_whole={"grain": 0, "silk": 500},
                poor_pop=10,
            ),
            "port_y": _build_city(
                city_id="port_y",
                ledger=ledger,
                gov=gov,
                sim_cfg=_city_sim_config(
                    per_capita_poor={
                        "grain": Fraction(2, 1),
                        "silk": Fraction(2, 1),
                    },
                    shortage_penalties_poor={"grain": Fraction(10, 1)},
                ),
                price_model=model,
                tracked_goods=("grain", "silk"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 400, "silk": 0},
                poor_pop=20,
            ),
        }
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        fleet = fleets.create_fleet(
            "f_piggy",
            owner_account=trader,
            port_id="port_a",
            ships=(Ship("s1", ship_spec),),
            sea_chart=chart,
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(10, 1),
                min_dispatch_roi=Fraction(2, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                include_port_stay_in_score=True,
                compare_empty_reposition_against_local=True,
                allow_reposition_piggyback_cargo=allow_piggyback,
                empty_reposition_vs_local_min_ratio=Fraction(1, 1),
            )
        )
        world = MultiCityWorld(
            config=_world_config(),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        # Tick 1：於 port_a 決策前往 port_x
        world.advance_tick()
        assert fleet.status is FleetStatus.SAILING
        assert fleet.voyage is not None
        assert fleet.voyage.route.destination_port_id == "port_x"
        grain_loaded_raw = fleet.cargo_hold.quantity_of("grain").raw
        snap = ai.fleet_telemetry_snapshot()["f_piggy"]

        # Tick 2：抵 port_x 後卸貨並接續載 silk 往 port_y
        world.advance_tick()
        assert fleet.status is FleetStatus.SAILING
        assert fleet.voyage is not None
        assert fleet.voyage.route.destination_port_id == "port_y"
        silk_loaded_raw = fleet.cargo_hold.quantity_of("silk").raw
        return (
            grain_loaded_raw,
            snap.empty_reposition_dispatches,
            snap.trade_dispatches,
            snap.reposition_piggyback_dispatches,
            silk_loaded_raw,
        )

    no_piggy = _run_case(False)
    assert no_piggy[0] == 0
    assert no_piggy[1] == 1
    assert no_piggy[2] == 0
    assert no_piggy[3] == 0
    assert no_piggy[4] > 0

    with_piggy = _run_case(True)
    assert with_piggy[0] > 0
    assert with_piggy[1] == 0
    assert with_piggy[2] == 1
    assert with_piggy[3] == 1
    assert with_piggy[4] > 0


def test_empty_reposition_vs_local_min_ratio_blocks_marginal_empty_detour() -> None:
    """驗證 7B 空船對本地貨物之安全領先倍率：僅小幅領先時留載本地貨，若無本地貨仍可空船調度。"""
    def _invalid_cfg(
        *,
        empty_ratio: Fraction = Fraction(1, 1),
        origin_res_ratio: Fraction = Fraction(0, 1),
    ) -> TraderAIConfig:
        return TraderAIConfig(
            min_dispatch_profit=Fraction(10, 1),
            min_dispatch_roi=Fraction(2, 100),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(5, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=3,
            max_cargo_hold_ticks=336,
            empty_reposition_vs_local_min_ratio=empty_ratio,
            reposition_origin_reservation_ratio=origin_res_ratio,
        )

    with pytest.raises(ValueError, match="empty_reposition_vs_local_min_ratio"):
        _invalid_cfg(empty_ratio=Fraction(99, 100))
    with pytest.raises(ValueError, match="reposition_origin_reservation_ratio"):
        _invalid_cfg(origin_res_ratio=Fraction(-1, 10))
    with pytest.raises(ValueError, match="reposition_origin_reservation_ratio"):
        _invalid_cfg(origin_res_ratio=Fraction(11, 10))

    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
            SeaNode("port_x", SeaNodeType.PORT),
            SeaNode("port_y", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "port_b", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_a", "port_x", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_x", "port_y", Fraction(2, 1)),
        ),
    )
    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 8)),
            "spice": _profile(22, Fraction(1, 8)),
        }
    )
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )

    def _run_dispatch(port_a_grain: int, min_ratio: Fraction) -> tuple[str, int, int]:
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        trader = AccountId(AccountType.TRADER, "trader_1")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))
        cfg_city = _city_sim_config(
            per_capita_poor={"grain": Fraction(1, 1), "spice": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(10, 1)},
        )
        cfg_grain_only = _city_sim_config(
            per_capita_poor={"grain": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(10, 1)},
        )
        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_grain_only,
                price_model=model,
                tracked_goods=("grain", "spice"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": port_a_grain, "spice": 0},
                poor_pop=10,
            ),
            "port_b": _build_city(
                city_id="port_b",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_grain_only,
                price_model=model,
                tracked_goods=("grain", "spice"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 0, "spice": 0},
                poor_pop=10,
            ),
            "port_x": _build_city(
                city_id="port_x",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_city,
                price_model=model,
                tracked_goods=("grain", "spice"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 500, "spice": 600},
                poor_pop=10,
            ),
            "port_y": _build_city(
                city_id="port_y",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_city,
                price_model=model,
                tracked_goods=("grain", "spice"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 500, "spice": 0},
                poor_pop=10,
            ),
        }
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        fleet = fleets.create_fleet(
            "f_margin",
            owner_account=trader,
            port_id="port_a",
            ships=(Ship("s1", ship_spec),),
            sea_chart=chart,
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(10, 1),
                min_dispatch_roi=Fraction(2, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                include_port_stay_in_score=True,
                compare_empty_reposition_against_local=True,
                allow_reposition_piggyback_cargo=False,
                empty_reposition_vs_local_min_ratio=min_ratio,
            )
        )
        world = MultiCityWorld(
            config=_world_config(),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        world.advance_tick()
        assert fleet.status is FleetStatus.SAILING
        assert fleet.voyage is not None
        snap = ai.fleet_telemetry_snapshot()["f_margin"]
        return (
            fleet.voyage.route.destination_port_id,
            snap.trade_dispatches,
            snap.empty_reposition_dispatches,
        )

    # 倍率 1.0：7B 僅約 ~1.1x 時薪領先就放生本地 grain 空船改走 port_x
    assert _run_dispatch(500, Fraction(1, 1)) == ("port_x", 0, 1)
    # 倍率 1.35：未達 1.35x 安全領先倍率時，留在本港載 grain 直飛 port_b
    assert _run_dispatch(500, Fraction(135, 100)) == ("port_b", 1, 0)
    # 無本地貨物時，倍率 1.35 仍允許照常 7B 空船調度至 port_x
    assert _run_dispatch(0, Fraction(135, 100)) == ("port_x", 0, 1)


def test_reposition_origin_reservation_prevents_two_free_traders_rushing_same_origin() -> None:
    """兩艘自由散商同泊無貨港時，產地預扣應避免第二艘繼續衝往已被第一艘選中的有限產地。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_start", SeaNodeType.PORT),
            SeaNode("port_x1", SeaNodeType.PORT),
            SeaNode("port_x2", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_start", "port_x1", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_start", "port_x2", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_x1", "port_dest", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_x2", "port_dest", Fraction(2, 1)),
        ),
    )
    model = FiveBandPriceModel(
        {
            "good_a": _profile(102, Fraction(2, 1)),
            "good_b": _profile(100, Fraction(2, 1)),
        }
    )
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
    )

    def _run_free_pair(origin_res_ratio: Fraction) -> tuple[str | None, str | None]:
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        tr1 = AccountId(AccountType.TRADER, "free_1")
        tr2 = AccountId(AccountType.TRADER, "free_2")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(tr1, Money.from_whole(50000, TEST_MONEY_SCALE))
        ledger.register_account(tr2, Money.from_whole(50000, TEST_MONEY_SCALE))
        cfg_small = _city_sim_config(
            per_capita_poor={
                "good_a": Fraction(1, 10),
                "good_b": Fraction(1, 10),
            },
            shortage_penalties_poor={},
        )
        cfg_dest = _city_sim_config(
            per_capita_poor={
                "good_a": Fraction(1, 1),
                "good_b": Fraction(1, 1),
            },
            shortage_penalties_poor={},
        )
        cities = {
            "port_start": _build_city(
                city_id="port_start",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_small,
                price_model=model,
                tracked_goods=("good_a", "good_b"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"good_a": 0, "good_b": 0},
                poor_pop=10,
            ),
            "port_x1": _build_city(
                city_id="port_x1",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_small,
                price_model=model,
                tracked_goods=("good_a", "good_b"),
                specialty_goods=frozenset({"good_a"}),
                initial_stocks_whole={"good_a": 60, "good_b": 0},
                poor_pop=10,
            ),
            "port_x2": _build_city(
                city_id="port_x2",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_small,
                price_model=model,
                tracked_goods=("good_a", "good_b"),
                specialty_goods=frozenset({"good_b"}),
                initial_stocks_whole={"good_a": 0, "good_b": 60},
                poor_pop=10,
            ),
            "port_dest": _build_city(
                city_id="port_dest",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg_dest,
                price_model=model,
                tracked_goods=("good_a", "good_b"),
                specialty_goods=frozenset(),
                initial_stocks_whole={"good_a": 0, "good_b": 0},
                poor_pop=20,
            ),
        }
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        f1 = fleets.create_fleet(
            "f_free_1",
            owner_account=tr1,
            port_id="port_start",
            ships=(Ship("s1", ship_spec),),
            sea_chart=chart,
            home_port_id=None,
        )
        f2 = fleets.create_fleet(
            "f_free_2",
            owner_account=tr2,
            port_id="port_start",
            ships=(Ship("s2", ship_spec),),
            sea_chart=chart,
            home_port_id=None,
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(10, 1),
                min_dispatch_roi=Fraction(2, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=3,
                max_cargo_hold_ticks=336,
                include_port_stay_in_score=True,
                compare_empty_reposition_against_local=True,
                in_transit_cargo_discount_ratio=Fraction(0, 1),
                planned_return_reservation_ratio=Fraction(0, 1),
                allow_reposition_piggyback_cargo=False,
                reposition_origin_reservation_ratio=origin_res_ratio,
            )
        )
        world = MultiCityWorld(
            config=_world_config(),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        world.advance_tick()
        d1 = f1.voyage.route.destination_port_id if f1.voyage is not None else None
        d2 = f2.voyage.route.destination_port_id if f2.voyage is not None else None
        return (d1, d2)

    assert _run_free_pair(Fraction(0, 1)) == ("port_x1", "port_x1")
    assert _run_free_pair(Fraction(85, 100)) == ("port_x1", "port_x2")


def test_loaded_only_load_ratio_and_chained_empty_telemetry() -> None:
    """驗證純帶貨趟滿載率／均載格數與連環空船（empty -> empty）遙測紀錄。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
            SeaNode("port_c", SeaNodeType.PORT),
            SeaNode("port_d", SeaNodeType.PORT),
            SeaNode("port_e", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "port_b", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_b", "port_c", Fraction(2, 1)),
            *SeaChart.bidirectional_lane("port_b", "port_d", Fraction(20, 1)),
            *SeaChart.bidirectional_lane("port_c", "port_e", Fraction(2, 1)),
        ),
    )
    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 2)),
            "spice": _profile(500, Fraction(1, 4)),
        }
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    tr_slow = AccountId(AccountType.TRADER, "trader_slow")
    tr_fast = AccountId(AccountType.TRADER, "trader_fast")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(tr_slow, Money.from_whole(50000, TEST_MONEY_SCALE))
    ledger.register_account(tr_fast, Money.from_whole(500000, TEST_MONEY_SCALE))

    cfg_zero = _city_sim_config(per_capita_poor={}, shortage_penalties_poor={})
    cfg_b_spice = _city_sim_config(
        per_capita_poor={"spice": Fraction(1, 10)},
        shortage_penalties_poor={},
    )
    cfg_c_grain = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 10)},
        shortage_penalties_poor={},
    )
    cfg_dest_grain = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 2)},
        shortage_penalties_poor={},
    )
    cfg_dest_spice = _city_sim_config(
        per_capita_poor={"spice": Fraction(1, 2)},
        shortage_penalties_poor={},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_zero,
            price_model=model,
            tracked_goods=("grain", "spice"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 0, "spice": 0},
            poor_pop=0,
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_b_spice,
            price_model=model,
            tracked_goods=("grain", "spice"),
            specialty_goods=frozenset({"spice"}),
            initial_stocks_whole={"grain": 0, "spice": 60},
            poor_pop=10,
        ),
        "port_c": _build_city(
            city_id="port_c",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_c_grain,
            price_model=model,
            tracked_goods=("grain", "spice"),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 40, "spice": 0},
            poor_pop=10,
        ),
        "port_d": _build_city(
            city_id="port_d",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_dest_spice,
            price_model=model,
            tracked_goods=("grain", "spice"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 0, "spice": 0},
            poor_pop=10,
        ),
        "port_e": _build_city(
            city_id="port_e",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_dest_grain,
            price_model=model,
            tracked_goods=("grain", "spice"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 0, "spice": 0},
            poor_pop=10,
        ),
    }

    slow_spec = ShipTypeSpec(
        ship_type_id="slow_cog",
        speed_cells_per_tick=Fraction(1, 1),
        cargo_capacity=Fraction(100, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fast_spec = ShipTypeSpec(
        ship_type_id="fast_clipper",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(200, 1),
        crew_wage_per_day=Fraction(5, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    f_slow = fleets.create_fleet(
        "f_1_slow",
        owner_account=tr_slow,
        port_id="port_a",
        ships=(Ship("s_slow", slow_spec),),
        sea_chart=chart,
        home_port_id=None,
    )
    fleets.create_fleet(
        "f_2_fast",
        owner_account=tr_fast,
        port_id="port_b",
        ships=(Ship("s_fast", fast_spec),),
        sea_chart=chart,
        home_port_id=None,
    )

    ai = TrampTraderAI(
        config=TraderAIConfig(
            min_dispatch_profit=Fraction(10, 1),
            min_dispatch_roi=Fraction(2, 100),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(5, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=3,
            max_cargo_hold_ticks=336,
            include_port_stay_in_score=True,
            compare_empty_reposition_against_local=True,
            in_transit_cargo_discount_ratio=Fraction(1, 1),
            allow_reposition_piggyback_cargo=False,
            reposition_origin_reservation_ratio=Fraction(0, 1),
        )
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # Tick 1：f_1_slow 先行自 port_a 空船開往 port_b；隨後同 tick 的 f_2_fast 在 port_b 掃光 spice 赴 port_d
    world.advance_tick()
    assert f_slow.voyage is not None
    assert f_slow.voyage.route.destination_port_id == "port_b"

    # Tick 2~3：f_1_slow 抵 port_b 時已無利可圖，觸發連環空船改往 port_c
    world.advance_tick()
    world.advance_tick()
    assert f_slow.status is FleetStatus.SAILING
    assert f_slow.voyage is not None
    assert f_slow.voyage.route.destination_port_id == "port_c"

    # Tick 4~5：f_1_slow 抵 port_c 僅能部分裝載 grain（<= 40/100 格）出發赴 port_e
    world.advance_tick()
    world.advance_tick()
    assert f_slow.status is FleetStatus.SAILING
    assert f_slow.voyage is not None
    assert f_slow.voyage.route.destination_port_id == "port_e"
    loaded_grain = f_slow.cargo_hold.quantity_of("grain").to_fraction()
    assert Fraction(0, 1) < loaded_grain <= Fraction(40, 1)

    snap = ai.fleet_telemetry_snapshot()["f_1_slow"]
    assert snap.total_departures == 3
    assert snap.empty_reposition_dispatches == 2
    assert snap.chained_empty_repositions == 1
    assert snap.trade_dispatches == 1
    assert snap.sum_trade_load_ratio == snap.sum_departure_load_ratio
    assert snap.sum_trade_cargo_space == loaded_grain
    assert snap.sum_trade_load_ratio / snap.trade_dispatches > (
        snap.sum_departure_load_ratio / snap.total_departures
    )


def test_realtime_intel_uses_pricing_reference_rate_for_local_production() -> None:
    """產區城市啟用本地產能價格參考權重後，RealtimeMarketIntelProvider 與市價買入報價一致。"""
    from dataclasses import replace

    chart = SeaChart(
        nodes=(
            SeaNode("port_prod", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_prod", "port_dest", Fraction(4, 1)),
    )
    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    base_cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(15, 1)},
    )
    cfg = replace(base_cfg, local_production_reference_weight=Fraction(1, 1))
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))

    # port_prod 消耗=10/天，但本地工坊日產=40/天 -> pricing_reference_rate=40/天
    # 庫存 600 = 15 天（依消耗 10 誤判為 60 天地板 2.00；依參考規模 40 正確為基準價 10.00）
    cities = {
        "port_prod": _build_city(
            city_id="port_prod",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
            workshops=(("ws_prod_grain", "grain", 40),),
        ),
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 10},
            poor_pop=10,
        ),
    }
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    ai = TrampTraderAI(config=_trader_ai_config())
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    prod_market = world.get_city("port_prod").market
    assert prod_market.daily_consumption.consumption_of("grain") == Fraction(10, 1)
    assert prod_market.pricing_reference_rate.consumption_of("grain") == Fraction(40, 1)
    assert prod_market.current_price("grain") == Fraction(10, 1)

    rt = RealtimeMarketIntelProvider()
    intel_prod = rt.get_city_intel(
        world, "port_prod", observer_port_id="port_prod", current_tick=1
    )
    assert intel_prod.daily_consumption.consumption_of("grain") == Fraction(40, 1)

    projected_price = intel_prod.price_model.price_at(
        "grain",
        intel_prod.stocks_by_good["grain"],
        intel_prod.daily_consumption.consumption_of("grain"),
        is_specialty=("grain" in intel_prod.specialty_goods),
    )
    assert projected_price == prod_market.current_price("grain") == Fraction(10, 1)

    # 測試預估 40 單位買入貨款與 CityMarket.quote_buy 精準一致（含向上取整）
    from silver_sim.fixed_point import MoneyRounding

    buy_qty = Quantity.from_whole(40, TEST_QTY_SCALE)
    expected_val = intel_prod.price_model.trade_value(
        "grain",
        intel_prod.stocks_by_good["grain"],
        intel_prod.stocks_by_good["grain"] - buy_qty,
        intel_prod.daily_consumption.consumption_of("grain"),
        is_specialty=False,
    )
    quote = prod_market.quote_buy("grain", buy_qty)
    assert quote.trade_amount == Money.from_fraction(
        expected_val, TEST_MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
    )


def _l3b_two_good_model() -> FiveBandPriceModel:
    return FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 2)),
            "timber": _profile(10, Fraction(1, 2)),
        }
    )


def test_trader_routes_and_delivers_to_zero_consumption_port_buy_order() -> None:
    """散商應識別僅靠 PortBuyOrder 掛單之 0 日消耗港，出發採購建材並靠港完成交貨撤單。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_origin", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_origin", "port_dest", Fraction(4, 1)),
    )
    model = _l3b_two_good_model()
    cfg_origin = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(15, 1)},
    )
    cfg_dest = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(15, 1)},
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_builder")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(10000, TEST_MONEY_SCALE))

    cities = {
        "port_origin": _build_city(
            city_id="port_origin",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_origin,
            price_model=model,
            tracked_goods=("grain", "timber"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 100, "timber": 500},
            poor_pop=10,
        ),
        # port_dest 平日完全不消耗 timber，只有施工 PortBuyOrder 收購 15 單位 timber
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_dest,
            price_model=model,
            tracked_goods=("grain", "timber"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 100, "timber": 0},
            poor_pop=10,
            construction_rules=_test_construction_rules(price_multiplier=Fraction(2, 1)),
            housing_zone_quota=_test_housing_quota(),
        ),
    }
    dest_city = cities["port_dest"]

    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    ship_type = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(15, 1),
        crew_wage_per_day=Fraction(8, 1),
    )
    fleets.create_fleet(
        "fleet_builder",
        owner_account=trader,
        port_id="port_origin",
        ships=(Ship("ship_1", ship_type),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(config=_trader_ai_config())
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    proj = dest_city.start_housing_construction(
        owner_account=dest_city.city_account,
        owner_warehouse=dest_city.city_warehouse,
        beds=40,
        required_materials={"timber": Quantity.from_whole(15, TEST_QTY_SCALE)},
        base_prices={"grain": Fraction(10, 1), "timber": Fraction(10, 1)},
        total_build_days=10,
        cash_cost=Money.zero(TEST_MONEY_SCALE),
        round_index=0,
    )

    # Tick 0：出航買 timber；distance=4, speed=2 -> Tick 2 抵達 port_dest 並交貨
    for _ in range(4):
        world.advance_tick()

    assert dest_city.buy_order_book.is_empty()
    assert dest_city.construction_manager is not None
    assert (
        dest_city.construction_manager.get_project(proj.project_id).status
        is ConstructionStatus.BUILDING
    )
    assert ai.telemetry.buy_order_deliveries == 1
    assert ai.fleet_telemetry_snapshot()["fleet_builder"].buy_order_delivered_qty_raw == (
        Quantity.from_whole(15, TEST_QTY_SCALE).raw
    )
    assert ledger.verify_conservation().imbalance.raw == 0


def test_trader_arrival_sale_tiebreak_prefers_buy_order_and_splits_higher_market() -> None:
    """到港賣貨時同價優先填 PortBuyOrder；開放市場嚴格更高時先賣市場至跌到單價再交收購單。"""
    from silver_sim.fleet import fleet_buy_from_market

    chart = SeaChart(
        nodes=(
            SeaNode("port_origin", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_origin", "port_dest", Fraction(2, 1)),
    )
    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(15, 1)},
    )

    # Case A：同價優先（port_dest 市價 = 10，收購單 max_unit_price = 10）
    ledger_a = Ledger(money_scale=TEST_MONEY_SCALE)
    gov_a = AccountId(AccountType.GOV, "gov")
    trader_a = AccountId(AccountType.TRADER, "trader_a")
    ledger_a.register_account(gov_a, Money.zero(TEST_MONEY_SCALE))
    ledger_a.register_account(trader_a, Money.from_whole(10000, TEST_MONEY_SCALE))
    cities_a = {
        "port_origin": _build_city(
            city_id="port_origin",
            ledger=ledger_a,
            gov=gov_a,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 500},
            poor_pop=10,
        ),
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger_a,
            gov=gov_a,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            # daily=10, 非特產 Band 2=[10,20] 中心=15 天 -> stock=150 精準等於市價 10.0
            initial_stocks_whole={"grain": 150},
            poor_pop=10,
            construction_rules=_test_construction_rules(
                price_multiplier=Fraction(1, 1),
                city_safety_reserve_days=Fraction(100, 1),
            ),
            housing_zone_quota=_test_housing_quota(),
        ),
    }
    dest_a = cities_a["port_dest"]
    assert dest_a.market.current_price("grain") == Fraction(10, 1)
    fleets_a = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    ship_type = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(20, 1),
        crew_wage_per_day=Fraction(8, 1),
    )
    fl_a = fleets_a.create_fleet(
        "f_tie",
        owner_account=trader_a,
        port_id="port_origin",
        ships=(Ship("s_tie", ship_type),),
        sea_chart=chart,
    )
    # 讓 f_tie 載便宜穀物（地板 2 元）在 port_dest 靠港
    fleet_buy_from_market(
        fleet=fl_a,
        market=cities_a["port_origin"].market,
        round_index=0,
        current_tick=0,
        good_id="grain",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1, 1),
    )
    fleets_a.depart_fleet(
        fleet_id="f_tie",
        destination_port_id="port_dest",
        sea_chart=chart,
        current_tick=0,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
    )
    ai_a = TrampTraderAI(config=_trader_ai_config())
    world_a = MultiCityWorld(
        config=_world_config(port_min_stay_ticks=1),
        sea_chart=chart,
        ledger=ledger_a,
        cities=cities_a,
        fleet_registry=fleets_a,
        trader_ai_handler=ai_a,
    )
    dest_a.start_housing_construction(
        owner_account=dest_a.city_account,
        owner_warehouse=dest_a.city_warehouse,
        beds=40,
        required_materials={"grain": Quantity.from_whole(5, TEST_QTY_SCALE)},
        base_prices={"grain": Fraction(10, 1)},
        total_build_days=10,
        cash_cost=Money.zero(TEST_MONEY_SCALE),
        round_index=0,
    )
    world_a.advance_tick()
    assert fl_a.current_port_id == "port_dest"
    # 同價下先填滿 5 單位 PortBuyOrder（進入施工消耗不進倉庫），剩下 5 單位再賣給開放市場
    assert dest_a.buy_order_book.is_empty()
    assert ai_a.telemetry.buy_order_deliveries == 1
    assert ai_a.fleet_telemetry_snapshot()["f_tie"].buy_order_delivered_qty_raw == (
        Quantity.from_whole(5, TEST_QTY_SCALE).raw
    )
    assert dest_a.city_warehouse.quantity_of("grain") == Quantity.from_whole(155, TEST_QTY_SCALE)

    # Case B：開放市場嚴格更高（Band 1 8d stock=80 > 10.25 vs 收購單 10 元），先賣 70 市場壓至 10 元後再交 30 給收購單、餘 20 賣市場
    ledger_b = Ledger(money_scale=TEST_MONEY_SCALE)
    gov_b = AccountId(AccountType.GOV, "gov")
    trader_b = AccountId(AccountType.TRADER, "trader_b")
    ledger_b.register_account(gov_b, Money.zero(TEST_MONEY_SCALE))
    ledger_b.register_account(trader_b, Money.from_whole(10000, TEST_MONEY_SCALE))
    cities_b = {
        "port_origin": _build_city(
            city_id="port_origin",
            ledger=ledger_b,
            gov=gov_b,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 500},
            poor_pop=10,
        ),
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger_b,
            gov=gov_b,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 80},
            poor_pop=10,
            construction_rules=_test_construction_rules(
                price_multiplier=Fraction(1, 1),
                city_safety_reserve_days=Fraction(100, 1),
            ),
            housing_zone_quota=_test_housing_quota(),
        ),
    }
    dest_b = cities_b["port_dest"]
    fleets_b = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    ship_type_big = ShipTypeSpec(
        ship_type_id="carrack",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(150, 1),
        crew_wage_per_day=Fraction(8, 1),
    )
    fl_b = fleets_b.create_fleet(
        "f_split",
        owner_account=trader_b,
        port_id="port_origin",
        ships=(Ship("s_split", ship_type_big),),
        sea_chart=chart,
    )
    fleet_buy_from_market(
        fleet=fl_b,
        market=cities_b["port_origin"].market,
        round_index=0,
        current_tick=0,
        good_id="grain",
        quantity=Quantity.from_whole(120, TEST_QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1, 1),
    )
    fleets_b.depart_fleet(
        fleet_id="f_split",
        destination_port_id="port_dest",
        sea_chart=chart,
        current_tick=0,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
    )
    ai_b = TrampTraderAI(config=_trader_ai_config())
    world_b = MultiCityWorld(
        config=_world_config(port_min_stay_ticks=1),
        sea_chart=chart,
        ledger=ledger_b,
        cities=cities_b,
        fleet_registry=fleets_b,
        trader_ai_handler=ai_b,
    )
    dest_b.start_housing_construction(
        owner_account=dest_b.city_account,
        owner_warehouse=dest_b.city_warehouse,
        beds=40,
        required_materials={"grain": Quantity.from_whole(30, TEST_QTY_SCALE)},
        base_prices={"grain": Fraction(10, 1)},
        total_build_days=10,
        cash_cost=Money.zero(TEST_MONEY_SCALE),
        round_index=0,
    )
    world_b.advance_tick()
    # 到港賣 120 單位：80->150 賣開放市場 70 單位跌至 10 元，再交 30 單位給收購單（不進倉庫），餘 20 單位賣市場（150->170）
    assert dest_b.buy_order_book.is_empty()
    assert ai_b.fleet_telemetry_snapshot()["f_split"].buy_order_delivered_qty_raw == (
        Quantity.from_whole(30, TEST_QTY_SCALE).raw
    )
    assert dest_b.city_warehouse.quantity_of("grain") == Quantity.from_whole(170, TEST_QTY_SCALE)


def test_trader_buy_order_no_cross_fleet_reservation_and_graceful_fallback() -> None:
    """他船在途貨與預回購嚴格不預扣 PortBuyOrder（堅守不全知）；搶單落敗船到港平滑轉走市場與 7A。"""
    from silver_sim.trader_ai import _build_projected_intel_maps

    chart = SeaChart(
        nodes=(
            SeaNode("port_origin", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_origin", "port_dest", Fraction(4, 1)),
    )
    model = _l3b_two_good_model()
    cfg_origin = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(15, 1)},
    )
    cfg_dest = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(15, 1)},
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    t1 = AccountId(AccountType.TRADER, "trader_1")
    t2 = AccountId(AccountType.TRADER, "trader_2")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(t1, Money.from_whole(10000, TEST_MONEY_SCALE))
    ledger.register_account(t2, Money.from_whole(10000, TEST_MONEY_SCALE))

    cities = {
        "port_origin": _build_city(
            city_id="port_origin",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_origin,
            price_model=model,
            tracked_goods=("grain", "timber"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 100, "timber": 500},
            poor_pop=10,
        ),
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg_dest,
            price_model=model,
            tracked_goods=("grain", "timber"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 100, "timber": 0},
            poor_pop=10,
            construction_rules=_test_construction_rules(price_multiplier=Fraction(2, 1)),
            housing_zone_quota=_test_housing_quota(),
        ),
    }
    dest_city = cities["port_dest"]

    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    s_fast = ShipTypeSpec(
        ship_type_id="fast",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(10, 1),
        crew_wage_per_day=Fraction(4, 1),
    )
    s_slow = ShipTypeSpec(
        ship_type_id="slow",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(10, 1),
        crew_wage_per_day=Fraction(4, 1),
    )
    f1 = fleets.create_fleet("f1", owner_account=t1, port_id="port_origin", ships=(Ship("s1", s_fast),), sea_chart=chart)
    f2 = fleets.create_fleet("f2", owner_account=t2, port_id="port_origin", ships=(Ship("s2", s_slow),), sea_chart=chart)

    ai_cfg = TraderAIConfig(
        min_dispatch_profit=Fraction(1, 1),
        min_dispatch_roi=Fraction(1, 100),
        idle_recheck_ticks=1,
        hop_discount_step=Fraction(5, 100),
        min_discount_floor_ratio=Fraction(50, 100),
        max_cargo_hops=2,
        max_cargo_hold_ticks=48,
        in_transit_cargo_discount_ratio=Fraction(1, 1),
    )
    ai = TrampTraderAI(config=ai_cfg)
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    dest_city.start_housing_construction(
        owner_account=dest_city.city_account,
        owner_warehouse=dest_city.city_warehouse,
        beds=40,
        required_materials={"timber": Quantity.from_whole(10, TEST_QTY_SCALE)},
        base_prices={"grain": Fraction(10, 1), "timber": Fraction(10, 1)},
        total_build_days=10,
        cash_cost=Money.zero(TEST_MONEY_SCALE),
        round_index=0,
    )

    # Tick 0：兩船同時看到相同的 PortBuyOrder 出航
    world.advance_tick()
    assert f1.status is FleetStatus.SAILING and f2.status is FleetStatus.SAILING

    # 直接檢查 _build_projected_intel_maps：雖然 f1 正在載 10 timber 飛向 port_dest，但嚴禁扣減 f2 可見之 buy_orders_by_good
    rt = RealtimeMarketIntelProvider()
    raw_intel = rt.get_all_city_intel(world, observer_port_id="port_origin", current_tick=world.current_tick)
    sell_intel, future_buy_intel = _build_projected_intel_maps(
        world=world,
        raw_intel=raw_intel,
        exclude_fleet_id="f2",
        config=ai_cfg,
        planned_returns={},
    )
    assert sell_intel["port_dest"].buy_orders_of("timber") == raw_intel["port_dest"].buy_orders_of("timber")
    assert future_buy_intel["port_dest"].buy_orders_of("timber") == raw_intel["port_dest"].buy_orders_of("timber")

    # 推進數天：f1 先到吃光單，f2 晚到搶輸，靠 7A／就地或返航清倉不當機、無僵屍船
    for _ in range(72):
        world.advance_tick()

    assert dest_city.buy_order_book.is_empty()
    assert ai.fleet_telemetry_snapshot()["f1"].buy_order_deliveries == 1
    assert ai.fleet_telemetry_snapshot()["f2"].buy_order_deliveries == 0
    assert ai.telemetry.stop_loss_local_liquidations >= 1 or f2.cargo_hold.list_active_goods() == ()
    assert ledger.verify_conservation().imbalance.raw == 0


def _build_projection_test_world(
    *,
    projection_ratio: Fraction,
    dest_workshops: tuple[tuple[str, str, int], ...] = (),
) -> tuple[MultiCityWorld, TrampTraderAI, AccountId, Ledger]:
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(168, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 1))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_a": _build_city(
            city_id="port_a",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 240},
            poor_pop=10,
            workshops=(("ws_a_grain", "grain", 20),),
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 150},
            poor_pop=10,
            workshops=dest_workshops,
        ),
    }
    ship_spec = ShipTypeSpec(
        ship_type_id="junk",
        speed_cells_per_tick=Fraction(1, 1),
        cargo_capacity=Fraction(100, 1),
        crew_wage_per_day=Fraction(1, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleets.create_fleet(
        "f_proj",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(
        config=TraderAIConfig(
            min_dispatch_profit=Fraction(1, 1),
            min_dispatch_roi=Fraction(1, 100),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(5, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=2,
            max_cargo_hold_ticks=336,
            voyage_consumption_projection_ratio=projection_ratio,
        )
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    return world, ai, trader, ledger


def test_voyage_consumption_projection_enables_earlier_shipment_and_larger_load() -> None:
    """關閉到港淨耗預估時 7 天長途不划算按兵不動；開啟後依實質在途淨消耗提前大批量出航。"""
    world_off, ai_off, _, _ = _build_projection_test_world(
        projection_ratio=Fraction(0, 1)
    )
    world_off.advance_tick()
    fl_off = world_off.fleet_registry.get_fleet("f_proj")
    assert fl_off.status is FleetStatus.DOCKED
    assert ai_off.telemetry.trade_dispatches == 0

    world_on, ai_on, _, ledger_on = _build_projection_test_world(
        projection_ratio=Fraction(1, 1)
    )
    world_on.advance_tick()
    fl_on = world_on.fleet_registry.get_fleet("f_proj")
    assert fl_on.status is FleetStatus.SAILING
    assert fl_on.cargo_hold.quantity_of("grain").raw > 0
    assert ai_on.telemetry.trade_dispatches == 1
    assert ledger_on.verify_conservation().imbalance.raw == 0


def test_voyage_consumption_projection_respects_local_production_zero_net_drawdown() -> None:
    """目的港本地未封存工坊日產能 >= 日消耗時淨消耗歸零，即使開啟預估亦不會憑空扣減或錯運產地。"""
    world, ai, _, _ = _build_projection_test_world(
        projection_ratio=Fraction(1, 1),
        dest_workshops=(("ws_b_grain", "grain", 12),),
    )
    rt = RealtimeMarketIntelProvider()
    intel_b = rt.get_city_intel(
        world, "port_b", observer_port_id="port_a", current_tick=0
    )
    assert intel_b.local_production_of("grain") == Fraction(12, 1)
    assert intel_b.true_consumption_of("grain") == Fraction(10, 1)
    assert intel_b.net_daily_drawdown_of("grain") == Fraction(0, 1)

    world.advance_tick()
    fl = world.fleet_registry.get_fleet("f_proj")
    assert fl.status is FleetStatus.DOCKED
    assert ai.telemetry.trade_dispatches == 0


def test_fleet_telemetry_records_goods_bought_qty_raw_by_good_matching_total() -> None:
    """驗證船隊遙測分貨裝船量加總與總買入量及在艙數量完全一致。"""
    world, ai, _, _ = _build_projection_test_world(projection_ratio=Fraction(1, 1))
    world.advance_tick()
    fl = world.fleet_registry.get_fleet("f_proj")
    snap = ai.fleet_telemetry_snapshot()["f_proj"]
    assert snap.trade_dispatches == 1
    assert snap.goods_bought_qty_raw > 0
    assert sum(snap.goods_bought_qty_raw_by_good.values()) == snap.goods_bought_qty_raw
    assert snap.goods_bought_qty_raw_by_good["grain"] == snap.goods_bought_qty_raw
    assert fl.cargo_hold.quantity_of("grain").raw == snap.goods_bought_qty_raw


def test_leftover_eta_guard_blocks_expiring_normal_voyage_and_triggers_stop_loss() -> None:
    """驗證高齡剩貨防呆：剩貨已持 12 天（距 14 天上限剩 2 天）時，拒走 3 天遠航並就地斬倉，或允許改走 1 天近航。"""
    from silver_sim.fleet import Fleet
    from silver_sim.sea_chart import SeaLane

    def _run_case(*, include_near_port: bool) -> tuple[Fleet, TrampTraderAI]:
        nodes: list[SeaNode] = [
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_far", SeaNodeType.PORT),
        ]
        lanes: list[SeaLane] = list(
            SeaChart.bidirectional_lane("port_a", "port_far", Fraction(72, 1))
        )
        if include_near_port:
            nodes.append(SeaNode("port_near", SeaNodeType.PORT))
            lanes.extend(
                SeaChart.bidirectional_lane("port_a", "port_near", Fraction(24, 1))
            )
        chart = SeaChart(nodes=tuple(nodes), lanes=tuple(lanes))
        ledger = Ledger(money_scale=TEST_MONEY_SCALE, trader_allow_negative_buy=False)
        gov = AccountId(AccountType.GOV, "gov")
        trader = AccountId(AccountType.TRADER, "tr_eta")
        ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(trader, Money.from_whole(10000, TEST_MONEY_SCALE))

        model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 1))})
        cfg = _city_sim_config(
            per_capita_poor={"grain": Fraction(1, 1)},
            shortage_penalties_poor={"grain": Fraction(10, 1)},
        )
        cities = {
            "port_a": _build_city(
                city_id="port_a",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain",),
                specialty_goods=frozenset({"grain"}),
                initial_stocks_whole={"grain": 600},
                poor_pop=10,
            ),
            "port_far": _build_city(
                city_id="port_far",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain",),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 10},
                poor_pop=10,
            ),
        }
        if include_near_port:
            cities["port_near"] = _build_city(
                city_id="port_near",
                ledger=ledger,
                gov=gov,
                sim_cfg=cfg,
                price_model=model,
                tracked_goods=("grain",),
                specialty_goods=frozenset(),
                initial_stocks_whole={"grain": 50},
                poor_pop=10,
            )

        ship_spec = ShipTypeSpec(
            ship_type_id="junk",
            speed_cells_per_tick=Fraction(1, 1),
            cargo_capacity=Fraction(100, 1),
            crew_wage_per_day=Fraction(1, 1),
        )
        fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        fl = fleets.create_fleet(
            "f_eta",
            owner_account=trader,
            port_id="port_a",
            ships=(Ship("s1", ship_spec),),
            sea_chart=chart,
            arrived_tick=0,
            home_port_id="port_a",
        )
        # 裝入高價剩貨（均價 200 元 > 本地低價，確保靠港普通保本賣出不會賣掉），已持 12 天（loaded_tick=0）
        fl.cargo_hold.deposit_with_total_cost(
            "grain",
            Quantity.from_whole(10, TEST_QTY_SCALE),
            Money.from_whole(2000, TEST_MONEY_SCALE),
            source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=0),
        )
        ai = TrampTraderAI(
            config=TraderAIConfig(
                min_dispatch_profit=Fraction(1, 1),
                min_dispatch_roi=Fraction(1, 100),
                idle_recheck_ticks=6,
                hop_discount_step=Fraction(5, 100),
                min_discount_floor_ratio=Fraction(50, 100),
                max_cargo_hops=4,
                max_cargo_hold_ticks=336,
                include_port_stay_in_score=True,
                compare_empty_reposition_against_local=True,
            )
        )
        world = MultiCityWorld(
            config=_world_config(),
            sea_chart=chart,
            ledger=ledger,
            cities=cities,
            fleet_registry=fleets,
            trader_ai_handler=ai,
        )
        # 於 tick=288（剩貨已持有 12 天，距 14 天上限僅剩 48 tick）執行靠港決策
        ai.handle_docked_trader_fleet(world, fl, port_id="port_a", current_tick=288)
        assert ledger.verify_conservation().imbalance.raw == 0
        return fl, ai

    # 情境 A：僅有 3 天遠港 port_far（288+72=360 > 336）-> 拒帶高齡剩貨遠航，觸發本地 7A 斬倉清空後才載新貨啟航
    fl_far_only, ai_far_only = _run_case(include_near_port=False)
    assert ai_far_only.telemetry.stop_loss_local_liquidations == 1
    assert fl_far_only.status is FleetStatus.SAILING
    assert fl_far_only.voyage is not None
    assert fl_far_only.voyage.route.destination_port_id == "port_far"
    new_age = fl_far_only.cargo_hold.lot_age_of("grain")
    assert new_age is not None
    assert new_age.first_loaded_tick == 288

    # 情境 B：另有 1 天近港 port_near（288+24=312 <= 336）-> 過濾 port_far、不需斬倉直接走短程 port_near
    fl_with_near, ai_with_near = _run_case(include_near_port=True)
    assert ai_with_near.telemetry.stop_loss_local_liquidations == 0
    assert fl_with_near.status is FleetStatus.SAILING
    assert fl_with_near.voyage is not None
    assert fl_with_near.voyage.route.destination_port_id == "port_near"


def test_dynamic_same_type_fleet_expansion_on_dock_reserve_cap_and_conservation() -> None:
    """驗證 L3B-v6 散商極簡動態原地加掛同型船：滿載達標掛牌、預備金門檻、停港扣款 SHIP_PURCHASE、上限封頂與零金錢誤差。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_origin", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_origin", "port_dest", Fraction(2, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader_rich = AccountId(AccountType.TRADER, "tr_rich")
    trader_poor = AccountId(AccountType.TRADER, "tr_poor")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    # rich：22,000 >= 3,500 + 15,000 足以加掛 2 艘（但受 max_ships_per_fleet=2 上限最多只加 1 艘）
    ledger.register_account(trader_rich, Money.from_whole(22000, TEST_MONEY_SCALE))
    # poor：16,000 < 3,500 + 15,000 預備金不足，不可加掛
    ledger.register_account(trader_poor, Money.from_whole(16000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_origin": _build_city(
            city_id="port_origin",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 10},
            poor_pop=10,
        ),
    }

    ship_spec = ShipTypeSpec(
        ship_type_id="small_junk",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
        min_crew=8,
        standard_crew=12,
        max_crew=16,
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fl_rich = fleets.create_fleet(
        "f_rich",
        owner_account=trader_rich,
        port_id="port_origin",
        ships=(Ship("s_r1", ship_spec, crew_count=12),),
        sea_chart=chart,
        arrived_tick=0,
    )
    fl_poor = fleets.create_fleet(
        "f_poor",
        owner_account=trader_poor,
        port_id="port_origin",
        ships=(Ship("s_p1", ship_spec, crew_count=12),),
        sea_chart=chart,
        arrived_tick=0,
    )

    exp_cfg = FleetExpansionConfig(
        enabled=True,
        review_interval_days=30,
        min_recent_trade_load_ratio=Fraction(65, 100),
        max_ships_per_fleet=2,
        cash_reserve_after_purchase=Fraction(15000, 1),
        ship_purchase_cost_by_type={"small_junk": Fraction(3500, 1)},
    )
    ai = TrampTraderAI(
        config=TraderAIConfig(
            min_dispatch_profit=Fraction(1, 1),
            min_dispatch_roi=Fraction(1, 100),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(5, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=4,
            max_cargo_hold_ticks=336,
            fleet_expansion=exp_cfg,
        )
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # 注入過去 30 天視窗內高滿載記錄（80% >= 65%）
    ai._exp_window_trade_dispatches["f_rich"] = 2  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_rich"] = Fraction(16, 10)  # noqa: SLF001
    ai._exp_window_trade_dispatches["f_poor"] = 2  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_poor"] = Fraction(16, 10)  # noqa: SLF001

    # 非第 30 天（day=29）不觸發巡檢
    ai.review_fleet_expansions(world, day_index=29)
    assert len(fl_rich.ships) == 1
    assert len(fl_poor.ships) == 1

    # 第 30 天巡檢：f_rich 現金夠且停港 -> 立即扣 3,500 元加掛第 2 艘；f_poor 現金不足不買
    ai.review_fleet_expansions(world, day_index=30)
    rich_after_30 = fleets.get_fleet("f_rich")
    poor_after_30 = fleets.get_fleet("f_poor")
    assert len(rich_after_30.ships) == 2
    assert rich_after_30.total_cargo_capacity == Fraction(100, 1)
    assert ledger.balance_of(trader_rich) == Money.from_whole(18500, TEST_MONEY_SCALE)
    assert len(poor_after_30.ships) == 1
    assert ledger.balance_of(trader_poor) == Money.from_whole(16000, TEST_MONEY_SCALE)

    # 驗證遙測、水手紅線登錄與 SHIP_PURCHASE 分類帳
    added = ai.added_ship_crews()
    assert len(added) == 1
    assert list(added.values()) == [12]
    assert ai.telemetry.ships_added == 1
    assert ai.telemetry.crew_added == 12
    assert ai.telemetry.ship_purchase_spend_raw == Money.from_whole(
        3500, TEST_MONEY_SCALE
    ).raw
    assert any(
        e.category is MoneyFlowCategory.SHIP_PURCHASE for e in ledger.entries
    )

    # 第 60 天再檢：f_rich 已達 max_ships_per_fleet=2 不再加掛；
    ai._exp_window_trade_dispatches["f_rich"] = 2  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_rich"] = Fraction(18, 10)  # noqa: SLF001
    ai.review_fleet_expansions(world, day_index=60)
    assert len(fleets.get_fleet("f_rich").ships) == 2
    assert ai.telemetry.ships_added == 1
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_fleet_expansion_four_guardrails_and_post_expansion_reset() -> None:
    """驗證散商造船四道自適應護欄（60 天/單次 1 艘/0.82+6 趟與擴編後重計/保留盈餘與正營運淨利/動態周轉金）與 7A 軌別拆解。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_origin", SeaNodeType.PORT),
            SeaNode("port_dest", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_origin", "port_dest", Fraction(2, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader_main = AccountId(AccountType.TRADER, "tr_main")
    trader_loss = AccountId(AccountType.TRADER, "tr_loss")
    trader_burn = AccountId(AccountType.TRADER, "tr_burn")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader_main, Money.from_whole(22000, TEST_MONEY_SCALE))
    ledger.register_account(trader_loss, Money.from_whole(40000, TEST_MONEY_SCALE))
    ledger.register_account(trader_burn, Money.from_whole(32000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 2))})
    cfg = _city_sim_config(
        per_capita_poor={"grain": Fraction(1, 1)},
        shortage_penalties_poor={"grain": Fraction(10, 1)},
    )
    cities = {
        "port_origin": _build_city(
            city_id="port_origin",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "port_dest": _build_city(
            city_id="port_dest",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 10},
            poor_pop=10,
        ),
    }
    city_origin_acct = AccountId(AccountType.CITY, "port_origin")
    # 供市場合法 MARKET_TRADE 盈利測試進帳
    ledger.transfer(
        0,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=city_origin_acct,
            amount=Money.from_whole(100000, TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="test_seed_city",
        ),
    )

    ship_spec = ShipTypeSpec(
        ship_type_id="small_junk",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(50, 1),
        crew_wage_per_day=Fraction(5, 1),
        min_crew=8,
        standard_crew=12,
        max_crew=16,
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleets.create_fleet(
        "f_main_low",
        owner_account=trader_main,
        port_id="port_origin",
        ships=(Ship("s_ml1", ship_spec, crew_count=12),),
        sea_chart=chart,
        arrived_tick=0,
    )
    fleets.create_fleet(
        "f_main_hi",
        owner_account=trader_main,
        port_id="port_origin",
        ships=(Ship("s_mh1", ship_spec, crew_count=12),),
        sea_chart=chart,
        arrived_tick=0,
    )
    fleets.create_fleet(
        "f_loss",
        owner_account=trader_loss,
        port_id="port_origin",
        ships=(Ship("s_l1", ship_spec, crew_count=12),),
        sea_chart=chart,
        arrived_tick=0,
    )
    fleets.create_fleet(
        "f_burn",
        owner_account=trader_burn,
        port_id="port_origin",
        ships=(Ship("s_b1", ship_spec, crew_count=12),),
        sea_chart=chart,
        arrived_tick=0,
    )

    exp_cfg = FleetExpansionConfig(
        enabled=True,
        review_interval_days=60,
        min_recent_trade_load_ratio=Fraction(82, 100),
        max_ships_per_fleet=8,
        max_new_ships_per_trader_per_review=1,
        min_trips_since_last_expansion=6,
        cash_reserve_after_purchase=Fraction(24000, 1),
        working_capital_per_existing_ship=Fraction(2500, 1),
        require_retained_earnings_only=True,
        require_positive_recent_operating_profit=True,
        ship_purchase_cost_by_type={"small_junk": Fraction(3500, 1)},
    )
    ai = TrampTraderAI(
        config=TraderAIConfig(
            min_dispatch_profit=Fraction(1, 1),
            min_dispatch_roi=Fraction(1, 100),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(5, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=4,
            max_cargo_hold_ticks=336,
            fleet_expansion=exp_cfg,
        ),
        advisor_config=TraderAdvisorConfig(enabled=True),
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # 1) 第 30 天（非 60 天倍數）不得觸發擴編
    ai._exp_window_trade_dispatches["f_main_hi"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_hi"] = Fraction(54, 10)  # noqa: SLF001
    assert ai.review_fleet_expansions(world, day_index=30) == 0

    # 2) 第 60 天檢查各項攔截：
    # - f_main_low：4 趟（< 6 趟）保留累計、暫不評估
    # - f_main_hi：6 趟但平均 0.80 < 0.82，不達標且重置視窗
    # - f_loss：滿載 0.95 且現金 40,000，但近期水手薪資造成營運淨利 -100 <= 0 -> 禁止買船
    # - f_burn：初期本金 32,000，賺 +1,000（余 33,000 >= 動態周轉 26,500+3,500），但扣船價後 29,500 < 本金 32,000 -> 嚴禁啃老本攔截
    ai._exp_window_trade_dispatches["f_main_low"] = 4  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_low"] = Fraction(38, 10)  # noqa: SLF001
    ai._exp_window_trade_dispatches["f_main_hi"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_hi"] = Fraction(48, 10)  # noqa: SLF001
    ai._exp_window_trade_dispatches["f_loss"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_loss"] = Fraction(57, 10)  # noqa: SLF001
    ai._exp_window_trade_dispatches["f_burn"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_burn"] = Fraction(57, 10)  # noqa: SLF001

    ledger.transfer(
        45,
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=trader_loss,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money.from_whole(100, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_loss",
        ),
    )
    ledger.transfer(
        45,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_origin_acct,
            to_account=trader_burn,
            amount=Money.from_whole(1000, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_burn_profit",
        ),
    )
    assert ai.review_fleet_expansions(world, day_index=60) == 0
    assert ai._exp_window_trade_dispatches.get("f_main_low") == 4  # noqa: SLF001
    assert "f_main_hi" not in ai._exp_window_trade_dispatches  # noqa: SLF001
    assert len(fleets.get_fleet("f_loss").ships) == 1
    assert len(fleets.get_fleet("f_burn").ships) == 1

    # 3) 第 120 天：動態周轉金隨總船數（trader_main 現有 2 艘 -> 須留 24,000 + 2*2,500 = 29,000）攔截
    # trader_main 獲利 +9,000（餘額 31,000）：買船後 27,500 >= 22,000（初始）且 >= 24,000（基礎），但 < 29,000（含 2 艘動態周轉金）
    ledger.transfer(
        90,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_origin_acct,
            to_account=trader_main,
            amount=Money.from_whole(9000, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_main_gain_1",
        ),
    )
    ai._exp_window_trade_dispatches["f_main_low"] = (  # noqa: SLF001
        ai._exp_window_trade_dispatches.get("f_main_low", 0) + 2  # noqa: SLF001
    )
    ai._exp_window_trade_load_sum["f_main_low"] = (  # noqa: SLF001
        ai._exp_window_trade_load_sum.get("f_main_low", Fraction(0)) + Fraction(17, 10)  # noqa: SLF001
    )
    ai._exp_window_trade_dispatches["f_main_hi"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_hi"] = Fraction(57, 10)  # noqa: SLF001
    assert ai.review_fleet_expansions(world, day_index=120) == 0
    assert len(fleets.get_fleet("f_main_hi").ships) == 1
    assert len(fleets.get_fleet("f_main_low").ships) == 1

    # 4) 第 180 天：補獲利 +4,000（餘額 35,000；買後 31,500 >= 29,000 且 >= 22,000），兩隊同達標時只買滿載率最高之 1 隊並重置該隊視窗
    ledger.transfer(
        150,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_origin_acct,
            to_account=trader_main,
            amount=Money.from_whole(4000, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_main_gain_2",
        ),
    )
    ai._exp_window_trade_dispatches["f_main_low"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_low"] = Fraction(51, 10)  # noqa: SLF001  # 0.85
    ai._exp_window_trade_dispatches["f_main_hi"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_hi"] = Fraction(57, 10)  # noqa: SLF001  # 0.95
    assert ai.review_fleet_expansions(world, day_index=180) == 1
    assert len(fleets.get_fleet("f_main_hi").ships) == 2
    assert len(fleets.get_fleet("f_main_low").ships) == 1
    assert ai._exp_window_trade_dispatches.get("f_main_hi") == 0  # noqa: SLF001
    assert ai._exp_window_trade_load_sum.get("f_main_hi") == Fraction(0)  # noqa: SLF001

    # 5) 擴編後重置保護（須在新船數規模重跑滿 6 趟）：第 240 天 f_main_hi 僅跑 5 趟（< 6 趟）不買，並保留 5 趟累計至第 300 天；
    # 同時累積獲利 +4,000（餘額 35,500），且 3 艘船動態周轉金門檻已升至 24,000 + 3*2,500 = 31,500
    ledger.transfer(
        210,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_origin_acct,
            to_account=trader_main,
            amount=Money.from_whole(4000, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_main_gain_3",
        ),
    )
    ai._exp_window_trade_dispatches["f_main_hi"] = 5  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_hi"] = Fraction(5, 1)  # noqa: SLF001
    assert ai.review_fleet_expansions(world, day_index=240) == 0
    assert len(fleets.get_fleet("f_main_hi").ships) == 2
    assert ai._exp_window_trade_dispatches.get("f_main_hi") == 5  # noqa: SLF001

    # f_main_hi 再跑第 6 趟後於第 300 天准購第 3 艘（餘額 35,500 - 3,500 = 32,000 >= 24,000 + 3*2,500 = 31,500）
    ledger.transfer(
        270,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_origin_acct,
            to_account=trader_main,
            amount=Money.from_whole(1, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_main_gain_4",
        ),
    )
    ai._exp_window_trade_dispatches["f_main_hi"] += 1  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_main_hi"] += Fraction(1, 1)  # noqa: SLF001
    assert ai.review_fleet_expansions(world, day_index=300) == 1
    assert len(fleets.get_fleet("f_main_hi").ships) == 3

    # 5b) 驗證開局本金 > 基礎儲備金（trader_burn=32,000 > 24,000）時，周轉金基底須錨定 max(24000, 32000)=32,000：
    # trader_burn 目前現金 33,000；再賺 +3,500（總餘額 36,500；買船後剩 33,000 >= 32,000 初始本金且 >= 26,500 未錨定門檻），
    # 因 33,000 < max(24,000, 32,000) + 2,500*1 = 34,500 仍須被攔截；再補賺 +1,500（買船後剩 34,500）於第 420 天才准加購第 2 艘
    ledger.transfer(
        330,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_origin_acct,
            to_account=trader_burn,
            amount=Money.from_whole(3500, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_burn_anchor_block",
        ),
    )
    ai._exp_window_trade_dispatches["f_burn"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_burn"] = Fraction(57, 10)  # noqa: SLF001
    assert ai.review_fleet_expansions(world, day_index=360) == 0
    assert len(fleets.get_fleet("f_burn").ships) == 1

    ledger.transfer(
        390,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_origin_acct,
            to_account=trader_burn,
            amount=Money.from_whole(1500, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="test_burn_anchor_pass",
        ),
    )
    ai._exp_window_trade_dispatches["f_burn"] = 6  # noqa: SLF001
    ai._exp_window_trade_load_sum["f_burn"] = Fraction(57, 10)  # noqa: SLF001
    assert ai.review_fleet_expansions(world, day_index=420) == 1
    assert len(fleets.get_fleet("f_burn").ships) == 2
    assert ledger.balance_of(trader_burn) == Money.from_whole(34500, TEST_MONEY_SCALE)

    # 6) 驗證 7A 現地斬倉在班輪 vs 機動船隊的遙測精確拆解
    fl_hi = fleets.get_fleet("f_main_hi")
    fl_lo = fleets.get_fleet("f_main_low")
    ai._mandates["f_main_hi"] = FleetMandate(  # noqa: SLF001
        fleet_id="f_main_hi",
        role=MandateRole.STAPLE_FEEDER_LOOP,
        loop_ports=("port_origin", "port_dest"),
        focus_goods=("grain",),
        issued_tick=0,
        expected_daily_score=10,
        reason_tag="test_liner",
    )
    ai._mandates["f_main_low"] = FleetMandate(  # noqa: SLF001
        fleet_id="f_main_low",
        role=MandateRole.OPPORTUNIST_ROAMER,
        loop_ports=(),
        focus_goods=(),
        issued_tick=0,
        expected_daily_score=10,
        reason_tag="test_roamer",
    )
    ai._record_stop_loss_local_liquidation(  # noqa: SLF001
        fleet=fl_hi,
        stats=ai._get_fleet_stats(fl_hi),  # noqa: SLF001
        sold_qty_raw=5000,
    )
    ai._record_stop_loss_local_liquidation(  # noqa: SLF001
        fleet=fl_lo,
        stats=ai._get_fleet_stats(fl_lo),  # noqa: SLF001
        sold_qty_raw=3000,
    )
    assert ai.telemetry.stop_loss_local_liquidations == 2
    assert ai.telemetry.liner_stop_loss_local_liquidations == 1
    assert ai.telemetry.roamer_stop_loss_local_liquidations == 1
    assert ai.telemetry.liner_stop_loss_local_sold_qty_raw == 5000
    assert ai.telemetry.roamer_stop_loss_local_sold_qty_raw == 3000
    assert ai.telemetry.stop_loss_local_sold_qty_raw == 8000

    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


