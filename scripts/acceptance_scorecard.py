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
DAYS_PER_YEAR = 360
MS_PER_SECOND = 1000.0
UNPROFILED_OVERHEAD_THRESHOLD_SEC = 0.05
MIN_INTERVAL_MILESTONES = 2

TARGET_RICE_PORTS: tuple[tuple[str, str], ...] = (
    ("brunei", "汶萊"),
    ("naha", "那霸"),
    ("sakai", "堺"),
    ("melaka", "麻六甲"),
    ("ningbo", "寧波"),
    ("batavia", "巴達維亞"),
)
TIMELINE_FOCUS_PORTS: tuple[tuple[str, str], ...] = TARGET_RICE_PORTS

ARCHETYPE_LABELS: tuple[tuple[str, str], ...] = (
    ("regional_staple", "近海民生商 (regional_staple)"),
    ("trunk_merchant", "主幹特產商 (trunk_merchant)"),
    ("venture_arbitrageur", "遠洋急單商 (venture_arbitrageur)"),
)

ARCHETYPE_SHORT_LABELS: dict[str, str] = {
    "regional_staple": "近海民生",
    "trunk_merchant": "主幹特產",
    "venture_arbitrageur": "遠洋急單",
}

MANDATE_ROLE_LABELS: dict[str, str] = {
    "staple_feeder_loop": "班輪 (穩糧補給)",
    "trunk_trade_loop": "班輪 (主幹特產)",
    "opportunist_roamer": "機動 (自由套利)",
    "liner": "班輪",
    "roamer": "機動",
}

PHASE_TIMING_LABELS: dict[str, str] = {
    "tick_voyage": "每小時：海上航行推進與抵港",
    "tick_hull_wear_and_repair": "每小時：靠港船體自然損耗與船塢維修檢查",
    "tick_harbor_lighterage": "每小時：靠港淺水港駁船轉運結算",
    "accounting_pnl_aggregation": "會計引擎：O(1) 損益與毛利／純利歸集",
    "tick_broker_intel_sync": "每小時：牙行靠港／出航雙向同步情報簿",
    "tick_port_scan_overhead": "每小時：港口與在港船隊排隊掃描",
    "tick_port_player_auto": "每小時：玩家自動航線",
    "tick_trader_arrival_sell": "每小時：散商靠港賣貨／斬倉／加掛新船",
    "tick_trader_intel_fetch": "每小時：散商拉取市場情報（各城快照）",
    "tick_trader_route_eval_buy": "每小時：散商航線最佳化／買貨裝船／調度",
    "day_city_lock_and_housing": "每日結算：鎖定市價＋住宅地段住滿分配",
    "day_city_settlement": "每日結算：居民配給／工坊生產／薪資租金／倉守恆",
    "day_city_pop_and_labor": "每日結算：滿意度更新＋5步人口流動＋補職",
    "day_city_construction_finish": "每日結算：工地落成啟用＋暫行重算消耗／價目",
    "day_d1_city_expansion": "每日結算：D1 城市動態擴建／減產／重啟週檢",
    "day_city_step10_pricing": "每日結算：步驟10重算隔日開盤價",
    "day_city_step10_ledger_verify": "每日結算：步驟10單城帳本守恆檢查",
    "day_world_crew_wages": "每日結算：全圖船員日薪過帳",
    "day_world_fleet_expansion": "每日結算：散商動態擴編定期檢視",
    "day_trader_advisor_plan": "每日結算：L2 商會戰略顧問交錯週檢",
    "day_shipbuilding_progression": "每日結算：L4C 船塢造船補料／施工推進與交船",
    "day_world_conservation": "每日結算：全圖金錢＋全球貨物守恆檢查",
    "harness_setup": "體檢腳本：讀檔與世界初始化",
    "harness_daily_stats": "體檢腳本：每日統計累計與工時計數",
    "harness_milestone_snapshot": "體檢腳本：里程碑全帳重播與報表快照",
}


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
    timeline_columns: tuple[str, ...] = ()
    timeline_rows: tuple[dict[str, Any], ...] = ()
    city_timeline_rows: tuple[dict[str, Any], ...] = ()
    runtime_total_seconds: float | None = None
    runtime_ms_per_day: float | None = None
    runtime_tracked_seconds: float | None = None
    runtime_interval_columns: tuple[str, ...] = ()
    runtime_phase_rows: tuple[dict[str, Any], ...] = ()
    ship_type_ecology_rows: tuple[dict[str, Any], ...] = ()
    accounting_summary: dict[str, Any] | None = None
    shipbuilding_telemetry: dict[str, Any] | None = None
    city_name_by_id: dict[str, str] | None = None
    stage1_telemetry: dict[str, Any] | None = None
    stage2_telemetry: dict[str, Any] | None = None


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
    if not secs_map or phase_key not in secs_map:
        return None
    tot = sum(float(v) for v in secs_map.values() if isinstance(v, (int, float)))
    if tot <= 0.0:
        return None
    val = secs_map[phase_key]
    if not isinstance(val, (int, float)):
        return None
    return round((float(val) * PERCENT_SCALE) / tot, ROUND_TWO_DIGITS)


