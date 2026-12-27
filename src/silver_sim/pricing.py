"""每日消耗量計算與可抽換價格機制介面（五段式折線價格模型）。

規格依據：
- docs/design/economy_v8.md §5.2（可支撐天數、0 消耗邊界、未滿編城市工坊口徑、排除封存／無員工／玩家工坊、交易期固定）
- docs/design/economy_v8.md §5.3（各貨彈性、上下對稱）
- docs/design/economy_v8.md §5.5, §5.6（曲線積分成交、點價查詢＋區間面積介面、1–3 級彈性、0／4 級直衝上下限並維持斜率對稱）
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from enum import IntEnum
from fractions import Fraction
from typing import Protocol

from silver_sim.fixed_point import Quantity

_ZERO_FRACTION = Fraction(0)


class _WorkshopDemandLike(Protocol):
    @property
    def workshop_id(self) -> str: ...
    @property
    def is_city_owned(self) -> bool: ...
    @property
    def is_mothballed(self) -> bool: ...
    @property
    def active_workers(self) -> int: ...
    @property
    def max_workers(self) -> int: ...
    @property
    def full_input_demands(self) -> tuple[tuple[str, Quantity], ...]: ...


class _WorkshopProductionCapacityLike(Protocol):
    @property
    def workshop_id(self) -> str: ...
    @property
    def is_city_owned(self) -> bool: ...
    @property
    def is_mothballed(self) -> bool: ...
    @property
    def active_workers(self) -> int: ...
    @property
    def max_workers(self) -> int: ...
    @property
    def output_good_id(self) -> str: ...
    @property
    def full_output_qty(self) -> Quantity: ...


class PriceBand(IntEnum):
    """仿《大航海家》0–4 五段價格顯示器燈號。"""

    BAND_0_CRITICAL = 0  # 嚴重缺貨（最貴，線性急衝至天花板價）
    BAND_1_SHORTAGE = 1  # 供不應求（高於基準價，依彈性溫和上漲）
    BAND_2_EQUILIBRIUM = 2  # 供需平衡區間（基準價附近依彈性微幅滑動；特產加寬）
    BAND_3_SURPLUS = 3  # 供過於求（低於基準價，依彈性對稱溫和下跌）
    BAND_4_GLUT = 4  # 嚴重過剩（以與 0 級相同急斜率跌至地板價後卡平；含消耗量 = 0）


@dataclass(frozen=True)
class WorkshopDemandSpec:
    """用於計算城市每日消耗量的工坊資訊（§5.2）。"""

    workshop_id: str
    is_city_owned: bool
    is_mothballed: bool
    active_workers: int
    max_workers: int
    full_input_demands: tuple[tuple[str, Quantity], ...]

    def __post_init__(self) -> None:
        if not self.workshop_id:
            raise ValueError("workshop_id must be non-empty")
        if self.max_workers < 1:
            raise ValueError(f"max_workers must be >= 1, got {self.max_workers}")
        if self.active_workers < 0 or self.active_workers > self.max_workers:
            raise ValueError(
                f"active_workers must be in [0, {self.max_workers}], "
                f"got {self.active_workers}"
            )


@dataclass(frozen=True)
class WorkshopProductionCapacitySpec:
    """用於計算城市價格分母參考規模的工坊產能資訊（2-A 外銷產區緩衝）。"""

    workshop_id: str
    is_city_owned: bool
    is_mothballed: bool
    active_workers: int
    max_workers: int
    output_good_id: str
    full_output_qty: Quantity

    def __post_init__(self) -> None:
        if not self.workshop_id:
            raise ValueError("workshop_id must be non-empty")
        if not self.output_good_id:
            raise ValueError("output_good_id must be non-empty")
        if self.max_workers < 1:
            raise ValueError(f"max_workers must be >= 1, got {self.max_workers}")
        if self.active_workers < 0 or self.active_workers > self.max_workers:
            raise ValueError(
                f"active_workers must be in [0, {self.max_workers}], "
                f"got {self.active_workers}"
            )
        if self.full_output_qty.raw < 0:
            raise ValueError(
                f"full_output_qty cannot be negative, got raw={self.full_output_qty.raw}"
            )


@dataclass(frozen=True, slots=True)
class DailyConsumptionSnapshot:
    """交易期內鎖定不動的城市每日消耗量快照（§5.2）。

    內部以精確有理數（貨物主單位 / 天）儲存，並提供確定性排序與 O(1) 查詢。
    """

    _by_good: tuple[tuple[str, Fraction], ...]
    _lookup: dict[str, Fraction] = field(init=False, repr=False, compare=False)
    _goods: tuple[str, ...] = field(init=False, repr=False, compare=False)

    def __post_init__(self) -> None:
        lookup: dict[str, Fraction] = {}
        goods: list[str] = []
        for gid, val in self._by_good:
            lookup.setdefault(gid, val)
            goods.append(gid)
        object.__setattr__(self, "_lookup", lookup)
        object.__setattr__(self, "_goods", tuple(goods))

    @classmethod
    def from_mapping(
        cls, mapping: dict[str, Fraction]
    ) -> DailyConsumptionSnapshot:
        items: list[tuple[str, Fraction]] = []
        for good_id in sorted(mapping.keys()):
            val = mapping[good_id]
            if val < 0:
                raise ValueError(
                    f"Daily consumption for {good_id!r} cannot be negative: {val}"
                )
            items.append((good_id, val))
        return cls(_by_good=tuple(items))

    def consumption_of(self, good_id: str) -> Fraction:
        return self._lookup.get(good_id, _ZERO_FRACTION)

    def list_goods(self) -> tuple[str, ...]:
        return self._goods

    def as_dict(self) -> dict[str, Fraction]:
        return {gid: val for gid, val in self._by_good}


def compute_city_daily_consumption(
    *,
    resident_entitled_demands: dict[str, Quantity],
    workshops: Sequence[_WorkshopDemandLike],
    inactive_city_workshop_weight: Fraction,
) -> DailyConsumptionSnapshot:
    """計算城市每日消耗量（economy_v8.md §5.2 方案 A）。

    公式：
    每日消耗量 = 各階層居民應得足額需求
               + 未封存且有在職員工之城市工坊的足額原料需求（按目前在職人數 100% 計入）
               + 已封存或無員工之城市工坊的滿編原料需求 × inactive_city_workshop_weight

    排除項目：
    - 玩家工坊（is_city_owned=False）一律不計入。
    """
    if inactive_city_workshop_weight < 0:
        raise ValueError(
            f"inactive_city_workshop_weight must be >= 0, "
            f"got {inactive_city_workshop_weight}"
        )

    totals: dict[str, Fraction] = {}

    for good_id in sorted(resident_entitled_demands.keys()):
        qty = resident_entitled_demands[good_id]
        if qty.raw < 0:
            raise ValueError(
                f"Resident entitled demand for {good_id!r} cannot be negative"
            )
        totals[good_id] = totals.get(good_id, Fraction(0)) + qty.to_fraction()

    inactive_counts: dict[tuple[tuple[str, Quantity], ...], int] = {}
    active_num_sums: dict[tuple[tuple[tuple[str, Quantity], ...], int], int] = {}
    inactive_nonzero = inactive_city_workshop_weight > 0

    for ws in workshops:
        if not ws.is_city_owned:
            continue
        if ws.is_mothballed or ws.active_workers == 0:
            if inactive_nonzero:
                demands_key = ws.full_input_demands
                inactive_counts[demands_key] = inactive_counts.get(demands_key, 0) + 1
        else:
            key = (ws.full_input_demands, ws.max_workers)
            active_num_sums[key] = active_num_sums.get(key, 0) + ws.active_workers

    def _raise_on_negative_input(demands_key: tuple[tuple[str, Quantity], ...]) -> None:
        for ws in sorted(workshops, key=lambda w: w.workshop_id):
            if not ws.is_city_owned:
                continue
            if ws.is_mothballed or ws.active_workers == 0:
                if not inactive_nonzero:
                    continue
            for gid, fq in sorted(ws.full_input_demands, key=lambda x: x[0]):
                if fq.raw < 0:
                    raise ValueError(
                        f"Workshop {ws.workshop_id!r} demand for {gid!r} cannot be negative"
                    )
        for gid, fq in demands_key:
            if fq.raw < 0:
                raise ValueError(f"Workshop demand for {gid!r} cannot be negative")

    if inactive_counts:
        for demands_key, count in inactive_counts.items():
            eff_weight = inactive_city_workshop_weight * count
            for good_id, full_qty in demands_key:
                if full_qty.raw < 0:
                    _raise_on_negative_input(demands_key)
                active_demand = full_qty.to_fraction() * eff_weight
                totals[good_id] = totals.get(good_id, Fraction(0)) + active_demand

    if active_num_sums:
        for (demands_key, max_workers), active_sum in active_num_sums.items():
            eff_weight = Fraction(active_sum, max_workers)
            for good_id, full_qty in demands_key:
                if full_qty.raw < 0:
                    _raise_on_negative_input(demands_key)
                active_demand = full_qty.to_fraction() * eff_weight
                totals[good_id] = totals.get(good_id, Fraction(0)) + active_demand

    return DailyConsumptionSnapshot.from_mapping(
        {gid: totals[gid] for gid in sorted(totals.keys())}
    )


def parse_min_reference_rates_by_good(
    raw: Mapping[str, object] | None,
) -> dict[str, Fraction]:
    """自 JSON dict 解析各貨輕量顯示用最低參考規模（嚴禁浮點數，空鍵與負值報錯）。"""
    if not raw:
        return {}
    out: dict[str, Fraction] = {}
    for gid_raw, val_raw in raw.items():
        gid = str(gid_raw)
        if not gid:
            raise ValueError("min_reference_rates_by_good key must be non-empty")
        if isinstance(val_raw, float):
            raise ValueError(
                f"min_reference_rates_by_good[{gid!r}] must not be float: {val_raw!r}"
            )
        val = val_raw if isinstance(val_raw, Fraction) else Fraction(str(val_raw))
        if val < 0:
            raise ValueError(
                f"min_reference_rates_by_good[{gid!r}] cannot be negative: {val}"
            )
        out[gid] = val
    return out


def merge_min_reference_rates(
    extra_reference_rates: Mapping[str, Fraction] | None,
    min_reference_rates_by_good: Mapping[str, Fraction] | None,
) -> dict[str, Fraction]:
    """合併轉口額外參考規模與各貨最低顯示參考規模（逐貨取較大值）。"""
    merged: dict[str, Fraction] = {}
    if extra_reference_rates is not None:
        for gid, val in extra_reference_rates.items():
            if not gid:
                raise ValueError("extra_reference_rates key must be non-empty")
            if val < 0:
                raise ValueError(
                    f"extra_reference_rates[{gid!r}] cannot be negative: {val}"
                )
            merged[gid] = val
    if min_reference_rates_by_good is not None:
        for gid, val in min_reference_rates_by_good.items():
            if not gid:
                raise ValueError("min_reference_rates_by_good key must be non-empty")
            if val < 0:
                raise ValueError(
                    f"min_reference_rates_by_good[{gid!r}] cannot be negative: {val}"
                )
            prev = merged.get(gid)
            if prev is None or val > prev:
                merged[gid] = val
    return merged


def compute_city_pricing_reference_rate(
    *,
    daily_consumption: DailyConsumptionSnapshot,
    workshops: Sequence[_WorkshopProductionCapacityLike],
    local_production_reference_weight: Fraction,
    extra_reference_rates: Mapping[str, Fraction] | None = None,
    inactive_city_workshop_production_weight: Fraction = Fraction(0),
    active_city_workshop_min_reference_ratio: Fraction = Fraction(0),
    min_reference_rates_by_good: Mapping[str, Fraction] | None = None,
) -> DailyConsumptionSnapshot:
    """計算城市價格曲線之分母參考規模（對稱納入封存／爬坡產能參考與預留轉口港吞吐介面）。

    公式：
    對每種貨物 g：
      - 未封存且在職 > 0 之城市工坊：計入 滿編日產能 × max(在職比例, active_city_workshop_min_reference_ratio)
      - 已封存或 0 人空轉之城市工坊：計入 滿編日產能 × inactive_city_workshop_production_weight（與消耗端 0.25 對稱防死鎖）
      - 玩家工坊：一律不計入
      參考規模_g = max(
          本地每日消耗量_g,
          本地城市工坊加權日產能_g × local_production_reference_weight,
          額外參考規模_g（預留未來轉口港接口，預設 0）,
          輕量顯示最低參考規模_g（來自 economy_rules.json#pricing.min_reference_rates_by_good，預設無）,
      )
    """
    if local_production_reference_weight < 0:
        raise ValueError(
            f"local_production_reference_weight must be >= 0, "
            f"got {local_production_reference_weight}"
        )
    if inactive_city_workshop_production_weight < 0:
        raise ValueError(
            f"inactive_city_workshop_production_weight must be >= 0, "
            f"got {inactive_city_workshop_production_weight}"
        )
    if (
        active_city_workshop_min_reference_ratio < 0
        or active_city_workshop_min_reference_ratio > 1
    ):
        raise ValueError(
            f"active_city_workshop_min_reference_ratio must be in [0, 1], "
            f"got {active_city_workshop_min_reference_ratio}"
        )

    extra = merge_min_reference_rates(
        extra_reference_rates, min_reference_rates_by_good
    )

    inactive_counts: dict[tuple[str, Quantity], int] = {}
    clamped_counts: dict[tuple[str, Quantity], int] = {}
    active_num_sums: dict[tuple[str, Quantity, int], int] = {}

    inactive_nonzero = inactive_city_workshop_production_weight > 0
    min_ref_num = active_city_workshop_min_reference_ratio.numerator
    min_ref_den = active_city_workshop_min_reference_ratio.denominator
    min_ref_nonzero = min_ref_num > 0

    for ws in workshops:
        if not ws.is_city_owned:
            continue
        if ws.is_mothballed or ws.active_workers == 0:
            if inactive_nonzero and ws.full_output_qty.raw > 0:
                p_key = (ws.output_good_id, ws.full_output_qty)
                inactive_counts[p_key] = inactive_counts.get(p_key, 0) + 1
        elif min_ref_nonzero and ws.active_workers * min_ref_den < min_ref_num * ws.max_workers:
            if ws.full_output_qty.raw > 0:
                p_key = (ws.output_good_id, ws.full_output_qty)
                clamped_counts[p_key] = clamped_counts.get(p_key, 0) + 1
        elif ws.full_output_qty.raw > 0:
            a_key = (ws.output_good_id, ws.full_output_qty, ws.max_workers)
            active_num_sums[a_key] = active_num_sums.get(a_key, 0) + ws.active_workers

    local_prod: dict[str, Fraction] = {}
    for (out_gid, out_qty), count in inactive_counts.items():
        prod_qty = out_qty.to_fraction() * (inactive_city_workshop_production_weight * count)
        if prod_qty > 0:
            local_prod[out_gid] = local_prod.get(out_gid, Fraction(0)) + prod_qty
    for (out_gid, out_qty), count in clamped_counts.items():
        prod_qty = out_qty.to_fraction() * (active_city_workshop_min_reference_ratio * count)
        if prod_qty > 0:
            local_prod[out_gid] = local_prod.get(out_gid, Fraction(0)) + prod_qty
    for (out_gid, out_qty, max_workers), active_sum in active_num_sums.items():
        prod_qty = out_qty.to_fraction() * Fraction(active_sum, max_workers)
        if prod_qty > 0:
            local_prod[out_gid] = local_prod.get(out_gid, Fraction(0)) + prod_qty

    all_goods = (
        set(daily_consumption.list_goods())
        | set(local_prod.keys())
        | set(extra.keys())
    )
    refs: dict[str, Fraction] = {}
    for gid in sorted(all_goods):
        cons_val = daily_consumption.consumption_of(gid)
        prod_ref = local_prod.get(gid, Fraction(0)) * local_production_reference_weight
        extra_val = extra.get(gid, Fraction(0))
        refs[gid] = max(cons_val, prod_ref, extra_val)

    return DailyConsumptionSnapshot.from_mapping(refs)


@dataclass(frozen=True)
class GoodPriceProfile:
    """單一貨物之五段式折線價格參數（全部由外部設定傳入，無 magic number）。"""

    base_price: Fraction
    price_floor: Fraction
    price_ceiling: Fraction
    elasticity: Fraction
    band0_width_days: Fraction
    band1_width_days: Fraction
    band2_base_width_days: Fraction
    specialty_band2_multiplier: Fraction
    band2_half_swing_ratio: Fraction
    band1_swing_ratio: Fraction

    @classmethod
    def from_base_ratios(
        cls,
        *,
        base_price: Fraction,
        floor_ratio_of_base: Fraction,
        ceiling_ratio_of_base: Fraction,
        elasticity: Fraction,
        band0_width_days: Fraction,
        band1_width_days: Fraction,
        band2_base_width_days: Fraction,
        specialty_band2_multiplier: Fraction,
        band2_half_swing_ratio: Fraction,
        band1_swing_ratio: Fraction,
        price_floor_override: Fraction | None = None,
        price_ceiling_override: Fraction | None = None,
    ) -> GoodPriceProfile:
        """依該貨基準價與預設比率建立個別貨物價格設定，並支援個別貨物覆寫上下限。"""
        floor = (
            price_floor_override
            if price_floor_override is not None
            else base_price * floor_ratio_of_base
        )
        ceiling = (
            price_ceiling_override
            if price_ceiling_override is not None
            else base_price * ceiling_ratio_of_base
        )
        return cls(
            base_price=base_price,
            price_floor=floor,
            price_ceiling=ceiling,
            elasticity=elasticity,
            band0_width_days=band0_width_days,
            band1_width_days=band1_width_days,
            band2_base_width_days=band2_base_width_days,
            specialty_band2_multiplier=specialty_band2_multiplier,
            band2_half_swing_ratio=band2_half_swing_ratio,
            band1_swing_ratio=band1_swing_ratio,
        )

    def __post_init__(self) -> None:
        if self.base_price <= 0:
            raise ValueError(f"base_price must be > 0, got {self.base_price}")
        if self.price_floor < 0 or self.price_floor >= self.base_price:
            raise ValueError(
                f"price_floor must satisfy 0 <= floor < base_price, "
                f"got floor={self.price_floor}, base={self.base_price}"
            )
        if self.price_ceiling <= self.base_price:
            raise ValueError(
                f"price_ceiling must be > base_price, "
                f"got ceiling={self.price_ceiling}, base={self.base_price}"
            )
        if self.elasticity <= 0:
            raise ValueError(f"elasticity must be > 0, got {self.elasticity}")
        if self.band0_width_days <= 0:
            raise ValueError("band0_width_days must be > 0")
        if self.band1_width_days <= 0:
            raise ValueError("band1_width_days must be > 0")
        if self.band2_base_width_days <= 0:
            raise ValueError("band2_base_width_days must be > 0")
        if self.specialty_band2_multiplier < 1:
            raise ValueError("specialty_band2_multiplier must be >= 1")
        if self.band2_half_swing_ratio < 0:
            raise ValueError("band2_half_swing_ratio must be >= 0")
        if self.band1_swing_ratio <= 0:
            raise ValueError("band1_swing_ratio must be > 0")


class PriceModel(Protocol):
    """可抽換的價格機制介面（economy_v7.md §5.6）。"""

    def price_at(
        self,
        good_id: str,
        stock: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool,
    ) -> Fraction:
        """查詢給定庫存水平與每日消耗量下的即時邊際單價（貨幣主單位 / 貨物主單位）。"""
        ...

    def band_at(
        self,
        good_id: str,
        stock: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool,
    ) -> PriceBand:
        """查詢給定庫存水平與每日消耗量對應的 0–4 價格燈號。"""
        ...

    def trade_value(
        self,
        good_id: str,
        stock_before: Quantity,
        stock_after: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool,
    ) -> Fraction:
        """計算交易區間內價格曲線下的精確無號面積（積分成交額，貨幣主單位）。"""
        ...


def _clamp(val: Fraction, low: Fraction, high: Fraction) -> Fraction:
    if val < low:
        return low
    if val > high:
        return high
    return val


def _build_clamped_knots(
    profile: GoodPriceProfile, *, is_specialty: bool
) -> tuple[tuple[Fraction, Fraction], ...]:
    """建構五段式折線在 [price_floor, price_ceiling] 夾制後的精確折點序列（v8 §5.6）。

    - 1–3 級（偏缺、平衡、偏多）乘以貨物彈性，維持平緩與市場深度。
    - 0 級（嚴重缺貨）不受低彈性壓扁，於 band0_width_days 內線性急衝至 0 天精準觸及天花板價。
    - 4 級（嚴重過剩）維持與 0 級嚴格對稱之急斜率跌至地板價後卡平。
    """
    d0 = Fraction(0)
    d1 = profile.band0_width_days
    d2_low = d1 + profile.band1_width_days
    band2_width = (
        profile.band2_base_width_days * profile.specialty_band2_multiplier
        if is_specialty
        else profile.band2_base_width_days
    )
    d2_high = d2_low + band2_width
    d3 = d2_high + profile.band1_width_days

    delta2 = profile.base_price * profile.elasticity * profile.band2_half_swing_ratio
    delta1 = profile.base_price * profile.elasticity * profile.band1_swing_ratio

    u2_low = profile.base_price + delta2
    u2_high = profile.base_price - delta2
    u1 = u2_low + delta1
    u3 = u2_high - delta1

    u1_clamped = _clamp(u1, profile.price_floor, profile.price_ceiling)
    u3_clamped = _clamp(u3, profile.price_floor, profile.price_ceiling)
    u0 = profile.price_ceiling

    if u1_clamped < profile.price_ceiling:
        steep_slope = (profile.price_ceiling - u1_clamped) / profile.band0_width_days
    elif u3_clamped > profile.price_floor:
        steep_slope = (u3_clamped - profile.price_floor) / profile.band0_width_days
    else:
        steep_slope = Fraction(0)

    if u3_clamped > profile.price_floor and steep_slope > 0:
        d_floor = d3 + (u3_clamped - profile.price_floor) / steep_slope
    else:
        d_floor = d3 + profile.band0_width_days

    raw_knots: list[tuple[Fraction, Fraction]] = [
        (d0, u0),
        (d1, u1),
        (d2_low, u2_low),
        (d2_high, u2_high),
        (d3, u3),
        (d_floor, profile.price_floor),
    ]

    # 針對每一段線段插入恰好觸及 ceiling 或 floor 的精確交點，再夾制
    clamped: list[tuple[Fraction, Fraction]] = []
    for idx in range(len(raw_knots) - 1):
        xa, ya = raw_knots[idx]
        xb, yb = raw_knots[idx + 1]
        clamped.append((xa, _clamp(ya, profile.price_floor, profile.price_ceiling)))

        if ya != yb:
            # 檢查是否穿過 ceiling（ya > ceiling > yb）
            if ya > profile.price_ceiling > yb:
                x_ceil = xa + (xb - xa) * (ya - profile.price_ceiling) / (ya - yb)
                clamped.append((x_ceil, profile.price_ceiling))
            # 檢查是否穿過 floor（ya > floor > yb）
            if ya > profile.price_floor > yb:
                x_floor = xa + (xb - xa) * (ya - profile.price_floor) / (ya - yb)
                clamped.append((x_floor, profile.price_floor))

    last_x, last_y = raw_knots[-1]
    clamped.append((last_x, _clamp(last_y, profile.price_floor, profile.price_ceiling)))

    # 去除重複 x 座標（保留確定性順序）
    deduped: list[tuple[Fraction, Fraction]] = []
    for pt in clamped:
        if not deduped or pt[0] > deduped[-1][0]:
            deduped.append(pt)
    return tuple(deduped)


def _eval_piecewise_linear_segments(
    segments: tuple[tuple[Fraction, Fraction, Fraction, Fraction, Fraction], ...],
    knots: tuple[tuple[Fraction, Fraction], ...],
    floor_price: Fraction,
    d: Fraction,
) -> Fraction:
    if d <= knots[0][0]:
        return knots[0][1]
    for xa, xb, ya, _, slope in segments:
        if xa <= d <= xb:
            return ya if slope == 0 else ya + slope * (d - xa)
    return floor_price


def _integrate_piecewise_linear_segments(
    segments: tuple[tuple[Fraction, Fraction, Fraction, Fraction, Fraction], ...],
    knots: tuple[tuple[Fraction, Fraction], ...],
    floor_price: Fraction,
    d_low: Fraction,
    d_high: Fraction,
) -> Fraction:
    """精確計算分段折線在 [d_low, d_high] 上的梯形積分面積。"""
    if d_high <= d_low:
        return Fraction(0)

    area = Fraction(0)
    half = Fraction(1, 2)

    for xa, xb, ya, _, slope in segments:
        seg_l = xa if xa >= d_low else d_low
        seg_r = xb if xb <= d_high else d_high
        if seg_r > seg_l:
            if slope == 0:
                area += ya * (seg_r - seg_l)
            else:
                pl = ya + slope * (seg_l - xa)
                pr = ya + slope * (seg_r - xa)
                area += (pl + pr) * half * (seg_r - seg_l)

    last_x = knots[-1][0]
    if d_high > last_x:
        tail_l = last_x if last_x >= d_low else d_low
        area += floor_price * (d_high - tail_l)

    return area


@dataclass(frozen=True, slots=True)
class _ExactCurveData:
    """五段式折線之預展開整數有理數快取，供零配置精確查價與梯形積分使用。"""

    first_x_n: int
    first_x_d: int
    first_y: Fraction
    last_x_n: int
    last_x_d: int
    floor_price: Fraction
    floor_n: int
    floor_d: int
    # (xa_n, xa_d, xb_n, xb_d, ya_n, ya_d, yb_n, yb_d, sl_n, sl_d, fa_n, fa_d, ya, yb)
    segs: tuple[
        tuple[
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            Fraction,
            Fraction,
        ],
        ...,
    ]


class FiveBandPriceModel:
    """五段式折線價格模型（0–4 燈號、特產高庫存側加寬、對稱彈性、0／4 級直衝上下限、精確梯形積分）。"""

    def __init__(self, profiles: dict[str, GoodPriceProfile]) -> None:
        self._profiles: dict[str, GoodPriceProfile] = dict(profiles)
        self._knots_cache: dict[
            tuple[str, bool], tuple[tuple[Fraction, Fraction], ...]
        ] = {}
        self._segments_cache: dict[
            tuple[str, bool],
            tuple[tuple[Fraction, Fraction, Fraction, Fraction, Fraction], ...],
        ] = {}
        self._exact_curve_cache: dict[tuple[str, bool], _ExactCurveData] = {}
        self._band_bounds_int_cache: dict[
            tuple[str, bool], tuple[int, int, int, int, int, int, int, int]
        ] = {}
        self._band_bounds_float_cache: dict[
            tuple[str, bool], tuple[float, float, float, float, float]
        ] = {}
        self._float_knots_cache: dict[
            tuple[str, bool], tuple[tuple[float, float], ...]
        ] = {}
        self._float_segments_cache: dict[
            tuple[str, bool],
            tuple[tuple[float, float, float, float, float, float], ...],
        ] = {}

    def _get_profile(self, good_id: str) -> GoodPriceProfile:
        if good_id not in self._profiles:
            raise KeyError(f"Unknown good price profile: {good_id!r}")
        return self._profiles[good_id]

    def profile_of(self, good_id: str) -> GoodPriceProfile:
        """查詢指定貨物之價格曲線參數設定（唯讀）。"""
        return self._get_profile(good_id)

    def clamped_days_knots(
        self, good_id: str, *, is_specialty: bool
    ) -> tuple[tuple[Fraction, Fraction], ...]:
        """回傳指定貨物在夾制後的五段折線精確折點序列（供驗證與解析計算使用）。"""
        cache_key = (good_id, is_specialty)
        cached = self._knots_cache.get(cache_key)
        if cached is not None:
            return cached
        profile = self._get_profile(good_id)
        knots = _build_clamped_knots(profile, is_specialty=is_specialty)
        self._knots_cache[cache_key] = knots
        return knots

    def clamped_days_knots_float(
        self, good_id: str, *, is_specialty: bool
    ) -> tuple[tuple[float, float], ...]:
        """回傳唯讀浮點數快取折點序列（供大規模散商預篩使用）。"""
        cache_key = (good_id, is_specialty)
        cached = self._float_knots_cache.get(cache_key)
        if cached is not None:
            return cached
        knots = self.clamped_days_knots(good_id, is_specialty=is_specialty)
        fk = tuple((float(x), float(y)) for x, y in knots)
        self._float_knots_cache[cache_key] = fk
        return fk

    def clamped_float_segments(
        self, good_id: str, *, is_specialty: bool
    ) -> tuple[tuple[float, float, float, float, float, float], ...]:
        """回傳預計算斜率與全段面積（IEEE-754 位元一致）的唯讀浮點線段快取 `(xa, xb, ya, yb, slope, full_area)`。"""
        cache_key = (good_id, is_specialty)
        cached = self._float_segments_cache.get(cache_key)
        if cached is not None:
            return cached
        fk = self.clamped_days_knots_float(good_id, is_specialty=is_specialty)
        built: list[tuple[float, float, float, float, float, float]] = []
        half = 0.5
        for idx in range(len(fk) - 1):
            xa, ya = fk[idx]
            xb, yb = fk[idx + 1]
            if xb == xa:
                slope = 0.0
                full_area = ya * (xb - xa)
            else:
                slope = (yb - ya) / (xb - xa)
                pl = ya + slope * 0.0
                pr = ya + slope * (xb - xa)
                full_area = (pl + pr) * half * (xb - xa)
            built.append((xa, xb, ya, yb, slope, full_area))
        segs = tuple(built)
        self._float_segments_cache[cache_key] = segs
        return segs

    def band_bounds_float(
        self, good_id: str, *, is_specialty: bool
    ) -> tuple[float, float, float, float, float]:
        """回傳預計算浮點價位燈號邊界與地板價 `(d1, d2_low, d2_high, d3, floor_f)`。"""
        cache_key = (good_id, is_specialty)
        cached = self._band_bounds_float_cache.get(cache_key)
        if cached is not None:
            return cached
        profile = self._get_profile(good_id)
        d1 = float(profile.band0_width_days)
        b1_w = float(profile.band1_width_days)
        d2_low = d1 + b1_w
        band2_w = float(profile.band2_base_width_days) * (
            float(profile.specialty_band2_multiplier) if is_specialty else 1.0
        )
        d2_high = d2_low + band2_w
        d3 = d2_high + b1_w
        floor_f = float(profile.price_floor)
        bounds = (d1, d2_low, d2_high, d3, floor_f)
        self._band_bounds_float_cache[cache_key] = bounds
        return bounds

    def _get_band_bounds_int(
        self, good_id: str, *, is_specialty: bool
    ) -> tuple[int, int, int, int, int, int, int, int]:
        cache_key = (good_id, is_specialty)
        cached = self._band_bounds_int_cache.get(cache_key)
        if cached is not None:
            return cached
        profile = self._get_profile(good_id)
        d1 = profile.band0_width_days
        d2_low = d1 + profile.band1_width_days
        band2_width = (
            profile.band2_base_width_days * profile.specialty_band2_multiplier
            if is_specialty
            else profile.band2_base_width_days
        )
        d2_high = d2_low + band2_width
        d3 = d2_high + profile.band1_width_days
        bounds = (
            d1.numerator,
            d1.denominator,
            d2_low.numerator,
            d2_low.denominator,
            d2_high.numerator,
            d2_high.denominator,
            d3.numerator,
            d3.denominator,
        )
        self._band_bounds_int_cache[cache_key] = bounds
        return bounds

    def _clamped_segments(
        self, good_id: str, *, is_specialty: bool
    ) -> tuple[
        tuple[tuple[Fraction, Fraction, Fraction, Fraction, Fraction], ...],
        tuple[tuple[Fraction, Fraction], ...],
    ]:
        cache_key = (good_id, is_specialty)
        knots = self.clamped_days_knots(good_id, is_specialty=is_specialty)
        segs = self._segments_cache.get(cache_key)
        if segs is None:
            built: list[
                tuple[Fraction, Fraction, Fraction, Fraction, Fraction]
            ] = []
            for idx in range(len(knots) - 1):
                xa, ya = knots[idx]
                xb, yb = knots[idx + 1]
                slope = (yb - ya) / (xb - xa) if xb != xa else _ZERO_FRACTION
                built.append((xa, xb, ya, yb, slope))
            segs = tuple(built)
            self._segments_cache[cache_key] = segs
        return (segs, knots)

    def _get_exact_curve(
        self, good_id: str, *, is_specialty: bool
    ) -> _ExactCurveData:
        cache_key = (good_id, is_specialty)
        cached = self._exact_curve_cache.get(cache_key)
        if cached is not None:
            return cached
        profile = self._get_profile(good_id)
        segs, knots = self._clamped_segments(good_id, is_specialty=is_specialty)
        half = Fraction(1, 2)
        built: list[
            tuple[
                int,
                int,
                int,
                int,
                int,
                int,
                int,
                int,
                int,
                int,
                int,
                int,
                Fraction,
                Fraction,
            ]
        ] = []
        for xa, xb, ya, yb, slope in segs:
            fa = (ya + yb) * half * (xb - xa)
            built.append(
                (
                    xa.numerator,
                    xa.denominator,
                    xb.numerator,
                    xb.denominator,
                    ya.numerator,
                    ya.denominator,
                    yb.numerator,
                    yb.denominator,
                    slope.numerator,
                    slope.denominator,
                    fa.numerator,
                    fa.denominator,
                    ya,
                    yb,
                )
            )
        floor_p = profile.price_floor
        curve = _ExactCurveData(
            first_x_n=knots[0][0].numerator,
            first_x_d=knots[0][0].denominator,
            first_y=knots[0][1],
            last_x_n=knots[-1][0].numerator,
            last_x_d=knots[-1][0].denominator,
            floor_price=floor_p,
            floor_n=floor_p.numerator,
            floor_d=floor_p.denominator,
            segs=tuple(built),
        )
        self._exact_curve_cache[cache_key] = curve
        return curve

    def eval_continuous_price_at_stock(
        self,
        good_id: str,
        stock_qty: Fraction,
        daily_consumption: Fraction,
        *,
        is_specialty: bool,
    ) -> Fraction:
        """依精確有理數庫存量查詢連續五段折線邊際單價（零中介 Fraction 物件分配）。"""
        curve = self._get_exact_curve(good_id, is_specialty=is_specialty)
        cn = daily_consumption.numerator
        if cn <= 0:
            return curve.floor_price
        n = stock_qty.numerator * daily_consumption.denominator
        den = stock_qty.denominator * cn
        if n * curve.first_x_d <= curve.first_x_n * den:
            return curve.first_y
        if n * curve.last_x_d > curve.last_x_n * den:
            return curve.floor_price
        for (
            xa_n,
            xa_d,
            xb_n,
            xb_d,
            ya_n,
            ya_d,
            _,
            _,
            sl_n,
            sl_d,
            _,
            _,
            ya,
            yb,
        ) in curve.segs:
            if xa_n * den <= n * xa_d and n * xb_d <= xb_n * den:
                if sl_n == 0 or n * xa_d == xa_n * den:
                    return ya
                if n * xb_d == xb_n * den:
                    return yb
                dx_n = n * xa_d - xa_n * den
                dx_d = den * xa_d
                return Fraction(
                    ya_n * sl_d * dx_d + sl_n * ya_d * dx_n,
                    ya_d * sl_d * dx_d,
                )
        return curve.floor_price

    def band_at(
        self,
        good_id: str,
        stock: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool,
    ) -> PriceBand:
        if stock.raw < 0:
            raise ValueError(f"stock cannot be negative, got raw={stock.raw}")
        cn = daily_consumption.numerator
        if cn < 0:
            raise ValueError(
                f"daily_consumption cannot be negative, got {daily_consumption}"
            )
        d1_n, d1_d, d2l_n, d2l_d, d2h_n, d2h_d, d3_n, d3_d = self._get_band_bounds_int(
            good_id, is_specialty=is_specialty
        )
        if cn == 0:
            return PriceBand.BAND_4_GLUT

        n = stock.raw * daily_consumption.denominator
        den = stock.scale * cn
        if n * d1_d < d1_n * den:
            return PriceBand.BAND_0_CRITICAL
        if n * d2l_d < d2l_n * den:
            return PriceBand.BAND_1_SHORTAGE
        if n * d2h_d <= d2h_n * den:
            return PriceBand.BAND_2_EQUILIBRIUM
        if n * d3_d <= d3_n * den:
            return PriceBand.BAND_3_SURPLUS
        return PriceBand.BAND_4_GLUT

    def price_at(
        self,
        good_id: str,
        stock: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool,
    ) -> Fraction:
        if stock.raw < 0:
            raise ValueError(f"stock cannot be negative, got raw={stock.raw}")
        cn = daily_consumption.numerator
        if cn < 0:
            raise ValueError(
                f"daily_consumption cannot be negative, got {daily_consumption}"
            )
        curve = self._get_exact_curve(good_id, is_specialty=is_specialty)
        # §5.2：消耗量為 0 時可支撐天數視為無限大，價格等於價格下限
        if cn == 0:
            return curve.floor_price

        n = stock.raw * daily_consumption.denominator
        den = stock.scale * cn
        if n * curve.first_x_d <= curve.first_x_n * den:
            return curve.first_y
        if n * curve.last_x_d > curve.last_x_n * den:
            return curve.floor_price

        for (
            xa_n,
            xa_d,
            xb_n,
            xb_d,
            ya_n,
            ya_d,
            _,
            _,
            sl_n,
            sl_d,
            _,
            _,
            ya,
            yb,
        ) in curve.segs:
            if xa_n * den <= n * xa_d and n * xb_d <= xb_n * den:
                if sl_n == 0 or n * xa_d == xa_n * den:
                    return ya
                if n * xb_d == xb_n * den:
                    return yb
                dx_n = n * xa_d - xa_n * den
                dx_d = den * xa_d
                return Fraction(
                    ya_n * sl_d * dx_d + sl_n * ya_d * dx_n,
                    ya_d * sl_d * dx_d,
                )
        return curve.floor_price

    def trade_value(
        self,
        good_id: str,
        stock_before: Quantity,
        stock_after: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool,
    ) -> Fraction:
        r_b = stock_before.raw
        r_a = stock_after.raw
        if r_b < 0 or r_a < 0:
            raise ValueError("stock_before and stock_after must be >= 0")
        scale = stock_before.scale
        if scale != stock_after.scale:
            raise ValueError("stock_before and stock_after scale mismatch")
        cn = daily_consumption.numerator
        if cn < 0:
            raise ValueError(
                f"daily_consumption cannot be negative, got {daily_consumption}"
            )

        curve = self._get_exact_curve(good_id, is_specialty=is_specialty)
        if r_b == r_a:
            return _ZERO_FRACTION
        q_low_raw = r_b if r_b < r_a else r_a
        q_high_raw = r_a if r_b < r_a else r_b

        # §5.2：消耗量為 0 時價格恆等於地板價，面積 = 地板價 × 交易量
        if cn == 0:
            return Fraction(curve.floor_n * (q_high_raw - q_low_raw), curve.floor_d * scale)

        cd = daily_consumption.denominator
        nl = q_low_raw * cd
        nh = q_high_raw * cd
        den = scale * cn

        acc_n = 0
        acc_d = 1

        for (
            xa_n,
            xa_d,
            xb_n,
            xb_d,
            ya_n,
            ya_d,
            _,
            _,
            sl_n,
            sl_d,
            fa_n,
            fa_d,
            _,
            _,
        ) in curve.segs:
            if xb_n * den <= nl * xb_d:
                continue
            if xa_n * den >= nh * xa_d:
                break

            if nl * xa_d <= xa_n * den and xb_n * den <= nh * xb_d:
                seg_n = fa_n
                seg_d = fa_d
            else:
                if xa_n * den >= nl * xa_d:
                    l_n = xa_n
                    l_d = xa_d
                else:
                    l_n = nl
                    l_d = den

                if xb_n * den <= nh * xb_d:
                    r_n = xb_n
                    r_d = xb_d
                else:
                    r_n = nh
                    r_d = den

                width_n = r_n * l_d - l_n * r_d
                if width_n <= 0:
                    continue
                width_d = r_d * l_d
                if sl_n == 0:
                    seg_n = ya_n * width_n
                    seg_d = ya_d * width_d
                else:
                    sum_lr_n = l_n * r_d + r_n * l_d
                    diff_n = sum_lr_n * xa_d - 2 * xa_n * width_d
                    mid_p_n = 2 * ya_n * sl_d * width_d * xa_d + ya_d * sl_n * diff_n
                    mid_p_d = 2 * ya_d * sl_d * width_d * xa_d
                    seg_n = width_n * mid_p_n
                    seg_d = width_d * mid_p_d

            if seg_n != 0:
                if acc_n == 0:
                    acc_n = seg_n
                    acc_d = seg_d
                else:
                    acc_n = acc_n * seg_d + seg_n * acc_d
                    acc_d = acc_d * seg_d

        if nh * curve.last_x_d > curve.last_x_n * den:
            if nl * curve.last_x_d >= curve.last_x_n * den:
                tl_n = nl
                tl_d = den
            else:
                tl_n = curve.last_x_n
                tl_d = curve.last_x_d
            tail_w_n = nh * tl_d - tl_n * den
            if tail_w_n > 0:
                tail_n = curve.floor_n * tail_w_n
                tail_d = curve.floor_d * den * tl_d
                if acc_n == 0:
                    acc_n = tail_n
                    acc_d = tail_d
                else:
                    acc_n = acc_n * tail_d + tail_n * acc_d
                    acc_d = acc_d * tail_d

        if acc_n == 0:
            return _ZERO_FRACTION
        return Fraction(acc_n * cn, acc_d * cd)
