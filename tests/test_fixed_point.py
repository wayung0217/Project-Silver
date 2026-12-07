"""測試 Money 與 Quantity 定點小數型別隔離、精度檢查與向城市有利捨入。"""

from __future__ import annotations

from fractions import Fraction
from typing import Any

import pytest

from silver_sim.fixed_point import Money, MoneyRounding, Quantity

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000


def test_money_and_quantity_cannot_be_mixed() -> None:
    m: Any = Money(raw=500, scale=TEST_MONEY_SCALE)
    q: Any = Quantity(raw=500, scale=TEST_QTY_SCALE)

    with pytest.raises(TypeError):
        _ = m + q
    with pytest.raises(TypeError):
        _ = m - q
    with pytest.raises(TypeError):
        _ = q + m
    with pytest.raises(TypeError):
        _ = q - m
    with pytest.raises(TypeError):
        _ = m == q
    with pytest.raises(TypeError):
        _ = m != q
    with pytest.raises(TypeError):
        _ = q == m
    with pytest.raises(TypeError):
        _ = m < q
    with pytest.raises(TypeError):
        _ = m <= q
    with pytest.raises(TypeError):
        _ = m > q
    with pytest.raises(TypeError):
        _ = m >= q
    with pytest.raises(TypeError):
        _ = q < m


def test_money_and_quantity_reject_plain_numbers() -> None:
    m: Any = Money(raw=100, scale=TEST_MONEY_SCALE)
    q: Any = Quantity(raw=100, scale=TEST_QTY_SCALE)

    for raw_num in (1, 1.0, Fraction(1, 1)):
        with pytest.raises(TypeError):
            _ = m + raw_num
        with pytest.raises(TypeError):
            _ = m == raw_num
        with pytest.raises(TypeError):
            _ = q + raw_num
        with pytest.raises(TypeError):
            _ = q == raw_num


def test_scale_mismatch_raises_value_error() -> None:
    m1 = Money(raw=100, scale=100)
    m2 = Money(raw=100, scale=1000)
    with pytest.raises(ValueError):
        _ = m1 + m2
    with pytest.raises(ValueError):
        _ = m1 == m2

    q1 = Quantity(raw=100, scale=100)
    q2 = Quantity(raw=100, scale=1000)
    with pytest.raises(ValueError):
        _ = q1 + q2
    with pytest.raises(ValueError):
        _ = q1 < q2


def test_money_city_favorable_rounding() -> None:
    # 1.001 貨幣單位，scale=100 -> 100.1 最小單位
    exact = Fraction(1001, 1000)
    # 城市收款：向上捨入 -> 101
    city_recv = Money.from_fraction(
        exact, TEST_MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
    )
    assert city_recv == Money(raw=101, scale=TEST_MONEY_SCALE)

    # 城市付款：向下捨入 -> 100
    city_pay = Money.from_fraction(
        exact, TEST_MONEY_SCALE, rounding=MoneyRounding.CITY_PAYS
    )
    assert city_pay == Money(raw=100, scale=TEST_MONEY_SCALE)


def test_split_order_tax_rounding_cannot_profit() -> None:
    # 測試專用稅率 2%（不依賴 config 佔位值）
    tax_rate = Fraction(2, 100)
    single = Money(raw=333, scale=TEST_MONEY_SCALE)
    single_tax = single.apply_rate(tax_rate, rounding=MoneyRounding.CITY_RECEIVES)

    parts = [
        Money(raw=111, scale=TEST_MONEY_SCALE),
        Money(raw=111, scale=TEST_MONEY_SCALE),
        Money(raw=111, scale=TEST_MONEY_SCALE),
    ]
    split_tax = Money.zero(TEST_MONEY_SCALE)
    for part in parts:
        split_tax = split_tax + part.apply_rate(
            tax_rate, rounding=MoneyRounding.CITY_RECEIVES
        )

    assert single_tax == Money(raw=7, scale=TEST_MONEY_SCALE)
    assert split_tax == Money(raw=9, scale=TEST_MONEY_SCALE)
    assert split_tax >= single_tax


def test_quantity_floor_rounding() -> None:
    # 7/3 = 2.333333...，scale=1000 -> 2333 最小單位
    q = Quantity.from_fraction_floor(Fraction(7, 3), TEST_QTY_SCALE)
    assert q == Quantity(raw=2333, scale=TEST_QTY_SCALE)
    assert q.to_fraction() == Fraction(2333, 1000)


def test_money_and_quantity_arithmetic_and_hashing() -> None:
    a = Money.from_whole(10, TEST_MONEY_SCALE)
    b = Money.from_whole(3, TEST_MONEY_SCALE)
    assert a + b == Money(raw=1300, scale=TEST_MONEY_SCALE)
    assert a - b == Money(raw=700, scale=TEST_MONEY_SCALE)
    assert -b == Money(raw=-300, scale=TEST_MONEY_SCALE)
    assert abs(-b) == b
    assert len({a, Money(raw=1000, scale=TEST_MONEY_SCALE)}) == 1

    qa = Quantity.from_whole(4, TEST_QTY_SCALE)
    qb = Quantity.from_whole(1, TEST_QTY_SCALE)
    assert qa + qb == Quantity(raw=5000, scale=TEST_QTY_SCALE)
    assert qa - qb == Quantity(raw=3000, scale=TEST_QTY_SCALE)
    assert len({qa, Quantity(raw=4000, scale=TEST_QTY_SCALE)}) == 1
