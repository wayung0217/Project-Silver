"""跨城散商 AI（可抽換市場情報、雙端積分與市場深度最佳混裝、7A 剩貨斬倉與 7B 空船調度）。

規格依據：
- docs/design/economy_v8.md §3.1, §3.2（靠港最低停泊約束、全世界貨物守恆）
- docs/design/economy_v8.md §4.1, §4.3（散商透支測試開關、雙向貿易稅與向城市有利捨入）
- docs/design/economy_v8.md §7.3（可抽換情報窗口、雙端曲線積分與邊際打平點、每格邊際利潤混裝、
  最低出航門檻不綁定固定日薪、四道計算減重、7A 到港保本先賣／剩貨分流／漸進讓價／強制斬倉、
  7B 空船計入空跑時間之兩段式調度）
"""

from __future__ import annotations

import random
from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING, Protocol

from silver_sim.auto_route import max_sell_qty_within_price_limit
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    CargoLotAge,
    Fleet,
    FleetOwnershipError,
    FleetStatus,
    fleet_buy_from_market,
    fleet_sell_to_market,
    resolve_good_cargo_space,
)
from silver_sim.ledger import AccountType
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel, PriceModel
from silver_sim.sea_chart import RouteNotFoundError, SeaRoute, compute_voyage_ticks
from silver_sim.warehouse import InsufficientStockError

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld


EXACT_SHORTLIST_SIZE = 2


def _ceil_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return (val.numerator + val.denominator - 1) // val.denominator


def _floor_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return val.numerator // val.denominator


@dataclass(frozen=True)
class TraderAIConfig:
    """散商 AI 決策參數設定（全部由外部集中設定傳入，零 magic number）。"""

    min_dispatch_profit: Fraction
    min_dispatch_roi: Fraction
    idle_recheck_ticks: int
    hop_discount_step: Fraction
    min_discount_floor_ratio: Fraction
    max_cargo_hops: int
    max_cargo_hold_ticks: int
    initial_stagger_max_ticks: int = 0
    initial_stagger_seed: int = 0

    def __post_init__(self) -> None:
        if self.min_dispatch_profit < 0:
            raise ValueError(
                f"min_dispatch_profit must be >= 0, got {self.min_dispatch_profit}"
            )
        if self.min_dispatch_roi < 0:
            raise ValueError(
                f"min_dispatch_roi must be >= 0, got {self.min_dispatch_roi}"
            )
        if self.idle_recheck_ticks < 1:
            raise ValueError(
                f"idle_recheck_ticks must be >= 1, got {self.idle_recheck_ticks}"
            )
        if self.hop_discount_step < 0:
            raise ValueError(
                f"hop_discount_step must be >= 0, got {self.hop_discount_step}"
            )
        if (
            self.min_discount_floor_ratio < 0
            or self.min_discount_floor_ratio > 1
        ):
            raise ValueError(
                f"min_discount_floor_ratio must be in [0, 1], "
                f"got {self.min_discount_floor_ratio}"
            )
        if self.max_cargo_hops < 1:
            raise ValueError(
                f"max_cargo_hops must be >= 1, got {self.max_cargo_hops}"
            )
        if self.max_cargo_hold_ticks < 1:
            raise ValueError(
                f"max_cargo_hold_ticks must be >= 1, got {self.max_cargo_hold_ticks}"
            )
        if self.initial_stagger_max_ticks < 0:
            raise ValueError(
                f"initial_stagger_max_ticks must be >= 0, "
                f"got {self.initial_stagger_max_ticks}"
            )


@dataclass(frozen=True)
class TraderAITelemetry:
    """散商 AI 運作統計遙測（用於驗證計算減重、調度與斬倉行為）。"""

    decision_evaluations: int
    idle_cooldown_skips: int
    quick_reject_skips: int
    trade_dispatches: int
    reposition_dispatches: int
    stop_loss_local_liquidations: int
    stop_loss_relocation_dispatches: int


@dataclass(frozen=True)
class CityMarketIntel:
    """單一城市市場情報快照（與即時／延遲情報來源解耦）。"""

    city_id: str
    qty_scale: int
    money_scale: int
    trade_tax_rate: Fraction
    price_model: PriceModel
    daily_consumption: DailyConsumptionSnapshot
    specialty_goods: frozenset[str]
    stocks_by_good: Mapping[str, Quantity]
    observed_tick: int
    _spot_price_cache: dict[str, Fraction] = field(
        init=False, repr=False, compare=False
    )
    _spot_price_float_cache: dict[str, float] = field(
        init=False, repr=False, compare=False
    )
    _stock_float_cache: dict[str, float] = field(
        init=False, repr=False, compare=False
    )
    _consumption_float_cache: dict[str, float] = field(
        init=False, repr=False, compare=False
    )
    _k_buy_float: float = field(init=False, repr=False, compare=False)
    _k_sell_float: float = field(init=False, repr=False, compare=False)
    _tradable_goods_cache: tuple[str, ...] = field(
        init=False, repr=False, compare=False
    )

    def __post_init__(self) -> None:
        if not self.city_id:
            raise ValueError("CityMarketIntel.city_id must be non-empty")
        if self.qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {self.qty_scale}")
        if self.money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {self.money_scale}")
        if self.trade_tax_rate < 0:
            raise ValueError(
                f"trade_tax_rate must be >= 0, got {self.trade_tax_rate}"
            )
        if self.observed_tick < 0:
            raise ValueError(
                f"observed_tick must be >= 0, got {self.observed_tick}"
            )
        copied: dict[str, Quantity] = {}
        for gid, qty in self.stocks_by_good.items():
            if not gid:
                raise ValueError("stocks_by_good key must be non-empty")
            if qty.scale != self.qty_scale:
                raise ValueError(
                    f"Stock scale for {gid!r} ({qty.scale}) != qty_scale ({self.qty_scale})"
                )
            if qty.raw < 0:
                raise ValueError(
                    f"Stock for {gid!r} cannot be negative, got raw={qty.raw}"
                )
            copied[gid] = qty
        object.__setattr__(self, "stocks_by_good", copied)
        object.__setattr__(self, "_spot_price_cache", {})
        object.__setattr__(self, "_spot_price_float_cache", {})
        object.__setattr__(self, "_stock_float_cache", {})
        object.__setattr__(self, "_consumption_float_cache", {})
        object.__setattr__(
            self, "_k_buy_float", float(Fraction(1, 1) + self.trade_tax_rate)
        )
        object.__setattr__(
            self, "_k_sell_float", float(Fraction(1, 1) - self.trade_tax_rate)
        )
        tradable = tuple(
            sorted(set(copied.keys()) | set(self.daily_consumption.list_goods()))
        )
        object.__setattr__(self, "_tradable_goods_cache", tradable)

    def stock_of(self, good_id: str) -> Quantity:
        return self.stocks_by_good.get(good_id, Quantity.zero(self.qty_scale))

    def consumption_of(self, good_id: str) -> Fraction:
        return self.daily_consumption.consumption_of(good_id)

    def is_specialty(self, good_id: str) -> bool:
        return good_id in self.specialty_goods

    def list_tradable_goods(self) -> tuple[str, ...]:
        return self._tradable_goods_cache

    def current_price(
        self, good_id: str, *, stock_override: Quantity | None = None
    ) -> Fraction:
        if stock_override is None:
            cached = self._spot_price_cache.get(good_id)
            if cached is not None:
                return cached
            price = self.price_model.price_at(
                good_id,
                self.stock_of(good_id),
                self.consumption_of(good_id),
                is_specialty=self.is_specialty(good_id),
            )
            self._spot_price_cache[good_id] = price
            return price
        return self.price_model.price_at(
            good_id,
            stock_override,
            self.consumption_of(good_id),
            is_specialty=self.is_specialty(good_id),
        )

    def spot_price_float(self, good_id: str) -> float:
        cached = self._spot_price_float_cache.get(good_id)
        if cached is not None:
            return cached
        val = float(self.current_price(good_id))
        self._spot_price_float_cache[good_id] = val
        return val

    def stock_float(self, good_id: str) -> float:
        cached = self._stock_float_cache.get(good_id)
        if cached is not None:
            return cached
        val = self.stock_of(good_id).raw / self.qty_scale
        self._stock_float_cache[good_id] = val
        return val

    def consumption_float(self, good_id: str) -> float:
        cached = self._consumption_float_cache.get(good_id)
        if cached is not None:
            return cached
        val = float(self.consumption_of(good_id))
        self._consumption_float_cache[good_id] = val
        return val

    def quote_buy_total(
        self, good_id: str, quantity: Quantity
    ) -> tuple[Money, Money, Money]:
        """依 §4.3 / §5.5 計算向該城買貨的 (成交額, 貿易稅, 買方總支出)。"""
        if quantity.scale != self.qty_scale:
            raise ValueError(
                f"quantity scale {quantity.scale} != intel qty_scale {self.qty_scale}"
            )
        if quantity.raw <= 0:
            zero = Money.zero(self.money_scale)
            return (zero, zero, zero)
        stock_before = self.stock_of(good_id)
        if quantity > stock_before:
            raise InsufficientStockError(
                f"Intel {self.city_id!r} stock of {good_id!r} insufficient: "
                f"available_raw={stock_before.raw}, requested_raw={quantity.raw}"
            )
        stock_after = stock_before - quantity
        raw_area = self.price_model.trade_value(
            good_id,
            stock_before,
            stock_after,
            self.consumption_of(good_id),
            is_specialty=self.is_specialty(good_id),
        )
        trade_amount = Money.from_fraction(
            raw_area, self.money_scale, rounding=MoneyRounding.CITY_RECEIVES
        )
        tax_amount = trade_amount.apply_rate(
            self.trade_tax_rate, rounding=MoneyRounding.CITY_RECEIVES
        )
        return (trade_amount, tax_amount, trade_amount + tax_amount)

    def quote_sell_net(
        self,
        good_id: str,
        quantity: Quantity,
        *,
        stock_offset: Quantity | None = None,
    ) -> tuple[Money, Money, Money]:
        """依 §4.3 / §5.5 計算賣貨給該城的 (成交額, 貿易稅, 賣方淨實收)。"""
        if quantity.scale != self.qty_scale:
            raise ValueError(
                f"quantity scale {quantity.scale} != intel qty_scale {self.qty_scale}"
            )
        if quantity.raw <= 0:
            zero = Money.zero(self.money_scale)
            return (zero, zero, zero)
        base_stock = self.stock_of(good_id)
        if stock_offset is not None:
            if stock_offset.scale != self.qty_scale:
                raise ValueError(
                    f"stock_offset scale {stock_offset.scale} != intel qty_scale {self.qty_scale}"
                )
            base_stock = base_stock + stock_offset
        stock_after = base_stock + quantity
        raw_area = self.price_model.trade_value(
            good_id,
            base_stock,
            stock_after,
            self.consumption_of(good_id),
            is_specialty=self.is_specialty(good_id),
        )
        trade_amount = Money.from_fraction(
            raw_area, self.money_scale, rounding=MoneyRounding.CITY_PAYS
        )
        tax_amount = trade_amount.apply_rate(
            self.trade_tax_rate, rounding=MoneyRounding.CITY_RECEIVES
        )
        return (trade_amount, tax_amount, trade_amount - tax_amount)


