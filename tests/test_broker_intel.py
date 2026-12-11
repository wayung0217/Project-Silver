"""測試 L4A 完整版 F2 牙行延遲情報系統、防同業主外偷窺與邊陲港穩糧三工具（§11.E & §11.F）。"""

from __future__ import annotations

from dataclasses import replace
from fractions import Fraction
from pathlib import Path
from types import MappingProxyType

from scripts.run_l3b_long_horizon import run_long_horizon_seed
from scripts.summarize_l3b_long_horizon import summarize_long_horizon_reports
from silver_sim import (
    AccountId,
    AccountType,
    BrokerIntelConfig,
    BrokerIntelNetwork,
    BuyOrderPurpose,
    CityExpansionConfig,
    CityExpansionEngine,
    CityMarketIntel,
    CitySimulationConfig,
    ConstructionRulesConfig,
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    FleetRegistry,
    GoodPriceProfile,
    HousingBuildingSpec,
    HousingZoneQuota,
    Ledger,
    MerchantAdvisorConfig,
    Money,
    MultiCityWorld,
    PopulationFlowConfig,
    Quantity,
    ResidentClass,
    SatisfactionConfig,
    SeaChart,
    SeaNode,
    SeaNodeType,
    Ship,
    ShipTypeSpec,
    SingleCitySimulation,
    TraderAIConfig,
    TrampTraderAI,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
    WorkshopRecipeBlueprint,
    WorkshopState,
    WorldSimulationConfig,
    analyze_external_good_view,
    build_world_from_data,
    capture_live_city_intel,
    compute_combined_risk_multiplier,
    compute_depth_risk_multiplier,
    compute_time_risk_multiplier,
    load_world_data,
    owner_book_key,
    plan_trade_route,
    quote_risk_discounted_sell_net,
)
from silver_sim.trader_ai import (
    _build_projected_intel_maps,
    _fast_screen_route_float_detail,
    _max_sell_float,
    _merge_buy_orders_with_market_frac,
    _merge_buy_orders_with_market_float,
    max_sell_qty_for_intel,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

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
                f"h_{city_id}", c_acct, beds=max(poor_pop * 4, 20), location_score=100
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


def _world_config(*, port_min_stay_ticks: int = 0) -> WorldSimulationConfig:
    return WorldSimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        ticks_per_day=TEST_TICKS_PER_DAY,
        port_min_stay_ticks=port_min_stay_ticks,
        min_voyage_ticks=1,
        default_good_cargo_space=Fraction(1, 1),
    )


def _make_three_port_world(
    *,
    broker_cfg: BrokerIntelConfig | None = None,
    trader_ai_cfg: TraderAIConfig | None = None,
) -> tuple[
    MultiCityWorld,
    BrokerIntelNetwork,
    AccountId,
    AccountId,
    AccountId,
]:
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
            SeaNode("port_c", SeaNodeType.PORT),
        ),
        lanes=(
            SeaChart.bidirectional_lane("port_a", "port_b", Fraction(5, 1))
            + SeaChart.bidirectional_lane("port_b", "port_c", Fraction(5, 1))
        ),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    trader_a = AccountId(AccountType.TRADER, "trader_a")
    trader_b = AccountId(AccountType.TRADER, "trader_b")
    player_1 = AccountId(AccountType.PLAYER, "player_1")
    for acct in (gov, trader_a, trader_b, player_1):
        ledger.register_account(acct, Money.from_whole(100000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel(
        {
            "grain": _profile(10, Fraction(1, 2)),
            "cloth": _profile(30, Fraction(1, 2)),
            "iron": _profile(20, Fraction(1, 2)),
        }
    )
    cfg = _city_sim_config(
        per_capita_poor={
            "grain": Fraction(1, 1),
            "cloth": Fraction(1, 1),
            "iron": Fraction(0, 1),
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
            tracked_goods=("grain", "cloth", "iron"),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 200, "cloth": 100, "iron": 50},
            poor_pop=10,
            workshops=(("ws_a_g", "grain", 20),),
        ),
        "port_b": _build_city(
            city_id="port_b",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "cloth", "iron"),
            specialty_goods=frozenset({"cloth"}),
            initial_stocks_whole={"grain": 100, "cloth": 200, "iron": 50},
            poor_pop=10,
            workshops=(("ws_b_c", "cloth", 20),),
        ),
        "port_c": _build_city(
            city_id="port_c",
            ledger=ledger,
            gov=gov,
            sim_cfg=cfg,
            price_model=model,
            tracked_goods=("grain", "cloth", "iron"),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 20, "cloth": 400, "iron": 50},
            poor_pop=10,
            workshops=(("ws_c_g", "grain", 20),),
        ),
    }

    ship_type = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(1, 1),
        cargo_capacity=Fraction(40, 1),
        crew_wage_per_day=Fraction(0, 1),
    )
    fleets = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fleets.create_fleet(
        "fleet_a1",
        owner_account=trader_a,
        port_id="port_a",
        ships=(Ship("sa1", ship_type),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "fleet_a2",
        owner_account=trader_a,
        port_id="port_b",
        ships=(Ship("sa2", ship_type),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "fleet_b1",
        owner_account=trader_b,
        port_id="port_a",
        ships=(Ship("sb1", ship_type),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "fleet_p1",
        owner_account=player_1,
        port_id="port_c",
        ships=(Ship("sp1", ship_type),),
        sea_chart=chart,
    )

    broker = BrokerIntelNetwork(broker_cfg or BrokerIntelConfig())
    ai = (
        TrampTraderAI(config=trader_ai_cfg, intel_provider=broker)
        if trader_ai_cfg is not None
        else None
    )
    world = MultiCityWorld(
        config=_world_config(port_min_stay_ticks=0),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
        intel_sync_hook=broker,
    )
    broker.initialize_world(world, current_tick=0)
    return world, broker, trader_a, trader_b, player_1


def test_l4a_1_zero_cross_owner_ledger_leakage() -> None:
    """驗收 1：商主之間私人情報簿嚴格隔離，A 商在其他港看到的最新行情絕不透過系統偷渡給停在同港的 B 商。"""
    world, broker, trader_a, trader_b, _ = _make_three_port_world()
    # A2 從 port_b 出航前往 port_c（航程 5 tick）
    world.depart_fleet_with_hooks(fleet_id="fleet_a2", destination_port_id="port_c", current_tick=0)
    for _ in range(5):
        world.advance_tick()
    assert world.current_tick == 5
    fl_a2 = world.fleet_registry.get_fleet("fleet_a2")
    assert fl_a2.current_port_id == "port_c"

    # A 商在 port_a 的同門旗艦 A1 可透過共用業主情報簿看到 port_c 於第 4/5 刻靠港快照（tick == 4）
    a_c_from_a = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_a),
        current_tick=world.current_tick,
    )
    # B 商同刻同樣停在 port_a，只能看到 port_a 牙行與 B 商自家情報簿（均為第 0 天基準，絕看不到 A 商私有簿）
    b_c_from_a = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=world.current_tick,
    )
    assert a_c_from_a.observed_tick == 5
    assert b_c_from_a.observed_tick == 0
    assert broker.owner_ledger_snapshot(trader_b)["port_c"].observed_tick == 0
    assert (
        broker.get_all_trader_city_intel(
            world,
            observer_port_id="port_a",
            owner_account=owner_book_key(trader_b),
            current_tick=world.current_tick,
        )["port_c"].observed_tick
        == 0
    )


def test_l4a_2_zero_zero_tick_cross_map_broker_relay_teleport() -> None:
    """驗收 2：嚴禁 0-tick 跨海接力——A1 在 port_a 出航瞬間絕不把 A 商的 port_c 快照寫入 port_a 牙行，須航抵 port_b 後才由郵袋交付。"""
    world, broker, trader_a, trader_b, _ = _make_three_port_world()
    world.depart_fleet_with_hooks(fleet_id="fleet_a2", destination_port_id="port_c", current_tick=0)
    for _ in range(5):
        world.advance_tick()

    assert broker.owner_ledger_snapshot(trader_a)["port_c"].observed_tick == 5

    # 第 5 刻：A 商另一支旗艦 A1 從 port_a 出發前往 port_b（應只更新出發港 port_a 自身，絕不倒寫遠方 port_c@5 給 port_a 牙行）
    world.depart_fleet_with_hooks(fleet_id="fleet_a1", destination_port_id="port_b", current_tick=5)
    assert broker.port_ledger_snapshot("port_a")["port_c"].observed_tick == 0
    assert broker.port_ledger_snapshot("port_a")["port_a"].observed_tick == 5
    # 同在 port_a 的 B 商依然完全看不到 A2 在 port_c 觀察到的 tick=5 快照
    b_view_before_arrival = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=5,
    )
    assert b_view_before_arrival.observed_tick == 0
    # 郵袋內有夾帶 A 商的 port_c@5，而 port_b 牙行在船未到前仍只有 0
    assert broker.fleet_mailbag_snapshot("fleet_a1")["port_c"].observed_tick == 5
    assert broker.port_ledger_snapshot("port_b")["port_c"].observed_tick == 0

    # 再走 5 tick 至第 10 刻：A1 靠泊 port_b，郵袋卸給 port_b 牙行
    for _ in range(5):
        world.advance_tick()
    assert broker.port_ledger_snapshot("port_b")["port_c"].observed_tick == 5
    assert broker.fleet_mailbag_snapshot("fleet_a1") == {}
    # 仍未靠過 port_b 的 port_a 牙行照樣維持 port_c@0
    assert broker.port_ledger_snapshot("port_a")["port_c"].observed_tick == 0
    # 若 B 商從 port_b 詢價（或 B 船到 port_b 後），就能讀到 port_b 牙行收到的 port_c@5
    b_from_b = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_b",
        owner_account=owner_book_key(trader_b),
        current_tick=world.current_tick,
    )
    assert b_from_b.observed_tick == 5


