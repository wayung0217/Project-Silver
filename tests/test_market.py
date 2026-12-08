"""測試城市市場買賣、曲線積分成交、雙向貿易稅、稅入成本、無條件收購與防套利。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.fixed_point import Money, Quantity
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
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
)

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000
TEST_TAX_RATE = Fraction(2, 100)


def _setup_market(
    *,
    city_initial_money: int = 0,
    player_initial_money: int = 1000000,
    trader_initial_money: int = 1000000,
    initial_rice_whole: int = 150,
    daily_rice_consumption: Fraction = Fraction(10, 1),
    is_rice_specialty: bool = False,
) -> tuple[CityMarket, Ledger, Warehouse, Warehouse, AccountId, AccountId, AccountId]:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "city_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    trader_acct = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(city_acct, Money(raw=city_initial_money, scale=TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player_acct, Money(raw=player_initial_money, scale=TEST_MONEY_SCALE))
    ledger.register_account(trader_acct, Money(raw=trader_initial_money, scale=TEST_MONEY_SCALE))

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    if initial_rice_whole > 0:
        city_wh.initialize_cold_start(
            "rice",
            Quantity.from_whole(initial_rice_whole, TEST_QTY_SCALE),
            Money.from_whole(100, TEST_MONEY_SCALE),
        )

    player_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )

    profile = GoodPriceProfile(
        base_price=Fraction(100, 1),
        price_floor=Fraction(20, 1),
        price_ceiling=Fraction(250, 1),
        elasticity=Fraction(1, 1),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )
    model = FiveBandPriceModel({"rice": profile})
    consumption = DailyConsumptionSnapshot.from_mapping({"rice": daily_rice_consumption})
    specialties = frozenset({"rice"}) if is_rice_specialty else frozenset()

    market = CityMarket(
        city_id="city_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=consumption,
        specialty_goods=specialties,
    )
    return market, ledger, city_wh, player_wh, city_acct, player_acct, trader_acct


def test_buy_then_immediate_sell_cannot_profit_and_conserves_money() -> None:
    market, ledger, _, _, _, _, trader_acct = _setup_market()
    before_balance = ledger.balance_of(trader_acct)

    buy_rcpt = market.buy_from_city(
        round_index=1,
        buyer_account=trader_acct,
        good_id="rice",
        quantity=Quantity.from_whole(50, TEST_QTY_SCALE),
    )
    sell_rcpt = market.sell_to_city(
        round_index=1,
        seller_account=trader_acct,
        good_id="rice",
        quantity=Quantity.from_whole(50, TEST_QTY_SCALE),
    )

    # 面積完全抵銷
    assert buy_rcpt.quote.raw_integral_value == sell_rcpt.quote.raw_integral_value
    # 加上雙向貿易稅與向城市有利捨入，買完立刻賣回必虧不賺
    after_balance = ledger.balance_of(trader_acct)
    assert after_balance < before_balance
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_split_orders_cannot_beat_single_order() -> None:
    # 場景 A：單筆買 33 單位
    market_single, _, _, _, _, _, trader_single = _setup_market()
    single_rcpt = market_single.buy_from_city(
        round_index=1,
        buyer_account=trader_single,
        good_id="rice",
        quantity=Quantity.from_whole(33, TEST_QTY_SCALE),
    )

    # 場景 B：拆成 3 筆各買 11 單位
    market_split, _, _, _, _, _, trader_split = _setup_market()
    split_total_outflow = Money.zero(TEST_MONEY_SCALE)
    split_raw_area = Fraction(0)
    for _ in range(3):
        rcpt = market_split.buy_from_city(
            round_index=1,
            buyer_account=trader_split,
            good_id="rice",
            quantity=Quantity.from_whole(11, TEST_QTY_SCALE),
        )
        split_total_outflow = split_total_outflow + (
            rcpt.quote.trade_amount + rcpt.quote.tax_amount
        )
        split_raw_area += rcpt.quote.raw_integral_value

    # 積分面積嚴格相等；向城市有利捨入下，拆單總支出 >= 整單總支出
    assert split_raw_area == single_rcpt.quote.raw_integral_value
    single_outflow = single_rcpt.quote.trade_amount + single_rcpt.quote.tax_amount
    assert split_total_outflow >= single_outflow


def test_player_buy_tax_in_cost_vs_city_buy_tax_excluded() -> None:
    market, ledger, city_wh, player_wh, _, player_acct, trader_acct = _setup_market()

    # 玩家向城市買 10 單位存入玩家倉庫 -> 玩家倉庫均價應含 2% 稅
    buy_rcpt = market.buy_from_city(
        round_index=1,
        buyer_account=player_acct,
        good_id="rice",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
        buyer_warehouse=player_wh,
    )
    expected_player_avg = (
        buy_rcpt.quote.trade_amount + buy_rcpt.quote.tax_amount
    ).to_fraction() / Fraction(10, 1)
    assert player_wh.avg_unit_cost_of("rice") == expected_player_avg

    # 城市倉庫原為 140 單位（均價 100），散商賣入 20 單位給城市
    # 城市倉庫入庫成本只計成交額，不含 2% 貿易稅
    sell_rcpt = market.sell_to_city(
        round_index=1,
        seller_account=trader_acct,
        good_id="rice",
        quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
    )
    expected_city_avg = (
        Fraction(140, 1) * Fraction(100, 1) + sell_rcpt.quote.trade_amount.to_fraction()
    ) / Fraction(160, 1)
    assert city_wh.avg_unit_cost_of("rice") == expected_city_avg

    # 確認賣出在分類帳拆為 MARKET_TRADE（城市->散商）與 TRADE_TAX（散商->政府 GOV）
    last_two = ledger.entries[-2:]
    assert last_two[0].category is MoneyFlowCategory.MARKET_TRADE
    assert last_two[1].category is MoneyFlowCategory.TRADE_TAX
    assert last_two[1].to_account == market.gov_account
    assert ledger.balance_of(market.gov_account) == (
        buy_rcpt.quote.tax_amount + sell_rcpt.quote.tax_amount
    )


def test_city_accepts_all_sell_orders_even_when_city_wallet_deeply_negative() -> None:
    market, ledger, city_wh, _, city_acct, _, trader_acct = _setup_market(
        city_initial_money=-5000000,
        initial_rice_whole=1000,
    )
    rcpt = market.sell_to_city(
        round_index=1,
        seller_account=trader_acct,
        good_id="rice",
        quantity=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert city_wh.quantity_of("rice") == Quantity.from_whole(1500, TEST_QTY_SCALE)
    assert ledger.balance_of(city_acct) < Money(raw=-5000000, scale=TEST_MONEY_SCALE)
    assert rcpt.quote.trade_amount > Money.zero(TEST_MONEY_SCALE)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_buy_exceeding_stock_rejected_and_full_clear_allowed() -> None:
    market, ledger, city_wh, _, _, _, trader_acct = _setup_market(
        initial_rice_whole=50,
        trader_initial_money=10000000,
    )
    # 超過庫存 50 -> 安全護欄直接拒絕，帳本與倉庫不動
    with pytest.raises(InsufficientStockError):
        market.buy_from_city(
            round_index=1,
            buyer_account=trader_acct,
            good_id="rice",
            quantity=Quantity.from_whole(51, TEST_QTY_SCALE),
        )
    assert city_wh.quantity_of("rice") == Quantity.from_whole(50, TEST_QTY_SCALE)
    assert len(ledger.entries) == 0

    # 買走全部 50 單位（買空市場）允許（市場不為居民留貨）
    assert market.max_buyable_quantity("rice") == Quantity.from_whole(50, TEST_QTY_SCALE)
    market.buy_from_city(
        round_index=1,
        buyer_account=trader_acct,
        good_id="rice",
        quantity=Quantity.from_whole(50, TEST_QTY_SCALE),
    )
    assert city_wh.quantity_of("rice") == Quantity.zero(TEST_QTY_SCALE)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_insufficient_funds_for_buy_plus_tax_rejects_atomically() -> None:
    # 玩家錢包只有 1000（= 10.00 貨幣），遠不夠買 10 單位米（約 1000+ 貨幣）
    market, ledger, city_wh, player_wh, _, player_acct, _ = _setup_market(
        player_initial_money=1000,
    )
    with pytest.raises(InsufficientFundsError):
        market.buy_from_city(
            round_index=1,
            buyer_account=player_acct,
            good_id="rice",
            quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
            buyer_warehouse=player_wh,
        )
    assert len(ledger.entries) == 0
    assert city_wh.quantity_of("rice") == Quantity.from_whole(150, TEST_QTY_SCALE)
    assert player_wh.quantity_of("rice") == Quantity.zero(TEST_QTY_SCALE)


def test_market_with_trader_negative_buy_switch_enabled() -> None:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE, trader_allow_negative_buy=True)
    city_acct = AccountId(AccountType.CITY, "city_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    trader_acct = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(city_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader_acct, Money.zero(TEST_MONEY_SCALE))

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    city_wh.initialize_cold_start(
        "rice",
        Quantity.from_whole(150, TEST_QTY_SCALE),
        Money.from_whole(100, TEST_MONEY_SCALE),
    )
    profile = GoodPriceProfile(
        base_price=Fraction(100, 1),
        price_floor=Fraction(20, 1),
        price_ceiling=Fraction(250, 1),
        elasticity=Fraction(1, 1),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )
    market = CityMarket(
        city_id="city_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=FiveBandPriceModel({"rice": profile}),
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(
            {"rice": Fraction(10, 1)}
        ),
    )

    # 零元散商在開啟透支開關後可順利向城市買貨並照繳 2% 貿易稅給 GOV
    rcpt = market.buy_from_city(
        round_index=1,
        buyer_account=trader_acct,
        good_id="rice",
        quantity=Quantity.from_whole(20, TEST_QTY_SCALE),
    )
    expected_trader_bal = -(rcpt.quote.trade_amount + rcpt.quote.tax_amount)
    assert ledger.balance_of(trader_acct) == expected_trader_bal
    assert ledger.min_balance_of(trader_acct) == expected_trader_bal
    assert ledger.balance_of(gov_acct) == rcpt.quote.tax_amount
    assert city_wh.quantity_of("rice") == Quantity.from_whole(130, TEST_QTY_SCALE)

    # 同場零元玩家買貨仍被原子拒絕，庫存與帳本不動
    before_entries = len(ledger.entries)
    with pytest.raises(InsufficientFundsError):
        market.buy_from_city(
            round_index=1,
            buyer_account=player_acct,
            good_id="rice",
            quantity=Quantity.from_whole(1, TEST_QTY_SCALE),
        )
    assert len(ledger.entries) == before_entries
    assert city_wh.quantity_of("rice") == Quantity.from_whole(130, TEST_QTY_SCALE)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)
