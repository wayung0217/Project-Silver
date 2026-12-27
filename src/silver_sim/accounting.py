"""獨立 O(1) 會計損益與財務對帳模組（L4B.2，唯讀觀察與分層統計，零副作用）。

規格依據：
- docs/design/economy_v13.md §4.4, §4.8, §7.7, §11.I
- 核心設計原則：
  1. 僅採 O(1) 整數累計計數桶，嚴禁儲存或複製逐筆交易明細列表（CPU 目標 < 0.2%、記憶體 < 2 MB）。
  2. 所有非火星錢包採嚴格現金會計＋純商品／原物料不含稅／不含工坊工資存貨帳面切分，確保
     `現金淨變動 == 營業純利 - 對帳存貨淨變動 - 資本支出（CapEx） + 業外淨收支`（誤差恆為 0）。
  3. 船隊利潤中心支援 split_fleet / merge_fleets 歸檔至業主 retired_fleets 桶並歸零重算，
     而原地動態擴編（add_ship_to_fleet）絕不歸零既有船隊損益。
  4. 工坊群組（owner_id × city_id × recipe_id）管理損益採當日鎖定市價計算內部產值與內部用料成本，
     僅作管理分析，不反向污染城市公庫外部現金總帳與對帳恆等式。
"""

from __future__ import annotations

import time
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction
from statistics import median
from typing import TYPE_CHECKING, Any

from silver_sim.construction import ConstructionKind, HousingZoneRing
from silver_sim.fixed_point import Money, MoneyRounding
from silver_sim.ledger import AccountId, AccountType
from silver_sim.warehouse import WarehouseOwnerType

if TYPE_CHECKING:
    from silver_sim.settlement import SettlementReport
    from silver_sim.world import CrewWagePaymentRecord, MultiCityWorld

_perf_counter = time.perf_counter

PERCENT_MULTIPLIER = 100
DEFAULT_DAYS_PER_YEAR = 360
VALID_WORKSHOP_TIERS: tuple[int, ...] = (1, 2, 3)
HOUSING_ZONE_ORDER: tuple[str, ...] = tuple(z.value for z in HousingZoneRing)
TOP_BOTTOM_RANK_LIMIT = 5
LINER_MANDATE_ROLES: frozenset[str] = frozenset(
    {"staple_feeder_loop", "trunk_trade_loop"}
)
ROAMER_MANDATE_ROLE = "opportunist_roamer"


@dataclass(slots=True)
class PnLBucket:
    """單一實體錢包、船隊或已結清歷史歸檔桶之 O(1) 整數損益累計器（單位均為 raw 最小貨幣單位）。"""

    # 營業收入 (Revenue)
    sales_revenue_raw: int = 0
    repair_income_raw: int = 0
    shipbuilding_income_raw: int = 0
    lighterage_income_raw: int = 0
    rent_income_raw: int = 0
    city_tax_income_raw: int = 0
    gov_tax_income_raw: int = 0
    land_rent_income_raw: int = 0

    # 營業成本 (COGS，不含貿易稅與工坊工資)
    cogs_raw: int = 0

    # 營業費用 (OpEx，純現金制)
    trade_tax_raw: int = 0
    crew_wages_raw: int = 0
    ship_repair_raw: int = 0
    lighterage_fee_raw: int = 0
    workshop_wages_raw: int = 0
    land_rent_raw: int = 0
    sailor_recruitment_raw: int = 0
    armory_supply_raw: int = 0

    # 資本支出 (CapEx，列於純利下方，不計入毛利率／純利率)
    capex_ship_purchase_raw: int = 0
    capex_construction_cash_raw: int = 0
    capex_construction_materials_raw: int = 0
    capex_housing_raw: int = 0
    capex_workshop_raw: int = 0
    capex_property_acquisition_raw: int = 0

    # 業外收支 (Non-Operating)
    non_operating_net_raw: int = 0
    non_operating_expense_raw: int = 0
    pirate_ransom_raw: int = 0
    combat_cargo_loss_raw: int = 0
    naval_bounty_income_raw: int = 0
    property_disposal_income_raw: int = 0
    governor_dividend_income_raw: int = 0

    @property
    def total_revenue_raw(self) -> int:
        return (
            self.sales_revenue_raw
            + self.repair_income_raw
            + self.shipbuilding_income_raw
            + self.lighterage_income_raw
            + self.rent_income_raw
            + self.city_tax_income_raw
            + self.gov_tax_income_raw
            + self.land_rent_income_raw
        )

    @property
    def gross_profit_raw(self) -> int:
        return self.total_revenue_raw - self.cogs_raw

    @property
    def total_opex_raw(self) -> int:
        return (
            self.trade_tax_raw
            + self.crew_wages_raw
            + self.ship_repair_raw
            + self.lighterage_fee_raw
            + self.workshop_wages_raw
            + self.land_rent_raw
            + self.sailor_recruitment_raw
            + self.armory_supply_raw
        )

    @property
    def operating_net_profit_raw(self) -> int:
        return self.gross_profit_raw - self.total_opex_raw

    @property
    def total_capex_raw(self) -> int:
        return (
            self.capex_ship_purchase_raw
            + self.capex_construction_cash_raw
            + self.capex_construction_materials_raw
            + self.capex_property_acquisition_raw
        )

    def gross_margin_ratio(self) -> Fraction | None:
        rev = self.total_revenue_raw
        if rev <= 0:
            return None
        return Fraction(self.gross_profit_raw, rev)

    def operating_net_margin_ratio(self) -> Fraction | None:
        rev = self.total_revenue_raw
        if rev <= 0:
            return None
        return Fraction(self.operating_net_profit_raw, rev)

    def has_any_activity(self) -> bool:
        return (
            self.sales_revenue_raw != 0
            or self.repair_income_raw != 0
            or self.shipbuilding_income_raw != 0
            or self.lighterage_income_raw != 0
            or self.rent_income_raw != 0
            or self.city_tax_income_raw != 0
            or self.gov_tax_income_raw != 0
            or self.land_rent_income_raw != 0
            or self.cogs_raw != 0
            or self.trade_tax_raw != 0
            or self.crew_wages_raw != 0
            or self.ship_repair_raw != 0
            or self.lighterage_fee_raw != 0
            or self.workshop_wages_raw != 0
            or self.land_rent_raw != 0
            or self.sailor_recruitment_raw != 0
            or self.armory_supply_raw != 0
            or self.capex_ship_purchase_raw != 0
            or self.capex_construction_cash_raw != 0
            or self.capex_construction_materials_raw != 0
            or self.capex_housing_raw != 0
            or self.capex_workshop_raw != 0
            or self.capex_property_acquisition_raw != 0
            or self.non_operating_net_raw != 0
            or self.non_operating_expense_raw != 0
            or self.pirate_ransom_raw != 0
            or self.combat_cargo_loss_raw != 0
            or self.naval_bounty_income_raw != 0
            or self.property_disposal_income_raw != 0
            or self.governor_dividend_income_raw != 0
        )

    def add_from(self, other: PnLBucket) -> None:
        self.sales_revenue_raw += other.sales_revenue_raw
        self.repair_income_raw += other.repair_income_raw
        self.shipbuilding_income_raw += other.shipbuilding_income_raw
        self.lighterage_income_raw += other.lighterage_income_raw
        self.rent_income_raw += other.rent_income_raw
        self.city_tax_income_raw += other.city_tax_income_raw
        self.gov_tax_income_raw += other.gov_tax_income_raw
        self.cogs_raw += other.cogs_raw
        self.trade_tax_raw += other.trade_tax_raw
        self.crew_wages_raw += other.crew_wages_raw
        self.ship_repair_raw += other.ship_repair_raw
        self.lighterage_fee_raw += other.lighterage_fee_raw
        self.workshop_wages_raw += other.workshop_wages_raw
        self.land_rent_raw += other.land_rent_raw
        self.sailor_recruitment_raw += other.sailor_recruitment_raw
        self.armory_supply_raw += other.armory_supply_raw
        self.land_rent_income_raw += other.land_rent_income_raw
        self.capex_ship_purchase_raw += other.capex_ship_purchase_raw
        self.capex_construction_cash_raw += other.capex_construction_cash_raw
        self.capex_construction_materials_raw += other.capex_construction_materials_raw
        self.capex_housing_raw += other.capex_housing_raw
        self.capex_workshop_raw += other.capex_workshop_raw
        self.capex_property_acquisition_raw += other.capex_property_acquisition_raw
        self.non_operating_net_raw += other.non_operating_net_raw
        self.non_operating_expense_raw += other.non_operating_expense_raw
        self.pirate_ransom_raw += other.pirate_ransom_raw
        self.combat_cargo_loss_raw += other.combat_cargo_loss_raw
        self.naval_bounty_income_raw += other.naval_bounty_income_raw
        self.property_disposal_income_raw += other.property_disposal_income_raw
        self.governor_dividend_income_raw += other.governor_dividend_income_raw

    def copy(self) -> PnLBucket:
        return PnLBucket(
            sales_revenue_raw=self.sales_revenue_raw,
            repair_income_raw=self.repair_income_raw,
            shipbuilding_income_raw=self.shipbuilding_income_raw,
            lighterage_income_raw=self.lighterage_income_raw,
            rent_income_raw=self.rent_income_raw,
            city_tax_income_raw=self.city_tax_income_raw,
            gov_tax_income_raw=self.gov_tax_income_raw,
            land_rent_income_raw=self.land_rent_income_raw,
            cogs_raw=self.cogs_raw,
            trade_tax_raw=self.trade_tax_raw,
            crew_wages_raw=self.crew_wages_raw,
            ship_repair_raw=self.ship_repair_raw,
            lighterage_fee_raw=self.lighterage_fee_raw,
            workshop_wages_raw=self.workshop_wages_raw,
            land_rent_raw=self.land_rent_raw,
            sailor_recruitment_raw=self.sailor_recruitment_raw,
            armory_supply_raw=self.armory_supply_raw,
            capex_ship_purchase_raw=self.capex_ship_purchase_raw,
            capex_construction_cash_raw=self.capex_construction_cash_raw,
            capex_construction_materials_raw=self.capex_construction_materials_raw,
            capex_housing_raw=self.capex_housing_raw,
            capex_workshop_raw=self.capex_workshop_raw,
            capex_property_acquisition_raw=self.capex_property_acquisition_raw,
            non_operating_net_raw=self.non_operating_net_raw,
            non_operating_expense_raw=self.non_operating_expense_raw,
            pirate_ransom_raw=self.pirate_ransom_raw,
            combat_cargo_loss_raw=self.combat_cargo_loss_raw,
            naval_bounty_income_raw=self.naval_bounty_income_raw,
            property_disposal_income_raw=self.property_disposal_income_raw,
            governor_dividend_income_raw=self.governor_dividend_income_raw,
        )

    def reset(self) -> None:
        self.sales_revenue_raw = 0
        self.repair_income_raw = 0
        self.shipbuilding_income_raw = 0
        self.lighterage_income_raw = 0
        self.rent_income_raw = 0
        self.city_tax_income_raw = 0
        self.gov_tax_income_raw = 0
        self.land_rent_income_raw = 0
        self.cogs_raw = 0
        self.trade_tax_raw = 0
        self.crew_wages_raw = 0
        self.ship_repair_raw = 0
        self.lighterage_fee_raw = 0
        self.workshop_wages_raw = 0
        self.land_rent_raw = 0
        self.sailor_recruitment_raw = 0
        self.armory_supply_raw = 0
        self.capex_ship_purchase_raw = 0
        self.capex_construction_cash_raw = 0
        self.capex_construction_materials_raw = 0
        self.capex_housing_raw = 0
        self.capex_workshop_raw = 0
        self.capex_property_acquisition_raw = 0
        self.non_operating_net_raw = 0
        self.non_operating_expense_raw = 0
        self.pirate_ransom_raw = 0
        self.combat_cargo_loss_raw = 0
        self.naval_bounty_income_raw = 0
        self.property_disposal_income_raw = 0
        self.governor_dividend_income_raw = 0

    def to_dict(
        self,
        money_scale: int,
        *,
        include_extended: bool = False,
    ) -> dict[str, Any]:
        gm = self.gross_margin_ratio()
        nm = self.operating_net_margin_ratio()
        payload: dict[str, Any] = {
            "total_revenue_raw": self.total_revenue_raw,
            "total_revenue": float(Fraction(self.total_revenue_raw, money_scale)),
            "sales_revenue_raw": self.sales_revenue_raw,
            "repair_income_raw": self.repair_income_raw,
            "shipbuilding_income_raw": self.shipbuilding_income_raw,
            "shipbuilding_income": float(
                Fraction(self.shipbuilding_income_raw, money_scale)
            ),
            "lighterage_income_raw": self.lighterage_income_raw,
            "rent_income_raw": self.rent_income_raw,
            "city_tax_income_raw": self.city_tax_income_raw,
            "gov_tax_income_raw": self.gov_tax_income_raw,
            "cogs_raw": self.cogs_raw,
            "cogs": float(Fraction(self.cogs_raw, money_scale)),
            "gross_profit_raw": self.gross_profit_raw,
            "gross_profit": float(Fraction(self.gross_profit_raw, money_scale)),
            "gross_margin_pct": float(gm * 100) if gm is not None else None,
            "total_opex_raw": self.total_opex_raw,
            "total_opex": float(Fraction(self.total_opex_raw, money_scale)),
            "trade_tax_raw": self.trade_tax_raw,
            "trade_tax": float(Fraction(self.trade_tax_raw, money_scale)),
            "crew_wages_raw": self.crew_wages_raw,
            "crew_wages": float(Fraction(self.crew_wages_raw, money_scale)),
            "ship_repair_raw": self.ship_repair_raw,
            "ship_repair": float(Fraction(self.ship_repair_raw, money_scale)),
            "lighterage_fee_raw": self.lighterage_fee_raw,
            "lighterage_fee": float(Fraction(self.lighterage_fee_raw, money_scale)),
            "workshop_wages_raw": self.workshop_wages_raw,
            "workshop_wages": float(Fraction(self.workshop_wages_raw, money_scale)),
            "land_rent_raw": self.land_rent_raw,
            "operating_net_profit_raw": self.operating_net_profit_raw,
            "operating_net_profit": float(
                Fraction(self.operating_net_profit_raw, money_scale)
            ),
            "operating_net_margin_pct": float(nm * 100) if nm is not None else None,
            "total_capex_raw": self.total_capex_raw,
            "total_capex": float(Fraction(self.total_capex_raw, money_scale)),
            "capex_ship_purchase_raw": self.capex_ship_purchase_raw,
            "capex_ship_purchase": float(
                Fraction(self.capex_ship_purchase_raw, money_scale)
            ),
            "capex_construction_cash_raw": self.capex_construction_cash_raw,
            "capex_construction_materials_raw": self.capex_construction_materials_raw,
            "non_operating_net_raw": self.non_operating_net_raw,
            "non_operating_expense_raw": self.non_operating_expense_raw,
            "non_operating_expense": float(
                Fraction(self.non_operating_expense_raw, money_scale)
            ),
        }
        if (
            include_extended
            or self.land_rent_income_raw != 0
            or self.capex_housing_raw != 0
            or self.capex_workshop_raw != 0
        ):
            payload["land_rent_income_raw"] = self.land_rent_income_raw
            payload["land_rent_income"] = float(
                Fraction(self.land_rent_income_raw, money_scale)
            )
            payload["land_rent"] = float(Fraction(self.land_rent_raw, money_scale))
            payload["rent_income"] = float(
                Fraction(self.rent_income_raw, money_scale)
            )
            payload["city_tax_income"] = float(
                Fraction(self.city_tax_income_raw, money_scale)
            )
            payload["capex_housing_raw"] = self.capex_housing_raw
            payload["capex_housing"] = float(
                Fraction(self.capex_housing_raw, money_scale)
            )
            payload["capex_workshop_raw"] = self.capex_workshop_raw
            payload["capex_workshop"] = float(
                Fraction(self.capex_workshop_raw, money_scale)
            )
        if (
            include_extended
            or self.sailor_recruitment_raw != 0
            or self.armory_supply_raw != 0
            or self.pirate_ransom_raw != 0
            or self.combat_cargo_loss_raw != 0
            or self.naval_bounty_income_raw != 0
        ):
            payload["sailor_recruitment_raw"] = self.sailor_recruitment_raw
            payload["armory_supply_raw"] = self.armory_supply_raw
            payload["pirate_ransom_raw"] = self.pirate_ransom_raw
            payload["combat_cargo_loss_raw"] = self.combat_cargo_loss_raw
            payload["naval_bounty_income_raw"] = self.naval_bounty_income_raw
        if (
            include_extended
            or self.capex_property_acquisition_raw != 0
            or self.property_disposal_income_raw != 0
        ):
            payload["capex_property_acquisition_raw"] = (
                self.capex_property_acquisition_raw
            )
            payload["property_disposal_income_raw"] = (
                self.property_disposal_income_raw
            )
        if include_extended or self.governor_dividend_income_raw != 0:
            payload["governor_dividend_income_raw"] = (
                self.governor_dividend_income_raw
            )
        return payload


