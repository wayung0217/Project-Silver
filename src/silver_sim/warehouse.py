"""城市倉庫與玩家邏輯倉庫，以及總成本制倉庫均價帳。

規格依據：
- docs/design/economy_v7.md §2（城市倉庫；每名玩家每城僅一個邏輯倉庫，建築數僅影響容量且容量規則待決）
- docs/design/economy_v7.md §4.4（總成本記帳：每種貨記定點小數庫存總成本，均價由總成本 ÷ 數量推算；
  出庫按固定可重現捨入規則扣減總成本；庫存歸零時總成本強制歸零）
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from fractions import Fraction

from silver_sim.fixed_point import Money, MoneyRounding, Quantity


class WarehouseOwnerType(str, Enum):
    """倉庫持有者類型。"""

    CITY = "city"
    PLAYER = "player"
    TRADER = "trader"


def is_private_merchant_owner_type(owner_type: WarehouseOwnerType) -> bool:
    """判斷倉庫持有者是否為私家特許行商（PLAYER 或 TRADER）。"""
    return owner_type in (WarehouseOwnerType.PLAYER, WarehouseOwnerType.TRADER)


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


@dataclass(frozen=True, slots=True)
class InventorySlot:
    """單一貨物的庫存與庫存總成本快照。

    - total_cost 以定點小數 Money 儲存該貨之累計庫存總成本。
    - avg_unit_cost 由 total_cost ÷ quantity 推算（精確有理數，庫存為 0 時為 0）。
    - 貨物帳不屬於金錢流，不計入 §4.5 金錢守恆式。
    """

    good_id: str
    quantity: Quantity
    total_cost: Money

    @property
    def avg_unit_cost(self) -> Fraction:
        if self.quantity.raw == 0:
            return Fraction(0)
        return self.total_cost.to_fraction() / self.quantity.to_fraction()


def _to_non_negative_money(value: Fraction | Money, money_scale: int) -> Money:
    if isinstance(value, Money):
        if value.scale != money_scale:
            raise ValueError(
                f"Money scale {value.scale} != warehouse money_scale {money_scale}"
            )
        if value.raw < 0:
            raise ValueError(f"Cost must be >= 0, got raw={value.raw}")
        return value
    if isinstance(value, Fraction):
        if value < 0:
            raise ValueError(f"Cost must be >= 0, got {value}")
        # 固定可重現捨入規則：向下取整至最小貨幣單位
        return Money.from_fraction(
            value, money_scale, rounding=MoneyRounding.CITY_PAYS
        )
    raise TypeError(f"Cost must be Fraction or Money, got {type(value).__name__}")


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
        self._zero_qty = Quantity.zero(qty_scale)
        self._zero_money = Money.zero(money_scale)
        self._slots: dict[str, InventorySlot] = {}
        self._accounting_costs_raw: dict[str, int] = {}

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
            return self._zero_qty
        return slot.quantity

    def total_cost_of(self, good_id: str) -> Money:
        slot = self._slots.get(good_id)
        if slot is None or slot.quantity.raw == 0:
            return self._zero_money
        return slot.total_cost

    def accounting_cost_raw_of(self, good_id: str) -> int:
        """查詢單一貨物目前平行維護之不含稅／不含工坊工資會計存貨帳面成本（raw 整數）。"""
        slot = self._slots.get(good_id)
        if slot is None or slot.quantity.raw == 0:
            return 0
        return self._accounting_costs_raw.get(good_id, 0)

    def total_accounting_inventory_value_raw(self) -> int:
        """回傳全倉庫所有在庫貨物之會計帳面成本總和（raw 整數，O(|goods|)）。"""
        return sum(
            self._accounting_costs_raw.get(gid, 0)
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
        """依 good_id 字典序回傳所有曾有庫存紀錄的貨物 ID（確定性順序）。"""
        return tuple(sorted(self._slots.keys()))

    def initialize_cold_start(
        self,
        good_id: str,
        quantity: Quantity,
        base_price: Money,
    ) -> InventorySlot:
        """冷啟動初始化起始庫存，初始總成本按 基準價 × 起始庫存量 計算（§4.4）。"""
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
        """按入庫單價計算總成本並入庫（§4.4）。"""
        self._validate_qty(quantity)
        if quantity.raw <= 0:
            raise ValueError(f"Deposit quantity must be > 0, got raw={quantity.raw}")
        if isinstance(unit_cost, Money):
            if unit_cost.scale != self._money_scale:
                raise ValueError(
                    f"Money scale {unit_cost.scale} != warehouse money_scale {self._money_scale}"
                )
            unit_frac = unit_cost.to_fraction()
        elif isinstance(unit_cost, Fraction):
            unit_frac = unit_cost
        else:
            raise TypeError(
                f"unit_cost must be Fraction or Money, got {type(unit_cost).__name__}"
            )
        if unit_frac < 0:
            raise ValueError(f"unit_cost must be >= 0, got {unit_frac}")

        total_cost = _to_non_negative_money(
            quantity.to_fraction() * unit_frac, self._money_scale
        )
        return self.deposit_with_total_cost(good_id, quantity, total_cost)

    def deposit_with_total_cost(
        self,
        good_id: str,
        quantity: Quantity,
        total_cost: Fraction | Money,
        *,
        accounting_cost_raw: int | None = None,
    ) -> InventorySlot:
        """直接累加庫存總成本入庫（§4.4），並平行累計不含稅／不含工資之會計帳面成本。

        適用情境：
        - 工坊產出入庫：total_cost = 實際原料成本 + 本輪實付全額工資（§4.4）；會計帳僅累加原料成本
        - 玩家自城市市場買入：total_cost = 成交額 + 2% 貿易稅（§4.4）；會計帳僅累加成交額（不含稅）
        - 城市市場向對手買入：total_cost = 成交額（城市本身不付稅，§4.4）；會計帳同為成交額
        """
        self._validate_qty(quantity)
        if quantity.raw <= 0:
            raise ValueError(f"Deposit quantity must be > 0, got raw={quantity.raw}")
        added_cost = _to_non_negative_money(total_cost, self._money_scale)
        if accounting_cost_raw is not None:
            if isinstance(accounting_cost_raw, bool) or not isinstance(
                accounting_cost_raw, int
            ):
                raise TypeError("accounting_cost_raw must be int | None")
            if accounting_cost_raw < 0:
                raise ValueError(
                    f"accounting_cost_raw must be >= 0, got {accounting_cost_raw}"
                )
            added_acct_raw = accounting_cost_raw
        else:
            added_acct_raw = added_cost.raw

        old_qty = self.quantity_of(good_id)
        old_total_cost = self.total_cost_of(good_id)
        old_acct_raw = self.accounting_cost_raw_of(good_id)
        new_qty = Quantity._from_trusted_raw(  # noqa: SLF001
            old_qty.raw + quantity.raw, self._qty_scale
        )
        new_total_cost = Money._from_trusted_raw(  # noqa: SLF001
            old_total_cost.raw + added_cost.raw, self._money_scale
        )

        slot = InventorySlot(
            good_id=good_id,
            quantity=new_qty,
            total_cost=new_total_cost,
        )
        self._slots[good_id] = slot
        self._accounting_costs_raw[good_id] = old_acct_raw + added_acct_raw
        return slot

    def deposit_production(
        self,
        good_id: str,
        output_quantity: Quantity,
        *,
        material_cost: Fraction | Money,
        wages_paid: Money,
        accounting_material_cost_raw: int | None = None,
        land_rent_paid: Money | None = None,
        capitalize_conversion_costs: bool = False,
    ) -> InventorySlot | None:
        """處理工坊生產入庫（涵蓋滿產、部分減產與完全停產規則，§4.4）。

        - 若 output_quantity > 0：
          * 業務總成本累加 (material_cost + wages_paid + land_rent_paid)。
          * 當 capitalize_conversion_costs=True（自有倉庫吸收成本制）時，平行會計帳一併資本化
            實付工資與營運地租（acct_mat_raw + wages_paid + land_rent_paid）；
            預設 False 時維持相容舊制僅累計原料成本（由呼叫端另列 OpEx）。
        - 若 output_quantity == 0（完全停產）：無貨入庫，工資與地租列為業主當輪沉沒費用，
          不改動倉庫庫存與既有總成本，回傳 None。
        """
        self._validate_qty(output_quantity)
        if output_quantity.raw < 0:
            raise ValueError(
                f"Production output cannot be negative, got raw={output_quantity.raw}"
            )
        mat_money = _to_non_negative_money(material_cost, self._money_scale)
        wage_money = _to_non_negative_money(wages_paid, self._money_scale)
        lr_money = (
            self._zero_money
            if land_rent_paid is None
            else _to_non_negative_money(land_rent_paid, self._money_scale)
        )
        if accounting_material_cost_raw is not None:
            if isinstance(accounting_material_cost_raw, bool) or not isinstance(
                accounting_material_cost_raw, int
            ):
                raise TypeError("accounting_material_cost_raw must be int | None")
            if accounting_material_cost_raw < 0:
                raise ValueError(
                    "accounting_material_cost_raw must be >= 0, "
                    f"got {accounting_material_cost_raw}"
                )
            acct_mat_raw = accounting_material_cost_raw
        else:
            acct_mat_raw = mat_money.raw

        if output_quantity.raw == 0:
            return None

        conversion_raw = wage_money.raw + lr_money.raw
        acct_dep_raw = (
            acct_mat_raw + conversion_raw if capitalize_conversion_costs else acct_mat_raw
        )
        return self.deposit_with_total_cost(
            good_id,
            output_quantity,
            Money._from_trusted_raw(  # noqa: SLF001
                mat_money.raw + conversion_raw, self._money_scale
            ),
            accounting_cost_raw=acct_dep_raw,
        )

    def export_slot_raw_state(self, good_id: str) -> tuple[int, int, int]:
        """匯出指定貨物當下原始狀態 `(qty_raw, total_cost_raw, accounting_cost_raw)` 供批次純整數逐筆扣帳。"""
        slot = self._slots.get(good_id)
        if slot is None or slot.quantity.raw == 0:
            return (0, 0, 0)
        return (
            slot.quantity.raw,
            slot.total_cost.raw,
            self._accounting_costs_raw.get(good_id, 0),
        )

    def commit_slot_raw_state(
        self,
        good_id: str,
        *,
        qty_raw: int,
        total_cost_raw: int,
        accounting_cost_raw: int,
    ) -> InventorySlot:
        """一次寫回純整數逐筆扣帳後的最終槽位狀態（庫存歸零時同步強制成本歸零）。"""
        if (
            isinstance(qty_raw, bool)
            or not isinstance(qty_raw, int)
            or isinstance(total_cost_raw, bool)
            or not isinstance(total_cost_raw, int)
            or isinstance(accounting_cost_raw, bool)
            or not isinstance(accounting_cost_raw, int)
        ):
            raise TypeError("Raw slot state fields must be int")
        if qty_raw < 0 or total_cost_raw < 0 or accounting_cost_raw < 0:
            raise ValueError("Raw slot state fields must be >= 0")
        if qty_raw == 0 and (total_cost_raw != 0 or accounting_cost_raw != 0):
            raise ValueError(
                "Empty slot state must have zero total_cost_raw and accounting_cost_raw"
            )
        qty_obj = (
            self._zero_qty
            if qty_raw == 0
            else Quantity._from_trusted_raw(qty_raw, self._qty_scale)  # noqa: SLF001
        )
        cost_obj = (
            self._zero_money
            if total_cost_raw == 0
            else Money._from_trusted_raw(total_cost_raw, self._money_scale)  # noqa: SLF001
        )
        slot = InventorySlot(
            good_id=good_id,
            quantity=qty_obj,
            total_cost=cost_obj,
        )
        self._slots[good_id] = slot
        self._accounting_costs_raw[good_id] = accounting_cost_raw
        return slot

    def withdraw_with_accounting(
        self, good_id: str, quantity: Quantity
    ) -> tuple[Money, int]:
        """出庫並同時回傳 (傳統總成本 Money, 不含稅／不含工資之會計帳面成本 raw)。"""
        self._validate_qty(quantity)
        if quantity.raw < 0:
            raise ValueError(
                f"Withdraw quantity must be >= 0, got raw={quantity.raw}"
            )
        if quantity.raw == 0:
            return (self._zero_money, 0)

        current_qty = self.quantity_of(good_id)
        if quantity.raw > current_qty.raw:
            raise InsufficientStockError(
                f"Insufficient stock of {good_id!r} in {self._warehouse_id}: "
                f"available_raw={current_qty.raw}, requested_raw={quantity.raw}"
            )

        current_total_cost = self.total_cost_of(good_id)
        current_acct_raw = self.accounting_cost_raw_of(good_id)
        rem_raw = current_qty.raw - quantity.raw

        if rem_raw == 0:
            withdrawn_cost = current_total_cost
            remaining_qty = self._zero_qty
            remaining_total_cost = self._zero_money
            withdrawn_acct_raw = current_acct_raw
            remaining_acct_raw = 0
        else:
            remaining_qty = Quantity._from_trusted_raw(rem_raw, self._qty_scale)  # noqa: SLF001
            withdrawn_raw = (current_total_cost.raw * quantity.raw) // current_qty.raw
            withdrawn_cost = Money._from_trusted_raw(  # noqa: SLF001
                withdrawn_raw, self._money_scale
            )
            remaining_total_cost = Money._from_trusted_raw(  # noqa: SLF001
                current_total_cost.raw - withdrawn_raw, self._money_scale
            )
            withdrawn_acct_raw = (current_acct_raw * quantity.raw) // current_qty.raw
            remaining_acct_raw = current_acct_raw - withdrawn_acct_raw

        self._slots[good_id] = InventorySlot(
            good_id=good_id,
            quantity=remaining_qty,
            total_cost=remaining_total_cost,
        )
        self._accounting_costs_raw[good_id] = remaining_acct_raw
        return (withdrawn_cost, withdrawn_acct_raw)

    def withdraw(self, good_id: str, quantity: Quantity) -> Money:
        """出庫並按固定可重現捨入規則扣減庫存總成本（§4.4）。

        規則：
        - 若出庫後庫存歸零：出庫成本 = 剩餘全部總成本，剩餘總成本強制歸零。
        - 若部分出庫：出庫成本 = floor(總成本最小單位 × 出庫量最小單位 ÷ 原庫存最小單位)，
          剩餘總成本 = 原總成本 − 出庫成本。
        """
        return self.withdraw_with_accounting(good_id, quantity)[0]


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
