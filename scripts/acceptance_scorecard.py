"""《白銀世紀》L4A 散商 AI 模組化重構：體檢與診斷關鍵指標純數據擷取腳本。

設計規範：
- 嚴格只做「結構化純數據擷取＋基線對照差值試算」，絕不包含任何自動 PASS / WARN / FAIL 判定。
- 內建可擴充指標註冊架構（`MetricSpec`），日後新增對照指標只需註冊新的擷取器即可。
- 向下相容舊版 `l4a-intel-baseline` 報告（缺少新欄位時顯示 `N/A`，不拋出 `KeyError`）。
"""

from __future__ import annotations

import argparse
import json
from collections.abc import Callable
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any

PERCENT_SCALE = 100.0
ROUND_ONE_DIGIT = 1
ROUND_TWO_DIGITS = 2
ROUND_THREE_DIGITS = 3

TARGET_RICE_PORTS: tuple[tuple[str, str], ...] = (
    ("brunei", "汶萊"),
    ("naha", "那霸"),
    ("sakai", "堺"),
    ("melaka", "麻六甲"),
    ("ningbo", "寧波"),
    ("batavia", "巴達維亞"),
)

ARCHETYPE_LABELS: tuple[tuple[str, str], ...] = (
    ("regional_staple", "近海民生商 (regional_staple)"),
    ("trunk_merchant", "主幹特產商 (trunk_merchant)"),
    ("venture_arbitrageur", "遠洋急單商 (venture_arbitrageur)"),
)


@dataclass(frozen=True)
class MetricSpec:
    """單一對照指標註冊定義（唯讀純數據規格）。"""

    metric_id: str
    group_key: str
    label_zh: str
    unit: str
    digits: int
    extractor: Callable[[dict[str, Any] | None, dict[str, Any] | None], float | int | None]


@dataclass(frozen=True)
class ScorecardRow:
    metric_id: str
    group_key: str
    label_zh: str
    unit: str
    current_value: float | int | None
    compare_value: float | int | None
    delta_value: float | int | None


@dataclass(frozen=True)
class AcceptanceScorecard:
    schema_version: str
    groups: tuple[tuple[str, str], ...]
    rows: tuple[ScorecardRow, ...]
    archetype_rows: tuple[dict[str, Any], ...]
    rice_port_rows: tuple[dict[str, Any], ...]
    liner_vs_roamer_rows: tuple[dict[str, Any], ...]


def _as_dict(val: Any) -> dict[str, Any] | None:
    return val if isinstance(val, dict) else None


def _as_list(val: Any) -> list[dict[str, Any]]:
    if not isinstance(val, list):
        return []
    return [x for x in val if isinstance(x, dict)]


def _funded_subrun(base: dict[str, Any] | None) -> dict[str, Any] | None:
    if base is None:
        return None
    sub = _as_dict(base.get("funded_subrun"))
    if sub is not None:
        return sub
    return base if "trader_records" in base else None


def _get_num(obj: dict[str, Any] | None, key: str) -> float | int | None:
    if obj is None or key not in obj:
        return None
    val = obj[key]
    if isinstance(val, bool):
        return None
    if isinstance(val, (int, float)):
        return val
    return None


def _first_non_none(*vals: float | int | None) -> float | int | None:
    for v in vals:
        if v is not None:
            return v
    return None


def _sum_city_field(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    field_name: str,
) -> int | None:
    sub = _funded_subrun(base)
    if sub is not None:
        creps = _as_list(sub.get("city_reports"))
        if creps:
            if all(field_name in c for c in creps):
                return sum(int(c[field_name]) for c in creps)
    if diag is not None:
        csums = _as_list(diag.get("city_summaries"))
        if csums and all(field_name in c for c in csums):
            return sum(int(c[field_name]) for c in csums)
    return None


