"""測試 L4A 第一步唯讀診斷腳本 `scripts/run_l4a_diagnostic.py`。"""

from __future__ import annotations

import json
from dataclasses import asdict
from fractions import Fraction
from pathlib import Path

from scripts.run_l4a_diagnostic import (
    DEFAULT_ALLOW_NEGATIVE_BUY,
    DEFAULT_STARTUP_CAPITAL_WHOLE,
    format_markdown_report,
    run_l4a_diagnostic,
)
from silver_sim import MoneyFlowCategory, build_world_from_data, load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"
SMOKE_DAYS = 5


def test_l4a_diagnostic_5d_non_invasive_and_exact_reconciliation() -> None:
    bundle = load_world_data(DATA_DIR)
    ref = build_world_from_data(
        bundle,
        trader_allow_negative_buy_override=DEFAULT_ALLOW_NEGATIVE_BUY,
        initial_trader_cash_override=(
            Fraction(DEFAULT_STARTUP_CAPITAL_WHOLE, 1)
            if DEFAULT_STARTUP_CAPITAL_WHOLE is not None
            else None
        ),
    )
    tpd = bundle.rules.ticks_per_day
    m_scale = bundle.rules.money_scale
    for _ in range(SMOKE_DAYS * tpd):
        ref.world.advance_tick()

    ref_t = ref.trader_ai.telemetry
    ref_snaps = ref.trader_ai.fleet_telemetry_snapshot()
    ref_total_dep = sum(s.total_departures for s in ref_snaps.values())
    ref_total_pop = sum(ref.world.get_city(cid).total_population for cid in ref.world.list_city_ids())

    trader_accts = {
        acct
        for tid, acct in ref.trader_accounts.items()
        if tid not in ref.world.official_staple_trader_ids
    }
    buy_raw = 0
    sell_raw = 0
    tax_raw = 0
    for entry in ref.ledger.entries:
        if entry.category is MoneyFlowCategory.MARKET_TRADE:
            if entry.from_account in trader_accts:
                buy_raw += entry.amount.raw
            if entry.to_account in trader_accts:
                sell_raw += entry.amount.raw
        elif entry.category is MoneyFlowCategory.TRADE_TAX:
            if entry.from_account in trader_accts:
                tax_raw += entry.amount.raw
    ref_gross_whole = round((sell_raw - buy_raw - tax_raw) / float(m_scale), 1)
    ref_exp_whole = round(ref_t.expected_trade_profit_raw_total / float(m_scale), 1)

    rep = run_l4a_diagnostic(data_dir=DATA_DIR, days=SMOKE_DAYS)

    # 1. 嚴格唯讀無侵入：5 天執行結果與無掛鉤完全一致，且預設真實讀取 world_map.json 分層開局本金
    assert rep.startup_cash_whole is None
    assert rep.initial_total_cash_whole == 4200000.0
    assert rep.min_initial_cash_whole == 20000.0
    assert rep.max_money_imbalance_raw == 0
    assert rep.full_replay_money_imbalance_raw == 0
    assert rep.max_goods_imbalance_raw == 0
    assert rep.total_pop == ref_total_pop
    assert rep.total_dispatches == ref_total_dep
    assert rep.trade_dispatches == ref_t.trade_dispatches
    assert rep.reposition_dispatches == ref_t.reposition_dispatches
    assert rep.stop_loss_local_liquidations == ref_t.stop_loss_local_liquidations
    assert rep.expected_trade_profit_whole == ref_exp_whole
    assert rep.realized_gross_trade_profit_whole == ref_gross_whole

    # 2. 帳本與預期還原誤差為 0 raw
    assert rep.buy_cost_reconcile_diff_raw == 0
    assert rep.fifo_vs_ledger_gross_profit_diff_raw == 0
    assert rep.reconstructed_expected_profit_diff_raw == 0

    # 3. 瀑布數學恆等式驗算
    p3 = rep.dataset3_profit_gap
    assert len(rep.dataset1_overall) == 4
    assert rep.dataset1_overall[0].arrival_events > 0
    assert len(rep.dataset2_ports) == 13
    assert p3.arrived_lots_count > 0

    waterfall_sum = round(
        p3.d1_intel_delay_whole
        + p3.d2_prior_days_drift_whole
        + p3.d3_same_day_rivals_whole
        + p3.d4_post_arrival_shortfall_whole,
        1,
    )
    assert abs(waterfall_sum - p3.arrived_profit_gap_whole) <= 0.4

    rolling_sum = round(
        p3.d1_intel_delay_whole
        + p3.r2_earlier_voyage_drift_whole
        + p3.r3_last_24h_rivals_whole
        + p3.d4_post_arrival_shortfall_whole,
        1,
    )
    assert abs(rolling_sum - p3.arrived_profit_gap_whole) <= 0.4

    impact_split = round(p3.arrived_opening_spot_drop_whole + p3.arrived_extra_self_impact_whole, 1)
    r_exp_minus_r_arr = round(p3.arrived_r_exp_whole - p3.arrived_r_arr_whole, 1)
    assert abs(impact_split - r_exp_minus_r_arr) <= 0.4

    # 4. JSON 序列化與 Markdown 報表完整性
    payload = json.dumps(asdict(rep), ensure_ascii=False)
    assert "dataset3_profit_gap" in payload

    md = format_markdown_report(rep)
    assert "資料集一：同港同貨抵達時間分布" in md
    assert "資料集二：運往小型港口與對照港口的「單趟米量 ÷ 目的地日消耗量」" in md
    assert "資料集三：預期毛利 vs 實際毛利落差精確瀑布拆解" in md
    assert "單艘船自身貨量壓低售價（Self-Price-Impact）" in md

    # 5. L4A v11 新增診斷與效能探針欄位驗證
    assert rep.ms_per_day > 0
    assert rep.ships_added >= 0
    assert (
        rep.liner_stop_loss_local_liquidations + rep.roamer_stop_loss_local_liquidations
        == rep.stop_loss_local_liquidations
    )
    assert round(
        rep.liner_stop_loss_local_sold_qty + rep.roamer_stop_loss_local_sold_qty, 2
    ) >= 0.0
    assert "day_trader_advisor_plan" in rep.phase_timings_seconds
    assert "day_trader_advisor_plan" in rep.phase_timings_ms_per_day
    assert len(rep.city_summaries) == 18
    assert rep.trader_summary["trader_count"] == 33
    assert "archetype_summaries" in rep.trader_summary
    assert len(rep.dataset1_by_mandate_role) >= 1
    assert len(p3.liner_vs_roamer_splits) >= 1

    # 6. scripts/acceptance_scorecard 純數據萃取驗證（無 PASS/WARN/FAIL 判定）
    from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown

    diag_dict = json.loads(payload)
    scorecard = extract_scorecard(diag_json=diag_dict)
    row_by_id = {r.metric_id: r for r in scorecard.rows}
    assert row_by_id["ships_added_total"].current_value == rep.ships_added
    assert (
        row_by_id["stop_loss_local_liner_count"].current_value
        == rep.liner_stop_loss_local_liquidations
    )
    assert (
        row_by_id["stop_loss_local_roamer_count"].current_value
        == rep.roamer_stop_loss_local_liquidations
    )
    assert all("ships_added" in ar for ar in scorecard.archetype_rows)
    card_md = format_scorecard_markdown(scorecard, has_compare=False)
    assert "day_trader_advisor_plan" in card_md
    for verdict in ("PASS", "WARN", "FAIL"):
        assert verdict not in card_md

    # 向下相容舊版 l4a-intel-baseline JSON：缺少 v11 新欄位時應安全回傳 N/A 而不報錯
    legacy_diag = json.loads(payload)
    legacy_diag.pop("phase_timings_seconds", None)
    legacy_diag.pop("phase_timings_ms_per_day", None)
    legacy_diag.pop("dataset1_by_mandate_role", None)
    legacy_diag.pop("city_summaries", None)
    if isinstance(legacy_diag.get("trader_summary"), dict):
        legacy_diag["trader_summary"].pop("archetype_summaries", None)
    if isinstance(legacy_diag.get("dataset3_profit_gap"), dict):
        legacy_diag["dataset3_profit_gap"].pop("liner_vs_roamer_splits", None)

    cmp_card = extract_scorecard(diag_json=diag_dict, compare_diag_json=legacy_diag)
    cmp_md = format_scorecard_markdown(cmp_card, has_compare=True)
    assert "N/A" in cmp_md
    for verdict in ("PASS", "WARN", "FAIL"):
        assert verdict not in cmp_md