@dataclass(slots=True)
class WorkshopGroupPnLBucket:
    """工坊群組（owner_id × city_id × recipe_id）O(1) 內部轉移價管理損益桶。"""

    owner_account: AccountId
    city_id: str
    recipe_id: str
    output_good_id: str
    internal_output_value_raw: int = 0
    internal_input_cost_raw: int = 0
    wages_paid_raw: int = 0
    land_rent_raw: int = 0
    mothball_maintenance_raw: int = 0
    output_qty_raw: int = 0
    workshop_days: int = 0
    producing_days: int = 0
    locked_worker_days: int = 0
    max_worker_days: int = 0
    # 單日內部轉移價歸集暫存欄（於當日 city settlement 結束前清零，不納入對外序列化）
    _day_out_raw: int = field(default=0, repr=False, compare=False)
    _day_in_raw: dict[str, int] | None = field(default=None, repr=False, compare=False)

    @property
    def gross_profit_raw(self) -> int:
        return self.internal_output_value_raw - self.internal_input_cost_raw

    @property
    def net_profit_raw(self) -> int:
        return (
            self.gross_profit_raw
            - self.wages_paid_raw
            - self.land_rent_raw
            - self.mothball_maintenance_raw
        )

    def gross_margin_ratio(self) -> Fraction | None:
        if self.internal_output_value_raw <= 0:
            return None
        return Fraction(self.gross_profit_raw, self.internal_output_value_raw)

    def net_margin_ratio(self) -> Fraction | None:
        if self.internal_output_value_raw <= 0:
            return None
        return Fraction(self.net_profit_raw, self.internal_output_value_raw)

    def to_dict(self, money_scale: int, qty_scale: int) -> dict[str, Any]:
        gm = self.gross_margin_ratio()
        nm = self.net_margin_ratio()
        payload: dict[str, Any] = {
            "owner": f"{self.owner_account.account_type.value}:{self.owner_account.entity_id}",
            "city_id": self.city_id,
            "recipe_id": self.recipe_id,
            "output_good_id": self.output_good_id,
            "internal_output_value_raw": self.internal_output_value_raw,
            "internal_output_value": float(
                Fraction(self.internal_output_value_raw, money_scale)
            ),
            "internal_input_cost_raw": self.internal_input_cost_raw,
            "internal_input_cost": float(
                Fraction(self.internal_input_cost_raw, money_scale)
            ),
            "gross_profit_raw": self.gross_profit_raw,
            "gross_profit": float(Fraction(self.gross_profit_raw, money_scale)),
            "wages_paid_raw": self.wages_paid_raw,
            "wages_paid": float(Fraction(self.wages_paid_raw, money_scale)),
            "net_profit_raw": self.net_profit_raw,
            "net_profit": float(Fraction(self.net_profit_raw, money_scale)),
            "gross_margin_pct": float(gm * 100) if gm is not None else None,
            "net_margin_pct": float(nm * 100) if nm is not None else None,
            "output_qty": float(Fraction(self.output_qty_raw, qty_scale)),
            "workshop_days": self.workshop_days,
            "producing_days": self.producing_days,
            "locked_worker_days": self.locked_worker_days,
            "max_worker_days": self.max_worker_days,
        }
        if self.land_rent_raw > 0:
            payload["land_rent_raw"] = self.land_rent_raw
            payload["land_rent"] = float(Fraction(self.land_rent_raw, money_scale))
        return payload


@dataclass(frozen=True)
class AccountCashReconciliationRecord:
    """單一非火星帳戶之現金 vs 損益／對帳存貨／資本支出／業外資金對帳明細。"""

    account: AccountId
    cash_delta_raw: int
    inventory_delta_raw: int
    operating_net_profit_raw: int
    capex_raw: int
    non_operating_net_raw: int
    expected_cash_delta_raw: int
    diff_raw: int
    non_operating_expense_raw: int = 0


@dataclass(frozen=True)
class AccountingCashReconciliationReport:
    """全圖所有非火星錢包對帳驗算報告（max_abs_diff_raw 必須恆為 0）。"""

    records: tuple[AccountCashReconciliationRecord, ...]
    max_abs_diff_raw: int


@dataclass(frozen=True)
class FleetToOwnerReconciliationRecord:
    """單一商人／玩家之現役船隊＋已結清桶＋非船隊項 vs 商會總帳對帳明細。"""

    owner_account: AccountId
    revenue_diff_raw: int
    cogs_diff_raw: int
    opex_diff_raw: int
    net_profit_diff_raw: int
    capex_diff_raw: int
    max_abs_diff_raw: int
    non_operating_expense_diff_raw: int = 0


@dataclass(frozen=True)
class FleetToOwnerReconciliationReport:
    """全圖商人／玩家船隊利潤中心對商會總帳對帳驗算報告（max_abs_diff_raw 必須恆為 0）。"""

    records: tuple[FleetToOwnerReconciliationRecord, ...]
    max_abs_diff_raw: int


@dataclass(frozen=True)
class CityLordDivisionReconciliationRecord:
    """單一城主 CITY_LORD 之工坊實業分部＋住宅收租分部 vs 城主總帳對帳明細。"""

    owner_account: AccountId
    revenue_diff_raw: int
    cogs_diff_raw: int
    opex_diff_raw: int
    net_profit_diff_raw: int
    capex_diff_raw: int
    capex_housing_diff_raw: int
    capex_workshop_diff_raw: int
    max_abs_diff_raw: int


@dataclass(frozen=True)
class CityLordDivisionReconciliationReport:
    """全圖獨立城主分部對總帳對帳驗算報告（max_abs_diff_raw 必須恆為 0）。"""

    records: tuple[CityLordDivisionReconciliationRecord, ...]
    max_abs_diff_raw: int


@dataclass(slots=True)
class _WorkshopTierStats:
    """CITY_LORD 工坊分級（T1/T2/T3）O(1) 現金收支與工坊日數累計器。"""

    bucket: PnLBucket = field(default_factory=PnLBucket)
    workshop_days: int = 0


@dataclass(slots=True)
class _HousingZoneStats:
    """CITY_LORD 住宅三圈（或城市合計）租金、地租與等效棟數日累計器。"""

    rent_raw: int = 0
    land_rent_raw: int = 0
    building_days: int = 0
    bed_days: int = 0


def _quantile_summary(values: list[float]) -> dict[str, float | None]:
    if not values:
        return {"median": None, "min": None, "max": None}
    return {
        "median": float(median(values)),
        "min": float(min(values)),
        "max": float(max(values)),
    }


def _inventory_value_by_account(world: MultiCityWorld) -> dict[AccountId, int]:
    totals: dict[AccountId, int] = {}
    city_accounts = {
        cid: world.get_city(cid).city_account for cid in world.list_city_ids()
    }
    for wh in world.all_warehouses():
        wid = wh.warehouse_id
        if wid.owner_type is WarehouseOwnerType.CITY:
            acct = city_accounts[wid.city_id]
        elif wid.owner_type is WarehouseOwnerType.TRADER:
            acct = AccountId(AccountType.TRADER, wid.owner_id)
        else:
            acct = AccountId(AccountType.PLAYER, wid.owner_id)
        totals[acct] = (
            totals.get(acct, 0) + wh.total_accounting_inventory_value_raw()
        )
    for fl in world.fleet_registry.list_fleets():
        acct = fl.owner_account
        totals[acct] = (
            totals.get(acct, 0) + fl.cargo_hold.total_ex_tax_inventory_value_raw()
        )
    return totals