def test_l4a_3_zero_cross_owner_reservation_leakage() -> None:
    """驗收 3：same_owner_reservation_only=True 時嚴禁把其他散商的在途載貨與回程／轉港預留計入折減，僅能協調同業主自家旗艦。"""
    world, broker, trader_a, trader_b, _ = _make_three_port_world()
    # A2（屬 trader_a）從 port_b 滿載 10 grain 航向 port_c；同時讓 B1（屬 trader_b）航向 port_c（另先經測試載 iron）
    world.player_buy_for_fleet(
        fleet_id="fleet_a2", good_id="grain", quantity=Quantity.from_whole(10, TEST_QTY_SCALE)
    )
    world.player_buy_for_fleet(
        fleet_id="fleet_b1", good_id="iron", quantity=Quantity.from_whole(8, TEST_QTY_SCALE)
    )
    world.depart_fleet_with_hooks(fleet_id="fleet_a2", destination_port_id="port_c", current_tick=0)
    world.depart_fleet_with_hooks(fleet_id="fleet_b1", destination_port_id="port_c", current_tick=0)

    raw_intel = broker.get_all_trader_city_intel(
        world,
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_a),
        current_tick=0,
    )
    raw_c_grain = raw_intel["port_c"].stock_of("grain").raw
    raw_c_iron = raw_intel["port_c"].stock_of("iron").raw

    planned_returns = {
        "fleet_a2": ("port_a", "port_c", {"grain": Quantity.from_whole(5, TEST_QTY_SCALE)}),
        "fleet_b1": ("port_a", "port_c", {"iron": Quantity.from_whole(5, TEST_QTY_SCALE)}),
    }
    cfg_same_only = TraderAIConfig(
        min_dispatch_profit=Fraction(1),
        min_dispatch_roi=Fraction(1, 100),
        idle_recheck_ticks=6,
        hop_discount_step=Fraction(5, 100),
        min_discount_floor_ratio=Fraction(50, 100),
        max_cargo_hops=3,
        max_cargo_hold_ticks=336,
        in_transit_cargo_discount_ratio=Fraction(1, 1),
        planned_return_reservation_ratio=Fraction(1, 1),
        same_owner_reservation_only=True,
    )
    sell_same, buy_same = _build_projected_intel_maps(
        world=world,
        raw_intel=raw_intel,
        exclude_fleet_id="fleet_a1",
        config=cfg_same_only,
        planned_returns=planned_returns,
        owner_account=trader_a,
    )
    # 自家同業主艦隊 fleet_a2 的在途 grain 與預留均應反映於 trader_a 視角
    assert sell_same["port_c"].stock_of("grain").raw == raw_c_grain + 10 * TEST_QTY_SCALE
    assert buy_same["port_c"].stock_of("grain").raw == raw_c_grain - 5 * TEST_QTY_SCALE
    # 敵對／他商 fleet_b1 的在途 iron 與預留對 trader_a 完全不可見
    assert sell_same["port_c"].stock_of("iron").raw == raw_c_iron
    assert buy_same["port_c"].stock_of("iron").raw == raw_c_iron

    # 對照：關閉 same_owner_reservation_only（舊全球全知預扣）則會看到 fleet_b1 的 iron
    cfg_global = replace(cfg_same_only, same_owner_reservation_only=False)
    sell_glob, buy_glob = _build_projected_intel_maps(
        world=world,
        raw_intel=raw_intel,
        exclude_fleet_id="fleet_a1",
        config=cfg_global,
        planned_returns=planned_returns,
        owner_account=trader_a,
    )
    assert sell_glob["port_c"].stock_of("iron").raw == raw_c_iron + 8 * TEST_QTY_SCALE
    assert buy_glob["port_c"].stock_of("iron").raw == raw_c_iron - 5 * TEST_QTY_SCALE


def test_l4a_4_no_remote_live_price_leak_and_global_broadcast_buy_orders() -> None:
    """驗收 4：外港即時物價／庫存變化不經船隊就絕不外洩，但港口 PortBuyOrder 急單隨全球廣播立即同步給所有港商。"""
    world, broker, trader_a, _, player_1 = _make_three_port_world()
    # 玩家在遠方 port_c 直接從市場掃光 19 份 grain（讓 port_c 現地價格飆升），並掛一張 cloth 施工急單
    world.player_buy_for_fleet(
        fleet_id="fleet_p1", good_id="grain", quantity=Quantity.from_whole(19, TEST_QTY_SCALE)
    )
    world.get_city("port_c").buy_order_book.create_order(
        owner_account=AccountId(AccountType.CITY, "port_c"),
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_test_1",
        good_id="cloth",
        quantity=Quantity.from_whole(15, TEST_QTY_SCALE),
        max_unit_price=Fraction(45, 1),
        priority_rank=1,
        created_day=1,
    )

    live_c_grain_px = world.get_city("port_c").market.current_price("grain")
    intel_a_view = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_a),
        current_tick=1,
    )
    # 散商在 port_a 仍看不到 port_c 的即時 grain 暴跌庫存與高漲價
    assert intel_a_view.stock_of("grain").raw != world.get_city("port_c").market.max_buyable_quantity("grain").raw
    assert intel_a_view.current_price("grain") != live_c_grain_px
    # 但全球廣播開啟時，立即看見遠方 port_c 掛出的 cloth 施工急單
    assert "cloth" in intel_a_view.buy_orders_by_good
    assert intel_a_view.buy_orders_of("cloth")[0].remaining_qty == Quantity.from_whole(15, TEST_QTY_SCALE)

    # 對照：關閉 global_broadcast_buy_orders 時則不會廣播新急單
    world_no_bcast, broker_no_bcast, trader_a2, _, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig(global_broadcast_buy_orders=False)
    )
    world_no_bcast.get_city("port_c").buy_order_book.create_order(
        owner_account=AccountId(AccountType.CITY, "port_c"),
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_test_2",
        good_id="cloth",
        quantity=Quantity.from_whole(12, TEST_QTY_SCALE),
        max_unit_price=Fraction(45, 1),
        priority_rank=1,
        created_day=1,
    )
    no_bcast_view = broker_no_bcast.get_trader_city_intel(
        world_no_bcast,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_a2),
        current_tick=1,
    )
    assert "cloth" not in no_bcast_view.buy_orders_by_good


