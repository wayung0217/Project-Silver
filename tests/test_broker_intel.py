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
    load_world_data,
    owner_book_key,
)
from silver_sim.trader_ai import _build_projected_intel_maps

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
    assert rep["trader_allow_negative_buy"] is False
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
    assert bih["known_external_pairs"] == 18 * 17
    assert bih["unknown_external_pairs"] == 0

    summary, summary_md = summarize_long_horizon_reports([rep])
    assert summary["l4a_summary"]["broker_intel_health"]["enabled"] is True
    assert "八、L4A 牙行延遲情報" in summary_md


def test_l4a_chalkboard_disabled_by_default_zero_effect() -> None:
    """驗收：本港出港報關粉筆註記預設關閉，出港帶貨不留粉筆紀錄且完全不影響行情估值。"""
    world, broker, trader_a, trader_b, _ = _make_three_port_world(
        broker_cfg=BrokerIntelConfig()
    )
    assert broker._config.enable_local_departure_chalkboard is False
    world.advance_tick()
    assert world.current_tick == 1

    world.player_buy_for_fleet(
        fleet_id="fleet_a1",
        good_id="grain",
        quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
    )
    world.depart_fleet_with_hooks(
        fleet_id="fleet_a1",
        destination_port_id="port_c",
        current_tick=world.current_tick,
    )
    assert broker.local_departure_chalkboard_snapshot("port_a") == ()

    snap_b = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=world.current_tick,
    )
    # 關閉粉筆註記時，即使剛有船載米自 port_a 出發前往 port_c，估值亦絕不疊加在途粉筆存量
    raw_port_snap = broker.port_ledger_snapshot("port_a")["port_c"]
    assert snap_b.observed_tick == raw_port_snap.observed_tick
    # port_c 預設初始米為 20（小幅日均值回歸），不應暴增 20 * 0.75 = 15
    assert snap_b.stocks_by_good["grain"].raw < Quantity.from_whole(25, TEST_QTY_SCALE).raw
    assert owner_book_key(trader_a) != owner_book_key(trader_b)


def test_l4a_chalkboard_enabled_projection_isolation_b1_prune_and_expiry() -> None:
    """驗收：啟用粉筆註記後，僅作用於同港他商、不跨港不洩漏給 B-1、郵袋更新即清除、逾時即失效。"""
    import dataclasses

    cfg_on = BrokerIntelConfig(
        enable_local_departure_chalkboard=True,
        local_departure_projection_weight=Fraction(3, 4),
        local_departure_horizon_days=7,
    )
    world, broker, trader_a, trader_b, _ = _make_three_port_world(broker_cfg=cfg_on)
    # baseline (port_c) 無粉筆時之 tick=1 回歸存量
    world_off, broker_off, _, trader_b_off, _ = _make_three_port_world(
        broker_cfg=dataclasses.replace(cfg_on, enable_local_departure_chalkboard=False)
    )
    world.advance_tick()
    world_off.advance_tick()

    base_b_no_chalk = broker_off.get_trader_city_intel(
        world_off,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b_off),
        current_tick=1,
    )
    # trader_a 在 port_a 買 40 米後出航往 port_c（tick=1 > snap_tick=0）
    world.player_buy_for_fleet(
        fleet_id="fleet_a1",
        good_id="grain",
        quantity=Quantity.from_whole(40, TEST_QTY_SCALE),
    )
    world.depart_fleet_with_hooks(
        fleet_id="fleet_a1",
        destination_port_id="port_c",
        current_tick=1,
    )
    chalk = broker.local_departure_chalkboard_snapshot("port_a", "port_c")
    assert len(chalk) == 1
    assert chalk[0][0] == 1
    assert chalk[0][1] == owner_book_key(trader_a)
    assert chalk[0][2] == "port_c"
    assert chalk[0][3] == (("grain", Quantity.from_whole(40, TEST_QTY_SCALE).raw),)

    # 1) 同港他商 trader_b 看到 +0.75 * 40 = +30 單位投射
    b_on_a = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=1,
    )
    expected_delta_raw = Quantity.from_whole(30, TEST_QTY_SCALE).raw
    assert b_on_a.stocks_by_good["grain"].raw == base_b_no_chalk.stocks_by_good["grain"].raw + expected_delta_raw

    # 2) 同商主 trader_a 停在同港時，排除自家出港粉筆註記，只看 base
    a_on_a = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_a),
        current_tick=1,
    )
    assert a_on_a.stocks_by_good["grain"].raw == base_b_no_chalk.stocks_by_good["grain"].raw

    # 3) 他港 (port_b) 無跨港粉筆洩漏
    b_on_other_port = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_b",
        owner_account=owner_book_key(trader_b),
        current_tick=1,
    )
    assert b_on_other_port.stocks_by_good["grain"].raw == base_b_no_chalk.stocks_by_good["grain"].raw

    # 4) B-1 大商賈 get_city_intel 絕不混入粉筆註記
    b1_view = broker.get_city_intel(world, "port_c", observer_port_id="port_a", current_tick=1)
    assert b1_view.stocks_by_good["grain"].raw == broker.port_ledger_snapshot("port_a")["port_c"].stocks_by_good["grain"].raw

    # 5) 超過 valid horizon (7 天 = 168 刻) 後自動失效
    horizon_ticks = 7 * TEST_TICKS_PER_DAY
    b_expired = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=1 + horizon_ticks + 1,
    )
    world_off_later, broker_off_later, _, t_off2, _ = _make_three_port_world(
        broker_cfg=dataclasses.replace(cfg_on, enable_local_departure_chalkboard=False)
    )
    b_off_expired = broker_off_later.get_trader_city_intel(
        world_off_later,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(t_off2),
        current_tick=1 + horizon_ticks + 1,
    )
    assert b_expired.stocks_by_good["grain"].raw == b_off_expired.stocks_by_good["grain"].raw

    # 6) fleet_a1 抵達 port_c (10 刻航程) 再回航 port_a 帶來 observed_tick > 1 郵袋時，port_a 粉筆自動清除
    for _ in range(10):
        world.advance_tick()
    world.depart_fleet_with_hooks(
        fleet_id="fleet_a1",
        destination_port_id="port_a",
        current_tick=world.current_tick,
    )
    for _ in range(10):
        world.advance_tick()
    assert broker.local_departure_chalkboard_snapshot("port_a", "port_c") == ()


