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
    ledger, city, gov, player, trader = _make_ledger()

    # 城市不得付貿易稅，且貿易稅不得收進火星池或交易者錢包（只允許進 GOV 與 CITY）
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
                to_account=MARS_POOL_ACCOUNT,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        )
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=player,
                to_account=trader,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        )

    # 支援貿易稅同時分拆入帳至 GOV 與 CITY 且維持金錢守恆
    ledger.transfer_atomic(
        1,
        (
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=player,
                to_account=city,
                amount=Money(raw=6, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo="tax_city_split",
            ),
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=player,
                to_account=gov,
                amount=Money(raw=14, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo="tax_gov_split",
            ),
        ),
    )
    assert ledger.balance_of(city) == Money(raw=6, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(gov) == Money(raw=14, scale=TEST_MONEY_SCALE)
    assert ledger.verify_conservation(round_index=1, full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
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


def test_crew_wage_category_allows_passive_debt_and_rejects_invalid_directions() -> None:
    ledger, city, gov, player, trader = _make_ledger()

    # 玩家與散商支付船員日薪給火星池（被動支出允許餘額變負）
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=player,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=6500, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="player_crew",
        ),
    )
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=trader,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=2500, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="trader_crew",
        ),
    )
    assert ledger.balance_of(player) == Money(raw=-1500, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(trader) == Money(raw=-1500, scale=TEST_MONEY_SCALE)
    assert ledger.balance_of(MARS_POOL_ACCOUNT) == Money(raw=9000, scale=TEST_MONEY_SCALE)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)

    # 城市、政府、火星池不得作為 CREW_WAGE 發起方，非火星池不得作為接收方
    invalid_specs = (
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=city,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=gov,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=MARS_POOL_ACCOUNT,
            to_account=player,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=player,
            to_account=city,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    for bad in invalid_specs:
        with pytest.raises(InvalidMoneyFlowError):
            ledger.transfer(1, bad)


def test_trader_allow_negative_buy_switch_and_min_balance_trough() -> None:
    # 預設關閉：散商主動買貨不可透支
    ledger_strict = Ledger(money_scale=TEST_MONEY_SCALE)
    assert ledger_strict.trader_allow_negative_buy is False
    city = AccountId(AccountType.CITY, "city_a")
    gov = AccountId(AccountType.GOV, "gov_a")
    player = AccountId(AccountType.PLAYER, "player_1")
    trader = AccountId(AccountType.TRADER, "trader_1")
    ledger_strict.register_account(city, Money.zero(TEST_MONEY_SCALE))
    ledger_strict.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger_strict.register_account(player, Money.zero(TEST_MONEY_SCALE))
    ledger_strict.register_account(trader, Money.zero(TEST_MONEY_SCALE))

    with pytest.raises(InsufficientFundsError):
        ledger_strict.transfer_atomic(
            1,
            (
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=trader,
                    to_account=city,
                    amount=Money(raw=500, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                ),
            ),
        )
    assert ledger_strict.min_balance_of(trader) == Money.zero(TEST_MONEY_SCALE)

    # 開啟測試開關：散商主動買貨＋稅允許透支，且持續記錄最低谷；玩家仍嚴格禁止透支
    ledger_diag = Ledger(money_scale=TEST_MONEY_SCALE, trader_allow_negative_buy=True)
    assert ledger_diag.trader_allow_negative_buy is True
    ledger_diag.register_account(city, Money.zero(TEST_MONEY_SCALE))
    ledger_diag.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger_diag.register_account(player, Money.zero(TEST_MONEY_SCALE))
    ledger_diag.register_account(trader, Money(raw=100, scale=TEST_MONEY_SCALE))

    ledger_diag.transfer_atomic(
        1,
        (
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=trader,
                to_account=city,
                amount=Money(raw=500, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=trader,
                to_account=gov,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        ),
    )
    assert ledger_diag.balance_of(trader) == Money(raw=-410, scale=TEST_MONEY_SCALE)
    assert ledger_diag.min_balance_of(trader) == Money(raw=-410, scale=TEST_MONEY_SCALE)

    # 後續回補收入後餘額轉正，但 min_balance_of 仍忠實保留曾經達到的最低谷 -410
    ledger_diag.transfer(
        2,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city,
            to_account=trader,
            amount=Money(raw=1000, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    assert ledger_diag.balance_of(trader) == Money(raw=590, scale=TEST_MONEY_SCALE)
    assert ledger_diag.min_balance_of(trader) == Money(raw=-410, scale=TEST_MONEY_SCALE)

    # 玩家即使在此診斷帳本中仍不允許主動透支
    with pytest.raises(InsufficientFundsError):
        ledger_diag.transfer_atomic(
            2,
            (
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=player,
                    to_account=city,
                    amount=Money(raw=100, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                ),
            ),
        )
    assert ledger_diag.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_conservation_incremental_matches_full_replay_and_detects_tampering() -> None:
    ledger, city, gov, player, trader = _make_ledger()
    ledger.transfer_atomic(
        1,
        (
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=trader,
                to_account=city,
                amount=Money(raw=300, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
            TransferSpec(
                category=MoneyFlowCategory.TRADE_TAX,
                from_account=trader,
                to_account=gov,
                amount=Money(raw=6, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        ),
    )
    ledger.transfer(
        2,
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=player,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=250, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )

    assert ledger.verify_conservation(round_index=1, full_replay=False) == ledger.verify_conservation(
        round_index=1, full_replay=True
    )
    assert ledger.verify_conservation(round_index=2, full_replay=False) == ledger.verify_conservation(
        round_index=2, full_replay=True
    )
    assert ledger.verify_conservation(full_replay=False) == ledger.verify_conservation(
        full_replay=True
    )

    # 篡改帳戶餘額時，兩種模式皆須抓出異常
    ledger._balances[city] = Money(raw=12345, scale=TEST_MONEY_SCALE)  # noqa: SLF001
    with pytest.raises(ConservationViolationError):
        ledger.verify_conservation(full_replay=False)
    with pytest.raises(ConservationViolationError):
        ledger.verify_conservation(full_replay=True)


def test_construction_cost_category_and_directions() -> None:
    ledger, city, gov, player, trader = _make_ledger()

    # 1. 城市支付建築現金費給火星池（PASSIVE 允許城市錢包變負）
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=city,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=3000, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="city_build_house",
        ),
    )
    assert ledger.balance_of(city) == Money(raw=-3000, scale=TEST_MONEY_SCALE)

    # 2. 玩家支付建築現金費給火星池（ACTIVE 須有足夠餘額，餘額不足必拒絕）
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=player,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=4500, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="player_build_workshop",
        ),
    )
    assert ledger.balance_of(player) == Money(raw=500, scale=TEST_MONEY_SCALE)

    with pytest.raises(InsufficientFundsError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.CONSTRUCTION_COST,
                from_account=player,
                to_account=MARS_POOL_ACCOUNT,
                amount=Money(raw=600, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo="player_insufficient",
            ),
        )
    assert ledger.balance_of(player) == Money(raw=500, scale=TEST_MONEY_SCALE)

    # 3. 禁止散商／政府／火星池作為發起方，禁止非火星池作為接收方
    invalid_specs = (
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=trader,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=gov,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=MARS_POOL_ACCOUNT,
            to_account=city,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=city,
            to_account=gov,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=player,
            to_account=city,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=player,
            to_account=trader,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
    )
    for bad in invalid_specs:
        with pytest.raises(InvalidMoneyFlowError):
            ledger.transfer(1, bad)

    rep_r1 = ledger.verify_conservation(round_index=1, full_replay=True)
    assert rep_r1.imbalance == Money.zero(TEST_MONEY_SCALE)
    rep_all = ledger.verify_conservation(full_replay=True)
    assert rep_all.imbalance == Money.zero(TEST_MONEY_SCALE)
    assert ledger.balance_of(MARS_POOL_ACCOUNT) == Money(raw=7500, scale=TEST_MONEY_SCALE)


def test_ship_purchase_money_flow_and_active_balance_check() -> None:
    """驗證 L3B-v6 第 8 類金錢流 SHIP_PURCHASE（玩家／散商 -> 火星池）之主動餘額檢查與禁則。"""
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city = AccountId(AccountType.CITY, "guangzhou")
    gov = AccountId(AccountType.GOV, "gov_ming")
    player = AccountId(AccountType.PLAYER, "p1")
    trader = AccountId(AccountType.TRADER, "tr1")

    ledger.register_account(city, Money.from_whole(1000, TEST_MONEY_SCALE))
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player, Money.from_whole(5000, TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(4000, TEST_MONEY_SCALE))

    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.SHIP_PURCHASE,
            from_account=trader,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money.from_whole(3500, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="trader_add_small_junk",
        ),
    )
    assert ledger.balance_of(trader) == Money.from_whole(500, TEST_MONEY_SCALE)

    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.SHIP_PURCHASE,
            from_account=player,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money.from_whole(3500, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="player_add_small_junk",
        ),
    )
    assert ledger.balance_of(player) == Money.from_whole(1500, TEST_MONEY_SCALE)

    with pytest.raises(InsufficientFundsError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.SHIP_PURCHASE,
                from_account=trader,
                to_account=MARS_POOL_ACCOUNT,
                amount=Money.from_whole(600, TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo="trader_insufficient_for_ship",
            ),
        )

    invalid_specs = (
        TransferSpec(
            category=MoneyFlowCategory.SHIP_PURCHASE,
            from_account=city,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money.from_whole(100, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.SHIP_PURCHASE,
            from_account=gov,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money.from_whole(100, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.SHIP_PURCHASE,
            from_account=trader,
            to_account=city,
            amount=Money.from_whole(100, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
    )
    for bad in invalid_specs:
        with pytest.raises(InvalidMoneyFlowError):
            ledger.transfer(1, bad)

    assert ledger.verify_conservation(round_index=1, full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )
    assert ledger.balance_of(MARS_POOL_ACCOUNT) == Money.from_whole(7000, TEST_MONEY_SCALE)


def test_ship_repair_dockyard_wallet_and_validation() -> None:
    """驗證 L4B 獨立船塢錢包（DOCKYARD）與 SHIP_REPAIR 分類帳方向、主動/掛帳模式及全帳守恆。"""
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city = AccountId(AccountType.CITY, "guangzhou")
    gov = AccountId(AccountType.GOV, "gov_ming")
    player = AccountId(AccountType.PLAYER, "player_1")
    trader = AccountId(AccountType.TRADER, "tr_1")
    dockyard = AccountId(AccountType.DOCKYARD, "world_dockyard")

    ledger.register_account(city, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player, Money.from_whole(1000, TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(150, TEST_MONEY_SCALE))
    ledger.register_account(dockyard, Money.zero(TEST_MONEY_SCALE))

    # 1. 常規主動修船費：交易者 -> 獨立船塢錢包（100% 收款），支援分帳
    ledger.transfer_atomic(
        1,
        (
            TransferSpec(
                category=MoneyFlowCategory.SHIP_REPAIR,
                from_account=player,
                to_account=dockyard,
                amount=Money.from_whole(400, TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo="player_manual_repair",
            ),
            TransferSpec(
                category=MoneyFlowCategory.SHIP_REPAIR,
                from_account=player,
                to_account=city,
                amount=Money.from_whole(50, TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo="optional_city_dock_split",
            ),
        ),
    )
    assert ledger.balance_of(player) == Money.from_whole(550, TEST_MONEY_SCALE)
    assert ledger.balance_of(dockyard) == Money.from_whole(400, TEST_MONEY_SCALE)
    assert ledger.balance_of(city) == Money.from_whole(50, TEST_MONEY_SCALE)

    # 2. ACTIVE 修船超出餘額必須被拒；紅線急救使用 PASSIVE 允許掛帳
    with pytest.raises(InsufficientFundsError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.SHIP_REPAIR,
                from_account=trader,
                to_account=dockyard,
                amount=Money.from_whole(250, TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
            ),
        )
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.SHIP_REPAIR,
            from_account=trader,
            to_account=dockyard,
            amount=Money.from_whole(250, TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="emergency_credit_repair",
        ),
    )
    assert ledger.balance_of(trader) == Money.from_whole(-100, TEST_MONEY_SCALE)
    assert ledger.balance_of(dockyard) == Money.from_whole(650, TEST_MONEY_SCALE)

    # 3. 禁止獨立船塢錢包主動付款或城市收受以外的違法方向
    bad_specs = (
        TransferSpec(
            category=MoneyFlowCategory.SHIP_REPAIR,
            from_account=dockyard,
            to_account=trader,
            amount=Money.from_whole(10, TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.SHIP_REPAIR,
            from_account=trader,
            to_account=trader,
            amount=Money.from_whole(10, TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
        TransferSpec(
            category=MoneyFlowCategory.SHIP_REPAIR,
            from_account=city,
            to_account=dockyard,
            amount=Money.from_whole(10, TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    for bad in bad_specs:
        with pytest.raises(InvalidMoneyFlowError):
            ledger.transfer(1, bad)

    # 4. 獨立船塢錢包嚴格納入每日＋全帳金錢守恆核對
    report = ledger.verify_conservation(round_index=1, full_replay=True)
    assert report.imbalance == Money.zero(TEST_MONEY_SCALE)