def test_l4a_5_mean_reversion_and_unknown_port_fallback() -> None:
    """驗收 5：驗證 30 天連續均值回歸（本地產出港歸 28 天、非產地歸 10 天、0 耗貨不變、永不硬刪）與未探明港口保底估值。"""
    world, broker, trader_a, _, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig(
            enabled=True,
            seed_initial_world_snapshots=True,
            reversion_horizon_days=30,
            stale_specialty_target_days=Fraction(28),
            stale_non_specialty_target_days=Fraction(10),
            unknown_port_fallback_daily_demand=Fraction(1),
            global_broadcast_buy_orders=True,
        )
    )
    tpd = world.config.ticks_per_day
    owner_key = owner_book_key(trader_a)
    # 第 0 天時 port_c：grain 庫存 20（日耗 10 = 2 天，本地產出 > 0）；cloth 庫存 400（日耗 10 = 40 天，無本地產出）；iron 庫存 50（日耗 0）
    s0 = broker.get_trader_city_intel(
        world, "port_c", observer_port_id="port_a", owner_account=owner_key, current_tick=0
    )
    assert s0.stock_of("grain") == Quantity.from_whole(20, TEST_QTY_SCALE)
    assert s0.stock_of("cloth") == Quantity.from_whole(400, TEST_QTY_SCALE)
    assert s0.stock_of("iron") == Quantity.from_whole(50, TEST_QTY_SCALE)

    # 15 天後（半程 w=0.5）：grain 回歸至 (2 + 28)/2 = 15 天 (150 份)；cloth 回歸至 (40 + 10)/2 = 25 天 (250 份)
    s15 = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_key,
        current_tick=15 * tpd,
    )
    assert s15.stock_of("grain") == Quantity.from_whole(150, TEST_QTY_SCALE)
    assert s15.stock_of("cloth") == Quantity.from_whole(250, TEST_QTY_SCALE)
    assert s15.stock_of("iron") == Quantity.from_whole(50, TEST_QTY_SCALE)

    # 30 天與 90 天後（封頂 w=1.0）：grain 28 天 (280 份)、cloth 10 天 (100 份)，且 90 天仍保留在候選清單中絕不被刪除
    for age_d in (30, 90):
        s_late = broker.get_trader_city_intel(
            world,
            "port_c",
            observer_port_id="port_a",
            owner_account=owner_key,
            current_tick=age_d * tpd,
        )
        assert s_late.stock_of("grain") == Quantity.from_whole(280, TEST_QTY_SCALE)
        assert s_late.stock_of("cloth") == Quantity.from_whole(100, TEST_QTY_SCALE)
        assert s_late.stock_of("iron") == Quantity.from_whole(50, TEST_QTY_SCALE)
        assert s_late.is_unknown_fallback is False
        all_late = broker.get_all_trader_city_intel(
            world,
            observer_port_id="port_a",
            owner_account=owner_key,
            current_tick=age_d * tpd,
        )
        assert "port_c" in all_late

    # 未播撒第 0 天基準時（未知港口）：不偷窺即時庫存，只用靜態特產與 unknown_port_fallback_daily_demand 建構安全探索基價
    world_cold, broker_cold, tr_a_cold, _, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig(
            enabled=True,
            seed_initial_world_snapshots=False,
            stale_specialty_target_days=Fraction(28),
            stale_non_specialty_target_days=Fraction(10),
            unknown_port_fallback_daily_demand=Fraction(2),
        )
    )
    unk = broker_cold.get_trader_city_intel(
        world_cold,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(tr_a_cold),
        current_tick=0,
    )
    assert unk.is_unknown_fallback is True
    assert unk.observed_tick == 0
    assert unk.consumption_of("grain") == Fraction(2)
    # grain 是 port_c 的特產 -> 28 天 * 2 單位/天 = 56 份；cloth/iron 非特產 -> 10 天 * 2 = 20 份（與實際庫存 20/400/50 無關）
    assert unk.stock_of("grain") == Quantity.from_whole(56, TEST_QTY_SCALE)
    assert unk.stock_of("cloth") == Quantity.from_whole(20, TEST_QTY_SCALE)
    assert unk.stock_of("iron") == Quantity.from_whole(20, TEST_QTY_SCALE)


def test_l4a_6_population_and_workshop_counts_snapshot_cache_invalidation() -> None:
    """驗收 6：情報快照正確攜帶 total_population 與各貨在職工坊棟數，封存／重啟工坊時快取即時失效。"""
    world, _, _, _, _ = _make_three_port_world()
    city_a = world.get_city("port_a")
    assert city_a.total_population == 10
    assert dict(city_a.active_workshop_counts_by_good) == {"grain": 1}

    snap_before = capture_live_city_intel(world, "port_a", current_tick=12)
    assert snap_before.total_population == 10
    assert snap_before.active_workshop_count_of("grain") == 1
    assert snap_before.active_workshop_count_of("cloth") == 0

    # 封存後 cache 必須立刻失效並反映 0 棟
    city_a.mothball_workshop("ws_a_g", day=1)
    assert dict(city_a.active_workshop_counts_by_good) == {}
    snap_moth = capture_live_city_intel(world, "port_a", current_tick=13)
    assert snap_moth.active_workshop_count_of("grain") == 0

    # 重啟後 active_workers 仍為 0，故在職棟數維持 0，待結算補滿職工後自動轉為 1
    city_a.reopen_workshop("ws_a_g", day=1)
    assert dict(city_a.active_workshop_counts_by_good) == {}


def test_l4a_7_b1_advisor_reads_raw_broker_ledger_and_min_sample_guard() -> None:
    """驗收 7：B-1 大商賈只讀本港牙行「原生未回歸」快照（絕不看散商私有簿、不收未知港保底），並強制套用最小樣本防呆。"""
    world, broker, trader_a, _, _ = _make_three_port_world()
    # A2 到 port_c 取得 tick=4 的新鮮快照（此時 port_c 進港後狀態只存在 A 商私人簿，不在 port_a 牙行）
    world.depart_fleet_with_hooks(fleet_id="fleet_a2", destination_port_id="port_c", current_tick=0)
    for _ in range(5):
        world.advance_tick()

    b1_view_at_a = broker.get_all_city_intel(
        world, observer_port_id="port_a", current_tick=15 * TEST_TICKS_PER_DAY
    )
    raw_port_ledger_c = broker.port_ledger_snapshot("port_a")["port_c"]
    # 1. B-1 收到的 port_c 仍是 port_a 牙行 tick=0 原生快照，而非 A 商私有 tick=4，也未做散商均值回歸
    assert b1_view_at_a["port_c"].observed_tick == 0
    assert b1_view_at_a["port_c"].stocks_by_good == raw_port_ledger_c.stocks_by_good
    assert b1_view_at_a["port_c"] is raw_port_ledger_c

    # 2. 冷啟動無已知外港時，B-1 get_all_city_intel 只回傳本港，絕不摻入 unknown_fallback 假樣本
    world_cold, broker_cold, _, _, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig(seed_initial_world_snapshots=False)
    )
    cold_b1 = broker_cold.get_all_city_intel(
        world_cold, observer_port_id="port_a", current_tick=0
    )
    assert set(cold_b1.keys()) == {"port_a"}

    # 3. 小樣本防呆門檻測試：min_external_consumer_ports=3 / min_external_producer_ports=2
    adv_cfg = MerchantAdvisorConfig(
        high_price_ratio_of_base=Fraction(105, 100),
        hot_shortage_price_ratio_of_base=Fraction(135, 100),
        local_shortage_band_day_ratio=Fraction(50, 100),
        local_tight_stock_days=Fraction(15, 1),
        export_local_max_stock_days=Fraction(22, 1),
        external_shortage_port_ratio=Fraction(25, 100),
        external_producer_glut_port_ratio=Fraction(50, 100),
        external_priority_bonus_weight=Fraction(15, 100),
        mothball_extreme_glut_stock_days=Fraction(45, 1),
        intel_max_age_days=30,
        min_external_consumer_ports=3,
        min_external_producer_ports=2,
    )
    model = FiveBandPriceModel({"grain": _profile(10)})
    cons_10 = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(10)})
    cons_0 = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(0)})

    def _ext_snap(
        cid: str,
        stock_days: int,
        *,
        is_spec: bool,
        has_true_demand: bool = True,
    ) -> CityMarketIntel:
        return CityMarketIntel(
            city_id=cid,
            qty_scale=TEST_QTY_SCALE,
            money_scale=TEST_MONEY_SCALE,
            trade_tax_rate=TEST_TAX_RATE,
            price_model=model,
            daily_consumption=cons_10,
            specialty_goods=frozenset({"grain"} if is_spec else ()),
            stocks_by_good={"grain": Quantity.from_whole(stock_days * 10, TEST_QTY_SCALE)},
            observed_tick=0,
            true_daily_consumption=cons_10 if has_true_demand else cons_0,
        )

    # 僅 2 座外部缺糧消費港 + 1 座過剩產地港：均未達最小樣本數，不可輕信外港訊號
    ext_small = {
        "c1": _ext_snap("c1", 1, is_spec=False, has_true_demand=True),
        "c2": _ext_snap("c2", 1, is_spec=False, has_true_demand=True),
        "p1": _ext_snap("p1", 60, is_spec=True, has_true_demand=False),
    }
    view_small = analyze_external_good_view(
        "grain",
        base_price=Fraction(10),
        fresh_external_intels=ext_small,
        config=adv_cfg,
    )
    assert view_small.consumer_ports == 2
    assert view_small.has_consumer_intel is False
    assert view_small.consumer_is_shortage is False
    assert view_small.producer_ports == 1
    assert view_small.has_producer_intel is False
    assert view_small.producer_is_glutted is False

    # 補齊至 3 消費港 + 2 產地港後：正確放行雙側訊號
    ext_enough = dict(ext_small)
    ext_enough["c3"] = _ext_snap("c3", 1, is_spec=False, has_true_demand=True)
    ext_enough["p2"] = _ext_snap("p2", 60, is_spec=True, has_true_demand=False)
    view_enough = analyze_external_good_view(
        "grain",
        base_price=Fraction(10),
        fresh_external_intels=ext_enough,
        config=adv_cfg,
    )
    assert view_enough.consumer_ports == 3
    assert view_enough.has_consumer_intel is True
    assert view_enough.consumer_is_shortage is True
    assert view_enough.producer_ports == 2
    assert view_enough.has_producer_intel is True
    assert view_enough.producer_is_glutted is True

    # 4. CityExpansionEngine 實際掛載 BrokerIntelNetwork 可正常跨過 intel_max_age_days 運作不崩潰
    built_real = build_world_from_data(load_world_data(DATA_DIR), seed_override=42)
    assert built_real.city_expansion_config.min_external_consumer_ports == 3
    assert built_real.city_expansion_config.min_external_producer_ports == 2
    ce_cfg = replace(
        built_real.city_expansion_config,
        enabled=True,
        decision_interval_days=3,
        intel_max_age_days=5,
    )
    recipes_by_output = {
        "grain": WorkshopRecipeBlueprint(
            output_good_id="grain",
            tier=1,
            worker_class=ResidentClass.POOR,
            max_workers=10,
            full_output_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        ),
        "cloth": WorkshopRecipeBlueprint(
            output_good_id="cloth",
            tier=1,
            worker_class=ResidentClass.POOR,
            max_workers=10,
            full_output_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        ),
    }
    good_tiers = {"grain": 1, "cloth": 1, "iron": 1}
    base_prices = {"grain": Fraction(10), "cloth": Fraction(30), "iron": Fraction(20)}
    ce_engine = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output=recipes_by_output,
        good_tiers=good_tiers,
        intel_provider=broker,
        stagger_seed=42,
    )
    ce_engine.initialize_phases(tuple(sorted(world.list_city_ids())))
    world.set_city_expansion_handler(ce_engine)
    for _ in range(12):
        world.advance_day()
    assert world.current_day == 12


