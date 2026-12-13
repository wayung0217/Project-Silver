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


class _IntTag(int):
    pass


def test_money_and_quantity_slots_and_exact_rounding_parity() -> None:
    """驗證 slots=True 記憶體瘦身、zero 快取保護與正零負有理數捨入與原公式 100% 逐位元一致。"""
    m = Money(raw=123, scale=TEST_MONEY_SCALE)
    q = Quantity(raw=456, scale=TEST_QTY_SCALE)
    assert not hasattr(m, "__dict__")
    assert not hasattr(q, "__dict__")

    assert Money.zero(TEST_MONEY_SCALE) is Money.zero(TEST_MONEY_SCALE)
    assert Quantity.zero(TEST_QTY_SCALE) is Quantity.zero(TEST_QTY_SCALE)
    with pytest.raises(ValueError):
        Money.zero(0)
    with pytest.raises(TypeError):
        Money.zero(True)
    with pytest.raises(ValueError):
        Quantity.zero(0)
    with pytest.raises(TypeError):
        Quantity.zero(True)

    # int 子類別允許但不得污染標準 int zero 快取，bool 一律拒絕
    m_sub = Money(raw=_IntTag(5), scale=_IntTag(TEST_MONEY_SCALE))
    assert m_sub.raw == 5
    with pytest.raises(TypeError):
        Money(raw=True, scale=TEST_MONEY_SCALE)
    with pytest.raises(TypeError):
        Quantity(raw=False, scale=TEST_QTY_SCALE)

    sample_fractions = (
        Fraction(-1001, 1000),
        Fraction(-7, 3),
        Fraction(-1, 200),
        Fraction(0, 1),
        Fraction(1, 200),
        Fraction(7, 3),
        Fraction(1001, 1000),
        Fraction(333, 100),
    )
    for frac in sample_fractions:
        scaled = frac * TEST_MONEY_SCALE
        expected_floor = scaled.numerator // scaled.denominator
        expected_ceil = -((-scaled.numerator) // scaled.denominator)
        assert (
            Money.from_fraction(
                frac, TEST_MONEY_SCALE, rounding=MoneyRounding.CITY_PAYS
            ).raw
            == expected_floor
        )
        assert (
            Money.from_fraction(
                frac, TEST_MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
            ).raw
            == expected_ceil
        )

        q_scaled = frac * TEST_QTY_SCALE
        assert (
            Quantity.from_fraction_floor(frac, TEST_QTY_SCALE).raw
            == q_scaled.numerator // q_scaled.denominator
        )
        assert (
            Quantity.from_fraction_ceil(frac, TEST_QTY_SCALE).raw
            == -((-q_scaled.numerator) // q_scaled.denominator)
        )

    for raw_val in (-333, -1, 0, 1, 333):
        base_m = Money(raw=raw_val, scale=TEST_MONEY_SCALE)
        rate = Fraction(3, 100)
        exact = base_m.to_fraction() * rate * TEST_MONEY_SCALE
        assert (
            base_m.apply_rate(rate, rounding=MoneyRounding.CITY_PAYS).raw
            == exact.numerator // exact.denominator
        )
        assert (
            base_m.apply_rate(rate, rounding=MoneyRounding.CITY_RECEIVES).raw
            == -((-exact.numerator) // exact.denominator)
        )
