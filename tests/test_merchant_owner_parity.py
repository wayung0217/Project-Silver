"""G27A 雙端商號業主平權專項測試：
1. TRADER 私家邏輯商棧、倉船免稅互搬與跨商號／跨型別隔離檢核。
2. TRADER 自費立項二級加工工坊（織布坊 ws_cloth）與 40 床私家民宅，並由私倉與停港船艙直投補料完工。
3. MerchantAutoRoute 三站循環（原料港買麻 -> 工坊港卸麻裝布 -> 消費港賣布）推進 45 天（1,080 ticks）：
   - 驗證工坊從 TRADER 私倉領料生產、成品入私倉、民宅正常收租、定額地租入 CITY_TREASURY。
   - 驗證 MerchantAutoRoute 嚴守 TRADER 自身延遲私簿（零偷看 PLAYER 私簿）。
   - 驗證同靠港單品「禁既賣又買」防刷分硬鎖。
   - 驗證全程金錢守恆、全球貨物守恆、會計現金調節與船隊對商會調節皆為 0 raw。
"""

from __future__ import annotations

from fractions import Fraction
import json

import pytest

from silver_sim.accounting import AccountingEngine
from silver_sim.auto_route import (
    ACTION_MODE_AUTO,
    ACTION_MODE_FIXED,
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    MerchantAutoRoute,
    PlayerAutoRoute,
    compute_auto_route_stop_plan,
    execute_merchant_auto_route_at_port,
)
from silver_sim.construction import (
    ConstructionKind,
    ConstructionRulesConfig,
    ConstructionStatus,
    HousingZoneQuota,
    HousingZoneRing,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    FleetOwnershipError,
    FleetRegistry,
    FleetStatus,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
    transfer_fleet_to_warehouse,
    transfer_warehouse_to_fleet,
)
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
)
from silver_sim.warehouse import (
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
    is_private_merchant_owner_type,
)
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

MONEY_SCALE = 100
QTY_SCALE = 1000
TICKS_PER_DAY = 24
SIM_DAYS = 45
PORT_MIN_STAY_TICKS = 4
MIN_VOYAGE_TICKS = 1
DEFAULT_SPACE = Fraction(1, 1)
TRADER_ID = "rival_g27a"
OTHER_TRADER_ID = "rival_other"
PLAYER_ID = "player_1"
START_CASH_RAW = 5_000_000  # 50,000.00


