"""測試 L3A-3 真實世界體檢與平衡報表腳本 `scripts/run_l3a_baseline.py`。"""

from __future__ import annotations

import json
from dataclasses import asdict
from pathlib import Path

from scripts.run_l3a_baseline import format_markdown_report, run_l3a_baseline

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"


def test_l3a_baseline_short_run_conserves_money_goods_crews_and_pnl_ledger() -> None:
    report = run_l3a_baseline(data_dir=DATA_DIR, days=7)

    assert report.total_cities == 18
    assert report.total_waypoints == 13
    assert report.total_governments == 5
    assert report.total_fleets == 75
    assert report.total_home_bound_fleets == 66
    assert report.total_free_fleets == 9
    assert report.total_standard_crew == 1098
    assert len(report.b2_checks) == 20
    assert all(chk.passed and chk.margin_passed for chk in report.b2_checks)
    assert all(chk.base_input_processing_cost > 0.0 for chk in report.b2_checks)

    for sub in (report.diagnostic_subrun, report.funded_subrun):
        assert sub.max_money_imbalance_raw == 0
        assert sub.full_replay_money_imbalance_raw == 0
        assert sub.max_goods_imbalance_raw == 0
        assert sub.max_trader_pnl_diff_raw == 0
        assert sub.fleet_time_mismatch_count == 0
        assert sub.initial_total_crew == 1098
        assert sub.final_total_crew == 1098
        assert sub.total_crew_delta == 0
        assert sub.crew_mismatch_count == 0
        assert sub.zombie_fleet_count == 0
        assert sub.gov_tax_revenues_whole["circle_ming"] == 0.0
        assert all(v == 0.0 for v in sub.gov_tax_revenues_whole.values())
        assert len(sub.city_reports) == 18
        assert sum(cr.city_tax_revenue_whole for cr in sub.city_reports) > 0.0
        for cr in sub.city_reports:
            assert cr.city_tax_revenue_whole >= 0.0
            assert isinstance(cr.final_city_wallet_whole, float)
        assert len(sub.good_summaries) == 20
        assert len(sub.trader_records) == 25
        assert sum(t.fleet_count for t in sub.trader_records) == 75
        assert sum(1 for t in sub.trader_records if t.bound_to_home_port) == 22
        assert sum(1 for t in sub.trader_records if not t.bound_to_home_port) == 3
        assert len(sub.ship_type_load_summaries) == 8
        assert sum(s.fleet_count for s in sub.ship_type_load_summaries) == 75
        for tr in sub.trader_records:
            assert tr.pnl_reconciliation_diff_raw == 0
            assert (
                tr.sailing_ticks
                + tr.port_stay_ticks
                + tr.repair_extra_ticks
                + tr.lighterage_extra_ticks
                + tr.idle_ticks
            ) == sub.total_ticks * tr.fleet_count
            assert tr.reposition_piggyback_dispatches >= 0
            assert tr.chained_empty_repositions >= 0
            assert tr.avg_trade_load_ratio_pct >= 0.0
            assert tr.avg_trade_cargo_space >= 0.0

    serialized = json.dumps(asdict(report), ensure_ascii=False)
    assert "dengzhou" in serialized

    md = format_markdown_report(report)
    assert "L3A-5" in md
    assert "18 城城市金庫與分稅合計" in md
    assert "期末城庫合計" in md
    assert "水手編制閘口檢核" in md
    assert "18 城期初期末人口與床位總覽表" in md
    assert "全圖 20 種啟用貨物供需與加權均價表" in md
    assert "各船型滿載率與空船調度拆解表" in md
    assert "25 名散商（共 75 支船隊）盈虧、行為與扎堆遙測報表" in md
    assert "對帳驗證" in md
    assert "香港 (hongkong)" in md
    assert "大城 (ayutthaya)" in md
    assert "本模式體檢自動發現問題清單" in md
