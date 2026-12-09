"""D1 每週錯開城市動態擴建、住宅三圈選址、工坊封存與免費重啟決策引擎。

規格依據：
- docs/design/economy_v9.md §5.2（建造需求不併入 daily_consumption；重啟評估使用假設重啟後預估參考規模）
- docs/design/economy_v9.md §6（封存即時遣散 active_workers 歸零；新建／重啟以 active_workers=0 開啟隔日自然補職）
- docs/design/economy_v9.md §8.2～§8.7（施工紀律、確定性週檢錯開、三圈住宅擴建、雙軌早鳥工坊擴建、分級封存與免費優先重啟）
- docs/design/economy_v9.md §10（Ping-Pong 震盪遙測與 L3B 四大驗收指標）
"""

from __future__ import annotations

import random
from collections import deque
from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.construction import ConstructionKind, HousingZoneRing
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import AccountType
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


def _floor_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return val.numerator // val.denominator


@dataclass(frozen=True)
class CityExpansionConfig:
    """L3B D1 城市動態擴建、封存與重啟完整參數設定（全部集中於 data/economy_rules.json，零 magic number）。"""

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
    workshop_expansion_cooldown_days: int
    existing_workshop_min_occupancy_ratio: Fraction
    signal_window_days: int
    high_price_ratio_of_base: Fraction
    local_shortage_band_day_ratio: Fraction
    local_tight_stock_days: Fraction
    export_local_max_stock_days: Fraction
    external_shortage_port_ratio: Fraction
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

    def __post_init__(self) -> None:
        if not isinstance(self.enabled, bool):
            raise TypeError("enabled must be bool")
        if self.decision_interval_days < 1:
            raise ValueError(
                f"decision_interval_days must be >= 1, got {self.decision_interval_days}"
            )
        if not isinstance(self.city_wallet_gate_enabled, bool):
            raise TypeError("city_wallet_gate_enabled must be bool")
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
        if self.housing_max_new_per_review < 1:
            raise ValueError("housing_max_new_per_review must be >= 1")
        if self.city_safety_reserve_days < 0 or self.player_safety_reserve_days < 0:
            raise ValueError("safety_reserve_days must be >= 0")
        if self.buy_order_price_multiplier <= 0:
            raise ValueError("buy_order_price_multiplier must be > 0")
        if (
            self.housing_buy_order_priority_rank < 0
            or self.workshop_buy_order_priority_rank <= self.housing_buy_order_priority_rank
        ):
            raise ValueError("Invalid buy_order_priority_rank ordering")
        if self.housing_build_days < 1 or self.workshop_build_days < 1:
            raise ValueError("build_days must be >= 1")
        if self.construction_cash_cost_ratio_of_materials < 0:
            raise ValueError("construction_cash_cost_ratio_of_materials must be >= 0")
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
        if self.workshop_expansion_cooldown_days < 0:
            raise ValueError("workshop_expansion_cooldown_days must be >= 0")
        if not (0 < self.existing_workshop_min_occupancy_ratio <= 1):
            raise ValueError("existing_workshop_min_occupancy_ratio must be in (0, 1]")
        if self.signal_window_days < 1:
            raise ValueError("signal_window_days must be >= 1")
        if self.high_price_ratio_of_base < 1:
            raise ValueError("high_price_ratio_of_base must be >= 1")
        if not (0 < self.local_shortage_band_day_ratio <= 1):
            raise ValueError("local_shortage_band_day_ratio must be in (0, 1]")
        if self.local_tight_stock_days < 0 or self.export_local_max_stock_days < 0:
            raise ValueError("stock day thresholds must be >= 0")
        if not (0 < self.external_shortage_port_ratio <= 1):
            raise ValueError("external_shortage_port_ratio must be in (0, 1]")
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


@dataclass(frozen=True)
class WorkshopRecipeBlueprint:
    """標準化小棟工坊之擴建配方規格（依產品貨物編號索引）。"""

    output_good_id: str
    tier: int
    worker_class: ResidentClass
    max_workers: int
    full_output_qty: Quantity
    full_input_demands: tuple[tuple[str, Quantity], ...] = ()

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


@dataclass(frozen=True)
class CityD1Summary:
    """單一城市累積 D1 動態擴建／封存／重啟遙測快照。"""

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


