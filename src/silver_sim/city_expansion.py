"""D1 每週確定性錯開之城市動態擴建、住宅三圈選址、業主 20% 產能檔位減產與高級商人統一決策引擎。

規格依據：
- docs/design/economy_v9.md §5.2（建造需求不併入 daily_consumption；減產於 20～100% 享有 50% 產能參考保底，0% 留對稱 25% 參考殘影）
- docs/design/economy_v9.md §6（降檔即時釋出超額在職人力；升檔與新建次日自然補職）
- docs/design/economy_v9.md §8.2～§8.7（施工紀律、確定性週檢錯開、三圈住宅擴建、高級商人四象限增減產與競爭小步接力）
- docs/design/economy_v9.md §10（Ping-Pong 震盪遙測與 D1 運行效能追蹤）
"""

from __future__ import annotations

import random
import time
from collections import deque
from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.construction import ConstructionKind, HousingZoneRing
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import AccountType
from silver_sim.merchant_advisor import (
    ExternalGoodView,
    MarketQuadrant,
    MerchantAdvisorConfig,
    analyze_external_good_view,
    classify_good_quadrant,
    compute_expansion_priority_score,
    filter_fresh_external_intels,
)
from silver_sim.pricing import PriceBand
from silver_sim.settlement import EMPLOYABLE_CLASSES, ResidentClass
from silver_sim.simulation import (
    PreStep9CitySnapshot,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.trader_ai import (
    CityMarketIntel,
    MarketIntelProvider,
    RealtimeMarketIntelProvider,
)

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld


# 單次週檢住宅不限立項上限之哨兵常數（0 = 不設每週棟數上限，仍受佔床率與籌料防呆自然收斂）
UNLIMITED_HOUSING_PER_REVIEW = 0
# 萬分比基數（2500 bps = 25% 產能）
BPS_DENOMINATOR = 10000


def _floor_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return val.numerator // val.denominator


@dataclass(frozen=True)
class CityExpansionConfig:
    """L3B D1 城市動態擴建、20% 產能檔位調控與高級商人決策完整參數（零 magic number）。"""

    enabled: bool
    decision_interval_days: int
    city_wallet_gate_enabled: bool
    housing_standard_beds: int
    housing_zone_scores: Mapping[str, int]
    housing_zone_vacant_ratios: Mapping[str, Fraction]
    housing_occupancy_trigger_ratio: Fraction
    housing_min_actual_occupancy_ratio: Fraction
    housing_lookahead_days: int
    housing_max_new_per_review: int
    city_safety_reserve_days: Fraction
    player_safety_reserve_days: Fraction
    buy_order_price_multiplier: Fraction
    housing_buy_order_priority_rank: int
    workshop_buy_order_priority_rank: int
    housing_build_days: int
    workshop_build_days: int
    construction_cash_cost_ratio_of_materials: Fraction
    housing_build_materials: Mapping[str, Fraction]
    workshop_build_materials_by_tier: Mapping[int, Mapping[str, Fraction]]
    workshop_capacity_band_step: Fraction
    workshop_expansion_cooldown_days: int
    workshop_hot_expansion_cooldown_days: int
    existing_workshop_min_occupancy_ratio: Fraction
    signal_window_days: int
    high_price_ratio_of_base: Fraction
    hot_shortage_price_ratio_of_base: Fraction
    local_shortage_band_day_ratio: Fraction
    local_tight_stock_days: Fraction
    export_local_max_stock_days: Fraction
    startup_zero_to_one_warmup_days: int
    intel_max_age_days: int
    external_shortage_port_ratio: Fraction
    external_producer_glut_port_ratio: Fraction
    external_priority_bonus_weight: Fraction
    min_expansion_margin_ratio: Fraction
    upgrade_base_lookahead_days: int
    upgrade_base_min_people: int
    workshop_post_start_grace_days: int
    workshop_severe_post_start_grace_days: int
    workshop_mothball_cooldown_days: int
    loss_window_days: int
    loss_days_trigger: int
    severe_loss_margin_threshold: Fraction
    severe_loss_days_trigger: int
    mothball_extreme_glut_stock_days: Fraction
    workshop_reopen_cooldown_days: int
    workshop_t1_emergency_reopen_cooldown_days: int
    reopen_min_input_buffer_days: Fraction
    reopen_local_max_stock_days: Fraction
    reopen_export_max_stock_days: Fraction
    ping_pong_window_days: int
    buy_order_market_premium_multiplier: Fraction = Fraction(0)
    city_wallet_safety_reserve: Fraction = Fraction(0)
    min_external_consumer_ports: int = 1
    min_external_producer_ports: int = 1
    housing_construction_cash_cost_ratio_of_materials: Fraction | None = None
    workshop_construction_cash_cost_ratio_of_materials_by_tier: (
        Mapping[int, Fraction] | None
    ) = None
    land_rent_enabled: bool = False
    workshop_land_rent_by_tier: Mapping[int, Fraction] = field(default_factory=dict)
    workshop_cash_distress_stop_loss_enabled: bool = True
    workshop_chronic_loss_bypass_glut_days: int = 14
    lord_allow_higher_tier_workshops: bool = True
    lord_fallback_housing_occupancy_ratio: Fraction | None = None
    excess_market_direct_buy_enabled: bool = False
    excess_market_direct_buy_max_base_ratio: Fraction = Fraction(1, 1)
    band4_glut_throttle_enabled: bool = False
    band4_glut_throttle_trigger_stock_days: int = 60
    band4_glut_throttle_recover_stock_days: int = 35
    band4_glut_throttle_zero_consume_daily_output_mult: int = 60
    band4_glut_throttle_output_rate_bps: int = 5000
    band4_glut_exempt_goods: tuple[str, ...] = ()
    price_floor_stop_bleed_enabled: bool = False
    price_floor_stop_bleed_ratio_of_base: Fraction = Fraction(35, 100)
    price_floor_stop_bleed_days_trigger: int = 10
    price_floor_stop_bleed_min_stock_days: Fraction = Fraction(25, 1)
    price_floor_stop_bleed_grace_days: int = 14
    price_floor_stop_bleed_cooldown_days: int = 14
    price_floor_reopen_min_price_ratio_of_base: Fraction = Fraction(55, 100)
    workshop_rebuild_enabled: bool = True
    workshop_rebuild_cash_cost_multiplier: Fraction = Fraction(1, 1)
    workshop_rebuild_cooldown_days: int = 90
    workshop_rebuild_loss_window_days: int = 30
    workshop_rebuild_ai_material_buffer_multiplier: Fraction = Fraction(2, 1)

    def __post_init__(self) -> None:
        if not isinstance(self.enabled, bool):
            raise TypeError("enabled must be bool")
        if self.decision_interval_days < 1:
            raise ValueError(
                f"decision_interval_days must be >= 1, got {self.decision_interval_days}"
            )
        if not isinstance(self.city_wallet_gate_enabled, bool):
            raise TypeError("city_wallet_gate_enabled must be bool")
        if self.city_wallet_safety_reserve < 0:
            raise ValueError(
                "city_wallet_safety_reserve must be >= 0, "
                f"got {self.city_wallet_safety_reserve}"
            )
        if self.housing_standard_beds < 1:
            raise ValueError(
                f"housing_standard_beds must be >= 1, got {self.housing_standard_beds}"
            )
        inner_sc = self.housing_zone_scores.get(HousingZoneRing.INNER_CORE.value)
        outer_sc = self.housing_zone_scores.get(HousingZoneRing.CITY_OUTER.value)
        suburb_sc = self.housing_zone_scores.get(HousingZoneRing.SUBURB.value)
        if inner_sc is None or outer_sc is None or suburb_sc is None:
            raise ValueError("housing_zone_scores must contain inner_core, city_outer, suburb")
        if not (inner_sc > outer_sc > suburb_sc >= 0):
            raise ValueError(
                "housing_zone_scores must satisfy inner_core > city_outer > suburb >= 0"
            )
        for ring_key in (HousingZoneRing.INNER_CORE.value, HousingZoneRing.CITY_OUTER.value):
            ratio = self.housing_zone_vacant_ratios.get(ring_key)
            if ratio is None or ratio < 0:
                raise ValueError(
                    f"housing_zone_vacant_ratios[{ring_key!r}] must be >= 0"
                )
        if not (0 < self.housing_occupancy_trigger_ratio <= 1):
            raise ValueError("housing_occupancy_trigger_ratio must be in (0, 1]")
        if not (0 <= self.housing_min_actual_occupancy_ratio <= 1):
            raise ValueError("housing_min_actual_occupancy_ratio must be in [0, 1]")
        if self.housing_lookahead_days < 1:
            raise ValueError("housing_lookahead_days must be >= 1")
        if self.housing_max_new_per_review < UNLIMITED_HOUSING_PER_REVIEW:
            raise ValueError(
                "housing_max_new_per_review must be >= 0 (0 = unlimited per review)"
            )
        if self.city_safety_reserve_days < 0 or self.player_safety_reserve_days < 0:
            raise ValueError("safety_reserve_days must be >= 0")
        if self.buy_order_price_multiplier <= 0:
            raise ValueError("buy_order_price_multiplier must be > 0")
        if self.buy_order_market_premium_multiplier < 0:
            raise ValueError("buy_order_market_premium_multiplier must be >= 0")
        if (
            self.housing_buy_order_priority_rank < 0
            or self.workshop_buy_order_priority_rank <= self.housing_buy_order_priority_rank
        ):
            raise ValueError("Invalid buy_order_priority_rank ordering")
        if self.housing_build_days < 1 or self.workshop_build_days < 1:
            raise ValueError("build_days must be >= 1")
        if self.construction_cash_cost_ratio_of_materials < 0:
            raise ValueError("construction_cash_cost_ratio_of_materials must be >= 0")
        if (
            self.housing_construction_cash_cost_ratio_of_materials is not None
            and self.housing_construction_cash_cost_ratio_of_materials < 0
        ):
            raise ValueError(
                "housing_construction_cash_cost_ratio_of_materials must be >= 0"
            )
        if self.workshop_construction_cash_cost_ratio_of_materials_by_tier is not None:
            for t_lvl, r_val in (
                self.workshop_construction_cash_cost_ratio_of_materials_by_tier.items()
            ):
                if isinstance(t_lvl, bool) or t_lvl not in (1, 2, 3) or r_val < 0:
                    raise ValueError(
                        "Invalid workshop_construction_cash_cost_ratio_of_materials_by_tier "
                        f"entry: {t_lvl!r}={r_val}"
                    )
        for t_lvl, lr_val in self.workshop_land_rent_by_tier.items():
            if t_lvl < 1 or lr_val < 0:
                raise ValueError(
                    f"Invalid workshop_land_rent_by_tier entry: {t_lvl!r}={lr_val}"
                )
        if not self.housing_build_materials:
            raise ValueError("housing_build_materials must be non-empty")
        for gid, amt in self.housing_build_materials.items():
            if not gid or amt <= 0:
                raise ValueError(f"Invalid housing material {gid!r}={amt}")
        for tier in (1, 2, 3):
            t_mats = self.workshop_build_materials_by_tier.get(tier)
            if not t_mats:
                raise ValueError(f"Missing workshop_build_materials_by_tier[{tier}]")
            for gid, amt in t_mats.items():
                if not gid or amt <= 0:
                    raise ValueError(f"Invalid tier {tier} material {gid!r}={amt}")
        if not (0 < self.workshop_capacity_band_step <= 1):
            raise ValueError("workshop_capacity_band_step must be in (0, 1]")
        if (
            self.workshop_expansion_cooldown_days < 0
            or self.workshop_hot_expansion_cooldown_days < 0
        ):
            raise ValueError("workshop expansion cooldown days must be >= 0")
        if not (0 < self.existing_workshop_min_occupancy_ratio <= 1):
            raise ValueError("existing_workshop_min_occupancy_ratio must be in (0, 1]")
        if self.signal_window_days < 1:
            raise ValueError("signal_window_days must be >= 1")
        if self.high_price_ratio_of_base < 1 or self.hot_shortage_price_ratio_of_base < 1:
            raise ValueError("price ratio thresholds must be >= 1")
        if not (0 < self.local_shortage_band_day_ratio <= 1):
            raise ValueError("local_shortage_band_day_ratio must be in (0, 1]")
        if self.local_tight_stock_days < 0 or self.export_local_max_stock_days < 0:
            raise ValueError("stock day thresholds must be >= 0")
        if self.startup_zero_to_one_warmup_days < 0 or self.intel_max_age_days < 0:
            raise ValueError("warmup and intel age thresholds must be >= 0")
        if not (0 < self.external_shortage_port_ratio <= 1):
            raise ValueError("external_shortage_port_ratio must be in (0, 1]")
        if not (0 < self.external_producer_glut_port_ratio <= 1):
            raise ValueError("external_producer_glut_port_ratio must be in (0, 1]")
        if self.external_priority_bonus_weight < 0:
            raise ValueError("external_priority_bonus_weight must be >= 0")
        if self.min_expansion_margin_ratio < 0:
            raise ValueError("min_expansion_margin_ratio must be >= 0")
        if self.upgrade_base_lookahead_days < 1 or self.upgrade_base_min_people < 0:
            raise ValueError("Invalid upgrade_base parameters")
        if (
            self.workshop_post_start_grace_days < 0
            or self.workshop_severe_post_start_grace_days < 0
            or self.workshop_mothball_cooldown_days < 0
        ):
            raise ValueError("workshop grace/cooldown days must be >= 0")
        if (
            self.loss_window_days < 1
            or self.loss_days_trigger < 1
            or self.loss_days_trigger > self.loss_window_days
        ):
            raise ValueError("Invalid loss_window_days / loss_days_trigger")
        if self.severe_loss_margin_threshold > 0:
            raise ValueError("severe_loss_margin_threshold must be <= 0")
        if (
            self.severe_loss_days_trigger < 1
            or self.severe_loss_days_trigger > self.loss_window_days
        ):
            raise ValueError("severe_loss_days_trigger must be in [1, loss_window_days]")
        if self.mothball_extreme_glut_stock_days < 0:
            raise ValueError("mothball_extreme_glut_stock_days must be >= 0")
        if (
            self.workshop_reopen_cooldown_days < 0
            or self.workshop_t1_emergency_reopen_cooldown_days < 0
        ):
            raise ValueError("workshop reopen cooldown days must be >= 0")
        if (
            self.reopen_min_input_buffer_days < 0
            or self.reopen_local_max_stock_days < 0
            or self.reopen_export_max_stock_days < 0
        ):
            raise ValueError("reopen day thresholds must be >= 0")
        if self.ping_pong_window_days < 1:
            raise ValueError("ping_pong_window_days must be >= 1")
        if self.min_external_consumer_ports < 1:
            raise ValueError("min_external_consumer_ports must be >= 1")
        if self.min_external_producer_ports < 1:
            raise ValueError("min_external_producer_ports must be >= 1")
        if not isinstance(self.workshop_cash_distress_stop_loss_enabled, bool):
            raise TypeError("workshop_cash_distress_stop_loss_enabled must be bool")
        if self.workshop_chronic_loss_bypass_glut_days < 0:
            raise ValueError("workshop_chronic_loss_bypass_glut_days must be >= 0")
        if not isinstance(self.lord_allow_higher_tier_workshops, bool):
            raise TypeError("lord_allow_higher_tier_workshops must be bool")
        if self.lord_fallback_housing_occupancy_ratio is not None and not (
            0 < self.lord_fallback_housing_occupancy_ratio <= 1
        ):
            raise ValueError("lord_fallback_housing_occupancy_ratio must be in (0, 1]")
        if not isinstance(self.excess_market_direct_buy_enabled, bool):
            raise TypeError("excess_market_direct_buy_enabled must be bool")
        if self.excess_market_direct_buy_max_base_ratio <= 0:
            raise ValueError("excess_market_direct_buy_max_base_ratio must be > 0")
        if not isinstance(self.band4_glut_throttle_enabled, bool):
            raise TypeError("band4_glut_throttle_enabled must be bool")
        if (
            self.band4_glut_throttle_trigger_stock_days < 0
            or self.band4_glut_throttle_recover_stock_days < 0
            or self.band4_glut_throttle_zero_consume_daily_output_mult < 0
        ):
            raise ValueError("band4_glut_throttle day/mult thresholds must be >= 0")
        if not (0 < self.band4_glut_throttle_output_rate_bps <= BPS_DENOMINATOR):
            raise ValueError(
                f"band4_glut_throttle_output_rate_bps must be in (0, {BPS_DENOMINATOR}]"
            )
        for exempt_gid in self.band4_glut_exempt_goods:
            if not isinstance(exempt_gid, str) or not exempt_gid:
                raise ValueError(
                    f"band4_glut_exempt_goods entries must be non-empty str, got {exempt_gid!r}"
                )
        if not isinstance(self.price_floor_stop_bleed_enabled, bool):
            raise TypeError("price_floor_stop_bleed_enabled must be bool")
        if self.price_floor_stop_bleed_ratio_of_base <= 0:
            raise ValueError("price_floor_stop_bleed_ratio_of_base must be > 0")
        if (
            isinstance(self.price_floor_stop_bleed_days_trigger, bool)
            or not isinstance(self.price_floor_stop_bleed_days_trigger, int)
            or self.price_floor_stop_bleed_days_trigger < 1
        ):
            raise ValueError("price_floor_stop_bleed_days_trigger must be >= 1 int")
        if self.price_floor_stop_bleed_min_stock_days < 0:
            raise ValueError("price_floor_stop_bleed_min_stock_days must be >= 0")
        if (
            isinstance(self.price_floor_stop_bleed_grace_days, bool)
            or not isinstance(self.price_floor_stop_bleed_grace_days, int)
            or self.price_floor_stop_bleed_grace_days < 0
        ):
            raise ValueError("price_floor_stop_bleed_grace_days must be >= 0 int")
        if (
            isinstance(self.price_floor_stop_bleed_cooldown_days, bool)
            or not isinstance(self.price_floor_stop_bleed_cooldown_days, int)
            or self.price_floor_stop_bleed_cooldown_days < 0
        ):
            raise ValueError("price_floor_stop_bleed_cooldown_days must be >= 0 int")
        if self.price_floor_reopen_min_price_ratio_of_base < 0:
            raise ValueError("price_floor_reopen_min_price_ratio_of_base must be >= 0")
        if not isinstance(self.workshop_rebuild_enabled, bool):
            raise TypeError("workshop_rebuild_enabled must be bool")
        if self.workshop_rebuild_cash_cost_multiplier < 0:
            raise ValueError("workshop_rebuild_cash_cost_multiplier must be >= 0")
        if (
            isinstance(self.workshop_rebuild_cooldown_days, bool)
            or not isinstance(self.workshop_rebuild_cooldown_days, int)
            or self.workshop_rebuild_cooldown_days < 0
        ):
            raise ValueError("workshop_rebuild_cooldown_days must be >= 0 int")
        if (
            isinstance(self.workshop_rebuild_loss_window_days, bool)
            or not isinstance(self.workshop_rebuild_loss_window_days, int)
            or self.workshop_rebuild_loss_window_days < 1
        ):
            raise ValueError("workshop_rebuild_loss_window_days must be >= 1 int")
        if self.workshop_rebuild_ai_material_buffer_multiplier < 0:
            raise ValueError("workshop_rebuild_ai_material_buffer_multiplier must be >= 0")

    def to_merchant_advisor_config(self) -> MerchantAdvisorConfig:
        return MerchantAdvisorConfig(
            high_price_ratio_of_base=self.high_price_ratio_of_base,
            hot_shortage_price_ratio_of_base=self.hot_shortage_price_ratio_of_base,
            local_shortage_band_day_ratio=self.local_shortage_band_day_ratio,
            local_tight_stock_days=self.local_tight_stock_days,
            export_local_max_stock_days=self.export_local_max_stock_days,
            external_shortage_port_ratio=self.external_shortage_port_ratio,
            external_producer_glut_port_ratio=self.external_producer_glut_port_ratio,
            external_priority_bonus_weight=self.external_priority_bonus_weight,
            mothball_extreme_glut_stock_days=self.mothball_extreme_glut_stock_days,
            intel_max_age_days=self.intel_max_age_days,
            min_external_consumer_ports=self.min_external_consumer_ports,
            min_external_producer_ports=self.min_external_producer_ports,
        )

    def workshop_cash_cost_ratio_for_tier(self, tier: int) -> Fraction:
        if self.workshop_construction_cash_cost_ratio_of_materials_by_tier is not None:
            tier_ratio = (
                self.workshop_construction_cash_cost_ratio_of_materials_by_tier.get(tier)
            )
            if tier_ratio is not None:
                return tier_ratio
        return self.construction_cash_cost_ratio_of_materials


@dataclass(frozen=True)
class WorkshopRecipeBlueprint:
    """標準化小棟工坊之擴建配方規格（依產品貨物編號索引）。"""

    output_good_id: str
    tier: int
    worker_class: ResidentClass
    max_workers: int
    full_output_qty: Quantity
    full_input_demands: tuple[tuple[str, Quantity], ...] = ()
    recipe_id: str | None = None

    def __post_init__(self) -> None:
        if not self.output_good_id:
            raise ValueError("output_good_id must be non-empty")
        if self.tier not in (1, 2, 3):
            raise ValueError(f"tier must be 1/2/3, got {self.tier}")
        if self.worker_class not in EMPLOYABLE_CLASSES:
            raise ValueError(f"worker_class {self.worker_class} is not employable")
        if self.max_workers < 1:
            raise ValueError("max_workers must be >= 1")
        if self.full_output_qty.raw <= 0:
            raise ValueError("full_output_qty must be > 0")
        if self.recipe_id is None:
            object.__setattr__(self, "recipe_id", self.output_good_id)


@dataclass(frozen=True)
class CityExpansionEvent:
    """D1 決策或施工落成事件明細（供檢驗與報告稽核）。"""

    day_index: int
    city_id: str
    kind: str  # "housing_started" | "housing_completed" | "workshop_started" | "workshop_completed" | "workshop_mothballed" | "workshop_reopened"
    target_id: str
    good_id: str | None = None
    tier: int | None = None
    zone_ring: str | None = None
    cash_cost_raw: int = 0
    is_ping_pong: bool = False
    capacity_ratio: Fraction | None = None


@dataclass(frozen=True)
class CityD1Summary:
    """單一城市累積 D1 動態擴建／檔位調控／重啟遙測快照。"""

    city_id: str
    review_phase_day: int
    housing_started_total: int
    housing_completed_total: int
    housing_started_by_ring: dict[str, int]
    housing_completed_by_ring: dict[str, int]
    workshop_started_total: int
    workshop_completed_total: int
    workshop_started_by_tier: dict[int, int]
    workshop_completed_by_tier: dict[int, int]
    workshop_started_by_good: dict[str, int]
    workshop_mothballed_total: int
    workshop_reopened_total: int
    workshop_mothballed_by_good: dict[str, int]
    workshop_reopened_by_good: dict[str, int]
    ping_pong_events: int
    construction_cash_cost_raw: int
    workshop_stopped_zero_total: int = 0
    housing_wallet_gate_skips: int = 0
    workshop_wallet_gate_skips: int = 0


@dataclass(frozen=True)
class CityExpansionTelemetry:
    """全海圖 D1 動態決策累積遙測快照（含 D1 累計計算耗時）。"""

    enabled: bool
    decision_interval_days: int
    stagger_seed: int
    housing_started_total: int
    housing_completed_total: int
    housing_started_by_ring: dict[str, int]
    housing_completed_by_ring: dict[str, int]
    workshop_started_total: int
    workshop_completed_total: int
    workshop_started_by_tier: dict[int, int]
    workshop_completed_by_tier: dict[int, int]
    workshop_started_by_good: dict[str, int]
    workshop_mothballed_total: int
    workshop_reopened_total: int
    ping_pong_events: int
    construction_cash_cost_raw: int
    by_city: dict[str, CityD1Summary]
    workshop_stopped_zero_total: int = 0
    d1_elapsed_seconds_total: float = 0.0


@dataclass(frozen=True)
class _DailyGroupLossPoint:
    day_index: int
    actual_profit: Fraction
    is_mild_loss: bool
    is_severe_loss: bool


@dataclass(frozen=True)
class _DailyGoodSignalPoint:
    day_index: int
    price: Fraction
    band: PriceBand
    stock_raw: int


@dataclass
class _MutableCityD1Stats:
    city_id: str
    review_phase_day: int = 0
    housing_started_total: int = 0
    housing_completed_total: int = 0
    housing_started_by_ring: dict[str, int] = field(
        default_factory=lambda: {
            HousingZoneRing.INNER_CORE.value: 0,
            HousingZoneRing.CITY_OUTER.value: 0,
            HousingZoneRing.SUBURB.value: 0,
        }
    )
    housing_completed_by_ring: dict[str, int] = field(
        default_factory=lambda: {
            HousingZoneRing.INNER_CORE.value: 0,
            HousingZoneRing.CITY_OUTER.value: 0,
            HousingZoneRing.SUBURB.value: 0,
        }
    )
    workshop_started_total: int = 0
    workshop_completed_total: int = 0
    workshop_started_by_tier: dict[int, int] = field(
        default_factory=lambda: {1: 0, 2: 0, 3: 0}
    )
    workshop_completed_by_tier: dict[int, int] = field(
        default_factory=lambda: {1: 0, 2: 0, 3: 0}
    )
    workshop_started_by_good: dict[str, int] = field(default_factory=dict)
    workshop_mothballed_total: int = 0
    workshop_reopened_total: int = 0
    workshop_stopped_zero_total: int = 0
    workshop_mothballed_by_good: dict[str, int] = field(default_factory=dict)
    workshop_reopened_by_good: dict[str, int] = field(default_factory=dict)
    ping_pong_events: int = 0
    construction_cash_cost_raw: int = 0
    housing_wallet_gate_skips: int = 0
    workshop_wallet_gate_skips: int = 0

    def to_frozen(self) -> CityD1Summary:
        return CityD1Summary(
            city_id=self.city_id,
            review_phase_day=self.review_phase_day,
            housing_started_total=self.housing_started_total,
            housing_completed_total=self.housing_completed_total,
            housing_started_by_ring=dict(self.housing_started_by_ring),
            housing_completed_by_ring=dict(self.housing_completed_by_ring),
            workshop_started_total=self.workshop_started_total,
            workshop_completed_total=self.workshop_completed_total,
            workshop_started_by_tier=dict(self.workshop_started_by_tier),
            workshop_completed_by_tier=dict(self.workshop_completed_by_tier),
            workshop_started_by_good=dict(sorted(self.workshop_started_by_good.items())),
            workshop_mothballed_total=self.workshop_mothballed_total,
            workshop_reopened_total=self.workshop_reopened_total,
            workshop_stopped_zero_total=self.workshop_stopped_zero_total,
            workshop_mothballed_by_good=dict(
                sorted(self.workshop_mothballed_by_good.items())
            ),
            workshop_reopened_by_good=dict(
                sorted(self.workshop_reopened_by_good.items())
            ),
            ping_pong_events=self.ping_pong_events,
            construction_cash_cost_raw=self.construction_cash_cost_raw,
            housing_wallet_gate_skips=self.housing_wallet_gate_skips,
            workshop_wallet_gate_skips=self.workshop_wallet_gate_skips,
        )


def _compute_cash_cost_money(
    *,
    required_materials: Mapping[str, Fraction],
    base_prices: Mapping[str, Fraction],
    ratio: Fraction,
    money_scale: int,
) -> Money:
    base_val = Fraction(0)
    for gid, qty_frac in required_materials.items():
        if gid not in base_prices:
            raise KeyError(f"Missing base_price for construction material {gid!r}")
        base_val += qty_frac * base_prices[gid]
    return Money.from_fraction(
        base_val * ratio,
        money_scale,
        rounding=MoneyRounding.CITY_PAYS,
    )


class CityExpansionEngine:
    """每週確定性錯開之城市動態擴建（住宅＋競爭小步接力工坊）與業主 20% 檔位調控控制器。"""

    def __init__(
        self,
        *,
        config: CityExpansionConfig,
        base_prices: Mapping[str, Fraction],
        recipes_by_output: Mapping[str, WorkshopRecipeBlueprint],
        good_tiers: Mapping[str, int],
        stagger_seed: int,
        intel_provider: MarketIntelProvider | None = None,
    ) -> None:
        self._config = config
        self._advisor_cfg = config.to_merchant_advisor_config()
        self._base_prices = dict(base_prices)
        self._recipes_by_output = dict(recipes_by_output)
        self._good_tiers = dict(good_tiers)
        self._stagger_seed = stagger_seed
        self._intel_provider: MarketIntelProvider = (
            intel_provider
            if intel_provider is not None
            else RealtimeMarketIntelProvider()
        )

        self._phases_initialized = False
        self._city_phases: dict[str, int] = {}
        self._group_loss_history: dict[str, dict[str, deque[_DailyGroupLossPoint]]] = {}
        self._good_signal_history: dict[str, dict[str, deque[_DailyGoodSignalPoint]]] = {}
        self._last_step_down_by_city_good: dict[str, dict[str, int]] = {}
        self._last_step_up_by_city_good: dict[str, dict[str, int]] = {}
        self._last_ws_full_or_start_by_city_good: dict[str, dict[str, int]] = {}
        self._stats_by_city: dict[str, _MutableCityD1Stats] = {}
        self._workshop_expansion_skip_reasons: dict[str, dict[str, dict[str, int]]] = {}
        self._band4_glut_throttled: dict[str, set[str]] = {}
        self._events: list[CityExpansionEvent] = []
        self._d1_elapsed_seconds_total: float = 0.0

    def _record_ws_skip(self, city_id: str, good_id: str, reason: str) -> None:
        city_map = self._workshop_expansion_skip_reasons.setdefault(city_id, {})
        good_map = city_map.setdefault(good_id, {})
        good_map[reason] = good_map.get(reason, 0) + 1

    def workshop_expansion_skip_reasons_snapshot(
        self,
    ) -> dict[str, dict[str, dict[str, int]]]:
        """回傳每週 D1 巡檢評估各城各貨工坊擴建未立項／核准原因計數快照。"""
        return {
            cid: {
                gid: dict(sorted(reasons.items()))
                for gid, reasons in sorted(good_map.items())
            }
            for cid, good_map in sorted(self._workshop_expansion_skip_reasons.items())
        }

    @property
    def config(self) -> CityExpansionConfig:
        return self._config

    @property
    def stagger_seed(self) -> int:
        return self._stagger_seed

    @property
    def events(self) -> tuple[CityExpansionEvent, ...]:
        return tuple(self._events)

    @property
    def d1_elapsed_seconds_total(self) -> float:
        return self._d1_elapsed_seconds_total

    def city_phases(self) -> dict[str, int]:
        return dict(sorted(self._city_phases.items()))

    def initialize_phases(self, city_ids: tuple[str, ...] | list[str]) -> dict[str, int]:
        """依共用隨機種子確定性打亂並將城市均勻分配至週檢各天（§8.3）。"""
        if self._phases_initialized:
            return self.city_phases()
        self._phases_initialized = True
        ordered = sorted(city_ids)
        rng = random.Random(self._stagger_seed)
        rng.shuffle(ordered)
        interval = self._config.decision_interval_days
        for idx, cid in enumerate(ordered):
            phase = idx % interval
            self._city_phases[cid] = phase
            self._get_city_stats(cid).review_phase_day = phase
        return self.city_phases()

    def _get_city_stats(self, city_id: str) -> _MutableCityD1Stats:
        stats = self._stats_by_city.get(city_id)
        if stats is None:
            stats = _MutableCityD1Stats(
                city_id=city_id,
                review_phase_day=self._city_phases.get(city_id, 0),
            )
            self._stats_by_city[city_id] = stats
        return stats

    def telemetry_snapshot(self) -> CityExpansionTelemetry:
        """回傳全海圖與逐城不可變 D1 遙測統計。"""
        h_started_by_ring = {
            HousingZoneRing.INNER_CORE.value: 0,
            HousingZoneRing.CITY_OUTER.value: 0,
            HousingZoneRing.SUBURB.value: 0,
        }
        h_completed_by_ring = {
            HousingZoneRing.INNER_CORE.value: 0,
            HousingZoneRing.CITY_OUTER.value: 0,
            HousingZoneRing.SUBURB.value: 0,
        }
        w_started_by_tier = {1: 0, 2: 0, 3: 0}
        w_completed_by_tier = {1: 0, 2: 0, 3: 0}
        w_started_by_good: dict[str, int] = {}

        h_start = 0
        h_comp = 0
        w_start = 0
        w_comp = 0
        mb_tot = 0
        re_tot = 0
        stop_zero_tot = 0
        pp_tot = 0
        cash_raw = 0
        by_city: dict[str, CityD1Summary] = {}

        for cid in sorted(self._stats_by_city.keys()):
            c_sum = self._stats_by_city[cid].to_frozen()
            by_city[cid] = c_sum
            h_start += c_sum.housing_started_total
            h_comp += c_sum.housing_completed_total
            w_start += c_sum.workshop_started_total
            w_comp += c_sum.workshop_completed_total
            mb_tot += c_sum.workshop_mothballed_total
            re_tot += c_sum.workshop_reopened_total
            stop_zero_tot += c_sum.workshop_stopped_zero_total
            pp_tot += c_sum.ping_pong_events
            cash_raw += c_sum.construction_cash_cost_raw
            for r_k, val in c_sum.housing_started_by_ring.items():
                h_started_by_ring[r_k] = h_started_by_ring.get(r_k, 0) + val
            for r_k, val in c_sum.housing_completed_by_ring.items():
                h_completed_by_ring[r_k] = h_completed_by_ring.get(r_k, 0) + val
            for t_k, val in c_sum.workshop_started_by_tier.items():
                w_started_by_tier[t_k] = w_started_by_tier.get(t_k, 0) + val
            for t_k, val in c_sum.workshop_completed_by_tier.items():
                w_completed_by_tier[t_k] = w_completed_by_tier.get(t_k, 0) + val
            for g_k, val in c_sum.workshop_started_by_good.items():
                w_started_by_good[g_k] = w_started_by_good.get(g_k, 0) + val

        return CityExpansionTelemetry(
            enabled=self._config.enabled,
            decision_interval_days=self._config.decision_interval_days,
            stagger_seed=self._stagger_seed,
            housing_started_total=h_start,
            housing_completed_total=h_comp,
            housing_started_by_ring=h_started_by_ring,
            housing_completed_by_ring=h_completed_by_ring,
            workshop_started_total=w_start,
            workshop_completed_total=w_comp,
            workshop_started_by_tier=w_started_by_tier,
            workshop_completed_by_tier=w_completed_by_tier,
            workshop_started_by_good=dict(sorted(w_started_by_good.items())),
            workshop_mothballed_total=mb_tot,
            workshop_reopened_total=re_tot,
            workshop_stopped_zero_total=stop_zero_tot,
            ping_pong_events=pp_tot,
            construction_cash_cost_raw=cash_raw,
            by_city=by_city,
            d1_elapsed_seconds_total=self._d1_elapsed_seconds_total,
        )

    def _group_last_up_day(
        self, cid: str, gid: str, group_ws: list[WorkshopState]
    ) -> int:
        ref = self._last_step_up_by_city_good.get(cid, {}).get(gid, 0)
        for ws in group_ws:
            ws_ref = max(
                ws.completed_day,
                ws.last_reopened_day if ws.last_reopened_day is not None else 0,
            )
            if ws_ref > ref:
                ref = ws_ref
        return ref

    def _group_last_down_day(
        self, cid: str, gid: str, group_ws: list[WorkshopState]
    ) -> int | None:
        ref = self._last_step_down_by_city_good.get(cid, {}).get(gid)
        for ws in group_ws:
            cand = (
                ws.last_throttled_day
                if ws.last_throttled_day is not None
                else ws.last_mothballed_day
            )
            if cand is not None and (ref is None or cand > ref):
                ref = cand
        return ref

    def _record_daily_city_observations(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
        pre_step9: PreStep9CitySnapshot,
    ) -> None:
        """每日按（城市×貨類）彙總城市工坊營運損益、市況訊號與完工事件（非週檢日亦每日記錄）。"""
        cid = city.city_id
        stats = self._get_city_stats(cid)

        # 1. 記錄步驟 8 當日完工之住宅與工坊事件
        cm = city.construction_manager
        if cm is not None and pre_step9.completed_project_ids:
            for pid in pre_step9.completed_project_ids:
                proj = cm.get_project(pid)
                if proj.kind is ConstructionKind.HOUSING and proj.housing_spec is not None:
                    ring_val = proj.housing_spec.zone_ring.value
                    stats.housing_completed_total += 1
                    stats.housing_completed_by_ring[ring_val] = (
                        stats.housing_completed_by_ring.get(ring_val, 0) + 1
                    )
                    self._events.append(
                        CityExpansionEvent(
                            day_index=day_index,
                            city_id=cid,
                            kind="housing_completed",
                            target_id=proj.housing_spec.building_id,
                            zone_ring=ring_val,
                        )
                    )
                elif proj.kind is ConstructionKind.WORKSHOP and proj.workshop_spec is not None:
                    out_gid = proj.workshop_spec.output_good_id
                    tier = self._good_tiers.get(out_gid, 1)
                    stats.workshop_completed_total += 1
                    stats.workshop_completed_by_tier[tier] = (
                        stats.workshop_completed_by_tier.get(tier, 0) + 1
                    )
                    if proj.owner_account.account_type in (
                        AccountType.CITY,
                        AccountType.CITY_LORD,
                    ):
                        cd_map = self._last_ws_full_or_start_by_city_good.setdefault(
                            cid, {}
                        )
                        prev = cd_map.get(out_gid)
                        if prev is None or day_index > prev:
                            cd_map[out_gid] = day_index
                    self._events.append(
                        CityExpansionEvent(
                            day_index=day_index,
                            city_id=cid,
                            kind="workshop_completed",
                            target_id=proj.workshop_spec.workshop_id,
                            good_id=out_gid,
                            tier=tier,
                        )
                    )

        # 2. 按「城市業主 × 貨物」群組彙總當日損益（0 人空群組絕不計虧損；嚴重失血軌依基準價嚴格鎖定原料倒掛）
        city_ws_by_good: dict[str, list[WorkshopState]] = {}
        workers_by_good: dict[str, int] = {}
        output_raw_by_good: dict[str, int] = {}
        mat_cost_raw_by_good: dict[str, int] = {}
        wages_raw_by_good: dict[str, int] = {}

        group_summaries = pre_step9.settlement.workshop_group_summaries
        if group_summaries:
            for ws in city.workshops:
                if ws.is_city_owned:
                    city_ws_by_good.setdefault(ws.output_good_id, []).append(ws)
            mkt_rev_raw_by_good: dict[str, int] = {}
            is_mkt_settled_by_good: dict[str, bool] = {}
            for gs in group_summaries:
                if gs.owner_account.account_type not in (
                    AccountType.CITY,
                    AccountType.CITY_LORD,
                ):
                    continue
                gid = gs.output_good_id
                workers_by_good[gid] = (
                    workers_by_good.get(gid, 0) + gs.locked_worker_days
                )
                output_raw_by_good[gid] = (
                    output_raw_by_good.get(gid, 0) + gs.output_qty_raw
                )
                mat_cost_raw_by_good[gid] = (
                    mat_cost_raw_by_good.get(gid, 0) + gs.material_cost_raw
                )
                wages_raw_by_good[gid] = (
                    wages_raw_by_good.get(gid, 0) + gs.wages_paid_raw
                )
                if gs.market_settled:
                    is_mkt_settled_by_good[gid] = True
                    mkt_rev_raw_by_good[gid] = (
                        mkt_rev_raw_by_good.get(gid, 0) + gs.market_output_revenue_raw
                    )
        else:
            mkt_rev_raw_by_good = {}
            is_mkt_settled_by_good = {}
            ws_by_id: dict[str, WorkshopState] = {}
            for ws in city.workshops:
                ws_by_id[ws.workshop_id] = ws
                if ws.is_city_owned:
                    city_ws_by_good.setdefault(ws.output_good_id, []).append(ws)
            for rec in pre_step9.settlement.workshop_records:
                ws_obj = ws_by_id.get(rec.workshop_id)
                if ws_obj is None or not ws_obj.is_city_owned:
                    continue
                gid = rec.output_good_id
                workers_by_good[gid] = workers_by_good.get(gid, 0) + rec.locked_workers
                output_raw_by_good[gid] = (
                    output_raw_by_good.get(gid, 0) + rec.output_quantity.raw
                )
                mat_cost_raw_by_good[gid] = (
                    mat_cost_raw_by_good.get(gid, 0) + rec.material_cost.raw
                )
                wages_raw_by_good[gid] = (
                    wages_raw_by_good.get(gid, 0) + rec.wages_paid.raw
                )

        loss_win = self._config.loss_window_days
        city_loss_map = self._group_loss_history.setdefault(cid, {})
        qty_scale = city.config.qty_scale
        money_scale = city.config.money_scale
        for gid, group_ws in city_ws_by_good.items():
            dq = city_loss_map.setdefault(gid, deque())
            while dq and dq[0].day_index <= day_index - loss_win:
                dq.popleft()
            if workers_by_good.get(gid, 0) <= 0:
                continue

            base_px = self._base_prices.get(gid, Fraction(0))
            locked_px = pre_step9.locked_prices.get(gid, base_px)
            out_raw = output_raw_by_good.get(gid, 0)
            mat_raw = mat_cost_raw_by_good.get(gid, 0)
            wages_raw = wages_raw_by_good.get(gid, 0)
            out_frac = Fraction(out_raw, qty_scale)
            mat_cost = Fraction(mat_raw, money_scale)
            wages_frac = Fraction(wages_raw, money_scale)
            total_cost = mat_cost + wages_frac
            if is_mkt_settled_by_good.get(gid, False):
                revenue_frac = Fraction(mkt_rev_raw_by_good.get(gid, 0), money_scale)
            else:
                revenue_frac = out_frac * locked_px
            active_land_rent_frac = (
                sum(
                    (
                        self._config.workshop_land_rent_by_tier.get(w.tier, Fraction(0))
                        for w in group_ws
                        if not w.is_mothballed
                    ),
                    Fraction(0),
                )
                if self._config.land_rent_enabled
                else Fraction(0)
            )
            actual_profit = revenue_frac - (total_cost + active_land_rent_frac)

            days_since_up = day_index - self._group_last_up_day(cid, gid, group_ws)
            is_mild_loss = (
                days_since_up > self._config.workshop_post_start_grace_days
                and actual_profit < 0
            )

            has_processing = any(len(w.full_input_demands) > 0 for w in group_ws)
            is_severe_loss = False
            if has_processing:
                if out_raw == 0 and wages_raw > 0:
                    is_severe_loss = True
                elif total_cost > 0:
                    base_profit = out_frac * base_px - total_cost
                    if (base_profit / total_cost) < self._config.severe_loss_margin_threshold:
                        is_severe_loss = True

            dq.append(
                _DailyGroupLossPoint(
                    day_index=day_index,
                    actual_profit=actual_profit,
                    is_mild_loss=is_mild_loss,
                    is_severe_loss=is_severe_loss,
                )
            )

        # 3. 記錄各貨物近觀察視窗市場價格、燈號與庫存趨勢
        obs_win = max(self._config.signal_window_days, loss_win)
        city_sig = self._good_signal_history.setdefault(cid, {})
        for gid in city.tracked_goods:
            gdq = city_sig.setdefault(gid, deque())
            while gdq and gdq[0].day_index <= day_index - obs_win:
                gdq.popleft()
            gdq.append(
                _DailyGoodSignalPoint(
                    day_index=day_index,
                    price=city.market.current_price(gid),
                    band=city.market.current_band(gid),
                    stock_raw=city.city_warehouse.quantity_of(gid).raw,
                )
            )

    def _hypothetical_price_and_days_for_workshop(
        self,
        *,
        city: SingleCitySimulation,
        good_id: str,
        extra_full_output_qty: Quantity,
    ) -> tuple[Fraction, Fraction, Fraction]:
        """計算「假設額外加入 1 座滿編新工坊後」的參考規模、預估市價與預估庫存天數（專用於 0→1 開荒）。"""
        active_out = Fraction(0)
        for ws in city.workshops:
            if (
                ws.is_city_owned
                and not ws.is_mothballed
                and ws.output_good_id == good_id
            ):
                if ws.active_workers == 0:
                    eff_ratio = city.config.inactive_city_workshop_production_weight
                else:
                    eff_ratio = max(
                        Fraction(ws.active_workers, ws.max_workers),
                        city.config.active_city_workshop_min_reference_ratio,
                    )
                active_out += ws.full_output_qty.to_fraction() * eff_ratio
        hyp_prod_ref = (
            active_out + extra_full_output_qty.to_fraction()
        ) * city.config.local_production_reference_weight
        cur_ref = city.market.pricing_reference_rate.consumption_of(good_id)
        hyp_ref = max(cur_ref, hyp_prod_ref)
        if hyp_ref <= 0:
            hyp_ref = extra_full_output_qty.to_fraction()

        stock_qty = city.city_warehouse.quantity_of(good_id)
        hyp_price = city.price_model.price_at(
            good_id,
            stock_qty,
            hyp_ref,
            is_specialty=city.market.is_specialty(good_id),
        )
        hyp_stock_days = stock_qty.to_fraction() / hyp_ref if hyp_ref > 0 else Fraction(0)
        return hyp_ref, hyp_price, hyp_stock_days

    def _passes_conservative_margin(
        self,
        *,
        city: SingleCitySimulation,
        worker_class: ResidentClass,
        max_workers: int,
        full_output_qty: Quantity,
        full_input_demands: tuple[tuple[str, Quantity], ...],
        expected_sell_price: Fraction,
        tier: int = 1,
    ) -> bool:
        """依保守原料口徑 max(本城當前市價, 基準價) 計算預估毛利率是否達安全門檻（§8.5, §8.7）。"""
        input_cost = Fraction(0)
        for inp_gid, inp_qty in full_input_demands:
            local_px = city.market.current_price(inp_gid)
            base_px = self._base_prices[inp_gid]
            conservative_px = local_px if local_px >= base_px else base_px
            input_cost += inp_qty.to_fraction() * conservative_px
        wages = Fraction(max_workers, 1) * city.config.wages_by_class[worker_class]
        land_rent = (
            self._config.workshop_land_rent_by_tier.get(tier, Fraction(0))
            if self._config.land_rent_enabled
            else Fraction(0)
        )
        total_cost = input_cost + wages + land_rent
        if total_cost <= 0:
            return False
        revenue = full_output_qty.to_fraction() * expected_sell_price
        margin_ratio = (revenue - total_cost) / total_cost
        return margin_ratio >= self._config.min_expansion_margin_ratio

    def _run_step9_1_capacity_step_down(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
        ext_views: Mapping[str, ExternalGoodView],
    ) -> None:
        cid = city.city_id
        stats = self._get_city_stats(cid)
        mild_grace_days = self._config.workshop_post_start_grace_days
        severe_grace_days = self._config.workshop_severe_post_start_grace_days
        cooldown_days = self._config.workshop_mothball_cooldown_days
        mild_trigger = self._config.loss_days_trigger
        severe_trigger = self._config.severe_loss_days_trigger
        loss_win = self._config.loss_window_days
        band_step = self._config.workshop_capacity_band_step

        group_by_good: dict[str, list[WorkshopState]] = {}
        for ws in city.workshops:
            if ws.is_city_owned:
                group_by_good.setdefault(ws.output_good_id, []).append(ws)

        city_sig = self._good_signal_history.get(cid, {})
        city_loss_map = self._group_loss_history.setdefault(cid, {})
        step_down_map = self._last_step_down_by_city_good.setdefault(cid, {})
        step_up_map = self._last_step_up_by_city_good.get(cid, {})

        for gid in sorted(group_by_good.keys()):
            group_ws = group_by_good[gid]
            cur_ratio = max(ws.effective_capacity_ratio for ws in group_ws)
            if cur_ratio <= 0:
                continue

            pf_enabled = self._config.price_floor_stop_bleed_enabled
            dq = city_loss_map.get(gid)
            if not dq and not pf_enabled:
                continue

            days_since_up = day_index - self._group_last_up_day(cid, gid, group_ws)
            has_processing = any(len(ws.full_input_demands) > 0 for ws in group_ws)

            # 軌道 ④ 上游斷血／基準價原料倒掛（僅加工廠）：直降 0% 全面停工止血
            severe_days = sum(1 for pt in dq if pt.is_severe_loss) if dq else 0
            severe_track_ok = (
                bool(dq)
                and has_processing
                and days_since_up >= severe_grace_days
                and severe_days >= severe_trigger
            )

            local_band = city.market.current_band(gid)
            local_price_pf = city.market.current_price(gid)
            base_px_pf = self._base_prices.get(gid, Fraction(0))
            cur_ref = city.market.pricing_reference_rate.consumption_of(gid)
            cur_stock_frac = city.city_warehouse.quantity_of(gid).to_fraction()
            extreme_glut = (cur_ref <= 0 and cur_stock_frac > 0) or (
                cur_ref > 0
                and (cur_stock_frac / cur_ref)
                > self._config.mothball_extreme_glut_stock_days
            )
            ext_view = ext_views[gid]

            new_ratio: Fraction | None = None
            if severe_track_ok:
                tier = self._good_tiers.get(gid, 1)
                if tier >= 2:
                    gdq_full = city_sig.get(gid)
                    band_pts = (
                        [pt for pt in gdq_full if pt.day_index > day_index - loss_win]
                        if gdq_full
                        else []
                    )
                    chronic_band4_glut = (
                        local_band is PriceBand.BAND_4_GLUT
                        and len(band_pts) >= loss_win
                        and all(pt.band is PriceBand.BAND_4_GLUT for pt in band_pts)
                    )
                    quadrant = classify_good_quadrant(
                        local_band=local_band,
                        extreme_glut=extreme_glut,
                        severe_distress=False,
                        local_tight_ok=False,
                        ext_view=ext_view,
                    )
                    if (
                        quadrant is not MarketQuadrant.TRUE_GLUT
                        and not chronic_band4_glut
                    ):
                        # G33 軌道 ④ 火種底線：2/3 階加工廠非真過剩且非連續 4 級時保留 20%（一檔）火種與原料採購訊號
                        new_ratio = band_step
                    else:
                        new_ratio = Fraction(0)
                else:
                    new_ratio = Fraction(0)
            else:
                last_down = self._group_last_down_day(cid, gid, group_ws)
                price_floor_bleed_ok = False
                if pf_enabled and base_px_pf > 0:
                    pf_grace = self._config.price_floor_stop_bleed_grace_days
                    pf_cd = self._config.price_floor_stop_bleed_cooldown_days
                    pf_days_trig = self._config.price_floor_stop_bleed_days_trigger
                    floor_line = base_px_pf * self._config.price_floor_stop_bleed_ratio_of_base
                    stock_above_pf = (cur_ref <= 0 and cur_stock_frac > 0) or (
                        cur_ref > 0
                        and (cur_stock_frac / cur_ref)
                        > self._config.price_floor_stop_bleed_min_stock_days
                    )
                    if (
                        days_since_up >= pf_grace
                        and (last_down is None or (day_index - last_down) >= pf_cd)
                        and local_price_pf <= floor_line
                        and stock_above_pf
                    ):
                        gdq_pf = city_sig.get(gid)
                        floor_days = (
                            sum(
                                1
                                for pt in gdq_pf
                                if pt.day_index > day_index - loss_win and pt.price <= floor_line
                            )
                            if gdq_pf
                            else 0
                        )
                        if floor_days >= pf_days_trig:
                            price_floor_bleed_ok = True
                if not price_floor_bleed_ok:
                    if not dq:
                        continue
                    if last_down is not None and (day_index - last_down) < cooldown_days:
                        continue
                    if days_since_up < mild_grace_days:
                        continue
                    mild_days = sum(1 for pt in dq if pt.is_mild_loss)
                    if mild_days < mild_trigger:
                        continue

                    reserve_money_raw = Money.from_fraction(
                        self._config.city_wallet_safety_reserve,
                        city.config.money_scale,
                        rounding=MoneyRounding.CITY_RECEIVES,
                    ).raw
                    city_lord_cash_distressed = (
                        self._config.workshop_cash_distress_stop_loss_enabled
                        and self._config.city_wallet_gate_enabled
                        and city.ledger.balance_of(city.city_lord_account).raw < reserve_money_raw
                    )
                    chronic_actual_loss_bypass = (
                        self._config.workshop_cash_distress_stop_loss_enabled
                        and self._config.workshop_chronic_loss_bypass_glut_days > 0
                        and mild_days >= self._config.workshop_chronic_loss_bypass_glut_days
                        and local_band not in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                        and not ext_view.consumer_is_shortage
                    )

                    if not (city_lord_cash_distressed or chronic_actual_loss_bypass):
                        gdq_full = city_sig.get(gid)
                        band_pts = (
                            [pt for pt in gdq_full if pt.day_index > day_index - loss_win]
                            if gdq_full
                            else []
                        )
                        chronic_band4_glut = (
                            local_band is PriceBand.BAND_4_GLUT
                            and len(band_pts) >= loss_win
                            and all(pt.band is PriceBand.BAND_4_GLUT for pt in band_pts)
                        )
                        if not chronic_band4_glut:
                            continue

                        quadrant = classify_good_quadrant(
                            local_band=local_band,
                            extreme_glut=extreme_glut,
                            severe_distress=False,
                            local_tight_ok=False,
                            ext_view=ext_view,
                        )
                        if quadrant is not MarketQuadrant.TRUE_GLUT:
                            continue

                # 狀態 ③ 全區真過剩 或 城主現金警戒／長期實虧止血／貼地止血：每次溫和降 1 檔（20%），可一路降至 0%
                new_ratio = max(Fraction(0), cur_ratio - band_step)

            if new_ratio is None or new_ratio >= cur_ratio:
                continue

            city.set_owner_good_capacity_ratio(
                owner_account=city.city_lord_account,
                good_id=gid,
                capacity_ratio=new_ratio,
                day=day_index,
            )
            city_loss_map.setdefault(gid, deque()).clear()
            step_down_map[gid] = day_index

            last_up_ev = step_up_map.get(gid)
            was_stepped_up_recently = (
                last_up_ev is not None
                and (day_index - last_up_ev) <= self._config.ping_pong_window_days
            )
            stats.workshop_mothballed_total += 1
            stats.workshop_mothballed_by_good[gid] = (
                stats.workshop_mothballed_by_good.get(gid, 0) + 1
            )
            if new_ratio == 0:
                stats.workshop_stopped_zero_total += 1
            if was_stepped_up_recently:
                stats.ping_pong_events += 1
            self._events.append(
                CityExpansionEvent(
                    day_index=day_index,
                    city_id=cid,
                    kind="workshop_mothballed",
                    target_id=f"{cid}:{gid}",
                    good_id=gid,
                    tier=self._good_tiers.get(gid, 1),
                    is_ping_pong=was_stepped_up_recently,
                    capacity_ratio=new_ratio,
                )
            )

    def _run_step9_2_capacity_step_up(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
        ext_views: Mapping[str, ExternalGoodView],
    ) -> None:
        cid = city.city_id
        stats = self._get_city_stats(cid)
        reopen_cd = self._config.workshop_reopen_cooldown_days
        emergency_cd = self._config.workshop_t1_emergency_reopen_cooldown_days
        min_buf = self._config.reopen_min_input_buffer_days
        band_step = self._config.workshop_capacity_band_step

        group_by_good: dict[str, list[WorkshopState]] = {}
        for ws in city.workshops:
            if ws.is_city_owned:
                group_by_good.setdefault(ws.output_good_id, []).append(ws)

        city_loss_map = self._group_loss_history.setdefault(cid, {})
        step_up_map = self._last_step_up_by_city_good.setdefault(cid, {})
        step_down_map = self._last_step_down_by_city_good.get(cid, {})
        full_cd_map = self._last_ws_full_or_start_by_city_good.setdefault(cid, {})

        for gid in sorted(group_by_good.keys()):
            group_ws = group_by_good[gid]
            cur_ratio = max(ws.effective_capacity_ratio for ws in group_ws)
            if cur_ratio >= Fraction(1):
                continue

            real_band = city.market.current_band(gid)
            real_price = city.market.current_price(gid)
            cur_ref = city.market.pricing_reference_rate.consumption_of(gid)
            if real_band is PriceBand.BAND_4_GLUT or cur_ref <= 0:
                continue
            if (
                self._config.price_floor_stop_bleed_enabled
                and real_band is not PriceBand.BAND_0_CRITICAL
            ):
                pf_reopen_min_r = self._config.price_floor_reopen_min_price_ratio_of_base
                pf_base_re = self._base_prices.get(gid, Fraction(0))
                if pf_reopen_min_r > 0 and pf_base_re > 0:
                    if real_price < pf_base_re * pf_reopen_min_r:
                        continue

            has_processing = any(len(ws.full_input_demands) > 0 for ws in group_ws)
            is_t1_no_input = not has_processing

            if cur_ratio == 0:
                # 僅「完全停工 0% 之 T1 無原料農礦且亮 0 級嚴重紅燈」方享 7 天緊急喚醒；其餘等 21 天
                eff_cd = (
                    emergency_cd
                    if (is_t1_no_input and real_band is PriceBand.BAND_0_CRITICAL)
                    else reopen_cd
                )
            else:
                # 尚在運轉之減產中產能（20～80%）遇 0/1 級缺貨可 7 天快速回檔
                eff_cd = (
                    emergency_cd
                    if real_band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                    else reopen_cd
                )

            last_down = self._group_last_down_day(cid, gid, group_ws)
            last_up_ev = step_up_map.get(gid)
            last_change: int | None = last_down
            if last_up_ev is not None and (last_change is None or last_up_ev > last_change):
                last_change = last_up_ev
            if last_change is None:
                cand_down = step_down_map.get(gid)
                last_change = cand_down
            if last_change is not None and (day_index - last_change) < eff_cd:
                continue

            next_ratio = min(Fraction(1), cur_ratio + band_step)

            # 加工原料至少須備妥目標新檔位之安全備料天數
            sum_inp_raw: dict[str, int] = {}
            for ws in group_ws:
                for inp_gid, full_q in ws.full_input_demands:
                    sum_inp_raw[inp_gid] = sum_inp_raw.get(inp_gid, 0) + full_q.raw

            qty_scale = city.config.qty_scale
            inputs_ready = True
            for inp_gid, full_inp_raw in sum_inp_raw.items():
                needed_buf = Fraction(full_inp_raw, qty_scale) * next_ratio * min_buf
                if city.city_warehouse.quantity_of(inp_gid).to_fraction() < needed_buf:
                    inputs_ready = False
                    break
            if not inputs_ready:
                continue

            rep_ws = group_ws[0]
            if not self._passes_conservative_margin(
                city=city,
                worker_class=rep_ws.worker_class,
                max_workers=rep_ws.max_workers,
                full_output_qty=rep_ws.full_output_qty,
                full_input_demands=rep_ws.full_input_demands,
                expected_sell_price=real_price,
                tier=rep_ws.tier,
            ):
                continue

            real_stock_days = city.city_warehouse.quantity_of(gid).to_fraction() / cur_ref
            ext_view = ext_views[gid]
            local_destock_ok = real_stock_days <= self._config.reopen_local_max_stock_days
            export_early_ok = (
                ext_view.consumer_is_shortage
                and not ext_view.producer_is_glutted
                and real_stock_days <= self._config.reopen_export_max_stock_days
            )
            if not (local_destock_ok or export_early_ok):
                continue

            city.set_owner_good_capacity_ratio(
                owner_account=city.city_lord_account,
                good_id=gid,
                capacity_ratio=next_ratio,
                day=day_index,
            )
            city_loss_map.setdefault(gid, deque()).clear()
            step_up_map[gid] = day_index
            if next_ratio >= Fraction(1):
                full_cd_map[gid] = day_index

            stats.workshop_reopened_total += 1
            stats.workshop_reopened_by_good[gid] = (
                stats.workshop_reopened_by_good.get(gid, 0) + 1
            )
            self._events.append(
                CityExpansionEvent(
                    day_index=day_index,
                    city_id=cid,
                    kind="workshop_reopened",
                    target_id=f"{cid}:{gid}",
                    good_id=gid,
                    tier=self._good_tiers.get(gid, 1),
                    capacity_ratio=next_ratio,
                )
            )

    def _run_step9_3_housing_expansion(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
    ) -> None:
        cm = city.construction_manager
        if cm is None:
            return
        pop_cfg = city.config.population_flow_config
        poor_sat = city.satisfactions[ResidentClass.POOR]
        if poor_sat <= pop_cfg.migration_threshold:
            return
        if cm.has_gathering_city_housing():
            return
        fallback_ratio = self._config.lord_fallback_housing_occupancy_ratio
        use_fallback_net = fallback_ratio is not None
        if use_fallback_net and cm.has_in_progress_merchant_housing():
            return

        total_pop = sum(city.populations.values())
        potential_beds = city.total_beds + cm.counted_in_progress_housing_beds()
        min_occ_req = self._config.housing_min_actual_occupancy_ratio
        if use_fallback_net and fallback_ratio > min_occ_req:
            min_occ_req = fallback_ratio
        if (
            potential_beds > 0
            and Fraction(total_pop, potential_beds) < min_occ_req
        ):
            return

        open_poor_vac = 0
        employed_poor = 0
        for ws in city.workshops:
            if ws.worker_class is ResidentClass.POOR:
                act = ws.active_workers
                employed_poor += act
                if not ws.is_mothballed:
                    vac = ws.effective_max_workers - act
                    if vac > 0:
                        open_poor_vac += vac
        in_prog_poor_vac = cm.counted_in_progress_workshop_vacancies_by_class().get(
            ResidentClass.POOR, 0
        )
        unemployed_poor = max(
            0, city.populations.get(ResidentClass.POOR, 0) - employed_poor
        )
        net_ext_poor_vac = max(0, open_poor_vac + in_prog_poor_vac - unemployed_poor)

        max_mig_horizon = _floor_fraction_to_int(
            (poor_sat - pop_cfg.migration_threshold)
            * pop_cfg.migration_speed_per_point
            * Fraction(self._config.housing_lookahead_days, 1)
        )
        projected_pop = total_pop + min(net_ext_poor_vac, max_mig_horizon)

        qty_scale = city.config.qty_scale
        money_scale = city.config.money_scale
        req_mats = {
            gid: Quantity.from_fraction_ceil(qty_frac, qty_scale)
            for gid, qty_frac in self._config.housing_build_materials.items()
        }
        cash_cost = _compute_cash_cost_money(
            required_materials=self._config.housing_build_materials,
            base_prices=self._base_prices,
            ratio=(
                self._config.housing_construction_cash_cost_ratio_of_materials
                if self._config.housing_construction_cash_cost_ratio_of_materials
                is not None
                else self._config.construction_cash_cost_ratio_of_materials
            ),
            money_scale=money_scale,
        )

        stats = self._get_city_stats(city.city_id)
        trigger_ratio = self._config.housing_occupancy_trigger_ratio
        if use_fallback_net and fallback_ratio > trigger_ratio:
            trigger_ratio = fallback_ratio
        started_now = 0
        max_new = self._config.housing_max_new_per_review

        while (
            (
                max_new == UNLIMITED_HOUSING_PER_REVIEW
                or started_now < max_new
            )
            and not cm.has_gathering_city_housing()
            and (
                potential_beds == 0
                or Fraction(projected_pop, potential_beds) >= trigger_ratio
            )
        ):
            if self._config.city_wallet_gate_enabled:
                reserve_money = Money.from_fraction(
                    self._config.city_wallet_safety_reserve,
                    cash_cost.scale,
                    rounding=MoneyRounding.CITY_RECEIVES,
                )
                if city.ledger.balance_of(city.city_lord_account) < (
                    cash_cost + reserve_money
                ):
                    stats.housing_wallet_gate_skips += 1
                    break
            proj = city.start_housing_construction(
                owner_account=city.city_lord_account,
                owner_warehouse=city.city_warehouse,
                beds=self._config.housing_standard_beds,
                required_materials=req_mats,
                base_prices=self._base_prices,
                total_build_days=self._config.housing_build_days,
                cash_cost=cash_cost,
                round_index=day_index,
                prefer_outer_suburb=use_fallback_net,
            )
            assert proj.housing_spec is not None
            ring_val = proj.housing_spec.zone_ring.value
            potential_beds += proj.housing_spec.beds
            started_now += 1
            stats.housing_started_total += 1
            stats.housing_started_by_ring[ring_val] = (
                stats.housing_started_by_ring.get(ring_val, 0) + 1
            )
            stats.construction_cash_cost_raw += cash_cost.raw
            self._events.append(
                CityExpansionEvent(
                    day_index=day_index,
                    city_id=city.city_id,
                    kind="housing_started",
                    target_id=proj.project_id,
                    zone_ring=ring_val,
                    cash_cost_raw=cash_cost.raw,
                )
            )

    def _run_step9_4_workshop_expansion(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
        ext_views: Mapping[str, ExternalGoodView],
    ) -> None:
        cm = city.construction_manager
        if cm is None:
            return
        cid = city.city_id
        stats = self._get_city_stats(cid)

        # 統計當前各就業階層未就業人數與「既有開放職缺(依有效減產上限) + 納入 AI 視野之在建工坊滿編職缺」
        employed_by_class: dict[ResidentClass, int] = {
            cls: 0 for cls in EMPLOYABLE_CLASSES
        }
        open_vac_by_class: dict[ResidentClass, int] = {
            cls: 0 for cls in EMPLOYABLE_CLASSES
        }
        city_ws_by_good: dict[str, list[WorkshopState]] = {}
        for ws in city.workshops:
            wcls = ws.worker_class
            act = ws.active_workers
            employed_by_class[wcls] += act
            if not ws.is_mothballed:
                vac = ws.effective_max_workers - act
                if vac > 0:
                    open_vac_by_class[wcls] += vac
            if ws.is_city_owned:
                city_ws_by_good.setdefault(ws.output_good_id, []).append(ws)

        unemployed_by_class: dict[ResidentClass, int] = {
            cls: max(0, city.populations.get(cls, 0) - employed_by_class[cls])
            for cls in EMPLOYABLE_CLASSES
        }
        in_prog_vac = cm.counted_in_progress_workshop_vacancies_by_class()
        committed_vac_by_class: dict[ResidentClass, int] = {
            cls: open_vac_by_class[cls] + in_prog_vac.get(cls, 0)
            for cls in EMPLOYABLE_CLASSES
        }

        city_sig = self._good_signal_history.get(cid, {})
        city_loss_map = self._group_loss_history.get(cid, {})
        full_cd_map = self._last_ws_full_or_start_by_city_good.get(cid, {})
        candidates: list[tuple[Fraction, str, WorkshopRecipeBlueprint]] = []

        for gid in sorted(city.market.specialty_goods):
            bp = self._recipes_by_output.get(gid)
            if bp is None:
                continue
            if not self._config.lord_allow_higher_tier_workshops and bp.tier > 1:
                self._record_ws_skip(cid, gid, "lord_t1_only")
                continue

            city_ws_for_good = city_ws_by_good.get(gid, ())

            # 1. 先復滿再蓋新：既有該貨群組未達 100% 滿編檔位時，嚴禁同時蓋新廠
            if city_ws_for_good:
                cur_ratio = max(ws.effective_capacity_ratio for ws in city_ws_for_good)
                if cur_ratio < Fraction(1):
                    self._record_ws_skip(cid, gid, "not_full_capacity")
                    continue

            # 2. 本城尚有同貨城市工坊在籌料／施工中，絕不重複立項
            if cm.has_in_progress_city_workshop_for_good(gid):
                self._record_ws_skip(cid, gid, "already_building")
                continue

            local_band = city.market.current_band(gid)
            local_price = city.market.current_price(gid)
            base_px = self._base_prices[gid]

            # 3. 競爭對手檢核：無視缺料空殼，僅認對手正式 BUILDING 施工廠；若公開碼頭依然 0/1 級缺貨則照搶
            if cm.has_rival_building_workshop_for_good(gid) and local_band not in (
                PriceBand.BAND_0_CRITICAL,
                PriceBand.BAND_1_SHORTAGE,
            ):
                self._record_ws_skip(cid, gid, "rival_building")
                continue

            # 4. 熱度調適冷卻期：滾燙急缺用 14 天高頻小步接力，一般緊缺等 28 天
            is_hot_shortage = (
                local_band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                and local_price >= base_px * self._config.hot_shortage_price_ratio_of_base
            )
            eff_cd = (
                self._config.workshop_hot_expansion_cooldown_days
                if is_hot_shortage
                else self._config.workshop_expansion_cooldown_days
            )
            last_event_day: int | None = full_cd_map.get(gid)
            for ws in city_ws_for_good:
                ws_ref = max(
                    ws.completed_day,
                    ws.last_reopened_day if ws.last_reopened_day is not None else 0,
                )
                if last_event_day is None or ws_ref > last_event_day:
                    last_event_day = ws_ref
            if last_event_day is not None and (day_index - last_event_day) < eff_cd:
                self._record_ws_skip(cid, gid, "cooldown")
                continue

            # 5. 既有城市工坊體檢：在職率 >= 80% 且近視窗整體必須賺錢（賠錢生意不擴張）
            if city_ws_for_good:
                sum_active = sum(ws.active_workers for ws in city_ws_for_good)
                sum_cap = sum(ws.effective_max_workers for ws in city_ws_for_good)
                if (
                    sum_cap <= 0
                    or Fraction(sum_active, sum_cap)
                    < self._config.existing_workshop_min_occupancy_ratio
                ):
                    self._record_ws_skip(cid, gid, "low_occupancy")
                    continue
                gdq_loss = city_loss_map.get(gid)
                sig_win = self._config.signal_window_days
                if gdq_loss:
                    recent_losses = [
                        pt for pt in gdq_loss if pt.day_index > day_index - sig_win
                    ]
                    if recent_losses and sum(
                        (pt.actual_profit for pt in recent_losses), Fraction(0)
                    ) < Fraction(0):
                        self._record_ws_skip(cid, gid, "recent_loss")
                        continue

            # 6. 高級商人真實需求訊號（自家帳本為主＋產地×銷地交叉過濾缺船）
            high_px_line = base_px * self._config.high_price_ratio_of_base
            gdq_full = city_sig.get(gid)
            sig_win = self._config.signal_window_days
            hist = (
                [pt for pt in gdq_full if pt.day_index > day_index - sig_win]
                if gdq_full
                else []
            )
            if hist:
                avg_local_px = sum(
                    (pt.price for pt in hist), Fraction(0)
                ) / Fraction(len(hist), 1)
                band01_days = sum(
                    1
                    for pt in hist
                    if pt.band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                )
                net_decreasing = len(hist) >= 2 and hist[-1].stock_raw < hist[0].stock_raw
            else:
                avg_local_px = local_price
                band01_days = (
                    1
                    if local_band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                    else 0
                )
                net_decreasing = False

            cur_ref = city.market.pricing_reference_rate.consumption_of(gid)
            cur_stock_frac = city.city_warehouse.quantity_of(gid).to_fraction()
            cur_stock_days = cur_stock_frac / cur_ref if cur_ref > 0 else None

            local_tight_ok = avg_local_px >= high_px_line
            if not local_tight_ok and hist:
                if (
                    Fraction(band01_days, len(hist))
                    > self._config.local_shortage_band_day_ratio
                ):
                    local_tight_ok = True
            if (
                not local_tight_ok
                and cur_stock_days is not None
                and cur_stock_days <= self._config.local_tight_stock_days
                and net_decreasing
                and local_price >= base_px
            ):
                local_tight_ok = True

            ext_view = ext_views[gid]
            if city_ws_for_good:
                # 已有廠之城市：必須自家碼頭親眼見緊，且若產地普遍爆倉則判為缺船不擴建（除非自己 0/1 級缺）
                if not local_tight_ok:
                    self._record_ws_skip(cid, gid, "not_locally_tight")
                    continue
                if ext_view.producer_is_glutted and local_band not in (
                    PriceBand.BAND_0_CRITICAL,
                    PriceBand.BAND_1_SHORTAGE,
                ):
                    self._record_ws_skip(cid, gid, "producer_glut")
                    continue
            else:
                # 0→1 開荒特例：先過 35 天海運暖機（除非自己已亮 0/1 級急缺），並以銷地缺口且產地未爆倉為據
                if (
                    day_index < self._config.startup_zero_to_one_warmup_days
                    and local_band
                    not in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                ):
                    self._record_ws_skip(cid, gid, "startup_warmup")
                    continue
                if cur_stock_days is not None:
                    eff_local_days = cur_stock_days
                else:
                    _, _, hyp_days = self._hypothetical_price_and_days_for_workshop(
                        city=city,
                        good_id=gid,
                        extra_full_output_qty=bp.full_output_qty,
                    )
                    eff_local_days = hyp_days
                startup_ext_ok = (
                    ext_view.consumer_is_shortage
                    and not ext_view.producer_is_glutted
                    and eff_local_days <= self._config.export_local_max_stock_days
                )
                if not (local_tight_ok or startup_ext_ok):
                    self._record_ws_skip(cid, gid, "startup_no_demand")
                    continue

            # 7. 上游原料防斷供（本城不 0 級，且若已知上游產地全數 0 級斷供先踩煞車）＋ 保守毛利驗算
            upstream_blocked = False
            for inp_gid, _ in bp.full_input_demands:
                inp_local_band = city.market.current_band(inp_gid)
                if inp_local_band is PriceBand.BAND_0_CRITICAL:
                    upstream_blocked = True
                    break
                inp_ext_view = ext_views.get(inp_gid)
                if (
                    inp_ext_view is not None
                    and inp_ext_view.producer_all_band0_critical
                    and inp_local_band not in (PriceBand.BAND_3_SURPLUS, PriceBand.BAND_4_GLUT)
                ):
                    upstream_blocked = True
                    break
            if upstream_blocked:
                self._record_ws_skip(cid, gid, "upstream_shortage")
                continue

            if city_ws_for_good:
                expected_sell_px = local_price
            else:
                _, expected_sell_px, _ = self._hypothetical_price_and_days_for_workshop(
                    city=city,
                    good_id=gid,
                    extra_full_output_qty=bp.full_output_qty,
                )

            if not self._passes_conservative_margin(
                city=city,
                worker_class=bp.worker_class,
                max_workers=bp.max_workers,
                full_output_qty=bp.full_output_qty,
                full_input_demands=bp.full_input_demands,
                expected_sell_price=expected_sell_px,
                tier=bp.tier,
            ):
                self._record_ws_skip(cid, gid, "margin_too_low")
                continue

            priority = compute_expansion_priority_score(
                avg_local_price=avg_local_px,
                base_price=base_px,
                ext_view=ext_view,
                config=self._advisor_cfg,
            )
            candidates.append((priority, gid, bp))

        if not candidates:
            return

        # 依優先度由高至低（同分按 good_id 字典序）逐一審核勞力接班與核准
        candidates.sort(key=lambda item: (-item[0], item[1]))
        pop_cfg = city.config.population_flow_config
        sat_cfg = city.config.satisfaction_config
        total_pop = sum(city.populations.values())
        potential_beds = city.total_beds + cm.counted_in_progress_housing_beds()
        qty_scale = city.config.qty_scale
        money_scale = city.config.money_scale

        for _, gid, bp in candidates:
            cls = bp.worker_class
            net_unemployed = unemployed_by_class[cls] - committed_vac_by_class[cls]
            labor_ok = net_unemployed > 0

            if not labor_ok:
                if cls is ResidentClass.POOR:
                    committed_poor_deficit = max(
                        0, committed_vac_by_class[cls] - unemployed_by_class[cls]
                    )
                    free_beds_after = potential_beds - total_pop - committed_poor_deficit
                    labor_ok = (
                        free_beds_after > 0
                        and city.satisfactions[ResidentClass.POOR]
                        > pop_cfg.migration_threshold
                    )
                else:
                    lower_cls = (
                        ResidentClass.POOR
                        if cls is ResidentClass.MIDDLE
                        else ResidentClass.MIDDLE
                    )
                    if city.satisfactions[lower_cls] >= sat_cfg.sat_max:
                        lower_pop = city.populations.get(lower_cls, 0)
                        projected_upgrades = _floor_fraction_to_int(
                            Fraction(lower_pop, 1)
                            * pop_cfg.daily_upgrade_rate_cap
                            * Fraction(self._config.upgrade_base_lookahead_days, 1)
                        )
                        committed_deficit = max(
                            0, committed_vac_by_class[cls] - unemployed_by_class[cls]
                        )
                        if (
                            projected_upgrades - committed_deficit
                            >= self._config.upgrade_base_min_people
                        ):
                            labor_ok = True

            if not labor_ok:
                self._record_ws_skip(cid, gid, "no_labor")
                continue

            raw_mats = self._config.workshop_build_materials_by_tier[bp.tier]
            req_mats = {
                m_gid: Quantity.from_fraction_ceil(m_qty, qty_scale)
                for m_gid, m_qty in raw_mats.items()
            }
            cash_cost = _compute_cash_cost_money(
                required_materials=raw_mats,
                base_prices=self._base_prices,
                ratio=self._config.workshop_cash_cost_ratio_for_tier(bp.tier),
                money_scale=money_scale,
            )
            if self._config.city_wallet_gate_enabled:
                reserve_money = Money.from_fraction(
                    self._config.city_wallet_safety_reserve,
                    cash_cost.scale,
                    rounding=MoneyRounding.CITY_RECEIVES,
                )
                if city.ledger.balance_of(city.city_lord_account) < (
                    cash_cost + reserve_money
                ):
                    stats.workshop_wallet_gate_skips += 1
                    self._record_ws_skip(cid, gid, "city_wallet_gate")
                    continue

            proj = city.start_workshop_construction(
                owner_account=city.city_lord_account,
                owner_warehouse=city.city_warehouse,
                worker_class=bp.worker_class,
                max_workers=bp.max_workers,
                output_good_id=bp.output_good_id,
                full_output_qty=bp.full_output_qty,
                full_input_demands=bp.full_input_demands,
                required_materials=req_mats,
                base_prices=self._base_prices,
                total_build_days=self._config.workshop_build_days,
                cash_cost=cash_cost,
                round_index=day_index,
                recipe_id=bp.recipe_id,
                tier=bp.tier,
            )
            self._record_ws_skip(cid, gid, "approved")
            committed_vac_by_class[cls] += bp.max_workers
            stats.workshop_started_total += 1
            stats.workshop_started_by_tier[bp.tier] = (
                stats.workshop_started_by_tier.get(bp.tier, 0) + 1
            )
            stats.workshop_started_by_good[gid] = (
                stats.workshop_started_by_good.get(gid, 0) + 1
            )
            stats.construction_cash_cost_raw += cash_cost.raw
            self._events.append(
                CityExpansionEvent(
                    day_index=day_index,
                    city_id=cid,
                    kind="workshop_started",
                    target_id=proj.project_id,
                    good_id=gid,
                    tier=bp.tier,
                    zone_ring=HousingZoneRing.SUBURB.value,
                    cash_cost_raw=cash_cost.raw,
                )
            )

    def apply_band4_glut_auto_throttle(
        self, city: SingleCitySimulation, *, day_index: int
    ) -> list[str]:
        """針對處於 Band 4 地板價且庫存高於觸發門檻（預設 60 天；零消耗特產採 60 × 日滿產能）之貨物，
        僅將 CITY_LORD / CITY 自營且未封存的工坊自動調降至目標開工率（預設 50%／5000 bps）。
        庫存回落至嚴格低於恢復門檻（預設 35 天或 35 × 日滿產能）時恢復至 100%。
        豁免名單（band4_glut_exempt_goods）內貨物絕不降載，若先前曾降載亦自動恢復。
        PLAYER 與 TRADER 工坊 100% 豁免；已封存工坊亦不覆寫。
        """
        if not self._config.band4_glut_throttle_enabled:
            return []
        cid = city.city_id
        throttled_set = self._band4_glut_throttled.setdefault(cid, set())
        exempt_goods = frozenset(self._config.band4_glut_exempt_goods)
        target_ratio = Fraction(
            self._config.band4_glut_throttle_output_rate_bps, BPS_DENOMINATOR
        )
        trig_days = self._config.band4_glut_throttle_trigger_stock_days
        recov_days = self._config.band4_glut_throttle_recover_stock_days
        zero_mult = self._config.band4_glut_throttle_zero_consume_daily_output_mult
        changed_goods: list[str] = []

        city_ws_by_good: dict[str, list[WorkshopState]] = {}
        for ws in city.workshops:
            if not ws.is_city_owned:
                continue
            city_ws_by_good.setdefault(ws.output_good_id, []).append(ws)

        for gid in sorted(city_ws_by_good.keys()):
            group_ws = city_ws_by_good[gid]
            active_ws = [ws for ws in group_ws if not ws.is_mothballed]
            if not active_ws:
                throttled_set.discard(gid)
                continue
            if gid in exempt_goods:
                if gid in throttled_set:
                    did_restore = False
                    for ws in active_ws:
                        if ws.effective_capacity_ratio == target_ratio:
                            city.set_workshop_capacity_ratio(
                                workshop_id=ws.workshop_id,
                                capacity_ratio=Fraction(1, 1),
                                day=day_index,
                            )
                            did_restore = True
                    throttled_set.discard(gid)
                    if did_restore:
                        changed_goods.append(gid)
                continue
            stock_frac = city.city_warehouse.quantity_of(gid).to_fraction()
            daily_cons = city.market.daily_consumption.consumption_of(gid)
            if daily_cons > 0:
                trigger_stock = daily_cons * Fraction(trig_days, 1)
                recover_stock = daily_cons * Fraction(recov_days, 1)
            else:
                daily_out_cap = sum(
                    (ws.full_output_qty.to_fraction() for ws in group_ws), Fraction(0)
                )
                trigger_stock = daily_out_cap * Fraction(zero_mult, 1)
                recover_stock = daily_out_cap * Fraction(recov_days, 1)

            if gid not in throttled_set:
                local_band = city.market.current_band(gid)
                if (
                    local_band is PriceBand.BAND_4_GLUT
                    and trigger_stock > 0
                    and stock_frac > trigger_stock
                ):
                    did_throttle = False
                    for ws in active_ws:
                        if ws.effective_capacity_ratio > target_ratio:
                            city.set_workshop_capacity_ratio(
                                workshop_id=ws.workshop_id,
                                capacity_ratio=target_ratio,
                                day=day_index,
                            )
                            did_throttle = True
                    if did_throttle:
                        throttled_set.add(gid)
                        changed_goods.append(gid)
            else:
                if stock_frac < recover_stock:
                    did_restore = False
                    for ws in active_ws:
                        if ws.effective_capacity_ratio == target_ratio:
                            city.set_workshop_capacity_ratio(
                                workshop_id=ws.workshop_id,
                                capacity_ratio=Fraction(1, 1),
                                day=day_index,
                            )
                            did_restore = True
                    throttled_set.discard(gid)
                    if did_restore:
                        changed_goods.append(gid)

        return changed_goods

    def on_daily_settlement_step9(
        self,
        world: MultiCityWorld,
        *,
        day_index: int,
        pre_step9_by_city: Mapping[str, PreStep9CitySnapshot],
    ) -> None:
        """每日結算步驟 9：記錄營運損益與市況，執行超額直購與 Band 4 自動降載，再依排定相位對到期城市執行 20% 檔位調控與擴建。"""
        t_start = time.perf_counter()
        try:
            if not self._phases_initialized:
                self.initialize_phases(world.list_city_ids())

            city_ids = world.list_city_ids()
            for cid in city_ids:
                city = world.get_city(cid)
                self._record_daily_city_observations(
                    city=city,
                    day_index=day_index,
                    pre_step9=pre_step9_by_city[cid],
                )
                if self._config.excess_market_direct_buy_enabled:
                    safety_reserve_raw = (
                        Money.from_fraction(
                            self._config.city_wallet_safety_reserve,
                            city.config.money_scale,
                            rounding=MoneyRounding.CITY_RECEIVES,
                        ).raw
                        if self._config.city_wallet_gate_enabled
                        else 0
                    )
                    city.settle_excess_market_direct_buys(
                        day_index=day_index,
                        max_base_ratio=self._config.excess_market_direct_buy_max_base_ratio,
                        safety_reserve_raw=safety_reserve_raw,
                    )
                if self._config.band4_glut_throttle_enabled:
                    self.apply_band4_glut_auto_throttle(city, day_index=day_index)

            if not self._config.enabled:
                return

            interval = self._config.decision_interval_days
            due_cities = [
                cid
                for cid in city_ids
                if (day_index - 1) % interval == self._city_phases[cid]
            ]
            if not due_cities:
                return

            max_age_ticks = self._config.intel_max_age_days * world.config.ticks_per_day
            is_realtime = isinstance(self._intel_provider, RealtimeMarketIntelProvider)
            shared_raw_intel = (
                self._intel_provider.get_all_city_intel(
                    world,
                    observer_port_id=due_cities[0],
                    current_tick=world.current_tick,
                )
                if is_realtime
                else None
            )

            for cid in due_cities:
                city = world.get_city(cid)
                if city.construction_manager is None:
                    continue
                raw_intels = (
                    shared_raw_intel
                    if shared_raw_intel is not None
                    else self._intel_provider.get_all_city_intel(
                        world,
                        observer_port_id=cid,
                        current_tick=world.current_tick,
                    )
                )
                fresh_ext = filter_fresh_external_intels(
                    raw_intels,
                    observer_port_id=cid,
                    current_tick=world.current_tick,
                    max_age_ticks=max_age_ticks,
                )

                # 本城週檢內只分析一次所需各貨外港交叉視圖，避免重複計算降低每日運算負擔
                goods_to_eval = set(city.tracked_goods)
                for ws in city.workshops:
                    if ws.is_city_owned:
                        goods_to_eval.add(ws.output_good_id)
                        for inp_gid, _ in ws.full_input_demands:
                            goods_to_eval.add(inp_gid)
                for sg in city.market.specialty_goods:
                    goods_to_eval.add(sg)
                    bp = self._recipes_by_output.get(sg)
                    if bp is not None:
                        for inp_gid, _ in bp.full_input_demands:
                            goods_to_eval.add(inp_gid)

                ext_views: dict[str, ExternalGoodView] = {
                    gid: analyze_external_good_view(
                        gid,
                        base_price=self._base_prices[gid],
                        fresh_external_intels=fresh_ext,
                        config=self._advisor_cfg,
                    )
                    for gid in sorted(goods_to_eval)
                    if gid in self._base_prices
                }

                self._run_step9_1_capacity_step_down(
                    city=city, day_index=day_index, ext_views=ext_views
                )
                self._run_step9_2_capacity_step_up(
                    city=city, day_index=day_index, ext_views=ext_views
                )
                self._run_step9_3_housing_expansion(city=city, day_index=day_index)
                self._run_step9_4_workshop_expansion(
                    city=city, day_index=day_index, ext_views=ext_views
                )
        finally:
            self._d1_elapsed_seconds_total += time.perf_counter() - t_start