def _sum_city_class_end(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    class_key: str,
) -> int | None:
    sub = _funded_subrun(base)
    if sub is not None:
        creps = _as_list(sub.get("city_reports"))
        if creps:
            total = 0
            for c in creps:
                cls_map = _as_dict(c.get("pops_end_by_class"))
                if cls_map is None or class_key not in cls_map:
                    total = -1
                    break
                total += int(cls_map[class_key])
            if total >= 0:
                return total
    if diag is not None:
        csums = _as_list(diag.get("city_summaries"))
        if csums:
            total = 0
            for c in csums:
                cls_map = _as_dict(c.get("pops_end_by_class"))
                if cls_map is None or class_key not in cls_map:
                    total = -1
                    break
                total += int(cls_map[class_key])
            if total >= 0:
                return total
    return None


def _dataset1_overall_row(
    diag: dict[str, Any] | None, index: int = 0
) -> dict[str, Any] | None:
    if diag is None:
        return None
    rows = _as_list(diag.get("dataset1_overall"))
    if len(rows) <= index:
        return None
    return rows[index]


def _phase_Source(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> dict[str, Any] | None:
    sub = _funded_subrun(base)
    if sub is not None and _as_dict(sub.get("phase_timings_seconds")):
        return sub
    if diag is not None and _as_dict(diag.get("phase_timings_seconds")):
        return diag
    return None


def _phase_share_pct(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    phase_key: str,
) -> float | None:
    src = _phase_Source(base, diag)
    if src is None:
        return None
    secs_map = _as_dict(src.get("phase_timings_seconds"))
    if not secs_map:
        return None
    tot = sum(float(v) for v in secs_map.values() if isinstance(v, (int, float)))
    if tot <= 0.0:
        return None
    val = secs_map.get(phase_key, 0.0)
    if not isinstance(val, (int, float)):
        return None
    return round((float(val) * PERCENT_SCALE) / tot, ROUND_TWO_DIGITS)


def _phase_ms_per_day(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    *phase_keys: str,
) -> float | None:
    src = _phase_Source(base, diag)
    if src is None:
        return None
    ms_map = _as_dict(src.get("phase_timings_ms_per_day"))
    if not ms_map:
        return None
    if not any(pk in ms_map for pk in phase_keys):
        return None
    total = 0.0
    for pk in phase_keys:
        v = ms_map.get(pk, 0.0)
        if isinstance(v, (int, float)):
            total += float(v)
    return round(total, ROUND_TWO_DIGITS)


def _trader_net_profit_total(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> float | None:
    sub = _funded_subrun(base)
    if sub is not None:
        recs = _as_list(sub.get("trader_records"))
        if recs:
            return round(
                sum(float(r.get("net_profit_whole", 0.0)) for r in recs),
                ROUND_ONE_DIGIT,
            )
    if diag is not None:
        ts = _as_dict(diag.get("trader_summary"))
        if ts is not None:
            v = _get_num(ts, "total_net_profit_whole")
            if v is not None:
                return round(float(v), ROUND_ONE_DIGIT)
    return None


def _trader_weakest_cash(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> float | None:
    sub = _funded_subrun(base)
    if sub is not None:
        v = _get_num(sub, "min_trader_final_whole")
        if v is not None:
            return round(float(v), ROUND_ONE_DIGIT)
    if diag is not None:
        ts = _as_dict(diag.get("trader_summary"))
        if ts is not None:
            v = _get_num(ts, "weakest_final_balance_whole")
            if v is not None:
                return round(float(v), ROUND_ONE_DIGIT)
    return None


def _find_rice_port_row(
    diag: dict[str, Any] | None, port_id: str
) -> dict[str, Any] | None:
    if diag is None:
        return None
    for r in _as_list(diag.get("dataset2_ports")):
        if r.get("port_id") == port_id:
            return r
    return None


def _profit_realization_pct(diag: dict[str, Any] | None) -> float | None:
    if diag is None:
        return None
    p3 = _as_dict(diag.get("dataset3_profit_gap"))
    if p3 is None:
        return None
    exp_v = _get_num(p3, "arrived_expected_new_profit_whole")
    real_v = _get_num(p3, "arrived_realized_fifo_profit_whole")
    if exp_v is None or real_v is None or float(exp_v) == 0.0:
        return None
    return round((float(real_v) * PERCENT_SCALE) / float(exp_v), ROUND_ONE_DIGIT)


def build_metric_registry() -> tuple[tuple[tuple[str, str], ...], tuple[MetricSpec, ...]]:
    """建構可擴充之五類核對指標註冊清單。"""
    groups: tuple[tuple[str, str], ...] = (
        ("conservation", "一、守恆與對帳零誤差硬紅線"),
        ("livelihood", "二、人口、工坊與民生穩糧供給（實盤模式）"),
        ("clustering", "三、扎堆、撞車與交易品質"),
        ("trader_health", "四、22 商實盤健康與流派生態平衡"),
        ("performance", "五、效能與算力預算"),
    )

    specs: tuple[MetricSpec, ...] = (
        # 1. 守恆與零誤差
        MetricSpec(
            "max_money_imbalance_raw",
            "conservation",
            "每日金錢守恆最大誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "max_money_imbalance_raw"),
                _get_num(d, "max_money_imbalance_raw"),
            ),
        ),
        MetricSpec(
            "full_replay_money_imbalance_raw",
            "conservation",
            "全帳重播誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "full_replay_money_imbalance_raw"),
                _get_num(d, "full_replay_money_imbalance_raw"),
            ),
        ),
        MetricSpec(
            "max_goods_imbalance_raw",
            "conservation",
            "全球貨物守恆最大誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "max_goods_imbalance_raw"),
                _get_num(d, "max_goods_imbalance_raw"),
            ),
        ),
        MetricSpec(
            "crew_mismatch_count",
            "conservation",
            "水手編制流失／不符數",
            "艘",
            0,
            lambda b, _d: _get_num(_funded_subrun(b), "crew_mismatch_count"),
        ),
        MetricSpec(
            "zombie_fleet_count",
            "conservation",
            "僵屍滯貨船數",
            "隊",
            0,
            lambda b, _d: _get_num(_funded_subrun(b), "zombie_fleet_count"),
        ),
        MetricSpec(
            "max_trader_pnl_diff_raw",
            "conservation",
            "商人逐帳對帳最大誤差",
            "raw",
            0,
            lambda b, _d: _get_num(_funded_subrun(b), "max_trader_pnl_diff_raw"),
        ),
        MetricSpec(
            "fleet_time_mismatch_count",
            "conservation",
            "船隊工時不符數",
            "隊",
            0,
            lambda b, _d: _get_num(_funded_subrun(b), "fleet_time_mismatch_count"),
        ),
        MetricSpec(
            "buy_cost_reconcile_diff_raw",
            "conservation",
            "診斷買貨帳本誤差",
            "raw",
            0,
            lambda _b, d: _get_num(d, "buy_cost_reconcile_diff_raw"),
        ),
        MetricSpec(
            "fifo_vs_ledger_gross_profit_diff_raw",
            "conservation",
            "FIFO vs 帳本毛利誤差",
            "raw",
            0,
            lambda _b, d: _get_num(d, "fifo_vs_ledger_gross_profit_diff_raw"),
        ),
        MetricSpec(
            "reconstructed_expected_profit_diff_raw",
            "conservation",
            "預期毛利還原誤差",
            "raw",
            0,
            lambda _b, d: _get_num(d, "reconstructed_expected_profit_diff_raw"),
        ),
        # 2. 人口與民生穩糧
        MetricSpec(
            "total_pop_end",
            "livelihood",
            "期末全海圖總人口",
            "人",
            0,
            lambda b, d: _first_non_none(
                _sum_city_field(b, None, "pop_end"),
                _get_num(d, "total_pop"),
            ),
        ),
        MetricSpec(
            "pop_poor_end",
            "livelihood",
            "├─ 期末貧民",
            "人",
            0,
            lambda b, d: _sum_city_class_end(b, d, "poor"),
        ),
        MetricSpec(
            "pop_middle_end",
            "livelihood",
            "├─ 期末中產",
            "人",
            0,
            lambda b, d: _sum_city_class_end(b, d, "middle"),
        ),
        MetricSpec(
            "pop_elite_end",
            "livelihood",
            "└─ 期末精英",
            "人",
            0,
            lambda b, d: _sum_city_class_end(b, d, "elite"),
        ),
        MetricSpec(
            "rice_shortage_city_days",
            "livelihood",
            "全 16 城缺米合計城日",
            "城日",
            0,
            lambda b, d: _sum_city_field(b, d, "rice_shortage_days"),
        ),
        MetricSpec(
            "salt_shortage_city_days",
            "livelihood",
            "全 16 城缺鹽合計城日",
            "城日",
            0,
            lambda b, d: _sum_city_field(b, d, "salt_shortage_days"),
        ),
        MetricSpec(
            "active_workshops_end",
            "livelihood",
            "期末在營工坊合計數",
            "座",
            0,
            lambda b, d: _sum_city_field(b, d, "active_workshops"),
        ),
        MetricSpec(
            "mothballed_workshops_end",
            "livelihood",
            "期末停產封存工坊數",
            "座",
            0,
            lambda b, d: _sum_city_field(b, d, "mothballed_workshops"),
        ),
        MetricSpec(
            "built_housing_total",
            "livelihood",
            "期間 D1 完工住宅合計",
            "棟",
            0,
            lambda b, d: _sum_city_field(b, d, "built_housing_count"),
        ),
        MetricSpec(
            "built_workshop_total",
            "livelihood",
            "期間 D1 完工工坊合計",
            "座",
            0,
            lambda b, d: _sum_city_field(b, d, "built_workshop_count"),
        ),
        MetricSpec(
            "small_ports_rice_trips",
            "livelihood",
            "四座小港運米合計趟數",
            "趟",
            0,
            lambda _b, d: _get_num(
                _find_rice_port_row(d, "small_ports_total"), "trips"
            ),
        ),
        # 3. 扎堆、撞車與品質
        MetricSpec(
            "depart_3plus_herd_pct",
            "clustering",
            "出發同貨 3+ 扎堆率",
            "%",
            1,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "same_good_clustering_3plus_pct"),
                _get_num(d, "same_good_clustering_3plus_pct"),
            ),
        ),
        MetricSpec(
            "arrival_le_24h_pct",
            "clustering",
            "抵達 ≤ 24h 同港同貨集中率",
            "%",
            1,
            lambda _b, d: _get_num(_dataset1_overall_row(d, 0), "gap_le_24h_pct"),
        ),
        MetricSpec(
            "arrival_same_day_3plus_pct",
            "clustering",
            "抵達同日 3+ 撞車率",
            "%",
            1,
            lambda _b, d: _get_num(
                _dataset1_overall_row(d, 0), "same_day_cluster_3plus_pct"
            ),
        ),
        MetricSpec(
            "arrived_profit_realization_pct",
            "clustering",
            "已抵港新買貨批毛利實現率",
            "%",
            1,
            lambda _b, d: _profit_realization_pct(d),
        ),
        MetricSpec(
            "stop_loss_local_count",
            "clustering",
            "7A 就地斬倉筆數",
            "次",
            0,
            lambda b, d: _first_non_none(
                _get_num(
                    _as_dict((_funded_subrun(b) or {}).get("telemetry")),
                    "stop_loss_local_liquidations",
                ),
                _get_num(d, "stop_loss_local_liquidations"),
            ),
        ),
        MetricSpec(
            "stop_loss_local_qty",
            "clustering",
            "7A 就地斬倉貨物總量",
            "單位",
            1,
            lambda b, _d: _get_num(_funded_subrun(b), "stop_loss_local_sold_qty"),
        ),
        # 4. 商人健康與流派生態
        MetricSpec(
            "traders_total_net_profit_whole",
            "trader_health",
            "22 商實盤總淨利",
            "元",
            1,
            _trader_net_profit_total,
        ),
        MetricSpec(
            "weakest_trader_final_cash_whole",
            "trader_health",
            "22 商最弱期末現金",
            "元",
            1,
            _trader_weakest_cash,
        ),
        # 5. 效能與算力預算
        MetricSpec(
            "day_trader_advisor_plan_pct",
            "performance",
            "策略顧問層耗時佔比 (day_trader_advisor_plan)",
            "%",
            2,
            lambda b, d: _phase_share_pct(b, d, "day_trader_advisor_plan"),
        ),
        MetricSpec(
            "day_trader_advisor_plan_ms_per_day",
            "performance",
            "策略顧問層日均耗時 (day_trader_advisor_plan)",
            "ms/天",
            2,
            lambda b, d: _phase_ms_per_day(b, d, "day_trader_advisor_plan"),
        ),
        MetricSpec(
            "tick_trader_route_eval_buy_ms_per_day",
            "performance",
            "航線評估與買貨耗時 (tick_trader_route_eval_buy)",
            "ms/天",
            2,
            lambda b, d: _phase_ms_per_day(b, d, "tick_trader_route_eval_buy"),
        ),
        MetricSpec(
            "trader_eval_plus_advisor_ms_per_day",
            "performance",
            "評估與顧問合計日均耗時",
            "ms/天",
            2,
            lambda b, d: _phase_ms_per_day(
                b, d, "tick_trader_route_eval_buy", "day_trader_advisor_plan"
            ),
        ),
        MetricSpec(
            "diag_elapsed_seconds",
            "performance",
            "診斷模擬總耗時",
            "秒",
            3,
            lambda _b, d: _get_num(d, "elapsed_seconds"),
        ),
        MetricSpec(
            "funded_ms_per_tick",
            "performance",
            "實盤均速 (ms/tick)",
            "ms/tick",
            3,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "ms_per_tick"),
                _get_num(d, "ms_per_tick"),
            ),
        ),
        MetricSpec(
            "peak_memory_mb",
            "performance",
            "模擬峰值記憶體",
            "MB",
            2,
            lambda b, d: _first_non_none(
                _get_num(d, "peak_memory_mb"),
                _get_num(_funded_subrun(b), "peak_memory_mb"),
            ),
        ),
    )
    return (groups, specs)


