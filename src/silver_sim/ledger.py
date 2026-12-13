"""錢包體系、火星池、分類帳與金錢守恆檢查器。

規格依據：
- docs/design/economy_v9.md §4.1（錢包與火星池、被動負債與主動餘額檢查、散商透支診斷開關）
- docs/design/economy_v9.md §4.2（七大金錢流分類，不得有未分類轉移）
- docs/design/economy_v9.md §4.5（所有錢包淨變動 + 火星池淨變動 = 0）
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum

from silver_sim.fixed_point import Money


class AccountType(str, Enum):
    """帳戶類型（對應 economy_v14.md §4.1）。"""

    CITY = "city"
    CITY_TREASURY = "city_treasury"
    GOV = "gov"
    PLAYER = "player"
    TRADER = "trader"
    DOCKYARD = "dockyard"
    LIGHTERAGE = "lighterage"
    MARS_POOL = "mars_pool"


@dataclass(frozen=True, order=True)
class AccountId:
    """具確定性排序的帳戶識別碼。"""

    account_type: AccountType
    entity_id: str

    def __post_init__(self) -> None:
        if not self.entity_id:
            raise ValueError("AccountId.entity_id must be non-empty")


MARS_POOL_ACCOUNT = AccountId(AccountType.MARS_POOL, "MARS_POOL")


class MoneyFlowCategory(str, Enum):
    """economy_v14.md §4.2 定義的金錢流分類。"""

    RESIDENT_PAYMENT = "resident_payment"  # 居民消費付款：火星池 -> 城市錢包
    WAGE = "wage"  # 工資：工坊業主錢包（城市／玩家／散商） -> 火星池
    RENT = "rent"  # 租金：火星池 -> 住宅業主錢包（城市／玩家）
    MARKET_TRADE = "market_trade"  # 市場買賣（含泛用臨時收購單與船塢直購建材）：買方錢包 -> 賣方錢包
    TRADE_TAX = "trade_tax"  # 貿易稅：交易對手錢包（玩家／散商） -> 政府／城市／市政金庫錢包
    CREW_WAGE = "crew_wage"  # 船員日薪：船隊業主錢包（玩家／散商） -> 火星池
    CONSTRUCTION_COST = "construction_cost"  # 建築現金費：建築業主錢包（城市／市政／玩家） -> 火星池
    SHIP_PURCHASE = "ship_purchase"  # 購船／船塢動態造船訂金、未啟用軍械外包費與開工前退款
    SHIP_REPAIR = "ship_repair"  # 船塢維修費：船隊業主錢包（玩家／散商） -> 船塢業主／分流帳戶（預設 100% 歸 DOCKYARD）
    HARBOR_LIGHTERAGE = "harbor_lighterage"  # 淺港駁船費：船隊業主錢包（玩家／散商） -> 駁船專戶／分流帳戶（預設 100% 歸 LIGHTERAGE）


class ExpenseNature(str, Enum):
    """支出性質（對應 economy_v9.md §4.1）。"""

    PASSIVE = "passive"  # 被動支出（如工資、船員日薪、賣出時扣稅、船塢購料／退款／外包、城市主動擴建〔未開閘門〕）：允許變負
    ACTIVE = "active"  # 主動支出（如向市場買貨、買入稅、玩家／散商造船訂金與玩家主動建築現金費）：受主動餘額規則約束


class InvalidMoneyFlowError(ValueError):
    """金錢流違反 economy_v9.md §4.2 分類或方向規則。"""


class InsufficientFundsError(ValueError):
    """玩家或散商進行主動支出時餘額不足。"""


class ConservationViolationError(RuntimeError):
    """違反 economy_v9.md §4.5 金錢守恆定律。"""


@dataclass(frozen=True)
class TransferSpec:
    """單筆轉帳規格（供單筆或原子批次轉帳使用）。"""

    category: MoneyFlowCategory
    from_account: AccountId
    to_account: AccountId
    amount: Money
    nature: ExpenseNature
    memo: str = ""


@dataclass(frozen=True)
class LedgerEntry:
    """不可變分類帳條目。"""

    entry_id: int
    round_index: int
    category: MoneyFlowCategory
    from_account: AccountId
    to_account: AccountId
    amount: Money
    nature: ExpenseNature
    memo: str


@dataclass(frozen=True)
class ConservationReport:
    """從分類帳推算出的金錢守恆報告。"""

    round_index: int | None
    wallet_net_sum: Money
    mars_pool_net: Money
    imbalance: Money
    entry_count: int
    per_account_deltas: tuple[tuple[AccountId, Money], ...]


_ALLOWED_FLOWS: dict[
    MoneyFlowCategory, tuple[frozenset[AccountType], frozenset[AccountType]]
] = {
    MoneyFlowCategory.RESIDENT_PAYMENT: (
        frozenset({AccountType.MARS_POOL}),
        frozenset({AccountType.CITY}),
    ),
    MoneyFlowCategory.WAGE: (
        frozenset({AccountType.CITY, AccountType.PLAYER, AccountType.TRADER}),
        frozenset({AccountType.MARS_POOL}),
    ),
    MoneyFlowCategory.RENT: (
        frozenset({AccountType.MARS_POOL}),
        frozenset({AccountType.CITY, AccountType.PLAYER}),
    ),
    MoneyFlowCategory.MARKET_TRADE: (
        frozenset(
            {
                AccountType.CITY,
                AccountType.CITY_TREASURY,
                AccountType.PLAYER,
                AccountType.TRADER,
                AccountType.DOCKYARD,
            }
        ),
        frozenset({AccountType.CITY, AccountType.PLAYER, AccountType.TRADER}),
    ),
    MoneyFlowCategory.TRADE_TAX: (
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
        frozenset({AccountType.GOV, AccountType.CITY, AccountType.CITY_TREASURY}),
    ),
    MoneyFlowCategory.CREW_WAGE: (
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
        frozenset({AccountType.MARS_POOL}),
    ),
    MoneyFlowCategory.CONSTRUCTION_COST: (
        frozenset({AccountType.CITY, AccountType.CITY_TREASURY, AccountType.PLAYER}),
        frozenset({AccountType.MARS_POOL}),
    ),
    MoneyFlowCategory.SHIP_PURCHASE: (
        frozenset({AccountType.PLAYER, AccountType.TRADER, AccountType.DOCKYARD}),
        frozenset(
            {
                AccountType.MARS_POOL,
                AccountType.DOCKYARD,
                AccountType.CITY,
                AccountType.CITY_TREASURY,
                AccountType.GOV,
                AccountType.PLAYER,
            }
        ),
    ),
    MoneyFlowCategory.SHIP_REPAIR: (
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
        frozenset(
            {
                AccountType.DOCKYARD,
                AccountType.CITY,
                AccountType.CITY_TREASURY,
                AccountType.GOV,
                AccountType.PLAYER,
                AccountType.MARS_POOL,
            }
        ),
    ),
    MoneyFlowCategory.HARBOR_LIGHTERAGE: (
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
        frozenset(
            {
                AccountType.LIGHTERAGE,
                AccountType.CITY,
                AccountType.CITY_TREASURY,
                AccountType.GOV,
                AccountType.MARS_POOL,
            }
        ),
    ),
}


def _validate_flow_rule(spec: TransferSpec) -> None:
    if not isinstance(spec.category, MoneyFlowCategory):
        raise InvalidMoneyFlowError(
            f"Unclassified transfer category: {spec.category!r}"
        )
    if spec.from_account == spec.to_account:
        raise InvalidMoneyFlowError(
            f"Self-transfer is not allowed: {spec.from_account}"
        )
    if spec.amount.raw <= 0:
        raise InvalidMoneyFlowError(
            f"Transfer amount must be positive, got raw={spec.amount.raw}"
        )
    allowed_from, allowed_to = _ALLOWED_FLOWS[spec.category]
    if spec.from_account.account_type not in allowed_from:
        raise InvalidMoneyFlowError(
            f"Category {spec.category.value} does not allow sender type "
            f"{spec.from_account.account_type.value}"
        )
    if spec.to_account.account_type not in allowed_to:
        raise InvalidMoneyFlowError(
            f"Category {spec.category.value} does not allow receiver type "
            f"{spec.to_account.account_type.value}"
        )
    if (
        spec.category is MoneyFlowCategory.SHIP_PURCHASE
        and spec.from_account.account_type in (AccountType.PLAYER, AccountType.TRADER)
        and spec.to_account.account_type
        not in (AccountType.MARS_POOL, AccountType.DOCKYARD)
    ):
        raise InvalidMoneyFlowError(
            f"SHIP_PURCHASE from {spec.from_account.account_type.value} only allows "
            f"MARS_POOL or DOCKYARD receiver, got {spec.to_account.account_type.value}"
        )
    if (
        spec.category is MoneyFlowCategory.SHIP_PURCHASE
        and spec.from_account.account_type is AccountType.DOCKYARD
        and spec.to_account.account_type
        not in (
            AccountType.MARS_POOL,
            AccountType.CITY,
            AccountType.CITY_TREASURY,
            AccountType.GOV,
            AccountType.PLAYER,
        )
    ):
        raise InvalidMoneyFlowError(
            f"SHIP_PURCHASE from dockyard does not allow receiver type "
            f"{spec.to_account.account_type.value}"
        )


class Ledger:
    """集中式分類帳與錢包餘額管理。

    所有金錢移動必須經由本類別記帳，確保每筆帳目皆屬 §4.2 七類之一，
    且金錢守恆可隨時直接由分類帳推算驗證。
    """

    def __init__(
        self, money_scale: int, *, trader_allow_negative_buy: bool = False
    ) -> None:
        if money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {money_scale}")
        self._money_scale = money_scale
        self._trader_allow_negative_buy = trader_allow_negative_buy
        self._initial_balances: dict[AccountId, Money] = {}
        self._balances: dict[AccountId, Money] = {}
        self._min_balances: dict[AccountId, Money] = {}
        self._cumulative_deltas_raw: dict[AccountId, int] = {}
        self._round_deltas_raw: dict[int, dict[AccountId, int]] = {}
        self._round_entry_counts: dict[int, int] = {}
        self._sorted_accounts: tuple[AccountId, ...] = ()
        self._entries: list[LedgerEntry] = []
        self._next_entry_id = 1
        # 自動註冊全世界唯一的火星池
        self.register_account(MARS_POOL_ACCOUNT, Money.zero(money_scale))

    @property
    def money_scale(self) -> int:
        return self._money_scale

    @property
    def trader_allow_negative_buy(self) -> bool:
        return self._trader_allow_negative_buy

    @property
    def entries(self) -> tuple[LedgerEntry, ...]:
        return tuple(self._entries)

    def register_account(
        self, account_id: AccountId, initial_balance: Money | None = None
    ) -> None:
        """註冊錢包帳戶並設定期初餘額。"""
        if account_id in self._balances:
            raise ValueError(f"Account already registered: {account_id}")
        if (
            account_id.account_type is AccountType.MARS_POOL
            and account_id != MARS_POOL_ACCOUNT
        ):
            raise ValueError("Only the single global MARS_POOL_ACCOUNT is allowed")
        bal = (
            Money.zero(self._money_scale)
            if initial_balance is None
            else initial_balance
        )
        if bal.scale != self._money_scale:
            raise ValueError(
                f"Initial balance scale {bal.scale} != ledger scale {self._money_scale}"
            )
        self._initial_balances[account_id] = bal
        self._balances[account_id] = bal
        self._min_balances[account_id] = bal
        self._cumulative_deltas_raw[account_id] = 0
        self._sorted_accounts = tuple(sorted(self._balances.keys()))

    def balance_of(self, account_id: AccountId) -> Money:
        if account_id not in self._balances:
            raise KeyError(f"Unregistered account: {account_id}")
        return self._balances[account_id]

    def initial_balance_of(self, account_id: AccountId) -> Money:
        """查詢該帳戶註冊時之開局初始餘額（供保留盈餘擴編護欄檢核）。"""
        if account_id not in self._initial_balances:
            raise KeyError(f"Unregistered account: {account_id}")
        return self._initial_balances[account_id]

    def min_balance_of(self, account_id: AccountId) -> Money:
        """查詢該帳戶自註冊以來（原子批次結清後）曾經達到的最低谷餘額。"""
        if account_id not in self._min_balances:
            raise KeyError(f"Unregistered account: {account_id}")
        return self._min_balances[account_id]

    def list_accounts(self) -> tuple[AccountId, ...]:
        """依 AccountId 確定性順序回傳所有已註冊帳戶。"""
        return self._sorted_accounts

    def transfer(self, round_index: int, spec: TransferSpec) -> LedgerEntry:
        """執行單筆分類帳轉帳。"""
        created = self.transfer_atomic(round_index, (spec,))
        return created[0]

    def transfer_atomic(
        self, round_index: int, specs: tuple[TransferSpec, ...]
    ) -> tuple[LedgerEntry, ...]:
        """以原子方式驗證並提交一組轉帳（例如買入貨款＋買入貿易稅）。

        若任一筆違反流向規則或受約束帳戶主動支出餘額不足，整批拒絕且不改動任何狀態。
        """
        if round_index < 0:
            raise ValueError(f"round_index must be >= 0, got {round_index}")
        if not specs:
            return ()

        # 1. 驗證所有條目合法性、幣制精度與帳戶存在性
        for spec in specs:
            _validate_flow_rule(spec)
            if spec.amount.scale != self._money_scale:
                raise ValueError(
                    f"Amount scale {spec.amount.scale} != ledger scale {self._money_scale}"
                )
            if spec.from_account not in self._balances:
                raise KeyError(f"Unregistered sender account: {spec.from_account}")
            if spec.to_account not in self._balances:
                raise KeyError(f"Unregistered receiver account: {spec.to_account}")

        # 2. 驗證受主動支出餘額規則約束之帳戶總額不超過其當前餘額
        checked_active_types: tuple[AccountType, ...] = (
            (AccountType.PLAYER,)
            if self._trader_allow_negative_buy
            else (AccountType.PLAYER, AccountType.TRADER)
        )
        active_outflows: dict[AccountId, Money] = {}
        for spec in specs:
            if (
                spec.nature is ExpenseNature.ACTIVE
                and spec.from_account.account_type in checked_active_types
            ):
                prev = active_outflows.get(
                    spec.from_account, Money.zero(self._money_scale)
                )
                active_outflows[spec.from_account] = prev + spec.amount

        for acct in sorted(active_outflows.keys()):
            required = active_outflows[acct]
            available = self._balances[acct]
            if available < required:
                raise InsufficientFundsError(
                    f"Account {acct} has insufficient funds for active expense: "
                    f"available_raw={available.raw}, required_raw={required.raw}"
                )

        # 3. 全部驗證通過後，正式入帳、更新餘額、累加 O(A) 變動帳本並刷新最低谷餘額
        committed: list[LedgerEntry] = []
        touched_accounts: set[AccountId] = set()
        round_deltas = self._round_deltas_raw.setdefault(round_index, {})
        for spec in specs:
            entry = LedgerEntry(
                entry_id=self._next_entry_id,
                round_index=round_index,
                category=spec.category,
                from_account=spec.from_account,
                to_account=spec.to_account,
                amount=spec.amount,
                nature=spec.nature,
                memo=spec.memo,
            )
            self._next_entry_id += 1
            self._entries.append(entry)
            amt_raw = spec.amount.raw
            self._balances[spec.from_account] = (
                self._balances[spec.from_account] - spec.amount
            )
            self._balances[spec.to_account] = (
                self._balances[spec.to_account] + spec.amount
            )
            self._cumulative_deltas_raw[spec.from_account] -= amt_raw
            self._cumulative_deltas_raw[spec.to_account] += amt_raw
            round_deltas[spec.from_account] = (
                round_deltas.get(spec.from_account, 0) - amt_raw
            )
            round_deltas[spec.to_account] = (
                round_deltas.get(spec.to_account, 0) + amt_raw
            )
            self._round_entry_counts[round_index] = (
                self._round_entry_counts.get(round_index, 0) + 1
            )
            touched_accounts.add(spec.from_account)
            touched_accounts.add(spec.to_account)
            committed.append(entry)

        for acct in touched_accounts:
            if self._balances[acct] < self._min_balances[acct]:
                self._min_balances[acct] = self._balances[acct]

        return tuple(committed)

    def verify_conservation(
        self, round_index: int | None = None, *, full_replay: bool = False
    ) -> ConservationReport:
        """驗證金錢守恆：所有錢包淨變動 + 火星池淨變動 = 0。

        預設採 O(帳戶數) 增量核對（搭配全帳餘額對帳）；若 `full_replay=True`
        則額外從頭重播所有分類帳條目比對是否與增量帳完全一致。
        """
        zero = Money.zero(self._money_scale)
        accounts = self.list_accounts()

        if round_index is None:
            raw_deltas: dict[AccountId, int] = {
                acct: self._cumulative_deltas_raw[acct] for acct in accounts
            }
            matched_count = len(self._entries)
        else:
            rd = self._round_deltas_raw.get(round_index, {})
            raw_deltas = {acct: rd.get(acct, 0) for acct in accounts}
            matched_count = self._round_entry_counts.get(round_index, 0)

        if full_replay:
            replay_deltas: dict[AccountId, int] = {acct: 0 for acct in accounts}
            replay_count = 0
            for entry in self._entries:
                if round_index is not None and entry.round_index != round_index:
                    continue
                replay_count += 1
                replay_deltas[entry.from_account] -= entry.amount.raw
                replay_deltas[entry.to_account] += entry.amount.raw
            if replay_count != matched_count or replay_deltas != raw_deltas:
                raise ConservationViolationError(
                    f"Ledger full_replay mismatch (round={round_index}): "
                    f"replay_count={replay_count}, tracked_count={matched_count}"
                )

        wallet_net_raw = 0
        mars_pool_raw = 0
        for acct in accounts:
            d_raw = raw_deltas[acct]
            if acct.account_type is AccountType.MARS_POOL:
                mars_pool_raw += d_raw
            else:
                wallet_net_raw += d_raw

        imbalance_raw = wallet_net_raw + mars_pool_raw
        if imbalance_raw != 0:
            raise ConservationViolationError(
                f"Money conservation violated (round={round_index}): "
                f"wallet_net={wallet_net_raw}, mars_pool_net={mars_pool_raw}, "
                f"imbalance={imbalance_raw}"
            )

        if round_index is None:
            for acct in accounts:
                expected_raw = self._initial_balances[acct].raw + raw_deltas[acct]
                actual_raw = self._balances[acct].raw
                if expected_raw != actual_raw:
                    raise ConservationViolationError(
                        f"Account balance mismatch for {acct}: "
                        f"expected_raw={expected_raw}, "
                        f"actual_raw={actual_raw}"
                    )

        scale = self._money_scale
        sorted_pairs: list[tuple[AccountId, Money]] = [
            (acct, Money(raw=raw_deltas[acct], scale=scale)) for acct in accounts
        ]
        wallet_net_sum = Money(raw=wallet_net_raw, scale=scale)
        mars_pool_net = Money(raw=mars_pool_raw, scale=scale)
        imbalance = zero

        return ConservationReport(
            round_index=round_index,
            wallet_net_sum=wallet_net_sum,
            mars_pool_net=mars_pool_net,
            imbalance=imbalance,
            entry_count=matched_count,
            per_account_deltas=tuple(sorted_pairs),
        )