class MarketIntelProvider(Protocol):
    """可抽換市場情報查詢介面（L2 為即時全圖行情，保留日後替換為牙行延遲情報 F2）。"""

    def get_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> CityMarketIntel:
        ...

    def get_all_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        ...


class RealtimeMarketIntelProvider:
    """L2 預設情報提供者：回傳全海圖各城當下最新即時庫存、消耗量與價格參數。"""

    def get_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,  # noqa: ARG002
        current_tick: int,
    ) -> CityMarketIntel:
        city = world.get_city(city_id)
        market = city.market
        all_goods = sorted(
            set(city.tracked_goods)
            | set(city.city_warehouse.list_goods())
            | set(market.daily_consumption.list_goods())
        )
        stocks = {g: city.city_warehouse.quantity_of(g) for g in all_goods}
        specialties = frozenset(g for g in all_goods if market.is_specialty(g))
        price_model = market._price_model  # noqa: SLF001
        return CityMarketIntel(
            city_id=city_id,
            qty_scale=world.config.qty_scale,
            money_scale=world.config.money_scale,
            trade_tax_rate=market.trade_tax_rate,
            price_model=price_model,
            daily_consumption=market.daily_consumption,
            specialty_goods=specialties,
            stocks_by_good=stocks,
            observed_tick=current_tick,
        )

    def get_all_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        return {
            cid: self.get_city_intel(
                world,
                cid,
                observer_port_id=observer_port_id,
                current_tick=current_tick,
            )
            for cid in world.list_city_ids()
        }


def max_sell_qty_for_intel(
    *,
    intel: CityMarketIntel,
    good_id: str,
    min_marginal_price: Fraction,
    max_qty: Quantity,
    stock_offset: Quantity | None = None,
) -> Quantity:
    """依指定情報來源解析計算賣後邊際價不低於下限之最大可賣數量。"""
    if min_marginal_price < 0:
        raise ValueError(
            f"min_marginal_price must be >= 0, got {min_marginal_price}"
        )
    if max_qty.scale != intel.qty_scale:
        raise ValueError(
            f"max_qty scale {max_qty.scale} != intel qty_scale {intel.qty_scale}"
        )
    if max_qty.raw <= 0:
        return Quantity.zero(intel.qty_scale)

    stock_before = intel.stock_of(good_id)
    if stock_offset is not None:
        stock_before = stock_before + stock_offset
    daily = intel.consumption_of(good_id)
    is_spec = intel.is_specialty(good_id)
    price_model = intel.price_model

    if daily == 0:
        floor_price = price_model.price_at(
            good_id, stock_before, daily, is_specialty=is_spec
        )
        return (
            max_qty
            if floor_price >= min_marginal_price
            else Quantity.zero(intel.qty_scale)
        )

    if isinstance(price_model, FiveBandPriceModel):
        knots = price_model.clamped_days_knots(good_id, is_specialty=is_spec)
        y_ceiling = knots[0][1]
        y_floor = knots[-1][1]
        if min_marginal_price > y_ceiling:
            return Quantity.zero(intel.qty_scale)
        if min_marginal_price <= y_floor:
            return max_qty

        d_max = Fraction(0)
        for idx in range(len(knots) - 2, -1, -1):
            xa, ya = knots[idx]
            xb, yb = knots[idx + 1]
            if yb >= min_marginal_price:
                d_max = xb
                break
            if ya >= min_marginal_price:
                d_max = xa + (xb - xa) * (ya - min_marginal_price) / (ya - yb)
                break

        exact_max_raw = d_max * daily * Fraction(intel.qty_scale, 1)
        max_stock_raw = _floor_fraction_to_int(exact_max_raw)
        max_sell_raw = max(0, max_stock_raw - stock_before.raw)
        return Quantity(raw=min(max_qty.raw, max_sell_raw), scale=intel.qty_scale)

    if (
        price_model.price_at(good_id, stock_before, daily, is_specialty=is_spec)
        < min_marginal_price
    ):
        return Quantity.zero(intel.qty_scale)
    lo = 0
    hi = max_qty.raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        after_q = Quantity(raw=stock_before.raw + mid, scale=intel.qty_scale)
        if (
            price_model.price_at(good_id, after_q, daily, is_specialty=is_spec)
            >= min_marginal_price
        ):
            lo = mid
        else:
            hi = mid - 1
    return Quantity(raw=lo, scale=intel.qty_scale)


def max_affordable_buy_qty_for_intel(
    *,
    intel: CityMarketIntel,
    good_id: str,
    max_qty: Quantity,
    available_balance: Money,
) -> Quantity:
    """依情報來源計算給定現金上限（含成交額與貿易稅）最多可買入數量。"""
    if max_qty.scale != intel.qty_scale:
        raise ValueError(
            f"max_qty scale {max_qty.scale} != intel qty_scale {intel.qty_scale}"
        )
    if available_balance.scale != intel.money_scale:
        raise ValueError(
            f"available_balance scale {available_balance.scale} != {intel.money_scale}"
        )
    cap_raw = min(max_qty.raw, intel.stock_of(good_id).raw)
    if cap_raw <= 0 or available_balance.raw <= 0:
        return Quantity.zero(intel.qty_scale)

    full_q = Quantity(raw=cap_raw, scale=intel.qty_scale)
    if intel.quote_buy_total(good_id, full_q)[2] <= available_balance:
        return full_q

    lo = 0
    hi = cap_raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        q = Quantity(raw=mid, scale=intel.qty_scale)
        if intel.quote_buy_total(good_id, q)[2] <= available_balance:
            lo = mid
        else:
            hi = mid - 1
    return Quantity(raw=lo, scale=intel.qty_scale)


@dataclass(frozen=True)
class _MarginalSpaceSegment:
    """單一貨物於貨艙佔位空間域 [x0, x1] 上的線性邊際淨利（貨幣 / 艙位）線段。"""

    good_id: str
    x0: Fraction
    x1: Fraction
    y0: Fraction
    y1: Fraction


def _continuous_price_from_knots(
    *,
    knots: tuple[tuple[Fraction, Fraction], ...],
    floor_price: Fraction,
    stock_qty: Fraction,
    daily_consumption: Fraction,
) -> Fraction:
    if daily_consumption == 0:
        return floor_price
    d = stock_qty / daily_consumption
    if d <= knots[0][0]:
        return knots[0][1]
    for idx in range(len(knots) - 1):
        xa, ya = knots[idx]
        xb, yb = knots[idx + 1]
        if xa <= d <= xb:
            if xb == xa:
                return ya
            return ya + (yb - ya) * (d - xa) / (xb - xa)
    return floor_price