def _extract_archetype_rows(
    cur_base: dict[str, Any] | None,
    cur_diag: dict[str, Any] | None,
    cmp_base: dict[str, Any] | None,
    cmp_diag: dict[str, Any] | None,
) -> tuple[dict[str, Any], ...]:
    def _pick_arch_map(
        b: dict[str, Any] | None, d: dict[str, Any] | None
    ) -> dict[str, Any] | None:
        sub = _funded_subrun(b)
        if sub is not None:
            m = _as_dict(sub.get("archetype_summaries"))
            if m:
                return m
        if d is not None:
            ts = _as_dict(d.get("trader_summary"))
            if ts is not None:
                m = _as_dict(ts.get("archetype_summaries"))
                if m:
                    return m
        return None

    cur_map = _pick_arch_map(cur_base, cur_diag) or {}
    cmp_map = _pick_arch_map(cmp_base, cmp_diag) or {}
    rows: list[dict[str, Any]] = []
    for arch_key, arch_label in ARCHETYPE_LABELS:
        c_info = _as_dict(cur_map.get(arch_key))
        p_info = _as_dict(cmp_map.get(arch_key))
        rows.append(
            {
                "archetype": arch_key,
                "label_zh": arch_label,
                "count": c_info.get("count") if c_info is not None else None,
                "total_net_profit_whole": (
                    c_info.get("total_net_profit_whole")
                    if c_info is not None
                    else None
                ),
                "avg_net_profit_whole": (
                    c_info.get("avg_net_profit_whole") if c_info is not None else None
                ),
                "weakest_final_balance_whole": (
                    c_info.get("weakest_final_balance_whole")
                    if c_info is not None
                    else None
                ),
                "liner_trade_dispatches": (
                    c_info.get("liner_trade_dispatches")
                    if c_info is not None
                    else None
                ),
                "roamer_trade_dispatches": (
                    c_info.get("roamer_trade_dispatches")
                    if c_info is not None
                    else None
                ),
                "compare_total_net_profit_whole": (
                    p_info.get("total_net_profit_whole")
                    if p_info is not None
                    else None
                ),
                "compare_weakest_final_balance_whole": (
                    p_info.get("weakest_final_balance_whole")
                    if p_info is not None
                    else None
                ),
            }
        )
    return tuple(rows)


