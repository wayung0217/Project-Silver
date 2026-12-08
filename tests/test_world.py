"""測試 24 tick 多城世界時鐘、全城同步日結算、船員日薪、同日賣後被買空與玩家自動循環航線。"""

from __future__ import annotations

from fractions import Fraction

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetRegistry,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
    fleet_sell_to_market,
)
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.settlement import ResidentClass
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import (
    MultiCityWorld,
    WorldSimulationConfig,
)

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000
TEST_TICKS_PER_DAY = 24
TEST_TAX_RATE = Fraction(2, 100)


def _profile(base: int, elasticity: Fraction = Fraction(1, 2)) -> GoodPriceProfile:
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


def _city_sim_config() -> CitySimulationConfig:
    return CitySimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        trade_tax_rate=TEST_TAX_RATE,
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption={
            ResidentClass.POOR: {"grain": Fraction(1, 1)},
        },
        necessity_shortage_penalties={
            ResidentClass.POOR: {"grain": Fraction(20, 1)},
        },
        consumer_good_bonuses={},
        wages_by_class={
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(2, 1),
            ResidentClass.ELITE: Fraction(4, 1),
        },
        rents_by_class={
            ResidentClass.POOR: Fraction(1, 2),
            ResidentClass.MIDDLE: Fraction(1, 1),
            ResidentClass.ELITE: Fraction(2, 1),
            ResidentClass.RICH: Fraction(4, 1),
        },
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
            migration_speed_per_point=Fraction(0, 1),  # 測試控制人口穩定便於精確核對
            unemployed_poor_migration_threshold=10,
            leave_speed_per_point=Fraction(1, 100),
            rich_demote_speed_per_point=Fraction(1, 100),
            poor_floor_vacancy_ratio=Fraction(50, 100),
        ),
    )


def _world_config() -> WorldSimulationConfig:
    return WorldSimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        ticks_per_day=TEST_TICKS_PER_DAY,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
        default_good_cargo_space=Fraction(1, 1),
    )


def test_24_tick_sync_settlement_crew_wages_and_dual_conservation() -> None:
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(120, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov_world")
    player = AccountId(AccountType.PLAYER, "player_1")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player, Money.from_whole(100, TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(15, TEST_MONEY_SCALE))

    price_model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 4))})
    cfg = _city_sim_config()
    cities: dict[str, SingleCitySimulation] = {}
    for pid, init_grain in (("port_a", 300), ("port_b", 200)):
        c_acct = AccountId(AccountType.CITY, pid)
        ledger.register_account(c_acct, Money.zero(TEST_MONEY_SCALE))
        wh_reg = WarehouseRegistry(
            qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
        )
        wid = WarehouseId(WarehouseOwnerType.CITY, pid, pid)
        wh = wh_reg.create_warehouse(wid)
        wh.initialize_cold_start(
            "grain",
            Quantity.from_whole(init_grain, TEST_QTY_SCALE),
            Money.from_whole(10, TEST_MONEY_SCALE),
        )
        ws = WorkshopState(
            workshop_id=f"ws_{pid}_grain",
            owner_account=c_acct,
            warehouse_id=wid,
            worker_class=ResidentClass.POOR,
            active_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="grain",
            full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
        )
        cities[pid] = SingleCitySimulation(
            city_id=pid,
            config=cfg,
            price_model=price_model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}) if pid == "port_a" else frozenset(),
            initial_populations={ResidentClass.POOR: 10},
            initial_satisfactions={ResidentClass.POOR: Fraction(70, 1)},
            housing_buildings=(
                HousingBuildingSpec(f"h_{pid}", c_acct, beds=50, location_score=100),
            ),
            workshops=(ws,),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
        )

    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    cog = ShipTypeSpec("cog", Fraction(2, 1), Fraction(100, 1), Fraction(10, 1))
    reg.create_fleet(
        "fleet_sailing",
        owner_account=player,
        port_id="port_a",
        ships=(Ship("s1", cog),),
        sea_chart=chart,
    )
    reg.create_fleet(
        "fleet_docked",
        owner_account=trader,
        port_id="port_b",
        ships=(Ship("s2", cog),),
        sea_chart=chart,
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=reg,
    )
    # 讓 fleet_sailing 出航走 120 格（2 格/tick -> 60 tick = 2.5 天）
    world.player_depart_fleet(fleet_id="fleet_sailing", destination_port_id="port_b")

    # 連跑 5 天（120 tick）：驗證僅在第 24, 48, 72, 96, 120 tick 觸發同步日結算
    settlement_ticks: list[int] = []
    for _ in range(5):
        day_rep = world.advance_day()
        for t_rep in day_rep.tick_reports:
            if t_rep.daily_settlement is not None:
                settlement_ticks.append(t_rep.tick_index)
        assert day_rep.settlement.money_conservation.imbalance.raw == 0
        assert all(
            rec.imbalance.raw == 0
            for rec in day_rep.settlement.global_goods_conservation.records
        )

    assert settlement_ticks == [24, 48, 72, 96, 120]
    # 兩支船隊各自付 5 天 × 10 元 = 50 元日薪（trader 從 15 元被動變負為 -35 元）
    assert ledger.balance_of(player) == Money.from_whole(50, TEST_MONEY_SCALE)
    assert ledger.balance_of(trader) == Money.from_whole(-35, TEST_MONEY_SCALE)
    assert ledger.verify_conservation().imbalance.raw == 0


