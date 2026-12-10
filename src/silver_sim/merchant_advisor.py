"""高級商人跨城情報過濾、產地×銷地交叉判讀與四象限統一決策顧問。

設計理念（對應玩家／多城決策者／港口市長通用大腦）：
1. 情報過濾紀律：僅讀取自家碼頭帳本＋新鮮外部港口快照（同港只認最新，逾期作廢）。
2. 產地 × 銷地交叉比對：區分「真缺產能」、「缺船卡運」、「全區過剩」與「上游斷血」。
3. 完全可獨立擴展：沒有外港快照（孤立港）照樣可運作，有數港或多城快照即自動校準。
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from enum import Enum
from fractions import Fraction

from silver_sim.pricing import PriceBand
from silver_sim.trader_ai import CityMarketIntel


class MarketQuadrant(str, Enum):
    """高級商人對單城單貨所處市況之統一四象限判定（含平穩觀望區）。"""

    TRUE_TIGHT = "true_tight"
    SHIPPING_BOTTLENECK = "shipping_bottleneck"
    TRUE_GLUT = "true_glut"
    INPUT_DISTRESS = "input_distress"
    EQUILIBRIUM = "equilibrium"


@dataclass(frozen=True)
class MerchantAdvisorConfig:
    """高級商人判讀參數（全由外部集中設定傳入，零 magic number）。"""

    high_price_ratio_of_base: Fraction
    hot_shortage_price_ratio_of_base: Fraction
    local_shortage_band_day_ratio: Fraction
    local_tight_stock_days: Fraction
    export_local_max_stock_days: Fraction
    external_shortage_port_ratio: Fraction
    external_producer_glut_port_ratio: Fraction
    external_priority_bonus_weight: Fraction
    mothball_extreme_glut_stock_days: Fraction
    intel_max_age_days: int
    min_external_consumer_ports: int = 1
    min_external_producer_ports: int = 1

    def __post_init__(self) -> None:
        if self.high_price_ratio_of_base < 1:
            raise ValueError("high_price_ratio_of_base must be >= 1")
        if self.hot_shortage_price_ratio_of_base < 1:
            raise ValueError("hot_shortage_price_ratio_of_base must be >= 1")
        if not (0 < self.local_shortage_band_day_ratio <= 1):
            raise ValueError("local_shortage_band_day_ratio must be in (0, 1]")
        if self.local_tight_stock_days < 0 or self.export_local_max_stock_days < 0:
            raise ValueError("stock day thresholds must be >= 0")
        if not (0 < self.external_shortage_port_ratio <= 1):
            raise ValueError("external_shortage_port_ratio must be in (0, 1]")
        if not (0 < self.external_producer_glut_port_ratio <= 1):
            raise ValueError("external_producer_glut_port_ratio must be in (0, 1]")
        if self.external_priority_bonus_weight < 0:
            raise ValueError("external_priority_bonus_weight must be >= 0")
        if self.mothball_extreme_glut_stock_days < 0:
            raise ValueError("mothball_extreme_glut_stock_days must be >= 0")
        if self.intel_max_age_days < 0:
            raise ValueError("intel_max_age_days must be >= 0")
        if self.min_external_consumer_ports < 1:
            raise ValueError("min_external_consumer_ports must be >= 1")
        if self.min_external_producer_ports < 1:
            raise ValueError("min_external_producer_ports must be >= 1")


@dataclass(frozen=True)
class ExternalGoodView:
    """過濾後新鮮外港快照之「銷地側 × 產地側」交叉摘要。"""

    has_consumer_intel: bool
    consumer_ports: int
    consumer_shortage_ports: int
    consumer_shortage_ratio: Fraction
    consumer_weighted_avg_price: Fraction
    consumer_is_shortage: bool
    has_producer_intel: bool
    producer_ports: int
    producer_glut_ports: int
    producer_glut_ratio: Fraction
    producer_is_glutted: bool
    producer_all_band0_critical: bool


def filter_fresh_external_intels(
    raw_intels: Mapping[str, CityMarketIntel] | Iterable[CityMarketIntel],
    *,
    observer_port_id: str,
    current_tick: int,
    max_age_ticks: int,
) -> dict[str, CityMarketIntel]:
    """過濾跨城快照：排除本城、同港只取最新（observed_tick 最大），逾 max_age_ticks 作廢。"""
    if current_tick < 0:
        raise ValueError(f"current_tick must be >= 0, got {current_tick}")
    if max_age_ticks < 0:
        raise ValueError(f"max_age_ticks must be >= 0, got {max_age_ticks}")

    items = raw_intels.values() if isinstance(raw_intels, Mapping) else raw_intels
    latest_by_city: dict[str, CityMarketIntel] = {}
    for intel in items:
        if intel.city_id == observer_port_id:
            continue
        age_ticks = current_tick - intel.observed_tick
        if age_ticks < 0 or age_ticks > max_age_ticks:
            continue
        prev = latest_by_city.get(intel.city_id)
        if prev is None or intel.observed_tick > prev.observed_tick:
            latest_by_city[intel.city_id] = intel
    return dict(sorted(latest_by_city.items()))


def analyze_external_good_view(
    good_id: str,
    *,
    base_price: Fraction,
    fresh_external_intels: Mapping[str, CityMarketIntel],
    config: MerchantAdvisorConfig,
) -> ExternalGoodView:
    """拆解已知外港之銷地缺貨訊號與產地過剩／斷料訊號。"""
    weighted_num = Fraction(0)
    total_weight = Fraction(0)
    consumer_ports = 0
    consumer_shortage_ports = 0

    producer_ports = 0
    producer_glut_ports = 0
    producer_band0_ports = 0

    for cid in sorted(fresh_external_intels.keys()):
        ext = fresh_external_intels[cid]
        stock_qty = ext.stock_of(good_id)
        cons_ref = ext.consumption_of(good_id)
        is_spec = ext.is_specialty(good_id)
        band = ext.price_model.band_at(
            good_id,
            stock_qty,
            cons_ref,
            is_specialty=is_spec,
        )

        true_dem = ext.true_consumption_of(good_id)
        if true_dem > 0:
            consumer_ports += 1
            if band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE):
                consumer_shortage_ports += 1
            weighted_num += true_dem * ext.current_price(good_id)
            total_weight += true_dem

        if is_spec:
            producer_ports += 1
            if band is PriceBand.BAND_4_GLUT:
                producer_glut_ports += 1
            elif band is PriceBand.BAND_0_CRITICAL:
                producer_band0_ports += 1

    has_consumer = consumer_ports >= config.min_external_consumer_ports and total_weight > 0
    if has_consumer:
        avg_px = weighted_num / total_weight
        short_ratio = Fraction(consumer_shortage_ports, consumer_ports)
        consumer_shortage = (
            avg_px >= base_price * config.high_price_ratio_of_base
            or short_ratio >= config.external_shortage_port_ratio
        )
    else:
        avg_px = base_price
        short_ratio = Fraction(0)
        consumer_shortage = False

    has_producer = producer_ports >= config.min_external_producer_ports
    prod_glut_ratio = (
        Fraction(producer_glut_ports, producer_ports) if has_producer else Fraction(0)
    )
    prod_glutted = (
        has_producer and prod_glut_ratio >= config.external_producer_glut_port_ratio
    )
    prod_all_b0 = has_producer and producer_band0_ports == producer_ports

    return ExternalGoodView(
        has_consumer_intel=has_consumer,
        consumer_ports=consumer_ports,
        consumer_shortage_ports=consumer_shortage_ports,
        consumer_shortage_ratio=short_ratio,
        consumer_weighted_avg_price=avg_px,
        consumer_is_shortage=consumer_shortage,
        has_producer_intel=has_producer,
        producer_ports=producer_ports,
        producer_glut_ports=producer_glut_ports,
        producer_glut_ratio=prod_glut_ratio,
        producer_is_glutted=prod_glutted,
        producer_all_band0_critical=prod_all_b0,
    )


def classify_good_quadrant(
    *,
    local_band: PriceBand,
    extreme_glut: bool,
    severe_distress: bool,
    local_tight_ok: bool,
    ext_view: ExternalGoodView,
) -> MarketQuadrant:
    """依本地訊號＋產銷交叉視角，將貨物判定為四象限狀態之一（或平穩觀望）。"""
    if severe_distress:
        return MarketQuadrant.INPUT_DISTRESS
    if local_band is PriceBand.BAND_4_GLUT:
        if ext_view.consumer_is_shortage and not extreme_glut:
            return MarketQuadrant.SHIPPING_BOTTLENECK
        return MarketQuadrant.TRUE_GLUT
    if (
        local_band is PriceBand.BAND_3_SURPLUS
        and ext_view.consumer_is_shortage
        and not extreme_glut
    ):
        return MarketQuadrant.SHIPPING_BOTTLENECK
    if local_tight_ok or (
        ext_view.consumer_is_shortage and not ext_view.producer_is_glutted
    ):
        return MarketQuadrant.TRUE_TIGHT
    return MarketQuadrant.EQUILIBRIUM


def compute_expansion_priority_score(
    *,
    avg_local_price: Fraction,
    base_price: Fraction,
    ext_view: ExternalGoodView,
    config: MerchantAdvisorConfig,
) -> Fraction:
    """多特產同時缺貨時，依本地價格熱度＋新鮮銷地外港缺貨比例計算優先排序權重。"""
    local_ratio = avg_local_price / base_price if base_price > 0 else Fraction(1)
    bonus = Fraction(0)
    if ext_view.consumer_is_shortage and not ext_view.producer_is_glutted:
        bonus = config.external_priority_bonus_weight * (
            Fraction(1) + ext_view.consumer_shortage_ratio
        )
    return local_ratio + bonus
