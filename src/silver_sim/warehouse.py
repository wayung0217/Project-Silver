"""城市倉庫與玩家邏輯倉庫，以及倉庫加權平均成本帳。

規格依據：
- docs/design/economy_v7.md §2（城市倉庫；每名玩家每城僅一個邏輯倉庫，建築數僅影響容量且容量規則待決）
- docs/design/economy_v7.md §4.4（倉庫加權平均成本、稅入買方成本、減產分攤全額工資、停產工資作沉沒費用、冷啟動初始均價）
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from fractions import Fraction

from silver_sim.fixed_point import Money, Quantity


class WarehouseOwnerType(str, Enum):
    """倉庫持有者類型。"""

    CITY = "city"
    PLAYER = "player"


@dataclass(frozen=True, order=True)
class WarehouseId:
    """具確定性排序的邏輯倉庫識別碼。"""

    owner_type: WarehouseOwnerType
    city_id: str
    owner_id: str

    def __post_init__(self) -> None:
        if not self.city_id:
            raise ValueError("WarehouseId.city_id must be non-empty")
        if not self.owner_id:
            raise ValueError("WarehouseId.owner_id must be non-empty")


class InsufficientStockError(ValueError):
    """倉庫庫存不足以支應出庫需求。"""


@dataclass(frozen=True)
class InventorySlot:
    """單一貨物的庫存與加權平均單位成本快照。

    avg_unit_cost 以精確有理數表示「每 1 貨物主單位對應之貨幣主單位成本」。
    貨物帳不屬於金錢流，不計入 §4.5 金錢守恆式。
    """

    good_id: str
    quantity: Quantity
    avg_unit_cost: Fraction


def _to_non_negative_fraction(value: Fraction | Money, money_scale: int) -> Fraction:
    if isinstance(value, Money):
        if value.scale != money_scale:
            raise ValueError(
                f"Money scale {value.scale} != warehouse money_scale {money_scale}"
            )
        frac = value.to_fraction()
    elif isinstance(value, Fraction):
        frac = value
    else:
        raise TypeError(f"Cost must be Fraction or Money, got {type(value).__name__}")
    if frac < 0:
        raise ValueError(f"Cost must be >= 0, got {frac}")
    return frac


class Warehouse:
    """單一邏輯倉庫（城市倉庫或某玩家於某城的唯一邏輯倉庫）。"""

    def __init__(
        self,
        warehouse_id: WarehouseId,
        *,
        qty_scale: int,
        money_scale: int,
        building_count: int = 1,
    ) -> None:
        if qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {qty_scale}")
        if money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {money_scale}")
        if building_count < 1:
            raise ValueError(f"building_count must be >= 1, got {building_count}")
        self._warehouse_id = warehouse_id
        self._qty_scale = qty_scale
        self._money_scale = money_scale
        self._building_count = building_count
        self._slots: dict[str, InventorySlot] = {}

    @property
    def warehouse_id(self) -> WarehouseId:
        return self._warehouse_id

    @property
    def qty_scale(self) -> int:
        return self._qty_scale

    @property
    def money_scale(self) -> int:
        return self._money_scale

    @property
    def building_count(self) -> int:
        """倉庫建築數量（容量換算規則於 economy_v7.md D3 列為待決，目前僅記錄）。"""
        return self._building_count

    def add_building(self, count: int = 1) -> None:
        if count < 1:
            raise ValueError(f"count must be >= 1, got {count}")
        self._building_count += count

    def _validate_qty(self, quantity: Quantity) -> None:
        if not isinstance(quantity, Quantity):
            raise TypeError(f"Expected Quantity, got {type(quantity).__name__}")
        if quantity.scale != self._qty_scale:
            raise ValueError(
                f"Quantity scale {quantity.scale} != warehouse qty_scale {self._qty_scale}"
            )

    def quantity_of(self, good_id: str) -> Quantity:
        slot = self._slots.get(good_id)
        if slot is None:
            return Quantity.zero(self._qty_scale)
        return slot.quantity

    def avg_unit_cost_of(self, good_id: str) -> Fraction:
        slot = self._slots.get(good_id)
        if slot is None or slot.quantity.raw == 0:
            return Fraction(0)
        return slot.avg_unit_cost

    def slot_of(self, good_id: str) -> InventorySlot:
        return InventorySlot(
            good_id=good_id,
            quantity=self.quantity_of(good_id),
            avg_unit_cost=self.avg_unit_cost_of(good_id),
        )

    def list_goods(self) -> tuple[str, ...]:
        """依 good_id 字典序回傳所有曾有庫存紀錄的貨物 ID（確定性順序）。"""
        return tuple(sorted(self._slots.keys()))

    def initialize_cold_start(
        self,
        good_id: str,
        quantity: Quantity,
        base_price: Money,
    ) -> InventorySlot:
        """冷啟動初始化起始庫存，初始加權平均成本設為該貨基準價（§4.4）。"""
        self._validate_qty(quantity)
        if quantity.raw <= 0:
            raise ValueError(f"Cold start quantity must be > 0, got raw={quantity.raw}")
        if self.quantity_of(good_id).raw != 0:
            raise ValueError(
                f"Cannot cold-start good {good_id!r}: stock already non-empty"
            )
        return self.deposit(good_id, quantity, base_price)

    def deposit(
        self,
        good_id: str,
        quantity: Quantity,
        unit_cost: Fraction | Money,
    ) -> InventorySlot:
        """按入庫單價入庫並重算加權平均成本（§4.4）。"""
        self._validate_qty(quantity)
        if quantity.raw <= 0:
            raise ValueError(f"Deposit quantity must be > 0, got raw={quantity.raw}")
        unit_cost_frac = _to_non_negative_fraction(unit_cost, self._money_scale)
        total_cost_frac = quantity.to_fraction() * unit_cost_frac
        return self.deposit_with_total_cost(good_id, quantity, total_cost_frac)

    def deposit_with_total_cost(
        self,
        good_id: str,
        quantity: Quantity,
        total_cost: Fraction | Money,
    ) -> InventorySlot:
        """按入庫總成本入庫並重算加權平均成本（避免中間除法捨入誤差）。

        適用情境：
        - 工坊產出入庫：total_cost = 實際原料成本 + 本輪實付全額工資（§4.4）
        - 玩家自城市市場買入：total_cost = 成交額 + 2% 貿易稅（§4.4）
        - 城市市場向對手買入：total_cost = 成交額（城市本身不付稅，§4.4）
        """
        self._validate_qty(quantity)
        if quantity.raw <= 0:
            raise ValueError(f"Deposit quantity must be > 0, got raw={quantity.raw}")
        total_cost_frac = _to_non_negative_fraction(total_cost, self._money_scale)

        old_qty = self.quantity_of(good_id)
        old_avg = self.avg_unit_cost_of(good_id)
        new_qty = old_qty + quantity

        old_total_cost = old_qty.to_fraction() * old_avg
        new_avg = (old_total_cost + total_cost_frac) / new_qty.to_fraction()

        slot = InventorySlot(
            good_id=good_id,
            quantity=new_qty,
            avg_unit_cost=new_avg,
        )
        self._slots[good_id] = slot
        return slot

    def deposit_production(
        self,
        good_id: str,
        output_quantity: Quantity,
        *,
        material_cost: Fraction,
        wages_paid: Money,
    ) -> InventorySlot | None:
        """處理工坊生產入庫（涵蓋滿產、部分減產與完全停產規則，§4.4）。

        - 若 output_quantity > 0：將 (material_cost + wages_paid) 全額分攤至產出並重算均價。
        - 若 output_quantity == 0（完全停產）：無貨入庫，工資列為業主當輪沉沒費用，
          不改動倉庫庫存與既有均價，回傳 None。
        """
        self._validate_qty(output_quantity)
        if output_quantity.raw < 0:
            raise ValueError(
                f"Production output cannot be negative, got raw={output_quantity.raw}"
            )
        mat_frac = _to_non_negative_fraction(material_cost, self._money_scale)
        wage_frac = _to_non_negative_fraction(wages_paid, self._money_scale)

        if output_quantity.raw == 0:
            return None

        return self.deposit_with_total_cost(
            good_id,
            output_quantity,
            mat_frac + wage_frac,
        )

    def withdraw(self, good_id: str, quantity: Quantity) -> Fraction:
        """出庫並回傳按當時加權平均成本計算之原料／出庫成本（§4.4）。

        出庫不改變剩餘庫存的均價；若出庫後庫存歸零，均價重設為 0。
        """
        self._validate_qty(quantity)
        if quantity.raw < 0:
            raise ValueError(
                f"Withdraw quantity must be >= 0, got raw={quantity.raw}"
            )
        if quantity.raw == 0:
            return Fraction(0)

        current_qty = self.quantity_of(good_id)
        if quantity > current_qty:
            raise InsufficientStockError(
                f"Insufficient stock of {good_id!r} in {self._warehouse_id}: "
                f"available_raw={current_qty.raw}, requested_raw={quantity.raw}"
            )

        current_avg = self.avg_unit_cost_of(good_id)
        cost = quantity.to_fraction() * current_avg
        remaining_qty = current_qty - quantity

        if remaining_qty.raw == 0:
            self._slots[good_id] = InventorySlot(
                good_id=good_id,
                quantity=remaining_qty,
                avg_unit_cost=Fraction(0),
            )
        else:
            self._slots[good_id] = InventorySlot(
                good_id=good_id,
                quantity=remaining_qty,
                avg_unit_cost=current_avg,
            )
        return cost


class WarehouseRegistry:
    """管理單一城市內所有邏輯倉庫，強制每名玩家每城僅有一個邏輯倉庫（§2）。"""

    def __init__(self, *, qty_scale: int, money_scale: int) -> None:
        self._qty_scale = qty_scale
        self._money_scale = money_scale
        self._warehouses: dict[WarehouseId, Warehouse] = {}

    def create_warehouse(
        self, warehouse_id: WarehouseId, *, building_count: int = 1
    ) -> Warehouse:
        if warehouse_id in self._warehouses:
            raise ValueError(
                f"Logical warehouse already exists for {warehouse_id}; "
                "each player/city has at most one logical warehouse per city"
            )
        wh = Warehouse(
            warehouse_id,
            qty_scale=self._qty_scale,
            money_scale=self._money_scale,
            building_count=building_count,
        )
        self._warehouses[warehouse_id] = wh
        return wh

    def get_warehouse(self, warehouse_id: WarehouseId) -> Warehouse:
        if warehouse_id not in self._warehouses:
            raise KeyError(f"Warehouse not found: {warehouse_id}")
        return self._warehouses[warehouse_id]

    def list_warehouse_ids(self) -> tuple[WarehouseId, ...]:
        """依 WarehouseId 確定性順序回傳所有倉庫 ID。"""
        return tuple(sorted(self._warehouses.keys()))