def _make_profile(base: int) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(max(1, base // 5), 1),
        price_ceiling=Fraction(base * 3, 1),
        elasticity=Fraction(1, 4),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _make_sea_chart() -> SeaChart:
    return SeaChart(
        nodes=(
            SeaNode("dengzhou", SeaNodeType.PORT),
            SeaNode("ningbo", SeaNodeType.PORT),
            SeaNode("yuegang", SeaNodeType.PORT),
        ),
        lanes=(
            SeaLane("dengzhou", "ningbo", Fraction(20, 1)),
            SeaLane("ningbo", "yuegang", Fraction(20, 1)),
            SeaLane("yuegang", "dengzhou", Fraction(20, 1)),
        ),
    )


def _make_ship_type() -> ShipTypeSpec:
    return ShipTypeSpec(
        ship_type_id="fuchuan",
        speed_cells_per_tick=Fraction(5, 1),
        cargo_capacity=Fraction(200, 1),
        crew_wage_per_day=Fraction(4, 10),
        min_crew=4,
        standard_crew=4,
        max_crew=12,
        sailor_wage_per_day=Fraction(1, 10),
        base_price=Fraction(1000, 1),
        reference_price=Fraction(1000, 1),
    )


def _make_city(
    *,
    city_id: str,
    ledger: Ledger,
    price_model: FiveBandPriceModel,
    goods_stock: dict[str, int],
    specialties: frozenset[str],
) -> SingleCitySimulation:
    city_acct = AccountId(AccountType.CITY, city_id)
    lord_acct = AccountId(AccountType.CITY_LORD, city_id)
    treasury_acct = AccountId(AccountType.CITY_TREASURY, city_id)
    gov_acct = AccountId(AccountType.GOV, "ming")
    for acct, init in (
        (city_acct, Money.from_whole(10_000, MONEY_SCALE)),
        (lord_acct, Money.from_whole(10_000, MONEY_SCALE)),
        (treasury_acct, Money.from_whole(5_000, MONEY_SCALE)),
    ):
        if acct not in ledger.list_accounts():
            ledger.register_account(acct, init)
    if gov_acct not in ledger.list_accounts():
        ledger.register_account(gov_acct, Money.zero(MONEY_SCALE))

    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    city_wh = wh_reg.create_warehouse(
        WarehouseId(WarehouseOwnerType.CITY, city_id, city_id)
    )
    for gid, q_whole in goods_stock.items():
        bp = price_model.profile_of(gid).base_price
        city_wh.initialize_cold_start(
            gid,
            Quantity.from_whole(q_whole, QTY_SCALE),
            Money.from_fraction(bp, MONEY_SCALE, rounding=MoneyRounding.CITY_PAYS),
        )

    per_capita = {
        ResidentClass.POOR: {"rice": Fraction(1, 10), "cloth": Fraction(1, 20)},
        ResidentClass.MIDDLE: {"rice": Fraction(1, 10), "cloth": Fraction(1, 10)},
        ResidentClass.ELITE: {"rice": Fraction(1, 10), "cloth": Fraction(1, 10)},
        ResidentClass.RICH: {"rice": Fraction(1, 10), "cloth": Fraction(1, 10)},
    }
    wages = {
        ResidentClass.POOR: Fraction(1, 2),
        ResidentClass.MIDDLE: Fraction(1, 1),
        ResidentClass.ELITE: Fraction(2, 1),
    }
    rents = {
        ResidentClass.POOR: Fraction(1, 5),
        ResidentClass.MIDDLE: Fraction(2, 5),
        ResidentClass.ELITE: Fraction(4, 5),
        ResidentClass.RICH: Fraction(1, 1),
    }
    cons_rules = ConstructionRulesConfig(
        city_safety_reserve_days=Fraction(0),
        buy_order_price_multiplier=Fraction(12, 10),
        player_safety_reserve_days=Fraction(0),
        city_wallet_gate_enabled=False,
        city_wallet_safety_reserve=Fraction(0),
    )
    cfg = CitySimulationConfig(
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        trade_tax_rate=Fraction(2, 100),
        inactive_city_workshop_weight=Fraction(1, 2),
        per_capita_consumption=per_capita,
        necessity_shortage_penalties={},
        consumer_good_bonuses={},
        wages_by_class=wages,
        rents_by_class=rents,
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction(100),
            base_cap=Fraction(60),
            migration_threshold=Fraction(40),
            rise_step=Fraction(2),
            fall_step=Fraction(2),
            shortage_min_speed_ratio=Fraction(1, 2),
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=Fraction(100),
            migration_threshold=Fraction(40),
            leave_threshold=Fraction(20),
            rich_demote_threshold=Fraction(20),
            daily_upgrade_rate_cap=Fraction(0),
            daily_unemployed_demote_ratio=Fraction(0),
            migration_speed_per_point=Fraction(0),
            unemployed_poor_migration_threshold=100,
            leave_speed_per_point=Fraction(0),
            rich_demote_speed_per_point=Fraction(0),
            poor_floor_vacancy_ratio=Fraction(0),
        ),
        city_trade_tax_share=Fraction(1, 1),
        land_rent_enabled=True,
        housing_land_rent_by_zone={
            HousingZoneRing.INNER_CORE.value: Fraction(2, 1),
            HousingZoneRing.CITY_OUTER.value: Fraction(1, 1),
            HousingZoneRing.SUBURB.value: Fraction(1, 2),
        },
        workshop_land_rent_by_tier={
            1: Fraction(1, 1),
            2: Fraction(2, 1),
            3: Fraction(3, 1),
        },
        housing_standard_beds=40,
    )
    init_pops = {
        ResidentClass.POOR: 120,
        ResidentClass.MIDDLE: 80,
        ResidentClass.ELITE: 20,
        ResidentClass.RICH: 10,
    }
    init_housing = (
        HousingBuildingSpec(
            building_id=f"h_city_{city_id}",
            owner_account=lord_acct,
            beds=200,
            location_score=60,
            zone_ring=HousingZoneRing.CITY_OUTER.value,
        ),
    )
    zone_quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=200,
        city_outer_bed_capacity=200,
        initial_outer_used_beds=200,
    )
    return SingleCitySimulation(
        city_id=city_id,
        config=cfg,
        price_model=price_model,
        tracked_goods=tuple(sorted(goods_stock.keys())),
        specialty_goods=specialties,
        initial_populations=init_pops,
        initial_satisfactions={cls: Fraction(60) for cls in ResidentClass},
        housing_buildings=init_housing,
        workshops=(),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        housing_zone_quota=zone_quota,
        construction_rules=cons_rules,
        municipal_treasury_account=treasury_acct,
        city_lord_account=lord_acct,
    )


