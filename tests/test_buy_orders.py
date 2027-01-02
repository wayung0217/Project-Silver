"""測試泛用港口臨時收購單（PortBuyOrder）、防同城套利護欄、集中優先填滿、稅收拆帳與倉庫去向。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
)
from silver_sim.buy_orders import (
    BuyOrderPurpose,
    PortBuyOrder,
    PortBuyOrderBook,
    effective_buy_order_unit_price,
)
from silver_sim.construction import (
    ConstructionRulesConfig,
    ConstructionStatus,
    HousingZoneQuota,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetNotDockedAtPortError,
    FleetNotDockedError,
    FleetRegistry,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
)
from silver_sim.ledger import (
    AccountId,
    AccountType,
    InsufficientFundsError,
    Ledger,
    MoneyFlowCategory,
)
from silver_sim.market import CityMarket
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType, VoyageState
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
)
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000


def _test_profile(base: int = 10) -> GoodPriceProfile:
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
        band1_swing_ratio=Fraction(45, 100),
    )


def _setup_port(
    *,
    trade_tax_rate: Fraction = Fraction(2, 100),
    city_trade_tax_share: Fraction = Fraction(0),
    initial_timber_whole: int = 20,
    daily_timber_rate: Fraction = Fraction(1, 1),
    player_money_whole: int = 1000,
    trader_money_whole: int = 1000,
) -> tuple[
    CityMarket,
    PortBuyOrderBook,
    Ledger,
    dict[WarehouseId, Warehouse],
    AccountId,
    AccountId,
    AccountId,
    AccountId,
    Fleet,
    Fleet,
]:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "city_a")
    gov_acct = AccountId(AccountType.GOV, "gov_world")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    trader_acct = AccountId(AccountType.TRADER, "trader_1")

    ledger.register_account(city_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(
        player_acct, Money.from_whole(player_money_whole, TEST_MONEY_SCALE)
    )
    ledger.register_account(
        trader_acct, Money.from_whole(trader_money_whole, TEST_MONEY_SCALE)
    )

    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1")
    city_wh = Warehouse(
        city_wid, qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
    )
    if initial_timber_whole > 0:
        city_wh.initialize_cold_start(
            "timber",
            Quantity.from_whole(initial_timber_whole, TEST_QTY_SCALE),
            Money.from_whole(10, TEST_MONEY_SCALE),
        )
    player_wh = Warehouse(
        player_wid, qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
    )
    warehouses = {city_wid: city_wh, player_wid: player_wh}

    model = FiveBandPriceModel(
        {"timber": _test_profile(10), "bricks": _test_profile(14)}
    )
    consumption = DailyConsumptionSnapshot.from_mapping({"timber": daily_timber_rate})
    market = CityMarket(
        city_id="city_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=trade_tax_rate,
        daily_consumption=consumption,
        city_trade_tax_share=city_trade_tax_share,
    )
    book = PortBuyOrderBook(city_id="city_a", qty_scale=TEST_QTY_SCALE)

    ship_type = ShipTypeSpec(
        ship_type_id="junk",
        speed_cells_per_tick=Fraction(5, 1),
        cargo_capacity=Fraction(200, 1),
        crew_wage_per_day=Fraction(0, 1),
    )
    trader_fleet = Fleet(
        fleet_id="fleet_trader",
        owner_account=trader_acct,
        ships=(Ship("ship_t1", ship_type),),
        port_id="city_a",
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    player_fleet = Fleet(
        fleet_id="fleet_player",
        owner_account=player_acct,
        ships=(Ship("ship_p1", ship_type),),
        port_id="city_a",
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    return (
        market,
        book,
        ledger,
        warehouses,
        city_acct,
        gov_acct,
        player_acct,
        trader_acct,
        trader_fleet,
        player_fleet,
    )


def test_generic_purposes_and_destination_warehouse_validation() -> None:
    (
        _,
        book,
        _,
        warehouses,
        city_acct,
        _,
        player_acct,
        _,
        _,
        _,
    ) = _setup_port()
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1")

    # CONSTRUCTION 與 SHIPBUILDING 必須 destination_warehouse_id=None（直入工地／造船單並立即消耗）
    for direct_consume_purpose in (
        BuyOrderPurpose.CONSTRUCTION,
        BuyOrderPurpose.SHIPBUILDING,
    ):
        with pytest.raises(ValueError):
            PortBuyOrder(
                order_id=f"bad_{direct_consume_purpose.value}",
                city_id="city_a",
                owner_account=city_acct,
                purpose=direct_consume_purpose,
                target_id="proj_1",
                good_id="timber",
                remaining_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
                max_unit_price=Fraction(12, 1),
                priority_rank=0,
                created_day=1,
                destination_warehouse_id=city_wid,
            )

    # 非直消類別（DEFENSE / RELIEF / PLAYER_ORDER）必須有同城倉庫
    for non_const in (
        BuyOrderPurpose.DEFENSE,
        BuyOrderPurpose.RELIEF,
        BuyOrderPurpose.PLAYER_ORDER,
    ):
        with pytest.raises(ValueError):
            PortBuyOrder(
                order_id=f"bad_{non_const.value}",
                city_id="city_a",
                owner_account=city_acct,
                purpose=non_const,
                target_id=f"target_{non_const.value}",
                good_id="timber",
                remaining_qty=Quantity.from_whole(5, TEST_QTY_SCALE),
                max_unit_price=Fraction(12, 1),
                priority_rank=1,
                created_day=1,
                destination_warehouse_id=None,
            )

    # 跨城倉庫應被拒絕
    wrong_city_wh = WarehouseId(WarehouseOwnerType.PLAYER, "city_b", "player_1")
    with pytest.raises(ValueError):
        PortBuyOrder(
            order_id="bad_wh_city",
            city_id="city_a",
            owner_account=player_acct,
            purpose=BuyOrderPurpose.PLAYER_ORDER,
            target_id="po_1",
            good_id="timber",
            remaining_qty=Quantity.from_whole(5, TEST_QTY_SCALE),
            max_unit_price=Fraction(12, 1),
            priority_rank=1,
            created_day=1,
            destination_warehouse_id=wrong_city_wh,
        )

    # 合法掛入各類非施工收購單
    defense_order = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.DEFENSE,
        target_id="city_defense_wall",
        good_id="timber",
        quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
        max_unit_price=Fraction(12, 1),
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=city_wid,
    )
    player_order = book.create_order(
        owner_account=player_acct,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="player_import_1",
        good_id="bricks",
        quantity=Quantity.from_whole(8, TEST_QTY_SCALE),
        max_unit_price=Fraction(16, 1),
        priority_rank=2,
        created_day=1,
        destination_warehouse_id=player_wid,
    )
    assert len(book.list_active_orders()) == 2
    assert defense_order.destination_warehouse_id == city_wid
    assert player_order.destination_warehouse_id == player_wid
    assert city_wid in warehouses and player_wid in warehouses


def test_anti_same_port_arbitrage_never_profits() -> None:
    cases = (
        (Fraction(2, 100), 15, 10, Fraction(1, 1)),  # 一般 2% 稅港部分買入再賣單
        (Fraction(0, 1), 15, 10, Fraction(1, 1)),    # 0% 免稅自由港部分買入再賣單
        (Fraction(0, 1), 2, 1, Fraction(1, 1)),      # 0 級陡坡區部分買入再賣單
        (Fraction(0, 1), 5, 5, Fraction(1, 1)),      # 0% 免稅港同日掃空城市庫存至 0 再交單
        (Fraction(0, 1), 5, 5, Fraction(0, 1)),      # 0 消耗貨（地板價）掃空至 0 再交單
    )
    for trade_tax_rate, initial_stock, buy_qty, daily_rate in cases:
        (
            market,
            book,
            ledger,
            _,
            city_acct,
            _,
            _,
            trader_acct,
            trader_fleet,
            _,
        ) = _setup_port(
            trade_tax_rate=trade_tax_rate,
            initial_timber_whole=initial_stock,
            daily_timber_rate=daily_rate,
        )

        order = book.create_order(
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="house_1",
            good_id="timber",
            quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
            max_unit_price=Fraction(30, 1),  # 遠高於市價與基準價
            priority_rank=0,
            created_day=1,
        )

        bal_before = ledger.balance_of(trader_acct)
        qty = Quantity.from_whole(buy_qty, TEST_QTY_SCALE)

        # 先從本港市場買貨
        fleet_buy_from_market(
            fleet=trader_fleet,
            market=market,
            round_index=1,
            current_tick=1,
            good_id="timber",
            quantity=qty,
            default_good_cargo_space=Fraction(1, 1),
        )

        delivered: list[tuple[str, str, int]] = []
        rcpt = book.execute_fleet_delivery_to_order(
            order_id=order.order_id,
            fleet=trader_fleet,
            market=market,
            round_index=1,
            quantity=qty,
            on_construction_delivery=lambda pid, gid, q: delivered.append(
                (pid, gid, q.raw)
            ),
        )
        bal_after = ledger.balance_of(trader_acct)

        # 無論是否免稅、是否在 0 級陡坡、或當日將市場掃空至 0，同日轉賣淨利絕不大於 0
        assert bal_after <= bal_before
        assert delivered == [("house_1", "timber", qty.raw)]
        assert rcpt.quote.gross_amount.raw >= 0
        assert (
            ledger.verify_conservation(round_index=1, full_replay=True).imbalance
            == Money.zero(TEST_MONEY_SCALE)
        )


def test_effective_price_resets_next_day_so_external_ship_gets_premium_when_empty() -> None:
    (
        market,
        book,
        ledger,
        _,
        city_acct,
        _,
        _,
        _,
        trader_fleet,
        _,
    ) = _setup_port(initial_timber_whole=2, daily_timber_rate=Fraction(1, 1))

    order = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="house_1",
        good_id="timber",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        max_unit_price=Fraction(115, 10),  # 11.5
        priority_rank=0,
        created_day=1,
    )

    # 當日若本城還有貨，即使高於 11.5，只要先前被更低價買走，當日仍受 min_buy_price_today 夾制
    # 改直接模擬城市倉庫清 0、且前一日被掃空，隔日結算後新一天開盤
    market.city_warehouse.withdraw("timber", Quantity.from_whole(2, TEST_QTY_SCALE))
    assert market.max_buyable_quantity("timber").raw == 0
    assert effective_buy_order_unit_price(order, market) == Fraction(115, 10)

    # 若當日曾以低價買貨（在隔日切換前測重置）
    market.city_warehouse.deposit("timber", Quantity.from_whole(20, TEST_QTY_SCALE), Fraction(10, 1))
    fleet_buy_from_market(
        fleet=trader_fleet,
        market=market,
        round_index=1,
        current_tick=1,
        good_id="timber",
        quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
        default_good_cargo_space=Fraction(1, 1),
    )
    # 即使市場歸零，當日仍鎖住當日最低買價（<= 10.0）
    assert market.max_buyable_quantity("timber").raw == 0
    assert effective_buy_order_unit_price(order, market) < Fraction(115, 10)

    # 隔日結算後重置 min_buy_price_today，此時市場無貨，外來船實拿完整掛牌 11.5
    market.update_daily_consumption(market.daily_consumption)
    assert market.min_buy_price_today("timber") is None
    assert effective_buy_order_unit_price(order, market) == Fraction(115, 10)

    rcpt = book.execute_fleet_delivery_to_order(
        order_id=order.order_id,
        fleet=trader_fleet,
        market=market,
        round_index=2,
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        on_construction_delivery=lambda *_: None,
    )
    assert rcpt.order_closed is True
    assert rcpt.quote.effective_unit_price == Fraction(115, 10)
    assert rcpt.quote.gross_amount == Money.from_whole(115, TEST_MONEY_SCALE)
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(TEST_MONEY_SCALE)


def test_concentrated_deterministic_fill_priority_and_auto_close() -> None:
    (
        market,
        book,
        _,
        _,
        city_acct,
        _,
        _,
        _,
        trader_fleet,
        _,
    ) = _setup_port(initial_timber_whole=0)

    # 裝載外來貨上散商船隊（共 12 單位）
    trader_fleet.cargo_hold.deposit_with_total_cost(
        "timber",
        Quantity.from_whole(12, TEST_QTY_SCALE),
        Money.from_whole(100, TEST_MONEY_SCALE),
    )

    # 刻意打亂建立順序驗證排序：(1) 較高有效單價優先 (2) priority_rank 住宅 0 < 工坊 1 (3) created_day (4) order_id
    o_ws_early = book.create_order(
        order_id="o_01_ws",
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_1",
        good_id="timber",
        quantity=Quantity.from_whole(6, TEST_QTY_SCALE),
        max_unit_price=Fraction(12, 1),
        priority_rank=1,
        created_day=1,
    )
    o_house_late = book.create_order(
        order_id="o_02_house_d2",
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="house_2",
        good_id="timber",
        quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
        max_unit_price=Fraction(12, 1),
        priority_rank=0,
        created_day=2,
    )
    o_house_early = book.create_order(
        order_id="o_03_house_d1",
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="house_1",
        good_id="timber",
        quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
        max_unit_price=Fraction(12, 1),
        priority_rank=0,
        created_day=1,
    )
    o_high_price = book.create_order(
        order_id="o_04_high",
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="house_vip",
        good_id="timber",
        quantity=Quantity.from_whole(4, TEST_QTY_SCALE),
        max_unit_price=Fraction(15, 1),
        priority_rank=1,
        created_day=3,
    )

    ordered = book.active_orders_for_good("timber", market)
    assert [o.order_id for o in ordered] == [
        o_high_price.order_id,   # eff_price=15 最高
        o_house_early.order_id,  # eff_price=12, rank=0, day=1
        o_house_late.order_id,   # eff_price=12, rank=0, day=2
        o_ws_early.order_id,     # eff_price=12, rank=1, day=1
    ]

    delivered_targets: list[tuple[str, int]] = []
    receipts = book.execute_fleet_delivery(
        fleet=trader_fleet,
        market=market,
        round_index=1,
        good_id="timber",
        max_quantity=Quantity.from_whole(12, TEST_QTY_SCALE),
        on_construction_delivery=lambda pid, _, q: delivered_targets.append((pid, q.raw)),
    )

    # 集中填滿：4 (關閉 o_04) + 5 (關閉 o_03) + 3 (部分填 o_02，剩 2) = 12
    assert [(r.quote.order_id, r.quote.quantity.raw, r.order_closed) for r in receipts] == [
        ("o_04_high", 4000, True),
        ("o_03_house_d1", 5000, True),
        ("o_02_house_d2", 3000, False),
    ]
    assert delivered_targets == [("house_vip", 4000), ("house_1", 5000), ("house_2", 3000)]
    assert not book.has_order("o_04_high")
    assert not book.has_order("o_03_house_d1")
    assert book.get_order("o_02_house_d2").remaining_qty == Quantity.from_whole(2, TEST_QTY_SCALE)
    assert book.get_order("o_01_ws").remaining_qty == Quantity.from_whole(6, TEST_QTY_SCALE)
    assert trader_fleet.cargo_hold.quantity_of("timber").raw == 0


def test_self_delivery_rejected_and_tax_split_matches_market() -> None:
    (
        market,
        book,
        ledger,
        warehouses,
        _,
        gov_acct,
        player_acct,
        _,
        trader_fleet,
        player_fleet,
    ) = _setup_port(
        trade_tax_rate=Fraction(5, 100),
        city_trade_tax_share=Fraction(30, 100),
        initial_timber_whole=0,
        player_money_whole=500,
    )
    city_acct = market.city_account
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1")

    player_order = book.create_order(
        owner_account=player_acct,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="player_wh_buy",
        good_id="timber",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        max_unit_price=Fraction(12, 1),
        priority_rank=0,
        created_day=1,
        destination_warehouse_id=player_wid,
    )

    player_fleet.cargo_hold.deposit_with_total_cost(
        "timber",
        Quantity.from_whole(5, TEST_QTY_SCALE),
        Money.from_whole(50, TEST_MONEY_SCALE),
    )
    # 玩家不可自交自家收購單（防洗單刷稅）
    with pytest.raises(ValueError):
        book.execute_fleet_delivery_to_order(
            order_id=player_order.order_id,
            fleet=player_fleet,
            market=market,
            round_index=1,
            quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
            warehouses=warehouses,
        )
    # 批次交貨自動忽略自身收購單
    assert (
        book.execute_fleet_delivery(
            fleet=player_fleet,
            market=market,
            round_index=1,
            good_id="timber",
            max_quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
            warehouses=warehouses,
        )
        == ()
    )

    # 散商對玩家收購單交貨（非施工去向：貨物進入玩家倉庫，總成本 = gross_amount；稅依 30%/70% 拆帳）
    trader_fleet.cargo_hold.deposit_with_total_cost(
        "timber",
        Quantity.from_whole(10, TEST_QTY_SCALE),
        Money.from_whole(90, TEST_MONEY_SCALE),
    )
    rcpt = book.execute_fleet_delivery_to_order(
        order_id=player_order.order_id,
        fleet=trader_fleet,
        market=market,
        round_index=1,
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        warehouses=warehouses,
    )
    assert rcpt.quote.gross_amount == Money.from_whole(120, TEST_MONEY_SCALE)
    assert rcpt.quote.tax_amount == Money.from_whole(6, TEST_MONEY_SCALE)  # 5% of 120
    assert rcpt.quote.city_tax_amount == Money(raw=180, scale=TEST_MONEY_SCALE)  # 30% of 6 = 1.80
    assert rcpt.quote.gov_tax_amount == Money(raw=420, scale=TEST_MONEY_SCALE)   # 4.20
    assert (
        rcpt.quote.city_tax_amount + rcpt.quote.gov_tax_amount
        == rcpt.quote.tax_amount
    )
    assert ledger.balance_of(city_acct) == Money(raw=180, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(gov_acct) == Money(raw=420, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(player_acct) == Money.from_whole(380, TEST_MONEY_SCALE)
    assert warehouses[player_wid].quantity_of("timber") == Quantity.from_whole(
        10, TEST_QTY_SCALE
    )
    assert warehouses[player_wid].total_cost_of("timber") == Money.from_whole(
        120, TEST_MONEY_SCALE
    )
    assert ledger.verify_conservation(round_index=1, full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_player_buy_order_cash_gate_atomicity_and_batch_fallback() -> None:
    (
        market,
        book,
        ledger,
        warehouses,
        city_acct,
        _,
        player_acct,
        _,
        trader_fleet,
        _,
    ) = _setup_port(initial_timber_whole=0, player_money_whole=25)
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1")

    # 玩家只有 25 元，掛單收購 5 單位 × 10 元（需要 50 元）
    p_order = book.create_order(
        order_id="o_p1",
        owner_account=player_acct,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="p_target",
        good_id="timber",
        quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
        max_unit_price=Fraction(10, 1),
        priority_rank=0,
        created_day=1,
        destination_warehouse_id=player_wid,
    )
    # 城市掛一張單價稍低的工程收購單排在後面
    c_order = book.create_order(
        order_id="o_c1",
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="c_house",
        good_id="timber",
        quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
        max_unit_price=Fraction(9, 1),
        priority_rank=1,
        created_day=1,
    )

    trader_fleet.cargo_hold.deposit_with_total_cost(
        "timber",
        Quantity.from_whole(5, TEST_QTY_SCALE),
        Money.from_whole(40, TEST_MONEY_SCALE),
    )

    # 指定單筆交付超過玩家餘額時必被拒絕且零副作用
    with pytest.raises(InsufficientFundsError):
        book.execute_fleet_delivery_to_order(
            order_id=p_order.order_id,
            fleet=trader_fleet,
            market=market,
            round_index=1,
            quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
            warehouses=warehouses,
        )
    assert trader_fleet.cargo_hold.quantity_of("timber") == Quantity.from_whole(
        5, TEST_QTY_SCALE
    )
    assert warehouses[player_wid].quantity_of("timber").raw == 0
    assert book.get_order(p_order.order_id).remaining_qty == Quantity.from_whole(
        5, TEST_QTY_SCALE
    )

    # 批次交貨時遵循 G32A 船艙整數件防幽靈尾差規則：玩家可負擔 2.5 單位，向下取整交付 2 單位，剩餘 3 單位流給後面城市單
    const_log: list[tuple[str, int]] = []
    receipts = book.execute_fleet_delivery(
        fleet=trader_fleet,
        market=market,
        round_index=1,
        good_id="timber",
        max_quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
        warehouses=warehouses,
        on_construction_delivery=lambda pid, _, q: const_log.append((pid, q.raw)),
    )
    assert len(receipts) == 2
    assert receipts[0].quote.order_id == "o_p1"
    assert receipts[0].quote.quantity == Quantity(raw=2000, scale=TEST_QTY_SCALE)
    assert receipts[0].quote.gross_amount == Money.from_whole(20, TEST_MONEY_SCALE)
    assert receipts[1].quote.order_id == "o_c1"
    assert receipts[1].quote.quantity == Quantity(raw=3000, scale=TEST_QTY_SCALE)
    assert ledger.balance_of(player_acct) == Money.from_whole(5, TEST_MONEY_SCALE)
    assert const_log == [("c_house", 3000)]
    assert book.get_order(c_order.order_id).remaining_qty == Quantity(
        raw=2000, scale=TEST_QTY_SCALE
    )

    # 驗算航行中與非本港停泊船隊禁止交貨、貨艙不足報錯
    with pytest.raises(InsufficientStockError):
        book.execute_fleet_delivery(
            fleet=trader_fleet,
            market=market,
            round_index=1,
            good_id="timber",
            max_quantity=Quantity.from_whole(1, TEST_QTY_SCALE),
            warehouses=warehouses,
        )

    chart = SeaChart(
        nodes=(
            SeaNode("city_a", SeaNodeType.PORT),
            SeaNode("city_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("city_a", "city_b", Fraction(10, 1)),
    )
    route = chart.shortest_route("city_a", "city_b")
    trader_fleet.start_voyage(
        VoyageState.start(
            route,
            departed_tick=1,
            speed_cells_per_tick=Fraction(5, 1),
            min_voyage_ticks=1,
        )
    )
    with pytest.raises(FleetNotDockedError):
        book.execute_fleet_delivery(
            fleet=trader_fleet,
            market=market,
            round_index=1,
            good_id="timber",
            max_quantity=Quantity.zero(TEST_QTY_SCALE),
            warehouses=warehouses,
        )

    other_port_fleet = Fleet(
        fleet_id="fleet_b",
        owner_account=AccountId(AccountType.TRADER, "trader_1"),
        ships=(
            Ship(
                "ship_b1",
                ShipTypeSpec("junk", Fraction(5, 1), Fraction(100, 1), Fraction(0, 1)),
            ),
        ),
        port_id="city_b",
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    with pytest.raises(FleetNotDockedAtPortError):
        book.execute_fleet_delivery(
            fleet=other_port_fleet,
            market=market,
            round_index=1,
            good_id="timber",
            max_quantity=Quantity.zero(TEST_QTY_SCALE),
            warehouses=warehouses,
        )

    # TRADE_TAX / MARKET_TRADE 完整對帳
    assert any(e.category is MoneyFlowCategory.MARKET_TRADE for e in ledger.entries)
    assert any(e.category is MoneyFlowCategory.TRADE_TAX for e in ledger.entries)
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_dynamic_market_linked_urgent_order_ceiling_and_zero_tax_anti_arbitrage() -> None:
    """驗證 L3B-v6 動態市價跟隨急單價（max(base×1.15, live×1.05) 封頂天花板）與 0% 免稅港防同城套利硬護欄。"""
    # 情境 1：倉庫見底（0 天庫存 -> 即時市價觸及 25 天花板），動態急單應隨市價上調至封頂 25，不再卡死在 11.5
    market, book, ledger, _, city_acct, _, _, _, _, _ = _setup_port(
        trade_tax_rate=Fraction(2, 100),
        initial_timber_whole=0,
        daily_timber_rate=Fraction(1, 1),
    )
    order = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_1",
        good_id="timber",
        quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
        max_unit_price=Fraction(115, 10),  # 11.5 = base 10 * 1.15
        market_premium_multiplier=Fraction(105, 100),
        priority_rank=0,
        created_day=1,
    )
    assert market.current_price("timber") == Fraction(25, 1)
    assert effective_buy_order_unit_price(order, market) == Fraction(25, 1)

    disp = book.inspect_market_sell_display("timber", market)
    assert disp.normal_market_price == Fraction(25, 1)
    assert disp.urgent_top_unit_price == Fraction(25, 1)
    assert disp.urgent_remaining_qty == Quantity.from_whole(30, TEST_QTY_SCALE)

    # 情境 2：0% 稅自由港且有現貨（即時市價 ~14.7），動態目標價 14.7×1.05 > 14.7，
    # 但因防同城套利護欄（stock > 0 -> clamp <= cur_price，且買空後仍受 min_buy_today 夾制），
    # 同港買貨再轉交急單絕不可獲利！
    (
        mkt_free,
        book_free,
        ledger_free,
        _,
        city_free,
        _,
        _,
        trader_free,
        fleet_free,
        _,
    ) = _setup_port(
        trade_tax_rate=Fraction(0, 1),
        initial_timber_whole=4,
        daily_timber_rate=Fraction(1, 1),
    )
    cur_px_before = mkt_free.current_price("timber")
    assert cur_px_before > Fraction(115, 10)
    dyn_order = book_free.create_order(
        owner_account=city_free,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_free",
        good_id="timber",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        max_unit_price=Fraction(115, 10),
        market_premium_multiplier=Fraction(105, 100),
        priority_rank=0,
        created_day=1,
    )
    # 尚有現貨時，有效急單價受即時市價護欄壓制 <= cur_px_before
    assert effective_buy_order_unit_price(dyn_order, mkt_free) <= cur_px_before

    bal_before = ledger_free.balance_of(trader_free)
    buy_qty = Quantity.from_whole(4, TEST_QTY_SCALE)
    fleet_buy_from_market(
        fleet=fleet_free,
        market=mkt_free,
        round_index=1,
        current_tick=1,
        good_id="timber",
        quantity=buy_qty,
        default_good_cargo_space=Fraction(1, 1),
    )
    book_free.execute_fleet_delivery_to_order(
        order_id=dyn_order.order_id,
        fleet=fleet_free,
        market=mkt_free,
        round_index=1,
        quantity=buy_qty,
        on_construction_delivery=lambda *_: None,
    )
    assert ledger_free.balance_of(trader_free) <= bal_before
    assert ledger_free.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_unified_market_sell_and_player_auto_route_fulfill_urgent_order_first() -> None:
    """驗證市場統一賣出（手動 sell_fleet_cargo_at_port 與自動航線 SELL_TO_MARKET）：賣 35 單位時先吃 30 急單再賣 5 普通市場。"""
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(1, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    player = AccountId(AccountType.PLAYER, "p1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player, Money.from_whole(10000, TEST_MONEY_SCALE))

    model = FiveBandPriceModel({"timber": _test_profile(10)})
    sat_cfg = SatisfactionConfig(
        sat_max=Fraction(100, 1),
        base_cap=Fraction(60, 1),
        migration_threshold=Fraction(60, 1),
        rise_step=Fraction(2, 1),
        fall_step=Fraction(2, 1),
        shortage_min_speed_ratio=Fraction(1, 10),
    )
    pop_cfg = PopulationFlowConfig(
        sat_max=Fraction(100, 1),
        migration_threshold=Fraction(60, 1),
        leave_threshold=Fraction(30, 1),
        rich_demote_threshold=Fraction(40, 1),
        daily_upgrade_rate_cap=Fraction(10, 100),
        daily_unemployed_demote_ratio=Fraction(0, 1),
        migration_speed_per_point=Fraction(0, 1),
        unemployed_poor_migration_threshold=10,
        leave_speed_per_point=Fraction(1, 100),
        rich_demote_speed_per_point=Fraction(1, 100),
        poor_floor_vacancy_ratio=Fraction(50, 100),
    )
    sim_cfg = CitySimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        trade_tax_rate=Fraction(2, 100),
        per_capita_consumption={
            ResidentClass.POOR: {"timber": Fraction(1, 1)},
            ResidentClass.MIDDLE: {},
            ResidentClass.ELITE: {},
            ResidentClass.RICH: {},
        },
        necessity_shortage_penalties={ResidentClass.POOR: {}},
        consumer_good_bonuses={},
        wages_by_class={c: Fraction(1, 1) for c in ResidentClass},
        rents_by_class={c: Fraction(0, 1) for c in ResidentClass},
        inactive_city_workshop_weight=Fraction(25, 100),
        satisfaction_config=sat_cfg,
        population_flow_config=pop_cfg,
    )

    c_rules = ConstructionRulesConfig(
        city_safety_reserve_days=Fraction(5, 1),
        buy_order_price_multiplier=Fraction(115, 100),
        buy_order_market_premium_multiplier=Fraction(105, 100),
        player_safety_reserve_days=Fraction(0, 1),
        city_wallet_gate_enabled=False,
        housing_buy_order_priority_rank=0,
        workshop_buy_order_priority_rank=1,
    )

    def _mk_city(cid: str, init_stock: int) -> SingleCitySimulation:
        city_acct = AccountId(AccountType.CITY, cid)
        ledger.register_account(city_acct, Money.from_whole(50000, TEST_MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
        wid = WarehouseId(WarehouseOwnerType.CITY, cid, cid)
        city_wh = wh_reg.create_warehouse(wid)
        if init_stock > 0:
            city_wh.initialize_cold_start(
                "timber",
                Quantity.from_whole(init_stock, TEST_QTY_SCALE),
                Money.from_whole(10, TEST_MONEY_SCALE),
            )
        quota = HousingZoneQuota(
            inner_core_score=100,
            city_outer_score=60,
            suburb_score=40,
            inner_core_bed_capacity=200,
            city_outer_bed_capacity=200,
            initial_inner_used_beds=100,
            initial_outer_used_beds=0,
            initial_suburb_used_beds=0,
        )
        return SingleCitySimulation(
            city_id=cid,
            config=sim_cfg,
            price_model=model,
            tracked_goods=("timber",),
            specialty_goods=frozenset(),
            initial_populations={ResidentClass.POOR: 1},
            initial_satisfactions={ResidentClass.POOR: Fraction(60, 1)},
            housing_buildings=(
                HousingBuildingSpec("h1", city_acct, beds=100, location_score=100),
            ),
            workshops=(),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=city_acct,
            gov_account=gov,
            city_warehouse=city_wh,
            construction_rules=c_rules,
            housing_zone_quota=quota,
        )

    city_a = _mk_city("port_a", init_stock=0)
    city_b = _mk_city("port_b", init_stock=0)

    # port_a 立項蓋屋需 30 木材（倉庫 0 -> 自動掛出動態跟市價急單，單價 25）
    proj_a = city_a.start_housing_construction(
        owner_account=city_a.city_account,
        owner_warehouse=city_a.market.city_warehouse,
        beds=40,
        required_materials={"timber": Quantity.from_whole(30, TEST_QTY_SCALE)},
        base_prices={"timber": Fraction(10, 1)},
        total_build_days=10,
        cash_cost=Money.from_whole(50, TEST_MONEY_SCALE),
        project_id="house_a",
    )
    assert proj_a.status is ConstructionStatus.GATHERING_MATERIALS

    spec = ShipTypeSpec("junk", Fraction(1, 1), Fraction(100, 1), Fraction(0, 1))
    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    fl_manual = reg.create_fleet(
        "f_player_manual",
        owner_account=player,
        port_id="port_a",
        ships=(Ship("s_p1", spec),),
        sea_chart=chart,
    )
    fl_manual.cargo_hold.deposit_with_total_cost(
        "timber",
        Quantity.from_whole(35, TEST_QTY_SCALE),
        Money.from_whole(280, TEST_MONEY_SCALE),
    )

    world = MultiCityWorld(
        config=WorldSimulationConfig(
            ticks_per_day=24,
            port_min_stay_ticks=0,
            min_voyage_ticks=1,
            money_scale=TEST_MONEY_SCALE,
            qty_scale=TEST_QTY_SCALE,
            default_good_cargo_space=Fraction(1, 1),
        ),
        sea_chart=chart,
        ledger=ledger,
        cities={"port_a": city_a, "port_b": city_b},
        fleet_registry=reg,
    )

    # 市場雙價顯示快照：同時給出普通市價與急單價＋剩餘量
    disp = world.get_port_market_sell_display("port_a", "timber")
    assert disp.normal_market_price == Fraction(25, 1)
    assert disp.urgent_remaining_qty == Quantity.from_whole(30, TEST_QTY_SCALE)
    assert disp.urgent_top_unit_price == Fraction(25, 1)

    # 玩家手動賣 35 單位：自動 30 吃急單（工地立即料齊轉 BUILDING）+ 5 走普通市場
    report = world.sell_fleet_cargo_at_port(
        fleet_id="f_player_manual",
        good_id="timber",
        quantity=Quantity.from_whole(35, TEST_QTY_SCALE),
    )
    assert report.total_sold_qty == Quantity.from_whole(35, TEST_QTY_SCALE)
    assert len(report.buy_order_receipts) == 1
    assert report.buy_order_receipts[0].quote.quantity == Quantity.from_whole(
        30, TEST_QTY_SCALE
    )
    assert report.buy_order_receipts[0].order_closed is True
    assert len(report.market_receipts) == 1
    assert report.market_receipts[0].quote.quantity == Quantity.from_whole(
        5, TEST_QTY_SCALE
    )
    assert fl_manual.cargo_hold.quantity_of("timber").raw == 0
    assert city_a.market.city_warehouse.quantity_of("timber") == Quantity.from_whole(
        5, TEST_QTY_SCALE
    )
    assert city_a.construction_manager is not None
    assert (
        city_a.construction_manager.get_project("house_a").status
        is ConstructionStatus.BUILDING
    )

    # 再測玩家自動航線 SELL_TO_MARKET 於 port_b 同樣自動優先撮合急單
    proj_b = city_b.start_housing_construction(
        owner_account=city_b.city_account,
        owner_warehouse=city_b.market.city_warehouse,
        beds=40,
        required_materials={"timber": Quantity.from_whole(30, TEST_QTY_SCALE)},
        base_prices={"timber": Fraction(10, 1)},
        total_build_days=10,
        cash_cost=Money.from_whole(50, TEST_MONEY_SCALE),
        project_id="house_b",
    )
    assert proj_b.status is ConstructionStatus.GATHERING_MATERIALS
    fl_auto = reg.create_fleet(
        "f_player_auto",
        owner_account=player,
        port_id="port_b",
        ships=(Ship("s_p2", spec),),
        sea_chart=chart,
    )
    fl_auto.cargo_hold.deposit_with_total_cost(
        "timber",
        Quantity.from_whole(35, TEST_QTY_SCALE),
        Money.from_whole(280, TEST_MONEY_SCALE),
    )
    auto_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="port_b",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="timber",
                        quantity=Quantity.from_whole(35, TEST_QTY_SCALE),
                    ),
                ),
            ),
            AutoRouteStop(port_id="port_a", actions=()),
        ),
        sea_chart=chart,
    )
    world.set_player_auto_route("f_player_auto", auto_route)
    world.advance_tick()

    assert fl_auto.cargo_hold.quantity_of("timber").raw == 0
    assert city_b.buy_order_book.is_empty()
    assert city_b.market.city_warehouse.quantity_of("timber") == Quantity.from_whole(
        5, TEST_QTY_SCALE
    )
    assert city_b.construction_manager is not None
    assert (
        city_b.construction_manager.get_project("house_b").status
        is ConstructionStatus.BUILDING
    )
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_buy_order_book_version_increments_on_all_mutations() -> None:
    """驗證 Wave 2 PortBuyOrderBook 版本號在建單、改量、全收、撤單與 L4C 階梯調價時必定遞增，無操作時不誤增。"""
    book = PortBuyOrderBook(city_id="port_a", qty_scale=TEST_QTY_SCALE)
    city_acct = AccountId(AccountType.CITY, "port_a")

    assert book.version == 0
    assert book.sorted_active_good_ids() == ()
    assert book.active_good_ids() == frozenset()
    assert book.has_orders_for_good("grain") is False

    o1 = PortBuyOrder(
        order_id="bo_1",
        city_id="port_a",
        owner_account=city_acct,
        purpose=BuyOrderPurpose.SHIPBUILDING,
        target_id="ship_1",
        good_id="grain",
        remaining_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        max_unit_price=Fraction(20, 1),
        priority_rank=1,
        created_day=0,
    )
    book.add_order(o1)
    assert book.version == 1
    assert book.has_orders_for_good("grain") is True
    assert book.has_orders_for_good("timber") is False
    assert book.sorted_active_good_ids() == ("grain",)
    assert book.active_good_ids() == frozenset({"grain"})

    o2 = PortBuyOrder(
        order_id="bo_2",
        city_id="port_a",
        owner_account=city_acct,
        purpose=BuyOrderPurpose.SHIPBUILDING,
        target_id="ship_2",
        good_id="timber",
        remaining_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
        max_unit_price=Fraction(30, 1),
        priority_rank=2,
        created_day=0,
    )
    book.add_order(o2)
    assert book.version == 2
    assert book.sorted_active_good_ids() == ("grain", "timber")
    assert book.active_good_ids() == frozenset({"grain", "timber"})

    # L4C 每日階梯追價必定遞增版本號
    updated_o1 = book.update_order_max_unit_price("bo_1", Fraction(28, 1))
    assert updated_o1.max_unit_price == Fraction(28, 1)
    assert book.version == 3

    # 零數量減單與撤銷不存在單號皆屬無實質異動，不得誤觸版本號
    no_op_rem = book.reduce_order("bo_1", Quantity.zero(TEST_QTY_SCALE))
    assert no_op_rem is not None
    assert book.version == 3
    assert book.cancel_order("nonexistent_order") is None
    assert book.version == 3

    # 部分交貨、全額收滿與撤單皆必遞增版本號且同步清理活躍貨物清單
    part_rem = book.reduce_order("bo_1", Quantity.from_whole(5, TEST_QTY_SCALE))
    assert part_rem is not None and part_rem.remaining_qty == Quantity.from_whole(15, TEST_QTY_SCALE)
    assert book.version == 4
    assert book.has_orders_for_good("grain") is True

    full_rem = book.reduce_order("bo_1", Quantity.from_whole(15, TEST_QTY_SCALE))
    assert full_rem is None
    assert book.version == 5
    assert book.has_orders_for_good("grain") is False
    assert book.sorted_active_good_ids() == ("timber",)

    removed = book.cancel_order("bo_2")
    assert removed is not None
    assert book.version == 6
    assert book.has_orders_for_good("timber") is False
    assert book.sorted_active_good_ids() == ()
    assert book.active_good_ids() == frozenset()