def _extract_rice_port_rows(
    cur_diag: dict[str, Any] | None,
    cmp_diag: dict[str, Any] | None,
) -> tuple[dict[str, Any], ...]:
    rows: list[dict[str, Any]] = []
    for pid, label in TARGET_RICE_PORTS:
        c_row = _find_rice_port_row(cur_diag, pid)
        p_row = _find_rice_port_row(cmp_diag, pid)
        rows.append(
            {
                "port_id": pid,
                "name_zh": label,
                "trips": c_row.get("trips") if c_row else None,
                "median_days_of_cons": (
                    c_row.get("median_days_of_cons") if c_row else None
                ),
                "gt_10_days_pct": c_row.get("gt_10_days_pct") if c_row else None,
                "inter_arrival_max_days": (
                    c_row.get("inter_arrival_max_days") if c_row else None
                ),
                "compare_trips": p_row.get("trips") if p_row else None,
                "compare_inter_arrival_max_days": (
                    p_row.get("inter_arrival_max_days") if p_row else None
                ),
            }
        )
    return tuple(rows)


def _extract_liner_vs_roamer_rows(
    cur_diag: dict[str, Any] | None,
) -> tuple[dict[str, Any], ...]:
    if cur_diag is None:
        return ()
    d1_rows = _as_list(cur_diag.get("dataset1_by_mandate_role"))
    p3 = _as_dict(cur_diag.get("dataset3_profit_gap")) or {}
    d3_rows = _as_list(p3.get("liner_vs_roamer_splits"))
    by_label_d3 = {str(r.get("group_label", "")): r for r in d3_rows}
    out: list[dict[str, Any]] = []
    for r1 in d1_rows:
        lbl = str(r1.get("group_label", ""))
        r3 = by_label_d3.get(lbl)
        out.append(
            {
                "group_label": lbl,
                "arrival_events": r1.get("arrival_events"),
                "gap_le_24h_pct": r1.get("gap_le_24h_pct"),
                "same_day_cluster_3plus_pct": r1.get("same_day_cluster_3plus_pct"),
                "lot_count": r3.get("lot_count") if r3 else None,
                "realized_fifo_profit_whole": (
                    r3.get("realized_fifo_profit_whole") if r3 else None
                ),
                "realization_pct": r3.get("realization_pct") if r3 else None,
            }
        )
    return tuple(out)


