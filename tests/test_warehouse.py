"""測試城市倉庫、玩家邏輯倉庫與加權平均成本帳。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.fixed_point import Money, Quantity
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000


def _make_city_warehouse() -> Warehouse:
    return Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )


def _make_player_warehouse() -> Warehouse:
    return Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )


def test_cold_start_and_weighted_average_cost() -> None:
    wh = _make_city_warehouse()
    # 冷啟動：10 單位米，基準價 5.00（raw=500）
    slot1 = wh.initialize_cold_start(
        "rice",
        Quantity.from_whole(10, TEST_QTY_SCALE),
        Money.from_whole(5, TEST_MONEY_SCALE),
    )
    assert slot1.quantity == Quantity.from_whole(10, TEST_QTY_SCALE)
    assert slot1.avg_unit_cost == Fraction(5, 1)

    # 城市市場買入 10 單位，成交總額 70.00（城市不付稅） -> 新均價 = (50 + 70) / 20 = 6
    slot2 = wh.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(10, TEST_QTY_SCALE),
        Money.from_whole(70, TEST_MONEY_SCALE),
    )
    assert slot2.quantity == Quantity.from_whole(20, TEST_QTY_SCALE)
    assert slot2.avg_unit_cost == Fraction(6, 1)

    # 出庫 5 單位：成本 = 30.00，剩餘 15 單位總成本 90.00，均價維持 6 不變
    cost = wh.withdraw("rice", Quantity.from_whole(5, TEST_QTY_SCALE))
    assert cost == Money.from_whole(30, TEST_MONEY_SCALE)
    assert wh.quantity_of("rice") == Quantity.from_whole(15, TEST_QTY_SCALE)
    assert wh.total_cost_of("rice") == Money.from_whole(90, TEST_MONEY_SCALE)
    assert wh.avg_unit_cost_of("rice") == Fraction(6, 1)


def test_total_cost_floor_deduction_and_forced_zero_on_depletion() -> None:
    wh = _make_city_warehouse()
    # 3 單位貨，總成本 100 最小貨幣單位（1.00 貨幣），無法被 3 整除
    wh.deposit_with_total_cost(
        "salt",
        Quantity.from_whole(3, TEST_QTY_SCALE),
        Money(raw=100, scale=TEST_MONEY_SCALE),
    )
    # 第一次出庫 1 單位：floor(100 * 1000 / 3000) = 33，剩餘總成本 67
    c1 = wh.withdraw("salt", Quantity.from_whole(1, TEST_QTY_SCALE))
    assert c1 == Money(raw=33, scale=TEST_MONEY_SCALE)
    assert wh.total_cost_of("salt") == Money(raw=67, scale=TEST_MONEY_SCALE)

    # 第二次出庫 1 單位：floor(67 * 1000 / 2000) = 33，剩餘總成本 34
    c2 = wh.withdraw("salt", Quantity.from_whole(1, TEST_QTY_SCALE))
    assert c2 == Money(raw=33, scale=TEST_MONEY_SCALE)
    assert wh.total_cost_of("salt") == Money(raw=34, scale=TEST_MONEY_SCALE)

    # 第三次出庫最後 1 單位：庫存歸零，總成本強制歸零，剩餘 34 全數計入
    c3 = wh.withdraw("salt", Quantity.from_whole(1, TEST_QTY_SCALE))
    assert c3 == Money(raw=34, scale=TEST_MONEY_SCALE)
    assert wh.quantity_of("salt") == Quantity.zero(TEST_QTY_SCALE)
    assert wh.total_cost_of("salt") == Money.zero(TEST_MONEY_SCALE)
    assert wh.avg_unit_cost_of("salt") == Fraction(0)
    # 總出庫成本嚴格等於原入庫總成本，無殘留誤差
    assert c1 + c2 + c3 == Money(raw=100, scale=TEST_MONEY_SCALE)


def test_full_depletion_resets_avg_cost_and_insufficient_stock_raises() -> None:
    wh = _make_city_warehouse()
    wh.deposit(
        "iron",
        Quantity.from_whole(4, TEST_QTY_SCALE),
        Money.from_whole(8, TEST_MONEY_SCALE),
    )
    with pytest.raises(InsufficientStockError):
        wh.withdraw("iron", Quantity.from_whole(5, TEST_QTY_SCALE))

    cost = wh.withdraw("iron", Quantity.from_whole(4, TEST_QTY_SCALE))
    assert cost == Money.from_whole(32, TEST_MONEY_SCALE)
    assert wh.quantity_of("iron") == Quantity.zero(TEST_QTY_SCALE)
    assert wh.total_cost_of("iron") == Money.zero(TEST_MONEY_SCALE)
    assert wh.avg_unit_cost_of("iron") == Fraction(0)

    # 清空後再入庫，完全採用新單價
    wh.deposit(
        "iron",
        Quantity.from_whole(2, TEST_QTY_SCALE),
        Money.from_whole(12, TEST_MONEY_SCALE),
    )
    assert wh.avg_unit_cost_of("iron") == Fraction(12, 1)


def test_player_buy_includes_tax_in_cost() -> None:
    player_wh = _make_player_warehouse()
    # 玩家向城市買入 10 單位，成交額 100.00 + 2% 稅 2.00 = 102.00 -> 均價 10.2 = 51/5
    slot = player_wh.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(10, TEST_QTY_SCALE),
        Money(raw=10200, scale=TEST_MONEY_SCALE),
    )
    assert slot.avg_unit_cost == Fraction(51, 5)


def test_partial_production_absorbs_full_wages_and_halted_is_sunk_cost() -> None:
    player_wh = _make_player_warehouse()
    # 部分減產：產出 2 單位麵粉，實際原料成本 30，本輪實付全額工資 20 -> 單位成本 (30+20)/2 = 25
    slot = player_wh.deposit_production(
        "flour",
        Quantity.from_whole(2, TEST_QTY_SCALE),
        material_cost=Fraction(30, 1),
        wages_paid=Money.from_whole(20, TEST_MONEY_SCALE),
    )
    assert slot is not None
    assert slot.quantity == Quantity.from_whole(2, TEST_QTY_SCALE)
    assert slot.avg_unit_cost == Fraction(25, 1)

    # 完全停產：產出 0，照付工資 20 -> 無貨入庫，工資作沉沒費用，既有均價 25 不變
    halted = player_wh.deposit_production(
        "flour",
        Quantity.zero(TEST_QTY_SCALE),
        material_cost=Fraction(0, 1),
        wages_paid=Money.from_whole(20, TEST_MONEY_SCALE),
    )
    assert halted is None
    assert player_wh.quantity_of("flour") == Quantity.from_whole(2, TEST_QTY_SCALE)
    assert player_wh.avg_unit_cost_of("flour") == Fraction(25, 1)


def test_single_logical_warehouse_per_player_per_city_and_deterministic_order() -> None:
    registry = WarehouseRegistry(
        qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
    )
    p2_id = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_2")
    p1_id = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1")
    city_id = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")

    registry.create_warehouse(p2_id)
    p1_wh = registry.create_warehouse(p1_id, building_count=1)
    registry.create_warehouse(city_id)

    # 同一玩家在同一城市不得建立第二個邏輯倉庫
    with pytest.raises(ValueError):
        registry.create_warehouse(p1_id)

    # 倉庫建築數量只作為記錄（容量規則待決），不另建庫存池
    p1_wh.add_building(2)
    assert p1_wh.building_count == 3

    # 列表順序須確定性排序
    assert registry.list_warehouse_ids() == (city_id, p1_id, p2_id)
