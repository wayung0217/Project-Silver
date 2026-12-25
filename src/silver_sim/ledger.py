"""錢包體系、火星池、分類帳與金錢守恆檢查器。

規格依據：
- docs/design/economy_v9.md §4.1（錢包與火星池、被動負債與主動餘額檢查、散商透支診斷開關）
- docs/design/economy_v9.md §4.2（七大金錢流分類，不得有未分類轉移）
- docs/design/economy_v9.md §4.5（所有錢包淨變動 + 火星池淨變動 = 0）
"""

from __future__ import annotations

from collections.abc import Iterator
from dataclasses import dataclass
from enum import Enum

from silver_sim.fixed_point import Money


class AccountType(str, Enum):
    """帳戶類型（對應 economy_v14.md §4.1 暨四帳分離專項）。"""

    CITY = "city"
    CITY_LORD = "city_lord"
    CITY_TREASURY = "city_treasury"
    GOV = "gov"
    PLAYER = "player"
    TRADER = "trader"
    DOCKYARD = "dockyard"
    LIGHTERAGE = "lighterage"
    MARS_POOL = "mars_pool"


@dataclass(frozen=True, order=True, slots=True)
class AccountId:
    """具確定性排序的帳戶識別碼。"""

    account_type: AccountType
    entity_id: str

    def __post_init__(self) -> None:
        if not self.entity_id:
            raise ValueError("AccountId.entity_id must be non-empty")


MARS_POOL_ACCOUNT = AccountId(AccountType.MARS_POOL, "MARS_POOL")


class MoneyFlowCategory(str, Enum):
    """economy_v14.md §4.2 暨四帳分離專項定義的金錢流分類。"""

    RESIDENT_PAYMENT = "resident_payment"  # 居民消費付款：火星池 -> 城市錢包
    WAGE = "wage"  # 工資：工坊業主錢包（城市／城主／玩家／散商） -> 火星池
    RENT = "rent"  # 租金：火星池 -> 住宅業主錢包（城市／城主／玩家）
    LAND_RENT = "land_rent"  # 方案 A 每日定額地租：業主錢包（城主／玩家／散商） -> 城市金庫／城市
    MARKET_TRADE = "market_trade"  # 市場買賣（含泛用臨時收購單、船塢／城建直購與四帳工坊市場結算）：買方錢包 -> 賣方錢包
    TRADE_TAX = "trade_tax"  # 貿易稅：交易對手錢包（玩家／散商） -> 政府／城市／市政金庫錢包
    CREW_WAGE = "crew_wage"  # 船員日薪：船隊業主錢包（玩家／散商） -> 火星池
    CONSTRUCTION_COST = "construction_cost"  # 建築現金費：建築業主錢包（城市／城主／市政／玩家） -> 火星池
    SHIP_PURCHASE = "ship_purchase"  # 購船／船塢動態造船訂金、未啟用軍械外包費與開工前退款
    SHIP_REPAIR = "ship_repair"  # 船塢維修費：船隊業主錢包（玩家／散商） -> 船塢業主／分流帳戶（預設 100% 歸 DOCKYARD）
    HARBOR_LIGHTERAGE = "harbor_lighterage"  # 淺港駁船費：船隊業主錢包（玩家／散商） -> 駁船專戶／分流帳戶（預設 100% 歸 LIGHTERAGE）
    TREASURY_TRIBUTE = "treasury_tribute"  # 市政金庫盈餘上貢：CITY_TREASURY / CITY -> 所屬通商圈 GOV 錢包
    SAILOR_RECRUITMENT = "sailor_recruitment"  # 酒館招募水手安家費：PLAYER / TRADER -> MARS_POOL
    PIRATE_RANSOM = "pirate_ransom"  # 海戰破財議和買路銀：PLAYER / TRADER -> MARS_POOL
    NAVAL_BOUNTY = "naval_bounty"  # 剿匪賞銀（零印鈔實支）：所屬通商圈 GOV -> PLAYER / TRADER
    PROPERTY_ACQUISITION = "property_acquisition"  # 建築產權併購價款（買方 -> 原業主，禁收購 PLAYER）
    GOVERNOR_DIVIDEND = "governor_dividend"  # 特許商首／總督轄港稅租分紅：市政公庫 -> 現任商首私庫