def build_good_marginal_segments(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    good_id: str,
    dest_stock_offset: Quantity | None,
    max_space_qty: Fraction,
    unit_space: Fraction,
) -> tuple[tuple[_MarginalSpaceSegment, ...], bool]:
    """利用五段折線轉折點解析求出邊際打平點 q* 與單貨邊際淨利線段（零逐單位試算）。

    Returns:
        `(segments, was_quick_rejected)`
    """
    if unit_space <= 0:
        raise ValueError(f"unit_space must be > 0, got {unit_space}")

    stock_a = origin_intel.stock_of(good_id)
    if stock_a.raw <= 0 or max_space_qty <= 0:
        return ((), False)

    stock_b_eff = dest_intel.stock_of(good_id)
    if dest_stock_offset is not None:
        stock_b_eff = stock_b_eff + dest_stock_offset

    # 減重機制 #2：2 次乘法快篩（扣稅後不具套利空間者直接跳過）
    p_a = origin_intel.current_price(good_id)
    p_b = dest_intel.current_price(good_id, stock_override=stock_b_eff)
    k_a = Fraction(1, 1) + origin_intel.trade_tax_rate
    k_b = Fraction(1, 1) - dest_intel.trade_tax_rate
    if k_b <= 0 or p_b * k_b <= p_a * k_a:
        return ((), True)

    q_cap = min(stock_a.to_fraction(), max_space_qty)
    if q_cap <= 0:
        return ((), False)

    model_a = origin_intel.price_model
    model_b = dest_intel.price_model
    daily_a = origin_intel.consumption_of(good_id)
    daily_b = dest_intel.consumption_of(good_id)
    spec_a = origin_intel.is_specialty(good_id)
    spec_b = dest_intel.is_specialty(good_id)
    sa_frac = stock_a.to_fraction()
    sb_frac = stock_b_eff.to_fraction()

    # 減重機制 #3：分段線性折線轉折點解析求交點（僅當兩端皆為 FiveBandPriceModel）
    if isinstance(model_a, FiveBandPriceModel) and isinstance(
        model_b, FiveBandPriceModel
    ):
        knots_a = model_a.clamped_days_knots(good_id, is_specialty=spec_a)
        knots_b = model_b.clamped_days_knots(good_id, is_specialty=spec_b)
        floor_a = knots_a[-1][1]
        floor_b = knots_b[-1][1]

        breakpoints: set[Fraction] = {Fraction(0), q_cap}
        if daily_a > 0:
            for d_knot, _ in knots_a:
                q_pt = sa_frac - d_knot * daily_a
                if Fraction(0) < q_pt < q_cap:
                    breakpoints.add(q_pt)
        if daily_b > 0:
            for d_knot, _ in knots_b:
                q_pt = d_knot * daily_b - sb_frac
                if Fraction(0) < q_pt < q_cap:
                    breakpoints.add(q_pt)

        sorted_pts = sorted(breakpoints)
        segments: list[_MarginalSpaceSegment] = []

        qa = sorted_pts[0]
        pa_curr = _continuous_price_from_knots(
            knots=knots_a,
            floor_price=floor_a,
            stock_qty=sa_frac - qa,
            daily_consumption=daily_a,
        )
        pb_curr = _continuous_price_from_knots(
            knots=knots_b,
            floor_price=floor_b,
            stock_qty=sb_frac + qa,
            daily_consumption=daily_b,
        )
        ma = k_b * pb_curr - k_a * pa_curr

        for idx in range(len(sorted_pts) - 1):
            if ma <= 0:
                break
            qb = sorted_pts[idx + 1]
            pa_next = _continuous_price_from_knots(
                knots=knots_a,
                floor_price=floor_a,
                stock_qty=sa_frac - qb,
                daily_consumption=daily_a,
            )
            pb_next = _continuous_price_from_knots(
                knots=knots_b,
                floor_price=floor_b,
                stock_qty=sb_frac + qb,
                daily_consumption=daily_b,
            )
            mb = k_b * pb_next - k_a * pa_next

            if mb >= 0:
                segments.append(
                    _MarginalSpaceSegment(
                        good_id=good_id,
                        x0=qa * unit_space,
                        x1=qb * unit_space,
                        y0=ma / unit_space,
                        y1=mb / unit_space,
                    )
                )
                if mb == 0:
                    break
                qa = qb
                ma = mb
            else:
                q_star = qa + (qb - qa) * ma / (ma - mb)
                if q_star > qa:
                    segments.append(
                        _MarginalSpaceSegment(
                            good_id=good_id,
                            x0=qa * unit_space,
                            x1=q_star * unit_space,
                            y0=ma / unit_space,
                            y1=Fraction(0),
                        )
                    )
                break
        return (tuple(segments), False)

    # 非五段折線之可抽換模型保底：二分搜尋最大正邊際數量 q*
    qty_scale = origin_intel.qty_scale
    cap_raw = min(
        stock_a.raw,
        _floor_fraction_to_int(max_space_qty * Fraction(qty_scale, 1)),
    )
    if cap_raw <= 0:
        return ((), False)

    def _marginal_at_raw(q_raw: int) -> Fraction:
        dq = Quantity(raw=q_raw, scale=qty_scale)
        p_buy = model_a.price_at(
            good_id, stock_a - dq, daily_a, is_specialty=spec_a
        )
        p_sell = model_b.price_at(
            good_id, stock_b_eff + dq, daily_b, is_specialty=spec_b
        )
        return k_b * p_sell - k_a * p_buy

    m0 = _marginal_at_raw(0)
    if m0 <= 0:
        return ((), False)
    lo = 0
    hi = cap_raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if _marginal_at_raw(mid) > 0:
            lo = mid
        else:
            hi = mid - 1
    if lo <= 0:
        return ((), False)
    q_star_q = Quantity(raw=lo, scale=qty_scale)
    m_end = max(Fraction(0), _marginal_at_raw(lo))
    return (
        (
            _MarginalSpaceSegment(
                good_id=good_id,
                x0=Fraction(0),
                x1=q_star_q.to_fraction() * unit_space,
                y0=m0 / unit_space,
                y1=m_end / unit_space,
            ),
        ),
        False,
    )


@dataclass(frozen=True)
class PlannedTradeRoute:
    """單條 A -> B 航線之完整混裝採購方案與每小時預期淨利評分。"""

    origin_port_id: str
    destination_port_id: str
    travel_ticks: int
    buy_quantities: tuple[tuple[str, Quantity], ...]
    expected_new_buy_cost: Money
    expected_new_profit: Money
    expected_leftover_gain: Money
    expected_net_profit: Money
    score_per_tick: Fraction
    qualifies: bool
    quick_rejects: int


def _waterfill_space_trajectory(
    *,
    good_ids: tuple[str, ...],
    segments_by_good: Mapping[str, tuple[_MarginalSpaceSegment, ...]],
    remaining_cargo_space: Fraction,
) -> tuple[dict[str, Fraction], tuple[dict[str, Fraction], ...]]:
    """沿每格邊際淨利由高至低做精確水平線掃描（Water-Filling），並記錄單調軌跡節點。"""
    alloc: dict[str, Fraction] = {gid: Fraction(0) for gid in good_ids}
    snapshots: list[dict[str, Fraction]] = [dict(alloc)]
    if remaining_cargo_space <= 0 or not segments_by_good:
        return (alloc, tuple(snapshots))

    heights_set: set[Fraction] = set()
    for segs in segments_by_good.values():
        for seg in segs:
            heights_set.add(seg.y0)
            heights_set.add(seg.y1)
    if not heights_set:
        return (alloc, tuple(snapshots))

    heights = sorted(heights_set, reverse=True)
    rem = remaining_cargo_space

    for idx, level_y in enumerate(heights):
        if rem <= 0:
            break

        # 1. 在水平高度 level_y 上的等高度段依 good_id 確定性優先填滿
        for gid in good_ids:
            for seg in segments_by_good.get(gid, ()):
                if seg.y0 == level_y and seg.y1 == level_y:
                    if alloc[gid] <= seg.x1 and rem > 0:
                        start_x = max(alloc[gid], seg.x0)
                        step = min(seg.x1 - start_x, rem)
                        if step > 0:
                            alloc[gid] = start_x + step
                            rem -= step
                            snapshots.append(dict(alloc))
            if rem <= 0:
                break

        if rem <= 0 or idx == len(heights) - 1:
            break

        next_y = heights[idx + 1]
        delta_y = level_y - next_y
        if delta_y <= 0:
            continue

        # 2. 在嚴格下降高度區間 [next_y, level_y] 內按各貨斜率同步推進
        active_slopes: list[tuple[str, Fraction]] = []
        total_slope = Fraction(0)
        for gid in good_ids:
            for seg in segments_by_good.get(gid, ()):
                if seg.y0 > seg.y1 and seg.y0 >= level_y and seg.y1 <= next_y:
                    slope = (seg.x1 - seg.x0) / (seg.y0 - seg.y1)
                    if slope > 0:
                        active_slopes.append((gid, slope))
                        total_slope += slope
                    break

        if total_slope <= 0:
            continue

        needed_space = delta_y * total_slope
        if needed_space <= rem:
            for gid, slope in active_slopes:
                alloc[gid] += delta_y * slope
            rem -= needed_space
            snapshots.append(dict(alloc))
        else:
            actual_dy = rem / total_slope
            for gid, slope in active_slopes:
                alloc[gid] += actual_dy * slope
            rem = Fraction(0)
            snapshots.append(dict(alloc))
            break

    return (alloc, tuple(snapshots))


def _alloc_to_quantities(
    *,
    good_ids: tuple[str, ...],
    alloc_space: Mapping[str, Fraction],
    unit_spaces: Mapping[str, Fraction],
    qty_scale: int,
) -> dict[str, Quantity]:
    qtys: dict[str, Quantity] = {}
    for gid in good_ids:
        sp = alloc_space.get(gid, Fraction(0))
        if sp > 0:
            raw = _floor_fraction_to_int(
                (sp / unit_spaces[gid]) * Fraction(qty_scale, 1)
            )
            if raw > 0:
                qtys[gid] = Quantity(raw=raw, scale=qty_scale)
    return qtys


def _total_buy_cost_raw(
    origin_intel: CityMarketIntel, qtys: Mapping[str, Quantity]
) -> int:
    total = 0
    for gid, qty in qtys.items():
        if qty.raw > 0:
            total += origin_intel.quote_buy_total(gid, qty)[2].raw
    return total


def _current_good_marginal_per_space(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    good_id: str,
    planned_qty: Quantity,
    dest_stock_offset: Quantity | None,
    unit_space: Fraction,
) -> Fraction:
    stock_a = origin_intel.stock_of(good_id) - planned_qty
    stock_b = dest_intel.stock_of(good_id) + planned_qty
    if dest_stock_offset is not None:
        stock_b = stock_b + dest_stock_offset
    k_a = Fraction(1, 1) + origin_intel.trade_tax_rate
    k_b = Fraction(1, 1) - dest_intel.trade_tax_rate
    p_a = origin_intel.current_price(good_id, stock_override=stock_a)
    p_b = dest_intel.current_price(good_id, stock_override=stock_b)
    return (k_b * p_b - k_a * p_a) / unit_space