def _build_fixture():
    ledger = Ledger(money_scale=MONEY_SCALE)
    price_model = FiveBandPriceModel(
        {
            "rice": _make_profile(10),
            "hemp": _make_profile(20),
            "cloth": _make_profile(60),
            "timber": _make_profile(15),
            "bricks": _make_profile(25),
        }
    )
    acct_engine = AccountingEngine(money_scale=MONEY_SCALE, qty_scale=QTY_SCALE)

    trader_acct = AccountId(AccountType.TRADER, TRADER_ID)
    other_trader_acct = AccountId(AccountType.TRADER, OTHER_TRADER_ID)
    player_acct = AccountId(AccountType.PLAYER, PLAYER_ID)
    ledger.register_account(trader_acct, Money(raw=START_CASH_RAW, scale=MONEY_SCALE))
    ledger.register_account(other_trader_acct, Money.from_whole(10_000, MONEY_SCALE))
    ledger.register_account(player_acct, Money.from_whole(10_000, MONEY_SCALE))

    dz = _make_city(
        city_id="dengzhou",
        ledger=ledger,
        price_model=price_model,
        goods_stock={"rice": 600, "hemp": 1200, "cloth": 80, "timber": 500, "bricks": 500},
        specialties=frozenset({"hemp"}),
    )
    nb = _make_city(
        city_id="ningbo",
        ledger=ledger,
        price_model=price_model,
        goods_stock={"rice": 600, "hemp": 100, "cloth": 200, "timber": 500, "bricks": 500},
        specialties=frozenset({"cloth"}),
    )
    yg = _make_city(
        city_id="yuegang",
        ledger=ledger,
        price_model=price_model,
        goods_stock={"rice": 600, "hemp": 100, "cloth": 10, "timber": 500, "bricks": 500},
        specialties=frozenset(),
    )

    sea_chart = _make_sea_chart()
    fleet_reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    ship_type = _make_ship_type()
    fleet = fleet_reg.create_fleet(
        "fl_rival_g27a",
        owner_account=trader_acct,
        port_id="ningbo",
        ships=(Ship("sh_rival_1", ship_type),),
        sea_chart=sea_chart,
        arrived_tick=0,
    )
    player_fleet = fleet_reg.create_fleet(
        "fl_player_1",
        owner_account=player_acct,
        port_id="ningbo",
        ships=(Ship("sh_player_1", ship_type),),
        sea_chart=sea_chart,
        arrived_tick=0,
    )
    other_fleet = fleet_reg.create_fleet(
        "fl_rival_other",
        owner_account=other_trader_acct,
        port_id="ningbo",
        ships=(Ship("sh_other_1", ship_type),),
        sea_chart=sea_chart,
        arrived_tick=0,
    )

    world = MultiCityWorld(
        config=WorldSimulationConfig(
            ticks_per_day=TICKS_PER_DAY,
            port_min_stay_ticks=PORT_MIN_STAY_TICKS,
            min_voyage_ticks=MIN_VOYAGE_TICKS,
            qty_scale=QTY_SCALE,
            money_scale=MONEY_SCALE,
            default_good_cargo_space=DEFAULT_SPACE,
        ),
        cities={"dengzhou": dz, "ningbo": nb, "yuegang": yg},
        ledger=ledger,
        sea_chart=sea_chart,
        fleet_registry=fleet_reg,
        accounting_engine=acct_engine,
    )
    wh_tr_nb = nb.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.TRADER, "ningbo", TRADER_ID)
    )
    wh_tr_dz = dz.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.TRADER, "dengzhou", TRADER_ID)
    )
    wh_other_nb = nb.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.TRADER, "ningbo", OTHER_TRADER_ID)
    )
    wh_player_nb = nb.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "ningbo", PLAYER_ID)
    )
    acct_engine.capture_initial_baselines(world)
    return {
        "world": world,
        "ledger": ledger,
        "acct": acct_engine,
        "trader_acct": trader_acct,
        "other_trader_acct": other_trader_acct,
        "player_acct": player_acct,
        "dz": dz,
        "nb": nb,
        "yg": yg,
        "fleet": fleet,
        "player_fleet": player_fleet,
        "other_fleet": other_fleet,
        "wh_tr_nb": wh_tr_nb,
        "wh_tr_dz": wh_tr_dz,
        "wh_other_nb": wh_other_nb,
        "wh_player_nb": wh_player_nb,
        "sea_chart": sea_chart,
        "price_model": price_model,
    }


