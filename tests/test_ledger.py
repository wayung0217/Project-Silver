"""測試錢包體系、火星池、分類帳五類流向與金錢守恆檢查器。"""

from __future__ import annotations

from typing import Any

import pytest

from silver_sim.fixed_point import Money
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ConservationViolationError,
    ExpenseNature,
    InsufficientFundsError,
    InvalidMoneyFlowError,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)

TEST_MONEY_SCALE = 100


def _make_ledger() -> tuple[Ledger, AccountId, AccountId, AccountId, AccountId]:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city = AccountId(AccountType.CITY, "city_a")
    gov = AccountId(AccountType.GOV, "gov_a")
    player = AccountId(AccountType.PLAYER, "player_1")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(city, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player, Money(raw=5000, scale=TEST_MONEY_SCALE))
    ledger.register_account(trader, Money(raw=1000, scale=TEST_MONEY_SCALE))
    return ledger, city, gov, player, trader


def test_all_five_categories_and_conservation() -> None:
    ledger, city, gov, player, trader = _make_ledger()

    # 1. 居民消費付款：火星池 -> 城市
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.RESIDENT_PAYMENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=city,
            amount=Money(raw=2500, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    # 2. 工資：城市 -> 火星池（允許城市錢包變負）
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.WAGE,
            from_account=city,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=4000, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    # 3. 租金：火星池 -> 住宅業主（玩家）
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=player,
            amount=Money(raw=600, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    # 4 & 5. 市場買賣（貨款->城市）+ 貿易稅（稅收->政府 GOV）
    ledger.transfer_atomic(
        1,
        (
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=trader,
                to_account=city,
                amount=Money(raw=900, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=trader,
                to_account=gov,
                amount=Money(raw=18, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        ),
    )

    assert ledger.balance_of(city) == Money(raw=-600, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(gov) == Money(raw=18, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(player) == Money(raw=5600, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(trader) == Money(raw=82, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(MARS_POOL_ACCOUNT) == Money(raw=900, scale=TEST_MONEY_SCALE)

    report_r1 = ledger.verify_conservation(round_index=1)
    assert report_r1.imbalance == Money.zero(TEST_MONEY_SCALE)
    assert report_r1.wallet_net_sum + report_r1.mars_pool_net == Money.zero(
        TEST_MONEY_SCALE
    )
    assert report_r1.entry_count == 5

    report_all = ledger.verify_conservation()
    assert report_all.imbalance == Money.zero(TEST_MONEY_SCALE)


def test_player_and_trader_passive_debt_vs_active_buy_gate() -> None:
    ledger, city, gov, player, trader = _make_ledger()

    # 玩家被動支付工資允許餘額變負
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.WAGE,
            from_account=player,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=6000, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    assert ledger.balance_of(player) == Money(raw=-1000, scale=TEST_MONEY_SCALE)

    # 負債狀態下主動買貨必被拒絕，且不留任何部分帳目
    before_count = len(ledger.entries)
    with pytest.raises(InsufficientFundsError):
        ledger.transfer_atomic(
            1,
            (
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=player,
                    to_account=city,
                    amount=Money(raw=100, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                ),
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=player,
                    to_account=gov,
                    amount=Money(raw=2, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                ),
            ),
        )
    assert len(ledger.entries) == before_count

    # 散商餘額 1000，若貨款 990 + 稅 20 = 1010，原子檢查應整批拒絕
    with pytest.raises(InsufficientFundsError):
        ledger.transfer_atomic(
            1,
            (
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=trader,
                    to_account=city,
                    amount=Money(raw=990, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                ),
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=trader,
                    to_account=gov,
                    amount=Money(raw=20, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                ),
            ),
        )
    assert ledger.balance_of(trader) == Money(raw=1000, scale=TEST_MONEY_SCALE)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_invalid_category_and_direction_rejected() -> None:
    ledger, city, gov, player, _ = _make_ledger()

    # 城市不得付貿易稅，且貿易稅不得收進城市錢包（只能進 GOV）
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=city,
                to_account=gov,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.PASSIVE,
            ),
        )
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=player,
                to_account=city,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        )

    # 居民付款只能從火星池到城市
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.RESIDENT_PAYMENT,
                from_account=player,
                to_account=city,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.PASSIVE,
            ),
        )

    # 未分類的轉移必須報錯
    bad_category: Any = "unclassified"
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            1,
            TransferSpec(
                category=bad_category,
                from_account=player,
                to_account=city,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        )

    # 非正金額必須報錯
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=player,
                to_account=city,
                amount=Money.zero(TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        )


def test_conservation_detects_tampered_balance() -> None:
    ledger, city, _, _, _ = _make_ledger()
    # 模擬非法竄改餘額（未經分類帳憑空增減金錢）
    ledger._balances[city] = Money(raw=999, scale=TEST_MONEY_SCALE)  # noqa: SLF001
    with pytest.raises(ConservationViolationError):
        ledger.verify_conservation()
