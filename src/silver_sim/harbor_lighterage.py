"""《白銀世紀》L4B.2 港口水深分級、船隻吃水與淺水港駁船轉運核心模組。

規格依據：docs/design/economy_v13.md §4.1, §4.2, §4.5, §7.6, §11.I。
設計鐵則：
- 全數參數集中於 data/economy_rules.json 與 data/world_map.json，嚴禁 Magic Number 與浮點數。
- 靠港瞬間（on arrival）事件觸發結算時間延長與費用扣款，嚴禁每小時掃描。
- 淺水港駁船預設 100% 流入獨立駁船業主專戶（AccountType.LIGHTERAGE / world_lighterage），並預留分帳。
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction
from typing import TYPE_CHECKING, Any

from silver_sim.fixed_point import Money, MoneyRounding
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine
    from silver_sim.fleet import Fleet

DEFAULT_LIGHTERAGE_ENTITY_ID = "world_lighterage"


class HarborDepth(str, Enum):
    """海圖港口水深等級（支援運行期由淺水港疏浚永久升級為深水港）。"""

    SHALLOW = "shallow"
    DEEP = "deep"


def _require_non_bool_int(value: int, name: str) -> None:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TypeError(f"{name} must be int, got {type(value).__name__}")


def _require_fraction(value: Fraction, name: str) -> None:
    if not isinstance(value, Fraction):
        raise TypeError(f"{name} must be Fraction, got {type(value).__name__}")


@dataclass(frozen=True)
class HarborLighterageConfig:
    """L4B.2 淺港駁船轉運規則設定（集中載自 data/economy_rules.json）。"""

    enabled: bool = True
    extra_stay_ticks: int = 8
    fee_per_deep_cargo_capacity: Fraction = Fraction(1, 4)
    default_lighterage_revenue_share: Fraction = Fraction(1, 1)
    default_city_revenue_share: Fraction = Fraction(0, 1)
    default_gov_revenue_share: Fraction = Fraction(0, 1)
    default_mars_revenue_share: Fraction = Fraction(0, 1)

    def __post_init__(self) -> None:
        if not isinstance(self.enabled, bool):
            raise TypeError("HarborLighterageConfig.enabled must be bool")
        _require_non_bool_int(self.extra_stay_ticks, "extra_stay_ticks")
        if self.extra_stay_ticks < 0:
            raise ValueError(
                f"extra_stay_ticks must be >= 0, got {self.extra_stay_ticks}"
            )
        _require_fraction(
            self.fee_per_deep_cargo_capacity, "fee_per_deep_cargo_capacity"
        )
        if self.fee_per_deep_cargo_capacity < 0:
            raise ValueError(
                f"fee_per_deep_cargo_capacity must be >= 0, got {self.fee_per_deep_cargo_capacity}"
            )
        shares = (
            ("default_lighterage_revenue_share", self.default_lighterage_revenue_share),
            ("default_city_revenue_share", self.default_city_revenue_share),
            ("default_gov_revenue_share", self.default_gov_revenue_share),
            ("default_mars_revenue_share", self.default_mars_revenue_share),
        )
        total_share = Fraction(0, 1)
        for sname, sval in shares:
            _require_fraction(sval, sname)
            if not (0 <= sval <= 1):
                raise ValueError(f"{sname} must be in [0, 1], got {sval}")
            total_share += sval
        if total_share != Fraction(1, 1):
            raise ValueError(
                f"HarborLighterageConfig revenue shares must sum to 1, got {total_share}"
            )


@dataclass
class PortHarborSpec:
    """單一港口水深狀態與駁船費分帳設定（支援運行期升級 harbor_depth）。"""

    port_id: str
    harbor_depth: HarborDepth
    owner_account: AccountId
    city_account: AccountId
    gov_account: AccountId
    lighterage_share: Fraction
    city_share: Fraction
    gov_share: Fraction
    mars_share: Fraction

    def __post_init__(self) -> None:
        if not self.port_id:
            raise ValueError("PortHarborSpec.port_id must be non-empty")
        raw_depth: Any = self.harbor_depth
        if not isinstance(raw_depth, HarborDepth):
            self.harbor_depth = HarborDepth(raw_depth)
        allowed_owners = {
            AccountType.LIGHTERAGE,
            AccountType.CITY,
            AccountType.CITY_TREASURY,
            AccountType.GOV,
            AccountType.PLAYER,
            AccountType.MARS_POOL,
        }
        if self.owner_account.account_type not in allowed_owners:
            raise ValueError(
                f"Invalid PortHarborSpec.owner_account type: {self.owner_account.account_type}"
            )
        if self.city_account.account_type not in (
            AccountType.CITY,
            AccountType.CITY_TREASURY,
        ):
            raise ValueError(
                f"PortHarborSpec.city_account must be CITY or CITY_TREASURY, got {self.city_account}"
            )
        if self.gov_account.account_type is not AccountType.GOV:
            raise ValueError(
                f"PortHarborSpec.gov_account must have AccountType.GOV, got {self.gov_account}"
            )
        share_sum = Fraction(0, 1)
        for sname, sval in (
            ("lighterage_share", self.lighterage_share),
            ("city_share", self.city_share),
            ("gov_share", self.gov_share),
            ("mars_share", self.mars_share),
        ):
            _require_fraction(sval, sname)
            if not (0 <= sval <= 1):
                raise ValueError(f"{self.port_id}.{sname} must be in [0, 1], got {sval}")
            share_sum += sval
        if share_sum != Fraction(1, 1):
            raise ValueError(
                f"{self.port_id} lighterage shares must sum strictly to 1, got {share_sum}"
            )


@dataclass(frozen=True)
class LighterageReceipt:
    """單趟深吃水船靠泊淺水港之駁船轉運扣款憑證。"""

    fleet_id: str
    port_id: str
    round_index: int
    current_tick: int
    deep_cargo_capacity: Fraction
    extra_stay_ticks: int
    new_min_depart_tick_floor: int
    fee_paid: Money
    revenue_transfers: tuple[tuple[AccountId, Money], ...]


@dataclass
class HarborLighterageTelemetry:
    """L4B.2 淺港駁船轉運遙測統計器。"""

    lighterage_events: int = 0
    total_fee_paid_raw: int = 0
    lighterage_wallet_received_raw: int = 0
    split_received_total_raw: int = 0
    fee_by_account_raw: dict[AccountId, int] = field(default_factory=dict)
    received_by_account_raw: dict[AccountId, int] = field(default_factory=dict)
    fee_by_port_raw: dict[str, int] = field(default_factory=dict)
    events_by_port: dict[str, int] = field(default_factory=dict)
    events_by_ship_type: dict[str, int] = field(default_factory=dict)
    scheduled_extra_lighterage_ticks: int = 0
    scheduled_extra_lighterage_ship_ticks: int = 0

    def reconciliation_diff_raw(self, ledger: Ledger) -> int:
        """驗算駁船付款總額 vs 多方分流實收 vs 獨立 LIGHTERAGE 錢包餘額之誤差（應為 0）。"""
        actual_wallet_sum = sum(
            ledger.balance_of(acct).raw
            for acct in ledger.list_accounts()
            if acct.account_type is AccountType.LIGHTERAGE
        )
        return max(
            abs(self.total_fee_paid_raw - self.split_received_total_raw),
            abs(self.lighterage_wallet_received_raw - actual_wallet_sum),
        )


def compute_lighterage_fee(
    deep_cargo_capacity: Fraction,
    config: HarborLighterageConfig,
    *,
    money_scale: int,
) -> Money:
    """依隊內深吃水船隻合計倉容計算單次進港駁船費（免貿易稅，向上捨入有利船港服務方）。"""
    _require_fraction(deep_cargo_capacity, "deep_cargo_capacity")
    if deep_cargo_capacity <= 0 or config.fee_per_deep_cargo_capacity <= 0:
        return Money.zero(money_scale)
    exact_fee = deep_cargo_capacity * config.fee_per_deep_cargo_capacity
    return Money.from_fraction(
        exact_fee, scale=money_scale, rounding=MoneyRounding.CITY_RECEIVES
    )


def compute_lighterage_revenue_splits(
    total_fee: Money,
    port_spec: PortHarborSpec,
) -> tuple[tuple[AccountId, Money], ...]:
    """依港口駁船分帳比例拆算實際轉帳明細（總和精確等於 total_fee）。"""
    if total_fee.raw <= 0:
        return ()

    buckets: list[tuple[AccountId, Fraction]] = [
        (port_spec.owner_account, port_spec.lighterage_share),
        (port_spec.city_account, port_spec.city_share),
        (port_spec.gov_account, port_spec.gov_share),
        (MARS_POOL_ACCOUNT, port_spec.mars_share),
    ]
    alloc_raws: list[int] = []
    first_nonzero_idx: int | None = None
    allocated_sum = 0
    for idx, (_acct, share) in enumerate(buckets):
        if share > 0 and first_nonzero_idx is None:
            first_nonzero_idx = idx
        share_frac = Fraction(total_fee.raw, 1) * share
        part_raw = share_frac.numerator // share_frac.denominator if share_frac > 0 else 0
        alloc_raws.append(part_raw)
        allocated_sum += part_raw

    remainder_raw = total_fee.raw - allocated_sum
    if remainder_raw > 0:
        assert first_nonzero_idx is not None
        alloc_raws[first_nonzero_idx] += remainder_raw

    merged_order: list[AccountId] = []
    merged_raws: dict[AccountId, int] = {}
    for (acct, _share), raw_amt in zip(buckets, alloc_raws, strict=True):
        if raw_amt <= 0:
            continue
        if acct not in merged_raws:
            merged_order.append(acct)
            merged_raws[acct] = 0
        merged_raws[acct] += raw_amt

    return tuple(
        (acct, Money(raw=merged_raws[acct], scale=total_fee.scale))
        for acct in merged_order
    )


class HarborLighterageManager:
    """管理全圖 16 港水深狀態、運行期航道疏浚升級與抵港駁船轉運結算。"""

    def __init__(
        self,
        *,
        config: HarborLighterageConfig,
        ports: Mapping[str, PortHarborSpec],
        money_scale: int,
    ) -> None:
        self._config = config
        self._ports: dict[str, PortHarborSpec] = dict(ports)
        self._money_scale = money_scale
        self._telemetry = HarborLighterageTelemetry()
        self._shallow_port_ids: frozenset[str] = frozenset(
            pid
            for pid, spec in self._ports.items()
            if spec.harbor_depth is HarborDepth.SHALLOW
        )

    @property
    def config(self) -> HarborLighterageConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    @property
    def telemetry(self) -> HarborLighterageTelemetry:
        return self._telemetry

    @property
    def shallow_port_ids(self) -> frozenset[str]:
        return self._shallow_port_ids

    def get_port(self, port_id: str) -> PortHarborSpec:
        if port_id not in self._ports:
            raise KeyError(f"Unknown harbor port_id: {port_id!r}")
        return self._ports[port_id]

    def harbor_depth_of(self, port_id: str) -> HarborDepth:
        return self.get_port(port_id).harbor_depth

    def is_shallow_port(self, port_id: str) -> bool:
        return self.get_port(port_id).harbor_depth is HarborDepth.SHALLOW

    def upgrade_harbor_to_deep(self, port_id: str) -> bool:
        """預留港口疏浚航道接口：永久將淺水港升級為深水港（若原即為深水港回傳 False）。"""
        spec = self.get_port(port_id)
        if spec.harbor_depth is HarborDepth.DEEP:
            return False
        spec.harbor_depth = HarborDepth.DEEP
        self._shallow_port_ids = frozenset(
            pid
            for pid, p_spec in self._ports.items()
            if p_spec.harbor_depth is HarborDepth.SHALLOW
        )
        return True

    def estimate_arrival_penalty(
        self,
        *,
        fleet_has_deep: bool,
        deep_cargo_capacity: Fraction,
        port_id: str,
    ) -> tuple[int, Money]:
        """純查詢：評估含深吃水船隻船隊停靠指定港口將觸發之 (額外停泊tick數, 駁船費)。"""
        if not self._config.enabled or not fleet_has_deep:
            return (0, Money.zero(self._money_scale))
        port_spec = self._ports.get(port_id)
        if port_spec is None or port_spec.harbor_depth is not HarborDepth.SHALLOW:
            return (0, Money.zero(self._money_scale))
        fee = compute_lighterage_fee(
            deep_cargo_capacity,
            self._config,
            money_scale=self._money_scale,
        )
        return (self._config.extra_stay_ticks, fee)

    def apply_arrival_lighterage(
        self,
        fleet: Fleet,
        port_id: str,
        *,
        ledger: Ledger,
        round_index: int,
        current_tick: int,
        port_min_stay_ticks: int,
        accounting_engine: AccountingEngine | None = None,
    ) -> LighterageReceipt | None:
        """船隊靠港瞬間執行：若含深吃水船隻且為淺水港，一次結算 PASSIVE 駁船費與額外停泊冷卻。"""
        if not self._config.enabled or not fleet.has_deep_draft_ship:
            return None
        port_spec = self._ports.get(port_id)
        if port_spec is None or port_spec.harbor_depth is not HarborDepth.SHALLOW:
            return None

        deep_cap = fleet.deep_draft_cargo_capacity
        fee = compute_lighterage_fee(
            deep_cap, self._config, money_scale=self._money_scale
        )
        payer = fleet.owner_account
        raw_splits = compute_lighterage_revenue_splits(fee, port_spec)

        transfer_specs: list[TransferSpec] = []
        posted_transfers: list[tuple[AccountId, Money]] = []
        net_paid_raw = 0
        memo_str = f"lighterage:{fleet.fleet_id}@{port_id}"
        for recipient, amount in raw_splits:
            if recipient == payer or amount.raw <= 0:
                continue
            transfer_specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.HARBOR_LIGHTERAGE,
                    from_account=payer,
                    to_account=recipient,
                    amount=amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=memo_str,
                )
            )
            posted_transfers.append((recipient, amount))
            net_paid_raw += amount.raw
        if transfer_specs:
            ledger.transfer_atomic(round_index, tuple(transfer_specs))

        extra_stay = self._config.extra_stay_ticks
        prev_depart = fleet.earliest_departure_tick(port_min_stay_ticks)
        target_floor = fleet.arrived_tick + port_min_stay_ticks + extra_stay
        new_floor = max(fleet.min_depart_tick_floor, target_floor)
        if new_floor != fleet.min_depart_tick_floor:
            fleet.set_dock_timing_state(
                arrived_tick=fleet.arrived_tick,
                repair_complete_tick=fleet.repair_complete_tick,
                min_depart_tick_floor=new_floor,
            )
        actual_extra_ticks = max(
            0, fleet.earliest_departure_tick(port_min_stay_ticks) - prev_depart
        )

        tel = self._telemetry
        tel.lighterage_events += 1
        tel.total_fee_paid_raw += net_paid_raw
        tel.fee_by_account_raw[payer] = (
            tel.fee_by_account_raw.get(payer, 0) + net_paid_raw
        )
        tel.fee_by_port_raw[port_id] = (
            tel.fee_by_port_raw.get(port_id, 0) + net_paid_raw
        )
        tel.events_by_port[port_id] = tel.events_by_port.get(port_id, 0) + 1
        for sh in fleet.ships:
            if sh.ship_type.is_deep_draft:
                st_id = sh.ship_type.ship_type_id
                tel.events_by_ship_type[st_id] = (
                    tel.events_by_ship_type.get(st_id, 0) + 1
                )
        for recipient, amount in posted_transfers:
            tel.split_received_total_raw += amount.raw
            tel.received_by_account_raw[recipient] = (
                tel.received_by_account_raw.get(recipient, 0) + amount.raw
            )
            if recipient.account_type is AccountType.LIGHTERAGE:
                tel.lighterage_wallet_received_raw += amount.raw
        tel.scheduled_extra_lighterage_ticks += actual_extra_ticks
        tel.scheduled_extra_lighterage_ship_ticks += actual_extra_ticks * len(fleet.ships)

        if accounting_engine is not None:
            accounting_engine.record_harbor_lighterage(
                payer_account=payer,
                fleet_id=fleet.fleet_id,
                net_paid_raw=net_paid_raw,
                revenue_transfers=tuple(posted_transfers),
            )

        return LighterageReceipt(
            fleet_id=fleet.fleet_id,
            port_id=port_id,
            round_index=round_index,
            current_tick=current_tick,
            deep_cargo_capacity=deep_cap,
            extra_stay_ticks=extra_stay,
            new_min_depart_tick_floor=new_floor,
            fee_paid=Money(raw=net_paid_raw, scale=self._money_scale),
            revenue_transfers=tuple(posted_transfers),
        )