def extract_scorecard(
    *,
    baseline_json: dict[str, Any] | None = None,
    diag_json: dict[str, Any] | None = None,
    compare_baseline_json: dict[str, Any] | None = None,
    compare_diag_json: dict[str, Any] | None = None,
) -> AcceptanceScorecard:
    """萃取單頁純數據報表（絕不含自動及格／退回判定邏輯）。"""
    groups, specs = build_metric_registry()
    has_compare = (
        compare_baseline_json is not None or compare_diag_json is not None
    )
    rows: list[ScorecardRow] = []
    for spec in specs:
        cur_val = spec.extractor(baseline_json, diag_json)
        cmp_val = (
            spec.extractor(compare_baseline_json, compare_diag_json)
            if has_compare
            else None
        )
        delta_val: float | int | None = None
        if cur_val is not None and cmp_val is not None:
            if isinstance(cur_val, int) and isinstance(cmp_val, int):
                delta_val = cur_val - cmp_val
            else:
                delta_val = round(float(cur_val) - float(cmp_val), spec.digits)
        rows.append(
            ScorecardRow(
                metric_id=spec.metric_id,
                group_key=spec.group_key,
                label_zh=spec.label_zh,
                unit=spec.unit,
                current_value=cur_val,
                compare_value=cmp_val,
                delta_value=delta_val,
            )
        )

    return AcceptanceScorecard(
        schema_version="l4a_acceptance_scorecard_v1",
        groups=groups,
        rows=tuple(rows),
        archetype_rows=_extract_archetype_rows(
            baseline_json, diag_json, compare_baseline_json, compare_diag_json
        ),
        rice_port_rows=_extract_rice_port_rows(diag_json, compare_diag_json),
        liner_vs_roamer_rows=_extract_liner_vs_roamer_rows(diag_json),
    )


