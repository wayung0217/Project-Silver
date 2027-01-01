"""船型、船隊編制、船艙總成本貨帳、港口裝卸買賣與全世界貨物守恆。

規格依據：
- docs/design/economy_v8.md §3.1（靠港最低停泊約束、同 tick 進港先後排隊）
- docs/design/economy_v8.md §3.2（全圖含在途船艙之全世界貨物守恆）
- docs/design/economy_v8.md §4.2, §4.4（船員日薪、船艙總成本帳、倉船互搬與拆併隊免稅移轉）
- docs/design/economy_v8.md §7.2（船隊最慢速、共用混裝貨艙、各貨佔艙係數）
- docs/design/economy_v8.md §7.4（玩家停港手動四操作：市場買賣、倉船搬貨、出航、同港編組）
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field, replace
from enum import Enum
from fractions import Fraction
from typing import TYPE_CHECKING, Any

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.hull_repair import HullRepairConfig, compute_hull_speed_multiplier
from silver_sim.ledger import AccountId, AccountType
from silver_sim.market import CityMarket, TradeReceipt
from silver_sim.sea_chart import SeaChart, VoyageState
from silver_sim.warehouse import (
    InsufficientStockError,
    InventorySlot,
    Warehouse,
    WarehouseOwnerType,
)

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine


class CargoCapacityExceededError(ValueError):
    """裝入貨物後超過船隊總貨艙容量上限。"""


class FleetNotDockedError(ValueError):
    """船隊目前在海上航行中，無法執行須停港才可進行的操作。"""


class FleetNotDockedAtPortError(ValueError):
    """船隊未停泊於指定城市港口。"""


class FleetOwnershipError(ValueError):
    """船隊或倉庫擁有者身分或歸屬不符操作要求。"""


class PortStayNotMetError(ValueError):
    """船隊尚未滿足靠港最低停泊 tick 數約束，暫無法離港。"""


class FleetHullTooDamagedError(ValueError):
    """船隊含紅燈危船（耐久度低於或等於紅線門檻），未修復前禁止出航。"""


class FleetInsufficientCrewError(ValueError):
    """船隊在港總水手人數低於最低開船編制 sum(min_crew)，禁止出航。"""


class FleetInCombatError(ValueError):
    """船隊交戰中，無法執行離港指令。"""


class FleetRepairInProgressError(ValueError):
    """船隊尚在船塢施工維修中，完成出塢前禁止出航、拆分或合併。"""


class GlobalGoodsConservationError(RuntimeError):
    """違反 economy_v9.md §3.2 全世界（含在途船艙與施工消耗）貨物守恆定律。"""


class ShipRole(str, Enum):
    """船型定位分類（禁止寫死 ship_type_id，改依定位檢核商貿與擴編資格）。"""

    TRADE = "trade"
    ARMED_TRADE = "armed_trade"
    WARSHIP = "warship"
    PIRATE_EXCLUSIVE = "pirate_exclusive"


class DraftClass(str, Enum):
    """船隻吃水等級（shallow 可自由進出淺水港；deep 停靠淺水港須經駁船轉運）。"""

    SHALLOW = "shallow"
    DEEP = "deep"


AI_MERCHANT_SHIP_ROLES: frozenset[ShipRole] = frozenset(
    {ShipRole.TRADE, ShipRole.ARMED_TRADE}
)


@dataclass(frozen=True)
class ShipTypeSpec:
    """船型規格（所有數值集中管理於外部設定，嚴禁於規則內硬編碼）。"""

    ship_type_id: str
    speed_cells_per_tick: Fraction
    cargo_capacity: Fraction
    crew_wage_per_day: Fraction
    min_crew: int = 0
    standard_crew: int = 0
    max_crew: int = 0
    sailor_wage_per_day: Fraction | None = None
    max_hull: Fraction = Fraction(100, 1)
    base_wear_rate_per_sailing_day: Fraction = Fraction(0, 1)
    rough_sea_wear_factor: Fraction = Fraction(1, 1)
    base_price: Fraction = Fraction(0, 1)
    ship_role: ShipRole = ShipRole.TRADE
    buildable: bool = True
    capturable: bool = False
    draft_class: DraftClass = DraftClass.SHALLOW
    cannons: int = 0
    deterrence_rating: Fraction = Fraction(0, 1)
    boarding_mult: Fraction = Fraction(1, 1)
    anti_boarding: bool = False
    origin_region: str = ""
    repair_cost_multiplier: Fraction = Fraction(1, 1)
    reference_price: Fraction = Fraction(0, 1)
    build_days: int = 0

    def __post_init__(self) -> None:
        if not self.ship_type_id:
            raise ValueError("ShipTypeSpec.ship_type_id must be non-empty")
        if self.speed_cells_per_tick <= 0:
            raise ValueError(
                f"speed_cells_per_tick must be > 0, got {self.speed_cells_per_tick}"
            )
        if self.cargo_capacity < 0:
            raise ValueError(
                f"cargo_capacity must be >= 0, got {self.cargo_capacity}"
            )
        if self.crew_wage_per_day < 0:
            raise ValueError(
                f"crew_wage_per_day must be >= 0, got {self.crew_wage_per_day}"
            )
        if isinstance(self.min_crew, bool) or not isinstance(self.min_crew, int):
            raise TypeError("min_crew must be int")
        if isinstance(self.standard_crew, bool) or not isinstance(self.standard_crew, int):
            raise TypeError("standard_crew must be int")
        if isinstance(self.max_crew, bool) or not isinstance(self.max_crew, int):
            raise TypeError("max_crew must be int")
        if self.min_crew < 0:
            raise ValueError(f"min_crew must be >= 0, got {self.min_crew}")
        if self.standard_crew < 0:
            raise ValueError(f"standard_crew must be >= 0, got {self.standard_crew}")
        if self.max_crew < 0:
            raise ValueError(f"max_crew must be >= 0, got {self.max_crew}")

        # 兩段水手制向下相容：若未單獨填寫 standard_crew，自動對齊 min_crew
        resolved_standard = (
            self.min_crew
            if self.standard_crew == 0 and self.min_crew > 0
            else self.standard_crew
        )
        if resolved_standard != self.standard_crew:
            object.__setattr__(self, "standard_crew", resolved_standard)
        if resolved_standard < self.min_crew:
            raise ValueError(
                f"standard_crew ({resolved_standard}) must be >= min_crew ({self.min_crew})"
            )
        resolved_max = (
            resolved_standard
            if self.max_crew == 0 and resolved_standard > 0
            else self.max_crew
        )
        if resolved_max != self.max_crew:
            object.__setattr__(self, "max_crew", resolved_max)
        if resolved_max < resolved_standard:
            raise ValueError(
                f"max_crew ({resolved_max}) must be >= standard_crew ({resolved_standard})"
            )

        if self.sailor_wage_per_day is not None:
            if self.sailor_wage_per_day < 0:
                raise ValueError(
                    f"sailor_wage_per_day must be >= 0, got {self.sailor_wage_per_day}"
                )
            expected_wage = Fraction(resolved_standard, 1) * self.sailor_wage_per_day
            if self.crew_wage_per_day != expected_wage:
                raise ValueError(
                    f"crew_wage_per_day ({self.crew_wage_per_day}) must equal "
                    f"standard_crew * sailor_wage_per_day ({expected_wage})"
                )
        if self.max_hull <= 0:
            raise ValueError(f"max_hull must be > 0, got {self.max_hull}")
        if self.base_wear_rate_per_sailing_day < 0:
            raise ValueError(
                f"base_wear_rate_per_sailing_day must be >= 0, "
                f"got {self.base_wear_rate_per_sailing_day}"
            )
        if self.rough_sea_wear_factor < 0:
            raise ValueError(
                f"rough_sea_wear_factor must be >= 0, got {self.rough_sea_wear_factor}"
            )
        if self.base_price < 0:
            raise ValueError(f"base_price must be >= 0, got {self.base_price}")
        if self.reference_price < 0:
            raise ValueError(f"reference_price must be >= 0, got {self.reference_price}")
        if self.reference_price == 0 and self.base_price > 0:
            object.__setattr__(self, "reference_price", self.base_price)
        elif self.base_price == 0 and self.reference_price > 0:
            object.__setattr__(self, "base_price", self.reference_price)
        elif (
            self.reference_price > 0
            and self.base_price > 0
            and self.reference_price != self.base_price
        ):
            raise ValueError(
                f"reference_price ({self.reference_price}) != base_price ({self.base_price})"
            )

        raw_role: Any = self.ship_role
        if not isinstance(raw_role, ShipRole):
            object.__setattr__(self, "ship_role", ShipRole(raw_role))
        raw_draft: Any = self.draft_class
        if not isinstance(raw_draft, DraftClass):
            object.__setattr__(self, "draft_class", DraftClass(raw_draft))
        if not isinstance(self.buildable, bool):
            raise TypeError("buildable must be bool")
        if not isinstance(self.capturable, bool):
            raise TypeError("capturable must be bool")
        if isinstance(self.cannons, bool) or not isinstance(self.cannons, int):
            raise TypeError("cannons must be int")
        if self.cannons < 0:
            raise ValueError(f"cannons must be >= 0, got {self.cannons}")
        if self.deterrence_rating < 0:
            raise ValueError(
                f"deterrence_rating must be >= 0, got {self.deterrence_rating}"
            )
        if self.boarding_mult <= 0:
            raise ValueError(f"boarding_mult must be > 0, got {self.boarding_mult}")
        if not isinstance(self.anti_boarding, bool):
            raise TypeError("anti_boarding must be bool")
        if self.repair_cost_multiplier <= 0:
            raise ValueError(
                f"repair_cost_multiplier must be > 0, got {self.repair_cost_multiplier}"
            )
        if isinstance(self.build_days, bool) or not isinstance(self.build_days, int):
            raise TypeError("build_days must be int")
        if self.build_days < 0:
            raise ValueError(f"build_days must be >= 0, got {self.build_days}")

    @property
    def effective_reference_price(self) -> Fraction:
        return self.reference_price if self.reference_price > 0 else self.base_price

    @property
    def is_ai_trade_ship(self) -> bool:
        return self.buildable and self.ship_role in AI_MERCHANT_SHIP_ROLES

    @property
    def is_deep_draft(self) -> bool:
        return self.draft_class is DraftClass.DEEP


@dataclass(frozen=True, order=True)
class Ship:
    """單艘船隻個體（隸屬於某一支船隊，獨立持有定點耐久）。"""

    ship_id: str
    ship_type: ShipTypeSpec
    crew_count: int | None = None
    hull_scale: int = 100
    current_hull_raw: int | None = None
    _max_hull_raw: int = field(init=False, repr=False, compare=False)
    _hull_ratio: Fraction = field(init=False, repr=False, compare=False)

    def __post_init__(self) -> None:
        if not self.ship_id:
            raise ValueError("Ship.ship_id must be non-empty")
        resolved_crew = (
            self.ship_type.standard_crew
            if self.crew_count is None
            else self.crew_count
        )
        if isinstance(resolved_crew, bool) or not isinstance(resolved_crew, int):
            raise TypeError("crew_count must be int")
        if resolved_crew < 0:
            raise ValueError(f"crew_count must be >= 0, got {resolved_crew}")
        if self.ship_type.max_crew > 0 and resolved_crew > self.ship_type.max_crew:
            raise ValueError(
                f"crew_count ({resolved_crew}) exceeds max_crew ({self.ship_type.max_crew})"
            )
        object.__setattr__(self, "crew_count", resolved_crew)

        if isinstance(self.hull_scale, bool) or not isinstance(self.hull_scale, int):
            raise TypeError("hull_scale must be int")
        if self.hull_scale < 1:
            raise ValueError(f"hull_scale must be >= 1, got {self.hull_scale}")
        max_hull_scaled = self.ship_type.max_hull * self.hull_scale
        if max_hull_scaled.denominator != 1 or max_hull_scaled.numerator < 1:
            raise ValueError(
                f"max_hull ({self.ship_type.max_hull}) * hull_scale ({self.hull_scale}) "
                f"must be a positive exact integer, got {max_hull_scaled}"
            )
        max_raw = max_hull_scaled.numerator
        resolved_hull = max_raw if self.current_hull_raw is None else self.current_hull_raw
        if isinstance(resolved_hull, bool) or not isinstance(resolved_hull, int):
            raise TypeError("current_hull_raw must be int")
        if resolved_hull < 0 or resolved_hull > max_raw:
            raise ValueError(
                f"current_hull_raw ({resolved_hull}) out of bounds [0, {max_raw}]"
            )
        object.__setattr__(self, "current_hull_raw", resolved_hull)
        object.__setattr__(self, "_max_hull_raw", max_raw)
        object.__setattr__(self, "_hull_ratio", Fraction(resolved_hull, max_raw))

    @property
    def max_hull_raw(self) -> int:
        return self._max_hull_raw

    @property
    def effective_hull_raw(self) -> int:
        assert self.current_hull_raw is not None
        return self.current_hull_raw

    @property
    def hull_ratio(self) -> Fraction:
        return self._hull_ratio

    @property
    def current_hull(self) -> Fraction:
        return Fraction(self.effective_hull_raw, self.hull_scale)

    def with_hull_raw(self, new_hull_raw: int) -> Ship:
        return Ship(
            ship_id=self.ship_id,
            ship_type=self.ship_type,
            crew_count=self.effective_crew_count,
            hull_scale=self.hull_scale,
            current_hull_raw=new_hull_raw,
        )

    def with_crew_count(self, new_crew: int) -> Ship:
        return Ship(
            ship_id=self.ship_id,
            ship_type=self.ship_type,
            crew_count=new_crew,
            hull_scale=self.hull_scale,
            current_hull_raw=self.effective_hull_raw,
        )

    def with_hull_and_crew(self, new_hull_raw: int, new_crew: int) -> Ship:
        return Ship(
            ship_id=self.ship_id,
            ship_type=self.ship_type,
            crew_count=new_crew,
            hull_scale=self.hull_scale,
            current_hull_raw=new_hull_raw,
        )

    @property
    def effective_crew_count(self) -> int:
        assert self.crew_count is not None
        return self.crew_count

    @property
    def daily_crew_wage(self) -> Fraction:
        if self.ship_type.sailor_wage_per_day is not None:
            return (
                Fraction(self.effective_crew_count, 1)
                * self.ship_type.sailor_wage_per_day
            )
        return self.ship_type.crew_wage_per_day


def resolve_good_cargo_space(
    good_id: str,
    *,
    per_good_spaces: Mapping[str, Fraction] | None,
    default_space: Fraction,
) -> Fraction:
    """查詢單一貨物之單位佔艙空間係數，並驗證結果嚴格大於 0。"""
    space = (
        per_good_spaces[good_id]
        if per_good_spaces is not None and good_id in per_good_spaces
        else default_space
    )
    if space <= 0:
        raise ValueError(
            f"Cargo space per unit for {good_id!r} must be > 0, got {space}"
        )
    return space


def _to_non_negative_money(value: Fraction | Money, money_scale: int) -> Money:
    if isinstance(value, Money):
        if value.scale != money_scale:
            raise ValueError(
                f"Money scale {value.scale} != cargo_hold money_scale {money_scale}"
            )
        if value.raw < 0:
            raise ValueError(f"Cost must be >= 0, got raw={value.raw}")
        return value
    if isinstance(value, Fraction):
        if value < 0:
            raise ValueError(f"Cost must be >= 0, got {value}")
        return Money.from_fraction(
            value, money_scale, rounding=MoneyRounding.CITY_PAYS
        )
    raise TypeError(f"Cost must be Fraction or Money, got {type(value).__name__}")


@dataclass(frozen=True)
class CargoLotAge:
    """單一貨物在船艙內之貨齡紀錄（供 7A 漸進讓價與強制斬倉追蹤使用）。"""

    hops_held: int
    first_loaded_tick: int

    def __post_init__(self) -> None:
        if self.hops_held < 0:
            raise ValueError(f"hops_held must be >= 0, got {self.hops_held}")
        if self.first_loaded_tick < 0:
            raise ValueError(
                f"first_loaded_tick must be >= 0, got {self.first_loaded_tick}"
            )


class CargoHold:
    """船隊共用混裝貨艙（採與倉庫一致之總成本記帳與出庫歸零規則）。"""

    def __init__(self, *, qty_scale: int, money_scale: int) -> None:
        if qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {qty_scale}")
        if money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {money_scale}")
        self._qty_scale = qty_scale
        self._money_scale = money_scale
        self._slots: dict[str, InventorySlot] = {}
        self._lot_ages: dict[str, CargoLotAge] = {}
        self._ex_tax_costs_raw: dict[str, int] = {}

    @property
    def qty_scale(self) -> int:
        return self._qty_scale

    @property
    def money_scale(self) -> int:
        return self._money_scale

    def _validate_qty(self, quantity: Quantity) -> None:
        if not isinstance(quantity, Quantity):
            raise TypeError(f"Expected Quantity, got {type(quantity).__name__}")
        if quantity.scale != self._qty_scale:
            raise ValueError(
                f"Quantity scale {quantity.scale} != cargo_hold qty_scale {self._qty_scale}"
            )

    def quantity_of(self, good_id: str) -> Quantity:
        slot = self._slots.get(good_id)
        if slot is None:
            return Quantity.zero(self._qty_scale)
        return slot.quantity

    def whole_units_of(self, good_id: str) -> int:
        """回傳船艙內指定貨物之整數件數（向下取整，不含 < 1 件餘料）。"""
        return self.quantity_of(good_id).raw // self._qty_scale

    def total_cost_of(self, good_id: str) -> Money:
        slot = self._slots.get(good_id)
        if slot is None or slot.quantity.raw == 0:
            return Money.zero(self._money_scale)
        return slot.total_cost

    def ex_tax_cost_raw_of(self, good_id: str) -> int:
        """查詢船艙單一貨物平行維護之不含稅會計帳面成本（raw 整數）。"""
        slot = self._slots.get(good_id)
        if slot is None or slot.quantity.raw == 0:
            return 0
        return self._ex_tax_costs_raw.get(good_id, 0)

    def total_ex_tax_inventory_value_raw(self) -> int:
        """回傳全船艙所有在艙貨物之不含稅會計帳面成本總和（raw 整數，O(|goods|)）。"""
        return sum(
            self._ex_tax_costs_raw.get(gid, 0)
            for gid, slot in self._slots.items()
            if slot.quantity.raw > 0
        )

    def avg_unit_cost_of(self, good_id: str) -> Fraction:
        return self.slot_of(good_id).avg_unit_cost

    def slot_of(self, good_id: str) -> InventorySlot:
        return InventorySlot(
            good_id=good_id,
            quantity=self.quantity_of(good_id),
            total_cost=self.total_cost_of(good_id),
        )

    def list_goods(self) -> tuple[str, ...]:
        """依 good_id 字典序回傳目前有紀錄（含曾持有）之貨物 ID。"""
        return tuple(sorted(self._slots.keys()))

    def list_active_goods(self) -> tuple[str, ...]:
        """依 good_id 字典序回傳目前貨量 > 0 之貨物 ID。"""
        return tuple(
            sorted(gid for gid, slot in self._slots.items() if slot.quantity.raw > 0)
        )

    def has_active_cargo(self) -> bool:
        """O(N_slots) 零配置快速檢查艙內是否尚有任何貨量 > 0 之貨物。"""
        for slot in self._slots.values():
            if slot.quantity.raw > 0:
                return True
        return False

    def lot_age_of(self, good_id: str) -> CargoLotAge | None:
        return self._lot_ages.get(good_id)

    def used_cargo_space(
        self,
        *,
        per_good_spaces: Mapping[str, Fraction] | None = None,
        default_space: Fraction,
    ) -> Fraction:
        """依各貨單位佔艙係數計算目前總已佔用艙位。"""
        total = Fraction(0)
        for gid in self.list_active_goods():
            qty = self.quantity_of(gid)
            space = resolve_good_cargo_space(
                gid,
                per_good_spaces=per_good_spaces,
                default_space=default_space,
            )
            total += qty.to_fraction() * space
        return total

    def deposit_with_total_cost(
        self,
        good_id: str,
        quantity: Quantity,
        total_cost: Fraction | Money,
        *,
        loaded_tick: int = 0,
        source_lot_age: CargoLotAge | None = None,
        ex_tax_cost_raw: int | None = None,
    ) -> InventorySlot:
        """累加總成本入艙；平行記錄不含稅會計成本；保留較舊貨齡以防無限重置。"""
        self._validate_qty(quantity)
        if quantity.raw <= 0:
            raise ValueError(f"Deposit quantity must be > 0, got raw={quantity.raw}")
        if loaded_tick < 0:
            raise ValueError(f"loaded_tick must be >= 0, got {loaded_tick}")
        added_cost = _to_non_negative_money(total_cost, self._money_scale)
        if ex_tax_cost_raw is not None:
            if isinstance(ex_tax_cost_raw, bool) or not isinstance(ex_tax_cost_raw, int):
                raise TypeError("ex_tax_cost_raw must be int | None")
            if ex_tax_cost_raw < 0:
                raise ValueError(f"ex_tax_cost_raw must be >= 0, got {ex_tax_cost_raw}")
            added_ex_tax_raw = ex_tax_cost_raw
        else:
            added_ex_tax_raw = added_cost.raw

        old_qty = self.quantity_of(good_id)
        old_total_cost = self.total_cost_of(good_id)
        old_ex_tax_raw = self.ex_tax_cost_raw_of(good_id)
        new_qty = old_qty + quantity
        new_total_cost = old_total_cost + added_cost

        incoming_age = (
            source_lot_age
            if source_lot_age is not None
            else CargoLotAge(hops_held=0, first_loaded_tick=loaded_tick)
        )
        if old_qty.raw == 0:
            self._lot_ages[good_id] = incoming_age
        else:
            prev_age = self._lot_ages[good_id]
            self._lot_ages[good_id] = CargoLotAge(
                hops_held=max(prev_age.hops_held, incoming_age.hops_held),
                first_loaded_tick=min(
                    prev_age.first_loaded_tick, incoming_age.first_loaded_tick
                ),
            )

        slot = InventorySlot(
            good_id=good_id,
            quantity=new_qty,
            total_cost=new_total_cost,
        )
        self._slots[good_id] = slot
        self._ex_tax_costs_raw[good_id] = old_ex_tax_raw + added_ex_tax_raw
        return slot

    def withdraw_with_ex_tax(
        self, good_id: str, quantity: Quantity
    ) -> tuple[Money, int]:
        """出艙並同時回傳 (含稅傳統總成本 Money, 不含稅會計進貨成本 raw)。"""
        self._validate_qty(quantity)
        if quantity.raw < 0:
            raise ValueError(
                f"Withdraw quantity must be >= 0, got raw={quantity.raw}"
            )
        if quantity.raw == 0:
            return (Money.zero(self._money_scale), 0)

        current_qty = self.quantity_of(good_id)
        if quantity > current_qty:
            raise InsufficientStockError(
                f"CargoHold has insufficient stock of {good_id!r}: "
                f"available_raw={current_qty.raw}, requested_raw={quantity.raw}"
            )

        current_total_cost = self.total_cost_of(good_id)
        current_ex_tax_raw = self.ex_tax_cost_raw_of(good_id)
        remaining_qty = current_qty - quantity

        if remaining_qty.raw == 0:
            withdrawn_cost = current_total_cost
            remaining_total_cost = Money.zero(self._money_scale)
            withdrawn_ex_tax_raw = current_ex_tax_raw
            remaining_ex_tax_raw = 0
            self._lot_ages.pop(good_id, None)
        else:
            withdrawn_raw = (current_total_cost.raw * quantity.raw) // current_qty.raw
            withdrawn_cost = Money(raw=withdrawn_raw, scale=self._money_scale)
            remaining_total_cost = current_total_cost - withdrawn_cost
            withdrawn_ex_tax_raw = (current_ex_tax_raw * quantity.raw) // current_qty.raw
            remaining_ex_tax_raw = current_ex_tax_raw - withdrawn_ex_tax_raw

        self._slots[good_id] = InventorySlot(
            good_id=good_id,
            quantity=remaining_qty,
            total_cost=remaining_total_cost,
        )
        self._ex_tax_costs_raw[good_id] = remaining_ex_tax_raw
        return (withdrawn_cost, withdrawn_ex_tax_raw)

    def withdraw(self, good_id: str, quantity: Quantity) -> Money:
        """出艙並按 §4.4 向下取整規則扣減總成本（歸零時總成本與貨齡強制歸零）。"""
        return self.withdraw_with_ex_tax(good_id, quantity)[0]

    def increment_all_hops(self) -> None:
        """船隊靠港時，為所有仍在船上之貨物跳港站數加 1。"""
        for gid in self.list_active_goods():
            age = self._lot_ages[gid]
            self._lot_ages[gid] = CargoLotAge(
                hops_held=age.hops_held + 1,
                first_loaded_tick=age.first_loaded_tick,
            )


class FleetStatus(str, Enum):
    """船隊航行狀態。"""

    DOCKED = "docked"
    SAILING = "sailing"


class Fleet:
    """海上船隊實體（可由 1 艘或多艘船組成，具統一航速與共用混裝總貨艙）。"""

    def __init__(
        self,
        *,
        fleet_id: str,
        owner_account: AccountId,
        ships: tuple[Ship, ...],
        port_id: str,
        qty_scale: int,
        money_scale: int,
        arrived_tick: int = 0,
        home_port_id: str | None = None,
        repair_complete_tick: int = 0,
        min_depart_tick_floor: int = 0,
        has_cargo_activity_at_port: bool = False,
        queued_destination_id: str = "",
        queued_waypoints: Iterable[str] = (),
    ) -> None:
        if not fleet_id:
            raise ValueError("fleet_id must be non-empty")
        if owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            raise FleetOwnershipError(
                f"Fleet owner must be PLAYER or TRADER, got {owner_account.account_type.value}"
            )
        if not ships:
            raise ValueError("Fleet must contain at least one ship")
        if not port_id:
            raise ValueError("Initial port_id must be non-empty")
        if arrived_tick < 0:
            raise ValueError(f"arrived_tick must be >= 0, got {arrived_tick}")
        if home_port_id is not None and not home_port_id.strip():
            raise ValueError("home_port_id must be non-empty when provided")

        seen_ship_ids: set[str] = set()
        for ship in ships:
            if ship.ship_id in seen_ship_ids:
                raise ValueError(f"Duplicate ship_id in fleet: {ship.ship_id!r}")
            seen_ship_ids.add(ship.ship_id)

        self._fleet_id = fleet_id
        self._owner_account = owner_account
        self._ships: tuple[Ship, ...] = tuple(sorted(ships, key=lambda s: s.ship_id))
        self._min_hull_ratio: Fraction = Fraction(1)
        self._has_deep_draft_ship: bool = False
        self._deep_draft_cargo_capacity: Fraction = Fraction(0)
        self._speed_cells_per_tick: Fraction = Fraction(0)
        self._total_cargo_capacity: Fraction = Fraction(0)
        self._crew_wage_per_day: Fraction = Fraction(0)
        self._total_crew: int = 0
        self._total_min_crew: int = 0
        self._total_max_crew: int = 0
        self._total_deterrence_rating: Fraction = Fraction(0)
        self._armory_pts: int = 0
        self._auto_recruit_mode: str = "min_crew"
        self._auto_armory_enabled: bool = False
        self._auto_armory_max_unit_price_raw: int = 0
        self._active_battle_id: str | None = None
        self._pirate_immunity_until_tick: int = 0
        self._pirate_intercept_cooldown_until_tick: int = 0
        self._effective_speed_cache: tuple[HullRepairConfig, Fraction] | None = None
        self._refresh_ship_caches()
        self._status = FleetStatus.DOCKED
        self._current_port_id: str | None = port_id
        self._arrived_tick = arrived_tick
        self._home_port_id: str | None = home_port_id
        self._voyage: VoyageState | None = None
        self._cargo_hold = CargoHold(qty_scale=qty_scale, money_scale=money_scale)
        self._repair_complete_tick: int = repair_complete_tick
        self._min_depart_tick_floor: int = min_depart_tick_floor
        self._has_cargo_activity_at_port: bool = bool(has_cargo_activity_at_port)
        self._queued_destination_id: str = str(queued_destination_id)
        self._queued_waypoints: tuple[str, ...] = tuple(
            str(wp) for wp in queued_waypoints if str(wp)
        )

    @property
    def fleet_id(self) -> str:
        return self._fleet_id

    @property
    def home_port_id(self) -> str | None:
        return self._home_port_id

    @property
    def owner_account(self) -> AccountId:
        return self._owner_account

    @property
    def ships(self) -> tuple[Ship, ...]:
        return self._ships

    @property
    def status(self) -> FleetStatus:
        return self._status

    @property
    def current_port_id(self) -> str | None:
        return self._current_port_id

    @property
    def arrived_tick(self) -> int:
        return self._arrived_tick

    @property
    def repair_complete_tick(self) -> int:
        return self._repair_complete_tick

    @property
    def min_depart_tick_floor(self) -> int:
        return self._min_depart_tick_floor

    @property
    def has_cargo_activity_at_port(self) -> bool:
        return self._has_cargo_activity_at_port

    @property
    def queued_destination_id(self) -> str:
        return self._queued_destination_id

    @property
    def queued_waypoints(self) -> tuple[str, ...]:
        return self._queued_waypoints

    def mark_cargo_activity_at_port(self) -> None:
        """標記本船隊於本次靠港停留期間已發生實際買賣或倉船裝卸。"""
        self._has_cargo_activity_at_port = True

    def clear_cargo_activity_at_port(self) -> None:
        """清除本港貨務活動旗標（抵港或離港重置）。"""
        self._has_cargo_activity_at_port = False

    def set_queued_departure(
        self, destination_id: str, waypoints: Iterable[str] = ()
    ) -> None:
        """設定維修／停泊期滿後之預約自動出航目的地與中繼節點。"""
        self._queued_destination_id = str(destination_id)
        self._queued_waypoints = tuple(str(wp) for wp in waypoints if str(wp))

    def clear_queued_departure(self) -> None:
        """清除預約出航指令。"""
        self._queued_destination_id = ""
        self._queued_waypoints = ()

    def is_repairing(self, current_tick: int) -> bool:
        """回傳船隊是否仍於船塢施工期間（嚴禁逐小時掃描，僅比對完成時刻）。"""
        return (
            self._status is FleetStatus.DOCKED
            and current_tick < self._repair_complete_tick
        )

    def earliest_departure_tick(
        self, port_min_stay_ticks: int, *, zero_stay_if_no_cargo: bool = False
    ) -> int:
        """實際可離港時刻 = max(基準停留門檻, 維修完成時刻, 併隊保留下限)。"""
        base_threshold = (
            self._arrived_tick
            if (zero_stay_if_no_cargo and not self._has_cargo_activity_at_port)
            else self._arrived_tick + port_min_stay_ticks
        )
        return max(
            base_threshold,
            self._repair_complete_tick,
            self._min_depart_tick_floor,
        )

    @property
    def min_hull_ratio(self) -> Fraction:
        """隊內所有船隻之最低船體耐久比例（[0, 1]）。"""
        return self._min_hull_ratio

    def _refresh_ship_caches(self) -> None:
        ships = self._ships
        self._min_hull_ratio = min(s.hull_ratio for s in ships)
        has_deep = False
        deep_cap = Fraction(0)
        min_speed = ships[0].ship_type.speed_cells_per_tick
        tot_cap = Fraction(0)
        tot_wage = Fraction(0)
        tot_crew = 0
        tot_min_crew = 0
        tot_max_crew = 0
        tot_det = Fraction(0)
        for s in ships:
            st = s.ship_type
            cap = st.cargo_capacity
            tot_cap += cap
            if st.is_deep_draft:
                has_deep = True
                deep_cap += cap
            if st.speed_cells_per_tick < min_speed:
                min_speed = st.speed_cells_per_tick
            tot_wage += s.daily_crew_wage
            tot_crew += s.effective_crew_count
            tot_min_crew += st.min_crew
            tot_max_crew += st.max_crew if st.max_crew > 0 else st.standard_crew
            tot_det += st.deterrence_rating
        self._has_deep_draft_ship = has_deep
        self._deep_draft_cargo_capacity = deep_cap
        self._speed_cells_per_tick = min_speed
        self._total_cargo_capacity = tot_cap
        self._crew_wage_per_day = tot_wage
        self._total_crew = tot_crew
        self._total_min_crew = tot_min_crew
        self._total_max_crew = tot_max_crew
        self._total_deterrence_rating = tot_det
        cap_pts = tot_max_crew * 100
        if self._armory_pts > cap_pts:
            self._armory_pts = cap_pts
        self._effective_speed_cache = None

    @property
    def total_min_crew(self) -> int:
        return self._total_min_crew

    @property
    def total_max_crew(self) -> int:
        return self._total_max_crew

    @property
    def total_deterrence_rating(self) -> Fraction:
        return self._total_deterrence_rating

    @property
    def has_min_crew_to_depart(self) -> bool:
        return self._total_crew >= self._total_min_crew

    @property
    def armory_pts(self) -> int:
        return self._armory_pts

    @property
    def armory_pts_cap(self) -> int:
        return self._total_max_crew * 100

    def set_armory_pts(self, pts: int) -> None:
        self._armory_pts = max(0, min(self.armory_pts_cap, int(pts)))

    def add_armory_pts(self, delta: int) -> int:
        if delta <= 0:
            return 0
        before = self._armory_pts
        self._armory_pts = min(self.armory_pts_cap, before + int(delta))
        return self._armory_pts - before

    def consume_armory_pts(self, amount: int) -> int:
        if amount <= 0:
            return 0
        used = min(self._armory_pts, int(amount))
        self._armory_pts -= used
        return used

    @property
    def auto_recruit_mode(self) -> str:
        return self._auto_recruit_mode

    def set_auto_recruit_mode(self, mode: str) -> None:
        if mode not in ("off", "min_crew", "max_crew"):
            raise ValueError(f"Invalid auto_recruit_mode: {mode!r}")
        self._auto_recruit_mode = mode

    @property
    def auto_armory_enabled(self) -> bool:
        return self._auto_armory_enabled

    @property
    def auto_armory_max_unit_price_raw(self) -> int:
        return self._auto_armory_max_unit_price_raw

    def set_auto_armory(self, enabled: bool, max_unit_price_raw: int = 0) -> None:
        self._auto_armory_enabled = bool(enabled)
        self._auto_armory_max_unit_price_raw = max(0, int(max_unit_price_raw))

    @property
    def active_battle_id(self) -> str | None:
        return self._active_battle_id

    @property
    def in_combat(self) -> bool:
        return self._active_battle_id is not None

    def set_active_battle_id(self, battle_id: str | None) -> None:
        self._active_battle_id = battle_id

    @property
    def pirate_immunity_until_tick(self) -> int:
        return self._pirate_immunity_until_tick

    def set_pirate_immunity_until_tick(self, tick: int) -> None:
        self._pirate_immunity_until_tick = max(0, int(tick))

    @property
    def pirate_intercept_cooldown_until_tick(self) -> int:
        return self._pirate_intercept_cooldown_until_tick

    def set_pirate_intercept_cooldown_until_tick(self, tick: int) -> None:
        self._pirate_intercept_cooldown_until_tick = max(0, int(tick))

    def crew_speed_multiplier(
        self, floor_ratio: Fraction = Fraction(1, 2)
    ) -> Fraction:
        if self._total_min_crew <= 0 or self._total_crew >= self._total_min_crew:
            return Fraction(1, 1)
        if self._total_crew <= 0:
            return floor_ratio
        ratio = Fraction(self._total_crew, self._total_min_crew)
        return max(floor_ratio, ratio)

    def effective_speed_cells_per_tick(
        self,
        hull_config: HullRepairConfig | None = None,
        *,
        undercrew_floor_ratio: Fraction = Fraction(1, 2),
    ) -> Fraction:
        """隊內最慢有效航速（綠燈 100%，黃燈線性降速 × 缺員降速倍率）。"""
        crew_mult = self.crew_speed_multiplier(undercrew_floor_ratio)
        if hull_config is None or not hull_config.enabled:
            return self._speed_cells_per_tick * crew_mult
        cached = self._effective_speed_cache
        if cached is not None and (cached[0] is hull_config or cached[0] == hull_config):
            return cached[1] * crew_mult
        speed = min(
            s.ship_type.speed_cells_per_tick
            * compute_hull_speed_multiplier(s.hull_ratio, hull_config)
            for s in self._ships
        )
        self._effective_speed_cache = (hull_config, speed)
        return speed * crew_mult

    @property
    def voyage(self) -> VoyageState | None:
        return self._voyage

    @property
    def cargo_hold(self) -> CargoHold:
        return self._cargo_hold

    @property
    def speed_cells_per_tick(self) -> Fraction:
        """船隊航速取決於隊內最慢的那艘船（economy_v8.md §7.2）。"""
        return self._speed_cells_per_tick

    @property
    def total_cargo_capacity(self) -> Fraction:
        """船隊共用總貨艙容量等於隊內各船容量加總（economy_v8.md §7.2）。"""
        return self._total_cargo_capacity

    @property
    def has_deep_draft_ship(self) -> bool:
        """隊內是否含至少一艘深吃水船隻（L4B.2 淺水港駁船判準）。"""
        return self._has_deep_draft_ship

    @property
    def deep_draft_cargo_capacity(self) -> Fraction:
        """隊內深吃水船隻合計倉容（供抵港駁船費用計算）。"""
        return self._deep_draft_cargo_capacity

    @property
    def crew_wage_per_day(self) -> Fraction:
        """船隊每日船員薪資總額（economy_v8.md §4.2）。"""
        return self._crew_wage_per_day

    @property
    def total_crew(self) -> int:
        """船隊目前編制總水手人數。"""
        return self._total_crew

    @property
    def docked_sort_key(self) -> tuple[int, str]:
        """同 tick 同港排隊固定順序：依進港先後，同 tick 依船隊編號字典序（§3.1）。"""
        return (self._arrived_tick, self._fleet_id)

    def remaining_cargo_space(
        self,
        *,
        per_good_spaces: Mapping[str, Fraction] | None = None,
        default_space: Fraction,
    ) -> Fraction:
        used = self._cargo_hold.used_cargo_space(
            per_good_spaces=per_good_spaces,
            default_space=default_space,
        )
        return self.total_cargo_capacity - used

    def ensure_can_load(
        self,
        good_id: str,
        quantity: Quantity,
        *,
        per_good_spaces: Mapping[str, Fraction] | None = None,
        default_space: Fraction,
    ) -> None:
        if quantity.raw <= 0:
            raise ValueError(f"Load quantity must be > 0, got raw={quantity.raw}")
        unit_space = resolve_good_cargo_space(
            good_id,
            per_good_spaces=per_good_spaces,
            default_space=default_space,
        )
        needed = quantity.to_fraction() * unit_space
        remaining = self.remaining_cargo_space(
            per_good_spaces=per_good_spaces,
            default_space=default_space,
        )
        if needed > remaining:
            raise CargoCapacityExceededError(
                f"Fleet {self._fleet_id!r} cargo capacity exceeded loading {good_id!r}: "
                f"needed_space={needed}, remaining_space={remaining}"
            )

    def replace_ships(self, new_ships: tuple[Ship, ...]) -> None:
        if not new_ships:
            raise ValueError("Fleet must keep at least one ship")
        seen: set[str] = set()
        for ship in new_ships:
            if ship.ship_id in seen:
                raise ValueError(f"Duplicate ship_id in fleet: {ship.ship_id!r}")
            seen.add(ship.ship_id)
        self._ships = tuple(sorted(new_ships, key=lambda s: s.ship_id))
        self._refresh_ship_caches()

    def update_ships_hull(
        self, updated_hull_raw_by_ship_id: Mapping[str, int]
    ) -> None:
        """就地更新船隊內指定船隻之定點耐久度（保持順序與其餘屬性不變）。"""
        if not updated_hull_raw_by_ship_id:
            return
        self._ships = tuple(
            ship.with_hull_raw(updated_hull_raw_by_ship_id[ship.ship_id])
            if ship.ship_id in updated_hull_raw_by_ship_id
            else ship
            for ship in self._ships
        )
        self._min_hull_ratio = min(s.hull_ratio for s in self._ships)
        self._effective_speed_cache = None

    def start_repair(
        self,
        *,
        complete_tick: int,
        updated_hull_raw_by_ship_id: Mapping[str, int],
    ) -> None:
        """進入船塢施工，鎖定預計完成時刻並寫入修後耐久值。"""
        if self._status is not FleetStatus.DOCKED:
            raise FleetNotDockedError(
                f"Fleet {self._fleet_id!r} must be docked to start repair"
            )
        if complete_tick < 0:
            raise ValueError(f"complete_tick must be >= 0, got {complete_tick}")
        self._repair_complete_tick = max(self._repair_complete_tick, complete_tick)
        self.update_ships_hull(updated_hull_raw_by_ship_id)

    def set_dock_timing_state(
        self,
        *,
        arrived_tick: int,
        repair_complete_tick: int,
        min_depart_tick_floor: int,
    ) -> None:
        """更新船隊停泊與冷卻時刻狀態（主要供同港併隊保持較晚限制時刻用）。"""
        self._arrived_tick = arrived_tick
        self._repair_complete_tick = repair_complete_tick
        self._min_depart_tick_floor = min_depart_tick_floor

    def start_voyage(self, voyage: VoyageState) -> None:
        if self._status is not FleetStatus.DOCKED:
            raise FleetNotDockedError(
                f"Fleet {self._fleet_id!r} is already sailing"
            )
        if self._current_port_id != voyage.route.origin_port_id:
            raise FleetNotDockedAtPortError(
                f"Fleet {self._fleet_id!r} is at {self._current_port_id!r}, "
                f"cannot depart from {voyage.route.origin_port_id!r}"
            )
        self._status = FleetStatus.SAILING
        self._current_port_id = None
        self._repair_complete_tick = 0
        self._min_depart_tick_floor = 0
        self._has_cargo_activity_at_port = False
        self.clear_queued_departure()
        self._voyage = voyage

    def advance_voyage_tick(
        self, *, current_tick: int, min_voyage_ticks: int
    ) -> bool:
        """若船隊正在海上航行，推進 1 tick 並回傳是否於本 tick 靠港。"""
        if self._status is not FleetStatus.SAILING or self._voyage is None:
            return False
        next_voyage, arrived = self._voyage.advance_one_tick(
            min_voyage_ticks=min_voyage_ticks
        )
        if arrived:
            dest_port = self._voyage.route.destination_port_id
            self._status = FleetStatus.DOCKED
            self._current_port_id = dest_port
            self._arrived_tick = current_tick
            self._has_cargo_activity_at_port = False
            self._voyage = None
            return True
        self._voyage = next_voyage
        return False

    def set_voyage_bucket_id(self, bucket_id: int) -> None:
        """更新航行中船隊之空間碰撞桶槽 ID（零配置 O(1) 原地更新）。"""
        if self._voyage is not None and self._voyage.current_bucket_id != bucket_id:
            object.__setattr__(self._voyage, "current_bucket_id", bucket_id)

    def replace_voyage(self, new_voyage: VoyageState) -> None:
        """航行中途改道：原地置換 VoyageState（維持 STATUS_SAILING 與原 departed_tick）。"""
        if self._status is not FleetStatus.SAILING or self._voyage is None:
            raise FleetNotDockedError(
                f"Fleet {self._fleet_id!r} is not sailing and cannot replace voyage"
            )
        if self.in_combat:
            raise FleetInCombatError(
                f"Fleet {self._fleet_id!r} is in combat and cannot replace voyage"
            )
        self._voyage = new_voyage

    def to_dict(self) -> dict[str, Any]:
        """匯出船隊機動與狀態字典（零浮點；供存檔與跨層檢查使用）。"""
        return {
            "fleet_id": self._fleet_id,
            "owner_account": [
                self._owner_account.account_type.value,
                self._owner_account.entity_id,
            ],
            "status": self._status.value,
            "current_port_id": self._current_port_id,
            "arrived_tick": self._arrived_tick,
            "home_port_id": self._home_port_id,
            "repair_complete_tick": self._repair_complete_tick,
            "min_depart_tick_floor": self._min_depart_tick_floor,
            "has_cargo_activity_at_port": self._has_cargo_activity_at_port,
            "queued_destination_id": self._queued_destination_id,
            "queued_waypoints": list(self._queued_waypoints),
            "voyage": self._voyage.to_dict() if self._voyage is not None else None,
            "armory_pts": self._armory_pts,
            "auto_recruit_mode": self._auto_recruit_mode,
            "auto_armory_enabled": self._auto_armory_enabled,
            "auto_armory_max_unit_price_raw": self._auto_armory_max_unit_price_raw,
            "active_battle_id": self._active_battle_id,
            "pirate_immunity_until_tick": self._pirate_immunity_until_tick,
            "pirate_intercept_cooldown_until_tick": self._pirate_intercept_cooldown_until_tick,
        }

    def export_save_state(self) -> dict[str, Any]:
        """匯出船隊存檔狀態字典（對齊 GDScript FleetInstance.export_save_state）。"""
        return self.to_dict()

    def apply_mobility_state(self, data: Mapping[str, Any] | None) -> None:
        """從舊／新存檔字典安全還原貨務活動與預約出航欄位（缺漏時退回預設值）。"""
        if not data:
            return
        self._has_cargo_activity_at_port = bool(
            data.get("has_cargo_activity_at_port", False)
        )
        raw_dest = data.get("queued_destination_id", "")
        self._queued_destination_id = str(raw_dest) if raw_dest is not None else ""
        raw_wps = data.get("queued_waypoints", ())
        if isinstance(raw_wps, (list, tuple)):
            self._queued_waypoints = tuple(str(wp) for wp in raw_wps if str(wp))
        else:
            self._queued_waypoints = ()
        self._pirate_immunity_until_tick = int(
            data.get("pirate_immunity_until_tick", 0)
        )
        self._pirate_intercept_cooldown_until_tick = int(
            data.get("pirate_intercept_cooldown_until_tick", 0)
        )


def _ensure_docked_at_port(fleet: Fleet, port_id: str) -> None:
    if fleet.status is not FleetStatus.DOCKED:
        raise FleetNotDockedError(
            f"Fleet {fleet.fleet_id!r} is sailing and cannot act at port {port_id!r}"
        )
    if fleet.current_port_id != port_id:
        raise FleetNotDockedAtPortError(
            f"Fleet {fleet.fleet_id!r} is docked at {fleet.current_port_id!r}, "
            f"not at {port_id!r}"
        )


def floor_to_whole_units_raw(raw: int, qty_scale: int) -> int:
    """將 raw 數量向下取整至整數件（避免船艙產生 < 1 件之幽靈餘料）。"""
    if raw <= 0 or qty_scale < 1:
        return 0
    return (raw // qty_scale) * qty_scale


def fleet_buy_from_market(
    *,
    fleet: Fleet,
    market: CityMarket,
    round_index: int,
    current_tick: int,
    good_id: str,
    quantity: Quantity,
    per_good_spaces: Mapping[str, Fraction] | None = None,
    default_good_cargo_space: Fraction,
) -> TradeReceipt:
    """停港船隊向城市市場買貨上船（含 2% 貿易稅進船艙總成本；強制整數件入艙杜絕 < 1 件幽靈餘料）。"""
    _ensure_docked_at_port(fleet, market.city_id)
    if quantity.scale != fleet.cargo_hold.qty_scale:
        raise ValueError(
            f"Quantity scale {quantity.scale} != fleet qty_scale {fleet.cargo_hold.qty_scale}"
        )
    whole_raw = floor_to_whole_units_raw(quantity.raw, fleet.cargo_hold.qty_scale)
    if whole_raw <= 0:
        raise ValueError(
            f"Fleet buy quantity must be at least 1 whole unit (qty_scale={fleet.cargo_hold.qty_scale}), "
            f"got raw={quantity.raw}"
        )
    effective_qty = (
        quantity
        if whole_raw == quantity.raw
        else Quantity(raw=whole_raw, scale=quantity.scale)
    )
    fleet.ensure_can_load(
        good_id,
        effective_qty,
        per_good_spaces=per_good_spaces,
        default_space=default_good_cargo_space,
    )
    receipt = market.buy_from_city(
        round_index=round_index,
        buyer_account=fleet.owner_account,
        good_id=good_id,
        quantity=effective_qty,
        buyer_warehouse=None,
        fleet_id=fleet.fleet_id,
    )
    total_cost_with_tax = receipt.quote.trade_amount + receipt.quote.tax_amount
    fleet.cargo_hold.deposit_with_total_cost(
        good_id,
        effective_qty,
        total_cost_with_tax,
        loaded_tick=current_tick,
        ex_tax_cost_raw=receipt.quote.trade_amount.raw,
    )
    if effective_qty.raw > 0:
        fleet.mark_cargo_activity_at_port()
    return receipt


def fleet_sell_to_market(
    *,
    fleet: Fleet,
    market: CityMarket,
    round_index: int,
    good_id: str,
    quantity: Quantity,
) -> TradeReceipt:
    """停港船隊將船艙貨物賣給城市市場（部分賣出強制整數件；全槽清倉允許一次歸零清除舊餘料）。"""
    _ensure_docked_at_port(fleet, market.city_id)
    if quantity.scale != fleet.cargo_hold.qty_scale:
        raise ValueError(
            f"Quantity scale {quantity.scale} != fleet qty_scale {fleet.cargo_hold.qty_scale}"
        )
    if quantity.raw <= 0:
        raise ValueError(f"Sell quantity must be > 0, got raw={quantity.raw}")
    available = fleet.cargo_hold.quantity_of(good_id)
    if quantity > available:
        raise InsufficientStockError(
            f"Fleet {fleet.fleet_id!r} has insufficient {good_id!r} to sell: "
            f"available_raw={available.raw}, requested_raw={quantity.raw}"
        )
    if quantity.raw < available.raw:
        whole_raw = floor_to_whole_units_raw(quantity.raw, fleet.cargo_hold.qty_scale)
        if whole_raw <= 0:
            raise ValueError(
                f"Partial fleet sell quantity must be at least 1 whole unit (qty_scale={fleet.cargo_hold.qty_scale}), "
                f"got raw={quantity.raw}"
            )
        effective_qty = (
            quantity
            if whole_raw == quantity.raw
            else Quantity(raw=whole_raw, scale=quantity.scale)
        )
    else:
        effective_qty = quantity
    receipt = market.sell_to_city(
        round_index=round_index,
        seller_account=fleet.owner_account,
        good_id=good_id,
        quantity=effective_qty,
        seller_warehouse=None,
        defer_accounting=True,
    )
    _, seller_ex_tax_cogs_raw = fleet.cargo_hold.withdraw_with_ex_tax(
        good_id, effective_qty
    )
    if effective_qty.raw > 0:
        fleet.mark_cargo_activity_at_port()
    market.record_fleet_sell_accounting(
        receipt=receipt,
        fleet_id=fleet.fleet_id,
        seller_cogs_raw=seller_ex_tax_cogs_raw,
    )
    return TradeReceipt(
        round_index=receipt.round_index,
        counterparty=receipt.counterparty,
        quote=receipt.quote,
        city_accounting_cogs_raw=receipt.city_accounting_cogs_raw,
        seller_accounting_cogs_raw=seller_ex_tax_cogs_raw,
    )


def _validate_player_warehouse_transfer(fleet: Fleet, warehouse: Warehouse) -> None:
    wid = warehouse.warehouse_id
    _ensure_docked_at_port(fleet, wid.city_id)
    acct_type = fleet.owner_account.account_type
    expected_wh_type = (
        WarehouseOwnerType.PLAYER
        if acct_type is AccountType.PLAYER
        else WarehouseOwnerType.TRADER
        if acct_type is AccountType.TRADER
        else None
    )
    if expected_wh_type is None:
        raise FleetOwnershipError(
            f"Only PLAYER or TRADER fleets can transfer with private merchant warehouses, "
            f"got {fleet.owner_account}"
        )
    if wid.owner_type is not expected_wh_type:
        raise FleetOwnershipError(
            f"Warehouse owner_type {wid.owner_type.value!r} does not match fleet owner "
            f"{fleet.owner_account}"
        )
    if wid.owner_id != fleet.owner_account.entity_id:
        raise FleetOwnershipError(
            f"Warehouse owner {wid.owner_id!r} != fleet owner "
            f"{fleet.owner_account.entity_id!r}"
        )
    if warehouse.qty_scale != fleet.cargo_hold.qty_scale:
        raise ValueError("Warehouse and fleet qty_scale mismatch")
    if warehouse.money_scale != fleet.cargo_hold.money_scale:
        raise ValueError("Warehouse and fleet money_scale mismatch")


def transfer_warehouse_to_fleet(
    *,
    fleet: Fleet,
    warehouse: Warehouse,
    current_tick: int,
    good_id: str,
    quantity: Quantity,
    per_good_spaces: Mapping[str, Fraction] | None = None,
    default_good_cargo_space: Fraction,
) -> Money:
    """從玩家本地邏輯倉庫裝貨上自家停港船隊（免稅、無現金流、照原均價移轉總成本；強制整數件入艙）。"""
    _validate_player_warehouse_transfer(fleet, warehouse)
    if quantity.scale != warehouse.qty_scale:
        raise ValueError(
            f"Quantity scale {quantity.scale} != warehouse qty_scale {warehouse.qty_scale}"
        )
    if quantity.raw <= 0:
        raise ValueError(f"Transfer quantity must be > 0, got raw={quantity.raw}")
    available = warehouse.quantity_of(good_id)
    if quantity > available:
        raise InsufficientStockError(
            f"Warehouse {warehouse.warehouse_id} has insufficient {good_id!r}: "
            f"available_raw={available.raw}, requested_raw={quantity.raw}"
        )
    whole_raw = floor_to_whole_units_raw(quantity.raw, warehouse.qty_scale)
    if whole_raw <= 0:
        raise ValueError(
            f"Warehouse-to-fleet transfer must be at least 1 whole unit (qty_scale={warehouse.qty_scale}), "
            f"got raw={quantity.raw}"
        )
    effective_qty = (
        quantity
        if whole_raw == quantity.raw
        else Quantity(raw=whole_raw, scale=quantity.scale)
    )
    fleet.ensure_can_load(
        good_id,
        effective_qty,
        per_good_spaces=per_good_spaces,
        default_space=default_good_cargo_space,
    )
    moved_cost, moved_acct_raw = warehouse.withdraw_with_accounting(
        good_id, effective_qty
    )
    fleet.cargo_hold.deposit_with_total_cost(
        good_id,
        effective_qty,
        moved_cost,
        loaded_tick=current_tick,
        ex_tax_cost_raw=moved_acct_raw,
    )
    if effective_qty.raw > 0:
        fleet.mark_cargo_activity_at_port()
    return moved_cost


def transfer_fleet_to_warehouse(
    *,
    fleet: Fleet,
    warehouse: Warehouse,
    good_id: str,
    quantity: Quantity,
) -> Money:
    """將停港船隊貨物卸入玩家本地邏輯倉庫（部分卸貨強制整數件；全槽卸空允許清除舊餘料）。"""
    _validate_player_warehouse_transfer(fleet, warehouse)
    if quantity.scale != fleet.cargo_hold.qty_scale:
        raise ValueError(
            f"Quantity scale {quantity.scale} != fleet qty_scale {fleet.cargo_hold.qty_scale}"
        )
    if quantity.raw <= 0:
        raise ValueError(f"Transfer quantity must be > 0, got raw={quantity.raw}")
    available = fleet.cargo_hold.quantity_of(good_id)
    if quantity > available:
        raise InsufficientStockError(
            f"Fleet {fleet.fleet_id!r} has insufficient {good_id!r}: "
            f"available_raw={available.raw}, requested_raw={quantity.raw}"
        )
    if quantity.raw < available.raw:
        whole_raw = floor_to_whole_units_raw(quantity.raw, fleet.cargo_hold.qty_scale)
        if whole_raw <= 0:
            raise ValueError(
                f"Partial fleet-to-warehouse transfer must be at least 1 whole unit (qty_scale={fleet.cargo_hold.qty_scale}), "
                f"got raw={quantity.raw}"
            )
        effective_qty = (
            quantity
            if whole_raw == quantity.raw
            else Quantity(raw=whole_raw, scale=quantity.scale)
        )
    else:
        effective_qty = quantity
    moved_cost, moved_ex_tax_raw = fleet.cargo_hold.withdraw_with_ex_tax(
        good_id, effective_qty
    )
    warehouse.deposit_with_total_cost(
        good_id,
        effective_qty,
        moved_cost,
        accounting_cost_raw=moved_ex_tax_raw,
    )
    if effective_qty.raw > 0:
        fleet.mark_cargo_activity_at_port()
    return moved_cost


class FleetRegistry:
    """管理全海圖船隊、船隻唯一性、同港拆併編組與出航調度。"""

    def __init__(self, *, qty_scale: int, money_scale: int) -> None:
        if qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {qty_scale}")
        if money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {money_scale}")
        self._qty_scale = qty_scale
        self._money_scale = money_scale
        self._fleets: dict[str, Fleet] = {}
        self._ship_ids: set[str] = set()
        self._accounting_engine: AccountingEngine | None = None
        self._sorted_fleet_ids_cache: tuple[str, ...] | None = None
        self._sorted_fleets_cache: tuple[Fleet, ...] | None = None

    def _invalidate_fleet_list_caches(self) -> None:
        self._sorted_fleet_ids_cache = None
        self._sorted_fleets_cache = None

    @property
    def accounting_engine(self) -> AccountingEngine | None:
        return self._accounting_engine

    def set_accounting_engine(self, engine: AccountingEngine | None) -> None:
        self._accounting_engine = engine

    @property
    def qty_scale(self) -> int:
        return self._qty_scale

    @property
    def money_scale(self) -> int:
        return self._money_scale

    def create_fleet(
        self,
        fleet_id: str,
        *,
        owner_account: AccountId,
        port_id: str,
        ships: tuple[Ship, ...],
        sea_chart: SeaChart,
        arrived_tick: int = 0,
        home_port_id: str | None = None,
    ) -> Fleet:
        if fleet_id in self._fleets:
            raise ValueError(f"Fleet already registered: {fleet_id!r}")
        if not sea_chart.is_port(port_id):
            raise ValueError(f"Unknown or non-port node: {port_id!r}")
        if home_port_id is not None and not sea_chart.is_port(home_port_id):
            raise ValueError(f"Unknown or non-port home_port_id: {home_port_id!r}")
        for ship in ships:
            if ship.ship_id in self._ship_ids:
                raise ValueError(
                    f"Ship {ship.ship_id!r} is already assigned to a fleet"
                )
        fleet = Fleet(
            fleet_id=fleet_id,
            owner_account=owner_account,
            ships=ships,
            port_id=port_id,
            qty_scale=self._qty_scale,
            money_scale=self._money_scale,
            arrived_tick=arrived_tick,
            home_port_id=home_port_id,
        )
        self._fleets[fleet_id] = fleet
        self._invalidate_fleet_list_caches()
        for ship in ships:
            self._ship_ids.add(ship.ship_id)
        return fleet

    def get_fleet(self, fleet_id: str) -> Fleet:
        if fleet_id not in self._fleets:
            raise KeyError(f"Fleet not found: {fleet_id!r}")
        return self._fleets[fleet_id]

    def list_fleet_ids(self) -> tuple[str, ...]:
        if self._sorted_fleet_ids_cache is None:
            self._sorted_fleet_ids_cache = tuple(sorted(self._fleets.keys()))
        return self._sorted_fleet_ids_cache

    def list_fleets(self) -> tuple[Fleet, ...]:
        if self._sorted_fleets_cache is None:
            fids = self.list_fleet_ids()
            self._sorted_fleets_cache = tuple(self._fleets[fid] for fid in fids)
        return self._sorted_fleets_cache

    def remove_fleet(self, fleet_id: str) -> Fleet | None:
        fl = self._fleets.pop(fleet_id, None)
        if fl is None:
            return None
        for sh in fl.ships:
            self._ship_ids.discard(sh.ship_id)
        self._invalidate_fleet_list_caches()
        return fl

    def release_ship_ids(self, ship_ids: Iterable[str]) -> None:
        for sid in ship_ids:
            self._ship_ids.discard(sid)

    def register_captured_ship(self, fleet_id: str, ship: Ship) -> None:
        fl = self.get_fleet(fleet_id)
        if ship.ship_id in self._ship_ids:
            raise ValueError(f"Ship {ship.ship_id!r} already registered")
        fl.replace_ships(fl.ships + (ship,))
        self._ship_ids.add(ship.ship_id)

    def reserve_ship_id(self, ship_id: str) -> None:
        self._ship_ids.add(ship_id)

    def has_fleet(self, fleet_id: str) -> bool:
        return fleet_id in self._fleets

    def snapshot_ship_crews(self) -> dict[str, int]:
        """依船隻編號字典序回傳全圖每艘船目前的水手人數快照。"""
        crews: dict[str, int] = {}
        for fl in self.list_fleets():
            for ship in fl.ships:
                crews[ship.ship_id] = ship.effective_crew_count
        return {sid: crews[sid] for sid in sorted(crews.keys())}

    def docked_fleets_at_port(self, port_id: str) -> tuple[Fleet, ...]:
        """回傳目前停泊於指定港口之所有船隊（依進港先後、同 tick 依船隊編號排序）。"""
        docked = [
            fl
            for fl in self._fleets.values()
            if fl.status is FleetStatus.DOCKED and fl.current_port_id == port_id
        ]
        return tuple(sorted(docked, key=lambda fl: fl.docked_sort_key))

    def merge_fleets(
        self,
        *,
        target_fleet_id: str,
        source_fleet_id: str,
        current_tick: int | None = None,
        port_min_stay_ticks: int = 0,
    ) -> Fleet:
        """同港合併兩支同業主停泊船隊（無損合併船隻／貨量／總成本與較舊貨齡，取 max 冷卻時刻防作弊）。"""
        if target_fleet_id == source_fleet_id:
            raise ValueError("Cannot merge a fleet into itself")
        target = self.get_fleet(target_fleet_id)
        source = self.get_fleet(source_fleet_id)
        if target.status is not FleetStatus.DOCKED:
            raise FleetNotDockedError(
                f"Target fleet {target_fleet_id!r} must be docked to merge"
            )
        if source.status is not FleetStatus.DOCKED:
            raise FleetNotDockedError(
                f"Source fleet {source_fleet_id!r} must be docked to merge"
            )
        if target.owner_account != source.owner_account:
            raise FleetOwnershipError(
                f"Cannot merge fleets of different owners: "
                f"{target.owner_account} vs {source.owner_account}"
            )
        if target.current_port_id != source.current_port_id:
            raise FleetNotDockedAtPortError(
                f"Cannot merge fleets at different ports: "
                f"{target.current_port_id!r} vs {source.current_port_id!r}"
            )
        if current_tick is not None:
            if target.is_repairing(current_tick):
                raise FleetRepairInProgressError(
                    f"Target fleet {target_fleet_id!r} is repairing until tick "
                    f"{target.repair_complete_tick} and cannot merge"
                )
            if source.is_repairing(current_tick):
                raise FleetRepairInProgressError(
                    f"Source fleet {source_fleet_id!r} is repairing until tick "
                    f"{source.repair_complete_tick} and cannot merge"
                )

        merged_arrived = max(target.arrived_tick, source.arrived_tick)
        merged_repair = max(target.repair_complete_tick, source.repair_complete_tick)
        merged_floor = max(
            target.earliest_departure_tick(port_min_stay_ticks),
            source.earliest_departure_tick(port_min_stay_ticks),
        )
        target.replace_ships(target.ships + source.ships)
        target.set_dock_timing_state(
            arrived_tick=merged_arrived,
            repair_complete_tick=merged_repair,
            min_depart_tick_floor=merged_floor,
        )
        target.clear_queued_departure()
        source.clear_queued_departure()
        for gid in source.cargo_hold.list_active_goods():
            qty = source.cargo_hold.quantity_of(gid)
            lot_age = source.cargo_hold.lot_age_of(gid)
            cost, ex_tax_raw = source.cargo_hold.withdraw_with_ex_tax(gid, qty)
            target.cargo_hold.deposit_with_total_cost(
                gid,
                qty,
                cost,
                source_lot_age=lot_age,
                ex_tax_cost_raw=ex_tax_raw,
            )

        if self._accounting_engine is not None:
            self._accounting_engine.retire_fleets_for_reorg(
                owner_account=target.owner_account,
                fleet_ids=(target_fleet_id, source_fleet_id),
            )
        del self._fleets[source_fleet_id]
        self._invalidate_fleet_list_caches()
        return target

    def add_ship_to_fleet(self, fleet_id: str, ship: Ship) -> Fleet:
        """為停泊中之現有船隊原地加掛一艘新船（檢查停港狀態與全海圖船號唯一性）。"""
        fleet = self.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} must be docked to add a ship"
            )
        for existing_fleet in self._fleets.values():
            for existing_ship in existing_fleet.ships:
                if existing_ship.ship_id == ship.ship_id:
                    raise ValueError(
                        f"Duplicate ship_id {ship.ship_id!r} already exists in fleet "
                        f"{existing_fleet.fleet_id!r}"
                    )
        fleet.replace_ships(fleet.ships + (ship,))
        return fleet

    def split_fleet(
        self,
        *,
        source_fleet_id: str,
        new_fleet_id: str,
        moved_ship_ids: tuple[str, ...],
        cargo_transfers: Mapping[str, Quantity] | None = None,
        per_good_spaces: Mapping[str, Fraction] | None = None,
        default_good_cargo_space: Fraction,
        current_tick: int | None = None,
    ) -> tuple[Fleet, Fleet]:
        """同港將一支停泊船隊拆分為兩支（原子預檢雙方容量與貨量，禁拆維修中船隊）。"""
        if not new_fleet_id:
            raise ValueError("new_fleet_id must be non-empty")
        if new_fleet_id in self._fleets:
            raise ValueError(f"Fleet already registered: {new_fleet_id!r}")
        source = self.get_fleet(source_fleet_id)
        if source.status is not FleetStatus.DOCKED or source.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {source_fleet_id!r} must be docked to split"
            )
        if current_tick is not None and source.is_repairing(current_tick):
            raise FleetRepairInProgressError(
                f"Fleet {source_fleet_id!r} is repairing until tick "
                f"{source.repair_complete_tick} and cannot split"
            )
        if not moved_ship_ids:
            raise ValueError("moved_ship_ids must be non-empty")
        moved_set = set(moved_ship_ids)
        if len(moved_set) != len(moved_ship_ids):
            raise ValueError("moved_ship_ids contains duplicate ship IDs")

        source_ship_map = {s.ship_id: s for s in source.ships}
        for sid in moved_ship_ids:
            if sid not in source_ship_map:
                raise KeyError(
                    f"Ship {sid!r} is not in source fleet {source_fleet_id!r}"
                )
        if len(moved_set) >= len(source.ships):
            raise ValueError(
                "split_fleet must leave at least one ship in source fleet"
            )

        moved_ships = tuple(s for s in source.ships if s.ship_id in moved_set)
        kept_ships = tuple(s for s in source.ships if s.ship_id not in moved_set)

        transfers_clean: list[tuple[str, Quantity]] = []
        if cargo_transfers is not None:
            for gid in sorted(cargo_transfers.keys()):
                qty = cargo_transfers[gid]
                if qty.scale != self._qty_scale:
                    raise ValueError(
                        f"Transfer qty scale {qty.scale} != {self._qty_scale}"
                    )
                if qty.raw < 0:
                    raise ValueError(f"Transfer qty must be >= 0, got raw={qty.raw}")
                if qty.raw == 0:
                    continue
                avail = source.cargo_hold.quantity_of(gid)
                if qty > avail:
                    raise InsufficientStockError(
                        f"Source fleet {source_fleet_id!r} has insufficient {gid!r}: "
                        f"available_raw={avail.raw}, requested_raw={qty.raw}"
                    )
                transfers_clean.append((gid, qty))

        transfer_map = dict(transfers_clean)
        kept_cap = sum((s.ship_type.cargo_capacity for s in kept_ships), Fraction(0))
        moved_cap = sum((s.ship_type.cargo_capacity for s in moved_ships), Fraction(0))

        kept_used = Fraction(0)
        moved_used = Fraction(0)
        for gid in source.cargo_hold.list_active_goods():
            space = resolve_good_cargo_space(
                gid,
                per_good_spaces=per_good_spaces,
                default_space=default_good_cargo_space,
            )
            orig_qty = source.cargo_hold.quantity_of(gid)
            move_qty = transfer_map.get(gid, Quantity.zero(self._qty_scale))
            keep_qty = orig_qty - move_qty
            kept_used += keep_qty.to_fraction() * space
            moved_used += move_qty.to_fraction() * space

        if kept_used > kept_cap:
            raise CargoCapacityExceededError(
                f"Remaining ships in {source_fleet_id!r} would exceed capacity: "
                f"used={kept_used}, cap={kept_cap}"
            )
        if moved_used > moved_cap:
            raise CargoCapacityExceededError(
                f"Split ships in {new_fleet_id!r} would exceed capacity: "
                f"used={moved_used}, cap={moved_cap}"
            )

        # 原子驗證通過：正式建立新船隊並移轉船隻、貨量、成本與貨齡（繼承原隊停泊與維修冷卻時刻）
        new_fleet = Fleet(
            fleet_id=new_fleet_id,
            owner_account=source.owner_account,
            ships=moved_ships,
            port_id=source.current_port_id,
            qty_scale=self._qty_scale,
            money_scale=self._money_scale,
            arrived_tick=source.arrived_tick,
            home_port_id=source.home_port_id,
            repair_complete_tick=source.repair_complete_tick,
            min_depart_tick_floor=source.min_depart_tick_floor,
        )
        source.replace_ships(kept_ships)
        source.clear_queued_departure()
        for gid, move_qty in transfers_clean:
            orig_age = source.cargo_hold.lot_age_of(gid)
            moved_cost, moved_ex_tax_raw = source.cargo_hold.withdraw_with_ex_tax(
                gid, move_qty
            )
            new_fleet.cargo_hold.deposit_with_total_cost(
                gid,
                move_qty,
                moved_cost,
                source_lot_age=orig_age,
                ex_tax_cost_raw=moved_ex_tax_raw,
            )

        if self._accounting_engine is not None:
            self._accounting_engine.retire_fleets_for_reorg(
                owner_account=source.owner_account,
                fleet_ids=(source_fleet_id,),
            )
        self._fleets[new_fleet_id] = new_fleet
        self._invalidate_fleet_list_caches()
        return source, new_fleet

    def depart_fleet(
        self,
        *,
        fleet_id: str,
        destination_port_id: str,
        sea_chart: SeaChart,
        current_tick: int,
        port_min_stay_ticks: int,
        min_voyage_ticks: int,
        hull_config: HullRepairConfig | None = None,
        route_override=None,
        undercrew_floor_ratio: Fraction = Fraction(1, 2),
        zero_stay_if_no_cargo: bool = False,
    ) -> VoyageState:
        """檢驗停泊與出塢約束、紅線禁航與最短航路後，下令船隊以鎖定有效航速起航。"""
        if port_min_stay_ticks < 0:
            raise ValueError(
                f"port_min_stay_ticks must be >= 0, got {port_min_stay_ticks}"
            )
        fleet = self.get_fleet(fleet_id)
        if fleet.in_combat:
            raise FleetInCombatError(
                f"Fleet {fleet_id!r} is currently in combat and cannot depart"
            )
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} is not docked and cannot depart"
            )
        if not fleet.has_min_crew_to_depart:
            raise FleetInsufficientCrewError(
                f"Fleet {fleet_id!r} crew {fleet.total_crew} < min_crew {fleet.total_min_crew}"
            )
        if fleet.is_repairing(current_tick):
            raise FleetRepairInProgressError(
                f"Fleet {fleet_id!r} is repairing at {fleet.current_port_id!r} until tick "
                f"{fleet.repair_complete_tick} (current_tick={current_tick})"
            )
        earliest = fleet.earliest_departure_tick(
            port_min_stay_ticks, zero_stay_if_no_cargo=zero_stay_if_no_cargo
        )
        if current_tick < earliest:
            stay_elapsed = current_tick - fleet.arrived_tick
            raise PortStayNotMetError(
                f"Fleet {fleet_id!r} cannot depart until tick {earliest} "
                f"(stayed {stay_elapsed} ticks, min_stay={port_min_stay_ticks})"
            )
        if (
            hull_config is not None
            and hull_config.enabled
            and fleet.min_hull_ratio <= hull_config.red_zone_mandatory_ratio
        ):
            raise FleetHullTooDamagedError(
                f"Fleet {fleet_id!r} min_hull_ratio {fleet.min_hull_ratio} is <= "
                f"red_zone_mandatory_ratio {hull_config.red_zone_mandatory_ratio}"
            )

        route = (
            route_override
            if route_override is not None
            else sea_chart.shortest_route(fleet.current_port_id, destination_port_id)
        )
        depart_speed = fleet.effective_speed_cells_per_tick(
            hull_config, undercrew_floor_ratio=undercrew_floor_ratio
        )
        voyage = VoyageState.start(
            route,
            departed_tick=current_tick,
            speed_cells_per_tick=depart_speed,
            min_voyage_ticks=min_voyage_ticks,
        )
        fleet.start_voyage(voyage)
        return voyage


@dataclass(frozen=True)
class GlobalGoodsConservationRecord:
    """單種貨物之全世界（全圖倉庫＋在港與在途船艙＋施工與造船消耗）守恆紀錄。"""

    good_id: str
    before_total: Quantity
    produced: Quantity
    resident_consumed: Quantity
    workshop_consumed: Quantity
    construction_consumed: Quantity
    shipbuilding_consumed: Quantity
    expected_after: Quantity
    actual_after: Quantity
    imbalance: Quantity
    official_procurement_consumed: Quantity = field(default_factory=lambda: Quantity.zero(1000))
    armory_equipped_consumed: Quantity = field(default_factory=lambda: Quantity.zero(1000))
    combat_lost_or_sunk_goods: Quantity = field(default_factory=lambda: Quantity.zero(1000))


@dataclass(frozen=True)
class GlobalGoodsConservationReport:
    """全海圖所有貨物之全世界守恆驗算報告。"""

    records: tuple[GlobalGoodsConservationRecord, ...]


def snapshot_global_goods(
    *,
    warehouses: Iterable[Warehouse],
    fleets: Iterable[Fleet],
    qty_scale: int,
) -> dict[str, Quantity]:
    """彙總全海圖所有城市倉庫、玩家邏輯倉庫與所有船隊（停港及在途）之貨物總量。"""
    if qty_scale < 1:
        raise ValueError(f"qty_scale must be >= 1, got {qty_scale}")
    totals: dict[str, int] = {}

    for wh in warehouses:
        if wh.qty_scale != qty_scale:
            raise ValueError(
                f"Warehouse {wh.warehouse_id} qty_scale {wh.qty_scale} != {qty_scale}"
            )
        for gid in wh.list_goods():
            raw = wh.quantity_of(gid).raw
            if raw > 0:
                totals[gid] = totals.get(gid, 0) + raw

    for fl in fleets:
        if fl.cargo_hold.qty_scale != qty_scale:
            raise ValueError(
                f"Fleet {fl.fleet_id!r} qty_scale {fl.cargo_hold.qty_scale} != {qty_scale}"
            )
        for gid in fl.cargo_hold.list_active_goods():
            raw = fl.cargo_hold.quantity_of(gid).raw
            if raw > 0:
                totals[gid] = totals.get(gid, 0) + raw

    return {
        gid: Quantity(raw=totals[gid], scale=qty_scale)
        for gid in sorted(totals.keys())
    }


def verify_global_goods_conservation(
    *,
    before_totals: Mapping[str, Quantity],
    after_totals: Mapping[str, Quantity],
    qty_scale: int,
    produced: Mapping[str, Quantity] | None = None,
    resident_consumed: Mapping[str, Quantity] | None = None,
    workshop_consumed: Mapping[str, Quantity] | None = None,
    construction_consumed: Mapping[str, Quantity] | None = None,
    shipbuilding_consumed: Mapping[str, Quantity] | None = None,
    official_procurement_consumed: Mapping[str, Quantity] | None = None,
    armory_equipped_consumed: Mapping[str, Quantity] | None = None,
    combat_lost_or_sunk_goods: Mapping[str, Quantity] | None = None,
) -> GlobalGoodsConservationReport:
    """自動檢查全世界貨物守恆：全圖總庫存變化 == 全圖產出 − 居民實耗 − 工坊實耗 − 施工消耗 − 造船消耗 − 官府採辦消耗 − 配發軍械核銷 − 戰損沉船貨物。"""
    zero = Quantity.zero(qty_scale)
    prod_map = produced if produced is not None else {}
    res_map = resident_consumed if resident_consumed is not None else {}
    ws_map = workshop_consumed if workshop_consumed is not None else {}
    const_map = construction_consumed if construction_consumed is not None else {}
    ship_map = shipbuilding_consumed if shipbuilding_consumed is not None else {}
    proc_map = official_procurement_consumed if official_procurement_consumed is not None else {}
    armory_map = armory_equipped_consumed if armory_equipped_consumed is not None else {}
    combat_map = combat_lost_or_sunk_goods if combat_lost_or_sunk_goods is not None else {}

    all_goods = sorted(
        set(before_totals.keys())
        | set(after_totals.keys())
        | set(prod_map.keys())
        | set(res_map.keys())
        | set(ws_map.keys())
        | set(const_map.keys())
        | set(ship_map.keys())
        | set(proc_map.keys())
        | set(armory_map.keys())
        | set(combat_map.keys())
    )

    records: list[GlobalGoodsConservationRecord] = []
    for gid in all_goods:
        before_q = before_totals.get(gid, zero)
        actual_q = after_totals.get(gid, zero)
        prod_q = prod_map.get(gid, zero)
        res_q = res_map.get(gid, zero)
        ws_q = ws_map.get(gid, zero)
        const_q = const_map.get(gid, zero)
        ship_q = ship_map.get(gid, zero)
        proc_q = proc_map.get(gid, zero)
        armory_q = armory_map.get(gid, zero)
        combat_q = combat_map.get(gid, zero)

        expected_raw = (
            before_q.raw
            + prod_q.raw
            - res_q.raw
            - ws_q.raw
            - const_q.raw
            - ship_q.raw
            - proc_q.raw
            - armory_q.raw
            - combat_q.raw
        )
        expected_q = Quantity(raw=expected_raw, scale=qty_scale)
        imbalance_q = Quantity(raw=actual_q.raw - expected_raw, scale=qty_scale)

        if imbalance_q.raw != 0:
            raise GlobalGoodsConservationError(
                f"Global goods conservation violated for {gid!r}: "
                f"expected_raw={expected_raw}, actual_raw={actual_q.raw}, "
                f"imbalance_raw={imbalance_q.raw}"
            )
        records.append(
            GlobalGoodsConservationRecord(
                good_id=gid,
                before_total=before_q,
                produced=prod_q,
                resident_consumed=res_q,
                workshop_consumed=ws_q,
                construction_consumed=const_q,
                shipbuilding_consumed=ship_q,
                official_procurement_consumed=proc_q,
                armory_equipped_consumed=armory_q,
                combat_lost_or_sunk_goods=combat_q,
                expected_after=expected_q,
                actual_after=actual_q,
                imbalance=imbalance_q,
            )
        )
    return GlobalGoodsConservationReport(records=tuple(records))