def test_l4a_get_guild_advisor_intels_home_vs_free_sea_zero_leak() -> None:
    """驗收：有母港商讀『業主簿∪母港∪停港』；無母港全船在海僅讀『自家業主簿』，嚴禁偷看任何港牙行。"""
    world, broker, trader_a, trader_b, _ = _make_three_port_world()
    # fleet_a2 (trader_a) 從 port_b 出航前往 port_c（5 刻到港），拿到 tick=5 的 port_c 新快照後回 port_a 交郵袋
    world.depart_fleet_with_hooks(fleet_id="fleet_a2", destination_port_id="port_c", current_tick=0)
    for _ in range(5):
        world.advance_tick()
    world.depart_fleet_with_hooks(fleet_id="fleet_a2", destination_port_id="port_a", current_tick=5)
    for _ in range(10):
        world.advance_tick()
    # 此時 port_a 牙行已透過 fleet_a2 郵袋獲得 observed_tick == 5 的 port_c 快照
    assert broker.port_ledger_snapshot("port_a")["port_c"].observed_tick == 5
    # 而 trader_b 從未去過 port_c（owner_ledger 仍停在 tick == 0）
    assert broker.owner_ledger_snapshot(trader_b)["port_c"].observed_tick == 0

    # 1) 有母港商（在 port_a 設有辦事處 / 停港）可合法取得即時 port_a＋port_a 牙行已知的 tick=5 port_c 情報
    home_view = broker.get_guild_advisor_intels(
        world,
        owner_account=owner_book_key(trader_b),
        legal_observer_port_ids=("port_a",),
        current_tick=world.current_tick,
    )
    assert home_view["port_a"].observed_tick == world.current_tick
    assert home_view["port_c"].observed_tick == 5

    # 2) 無母港自由商全船在海（legal_observer_port_ids=()），嚴格只讀自家業主簿：
    #    絕不可讀取 port_a 當下即時快照，也絕不可偷看 port_a 牙行裡的 tick=5 port_c 快照！
    free_sea_view = broker.get_guild_advisor_intels(
        world,
        owner_account=owner_book_key(trader_b),
        legal_observer_port_ids=(),
        current_tick=world.current_tick,
    )
    assert free_sea_view["port_a"].observed_tick == 0
    assert free_sea_view["port_c"].observed_tick == 0


