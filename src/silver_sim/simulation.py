"""單一城市完整每日迴圈整合器（交易期 → 結算期 → 滿意度與人口流動 → 結算末重算價格）。

規格依據：
- docs/design/economy_v7.md §3, §4, §5, §6, §9
- 單城範圍：僅涵蓋單一城市及其市場，不包含多城、跨城運輸與散商 AI 決策。
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction

from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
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
    PriceBand,
    PriceModel,
    WorkshopDemandSpec,
    WorkshopProductionCapacitySpec,
    compute_city_daily_consumption,
    compute_city_pricing_reference_rate,
)
from silver_sim.settlement import (
    RESIDENT_SUPPLY_PRIORITY,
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


@dataclass(frozen=True)
class WorkshopState:
    """單一工坊之完整狀態（統合消耗量、生產與勞力資訊）。"""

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

    @property
    def is_city_owned(self) -> bool:
        return self.owner_account.account_type is AccountType.CITY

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
        )

    def to_labor_state(self) -> WorkshopLaborState:
        return WorkshopLaborState(
            workshop_id=self.workshop_id,
            worker_class=self.worker_class,
            active_workers=self.active_workers,
            max_workers=self.max_workers,
            is_mothballed=self.is_mothballed,
        )

    def with_active_workers(self, new_workers: int) -> WorkshopState:
        return WorkshopState(
            workshop_id=self.workshop_id,
            owner_account=self.owner_account,
            warehouse_id=self.warehouse_id,
            worker_class=self.worker_class,
            active_workers=new_workers,
            max_workers=self.max_workers,
            is_mothballed=self.is_mothballed,
            output_good_id=self.output_good_id,
            full_output_qty=self.full_output_qty,
            full_input_demands=self.full_input_demands,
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
    city_trade_tax_share: Fraction = Fraction(0)

    def __post_init__(self) -> None:
        if self.local_production_reference_weight < 0:
            raise ValueError(
                f"local_production_reference_weight must be >= 0, "
                f"got {self.local_production_reference_weight}"
            )
        if self.city_trade_tax_share < 0 or self.city_trade_tax_share > 1:
            raise ValueError(
                f"city_trade_tax_share must be in [0, 1], "
                f"got {self.city_trade_tax_share}"
            )


@dataclass(frozen=True)
class HousingBuildingSpec:
    """單棟住宅建築規格（用於地段優先住滿制租金結算，economy_v7.md §4.2）。"""

    building_id: str
    owner_account: AccountId
    beds: int
    location_score: int

    def __post_init__(self) -> None:
        if not self.building_id:
            raise ValueError("building_id must be non-empty")
        if self.owner_account.account_type not in (AccountType.CITY, AccountType.PLAYER):
            raise ValueError("Housing owner must be CITY or PLAYER")
        if self.beds < 0:
            raise ValueError(f"beds must be >= 0, got {self.beds}")


@dataclass(frozen=True)
class DailyStepReport:
    """單日結算完整回報。"""

    round_index: int
    locked_prices: dict[str, Fraction]
    settlement: SettlementReport
    population_flow: PopulationFlowReport
    new_daily_consumption: DailyConsumptionSnapshot
    post_settlement_prices: dict[str, Fraction]
    post_settlement_bands: dict[str, PriceBand]


def _build_housing_occupancies(
    *,
    populations: dict[ResidentClass, int],
    housing_buildings: tuple[HousingBuildingSpec, ...],
) -> tuple[HousingOccupancySpec, ...]:
    """依地段優先住滿制（地段分數由高至低、同分按建築 ID）由富→精→中→貧依序住滿並彙總各業主入住人數。"""
    if not housing_buildings:
        return ()

    ordered_buildings = sorted(
        housing_buildings,
        key=lambda b: (-b.location_score, b.building_id),
    )
    free_beds: dict[str, int] = {b.building_id: b.beds for b in ordered_buildings}
    owner_class_counts: dict[AccountId, dict[ResidentClass, int]] = {}
    for b in ordered_buildings:
        owner_class_counts.setdefault(b.owner_account, {})

    for cls in RESIDENT_SUPPLY_PRIORITY:
        remaining = populations.get(cls, 0)
        if remaining <= 0:
            continue
        for b in ordered_buildings:
            if remaining <= 0:
                break
            avail = free_beds[b.building_id]
            if avail <= 0:
                continue
            seated = min(remaining, avail)
            free_beds[b.building_id] = avail - seated
            remaining -= seated
            cls_map = owner_class_counts[b.owner_account]
            cls_map[cls] = cls_map.get(cls, 0) + seated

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


class SingleCitySimulation:
    """單一城市完整日迴圈控制器（交易期 → 結算期 → 滿意度／人口 → 重算價格）。"""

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
    ) -> None:
        self._city_id = city_id
        self._config = config
        self._price_model = price_model
        self._tracked_goods = tuple(sorted(tracked_goods))
        self._ledger = ledger
        self._warehouse_registry = warehouse_registry
        self._city_account = city_account
        self._gov_account = gov_account
        self._city_warehouse = city_warehouse
        self._housing_buildings = tuple(
            sorted(housing_buildings, key=lambda b: (-b.location_score, b.building_id))
        )
        self._total_beds = sum(b.beds for b in self._housing_buildings)
        self._workshops: tuple[WorkshopState, ...] = tuple(
            sorted(workshops, key=lambda w: w.workshop_id)
        )
        self._populations: dict[ResidentClass, int] = {
            cls: initial_populations.get(cls, 0) for cls in RESIDENT_SUPPLY_PRIORITY
        }
        # §6 冷啟動與空階層：無人口階層滿意度以遷入門檻起步
        self._satisfactions: dict[ResidentClass, Fraction] = {}
        for cls in RESIDENT_SUPPLY_PRIORITY:
            if self._populations[cls] == 0:
                self._satisfactions[cls] = config.satisfaction_config.migration_threshold
            elif initial_satisfactions is not None and cls in initial_satisfactions:
                self._satisfactions[cls] = initial_satisfactions[cls]
            else:
                self._satisfactions[cls] = config.satisfaction_config.migration_threshold

        self._remainders = PopulationRemainderBuckets.zero()
        self._current_round = 0

        initial_consumption = self._compute_current_daily_consumption()
        initial_pricing_ref = self._compute_current_pricing_reference_rate(
            initial_consumption
        )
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
        )

    @property
    def city_id(self) -> str:
        return self._city_id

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
    def populations(self) -> dict[ResidentClass, int]:
        return dict(self._populations)

    @property
    def satisfactions(self) -> dict[ResidentClass, Fraction]:
        return dict(self._satisfactions)

    @property
    def workshops(self) -> tuple[WorkshopState, ...]:
        return self._workshops

    @property
    def remainders(self) -> PopulationRemainderBuckets:
        return self._remainders

    def _compute_current_daily_consumption(self) -> DailyConsumptionSnapshot:
        class_demands = compute_resident_class_demands(
            populations=self._populations,
            per_capita_consumption=self._config.per_capita_consumption,
            qty_scale=self._config.qty_scale,
        )
        resident_totals = aggregate_resident_entitled_demands(
            class_demands, qty_scale=self._config.qty_scale
        )
        return compute_city_daily_consumption(
            resident_entitled_demands=resident_totals,
            workshops=tuple(ws.to_demand_spec() for ws in self._workshops),
            inactive_city_workshop_weight=self._config.inactive_city_workshop_weight,
        )

    def _compute_current_pricing_reference_rate(
        self, daily_consumption: DailyConsumptionSnapshot
    ) -> DailyConsumptionSnapshot:
        return compute_city_pricing_reference_rate(
            daily_consumption=daily_consumption,
            workshops=tuple(ws.to_production_capacity_spec() for ws in self._workshops),
            local_production_reference_weight=self._config.local_production_reference_weight,
        )

    def _all_warehouses_map(self) -> dict[WarehouseId, Warehouse]:
        return {
            wid: self._warehouse_registry.get_warehouse(wid)
            for wid in self._warehouse_registry.list_warehouse_ids()
        }

    def advance_day(self) -> DailyStepReport:
        """執行本輪結算期（鎖價 → 居民／工坊／工資租金與雙重守恆 → 滿意度 → 人口流動 → 重算明日價格）。"""
        self._current_round += 1
        round_idx = self._current_round

        # 1. 結算開始鎖定市價（§5.4）；結算期內價格不動（§5.5）
        locked_prices: dict[str, Fraction] = {
            gid: self._market.current_price(gid) for gid in self._tracked_goods
        }

        # 2. 每日貨物結算、工坊生產、工資租金與雙重守恆（金錢＋貨物）
        housing_occ = _build_housing_occupancies(
            populations=self._populations,
            housing_buildings=self._housing_buildings,
        )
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
        )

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
        self._workshops = tuple(
            ws.with_active_workers(new_workers_map[ws.workshop_id])
            for ws in self._workshops
        )

        # 5. 結算結束：以人口流動更新後的最新庫存、最新消耗量與最新價格分母參考規模重算一次價格（§5.5）
        new_consumption = self._compute_current_daily_consumption()
        new_pricing_ref = self._compute_current_pricing_reference_rate(
            new_consumption
        )
        self._market.update_daily_consumption(
            new_consumption, pricing_reference_rate=new_pricing_ref
        )
        post_prices = {
            gid: self._market.current_price(gid) for gid in self._tracked_goods
        }
        post_bands = {
            gid: self._market.current_band(gid) for gid in self._tracked_goods
        }

        # 6. 最終金錢守恆斷言
        self._ledger.verify_conservation(round_index=round_idx)
        self._ledger.verify_conservation()

        return DailyStepReport(
            round_index=round_idx,
            locked_prices=locked_prices,
            settlement=settlement_report,
            population_flow=pop_report,
            new_daily_consumption=new_consumption,
            post_settlement_prices=post_prices,
            post_settlement_bands=post_bands,
        )
