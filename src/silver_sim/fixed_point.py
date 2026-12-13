"""金錢與貨物數量的獨立定點小數型別與捨入規則。

規格依據：
- docs/design/economy_v7.md §3（貨物定點小數，內部以整數儲存最小單位）
- docs/design/economy_v7.md §4.3（金錢定點小數，所有捨入一律向城市有利）

設計重點：
- Money 與 Quantity 為兩個完全獨立的不可變型別，禁止彼此加減或比較，混用必報 TypeError。
- 亦禁止直接與 int / float / Fraction 加減或比較，防止隱性混用。
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from fractions import Fraction


class MoneyRounding(str, Enum):
    """金錢捨入模式（見 economy_v7.md §4.3：所有捨入一律向城市有利）。"""

    CITY_RECEIVES = "ceil"  # 城市收款：向上捨入
    CITY_PAYS = "floor"  # 城市付款：向下捨入


def _floor_div_fraction(value: Fraction) -> int:
    """精確數學向下取整（支援負數）。"""
    return value.numerator // value.denominator


def _ceil_div_fraction(value: Fraction) -> int:
    """精確數學向上取整（支援負數）。"""
    return -((-value.numerator) // value.denominator)


@dataclass(frozen=True, eq=False, slots=True)
class Money:
    """金錢定點小數（以最小貨幣單位整數儲存）。

    Attributes:
        raw: 最小貨幣單位整數（可正、可零、可負）。
        scale: 1 貨幣主單位對應的最小單位數（須 >= 1）。
    """

    raw: int
    scale: int

    def __post_init__(self) -> None:
        if type(self.raw) is not int and (
            isinstance(self.raw, bool) or not isinstance(self.raw, int)
        ):
            raise TypeError(f"Money.raw must be int, got {type(self.raw).__name__}")
        if type(self.scale) is not int and (
            isinstance(self.scale, bool) or not isinstance(self.scale, int)
        ):
            raise TypeError(f"Money.scale must be int, got {type(self.scale).__name__}")
        if self.scale < 1:
            raise ValueError(f"Money.scale must be >= 1, got {self.scale}")

    @classmethod
    def _from_trusted_raw(cls, raw: int, scale: int) -> Money:
        """內部快速建構路徑（供已確認 raw: int 與 scale >= 1 之算術運算使用）。"""
        inst = object.__new__(cls)
        object.__setattr__(inst, "raw", raw)
        object.__setattr__(inst, "scale", scale)
        return inst

    @classmethod
    def zero(cls, scale: int) -> Money:
        if cls is Money and type(scale) is int and scale >= 1:
            cached = _MONEY_ZERO_CACHE.get(scale)
            if cached is not None:
                return cached
            inst = cls._from_trusted_raw(0, scale)
            _MONEY_ZERO_CACHE[scale] = inst
            return inst
        return cls(raw=0, scale=scale)

    @classmethod
    def from_whole(cls, whole: int, scale: int) -> Money:
        if type(whole) is not int and (
            isinstance(whole, bool) or not isinstance(whole, int)
        ):
            raise TypeError(f"whole must be int, got {type(whole).__name__}")
        return cls(raw=whole * scale, scale=scale)

    @classmethod
    def from_fraction(
        cls,
        value: Fraction,
        scale: int,
        *,
        rounding: MoneyRounding,
    ) -> Money:
        """由精確有理數（主單位）依指定向城市有利捨入規則轉為 Money。"""
        if type(value) is not Fraction and not isinstance(value, Fraction):
            raise TypeError(f"value must be Fraction, got {type(value).__name__}")
        if type(scale) is not int and (
            isinstance(scale, bool) or not isinstance(scale, int)
        ):
            raise TypeError(f"Money.scale must be int, got {type(scale).__name__}")
        if scale < 1:
            raise ValueError(f"scale must be >= 1, got {scale}")
        scaled_num = value.numerator * scale
        den = value.denominator
        if rounding is MoneyRounding.CITY_RECEIVES:
            raw = -((-scaled_num) // den)
        elif rounding is MoneyRounding.CITY_PAYS:
            raw = scaled_num // den
        else:
            raise ValueError(f"Unsupported MoneyRounding: {rounding}")
        return cls._from_trusted_raw(raw, scale)

    def to_fraction(self) -> Fraction:
        """轉為精確主單位有理數。"""
        return Fraction(self.raw, self.scale)

    def apply_rate(self, rate: Fraction, *, rounding: MoneyRounding) -> Money:
        """乘上無因次比率（例如貿易稅率）並依向城市有利規則捨入。"""
        if type(rate) is not Fraction and not isinstance(rate, Fraction):
            raise TypeError(f"rate must be Fraction, got {type(rate).__name__}")
        num = self.raw * rate.numerator
        den = rate.denominator
        if rounding is MoneyRounding.CITY_RECEIVES:
            raw = -((-num) // den)
        elif rounding is MoneyRounding.CITY_PAYS:
            raw = num // den
        else:
            raise ValueError(f"Unsupported MoneyRounding: {rounding}")
        return Money._from_trusted_raw(raw, self.scale)

    def _require_same_type_and_scale(self, other: object) -> Money:
        if type(other) is not Money and not isinstance(other, Money):
            raise TypeError(
                f"Cannot operate between Money and {type(other).__name__}"
            )
        if self.scale != other.scale:
            raise ValueError(
                f"Money scale mismatch: {self.scale} != {other.scale}"
            )
        return other

    def __add__(self, other: Money) -> Money:
        rhs = self._require_same_type_and_scale(other)
        return Money._from_trusted_raw(self.raw + rhs.raw, self.scale)

    def __sub__(self, other: Money) -> Money:
        rhs = self._require_same_type_and_scale(other)
        return Money._from_trusted_raw(self.raw - rhs.raw, self.scale)

    def __neg__(self) -> Money:
        return Money._from_trusted_raw(-self.raw, self.scale)

    def __abs__(self) -> Money:
        return Money._from_trusted_raw(abs(self.raw), self.scale)

    def __eq__(self, other: object) -> bool:
        if other is None:
            return False
        rhs = self._require_same_type_and_scale(other)
        return self.raw == rhs.raw

    def __ne__(self, other: object) -> bool:
        return not self.__eq__(other)

    def __lt__(self, other: Money) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw < rhs.raw

    def __le__(self, other: Money) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw <= rhs.raw

    def __gt__(self, other: Money) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw > rhs.raw

    def __ge__(self, other: Money) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw >= rhs.raw

    def __hash__(self) -> int:
        return hash((Money, self.raw, self.scale))


@dataclass(frozen=True, eq=False, slots=True)
class Quantity:
    """貨物數量定點小數（以最小貨物單位整數儲存）。

    Attributes:
        raw: 最小貨物單位整數。
        scale: 1 貨物主單位對應的最小單位數（須 >= 1）。
    """

    raw: int
    scale: int

    def __post_init__(self) -> None:
        if type(self.raw) is not int and (
            isinstance(self.raw, bool) or not isinstance(self.raw, int)
        ):
            raise TypeError(f"Quantity.raw must be int, got {type(self.raw).__name__}")
        if type(self.scale) is not int and (
            isinstance(self.scale, bool) or not isinstance(self.scale, int)
        ):
            raise TypeError(
                f"Quantity.scale must be int, got {type(self.scale).__name__}"
            )
        if self.scale < 1:
            raise ValueError(f"Quantity.scale must be >= 1, got {self.scale}")

    @classmethod
    def _from_trusted_raw(cls, raw: int, scale: int) -> Quantity:
        """內部快速建構路徑（供已確認 raw: int 與 scale >= 1 之算術運算使用）。"""
        inst = object.__new__(cls)
        object.__setattr__(inst, "raw", raw)
        object.__setattr__(inst, "scale", scale)
        return inst

    @classmethod
    def zero(cls, scale: int) -> Quantity:
        if cls is Quantity and type(scale) is int and scale >= 1:
            cached = _QUANTITY_ZERO_CACHE.get(scale)
            if cached is not None:
                return cached
            inst = cls._from_trusted_raw(0, scale)
            _QUANTITY_ZERO_CACHE[scale] = inst
            return inst
        return cls(raw=0, scale=scale)

    @classmethod
    def from_whole(cls, whole: int, scale: int) -> Quantity:
        if type(whole) is not int and (
            isinstance(whole, bool) or not isinstance(whole, int)
        ):
            raise TypeError(f"whole must be int, got {type(whole).__name__}")
        return cls(raw=whole * scale, scale=scale)

    @classmethod
    def from_fraction_floor(cls, value: Fraction, scale: int) -> Quantity:
        """由精確有理數（主單位）向下取整至最小貨物單位（見 economy_v7.md §3）。"""
        if type(value) is not Fraction and not isinstance(value, Fraction):
            raise TypeError(f"value must be Fraction, got {type(value).__name__}")
        if type(scale) is not int and (
            isinstance(scale, bool) or not isinstance(scale, int)
        ):
            raise TypeError(f"Quantity.scale must be int, got {type(scale).__name__}")
        if scale < 1:
            raise ValueError(f"scale must be >= 1, got {scale}")
        raw = (value.numerator * scale) // value.denominator
        return cls._from_trusted_raw(raw, scale)

    @classmethod
    def from_fraction_ceil(cls, value: Fraction, scale: int) -> Quantity:
        """由精確有理數（主單位）向上捨入至最小貨物單位（見 economy_v7.md §3 居民需求捨入）。"""
        if type(value) is not Fraction and not isinstance(value, Fraction):
            raise TypeError(f"value must be Fraction, got {type(value).__name__}")
        if type(scale) is not int and (
            isinstance(scale, bool) or not isinstance(scale, int)
        ):
            raise TypeError(f"Quantity.scale must be int, got {type(scale).__name__}")
        if scale < 1:
            raise ValueError(f"scale must be >= 1, got {scale}")
        raw = -((-(value.numerator * scale)) // value.denominator)
        return cls._from_trusted_raw(raw, scale)

    def to_fraction(self) -> Fraction:
        """轉為精確主單位有理數。"""
        return Fraction(self.raw, self.scale)

    def _require_same_type_and_scale(self, other: object) -> Quantity:
        if type(other) is not Quantity and not isinstance(other, Quantity):
            raise TypeError(
                f"Cannot operate between Quantity and {type(other).__name__}"
            )
        if self.scale != other.scale:
            raise ValueError(
                f"Quantity scale mismatch: {self.scale} != {other.scale}"
            )
        return other

    def __add__(self, other: Quantity) -> Quantity:
        rhs = self._require_same_type_and_scale(other)
        return Quantity._from_trusted_raw(self.raw + rhs.raw, self.scale)

    def __sub__(self, other: Quantity) -> Quantity:
        rhs = self._require_same_type_and_scale(other)
        return Quantity._from_trusted_raw(self.raw - rhs.raw, self.scale)

    def __neg__(self) -> Quantity:
        return Quantity._from_trusted_raw(-self.raw, self.scale)

    def __abs__(self) -> Quantity:
        return Quantity._from_trusted_raw(abs(self.raw), self.scale)

    def __eq__(self, other: object) -> bool:
        if other is None:
            return False
        rhs = self._require_same_type_and_scale(other)
        return self.raw == rhs.raw

    def __ne__(self, other: object) -> bool:
        return not self.__eq__(other)

    def __lt__(self, other: Quantity) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw < rhs.raw

    def __le__(self, other: Quantity) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw <= rhs.raw

    def __gt__(self, other: Quantity) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw > rhs.raw

    def __ge__(self, other: Quantity) -> bool:
        rhs = self._require_same_type_and_scale(other)
        return self.raw >= rhs.raw

    def __hash__(self) -> int:
        return hash((Quantity, self.raw, self.scale))


_MONEY_ZERO_CACHE: dict[int, Money] = {}
_QUANTITY_ZERO_CACHE: dict[int, Quantity] = {}
