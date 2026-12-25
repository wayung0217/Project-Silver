#!/usr/bin/env python3
"""《白銀世紀》G29 多年期（1,080 天）× 多隨機種子全生態遙測總體檢腳本。

跑批組別：
- 4 家宿敵（Seed 42）
- 8 家宿敵（Seed 42）
- 12 家宿敵（Seed 42）
- 8 家宿敵（Seed 101）
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from fractions import Fraction
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT / "src") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "src"))

from silver_sim.ledger import AccountId, AccountType, MoneyFlowCategory  # noqa: E402
from silver_sim.settlement import ResidentClass  # noqa: E402
from silver_sim.world_data import build_world_from_data, load_world_data  # noqa: E402

DATA_DIR = REPO_ROOT / "data"
TICKS_PER_DAY = 24


def _run_one_case(args: tuple[int, int, int]) -> dict[str, Any]:
    rival_count, seed, days = args
    t0 = time.monotonic()
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=seed, rival_count=rival_count)
    w = built.world
    pg = built.polity_governance
    rtd = w.rival_tycoon_director
    acct_eng = built.accounting_engine
    m_scale = built.world_config.money_scale
    city_ids = list(w.list_city_ids())

    init_pop_by_city = {cid: w.get_city(cid).total_population for cid in city_ids}
    init_total_pop = sum(init_pop_by_city.values())
    init_ws_total = sum(len(w.get_city(cid).workshops) for cid in city_ids)

    # 追蹤 60 日停滯僵屍船隊（完全對齊 G27B 口徑）
    fleet_last_state: dict[str, tuple[str, bool, int]] = {}
    fleet_idle_days: dict[str, int] = {}

    # 追蹤 3 年內曾有在任商首之港口、更迭次數
    ports_with_gov_ever: set[str] = set()
    prev_gov_by_city: dict[str, AccountId | None] = {cid: None for cid in city_ids}
    governor_appointments = 0
    governor_changes = 0

    max_daily_goods_imb_raw = 0
    for d in range(1, days + 1):
        last_ds = None
        for _t in range(TICKS_PER_DAY):
            tick_rep = w.advance_tick()
            if tick_rep.daily_settlement is not None:
                last_ds = tick_rep.daily_settlement
        if last_ds is not None:
            for grec in last_ds.global_goods_conservation.records:
                imb = abs(int(grec.imbalance.raw))
                if imb > max_daily_goods_imb_raw:
                    max_daily_goods_imb_raw = imb
        # 每日記錄商首在任狀態
        if pg is not None and pg.enabled:
            for cid in city_ids:
                cur_gov = pg.governor_of_city(cid)
                if cur_gov is not None:
                    ports_with_gov_ever.add(cid)
                if cur_gov != prev_gov_by_city[cid]:
                    if cur_gov is not None:
                        governor_appointments += 1
                    if prev_gov_by_city[cid] is not None and cur_gov != prev_gov_by_city[cid]:
                        governor_changes += 1
                    prev_gov_by_city[cid] = cur_gov

        # 每日更新船隊停滯天數（非航行、非維修、非海戰、停港且位置與艙貨未變）
        tick_now = w.current_tick
        live_fids: set[str] = set()
        for fl in w.fleet_registry.list_fleets():
            live_fids.add(fl.fleet_id)
            cargo_sum = sum(
                fl.cargo_hold.quantity_of(g).raw for g in fl.cargo_hold.list_goods()
            )
            cur_port = fl.current_port_id or ""
            active_flag = (
                fl.voyage is not None or fl.is_repairing(tick_now) or fl.in_combat
            )
            st = (cur_port, active_flag, cargo_sum)
            prev_st = fleet_last_state.get(fl.fleet_id)
            if not active_flag and prev_st == st:
                fleet_idle_days[fl.fleet_id] = fleet_idle_days.get(fl.fleet_id, 0) + 1
            else:
                fleet_idle_days[fl.fleet_id] = 0
            fleet_last_state[fl.fleet_id] = st
        for fid in list(fleet_last_state.keys()):
            if fid not in live_fids:
                fleet_last_state.pop(fid, None)
                fleet_idle_days.pop(fid, None)

        if d % 180 == 0 or d == days:
            el = time.monotonic() - t0
            print(
                f"  [rivals={rival_count} seed={seed}] day {d}/{days} ({el:.1f}s) gov_ports_ever={len(ports_with_gov_ever)} appts={governor_appointments}",
                flush=True,
            )

    elapsed_s = time.monotonic() - t0

    # 五大守恆與對帳紅線
    money_res = w.ledger.verify_conservation(full_replay=True)
    money_diff = abs(int(money_res.imbalance.raw))
    goods_diff = max_daily_goods_imb_raw
    cash_diff = int(acct_eng.verify_cash_reconciliation(w).max_abs_diff_raw)
    fleet_diff = int(acct_eng.verify_fleet_to_owner_reconciliation(w).max_abs_diff_raw)
    lord_div_diff = int(acct_eng.verify_city_lord_division_reconciliation(w).max_abs_diff_raw)

    # 僵屍船隊統計
    zombies_60d_list: list[str] = []
    for fl in w.fleet_registry.list_fleets():
        if fl.owner_account.account_type is not AccountType.TRADER:
            continue
        if fleet_idle_days.get(fl.fleet_id, 0) >= 60:
            zombies_60d_list.append(
                f"{fl.fleet_id}(owner={fl.owner_account.entity_id},port={fl.current_port_id},days={fleet_idle_days[fl.fleet_id]},route={w.get_player_auto_route(fl.fleet_id) is not None},ships={len(fl.ships)})"
            )

    # 官督 13 隊健康度
    official_ids = sorted(getattr(w, "official_staple_trader_ids", ()) or ())
    if not official_ids:
        official_ids = sorted(
            tid for tid in built.trader_accounts if w.trader_actor_tier(tid) == "official_staple"
        )
    official_bankrupt = 0
    official_standing_pts = 0
    for tid in official_ids:
        acct = built.trader_accounts[tid]
        if w.ledger.balance_of(acct).raw < 0:
            official_bankrupt += 1
        if pg is not None and pg.enabled:
            for circle_id in set(pg.circle_of_city(c) for c in city_ids):
                official_standing_pts += int(pg.standing_points(acct, circle_id))

    # G28 商首政爭、分紅、港務工程與 AI 施政統計
    total_dividend_raw = 0
    dividend_by_city_raw: dict[str, int] = {}
    port_projects_completed_total = 0
    port_projects_active_total = 0
    port_projects_by_id: dict[str, int] = {}
    land_rent_080 = 0
    land_rent_100 = 0
    land_rent_300 = 0
    land_rent_revert_to_100 = 0
    tariff_001 = 0
    tariff_002 = 0
    tariff_004 = 0
    force_min_tariff_count = 0
    laffer_rollback_count = 0
    ai_policy_decisions = 0

    if pg is not None and pg.enabled:
        for cid in city_ids:
            d_raw = int(pg._city_total_dividend_raw.get(cid, 0))  # noqa: SLF001
            total_dividend_raw += d_raw
            if d_raw > 0:
                dividend_by_city_raw[cid] = d_raw
            comp_p = pg.completed_port_projects(cid)
            port_projects_completed_total += len(comp_p)
            for p in comp_p:
                port_projects_by_id[p.project_id] = port_projects_by_id.get(p.project_id, 0) + 1
            act_p = pg.active_port_project(cid)
            if act_p is not None:
                port_projects_active_total += 1
                port_projects_by_id[f"active:{act_p.project_id}"] = (
                    port_projects_by_id.get(f"active:{act_p.project_id}", 0) + 1
                )

        last_ws_mult_by_city: dict[str, Fraction] = {}
        for rec in pg.ai_policy_history:
            ai_policy_decisions += 1
            cid = str(rec["city_id"])
            ws_m = rec["non_gov_workshop_land_rent_mult"]
            tau = rec["tariff_rate"]
            if ws_m == Fraction(4, 5):
                land_rent_080 += 1
            elif ws_m == Fraction(1, 1):
                land_rent_100 += 1
                prev_m = last_ws_mult_by_city.get(cid)
                if prev_m is not None and prev_m != Fraction(1, 1):
                    land_rent_revert_to_100 += 1
            elif ws_m == Fraction(3, 1):
                land_rent_300 += 1
            last_ws_mult_by_city[cid] = ws_m

            if tau == Fraction(1, 100):
                tariff_001 += 1
            elif tau == Fraction(1, 50):
                tariff_002 += 1
            elif tau == Fraction(1, 25):
                tariff_004 += 1
            if rec.get("force_min_tariff"):
                force_min_tariff_count += 1
            if rec.get("laffer_rollback"):
                laffer_rollback_count += 1

    # 18 港期末人口與明細
    ports_detail: list[dict[str, Any]] = []
    final_total_pop = 0
    final_ws_total = 0
    final_pop_by_class: dict[str, int] = {"poor": 0, "middle": 0, "elite": 0, "rich": 0}
    for cid in sorted(city_ids):
        sim = w.get_city(cid)
        p_now = sim.total_population
        final_total_pop += p_now
        final_ws_total += len(sim.workshops)
        final_pop_by_class["poor"] += int(sim.populations.get(ResidentClass.POOR, 0))
        final_pop_by_class["middle"] += int(sim.populations.get(ResidentClass.MIDDLE, 0))
        final_pop_by_class["elite"] += int(sim.populations.get(ResidentClass.ELITE, 0))
        final_pop_by_class["rich"] += int(sim.populations.get(ResidentClass.RICH, 0))
        p_init = init_pop_by_city[cid]
        pct = (p_now * 100.0 / p_init) if p_init > 0 else 0.0
        gov_now = pg.governor_of_city(cid) if (pg is not None and pg.enabled) else None
        ports_detail.append(
            {
                "city_id": cid,
                "name_zh": sim.city_name if hasattr(sim, "city_name") else cid,
                "init_pop": p_init,
                "final_pop": p_now,
                "retention_pct": round(pct, 1),
                "total_beds": sim.total_beds,
                "workshops": len(sim.workshops),
                "poor_sat": round(float(sim.satisfactions.get(ResidentClass.POOR, Fraction(0, 1))), 1),
                "governor": f"{gov_now.account_type.value}:{gov_now.entity_id}" if gov_now else None,
                "dividend_taels": round(dividend_by_city_raw.get(cid, 0) / m_scale, 2),
                "treasury_taels": round(
                    w.ledger.balance_of(sim.municipal_treasury_account).raw / m_scale, 2
                ),
            }
        )

    rtd_tel = dict(rtd.telemetry) if rtd is not None else {}

    # 宿敵盈虧統計
    rival_ids = list(rtd.active_rival_ids) if rtd is not None else []
    rival_positive = 0
    rival_negative = 0
    rival_min_cash = None
    rival_max_cash = None
    for tid in rival_ids:
        bal = w.ledger.balance_of(built.trader_accounts[tid]).raw
        if bal >= 0:
            rival_positive += 1
        else:
            rival_negative += 1
        rival_min_cash = bal if rival_min_cash is None else min(rival_min_cash, bal)
        rival_max_cash = bal if rival_max_cash is None else max(rival_max_cash, bal)

    return {
        "rival_count": rival_count,
        "seed": seed,
        "days": days,
        "elapsed_s": round(elapsed_s, 2),
        "conservation": {
            "money_diff_raw": money_diff,
            "goods_diff": goods_diff,
            "cash_diff_raw": cash_diff,
            "fleet_diff_raw": fleet_diff,
            "lord_div_diff_raw": lord_div_diff,
        },
        "zombies": {
            "zombies_60d": len(zombies_60d_list),
            "details": zombies_60d_list,
        },
        "official_staple": {
            "count": len(official_ids),
            "bankrupt": official_bankrupt,
            "standing_points_total": official_standing_pts,
        },
        "rival_director": rtd_tel,
        "rival_cash_summary": {
            "non_negative": rival_positive,
            "negative": rival_negative,
            "min_taels": round((rival_min_cash or 0) / m_scale, 2),
            "max_taels": round((rival_max_cash or 0) / m_scale, 2),
        },
        "governance": {
            "ports_with_governor_ever": len(ports_with_gov_ever),
            "ports_with_governor_ever_ids": sorted(ports_with_gov_ever),
            "governor_appointments": governor_appointments,
            "governor_changes": governor_changes,
            "total_dividend_raw": total_dividend_raw,
            "total_dividend_taels": round(total_dividend_raw / m_scale, 2),
            "port_projects_started_or_done": port_projects_completed_total + port_projects_active_total,
            "port_projects_completed": port_projects_completed_total,
            "port_projects_active": port_projects_active_total,
            "port_projects_by_id": port_projects_by_id,
            "ai_policy_decisions": ai_policy_decisions,
            "land_rent_080_nurture": land_rent_080,
            "land_rent_100_neutral": land_rent_100,
            "land_rent_revert_to_100": land_rent_revert_to_100,
            "land_rent_300_harvest": land_rent_300,
            "tariff_001_low": tariff_001,
            "tariff_002_mid": tariff_002,
            "tariff_004_high": tariff_004,
            "force_min_tariff_rescue": force_min_tariff_count,
            "laffer_rollback_count": laffer_rollback_count,
        },
        "population": {
            "init_total": init_total_pop,
            "final_total": final_total_pop,
            "final_by_class": final_pop_by_class,
            "retention_pct": round(final_total_pop * 100.0 / init_total_pop, 2) if init_total_pop > 0 else 0.0,
            "init_workshops": init_ws_total,
            "final_workshops": final_ws_total,
        },
        "ports": ports_detail,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="G29 多年期多隨機種子全生態遙測總體檢")
    parser.add_argument("--days", type=int, default=1080)
    parser.add_argument("--out", type=str, default="artifacts/g29_multiyear_audit.json")
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--cases", type=str, default="4:42,8:42,12:42,8:101")
    args = parser.parse_args()

    cases: list[tuple[int, int, int]] = []
    for tok in args.cases.split(","):
        tok = tok.strip()
        if not tok:
            continue
        rc_s, sd_s = tok.split(":")
        cases.append((int(rc_s), int(sd_s), int(args.days)))

    print(f"啟動 G29 壓測：{len(cases)} 組 × {args.days} 天（workers={args.workers}）...", flush=True)
    t_all = time.monotonic()
    with ProcessPoolExecutor(max_workers=min(args.workers, len(cases))) as ex:
        results = list(ex.map(_run_one_case, cases))
    total_s = time.monotonic() - t_all

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "days": args.days,
        "total_elapsed_s": round(total_s, 2),
        "cases": results,
    }
    out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")

    print(f"\n完成！總耗時 {total_s:.1f}s，結果寫入 {out_path}\n", flush=True)
    for r in results:
        c = r["conservation"]
        z = r["zombies"]
        o = r["official_staple"]
        rd = r["rival_director"]
        g = r["governance"]
        p = r["population"]
        bc = p.get("final_by_class", {})
        print(
            f"=== 宿敵 {r['rival_count']} 家 | Seed {r['seed']} | {r['days']}d ({r['elapsed_s']}s) ==="
        )
        print(
            f"  守恆: money={c['money_diff_raw']} goods={c['goods_diff']} cash={c['cash_diff_raw']} fleet={c['fleet_diff_raw']} lord_div={c['lord_div_diff_raw']}"
        )
        print(
            f"  僵屍: zombies_60d={z['zombies_60d']} {z['details']} | 官督: {o['count']} 隊 bankrupt={o['bankrupt']} standing={o['standing_points_total']}"
        )
        print(
            f"  實業新建: wh={rd.get('warehouses_established', 0)} ws={rd.get('workshops_started', 0)} (T2={rd.get('workshops_t2_started', 0)}, T3={rd.get('workshops_t3_started', 0)}, T2/T3={rd.get('workshops_t2_t3_started', 0)}) hs={rd.get('housings_started', 0)} | 私倉補料raw={rd.get('private_inputs_procured_qty_raw', 0)}"
        )
        print(
            f"  M&A 併購: total={rd.get('properties_acquired', 0)} ws={rd.get('workshops_acquired', 0)} (pub={rd.get('workshops_acquired_public', 0)}, rival={rd.get('workshops_acquired_rival', 0)}) hs={rd.get('housings_acquired', 0)} (pub={rd.get('housings_acquired_public', 0)}, rival={rd.get('housings_acquired_rival', 0)})"
        )
        print(
            f"  專線與整併: assigned={rd.get('liners_assigned', 0)} detached={rd.get('liners_detached', 0)} (orphan={rd.get('orphan_liners_detached', 0)}) consolidated={rd.get('fleets_consolidated', 0)}"
        )
        print(
            f"  G28 商首: 曾有商首港={g['ports_with_governor_ever']}/18 選任={g['governor_appointments']} 更迭={g['governor_changes']} 累計分紅={g['total_dividend_taels']:.2f} 兩 工程={g['port_projects_started_or_done']} (完={g['port_projects_completed']}, 在建={g['port_projects_active']}) {g['port_projects_by_id']}"
        )
        print(
            f"  G28 施政: 決策={g['ai_policy_decisions']} | 地租 0.80x={g['land_rent_080_nurture']} 1.00x={g['land_rent_100_neutral']}(回退={g['land_rent_revert_to_100']}) 3.00x={g['land_rent_300_harvest']} | 關稅 1%={g['tariff_001_low']}(救市={g['force_min_tariff_rescue']}) 2%={g['tariff_002_mid']} 4%={g['tariff_004_high']} 拉弗降稅={g['laffer_rollback_count']}"
        )
        print(
            f"  人口與工坊: {p['init_total']} -> {p['final_total']} ({p['retention_pct']}%) [poor={bc.get('poor', 0)}, mid={bc.get('middle', 0)}, elite={bc.get('elite', 0)}, rich={bc.get('rich', 0)}] | 工坊 {p['init_workshops']} -> {p['final_workshops']}"
        )


if __name__ == "__main__":
    main()