def test_scorecard_day0_vs_year1_and_runtime_breakdown_from_baseline_and_diag() -> None:
    from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown

    verdicts = ("PASS", "WARN", "FAIL")
    sim_days = 360
    start_pop = 1847
    end_pop = 12297
    start_cash_each = 22000.0
    end_cash_each = 80000.0
    net_each = end_cash_each - start_cash_each
    baseline_json = {
        "days": sim_days,
        "total_fleets": 66,
        "funded_subrun": {
            "days": sim_days,
            "initial_total_crew": 924,
            "final_total_crew": 924,
            "max_money_imbalance_raw": 0,
            "full_replay_money_imbalance_raw": 0,
            "max_goods_imbalance_raw": 0,
            "crew_mismatch_count": 0,
            "zombie_fleet_count": 0,
            "max_trader_pnl_diff_raw": 0,
            "fleet_time_mismatch_count": 0,
            "min_trader_final_whole": end_cash_each,
            "same_good_clustering_3plus_pct": 62.2,
            "stop_loss_local_sold_qty": 87895.1,
            "ms_per_tick": 22.341,
            "ms_per_day": 536.18,
            "elapsed_seconds": 193.024,
            "peak_memory_mb": 220.25,
            "telemetry": {"stop_loss_local_liquidations": 8523, "ships_added": 0},
            "ship_type_load_summaries": [
                {"ship_type_id": "small_junk", "fleet_count": 66, "cargo_capacity": 120.0}
            ],
            "city_reports": [
                {
                    "city_id": "brunei",
                    "name_zh_tw": "汶萊",
                    "pop_start": start_pop,
                    "pop_end": end_pop,
                    "pops_start_by_class": {"poor": 1491, "middle": 202, "elite": 46, "rich": 108},
                    "pops_end_by_class": {"poor": 8642, "middle": 2617, "elite": 734, "rich": 304},
                    "total_beds": 14610,
                    "rice_shortage_days": 100,
                    "salt_shortage_days": 14,
                    "active_workshops": 401,
                    "mothballed_workshops": 1,
                    "built_housing_count": 282,
                    "built_workshop_count": 316,
                }
            ],
            "trader_records": [
                {
                    "trader_id": "trader_a",
                    "initial_cash_whole": start_cash_each,
                    "final_balance_whole": end_cash_each,
                    "net_profit_whole": net_each,
                }
            ],
            "phase_timings_seconds": {
                "day_trader_advisor_plan": 9.721,
                "tick_trader_route_eval_buy": 95.108,
                "tick_trader_intel_fetch": 25.960,
            },
            "phase_timings_ms_per_day": {
                "day_trader_advisor_plan": 27.004,
                "tick_trader_route_eval_buy": 264.190,
                "tick_trader_intel_fetch": 72.111,
            },
        },
    }
    diag_json = {
        "days": sim_days,
        "elapsed_seconds": 320.628,
        "ms_per_tick": 37.11,
        "peak_memory_mb": 354.9,
    }

    card = extract_scorecard(baseline_json=baseline_json, diag_json=diag_json)
    assert card.timeline_columns == ("開局 (第 0 天)", "第 1 年 (360天)")
    pop_row = next(r for r in card.timeline_rows if r["metric_id"] == "total_pop")
    assert pop_row["values"] == [start_pop, end_pop]
    assert card.runtime_phase_rows[0]["phase"] == "tick_trader_route_eval_buy"
    assert card.runtime_phase_rows[0]["rank"] == 1
    assert card.runtime_phase_rows[-1]["cumulative_pct"] == 100.0

    md = format_scorecard_markdown(card, has_compare=False)
    assert "遊戲開局（第 0 天）vs 各年期演變總覽" in md
    assert "整體遊戲運行時間分佈（CPU 耗時熱點排序）" in md
    assert "汶萊 (brunei)" in md
    for verdict in verdicts:
        assert verdict not in md


