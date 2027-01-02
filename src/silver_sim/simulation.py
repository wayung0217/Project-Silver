"""單一城市完整每日迴圈整合器（交易期 → 結算期 → 滿意度與人口流動 → 施工落成 → 結算末重算價格）。

規格依據：
- docs/design/economy_v9.md §2, §3.2, §4, §5, §6, §8.1, §8.2, §9
- 單城範圍：僅涵蓋單一城市、市場、港口收購簿與兩階段工地施工整合；多城運輸與散商 AI 位於 world.py / trader_ai.py。
"""

from __future__ import annotations

import time
from collections import deque
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field, replace
from fractions import Fraction
from types import MappingProxyType
from typing import TYPE_CHECKING

ROLLING_PROFIT_WINDOW_DAYS: int = 30  # 建築估值近 30 日滾動營業利益視窗（單位：日；規格已定 G27BA）

from silver_sim.buy_orders import (
    BuyOrderDeliveryReceipt,
    BuyOrderPurpose,
    PortBuyOrderBook,
)
from silver_sim.construction import (
    ConstructionKind,
    ConstructionManager,
    ConstructionProject,
    ConstructionRulesConfig,
    ConstructionStatus,
    HousingZoneQuota,
    HousingZoneRing,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import Fleet
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.market import CityMarket

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine
from silver_sim.population import (
    PopulationFlowConfig,
    PopulationFlowReport,
    PopulationRemainderBuckets,
    SatisfactionConfig,
    WorkshopLaborState,
    run_daily_population_flow,
    update_class_satisfactions,
)
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    PriceBand,
    PriceModel,
    WorkshopDemandSpec,
    WorkshopProductionCapacitySpec,
    compute_city_daily_consumption,
    compute_city_pricing_reference_rate,
)
from silver_sim.settlement import (
    RESIDENT_SUPPLY_PRIORITY,
    DailyLandRentChargeSpec,
    HousingOccupancySpec,
    ResidentClass,
    SettlementReport,
    WorkshopSettlementSpec,
    aggregate_resident_entitled_demands,
    compute_resident_class_demands,
    run_daily_settlement,
)
from silver_sim.warehouse import (
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)


@dataclass(frozen=True, slots=True)
class WorkshopState:
    """單一工坊之完整狀態（統合消耗量、生產、勞力與業主產能檔位／停工重啟週期資訊）。"""

    workshop_id: str
    owner_account: AccountId
    warehouse_id: WarehouseId
    worker_class: ResidentClass
    active_workers: int
    max_workers: int
    is_mothballed: bool
    output_good_id: str
    full_output_qty: Quantity
    full_input_demands: tuple[tuple[str, Quantity], ...] = ()
    completed_day: int = 0
    last_mothballed_day: int | None = None
    last_reopened_day: int | None = None
    capacity_ratio: Fraction | None = None
    last_throttled_day: int | None = None
    recipe_id: str | None = None
    tier: int = 1
    last_acquired_day: int | None = None

    def __post_init__(self) -> None:
        if self.recipe_id is None:
            object.__setattr__(self, "recipe_id", self.output_good_id)
        if self.capacity_ratio is None:
            resolved_ratio = Fraction(0) if self.is_mothballed else Fraction(1)
            object.__setattr__(self, "capacity_ratio", resolved_ratio)
        else:
            if not isinstance(self.capacity_ratio, Fraction):
                raise TypeError(
                    f"capacity_ratio must be Fraction | None, got {type(self.capacity_ratio).__name__}"
                )
            if self.capacity_ratio < 0 or self.capacity_ratio > 1:
                raise ValueError(
                    f"capacity_ratio must be in [0, 1], got {self.capacity_ratio}"
                )
            if self.capacity_ratio == 0 and not self.is_mothballed:
                object.__setattr__(self, "is_mothballed", True)
            elif self.capacity_ratio > 0 and self.is_mothballed:
                raise ValueError(
                    f"Cannot set is_mothballed=True when capacity_ratio={self.capacity_ratio} > 0"
                )

    @property
    def is_city_owned(self) -> bool:
        return self.owner_account.account_type in (
            AccountType.CITY,
            AccountType.CITY_LORD,
        )

    @property
    def effective_capacity_ratio(self) -> Fraction:
        if self.is_mothballed:
            return Fraction(0)
        assert self.capacity_ratio is not None
        return self.capacity_ratio

    @property
    def effective_max_workers(self) -> int:
        if self.is_mothballed:
            return 0
        ratio = self.effective_capacity_ratio
        if ratio <= 0:
            return 0
        scaled = Fraction(self.max_workers, 1) * ratio
        return scaled.numerator // scaled.denominator

    def to_demand_spec(self) -> WorkshopDemandSpec:
        return WorkshopDemandSpec(
            workshop_id=self.workshop_id,
            is_city_owned=self.is_city_owned,
            is_mothballed=self.is_mothballed,
            active_workers=self.active_workers,
            max_workers=self.max_workers,
            full_input_demands=self.full_input_demands,
        )

    def to_production_capacity_spec(self) -> WorkshopProductionCapacitySpec:
        return WorkshopProductionCapacitySpec(
            workshop_id=self.workshop_id,
            is_city_owned=self.is_city_owned,
            is_mothballed=self.is_mothballed,
            active_workers=self.active_workers,
            max_workers=self.max_workers,
            output_good_id=self.output_good_id,
            full_output_qty=self.full_output_qty,
        )

    def to_settlement_spec(self) -> WorkshopSettlementSpec:
        return WorkshopSettlementSpec(
            workshop_id=self.workshop_id,
            owner_account=self.owner_account,
            warehouse_id=self.warehouse_id,
            worker_class=self.worker_class,
            locked_workers=self.active_workers,
            max_workers=self.max_workers,
            is_mothballed=self.is_mothballed,
            output_good_id=self.output_good_id,
            full_output_qty=self.full_output_qty,
            full_input_demands=self.full_input_demands,
            recipe_id=self.recipe_id,
            tier=self.tier,
        )

    def to_labor_state(self) -> WorkshopLaborState:
        return WorkshopLaborState(
            workshop_id=self.workshop_id,
            worker_class=self.worker_class,
            active_workers=self.active_workers,
            max_workers=self.max_workers,
            is_mothballed=self.is_mothballed,
            is_city_owned=self.is_city_owned,
            effective_max_workers=self.effective_max_workers,
        )

    def with_active_workers(self, new_workers: int) -> WorkshopState:
        return replace(self, active_workers=new_workers)

    def with_capacity_ratio(self, new_ratio: Fraction, *, day: int) -> WorkshopState:
        """設定工坊業主產能檔位 [0, 1]：超過新上限的多餘員工當場釋出，不足處等次日自然補職。"""
        if isinstance(day, bool) or not isinstance(day, int) or day < 0:
            raise ValueError(f"day must be >= 0 int, got {day!r}")
        if new_ratio < 0 or new_ratio > 1:
            raise ValueError(f"new_ratio must be in [0, 1], got {new_ratio}")

        old_ratio = self.effective_capacity_ratio
        if new_ratio == 0:
            new_cap = 0
        else:
            scaled = Fraction(self.max_workers, 1) * new_ratio
            new_cap = scaled.numerator // scaled.denominator
        new_active = min(self.active_workers, new_cap)

        next_mb_day = self.last_mothballed_day
        next_ro_day = self.last_reopened_day
        next_th_day = self.last_throttled_day
        if new_ratio < old_ratio:
            next_th_day = day
            if new_ratio == 0:
                next_mb_day = day
        elif new_ratio > old_ratio:
            next_ro_day = day

        return replace(
            self,
            is_mothballed=(new_ratio == 0),
            capacity_ratio=new_ratio,
            active_workers=new_active,
            last_mothballed_day=next_mb_day,
            last_reopened_day=next_ro_day,
            last_throttled_day=next_th_day,
        )

    def with_mothballed(self, is_mothballed: bool, *, day: int) -> WorkshopState:
        """設定工坊封存／重啟狀態：封存立刻遣散所有在職員工；重啟亦維持 active_workers=0 等次日補職。"""
        if isinstance(day, bool) or not isinstance(day, int) or day < 0:
            raise ValueError(f"day must be >= 0 int, got {day!r}")
        if is_mothballed:
            return replace(
                self,
                is_mothballed=True,
                capacity_ratio=Fraction(0),
                active_workers=0,
                last_mothballed_day=day,
                last_throttled_day=day,
            )
        return replace(
            self,
            is_mothballed=False,
            capacity_ratio=Fraction(1),
            active_workers=0,
            last_reopened_day=day,
        )


@dataclass(frozen=True)
class CitySimulationConfig:
    """單城模擬執行期設定（全部由外部傳入，無 magic number）。"""

    money_scale: int
    qty_scale: int
    trade_tax_rate: Fraction
    inactive_city_workshop_weight: Fraction
    per_capita_consumption: dict[ResidentClass, dict[str, Fraction]]
    necessity_shortage_penalties: dict[ResidentClass, dict[str, Fraction]]
    consumer_good_bonuses: dict[ResidentClass, dict[str, Fraction]]
    wages_by_class: dict[ResidentClass, Fraction]
    rents_by_class: dict[ResidentClass, Fraction]
    satisfaction_config: SatisfactionConfig
    population_flow_config: PopulationFlowConfig
    local_production_reference_weight: Fraction = Fraction(0)
    inactive_city_workshop_production_weight: Fraction = Fraction(0)
    active_city_workshop_min_reference_ratio: Fraction = Fraction(0)
    city_trade_tax_share: Fraction = Fraction(0)
    land_rent_enabled: bool = False
    housing_land_rent_by_zone: Mapping[str, Fraction] = field(default_factory=dict)
    workshop_land_rent_by_tier: Mapping[int, Fraction] = field(default_factory=dict)
    housing_zone_scores: Mapping[str, int] = field(default_factory=dict)
    housing_standard_beds: int | None = None
    min_reference_rates_by_good: Mapping[str, Fraction] = field(default_factory=dict)

    def __post_init__(self) -> None:
        if self.local_production_reference_weight < 0:
            raise ValueError(
                f"local_production_reference_weight must be >= 0, "
                f"got {self.local_production_reference_weight}"
            )
        if self.inactive_city_workshop_production_weight < 0:
            raise ValueError(
                f"inactive_city_workshop_production_weight must be >= 0, "
                f"got {self.inactive_city_workshop_production_weight}"
            )
        if (
            self.active_city_workshop_min_reference_ratio < 0
            or self.active_city_workshop_min_reference_ratio > 1
        ):
            raise ValueError(
                f"active_city_workshop_min_reference_ratio must be in [0, 1], "
                f"got {self.active_city_workshop_min_reference_ratio}"
            )
        if self.city_trade_tax_share < 0 or self.city_trade_tax_share > 1:
            raise ValueError(
                f"city_trade_tax_share must be in [0, 1], "
                f"got {self.city_trade_tax_share}"
            )
        for gid, rate in self.min_reference_rates_by_good.items():
            if not gid or rate < 0:
                raise ValueError(
                    f"min_reference_rates_by_good[{gid!r}] must have non-empty key and rate >= 0, got {rate}"
                )