class AccountingEngine:
    """獨立 O(1) 會計損益與財務對帳引擎（零副作用、無逐筆明細）。"""

    def __init__(
        self,
        *,
        money_scale: int,
        qty_scale: int,
        housing_standard_capex_raw: int = 0,
        housing_standard_beds: int = 0,
        workshop_standard_capex_by_tier_raw: Mapping[int, int] | None = None,
        days_per_year: int = DEFAULT_DAYS_PER_YEAR,
    ) -> None:
        if money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {money_scale}")
        if qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {qty_scale}")
        if days_per_year < 1:
            raise ValueError(f"days_per_year must be >= 1, got {days_per_year}")
        self._money_scale = money_scale
        self._qty_scale = qty_scale
        self._housing_standard_capex_raw = housing_standard_capex_raw
        self._housing_standard_beds = housing_standard_beds
        self._workshop_standard_capex_by_tier_raw: dict[int, int] = (
            dict(workshop_standard_capex_by_tier_raw)
            if workshop_standard_capex_by_tier_raw is not None
            else {}
        )
        self._days_per_year = days_per_year
        self._phase_timings: dict[str, float] | None = None
        self._account_buckets: dict[AccountId, PnLBucket] = {}
        self._city_buckets: dict[str, PnLBucket] = {}
        self._city_lord_buckets: dict[str, PnLBucket] = {}
        self._city_treasury_buckets: dict[str, PnLBucket] = {}
        self._gov_buckets: dict[str, PnLBucket] = {}
        self._trader_buckets: dict[str, PnLBucket] = {}
        self._fleet_buckets: dict[str, PnLBucket] = {}
        self._fleet_owners: dict[str, AccountId] = {}
        self._retired_fleet_buckets: dict[AccountId, PnLBucket] = {}
        self._owner_non_fleet_buckets: dict[AccountId, PnLBucket] = {}
        self._city_lord_workshop_buckets: dict[AccountId, PnLBucket] = {}
        self._city_lord_housing_buckets: dict[AccountId, PnLBucket] = {}
        self._workshop_tier_stats: dict[int, _WorkshopTierStats] = {}
        self._housing_zone_stats: dict[str, _HousingZoneStats] = {}
        self._city_housing_stats: dict[str, _HousingZoneStats] = {}
        self._trader_fleet_cap_days_raw: int = 0
        self._sim_days_recorded: int = 0
        self._workshop_group_buckets: dict[
            tuple[AccountId, str, str], WorkshopGroupPnLBucket
        ] = {}
        self._city_default_ws_groups: dict[str, dict[str, WorkshopGroupPnLBucket]] = {}
        self._initial_inventory_raw: dict[AccountId, int] = {}

    @property
    def money_scale(self) -> int:
        return self._money_scale

    @property
    def qty_scale(self) -> int:
        return self._qty_scale

    def set_phase_timings(self, timings: dict[str, float] | None) -> None:
        """掛載或停用效能分階段計時器（僅觀測耗時，不影響任何會計數值）。"""
        if timings is not None:
            timings.setdefault("accounting_pnl_aggregation", 0.0)
        self._phase_timings = timings

    def workshop_group_buckets_for_output_good(
        self, output_good_id: str
    ) -> tuple[WorkshopGroupPnLBucket, ...]:
        """唯讀回傳指定產出貨物之所有工坊群組（業主 × 城市 × 配方）管理損益桶快照。"""
        matched = [
            gb
            for gb in self._workshop_group_buckets.values()
            if gb.output_good_id == output_good_id
        ]
        matched.sort(key=lambda item: (item.city_id, item.owner_account, item.recipe_id))
        return tuple(matched)

    def _acct_bucket(self, account_id: AccountId) -> PnLBucket:
        b = self._account_buckets.get(account_id)
        if b is None:
            b = PnLBucket()
            self._account_buckets[account_id] = b
        at = account_id.account_type
        if at is AccountType.TRADER:
            self._trader_buckets.setdefault(account_id.entity_id, b)
        elif at is AccountType.CITY:
            self._city_buckets.setdefault(account_id.entity_id, b)
        elif at is AccountType.CITY_LORD:
            self._city_lord_buckets.setdefault(account_id.entity_id, b)
        elif at is AccountType.CITY_TREASURY:
            self._city_treasury_buckets.setdefault(account_id.entity_id, b)
        elif at is AccountType.GOV:
            self._gov_buckets.setdefault(account_id.entity_id, b)
        return b

    def _lord_ws_bucket(self, owner_account: AccountId) -> PnLBucket:
        b = self._city_lord_workshop_buckets.get(owner_account)
        if b is None:
            b = PnLBucket()
            self._city_lord_workshop_buckets[owner_account] = b
        return b

    def _lord_housing_bucket(self, owner_account: AccountId) -> PnLBucket:
        b = self._city_lord_housing_buckets.get(owner_account)
        if b is None:
            b = PnLBucket()
            self._city_lord_housing_buckets[owner_account] = b
        return b

    def _fleet_or_non_fleet_bucket(
        self, owner_account: AccountId, fleet_id: str | None
    ) -> PnLBucket | None:
        if fleet_id is not None:
            fb = self._fleet_buckets.get(fleet_id)
            if fb is None:
                fb = PnLBucket()
                self._fleet_buckets[fleet_id] = fb
                self._fleet_owners[fleet_id] = owner_account
            return fb
        at = owner_account.account_type
        if at is AccountType.TRADER or at is AccountType.PLAYER:
            nf = self._owner_non_fleet_buckets.get(owner_account)
            if nf is None:
                nf = PnLBucket()
                self._owner_non_fleet_buckets[owner_account] = nf
            return nf
        return None

    def capture_initial_baselines(self, world: MultiCityWorld) -> None:
        """鎖定開局當下各帳戶冷啟動存貨與船隊業主歸屬，作為現金流對帳基準。"""
        self._initial_inventory_raw = _inventory_value_by_account(world)
        for acct in world.ledger.list_accounts():
            if acct.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(acct)
        for fl in world.fleet_registry.list_fleets():
            self._fleet_owners[fl.fleet_id] = fl.owner_account
            if fl.fleet_id not in self._fleet_buckets:
                self._fleet_buckets[fl.fleet_id] = PnLBucket()

    def add_initial_inventory_baseline(
        self, owner_account: AccountId, raw_value: int
    ) -> None:
        """補登運行期新掛載之已帶初始存貨玩家倉庫基準（避免誤判存貨淨變動）。"""
        if raw_value != 0 and owner_account.account_type is not AccountType.MARS_POOL:
            self._initial_inventory_raw[owner_account] = (
                self._initial_inventory_raw.get(owner_account, 0) + raw_value
            )

    def account_bucket_of(self, account_id: AccountId) -> PnLBucket:
        b = self._account_buckets.get(account_id)
        return b.copy() if b is not None else PnLBucket()

    def fleet_bucket_of(self, fleet_id: str) -> PnLBucket:
        b = self._fleet_buckets.get(fleet_id)
        return b.copy() if b is not None else PnLBucket()

    def retired_fleet_bucket_of(self, owner_account: AccountId) -> PnLBucket:
        b = self._retired_fleet_buckets.get(owner_account)
        return b.copy() if b is not None else PnLBucket()

    def owner_non_fleet_bucket_of(self, owner_account: AccountId) -> PnLBucket:
        b = self._owner_non_fleet_buckets.get(owner_account)
        return b.copy() if b is not None else PnLBucket()

    def workshop_group_buckets(
        self,
    ) -> dict[tuple[AccountId, str, str], WorkshopGroupPnLBucket]:
        return dict(self._workshop_group_buckets)

    def record_market_buy(
        self,
        *,
        city_account: AccountId,
        gov_account: AccountId,
        buyer_account: AccountId,
        fleet_id: str | None,
        trade_amount_raw: int,
        city_tax_raw: int,
        gov_tax_raw: int,
        city_cogs_raw: int,
        city_tax_account: AccountId | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        acct_buckets = self._account_buckets
        city_buckets = self._city_buckets
        gov_buckets = self._gov_buckets
        trader_buckets = self._trader_buckets
        c_b = (
            city_buckets.get(city_account.entity_id)
            if city_account.account_type is AccountType.CITY
            else acct_buckets.get(city_account)
        )
        if c_b is None:
            c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += trade_amount_raw
        c_b.cogs_raw += city_cogs_raw
        if city_tax_raw > 0:
            if city_tax_account is None or city_tax_account == city_account:
                c_b.city_tax_income_raw += city_tax_raw
            else:
                ct_b = acct_buckets.get(city_tax_account)
                if ct_b is None:
                    ct_b = self._acct_bucket(city_tax_account)
                ct_b.city_tax_income_raw += city_tax_raw

        gov_type = gov_account.account_type
        if gov_tax_raw > 0 and gov_type is not AccountType.MARS_POOL:
            g_b = (
                gov_buckets.get(gov_account.entity_id)
                if gov_type is AccountType.GOV
                else acct_buckets.get(gov_account)
            )
            if g_b is None:
                g_b = self._acct_bucket(gov_account)
            g_b.gov_tax_income_raw += gov_tax_raw

        total_tax = city_tax_raw + gov_tax_raw
        buyer_type = buyer_account.account_type
        if buyer_type is not AccountType.MARS_POOL:
            b_b = (
                trader_buckets.get(buyer_account.entity_id)
                if buyer_type is AccountType.TRADER
                else acct_buckets.get(buyer_account)
            )
            if b_b is None:
                b_b = self._acct_bucket(buyer_account)
            b_b.trade_tax_raw += total_tax
            if fleet_id is not None:
                fb = self._fleet_buckets.get(fleet_id)
                if fb is None:
                    fb = PnLBucket()
                    self._fleet_buckets[fleet_id] = fb
                    self._fleet_owners[fleet_id] = buyer_account
                fb.trade_tax_raw += total_tax
            elif buyer_type is AccountType.TRADER or buyer_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(buyer_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[buyer_account] = nf
                nf.trade_tax_raw += total_tax

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_market_sell(
        self,
        *,
        city_account: AccountId,
        gov_account: AccountId,
        seller_account: AccountId,
        fleet_id: str | None,
        trade_amount_raw: int,
        city_tax_raw: int,
        gov_tax_raw: int,
        seller_cogs_raw: int,
        city_tax_account: AccountId | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        acct_buckets = self._account_buckets
        city_buckets = self._city_buckets
        gov_buckets = self._gov_buckets
        trader_buckets = self._trader_buckets
        total_tax = city_tax_raw + gov_tax_raw
        seller_type = seller_account.account_type
        if seller_type is not AccountType.MARS_POOL:
            s_b = (
                trader_buckets.get(seller_account.entity_id)
                if seller_type is AccountType.TRADER
                else acct_buckets.get(seller_account)
            )
            if s_b is None:
                s_b = self._acct_bucket(seller_account)
            s_b.sales_revenue_raw += trade_amount_raw
            s_b.cogs_raw += seller_cogs_raw
            s_b.trade_tax_raw += total_tax
            if fleet_id is not None:
                fb = self._fleet_buckets.get(fleet_id)
                if fb is None:
                    fb = PnLBucket()
                    self._fleet_buckets[fleet_id] = fb
                    self._fleet_owners[fleet_id] = seller_account
                fb.sales_revenue_raw += trade_amount_raw
                fb.cogs_raw += seller_cogs_raw
                fb.trade_tax_raw += total_tax
            elif seller_type is AccountType.TRADER or seller_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(seller_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[seller_account] = nf
                nf.sales_revenue_raw += trade_amount_raw
                nf.cogs_raw += seller_cogs_raw
                nf.trade_tax_raw += total_tax

        if city_tax_raw > 0:
            target_tax_acct = (
                city_account if city_tax_account is None else city_tax_account
            )
            c_b = (
                city_buckets.get(target_tax_acct.entity_id)
                if target_tax_acct.account_type is AccountType.CITY
                else acct_buckets.get(target_tax_acct)
            )
            if c_b is None:
                c_b = self._acct_bucket(target_tax_acct)
            c_b.city_tax_income_raw += city_tax_raw
        gov_type = gov_account.account_type
        if gov_tax_raw > 0 and gov_type is not AccountType.MARS_POOL:
            g_b = (
                gov_buckets.get(gov_account.entity_id)
                if gov_type is AccountType.GOV
                else acct_buckets.get(gov_account)
            )
            if g_b is None:
                g_b = self._acct_bucket(gov_account)
            g_b.gov_tax_income_raw += gov_tax_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_buy_order_delivery(
        self,
        *,
        order_purpose_is_construction: bool,
        buyer_account: AccountId,
        seller_account: AccountId,
        fleet_id: str | None,
        city_account: AccountId,
        gov_account: AccountId,
        gross_amount_raw: int,
        city_tax_raw: int,
        gov_tax_raw: int,
        seller_cogs_raw: int,
        order_purpose_is_shipbuilding: bool = False,
        order_purpose_is_official_procurement: bool = False,
        construction_kind: str | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        acct_buckets = self._account_buckets
        city_buckets = self._city_buckets
        gov_buckets = self._gov_buckets
        trader_buckets = self._trader_buckets
        total_tax = city_tax_raw + gov_tax_raw
        seller_type = seller_account.account_type
        if seller_type is not AccountType.MARS_POOL:
            s_b = (
                trader_buckets.get(seller_account.entity_id)
                if seller_type is AccountType.TRADER
                else acct_buckets.get(seller_account)
            )
            if s_b is None:
                s_b = self._acct_bucket(seller_account)
            s_b.sales_revenue_raw += gross_amount_raw
            s_b.cogs_raw += seller_cogs_raw
            s_b.trade_tax_raw += total_tax
            if fleet_id is not None:
                fb = self._fleet_buckets.get(fleet_id)
                if fb is None:
                    fb = PnLBucket()
                    self._fleet_buckets[fleet_id] = fb
                    self._fleet_owners[fleet_id] = seller_account
                fb.sales_revenue_raw += gross_amount_raw
                fb.cogs_raw += seller_cogs_raw
                fb.trade_tax_raw += total_tax
            elif seller_type is AccountType.TRADER or seller_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(seller_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[seller_account] = nf
                nf.sales_revenue_raw += gross_amount_raw
                nf.cogs_raw += seller_cogs_raw
                nf.trade_tax_raw += total_tax

        buyer_type = buyer_account.account_type
        if (
            order_purpose_is_construction
            and gross_amount_raw > 0
            and buyer_type is not AccountType.MARS_POOL
        ):
            by_b = (
                city_buckets.get(buyer_account.entity_id)
                if buyer_type is AccountType.CITY
                else (
                    trader_buckets.get(buyer_account.entity_id)
                    if buyer_type is AccountType.TRADER
                    else acct_buckets.get(buyer_account)
                )
            )
            if by_b is None:
                by_b = self._acct_bucket(buyer_account)
            by_b.capex_construction_materials_raw += gross_amount_raw
            if buyer_type is AccountType.CITY_LORD:
                if construction_kind == ConstructionKind.HOUSING.value:
                    by_b.capex_housing_raw += gross_amount_raw
                    hb = self._lord_housing_bucket(buyer_account)
                    hb.capex_construction_materials_raw += gross_amount_raw
                    hb.capex_housing_raw += gross_amount_raw
                else:
                    by_b.capex_workshop_raw += gross_amount_raw
                    wb = self._lord_ws_bucket(buyer_account)
                    wb.capex_construction_materials_raw += gross_amount_raw
                    wb.capex_workshop_raw += gross_amount_raw
            if buyer_type is AccountType.TRADER or buyer_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(buyer_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[buyer_account] = nf
                nf.capex_construction_materials_raw += gross_amount_raw
        elif (
            order_purpose_is_shipbuilding
            and gross_amount_raw > 0
            and buyer_type is not AccountType.MARS_POOL
        ):
            by_b = (
                city_buckets.get(buyer_account.entity_id)
                if buyer_type is AccountType.CITY
                else (
                    trader_buckets.get(buyer_account.entity_id)
                    if buyer_type is AccountType.TRADER
                    else acct_buckets.get(buyer_account)
                )
            )
            if by_b is None:
                by_b = self._acct_bucket(buyer_account)
            by_b.cogs_raw += gross_amount_raw
            if buyer_type is AccountType.TRADER or buyer_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(buyer_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[buyer_account] = nf
                nf.cogs_raw += gross_amount_raw
        elif (
            order_purpose_is_official_procurement
            and gross_amount_raw > 0
            and buyer_type is not AccountType.MARS_POOL
        ):
            by_b = (
                gov_buckets.get(buyer_account.entity_id)
                if buyer_type is AccountType.GOV
                else acct_buckets.get(buyer_account)
            )
            if by_b is None:
                by_b = self._acct_bucket(buyer_account)
            by_b.non_operating_expense_raw += gross_amount_raw

        if city_tax_raw > 0:
            c_b = (
                city_buckets.get(city_account.entity_id)
                if city_account.account_type is AccountType.CITY
                else acct_buckets.get(city_account)
            )
            if c_b is None:
                c_b = self._acct_bucket(city_account)
            c_b.city_tax_income_raw += city_tax_raw
        gov_type = gov_account.account_type
        if gov_tax_raw > 0 and gov_type is not AccountType.MARS_POOL:
            g_b = (
                gov_buckets.get(gov_account.entity_id)
                if gov_type is AccountType.GOV
                else acct_buckets.get(gov_account)
            )
            if g_b is None:
                g_b = self._acct_bucket(gov_account)
            g_b.gov_tax_income_raw += gov_tax_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_ship_repair(
        self,
        *,
        payer_account: AccountId,
        fleet_id: str,
        net_paid_raw: int,
        revenue_transfers: Iterable[tuple[AccountId, Money]],
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if net_paid_raw > 0 and payer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(payer_account).ship_repair_raw += net_paid_raw
            fb = self._fleet_or_non_fleet_bucket(payer_account, fleet_id)
            if fb is not None:
                fb.ship_repair_raw += net_paid_raw

        for recipient, amount in revenue_transfers:
            if amount.raw <= 0 or recipient.account_type is AccountType.MARS_POOL:
                continue
            self._acct_bucket(recipient).repair_income_raw += amount.raw
            nf = self._fleet_or_non_fleet_bucket(recipient, None)
            if nf is not None:
                nf.repair_income_raw += amount.raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_harbor_lighterage(
        self,
        *,
        payer_account: AccountId,
        fleet_id: str,
        net_paid_raw: int,
        revenue_transfers: Iterable[tuple[AccountId, Money]],
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if net_paid_raw > 0 and payer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(payer_account).lighterage_fee_raw += net_paid_raw
            fb = self._fleet_or_non_fleet_bucket(payer_account, fleet_id)
            if fb is not None:
                fb.lighterage_fee_raw += net_paid_raw

        for recipient, amount in revenue_transfers:
            if amount.raw <= 0 or recipient.account_type is AccountType.MARS_POOL:
                continue
            self._acct_bucket(recipient).lighterage_income_raw += amount.raw
            nf = self._fleet_or_non_fleet_bucket(recipient, None)
            if nf is not None:
                nf.lighterage_income_raw += amount.raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_ship_purchase(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        cost_raw: int,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if cost_raw > 0 and owner_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(owner_account).capex_ship_purchase_raw += cost_raw
            fb = self._fleet_or_non_fleet_bucket(owner_account, fleet_id)
            if fb is not None:
                fb.capex_ship_purchase_raw += cost_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipbuilding_prepayment(
        self,
        *,
        buyer_account: AccountId,
        target_fleet_id: str | None,
        dockyard_account: AccountId,
        amount_raw: int,
    ) -> None:
        """造船下單全額預付：買方計入 CapEx、船塢業主計入造船營業收入。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if amount_raw > 0:
            if buyer_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(buyer_account).capex_ship_purchase_raw += amount_raw
                fb = self._fleet_or_non_fleet_bucket(buyer_account, target_fleet_id)
                if fb is not None:
                    fb.capex_ship_purchase_raw += amount_raw
            if dockyard_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(dockyard_account).shipbuilding_income_raw += amount_raw
                nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
                if nf is not None:
                    nf.shipbuilding_income_raw += amount_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipyard_direct_material_buy(
        self,
        *,
        city_account: AccountId,
        buyer_account: AccountId,
        trade_amount_raw: int,
        city_cogs_raw: int,
    ) -> None:
        """船塢向本城倉庫直購安全底倉以上實體建材：城市認列銷貨營收／COGS，船塢認列直接原料 COGS。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += trade_amount_raw
        c_b.cogs_raw += city_cogs_raw

        if buyer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(buyer_account).cogs_raw += trade_amount_raw
            nf = self._fleet_or_non_fleet_bucket(buyer_account, None)
            if nf is not None:
                nf.cogs_raw += trade_amount_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_official_procurement_direct_buy(
        self,
        *,
        city_account: AccountId,
        gov_account: AccountId,
        trade_amount_raw: int,
        city_cogs_raw: int,
    ) -> None:
        """官府採辦向產地市場直購過剩現貨：城市認列銷貨營收／COGS，GOV 認列非營業支出。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += trade_amount_raw
        c_b.cogs_raw += city_cogs_raw

        if gov_account.account_type is not AccountType.MARS_POOL:
            g_b = (
                self._gov_buckets.get(gov_account.entity_id)
                if gov_account.account_type is AccountType.GOV
                else self._acct_buckets.get(gov_account)
            )
            if g_b is None:
                g_b = self._acct_bucket(gov_account)
            g_b.non_operating_expense_raw += trade_amount_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipbuilding_ordnance_cost(
        self,
        *,
        dockyard_account: AccountId,
        cost_raw: int,
    ) -> None:
        """未啟用軍械於上船台瞬間外包支付火星池：即時認列船塢造船 COGS。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if cost_raw > 0 and dockyard_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(dockyard_account).cogs_raw += cost_raw
            nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
            if nf is not None:
                nf.cogs_raw += cost_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipbuilding_margin_split(
        self,
        *,
        dockyard_account: AccountId,
        recipient_account: AccountId,
        amount_raw: int,
    ) -> None:
        """完工交船後若設有城市／政權／火星池造船淨利分帳，同步移轉造船收入歸屬。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if amount_raw > 0:
            if dockyard_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(dockyard_account).shipbuilding_income_raw -= amount_raw
                nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
                if nf is not None:
                    nf.shipbuilding_income_raw -= amount_raw
            if recipient_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(recipient_account).shipbuilding_income_raw += amount_raw
                nf = self._fleet_or_non_fleet_bucket(recipient_account, None)
                if nf is not None:
                    nf.shipbuilding_income_raw += amount_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipbuilding_cancellation(
        self,
        *,
        buyer_account: AccountId,
        capex_fleet_id: str | None,
        dockyard_account: AccountId,
        prepaid_raw: int,
        refund_raw: int,
        sunk_loss_raw: int,
    ) -> None:
        """開工前退單雙邊會計沖銷：船塢減記造船收入 R；買方沖回全部 CapEx P 並認列業外報廢損失 L。"""
        if prepaid_raw != refund_raw + sunk_loss_raw:
            raise ValueError(
                f"Cancellation accounting mismatch: prepaid={prepaid_raw} != "
                f"refund={refund_raw} + sunk={sunk_loss_raw}"
            )
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if refund_raw > 0 and dockyard_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(dockyard_account).shipbuilding_income_raw -= refund_raw
            nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
            if nf is not None:
                nf.shipbuilding_income_raw -= refund_raw

        if buyer_account.account_type is not AccountType.MARS_POOL:
            bb = self._acct_bucket(buyer_account)
            bb.capex_ship_purchase_raw -= prepaid_raw
            bb.non_operating_expense_raw += sunk_loss_raw

            if capex_fleet_id is not None:
                sub_b = self._fleet_buckets.get(capex_fleet_id)
                if sub_b is None:
                    sub_b = self._retired_fleet_buckets.get(buyer_account)
                    if sub_b is None:
                        sub_b = PnLBucket()
                        self._retired_fleet_buckets[buyer_account] = sub_b
            else:
                sub_b = self._fleet_or_non_fleet_bucket(buyer_account, None)
            if sub_b is not None:
                sub_b.capex_ship_purchase_raw -= prepaid_raw
                sub_b.non_operating_expense_raw += sunk_loss_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def reattribute_shipbuilding_capex_to_fleet(
        self,
        *,
        owner_account: AccountId,
        from_fleet_id: str | None,
        to_fleet_id: str,
        amount_raw: int,
    ) -> None:
        """領船成立新船隊或併入不同船隊時，將造船 CapEx 從原暫掛桶無損移轉至實際領船船隊桶。"""
        if amount_raw == 0 or from_fleet_id == to_fleet_id:
            return
        if owner_account.account_type is AccountType.MARS_POOL:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if from_fleet_id is not None:
            src_b = self._fleet_buckets.get(from_fleet_id)
            if src_b is None:
                src_b = self._retired_fleet_buckets.get(owner_account)
        else:
            src_b = self._fleet_or_non_fleet_bucket(owner_account, None)
        dst_b = self._fleet_or_non_fleet_bucket(owner_account, to_fleet_id)
        if src_b is not None and dst_b is not None:
            src_b.capex_ship_purchase_raw -= amount_raw
            dst_b.capex_ship_purchase_raw += amount_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_construction_cash(
        self,
        *,
        owner_account: AccountId,
        cash_cost_raw: int,
        is_housing_construction: bool = False,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if cash_cost_raw > 0 and owner_account.account_type is not AccountType.MARS_POOL:
            ob = self._acct_bucket(owner_account)
            ob.capex_construction_cash_raw += cash_cost_raw
            if owner_account.account_type is AccountType.CITY_LORD:
                if is_housing_construction:
                    ob.capex_housing_raw += cash_cost_raw
                    hb = self._lord_housing_bucket(owner_account)
                    hb.capex_construction_cash_raw += cash_cost_raw
                    hb.capex_housing_raw += cash_cost_raw
                else:
                    ob.capex_workshop_raw += cash_cost_raw
                    wb = self._lord_ws_bucket(owner_account)
                    wb.capex_construction_cash_raw += cash_cost_raw
                    wb.capex_workshop_raw += cash_cost_raw
            nf = self._fleet_or_non_fleet_bucket(owner_account, None)
            if nf is not None:
                nf.capex_construction_cash_raw += cash_cost_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_treasury_tribute(
        self,
        *,
        treasury_account: AccountId,
        gov_account: AccountId,
        amount_raw: int,
    ) -> None:
        if amount_raw <= 0:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0
        self._acct_bucket(treasury_account).non_operating_expense_raw += amount_raw
        self._acct_bucket(gov_account).non_operating_net_raw += amount_raw
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_land_rent_transfer(
        self,
        *,
        payer_account: AccountId,
        recipient_account: AccountId,
        amount_raw: int,
    ) -> None:
        if amount_raw <= 0:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0
        if payer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(payer_account).land_rent_raw += amount_raw
            nf = self._fleet_or_non_fleet_bucket(payer_account, None)
            if nf is not None:
                nf.land_rent_raw += amount_raw
        if recipient_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(recipient_account).land_rent_income_raw += amount_raw
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_property_acquisition(
        self,
        *,
        buyer_account: AccountId,
        seller_account: AccountId,
        amount_raw: int,
    ) -> None:
        """記錄建築產權併購價款：買方計入 CapEx、賣方計入業外處分淨收入，不污染營業純利或營收。"""
        if amount_raw <= 0:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0
        if buyer_account.account_type is not AccountType.MARS_POOL:
            bb = self._acct_bucket(buyer_account)
            bb.capex_property_acquisition_raw += amount_raw
            if buyer_account.account_type in (AccountType.TRADER, AccountType.PLAYER):
                b_nf = self._owner_non_fleet_buckets.get(buyer_account)
                if b_nf is None:
                    b_nf = PnLBucket()
                    self._owner_non_fleet_buckets[buyer_account] = b_nf
                b_nf.capex_property_acquisition_raw += amount_raw
        if seller_account.account_type is not AccountType.MARS_POOL:
            sb = self._acct_bucket(seller_account)
            sb.non_operating_net_raw += amount_raw
            sb.property_disposal_income_raw += amount_raw
            if seller_account.account_type in (AccountType.TRADER, AccountType.PLAYER):
                s_nf = self._owner_non_fleet_buckets.get(seller_account)
                if s_nf is None:
                    s_nf = PnLBucket()
                    self._owner_non_fleet_buckets[seller_account] = s_nf
                s_nf.non_operating_net_raw += amount_raw
                s_nf.property_disposal_income_raw += amount_raw
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_governor_dividend(
        self,
        *,
        treasury_account: AccountId,
        governor_account: AccountId,
        amount_raw: int,
    ) -> None:
        """記錄商首轄港稅租分紅：公庫計業外支出、商首計業外淨收入，維持三大對帳 0 raw 且不污染營業毛利。"""
        if amount_raw <= 0:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0
        if treasury_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(treasury_account).non_operating_expense_raw += amount_raw
        if governor_account.account_type is not AccountType.MARS_POOL:
            gb = self._acct_bucket(governor_account)
            gb.non_operating_net_raw += amount_raw
            gb.governor_dividend_income_raw += amount_raw
            if governor_account.account_type in (AccountType.TRADER, AccountType.PLAYER):
                g_nf = self._owner_non_fleet_buckets.get(governor_account)
                if g_nf is None:
                    g_nf = PnLBucket()
                    self._owner_non_fleet_buckets[governor_account] = g_nf
                g_nf.non_operating_net_raw += amount_raw
                g_nf.governor_dividend_income_raw += amount_raw
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def _ensure_fleet_bucket(self, owner_account: AccountId, fleet_id: str) -> PnLBucket:
        fb = self._fleet_buckets.get(fleet_id)
        if fb is None:
            fb = PnLBucket()
            self._fleet_buckets[fleet_id] = fb
            self._fleet_owners[fleet_id] = owner_account
        return fb

    def record_sailor_recruitment(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        amount_raw: int,
    ) -> None:
        if amount_raw <= 0 or owner_account.account_type is AccountType.MARS_POOL:
            return
        self._acct_bucket(owner_account).sailor_recruitment_raw += amount_raw
        self._ensure_fleet_bucket(owner_account, fleet_id).sailor_recruitment_raw += amount_raw

    def record_armory_warehouse_pull(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        ex_tax_cost_raw: int,
    ) -> None:
        if ex_tax_cost_raw <= 0 or owner_account.account_type is AccountType.MARS_POOL:
            return
        # 商棧轉配發即核銷：庫存減少 ex_tax_cost_raw，OpEx 增加 ex_tax_cost_raw，現金不變 -> cash_delta - expected == 0
        self._acct_bucket(owner_account).armory_supply_raw += ex_tax_cost_raw
        self._ensure_fleet_bucket(owner_account, fleet_id).armory_supply_raw += ex_tax_cost_raw

    def record_armory_market_buy(
        self,
        *,
        buyer_account: AccountId,
        fleet_id: str,
        trade_amount_raw: int,
    ) -> None:
        # mkt.buy_from_city 已透過 record_market_buy 記妥買方 trade_tax 與賣方營收／COGS／稅收；
        # 買方購買 weapons 當場配發即核銷（buyer_warehouse=None，inv_delta=0），故僅補記 OpEx.armory_supply_raw
        if trade_amount_raw <= 0 or buyer_account.account_type is AccountType.MARS_POOL:
            return
        self._acct_bucket(buyer_account).armory_supply_raw += trade_amount_raw
        self._ensure_fleet_bucket(buyer_account, fleet_id).armory_supply_raw += trade_amount_raw

    def record_pirate_ransom(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        ransom_cash_raw: int,
    ) -> None:
        if ransom_cash_raw <= 0 or owner_account.account_type is AccountType.MARS_POOL:
            return
        ob = self._acct_bucket(owner_account)
        fb = self._ensure_fleet_bucket(owner_account, fleet_id)
        ob.pirate_ransom_raw += ransom_cash_raw
        ob.non_operating_expense_raw += ransom_cash_raw
        fb.pirate_ransom_raw += ransom_cash_raw
        fb.non_operating_expense_raw += ransom_cash_raw

    def record_combat_cargo_loss(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        lost_ex_tax_cost_raw: int,
    ) -> None:
        if lost_ex_tax_cost_raw <= 0 or owner_account.account_type is AccountType.MARS_POOL:
            return
        # 貨物減值（inv_delta -= lost_ex_tax_cost_raw），同時計入 non_operating_expense_raw 保持調節 0 誤差
        ob = self._acct_bucket(owner_account)
        fb = self._ensure_fleet_bucket(owner_account, fleet_id)
        ob.combat_cargo_loss_raw += lost_ex_tax_cost_raw
        ob.non_operating_expense_raw += lost_ex_tax_cost_raw
        fb.combat_cargo_loss_raw += lost_ex_tax_cost_raw
        fb.non_operating_expense_raw += lost_ex_tax_cost_raw

    def record_naval_bounty(
        self,
        *,
        gov_account: AccountId,
        recipient_account: AccountId,
        fleet_id: str,
        amount_raw: int,
    ) -> None:
        if amount_raw <= 0:
            return
        if gov_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(gov_account).non_operating_expense_raw += amount_raw
        if recipient_account.account_type is not AccountType.MARS_POOL:
            ob = self._acct_bucket(recipient_account)
            fb = self._ensure_fleet_bucket(recipient_account, fleet_id)
            ob.naval_bounty_income_raw += amount_raw
            ob.non_operating_net_raw += amount_raw
            fb.naval_bounty_income_raw += amount_raw
            fb.non_operating_net_raw += amount_raw

    def retire_fleet_bucket(self, *, owner_account: AccountId, fleet_id: str) -> None:
        fb = self._fleet_buckets.pop(fleet_id, None)
        self._fleet_owners.pop(fleet_id, None)
        if fb is not None:
            ret = self._retired_fleet_buckets.get(owner_account)
            if ret is None:
                ret = PnLBucket()
                self._retired_fleet_buckets[owner_account] = ret
            ret.add_from(fb)

    def record_construction_material_pull(
        self,
        *,
        owner_account: AccountId,
        material_cost_raw: int,
        is_housing_construction: bool = False,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if (
            material_cost_raw > 0
            and owner_account.account_type is not AccountType.MARS_POOL
        ):
            ob = self._acct_bucket(owner_account)
            ob.capex_construction_materials_raw += material_cost_raw
            if owner_account.account_type is AccountType.CITY_LORD:
                if is_housing_construction:
                    ob.capex_housing_raw += material_cost_raw
                    hb = self._lord_housing_bucket(owner_account)
                    hb.capex_construction_materials_raw += material_cost_raw
                    hb.capex_housing_raw += material_cost_raw
                else:
                    ob.capex_workshop_raw += material_cost_raw
                    wb = self._lord_ws_bucket(owner_account)
                    wb.capex_construction_materials_raw += material_cost_raw
                    wb.capex_workshop_raw += material_cost_raw
            nf = self._fleet_or_non_fleet_bucket(owner_account, None)
            if nf is not None:
                nf.capex_construction_materials_raw += material_cost_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_construction_direct_material_buy(
        self,
        *,
        city_account: AccountId,
        buyer_account: AccountId,
        trade_amount_raw: int,
        city_cogs_raw: int,
        is_housing_construction: bool,
    ) -> None:
        """城主／市政向本城倉庫直購安全底倉以上之城建建材：市場認列銷貨／COGS，買方認列城建 CapEx。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += trade_amount_raw
        c_b.cogs_raw += city_cogs_raw

        if (
            trade_amount_raw > 0
            and buyer_account.account_type is not AccountType.MARS_POOL
        ):
            bb = self._acct_bucket(buyer_account)
            bb.capex_construction_materials_raw += trade_amount_raw
            if buyer_account.account_type is AccountType.CITY_LORD:
                if is_housing_construction:
                    bb.capex_housing_raw += trade_amount_raw
                    hb = self._lord_housing_bucket(buyer_account)
                    hb.capex_construction_materials_raw += trade_amount_raw
                    hb.capex_housing_raw += trade_amount_raw
                else:
                    bb.capex_workshop_raw += trade_amount_raw
                    wb = self._lord_ws_bucket(buyer_account)
                    wb.capex_construction_materials_raw += trade_amount_raw
                    wb.capex_workshop_raw += trade_amount_raw
            nf = self._fleet_or_non_fleet_bucket(buyer_account, None)
            if nf is not None:
                nf.capex_construction_materials_raw += trade_amount_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def retire_fleets_for_reorg(
        self,
        *,
        owner_account: AccountId,
        fleet_ids: tuple[str, ...],
    ) -> None:
        """拆／併隊重編時將參與舊隊之累計損益凍結滾入業主 retired_fleets 歸檔桶並歸零重算。

        注意：原地動態擴編（add_ship_to_fleet）絕對不可呼叫此方法，以完整保留長期損益追蹤。
        """
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        retired = self._retired_fleet_buckets.get(owner_account)
        if retired is None:
            retired = PnLBucket()
            self._retired_fleet_buckets[owner_account] = retired

        for fid in fleet_ids:
            fb = self._fleet_buckets.pop(fid, None)
            self._fleet_owners.pop(fid, None)
            if fb is not None:
                retired.add_from(fb)

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_city_daily_settlement(
        self,
        *,
        city_id: str,
        city_account: AccountId,
        settlement: SettlementReport,
        locked_market_prices: Mapping[str, Fraction],
    ) -> None:
        """彙總單城每日結算（居民銷貨營收/COGS、租金、工坊實付工資現金 OpEx 與選項 6.2 B 群組管理損益）。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        acct_buckets = self._account_buckets
        city_buckets = self._city_buckets
        trader_buckets = self._trader_buckets
        non_fleet_buckets = self._owner_non_fleet_buckets

        # 1. 居民消費現金營收與不含稅／工資會計 COGS（O(1) 讀取已彙總值；手動建構之舊版 Report 回退逐筆加總）
        res_rev_raw = settlement.total_resident_payment_raw
        res_cogs_raw = settlement.total_resident_accounting_cogs_raw
        if res_rev_raw == 0 and res_cogs_raw == 0 and settlement.resident_records:
            for rec in settlement.resident_records:
                res_rev_raw += rec.payment.raw
                res_cogs_raw += rec.accounting_cogs_raw

        city_type = city_account.account_type
        c_b = (
            city_buckets.get(city_account.entity_id)
            if city_type is AccountType.CITY
            else acct_buckets.get(city_account)
        )
        if c_b is None:
            c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += res_rev_raw
        c_b.cogs_raw += res_cogs_raw

        # 2. 住宅租金收入
        city_is_non_trader = city_type is not AccountType.TRADER and city_type is not AccountType.PLAYER
        for rent_acct, rent_money in settlement.rent_payments:
            r_raw = rent_money.raw
            if r_raw > 0:
                if rent_acct is city_account and city_is_non_trader:
                    c_b.rent_income_raw += r_raw
                else:
                    r_at = rent_acct.account_type
                    if r_at is not AccountType.MARS_POOL:
                        r_b = (
                            trader_buckets.get(rent_acct.entity_id)
                            if r_at is AccountType.TRADER
                            else (
                                city_buckets.get(rent_acct.entity_id)
                                if r_at is AccountType.CITY
                                else acct_buckets.get(rent_acct)
                            )
                        )
                        if r_b is None:
                            r_b = self._acct_bucket(rent_acct)
                        r_b.rent_income_raw += r_raw
                        if r_at is AccountType.CITY_LORD:
                            self._lord_housing_bucket(rent_acct).rent_income_raw += r_raw
                        elif r_at is AccountType.TRADER or r_at is AccountType.PLAYER:
                            nf = non_fleet_buckets.get(rent_acct)
                            if nf is None:
                                nf = PnLBucket()
                                non_fleet_buckets[rent_acct] = nf
                            nf.rent_income_raw += r_raw

        # 2b. 三圈住宅租金與床日統計（CITY_LORD 收租分部與地段 ROI）
        counted_owner_zones: set[tuple[AccountId, str]] = set()
        if settlement.housing_rent_by_owner_zone_raw:
            for (
                h_owner,
                z_ring,
                z_rent_raw,
                bldg_cnt,
                bldg_beds,
            ) in settlement.housing_rent_by_owner_zone_raw:
                if h_owner.account_type is AccountType.CITY_LORD:
                    counted_owner_zones.add((h_owner, z_ring))
                    hz = self._housing_zone_stats.get(z_ring)
                    if hz is None:
                        hz = _HousingZoneStats()
                        self._housing_zone_stats[z_ring] = hz
                    hz.rent_raw += z_rent_raw
                    hz.building_days += bldg_cnt
                    hz.bed_days += bldg_beds
                    ch = self._city_housing_stats.get(city_id)
                    if ch is None:
                        ch = _HousingZoneStats()
                        self._city_housing_stats[city_id] = ch
                    ch.rent_raw += z_rent_raw
                    ch.building_days += bldg_cnt
                    ch.bed_days += bldg_beds

        # 2c. 方案 A 每日定額地租（LAND_RENT）
        if settlement.land_rent_records:
            for lr_rec in settlement.land_rent_records:
                h_tot = lr_rec.housing_land_rent_raw
                w_tot = lr_rec.workshop_land_rent_raw
                tot_lr = h_tot + w_tot
                if tot_lr > 0:
                    recp = lr_rec.recipient_account
                    if recp.account_type is not AccountType.MARS_POOL:
                        recp_b = (
                            self._city_treasury_buckets.get(recp.entity_id)
                            if recp.account_type is AccountType.CITY_TREASURY
                            else acct_buckets.get(recp)
                        )
                        if recp_b is None:
                            recp_b = self._acct_bucket(recp)
                        recp_b.land_rent_income_raw += tot_lr
                    lr_owner = lr_rec.owner_account
                    lr_ot = lr_owner.account_type
                    if lr_ot is not AccountType.MARS_POOL:
                        lo_b = (
                            trader_buckets.get(lr_owner.entity_id)
                            if lr_ot is AccountType.TRADER
                            else acct_buckets.get(lr_owner)
                        )
                        if lo_b is None:
                            lo_b = self._acct_bucket(lr_owner)
                        lo_b.land_rent_raw += tot_lr
                        if lr_ot is AccountType.TRADER or lr_ot is AccountType.PLAYER:
                            nf = non_fleet_buckets.get(lr_owner)
                            if nf is None:
                                nf = PnLBucket()
                                non_fleet_buckets[lr_owner] = nf
                            nf.land_rent_raw += tot_lr
                if lr_rec.owner_account.account_type is AccountType.CITY_LORD:
                    if h_tot > 0:
                        self._lord_housing_bucket(lr_rec.owner_account).land_rent_raw += h_tot
                    if w_tot > 0:
                        self._lord_ws_bucket(lr_rec.owner_account).land_rent_raw += w_tot
                    for z_ring, z_lr_raw, b_cnt, b_beds in lr_rec.housing_land_rent_by_zone_raw:
                        hz = self._housing_zone_stats.get(z_ring)
                        if hz is None:
                            hz = _HousingZoneStats()
                            self._housing_zone_stats[z_ring] = hz
                        hz.land_rent_raw += z_lr_raw
                        ch = self._city_housing_stats.get(city_id)
                        if ch is None:
                            ch = _HousingZoneStats()
                            self._city_housing_stats[city_id] = ch
                        ch.land_rent_raw += z_lr_raw
                        if (lr_rec.owner_account, z_ring) not in counted_owner_zones:
                            hz.building_days += b_cnt
                            hz.bed_days += b_beds
                            ch.building_days += b_cnt
                            ch.bed_days += b_beds
                    for t_lvl, t_lr_raw, _ in lr_rec.workshop_land_rent_by_tier_raw:
                        ts = self._workshop_tier_stats.get(t_lvl)
                        if ts is None:
                            ts = _WorkshopTierStats()
                            self._workshop_tier_stats[t_lvl] = ts
                        ts.bucket.land_rent_raw += t_lr_raw

        # 3. 工坊實付現金工資 (OpEx.workshop_wages) ＋ 市場買賣現金損益 ＋ 群組管理損益
        gs_summaries = settlement.workshop_group_summaries
        ws_records = settlement.workshop_records
        if gs_summaries or ws_records:
            city_grp_cache = self._city_default_ws_groups.get(city_id)
            if city_grp_cache is None:
                city_grp_cache = {}
                self._city_default_ws_groups[city_id] = city_grp_cache
            ws_group_buckets = self._workshop_group_buckets
            city_wages_raw = 0
            other_wages: dict[AccountId, int] | None = None
            other_cap_lr: dict[AccountId, int] | None = None
            other_groups: dict[tuple[AccountId, str], WorkshopGroupPnLBucket] | None = (
                None
            )

            if gs_summaries:
                for gs in gs_summaries:
                    ws_owner = gs.owner_account
                    w_paid = gs.wages_paid_raw
                    cap_w = gs.capitalized_wages_raw
                    cap_lr = gs.capitalized_land_rent_raw
                    period_w_paid = w_paid - cap_w
                    recipe_id = gs.recipe_id or gs.output_good_id

                    if ws_owner is city_account or ws_owner == city_account:
                        if period_w_paid != 0:
                            city_wages_raw += period_w_paid
                        gb = city_grp_cache.get(recipe_id)
                        if gb is None:
                            gb_key = (city_account, city_id, recipe_id)
                            gb = ws_group_buckets.get(gb_key)
                            if gb is None:
                                gb = WorkshopGroupPnLBucket(
                                    owner_account=city_account,
                                    city_id=city_id,
                                    recipe_id=recipe_id,
                                    output_good_id=gs.output_good_id,
                                )
                                ws_group_buckets[gb_key] = gb
                            city_grp_cache[recipe_id] = gb
                    else:
                        if period_w_paid != 0:
                            if other_wages is None:
                                other_wages = {ws_owner: period_w_paid}
                            else:
                                other_wages[ws_owner] = (
                                    other_wages.get(ws_owner, 0) + period_w_paid
                                )
                        if cap_lr > 0:
                            if other_cap_lr is None:
                                other_cap_lr = {ws_owner: cap_lr}
                            else:
                                other_cap_lr[ws_owner] = (
                                    other_cap_lr.get(ws_owner, 0) + cap_lr
                                )
                        og_key = (ws_owner, recipe_id)
                        gb = (
                            other_groups.get(og_key)
                            if other_groups is not None
                            else None
                        )
                        if gb is None:
                            gb_key = (ws_owner, city_id, recipe_id)
                            gb = ws_group_buckets.get(gb_key)
                            if gb is None:
                                gb = WorkshopGroupPnLBucket(
                                    owner_account=ws_owner,
                                    city_id=city_id,
                                    recipe_id=recipe_id,
                                    output_good_id=gs.output_good_id,
                                )
                                ws_group_buckets[gb_key] = gb
                            if other_groups is None:
                                other_groups = {og_key: gb}
                            else:
                                other_groups[og_key] = gb

                    out_raw = gs.output_qty_raw
                    gb.wages_paid_raw += w_paid
                    if gs.workshop_land_rent_raw > 0:
                        gb.land_rent_raw += gs.workshop_land_rent_raw
                    gb.workshop_days += gs.workshop_days
                    if gs.producing_days > 0:
                        gb.producing_days += gs.producing_days
                    if out_raw > 0:
                        gb.output_qty_raw += out_raw
                    gb.locked_worker_days += gs.locked_worker_days
                    gb.max_worker_days += gs.max_worker_days

                    if gs.market_settled:
                        mkt_in = gs.market_input_cost_raw
                        mkt_out = gs.market_output_revenue_raw
                        city_cogs = gs.city_warehouse_input_cogs_raw
                        if mkt_in > 0:
                            c_b.sales_revenue_raw += mkt_in
                        if city_cogs > 0:
                            c_b.cogs_raw += city_cogs
                        if (mkt_out > 0 or mkt_in > 0) and ws_owner.account_type is not AccountType.MARS_POOL:
                            ws_b = (
                                trader_buckets.get(ws_owner.entity_id)
                                if ws_owner.account_type is AccountType.TRADER
                                else acct_buckets.get(ws_owner)
                            )
                            if ws_b is None:
                                ws_b = self._acct_bucket(ws_owner)
                            ws_b.sales_revenue_raw += mkt_out
                            ws_b.cogs_raw += mkt_in
                            if ws_owner.account_type in (
                                AccountType.TRADER,
                                AccountType.PLAYER,
                            ):
                                nf = non_fleet_buckets.get(ws_owner)
                                if nf is None:
                                    nf = PnLBucket()
                                    non_fleet_buckets[ws_owner] = nf
                                nf.sales_revenue_raw += mkt_out
                                nf.cogs_raw += mkt_in
                        gb.internal_output_value_raw += mkt_out
                        gb.internal_input_cost_raw += mkt_in
                    else:
                        if out_raw > 0:
                            gb._day_out_raw += out_raw
                        inputs_raw = gs.inputs_consumed_raw
                        if inputs_raw:
                            day_in = gb._day_in_raw
                            if day_in is None:
                                day_in = {}
                                gb._day_in_raw = day_in
                            for inp_gid, iq_raw in inputs_raw:
                                if iq_raw > 0:
                                    day_in[inp_gid] = day_in.get(inp_gid, 0) + iq_raw

                    if ws_owner.account_type is AccountType.CITY_LORD:
                        lwb = self._lord_ws_bucket(ws_owner)
                        ts = self._workshop_tier_stats.get(gs.tier)
                        if ts is None:
                            ts = _WorkshopTierStats()
                            self._workshop_tier_stats[gs.tier] = ts
                        if gs.market_settled:
                            lwb.sales_revenue_raw += gs.market_output_revenue_raw
                            lwb.cogs_raw += gs.market_input_cost_raw
                            ts.bucket.sales_revenue_raw += gs.market_output_revenue_raw
                            ts.bucket.cogs_raw += gs.market_input_cost_raw
                        if w_paid > 0:
                            lwb.workshop_wages_raw += w_paid
                            ts.bucket.workshop_wages_raw += w_paid
                        ts.workshop_days += gs.workshop_days
            else:
                for ws_rec in ws_records:
                    rec_owner = ws_rec.owner_account
                    w_paid = ws_rec.wages_paid.raw
                    cap_w = ws_rec.capitalized_wages_raw
                    cap_lr = ws_rec.capitalized_land_rent_raw
                    period_w_paid = w_paid - cap_w
                    recipe_id = ws_rec.recipe_id or ws_rec.output_good_id

                    if (
                        rec_owner is city_account
                        or rec_owner is None
                        or rec_owner == city_account
                    ):
                        eff_owner = city_account
                        if period_w_paid != 0:
                            city_wages_raw += period_w_paid
                        gb = city_grp_cache.get(recipe_id)
                        if gb is None:
                            gb_key = (city_account, city_id, recipe_id)
                            gb = ws_group_buckets.get(gb_key)
                            if gb is None:
                                gb = WorkshopGroupPnLBucket(
                                    owner_account=city_account,
                                    city_id=city_id,
                                    recipe_id=recipe_id,
                                    output_good_id=ws_rec.output_good_id,
                                )
                                ws_group_buckets[gb_key] = gb
                            city_grp_cache[recipe_id] = gb
                    else:
                        eff_owner = rec_owner
                        if period_w_paid != 0:
                            if other_wages is None:
                                other_wages = {rec_owner: period_w_paid}
                            else:
                                other_wages[rec_owner] = (
                                    other_wages.get(rec_owner, 0) + period_w_paid
                                )
                        if cap_lr > 0:
                            if other_cap_lr is None:
                                other_cap_lr = {rec_owner: cap_lr}
                            else:
                                other_cap_lr[rec_owner] = (
                                    other_cap_lr.get(rec_owner, 0) + cap_lr
                                )
                        og_key = (rec_owner, recipe_id)
                        gb = (
                            other_groups.get(og_key)
                            if other_groups is not None
                            else None
                        )
                        if gb is None:
                            gb_key = (rec_owner, city_id, recipe_id)
                            gb = ws_group_buckets.get(gb_key)
                            if gb is None:
                                gb = WorkshopGroupPnLBucket(
                                    owner_account=rec_owner,
                                    city_id=city_id,
                                    recipe_id=recipe_id,
                                    output_good_id=ws_rec.output_good_id,
                                )
                                ws_group_buckets[gb_key] = gb
                            if other_groups is None:
                                other_groups = {og_key: gb}
                            else:
                                other_groups[og_key] = gb

                    out_raw = ws_rec.output_quantity.raw
                    gb.wages_paid_raw += w_paid
                    if ws_rec.workshop_land_rent_raw > 0:
                        gb.land_rent_raw += ws_rec.workshop_land_rent_raw
                    gb.workshop_days += 1
                    if out_raw > 0:
                        gb.producing_days += 1
                        gb.output_qty_raw += out_raw
                    gb.locked_worker_days += ws_rec.locked_workers
                    gb.max_worker_days += ws_rec.max_workers

                    if ws_rec.market_settled:
                        mkt_in = ws_rec.market_input_cost_raw
                        mkt_out = ws_rec.market_output_revenue_raw
                        city_cogs = ws_rec.city_warehouse_input_cogs_raw
                        if mkt_in > 0:
                            c_b.sales_revenue_raw += mkt_in
                        if city_cogs > 0:
                            c_b.cogs_raw += city_cogs
                        if (mkt_out > 0 or mkt_in > 0) and eff_owner.account_type is not AccountType.MARS_POOL:
                            ws_b = (
                                trader_buckets.get(eff_owner.entity_id)
                                if eff_owner.account_type is AccountType.TRADER
                                else acct_buckets.get(eff_owner)
                            )
                            if ws_b is None:
                                ws_b = self._acct_bucket(eff_owner)
                            ws_b.sales_revenue_raw += mkt_out
                            ws_b.cogs_raw += mkt_in
                            if eff_owner.account_type in (
                                AccountType.TRADER,
                                AccountType.PLAYER,
                            ):
                                nf = non_fleet_buckets.get(eff_owner)
                                if nf is None:
                                    nf = PnLBucket()
                                    non_fleet_buckets[eff_owner] = nf
                                nf.sales_revenue_raw += mkt_out
                                nf.cogs_raw += mkt_in
                        gb.internal_output_value_raw += mkt_out
                        gb.internal_input_cost_raw += mkt_in
                    else:
                        if out_raw > 0:
                            gb._day_out_raw += out_raw
                        inputs = ws_rec.inputs_consumed
                        if inputs:
                            day_in = gb._day_in_raw
                            if day_in is None:
                                day_in = {}
                                gb._day_in_raw = day_in
                            for inp_gid, inp_qty in inputs:
                                iq_raw = inp_qty.raw
                                if iq_raw > 0:
                                    day_in[inp_gid] = day_in.get(inp_gid, 0) + iq_raw

                    if eff_owner.account_type is AccountType.CITY_LORD:
                        lwb = self._lord_ws_bucket(eff_owner)
                        ts = self._workshop_tier_stats.get(ws_rec.tier)
                        if ts is None:
                            ts = _WorkshopTierStats()
                            self._workshop_tier_stats[ws_rec.tier] = ts
                        if ws_rec.market_settled:
                            lwb.sales_revenue_raw += ws_rec.market_output_revenue_raw
                            lwb.cogs_raw += ws_rec.market_input_cost_raw
                            ts.bucket.sales_revenue_raw += ws_rec.market_output_revenue_raw
                            ts.bucket.cogs_raw += ws_rec.market_input_cost_raw
                        if w_paid > 0:
                            lwb.workshop_wages_raw += w_paid
                            ts.bucket.workshop_wages_raw += w_paid
                        ts.workshop_days += 1

            if city_wages_raw != 0:
                c_b.workshop_wages_raw += city_wages_raw
            if other_wages is not None:
                for ws_owner, w_raw in other_wages.items():
                    w_at = ws_owner.account_type
                    if w_at is not AccountType.MARS_POOL:
                        o_b = (
                            trader_buckets.get(ws_owner.entity_id)
                            if w_at is AccountType.TRADER
                            else acct_buckets.get(ws_owner)
                        )
                        if o_b is None:
                            o_b = self._acct_bucket(ws_owner)
                        o_b.workshop_wages_raw += w_raw
                        if w_at is AccountType.TRADER or w_at is AccountType.PLAYER:
                            nf = non_fleet_buckets.get(ws_owner)
                            if nf is None:
                                nf = PnLBucket()
                                non_fleet_buckets[ws_owner] = nf
                            nf.workshop_wages_raw += w_raw
            if other_cap_lr is not None:
                for ws_owner, cap_lr_raw in other_cap_lr.items():
                    lr_at = ws_owner.account_type
                    if lr_at is not AccountType.MARS_POOL:
                        o_b = (
                            trader_buckets.get(ws_owner.entity_id)
                            if lr_at is AccountType.TRADER
                            else acct_buckets.get(ws_owner)
                        )
                        if o_b is None:
                            o_b = self._acct_bucket(ws_owner)
                        o_b.land_rent_raw -= cap_lr_raw
                        if lr_at is AccountType.TRADER or lr_at is AccountType.PLAYER:
                            nf = non_fleet_buckets.get(ws_owner)
                            if nf is None:
                                nf = PnLBucket()
                                non_fleet_buckets[ws_owner] = nf
                            nf.land_rent_raw -= cap_lr_raw

            # 僅針對今日實際有營運／用料的少量群組做一次當日鎖定市價整數轉移評價
            m_scale = self._money_scale
            q_scale = self._qty_scale
            for gb in city_grp_cache.values():
                d_out = gb._day_out_raw
                if d_out > 0:
                    px = locked_market_prices.get(gb.output_good_id)
                    if px is not None:
                        gb.internal_output_value_raw += (
                            d_out * px.numerator * m_scale
                        ) // (px.denominator * q_scale)
                    gb._day_out_raw = 0
                day_in = gb._day_in_raw
                if day_in:
                    for inp_gid, inp_qty_raw in day_in.items():
                        px = locked_market_prices.get(inp_gid)
                        if px is not None:
                            gb.internal_input_cost_raw += (
                                inp_qty_raw * px.numerator * m_scale
                            ) // (px.denominator * q_scale)
                    day_in.clear()
            if other_groups is not None:
                for gb in other_groups.values():
                    d_out = gb._day_out_raw
                    if d_out > 0:
                        px = locked_market_prices.get(gb.output_good_id)
                        if px is not None:
                            gb.internal_output_value_raw += (
                                d_out * px.numerator * m_scale
                            ) // (px.denominator * q_scale)
                        gb._day_out_raw = 0
                    day_in = gb._day_in_raw
                    if day_in:
                        for inp_gid, inp_qty_raw in day_in.items():
                            px = locked_market_prices.get(inp_gid)
                            if px is not None:
                                gb.internal_input_cost_raw += (
                                    inp_qty_raw * px.numerator * m_scale
                                ) // (px.denominator * q_scale)
                        day_in.clear()

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_crew_wages(
        self, crew_payments: tuple[CrewWagePaymentRecord, ...]
    ) -> None:
        """日終彙總船員日薪至業主與各船隊利潤中心。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        acct_buckets = self._account_buckets
        trader_buckets = self._trader_buckets
        fleet_buckets = self._fleet_buckets
        for rec in crew_payments:
            amt_raw = rec.amount.raw
            if amt_raw <= 0:
                continue
            owner = rec.owner_account
            owner_type = owner.account_type
            if owner_type is not AccountType.MARS_POOL:
                ob = (
                    trader_buckets.get(owner.entity_id)
                    if owner_type is AccountType.TRADER
                    else acct_buckets.get(owner)
                )
                if ob is None:
                    ob = self._acct_bucket(owner)
                ob.crew_wages_raw += amt_raw
                fid = rec.fleet_id
                fb = fleet_buckets.get(fid)
                if fb is None:
                    fb = PnLBucket()
                    fleet_buckets[fid] = fb
                    self._fleet_owners[fid] = owner
                fb.crew_wages_raw += amt_raw

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_daily_fleet_capital(self, world: MultiCityWorld) -> None:
        """日終累計現役散商船隊平均投資船價資本日數（供三賽道年化報酬率分母使用）。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        m_scale = self._money_scale
        day_cap_raw = 0
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            for sh in fl.ships:
                day_cap_raw += Money.from_fraction(
                    sh.ship_type.effective_reference_price,
                    m_scale,
                    rounding=MoneyRounding.CITY_PAYS,
                ).raw
        self._trader_fleet_cap_days_raw += day_cap_raw
        self._sim_days_recorded += 1

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def verify_cash_reconciliation(
        self, world: MultiCityWorld
    ) -> AccountingCashReconciliationReport:
        """驗算所有非火星帳戶 `現金淨變動 == 營業純利 - 對帳存貨淨變動 - CapEx + 業外淨收支 - 業外損失`。"""
        cur_inv_by_acct = _inventory_value_by_account(world)
        records: list[AccountCashReconciliationRecord] = []
        max_abs_diff = 0

        for acct in world.ledger.list_accounts():
            if acct.account_type is AccountType.MARS_POOL:
                continue
            b = self._account_buckets.get(acct)
            if b is None:
                b = PnLBucket()
            cash_delta_raw = (
                world.ledger.balance_of(acct).raw
                - world.ledger.initial_balance_of(acct).raw
            )
            inv_delta_raw = cur_inv_by_acct.get(acct, 0) - self._initial_inventory_raw.get(
                acct, 0
            )
            op_net_raw = b.operating_net_profit_raw
            capex_raw = b.total_capex_raw
            non_op_raw = b.non_operating_net_raw
            non_op_exp_raw = b.non_operating_expense_raw
            expected_cash_delta_raw = (
                op_net_raw - inv_delta_raw - capex_raw + non_op_raw - non_op_exp_raw
            )
            diff_raw = cash_delta_raw - expected_cash_delta_raw
            abs_diff = abs(diff_raw)
            if abs_diff > max_abs_diff:
                max_abs_diff = abs_diff
            records.append(
                AccountCashReconciliationRecord(
                    account=acct,
                    cash_delta_raw=cash_delta_raw,
                    inventory_delta_raw=inv_delta_raw,
                    operating_net_profit_raw=op_net_raw,
                    capex_raw=capex_raw,
                    non_operating_net_raw=non_op_raw,
                    expected_cash_delta_raw=expected_cash_delta_raw,
                    diff_raw=diff_raw,
                    non_operating_expense_raw=non_op_exp_raw,
                )
            )

        return AccountingCashReconciliationReport(
            records=tuple(records),
            max_abs_diff_raw=max_abs_diff,
        )

    def verify_fleet_to_owner_reconciliation(
        self, world: MultiCityWorld
    ) -> FleetToOwnerReconciliationReport:
        """驗算所有 TRADER／PLAYER 業主之現役船隊＋已結清桶＋非船隊桶與大錢包總帳 0 誤差對齊。"""
        active_by_owner: dict[AccountId, PnLBucket] = {}
        for fl in world.fleet_registry.list_fleets():
            fb = self._fleet_buckets.get(fl.fleet_id)
            if fb is None:
                continue
            agg = active_by_owner.get(fl.owner_account)
            if agg is None:
                agg = PnLBucket()
                active_by_owner[fl.owner_account] = agg
            agg.add_from(fb)

        owners: set[AccountId] = set()
        for acct in world.ledger.list_accounts():
            if acct.account_type in (AccountType.TRADER, AccountType.PLAYER):
                owners.add(acct)
        owners.update(active_by_owner.keys())
        owners.update(self._retired_fleet_buckets.keys())
        owners.update(self._owner_non_fleet_buckets.keys())

        records: list[FleetToOwnerReconciliationRecord] = []
        max_abs_diff = 0
        for owner in sorted(owners):
            owner_total = self._account_buckets.get(owner, PnLBucket())
            recon = PnLBucket()
            if owner in active_by_owner:
                recon.add_from(active_by_owner[owner])
            if owner in self._retired_fleet_buckets:
                recon.add_from(self._retired_fleet_buckets[owner])
            if owner in self._owner_non_fleet_buckets:
                recon.add_from(self._owner_non_fleet_buckets[owner])

            rev_diff = owner_total.total_revenue_raw - recon.total_revenue_raw
            cogs_diff = owner_total.cogs_raw - recon.cogs_raw
            opex_diff = owner_total.total_opex_raw - recon.total_opex_raw
            net_diff = (
                owner_total.operating_net_profit_raw - recon.operating_net_profit_raw
            )
            capex_diff = owner_total.total_capex_raw - recon.total_capex_raw
            non_op_exp_diff = (
                owner_total.non_operating_expense_raw - recon.non_operating_expense_raw
            )
            rec_max = max(
                abs(rev_diff),
                abs(cogs_diff),
                abs(opex_diff),
                abs(net_diff),
                abs(capex_diff),
                abs(non_op_exp_diff),
            )
            if rec_max > max_abs_diff:
                max_abs_diff = rec_max
            records.append(
                FleetToOwnerReconciliationRecord(
                    owner_account=owner,
                    revenue_diff_raw=rev_diff,
                    cogs_diff_raw=cogs_diff,
                    opex_diff_raw=opex_diff,
                    net_profit_diff_raw=net_diff,
                    capex_diff_raw=capex_diff,
                    max_abs_diff_raw=rec_max,
                    non_operating_expense_diff_raw=non_op_exp_diff,
                )
            )

        return FleetToOwnerReconciliationReport(
            records=tuple(records),
            max_abs_diff_raw=max_abs_diff,
        )

    def verify_city_lord_division_reconciliation(
        self, world: MultiCityWorld
    ) -> CityLordDivisionReconciliationReport:
        """驗算所有獨立城主 CITY_LORD 之工坊實業分部＋住宅收租分部與城主總帳 0 誤差對齊。"""
        owners: set[AccountId] = {
            acct
            for acct in world.ledger.list_accounts()
            if acct.account_type is AccountType.CITY_LORD
        }
        owners.update(self._city_lord_workshop_buckets.keys())
        owners.update(self._city_lord_housing_buckets.keys())

        records: list[CityLordDivisionReconciliationRecord] = []
        max_abs_diff = 0
        for owner in sorted(owners):
            owner_total = self._account_buckets.get(owner, PnLBucket())
            recon = PnLBucket()
            ws_b = self._city_lord_workshop_buckets.get(owner)
            if ws_b is not None:
                recon.add_from(ws_b)
            h_b = self._city_lord_housing_buckets.get(owner)
            if h_b is not None:
                recon.add_from(h_b)

            rev_diff = owner_total.total_revenue_raw - recon.total_revenue_raw
            cogs_diff = owner_total.cogs_raw - recon.cogs_raw
            opex_diff = owner_total.total_opex_raw - recon.total_opex_raw
            net_diff = (
                owner_total.operating_net_profit_raw - recon.operating_net_profit_raw
            )
            capex_diff = owner_total.total_capex_raw - recon.total_capex_raw
            capex_h_diff = owner_total.capex_housing_raw - recon.capex_housing_raw
            capex_ws_diff = owner_total.capex_workshop_raw - recon.capex_workshop_raw
            rec_max = max(
                abs(rev_diff),
                abs(cogs_diff),
                abs(opex_diff),
                abs(net_diff),
                abs(capex_diff),
                abs(capex_h_diff),
                abs(capex_ws_diff),
            )
            if rec_max > max_abs_diff:
                max_abs_diff = rec_max
            records.append(
                CityLordDivisionReconciliationRecord(
                    owner_account=owner,
                    revenue_diff_raw=rev_diff,
                    cogs_diff_raw=cogs_diff,
                    opex_diff_raw=opex_diff,
                    net_profit_diff_raw=net_diff,
                    capex_diff_raw=capex_diff,
                    capex_housing_diff_raw=capex_h_diff,
                    capex_workshop_diff_raw=capex_ws_diff,
                    max_abs_diff_raw=rec_max,
                )
            )
        return CityLordDivisionReconciliationReport(
            records=tuple(records),
            max_abs_diff_raw=max_abs_diff,
        )

    def export_summary_dict(
        self,
        world: MultiCityWorld,
        *,
        trader_archetypes: Mapping[str, Enum | str] | None = None,
        ship_type_names: Mapping[str, str] | None = None,
        fleet_mandate_roles: Mapping[str, Enum | str] | None = None,
    ) -> dict[str, Any]:
        """匯出結構化會計損益與對帳摘要（供診斷腳本、長跑里程碑與 acceptance_scorecard 使用）。"""
        m_scale = self._money_scale
        q_scale = self._qty_scale
        cash_recon = self.verify_cash_reconciliation(world)
        fleet_recon = self.verify_fleet_to_owner_reconciliation(world)

        def _unwrap_enum(raw_val: Enum | str | None, default: str) -> str:
            if raw_val is None:
                return default
            return raw_val.value if isinstance(raw_val, Enum) else str(raw_val)

        # 1. 22 商（總計＋按三大流派）會計損益
        traders_total = PnLBucket()
        by_archetype: dict[str, PnLBucket] = {}
        trader_accounts = [
            acct
            for acct in world.ledger.list_accounts()
            if acct.account_type is AccountType.TRADER
        ]
        for acct in trader_accounts:
            b = self._account_buckets.get(acct, PnLBucket())
            traders_total.add_from(b)
            arch_val = (
                _unwrap_enum(trader_archetypes.get(acct.entity_id), "unknown")
                if trader_archetypes is not None
                else "unknown"
            )
            arch_b = by_archetype.get(arch_val)
            if arch_b is None:
                arch_b = PnLBucket()
                by_archetype[arch_val] = arch_b
            arch_b.add_from(b)

        # 2. 城市市場結算池、獨立城主、市政金庫、GOV、船塢、駁船與玩家帳戶彙總
        city_total = PnLBucket()
        city_lord_total = PnLBucket()
        city_treasury_total = PnLBucket()
        gov_total = PnLBucket()
        dockyard_total = PnLBucket()
        lighterage_total = PnLBucket()
        player_total = PnLBucket()
        city_count = 0
        city_lord_count = 0
        city_treasury_count = 0
        player_count = 0
        city_lord_accts: list[AccountId] = []
        city_treasury_accts: dict[str, AccountId] = {}
        for acct in world.ledger.list_accounts():
            if acct.account_type is AccountType.MARS_POOL:
                continue
            b = self._account_buckets.get(acct, PnLBucket())
            if acct.account_type is AccountType.CITY:
                city_total.add_from(b)
                city_count += 1
            elif acct.account_type is AccountType.CITY_LORD:
                city_lord_total.add_from(b)
                city_lord_count += 1
                city_lord_accts.append(acct)
            elif acct.account_type is AccountType.CITY_TREASURY:
                city_treasury_total.add_from(b)
                city_treasury_count += 1
                city_treasury_accts[acct.entity_id] = acct
            elif acct.account_type is AccountType.GOV:
                gov_total.add_from(b)
            elif acct.account_type is AccountType.DOCKYARD:
                dockyard_total.add_from(b)
            elif acct.account_type is AccountType.LIGHTERAGE:
                lighterage_total.add_from(b)
            elif acct.account_type is AccountType.PLAYER:
                player_total.add_from(b)
                player_count += 1

        # 3. 現役船隊利潤中心績效分佈＋依主船型彙總＋前／後 5 名明細＋已結清歸檔桶
        active_trader_fleets = [
            fl
            for fl in world.fleet_registry.list_fleets()
            if fl.owner_account.account_type is AccountType.TRADER
        ]
        fleet_gm_pcts: list[float] = []
        fleet_nm_pcts: list[float] = []
        positive_net_fleets = 0
        by_type_acc: dict[str, dict[str, Any]] = {}
        top_candidates: list[
            tuple[Fraction, int, str, dict[str, Any]]
        ] = []
        bottom_candidates: list[
            tuple[int, Fraction, int, str, dict[str, Any]]
        ] = []

        for fl in active_trader_fleets:
            fb = self._fleet_buckets.get(fl.fleet_id, PnLBucket())
            if fb.operating_net_profit_raw > 0:
                positive_net_fleets += 1
            gm_r = fb.gross_margin_ratio()
            nm_r = fb.operating_net_margin_ratio()
            if gm_r is not None:
                fleet_gm_pcts.append(float(gm_r * PERCENT_MULTIPLIER))
            if nm_r is not None:
                fleet_nm_pcts.append(float(nm_r * PERCENT_MULTIPLIER))

            ship_counts: dict[str, int] = {}
            ship_first_idx: dict[str, int] = {}
            for idx_sh, sh in enumerate(fl.ships):
                st_id = sh.ship_type.ship_type_id
                if st_id not in ship_first_idx:
                    ship_first_idx[st_id] = idx_sh
                ship_counts[st_id] = ship_counts.get(st_id, 0) + 1
            primary_st_id = (
                max(ship_counts.keys(), key=lambda k: ship_counts[k])
                if ship_counts
                else "unknown"
            )
            primary_st_name = (
                ship_type_names.get(primary_st_id, primary_st_id)
                if ship_type_names is not None
                else primary_st_id
            )

            t_acc = by_type_acc.get(primary_st_id)
            if t_acc is None:
                t_acc = {
                    "ship_type_id": primary_st_id,
                    "name_zh_tw": primary_st_name,
                    "active_fleet_count": 0,
                    "positive_net_profit_fleets": 0,
                    "final_ship_count": 0,
                    "bucket": PnLBucket(),
                }
                by_type_acc[primary_st_id] = t_acc
            t_acc["active_fleet_count"] += 1
            if fb.operating_net_profit_raw > 0:
                t_acc["positive_net_profit_fleets"] += 1
            t_acc["final_ship_count"] += len(fl.ships)
            t_acc["bucket"].add_from(fb)

            if nm_r is not None or fb.operating_net_profit_raw < 0:
                owner_id = fl.owner_account.entity_id
                arch_val = (
                    _unwrap_enum(trader_archetypes.get(owner_id), "unknown")
                    if trader_archetypes is not None
                    else "unknown"
                )
                m_role_val = (
                    _unwrap_enum(fleet_mandate_roles.get(fl.fleet_id), "unassigned")
                    if fleet_mandate_roles is not None
                    else "unassigned"
                )
                if m_role_val in LINER_MANDATE_ROLES:
                    m_track = "liner"
                elif m_role_val == ROAMER_MANDATE_ROLE:
                    m_track = "roamer"
                else:
                    m_track = "unassigned"
                ships_by_type_list = [
                    {
                        "ship_type_id": st_id,
                        "name_zh_tw": (
                            ship_type_names.get(st_id, st_id)
                            if ship_type_names is not None
                            else st_id
                        ),
                        "count": cnt,
                    }
                    for st_id, cnt in sorted(
                        ship_counts.items(),
                        key=lambda kv: (-kv[1], ship_first_idx[kv[0]]),
                    )
                ]
                fl_meta = {
                    "fleet_id": fl.fleet_id,
                    "owner_id": owner_id,
                    "owner_account": str(fl.owner_account),
                    "archetype": arch_val,
                    "primary_ship_type_id": primary_st_id,
                    "primary_ship_type_name_zh_tw": primary_st_name,
                    "ship_count": len(fl.ships),
                    "ships_by_type": ships_by_type_list,
                    "mandate_role": m_role_val,
                    "mandate_track": m_track,
                    "bucket": fb,
                }
                if nm_r is not None:
                    top_candidates.append(
                        (nm_r, fb.operating_net_profit_raw, fl.fleet_id, fl_meta)
                    )
                    bottom_candidates.append(
                        (1, nm_r, fb.operating_net_profit_raw, fl.fleet_id, fl_meta)
                    )
                else:
                    bottom_candidates.append(
                        (
                            0,
                            Fraction(0, 1),
                            fb.operating_net_profit_raw,
                            fl.fleet_id,
                            fl_meta,
                        )
                    )

        ordered_ship_type_ids: list[str] = []
        seen_ship_type_ids: set[str] = set()
        if ship_type_names is not None:
            for st_id in ship_type_names.keys():
                if st_id in by_type_acc and st_id not in seen_ship_type_ids:
                    ordered_ship_type_ids.append(st_id)
                    seen_ship_type_ids.add(st_id)
        for st_id in sorted(by_type_acc.keys()):
            if st_id not in seen_ship_type_ids:
                ordered_ship_type_ids.append(st_id)
                seen_ship_type_ids.add(st_id)

        fleet_by_ship_type: list[dict[str, Any]] = []
        for st_id in ordered_ship_type_ids:
            t_acc = by_type_acc[st_id]
            t_bucket: PnLBucket = t_acc["bucket"]
            fleet_by_ship_type.append(
                {
                    "ship_type_id": t_acc["ship_type_id"],
                    "name_zh_tw": t_acc["name_zh_tw"],
                    "active_fleet_count": t_acc["active_fleet_count"],
                    "positive_net_profit_fleets": t_acc["positive_net_profit_fleets"],
                    "final_ship_count": t_acc["final_ship_count"],
                    **t_bucket.to_dict(m_scale),
                }
            )

        retired_traders_total = PnLBucket()
        for acct, rb in self._retired_fleet_buckets.items():
            if acct.account_type is AccountType.TRADER:
                retired_traders_total.add_from(rb)

        non_fleet_traders_total = PnLBucket()
        for acct, nf in self._owner_non_fleet_buckets.items():
            if acct.account_type is AccountType.TRADER:
                non_fleet_traders_total.add_from(nf)

        top_candidates.sort(key=lambda item: (-item[0], -item[1], item[2]))
        bottom_candidates.sort(key=lambda item: (item[0], item[1], item[2], item[3]))

        def _serialize_fleet_meta(meta: dict[str, Any]) -> dict[str, Any]:
            bucket: PnLBucket = meta["bucket"]
            return {
                "fleet_id": meta["fleet_id"],
                "owner_id": meta["owner_id"],
                "owner_account": meta["owner_account"],
                "archetype": meta["archetype"],
                "primary_ship_type_id": meta["primary_ship_type_id"],
                "primary_ship_type_name_zh_tw": meta["primary_ship_type_name_zh_tw"],
                "ship_count": meta["ship_count"],
                "ships_by_type": meta["ships_by_type"],
                "mandate_role": meta["mandate_role"],
                "mandate_track": meta["mandate_track"],
                **bucket.to_dict(m_scale),
            }

        top_5_fleets = [
            _serialize_fleet_meta(item[3])
            for item in top_candidates[:TOP_BOTTOM_RANK_LIMIT]
        ]
        bottom_5_fleets = [
            _serialize_fleet_meta(item[4])
            for item in bottom_candidates[:TOP_BOTTOM_RANK_LIMIT]
        ]
        active_fleet_count = len(active_trader_fleets)

        # 4. 工坊產業群組（owner × city × recipe）管理損益＋前/後 5 名＋20 配方彙總
        ws_out_raw = 0
        ws_in_raw = 0
        ws_wages_raw = 0
        ws_land_rent_raw = 0
        positive_ws_groups = 0
        operating_groups: list[WorkshopGroupPnLBucket] = []
        margin_groups: list[tuple[Fraction, WorkshopGroupPnLBucket]] = []
        by_recipe: dict[str, dict[str, Any]] = {}

        for gb in sorted(
            self._workshop_group_buckets.values(),
            key=lambda item: (
                item.owner_account,
                item.city_id,
                item.recipe_id,
            ),
        ):
            ws_out_raw += gb.internal_output_value_raw
            ws_in_raw += gb.internal_input_cost_raw
            ws_wages_raw += gb.wages_paid_raw
            ws_land_rent_raw += gb.land_rent_raw
            if gb.workshop_days > 0:
                operating_groups.append(gb)
            if gb.net_profit_raw > 0:
                positive_ws_groups += 1
            nm_r = gb.net_margin_ratio()
            if nm_r is not None:
                margin_groups.append((nm_r, gb))

            rec_agg = by_recipe.get(gb.recipe_id)
            if rec_agg is None:
                rec_agg = {
                    "recipe_id": gb.recipe_id,
                    "output_good_id": gb.output_good_id,
                    "group_count": 0,
                    "positive_net_groups": 0,
                    "internal_output_value_raw": 0,
                    "internal_input_cost_raw": 0,
                    "wages_paid_raw": 0,
                    "land_rent_raw": 0,
                    "output_qty_raw": 0,
                }
                by_recipe[gb.recipe_id] = rec_agg
            rec_agg["group_count"] += 1
            if gb.net_profit_raw > 0:
                rec_agg["positive_net_groups"] += 1
            rec_agg["internal_output_value_raw"] += gb.internal_output_value_raw
            rec_agg["internal_input_cost_raw"] += gb.internal_input_cost_raw
            rec_agg["wages_paid_raw"] += gb.wages_paid_raw
            rec_agg["land_rent_raw"] += gb.land_rent_raw
            rec_agg["output_qty_raw"] += gb.output_qty_raw

        ws_gross_raw = ws_out_raw - ws_in_raw
        ws_net_raw = ws_gross_raw - ws_wages_raw - ws_land_rent_raw
        ws_group_count = len(self._workshop_group_buckets)

        sorted_desc = sorted(
            margin_groups,
            key=lambda item: (
                -item[0],
                -item[1].net_profit_raw,
                item[1].city_id,
                item[1].recipe_id,
            ),
        )
        sorted_asc = sorted(
            margin_groups,
            key=lambda item: (
                item[0],
                item[1].net_profit_raw,
                item[1].city_id,
                item[1].recipe_id,
            ),
        )
        top_5_groups = [
            gb.to_dict(m_scale, q_scale)
            for _, gb in sorted_desc[:TOP_BOTTOM_RANK_LIMIT]
        ]
        bottom_5_groups = [
            gb.to_dict(m_scale, q_scale)
            for _, gb in sorted_asc[:TOP_BOTTOM_RANK_LIMIT]
        ]

        recipe_summary_list: list[dict[str, Any]] = []
        for r_id in sorted(by_recipe.keys()):
            r_item = by_recipe[r_id]
            r_out = r_item["internal_output_value_raw"]
            r_in = r_item["internal_input_cost_raw"]
            r_wages = r_item["wages_paid_raw"]
            r_lr = r_item["land_rent_raw"]
            r_gross = r_out - r_in
            r_net = r_gross - r_wages - r_lr
            rec_entry: dict[str, Any] = {
                "recipe_id": r_id,
                "output_good_id": r_item["output_good_id"],
                "group_count": r_item["group_count"],
                "positive_net_groups": r_item["positive_net_groups"],
                "internal_output_value": float(Fraction(r_out, m_scale)),
                "internal_input_cost": float(Fraction(r_in, m_scale)),
                "gross_profit": float(Fraction(r_gross, m_scale)),
                "wages_paid": float(Fraction(r_wages, m_scale)),
                "net_profit": float(Fraction(r_net, m_scale)),
                "gross_margin_pct": (
                    float(Fraction(r_gross, r_out) * PERCENT_MULTIPLIER)
                    if r_out > 0
                    else None
                ),
                "net_margin_pct": (
                    float(Fraction(r_net, r_out) * PERCENT_MULTIPLIER)
                    if r_out > 0
                    else None
                ),
                "output_qty": float(Fraction(r_item["output_qty_raw"], q_scale)),
            }
            if r_lr > 0:
                rec_entry["land_rent"] = float(Fraction(r_lr, m_scale))
            recipe_summary_list.append(rec_entry)

        ws_groups_payload: dict[str, Any] = {
            "group_count": ws_group_count,
            "active_group_count": len(operating_groups),
            "positive_net_profit_count": positive_ws_groups,
            "positive_net_profit_pct": (
                float(
                    Fraction(positive_ws_groups, ws_group_count)
                    * PERCENT_MULTIPLIER
                )
                if ws_group_count > 0
                else None
            ),
            "internal_output_value_raw": ws_out_raw,
            "internal_output_value": float(Fraction(ws_out_raw, m_scale)),
            "internal_input_cost_raw": ws_in_raw,
            "internal_input_cost": float(Fraction(ws_in_raw, m_scale)),
            "gross_profit_raw": ws_gross_raw,
            "gross_profit": float(Fraction(ws_gross_raw, m_scale)),
            "wages_paid_raw": ws_wages_raw,
            "wages_paid": float(Fraction(ws_wages_raw, m_scale)),
            "net_profit_raw": ws_net_raw,
            "net_profit": float(Fraction(ws_net_raw, m_scale)),
            "gross_margin_pct": (
                float(Fraction(ws_gross_raw, ws_out_raw) * PERCENT_MULTIPLIER)
                if ws_out_raw > 0
                else None
            ),
            "net_margin_pct": (
                float(Fraction(ws_net_raw, ws_out_raw) * PERCENT_MULTIPLIER)
                if ws_out_raw > 0
                else None
            ),
            "top_5_by_net_margin": top_5_groups,
            "bottom_5_by_net_margin": bottom_5_groups,
            "by_recipe": recipe_summary_list,
        }
        if ws_land_rent_raw > 0:
            ws_groups_payload["land_rent_raw"] = ws_land_rent_raw
            ws_groups_payload["land_rent"] = float(Fraction(ws_land_rent_raw, m_scale))

        has_four_acct = city_lord_count > 0 or city_treasury_count > 0
        summary_payload: dict[str, Any] = {
            "accounting_cash_reconcile_max_diff_raw": cash_recon.max_abs_diff_raw,
            "fleet_to_trader_pnl_max_diff_raw": fleet_recon.max_abs_diff_raw,
            "traders_total": traders_total.to_dict(m_scale),
            "traders_by_archetype": {
                arch: by_archetype[arch].to_dict(m_scale)
                for arch in sorted(by_archetype.keys())
            },
            "cities_total": {
                "city_count": city_count,
                **city_total.to_dict(m_scale),
            },
            "city_treasury_total": (
                {
                    "city_treasury_count": city_treasury_count,
                    **city_treasury_total.to_dict(m_scale, include_extended=True),
                }
                if city_treasury_count > 0
                else None
            ),
            "gov_total": gov_total.to_dict(m_scale),
            "dockyard_total": dockyard_total.to_dict(m_scale),
            "lighterage_total": lighterage_total.to_dict(m_scale),
            "player_total": (
                {"player_count": player_count, **player_total.to_dict(m_scale)}
                if player_count > 0
                else None
            ),
            "fleet_profit_centers": {
                "active_fleet_count": active_fleet_count,
                "positive_net_profit_count": positive_net_fleets,
                "positive_net_profit_pct": (
                    float(
                        Fraction(positive_net_fleets, active_fleet_count)
                        * PERCENT_MULTIPLIER
                    )
                    if active_fleet_count > 0
                    else None
                ),
                "gross_margin_pct": _quantile_summary(fleet_gm_pcts),
                "net_margin_pct": _quantile_summary(fleet_nm_pcts),
                "by_ship_type": fleet_by_ship_type,
                "retired_fleets_total": (
                    retired_traders_total.to_dict(m_scale)
                    if retired_traders_total.has_any_activity()
                    else None
                ),
                "non_fleet_traders_total": (
                    non_fleet_traders_total.to_dict(m_scale)
                    if non_fleet_traders_total.has_any_activity()
                    else None
                ),
                "top_5_by_net_margin": top_5_fleets,
                "bottom_5_by_net_margin": bottom_5_fleets,
            },
            "workshop_groups": ws_groups_payload,
        }
        if not has_four_acct:
            return summary_payload

        lord_div_recon = self.verify_city_lord_division_reconciliation(world)
        ws_div_tot = PnLBucket()
        h_div_tot = PnLBucket()
        days_per_year = self._days_per_year
        std_h_cap_raw = self._housing_standard_capex_raw
        std_h_beds = self._housing_standard_beds
        sim_days = max(1, self._sim_days_recorded)

        city_lord_by_city: dict[str, dict[str, Any]] = {}
        for acct in sorted(city_lord_accts, key=lambda a: a.entity_id):
            cid = acct.entity_id
            b_tot = self._account_buckets.get(acct, PnLBucket())
            b_ws = self._city_lord_workshop_buckets.get(acct, PnLBucket())
            b_h = self._city_lord_housing_buckets.get(acct, PnLBucket())
            ws_div_tot.add_from(b_ws)
            h_div_tot.add_from(b_h)
            cash_end_raw = world.ledger.balance_of(acct).raw
            min_cash_raw = world.ledger.min_balance_of(acct).raw
            ch = self._city_housing_stats.get(cid, _HousingZoneStats())
            equiv_b_days = (
                Fraction(ch.bed_days, std_h_beds)
                if std_h_beds > 0
                else Fraction(ch.building_days, 1)
            )
            h_noi_raw = b_h.rent_income_raw - b_h.land_rent_raw
            cap_days_f = equiv_b_days * Fraction(std_h_cap_raw, 1)
            h_roi_pct = (
                float(
                    (Fraction(h_noi_raw * days_per_year, 1) / cap_days_f)
                    * PERCENT_MULTIPLIER
                )
                if cap_days_f > 0
                else None
            )
            h_payback_yrs = (
                float(cap_days_f / Fraction(h_noi_raw * days_per_year, 1))
                if cap_days_f > 0 and h_noi_raw > 0
                else None
            )
            h_nm_r = b_h.operating_net_margin_ratio()
            ws_nm_r = b_ws.operating_net_margin_ratio()
            city_lord_by_city[cid] = {
                "cash_end_whole": float(Fraction(cash_end_raw, m_scale)),
                "min_cash_whole": float(Fraction(min_cash_raw, m_scale)),
                "workshop_div": b_ws.to_dict(m_scale, include_extended=True),
                "housing_div": b_h.to_dict(m_scale, include_extended=True),
                "total_bucket": b_tot.to_dict(m_scale, include_extended=True),
                "workshop_net_margin_pct": (
                    float(ws_nm_r * PERCENT_MULTIPLIER) if ws_nm_r is not None else None
                ),
                "housing_net_rent_margin_pct": (
                    float(h_nm_r * PERCENT_MULTIPLIER) if h_nm_r is not None else None
                ),
                "housing_annualized_roi_pct": h_roi_pct,
                "housing_static_payback_years": h_payback_yrs,
                "housing_equiv_buildings_avg": (
                    float(equiv_b_days / Fraction(sim_days, 1))
                    if self._sim_days_recorded > 0
                    else float(equiv_b_days)
                ),
            }

        city_treasury_by_city: dict[str, dict[str, Any]] = {}
        for cid in sorted(
            set(city_treasury_accts.keys()) | set(city_lord_by_city.keys())
        ):
            ct_acct = city_treasury_accts.get(cid)
            ct_b = (
                self._account_buckets.get(ct_acct, PnLBucket())
                if ct_acct is not None
                else PnLBucket()
            )
            ct_cash_raw = (
                world.ledger.balance_of(ct_acct).raw if ct_acct is not None else 0
            )
            city_treasury_by_city[cid] = {
                "cash_end_whole": float(Fraction(ct_cash_raw, m_scale)),
                "land_rent_income_whole": float(
                    Fraction(ct_b.land_rent_income_raw, m_scale)
                ),
                "trade_tax_income_whole": float(
                    Fraction(ct_b.city_tax_income_raw, m_scale)
                ),
                "total_revenue_whole": float(Fraction(ct_b.total_revenue_raw, m_scale)),
            }

        # 三大賽道報酬率橫向對標（Shipping vs Workshops T1/T2/T3/Total vs Housing Inner/Outer/Suburb/Total）
        if self._sim_days_recorded > 0 and self._trader_fleet_cap_days_raw > 0:
            avg_ship_cap_f = Fraction(
                self._trader_fleet_cap_days_raw, self._sim_days_recorded
            )
            ship_ann_profit_f = Fraction(
                traders_total.operating_net_profit_raw * days_per_year,
                self._sim_days_recorded,
            )
            ship_roi_pct: float | None = float(
                (ship_ann_profit_f / avg_ship_cap_f) * PERCENT_MULTIPLIER
            )
            ship_payback_yrs: float | None = (
                float(avg_ship_cap_f / ship_ann_profit_f)
                if ship_ann_profit_f > 0
                else None
            )
        else:
            avg_ship_cap_f = Fraction(0)
            ship_roi_pct = None
            ship_payback_yrs = None
        ship_gm_r = traders_total.gross_margin_ratio()
        ship_nm_r = traders_total.operating_net_margin_ratio()
        shipping_track = {
            "days": self._sim_days_recorded,
            "total_revenue": float(Fraction(traders_total.total_revenue_raw, m_scale)),
            "cogs": float(Fraction(traders_total.cogs_raw, m_scale)),
            "gross_profit": float(Fraction(traders_total.gross_profit_raw, m_scale)),
            "gross_margin_pct": (
                float(ship_gm_r * PERCENT_MULTIPLIER) if ship_gm_r is not None else None
            ),
            "trade_tax": float(Fraction(traders_total.trade_tax_raw, m_scale)),
            "crew_wages": float(Fraction(traders_total.crew_wages_raw, m_scale)),
            "ship_repair": float(Fraction(traders_total.ship_repair_raw, m_scale)),
            "lighterage_fee": float(
                Fraction(traders_total.lighterage_fee_raw, m_scale)
            ),
            "total_opex": float(Fraction(traders_total.total_opex_raw, m_scale)),
            "operating_net_profit": float(
                Fraction(traders_total.operating_net_profit_raw, m_scale)
            ),
            "operating_net_margin_pct": (
                float(ship_nm_r * PERCENT_MULTIPLIER) if ship_nm_r is not None else None
            ),
            "avg_capital_deployed": float(avg_ship_cap_f / m_scale),
            "annualized_capex_roi_pct": ship_roi_pct,
            "static_payback_years": ship_payback_yrs,
        }

        ws_tracks: dict[str, dict[str, Any]] = {}
        tot_ws_b = PnLBucket()
        tot_ws_days = 0
        tot_ws_cap_days_raw = 0
        for t_lvl in VALID_WORKSHOP_TIERS:
            ts = self._workshop_tier_stats.get(t_lvl, _WorkshopTierStats())
            tb = ts.bucket
            tot_ws_b.add_from(tb)
            tot_ws_days += ts.workshop_days
            std_cap = self._workshop_standard_capex_by_tier_raw.get(t_lvl, 0)
            t_cap_days = ts.workshop_days * std_cap
            tot_ws_cap_days_raw += t_cap_days
            t_gm = tb.gross_margin_ratio()
            t_nm = tb.operating_net_margin_ratio()
            t_roi = (
                float(
                    Fraction(tb.operating_net_profit_raw * days_per_year, t_cap_days)
                    * PERCENT_MULTIPLIER
                )
                if t_cap_days > 0
                else None
            )
            t_pb = (
                float(
                    Fraction(t_cap_days, tb.operating_net_profit_raw * days_per_year)
                )
                if t_cap_days > 0 and tb.operating_net_profit_raw > 0
                else None
            )
            ws_tracks[f"T{t_lvl}"] = {
                "workshop_days": ts.workshop_days,
                "total_revenue": float(Fraction(tb.total_revenue_raw, m_scale)),
                "cogs": float(Fraction(tb.cogs_raw, m_scale)),
                "gross_profit": float(Fraction(tb.gross_profit_raw, m_scale)),
                "gross_margin_pct": (
                    float(t_gm * PERCENT_MULTIPLIER) if t_gm is not None else None
                ),
                "wages": float(Fraction(tb.workshop_wages_raw, m_scale)),
                "land_rent": float(Fraction(tb.land_rent_raw, m_scale)),
                "total_opex": float(Fraction(tb.total_opex_raw, m_scale)),
                "operating_net_profit": float(
                    Fraction(tb.operating_net_profit_raw, m_scale)
                ),
                "operating_net_margin_pct": (
                    float(t_nm * PERCENT_MULTIPLIER) if t_nm is not None else None
                ),
                "std_capex_per_unit": float(Fraction(std_cap, m_scale)),
                "annualized_capex_roi_pct": t_roi,
                "static_payback_years": t_pb,
            }
        tot_ws_gm = tot_ws_b.gross_margin_ratio()
        tot_ws_nm = tot_ws_b.operating_net_margin_ratio()
        tot_ws_roi = (
            float(
                Fraction(
                    tot_ws_b.operating_net_profit_raw * days_per_year,
                    tot_ws_cap_days_raw,
                )
                * PERCENT_MULTIPLIER
            )
            if tot_ws_cap_days_raw > 0
            else None
        )
        tot_ws_pb = (
            float(
                Fraction(
                    tot_ws_cap_days_raw,
                    tot_ws_b.operating_net_profit_raw * days_per_year,
                )
            )
            if tot_ws_cap_days_raw > 0 and tot_ws_b.operating_net_profit_raw > 0
            else None
        )
        ws_tracks["total"] = {
            "workshop_days": tot_ws_days,
            "total_revenue": float(Fraction(tot_ws_b.total_revenue_raw, m_scale)),
            "cogs": float(Fraction(tot_ws_b.cogs_raw, m_scale)),
            "gross_profit": float(Fraction(tot_ws_b.gross_profit_raw, m_scale)),
            "gross_margin_pct": (
                float(tot_ws_gm * PERCENT_MULTIPLIER) if tot_ws_gm is not None else None
            ),
            "wages": float(Fraction(tot_ws_b.workshop_wages_raw, m_scale)),
            "land_rent": float(Fraction(tot_ws_b.land_rent_raw, m_scale)),
            "total_opex": float(Fraction(tot_ws_b.total_opex_raw, m_scale)),
            "operating_net_profit": float(
                Fraction(tot_ws_b.operating_net_profit_raw, m_scale)
            ),
            "operating_net_margin_pct": (
                float(tot_ws_nm * PERCENT_MULTIPLIER) if tot_ws_nm is not None else None
            ),
            "avg_capital_deployed": float(
                Fraction(tot_ws_cap_days_raw, sim_days * m_scale)
            ),
            "actual_capex_spent": float(Fraction(ws_div_tot.total_capex_raw, m_scale)),
            "annualized_capex_roi_pct": tot_ws_roi,
            "static_payback_years": tot_ws_pb,
        }

        h_tracks: dict[str, dict[str, Any]] = {}
        tot_h_rent_raw = 0
        tot_h_lr_raw = 0
        tot_h_bldg_days = 0
        tot_h_bed_days = 0
        tot_h_equiv_days = Fraction(0)
        for z_ring in HOUSING_ZONE_ORDER:
            hz = self._housing_zone_stats.get(z_ring, _HousingZoneStats())
            z_noi_raw = hz.rent_raw - hz.land_rent_raw
            z_equiv_days = (
                Fraction(hz.bed_days, std_h_beds)
                if std_h_beds > 0
                else Fraction(hz.building_days, 1)
            )
            z_cap_days_f = z_equiv_days * Fraction(std_h_cap_raw, 1)
            z_nm = (
                float(Fraction(z_noi_raw, hz.rent_raw) * PERCENT_MULTIPLIER)
                if hz.rent_raw > 0
                else None
            )
            z_roi = (
                float(
                    (Fraction(z_noi_raw * days_per_year, 1) / z_cap_days_f)
                    * PERCENT_MULTIPLIER
                )
                if z_cap_days_f > 0
                else None
            )
            z_pb = (
                float(z_cap_days_f / Fraction(z_noi_raw * days_per_year, 1))
                if z_cap_days_f > 0 and z_noi_raw > 0
                else None
            )
            h_tracks[z_ring] = {
                "building_days": hz.building_days,
                "bed_days": hz.bed_days,
                "equiv_building_days": float(z_equiv_days),
                "rent_income": float(Fraction(hz.rent_raw, m_scale)),
                "land_rent": float(Fraction(hz.land_rent_raw, m_scale)),
                "net_rent_profit": float(Fraction(z_noi_raw, m_scale)),
                "net_rent_margin_pct": z_nm,
                "std_capex_per_unit": float(Fraction(std_h_cap_raw, m_scale)),
                "annualized_capex_roi_pct": z_roi,
                "static_payback_years": z_pb,
            }
            tot_h_rent_raw += hz.rent_raw
            tot_h_lr_raw += hz.land_rent_raw
            tot_h_bldg_days += hz.building_days
            tot_h_bed_days += hz.bed_days
            tot_h_equiv_days += z_equiv_days

        tot_h_noi_raw = tot_h_rent_raw - tot_h_lr_raw
        tot_h_cap_days_f = tot_h_equiv_days * Fraction(std_h_cap_raw, 1)
        h_tracks["total"] = {
            "building_days": tot_h_bldg_days,
            "bed_days": tot_h_bed_days,
            "equiv_building_days": float(tot_h_equiv_days),
            "rent_income": float(Fraction(tot_h_rent_raw, m_scale)),
            "land_rent": float(Fraction(tot_h_lr_raw, m_scale)),
            "net_rent_profit": float(Fraction(tot_h_noi_raw, m_scale)),
            "net_rent_margin_pct": (
                float(Fraction(tot_h_noi_raw, tot_h_rent_raw) * PERCENT_MULTIPLIER)
                if tot_h_rent_raw > 0
                else None
            ),
            "std_capex_per_unit": float(Fraction(std_h_cap_raw, m_scale)),
            "avg_capital_deployed": float(
                (tot_h_cap_days_f / Fraction(sim_days, 1)) / m_scale
            ),
            "actual_capex_spent": float(Fraction(h_div_tot.total_capex_raw, m_scale)),
            "annualized_capex_roi_pct": (
                float(
                    (Fraction(tot_h_noi_raw * days_per_year, 1) / tot_h_cap_days_f)
                    * PERCENT_MULTIPLIER
                )
                if tot_h_cap_days_f > 0
                else None
            ),
            "static_payback_years": (
                float(tot_h_cap_days_f / Fraction(tot_h_noi_raw * days_per_year, 1))
                if tot_h_cap_days_f > 0 and tot_h_noi_raw > 0
                else None
            ),
        }

        summary_payload["city_lord_division_reconcile_max_diff_raw"] = (
            lord_div_recon.max_abs_diff_raw
        )
        summary_payload["city_lords_total"] = (
            {
                "city_lord_count": city_lord_count,
                **city_lord_total.to_dict(m_scale, include_extended=True),
            }
            if city_lord_count > 0
            else None
        )
        summary_payload["city_lord_workshop_division_total"] = ws_div_tot.to_dict(
            m_scale, include_extended=True
        )
        summary_payload["city_lord_housing_division_total"] = h_div_tot.to_dict(
            m_scale, include_extended=True
        )
        summary_payload["city_lord_by_city"] = city_lord_by_city
        summary_payload["city_treasury_by_city"] = city_treasury_by_city
        summary_payload["three_track_benchmarks"] = {
            "days_per_year": days_per_year,
            "housing_standard_capex": float(Fraction(std_h_cap_raw, m_scale)),
            "housing_standard_beds": std_h_beds,
            "workshop_standard_capex_by_tier": {
                f"T{t_lvl}": float(
                    Fraction(
                        self._workshop_standard_capex_by_tier_raw.get(t_lvl, 0),
                        m_scale,
                    )
                )
                for t_lvl in VALID_WORKSHOP_TIERS
            },
            "shipping": shipping_track,
            "workshops": ws_tracks,
            "housing": h_tracks,
        }
        return summary_payload
