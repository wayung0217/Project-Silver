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
        initial_trader_cash_override=Fraction(DEFAULT_STARTUP_CAPITAL_WHOLE, 1),
    )
    tpd = bundle.rules.ticks_per_day
    m_scale = bundle.rules.money_scale
    for _ in range(SMOKE_DAYS * tpd):
        ref.world.advance_tick()

    ref_t = ref.trader_ai.telemetry
    ref_snaps = ref.trader_ai.fleet_telemetry_snapshot()
    ref_total_dep = sum(s.total_departures for s in ref_snaps.values())
    ref_total_pop = sum(ref.world.get_city(cid).total_population for cid in ref.world.list_city_ids())

    trader_accts = set(ref.trader_accounts.values())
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

    # 1. 嚴格唯讀無侵入：5 天執行結果與無掛鉤完全一致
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
    assert "day_trader_advisor_plan" in rep.phase_timings_seconds
    assert "day_trader_advisor_plan" in rep.phase_timings_ms_per_day
    assert len(rep.city_summaries) == 16
    assert rep.trader_summary["trader_count"] == 22
    assert "archetype_summaries" in rep.trader_summary
    assert len(rep.dataset1_by_mandate_role) >= 1
    assert len(p3.liner_vs_roamer_splits) >= 1

    # 6. scripts/acceptance_scorecard 純數據萃取驗證（無 PASS/WARN/FAIL 判定）
    from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown

    diag_dict = json.loads(payload)
    scorecard = extract_scorecard(diag_json=diag_dict)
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

