#!/usr/bin/env python3
"""G41-P1 離線平衡診斷分析工具（純 Python 標準庫）。

相容 Schema v2 與 Schema v3 JSONL 審計日誌，產出 5 張 CPA 級診斷表：
1. 開局產銷平衡矩陣（20 貨總日產 vs 總日耗、淨盈餘／缺口與特產分佈）
2. 產地滯銷與缺料停工 Top 20（price_bps_of_base <= 6500 與 ws_idle_input_count > 0）
3. 21 條官督漕船績效體檢表（運量、滿載率、空跑率、毛利與雙端非米鹽滯銷品對照）
4. 玩家 vs 競爭 AI 對標拆解（現金、淨值、艙容、累計毛利、平均單趟利潤、虧損率、商引成長、玩家情報齡分佈）
5. 跨港極端價差熱點（離線計算同日價差 >= 150% 之城對與貨品）

用法：
  python tools/analyze_balance_log.py <path/to/log.jsonl> [--out-md <report.md>]
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import sys
from typing import Any

# ---------------------------------------------------------------- 具名閾值常數
BPS_DENOM = 10000
GLUT_PRICE_BPS_THRESHOLD = 6500
EXTREME_SPREAD_NUM = 3  # 150% = 3 / 2
EXTREME_SPREAD_DEN = 2
TOP_N_DIAGNOSTIC = 20
STAPLE_GOODS = frozenset({"rice", "salt"})
DEFAULT_MONEY_SCALE = 100
DEFAULT_QTY_SCALE = 1000
INFINITE_DOS_SENTINEL = 9999

# Schema v3 city_economy_snapshot goods_matrix 預設欄位索引
COL_STOCK = 0
COL_PROD = 1
COL_RES_CONS = 2
COL_WS_CONS = 3
COL_DOS = 4
COL_PRICE_BPS = 5
COL_WS_IDLE = 6


def _fmt_silver(raw: int, money_scale: int) -> str:
    scale = max(1, money_scale)
    return f"{raw / scale:,.2f}"


def _fmt_qty(raw: int, qty_scale: int) -> str:
    scale = max(1, qty_scale)
    return f"{raw / scale:,.1f}"


def _fmt_pct_bps(bps: int) -> str:
    return f"{bps / 100.0:.1f}%"


def _fmt_ratio(num: int, den: int) -> str:
    if den <= 0:
        return "0.0%"
    return f"{(num * 100.0) / den:.1f}%"


def _md_table(headers: list[str], rows: list[list[str]]) -> str:
    if not rows:
        return "_（無資料）_\n"
    sep = ["---"] * len(headers)
    lines = [
        "| " + " | ".join(headers) + " |",
        "| " + " | ".join(sep) + " |",
    ]
    for r in rows:
        lines.append("| " + " | ".join(str(c) for c in r) + " |")
    return "\n".join(lines) + "\n"


def _load_log(path: Path) -> dict[str, Any]:
    data: dict[str, Any] = {
        "schema_version": 2,
        "money_scale": DEFAULT_MONEY_SCALE,
        "qty_scale": DEFAULT_QTY_SCALE,
        "session_init": None,
        "world_baseline": None,
        "economy_snapshots": [],
        "capacity_audits": [],
        "period_benchmarks": [],
        "monthly_audits": [],
        "ai_trades": [],
        "player_trades": [],
        "player_actions": [],
        "ai_shipyard": [],
        "ai_industry": [],
        "total_lines": 0,
        "parse_errors": 0,
    }
    with path.open("r", encoding="utf-8") as fh:
        for raw_line in fh:
            line = raw_line.strip()
            if not line:
                continue
            data["total_lines"] += 1
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                data["parse_errors"] += 1
                continue
            if not isinstance(obj, dict):
                data["parse_errors"] += 1
                continue
            ev = obj.get("ev", "")
            if ev == "session_init":
                data["session_init"] = obj
                data["schema_version"] = int(obj.get("schema_version", 2))
                data["money_scale"] = max(1, int(obj.get("money_scale", DEFAULT_MONEY_SCALE)))
                data["qty_scale"] = max(1, int(obj.get("qty_scale", DEFAULT_QTY_SCALE)))
            elif ev == "world_baseline":
                data["world_baseline"] = obj
            elif ev == "city_economy_snapshot":
                data["economy_snapshots"].append(obj)
            elif ev == "shipping_capacity_audit":
                data["capacity_audits"].append(obj)
            elif ev == "period_benchmark":
                data["period_benchmarks"].append(obj)
            elif ev == "monthly_silver_audit":
                data["monthly_audits"].append(obj)
            elif ev == "ai_trade":
                data["ai_trades"].append(obj)
            elif ev == "player_trade":
                data["player_trades"].append(obj)
            elif ev == "player_action":
                data["player_actions"].append(obj)
            elif ev == "ai_shipyard":
                data["ai_shipyard"].append(obj)
            elif ev == "ai_industry":
                data["ai_industry"].append(obj)
    return data


def _resolve_column_indices(baseline: dict[str, Any] | None) -> dict[str, int]:
    default = {
        "stock_raw": COL_STOCK,
        "daily_prod_raw": COL_PROD,
        "daily_res_cons_raw": COL_RES_CONS,
        "daily_ws_cons_raw": COL_WS_CONS,
        "dos_days": COL_DOS,
        "price_bps_of_base": COL_PRICE_BPS,
        "ws_idle_input_count": COL_WS_IDLE,
    }
    if not baseline:
        return default
    cols = baseline.get("schema_columns")
    if isinstance(cols, list) and cols:
        return {str(name): idx for idx, name in enumerate(cols)}
    return default


def _section_1_supply_demand(data: dict[str, Any]) -> tuple[str, list[str]]:
    baseline = data["world_baseline"]
    snaps = data["economy_snapshots"]
    qs = data["qty_scale"]
    title = "## 1. 開局產銷平衡矩陣"
    if not baseline or not snaps:
        note = "Schema v2 日誌不含 `world_baseline` 或 `city_economy_snapshot`，略過開局產銷平衡矩陣。"
        return f"{title}\n\n{note}\n", [f"[表1] {note}"]

    cities_order: list[str] = list(baseline.get("cities_order", []))
    goods_order: list[str] = list(baseline.get("goods_order", []))
    cities_info: dict[str, Any] = baseline.get("cities", {})
    col = _resolve_column_indices(baseline)
    first_snap = sorted(snaps, key=lambda x: int(x.get("day", 0)))[0]
    snap_day = int(first_snap.get("day", 0))
    matrix = first_snap.get("goods_matrix", [])

    spec_ports_by_good: dict[str, list[str]] = defaultdict(list)
    for cid in cities_order:
        cinfo = cities_info.get(cid, {})
        for gid in cinfo.get("specialties", []):
            spec_ports_by_good[str(gid)].append(cid)

    rows: list[list[str]] = []
    deficit_goods: list[str] = []
    surplus_goods: list[str] = []
    for gi, gid in enumerate(goods_order):
        tot_prod = 0
        tot_res = 0
        tot_ws = 0
        for ci in range(len(cities_order)):
            if ci >= len(matrix) or gi >= len(matrix[ci]):
                continue
            cell = matrix[ci][gi]
            tot_prod += int(cell[col["daily_prod_raw"]])
            tot_res += int(cell[col["daily_res_cons_raw"]])
            tot_ws += int(cell[col["daily_ws_cons_raw"]])
        tot_dem = tot_res + tot_ws
        net = tot_prod - tot_dem
        if net < 0:
            deficit_goods.append(gid)
        elif net > 0:
            surplus_goods.append(gid)
        specs = spec_ports_by_good.get(gid, [])
        spec_txt = ", ".join(specs) if specs else "無"
        rows.append([
            gid,
            _fmt_qty(tot_prod, qs),
            _fmt_qty(tot_res, qs),
            _fmt_qty(tot_ws, qs),
            _fmt_qty(tot_dem, qs),
            _fmt_qty(net, qs),
            str(len(specs)),
            spec_txt,
        ])

    headers = ["貨品", "總日產", "居民日耗", "工坊日耗", "總日耗", "淨盈餘／缺口", "特產港數", "特產港清單"]
    md = f"{title}（基準快照 Day {snap_day}）\n\n" + _md_table(headers, rows)
    summary = [
        f"[表1] 開局產銷平衡（Day {snap_day}, 貨品 {len(goods_order)} 項）：盈餘 {len(surplus_goods)} 項、缺口 {len(deficit_goods)} 項"
        + (f"（缺口品：{', '.join(deficit_goods[:8])}）" if deficit_goods else "")
    ]
    return md, summary


def _section_2_glut_and_starvation(data: dict[str, Any]) -> tuple[str, list[str], dict[str, set[str]]]:
    baseline = data["world_baseline"]
    snaps = data["economy_snapshots"]
    qs = data["qty_scale"]
    title = "## 2. 產地滯銷與缺料停工 Top 20"
    non_staple_gluts_by_port: dict[str, set[str]] = defaultdict(set)
    if not baseline or not snaps:
        note = "Schema v2 日誌不含 `city_economy_snapshot`，略過產地滯銷與缺料停工分析。"
        return f"{title}\n\n{note}\n", [f"[表2] {note}"], non_staple_gluts_by_port

    cities_order: list[str] = list(baseline.get("cities_order", []))
    goods_order: list[str] = list(baseline.get("goods_order", []))
    col = _resolve_column_indices(baseline)
    n_snaps = max(1, len(snaps))

    glut_stats: dict[tuple[str, str], dict[str, int]] = {}
    idle_stats: dict[tuple[str, str], dict[str, int]] = {}

    for snap in snaps:
        matrix = snap.get("goods_matrix", [])
        for ci, cid in enumerate(cities_order):
            if ci >= len(matrix):
                continue
            row = matrix[ci]
            for gi, gid in enumerate(goods_order):
                if gi >= len(row):
                    continue
                cell = row[gi]
                stock = int(cell[col["stock_raw"]])
                dos = int(cell[col["dos_days"]])
                px_bps = int(cell[col["price_bps_of_base"]])
                ws_idle = int(cell[col["ws_idle_input_count"]])
                if px_bps > 0 and px_bps <= GLUT_PRICE_BPS_THRESHOLD:
                    key = (cid, gid)
                    rec = glut_stats.setdefault(key, {"hits": 0, "sum_bps": 0, "min_bps": px_bps, "sum_dos": 0, "sum_stock": 0})
                    rec["hits"] += 1
                    rec["sum_bps"] += px_bps
                    rec["min_bps"] = min(rec["min_bps"], px_bps)
                    rec["sum_dos"] += dos
                    rec["sum_stock"] += stock
                    if gid not in STAPLE_GOODS:
                        non_staple_gluts_by_port[cid].add(gid)
                if ws_idle > 0:
                    key = (cid, gid)
                    rec_i = idle_stats.setdefault(key, {"hits": 0, "sum_idle": 0, "max_idle": 0, "sum_stock": 0})
                    rec_i["hits"] += 1
                    rec_i["sum_idle"] += ws_idle
                    rec_i["max_idle"] = max(rec_i["max_idle"], ws_idle)
                    rec_i["sum_stock"] += stock

    glut_sorted = sorted(
        glut_stats.items(),
        key=lambda kv: (-kv[1]["hits"], kv[1]["sum_bps"] / max(1, kv[1]["hits"]), kv[0]),
    )[:TOP_N_DIAGNOSTIC]
    glut_rows = [
        [
            cid,
            gid,
            f"{rec['hits']}/{n_snaps}",
            _fmt_pct_bps(round(rec["sum_bps"] / max(1, rec["hits"]))),
            _fmt_pct_bps(rec["min_bps"]),
            f"{round(rec['sum_dos'] / max(1, rec['hits']))} 日" if round(rec["sum_dos"] / max(1, rec["hits"])) < INFINITE_DOS_SENTINEL else "無消耗",
            _fmt_qty(round(rec["sum_stock"] / max(1, rec["hits"])), qs),
        ]
        for (cid, gid), rec in glut_sorted
    ]

    idle_sorted = sorted(
        idle_stats.items(),
        key=lambda kv: (-kv[1]["sum_idle"], -kv[1]["hits"], kv[0]),
    )[:TOP_N_DIAGNOSTIC]
    idle_rows = [
        [
            cid,
            gid,
            f"{rec['hits']}/{n_snaps}",
            str(rec["max_idle"]),
            f"{rec['sum_idle'] / max(1, rec['hits']):.2f}",
            _fmt_qty(round(rec["sum_stock"] / max(1, rec["hits"])), qs),
        ]
        for (cid, gid), rec in idle_sorted
    ]

    md_parts = [
        f"{title}\n",
        f"### 2A. 滯銷壓港（市價 ≤ {GLUT_PRICE_BPS_THRESHOLD / 100:.0f}% 基準價）Top {TOP_N_DIAGNOSTIC}\n",
        _md_table(["港口", "貨品", "命中快照", "均價比", "最低價比", "平均庫存天數", "平均庫存"], glut_rows),
        f"\n### 2B. 缺原料停工工坊（`ws_idle_input_count > 0`）Top {TOP_N_DIAGNOSTIC}\n",
        _md_table(["港口", "產出貨品", "命中快照", "單次最高停工房數", "平均停工房數", "平均庫存"], idle_rows),
    ]
    summary = [
        f"[表2] 滯銷壓港組合 {len(glut_stats)} 組（Top1: "
        + (f"{glut_sorted[0][0][0]}×{glut_sorted[0][0][1]} 均價 {_fmt_pct_bps(round(glut_sorted[0][1]['sum_bps'] / glut_sorted[0][1]['hits']))}" if glut_sorted else "無")
        + f"）；缺料停工組合 {len(idle_stats)} 組"
    ]
    return "\n".join(md_parts), summary, non_staple_gluts_by_port


def _section_3_official_staple(
    data: dict[str, Any],
    non_staple_gluts_by_port: dict[str, set[str]],
) -> tuple[str, list[str]]:
    title = "## 3. 21 條官督漕船績效體檢表"
    ms = data["money_scale"]
    qs = data["qty_scale"]
    init = data["session_init"] or {}
    baseline = data["world_baseline"]

    official_meta: dict[str, dict[str, Any]] = {}
    for r in init.get("rivals", []):
        if r.get("actor_tier") == "official_staple":
            aid = str(r.get("account_id", ""))
            official_meta[aid] = {
                "firm_name": str(r.get("firm_name", aid)),
                "origin_port": str(r.get("home_port", "")),
                "dest_port": "",
                "total_cargo_cap_raw": 0,
            }
    if baseline:
        for fl in baseline.get("fleets", {}).get("official_staple", []):
            aid = str(fl.get("account_id", ""))
            rec = official_meta.setdefault(aid, {"firm_name": aid, "origin_port": "", "dest_port": "", "total_cargo_cap_raw": 0})
            rec["origin_port"] = str(fl.get("origin_port", rec["origin_port"]))
            rec["dest_port"] = str(fl.get("dest_port", rec["dest_port"]))
            rec["total_cargo_cap_raw"] = int(fl.get("total_cargo_cap_raw", 0))

    agg: dict[str, dict[str, int]] = {
        aid: {
            "qty_moved_raw": 0,
            "trade_count": 0,
            "realized_pnl_raw": 0,
            "lf_sum": 0,
            "lf_cnt": 0,
            "empty_leg_count": 0,
            "sailing_ticks": 0,
            "docked_ticks": 0,
        }
        for aid in official_meta
    }

    cap_audits = data["capacity_audits"]
    if cap_audits:
        for ca in cap_audits:
            groups = ca.get("groups", {})
            for aid, g in groups.items():
                if aid not in agg:
                    continue
                rec = agg[aid]
                rec["qty_moved_raw"] += int(g.get("qty_moved_raw", 0))
                rec["trade_count"] += int(g.get("trade_count", 0))
                rec["realized_pnl_raw"] += int(g.get("realized_pnl_raw", 0))
                lf = int(g.get("avg_load_factor_bps", 0))
                if lf > 0 or int(g.get("sailing_ticks", 0)) > 0:
                    rec["lf_sum"] += lf
                    rec["lf_cnt"] += 1
                rec["empty_leg_count"] += int(g.get("empty_leg_count", 0))
                rec["sailing_ticks"] += int(g.get("sailing_ticks", 0))
                rec["docked_ticks"] += int(g.get("docked_ticks", 0))
    else:
        # Schema v2 fallback: aggregate directly from ai_trade
        for tr in data["ai_trades"]:
            aid = str(tr.get("account_id", ""))
            if aid not in agg:
                continue
            rec = agg[aid]
            rec["trade_count"] += 1
            if tr.get("action") == "sell":
                rec["qty_moved_raw"] += int(tr.get("qty_raw", 0))
                rec["realized_pnl_raw"] += int(tr.get("realized_pnl_raw", 0))

    rows: list[list[str]] = []
    redundant_cnt = 0
    expand_cnt = 0
    for aid in sorted(official_meta):
        meta = official_meta[aid]
        rec = agg[aid]
        p_a = meta["origin_port"]
        p_b = meta["dest_port"]
        route_str = f"{p_a}↔{p_b}" if p_b else p_a
        avg_lf_bps = round(rec["lf_sum"] / rec["lf_cnt"]) if rec["lf_cnt"] > 0 else 0
        s_ticks = rec["sailing_ticks"]
        d_ticks = rec["docked_ticks"]
        empty_rate_txt = "—"
        if s_ticks + d_ticks > 0:
            est_legs = max(rec["empty_leg_count"], rec["trade_count"] // 2, 1)
            empty_rate_txt = _fmt_ratio(rec["empty_leg_count"], est_legs) if rec["empty_leg_count"] > 0 else "0.0%"
        gluts = sorted(non_staple_gluts_by_port.get(p_a, set()) | non_staple_gluts_by_port.get(p_b, set()))
        if rec["qty_moved_raw"] == 0 and not gluts:
            tag = "冗餘線"
            redundant_cnt += 1
        elif gluts and (rec["qty_moved_raw"] == 0 or avg_lf_bps < 5000):
            tag = "待拓品類線"
            expand_cnt += 1
        elif rec["qty_moved_raw"] == 0:
            tag = "冗餘線"
            redundant_cnt += 1
        else:
            tag = "正常運轉"
        rows.append([
            aid,
            meta["firm_name"],
            route_str,
            _fmt_qty(rec["qty_moved_raw"], qs),
            _fmt_pct_bps(avg_lf_bps) if cap_audits else "（v2 無數據）",
            empty_rate_txt if cap_audits else "（v2 無數據）",
            _fmt_silver(rec["realized_pnl_raw"], ms),
            ", ".join(gluts[:6]) if gluts else "無",
            tag,
        ])

    headers = ["帳戶", "商號", "航線", "運量", "滿載率", "空跑率(估)", "毛利(兩)", "雙端非米鹽滯銷品", "診斷標註"]
    src_note = "資料源：`shipping_capacity_audit`（v3）" if cap_audits else "資料源：`ai_trade`（v2 相容回退，無航行／空跑率欄位）"
    md = f"{title}\n\n{src_note}\n\n" + _md_table(headers, rows)
    summary = [
        f"[表3] 官督漕船 {len(official_meta)} 條：冗餘線 {redundant_cnt} 條、待拓品類線 {expand_cnt} 條、正常運轉 {len(official_meta) - redundant_cnt - expand_cnt} 條"
    ]
    return md, summary


def _section_4_player_vs_rivals(data: dict[str, Any]) -> tuple[str, list[str]]:
    title = "## 4. 玩家 vs 競爭 AI 對標拆解"
    ms = data["money_scale"]
    qs = data["qty_scale"]
    init = data["session_init"] or {}
    firm_names: dict[str, str] = {}
    official_ids: set[str] = set()
    for r in init.get("rivals", []):
        aid = str(r.get("account_id", ""))
        firm_names[aid] = str(r.get("firm_name", aid))
        if r.get("actor_tier") == "official_staple":
            official_ids.add(aid)

    # Aggregate AI trade stats for v2 fallback or per-trip detail
    trade_sells: dict[str, list[int]] = defaultdict(lambda: [0, 0, 0])  # [sells, loss_sells, pnl_sum]
    for tr in data["ai_trades"]:
        if tr.get("action") == "sell":
            aid = str(tr.get("account_id", ""))
            pnl = int(tr.get("realized_pnl_raw", 0))
            t = trade_sells[aid]
            t[0] += 1
            if pnl < 0:
                t[1] += 1
            t[2] += pnl

    player_buys_age = Counter()
    for pt in data["player_trades"]:
        if pt.get("action") == "buy":
            age = int(pt.get("intel_age_days", 0))
            if age == 0:
                bucket = "0 日（即時）"
            elif age <= 3:
                bucket = "1~3 日"
            elif age <= 7:
                bucket = "4~7 日"
            elif age <= 15:
                bucket = "8~15 日"
            else:
                bucket = "16+ 日"
            player_buys_age[bucket] += 1

    benchmarks = sorted(data["period_benchmarks"], key=lambda x: int(x.get("day", 0)))
    rows: list[list[str]] = []
    if benchmarks:
        first_b = {str(a["account_id"]): a for a in benchmarks[0].get("accounts", [])}
        last_b = benchmarks[-1]
        bench_day = int(last_b.get("day", 0))
        for a in last_b.get("accounts", []):
            aid = str(a.get("account_id", ""))
            tier = str(a.get("actor_tier", "rival"))
            cash = int(a.get("cash_raw", 0))
            nw = int(a.get("net_worth_raw", 0))
            cap = int(a.get("total_cargo_cap_raw", 0))
            cum_pnl = int(a.get("cum_realized_pnl_raw", 0))
            sells = int(a.get("sells_count", 0))
            losses = int(a.get("loss_sells_count", 0))
            stand_now = int(a.get("total_standing_pts", 0))
            stand_delta = stand_now - int(first_b.get(aid, {}).get("total_standing_pts", 0))
            avg_pnl = round(cum_pnl / sells) if sells > 0 else 0
            label = f"{aid}（玩家）" if tier == "player" else f"{aid}（{firm_names.get(aid, aid)}）"
            rows.append([
                label,
                _fmt_silver(cash, ms),
                _fmt_silver(nw, ms),
                _fmt_qty(cap, qs),
                _fmt_silver(cum_pnl, ms),
                _fmt_silver(avg_pnl, ms),
                f"{sells}（{_fmt_ratio(losses, sells)}）",
                f"{stand_now}（+{stand_delta}）" if stand_delta >= 0 else f"{stand_now}（{stand_delta}）",
            ])
        src_note = f"資料源：`period_benchmark` Day {bench_day}（v3）"
    else:
        # Schema v2 fallback: use latest monthly_silver_audit
        monthly = sorted(data["monthly_audits"], key=lambda x: int(x.get("period_end_day", 0)))
        if monthly:
            last_day = int(monthly[-1].get("period_end_day", 0))
            for ma in monthly:
                if int(ma.get("period_end_day", 0)) != last_day:
                    continue
                aid = str(ma.get("account_id", ""))
                if aid in official_ids:
                    continue
                sells, losses, pnl_sum = trade_sells[aid]
                avg_pnl = round(pnl_sum / sells) if sells > 0 else 0
                rows.append([
                    f"{aid}（{firm_names.get(aid, aid)}）",
                    _fmt_silver(int(ma.get("actual_closing_silver_raw", 0)), ms),
                    _fmt_silver(int(ma.get("net_worth_raw", 0)), ms),
                    "（v2 無）",
                    _fmt_silver(pnl_sum, ms),
                    _fmt_silver(avg_pnl, ms),
                    f"{sells}（{_fmt_ratio(losses, sells)}）",
                    "（v2 無）",
                ])
            src_note = f"資料源：`monthly_silver_audit` Day {last_day}（v2 相容回退）"
        else:
            src_note = "無 `period_benchmark` 或 `monthly_silver_audit` 紀錄。"

    age_order = ["0 日（即時）", "1~3 日", "4~7 日", "8~15 日", "16+ 日"]
    age_rows = [[b, str(player_buys_age[b])] for b in age_order if player_buys_age[b] > 0]
    md = (
        f"{title}\n\n{src_note}\n\n"
        + _md_table(["商號", "現金(兩)", "淨值(兩)", "艙容(格)", "累計毛利(兩)", "均趟利潤(兩)", "賣出(虧損率)", "商引(成長)"], rows)
        + "\n### 4B. 玩家採買情報齡分佈\n\n"
        + (_md_table(["情報齡區間", "採買筆數"], age_rows) if age_rows else "_（無玩家採買紀錄）_\n")
    )
    total_p_buys = sum(player_buys_age.values())
    summary = [f"[表4] 對標帳戶 {len(rows)} 家；玩家採買 {total_p_buys} 筆（{src_note}）"]
    return md, summary


def _section_5_extreme_spreads(data: dict[str, Any]) -> tuple[str, list[str]]:
    title = "## 5. 跨港極端價差熱點（離線計算，價差 ≥ 150%）"
    baseline = data["world_baseline"]
    snaps = data["economy_snapshots"]
    qs = data["qty_scale"]
    if not baseline or not snaps:
        note = "Schema v2 日誌不含 `city_economy_snapshot`，略過離線跨港極端價差掃描。"
        return f"{title}\n\n{note}\n", [f"[表5] {note}"]

    cities_order: list[str] = list(baseline.get("cities_order", []))
    goods_order: list[str] = list(baseline.get("goods_order", []))
    col = _resolve_column_indices(baseline)

    hotspots: list[tuple[int, int, int, str, str, str, int, int, int, int]] = []
    # (ratio_x100, day, high_bps - low_bps, gid, low_cid, high_cid, low_stock, high_stock, low_bps, high_bps)
    for snap in snaps:
        day = int(snap.get("day", 0))
        matrix = snap.get("goods_matrix", [])
        for gi, gid in enumerate(goods_order):
            city_pts: list[tuple[int, int, str]] = []
            for ci, cid in enumerate(cities_order):
                if ci >= len(matrix) or gi >= len(matrix[ci]):
                    continue
                cell = matrix[ci][gi]
                px_bps = int(cell[col["price_bps_of_base"]])
                if px_bps > 0:
                    city_pts.append((px_bps, int(cell[col["stock_raw"]]), cid))
            if len(city_pts) < 2:
                continue
            city_pts.sort(key=lambda x: x[0])
            low_bps, low_stock, low_cid = city_pts[0]
            high_bps, high_stock, high_cid = city_pts[-1]
            if high_bps * EXTREME_SPREAD_DEN >= low_bps * EXTREME_SPREAD_NUM:
                ratio_x100 = round((high_bps * 100) / max(1, low_bps))
                hotspots.append((ratio_x100, day, high_bps - low_bps, gid, low_cid, high_cid, low_stock, high_stock, low_bps, high_bps))

    hotspots.sort(key=lambda x: (-x[0], -x[2], x[1], x[3]))
    top = hotspots[:TOP_N_DIAGNOSTIC]
    rows = [
        [
            f"Day {day}",
            gid,
            f"{low_cid}（{_fmt_pct_bps(low_bps)}）",
            _fmt_qty(low_stock, qs),
            f"{high_cid}（{_fmt_pct_bps(high_bps)}）",
            _fmt_qty(high_stock, qs),
            f"{ratio_x100 / 100.0:.2f}×",
        ]
        for ratio_x100, day, _diff, gid, low_cid, high_cid, low_stock, high_stock, low_bps, high_bps in top
    ]
    md = f"{title}\n\n共檢出 {len(hotspots)} 組同日極端價差貨品（列出 Top {TOP_N_DIAGNOSTIC}）。\n\n" + _md_table(
        ["日期", "貨品", "最低價港（相對基準）", "起運港庫存", "最高價港（相對基準）", "目標港庫存", "價差倍數"],
        rows,
    )
    summary = [
        f"[表5] 跨港極端價差（≥150%）：共 {len(hotspots)} 組"
        + (f"（最高：{top[0][3]} Day {top[0][1]} {top[0][4]}→{top[0][5]} {top[0][0] / 100.0:.2f}×）" if top else "")
    ]
    return md, summary


def _section_6_ai_intel_and_goods(data: dict[str, Any]) -> tuple[str, list[str]]:
    title = "## 6. AI 情報來源歸因與商品獲利結構（G43-P2）"
    trades = data["ai_trades"]
    if not trades:
        note = "無 `ai_trade` 紀錄。"
        return f"{title}\n\n{note}\n", [f"[表6] {note}"]

    ms = data["money_scale"]
    buckets: dict[str, list[dict[str, Any]]] = {
        "all": [],
        "rival_cross_port_buy_all": [],
        "rival_cross_port_buy_tramp": [],
        "rival_cross_port_buy_liner": [],
        "official_staple": [],
        "local_spot_sell_or_wh": [],
    }
    pnl_by_good: dict[str, int] = defaultdict(int)
    sells_by_good: dict[str, int] = defaultdict(int)
    total_rival_pnl = 0
    for tr in trades:
        aid = str(tr.get("account_id", ""))
        fid = str(tr.get("fleet_id", ""))
        act = str(tr.get("action", ""))
        is_off = aid.startswith("official_staple_")
        is_liner = bool(tr.get("is_liner", False))
        buckets["all"].append(tr)
        if is_off:
            buckets["official_staple"].append(tr)
        elif fid and act == "buy":
            buckets["rival_cross_port_buy_all"].append(tr)
            if is_liner:
                buckets["rival_cross_port_buy_liner"].append(tr)
            else:
                buckets["rival_cross_port_buy_tramp"].append(tr)
        else:
            buckets["local_spot_sell_or_wh"].append(tr)
        if (not is_off) and act == "sell":
            gid = str(tr.get("good_id", ""))
            pnl = int(tr.get("realized_pnl_raw", 0))
            pnl_by_good[gid] += pnl
            sells_by_good[gid] += 1
            total_rival_pnl += pnl

    labels = [
        ("all", "全部 ai_trade"),
        ("rival_cross_port_buy_all", "宿敵跨港買入（合計）"),
        ("rival_cross_port_buy_tramp", "宿敵跨港買入（散商）"),
        ("rival_cross_port_buy_liner", "宿敵跨港買入（專線）"),
        ("official_staple", "官辦漕運"),
        ("local_spot_sell_or_wh", "本地賣出／私倉現貨"),
    ]
    src_keys = ("live", "owner_ledger", "port_ledger", "unknown_fallback", "fog_blind")
    intel_rows: list[list[str]] = []
    for key, label in labels:
        items = buckets[key]
        cnt = len(items)
        c_src = Counter(str(x.get("intel_source", "unknown_fallback")) for x in items)
        age_sum = sum(int(x.get("intel_age_days", 0)) for x in items)
        avg_age = f"{age_sum / cnt:.1f} 日" if cnt > 0 else "—"
        intel_rows.append([
            label,
            str(cnt),
            *[_fmt_ratio(c_src.get(sk, 0), cnt) for sk in src_keys],
            avg_age,
        ])

    good_sorted = sorted(pnl_by_good.items(), key=lambda kv: (-kv[1], kv[0]))[:12]
    good_rows = [
        [
            gid,
            str(sells_by_good[gid]),
            _fmt_silver(pnl, ms),
            _fmt_ratio(pnl, total_rival_pnl) if total_rival_pnl > 0 else "—",
        ]
        for gid, pnl in good_sorted
    ]

    md_parts = [
        f"{title}\n",
        "### 6A. 各通道情報來源分布\n",
        _md_table(
            ["通道", "筆數", "live", "owner_ledger", "port_ledger", "unknown_fallback", "fog_blind", "平均情報齡"],
            intel_rows,
        ),
        "\n### 6B. 宿敵商號累計已實現毛利 Top 12 商品\n",
        _md_table(["貨品", "賣出筆數", "累計毛利（兩）", "佔宿敵總毛利比"], good_rows),
    ]
    all_c = Counter(str(x.get("intel_source", "unknown_fallback")) for x in buckets["all"])
    xb_c = Counter(str(x.get("intel_source", "unknown_fallback")) for x in buckets["rival_cross_port_buy_all"])
    n_all = len(buckets["all"])
    n_xb = len(buckets["rival_cross_port_buy_all"])
    top_g_txt = (
        f"{good_sorted[0][0]} {_fmt_silver(good_sorted[0][1], ms)} 兩"
        + (f"（{_fmt_ratio(good_sorted[0][1], total_rival_pnl)}）" if total_rival_pnl > 0 else "")
        if good_sorted
        else "無"
    )
    summary = [
        f"[表6] 全部 ai_trade live={_fmt_ratio(all_c.get('live', 0), n_all)}、"
        f"跨港買入({n_xb}筆) live={_fmt_ratio(xb_c.get('live', 0), n_xb)} "
        f"owner={_fmt_ratio(xb_c.get('owner_ledger', 0), n_xb)} "
        f"port={_fmt_ratio(xb_c.get('port_ledger', 0), n_xb)} "
        f"fallback={_fmt_ratio(xb_c.get('unknown_fallback', 0), n_xb)}；"
        f"Top1 獲利商品：{top_g_txt}"
    ]
    return "\n".join(md_parts), summary


def analyze_log(log_path: Path) -> tuple[str, str]:
    data = _load_log(log_path)
    sec1_md, sec1_sum = _section_1_supply_demand(data)
    sec2_md, sec2_sum, gluts = _section_2_glut_and_starvation(data)
    sec3_md, sec3_sum = _section_3_official_staple(data, gluts)
    sec4_md, sec4_sum = _section_4_player_vs_rivals(data)
    sec5_md, sec5_sum = _section_5_extreme_spreads(data)
    sec6_md, sec6_sum = _section_6_ai_intel_and_goods(data)

    header = (
        f"# 《白銀世紀》平衡診斷報告（Schema v{data['schema_version']}）\n\n"
        f"- 來源檔案：`{log_path}`\n"
        f"- 有效行數：{data['total_lines'] - data['parse_errors']} / {data['total_lines']}（解析錯誤：{data['parse_errors']}）\n"
        f"- 事件摘要：`world_baseline`={1 if data['world_baseline'] else 0}, "
        f"`city_economy_snapshot`={len(data['economy_snapshots'])}, "
        f"`shipping_capacity_audit`={len(data['capacity_audits'])}, "
        f"`period_benchmark`={len(data['period_benchmarks'])}, "
        f"`ai_trade`={len(data['ai_trades'])}, "
        f"`player_trade`={len(data['player_trades'])}, "
        f"`player_action`={len(data['player_actions'])}, "
        f"`monthly_silver_audit`={len(data['monthly_audits'])}\n"
    )
    report_md = "\n\n".join([header, sec1_md, sec2_md, sec3_md, sec4_md, sec5_md, sec6_md]) + "\n"
    stdout_summary = "\n".join([
        f"=== 平衡診斷摘要：{log_path.name} (Schema v{data['schema_version']}, {data['total_lines']} 行, 錯誤 {data['parse_errors']}) ===",
        *sec1_sum,
        *sec2_sum,
        *sec3_sum,
        *sec4_sum,
        *sec5_sum,
        *sec6_sum,
    ])
    return report_md, stdout_summary


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Project-Silver 離線平衡診斷分析工具（相容 Schema v2 / v3）")
    parser.add_argument("log_path", type=Path, help="審計日誌 .jsonl 檔案路徑")
    parser.add_argument("--out-md", type=Path, default=None, help="可選：輸出完整 Markdown 診斷報告路徑")
    args = parser.parse_args(argv)

    if not args.log_path.is_file():
        print(f"[ERROR] 找不到日誌檔案：{args.log_path}", file=sys.stderr)
        return 1

    report_md, stdout_summary = analyze_log(args.log_path)
    print(stdout_summary)
    if args.out_md is not None:
        args.out_md.parent.mkdir(parents=True, exist_ok=True)
        args.out_md.write_text(report_md, encoding="utf-8")
        print(f"已寫出 Markdown 報告：{args.out_md}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
