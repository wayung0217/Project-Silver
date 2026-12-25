"""《白銀世紀》L4A 第一步：三組關鍵病因唯讀診斷腳本（嚴禁修改任何 AI 或規則邏輯）。

專為回答以下三個可驗證的結構問題而設：
1. 同港同貨（尤其 3+ 扎堆出航）的船隻，是集中於同一日抵達，還是分散於一星期內抵達？
2. 每趟運往小型港口（汶萊、那霸、堺、麻六甲）與對照港口的米，其貨量相當於目的地多少日消耗量？
3. 預期毛利（4,918,012）與實際毛利（+1,580,437）之間約 68% 的落差：
   有多少源於牙行情報延遲、多日航程變化、同日他船搶先壓價、到港滯銷斬倉，
   以及「單艘船自身貨量壓低售價（開盤滑價＋邊際價壓破成本導致半路停賣）」？

設計紅線：
- 嚴格唯讀觀測，只於腳本執行期間在外層包裝統計掛鉤，絕不改動任何市場、船隊、牙行、RNG 或資金／貨物狀態。
- 與 `run_l3a_baseline.py` 實盤模式 B 完全相同環境（預設讀取 `world_map.json` 分層開局本金、`allow_negative_buy=False`, `360` 天）應達成逐 bit 相同結果。
"""

from __future__ import annotations