@dataclass(frozen=True, slots=True)
class HousingBuildingSpec:
    """單棟住宅建築規格（用於地段優先住滿制租金結算，economy_v9.md §2, §4.2）。"""

    building_id: str
    owner_account: AccountId
    beds: int
    location_score: int
    zone_ring: str | None = None
    completed_day: int = 0
    last_acquired_day: int | None = None

    def __post_init__(self) -> None:
        if not self.building_id:
            raise ValueError("building_id must be non-empty")
        if self.owner_account.account_type not in (
            AccountType.CITY,
            AccountType.CITY_LORD,
            AccountType.PLAYER,
            AccountType.TRADER,
        ):
            raise ValueError("Housing owner must be CITY, CITY_LORD, PLAYER, or TRADER")
        if self.beds < 0:
            raise ValueError(f"beds must be >= 0, got {self.beds}")

    def with_location_score(self, new_score: int) -> HousingBuildingSpec:
        """預留未來擴建城牆／城市升格時調整單棟住宅地段分。"""
        if isinstance(new_score, bool) or not isinstance(new_score, int):
            raise TypeError("new_score must be int")
        return replace(self, location_score=new_score)


@dataclass(frozen=True, slots=True)
class PreStep9CitySnapshot:
    """單日結算完成步驟 1～8 後、進入步驟 9 週檢 D1 決策前的中繼快照。"""

    round_index: int
    locked_prices: dict[str, Fraction]
    settlement: SettlementReport
    population_flow: PopulationFlowReport
    completed_project_ids: tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class DailyStepReport:
    """單日結算完整回報。"""

    round_index: int
    locked_prices: dict[str, Fraction]
    settlement: SettlementReport
    population_flow: PopulationFlowReport
    new_daily_consumption: DailyConsumptionSnapshot
    post_settlement_prices: dict[str, Fraction]
    post_settlement_bands: dict[str, PriceBand]
    completed_project_ids: tuple[str, ...] = ()


def _build_housing_occupancies(
    *,
    populations: dict[ResidentClass, int],
    housing_buildings: tuple[HousingBuildingSpec, ...],
    buildings_presorted: bool = False,
) -> tuple[HousingOccupancySpec, ...]:
    """依地段優先住滿制（地段分數由高至低、同分按建築 ID）由富→精→中→貧依序住滿並彙總各業主入住人數。"""
    if not housing_buildings:
        return ()

    ordered_buildings = (
        housing_buildings
        if buildings_presorted
        else tuple(
            sorted(
                housing_buildings,
                key=lambda b: (-b.location_score, b.building_id),
            )
        )
    )
    n_buildings = len(ordered_buildings)
    b_idx = 0
    first_b = ordered_buildings[0]
    avail = first_b.beds
    cur_owner = first_b.owner_account
    cur_owner_map: dict[ResidentClass, int] = {}
    owner_class_counts: dict[AccountId, dict[ResidentClass, int]] = {
        cur_owner: cur_owner_map
    }

    for cls in RESIDENT_SUPPLY_PRIORITY:
        if b_idx >= n_buildings:
            break
        remaining = populations.get(cls, 0)
        while remaining > 0:
            while avail == 0:
                b_idx += 1
                if b_idx >= n_buildings:
                    break
                b = ordered_buildings[b_idx]
                avail = b.beds
                owner = b.owner_account
                if owner != cur_owner:
                    cur_owner = owner
                    existing_map = owner_class_counts.get(owner)
                    if existing_map is None:
                        cur_owner_map = {}
                        owner_class_counts[owner] = cur_owner_map
                    else:
                        cur_owner_map = existing_map
            if b_idx >= n_buildings:
                break
            seated = remaining if remaining < avail else avail
            cur_owner_map[cls] = cur_owner_map.get(cls, 0) + seated
            remaining -= seated
            avail -= seated

    for idx in range(b_idx + 1, n_buildings):
        owner = ordered_buildings[idx].owner_account
        if owner not in owner_class_counts:
            owner_class_counts[owner] = {}

    return tuple(
        HousingOccupancySpec(
            owner_account=acct,
            residents_by_class=tuple(
                (cls, owner_class_counts[acct][cls])
                for cls in RESIDENT_SUPPLY_PRIORITY
                if owner_class_counts[acct].get(cls, 0) > 0
            ),
        )
        for acct in sorted(owner_class_counts.keys())
    )


def _resolve_housing_zone_ring(
    building: HousingBuildingSpec,
    zone_scores: Mapping[str, int],
) -> str:
    if building.zone_ring is not None:
        return building.zone_ring
    for z_name, z_sc in sorted(zone_scores.items(), key=lambda kv: (-kv[1], kv[0])):
        if building.location_score == z_sc:
            return z_name
    best_name: str | None = None
    best_dist: int | None = None
    for z_name, z_sc in sorted(zone_scores.items(), key=lambda kv: (-kv[1], kv[0])):
        dist = abs(building.location_score - z_sc)
        if best_dist is None or dist < best_dist:
            best_dist = dist
            best_name = z_name
    return best_name or HousingZoneRing.SUBURB.value


def _build_housing_occupancies_with_zones(
    *,
    populations: dict[ResidentClass, int],
    housing_buildings: tuple[HousingBuildingSpec, ...],
    zone_scores: Mapping[str, int],
    buildings_presorted: bool = False,
) -> tuple[HousingOccupancySpec, ...]:
    """依地段優先住滿制分配各階人口並同步保留每棟所屬三圈（inner_core/city_outer/suburb）分攤統計。"""
    if not housing_buildings:
        return ()

    ordered_buildings = (
        housing_buildings
        if buildings_presorted
        else tuple(
            sorted(
                housing_buildings,
                key=lambda b: (-b.location_score, b.building_id),
            )
        )
    )
    owner_class_counts: dict[AccountId, dict[ResidentClass, int]] = {}
    zone_counts: dict[AccountId, dict[str, dict[ResidentClass, int]]] = {}
    zone_building_counts: dict[AccountId, dict[str, int]] = {}
    zone_beds_counts: dict[AccountId, dict[str, int]] = {}
    for b in ordered_buildings:
        zr = _resolve_housing_zone_ring(b, zone_scores)
        z_bc = zone_building_counts.setdefault(b.owner_account, {})
        z_bc[zr] = z_bc.get(zr, 0) + 1
        z_bed = zone_beds_counts.setdefault(b.owner_account, {})
        z_bed[zr] = z_bed.get(zr, 0) + b.beds
        zone_counts.setdefault(b.owner_account, {}).setdefault(zr, {})

    n_buildings = len(ordered_buildings)
    b_idx = 0
    cur_b = ordered_buildings[0]
    avail = cur_b.beds
    cur_acct = cur_b.owner_account
    cur_zone = _resolve_housing_zone_ring(cur_b, zone_scores)
    cur_owner_map = owner_class_counts.setdefault(cur_acct, {})
    cur_zone_map = zone_counts[cur_acct][cur_zone]

    for cls in RESIDENT_SUPPLY_PRIORITY:
        if b_idx >= n_buildings:
            break
        remaining = populations.get(cls, 0)
        while remaining > 0:
            while avail == 0:
                b_idx += 1
                if b_idx >= n_buildings:
                    break
                cur_b = ordered_buildings[b_idx]
                avail = cur_b.beds
                cur_acct = cur_b.owner_account
                cur_zone = _resolve_housing_zone_ring(cur_b, zone_scores)
                cur_owner_map = owner_class_counts.setdefault(cur_acct, {})
                cur_zone_map = zone_counts[cur_acct][cur_zone]
            if b_idx >= n_buildings:
                break
            seated = remaining if remaining < avail else avail
            cur_owner_map[cls] = cur_owner_map.get(cls, 0) + seated
            cur_zone_map[cls] = cur_zone_map.get(cls, 0) + seated
            remaining -= seated
            avail -= seated

    return tuple(
        HousingOccupancySpec(
            owner_account=acct,
            residents_by_class=tuple(
                (cls, owner_class_counts.get(acct, {}).get(cls, 0))
                for cls in RESIDENT_SUPPLY_PRIORITY
                if owner_class_counts.get(acct, {}).get(cls, 0) > 0
            ),
            zone_residents_by_class=tuple(
                (
                    zr,
                    tuple(
                        (cls, zone_counts[acct][zr].get(cls, 0))
                        for cls in RESIDENT_SUPPLY_PRIORITY
                        if zone_counts[acct][zr].get(cls, 0) > 0
                    ),
                    zone_building_counts[acct][zr],
                    zone_beds_counts[acct][zr],
                )
                for zr in sorted(zone_building_counts[acct].keys())
            ),
        )
        for acct in sorted(zone_building_counts.keys())
    )