def _hull_tel(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> dict[str, Any] | None:
    sub = _funded_subrun(base)
    if sub is not None:
        ht = _as_dict(sub.get("hull_repair_telemetry"))
        if ht:
            return ht
    if diag is not None:
        ht = _as_dict(diag.get("hull_repair_telemetry"))
        if ht:
            return ht
    return None


def _hull_num(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    key: str,
) -> float | int | None:
    return _get_num(_hull_tel(base, diag), key)


def _lighterage_tel(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> dict[str, Any] | None:
    sub = _funded_subrun(base)
    if sub is not None:
        hl = _as_dict(sub.get("harbor_lighterage_telemetry"))
        if hl:
            return hl
    if diag is not None:
        hl = _as_dict(diag.get("harbor_lighterage_telemetry"))
        if hl:
            return hl
    return None


def _lighterage_num(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    key: str,
) -> float | int | None:
    return _get_num(_lighterage_tel(base, diag), key)


def _accounting_sum(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> dict[str, Any] | None:
    sub = _funded_subrun(base)
    if sub is not None:
        acc = _as_dict(sub.get("accounting_summary"))
        if acc:
            return acc
    if diag is not None:
        acc = _as_dict(diag.get("accounting_summary"))
        if acc:
            return acc
    return None


def _shipbuilding_tel(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> dict[str, Any] | None:
    sub = _funded_subrun(base)
    if sub is not None:
        sb = _as_dict(sub.get("shipbuilding_telemetry"))
        if sb:
            return sb
    if diag is not None:
        sb = _as_dict(diag.get("shipbuilding_telemetry"))
        if sb:
            return sb
    return None


def _shipbuilding_top_num(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    key: str,
) -> float | int | None:
    return _first_non_none(
        _get_num(_funded_subrun(base), key),
        _get_num(diag, key),
    )


def _shipbuilding_sum_num(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    key: str,
) -> float | int | None:
    sb = _shipbuilding_tel(base, diag)
    if sb is None:
        return None
    return _get_num(_as_dict(sb.get("summary")), key)


def _shipbuilding_wait_avg(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    stage_key: str,
) -> float | int | None:
    sb = _shipbuilding_tel(base, diag)
    if sb is None:
        return None
    waits = _as_dict(sb.get("wait_stages"))
    if waits is None:
        return None
    return _get_num(_as_dict(waits.get(stage_key)), "avg")


def _ship_ecology_rows(
    base: dict[str, Any] | None, diag: dict[str, Any] | None
) -> tuple[dict[str, Any], ...]:
    sub = _funded_subrun(base)
    if sub is not None:
        eco = _as_list(sub.get("ship_type_ecology"))
        if eco:
            return tuple(eco)
    if diag is not None:
        eco = _as_list(diag.get("ship_type_ecology"))
        if eco:
            return tuple(eco)
    return ()


def _phase_ms_per_day(
    base: dict[str, Any] | None,
    diag: dict[str, Any] | None,
    *phase_keys: str,
    digits: int = ROUND_TWO_DIGITS,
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
    return round(total, digits)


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
    """建構可擴充之六類核對指標註冊清單。"""
    groups: tuple[tuple[str, str], ...] = (
        ("conservation", "一、守恆與對帳零誤差硬紅線"),
        ("livelihood", "二、人口、工坊與民生穩糧供給（實盤模式）"),
        ("clustering", "三、扎堆、撞車與交易品質"),
        ("trader_health", "四、散商實盤健康與流派生態平衡"),
        ("performance", "五、效能與算力預算"),
        ("hull_repair", "六、船體損耗與船塢維修（L4B）"),
        ("lighterage", "七、吃水與淺港駁船轉運（L4B.2）"),
        ("shipbuilding", "八、動態造船與建材需求閉環（L4C）"),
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
        MetricSpec(
            "ship_repair_dockyard_wallet_diff_raw",
            "conservation",
            "修船支出 vs 獨立船塢錢包對帳誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "ship_repair_dockyard_wallet_diff_raw"),
                _hull_num(b, None, "ship_repair_dockyard_wallet_diff_raw"),
                _get_num(d, "ship_repair_dockyard_wallet_diff_raw"),
                _hull_num(None, d, "ship_repair_dockyard_wallet_diff_raw"),
            ),
        ),
        MetricSpec(
            "illegal_damaged_or_repairing_departure_count",
            "conservation",
            "紅線危船或未完修違規出航次數",
            "次",
            0,
            lambda b, d: _first_non_none(
                _get_num(
                    _funded_subrun(b),
                    "illegal_damaged_or_repairing_departure_count",
                ),
                _hull_num(b, None, "illegal_damaged_or_repairing_departure_count"),
                _get_num(d, "illegal_damaged_or_repairing_departure_count"),
                _hull_num(None, d, "illegal_damaged_or_repairing_departure_count"),
            ),
        ),
        MetricSpec(
            "accounting_cash_reconcile_max_diff_raw",
            "conservation",
            "會計總帳現金調節最大誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(
                    _funded_subrun(b), "accounting_cash_reconcile_max_diff_raw"
                ),
                _get_num(
                    _accounting_sum(b, None),
                    "accounting_cash_reconcile_max_diff_raw",
                ),
                _get_num(d, "accounting_cash_reconcile_max_diff_raw"),
                _get_num(
                    _accounting_sum(None, d),
                    "accounting_cash_reconcile_max_diff_raw",
                ),
            ),
        ),
        MetricSpec(
            "fleet_to_trader_pnl_max_diff_raw",
            "conservation",
            "船隊利潤中心對商會總帳誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "fleet_to_trader_pnl_max_diff_raw"),
                _get_num(
                    _accounting_sum(b, None), "fleet_to_trader_pnl_max_diff_raw"
                ),
                _get_num(d, "fleet_to_trader_pnl_max_diff_raw"),
                _get_num(
                    _accounting_sum(None, d), "fleet_to_trader_pnl_max_diff_raw"
                ),
            ),
        ),
        MetricSpec(
            "lighterage_fee_reconcile_diff_raw",
            "conservation",
            "駁船費 vs 獨立駁船專戶對帳誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "lighterage_fee_reconcile_diff_raw"),
                _lighterage_num(b, None, "lighterage_fee_reconcile_diff_raw"),
                _get_num(d, "lighterage_fee_reconcile_diff_raw"),
                _lighterage_num(None, d, "lighterage_fee_reconcile_diff_raw"),
            ),
        ),
        MetricSpec(
            "non_trade_ship_ai_purchase_count",
            "conservation",
            "AI 誤購非商船／戰船次數",
            "次",
            0,
            lambda b, d: _first_non_none(
                _get_num(_funded_subrun(b), "non_trade_ship_ai_purchase_count"),
                _get_num(d, "non_trade_ship_ai_purchase_count"),
            ),
        ),
        MetricSpec(
            "shipbuilding_goods_conservation_max_diff_raw",
            "conservation",
            "造船消耗全球貨物守恆誤差",
            "raw",
            0,
            lambda b, d: _shipbuilding_top_num(
                b, d, "shipbuilding_goods_conservation_max_diff_raw"
            ),
        ),
        MetricSpec(
            "shipbuilding_cash_reconcile_diff_raw",
            "conservation",
            "造船雙向船塢與退單現金對帳誤差",
            "raw",
            0,
            lambda b, d: _shipbuilding_top_num(
                b, d, "shipbuilding_cash_reconcile_diff_raw"
            ),
        ),
        MetricSpec(
            "illegal_shipbuilding_violation_count",
            "conservation",
            "違規跨港交船或淺港造深船次數",
            "次",
            0,
            lambda b, d: _shipbuilding_top_num(
                b, d, "illegal_shipbuilding_violation_count"
            ),
        ),
        MetricSpec(
            "city_lord_division_reconcile_max_diff_raw",
            "conservation",
            "城主雙分部對總帳誤差",
            "raw",
            0,
            lambda b, d: _first_non_none(
                _get_num(
                    _funded_subrun(b), "city_lord_division_reconcile_max_diff_raw"
                ),
                _get_num(
                    _accounting_sum(b, None),
                    "city_lord_division_reconcile_max_diff_raw",
                ),
                _get_num(d, "city_lord_division_reconcile_max_diff_raw"),
                _get_num(
                    _accounting_sum(None, d),
                    "city_lord_division_reconcile_max_diff_raw",
                ),
            ),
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
            "全港缺米合計城日",
            "城日",
            0,
            lambda b, d: _sum_city_field(b, d, "rice_shortage_days"),
        ),
        MetricSpec(
            "salt_shortage_city_days",
            "livelihood",
            "全港缺鹽合計城日",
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
        MetricSpec(
            "stop_loss_local_liner_count",
            "clustering",
            "7A 班輪就地斬倉筆數",
            "次",
            0,
            lambda b, d: _first_non_none(
                _get_num(
                    _as_dict((_funded_subrun(b) or {}).get("telemetry")),
                    "liner_stop_loss_local_liquidations",
                ),
                _get_num(d, "liner_stop_loss_local_liquidations"),
            ),
        ),
        MetricSpec(
            "stop_loss_local_roamer_count",
            "clustering",
            "7A 機動就地斬倉筆數",
            "次",
            0,
            lambda b, d: _first_non_none(
                _get_num(
                    _as_dict((_funded_subrun(b) or {}).get("telemetry")),
                    "roamer_stop_loss_local_liquidations",
                ),
                _get_num(d, "roamer_stop_loss_local_liquidations"),
            ),
        ),
        # 4. 商人健康與流派生態
        MetricSpec(
            "ships_added_total",
            "trader_health",
            "動態擴編新增船隻總數",
            "艘",
            0,
            lambda b, d: _first_non_none(
                _get_num(
                    _as_dict((_funded_subrun(b) or {}).get("telemetry")),
                    "ships_added",
                ),
                _get_num(d, "ships_added"),
            ),
        ),
        MetricSpec(
            "traders_total_net_profit_whole",
            "trader_health",
            "散商實盤總淨利",
            "元",
            1,
            _trader_net_profit_total,
        ),
        MetricSpec(
            "weakest_trader_final_cash_whole",
            "trader_health",
            "散商最弱期末現金",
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
        MetricSpec(
            "tick_hull_wear_and_repair_ms_per_day",
            "performance",
            "L4B 船體損耗與維修日均耗時 (tick_hull_wear_and_repair)",
            "ms/天",
            3,
            lambda b, d: _phase_ms_per_day(b, d, "tick_hull_wear_and_repair"),
        ),
        MetricSpec(
            "tick_hull_wear_and_repair_pct",
            "performance",
            "L4B 船體損耗與維修佔總耗時比例",
            "%",
            2,
            lambda b, d: _phase_share_pct(b, d, "tick_hull_wear_and_repair"),
        ),
        MetricSpec(
            "tick_harbor_lighterage_ms_per_day",
            "performance",
            "L4B.2 淺港駁船轉運日均耗時 (tick_harbor_lighterage)",
            "ms/天",
            3,
            lambda b, d: _phase_ms_per_day(
                b, d, "tick_harbor_lighterage", digits=ROUND_THREE_DIGITS
            ),
        ),
        MetricSpec(
            "tick_harbor_lighterage_pct",
            "performance",
            "L4B.2 淺港駁船轉運佔總耗時比例",
            "%",
            2,
            lambda b, d: _phase_share_pct(b, d, "tick_harbor_lighterage"),
        ),
        MetricSpec(
            "accounting_pnl_aggregation_ms_per_day",
            "performance",
            "L4B.2 獨立會計損益歸集日均耗時 (accounting_pnl_aggregation)",
            "ms/天",
            3,
            lambda b, d: _phase_ms_per_day(
                b, d, "accounting_pnl_aggregation", digits=ROUND_THREE_DIGITS
            ),
        ),
        MetricSpec(
            "accounting_pnl_aggregation_pct",
            "performance",
            "L4B.2 獨立會計損益歸集佔總耗時比例",
            "%",
            2,
            lambda b, d: _phase_share_pct(b, d, "accounting_pnl_aggregation"),
        ),
        MetricSpec(
            "day_shipbuilding_progression_ms_per_day",
            "performance",
            "L4C 動態造船推進日均耗時 (day_shipbuilding_progression)",
            "ms/天",
            3,
            lambda b, d: _phase_ms_per_day(
                b, d, "day_shipbuilding_progression", digits=ROUND_THREE_DIGITS
            ),
        ),
        MetricSpec(
            "day_shipbuilding_progression_pct",
            "performance",
            "L4C 動態造船推進佔總耗時比例",
            "%",
            2,
            lambda b, d: _phase_share_pct(b, d, "day_shipbuilding_progression"),
        ),
        # 6. 船體損耗與船塢維修（L4B）
        MetricSpec(
            "dockyard_wallet_balance_whole",
            "hull_repair",
            "獨立船塢錢包期末累計吸金總額",
            "元",
            1,
            lambda b, d: _hull_num(b, d, "dockyard_wallet_balance_whole"),
        ),
        MetricSpec(
            "repair_cost_vs_crew_wage_pct",
            "hull_repair",
            "散商修船總支出佔水手總薪資比例",
            "%",
            1,
            lambda b, d: _hull_num(b, d, "repair_cost_vs_crew_wage_pct"),
        ),
        MetricSpec(
            "repair_fleet_events",
            "hull_repair",
            "累計進塢維修船隊次數",
            "次",
            0,
            lambda b, d: _hull_num(b, d, "repair_fleet_events"),
        ),
        MetricSpec(
            "repair_ship_events",
            "hull_repair",
            "累計維修船隻艘次",
            "艘次",
            0,
            lambda b, d: _hull_num(b, d, "repair_ship_events"),
        ),
        MetricSpec(
            "routine_repair_events",
            "hull_repair",
            "常規保養進塢次數",
            "次",
            0,
            lambda b, d: _hull_num(b, d, "routine_repair_events"),
        ),
        MetricSpec(
            "mandatory_repair_events",
            "hull_repair",
            "紅線 (<= 20%) 強制進塢次數",
            "次",
            0,
            lambda b, d: _hull_num(b, d, "mandatory_repair_events"),
        ),
        MetricSpec(
            "routine_repair_deferred_low_cash",
            "hull_repair",
            "因留存買貨周轉金不足暫緩常規保養次數",
            "次",
            0,
            lambda b, d: _hull_num(b, d, "routine_repair_deferred_low_cash"),
        ),
        MetricSpec(
            "emergency_credit_repair_events",
            "hull_repair",
            "紅線現金見底被動掛帳修至 40% 次數",
            "次",
            0,
            lambda b, d: _hull_num(b, d, "emergency_credit_repair_events"),
        ),
        MetricSpec(
            "emergency_credit_total_whole",
            "hull_repair",
            "紅線被動掛帳修船總額",
            "元",
            1,
            lambda b, d: _hull_num(b, d, "emergency_credit_total_whole"),
        ),
        MetricSpec(
            "min_observed_hull_pct",
            "hull_repair",
            "全期觀測最低單船耐久",
            "%",
            2,
            lambda b, d: _hull_num(b, d, "min_observed_hull_pct"),
        ),
        MetricSpec(
            "final_avg_hull_pct",
            "hull_repair",
            "期末全圖平均船體耐久",
            "%",
            2,
            lambda b, d: _hull_num(b, d, "final_avg_hull_pct"),
        ),
        MetricSpec(
            "yellow_slowed_departures",
            "hull_repair",
            "黃燈降速出航趟數",
            "趟",
            0,
            lambda b, d: _hull_num(b, d, "yellow_slowed_departures"),
        ),
        MetricSpec(
            "extra_repair_ship_days",
            "hull_repair",
            "額外停塢維修損失總船日",
            "船日",
            1,
            lambda b, d: _hull_num(b, d, "extra_repair_ship_days"),
        ),
        MetricSpec(
            "extra_repair_ship_days_pct",
            "hull_repair",
            "額外停塢佔全圖總可用船日比例",
            "%",
            2,
            lambda b, d: _hull_num(b, d, "extra_repair_ship_days_pct"),
        ),
        # 7. 吃水與淺港駁船轉運（L4B.2）
        MetricSpec(
            "lighterage_wallet_balance_whole",
            "lighterage",
            "獨立駁船專戶期末累計吸金總額",
            "元",
            1,
            lambda b, d: _lighterage_num(b, d, "lighterage_wallet_balance_whole"),
        ),
        MetricSpec(
            "lighterage_events",
            "lighterage",
            "深吃水船靠泊淺水港觸發駁船次數",
            "次",
            0,
            lambda b, d: _lighterage_num(b, d, "lighterage_events"),
        ),
        MetricSpec(
            "extra_lighterage_ship_days",
            "lighterage",
            "駁船額外停泊損失總船日",
            "船日",
            1,
            lambda b, d: _lighterage_num(b, d, "extra_lighterage_ship_days"),
        ),
        MetricSpec(
            "extra_lighterage_ship_days_pct",
            "lighterage",
            "駁船額外停泊佔總可用船日比例",
            "%",
            2,
            lambda b, d: _lighterage_num(b, d, "extra_lighterage_ship_days_pct"),
        ),
        # 8. 動態造船與建材需求閉環（L4C）
        MetricSpec(
            "sb_orders_placed_total",
            "shipbuilding",
            "累計造船下單數",
            "單",
            0,
            lambda b, d: _shipbuilding_sum_num(b, d, "orders_placed_total"),
        ),
        MetricSpec(
            "sb_orders_completed_total",
            "shipbuilding",
            "累計造船完工下水數",
            "單",
            0,
            lambda b, d: _shipbuilding_sum_num(b, d, "orders_completed_total"),
        ),
        MetricSpec(
            "sb_orders_claimed_total",
            "shipbuilding",
            "累計領取入隊交船數",
            "單",
            0,
            lambda b, d: _shipbuilding_sum_num(b, d, "orders_claimed_total"),
        ),
        MetricSpec(
            "sb_orders_cancelled_total",
            "shipbuilding",
            "累計開工前退單數",
            "單",
            0,
            lambda b, d: _shipbuilding_sum_num(b, d, "orders_cancelled_total"),
        ),
        MetricSpec(
            "sb_slipway_utilization_pct",
            "shipbuilding",
            "全海圖船台稼動率",
            "%",
            1,
            lambda b, d: _shipbuilding_sum_num(b, d, "slipway_utilization_pct"),
        ),
        MetricSpec(
            "sb_local_self_sufficiency_pct",
            "shipbuilding",
            "本港倉庫建材自給率",
            "%",
            1,
            lambda b, d: _shipbuilding_sum_num(b, d, "local_self_sufficiency_pct"),
        ),
        MetricSpec(
            "sb_gross_margin_pct",
            "shipbuilding",
            "船塢造船毛利率",
            "%",
            1,
            lambda b, d: _shipbuilding_sum_num(b, d, "gross_margin_pct"),
        ),
        MetricSpec(
            "sb_total_ordnance_cost_whole",
            "shipbuilding",
            "未啟用軍械外包費總額",
            "元",
            1,
            lambda b, d: _shipbuilding_sum_num(b, d, "total_ordnance_cost_whole"),
        ),
        MetricSpec(
            "sb_stage0_seek_avg",
            "shipbuilding",
            "Stage 0 尋港下單平均等待",
            "天",
            1,
            lambda b, d: _shipbuilding_wait_avg(b, d, "stage0_seek"),
        ),
        MetricSpec(
            "sb_stage1_gather_avg",
            "shipbuilding",
            "Stage 1 等料平均天數",
            "天",
            1,
            lambda b, d: _shipbuilding_wait_avg(b, d, "stage1_gather"),
        ),
        MetricSpec(
            "sb_stage2_slipway_wait_avg",
            "shipbuilding",
            "Stage 2 等船台平均天數",
            "天",
            1,
            lambda b, d: _shipbuilding_wait_avg(b, d, "stage2_slipway_wait"),
        ),
        MetricSpec(
            "sb_stage3_build_avg",
            "shipbuilding",
            "Stage 3 船台施工平均天數",
            "天",
            1,
            lambda b, d: _shipbuilding_wait_avg(b, d, "stage3_build"),
        ),
        MetricSpec(
            "sb_stage4_pickup_avg",
            "shipbuilding",
            "Stage 4 完工待領平均天數",
            "天",
            1,
            lambda b, d: _shipbuilding_wait_avg(b, d, "stage4_pickup"),
        ),
        MetricSpec(
            "sb_overdue_pickup_redirects",
            "shipbuilding",
            ">14 天逾期導航領船次數",
            "次",
            0,
            lambda b, d: _shipbuilding_sum_num(b, d, "overdue_pickup_redirects"),
        ),
        MetricSpec(
            "sb_stalled_over_90d_count",
            "shipbuilding",
            "逾 90 天未齊料卡單數",
            "單",
            0,
            lambda b, d: _shipbuilding_sum_num(b, d, "stalled_over_90d_count"),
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
    if not cur_map and not cmp_map:
        return ()
    rows: list[dict[str, Any]] = []
    for arch_key, arch_label in ARCHETYPE_LABELS:
        c_info = _as_dict(cur_map.get(arch_key))
        p_info = _as_dict(cmp_map.get(arch_key))
        rows.append(
            {
                "archetype": arch_key,
                "label_zh": arch_label,
                "count": c_info.get("count") if c_info is not None else None,
                "ships_added": c_info.get("ships_added") if c_info is not None else None,
                "ship_repair_spend_whole": (
                    c_info.get("ship_repair_spend_whole")
                    if c_info is not None
                    else None
                ),
                "harbor_lighterage_spend_whole": (
                    c_info.get("harbor_lighterage_spend_whole")
                    if c_info is not None
                    else None
                ),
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
                "compare_ships_added": (
                    p_info.get("ships_added") if p_info is not None else None
                ),
                "compare_ship_repair_spend_whole": (
                    p_info.get("ship_repair_spend_whole")
                    if p_info is not None
                    else None
                ),
                "compare_harbor_lighterage_spend_whole": (
                    p_info.get("harbor_lighterage_spend_whole")
                    if p_info is not None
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
    if cur_diag is None and cmp_diag is None:
        return ()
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


def _synthesize_baseline_from_lh(
    lh: dict[str, Any] | None,
) -> dict[str, Any] | None:
    """將 run_l3b_long_horizon.py 頂層＋最終里程碑轉為相容 funded_subrun 視圖。"""
    if lh is None:
        return None
    milestones = _as_list(lh.get("milestones"))
    if not milestones:
        return None
    m = milestones[-1]
    rl = _as_dict(m.get("red_lines")) or {}
    cities_raw = _as_list(m.get("cities"))
    city_reports: list[dict[str, Any]] = []
    for c in cities_raw:
        city_reports.append(
            {
                "city_id": c.get("city_id"),
                "name_zh_tw": c.get("name_zh_tw"),
                "pop_start": c.get("pop_start"),
                "pop_end": c.get("pop_now"),
                "pops_end_by_class": c.get("pops_by_class"),
                "rice_shortage_days": c.get("rice_shortage_days"),
                "salt_shortage_days": c.get("salt_shortage_days"),
                "active_workshops": c.get("active_workshops_count"),
                "mothballed_workshops": c.get("mothballed_workshops_count"),
                "built_housing_count": c.get("housing_completed"),
                "built_workshop_count": c.get("workshops_completed"),
            }
        )

    tr_block = _as_dict(m.get("traders")) or {}
    tr_sum = _as_dict(tr_block.get("summary")) or {}
    tr_recs = _as_list(tr_block.get("records"))
    l4a = _as_dict(m.get("l4a_telemetry")) or {}
    herding = _as_dict(l4a.get("herding_and_tools")) or {}
    sl = _as_dict(l4a.get("stop_loss_breakdown")) or {}

    weakest_cash: float | None = None
    bal_vals = [
        float(r["final_balance_whole"])
        for r in tr_recs
        if isinstance(r.get("final_balance_whole"), (int, float))
    ]
    if bal_vals:
        weakest_cash = round(min(bal_vals), ROUND_ONE_DIGIT)

    days_raw = _first_non_none(_get_num(lh, "days"), _get_num(m, "day"))
    days_val = int(days_raw) if days_raw is not None else 0
    phases_sec = (
        _as_dict(lh.get("phase_timings_seconds"))
        or _as_dict(m.get("phase_timings_cumulative_seconds"))
        or {}
    )
    phases_ms_day: dict[str, float] = {}
    if days_val > 0:
        for pk, sec in phases_sec.items():
            if isinstance(sec, (int, float)) and not isinstance(sec, bool):
                phases_ms_day[pk] = round(
                    (float(sec) * MS_PER_SECOND) / float(days_val),
                    ROUND_THREE_DIGITS,
                )

    funded: dict[str, Any] = {
        "days": days_val,
        "max_money_imbalance_raw": rl.get("max_daily_money_imbalance_raw"),
        "full_replay_money_imbalance_raw": rl.get("full_replay_money_imbalance_raw"),
        "max_goods_imbalance_raw": rl.get("max_daily_goods_imbalance_raw"),
        "crew_mismatch_count": rl.get("crew_mismatch_count"),
        "zombie_fleet_count": rl.get("zombie_fleets_count"),
        "max_trader_pnl_diff_raw": rl.get("max_trader_pnl_diff_raw"),
        "fleet_time_mismatch_count": rl.get("fleet_time_mismatch_count"),
        "ship_repair_dockyard_wallet_diff_raw": rl.get(
            "ship_repair_dockyard_wallet_diff_raw"
        ),
        "illegal_damaged_or_repairing_departure_count": rl.get(
            "illegal_damaged_or_repairing_departure_count"
        ),
        "accounting_cash_reconcile_max_diff_raw": rl.get(
            "accounting_cash_reconcile_max_diff_raw"
        ),
        "city_lord_division_reconcile_max_diff_raw": rl.get(
            "city_lord_division_reconcile_max_diff_raw"
        ),
        "fleet_to_trader_pnl_max_diff_raw": rl.get(
            "fleet_to_trader_pnl_max_diff_raw"
        ),
        "lighterage_fee_reconcile_diff_raw": rl.get(
            "lighterage_fee_reconcile_diff_raw"
        ),
        "non_trade_ship_ai_purchase_count": rl.get(
            "non_trade_ship_ai_purchase_count"
        ),
        "shipbuilding_goods_conservation_max_diff_raw": rl.get(
            "shipbuilding_goods_conservation_max_diff_raw"
        ),
        "shipbuilding_cash_reconcile_diff_raw": rl.get(
            "shipbuilding_cash_reconcile_diff_raw"
        ),
        "illegal_shipbuilding_violation_count": rl.get(
            "illegal_shipbuilding_violation_count"
        ),
        "hull_repair_telemetry": _as_dict(m.get("hull_repair_telemetry")) or {},
        "harbor_lighterage_telemetry": (
            _as_dict(m.get("harbor_lighterage_telemetry")) or {}
        ),
        "ship_type_ecology": _as_list(m.get("ship_type_ecology")),
        "accounting_summary": _as_dict(m.get("accounting_summary")) or {},
        "shipbuilding_telemetry": _as_dict(m.get("shipbuilding_telemetry")) or {},
        "city_reports": city_reports,
        "same_good_clustering_3plus_pct": _first_non_none(
            _get_num(herding, "same_good_clustering_3plus_pct"),
            _get_num(tr_sum, "same_good_clustering_3plus_pct"),
        ),
        "telemetry": {
            "ships_added": _first_non_none(
                _get_num(_as_dict(m.get("shipping_capacity")), "ships_added_total"),
                _get_num(tr_sum, "ships_added_total"),
            ),
            "stop_loss_local_liquidations": _first_non_none(
                _get_num(sl, "stop_loss_local_liquidations"),
                _get_num(tr_sum, "stop_loss_local_liquidations"),
            ),
            "liner_stop_loss_local_liquidations": _first_non_none(
                _get_num(sl, "liner_stop_loss_local_liquidations"),
                _get_num(tr_sum, "liner_stop_loss_local_liquidations"),
            ),
            "roamer_stop_loss_local_liquidations": _first_non_none(
                _get_num(sl, "roamer_stop_loss_local_liquidations"),
                _get_num(tr_sum, "roamer_stop_loss_local_liquidations"),
            ),
        },
        "stop_loss_local_sold_qty": _first_non_none(
            _get_num(sl, "stop_loss_local_sold_qty"),
            _get_num(tr_sum, "stop_loss_local_sold_qty"),
        ),
        "liner_stop_loss_local_sold_qty": _first_non_none(
            _get_num(sl, "liner_stop_loss_local_sold_qty"),
            _get_num(tr_sum, "liner_stop_loss_local_sold_qty"),
        ),
        "roamer_stop_loss_local_sold_qty": _first_non_none(
            _get_num(sl, "roamer_stop_loss_local_sold_qty"),
            _get_num(tr_sum, "roamer_stop_loss_local_sold_qty"),
        ),
        "trader_records": tr_recs,
        "min_trader_final_whole": weakest_cash,
        "archetype_summaries": _as_dict(tr_block.get("archetype_summaries")),
        "phase_timings_seconds": phases_sec,
        "phase_timings_ms_per_day": phases_ms_day,
        "elapsed_seconds": _first_non_none(
            _get_num(lh, "elapsed_seconds"), _get_num(m, "elapsed_seconds")
        ),
        "ms_per_tick": _first_non_none(
            _get_num(lh, "ms_per_tick"), _get_num(m, "ms_per_tick")
        ),
        "peak_memory_mb": _first_non_none(
            _get_num(lh, "peak_memory_mb"), _get_num(m, "peak_memory_mb")
        ),
    }
    return {"funded_subrun": funded}


def _format_day_column_label(day_val: int) -> str:
    if day_val <= 0:
        return "開局 (第 0 天)"
    if day_val % DAYS_PER_YEAR == 0:
        return f"第 {day_val // DAYS_PER_YEAR} 年 ({day_val}天)"
    return f"第 {day_val} 天"


def _sum_nested_class(
    city_items: list[dict[str, Any]], field_name: str, class_key: str
) -> int | None:
    if not city_items:
        return None
    total = 0
    for c in city_items:
        cmap = _as_dict(c.get(field_name))
        if cmap is None or class_key not in cmap:
            return None
        val = cmap[class_key]
        if isinstance(val, bool) or not isinstance(val, (int, float)):
            return None
        total += int(val)
    return total


def _extract_timeline(
    *,
    baseline_json: dict[str, Any] | None,
    long_horizon_json: dict[str, Any] | None,
) -> tuple[tuple[str, ...], tuple[dict[str, Any], ...], tuple[dict[str, Any], ...]]:
    """萃取開局（第 0 天）vs 各年期／期末的縱向演變表與重點港口演變表。"""
    timeline_defs: tuple[tuple[str, str, str, int], ...] = (
        ("total_pop", "全海圖總人口", "人", 0),
        ("pop_poor", "├─ 貧民", "人", 0),
        ("pop_middle", "├─ 中產", "人", 0),
        ("pop_elite", "├─ 精英", "人", 0),
        ("pop_rich", "└─ 富戶", "人", 0),
        ("total_beds", "全圖住宅總床位", "床", 0),
        ("active_workshops", "在營工坊數", "座", 0),
        ("mothballed_workshops", "停產封存工坊數", "座", 0),
        ("built_housing", "累計 D1 完工住宅", "棟", 0),
        ("built_workshops", "累計 D1 完工工坊", "座", 0),
        ("rice_shortage_days", "全港累計缺米", "城日", 0),
        ("salt_shortage_days", "全港累計缺鹽", "城日", 0),
        ("total_ships", "散商總船數", "艘", 0),
        ("ships_added_total", "累計動態新增船數", "艘", 0),
        ("total_cargo_capacity_space", "總載貨倉容", "格", 0),
        ("total_standard_crew", "總水手人數", "人", 0),
        ("total_trader_cash_whole", "全部散商合計現金", "元", 1),
        ("total_net_profit_whole", "全部散商累計實盤淨利", "元", 1),
        ("weakest_trader_cash_whole", "全部散商最弱現金", "元", 1),
        ("profitable_count", "正盈餘商人數", "人", 0),
        ("same_good_clustering_3plus_pct", "出發同貨 3+ 扎堆率", "%", 1),
        ("stop_loss_local_liquidations", "7A 就地斬倉次數", "次", 0),
        ("stop_loss_local_qty", "7A 斬倉貨物總量", "單位", 1),
        ("ms_per_tick", "累計模擬均速", "ms/tick", 3),
        ("interval_ms_per_day", "當期區間日均耗時", "ms/天", 2),
        ("peak_memory_mb", "模擬峰值記憶體", "MB", 2),
        ("dockyard_wallet_balance_whole", "獨立船塢錢包累計吸金", "元", 1),
        ("extra_repair_ship_days_pct", "額外停塢佔總船日", "%", 2),
        ("emergency_credit_repair_events", "紅線掛帳急救次數", "次", 0),
        ("traders_gross_margin_pct", "散商整體毛利率", "%", 1),
        ("traders_operating_net_margin_pct", "散商整體營業純利率", "%", 1),
        ("lighterage_wallet_balance_whole", "獨立駁船錢包累計吸金", "元", 1),
    )

    col_maps: list[dict[str, float | int | None]] = []
    columns: list[str] = []
    city_pop_series_by_id: dict[str, list[str]] = {
        pid: [] for pid, _ in TIMELINE_FOCUS_PORTS
    }

    milestones = (
        _as_list(long_horizon_json.get("milestones"))
        if long_horizon_json is not None
        else []
    )
    if long_horizon_json is not None and milestones:
        init_snap = _as_dict(long_horizon_json.get("initial_snapshot"))
        has_l4b_lh = any(
            bool(_as_dict(ms.get("hull_repair_telemetry"))) for ms in milestones
        )
        has_l4b2_hl_lh = any(
            bool(_as_dict(ms.get("harbor_lighterage_telemetry"))) for ms in milestones
        )
        m0 = milestones[0]
        m0_cities = _as_list(m0.get("cities"))
        m0_tr_recs = _as_list((_as_dict(m0.get("traders")) or {}).get("records"))
        m0_sc = _as_dict(m0.get("shipping_capacity")) or {}

        columns.append("開局 (第 0 天)")
        if init_snap is not None:
            init_cls = _as_dict(init_snap.get("pops_by_class")) or {}
            day0_map: dict[str, float | int | None] = {
                "total_pop": _get_num(init_snap, "total_pop"),
                "pop_poor": _get_num(init_cls, "poor"),
                "pop_middle": _get_num(init_cls, "middle"),
                "pop_elite": _get_num(init_cls, "elite"),
                "pop_rich": _get_num(init_cls, "rich"),
                "total_beds": _get_num(init_snap, "total_beds"),
                "active_workshops": _get_num(init_snap, "active_workshops_count"),
                "mothballed_workshops": _get_num(init_snap, "mothballed_workshops_count"),
                "built_housing": 0,
                "built_workshops": 0,
                "rice_shortage_days": 0,
                "salt_shortage_days": 0,
                "total_ships": _get_num(init_snap, "total_ships"),
                "ships_added_total": 0,
                "total_cargo_capacity_space": _get_num(
                    init_snap, "total_cargo_capacity_space"
                ),
                "total_standard_crew": _get_num(init_snap, "total_standard_crew"),
                "total_trader_cash_whole": _get_num(init_snap, "total_trader_cash_whole"),
                "total_net_profit_whole": 0.0,
                "weakest_trader_cash_whole": _get_num(
                    init_snap, "weakest_trader_cash_whole"
                ),
                "profitable_count": 0,
                "same_good_clustering_3plus_pct": None,
                "stop_loss_local_liquidations": None,
                "stop_loss_local_qty": None,
                "ms_per_tick": None,
                "interval_ms_per_day": None,
                "peak_memory_mb": None,
                "dockyard_wallet_balance_whole": (
                    _first_non_none(
                        _get_num(init_snap, "dockyard_wallet_balance_whole"), 0.0
                    )
                    if has_l4b_lh
                    else None
                ),
                "extra_repair_ship_days_pct": None,
                "emergency_credit_repair_events": (
                    _first_non_none(
                        _get_num(init_snap, "emergency_credit_repair_events"), 0
                    )
                    if has_l4b_lh
                    else None
                ),
                "traders_gross_margin_pct": None,
                "traders_operating_net_margin_pct": None,
                "lighterage_wallet_balance_whole": (
                    _first_non_none(
                        _get_num(init_snap, "lighterage_wallet_balance_whole"), 0.0
                    )
                    if has_l4b2_hl_lh
                    else None
                ),
            }
            init_city_by_id = {
                str(c.get("city_id", "")): c
                for c in _as_list(init_snap.get("cities"))
            }
            for pid, _ in TIMELINE_FOCUS_PORTS:
                c0 = init_city_by_id.get(pid)
                p0 = _get_num(c0, "pop")
                city_pop_series_by_id[pid].append(
                    _fmt_num(p0, 0) if p0 is not None else "N/A"
                )
        else:
            pop0 = (
                sum(int(c["pop_start"]) for c in m0_cities)
                if m0_cities and all("pop_start" in c for c in m0_cities)
                else None
            )
            beds0 = (
                sum(int(c["total_beds_start"]) for c in m0_cities)
                if m0_cities and all("total_beds_start" in c for c in m0_cities)
                else None
            )
            cur_s0 = _get_num(m0_sc, "current_total_ships")
            add_s0 = _get_num(m0_sc, "ships_added_total")
            ships0: int | float | None = (
                int(cur_s0) - int(add_s0)
                if cur_s0 is not None and add_s0 is not None
                else _get_num(long_horizon_json, "total_fleets")
            )
            m0_recs_valid = [
                r
                for r in m0_tr_recs
                if isinstance(r.get("initial_cash_whole"), (int, float))
            ]
            cash0 = (
                round(
                    sum(float(r["initial_cash_whole"]) for r in m0_recs_valid),
                    ROUND_ONE_DIGIT,
                )
                if m0_recs_valid and len(m0_recs_valid) == len(m0_tr_recs)
                else None
            )
            weak0 = (
                round(
                    min(float(r["initial_cash_whole"]) for r in m0_recs_valid),
                    ROUND_ONE_DIGIT,
                )
                if m0_recs_valid and len(m0_recs_valid) == len(m0_tr_recs)
                else None
            )
            day0_map = {
                "total_pop": pop0,
                "pop_poor": None,
                "pop_middle": None,
                "pop_elite": None,
                "pop_rich": None,
                "total_beds": beds0,
                "active_workshops": None,
                "mothballed_workshops": None,
                "built_housing": 0,
                "built_workshops": 0,
                "rice_shortage_days": 0,
                "salt_shortage_days": 0,
                "total_ships": ships0,
                "ships_added_total": 0,
                "total_cargo_capacity_space": _get_num(
                    long_horizon_json, "total_cargo_capacity_space"
                ),
                "total_standard_crew": _get_num(
                    long_horizon_json, "total_standard_crew"
                ),
                "total_trader_cash_whole": cash0,
                "total_net_profit_whole": 0.0,
                "weakest_trader_cash_whole": weak0,
                "profitable_count": 0,
                "same_good_clustering_3plus_pct": None,
                "stop_loss_local_liquidations": None,
                "stop_loss_local_qty": None,
                "ms_per_tick": None,
                "interval_ms_per_day": None,
                "peak_memory_mb": None,
                "dockyard_wallet_balance_whole": 0.0 if has_l4b_lh else None,
                "extra_repair_ship_days_pct": None,
                "emergency_credit_repair_events": 0 if has_l4b_lh else None,
                "traders_gross_margin_pct": None,
                "traders_operating_net_margin_pct": None,
                "lighterage_wallet_balance_whole": 0.0 if has_l4b2_hl_lh else None,
            }
            m0_city_by_id = {str(c.get("city_id", "")): c for c in m0_cities}
            for pid, _ in TIMELINE_FOCUS_PORTS:
                c0 = m0_city_by_id.get(pid)
                p0 = _get_num(c0, "pop_start")
                city_pop_series_by_id[pid].append(
                    _fmt_num(p0, 0) if p0 is not None else "N/A"
                )
        col_maps.append(day0_map)

        for m in milestones:
            day_v = int(m.get("day", 0))
            columns.append(_format_day_column_label(day_v))
            mcities = _as_list(m.get("cities"))
            d1 = _as_dict(m.get("d1_telemetry")) or {}
            sc = _as_dict(m.get("shipping_capacity")) or {}
            rl = _as_dict(m.get("red_lines")) or {}
            tr_block = _as_dict(m.get("traders")) or {}
            tr_sum = _as_dict(tr_block.get("summary")) or {}
            tr_recs = _as_list(tr_block.get("records"))
            l4a = _as_dict(m.get("l4a_telemetry")) or {}
            herding = _as_dict(l4a.get("herding_and_tools")) or {}
            sl = _as_dict(l4a.get("stop_loss_breakdown")) or {}
            m_ht = _as_dict(m.get("hull_repair_telemetry"))
            m_hl = _as_dict(m.get("harbor_lighterage_telemetry"))
            m_acc = _as_dict(m.get("accounting_summary"))
            m_acc_tr = _as_dict((m_acc or {}).get("traders_total"))

            m_bals = [
                float(r["final_balance_whole"])
                for r in tr_recs
                if isinstance(r.get("final_balance_whole"), (int, float))
            ]
            m_cash_tot = (
                round(sum(m_bals), ROUND_ONE_DIGIT) if m_bals else None
            )
            m_weakest = (
                round(min(m_bals), ROUND_ONE_DIGIT) if m_bals else None
            )
            col_maps.append(
                {
                    "total_pop": (
                        sum(int(c["pop_now"]) for c in mcities)
                        if mcities and all("pop_now" in c for c in mcities)
                        else None
                    ),
                    "pop_poor": _sum_nested_class(mcities, "pops_by_class", "poor"),
                    "pop_middle": _sum_nested_class(mcities, "pops_by_class", "middle"),
                    "pop_elite": _sum_nested_class(mcities, "pops_by_class", "elite"),
                    "pop_rich": _sum_nested_class(mcities, "pops_by_class", "rich"),
                    "total_beds": (
                        sum(int(c["total_beds"]) for c in mcities)
                        if mcities and all("total_beds" in c for c in mcities)
                        else None
                    ),
                    "active_workshops": (
                        sum(int(c["active_workshops_count"]) for c in mcities)
                        if mcities
                        and all("active_workshops_count" in c for c in mcities)
                        else None
                    ),
                    "mothballed_workshops": (
                        sum(int(c["mothballed_workshops_count"]) for c in mcities)
                        if mcities
                        and all("mothballed_workshops_count" in c for c in mcities)
                        else None
                    ),
                    "built_housing": _get_num(d1, "housing_completed_total"),
                    "built_workshops": _get_num(d1, "workshop_completed_total"),
                    "rice_shortage_days": (
                        sum(int(c["rice_shortage_days"]) for c in mcities)
                        if mcities and all("rice_shortage_days" in c for c in mcities)
                        else None
                    ),
                    "salt_shortage_days": (
                        sum(int(c["salt_shortage_days"]) for c in mcities)
                        if mcities and all("salt_shortage_days" in c for c in mcities)
                        else None
                    ),
                    "total_ships": _first_non_none(
                        _get_num(sc, "current_total_ships"),
                        _get_num(tr_sum, "current_total_ships"),
                    ),
                    "ships_added_total": _first_non_none(
                        _get_num(sc, "ships_added_total"),
                        _get_num(tr_sum, "ships_added_total"),
                    ),
                    "total_cargo_capacity_space": _first_non_none(
                        _get_num(sc, "total_cargo_capacity_space"),
                        _get_num(tr_sum, "total_cargo_capacity_space"),
                    ),
                    "total_standard_crew": _get_num(rl, "current_total_crew"),
                    "total_trader_cash_whole": m_cash_tot,
                    "total_net_profit_whole": _get_num(
                        tr_sum, "total_net_profit_whole"
                    ),
                    "weakest_trader_cash_whole": m_weakest,
                    "profitable_count": _get_num(tr_sum, "profitable_count"),
                    "same_good_clustering_3plus_pct": _first_non_none(
                        _get_num(herding, "same_good_clustering_3plus_pct"),
                        _get_num(tr_sum, "same_good_clustering_3plus_pct"),
                    ),
                    "stop_loss_local_liquidations": _first_non_none(
                        _get_num(sl, "stop_loss_local_liquidations"),
                        _get_num(tr_sum, "stop_loss_local_liquidations"),
                    ),
                    "stop_loss_local_qty": _first_non_none(
                        _get_num(sl, "stop_loss_local_sold_qty"),
                        _get_num(tr_sum, "stop_loss_local_sold_qty"),
                    ),
                    "ms_per_tick": _get_num(m, "ms_per_tick"),
                    "interval_ms_per_day": _first_non_none(
                        _get_num(m, "interval_ms_per_day"), _get_num(m, "ms_per_day")
                    ),
                    "peak_memory_mb": _get_num(m, "peak_memory_mb"),
                    "dockyard_wallet_balance_whole": _get_num(
                        m_ht, "dockyard_wallet_balance_whole"
                    ),
                    "extra_repair_ship_days_pct": _get_num(
                        m_ht, "extra_repair_ship_days_pct"
                    ),
                    "emergency_credit_repair_events": _get_num(
                        m_ht, "emergency_credit_repair_events"
                    ),
                    "traders_gross_margin_pct": _get_num(m_acc_tr, "gross_margin_pct"),
                    "traders_operating_net_margin_pct": _get_num(
                        m_acc_tr, "operating_net_margin_pct"
                    ),
                    "lighterage_wallet_balance_whole": _get_num(
                        m_hl, "lighterage_wallet_balance_whole"
                    ),
                }
            )
            m_city_by_id = {str(c.get("city_id", "")): c for c in mcities}
            for pid, _ in TIMELINE_FOCUS_PORTS:
                mc = m_city_by_id.get(pid)
                if mc is None:
                    city_pop_series_by_id[pid].append("N/A")
                else:
                    p_now = _get_num(mc, "pop_now")
                    r_sh = _get_num(mc, "rice_shortage_days")
                    p_txt = _fmt_num(p_now, 0)
                    r_txt = _fmt_num(r_sh, 0)
                    city_pop_series_by_id[pid].append(f"{p_txt} (缺米 {r_txt}天)")
    else:
        sub = _funded_subrun(baseline_json)
        if sub is None:
            return ((), (), ())
        days_num = _first_non_none(
            _get_num(sub, "days"),
            _get_num(baseline_json, "days"),
        )
        days_v = int(days_num) if days_num is not None else 0
        creps = _as_list(sub.get("city_reports"))
        trecs = _as_list(sub.get("trader_records"))
        telem = _as_dict(sub.get("telemetry")) or {}
        ship_sums = _as_list(sub.get("ship_type_load_summaries"))

        total_fleets = _get_num(baseline_json, "total_fleets")
        ships_added = _get_num(telem, "ships_added")
        ships_end: float | int | None = (
            int(total_fleets) + int(ships_added or 0)
            if total_fleets is not None
            else None
        )
        cap0: float | None = None
        if ship_sums and all(
            "fleet_count" in s and "cargo_capacity" in s for s in ship_sums
        ):
            cap0 = round(
                sum(float(s["fleet_count"]) * float(s["cargo_capacity"]) for s in ship_sums),
                0,
            )
        cap_end = cap0 if (ships_added or 0) == 0 else None

        init_bals = [
            float(r["initial_cash_whole"])
            for r in trecs
            if isinstance(r.get("initial_cash_whole"), (int, float))
        ]
        end_bals = [
            float(r["final_balance_whole"])
            for r in trecs
            if isinstance(r.get("final_balance_whole"), (int, float))
        ]
        end_profits = [
            float(r["net_profit_whole"])
            for r in trecs
            if isinstance(r.get("net_profit_whole"), (int, float))
        ]

        b_ht = _as_dict(sub.get("hull_repair_telemetry"))
        has_b_l4b = bool(b_ht)
        b_hl = _as_dict(sub.get("harbor_lighterage_telemetry"))
        has_b_l4b2 = bool(b_hl)
        b_acc = _as_dict(sub.get("accounting_summary"))
        b_acc_tr = _as_dict((b_acc or {}).get("traders_total"))
        columns = [
            "開局 (第 0 天)",
            _format_day_column_label(days_v) if days_v > 0 else "期末",
        ]
        col_maps.append(
            {
                "total_pop": _sum_city_field(baseline_json, None, "pop_start"),
                "pop_poor": _sum_nested_class(creps, "pops_start_by_class", "poor"),
                "pop_middle": _sum_nested_class(creps, "pops_start_by_class", "middle"),
                "pop_elite": _sum_nested_class(creps, "pops_start_by_class", "elite"),
                "pop_rich": _sum_nested_class(creps, "pops_start_by_class", "rich"),
                "total_beds": None,
                "active_workshops": None,
                "mothballed_workshops": None,
                "built_housing": 0,
                "built_workshops": 0,
                "rice_shortage_days": 0,
                "salt_shortage_days": 0,
                "total_ships": total_fleets,
                "ships_added_total": 0,
                "total_cargo_capacity_space": cap0,
                "total_standard_crew": _get_num(sub, "initial_total_crew"),
                "total_trader_cash_whole": (
                    round(sum(init_bals), ROUND_ONE_DIGIT) if init_bals else None
                ),
                "total_net_profit_whole": 0.0,
                "weakest_trader_cash_whole": (
                    round(min(init_bals), ROUND_ONE_DIGIT) if init_bals else None
                ),
                "profitable_count": 0,
                "same_good_clustering_3plus_pct": None,
                "stop_loss_local_liquidations": None,
                "stop_loss_local_qty": None,
                "ms_per_tick": None,
                "interval_ms_per_day": None,
                "peak_memory_mb": None,
                "dockyard_wallet_balance_whole": 0.0 if has_b_l4b else None,
                "extra_repair_ship_days_pct": None,
                "emergency_credit_repair_events": 0 if has_b_l4b else None,
                "traders_gross_margin_pct": None,
                "traders_operating_net_margin_pct": None,
                "lighterage_wallet_balance_whole": 0.0 if has_b_l4b2 else None,
            }
        )
        col_maps.append(
            {
                "total_pop": _sum_city_field(baseline_json, None, "pop_end"),
                "pop_poor": _sum_nested_class(creps, "pops_end_by_class", "poor"),
                "pop_middle": _sum_nested_class(creps, "pops_end_by_class", "middle"),
                "pop_elite": _sum_nested_class(creps, "pops_end_by_class", "elite"),
                "pop_rich": _sum_nested_class(creps, "pops_end_by_class", "rich"),
                "total_beds": _sum_city_field(baseline_json, None, "total_beds"),
                "active_workshops": _sum_city_field(
                    baseline_json, None, "active_workshops"
                ),
                "mothballed_workshops": _sum_city_field(
                    baseline_json, None, "mothballed_workshops"
                ),
                "built_housing": _sum_city_field(
                    baseline_json, None, "built_housing_count"
                ),
                "built_workshops": _sum_city_field(
                    baseline_json, None, "built_workshop_count"
                ),
                "rice_shortage_days": _sum_city_field(
                    baseline_json, None, "rice_shortage_days"
                ),
                "salt_shortage_days": _sum_city_field(
                    baseline_json, None, "salt_shortage_days"
                ),
                "total_ships": ships_end,
                "ships_added_total": ships_added if ships_added is not None else 0,
                "total_cargo_capacity_space": cap_end,
                "total_standard_crew": _get_num(sub, "final_total_crew"),
                "total_trader_cash_whole": (
                    round(sum(end_bals), ROUND_ONE_DIGIT) if end_bals else None
                ),
                "total_net_profit_whole": (
                    round(sum(end_profits), ROUND_ONE_DIGIT) if end_profits else None
                ),
                "weakest_trader_cash_whole": _get_num(sub, "min_trader_final_whole"),
                "profitable_count": (
                    sum(1 for p in end_profits if p > 0.0) if end_profits else None
                ),
                "same_good_clustering_3plus_pct": _get_num(
                    sub, "same_good_clustering_3plus_pct"
                ),
                "stop_loss_local_liquidations": _get_num(
                    telem, "stop_loss_local_liquidations"
                ),
                "stop_loss_local_qty": _get_num(sub, "stop_loss_local_sold_qty"),
                "ms_per_tick": _get_num(sub, "ms_per_tick"),
                "interval_ms_per_day": _get_num(sub, "ms_per_day"),
                "peak_memory_mb": _get_num(sub, "peak_memory_mb"),
                "dockyard_wallet_balance_whole": _get_num(
                    b_ht, "dockyard_wallet_balance_whole"
                ),
                "extra_repair_ship_days_pct": _get_num(
                    b_ht, "extra_repair_ship_days_pct"
                ),
                "emergency_credit_repair_events": _get_num(
                    b_ht, "emergency_credit_repair_events"
                ),
                "traders_gross_margin_pct": _get_num(b_acc_tr, "gross_margin_pct"),
                "traders_operating_net_margin_pct": _get_num(
                    b_acc_tr, "operating_net_margin_pct"
                ),
                "lighterage_wallet_balance_whole": _get_num(
                    b_hl, "lighterage_wallet_balance_whole"
                ),
            }
        )
        rep_by_id = {str(c.get("city_id", "")): c for c in creps}
        for pid, _ in TIMELINE_FOCUS_PORTS:
            cr = rep_by_id.get(pid)
            if cr is None:
                city_pop_series_by_id[pid].extend(["N/A", "N/A"])
            else:
                p0_txt = _fmt_num(_get_num(cr, "pop_start"), 0)
                pe_txt = _fmt_num(_get_num(cr, "pop_end"), 0)
                r_txt = _fmt_num(_get_num(cr, "rice_shortage_days"), 0)
                city_pop_series_by_id[pid].extend([p0_txt, f"{pe_txt} (缺米 {r_txt}天)"])

    timeline_rows: list[dict[str, Any]] = []
    for mid, label_zh, unit, digits in timeline_defs:
        timeline_rows.append(
            {
                "metric_id": mid,
                "label_zh": label_zh,
                "unit": unit,
                "digits": digits,
                "values": [cmap.get(mid) for cmap in col_maps],
            }
        )

    city_timeline_rows: list[dict[str, Any]] = []
    for pid, pname in TIMELINE_FOCUS_PORTS:
        city_timeline_rows.append(
            {
                "port_id": pid,
                "name_zh": pname,
                "cells": city_pop_series_by_id[pid],
            }
        )

    return (tuple(columns), tuple(timeline_rows), tuple(city_timeline_rows))


def _format_interval_label(prev_day: int, day_val: int) -> str:
    if (
        prev_day >= 0
        and day_val > prev_day
        and prev_day % DAYS_PER_YEAR == 0
        and day_val % DAYS_PER_YEAR == 0
    ):
        start_yr = (prev_day // DAYS_PER_YEAR) + 1
        end_yr = day_val // DAYS_PER_YEAR
        if start_yr == end_yr:
            return f"第 {end_yr} 年 ({prev_day + 1}–{day_val}天)"
        return f"第 {start_yr}–{end_yr} 年 ({prev_day + 1}–{day_val}天)"
    return f"{prev_day + 1}–{day_val}天"


def _extract_runtime_breakdown(
    *,
    baseline_json: dict[str, Any] | None,
    diag_json: dict[str, Any] | None,
    long_horizon_json: dict[str, Any] | None,
) -> tuple[
    float | None,
    float | None,
    float | None,
    tuple[str, ...],
    tuple[dict[str, Any], ...],
]:
    """萃取整體遊戲運行時間各階段 CPU 耗時熱點排序及各年期區間日均耗時。"""
    src: dict[str, Any] | None = None
    days_val = 0

    if long_horizon_json is not None and _as_dict(
        long_horizon_json.get("phase_timings_seconds")
    ):
        src = long_horizon_json
        days_val = int(_get_num(long_horizon_json, "days") or 0)
    else:
        sub = _funded_subrun(baseline_json)
        if sub is not None and _as_dict(sub.get("phase_timings_seconds")):
            src = sub
            days_val = int(
                _first_non_none(_get_num(sub, "days"), _get_num(baseline_json, "days"))
                or 0
            )
        elif diag_json is not None and _as_dict(diag_json.get("phase_timings_seconds")):
            src = diag_json
            days_val = int(_get_num(diag_json, "days") or 0)

    if src is None:
        return (None, None, None, (), ())

    phases_raw = _as_dict(src.get("phase_timings_seconds")) or {}
    phases_ms_map = _as_dict(src.get("phase_timings_ms_per_day")) or {}
    numeric_phases: list[tuple[str, float]] = [
        (str(k), float(v))
        for k, v in phases_raw.items()
        if isinstance(v, (int, float)) and not isinstance(v, bool)
    ]
    if not numeric_phases:
        return (None, None, None, (), ())

    sorted_phases = sorted(numeric_phases, key=lambda kv: (-kv[1], kv[0]))
    tracked_total = sum(sec for _, sec in sorted_phases)
    elapsed_num = _get_num(src, "elapsed_seconds")
    wall_seconds = (
        round(float(elapsed_num), ROUND_THREE_DIGITS)
        if elapsed_num is not None
        else round(tracked_total, ROUND_THREE_DIGITS)
    )
    ms_per_day_top: float | None = None
    if _get_num(src, "ms_per_day") is not None:
        ms_per_day_top = round(float(_get_num(src, "ms_per_day") or 0.0), ROUND_TWO_DIGITS)
    elif days_val > 0 and wall_seconds > 0.0:
        ms_per_day_top = round(
            (wall_seconds * MS_PER_SECOND) / float(days_val), ROUND_TWO_DIGITS
        )

    interval_specs: list[tuple[str, int, dict[str, Any]]] = []
    if long_horizon_json is not None:
        ms_list = _as_list(long_horizon_json.get("milestones"))
        if len(ms_list) >= MIN_INTERVAL_MILESTONES:
            prev_d = 0
            for m in ms_list:
                d_cur = int(m.get("day", 0))
                i_days = int(m.get("interval_days") or max(0, d_cur - prev_d))
                i_map = _as_dict(m.get("phase_timings_interval_seconds"))
                if i_map is not None and i_days > 0:
                    interval_specs.append(
                        (_format_interval_label(prev_d, d_cur), i_days, i_map)
                    )
                prev_d = d_cur

    interval_cols = tuple(lbl for lbl, _, _ in interval_specs)
    rows: list[dict[str, Any]] = []
    running_sec = 0.0
    for rank, (pk, sec) in enumerate(sorted_phases, start=1):
        running_sec += sec
        ms_day_num = _get_num(phases_ms_map, pk)
        if ms_day_num is not None:
            ms_day = round(float(ms_day_num), ROUND_TWO_DIGITS)
        elif days_val > 0:
            ms_day = round((sec * MS_PER_SECOND) / float(days_val), ROUND_TWO_DIGITS)
        else:
            ms_day = 0.0
        pct = (
            round((sec * PERCENT_SCALE) / tracked_total, ROUND_TWO_DIGITS)
            if tracked_total > 0.0
            else 0.0
        )
        cum_pct = (
            round((running_sec * PERCENT_SCALE) / tracked_total, ROUND_TWO_DIGITS)
            if tracked_total > 0.0
            else 0.0
        )
        interval_ms_vals: list[float | None] = []
        for _, i_days, i_map in interval_specs:
            iv = _get_num(i_map, pk)
            if iv is not None and i_days > 0:
                interval_ms_vals.append(
                    round((float(iv) * MS_PER_SECOND) / float(i_days), ROUND_TWO_DIGITS)
                )
            else:
                interval_ms_vals.append(None)

        rows.append(
            {
                "rank": rank,
                "phase": pk,
                "label_zh": PHASE_TIMING_LABELS.get(pk, pk),
                "seconds": round(sec, ROUND_THREE_DIGITS),
                "ms_per_day": ms_day,
                "pct_of_tracked": pct,
                "cumulative_pct": cum_pct,
                "interval_ms_per_day": interval_ms_vals,
            }
        )

    return (
        wall_seconds,
        ms_per_day_top,
        round(tracked_total, ROUND_THREE_DIGITS),
        interval_cols,
        tuple(rows),
    )


def extract_scorecard(
    *,
    baseline_json: dict[str, Any] | None = None,
    diag_json: dict[str, Any] | None = None,
    compare_baseline_json: dict[str, Any] | None = None,
    compare_diag_json: dict[str, Any] | None = None,
    long_horizon_json: dict[str, Any] | None = None,
    compare_long_horizon_json: dict[str, Any] | None = None,
) -> AcceptanceScorecard:
    """萃取單頁純數據報表（絕不含自動及格／退回判定邏輯）。"""
    eff_base = (
        baseline_json
        if baseline_json is not None
        else _synthesize_baseline_from_lh(long_horizon_json)
    )
    eff_cmp_base = (
        compare_baseline_json
        if compare_baseline_json is not None
        else _synthesize_baseline_from_lh(compare_long_horizon_json)
    )

    groups, specs = build_metric_registry()
    has_compare = (
        eff_cmp_base is not None or compare_diag_json is not None
    )
    rows: list[ScorecardRow] = []
    for spec in specs:
        cur_val = spec.extractor(eff_base, diag_json)
        cmp_val = (
            spec.extractor(eff_cmp_base, compare_diag_json)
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

    t_cols, t_rows, c_t_rows = _extract_timeline(
        baseline_json=eff_base,
        long_horizon_json=long_horizon_json,
    )
    (
        rt_total,
        rt_ms_day,
        rt_tracked,
        rt_int_cols,
        rt_rows,
    ) = _extract_runtime_breakdown(
        baseline_json=eff_base,
        diag_json=diag_json,
        long_horizon_json=long_horizon_json,
    )

    city_name_map: dict[str, str] = {}
    eff_funded = _funded_subrun(eff_base)
    for c_rep in _as_list((eff_funded or {}).get("city_reports")):
        cid_val = c_rep.get("city_id")
        cname_val = c_rep.get("name_zh_tw")
        if (
            isinstance(cid_val, str)
            and cid_val
            and isinstance(cname_val, str)
            and cname_val
        ):
            city_name_map[cid_val] = cname_val

    s1_tel_val: dict[str, Any] | None = None
    if long_horizon_json is not None:
        s1_ms = _as_list(long_horizon_json.get("milestones"))
        if s1_ms:
            s1_tel_val = _as_dict(s1_ms[-1].get("stage1_telemetry"))
    if s1_tel_val is None and eff_base is not None:
        s1_tel_val = _as_dict(eff_base.get("stage1_telemetry"))

    s2_tel_val: dict[str, Any] | None = None
    if long_horizon_json is not None:
        s2_ms = _as_list(long_horizon_json.get("milestones"))
        if s2_ms:
            s2_tel_val = _as_dict(s2_ms[-1].get("stage2_telemetry"))
    if s2_tel_val is None and eff_base is not None:
        s2_tel_val = _as_dict(eff_base.get("stage2_telemetry"))

    return AcceptanceScorecard(
        schema_version="l4c_acceptance_scorecard_v4",
        groups=groups,
        rows=tuple(rows),
        archetype_rows=_extract_archetype_rows(
            eff_base, diag_json, eff_cmp_base, compare_diag_json
        ),
        rice_port_rows=_extract_rice_port_rows(diag_json, compare_diag_json),
        liner_vs_roamer_rows=_extract_liner_vs_roamer_rows(diag_json),
        timeline_columns=t_cols,
        timeline_rows=t_rows,
        city_timeline_rows=c_t_rows,
        runtime_total_seconds=rt_total,
        runtime_ms_per_day=rt_ms_day,
        runtime_tracked_seconds=rt_tracked,
        runtime_interval_columns=rt_int_cols,
        runtime_phase_rows=rt_rows,
        ship_type_ecology_rows=_ship_ecology_rows(eff_base, diag_json),
        accounting_summary=_accounting_sum(eff_base, diag_json),
        shipbuilding_telemetry=_shipbuilding_tel(eff_base, diag_json),
        city_name_by_id=city_name_map or None,
        stage1_telemetry=s1_tel_val,
        stage2_telemetry=s2_tel_val,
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
        "# 《白銀世紀》經濟模擬驗收數據總覽（純客觀數據萃取）",
        "",
        "> 說明：本報告僅自動萃取並彙整模擬數據（不內嵌及格／失敗自動裁決），供人工對照檢視。",
        "",
    ]

    for g_key, g_title in scorecard.groups:
        g_rows = [r for r in scorecard.rows if r.group_key == g_key]
        lines.extend(["---", "", f"## {g_title}", ""])
        if has_compare:
            lines.append("| 指標名稱 | 本次實測數值 | 對照基線數值 | 差值 (本次−基線) | 單位 |")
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
                "| 流派 | 商人數 | 新增船數 | 本次修船總支出(元) | 駁船支出(元) | 本次總淨利(元) | 本次均淨利(元) | 本次最弱期末現金(元) | 班輪貿易/機動貿易 | 基線總淨利(元) |",
                "|---|---:|---:|---:|---:|---:|---:|---:|---|---:|",
            ]
        )
        for ar in scorecard.archetype_rows:
            liner_c = _fmt_num(ar["liner_trade_dispatches"], 0)
            roamer_c = _fmt_num(ar["roamer_trade_dispatches"], 0)
            lines.append(
                f"| {ar['label_zh']} | {_fmt_num(ar['count'], 0)} | "
                f"{_fmt_num(ar.get('ships_added'), 0)} | "
                f"{_fmt_num(ar.get('ship_repair_spend_whole'), 1)} | "
                f"{_fmt_num(ar.get('harbor_lighterage_spend_whole'), 1)} | "
                f"{_fmt_num(ar['total_net_profit_whole'], 1)} | "
                f"{_fmt_num(ar['avg_net_profit_whole'], 1)} | "
                f"{_fmt_num(ar['weakest_final_balance_whole'], 1)} | "
                f"{liner_c} / {roamer_c} | "
                f"{_fmt_num(ar['compare_total_net_profit_whole'], 1)} |"
            )
        lines.append("")

    if scorecard.ship_type_ecology_rows:
        lines.extend(
            [
                "---",
                "",
                "## 船型動態生態與吃水運行一覽",
                "",
                "| 船型 | 定位 | 吃水 | 參考價(元) | 倉容/航速/水手 | 初始→期末(+擴編) | 總出航(貿易) | 貿易滿載% | 駁船(艘次) | 期末均耐久% |",
                "|---|---|---|---:|---|---|---|---:|---:|---:|",
            ]
        )
        for sr in scorecard.ship_type_ecology_rows:
            cap_v = _fmt_num(sr.get("cargo_capacity_per_ship"), 0)
            spd_v = _fmt_num(sr.get("speed_cells_per_tick"), 1)
            crew_v = _fmt_num(sr.get("min_crew"), 0)
            init_s = _fmt_num(sr.get("initial_ships"), 0)
            fin_s = _fmt_num(sr.get("final_ships"), 0)
            add_s = _fmt_num(sr.get("ships_added"), 0)
            tot_d = _fmt_num(sr.get("total_departures"), 0)
            trd_d = _fmt_num(sr.get("trade_dispatches"), 0)
            hull_v = sr.get("final_avg_hull_pct")
            hull_str = f"{_fmt_num(hull_v, 1)}%" if hull_v is not None else "N/A"
            lines.append(
                f"| {sr.get('name_zh_tw', sr.get('ship_type_id'))} (`{sr.get('ship_type_id')}`) | "
                f"{sr.get('ship_role', 'N/A')} | {sr.get('draft_class', 'N/A')} | "
                f"{_fmt_num(sr.get('reference_price_whole'), 0)} | "
                f"{cap_v} / {spd_v} / {crew_v} | "
                f"{init_s} → {fin_s} (+{add_s}) | {tot_d} ({trd_d}) | "
                f"{_fmt_num(sr.get('avg_trade_load_ratio_pct'), 1)}% | "
                f"{_fmt_num(sr.get('lighterage_events'), 0)} | {hull_str} |"
            )
        lines.append("")

    if scorecard.accounting_summary:
        acc = scorecard.accounting_summary
        arch_label_map = dict(ARCHETYPE_LABELS)
        tr_tot = _as_dict(acc.get("traders_total")) or {}
        tr_arch = _as_dict(acc.get("traders_by_archetype")) or {}
        cities_tot = _as_dict(acc.get("cities_total")) or {}
        gov_tot = _as_dict(acc.get("gov_total")) or {}
        dock_tot = _as_dict(acc.get("dockyard_total")) or {}
        light_tot = _as_dict(acc.get("lighterage_total")) or {}

        div_diff = acc.get("city_lord_division_reconcile_max_diff_raw")
        div_part = (
            f"、城主雙分部對總帳最大誤差 `{div_diff}` raw"
            if div_diff is not None
            else ""
        )
        cl_tot = _as_dict(acc.get("city_lords_total"))
        ct_tot = _as_dict(acc.get("city_treasury_total"))
        cl_ws_div = _as_dict(acc.get("city_lord_workshop_division_total"))
        cl_h_div = _as_dict(acc.get("city_lord_housing_division_total"))
        has_four_acct_tbl = cl_tot is not None or ct_tot is not None

        lines.extend(
            [
                "---",
                "",
                "## 獨立會計損益與毛利／純利率總覽",
                "",
                (
                    f"- **對帳與記憶體驗證**：全圖現金調節最大誤差 `{acc.get('accounting_cash_reconcile_max_diff_raw', 'N/A')}` raw、"
                    f"船隊利潤中心對總帳最大誤差 `{acc.get('fleet_to_trader_pnl_max_diff_raw', 'N/A')}` raw{div_part}、"
                    f"會計引擎實測佔用記憶體 `{_fmt_num(acc.get('accounting_engine_memory_mb'), 4)}` MB"
                ),
                "",
                "### 1. 商號三大流派與公私體系會計損益總表",
                "",
                "| 主體分組 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 貿易稅(元) | 水手薪(元) | 修船費(元) | 駁船費(元) | 營業純利(元) | 營業純利率% | 買船 CapEx(元) |",
                "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
            ]
        )

        def _append_pnl_row(label: str, b: dict[str, Any]) -> None:
            gm = b.get("gross_margin_pct")
            nm = b.get("operating_net_margin_pct")
            lines.append(
                f"| {label} | {_fmt_num(b.get('total_revenue'), 1)} | "
                f"{_fmt_num(b.get('cogs'), 1)} | {_fmt_num(b.get('gross_profit'), 1)} | "
                f"{f'{_fmt_num(gm, 1)}%' if gm is not None else 'N/A'} | "
                f"{_fmt_num(b.get('trade_tax'), 1)} | {_fmt_num(b.get('crew_wages'), 1)} | "
                f"{_fmt_num(b.get('ship_repair'), 1)} | {_fmt_num(b.get('lighterage_fee'), 1)} | "
                f"{_fmt_num(b.get('operating_net_profit'), 1)} | "
                f"{f'{_fmt_num(nm, 1)}%' if nm is not None else 'N/A'} | "
                f"{_fmt_num(b.get('capex_ship_purchase'), 1)} |"
            )

        for ak, _ in ARCHETYPE_LABELS:
            ab = _as_dict(tr_arch.get(ak))
            if ab is not None:
                _append_pnl_row(arch_label_map.get(ak, ak), ab)
        _append_pnl_row("**全部散商合計 (traders_total)**", tr_tot)
        if has_four_acct_tbl:
            _append_pnl_row(
                f"城市市場結算池 ({cities_tot.get('city_count', 0)}城合計)",
                cities_tot,
            )
            if cl_tot is not None:
                _append_pnl_row(
                    f"獨立城主合計 ({cl_tot.get('city_lord_count', 0)}城)",
                    cl_tot,
                )
            if cl_ws_div is not None:
                _append_pnl_row("└─ 城主：工坊實業分部", cl_ws_div)
            if cl_h_div is not None:
                _append_pnl_row("└─ 城主：住宅收租分部", cl_h_div)
            if ct_tot is not None:
                _append_pnl_row(
                    f"城市金庫合計 ({ct_tot.get('city_treasury_count', 0)}城)",
                    ct_tot,
                )
        else:
            _append_pnl_row(
                f"城市公庫 ({cities_tot.get('city_count', 0)}城合計)", cities_tot
            )
        _append_pnl_row("各政權稅收專戶合計", gov_tot)
        _append_pnl_row("獨立船塢業主專戶合計", dock_tot)
        _append_pnl_row("獨立駁船業主專戶合計", light_tot)
        lines.append("")

        fpc = _as_dict(acc.get("fleet_profit_centers"))
        if fpc is not None:
            gm_q = _as_dict(fpc.get("gross_margin_pct")) or {}
            nm_q = _as_dict(fpc.get("net_margin_pct")) or {}
            lines.extend(
                [
                    "### 2. 現役船隊利潤中心績效分佈摘要",
                    "",
                    "| 現役船隊數 | 正營業純利船隊(佔比) | 毛利率 Min / 中位 / Max | 營業純利率 Min / 中位 / Max |",
                    "|---:|---:|---|---|",
                    (
                        f"| {_fmt_num(fpc.get('active_fleet_count'), 0)} | "
                        f"{_fmt_num(fpc.get('positive_net_profit_count'), 0)} "
                        f"({_fmt_num(fpc.get('positive_net_profit_pct'), 1)}%) | "
                        f"{_fmt_num(gm_q.get('min'), 1)}% / {_fmt_num(gm_q.get('median'), 1)}% / {_fmt_num(gm_q.get('max'), 1)}% | "
                        f"{_fmt_num(nm_q.get('min'), 1)}% / {_fmt_num(nm_q.get('median'), 1)}% / {_fmt_num(nm_q.get('max'), 1)}% |"
                    ),
                    "",
                ]
            )

            by_ship_type = _as_list(fpc.get("by_ship_type"))
            retired_tot = _as_dict(fpc.get("retired_fleets_total"))
            non_fleet_tot = _as_dict(fpc.get("non_fleet_traders_total"))
            if by_ship_type or retired_tot is not None or non_fleet_tot is not None:
                lines.extend(
                    [
                        "#### 按船隊主船型彙總損益與利潤率",
                        "",
                        "| 船型 | 現役隊數(正純利) | 期末總船數 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 貿易稅(元) | 水手薪(元) | 修船費(元) | 駁船費(元) | 營業純利(元) | 營業純利率% |",
                        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
                    ]
                )

                def _append_fleet_type_row(
                    label: str,
                    fleets_col: str,
                    ships_col: str,
                    row_data: dict[str, Any],
                ) -> None:
                    gm_v = row_data.get("gross_margin_pct")
                    nm_v = row_data.get("operating_net_margin_pct")
                    gm_str = f"{_fmt_num(gm_v, 1)}%" if gm_v is not None else "N/A"
                    nm_str = f"{_fmt_num(nm_v, 1)}%" if nm_v is not None else "N/A"
                    lines.append(
                        f"| {label} | {fleets_col} | {ships_col} | "
                        f"{_fmt_num(row_data.get('total_revenue'), 1)} | "
                        f"{_fmt_num(row_data.get('cogs'), 1)} | "
                        f"{_fmt_num(row_data.get('gross_profit'), 1)} | "
                        f"{gm_str} | "
                        f"{_fmt_num(row_data.get('trade_tax'), 1)} | "
                        f"{_fmt_num(row_data.get('crew_wages'), 1)} | "
                        f"{_fmt_num(row_data.get('ship_repair'), 1)} | "
                        f"{_fmt_num(row_data.get('lighterage_fee'), 1)} | "
                        f"{_fmt_num(row_data.get('operating_net_profit'), 1)} | "
                        f"{nm_str} |"
                    )

                for st_row in by_ship_type:
                    st_id = str(st_row.get("ship_type_id", "unknown"))
                    st_name = str(st_row.get("name_zh_tw") or st_id)
                    st_label = (
                        f"{st_name} (`{st_id}`)"
                        if st_name != st_id
                        else f"`{st_id}`"
                    )
                    fleets_col = (
                        f"{_fmt_num(st_row.get('active_fleet_count'), 0)} "
                        f"({_fmt_num(st_row.get('positive_net_profit_fleets'), 0)})"
                    )
                    ships_col = _fmt_num(st_row.get("final_ship_count"), 0)
                    _append_fleet_type_row(st_label, fleets_col, ships_col, st_row)

                if retired_tot:
                    _append_fleet_type_row(
                        "已結清歸檔船隊 (`retired_fleets`)", "-", "0", retired_tot
                    )
                if non_fleet_tot:
                    _append_fleet_type_row(
                        "商號非船隊項目 (`non_fleet`)", "-", "0", non_fleet_tot
                    )
                lines.append("")

            top5_fl = _as_list(fpc.get("top_5_by_net_margin"))
            bot5_fl = _as_list(fpc.get("bottom_5_by_net_margin"))
            if top5_fl or bot5_fl:
                lines.extend(
                    [
                        "#### 營業純利率最高前 5 ＋ 最低前 5 現役船隊明細",
                        "",
                        "| 分榜 | 船隊 ID | 所屬商號（及流派） | 船型×艘數 | 當前委任角色 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 水手薪(元) | 修船費(元) | 駁船費(元) | 營業純利(元) | 營業純利率% |",
                        "|---|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
                    ]
                )

                def _append_fleet_rank_row(rank_label: str, fl_row: dict[str, Any]) -> None:
                    fid = str(fl_row.get("fleet_id", "N/A"))
                    owner_id = str(fl_row.get("owner_id", "N/A"))
                    arch = str(fl_row.get("archetype", "unknown"))
                    owner_cell = (
                        f"`{owner_id}` ({ARCHETYPE_SHORT_LABELS.get(arch, arch)})"
                    )
                    sbt = _as_list(fl_row.get("ships_by_type"))
                    if sbt:
                        comp_parts: list[str] = []
                        for s_item in sbt:
                            s_id = str(s_item.get("ship_type_id", "unknown"))
                            s_name = str(s_item.get("name_zh_tw") or s_id)
                            s_cnt = _fmt_num(s_item.get("count"), 0)
                            if s_name != s_id:
                                comp_parts.append(f"{s_name} (`{s_id}`) ×{s_cnt}")
                            else:
                                comp_parts.append(f"`{s_id}` ×{s_cnt}")
                        comp_cell = " + ".join(comp_parts)
                    else:
                        p_id = str(fl_row.get("primary_ship_type_id", "unknown"))
                        p_name = str(fl_row.get("primary_ship_type_name_zh_tw") or p_id)
                        s_cnt = _fmt_num(fl_row.get("ship_count"), 0)
                        if p_name != p_id:
                            comp_cell = f"{p_name} (`{p_id}`) ×{s_cnt}"
                        else:
                            comp_cell = f"`{p_id}` ×{s_cnt}"

                    m_role = str(fl_row.get("mandate_role", ""))
                    m_track = str(fl_row.get("mandate_track", ""))
                    mandate_cell = MANDATE_ROLE_LABELS.get(
                        m_role, MANDATE_ROLE_LABELS.get(m_track, "N/A")
                    )
                    gm_v = fl_row.get("gross_margin_pct")
                    nm_v = fl_row.get("operating_net_margin_pct")
                    gm_str = f"{_fmt_num(gm_v, 1)}%" if gm_v is not None else "N/A"
                    nm_str = f"{_fmt_num(nm_v, 1)}%" if nm_v is not None else "N/A"
                    lines.append(
                        f"| {rank_label} | `{fid}` | {owner_cell} | {comp_cell} | "
                        f"{mandate_cell} | {_fmt_num(fl_row.get('total_revenue'), 1)} | "
                        f"{_fmt_num(fl_row.get('cogs'), 1)} | "
                        f"{_fmt_num(fl_row.get('gross_profit'), 1)} | {gm_str} | "
                        f"{_fmt_num(fl_row.get('crew_wages'), 1)} | "
                        f"{_fmt_num(fl_row.get('ship_repair'), 1)} | "
                        f"{_fmt_num(fl_row.get('lighterage_fee'), 1)} | "
                        f"{_fmt_num(fl_row.get('operating_net_profit'), 1)} | {nm_str} |"
                    )

                for rank_idx, fl_row in enumerate(top5_fl, start=1):
                    _append_fleet_rank_row(f"Top {rank_idx}", fl_row)
                for rank_idx, fl_row in enumerate(bot5_fl, start=1):
                    _append_fleet_rank_row(f"Bottom {rank_idx}", fl_row)
                lines.append("")

        wsg = _as_dict(acc.get("workshop_groups"))
        if wsg is not None:
            lines.extend(
                [
                    "### 3. 工坊群組（業主 × 城市 × 配方）管理損益摘要（內部轉移定價口徑）",
                    "",
                    (
                        f"- **全圖工坊合計**：群組數 `{_fmt_num(wsg.get('group_count'), 0)}`（活躍 `{_fmt_num(wsg.get('active_group_count'), 0)}`、正純利 `{_fmt_num(wsg.get('positive_net_profit_count'), 0)}` / `{_fmt_num(wsg.get('positive_net_profit_pct'), 1)}%`）；"
                        f"內部產值 `{_fmt_num(wsg.get('internal_output_value'), 1)}` 元、原料成本 `{_fmt_num(wsg.get('internal_input_cost'), 1)}` 元、"
                        f"工資 `{_fmt_num(wsg.get('wages_paid'), 1)}` 元、毛利率 `{_fmt_num(wsg.get('gross_margin_pct'), 1)}%`、純利率 `{_fmt_num(wsg.get('net_margin_pct'), 1)}%`"
                    ),
                    "",
                ]
            )
            top5 = _as_list(wsg.get("top_5_by_net_margin"))
            bot5 = _as_list(wsg.get("bottom_5_by_net_margin"))
            if top5 or bot5:
                lines.extend(
                    [
                        "#### 純利率最高前 5 ＋ 最低前 5 工坊群組",
                        "",
                        "| 分榜 | 業主 | 城市 | 配方 | 內部產值(元) | 原料成本(元) | 工資(元) | 純利(元) | 毛利率% | 純利率% |",
                        "|---|---|---|---|---:|---:|---:|---:|---:|---:|",
                    ]
                )
                for rank_idx, g_row in enumerate(top5, start=1):
                    lines.append(
                        f"| Top {rank_idx} | `{g_row.get('owner')}` | {g_row.get('city_id')} | "
                        f"`{g_row.get('recipe_id')}` | {_fmt_num(g_row.get('internal_output_value'), 1)} | "
                        f"{_fmt_num(g_row.get('internal_input_cost'), 1)} | {_fmt_num(g_row.get('wages_paid'), 1)} | "
                        f"{_fmt_num(g_row.get('net_profit'), 1)} | {_fmt_num(g_row.get('gross_margin_pct'), 1)}% | "
                        f"{_fmt_num(g_row.get('net_margin_pct'), 1)}% |"
                    )
                for rank_idx, g_row in enumerate(bot5, start=1):
                    lines.append(
                        f"| Bottom {rank_idx} | `{g_row.get('owner')}` | {g_row.get('city_id')} | "
                        f"`{g_row.get('recipe_id')}` | {_fmt_num(g_row.get('internal_output_value'), 1)} | "
                        f"{_fmt_num(g_row.get('internal_input_cost'), 1)} | {_fmt_num(g_row.get('wages_paid'), 1)} | "
                        f"{_fmt_num(g_row.get('net_profit'), 1)} | {_fmt_num(g_row.get('gross_margin_pct'), 1)}% | "
                        f"{_fmt_num(g_row.get('net_margin_pct'), 1)}% |"
                    )
                lines.append("")

            by_rec = _as_list(wsg.get("by_recipe"))
            if by_rec:
                lines.extend(
                    [
                        "#### 按 20 種工坊配方彙總管理損益",
                        "",
                        "| 配方 | 產出貨物 | 群組(正利) | 總產量 | 內部產值(元) | 原料成本(元) | 工資(元) | 純利(元) | 毛利率% | 純利率% |",
                        "|---|---|---|---:|---:|---:|---:|---:|---:|---:|",
                    ]
                )
                for rr_ws in by_rec:
                    lines.append(
                        f"| `{rr_ws.get('recipe_id')}` | `{rr_ws.get('output_good_id')}` | "
                        f"{_fmt_num(rr_ws.get('group_count'), 0)} ({_fmt_num(rr_ws.get('positive_net_groups'), 0)}) | "
                        f"{_fmt_num(rr_ws.get('output_qty'), 1)} | {_fmt_num(rr_ws.get('internal_output_value'), 1)} | "
                        f"{_fmt_num(rr_ws.get('internal_input_cost'), 1)} | {_fmt_num(rr_ws.get('wages_paid'), 1)} | "
                        f"{_fmt_num(rr_ws.get('net_profit'), 1)} | {_fmt_num(rr_ws.get('gross_margin_pct'), 1)}% | "
                        f"{_fmt_num(rr_ws.get('net_margin_pct'), 1)}% |"
                    )
                lines.append("")

        tb = _as_dict(acc.get("three_track_benchmarks"))
        if tb is not None:
            std_ws_caps = _as_dict(tb.get("workshop_standard_capex_by_tier")) or {}
            sh = _as_dict(tb.get("shipping")) or {}
            ws_map = _as_dict(tb.get("workshops")) or {}
            h_map = _as_dict(tb.get("housing")) or {}
            ws_tot_row = _as_dict(ws_map.get("total")) or {}
            h_tot_row = _as_dict(h_map.get("total")) or {}

            def _fmt_pct_cell(val: float | int | None) -> str:
                return f"{_fmt_num(val, 2)}%" if val is not None else "N/A"

            def _fmt_yr_cell(val: float | int | None) -> str:
                return f"{_fmt_num(val, 2)}年" if val is not None else "N/A"

            lines.extend(
                [
                    "### 4. 三大賽道報酬率橫向對標表（開船貿易 vs 開工坊 vs 蓋房收租）",
                    "",
                    (
                        f"- **年化與建造成本基準**：全年 `{_fmt_num(tb.get('days_per_year'), 0)}` 天；"
                        f"標準住宅（`{_fmt_num(tb.get('housing_standard_beds'), 0)}` 床）建造成本 `{_fmt_num(tb.get('housing_standard_capex'), 1)}` 元；"
                        f"工坊單座標準建造成本 `T1={_fmt_num(std_ws_caps.get('T1'), 1)}` ／ `T2={_fmt_num(std_ws_caps.get('T2'), 1)}` ／ `T3={_fmt_num(std_ws_caps.get('T3'), 1)}` 元；"
                        f"期間實支建廠 CapEx `{_fmt_num(ws_tot_row.get('actual_capex_spent'), 1)}` 元、實支蓋房 CapEx `{_fmt_num(h_tot_row.get('actual_capex_spent'), 1)}` 元"
                    ),
                    "",
                    "| 賽道 / 分級 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 費用構成(元) | 營業純利(元) | 營業純利率% | 參考資本／單價(元) | 年化建造成本回報率(ROI%) | 靜態回本年數 |",
                    "|---|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|",
                ]
            )
            sh_opex_desc = (
                f"稅 {_fmt_num(sh.get('trade_tax'), 0)} / 薪 {_fmt_num(sh.get('crew_wages'), 0)} / "
                f"修 {_fmt_num(sh.get('ship_repair'), 0)} / 駁 {_fmt_num(sh.get('lighterage_fee'), 0)}"
            )
            lines.append(
                f"| **開船貿易（全部散商合計）** | {_fmt_num(sh.get('total_revenue'), 1)} | "
                f"{_fmt_num(sh.get('cogs'), 1)} | {_fmt_num(sh.get('gross_profit'), 1)} | "
                f"{_fmt_pct_cell(sh.get('gross_margin_pct'))} | {sh_opex_desc} | "
                f"{_fmt_num(sh.get('operating_net_profit'), 1)} | "
                f"{_fmt_pct_cell(sh.get('operating_net_margin_pct'))} | "
                f"{_fmt_num(sh.get('avg_capital_deployed'), 1)} | "
                f"{_fmt_pct_cell(sh.get('annualized_capex_roi_pct'))} | "
                f"{_fmt_yr_cell(sh.get('static_payback_years'))} |"
            )
            for tier_key, tier_label in (
                ("T1", "開工坊 — T1 基礎"),
                ("T2", "開工坊 — T2 加工"),
                ("T3", "開工坊 — T3 高階"),
                ("total", "**開工坊合計（T1–T3）**"),
            ):
                w_row = _as_dict(ws_map.get(tier_key))
                if w_row is None:
                    continue
                w_cap = _first_non_none(
                    _get_num(w_row, "avg_capital_deployed"),
                    _get_num(w_row, "std_capex_per_unit"),
                )
                w_opex_desc = (
                    f"工資 {_fmt_num(w_row.get('wages'), 0)} / 地租 {_fmt_num(w_row.get('land_rent'), 0)}"
                )
                lines.append(
                    f"| {tier_label} | {_fmt_num(w_row.get('total_revenue'), 1)} | "
                    f"{_fmt_num(w_row.get('cogs'), 1)} | {_fmt_num(w_row.get('gross_profit'), 1)} | "
                    f"{_fmt_pct_cell(w_row.get('gross_margin_pct'))} | {w_opex_desc} | "
                    f"{_fmt_num(w_row.get('operating_net_profit'), 1)} | "
                    f"{_fmt_pct_cell(w_row.get('operating_net_margin_pct'))} | "
                    f"{_fmt_num(w_cap, 1)} | "
                    f"{_fmt_pct_cell(w_row.get('annualized_capex_roi_pct'))} | "
                    f"{_fmt_yr_cell(w_row.get('static_payback_years'))} |"
                )
            for zone_key, zone_label in (
                ("inner_core", "蓋房收租 — 內城 (`inner_core`)"),
                ("city_outer", "蓋房收租 — 外城 (`city_outer`)"),
                ("suburb", "蓋房收租 — 郊區 (`suburb`)"),
                ("total", "**蓋房收租合計（三圈）**"),
            ):
                h_row = _as_dict(h_map.get(zone_key))
                if h_row is None:
                    continue
                h_cap = _first_non_none(
                    _get_num(h_row, "avg_capital_deployed"),
                    _get_num(h_row, "std_capex_per_unit"),
                )
                h_opex_desc = f"地租 {_fmt_num(h_row.get('land_rent'), 1)}"
                lines.append(
                    f"| {zone_label} | {_fmt_num(h_row.get('rent_income'), 1)} | "
                    f"— | — | — | {h_opex_desc} | "
                    f"{_fmt_num(h_row.get('net_rent_profit'), 1)} | "
                    f"{_fmt_pct_cell(h_row.get('net_rent_margin_pct'))} | "
                    f"{_fmt_num(h_cap, 1)} | "
                    f"{_fmt_pct_cell(h_row.get('annualized_capex_roi_pct'))} | "
                    f"{_fmt_yr_cell(h_row.get('static_payback_years'))} |"
                )
            lines.append("")

        cl_by_city = _as_dict(acc.get("city_lord_by_city"))
        ct_by_city = _as_dict(acc.get("city_treasury_by_city")) or {}
        if cl_by_city:
            lines.extend(
                [
                    "### 5. 各城城主（CITY_LORD）損益與現金安全線 vs 城市金庫（CITY_TREASURY）攢錢明細表",
                    "",
                    "| 城市 | 城主期末現金(元) | 歷史最低谷(元) | 觸及2萬擋建(住/工) | 工坊純利(元) | 工坊純利率% | 住宅淨租(元) | 收租年化ROI% | 蓋房／建廠 CapEx(元) | 金庫地租(元) | 金庫貿易稅(元) | 金庫期末公帑(元) |",
                    "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
                ]
            )
            city_names = scorecard.city_name_by_id or {}
            sum_cl_cash = 0.0
            min_cl_trough: float | None = None
            sum_h_skips = 0
            sum_w_skips = 0
            has_all_skips = True
            sum_ws_net = 0.0
            sum_h_net = 0.0
            sum_cap_h = 0.0
            sum_cap_ws = 0.0
            sum_ct_lr = 0.0
            sum_ct_tax = 0.0
            sum_ct_cash = 0.0
            for cid in sorted(cl_by_city.keys()):
                cl_row = _as_dict(cl_by_city.get(cid)) or {}
                ct_row = _as_dict(ct_by_city.get(cid)) or {}
                ws_div = _as_dict(cl_row.get("workshop_div")) or {}
                h_div = _as_dict(cl_row.get("housing_div")) or {}
                c_label = f"{city_names[cid]} (`{cid}`)" if cid in city_names else f"`{cid}`"
                cl_cash = _get_num(cl_row, "cash_end_whole")
                cl_min = _get_num(cl_row, "min_cash_whole")
                h_skip = _get_num(cl_row, "housing_wallet_gate_skips")
                w_skip = _get_num(cl_row, "workshop_wallet_gate_skips")
                ws_net = _get_num(ws_div, "operating_net_profit")
                ws_nm = _get_num(cl_row, "workshop_net_margin_pct")
                h_net = _get_num(h_div, "operating_net_profit")
                h_roi = _get_num(cl_row, "housing_annualized_roi_pct")
                cap_h = _get_num(h_div, "capex_housing")
                cap_ws = _get_num(ws_div, "capex_workshop")
                ct_lr = _get_num(ct_row, "land_rent_income_whole")
                ct_tax = _get_num(ct_row, "trade_tax_income_whole")
                ct_cash = _get_num(ct_row, "cash_end_whole")

                if cl_cash is not None:
                    sum_cl_cash += float(cl_cash)
                if cl_min is not None:
                    min_cl_trough = (
                        float(cl_min)
                        if min_cl_trough is None
                        else min(min_cl_trough, float(cl_min))
                    )
                if h_skip is not None and w_skip is not None:
                    sum_h_skips += int(h_skip)
                    sum_w_skips += int(w_skip)
                else:
                    has_all_skips = False
                if ws_net is not None:
                    sum_ws_net += float(ws_net)
                if h_net is not None:
                    sum_h_net += float(h_net)
                if cap_h is not None:
                    sum_cap_h += float(cap_h)
                if cap_ws is not None:
                    sum_cap_ws += float(cap_ws)
                if ct_lr is not None:
                    sum_ct_lr += float(ct_lr)
                if ct_tax is not None:
                    sum_ct_tax += float(ct_tax)
                if ct_cash is not None:
                    sum_ct_cash += float(ct_cash)

                skip_cell = (
                    f"{int(h_skip)} / {int(w_skip)}"
                    if h_skip is not None and w_skip is not None
                    else "N/A"
                )
                lines.append(
                    f"| {c_label} | {_fmt_num(cl_cash, 1)} | {_fmt_num(cl_min, 1)} | "
                    f"{skip_cell} | {_fmt_num(ws_net, 1)} | "
                    f"{f'{_fmt_num(ws_nm, 1)}%' if ws_nm is not None else 'N/A'} | "
                    f"{_fmt_num(h_net, 1)} | "
                    f"{f'{_fmt_num(h_roi, 1)}%' if h_roi is not None else 'N/A'} | "
                    f"{_fmt_num(cap_h, 0)} / {_fmt_num(cap_ws, 0)} | "
                    f"{_fmt_num(ct_lr, 1)} | {_fmt_num(ct_tax, 1)} | {_fmt_num(ct_cash, 1)} |"
                )

            tb_ref = _as_dict(acc.get("three_track_benchmarks")) or {}
            tb_ws_tot = _as_dict((_as_dict(tb_ref.get("workshops")) or {}).get("total")) or {}
            tb_h_tot = _as_dict((_as_dict(tb_ref.get("housing")) or {}).get("total")) or {}
            tot_ws_nm = _get_num(tb_ws_tot, "operating_net_margin_pct")
            tot_h_roi = _get_num(tb_h_tot, "annualized_capex_roi_pct")
            lines.append(
                f"| **{len(cl_by_city)} 城合計** | **{_fmt_num(sum_cl_cash, 1)}** | "
                f"**最低 {_fmt_num(min_cl_trough, 1)}** | "
                f"**{f'{sum_h_skips} / {sum_w_skips}' if has_all_skips else 'N/A'}** | "
                f"**{_fmt_num(sum_ws_net, 1)}** | "
                f"**{f'{_fmt_num(tot_ws_nm, 1)}%' if tot_ws_nm is not None else 'N/A'}** | "
                f"**{_fmt_num(sum_h_net, 1)}** | "
                f"**{f'{_fmt_num(tot_h_roi, 1)}%' if tot_h_roi is not None else 'N/A'}** | "
                f"**{_fmt_num(sum_cap_h, 0)} / {_fmt_num(sum_cap_ws, 0)}** | "
                f"**{_fmt_num(sum_ct_lr, 1)}** | **{_fmt_num(sum_ct_tax, 1)}** | **{_fmt_num(sum_ct_cash, 1)}** |"
            )
            lines.append("")

    if scorecard.shipbuilding_telemetry:
        sb = scorecard.shipbuilding_telemetry
        sb_sum = _as_dict(sb.get("summary")) or {}
        sb_waits = _as_dict(sb.get("wait_stages")) or {}
        max_esc_mult = _get_num(sb_sum, "max_escalation_multiplier_reached")
        max_esc_label = (
            f"{_fmt_num(max_esc_mult, 2)}x" if max_esc_mult is not None else "N/A"
        )
        lines.extend(
            [
                "---",
                "",
                "## 第八組 A — 船廠營運效率與五段全週期等待拆解（L4C）",
                "",
                (
                    f"- **造船總覽**（`enabled={bool(sb.get('enabled', False))}`）："
                    f"獨立船塢專戶餘額 `{_fmt_num(_get_num(sb, 'dockyard_wallet_balance_whole'), 1)}` 元、"
                    f"造船雙向淨現金流 `{_fmt_num(_get_num(sb, 'shipbuilding_dockyard_net_whole'), 1)}` 元；"
                    f"累計下單 `{_fmt_num(_get_num(sb_sum, 'orders_placed_total'), 0)}`／"
                    f"完工 `{_fmt_num(_get_num(sb_sum, 'orders_completed_total'), 0)}`／"
                    f"交船 `{_fmt_num(_get_num(sb_sum, 'orders_claimed_total'), 0)}`／"
                    f"退單 `{_fmt_num(_get_num(sb_sum, 'orders_cancelled_total'), 0)}` 單；"
                    f"船台稼動率 `{_fmt_num(_get_num(sb_sum, 'slipway_utilization_pct'), 1)}%`、"
                    f"逾 14 天導航領船 `{_fmt_num(_get_num(sb_sum, 'overdue_pickup_redirects'), 0)}` 次、"
                    f"尋港導航下單 `{_fmt_num(_get_num(sb_sum, 'seek_order_redirects'), 0)}` 次、"
                    f"急單階梯追價觸發 `{_fmt_num(_get_num(sb_sum, 'escalated_orders_count'), 0)}` 單（最高 `{max_esc_label}`）、"
                    f"逾 `{_fmt_num(_get_num(sb_sum, 'long_gather_warning_days'), 0)}` 天未齊料卡單 `{_fmt_num(_get_num(sb_sum, 'stalled_over_90d_count'), 0)}` 單"
                ),
                "",
                "### A1. 五段互斥全週期等待天數拆解",
                "",
                "| 等待階段 | 樣本數 | 平均天數 | P90 天數 | 最長天數 |",
                "|---|---:|---:|---:|---:|",
            ]
        )
        stage_labels: tuple[tuple[str, str], ...] = (
            ("stage0_seek", "Stage 0 尋港下單等待（核准→下單）"),
            ("stage1_gather", "Stage 1 等料天數（啟動籌料→建材全齊）"),
            ("stage2_slipway_wait", "Stage 2 等船台天數（齊料→上台開工）"),
            ("stage3_build", "Stage 3 船台施工天數（上台→完工下水）"),
            ("stage4_pickup", "Stage 4 完工待領天數（下水→入隊領走）"),
        )
        for st_key, st_label in stage_labels:
            ws_row = _as_dict(sb_waits.get(st_key)) or {}
            lines.append(
                f"| {st_label} | {_fmt_num(_get_num(ws_row, 'count'), 0)} | "
                f"{_fmt_num(_get_num(ws_row, 'avg'), 1)} | "
                f"{_fmt_num(_get_num(ws_row, 'p90'), 1)} | "
                f"{_fmt_num(_get_num(ws_row, 'max'), 0)} |"
            )
        lines.append("")

        by_tier_rows = _as_list(sb.get("by_tier"))
        if by_tier_rows:
            lines.extend(
                [
                    "### A2. 按造船廠等級產能坪效與毛利率",
                    "",
                    "| 等級 | 港數 | 上限(接單/船台) | 下單/完工/交船/退單 | 期末(待/籌/台/建/領) | 船台稼動率% | 滿單拒收 | 自給率% | 外包費(元) | 淨營收(元) | COGS(元) | 毛利率% | 單台年均毛利(元) |",
                    "|---|---:|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|",
                ]
            )
            for tr_row in by_tier_rows:
                sc = _as_dict(tr_row.get("end_status_counts")) or {}
                gm_p = _get_num(tr_row, "gross_margin_pct")
                ss_p = _get_num(tr_row, "local_self_sufficiency_pct")
                lines.append(
                    f"| {tr_row.get('tier', 'N/A')} | {_fmt_num(_get_num(tr_row, 'port_count'), 0)} | "
                    f"{_fmt_num(_get_num(tr_row, 'max_active_orders_per_port'), 0)}/{_fmt_num(_get_num(tr_row, 'slipways_per_port'), 0)} | "
                    f"{_fmt_num(_get_num(tr_row, 'orders_placed'), 0)}/{_fmt_num(_get_num(tr_row, 'orders_completed'), 0)}/{_fmt_num(_get_num(tr_row, 'orders_claimed'), 0)}/{_fmt_num(_get_num(tr_row, 'orders_cancelled'), 0)} | "
                    f"{int(sc.get('pending', 0))}/{int(sc.get('gathering', 0))}/{int(sc.get('waiting_slipway', 0))}/{int(sc.get('building', 0))}/{int(sc.get('ready_pickup', 0))} | "
                    f"{_fmt_num(_get_num(tr_row, 'slipway_utilization_pct'), 1)}% | "
                    f"{_fmt_num(_get_num(tr_row, 'slot_full_rejections'), 0)} | "
                    f"{f'{_fmt_num(ss_p, 1)}%' if ss_p is not None else 'N/A'} | "
                    f"{_fmt_num(_get_num(tr_row, 'ordnance_cost_whole'), 1)} | "
                    f"{_fmt_num(_get_num(tr_row, 'revenue_net_whole'), 1)} | "
                    f"{_fmt_num(_get_num(tr_row, 'cogs_whole'), 1)} | "
                    f"{f'{_fmt_num(gm_p, 1)}%' if gm_p is not None else 'N/A'} | "
                    f"{_fmt_num(_get_num(tr_row, 'annual_gross_profit_per_slipway_whole'), 1)} |"
                )
            lines.append("")

        by_port_rows = _as_list(sb.get("by_port"))
        if by_port_rows:
            lines.extend(
                [
                    "### A3. 全港造船廠產能坪效與財務明細",
                    "",
                    "| 港口 | 水深/規模 | 接單/船台 | 下單/完工/交船/退單 | 期末(待/籌/台/建/領) | 稼動率% | 拒收 | 自給率% | 外包費(元) | 淨營收(元) | COGS(元) | 毛利率% | 單台年均毛利(元) |",
                    "|---|---|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|",
                ]
            )
            for pr_row in by_port_rows:
                sc = _as_dict(pr_row.get("end_status_counts")) or {}
                gm_p = _get_num(pr_row, "gross_margin_pct")
                ss_p = _get_num(pr_row, "local_self_sufficiency_pct")
                lines.append(
                    f"| {pr_row.get('name_zh_tw', '')} ({pr_row.get('port_id', '')}) | "
                    f"{pr_row.get('harbor_depth', '')}/{pr_row.get('shipyard_tier', '')} | "
                    f"{_fmt_num(_get_num(pr_row, 'max_active_orders'), 0)}/{_fmt_num(_get_num(pr_row, 'slipways'), 0)} | "
                    f"{_fmt_num(_get_num(pr_row, 'orders_placed'), 0)}/{_fmt_num(_get_num(pr_row, 'orders_completed'), 0)}/{_fmt_num(_get_num(pr_row, 'orders_claimed'), 0)}/{_fmt_num(_get_num(pr_row, 'orders_cancelled'), 0)} | "
                    f"{int(sc.get('pending', 0))}/{int(sc.get('gathering', 0))}/{int(sc.get('waiting_slipway', 0))}/{int(sc.get('building', 0))}/{int(sc.get('ready_pickup', 0))} | "
                    f"{_fmt_num(_get_num(pr_row, 'slipway_utilization_pct'), 1)}% | "
                    f"{_fmt_num(_get_num(pr_row, 'slot_full_rejections'), 0)} | "
                    f"{f'{_fmt_num(ss_p, 1)}%' if ss_p is not None else 'N/A'} | "
                    f"{_fmt_num(_get_num(pr_row, 'ordnance_cost_whole'), 1)} | "
                    f"{_fmt_num(_get_num(pr_row, 'revenue_net_whole'), 1)} | "
                    f"{_fmt_num(_get_num(pr_row, 'cogs_whole'), 1)} | "
                    f"{f'{_fmt_num(gm_p, 1)}%' if gm_p is not None else 'N/A'} | "
                    f"{_fmt_num(_get_num(pr_row, 'annual_gross_profit_per_slipway_whole'), 1)} |"
                )
            lines.append("")

        mat_rows = _as_list(sb.get("materials_chain"))
        if mat_rows:
            lines.extend(
                [
                    "## 第八組 B — 造船建材全鏈路供需與「卡料元兇」歸因（L4C）",
                    "",
                    "| 貨物 | 全圖產出 | 非造船消耗 | 造船總需求(佔全需求%) | 本港直購 | 急單交貨 | 自給率% | 期末缺口 | 壓軸卡關(完工+尚缺) | 單材湊齊均/最長(天) | 產地工坊(開局→末/均檔%) | 產地緊缺0-1% / 爆倉4% |",
                    "|---|---:|---:|---|---:|---:|---:|---:|---|---|---|---|",
                ]
            )
            for mr in mat_rows:
                dem_s = _get_num(mr, "shipbuilding_demand_share_pct")
                ss_m = _get_num(mr, "local_self_sufficiency_pct")
                band_m = _get_num(mr, "origin_avg_capacity_band_pct")
                tight_m = _get_num(mr, "origin_tight_days_pct")
                glut_m = _get_num(mr, "origin_glut_days_pct")
                comp_bn = int(_get_num(mr, "completed_last_arrival_bottleneck_count") or 0)
                open_bn = int(_get_num(mr, "end_open_missing_count") or 0)
                lines.append(
                    f"| {mr.get('name_zh_tw', '')} (`{mr.get('good_id', '')}`) | "
                    f"{_fmt_num(_get_num(mr, 'produced_qty'), 1)} | "
                    f"{_fmt_num(_get_num(mr, 'non_shipbuilding_consumed_qty'), 1)} | "
                    f"{_fmt_num(_get_num(mr, 'shipbuilding_demanded_qty'), 1)} ({f'{_fmt_num(dem_s, 1)}%' if dem_s is not None else 'N/A'}) | "
                    f"{_fmt_num(_get_num(mr, 'shipbuilding_direct_buy_qty'), 1)} | "
                    f"{_fmt_num(_get_num(mr, 'shipbuilding_buy_order_qty'), 1)} | "
                    f"{f'{_fmt_num(ss_m, 1)}%' if ss_m is not None else 'N/A'} | "
                    f"{_fmt_num(_get_num(mr, 'end_unfulfilled_shortfall_qty'), 1)} | "
                    f"{comp_bn + open_bn} ({comp_bn}+{open_bn}) | "
                    f"{_fmt_num(_get_num(mr, 'gather_days_avg'), 1)} / {_fmt_num(_get_num(mr, 'gather_days_max'), 0)} | "
                    f"{_fmt_num(_get_num(mr, 'origin_workshops_start'), 0)}→{_fmt_num(_get_num(mr, 'origin_workshops_end'), 0)} ({f'{_fmt_num(band_m, 1)}%' if band_m is not None else 'N/A'}) | "
                    f"{f'{_fmt_num(tight_m, 1)}%' if tight_m is not None else 'N/A'} / {f'{_fmt_num(glut_m, 1)}%' if glut_m is not None else 'N/A'} |"
                )
            lines.append("")

        supply_ws = _as_list(sb.get("ship_supply_workshops"))
        if supply_ws:
            lines.extend(
                [
                    "## 第八組 C — 船供品工坊轉盈驗證與 D1 未擴建歸因（L4C）",
                    "",
                ]
            )
            for ss_item in supply_ws:
                lines.extend(
                    [
                        f"### {ss_item.get('name_zh_tw', '')} (`{ss_item.get('good_id', '')}` / `{ss_item.get('recipe_id', '')}`)",
                        "",
                        "| 產地港口／彙總 | 工坊(開局→期末) | 均產能檔位% | 內部移轉營收(元) | 內部原料成本(元) | 工資(元) | 純利(元) | 純利率% | D1 週檢未擴建原因分佈 |",
                        "|---|---:|---:|---:|---:|---:|---:|---:|---|",
                    ]
                )

                def _append_ws_supply_row(lbl: str, rdata: dict[str, Any]) -> None:
                    band_v = _get_num(rdata, "avg_capacity_band_pct")
                    nm_v = _get_num(rdata, "net_margin_pct")
                    skips_map = _as_dict(rdata.get("d1_skip_reasons")) or {}
                    skip_str = (
                        ", ".join(f"{k}:{v}" for k, v in sorted(skips_map.items()))
                        if skips_map
                        else "無"
                    )
                    lines.append(
                        f"| {lbl} | {_fmt_num(_get_num(rdata, 'workshops_start'), 0)}→{_fmt_num(_get_num(rdata, 'workshops_end'), 0)} | "
                        f"{f'{_fmt_num(band_v, 1)}%' if band_v is not None else 'N/A'} | "
                        f"{_fmt_num(_get_num(rdata, 'internal_output_value_whole'), 1)} | "
                        f"{_fmt_num(_get_num(rdata, 'internal_input_cost_whole'), 1)} | "
                        f"{_fmt_num(_get_num(rdata, 'wages_paid_whole'), 1)} | "
                        f"{_fmt_num(_get_num(rdata, 'net_profit_whole'), 1)} | "
                        f"{f'{_fmt_num(nm_v, 1)}%' if nm_v is not None else 'N/A'} | "
                        f"{skip_str} |"
                    )

                for p_row in _as_list(ss_item.get("by_origin_port")):
                    _append_ws_supply_row(
                        f"{p_row.get('name_zh_tw', '')} ({p_row.get('city_id', '')})",
                        p_row,
                    )
                wt = _as_dict(ss_item.get("world_total"))
                if wt is not None:
                    _append_ws_supply_row("**全海圖合計**", wt)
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

    if scorecard.timeline_columns and scorecard.timeline_rows:
        header_cols = " | ".join(scorecard.timeline_columns)
        align_cols = " | ".join("---:" for _ in scorecard.timeline_columns)
        lines.extend(
            [
                "---",
                "",
                "## 遊戲開局（第 0 天）vs 各年期演變總覽",
                "",
                f"| 指標名稱 | {header_cols} | 單位 |",
                f"|---|{align_cols}|---|",
            ]
        )
        for tr in scorecard.timeline_rows:
            d = int(tr["digits"])
            vals_str = " | ".join(_fmt_num(v, d) for v in tr["values"])
            lines.append(f"| {tr['label_zh']} | {vals_str} | {tr['unit']} |")
        lines.append("")

        if scorecard.city_timeline_rows:
            city_hdr = " | ".join(scorecard.timeline_columns)
            city_align = " | ".join("---:" for _ in scorecard.timeline_columns)
            lines.extend(
                [
                    "### 重點港口開局 vs 各年期人口與缺米演變",
                    "",
                    f"| 港口 | {city_hdr} |",
                    f"|---|{city_align}|",
                ]
            )
            for cr in scorecard.city_timeline_rows:
                cells_str = " | ".join(str(c) for c in cr["cells"])
                lines.append(f"| {cr['name_zh']} ({cr['port_id']}) | {cells_str} |")
            lines.append("")

    if scorecard.runtime_phase_rows:
        wall_s = scorecard.runtime_total_seconds or 0.0
        tracked_s = scorecard.runtime_tracked_seconds or 0.0
        unprof_s = max(0.0, wall_s - tracked_s)
        ms_day_s = (
            f"{scorecard.runtime_ms_per_day:,.2f} ms/天"
            if scorecard.runtime_ms_per_day is not None
            else "N/A"
        )
        summary_line = (
            f"- **模擬總耗時**：`{wall_s:,.3f}` 秒（日均 `{ms_day_s}`），"
            f"各階段追蹤合計 `{tracked_s:,.3f}` 秒"
        )
        if unprof_s > UNPROFILED_OVERHEAD_THRESHOLD_SEC:
            summary_line += f"（另有腳本／排程未納入分項計時差額 `{unprof_s:,.3f}` 秒）"

        int_hdr = (
            " | ".join(scorecard.runtime_interval_columns)
            if scorecard.runtime_interval_columns
            else ""
        )
        int_align = (
            " | ".join("---:" for _ in scorecard.runtime_interval_columns)
            if scorecard.runtime_interval_columns
            else ""
        )
        hdr_row = "| 排名 | 運行環節 | 階段鍵 | 耗時(秒) | 日均(ms/天) | 佔比(%) | 累計佔比(%) |"
        align_row = "|---:|---|---|---:|---:|---:|---:|"
        if int_hdr:
            hdr_row = f"{hdr_row} {int_hdr} |"
            align_row = f"{align_row} {int_align} |"

        lines.extend(
            [
                "---",
                "",
                "## 整體遊戲運行時間分佈（CPU 耗時熱點排序）",
                "",
                summary_line,
                "",
                hdr_row,
                align_row,
            ]
        )
        for rr in scorecard.runtime_phase_rows:
            base_row = (
                f"| {rr['rank']} | {rr['label_zh']} | `{rr['phase']}` | "
                f"{_fmt_num(rr['seconds'], ROUND_THREE_DIGITS)} | "
                f"{_fmt_num(rr['ms_per_day'], ROUND_TWO_DIGITS)} | "
                f"{_fmt_num(rr['pct_of_tracked'], ROUND_TWO_DIGITS)}% | "
                f"{_fmt_num(rr['cumulative_pct'], ROUND_TWO_DIGITS)}% |"
            )
            if int_hdr:
                iv_cells = " | ".join(
                    _fmt_num(iv, ROUND_TWO_DIGITS)
                    for iv in rr["interval_ms_per_day"]
                )
                base_row = f"{base_row} {iv_cells} |"
            lines.append(base_row)
        lines.append("")

    # Stage 1 (G9A): 通商圈港政、官府採辦與軍械鏈摘要
    s1_tel = scorecard.stage1_telemetry
    if s1_tel is not None:
        pg_t = _as_dict(s1_tel.get("polity_governance")) or {}
        op_t = _as_dict(s1_tel.get("official_procurement")) or {}
        ord_t = _as_dict(s1_tel.get("ordnance_health")) or {}
        lines.extend(
            [
                "",
                "## Stage 1（G9A）：五大通商圈港政、官府採辦與軍械鏈摘要",
                "",
                f"- **港政與商首**：通商圈 `{pg_t.get('circle_count', 0)}` 個、在任商首 `{pg_t.get('governors_appointed_count', 0)}` 港、累計評定 `{pg_t.get('review_count', 0)}` 次、進行中港務工程 `{len(pg_t.get('active_port_projects', []) or [])}` 項、竣工 `{pg_t.get('completed_port_projects_count', 0)}` 項",
                f"- **散商商引階梯（trader×circle 分佈）**：`{pg_t.get('trader_tier_distribution', {})}`｜最高階分佈：`{pg_t.get('trader_max_tier_distribution', {})}`",
                f"- **官府採辦**：上貢 `{op_t.get('tribute_count', 0)}` 筆合計 `{_fmt_num(op_t.get('tribute_total_whole'), 2)}` 兩、發單 `{op_t.get('issued_order_count', 0)}` 張、交貨金額 `{_fmt_num(op_t.get('delivered_cash_whole'), 2)}` 兩、逾期撤單 `{op_t.get('expired_order_count', 0)}` 張",
                f"- **五大 GOV 錢包餘額**：`{op_t.get('gov_balances_whole', {})}`｜凍結保留：`{op_t.get('gov_reserved_whole', {})}`",
                f"- **軍械鏈（weapons / cannons）**：`{ord_t}`",
                "",
            ]
        )

    # Stage 2 (G9B): 並行海戰、海寇生態與酒館軍械摘要
    s2_tel = scorecard.stage2_telemetry
    if s2_tel is not None:
        tv_t = _as_dict(s2_tel.get("tavern")) or {}
        nc_t = _as_dict(s2_tel.get("naval_combat")) or {}
        pd_t = _as_dict(s2_tel.get("pirate_director")) or {}
        lines.extend(
            [
                "",
                "## Stage 2（G9B）：並行海戰、海寇生態與酒館軍械摘要",
                "",
                f"- **海寇生態**：活躍股數 `{pd_t.get('active_bands', 0)}/{pd_t.get('total_bands', 0)}`、威懾退避 `{pd_t.get('deterred_count', 0)}` 次、觸發遭遇 `{pd_t.get('encounters_triggered', 0)}` 場",
                f"- **海戰統計**：開戰 `{nc_t.get('total_battles_started', 0)}` 場、結算 `{nc_t.get('total_battles_resolved', 0)}` 場、結果分佈 `{nc_t.get('total_battles_by_outcome', {})}`",
                f"- **戰果與賞罰**：生擒海寇艦 `{nc_t.get('total_pirate_ships_captured', 0)}` 艘、擊潰 `{nc_t.get('total_pirate_ships_defeated', 0)}` 艘、商船戰沉 `{nc_t.get('total_merchant_ships_sunk', 0)}` 艘、賞銀 `{nc_t.get('total_bounty_paid_raw', 0)}` raw、買路銀 `{nc_t.get('total_ransom_cash_raw', 0)}` raw",
                f"- **酒館與軍械**：募兵 `{tv_t.get('total_crew_recruited', 0)}` 人、安家銀 `{tv_t.get('total_recruit_cash_raw', 0)}` raw、配發武器 `{_fmt_num(s2_tel.get('armory_equipped_weapons_whole'), 2)}` 件、戰損沉貨 `{s2_tel.get('combat_lost_or_sunk_by_good_whole', {})}`",
                "",
            ]
        )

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
    parser.add_argument("--long-horizon-json", type=Path, default=None)
    parser.add_argument("--compare-baseline-json", type=Path, default=None)
    parser.add_argument("--compare-diag-json", type=Path, default=None)
    parser.add_argument("--compare-long-horizon-json", type=Path, default=None)
    parser.add_argument("--out-md", type=Path, default=None)
    parser.add_argument("--out-json", type=Path, default=None)
    return parser


def main() -> int:
    args = _build_arg_parser().parse_args()
    if (
        args.baseline_json is None
        and args.diag_json is None
        and args.long_horizon_json is None
    ):
        raise SystemExit(
            "請至少提供 --baseline-json、--diag-json 或 --long-horizon-json 之一"
        )

    cur_base = _load_optional_json(args.baseline_json)
    cur_diag = _load_optional_json(args.diag_json)
    cur_lh = _load_optional_json(args.long_horizon_json)
    cmp_base = _load_optional_json(args.compare_baseline_json)
    cmp_diag = _load_optional_json(args.compare_diag_json)
    cmp_lh = _load_optional_json(args.compare_long_horizon_json)

    scorecard = extract_scorecard(
        baseline_json=cur_base,
        diag_json=cur_diag,
        compare_baseline_json=cmp_base,
        compare_diag_json=cmp_diag,
        long_horizon_json=cur_lh,
        compare_long_horizon_json=cmp_lh,
    )
    has_compare = (
        cmp_base is not None or cmp_diag is not None or cmp_lh is not None
    )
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
