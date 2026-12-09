"""測試玩家自動循環貿易航線與折線限價精確可買賣量求解。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
    max_affordable_buy_qty,
    max_buy_qty_within_price_limit,
    max_sell_qty_within_price_limit,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import FleetRegistry, Ship, ShipTypeSpec
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000
TEST_TAX_RATE = Fraction(2, 100)
TEST_DEFAULT_SPACE = Fraction(1, 1)


def _grain_profile() -> GoodPriceProfile:
    # base=10, floor=2, ceil=25, e=0.25 -> 1~3級 [9.25, 10.75], 0級 3天內直衝 25
    return GoodPriceProfile(
        base_price=Fraction(10, 1),
        price_floor=Fraction(2, 1),
        price_ceiling=Fraction(25, 1),
        elasticity=Fraction(1, 4),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _setup_market(
    *,
    initial_stock_whole: int,
    daily_consumption: Fraction,
    player_cash_raw: int = 1000000,
) -> tuple[CityMarket, Ledger, Warehouse, AccountId]:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "port_a")
    gov_acct = AccountId(AccountType.GOV, "gov_world")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(city_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player_acct, Money(raw=player_cash_raw, scale=TEST_MONEY_SCALE))

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    if initial_stock_whole > 0:
        city_wh.initialize_cold_start(
            "grain",
            Quantity.from_whole(initial_stock_whole, TEST_QTY_SCALE),
            Money.from_whole(10, TEST_MONEY_SCALE),
        )
    market = CityMarket(
        city_id="port_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=FiveBandPriceModel({"grain": _grain_profile()}),
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(
            {"grain": daily_consumption}
        ),
    )
    return market, ledger, city_wh, player_acct


def test_exact_price_limit_buy_and_sell_across_five_bands() -> None:
    # 庫存 150 (15 天)，日耗 10 -> 起價 10.00
    market, _, _, _ = _setup_market(
        initial_stock_whole=150, daily_consumption=Fraction(10, 1)
    )

    # 最高可接受買入邊際價 10.75 (d=3, stock=30) -> 精確可買 120 單位
    buy_q = max_buy_qty_within_price_limit(
        market=market,
        good_id="grain",
        max_marginal_price=Fraction(1075, 100),
        max_qty=Quantity.from_whole(150, TEST_QTY_SCALE),
    )
    assert buy_q == Quantity.from_whole(120, TEST_QTY_SCALE)
    assert market.quote_buy("grain", buy_q).price_after <= Fraction(1075, 100)
    over_buy = Quantity(raw=buy_q.raw + 1, scale=TEST_QTY_SCALE)
    assert market.quote_buy("grain", over_buy).price_after > Fraction(1075, 100)

    # 若最高買價低於當前起價（9.90 < 10.00），不可買入
    assert (
        max_buy_qty_within_price_limit(
            market=market,
            good_id="grain",
            max_marginal_price=Fraction(990, 100),
            max_qty=Quantity.from_whole(50, TEST_QTY_SCALE),
        )
        == Quantity.zero(TEST_QTY_SCALE)
    )

    # 最高買價高於天花板 25.00 -> 可買光現有庫存 150
    assert (
        max_buy_qty_within_price_limit(
            market=market,
            good_id="grain",
            max_marginal_price=Fraction(30, 1),
            max_qty=Quantity.from_whole(200, TEST_QTY_SCALE),
        )
        == Quantity.from_whole(150, TEST_QTY_SCALE)
    )

    # 最低可接受賣出邊際價 9.25 (d=27, stock=270) -> 從 150 精確可賣 120 單位
    sell_q = max_sell_qty_within_price_limit(
        market=market,
        good_id="grain",
        min_marginal_price=Fraction(925, 100),
        max_qty=Quantity.from_whole(200, TEST_QTY_SCALE),
    )
    assert sell_q == Quantity.from_whole(120, TEST_QTY_SCALE)
    assert market.quote_sell("grain", sell_q).price_after >= Fraction(925, 100)
    over_sell = Quantity(raw=sell_q.raw + 1, scale=TEST_QTY_SCALE)
    assert market.quote_sell("grain", over_sell).price_after < Fraction(925, 100)

    # 0 消耗市場（價格恆等於地板 2.00）
    zero_market, _, _, _ = _setup_market(
        initial_stock_whole=50, daily_consumption=Fraction(0, 1)
    )
    assert (
        max_buy_qty_within_price_limit(
            market=zero_market,
            good_id="grain",
            max_marginal_price=Fraction(2, 1),
            max_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        )
        == Quantity.from_whole(20, TEST_QTY_SCALE)
    )
    assert (
        max_sell_qty_within_price_limit(
            market=zero_market,
            good_id="grain",
            min_marginal_price=Fraction(250, 100),
            max_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        )
        == Quantity.zero(TEST_QTY_SCALE)
    )


def test_max_affordable_buy_qty_respects_cash_plus_tax() -> None:
    # 玩家只有 510.00（51000 raw），在 10.00 附近買 50 單位含 2% 稅約需 ~513+ 元
    market, _, _, _ = _setup_market(
        initial_stock_whole=150,
        daily_consumption=Fraction(10, 1),
        player_cash_raw=51000,
    )
    budget = Money(raw=51000, scale=TEST_MONEY_SCALE)
    aff_q = max_affordable_buy_qty(
        market=market,
        good_id="grain",
        max_qty=Quantity.from_whole(100, TEST_QTY_SCALE),
        available_balance=budget,
    )
    assert aff_q.raw > 0
    quote_ok = market.quote_buy("grain", aff_q)
    assert quote_ok.trade_amount + quote_ok.tax_amount <= budget
    quote_over = market.quote_buy(
        "grain", Quantity(raw=aff_q.raw + 1, scale=TEST_QTY_SCALE)
    )
    assert quote_over.trade_amount + quote_over.tax_amount > budget


def test_auto_route_validation_pause_resume_and_min_stay_no_duplicate_exec() -> None:
    market, ledger, _, player_acct = _setup_market(
        initial_stock_whole=150,
        daily_consumption=Fraction(10, 1),
        player_cash_raw=500000,
    )
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("wp_1", SeaNodeType.WAYPOINT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "wp_1", Fraction(10, 1)),
            *SeaChart.bidirectional_lane("wp_1", "port_b", Fraction(10, 1)),
        ),
    )

    # 非法自動航線檢查：少於 2 站、相鄰重複、海上要衝皆拒絕
    with pytest.raises(ValueError):
        PlayerAutoRoute(
            stops=(AutoRouteStop("port_a", ()),),
            sea_chart=chart,
        )
    with pytest.raises(ValueError):
        PlayerAutoRoute(
            stops=(AutoRouteStop("port_a", ()), AutoRouteStop("port_a", ())),
            sea_chart=chart,
        )
    with pytest.raises(ValueError):
        PlayerAutoRoute(
            stops=(AutoRouteStop("port_a", ()), AutoRouteStop("wp_1", ())),
            sea_chart=chart,
        )

    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    cog = ShipTypeSpec("cog", Fraction(5, 1), Fraction(100, 1), Fraction(10, 1))
    fleet = reg.create_fleet(
        "p_auto",
        owner_account=player_acct,
        port_id="port_a",
        ships=(Ship("s1", cog),),
        sea_chart=chart,
        arrived_tick=5,
    )
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                "port_a",
                (
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="grain",
                        quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
                        price_limit=Fraction(12, 1),
                    ),
                ),
            ),
            AutoRouteStop("port_b", ()),
        ),
        sea_chart=chart,
    )

    # 測試暫停功能：暫停期間不執行也不起航
    route.pause()
    r_paused, np_paused = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=5,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert r_paused == () and np_paused is None

    # 恢復後，於 port_min_stay_ticks=2 下：
    # tick=5（剛到 0 小時）：買入 30 單位一次，但因停泊未滿 2 小時不離港
    route.resume()
    r5, np5 = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=5,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert len(r5) == 1
    assert r5[0].executed_qty == Quantity.from_whole(30, TEST_QTY_SCALE)
    assert np5 is None

    # tick=6（停 1 小時）：不重複買入，仍不離港
    r6, np6 = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=6,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert r6 == () and np6 is None
    assert fleet.cargo_hold.quantity_of("grain") == Quantity.from_whole(30, TEST_QTY_SCALE)

    # tick=7（停滿 2 小時）：不重複買入，回傳下一站 port_b
    r7, np7 = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=7,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert r7 == () and np7 == "port_b"
    assert fleet.cargo_hold.quantity_of("grain") == Quantity.from_whole(30, TEST_QTY_SCALE)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_auto_route_price_limits_follow_pricing_reference_rate() -> None:
    profile = _grain_profile()
    model = FiveBandPriceModel({"grain": profile})
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "port_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    ledger.register_account(city_acct, Money.from_whole(10000, TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    city_wh.initialize_cold_start(
        "grain",
        Quantity.from_whole(450, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )
    daily_cons = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(10, 1)})
    pricing_ref = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(30, 1)})
    market = CityMarket(
        city_id="port_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=daily_cons,
        pricing_reference_rate=pricing_ref,
    )

    baseline_market = CityMarket(
        city_id="port_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=daily_cons,
    )

    # 在 ref=30 下：450 = 15 天（10.00 元）；Band 1 端點 3 天為 10.75 元、10 天為 10.125 元，
    # 買限價 10.50 元對應 5.8 天（174 單位）-> 可買 450 - 174 = 276 單位
    buy_qty = max_buy_qty_within_price_limit(
        market=market,
        good_id="grain",
        max_marginal_price=Fraction(105, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert buy_qty == Quantity.from_whole(276, TEST_QTY_SCALE)
    wrong_buy_qty = max_buy_qty_within_price_limit(
        market=baseline_market,
        good_id="grain",
        max_marginal_price=Fraction(105, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert buy_qty != wrong_buy_qty

    # 在 ref=30 下：賣限價 9.50 元對應 24.2 天（726 單位）-> 可賣 726 - 450 = 276 單位
    sell_qty = max_sell_qty_within_price_limit(
        market=market,
        good_id="grain",
        min_marginal_price=Fraction(95, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert sell_qty == Quantity.from_whole(276, TEST_QTY_SCALE)
    wrong_sell_qty = max_sell_qty_within_price_limit(
        market=baseline_market,
        good_id="grain",
        min_marginal_price=Fraction(95, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert sell_qty != wrong_sell_qty

