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

# 大帳房 2.0：玩家四大業務分部、三大查詢期間與跨海共用桶常數（零浮點整數規格）
DIVISION_FLEET = "fleet"
DIVISION_WORKSHOP = "workshop"
DIVISION_HOUSING = "housing"
DIVISION_WAREHOUSE_OTHER = "warehouse_other"
PLAYER_DIVISIONS: tuple[str, ...] = (
    DIVISION_FLEET,
    DIVISION_WORKSHOP,
    DIVISION_HOUSING,
    DIVISION_WAREHOUSE_OTHER,
)

PERIOD_DAYS_30 = "days_30"
PERIOD_DAYS_360 = "days_360"
PERIOD_ALL_TIME = "all_time"
VALID_PERIOD_IDS: tuple[str, ...] = (
    PERIOD_DAYS_30,
    PERIOD_DAYS_360,
    PERIOD_ALL_TIME,
)

CROSS_SEA_SHARED_ID = "cross_sea_shared"

HISTORY_SHORT_WINDOW_DAYS = 30
HISTORY_LONG_WINDOW_DAYS = 360
HISTORY_ALL_TIME_MAX_POINTS = 360
RETIRED_FLEET_SUMMARY_ID = "__retired__"

PLAYER_HISTORY_METRICS: tuple[str, ...] = (
    "day_index",
    "total_net_worth_raw",
    "cash_raw",
    "daily_revenue_raw",
    "daily_net_profit_raw",
    "ship_count",
    "fleet_count",
    "warehouse_count",
    "workshop_count",
    "housing_count",
)
_HISTORY_FLOW_METRICS: frozenset[str] = frozenset(
    {"daily_revenue_raw", "daily_net_profit_raw"}
)

PNL_FIELD_NAMES: tuple[str, ...] = (
    "sales_revenue_raw",
    "repair_income_raw",
    "shipbuilding_income_raw",
    "lighterage_income_raw",
    "rent_income_raw",
    "city_tax_income_raw",
    "gov_tax_income_raw",
    "land_rent_income_raw",
    "cogs_raw",
    "trade_tax_raw",
    "crew_wages_raw",
    "ship_repair_raw",
    "lighterage_fee_raw",
    "workshop_wages_raw",
    "land_rent_raw",
    "sailor_recruitment_raw",
    "armory_supply_raw",
    "capex_ship_purchase_raw",
    "capex_construction_cash_raw",
    "capex_construction_materials_raw",
    "capex_housing_raw",
    "capex_workshop_raw",
    "capex_property_acquisition_raw",
    "non_operating_net_raw",
    "non_operating_expense_raw",
    "pirate_ransom_raw",
    "combat_cargo_loss_raw",
    "naval_bounty_income_raw",
    "property_disposal_income_raw",
    "governor_dividend_income_raw",
)

RECONCILE_OPEX_FIELDS: tuple[str, ...] = (
    "trade_tax_raw",
    "crew_wages_raw",
    "ship_repair_raw",
    "lighterage_fee_raw",
    "workshop_wages_raw",
    "land_rent_raw",
    "sailor_recruitment_raw",
    "armory_supply_raw",
)


def _floor_div(a: int, b: int) -> int:
    return a // b


def _empty_history_snapshot(day_index: int = 0) -> dict[str, int]:
    return {
        "day_index": int(day_index),
        "total_net_worth_raw": 0,
        "cash_raw": 0,
        "daily_revenue_raw": 0,
        "daily_net_profit_raw": 0,
        "ship_count": 0,
        "fleet_count": 0,
        "warehouse_count": 0,
        "workshop_count": 0,
        "housing_count": 0,
    }


def _merge_history_pair(a: dict[str, int], b: dict[str, int]) -> dict[str, int]:
    out: dict[str, int] = {}
    for k in PLAYER_HISTORY_METRICS:
        if k in _HISTORY_FLOW_METRICS:
            out[k] = _floor_div(int(a[k]) + int(b[k]), 2)
        else:
            out[k] = int(b[k])
    return out


def _reduce_history_group(items: list[dict[str, int]]) -> dict[str, int]:
    last = items[-1]
    count = len(items)
    out: dict[str, int] = {}
    for k in PLAYER_HISTORY_METRICS:
        if k in _HISTORY_FLOW_METRICS:
            total = 0
            for it in items:
                total += int(it[k])
            out[k] = _floor_div(total, count)
        else:
            out[k] = int(last[k])
    return out


class _RollingIntRing:
    """稀疏日增量滾動環（保留最近 max_days 日，純整數字典，零浮點、O(1) 入帳）。"""

    __slots__ = ("_max_days", "_days")

    def __init__(self, max_days: int = HISTORY_LONG_WINDOW_DAYS) -> None:
        self._max_days = max_days
        self._days: dict[int, dict[str, int]] = {}

    def add(self, day_index: int, field_name: str, delta_raw: int) -> None:
        if delta_raw == 0:
            return
        d = int(day_index)
        slot = self._days.get(d)
        if slot is None:
            slot = {}
            self._days[d] = slot
        new_val = slot.get(field_name, 0) + int(delta_raw)
        if new_val == 0:
            slot.pop(field_name, None)
            if not slot:
                self._days.pop(d, None)
        else:
            slot[field_name] = new_val

    def merge_from(self, other: _RollingIntRing) -> None:
        for d, slot in other._days.items():
            for fname, val in slot.items():
                self.add(d, fname, val)

    def prune_before(self, min_day: int) -> None:
        stale = [d for d in self._days if d < min_day]
        for d in stale:
            self._days.pop(d, None)

    def sum_window_dict(self, start_day: int, end_day: int) -> dict[str, int]:
        out: dict[str, int] = {}
        for d, slot in self._days.items():
            if start_day <= d <= end_day:
                for fname, val in slot.items():
                    out[fname] = out.get(fname, 0) + val
        return out

    def sum_window_bucket(self, start_day: int, end_day: int) -> PnLBucket:
        b = PnLBucket()
        totals = self.sum_window_dict(start_day, end_day)
        for fname, val in totals.items():
            if hasattr(b, fname):
                setattr(b, fname, val)
        return b

    def is_empty(self) -> bool:
        return not self._days

    def export_save_state(self) -> dict[str, Any]:
        return {
            "max_days": self._max_days,
            "days": {
                str(d): {k: int(v) for k, v in slot.items()}
                for d, slot in sorted(self._days.items())
            },
        }

    @classmethod
    def restore_save_state(cls, st: Mapping[str, Any]) -> _RollingIntRing:
        ring = cls(int(st.get("max_days", HISTORY_LONG_WINDOW_DAYS)))
        days_in = st.get("days", {})
        if isinstance(days_in, Mapping):
            for dk, slot_in in days_in.items():
                if not isinstance(slot_in, Mapping):
                    continue
                d_int = int(dk)
                clean: dict[str, int] = {}
                for fk, fv in slot_in.items():
                    iv = int(fv)
                    if iv != 0:
                        clean[str(fk)] = iv
                if clean:
                    ring._days[d_int] = clean
        return ring


class PlayerDailyHistoryRing:
    """玩家專屬三尺度每日快照環（30 日／360 日／<=360 等距降採樣全期，純整數）。"""

    __slots__ = (
        "short_window_days",
        "long_window_days",
        "all_time_max_points",
        "daily_30",
        "daily_360",
        "all_time_points",
        "all_time_pending",
        "all_time_stride",
        "last_day_index",
    )

    def __init__(
        self,
        short_window_days: int = HISTORY_SHORT_WINDOW_DAYS,
        long_window_days: int = HISTORY_LONG_WINDOW_DAYS,
        all_time_max_points: int = HISTORY_ALL_TIME_MAX_POINTS,
    ) -> None:
        self.short_window_days = short_window_days
        self.long_window_days = long_window_days
        self.all_time_max_points = all_time_max_points
        self.daily_30: list[dict[str, int]] = []
        self.daily_360: list[dict[str, int]] = []
        self.all_time_points: list[dict[str, int]] = []
        self.all_time_pending: list[dict[str, int]] = []
        self.all_time_stride: int = 1
        self.last_day_index: int | None = None

    def _compact_all_time_once(self) -> None:
        pairs: list[dict[str, int]] = []
        pts = self.all_time_points
        n = len(pts)
        i = 0
        while i + 1 < n:
            pairs.append(_merge_history_pair(pts[i], pts[i + 1]))
            i += 2
        leftover: list[dict[str, int]] = []
        if i < n:
            leftover.append(pts[i])
        self.all_time_points = pairs
        if leftover:
            self.all_time_pending = leftover + self.all_time_pending
        self.all_time_stride *= 2

    def record(self, snapshot: Mapping[str, int]) -> None:
        clean: dict[str, int] = {k: int(snapshot.get(k, 0)) for k in PLAYER_HISTORY_METRICS}
        day_idx = clean["day_index"]
        if self.last_day_index is not None and day_idx == self.last_day_index:
            if self.daily_30:
                self.daily_30[-1] = dict(clean)
            if self.daily_360:
                self.daily_360[-1] = dict(clean)
            if self.all_time_pending:
                self.all_time_pending[-1] = dict(clean)
            elif self.all_time_points:
                if self.all_time_stride == 1:
                    self.all_time_points[-1] = dict(clean)
                else:
                    prev = dict(self.all_time_points[-1])
                    for k in PLAYER_HISTORY_METRICS:
                        if k not in _HISTORY_FLOW_METRICS:
                            prev[k] = clean[k]
                    self.all_time_points[-1] = prev
            return

        self.last_day_index = day_idx
        self.daily_30.append(dict(clean))
        while len(self.daily_30) > self.short_window_days:
            self.daily_30.pop(0)
        self.daily_360.append(dict(clean))
        while len(self.daily_360) > self.long_window_days:
            self.daily_360.pop(0)

        self.all_time_pending.append(dict(clean))
        while len(self.all_time_pending) >= self.all_time_stride:
            chunk = self.all_time_pending[: self.all_time_stride]
            del self.all_time_pending[: self.all_time_stride]
            if len(self.all_time_points) >= self.all_time_max_points:
                self._compact_all_time_once()
            self.all_time_points.append(_reduce_history_group(chunk))

        if (
            self.all_time_pending
            and len(self.all_time_points) >= self.all_time_max_points
        ):
            self._compact_all_time_once()

    def series_entries(self, period_id: str) -> list[dict[str, int]]:
        if period_id == PERIOD_DAYS_30:
            return [dict(it) for it in self.daily_30]
        if period_id == PERIOD_DAYS_360:
            return [dict(it) for it in self.daily_360]
        if period_id == PERIOD_ALL_TIME:
            out = [dict(it) for it in self.all_time_points]
            if self.all_time_pending:
                out.append(_reduce_history_group(self.all_time_pending))
            return out
        raise ValueError(f"Unsupported period_id: {period_id}")

    def query_series(self, metric_id: str, period_id: str) -> dict[str, Any]:
        if metric_id not in PLAYER_HISTORY_METRICS:
            raise ValueError(f"Unsupported metric_id: {metric_id}")
        entries = self.series_entries(period_id)
        points = [
            {"day": int(it["day_index"]), "value": int(it[metric_id])}
            for it in entries
        ]
        start_val = points[0]["value"] if points else 0
        end_val = points[-1]["value"] if points else 0
        return {
            "metric_id": metric_id,
            "period_id": period_id,
            "points": points,
            "start_value": start_val,
            "end_value": end_val,
            "delta_value": end_val - start_val,
        }

    def export_save_state(self) -> dict[str, Any]:
        return {
            "short_window_days": self.short_window_days,
            "long_window_days": self.long_window_days,
            "all_time_max_points": self.all_time_max_points,
            "daily_30": [dict(it) for it in self.daily_30],
            "daily_360": [dict(it) for it in self.daily_360],
            "all_time_points": [dict(it) for it in self.all_time_points],
            "all_time_pending": [dict(it) for it in self.all_time_pending],
            "all_time_stride": self.all_time_stride,
            "last_day_index": self.last_day_index,
        }

    @classmethod
    def restore_save_state(cls, st: Mapping[str, Any]) -> PlayerDailyHistoryRing:
        ring = cls(
            short_window_days=int(st.get("short_window_days", HISTORY_SHORT_WINDOW_DAYS)),
            long_window_days=int(st.get("long_window_days", HISTORY_LONG_WINDOW_DAYS)),
            all_time_max_points=int(
                st.get("all_time_max_points", HISTORY_ALL_TIME_MAX_POINTS)
            ),
        )
        ring.daily_30 = [
            {k: int(it.get(k, 0)) for k in PLAYER_HISTORY_METRICS}
            for it in st.get("daily_30", [])
        ]
        ring.daily_360 = [
            {k: int(it.get(k, 0)) for k in PLAYER_HISTORY_METRICS}
            for it in st.get("daily_360", [])
        ]
        ring.all_time_points = [
            {k: int(it.get(k, 0)) for k in PLAYER_HISTORY_METRICS}
            for it in st.get("all_time_points", [])
        ]
        ring.all_time_pending = [
            {k: int(it.get(k, 0)) for k in PLAYER_HISTORY_METRICS}
            for it in st.get("all_time_pending", [])
        ]
        ring.all_time_stride = max(1, int(st.get("all_time_stride", 1)))
        ld = st.get("last_day_index", None)
        ring.last_day_index = int(ld) if ld is not None else None
        return ring