def plan_trade_route(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    travel_ticks: int,
    remaining_cargo_space: Fraction,
    available_cash: Money,
    unlimited_cash: bool,
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
    leftover_goods: Mapping[str, tuple[Quantity, Fraction, CargoLotAge]] | None,
    config: TraderAIConfig,
) -> PlannedTradeRoute:
    """規劃單條 A -> B 航線之最佳混裝載貨方案與評分（§7.3）。"""
    if travel_ticks < 1:
        raise ValueError(f"travel_ticks must be >= 1, got {travel_ticks}")
    qty_scale = origin_intel.qty_scale
    money_scale = origin_intel.money_scale
    zero_money = Money.zero(money_scale)

    # Step A：評估船上既有剩貨帶往候選港 B 相較原地處分之淨增值
    leftover_gain_raw = 0
    leftover_base_raw = 0
    dest_stock_offsets: dict[str, Quantity] = {}

    if leftover_goods:
        tau_dest = dest_intel.trade_tax_rate
        for gid in sorted(leftover_goods.keys()):
            qty_l, avg_cost, age = leftover_goods[gid]
            if qty_l.raw <= 0:
                continue
            next_hops = age.hops_held + 1
            discount = Fraction(max(0, next_hops - 1), 1) * config.hop_discount_step
            floor_ratio = max(
                config.min_discount_floor_ratio, Fraction(1, 1) - discount
            )
            min_net_price = avg_cost * floor_ratio
            if tau_dest >= Fraction(1, 1):
                continue
            min_mkt_price = min_net_price / (Fraction(1, 1) - tau_dest)
            q_sell = max_sell_qty_for_intel(
                intel=dest_intel,
                good_id=gid,
                min_marginal_price=min_mkt_price,
                max_qty=qty_l,
            )
            if q_sell.raw <= 0:
                continue
            dest_net = dest_intel.quote_sell_net(gid, q_sell)[2]
            if dest_net.to_fraction() < q_sell.to_fraction() * min_net_price:
                continue
            orig_net = origin_intel.quote_sell_net(gid, q_sell)[2]
            if dest_net.raw > orig_net.raw:
                leftover_gain_raw += dest_net.raw - orig_net.raw
                leftover_base_raw += orig_net.raw
                dest_stock_offsets[gid] = q_sell

    # Step B：蒐集各貨從 A -> B 之邊際淨利線段（含 2 次乘法快篩與折點解析）
    candidate_goods = origin_intel.list_tradable_goods()
    segments_by_good: dict[str, tuple[_MarginalSpaceSegment, ...]] = {}
    unit_spaces: dict[str, Fraction] = {}
    quick_rejects = 0

    for gid in candidate_goods:
        if remaining_cargo_space <= 0:
            break
        unit_sp = resolve_good_cargo_space(
            gid,
            per_good_spaces=per_good_spaces,
            default_space=default_good_cargo_space,
        )
        max_qty_for_space = remaining_cargo_space / unit_sp
        segs, rejected = build_good_marginal_segments(
            origin_intel=origin_intel,
            dest_intel=dest_intel,
            good_id=gid,
            dest_stock_offset=dest_stock_offsets.get(gid),
            max_space_qty=max_qty_for_space,
            unit_space=unit_sp,
        )
        if rejected:
            quick_rejects += 1
        elif segs:
            segments_by_good[gid] = segs
            unit_spaces[gid] = unit_sp

    # Step C：純艙位限制下之精確水平線掃描混裝
    active_goods = tuple(sorted(segments_by_good.keys()))
    alloc_space, snapshots = _waterfill_space_trajectory(
        good_ids=active_goods,
        segments_by_good=segments_by_good,
        remaining_cargo_space=remaining_cargo_space,
    )
    chosen_qtys = _alloc_to_quantities(
        good_ids=active_goods,
        alloc_space=alloc_space,
        unit_spaces=unit_spaces,
        qty_scale=qty_scale,
    )

    # Step D：若不允許透支買貨，依現金上限沿最優邊際路徑精確縮放並分配餘額
    if not unlimited_cash and chosen_qtys:
        if available_cash.raw <= 0:
            chosen_qtys = {}
        else:
            full_cost_raw = _total_buy_cost_raw(origin_intel, chosen_qtys)
            if full_cost_raw > available_cash.raw:
                cross_idx = len(snapshots) - 1
                prev_qtys: dict[str, Quantity] = {}
                for snap_idx in range(len(snapshots) - 1):
                    qtys_next = _alloc_to_quantities(
                        good_ids=active_goods,
                        alloc_space=snapshots[snap_idx + 1],
                        unit_spaces=unit_spaces,
                        qty_scale=qty_scale,
                    )
                    cost_next = _total_buy_cost_raw(origin_intel, qtys_next)
                    if cost_next > available_cash.raw:
                        cross_idx = snap_idx
                        break
                    prev_qtys = qtys_next

                snap_lo = snapshots[cross_idx]
                snap_hi = snapshots[cross_idx + 1]
                step_max = 1
                for gid in active_goods:
                    diff_sp = snap_hi.get(gid, Fraction(0)) - snap_lo.get(
                        gid, Fraction(0)
                    )
                    if diff_sp > 0:
                        step_max += _ceil_fraction_to_int(
                            (diff_sp / unit_spaces[gid]) * Fraction(qty_scale, 1)
                        )

                best_qtys = prev_qtys
                lo = 0
                hi = step_max
                while lo <= hi:
                    mid = (lo + hi) // 2
                    t = Fraction(mid, step_max)
                    interp: dict[str, Fraction] = {}
                    for gid in active_goods:
                        s0 = snap_lo.get(gid, Fraction(0))
                        s1 = snap_hi.get(gid, Fraction(0))
                        interp[gid] = s0 + (s1 - s0) * t
                    cand_qtys = _alloc_to_quantities(
                        good_ids=active_goods,
                        alloc_space=interp,
                        unit_spaces=unit_spaces,
                        qty_scale=qty_scale,
                    )
                    if _total_buy_cost_raw(origin_intel, cand_qtys) <= available_cash.raw:
                        best_qtys = cand_qtys
                        lo = mid + 1
                    else:
                        hi = mid - 1

                # 餘下零頭現金與空艙依當前最高邊際淨利再補一次可負擔數量
                chosen_qtys = dict(best_qtys)
                used_cost_raw = _total_buy_cost_raw(origin_intel, chosen_qtys)
                rem_cash_raw = max(0, available_cash.raw - used_cost_raw)
                used_sp = sum(
                    (
                        chosen_qtys[g].to_fraction() * unit_spaces[g]
                        for g in chosen_qtys
                    ),
                    Fraction(0),
                )
                rem_sp = max(Fraction(0), remaining_cargo_space - used_sp)

                if rem_cash_raw > 0 and rem_sp > 0:
                    ranked: list[tuple[Fraction, str]] = []
                    for gid in active_goods:
                        segs = segments_by_good[gid]
                        seg_max_raw = _floor_fraction_to_int(
                            (segs[-1].x1 / unit_spaces[gid]) * Fraction(qty_scale, 1)
                        )
                        cur_raw = chosen_qtys.get(gid, Quantity.zero(qty_scale)).raw
                        if cur_raw >= seg_max_raw:
                            continue
                        marg = _current_good_marginal_per_space(
                            origin_intel=origin_intel,
                            dest_intel=dest_intel,
                            good_id=gid,
                            planned_qty=Quantity(raw=cur_raw, scale=qty_scale),
                            dest_stock_offset=dest_stock_offsets.get(gid),
                            unit_space=unit_spaces[gid],
                        )
                        if marg > 0:
                            ranked.append((-marg, gid))
                    ranked.sort()

                    for _, gid in ranked:
                        if rem_cash_raw <= 0 or rem_sp <= 0:
                            break
                        segs = segments_by_good[gid]
                        seg_max_raw = _floor_fraction_to_int(
                            (segs[-1].x1 / unit_spaces[gid]) * Fraction(qty_scale, 1)
                        )
                        cur_raw = chosen_qtys.get(gid, Quantity.zero(qty_scale)).raw
                        space_cap_raw = _floor_fraction_to_int(
                            (rem_sp / unit_spaces[gid]) * Fraction(qty_scale, 1)
                        )
                        extra_cap_raw = min(seg_max_raw - cur_raw, space_cap_raw)
                        if extra_cap_raw <= 0:
                            continue
                        prev_q = Quantity(raw=cur_raw, scale=qty_scale)
                        prev_buy = (
                            origin_intel.quote_buy_total(gid, prev_q)[2].raw
                            if cur_raw > 0
                            else 0
                        )
                        # 二分搜尋 (cur_raw, cur_raw + extra_cap_raw] 內增加支出 <= rem_cash_raw 且增量盈利之最大數量
                        max_total_raw = min(
                            origin_intel.stock_of(gid).raw, cur_raw + extra_cap_raw
                        )
                        if max_total_raw <= cur_raw:
                            continue
                        b_lo = cur_raw
                        b_hi = max_total_raw
                        while b_lo < b_hi:
                            b_mid = (b_lo + b_hi + 1) // 2
                            cand_q = Quantity(raw=b_mid, scale=qty_scale)
                            cand_buy = origin_intel.quote_buy_total(gid, cand_q)[2].raw
                            if cand_buy - prev_buy <= rem_cash_raw:
                                b_lo = b_mid
                            else:
                                b_hi = b_mid - 1
                        if b_lo > cur_raw:
                            new_q = Quantity(raw=b_lo, scale=qty_scale)
                            new_buy = origin_intel.quote_buy_total(gid, new_q)[2].raw
                            new_sell = dest_intel.quote_sell_net(
                                gid,
                                new_q,
                                stock_offset=dest_stock_offsets.get(gid),
                            )[2].raw
                            old_sell = (
                                dest_intel.quote_sell_net(
                                    gid,
                                    prev_q,
                                    stock_offset=dest_stock_offsets.get(gid),
                                )[2].raw
                                if cur_raw > 0
                                else 0
                            )
                            if (new_sell - new_buy) > (old_sell - prev_buy):
                                added_raw = b_lo - cur_raw
                                added_sp = (
                                    Quantity(raw=added_raw, scale=qty_scale).to_fraction()
                                    * unit_spaces[gid]
                                )
                                rem_cash_raw -= new_buy - prev_buy
                                rem_sp = max(Fraction(0), rem_sp - added_sp)
                                chosen_qtys[gid] = new_q

    # Step E：逐項精確雙端積分驗證真實淨利與出航門檻檢查
    verified_buys: list[tuple[str, Quantity]] = []
    new_buy_cost_raw = 0
    new_profit_raw = 0

    for gid in sorted(chosen_qtys.keys()):
        qty = chosen_qtys[gid]
        if qty.raw <= 0:
            continue
        buy_total = origin_intel.quote_buy_total(gid, qty)[2]
        sell_net = dest_intel.quote_sell_net(
            gid, qty, stock_offset=dest_stock_offsets.get(gid)
        )[2]
        good_profit = sell_net - buy_total
        if good_profit.raw > 0:
            verified_buys.append((gid, qty))
            new_buy_cost_raw += buy_total.raw
            new_profit_raw += good_profit.raw

    total_net_gain_raw = new_profit_raw + leftover_gain_raw
    total_capital_base_raw = new_buy_cost_raw + leftover_base_raw

    new_buy_cost_money = Money(raw=new_buy_cost_raw, scale=money_scale)
    new_profit_money = Money(raw=new_profit_raw, scale=money_scale)
    leftover_gain_money = Money(raw=leftover_gain_raw, scale=money_scale)
    total_net_gain_money = Money(raw=total_net_gain_raw, scale=money_scale)

    roi_ok = (
        total_capital_base_raw == 0
        or total_net_gain_money.to_fraction()
        >= Money(raw=total_capital_base_raw, scale=money_scale).to_fraction()
        * config.min_dispatch_roi
    )
    qualifies = (
        total_net_gain_raw > 0
        and total_net_gain_money.to_fraction() >= config.min_dispatch_profit
        and roi_ok
    )
    score = (
        total_net_gain_money.to_fraction() / Fraction(travel_ticks, 1)
        if qualifies
        else Fraction(0)
    )

    return PlannedTradeRoute(
        origin_port_id=origin_intel.city_id,
        destination_port_id=dest_intel.city_id,
        travel_ticks=travel_ticks,
        buy_quantities=tuple(verified_buys),
        expected_new_buy_cost=new_buy_cost_money,
        expected_new_profit=new_profit_money,
        expected_leftover_gain=leftover_gain_money,
        expected_net_profit=total_net_gain_money,
        score_per_tick=score if total_net_gain_raw > 0 else zero_money.to_fraction(),
        qualifies=qualifies,
        quick_rejects=quick_rejects,
    )