class _ScriptedTraderHandler:
    """測試用散商排隊與同日買光驗證腳本。"""

    def __init__(self, mode: str) -> None:
        self.mode = mode
        self.execution_order: list[str] = []

    def handle_docked_trader_fleet(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> None:
        self.execution_order.append(f"{fleet.fleet_id}@{current_tick}")
        market = world.get_city(port_id).market
        qty_scale = world.config.qty_scale

        if self.mode == "same_day_buyout":
            if (
                fleet.fleet_id == "t_supplier"
                and port_id == "port_b"
                and current_tick in (2, 26)
                and fleet.cargo_hold.quantity_of("grain").raw > 0
            ):
                fleet_sell_to_market(
                    fleet=fleet,
                    market=market,
                    round_index=world.active_round_index,
                    good_id="grain",
                    quantity=Quantity.from_whole(10, qty_scale),
                )
            elif (
                fleet.fleet_id == "t_raider"
                and port_id == "port_b"
                and current_tick == 12
                and market.max_buyable_quantity("grain").raw >= 10 * qty_scale
            ):
                fleet_buy_from_market(
                    fleet=fleet,
                    market=market,
                    round_index=world.active_round_index,
                    current_tick=current_tick,
                    good_id="grain",
                    quantity=Quantity.from_whole(10, qty_scale),
                    default_good_cargo_space=world.config.default_good_cargo_space,
                )
                world.fleet_registry.depart_fleet(
                    fleet_id=fleet.fleet_id,
                    destination_port_id="port_a",
                    sea_chart=world.sea_chart,
                    current_tick=current_tick,
                    port_min_stay_ticks=world.config.port_min_stay_ticks,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
        elif self.mode == "queue_probe":
            # 紀錄順序並買光剩下少量貨，觀察誰先搶到貨
            avail = market.max_buyable_quantity("grain")
            if avail.raw > 0:
                buy_q = min(avail, Quantity.from_whole(5, qty_scale))
                fleet_buy_from_market(
                    fleet=fleet,
                    market=market,
                    round_index=world.active_round_index,
                    current_tick=current_tick,
                    good_id="grain",
                    quantity=buy_q,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                )


def test_same_day_early_sell_bought_out_before_settlement_vs_kept_for_residents() -> None:
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(12, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov_world")
    t_sup = AccountId(AccountType.TRADER, "sup")
    t_raid = AccountId(AccountType.TRADER, "raid")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(t_sup, Money.from_whole(5000, TEST_MONEY_SCALE))
    ledger.register_account(t_raid, Money.from_whole(5000, TEST_MONEY_SCALE))

    price_model = FiveBandPriceModel({"grain": _profile(10, Fraction(1, 4))})
    cfg = _city_sim_config()
    cities: dict[str, SingleCitySimulation] = {}
    for pid, init_grain in (("port_a", 200), ("port_b", 0)):
        c_acct = AccountId(AccountType.CITY, pid)
        ledger.register_account(c_acct, Money.zero(TEST_MONEY_SCALE))
        wh_reg = WarehouseRegistry(
            qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
        )
        wid = WarehouseId(WarehouseOwnerType.CITY, pid, pid)
        wh = wh_reg.create_warehouse(wid)
        if init_grain > 0:
            wh.initialize_cold_start(
                "grain",
                Quantity.from_whole(init_grain, TEST_QTY_SCALE),
                Money.from_whole(10, TEST_MONEY_SCALE),
            )
        cities[pid] = SingleCitySimulation(
            city_id=pid,
            config=cfg,
            price_model=price_model,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_populations={ResidentClass.POOR: 10},
            initial_satisfactions={ResidentClass.POOR: Fraction(70, 1)},
            housing_buildings=(
                HousingBuildingSpec(f"h_{pid}", c_acct, beds=50, location_score=100),
            ),
            workshops=(),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
        )

    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    cog = ShipTypeSpec("cog", Fraction(4, 1), Fraction(100, 1), Fraction(0, 1))
    fl_sup = reg.create_fleet(
        "t_supplier",
        owner_account=t_sup,
        port_id="port_b",
        ships=(Ship("s1", cog),),
        sea_chart=chart,
        arrived_tick=0,
    )
    reg.create_fleet(
        "t_raider",
        owner_account=t_raid,
        port_id="port_b",
        ships=(Ship("s2", cog),),
        sea_chart=chart,
        arrived_tick=0,
    )
    # 先預先給 t_supplier 裝好 20 單位糧
    fl_sup.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(20, TEST_QTY_SCALE),
        Money.from_whole(200, TEST_MONEY_SCALE),
        loaded_tick=0,
    )

    handler = _ScriptedTraderHandler("same_day_buyout")
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=reg,
        trader_ai_handler=handler,
    )

    # Day 1：早上 t_supplier 賣 10 糧進 port_b；中午 tick=12 被 t_raider 買空出海 -> 結算時居民吃不到！
    day1 = world.advance_day()
    port_b_d1 = dict(day1.settlement.city_reports)["port_b"]
    rec_d1 = port_b_d1.settlement.resident_records[0]
    assert rec_d1.supplied == Quantity.zero(TEST_QTY_SCALE)
    assert rec_d1.satisfied is False
    assert port_b_d1.population_flow.satisfactions[ResidentClass.POOR] < Fraction(70, 1)

    # Day 2：t_supplier 再賣剩餘 10 糧進 port_b，無人買走 -> 結算時居民全額吃到！
    day2 = world.advance_day()
    port_b_d2 = dict(day2.settlement.city_reports)["port_b"]
    rec_d2 = port_b_d2.settlement.resident_records[0]
    assert rec_d2.supplied == Quantity.from_whole(10, TEST_QTY_SCALE)
    assert rec_d2.satisfied is True
    assert day2.settlement.money_conservation.imbalance.raw == 0
    assert all(
        r.imbalance.raw == 0
        for r in day2.settlement.global_goods_conservation.records
    )


def test_fair_port_queue_order_player_auto_vs_trader() -> None:
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(24, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    c_acct = AccountId(AccountType.CITY, "port_a")
    gov = AccountId(AccountType.GOV, "gov_world")
    player = AccountId(AccountType.PLAYER, "player_1")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(c_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player, Money.from_whole(5000, TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(5000, TEST_MONEY_SCALE))

    wh_reg = WarehouseRegistry(
        qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
    )
    wid = WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a")
    wh = wh_reg.create_warehouse(wid)
    # 城市只有 5 單位糧：誰排前面誰就能全部買走，後面買不到！
    wh.initialize_cold_start(
        "grain",
        Quantity.from_whole(5, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )
    sim_a = SingleCitySimulation(
        city_id="port_a",
        config=_city_sim_config(),
        price_model=FiveBandPriceModel({"grain": _profile(10)}),
        tracked_goods=("grain",),
        specialty_goods=frozenset(),
        initial_populations={ResidentClass.POOR: 5},
        initial_satisfactions={ResidentClass.POOR: Fraction(70, 1)},
        housing_buildings=(HousingBuildingSpec("h_a", c_acct, 20, 100),),
        workshops=(),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=wh,
    )

    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    cog = ShipTypeSpec("cog", Fraction(1, 1), Fraction(50, 1), Fraction(0, 1))
    # Case 1：玩家編號較小 ("fleet_a_player")，但較晚進港 (tick=3) -> 較早進港的散商 ("fleet_z_trader", tick=1) 先買到！
    fl_player_late = reg.create_fleet(
        "fleet_a_player",
        owner_account=player,
        port_id="port_a",
        ships=(Ship("s_p1", cog),),
        sea_chart=chart,
        arrived_tick=3,
    )
    fl_trader_early = reg.create_fleet(
        "fleet_z_trader",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s_t1", cog),),
        sea_chart=chart,
        arrived_tick=1,
    )
    handler = _ScriptedTraderHandler("queue_probe")
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities={"port_a": sim_a},
        fleet_registry=reg,
        trader_ai_handler=handler,
    )
    world.set_player_auto_route(
        "fleet_a_player",
        PlayerAutoRoute(
            stops=(
                AutoRouteStop(
                    "port_a",
                    (
                        AutoRouteAction(
                            AutoRouteActionType.BUY_FROM_MARKET,
                            "grain",
                            quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
                        ),
                    ),
                ),
                AutoRouteStop("port_b", ()),
            ),
            sea_chart=chart,
        ),
    )

    world.advance_tick()
    assert fl_trader_early.cargo_hold.quantity_of("grain") == Quantity.from_whole(5, TEST_QTY_SCALE)
    assert fl_player_late.cargo_hold.quantity_of("grain") == Quantity.zero(TEST_QTY_SCALE)

    # 讓 Case 1 兩艘船離港後，再驗證 Case 2：同 arrived_tick=5 下編號較小 ("fleet_a2_player" < "fleet_b2_trader") -> 玩家先買到！
    world.fleet_registry.depart_fleet(
        fleet_id="fleet_z_trader",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=1,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
    )
    wh.initialize_cold_start(
        "grain",
        Quantity.from_whole(5, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )
    world.clear_player_auto_route("fleet_a_player")
    fl_player_tie = reg.create_fleet(
        "fleet_a2_player",
        owner_account=player,
        port_id="port_a",
        ships=(Ship("s_p2", cog),),
        sea_chart=chart,
        arrived_tick=5,
    )
    fl_trader_tie = reg.create_fleet(
        "fleet_b2_trader",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("s_t2", cog),),
        sea_chart=chart,
        arrived_tick=5,
    )
    world.set_player_auto_route(
        "fleet_a2_player",
        PlayerAutoRoute(
            stops=(
                AutoRouteStop(
                    "port_a",
                    (
                        AutoRouteAction(
                            AutoRouteActionType.BUY_FROM_MARKET,
                            "grain",
                            quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
                        ),
                    ),
                ),
                AutoRouteStop("port_b", ()),
            ),
            sea_chart=chart,
        ),
    )
    world.advance_tick()
    assert fl_player_tie.cargo_hold.quantity_of("grain") == Quantity.from_whole(5, TEST_QTY_SCALE)
    assert fl_trader_tie.cargo_hold.quantity_of("grain") == Quantity.zero(TEST_QTY_SCALE)


def _build_cross_city_supply_world() -> tuple[
    MultiCityWorld,
    AccountId,
    AccountId,
]:
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("wp_mid", SeaNodeType.WAYPOINT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "wp_mid", Fraction(12, 1)),
            *SeaChart.bidirectional_lane("wp_mid", "port_b", Fraction(12, 1)),
        ),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov_world")
    player = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player, Money.from_whole(5000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 4)),
            "beer": _profile(20, Fraction(1, 2)),
        }
    )
    cfg = _city_sim_config()

    # port_a：產糧城，玩家有邏輯倉庫先屯了 100 糧，城市缺啤酒（20/日）
    ca = AccountId(AccountType.CITY, "port_a")
    ledger.register_account(ca, Money.zero(TEST_MONEY_SCALE))
    wh_reg_a = WarehouseRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    city_wh_a = wh_reg_a.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a"))
    city_wh_a.initialize_cold_start("grain", Quantity.from_whole(300, TEST_QTY_SCALE), Money.from_whole(10, TEST_MONEY_SCALE))
    city_wh_a.initialize_cold_start("beer", Quantity.from_whole(10, TEST_QTY_SCALE), Money.from_whole(20, TEST_MONEY_SCALE))
    p_wh_a = wh_reg_a.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "port_a", "player_1"))
    p_wh_a.initialize_cold_start("grain", Quantity.from_whole(100, TEST_QTY_SCALE), Money.from_whole(8, TEST_MONEY_SCALE))

    cfg_a = CitySimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        trade_tax_rate=TEST_TAX_RATE,
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption={ResidentClass.POOR: {"grain": Fraction(1, 1), "beer": Fraction(1, 1)}},
        necessity_shortage_penalties={ResidentClass.POOR: {"grain": Fraction(20, 1)}},
        consumer_good_bonuses={ResidentClass.POOR: {"beer": Fraction(10, 1)}},
        wages_by_class=cfg.wages_by_class,
        rents_by_class=cfg.rents_by_class,
        satisfaction_config=cfg.satisfaction_config,
        population_flow_config=cfg.population_flow_config,
    )
    sim_a = SingleCitySimulation(
        city_id="port_a",
        config=cfg_a,
        price_model=model,
        tracked_goods=("beer", "grain"),
        specialty_goods=frozenset({"grain"}),
        initial_populations={ResidentClass.POOR: 20},
        initial_satisfactions={ResidentClass.POOR: Fraction(70, 1)},
        housing_buildings=(HousingBuildingSpec("h_a", ca, 50, 100),),
        workshops=(
            WorkshopState(
                workshop_id="ws_a_grain",
                owner_account=ca,
                warehouse_id=city_wh_a.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=20,
                max_workers=20,
                is_mothballed=False,
                output_good_id="grain",
                full_output_qty=Quantity.from_whole(40, TEST_QTY_SCALE),
            ),
        ),
        ledger=ledger,
        warehouse_registry=wh_reg_a,
        city_account=ca,
        gov_account=gov,
        city_warehouse=city_wh_a,
    )

    # port_b：玩家有邏輯倉庫＋玩家啤酒工坊（需糧 10 產啤酒 20），初始玩家乙城倉庫為 0 糧
    cb = AccountId(AccountType.CITY, "port_b")
    ledger.register_account(cb, Money.zero(TEST_MONEY_SCALE))
    wh_reg_b = WarehouseRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    city_wh_b = wh_reg_b.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "port_b", "port_b"))
    city_wh_b.initialize_cold_start("grain", Quantity.from_whole(200, TEST_QTY_SCALE), Money.from_whole(10, TEST_MONEY_SCALE))
    p_wh_b = wh_reg_b.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "port_b", "player_1"))

    sim_b = SingleCitySimulation(
        city_id="port_b",
        config=cfg,
        price_model=model,
        tracked_goods=("beer", "grain"),
        specialty_goods=frozenset(),
        initial_populations={ResidentClass.POOR: 10},
        initial_satisfactions={ResidentClass.POOR: Fraction(70, 1)},
        housing_buildings=(HousingBuildingSpec("h_b", cb, 50, 100),),
        workshops=(
            WorkshopState(
                workshop_id="ws_b_player_beer",
                owner_account=player,
                warehouse_id=p_wh_b.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=10,
                max_workers=10,
                is_mothballed=False,
                output_good_id="beer",
                full_output_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
                full_input_demands=(("grain", Quantity.from_whole(10, TEST_QTY_SCALE)),),
            ),
        ),
        ledger=ledger,
        warehouse_registry=wh_reg_b,
        city_account=cb,
        gov_account=gov,
        city_warehouse=city_wh_b,
    )

    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fast_cog = ShipTypeSpec("fast_cog", Fraction(2, 1), Fraction(50, 1), Fraction(5, 1))
    reg.create_fleet(
        "p_supply_line",
        owner_account=player,
        port_id="port_a",
        ships=(Ship("s1", fast_cog),),
        sea_chart=chart,
    )
    world = MultiCityWorld(
        config=_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities={"port_a": sim_a, "port_b": sim_b},
        fleet_registry=reg,
    )
    world.set_player_auto_route(
        "p_supply_line",
        PlayerAutoRoute(
            stops=(
                AutoRouteStop(
                    "port_a",
                    (
                        AutoRouteAction(
                            AutoRouteActionType.SELL_TO_MARKET,
                            "beer",
                            price_limit=Fraction(18, 1),
                        ),
                        AutoRouteAction(
                            AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                            "grain",
                            quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
                        ),
                    ),
                ),
                AutoRouteStop(
                    "port_b",
                    (
                        AutoRouteAction(
                            AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                            "grain",
                        ),
                        AutoRouteAction(
                            AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                            "beer",
                        ),
                    ),
                ),
            ),
            sea_chart=chart,
        ),
    )
    return world, player, gov