def _total_goods_raw(world: MultiCityWorld, good_id: str) -> int:
    total = 0
    for wh in world.all_warehouses():
        total += wh.quantity_of(good_id).raw
    for fl in world.fleet_registry.list_fleets():
        total += fl.cargo_hold.quantity_of(good_id).raw
    return total


def test_warehouse_owner_type_and_isolation_guards() -> None:
    assert WarehouseOwnerType.TRADER.value == "trader"
    assert not is_private_merchant_owner_type(WarehouseOwnerType.CITY)
    assert is_private_merchant_owner_type(WarehouseOwnerType.PLAYER)
    assert is_private_merchant_owner_type(WarehouseOwnerType.TRADER)

    fx = _build_fixture()
    nb: SingleCitySimulation = fx["nb"]
    fleet = fx["fleet"]
    player_fleet = fx["player_fleet"]
    other_fleet = fx["other_fleet"]
    wh_tr_nb = fx["wh_tr_nb"]
    wh_other_nb = fx["wh_other_nb"]
    wh_player_nb = fx["wh_player_nb"]

    fleet_buy_from_market(
        fleet=fleet,
        market=nb.market,
        round_index=1,
        current_tick=0,
        good_id="timber",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
    )
    transfer_fleet_to_warehouse(
        fleet=fleet,
        warehouse=wh_tr_nb,
        good_id="timber",
        quantity=Quantity.from_whole(6, QTY_SCALE),
    )
    assert wh_tr_nb.quantity_of("timber").raw == 6_000
    assert fleet.cargo_hold.quantity_of("timber").raw == 4_000

    transfer_warehouse_to_fleet(
        fleet=fleet,
        warehouse=wh_tr_nb,
        current_tick=0,
        good_id="timber",
        quantity=Quantity.from_whole(2, QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
    )
    assert wh_tr_nb.quantity_of("timber").raw == 4_000
    assert fleet.cargo_hold.quantity_of("timber").raw == 6_000

    for bad_fl, bad_wh in (
        (fleet, wh_other_nb),
        (fleet, wh_player_nb),
        (fleet, nb.city_warehouse),
        (player_fleet, wh_tr_nb),
        (other_fleet, wh_tr_nb),
    ):
        with pytest.raises(FleetOwnershipError):
            transfer_warehouse_to_fleet(
                fleet=bad_fl,
                warehouse=bad_wh,
                current_tick=0,
                good_id="timber",
                quantity=Quantity.from_whole(1, QTY_SCALE),
                per_good_spaces=None,
                default_good_cargo_space=DEFAULT_SPACE,
            )


def test_merchant_auto_route_private_ledger_isolation_and_anti_wash_lock() -> None:
    fx = _build_fixture()
    world: MultiCityWorld = fx["world"]
    nb: SingleCitySimulation = fx["nb"]
    dz: SingleCitySimulation = fx["dz"]
    ledger: Ledger = fx["ledger"]
    fleet = fx["fleet"]
    trader_acct: AccountId = fx["trader_acct"]
    player_acct: AccountId = fx["player_acct"]
    wh_tr_nb = fx["wh_tr_nb"]

    class _FakeSnap:
        observed_tick = 10

        def stock_of(self, _gid: str) -> int:
            return 1_000

        def consumption_of(self, _gid: str) -> Fraction:
            return Fraction(20, 1)

        def is_specialty(self, _gid: str) -> bool:
            return False

        trade_tax_rate = Fraction(2, 100)

    queried_owners: list[AccountId] = []

    class _FakeIntelHook:
        def owner_ledger_snapshot(self, owner: AccountId):
            queried_owners.append(owner)
            if owner == player_acct:
                return {"yuegang": _FakeSnap()}
            return {}

    world._intel_sync_hook = _FakeIntelHook()  # noqa: SLF001

    route = MerchantAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="ningbo",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="hemp",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="yuegang",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="hemp",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
        ),
        sea_chart=fx["sea_chart"],
        start_stop_index=0,
    )
    assert MerchantAutoRoute is PlayerAutoRoute

    plan = compute_auto_route_stop_plan(
        fleet=fleet,
        auto_route=route,
        stop_index=0,
        market=nb.market,
        player_warehouse=wh_tr_nb,
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
        world_ref=world,
    )
    assert queried_owners, "應呼叫 owner_ledger_snapshot"
    assert all(o == trader_acct for o in queried_owners), f"TRADER 不得讀取他號私簿: {queried_owners}"
    assert plan["action_plans"][0]["fog_tier"] == "fog"

    fleet_buy_from_market(
        fleet=fleet,
        market=nb.market,
        round_index=1,
        current_tick=0,
        good_id="cloth",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
    )
    fleet_reg = fx["world"].fleet_registry
    fleet_reg.depart_fleet(
        fleet_id=fleet.fleet_id,
        destination_port_id="dengzhou",
        sea_chart=fx["sea_chart"],
        current_tick=PORT_MIN_STAY_TICKS,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        min_voyage_ticks=MIN_VOYAGE_TICKS,
    )
    arr_tick = PORT_MIN_STAY_TICKS
    while fleet.status is FleetStatus.SAILING:
        arr_tick += 1
        fleet.advance_voyage_tick(current_tick=arr_tick, min_voyage_ticks=MIN_VOYAGE_TICKS)
    wash_route = MerchantAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="dengzhou",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="cloth",
                        mode=ACTION_MODE_FIXED,
                        quantity=Quantity.from_whole(5, QTY_SCALE),
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="cloth",
                        mode=ACTION_MODE_FIXED,
                        quantity=Quantity.from_whole(5, QTY_SCALE),
                    ),
                ),
            ),
            AutoRouteStop(port_id="ningbo", actions=()),
        ),
        sea_chart=fx["sea_chart"],
        start_stop_index=0,
    )
    recs, _ = execute_merchant_auto_route_at_port(
        fleet=fleet,
        auto_route=wash_route,
        market=dz.market,
        player_warehouse=fx["wh_tr_dz"],
        ledger=ledger,
        round_index=1,
        current_tick=arr_tick,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
    )
    sell_qty = sum(
        r.executed_qty.raw
        for r in recs
        if r.action_type is AutoRouteActionType.SELL_TO_MARKET and r.good_id == "cloth"
    )
    buy_qty = sum(
        r.executed_qty.raw
        for r in recs
        if r.action_type is AutoRouteActionType.BUY_FROM_MARKET and r.good_id == "cloth"
    )
    assert sell_qty == 5_000
    assert buy_qty == 0