@dataclass(frozen=True)
class CityExpansionTelemetry:
    """全海圖 D1 動態決策累積遙測快照。"""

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


@dataclass(frozen=True)
class _DailyLossPoint:
    day_index: int
    is_mild_loss: bool
    is_severe_loss: bool


@dataclass(frozen=True)
class _DailyGoodSignalPoint:
    day_index: int
    price: Fraction
    band: PriceBand
    stock_raw: int


@dataclass(frozen=True)
class _ExternalGoodSignal:
    has_intel: bool
    weighted_avg_price: Fraction
    shortage_ratio: Fraction
    is_shortage: bool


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
    workshop_mothballed_by_good: dict[str, int] = field(default_factory=dict)
    workshop_reopened_by_good: dict[str, int] = field(default_factory=dict)
    ping_pong_events: int = 0
    construction_cash_cost_raw: int = 0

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
            workshop_mothballed_by_good=dict(
                sorted(self.workshop_mothballed_by_good.items())
            ),
            workshop_reopened_by_good=dict(
                sorted(self.workshop_reopened_by_good.items())
            ),
            ping_pong_events=self.ping_pong_events,
            construction_cash_cost_raw=self.construction_cash_cost_raw,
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
    """每週確定性錯開之城市動態擴建（住宅＋雙軌工坊）、分級封存與免費重啟控制器。"""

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
        self._ws_loss_history: dict[str, deque[_DailyLossPoint]] = {}
        self._good_signal_history: dict[str, dict[str, deque[_DailyGoodSignalPoint]]] = {}
        self._last_mothball_day_by_city_good: dict[str, dict[str, int]] = {}
        self._last_ws_start_or_reopen_by_city_good: dict[str, dict[str, int]] = {}
        self._stats_by_city: dict[str, _MutableCityD1Stats] = {}
        self._events: list[CityExpansionEvent] = []

    @property
    def config(self) -> CityExpansionConfig:
        return self._config

    @property
    def stagger_seed(self) -> int:
        return self._stagger_seed

    @property
    def events(self) -> tuple[CityExpansionEvent, ...]:
        return tuple(self._events)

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
            ping_pong_events=pp_tot,
            construction_cash_cost_raw=cash_raw,
            by_city=by_city,
        )

    def _record_daily_city_observations(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
        pre_step9: PreStep9CitySnapshot,
    ) -> None:
        """每日記錄城市工坊損益、貨物市場歷史訊號與步驟 8 完工事件（即使非該城週檢日亦每日記錄）。"""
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
                    if proj.owner_account.account_type is AccountType.CITY:
                        cd_map = self._last_ws_start_or_reopen_by_city_good.setdefault(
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

        # 2. 記錄城市未封存且 locked_workers > 0 工坊之當日營運損益（0 人空廠絕不計虧損；輕微虧損於保護期內不計）
        ws_by_id = {ws.workshop_id: ws for ws in city.workshops}
        loss_win = self._config.loss_window_days
        for rec in pre_step9.settlement.workshop_records:
            ws = ws_by_id.get(rec.workshop_id)
            if ws is None or ws.owner_account.account_type is not AccountType.CITY:
                continue
            dq = self._ws_loss_history.setdefault(ws.workshop_id, deque())
            while dq and dq[0].day_index <= day_index - loss_win:
                dq.popleft()
            if rec.locked_workers <= 0:
                continue

            locked_price = pre_step9.locked_prices.get(
                rec.output_good_id, self._base_prices.get(rec.output_good_id, Fraction(0))
            )
            revenue = rec.output_quantity.to_fraction() * locked_price
            total_cost = rec.material_cost.to_fraction() + rec.wages_paid.to_fraction()
            profit = revenue - total_cost

            last_reopen = ws.last_reopened_day if ws.last_reopened_day is not None else 0
            start_ref = max(ws.completed_day, last_reopen)
            days_since_start = day_index - start_ref
            is_processing = len(ws.full_input_demands) > 0

            is_mild_loss = (
                days_since_start > self._config.workshop_post_start_grace_days
                and profit < 0
            )
            is_severe_loss = False
            if is_processing and profit < 0:
                if rec.output_quantity.raw == 0 and rec.wages_paid.raw > 0:
                    is_severe_loss = True
                elif (
                    total_cost > 0
                    and (profit / total_cost) < self._config.severe_loss_margin_threshold
                ):
                    is_severe_loss = True

            dq.append(
                _DailyLossPoint(
                    day_index=day_index,
                    is_mild_loss=is_mild_loss,
                    is_severe_loss=is_severe_loss,
                )
            )

        # 3. 記錄各貨物近 max(signal_window_days, loss_window_days) 天市場價格、燈號與庫存趨勢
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

    def _compute_external_signal(
        self,
        *,
        good_id: str,
        external_intels: Mapping[str, CityMarketIntel],
    ) -> _ExternalGoodSignal:
        base_price = self._base_prices[good_id]
        weighted_num = Fraction(0)
        total_weight = Fraction(0)
        demand_ports = 0
        shortage_ports = 0

        for ext in external_intels.values():
            true_dem = ext.true_consumption_of(good_id)
            if true_dem <= 0:
                continue
            demand_ports += 1
            px = ext.current_price(good_id)
            band = ext.price_model.band_at(
                good_id,
                ext.stock_of(good_id),
                ext.consumption_of(good_id),
                is_specialty=ext.is_specialty(good_id),
            )
            if band is PriceBand.BAND_0_CRITICAL or band is PriceBand.BAND_1_SHORTAGE:
                shortage_ports += 1
            weighted_num += true_dem * px
            total_weight += true_dem

        if demand_ports == 0 or total_weight <= 0:
            return _ExternalGoodSignal(
                has_intel=False,
                weighted_avg_price=base_price,
                shortage_ratio=Fraction(0),
                is_shortage=False,
            )

        avg_px = weighted_num / total_weight
        short_ratio = Fraction(shortage_ports, demand_ports)
        is_short = (
            avg_px >= base_price * self._config.high_price_ratio_of_base
            or short_ratio >= self._config.external_shortage_port_ratio
        )
        return _ExternalGoodSignal(
            has_intel=True,
            weighted_avg_price=avg_px,
            shortage_ratio=short_ratio,
            is_shortage=is_short,
        )

    def _hypothetical_price_and_days_for_workshop(
        self,
        *,
        city: SingleCitySimulation,
        good_id: str,
        extra_full_output_qty: Quantity,
    ) -> tuple[Fraction, Fraction, Fraction]:
        """計算「假設額外加入 1 座滿編新工坊後」的參考規模、預估市價與預估庫存天數（§8.5 專用於尚無現廠之新特產）。"""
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
    ) -> bool:
        """依保守原料口徑 max(本城當前市價, 基準價) 計算預估毛利率是否達安全門檻（§8.5.3, §8.7.2）。"""
        input_cost = Fraction(0)
        for inp_gid, inp_qty in full_input_demands:
            local_px = city.market.current_price(inp_gid)
            base_px = self._base_prices[inp_gid]
            conservative_px = local_px if local_px >= base_px else base_px
            input_cost += inp_qty.to_fraction() * conservative_px
        wages = Fraction(max_workers, 1) * city.config.wages_by_class[worker_class]
        total_cost = input_cost + wages
        if total_cost <= 0:
            return False
        revenue = full_output_qty.to_fraction() * expected_sell_price
        margin_ratio = (revenue - total_cost) / total_cost
        return margin_ratio >= self._config.min_expansion_margin_ratio

    def _run_step9_1_mothball(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
        external_intels: Mapping[str, CityMarketIntel],
    ) -> None:
        cid = city.city_id
        stats = self._get_city_stats(cid)
        mild_grace_days = self._config.workshop_post_start_grace_days
        severe_grace_days = self._config.workshop_severe_post_start_grace_days
        cooldown_days = self._config.workshop_mothball_cooldown_days
        mild_trigger = self._config.loss_days_trigger
        severe_trigger = self._config.severe_loss_days_trigger
        loss_win = self._config.loss_window_days
        mb_cooldown_map = self._last_mothball_day_by_city_good.setdefault(cid, {})

        active_by_good: dict[str, list[int]] = {}
        city_workshops = list(city.workshops)
        for idx, ws in enumerate(city_workshops):
            if ws.is_city_owned and not ws.is_mothballed:
                active_by_good.setdefault(ws.output_good_id, []).append(idx)

        city_sig = self._good_signal_history.get(cid, {})
        for gid in sorted(active_by_good.keys()):
            last_mb_good = mb_cooldown_map.get(gid)
            if last_mb_good is not None and (day_index - last_mb_good) < cooldown_days:
                continue

            local_band = city.market.current_band(gid)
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
            ext = self._compute_external_signal(
                good_id=gid, external_intels=external_intels
            )
            cur_ref = city.market.pricing_reference_rate.consumption_of(gid)
            cur_stock_frac = city.city_warehouse.quantity_of(gid).to_fraction()
            extreme_glut = (cur_ref <= 0 and cur_stock_frac > 0) or (
                cur_ref > 0
                and (cur_stock_frac / cur_ref)
                > self._config.mothball_extreme_glut_stock_days
            )
            mild_external_protected = (
                ext.has_intel and ext.is_shortage and not extreme_glut
            )

            eligible = []
            for idx in active_by_good[gid]:
                ws = city_workshops[idx]
                last_reopen = ws.last_reopened_day if ws.last_reopened_day is not None else 0
                start_ref = max(ws.completed_day, last_reopen)
                days_since_start = day_index - start_ref
                dq = self._ws_loss_history.get(ws.workshop_id)
                if not dq:
                    continue

                is_processing = len(ws.full_input_demands) > 0
                severe_days = sum(1 for pt in dq if pt.is_severe_loss)
                severe_track_ok = (
                    is_processing
                    and days_since_start >= severe_grace_days
                    and severe_days >= severe_trigger
                )
                if not severe_track_ok:
                    if days_since_start < mild_grace_days:
                        continue
                    mild_days = sum(1 for pt in dq if pt.is_mild_loss)
                    if mild_days < mild_trigger:
                        continue
                    if not chronic_band4_glut:
                        continue
                    if mild_external_protected:
                        continue
                eligible.append(ws)

            if not eligible:
                continue

            # 同貨每次週檢最多封存 1 棟：優先選在職人數最少者，同人數按 workshop_id 字典序排後者
            eligible.sort(key=lambda w: w.workshop_id, reverse=True)
            eligible.sort(key=lambda w: w.active_workers)
            chosen = eligible[0]

            was_reopened_recently = (
                chosen.last_reopened_day is not None
                and (day_index - chosen.last_reopened_day)
                <= self._config.ping_pong_window_days
            )
            city.mothball_workshop(chosen.workshop_id, day=day_index)
            self._ws_loss_history.pop(chosen.workshop_id, None)
            mb_cooldown_map[gid] = day_index

            stats.workshop_mothballed_total += 1
            stats.workshop_mothballed_by_good[gid] = (
                stats.workshop_mothballed_by_good.get(gid, 0) + 1
            )
            if was_reopened_recently:
                stats.ping_pong_events += 1
            self._events.append(
                CityExpansionEvent(
                    day_index=day_index,
                    city_id=cid,
                    kind="workshop_mothballed",
                    target_id=chosen.workshop_id,
                    good_id=gid,
                    tier=self._good_tiers.get(gid, 1),
                    is_ping_pong=was_reopened_recently,
                )
            )

    def _run_step9_2_reopen(
        self,
        *,
        city: SingleCitySimulation,
        day_index: int,
        external_intels: Mapping[str, CityMarketIntel],
    ) -> None:
        cid = city.city_id
        stats = self._get_city_stats(cid)
        reopen_cd = self._config.workshop_reopen_cooldown_days
        t1_emergency_cd = self._config.workshop_t1_emergency_reopen_cooldown_days
        min_buf = self._config.reopen_min_input_buffer_days
        cd_map = self._last_ws_start_or_reopen_by_city_good.setdefault(cid, {})

        mothballed_by_good: dict[str, list[int]] = {}
        city_workshops = list(city.workshops)
        for idx, ws in enumerate(city_workshops):
            if ws.is_city_owned and ws.is_mothballed:
                mothballed_by_good.setdefault(ws.output_good_id, []).append(idx)

        for gid in sorted(mothballed_by_good.keys()):
            real_band = city.market.current_band(gid)
            real_price = city.market.current_price(gid)
            cur_ref = city.market.pricing_reference_rate.consumption_of(gid)
            if real_band is PriceBand.BAND_4_GLUT or cur_ref <= 0:
                continue
            real_stock_days = (
                city.city_warehouse.quantity_of(gid).to_fraction() / cur_ref
            )
            is_emergency_shortage = real_band in (
                PriceBand.BAND_0_CRITICAL,
                PriceBand.BAND_1_SHORTAGE,
            )

            candidates: list[WorkshopState] = []
            for idx in mothballed_by_good[gid]:
                ws = city_workshops[idx]
                mb_day = ws.last_mothballed_day
                is_t1_no_input = len(ws.full_input_demands) == 0
                eff_cd = (
                    t1_emergency_cd
                    if (is_t1_no_input and is_emergency_shortage)
                    else reopen_cd
                )
                if mb_day is None or (day_index - mb_day) >= eff_cd:
                    candidates.append(ws)
            if not candidates:
                continue

            # 同貨優先選封存最久者，同日封存按 workshop_id 字典序前者；每次週檢最多重啟 1 棟
            candidates.sort(
                key=lambda w: (
                    w.last_mothballed_day if w.last_mothballed_day is not None else -1,
                    w.workshop_id,
                )
            )
            chosen = candidates[0]

            # 加工原料至少須備妥 2 天滿編用量（嚴格小於 0.25 * 10 = 2.5 天避免死鎖）
            inputs_ready = True
            for inp_gid, full_inp_qty in chosen.full_input_demands:
                needed_buf = full_inp_qty.to_fraction() * min_buf
                if city.city_warehouse.quantity_of(inp_gid).to_fraction() < needed_buf:
                    inputs_ready = False
                    break
            if not inputs_ready:
                continue

            # §8.7：嚴格依真實當前市價與保守原料口徑驗算毛利（已由對稱 0.25 產地參考分母解決死鎖，不再假想灌水）
            if not self._passes_conservative_margin(
                city=city,
                worker_class=chosen.worker_class,
                max_workers=chosen.max_workers,
                full_output_qty=chosen.full_output_qty,
                full_input_demands=chosen.full_input_demands,
                expected_sell_price=real_price,
            ):
                continue

            local_destock_ok = (
                real_stock_days <= self._config.reopen_local_max_stock_days
            )
            ext = self._compute_external_signal(
                good_id=gid, external_intels=external_intels
            )
            export_early_ok = (
                ext.has_intel
                and ext.is_shortage
                and real_stock_days <= self._config.reopen_export_max_stock_days
            )
            if not (local_destock_ok or export_early_ok):
                continue

            city.reopen_workshop(chosen.workshop_id, day=day_index)
            self._ws_loss_history.pop(chosen.workshop_id, None)
            cd_map[gid] = day_index
            stats.workshop_reopened_total += 1
            stats.workshop_reopened_by_good[gid] = (
                stats.workshop_reopened_by_good.get(gid, 0) + 1
            )
            self._events.append(
                CityExpansionEvent(
                    day_index=day_index,
                    city_id=cid,
                    kind="workshop_reopened",
                    target_id=chosen.workshop_id,
                    good_id=gid,
                    tier=self._good_tiers.get(gid, 1),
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

        total_pop = sum(city.populations.values())
        potential_beds = city.total_beds + cm.counted_in_progress_housing_beds()
        if (
            potential_beds > 0
            and Fraction(total_pop, potential_beds)
            < self._config.housing_min_actual_occupancy_ratio
        ):
            return

        open_poor_vac = sum(
            ws.max_workers - ws.active_workers
            for ws in city.workshops
            if not ws.is_mothballed and ws.worker_class is ResidentClass.POOR
        )
        in_prog_poor_vac = cm.counted_in_progress_workshop_vacancies_by_class().get(
            ResidentClass.POOR, 0
        )
        employed_poor = sum(
            ws.active_workers
            for ws in city.workshops
            if ws.worker_class is ResidentClass.POOR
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
            ratio=self._config.construction_cash_cost_ratio_of_materials,
            money_scale=money_scale,
        )

        stats = self._get_city_stats(city.city_id)
        trigger_ratio = self._config.housing_occupancy_trigger_ratio
        started_now = 0
        max_new = self._config.housing_max_new_per_review

        while (
            started_now < max_new
            and not cm.has_gathering_city_housing()
            and (
                potential_beds == 0
                or Fraction(projected_pop, potential_beds) >= trigger_ratio
            )
        ):
            if (
                self._config.city_wallet_gate_enabled
                and city.ledger.balance_of(city.city_account) < cash_cost
            ):
                break
            proj = city.start_housing_construction(
                owner_account=city.city_account,
                owner_warehouse=city.city_warehouse,
                beds=self._config.housing_standard_beds,
                required_materials=req_mats,
                base_prices=self._base_prices,
                total_build_days=self._config.housing_build_days,
                cash_cost=cash_cost,
                round_index=day_index,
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
        external_intels: Mapping[str, CityMarketIntel],
    ) -> None:
        cm = city.construction_manager
        if cm is None:
            return
        cid = city.city_id
        stats = self._get_city_stats(cid)

        # 統計當前各就業階層未就業人數與「既有開放職缺 + 納入計算之在建工坊滿編職缺」
        employed_by_class: dict[ResidentClass, int] = {
            cls: 0 for cls in EMPLOYABLE_CLASSES
        }
        open_vac_by_class: dict[ResidentClass, int] = {
            cls: 0 for cls in EMPLOYABLE_CLASSES
        }
        for ws in city.workshops:
            employed_by_class[ws.worker_class] += ws.active_workers
            if not ws.is_mothballed:
                open_vac_by_class[ws.worker_class] += ws.max_workers - ws.active_workers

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
        cd_map = self._last_ws_start_or_reopen_by_city_good.get(cid, {})
        candidates: list[tuple[Fraction, str, WorkshopRecipeBlueprint]] = []

        for gid in sorted(city.market.specialty_goods):
            bp = self._recipes_by_output.get(gid)
            if bp is None:
                continue

            city_ws_for_good = [
                ws
                for ws in city.workshops
                if ws.is_city_owned and ws.output_good_id == gid
            ]

            # 1. 有舊廠封存時須先走重啟，禁止同時蓋新廠
            if any(ws.is_mothballed for ws in city_ws_for_good):
                continue

            # 2. 本城尚有同貨城市工坊在籌料／施工（或計入 AI 視野之同貨在建工坊）時不重複立項
            if (
                cm.has_in_progress_city_workshop_for_good(gid)
                or cm.has_counted_in_progress_workshop_for_good(gid)
            ):
                continue

            # 3. 距離上一座該貨工坊完工或重啟須已滿冷卻期
            last_event_day: int | None = cd_map.get(gid)
            for ws in city_ws_for_good:
                ws_ref = max(
                    ws.completed_day,
                    ws.last_reopened_day if ws.last_reopened_day is not None else 0,
                )
                if last_event_day is None or ws_ref > last_event_day:
                    last_event_day = ws_ref
            if (
                last_event_day is not None
                and (day_index - last_event_day)
                < self._config.workshop_expansion_cooldown_days
            ):
                continue

            # 4. 既有未封存同貨城市工坊合計在職率門檻
            active_city_ws = [ws for ws in city_ws_for_good if not ws.is_mothballed]
            if active_city_ws:
                sum_active = sum(ws.active_workers for ws in active_city_ws)
                sum_max = sum(ws.max_workers for ws in active_city_ws)
                if (
                    sum_max <= 0
                    or Fraction(sum_active, sum_max)
                    < self._config.existing_workshop_min_occupancy_ratio
                ):
                    continue

            # 5. 雙軌早鳥缺口訊號
            base_px = self._base_prices[gid]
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
                avg_local_px = city.market.current_price(gid)
                cur_b = city.market.current_band(gid)
                band01_days = (
                    1
                    if cur_b in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                    else 0
                )
                net_decreasing = False

            cur_ref = city.market.pricing_reference_rate.consumption_of(gid)
            cur_stock_frac = city.city_warehouse.quantity_of(gid).to_fraction()
            cur_stock_days = (
                cur_stock_frac / cur_ref if cur_ref > 0 else None
            )

            track1_ok = avg_local_px >= high_px_line
            if not track1_ok and hist:
                if (
                    Fraction(band01_days, len(hist))
                    > self._config.local_shortage_band_day_ratio
                ):
                    track1_ok = True
            if (
                not track1_ok
                and cur_stock_days is not None
                and cur_stock_days <= self._config.local_tight_stock_days
                and net_decreasing
            ):
                track1_ok = True

            ext = self._compute_external_signal(
                good_id=gid, external_intels=external_intels
            )
            if cur_stock_days is not None:
                eff_local_days = cur_stock_days
            else:
                _, _, hyp_days = self._hypothetical_price_and_days_for_workshop(
                    city=city,
                    good_id=gid,
                    extra_full_output_qty=bp.full_output_qty,
                )
                eff_local_days = hyp_days

            track2_ok = (
                ext.has_intel
                and ext.is_shortage
                and eff_local_days <= self._config.export_local_max_stock_days
            )
            if not (track1_ok or track2_ok):
                continue

            # 6. 加工料非 0 級斷供 ＋ 保守獲利試算（若目前本城無產該貨則採假設新廠 100% 參考價）
            if any(
                city.market.current_band(inp_gid) is PriceBand.BAND_0_CRITICAL
                for inp_gid, _ in bp.full_input_demands
            ):
                continue

            has_any_active_local = any(
                not ws.is_mothballed and ws.output_good_id == gid
                for ws in city.workshops
            )
            if has_any_active_local:
                expected_sell_px = city.market.current_price(gid)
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
            ):
                continue

            urgency = avg_local_px / base_px if base_px > 0 else Fraction(1)
            candidates.append((urgency, gid, bp))

        if not candidates:
            return

        # 依缺口迫切度由高至低（同分按 good_id 字典序）逐一審核勞力接班與核准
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
                continue

            raw_mats = self._config.workshop_build_materials_by_tier[bp.tier]
            req_mats = {
                m_gid: Quantity.from_fraction_ceil(m_qty, qty_scale)
                for m_gid, m_qty in raw_mats.items()
            }
            cash_cost = _compute_cash_cost_money(
                required_materials=raw_mats,
                base_prices=self._base_prices,
                ratio=self._config.construction_cash_cost_ratio_of_materials,
                money_scale=money_scale,
            )
            if (
                self._config.city_wallet_gate_enabled
                and city.ledger.balance_of(city.city_account) < cash_cost
            ):
                continue

            proj = city.start_workshop_construction(
                owner_account=city.city_account,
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
            )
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

    def on_daily_settlement_step9(
        self,
        world: MultiCityWorld,
        *,
        day_index: int,
        pre_step9_by_city: Mapping[str, PreStep9CitySnapshot],
    ) -> None:
        """每日結算步驟 9：先記錄全城當日營運與完工資料，再對輪到週檢相位之城市執行 D1 決策。"""
        if not self._phases_initialized:
            self.initialize_phases(world.list_city_ids())

        city_ids = world.list_city_ids()
        for cid in city_ids:
            self._record_daily_city_observations(
                city=world.get_city(cid),
                day_index=day_index,
                pre_step9=pre_step9_by_city[cid],
            )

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

        all_intel = self._intel_provider.get_all_city_intel(
            world,
            observer_port_id=due_cities[0],
            current_tick=world.current_tick,
        )
        for cid in due_cities:
            city = world.get_city(cid)
            if city.construction_manager is None:
                continue
            # 若採可抽換非全知情報提供者（如未來 F2 牙行），對每城獨立查詢其可見窗口
            city_all_intel = (
                all_intel
                if isinstance(self._intel_provider, RealtimeMarketIntelProvider)
                else self._intel_provider.get_all_city_intel(
                    world,
                    observer_port_id=cid,
                    current_tick=world.current_tick,
                )
            )
            external_intels = {
                other_cid: intel
                for other_cid, intel in city_all_intel.items()
                if other_cid != cid
            }

            self._run_step9_1_mothball(
                city=city, day_index=day_index, external_intels=external_intels
            )
            self._run_step9_2_reopen(
                city=city, day_index=day_index, external_intels=external_intels
            )
            self._run_step9_3_housing_expansion(city=city, day_index=day_index)
            self._run_step9_4_workshop_expansion(
                city=city, day_index=day_index, external_intels=external_intels
            )
