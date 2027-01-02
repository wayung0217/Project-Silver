"""測試錢包體系、火星池、分類帳五類流向與金錢守恆檢查器。"""

from __future__ import annotations

from fractions import Fraction
from typing import Any

import pytest

from silver_sim.construction import ConstructionRulesConfig, HousingZoneQuota
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import FleetRegistry, Ship, ShipTypeSpec
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ConservationViolationError,
    ExpenseNature,
    InsufficientFundsError,
    InvalidMoneyFlowError,
    Ledger,
    LedgerArchiveReport,
    MoneyFlowCategory,
    StaleLedgerCursorError,
    TransferSpec,
)
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.trader_ai import FleetExpansionConfig, TraderAIConfig, TrampTraderAI
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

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

    # 2b. G27A：散商 TRADER 比照玩家支付建築現金費（ACTIVE 餘額檢查，起始餘額 1000 raw）與收取住宅租金
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.CONSTRUCTION_COST,
            from_account=trader,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=600, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
            memo="trader_build_workshop",
        ),
    )
    assert ledger.balance_of(trader) == Money(raw=400, scale=TEST_MONEY_SCALE)
    with pytest.raises(InsufficientFundsError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.CONSTRUCTION_COST,
                from_account=trader,
                to_account=MARS_POOL_ACCOUNT,
                amount=Money(raw=500, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo="trader_insufficient",
            ),
        )
    assert ledger.balance_of(trader) == Money(raw=400, scale=TEST_MONEY_SCALE)
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=trader,
            amount=Money(raw=500, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
            memo="trader_housing_rent",
        ),
    )
    assert ledger.balance_of(trader) == Money(raw=900, scale=TEST_MONEY_SCALE)

    # 3. 禁止政府／火星池作為發起方，禁止非火星池作為接收方
    invalid_specs = (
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
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=trader,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=10, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    for bad in invalid_specs:
        with pytest.raises(InvalidMoneyFlowError):
            ledger.transfer(1, bad)

    rep_r1 = ledger.verify_conservation(round_index=1, full_replay=True)
    assert rep_r1.imbalance == Money.zero(TEST_MONEY_SCALE)
    rep_all = ledger.verify_conservation(full_replay=True)
    assert rep_all.imbalance == Money.zero(TEST_MONEY_SCALE)
    assert ledger.balance_of(MARS_POOL_ACCOUNT) == Money(raw=7600, scale=TEST_MONEY_SCALE)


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


def test_rolling_archive_segmented_replay_matches_unarchived_full_replay() -> None:
    """驗證方案 A2 分段獨立重播＋滾動封存與全量重播 100% 數學等價，且封存後篡改必被攔截。"""
    ref_ledger, ref_city, ref_gov, ref_player, ref_trader = _make_ledger()
    arch_ledger, arch_city, arch_gov, arch_player, arch_trader = _make_ledger()

    for ledger_obj, c, g, p, t in (
        (ref_ledger, ref_city, ref_gov, ref_player, ref_trader),
        (arch_ledger, arch_city, arch_gov, arch_player, arch_trader),
    ):
        ledger_obj.transfer_atomic(
            1,
            (
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=t,
                    to_account=c,
                    amount=Money(raw=400, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                    memo="buy_r1",
                ),
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=t,
                    to_account=g,
                    amount=Money(raw=8, scale=TEST_MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                    memo="tax_r1",
                ),
            ),
        )
        ledger_obj.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.RESIDENT_PAYMENT,
                from_account=MARS_POOL_ACCOUNT,
                to_account=c,
                amount=Money(raw=750, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.PASSIVE,
                memo="res_r1",
            ),
        )

    rep_r1: LedgerArchiveReport = arch_ledger.archive_entries(
        up_to_seq=2,
        prune_rounds_up_to=1,
    )
    assert rep_r1.archived_entries_delta == 2
    assert rep_r1.archived_entry_count_total == 2
    assert rep_r1.archived_round_count_delta == 0  # 第 1 回合仍有第 3 筆尚未封存，不可提前修剪回合帳
    assert rep_r1.segment_imbalance_raw == 0
    assert arch_ledger.verify_conservation(round_index=1, full_replay=False).imbalance.raw == 0

    rep_r1_tail = arch_ledger.archive_entries(prune_rounds_up_to=1)
    assert rep_r1_tail.archived_entries_delta == 1
    assert rep_r1_tail.archived_entry_count_total == 3
    assert rep_r1_tail.archived_round_count_delta == 1

    for ledger_obj, c, _g, p, t in (
        (ref_ledger, ref_city, ref_gov, ref_player, ref_trader),
        (arch_ledger, arch_city, arch_gov, arch_player, arch_trader),
    ):
        ledger_obj.transfer(
            2,
            TransferSpec(
                category=MoneyFlowCategory.CREW_WAGE,
                from_account=p,
                to_account=MARS_POOL_ACCOUNT,
                amount=Money(raw=250, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.PASSIVE,
                memo="crew_r2",
            ),
        )
        ledger_obj.transfer(
            3,
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=c,
                to_account=t,
                amount=Money(raw=320, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.PASSIVE,
                memo="sell_r3",
            ),
        )

    assert arch_ledger.archive_entries(up_to_seq=4, prune_rounds_up_to=2).archived_entries_delta == 1
    assert arch_ledger.total_entry_count == ref_ledger.total_entry_count == 5
    assert arch_ledger.archived_entry_count == 4
    assert len(arch_ledger.unarchived_entries) == 1

    ref_full = ref_ledger.verify_conservation(full_replay=True)
    arch_full = arch_ledger.verify_conservation(full_replay=True)
    assert arch_full == ref_full
    assert arch_full.imbalance == Money.zero(TEST_MONEY_SCALE)
    assert arch_ledger.verify_conservation(full_replay=False) == arch_full

    # 最後第 3 回合也封存後仍應 100% 一致
    arch_ledger.archive_entries(prune_rounds_up_to=3)
    assert arch_ledger.verify_conservation(full_replay=True) == ref_full
    for acct in ref_ledger.list_accounts():
        expected_delta = (
            ref_ledger.balance_of(acct).raw - ref_ledger.initial_balance_of(acct).raw
        )
        assert arch_ledger.archived_replay_net_delta_by_account[acct] == expected_delta

    # 封存後若餘額遭篡改，兩種檢查皆必攔截
    arch_ledger._balances[arch_city] = Money(raw=99999, scale=TEST_MONEY_SCALE)  # noqa: SLF001
    with pytest.raises(ConservationViolationError):
        arch_ledger.verify_conservation(full_replay=False)
    with pytest.raises(ConservationViolationError):
        arch_ledger.verify_conservation(full_replay=True)


def test_stale_ledger_cursor_and_archived_round_raise_explicit_error() -> None:
    """過期全域游標、對已封存帳本讀 .entries、或核對／補記已封存回合都必須立刻拋出 StaleLedgerCursorError。"""
    ledger, city, _gov, player, trader = _make_ledger()
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=trader,
            to_account=city,
            amount=Money(raw=100, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.ACTIVE,
        ),
    )
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=player,
            to_account=MARS_POOL_ACCOUNT,
            amount=Money(raw=50, scale=TEST_MONEY_SCALE),
            nature=ExpenseNature.PASSIVE,
        ),
    )

    # 先讀部分游標至 1，再部分封存 1 筆：cursor 0 必在呼叫瞬間（未迭代前）即拋例外
    assert len(list(ledger.iter_entries_since(0))) == 2
    ledger.archive_entries(up_to_seq=1)
    assert ledger.archived_entry_count == 1
    assert ledger.total_entry_count == 2

    with pytest.raises(StaleLedgerCursorError):
        _ = ledger.iter_entries_since(0)
    with pytest.raises(StaleLedgerCursorError):
        _ = ledger.entries
    with pytest.raises(StaleLedgerCursorError):
        ledger.archive_entries(up_to_seq=0)
    with pytest.raises(StaleLedgerCursorError):
        ledger.verify_conservation(round_index=1, full_replay=True)

    # 未封存尾段仍可從 exact archived_entry_count 游標無複製讀取
    tail = list(ledger.iter_entries_since(1))
    assert len(tail) == 1
    assert tail[0].entry_id == 2
    assert len(ledger.unarchived_entries) == 1

    # 封存整段並修剪第 1 回合後，查第 1 回合或往第 1 回合補記必須拋出 StaleLedgerCursorError
    ledger.archive_entries(prune_rounds_up_to=1)
    with pytest.raises(StaleLedgerCursorError):
        ledger.verify_conservation(round_index=1)
    with pytest.raises(StaleLedgerCursorError):
        ledger.assert_conservation(round_index=1)
    with pytest.raises(StaleLedgerCursorError):
        ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.RENT,
                from_account=MARS_POOL_ACCOUNT,
                to_account=city,
                amount=Money(raw=10, scale=TEST_MONEY_SCALE),
                nature=ExpenseNature.PASSIVE,
            ),
        )