def test_scorecard_multi_year_long_horizon_day0_1_3_5_and_interval_cpu() -> None:
    from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown

    verdicts = ("PASS", "WARN", "FAIL")
    total_days = 1800
    d1_day = 360
    d3_day = 1080
    d5_day = 1800
    init_pop = 1847
    init_ships = 66

    def _mk_milestone(day_v: int, int_days: int, pop_v: int, ships_v: int, eval_s: float) -> dict[str, object]:
        return {
            "day": day_v,
            "interval_days": int_days,
            "ms_per_tick": 30.0,
            "interval_ms_per_day": 700.0,
            "peak_memory_mb": 250.0,
            "phase_timings_interval_seconds": {
                "tick_trader_route_eval_buy": eval_s,
                "day_trader_advisor_plan": 10.0,
            },
            "red_lines": {
                "max_daily_money_imbalance_raw": 0,
                "full_replay_money_imbalance_raw": 0,
                "max_daily_goods_imbalance_raw": 0,
                "crew_mismatch_count": 0,
                "zombie_fleets_count": 0,
                "max_trader_pnl_diff_raw": 0,
                "fleet_time_mismatch_count": 0,
                "current_total_crew": 924 + (ships_v - init_ships) * 12,
            },
            "d1_telemetry": {"housing_completed_total": day_v, "workshop_completed_total": day_v},
            "shipping_capacity": {
                "current_total_ships": ships_v,
                "ships_added_total": ships_v - init_ships,
                "total_cargo_capacity_space": 9760.0 + (ships_v - init_ships) * 120.0,
            },
            "cities": [
                {
                    "city_id": "brunei",
                    "name_zh_tw": "汶萊",
                    "pop_start": init_pop,
                    "pop_now": pop_v,
                    "pops_by_class": {"poor": pop_v - 100, "middle": 80, "elite": 15, "rich": 5},
                    "total_beds_start": 3330,
                    "total_beds": pop_v + 500,
                    "active_workshops_count": 100 + day_v // 10,
                    "mothballed_workshops_count": 0,
                    "housing_completed": day_v,
                    "workshops_completed": day_v,
                    "rice_shortage_days": 5,
                    "salt_shortage_days": 0,
                }
            ],
            "l4a_telemetry": {
                "herding_and_tools": {"same_good_clustering_3plus_pct": 55.0},
                "stop_loss_breakdown": {
                    "stop_loss_local_liquidations": 1000,
                    "stop_loss_local_sold_qty": 12000.0,
                },
            },
            "traders": {
                "summary": {
                    "total_net_profit_whole": float(day_v * 100),
                    "profitable_count": 22,
                    "same_good_clustering_3plus_pct": 55.0,
                },
                "archetype_summaries": {
                    "regional_staple": {
                        "count": 10,
                        "total_net_profit_whole": 1000.0,
                        "avg_net_profit_whole": 100.0,
                        "weakest_final_balance_whole": 25000.0,
                        "liner_trade_dispatches": 100,
                        "roamer_trade_dispatches": 50,
                    }
                },
                "records": [
                    {
                        "trader_id": "trader_1",
                        "initial_cash_whole": 22000.0,
                        "final_balance_whole": 22000.0 + float(day_v * 100),
                        "net_profit_whole": float(day_v * 100),
                    }
                ],
            },
        }

    lh_payload = {
        "days": total_days,
        "total_fleets": 66,
        "total_cargo_capacity_space": 9760.0,
        "total_standard_crew": 924,
        "elapsed_seconds": 600.0,
        "ms_per_tick": 13.889,
        "ms_per_day": 333.33,
        "peak_memory_mb": 250.0,
        "phase_timings_seconds": {
            "tick_trader_route_eval_buy": 450.0,
            "day_trader_advisor_plan": 30.0,
        },
        "initial_snapshot": {
            "day": 0,
            "total_pop": init_pop,
            "pops_by_class": {"poor": 1491, "middle": 202, "elite": 46, "rich": 108},
            "total_beds": 3330,
            "active_workshops_count": 76,
            "mothballed_workshops_count": 0,
            "total_ships": init_ships,
            "total_cargo_capacity_space": 9760.0,
            "total_standard_crew": 924,
            "total_trader_cash_whole": 484000.0,
            "weakest_trader_cash_whole": 22000.0,
            "cities": [{"city_id": "brunei", "name_zh_tw": "汶萊", "pop": 88}],
        },
        "milestones": [
            _mk_milestone(d1_day, d1_day, 12000, 80, 100.0),
            _mk_milestone(d3_day, d3_day - d1_day, 20000, 95, 170.0),
            _mk_milestone(d5_day, d5_day - d3_day, 25000, 110, 180.0),
        ],
    }

    card = extract_scorecard(long_horizon_json=lh_payload)
    assert card.timeline_columns == (
        "開局 (第 0 天)",
        "第 1 年 (360天)",
        "第 3 年 (1080天)",
        "第 5 年 (1800天)",
    )
    assert card.runtime_interval_columns == (
        "第 1 年 (1–360天)",
        "第 2–3 年 (361–1080天)",
        "第 4–5 年 (1081–1800天)",
    )
    pop_row = next(r for r in card.timeline_rows if r["metric_id"] == "total_pop")
    assert pop_row["values"] == [init_pop, 12000, 20000, 25000]
    md = format_scorecard_markdown(card, has_compare=False)
    assert "第 3 年 (1080天)" in md
    assert "第 5 年 (1800天)" in md
    assert "第 2–3 年 (361–1080天)" in md
    for verdict in verdicts:
        assert verdict not in md

    # 相容缺少 initial_snapshot 的舊版多年期 JSON
    legacy_lh = dict(lh_payload)
    legacy_lh.pop("initial_snapshot", None)
    legacy_card = extract_scorecard(long_horizon_json=legacy_lh)
    legacy_pop = next(r for r in legacy_card.timeline_rows if r["metric_id"] == "total_pop")
    assert legacy_pop["values"] == [init_pop, 12000, 20000, 25000]


def test_long_horizon_seed_records_initial_snapshot_and_archetype_summaries() -> None:
    from scripts.acceptance_scorecard import extract_scorecard
    from scripts.run_l3b_long_horizon import run_long_horizon_seed

    short_days = 2
    seed_val = 42
    expected_init_pop = 10598  # G30B：大員減配後初始總人口
    expected_init_ships = 56
    expected_archetype_count = 3
    report = run_long_horizon_seed(
        data_dir=DATA_DIR,
        days=short_days,
        milestones=(1, short_days),
        seed=seed_val,
    )
    init_snap = report["initial_snapshot"]
    assert init_snap["day"] == 0
    assert init_snap["total_pop"] == expected_init_pop
    assert init_snap["total_ships"] == expected_init_ships
    arch_sums = report["milestones"][-1]["traders"]["archetype_summaries"]
    assert len(arch_sums) == expected_archetype_count
    assert "regional_staple" in arch_sums

    card = extract_scorecard(long_horizon_json=report)
    assert card.timeline_columns == ("開局 (第 0 天)", "第 1 天", "第 2 天")
    assert len(card.runtime_phase_rows) > 0