def test_trader_45_day_end_to_end_parity_and_zero_reconciliation_diff() -> None:
    fx = _build_fixture()
    world: MultiCityWorld = fx["world"]
    ledger: Ledger = fx["ledger"]
    acct: AccountingEngine = fx["acct"]
    trader_acct: AccountId = fx["trader_acct"]
    nb: SingleCitySimulation = fx["nb"]
    dz: SingleCitySimulation = fx["dz"]
    fleet = fx["fleet"]
    wh_tr_nb: Warehouse = fx["wh_tr_nb"]
    wh_tr_dz: Warehouse = fx["wh_tr_dz"]
    price_model: FiveBandPriceModel = fx["price_model"]
    base_prices = {
        gid: price_model.profile_of(gid).base_price
        for gid in ("timber", "bricks", "hemp", "cloth", "rice")
    }

    init_goods = {
        g: _total_goods_raw(world, g) for g in ("timber", "bricks", "hemp", "cloth", "rice")
    }
    consumed_by_construction = {"timber": 0, "bricks": 0}
    treasury_acct = AccountId(AccountType.CITY_TREASURY, "ningbo")
    treasury_start = ledger.balance_of(treasury_acct).raw

    # 1. 買建材入 TRADER 停港船艙與私倉，再立項 1 座二級織布坊 ws_cloth 與 1 棟 40 床私家民宅
    fleet_buy_from_market(
        fleet=fleet,
        market=nb.market,
        round_index=0,
        current_tick=0,
        good_id="timber",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
    )
    fleet_buy_from_market(
        fleet=fleet,
        market=nb.market,
        round_index=0,
        current_tick=0,
        good_id="bricks",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
    )
    transfer_fleet_to_warehouse(
        fleet=fleet,
        warehouse=wh_tr_nb,
        good_id="timber",
        quantity=Quantity.from_whole(5, QTY_SCALE),
    )
    transfer_fleet_to_warehouse(
        fleet=fleet,
        warehouse=wh_tr_nb,
        good_id="bricks",
        quantity=Quantity.from_whole(5, QTY_SCALE),
    )

    ws_proj = nb.start_workshop_construction(
        owner_account=trader_acct,
        owner_warehouse=wh_tr_nb,
        worker_class=ResidentClass.MIDDLE,
        max_workers=30,
        output_good_id="cloth",
        full_output_qty=Quantity.from_whole(6, QTY_SCALE),
        full_input_demands=(("hemp", Quantity.from_whole(12, QTY_SCALE)),),
        required_materials={
            "timber": Quantity.from_whole(4, QTY_SCALE),
            "bricks": Quantity.from_whole(4, QTY_SCALE),
        },
        base_prices=base_prices,
        total_build_days=2,
        cash_cost=Money.from_whole(200, MONEY_SCALE),
        round_index=0,
        workshop_id="ws_rival_cloth",
        recipe_id="ws_cloth",
        tier=2,
    )
    h_proj = nb.start_housing_construction(
        owner_account=trader_acct,
        owner_warehouse=wh_tr_nb,
        beds=40,
        required_materials={
            "timber": Quantity.from_whole(4, QTY_SCALE),
            "bricks": Quantity.from_whole(4, QTY_SCALE),
        },
        base_prices=base_prices,
        total_build_days=2,
        cash_cost=Money.from_whole(150, MONEY_SCALE),
        round_index=0,
        building_id="h_rival_40",
    )
    cm = nb.construction_manager
    assert cm is not None
    consumed_by_construction["timber"] = 5_000
    consumed_by_construction["bricks"] = 5_000

    for proj in (ws_proj, h_proj):
        cur_p = cm.get_project(proj.project_id)
        if cur_p.status is not ConstructionStatus.GATHERING_MATERIALS:
            continue
        bo_map = dict(cur_p.buy_order_ids)
        for gid, req_q in cur_p.required_materials:
            deliv_q = dict(cur_p.delivered_materials).get(gid, Quantity.zero(QTY_SCALE))
            gap_raw = req_q.raw - deliv_q.raw
            if gap_raw > 0:
                q_obj = Quantity(raw=gap_raw, scale=QTY_SCALE)
                if gid in bo_map:
                    nb.buy_order_book.cancel_order(bo_map[gid])
                cm.receive_buy_order_delivery(proj.project_id, gid, q_obj)
                _, ex_raw = fleet.cargo_hold.withdraw_with_ex_tax(gid, q_obj)
                consumed_by_construction[gid] += gap_raw
                nb._pending_construction_consumed_raw[gid] = (  # noqa: SLF001
                    nb._pending_construction_consumed_raw.get(gid, 0) + gap_raw
                )
                if ex_raw > 0:
                    acct.record_construction_material_pull(
                        owner_account=trader_acct,
                        material_cost_raw=ex_raw,
                        is_housing_construction=(cur_p.kind is ConstructionKind.HOUSING),
                    )
    assert cm.get_project(ws_proj.project_id).status is ConstructionStatus.BUILDING
    assert cm.get_project(h_proj.project_id).status is ConstructionStatus.BUILDING

    # 2. 預存部分原麻入 ningbo 私倉，並掛載 3 站循環 MerchantAutoRoute
    fleet_buy_from_market(
        fleet=fleet,
        market=nb.market,
        round_index=0,
        current_tick=0,
        good_id="hemp",
        quantity=Quantity.from_whole(30, QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=DEFAULT_SPACE,
    )
    transfer_fleet_to_warehouse(
        fleet=fleet,
        warehouse=wh_tr_nb,
        good_id="hemp",
        quantity=Quantity.from_whole(30, QTY_SCALE),
    )
    route = MerchantAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="dengzhou",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="hemp",
                        mode=ACTION_MODE_FIXED,
                        quantity=Quantity.from_whole(24, QTY_SCALE),
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="ningbo",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                        good_id="hemp",
                        mode=ACTION_MODE_FIXED,
                        quantity=Quantity.from_whole(24, QTY_SCALE),
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                        good_id="cloth",
                        mode=ACTION_MODE_FIXED,
                        quantity=Quantity.from_whole(20, QTY_SCALE),
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="yuegang",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="cloth",
                        mode=ACTION_MODE_FIXED,
                        quantity=Quantity.from_whole(20, QTY_SCALE),
                    ),
                ),
            ),
        ),
        sea_chart=fx["sea_chart"],
        start_stop_index=0,
    )
    wh_by_port = {"ningbo": wh_tr_nb, "dengzhou": wh_tr_dz, "yuegang": None}

    # 3. 連續推進 45 天（1,080 ticks）
    total_cloth_produced = 0
    total_hemp_used = 0
    total_rent_received = 0
    total_land_rent_paid = 0
    total_route_hemp_bought = 0
    total_route_cloth_sold = 0

    for tick in range(1, SIM_DAYS * TICKS_PER_DAY + 1):
        tick_rep = world.advance_tick()
        round_idx = tick_rep.day_index
        if fleet.status is FleetStatus.DOCKED and fleet.current_port_id is not None:
            pid = fleet.current_port_id
            city = world.get_city(pid)
            recs, next_port = execute_merchant_auto_route_at_port(
                fleet=fleet,
                auto_route=route,
                market=city.market,
                player_warehouse=wh_by_port[pid],
                ledger=ledger,
                round_index=round_idx,
                current_tick=tick,
                port_min_stay_ticks=PORT_MIN_STAY_TICKS,
                per_good_spaces=None,
                default_good_cargo_space=DEFAULT_SPACE,
            )
            for r in recs:
                if r.good_id == "hemp" and r.action_type is AutoRouteActionType.BUY_FROM_MARKET:
                    total_route_hemp_bought += r.executed_qty.raw
                if r.good_id == "cloth" and r.action_type is AutoRouteActionType.SELL_TO_MARKET:
                    total_route_cloth_sold += r.executed_qty.raw
            if next_port is not None:
                world.fleet_registry.depart_fleet(
                    fleet_id=fleet.fleet_id,
                    destination_port_id=next_port,
                    sea_chart=fx["sea_chart"],
                    current_tick=tick,
                    port_min_stay_ticks=PORT_MIN_STAY_TICKS,
                    min_voyage_ticks=MIN_VOYAGE_TICKS,
                )

        if tick_rep.daily_settlement is not None:
            nb_rep = next(
                r.settlement for cid, r in tick_rep.daily_settlement.city_reports if cid == "ningbo"
            )
            for ws_r in nb_rep.workshop_records:
                if ws_r.owner_account == trader_acct:
                    total_cloth_produced += ws_r.output_quantity.raw
                    for ig, iq in ws_r.inputs_consumed:
                        if ig == "hemp":
                            total_hemp_used += iq.raw
            for ra, rm in nb_rep.rent_payments:
                if ra == trader_acct:
                    total_rent_received += rm.raw
            for lr in nb_rep.land_rent_records:
                if lr.owner_account == trader_acct:
                    total_land_rent_paid += lr.housing_land_rent_raw + lr.workshop_land_rent_raw

    assert any(ws.workshop_id == "ws_rival_cloth" and ws.owner_account == trader_acct for ws in nb.workshops)
    assert any(h.building_id == "h_rival_40" and h.owner_account == trader_acct for h in nb.housing_buildings)
    assert total_cloth_produced > 0
    assert total_hemp_used > 0
    assert total_rent_received > 0
    assert total_land_rent_paid > 0
    assert total_route_hemp_bought > 0
    assert total_route_cloth_sold > 0
    assert ledger.balance_of(treasury_acct).raw > treasury_start

    ledger.assert_conservation()
    cash_recon = acct.verify_cash_reconciliation(world)
    fleet_recon = acct.verify_fleet_to_owner_reconciliation(world)
    assert cash_recon.max_abs_diff_raw == 0, f"cash recon diff != 0: {cash_recon.records}"
    assert fleet_recon.max_abs_diff_raw == 0, f"fleet recon diff != 0: {fleet_recon.records}"
    assert consumed_by_construction["timber"] == 8_000
    assert consumed_by_construction["bricks"] == 8_000
    assert init_goods["timber"] >= _total_goods_raw(world, "timber") + 8_000
    assert init_goods["bricks"] >= _total_goods_raw(world, "bricks") + 8_000

    print(
        "G27A_PY_PARITY="
        + json.dumps(
            {
                "trader_cash_raw": ledger.balance_of(trader_acct).raw,
                "treasury_cash_raw": ledger.balance_of(treasury_acct).raw,
                "wh_nb_hemp_raw": wh_tr_nb.quantity_of("hemp").raw,
                "wh_nb_cloth_raw": wh_tr_nb.quantity_of("cloth").raw,
                "total_cloth_produced": total_cloth_produced,
                "total_hemp_used": total_hemp_used,
                "total_rent_received": total_rent_received,
                "total_land_rent_paid": total_land_rent_paid,
                "total_route_hemp_bought": total_route_hemp_bought,
                "total_route_cloth_sold": total_route_cloth_sold,
                "cash_recon_max_diff": cash_recon.max_abs_diff_raw,
                "fleet_recon_max_diff": fleet_recon.max_abs_diff_raw,
            },
            sort_keys=True,
        )
    )