def _eval_float_knots(
    fk: tuple[tuple[float, float], ...],
    daily: float,
    stock_qty: float,
) -> float:
    if daily <= 0.0:
        return fk[-1][1]
    d = stock_qty / daily
    if d <= fk[0][0]:
        return fk[0][1]
    for idx in range(len(fk) - 1):
        xa, ya = fk[idx]
        xb, yb = fk[idx + 1]
        if xa <= d <= xb:
            return ya if xb == xa else ya + (yb - ya) * (d - xa) / (xb - xa)
    return fk[-1][1]


def _eval_float_price_at(
    intel: CityMarketIntel,
    good_id: str,
    stock_qty: float,
) -> float:
    model = intel.price_model
    if isinstance(model, FiveBandPriceModel):
        fk = model.clamped_days_knots_float(
            good_id, is_specialty=intel.is_specialty(good_id)
        )
        return _eval_float_knots(fk, intel.consumption_float(good_id), stock_qty)
    q = Quantity(
        raw=max(0, round(stock_qty * intel.qty_scale)), scale=intel.qty_scale
    )
    return float(intel.current_price(good_id, stock_override=q))


def _integrate_float_price(
    intel: CityMarketIntel,
    good_id: str,
    q_lo: float,
    q_hi: float,
) -> float:
    if q_hi <= q_lo:
        return 0.0
    model = intel.price_model
    if isinstance(model, FiveBandPriceModel):
        fk = model.clamped_days_knots_float(
            good_id, is_specialty=intel.is_specialty(good_id)
        )
        daily = intel.consumption_float(good_id)
        if daily <= 0.0:
            return fk[-1][1] * (q_hi - q_lo)
        d_lo = q_lo / daily
        d_hi = q_hi / daily
        area = 0.0
        half = 0.5
        for idx in range(len(fk) - 1):
            xa, ya = fk[idx]
            xb, yb = fk[idx + 1]
            sl = xa if xa > d_lo else d_lo
            sr = xb if xb < d_hi else d_hi
            if sr > sl:
                if xb == xa:
                    area += ya * (sr - sl)
                else:
                    slope = (yb - ya) / (xb - xa)
                    pl = ya + slope * (sl - xa)
                    pr = ya + slope * (sr - xa)
                    area += (pl + pr) * half * (sr - sl)
        last_x = fk[-1][0]
        if d_hi > last_x:
            tail_l = last_x if last_x > d_lo else d_lo
            area += fk[-1][1] * (d_hi - tail_l)
        return area * daily

    q0 = Quantity(raw=max(0, round(q_lo * intel.qty_scale)), scale=intel.qty_scale)
    q1 = Quantity(raw=max(0, round(q_hi * intel.qty_scale)), scale=intel.qty_scale)
    return float(
        model.trade_value(
            good_id,
            q0,
            q1,
            intel.consumption_of(good_id),
            is_specialty=intel.is_specialty(good_id),
        )
    )


def _max_sell_float(
    intel: CityMarketIntel,
    good_id: str,
    min_marginal_price: float,
    max_qty: float,
) -> float:
    if max_qty <= 0.0:
        return 0.0
    model = intel.price_model
    if isinstance(model, FiveBandPriceModel):
        fk = model.clamped_days_knots_float(
            good_id, is_specialty=intel.is_specialty(good_id)
        )
        daily = intel.consumption_float(good_id)
        sb = intel.stock_float(good_id)
        if daily <= 0.0:
            return max_qty if fk[-1][1] >= min_marginal_price else 0.0
        if min_marginal_price > fk[0][1]:
            return 0.0
        if min_marginal_price <= fk[-1][1]:
            return max_qty
        d_max = 0.0
        for idx in range(len(fk) - 2, -1, -1):
            xa, ya = fk[idx]
            xb, yb = fk[idx + 1]
            if yb >= min_marginal_price:
                d_max = xb
                break
            if ya >= min_marginal_price:
                d_max = xa + (xb - xa) * (ya - min_marginal_price) / (ya - yb)
                break
        return min(max_qty, max(0.0, d_max * daily - sb))

    q_sell = max_sell_qty_for_intel(
        intel=intel,
        good_id=good_id,
        min_marginal_price=Fraction(min_marginal_price),
        max_qty=Quantity(raw=round(max_qty * intel.qty_scale), scale=intel.qty_scale),
    )
    return q_sell.raw / intel.qty_scale