def test_l4a_8_tools_1_2_3_independent_switches() -> None:
    """驗收 8：工具 1（新鮮度風險折減）、工具 2（Top-K 航線分流）、工具 3（母港貧民必需品預防性補糧）皆可獨立開關並驗證行為正確。"""
    base_cfg = TraderAIConfig(
        min_dispatch_profit=Fraction(1),
        min_dispatch_roi=Fraction(1, 100),
        idle_recheck_ticks=6,
        hop_discount_step=Fraction(5, 100),
        min_discount_floor_ratio=Fraction(50, 100),
        max_cargo_hops=3,
        max_cargo_hold_ticks=336,
        initial_stagger_seed=42,
        enable_freshness_risk_discount=True,
        freshness_discount_horizon_days=30,
        freshness_min_confidence_ratio=Fraction(70, 100),
        enable_top_k_route_dispersion=True,
        dispersion_top_k=3,
        dispersion_score_min_ratio=Fraction(88, 100),
        enable_home_port_preventive_restock=True,
        preventive_restock_low_stock_days=Fraction(15, 1),
        preventive_restock_priority_multiplier=Fraction(150, 100),
        home_port_return_priority_multiplier=Fraction(135, 100),
        preventive_restock_good_ids=frozenset({"grain"}),
    )
    model = FiveBandPriceModel({"grain": _profile(10)})
    cons = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(10)})
    tpd = 24

    def _intel(
        *,
        observed_tick: int,
        stock_days: int,
        local_prod: Fraction = Fraction(0),
        unknown: bool = False,
    ) -> CityMarketIntel:
        return CityMarketIntel(
            city_id="port_x",
            qty_scale=TEST_QTY_SCALE,
            money_scale=TEST_MONEY_SCALE,
            trade_tax_rate=TEST_TAX_RATE,
            price_model=model,
            daily_consumption=cons,
            specialty_goods=frozenset(),
            stocks_by_good={"grain": Quantity.from_whole(stock_days * 10, TEST_QTY_SCALE)},
            observed_tick=observed_tick,
            true_daily_consumption=cons,
            local_daily_production=MappingProxyType({"grain": local_prod}),
            is_unknown_fallback=unknown,
        )

    # --- 工具 1：新鮮度風險折減 ---
    ai_t1_on = TrampTraderAI(config=base_cfg)
    ai_t1_off = TrampTraderAI(
        config=replace(base_cfg, enable_freshness_risk_discount=False)
    )
    cur_t = 30 * tpd
    assert ai_t1_on._freshness_confidence_multiplier(
        _intel(observed_tick=cur_t, stock_days=10), cur_t, tpd
    ) == Fraction(1, 1)
    assert ai_t1_on._freshness_confidence_multiplier(
        _intel(observed_tick=15 * tpd, stock_days=10), cur_t, tpd
    ) == Fraction(85, 100)
    assert ai_t1_on._freshness_confidence_multiplier(
        _intel(observed_tick=0, stock_days=10), cur_t, tpd
    ) == Fraction(70, 100)
    assert ai_t1_on._freshness_confidence_multiplier(
        _intel(observed_tick=cur_t, stock_days=10, unknown=True), cur_t, tpd
    ) == Fraction(70, 100)
    assert ai_t1_off._freshness_confidence_multiplier(
        _intel(observed_tick=0, stock_days=10), cur_t, tpd
    ) == Fraction(1, 1)

    # --- 工具 2：Top-K 航線確定性分流 ---
    ai_t2_on = TrampTraderAI(config=base_cfg)
    ai_t2_off = TrampTraderAI(
        config=replace(base_cfg, enable_top_k_route_dispersion=False)
    )
    scores = [Fraction(100), Fraction(92), Fraction(90), Fraction(50)]
    seen_on: set[int] = set()
    for tick in range(40):
        idx_on, disp_on = ai_t2_on._select_dispersed_candidate_index(
            fleet_id=f"fl_{tick % 5}",
            port_id="port_a",
            current_tick=tick,
            salt="outbound",
            scores=scores,
        )
        assert idx_on in (0, 1, 2)  # 50 < 100 * 0.88，絕不會選到索引 3
        assert disp_on is (idx_on != 0)
        seen_on.add(idx_on)
        # 相同種子與輸入必須 100% 可重現
        assert (
            ai_t2_on._select_dispersed_candidate_index(
                fleet_id=f"fl_{tick % 5}",
                port_id="port_a",
                current_tick=tick,
                salt="outbound",
                scores=scores,
            )
            == (idx_on, disp_on)
        )
        # 關閉時必固定取第 0 名
        assert ai_t2_off._select_dispersed_candidate_index(
            fleet_id=f"fl_{tick % 5}",
            port_id="port_a",
            current_tick=tick,
            salt="outbound",
            scores=scores,
        ) == (0, False)
    assert seen_on == {0, 1, 2}

    # --- 工具 3：母港現地零產出貧民必需品預防性補糧 ---
    bundle = load_world_data(DATA_DIR)
    poor_nec = frozenset(
        bundle.consumption.necessity_shortage_penalties[ResidentClass.POOR].keys()
    )
    assert "rice" in poor_nec  # 動態由 data/consumption.json 讀取，禁止寫死單一貨物
    ai_t3_on = TrampTraderAI(config=base_cfg)
    ai_t3_off = TrampTraderAI(
        config=replace(base_cfg, enable_home_port_preventive_restock=False)
    )
    # 抵港預估庫存 14 天 <= 15 天（非緊急帶）且現地零產出 -> 啟動 1.5x
    mult_hit, is_prev = ai_t3_on._home_port_priority_multiplier(
        _intel(observed_tick=0, stock_days=14, local_prod=Fraction(0)),
        ("grain",),
        urgent_voyage_days=Fraction(0),
        arrival_voyage_days=Fraction(0),
    )
    assert mult_hit == Fraction(150, 100)
    assert is_prev is True

    # 即使同時碰觸緊急帶（base=1.35x），應取 max(1.35, 1.5)=1.5 而非雙重相乘
    mult_both, is_prev_both = ai_t3_on._home_port_priority_multiplier(
        _intel(observed_tick=0, stock_days=2, local_prod=Fraction(0)),
        ("grain",),
        urgent_voyage_days=Fraction(0),
        arrival_voyage_days=Fraction(0),
    )
    assert mult_both == Fraction(150, 100)
    assert is_prev_both is True

    # 若母港現地有自產（local_prod > 0）或庫存 > 15 天，絕不誤觸發預防補糧
    mult_local_prod, is_prev_lp = ai_t3_on._home_port_priority_multiplier(
        _intel(observed_tick=0, stock_days=14, local_prod=Fraction(5)),
        ("grain",),
        urgent_voyage_days=Fraction(0),
        arrival_voyage_days=Fraction(0),
    )
    assert mult_local_prod == Fraction(1, 1)
    assert is_prev_lp is False
    mult_high_stock, is_prev_hs = ai_t3_on._home_port_priority_multiplier(
        _intel(observed_tick=0, stock_days=20, local_prod=Fraction(0)),
        ("grain",),
        urgent_voyage_days=Fraction(0),
        arrival_voyage_days=Fraction(0),
    )
    assert mult_high_stock == Fraction(1, 1)
    assert is_prev_hs is False

    # 工具 3 關閉時僅保留原本緊急帶 1.35x 或 1.0x
    mult_off, is_prev_off = ai_t3_off._home_port_priority_multiplier(
        _intel(observed_tick=0, stock_days=14, local_prod=Fraction(0)),
        ("grain",),
        urgent_voyage_days=Fraction(0),
        arrival_voyage_days=Fraction(0),
    )
    assert mult_off == Fraction(1, 1)
    assert is_prev_off is False