import argparse
import bisect
import json
import resource
import time
from collections import Counter, defaultdict, deque
from dataclasses import asdict, dataclass, field, replace
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim import (
    BuiltWorld,
    MoneyFlowCategory,
    PriceBand,
    WorldDataBundle,
    build_world_from_data,
    load_world_data,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import Fleet, FleetStatus
from silver_sim.ledger import AccountType
from silver_sim.trader_advisor import MandateRole
from scripts.l4b2_report_helpers import (
    build_l4b2_report_payload,
    collect_initial_ships_by_type,
)
from scripts.l4c_report_helpers import (
    L4CDailyMaterialObserver,
    build_l4c_report_payload,
    compute_dockyard_repair_and_shipbuilding_reconcile,
)
from silver_sim.trader_ai import (
    CityMarketIntel,
    PlannedTradeRoute,
    _build_projected_intel_maps,
    _project_dest_intel_for_voyage,
    capture_live_city_intel,
)

# 預設執行參數與診斷分箱常數（具名集中，避免魔術數字）
DEFAULT_DATA_DIR = "data"
DEFAULT_SIMULATION_DAYS = 360
DEFAULT_STARTUP_CAPITAL_WHOLE: int | None = None
DEFAULT_ALLOW_NEGATIVE_BUY = False

HOURS_PER_DAY = 24
SAME_DAY_TICKS = 24
THREE_DAY_TICKS = 72
SEVEN_DAY_TICKS = 168
HERDING_CLUSTER_THRESHOLD = 3
LARGE_CLUSTER_THRESHOLD = 5
EXTREME_CLUSTER_THRESHOLD = 10

RICE_GOOD_ID = "rice"
RICE_HIGH_DAYS_THRESHOLD = 10
RICE_VERY_HIGH_DAYS_THRESHOLD = 20
RICE_BAND_DROP_THRESHOLD = 2

PERCENT_MULTIPLIER = 100
PCT_ROUND_DIGITS = 1
RATIO_ROUND_DIGITS = 2
MONEY_ROUND_DIGITS = 1
TIME_ROUND_DIGITS = 3
MS_PER_SECOND = 1000
KIB_DIVISOR = 1024
# 資料集二無 tier 欄位時之載貨倉容分組閾值（僅作報表小／中／大型船視覺分組，非遊戲規則）
SMALL_CAPACITY_BUCKET_MAX = Fraction(150, 1)
MEDIUM_CAPACITY_BUCKET_MAX = Fraction(300, 1)

SMALL_HUNGRY_PORTS: tuple[str, ...] = ("brunei", "naha", "sakai", "melaka")
CONTRAST_PORTS: tuple[str, ...] = (
    "ningbo",
    "batavia",
    "hongkong",
    "manila",
    "fuzhou",
    "nagasaki",
    "yuegang",
    "guangzhou",
)
TOP6_MEGA_PORTS: tuple[str, ...] = (
    "guangzhou",
    "ayutthaya",
    "fuzhou",
    "busan",
    "nagasaki",
    "ningbo",
)
FOCUS_GOODS_ORDER: tuple[str, ...] = (
    "rice",
    "spices",
    "silk",
    "salt",
    "timber",
    "liquor",
    "tea",
    "sugar",
    "cloth",
    "tools",
    "ore",
    "hemp",
    "porcelain",
    "lacquerware",
)

OUTCOME_STOP_LOSS_ONLY_PRICE_LOSS = "opening_below_cost"
OUTCOME_SELF_IMPACT_CUTOFF = "self_impact_cutoff"
OUTCOME_FULL_NORMAL_CLEAR = "full_normal_clear"


def _round_pct(num: float, den: float) -> float:
    if den <= 0.0:
        return 0.0
    return round((num / den) * float(PERCENT_MULTIPLIER), PCT_ROUND_DIGITS)


def _quantile(sorted_vals: list[float], q: float) -> float:
    if not sorted_vals:
        return 0.0
    if len(sorted_vals) == 1:
        return sorted_vals[0]
    pos = q * float(len(sorted_vals) - 1)
    lo = int(pos)
    hi = min(lo + 1, len(sorted_vals) - 1)
    frac = pos - float(lo)
    return sorted_vals[lo] * (1.0 - frac) + sorted_vals[hi] * frac


def _money_whole(raw: int, money_scale: int) -> float:
    return round(raw / float(money_scale), MONEY_ROUND_DIGITS)


def _qty_whole(raw: int, qty_scale: int) -> float:
    return round(raw / float(qty_scale), RATIO_ROUND_DIGITS)


def quote_flat_sell_net_raw(intel: CityMarketIntel, good_id: str, quantity: Quantity) -> int:
    """以目的港當下『開盤首單位市價』平坦估值（不含自身出貨壓價滑價），維持同規格稅金取整。"""
    if quantity.raw <= 0:
        return 0
    base_stock = intel.stock_of(good_id)
    daily = intel.consumption_of(good_id)
    is_spec = intel.is_specialty(good_id)
    opening_spot = intel.price_model.price_at(
        good_id,
        base_stock,
        daily,
        is_specialty=is_spec,
    )
    rem_q = quantity
    raw_area = Fraction(0, 1)
    for ord_entry in intel.buy_orders_of(good_id):
        if rem_q.raw <= 0:
            break
        if ord_entry.effective_unit_price >= opening_spot:
            take = rem_q if rem_q <= ord_entry.remaining_qty else ord_entry.remaining_qty
            raw_area += take.to_fraction() * ord_entry.effective_unit_price
            rem_q = rem_q - take
    if rem_q.raw > 0:
        raw_area += rem_q.to_fraction() * opening_spot
    trade_amount = Money.from_fraction(
        raw_area, intel.money_scale, rounding=MoneyRounding.CITY_PAYS
    )
    tax_amount = trade_amount.apply_rate(
        intel.trade_tax_rate, rounding=MoneyRounding.CITY_RECEIVES
    )
    return (trade_amount - tax_amount).raw


@dataclass
class _ArrivalGoodEvent:
    arrival_tick: int
    day_index: int
    port_id: str
    good_id: str
    fleet_id: str
    ship_type_id: str
    qty_raw: int
    was_3plus_same_good_at_depart: bool
    mandate_role: str = "roamer"
    raw_mandate_role: str = "opportunist_roamer"
    archetype: str = "trunk_merchant"


@dataclass
class _RiceArrivalEvent:
    arrival_tick: int
    day_index: int
    port_id: str
    fleet_id: str
    ship_type_id: str
    rice_qty_raw: int
    true_daily_cons_whole: float
    pricing_ref_daily_cons_whole: float
    days_of_true_cons: float
    days_of_pricing_ref: float
    band_before: int
    band_after: int
    sold_on_arrival_raw: int


@dataclass
class _DiagnosticLot:
    lot_id: int
    trip_id: int
    fleet_id: str
    ship_type_id: str
    origin_port_id: str
    dest_port_id: str
    good_id: str
    depart_tick: int
    depart_day_index: int
    travel_ticks: int
    was_3plus_same_good_at_depart: bool
    planned_qty_raw: int
    buy_qty_raw: int
    rem_qty_raw: int
    buy_cost_raw: int
    r_exp_raw: int
    r_flat_exp_raw: int
    r_live_t0_proj_raw: int
    r_live_t0_raw: int
    plan_clamp_profit_diff_raw: int
    mandate_role: str = "roamer"
    raw_mandate_role: str = "opportunist_roamer"
    archetype: str = "trunk_merchant"
    # 到港結算欄位
    has_arrived: bool = False
    arrival_tick: int = 0
    arrival_day_index: int = 0
    left_dest_port: bool = False
    r_pre_same_day_raw: int = 0
    r_flat_pre_same_day_raw: int = 0
    r_minus_24h_raw: int = 0
    r_flat_minus_24h_raw: int = 0
    r_arr_raw: int = 0
    r_flat_arr_raw: int = 0
    rival_sold_same_day_before: bool = False
    rival_sold_24h_before: bool = False
    rival_arrived_same_day_before: bool = False
    rival_arrived_24h_before: bool = False
    # 到港與後續變現紀錄
    at_dest_normal_cash_raw: int = 0
    at_dest_stoploss_cash_raw: int = 0
    elsewhere_normal_cash_raw: int = 0
    elsewhere_stoploss_cash_raw: int = 0
    sold_on_arrival_normal_qty_raw: int = 0
    sold_on_arrival_stoploss_qty_raw: int = 0
    arrival_clear_class: str = ""
    opening_net_unit_vs_cost: str = ""
    end_hold_liq_value_raw: int = 0

    @property
    def total_cash_raw(self) -> int:
        return (
            self.at_dest_normal_cash_raw
            + self.at_dest_stoploss_cash_raw
            + self.elsewhere_normal_cash_raw
            + self.elsewhere_stoploss_cash_raw
        )

    @property
    def realized_profit_raw(self) -> int:
        return self.total_cash_raw - self.buy_cost_raw


@dataclass
class _ActiveTrip:
    trip_id: int
    fleet_id: str
    origin_port_id: str
    dest_port_id: str
    depart_tick: int
    depart_day_index: int
    travel_ticks: int
    dest_leftover_sold: dict[str, Quantity]
    dest_live_t0: CityMarketIntel
    dest_live_t0_proj: CityMarketIntel
    lots: list[_DiagnosticLot]
    mandate_role: str = "roamer"
    raw_mandate_role: str = "opportunist_roamer"
    archetype: str = "trunk_merchant"


@dataclass
class ArrivalTimingGroupSummary:
    group_label: str
    arrival_events: int
    consecutive_gaps: int
    gap_0h_pct: float
    gap_le_24h_pct: float
    gap_24_to_72h_pct: float
    gap_72_to_168h_pct: float
    gap_gt_168h_pct: float
    gap_p25_hours: float
    gap_median_hours: float
    gap_mean_hours: float
    gap_p75_hours: float
    same_day_cluster_1_pct: float
    same_day_cluster_2_pct: float
    same_day_cluster_3plus_pct: float
    same_day_max_cluster: int
    rolling_24h_3plus_pct: float
    rolling_24h_max_cluster: int
    rolling_7d_3plus_pct: float
    rolling_7d_max_cluster: int


@dataclass
class RiceDeliveryPortSummary:
    port_id: str
    port_name_zh: str
    trips: int
    small_trips: int
    medium_trips: int
    large_trips: int
    median_rice_qty: float
    mean_rice_qty: float
    median_daily_cons: float
    min_days_of_cons: float
    p25_days_of_cons: float
    median_days_of_cons: float
    mean_days_of_cons: float
    p75_days_of_cons: float
    p90_days_of_cons: float
    max_days_of_cons: float
    gt_10_days_pct: float
    gt_20_days_pct: float
    band_drop_ge2_pct: float
    inter_arrival_median_days: float
    inter_arrival_p75_days: float
    inter_arrival_max_days: float
    median_days_of_pricing_ref: float


@dataclass
class SelfImpactBreakdownRow:
    group_label: str
    lot_count: int
    r_flat_exp_whole: float
    r_exp_whole: float
    planned_self_impact_whole: float
    r_flat_arr_whole: float
    r_arr_whole: float
    arrival_self_impact_whole: float
    extra_self_impact_whole: float
    opening_spot_drop_whole: float
    actual_fifo_cash_whole: float
    arrival_impact_pct_of_arr_flat: float


@dataclass
class CollisionSplitRow:
    group_label: str
    lot_count: int
    share_pct: float
    buy_cost_whole: float
    expected_new_profit_whole: float
    arrival_curve_profit_whole: float
    realized_fifo_profit_whole: float
    realization_pct: float
    stoploss_or_partial_lot_pct: float


@dataclass
class ProfitGapWaterfallReport:
    # 頂層對帳（與 run_l3a_baseline 模式 B 逐元對帳）
    headline_expected_trade_profit_whole: float
    headline_expected_new_profit_whole: float
    headline_expected_leftover_gain_whole: float
    plan_clamp_diff_whole: float
    realized_gross_trade_profit_whole: float
    total_headline_gap_whole: float
    in_transit_end_lots_count: int
    in_transit_end_buy_cost_whole: float
    in_transit_end_expected_profit_whole: float
    arrived_lots_count: int
    arrived_buy_cost_whole: float
    arrived_expected_new_profit_whole: float
    arrived_realized_fifo_profit_whole: float
    arrived_profit_gap_whole: float
    # 已抵港新買貨物之精確加總瀑布（嚴格相等於 arrived_profit_gap_whole）
    d1_intel_delay_whole: float
    d2_prior_days_drift_whole: float
    d3_same_day_rivals_whole: float
    d4_post_arrival_shortfall_whole: float
    # 滾動 24 小時替代對照拆法（d1 + r2 + r3 + d4 = arrived_profit_gap_whole）
    r2_earlier_voyage_drift_whole: float
    r3_last_24h_rivals_whole: float
    # d4 到港後明細拆解
    d4a_end_hold_unsold_cost_whole: float
    d4a_end_hold_unsold_liq_whole: float
    d4b_leftover_and_stoploss_loss_whole: float
    # 自身貨量壓價（Self-Price-Impact）專項統計
    arrived_r_flat_exp_whole: float
    arrived_r_exp_whole: float
    arrived_planned_self_impact_whole: float
    arrived_r_flat_arr_whole: float
    arrived_r_arr_whole: float
    arrived_actual_self_impact_whole: float
    arrived_extra_self_impact_whole: float
    arrived_opening_spot_drop_whole: float
    # Step 1 未能當場清倉成因分類（開盤已賠 vs 開盤有賺但自身壓破成本）
    partial_opening_below_cost_lots: int
    partial_opening_below_cost_profit_loss_whole: float
    partial_self_impact_cutoff_lots: int
    partial_self_impact_cutoff_profit_loss_whole: float
    # 分組明細表
    self_impact_by_ship_type: list[SelfImpactBreakdownRow] = field(default_factory=list)
    self_impact_by_port_tier: list[SelfImpactBreakdownRow] = field(default_factory=list)
    same_day_collision_splits: list[CollisionSplitRow] = field(default_factory=list)
    rolling_24h_collision_splits: list[CollisionSplitRow] = field(default_factory=list)
    liner_vs_roamer_splits: list[CollisionSplitRow] = field(default_factory=list)


@dataclass
class L4ADiagnosticReport:
    days: int
    startup_cash_whole: int | None
    allow_negative_buy: bool
    elapsed_seconds: float
    peak_memory_mb: float
    actions_run_url: str | None
    # 一致性與守恆檢查
    max_money_imbalance_raw: int
    full_replay_money_imbalance_raw: int
    max_goods_imbalance_raw: int
    total_pop: int
    total_dispatches: int
    trade_dispatches: int
    reposition_dispatches: int
    stop_loss_local_liquidations: int
    stop_loss_relocation_dispatches: int
    same_good_clustering_3plus_pct: float
    expected_trade_profit_whole: float
    realized_gross_trade_profit_whole: float
    reconstructed_expected_profit_diff_raw: int
    buy_cost_reconcile_diff_raw: int
    fifo_vs_ledger_gross_profit_diff_raw: int
    # 三組診斷數據
    dataset1_overall: list[ArrivalTimingGroupSummary]
    dataset1_by_port_group: list[ArrivalTimingGroupSummary]
    dataset1_by_good: list[ArrivalTimingGroupSummary]
    dataset2_ports: list[RiceDeliveryPortSummary]
    dataset2_small_ports_by_ship_type: list[RiceDeliveryPortSummary]
    dataset3_profit_gap: ProfitGapWaterfallReport
    ms_per_tick: float = 0.0
    ms_per_day: float = 0.0
    phase_timings_seconds: dict[str, float] = field(default_factory=dict)
    phase_timings_ms_per_day: dict[str, float] = field(default_factory=dict)
    dataset1_by_mandate_role: list[ArrivalTimingGroupSummary] = field(default_factory=list)
    city_summaries: list[dict[str, Any]] = field(default_factory=list)
    trader_summary: dict[str, Any] = field(default_factory=dict)
    ships_added: int = 0
    liner_stop_loss_local_liquidations: int = 0
    roamer_stop_loss_local_liquidations: int = 0
    liner_stop_loss_local_sold_qty: float = 0.0
    roamer_stop_loss_local_sold_qty: float = 0.0
    ship_repair_dockyard_wallet_diff_raw: int = 0
    illegal_damaged_or_repairing_departure_count: int = 0
    hull_repair_telemetry: dict[str, Any] = field(default_factory=dict)
    accounting_cash_reconcile_max_diff_raw: int = 0
    fleet_to_trader_pnl_max_diff_raw: int = 0
    lighterage_fee_reconcile_diff_raw: int = 0
    non_trade_ship_ai_purchase_count: int = 0
    harbor_lighterage_telemetry: dict[str, Any] = field(default_factory=dict)
    ship_type_ecology: list[dict[str, Any]] = field(default_factory=list)
    accounting_summary: dict[str, Any] = field(default_factory=dict)
    initial_total_cash_whole: float = 0.0
    min_initial_cash_whole: float = 0.0
    shipbuilding_goods_conservation_max_diff_raw: int = 0
    shipbuilding_cash_reconcile_diff_raw: int = 0
    illegal_shipbuilding_violation_count: int = 0
    shipbuilding_telemetry: dict[str, Any] = field(default_factory=dict)


def _summarize_arrival_timing(
    label: str,
    events: list[_ArrivalGoodEvent],
) -> ArrivalTimingGroupSummary:
    if not events:
        return ArrivalTimingGroupSummary(
            group_label=label,
            arrival_events=0,
            consecutive_gaps=0,
            gap_0h_pct=0.0,
            gap_le_24h_pct=0.0,
            gap_24_to_72h_pct=0.0,
            gap_72_to_168h_pct=0.0,
            gap_gt_168h_pct=0.0,
            gap_p25_hours=0.0,
            gap_median_hours=0.0,
            gap_mean_hours=0.0,
            gap_p75_hours=0.0,
            same_day_cluster_1_pct=0.0,
            same_day_cluster_2_pct=0.0,
            same_day_cluster_3plus_pct=0.0,
            same_day_max_cluster=0,
            rolling_24h_3plus_pct=0.0,
            rolling_24h_max_cluster=0,
            rolling_7d_3plus_pct=0.0,
            rolling_7d_max_cluster=0,
        )

    by_pg: dict[tuple[str, str], list[_ArrivalGoodEvent]] = defaultdict(list)
    by_pg_day: Counter[tuple[str, str, int]] = Counter()
    for ev in events:
        by_pg[(ev.port_id, ev.good_id)].append(ev)
        by_pg_day[(ev.port_id, ev.good_id, ev.day_index)] += 1

    gaps: list[float] = []
    gap_0h = 0
    gap_le_24h = 0
    gap_24_to_72h = 0
    gap_72_to_168h = 0
    gap_gt_168h = 0

    w24_sizes: list[int] = []
    w7d_sizes: list[int] = []

    for pg_evs in by_pg.values():
        pg_evs.sort(key=lambda x: x.arrival_tick)
        ticks = [e.arrival_tick for e in pg_evs]
        for idx, t in enumerate(ticks):
            if idx > 0:
                dt = t - ticks[idx - 1]
                gaps.append(float(dt))
                if dt == 0:
                    gap_0h += 1
                if dt <= SAME_DAY_TICKS:
                    gap_le_24h += 1
                elif dt <= THREE_DAY_TICKS:
                    gap_24_to_72h += 1
                elif dt <= SEVEN_DAY_TICKS:
                    gap_72_to_168h += 1
                else:
                    gap_gt_168h += 1
            left_24 = bisect.bisect_left(ticks, t - SAME_DAY_TICKS)
            right_24 = bisect.bisect_right(ticks, t)
            w24_sizes.append(right_24 - left_24)
            left_7d = bisect.bisect_left(ticks, t - SEVEN_DAY_TICKS)
            w7d_sizes.append(right_24 - left_7d)

    gaps.sort()
    n_gaps = len(gaps)
    n_ev = len(events)

    day_c1 = sum(1 for ev in events if by_pg_day[(ev.port_id, ev.good_id, ev.day_index)] == 1)
    day_c2 = sum(1 for ev in events if by_pg_day[(ev.port_id, ev.good_id, ev.day_index)] == 2)
    day_c3p = sum(
        1
        for ev in events
        if by_pg_day[(ev.port_id, ev.good_id, ev.day_index)] >= HERDING_CLUSTER_THRESHOLD
    )
    max_day_c = max(by_pg_day.values(), default=0)

    r24_3p = sum(1 for sz in w24_sizes if sz >= HERDING_CLUSTER_THRESHOLD)
    r7d_3p = sum(1 for sz in w7d_sizes if sz >= HERDING_CLUSTER_THRESHOLD)

    return ArrivalTimingGroupSummary(
        group_label=label,
        arrival_events=n_ev,
        consecutive_gaps=n_gaps,
        gap_0h_pct=_round_pct(float(gap_0h), float(n_gaps)),
        gap_le_24h_pct=_round_pct(float(gap_le_24h), float(n_gaps)),
        gap_24_to_72h_pct=_round_pct(float(gap_24_to_72h), float(n_gaps)),
        gap_72_to_168h_pct=_round_pct(float(gap_72_to_168h), float(n_gaps)),
        gap_gt_168h_pct=_round_pct(float(gap_gt_168h), float(n_gaps)),
        gap_p25_hours=round(_quantile(gaps, 0.25), RATIO_ROUND_DIGITS),
        gap_median_hours=round(_quantile(gaps, 0.50), RATIO_ROUND_DIGITS),
        gap_mean_hours=round(sum(gaps) / float(n_gaps), RATIO_ROUND_DIGITS) if n_gaps > 0 else 0.0,
        gap_p75_hours=round(_quantile(gaps, 0.75), RATIO_ROUND_DIGITS),
        same_day_cluster_1_pct=_round_pct(float(day_c1), float(n_ev)),
        same_day_cluster_2_pct=_round_pct(float(day_c2), float(n_ev)),
        same_day_cluster_3plus_pct=_round_pct(float(day_c3p), float(n_ev)),
        same_day_max_cluster=max_day_c,
        rolling_24h_3plus_pct=_round_pct(float(r24_3p), float(n_ev)),
        rolling_24h_max_cluster=max(w24_sizes, default=0),
        rolling_7d_3plus_pct=_round_pct(float(r7d_3p), float(n_ev)),
        rolling_7d_max_cluster=max(w7d_sizes, default=0),
    )


def _summarize_rice_deliveries(
    *,
    port_id: str,
    port_name_zh: str,
    events: list[_RiceArrivalEvent],
    qty_scale: int,
    ship_tier_by_id: dict[str, int] | None = None,
) -> RiceDeliveryPortSummary:
    if not events:
        return RiceDeliveryPortSummary(
            port_id=port_id,
            port_name_zh=port_name_zh,
            trips=0,
            small_trips=0,
            medium_trips=0,
            large_trips=0,
            median_rice_qty=0.0,
            mean_rice_qty=0.0,
            median_daily_cons=0.0,
            min_days_of_cons=0.0,
            p25_days_of_cons=0.0,
            median_days_of_cons=0.0,
            mean_days_of_cons=0.0,
            p75_days_of_cons=0.0,
            p90_days_of_cons=0.0,
            max_days_of_cons=0.0,
            gt_10_days_pct=0.0,
            gt_20_days_pct=0.0,
            band_drop_ge2_pct=0.0,
            inter_arrival_median_days=0.0,
            inter_arrival_p75_days=0.0,
            inter_arrival_max_days=0.0,
            median_days_of_pricing_ref=0.0,
        )

    n = len(events)
    tiers = ship_tier_by_id or {}
    small_cnt = sum(1 for e in events if tiers.get(e.ship_type_id, 0) == 1)
    med_cnt = sum(1 for e in events if tiers.get(e.ship_type_id, 0) == 2)
    large_cnt = sum(1 for e in events if tiers.get(e.ship_type_id, 0) >= 3)

    qtys = sorted(e.rice_qty_raw / float(qty_scale) for e in events)
    cons_list = sorted(e.true_daily_cons_whole for e in events)
    days_true = sorted(e.days_of_true_cons for e in events)
    days_pref = sorted(e.days_of_pricing_ref for e in events)

    gt_10 = sum(1 for d in days_true if d > float(RICE_HIGH_DAYS_THRESHOLD))
    gt_20 = sum(1 for d in days_true if d > float(RICE_VERY_HIGH_DAYS_THRESHOLD))
    band_drop_ge2 = sum(
        1 for e in events if (e.band_after - e.band_before) >= RICE_BAND_DROP_THRESHOLD
    )

    # 計算同港兩次送米相隔天數（以港口為單位計算；若此表為合併多港，按各港分別計算再彙總）
    ticks_by_port: dict[str, list[int]] = defaultdict(list)
    for e in events:
        ticks_by_port[e.port_id].append(e.arrival_tick)
    gap_days: list[float] = []
    for t_list in ticks_by_port.values():
        t_list.sort()
        for idx in range(1, len(t_list)):
            gap_days.append((t_list[idx] - t_list[idx - 1]) / float(HOURS_PER_DAY))
    gap_days.sort()

    return RiceDeliveryPortSummary(
        port_id=port_id,
        port_name_zh=port_name_zh,
        trips=n,
        small_trips=small_cnt,
        medium_trips=med_cnt,
        large_trips=large_cnt,
        median_rice_qty=round(_quantile(qtys, 0.50), RATIO_ROUND_DIGITS),
        mean_rice_qty=round(sum(qtys) / float(n), RATIO_ROUND_DIGITS),
        median_daily_cons=round(_quantile(cons_list, 0.50), RATIO_ROUND_DIGITS),
        min_days_of_cons=round(days_true[0], RATIO_ROUND_DIGITS),
        p25_days_of_cons=round(_quantile(days_true, 0.25), RATIO_ROUND_DIGITS),
        median_days_of_cons=round(_quantile(days_true, 0.50), RATIO_ROUND_DIGITS),
        mean_days_of_cons=round(sum(days_true) / float(n), RATIO_ROUND_DIGITS),
        p75_days_of_cons=round(_quantile(days_true, 0.75), RATIO_ROUND_DIGITS),
        p90_days_of_cons=round(_quantile(days_true, 0.90), RATIO_ROUND_DIGITS),
        max_days_of_cons=round(days_true[-1], RATIO_ROUND_DIGITS),
        gt_10_days_pct=_round_pct(float(gt_10), float(n)),
        gt_20_days_pct=_round_pct(float(gt_20), float(n)),
        band_drop_ge2_pct=_round_pct(float(band_drop_ge2), float(n)),
        inter_arrival_median_days=round(_quantile(gap_days, 0.50), RATIO_ROUND_DIGITS),
        inter_arrival_p75_days=round(_quantile(gap_days, 0.75), RATIO_ROUND_DIGITS),
        inter_arrival_max_days=round(gap_days[-1], RATIO_ROUND_DIGITS) if gap_days else 0.0,
        median_days_of_pricing_ref=round(_quantile(days_pref, 0.50), RATIO_ROUND_DIGITS),
    )


def _summarize_self_impact_group(
    label: str,
    lots: list[_DiagnosticLot],
    money_scale: int,
) -> SelfImpactBreakdownRow:
    rf_exp = sum(l.r_flat_exp_raw for l in lots)
    r_exp = sum(l.r_exp_raw for l in lots)
    p_imp = rf_exp - r_exp
    rf_arr = sum(l.r_flat_arr_raw for l in lots)
    r_arr = sum(l.r_arr_raw for l in lots)
    a_imp = rf_arr - r_arr
    extra_imp = a_imp - p_imp
    spot_drop = rf_exp - rf_arr
    actual_cash = sum(l.total_cash_raw for l in lots)
    return SelfImpactBreakdownRow(
        group_label=label,
        lot_count=len(lots),
        r_flat_exp_whole=_money_whole(rf_exp, money_scale),
        r_exp_whole=_money_whole(r_exp, money_scale),
        planned_self_impact_whole=_money_whole(p_imp, money_scale),
        r_flat_arr_whole=_money_whole(rf_arr, money_scale),
        r_arr_whole=_money_whole(r_arr, money_scale),
        arrival_self_impact_whole=_money_whole(a_imp, money_scale),
        extra_self_impact_whole=_money_whole(extra_imp, money_scale),
        opening_spot_drop_whole=_money_whole(spot_drop, money_scale),
        actual_fifo_cash_whole=_money_whole(actual_cash, money_scale),
        arrival_impact_pct_of_arr_flat=_round_pct(float(a_imp), float(rf_arr)),
    )


def _summarize_collision_split(
    label: str,
    lots: list[_DiagnosticLot],
    total_arrived_lots: int,
    money_scale: int,
) -> CollisionSplitRow:
    buy_cost = sum(l.buy_cost_raw for l in lots)
    exp_profit = sum(l.r_exp_raw - l.buy_cost_raw for l in lots)
    arr_profit = sum(l.r_arr_raw - l.buy_cost_raw for l in lots)
    real_profit = sum(l.realized_profit_raw for l in lots)
    partial_cnt = sum(
        1 for l in lots if l.arrival_clear_class != OUTCOME_FULL_NORMAL_CLEAR
    )
    return CollisionSplitRow(
        group_label=label,
        lot_count=len(lots),
        share_pct=_round_pct(float(len(lots)), float(total_arrived_lots)),
        buy_cost_whole=_money_whole(buy_cost, money_scale),
        expected_new_profit_whole=_money_whole(exp_profit, money_scale),
        arrival_curve_profit_whole=_money_whole(arr_profit, money_scale),
        realized_fifo_profit_whole=_money_whole(real_profit, money_scale),
        realization_pct=_round_pct(float(real_profit), float(exp_profit)),
        stoploss_or_partial_lot_pct=_round_pct(float(partial_cnt), float(len(lots))),
    )


def run_l4a_diagnostic(
    *,
    data_dir: Path = Path(DEFAULT_DATA_DIR),
    days: int = DEFAULT_SIMULATION_DAYS,
    startup_cash_whole: int | None = DEFAULT_STARTUP_CAPITAL_WHOLE,
    allow_negative_buy: bool = DEFAULT_ALLOW_NEGATIVE_BUY,
    seed_override: int | None = None,
    actions_run_url: str | None = None,
) -> L4ADiagnosticReport:
    """執行嚴格唯讀的 L4A 360 日三組病因診斷，絕不修改任何 AI 與市場規則。"""
    t0 = time.perf_counter()
    bundle: WorldDataBundle = load_world_data(data_dir)
    built: BuiltWorld = build_world_from_data(
        bundle,
        trader_allow_negative_buy_override=allow_negative_buy,
        initial_trader_cash_override=(
            Fraction(startup_cash_whole, 1)
            if startup_cash_whole is not None
            else None
        ),
        seed_override=seed_override,
    )
    world = built.world
    world.enable_phase_profiling()
    ai = built.trader_ai
    ledger = built.ledger
    rules = bundle.rules
    tpd = rules.ticks_per_day
    m_scale = rules.money_scale
    q_scale = rules.qty_scale
    city_ids = world.list_city_ids()
    city_name_map = {c.city_id: c.name_zh_tw for c in bundle.world_map.cities}
    rice_short_days_city: dict[str, int] = {cid: 0 for cid in city_ids}
    salt_short_days_city: dict[str, int] = {cid: 0 for cid in city_ids}
    initial_cash_raw_by_trader: dict[str, int] = {
        tr.trader_id: ledger.balance_of(built.trader_accounts[tr.trader_id]).raw
        for tr in bundle.world_map.traders
    }
    initial_total_cash_whole = _money_whole(
        sum(initial_cash_raw_by_trader.values()), m_scale
    )
    min_initial_cash_whole = _money_whole(
        min(initial_cash_raw_by_trader.values()) if initial_cash_raw_by_trader else 0,
        m_scale,
    )
    initial_ships_by_type = collect_initial_ships_by_type(world)
    l4c_observer = L4CDailyMaterialObserver(built)
    trader_acct_to_id = {acct: tid for tid, acct in built.trader_accounts.items()}
    trader_accts = set(built.trader_accounts.values())
    ai_trader_accts = {
        acct
        for tid, acct in built.trader_accounts.items()
        if tid not in world.official_staple_trader_ids
    }
    last_ledger_seq = 0
    buy_spend_raw = 0
    sell_rev_raw = 0
    trade_tax_raw = 0
    crew_wage_raw_by_trader: dict[str, int] = {
        tid: 0 for tid in trader_acct_to_id.values()
    }
    ship_repair_raw_by_trader: dict[str, int] = {
        tid: 0 for tid in trader_acct_to_id.values()
    }
    ship_repair_paid_total_raw = 0
    ship_repair_split_received_total_raw = 0
    ship_repair_dockyard_inflow_raw = 0
    harbor_lighterage_raw_by_trader: dict[str, int] = {
        tid: 0 for tid in trader_acct_to_id.values()
    }
    harbor_lighterage_paid_total_raw = 0
    harbor_lighterage_wallet_inflow_raw = 0
    sb_ledger_prepaid_raw = 0
    sb_ledger_refund_raw = 0
    sb_ledger_ordnance_raw = 0
    sb_ledger_direct_buy_raw = 0
    sb_ledger_buy_order_raw = 0
    sb_ledger_margin_split_raw = 0

    def _consume_ledger_since() -> None:
        nonlocal last_ledger_seq
        nonlocal buy_spend_raw
        nonlocal sell_rev_raw
        nonlocal trade_tax_raw
        nonlocal ship_repair_paid_total_raw
        nonlocal ship_repair_split_received_total_raw
        nonlocal ship_repair_dockyard_inflow_raw
        nonlocal harbor_lighterage_paid_total_raw
        nonlocal harbor_lighterage_wallet_inflow_raw
        nonlocal sb_ledger_prepaid_raw
        nonlocal sb_ledger_refund_raw
        nonlocal sb_ledger_ordnance_raw
        nonlocal sb_ledger_direct_buy_raw
        nonlocal sb_ledger_buy_order_raw
        nonlocal sb_ledger_margin_split_raw
        for entry in ledger.iter_entries_since(last_ledger_seq):
            if entry.category is MoneyFlowCategory.MARKET_TRADE:
                if entry.from_account in ai_trader_accts:
                    buy_spend_raw += entry.amount.raw
                if entry.to_account in ai_trader_accts:
                    sell_rev_raw += entry.amount.raw
                if entry.memo.startswith("shipbuilding_direct:"):
                    sb_ledger_direct_buy_raw += entry.amount.raw
                elif (
                    entry.from_account.account_type is AccountType.DOCKYARD
                    and entry.memo.startswith("buy_order:")
                ):
                    sb_ledger_buy_order_raw += entry.amount.raw
            elif entry.category is MoneyFlowCategory.TRADE_TAX:
                if entry.from_account in ai_trader_accts:
                    trade_tax_raw += entry.amount.raw
            elif entry.category is MoneyFlowCategory.CREW_WAGE:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    crew_wage_raw_by_trader[tid_from] += entry.amount.raw
            elif entry.category is MoneyFlowCategory.SHIP_PURCHASE:
                if entry.memo.startswith("shipbuilding_order:"):
                    sb_ledger_prepaid_raw += entry.amount.raw
                elif entry.memo.startswith("shipbuilding_cancel_refund:"):
                    sb_ledger_refund_raw += entry.amount.raw
                elif entry.memo.startswith("shipbuilding_ordnance:"):
                    sb_ledger_ordnance_raw += entry.amount.raw
                elif entry.memo.startswith("shipbuilding_split:"):
                    sb_ledger_margin_split_raw += entry.amount.raw
            elif entry.category is MoneyFlowCategory.SHIP_REPAIR:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    ship_repair_raw_by_trader[tid_from] += entry.amount.raw
                ship_repair_paid_total_raw += entry.amount.raw
                ship_repair_split_received_total_raw += entry.amount.raw
                if entry.to_account.account_type is AccountType.DOCKYARD:
                    ship_repair_dockyard_inflow_raw += entry.amount.raw
            elif entry.category is MoneyFlowCategory.HARBOR_LIGHTERAGE:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    harbor_lighterage_raw_by_trader[tid_from] += entry.amount.raw
                harbor_lighterage_paid_total_raw += entry.amount.raw
                if entry.to_account.account_type is AccountType.LIGHTERAGE:
                    harbor_lighterage_wallet_inflow_raw += entry.amount.raw
        last_ledger_seq = ledger.total_entry_count

    def _resolve_fleet_role_and_arch(fleet_obj: Fleet) -> tuple[str, str, str]:
        m = ai.mandate_of(fleet_obj.fleet_id)
        is_liner = m is not None and m.role in (
            MandateRole.STAPLE_FEEDER_LOOP,
            MandateRole.TRUNK_TRADE_LOOP,
        )
        raw_r = m.role.value if m is not None else MandateRole.OPPORTUNIST_ROAMER.value
        arch = ai.archetype_of(fleet_obj.owner_account.entity_id).value
        return ("liner" if is_liner else "roamer", raw_r, arch)

    # --- 狀態容器（全數為外部唯讀觀測） ---
    day_start_tick = 0
    day_start_intel: dict[str, CityMarketIntel] = {}
    # 依時間序列記錄城市快照：(seq_id, tick, post_settle_flag, intel)
    city_history: dict[str, deque[tuple[int, int, CityMarketIntel]]] = {
        cid: deque() for cid in city_ids
    }

    def _record_city_history(cid: str, tick: int, intel: CityMarketIntel) -> None:
        dq = city_history[cid]
        dq.append((tick, world.current_day, intel))
        min_keep = tick - (tpd * 2)
        while len(dq) > 2 and dq[1][0] <= min_keep:
            dq.popleft()

    def _get_intel_at_tick(cid: str, target_tick: int, fallback: CityMarketIntel) -> CityMarketIntel:
        dq = city_history[cid]
        chosen: CityMarketIntel | None = None
        for ts, _, snap in reversed(dq):
            if ts <= target_tick:
                chosen = snap
                break
        return chosen if chosen is not None else fallback

    next_trip_id = 1
    next_lot_id = 1
    active_trips_by_fleet: dict[str, _ActiveTrip] = {}
    fifo_queues: dict[tuple[str, str], deque[_DiagnosticLot]] = defaultdict(deque)
    all_lots: list[_DiagnosticLot] = []

    arrival_good_events: list[_ArrivalGoodEvent] = []
    rice_arrival_events: list[_RiceArrivalEvent] = []
    # (port_id, good_id) -> list of (tick, day_index, fleet_id, qty_raw)
    rival_sell_log: dict[tuple[str, str], list[tuple[int, int, str, int]]] = defaultdict(list)
    rival_arrival_log: dict[tuple[str, str], list[tuple[int, int, str]]] = defaultdict(list)

    headline_exp_new_raw = 0
    headline_exp_left_raw = 0
    headline_exp_total_raw = 0
    buy_cost_reconcile_diff_raw = 0
    reconstructed_exp_profit_sum_raw = 0
    reconstructed_plan_clamp_sum_raw = 0

    in_stop_loss_flag = False
    current_arrival_rice_sold_raw: dict[str, int] = {}

    # 取得原始方法（並用 setattr 替換，僅包覆該次 BuiltWorld 實例）
    orig_execute_outbound_plan = ai._execute_outbound_plan
    orig_sell_fleet_cargo_at_port = ai._sell_fleet_cargo_at_port
    orig_execute_stop_loss = ai._execute_stop_loss
    orig_depart_fleet_tracked = ai._depart_fleet_tracked
    orig_handle_docked_trader_fleet = ai.handle_docked_trader_fleet

    def _reconstruct_planned_dest_intel(
        *,
        fleet: Fleet,
        origin_port_id: str,
        current_tick: int,
        plan: PlannedTradeRoute,
    ) -> CityMarketIntel:
        dest_id = plan.destination_port_id
        raw_dest = ai._fetch_city_intel(
            world,
            dest_id,
            fleet=fleet,
            port_id=origin_port_id,
            current_tick=current_tick,
        )
        if ai._is_upgraded_mode(fleet):
            sell_map, _ = _build_projected_intel_maps(
                world=world,
                raw_intel={dest_id: raw_dest},
                exclude_fleet_id=fleet.fleet_id,
                config=ai.config,
                planned_returns=ai._planned_returns,
                planned_reposition_buys=ai._planned_reposition_buys,
                owner_account=fleet.owner_account,
            )
            base_dest = sell_map[dest_id]
        else:
            base_dest = raw_dest

        if ai.config.voyage_consumption_projection_ratio > 0:
            proj_dest = _project_dest_intel_for_voyage(
                base_dest,
                voyage_ticks=plan.travel_ticks,
                ticks_per_day=tpd,
                projection_ratio=ai.config.voyage_consumption_projection_ratio,
            )
        else:
            proj_dest = base_dest

        if plan.dest_leftover_sold:
            return proj_dest.with_consumed_self_sale(dict(plan.dest_leftover_sold))
        return proj_dest

    def wrapped_execute_outbound_plan(
        *,
        world: Any,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        plan: PlannedTradeRoute,
        is_reposition_piggyback: bool = False,
        was_top_k_dispersed: bool = False,
        was_preventive_restock: bool = False,
    ) -> bool:
        nonlocal next_trip_id, next_lot_id
        nonlocal headline_exp_new_raw, headline_exp_left_raw, headline_exp_total_raw
        nonlocal buy_cost_reconcile_diff_raw, reconstructed_exp_profit_sum_raw
        nonlocal reconstructed_plan_clamp_sum_raw

        fid = fleet.fleet_id
        dest_id = plan.destination_port_id
        cargo_before = {
            gid: fleet.cargo_hold.quantity_of(gid).raw
            for gid in fleet.cargo_hold.list_active_goods()
        }
        cash_before_raw = ledger.balance_of(fleet.owner_account).raw
        origin_live_before = capture_live_city_intel(
            world, port_id, current_tick=current_tick, include_buy_orders=False
        )
        dest_intel_chosen = _reconstruct_planned_dest_intel(
            fleet=fleet,
            origin_port_id=port_id,
            current_tick=current_tick,
            plan=plan,
        )
        dest_live_t0_raw_intel = capture_live_city_intel(
            world, dest_id, current_tick=current_tick, include_buy_orders=True
        )
        dest_live_t0_with_self = (
            dest_live_t0_raw_intel.with_consumed_self_sale(dict(plan.dest_leftover_sold))
            if plan.dest_leftover_sold
            else dest_live_t0_raw_intel
        )
        if ai.config.voyage_consumption_projection_ratio > 0:
            dest_live_t0_proj = _project_dest_intel_for_voyage(
                dest_live_t0_with_self,
                voyage_ticks=plan.travel_ticks,
                ticks_per_day=tpd,
                projection_ratio=ai.config.voyage_consumption_projection_ratio,
            )
        else:
            dest_live_t0_proj = dest_live_t0_with_self

        # 統計出發當下「同行在途同貨」艘數（比照 _depart_fleet_tracked）
        same_good_other_counts: Counter[str] = Counter()
        for other in world.fleet_registry.list_fleets():
            if (
                other.fleet_id != fid
                and other.voyage is not None
                and other.voyage.route.destination_port_id == dest_id
            ):
                for gid in other.cargo_hold.list_active_goods():
                    if other.cargo_hold.quantity_of(gid).raw > 0:
                        same_good_other_counts[gid] += 1

        dispatched = orig_execute_outbound_plan(
            world=world,
            fleet=fleet,
            port_id=port_id,
            current_tick=current_tick,
            plan=plan,
            is_reposition_piggyback=is_reposition_piggyback,
            was_top_k_dispersed=was_top_k_dispersed,
            was_preventive_restock=was_preventive_restock,
        )
        if not dispatched:
            return False

        cash_after_raw = ledger.balance_of(fleet.owner_account).raw
        actual_buy_outflow_raw = cash_before_raw - cash_after_raw
        headline_exp_new_raw += plan.expected_new_profit.raw
        headline_exp_left_raw += plan.expected_leftover_gain.raw
        headline_exp_total_raw += plan.expected_net_profit.raw

        trip_id = next_trip_id
        next_trip_id += 1
        cur_day = ((current_tick - 1) // tpd) + 1 if current_tick > 0 else 1
        ship_tid = fleet.ships[0].ship_type.ship_type_id
        m_role, m_raw_role, m_arch = _resolve_fleet_role_and_arch(fleet)
        trip_lots: list[_DiagnosticLot] = []
        sum_lot_buy_cost_raw = 0
        sum_lot_exp_profit_raw = 0
        sum_plan_clamp_diff_raw = 0

        eff_origin_tau = world.get_city(port_id).market.effective_trade_tax_rate(
            fleet.owner_account
        )
        origin_live_before_eff = (
            replace(origin_live_before, trade_tax_rate=eff_origin_tau)
            if eff_origin_tau != origin_live_before.trade_tax_rate
            else origin_live_before
        )

        for gid, planned_qty in plan.buy_quantities:
            after_raw = fleet.cargo_hold.quantity_of(gid).raw
            bought_raw = max(0, after_raw - cargo_before.get(gid, 0))
            planned_r_exp = dest_intel_chosen.quote_sell_net(gid, planned_qty)[2].raw
            planned_cost = origin_live_before.quote_buy_total(gid, planned_qty)[2].raw
            planned_profit = planned_r_exp - planned_cost

            if bought_raw <= 0:
                sum_plan_clamp_diff_raw += planned_profit
                continue

            bought_qty = Quantity(raw=bought_raw, scale=q_scale)
            buy_cost = origin_live_before_eff.quote_buy_total(gid, bought_qty)[2].raw
            r_exp = (
                planned_r_exp
                if bought_raw == planned_qty.raw
                else dest_intel_chosen.quote_sell_net(gid, bought_qty)[2].raw
            )
            r_flat_exp = quote_flat_sell_net_raw(dest_intel_chosen, gid, bought_qty)
            r_live_t0_proj = dest_live_t0_proj.quote_sell_net(gid, bought_qty)[2].raw
            r_live_t0_raw = dest_live_t0_with_self.quote_sell_net(gid, bought_qty)[2].raw

            clamp_diff = planned_profit - (r_exp - buy_cost)
            sum_lot_buy_cost_raw += buy_cost
            sum_lot_exp_profit_raw += r_exp - buy_cost
            sum_plan_clamp_diff_raw += clamp_diff

            lot = _DiagnosticLot(
                lot_id=next_lot_id,
                trip_id=trip_id,
                fleet_id=fid,
                ship_type_id=ship_tid,
                origin_port_id=port_id,
                dest_port_id=dest_id,
                good_id=gid,
                depart_tick=current_tick,
                depart_day_index=cur_day,
                travel_ticks=plan.travel_ticks,
                was_3plus_same_good_at_depart=(
                    same_good_other_counts.get(gid, 0) >= HERDING_CLUSTER_THRESHOLD
                ),
                planned_qty_raw=planned_qty.raw,
                buy_qty_raw=bought_raw,
                rem_qty_raw=bought_raw,
                buy_cost_raw=buy_cost,
                r_exp_raw=r_exp,
                r_flat_exp_raw=r_flat_exp,
                r_live_t0_proj_raw=r_live_t0_proj,
                r_live_t0_raw=r_live_t0_raw,
                plan_clamp_profit_diff_raw=clamp_diff,
                mandate_role=m_role,
                raw_mandate_role=m_raw_role,
                archetype=m_arch,
            )
            next_lot_id += 1
            fifo_queues[(fid, gid)].append(lot)
            all_lots.append(lot)
            trip_lots.append(lot)

        buy_cost_reconcile_diff_raw += sum_lot_buy_cost_raw - actual_buy_outflow_raw
        reconstructed_exp_profit_sum_raw += sum_lot_exp_profit_raw
        reconstructed_plan_clamp_sum_raw += sum_plan_clamp_diff_raw

        active_trips_by_fleet[fid] = _ActiveTrip(
            trip_id=trip_id,
            fleet_id=fid,
            origin_port_id=port_id,
            dest_port_id=dest_id,
            depart_tick=current_tick,
            depart_day_index=cur_day,
            travel_ticks=plan.travel_ticks,
            dest_leftover_sold=dict(plan.dest_leftover_sold),
            dest_live_t0=dest_live_t0_with_self,
            dest_live_t0_proj=dest_live_t0_proj,
            lots=trip_lots,
            mandate_role=m_role,
            raw_mandate_role=m_raw_role,
            archetype=m_arch,
        )

        # 出發港剛買過貨，更新出發港即時市場歷史
        _record_city_history(
            port_id,
            current_tick,
            capture_live_city_intel(world, port_id, current_tick=current_tick, include_buy_orders=True),
        )
        return True

    def wrapped_sell_fleet_cargo_at_port(
        *,
        world: Any,
        fleet: Fleet,
        port_id: str,
        good_id: str,
        max_qty: Quantity,
        min_mkt_price: Fraction,
        min_net_unit_price: Fraction,
    ) -> Quantity:
        cash_before_raw = ledger.balance_of(fleet.owner_account).raw
        sold_qty = orig_sell_fleet_cargo_at_port(
            world=world,
            fleet=fleet,
            port_id=port_id,
            good_id=good_id,
            max_qty=max_qty,
            min_mkt_price=min_mkt_price,
            min_net_unit_price=min_net_unit_price,
        )
        if sold_qty.raw <= 0:
            return sold_qty

        cash_after_raw = ledger.balance_of(fleet.owner_account).raw
        net_cash_raw = cash_after_raw - cash_before_raw
        cur_tick = world.current_tick
        cur_day = ((cur_tick - 1) // tpd) + 1 if cur_tick > 0 else 1
        is_sl = in_stop_loss_flag or (min_mkt_price == 0 and min_net_unit_price == 0)

        rival_sell_log[(port_id, good_id)].append((cur_tick, cur_day, fleet.fleet_id, sold_qty.raw))
        if good_id == RICE_GOOD_ID and fleet.fleet_id in current_arrival_rice_sold_raw:
            current_arrival_rice_sold_raw[fleet.fleet_id] += sold_qty.raw

        # FIFO 精確分攤實收淨現（確保零頭加在最後一個 lot，總誤差恆等於 0）
        fq = fifo_queues[(fleet.fleet_id, good_id)]
        rem_to_alloc = sold_qty.raw
        consumed: list[tuple[_DiagnosticLot, int]] = []
        while rem_to_alloc > 0 and fq:
            front = fq[0]
            take = min(rem_to_alloc, front.rem_qty_raw)
            if take <= 0:
                fq.popleft()
                continue
            front.rem_qty_raw -= take
            rem_to_alloc -= take
            consumed.append((front, take))
            if front.rem_qty_raw == 0:
                fq.popleft()

        total_taken = sum(t for _, t in consumed)
        if total_taken > 0:
            alloc_cash_left = net_cash_raw
            for idx, (lot, take) in enumerate(consumed):
                if idx == len(consumed) - 1:
                    lot_cash = alloc_cash_left
                else:
                    lot_cash = (net_cash_raw * take) // total_taken
                    alloc_cash_left -= lot_cash
                at_first_dest = (
                    lot.has_arrived
                    and not lot.left_dest_port
                    and port_id == lot.dest_port_id
                )
                if at_first_dest:
                    if is_sl:
                        lot.at_dest_stoploss_cash_raw += lot_cash
                    else:
                        lot.at_dest_normal_cash_raw += lot_cash
                    if cur_tick == lot.arrival_tick:
                        if is_sl:
                            lot.sold_on_arrival_stoploss_qty_raw += take
                        else:
                            lot.sold_on_arrival_normal_qty_raw += take
                else:
                    if is_sl:
                        lot.elsewhere_stoploss_cash_raw += lot_cash
                    else:
                        lot.elsewhere_normal_cash_raw += lot_cash

        _record_city_history(
            port_id,
            cur_tick,
            capture_live_city_intel(world, port_id, current_tick=cur_tick, include_buy_orders=True),
        )
        return sold_qty

    def wrapped_execute_stop_loss(*args: Any, **kwargs: Any) -> bool:
        nonlocal in_stop_loss_flag
        prev = in_stop_loss_flag
        in_stop_loss_flag = True
        try:
            res = orig_execute_stop_loss(*args, **kwargs)
            return bool(res)
        finally:
            in_stop_loss_flag = prev

    def wrapped_depart_fleet_tracked(*args: Any, **kwargs: Any) -> None:
        fleet_obj = kwargs.get("fleet")
        if isinstance(fleet_obj, Fleet):
            for gid in fleet_obj.cargo_hold.list_active_goods():
                for lot in fifo_queues.get((fleet_obj.fleet_id, gid), ()):
                    if lot.has_arrived:
                        lot.left_dest_port = True
        orig_depart_fleet_tracked(*args, **kwargs)

    def wrapped_handle_docked_trader_fleet(
        w: Any, fleet: Fleet, port_id: str, current_tick: int
    ) -> None:
        fid = fleet.fleet_id
        is_first_arrival = ai._last_arrival_processed_tick.get(fid) != fleet.arrived_tick
        rice_arrival_pending = False
        rice_qty_arr = 0
        rice_true_cons = Fraction(0, 1)
        rice_pref_cons = Fraction(0, 1)
        rice_band_before = 0
        arrived_trip: _ActiveTrip | None = None
        arrived_avg_cost_by_good: dict[str, Fraction] = {}
        opening_net_by_good: dict[str, Fraction] = {}

        if is_first_arrival and current_tick > 0:
            cur_day = ((current_tick - 1) // tpd) + 1
            ship_tid = fleet.ships[0].ship_type.ship_type_id
            active_trip = active_trips_by_fleet.pop(fid, None)
            if active_trip is not None and active_trip.dest_port_id == port_id:
                arrived_trip = active_trip

            # 1. 資料集 1：同港同貨抵達時間事件（含新買＋續運餘貨）
            trip_good_flags = (
                {l.good_id: l.was_3plus_same_good_at_depart for l in arrived_trip.lots}
                if arrived_trip is not None
                else {}
            )
            dest_live_arr = capture_live_city_intel(
                world, port_id, current_tick=current_tick, include_buy_orders=True
            )

            for gid in fleet.cargo_hold.list_active_goods():
                qty_held = fleet.cargo_hold.quantity_of(gid)
                if qty_held.raw <= 0:
                    continue
                was_3p = trip_good_flags.get(gid, False)
                fq = fifo_queues.get((fid, gid))
                if not was_3p and fq:
                    was_3p = any(l.was_3plus_same_good_at_depart for l in fq)
                if arrived_trip is not None:
                    ev_role = arrived_trip.mandate_role
                    ev_raw_role = arrived_trip.raw_mandate_role
                    ev_arch = arrived_trip.archetype
                elif fq:
                    ev_role = fq[0].mandate_role
                    ev_raw_role = fq[0].raw_mandate_role
                    ev_arch = fq[0].archetype
                else:
                    ev_role, ev_raw_role, ev_arch = _resolve_fleet_role_and_arch(fleet)
                arrival_good_events.append(
                    _ArrivalGoodEvent(
                        arrival_tick=current_tick,
                        day_index=cur_day,
                        port_id=port_id,
                        good_id=gid,
                        fleet_id=fid,
                        ship_type_id=ship_tid,
                        qty_raw=qty_held.raw,
                        was_3plus_same_good_at_depart=was_3p,
                        mandate_role=ev_role,
                        raw_mandate_role=ev_raw_role,
                        archetype=ev_arch,
                    )
                )

            # 2. 資料集 2：運往各港（含四小港）米量與日消耗比
            rice_held = fleet.cargo_hold.quantity_of(RICE_GOOD_ID)
            if rice_held.raw > 0:
                city_sim = world.get_city(port_id)
                rice_arrival_pending = True
                rice_qty_arr = rice_held.raw
                rice_true_cons = city_sim.market.daily_consumption.consumption_of(RICE_GOOD_ID)
                rice_pref_cons = city_sim.market.pricing_reference_rate.consumption_of(
                    RICE_GOOD_ID
                )
                rice_band_before = int(city_sim.market.current_band(RICE_GOOD_ID).value)
                current_arrival_rice_sold_raw[fid] = 0

            # 3. 資料集 3：對本次已規劃抵達之新買貨批進行反事實定價檢查點計算
            if arrived_trip is not None and arrived_trip.lots:
                base_day_start = day_start_intel.get(port_id, dest_live_arr)
                # 若當日出發且當日抵達（超短程），日初基準還沒到出發時刻，則使用 dest_live_t0 作為日內同日基線
                if arrived_trip.depart_day_index == cur_day:
                    pre_same_day_base = arrived_trip.dest_live_t0
                else:
                    pre_same_day_base = (
                        base_day_start.with_consumed_self_sale(arrived_trip.dest_leftover_sold)
                        if arrived_trip.dest_leftover_sold
                        else base_day_start
                    )

                anchor_24_tick = max(arrived_trip.depart_tick, current_tick - SAME_DAY_TICKS)
                if anchor_24_tick <= arrived_trip.depart_tick:
                    minus_24h_base = arrived_trip.dest_live_t0
                else:
                    raw_24h = _get_intel_at_tick(port_id, anchor_24_tick, dest_live_arr)
                    minus_24h_base = (
                        raw_24h.with_consumed_self_sale(arrived_trip.dest_leftover_sold)
                        if arrived_trip.dest_leftover_sold
                        else raw_24h
                    )

                arr_intel_with_self = (
                    dest_live_arr.with_consumed_self_sale(arrived_trip.dest_leftover_sold)
                    if arrived_trip.dest_leftover_sold
                    else dest_live_arr
                )

                for lot in arrived_trip.lots:
                    q_lot = Quantity(raw=lot.buy_qty_raw, scale=q_scale)
                    lot.has_arrived = True
                    lot.arrival_tick = current_tick
                    lot.arrival_day_index = cur_day
                    lot.r_pre_same_day_raw = pre_same_day_base.quote_sell_net(
                        lot.good_id, q_lot
                    )[2].raw
                    lot.r_flat_pre_same_day_raw = quote_flat_sell_net_raw(
                        pre_same_day_base, lot.good_id, q_lot
                    )
                    lot.r_minus_24h_raw = minus_24h_base.quote_sell_net(
                        lot.good_id, q_lot
                    )[2].raw
                    lot.r_flat_minus_24h_raw = quote_flat_sell_net_raw(
                        minus_24h_base, lot.good_id, q_lot
                    )
                    lot.r_arr_raw = arr_intel_with_self.quote_sell_net(
                        lot.good_id, q_lot
                    )[2].raw
                    lot.r_flat_arr_raw = quote_flat_sell_net_raw(
                        arr_intel_with_self, lot.good_id, q_lot
                    )

                    # 檢查之前同日／過去 24h 是否已有他船同貨賣出或抵達
                    sells_pg = rival_sell_log.get((port_id, lot.good_id), [])
                    for s_tick, s_day, s_fid, _ in reversed(sells_pg):
                        if s_tick < current_tick - SAME_DAY_TICKS and s_day < cur_day:
                            break
                        if s_fid == fid:
                            continue
                        if s_day == cur_day and s_tick >= arrived_trip.depart_tick:
                            lot.rival_sold_same_day_before = True
                        if s_tick >= anchor_24_tick:
                            lot.rival_sold_24h_before = True

                    arrs_pg = rival_arrival_log.get((port_id, lot.good_id), [])
                    for a_tick, a_day, a_fid in reversed(arrs_pg):
                        if a_tick < current_tick - SAME_DAY_TICKS and a_day < cur_day:
                            break
                        if a_fid == fid:
                            continue
                        if a_day == cur_day:
                            lot.rival_arrived_same_day_before = True
                        if a_tick >= current_tick - SAME_DAY_TICKS:
                            lot.rival_arrived_24h_before = True

                    # 紀錄到港瞬間開盤淨賣價 vs 船艙均價，作為半路停賣分析用
                    arrived_avg_cost_by_good[lot.good_id] = (
                        fleet.cargo_hold.avg_unit_cost_of(lot.good_id)
                    )
                    spot_arr = arr_intel_with_self.current_price(lot.good_id)
                    bo_arr = arr_intel_with_self.buy_orders_of(lot.good_id)
                    best_mkt_or_bo = (
                        max(spot_arr, bo_arr[0].effective_unit_price)
                        if bo_arr
                        else spot_arr
                    )
                    opening_net_by_good[lot.good_id] = best_mkt_or_bo * (
                        Fraction(1, 1) - arr_intel_with_self.trade_tax_rate
                    )

            # 最後才把自己登記到 rival_arrival_log，避免把自己算進先前同日名單
            for gid in fleet.cargo_hold.list_active_goods():
                if fleet.cargo_hold.quantity_of(gid).raw > 0:
                    rival_arrival_log[(port_id, gid)].append((current_tick, cur_day, fid))

        orig_handle_docked_trader_fleet(w, fleet, port_id, current_tick)

        if rice_arrival_pending:
            city_sim = world.get_city(port_id)
            rice_band_after = int(city_sim.market.current_band(RICE_GOOD_ID).value)
            sold_rice = current_arrival_rice_sold_raw.pop(fid, 0)
            t_cons_f = float(rice_true_cons)
            p_cons_f = float(rice_pref_cons)
            q_f = rice_qty_arr / float(q_scale)
            rice_arrival_events.append(
                _RiceArrivalEvent(
                    arrival_tick=current_tick,
                    day_index=((current_tick - 1) // tpd) + 1,
                    port_id=port_id,
                    fleet_id=fid,
                    ship_type_id=fleet.ships[0].ship_type.ship_type_id,
                    rice_qty_raw=rice_qty_arr,
                    true_daily_cons_whole=t_cons_f,
                    pricing_ref_daily_cons_whole=p_cons_f,
                    days_of_true_cons=(q_f / t_cons_f) if t_cons_f > 0.0 else 0.0,
                    days_of_pricing_ref=(q_f / p_cons_f) if p_cons_f > 0.0 else 0.0,
                    band_before=rice_band_before,
                    band_after=rice_band_after,
                    sold_on_arrival_raw=sold_rice,
                )
            )
            current_arrival_rice_sold_raw.pop(fid, None)

        if arrived_trip is not None and arrived_trip.lots:
            for lot in arrived_trip.lots:
                if lot.sold_on_arrival_normal_qty_raw >= lot.buy_qty_raw:
                    lot.arrival_clear_class = OUTCOME_FULL_NORMAL_CLEAR
                else:
                    open_net = opening_net_by_good.get(lot.good_id, Fraction(0, 1))
                    avg_cost = arrived_avg_cost_by_good.get(lot.good_id, Fraction(0, 1))
                    if open_net < avg_cost:
                        lot.arrival_clear_class = OUTCOME_STOP_LOSS_ONLY_PRICE_LOSS
                    else:
                        lot.arrival_clear_class = OUTCOME_SELF_IMPACT_CUTOFF

    setattr(ai, "_execute_outbound_plan", wrapped_execute_outbound_plan)
    setattr(ai, "_sell_fleet_cargo_at_port", wrapped_sell_fleet_cargo_at_port)
    setattr(ai, "_execute_stop_loss", wrapped_execute_stop_loss)
    setattr(ai, "_depart_fleet_tracked", wrapped_depart_fleet_tracked)
    setattr(ai, "handle_docked_trader_fleet", wrapped_handle_docked_trader_fleet)

    max_money_imb = 0
    max_goods_imb = 0
    total_ticks = days * tpd
    extra_repair_ship_ticks = 0
    extra_lighterage_ship_ticks = 0
    total_available_ship_ticks = 0

    for _ in range(total_ticks):
        if world.current_tick % tpd == 0:
            day_start_tick = world.current_tick
            for cid in city_ids:
                snap = capture_live_city_intel(
                    world, cid, current_tick=day_start_tick, include_buy_orders=True
                )
                day_start_intel[cid] = snap
                _record_city_history(cid, day_start_tick, snap)

        tick_rep = world.advance_tick()
        for fl in world.fleet_registry.list_fleets():
            ship_cnt = len(fl.ships)
            total_available_ship_ticks += ship_cnt
            if (
                fl.status is FleetStatus.DOCKED
                and (tick_rep.tick_index - fl.arrived_tick) >= rules.port_min_stay_ticks
            ):
                if fl.is_repairing(tick_rep.tick_index):
                    extra_repair_ship_ticks += ship_cnt
                elif tick_rep.tick_index < fl.min_depart_tick_floor:
                    extra_lighterage_ship_ticks += ship_cnt
        if tick_rep.daily_settlement is not None:
            ds = tick_rep.daily_settlement
            l4c_observer.observe_day(world, ds)
            max_money_imb = max(max_money_imb, abs(ds.money_conservation.imbalance.raw))
            for grec in ds.global_goods_conservation.records:
                max_goods_imb = max(max_goods_imb, abs(grec.imbalance.raw))
            for cid_s, crep in ds.city_reports:
                unmet_g = {
                    rrec.good_id
                    for rrec in crep.settlement.resident_records
                    if not rrec.satisfied
                }
                if RICE_GOOD_ID in unmet_g:
                    rice_short_days_city[cid_s] += 1
                if "salt" in unmet_g:
                    salt_short_days_city[cid_s] += 1
            _consume_ledger_since()
            ledger.archive_entries(
                up_to_seq=last_ledger_seq,
                prune_rounds_up_to=ds.day_index,
            )

    elapsed = time.perf_counter() - t0
    ms_per_tick = (
        (elapsed * float(MS_PER_SECOND)) / total_ticks if total_ticks > 0 else 0.0
    )
    ms_per_day = (elapsed * float(MS_PER_SECOND)) / days if days > 0 else 0.0
    raw_phase_timings = world.phase_timings_snapshot()
    phase_timings_seconds = {
        k: round(v, TIME_ROUND_DIGITS) for k, v in sorted(raw_phase_timings.items())
    }
    phase_timings_ms_per_day = {
        k: round(
            (v * float(MS_PER_SECOND)) / days if days > 0 else 0.0,
            TIME_ROUND_DIGITS,
        )
        for k, v in sorted(raw_phase_timings.items())
    }
    peak_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / float(KIB_DIVISOR)
    _consume_ledger_since()
    full_replay = ledger.verify_conservation(full_replay=True)

    # 評估第 360 天收盤時仍留置於船艙中之未售餘貨現值（供核對 D4 未賣完存貨）
    live_end_intel = {
        cid: capture_live_city_intel(
            world, cid, current_tick=world.current_tick, include_buy_orders=True
        )
        for cid in city_ids
    }
    fleet_map = {fl.fleet_id: fl for fl in world.fleet_registry.list_fleets()}
    for lot in all_lots:
        if lot.has_arrived and lot.rem_qty_raw > 0:
            fl_obj = fleet_map[lot.fleet_id]
            val_port = (
                fl_obj.current_port_id
                if fl_obj.current_port_id is not None and fl_obj.current_port_id in live_end_intel
                else lot.dest_port_id
            )
            lot.end_hold_liq_value_raw = live_end_intel[val_port].quote_sell_net(
                lot.good_id, Quantity(raw=lot.rem_qty_raw, scale=q_scale)
            )[2].raw

    realized_gross_raw = sell_rev_raw - buy_spend_raw - trade_tax_raw

    # FIFO 對帳（所有批次賣出總現金 - 總買入支出 vs ledger 實際交易毛利）
    fifo_total_profit_raw = sum(l.realized_profit_raw for l in all_lots)
    fifo_vs_ledger_diff_raw = fifo_total_profit_raw - realized_gross_raw

    t_snap = ai.telemetry
    fleet_snaps = ai.fleet_telemetry_snapshot()
    total_dep = sum(s.total_departures for s in fleet_snaps.values())
    same_good_3p = sum(s.departures_with_3plus_same_good_en_route for s in fleet_snaps.values())
    same_good_3p_pct = _round_pct(float(same_good_3p), float(total_dep))
    total_pop = sum(world.get_city(cid).total_population for cid in city_ids)

    reconstructed_exp_diff_raw = (
        reconstructed_exp_profit_sum_raw + reconstructed_plan_clamp_sum_raw
    ) - t_snap.expected_trade_profit_raw_total + headline_exp_left_raw

    # --- 整理資料集 1：抵達時間分布 ---
    events_3p = [e for e in arrival_good_events if e.was_3plus_same_good_at_depart]
    events_non_3p = [e for e in arrival_good_events if not e.was_3plus_same_good_at_depart]
    events_new_buys = [
        _ArrivalGoodEvent(
            arrival_tick=l.arrival_tick,
            day_index=l.arrival_day_index,
            port_id=l.dest_port_id,
            good_id=l.good_id,
            fleet_id=l.fleet_id,
            ship_type_id=l.ship_type_id,
            qty_raw=l.buy_qty_raw,
            was_3plus_same_good_at_depart=l.was_3plus_same_good_at_depart,
        )
        for l in all_lots
        if l.has_arrived
    ]
    dataset1_overall = [
        _summarize_arrival_timing("全體到港貨批（含續運餘貨）", arrival_good_events),
        _summarize_arrival_timing("本趟新買抵港貨批", events_new_buys),
        _summarize_arrival_timing("僅『出發時同港同貨 3+ 扎堆』貨批", events_3p),
        _summarize_arrival_timing("非扎堆（<3）到港貨批", events_non_3p),
    ]

    mega_set = set(TOP6_MEGA_PORTS)
    small_set = set(SMALL_HUNGRY_PORTS)
    dataset1_by_port_group = [
        _summarize_arrival_timing(
            "前 6 大樞紐港 (廣州/大城/福州/釜山/長崎/寧波)",
            [e for e in arrival_good_events if e.port_id in mega_set],
        ),
        _summarize_arrival_timing(
            "其他 6 座中型港 (大員/巴達維亞/會安/香港/馬尼拉/月港)",
            [
                e
                for e in arrival_good_events
                if e.port_id not in mega_set and e.port_id not in small_set
            ],
        ),
        _summarize_arrival_timing(
            "4 座飢餓小港 (汶萊/那霸/堺/麻六甲)",
            [e for e in arrival_good_events if e.port_id in small_set],
        ),
    ]

    dataset1_by_good = [
        _summarize_arrival_timing(
            gid,
            [e for e in arrival_good_events if e.good_id == gid],
        )
        for gid in FOCUS_GOODS_ORDER
    ]

    dataset1_by_mandate_role = [
        _summarize_arrival_timing(
            "定期班輪 (liner)",
            [e for e in arrival_good_events if e.mandate_role == "liner"],
        ),
        _summarize_arrival_timing(
            "機動船隊 (roamer)",
            [e for e in arrival_good_events if e.mandate_role == "roamer"],
        ),
        _summarize_arrival_timing(
            "└ 穩糧補給班輪 (staple_feeder_loop)",
            [
                e
                for e in arrival_good_events
                if e.raw_mandate_role == MandateRole.STAPLE_FEEDER_LOOP.value
            ],
        ),
        _summarize_arrival_timing(
            "└ 主幹特產班輪 (trunk_trade_loop)",
            [
                e
                for e in arrival_good_events
                if e.raw_mandate_role == MandateRole.TRUNK_TRADE_LOOP.value
            ],
        ),
    ]

    # --- 整理資料集 2：運米貨量 / 目的地日消耗 ---
    rice_by_port: dict[str, list[_RiceArrivalEvent]] = defaultdict(list)
    for re in rice_arrival_events:
        rice_by_port[re.port_id].append(re)

    ship_tier_by_id: dict[str, int] = {
        st.ship_type_id: (
            st.tier
            if st.tier is not None
            else (
                1
                if st.cargo_capacity <= SMALL_CAPACITY_BUCKET_MAX
                else (2 if st.cargo_capacity <= MEDIUM_CAPACITY_BUCKET_MAX else 3)
            )
        )
        for st in bundle.ship_types
    }
    ship_type_specs_ordered = tuple(bundle.ship_types)
    ship_type_names: dict[str, str] = {
        st.ship_type_id: f"{st.name_zh_tw} ({st.ship_type_id})"
        for st in ship_type_specs_ordered
    }
    dataset2_ports: list[RiceDeliveryPortSummary] = []
    for cid in SMALL_HUNGRY_PORTS:
        dataset2_ports.append(
            _summarize_rice_deliveries(
                port_id=cid,
                port_name_zh=city_name_map.get(cid, cid),
                events=rice_by_port.get(cid, []),
                qty_scale=q_scale,
                ship_tier_by_id=ship_tier_by_id,
            )
        )
    small_rice_all = [re for re in rice_arrival_events if re.port_id in small_set]
    dataset2_ports.append(
        _summarize_rice_deliveries(
            port_id="small_ports_total",
            port_name_zh="【4 小港合計】",
            events=small_rice_all,
            qty_scale=q_scale,
            ship_tier_by_id=ship_tier_by_id,
        )
    )
    for cid in CONTRAST_PORTS:
        dataset2_ports.append(
            _summarize_rice_deliveries(
                port_id=cid,
                port_name_zh=city_name_map.get(cid, cid),
                events=rice_by_port.get(cid, []),
                qty_scale=q_scale,
                ship_tier_by_id=ship_tier_by_id,
            )
        )

    dataset2_small_ports_by_ship_type = [
        _summarize_rice_deliveries(
            port_id=st.ship_type_id,
            port_name_zh=ship_type_names[st.ship_type_id],
            events=[e for e in small_rice_all if e.ship_type_id == st.ship_type_id],
            qty_scale=q_scale,
            ship_tier_by_id=ship_tier_by_id,
        )
        for st in ship_type_specs_ordered
    ]

    # --- 整理資料集 3：預期毛利 vs 實際毛利瀑布 ---
    in_transit_lots = [l for l in all_lots if not l.has_arrived]
    arrived_lots = [l for l in all_lots if l.has_arrived]

    in_transit_buy_raw = sum(l.buy_cost_raw for l in in_transit_lots)
    in_transit_exp_raw = sum(l.r_exp_raw - l.buy_cost_raw for l in in_transit_lots)

    arr_buy_raw = sum(l.buy_cost_raw for l in arrived_lots)
    arr_exp_profit_raw = sum(l.r_exp_raw - l.buy_cost_raw for l in arrived_lots)
    arr_real_profit_raw = sum(l.realized_profit_raw for l in arrived_lots)
    arr_gap_raw = arr_exp_profit_raw - arr_real_profit_raw

    d1_raw = sum(l.r_exp_raw - l.r_live_t0_proj_raw for l in arrived_lots)
    d2_raw = sum(l.r_live_t0_proj_raw - l.r_pre_same_day_raw for l in arrived_lots)
    d3_raw = sum(l.r_pre_same_day_raw - l.r_arr_raw for l in arrived_lots)
    d4_raw = sum(l.r_arr_raw - l.total_cash_raw for l in arrived_lots)

    r2_raw = sum(l.r_live_t0_proj_raw - l.r_minus_24h_raw for l in arrived_lots)
    r3_raw = sum(l.r_minus_24h_raw - l.r_arr_raw for l in arrived_lots)

    # D4 內部分解：期末仍持貨尚未售出成本 vs 滯銷斬倉實損
    end_hold_cost_raw = 0
    end_hold_liq_raw = 0
    for l in arrived_lots:
        if l.rem_qty_raw > 0:
            hold_cost = (l.buy_cost_raw * l.rem_qty_raw) // l.buy_qty_raw
            end_hold_cost_raw += hold_cost
            end_hold_liq_raw += l.end_hold_liq_value_raw
    d4_stoploss_and_shortfall_raw = d4_raw - end_hold_liq_raw

    rf_exp_raw = sum(l.r_flat_exp_raw for l in arrived_lots)
    r_exp_raw = sum(l.r_exp_raw for l in arrived_lots)
    p_imp_raw = rf_exp_raw - r_exp_raw
    rf_arr_raw = sum(l.r_flat_arr_raw for l in arrived_lots)
    r_arr_raw = sum(l.r_arr_raw for l in arrived_lots)
    a_imp_raw = rf_arr_raw - r_arr_raw
    extra_imp_raw = a_imp_raw - p_imp_raw
    spot_drop_raw = rf_exp_raw - rf_arr_raw

    below_cost_lots = [
        l for l in arrived_lots if l.arrival_clear_class == OUTCOME_STOP_LOSS_ONLY_PRICE_LOSS
    ]
    cutoff_lots = [
        l for l in arrived_lots if l.arrival_clear_class == OUTCOME_SELF_IMPACT_CUTOFF
    ]

    self_impact_by_ship_type = [
        _summarize_self_impact_group(
            ship_type_names[st.ship_type_id],
            [l for l in arrived_lots if l.ship_type_id == st.ship_type_id],
            m_scale,
        )
        for st in ship_type_specs_ordered
    ]
    self_impact_by_port_tier = [
        _summarize_self_impact_group(
            "前 6 大樞紐港",
            [l for l in arrived_lots if l.dest_port_id in mega_set],
            m_scale,
        ),
        _summarize_self_impact_group(
            "其他 6 座中型港",
            [
                l
                for l in arrived_lots
                if l.dest_port_id not in mega_set and l.dest_port_id not in small_set
            ],
            m_scale,
        ),
        _summarize_self_impact_group(
            "4 座飢餓小港 (汶萊/那霸/堺/麻六甲)",
            [l for l in arrived_lots if l.dest_port_id in small_set],
            m_scale,
        ),
    ]

    n_arr_lots = len(arrived_lots)
    same_day_collision_splits = [
        _summarize_collision_split(
            "當日出發前/途間已有同貨他船在目的港賣出 (rival_sold_same_day)",
            [l for l in arrived_lots if l.rival_sold_same_day_before],
            n_arr_lots,
            m_scale,
        ),
        _summarize_collision_split(
            "當日未見同貨他船先賣（獨享或當日首到）",
            [l for l in arrived_lots if not l.rival_sold_same_day_before],
            n_arr_lots,
            m_scale,
        ),
        _summarize_collision_split(
            "出發時為 3+ 同貨扎堆批",
            [l for l in arrived_lots if l.was_3plus_same_good_at_depart],
            n_arr_lots,
            m_scale,
        ),
        _summarize_collision_split(
            "出發時為非扎堆 (<3) 批",
            [l for l in arrived_lots if not l.was_3plus_same_good_at_depart],
            n_arr_lots,
            m_scale,
        ),
    ]
    rolling_24h_collision_splits = [
        _summarize_collision_split(
            "到港前 24 小時內有同貨他船先在目的港賣出 (rival_sold_24h)",
            [l for l in arrived_lots if l.rival_sold_24h_before],
            n_arr_lots,
            m_scale,
        ),
        _summarize_collision_split(
            "到港前 24 小時內無同貨他船賣出（開盤乾淨）",
            [l for l in arrived_lots if not l.rival_sold_24h_before],
            n_arr_lots,
            m_scale,
        ),
    ]
    liner_vs_roamer_splits = [
        _summarize_collision_split(
            "定期班輪 (liner)",
            [l for l in arrived_lots if l.mandate_role == "liner"],
            n_arr_lots,
            m_scale,
        ),
        _summarize_collision_split(
            "機動船隊 (roamer)",
            [l for l in arrived_lots if l.mandate_role == "roamer"],
            n_arr_lots,
            m_scale,
        ),
        _summarize_collision_split(
            "└ 穩糧補給班輪 (staple_feeder_loop)",
            [
                l
                for l in arrived_lots
                if l.raw_mandate_role == MandateRole.STAPLE_FEEDER_LOOP.value
            ],
            n_arr_lots,
            m_scale,
        ),
        _summarize_collision_split(
            "└ 主幹特產班輪 (trunk_trade_loop)",
            [
                l
                for l in arrived_lots
                if l.raw_mandate_role == MandateRole.TRUNK_TRADE_LOOP.value
            ],
            n_arr_lots,
            m_scale,
        ),
    ]

    ce_snap = built.city_expansion_engine.telemetry_snapshot()
    city_summaries: list[dict[str, Any]] = []
    for cid in city_ids:
        sim_c = world.get_city(cid)
        c_d1 = ce_snap.by_city.get(cid)
        city_summaries.append(
            {
                "city_id": cid,
                "name_zh_tw": city_name_map.get(cid, cid),
                "pop_end": sim_c.total_population,
                "pops_end_by_class": {
                    cls.value: cnt for cls, cnt in sim_c.populations.items()
                },
                "rice_shortage_days": rice_short_days_city[cid],
                "salt_shortage_days": salt_short_days_city[cid],
                "active_workshops": sum(
                    1 for ws in sim_c.workshops if not ws.is_mothballed
                ),
                "mothballed_workshops": sum(
                    1 for ws in sim_c.workshops if ws.is_mothballed
                ),
                "total_workshops": len(sim_c.workshops),
                "built_housing_count": (
                    c_d1.housing_completed_total if c_d1 is not None else 0
                ),
                "built_workshop_count": (
                    c_d1.workshop_completed_total if c_d1 is not None else 0
                ),
            }
        )

    per_trader_list: list[dict[str, Any]] = []
    by_arch_rows: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for tr in bundle.world_map.traders:
        tid = tr.trader_id
        init_raw_t = initial_cash_raw_by_trader[tid]
        fin_raw_t = ledger.balance_of(built.trader_accounts[tid]).raw
        net_whole_t = _money_whole(fin_raw_t - init_raw_t, m_scale)
        fin_whole_t = _money_whole(fin_raw_t, m_scale)
        arch_t = ai.archetype_of(tid).value
        tr_ships_added = 0
        tr_liner_sl = 0
        tr_roamer_sl = 0
        tr_liner_sl_qty_raw = 0
        tr_roamer_sl_qty_raw = 0
        for fl_m in tr.fleets:
            fs = fleet_snaps.get(fl_m.fleet_id)
            if fs is None:
                continue
            tr_ships_added += fs.ships_added
            tr_liner_sl += fs.liner_stop_loss_local_liquidations
            tr_roamer_sl += fs.roamer_stop_loss_local_liquidations
            tr_liner_sl_qty_raw += fs.liner_stop_loss_local_sold_qty_raw
            tr_roamer_sl_qty_raw += fs.roamer_stop_loss_local_sold_qty_raw
        row_t: dict[str, Any] = {
            "trader_id": tid,
            "archetype": arch_t,
            "final_balance_whole": fin_whole_t,
            "net_profit_whole": net_whole_t,
            "ships_added": tr_ships_added,
            "ship_repair_spend_whole": _money_whole(
                ship_repair_raw_by_trader[tid], m_scale
            ),
            "harbor_lighterage_spend_whole": _money_whole(
                harbor_lighterage_raw_by_trader[tid], m_scale
            ),
            "liner_stop_loss_local_liquidations": tr_liner_sl,
            "roamer_stop_loss_local_liquidations": tr_roamer_sl,
            "liner_stop_loss_local_sold_qty": _qty_whole(tr_liner_sl_qty_raw, q_scale),
            "roamer_stop_loss_local_sold_qty": _qty_whole(tr_roamer_sl_qty_raw, q_scale),
        }
        per_trader_list.append(row_t)
        by_arch_rows[arch_t].append(row_t)

    archetype_sums_diag: dict[str, dict[str, Any]] = {}
    for arch_k, rows_a in sorted(by_arch_rows.items()):
        tot_np_a = sum(float(r["net_profit_whole"]) for r in rows_a)
        cnt_a = len(rows_a)
        archetype_sums_diag[arch_k] = {
            "count": cnt_a,
            "ships_added": sum(int(r["ships_added"]) for r in rows_a),
            "ship_repair_spend_whole": round(
                sum(float(r["ship_repair_spend_whole"]) for r in rows_a),
                MONEY_ROUND_DIGITS,
            ),
            "harbor_lighterage_spend_whole": round(
                sum(float(r["harbor_lighterage_spend_whole"]) for r in rows_a),
                MONEY_ROUND_DIGITS,
            ),
            "total_net_profit_whole": round(tot_np_a, MONEY_ROUND_DIGITS),
            "avg_net_profit_whole": round(tot_np_a / cnt_a, MONEY_ROUND_DIGITS),
            "weakest_final_balance_whole": min(
                float(r["final_balance_whole"]) for r in rows_a
            ),
            "liner_stop_loss_local_liquidations": sum(
                int(r["liner_stop_loss_local_liquidations"]) for r in rows_a
            ),
            "roamer_stop_loss_local_liquidations": sum(
                int(r["roamer_stop_loss_local_liquidations"]) for r in rows_a
            ),
            "liner_stop_loss_local_sold_qty": round(
                sum(float(r["liner_stop_loss_local_sold_qty"]) for r in rows_a),
                RATIO_ROUND_DIGITS,
            ),
            "roamer_stop_loss_local_sold_qty": round(
                sum(float(r["roamer_stop_loss_local_sold_qty"]) for r in rows_a),
                RATIO_ROUND_DIGITS,
            ),
        }
    weakest_t = (
        min(
            per_trader_list,
            key=lambda r: (float(r["final_balance_whole"]), str(r["trader_id"])),
        )
        if per_trader_list
        else None
    )
    trader_summary: dict[str, Any] = {
        "trader_count": len(per_trader_list),
        "total_net_profit_whole": round(
            sum(float(r["net_profit_whole"]) for r in per_trader_list), MONEY_ROUND_DIGITS
        ),
        "weakest_final_balance_whole": (
            weakest_t["final_balance_whole"] if weakest_t is not None else 0.0
        ),
        "weakest_trader_id": weakest_t["trader_id"] if weakest_t is not None else "",
        "archetype_summaries": archetype_sums_diag,
        "traders": per_trader_list,
    }

    dataset3_profit_gap = ProfitGapWaterfallReport(
        headline_expected_trade_profit_whole=_money_whole(
            t_snap.expected_trade_profit_raw_total, m_scale
        ),
        headline_expected_new_profit_whole=_money_whole(headline_exp_new_raw, m_scale),
        headline_expected_leftover_gain_whole=_money_whole(headline_exp_left_raw, m_scale),
        plan_clamp_diff_whole=_money_whole(reconstructed_plan_clamp_sum_raw, m_scale),
        realized_gross_trade_profit_whole=_money_whole(realized_gross_raw, m_scale),
        total_headline_gap_whole=_money_whole(
            t_snap.expected_trade_profit_raw_total - realized_gross_raw, m_scale
        ),
        in_transit_end_lots_count=len(in_transit_lots),
        in_transit_end_buy_cost_whole=_money_whole(in_transit_buy_raw, m_scale),
        in_transit_end_expected_profit_whole=_money_whole(in_transit_exp_raw, m_scale),
        arrived_lots_count=n_arr_lots,
        arrived_buy_cost_whole=_money_whole(arr_buy_raw, m_scale),
        arrived_expected_new_profit_whole=_money_whole(arr_exp_profit_raw, m_scale),
        arrived_realized_fifo_profit_whole=_money_whole(arr_real_profit_raw, m_scale),
        arrived_profit_gap_whole=_money_whole(arr_gap_raw, m_scale),
        d1_intel_delay_whole=_money_whole(d1_raw, m_scale),
        d2_prior_days_drift_whole=_money_whole(d2_raw, m_scale),
        d3_same_day_rivals_whole=_money_whole(d3_raw, m_scale),
        d4_post_arrival_shortfall_whole=_money_whole(d4_raw, m_scale),
        r2_earlier_voyage_drift_whole=_money_whole(r2_raw, m_scale),
        r3_last_24h_rivals_whole=_money_whole(r3_raw, m_scale),
        d4a_end_hold_unsold_cost_whole=_money_whole(end_hold_cost_raw, m_scale),
        d4a_end_hold_unsold_liq_whole=_money_whole(end_hold_liq_raw, m_scale),
        d4b_leftover_and_stoploss_loss_whole=_money_whole(
            d4_stoploss_and_shortfall_raw, m_scale
        ),
        arrived_r_flat_exp_whole=_money_whole(rf_exp_raw, m_scale),
        arrived_r_exp_whole=_money_whole(r_exp_raw, m_scale),
        arrived_planned_self_impact_whole=_money_whole(p_imp_raw, m_scale),
        arrived_r_flat_arr_whole=_money_whole(rf_arr_raw, m_scale),
        arrived_r_arr_whole=_money_whole(r_arr_raw, m_scale),
        arrived_actual_self_impact_whole=_money_whole(a_imp_raw, m_scale),
        arrived_extra_self_impact_whole=_money_whole(extra_imp_raw, m_scale),
        arrived_opening_spot_drop_whole=_money_whole(spot_drop_raw, m_scale),
        partial_opening_below_cost_lots=len(below_cost_lots),
        partial_opening_below_cost_profit_loss_whole=_money_whole(
            sum(l.r_exp_raw - l.total_cash_raw for l in below_cost_lots), m_scale
        ),
        partial_self_impact_cutoff_lots=len(cutoff_lots),
        partial_self_impact_cutoff_profit_loss_whole=_money_whole(
            sum(l.r_exp_raw - l.total_cash_raw for l in cutoff_lots), m_scale
        ),
        self_impact_by_ship_type=self_impact_by_ship_type,
        self_impact_by_port_tier=self_impact_by_port_tier,
        same_day_collision_splits=same_day_collision_splits,
        rolling_24h_collision_splits=rolling_24h_collision_splits,
        liner_vs_roamer_splits=liner_vs_roamer_splits,
    )

    dockyard_wallet_total_raw = sum(
        ledger.balance_of(acct).raw for acct in built.dockyard_accounts.values()
    )
    hrm = built.hull_repair_manager
    hrm_tel = hrm.telemetry if hrm is not None else None
    hrm_total_cost_raw = hrm_tel.total_repair_cost_raw if hrm_tel is not None else 0
    hrm_split_received_raw = (
        hrm_tel.split_received_total_raw if hrm_tel is not None else 0
    )
    hrm_dockyard_received_raw = (
        hrm_tel.dockyard_received_raw if hrm_tel is not None else 0
    )
    (
        ship_repair_dockyard_wallet_diff_raw,
        shipbuilding_cash_reconcile_diff_raw,
    ) = compute_dockyard_repair_and_shipbuilding_reconcile(
        dockyard_wallet_total_raw=dockyard_wallet_total_raw,
        ship_repair_paid_total_raw=ship_repair_paid_total_raw,
        ship_repair_split_received_total_raw=ship_repair_split_received_total_raw,
        ship_repair_dockyard_inflow_raw=ship_repair_dockyard_inflow_raw,
        hrm_total_cost_raw=hrm_total_cost_raw,
        hrm_split_received_raw=hrm_split_received_raw,
        hrm_dockyard_received_raw=hrm_dockyard_received_raw,
        sbm=world.shipbuilding_manager,
        sb_ledger_prepaid_raw=sb_ledger_prepaid_raw,
        sb_ledger_refund_raw=sb_ledger_refund_raw,
        sb_ledger_ordnance_raw=sb_ledger_ordnance_raw,
        sb_ledger_direct_buy_raw=sb_ledger_direct_buy_raw,
        sb_ledger_buy_order_raw=sb_ledger_buy_order_raw,
        sb_ledger_margin_split_raw=sb_ledger_margin_split_raw,
    )
    illegal_damaged_or_repairing_departure_count = (
        hrm_tel.illegal_damaged_or_repairing_departure_count
        if hrm_tel is not None
        else 0
    )
    trader_repair_total_raw = sum(ship_repair_raw_by_trader.values())
    trader_crew_wage_total_raw = sum(crew_wage_raw_by_trader.values())
    tpd_float = float(tpd)
    all_live_ships = [
        s for fl in world.fleet_registry.list_fleets() for s in fl.ships
    ]
    final_avg_hull_pct = (
        round(
            (sum(float(s.hull_ratio) for s in all_live_ships) * float(PERCENT_MULTIPLIER))
            / len(all_live_ships),
            RATIO_ROUND_DIGITS,
        )
        if all_live_ships
        else float(PERCENT_MULTIPLIER)
    )
    hull_repair_telemetry: dict[str, Any] = {
        "enabled": bool(hrm is not None and hrm.config.enabled),
        "dockyard_wallet_balance_whole": round(
            dockyard_wallet_total_raw / m_scale, RATIO_ROUND_DIGITS
        ),
        "total_repair_spend_whole": round(
            ship_repair_paid_total_raw / m_scale, RATIO_ROUND_DIGITS
        ),
        "trader_repair_spend_whole": round(
            trader_repair_total_raw / m_scale, RATIO_ROUND_DIGITS
        ),
        "trader_crew_wage_whole": round(
            trader_crew_wage_total_raw / m_scale, RATIO_ROUND_DIGITS
        ),
        "repair_cost_vs_crew_wage_pct": (
            round(
                (trader_repair_total_raw * float(PERCENT_MULTIPLIER))
                / trader_crew_wage_total_raw,
                PCT_ROUND_DIGITS,
            )
            if trader_crew_wage_total_raw > 0
            else 0.0
        ),
        "repair_fleet_events": hrm_tel.repair_fleet_events if hrm_tel is not None else 0,
        "repair_ship_events": hrm_tel.repair_ship_events if hrm_tel is not None else 0,
        "routine_repair_events": hrm_tel.routine_repair_events if hrm_tel is not None else 0,
        "mandatory_repair_events": hrm_tel.mandatory_repair_events if hrm_tel is not None else 0,
        "manual_repair_events": hrm_tel.manual_repair_events if hrm_tel is not None else 0,
        "manual_emergency_repair_events": (
            hrm_tel.manual_emergency_repair_events if hrm_tel is not None else 0
        ),
        "routine_repair_deferred_low_cash": (
            hrm_tel.routine_repair_deferred_low_cash if hrm_tel is not None else 0
        ),
        "emergency_credit_repair_events": (
            hrm_tel.emergency_credit_repair_events if hrm_tel is not None else 0
        ),
        "emergency_credit_total_whole": round(
            (hrm_tel.emergency_credit_total_raw if hrm_tel is not None else 0)
            / m_scale,
            RATIO_ROUND_DIGITS,
        ),
        "min_observed_hull_pct": (
            round(
                float(hrm_tel.min_observed_hull_ratio) * float(PERCENT_MULTIPLIER),
                RATIO_ROUND_DIGITS,
            )
            if hrm_tel is not None
            else float(PERCENT_MULTIPLIER)
        ),
        "final_avg_hull_pct": final_avg_hull_pct,
        "yellow_slowed_departures": (
            hrm_tel.yellow_slowed_departures if hrm_tel is not None else 0
        ),
        "extra_repair_ship_days": round(
            extra_repair_ship_ticks / tpd_float, RATIO_ROUND_DIGITS
        ),
        "total_available_ship_days": round(
            total_available_ship_ticks / tpd_float, RATIO_ROUND_DIGITS
        ),
        "extra_repair_ship_days_pct": (
            round(
                (extra_repair_ship_ticks * float(PERCENT_MULTIPLIER))
                / total_available_ship_ticks,
                RATIO_ROUND_DIGITS,
            )
            if total_available_ship_ticks > 0
            else 0.0
        ),
        "ship_repair_dockyard_wallet_diff_raw": ship_repair_dockyard_wallet_diff_raw,
        "illegal_damaged_or_repairing_departure_count": (
            illegal_damaged_or_repairing_departure_count
        ),
    }

    l4b2_payload = build_l4b2_report_payload(
        bundle=bundle,
        built=built,
        fleet_snaps=fleet_snaps,
        initial_ships_by_type=initial_ships_by_type,
        harbor_lighterage_raw_by_trader=harbor_lighterage_raw_by_trader,
        harbor_lighterage_paid_total_raw=harbor_lighterage_paid_total_raw,
        harbor_lighterage_wallet_inflow_raw=harbor_lighterage_wallet_inflow_raw,
        extra_lighterage_ship_ticks=extra_lighterage_ship_ticks,
        total_available_ship_ticks=total_available_ship_ticks,
    )
    l4c_payload = build_l4c_report_payload(
        bundle=bundle,
        built=built,
        observer=l4c_observer,
        shipbuilding_cash_reconcile_diff_raw=shipbuilding_cash_reconcile_diff_raw,
        current_day=days,
    )

    return L4ADiagnosticReport(
        days=days,
        startup_cash_whole=startup_cash_whole,
        allow_negative_buy=allow_negative_buy,
        elapsed_seconds=round(elapsed, TIME_ROUND_DIGITS),
        peak_memory_mb=round(peak_mb, 2),
        actions_run_url=actions_run_url,
        max_money_imbalance_raw=max_money_imb,
        full_replay_money_imbalance_raw=abs(full_replay.imbalance.raw),
        max_goods_imbalance_raw=max_goods_imb,
        total_pop=total_pop,
        total_dispatches=total_dep,
        trade_dispatches=t_snap.trade_dispatches,
        reposition_dispatches=t_snap.reposition_dispatches,
        stop_loss_local_liquidations=t_snap.stop_loss_local_liquidations,
        stop_loss_relocation_dispatches=t_snap.stop_loss_relocation_dispatches,
        same_good_clustering_3plus_pct=same_good_3p_pct,
        expected_trade_profit_whole=_money_whole(
            t_snap.expected_trade_profit_raw_total, m_scale
        ),
        realized_gross_trade_profit_whole=_money_whole(realized_gross_raw, m_scale),
        reconstructed_expected_profit_diff_raw=reconstructed_exp_diff_raw,
        buy_cost_reconcile_diff_raw=buy_cost_reconcile_diff_raw,
        fifo_vs_ledger_gross_profit_diff_raw=fifo_vs_ledger_diff_raw,
        dataset1_overall=dataset1_overall,
        dataset1_by_port_group=dataset1_by_port_group,
        dataset1_by_good=dataset1_by_good,
        dataset2_ports=dataset2_ports,
        dataset2_small_ports_by_ship_type=dataset2_small_ports_by_ship_type,
        dataset3_profit_gap=dataset3_profit_gap,
        ms_per_tick=round(ms_per_tick, TIME_ROUND_DIGITS),
        ms_per_day=round(ms_per_day, TIME_ROUND_DIGITS),
        phase_timings_seconds=phase_timings_seconds,
        phase_timings_ms_per_day=phase_timings_ms_per_day,
        dataset1_by_mandate_role=dataset1_by_mandate_role,
        city_summaries=city_summaries,
        trader_summary=trader_summary,
        ships_added=t_snap.ships_added,
        liner_stop_loss_local_liquidations=t_snap.liner_stop_loss_local_liquidations,
        roamer_stop_loss_local_liquidations=t_snap.roamer_stop_loss_local_liquidations,
        liner_stop_loss_local_sold_qty=_qty_whole(
            t_snap.liner_stop_loss_local_sold_qty_raw, q_scale
        ),
        roamer_stop_loss_local_sold_qty=_qty_whole(
            t_snap.roamer_stop_loss_local_sold_qty_raw, q_scale
        ),
        ship_repair_dockyard_wallet_diff_raw=ship_repair_dockyard_wallet_diff_raw,
        illegal_damaged_or_repairing_departure_count=(
            illegal_damaged_or_repairing_departure_count
        ),
        hull_repair_telemetry=hull_repair_telemetry,
        accounting_cash_reconcile_max_diff_raw=int(
            l4b2_payload["accounting_cash_reconcile_max_diff_raw"]
        ),
        fleet_to_trader_pnl_max_diff_raw=int(
            l4b2_payload["fleet_to_trader_pnl_max_diff_raw"]
        ),
        lighterage_fee_reconcile_diff_raw=int(
            l4b2_payload["lighterage_fee_reconcile_diff_raw"]
        ),
        non_trade_ship_ai_purchase_count=int(
            l4b2_payload["non_trade_ship_ai_purchase_count"]
        ),
        harbor_lighterage_telemetry=dict(l4b2_payload["harbor_lighterage_telemetry"]),
        ship_type_ecology=list(l4b2_payload["ship_type_ecology"]),
        accounting_summary=dict(l4b2_payload["accounting_summary"]),
        initial_total_cash_whole=initial_total_cash_whole,
        min_initial_cash_whole=min_initial_cash_whole,
        shipbuilding_goods_conservation_max_diff_raw=int(
            l4c_payload["shipbuilding_goods_conservation_max_diff_raw"]
        ),
        shipbuilding_cash_reconcile_diff_raw=int(
            l4c_payload["shipbuilding_cash_reconcile_diff_raw"]
        ),
        illegal_shipbuilding_violation_count=int(
            l4c_payload["illegal_shipbuilding_violation_count"]
        ),
        shipbuilding_telemetry=dict(l4c_payload["shipbuilding_telemetry"]),
    )


def format_markdown_report(rep: L4ADiagnosticReport) -> str:
    """輸出繁體中文 Markdown 診斷報告。"""
    p3 = rep.dataset3_profit_gap
    startup_cash_desc = (
        f"`startup_cash={rep.startup_cash_whole:,}` 元"
        if rep.startup_cash_whole is not None
        else f"`startup_cash=world_map.json 分層本金`（合計 `{rep.initial_total_cash_whole:,.0f}` 元、單商最低 `{rep.min_initial_cash_whole:,.0f}` 元）"
    )
    lines: list[str] = [
        f"# 《白銀世紀》L4A 第一步：三組病因唯讀診斷報告（{rep.days} 天）",
        "",
        f"- **起步條件**：{startup_cash_desc}，`allow_negative_buy={rep.allow_negative_buy}`，模擬 `{rep.days}` 天（`{rep.elapsed_seconds}` 秒，記憶體 `{rep.peak_memory_mb}` MB）",
    ]
    if rep.actions_run_url:
        lines.append(f"- **雲端紀錄**：{rep.actions_run_url}")
    lines.extend(
        [
            f"- **基準核對（須與第二輪無掛鉤基準一致）**：總人口 `{rep.total_pop:,}`、動態擴編 `+{rep.ships_added:,}` 艘、總出航 `{rep.total_dispatches:,}`（貿易 `{rep.trade_dispatches:,}`／空船 `{rep.reposition_dispatches:,}`）、同貨 3+ 扎堆 `{rep.same_good_clustering_3plus_pct:.1f}%`、就地斬倉 `{rep.stop_loss_local_liquidations:,}` 次（班輪 `{rep.liner_stop_loss_local_liquidations:,}`／機動 `{rep.roamer_stop_loss_local_liquidations:,}`）／跳港 `{rep.stop_loss_relocation_dispatches:,}` 次、預期毛利 `{rep.expected_trade_profit_whole:,.1f}` 元、實際交易毛利 `{rep.realized_gross_trade_profit_whole:+,.1f}` 元",
            f"- **守恆與對帳精度檢查**：金錢守恆誤差 `{rep.max_money_imbalance_raw}`／重播誤差 `{rep.full_replay_money_imbalance_raw}`／貨物誤差 `{rep.max_goods_imbalance_raw}`；診斷掛鉤買貨支出誤差 `{rep.buy_cost_reconcile_diff_raw}` raw、FIFO 帳本毛利誤差 `{rep.fifo_vs_ledger_gross_profit_diff_raw}` raw、預期毛利還原誤差 `{rep.reconstructed_expected_profit_diff_raw}` raw；修船對帳 `{rep.ship_repair_dockyard_wallet_diff_raw}`／違規出航 `{rep.illegal_damaged_or_repairing_departure_count}`／會計現金 `{rep.accounting_cash_reconcile_max_diff_raw}`／船隊歸屬 `{rep.fleet_to_trader_pnl_max_diff_raw}`／駁船對帳 `{rep.lighterage_fee_reconcile_diff_raw}`／AI非商船購置 `{rep.non_trade_ship_ai_purchase_count}`",
            (
                f"- **L4B.2 駁船與獨立會計**：獨立駁船錢包 `{float(rep.harbor_lighterage_telemetry.get('lighterage_wallet_balance_whole', 0.0)):,.1f}` 元（`{int(rep.harbor_lighterage_telemetry.get('lighterage_events', 0)):,}` 次、額外停泊 `{float(rep.harbor_lighterage_telemetry.get('extra_lighterage_ship_days', 0.0)):,.1f}` 船日／`{float(rep.harbor_lighterage_telemetry.get('extra_lighterage_ship_days_pct', 0.0)):.2f}%`）、會計引擎 `{float(rep.accounting_summary.get('accounting_engine_memory_mb', 0.0)):.4f}` MB"
            ),
            (
                f"- **L4C 動態造船與建材閉環**（`enabled={bool(rep.shipbuilding_telemetry.get('enabled', False))}`）："
                f"下單 `{int(rep.shipbuilding_telemetry.get('summary', {}).get('orders_placed_total', 0)):,}`／"
                f"完工 `{int(rep.shipbuilding_telemetry.get('summary', {}).get('orders_completed_total', 0)):,}`／"
                f"交船 `{int(rep.shipbuilding_telemetry.get('summary', {}).get('orders_claimed_total', 0)):,}` 單、"
                f"貨物守恆 `{rep.shipbuilding_goods_conservation_max_diff_raw}`／"
                f"造船對帳 `{rep.shipbuilding_cash_reconcile_diff_raw}`／"
                f"違規造船 `{rep.illegal_shipbuilding_violation_count}`"
            ),
            "",
            "---",
            "",
            "## 資料集一：同港同貨抵達時間分布（是同日集中，還是分散於一星期內？）",
            "",
            "### 1-A 全體與『扎堆 3+ vs 非扎堆』對比",
            "",
            "| 分組 | 抵港貨批數 | 前後間隔 0h(同tick) | ≤24小時 | 24~72小時 | 72~168小時 | >7天 | 間隔 P25 / 中位 / 均 / P75 (h) | 同日僅1艘 | 同日2艘 | 同日3+艘(最大) | 滾動24h 3+(最大) | 滾動7天 3+(最大) |",
            "|---|---:|---:|---:|---:|---:|---:|---|---:|---:|---|---|---|",
        ]
    )
    for row in rep.dataset1_overall:
        lines.append(
            f"| {row.group_label} | {row.arrival_events:,} | {row.gap_0h_pct:.1f}% | {row.gap_le_24h_pct:.1f}% | "
            f"{row.gap_24_to_72h_pct:.1f}% | {row.gap_72_to_168h_pct:.1f}% | {row.gap_gt_168h_pct:.1f}% | "
            f"{row.gap_p25_hours:.1f} / {row.gap_median_hours:.1f} / {row.gap_mean_hours:.1f} / {row.gap_p75_hours:.1f} | "
            f"{row.same_day_cluster_1_pct:.1f}% | {row.same_day_cluster_2_pct:.1f}% | "
            f"{row.same_day_cluster_3plus_pct:.1f}%({row.same_day_max_cluster}) | "
            f"{row.rolling_24h_3plus_pct:.1f}%({row.rolling_24h_max_cluster}) | "
            f"{row.rolling_7d_3plus_pct:.1f}%({row.rolling_7d_max_cluster}) |"
        )

    lines.extend(
        [
            "",
            "### 1-B 依港口規模層級拆解",
            "",
            "| 港口層級 | 抵港貨批數 | ≤24小時 | 24~72小時 | 72~168小時 | >7天 | 間隔中位 / 均 (h) | 同日 3+ (最大) | 滾動24h 3+ | 滾動7天 3+ |",
            "|---|---:|---:|---:|---:|---:|---|---|---|---|",
        ]
    )
    for row in rep.dataset1_by_port_group:
        lines.append(
            f"| {row.group_label} | {row.arrival_events:,} | {row.gap_le_24h_pct:.1f}% | "
            f"{row.gap_24_to_72h_pct:.1f}% | {row.gap_72_to_168h_pct:.1f}% | {row.gap_gt_168h_pct:.1f}% | "
            f"{row.gap_median_hours:.1f} / {row.gap_mean_hours:.1f} | "
            f"{row.same_day_cluster_3plus_pct:.1f}%({row.same_day_max_cluster}) | "
            f"{row.rolling_24h_3plus_pct:.1f}%({row.rolling_24h_max_cluster}) | "
            f"{row.rolling_7d_3plus_pct:.1f}%({row.rolling_7d_max_cluster}) |"
        )

    lines.extend(
        [
            "",
            "### 1-C 依主要貨種拆解",
            "",
            "| 貨種 | 抵港批數 | ≤24h | 24~72h | 72~168h | >7天 | 間隔中位 / 均 (h) | 同日 3+ (最大) | 滾動24h 3+ | 滾動7天 3+ |",
            "|---|---:|---:|---:|---:|---:|---|---|---|---|",
        ]
    )
    for row in rep.dataset1_by_good:
        lines.append(
            f"| {row.group_label} | {row.arrival_events:,} | {row.gap_le_24h_pct:.1f}% | "
            f"{row.gap_24_to_72h_pct:.1f}% | {row.gap_72_to_168h_pct:.1f}% | {row.gap_gt_168h_pct:.1f}% | "
            f"{row.gap_median_hours:.1f} / {row.gap_mean_hours:.1f} | "
            f"{row.same_day_cluster_3plus_pct:.1f}%({row.same_day_max_cluster}) | "
            f"{row.rolling_24h_3plus_pct:.1f}%({row.rolling_24h_max_cluster}) | "
            f"{row.rolling_7d_3plus_pct:.1f}%({row.rolling_7d_max_cluster}) |"
        )

    lines.extend(
        [
            "",
            "---",
            "",
            "## 資料集二：運往小型港口與對照港口的「單趟米量 ÷ 目的地日消耗量」",
            "",
            "| 港口 | 送米趟數(小/中/大船) | 均/中位米量 | 目的日耗中位 | 消耗天數(Min / P25 / **中位** / **平均** / P75 / P90 / Max) | **>10 天佔比** | >20 天佔比 | 一次砸跌≥2燈號 | 兩趟隔幾天(中位/P75/最大) |",
            "|---|---|---|---|---|---|---:|---:|---|---|",
        ]
    )
    for r in rep.dataset2_ports:
        lines.append(
            f"| {r.port_name_zh} ({r.port_id}) | {r.trips} ({r.small_trips}/{r.medium_trips}/{r.large_trips}) | "
            f"{r.mean_rice_qty:.1f} / {r.median_rice_qty:.1f} | {r.median_daily_cons:.2f}/天 | "
            f"{r.min_days_of_cons:.1f} / {r.p25_days_of_cons:.1f} / **{r.median_days_of_cons:.1f}** / **{r.mean_days_of_cons:.1f}** / "
            f"{r.p75_days_of_cons:.1f} / {r.p90_days_of_cons:.1f} / {r.max_days_of_cons:.1f} 天 | "
            f"**{r.gt_10_days_pct:.1f}%** | {r.gt_20_days_pct:.1f}% | {r.band_drop_ge2_pct:.1f}% | "
            f"{r.inter_arrival_median_days:.1f} / {r.inter_arrival_p75_days:.1f} / {r.inter_arrival_max_days:.1f} 天 |"
        )

    lines.extend(
        [
            "",
            "### 2-B 4 座飢餓小港按船型拆解",
            "",
            "| 船型 | 送米趟數 | 均/中位米量 | 目的日耗中位 | 消耗天數(P25 / **中位** / **平均** / P75 / Max) | **>10 天佔比** | 一次砸跌≥2燈號 |",
            "|---|---:|---:|---:|---|---:|---:|",
        ]
    )
    for r in rep.dataset2_small_ports_by_ship_type:
        lines.append(
            f"| {r.port_name_zh} | {r.trips} | {r.mean_rice_qty:.1f} / {r.median_rice_qty:.1f} | "
            f"{r.median_daily_cons:.2f}/天 | {r.p25_days_of_cons:.1f} / **{r.median_days_of_cons:.1f}** / **{r.mean_days_of_cons:.1f}** / "
            f"{r.p75_days_of_cons:.1f} / {r.max_days_of_cons:.1f} 天 | **{r.gt_10_days_pct:.1f}%** | {r.band_drop_ge2_pct:.1f}% |"
        )

    arr_gap = p3.arrived_profit_gap_whole
    lines.extend(
        [
            "",
            "---",
            "",
            "## 資料集三：預期毛利 vs 實際毛利落差精確瀑布拆解",
            "",
            "### 3-A 總帳口徑還原（先扣除重算餘貨轉運預期與期末在途未結案貨批）",
            "",
            "| 帳務項目 | 金額（元） | 說明 |",
            "|---|---:|---|",
            f"| 1. 總計預期交易毛利 (`expected_trade_profit`) | {p3.headline_expected_trade_profit_whole:,.1f} | 報表原本對比的帳面預期合計（含後續餘貨重算增值） |",
            f"| └─ 其中：新買貨批原始預期 (`expected_new_profit`) | {p3.headline_expected_new_profit_whole:,.1f} | 每筆貨買上船當下計畫的淨利 |",
            f"| └─ 其中：餘貨改運重估增益 (`expected_leftover_gain`) | {p3.headline_expected_leftover_gain_whole:,.1f} | 未賣完餘貨在下個港口評估帶走比就地倒掉多出的估計值（原批次已計過預期，僅屬二次重算） |",
            f"| └─ 其中：執行買貨夾制差異 (`plan_clamp_diff`) | {p3.plan_clamp_diff_whole:+,.1f} | 買貨當下餘額/庫存略夾制與計畫數量的差 |",
            f"| 2. 期末仍在途未到港貨批：總買貨支出（已於本年扣帳） | -{p3.in_transit_end_buy_cost_whole:,.1f} | 第 360 天收盤仍在海上的 `{p3.in_transit_end_lots_count}` 批貨已花成本 |",
            f"| └─ 期末仍在途未到港貨批：原預期毛利 | {p3.in_transit_end_expected_profit_whole:,.1f} | 尚未抵達所以本年帳本賣貨收入為 0 |",
            f"| 3. **已抵港新買貨批（實打實對齊基礎，共 `{p3.arrived_lots_count:,}` 批）**：帳面預期毛利 | **{p3.arrived_expected_new_profit_whole:,.1f}** | 買貨花費 `{p3.arrived_buy_cost_whole:,.1f}` 元 |",
            f"| 4. **已抵港新買貨批**：FIFO 實際淨賺毛利 | **{p3.arrived_realized_fifo_profit_whole:+,.1f}** | 加上未抵港貨批買入即嚴格等於全帳實際毛利 `{p3.realized_gross_trade_profit_whole:+,.1f}` |",
            f"| **5. 已抵港新買貨批毛利真實落差（`預期 − 實際`）** | **{arr_gap:,.1f}** | **以下 3-B 嚴格加總精確等於此數** |",
            "",
            "### 3-B 已抵港新買貨批毛利落差精確瀑布（`預期 − 實際` 嚴格加總 = 100.0%）",
            "",
            "| 歸因階段 | 損失金額（元） | 佔已抵港真實落差% | 口徑補充說明 |",
            "|---|---:|---:|---|",
            f"| **① 出發時牙行延遲／均值回歸估價誤差** (`R_exp − R_live_t0_proj`) | {p3.d1_intel_delay_whole:+,.1f} | {_round_pct(p3.d1_intel_delay_whole, arr_gap):.1f}% | 起航那刻對方港口其實已跟牙行帳本預測不同 |",
            f"| **② 多日航程途間市場變化** (`R_live_t0_proj − R_pre_same_day`) | {p3.d2_prior_days_drift_whole:+,.1f} | {_round_pct(p3.d2_prior_days_drift_whole, arr_gap):.1f}% | 抵達日 00:00 之前，其他船與城內產消導致的變化 |",
            f"| **③ 同日他船搶先壓價** (`R_pre_same_day − R_arr`) | **{p3.d3_same_day_rivals_whole:+,.1f}** | **{_round_pct(p3.d3_same_day_rivals_whole, arr_gap):.1f}%** | 抵達日當天 00:00→靠港瞬間（100% 純盤中他船買賣，無每日結算雜訊） |",
            f"| **④ 到港後無法全賣／轉滯銷與 7A 斬倉／期末在艙** (`R_arr − R_fifo`) | **{p3.d4_post_arrival_shortfall_whole:+,.1f}** | **{_round_pct(p3.d4_post_arrival_shortfall_whole, arr_gap):.1f}%** | 原預期整批直接賣完可拿 `R_arr`，但現場未全部吃下而改賣他港／斬倉／在艙 |",
            f"| └─ 其中 (4a) 期末仍在船艙未賣存貨清算估價 | {p3.d4a_end_hold_unsold_liq_whole:,.1f} | {_round_pct(p3.d4a_end_hold_unsold_liq_whole, arr_gap):.1f}% | 成本 `{p3.d4a_end_hold_unsold_cost_whole:,.1f}` 元之在艙貨物還沒賣出（非真虧損，僅壓資金） |",
            f"| └─ 其中 (4b) 到港滯銷改賣與斬倉真損折讓 | {p3.d4b_leftover_and_stoploss_loss_whole:+,.1f} | {_round_pct(p3.d4b_leftover_and_stoploss_loss_whole, arr_gap):.1f}% | ④ − (4a) |",
            f"| *（對照口徑：以抵達前「滾動 24 小時」拆 ②＋③）* | 途間 `{p3.r2_earlier_voyage_drift_whole:+,.1f}` ({_round_pct(p3.r2_earlier_voyage_drift_whole, arr_gap):.1f}%) ／ 前24h `{p3.r3_last_24h_rivals_whole:+,.1f}` ({_round_pct(p3.r3_last_24h_rivals_whole, arr_gap):.1f}%) | 合計 `{p3.r2_earlier_voyage_drift_whole + p3.r3_last_24h_rivals_whole:+,.1f}` | 與上方 ②＋③ `{p3.d2_prior_days_drift_whole + p3.d3_same_day_rivals_whole:+,.1f}` 嚴格相等 |",
            "",
            "### 3-C 「單艘船自身貨量壓低售價（Self-Price-Impact）」專項拆解",
            "",
            f"- **規劃起航時**：若按開盤首單位市價計算可得 `{p3.arrived_r_flat_exp_whole:,.1f}` 元，AI 積分時已自行扣除自身貨量滑價 `{p3.arrived_planned_self_impact_whole:,.1f}` 元，故實際帳面計為 `{p3.arrived_r_exp_whole:,.1f}` 元。",
            f"- **實際抵港時**：按到港開盤首單位市價可得 `{p3.arrived_r_flat_arr_whole:,.1f}` 元，實際自身整批倒貨沿五段曲線滑價共吃掉 **`{p3.arrived_actual_self_impact_whole:,.1f}`** 元（佔開盤總估值 `{_round_pct(p3.arrived_actual_self_impact_whole, p3.arrived_r_flat_arr_whole):.1f}%`），剩 `{p3.arrived_r_arr_whole:,.1f}` 元。",
            f"- **將「起航預期 vs 到港整批賣出落差」`{p3.arrived_r_exp_whole - p3.arrived_r_arr_whole:+,.1f}` 元精確分為兩半**：",
            f"  1. **開盤首單位市價下跌 (`R_flat_exp − R_flat_arr`)**：`{p3.arrived_opening_spot_drop_whole:+,.1f}` 元（{_round_pct(p3.arrived_opening_spot_drop_whole, arr_gap):.1f}% of total gap）",
            f"  2. **超預期擴大之自身貨量壓價 (`I_arr − I_exp`)**：`{p3.arrived_extra_self_impact_whole:+,.1f}` 元（{_round_pct(p3.arrived_extra_self_impact_whole, arr_gap):.1f}% of total gap）",
            f"- **Step 1 到港半路停賣（為何④高達 `{p3.d4_post_arrival_shortfall_whole:+,.1f}` 元？）**：",
            f"  - 到港時連**開盤第一單位淨價**都低於成本（市場已被他人打穿）：`{p3.partial_opening_below_cost_lots:,}` 批，該批損失 `{p3.partial_opening_below_cost_profit_loss_whole:+,.1f}` 元",
            f"  - 到港時**開盤價仍有賺或平本**，但**自身貨量太大把邊際價格壓破成本線**而半路停賣轉滯銷／斬倉：**`{p3.partial_self_impact_cutoff_lots:,}` 批**，該批落差 **`{p3.partial_self_impact_cutoff_profit_loss_whole:+,.1f}` 元**",
            "",
            "| 自身壓價分組 | 貨批數 | 預期開盤均價營收 | AI預扣自身壓價 | 到港開盤營收 | 到港實際自身壓價(佔比) | 超預期自身壓價 | 開盤市價下跌 | FIFO 實收淨現金 |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
        ]
    )
    for imp_row in p3.self_impact_by_ship_type + p3.self_impact_by_port_tier:
        lines.append(
            f"| {imp_row.group_label} | {imp_row.lot_count:,} | {imp_row.r_flat_exp_whole:,.1f} | {imp_row.planned_self_impact_whole:,.1f} | "
            f"{imp_row.r_flat_arr_whole:,.1f} | {imp_row.arrival_self_impact_whole:,.1f} ({imp_row.arrival_impact_pct_of_arr_flat:.1f}%) | "
            f"{imp_row.extra_self_impact_whole:+,.1f} | {imp_row.opening_spot_drop_whole:+,.1f} | {imp_row.actual_fifo_cash_whole:,.1f} |"
        )

    lines.extend(
        [
            "",
            "### 3-D 「同日／24 小時內撞船 vs 獨自抵達」實盤對照表",
            "",
            "| 情境對照 | 貨批數 | 佔比 | 買貨成本 | 原預期毛利 | 到港曲線毛利 | FIFO 實際毛利 | **毛利實現率** | 未能全清/斬倉比率 |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
        ]
    )
    for col_row in p3.same_day_collision_splits + p3.rolling_24h_collision_splits:
        lines.append(
            f"| {col_row.group_label} | {col_row.lot_count:,} | {col_row.share_pct:.1f}% | {col_row.buy_cost_whole:,.1f} | "
            f"{col_row.expected_new_profit_whole:,.1f} | {col_row.arrival_curve_profit_whole:+,.1f} | "
            f"{col_row.realized_fifo_profit_whole:+,.1f} | **{col_row.realization_pct:.1f}%** | {col_row.stoploss_or_partial_lot_pct:.1f}% |"
        )

    if rep.dataset1_by_mandate_role:
        lines.extend(
            [
                "",
                "---",
                "",
                "## 四、班輪（Liner）vs 機動船（Roamer）雙軌與流派摘要",
                "",
                "### 4-A 抵港節奏與同日撞車拆分",
                "",
                "| 船隊軌別 | 抵港貨批數 | ≤24小時 | 24~72小時 | 間隔中位 / 均 (h) | 同日 3+ (最大) | 滾動24h 3+ |",
                "|---|---:|---:|---:|---|---|---|",
            ]
        )
        for row in rep.dataset1_by_mandate_role:
            lines.append(
                f"| {row.group_label} | {row.arrival_events:,} | {row.gap_le_24h_pct:.1f}% | "
                f"{row.gap_24_to_72h_pct:.1f}% | {row.gap_median_hours:.1f} / {row.gap_mean_hours:.1f} | "
                f"{row.same_day_cluster_3plus_pct:.1f}%({row.same_day_max_cluster}) | "
                f"{row.rolling_24h_3plus_pct:.1f}%({row.rolling_24h_max_cluster}) |"
            )

    if p3.liner_vs_roamer_splits:
        lines.extend(
            [
                "",
                "### 4-B 毛利實現率拆分（班輪 vs 機動）",
                "",
                "| 船隊軌別 | 貨批數 | 佔比 | 買貨成本 | 原預期毛利 | FIFO 實際毛利 | 毛利實現率 | 未能全清/斬倉 |",
                "|---|---:|---:|---:|---:|---:|---:|---:|",
            ]
        )
        for col_row in p3.liner_vs_roamer_splits:
            lines.append(
                f"| {col_row.group_label} | {col_row.lot_count:,} | {col_row.share_pct:.1f}% | "
                f"{col_row.buy_cost_whole:,.1f} | {col_row.expected_new_profit_whole:,.1f} | "
                f"{col_row.realized_fifo_profit_whole:+,.1f} | **{col_row.realization_pct:.1f}%** | "
                f"{col_row.stoploss_or_partial_lot_pct:.1f}% |"
            )
        lines.append(
            f"- **7A 現地斬倉與動態擴編拆解**：動態新增船 `{rep.ships_added:,}` 艘；"
            f"現地 7A 合計 `{rep.stop_loss_local_liquidations:,}` 次（班輪 `{rep.liner_stop_loss_local_liquidations:,}` 次／`{rep.liner_stop_loss_local_sold_qty:,.1f}` 單位、"
            f"機動 `{rep.roamer_stop_loss_local_liquidations:,}` 次／`{rep.roamer_stop_loss_local_sold_qty:,.1f}` 單位）"
        )

    if rep.phase_timings_seconds:
        tot_p = sum(rep.phase_timings_seconds.values())
        lines.extend(
            [
                "",
                f"### 4-C 效能耗時摘要（`{rep.elapsed_seconds}` 秒，均 `{rep.ms_per_tick}` ms/tick，記憶體 `{rep.peak_memory_mb}` MB）",
                "",
                "| 階段鍵 | 耗時(秒) | 日均(ms/天) | 佔比 |",
                "|---|---:|---:|---:|",
            ]
        )
        for pk, sec in sorted(
            rep.phase_timings_seconds.items(), key=lambda kv: kv[1], reverse=True
        )[:10]:
            pct = (
                round((sec * float(PERCENT_MULTIPLIER)) / tot_p, PCT_ROUND_DIGITS)
                if tot_p > 0.0
                else 0.0
            )
            ms_d = rep.phase_timings_ms_per_day.get(pk, 0.0)
            lines.append(f"| `{pk}` | {sec:.3f} | {ms_d:.3f} | {pct:.1f}% |")

    lines.append("")
    return "\n".join(lines)


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="執行《白銀世紀》L4A 第一步三組病因唯讀診斷")
    parser.add_argument("--data-dir", type=Path, default=Path(DEFAULT_DATA_DIR))
    parser.add_argument("--days", type=int, default=DEFAULT_SIMULATION_DAYS)
    parser.add_argument("--startup-cash", type=int, default=DEFAULT_STARTUP_CAPITAL_WHOLE)
    parser.add_argument("--seed", type=int, default=None)
    parser.add_argument("--output-json", type=Path, default=None)
    parser.add_argument("--output-md", type=Path, default=None)
    parser.add_argument("--actions-run-url", type=str, default=None)
    return parser


def main() -> int:
    args = _build_arg_parser().parse_args()
    report = run_l4a_diagnostic(
        data_dir=args.data_dir,
        days=args.days,
        startup_cash_whole=args.startup_cash,
        allow_negative_buy=DEFAULT_ALLOW_NEGATIVE_BUY,
        seed_override=args.seed,
        actions_run_url=args.actions_run_url,
    )
    md_text = format_markdown_report(report)
    if args.output_md is not None:
        args.output_md.write_text(md_text, encoding="utf-8")
    if args.output_json is not None:
        payload: dict[str, Any] = asdict(report)
        args.output_json.write_text(
            json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
    print(md_text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