def _fast_screen_route_float(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    remaining_cargo_space: float,
    available_cash_float: float,
    unlimited_cash: bool,
    per_good_spaces_float: Mapping[str, float] | None,
    default_space_float: float,
    leftover_goods: Mapping[str, tuple[Quantity, Fraction, CargoLotAge]] | None,
    config: TraderAIConfig,
) -> tuple[float, int]:
    """以純浮點折線解析與水準線掃描快速預篩單條航線預期淨利潤，回傳 `(淨利潤估值, 快篩跳過數)`。"""
    k_a = origin_intel._k_buy_float  # noqa: SLF001
    k_b = dest_intel._k_sell_float  # noqa: SLF001
    k_sell_a = origin_intel._k_sell_float  # noqa: SLF001

    leftover_gain = 0.0
    leftover_base = 0.0
    dest_offsets: dict[str, float] = {}

    if leftover_goods and k_b > 0.0:
        step_f = float(config.hop_discount_step)
        min_ratio_f = float(config.min_discount_floor_ratio)
        for gid in sorted(leftover_goods.keys()):
            qty_l, avg_cost, age = leftover_goods[gid]
            if qty_l.raw <= 0:
                continue
            qty_f = qty_l.raw / origin_intel.qty_scale
            next_hops = age.hops_held + 1
            floor_ratio = max(min_ratio_f, 1.0 - max(0, next_hops - 1) * step_f)
            min_net = float(avg_cost) * floor_ratio
            q_sell = _max_sell_float(dest_intel, gid, min_net / k_b, qty_f)
            if q_sell <= 0.0:
                continue
            sb = dest_intel.stock_float(gid)
            sa = origin_intel.stock_float(gid)
            dest_net = k_b * _integrate_float_price(dest_intel, gid, sb, sb + q_sell)
            if dest_net < q_sell * min_net:
                continue
            orig_net = k_sell_a * _integrate_float_price(
                origin_intel, gid, sa, sa + q_sell
            )
            if dest_net > orig_net:
                leftover_gain += dest_net - orig_net
                leftover_base += orig_net
                dest_offsets[gid] = q_sell

    # `(x0, x1, y0, y1)` 線段在貨艙空間域上的集合
    segs_by_good: dict[str, list[tuple[float, float, float, float]]] = {}
    unit_spaces: dict[str, float] = {}
    quick_rejects = 0

    model_a = origin_intel.price_model
    model_b = dest_intel.price_model
    both_five_band = isinstance(model_a, FiveBandPriceModel) and isinstance(
        model_b, FiveBandPriceModel
    )

    if remaining_cargo_space > 0.0 and (unlimited_cash or available_cash_float > 0.0):
        for gid in origin_intel.list_tradable_goods():
            sa = origin_intel.stock_float(gid)
            if sa <= 0.0:
                continue
            unit_sp = (
                per_good_spaces_float.get(gid, default_space_float)
                if per_good_spaces_float
                else default_space_float
            )
            p_a = origin_intel.spot_price_float(gid)
            sb = dest_intel.stock_float(gid)
            offset = dest_offsets.get(gid, 0.0)
            sb_eff = sb + offset
            p_b = (
                dest_intel.spot_price_float(gid)
                if offset == 0.0
                else _eval_float_price_at(dest_intel, gid, sb_eff)
            )
            if k_b <= 0.0 or p_b * k_b <= p_a * k_a:
                quick_rejects += 1
                continue

            q_cap = min(sa, remaining_cargo_space / unit_sp)
            if q_cap <= 0.0:
                continue

            good_segs: list[tuple[float, float, float, float]] = []
            if both_five_band:
                assert isinstance(model_a, FiveBandPriceModel)
                assert isinstance(model_b, FiveBandPriceModel)
                fk_a = model_a.clamped_days_knots_float(
                    gid, is_specialty=origin_intel.is_specialty(gid)
                )
                fk_b = model_b.clamped_days_knots_float(
                    gid, is_specialty=dest_intel.is_specialty(gid)
                )
                da = origin_intel.consumption_float(gid)
                db = dest_intel.consumption_float(gid)

                pts_set: set[float] = {0.0, q_cap}
                if da > 0.0:
                    for dk, _ in fk_a:
                        qp = sa - dk * da
                        if 0.0 < qp < q_cap:
                            pts_set.add(qp)
                if db > 0.0:
                    for dk, _ in fk_b:
                        qp = dk * db - sb_eff
                        if 0.0 < qp < q_cap:
                            pts_set.add(qp)
                pts = sorted(pts_set)

                qa = pts[0]
                ma = k_b * _eval_float_knots(fk_b, db, sb_eff + qa) - k_a * _eval_float_knots(
                    fk_a, da, sa - qa
                )
                for idx in range(len(pts) - 1):
                    if ma <= 0.0:
                        break
                    qb = pts[idx + 1]
                    mb = k_b * _eval_float_knots(
                        fk_b, db, sb_eff + qb
                    ) - k_a * _eval_float_knots(fk_a, da, sa - qb)
                    if mb >= 0.0:
                        good_segs.append(
                            (qa * unit_sp, qb * unit_sp, ma / unit_sp, mb / unit_sp)
                        )
                        if mb == 0.0:
                            break
                        qa = qb
                        ma = mb
                    else:
                        denom = ma - mb
                        q_star = qa + (qb - qa) * ma / denom if denom > 0.0 else qa
                        if q_star > qa:
                            good_segs.append(
                                (qa * unit_sp, q_star * unit_sp, ma / unit_sp, 0.0)
                            )
                        break
            else:
                m0 = k_b * p_b - k_a * p_a
                if m0 > 0.0:
                    good_segs.append(
                        (0.0, q_cap * unit_sp, m0 / unit_sp, 0.0)
                    )

            if good_segs:
                segs_by_good[gid] = good_segs
                unit_spaces[gid] = unit_sp

    # 水平線掃描（Float Waterfill）與預算估算
    alloc_qty: dict[str, float] = {}
    new_buy_cost = 0.0
    new_profit = 0.0

    if segs_by_good:
        gids = sorted(segs_by_good.keys())
        alloc_sp: dict[str, float] = {g: 0.0 for g in gids}
        snapshots: list[dict[str, float]] = [dict(alloc_sp)]
        hset: set[float] = set()
        for seg_list in segs_by_good.values():
            for _, _, y0, y1 in seg_list:
                hset.add(y0)
                hset.add(y1)
        heights = sorted(hset, reverse=True)
        rem = remaining_cargo_space

        for idx, hy in enumerate(heights):
            if rem <= 0.0:
                break
            for g in gids:
                for x0, x1, y0, y1 in segs_by_good[g]:
                    if y0 == hy and y1 == hy and alloc_sp[g] <= x1 and rem > 0.0:
                        sx = alloc_sp[g] if alloc_sp[g] > x0 else x0
                        step = min(x1 - sx, rem)
                        if step > 0.0:
                            alloc_sp[g] = sx + step
                            rem -= step
                            snapshots.append(dict(alloc_sp))
                if rem <= 0.0:
                    break
            if rem <= 0.0 or idx == len(heights) - 1:
                break
            ny = heights[idx + 1]
            dy = hy - ny
            if dy <= 0.0:
                continue
            slopes: list[tuple[str, float]] = []
            tot_s = 0.0
            for g in gids:
                for x0, x1, y0, y1 in segs_by_good[g]:
                    if y0 > y1 and y0 >= hy and y1 <= ny:
                        s = (x1 - x0) / (y0 - y1)
                        if s > 0.0:
                            slopes.append((g, s))
                            tot_s += s
                        break
            if tot_s <= 0.0:
                continue
            need = dy * tot_s
            if need <= rem:
                for g, s in slopes:
                    alloc_sp[g] += dy * s
                rem -= need
                snapshots.append(dict(alloc_sp))
            else:
                ady = rem / tot_s
                for g, s in slopes:
                    alloc_sp[g] += ady * s
                rem = 0.0
                snapshots.append(dict(alloc_sp))
                break

        def _snap_buy_cost(sp_map: Mapping[str, float]) -> float:
            cost = 0.0
            for g, sp in sp_map.items():
                if sp > 0.0:
                    q = sp / unit_spaces[g]
                    sa = origin_intel.stock_float(g)
                    cost += k_a * _integrate_float_price(origin_intel, g, sa - q, sa)
            return cost

        chosen_sp: Mapping[str, float] = alloc_sp
        if not unlimited_cash:
            full_c = _snap_buy_cost(alloc_sp)
            if full_c > available_cash_float and full_c > 0.0:
                lo_s = snapshots[0]
                hi_s = snapshots[-1]
                lo_c = 0.0
                hi_c = full_c
                for s_idx in range(len(snapshots) - 1):
                    c_nxt = _snap_buy_cost(snapshots[s_idx + 1])
                    if c_nxt > available_cash_float:
                        lo_s = snapshots[s_idx]
                        hi_s = snapshots[s_idx + 1]
                        hi_c = c_nxt
                        break
                    lo_c = c_nxt
                denom = hi_c - lo_c
                t = (
                    max(0.0, min(1.0, (available_cash_float - lo_c) / denom))
                    if denom > 0.0
                    else 0.0
                )
                chosen_sp = {
                    g: lo_s.get(g, 0.0) + (hi_s.get(g, 0.0) - lo_s.get(g, 0.0)) * t
                    for g in gids
                }

        for g in gids:
            sp = chosen_sp.get(g, 0.0)
            if sp > 0.0:
                q = sp / unit_spaces[g]
                sa = origin_intel.stock_float(g)
                sb_eff = dest_intel.stock_float(g) + dest_offsets.get(g, 0.0)
                bc = k_a * _integrate_float_price(origin_intel, g, sa - q, sa)
                sr = k_b * _integrate_float_price(dest_intel, g, sb_eff, sb_eff + q)
                gp = sr - bc
                if gp > 0.0:
                    alloc_qty[g] = q
                    new_buy_cost += bc
                    new_profit += gp

    total_net = new_profit + leftover_gain
    total_cap = new_buy_cost + leftover_base
    if total_net <= 0.0:
        return (0.0, quick_rejects)
    if total_net < float(config.min_dispatch_profit):
        return (0.0, quick_rejects)
    if total_cap > 0.0 and total_net < total_cap * float(config.min_dispatch_roi):
        return (0.0, quick_rejects)
    return (total_net, quick_rejects)