class ExpenseNature(str, Enum):
    """支出性質（對應 economy_v9.md §4.1）。"""

    PASSIVE = "passive"  # 被動支出（如工資、地租、船員日薪、賣出時扣稅、船塢購料／退款／外包、城主／城市營運支出）：允許變負
    ACTIVE = "active"  # 主動支出（如向市場買貨、買入稅、玩家／散商造船訂金與玩家主動建築現金費）：受主動餘額規則約束


class InvalidMoneyFlowError(ValueError):
    """金錢流違反 economy_v9.md §4.2 分類或方向規則。"""


class InsufficientFundsError(ValueError):
    """玩家或散商進行主動支出時餘額不足。"""


class ConservationViolationError(RuntimeError):
    """違反 economy_v9.md §4.5 金錢守恆定律。"""


class StaleLedgerCursorError(ValueError):
    """讀取或核對已封存的過期分類帳序號／回合時拋出，嚴禁靜默偏移或漏讀。"""


@dataclass(frozen=True, slots=True)
class TransferSpec:
    """單筆轉帳規格（供單筆或原子批次轉帳使用）。"""

    category: MoneyFlowCategory
    from_account: AccountId
    to_account: AccountId
    amount: Money
    nature: ExpenseNature
    memo: str = ""


@dataclass(frozen=True, slots=True)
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


@dataclass(frozen=True, slots=True)
class ConservationReport:
    """從分類帳推算出的金錢守恆報告。"""

    round_index: int | None
    wallet_net_sum: Money
    mars_pool_net: Money
    imbalance: Money
    entry_count: int
    per_account_deltas: tuple[tuple[AccountId, Money], ...]


@dataclass(frozen=True, slots=True)
class LedgerArchiveReport:
    """分類帳分段獨立重播與滾動封存結果報告。"""

    archived_entries_delta: int
    archived_entry_count_total: int
    archived_round_count_delta: int
    segment_imbalance_raw: int


