"""三圈住宅土地配額與兩階段建築施工系統（住宅＋郊區工坊）。

規格依據：
- docs/design/economy_v9.md §2（城內三圈住宅地段 100→60→40、城外郊區生產區、城市與玩家共用配額）
- docs/design/economy_v9.md §3.2（步驟 4 工地自倉補料＋安全底倉、步驟 8 工期倒數與落成、construction_consumed）
- docs/design/economy_v9.md §4.1, §4.2（CONSTRUCTION_COST、城市錢包擴建閘門預留開關、玩家餘額檢查）
- docs/design/economy_v9.md §5.2（建造需求與 daily_consumption 嚴格隔離）
- docs/design/economy_v9.md §8.2（兩階段建造、不設單城工地數上限、開工不可取消、玩家空殼藍圖不計入 AI）
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, replace
from enum import Enum
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.buy_orders import BuyOrderPurpose, PortBuyOrderBook
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    InsufficientFundsError,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.pricing import DailyConsumptionSnapshot
from silver_sim.settlement import EMPLOYABLE_CLASSES, ResidentClass
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine
    from silver_sim.market import CityMarket


def _is_city_side_account(account: AccountId) -> bool:
    return account.account_type in (
        AccountType.CITY,
        AccountType.CITY_LORD,
        AccountType.CITY_TREASURY,
    )


def _is_private_merchant_account(account: AccountId) -> bool:
    return account.account_type in (AccountType.PLAYER, AccountType.TRADER)


class HousingZoneRing(str, Enum):
    """城內三圈住宅地段圈層（economy_v9.md §2）。"""

    INNER_CORE = "inner_core"  # 內圈・蛋黃區（預設分數 100）
    CITY_OUTER = "city_outer"  # 中圈・城內外圍（預設分數 60）
    SUBURB = "suburb"  # 外圈・城外郊區（預設分數 40，不設死上限）


class HousingZoneQuota:
    """單一城市住宅三圈可建床位配額管理器（城市與玩家共用同一套配額）。"""

    def __init__(
        self,
        *,
        inner_core_score: int,
        city_outer_score: int,
        suburb_score: int,
        inner_core_bed_capacity: int,
        city_outer_bed_capacity: int,
        initial_inner_used_beds: int = 0,
        initial_outer_used_beds: int = 0,
        initial_suburb_used_beds: int = 0,
    ) -> None:
        for name, val in (
            ("inner_core_score", inner_core_score),
            ("city_outer_score", city_outer_score),
            ("suburb_score", suburb_score),
            ("inner_core_bed_capacity", inner_core_bed_capacity),
            ("city_outer_bed_capacity", city_outer_bed_capacity),
            ("initial_inner_used_beds", initial_inner_used_beds),
            ("initial_outer_used_beds", initial_outer_used_beds),
            ("initial_suburb_used_beds", initial_suburb_used_beds),
        ):
            if isinstance(val, bool) or not isinstance(val, int):
                raise TypeError(f"{name} must be int")

        if not (inner_core_score > city_outer_score > suburb_score >= 0):
            raise ValueError(
                "Housing zone scores must satisfy inner_core > city_outer > suburb >= 0, "
                f"got ({inner_core_score}, {city_outer_score}, {suburb_score})"
            )
        if inner_core_bed_capacity < 0 or city_outer_bed_capacity < 0:
            raise ValueError("Housing zone bed capacities must be >= 0")
        if (
            initial_inner_used_beds < 0
            or initial_outer_used_beds < 0
            or initial_suburb_used_beds < 0
        ):
            raise ValueError("Initial used beds must be >= 0")
        if initial_inner_used_beds > inner_core_bed_capacity:
            raise ValueError(
                f"initial_inner_used_beds ({initial_inner_used_beds}) > "
                f"inner_core_bed_capacity ({inner_core_bed_capacity})"
            )
        if initial_outer_used_beds > city_outer_bed_capacity:
            raise ValueError(
                f"initial_outer_used_beds ({initial_outer_used_beds}) > "
                f"city_outer_bed_capacity ({city_outer_bed_capacity})"
            )

        self._scores: dict[HousingZoneRing, int] = {
            HousingZoneRing.INNER_CORE: inner_core_score,
            HousingZoneRing.CITY_OUTER: city_outer_score,
            HousingZoneRing.SUBURB: suburb_score,
        }
        self._inner_capacity = inner_core_bed_capacity
        self._outer_capacity = city_outer_bed_capacity
        self._used: dict[HousingZoneRing, int] = {
            HousingZoneRing.INNER_CORE: initial_inner_used_beds,
            HousingZoneRing.CITY_OUTER: initial_outer_used_beds,
            HousingZoneRing.SUBURB: initial_suburb_used_beds,
        }

    @property
    def inner_core_score(self) -> int:
        return self._scores[HousingZoneRing.INNER_CORE]

    @property
    def city_outer_score(self) -> int:
        return self._scores[HousingZoneRing.CITY_OUTER]

    @property
    def suburb_score(self) -> int:
        return self._scores[HousingZoneRing.SUBURB]

    @property
    def inner_core_bed_capacity(self) -> int:
        return self._inner_capacity

    @property
    def city_outer_bed_capacity(self) -> int:
        return self._outer_capacity

    def score_of(self, ring: HousingZoneRing) -> int:
        return self._scores[ring]

    def used_beds(self, ring: HousingZoneRing) -> int:
        return self._used[ring]

    def remaining_beds(self, ring: HousingZoneRing) -> int | None:
        """回傳指定圈層剩餘可用床位額度（SUBURB 無上限故回傳 None）。"""
        if ring is HousingZoneRing.INNER_CORE:
            return self._inner_capacity - self._used[HousingZoneRing.INNER_CORE]
        if ring is HousingZoneRing.CITY_OUTER:
            return self._outer_capacity - self._used[HousingZoneRing.CITY_OUTER]
        return None

    def next_ring_for_beds(
        self, beds: int, *, prefer_outer_suburb: bool = False
    ) -> tuple[HousingZoneRing, int]:
        """查詢若新增指定床位數之住宅，依由內往外規則會落於哪一圈及對應地段分（prefer_outer_suburb=True 時跳過內城蛋黃區）。"""
        if isinstance(beds, bool) or not isinstance(beds, int):
            raise TypeError("beds must be int")
        if beds < 1:
            raise ValueError(f"beds must be >= 1, got {beds}")
        if (
            not prefer_outer_suburb
            and self._used[HousingZoneRing.INNER_CORE] + beds <= self._inner_capacity
        ):
            ring = HousingZoneRing.INNER_CORE
        elif self._used[HousingZoneRing.CITY_OUTER] + beds <= self._outer_capacity:
            ring = HousingZoneRing.CITY_OUTER
        else:
            ring = HousingZoneRing.SUBURB
        return ring, self._scores[ring]

    def allocate_for_beds(
        self, beds: int, *, prefer_outer_suburb: bool = False
    ) -> tuple[HousingZoneRing, int]:
        """為新立項住宅扣減對應地段圈床位額度（預設由內圈蛋黃區優先填滿至郊區；安全網公屋可指定避開內城）。"""
        ring, score = self.next_ring_for_beds(
            beds, prefer_outer_suburb=prefer_outer_suburb
        )
        self._used[ring] += beds
        return ring, score


class ConstructionKind(str, Enum):
    """在建工程類型。"""

    HOUSING = "housing"
    WORKSHOP = "workshop"


class ConstructionStatus(str, Enum):
    """兩階段建造狀態（economy_v9.md §8.2）。"""

    GATHERING_MATERIALS = "gathering_materials"
    BUILDING = "building"
    COMPLETED = "completed"


@dataclass(frozen=True)
class ConstructionRulesConfig:
    """施工、安全底倉與港口收購單之集中參數設定（全部由外部傳入，零 magic number）。"""

    city_safety_reserve_days: Fraction
    buy_order_price_multiplier: Fraction
    player_safety_reserve_days: Fraction = Fraction(0)
    city_wallet_gate_enabled: bool = False
    housing_buy_order_priority_rank: int = 0
    workshop_buy_order_priority_rank: int = 1
    buy_order_market_premium_multiplier: Fraction = Fraction(0)
    city_wallet_safety_reserve: Fraction = Fraction(0)

    def __post_init__(self) -> None:
        if self.city_safety_reserve_days < 0:
            raise ValueError(
                f"city_safety_reserve_days must be >= 0, got {self.city_safety_reserve_days}"
            )
        if self.player_safety_reserve_days < 0:
            raise ValueError(
                f"player_safety_reserve_days must be >= 0, got {self.player_safety_reserve_days}"
            )
        if self.buy_order_price_multiplier <= 0:
            raise ValueError(
                f"buy_order_price_multiplier must be > 0, got {self.buy_order_price_multiplier}"
            )
        if self.buy_order_market_premium_multiplier < 0:
            raise ValueError(
                "buy_order_market_premium_multiplier must be >= 0, "
                f"got {self.buy_order_market_premium_multiplier}"
            )
        if isinstance(self.city_wallet_gate_enabled, bool) is False:
            raise TypeError("city_wallet_gate_enabled must be bool")
        if self.city_wallet_safety_reserve < 0:
            raise ValueError(
                "city_wallet_safety_reserve must be >= 0, "
                f"got {self.city_wallet_safety_reserve}"
            )
        for name, rank in (
            ("housing_buy_order_priority_rank", self.housing_buy_order_priority_rank),
            ("workshop_buy_order_priority_rank", self.workshop_buy_order_priority_rank),
        ):
            if isinstance(rank, bool) or not isinstance(rank, int):
                raise TypeError(f"{name} must be int")
            if rank < 0:
                raise ValueError(f"{name} must be >= 0, got {rank}")
        if self.housing_buy_order_priority_rank >= self.workshop_buy_order_priority_rank:
            raise ValueError(
                "housing_buy_order_priority_rank must be < workshop_buy_order_priority_rank"
            )


@dataclass(frozen=True)
class HousingProjectSpec:
    """在建住宅工程附帶規格（完工後轉為 HousingBuildingSpec）。"""

    building_id: str
    beds: int
    zone_ring: HousingZoneRing
    location_score: int

    def __post_init__(self) -> None:
        if not self.building_id:
            raise ValueError("HousingProjectSpec.building_id must be non-empty")
        if isinstance(self.beds, bool) or not isinstance(self.beds, int):
            raise TypeError("beds must be int")
        if self.beds < 1:
            raise ValueError(f"beds must be >= 1, got {self.beds}")


@dataclass(frozen=True)
class WorkshopProjectSpec:
    """在建工坊工程附帶規格（完工後於郊區以 active_workers=0 啟用）。"""

    workshop_id: str
    warehouse_id: WarehouseId
    worker_class: ResidentClass
    max_workers: int
    output_good_id: str
    full_output_qty: Quantity
    full_input_demands: tuple[tuple[str, Quantity], ...] = ()
    recipe_id: str | None = None
    tier: int = 1

    def __post_init__(self) -> None:
        if not self.workshop_id:
            raise ValueError("WorkshopProjectSpec.workshop_id must be non-empty")
        if self.worker_class not in EMPLOYABLE_CLASSES:
            raise ValueError(
                f"Worker class {self.worker_class.value} is not employable"
            )
        if isinstance(self.max_workers, bool) or not isinstance(self.max_workers, int):
            raise TypeError("max_workers must be int")
        if self.max_workers < 1:
            raise ValueError(f"max_workers must be >= 1, got {self.max_workers}")
        if not self.output_good_id:
            raise ValueError("output_good_id must be non-empty")
        if self.full_output_qty.raw <= 0:
            raise ValueError("full_output_qty must be > 0")
        if isinstance(self.tier, bool) or not isinstance(self.tier, int) or self.tier < 1:
            raise ValueError(f"tier must be >= 1 int, got {self.tier!r}")
        if self.recipe_id is None:
            object.__setattr__(self, "recipe_id", self.output_good_id)


@dataclass(frozen=True)
class ConstructionProject:
    """單一住宅或工坊建案（一旦立項絕不中途取消，依料齊→施工→落成推進）。"""

    project_id: str
    city_id: str
    owner_account: AccountId
    owner_warehouse_id: WarehouseId
    kind: ConstructionKind
    status: ConstructionStatus
    required_materials: tuple[tuple[str, Quantity], ...]
    delivered_materials: tuple[tuple[str, Quantity], ...]
    total_build_days: int
    remaining_build_days: int
    cash_cost: Money
    created_day: int
    completed_day: int | None
    buy_order_ids: tuple[tuple[str, str], ...]
    housing_spec: HousingProjectSpec | None = None
    workshop_spec: WorkshopProjectSpec | None = None
    fixed_gx: int | None = None
    fixed_gy: int | None = None
    fixed_facing: str = ""

    def required_of(self, good_id: str, qty_scale: int) -> Quantity:
        for gid, qty in self.required_materials:
            if gid == good_id:
                return qty
        return Quantity.zero(qty_scale)

    def delivered_of(self, good_id: str, qty_scale: int) -> Quantity:
        for gid, qty in self.delivered_materials:
            if gid == good_id:
                return qty
        return Quantity.zero(qty_scale)

    def shortfall_of(self, good_id: str, qty_scale: int) -> Quantity:
        req = self.required_of(good_id, qty_scale)
        deliv = self.delivered_of(good_id, qty_scale)
        if req <= deliv:
            return Quantity.zero(qty_scale)
        return req - deliv

    def shortfalls(self, qty_scale: int) -> dict[str, Quantity]:
        """回傳目前尚缺建材明細（僅含缺料 > 0 者，依 good_id 排序）。"""
        deliv_map = dict(self.delivered_materials)
        missing: dict[str, Quantity] = {}
        for gid, req in sorted(self.required_materials, key=lambda x: x[0]):
            deliv = deliv_map.get(gid, Quantity.zero(qty_scale))
            if req > deliv:
                missing[gid] = req - deliv
        return missing

    def is_material_complete(self) -> bool:
        deliv_map = dict(self.delivered_materials)
        for gid, req in self.required_materials:
            deliv = deliv_map.get(gid)
            if deliv is None or deliv < req:
                return False
        return True

    def buy_order_id_for(self, good_id: str) -> str | None:
        for gid, oid in self.buy_order_ids:
            if gid == good_id:
                return oid
        return None


class ConstructionManager:
    """單一城市兩階段施工與三圈土地管理器（城市與玩家共用同一套規矩，永不取消工地）。"""

    def __init__(
        self,
        *,
        city_id: str,
        qty_scale: int,
        money_scale: int,
        rules: ConstructionRulesConfig,
        housing_zone_quota: HousingZoneQuota | None = None,
    ) -> None:
        if not city_id:
            raise ValueError("city_id must be non-empty")
        if isinstance(qty_scale, bool) or not isinstance(qty_scale, int) or qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1 int, got {qty_scale!r}")
        if (
            isinstance(money_scale, bool)
            or not isinstance(money_scale, int)
            or money_scale < 1
        ):
            raise ValueError(f"money_scale must be >= 1 int, got {money_scale!r}")

        self._city_id = city_id
        self._qty_scale = qty_scale
        self._money_scale = money_scale
        self._rules = rules
        self._housing_zone_quota = housing_zone_quota
        self._projects: dict[str, ConstructionProject] = {}
        self._active_project_ids: set[str] = set()
        self._used_building_ids: set[str] = set()
        self._used_workshop_ids: set[str] = set()
        self._next_seq = 1
        self._accounting_engine: AccountingEngine | None = None

    @staticmethod
    def _project_sort_key(project: ConstructionProject) -> tuple[int, int, str]:
        return (
            0 if project.kind is ConstructionKind.HOUSING else 1,
            project.created_day,
            project.project_id,
        )

    @property
    def accounting_engine(self) -> AccountingEngine | None:
        return self._accounting_engine

    def set_accounting_engine(self, engine: AccountingEngine | None) -> None:
        self._accounting_engine = engine

    @property
    def city_id(self) -> str:
        return self._city_id

    @property
    def rules(self) -> ConstructionRulesConfig:
        return self._rules

    @property
    def housing_zone_quota(self) -> HousingZoneQuota | None:
        return self._housing_zone_quota

    def has_project(self, project_id: str) -> bool:
        return project_id in self._projects

    def get_project(self, project_id: str) -> ConstructionProject:
        if project_id not in self._projects:
            raise KeyError(f"ConstructionProject not found: {project_id!r}")
        return self._projects[project_id]

    def list_projects(self) -> tuple[ConstructionProject, ...]:
        return tuple(
            sorted(
                self._projects.values(),
                key=self._project_sort_key,
            )
        )

    def active_projects(self) -> tuple[ConstructionProject, ...]:
        if not self._active_project_ids:
            return ()
        return tuple(
            sorted(
                (self._projects[pid] for pid in self._active_project_ids),
                key=self._project_sort_key,
            )
        )

    def completed_projects(self) -> tuple[ConstructionProject, ...]:
        return tuple(
            p for p in self.list_projects() if p.status is ConstructionStatus.COMPLETED
        )

    def _safety_reserve_for(
        self,
        owner_account: AccountId,
        good_id: str,
        daily_consumption: DailyConsumptionSnapshot,
    ) -> Quantity:
        reserve_days = (
            self._rules.city_safety_reserve_days
            if _is_city_side_account(owner_account)
            else self._rules.player_safety_reserve_days
        )
        if reserve_days == 0:
            return Quantity.zero(self._qty_scale)
        daily_rate = daily_consumption.consumption_of(good_id)
        if daily_rate == 0:
            return Quantity.zero(self._qty_scale)
        return Quantity.from_fraction_ceil(daily_rate * reserve_days, self._qty_scale)

    def _validate_owner_and_warehouse(
        self, owner_account: AccountId, owner_warehouse: Warehouse, ledger: Ledger
    ) -> None:
        if not (_is_city_side_account(owner_account) or _is_private_merchant_account(owner_account)):
            raise ValueError(
                "Construction owner must be CITY, CITY_LORD, CITY_TREASURY, PLAYER, or TRADER, "
                f"got {owner_account.account_type.value}"
            )
        wid = owner_warehouse.warehouse_id
        if wid.city_id != self._city_id:
            raise ValueError(
                f"Warehouse city {wid.city_id!r} != construction manager city {self._city_id!r}"
            )
        if _is_city_side_account(owner_account):
            if wid.owner_type is not WarehouseOwnerType.CITY:
                raise ValueError(
                    f"City-side construction requires CITY warehouse, got {wid.owner_type.value}"
                )
        else:
            expected_wh_type = (
                WarehouseOwnerType.PLAYER
                if owner_account.account_type is AccountType.PLAYER
                else WarehouseOwnerType.TRADER
            )
            if wid.owner_type is not expected_wh_type:
                raise ValueError(
                    f"{owner_account.account_type.value.upper()} construction requires "
                    f"{expected_wh_type.value.upper()} warehouse, got {wid.owner_type.value}"
                )
            if wid.owner_id != owner_account.entity_id:
                raise ValueError(
                    f"Merchant warehouse owner {wid.owner_id!r} != owner_account {owner_account.entity_id!r}"
                )
        if owner_warehouse.qty_scale != self._qty_scale:
            raise ValueError(
                f"Warehouse qty_scale {owner_warehouse.qty_scale} != {self._qty_scale}"
            )
        if owner_warehouse.money_scale != self._money_scale:
            raise ValueError(
                f"Warehouse money_scale {owner_warehouse.money_scale} != {self._money_scale}"
            )
        if ledger.money_scale != self._money_scale:
            raise ValueError(
                f"Ledger money_scale {ledger.money_scale} != {self._money_scale}"
            )

    def _validate_materials_and_build_params(
        self,
        *,
        required_materials: Mapping[str, Quantity],
        base_prices: Mapping[str, Fraction],
        total_build_days: int,
        cash_cost: Money,
        round_index: int,
    ) -> tuple[tuple[str, Quantity], ...]:
        if isinstance(round_index, bool) or not isinstance(round_index, int) or round_index < 0:
            raise ValueError(f"round_index must be >= 0 int, got {round_index!r}")
        if (
            isinstance(total_build_days, bool)
            or not isinstance(total_build_days, int)
            or total_build_days < 1
        ):
            raise ValueError(
                f"total_build_days must be >= 1 int, got {total_build_days!r}"
            )
        if cash_cost.scale != self._money_scale:
            raise ValueError(
                f"cash_cost scale {cash_cost.scale} != {self._money_scale}"
            )
        if cash_cost.raw < 0:
            raise ValueError(f"cash_cost cannot be negative, got raw={cash_cost.raw}")
        if not required_materials:
            raise ValueError("required_materials must be non-empty")

        normalized: list[tuple[str, Quantity]] = []
        for gid in sorted(required_materials.keys()):
            if not gid:
                raise ValueError("Material good_id must be non-empty")
            qty = required_materials[gid]
            if qty.scale != self._qty_scale:
                raise ValueError(
                    f"Material {gid!r} qty_scale {qty.scale} != {self._qty_scale}"
                )
            if qty.raw <= 0:
                raise ValueError(
                    f"Material {gid!r} required qty must be > 0, got raw={qty.raw}"
                )
            if gid not in base_prices:
                raise KeyError(f"Missing base_price for material {gid!r}")
            if base_prices[gid] <= 0:
                raise ValueError(
                    f"base_price for material {gid!r} must be > 0, got {base_prices[gid]}"
                )
            normalized.append((gid, qty))
        return tuple(normalized)

    def _resolve_project_id(self, project_id: str | None) -> tuple[str, bool]:
        if project_id is not None:
            if not project_id:
                raise ValueError("project_id must be non-empty")
            if project_id in self._projects:
                raise ValueError(f"Duplicate project_id: {project_id!r}")
            return project_id, False

        seq = self._next_seq
        candidate = f"proj_{self._city_id}_{seq:06d}"
        while candidate in self._projects:
            seq += 1
            candidate = f"proj_{self._city_id}_{seq:06d}"
        return candidate, True

    def _charge_construction_cost(
        self,
        *,
        ledger: Ledger,
        round_index: int,
        owner_account: AccountId,
        cash_cost: Money,
        project_id: str,
        is_housing_construction: bool = False,
    ) -> None:
        # 注意：Ledger 預設僅檢核 PLAYER / TRADER 的 ACTIVE 餘額；
        # 若城市／城主錢包擴建閘門啟用，須在此明確檢查餘額是否足夠支付「建築現金費＋安全預備金」。
        if (
            owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD)
            and self._rules.city_wallet_gate_enabled
        ):
            available = ledger.balance_of(owner_account)
            reserve_money = Money.from_fraction(
                self._rules.city_wallet_safety_reserve,
                cash_cost.scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            )
            required = cash_cost + reserve_money
            if available < required:
                raise InsufficientFundsError(
                    f"City {owner_account} has insufficient funds for gated construction: "
                    f"available_raw={available.raw}, required_raw={required.raw} "
                    f"(cash_cost_raw={cash_cost.raw}, reserve_raw={reserve_money.raw})"
                )
        if cash_cost.raw == 0:
            return

        nature = (
            ExpenseNature.ACTIVE
            if _is_private_merchant_account(owner_account)
            else ExpenseNature.PASSIVE
        )
        ledger.transfer(
            round_index,
            TransferSpec(
                category=MoneyFlowCategory.CONSTRUCTION_COST,
                from_account=owner_account,
                to_account=MARS_POOL_ACCOUNT,
                amount=cash_cost,
                nature=nature,
                memo=f"construction:{project_id}",
            ),
        )
        if self._accounting_engine is not None:
            self._accounting_engine.record_construction_cash(
                owner_account=owner_account,
                cash_cost_raw=cash_cost.raw,
                is_housing_construction=is_housing_construction,
            )

    def _initial_pull_and_post_orders(
        self,
        *,
        project_id: str,
        round_index: int,
        owner_account: AccountId,
        owner_warehouse: Warehouse,
        buy_order_book: PortBuyOrderBook,
        daily_consumption: DailyConsumptionSnapshot,
        req_items: tuple[tuple[str, Quantity], ...],
        base_prices: Mapping[str, Fraction],
        priority_rank: int,
        kind: ConstructionKind,
        city_market: CityMarket | None = None,
    ) -> tuple[
        dict[str, Quantity],
        tuple[tuple[str, Quantity], ...],
        tuple[tuple[str, str], ...],
        ConstructionStatus,
    ]:
        pulled: dict[str, Quantity] = {}
        delivered_pairs: list[tuple[str, Quantity]] = []
        order_pairs: list[tuple[str, str]] = []
        zero = Quantity.zero(self._qty_scale)
        is_housing = kind is ConstructionKind.HOUSING
        needs_direct_market_buy = owner_account.account_type in (
            AccountType.CITY_LORD,
            AccountType.CITY_TREASURY,
        )

        for gid, req_qty in req_items:
            reserve = self._safety_reserve_for(owner_account, gid, daily_consumption)
            avail = owner_warehouse.quantity_of(gid)
            surplus = avail - reserve if avail > reserve else zero
            pull_qty = req_qty if surplus >= req_qty else surplus
            if pull_qty.raw > 0:
                if needs_direct_market_buy:
                    if city_market is None:
                        raise ValueError(
                            f"city_market is required for {owner_account.account_type.value} "
                            "construction material purchase"
                        )
                    city_market.execute_construction_direct_buy(
                        round_index=round_index,
                        buyer_account=owner_account,
                        good_id=gid,
                        quantity=pull_qty,
                        is_housing_construction=is_housing,
                        memo=f"construction_direct:{project_id}:{gid}",
                    )
                else:
                    _, pulled_acct_raw = owner_warehouse.withdraw_with_accounting(
                        gid, pull_qty
                    )
                    if self._accounting_engine is not None and pulled_acct_raw > 0:
                        self._accounting_engine.record_construction_material_pull(
                            owner_account=owner_account,
                            material_cost_raw=pulled_acct_raw,
                            is_housing_construction=is_housing,
                        )
                pulled[gid] = pull_qty
            delivered_pairs.append((gid, pull_qty))

            shortfall = req_qty - pull_qty
            if shortfall.raw > 0:
                max_price = base_prices[gid] * self._rules.buy_order_price_multiplier
                dyn_mult = (
                    self._rules.buy_order_market_premium_multiplier
                    if (
                        _is_city_side_account(owner_account)
                        and self._rules.buy_order_market_premium_multiplier > 0
                    )
                    else None
                )
                order = buy_order_book.create_order(
                    owner_account=owner_account,
                    purpose=BuyOrderPurpose.CONSTRUCTION,
                    target_id=project_id,
                    good_id=gid,
                    quantity=shortfall,
                    max_unit_price=max_price,
                    priority_rank=priority_rank,
                    created_day=round_index,
                    destination_warehouse_id=None,
                    market_premium_multiplier=dyn_mult,
                    construction_kind=kind.value,
                )
                order_pairs.append((gid, order.order_id))

        status = (
            ConstructionStatus.GATHERING_MATERIALS
            if order_pairs
            else ConstructionStatus.BUILDING
        )
        return pulled, tuple(delivered_pairs), tuple(order_pairs), status

    def start_housing_project(
        self,
        *,
        round_index: int,
        owner_account: AccountId,
        owner_warehouse: Warehouse,
        ledger: Ledger,
        buy_order_book: PortBuyOrderBook,
        daily_consumption: DailyConsumptionSnapshot,
        beds: int,
        required_materials: Mapping[str, Quantity],
        base_prices: Mapping[str, Fraction],
        total_build_days: int,
        cash_cost: Money,
        project_id: str | None = None,
        building_id: str | None = None,
        city_market: CityMarket | None = None,
        prefer_outer_suburb: bool = False,
    ) -> tuple[ConstructionProject, dict[str, Quantity]]:
        """立項一筆住宅建案：先扣現金費 → 分配三圈地段 → 自倉領料／向市場買餘料 → 差額發 PortBuyOrder。"""
        if self._housing_zone_quota is None:
            raise ValueError(
                f"City {self._city_id!r} has no HousingZoneQuota configured for housing construction"
            )
        self._validate_owner_and_warehouse(owner_account, owner_warehouse, ledger)
        if buy_order_book.city_id != self._city_id or buy_order_book.qty_scale != self._qty_scale:
            raise ValueError("buy_order_book city_id or qty_scale mismatch")
        if isinstance(beds, bool) or not isinstance(beds, int) or beds < 1:
            raise ValueError(f"beds must be >= 1 int, got {beds!r}")

        req_items = self._validate_materials_and_build_params(
            required_materials=required_materials,
            base_prices=base_prices,
            total_build_days=total_build_days,
            cash_cost=cash_cost,
            round_index=round_index,
        )
        resolved_pid, used_auto_seq = self._resolve_project_id(project_id)
        resolved_bid = (
            f"house_{self._city_id}_{resolved_pid}" if building_id is None else building_id
        )
        if not resolved_bid:
            raise ValueError("building_id must be non-empty")
        if resolved_bid in self._used_building_ids:
            raise ValueError(f"Duplicate building_id in projects: {resolved_bid!r}")

        # 預先檢驗三圈地段（SUBURB 無上限故只檢參數合法性）
        self._housing_zone_quota.next_ring_for_beds(
            beds, prefer_outer_suburb=prefer_outer_suburb
        )

        # 先扣款（若餘額不足或閘門擋下則提前報錯，確保所有狀態零改動）
        self._charge_construction_cost(
            ledger=ledger,
            round_index=round_index,
            owner_account=owner_account,
            cash_cost=cash_cost,
            project_id=resolved_pid,
            is_housing_construction=True,
        )

        # 正式扣減地段配額、自倉領料／直購並就缺口掛出 PortBuyOrder
        ring, loc_score = self._housing_zone_quota.allocate_for_beds(
            beds, prefer_outer_suburb=prefer_outer_suburb
        )
        pulled, delivered_pairs, order_pairs, status = self._initial_pull_and_post_orders(
            project_id=resolved_pid,
            round_index=round_index,
            owner_account=owner_account,
            owner_warehouse=owner_warehouse,
            buy_order_book=buy_order_book,
            daily_consumption=daily_consumption,
            req_items=req_items,
            base_prices=base_prices,
            priority_rank=self._rules.housing_buy_order_priority_rank,
            kind=ConstructionKind.HOUSING,
            city_market=city_market,
        )

        project = ConstructionProject(
            project_id=resolved_pid,
            city_id=self._city_id,
            owner_account=owner_account,
            owner_warehouse_id=owner_warehouse.warehouse_id,
            kind=ConstructionKind.HOUSING,
            status=status,
            required_materials=req_items,
            delivered_materials=delivered_pairs,
            total_build_days=total_build_days,
            remaining_build_days=total_build_days,
            cash_cost=cash_cost,
            created_day=round_index,
            completed_day=None,
            buy_order_ids=order_pairs,
            housing_spec=HousingProjectSpec(
                building_id=resolved_bid,
                beds=beds,
                zone_ring=ring,
                location_score=loc_score,
            ),
            workshop_spec=None,
        )
        self._projects[resolved_pid] = project
        self._active_project_ids.add(resolved_pid)
        self._used_building_ids.add(resolved_bid)
        if used_auto_seq:
            self._next_seq += 1
        ledger.assert_conservation()
        return project, pulled

    def start_workshop_project(
        self,
        *,
        round_index: int,
        owner_account: AccountId,
        owner_warehouse: Warehouse,
        ledger: Ledger,
        buy_order_book: PortBuyOrderBook,
        daily_consumption: DailyConsumptionSnapshot,
        worker_class: ResidentClass,
        max_workers: int,
        output_good_id: str,
        full_output_qty: Quantity,
        full_input_demands: tuple[tuple[str, Quantity], ...],
        required_materials: Mapping[str, Quantity],
        base_prices: Mapping[str, Fraction],
        total_build_days: int,
        cash_cost: Money,
        project_id: str | None = None,
        workshop_id: str | None = None,
        recipe_id: str | None = None,
        tier: int = 1,
        city_market: CityMarket | None = None,
        fixed_gx: int | None = None,
        fixed_gy: int | None = None,
        fixed_facing: str = "",
    ) -> tuple[ConstructionProject, dict[str, Quantity]]:
        """立項一筆工坊建案（位於郊區，不佔城內住宅三圈額度）：扣費 → 自倉領料／向市場買餘料 → 差額發單。"""
        self._validate_owner_and_warehouse(owner_account, owner_warehouse, ledger)
        if buy_order_book.city_id != self._city_id or buy_order_book.qty_scale != self._qty_scale:
            raise ValueError("buy_order_book city_id or qty_scale mismatch")
        if full_output_qty.scale != self._qty_scale:
            raise ValueError(
                f"full_output_qty scale {full_output_qty.scale} != {self._qty_scale}"
            )
        if (fixed_gx is None) != (fixed_gy is None):
            raise ValueError("fixed_gx and fixed_gy must both be provided or both be None")
        if fixed_gx is not None and fixed_gy is not None:
            if isinstance(fixed_gx, bool) or not isinstance(fixed_gx, int) or fixed_gx < 0:
                raise ValueError(f"fixed_gx must be >= 0 int, got {fixed_gx!r}")
            if isinstance(fixed_gy, bool) or not isinstance(fixed_gy, int) or fixed_gy < 0:
                raise ValueError(f"fixed_gy must be >= 0 int, got {fixed_gy!r}")
        norm_facing = str(fixed_facing).strip().upper()
        if norm_facing not in ("", "SW", "SE"):
            raise ValueError(f"fixed_facing must be '', 'SW', or 'SE', got {fixed_facing!r}")
        for gid, in_qty in full_input_demands:
            if not gid:
                raise ValueError("full_input_demands good_id must be non-empty")
            if in_qty.scale != self._qty_scale or in_qty.raw <= 0:
                raise ValueError(f"Invalid workshop input demand for {gid!r}")

        req_items = self._validate_materials_and_build_params(
            required_materials=required_materials,
            base_prices=base_prices,
            total_build_days=total_build_days,
            cash_cost=cash_cost,
            round_index=round_index,
        )
        resolved_pid, used_auto_seq = self._resolve_project_id(project_id)
        resolved_wid = (
            f"ws_{self._city_id}_{resolved_pid}" if workshop_id is None else workshop_id
        )
        spec = WorkshopProjectSpec(
            workshop_id=resolved_wid,
            warehouse_id=owner_warehouse.warehouse_id,
            worker_class=worker_class,
            max_workers=max_workers,
            output_good_id=output_good_id,
            full_output_qty=full_output_qty,
            full_input_demands=tuple(sorted(full_input_demands, key=lambda x: x[0])),
            recipe_id=output_good_id if recipe_id is None else recipe_id,
            tier=tier,
        )
        if resolved_wid in self._used_workshop_ids:
            raise ValueError(f"Duplicate workshop_id in projects: {resolved_wid!r}")

        # 先扣款（確保餘額不足或閘門攔截時所有狀態零改動）
        self._charge_construction_cost(
            ledger=ledger,
            round_index=round_index,
            owner_account=owner_account,
            cash_cost=cash_cost,
            project_id=resolved_pid,
            is_housing_construction=False,
        )

        # 工坊位於郊區，完全不觸碰 _housing_zone_quota
        pulled, delivered_pairs, order_pairs, status = self._initial_pull_and_post_orders(
            project_id=resolved_pid,
            round_index=round_index,
            owner_account=owner_account,
            owner_warehouse=owner_warehouse,
            buy_order_book=buy_order_book,
            daily_consumption=daily_consumption,
            req_items=req_items,
            base_prices=base_prices,
            priority_rank=self._rules.workshop_buy_order_priority_rank,
            kind=ConstructionKind.WORKSHOP,
            city_market=city_market,
        )

        project = ConstructionProject(
            project_id=resolved_pid,
            city_id=self._city_id,
            owner_account=owner_account,
            owner_warehouse_id=owner_warehouse.warehouse_id,
            kind=ConstructionKind.WORKSHOP,
            status=status,
            required_materials=req_items,
            delivered_materials=delivered_pairs,
            total_build_days=total_build_days,
            remaining_build_days=total_build_days,
            cash_cost=cash_cost,
            created_day=round_index,
            completed_day=None,
            buy_order_ids=order_pairs,
            housing_spec=None,
            workshop_spec=spec,
            fixed_gx=fixed_gx,
            fixed_gy=fixed_gy,
            fixed_facing=norm_facing,
        )
        self._projects[resolved_pid] = project
        self._active_project_ids.add(resolved_pid)
        self._used_workshop_ids.add(resolved_wid)
        if used_auto_seq:
            self._next_seq += 1
        ledger.assert_conservation()
        return project, pulled

    def pull_warehouse_surplus_for_waiting_projects(
        self,
        *,
        warehouses: Mapping[WarehouseId, Warehouse],
        daily_consumption: DailyConsumptionSnapshot,
        buy_order_book: PortBuyOrderBook,
        round_index: int | None = None,
        ledger: Ledger | None = None,
        city_account: AccountId | None = None,
        locked_market_prices: Mapping[str, Fraction] | None = None,
    ) -> dict[WarehouseId, dict[str, Quantity]]:
        """每日結算步驟 4：既有未料齊工地自業主倉庫領取超過安全底倉的多餘現貨並縮減收購單。"""
        pulled_by_wh: dict[WarehouseId, dict[str, Quantity]] = {}
        zero = Quantity.zero(self._qty_scale)

        waiting = [
            p
            for p in self.active_projects()
            if p.status is ConstructionStatus.GATHERING_MATERIALS
        ]
        for project in waiting:
            wh = warehouses[project.owner_warehouse_id]
            delivered_map = dict(project.delivered_materials)
            changed = False
            is_housing = project.kind is ConstructionKind.HOUSING
            is_cross_account_city_wh = (
                project.owner_account.account_type
                in (AccountType.CITY_LORD, AccountType.CITY_TREASURY)
                and wh.warehouse_id.owner_type is WarehouseOwnerType.CITY
            )

            for gid, req_qty in project.required_materials:
                cur_deliv = delivered_map.get(gid, zero)
                shortfall = req_qty - cur_deliv if req_qty > cur_deliv else zero
                if shortfall.raw == 0:
                    continue

                reserve = self._safety_reserve_for(
                    project.owner_account, gid, daily_consumption
                )
                avail = wh.quantity_of(gid)
                surplus = avail - reserve if avail > reserve else zero
                pull_qty = shortfall if surplus >= shortfall else surplus
                if pull_qty.raw <= 0:
                    continue

                _, pulled_acct_raw = wh.withdraw_with_accounting(gid, pull_qty)
                if is_cross_account_city_wh:
                    if (
                        ledger is None
                        or city_account is None
                        or locked_market_prices is None
                        or round_index is None
                    ):
                        raise ValueError(
                            "ledger, city_account, locked_market_prices, and round_index "
                            "are required for CITY_LORD/CITY_TREASURY Step 4 material purchase"
                        )
                    px = locked_market_prices[gid]
                    trade_money = Money.from_fraction(
                        pull_qty.to_fraction() * px,
                        self._money_scale,
                        rounding=MoneyRounding.CITY_RECEIVES,
                    )
                    if trade_money.raw > 0:
                        ledger.transfer(
                            round_index,
                            TransferSpec(
                                category=MoneyFlowCategory.MARKET_TRADE,
                                from_account=project.owner_account,
                                to_account=city_account,
                                amount=trade_money,
                                nature=ExpenseNature.PASSIVE,
                                memo=f"construction_step4:{project.project_id}:{gid}",
                            ),
                        )
                    if self._accounting_engine is not None:
                        self._accounting_engine.record_construction_direct_material_buy(
                            city_account=city_account,
                            buyer_account=project.owner_account,
                            trade_amount_raw=trade_money.raw,
                            city_cogs_raw=pulled_acct_raw,
                            is_housing_construction=is_housing,
                        )
                else:
                    if self._accounting_engine is not None and pulled_acct_raw > 0:
                        self._accounting_engine.record_construction_material_pull(
                            owner_account=project.owner_account,
                            material_cost_raw=pulled_acct_raw,
                            is_housing_construction=is_housing,
                        )
                delivered_map[gid] = cur_deliv + pull_qty
                changed = True

                wh_pulls = pulled_by_wh.setdefault(project.owner_warehouse_id, {})
                prev = wh_pulls.get(gid, zero)
                wh_pulls[gid] = prev + pull_qty

                order_id = project.buy_order_id_for(gid)
                if order_id is not None and buy_order_book.has_order(order_id):
                    buy_order_book.reduce_order(order_id, pull_qty)

            if changed:
                new_delivered = tuple(
                    (gid, delivered_map.get(gid, zero))
                    for gid, _ in project.required_materials
                )
                updated = replace(project, delivered_materials=new_delivered)
                if updated.is_material_complete():
                    updated = replace(updated, status=ConstructionStatus.BUILDING)
                self._projects[project.project_id] = updated

        return pulled_by_wh

    def receive_buy_order_delivery(
        self, project_id: str, good_id: str, quantity: Quantity
    ) -> ConstructionProject:
        """船隊向 CONSTRUCTION 類型 PortBuyOrder 交貨時，即時推進工地籌料與狀態。"""
        project = self.get_project(project_id)
        if project.status is not ConstructionStatus.GATHERING_MATERIALS:
            raise ValueError(
                f"Project {project_id!r} is in status {project.status.value}, "
                "not gathering materials"
            )
        if quantity.scale != self._qty_scale:
            raise ValueError(
                f"Quantity scale {quantity.scale} != construction qty_scale {self._qty_scale}"
            )
        if quantity.raw <= 0:
            raise ValueError(f"Delivery quantity must be > 0, got raw={quantity.raw}")

        shortfall = project.shortfall_of(good_id, self._qty_scale)
        if quantity > shortfall:
            raise ValueError(
                f"Delivery raw={quantity.raw} of {good_id!r} exceeds project {project_id!r} "
                f"shortfall raw={shortfall.raw}"
            )

        zero = Quantity.zero(self._qty_scale)
        delivered_map = dict(project.delivered_materials)
        delivered_map[good_id] = delivered_map.get(good_id, zero) + quantity
        new_delivered = tuple(
            (gid, delivered_map.get(gid, zero))
            for gid, _ in project.required_materials
        )
        updated = replace(project, delivered_materials=new_delivered)
        if updated.is_material_complete():
            updated = replace(updated, status=ConstructionStatus.BUILDING)
        self._projects[project_id] = updated
        return updated

    def advance_building_day(self, *, round_index: int) -> tuple[ConstructionProject, ...]:
        """每日結算步驟 8：僅對已料齊進入 BUILDING 之工地推進 1 天工期，歸零者當日落成。"""
        if isinstance(round_index, bool) or not isinstance(round_index, int) or round_index < 0:
            raise ValueError(f"round_index must be >= 0 int, got {round_index!r}")

        completed: list[ConstructionProject] = []
        building = [
            p
            for p in self.active_projects()
            if p.status is ConstructionStatus.BUILDING
        ]
        for project in building:
            next_days = project.remaining_build_days - 1
            if next_days <= 0:
                done = replace(
                    project,
                    remaining_build_days=0,
                    status=ConstructionStatus.COMPLETED,
                    completed_day=round_index,
                )
                self._projects[project.project_id] = done
                self._active_project_ids.discard(project.project_id)
                completed.append(done)
            else:
                self._projects[project.project_id] = replace(
                    project, remaining_build_days=next_days
                )
        return tuple(completed)

    # === 城市 AI 對在建工地之納入邊界查詢（economy_v9.md §8.2） ===

    @staticmethod
    def is_counted_by_city_ai(project: ConstructionProject) -> bool:
        """城市在建工地計入籌料＋施工中；玩家工地僅計入已料齊進入施工倒數者。"""
        if project.status is ConstructionStatus.BUILDING:
            return True
        if project.status is ConstructionStatus.GATHERING_MATERIALS:
            return _is_city_side_account(project.owner_account)
        return False

    def counted_in_progress_projects(self) -> tuple[ConstructionProject, ...]:
        return tuple(
            p for p in self.active_projects() if self.is_counted_by_city_ai(p)
        )

    def counted_in_progress_housing_beds(self) -> int:
        total = 0
        for p in self.counted_in_progress_projects():
            if p.kind is ConstructionKind.HOUSING and p.housing_spec is not None:
                total += p.housing_spec.beds
        return total

    def counted_in_progress_workshop_vacancies_by_class(self) -> dict[ResidentClass, int]:
        counts: dict[ResidentClass, int] = {
            cls: 0 for cls in sorted(EMPLOYABLE_CLASSES, key=lambda c: c.value)
        }
        for p in self.counted_in_progress_projects():
            if p.kind is ConstructionKind.WORKSHOP and p.workshop_spec is not None:
                cls = p.workshop_spec.worker_class
                counts[cls] = counts.get(cls, 0) + p.workshop_spec.max_workers
        return counts

    def has_gathering_city_housing(self) -> bool:
        """檢查該城是否已有城市住宅工地尚卡在籌料中（防建材斷供時堆疊空殼工地）。"""
        for p in self.active_projects():
            if (
                _is_city_side_account(p.owner_account)
                and p.kind is ConstructionKind.HOUSING
                and p.status is ConstructionStatus.GATHERING_MATERIALS
            ):
                return True
        return False

    def has_in_progress_merchant_housing(self) -> bool:
        """檢查該城是否已有行商（玩家／宿敵）在建住宅工地（籌料或施工中，供 CITY_LORD 暫緩搶建）。"""
        for p in self.active_projects():
            if (
                not _is_city_side_account(p.owner_account)
                and p.kind is ConstructionKind.HOUSING
            ):
                return True
        return False

    def has_in_progress_city_workshop_for_good(self, good_id: str) -> bool:
        """檢查該城是否已有同貨城市在建工坊（籌料或施工中，依 §8.5.1）。"""
        for p in self.active_projects():
            if (
                _is_city_side_account(p.owner_account)
                and p.kind is ConstructionKind.WORKSHOP
                and p.workshop_spec is not None
                and p.workshop_spec.output_good_id == good_id
            ):
                return True
        return False

    def has_counted_in_progress_workshop_for_good(self, good_id: str) -> bool:
        """檢查是否有已納入 AI 視野之同貨在建工坊（城市全在建＋玩家已料齊施工中）。"""
        for p in self.counted_in_progress_projects():
            if (
                p.kind is ConstructionKind.WORKSHOP
                and p.workshop_spec is not None
                and p.workshop_spec.output_good_id == good_id
            ):
                return True
        return False

    def has_rival_building_workshop_for_good(self, good_id: str) -> bool:
        """檢查是否有競爭對手（非城市）已料齊進入 BUILDING 施工中的同貨工坊（徹底無視缺料空殼）。"""
        for p in self.active_projects():
            if (
                not _is_city_side_account(p.owner_account)
                and p.kind is ConstructionKind.WORKSHOP
                and p.status is ConstructionStatus.BUILDING
                and p.workshop_spec is not None
                and p.workshop_spec.output_good_id == good_id
            ):
                return True
        return False