def _fmt_num(val: float | int | None, digits: int) -> str:
    if val is None:
        return "N/A"
    if isinstance(val, int) or digits == 0:
        return f"{int(val):,}"
    return f"{float(val):,.{digits}f}"


def _fmt_delta(val: float | int | None, digits: int) -> str:
    if val is None:
        return "N/A"
    if isinstance(val, int) or digits == 0:
        return f"{int(val):+,}"
    return f"{float(val):+,.{digits}f}"


def format_scorecard_markdown(
    scorecard: AcceptanceScorecard,
    *,
    has_compare: bool = False,
) -> str:
    """輸出繁體中文單頁總覽 Markdown（僅客觀羅列指標與差值，不做自動裁決）。"""
    _, specs = build_metric_registry()
    digits_by_id = {s.metric_id: s.digits for s in specs}

    lines: list[str] = [
        "# 《白銀世紀》散商 AI 模組化重構（v11）驗收數據總覽（純客觀數據萃取）",
        "",
        "> 說明：本報告僅自動萃取並彙整模擬數據（不內嵌及格／失敗自動裁決），供人工對照檢視。",
        "",
    ]

    for g_key, g_title in scorecard.groups:
        g_rows = [r for r in scorecard.rows if r.group_key == g_key]
        lines.extend(["---", "", f"## {g_title}", ""])
        if has_compare:
            lines.append("| 指標名稱 | 本次重構數值 | 對照基線數值 | 差值 (本次−基線) | 單位 |")
            lines.append("|---|---:|---:|---:|---|")
            for row in g_rows:
                d = digits_by_id[row.metric_id]
                lines.append(
                    f"| {row.label_zh} | {_fmt_num(row.current_value, d)} | "
                    f"{_fmt_num(row.compare_value, d)} | {_fmt_delta(row.delta_value, d)} | {row.unit} |"
                )
        else:
            lines.append("| 指標名稱 | 實測數值 | 單位 |")
            lines.append("|---|---:|---|")
            for row in g_rows:
                d = digits_by_id[row.metric_id]
                lines.append(
                    f"| {row.label_zh} | {_fmt_num(row.current_value, d)} | {row.unit} |"
                )
        lines.append("")

    if scorecard.rice_port_rows:
        lines.extend(
            [
                "---",
                "",
                "## 重點港口運米與最長斷檔一覽（四小港 ＋ 寧波／巴達維亞）",
                "",
                "| 港口 | 本次運米趟數 | 單趟日耗中位 | >10天佔比 | 本次最長兩趟間隔 | 基線趟數 | 基線最長間隔 |",
                "|---|---:|---:|---:|---:|---:|---:|",
            ]
        )
        for pr in scorecard.rice_port_rows:
            lines.append(
                f"| {pr['name_zh']} ({pr['port_id']}) | {_fmt_num(pr['trips'], 0)} | "
                f"{_fmt_num(pr['median_days_of_cons'], 1)} 天 | {_fmt_num(pr['gt_10_days_pct'], 1)}% | "
                f"{_fmt_num(pr['inter_arrival_max_days'], 1)} 天 | {_fmt_num(pr['compare_trips'], 0)} | "
                f"{_fmt_num(pr['compare_inter_arrival_max_days'], 1)} 天 |"
            )
        lines.append("")

    if scorecard.archetype_rows:
        lines.extend(
            [
                "---",
                "",
                "## 商號三大流派實盤損益與最弱期末現金",
                "",
                "| 流派 | 商人數 | 本次總淨利(元) | 本次均淨利(元) | 本次最弱期末現金(元) | 班輪貿易/機動貿易 | 基線總淨利(元) |",
                "|---|---:|---:|---:|---:|---|---:|",
            ]
        )
        for ar in scorecard.archetype_rows:
            liner_c = _fmt_num(ar["liner_trade_dispatches"], 0)
            roamer_c = _fmt_num(ar["roamer_trade_dispatches"], 0)
            lines.append(
                f"| {ar['label_zh']} | {_fmt_num(ar['count'], 0)} | "
                f"{_fmt_num(ar['total_net_profit_whole'], 1)} | "
                f"{_fmt_num(ar['avg_net_profit_whole'], 1)} | "
                f"{_fmt_num(ar['weakest_final_balance_whole'], 1)} | "
                f"{liner_c} / {roamer_c} | "
                f"{_fmt_num(ar['compare_total_net_profit_whole'], 1)} |"
            )
        lines.append("")

    if scorecard.liner_vs_roamer_rows:
        lines.extend(
            [
                "---",
                "",
                "## 班輪（Liner）vs 機動船（Roamer）到港與毛利實現拆解",
                "",
                "| 船隊軌別 | 抵港事件數 | ≤24h 集中 | 同日 3+ 撞車 | 已結算批數 | FIFO 實賺毛利(元) | 毛利實現率 |",
                "|---|---:|---:|---:|---:|---:|---:|",
            ]
        )
        for lr in scorecard.liner_vs_roamer_rows:
            lines.append(
                f"| {lr['group_label']} | {_fmt_num(lr['arrival_events'], 0)} | "
                f"{_fmt_num(lr['gap_le_24h_pct'], 1)}% | {_fmt_num(lr['same_day_cluster_3plus_pct'], 1)}% | "
                f"{_fmt_num(lr['lot_count'], 0)} | {_fmt_num(lr['realized_fifo_profit_whole'], 1)} | "
                f"{_fmt_num(lr['realization_pct'], 1)}% |"
            )
        lines.append("")

    return "\n".join(lines)