_ALLOWED_FLOWS: dict[
    MoneyFlowCategory, tuple[frozenset[AccountType], frozenset[AccountType]]
] = {
    MoneyFlowCategory.RESIDENT_PAYMENT: (
        frozenset({AccountType.MARS_POOL}),
        frozenset({AccountType.CITY}),
    ),
    MoneyFlowCategory.WAGE: (
        frozenset(
            {AccountType.CITY, AccountType.CITY_LORD, AccountType.PLAYER, AccountType.TRADER}
        ),
        frozenset({AccountType.MARS_POOL}),
    ),
    MoneyFlowCategory.RENT: (
        frozenset({AccountType.MARS_POOL}),
        frozenset(
            {
                AccountType.CITY,
                AccountType.CITY_LORD,
                AccountType.CITY_TREASURY,
                AccountType.PLAYER,
                AccountType.TRADER,
            }
        ),
    ),
    MoneyFlowCategory.LAND_RENT: (
        frozenset({AccountType.CITY_LORD, AccountType.PLAYER, AccountType.TRADER}),
        frozenset({AccountType.CITY_TREASURY, AccountType.CITY}),
    ),
    MoneyFlowCategory.MARKET_TRADE: (
        frozenset(
            {
                AccountType.CITY,
                AccountType.CITY_LORD,
                AccountType.CITY_TREASURY,
                AccountType.GOV,
                AccountType.PLAYER,
                AccountType.TRADER,
                AccountType.DOCKYARD,
            }
        ),
        frozenset(
            {AccountType.CITY, AccountType.CITY_LORD, AccountType.PLAYER, AccountType.TRADER}
        ),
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
        frozenset(
            {
                AccountType.CITY,
                AccountType.CITY_LORD,
                AccountType.CITY_TREASURY,
                AccountType.PLAYER,
                AccountType.TRADER,
            }
        ),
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
    MoneyFlowCategory.TREASURY_TRIBUTE: (
        frozenset({AccountType.CITY_TREASURY, AccountType.CITY}),
        frozenset({AccountType.GOV}),
    ),
    MoneyFlowCategory.SAILOR_RECRUITMENT: (
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
        frozenset({AccountType.MARS_POOL}),
    ),
    MoneyFlowCategory.PIRATE_RANSOM: (
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
        frozenset({AccountType.MARS_POOL}),
    ),
    MoneyFlowCategory.NAVAL_BOUNTY: (
        frozenset({AccountType.GOV}),
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
    ),
    MoneyFlowCategory.PROPERTY_ACQUISITION: (
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
        frozenset(
            {
                AccountType.CITY_TREASURY,
                AccountType.CITY,
                AccountType.CITY_LORD,
                AccountType.TRADER,
            }
        ),
    ),
    MoneyFlowCategory.GOVERNOR_DIVIDEND: (
        frozenset({AccountType.CITY_TREASURY, AccountType.CITY}),
        frozenset({AccountType.PLAYER, AccountType.TRADER}),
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
        spec.category is MoneyFlowCategory.PROPERTY_ACQUISITION
        and spec.nature is not ExpenseNature.ACTIVE
    ):
        raise InvalidMoneyFlowError(
            f"PROPERTY_ACQUISITION only allows ACTIVE expense nature, got {spec.nature.value}"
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
        self._zero_money = Money.zero(money_scale)
        self._checked_active_types: tuple[AccountType, ...] = (
            (AccountType.PLAYER,)
            if trader_allow_negative_buy
            else (AccountType.PLAYER, AccountType.TRADER)
        )
        self._initial_balances: dict[AccountId, Money] = {}
        self._initial_balances_raw: dict[AccountId, int] = {}
        self._balances: dict[AccountId, Money] = {}
        self._min_balances: dict[AccountId, Money] = {}
        self._cumulative_deltas_raw: dict[AccountId, int] = {}
        self._round_deltas_raw: dict[int, dict[AccountId, int]] = {}
        self._round_entry_counts: dict[int, int] = {}
        self._round_wallet_net_raw: dict[int, int] = {}
        self._round_mars_pool_net_raw: dict[int, int] = {}
        self._wallet_net_raw = 0
        self._mars_pool_net_raw = 0
        self._sorted_accounts: tuple[AccountId, ...] = ()
        self._entries: list[LedgerEntry] = []
        self._next_entry_id = 1
        self._archived_entry_count = 0
        self._archived_replay_net_delta_by_account: dict[AccountId, int] = {}
        self._archived_entry_rounds: set[int] = set()
        self._pruned_rounds: set[int] = set()
        # 自動註冊全世界唯一的火星池
        self.register_account(MARS_POOL_ACCOUNT, self._zero_money)

    @property
    def money_scale(self) -> int:
        return self._money_scale

    @property
    def trader_allow_negative_buy(self) -> bool:
        return self._trader_allow_negative_buy

    @property
    def archived_entry_count(self) -> int:
        """已通過獨立分段重播檢核並釋放之歷史條目累計筆數。"""
        return self._archived_entry_count

    @property
    def total_entry_count(self) -> int:
        """自開局起累計寫入之分類帳總筆數（含已封存與未封存區段）。"""
        return self._archived_entry_count + len(self._entries)

    @property
    def archived_replay_net_delta_by_account(self) -> dict[AccountId, int]:
        """已封存段落經獨立重播累計之各帳戶淨變動（raw 整數）。"""
        return dict(self._archived_replay_net_delta_by_account)

    @property
    def unarchived_entries(self) -> tuple[LedgerEntry, ...]:
        """僅回傳目前尚保留在記憶體中的未封存分類帳條目。"""
        return tuple(self._entries)

    @property
    def entries(self) -> tuple[LedgerEntry, ...]:
        """回傳全期分類帳條目；若已啟用滾動封存則禁止靜默截斷，必須顯式拋出例外。"""
        if self._archived_entry_count > 0:
            raise StaleLedgerCursorError(
                f"Ledger has archived {self._archived_entry_count} entries; "
                "use iter_entries_since(start_seq) or unarchived_entries instead of ledger.entries"
            )
        return tuple(self._entries)

    def iter_entries_since(self, start_seq: int) -> Iterator[LedgerEntry]:
        """以 O(1) 游標逐筆走訪自全域序號 `start_seq` 起的未封存條目（零 tuple 複製）。"""
        if type(start_seq) is not int and (
            isinstance(start_seq, bool) or not isinstance(start_seq, int)
        ):
            raise TypeError(
                f"start_seq must be int, got {type(start_seq).__name__}"
            )
        if start_seq < 0:
            raise ValueError(f"start_seq must be >= 0, got {start_seq}")
        if start_seq < self._archived_entry_count:
            raise StaleLedgerCursorError(
                f"Stale ledger cursor start_seq={start_seq} < "
                f"archived_entry_count={self._archived_entry_count}"
            )
        total = self._archived_entry_count + len(self._entries)
        if start_seq > total:
            raise ValueError(
                f"start_seq={start_seq} exceeds total_entry_count={total}"
            )
        return self._iter_local_entries(start_seq - self._archived_entry_count)

    def _iter_local_entries(self, local_start: int) -> Iterator[LedgerEntry]:
        entries = self._entries
        for idx in range(local_start, len(entries)):
            yield entries[idx]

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
        bal = self._zero_money if initial_balance is None else initial_balance
        if bal.scale != self._money_scale:
            raise ValueError(
                f"Initial balance scale {bal.scale} != ledger scale {self._money_scale}"
            )
        self._initial_balances[account_id] = bal
        self._initial_balances_raw[account_id] = bal.raw
        self._balances[account_id] = bal
        self._min_balances[account_id] = bal
        self._cumulative_deltas_raw[account_id] = 0
        self._archived_replay_net_delta_by_account[account_id] = 0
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
        if round_index in self._pruned_rounds:
            raise StaleLedgerCursorError(
                f"Round {round_index} has already been archived/pruned and cannot accept new transfers"
            )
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
        checked_active_types = self._checked_active_types
        active_outflows_raw: dict[AccountId, int] = {}
        for spec in specs:
            is_checked_active = (
                spec.nature is ExpenseNature.ACTIVE
                and spec.from_account.account_type in checked_active_types
            )
            if (
                is_checked_active
                or spec.category is MoneyFlowCategory.PROPERTY_ACQUISITION
            ):
                active_outflows_raw[spec.from_account] = (
                    active_outflows_raw.get(spec.from_account, 0) + spec.amount.raw
                )

        for acct in sorted(active_outflows_raw.keys()):
            required_raw = active_outflows_raw[acct]
            available_raw = self._balances[acct].raw
            if available_raw < required_raw:
                raise InsufficientFundsError(
                    f"Account {acct} has insufficient funds for active expense: "
                    f"available_raw={available_raw}, required_raw={required_raw}"
                )

        # 3. 全部驗證通過後，正式入帳、更新餘額、累加 O(A) 變動帳本並刷新最低谷餘額
        committed: list[LedgerEntry] = []
        touched_accounts: set[AccountId] = set()
        round_deltas = self._round_deltas_raw.setdefault(round_index, {})
        scale = self._money_scale
        for spec in specs:
            from_acct = spec.from_account
            to_acct = spec.to_account
            amt_raw = spec.amount.raw
            entry = LedgerEntry(
                entry_id=self._next_entry_id,
                round_index=round_index,
                category=spec.category,
                from_account=from_acct,
                to_account=to_acct,
                amount=spec.amount,
                nature=spec.nature,
                memo=spec.memo,
            )
            self._next_entry_id += 1
            self._entries.append(entry)
            self._balances[from_acct] = Money._from_trusted_raw(
                self._balances[from_acct].raw - amt_raw, scale
            )
            self._balances[to_acct] = Money._from_trusted_raw(
                self._balances[to_acct].raw + amt_raw, scale
            )
            self._cumulative_deltas_raw[from_acct] -= amt_raw
            self._cumulative_deltas_raw[to_acct] += amt_raw
            round_deltas[from_acct] = round_deltas.get(from_acct, 0) - amt_raw
            round_deltas[to_acct] = round_deltas.get(to_acct, 0) + amt_raw
            if from_acct.account_type is AccountType.MARS_POOL:
                self._mars_pool_net_raw -= amt_raw
                self._round_mars_pool_net_raw[round_index] = (
                    self._round_mars_pool_net_raw.get(round_index, 0) - amt_raw
                )
            else:
                self._wallet_net_raw -= amt_raw
                self._round_wallet_net_raw[round_index] = (
                    self._round_wallet_net_raw.get(round_index, 0) - amt_raw
                )
            if to_acct.account_type is AccountType.MARS_POOL:
                self._mars_pool_net_raw += amt_raw
                self._round_mars_pool_net_raw[round_index] = (
                    self._round_mars_pool_net_raw.get(round_index, 0) + amt_raw
                )
            else:
                self._wallet_net_raw += amt_raw
                self._round_wallet_net_raw[round_index] = (
                    self._round_wallet_net_raw.get(round_index, 0) + amt_raw
                )
            self._round_entry_counts[round_index] = (
                self._round_entry_counts.get(round_index, 0) + 1
            )
            touched_accounts.add(from_acct)
            touched_accounts.add(to_acct)
            committed.append(entry)

        for acct in touched_accounts:
            if self._balances[acct].raw < self._min_balances[acct].raw:
                self._min_balances[acct] = self._balances[acct]

        return tuple(committed)

    def archive_entries(
        self,
        *,
        up_to_seq: int | None = None,
        prune_rounds_up_to: int | None = None,
    ) -> LedgerArchiveReport:
        """對待封存區段執行獨立逐筆重播核對（誤差必為 0）後釋放歷史細帳並清理已結束回合統計。"""
        total = self._archived_entry_count + len(self._entries)
        if up_to_seq is None:
            target_seq = total
        else:
            if type(up_to_seq) is not int and (
                isinstance(up_to_seq, bool) or not isinstance(up_to_seq, int)
            ):
                raise TypeError(
                    f"up_to_seq must be int, got {type(up_to_seq).__name__}"
                )
            if up_to_seq < self._archived_entry_count:
                raise StaleLedgerCursorError(
                    f"up_to_seq={up_to_seq} < archived_entry_count={self._archived_entry_count}"
                )
            if up_to_seq > total:
                raise ValueError(
                    f"up_to_seq={up_to_seq} exceeds total_entry_count={total}"
                )
            target_seq = up_to_seq

        if prune_rounds_up_to is not None:
            if type(prune_rounds_up_to) is not int and (
                isinstance(prune_rounds_up_to, bool)
                or not isinstance(prune_rounds_up_to, int)
            ):
                raise TypeError(
                    f"prune_rounds_up_to must be int, got {type(prune_rounds_up_to).__name__}"
                )
            if prune_rounds_up_to < 0:
                raise ValueError(
                    f"prune_rounds_up_to must be >= 0, got {prune_rounds_up_to}"
                )

        local_count = target_seq - self._archived_entry_count
        seg_imbalance_raw = 0
        if local_count > 0:
            segment = self._entries[:local_count]
            seg_deltas: dict[AccountId, int] = {}
            seg_rounds: set[int] = set()
            for entry in segment:
                seg_rounds.add(entry.round_index)
                amt_raw = entry.amount.raw
                seg_deltas[entry.from_account] = (
                    seg_deltas.get(entry.from_account, 0) - amt_raw
                )
                seg_deltas[entry.to_account] = (
                    seg_deltas.get(entry.to_account, 0) + amt_raw
                )
            seg_wallet_raw = 0
            seg_mars_raw = 0
            for acct, delta_raw in seg_deltas.items():
                if acct.account_type is AccountType.MARS_POOL:
                    seg_mars_raw += delta_raw
                else:
                    seg_wallet_raw += delta_raw
            seg_imbalance_raw = seg_wallet_raw + seg_mars_raw
            if seg_imbalance_raw != 0:
                raise ConservationViolationError(
                    "Archive segment replay violated money conservation: "
                    f"wallet_net={seg_wallet_raw}, mars_pool_net={seg_mars_raw}, "
                    f"imbalance={seg_imbalance_raw}"
                )
            for acct, delta_raw in seg_deltas.items():
                self._archived_replay_net_delta_by_account[acct] = (
                    self._archived_replay_net_delta_by_account.get(acct, 0) + delta_raw
                )
            self._archived_entry_count += local_count
            self._archived_entry_rounds.update(seg_rounds)
            if local_count == len(self._entries):
                self._entries.clear()
            else:
                del self._entries[:local_count]

        pruned_round_delta = 0
        if prune_rounds_up_to is not None:
            remaining_rounds = {entry.round_index for entry in self._entries}
            candidate_rounds = (
                {r for r in self._round_deltas_raw if r <= prune_rounds_up_to}
                | {r for r in self._round_entry_counts if r <= prune_rounds_up_to}
            ) - remaining_rounds
            for round_idx in candidate_rounds:
                self._round_deltas_raw.pop(round_idx, None)
                self._round_entry_counts.pop(round_idx, None)
                self._round_wallet_net_raw.pop(round_idx, None)
                self._round_mars_pool_net_raw.pop(round_idx, None)
                self._pruned_rounds.add(round_idx)
                pruned_round_delta += 1

        return LedgerArchiveReport(
            archived_entries_delta=local_count,
            archived_entry_count_total=self._archived_entry_count,
            archived_round_count_delta=pruned_round_delta,
            segment_imbalance_raw=seg_imbalance_raw,
        )

    def assert_conservation(self, round_index: int | None = None) -> None:
        """零物件配置增量金錢守恆即時檢查（供熱路徑交易／日結防呆使用）。"""
        if round_index is None:
            imbalance_raw = self._wallet_net_raw + self._mars_pool_net_raw
            if imbalance_raw != 0:
                raise ConservationViolationError(
                    f"Money conservation violated (round=None): "
                    f"wallet_net={self._wallet_net_raw}, "
                    f"mars_pool_net={self._mars_pool_net_raw}, "
                    f"imbalance={imbalance_raw}"
                )
            total_delta_raw = 0
            for acct, bal in self._balances.items():
                delta_raw = self._cumulative_deltas_raw[acct]
                total_delta_raw += delta_raw
                expected_raw = self._initial_balances_raw[acct] + delta_raw
                if expected_raw != bal.raw:
                    raise ConservationViolationError(
                        f"Account balance mismatch for {acct}: "
                        f"expected_raw={expected_raw}, "
                        f"actual_raw={bal.raw}"
                    )
            if total_delta_raw != 0:
                raise ConservationViolationError(
                    f"Money conservation violated (round=None): "
                    f"cumulative delta sum={total_delta_raw}"
                )
            return

        if round_index in self._pruned_rounds:
            raise StaleLedgerCursorError(
                f"Round {round_index} has already been archived/pruned"
            )
        w_raw = self._round_wallet_net_raw.get(round_index, 0)
        m_raw = self._round_mars_pool_net_raw.get(round_index, 0)
        imbalance_raw = w_raw + m_raw
        if imbalance_raw != 0:
            raise ConservationViolationError(
                f"Money conservation violated (round={round_index}): "
                f"wallet_net={w_raw}, mars_pool_net={m_raw}, "
                f"imbalance={imbalance_raw}"
            )
        rd = self._round_deltas_raw.get(round_index)
        if rd is not None:
            rd_sum = sum(rd.values())
            if rd_sum != 0:
                raise ConservationViolationError(
                    f"Money conservation violated (round={round_index}): "
                    f"round delta sum={rd_sum}"
                )

    def verify_conservation(
        self, round_index: int | None = None, *, full_replay: bool = False
    ) -> ConservationReport:
        """驗證金錢守恆：所有錢包淨變動 + 火星池淨變動 = 0。

        預設採 O(帳戶數) 增量核對（搭配全帳餘額對帳）；若 `full_replay=True`
        則對全期（含已封存段落獨立重播累計＋未封存區段逐筆重播）比對是否與增量帳完全一致。
        """
        accounts = self.list_accounts()

        if round_index is not None:
            if round_index in self._pruned_rounds:
                raise StaleLedgerCursorError(
                    f"Round {round_index} has already been archived/pruned"
                )
            if full_replay and round_index in self._archived_entry_rounds:
                raise StaleLedgerCursorError(
                    f"Entries for round {round_index} have been archived; "
                    "per-round full_replay is unavailable"
                )

        if round_index is None:
            raw_deltas: dict[AccountId, int] = {
                acct: self._cumulative_deltas_raw[acct] for acct in accounts
            }
            matched_count = self.total_entry_count
        else:
            rd = self._round_deltas_raw.get(round_index, {})
            raw_deltas = {acct: rd.get(acct, 0) for acct in accounts}
            matched_count = self._round_entry_counts.get(round_index, 0)

        if full_replay:
            if round_index is None:
                replay_deltas: dict[AccountId, int] = {
                    acct: self._archived_replay_net_delta_by_account.get(acct, 0)
                    for acct in accounts
                }
                replay_count = self._archived_entry_count
            else:
                replay_deltas = {acct: 0 for acct in accounts}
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
                expected_raw = self._initial_balances_raw[acct] + raw_deltas[acct]
                actual_raw = self._balances[acct].raw
                if expected_raw != actual_raw:
                    raise ConservationViolationError(
                        f"Account balance mismatch for {acct}: "
                        f"expected_raw={expected_raw}, "
                        f"actual_raw={actual_raw}"
                    )

        scale = self._money_scale
        sorted_pairs: list[tuple[AccountId, Money]] = [
            (acct, Money._from_trusted_raw(raw_deltas[acct], scale))
            for acct in accounts
        ]
        wallet_net_sum = Money._from_trusted_raw(wallet_net_raw, scale)
        mars_pool_net = Money._from_trusted_raw(mars_pool_raw, scale)
        imbalance = self._zero_money

        return ConservationReport(
            round_index=round_index,
            wallet_net_sum=wallet_net_sum,
            mars_pool_net=mars_pool_net,
            imbalance=imbalance,
            entry_count=matched_count,
            per_account_deltas=tuple(sorted_pairs),
        )