class SingleCitySimulation:
    """單一城市完整日迴圈控制器（交易期 → 結算期 → 滿意度／人口 → 完工落成 → 重算價格）。"""

    def __init__(
        self,
        *,
        city_id: str,
        config: CitySimulationConfig,
        price_model: PriceModel,
        tracked_goods: tuple[str, ...],
        specialty_goods: frozenset[str],
        initial_populations: dict[ResidentClass, int],
        initial_satisfactions: dict[ResidentClass, Fraction] | None,
        housing_buildings: tuple[HousingBuildingSpec, ...],
        workshops: tuple[WorkshopState, ...],
        ledger: Ledger,
        warehouse_registry: WarehouseRegistry,
        city_account: AccountId,
        gov_account: AccountId,
        city_warehouse: Warehouse,
        housing_zone_quota: HousingZoneQuota | None = None,
        construction_rules: ConstructionRulesConfig | None = None,
        governor_account: AccountId | None = None,
        municipal_treasury_account: AccountId | None = None,
        city_lord_account: AccountId | None = None,
    ) -> None:
        self._city_id = city_id
        self._config = config
        self._price_model = price_model
        self._tracked_goods = tuple(sorted(tracked_goods))
        self._ledger = ledger
        self._warehouse_registry = warehouse_registry
        self._city_account = city_account
        resolved_treasury = (
            city_account
            if municipal_treasury_account is None
            else municipal_treasury_account
        )
        if resolved_treasury.account_type not in (
            AccountType.CITY,
            AccountType.CITY_TREASURY,
        ):
            raise ValueError(
                f"municipal_treasury_account must be CITY or CITY_TREASURY, got {resolved_treasury}"
            )
        if governor_account is not None and governor_account.account_type not in (
            AccountType.PLAYER,
            AccountType.TRADER,
        ):
            raise ValueError(
                f"governor_account must be PLAYER or TRADER, got {governor_account}"
            )
        resolved_lord = city_account if city_lord_account is None else city_lord_account
        if resolved_lord.account_type not in (
            AccountType.CITY,
            AccountType.CITY_LORD,
        ):
            raise ValueError(
                f"city_lord_account must be CITY or CITY_LORD, got {resolved_lord}"
            )
        self._governor_account = governor_account
        self._governor_self_land_rent_mult: Fraction = Fraction(1, 1)
        self._non_governor_workshop_land_rent_mult: Fraction = Fraction(1, 1)
        self._municipal_treasury_account = resolved_treasury
        self._city_lord_account = resolved_lord
        self._gov_account = gov_account
        self._city_warehouse = city_warehouse
        self._housing_buildings = tuple(
            sorted(housing_buildings, key=lambda b: (-b.location_score, b.building_id))
        )
        self._total_beds = sum(b.beds for b in self._housing_buildings)
        self._workshops: tuple[WorkshopState, ...] = tuple(
            sorted(workshops, key=lambda w: w.workshop_id)
        )
        self._cached_active_daily_production: Mapping[str, Fraction] | None = None
        self._cached_active_workshop_counts: Mapping[str, int] | None = None
        self._populations: dict[ResidentClass, int] = {
            cls: initial_populations.get(cls, 0) for cls in RESIDENT_SUPPLY_PRIORITY
        }
        self._cached_resident_class_demands: dict[ResidentClass, dict[str, Quantity]] | None = None
        self._cached_resident_demands_pops: dict[ResidentClass, int] | None = None
        self._consumption_and_ref_dirty: bool = True
        self._cached_daily_consumption: DailyConsumptionSnapshot | None = None
        self._cached_pricing_reference_rate: DailyConsumptionSnapshot | None = None
        self._cached_consumption_populations: dict[ResidentClass, int] | None = None
        self._cached_consumption_workshops_ref: tuple[WorkshopState, ...] | None = None
        # §6 冷啟動與空階層：無人口階層滿意度以遷入門檻起步
        self._satisfactions: dict[ResidentClass, Fraction] = {}
        self._last_resident_consumption_satisfied: dict[tuple[ResidentClass, str], bool] = {}
        self._workshop_daily_ebitda_history: dict[str, deque[int]] = {}
        self._housing_daily_noi_history: dict[str, deque[int]] = {}
        for cls in RESIDENT_SUPPLY_PRIORITY:
            if self._populations[cls] == 0:
                self._satisfactions[cls] = config.satisfaction_config.migration_threshold
            elif initial_satisfactions is not None and cls in initial_satisfactions:
                self._satisfactions[cls] = initial_satisfactions[cls]
            else:
                self._satisfactions[cls] = config.satisfaction_config.migration_threshold

        self._remainders = PopulationRemainderBuckets.zero()
        self._current_round = 0

        self._buy_order_book = PortBuyOrderBook(
            city_id=city_id, qty_scale=config.qty_scale
        )
        self._housing_zone_quota = housing_zone_quota
        self._construction_rules = construction_rules
        self._construction_manager: ConstructionManager | None = (
            ConstructionManager(
                city_id=city_id,
                qty_scale=config.qty_scale,
                money_scale=config.money_scale,
                rules=construction_rules,
                housing_zone_quota=housing_zone_quota,
            )
            if construction_rules is not None
            else None
        )
        # 累計盤中直接經港口收購單交付工地或立項當下領走之施工消耗（待日終全球守恆一次取走核對）
        self._pending_construction_consumed_raw: dict[str, int] = {}
        # 累計盤中直接經港口收購單交付造船或日終造船直購領走之造船實體建材消耗（獨立追蹤桶，與 construction_consumed 分離）
        self._pending_shipbuilding_consumed_raw: dict[str, int] = {}
        # 累計官府採辦交貨貨物消耗（獨立追蹤桶，維持全 20 貨守恆）
        self._pending_official_procurement_consumed_raw: dict[str, int] = {}
        self._shipbuilding_delivery_callback: (
            Callable[[str, str, Quantity, int], None] | None
        ) = None
        self._polity_governance = None
        self._official_procurement_engine = None
        self._phase_timings: dict[str, float] | None = None

        initial_consumption, initial_pricing_ref = (
            self._compute_current_consumption_and_pricing_ref()
        )
        self._cached_daily_consumption = initial_consumption
        self._cached_pricing_reference_rate = initial_pricing_ref
        self._cached_consumption_populations = dict(self._populations)
        self._cached_consumption_workshops_ref = self._workshops
        self._consumption_and_ref_dirty = False
        self._market = CityMarket(
            city_id=city_id,
            city_account=city_account,
            gov_account=gov_account,
            city_warehouse=city_warehouse,
            ledger=ledger,
            price_model=price_model,
            trade_tax_rate=config.trade_tax_rate,
            daily_consumption=initial_consumption,
            specialty_goods=specialty_goods,
            pricing_reference_rate=initial_pricing_ref,
            city_trade_tax_share=config.city_trade_tax_share,
            city_tax_account=resolved_treasury,
        )

    def set_accounting_engine(self, engine: AccountingEngine | None) -> None:
        """掛載或停用獨立會計引擎（同步綁定至市場與工地管理器）。"""
        self._market.set_accounting_engine(engine)
        if self._construction_manager is not None:
            self._construction_manager.set_accounting_engine(engine)

    def set_polity_governance(self, gov) -> None:
        """掛載五大通商圈治理控制器（同步綁定至市場）。"""
        self._polity_governance = gov
        self._market.set_polity_governance(gov)

    def set_official_procurement_engine(self, engine) -> None:
        """掛載官府採辦與應急徵購引擎。"""
        self._official_procurement_engine = engine

    def set_governor_account(self, account: AccountId | None) -> None:
        """更新本港在任特許商首帳戶。"""
        if account is not None and account.account_type not in (
            AccountType.PLAYER,
            AccountType.TRADER,
        ):
            raise ValueError(
                f"governor_account must be PLAYER or TRADER, got {account}"
            )
        self._governor_account = account

    @property
    def governor_self_land_rent_mult(self) -> Fraction:
        return self._governor_self_land_rent_mult

    @property
    def non_governor_workshop_land_rent_mult(self) -> Fraction:
        return self._non_governor_workshop_land_rent_mult

    def set_governor_land_rent_policy(
        self,
        governor_account: AccountId | None,
        governor_self_mult: Fraction = Fraction(1, 1),
        non_governor_workshop_mult: Fraction = Fraction(1, 1),
    ) -> None:
        """設定本港商首差別地租政令：商首自繳（宅＋坊）乘數與外商工坊乘數（公產與外商民宅不受重課）。"""
        if not isinstance(governor_self_mult, Fraction):
            raise TypeError(
                f"governor_self_mult must be Fraction, got {type(governor_self_mult).__name__}"
            )
        if not isinstance(non_governor_workshop_mult, Fraction):
            raise TypeError(
                "non_governor_workshop_mult must be Fraction, "
                f"got {type(non_governor_workshop_mult).__name__}"
            )
        if governor_self_mult < 0:
            raise ValueError(
                f"governor_self_mult must be >= 0, got {governor_self_mult}"
            )
        if non_governor_workshop_mult < 0:
            raise ValueError(
                f"non_governor_workshop_mult must be >= 0, got {non_governor_workshop_mult}"
            )
        self.set_governor_account(governor_account)
        self._governor_self_land_rent_mult = governor_self_mult
        self._non_governor_workshop_land_rent_mult = non_governor_workshop_mult

    def _effective_housing_land_rent_multiplier(self, owner: AccountId) -> Fraction:
        base_mult = (
            self._polity_governance.land_rent_multiplier(self._city_id, owner)
            if self._polity_governance is not None and self._polity_governance.enabled
            else Fraction(1, 1)
        )
        if self._governor_account is not None and owner == self._governor_account:
            return base_mult * self._governor_self_land_rent_mult
        return base_mult

    def _effective_workshop_land_rent_multiplier(self, owner: AccountId) -> Fraction:
        base_mult = (
            self._polity_governance.land_rent_multiplier(self._city_id, owner)
            if self._polity_governance is not None and self._polity_governance.enabled
            else Fraction(1, 1)
        )
        if self._governor_account is not None:
            if owner == self._governor_account:
                return base_mult * self._governor_self_land_rent_mult
            if owner.account_type in (AccountType.PLAYER, AccountType.TRADER):
                return base_mult * self._non_governor_workshop_land_rent_mult
        return base_mult

    def merchant_base_land_rent_breakdown(self) -> dict[AccountId, tuple[int, int]]:
        """回傳城內私家商號（PLAYER/TRADER）未套用差別地租乘數之 (工坊基礎日地租raw, 民宅基礎日地租raw)。"""
        if not self._config.land_rent_enabled:
            return {}
        m_scale = self._config.money_scale
        std_beds = self._config.housing_standard_beds
        h_counts: dict[AccountId, dict[str, tuple[int, int]]] = {}
        for b in self._housing_buildings:
            if b.owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
                continue
            zr = _resolve_housing_zone_ring(b, self._config.housing_zone_scores)
            om = h_counts.setdefault(b.owner_account, {})
            prev_cnt, prev_beds = om.get(zr, (0, 0))
            om[zr] = (prev_cnt + 1, prev_beds + b.beds)
        w_raw: dict[AccountId, int] = {}
        for ws in self._workshops:
            if ws.owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
                continue
            unit_raw = Money.from_fraction(
                self._config.workshop_land_rent_by_tier.get(ws.tier, Fraction(0)),
                m_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            ).raw
            w_raw[ws.owner_account] = w_raw.get(ws.owner_account, 0) + unit_raw
        h_raw: dict[AccountId, int] = {}
        for owner, om in h_counts.items():
            total_h = 0
            for zr, (b_cnt, b_beds) in sorted(om.items()):
                equiv_units = (
                    Fraction(b_beds, std_beds)
                    if std_beds is not None and std_beds > 0
                    else Fraction(b_cnt, 1)
                )
                unit_rent = self._config.housing_land_rent_by_zone.get(zr, Fraction(0))
                total_h += Money.from_fraction(
                    equiv_units * unit_rent,
                    m_scale,
                    rounding=MoneyRounding.CITY_RECEIVES,
                ).raw
            h_raw[owner] = total_h
        owners = set(w_raw.keys()) | set(h_raw.keys())
        return {o: (w_raw.get(o, 0), h_raw.get(o, 0)) for o in owners}

    def record_official_procurement_consumed(self, good_id: str, qty_raw: int) -> None:
        """記錄當日官府採辦直購消耗量（raw），供日終全球貨物守恆核對。"""
        if qty_raw > 0:
            self._pending_official_procurement_consumed_raw[good_id] = (
                self._pending_official_procurement_consumed_raw.get(good_id, 0) + qty_raw
            )

    def consume_pending_official_procurement_consumed(self) -> dict[str, int]:
        """取走並清空本日累計之官府採辦消耗量（raw）。"""
        taken = self._pending_official_procurement_consumed_raw
        self._pending_official_procurement_consumed_raw = {}
        return taken

    def set_shipbuilding_delivery_callback(
        self, callback: Callable[[str, str, Quantity, int], None] | None
    ) -> None:
        """掛載或停用造船廠 PortBuyOrder 交貨回調。"""
        self._shipbuilding_delivery_callback = callback

    @property
    def city_id(self) -> str:
        return self._city_id

    @property
    def city_account(self) -> AccountId:
        return self._city_account

    @property
    def city_lord_account(self) -> AccountId:
        return self._city_lord_account

    @property
    def governor_account(self) -> AccountId | None:
        return self._governor_account

    @property
    def municipal_treasury_account(self) -> AccountId:
        return self._municipal_treasury_account

    @property
    def config(self) -> CitySimulationConfig:
        return self._config

    @property
    def price_model(self) -> PriceModel:
        return self._price_model

    @property
    def tracked_goods(self) -> tuple[str, ...]:
        return self._tracked_goods

    @property
    def current_round(self) -> int:
        return self._current_round

    @property
    def warehouse_registry(self) -> WarehouseRegistry:
        return self._warehouse_registry

    @property
    def gov_account(self) -> AccountId:
        return self._gov_account

    @property
    def market(self) -> CityMarket:
        return self._market

    @property
    def ledger(self) -> Ledger:
        return self._ledger

    @property
    def city_warehouse(self) -> Warehouse:
        return self._city_warehouse

    @property
    def housing_buildings(self) -> tuple[HousingBuildingSpec, ...]:
        return self._housing_buildings

    @property
    def total_beds(self) -> int:
        return self._total_beds

    @property
    def buy_order_book(self) -> PortBuyOrderBook:
        return self._buy_order_book

    @property
    def housing_zone_quota(self) -> HousingZoneQuota | None:
        return self._housing_zone_quota

    @property
    def construction_rules(self) -> ConstructionRulesConfig | None:
        return self._construction_rules

    @property
    def construction_manager(self) -> ConstructionManager | None:
        return self._construction_manager

    @property
    def populations(self) -> dict[ResidentClass, int]:
        return dict(self._populations)

    @property
    def total_population(self) -> int:
        return sum(self._populations.values())

    @property
    def satisfactions(self) -> dict[ResidentClass, Fraction]:
        return dict(self._satisfactions)

    @property
    def last_resident_consumption_satisfied(self) -> dict[tuple[ResidentClass, str], bool]:
        return dict(self._last_resident_consumption_satisfied)

    @property
    def workshops(self) -> tuple[WorkshopState, ...]:
        return self._workshops

    def _invalidate_workshop_caches(self) -> None:
        self._cached_active_daily_production = None
        self._cached_active_workshop_counts = None
        self._consumption_and_ref_dirty = True

    @property
    def active_daily_production_by_good(self) -> Mapping[str, Fraction]:
        """回傳本城當下所有在職且未封存工坊之各貨日產能彙總（惰性快取，工坊狀態異動即自動失效）。"""
        cached = self._cached_active_daily_production
        if cached is not None:
            return cached
        active_num_sums: dict[tuple[str, Quantity, int], int] = {}
        for ws in self._workshops:
            if ws.is_mothballed or ws.active_workers <= 0 or ws.max_workers <= 0:
                continue
            if ws.full_output_qty.raw > 0:
                key = (ws.output_good_id, ws.full_output_qty, ws.max_workers)
                active_num_sums[key] = active_num_sums.get(key, 0) + ws.active_workers
        local_prod: dict[str, Fraction] = {}
        for (out_gid, out_qty, max_workers), active_sum in active_num_sums.items():
            ws_out = out_qty.to_fraction() * Fraction(active_sum, max_workers)
            if ws_out > 0:
                local_prod[out_gid] = local_prod.get(out_gid, Fraction(0)) + ws_out
        frozen: Mapping[str, Fraction] = MappingProxyType(local_prod)
        self._cached_active_daily_production = frozen
        return frozen

    @property
    def active_workshop_counts_by_good(self) -> Mapping[str, int]:
        """回傳本城當下各貨在職且未封存工坊棟數（惰性快取，工坊狀態異動即自動失效）。"""
        cached = self._cached_active_workshop_counts
        if cached is not None:
            return cached
        counts: dict[str, int] = {}
        for ws in self._workshops:
            if ws.is_mothballed or ws.active_workers <= 0 or ws.max_workers <= 0:
                continue
            counts[ws.output_good_id] = counts.get(ws.output_good_id, 0) + 1
        frozen: Mapping[str, int] = MappingProxyType(counts)
        self._cached_active_workshop_counts = frozen
        return frozen

    @property
    def remainders(self) -> PopulationRemainderBuckets:
        return self._remainders

    def record_pending_construction_consumed(self, good_id: str, qty_raw: int) -> None:
        """登記施工材料直接消耗量（供 MultiCityWorld 全球貨物守恆核對）。"""
        if qty_raw > 0:
            self._pending_construction_consumed_raw[good_id] = (
                self._pending_construction_consumed_raw.get(good_id, 0) + qty_raw
            )

    def consume_pending_construction_consumed(self) -> dict[str, int]:
        """取出並清空自前次讀取以來於盤中／立項時消耗之施工材料（供 MultiCityWorld 全球守恆核對）。"""
        snapshot = dict(self._pending_construction_consumed_raw)
        self._pending_construction_consumed_raw.clear()
        return snapshot

    def record_shipbuilding_consumed(self, good_id: str, qty_raw: int) -> None:
        """登記船塢直接消耗之實體建材量（供 MultiCityWorld 全球貨物守恆核對）。"""
        if qty_raw > 0:
            self._pending_shipbuilding_consumed_raw[good_id] = (
                self._pending_shipbuilding_consumed_raw.get(good_id, 0) + qty_raw
            )

    def consume_pending_shipbuilding_consumed(self) -> dict[str, int]:
        """取出並清空自前次讀取以來於盤中／日終消耗之造船實體建材（供 MultiCityWorld 全球守恆核對）。"""
        snapshot = dict(self._pending_shipbuilding_consumed_raw)
        self._pending_shipbuilding_consumed_raw.clear()
        return snapshot

    def has_gathering_city_construction_for_good(self, good_id: str) -> bool:
        """檢查本城當下是否有任何尚在 GATHERING_MATERIALS 且仍缺指定材料之城市建築工地（住宅／工坊優先）。"""
        if self._construction_manager is None:
            return False
        for proj in self._construction_manager.list_projects():
            if proj.owner_account.account_type not in (
                AccountType.CITY,
                AccountType.CITY_LORD,
                AccountType.CITY_TREASURY,
            ):
                continue
            if proj.status is not ConstructionStatus.GATHERING_MATERIALS:
                continue
            rem = proj.shortfall_of(good_id, self._config.qty_scale)
            if rem.raw > 0:
                return True
        return False

    def start_housing_construction(
        self,
        *,
        owner_account: AccountId,
        owner_warehouse: Warehouse,
        beds: int,
        required_materials: Mapping[str, Quantity],
        base_prices: Mapping[str, Fraction],
        total_build_days: int,
        cash_cost: Money,
        round_index: int | None = None,
        project_id: str | None = None,
        building_id: str | None = None,
        prefer_outer_suburb: bool = False,
    ) -> ConstructionProject:
        """立項城市或玩家住宅工程（注意：嚴禁更動市場 daily_consumption）。"""
        if self._construction_manager is None:
            raise RuntimeError(
                f"City {self._city_id!r} has no construction_rules configured"
            )
        if building_id is not None and any(
            b.building_id == building_id for b in self._housing_buildings
        ):
            raise ValueError(f"Duplicate building_id already exists: {building_id!r}")

        resolved_round = (
            self._current_round + 1 if round_index is None else round_index
        )
        project, pulled = self._construction_manager.start_housing_project(
            round_index=resolved_round,
            owner_account=owner_account,
            owner_warehouse=owner_warehouse,
            ledger=self._ledger,
            buy_order_book=self._buy_order_book,
            daily_consumption=self._market.daily_consumption,
            beds=beds,
            required_materials=required_materials,
            base_prices=base_prices,
            total_build_days=total_build_days,
            cash_cost=cash_cost,
            project_id=project_id,
            building_id=building_id,
            city_market=self._market,
            prefer_outer_suburb=prefer_outer_suburb,
        )
        for gid, qty in pulled.items():
            if qty.raw > 0:
                self._pending_construction_consumed_raw[gid] = (
                    self._pending_construction_consumed_raw.get(gid, 0) + qty.raw
                )
        return project

    def start_workshop_construction(
        self,
        *,
        owner_account: AccountId,
        owner_warehouse: Warehouse,
        worker_class: ResidentClass,
        max_workers: int,
        output_good_id: str,
        full_output_qty: Quantity,
        full_input_demands: tuple[tuple[str, Quantity], ...],
        required_materials: Mapping[str, Quantity],
        base_prices: Mapping[str, Fraction],
        total_build_days: int,
        cash_cost: Money,
        round_index: int | None = None,
        project_id: str | None = None,
        workshop_id: str | None = None,
        recipe_id: str | None = None,
        tier: int = 1,
        fixed_gx: int | None = None,
        fixed_gy: int | None = None,
        fixed_facing: str = "",
    ) -> ConstructionProject:
        """立項城市或玩家郊區工坊工程（不佔住宅圈層；嚴禁更動 daily_consumption）。"""
        if self._construction_manager is None:
            raise RuntimeError(
                f"City {self._city_id!r} has no construction_rules configured"
            )
        if workshop_id is not None and any(
            ws.workshop_id == workshop_id for ws in self._workshops
        ):
            raise ValueError(f"Duplicate workshop_id already exists: {workshop_id!r}")

        resolved_round = (
            self._current_round + 1 if round_index is None else round_index
        )
        project, pulled = self._construction_manager.start_workshop_project(
            round_index=resolved_round,
            owner_account=owner_account,
            owner_warehouse=owner_warehouse,
            ledger=self._ledger,
            buy_order_book=self._buy_order_book,
            daily_consumption=self._market.daily_consumption,
            worker_class=worker_class,
            max_workers=max_workers,
            output_good_id=output_good_id,
            full_output_qty=full_output_qty,
            full_input_demands=full_input_demands,
            required_materials=required_materials,
            base_prices=base_prices,
            total_build_days=total_build_days,
            cash_cost=cash_cost,
            project_id=project_id,
            workshop_id=workshop_id,
            recipe_id=recipe_id,
            tier=tier,
            city_market=self._market,
            fixed_gx=fixed_gx,
            fixed_gy=fixed_gy,
            fixed_facing=fixed_facing,
        )
        for gid, qty in pulled.items():
            if qty.raw > 0:
                self._pending_construction_consumed_raw[gid] = (
                    self._pending_construction_consumed_raw.get(gid, 0) + qty.raw
                )
        return project

    def _make_construction_delivery_callback(
        self,
    ) -> Callable[[str, str, Quantity], None] | None:
        if self._construction_manager is None and self._polity_governance is None:
            return None
        cm = self._construction_manager
        pg = self._polity_governance
        cid = self._city_id

        def _on_delivery(project_id: str, good_id: str, qty: Quantity) -> None:
            if pg is not None and pg.on_construction_delivery(cid, project_id, good_id, qty):
                self._pending_construction_consumed_raw[good_id] = (
                    self._pending_construction_consumed_raw.get(good_id, 0) + qty.raw
                )
                return
            if cm is not None:
                cm.receive_buy_order_delivery(project_id, good_id, qty)
                self._pending_construction_consumed_raw[good_id] = (
                    self._pending_construction_consumed_raw.get(good_id, 0) + qty.raw
                )

        return _on_delivery

    def _make_shipbuilding_delivery_callback(
        self,
    ) -> Callable[[str, str, Quantity, int], None] | None:
        cb = self._shipbuilding_delivery_callback
        if cb is None:
            return None

        def _on_sb_delivery(
            order_id: str, good_id: str, qty: Quantity, gross_amount_raw: int
        ) -> None:
            cb(order_id, good_id, qty, gross_amount_raw)
            self._pending_shipbuilding_consumed_raw[good_id] = (
                self._pending_shipbuilding_consumed_raw.get(good_id, 0) + qty.raw
            )

        return _on_sb_delivery

    def _make_official_procurement_delivery_callback(
        self,
    ) -> Callable[[str, str, str, Quantity, int, bool], None] | None:
        op = self._official_procurement_engine
        if op is None:
            return None

        def _on_op_delivery(
            order_id: str,
            procurement_kind: str,
            good_id: str,
            qty: Quantity,
            gross_amount_raw: int,
            order_closed: bool,
        ) -> None:
            op.on_delivery(order_id, procurement_kind, good_id, qty, gross_amount_raw)
            if order_closed:
                op.on_order_closed(order_id)
            self._pending_official_procurement_consumed_raw[good_id] = (
                self._pending_official_procurement_consumed_raw.get(good_id, 0) + qty.raw
            )

        return _on_op_delivery

    def deliver_fleet_to_buy_order(
        self,
        *,
        fleet: Fleet,
        order_id: str,
        quantity: Quantity,
        round_index: int | None = None,
    ) -> BuyOrderDeliveryReceipt:
        """停港船隊對本城單張 PortBuyOrder 交貨。"""
        resolved_round = (
            self._current_round + 1 if round_index is None else round_index
        )
        return self._buy_order_book.execute_fleet_delivery_to_order(
            order_id=order_id,
            fleet=fleet,
            market=self._market,
            round_index=resolved_round,
            quantity=quantity,
            warehouses=self._all_warehouses_map(),
            on_construction_delivery=self._make_construction_delivery_callback(),
            on_shipbuilding_delivery=self._make_shipbuilding_delivery_callback(),
            on_official_procurement_delivery=self._make_official_procurement_delivery_callback(),
        )

    def deliver_fleet_to_buy_orders(
        self,
        *,
        fleet: Fleet,
        good_id: str,
        max_quantity: Quantity,
        round_index: int | None = None,
    ) -> tuple[BuyOrderDeliveryReceipt, ...]:
        """停港船隊依集中優先序對本城指定貨物之有效 PortBuyOrder 交貨。"""
        resolved_round = (
            self._current_round + 1 if round_index is None else round_index
        )
        return self._buy_order_book.execute_fleet_delivery(
            fleet=fleet,
            market=self._market,
            round_index=resolved_round,
            good_id=good_id,
            max_quantity=max_quantity,
            warehouses=self._all_warehouses_map(),
            on_construction_delivery=self._make_construction_delivery_callback(),
            on_shipbuilding_delivery=self._make_shipbuilding_delivery_callback(),
            on_official_procurement_delivery=self._make_official_procurement_delivery_callback(),
        )

    def mothball_workshop(
        self, workshop_id: str, *, day: int | None = None
    ) -> WorkshopState:
        """主動封存指定工坊並立刻將 active_workers 歸零（釋放人力回失業池、隔日免付工資）。"""
        resolved_day = self._current_round if day is None else day
        updated_list: list[WorkshopState] = []
        target_ws: WorkshopState | None = None
        for ws in self._workshops:
            if ws.workshop_id == workshop_id:
                if ws.is_mothballed:
                    raise ValueError(f"Workshop {workshop_id!r} is already mothballed")
                target_ws = ws.with_mothballed(True, day=resolved_day)
                updated_list.append(target_ws)
            else:
                updated_list.append(ws)
        if target_ws is None:
            raise KeyError(f"Workshop not found in {self._city_id!r}: {workshop_id!r}")
        self._workshops = tuple(sorted(updated_list, key=lambda w: w.workshop_id))
        self._invalidate_workshop_caches()
        return target_ws

    def reopen_workshop(
        self, workshop_id: str, *, day: int | None = None
    ) -> WorkshopState:
        """免費重啟已封存之指定工坊（0 元、0 建材、0 工期；維持 active_workers=0 等次日自然補職）。"""
        resolved_day = self._current_round if day is None else day
        updated_list: list[WorkshopState] = []
        target_ws: WorkshopState | None = None
        for ws in self._workshops:
            if ws.workshop_id == workshop_id:
                if not ws.is_mothballed:
                    raise ValueError(f"Workshop {workshop_id!r} is not mothballed")
                target_ws = ws.with_mothballed(False, day=resolved_day)
                updated_list.append(target_ws)
            else:
                updated_list.append(ws)
        if target_ws is None:
            raise KeyError(f"Workshop not found in {self._city_id!r}: {workshop_id!r}")
        self._workshops = tuple(sorted(updated_list, key=lambda w: w.workshop_id))
        self._invalidate_workshop_caches()
        return target_ws

    def remove_workshop(self, workshop_id: str) -> WorkshopState | None:
        """拆除指定工坊並清理快取與滾動損益歷史；不改動 populations，使在職人力自然回歸失業池。"""
        remaining: list[WorkshopState] = []
        removed: WorkshopState | None = None
        for ws in self._workshops:
            if ws.workshop_id == workshop_id and removed is None:
                removed = ws
            else:
                remaining.append(ws)
        if removed is None:
            return None
        self._workshops = tuple(sorted(remaining, key=lambda w: w.workshop_id))
        self._invalidate_workshop_caches()
        self._workshop_daily_ebitda_history.pop(workshop_id, None)
        return removed

    def owner_good_capacity_ratio(
        self, owner_account: AccountId, good_id: str
    ) -> Fraction:
        """查詢指定業主於本城特定貨物之現行產能檔位（無既有廠則預設滿編 1）。"""
        ratios = [
            ws.effective_capacity_ratio
            for ws in self._workshops
            if ws.owner_account == owner_account and ws.output_good_id == good_id
        ]
        if not ratios:
            return Fraction(1)
        return max(ratios)

    def set_owner_good_capacity_ratio(
        self,
        *,
        owner_account: AccountId,
        good_id: str,
        capacity_ratio: Fraction,
        day: int | None = None,
    ) -> tuple[WorkshopState, ...]:
        """統一調整本城「指定業主 × 指定貨物」全體工坊之產能檔位（他方業主同貨工坊完全不受影響）。"""
        if capacity_ratio < 0 or capacity_ratio > 1:
            raise ValueError(
                f"capacity_ratio must be in [0, 1], got {capacity_ratio}"
            )
        resolved_day = self._current_round if day is None else day
        updated_list: list[WorkshopState] = []
        changed: list[WorkshopState] = []
        found = False
        for ws in self._workshops:
            if ws.owner_account == owner_account and ws.output_good_id == good_id:
                found = True
                next_ws = ws.with_capacity_ratio(capacity_ratio, day=resolved_day)
                updated_list.append(next_ws)
                changed.append(next_ws)
            else:
                updated_list.append(ws)
        if not found:
            raise KeyError(
                f"No workshop for owner {owner_account!r} good {good_id!r} in {self._city_id!r}"
            )
        self._workshops = tuple(sorted(updated_list, key=lambda w: w.workshop_id))
        self._invalidate_workshop_caches()
        return tuple(changed)

    def set_workshop_capacity_ratio(
        self,
        *,
        workshop_id: str,
        capacity_ratio: Fraction,
        day: int | None = None,
    ) -> WorkshopState:
        """單獨調整指定工坊之產能檔位（不影響同城其他工坊與已封存工坊）。"""
        if capacity_ratio < 0 or capacity_ratio > 1:
            raise ValueError(
                f"capacity_ratio must be in [0, 1], got {capacity_ratio}"
            )
        resolved_day = self._current_round if day is None else day
        updated_list: list[WorkshopState] = []
        target_ws: WorkshopState | None = None
        for ws in self._workshops:
            if ws.workshop_id == workshop_id:
                target_ws = ws.with_capacity_ratio(capacity_ratio, day=resolved_day)
                updated_list.append(target_ws)
            else:
                updated_list.append(ws)
        if target_ws is None:
            raise KeyError(f"Workshop not found in {self._city_id!r}: {workshop_id!r}")
        self._workshops = tuple(sorted(updated_list, key=lambda w: w.workshop_id))
        self._invalidate_workshop_caches()
        return target_ws

    def _equilibrium_stock_raw_for_price_ratio(
        self, good_id: str, max_base_ratio: Fraction
    ) -> int | None:
        """依五段折線反推價格恰好等於 base_price * max_base_ratio 時之均衡庫存 raw（向上取整）。"""
        pm = self._market.price_model
        if not isinstance(pm, FiveBandPriceModel):
            return None
        ref_rate = self._market.pricing_reference_rate.consumption_of(good_id)
        if ref_rate <= 0:
            # 零消耗特產在地板價以下皆屬過剩，均衡庫存視為 0
            return 0
        profile = pm.profile_of(good_id)
        target_px = profile.base_price * max_base_ratio
        knots = pm.clamped_days_knots(
            good_id, is_specialty=self._market.is_specialty(good_id)
        )
        if not knots:
            return None
        if knots[-1][1] > target_px:
            return None
        if knots[0][1] <= target_px:
            d_eq = knots[0][0]
        else:
            d_eq = knots[-1][0]
            for idx in range(len(knots) - 1):
                xa, ya = knots[idx]
                xb, yb = knots[idx + 1]
                if ya >= target_px >= yb:
                    if ya == target_px or ya == yb:
                        d_eq = xa
                    else:
                        d_eq = xa + (xb - xa) * (ya - target_px) / (ya - yb)
                    break
        qty_scale = self._market.city_warehouse.qty_scale
        return Quantity.from_fraction_ceil(d_eq * ref_rate, qty_scale).raw

    def _execute_shipyard_direct_buy_any_account(
        self,
        *,
        round_index: int,
        buyer_account: AccountId,
        good_id: str,
        quantity: Quantity,
        memo: str,
    ) -> int:
        """執行造船急單市場直購（支援 CITY_TREASURY 與 CITY_LORD，零漏出）。回傳實際貨款 raw。"""
        if buyer_account.account_type in (
            AccountType.DOCKYARD,
            AccountType.CITY,
            AccountType.CITY_TREASURY,
            AccountType.PLAYER,
        ):
            receipt = self._market.execute_shipyard_direct_buy(
                round_index=round_index,
                buyer_account=buyer_account,
                good_id=good_id,
                quantity=quantity,
                memo=memo,
            )
            return receipt.quote.trade_amount.raw
        # CITY_LORD 專用同曲線原子直購（免貿易稅、PASSIVE）
        stock_before = self._market.city_warehouse.quantity_of(good_id)
        stock_after = stock_before - quantity
        ref_rate = self._market.pricing_reference_rate.consumption_of(good_id)
        raw_area = self._market.price_model.trade_value(
            good_id,
            stock_before,
            stock_after,
            ref_rate,
            is_specialty=self._market.is_specialty(good_id),
        )
        trade_amount = Money.from_fraction(
            raw_area,
            self._ledger.money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        city_acct = self._market._city_account  # noqa: SLF001
        if trade_amount.raw > 0 and buyer_account != city_acct:
            self._ledger.transfer(
                round_index,
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=buyer_account,
                    to_account=city_acct,
                    amount=trade_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=memo,
                ),
            )
        _, city_acct_cogs_raw = self._market.city_warehouse.withdraw_with_accounting(
            good_id, quantity
        )
        self._ledger.assert_conservation()
        acct_engine = self._market.accounting_engine
        if acct_engine is not None:
            acct_engine.record_shipyard_direct_material_buy(
                city_account=city_acct,
                buyer_account=buyer_account,
                trade_amount_raw=trade_amount.raw,
                city_cogs_raw=city_acct_cogs_raw,
            )
        return trade_amount.raw

    def settle_excess_market_direct_buys(
        self,
        *,
        day_index: int,
        max_base_ratio: Fraction = Fraction(1, 1),
        safety_reserve_raw: int = 0,
    ) -> dict[str, int]:
        """每日掃描本地 CITY_LORD / CITY_TREASURY 之未滿城建／造船收購單。

        僅當本城該貨當前市價 <= base_price * max_base_ratio 時，計算高於均衡庫存的過剩量，
        並受限於剩餘收購量與買方可用餘額（含安全準備金），走五段曲線積分直接消化餘料。
        """
        if self._buy_order_book.is_empty():
            return {}
        pm = self._market.price_model
        if not isinstance(pm, FiveBandPriceModel):
            return {}
        qty_scale = self._market.city_warehouse.qty_scale
        money_scale = self._ledger.money_scale
        city_acct = self._market._city_account  # noqa: SLF001
        on_construction = self._make_construction_delivery_callback()
        on_shipbuilding = self._make_shipbuilding_delivery_callback()
        bought_by_good: dict[str, int] = {}

        for order in self._buy_order_book.list_active_orders():
            if order.owner_account.account_type not in (
                AccountType.CITY_LORD,
                AccountType.CITY_TREASURY,
            ):
                continue
            if order.purpose not in (
                BuyOrderPurpose.CONSTRUCTION,
                BuyOrderPurpose.SHIPBUILDING,
            ):
                continue
            if order.purpose is BuyOrderPurpose.CONSTRUCTION and on_construction is None:
                continue
            if order.purpose is BuyOrderPurpose.SHIPBUILDING and on_shipbuilding is None:
                continue

            gid = order.good_id
            base_px = pm.profile_of(gid).base_price
            target_px = base_px * max_base_ratio
            cur_px = self._market.current_price(gid)
            if cur_px > target_px:
                continue

            eq_stock_raw = self._equilibrium_stock_raw_for_price_ratio(
                gid, max_base_ratio
            )
            if eq_stock_raw is None:
                continue
            stock_before_raw = self._market.city_warehouse.quantity_of(gid).raw
            excess_raw = stock_before_raw - eq_stock_raw
            if excess_raw <= 0:
                continue

            max_buy_raw = min(excess_raw, order.remaining_qty.raw)
            if max_buy_raw <= 0:
                continue

            # 若買方非市場收款本人帳戶，則受餘額（扣除安全準備金）約束
            if order.owner_account != city_acct:
                avail_cash_raw = (
                    self._ledger.balance_of(order.owner_account).raw
                    - max(0, safety_reserve_raw)
                )
                if avail_cash_raw <= 0:
                    continue
                ref_rate = self._market.pricing_reference_rate.consumption_of(gid)
                is_spec = self._market.is_specialty(gid)
                stock_before_q = Quantity(raw=stock_before_raw, scale=qty_scale)

                def _cost_for_raw(cand_raw: int) -> int:
                    cand_after = Quantity(raw=stock_before_raw - cand_raw, scale=qty_scale)
                    raw_area = pm.trade_value(
                        gid, stock_before_q, cand_after, ref_rate, is_specialty=is_spec
                    )
                    return Money.from_fraction(
                        raw_area, money_scale, rounding=MoneyRounding.CITY_RECEIVES
                    ).raw

                if _cost_for_raw(max_buy_raw) > avail_cash_raw:
                    lo, hi, best_r = 1, max_buy_raw, 0
                    while lo <= hi:
                        mid = (lo + hi) // 2
                        if _cost_for_raw(mid) <= avail_cash_raw:
                            best_r = mid
                            lo = mid + 1
                        else:
                            hi = mid - 1
                    max_buy_raw = best_r
                if max_buy_raw <= 0:
                    continue

            buy_qty = Quantity(raw=max_buy_raw, scale=qty_scale)
            memo = f"excess_direct:{order.order_id}:{gid}"
            if order.purpose is BuyOrderPurpose.CONSTRUCTION:
                receipt = self._market.execute_construction_direct_buy(
                    round_index=day_index,
                    buyer_account=order.owner_account,
                    good_id=gid,
                    quantity=buy_qty,
                    is_housing_construction=(order.construction_kind == "housing"),
                    memo=memo,
                )
                self._buy_order_book.reduce_order(order.order_id, buy_qty)
                assert on_construction is not None
                on_construction(order.target_id, gid, buy_qty)
            else:
                paid_raw = self._execute_shipyard_direct_buy_any_account(
                    round_index=day_index,
                    buyer_account=order.owner_account,
                    good_id=gid,
                    quantity=buy_qty,
                    memo=memo,
                )
                self._buy_order_book.reduce_order(order.order_id, buy_qty)
                assert on_shipbuilding is not None
                on_shipbuilding(order.target_id, gid, buy_qty, paid_raw)
            bought_by_good[gid] = bought_by_good.get(gid, 0) + max_buy_raw

        return bought_by_good

    def update_housing_location_scores(
        self, score_updates: Mapping[str, int]
    ) -> tuple[HousingBuildingSpec, ...]:
        """批量調整現有住宅地段分並維持確定性排序（預留未來擴建城牆／城市升格）。"""
        existing_ids = {b.building_id for b in self._housing_buildings}
        for bid in score_updates:
            if bid not in existing_ids:
                raise KeyError(
                    f"Housing building {bid!r} not found in {self._city_id!r}"
                )
        updated = [
            (
                b.with_location_score(score_updates[b.building_id])
                if b.building_id in score_updates
                else b
            )
            for b in self._housing_buildings
        ]
        self._housing_buildings = tuple(
            sorted(updated, key=lambda b: (-b.location_score, b.building_id))
        )
        return self._housing_buildings

    def _get_resident_class_demands(self) -> dict[ResidentClass, dict[str, Quantity]]:
        cached = self._cached_resident_class_demands
        if cached is not None and self._cached_resident_demands_pops == self._populations:
            return cached
        demands = compute_resident_class_demands(
            populations=self._populations,
            per_capita_consumption=self._config.per_capita_consumption,
            qty_scale=self._config.qty_scale,
        )
        self._cached_resident_class_demands = demands
        self._cached_resident_demands_pops = dict(self._populations)
        return demands

    def _compute_current_consumption_and_pricing_ref(
        self,
    ) -> tuple[DailyConsumptionSnapshot, DailyConsumptionSnapshot]:
        class_demands = self._get_resident_class_demands()
        resident_totals = aggregate_resident_entitled_demands(
            class_demands, qty_scale=self._config.qty_scale
        )
        daily_cons = compute_city_daily_consumption(
            resident_entitled_demands=resident_totals,
            workshops=self._workshops,
            inactive_city_workshop_weight=self._config.inactive_city_workshop_weight,
        )
        pricing_ref = compute_city_pricing_reference_rate(
            daily_consumption=daily_cons,
            workshops=self._workshops,
            local_production_reference_weight=self._config.local_production_reference_weight,
            extra_reference_rates=self._config.min_reference_rates_by_good or None,
            inactive_city_workshop_production_weight=(
                self._config.inactive_city_workshop_production_weight
            ),
            active_city_workshop_min_reference_ratio=(
                self._config.active_city_workshop_min_reference_ratio
            ),
        )
        return daily_cons, pricing_ref

    def _compute_current_daily_consumption(self) -> DailyConsumptionSnapshot:
        class_demands = self._get_resident_class_demands()
        resident_totals = aggregate_resident_entitled_demands(
            class_demands, qty_scale=self._config.qty_scale
        )
        return compute_city_daily_consumption(
            resident_entitled_demands=resident_totals,
            workshops=self._workshops,
            inactive_city_workshop_weight=self._config.inactive_city_workshop_weight,
        )

    def _compute_current_pricing_reference_rate(
        self, daily_consumption: DailyConsumptionSnapshot
    ) -> DailyConsumptionSnapshot:
        return compute_city_pricing_reference_rate(
            daily_consumption=daily_consumption,
            workshops=self._workshops,
            local_production_reference_weight=self._config.local_production_reference_weight,
            extra_reference_rates=self._config.min_reference_rates_by_good or None,
            inactive_city_workshop_production_weight=(
                self._config.inactive_city_workshop_production_weight
            ),
            active_city_workshop_min_reference_ratio=(
                self._config.active_city_workshop_min_reference_ratio
            ),
        )

    def _all_warehouses_map(self) -> dict[WarehouseId, Warehouse]:
        return {
            wid: self._warehouse_registry.get_warehouse(wid)
            for wid in self._warehouse_registry.list_warehouse_ids()
        }

    def set_phase_timings(self, timings: dict[str, float] | None) -> None:
        """掛載或停用效能分階段計時器（僅觀測耗時，不影響任何遊戲規則與計算結果）。"""
        self._phase_timings = timings

    def advance_day_steps_1_to_8(self) -> PreStep9CitySnapshot:
        """執行本輪結算步驟 1～8（鎖價 → 貨物/工坊/工地補料/薪租 → 滿意度 → 人口流動 → 完工落成），回傳步驟 9 前快照。"""
        timings = self._phase_timings
        t_stage = time.perf_counter() if timings is not None else 0.0

        self._current_round += 1
        round_idx = self._current_round

        # 1. 結算開始鎖定市價（§5.4）；結算期內價格不動（§5.5）
        locked_prices: dict[str, Fraction] = {
            gid: self._market.current_price(gid) for gid in self._tracked_goods
        }

        # 2. 每日貨物結算、工坊生產、步驟 4 工地自倉補料、工資租金與雙重守恆（金錢＋貨物）
        if self._config.land_rent_enabled or self._config.housing_zone_scores:
            housing_occ = _build_housing_occupancies_with_zones(
                populations=self._populations,
                housing_buildings=self._housing_buildings,
                zone_scores=self._config.housing_zone_scores,
                buildings_presorted=True,
            )
        else:
            housing_occ = _build_housing_occupancies(
                populations=self._populations,
                housing_buildings=self._housing_buildings,
                buildings_presorted=True,
            )
        if timings is not None:
            now_t = time.perf_counter()
            timings["day_city_lock_and_housing"] = timings.get(
                "day_city_lock_and_housing", 0.0
            ) + (now_t - t_stage)
            t_stage = now_t

        pull_cb: (
            Callable[
                [dict[WarehouseId, Warehouse]],
                Mapping[WarehouseId, Mapping[str, Quantity]],
            ]
            | None
        ) = None
        if self._construction_manager is not None:
            cm = self._construction_manager

            def _step4_pull(
                whs: dict[WarehouseId, Warehouse],
            ) -> Mapping[WarehouseId, Mapping[str, Quantity]]:
                return cm.pull_warehouse_surplus_for_waiting_projects(
                    warehouses=whs,
                    daily_consumption=self._market.daily_consumption,
                    buy_order_book=self._buy_order_book,
                    round_index=round_idx,
                    ledger=self._ledger,
                    city_account=self._city_account,
                    locked_market_prices=locked_prices,
                )

            pull_cb = _step4_pull

        land_rent_charges: tuple[DailyLandRentChargeSpec, ...] = ()
        if self._config.land_rent_enabled:
            h_counts_by_owner: dict[AccountId, dict[str, tuple[int, int]]] = {}
            for b in self._housing_buildings:
                if b.owner_account == self._municipal_treasury_account:
                    continue
                zr = _resolve_housing_zone_ring(b, self._config.housing_zone_scores)
                om = h_counts_by_owner.setdefault(b.owner_account, {})
                prev_cnt, prev_beds = om.get(zr, (0, 0))
                om[zr] = (prev_cnt + 1, prev_beds + b.beds)
            w_counts_by_owner: dict[AccountId, dict[int, int]] = {}
            for ws in self._workshops:
                if ws.owner_account == self._municipal_treasury_account:
                    continue
                wm = w_counts_by_owner.setdefault(ws.owner_account, {})
                wm[ws.tier] = wm.get(ws.tier, 0) + 1
            lr_specs: list[DailyLandRentChargeSpec] = []
            m_scale = self._config.money_scale
            std_beds = self._config.housing_standard_beds
            for lr_owner in sorted(
                set(h_counts_by_owner.keys()) | set(w_counts_by_owner.keys())
            ):
                h_map = h_counts_by_owner.get(lr_owner, {})
                w_map = w_counts_by_owner.get(lr_owner, {})
                h_lr_mult = self._effective_housing_land_rent_multiplier(lr_owner)
                w_lr_mult = self._effective_workshop_land_rent_multiplier(lr_owner)
                h_charge_list: list[tuple[str, Money, int, int]] = []
                for zr, (b_cnt, b_beds) in sorted(h_map.items()):
                    equiv_units = (
                        Fraction(b_beds, std_beds)
                        if std_beds is not None and std_beds > 0
                        else Fraction(b_cnt, 1)
                    )
                    unit_rent = (
                        self._config.housing_land_rent_by_zone.get(zr, Fraction(0))
                        * h_lr_mult
                    )
                    zone_charge = Money.from_fraction(
                        equiv_units * unit_rent,
                        m_scale,
                        rounding=MoneyRounding.CITY_RECEIVES,
                    )
                    h_charge_list.append((zr, zone_charge, b_cnt, b_beds))
                lr_specs.append(
                    DailyLandRentChargeSpec(
                        owner_account=lr_owner,
                        recipient_account=self._municipal_treasury_account,
                        housing_charges_by_zone=tuple(h_charge_list),
                        workshop_charges_by_tier=tuple(
                            (
                                t_lvl,
                                Money.from_fraction(
                                    self._config.workshop_land_rent_by_tier.get(
                                        t_lvl, Fraction(0)
                                    )
                                    * w_lr_mult,
                                    m_scale,
                                    rounding=MoneyRounding.CITY_RECEIVES,
                                ),
                                cnt,
                            )
                            for t_lvl, cnt in sorted(w_map.items())
                        ),
                    )
                )
            land_rent_charges = tuple(lr_specs)

        acct_before_settle = (
            timings.get("accounting_pnl_aggregation", 0.0)
            if timings is not None
            else 0.0
        )
        step2_class_demands = self._get_resident_class_demands()
        settlement_report = run_daily_settlement(
            round_index=round_idx,
            city_account=self._city_account,
            city_warehouse=self._city_warehouse,
            warehouses=self._all_warehouses_map(),
            ledger=self._ledger,
            locked_market_prices=locked_prices,
            locked_populations=dict(self._populations),
            per_capita_consumption=self._config.per_capita_consumption,
            workshops=tuple(ws.to_settlement_spec() for ws in self._workshops),
            housing_occupancies=housing_occ,
            wages_by_class=self._config.wages_by_class,
            rents_by_class=self._config.rents_by_class,
            construction_pull_callback=pull_cb,
            precomputed_class_demands=step2_class_demands,
            land_rent_charges=land_rent_charges,
        )
        self._last_resident_consumption_satisfied = {
            (rec.resident_class, rec.good_id): bool(rec.satisfied)
            for rec in settlement_report.resident_records
        }
        self._record_rolling_profit_history(locked_prices, settlement_report)
        if (
            self._polity_governance is not None
            and self._polity_governance.enabled
            and settlement_report.land_rent_records
        ):
            for lr_rec in settlement_report.land_rent_records:
                paid_raw = lr_rec.housing_land_rent_raw + lr_rec.workshop_land_rent_raw
                if paid_raw > 0:
                    if (
                        self._municipal_treasury_account.account_type is AccountType.CITY_TREASURY
                        and hasattr(self._polity_governance, "record_daily_land_rent")
                    ):
                        self._polity_governance.record_daily_land_rent(
                            self._city_id, paid_raw
                        )
                    self._polity_governance.record_contribution(
                        self._city_id, lr_rec.owner_account, paid_raw, "land_rent"
                    )
        if timings is not None:
            now_t = time.perf_counter()
            acct_delta_settle = max(
                0.0, timings.get("accounting_pnl_aggregation", 0.0) - acct_before_settle
            )
            timings["day_city_settlement"] = timings.get(
                "day_city_settlement", 0.0
            ) + max(0.0, (now_t - t_stage) - acct_delta_settle)
            t_stage = now_t

        # 3. 依本輪居民供應結果更新各階層共用滿意度
        updated_sats = update_class_satisfactions(
            populations=self._populations,
            current_satisfactions=self._satisfactions,
            consumption_records=settlement_report.resident_records,
            necessity_shortage_penalties=self._config.necessity_shortage_penalties,
            consumer_good_bonuses=self._config.consumer_good_bonuses,
            config=self._config.satisfaction_config,
        )

        # 4. 依更新後滿意度執行 5 步同日人口流動（不回頭重算本輪用貨、產出、工資或租金）
        pop_report = run_daily_population_flow(
            populations=self._populations,
            satisfactions=updated_sats,
            total_beds=self._total_beds,
            workshops=tuple(ws.to_labor_state() for ws in self._workshops),
            config=self._config.population_flow_config,
            remainders=self._remainders,
        )

        # 套用更新後的人口、滿意度、工坊在職名單與餘數桶
        self._populations = dict(pop_report.populations)
        self._satisfactions = dict(pop_report.satisfactions)
        self._remainders = pop_report.remainders
        new_workers_map = {w.workshop_id: w.active_workers for w in pop_report.workshops}
        updated_workshops: list[WorkshopState] = []
        workers_changed = False
        for ws in self._workshops:
            new_act = new_workers_map[ws.workshop_id]
            if new_act != ws.active_workers:
                updated_workshops.append(ws.with_active_workers(new_act))
                workers_changed = True
            else:
                updated_workshops.append(ws)
        if workers_changed:
            self._workshops = tuple(updated_workshops)
            self._invalidate_workshop_caches()
        if timings is not None:
            now_t = time.perf_counter()
            timings["day_city_pop_and_labor"] = timings.get(
                "day_city_pop_and_labor", 0.0
            ) + (now_t - t_stage)
            t_stage = now_t

        # 5. 步驟 8：在建工地工期倒數與完工落成啟用（住宅增加總床位；工坊以 active_workers=0 開啟）
        completed_projects: tuple[ConstructionProject, ...] = ()
        if self._construction_manager is not None:
            completed_projects = self._construction_manager.advance_building_day(
                round_index=round_idx
            )
            if completed_projects:
                houses: list[HousingBuildingSpec] | None = None
                workshops: list[WorkshopState] | None = None
                for proj in completed_projects:
                    if (
                        proj.kind is ConstructionKind.HOUSING
                        and proj.housing_spec is not None
                    ):
                        if houses is None:
                            houses = list(self._housing_buildings)
                        h_spec = proj.housing_spec
                        houses.append(
                            HousingBuildingSpec(
                                building_id=h_spec.building_id,
                                owner_account=proj.owner_account,
                                beds=h_spec.beds,
                                location_score=h_spec.location_score,
                                zone_ring=h_spec.zone_ring.value,
                                completed_day=round_idx,
                            )
                        )
                    elif (
                        proj.kind is ConstructionKind.WORKSHOP
                        and proj.workshop_spec is not None
                    ):
                        if workshops is None:
                            workshops = list(self._workshops)
                        w_spec = proj.workshop_spec
                        owner_ratio = self.owner_good_capacity_ratio(
                            proj.owner_account, w_spec.output_good_id
                        )
                        workshops.append(
                            WorkshopState(
                                workshop_id=w_spec.workshop_id,
                                owner_account=proj.owner_account,
                                warehouse_id=w_spec.warehouse_id,
                                worker_class=w_spec.worker_class,
                                active_workers=0,
                                max_workers=w_spec.max_workers,
                                is_mothballed=(owner_ratio == 0),
                                output_good_id=w_spec.output_good_id,
                                full_output_qty=w_spec.full_output_qty,
                                full_input_demands=w_spec.full_input_demands,
                                completed_day=round_idx,
                                capacity_ratio=owner_ratio,
                                recipe_id=w_spec.recipe_id,
                                tier=w_spec.tier,
                            )
                        )
                if houses is not None:
                    self._housing_buildings = tuple(
                        sorted(houses, key=lambda b: (-b.location_score, b.building_id))
                    )
                    self._total_beds = sum(b.beds for b in self._housing_buildings)
                if workshops is not None:
                    self._workshops = tuple(sorted(workshops, key=lambda w: w.workshop_id))
                    self._invalidate_workshop_caches()

        # 暫行刷新步驟 8 後之消耗與價格分母參考規模，確保步驟 9 週檢使用最新人員與市場價格
        if (
            not self._consumption_and_ref_dirty
            and self._cached_daily_consumption is not None
            and self._cached_pricing_reference_rate is not None
            and self._cached_consumption_workshops_ref is self._workshops
            and self._cached_consumption_populations == self._populations
        ):
            provisional_consumption = self._cached_daily_consumption
            provisional_ref = self._cached_pricing_reference_rate
        else:
            provisional_consumption, provisional_ref = (
                self._compute_current_consumption_and_pricing_ref()
            )
            self._cached_daily_consumption = provisional_consumption
            self._cached_pricing_reference_rate = provisional_ref
            self._cached_consumption_populations = dict(self._populations)
            self._cached_consumption_workshops_ref = self._workshops
            self._consumption_and_ref_dirty = False
        self._market.update_daily_consumption(
            provisional_consumption, pricing_reference_rate=provisional_ref
        )
        if timings is not None:
            now_t = time.perf_counter()
            timings["day_city_construction_finish"] = timings.get(
                "day_city_construction_finish", 0.0
            ) + (now_t - t_stage)

        return PreStep9CitySnapshot(
            round_index=round_idx,
            locked_prices=locked_prices,
            settlement=settlement_report,
            population_flow=pop_report,
            completed_project_ids=tuple(p.project_id for p in completed_projects),
        )

    def finalize_day_step_10(
        self, pre_step9: PreStep9CitySnapshot
    ) -> DailyStepReport:
        """執行步驟 10：於步驟 9（週檢封存／重啟／擴建）完成後重算隔日消耗／產能參考與開盤價並檢核守恆。"""
        timings = self._phase_timings
        t_stage = time.perf_counter() if timings is not None else 0.0

        round_idx = pre_step9.round_index
        if (
            not self._consumption_and_ref_dirty
            and self._cached_daily_consumption is not None
            and self._cached_pricing_reference_rate is not None
            and self._cached_consumption_workshops_ref is self._workshops
            and self._cached_consumption_populations == self._populations
        ):
            new_consumption = self._cached_daily_consumption
            new_pricing_ref = self._cached_pricing_reference_rate
        else:
            new_consumption, new_pricing_ref = (
                self._compute_current_consumption_and_pricing_ref()
            )
            self._cached_daily_consumption = new_consumption
            self._cached_pricing_reference_rate = new_pricing_ref
            self._cached_consumption_populations = dict(self._populations)
            self._cached_consumption_workshops_ref = self._workshops
            self._consumption_and_ref_dirty = False
        self._market.update_daily_consumption(
            new_consumption, pricing_reference_rate=new_pricing_ref
        )
        post_prices = {
            gid: self._market.current_price(gid) for gid in self._tracked_goods
        }
        post_bands = {
            gid: self._market.current_band(gid) for gid in self._tracked_goods
        }
        if timings is not None:
            now_t = time.perf_counter()
            timings["day_city_step10_pricing"] = timings.get(
                "day_city_step10_pricing", 0.0
            ) + (now_t - t_stage)
            t_stage = now_t

        self._ledger.assert_conservation(round_index=round_idx)
        self._ledger.assert_conservation()
        if timings is not None:
            now_t = time.perf_counter()
            timings["day_city_step10_ledger_verify"] = timings.get(
                "day_city_step10_ledger_verify", 0.0
            ) + (now_t - t_stage)

        return DailyStepReport(
            round_index=round_idx,
            locked_prices=pre_step9.locked_prices,
            settlement=pre_step9.settlement,
            population_flow=pre_step9.population_flow,
            new_daily_consumption=new_consumption,
            post_settlement_prices=post_prices,
            post_settlement_bands=post_bands,
            completed_project_ids=pre_step9.completed_project_ids,
        )

    def advance_day(self) -> DailyStepReport:
        """執行本輪完整結算期（步驟 1～8 → 步驟 10；單城測試預設不介入步驟 9 跨城 D1 決策）。"""
        pre = self.advance_day_steps_1_to_8()
        return self.finalize_day_step_10(pre)

    # ---------------------------------------------------------------- G27BA: 30 日滾動營業利益與原址無損過戶

    def compute_housing_daily_noi_by_building(self) -> dict[str, int]:
        """依當下人口與住宅排序（地段高→低、同分按 ID）精算每棟民宅單日租金減地租 NOI（raw 整數）。"""
        if not self._housing_buildings:
            return {}
        m_scale = self._config.money_scale
        rents_by_class = self._config.rents_by_class
        zone_scores = self._config.housing_zone_scores
        std_beds = self._config.housing_standard_beds
        zero_frac = Fraction(0)

        # 1. 依地段優先住滿制分配每棟入住人口
        per_b_rent_frac: dict[str, Fraction] = {}
        by_owner: dict[AccountId, list[HousingBuildingSpec]] = {}
        remaining_pop: dict[ResidentClass, int] = {
            cls: self._populations.get(cls, 0) for cls in RESIDENT_SUPPLY_PRIORITY
        }
        p_idx = 0
        n_cls = len(RESIDENT_SUPPLY_PRIORITY)
        for b in self._housing_buildings:
            by_owner.setdefault(b.owner_account, []).append(b)
            avail = b.beds
            b_frac = zero_frac
            while avail > 0 and p_idx < n_cls:
                cls = RESIDENT_SUPPLY_PRIORITY[p_idx]
                rem = remaining_pop[cls]
                if rem <= 0:
                    p_idx += 1
                    continue
                seated = rem if rem < avail else avail
                if seated > 0:
                    b_frac += Fraction(seated, 1) * rents_by_class[cls]
                    remaining_pop[cls] = rem - seated
                    avail -= seated
            per_b_rent_frac[b.building_id] = b_frac

        # 2. 按業主以最大餘數法將總租金（CITY_RECEIVES 向上取整）分攤回各棟
        rent_by_b: dict[str, int] = {}
        for owner, b_list in by_owner.items():
            total_frac = zero_frac
            alloc_rows: list[tuple[str, int, int, Fraction]] = []
            floor_sum = 0
            for b in b_list:
                bf = per_b_rent_frac[b.building_id]
                total_frac += bf
                scaled = bf * m_scale
                f_val = scaled.numerator // scaled.denominator
                alloc_rows.append((b.building_id, b.location_score, f_val, scaled - f_val))
                floor_sum += f_val
            owner_rent_raw = Money.from_fraction(
                total_frac, m_scale, rounding=MoneyRounding.CITY_RECEIVES
            ).raw
            extra = owner_rent_raw - floor_sum
            bonus_ids: set[str] = set()
            if extra > 0 and alloc_rows:
                ordered = sorted(
                    alloc_rows,
                    key=lambda r: (-r[3], -r[1], r[0]),
                )
                for row in ordered[:extra]:
                    bonus_ids.add(row[0])
            for bid, _loc, f_val, _rem in alloc_rows:
                rent_by_b[bid] = f_val + (1 if bid in bonus_ids else 0)

        # 3. 方案 A 定額地租分攤（啟用且非市政公庫自有）
        lr_by_b: dict[str, int] = {b.building_id: 0 for b in self._housing_buildings}
        if self._config.land_rent_enabled:
            by_owner_zone: dict[tuple[AccountId, str], list[HousingBuildingSpec]] = {}
            for b in self._housing_buildings:
                if b.owner_account == self._municipal_treasury_account:
                    continue
                zr = _resolve_housing_zone_ring(b, zone_scores)
                by_owner_zone.setdefault((b.owner_account, zr), []).append(b)
            for (lr_owner, zr), b_list in by_owner_zone.items():
                lr_mult = self._effective_housing_land_rent_multiplier(lr_owner)
                unit_rent = (
                    self._config.housing_land_rent_by_zone.get(zr, zero_frac) * lr_mult
                )
                total_lr_frac = zero_frac
                alloc_lr: list[tuple[str, int, int, Fraction]] = []
                floor_lr_sum = 0
                for b in b_list:
                    equiv_units = (
                        Fraction(b.beds, std_beds)
                        if std_beds is not None and std_beds > 0
                        else Fraction(1, 1)
                    )
                    bf_lr = equiv_units * unit_rent
                    total_lr_frac += bf_lr
                    scaled_lr = bf_lr * m_scale
                    f_lr = scaled_lr.numerator // scaled_lr.denominator
                    alloc_lr.append((b.building_id, b.location_score, f_lr, scaled_lr - f_lr))
                    floor_lr_sum += f_lr
                zone_charge_raw = Money.from_fraction(
                    total_lr_frac, m_scale, rounding=MoneyRounding.CITY_RECEIVES
                ).raw
                extra_lr = zone_charge_raw - floor_lr_sum
                bonus_lr_ids: set[str] = set()
                if extra_lr > 0 and alloc_lr:
                    ordered_lr = sorted(
                        alloc_lr,
                        key=lambda r: (-r[3], -r[1], r[0]),
                    )
                    for row in ordered_lr[:extra_lr]:
                        bonus_lr_ids.add(row[0])
                for bid, _loc, f_lr, _rem in alloc_lr:
                    lr_by_b[bid] = f_lr + (1 if bid in bonus_lr_ids else 0)

        return {
            b.building_id: rent_by_b.get(b.building_id, 0) - lr_by_b.get(b.building_id, 0)
            for b in self._housing_buildings
        }

    def _record_rolling_profit_history(
        self,
        locked_prices: Mapping[str, Fraction],
        settlement_report: SettlementReport,
    ) -> None:
        m_scale = self._config.money_scale
        q_scale = self._config.qty_scale
        ws_hist = self._workshop_daily_ebitda_history
        for rec in settlement_report.workshop_records:
            act_raw = rec.output_quantity.raw
            if act_raw > 0:
                px_out = locked_prices[rec.output_good_id]
                out_val_raw = (act_raw * px_out.numerator * m_scale) // (
                    px_out.denominator * q_scale
                )
            else:
                out_val_raw = 0
            in_val_raw = 0
            for inp_gid, inp_qty in rec.inputs_consumed:
                iq_raw = inp_qty.raw
                if iq_raw <= 0:
                    continue
                px_in = locked_prices[inp_gid]
                den_in = px_in.denominator * q_scale
                in_val_raw += (iq_raw * px_in.numerator * m_scale + den_in - 1) // den_in
            daily_ebitda_raw = (
                out_val_raw
                - in_val_raw
                - rec.wages_paid.raw
                - rec.workshop_land_rent_raw
            )
            dq = ws_hist.get(rec.workshop_id)
            if dq is None:
                dq = deque(maxlen=ROLLING_PROFIT_WINDOW_DAYS)
                ws_hist[rec.workshop_id] = dq
            dq.append(daily_ebitda_raw)

        noi_map = self.compute_housing_daily_noi_by_building()
        h_hist = self._housing_daily_noi_history
        for bid, daily_noi_raw in noi_map.items():
            hdq = h_hist.get(bid)
            if hdq is None:
                hdq = deque(maxlen=ROLLING_PROFIT_WINDOW_DAYS)
                h_hist[bid] = hdq
            hdq.append(daily_noi_raw)

    def get_workshop_rolling_ebitda(self, workshop_id: str) -> tuple[int, int]:
        """查詢指定工坊近 30 日滾動 EBITDA 紀錄：回傳 (recorded_days, sum_profit_raw)。"""
        dq = self._workshop_daily_ebitda_history.get(workshop_id)
        if not dq:
            return (0, 0)
        return (len(dq), sum(dq))

    def get_housing_rolling_noi(self, building_id: str) -> tuple[int, int]:
        """查詢指定民宅近 30 日滾動 NOI 紀錄：回傳 (recorded_days, sum_profit_raw)。"""
        dq = self._housing_daily_noi_history.get(building_id)
        if not dq:
            return (0, 0)
        return (len(dq), sum(dq))

    def export_rolling_profit_state(self) -> dict[str, dict[str, list[int]]]:
        """匯出 30 日滾動 EBITDA/NOI 緩衝（純整數，供存讀檔對拍）。"""
        return {
            "workshop_daily_ebitda_history": {
                k: list(v) for k, v in self._workshop_daily_ebitda_history.items()
            },
            "housing_daily_noi_history": {
                k: list(v) for k, v in self._housing_daily_noi_history.items()
            },
        }

    def restore_rolling_profit_state(self, state: Mapping[str, object]) -> None:
        """還原 30 日滾動 EBITDA/NOI 緩衝（缺省為空字典，向下相容舊存檔）。"""
        ws_in = state.get("workshop_daily_ebitda_history", {})
        h_in = state.get("housing_daily_noi_history", {})
        self._workshop_daily_ebitda_history = {
            str(k): deque((int(x) for x in vals), maxlen=ROLLING_PROFIT_WINDOW_DAYS)
            for k, vals in ws_in.items()  # type: ignore[union-attr]
        }
        self._housing_daily_noi_history = {
            str(k): deque((int(x) for x in vals), maxlen=ROLLING_PROFIT_WINDOW_DAYS)
            for k, vals in h_in.items()  # type: ignore[union-attr]
        }

    def _validate_owner_warehouse(
        self, owner_account: AccountId, warehouse_id: WarehouseId
    ) -> None:
        all_whs = self._all_warehouses_map()
        if warehouse_id not in all_whs:
            raise ValueError(f"Warehouse does not exist in city {self._city_id}: {warehouse_id}")
        if warehouse_id.city_id != self._city_id:
            raise ValueError(
                f"Warehouse city {warehouse_id.city_id!r} != {self._city_id!r}"
            )
        if owner_account.account_type in (AccountType.PLAYER, AccountType.TRADER):
            if (
                warehouse_id.owner_type.value != owner_account.account_type.value
                or warehouse_id.owner_id != owner_account.entity_id
            ):
                raise ValueError(
                    f"Warehouse {warehouse_id} does not belong to {owner_account}"
                )
        elif owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD):
            if (
                warehouse_id.owner_type.value != AccountType.CITY.value
                or warehouse_id.owner_id != self._city_id
            ):
                raise ValueError(
                    f"City-owned workshop must bind to city warehouse, got {warehouse_id}"
                )
        else:
            raise ValueError(f"Unsupported workshop owner type: {owner_account}")

    def transfer_workshop_ownership(
        self,
        workshop_id: str,
        new_owner_account: AccountId,
        new_warehouse_id: WarehouseId,
        acquired_day: int,
    ) -> WorkshopState:
        """原址無損過戶工坊：不拆樓、不裁員、保留歷史 EBITDA 紀錄並無縫切換私倉。"""
        if isinstance(acquired_day, bool) or not isinstance(acquired_day, int) or acquired_day < 0:
            raise ValueError(f"acquired_day must be non-negative int, got {acquired_day!r}")
        self._validate_owner_warehouse(new_owner_account, new_warehouse_id)
        found_idx: int | None = None
        for i, ws in enumerate(self._workshops):
            if ws.workshop_id == workshop_id:
                found_idx = i
                break
        if found_idx is None:
            raise KeyError(f"Unknown workshop_id in city {self._city_id}: {workshop_id!r}")
        old_ws = self._workshops[found_idx]
        new_ws = replace(
            old_ws,
            owner_account=new_owner_account,
            warehouse_id=new_warehouse_id,
            last_acquired_day=acquired_day,
        )
        ws_list = list(self._workshops)
        ws_list[found_idx] = new_ws
        self._workshops = tuple(ws_list)
        self._invalidate_workshop_caches()
        return new_ws

    def transfer_housing_ownership(
        self,
        building_id: str,
        new_owner_account: AccountId,
        acquired_day: int,
    ) -> HousingBuildingSpec:
        """原址無損過戶民宅：保留床位、地段與歷史 NOI 紀錄。"""
        if isinstance(acquired_day, bool) or not isinstance(acquired_day, int) or acquired_day < 0:
            raise ValueError(f"acquired_day must be non-negative int, got {acquired_day!r}")
        if new_owner_account.account_type not in (
            AccountType.CITY,
            AccountType.CITY_LORD,
            AccountType.PLAYER,
            AccountType.TRADER,
        ):
            raise ValueError(f"Unsupported housing owner type: {new_owner_account}")
        found_idx: int | None = None
        for i, hb in enumerate(self._housing_buildings):
            if hb.building_id == building_id:
                found_idx = i
                break
        if found_idx is None:
            raise KeyError(f"Unknown building_id in city {self._city_id}: {building_id!r}")
        old_hb = self._housing_buildings[found_idx]
        new_hb = replace(
            old_hb,
            owner_account=new_owner_account,
            last_acquired_day=acquired_day,
        )
        hb_list = list(self._housing_buildings)
        hb_list[found_idx] = new_hb
        self._housing_buildings = tuple(hb_list)
        return new_hb