def _load_optional_json(path: Path | None) -> dict[str, Any] | None:
    if path is None:
        return None
    raw = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(raw, dict):
        raise ValueError(f"預期 JSON 根節點為物件：{path}")
    return raw


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="《白銀世紀》L4A 體檢／診斷 JSON 純數據萃取腳本"
    )
    parser.add_argument("--baseline-json", type=Path, default=None)
    parser.add_argument("--diag-json", type=Path, default=None)
    parser.add_argument("--compare-baseline-json", type=Path, default=None)
    parser.add_argument("--compare-diag-json", type=Path, default=None)
    parser.add_argument("--out-md", type=Path, default=None)
    parser.add_argument("--out-json", type=Path, default=None)
    return parser


def main() -> int:
    args = _build_arg_parser().parse_args()
    if args.baseline_json is None and args.diag_json is None:
        raise SystemExit("請至少提供 --baseline-json 或 --diag-json 之一")

    cur_base = _load_optional_json(args.baseline_json)
    cur_diag = _load_optional_json(args.diag_json)
    cmp_base = _load_optional_json(args.compare_baseline_json)
    cmp_diag = _load_optional_json(args.compare_diag_json)

    scorecard = extract_scorecard(
        baseline_json=cur_base,
        diag_json=cur_diag,
        compare_baseline_json=cmp_base,
        compare_diag_json=cmp_diag,
    )
    has_compare = cmp_base is not None or cmp_diag is not None
    md_text = format_scorecard_markdown(scorecard, has_compare=has_compare)
    if args.out_md is not None:
        args.out_md.write_text(md_text, encoding="utf-8")
    if args.out_json is not None:
        args.out_json.write_text(
            json.dumps(asdict(scorecard), ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
    print(md_text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