def test_l4a_9_ten_day_real_world_smoke_and_red_lines() -> None:
    """驗收 9：真實 16 城世界執行 10 天 L4A 全套模擬＋彙整腳本冒煙驗證，確認紅線全 0 誤差且牙行遙測與計時探針運作正常。"""
    rep = run_long_horizon_seed(
        data_dir=DATA_DIR,
        days=10,
        milestones=(5, 10),
        seed=42,
        actions_run_url="https://example.invalid/l4a/1",
    )
    assert rep["all_red_lines_passed"] is True
    assert rep["broker_intel_enabled"] is True
    assert rep["trader_allow_negative_buy"] is True
    assert rep["trader_tools_enabled"] == {
        "same_owner_reservation_only": True,
        "freshness_risk_discount": False,
        "top_k_route_dispersion": True,
        "home_port_preventive_restock": True,
    }
    assert "tick_broker_intel_sync" in rep["phase_timings_seconds"]

    final_m = rep["milestones"][-1]
    rl = final_m["red_lines"]
    assert rl["max_daily_money_imbalance_raw"] == 0
    assert rl["max_daily_goods_imbalance_raw"] == 0
    assert rl["full_replay_money_imbalance_raw"] == 0
    assert rl["crew_mismatch_count"] == 0
    assert rl["zombie_fleets_count"] == 0
    assert rl["max_trader_pnl_diff_raw"] == 0
    assert rl["fleet_time_mismatch_count"] == 0

    l4a = final_m["l4a_telemetry"]
    bih = l4a["broker_intel_health"]
    assert bih["enabled"] is True
    assert bih["arrival_sync_count"] > 0
    assert bih["departure_sync_count"] > 0
    assert bih["mailbag_deliveries"] > 0
    assert bih["known_external_pairs"] == 16 * 15
    assert bih["unknown_external_pairs"] == 0

    summary, summary_md = summarize_long_horizon_reports([rep])
    assert summary["l4a_summary"]["broker_intel_health"]["enabled"] is True
    assert "八、L4A 牙行延遲情報" in summary_md