def test_assert_conservation_matches_verify_conservation_and_detects_tampering() -> None:
    """驗證零配置 assert_conservation 與 verify_conservation 同等嚴格度，能攔截餘額與累計異動篡改。"""
    ledger, city, gov, _player, trader = _make_ledger()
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
    ledger.assert_conservation(round_index=1)
    ledger.assert_conservation()

    orig_wallet_net = ledger._wallet_net_raw  # noqa: SLF001
    ledger._wallet_net_raw = orig_wallet_net + 1  # noqa: SLF001
    with pytest.raises(ConservationViolationError):
        ledger.assert_conservation()
    ledger._wallet_net_raw = orig_wallet_net  # noqa: SLF001

    ledger._balances[city] = Money(raw=555, scale=TEST_MONEY_SCALE)  # noqa: SLF001
    with pytest.raises(ConservationViolationError):
        ledger.assert_conservation()


def _build_twin_trader_archive_world(
    *, review_interval_days: int
) -> tuple[MultiCityWorld, TrampTraderAI, AccountId]:
    qty_scale = 1000
    ticks_per_day = 24
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(12, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov_test")
    trader = AccountId(AccountType.TRADER, "tr_test")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(50000, TEST_MONEY_SCALE))

    base_prices = {"rice": Fraction(10, 1), "salt": Fraction(10, 1)}
    model = FiveBandPriceModel(
        {
            gid: GoodPriceProfile(
                base_price=bp,
                price_floor=Fraction(2, 1),
                price_ceiling=Fraction(40, 1),
                elasticity=Fraction(1, 1),
                band0_width_days=Fraction(3, 1),
                band1_width_days=Fraction(7, 1),
                band2_base_width_days=Fraction(10, 1),
                specialty_band2_multiplier=Fraction(2, 1),
                band2_half_swing_ratio=Fraction(5, 100),
                band1_swing_ratio=Fraction(25, 100),
            )
            for gid, bp in base_prices.items()
        }
    )
    city_cfg = CitySimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=qty_scale,
        trade_tax_rate=Fraction(2, 100),
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption={
            ResidentClass.POOR: {
                "rice": Fraction(1, 2),
                "salt": Fraction(1, 10),
            }
        },
        necessity_shortage_penalties={
            ResidentClass.POOR: {
                "rice": Fraction(2, 1),
                "salt": Fraction(1, 1),
            }
        },
        consumer_good_bonuses={},
        wages_by_class={
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(1, 1),
            ResidentClass.ELITE: Fraction(1, 1),
        },
        rents_by_class={
            ResidentClass.POOR: Fraction(1, 2),
            ResidentClass.MIDDLE: Fraction(1, 2),
            ResidentClass.ELITE: Fraction(1, 2),
            ResidentClass.RICH: Fraction(1, 2),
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
            migration_speed_per_point=Fraction(0, 1),
            unemployed_poor_migration_threshold=10,
            leave_speed_per_point=Fraction(1, 100),
            rich_demote_speed_per_point=Fraction(1, 100),
            poor_floor_vacancy_ratio=Fraction(50, 100),
        ),
    )
    const_rules = ConstructionRulesConfig(
        city_safety_reserve_days=Fraction(5, 1),
        buy_order_price_multiplier=Fraction(120, 100),
        player_safety_reserve_days=Fraction(0, 1),
        city_wallet_gate_enabled=False,
    )

    cities: dict[str, SingleCitySimulation] = {}
    for pid, rice_stock, salt_stock, out_good in (
        ("port_a", 2500, 20, "rice"),
        ("port_b", 20, 1500, "salt"),
    ):
        c_acct = AccountId(AccountType.CITY, pid)
        ledger.register_account(c_acct, Money.from_whole(10000, TEST_MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=qty_scale, money_scale=TEST_MONEY_SCALE)
        wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, pid, pid))
        wh.initialize_cold_start(
            "rice",
            Quantity.from_whole(rice_stock, qty_scale),
            Money.from_whole(10, TEST_MONEY_SCALE),
        )
        wh.initialize_cold_start(
            "salt",
            Quantity.from_whole(salt_stock, qty_scale),
            Money.from_whole(10, TEST_MONEY_SCALE),
        )
        cities[pid] = SingleCitySimulation(
            city_id=pid,
            config=city_cfg,
            price_model=model,
            tracked_goods=("rice", "salt"),
            specialty_goods=frozenset({out_good}),
            initial_populations={ResidentClass.POOR: 100},
            initial_satisfactions={ResidentClass.POOR: Fraction(70, 1)},
            housing_buildings=(HousingBuildingSpec(f"h_{pid}", c_acct, 120, 100),),
            workshops=(
                WorkshopState(
                    workshop_id=f"ws_{pid}",
                    owner_account=c_acct,
                    warehouse_id=wh.warehouse_id,
                    worker_class=ResidentClass.POOR,
                    active_workers=20,
                    max_workers=20,
                    is_mothballed=False,
                    output_good_id=out_good,
                    full_output_qty=Quantity.from_whole(100, qty_scale),
                    full_input_demands=(),
                ),
            ),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
            housing_zone_quota=HousingZoneQuota(
                inner_core_score=100,
                city_outer_score=60,
                suburb_score=40,
                inner_core_bed_capacity=200,
                city_outer_bed_capacity=200,
                initial_inner_used_beds=120,
                initial_outer_used_beds=0,
            ),
            construction_rules=const_rules,
        )

    ship_spec = ShipTypeSpec(
        ship_type_id="niaochuan",
        speed_cells_per_tick=Fraction(3, 1),
        cargo_capacity=Fraction(100, 1),
        crew_wage_per_day=Fraction(10, 1),
    )
    fleets = FleetRegistry(qty_scale=qty_scale, money_scale=TEST_MONEY_SCALE)
    fleets.create_fleet(
        "fl_test",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("ship_1", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(
        config=TraderAIConfig(
            min_dispatch_profit=Fraction(1, 1),
            min_dispatch_roi=Fraction(1, 100),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(5, 100),
            min_discount_floor_ratio=Fraction(50, 100),
            max_cargo_hops=3,
            max_cargo_hold_ticks=336,
            fleet_expansion=FleetExpansionConfig(
                enabled=True,
                review_interval_days=review_interval_days,
                min_recent_trade_load_ratio=Fraction(10, 100),
                max_ships_per_fleet=4,
                cash_reserve_after_purchase=Fraction(1000, 1),
                ship_purchase_cost_by_type={"niaochuan": Fraction(1000, 1)},
                max_new_ships_per_trader_per_review=1,
                min_trips_since_last_expansion=1,
                require_positive_recent_operating_profit=True,
            ),
        )
    )
    world = MultiCityWorld(
        config=WorldSimulationConfig(
            money_scale=TEST_MONEY_SCALE,
            qty_scale=qty_scale,
            ticks_per_day=ticks_per_day,
            port_min_stay_ticks=1,
            min_voyage_ticks=1,
            default_good_cargo_space=Fraction(1, 1),
        ),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    return world, ai, trader


def test_trader_ai_daily_cursor_drain_with_daily_ledger_archiving() -> None:
    """每日執行滾動封存（含第 5/10 天觸發擴編買船轉帳當日與翌日）與未封存對照組必須零差異。"""
    w_ref, ai_ref, trader_ref = _build_twin_trader_archive_world(review_interval_days=5)
    w_arch, ai_arch, trader_arch = _build_twin_trader_archive_world(review_interval_days=5)

    for day_idx in range(1, 13):
        rep_ref = w_ref.advance_day()
        rep_arch = w_arch.advance_day()
        assert rep_arch.day_index == rep_ref.day_index == day_idx
        w_arch.ledger.archive_entries(prune_rounds_up_to=day_idx)

    # 確實觸發過擴編購船且游標無任何過期異常
    assert len(w_arch.fleet_registry.get_fleet("fl_test").ships) > 1
    assert ai_arch.telemetry == ai_ref.telemetry
    assert w_arch.ledger.balance_of(trader_arch) == w_ref.ledger.balance_of(trader_ref)
    assert w_arch.ledger.total_entry_count == w_ref.ledger.total_entry_count
    assert w_arch.ledger.verify_conservation(full_replay=True) == w_ref.ledger.verify_conservation(
        full_replay=True
    )