@dataclass(slots=True)
class _HousingPortPnL:
    """玩家單城純住宅租金／地租累計器（避免與同城工坊地租混淆）。"""

    rent_revenue_raw: int = 0
    land_rent_raw: int = 0

    def export_save_state(self) -> dict[str, int]:
        return {
            "rent_revenue_raw": self.rent_revenue_raw,
            "land_rent_raw": self.land_rent_raw,
        }

    @classmethod
    def restore_save_state(cls, st: Mapping[str, Any]) -> _HousingPortPnL:
        return cls(
            rent_revenue_raw=int(st.get("rent_revenue_raw", 0)),
            land_rent_raw=int(st.get("land_rent_raw", 0)),
        )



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

    def to_exact_dict(self) -> dict[str, int]:
        """回傳 100% 純整數損益字典（零浮點，供大帳房 2.0 查詢與跨語言對帳使用）。"""
        return {
            "total_revenue_raw": self.total_revenue_raw,
            "sales_revenue_raw": self.sales_revenue_raw,
            "repair_income_raw": self.repair_income_raw,
            "shipbuilding_income_raw": self.shipbuilding_income_raw,
            "lighterage_income_raw": self.lighterage_income_raw,
            "rent_income_raw": self.rent_income_raw,
            "city_tax_income_raw": self.city_tax_income_raw,
            "gov_tax_income_raw": self.gov_tax_income_raw,
            "land_rent_income_raw": self.land_rent_income_raw,
            "cogs_raw": self.cogs_raw,
            "gross_profit_raw": self.gross_profit_raw,
            "total_opex_raw": self.total_opex_raw,
            "trade_tax_raw": self.trade_tax_raw,
            "crew_wages_raw": self.crew_wages_raw,
            "ship_repair_raw": self.ship_repair_raw,
            "lighterage_fee_raw": self.lighterage_fee_raw,
            "workshop_wages_raw": self.workshop_wages_raw,
            "land_rent_raw": self.land_rent_raw,
            "sailor_recruitment_raw": self.sailor_recruitment_raw,
            "armory_supply_raw": self.armory_supply_raw,
            "operating_net_profit_raw": self.operating_net_profit_raw,
            "total_capex_raw": self.total_capex_raw,
            "capex_ship_purchase_raw": self.capex_ship_purchase_raw,
            "capex_construction_cash_raw": self.capex_construction_cash_raw,
            "capex_construction_materials_raw": self.capex_construction_materials_raw,
            "capex_housing_raw": self.capex_housing_raw,
            "capex_workshop_raw": self.capex_workshop_raw,
            "capex_property_acquisition_raw": self.capex_property_acquisition_raw,
            "non_operating_net_raw": self.non_operating_net_raw,
            "non_operating_expense_raw": self.non_operating_expense_raw,
            "pirate_ransom_raw": self.pirate_ransom_raw,
            "combat_cargo_loss_raw": self.combat_cargo_loss_raw,
            "naval_bounty_income_raw": self.naval_bounty_income_raw,
            "property_disposal_income_raw": self.property_disposal_income_raw,
            "governor_dividend_income_raw": self.governor_dividend_income_raw,
        }

    def export_save_state(self) -> dict[str, int]:
        return {fname: int(getattr(self, fname)) for fname in PNL_FIELD_NAMES}

    @classmethod
    def restore_save_state(cls, st: Mapping[str, Any]) -> PnLBucket:
        b = cls()
        for fname in PNL_FIELD_NAMES:
            setattr(b, fname, int(st.get(fname, 0)))
        return b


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
        # 大帳房 2.0：僅為玩家啟用（AI 零額外環狀記憶體開銷）
        self._accounting_day_index: int = 0
        self._player_account: AccountId | None = None
        self._player_has_prev_snapshot: bool = False
        self._player_prev_snap_cum_revenue_raw: int = 0
        self._player_prev_snap_cum_net_profit_raw: int = 0
        self._player_history_ring: PlayerDailyHistoryRing = PlayerDailyHistoryRing()
        self._player_division_buckets: dict[str, PnLBucket] = {
            div_id: PnLBucket() for div_id in PLAYER_DIVISIONS
        }
        self._player_port_pnl: dict[str, PnLBucket] = {}
        self._player_cross_sea_pnl: PnLBucket = PnLBucket()
        self._player_housing_port_pnl: dict[str, _HousingPortPnL] = {}
        self._player_total_rolling: _RollingIntRing = _RollingIntRing(
            HISTORY_LONG_WINDOW_DAYS
        )
        self._player_division_rolling: dict[str, _RollingIntRing] = {
            div_id: _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
            for div_id in PLAYER_DIVISIONS
        }
        self._player_port_rolling: dict[str, _RollingIntRing] = {}
        self._player_cross_sea_rolling: _RollingIntRing = _RollingIntRing(
            HISTORY_LONG_WINDOW_DAYS
        )
        self._player_housing_port_rolling: dict[str, _RollingIntRing] = {}
        self._player_fleet_rolling: dict[str, _RollingIntRing] = {}
        self._player_retired_fleet_rolling: _RollingIntRing = _RollingIntRing(
            HISTORY_LONG_WINDOW_DAYS
        )
        self._player_workshop_group_rolling: dict[str, _RollingIntRing] = {}

    @property
    def money_scale(self) -> int:
        return self._money_scale

    @property
    def qty_scale(self) -> int:
        return self._qty_scale

    @property
    def accounting_day_index(self) -> int:
        return self._accounting_day_index

    def set_accounting_day(self, day_index: int) -> None:
        """設定目前入帳日索引（供日增量滾動環精準對齊 30 日／360 日視窗）。"""
        d = int(day_index)
        self._accounting_day_index = d
        self._prune_player_rolling_rings(d - (HISTORY_LONG_WINDOW_DAYS - 1))

    def _prune_player_rolling_rings(self, min_day: int) -> None:
        self._player_total_rolling.prune_before(min_day)
        for ring in self._player_division_rolling.values():
            ring.prune_before(min_day)
        for ring in self._player_port_rolling.values():
            ring.prune_before(min_day)
        self._player_cross_sea_rolling.prune_before(min_day)
        for ring in self._player_housing_port_rolling.values():
            ring.prune_before(min_day)
        for ring in self._player_fleet_rolling.values():
            ring.prune_before(min_day)
        self._player_retired_fleet_rolling.prune_before(min_day)
        for ring in self._player_workshop_group_rolling.values():
            ring.prune_before(min_day)

    @staticmethod
    def _city_id_from_account(
        acct: AccountId | None, override_city_id: str | None = None
    ) -> str | None:
        if override_city_id:
            return override_city_id
        if acct is not None and acct.account_type in (
            AccountType.CITY,
            AccountType.CITY_TREASURY,
            AccountType.CITY_LORD,
        ):
            return acct.entity_id
        return None

    @staticmethod
    def _city_id_from_transfers(
        revenue_transfers: Iterable[tuple[AccountId, Money]],
        override_city_id: str | None = None,
    ) -> str | None:
        if override_city_id:
            return override_city_id
        for recipient, _ in revenue_transfers:
            if recipient.account_type in (AccountType.CITY_TREASURY, AccountType.CITY):
                return recipient.entity_id
        return None

    def _route_player_delta(
        self,
        account_id: AccountId,
        field_name: str,
        delta_raw: int,
        division_id: str,
        city_id: str | None = None,
    ) -> None:
        if delta_raw == 0 or account_id.account_type is not AccountType.PLAYER:
            return
        self._player_account = account_id
        day = self._accounting_day_index
        div_b = self._player_division_buckets[division_id]
        setattr(div_b, field_name, getattr(div_b, field_name) + delta_raw)
        self._player_division_rolling[division_id].add(day, field_name, delta_raw)
        if city_id:
            pb = self._player_port_pnl.get(city_id)
            if pb is None:
                pb = PnLBucket()
                self._player_port_pnl[city_id] = pb
            setattr(pb, field_name, getattr(pb, field_name) + delta_raw)
            pr = self._player_port_rolling.get(city_id)
            if pr is None:
                pr = _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
                self._player_port_rolling[city_id] = pr
            pr.add(day, field_name, delta_raw)
        else:
            cs = self._player_cross_sea_pnl
            setattr(cs, field_name, getattr(cs, field_name) + delta_raw)
            self._player_cross_sea_rolling.add(day, field_name, delta_raw)
        self._player_total_rolling.add(day, field_name, delta_raw)

    def _route_player_fleet_rolling(
        self,
        account_id: AccountId,
        fleet_id: str | None,
        field_name: str,
        delta_raw: int,
    ) -> None:
        if (
            delta_raw == 0
            or not fleet_id
            or account_id.account_type is not AccountType.PLAYER
        ):
            return
        self._player_account = account_id
        fr = self._player_fleet_rolling.get(fleet_id)
        if fr is None:
            fr = _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
            self._player_fleet_rolling[fleet_id] = fr
        fr.add(self._accounting_day_index, field_name, delta_raw)

    def _route_player_housing_port(
        self,
        account_id: AccountId,
        city_id: str,
        field_name: str,
        delta_raw: int,
    ) -> None:
        if (
            delta_raw == 0
            or not city_id
            or account_id.account_type is not AccountType.PLAYER
        ):
            return
        self._player_account = account_id
        hp = self._player_housing_port_pnl.get(city_id)
        if hp is None:
            hp = _HousingPortPnL()
            self._player_housing_port_pnl[city_id] = hp
        setattr(hp, field_name, getattr(hp, field_name) + delta_raw)
        hr = self._player_housing_port_rolling.get(city_id)
        if hr is None:
            hr = _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
            self._player_housing_port_rolling[city_id] = hr
        hr.add(self._accounting_day_index, field_name, delta_raw)

    def _route_player_ws_group_rolling(
        self,
        account_id: AccountId,
        city_id: str,
        recipe_id: str,
        field_name: str,
        delta_raw: int,
    ) -> None:
        if delta_raw == 0 or account_id.account_type is not AccountType.PLAYER:
            return
        self._player_account = account_id
        gkey = f"{city_id}|{recipe_id}"
        gr = self._player_workshop_group_rolling.get(gkey)
        if gr is None:
            gr = _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
            self._player_workshop_group_rolling[gkey] = gr
        gr.add(self._accounting_day_index, field_name, delta_raw)

    def _period_window_bounds(self, period_id: str) -> tuple[int, int]:
        end_day = self._accounting_day_index
        if period_id == PERIOD_DAYS_30:
            return (end_day - (HISTORY_SHORT_WINDOW_DAYS - 1), end_day)
        if period_id == PERIOD_DAYS_360:
            return (end_day - (HISTORY_LONG_WINDOW_DAYS - 1), end_day)
        raise ValueError(f"Unsupported windowed period_id: {period_id}")

    def _resolve_player_account(
        self, world: Any = None, player_account: AccountId | None = None
    ) -> AccountId | None:
        if player_account is not None:
            self._player_account = player_account
            return player_account
        if self._player_account is not None:
            return self._player_account
        if world is not None and hasattr(world, "ledger"):
            for acct in world.ledger.list_accounts():
                if acct.account_type is AccountType.PLAYER:
                    self._player_account = acct
                    return acct
        return None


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
        city_id: str | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(city_account, city_id)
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
        if city_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                city_account, "sales_revenue_raw", trade_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )
            self._route_player_delta(
                city_account, "cogs_raw", city_cogs_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )
        if city_tax_raw > 0:
            if city_tax_account is None or city_tax_account == city_account:
                c_b.city_tax_income_raw += city_tax_raw
                if city_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        city_account, "city_tax_income_raw", city_tax_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
            else:
                ct_b = acct_buckets.get(city_tax_account)
                if ct_b is None:
                    ct_b = self._acct_bucket(city_tax_account)
                ct_b.city_tax_income_raw += city_tax_raw
                if city_tax_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        city_tax_account, "city_tax_income_raw", city_tax_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )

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
            if gov_type is AccountType.PLAYER:
                self._route_player_delta(
                    gov_account, "gov_tax_income_raw", gov_tax_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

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
                if buyer_type is AccountType.PLAYER:
                    self._route_player_delta(
                        buyer_account, "trade_tax_raw", total_tax, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_fleet_rolling(
                        buyer_account, fleet_id, "trade_tax_raw", total_tax
                    )
            elif buyer_type is AccountType.TRADER or buyer_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(buyer_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[buyer_account] = nf
                nf.trade_tax_raw += total_tax
                if buyer_type is AccountType.PLAYER:
                    self._route_player_delta(
                        buyer_account, "trade_tax_raw", total_tax, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )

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
        city_id: str | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(city_account, city_id)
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
                if seller_type is AccountType.PLAYER:
                    self._route_player_delta(
                        seller_account, "sales_revenue_raw", trade_amount_raw, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "cogs_raw", seller_cogs_raw, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "trade_tax_raw", total_tax, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_fleet_rolling(
                        seller_account, fleet_id, "sales_revenue_raw", trade_amount_raw
                    )
                    self._route_player_fleet_rolling(
                        seller_account, fleet_id, "cogs_raw", seller_cogs_raw
                    )
                    self._route_player_fleet_rolling(
                        seller_account, fleet_id, "trade_tax_raw", total_tax
                    )
            elif seller_type is AccountType.TRADER or seller_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(seller_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[seller_account] = nf
                nf.sales_revenue_raw += trade_amount_raw
                nf.cogs_raw += seller_cogs_raw
                nf.trade_tax_raw += total_tax
                if seller_type is AccountType.PLAYER:
                    self._route_player_delta(
                        seller_account, "sales_revenue_raw", trade_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "cogs_raw", seller_cogs_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "trade_tax_raw", total_tax, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )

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
            if target_tax_acct.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    target_tax_acct, "city_tax_income_raw", city_tax_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )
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
            if gov_type is AccountType.PLAYER:
                self._route_player_delta(
                    gov_account, "gov_tax_income_raw", gov_tax_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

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
        city_id: str | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(city_account, city_id)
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
                if seller_type is AccountType.PLAYER:
                    self._route_player_delta(
                        seller_account, "sales_revenue_raw", gross_amount_raw, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "cogs_raw", seller_cogs_raw, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "trade_tax_raw", total_tax, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_fleet_rolling(
                        seller_account, fleet_id, "sales_revenue_raw", gross_amount_raw
                    )
                    self._route_player_fleet_rolling(
                        seller_account, fleet_id, "cogs_raw", seller_cogs_raw
                    )
                    self._route_player_fleet_rolling(
                        seller_account, fleet_id, "trade_tax_raw", total_tax
                    )
            elif seller_type is AccountType.TRADER or seller_type is AccountType.PLAYER:
                nf = self._owner_non_fleet_buckets.get(seller_account)
                if nf is None:
                    nf = PnLBucket()
                    self._owner_non_fleet_buckets[seller_account] = nf
                nf.sales_revenue_raw += gross_amount_raw
                nf.cogs_raw += seller_cogs_raw
                nf.trade_tax_raw += total_tax
                if seller_type is AccountType.PLAYER:
                    self._route_player_delta(
                        seller_account, "sales_revenue_raw", gross_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "cogs_raw", seller_cogs_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
                    self._route_player_delta(
                        seller_account, "trade_tax_raw", total_tax, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )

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
                if buyer_type is AccountType.PLAYER:
                    div_id = (
                        DIVISION_HOUSING
                        if construction_kind == ConstructionKind.HOUSING.value
                        else DIVISION_WORKSHOP
                    )
                    self._route_player_delta(
                        buyer_account,
                        "capex_construction_materials_raw",
                        gross_amount_raw,
                        div_id,
                        resolved_cid,
                    )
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
                if buyer_type is AccountType.PLAYER:
                    self._route_player_delta(
                        buyer_account,
                        "cogs_raw",
                        gross_amount_raw,
                        DIVISION_WAREHOUSE_OTHER,
                        resolved_cid,
                    )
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
            if buyer_type is AccountType.PLAYER:
                self._route_player_delta(
                    buyer_account,
                    "non_operating_expense_raw",
                    gross_amount_raw,
                    DIVISION_WAREHOUSE_OTHER,
                    resolved_cid,
                )

        if city_tax_raw > 0:
            c_b = (
                city_buckets.get(city_account.entity_id)
                if city_account.account_type is AccountType.CITY
                else acct_buckets.get(city_account)
            )
            if c_b is None:
                c_b = self._acct_bucket(city_account)
            c_b.city_tax_income_raw += city_tax_raw
            if city_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    city_account, "city_tax_income_raw", city_tax_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )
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
            if gov_type is AccountType.PLAYER:
                self._route_player_delta(
                    gov_account, "gov_tax_income_raw", gov_tax_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0


    def record_ship_repair(
        self,
        *,
        payer_account: AccountId,
        fleet_id: str,
        net_paid_raw: int,
        revenue_transfers: Iterable[tuple[AccountId, Money]],
        city_id: str | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_transfers(revenue_transfers, city_id)
        if net_paid_raw > 0 and payer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(payer_account).ship_repair_raw += net_paid_raw
            fb = self._fleet_or_non_fleet_bucket(payer_account, fleet_id)
            if fb is not None:
                fb.ship_repair_raw += net_paid_raw
            if payer_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    payer_account, "ship_repair_raw", net_paid_raw, DIVISION_FLEET, resolved_cid
                )
                self._route_player_fleet_rolling(
                    payer_account, fleet_id, "ship_repair_raw", net_paid_raw
                )

        for recipient, amount in revenue_transfers:
            if amount.raw <= 0 or recipient.account_type is AccountType.MARS_POOL:
                continue
            self._acct_bucket(recipient).repair_income_raw += amount.raw
            nf = self._fleet_or_non_fleet_bucket(recipient, None)
            if nf is not None:
                nf.repair_income_raw += amount.raw
            if recipient.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    recipient, "repair_income_raw", amount.raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_harbor_lighterage(
        self,
        *,
        payer_account: AccountId,
        fleet_id: str,
        net_paid_raw: int,
        revenue_transfers: Iterable[tuple[AccountId, Money]],
        city_id: str | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_transfers(revenue_transfers, city_id)
        if net_paid_raw > 0 and payer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(payer_account).lighterage_fee_raw += net_paid_raw
            fb = self._fleet_or_non_fleet_bucket(payer_account, fleet_id)
            if fb is not None:
                fb.lighterage_fee_raw += net_paid_raw
            if payer_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    payer_account, "lighterage_fee_raw", net_paid_raw, DIVISION_FLEET, resolved_cid
                )
                self._route_player_fleet_rolling(
                    payer_account, fleet_id, "lighterage_fee_raw", net_paid_raw
                )

        for recipient, amount in revenue_transfers:
            if amount.raw <= 0 or recipient.account_type is AccountType.MARS_POOL:
                continue
            self._acct_bucket(recipient).lighterage_income_raw += amount.raw
            nf = self._fleet_or_non_fleet_bucket(recipient, None)
            if nf is not None:
                nf.lighterage_income_raw += amount.raw
            if recipient.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    recipient, "lighterage_income_raw", amount.raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_ship_purchase(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        cost_raw: int,
        city_id: str | None = None,
    ) -> None:
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        if cost_raw > 0 and owner_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(owner_account).capex_ship_purchase_raw += cost_raw
            fb = self._fleet_or_non_fleet_bucket(owner_account, fleet_id)
            if fb is not None:
                fb.capex_ship_purchase_raw += cost_raw
            if owner_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    owner_account, "capex_ship_purchase_raw", cost_raw, DIVISION_FLEET, city_id
                )
                self._route_player_fleet_rolling(
                    owner_account, fleet_id, "capex_ship_purchase_raw", cost_raw
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipbuilding_prepayment(
        self,
        *,
        buyer_account: AccountId,
        target_fleet_id: str | None,
        dockyard_account: AccountId,
        amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        """造船下單全額預付：買方計入 CapEx、船塢業主計入造船營業收入。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(dockyard_account, city_id)
        if amount_raw > 0:
            if buyer_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(buyer_account).capex_ship_purchase_raw += amount_raw
                fb = self._fleet_or_non_fleet_bucket(buyer_account, target_fleet_id)
                if fb is not None:
                    fb.capex_ship_purchase_raw += amount_raw
                if buyer_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        buyer_account, "capex_ship_purchase_raw", amount_raw, DIVISION_FLEET, resolved_cid
                    )
                    self._route_player_fleet_rolling(
                        buyer_account, target_fleet_id, "capex_ship_purchase_raw", amount_raw
                    )
            if dockyard_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(dockyard_account).shipbuilding_income_raw += amount_raw
                nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
                if nf is not None:
                    nf.shipbuilding_income_raw += amount_raw
                if dockyard_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        dockyard_account, "shipbuilding_income_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipyard_direct_material_buy(
        self,
        *,
        city_account: AccountId,
        buyer_account: AccountId,
        trade_amount_raw: int,
        city_cogs_raw: int,
        city_id: str | None = None,
    ) -> None:
        """船塢向本城倉庫直購安全底倉以上實體建材：城市認列銷貨營收／COGS，船塢認列直接原料 COGS。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(city_account, city_id)
        c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += trade_amount_raw
        c_b.cogs_raw += city_cogs_raw
        if city_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                city_account, "sales_revenue_raw", trade_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )
            self._route_player_delta(
                city_account, "cogs_raw", city_cogs_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )

        if buyer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(buyer_account).cogs_raw += trade_amount_raw
            nf = self._fleet_or_non_fleet_bucket(buyer_account, None)
            if nf is not None:
                nf.cogs_raw += trade_amount_raw
            if buyer_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    buyer_account, "cogs_raw", trade_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_official_procurement_direct_buy(
        self,
        *,
        city_account: AccountId,
        gov_account: AccountId,
        trade_amount_raw: int,
        city_cogs_raw: int,
        city_id: str | None = None,
    ) -> None:
        """官府採辦向產地市場直購過剩現貨：城市認列銷貨營收／COGS，GOV 認列非營業支出。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(city_account, city_id)
        c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += trade_amount_raw
        c_b.cogs_raw += city_cogs_raw
        if city_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                city_account, "sales_revenue_raw", trade_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )
            self._route_player_delta(
                city_account, "cogs_raw", city_cogs_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )

        if gov_account.account_type is not AccountType.MARS_POOL:
            g_b = (
                self._gov_buckets.get(gov_account.entity_id)
                if gov_account.account_type is AccountType.GOV
                else self._acct_buckets.get(gov_account)
            )
            if g_b is None:
                g_b = self._acct_bucket(gov_account)
            g_b.non_operating_expense_raw += trade_amount_raw
            if gov_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    gov_account, "non_operating_expense_raw", trade_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipbuilding_ordnance_cost(
        self,
        *,
        dockyard_account: AccountId,
        cost_raw: int,
        city_id: str | None = None,
    ) -> None:
        """未啟用軍械於上船台瞬間外包支付火星池：即時認列船塢造船 COGS。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(dockyard_account, city_id)
        if cost_raw > 0 and dockyard_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(dockyard_account).cogs_raw += cost_raw
            nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
            if nf is not None:
                nf.cogs_raw += cost_raw
            if dockyard_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    dockyard_account, "cogs_raw", cost_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_shipbuilding_margin_split(
        self,
        *,
        dockyard_account: AccountId,
        recipient_account: AccountId,
        amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        """完工交船後若設有城市／政權／火星池造船淨利分帳，同步移轉造船收入歸屬。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(dockyard_account, city_id)
        if amount_raw > 0:
            if dockyard_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(dockyard_account).shipbuilding_income_raw -= amount_raw
                nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
                if nf is not None:
                    nf.shipbuilding_income_raw -= amount_raw
                if dockyard_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        dockyard_account, "shipbuilding_income_raw", -amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
            if recipient_account.account_type is not AccountType.MARS_POOL:
                self._acct_bucket(recipient_account).shipbuilding_income_raw += amount_raw
                nf = self._fleet_or_non_fleet_bucket(recipient_account, None)
                if nf is not None:
                    nf.shipbuilding_income_raw += amount_raw
                if recipient_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        recipient_account, "shipbuilding_income_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )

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
        city_id: str | None = None,
    ) -> None:
        """開工前退單雙邊會計沖銷：船塢減記造船收入 R；買方沖回全部 CapEx P 並認列業外報廢損失 L。"""
        if prepaid_raw != refund_raw + sunk_loss_raw:
            raise ValueError(
                f"Cancellation accounting mismatch: prepaid={prepaid_raw} != "
                f"refund={refund_raw} + sunk={sunk_loss_raw}"
            )
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(dockyard_account, city_id)
        if refund_raw > 0 and dockyard_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(dockyard_account).shipbuilding_income_raw -= refund_raw
            nf = self._fleet_or_non_fleet_bucket(dockyard_account, None)
            if nf is not None:
                nf.shipbuilding_income_raw -= refund_raw
            if dockyard_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    dockyard_account, "shipbuilding_income_raw", -refund_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )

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
            if buyer_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    buyer_account, "capex_ship_purchase_raw", -prepaid_raw, DIVISION_FLEET, resolved_cid
                )
                self._route_player_delta(
                    buyer_account, "non_operating_expense_raw", sunk_loss_raw, DIVISION_FLEET, resolved_cid
                )
                if capex_fleet_id is not None:
                    if capex_fleet_id in self._fleet_buckets:
                        self._route_player_fleet_rolling(
                            buyer_account, capex_fleet_id, "capex_ship_purchase_raw", -prepaid_raw
                        )
                        self._route_player_fleet_rolling(
                            buyer_account, capex_fleet_id, "non_operating_expense_raw", sunk_loss_raw
                        )
                    else:
                        self._player_retired_fleet_rolling.add(
                            self._accounting_day_index, "capex_ship_purchase_raw", -prepaid_raw
                        )
                        self._player_retired_fleet_rolling.add(
                            self._accounting_day_index, "non_operating_expense_raw", sunk_loss_raw
                        )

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

        from_is_active = from_fleet_id is not None and from_fleet_id in self._fleet_buckets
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
            if owner_account.account_type is AccountType.PLAYER:
                if from_is_active and from_fleet_id is not None:
                    self._route_player_fleet_rolling(
                        owner_account, from_fleet_id, "capex_ship_purchase_raw", -amount_raw
                    )
                elif from_fleet_id is not None:
                    self._player_retired_fleet_rolling.add(
                        self._accounting_day_index, "capex_ship_purchase_raw", -amount_raw
                    )
                self._route_player_fleet_rolling(
                    owner_account, to_fleet_id, "capex_ship_purchase_raw", amount_raw
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_construction_cash(
        self,
        *,
        owner_account: AccountId,
        cash_cost_raw: int,
        is_housing_construction: bool = False,
        city_id: str | None = None,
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
            if owner_account.account_type is AccountType.PLAYER:
                div_id = DIVISION_HOUSING if is_housing_construction else DIVISION_WORKSHOP
                self._route_player_delta(
                    owner_account, "capex_construction_cash_raw", cash_cost_raw, div_id, city_id
                )

        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_treasury_tribute(
        self,
        *,
        treasury_account: AccountId,
        gov_account: AccountId,
        amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        if amount_raw <= 0:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0
        resolved_cid = self._city_id_from_account(treasury_account, city_id)
        self._acct_bucket(treasury_account).non_operating_expense_raw += amount_raw
        self._acct_bucket(gov_account).non_operating_net_raw += amount_raw
        if treasury_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                treasury_account, "non_operating_expense_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )
        if gov_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                gov_account, "non_operating_net_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_land_rent_transfer(
        self,
        *,
        payer_account: AccountId,
        recipient_account: AccountId,
        amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        if amount_raw <= 0:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0
        resolved_cid = self._city_id_from_account(recipient_account, city_id)
        if payer_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(payer_account).land_rent_raw += amount_raw
            nf = self._fleet_or_non_fleet_bucket(payer_account, None)
            if nf is not None:
                nf.land_rent_raw += amount_raw
            if payer_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    payer_account, "land_rent_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )
        if recipient_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(recipient_account).land_rent_income_raw += amount_raw
            if recipient_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    recipient_account, "land_rent_income_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_property_acquisition(
        self,
        *,
        buyer_account: AccountId,
        seller_account: AccountId,
        amount_raw: int,
        city_id: str | None = None,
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
                if buyer_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        buyer_account, "capex_property_acquisition_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, city_id
                    )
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
                if seller_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        seller_account, "non_operating_net_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, city_id
                    )
                    self._route_player_delta(
                        seller_account, "property_disposal_income_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, city_id
                    )
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def record_governor_dividend(
        self,
        *,
        treasury_account: AccountId,
        governor_account: AccountId,
        amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        """記錄商首轄港稅租分紅：公庫計業外支出、商首計業外淨收入，維持三大對帳 0 raw 且不污染營業毛利。"""
        if amount_raw <= 0:
            return
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0
        resolved_cid = self._city_id_from_account(treasury_account, city_id)
        if treasury_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(treasury_account).non_operating_expense_raw += amount_raw
            if treasury_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    treasury_account, "non_operating_expense_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                )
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
                if governor_account.account_type is AccountType.PLAYER:
                    self._route_player_delta(
                        governor_account, "non_operating_net_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
                    self._route_player_delta(
                        governor_account, "governor_dividend_income_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
                    )
        if timings is not None:
            timings["accounting_pnl_aggregation"] += _perf_counter() - t0

    def _ensure_fleet_bucket(self, owner_account: AccountId, fleet_id: str) -> PnLBucket:
        fb = self._fleet_buckets.get(fleet_id)
        if fb is None:
            fb = PnLBucket()
            self._fleet_buckets[fleet_id] = fb
            self._fleet_owners[fleet_id] = owner_account
        return fb

    def register_fleet_owner(
        self, fleet_id: str, owner_account: AccountId
    ) -> None:
        if not fleet_id or owner_account.account_type is AccountType.MARS_POOL:
            return
        self._ensure_fleet_bucket(owner_account, fleet_id)

    def record_sailor_recruitment(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        if amount_raw <= 0 or owner_account.account_type is AccountType.MARS_POOL:
            return
        self._acct_bucket(owner_account).sailor_recruitment_raw += amount_raw
        self._ensure_fleet_bucket(owner_account, fleet_id).sailor_recruitment_raw += amount_raw
        if owner_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                owner_account, "sailor_recruitment_raw", amount_raw, DIVISION_FLEET, city_id
            )
            self._route_player_fleet_rolling(
                owner_account, fleet_id, "sailor_recruitment_raw", amount_raw
            )

    def record_armory_warehouse_pull(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        ex_tax_cost_raw: int,
        city_id: str | None = None,
    ) -> None:
        if ex_tax_cost_raw <= 0 or owner_account.account_type is AccountType.MARS_POOL:
            return
        # 商棧轉配發即核銷：庫存減少 ex_tax_cost_raw，OpEx 增加 ex_tax_cost_raw，現金不變 -> cash_delta - expected == 0
        self._acct_bucket(owner_account).armory_supply_raw += ex_tax_cost_raw
        self._ensure_fleet_bucket(owner_account, fleet_id).armory_supply_raw += ex_tax_cost_raw
        if owner_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                owner_account, "armory_supply_raw", ex_tax_cost_raw, DIVISION_FLEET, city_id
            )
            self._route_player_fleet_rolling(
                owner_account, fleet_id, "armory_supply_raw", ex_tax_cost_raw
            )

    def record_armory_market_buy(
        self,
        *,
        buyer_account: AccountId,
        fleet_id: str,
        trade_amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        # mkt.buy_from_city 已透過 record_market_buy 記妥買方 trade_tax 與賣方營收／COGS／稅收；
        # 買方購買 weapons 當場配發即核銷（buyer_warehouse=None，inv_delta=0），故僅補記 OpEx.armory_supply_raw
        if trade_amount_raw <= 0 or buyer_account.account_type is AccountType.MARS_POOL:
            return
        self._acct_bucket(buyer_account).armory_supply_raw += trade_amount_raw
        self._ensure_fleet_bucket(buyer_account, fleet_id).armory_supply_raw += trade_amount_raw
        if buyer_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                buyer_account, "armory_supply_raw", trade_amount_raw, DIVISION_FLEET, city_id
            )
            self._route_player_fleet_rolling(
                buyer_account, fleet_id, "armory_supply_raw", trade_amount_raw
            )

    def record_pirate_ransom(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        ransom_cash_raw: int,
        city_id: str | None = None,
    ) -> None:
        if ransom_cash_raw <= 0 or owner_account.account_type is AccountType.MARS_POOL:
            return
        ob = self._acct_bucket(owner_account)
        fb = self._ensure_fleet_bucket(owner_account, fleet_id)
        ob.pirate_ransom_raw += ransom_cash_raw
        ob.non_operating_expense_raw += ransom_cash_raw
        fb.pirate_ransom_raw += ransom_cash_raw
        fb.non_operating_expense_raw += ransom_cash_raw
        if owner_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                owner_account, "pirate_ransom_raw", ransom_cash_raw, DIVISION_FLEET, city_id
            )
            self._route_player_delta(
                owner_account, "non_operating_expense_raw", ransom_cash_raw, DIVISION_FLEET, city_id
            )
            self._route_player_fleet_rolling(
                owner_account, fleet_id, "pirate_ransom_raw", ransom_cash_raw
            )
            self._route_player_fleet_rolling(
                owner_account, fleet_id, "non_operating_expense_raw", ransom_cash_raw
            )

    def record_combat_cargo_loss(
        self,
        *,
        owner_account: AccountId,
        fleet_id: str,
        lost_ex_tax_cost_raw: int,
        city_id: str | None = None,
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
        if owner_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                owner_account, "combat_cargo_loss_raw", lost_ex_tax_cost_raw, DIVISION_FLEET, city_id
            )
            self._route_player_delta(
                owner_account, "non_operating_expense_raw", lost_ex_tax_cost_raw, DIVISION_FLEET, city_id
            )
            self._route_player_fleet_rolling(
                owner_account, fleet_id, "combat_cargo_loss_raw", lost_ex_tax_cost_raw
            )
            self._route_player_fleet_rolling(
                owner_account, fleet_id, "non_operating_expense_raw", lost_ex_tax_cost_raw
            )

    def record_naval_bounty(
        self,
        *,
        gov_account: AccountId,
        recipient_account: AccountId,
        fleet_id: str,
        amount_raw: int,
        city_id: str | None = None,
    ) -> None:
        if amount_raw <= 0:
            return
        if gov_account.account_type is not AccountType.MARS_POOL:
            self._acct_bucket(gov_account).non_operating_expense_raw += amount_raw
            if gov_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    gov_account, "non_operating_expense_raw", amount_raw, DIVISION_WAREHOUSE_OTHER, city_id
                )
        if recipient_account.account_type is not AccountType.MARS_POOL:
            ob = self._acct_bucket(recipient_account)
            fb = self._ensure_fleet_bucket(recipient_account, fleet_id)
            ob.naval_bounty_income_raw += amount_raw
            ob.non_operating_net_raw += amount_raw
            fb.naval_bounty_income_raw += amount_raw
            fb.non_operating_net_raw += amount_raw
            if recipient_account.account_type is AccountType.PLAYER:
                self._route_player_delta(
                    recipient_account, "naval_bounty_income_raw", amount_raw, DIVISION_FLEET, city_id
                )
                self._route_player_delta(
                    recipient_account, "non_operating_net_raw", amount_raw, DIVISION_FLEET, city_id
                )
                self._route_player_fleet_rolling(
                    recipient_account, fleet_id, "naval_bounty_income_raw", amount_raw
                )
                self._route_player_fleet_rolling(
                    recipient_account, fleet_id, "non_operating_net_raw", amount_raw
                )

    def retire_fleet_bucket(self, *, owner_account: AccountId, fleet_id: str) -> None:
        fb = self._fleet_buckets.pop(fleet_id, None)
        self._fleet_owners.pop(fleet_id, None)
        if fb is not None:
            ret = self._retired_fleet_buckets.get(owner_account)
            if ret is None:
                ret = PnLBucket()
                self._retired_fleet_buckets[owner_account] = ret
            ret.add_from(fb)
        if owner_account.account_type is AccountType.PLAYER:
            fr = self._player_fleet_rolling.pop(fleet_id, None)
            if fr is not None:
                self._player_retired_fleet_rolling.merge_from(fr)

    def record_construction_material_pull(
        self,
        *,
        owner_account: AccountId,
        material_cost_raw: int,
        is_housing_construction: bool = False,
        city_id: str | None = None,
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
            if owner_account.account_type is AccountType.PLAYER:
                div_id = DIVISION_HOUSING if is_housing_construction else DIVISION_WORKSHOP
                self._route_player_delta(
                    owner_account, "capex_construction_materials_raw", material_cost_raw, div_id, city_id
                )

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
        city_id: str | None = None,
    ) -> None:
        """城主／市政向本城倉庫直購安全底倉以上之城建建材：市場認列銷貨／COGS，買方認列城建 CapEx。"""
        timings = self._phase_timings
        t0 = _perf_counter() if timings is not None else 0.0

        resolved_cid = self._city_id_from_account(city_account, city_id)
        c_b = self._acct_bucket(city_account)
        c_b.sales_revenue_raw += trade_amount_raw
        c_b.cogs_raw += city_cogs_raw
        if city_account.account_type is AccountType.PLAYER:
            self._route_player_delta(
                city_account, "sales_revenue_raw", trade_amount_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )
            self._route_player_delta(
                city_account, "cogs_raw", city_cogs_raw, DIVISION_WAREHOUSE_OTHER, resolved_cid
            )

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
            if buyer_account.account_type is AccountType.PLAYER:
                div_id = DIVISION_HOUSING if is_housing_construction else DIVISION_WORKSHOP
                self._route_player_delta(
                    buyer_account, "capex_construction_materials_raw", trade_amount_raw, div_id, resolved_cid
                )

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

        is_player = owner_account.account_type is AccountType.PLAYER
        for fid in fleet_ids:
            fb = self._fleet_buckets.pop(fid, None)
            self._fleet_owners.pop(fid, None)
            if fb is not None:
                retired.add_from(fb)
            if is_player:
                fr = self._player_fleet_rolling.pop(fid, None)
                if fr is not None:
                    self._player_retired_fleet_rolling.merge_from(fr)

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
        if city_type is AccountType.PLAYER:
            self._route_player_delta(
                city_account, "sales_revenue_raw", res_rev_raw, DIVISION_WAREHOUSE_OTHER, city_id
            )
            self._route_player_delta(
                city_account, "cogs_raw", res_cogs_raw, DIVISION_WAREHOUSE_OTHER, city_id
            )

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
                            if r_at is AccountType.PLAYER:
                                self._route_player_delta(
                                    rent_acct, "rent_income_raw", r_raw, DIVISION_HOUSING, city_id
                                )
                                self._route_player_housing_port(
                                    rent_acct, city_id, "rent_revenue_raw", r_raw
                                )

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
                        if recp.account_type is AccountType.PLAYER:
                            self._route_player_delta(
                                recp, "land_rent_income_raw", tot_lr, DIVISION_WAREHOUSE_OTHER, city_id
                            )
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
                            if lr_ot is AccountType.PLAYER:
                                if h_tot != 0:
                                    self._route_player_delta(
                                        lr_owner, "land_rent_raw", h_tot, DIVISION_HOUSING, city_id
                                    )
                                    self._route_player_housing_port(
                                        lr_owner, city_id, "land_rent_raw", h_tot
                                    )
                                if w_tot != 0:
                                    self._route_player_delta(
                                        lr_owner, "land_rent_raw", w_tot, DIVISION_WORKSHOP, city_id
                                    )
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
                    if ws_owner.account_type is AccountType.PLAYER:
                        self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "wages_paid_raw", w_paid)
                        if gs.workshop_land_rent_raw > 0:
                            self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "land_rent_raw", gs.workshop_land_rent_raw)
                        self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "workshop_days", gs.workshop_days)
                        if gs.producing_days > 0:
                            self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "producing_days", gs.producing_days)
                        if out_raw > 0:
                            self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "output_qty_raw", out_raw)
                        self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "locked_worker_days", gs.locked_worker_days)
                        self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "max_worker_days", gs.max_worker_days)

                    if gs.market_settled:
                        mkt_in = gs.market_input_cost_raw
                        mkt_out = gs.market_output_revenue_raw
                        city_cogs = gs.city_warehouse_input_cogs_raw
                        if mkt_in > 0:
                            c_b.sales_revenue_raw += mkt_in
                            if city_type is AccountType.PLAYER:
                                self._route_player_delta(
                                    city_account, "sales_revenue_raw", mkt_in, DIVISION_WAREHOUSE_OTHER, city_id
                                )
                        if city_cogs > 0:
                            c_b.cogs_raw += city_cogs
                            if city_type is AccountType.PLAYER:
                                self._route_player_delta(
                                    city_account, "cogs_raw", city_cogs, DIVISION_WAREHOUSE_OTHER, city_id
                                )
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
                                if ws_owner.account_type is AccountType.PLAYER:
                                    self._route_player_delta(
                                        ws_owner, "sales_revenue_raw", mkt_out, DIVISION_WORKSHOP, city_id
                                    )
                                    self._route_player_delta(
                                        ws_owner, "cogs_raw", mkt_in, DIVISION_WORKSHOP, city_id
                                    )
                        gb.internal_output_value_raw += mkt_out
                        gb.internal_input_cost_raw += mkt_in
                        if ws_owner.account_type is AccountType.PLAYER:
                            self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "internal_output_value_raw", mkt_out)
                            self._route_player_ws_group_rolling(ws_owner, city_id, recipe_id, "internal_input_cost_raw", mkt_in)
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
                    if eff_owner.account_type is AccountType.PLAYER:
                        self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "wages_paid_raw", w_paid)
                        if ws_rec.workshop_land_rent_raw > 0:
                            self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "land_rent_raw", ws_rec.workshop_land_rent_raw)
                        self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "workshop_days", 1)
                        if out_raw > 0:
                            self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "producing_days", 1)
                            self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "output_qty_raw", out_raw)
                        self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "locked_worker_days", ws_rec.locked_workers)
                        self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "max_worker_days", ws_rec.max_workers)

                    if ws_rec.market_settled:
                        mkt_in = ws_rec.market_input_cost_raw
                        mkt_out = ws_rec.market_output_revenue_raw
                        city_cogs = ws_rec.city_warehouse_input_cogs_raw
                        if mkt_in > 0:
                            c_b.sales_revenue_raw += mkt_in
                            if city_type is AccountType.PLAYER:
                                self._route_player_delta(
                                    city_account, "sales_revenue_raw", mkt_in, DIVISION_WAREHOUSE_OTHER, city_id
                                )
                        if city_cogs > 0:
                            c_b.cogs_raw += city_cogs
                            if city_type is AccountType.PLAYER:
                                self._route_player_delta(
                                    city_account, "cogs_raw", city_cogs, DIVISION_WAREHOUSE_OTHER, city_id
                                )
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
                                if eff_owner.account_type is AccountType.PLAYER:
                                    self._route_player_delta(
                                        eff_owner, "sales_revenue_raw", mkt_out, DIVISION_WORKSHOP, city_id
                                    )
                                    self._route_player_delta(
                                        eff_owner, "cogs_raw", mkt_in, DIVISION_WORKSHOP, city_id
                                    )
                        gb.internal_output_value_raw += mkt_out
                        gb.internal_input_cost_raw += mkt_in
                        if eff_owner.account_type is AccountType.PLAYER:
                            self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "internal_output_value_raw", mkt_out)
                            self._route_player_ws_group_rolling(eff_owner, city_id, recipe_id, "internal_input_cost_raw", mkt_in)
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
                if city_type is AccountType.PLAYER:
                    self._route_player_delta(
                        city_account, "workshop_wages_raw", city_wages_raw, DIVISION_WORKSHOP, city_id
                    )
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
                            if w_at is AccountType.PLAYER:
                                self._route_player_delta(
                                    ws_owner, "workshop_wages_raw", w_raw, DIVISION_WORKSHOP, city_id
                                )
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
                            if lr_at is AccountType.PLAYER:
                                self._route_player_delta(
                                    ws_owner, "land_rent_raw", -cap_lr_raw, DIVISION_WORKSHOP, city_id
                                )

            # 僅針對今日實際有營運／用料的少量群組做一次當日鎖定市價整數轉移評價
            m_scale = self._money_scale
            q_scale = self._qty_scale
            for gb in city_grp_cache.values():
                d_out = gb._day_out_raw
                if d_out > 0:
                    px = locked_market_prices.get(gb.output_good_id)
                    if px is not None:
                        val_delta = (d_out * px.numerator * m_scale) // (px.denominator * q_scale)
                        gb.internal_output_value_raw += val_delta
                        if gb.owner_account.account_type is AccountType.PLAYER:
                            self._route_player_ws_group_rolling(gb.owner_account, gb.city_id, gb.recipe_id, "internal_output_value_raw", val_delta)
                    gb._day_out_raw = 0
                day_in = gb._day_in_raw
                if day_in:
                    for inp_gid, inp_qty_raw in day_in.items():
                        px = locked_market_prices.get(inp_gid)
                        if px is not None:
                            cost_delta = (inp_qty_raw * px.numerator * m_scale) // (px.denominator * q_scale)
                            gb.internal_input_cost_raw += cost_delta
                            if gb.owner_account.account_type is AccountType.PLAYER:
                                self._route_player_ws_group_rolling(gb.owner_account, gb.city_id, gb.recipe_id, "internal_input_cost_raw", cost_delta)
                    day_in.clear()
            if other_groups is not None:
                for gb in other_groups.values():
                    d_out = gb._day_out_raw
                    if d_out > 0:
                        px = locked_market_prices.get(gb.output_good_id)
                        if px is not None:
                            val_delta = (d_out * px.numerator * m_scale) // (px.denominator * q_scale)
                            gb.internal_output_value_raw += val_delta
                            if gb.owner_account.account_type is AccountType.PLAYER:
                                self._route_player_ws_group_rolling(gb.owner_account, gb.city_id, gb.recipe_id, "internal_output_value_raw", val_delta)
                        gb._day_out_raw = 0
                    day_in = gb._day_in_raw
                    if day_in:
                        for inp_gid, inp_qty_raw in day_in.items():
                            px = locked_market_prices.get(inp_gid)
                            if px is not None:
                                cost_delta = (inp_qty_raw * px.numerator * m_scale) // (px.denominator * q_scale)
                                gb.internal_input_cost_raw += cost_delta
                                if gb.owner_account.account_type is AccountType.PLAYER:
                                    self._route_player_ws_group_rolling(gb.owner_account, gb.city_id, gb.recipe_id, "internal_input_cost_raw", cost_delta)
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
                if owner_type is AccountType.PLAYER:
                    rec_cid = getattr(rec, "city_id", None) or None
                    self._route_player_delta(
                        owner, "crew_wages_raw", amt_raw, DIVISION_FLEET, rec_cid
                    )
                    self._route_player_fleet_rolling(
                        owner, fid, "crew_wages_raw", amt_raw
                    )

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

    # ---------------------------------------------------------------- 大帳房 2.0 玩家歷史環／四分部／分港／對帳／序列化

    @staticmethod
    def _acct_key_str(acct: AccountId) -> str:
        return f"{acct.account_type.value}:{acct.entity_id}"

    @staticmethod
    def _parse_acct_key_str(key_str: str) -> AccountId:
        t_str, e_str = key_str.split(":", 1)
        return AccountId(AccountType(t_str), e_str)

    @staticmethod
    def _calc_materials_base_value_raw(
        materials: Any,
        base_prices: Mapping[str, Any],
        money_scale: int,
        qty_scale: int,
    ) -> int:
        if not materials or not base_prices:
            return 0
        total = 0
        items: Iterable[tuple[str, int]] = ()
        if isinstance(materials, Mapping):
            items = [(str(k), int(v)) for k, v in materials.items()]
        elif isinstance(materials, (list, tuple)):
            parsed: list[tuple[str, int]] = []
            for row in materials:
                if isinstance(row, (list, tuple)) and len(row) >= 2:
                    parsed.append((str(row[0]), int(row[1])))
                elif isinstance(row, Mapping):
                    gid = str(row.get("good_id", ""))
                    qty = int(row.get("qty_raw", row.get("quantity_raw", 0)))
                    if gid:
                        parsed.append((gid, qty))
            items = parsed
        for gid, qty_raw in items:
            if qty_raw <= 0:
                continue
            bp = base_prices.get(gid)
            if bp is None:
                continue
            if isinstance(bp, Fraction):
                num = qty_raw * bp.numerator * money_scale
                den = bp.denominator * qty_scale
                total += num // den
            elif isinstance(bp, int):
                total += (qty_raw * bp * money_scale) // qty_scale
            else:
                try:
                    bp_f = Fraction(str(bp))
                    total += (qty_raw * bp_f.numerator * money_scale) // (
                        bp_f.denominator * qty_scale
                    )
                except (ValueError, ZeroDivisionError):
                    continue
        return total

    @staticmethod
    def _normalize_account_ref(acct_ref: Any) -> AccountId | None:
        if acct_ref is None:
            return None
        if isinstance(acct_ref, AccountId):
            return acct_ref
        if isinstance(acct_ref, (list, tuple)) and len(acct_ref) == 2:
            try:
                return AccountId(AccountType(str(acct_ref[0])), str(acct_ref[1]))
            except (TypeError, ValueError):
                return None
        if isinstance(acct_ref, str) and ":" in acct_ref:
            t_str, e_str = acct_ref.split(":", 1)
            if t_str and e_str:
                try:
                    return AccountId(AccountType(t_str), e_str)
                except (TypeError, ValueError):
                    return None
        return None

    def compute_account_net_worth_snapshot(
        self,
        world: MultiCityWorld | None,
        acct_ref: AccountId | tuple[str, str] | list[str] | str | None,
    ) -> dict[str, int]:
        """計算單一帳戶（PLAYER / TRADER）權威 8 分量純整數淨值快照（唯讀、零副作用）。"""
        empty = {
            "total_net_worth_raw": 0,
            "cash_raw": 0,
            "cargo_inv_raw": 0,
            "wh_inv_raw": 0,
            "sb_prepaid_raw": 0,
            "constr_cip_raw": 0,
            "ship_val_raw": 0,
            "outport_wh_cap_raw": 0,
            "prop_fixed_raw": 0,
            "fleet_count": 0,
            "ship_count": 0,
            "warehouse_count": 0,
            "workshop_count": 0,
            "housing_count": 0,
        }
        acct_id = self._normalize_account_ref(acct_ref)
        if world is None or acct_id is None:
            return empty
        m_scale = self._money_scale
        q_scale = self._qty_scale

        # 1. 現金
        cash_raw = 0
        if hasattr(world, "ledger"):
            try:
                cash_raw = int(world.ledger.balance_of(acct_id).raw)
            except Exception:
                cash_raw = 0

        # 2. 艦隊、船數、船貨存貨、船艦基準造價
        fleet_count = 0
        ship_count = 0
        cargo_inv_raw = 0
        ship_val_raw = 0
        fleet_reg = getattr(world, "fleet_registry", None)
        if fleet_reg is not None and hasattr(fleet_reg, "list_fleets"):
            for fl in fleet_reg.list_fleets():
                if fl.owner_account != acct_id:
                    continue
                fleet_count += 1
                ships = getattr(fl, "ships", ())
                ship_count += len(ships)
                hold = getattr(fl, "cargo_hold", None)
                if hold is not None and hasattr(hold, "total_ex_tax_inventory_value_raw"):
                    cargo_inv_raw += int(hold.total_ex_tax_inventory_value_raw())
                for sh in ships:
                    st = getattr(sh, "ship_type", None)
                    eff_ref = getattr(st, "effective_reference_price", None)
                    if eff_ref is not None:
                        if isinstance(eff_ref, Fraction):
                            ship_val_raw += int(round(eff_ref * m_scale))
                        elif isinstance(eff_ref, int):
                            ship_val_raw += eff_ref * m_scale

        # 3. 商棧與商棧不含稅存貨
        want_wh_owner_type: WarehouseOwnerType | None = None
        if acct_id.account_type is AccountType.PLAYER:
            want_wh_owner_type = WarehouseOwnerType.PLAYER
        elif acct_id.account_type is AccountType.TRADER:
            want_wh_owner_type = WarehouseOwnerType.TRADER
        warehouse_count = 0
        wh_inv_raw = 0
        if want_wh_owner_type is not None and hasattr(world, "all_warehouses"):
            for wh in world.all_warehouses():
                wid = wh.warehouse_id
                if (
                    wid.owner_type is want_wh_owner_type
                    and wid.owner_id == acct_id.entity_id
                ):
                    warehouse_count += 1
                    wh_inv_raw += int(wh.total_accounting_inventory_value_raw())

        # 4. 未結案造船預付訂金
        sb_prepaid_raw = 0
        active_sb_statuses = {
            "pending",
            "gathering_materials",
            "waiting_slipway",
            "building",
            "ready_for_pickup",
        }
        if hasattr(world, "list_shipbuilding_orders"):
            try:
                sb_orders = world.list_shipbuilding_orders()
            except Exception:
                sb_orders = ()
            for od in sb_orders:
                st_val = getattr(od, "status", None)
                st_str = st_val.value if isinstance(st_val, Enum) else str(st_val or "")
                if st_str not in active_sb_statuses:
                    continue
                if getattr(od, "buyer_account", None) == acct_id:
                    sb_prepaid_raw += int(getattr(od, "prepaid_price_raw", 0))

        # 5. 基準建材價／住宅工坊標準造價／外港開棧費
        base_prices: dict[str, Any] = {}
        h_std_cost_raw = self._housing_standard_capex_raw
        ws_std_cost_by_tier = dict(self._workshop_standard_capex_by_tier_raw)
        wh_est_fee_raw = 0
        cfg = getattr(world, "config", None)
        if cfg is not None:
            gp = getattr(cfg, "goods_base_prices", None) or getattr(cfg, "base_prices", None)
            if isinstance(gp, Mapping):
                base_prices = dict(gp)
            raw_fee = getattr(cfg, "outport_warehouse_establish_fee_raw", None)
            if isinstance(raw_fee, int):
                wh_est_fee_raw = raw_fee
            else:
                fee_t = getattr(cfg, "outport_warehouse_establish_fee_taels", None)
                if isinstance(fee_t, int):
                    wh_est_fee_raw = fee_t * m_scale
        if hasattr(world, "player_build_catalog"):
            try:
                cat = world.player_build_catalog()
                if isinstance(cat, Mapping):
                    bp_cat = cat.get("base_prices")
                    if isinstance(bp_cat, Mapping):
                        base_prices = dict(bp_cat)
                    if h_std_cost_raw == 0:
                        h_std_cost_raw = int(
                            cat.get("housing_cash_cost_raw", 0)
                        ) + self._calc_materials_base_value_raw(
                            cat.get("housing_required_materials_raw", {}),
                            base_prices,
                            m_scale,
                            q_scale,
                        )
                    ws_cash_map = cat.get("workshop_cash_cost_by_tier_raw", {})
                    ws_mat_map = cat.get("workshop_required_materials_by_tier_raw", {})
                    if isinstance(ws_cash_map, Mapping):
                        for tk, tv in ws_cash_map.items():
                            ti = int(tk)
                            if ti not in ws_std_cost_by_tier:
                                mats = (
                                    ws_mat_map.get(ti, ws_mat_map.get(str(ti), {}))
                                    if isinstance(ws_mat_map, Mapping)
                                    else {}
                                )
                                ws_std_cost_by_tier[ti] = int(tv) + (
                                    self._calc_materials_base_value_raw(
                                        mats, base_prices, m_scale, q_scale
                                    )
                                )
            except Exception:
                pass
        if wh_est_fee_raw == 0 and hasattr(world, "player_industry_rules"):
            try:
                ir = world.player_industry_rules()
                if isinstance(ir, Mapping):
                    wh_est_fee_raw = (
                        int(ir.get("outport_warehouse_establish_fee_taels", 0)) * m_scale
                    )
            except Exception:
                pass

        # 6. 擁有之住宅、工坊與在建工程（CIP）
        housing_count = 0
        workshop_count = 0
        prop_fixed_raw = 0
        constr_cip_raw = 0
        if hasattr(world, "list_city_ids") and hasattr(world, "get_city"):
            for cid in world.list_city_ids():
                city = world.get_city(cid)
                for hb in getattr(city, "housing_buildings", ()):
                    if getattr(hb, "owner_account", None) == acct_id:
                        housing_count += 1
                        prop_fixed_raw += h_std_cost_raw
                for ws in getattr(city, "workshops", ()):
                    if getattr(ws, "owner_account", None) == acct_id:
                        workshop_count += 1
                        t_lvl = int(getattr(ws, "tier", 1))
                        prop_fixed_raw += int(
                            ws_std_cost_by_tier.get(
                                t_lvl, ws_std_cost_by_tier.get(1, 0)
                            )
                        )
                cm = getattr(city, "construction_manager", None)
                if cm is not None and hasattr(cm, "list_projects"):
                    for proj in cm.list_projects():
                        pst = getattr(proj, "status", None)
                        pst_s = pst.value if isinstance(pst, Enum) else str(pst or "")
                        if pst_s == "completed":
                            continue
                        if getattr(proj, "owner_account", None) == acct_id:
                            p_cash = int(getattr(proj, "cash_cost_raw", 0))
                            p_deliv = getattr(proj, "delivered_materials", ())
                            p_mat = self._calc_materials_base_value_raw(
                                p_deliv, base_prices, m_scale, q_scale
                            )
                            constr_cip_raw += p_cash + p_mat

        outport_wh_cap_raw = max(0, warehouse_count - 1) * wh_est_fee_raw
        total_net_worth_raw = (
            cash_raw
            + cargo_inv_raw
            + wh_inv_raw
            + sb_prepaid_raw
            + constr_cip_raw
            + ship_val_raw
            + outport_wh_cap_raw
            + prop_fixed_raw
        )
        return {
            "total_net_worth_raw": int(total_net_worth_raw),
            "cash_raw": int(cash_raw),
            "cargo_inv_raw": int(cargo_inv_raw),
            "wh_inv_raw": int(wh_inv_raw),
            "sb_prepaid_raw": int(sb_prepaid_raw),
            "constr_cip_raw": int(constr_cip_raw),
            "ship_val_raw": int(ship_val_raw),
            "outport_wh_cap_raw": int(outport_wh_cap_raw),
            "prop_fixed_raw": int(prop_fixed_raw),
            "fleet_count": int(fleet_count),
            "ship_count": int(ship_count),
            "warehouse_count": int(warehouse_count),
            "workshop_count": int(workshop_count),
            "housing_count": int(housing_count),
        }

    def _compute_player_snapshot_from_world(
        self,
        world: MultiCityWorld | None,
        day_index: int,
        player_account: AccountId | None,
    ) -> dict[str, int]:
        snap = _empty_history_snapshot(day_index)
        if world is None or player_account is None:
            return snap
        nw = self.compute_account_net_worth_snapshot(world, player_account)
        snap["total_net_worth_raw"] = int(nw["total_net_worth_raw"])
        snap["cash_raw"] = int(nw["cash_raw"])
        snap["ship_count"] = int(nw["ship_count"])
        snap["fleet_count"] = int(nw["fleet_count"])
        snap["warehouse_count"] = int(nw["warehouse_count"])
        snap["workshop_count"] = int(nw["workshop_count"])
        snap["housing_count"] = int(nw["housing_count"])
        return snap

    def record_player_daily_snapshot(
        self,
        world: MultiCityWorld | None,
        day_index: int,
        *,
        player_account: AccountId | None = None,
        snapshot_override: Mapping[str, int] | None = None,
    ) -> dict[str, int]:
        """Step 11 日終記錄玩家單日快照至三尺度歷史環，並推進日增量滾動環邊界。"""
        d = int(day_index)
        if d > self._accounting_day_index:
            self._accounting_day_index = d
        self._prune_player_rolling_rings(
            self._accounting_day_index - (HISTORY_LONG_WINDOW_DAYS - 1)
        )

        p_acct = self._resolve_player_account(world, player_account)
        if snapshot_override is not None:
            snap = _empty_history_snapshot(d)
            for k in PLAYER_HISTORY_METRICS:
                if k in snapshot_override:
                    snap[k] = int(snapshot_override[k])
            snap["day_index"] = d
        else:
            snap = self._compute_player_snapshot_from_world(world, d, p_acct)

        cum_b = (
            self._account_buckets.get(p_acct)
            if p_acct is not None
            else None
        )
        cur_cum_rev = cum_b.total_revenue_raw if cum_b is not None else 0
        cur_cum_net = cum_b.operating_net_profit_raw if cum_b is not None else 0
        if (
            snapshot_override is None
            or "daily_revenue_raw" not in snapshot_override
        ):
            if self._player_has_prev_snapshot:
                snap["daily_revenue_raw"] = (
                    cur_cum_rev - self._player_prev_snap_cum_revenue_raw
                )
            else:
                snap["daily_revenue_raw"] = cur_cum_rev
        if (
            snapshot_override is None
            or "daily_net_profit_raw" not in snapshot_override
        ):
            if self._player_has_prev_snapshot:
                snap["daily_net_profit_raw"] = (
                    cur_cum_net - self._player_prev_snap_cum_net_profit_raw
                )
            else:
                snap["daily_net_profit_raw"] = cur_cum_net

        self._player_has_prev_snapshot = True
        self._player_prev_snap_cum_revenue_raw = cur_cum_rev
        self._player_prev_snap_cum_net_profit_raw = cur_cum_net
        self._player_history_ring.record(snap)
        return dict(snap)

    def query_player_history_series(
        self, metric_id: str, period_id: str
    ) -> dict[str, Any]:
        """查詢玩家單一指標之 30 日／360 日／全期歷史折線序列（純整數）。"""
        return self._player_history_ring.query_series(metric_id, period_id)

    def _player_total_bucket_for_period(
        self, player_account: AccountId | None, period_id: str
    ) -> PnLBucket:
        if period_id == PERIOD_ALL_TIME:
            b = self._account_buckets.get(player_account) if player_account is not None else None
            return b.copy() if b is not None else PnLBucket()
        start_day, end_day = self._period_window_bounds(period_id)
        return self._player_total_rolling.sum_window_bucket(start_day, end_day)

    def _player_division_buckets_for_period(
        self, period_id: str
    ) -> dict[str, PnLBucket]:
        if period_id == PERIOD_ALL_TIME:
            return {
                div_id: self._player_division_buckets[div_id].copy()
                for div_id in PLAYER_DIVISIONS
            }
        start_day, end_day = self._period_window_bounds(period_id)
        return {
            div_id: self._player_division_rolling[div_id].sum_window_bucket(
                start_day, end_day
            )
            for div_id in PLAYER_DIVISIONS
        }

    def _player_regional_buckets_for_period(
        self, period_id: str
    ) -> tuple[dict[str, PnLBucket], PnLBucket]:
        if period_id == PERIOD_ALL_TIME:
            ports = {
                cid: b.copy() for cid, b in sorted(self._player_port_pnl.items())
            }
            return (ports, self._player_cross_sea_pnl.copy())
        start_day, end_day = self._period_window_bounds(period_id)
        all_cids = sorted(
            set(self._player_port_pnl.keys()) | set(self._player_port_rolling.keys())
        )
        ports = {}
        for cid in all_cids:
            pr = self._player_port_rolling.get(cid)
            ports[cid] = (
                pr.sum_window_bucket(start_day, end_day)
                if pr is not None
                else PnLBucket()
            )
        return (ports, self._player_cross_sea_rolling.sum_window_bucket(start_day, end_day))

    def query_player_division_pnl(
        self, period_id: str = PERIOD_ALL_TIME
    ) -> dict[str, Any]:
        """查詢玩家四大業務分部（fleet/workshop/housing/warehouse_other）三尺度純整數損益。"""
        if period_id not in VALID_PERIOD_IDS:
            raise ValueError(f"Unsupported period_id: {period_id}")
        divs = self._player_division_buckets_for_period(period_id)
        tot = PnLBucket()
        for div_id in PLAYER_DIVISIONS:
            tot.add_from(divs[div_id])
        return {
            "period_id": period_id,
            "divisions": {
                div_id: divs[div_id].to_exact_dict() for div_id in PLAYER_DIVISIONS
            },
            "total": tot.to_exact_dict(),
        }

    def query_player_regional_pnl(
        self, period_id: str = PERIOD_ALL_TIME
    ) -> dict[str, Any]:
        """查詢玩家分港損益與跨海共用桶三尺度純整數損益。"""
        if period_id not in VALID_PERIOD_IDS:
            raise ValueError(f"Unsupported period_id: {period_id}")
        ports, cross_sea = self._player_regional_buckets_for_period(period_id)
        tot = PnLBucket()
        for cid in sorted(ports.keys()):
            tot.add_from(ports[cid])
        tot.add_from(cross_sea)
        return {
            "period_id": period_id,
            "ports": {cid: ports[cid].to_exact_dict() for cid in sorted(ports.keys())},
            "cross_sea_shared": cross_sea.to_exact_dict(),
            "total": tot.to_exact_dict(),
        }

    def query_player_fleet_performance(
        self,
        period_id: str = PERIOD_ALL_TIME,
        player_account: AccountId | None = None,
    ) -> list[dict[str, Any]]:
        """查詢玩家現役船隊與已結清歸檔桶三尺度純整數損益績效。"""
        if period_id not in VALID_PERIOD_IDS:
            raise ValueError(f"Unsupported period_id: {period_id}")
        p_acct = self._resolve_player_account(None, player_account)
        if p_acct is None:
            return []
        active_fids = sorted(
            fid
            for fid, owner in self._fleet_owners.items()
            if owner == p_acct
        )
        rows: list[dict[str, Any]] = []
        if period_id == PERIOD_ALL_TIME:
            for fid in active_fids:
                fb = self._fleet_buckets.get(fid, PnLBucket())
                row: dict[str, Any] = {"fleet_id": fid, "is_retired": False}
                row.update(fb.to_exact_dict())
                rows.append(row)
            ret = self._retired_fleet_buckets.get(p_acct)
            if ret is not None and ret.has_any_activity():
                ret_row: dict[str, Any] = {
                    "fleet_id": RETIRED_FLEET_SUMMARY_ID,
                    "is_retired": True,
                }
                ret_row.update(ret.to_exact_dict())
                rows.append(ret_row)
        else:
            start_day, end_day = self._period_window_bounds(period_id)
            for fid in active_fids:
                fr = self._player_fleet_rolling.get(fid)
                fb = (
                    fr.sum_window_bucket(start_day, end_day)
                    if fr is not None
                    else PnLBucket()
                )
                row = {"fleet_id": fid, "is_retired": False}
                row.update(fb.to_exact_dict())
                rows.append(row)
            ret_b = self._player_retired_fleet_rolling.sum_window_bucket(
                start_day, end_day
            )
            if ret_b.has_any_activity():
                ret_row = {
                    "fleet_id": RETIRED_FLEET_SUMMARY_ID,
                    "is_retired": True,
                }
                ret_row.update(ret_b.to_exact_dict())
                rows.append(ret_row)
        return rows

    def query_player_workshop_groups(
        self,
        period_id: str = PERIOD_ALL_TIME,
        player_account: AccountId | None = None,
    ) -> list[dict[str, Any]]:
        """查詢玩家工坊群組（城市 × 配方）三尺度純整數管理損益。"""
        if period_id not in VALID_PERIOD_IDS:
            raise ValueError(f"Unsupported period_id: {period_id}")
        p_acct = self._resolve_player_account(None, player_account)
        if p_acct is None:
            return []
        matched = [
            gb
            for gb in self._workshop_group_buckets.values()
            if gb.owner_account == p_acct
        ]
        matched.sort(key=lambda item: (item.city_id, item.recipe_id))
        rows: list[dict[str, Any]] = []
        start_day = 0
        end_day = 0
        if period_id != PERIOD_ALL_TIME:
            start_day, end_day = self._period_window_bounds(period_id)
        for gb in matched:
            if period_id == PERIOD_ALL_TIME:
                out_val = gb.internal_output_value_raw
                in_cost = gb.internal_input_cost_raw
                wages = gb.wages_paid_raw
                lr = gb.land_rent_raw
                mothball = gb.mothball_maintenance_raw
                out_qty = gb.output_qty_raw
                ws_days = gb.workshop_days
                prod_days = gb.producing_days
                locked_wd = gb.locked_worker_days
                max_wd = gb.max_worker_days
            else:
                gr = self._player_workshop_group_rolling.get(
                    f"{gb.city_id}|{gb.recipe_id}"
                )
                d_map = gr.sum_window_dict(start_day, end_day) if gr is not None else {}
                out_val = int(d_map.get("internal_output_value_raw", 0))
                in_cost = int(d_map.get("internal_input_cost_raw", 0))
                wages = int(d_map.get("wages_paid_raw", 0))
                lr = int(d_map.get("land_rent_raw", 0))
                mothball = int(d_map.get("mothball_maintenance_raw", 0))
                out_qty = int(d_map.get("output_qty_raw", 0))
                ws_days = int(d_map.get("workshop_days", 0))
                prod_days = int(d_map.get("producing_days", 0))
                locked_wd = int(d_map.get("locked_worker_days", 0))
                max_wd = int(d_map.get("max_worker_days", 0))
            gp = out_val - in_cost
            np_v = gp - wages - lr - mothball
            rows.append(
                {
                    "owner": self._acct_key_str(gb.owner_account),
                    "city_id": gb.city_id,
                    "recipe_id": gb.recipe_id,
                    "output_good_id": gb.output_good_id,
                    "internal_output_value_raw": out_val,
                    "internal_input_cost_raw": in_cost,
                    "gross_profit_raw": gp,
                    "wages_paid_raw": wages,
                    "land_rent_raw": lr,
                    "mothball_maintenance_raw": mothball,
                    "net_profit_raw": np_v,
                    "output_qty_raw": out_qty,
                    "workshop_days": ws_days,
                    "producing_days": prod_days,
                    "locked_worker_days": locked_wd,
                    "max_worker_days": max_wd,
                }
            )
        return rows

    def _build_reconcile_diffs(
        self, sum_b: PnLBucket, total_b: PnLBucket, period_id: str
    ) -> dict[str, Any]:
        diffs: dict[str, int] = {
            "total_revenue_raw": sum_b.total_revenue_raw - total_b.total_revenue_raw,
            "cogs_raw": sum_b.cogs_raw - total_b.cogs_raw,
            "total_opex_raw": sum_b.total_opex_raw - total_b.total_opex_raw,
        }
        for op_f in RECONCILE_OPEX_FIELDS:
            diffs[op_f] = int(getattr(sum_b, op_f)) - int(getattr(total_b, op_f))
        diffs["operating_net_profit_raw"] = (
            sum_b.operating_net_profit_raw - total_b.operating_net_profit_raw
        )
        diffs["non_operating_net_raw"] = (
            sum_b.non_operating_net_raw - total_b.non_operating_net_raw
        )
        diffs["non_operating_expense_raw"] = (
            sum_b.non_operating_expense_raw - total_b.non_operating_expense_raw
        )
        diffs["total_capex_raw"] = sum_b.total_capex_raw - total_b.total_capex_raw
        max_abs = max((abs(v) for v in diffs.values()), default=0)
        return {
            "ok": max_abs == 0,
            "period_id": period_id,
            "diffs": diffs,
            "max_abs_diff_raw": max_abs,
        }

    def verify_player_division_reconciliation(
        self,
        player_account: AccountId,
        period_id: str = PERIOD_ALL_TIME,
    ) -> dict[str, Any]:
        """驗證玩家四大分部合計 === 玩家總帳（誤差必須嚴格為 0 raw）。"""
        if period_id not in VALID_PERIOD_IDS:
            raise ValueError(f"Unsupported period_id: {period_id}")
        total_b = self._player_total_bucket_for_period(player_account, period_id)
        divs = self._player_division_buckets_for_period(period_id)
        sum_b = PnLBucket()
        for div_id in PLAYER_DIVISIONS:
            sum_b.add_from(divs[div_id])
        return self._build_reconcile_diffs(sum_b, total_b, period_id)

    def verify_player_regional_reconciliation(
        self,
        player_account: AccountId,
        period_id: str = PERIOD_ALL_TIME,
    ) -> dict[str, Any]:
        """驗證玩家分港合計＋跨海共用桶 === 玩家總帳（誤差必須嚴格為 0 raw）。"""
        if period_id not in VALID_PERIOD_IDS:
            raise ValueError(f"Unsupported period_id: {period_id}")
        total_b = self._player_total_bucket_for_period(player_account, period_id)
        ports, cross_sea = self._player_regional_buckets_for_period(period_id)
        sum_b = PnLBucket()
        for pb in ports.values():
            sum_b.add_from(pb)
        sum_b.add_from(cross_sea)
        return self._build_reconcile_diffs(sum_b, total_b, period_id)

    def query_player_housing_summary(
        self,
        world: MultiCityWorld | None,
        player_account: AccountId | None = None,
        period_id: str = PERIOD_ALL_TIME,
    ) -> list[dict[str, Any]]:
        """查詢玩家各地住宅棟數、床位、入住人數、入住率(%)、租金、地租與純淨利（純整數）。"""
        if period_id not in VALID_PERIOD_IDS:
            raise ValueError(f"Unsupported period_id: {period_id}")
        p_acct = self._resolve_player_account(world, player_account)
        if p_acct is None:
            return []

        city_ids: set[str] = set(self._player_housing_port_pnl.keys())
        city_ids.update(self._player_housing_port_rolling.keys())
        bldg_stats: dict[str, tuple[int, int, int]] = {}
        if world is not None and hasattr(world, "list_city_ids") and hasattr(world, "get_city"):
            for cid in world.list_city_ids():
                city = world.get_city(cid)
                buildings = list(getattr(city, "housing_buildings", ()))
                if not buildings:
                    continue
                ordered = sorted(
                    buildings,
                    key=lambda b: (
                        -int(getattr(b, "location_score", 0)),
                        str(getattr(b, "building_id", "")),
                    ),
                )
                pops = getattr(city, "populations", None)
                if isinstance(pops, Mapping):
                    rem_pop = sum(int(v) for v in pops.values())
                else:
                    rem_pop = int(getattr(city, "total_population", 0))
                cnt = 0
                beds_sum = 0
                occ_sum = 0
                for b in ordered:
                    b_beds = int(getattr(b, "beds", 0))
                    occ = rem_pop if rem_pop < b_beds else b_beds
                    if occ < 0:
                        occ = 0
                    rem_pop -= occ
                    if getattr(b, "owner_account", None) == p_acct:
                        cnt += 1
                        beds_sum += b_beds
                        occ_sum += occ
                if cnt > 0:
                    city_ids.add(cid)
                    bldg_stats[cid] = (cnt, beds_sum, occ_sum)

        start_day = 0
        end_day = 0
        if period_id != PERIOD_ALL_TIME:
            start_day, end_day = self._period_window_bounds(period_id)

        rows: list[dict[str, Any]] = []
        for cid in sorted(city_ids):
            cnt, beds_sum, occ_sum = bldg_stats.get(cid, (0, 0, 0))
            if period_id == PERIOD_ALL_TIME:
                hp = self._player_housing_port_pnl.get(cid)
                rent_raw = hp.rent_revenue_raw if hp is not None else 0
                lr_raw = hp.land_rent_raw if hp is not None else 0
            else:
                hr = self._player_housing_port_rolling.get(cid)
                d_map = hr.sum_window_dict(start_day, end_day) if hr is not None else {}
                rent_raw = int(d_map.get("rent_revenue_raw", 0))
                lr_raw = int(d_map.get("land_rent_raw", 0))
            occ_pct = (occ_sum * PERCENT_MULTIPLIER) // beds_sum if beds_sum > 0 else 0
            rows.append(
                {
                    "city_id": cid,
                    "building_count": cnt,
                    "total_beds": beds_sum,
                    "occupied_residents": occ_sum,
                    "occupancy_pct": occ_pct,
                    "rent_revenue_raw": rent_raw,
                    "land_rent_raw": lr_raw,
                    "net_profit_raw": rent_raw - lr_raw,
                }
            )
        return rows

    def export_save_state(self) -> dict[str, Any]:
        """匯出完整會計引擎純整數存檔狀態（相容 accounting.gd 與大帳房 2.0 擴充欄位）。"""
        acct_refs: dict[str, list[str]] = {}
        acct_buckets_out: dict[str, dict[str, int]] = {}
        for acct, bucket in self._account_buckets.items():
            k = self._acct_key_str(acct)
            acct_refs[k] = [acct.account_type.value, acct.entity_id]
            acct_buckets_out[k] = bucket.export_save_state()

        retired_out = {
            self._acct_key_str(a): b.export_save_state()
            for a, b in self._retired_fleet_buckets.items()
        }
        non_fleet_out = {
            self._acct_key_str(a): b.export_save_state()
            for a, b in self._owner_non_fleet_buckets.items()
        }
        lord_ws_out = {
            self._acct_key_str(a): b.export_save_state()
            for a, b in self._city_lord_workshop_buckets.items()
        }
        lord_h_out = {
            self._acct_key_str(a): b.export_save_state()
            for a, b in self._city_lord_housing_buckets.items()
        }
        ws_tier_out = {
            str(t): {
                "bucket": ts.bucket.export_save_state(),
                "workshop_days": ts.workshop_days,
            }
            for t, ts in self._workshop_tier_stats.items()
        }
        hz_out = {
            z: {
                "rent_raw": hz.rent_raw,
                "land_rent_raw": hz.land_rent_raw,
                "building_days": hz.building_days,
                "bed_days": hz.bed_days,
            }
            for z, hz in self._housing_zone_stats.items()
        }
        chz_out = {
            cid: {
                "rent_raw": hz.rent_raw,
                "land_rent_raw": hz.land_rent_raw,
                "building_days": hz.building_days,
                "bed_days": hz.bed_days,
            }
            for cid, hz in self._city_housing_stats.items()
        }
        grp_out: dict[str, dict[str, Any]] = {}
        for (owner, cid, rec_id), gb in self._workshop_group_buckets.items():
            ok = self._acct_key_str(owner)
            gk = f"{ok}|{cid}|{rec_id}"
            grp_out[gk] = {
                "owner_account_ref": [owner.account_type.value, owner.entity_id],
                "owner_key": ok,
                "city_id": gb.city_id,
                "recipe_id": gb.recipe_id,
                "output_good_id": gb.output_good_id,
                "internal_output_value_raw": gb.internal_output_value_raw,
                "internal_input_cost_raw": gb.internal_input_cost_raw,
                "wages_paid_raw": gb.wages_paid_raw,
                "land_rent_raw": gb.land_rent_raw,
                "mothball_maintenance_raw": gb.mothball_maintenance_raw,
                "output_qty_raw": gb.output_qty_raw,
                "workshop_days": gb.workshop_days,
                "producing_days": gb.producing_days,
                "locked_worker_days": gb.locked_worker_days,
                "max_worker_days": gb.max_worker_days,
                "day_out_raw": gb._day_out_raw,
                "day_in_raw": dict(gb._day_in_raw) if gb._day_in_raw else {},
            }
        def_grp_out: dict[str, dict[str, str]] = {}
        for cid, sub_map in self._city_default_ws_groups.items():
            def_grp_out[cid] = {
                rec_id: f"{self._acct_key_str(gb.owner_account)}|{gb.city_id}|{gb.recipe_id}"
                for rec_id, gb in sub_map.items()
            }
        return {
            "money_scale": self._money_scale,
            "qty_scale": self._qty_scale,
            "acct_refs": acct_refs,
            "account_buckets": acct_buckets_out,
            "city_bucket_ids": sorted(self._city_buckets.keys()),
            "city_lord_bucket_ids": sorted(self._city_lord_buckets.keys()),
            "city_treasury_bucket_ids": sorted(self._city_treasury_buckets.keys()),
            "gov_bucket_ids": sorted(self._gov_buckets.keys()),
            "trader_bucket_ids": sorted(self._trader_buckets.keys()),
            "fleet_buckets": {
                fid: b.export_save_state() for fid, b in self._fleet_buckets.items()
            },
            "fleet_owners": {
                fid: self._acct_key_str(owner)
                for fid, owner in self._fleet_owners.items()
            },
            "retired_fleet_buckets": retired_out,
            "owner_non_fleet_buckets": non_fleet_out,
            "city_lord_workshop_buckets": lord_ws_out,
            "city_lord_housing_buckets": lord_h_out,
            "workshop_tier_stats": ws_tier_out,
            "housing_zone_stats": hz_out,
            "city_housing_stats": chz_out,
            "trader_fleet_cap_days_raw": self._trader_fleet_cap_days_raw,
            "sim_days_recorded": self._sim_days_recorded,
            "workshop_group_buckets": grp_out,
            "city_default_ws_groups": def_grp_out,
            "initial_inventory_raw": {
                self._acct_key_str(a): int(v)
                for a, v in self._initial_inventory_raw.items()
            },
            # 大帳房 2.0 擴充欄位
            "accounting_day_index": self._accounting_day_index,
            "player_account_key": (
                self._acct_key_str(self._player_account)
                if self._player_account is not None
                else ""
            ),
            "player_has_prev_snapshot": self._player_has_prev_snapshot,
            "player_prev_snapshot_cum_revenue_raw": self._player_prev_snap_cum_revenue_raw,
            "player_prev_snapshot_cum_net_profit_raw": self._player_prev_snap_cum_net_profit_raw,
            "player_history_ring": self._player_history_ring.export_save_state(),
            "player_division_buckets": {
                div_id: self._player_division_buckets[div_id].export_save_state()
                for div_id in PLAYER_DIVISIONS
            },
            "player_port_pnl": {
                cid: b.export_save_state()
                for cid, b in sorted(self._player_port_pnl.items())
            },
            "player_cross_sea_pnl": self._player_cross_sea_pnl.export_save_state(),
            "player_housing_port_pnl": {
                cid: hp.export_save_state()
                for cid, hp in sorted(self._player_housing_port_pnl.items())
            },
            "player_total_rolling": self._player_total_rolling.export_save_state(),
            "player_division_rolling": {
                div_id: self._player_division_rolling[div_id].export_save_state()
                for div_id in PLAYER_DIVISIONS
            },
            "player_port_rolling": {
                cid: r.export_save_state()
                for cid, r in sorted(self._player_port_rolling.items())
            },
            "player_cross_sea_rolling": self._player_cross_sea_rolling.export_save_state(),
            "player_housing_port_rolling": {
                cid: r.export_save_state()
                for cid, r in sorted(self._player_housing_port_rolling.items())
            },
            "player_fleet_rolling": {
                fid: r.export_save_state()
                for fid, r in sorted(self._player_fleet_rolling.items())
            },
            "player_retired_fleet_rolling": self._player_retired_fleet_rolling.export_save_state(),
            "player_workshop_group_rolling": {
                gk: r.export_save_state()
                for gk, r in sorted(self._player_workshop_group_rolling.items())
            },
        }

    def restore_save_state(self, st: Mapping[str, Any]) -> dict[str, Any]:
        """還原會計引擎純整數存檔狀態（舊存檔缺新鍵時自動以空環平滑降級）。"""
        if (
            int(st.get("money_scale", -1)) != self._money_scale
            or int(st.get("qty_scale", -1)) != self._qty_scale
        ):
            return {"ok": False, "error": "Accounting scale 不符"}

        self._account_buckets = {
            self._parse_acct_key_str(str(k)): PnLBucket.restore_save_state(v)
            for k, v in st.get("account_buckets", {}).items()
        }
        self._city_buckets = {}
        for cid in st.get("city_bucket_ids", ()):
            a = AccountId(AccountType.CITY, str(cid))
            if a in self._account_buckets:
                self._city_buckets[str(cid)] = self._account_buckets[a]
        self._city_lord_buckets = {}
        for cid in st.get("city_lord_bucket_ids", ()):
            a = AccountId(AccountType.CITY_LORD, str(cid))
            if a in self._account_buckets:
                self._city_lord_buckets[str(cid)] = self._account_buckets[a]
        self._city_treasury_buckets = {}
        for cid in st.get("city_treasury_bucket_ids", ()):
            a = AccountId(AccountType.CITY_TREASURY, str(cid))
            if a in self._account_buckets:
                self._city_treasury_buckets[str(cid)] = self._account_buckets[a]
        self._gov_buckets = {}
        for gid in st.get("gov_bucket_ids", ()):
            a = AccountId(AccountType.GOV, str(gid))
            if a in self._account_buckets:
                self._gov_buckets[str(gid)] = self._account_buckets[a]
        self._trader_buckets = {}
        for tid in st.get("trader_bucket_ids", ()):
            a = AccountId(AccountType.TRADER, str(tid))
            if a in self._account_buckets:
                self._trader_buckets[str(tid)] = self._account_buckets[a]

        self._fleet_buckets = {
            str(fid): PnLBucket.restore_save_state(v)
            for fid, v in st.get("fleet_buckets", {}).items()
        }
        self._fleet_owners = {
            str(fid): self._parse_acct_key_str(str(ok))
            for fid, ok in st.get("fleet_owners", {}).items()
        }
        self._retired_fleet_buckets = {
            self._parse_acct_key_str(str(k)): PnLBucket.restore_save_state(v)
            for k, v in st.get("retired_fleet_buckets", {}).items()
        }
        self._owner_non_fleet_buckets = {
            self._parse_acct_key_str(str(k)): PnLBucket.restore_save_state(v)
            for k, v in st.get("owner_non_fleet_buckets", {}).items()
        }
        self._city_lord_workshop_buckets = {
            self._parse_acct_key_str(str(k)): PnLBucket.restore_save_state(v)
            for k, v in st.get("city_lord_workshop_buckets", {}).items()
        }
        self._city_lord_housing_buckets = {
            self._parse_acct_key_str(str(k)): PnLBucket.restore_save_state(v)
            for k, v in st.get("city_lord_housing_buckets", {}).items()
        }
        self._workshop_tier_stats = {
            int(t): _WorkshopTierStats(
                bucket=PnLBucket.restore_save_state(v["bucket"]),
                workshop_days=int(v["workshop_days"]),
            )
            for t, v in st.get("workshop_tier_stats", {}).items()
        }
        self._housing_zone_stats = {
            str(z): _HousingZoneStats(
                rent_raw=int(v["rent_raw"]),
                land_rent_raw=int(v["land_rent_raw"]),
                building_days=int(v["building_days"]),
                bed_days=int(v["bed_days"]),
            )
            for z, v in st.get("housing_zone_stats", {}).items()
        }
        self._city_housing_stats = {
            str(cid): _HousingZoneStats(
                rent_raw=int(v["rent_raw"]),
                land_rent_raw=int(v["land_rent_raw"]),
                building_days=int(v["building_days"]),
                bed_days=int(v["bed_days"]),
            )
            for cid, v in st.get("city_housing_stats", {}).items()
        }
        self._trader_fleet_cap_days_raw = int(st.get("trader_fleet_cap_days_raw", 0))
        self._sim_days_recorded = int(st.get("sim_days_recorded", 0))

        self._workshop_group_buckets = {}
        key_lookup: dict[str, WorkshopGroupPnLBucket] = {}
        for gk, v in st.get("workshop_group_buckets", {}).items():
            owner = self._parse_acct_key_str(str(v["owner_key"]))
            gb = WorkshopGroupPnLBucket(
                owner_account=owner,
                city_id=str(v["city_id"]),
                recipe_id=str(v["recipe_id"]),
                output_good_id=str(v["output_good_id"]),
                internal_output_value_raw=int(v.get("internal_output_value_raw", 0)),
                internal_input_cost_raw=int(v.get("internal_input_cost_raw", 0)),
                wages_paid_raw=int(v.get("wages_paid_raw", 0)),
                land_rent_raw=int(v.get("land_rent_raw", 0)),
                mothball_maintenance_raw=int(v.get("mothball_maintenance_raw", 0)),
                output_qty_raw=int(v.get("output_qty_raw", 0)),
                workshop_days=int(v.get("workshop_days", 0)),
                producing_days=int(v.get("producing_days", 0)),
                locked_worker_days=int(v.get("locked_worker_days", 0)),
                max_worker_days=int(v.get("max_worker_days", 0)),
                _day_out_raw=int(v.get("day_out_raw", 0)),
                _day_in_raw={
                    str(ig): int(iq) for ig, iq in v.get("day_in_raw", {}).items()
                }
                or None,
            )
            self._workshop_group_buckets[(owner, gb.city_id, gb.recipe_id)] = gb
            key_lookup[str(gk)] = gb

        self._city_default_ws_groups = {}
        for cid, sub_in in st.get("city_default_ws_groups", {}).items():
            sub_out: dict[str, WorkshopGroupPnLBucket] = {}
            for rec_id, gkey in sub_in.items():
                if str(gkey) in key_lookup:
                    sub_out[str(rec_id)] = key_lookup[str(gkey)]
            self._city_default_ws_groups[str(cid)] = sub_out

        self._initial_inventory_raw = {
            self._parse_acct_key_str(str(k)): int(v)
            for k, v in st.get("initial_inventory_raw", {}).items()
        }

        # 大帳房 2.0 擴充欄位（舊存檔缺漏時平滑降級為空環）
        self._accounting_day_index = int(st.get("accounting_day_index", 0))
        p_key = str(st.get("player_account_key", "") or "")
        self._player_account = self._parse_acct_key_str(p_key) if ":" in p_key else None
        self._player_has_prev_snapshot = bool(st.get("player_has_prev_snapshot", False))
        self._player_prev_snap_cum_revenue_raw = int(
            st.get("player_prev_snapshot_cum_revenue_raw", 0)
        )
        self._player_prev_snap_cum_net_profit_raw = int(
            st.get("player_prev_snapshot_cum_net_profit_raw", 0)
        )
        hr_in = st.get("player_history_ring")
        self._player_history_ring = (
            PlayerDailyHistoryRing.restore_save_state(hr_in)
            if isinstance(hr_in, Mapping)
            else PlayerDailyHistoryRing()
        )
        div_in = st.get("player_division_buckets", {})
        self._player_division_buckets = {
            div_id: (
                PnLBucket.restore_save_state(div_in[div_id])
                if isinstance(div_in, Mapping) and div_id in div_in
                else PnLBucket()
            )
            for div_id in PLAYER_DIVISIONS
        }
        port_in = st.get("player_port_pnl", {})
        self._player_port_pnl = (
            {
                str(cid): PnLBucket.restore_save_state(v)
                for cid, v in port_in.items()
            }
            if isinstance(port_in, Mapping)
            else {}
        )
        cs_in = st.get("player_cross_sea_pnl")
        self._player_cross_sea_pnl = (
            PnLBucket.restore_save_state(cs_in)
            if isinstance(cs_in, Mapping)
            else PnLBucket()
        )
        hp_in = st.get("player_housing_port_pnl", {})
        self._player_housing_port_pnl = (
            {
                str(cid): _HousingPortPnL.restore_save_state(v)
                for cid, v in hp_in.items()
            }
            if isinstance(hp_in, Mapping)
            else {}
        )
        tr_in = st.get("player_total_rolling")
        self._player_total_rolling = (
            _RollingIntRing.restore_save_state(tr_in)
            if isinstance(tr_in, Mapping)
            else _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
        )
        dr_in = st.get("player_division_rolling", {})
        self._player_division_rolling = {
            div_id: (
                _RollingIntRing.restore_save_state(dr_in[div_id])
                if isinstance(dr_in, Mapping) and div_id in dr_in
                else _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
            )
            for div_id in PLAYER_DIVISIONS
        }
        pr_in = st.get("player_port_rolling", {})
        self._player_port_rolling = (
            {
                str(cid): _RollingIntRing.restore_save_state(v)
                for cid, v in pr_in.items()
            }
            if isinstance(pr_in, Mapping)
            else {}
        )
        csr_in = st.get("player_cross_sea_rolling")
        self._player_cross_sea_rolling = (
            _RollingIntRing.restore_save_state(csr_in)
            if isinstance(csr_in, Mapping)
            else _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
        )
        hpr_in = st.get("player_housing_port_rolling", {})
        self._player_housing_port_rolling = (
            {
                str(cid): _RollingIntRing.restore_save_state(v)
                for cid, v in hpr_in.items()
            }
            if isinstance(hpr_in, Mapping)
            else {}
        )
        fr_in = st.get("player_fleet_rolling", {})
        self._player_fleet_rolling = (
            {
                str(fid): _RollingIntRing.restore_save_state(v)
                for fid, v in fr_in.items()
            }
            if isinstance(fr_in, Mapping)
            else {}
        )
        rfr_in = st.get("player_retired_fleet_rolling")
        self._player_retired_fleet_rolling = (
            _RollingIntRing.restore_save_state(rfr_in)
            if isinstance(rfr_in, Mapping)
            else _RollingIntRing(HISTORY_LONG_WINDOW_DAYS)
        )
        wgr_in = st.get("player_workshop_group_rolling", {})
        self._player_workshop_group_rolling = (
            {
                str(gk): _RollingIntRing.restore_save_state(v)
                for gk, v in wgr_in.items()
            }
            if isinstance(wgr_in, Mapping)
            else {}
        )
        return {"ok": True}

    def export_state(self) -> dict[str, Any]:
        return self.export_save_state()

    def restore_state(self, st: Mapping[str, Any]) -> dict[str, Any]:
        return self.restore_save_state(st)