def test_l4a_step2_differentiated_risk_discount_math_and_planning() -> None:
    """驗證 L4A 第二步差異化風險折減：時間/深度/複合公式、逐貨規劃整合、快篩一致與大/小船自然分流。"""
    tpd = TEST_TICKS_PER_DAY
    cfg_on = TraderAIConfig(
        min_dispatch_profit=Fraction(1),
        min_dispatch_roi=Fraction(1, 100),
        idle_recheck_ticks=6,
        hop_discount_step=Fraction(5, 100),
        min_discount_floor_ratio=Fraction(50, 100),
        max_cargo_hops=3,
        max_cargo_hold_ticks=336,
        initial_stagger_seed=42,
        voyage_consumption_projection_ratio=Fraction(0),
        enable_differentiated_risk_discount=True,
        risk_time_horizon_days=30,
        risk_time_min_ratio=Fraction(75, 100),
        risk_depth_start_days=Fraction(2, 1),
        risk_depth_full_days=Fraction(12, 1),
        risk_depth_min_ratio=Fraction(70, 100),
        risk_combined_min_ratio=Fraction(55, 100),
    )
    cfg_off = replace(cfg_on, enable_differentiated_risk_discount=False)

    model = FiveBandPriceModel({"rice": _profile(10)})
    cons_shallow = DailyConsumptionSnapshot.from_mapping({"rice": Fraction(5)})
    cons_deep = DailyConsumptionSnapshot.from_mapping({"rice": Fraction(50)})
    cons_origin = DailyConsumptionSnapshot.from_mapping({"rice": Fraction(20)})
    cons_zero = DailyConsumptionSnapshot.from_mapping({"rice": Fraction(0)})

    def _make_intel(
        *,
        cid: str,
        cons: DailyConsumptionSnapshot,
        stock_whole: int,
        observed_tick: int,
        unknown: bool = False,
    ) -> CityMarketIntel:
        return CityMarketIntel(
            city_id=cid,
            qty_scale=TEST_QTY_SCALE,
            money_scale=TEST_MONEY_SCALE,
            trade_tax_rate=TEST_TAX_RATE,
            price_model=model,
            daily_consumption=cons,
            specialty_goods=frozenset(),
            stocks_by_good={"rice": Quantity.from_whole(stock_whole, TEST_QTY_SCALE)},
            observed_tick=observed_tick,
            true_daily_consumption=cons,
            is_unknown_fallback=unknown,
        )

    cur_tick = 30 * tpd
    known_intel = _make_intel(
        cid="dest_port",
        cons=cons_shallow,
        stock_whole=5,
        observed_tick=15 * tpd,
    )
    fresh_intel = _make_intel(
        cid="dest_port",
        cons=cons_shallow,
        stock_whole=5,
        observed_tick=cur_tick,
    )
    unknown_intel = _make_intel(
        cid="unknown_port",
        cons=cons_shallow,
        stock_whole=5,
        observed_tick=0,
        unknown=True,
    )

    # 1. 時間折減倍率驗證（開關關閉時恆為 1）
    assert compute_time_risk_multiplier(
        dest_intel=fresh_intel,
        current_tick=cur_tick,
        effective_travel_ticks=0,
        ticks_per_day=tpd,
        config=cfg_on,
    ) == Fraction(1, 1)
    # age=15d, travel=0d -> 1 - 0.25 * (15/30) = 0.875
    assert compute_time_risk_multiplier(
        dest_intel=known_intel,
        current_tick=cur_tick,
        effective_travel_ticks=0,
        ticks_per_day=tpd,
        config=cfg_on,
    ) == Fraction(7, 8)
    # age=15d, travel=15d -> 30d window cap -> 0.75
    assert compute_time_risk_multiplier(
        dest_intel=known_intel,
        current_tick=cur_tick,
        effective_travel_ticks=15 * tpd,
        ticks_per_day=tpd,
        config=cfg_on,
    ) == Fraction(3, 4)
    assert compute_time_risk_multiplier(
        dest_intel=unknown_intel,
        current_tick=cur_tick,
        effective_travel_ticks=2 * tpd,
        ticks_per_day=tpd,
        config=cfg_on,
    ) == Fraction(3, 4)
    assert compute_time_risk_multiplier(
        dest_intel=known_intel,
        current_tick=cur_tick,
        effective_travel_ticks=15 * tpd,
        ticks_per_day=tpd,
        config=cfg_off,
    ) == Fraction(1, 1)

    # 2. 貨量深度折減倍率驗證（daily=5 -> 2d=10, 7d=35, 12d=60）
    assert compute_depth_risk_multiplier(
        qty=Fraction(10), daily_consumption=Fraction(5), config=cfg_on
    ) == Fraction(1, 1)
    assert compute_depth_risk_multiplier(
        qty=Fraction(35), daily_consumption=Fraction(5), config=cfg_on
    ) == Fraction(85, 100)
    assert compute_depth_risk_multiplier(
        qty=Fraction(60), daily_consumption=Fraction(5), config=cfg_on
    ) == Fraction(70, 100)
    assert compute_depth_risk_multiplier(
        qty=Fraction(80), daily_consumption=Fraction(5), config=cfg_on
    ) == Fraction(70, 100)
    assert compute_depth_risk_multiplier(
        qty=Fraction(5), daily_consumption=Fraction(0), config=cfg_on
    ) == Fraction(70, 100)
    assert compute_depth_risk_multiplier(
        qty=Fraction(80), daily_consumption=Fraction(5), config=cfg_off
    ) == Fraction(1, 1)

    # 3. 複合保底 0.55（0.75 * 0.70 = 0.525 -> clamp 至 0.55）
    assert compute_combined_risk_multiplier(
        time_mult=Fraction(75, 100),
        qty=Fraction(60),
        daily_consumption=Fraction(5),
        config=cfg_on,
    ) == Fraction(55, 100)

    # 4. 逐貨買量規劃：在低日耗＋較舊／遠港上，第二步開關啟用會自動壓低買貨量並精確對應折減期望淨利
    origin_abundant = _make_intel(
        cid="origin_port",
        cons=cons_origin,
        stock_whole=600,  # 30 天 -> Band 4 地板/低價買貨
        observed_tick=cur_tick,
    )
    shallow_target = _make_intel(
        cid="shallow_port",
        cons=cons_shallow,
        stock_whole=10,  # 2 天 -> 高溢價 Band 0/1
        observed_tick=cur_tick - 10 * tpd,
    )
    travel_t = 5 * tpd  # time window = 10 + 5 = 15 天 -> m_time = 0.875
    plan_off = plan_trade_route(
        origin_intel=origin_abundant,
        dest_intel=shallow_target,
        travel_ticks=travel_t,
        remaining_cargo_space=Fraction(100),
        available_cash=Money.from_whole(50000, TEST_MONEY_SCALE),
        unlimited_cash=True,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1),
        leftover_goods=None,
        config=cfg_off,
        ticks_per_day=tpd,
        current_tick=cur_tick,
    )
    plan_on = plan_trade_route(
        origin_intel=origin_abundant,
        dest_intel=shallow_target,
        travel_ticks=travel_t,
        remaining_cargo_space=Fraction(100),
        available_cash=Money.from_whole(50000, TEST_MONEY_SCALE),
        unlimited_cash=True,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1),
        leftover_goods=None,
        config=cfg_on,
        ticks_per_day=tpd,
        current_tick=cur_tick,
    )
    assert plan_off.qualifies and plan_on.qualifies
    qty_off = dict(plan_off.buy_quantities)["rice"]
    qty_on = dict(plan_on.buy_quantities)["rice"]
    assert qty_on < qty_off

    # 驗證精確對帳：plan_on.expected_new_profit 精確等於 quote_risk_discounted_sell_net - buy_cost
    expected_buy = origin_abundant.quote_buy_total("rice", qty_on)[2]
    t_mult = compute_time_risk_multiplier(
        dest_intel=shallow_target,
        current_tick=cur_tick,
        effective_travel_ticks=travel_t,
        ticks_per_day=tpd,
        config=cfg_on,
    )
    expected_sell_risk = quote_risk_discounted_sell_net(
        dest_intel=shallow_target,
        good_id="rice",
        quantity=qty_on,
        time_mult=t_mult,
        config=cfg_on,
    )
    assert plan_on.expected_new_profit.raw == expected_sell_risk.raw - expected_buy.raw

    # 關閉開關應完全退回無折減物理估值（與 quote_sell_net 一致）
    assert quote_risk_discounted_sell_net(
        dest_intel=shallow_target,
        good_id="rice",
        quantity=qty_off,
        time_mult=Fraction(1),
        config=cfg_off,
    ) == shallow_target.quote_sell_net("rice", qty_off)[2]

    # 驗證浮點快篩與精確規劃一致性
    fast_net, _, fast_buys, _ = _fast_screen_route_float_detail(
        origin_intel=origin_abundant,
        dest_intel=shallow_target,
        remaining_cargo_space=100.0,
        available_cash_float=50000.0,
        unlimited_cash=True,
        per_good_spaces_float=None,
        default_space_float=1.0,
        leftover_goods=None,
        config=cfg_on,
        current_tick=cur_tick,
        risk_travel_ticks=travel_t,
        ticks_per_day=tpd,
    )
    assert abs(fast_net - float(plan_on.expected_net_profit.to_fraction())) < 2.0
    assert abs(fast_buys["rice"] - float(qty_on.to_fraction())) < 0.5

    # 5. 大船自然避開淺港轉往大港、小船於淺港仍不吃深度折減而具相對優勢
    shallow_scarce_target = _make_intel(
        cid="shallow_scarce_port",
        cons=cons_shallow,  # daily=5
        stock_whole=1,  # 0.2 天（Band 0 高溢價缺貨，但僅能吸收小量）
        observed_tick=cur_tick - 10 * tpd,
    )
    deep_target = _make_intel(
        cid="deep_port",
        cons=cons_deep,  # daily=50
        stock_whole=200,  # 4.0 天（Band 1 較平穩價位，但可容納整條大船不吃深度折減）
        observed_tick=cur_tick - 10 * tpd,
    )
    # 小船（載重 10 <= 淺港 2 天消費量）：無深度折減 -> Band 0 淺港更賺
    small_to_shallow = plan_trade_route(
        origin_intel=origin_abundant,
        dest_intel=shallow_scarce_target,
        travel_ticks=travel_t,
        remaining_cargo_space=Fraction(10),
        available_cash=Money.from_whole(50000, TEST_MONEY_SCALE),
        unlimited_cash=True,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1),
        leftover_goods=None,
        config=cfg_on,
        ticks_per_day=tpd,
        current_tick=cur_tick,
    )
    small_to_deep = plan_trade_route(
        origin_intel=origin_abundant,
        dest_intel=deep_target,
        travel_ticks=travel_t,
        remaining_cargo_space=Fraction(10),
        available_cash=Money.from_whole(50000, TEST_MONEY_SCALE),
        unlimited_cash=True,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1),
        leftover_goods=None,
        config=cfg_on,
        ticks_per_day=tpd,
        current_tick=cur_tick,
    )
    assert small_to_shallow.score_per_tick > small_to_deep.score_per_tick

    # 大船（載重 100）：淺港僅 5/天，載多立刻砸穿價帶並吃滿深度折減 0.70；大港 50/天，載 100 僅 2 天零深度折減 -> 大港分數大勝
    large_to_shallow = plan_trade_route(
        origin_intel=origin_abundant,
        dest_intel=shallow_scarce_target,
        travel_ticks=travel_t,
        remaining_cargo_space=Fraction(100),
        available_cash=Money.from_whole(50000, TEST_MONEY_SCALE),
        unlimited_cash=True,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1),
        leftover_goods=None,
        config=cfg_on,
        ticks_per_day=tpd,
        current_tick=cur_tick,
    )
    large_to_deep = plan_trade_route(
        origin_intel=origin_abundant,
        dest_intel=deep_target,
        travel_ticks=travel_t,
        remaining_cargo_space=Fraction(100),
        available_cash=Money.from_whole(50000, TEST_MONEY_SCALE),
        unlimited_cash=True,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1),
        leftover_goods=None,
        config=cfg_on,
        ticks_per_day=tpd,
        current_tick=cur_tick,
    )
    assert large_to_deep.score_per_tick > large_to_shallow.score_per_tick

    # 也檢查 daily=0 邊界不會報錯或出現負數
    zero_target = _make_intel(
        cid="zero_port",
        cons=cons_zero,
        stock_whole=0,
        observed_tick=cur_tick,
    )
    zero_plan = plan_trade_route(
        origin_intel=origin_abundant,
        dest_intel=zero_target,
        travel_ticks=tpd,
        remaining_cargo_space=Fraction(50),
        available_cash=Money.from_whole(50000, TEST_MONEY_SCALE),
        unlimited_cash=True,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1),
        leftover_goods=None,
        config=cfg_on,
        ticks_per_day=tpd,
        current_tick=cur_tick,
    )
    assert zero_plan.expected_new_profit.raw >= 0