class TrampTraderAI:
    """跨城散商船隊自動決策引擎（實作 world.TraderPortHandler 介面）。"""

    def __init__(
        self,
        *,
        config: TraderAIConfig,
        intel_provider: MarketIntelProvider | None = None,
    ) -> None:
        self._config = config
        self._intel_provider: MarketIntelProvider = (
            intel_provider
            if intel_provider is not None
            else RealtimeMarketIntelProvider()
        )
        self._last_arrival_processed_tick: dict[str, int] = {}
        self._idle_next_check_tick: dict[str, int] = {}
        self._forced_liquidation_goods: dict[str, set[str]] = {}
        self._initial_stagger_initialized: bool = False
        self._initial_start_tick: dict[str, int] = {}

        self._decision_evaluations = 0
        self._idle_cooldown_skips = 0
        self._quick_reject_skips = 0
        self._trade_dispatches = 0
        self._reposition_dispatches = 0
        self._stop_loss_local_liquidations = 0
        self._stop_loss_relocation_dispatches = 0

    @property
    def config(self) -> TraderAIConfig:
        return self._config

    @property
    def intel_provider(self) -> MarketIntelProvider:
        return self._intel_provider

    @property
    def telemetry(self) -> TraderAITelemetry:
        return TraderAITelemetry(
            decision_evaluations=self._decision_evaluations,
            idle_cooldown_skips=self._idle_cooldown_skips,
            quick_reject_skips=self._quick_reject_skips,
            trade_dispatches=self._trade_dispatches,
            reposition_dispatches=self._reposition_dispatches,
            stop_loss_local_liquidations=self._stop_loss_local_liquidations,
            stop_loss_relocation_dispatches=self._stop_loss_relocation_dispatches,
        )

    def _ensure_initial_stagger_schedule(
        self, world: MultiCityWorld, current_tick: int
    ) -> None:
        if self._initial_stagger_initialized:
            return
        self._initial_stagger_initialized = True
        max_ticks = self._config.initial_stagger_max_ticks
        if max_ticks <= 1:
            return
        rng = random.Random(self._config.initial_stagger_seed)
        by_port: dict[str, list[Fleet]] = {}
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            if fl.current_port_id is None:
                continue
            by_port.setdefault(fl.current_port_id, []).append(fl)
        for pid in sorted(by_port.keys()):
            pool = list(range(max_ticks))
            rng.shuffle(pool)
            for idx, fl in enumerate(by_port[pid]):
                if idx > 0 and idx % max_ticks == 0:
                    rng.shuffle(pool)
                self._initial_start_tick[fl.fleet_id] = (
                    current_tick + pool[idx % max_ticks]
                )

    def _has_profitable_export_from_port(
        self,
        *,
        world: MultiCityWorld,
        port_id: str,
        good_id: str,
        all_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        local_intel = all_intel[port_id]
        local_buy_gross = (
            local_intel.spot_price_float(good_id) * local_intel._k_buy_float
        )
        if local_buy_gross <= 0.0:
            return False
        for dest_id, dest_intel in all_intel.items():
            if dest_id == port_id or dest_intel.consumption_float(good_id) <= 0.0:
                continue
            try:
                world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            if (
                dest_intel.spot_price_float(good_id) * dest_intel._k_sell_float
                > local_buy_gross
            ):
                return True
        return False

    def _is_cargo_overdue(self, age: CargoLotAge, current_tick: int) -> bool:
        return (
            age.hops_held >= self._config.max_cargo_hops
            or (current_tick - age.first_loaded_tick)
            >= self._config.max_cargo_hold_ticks
        )

    def _leftover_snapshot(
        self, fleet: Fleet
    ) -> dict[str, tuple[Quantity, Fraction, CargoLotAge]]:
        result: dict[str, tuple[Quantity, Fraction, CargoLotAge]] = {}
        for gid in fleet.cargo_hold.list_active_goods():
            qty = fleet.cargo_hold.quantity_of(gid)
            avg_cost = fleet.cargo_hold.avg_unit_cost_of(gid)
            age = fleet.cargo_hold.lot_age_of(gid)
            if qty.raw > 0 and age is not None:
                result[gid] = (qty, avg_cost, age)
        return result

    def _find_best_outbound_plan(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        all_intel: Mapping[str, CityMarketIntel],
    ) -> PlannedTradeRoute | None:
        origin_intel = all_intel[port_id]
        remaining_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        leftovers = self._leftover_snapshot(fleet)
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)

        reachable: list[tuple[str, int]] = []
        for dest_id in world.list_city_ids():
            if dest_id == port_id:
                continue
            try:
                sea_route: SeaRoute = world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            travel_ticks = compute_voyage_ticks(
                sea_route.total_distance_cells,
                fleet.speed_cells_per_tick,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            reachable.append((dest_id, travel_ticks))

        if not reachable:
            return None

        shortlisted: list[tuple[str, int]]
        count_quick_rejects_during_exact: bool
        if len(reachable) <= EXACT_SHORTLIST_SIZE:
            shortlisted = reachable
            count_quick_rejects_during_exact = True
        else:
            rem_f = float(remaining_space)
            cash_f = float(available_cash.to_fraction())
            per_good_f = (
                {k: float(v) for k, v in world.config.per_good_cargo_spaces.items()}
                if world.config.per_good_cargo_spaces
                else None
            )
            def_sp_f = float(world.config.default_good_cargo_space)

            scored: list[tuple[float, int, str, int]] = []
            for dest_id, travel_ticks in reachable:
                est_net, qr = _fast_screen_route_float(
                    origin_intel=origin_intel,
                    dest_intel=all_intel[dest_id],
                    remaining_cargo_space=rem_f,
                    available_cash_float=cash_f,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_float=per_good_f,
                    default_space_float=def_sp_f,
                    leftover_goods=leftovers,
                    config=self._config,
                )
                self._quick_reject_skips += qr
                if est_net > 0.0:
                    scored.append(
                        (-(est_net / travel_ticks), travel_ticks, dest_id, travel_ticks)
                    )
            if not scored:
                return None
            scored.sort()
            shortlisted = [
                (dest_id, travel_ticks)
                for _, _, dest_id, travel_ticks in scored[:EXACT_SHORTLIST_SIZE]
            ]
            count_quick_rejects_during_exact = False

        best_plan: PlannedTradeRoute | None = None
        for dest_id, travel_ticks in shortlisted:
            plan = plan_trade_route(
                origin_intel=origin_intel,
                dest_intel=all_intel[dest_id],
                travel_ticks=travel_ticks,
                remaining_cargo_space=remaining_space,
                available_cash=available_cash,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=leftovers,
                config=self._config,
            )
            if count_quick_rejects_during_exact:
                self._quick_reject_skips += plan.quick_rejects
            if not plan.qualifies:
                continue
            if best_plan is None or (
                plan.score_per_tick,
                plan.expected_net_profit.raw,
                -plan.travel_ticks,
            ) > (
                best_plan.score_per_tick,
                best_plan.expected_net_profit.raw,
                -best_plan.travel_ticks,
            ):
                best_plan = plan
        return best_plan

    def _execute_outbound_plan(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        plan: PlannedTradeRoute,
    ) -> bool:
        market = world.get_city(port_id).market
        unlimited_cash = world.ledger.trader_allow_negative_buy
        qty_scale = world.config.qty_scale

        bought_any = False
        for gid, planned_qty in plan.buy_quantities:
            if planned_qty.raw <= 0:
                continue
            stock_avail_raw = market.max_buyable_quantity(gid).raw
            rem_sp = fleet.remaining_cargo_space(
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_space=world.config.default_good_cargo_space,
            )
            unit_sp = resolve_good_cargo_space(
                gid,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_space=world.config.default_good_cargo_space,
            )
            space_avail_raw = _floor_fraction_to_int(
                (rem_sp / unit_sp) * Fraction(qty_scale, 1)
            )
            buy_raw = min(planned_qty.raw, stock_avail_raw, space_avail_raw)
            if buy_raw <= 0:
                continue
            buy_qty = Quantity(raw=buy_raw, scale=qty_scale)
            if not unlimited_cash:
                # 依即時餘額防守性上限夾制，確保不拋出餘額不足例外
                intel_live = CityMarketIntel(
                    city_id=port_id,
                    qty_scale=qty_scale,
                    money_scale=world.config.money_scale,
                    trade_tax_rate=market.trade_tax_rate,
                    price_model=market._price_model,  # noqa: SLF001
                    daily_consumption=market.daily_consumption,
                    specialty_goods=frozenset(
                        {gid} if market.is_specialty(gid) else ()
                    ),
                    stocks_by_good={gid: market.max_buyable_quantity(gid)},
                    observed_tick=current_tick,
                )
                buy_qty = max_affordable_buy_qty_for_intel(
                    intel=intel_live,
                    good_id=gid,
                    max_qty=buy_qty,
                    available_balance=world.ledger.balance_of(fleet.owner_account),
                )
            if buy_qty.raw <= 0:
                continue
            fleet_buy_from_market(
                fleet=fleet,
                market=market,
                round_index=world.active_round_index,
                current_tick=current_tick,
                good_id=gid,
                quantity=buy_qty,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
            )
            bought_any = True

        # 防護：若非延遲餘貨計劃且實際一單位都沒買成且空艙，不空航誤出發
        if (
            plan.buy_quantities
            and not bought_any
            and not fleet.cargo_hold.list_active_goods()
        ):
            return False

        self._idle_next_check_tick.pop(fleet.fleet_id, None)
        self._trade_dispatches += 1
        world.fleet_registry.depart_fleet(
            fleet_id=fleet.fleet_id,
            destination_port_id=plan.destination_port_id,
            sea_chart=world.sea_chart,
            current_tick=current_tick,
            port_min_stay_ticks=world.config.port_min_stay_ticks,
            min_voyage_ticks=world.config.min_voyage_ticks,
        )
        return True

    def _execute_stop_loss(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        target_goods: tuple[str, ...],
        all_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        """執行 7A 強制斬倉；若須離港前往更高價有需求港清倉並已觸發離港（或待命等停泊）則回傳 True。"""
        local_market = world.get_city(port_id).market
        local_intel = all_intel[port_id]

        liquidate_locally: list[str] = []
        off_port_local_nets: dict[str, Money] = {}

        for gid in target_goods:
            qty = fleet.cargo_hold.quantity_of(gid)
            if qty.raw <= 0:
                continue
            if local_intel.consumption_of(gid) > 0:
                liquidate_locally.append(gid)
                continue

            local_net = local_intel.quote_sell_net(gid, qty)[2]
            found_better_demand_port = False
            for dest_id in world.list_city_ids():
                if dest_id == port_id:
                    continue
                dest_intel = all_intel[dest_id]
                if dest_intel.consumption_of(gid) <= 0:
                    continue
                try:
                    world.sea_chart.shortest_route(port_id, dest_id)
                except RouteNotFoundError:
                    continue
                dest_net = dest_intel.quote_sell_net(gid, qty)[2]
                if dest_net.raw > local_net.raw:
                    found_better_demand_port = True
                    break

            if found_better_demand_port:
                off_port_local_nets[gid] = local_net
            else:
                liquidate_locally.append(gid)

        for gid in liquidate_locally:
            rem_qty = fleet.cargo_hold.quantity_of(gid)
            if rem_qty.raw > 0:
                fleet_sell_to_market(
                    fleet=fleet,
                    market=local_market,
                    round_index=world.active_round_index,
                    good_id=gid,
                    quantity=rem_qty,
                )
                self._stop_loss_local_liquidations += 1

        if not off_port_local_nets:
            return False

        stay_elapsed = current_tick - fleet.arrived_tick
        if stay_elapsed < world.config.port_min_stay_ticks:
            return True

        best_dest: str | None = None
        best_key: tuple[int, int] | None = None
        for dest_id in world.list_city_ids():
            if dest_id == port_id:
                continue
            dest_intel = all_intel[dest_id]
            try:
                route = world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            travel_ticks = compute_voyage_ticks(
                route.total_distance_cells,
                fleet.speed_cells_per_tick,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            has_better_good = False
            total_gain_raw = 0
            for gid, local_net in off_port_local_nets.items():
                qty = fleet.cargo_hold.quantity_of(gid)
                dest_net = dest_intel.quote_sell_net(gid, qty)[2]
                total_gain_raw += dest_net.raw - local_net.raw
                if dest_intel.consumption_of(gid) > 0 and dest_net.raw > local_net.raw:
                    has_better_good = True
            if not has_better_good or total_gain_raw <= 0:
                continue
            cand_key = (total_gain_raw, -travel_ticks)
            if best_dest is None or best_key is None or cand_key > best_key:
                best_dest = dest_id
                best_key = cand_key

        if best_dest is None:
            for gid in sorted(off_port_local_nets.keys()):
                rem_qty = fleet.cargo_hold.quantity_of(gid)
                if rem_qty.raw > 0:
                    fleet_sell_to_market(
                        fleet=fleet,
                        market=local_market,
                        round_index=world.active_round_index,
                        good_id=gid,
                        quantity=rem_qty,
                    )
                    self._stop_loss_local_liquidations += 1
            return False

        self._idle_next_check_tick.pop(fleet.fleet_id, None)
        self._forced_liquidation_goods[fleet.fleet_id] = set(
            off_port_local_nets.keys()
        )
        self._stop_loss_relocation_dispatches += 1
        world.fleet_registry.depart_fleet(
            fleet_id=fleet.fleet_id,
            destination_port_id=best_dest,
            sea_chart=world.sea_chart,
            current_tick=current_tick,
            port_min_stay_ticks=world.config.port_min_stay_ticks,
            min_voyage_ticks=world.config.min_voyage_ticks,
        )
        return True

    def handle_docked_trader_fleet(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> None:
        if fleet.owner_account.account_type is not AccountType.TRADER:
            raise FleetOwnershipError(
                f"TrampTraderAI only handles TRADER fleets, got {fleet.owner_account}"
            )
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id != port_id:
            return

        fid = fleet.fleet_id
        if not self._initial_stagger_initialized:
            self._ensure_initial_stagger_schedule(world, current_tick)
        start_tick = self._initial_start_tick.get(fid)
        if start_tick is not None and current_tick < start_tick:
            return

        local_market = world.get_city(port_id).market
        all_intel: dict[str, CityMarketIntel] | None = None
        local_intel_dirty = False

        # === Step 1：到港處理（每次靠港僅執行一次）：強制斬倉來貨清倉 ＋ 7A 漸進讓價保本先賣 ===
        if self._last_arrival_processed_tick.get(fid) != fleet.arrived_tick:
            self._last_arrival_processed_tick[fid] = fleet.arrived_tick
            self._idle_next_check_tick.pop(fid, None)

            forced_set = self._forced_liquidation_goods.pop(fid, set())
            for gid in sorted(forced_set):
                qty = fleet.cargo_hold.quantity_of(gid)
                if qty.raw > 0:
                    fleet_sell_to_market(
                        fleet=fleet,
                        market=local_market,
                        round_index=world.active_round_index,
                        good_id=gid,
                        quantity=qty,
                    )
                    self._stop_loss_local_liquidations += 1
                    local_intel_dirty = True

            for gid in fleet.cargo_hold.list_active_goods():
                age = fleet.cargo_hold.lot_age_of(gid)
                qty_held = fleet.cargo_hold.quantity_of(gid)
                if age is None or qty_held.raw <= 0:
                    continue
                if age.hops_held == 0 or self._is_cargo_overdue(age, current_tick):
                    continue

                discount = (
                    Fraction(max(0, age.hops_held - 1), 1)
                    * self._config.hop_discount_step
                )
                floor_ratio = max(
                    self._config.min_discount_floor_ratio,
                    Fraction(1, 1) - discount,
                )
                if floor_ratio < Fraction(1, 1):
                    if all_intel is None:
                        all_intel = self._intel_provider.get_all_city_intel(
                            world,
                            observer_port_id=port_id,
                            current_tick=current_tick,
                        )
                        local_intel_dirty = False
                    elif local_intel_dirty:
                        all_intel[port_id] = self._intel_provider.get_city_intel(
                            world,
                            port_id,
                            observer_port_id=port_id,
                            current_tick=current_tick,
                        )
                        local_intel_dirty = False
                    if self._has_profitable_export_from_port(
                        world=world,
                        port_id=port_id,
                        good_id=gid,
                        all_intel=all_intel,
                    ):
                        floor_ratio = Fraction(1, 1)

                min_net_unit_price = (
                    fleet.cargo_hold.avg_unit_cost_of(gid) * floor_ratio
                )
                if local_market.trade_tax_rate >= Fraction(1, 1):
                    continue
                min_mkt_price = min_net_unit_price / (
                    Fraction(1, 1) - local_market.trade_tax_rate
                )
                sell_qty = max_sell_qty_within_price_limit(
                    market=local_market,
                    good_id=gid,
                    min_marginal_price=min_mkt_price,
                    max_qty=qty_held,
                )
                if sell_qty.raw > 0:
                    quote = local_market.quote_sell(gid, sell_qty)
                    if (
                        quote.counterparty_net_cash_delta.to_fraction()
                        >= sell_qty.to_fraction() * min_net_unit_price
                    ):
                        fleet_sell_to_market(
                            fleet=fleet,
                            market=local_market,
                            round_index=world.active_round_index,
                            good_id=gid,
                            quantity=sell_qty,
                        )
                        local_intel_dirty = True

        # === Step 2：7A 強制斬倉條件（1）超過最大跳港次數或最長持有 tick 數 ===
        overdue_goods = tuple(
            gid
            for gid in fleet.cargo_hold.list_active_goods()
            if (age := fleet.cargo_hold.lot_age_of(gid)) is not None
            and self._is_cargo_overdue(age, current_tick)
        )
        if overdue_goods:
            if all_intel is None:
                all_intel = self._intel_provider.get_all_city_intel(
                    world,
                    observer_port_id=port_id,
                    current_tick=current_tick,
                )
                local_intel_dirty = False
            elif local_intel_dirty:
                all_intel[port_id] = self._intel_provider.get_city_intel(
                    world,
                    port_id,
                    observer_port_id=port_id,
                    current_tick=current_tick,
                )
                local_intel_dirty = False
            relocated_or_waiting = self._execute_stop_loss(
                world=world,
                fleet=fleet,
                port_id=port_id,
                current_tick=current_tick,
                target_goods=overdue_goods,
                all_intel=all_intel,
            )
            if relocated_or_waiting:
                return
            local_intel_dirty = True

        # === Step 3：靠港最低停泊檢查 ＋ 空船待機冷卻閘門（減重 #4） ===
        if current_tick - fleet.arrived_tick < world.config.port_min_stay_ticks:
            return
        if (
            not fleet.cargo_hold.list_active_goods()
            and self._idle_next_check_tick.get(fid, -1) > current_tick
        ):
            self._idle_cooldown_skips += 1
            return

        # === Step 4：直接從目前港口出發之最佳混裝航線評估 ===
        self._decision_evaluations += 1
        if all_intel is None:
            all_intel = self._intel_provider.get_all_city_intel(
                world,
                observer_port_id=port_id,
                current_tick=current_tick,
            )
        elif local_intel_dirty:
            all_intel[port_id] = self._intel_provider.get_city_intel(
                world,
                port_id,
                observer_port_id=port_id,
                current_tick=current_tick,
            )

        best_plan = self._find_best_outbound_plan(
            world=world,
            fleet=fleet,
            port_id=port_id,
            all_intel=all_intel,
        )
        if best_plan is not None and self._execute_outbound_plan(
            world=world,
            fleet=fleet,
            port_id=port_id,
            current_tick=current_tick,
            plan=best_plan,
        ):
            return

        # === Step 5：7A 強制斬倉條件（2）剩貨佔艙導致找不到任何可行航線（防僵屍船卡死） ===
        remaining_goods = fleet.cargo_hold.list_active_goods()
        if remaining_goods:
            relocated_or_waiting = self._execute_stop_loss(
                world=world,
                fleet=fleet,
                port_id=port_id,
                current_tick=current_tick,
                target_goods=remaining_goods,
                all_intel=all_intel,
            )
            if relocated_or_waiting:
                return

            # 就地清倉後更新本地情報，立即嘗試一次空船直發或接續空船調度
            all_intel[port_id] = self._intel_provider.get_city_intel(
                world,
                port_id,
                observer_port_id=port_id,
                current_tick=current_tick,
            )
            best_after_clear = self._find_best_outbound_plan(
                world=world,
                fleet=fleet,
                port_id=port_id,
                all_intel=all_intel,
            )
            if best_after_clear is not None and self._execute_outbound_plan(
                world=world,
                fleet=fleet,
                port_id=port_id,
                current_tick=current_tick,
                plan=best_after_clear,
            ):
                return

        # === Step 6：7B 空船調度 (H -> X -> Y) 或進入待機冷卻 ===
        if not fleet.cargo_hold.list_active_goods():
            total_capacity = fleet.total_cargo_capacity
            unlimited_cash = world.ledger.trader_allow_negative_buy
            available_cash = world.ledger.balance_of(fleet.owner_account)
            city_ids = world.list_city_ids()

            repo_pairs: list[tuple[str, int, str, int]] = []
            for x_id in city_ids:
                if x_id == port_id:
                    continue
                try:
                    route_hx = world.sea_chart.shortest_route(port_id, x_id)
                except RouteNotFoundError:
                    continue
                t_hx = compute_voyage_ticks(
                    route_hx.total_distance_cells,
                    fleet.speed_cells_per_tick,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
                for y_id in city_ids:
                    if y_id == x_id:
                        continue
                    try:
                        route_xy = world.sea_chart.shortest_route(x_id, y_id)
                    except RouteNotFoundError:
                        continue
                    t_xy = compute_voyage_ticks(
                        route_xy.total_distance_cells,
                        fleet.speed_cells_per_tick,
                        min_voyage_ticks=world.config.min_voyage_ticks,
                    )
                    repo_pairs.append((x_id, t_hx, y_id, t_xy))

            shortlisted_repo: list[tuple[str, int, str, int]]
            count_qr_in_exact: bool
            if len(repo_pairs) <= EXACT_SHORTLIST_SIZE:
                shortlisted_repo = repo_pairs
                count_qr_in_exact = True
            else:
                cap_f = float(total_capacity)
                cash_f = float(available_cash.to_fraction())
                per_good_f = (
                    {k: float(v) for k, v in world.config.per_good_cargo_spaces.items()}
                    if world.config.per_good_cargo_spaces
                    else None
                )
                def_sp_f = float(world.config.default_good_cargo_space)
                scored_repo: list[tuple[float, int, str, int, str, int]] = []
                for x_id, t_hx, y_id, t_xy in repo_pairs:
                    est_net, qr = _fast_screen_route_float(
                        origin_intel=all_intel[x_id],
                        dest_intel=all_intel[y_id],
                        remaining_cargo_space=cap_f,
                        available_cash_float=cash_f,
                        unlimited_cash=unlimited_cash,
                        per_good_spaces_float=per_good_f,
                        default_space_float=def_sp_f,
                        leftover_goods=None,
                        config=self._config,
                    )
                    self._quick_reject_skips += qr
                    if est_net > 0.0:
                        tot_t = t_hx + t_xy
                        scored_repo.append(
                            (-(est_net / tot_t), tot_t, x_id, t_hx, y_id, t_xy)
                        )
                scored_repo.sort()
                shortlisted_repo = [
                    (x_id, t_hx, y_id, t_xy)
                    for _, _, x_id, t_hx, y_id, t_xy in scored_repo[:EXACT_SHORTLIST_SIZE]
                ]
                count_qr_in_exact = False

            best_repo_x: str | None = None
            best_repo_key: tuple[Fraction, int, int] | None = None
            for x_id, t_hx, y_id, t_xy in shortlisted_repo:
                plan_xy = plan_trade_route(
                    origin_intel=all_intel[x_id],
                    dest_intel=all_intel[y_id],
                    travel_ticks=t_xy,
                    remaining_cargo_space=total_capacity,
                    available_cash=available_cash,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces=world.config.per_good_cargo_spaces,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                    leftover_goods=None,
                    config=self._config,
                )
                if count_qr_in_exact:
                    self._quick_reject_skips += plan_xy.quick_rejects
                if not plan_xy.qualifies:
                    continue
                total_ticks = t_hx + t_xy
                repo_score = plan_xy.expected_net_profit.to_fraction() / Fraction(
                    total_ticks, 1
                )
                cand_key = (
                    repo_score,
                    plan_xy.expected_net_profit.raw,
                    -total_ticks,
                )
                if (
                    best_repo_x is None
                    or best_repo_key is None
                    or cand_key > best_repo_key
                ):
                    best_repo_x = x_id
                    best_repo_key = cand_key

            if best_repo_x is not None:
                self._idle_next_check_tick.pop(fid, None)
                self._reposition_dispatches += 1
                world.fleet_registry.depart_fleet(
                    fleet_id=fid,
                    destination_port_id=best_repo_x,
                    sea_chart=world.sea_chart,
                    current_tick=current_tick,
                    port_min_stay_ticks=world.config.port_min_stay_ticks,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
                return

        self._idle_next_check_tick[fid] = (
            current_tick + self._config.idle_recheck_ticks
        )