def test_player_auto_route_cross_city_workshop_supply_and_sell_back() -> None:
    world, _, gov = _build_cross_city_supply_world()
    p_wh_a = world.get_player_warehouse("port_a", "player_1")
    p_wh_b = world.get_player_warehouse("port_b", "player_1")
    city_wh_a = world.get_city("port_a").city_warehouse
    assert p_wh_a is not None and p_wh_b is not None

    for _ in range(5):
        day_rep = world.advance_day()
        assert day_rep.settlement.money_conservation.imbalance.raw == 0
        assert all(
            r.imbalance.raw == 0
            for r in day_rep.settlement.global_goods_conservation.records
        )

    assert world.ledger.balance_of(gov) > Money.zero(TEST_MONEY_SCALE)
    assert p_wh_b.quantity_of("grain") > Quantity.zero(TEST_QTY_SCALE) or city_wh_a.quantity_of("beer") > Quantity.zero(TEST_QTY_SCALE)
    assert p_wh_a.quantity_of("grain") < Quantity.from_whole(100, TEST_QTY_SCALE)


def test_world_multi_day_determinism() -> None:
    def _run_4_days() -> tuple[
        dict[str, int],
        dict[str, tuple[int, int]],
        tuple[str | None, int],
        dict[str, dict[ResidentClass, int]],
    ]:
        world, _, _ = _build_cross_city_supply_world()
        for _ in range(4):
            world.advance_day()
        balances = {
            f"{a.account_type.value}:{a.entity_id}": world.ledger.balance_of(a).raw
            for a in world.ledger.list_accounts()
        }
        wh_slots = {
            f"{wh.warehouse_id.owner_type.value}:{wh.warehouse_id.city_id}:{gid}": (
                wh.slot_of(gid).quantity.raw,
                wh.slot_of(gid).total_cost.raw,
            )
            for wh in world.all_warehouses()
            for gid in ("grain", "beer")
        }
        fl = world.fleet_registry.get_fleet("p_supply_line")
        pops = {
            cid: world.get_city(cid).populations for cid in world.list_city_ids()
        }
        return balances, wh_slots, (fl.current_port_id, fl.arrived_tick), pops

    assert _run_4_days() == _run_4_days()
