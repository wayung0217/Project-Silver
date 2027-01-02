"""《白銀世紀》L4B 船體自然損耗與進港船塢維修核心模組。

規格依據：docs/design/economy_v12.md §3, §4.1, §4.2, §4.5, §7.2-7.5, §11.H。
設計鐵則：
- 嚴禁寫死任何船型 ID 或遊戲 Magic Number；所有門檻、工期斜率與分帳比例全數由 HullRepairConfig／data/ 注入。
- 全數採用 int 與 Fraction 精確有理數計算，嚴禁浮點數。
- 靠港事件計算（on arrival）＋僅記 repair_complete_tick，絕不每小時掃描在途／待修船隻。
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction
from typing import TYPE_CHECKING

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
from silver_sim.sea_chart import (
    WEAR_MULT_BPS_SCALE,
    SeaRoute,
    compute_segment_wear_raw,
)

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine
    from silver_sim.fleet import Fleet, Ship, ShipTypeSpec

# 純數學百分比換算（1 完整耐久比例 = 100 個百分點）與基點二分搜尋分母（0.01% 精度）
_PERCENT_POINTS_PER_RATIO = 100
_BPS_DENOMINATOR = 10_000


class HullHealthZone(str, Enum):
    """三段式船體健康燈號區間。"""

    GREEN = "green"
    YELLOW = "yellow"
    RED = "red"


class RepairTriggerKind(str, Enum):
    """進塢維修觸發來源分類。"""

    MANUAL = "manual"
    MANUAL_EMERGENCY = "manual_emergency"
    AUTO_ROUTINE = "auto_routine"
    AUTO_MANDATORY = "auto_mandatory"
    AUTO_EMERGENCY_CREDIT = "auto_emergency_credit"


def _ceil_fraction_to_int(value: Fraction) -> int:
    if value <= 0:
        return 0
    return (value.numerator + value.denominator - 1) // value.denominator


def _floor_fraction_to_int(value: Fraction) -> int:
    if value <= 0:
        return 0
    return value.numerator // value.denominator


def _require_non_bool_fraction(value: Fraction, name: str) -> None:
    if not isinstance(value, Fraction):
        raise TypeError(f"{name} must be Fraction, got {type(value).__name__}")


def _require_non_bool_int(value: int, name: str) -> None:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TypeError(f"{name} must be int, got {type(value).__name__}")


@dataclass(frozen=True)
class HullRepairConfig:
    """L4B 船體損耗與船塢維修完整參數設定（集中載自 data/economy_rules.json）。"""

    enabled: bool = True
    hull_scale: int = 100
    hours_per_day: int = 24
    natural_wear_floor_ratio: Fraction = Fraction(1, 10)
    yellow_zone_upper_ratio: Fraction = Fraction(3, 5)
    yellow_min_speed_ratio: Fraction = Fraction(1, 2)
    red_zone_mandatory_ratio: Fraction = Fraction(1, 5)
    routine_repair_threshold_ratio: Fraction = Fraction(7, 10)
    routine_repair_target_ratio: Fraction = Fraction(1, 1)
    emergency_repair_target_ratio: Fraction = Fraction(2, 5)
    full_repair_cost_ratio_of_ship_price: Fraction = Fraction(1, 5)
    red_zone_repair_hours_per_pct: Fraction = Fraction(6, 1)
    yellow_zone_repair_hours_per_pct: Fraction = Fraction(4, 1)
    green_zone_repair_hours_per_pct: Fraction = Fraction(1, 2)
    default_dockyard_price_multiplier: Fraction = Fraction(1, 1)
    default_dockyard_speed_multiplier: Fraction = Fraction(1, 1)
    default_city_revenue_share: Fraction = Fraction(0, 1)
    default_gov_revenue_share: Fraction = Fraction(0, 1)
    default_mars_revenue_share: Fraction = Fraction(0, 1)
    default_dockyard_revenue_share: Fraction = Fraction(1, 1)
    routine_repair_working_capital_per_fleet_ship: Fraction = Fraction(2500, 1)
    enable_consumable_materials: bool = False
    allow_manual_negative_repair_overdraft: bool = False

    def __post_init__(self) -> None:
        if not isinstance(self.enabled, bool):
            raise TypeError("HullRepairConfig.enabled must be bool")
        if not isinstance(self.enable_consumable_materials, bool):
            raise TypeError("HullRepairConfig.enable_consumable_materials must be bool")
        if not isinstance(self.allow_manual_negative_repair_overdraft, bool):
            raise TypeError(
                "HullRepairConfig.allow_manual_negative_repair_overdraft must be bool"
            )
        _require_non_bool_int(self.hull_scale, "hull_scale")
        if self.hull_scale < 1:
            raise ValueError(f"hull_scale must be >= 1, got {self.hull_scale}")
        _require_non_bool_int(self.hours_per_day, "hours_per_day")
        if self.hours_per_day < 1:
            raise ValueError(f"hours_per_day must be >= 1, got {self.hours_per_day}")

        ratio_fields = (
            ("natural_wear_floor_ratio", self.natural_wear_floor_ratio),
            ("yellow_zone_upper_ratio", self.yellow_zone_upper_ratio),
            ("yellow_min_speed_ratio", self.yellow_min_speed_ratio),
            ("red_zone_mandatory_ratio", self.red_zone_mandatory_ratio),
            ("routine_repair_threshold_ratio", self.routine_repair_threshold_ratio),
            ("routine_repair_target_ratio", self.routine_repair_target_ratio),
            ("emergency_repair_target_ratio", self.emergency_repair_target_ratio),
            ("default_city_revenue_share", self.default_city_revenue_share),
            ("default_gov_revenue_share", self.default_gov_revenue_share),
            ("default_mars_revenue_share", self.default_mars_revenue_share),
            ("default_dockyard_revenue_share", self.default_dockyard_revenue_share),
        )
        for fname, val in ratio_fields:
            _require_non_bool_fraction(val, fname)
            if val < 0 or val > 1:
                raise ValueError(f"{fname} must be in [0, 1], got {val}")

        if self.natural_wear_floor_ratio > self.red_zone_mandatory_ratio:
            raise ValueError(
                f"natural_wear_floor_ratio ({self.natural_wear_floor_ratio}) must be <= "
                f"red_zone_mandatory_ratio ({self.red_zone_mandatory_ratio})"
            )
        if not (self.red_zone_mandatory_ratio < self.yellow_zone_upper_ratio <= 1):
            raise ValueError(
                "Must satisfy 0 <= red_zone_mandatory_ratio < yellow_zone_upper_ratio <= 1"
            )
        if self.yellow_min_speed_ratio <= 0:
            raise ValueError(
                f"yellow_min_speed_ratio must be > 0, got {self.yellow_min_speed_ratio}"
            )
        if not (self.red_zone_mandatory_ratio < self.emergency_repair_target_ratio <= 1):
            raise ValueError(
                "Must satisfy red_zone_mandatory_ratio < emergency_repair_target_ratio <= 1"
            )
        if self.routine_repair_threshold_ratio <= 0 or self.routine_repair_target_ratio <= 0:
            raise ValueError("routine_repair_threshold_ratio and target_ratio must be > 0")
        if self.routine_repair_threshold_ratio > self.routine_repair_target_ratio:
            raise ValueError(
                "routine_repair_threshold_ratio must be <= routine_repair_target_ratio"
            )

        nonneg_fields = (
            (
                "full_repair_cost_ratio_of_ship_price",
                self.full_repair_cost_ratio_of_ship_price,
            ),
            ("red_zone_repair_hours_per_pct", self.red_zone_repair_hours_per_pct),
            ("yellow_zone_repair_hours_per_pct", self.yellow_zone_repair_hours_per_pct),
            ("green_zone_repair_hours_per_pct", self.green_zone_repair_hours_per_pct),
            (
                "routine_repair_working_capital_per_fleet_ship",
                self.routine_repair_working_capital_per_fleet_ship,
            ),
        )
        for fname, val in nonneg_fields:
            _require_non_bool_fraction(val, fname)
            if val < 0:
                raise ValueError(f"{fname} must be >= 0, got {val}")

        pos_fields = (
            (
                "default_dockyard_price_multiplier",
                self.default_dockyard_price_multiplier,
            ),
            (
                "default_dockyard_speed_multiplier",
                self.default_dockyard_speed_multiplier,
            ),
        )
        for fname, val in pos_fields:
            _require_non_bool_fraction(val, fname)
            if val <= 0:
                raise ValueError(f"{fname} must be > 0, got {val}")

        share_sum = (
            self.default_city_revenue_share
            + self.default_gov_revenue_share
            + self.default_mars_revenue_share
            + self.default_dockyard_revenue_share
        )
        if share_sum != Fraction(1, 1):
            raise ValueError(
                f"default revenue shares must sum strictly to 1, got {share_sum}"
            )


@dataclass(frozen=True)
class PortShipyard:
    """單一港口船塢屬性與修船費收款分流設定。"""

    port_id: str
    owner_account: AccountId
    city_account: AccountId
    gov_account: AccountId
    price_multiplier: Fraction
    speed_multiplier: Fraction
    city_share: Fraction
    gov_share: Fraction
    mars_share: Fraction
    dockyard_share: Fraction
    consume_materials: bool = False

    def __post_init__(self) -> None:
        if not self.port_id:
            raise ValueError("PortShipyard.port_id must be non-empty")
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
                f"Invalid PortShipyard.owner_account type: {self.owner_account.account_type}"
            )
        if self.city_account.account_type not in (
            AccountType.CITY,
            AccountType.CITY_TREASURY,
        ):
            raise ValueError(
                f"PortShipyard.city_account must be CITY or CITY_TREASURY, got {self.city_account}"
            )
        if self.gov_account.account_type is not AccountType.GOV:
            raise ValueError(
                f"PortShipyard.gov_account must have AccountType.GOV, got {self.gov_account}"
            )
        _require_non_bool_fraction(self.price_multiplier, "price_multiplier")
        _require_non_bool_fraction(self.speed_multiplier, "speed_multiplier")
        if self.price_multiplier <= 0:
            raise ValueError(f"price_multiplier must be > 0, got {self.price_multiplier}")
        if self.speed_multiplier <= 0:
            raise ValueError(f"speed_multiplier must be > 0, got {self.speed_multiplier}")

        for sname, sval in (
            ("city_share", self.city_share),
            ("gov_share", self.gov_share),
            ("mars_share", self.mars_share),
            ("dockyard_share", self.dockyard_share),
        ):
            _require_non_bool_fraction(sval, sname)
            if sval < 0 or sval > 1:
                raise ValueError(f"{sname} must be in [0, 1], got {sval}")

        total_share = (
            self.city_share + self.gov_share + self.mars_share + self.dockyard_share
        )
        if total_share != Fraction(1, 1):
            raise ValueError(
                f"PortShipyard revenue shares must sum to 1, got {total_share}"
            )


def classify_hull_zone(
    hull_ratio: Fraction, config: HullRepairConfig
) -> HullHealthZone:
    """依船體耐久比例回傳三段健康燈號（紅 <= 20%／黃 20%~60%／綠 > 60%）。"""
    _require_non_bool_fraction(hull_ratio, "hull_ratio")
    if hull_ratio <= config.red_zone_mandatory_ratio:
        return HullHealthZone.RED
    if hull_ratio <= config.yellow_zone_upper_ratio:
        return HullHealthZone.YELLOW
    return HullHealthZone.GREEN


def compute_hull_speed_multiplier(
    hull_ratio: Fraction, config: HullRepairConfig
) -> Fraction:
    """依健康區間計算船隻有效航速倍率（綠燈 1.00；黃燈線性降至 yellow_min_speed_ratio）。"""
    _require_non_bool_fraction(hull_ratio, "hull_ratio")
    if not config.enabled or hull_ratio >= config.yellow_zone_upper_ratio:
        return Fraction(1, 1)
    if hull_ratio <= config.red_zone_mandatory_ratio:
        return config.yellow_min_speed_ratio
    span = config.yellow_zone_upper_ratio - config.red_zone_mandatory_ratio
    progress = (hull_ratio - config.red_zone_mandatory_ratio) / span
    return config.yellow_min_speed_ratio + (
        Fraction(1, 1) - config.yellow_min_speed_ratio
    ) * progress


def compute_voyage_hull_wear_ratio(
    route: SeaRoute,
    actual_voyage_ticks: int,
    ticks_per_day: int,
    ship_type: ShipTypeSpec,
) -> Fraction:
    """按途經各航段距離比例精確累加整趟航程之船體自然損耗比例（不含空滿載差異）。"""
    _require_non_bool_int(actual_voyage_ticks, "actual_voyage_ticks")
    _require_non_bool_int(ticks_per_day, "ticks_per_day")
    if actual_voyage_ticks <= 0:
        raise ValueError(
            f"actual_voyage_ticks must be > 0, got {actual_voyage_ticks}"
        )
    if ticks_per_day <= 0:
        raise ValueError(f"ticks_per_day must be > 0, got {ticks_per_day}")
    if ship_type.base_wear_rate_per_sailing_day == 0:
        return Fraction(0, 1)

    if route.total_distance_cells <= 0 or not route.segments:
        return Fraction(0, 1)

    return (
        Fraction(actual_voyage_ticks, ticks_per_day)
        * route.weighted_wear_distance_ratio
        * ship_type.base_wear_rate_per_sailing_day
        * ship_type.rough_sea_wear_factor
    )


def compute_accumulated_voyage_hull_wear_ratio(
    route: SeaRoute,
    actual_voyage_ticks: int,
    ticks_per_day: int,
    ship_type: ShipTypeSpec,
    *,
    accumulated_sailed_cells_raw: int,
    accumulated_weighted_wear_raw: int,
    reroute_seg0_skip_cells: Fraction = Fraction(0, 1),
) -> Fraction:
    """中途改道防洗損耗：合併前段累計加權損耗距離與末段航路各段，計算精確損耗比例。"""
    _require_non_bool_int(actual_voyage_ticks, "actual_voyage_ticks")
    _require_non_bool_int(ticks_per_day, "ticks_per_day")
    if actual_voyage_ticks <= 0:
        raise ValueError(
            f"actual_voyage_ticks must be > 0, got {actual_voyage_ticks}"
        )
    if ticks_per_day <= 0:
        raise ValueError(f"ticks_per_day must be > 0, got {ticks_per_day}")
    if ship_type.base_wear_rate_per_sailing_day == 0:
        return Fraction(0, 1)

    total_sailed_raw = accumulated_sailed_cells_raw
    total_weighted_raw = accumulated_weighted_wear_raw
    for idx, seg in enumerate(route.segments):
        eff_dist = seg.distance_cells
        if idx == 0 and reroute_seg0_skip_cells > 0:
            eff_dist = max(Fraction(0, 1), eff_dist - reroute_seg0_skip_cells)
        dc, dw = compute_segment_wear_raw(
            eff_dist, seg.sea_condition_wear_mult
        )
        total_sailed_raw += dc
        total_weighted_raw += dw
    if total_sailed_raw <= 0:
        return Fraction(0, 1)

    weighted_mult = Fraction(
        total_weighted_raw, total_sailed_raw * WEAR_MULT_BPS_SCALE
    )
    return (
        Fraction(actual_voyage_ticks, ticks_per_day)
        * weighted_mult
        * ship_type.base_wear_rate_per_sailing_day
        * ship_type.rough_sea_wear_factor
    )


def compute_repair_hours(
    start_ratio: Fraction,
    target_ratio: Fraction,
    config: HullRepairConfig,
    *,
    dockyard_speed_multiplier: Fraction = Fraction(1, 1),
) -> Fraction:
    """連續三段區間積分計算修船所需小時數（嚴格滿足區間可加性防拆單）。"""
    _require_non_bool_fraction(start_ratio, "start_ratio")
    _require_non_bool_fraction(target_ratio, "target_ratio")
    _require_non_bool_fraction(dockyard_speed_multiplier, "dockyard_speed_multiplier")
    if dockyard_speed_multiplier <= 0:
        raise ValueError(
            f"dockyard_speed_multiplier must be > 0, got {dockyard_speed_multiplier}"
        )

    lo = max(Fraction(0, 1), min(Fraction(1, 1), start_ratio))
    hi = max(Fraction(0, 1), min(Fraction(1, 1), target_ratio))
    if hi <= lo:
        return Fraction(0, 1)

    segments: tuple[tuple[Fraction, Fraction, Fraction], ...] = (
        (
            Fraction(0, 1),
            config.red_zone_mandatory_ratio,
            config.red_zone_repair_hours_per_pct,
        ),
        (
            config.red_zone_mandatory_ratio,
            config.yellow_zone_upper_ratio,
            config.yellow_zone_repair_hours_per_pct,
        ),
        (
            config.yellow_zone_upper_ratio,
            Fraction(1, 1),
            config.green_zone_repair_hours_per_pct,
        ),
    )

    pct_scale = Fraction(_PERCENT_POINTS_PER_RATIO, 1)
    base_hours = Fraction(0, 1)
    for seg_a, seg_b, hours_per_pct in segments:
        overlap_lo = max(lo, seg_a)
        overlap_hi = min(hi, seg_b)
        if overlap_hi > overlap_lo:
            base_hours += (overlap_hi - overlap_lo) * pct_scale * hours_per_pct
    return base_hours / dockyard_speed_multiplier


def compute_repair_ticks(
    repair_hours: Fraction,
    *,
    ticks_per_day: int,
    hours_per_day: int = 24,
) -> int:
    """將修船小時數換算為停塢 tick 數（> 0 時向上取整，防拆單縮時）。"""
    _require_non_bool_fraction(repair_hours, "repair_hours")
    _require_non_bool_int(ticks_per_day, "ticks_per_day")
    _require_non_bool_int(hours_per_day, "hours_per_day")
    if ticks_per_day <= 0:
        raise ValueError(f"ticks_per_day must be > 0, got {ticks_per_day}")
    if hours_per_day <= 0:
        raise ValueError(f"hours_per_day must be > 0, got {hours_per_day}")
    if repair_hours <= 0:
        return 0
    return _ceil_fraction_to_int(repair_hours * Fraction(ticks_per_day, hours_per_day))


def compute_ship_repair_cost(
    start_ratio: Fraction,
    target_ratio: Fraction,
    ship_type: ShipTypeSpec,
    config: HullRepairConfig,
    *,
    dockyard_price_multiplier: Fraction,
    money_scale: int,
) -> Money:
    """計算單船修復耐久區間所需純現金維修費（無貿易稅，向上捨入有利船塢業主）。"""
    _require_non_bool_fraction(start_ratio, "start_ratio")
    _require_non_bool_fraction(target_ratio, "target_ratio")
    _require_non_bool_fraction(dockyard_price_multiplier, "dockyard_price_multiplier")
    if dockyard_price_multiplier <= 0:
        raise ValueError(
            f"dockyard_price_multiplier must be > 0, got {dockyard_price_multiplier}"
        )
    lo = max(Fraction(0, 1), min(Fraction(1, 1), start_ratio))
    hi = max(Fraction(0, 1), min(Fraction(1, 1), target_ratio))
    if hi <= lo:
        return Money.zero(money_scale)
    exact_cost = (
        (hi - lo)
        * ship_type.effective_reference_price
        * ship_type.repair_cost_multiplier
        * config.full_repair_cost_ratio_of_ship_price
        * dockyard_price_multiplier
    )
    return Money.from_fraction(
        exact_cost, scale=money_scale, rounding=MoneyRounding.CITY_RECEIVES
    )


def compute_revenue_split_transfers(
    total_cost: Money,
    shipyard: PortShipyard,
) -> tuple[tuple[AccountId, Money], ...]:
    """依船塢多方分流比例精確拆帳（總和嚴格等於 total_cost，餘數優先歸首位非零分成方）。"""
    if total_cost.raw <= 0:
        return ()

    buckets: list[tuple[AccountId, Fraction]] = [
        (shipyard.owner_account, shipyard.dockyard_share),
        (shipyard.city_account, shipyard.city_share),
        (shipyard.gov_account, shipyard.gov_share),
        (MARS_POOL_ACCOUNT, shipyard.mars_share),
    ]
    alloc_raws: list[int] = []
    first_nonzero_idx: int | None = None
    allocated_sum = 0
    for idx, (_acct, share) in enumerate(buckets):
        if share > 0 and first_nonzero_idx is None:
            first_nonzero_idx = idx
        part_raw = _floor_fraction_to_int(Fraction(total_cost.raw, 1) * share)
        alloc_raws.append(part_raw)
        allocated_sum += part_raw

    remainder_raw = total_cost.raw - allocated_sum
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
        (acct, Money(raw=merged_raws[acct], scale=total_cost.scale))
        for acct in merged_order
    )


def _target_hull_raw_for_ship(ship: Ship, target_ratio: Fraction) -> int:
    max_raw = ship.max_hull_raw
    if target_ratio >= 1:
        return max_raw
    if target_ratio <= 0:
        return 0
    raw_val = _ceil_fraction_to_int(target_ratio * Fraction(max_raw, 1))
    return max(0, min(max_raw, raw_val))


def compute_max_affordable_target_ratio(
    fleet: Fleet,
    available_cash: Money,
    shipyard: PortShipyard,
    config: HullRepairConfig,
    *,
    min_target_ratio: Fraction,
    max_target_ratio: Fraction,
) -> Fraction | None:
    """在指定區間 [min_target_ratio, max_target_ratio] 內二分搜尋現款可負擔之最高目標比例。"""
    money_scale = available_cash.scale
    min_bps = _ceil_fraction_to_int(min_target_ratio * Fraction(_BPS_DENOMINATOR, 1))
    max_bps = min(
        _BPS_DENOMINATOR,
        _floor_fraction_to_int(max_target_ratio * Fraction(_BPS_DENOMINATOR, 1)),
    )

    def _cost_raw_at(ratio: Fraction) -> int:
        tot = 0
        for ship in fleet.ships:
            start_raw = ship.effective_hull_raw
            target_raw = _target_hull_raw_for_ship(ship, ratio)
            if target_raw <= start_raw:
                continue
            start_r = Fraction(start_raw, ship.max_hull_raw)
            target_r = Fraction(target_raw, ship.max_hull_raw)
            tot += compute_ship_repair_cost(
                start_r,
                target_r,
                ship.ship_type,
                config,
                dockyard_price_multiplier=shipyard.price_multiplier,
                money_scale=money_scale,
            ).raw
        return tot

    if _cost_raw_at(max_target_ratio) <= available_cash.raw:
        return max_target_ratio
    if _cost_raw_at(min_target_ratio) > available_cash.raw:
        return None
    if min_bps > max_bps:
        return min_target_ratio

    lo = min_bps
    hi = max_bps
    best_ratio = min_target_ratio
    while lo <= hi:
        mid = (lo + hi) // 2
        cand_ratio = Fraction(mid, _BPS_DENOMINATOR)
        if cand_ratio < min_target_ratio:
            cand_ratio = min_target_ratio
        elif cand_ratio > max_target_ratio:
            cand_ratio = max_target_ratio
        if _cost_raw_at(cand_ratio) <= available_cash.raw:
            best_ratio = cand_ratio
            lo = mid + 1
        else:
            hi = mid - 1
    return best_ratio


@dataclass(frozen=True)
class ShipRepairLineQuote:
    """單艘船修船明細報價。"""

    ship_id: str
    ship_type_id: str
    start_hull_raw: int
    target_hull_raw: int
    max_hull_raw: int
    start_ratio: Fraction
    target_ratio: Fraction
    repair_hours: Fraction
    repair_ticks: int
    repair_cost: Money


@dataclass(frozen=True)
class FleetRepairQuote:
    """整支船隊同塢報價結果（費用加總、工期取隊內單船最長者）。"""

    fleet_id: str
    port_id: str
    requested_target_ratio: Fraction
    ships: tuple[ShipRepairLineQuote, ...]
    total_cost: Money
    fleet_repair_hours: Fraction
    fleet_repair_ticks: int
    repaired_ship_count: int


@dataclass(frozen=True)
class FleetRepairReceipt:
    """船隊完成進塢下單與付款後的不可變憑證。"""

    fleet_id: str
    port_id: str
    trigger_kind: RepairTriggerKind
    round_index: int
    current_tick: int
    repair_complete_tick: int
    requested_target_ratio: Fraction
    quoted_total_cost: Money
    net_paid_cost: Money
    passive_credit_used: Money
    repaired_ship_count: int
    revenue_transfers: tuple[tuple[AccountId, Money], ...]
    quote: FleetRepairQuote


@dataclass
class HullRepairTelemetry:
    """L4B 船體自然損耗與船塢維修遙測統計器。"""

    total_repair_cost_raw: int = 0
    dockyard_received_raw: int = 0
    split_received_total_raw: int = 0
    repair_spend_by_account_raw: dict[AccountId, int] = field(default_factory=dict)
    dockyard_received_by_account_raw: dict[AccountId, int] = field(default_factory=dict)
    repair_fleet_events: int = 0
    repair_ship_events: int = 0
    routine_repair_events: int = 0
    mandatory_repair_events: int = 0
    manual_repair_events: int = 0
    manual_emergency_repair_events: int = 0
    routine_repair_deferred_low_cash: int = 0
    emergency_credit_repair_events: int = 0
    emergency_credit_total_raw: int = 0
    min_observed_hull_ratio: Fraction = Fraction(1, 1)
    yellow_slowed_departures: int = 0
    illegal_damaged_or_repairing_departure_count: int = 0
    scheduled_extra_repair_ticks: int = 0
    scheduled_extra_repair_ship_ticks: int = 0
    _deferred_arrivals: set[tuple[str, int]] = field(default_factory=set)

    def observe_hull_ratio(self, ratio: Fraction) -> None:
        if ratio < self.min_observed_hull_ratio:
            self.min_observed_hull_ratio = ratio

    def record_deferred_routine(self, fleet_id: str, arrived_tick: int) -> bool:
        """同一次靠港停留若因周轉金不足暫緩常規保養，至多只計數一次。"""
        key = (fleet_id, arrived_tick)
        if key in self._deferred_arrivals:
            return False
        self._deferred_arrivals.add(key)
        self.routine_repair_deferred_low_cash += 1
        return True


class HullRepairManager:
    """管理全海圖船體靠港自然損耗、船塢報價／扣款分流與自動化修復決策。"""

    def __init__(
        self,
        *,
        config: HullRepairConfig,
        shipyards_by_port: Mapping[str, PortShipyard],
        ticks_per_day: int,
        money_scale: int,
    ) -> None:
        _require_non_bool_int(ticks_per_day, "ticks_per_day")
        _require_non_bool_int(money_scale, "money_scale")
        if ticks_per_day < 1:
            raise ValueError(f"ticks_per_day must be >= 1, got {ticks_per_day}")
        if money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {money_scale}")
        self._config = config
        self._shipyards: dict[str, PortShipyard] = dict(shipyards_by_port)
        self._ticks_per_day = ticks_per_day
        self._money_scale = money_scale
        self._telemetry = HullRepairTelemetry()
        self._accounting_engine: AccountingEngine | None = None
        self._auto_upper_ratio = max(
            config.red_zone_mandatory_ratio,
            config.routine_repair_threshold_ratio,
        )
        self._default_reserve_by_ship_count: dict[int, int] = {}
        self._routine_defer_cache: dict[
            str, tuple[str, int, int, Fraction, int, Fraction, Fraction, int, int]
        ] = {}

    @property
    def accounting_engine(self) -> AccountingEngine | None:
        return self._accounting_engine

    def set_accounting_engine(self, engine: AccountingEngine | None) -> None:
        self._accounting_engine = engine

    @property
    def config(self) -> HullRepairConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    @property
    def telemetry(self) -> HullRepairTelemetry:
        return self._telemetry

    def _default_reserve_money_raw(self, ship_count: int) -> int:
        cached = self._default_reserve_by_ship_count.get(ship_count)
        if cached is not None:
            return cached
        val = Money.from_fraction(
            self._config.routine_repair_working_capital_per_fleet_ship
            * Fraction(ship_count, 1),
            scale=self._money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
        self._default_reserve_by_ship_count[ship_count] = val
        return val

    def needs_auto_repair_evaluation(
        self,
        fleet: Fleet,
        port_id: str,
        *,
        balance_raw: int,
        allow_negative_buy: bool,
        has_cargo: bool,
    ) -> bool:
        """O(1) 前置快篩：判斷停港船隊是否真的需要切進修船階段執行估價／進塢（零規則改動）。"""
        if not self._config.enabled:
            return False
        min_ratio = fleet.min_hull_ratio
        if min_ratio > self._auto_upper_ratio:
            return False
        if min_ratio <= self._config.red_zone_mandatory_ratio:
            return True
        if min_ratio > self._config.routine_repair_threshold_ratio:
            return False
        if has_cargo:
            return False
        if not allow_negative_buy:
            cached = self._routine_defer_cache.get(fleet.fleet_id)
            if cached is not None:
                (
                    c_port,
                    c_arrived,
                    c_cnt,
                    c_min_ratio,
                    c_hull_sum,
                    c_target,
                    c_price_mult,
                    c_reserve_raw,
                    c_req_bal_raw,
                ) = cached
                shipyard = self._shipyards.get(port_id)
                ship_count = len(fleet.ships)
                if (
                    shipyard is not None
                    and c_port == port_id
                    and c_arrived == fleet.arrived_tick
                    and c_cnt == ship_count
                    and c_min_ratio == min_ratio
                    and c_target == self._config.routine_repair_target_ratio
                    and c_price_mult == shipyard.price_multiplier
                    and c_reserve_raw == self._default_reserve_money_raw(ship_count)
                    and balance_raw < c_req_bal_raw
                    and c_hull_sum == sum(s.effective_hull_raw for s in fleet.ships)
                ):
                    return False
        return True

    def get_shipyard(self, port_id: str) -> PortShipyard:
        if port_id not in self._shipyards:
            raise KeyError(f"No dockyard configured for port {port_id!r}")
        return self._shipyards[port_id]

    def has_shipyard(self, port_id: str) -> bool:
        return port_id in self._shipyards

    def ship_zone(self, ship: Ship) -> HullHealthZone:
        if not self._config.enabled:
            return HullHealthZone.GREEN
        return classify_hull_zone(ship.hull_ratio, self._config)

    def fleet_effective_speed(self, fleet: Fleet) -> Fraction:
        return fleet.effective_speed_cells_per_tick(
            self._config if self._config.enabled else None
        )

    def fleet_requires_mandatory_repair(self, fleet: Fleet) -> bool:
        if not self._config.enabled:
            return False
        return fleet.min_hull_ratio <= self._config.red_zone_mandatory_ratio

    def apply_arrival_wear(
        self,
        fleet: Fleet,
        completed_voyage: VoyageStateShim,
        *,
        current_tick: int,
    ) -> None:
        """靠港瞬間依剛完成之航程各航段一次結算船體自然損耗（嚴禁每小時掃描）。"""
        if not self._config.enabled:
            return

        self._routine_defer_cache.pop(fleet.fleet_id, None)
        actual_voyage_ticks = max(1, current_tick - completed_voyage.departed_tick)
        updated_raw_by_ship: dict[str, int] = {}
        changed = False
        floor_ratio = self._config.natural_wear_floor_ratio
        floor_num = floor_ratio.numerator
        floor_den = floor_ratio.denominator
        cur_min = self._telemetry.min_observed_hull_ratio

        acc_sailed = getattr(completed_voyage, "accumulated_sailed_cells_raw", 0)
        acc_weighted = getattr(completed_voyage, "accumulated_weighted_wear_raw", 0)
        seg0_skip = getattr(completed_voyage, "reroute_seg0_skip_cells", Fraction(0, 1))

        for ship in fleet.ships:
            if acc_sailed > 0:
                wear_ratio = compute_accumulated_voyage_hull_wear_ratio(
                    completed_voyage.route,
                    actual_voyage_ticks,
                    self._ticks_per_day,
                    ship.ship_type,
                    accumulated_sailed_cells_raw=acc_sailed,
                    accumulated_weighted_wear_raw=acc_weighted,
                    reroute_seg0_skip_cells=seg0_skip,
                )
            else:
                wear_ratio = compute_voyage_hull_wear_ratio(
                    completed_voyage.route,
                    actual_voyage_ticks,
                    self._ticks_per_day,
                    ship.ship_type,
                )
            max_raw = ship.max_hull_raw
            old_raw = ship.effective_hull_raw
            floor_raw = (
                (floor_num * max_raw + floor_den - 1) // floor_den
                if floor_num > 0
                else 0
            )
            if wear_ratio <= 0 or old_raw <= floor_raw:
                new_raw = old_raw
            else:
                wear_raw = (
                    wear_ratio.numerator * max_raw + wear_ratio.denominator - 1
                ) // wear_ratio.denominator
                new_raw = max(floor_raw, old_raw - wear_raw)
            if new_raw != old_raw:
                updated_raw_by_ship[ship.ship_id] = new_raw
                changed = True
            if (
                cur_min is None
                or new_raw * cur_min.denominator < cur_min.numerator * max_raw
            ):
                obs_ratio = Fraction(new_raw, max_raw)
                self._telemetry.observe_hull_ratio(obs_ratio)
                cur_min = obs_ratio

        if changed:
            fleet.update_ships_hull(updated_raw_by_ship)

    def quote_fleet_repair(
        self,
        fleet: Fleet,
        port_id: str,
        *,
        target_ratio: Fraction | None = None,
    ) -> FleetRepairQuote:
        """計算船隊於指定港口維修至目標比例之費用明細與最長單船工期。"""
        shipyard = self.get_shipyard(port_id)
        resolved_target = (
            self._config.routine_repair_target_ratio
            if target_ratio is None
            else target_ratio
        )
        _require_non_bool_fraction(resolved_target, "target_ratio")
        if resolved_target <= 0 or resolved_target > 1:
            raise ValueError(
                f"target_ratio must be in (0, 1], got {resolved_target}"
            )

        line_quotes: list[ShipRepairLineQuote] = []
        total_cost_raw = 0
        max_hours = Fraction(0, 1)
        max_ticks = 0
        repaired_count = 0

        for ship in fleet.ships:
            start_raw = ship.effective_hull_raw
            max_raw = ship.max_hull_raw
            target_raw = max(start_raw, _target_hull_raw_for_ship(ship, resolved_target))
            start_r = Fraction(start_raw, max_raw)
            target_r = Fraction(target_raw, max_raw)

            if target_raw > start_raw:
                hours = compute_repair_hours(
                    start_r,
                    target_r,
                    self._config,
                    dockyard_speed_multiplier=shipyard.speed_multiplier,
                )
                ticks = compute_repair_ticks(
                    hours,
                    ticks_per_day=self._ticks_per_day,
                    hours_per_day=self._config.hours_per_day,
                )
                cost = compute_ship_repair_cost(
                    start_r,
                    target_r,
                    ship.ship_type,
                    self._config,
                    dockyard_price_multiplier=shipyard.price_multiplier,
                    money_scale=self._money_scale,
                )
                repaired_count += 1
                total_cost_raw += cost.raw
                if hours > max_hours:
                    max_hours = hours
                if ticks > max_ticks:
                    max_ticks = ticks
            else:
                hours = Fraction(0, 1)
                ticks = 0
                cost = Money.zero(self._money_scale)

            line_quotes.append(
                ShipRepairLineQuote(
                    ship_id=ship.ship_id,
                    ship_type_id=ship.ship_type.ship_type_id,
                    start_hull_raw=start_raw,
                    target_hull_raw=target_raw,
                    max_hull_raw=max_raw,
                    start_ratio=start_r,
                    target_ratio=target_r,
                    repair_hours=hours,
                    repair_ticks=ticks,
                    repair_cost=cost,
                )
            )

        return FleetRepairQuote(
            fleet_id=fleet.fleet_id,
            port_id=port_id,
            requested_target_ratio=resolved_target,
            ships=tuple(line_quotes),
            total_cost=Money(raw=total_cost_raw, scale=self._money_scale),
            fleet_repair_hours=max_hours,
            fleet_repair_ticks=max_ticks,
            repaired_ship_count=repaired_count,
        )

    def execute_repair(
        self,
        fleet: Fleet,
        port_id: str,
        *,
        ledger: Ledger,
        round_index: int,
        current_tick: int,
        port_min_stay_ticks: int,
        target_ratio: Fraction,
        trigger_kind: RepairTriggerKind,
        expense_nature: ExpenseNature,
    ) -> FleetRepairReceipt:
        """執行船塢扣款過帳（SHIP_REPAIR 分流）並鎖定全隊修船完成時刻與目標耐久。"""
        from silver_sim.fleet import (
            FleetNotDockedAtPortError,
            FleetNotDockedError,
            FleetRepairInProgressError,
            FleetStatus,
        )

        if not self._config.enabled:
            raise RuntimeError("Hull wear and repair is disabled")
        if fleet.status is not FleetStatus.DOCKED:
            raise FleetNotDockedError(
                f"Fleet {fleet.fleet_id!r} must be DOCKED to repair at {port_id!r}"
            )
        if fleet.current_port_id != port_id:
            raise FleetNotDockedAtPortError(
                f"Fleet {fleet.fleet_id!r} is at {fleet.current_port_id!r}, not {port_id!r}"
            )
        if fleet.is_repairing(current_tick):
            raise FleetRepairInProgressError(
                f"Fleet {fleet.fleet_id!r} is already repairing until tick "
                f"{fleet.repair_complete_tick} (current_tick={current_tick})"
            )

        self._routine_defer_cache.pop(fleet.fleet_id, None)
        shipyard = self.get_shipyard(port_id)
        quote = self.quote_fleet_repair(fleet, port_id, target_ratio=target_ratio)
        if quote.repaired_ship_count == 0:
            zero_money = Money.zero(self._money_scale)
            return FleetRepairReceipt(
                fleet_id=fleet.fleet_id,
                port_id=port_id,
                trigger_kind=trigger_kind,
                round_index=round_index,
                current_tick=current_tick,
                repair_complete_tick=fleet.repair_complete_tick,
                requested_target_ratio=target_ratio,
                quoted_total_cost=zero_money,
                net_paid_cost=zero_money,
                passive_credit_used=zero_money,
                repaired_ship_count=0,
                revenue_transfers=(),
                quote=quote,
            )

        payer = fleet.owner_account
        bal_before = ledger.balance_of(payer)
        raw_splits = compute_revenue_split_transfers(quote.total_cost, shipyard)

        # 若主動付款方餘額不足，整批先由 Ledger 原子餘額閘門拒絕再寫任何耐久狀態
        transfer_specs: list[TransferSpec] = []
        posted_transfers: list[tuple[AccountId, Money]] = []
        net_paid_raw = 0
        memo_str = f"ship_repair:{fleet.fleet_id}@{port_id}:{trigger_kind.value}"
        for recipient, amount in raw_splits:
            if recipient == payer or amount.raw <= 0:
                continue
            transfer_specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.SHIP_REPAIR,
                    from_account=payer,
                    to_account=recipient,
                    amount=amount,
                    nature=expense_nature,
                    memo=memo_str,
                )
            )
            posted_transfers.append((recipient, amount))
            net_paid_raw += amount.raw
        if transfer_specs:
            ledger.transfer_atomic(round_index, tuple(transfer_specs))

        passive_credit_raw = 0
        if expense_nature is ExpenseNature.PASSIVE:
            pos_cash_before = max(0, bal_before.raw)
            passive_credit_raw = max(0, net_paid_raw - pos_cash_before)

        updated_hulls = {
            sq.ship_id: sq.target_hull_raw
            for sq in quote.ships
            if sq.target_hull_raw > sq.start_hull_raw
        }
        complete_tick = current_tick + quote.fleet_repair_ticks
        fleet.start_repair(
            complete_tick=complete_tick,
            updated_hull_raw_by_ship_id=updated_hulls,
        )

        # 更新遙測
        tel = self._telemetry
        tel.total_repair_cost_raw += net_paid_raw
        tel.repair_spend_by_account_raw[payer] = (
            tel.repair_spend_by_account_raw.get(payer, 0) + net_paid_raw
        )
        for recipient, amount in posted_transfers:
            tel.split_received_total_raw += amount.raw
            if recipient.account_type is AccountType.DOCKYARD:
                tel.dockyard_received_raw += amount.raw
                tel.dockyard_received_by_account_raw[recipient] = (
                    tel.dockyard_received_by_account_raw.get(recipient, 0) + amount.raw
                )

        tel.repair_fleet_events += 1
        tel.repair_ship_events += quote.repaired_ship_count
        if trigger_kind is RepairTriggerKind.AUTO_ROUTINE:
            tel.routine_repair_events += 1
        elif trigger_kind is RepairTriggerKind.AUTO_MANDATORY:
            tel.mandatory_repair_events += 1
        elif trigger_kind is RepairTriggerKind.AUTO_EMERGENCY_CREDIT:
            tel.mandatory_repair_events += 1
            tel.emergency_credit_repair_events += 1
            tel.emergency_credit_total_raw += passive_credit_raw
        elif trigger_kind is RepairTriggerKind.MANUAL:
            tel.manual_repair_events += 1
        elif trigger_kind is RepairTriggerKind.MANUAL_EMERGENCY:
            tel.manual_emergency_repair_events += 1
            tel.emergency_credit_repair_events += 1
            tel.emergency_credit_total_raw += passive_credit_raw

        normal_depart = max(
            current_tick,
            fleet.arrived_tick + port_min_stay_ticks,
            fleet.min_depart_tick_floor,
        )
        extra_ticks = max(0, complete_tick - normal_depart)
        tel.scheduled_extra_repair_ticks += extra_ticks
        tel.scheduled_extra_repair_ship_ticks += extra_ticks * len(fleet.ships)

        if self._accounting_engine is not None:
            self._accounting_engine.record_ship_repair(
                payer_account=payer,
                fleet_id=fleet.fleet_id,
                net_paid_raw=net_paid_raw,
                revenue_transfers=tuple(posted_transfers),
            )

        return FleetRepairReceipt(
            fleet_id=fleet.fleet_id,
            port_id=port_id,
            trigger_kind=trigger_kind,
            round_index=round_index,
            current_tick=current_tick,
            repair_complete_tick=complete_tick,
            requested_target_ratio=target_ratio,
            quoted_total_cost=quote.total_cost,
            net_paid_cost=Money(raw=net_paid_raw, scale=self._money_scale),
            passive_credit_used=Money(raw=passive_credit_raw, scale=self._money_scale),
            repaired_ship_count=quote.repaired_ship_count,
            revenue_transfers=tuple(posted_transfers),
            quote=quote,
        )

    def try_auto_repair_fleet(
        self,
        fleet: Fleet,
        port_id: str,
        *,
        ledger: Ledger,
        round_index: int,
        current_tick: int,
        port_min_stay_ticks: int,
        allow_negative_buy: bool,
        mandatory_only: bool = False,
        routine_threshold_override: Fraction | None = None,
        routine_target_override: Fraction | None = None,
        working_capital_per_ship_override: Fraction | None = None,
    ) -> FleetRepairReceipt | None:
        """自動化進塢維修入口（供散商 AI 與 PlayerAutoRoute 共用，嚴禁透支常規與防卡死紅線急救）。"""
        if not self._config.enabled or fleet.is_repairing(current_tick):
            return None

        min_ratio = fleet.min_hull_ratio
        red_thresh = self._config.red_zone_mandatory_ratio
        is_red = min_ratio <= red_thresh

        if mandatory_only and not is_red:
            return None

        routine_thresh = (
            self._config.routine_repair_threshold_ratio
            if routine_threshold_override is None
            else routine_threshold_override
        )
        if not is_red and min_ratio > routine_thresh:
            return None

        shipyard = self.get_shipyard(port_id)
        payer = fleet.owner_account
        balance = ledger.balance_of(payer)
        wc_per_ship = (
            self._config.routine_repair_working_capital_per_fleet_ship
            if working_capital_per_ship_override is None
            else working_capital_per_ship_override
        )
        reserve_frac = (
            Fraction(0, 1)
            if allow_negative_buy
            else wc_per_ship * Fraction(len(fleet.ships), 1)
        )
        reserve_money = Money.from_fraction(
            reserve_frac, scale=self._money_scale, rounding=MoneyRounding.CITY_RECEIVES
        )
        routine_target = (
            self._config.routine_repair_target_ratio
            if routine_target_override is None
            else routine_target_override
        )

        if is_red:
            # 紅線 <= 20% 強制進塢：
            # 1. 若現金夠修滿並保留周轉金，直接修至 routine_target
            full_quote = self.quote_fleet_repair(
                fleet, port_id, target_ratio=routine_target
            )
            if allow_negative_buy:
                return self.execute_repair(
                    fleet,
                    port_id,
                    ledger=ledger,
                    round_index=round_index,
                    current_tick=current_tick,
                    port_min_stay_ticks=port_min_stay_ticks,
                    target_ratio=routine_target,
                    trigger_kind=RepairTriggerKind.AUTO_MANDATORY,
                    expense_nature=ExpenseNature.PASSIVE,
                )

            if balance.raw - full_quote.total_cost.raw >= reserve_money.raw:
                return self.execute_repair(
                    fleet,
                    port_id,
                    ledger=ledger,
                    round_index=round_index,
                    current_tick=current_tick,
                    port_min_stay_ticks=port_min_stay_ticks,
                    target_ratio=routine_target,
                    trigger_kind=RepairTriggerKind.AUTO_MANDATORY,
                    expense_nature=ExpenseNature.ACTIVE,
                )

            # 2. 若無法兼顧周轉金，以手頭全部正現金盡量修（底線 >= emergency_repair_target_ratio 40%）
            available_pos = Money(raw=max(0, balance.raw), scale=self._money_scale)
            emerg_target = max(self._config.emergency_repair_target_ratio, routine_target)
            # upper bound 是 routine_target，lower bound 是 emergency_repair_target_ratio
            min_emerg = self._config.emergency_repair_target_ratio
            if min_emerg <= routine_target:
                best_ratio = compute_max_affordable_target_ratio(
                    fleet,
                    available_pos,
                    shipyard,
                    self._config,
                    min_target_ratio=min_emerg,
                    max_target_ratio=routine_target,
                )
            else:
                # 若玩家自訂 routine_target 低於 40%，仍優先修出紅線並至少嘗試到 40%
                best_ratio = compute_max_affordable_target_ratio(
                    fleet,
                    available_pos,
                    shipyard,
                    self._config,
                    min_target_ratio=min_emerg,
                    max_target_ratio=emerg_target,
                )

            if best_ratio is not None:
                return self.execute_repair(
                    fleet,
                    port_id,
                    ledger=ledger,
                    round_index=round_index,
                    current_tick=current_tick,
                    port_min_stay_ticks=port_min_stay_ticks,
                    target_ratio=best_ratio,
                    trigger_kind=RepairTriggerKind.AUTO_MANDATORY,
                    expense_nature=ExpenseNature.ACTIVE,
                )

            # 3. 連修到 40% 都不夠現款時，僅在紅線被動掛帳保底至 40% 防永久卡死
            return self.execute_repair(
                fleet,
                port_id,
                ledger=ledger,
                round_index=round_index,
                current_tick=current_tick,
                port_min_stay_ticks=port_min_stay_ticks,
                target_ratio=self._config.emergency_repair_target_ratio,
                trigger_kind=RepairTriggerKind.AUTO_EMERGENCY_CREDIT,
                expense_nature=ExpenseNature.PASSIVE,
            )

        # 常規保養（> 20% 且 <= threshold）：嚴格為主動 ACTIVE 支出且必保周轉金底線
        ship_count = len(fleet.ships)
        hull_sum_raw = sum(s.effective_hull_raw for s in fleet.ships)
        if not allow_negative_buy:
            cached = self._routine_defer_cache.get(fleet.fleet_id)
            if cached is not None:
                (
                    c_port,
                    c_arrived,
                    c_cnt,
                    c_min_ratio,
                    c_hull_sum,
                    c_target,
                    c_price_mult,
                    c_reserve_raw,
                    c_req_bal_raw,
                ) = cached
                if (
                    c_port == port_id
                    and c_arrived == fleet.arrived_tick
                    and c_cnt == ship_count
                    and c_min_ratio == min_ratio
                    and c_hull_sum == hull_sum_raw
                    and c_target == routine_target
                    and c_price_mult == shipyard.price_multiplier
                    and c_reserve_raw == reserve_money.raw
                    and balance.raw < c_req_bal_raw
                ):
                    return None

        routine_quote = self.quote_fleet_repair(
            fleet, port_id, target_ratio=routine_target
        )
        if routine_quote.repaired_ship_count == 0:
            return None

        if not allow_negative_buy and (
            balance.raw - routine_quote.total_cost.raw < reserve_money.raw
        ):
            self._telemetry.record_deferred_routine(fleet.fleet_id, fleet.arrived_tick)
            self._routine_defer_cache[fleet.fleet_id] = (
                port_id,
                fleet.arrived_tick,
                ship_count,
                min_ratio,
                hull_sum_raw,
                routine_target,
                shipyard.price_multiplier,
                reserve_money.raw,
                routine_quote.total_cost.raw + reserve_money.raw,
            )
            return None

        return self.execute_repair(
            fleet,
            port_id,
            ledger=ledger,
            round_index=round_index,
            current_tick=current_tick,
            port_min_stay_ticks=port_min_stay_ticks,
            target_ratio=routine_target,
            trigger_kind=RepairTriggerKind.AUTO_ROUTINE,
            expense_nature=(
                ExpenseNature.PASSIVE if allow_negative_buy else ExpenseNature.ACTIVE
            ),
        )

    def record_departure(self, fleet: Fleet, *, current_tick: int) -> None:
        """出航瞬間檢查是否違規（紅線危船或未完修出航）與是否屬黃燈降速航次。"""
        if not self._config.enabled:
            return
        min_ratio = fleet.min_hull_ratio
        if fleet.is_repairing(current_tick) or (
            min_ratio <= self._config.red_zone_mandatory_ratio
        ):
            self._telemetry.illegal_damaged_or_repairing_departure_count += 1
        elif min_ratio <= self._config.yellow_zone_upper_ratio:
            self._telemetry.yellow_slowed_departures += 1


if TYPE_CHECKING:
    from silver_sim.sea_chart import VoyageState as VoyageStateShim