def test_pure_integer_mean_reversion_bit_exact_vs_fraction_formula() -> None:
    """驗證 Wave 2 純整數均值回歸＋飽和跨刻快取，與原 Fraction 參考公式於各天數邊界 100% 逐位元一致。"""
    cfg = BrokerIntelConfig(
        stale_specialty_target_days=Fraction(27, 4),
        stale_non_specialty_target_days=Fraction(13, 3),
        reversion_horizon_days=7,
    )
    world, broker, _, _, _ = _make_three_port_world(broker_cfg=cfg)
    raw_snap = broker.port_ledger_snapshot("port_a")["port_c"]
    obs_tick = raw_snap.observed_tick
    tpd = world.config.ticks_per_day
    horizon = Fraction(cfg.reversion_horizon_days, 1)
    horizon_ticks = cfg.reversion_horizon_days * tpd
    qty_scale_frac = Fraction(raw_snap.qty_scale, 1)

    def _reference_reverted_raw(gid: str, current_tick: int) -> int:
        orig_qty = raw_snap.stock_of(gid)
        age_ticks = max(0, current_tick - obs_tick)
        if age_ticks <= 0:
            return orig_qty.raw
        cons_ref = raw_snap.consumption_of(gid)
        if cons_ref <= 0:
            return orig_qty.raw
        age_days = Fraction(age_ticks, tpd)
        weight = Fraction(1, 1) if age_days >= horizon else (age_days / horizon)
        one_minus_w = Fraction(1, 1) - weight
        obs_days = orig_qty.to_fraction() / cons_ref
        target_days = (
            cfg.stale_specialty_target_days
            if raw_snap.local_production_of(gid) > 0
            else cfg.stale_non_specialty_target_days
        )
        reverted_days = obs_days * one_minus_w + target_days * weight
        reverted_raw_frac = reverted_days * cons_ref * qty_scale_frac
        return max(0, reverted_raw_frac.numerator // reverted_raw_frac.denominator)

    test_ticks = (
        obs_tick,
        obs_tick + 1,
        obs_tick + 7,
        obs_tick + 13,
        obs_tick + tpd,
        obs_tick + 83,
        obs_tick + horizon_ticks - 1,
        obs_tick + horizon_ticks,
        obs_tick + horizon_ticks + 1,
        obs_tick + horizon_ticks + 47,
    )
    for t in test_ticks:
        reverted = broker._revert_snapshot_for_trader(  # noqa: SLF001
            world, raw_snap, current_tick=t
        )
        for gid in ("grain", "cloth", "iron"):
            assert reverted.stock_of(gid).raw == _reference_reverted_raw(gid, t)


def test_broker_intel_refreshes_immediately_on_l4c_price_escalation_and_market_change() -> None:
    """驗證急單建單、L4C 階梯追價與目的港庫存／市價變動後，牙行廣播快取立即反映最新急單單價。"""
    from silver_sim.buy_orders import PortBuyOrder

    cfg = BrokerIntelConfig(global_broadcast_buy_orders=True)
    world, broker, _, trader_b, player_1 = _make_three_port_world(broker_cfg=cfg)
    city_c = world.get_city("port_c")
    # 清空 port_c 鐵礦庫存，讓缺料急單可取得完整 max_unit_price（無現貨套利夾制）
    city_c.market.city_warehouse.withdraw("iron", Quantity.from_whole(50, TEST_QTY_SCALE))

    # 1) 同 tick 先建立初始快取（無急單）
    initial_intel = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=1,
    )
    assert initial_intel.buy_orders_of("iron") == ()
    assert initial_intel.buy_orders_of("grain") == ()

    # 2) 新增兩張急單（iron 固定上限價、grain 掛市價 1.2x 倍率）-> 同 tick 必須立刻刷新
    iron_order = PortBuyOrder(
        order_id="bo_l4c_iron",
        city_id="port_c",
        owner_account=player_1,
        purpose=BuyOrderPurpose.SHIPBUILDING,
        target_id="ship_1",
        good_id="iron",
        remaining_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
        max_unit_price=Fraction(25, 1),
        priority_rank=1,
        created_day=0,
    )
    grain_order = PortBuyOrder(
        order_id="bo_mkt_grain",
        city_id="port_c",
        owner_account=player_1,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="house_c",
        good_id="grain",
        remaining_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
        max_unit_price=Fraction(100, 1),
        priority_rank=2,
        created_day=0,
        market_premium_multiplier=Fraction(6, 5),
    )
    city_c.buy_order_book.add_order(iron_order)
    city_c.buy_order_book.add_order(grain_order)

    intel_after_add = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=1,
    )
    assert intel_after_add.buy_orders_of("iron")[0].effective_unit_price == Fraction(25, 1)
    grain_eff_before = intel_after_add.buy_orders_of("grain")[0].effective_unit_price

    # 3) 觸發 L4C 階梯追價 update_order_max_unit_price -> 不可命中陳舊 25 元快取
    city_c.buy_order_book.update_order_max_unit_price("bo_l4c_iron", Fraction(33, 1))
    intel_after_escalate = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=1,
    )
    assert intel_after_escalate.buy_orders_of("iron")[0].effective_unit_price == Fraction(33, 1)

    # 4) 市場庫存驟降推升現貨價格 -> 掛勾市價／上限之 grain 急單有效單價於同 tick 即時同步上升
    city_c.market.city_warehouse.withdraw("grain", Quantity.from_whole(15, TEST_QTY_SCALE))
    intel_after_mkt = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=1,
    )
    assert intel_after_mkt.buy_orders_of("grain")[0].effective_unit_price > grain_eff_before

    # 5) 城市倉庫補入現貨後（warehouse stock 變動），iron 有效急單價受市價夾制並即時失效更新
    city_c.market.city_warehouse.deposit(
        "iron", Quantity.from_whole(50, TEST_QTY_SCALE), Fraction(4, 1)
    )
    intel_after_restock = broker.get_trader_city_intel(
        world,
        "port_c",
        observer_port_id="port_a",
        owner_account=owner_book_key(trader_b),
        current_tick=1,
    )
    assert intel_after_restock.buy_orders_of("iron")[0].effective_unit_price == Fraction(4, 1)