def test_l4a_step3_relief_buy_order_broker_only_zero_leakage() -> None:
    """L4A 第三步硬驗證：CONSTRUCTION 仍全圖廣播，RELIEF 救援單嚴格不廣播、只隨牙行／郵袋延遲流轉且無跨商洩漏。"""
    world, broker, trader_a, trader_b, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig(
            enabled=True,
            seed_initial_world_snapshots=True,
            reversion_horizon_days=30,
            stale_specialty_target_days=Fraction(28),
            stale_non_specialty_target_days=Fraction(10),
            unknown_port_fallback_daily_demand=Fraction(1),
            global_broadcast_buy_orders=True,
        )
    )
    city_c = world.get_city("port_c")
    c_acct = AccountId(AccountType.CITY, "port_c")
    city_c.buy_order_book.create_order(
        owner_account=c_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_c_const",
        good_id="cloth",
        quantity=Quantity.from_whole(15, TEST_QTY_SCALE),
        max_unit_price=Fraction(45, 1),
        priority_rank=0,
        created_day=1,
        destination_warehouse_id=None,
        market_premium_multiplier=Fraction(105, 100),
    )
    city_c.buy_order_book.create_order(
        owner_account=c_acct,
        purpose=BuyOrderPurpose.RELIEF,
        target_id="relief:port_c:grain",
        good_id="grain",
        quantity=Quantity.from_whole(25, TEST_QTY_SCALE),
        max_unit_price=Fraction(12, 1),
        priority_rank=0,
        created_day=1,
        destination_warehouse_id=city_c.city_warehouse.warehouse_id,
        market_premium_multiplier=Fraction(105, 100),
    )

    # 1. 第 1 tick 無船從 port_c 出航：在 port_a 的 trader_a / trader_b 皆立即可見 CONSTRUCTION（cloth），絕看不到 RELIEF（grain）
    for owner in (trader_a, trader_b):
        view_c = broker.get_trader_city_intel(
            world,
            "port_c",
            observer_port_id="port_a",
            owner_account=owner_book_key(owner),
            current_tick=1,
        )
        assert "cloth" in view_c.buy_orders_by_good
        assert view_c.buy_orders_of("cloth")[0].purpose is BuyOrderPurpose.CONSTRUCTION
        assert "grain" not in view_c.buy_orders_by_good

    # 2. 未知港保底亦僅保留 CONSTRUCTION、絕不偷看 RELIEF
    unseeded_world, unseeded_broker, u_a, _, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig(
            enabled=True,
            seed_initial_world_snapshots=False,
            global_broadcast_buy_orders=True,
        )
    )
    uc = unseeded_world.get_city("port_c")
    uc_acct = AccountId(AccountType.CITY, "port_c")
    uc.buy_order_book.create_order(
        owner_account=uc_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_u_const",
        good_id="cloth",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        max_unit_price=Fraction(45, 1),
        priority_rank=0,
        created_day=1,
    )
    uc.buy_order_book.create_order(
        owner_account=uc_acct,
        purpose=BuyOrderPurpose.RELIEF,
        target_id="relief:port_c:grain",
        good_id="grain",
        quantity=Quantity.from_whole(25, TEST_QTY_SCALE),
        max_unit_price=Fraction(12, 1),
        priority_rank=0,
        created_day=1,
        destination_warehouse_id=uc.city_warehouse.warehouse_id,
    )
    u_view = unseeded_broker.get_trader_city_intel(
        unseeded_world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(u_a),
        current_tick=1,
    )
    assert u_view.is_unknown_fallback is True
    assert "cloth" in u_view.buy_orders_by_good
    assert "grain" not in u_view.buy_orders_by_good

    # 3. 實質航行傳遞：把 fleet_a2 移至 port_c 再出航回 port_a，僅 trader_a 自己業主簿能提前見 RELIEF，port_a 上的 trader_b 仍不知情
    #    先讓 fleet_a2 從 port_b 航至 port_c（距離 5 tick）並折返 port_a（距離 10 tick）
    world.depart_fleet_with_hooks(
        fleet_id="fleet_a2",
        destination_port_id="port_c",
        current_tick=world.current_tick,
    )
    while world.fleet_registry.get_fleet("fleet_a2").voyage is not None:
        world.advance_tick()
    assert world.fleet_registry.get_fleet("fleet_a2").current_port_id == "port_c"

    # 離開 port_c 往 port_a（總長 10 tick），中途在第 1 步尚未靠港前，trader_b 仍看不到 grain RELIEF
    world.depart_fleet_with_hooks(
        fleet_id="fleet_a2",
        destination_port_id="port_a",
        current_tick=world.current_tick,
    )
    world.advance_tick()
    mid_b = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=world.current_tick,
    )
    assert "grain" not in mid_b.buy_orders_by_good

    # fleet_a2 實際靠港 port_a 卸郵袋給 port_a 牙行後，port_a 上的 trader_b 方可透過本港牙行看見 port_c 的 RELIEF
    while world.fleet_registry.get_fleet("fleet_a2").voyage is not None:
        world.advance_tick()
    after_b = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=world.current_tick,
    )
    assert "grain" in after_b.buy_orders_by_good
    rel_entry = after_b.buy_orders_of("grain")[0]
    assert rel_entry.purpose is BuyOrderPurpose.RELIEF
    assert rel_entry.deposits_to_city_market is True
    assert rel_entry.remaining_qty == Quantity.from_whole(25, TEST_QTY_SCALE)


