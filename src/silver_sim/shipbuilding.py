"""《白銀世紀》L4C 船塢吃實體建材動態造船系統、軍械外包過渡與三級船廠錨點。

規格依據：docs/design/economy_v14.md §3.1-3.2, §4.1-4.2, §4.5, §4.8, §7.8, §11.J。
設計鐵則：
- 嚴禁寫死任何 ship_type_id、city_id、good_id 或遊戲 Magic Number；所有規則與門檻皆由外部設定注入。
- 造船材料依 good.active_in_simulation 動態分流：啟用貨物 100% 消耗實體建材；未啟用軍械於進入 BUILDING 上船台瞬間
  由船塢業主（預設 DOCKYARD）以 PASSIVE 轉付 MARS_POOL 外包代工成本，可退單階段絕不觸碰火星池。
- 嚴格遵守「同 tick 暫停手滑無損退單」：下單先入 PENDING（未動用本城庫存與 PortBuyOrder），於 advance_tick() 啟動籌料。
- 全數採用 int 與 Fraction 精確有理數計算，嚴禁浮點數。
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    AI_MERCHANT_SHIP_ROLES,
    DraftClass,
    FleetNotDockedAtPortError,
    FleetNotDockedError,
    FleetOwnershipError,
    FleetRepairInProgressError,
    FleetStatus,
    Ship,
    ShipTypeSpec,
)
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.pricing import FiveBandPriceModel

if TYPE_CHECKING:
    from silver_sim.simulation import PreStep9CitySnapshot, SingleCitySimulation
    from silver_sim.world import MultiCityWorld


class ShipyardTier(str, Enum):
    """港口造船廠建築等級錨點（湊料訂單槽位與施工船台分離）。"""

    SMALL = "small"
    MEDIUM = "medium"
    LARGE = "large"


_SHIPYARD_TIER_RANK: dict[ShipyardTier, int] = {
    ShipyardTier.SMALL: 0,
    ShipyardTier.MEDIUM: 1,
    ShipyardTier.LARGE: 2,
}


class ShipbuildingStatus(str, Enum):
    """造船訂單生命週期狀態機。"""

    PENDING = "pending"
    GATHERING_MATERIALS = "gathering_materials"
    WAITING_SLIPWAY = "waiting_slipway"
    BUILDING = "building"
    READY_FOR_PICKUP = "ready_for_pickup"
    CLAIMED = "claimed"
    CANCELLED = "cancelled"


ACTIVE_SLOT_STATUSES: frozenset[ShipbuildingStatus] = frozenset(
    {
        ShipbuildingStatus.PENDING,
        ShipbuildingStatus.GATHERING_MATERIALS,
        ShipbuildingStatus.WAITING_SLIPWAY,
        ShipbuildingStatus.BUILDING,
    }
)

CANCELLABLE_STATUSES: frozenset[ShipbuildingStatus] = frozenset(
    {
        ShipbuildingStatus.PENDING,
        ShipbuildingStatus.GATHERING_MATERIALS,
        ShipbuildingStatus.WAITING_SLIPWAY,
    }
)

OPEN_ORDER_STATUSES: frozenset[ShipbuildingStatus] = frozenset(
    {
        ShipbuildingStatus.PENDING,
        ShipbuildingStatus.GATHERING_MATERIALS,
        ShipbuildingStatus.WAITING_SLIPWAY,
        ShipbuildingStatus.BUILDING,
        ShipbuildingStatus.READY_FOR_PICKUP,
    }
)


class ShipyardCapacityFullError(ValueError):
    """港口造船廠同時活躍訂單已達 max_active_orders 上限。"""


class ShipbuildingEligibilityError(ValueError):
    """指定港口與船型不符合水深、可建性或地域產地規定。"""


class ShipbuildingCancellationError(ValueError):
    """該造船單已上船台或結案，禁止退單。"""


def _ceil_fraction_to_int(value: Fraction) -> int:
    if value <= 0:
        return 0
    return (value.numerator + value.denominator - 1) // value.denominator


def _require_non_bool_int(value: int, name: str) -> None:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TypeError(f"{name} must be int, got {type(value).__name__}")


def _require_fraction(value: Fraction, name: str) -> None:
    if not isinstance(value, Fraction):
        raise TypeError(f"{name} must be Fraction, got {type(value).__name__}")


@dataclass(frozen=True)
class ShipyardTierSpec:
    """單一等級造船廠產能定義。"""

    tier: ShipyardTier
    max_active_orders: int
    slipways: int

    def __post_init__(self) -> None:
        _require_non_bool_int(self.max_active_orders, "max_active_orders")
        _require_non_bool_int(self.slipways, "slipways")
        if self.max_active_orders < 1:
            raise ValueError(
                f"max_active_orders must be >= 1, got {self.max_active_orders}"
            )
        if self.slipways < 1:
            raise ValueError(f"slipways must be >= 1, got {self.slipways}")
        if self.slipways > self.max_active_orders:
            raise ValueError(
                f"slipways ({self.slipways}) must be <= max_active_orders ({self.max_active_orders})"
            )


@dataclass(frozen=True)
class ShipbuildingConfig:
    """L4C 動態造船完整規則參數（全數載自 data/economy_rules.json，嚴禁 Magic Number）。"""

    enabled: bool
    enforce_warship_origin_region: bool
    enforce_trade_ship_origin_region: bool
    unactivated_material_cost_multiplier: Fraction
    city_safety_reserve_days: Fraction
    buy_order_price_multiplier: Fraction
    buy_order_market_premium_multiplier: Fraction
    buy_order_escalation_grace_days: int
    buy_order_escalation_step_days: int
    buy_order_escalation_step_increment: Fraction
    buy_order_max_price_multiplier: Fraction
    buy_order_priority_rank: int
    max_concurrent_orders_per_trader: int
    max_concurrent_orders_per_fleet: int
    order_seek_redirect_days: int
    pickup_overdue_redirect_days: int
    long_gather_warning_days: int
    default_shallow_shipyard_tier: ShipyardTier
    default_deep_shipyard_tier: ShipyardTier
    shipyard_tiers: Mapping[ShipyardTier, ShipyardTierSpec]

    def __post_init__(self) -> None:
        for bname, bval in (
            ("enabled", self.enabled),
            ("enforce_warship_origin_region", self.enforce_warship_origin_region),
            (
                "enforce_trade_ship_origin_region",
                self.enforce_trade_ship_origin_region,
            ),
        ):
            if not isinstance(bval, bool):
                raise TypeError(f"ShipbuildingConfig.{bname} must be bool")

        for fname, fval in (
            (
                "unactivated_material_cost_multiplier",
                self.unactivated_material_cost_multiplier,
            ),
            ("city_safety_reserve_days", self.city_safety_reserve_days),
            ("buy_order_price_multiplier", self.buy_order_price_multiplier),
            (
                "buy_order_market_premium_multiplier",
                self.buy_order_market_premium_multiplier,
            ),
            (
                "buy_order_escalation_step_increment",
                self.buy_order_escalation_step_increment,
            ),
            (
                "buy_order_max_price_multiplier",
                self.buy_order_max_price_multiplier,
            ),
        ):
            _require_fraction(fval, fname)

        if self.unactivated_material_cost_multiplier < 0:
            raise ValueError("unactivated_material_cost_multiplier must be >= 0")
        if self.city_safety_reserve_days < 0:
            raise ValueError("city_safety_reserve_days must be >= 0")
        if self.buy_order_price_multiplier <= 0:
            raise ValueError("buy_order_price_multiplier must be > 0")
        if self.buy_order_market_premium_multiplier < 1:
            raise ValueError("buy_order_market_premium_multiplier must be >= 1")
        if self.buy_order_escalation_step_increment < 0:
            raise ValueError("buy_order_escalation_step_increment must be >= 0")
        if self.buy_order_max_price_multiplier < self.buy_order_price_multiplier:
            raise ValueError(
                "buy_order_max_price_multiplier must be >= buy_order_price_multiplier"
            )

        _require_non_bool_int(self.buy_order_priority_rank, "buy_order_priority_rank")
        if self.buy_order_priority_rank < 0:
            raise ValueError("buy_order_priority_rank must be >= 0")
        _require_non_bool_int(
            self.buy_order_escalation_grace_days, "buy_order_escalation_grace_days"
        )
        if self.buy_order_escalation_grace_days < 0:
            raise ValueError("buy_order_escalation_grace_days must be >= 0")

        for iname, ival in (
            ("buy_order_escalation_step_days", self.buy_order_escalation_step_days),
            ("max_concurrent_orders_per_trader", self.max_concurrent_orders_per_trader),
            ("max_concurrent_orders_per_fleet", self.max_concurrent_orders_per_fleet),
            ("order_seek_redirect_days", self.order_seek_redirect_days),
            ("pickup_overdue_redirect_days", self.pickup_overdue_redirect_days),
            ("long_gather_warning_days", self.long_gather_warning_days),
        ):
            _require_non_bool_int(ival, iname)
            if ival < 1:
                raise ValueError(f"{iname} must be >= 1, got {ival}")

        tier_map: dict[ShipyardTier, ShipyardTierSpec] = {}
        for k, spec in self.shipyard_tiers.items():
            resolved_k = k if isinstance(k, ShipyardTier) else ShipyardTier(k)
            if spec.tier is not resolved_k:
                raise ValueError(
                    f"shipyard_tiers key {resolved_k.value!r} != spec.tier {spec.tier.value!r}"
                )
            tier_map[resolved_k] = spec
        for required_tier in ShipyardTier:
            if required_tier not in tier_map:
                raise ValueError(
                    f"shipyard_tiers missing required tier: {required_tier.value}"
                )
        object.__setattr__(self, "shipyard_tiers", tier_map)


@dataclass
class PortShipyardFacility:
    """單一港口造船廠錨點（支援運行期由小→中→大升級；無城建 AI 自動升級邏輯）。"""

    port_id: str
    tier: ShipyardTier
    shipyard_regions: frozenset[str]
    owner_account: AccountId
    city_treasury_account: AccountId
    gov_account: AccountId
    price_multiplier: Fraction
    speed_multiplier: Fraction
    city_share: Fraction
    gov_share: Fraction
    mars_share: Fraction
    dockyard_share: Fraction
    max_active_orders_override: int | None = None
    slipways_override: int | None = None

    def __post_init__(self) -> None:
        if not self.port_id:
            raise ValueError("PortShipyardFacility.port_id must be non-empty")
        if not self.shipyard_regions:
            raise ValueError(
                f"PortShipyardFacility {self.port_id!r} must have at least one shipyard_region"
            )
        allowed_owners = {
            AccountType.DOCKYARD,
            AccountType.CITY,
            AccountType.CITY_TREASURY,
            AccountType.GOV,
            AccountType.PLAYER,
            AccountType.MARS_POOL,
        }
        if self.owner_account.account_type not in allowed_owners:
            raise ValueError(
                f"Invalid shipyard owner_account type: {self.owner_account.account_type}"
            )
        if self.city_treasury_account.account_type not in (
            AccountType.CITY,
            AccountType.CITY_TREASURY,
        ):
            raise ValueError(
                f"Invalid city_treasury_account type: {self.city_treasury_account.account_type}"
            )
        if self.gov_account.account_type is not AccountType.GOV:
            raise ValueError(
                f"Invalid gov_account type: {self.gov_account.account_type}"
            )
        _require_fraction(self.price_multiplier, "price_multiplier")
        _require_fraction(self.speed_multiplier, "speed_multiplier")
        if self.price_multiplier <= 0:
            raise ValueError(f"price_multiplier must be > 0, got {self.price_multiplier}")
        if self.speed_multiplier <= 0:
            raise ValueError(f"speed_multiplier must be > 0, got {self.speed_multiplier}")

        share_sum = Fraction(0)
        for sname, sval in (
            ("city_share", self.city_share),
            ("gov_share", self.gov_share),
            ("mars_share", self.mars_share),
            ("dockyard_share", self.dockyard_share),
        ):
            _require_fraction(sval, sname)
            if not (0 <= sval <= 1):
                raise ValueError(f"{self.port_id}.{sname} must be in [0, 1], got {sval}")
            share_sum += sval
        if share_sum != Fraction(1):
            raise ValueError(
                f"{self.port_id} shipbuilding shares must sum to 1, got {share_sum}"
            )
        if self.max_active_orders_override is not None:
            _require_non_bool_int(
                self.max_active_orders_override, "max_active_orders_override"
            )
            if self.max_active_orders_override < 1:
                raise ValueError("max_active_orders_override must be >= 1")
        if self.slipways_override is not None:
            _require_non_bool_int(self.slipways_override, "slipways_override")
            if self.slipways_override < 1:
                raise ValueError("slipways_override must be >= 1")

    def max_active_orders(self, config: ShipbuildingConfig) -> int:
        if self.max_active_orders_override is not None:
            return self.max_active_orders_override
        return config.shipyard_tiers[self.tier].max_active_orders

    def slipways(self, config: ShipbuildingConfig) -> int:
        if self.slipways_override is not None:
            return self.slipways_override
        return config.shipyard_tiers[self.tier].slipways


@dataclass(frozen=True)
class ShipbuildingQuote:
    """港口造船報價試算結果。"""

    port_id: str
    ship_type_id: str
    eligible: bool
    rejection_reason: str | None
    prepaid_price: Money
    total_build_days: int
    physical_materials: tuple[tuple[str, Quantity], ...]
    unactivated_materials: tuple[tuple[str, Fraction], ...]
    estimated_ordnance_outsource_cost: Money


@dataclass(frozen=True)
class ShipyardInspectionSnapshot:
    """單一港口造船廠公開查詢快照。"""

    port_id: str
    tier: ShipyardTier
    harbor_depth: HarborDepth
    shipyard_regions: tuple[str, ...]
    max_active_orders: int
    active_order_count: int
    free_order_slots: int
    slipways: int
    building_count: int
    waiting_slipway_count: int
    ready_for_pickup_count: int
    price_multiplier: Fraction
    speed_multiplier: Fraction
    buildable_ship_type_ids: tuple[str, ...]


@dataclass(frozen=True)
class ShipbuildingCancellationReceipt:
    """玩家開工前造船退單回執與雙邊會計沖銷明細。"""

    order_id: str
    port_id: str
    buyer_account: AccountId
    prepaid_price: Money
    spent_material_cost: Money
    refund_amount: Money
    sunk_loss_amount: Money
    cancelled_buy_order_ids: tuple[str, ...]
    cancelled_day: int


@dataclass(frozen=True)
class ShipbuildingClaimReceipt:
    """領取已完工新船並入列編隊回執。"""

    order_id: str
    port_id: str
    buyer_account: AccountId
    ship_id: str
    ship_type_id: str
    fleet_id: str
    created_new_fleet: bool
    crew_assigned: int
    claimed_day: int


@dataclass
class ShipbuildingOrder:
    """單筆造船廠造船訂單完整狀態。"""

    order_id: str
    port_id: str
    buyer_account: AccountId
    target_fleet_id: str | None
    capex_bucket_fleet_id: str | None
    ship_type_id: str
    status: ShipbuildingStatus
    prepaid_price_raw: int
    spent_material_cost_raw: int
    ordnance_outsourcing_cost_raw: int
    total_build_days: int
    remaining_build_days: int
    created_day: int
    created_tick: int
    created_seq: int
    approved_day: int | None = None
    activated_day: int | None = None
    materials_ready_day: int | None = None
    started_building_day: int | None = None
    ready_day: int | None = None
    ready_tick: int | None = None
    claimed_day: int | None = None
    cancelled_day: int | None = None
    physical_required_raw: dict[str, int] = field(default_factory=dict)
    physical_received_raw: dict[str, int] = field(default_factory=dict)
    physical_direct_buy_raw: dict[str, int] = field(default_factory=dict)
    physical_buy_order_raw: dict[str, int] = field(default_factory=dict)
    material_completed_day: dict[str, int] = field(default_factory=dict)
    last_arrival_good_id: str | None = None
    unactivated_materials: tuple[tuple[str, Fraction], ...] = ()
    buy_order_ids_by_good: dict[str, str] = field(default_factory=dict)
    has_escalated_buy_order: bool = False
    ready_for_slipway_seq: int | None = None
    claimed_ship_id: str | None = None
    claimed_fleet_id: str | None = None
    is_governor_priority: bool = False

    def remaining_material_raw(self, good_id: str) -> int:
        req = self.physical_required_raw.get(good_id, 0)
        recv = self.physical_received_raw.get(good_id, 0)
        return max(0, req - recv)

    def is_physical_complete(self) -> bool:
        for gid, req in self.physical_required_raw.items():
            if self.physical_received_raw.get(gid, 0) < req:
                return False
        return True


@dataclass
class ShipbuildingTelemetry:
    """L4C 動態造船全鏈路遙測統計（供 Scorecard 第八組 A / B / C 與 0 誤差對帳）。"""

    stage0_seek_days: list[int] = field(default_factory=list)
    stage1_gather_days: list[int] = field(default_factory=list)
    stage2_slipway_wait_days: list[int] = field(default_factory=list)
    stage3_build_days: list[int] = field(default_factory=list)
    stage4_pickup_days: list[int] = field(default_factory=list)

    orders_placed_by_port: dict[str, int] = field(default_factory=dict)
    orders_completed_by_port: dict[str, int] = field(default_factory=dict)
    orders_claimed_by_port: dict[str, int] = field(default_factory=dict)
    orders_cancelled_by_port: dict[str, int] = field(default_factory=dict)
    slot_full_rejections_by_port: dict[str, int] = field(default_factory=dict)
    slipway_occupied_days_by_port: dict[str, int] = field(default_factory=dict)
    slipway_capacity_days_by_port: dict[str, int] = field(default_factory=dict)
    revenue_by_port_raw: dict[str, int] = field(default_factory=dict)
    cogs_by_port_raw: dict[str, int] = field(default_factory=dict)
    ordnance_cost_by_port_raw: dict[str, int] = field(default_factory=dict)
    refunds_by_port_raw: dict[str, int] = field(default_factory=dict)
    direct_buy_by_port_good_raw: dict[tuple[str, str], int] = field(default_factory=dict)
    buy_order_by_port_good_raw: dict[tuple[str, str], int] = field(default_factory=dict)

    orders_placed_by_tier: dict[str, int] = field(default_factory=dict)
    orders_completed_by_tier: dict[str, int] = field(default_factory=dict)
    orders_claimed_by_tier: dict[str, int] = field(default_factory=dict)
    orders_cancelled_by_tier: dict[str, int] = field(default_factory=dict)
    slot_full_rejections_by_tier: dict[str, int] = field(default_factory=dict)
    slipway_occupied_days_by_tier: dict[str, int] = field(default_factory=dict)
    slipway_capacity_days_by_tier: dict[str, int] = field(default_factory=dict)
    revenue_by_tier_raw: dict[str, int] = field(default_factory=dict)
    cogs_by_tier_raw: dict[str, int] = field(default_factory=dict)
    ordnance_cost_by_tier_raw: dict[str, int] = field(default_factory=dict)
    refunds_by_tier_raw: dict[str, int] = field(default_factory=dict)
    direct_buy_by_tier_raw: dict[str, int] = field(default_factory=dict)
    buy_order_by_tier_raw: dict[str, int] = field(default_factory=dict)

    demanded_by_good_raw: dict[str, int] = field(default_factory=dict)
    direct_buy_by_good_raw: dict[str, int] = field(default_factory=dict)
    buy_order_by_good_raw: dict[str, int] = field(default_factory=dict)
    last_arrival_bottleneck_by_good: dict[str, int] = field(default_factory=dict)
    gather_days_by_good: dict[str, list[int]] = field(default_factory=dict)

    overdue_pickup_redirects: int = 0
    seek_order_redirects: int = 0
    illegal_shipbuilding_violation_count: int = 0
    escalated_orders_count: int = 0
    max_escalation_multiplier_reached: Fraction | None = None

    total_prepaid_raw: int = 0
    total_refunded_raw: int = 0
    total_ordnance_outflow_raw: int = 0
    total_direct_buy_outflow_raw: int = 0
    total_buy_order_outflow_raw: int = 0
    total_margin_split_outflow_raw: int = 0
    dockyard_wallet_expected_net_raw: int = 0


class ShipbuildingManager:
    """全圖港口三級造船廠、吃實體建材造船佇列、軍械外包與退單／交船控制器。"""

    def __init__(
        self,
        *,
        config: ShipbuildingConfig,
        facilities: Mapping[str, PortShipyardFacility],
        ship_types: Mapping[str, ShipTypeSpec],
        build_materials_by_ship_type: Mapping[str, Mapping[str, Fraction]],
        active_goods: frozenset[str],
        base_prices: Mapping[str, Fraction],
        money_scale: int,
        qty_scale: int,
        hull_scale: int,
    ) -> None:
        if not facilities:
            raise ValueError("ShipbuildingManager requires at least one port facility")
        if not ship_types:
            raise ValueError("ShipbuildingManager requires at least one ship_type")
        _require_non_bool_int(money_scale, "money_scale")
        _require_non_bool_int(qty_scale, "qty_scale")
        _require_non_bool_int(hull_scale, "hull_scale")
        if money_scale < 1 or qty_scale < 1 or hull_scale < 1:
            raise ValueError("money_scale, qty_scale, hull_scale must be >= 1")

        self._config = config
        self._facilities: dict[str, PortShipyardFacility] = {
            pid: facilities[pid] for pid in sorted(facilities.keys())
        }
        self._ship_types: dict[str, ShipTypeSpec] = {
            stid: ship_types[stid] for stid in sorted(ship_types.keys())
        }
        self._build_materials: dict[str, dict[str, Fraction]] = {}
        for stid in self._ship_types:
            mats = build_materials_by_ship_type.get(stid, {})
            self._build_materials[stid] = {
                gid: mats[gid] for gid in sorted(mats.keys()) if mats[gid] > 0
            }
        self._active_goods = active_goods
        self._base_prices = dict(base_prices)
        self._money_scale = money_scale
        self._qty_scale = qty_scale
        self._hull_scale = hull_scale

        self._orders: dict[str, ShipbuildingOrder] = {}
        self._orders_by_port: dict[str, list[str]] = {
            pid: [] for pid in self._facilities
        }
        self._pending_order_ids: list[str] = []
        self._next_order_seq = 1
        self._next_slipway_seq = 1
        self._telemetry = ShipbuildingTelemetry()

    @property
    def config(self) -> ShipbuildingConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    @property
    def telemetry(self) -> ShipbuildingTelemetry:
        return self._telemetry

    @property
    def ship_types(self) -> Mapping[str, ShipTypeSpec]:
        return self._ship_types

    @property
    def active_goods(self) -> frozenset[str]:
        return self._active_goods

    @property
    def physical_material_good_ids(self) -> tuple[str, ...]:
        """動態彙整所有可建船型實際列有且已於模擬啟用之實體建材貨物編號。"""
        goods: set[str] = set()
        for stid, st in self._ship_types.items():
            if not st.buildable:
                continue
            for gid in self._build_materials.get(stid, ()):
                if gid in self._active_goods:
                    goods.add(gid)
        return tuple(sorted(goods))

    def list_port_ids(self) -> tuple[str, ...]:
        return tuple(sorted(self._facilities.keys()))

    def facility_of(self, port_id: str) -> PortShipyardFacility:
        if port_id not in self._facilities:
            raise KeyError(f"No shipyard facility registered at port {port_id!r}")
        return self._facilities[port_id]

    def has_pending_orders(self) -> bool:
        """O(1) 檢查是否有尚待於次個 tick 啟動籌料之 PENDING 造船單。"""
        return bool(self._pending_order_ids)

    def upgrade_tier(
        self, port_id: str, new_tier: ShipyardTier | str
    ) -> ShipyardTier:
        """運行期升級港口造船廠等級（僅允許往更高等級升級；L4C 嚴禁由城市 AI 自動呼叫）。"""
        fac = self.facility_of(port_id)
        resolved = (
            new_tier
            if isinstance(new_tier, ShipyardTier)
            else ShipyardTier(str(new_tier))
        )
        if _SHIPYARD_TIER_RANK[resolved] < _SHIPYARD_TIER_RANK[fac.tier]:
            raise ValueError(
                f"Cannot downgrade shipyard at {port_id!r} from {fac.tier.value} "
                f"to {resolved.value}"
            )
        fac.tier = resolved
        return fac.tier

    def check_eligibility(
        self,
        port_id: str,
        ship_type_id: str,
        *,
        harbor_depth: HarborDepth,
    ) -> tuple[bool, str | None]:
        """動態檢核港口與船型之可建性、吃水深度限制與地域產地約束。"""
        fac = self.facility_of(port_id)
        st = self._ship_types.get(ship_type_id)
        if st is None:
            return (False, "unknown_ship_type")
        if not st.buildable or st.build_days < 1:
            return (False, "not_buildable")
        if st.draft_class is DraftClass.DEEP and harbor_depth is HarborDepth.SHALLOW:
            return (False, "shallow_port_forbids_deep_ship")
        is_trade = st.ship_role in AI_MERCHANT_SHIP_ROLES
        if not is_trade and self._config.enforce_warship_origin_region:
            if not st.origin_region or st.origin_region not in fac.shipyard_regions:
                return (False, "warship_origin_region_mismatch")
        if is_trade and self._config.enforce_trade_ship_origin_region:
            if not st.origin_region or st.origin_region not in fac.shipyard_regions:
                return (False, "trade_ship_origin_region_mismatch")
        return (True, None)

    def get_order(self, order_id: str) -> ShipbuildingOrder:
        if order_id not in self._orders:
            raise KeyError(f"Shipbuilding order not found: {order_id!r}")
        return self._orders[order_id]

    def list_orders(
        self,
        *,
        port_id: str | None = None,
        buyer_account: AccountId | None = None,
        target_fleet_id: str | None = None,
        status: ShipbuildingStatus | None = None,
    ) -> tuple[ShipbuildingOrder, ...]:
        """按立項流水號確定性列出造船訂單。"""
        ids: Iterable[str] = (
            self._orders_by_port.get(port_id, ())
            if port_id is not None
            else sorted(self._orders.keys())
        )
        matched: list[ShipbuildingOrder] = []
        for oid in ids:
            order = self._orders[oid]
            if buyer_account is not None and order.buyer_account != buyer_account:
                continue
            if target_fleet_id is not None and order.target_fleet_id != target_fleet_id:
                continue
            if status is not None and order.status is not status:
                continue
            matched.append(order)
        matched.sort(key=lambda o: (o.created_seq, o.order_id))
        return tuple(matched)

    def active_slot_count(self, port_id: str) -> int:
        """計入 PENDING | GATHERING_MATERIALS | WAITING_SLIPWAY | BUILDING 之接單佔位數。"""
        self.facility_of(port_id)
        return sum(
            1
            for oid in self._orders_by_port[port_id]
            if self._orders[oid].status in ACTIVE_SLOT_STATUSES
        )

    def active_order_count_for_port(self, port_id: str) -> int:
        """回傳指定港口目前佔用排隊／籌料／候台／施工名額之活躍造船單數。"""
        return self.active_slot_count(port_id)

    def building_count(self, port_id: str) -> int:
        """僅計入正在施工船台 BUILDING 狀態之船隻數。"""
        self.facility_of(port_id)
        return sum(
            1
            for oid in self._orders_by_port[port_id]
            if self._orders[oid].status is ShipbuildingStatus.BUILDING
        )

    def has_free_order_slot(self, port_id: str) -> bool:
        fac = self.facility_of(port_id)
        return self.active_slot_count(port_id) < fac.max_active_orders(self._config)

    def open_orders_for_owner_count(self, owner_account: AccountId) -> int:
        return sum(
            1
            for order in self._orders.values()
            if order.buyer_account == owner_account
            and order.status in OPEN_ORDER_STATUSES
        )

    def open_orders_for_fleet_count(self, fleet_id: str) -> int:
        return sum(
            1
            for order in self._orders.values()
            if order.target_fleet_id == fleet_id
            and order.status in OPEN_ORDER_STATUSES
        )

    def ready_orders_for_fleet(self, fleet_id: str) -> tuple[ShipbuildingOrder, ...]:
        ready = [
            order
            for order in self._orders.values()
            if order.target_fleet_id == fleet_id
            and order.status is ShipbuildingStatus.READY_FOR_PICKUP
        ]
        ready.sort(key=lambda o: (o.created_seq, o.order_id))
        return tuple(ready)

    def compute_player_material_shortfalls(
        self,
        port_id: str,
        buyer_account: AccountId,
        *,
        local_warehouse_stock_raw: Mapping[str, int] | None = None,
    ) -> dict[str, int]:
        """彙整指定玩家於本港 PENDING（排隊中）與 GATHERING_MATERIALS（籌料中）造船單之淨缺料量。

        若傳入 local_warehouse_stock_raw，則扣除玩家本地商棧現有存量後回傳尚缺量（>= 0）。
        """
        totals: dict[str, int] = {}
        for status in (
            ShipbuildingStatus.PENDING,
            ShipbuildingStatus.GATHERING_MATERIALS,
        ):
            for order in self.list_orders(
                port_id=port_id,
                buyer_account=buyer_account,
                status=status,
            ):
                for gid in order.physical_required_raw:
                    rem_raw = order.remaining_material_raw(gid)
                    if rem_raw > 0:
                        totals[gid] = totals.get(gid, 0) + rem_raw
        if local_warehouse_stock_raw is not None:
            net: dict[str, int] = {}
            for gid in sorted(totals.keys()):
                have_raw = max(0, int(local_warehouse_stock_raw.get(gid, 0)))
                short_raw = max(0, totals[gid] - have_raw)
                if short_raw > 0:
                    net[gid] = short_raw
            return net
        return {gid: totals[gid] for gid in sorted(totals.keys())}

    def inspect_shipyard(
        self, port_id: str, *, harbor_depth: HarborDepth
    ) -> ShipyardInspectionSnapshot:
        """查詢單一港口造船廠等級、接單空位、船台占用與當前可建船型。"""
        fac = self.facility_of(port_id)
        max_slots = fac.max_active_orders(self._config)
        active_cnt = self.active_slot_count(port_id)
        bld_cnt = self.building_count(port_id)
        wait_cnt = sum(
            1
            for oid in self._orders_by_port[port_id]
            if self._orders[oid].status is ShipbuildingStatus.WAITING_SLIPWAY
        )
        ready_cnt = sum(
            1
            for oid in self._orders_by_port[port_id]
            if self._orders[oid].status is ShipbuildingStatus.READY_FOR_PICKUP
        )
        buildable_ids = tuple(
            stid
            for stid in sorted(self._ship_types.keys())
            if self.check_eligibility(port_id, stid, harbor_depth=harbor_depth)[0]
        )
        return ShipyardInspectionSnapshot(
            port_id=port_id,
            tier=fac.tier,
            harbor_depth=harbor_depth,
            shipyard_regions=tuple(sorted(fac.shipyard_regions)),
            max_active_orders=max_slots,
            active_order_count=active_cnt,
            free_order_slots=max(0, max_slots - active_cnt),
            slipways=fac.slipways(self._config),
            building_count=bld_cnt,
            waiting_slipway_count=wait_cnt,
            ready_for_pickup_count=ready_cnt,
            price_multiplier=fac.price_multiplier,
            speed_multiplier=fac.speed_multiplier,
            buildable_ship_type_ids=buildable_ids,
        )

    def quote_order(
        self,
        port_id: str,
        ship_type_id: str,
        *,
        harbor_depth: HarborDepth,
        is_governor_priority: bool = False,
        cash_fee_multiplier: Fraction = Fraction(1, 1),
    ) -> ShipbuildingQuote:
        """依船型、船廠費率、商首現金費折扣與貨物 active_in_simulation 狀態試算造船報價、工期與材料清單。"""
        _require_fraction(cash_fee_multiplier, "cash_fee_multiplier")
        if cash_fee_multiplier < 0:
            raise ValueError(
                f"cash_fee_multiplier must be >= 0, got {cash_fee_multiplier}"
            )
        _ = is_governor_priority
        fac = self.facility_of(port_id)
        st = self._ship_types.get(ship_type_id)
        if st is None:
            raise KeyError(f"Unknown ship_type_id: {ship_type_id!r}")
        eligible, reason = self.check_eligibility(
            port_id, ship_type_id, harbor_depth=harbor_depth
        )
        price_frac = st.effective_reference_price * fac.price_multiplier
        if cash_fee_multiplier != 1:
            price_frac = price_frac * cash_fee_multiplier
        prepaid = Money.from_fraction(
            price_frac,
            self._money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        eff_days = (
            max(1, _ceil_fraction_to_int(Fraction(st.build_days, 1) / fac.speed_multiplier))
            if st.build_days >= 1
            else 0
        )
        raw_mats = self._build_materials.get(ship_type_id, {})
        phys_list: list[tuple[str, Quantity]] = []
        unact_list: list[tuple[str, Fraction]] = []
        ordnance_raw = 0
        for gid in sorted(raw_mats.keys()):
            qty_frac = raw_mats[gid]
            if gid in self._active_goods:
                q = Quantity.from_fraction_ceil(qty_frac, self._qty_scale)
                if q.raw > 0:
                    phys_list.append((gid, q))
            else:
                unact_list.append((gid, qty_frac))
                base_px = self._base_prices.get(gid)
                if base_px is None:
                    raise KeyError(f"Missing base_price for unactivated material {gid!r}")
                item_cost = Money.from_fraction(
                    qty_frac * base_px * self._config.unactivated_material_cost_multiplier,
                    self._money_scale,
                    rounding=MoneyRounding.CITY_RECEIVES,
                )
                ordnance_raw += item_cost.raw

        return ShipbuildingQuote(
            port_id=port_id,
            ship_type_id=ship_type_id,
            eligible=eligible,
            rejection_reason=reason,
            prepaid_price=prepaid,
            total_build_days=eff_days,
            physical_materials=tuple(phys_list),
            unactivated_materials=tuple(unact_list),
            estimated_ordnance_outsource_cost=Money(
                raw=ordnance_raw, scale=self._money_scale
            ),
        )

    def place_order(
        self,
        *,
        world: MultiCityWorld,
        port_id: str,
        buyer_account: AccountId,
        ship_type_id: str,
        target_fleet_id: str | None = None,
        approved_day: int | None = None,
        enforce_concurrent_limits: bool = False,
        max_ships_per_fleet: int | None = None,
        is_governor_priority: bool = False,
        cash_fee_multiplier: Fraction = Fraction(1, 1),
    ) -> ShipbuildingOrder:
        """向指定港口造船廠預付全額訂金並立項為 PENDING（同 tick 暫停期絕不提前買料或觸碰火星池）。"""
        if not self._config.enabled:
            raise RuntimeError("Shipbuilding is disabled")
        if buyer_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            raise ValueError(
                f"Shipbuilding buyer must be PLAYER or TRADER, got {buyer_account.account_type.value}"
            )
        if not isinstance(is_governor_priority, bool):
            raise TypeError("is_governor_priority must be bool")

        fac = self.facility_of(port_id)
        harbor_depth = (
            world.harbor_lighterage_manager.harbor_depth_of(port_id)
            if world.harbor_lighterage_manager is not None
            else HarborDepth.DEEP
        )
        quote = self.quote_order(
            port_id,
            ship_type_id,
            harbor_depth=harbor_depth,
            is_governor_priority=is_governor_priority,
            cash_fee_multiplier=cash_fee_multiplier,
        )
        if not quote.eligible:
            raise ShipbuildingEligibilityError(
                f"Port {port_id!r} ({harbor_depth.value}) cannot build {ship_type_id!r}: "
                f"{quote.rejection_reason}"
            )
        pg = getattr(world, "polity_governance", None)
        if pg is not None and pg.enabled:
            st = self._ship_types[ship_type_id]
            if st.ship_role not in AI_MERCHANT_SHIP_ROLES:
                allowed, ws_reason = pg.can_commission_warship(port_id, buyer_account)
                if not allowed:
                    raise ShipbuildingEligibilityError(ws_reason)

        max_slots = fac.max_active_orders(self._config)
        if self.active_slot_count(port_id) >= max_slots:
            tier_key = fac.tier.value
            self._telemetry.slot_full_rejections_by_port[port_id] = (
                self._telemetry.slot_full_rejections_by_port.get(port_id, 0) + 1
            )
            self._telemetry.slot_full_rejections_by_tier[tier_key] = (
                self._telemetry.slot_full_rejections_by_tier.get(tier_key, 0) + 1
            )
            raise ShipyardCapacityFullError(
                f"Shipyard at {port_id!r} ({tier_key}) reached max_active_orders={max_slots}"
            )

        if target_fleet_id is not None:
            fl = world.fleet_registry.get_fleet(target_fleet_id)
            if fl.owner_account != buyer_account:
                raise FleetOwnershipError(
                    f"Target fleet {target_fleet_id!r} belongs to {fl.owner_account}, not {buyer_account}"
                )
            if (
                max_ships_per_fleet is not None
                and len(fl.ships) + self.open_orders_for_fleet_count(target_fleet_id)
                >= max_ships_per_fleet
            ):
                raise ValueError(
                    f"Fleet {target_fleet_id!r} would exceed max_ships_per_fleet={max_ships_per_fleet}"
                )

        if enforce_concurrent_limits:
            if (
                self.open_orders_for_owner_count(buyer_account)
                >= self._config.max_concurrent_orders_per_trader
            ):
                raise ValueError(
                    f"Buyer {buyer_account} reached max_concurrent_orders_per_trader"
                )
            if (
                target_fleet_id is not None
                and self.open_orders_for_fleet_count(target_fleet_id)
                >= self._config.max_concurrent_orders_per_fleet
            ):
                raise ValueError(
                    f"Fleet {target_fleet_id!r} reached max_concurrent_orders_per_fleet"
                )

        round_idx = world.active_round_index
        seq = self._next_order_seq
        order_id = f"sb_{port_id}_{seq:06d}"
        while order_id in self._orders:
            seq += 1
            order_id = f"sb_{port_id}_{seq:06d}"

        if quote.prepaid_price.raw > 0:
            world.ledger.transfer(
                round_idx,
                TransferSpec(
                    category=MoneyFlowCategory.SHIP_PURCHASE,
                    from_account=buyer_account,
                    to_account=fac.owner_account,
                    amount=quote.prepaid_price,
                    nature=ExpenseNature.ACTIVE,
                    memo=f"shipbuilding_order:{order_id}:{ship_type_id}",
                ),
            )
            world.ledger.assert_conservation()

        if world.accounting_engine is not None:
            world.accounting_engine.record_shipbuilding_prepayment(
                buyer_account=buyer_account,
                target_fleet_id=target_fleet_id,
                dockyard_account=fac.owner_account,
                amount_raw=quote.prepaid_price.raw,
            )

        self._next_order_seq = seq + 1
        phys_req = {gid: qty.raw for gid, qty in quote.physical_materials}
        phys_recv = {gid: 0 for gid in phys_req}
        phys_direct = {gid: 0 for gid in phys_req}
        phys_bo = {gid: 0 for gid in phys_req}

        order = ShipbuildingOrder(
            order_id=order_id,
            port_id=port_id,
            buyer_account=buyer_account,
            target_fleet_id=target_fleet_id,
            capex_bucket_fleet_id=target_fleet_id,
            ship_type_id=ship_type_id,
            status=ShipbuildingStatus.PENDING,
            prepaid_price_raw=quote.prepaid_price.raw,
            spent_material_cost_raw=0,
            ordnance_outsourcing_cost_raw=0,
            total_build_days=quote.total_build_days,
            remaining_build_days=quote.total_build_days,
            created_day=round_idx,
            created_tick=world.current_tick,
            created_seq=seq,
            approved_day=approved_day,
            physical_required_raw=phys_req,
            physical_received_raw=phys_recv,
            physical_direct_buy_raw=phys_direct,
            physical_buy_order_raw=phys_bo,
            unactivated_materials=quote.unactivated_materials,
            is_governor_priority=is_governor_priority,
        )
        self._orders[order_id] = order
        self._orders_by_port[port_id].append(order_id)
        self._pending_order_ids.append(order_id)

        tier_key = fac.tier.value
        tel = self._telemetry
        tel.orders_placed_by_port[port_id] = tel.orders_placed_by_port.get(port_id, 0) + 1
        tel.orders_placed_by_tier[tier_key] = tel.orders_placed_by_tier.get(tier_key, 0) + 1
        tel.total_prepaid_raw += quote.prepaid_price.raw
        tel.revenue_by_port_raw[port_id] = (
            tel.revenue_by_port_raw.get(port_id, 0) + quote.prepaid_price.raw
        )
        tel.revenue_by_tier_raw[tier_key] = (
            tel.revenue_by_tier_raw.get(tier_key, 0) + quote.prepaid_price.raw
        )
        if fac.owner_account.account_type is AccountType.DOCKYARD:
            tel.dockyard_wallet_expected_net_raw += quote.prepaid_price.raw
        for gid, req_raw in phys_req.items():
            tel.demanded_by_good_raw[gid] = tel.demanded_by_good_raw.get(gid, 0) + req_raw
        if approved_day is not None:
            tel.stage0_seek_days.append(max(0, round_idx - approved_day))

        return order

    def _source_city_surplus_for_order(
        self,
        *,
        order: ShipbuildingOrder,
        city: SingleCitySimulation,
        round_index: int,
        today_new_output_raw: Mapping[str, int],
        post_missing_buy_orders: bool,
    ) -> bool:
        """向本城倉庫（保留 5 天底倉＋排除當日步驟 6 新產＋禮讓城市建築工地）五段積分直購實體建材。"""
        fac = self.facility_of(order.port_id)
        tier_key = fac.tier.value
        tel = self._telemetry
        safety_days = self._config.city_safety_reserve_days
        daily_cons = city.market.daily_consumption
        zero_qty = Quantity.zero(self._qty_scale)

        for gid in sorted(order.physical_required_raw.keys()):
            rem_raw = order.remaining_material_raw(gid)
            if rem_raw <= 0:
                continue

            if not city.has_gathering_city_construction_for_good(gid):
                new_out_raw = today_new_output_raw.get(gid, 0)
                stock_raw = city.city_warehouse.quantity_of(gid).raw
                eligible_stock_raw = max(0, stock_raw - new_out_raw)
                reserve_qty = (
                    Quantity.from_fraction_ceil(
                        daily_cons.consumption_of(gid) * safety_days, self._qty_scale
                    )
                    if safety_days > 0
                    else zero_qty
                )
                surplus_raw = max(0, eligible_stock_raw - reserve_qty.raw)
                pull_raw = min(rem_raw, surplus_raw)
                if pull_raw > 0:
                    pull_qty = Quantity(raw=pull_raw, scale=self._qty_scale)
                    receipt = city.market.execute_shipyard_direct_buy(
                        round_index=round_index,
                        buyer_account=fac.owner_account,
                        good_id=gid,
                        quantity=pull_qty,
                        memo=f"shipbuilding_direct:{order.order_id}:{gid}",
                    )
                    city.record_shipbuilding_consumed(gid, pull_raw)
                    paid_raw = receipt.quote.trade_amount.raw
                    order.physical_received_raw[gid] = (
                        order.physical_received_raw.get(gid, 0) + pull_raw
                    )
                    order.physical_direct_buy_raw[gid] = (
                        order.physical_direct_buy_raw.get(gid, 0) + pull_raw
                    )
                    order.spent_material_cost_raw += paid_raw

                    tel.direct_buy_by_good_raw[gid] = (
                        tel.direct_buy_by_good_raw.get(gid, 0) + pull_raw
                    )
                    tel.direct_buy_by_port_good_raw[(order.port_id, gid)] = (
                        tel.direct_buy_by_port_good_raw.get((order.port_id, gid), 0)
                        + pull_raw
                    )
                    tel.direct_buy_by_tier_raw[tier_key] = (
                        tel.direct_buy_by_tier_raw.get(tier_key, 0) + pull_raw
                    )
                    tel.total_direct_buy_outflow_raw += paid_raw
                    tel.cogs_by_port_raw[order.port_id] = (
                        tel.cogs_by_port_raw.get(order.port_id, 0) + paid_raw
                    )
                    tel.cogs_by_tier_raw[tier_key] = (
                        tel.cogs_by_tier_raw.get(tier_key, 0) + paid_raw
                    )
                    if fac.owner_account.account_type is AccountType.DOCKYARD:
                        tel.dockyard_wallet_expected_net_raw -= paid_raw

                    existing_bo = order.buy_order_ids_by_good.get(gid)
                    if existing_bo is not None and city.buy_order_book.has_order(existing_bo):
                        updated_bo = city.buy_order_book.reduce_order(existing_bo, pull_qty)
                        if updated_bo is None:
                            order.buy_order_ids_by_good.pop(gid, None)

                    if order.remaining_material_raw(gid) == 0:
                        order.material_completed_day[gid] = round_index
                        order.last_arrival_good_id = gid
                        start_day = (
                            order.activated_day
                            if order.activated_day is not None
                            else order.created_day
                        )
                        tel.gather_days_by_good.setdefault(gid, []).append(
                            max(0, round_index - start_day)
                        )

            still_rem_raw = order.remaining_material_raw(gid)
            if (
                post_missing_buy_orders
                and still_rem_raw > 0
                and gid not in order.buy_order_ids_by_good
            ):
                base_px = self._base_prices[gid]
                max_price = base_px * self._config.buy_order_price_multiplier
                max_dynamic_px = Money.from_fraction(
                    base_px * self._config.buy_order_max_price_multiplier,
                    self._money_scale,
                    rounding=MoneyRounding.CITY_RECEIVES,
                ).to_fraction()
                if isinstance(city.market.price_model, FiveBandPriceModel):
                    good_ceiling = city.market.price_model.profile_of(gid).price_ceiling
                    if max_dynamic_px > good_ceiling:
                        max_dynamic_px = good_ceiling
                bo = city.buy_order_book.create_order(
                    owner_account=fac.owner_account,
                    purpose=BuyOrderPurpose.SHIPBUILDING,
                    target_id=order.order_id,
                    good_id=gid,
                    quantity=Quantity(raw=still_rem_raw, scale=self._qty_scale),
                    max_unit_price=max_price,
                    priority_rank=self._config.buy_order_priority_rank,
                    created_day=round_index,
                    destination_warehouse_id=None,
                    market_premium_multiplier=self._config.buy_order_market_premium_multiplier,
                    max_dynamic_unit_price=max_dynamic_px,
                )
                order.buy_order_ids_by_good[gid] = bo.order_id

        return order.is_physical_complete()

    def _complete_material_gathering(
        self, order: ShipbuildingOrder, *, current_day: int
    ) -> None:
        order.status = ShipbuildingStatus.WAITING_SLIPWAY
        order.materials_ready_day = current_day
        seq = self._next_slipway_seq
        self._next_slipway_seq = seq + 1
        order.ready_for_slipway_seq = seq

        start_day = (
            order.activated_day if order.activated_day is not None else order.created_day
        )
        self._telemetry.stage1_gather_days.append(max(0, current_day - start_day))
        if order.last_arrival_good_id is not None:
            gid = order.last_arrival_good_id
            self._telemetry.last_arrival_bottleneck_by_good[gid] = (
                self._telemetry.last_arrival_bottleneck_by_good.get(gid, 0) + 1
            )

    def _enter_building(
        self, order: ShipbuildingOrder, world: MultiCityWorld, *, current_day: int
    ) -> None:
        """造船單排上空施工船台並於該瞬間扣付未啟用軍械外包費給 MARS_POOL。"""
        fac = self.facility_of(order.port_id)
        tier_key = fac.tier.value
        tel = self._telemetry

        order.status = ShipbuildingStatus.BUILDING
        order.started_building_day = current_day
        wait_start = (
            order.materials_ready_day
            if order.materials_ready_day is not None
            else current_day
        )
        tel.stage2_slipway_wait_days.append(max(0, current_day - wait_start))

        ordnance_raw = 0
        for gid, qty_frac in order.unactivated_materials:
            if gid in self._active_goods:
                continue
            base_px = self._base_prices[gid]
            item_money = Money.from_fraction(
                qty_frac * base_px * self._config.unactivated_material_cost_multiplier,
                self._money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            )
            ordnance_raw += item_money.raw

        if ordnance_raw > 0:
            ordnance_money = Money(raw=ordnance_raw, scale=self._money_scale)
            world.ledger.transfer(
                current_day,
                TransferSpec(
                    category=MoneyFlowCategory.SHIP_PURCHASE,
                    from_account=fac.owner_account,
                    to_account=MARS_POOL_ACCOUNT,
                    amount=ordnance_money,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"shipbuilding_ordnance:{order.order_id}",
                ),
            )
            world.ledger.assert_conservation()
            if world.accounting_engine is not None:
                world.accounting_engine.record_shipbuilding_ordnance_cost(
                    dockyard_account=fac.owner_account,
                    cost_raw=ordnance_raw,
                )
            order.ordnance_outsourcing_cost_raw += ordnance_raw
            tel.total_ordnance_outflow_raw += ordnance_raw
            tel.ordnance_cost_by_port_raw[order.port_id] = (
                tel.ordnance_cost_by_port_raw.get(order.port_id, 0) + ordnance_raw
            )
            tel.ordnance_cost_by_tier_raw[tier_key] = (
                tel.ordnance_cost_by_tier_raw.get(tier_key, 0) + ordnance_raw
            )
            tel.cogs_by_port_raw[order.port_id] = (
                tel.cogs_by_port_raw.get(order.port_id, 0) + ordnance_raw
            )
            tel.cogs_by_tier_raw[tier_key] = (
                tel.cogs_by_tier_raw.get(tier_key, 0) + ordnance_raw
            )
            if fac.owner_account.account_type is AccountType.DOCKYARD:
                tel.dockyard_wallet_expected_net_raw -= ordnance_raw

    def _promote_waiting_slipways(
        self, port_id: str, world: MultiCityWorld, *, current_day: int
    ) -> int:
        fac = self.facility_of(port_id)
        max_slipways = fac.slipways(self._config)
        occupied = self.building_count(port_id)
        if occupied >= max_slipways:
            return 0
        waiting = [
            self._orders[oid]
            for oid in self._orders_by_port[port_id]
            if self._orders[oid].status is ShipbuildingStatus.WAITING_SLIPWAY
        ]
        waiting.sort(
            key=lambda o: (
                not o.is_governor_priority,
                o.ready_for_slipway_seq if o.ready_for_slipway_seq is not None else o.created_seq,
                o.order_id,
            )
        )
        promoted = 0
        for order in waiting:
            if occupied >= max_slipways:
                break
            self._enter_building(order, world, current_day=current_day)
            occupied += 1
            promoted += 1
        return promoted

    def _finish_building_order(
        self, order: ShipbuildingOrder, world: MultiCityWorld, *, day_index: int
    ) -> None:
        """船隻完工下水轉入 READY_FOR_PICKUP，立即釋放船台與接單槽位。"""
        fac = self.facility_of(order.port_id)
        tier_key = fac.tier.value
        tel = self._telemetry

        order.status = ShipbuildingStatus.READY_FOR_PICKUP
        order.ready_day = day_index
        order.ready_tick = world.current_tick
        tel.stage3_build_days.append(order.total_build_days)
        tel.orders_completed_by_port[order.port_id] = (
            tel.orders_completed_by_port.get(order.port_id, 0) + 1
        )
        tel.orders_completed_by_tier[tier_key] = (
            tel.orders_completed_by_tier.get(tier_key, 0) + 1
        )

        # 若港塢設有市政金庫／政權／火星池分帳，於完工結案時就淨利做被動分帳
        if fac.dockyard_share < Fraction(1):
            net_margin_raw = max(
                0,
                order.prepaid_price_raw
                - order.spent_material_cost_raw
                - order.ordnance_outsourcing_cost_raw,
            )
            if net_margin_raw > 0:
                splits: tuple[tuple[AccountId, Fraction], ...] = (
                    (fac.city_treasury_account, fac.city_share),
                    (fac.gov_account, fac.gov_share),
                    (MARS_POOL_ACCOUNT, fac.mars_share),
                )
                for recipient, share in splits:
                    if share <= 0 or recipient == fac.owner_account:
                        continue
                    part_frac = Fraction(net_margin_raw, 1) * share
                    part_raw = (
                        part_frac.numerator // part_frac.denominator
                        if part_frac > 0
                        else 0
                    )
                    if part_raw <= 0:
                        continue
                    part_money = Money(raw=part_raw, scale=self._money_scale)
                    world.ledger.transfer(
                        day_index,
                        TransferSpec(
                            category=MoneyFlowCategory.SHIP_PURCHASE,
                            from_account=fac.owner_account,
                            to_account=recipient,
                            amount=part_money,
                            nature=ExpenseNature.PASSIVE,
                            memo=f"shipbuilding_split:{order.order_id}",
                        ),
                    )
                    if world.accounting_engine is not None:
                        world.accounting_engine.record_shipbuilding_margin_split(
                            dockyard_account=fac.owner_account,
                            recipient_account=recipient,
                            amount_raw=part_raw,
                        )
                    tel.total_margin_split_outflow_raw += part_raw
                    if fac.owner_account.account_type is AccountType.DOCKYARD:
                        tel.dockyard_wallet_expected_net_raw -= part_raw
                    if recipient.account_type is AccountType.DOCKYARD:
                        tel.dockyard_wallet_expected_net_raw += part_raw
                world.ledger.assert_conservation()

    def activate_pending_orders(
        self, world: MultiCityWorld, *, current_day: int, current_tick: int
    ) -> tuple[str, ...]:
        """於 advance_tick() 開頭啟動前一刻下單之 PENDING 造船單（保護同 tick 暫停手滑無損退單）。"""
        del current_tick
        if not self._config.enabled or not self._pending_order_ids:
            return ()

        pending_ids = sorted(
            self._pending_order_ids,
            key=lambda oid: (self._orders[oid].created_seq, oid),
        )
        self._pending_order_ids.clear()
        activated: list[str] = []
        ports_with_ready_slipways: set[str] = set()

        for oid in pending_ids:
            order = self._orders.get(oid)
            if order is None or order.status is not ShipbuildingStatus.PENDING:
                continue
            order.status = ShipbuildingStatus.GATHERING_MATERIALS
            order.activated_day = current_day
            city = world.get_city(order.port_id)
            all_ready = self._source_city_surplus_for_order(
                order=order,
                city=city,
                round_index=current_day,
                today_new_output_raw={},
                post_missing_buy_orders=True,
            )
            activated.append(oid)
            if all_ready:
                self._complete_material_gathering(order, current_day=current_day)
                ports_with_ready_slipways.add(order.port_id)

        for pid in sorted(ports_with_ready_slipways):
            self._promote_waiting_slipways(pid, world, current_day=current_day)

        return tuple(activated)

    def receive_buy_order_delivery(
        self,
        *,
        order_id: str,
        good_id: str,
        quantity: Quantity,
        gross_amount_raw: int,
        world: MultiCityWorld,
        current_day: int,
    ) -> None:
        """靠港商船向 SHIPBUILDING 急單交貨時即時更新造船料進度與嘗試上船台。"""
        order = self.get_order(order_id)
        if order.status is not ShipbuildingStatus.GATHERING_MATERIALS:
            raise ValueError(
                f"Shipbuilding order {order_id!r} is in status {order.status.value}, not gathering"
            )
        if quantity.scale != self._qty_scale:
            raise ValueError(
                f"Quantity scale {quantity.scale} != shipbuilding qty_scale {self._qty_scale}"
            )
        if quantity.raw <= 0:
            raise ValueError(f"Delivery quantity must be > 0, got raw={quantity.raw}")

        rem = order.remaining_material_raw(good_id)
        if quantity.raw > rem:
            raise ValueError(
                f"Shipbuilding delivery raw={quantity.raw} of {good_id!r} exceeds remaining {rem}"
            )

        fac = self.facility_of(order.port_id)
        tier_key = fac.tier.value
        tel = self._telemetry

        order.physical_received_raw[good_id] = (
            order.physical_received_raw.get(good_id, 0) + quantity.raw
        )
        order.physical_buy_order_raw[good_id] = (
            order.physical_buy_order_raw.get(good_id, 0) + quantity.raw
        )
        order.spent_material_cost_raw += gross_amount_raw

        tel.buy_order_by_good_raw[good_id] = (
            tel.buy_order_by_good_raw.get(good_id, 0) + quantity.raw
        )
        tel.buy_order_by_port_good_raw[(order.port_id, good_id)] = (
            tel.buy_order_by_port_good_raw.get((order.port_id, good_id), 0)
            + quantity.raw
        )
        tel.buy_order_by_tier_raw[tier_key] = (
            tel.buy_order_by_tier_raw.get(tier_key, 0) + quantity.raw
        )
        tel.total_buy_order_outflow_raw += gross_amount_raw
        tel.cogs_by_port_raw[order.port_id] = (
            tel.cogs_by_port_raw.get(order.port_id, 0) + gross_amount_raw
        )
        tel.cogs_by_tier_raw[tier_key] = (
            tel.cogs_by_tier_raw.get(tier_key, 0) + gross_amount_raw
        )
        if fac.owner_account.account_type is AccountType.DOCKYARD:
            tel.dockyard_wallet_expected_net_raw -= gross_amount_raw

        if order.remaining_material_raw(good_id) == 0:
            order.material_completed_day[good_id] = current_day
            order.last_arrival_good_id = good_id
            order.buy_order_ids_by_good.pop(good_id, None)
            start_day = (
                order.activated_day
                if order.activated_day is not None
                else order.created_day
            )
            tel.gather_days_by_good.setdefault(good_id, []).append(
                max(0, current_day - start_day)
            )

        if order.is_physical_complete():
            self._complete_material_gathering(order, current_day=current_day)
            self._promote_waiting_slipways(
                order.port_id, world, current_day=current_day
            )

    def run_daily_settlement_step(
        self,
        world: MultiCityWorld,
        *,
        day_index: int,
        pre_step9_by_city: Mapping[str, PreStep9CitySnapshot],
    ) -> None:
        """日終結算步驟 9.5（嚴格位於步驟 9 D1 之後、步驟 10 重算開盤價之前）：

        1. 統計當日船台稼動率並推進既有 BUILDING 訂單剩餘工期（完工即轉 READY_FOR_PICKUP 釋放槽位）；
        2. 為 GATHERING_MATERIALS 訂單（按立項先後集中填滿）向本城倉庫直購安全底倉以上剩貨
           （嚴禁動用當日步驟 6 新產出，並禮讓仍在籌料之城市建築工地）；
        3. 將已齊料等待中之 WAITING_SLIPWAY 訂單遞補排入空餘船台並於此時扣付未啟用軍械外包費。
        """
        if not self._config.enabled:
            return

        tel = self._telemetry
        for port_id in self.list_port_ids():
            fac = self._facilities[port_id]
            tier_key = fac.tier.value
            slipway_cap = fac.slipways(self._config)
            bld_orders = [
                self._orders[oid]
                for oid in self._orders_by_port[port_id]
                if self._orders[oid].status is ShipbuildingStatus.BUILDING
            ]
            occupied_now = len(bld_orders)

            tel.slipway_capacity_days_by_port[port_id] = (
                tel.slipway_capacity_days_by_port.get(port_id, 0) + slipway_cap
            )
            tel.slipway_occupied_days_by_port[port_id] = (
                tel.slipway_occupied_days_by_port.get(port_id, 0) + occupied_now
            )
            tel.slipway_capacity_days_by_tier[tier_key] = (
                tel.slipway_capacity_days_by_tier.get(tier_key, 0) + slipway_cap
            )
            tel.slipway_occupied_days_by_tier[tier_key] = (
                tel.slipway_occupied_days_by_tier.get(tier_key, 0) + occupied_now
            )

            # (a) 先推進既有施工中船台，避免新遞補者當日白扣 1 天工期
            bld_orders.sort(key=lambda o: (o.created_seq, o.order_id))
            for order in bld_orders:
                order.remaining_build_days = max(0, order.remaining_build_days - 1)
                if order.remaining_build_days == 0:
                    self._finish_building_order(order, world, day_index=day_index)

            # (b) 再依立項順序為等料中訂單向本城倉庫直購（排除當日步驟 6 新產出）
            gathering_orders = [
                self._orders[oid]
                for oid in self._orders_by_port[port_id]
                if self._orders[oid].status is ShipbuildingStatus.GATHERING_MATERIALS
            ]
            if gathering_orders:
                city = world.get_city(port_id)
                pre_snap = pre_step9_by_city.get(port_id)
                today_new_out_raw: dict[str, int] = {}
                if pre_snap is not None:
                    city_wh_id = city.city_warehouse.warehouse_id
                    for inv_rec in pre_snap.settlement.inventory_conservation:
                        if (
                            inv_rec.warehouse_id == city_wh_id
                            and inv_rec.new_output.raw > 0
                        ):
                            today_new_out_raw[inv_rec.good_id] = (
                                today_new_out_raw.get(inv_rec.good_id, 0)
                                + inv_rec.new_output.raw
                            )

                gathering_orders.sort(key=lambda o: (o.created_seq, o.order_id))
                for order in gathering_orders:
                    if self._source_city_surplus_for_order(
                        order=order,
                        city=city,
                        round_index=day_index,
                        today_new_output_raw=today_new_out_raw,
                        post_missing_buy_orders=False,
                    ):
                        self._complete_material_gathering(order, current_day=day_index)
                    else:
                        self._escalate_gathering_buy_orders(
                            order, city, day_index=day_index
                        )

            # (c) 最後將已齊料等待中之訂單遞補進空餘船台（當日不倒數工期，自明日起算第 1 天）
            self._promote_waiting_slipways(port_id, world, current_day=day_index)

    def _compute_buy_order_escalation_multiplier(
        self, *, gather_days: int
    ) -> Fraction:
        """依造船單已啟動籌料天數計算當日急單目標基準價倍率（含寬限期、步進階梯與封頂上限）。"""
        cfg = self._config
        if gather_days <= cfg.buy_order_escalation_grace_days:
            return cfg.buy_order_price_multiplier
        steps = (
            1
            + (gather_days - cfg.buy_order_escalation_grace_days - 1)
            // cfg.buy_order_escalation_step_days
        )
        target = (
            cfg.buy_order_price_multiplier
            + Fraction(steps, 1) * cfg.buy_order_escalation_step_increment
        )
        if target > cfg.buy_order_max_price_multiplier:
            return cfg.buy_order_max_price_multiplier
        return target

    def _escalate_gathering_buy_orders(
        self,
        order: ShipbuildingOrder,
        city: SingleCitySimulation,
        *,
        day_index: int,
    ) -> None:
        """於日終步驟 9.5 更新逾寬限期仍未齊料之 SHIPBUILDING 急單上限，並受貨物天花板價夾制。"""
        if order.status is not ShipbuildingStatus.GATHERING_MATERIALS:
            return
        if not order.buy_order_ids_by_good:
            return

        start_day = (
            order.activated_day
            if order.activated_day is not None
            else order.created_day
        )
        gather_days = max(0, day_index - start_day)
        mult = self._compute_buy_order_escalation_multiplier(gather_days=gather_days)
        if mult <= self._config.buy_order_price_multiplier:
            return

        ceil_model = (
            city.market.price_model
            if isinstance(city.market.price_model, FiveBandPriceModel)
            else None
        )
        triggered_now = False
        for gid in sorted(order.buy_order_ids_by_good.keys()):
            bo_id = order.buy_order_ids_by_good[gid]
            if not city.buy_order_book.has_order(bo_id):
                continue
            bo = city.buy_order_book.get_order(bo_id)
            if bo.purpose is not BuyOrderPurpose.SHIPBUILDING:
                continue
            target_px = Money.from_fraction(
                self._base_prices[gid] * mult,
                self._money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            ).to_fraction()
            if ceil_model is not None:
                good_ceiling = ceil_model.profile_of(gid).price_ceiling
                if target_px > good_ceiling:
                    target_px = good_ceiling
            if target_px > bo.max_unit_price:
                city.buy_order_book.update_order_max_unit_price(bo_id, target_px)
                triggered_now = True

        if triggered_now:
            tel = self._telemetry
            if not order.has_escalated_buy_order:
                order.has_escalated_buy_order = True
                tel.escalated_orders_count += 1
            if (
                tel.max_escalation_multiplier_reached is None
                or mult > tel.max_escalation_multiplier_reached
            ):
                tel.max_escalation_multiplier_reached = mult

    def cancel_player_order(
        self,
        *,
        world: MultiCityWorld,
        order_id: str,
        player_account: AccountId,
        round_index: int,
    ) -> ShipbuildingCancellationReceipt:
        """玩家於尚未排上施工船台開工前手動取消造船訂單（已購實體料不退貨不退錢、未買料與工錢全退）。"""
        if player_account.account_type is not AccountType.PLAYER:
            raise PermissionError(
                f"Only PLAYER may cancel shipbuilding orders, got {player_account}"
            )
        order = self.get_order(order_id)
        if order.buyer_account != player_account:
            raise FleetOwnershipError(
                f"Shipbuilding order {order_id!r} belongs to {order.buyer_account}, not {player_account}"
            )
        if order.status not in CANCELLABLE_STATUSES:
            raise ShipbuildingCancellationError(
                f"Shipbuilding order {order_id!r} cannot be cancelled in status {order.status.value}"
            )

        city = world.get_city(order.port_id)
        fac = self.facility_of(order.port_id)
        tier_key = fac.tier.value
        tel = self._telemetry

        cancelled_bo_ids: list[str] = []
        for gid in sorted(order.buy_order_ids_by_good.keys()):
            bo_id = order.buy_order_ids_by_good[gid]
            if city.buy_order_book.cancel_order(bo_id) is not None:
                cancelled_bo_ids.append(bo_id)
        order.buy_order_ids_by_good.clear()

        if order.status is ShipbuildingStatus.PENDING and order.order_id in self._pending_order_ids:
            self._pending_order_ids.remove(order.order_id)

        p_raw = order.prepaid_price_raw
        c_raw = order.spent_material_cost_raw
        r_raw = max(0, p_raw - c_raw)
        l_raw = p_raw - r_raw

        if r_raw > 0:
            world.ledger.transfer(
                round_index,
                TransferSpec(
                    category=MoneyFlowCategory.SHIP_PURCHASE,
                    from_account=fac.owner_account,
                    to_account=player_account,
                    amount=Money(raw=r_raw, scale=self._money_scale),
                    nature=ExpenseNature.PASSIVE,
                    memo=f"shipbuilding_cancel_refund:{order.order_id}",
                ),
            )
            world.ledger.assert_conservation()

        if world.accounting_engine is not None:
            world.accounting_engine.record_shipbuilding_cancellation(
                buyer_account=player_account,
                capex_fleet_id=order.capex_bucket_fleet_id,
                dockyard_account=fac.owner_account,
                prepaid_raw=p_raw,
                refund_raw=r_raw,
                sunk_loss_raw=l_raw,
            )

        # 扣除該廢單尚未採購的建材需求，維持全圖「需求 == 到位 + 期末未滿足缺口」對帳閉環
        for gid, req_raw in order.physical_required_raw.items():
            recv_raw = order.physical_received_raw.get(gid, 0)
            unfilled_raw = max(0, req_raw - recv_raw)
            if unfilled_raw > 0:
                tel.demanded_by_good_raw[gid] = max(
                    0, tel.demanded_by_good_raw.get(gid, 0) - unfilled_raw
                )

        order.status = ShipbuildingStatus.CANCELLED
        order.cancelled_day = round_index

        tel.orders_cancelled_by_port[order.port_id] = (
            tel.orders_cancelled_by_port.get(order.port_id, 0) + 1
        )
        tel.orders_cancelled_by_tier[tier_key] = (
            tel.orders_cancelled_by_tier.get(tier_key, 0) + 1
        )
        tel.total_refunded_raw += r_raw
        tel.refunds_by_port_raw[order.port_id] = (
            tel.refunds_by_port_raw.get(order.port_id, 0) + r_raw
        )
        tel.refunds_by_tier_raw[tier_key] = (
            tel.refunds_by_tier_raw.get(tier_key, 0) + r_raw
        )
        tel.revenue_by_port_raw[order.port_id] = (
            tel.revenue_by_port_raw.get(order.port_id, 0) - r_raw
        )
        tel.revenue_by_tier_raw[tier_key] = (
            tel.revenue_by_tier_raw.get(tier_key, 0) - r_raw
        )
        if fac.owner_account.account_type is AccountType.DOCKYARD:
            tel.dockyard_wallet_expected_net_raw -= r_raw

        return ShipbuildingCancellationReceipt(
            order_id=order.order_id,
            port_id=order.port_id,
            buyer_account=player_account,
            prepaid_price=Money(raw=p_raw, scale=self._money_scale),
            spent_material_cost=Money(raw=c_raw, scale=self._money_scale),
            refund_amount=Money(raw=r_raw, scale=self._money_scale),
            sunk_loss_amount=Money(raw=l_raw, scale=self._money_scale),
            cancelled_buy_order_ids=tuple(cancelled_bo_ids),
            cancelled_day=round_index,
        )

    def claim_order(
        self,
        *,
        world: MultiCityWorld,
        order_id: str,
        claimant_account: AccountId,
        target_fleet_id: str | None = None,
        new_fleet_id: str | None = None,
        current_day: int,
        current_tick: int,
        home_port_id: str | None = None,
    ) -> ShipbuildingClaimReceipt:
        """領取停於本港 READY_FOR_PICKUP 泊位之新船，配置 min_crew 並併入同港船隊或新組船隊。"""
        order = self.get_order(order_id)
        if order.buyer_account != claimant_account:
            raise FleetOwnershipError(
                f"Shipbuilding order {order_id!r} belongs to {order.buyer_account}, not {claimant_account}"
            )
        if order.status is not ShipbuildingStatus.READY_FOR_PICKUP:
            raise ValueError(
                f"Shipbuilding order {order_id!r} is in status {order.status.value}, "
                "not ready_for_pickup"
            )

        ship_type = self._ship_types[order.ship_type_id]
        ship_id = f"{order.order_id}_ship"
        hull_scale = (
            world.hull_repair_manager.config.hull_scale
            if world.hull_repair_manager is not None
            else self._hull_scale
        )
        new_ship = Ship(
            ship_id=ship_id,
            ship_type=ship_type,
            hull_scale=hull_scale,
        )

        created_new = False
        if target_fleet_id is not None:
            fl = world.fleet_registry.get_fleet(target_fleet_id)
            if fl.owner_account != claimant_account:
                self._telemetry.illegal_shipbuilding_violation_count += 1
                raise FleetOwnershipError(
                    f"Target fleet {target_fleet_id!r} does not belong to {claimant_account}"
                )
            if fl.status is not FleetStatus.DOCKED:
                self._telemetry.illegal_shipbuilding_violation_count += 1
                raise FleetNotDockedError(
                    f"Target fleet {target_fleet_id!r} must be docked at {order.port_id!r} to claim ship"
                )
            if fl.current_port_id != order.port_id:
                self._telemetry.illegal_shipbuilding_violation_count += 1
                raise FleetNotDockedAtPortError(
                    f"Target fleet {target_fleet_id!r} is at {fl.current_port_id!r}, "
                    f"not at shipbuilding port {order.port_id!r}"
                )
            if fl.is_repairing(current_tick):
                raise FleetRepairInProgressError(
                    f"Target fleet {target_fleet_id!r} is repairing until tick "
                    f"{fl.repair_complete_tick} and cannot add ship"
                )
            world.fleet_registry.add_ship_to_fleet(target_fleet_id, new_ship)
            assigned_fleet_id = target_fleet_id
        else:
            if new_fleet_id is not None:
                assigned_fleet_id = new_fleet_id
            else:
                assigned_fleet_id = f"fleet_{claimant_account.entity_id}_{order.order_id}"
            world.fleet_registry.create_fleet(
                assigned_fleet_id,
                owner_account=claimant_account,
                port_id=order.port_id,
                ships=(new_ship,),
                sea_chart=world.sea_chart,
                arrived_tick=current_tick,
                home_port_id=home_port_id,
            )
            created_new = True

        if (
            world.accounting_engine is not None
            and order.capex_bucket_fleet_id != assigned_fleet_id
        ):
            world.accounting_engine.reattribute_shipbuilding_capex_to_fleet(
                owner_account=claimant_account,
                from_fleet_id=order.capex_bucket_fleet_id,
                to_fleet_id=assigned_fleet_id,
                amount_raw=order.prepaid_price_raw,
            )

        fac = self.facility_of(order.port_id)
        tier_key = fac.tier.value
        tel = self._telemetry
        order.status = ShipbuildingStatus.CLAIMED
        order.claimed_day = current_day
        order.claimed_ship_id = ship_id
        order.claimed_fleet_id = assigned_fleet_id

        ready_d = order.ready_day if order.ready_day is not None else current_day
        tel.stage4_pickup_days.append(max(0, current_day - ready_d))
        tel.orders_claimed_by_port[order.port_id] = (
            tel.orders_claimed_by_port.get(order.port_id, 0) + 1
        )
        tel.orders_claimed_by_tier[tier_key] = (
            tel.orders_claimed_by_tier.get(tier_key, 0) + 1
        )

        return ShipbuildingClaimReceipt(
            order_id=order.order_id,
            port_id=order.port_id,
            buyer_account=claimant_account,
            ship_id=ship_id,
            ship_type_id=order.ship_type_id,
            fleet_id=assigned_fleet_id,
            created_new_fleet=created_new,
            crew_assigned=new_ship.effective_crew_count,
            claimed_day=current_day,
        )
