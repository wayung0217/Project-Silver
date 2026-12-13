"""測試船隊編組（最慢速、容量加總、拆併隊）、混裝佔艙、倉船互搬、市場買賣與全世界貨物守恆。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    CargoCapacityExceededError,
    FleetNotDockedError,
    FleetOwnershipError,
    FleetRegistry,
    FleetStatus,
    GlobalGoodsConservationError,
    PortStayNotMetError,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
    fleet_sell_to_market,
    snapshot_global_goods,
    transfer_fleet_to_warehouse,
    transfer_warehouse_to_fleet,
    verify_global_goods_conservation,
)
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
)

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000
TEST_TAX_RATE = Fraction(2, 100)
TEST_DEFAULT_SPACE = Fraction(1, 1)
TEST_MIN_VOYAGE_TICKS = 1


def _make_profile(base: int) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 5),
        price_ceiling=Fraction(base * 5, 2),
        elasticity=Fraction(1, 2),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _setup_two_port_env() -> tuple[
    SeaChart,
    Ledger,
    CityMarket,
    CityMarket,
    Warehouse,
    Warehouse,
    FleetRegistry,
    AccountId,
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
    city_a_acct = AccountId(AccountType.CITY, "port_a")
    city_b_acct = AccountId(AccountType.CITY, "port_b")
    gov_acct = AccountId(AccountType.GOV, "gov_world")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    trader_acct = AccountId(AccountType.TRADER, "trader_1")

    for acct in (city_a_acct, city_b_acct, gov_acct):
        ledger.register_account(acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player_acct, Money.from_whole(10000, TEST_MONEY_SCALE))
    ledger.register_account(trader_acct, Money.from_whole(10000, TEST_MONEY_SCALE))

    city_a_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    city_b_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "port_b", "port_b"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    player_b_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "port_b", "player_1"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )

    for good, qty_whole, base in (
        ("grain", 200, 10),
        ("timber", 100, 12),
        ("jewelry", 40, 80),
    ):
        city_a_wh.initialize_cold_start(
            good,
            Quantity.from_whole(qty_whole, TEST_QTY_SCALE),
            Money.from_whole(base, TEST_MONEY_SCALE),
        )
    city_b_wh.initialize_cold_start(
        "grain",
        Quantity.from_whole(20, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )

    model = FiveBandPriceModel(
        {
            "grain": _make_profile(10),
            "timber": _make_profile(12),
            "jewelry": _make_profile(80),
        }
    )
    cons_a = DailyConsumptionSnapshot.from_mapping(
        {
            "grain": Fraction(10, 1),
            "timber": Fraction(5, 1),
            "jewelry": Fraction(2, 1),
        }
    )
    cons_b = DailyConsumptionSnapshot.from_mapping(
        {
            "grain": Fraction(10, 1),
            "timber": Fraction(5, 1),
            "jewelry": Fraction(2, 1),
        }
    )
    market_a = CityMarket(
        city_id="port_a",
        city_account=city_a_acct,
        gov_account=gov_acct,
        city_warehouse=city_a_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=cons_a,
        specialty_goods=frozenset({"grain"}),
    )
    market_b = CityMarket(
        city_id="port_b",
        city_account=city_b_acct,
        gov_account=gov_acct,
        city_warehouse=city_b_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=cons_b,
    )
    registry = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    return (
        chart,
        ledger,
        market_a,
        market_b,
        city_a_wh,
        player_b_wh,
        registry,
        gov_acct,
        player_acct,
        trader_acct,
    )


def test_fleet_slowest_speed_mixed_capacity_and_per_good_space_guard() -> None:
    chart, ledger, market_a, _, city_a_wh, _, registry, _, player_acct, _ = (
        _setup_two_port_env()
    )
    fast_ship_type = ShipTypeSpec(
        ship_type_id="fast_brig",
        speed_cells_per_tick=Fraction(8, 1),
        cargo_capacity=Fraction(30, 1),
        crew_wage_per_day=Fraction(10, 1),
    )
    slow_ship_type = ShipTypeSpec(
        ship_type_id="slow_cog",
        speed_cells_per_tick=Fraction(3, 1),
        cargo_capacity=Fraction(70, 1),
        crew_wage_per_day=Fraction(15, 1),
    )

    fleet = registry.create_fleet(
        "fleet_p1",
        owner_account=player_acct,
        port_id="port_a",
        ships=(
            Ship("ship_1", fast_ship_type),
            Ship("ship_2", slow_ship_type),
        ),
        sea_chart=chart,
    )
    # 航速取最慢船 (3)、容量總和 (100)、日薪總和 (25)
    assert fleet.speed_cells_per_tick == Fraction(3, 1)
    assert fleet.total_cargo_capacity == Fraction(100, 1)
    assert fleet.crew_wage_per_day == Fraction(25, 1)

    # 測試各貨自訂佔艙係數：timber=2、jewelry=1/2、grain 走預設 1
    spaces = {"timber": Fraction(2, 1), "jewelry": Fraction(1, 2)}

    # 買 30 timber（佔 60）+ 20 jewelry（佔 10）-> 已佔 70，剩 30
    fleet_buy_from_market(
        fleet=fleet,
        market=market_a,
        round_index=1,
        current_tick=1,
        good_id="timber",
        quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
        per_good_spaces=spaces,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    fleet_buy_from_market(
        fleet=fleet,
        market=market_a,
        round_index=1,
        current_tick=1,
        good_id="jewelry",
        quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
        per_good_spaces=spaces,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert fleet.cargo_hold.used_cargo_space(
        per_good_spaces=spaces, default_space=TEST_DEFAULT_SPACE
    ) == Fraction(70, 1)
    assert fleet.remaining_cargo_space(
        per_good_spaces=spaces, default_space=TEST_DEFAULT_SPACE
    ) == Fraction(30, 1)

    # 再買 31 grain（超載 1 格）必須原子拒絕，市場、帳本與船艙完全不動
    before_entries = len(ledger.entries)
    before_grain_stock = city_a_wh.quantity_of("grain")
    with pytest.raises(CargoCapacityExceededError):
        fleet_buy_from_market(
            fleet=fleet,
            market=market_a,
            round_index=1,
            current_tick=1,
            good_id="grain",
            quantity=Quantity.from_whole(31, TEST_QTY_SCALE),
            per_good_spaces=spaces,
            default_good_cargo_space=TEST_DEFAULT_SPACE,
        )
    assert len(ledger.entries) == before_entries
    assert city_a_wh.quantity_of("grain") == before_grain_stock
    assert fleet.cargo_hold.quantity_of("grain") == Quantity.zero(TEST_QTY_SCALE)

    # 改買剛剛好 30 grain 成功滿載 100/100
    fleet_buy_from_market(
        fleet=fleet,
        market=market_a,
        round_index=1,
        current_tick=1,
        good_id="grain",
        quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
        per_good_spaces=spaces,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert fleet.remaining_cargo_space(
        per_good_spaces=spaces, default_space=TEST_DEFAULT_SPACE
    ) == Fraction(0, 1)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_warehouse_fleet_tax_free_transfer_and_cost_preservation() -> None:
    (
        chart,
        ledger,
        _,
        market_b,
        _,
        player_b_wh,
        registry,
        _,
        player_acct,
        trader_acct,
    ) = _setup_two_port_env()
    cog = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(100, 1),
        crew_wage_per_day=Fraction(10, 1),
    )
    p_fleet = registry.create_fleet(
        "p_fleet",
        owner_account=player_acct,
        port_id="port_b",
        ships=(Ship("s1", cog),),
        sea_chart=chart,
    )
    t_fleet = registry.create_fleet(
        "t_fleet",
        owner_account=trader_acct,
        port_id="port_b",
        ships=(Ship("s2", cog),),
        sea_chart=chart,
    )

    # 玩家先向乙城市場買 10 單位糧進船艙（含 2% 稅成本入艙）
    rcpt = fleet_buy_from_market(
        fleet=p_fleet,
        market=market_b,
        round_index=1,
        current_tick=1,
        good_id="grain",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    paid_with_tax = rcpt.quote.trade_amount + rcpt.quote.tax_amount
    assert p_fleet.cargo_hold.total_cost_of("grain") == paid_with_tax
    entries_after_buy = len(ledger.entries)

    # 將 4 單位從船艙卸進玩家乙城倉庫 -> 不經過市場、不產生帳本條目、不扣稅
    moved_1 = transfer_fleet_to_warehouse(
        fleet=p_fleet,
        warehouse=player_b_wh,
        good_id="grain",
        quantity=Quantity.from_whole(4, TEST_QTY_SCALE),
    )
    assert len(ledger.entries) == entries_after_buy
    assert p_fleet.cargo_hold.total_cost_of("grain") + moved_1 == paid_with_tax
    assert player_b_wh.total_cost_of("grain") == moved_1

    # 再把 2 單位搬回船艙，確認總成本合計依然精確等於 paid_with_tax
    moved_2 = transfer_warehouse_to_fleet(
        fleet=p_fleet,
        warehouse=player_b_wh,
        current_tick=2,
        good_id="grain",
        quantity=Quantity.from_whole(2, TEST_QTY_SCALE),
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert len(ledger.entries) == entries_after_buy
    assert (
        p_fleet.cargo_hold.total_cost_of("grain") + player_b_wh.total_cost_of("grain")
        == paid_with_tax
    )
    assert moved_2 > Money.zero(TEST_MONEY_SCALE)

    # 散商不可與玩家倉庫互搬、玩家不可與城市倉庫直接搬貨
    with pytest.raises(FleetOwnershipError):
        transfer_fleet_to_warehouse(
            fleet=t_fleet,
            warehouse=player_b_wh,
            good_id="grain",
            quantity=Quantity.from_whole(1, TEST_QTY_SCALE),
        )
    with pytest.raises(FleetOwnershipError):
        transfer_fleet_to_warehouse(
            fleet=p_fleet,
            warehouse=market_b._city_warehouse,  # noqa: SLF001
            good_id="grain",
            quantity=Quantity.from_whole(1, TEST_QTY_SCALE),
        )


def test_merge_split_stay_constraints_and_sailing_guards() -> None:
    (
        chart,
        ledger,
        market_a,
        market_b,
        _,
        _,
        registry,
        _,
        player_acct,
        trader_acct,
    ) = _setup_two_port_env()
    fast = ShipTypeSpec("fast", Fraction(8, 1), Fraction(40, 1), Fraction(10, 1))
    slow = ShipTypeSpec("slow", Fraction(4, 1), Fraction(60, 1), Fraction(12, 1))

    f1 = registry.create_fleet(
        "f_alpha",
        owner_account=player_acct,
        port_id="port_a",
        ships=(Ship("s1", fast),),
        sea_chart=chart,
        arrived_tick=0,
    )
    f2 = registry.create_fleet(
        "f_beta",
        owner_account=player_acct,
        port_id="port_a",
        ships=(Ship("s2", slow),),
        sea_chart=chart,
        arrived_tick=0,
    )
    f_trader = registry.create_fleet(
        "f_trader",
        owner_account=trader_acct,
        port_id="port_a",
        ships=(Ship("s3", fast),),
        sea_chart=chart,
        arrived_tick=2,
    )
    # 排隊順位：arrived_tick 較早者優先，同 tick 按船隊編號排序
    assert [fl.fleet_id for fl in registry.docked_fleets_at_port("port_a")] == [
        "f_alpha",
        "f_beta",
        "f_trader",
    ]

    # f1(tick=0買) 與 f2(tick=3買) 都買糧，f1 跳港過 1 次（hops=1）
    fleet_buy_from_market(
        fleet=f1,
        market=market_a,
        round_index=1,
        current_tick=0,
        good_id="grain",
        quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    f1.cargo_hold.increment_all_hops()
    fleet_buy_from_market(
        fleet=f2,
        market=market_a,
        round_index=1,
        current_tick=3,
        good_id="grain",
        quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    combined_cost = (
        f1.cargo_hold.total_cost_of("grain") + f2.cargo_hold.total_cost_of("grain")
    )

    # 同港合併 f2 -> f1：保留較舊貨齡（hops=1, first_loaded_tick=0）與總成本無損
    merged = registry.merge_fleets(target_fleet_id="f_alpha", source_fleet_id="f_beta")
    assert merged.speed_cells_per_tick == Fraction(4, 1)
    assert merged.total_cargo_capacity == Fraction(100, 1)
    assert merged.cargo_hold.quantity_of("grain") == Quantity.from_whole(50, TEST_QTY_SCALE)
    assert merged.cargo_hold.total_cost_of("grain") == combined_cost
    age = merged.cargo_hold.lot_age_of("grain")
    assert age is not None and age.hops_held == 1 and age.first_loaded_tick == 0
    assert "f_beta" not in registry.list_fleet_ids()

    # 嘗試把 50 糧全塞給 fast（容量 40）拆分必失敗且原船隊完全不動
    with pytest.raises(CargoCapacityExceededError):
        registry.split_fleet(
            source_fleet_id="f_alpha",
            new_fleet_id="f_split",
            moved_ship_ids=("s1",),
            cargo_transfers={"grain": Quantity.from_whole(45, TEST_QTY_SCALE)},
            default_good_cargo_space=TEST_DEFAULT_SPACE,
        )
    assert merged.cargo_hold.quantity_of("grain") == Quantity.from_whole(50, TEST_QTY_SCALE)

    # 正確拆出 s1（容量 40）並轉移 15 糧
    kept, spawned = registry.split_fleet(
        source_fleet_id="f_alpha",
        new_fleet_id="f_split",
        moved_ship_ids=("s1",),
        cargo_transfers={"grain": Quantity.from_whole(15, TEST_QTY_SCALE)},
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert kept.speed_cells_per_tick == Fraction(4, 1)
    assert spawned.speed_cells_per_tick == Fraction(8, 1)
    assert (
        kept.cargo_hold.total_cost_of("grain")
        + spawned.cargo_hold.total_cost_of("grain")
        == combined_cost
    )
    spawned_age = spawned.cargo_hold.lot_age_of("grain")
    assert spawned_age is not None and spawned_age.hops_held == 1

    # 停泊時間未滿不可出航（arrived_tick=2, current_tick=3, min_stay=2 -> 僅停 1 tick）
    with pytest.raises(PortStayNotMetError):
        registry.depart_fleet(
            fleet_id="f_trader",
            destination_port_id="port_b",
            sea_chart=chart,
            current_tick=3,
            port_min_stay_ticks=2,
            min_voyage_ticks=TEST_MIN_VOYAGE_TICKS,
        )

    # 滿停泊時間順利出航（24 格 / 8 格每 tick = 3 tick），航行中不可交易或拆併
    voy = registry.depart_fleet(
        fleet_id="f_trader",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=4,
        port_min_stay_ticks=2,
        min_voyage_ticks=TEST_MIN_VOYAGE_TICKS,
    )
    assert voy.eta_ticks == 3
    assert f_trader.status is FleetStatus.SAILING
    with pytest.raises(FleetNotDockedError):
        fleet_sell_to_market(
            fleet=f_trader,
            market=market_b,
            round_index=1,
            good_id="grain",
            quantity=Quantity.from_whole(1, TEST_QTY_SCALE),
        )
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_global_goods_conservation_tracks_warehouses_and_in_transit_fleets() -> None:
    (
        chart,
        _,
        market_a,
        market_b,
        city_a_wh,
        player_b_wh,
        registry,
        _,
        player_acct,
        _,
    ) = _setup_two_port_env()
    cog = ShipTypeSpec("cog", Fraction(4, 1), Fraction(100, 1), Fraction(10, 1))
    fleet = registry.create_fleet(
        "f_global",
        owner_account=player_acct,
        port_id="port_a",
        ships=(Ship("s1", cog),),
        sea_chart=chart,
    )
    all_wh = (city_a_wh, market_b._city_warehouse, player_b_wh)  # noqa: SLF001

    before = snapshot_global_goods(
        warehouses=all_wh, fleets=registry.list_fleets(), qty_scale=TEST_QTY_SCALE
    )

    # 買貨上船 -> 出航到半途（在途船艙） -> 抵港卸給玩家倉庫 -> 賣部分給乙城
    fleet_buy_from_market(
        fleet=fleet,
        market=market_a,
        round_index=1,
        current_tick=0,
        good_id="grain",
        quantity=Quantity.from_whole(50, TEST_QTY_SCALE),
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    registry.depart_fleet(
        fleet_id="f_global",
        destination_port_id="port_b",
        sea_chart=chart,
        current_tick=0,
        port_min_stay_ticks=0,
        min_voyage_ticks=TEST_MIN_VOYAGE_TICKS,
    )
    # 航行至第 3 tick（還在海上），總量必須守恆
    for t in range(1, 4):
        arrived_mid = fleet.advance_voyage_tick(
            current_tick=t, min_voyage_ticks=TEST_MIN_VOYAGE_TICKS
        )
        assert arrived_mid is False
    assert registry.docked_fleets_at_port("port_b") == ()
    mid_sea = snapshot_global_goods(
        warehouses=all_wh, fleets=registry.list_fleets(), qty_scale=TEST_QTY_SCALE
    )
    verify_global_goods_conservation(
        before_totals=before, after_totals=mid_sea, qty_scale=TEST_QTY_SCALE
    )

    # 繼續走到第 6 tick 進港（24 / 4 = 6），卸 20 進玩家倉庫、賣 15 給乙城市場
    arrived_end = False
    for t in range(4, 7):
        arrived_end = fleet.advance_voyage_tick(
            current_tick=t, min_voyage_ticks=TEST_MIN_VOYAGE_TICKS
        )
    assert arrived_end is True
    assert fleet.current_port_id == "port_b"
    assert registry.docked_fleets_at_port("port_b") == (fleet,)
    transfer_fleet_to_warehouse(
        fleet=fleet,
        warehouse=player_b_wh,
        good_id="grain",
        quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
    )
    fleet_sell_to_market(
        fleet=fleet,
        market=market_b,
        round_index=2,
        good_id="grain",
        quantity=Quantity.from_whole(15, TEST_QTY_SCALE),
    )
    after = snapshot_global_goods(
        warehouses=all_wh, fleets=registry.list_fleets(), qty_scale=TEST_QTY_SCALE
    )
    report = verify_global_goods_conservation(
        before_totals=before, after_totals=after, qty_scale=TEST_QTY_SCALE
    )
    assert all(rec.imbalance.raw == 0 for rec in report.records)

    # 人為少 1 最小單位必偵測違例
    tampered = dict(after)
    tampered["grain"] = Quantity(
        raw=tampered["grain"].raw - 1, scale=TEST_QTY_SCALE
    )
    with pytest.raises(GlobalGoodsConservationError):
        verify_global_goods_conservation(
            before_totals=before, after_totals=tampered, qty_scale=TEST_QTY_SCALE
        )


def test_fleet_cached_attributes_and_effective_speed_invalidation() -> None:
    """驗證 Fleet 聚合屬性快取與有效航速快取在耗損、修船、加船與拆併隊後即時更新，絕無陳舊快取。"""
    from silver_sim.fleet import DraftClass
    from silver_sim.hull_repair import HullRepairConfig

    chart, _, _, _, _, _, registry, _, player_acct, _ = _setup_two_port_env()
    fast_shallow = ShipTypeSpec(
        ship_type_id="fast_shallow",
        speed_cells_per_tick=Fraction(8, 1),
        cargo_capacity=Fraction(40, 1),
        crew_wage_per_day=Fraction(20, 1),
        min_crew=5,
        standard_crew=10,
        max_crew=10,
        sailor_wage_per_day=Fraction(2, 1),
        draft_class=DraftClass.SHALLOW,
    )
    slow_deep = ShipTypeSpec(
        ship_type_id="slow_deep",
        speed_cells_per_tick=Fraction(4, 1),
        cargo_capacity=Fraction(60, 1),
        crew_wage_per_day=Fraction(45, 1),
        min_crew=8,
        standard_crew=15,
        max_crew=15,
        sailor_wage_per_day=Fraction(3, 1),
        draft_class=DraftClass.DEEP,
    )
    hull_cfg = HullRepairConfig(
        enabled=True,
        yellow_zone_upper_ratio=Fraction(3, 5),
        yellow_min_speed_ratio=Fraction(1, 2),
        red_zone_mandatory_ratio=Fraction(1, 5),
    )

    fl = registry.create_fleet(
        "f_cached",
        owner_account=player_acct,
        port_id="port_a",
        ships=(Ship("s1", fast_shallow, crew_count=10, hull_scale=100, current_hull_raw=10000),),
        sea_chart=chart,
    )
    assert registry.list_fleet_ids() == ("f_cached",)
    assert registry.list_fleets() == (fl,)
    assert fl.speed_cells_per_tick == Fraction(8, 1)
    assert fl.total_cargo_capacity == Fraction(40, 1)
    assert fl.total_crew == 10
    assert fl.crew_wage_per_day == Fraction(20, 1)
    assert bool(fl.has_deep_draft_ship) is False
    assert fl.deep_draft_cargo_capacity == Fraction(0, 1)
    # 連續查詢兩次覆蓋快取命中與等價 HullRepairConfig 比較路徑
    assert fl.effective_speed_cells_per_tick(hull_cfg) == Fraction(8, 1)
    assert fl.effective_speed_cells_per_tick(
        HullRepairConfig(
            enabled=True,
            yellow_zone_upper_ratio=Fraction(3, 5),
            yellow_min_speed_ratio=Fraction(1, 2),
            red_zone_mandatory_ratio=Fraction(1, 5),
        )
    ) == Fraction(8, 1)

    # 1) 船體損耗至黃燈中點（40% 耐久 -> [20%, 60%] 線性折減係數 0.75，8 * 0.75 = 6）
    fl.update_ships_hull({"s1": 4000})
    assert fl.effective_speed_cells_per_tick(hull_cfg) == Fraction(6, 1)

    # 2) 進塢維修恢復至 100% -> 航速快取必須即時恢復滿速 8
    fl.start_repair(complete_tick=5, updated_hull_raw_by_ship_id={"s1": 10000})
    assert fl.effective_speed_cells_per_tick(hull_cfg) == Fraction(8, 1)

    # 3) 加掛慢速深吃水船隻 -> 所有聚合作業屬性與有效航速立即更新
    registry.add_ship_to_fleet(
        "f_cached",
        Ship("s2", slow_deep, crew_count=15, hull_scale=100, current_hull_raw=10000),
    )
    assert fl.speed_cells_per_tick == Fraction(4, 1)
    assert fl.effective_speed_cells_per_tick(hull_cfg) == Fraction(4, 1)
    assert fl.total_cargo_capacity == Fraction(100, 1)
    assert fl.total_crew == 25
    assert fl.crew_wage_per_day == Fraction(65, 1)
    assert bool(fl.has_deep_draft_ship) is True
    assert fl.deep_draft_cargo_capacity == Fraction(60, 1)

    # 4) 拆隊與併隊後，FleetRegistry 清單快取與兩隊個別屬性即時刷新
    src, new_fl = registry.split_fleet(
        source_fleet_id="f_cached",
        new_fleet_id="f_split",
        moved_ship_ids=("s2",),
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert registry.list_fleet_ids() == ("f_cached", "f_split")
    assert registry.list_fleets() == (src, new_fl)
    assert src.speed_cells_per_tick == Fraction(8, 1)
    assert bool(src.has_deep_draft_ship) is False
    assert new_fl.speed_cells_per_tick == Fraction(4, 1)
    assert bool(new_fl.has_deep_draft_ship) is True

    registry.merge_fleets(target_fleet_id="f_cached", source_fleet_id="f_split")
    assert registry.list_fleet_ids() == ("f_cached",)
    assert registry.list_fleets() == (fl,)
    assert fl.speed_cells_per_tick == Fraction(4, 1)
    assert bool(fl.has_deep_draft_ship) is True
    assert fl.total_cargo_capacity == Fraction(100, 1)
