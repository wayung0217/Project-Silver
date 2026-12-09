"""測試泛用港口臨時收購單（PortBuyOrder）、防同城套利護欄、集中優先填滿、稅收拆帳與倉庫去向。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.buy_orders import (
    BuyOrderPurpose,
    PortBuyOrder,
    PortBuyOrderBook,
    effective_buy_order_unit_price,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetNotDockedAtPortError,
    FleetNotDockedError,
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
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType, VoyageState
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
)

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

    # CONSTRUCTION 必須 destination_warehouse_id=None
    with pytest.raises(ValueError):
        PortBuyOrder(
            order_id="bad_const",
            city_id="city_a",
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="timber",
            remaining_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
            max_unit_price=Fraction(12, 1),
            priority_rank=0,
            created_day=1,
            destination_warehouse_id=city_wid,
        )

    # 非 CONSTRUCTION（如 DEFENSE / SHIPBUILDING / RELIEF / PLAYER_ORDER）必須有同城倉庫
    for non_const in (
        BuyOrderPurpose.SHIPBUILDING,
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

    # 批次交貨時自動依玩家可負擔金額 25 元僅買 2.5 單位，剩餘 2.5 單位無縫流給後面城市單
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
    assert receipts[0].quote.quantity == Quantity(raw=2500, scale=TEST_QTY_SCALE)
    assert receipts[0].quote.gross_amount == Money.from_whole(25, TEST_MONEY_SCALE)
    assert receipts[1].quote.order_id == "o_c1"
    assert receipts[1].quote.quantity == Quantity(raw=2500, scale=TEST_QTY_SCALE)
    assert ledger.balance_of(player_acct) == Money.zero(TEST_MONEY_SCALE)
    assert const_log == [("c_house", 2500)]
    assert book.get_order(c_order.order_id).remaining_qty == Quantity(
        raw=2500, scale=TEST_QTY_SCALE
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