def test_l4a_step3_relief_daily_lifecycle_and_planner_deposit_parity() -> None:
    """L4A 第三步生命週期（<5天觸發至10天/5-10天遲滯/>=10天撤單/產地排除/錢包守門）與入倉滑價規劃一致性。"""
    world, _, trader_a, _, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig(enabled=False)
    )
    city_a = world.get_city("port_a")  # local grain prod > daily (producer)
    city_b = world.get_city("port_b")  # no grain prod, daily=10
    city_c = world.get_city("port_c")  # low wallet test

    # 設定城庫餘額：port_b = 30,000（> 20,000）；port_c = 20,000（未嚴格高於 20,000）
    base_prices = {
        "grain": Fraction(10, 1),
        "cloth": Fraction(30, 1),
        "iron": Fraction(20, 1),
    }
    ce_cfg = CityExpansionConfig(
        enabled=True,
        decision_interval_days=7,
        city_wallet_gate_enabled=True,
        city_wallet_safety_reserve=Fraction(20000, 1),
        housing_standard_beds=40,
        housing_zone_scores={"inner_core": 100, "city_outer": 60, "suburb": 40},
        housing_zone_vacant_ratios={
            "inner_core": Fraction(1, 1),
            "city_outer": Fraction(2, 1),
        },
        housing_occupancy_trigger_ratio=Fraction(85, 100),
        housing_min_actual_occupancy_ratio=Fraction(75, 100),
        housing_lookahead_days=7,
        housing_max_new_per_review=1,
        city_safety_reserve_days=Fraction(5, 1),
        player_safety_reserve_days=Fraction(0, 1),
        buy_order_price_multiplier=Fraction(115, 100),
        buy_order_market_premium_multiplier=Fraction(105, 100),
        housing_buy_order_priority_rank=0,
        workshop_buy_order_priority_rank=1,
        housing_build_days=10,
        workshop_build_days=14,
        construction_cash_cost_ratio_of_materials=Fraction(2, 1),
        housing_build_materials={"cloth": Fraction(1, 1)},
        workshop_build_materials_by_tier={
            1: {"cloth": Fraction(1, 1)},
            2: {"cloth": Fraction(1, 1)},
            3: {"cloth": Fraction(1, 1)},
        },
        workshop_capacity_band_step=Fraction(20, 100),
        workshop_expansion_cooldown_days=14,
        workshop_hot_expansion_cooldown_days=7,
        existing_workshop_min_occupancy_ratio=Fraction(80, 100),
        signal_window_days=14,
        high_price_ratio_of_base=Fraction(105, 100),
        hot_shortage_price_ratio_of_base=Fraction(115, 100),
        local_shortage_band_day_ratio=Fraction(50, 100),
        local_tight_stock_days=Fraction(15, 1),
        export_local_max_stock_days=Fraction(22, 1),
        startup_zero_to_one_warmup_days=0,
        intel_max_age_days=30,
        external_shortage_port_ratio=Fraction(25, 100),
        external_producer_glut_port_ratio=Fraction(50, 100),
        external_priority_bonus_weight=Fraction(15, 100),
        min_expansion_margin_ratio=Fraction(15, 100),
        upgrade_base_lookahead_days=30,
        upgrade_base_min_people=2,
        workshop_post_start_grace_days=56,
        workshop_severe_post_start_grace_days=14,
        workshop_mothball_cooldown_days=21,
        loss_window_days=14,
        loss_days_trigger=10,
        severe_loss_margin_threshold=Fraction(-30, 100),
        severe_loss_days_trigger=10,
        mothball_extreme_glut_stock_days=Fraction(90, 1),
        workshop_reopen_cooldown_days=21,
        workshop_t1_emergency_reopen_cooldown_days=7,
        reopen_min_input_buffer_days=Fraction(2, 1),
        reopen_local_max_stock_days=Fraction(15, 1),
        reopen_export_max_stock_days=Fraction(22, 1),
        ping_pong_window_days=60,
        enable_necessity_relief_buy_orders=True,
        necessity_relief_trigger_stock_days=Fraction(5, 1),
        necessity_relief_target_stock_days=Fraction(10, 1),
        necessity_relief_buy_order_premium_multiplier=Fraction(115, 100),
        necessity_relief_buy_order_market_premium_multiplier=Fraction(105, 100),
        necessity_relief_buy_order_priority_rank=0,
    )
    engine = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers={"grain": 1, "cloth": 2, "iron": 2},
        stagger_seed=42,
        poor_necessity_goods=frozenset({"grain"}),
    )

    # 先調整帳戶餘額（透過 MARS_POOL 合法資金流注入測試城庫餘額邊界）
    from silver_sim.ledger import (
        MARS_POOL_ACCOUNT,
        ExpenseNature,
        MoneyFlowCategory,
        TransferSpec,
    )

    world.ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.RESIDENT_PAYMENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=city_b.city_account,
            amount=Money.from_whole(30000, TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="test_b_wallet",
        ),
    )
    world.ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.RESIDENT_PAYMENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=city_c.city_account,
            amount=Money.from_whole(20000, TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="test_c_wallet_boundary",
        ),
    )

    # port_b grain 初始 100（=10 天），withdraw 60 降至 40（=4 天 < 5 天）
    city_b.city_warehouse.withdraw("grain", Quantity.from_whole(60, TEST_QTY_SCALE))
    city_a.city_warehouse.withdraw("grain", Quantity.from_whole(190, TEST_QTY_SCALE))  # prod 20 >= daily 10 -> 產地排除
    city_c.city_warehouse.withdraw("grain", Quantity.from_whole(10, TEST_QTY_SCALE))  # wallet == 20,000 <= 20,000 門檻
    # 停產 port_c 工坊以純測錢包門檻
    city_c.mothball_workshop("ws_c_g", day=1)

    engine.on_daily_post_step10(world, day_index=1)
    assert city_a.buy_order_book.is_empty()
    assert city_c.buy_order_book.is_empty()  # 剛好 20,000 不嚴格大於 20,000
    b_orders = city_b.buy_order_book.active_orders_for_good("grain", city_b.market)
    assert len(b_orders) == 1
    assert b_orders[0].purpose is BuyOrderPurpose.RELIEF
    assert b_orders[0].destination_warehouse_id == city_b.city_warehouse.warehouse_id
    assert b_orders[0].remaining_qty == Quantity.from_whole(60, TEST_QTY_SCALE)  # 10d(100) - 40 = 60

    # 1. 再跌至 20（=2 天）：補足上調至 80
    city_b.city_warehouse.withdraw("grain", Quantity.from_whole(20, TEST_QTY_SCALE))
    engine.on_daily_post_step10(world, day_index=2)
    b_orders = city_b.buy_order_book.active_orders_for_good("grain", city_b.market)
    assert b_orders[0].remaining_qty == Quantity.from_whole(80, TEST_QTY_SCALE)
    assert engine.telemetry_snapshot().relief_orders_topped_up_total == 1

    # 2. 回升至 60（=6 天，進入 5~10 天遲滯帶）：下調至 40（不超過目標 10 天）且不撤單
    city_b.city_warehouse.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(40, TEST_QTY_SCALE),
        Money.zero(TEST_MONEY_SCALE),
    )
    engine.on_daily_post_step10(world, day_index=3)
    b_orders = city_b.buy_order_book.active_orders_for_good("grain", city_b.market)
    assert len(b_orders) == 1
    assert b_orders[0].remaining_qty == Quantity.from_whole(40, TEST_QTY_SCALE)

    # 若先降為 25（<= 40 缺口）再在 6 天遲滯帶重檢：不上調、不撤單
    city_b.buy_order_book.update_order_remaining_qty(
        b_orders[0].order_id, Quantity.from_whole(25, TEST_QTY_SCALE)
    )
    engine.on_daily_post_step10(world, day_index=4)
    b_orders = city_b.buy_order_book.active_orders_for_good("grain", city_b.market)
    assert b_orders[0].remaining_qty == Quantity.from_whole(25, TEST_QTY_SCALE)

    # 3. 補滿至 100（=10 天）：自動撤單
    city_b.city_warehouse.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(40, TEST_QTY_SCALE),
        Money.zero(TEST_MONEY_SCALE),
    )
    engine.on_daily_post_step10(world, day_index=5)
    assert city_b.buy_order_book.is_empty()
    assert engine.telemetry_snapshot().relief_orders_canceled_total >= 1

    # 在 6 天庫存且無既有單時執行重檢：因未低於 5 天，不新掛單
    city_b.city_warehouse.withdraw("grain", Quantity.from_whole(40, TEST_QTY_SCALE))
    engine.on_daily_post_step10(world, day_index=6)
    assert city_b.buy_order_book.is_empty()

    # 4. 規劃 vs 實盤交易一致與不污染 daily_consumption 驗證：
    # 降至 stock=0（< 5d -> 掛 100 單位 RELIEF），用船載 130 單位來賣並驗證規劃與實盤逐 unit 一致
    city_b.city_warehouse.withdraw("grain", Quantity.from_whole(60, TEST_QTY_SCALE))
    engine.on_daily_post_step10(world, day_index=7)
    b_orders = city_b.buy_order_book.active_orders_for_good("grain", city_b.market)
    assert b_orders[0].remaining_qty == Quantity.from_whole(100, TEST_QTY_SCALE)

    # 船隊停靠 port_b 並取得乾淨貨艙（用空船直接從 city_a 倉庫無關調撥或給定現貨）
    fleet_b = world.fleet_registry.get_fleet("fleet_a2")  # Docked at port_b initially!
    assert fleet_b.current_port_id == "port_b"
    # 重設 ships 空間足夠 150 單位：用兩艘或改借大載重測試船
    big_type = ShipTypeSpec(
        ship_type_id="galleon_test",
        speed_cells_per_tick=Fraction(1, 1),
        cargo_capacity=Fraction(200, 1),
        crew_wage_per_day=Fraction(0, 1),
    )
    fleet_b2 = world.fleet_registry.create_fleet(
        "fleet_big_b",
        owner_account=trader_a,
        port_id="port_b",
        ships=(Ship("sb_big", big_type),),
        sea_chart=world.sea_chart,
    )
    fleet_b2.cargo_hold.deposit_with_total_cost(
        "grain",
        Quantity.from_whole(130, TEST_QTY_SCALE),
        Money.from_whole(1300, TEST_MONEY_SCALE),
    )

    intel_b = capture_live_city_intel(
        world, "port_b", current_tick=world.current_tick, include_buy_orders=True
    )
    daily_before = city_b.market.daily_consumption.consumption_of("grain")
    sell_q = Quantity.from_whole(130, TEST_QTY_SCALE)
    planned_trade, planned_tax, planned_net = intel_b.quote_sell_net("grain", sell_q)

    # 同時驗證 _merge_buy_orders_with_market_frac / _merge_buy_orders_with_market_float / max_sell_qty_for_intel / _max_sell_float 一致性
    segs_exact, ord_c_ex, mkt_c_ex = _merge_buy_orders_with_market_frac(
        price_model=city_b.market.price_model,  # type: ignore[arg-type]
        good_id="grain",
        base_stock=Fraction(0),
        daily=daily_before,
        is_specialty=False,
        orders=intel_b.buy_orders_of("grain"),
        max_total_q=Fraction(130),
    )
    segs_flt, ord_c_fl, mkt_c_fl = _merge_buy_orders_with_market_float(
        city_b.market.price_model.clamped_days_knots_float("grain", is_specialty=False),  # type: ignore[attr-defined]
        0.0,
        float(daily_before),
        intel_b.buy_orders_float_of("grain"),
        130.0,
    )
    assert ord_c_ex == Fraction(100)
    assert mkt_c_ex == Fraction(30)
    assert abs(ord_c_fl - 100.0) < 1e-6
    assert abs(mkt_c_fl - 30.0) < 1e-6

    # RELIEF 佔滿 0..100（10 天，spot 降至 Band 1 下緣 10.5）；設 limit_px=10.2 應截停於 Band 2 前段而非再吃滿 130
    limit_px = Fraction(102, 10)
    cap_ex = max_sell_qty_for_intel(
        intel=intel_b,
        good_id="grain",
        min_marginal_price=limit_px,
        max_qty=sell_q,
    )
    cap_fl = _max_sell_float(intel_b, "grain", float(limit_px), 130.0)
    assert 100 * TEST_QTY_SCALE < cap_ex.raw < sell_q.raw
    assert abs((cap_ex.raw / TEST_QTY_SCALE) - cap_fl) < 1e-3

    # 實盤賣出 130 單位：前 100 走 RELIEF（進 city_warehouse），後 30 從庫存 100 起跳滑價賣給開放市場
    report = world.sell_fleet_cargo_at_port(
        fleet_id="fleet_big_b",
        good_id="grain",
        quantity=sell_q,
    )
    assert report.total_sold_qty == sell_q
    assert report.total_net_cash_delta == planned_net
    assert city_b.city_warehouse.quantity_of("grain") == sell_q
    assert city_b.market.daily_consumption.consumption_of("grain") == daily_before
    assert world.ledger.verify_conservation().imbalance.raw == 0
    assert planned_trade.raw > 0 and planned_tax.raw >= 0
    assert len(segs_exact) > 0 and sum(
        (p0 + p1) * 0.5 * (q1 - q0) for q0, q1, p0, p1 in segs_flt
    ) > 0.0
