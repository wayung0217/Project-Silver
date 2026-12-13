"""《白銀世紀》L3B 多種子・跨年期（1 年／3 年／5 年）對照彙整報表腳本。

讀取各隨機種子產出之 `l3b_seed_*.json`，按隨機種子與里程碑天數（預設第 360 / 1,080 / 1,800 天）
彙整產出跨場對照總表與《economy_v9.md》§10 四大驗收指標檢核報告（JSON ＋ 淺白繁體中文 Markdown）。
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

# 集中定義格式與自動警示門檻常數（零 magic number）
SEED_FILE_GLOB = "l3b_seed_*.json"
PERCENT_MULTIPLIER = 100
MONEY_ROUND_DIGITS = 2
PRICE_ROUND_DIGITS = 2
QTY_ROUND_DIGITS = 2
RATIO_ROUND_DIGITS = 2
PCT_ROUND_DIGITS = 1
TIME_ROUND_DIGITS = 3
MS_PER_SECOND = 1000
FAMINE_WARNING_DAYS = 30
FOCUS_CITY_IDS: tuple[str, ...] = (
    "guangzhou",
    "yuegang",
    "nagasaki",
    "batavia",
    "ningbo",
    "sakai",
)
MATERIAL_AND_STAPLE_GOODS: tuple[str, ...] = (
    "rice",
    "salt",
    "timber",
    "bricks",
    "tools",
)
PHASE_TIMING_LABELS: dict[str, str] = {
    "tick_voyage": "每小時：海上航行推進與抵港",
    "tick_hull_wear_and_repair": "每小時：靠港船體自然損耗與船塢維修檢查",
    "tick_harbor_lighterage": "每小時：靠港淺水港駁船轉運結算",
    "accounting_pnl_aggregation": "會計引擎：O(1) 損益與毛利／純利歸集",
    "tick_port_scan_overhead": "每小時：港口與在港船隊排隊掃描",
    "tick_port_player_auto": "每小時：玩家自動航線",
    "tick_trader_arrival_sell": "每小時：散商靠港賣貨／斬倉／加掛新船",
    "tick_trader_intel_fetch": "每小時：散商拉取市場情報（16城快照）",
    "tick_broker_intel_sync": "每小時：牙行情報靠港／出航雙向同步",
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


def _range_int_str(values: list[int]) -> str:
    if not values:
        return "0"
    lo = min(values)
    hi = max(values)
    return f"{lo}" if lo == hi else f"{lo}～{hi}"


def _range_float_str(values: list[float], *, digits: int = 1, signed: bool = False) -> str:
    if not values:
        return "0"
    lo = min(values)
    hi = max(values)
    fmt = f"{{:+,.{digits}f}}" if signed else f"{{:,.{digits}f}}"
    s_lo = fmt.format(lo)
    s_hi = fmt.format(hi)
    return s_lo if s_lo == s_hi else f"{s_lo}～{s_hi}"


def _milestone_by_day(report: dict[str, Any]) -> dict[int, dict[str, Any]]:
    return {int(m["day"]): m for m in report.get("milestones", [])}


def summarize_long_horizon_reports(
    reports: list[dict[str, Any]],
    *,
    actions_run_url: str = "",
) -> tuple[dict[str, Any], str]:
    """彙整多顆隨機種子的長期體檢 JSON，回傳 `(summary_dict, markdown_text)`。"""
    if not reports:
        raise ValueError("reports must contain at least one seed report")

    ordered = sorted(reports, key=lambda r: int(r["seed"]))
    seeds = [int(r["seed"]) for r in ordered]
    common_days: list[int] = sorted(
        {int(m["day"]) for rep in ordered for m in rep.get("milestones", [])}
    )
    resolved_actions_url = actions_run_url or next(
        (str(r.get("actions_run_url", "")) for r in ordered if r.get("actions_run_url")),
        "",
    )

    milestone_maps = [_milestone_by_day(r) for r in ordered]
    first_rep = ordered[0]
    days_total = int(first_rep["days"])

    # 自動異常警訊掃描
    anomaly_flags: list[str] = []
    criterion_1_red_lines = True
    criterion_3_no_ping_pong = True
    criterion_4_no_stuck = True

    for rep in ordered:
        seed = int(rep["seed"])
        if not bool(rep.get("all_red_lines_passed", False)):
            criterion_1_red_lines = False
            anomaly_flags.append(f"[紅線失敗] Seed {seed} 存在紅線守恆／編制／對帳／僵屍船異常")

        for m in rep.get("milestones", []):
            day_val = int(m["day"])
            d1 = m["d1_telemetry"]
            cb = m["construction_and_buy_orders"]
            rl = m["red_lines"]
            for zd in rl.get("zombie_fleets_details", []):
                anomaly_flags.append(
                    f"[僵屍船明細] Seed {seed} 第 {day_val} 天：{zd.get('fleet_id')} "
                    f"({zd.get('status')} {zd.get('current_port_id')}→{zd.get('destination_port_id')}, "
                    f"{zd.get('good_id')}={zd.get('qty')}, 持有 {zd.get('age_days')} 天 / {zd.get('hops_held')} 跳, "
                    f"強制清倉={zd.get('is_forced_liquidation_relocation')})"
                )
            pp = int(d1.get("ping_pong_events", 0))
            if pp > 0:
                criterion_3_no_ping_pong = False
                anomaly_flags.append(
                    f"[乒乓警訊] Seed {seed} 第 {day_val} 天累計發生 {pp} 次工坊乒乓封存重啟"
                )
            stuck = int(cb.get("stuck_sites_count", 0))
            if stuck > 0:
                criterion_4_no_stuck = False
                anomaly_flags.append(
                    f"[卡單警訊] Seed {seed} 第 {day_val} 天存在 {stuck} 座等料超過 180 天之在建工地"
                )
            rep_diff = int(rl.get("ship_repair_dockyard_wallet_diff_raw", 0))
            if rep_diff != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[修船對帳異常] Seed {seed} 第 {day_val} 天船塢修船支出與獨立錢包誤差 {rep_diff} raw"
                )
            illegal_rep_dep = int(rl.get("illegal_damaged_or_repairing_departure_count", 0))
            if illegal_rep_dep != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[違規出航] Seed {seed} 第 {day_val} 天發生 {illegal_rep_dep} 次紅線危船或未完修出航"
                )
            acc_cash_diff = int(rl.get("accounting_cash_reconcile_max_diff_raw", 0))
            if acc_cash_diff != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[會計對帳異常] Seed {seed} 第 {day_val} 天現金對帳最大誤差 {acc_cash_diff} raw"
                )
            fleet_pnl_diff = int(rl.get("fleet_to_trader_pnl_max_diff_raw", 0))
            if fleet_pnl_diff != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[船隊歸屬異常] Seed {seed} 第 {day_val} 天現役＋結清桶 vs 總帳誤差 {fleet_pnl_diff} raw"
                )
            light_diff = int(rl.get("lighterage_fee_reconcile_diff_raw", 0))
            if light_diff != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[駁船對帳異常] Seed {seed} 第 {day_val} 天駁船費與專戶誤差 {light_diff} raw"
                )
            non_trade_buy = int(rl.get("non_trade_ship_ai_purchase_count", 0))
            if non_trade_buy != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[AI誤購非商船] Seed {seed} 第 {day_val} 天檢出 {non_trade_buy} 次非商船購買"
                )
            sb_goods_diff = int(rl.get("shipbuilding_goods_conservation_max_diff_raw", 0))
            if sb_goods_diff != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[造船貨物守恆異常] Seed {seed} 第 {day_val} 天造船消耗貨物守恆誤差 {sb_goods_diff} raw"
                )
            sb_cash_diff = int(rl.get("shipbuilding_cash_reconcile_diff_raw", 0))
            if sb_cash_diff != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[造船對帳異常] Seed {seed} 第 {day_val} 天造船雙向船塢／退單對帳誤差 {sb_cash_diff} raw"
                )
            sb_illegal = int(rl.get("illegal_shipbuilding_violation_count", 0))
            if sb_illegal != 0:
                criterion_1_red_lines = False
                anomaly_flags.append(
                    f"[違規造船／交船] Seed {seed} 第 {day_val} 天發生 {sb_illegal} 次違規跨港交船或淺港造深船"
                )

    final_day = common_days[-1]
    final_city_ids = [
        str(c["city_id"]) for c in milestone_maps[0][final_day]["cities"]
    ]
    final_good_ids = [
        str(g["good_id"]) for g in milestone_maps[0][final_day]["goods"]
    ]

    for idx, rep in enumerate(ordered):
        seed = int(rep["seed"])
        fm = milestone_maps[idx][final_day]
        for c in fm["cities"]:
            r_short = int(c["rice_shortage_days"])
            if r_short > FAMINE_WARNING_DAYS:
                anomaly_flags.append(
                    f"[缺米警訊] Seed {seed} 期末第 {final_day} 天：{c['name_zh_tw']}({c['city_id']}) 累計缺米 {r_short} 天"
                )
        for tr in fm["traders"]["records"]:
            if float(tr["net_profit_whole"]) < 0.0:
                anomaly_flags.append(
                    f"[商隊虧損] Seed {seed} 期末第 {final_day} 天：{tr['trader_id']} 淨損益 {tr['net_profit_whole']:+,.1f} 元"
                )

    criterion_2_growth = True
    for idx in range(len(ordered)):
        fm = milestone_maps[idx][final_day]
        d1 = fm["d1_telemetry"]
        if int(d1["housing_started_total"]) == 0 or int(d1["workshop_started_total"]) == 0:
            criterion_2_growth = False

    per_seed_summary_rows: list[dict[str, Any]] = []
    perf_by_milestone: list[dict[str, Any]] = []
    for d in common_days:
        m_elapsed = [float(mmap[d].get("elapsed_seconds", 0.0)) for mmap in milestone_maps if d in mmap]
        m_ms_day = [
            float(
                mmap[d].get(
                    "ms_per_day",
                    (float(mmap[d].get("elapsed_seconds", 0.0)) * float(MS_PER_SECOND)) / float(d)
                    if d > 0
                    else 0.0,
                )
            )
            for mmap in milestone_maps
            if d in mmap
        ]
        m_int_days = [int(mmap[d].get("interval_days", d)) for mmap in milestone_maps if d in mmap]
        m_int_sec = [
            float(mmap[d].get("interval_elapsed_seconds", mmap[d].get("elapsed_seconds", 0.0)))
            for mmap in milestone_maps
            if d in mmap
        ]
        m_int_ms_day = [
            float(mmap[d].get("interval_ms_per_day", 0.0)) for mmap in milestone_maps if d in mmap
        ]
        m_d1_ms_day = [
            float(mmap[d].get("d1_ms_per_day", 0.0)) for mmap in milestone_maps if d in mmap
        ]
        m_int_d1_ms_day = [
            float(mmap[d].get("interval_d1_ms_per_day", 0.0)) for mmap in milestone_maps if d in mmap
        ]
        m_d1_pct = [
            float(mmap[d].get("d1_pct_of_total_runtime", 0.0)) for mmap in milestone_maps if d in mmap
        ]
        m_int_d1_pct = [
            float(mmap[d].get("interval_d1_pct_of_runtime", 0.0)) for mmap in milestone_maps if d in mmap
        ]
        m_peak_mb = [float(mmap[d].get("peak_memory_mb", 0.0)) for mmap in milestone_maps if d in mmap]
        perf_by_milestone.append(
            {
                "day": d,
                "interval_days": m_int_days[0] if m_int_days else d,
                "elapsed_seconds_range": [min(m_elapsed), max(m_elapsed)] if m_elapsed else [0.0, 0.0],
                "ms_per_day_range": [min(m_ms_day), max(m_ms_day)] if m_ms_day else [0.0, 0.0],
                "interval_elapsed_seconds_range": [min(m_int_sec), max(m_int_sec)] if m_int_sec else [0.0, 0.0],
                "interval_ms_per_day_range": [min(m_int_ms_day), max(m_int_ms_day)] if m_int_ms_day else [0.0, 0.0],
                "d1_ms_per_day_range": [min(m_d1_ms_day), max(m_d1_ms_day)] if m_d1_ms_day else [0.0, 0.0],
                "interval_d1_ms_per_day_range": [min(m_int_d1_ms_day), max(m_int_d1_ms_day)] if m_int_d1_ms_day else [0.0, 0.0],
                "d1_pct_of_total_runtime_range": [min(m_d1_pct), max(m_d1_pct)] if m_d1_pct else [0.0, 0.0],
                "interval_d1_pct_of_runtime_range": [min(m_int_d1_pct), max(m_int_d1_pct)] if m_int_d1_pct else [0.0, 0.0],
                "peak_memory_mb_range": [min(m_peak_mb), max(m_peak_mb)] if m_peak_mb else [0.0, 0.0],
            }
        )

    tot_elapsed_all: list[float] = []
    tot_ms_day_all: list[float] = []
    tot_d1_elapsed_all: list[float] = []
    tot_d1_ms_day_all: list[float] = []
    tot_d1_pct_all: list[float] = []
    tot_peak_mb_all: list[float] = []
    for i, rep in enumerate(ordered):
        rep_days = int(rep["days"])
        rep_elapsed = float(rep.get("elapsed_seconds", 0.0))
        rep_ms_day = float(
            rep.get(
                "ms_per_day",
                round((rep_elapsed * float(MS_PER_SECOND)) / float(rep_days), TIME_ROUND_DIGITS)
                if rep_days > 0
                else 0.0,
            )
        )
        rep_d1_elapsed = float(rep.get("d1_elapsed_seconds", 0.0))
        rep_d1_ms_day = float(
            rep.get(
                "d1_ms_per_day",
                round((rep_d1_elapsed * float(MS_PER_SECOND)) / float(rep_days), TIME_ROUND_DIGITS)
                if rep_days > 0
                else 0.0,
            )
        )
        rep_d1_pct = float(
            rep.get(
                "d1_pct_of_total_runtime",
                round((rep_d1_elapsed * float(PERCENT_MULTIPLIER)) / rep_elapsed, PCT_ROUND_DIGITS)
                if rep_elapsed > 0
                else 0.0,
            )
        )
        rep_peak_mb = float(rep.get("peak_memory_mb", 0.0))
        tot_elapsed_all.append(rep_elapsed)
        tot_ms_day_all.append(rep_ms_day)
        tot_d1_elapsed_all.append(rep_d1_elapsed)
        tot_d1_ms_day_all.append(rep_d1_ms_day)
        tot_d1_pct_all.append(rep_d1_pct)
        tot_peak_mb_all.append(rep_peak_mb)
        per_seed_summary_rows.append(
            {
                "seed": int(rep["seed"]),
                "all_red_lines_passed": bool(rep["all_red_lines_passed"]),
                "elapsed_seconds": rep_elapsed,
                "ms_per_day": rep_ms_day,
                "d1_elapsed_seconds": rep_d1_elapsed,
                "d1_ms_per_day": rep_d1_ms_day,
                "d1_pct_of_total_runtime": rep_d1_pct,
                "peak_memory_mb": rep_peak_mb,
                "city_phases": rep["city_phases"],
                "final_day": final_day,
                "final_total_pop": sum(
                    int(c["pop_now"]) for c in milestone_maps[i][final_day]["cities"]
                ),
                "final_total_beds": sum(
                    int(c["total_beds"]) for c in milestone_maps[i][final_day]["cities"]
                ),
                "final_d1": milestone_maps[i][final_day]["d1_telemetry"],
                "final_traders": milestone_maps[i][final_day]["traders"]["summary"],
            }
        )

    shipping_by_milestone: list[dict[str, Any]] = []
    for d in common_days:
        sc_list = [
            mmap[d]["shipping_capacity"]
            for mmap in milestone_maps
            if d in mmap and isinstance(mmap[d].get("shipping_capacity"), dict)
        ]
        if not sc_list:
            continue
        rice_logs = [sc.get("rice_logistics", {}) for sc in sc_list]
        shipping_by_milestone.append(
            {
                "day": d,
                "fleet_count": int(sc_list[0]["fleet_count"]),
                "current_total_ships_range": [
                    min(int(sc.get("current_total_ships", sc["fleet_count"])) for sc in sc_list),
                    max(int(sc.get("current_total_ships", sc["fleet_count"])) for sc in sc_list),
                ],
                "ships_added_total_range": [
                    min(int(sc.get("ships_added_total", 0)) for sc in sc_list),
                    max(int(sc.get("ships_added_total", 0)) for sc in sc_list),
                ],
                "total_cargo_capacity_space": float(sc_list[0]["total_cargo_capacity_space"]),
                "total_cargo_capacity_space_range": [
                    min(float(sc["total_cargo_capacity_space"]) for sc in sc_list),
                    max(float(sc["total_cargo_capacity_space"]) for sc in sc_list),
                ],
                "total_departures_range": [
                    min(int(sc["total_departures"]) for sc in sc_list),
                    max(int(sc["total_departures"]) for sc in sc_list),
                ],
                "trade_dispatches_range": [
                    min(int(sc["trade_dispatches"]) for sc in sc_list),
                    max(int(sc["trade_dispatches"]) for sc in sc_list),
                ],
                "empty_dispatch_ratio_pct_range": [
                    min(float(sc["empty_dispatch_ratio_pct"]) for sc in sc_list),
                    max(float(sc["empty_dispatch_ratio_pct"]) for sc in sc_list),
                ],
                "avg_all_load_ratio_pct_range": [
                    min(float(sc["avg_all_load_ratio_pct"]) for sc in sc_list),
                    max(float(sc["avg_all_load_ratio_pct"]) for sc in sc_list),
                ],
                "avg_trade_load_ratio_pct_range": [
                    min(float(sc["avg_trade_load_ratio_pct"]) for sc in sc_list),
                    max(float(sc["avg_trade_load_ratio_pct"]) for sc in sc_list),
                ],
                "avg_trade_cargo_space_range": [
                    min(float(sc["avg_trade_cargo_space"]) for sc in sc_list),
                    max(float(sc["avg_trade_cargo_space"]) for sc in sc_list),
                ],
                "avg_daily_shipped_space_range": [
                    min(float(sc["avg_daily_shipped_space"]) for sc in sc_list),
                    max(float(sc["avg_daily_shipped_space"]) for sc in sc_list),
                ],
                "avg_daily_produced_space_range": [
                    min(float(sc["avg_daily_produced_space"]) for sc in sc_list),
                    max(float(sc["avg_daily_produced_space"]) for sc in sc_list),
                ],
                "shipped_vs_produced_space_pct_range": [
                    min(float(sc["shipped_vs_produced_space_pct"]) for sc in sc_list),
                    max(float(sc["shipped_vs_produced_space_pct"]) for sc in sc_list),
                ],
                "sailing_time_share_pct_range": [
                    min(float(sc["sailing_time_share_pct"]) for sc in sc_list),
                    max(float(sc["sailing_time_share_pct"]) for sc in sc_list),
                ],
                "port_stay_time_share_pct_range": [
                    min(float(sc["port_stay_time_share_pct"]) for sc in sc_list),
                    max(float(sc["port_stay_time_share_pct"]) for sc in sc_list),
                ],
                "idle_time_share_pct_range": [
                    min(float(sc["idle_time_share_pct"]) for sc in sc_list),
                    max(float(sc["idle_time_share_pct"]) for sc in sc_list),
                ],
                "rice_shipped_total_qty_range": [
                    min(float(rl.get("rice_shipped_total_qty", 0.0)) for rl in rice_logs),
                    max(float(rl.get("rice_shipped_total_qty", 0.0)) for rl in rice_logs),
                ],
                "avg_daily_rice_shipped_qty_range": [
                    min(float(rl.get("avg_daily_rice_shipped_qty", 0.0)) for rl in rice_logs),
                    max(float(rl.get("avg_daily_rice_shipped_qty", 0.0)) for rl in rice_logs),
                ],
                "rice_share_of_shipped_space_pct_range": [
                    min(float(rl.get("rice_share_of_shipped_space_pct", 0.0)) for rl in rice_logs),
                    max(float(rl.get("rice_share_of_shipped_space_pct", 0.0)) for rl in rice_logs),
                ],
                "rice_shipped_vs_non_origin_demand_pct_range": [
                    min(
                        float(rl.get("rice_shipped_vs_non_origin_demand_pct", 0.0))
                        for rl in rice_logs
                    ),
                    max(
                        float(rl.get("rice_shipped_vs_non_origin_demand_pct", 0.0))
                        for rl in rice_logs
                    ),
                ],
                "rice_shipped_vs_origin_surplus_pct_range": [
                    min(
                        float(rl.get("rice_shipped_vs_origin_surplus_pct", 0.0))
                        for rl in rice_logs
                    ),
                    max(
                        float(rl.get("rice_shipped_vs_origin_surplus_pct", 0.0))
                        for rl in rice_logs
                    ),
                ],
            }
        )

    sc_per_seed_final: list[dict[str, Any]] = []
    for i, rep in enumerate(ordered):
        sc_fin = milestone_maps[i][final_day].get("shipping_capacity")
        if isinstance(sc_fin, dict):
            sc_per_seed_final.append({"seed": int(rep["seed"]), **sc_fin})

    sc_final_by_ship_type: list[dict[str, Any]] = []
    if sc_per_seed_final:
        st_ids = [str(row["ship_type_id"]) for row in sc_per_seed_final[0].get("by_ship_type", [])]
        for st_id in st_ids:
            st_rows = [
                next(r for r in sc["by_ship_type"] if r["ship_type_id"] == st_id)
                for sc in sc_per_seed_final
                if any(r["ship_type_id"] == st_id for r in sc.get("by_ship_type", []))
            ]
            if not st_rows:
                continue
            sc_final_by_ship_type.append(
                {
                    "ship_type_id": st_id,
                    "name_zh_tw": str(st_rows[0]["name_zh_tw"]),
                    "fleet_count": int(st_rows[0]["fleet_count"]),
                    "ship_count_range": [
                        min(int(r.get("ship_count", r["fleet_count"])) for r in st_rows),
                        max(int(r.get("ship_count", r["fleet_count"])) for r in st_rows),
                    ],
                    "ships_added_range": [
                        min(int(r.get("ships_added", 0)) for r in st_rows),
                        max(int(r.get("ships_added", 0)) for r in st_rows),
                    ],
                    "cargo_capacity_total": float(st_rows[0]["cargo_capacity_total"]),
                    "cargo_capacity_total_range": [
                        min(float(r["cargo_capacity_total"]) for r in st_rows),
                        max(float(r["cargo_capacity_total"]) for r in st_rows),
                    ],
                    "total_departures_range": [
                        min(int(r["total_departures"]) for r in st_rows),
                        max(int(r["total_departures"]) for r in st_rows),
                    ],
                    "trade_dispatches_range": [
                        min(int(r["trade_dispatches"]) for r in st_rows),
                        max(int(r["trade_dispatches"]) for r in st_rows),
                    ],
                    "empty_dispatch_ratio_pct_range": [
                        min(float(r["empty_dispatch_ratio_pct"]) for r in st_rows),
                        max(float(r["empty_dispatch_ratio_pct"]) for r in st_rows),
                    ],
                    "avg_trade_load_ratio_pct_range": [
                        min(float(r["avg_trade_load_ratio_pct"]) for r in st_rows),
                        max(float(r["avg_trade_load_ratio_pct"]) for r in st_rows),
                    ],
                    "avg_trade_cargo_space_range": [
                        min(float(r["avg_trade_cargo_space"]) for r in st_rows),
                        max(float(r["avg_trade_cargo_space"]) for r in st_rows),
                    ],
                    "total_shipped_space_range": [
                        min(float(r["total_shipped_space"]) for r in st_rows),
                        max(float(r["total_shipped_space"]) for r in st_rows),
                    ],
                    "avg_daily_shipped_space_range": [
                        min(float(r["avg_daily_shipped_space"]) for r in st_rows),
                        max(float(r["avg_daily_shipped_space"]) for r in st_rows),
                    ],
                    "sailing_time_share_pct_range": [
                        min(float(r["sailing_time_share_pct"]) for r in st_rows),
                        max(float(r["sailing_time_share_pct"]) for r in st_rows),
                    ],
                    "port_stay_time_share_pct_range": [
                        min(float(r["port_stay_time_share_pct"]) for r in st_rows),
                        max(float(r["port_stay_time_share_pct"]) for r in st_rows),
                    ],
                    "idle_time_share_pct_range": [
                        min(float(r["idle_time_share_pct"]) for r in st_rows),
                        max(float(r["idle_time_share_pct"]) for r in st_rows),
                    ],
                    "rice_shipped_qty_range": [
                        min(float(r["rice_shipped_qty"]) for r in st_rows),
                        max(float(r["rice_shipped_qty"]) for r in st_rows),
                    ],
                    "ship_days_range": [
                        min(int(r.get("ship_days", 0)) for r in st_rows),
                        max(int(r.get("ship_days", 0)) for r in st_rows),
                    ],
                    "expected_trade_profit_whole_range": [
                        min(float(r.get("expected_trade_profit_whole", 0.0)) for r in st_rows),
                        max(float(r.get("expected_trade_profit_whole", 0.0)) for r in st_rows),
                    ],
                    "expected_profit_per_ship_day_range": [
                        min(float(r.get("expected_profit_per_ship_day", 0.0)) for r in st_rows),
                        max(float(r.get("expected_profit_per_ship_day", 0.0)) for r in st_rows),
                    ],
                    "shipped_space_per_ship_day_range": [
                        min(float(r.get("shipped_space_per_ship_day", 0.0)) for r in st_rows),
                        max(float(r.get("shipped_space_per_ship_day", 0.0)) for r in st_rows),
                    ],
                }
            )

    l4a_per_seed_final: list[dict[str, Any]] = []
    for i, rep in enumerate(ordered):
        l4a_fin = milestone_maps[i][final_day].get("l4a_telemetry")
        if isinstance(l4a_fin, dict):
            l4a_per_seed_final.append({"seed": int(rep["seed"]), **l4a_fin})

    l4a_summary: dict[str, Any] = {}
    if l4a_per_seed_final:
        bih_rows = [r.get("broker_intel_health", {}) for r in l4a_per_seed_final]
        ht_rows = [r.get("herding_and_tools", {}) for r in l4a_per_seed_final]
        slb_rows = [r.get("stop_loss_breakdown", {}) for r in l4a_per_seed_final]
        tp_rows = [r.get("trader_profitability", {}) for r in l4a_per_seed_final]

        focus_ids = sorted(
            {
                str(cid)
                for b in bih_rows
                for cid in (b.get("focus_ports") or {}).keys()
            }
        )
        focus_ports_summary: dict[str, dict[str, Any]] = {}
        for cid in focus_ids:
            fp_items = [
                (b.get("focus_ports") or {}).get(cid, {})
                for b in bih_rows
                if cid in (b.get("focus_ports") or {})
            ]
            if fp_items:
                focus_ports_summary[cid] = {
                    "avg_external_age_days_range": [
                        min(float(p.get("avg_external_age_days", 0.0)) for p in fp_items),
                        max(float(p.get("avg_external_age_days", 0.0)) for p in fp_items),
                    ],
                    "max_external_age_days_range": [
                        min(float(p.get("max_external_age_days", 0.0)) for p in fp_items),
                        max(float(p.get("max_external_age_days", 0.0)) for p in fp_items),
                    ],
                }

        l4a_summary = {
            "per_seed_final": l4a_per_seed_final,
            "broker_intel_health": {
                "enabled": any(bool(b.get("enabled", False)) for b in bih_rows),
                "coverage_pct_range": [
                    min(float(b.get("coverage_pct", 0.0)) for b in bih_rows),
                    max(float(b.get("coverage_pct", 0.0)) for b in bih_rows),
                ],
                "avg_external_age_days_range": [
                    min(float(b.get("avg_external_age_days", 0.0)) for b in bih_rows),
                    max(float(b.get("avg_external_age_days", 0.0)) for b in bih_rows),
                ],
                "max_external_age_days_range": [
                    min(float(b.get("max_external_age_days", 0.0)) for b in bih_rows),
                    max(float(b.get("max_external_age_days", 0.0)) for b in bih_rows),
                ],
                "peak_avg_external_age_days_range": [
                    min(float(b.get("peak_avg_external_age_days", 0.0)) for b in bih_rows),
                    max(float(b.get("peak_avg_external_age_days", 0.0)) for b in bih_rows),
                ],
                "peak_max_external_age_days_range": [
                    min(float(b.get("peak_max_external_age_days", 0.0)) for b in bih_rows),
                    max(float(b.get("peak_max_external_age_days", 0.0)) for b in bih_rows),
                ],
                "arrival_sync_count_range": [
                    min(int(b.get("arrival_sync_count", 0)) for b in bih_rows),
                    max(int(b.get("arrival_sync_count", 0)) for b in bih_rows),
                ],
                "departure_sync_count_range": [
                    min(int(b.get("departure_sync_count", 0)) for b in bih_rows),
                    max(int(b.get("departure_sync_count", 0)) for b in bih_rows),
                ],
                "mailbag_deliveries_range": [
                    min(int(b.get("mailbag_deliveries", 0)) for b in bih_rows),
                    max(int(b.get("mailbag_deliveries", 0)) for b in bih_rows),
                ],
                "focus_ports": focus_ports_summary,
            },
            "herding_and_tools": {
                "clustering_3plus_pct_range": [
                    min(float(h.get("clustering_3plus_pct", 0.0)) for h in ht_rows),
                    max(float(h.get("clustering_3plus_pct", 0.0)) for h in ht_rows),
                ],
                "max_other_fleets_same_dest_range": [
                    min(int(h.get("max_other_fleets_same_dest", 0)) for h in ht_rows),
                    max(int(h.get("max_other_fleets_same_dest", 0)) for h in ht_rows),
                ],
                "same_good_clustering_3plus_pct_range": [
                    min(float(h.get("same_good_clustering_3plus_pct", 0.0)) for h in ht_rows),
                    max(float(h.get("same_good_clustering_3plus_pct", 0.0)) for h in ht_rows),
                ],
                "max_other_fleets_same_dest_good_range": [
                    min(int(h.get("max_other_fleets_same_dest_good", 0)) for h in ht_rows),
                    max(int(h.get("max_other_fleets_same_dest_good", 0)) for h in ht_rows),
                ],
                "top_k_dispersed_dispatches_range": [
                    min(int(h.get("top_k_dispersed_dispatches", 0)) for h in ht_rows),
                    max(int(h.get("top_k_dispersed_dispatches", 0)) for h in ht_rows),
                ],
                "top_k_dispersion_pct_range": [
                    min(float(h.get("top_k_dispersion_pct", 0.0)) for h in ht_rows),
                    max(float(h.get("top_k_dispersion_pct", 0.0)) for h in ht_rows),
                ],
                "preventive_restock_dispatches_range": [
                    min(int(h.get("preventive_restock_dispatches", 0)) for h in ht_rows),
                    max(int(h.get("preventive_restock_dispatches", 0)) for h in ht_rows),
                ],
            },
            "stop_loss_breakdown": {
                "stop_loss_local_liquidations_range": [
                    min(int(s.get("stop_loss_local_liquidations", 0)) for s in slb_rows),
                    max(int(s.get("stop_loss_local_liquidations", 0)) for s in slb_rows),
                ],
                "stop_loss_local_sold_qty_range": [
                    min(float(s.get("stop_loss_local_sold_qty", 0.0)) for s in slb_rows),
                    max(float(s.get("stop_loss_local_sold_qty", 0.0)) for s in slb_rows),
                ],
                "stop_loss_relocation_dispatches_range": [
                    min(int(s.get("stop_loss_relocation_dispatches", 0)) for s in slb_rows),
                    max(int(s.get("stop_loss_relocation_dispatches", 0)) for s in slb_rows),
                ],
                "stop_loss_relocation_qty_range": [
                    min(float(s.get("stop_loss_relocation_qty", 0.0)) for s in slb_rows),
                    max(float(s.get("stop_loss_relocation_qty", 0.0)) for s in slb_rows),
                ],
            },
            "trader_profitability": {
                "allow_negative_buy": any(
                    bool(t.get("allow_negative_buy", False)) for t in tp_rows
                ),
                "dip_negative_count_range": [
                    min(int(t.get("dip_negative_count", 0)) for t in tp_rows),
                    max(int(t.get("dip_negative_count", 0)) for t in tp_rows),
                ],
                "worst_trough_whole_range": [
                    min(float(t.get("worst_trough_whole", 0.0)) for t in tp_rows),
                    max(float(t.get("worst_trough_whole", 0.0)) for t in tp_rows),
                ],
                "total_net_profit_whole_range": [
                    min(float(t.get("total_net_profit_whole", 0.0)) for t in tp_rows),
                    max(float(t.get("total_net_profit_whole", 0.0)) for t in tp_rows),
                ],
                "total_expected_trade_profit_whole_range": [
                    min(float(t.get("total_expected_trade_profit_whole", 0.0)) for t in tp_rows),
                    max(float(t.get("total_expected_trade_profit_whole", 0.0)) for t in tp_rows),
                ],
                "total_ship_days_range": [
                    min(int(t.get("total_ship_days", 0)) for t in tp_rows),
                    max(int(t.get("total_ship_days", 0)) for t in tp_rows),
                ],
                "net_profit_per_ship_day_range": [
                    min(float(t.get("net_profit_per_ship_day", 0.0)) for t in tp_rows),
                    max(float(t.get("net_profit_per_ship_day", 0.0)) for t in tp_rows),
                ],
                "revenue_per_ship_day_range": [
                    min(float(t.get("revenue_per_ship_day", 0.0)) for t in tp_rows),
                    max(float(t.get("revenue_per_ship_day", 0.0)) for t in tp_rows),
                ],
                "shipped_space_per_ship_day_range": [
                    min(float(t.get("shipped_space_per_ship_day", 0.0)) for t in tp_rows),
                    max(float(t.get("shipped_space_per_ship_day", 0.0)) for t in tp_rows),
                ],
            },
        }

    l4b_per_seed_final: list[dict[str, Any]] = []
    for rep in ordered:
        fm = _milestone_by_day(rep)[final_day]
        ht_b = fm.get("hull_repair_telemetry")
        if isinstance(ht_b, dict) and ht_b:
            l4b_per_seed_final.append({"seed": int(rep["seed"]), **ht_b})
    l4b_summary: dict[str, Any] | None = None
    if l4b_per_seed_final:
        l4b_summary = {
            "enabled": any(bool(r.get("enabled", False)) for r in l4b_per_seed_final),
            "per_seed_final": l4b_per_seed_final,
            "dockyard_wallet_balance_whole_range": [
                min(float(r.get("dockyard_wallet_balance_whole", 0.0)) for r in l4b_per_seed_final),
                max(float(r.get("dockyard_wallet_balance_whole", 0.0)) for r in l4b_per_seed_final),
            ],
            "repair_cost_vs_crew_wage_pct_range": [
                min(float(r.get("repair_cost_vs_crew_wage_pct", 0.0)) for r in l4b_per_seed_final),
                max(float(r.get("repair_cost_vs_crew_wage_pct", 0.0)) for r in l4b_per_seed_final),
            ],
            "extra_repair_ship_days_pct_range": [
                min(float(r.get("extra_repair_ship_days_pct", 0.0)) for r in l4b_per_seed_final),
                max(float(r.get("extra_repair_ship_days_pct", 0.0)) for r in l4b_per_seed_final),
            ],
            "mandatory_repair_events_range": [
                min(int(r.get("mandatory_repair_events", 0)) for r in l4b_per_seed_final),
                max(int(r.get("mandatory_repair_events", 0)) for r in l4b_per_seed_final),
            ],
            "emergency_credit_repair_events_range": [
                min(int(r.get("emergency_credit_repair_events", 0)) for r in l4b_per_seed_final),
                max(int(r.get("emergency_credit_repair_events", 0)) for r in l4b_per_seed_final),
            ],
        }

    l4b2_per_seed_final: list[dict[str, Any]] = []
    for rep in ordered:
        fm = _milestone_by_day(rep)[final_day]
        hl_b = fm.get("harbor_lighterage_telemetry")
        acc_b = fm.get("accounting_summary")
        if (isinstance(hl_b, dict) and hl_b) or (isinstance(acc_b, dict) and acc_b):
            hl_d = hl_b if isinstance(hl_b, dict) else {}
            acc_d = acc_b if isinstance(acc_b, dict) else {}
            raw_tr_tot = acc_d.get("traders_total")
            tr_tot: dict[str, Any] = (
                raw_tr_tot if isinstance(raw_tr_tot, dict) else {}
            )
            l4b2_per_seed_final.append(
                {
                    "seed": int(rep["seed"]),
                    "lighterage_wallet_balance_whole": float(
                        hl_d.get("lighterage_wallet_balance_whole", 0.0)
                    ),
                    "lighterage_events": int(hl_d.get("lighterage_events", 0)),
                    "extra_lighterage_ship_days": float(
                        hl_d.get("extra_lighterage_ship_days", 0.0)
                    ),
                    "extra_lighterage_ship_days_pct": float(
                        hl_d.get("extra_lighterage_ship_days_pct", 0.0)
                    ),
                    "traders_gross_margin_pct": tr_tot.get("gross_margin_pct"),
                    "traders_operating_net_margin_pct": tr_tot.get(
                        "operating_net_margin_pct"
                    ),
                    "accounting_cash_reconcile_max_diff_raw": int(
                        acc_d.get("accounting_cash_reconcile_max_diff_raw", 0)
                    ),
                    "fleet_to_trader_pnl_max_diff_raw": int(
                        acc_d.get("fleet_to_trader_pnl_max_diff_raw", 0)
                    ),
                    "accounting_engine_memory_mb": float(
                        acc_d.get("accounting_engine_memory_mb", 0.0)
                    ),
                }
            )
    l4b2_summary: dict[str, Any] | None = None
    if l4b2_per_seed_final:
        gm_vals = [
            float(r["traders_gross_margin_pct"])
            for r in l4b2_per_seed_final
            if isinstance(r.get("traders_gross_margin_pct"), (int, float))
        ]
        nm_vals = [
            float(r["traders_operating_net_margin_pct"])
            for r in l4b2_per_seed_final
            if isinstance(r.get("traders_operating_net_margin_pct"), (int, float))
        ]
        l4b2_summary = {
            "per_seed_final": l4b2_per_seed_final,
            "lighterage_wallet_balance_whole_range": [
                min(float(r["lighterage_wallet_balance_whole"]) for r in l4b2_per_seed_final),
                max(float(r["lighterage_wallet_balance_whole"]) for r in l4b2_per_seed_final),
            ],
            "extra_lighterage_ship_days_pct_range": [
                min(float(r["extra_lighterage_ship_days_pct"]) for r in l4b2_per_seed_final),
                max(float(r["extra_lighterage_ship_days_pct"]) for r in l4b2_per_seed_final),
            ],
            "traders_gross_margin_pct_range": (
                [min(gm_vals), max(gm_vals)] if gm_vals else []
            ),
            "traders_operating_net_margin_pct_range": (
                [min(nm_vals), max(nm_vals)] if nm_vals else []
            ),
        }

    summary_payload: dict[str, Any] = {
        "schema_version": "1.0",
        "seeds": seeds,
        "days": days_total,
        "milestone_days": common_days,
        "actions_run_url": resolved_actions_url,
        "acceptance_criteria": {
            "red_lines_zero_regression": criterion_1_red_lines,
            "dynamic_growth_active": criterion_2_growth,
            "mothball_zero_ping_pong": criterion_3_no_ping_pong,
            "buy_order_zero_stuck_sites": criterion_4_no_stuck,
            "overall_passed": (
                criterion_1_red_lines
                and criterion_2_growth
                and criterion_3_no_ping_pong
                and criterion_4_no_stuck
            ),
        },
        "d1_performance": {
            "elapsed_seconds_range": [min(tot_elapsed_all), max(tot_elapsed_all)],
            "ms_per_day_range": [min(tot_ms_day_all), max(tot_ms_day_all)],
            "d1_elapsed_seconds_range": [min(tot_d1_elapsed_all), max(tot_d1_elapsed_all)],
            "d1_ms_per_day_range": [min(tot_d1_ms_day_all), max(tot_d1_ms_day_all)],
            "d1_pct_of_total_runtime_range": [min(tot_d1_pct_all), max(tot_d1_pct_all)],
            "peak_memory_mb_range": [min(tot_peak_mb_all), max(tot_peak_mb_all)],
            "by_milestone": perf_by_milestone,
        },
        "shipping_capacity": {
            "by_milestone": shipping_by_milestone,
            "final_by_ship_type": sc_final_by_ship_type,
            "per_seed_final": sc_per_seed_final,
        },
        "l4a_summary": l4a_summary,
        "l4b_summary": l4b_summary,
        "l4b2_summary": l4b2_summary,
        "anomaly_flags": anomaly_flags,
        "per_seed_summary": per_seed_summary_rows,
    }

    first_traders_count = int(first_rep.get("total_traders", 22))
    first_fleets_count = int(first_rep.get("total_fleets", 22))
    first_cargo_cap = float(first_rep.get("total_cargo_capacity_space", 0.0))
    first_neg_buy = bool(first_rep.get("trader_allow_negative_buy", False))

    # === 產出淺白繁體中文跨年期對照 Markdown ===
    lines: list[str] = [
        f"# 《白銀世紀》L3B 多種子・跨年期體檢對照總表（Seeds: `{seeds}` / `{days_total}` 天）",
        "",
        (
            f"- **驗證隨機種子與運力規模**：`{seeds}`（{first_traders_count} 名商人／"
            f"{first_fleets_count} 支船隊／總倉容 `{first_cargo_cap:,.0f}` 格；"
            f"`trader_allow_negative_buy={first_neg_buy}`）"
        ),
        f"- **里程碑節點**：`{common_days}` 天",
        f"- **總驗收判定**：`{'PASS（四大驗收標準全過，無警訊）' if not anomaly_flags and summary_payload['acceptance_criteria']['overall_passed'] else ('PASS（紅線／乒乓／卡單零異常，另有觀察項）' if summary_payload['acceptance_criteria']['overall_passed'] else 'FAIL（請立即檢視下方異常警訊）')}`",
    ]
    if resolved_actions_url:
        lines.append(f"- **GitHub 雲端執行紀錄**：{resolved_actions_url}")

    # 一、紅線逐場檢核矩陣
    lines.extend(["", "---", "", "## 一、紅線零退化檢核矩陣（全種子 × 全里程碑）", ""])
    lines.append(
        "| Seed | 里程碑 | 每日金錢誤差 | 重播誤差 | 全球貨物誤差 | 水手(初→末/不符) | 僵屍船 (途清寬限) | 商人對帳誤差 | 工時不符 | 耗時(秒) | 通過 |"
    )
    lines.append("|---:|---:|---:|---:|---:|---|---:|---:|---:|---:|:---:|")
    for rep in ordered:
        seed = int(rep["seed"])
        for m in rep["milestones"]:
            rl = m["red_lines"]
            pass_str = "PASS" if rl["all_red_lines_passed"] else "**FAIL**"
            reloc_cnt = int(rl.get("relocating_overdue_fleets_count", 0))
            zombie_col = (
                f"{rl['zombie_fleets_count']} ({reloc_cnt})"
                if reloc_cnt > 0
                else f"{rl['zombie_fleets_count']}"
            )
            added_crew = int(rl.get("added_total_crew", 0))
            crew_col = (
                f"{rl['initial_total_crew']}(+{added_crew})→{rl['current_total_crew']}/{rl['crew_mismatch_count']}"
                if added_crew > 0
                else f"{rl['initial_total_crew']}→{rl['current_total_crew']}/{rl['crew_mismatch_count']}"
            )
            lines.append(
                f"| {seed} | 第 {m['day']} 天 | {rl['max_daily_money_imbalance_raw']} | "
                f"{rl['full_replay_money_imbalance_raw']} | {rl['max_daily_goods_imbalance_raw']} | "
                f"{crew_col} | "
                f"{zombie_col} | {rl['max_trader_pnl_diff_raw']} | "
                f"{rl['fleet_time_mismatch_count']} | {m['elapsed_seconds']} | {pass_str} |"
            )

    # 二、1 年 / 3 年 / 5 年跨場全圖宏觀成長演變總覽
    lines.extend(["", "---", "", "## 二、跨年期（1 年／3 年／5 年）全圖宏觀成長與 D1 動態對照", ""])
    lines.append(
        f"| 里程碑 | 總人口 (跨種子區間) | 總床位 (佔床率) | 蓋屋累計 (內/外/郊) | 建廠累計 (T1/T2/T3) | 封存 / 重啟 (乒乓) | 收購單交貨 (筆/量/現掛) | 16城總金庫 | {first_traders_count}商總淨利 (勝率/谷底) |"
    )
    lines.append("|---:|---|---|---|---|---|---|---:|---|")
    for d in common_days:
        pops: list[int] = []
        beds: list[int] = []
        occs: list[float] = []
        h_tot: list[int] = []
        h_in: list[int] = []
        h_out: list[int] = []
        h_sub: list[int] = []
        w_tot: list[int] = []
        w_t1: list[int] = []
        w_t2: list[int] = []
        w_t3: list[int] = []
        mb: list[int] = []
        re: list[int] = []
        pp_list: list[int] = []
        bo_deliv: list[int] = []
        bo_qty: list[float] = []
        bo_open: list[int] = []
        wallets: list[float] = []
        t_profit: list[float] = []
        t_win: list[int] = []
        t_trough: list[float] = []

        for mmap in milestone_maps:
            if d not in mmap:
                continue
            m = mmap[d]
            p_sum = sum(int(c["pop_now"]) for c in m["cities"])
            b_sum = sum(int(c["total_beds"]) for c in m["cities"])
            pops.append(p_sum)
            beds.append(b_sum)
            occs.append(
                round((p_sum * float(PERCENT_MULTIPLIER)) / b_sum, PCT_ROUND_DIGITS)
                if b_sum > 0
                else 0.0
            )
            d1 = m["d1_telemetry"]
            h_tot.append(int(d1["housing_started_total"]))
            hr = d1["housing_started_by_ring"]
            h_in.append(int(hr.get("inner_core", 0)))
            h_out.append(int(hr.get("city_outer", 0)))
            h_sub.append(int(hr.get("suburb", 0)))
            w_tot.append(int(d1["workshop_started_total"]))
            wt = d1["workshop_started_by_tier"]
            w_t1.append(int(wt.get("1", 0)))
            w_t2.append(int(wt.get("2", 0)))
            w_t3.append(int(wt.get("3", 0)))
            mb.append(int(d1["workshop_mothballed_total"]))
            re.append(int(d1["workshop_reopened_total"]))
            pp_list.append(int(d1["ping_pong_events"]))
            cb = m["construction_and_buy_orders"]
            bo_deliv.append(int(cb["cumulative_buy_order_deliveries"]))
            bo_qty.append(float(cb["cumulative_buy_order_delivered_qty"]))
            bo_open.append(int(cb["open_buy_orders_count"]))
            wallets.append(sum(float(c["city_wallet_whole"]) for c in m["cities"]))
            ts = m["traders"]["summary"]
            t_profit.append(float(ts["total_net_profit_whole"]))
            t_win.append(int(ts["profitable_count"]))
            t_trough.append(float(ts["worst_trough_whole"]))

        lines.append(
            f"| 第 {d} 天 | {_range_int_str(pops)} | {_range_int_str(beds)} ({_range_float_str(occs, digits=1)}%) | "
            f"{_range_int_str(h_tot)} ({_range_int_str(h_in)}/{_range_int_str(h_out)}/{_range_int_str(h_sub)}) | "
            f"{_range_int_str(w_tot)} ({_range_int_str(w_t1)}/{_range_int_str(w_t2)}/{_range_int_str(w_t3)}) | "
            f"{_range_int_str(mb)} / {_range_int_str(re)} ({_range_int_str(pp_list)}) | "
            f"{_range_int_str(bo_deliv)}筆 ({_range_float_str(bo_qty, digits=0)}/{_range_int_str(bo_open)}) | "
            f"{_range_float_str(wallets, digits=0, signed=True)} | "
            f"{_range_float_str(t_profit, digits=0, signed=True)} ({_range_int_str(t_win)}勝/谷{_range_float_str(t_trough, digits=0)}) |"
        )

    # 三、重點城市（含廣州／月港／長崎／巴達維亞／寧波／堺）及全 16 城期末第 final_day 天演化表
    lines.extend(["", "---", "", f"## 三、全 16 城第 `{final_day}` 天期末演化區間（與重點城市軌跡）", ""])
    lines.append("### 3.1 重點城市 1 年 → 3 年 → 5 年關鍵指標軌跡")
    lines.append("")
    lines.append(
        "| 重點城市 | 里程碑 | 人口區間 | 床位區間 (佔床%) | 蓋屋 (內/外/郊) | 新建廠數 | 運作/封存廠 | 累計封/重/乒乓 | 城庫餘額區間 |"
    )
    lines.append("|---|---:|---|---|---|---|---|---|---|")
    for cid in FOCUS_CITY_IDS:
        for d in common_days:
            c_rows = [
                next(c for c in mmap[d]["cities"] if c["city_id"] == cid)
                for mmap in milestone_maps
                if d in mmap
            ]
            if not c_rows:
                continue
            cname = str(c_rows[0]["name_zh_tw"])
            lines.append(
                f"| {cname} ({cid}) | 第 {d} 天 | "
                f"{_range_int_str([int(c['pop_now']) for c in c_rows])} | "
                f"{_range_int_str([int(c['total_beds']) for c in c_rows])} ({_range_float_str([float(c['bed_occupancy_pct']) for c in c_rows], digits=1)}%) | "
                f"{_range_int_str([int(c['housing_started']) for c in c_rows])} "
                f"({_range_int_str([int(c['housing_by_ring'].get('inner_core', 0)) for c in c_rows])}/"
                f"{_range_int_str([int(c['housing_by_ring'].get('city_outer', 0)) for c in c_rows])}/"
                f"{_range_int_str([int(c['housing_by_ring'].get('suburb', 0)) for c in c_rows])}) | "
                f"{_range_int_str([int(c['workshops_started']) for c in c_rows])} | "
                f"{_range_int_str([int(c['active_workshops_count']) for c in c_rows])}/{_range_int_str([int(c['mothballed_workshops_count']) for c in c_rows])} | "
                f"{_range_int_str([int(c['workshops_mothballed']) for c in c_rows])}/"
                f"{_range_int_str([int(c['workshops_reopened']) for c in c_rows])}/"
                f"{_range_int_str([int(c['ping_pong_events']) for c in c_rows])} | "
                f"{_range_float_str([float(c['city_wallet_whole']) for c in c_rows], digits=0, signed=True)} |"
            )

    lines.extend(["", f"### 3.2 全 16 城期末（第 `{final_day}` 天）全覽對照表", ""])
    lines.append(
        "| 城市 | 開局→期末人口 | 開局→期末床位 (佔床%) | 蓋屋 (內/外/郊) | 新建工坊 | 封/重/乒乓 | 城庫餘額區間 | 缺米/缺鹽天 |"
    )
    lines.append("|---|---|---|---|---:|---|---|---|")
    for cid in final_city_ids:
        c_rows = [
            next(c for c in mmap[final_day]["cities"] if c["city_id"] == cid)
            for mmap in milestone_maps
        ]
        cname = str(c_rows[0]["name_zh_tw"])
        p_s = int(c_rows[0]["pop_start"])
        b_s = int(c_rows[0]["total_beds_start"])
        lines.append(
            f"| {cname} ({cid}) | {p_s}→{_range_int_str([int(c['pop_now']) for c in c_rows])} | "
            f"{b_s}→{_range_int_str([int(c['total_beds']) for c in c_rows])} ({_range_float_str([float(c['bed_occupancy_pct']) for c in c_rows], digits=1)}%) | "
            f"{_range_int_str([int(c['housing_started']) for c in c_rows])} "
            f"({_range_int_str([int(c['housing_by_ring'].get('inner_core', 0)) for c in c_rows])}/"
            f"{_range_int_str([int(c['housing_by_ring'].get('city_outer', 0)) for c in c_rows])}/"
            f"{_range_int_str([int(c['housing_by_ring'].get('suburb', 0)) for c in c_rows])}) | "
            f"{_range_int_str([int(c['workshops_started']) for c in c_rows])} | "
            f"{_range_int_str([int(c['workshops_mothballed']) for c in c_rows])}/"
            f"{_range_int_str([int(c['workshops_reopened']) for c in c_rows])}/"
            f"{_range_int_str([int(c['ping_pong_events']) for c in c_rows])} | "
            f"{_range_float_str([float(c['city_wallet_whole']) for c in c_rows], digits=0, signed=True)} | "
            f"{_range_int_str([int(c['rice_shortage_days']) for c in c_rows])}/"
            f"{_range_int_str([int(c['salt_shortage_days']) for c in c_rows])} |"
        )

    # 四、建材價格穩定度、工地等料卡單與 18 貨物對照
    lines.extend(["", "---", "", f"## 四、`PortBuyOrder` 籌料健康度與全 18 種貨物期末（第 `{final_day}` 天）價格穩定度", ""])
    lines.append(
        "| Seed | 總立項 | 已完工 | 籌料中/施工中 | 完工均/最久等料(天) | 在建最久等料(天) | 卡死工地(>180天) | 期末現掛收購單 | 累計收購單交貨(筆/量) |"
    )
    lines.append("|---:|---:|---:|---|---:|---:|---:|---:|---|")
    for i, rep in enumerate(ordered):
        cb = milestone_maps[i][final_day]["construction_and_buy_orders"]
        lines.append(
            f"| {rep['seed']} | {cb['total_projects_started']} | {cb['total_projects_completed']} | "
            f"{cb['still_gathering']}/{cb['still_building']} | "
            f"{cb['avg_completed_gathering_wait_days']:.1f}/{cb['max_completed_gathering_wait_days']} | "
            f"{cb['max_in_progress_wait_days']} | {cb['stuck_sites_count']} | "
            f"{cb['open_buy_orders_count']} ({cb['open_buy_orders_remaining_qty']:.0f}) | "
            f"{cb['cumulative_buy_order_deliveries']}筆 ({cb['cumulative_buy_order_delivered_qty']:,.0f}) |"
        )

    lines.extend(["", f"### 4.1 期末（第 `{final_day}` 天）全 18 種貨物供需與價格波動（重點關注米、鹽、木材、磚瓦、工具）", ""])
    lines.append(
        "| 貨物 | 基準價 | 產需比區間 | 期內加權均價 | 較基準% | 全期日均價最低～最高 | 期末末日均價 | 累計施工消耗 |"
    )
    lines.append("|---|---:|---|---|---:|---|---|---|")
    for gid in final_good_ids:
        g_rows = [
            next(g for g in mmap[final_day]["goods"] if g["good_id"] == gid)
            for mmap in milestone_maps
        ]
        gname = str(g_rows[0]["name_zh_tw"])
        base_p = float(g_rows[0]["base_price"])
        tag = "★" if gid in MATERIAL_AND_STAPLE_GOODS else ""
        lines.append(
            f"| {tag}{gname} ({gid}) | {base_p:.2f} | "
            f"{_range_float_str([float(g['supply_demand_ratio']) for g in g_rows], digits=2)}x | "
            f"{_range_float_str([float(g['weighted_avg_price']) for g in g_rows], digits=2)} | "
            f"{_range_float_str([float(g['price_vs_base_pct']) for g in g_rows], digits=1, signed=True)}% | "
            f"{_range_float_str([float(g['min_daily_weighted_price']) for g in g_rows], digits=2)}～"
            f"{_range_float_str([float(g['max_daily_weighted_price']) for g in g_rows], digits=2)} | "
            f"{_range_float_str([float(g['final_weighted_price']) for g in g_rows], digits=2)} | "
            f"{_range_float_str([float(g['construction_consumed_total']) for g in g_rows], digits=0)} |"
        )

    # 五、22 商隊跨種子表現與異常警訊
    lines.extend(["", "---", "", f"## 五、商隊表現分布（第 `{final_day}` 天）與自動警訊彙總", ""])
    lines.append(
        "| Seed | 獲利商數 | 總淨利 | 最低～中位～最高淨利 | 最低資金谷底 | 載貨/空船/順路/連空 | 斬倉(地/港) | 扎堆3+% (上限) | 收購單交貨 |"
    )
    lines.append("|---:|---:|---:|---|---:|---|---|---|---|")
    for i, rep in enumerate(ordered):
        ts = milestone_maps[i][final_day]["traders"]["summary"]
        lines.append(
            f"| {rep['seed']} | {ts['profitable_count']}/{ts['trader_count']} | "
            f"{ts['total_net_profit_whole']:+,.0f} | "
            f"{ts['min_net_profit_whole']:+,.0f} / {ts['median_net_profit_whole']:+,.0f} / {ts['max_net_profit_whole']:+,.0f} | "
            f"{ts['worst_trough_whole']:,.0f} | "
            f"{ts['trade_dispatches']}/{ts['empty_reposition_dispatches']}/{ts['reposition_piggyback_dispatches']}/{ts['chained_empty_repositions']} | "
            f"{ts['stop_loss_local_liquidations']}/{ts['stop_loss_relocation_dispatches']} | "
            f"{ts['clustering_3plus_pct']:.1f}% ({ts['max_other_fleets_same_dest']}) | "
            f"{ts['total_buy_order_deliveries']}筆 ({ts['total_buy_order_delivered_qty']:,.0f}) |"
        )

    # 六、運行時間與 D1 模組計算負擔檢查點（5 年效能壓測）
    lines.extend(["", "---", "", f"## 六、運行時間與 D1 模組計算負擔檢查點（`{days_total}` 天壓測）", ""])
    lines.append("### 6.1 單種子全期效能與 D1 獨立耗時佔比")
    lines.append("")
    lines.append(
        "| Seed | 總耗時 (秒) | 全期均速 (ms/天) | D1 模組純耗時 (秒) | D1 均速 (ms/天) | D1 佔總運算 (%) | 尖峰記憶體 (MB) |"
    )
    lines.append("|---:|---:|---:|---:|---:|---:|---:|")
    for p_row in per_seed_summary_rows:
        lines.append(
            f"| {p_row['seed']} | {float(p_row['elapsed_seconds']):.2f} | "
            f"{float(p_row['ms_per_day']):.2f} | {float(p_row['d1_elapsed_seconds']):.2f} | "
            f"{float(p_row['d1_ms_per_day']):.2f} | {float(p_row['d1_pct_of_total_runtime']):.1f}% | "
            f"{float(p_row['peak_memory_mb']):.1f} |"
        )

    lines.extend(["", "### 6.2 分段期間每日耗時走勢（檢核是否隨年數惡化）", ""])
    lines.append(
        "| 分段里程碑 | 本段天數 | 本段耗時區間 (秒) | 本段均速 (ms/天) | D1 本段均速 (ms/天) | D1 本段佔比 (%) | 累計均速 (ms/天) | 尖峰記憶體 (MB) |"
    )
    lines.append("|---:|---:|---|---|---|---|---|---|")
    prev_pm_day = 0
    for pm in perf_by_milestone:
        m_day = int(pm["day"])
        span_label = f"第 {prev_pm_day + 1}～{m_day} 天"
        prev_pm_day = m_day
        lines.append(
            f"| {span_label} | {int(pm['interval_days'])} | "
            f"{_range_float_str(list(pm['interval_elapsed_seconds_range']), digits=2)} | "
            f"{_range_float_str(list(pm['interval_ms_per_day_range']), digits=2)} | "
            f"{_range_float_str(list(pm['interval_d1_ms_per_day_range']), digits=2)} | "
            f"{_range_float_str(list(pm['interval_d1_pct_of_runtime_range']), digits=1)}% | "
            f"{_range_float_str(list(pm['ms_per_day_range']), digits=2)} | "
            f"{_range_float_str(list(pm['peak_memory_mb_range']), digits=1)} |"
        )

    phase_keys_present: list[str] = sorted(
        {
            str(k)
            for rep in ordered
            for k in (rep.get("phase_timings_seconds") or {}).keys()
        }
    )
    if phase_keys_present:
        ranked_phases: list[tuple[str, list[float], list[float], list[float]]] = []
        for pk in phase_keys_present:
            secs_list: list[float] = []
            ms_day_list: list[float] = []
            pct_list: list[float] = []
            for rep in ordered:
                pt_map = rep.get("phase_timings_seconds") or {}
                sec_val = float(pt_map.get(pk, 0.0))
                rep_d = max(1, int(rep["days"]))
                rep_tot = float(rep.get("elapsed_seconds", 0.0))
                secs_list.append(sec_val)
                ms_day_list.append((sec_val * float(MS_PER_SECOND)) / float(rep_d))
                pct_list.append(
                    (sec_val * float(PERCENT_MULTIPLIER)) / rep_tot
                    if rep_tot > 0.0
                    else 0.0
                )
            ranked_phases.append((pk, secs_list, ms_day_list, pct_list))
        ranked_phases.sort(key=lambda item: sum(item[1]) / len(item[1]), reverse=True)

        lines.extend(
            [
                "",
                "### 6.3 全系統各環節耗時熱點剖析（由耗時高至低排序）",
                "",
                "| 排名 | 環節 | 全期總耗時 (秒) | 全期均速 (ms/天) | 佔比 (%) | 各分段均速走勢 (ms/天) |",
                "|---:|---|---:|---:|---:|---|",
            ]
        )
        for rank_idx, (pk, secs_list, ms_day_list, pct_list) in enumerate(
            ranked_phases, start=1
        ):
            label = PHASE_TIMING_LABELS.get(pk, pk)
            trend_parts: list[str] = []
            for d in common_days:
                seg_vals: list[float] = []
                for mmap in milestone_maps:
                    if d not in mmap:
                        continue
                    m_obj = mmap[d]
                    int_d = max(1, int(m_obj.get("interval_days", d)))
                    int_map = m_obj.get("phase_timings_interval_seconds") or {}
                    seg_vals.append(
                        (float(int_map.get(pk, 0.0)) * float(MS_PER_SECOND))
                        / float(int_d)
                    )
                if seg_vals:
                    trend_parts.append(
                        f"D{d}:{_range_float_str(seg_vals, digits=1)}"
                    )
            lines.append(
                f"| {rank_idx} | {label} (`{pk}`) | "
                f"{_range_float_str(secs_list, digits=2)} | "
                f"{_range_float_str(ms_day_list, digits=2)} | "
                f"{_range_float_str(pct_list, digits=1)}% | "
                f"{' → '.join(trend_parts)} |"
            )

    if shipping_by_milestone:
        lines.extend(
            [
                "",
                "---",
                "",
                "## 七、海運運力專項分析（全船隊 × 各船型 × 米糧跨海覆蓋率）",
                "",
                "### 7.1 跨年期海運總運力、貨運搬運率與工時利用率",
                "",
                "| 里程碑 | 船隊/期末船數 (加掛 / 總倉容) | 總出航區間 (載貨/空船%) | 滿載%(全/載貨) | 日均裝船 vs 產出體積 (搬運率%) | 航行/停港/閒置% | 米糧佔艙% (對非產地需求覆蓋%) |",
                "|---|---:|---|---|---|---|---|",
            ]
        )
        for scm in shipping_by_milestone:
            ships_str = _range_int_str(list(scm["current_total_ships_range"]))
            added_str = _range_int_str(list(scm["ships_added_total_range"]))
            cap_str = _range_float_str(list(scm["total_cargo_capacity_space_range"]), digits=0)
            lines.append(
                f"| 第 {scm['day']} 天 | {scm['fleet_count']}隊/{ships_str}艘 (+{added_str} / {cap_str}格) | "
                f"{_range_int_str(list(scm['total_departures_range']))} "
                f"({_range_int_str(list(scm['trade_dispatches_range']))}/{_range_float_str(list(scm['empty_dispatch_ratio_pct_range']), digits=1)}%) | "
                f"{_range_float_str(list(scm['avg_all_load_ratio_pct_range']), digits=1)}%/"
                f"{_range_float_str(list(scm['avg_trade_load_ratio_pct_range']), digits=1)}% | "
                f"{_range_float_str(list(scm['avg_daily_shipped_space_range']), digits=1)} vs "
                f"{_range_float_str(list(scm['avg_daily_produced_space_range']), digits=1)} "
                f"({_range_float_str(list(scm['shipped_vs_produced_space_pct_range']), digits=1)}%) | "
                f"{_range_float_str(list(scm['sailing_time_share_pct_range']), digits=1)}%/"
                f"{_range_float_str(list(scm['port_stay_time_share_pct_range']), digits=1)}%/"
                f"{_range_float_str(list(scm['idle_time_share_pct_range']), digits=1)}% | "
                f"{_range_float_str(list(scm['rice_share_of_shipped_space_pct_range']), digits=1)}% "
                f"({_range_float_str(list(scm['rice_shipped_vs_non_origin_demand_pct_range']), digits=1)}%) |"
            )

        lines.extend(
            [
                "",
                f"### 7.2 期末（第 `{final_day}` 天）各種子海運實績與米糧跨海細項",
                "",
                "| Seed | 期末船數(+擴編/總倉容) | 總出航 | 載貨/空船% | 滿載%(全/載) | 日均裝船(格) | 搬運/產出比 | 航行/停港/閒置% | 日均運米(份) | 米佔艙% | 覆蓋非產地需求% | 運走產地餘糧% |",
                "|---:|---|---:|---|---:|---:|---:|---|---:|---:|---:|---:|",
            ]
        )
        for scs in sc_per_seed_final:
            rl_s = scs.get("rice_logistics", {})
            scs_ships = int(scs.get("current_total_ships", scs["fleet_count"]))
            scs_added = int(scs.get("ships_added_total", 0))
            lines.append(
                f"| {scs['seed']} | {scs_ships}艘 (+{scs_added} / {scs['total_cargo_capacity_space']:,.0f}格) | "
                f"{scs['total_departures']:,} | "
                f"{scs['trade_dispatches']:,}/{scs['empty_dispatch_ratio_pct']:.1f}% | "
                f"{scs['avg_all_load_ratio_pct']:.1f}%/{scs['avg_trade_load_ratio_pct']:.1f}% | "
                f"{scs['avg_daily_shipped_space']:,.1f} | "
                f"{scs['shipped_vs_produced_space_pct']:.1f}% | "
                f"{scs['sailing_time_share_pct']:.1f}%/{scs['port_stay_time_share_pct']:.1f}%/{scs['idle_time_share_pct']:.1f}% | "
                f"{float(rl_s.get('avg_daily_rice_shipped_qty', 0.0)):.1f} | "
                f"{float(rl_s.get('rice_share_of_shipped_space_pct', 0.0)):.1f}% | "
                f"{float(rl_s.get('rice_shipped_vs_non_origin_demand_pct', 0.0)):.1f}% | "
                f"{float(rl_s.get('rice_shipped_vs_origin_surplus_pct', 0.0)):.1f}% |"
            )

        if sc_final_by_ship_type:
            lines.extend(
                [
                    "",
                    f"### 7.3 期末（第 `{final_day}` 天）各船型運力比較（跨種子區間）",
                    "",
                    "| 船型 | 隊數/期末船數 (加掛 / 總倉容) | 總出航 (載貨/空船%) | 載貨滿載%(均格) | 日均載貨體積(格/日) | 航行/停港/閒置% | 累計運米(份) |",
                    "|---|---:|---|---|---|---|---|",
                ]
            )
            for st_r in sc_final_by_ship_type:
                st_ships_str = _range_int_str(list(st_r["ship_count_range"]))
                st_added_str = _range_int_str(list(st_r["ships_added_range"]))
                st_cap_str = _range_float_str(list(st_r["cargo_capacity_total_range"]), digits=0)
                lines.append(
                    f"| {st_r['name_zh_tw']} ({st_r['ship_type_id']}) | "
                    f"{st_r['fleet_count']}隊/{st_ships_str}艘 (+{st_added_str} / {st_cap_str}格) | "
                    f"{_range_int_str(list(st_r['total_departures_range']))} "
                    f"({_range_int_str(list(st_r['trade_dispatches_range']))}/{_range_float_str(list(st_r['empty_dispatch_ratio_pct_range']), digits=1)}%) | "
                    f"{_range_float_str(list(st_r['avg_trade_load_ratio_pct_range']), digits=1)}% "
                    f"({_range_float_str(list(st_r['avg_trade_cargo_space_range']), digits=1)}) | "
                    f"{_range_float_str(list(st_r['avg_daily_shipped_space_range']), digits=1)} | "
                    f"{_range_float_str(list(st_r['sailing_time_share_pct_range']), digits=1)}%/"
                    f"{_range_float_str(list(st_r['port_stay_time_share_pct_range']), digits=1)}%/"
                    f"{_range_float_str(list(st_r['idle_time_share_pct_range']), digits=1)}% | "
                    f"{_range_float_str(list(st_r['rice_shipped_qty_range']), digits=0)} |"
                )

    if l4a_per_seed_final and l4a_summary:
        bih_sum = l4a_summary["broker_intel_health"]
        ht_sum = l4a_summary["herding_and_tools"]
        slb_sum = l4a_summary["stop_loss_breakdown"]
        tp_sum = l4a_summary["trader_profitability"]
        lines.extend(
            [
                "",
                "## 八、L4A 牙行延遲情報、防扎堆工具、跳港斬倉與商隊效率專項",
                "",
                f"### 8.1 牙行情報年齡健康度、同步計數與重點港（期末第 `{final_day}` 天跨種子區間）",
                "",
            ]
        )
        if bih_sum.get("enabled"):
            lines.extend(
                [
                    (
                        f"- **雙向同步次數與郵袋傳遞**：靠港同步 `{_range_int_str(list(bih_sum['arrival_sync_count_range']))}` 次、"
                        f"出航同步 `{_range_int_str(list(bih_sum['departure_sync_count_range']))}` 次、"
                        f"隨船郵袋交寄 `{_range_int_str(list(bih_sum['mailbag_deliveries_range']))}` 次"
                    ),
                    (
                        f"- **全海圖外港牙行覆蓋與情報年齡**：已知率 `{_range_float_str(list(bih_sum['coverage_pct_range']), digits=1)}%`；"
                        f"期末均齡 `{_range_float_str(list(bih_sum['avg_external_age_days_range']), digits=2)}` 天 / "
                        f"最舊 `{_range_float_str(list(bih_sum['max_external_age_days_range']), digits=2)}` 天；"
                        f"全期尖峰均齡 `{_range_float_str(list(bih_sum['peak_avg_external_age_days_range']), digits=2)}` 天 / "
                        f"最舊 `{_range_float_str(list(bih_sum['peak_max_external_age_days_range']), digits=2)}` 天"
                    ),
                ]
            )
            fp_sum = bih_sum.get("focus_ports", {})
            if isinstance(fp_sum, dict) and fp_sum:
                fp_parts = [
                    f"{cid}: 均 `{_range_float_str(list(fp['avg_external_age_days_range']), digits=1)}` 天 / "
                    f"最舊 `{_range_float_str(list(fp['max_external_age_days_range']), digits=1)}` 天"
                    for cid, fp in sorted(fp_sum.items())
                ]
                lines.append(f"- **邊陲／重點港外部情報延遲**：{' ｜ '.join(fp_parts)}")
        else:
            lines.append("- **牙行模式**：未啟用（即時行情對照組）")

        lines.extend(
            [
                "",
                f"### 8.2 防扎堆、工具觸發、跳港斬倉與商隊單位船日效率（期末第 `{final_day}` 天）",
                "",
                (
                    f"- **商隊扎堆（跨種子區間）**：同目的港 3+ 扎堆率 **`{_range_float_str(list(ht_sum['clustering_3plus_pct_range']), digits=1)}%`**"
                    f"（單港最高 `{_range_int_str(list(ht_sum['max_other_fleets_same_dest_range']))}` 隊）；"
                    f"同港同貨 3+ 扎堆率 **`{_range_float_str(list(ht_sum['same_good_clustering_3plus_pct_range']), digits=1)}%`**"
                    f"（同貨最高 `{_range_int_str(list(ht_sum['max_other_fleets_same_dest_good_range']))}` 隊）"
                ),
                (
                    f"- **工具 2 與工具 3 觸發次數**：Top-K 分流 `{_range_int_str(list(ht_sum['top_k_dispersed_dispatches_range']))}` 趟"
                    f"（`{_range_float_str(list(ht_sum['top_k_dispersion_pct_range']), digits=1)}%`），"
                    f"母港預防補糧 `{_range_int_str(list(ht_sum['preventive_restock_dispatches_range']))}` 趟"
                ),
                (
                    f"- **7A 斬倉拆解**：現地清倉 `{_range_int_str(list(slb_sum['stop_loss_local_liquidations_range']))}` 次"
                    f"（貨量 `{_range_float_str(list(slb_sum['stop_loss_local_sold_qty_range']), digits=1)}`），"
                    f"跳港斬倉 `{_range_int_str(list(slb_sum['stop_loss_relocation_dispatches_range']))}` 次"
                    f"（貨量 `{_range_float_str(list(slb_sum['stop_loss_relocation_qty_range']), digits=1)}`）"
                ),
                (
                    f"- **商隊盈利與船日效率**（`allow_negative_buy={tp_sum.get('allow_negative_buy', False)}`）："
                    f"曾負現金過渡 `{_range_int_str(list(tp_sum['dip_negative_count_range']))}` 商"
                    f"（最低谷底 `{_range_float_str(list(tp_sum['worst_trough_whole_range']), digits=1)}` 元）；"
                    f"實際淨利 `{_range_float_str(list(tp_sum['total_net_profit_whole_range']), digits=0, signed=True)}` 元 vs "
                    f"預期交易毛利 `{_range_float_str(list(tp_sum['total_expected_trade_profit_whole_range']), digits=0, signed=True)}` 元；"
                    f"日均單船營收 `{_range_float_str(list(tp_sum['revenue_per_ship_day_range']), digits=1)}` 元 / "
                    f"淨利 `{_range_float_str(list(tp_sum['net_profit_per_ship_day_range']), digits=1, signed=True)}` 元 / "
                    f"裝運 `{_range_float_str(list(tp_sum['shipped_space_per_ship_day_range']), digits=2)}` 格"
                ),
                "",
                "| Seed | 同港3+扎堆% | 同港同貨3+% | Top-K分流% | 預防補糧 | 現地斬倉(次/量) | 跳港斬倉(次/量) | 負現金商(谷底) | 實際總淨利(預期毛利) | 總船日 | 日均單船淨利/裝運 |",
                "|---:|---:|---:|---:|---:|---|---|---|---:|---:|---|",
            ]
        )
        for row in l4a_per_seed_final:
            ht_r = row.get("herding_and_tools", {})
            sl_r = row.get("stop_loss_breakdown", {})
            tp_r = row.get("trader_profitability", {})
            lines.append(
                f"| {row['seed']} | {float(ht_r.get('clustering_3plus_pct', 0.0)):.1f}% | "
                f"{float(ht_r.get('same_good_clustering_3plus_pct', 0.0)):.1f}% | "
                f"{float(ht_r.get('top_k_dispersion_pct', 0.0)):.1f}% | "
                f"{int(ht_r.get('preventive_restock_dispatches', 0)):,} | "
                f"{int(sl_r.get('stop_loss_local_liquidations', 0)):,}/{float(sl_r.get('stop_loss_local_sold_qty', 0.0)):,.0f} | "
                f"{int(sl_r.get('stop_loss_relocation_dispatches', 0)):,}/{float(sl_r.get('stop_loss_relocation_qty', 0.0)):,.0f} | "
                f"{int(tp_r.get('dip_negative_count', 0))}/{int(tp_r.get('trader_count', 0))} ({float(tp_r.get('worst_trough_whole', 0.0)):,.0f}) | "
                f"{float(tp_r.get('total_net_profit_whole', 0.0)):+,.0f} ({float(tp_r.get('total_expected_trade_profit_whole', 0.0)):+,.0f}) | "
                f"{int(tp_r.get('total_ship_days', 0)):,} | "
                f"{float(tp_r.get('net_profit_per_ship_day', 0.0)):+.1f}元 / {float(tp_r.get('shipped_space_per_ship_day', 0.0)):.2f}格 |"
            )

        if sc_final_by_ship_type:
            lines.extend(
                [
                    "",
                    f"### 8.3 各船型單位船日裝運與預期毛利比較（期末第 `{final_day}` 天跨種子區間）",
                    "",
                    "| 船型 | 累積船日(船·日) | 累計預期交易毛利(元) | 日均單船預期毛利(元/船·日) | 日均單船裝運體積(格/船·日) |",
                    "|---|---:|---:|---:|---:|",
                ]
            )
            for st_r in sc_final_by_ship_type:
                lines.append(
                    f"| {st_r['name_zh_tw']} ({st_r['ship_type_id']}) | "
                    f"{_range_int_str(list(st_r['ship_days_range']))} | "
                    f"{_range_float_str(list(st_r['expected_trade_profit_whole_range']), digits=0, signed=True)} | "
                    f"{_range_float_str(list(st_r['expected_profit_per_ship_day_range']), digits=1, signed=True)} | "
                    f"{_range_float_str(list(st_r['shipped_space_per_ship_day_range']), digits=2)} |"
                )

    if l4b_summary is not None:
        l4b_rows = list(l4b_summary.get("per_seed_final", []))
        lines.extend(
            [
                "",
                "---",
                "",
                f"## 九、L4B 船體自然損耗與船塢維修跨種子對照（第 `{final_day}` 天）",
                "",
                (
                    f"- **獨立船塢錢包累計吸金**：`{_range_float_str(list(l4b_summary['dockyard_wallet_balance_whole_range']), digits=1)}` 元"
                    f"（佔 22 商水手薪 `{_range_float_str(list(l4b_summary['repair_cost_vs_crew_wage_pct_range']), digits=1)}%`）、"
                    f"**額外停塢佔總船日** `{_range_float_str(list(l4b_summary['extra_repair_ship_days_pct_range']), digits=2)}%`、"
                    f"**紅線強制進塢** `{_range_int_str(list(l4b_summary['mandatory_repair_events_range']))}` 次、"
                    f"**紅線被動掛帳急救** `{_range_int_str(list(l4b_summary['emergency_credit_repair_events_range']))}` 次"
                ),
                "",
                "| Seed | 船塢吸金(元) | 修船/水手薪% | 進塢(隊/艘) | 常規/紅線強制 | 周轉金暫緩 | 掛帳急救(次/元) | 最低/期末均耐久% | 黃燈降速趟 | 額外停塢船日(%) |",
                "|---:|---:|---:|---|---|---:|---|---|---:|---:|",
            ]
        )
        for lr in l4b_rows:
            lines.append(
                f"| {lr['seed']} | {float(lr.get('dockyard_wallet_balance_whole', 0.0)):,.1f} | "
                f"{float(lr.get('repair_cost_vs_crew_wage_pct', 0.0)):.1f}% | "
                f"{int(lr.get('repair_fleet_events', 0)):,}/{int(lr.get('repair_ship_events', 0)):,} | "
                f"{int(lr.get('routine_repair_events', 0)):,}/{int(lr.get('mandatory_repair_events', 0)):,} | "
                f"{int(lr.get('routine_repair_deferred_low_cash', 0)):,} | "
                f"{int(lr.get('emergency_credit_repair_events', 0)):,}/{float(lr.get('emergency_credit_total_whole', 0.0)):,.1f} | "
                f"{float(lr.get('min_observed_hull_pct', 100.0)):.1f}%/{float(lr.get('final_avg_hull_pct', 100.0)):.1f}% | "
                f"{int(lr.get('yellow_slowed_departures', 0)):,} | "
                f"{float(lr.get('extra_repair_ship_days', 0.0)):,.1f} ({float(lr.get('extra_repair_ship_days_pct', 0.0)):.2f}%) |"
            )

    if l4b2_summary is not None:
        l4b2_rows = list(l4b2_summary.get("per_seed_final", []))
        lines.extend(
            [
                "",
                "---",
                "",
                f"## 十、L4B.2 淺港駁船與獨立會計跨種子對照（第 `{final_day}` 天）",
                "",
                (
                    f"- **獨立駁船錢包累計吸金**：`{_range_float_str(list(l4b2_summary['lighterage_wallet_balance_whole_range']), digits=1)}` 元、"
                    f"**額外駁船停泊佔總船日** `{_range_float_str(list(l4b2_summary['extra_lighterage_ship_days_pct_range']), digits=2)}%`、"
                    f"**22 商毛利率** `{_range_float_str(list(l4b2_summary['traders_gross_margin_pct_range']), digits=1)}%`、"
                    f"**22 商營業純利率** `{_range_float_str(list(l4b2_summary['traders_operating_net_margin_pct_range']), digits=1)}%`"
                ),
                "",
                "| Seed | 駁船吸金(元) | 駁船次數 | 額外駁船船日(%) | 22商毛利率% | 22商純利率% | 現金對帳/歸屬誤差 | 會計記憶體(MB) |",
                "|---:|---:|---:|---:|---:|---:|---|---:|",
            ]
        )
        for lr2 in l4b2_rows:
            gm_v = lr2.get("traders_gross_margin_pct")
            nm_v = lr2.get("traders_operating_net_margin_pct")
            gm_s = f"{float(gm_v):.1f}%" if isinstance(gm_v, (int, float)) else "N/A"
            nm_s = f"{float(nm_v):.1f}%" if isinstance(nm_v, (int, float)) else "N/A"
            lines.append(
                f"| {lr2['seed']} | {float(lr2.get('lighterage_wallet_balance_whole', 0.0)):,.1f} | "
                f"{int(lr2.get('lighterage_events', 0)):,} | "
                f"{float(lr2.get('extra_lighterage_ship_days', 0.0)):,.1f} ({float(lr2.get('extra_lighterage_ship_days_pct', 0.0)):.2f}%) | "
                f"{gm_s} | {nm_s} | "
                f"{int(lr2.get('accounting_cash_reconcile_max_diff_raw', 0))}/{int(lr2.get('fleet_to_trader_pnl_max_diff_raw', 0))} | "
                f"{float(lr2.get('accounting_engine_memory_mb', 0.0)):.4f} |"
            )

    lines.extend(["", "### 自動驗收警訊清單", ""])
    if anomaly_flags:
        for flag in anomaly_flags:
            lines.append(f"- {flag}")
    else:
        lines.append("- 全數隨機種子與全里程碑皆未檢出任何紅線誤差、工坊乒乓、卡死工地、長期飢荒或商隊虧損警訊。")
    lines.append("")

    return summary_payload, "\n".join(lines)


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="彙整《白銀世紀》L3B 多種子長期體檢 JSON 產出跨年期對照總表"
    )
    parser.add_argument("--input-dir", type=Path, required=True)
    parser.add_argument("--output-md", type=Path, required=True)
    parser.add_argument("--output-json", type=Path, required=True)
    parser.add_argument("--actions-run-url", type=str, default="")
    return parser


def main() -> int:
    args = _build_arg_parser().parse_args()
    json_paths = sorted(args.input_dir.rglob(SEED_FILE_GLOB))
    if not json_paths:
        raise FileNotFoundError(
            f"No matching seed JSON files ({SEED_FILE_GLOB}) under {args.input_dir}"
        )
    reports: list[dict[str, Any]] = [
        json.loads(p.read_text(encoding="utf-8")) for p in json_paths
    ]
    summary, md_text = summarize_long_horizon_reports(
        reports, actions_run_url=args.actions_run_url
    )
    args.output_md.parent.mkdir(parents=True, exist_ok=True)
    args.output_md.write_text(md_text, encoding="utf-8")
    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(
        json.dumps(summary, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(md_text)
    if not summary["acceptance_criteria"]["red_lines_zero_regression"]:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
