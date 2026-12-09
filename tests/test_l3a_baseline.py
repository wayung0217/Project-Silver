"""測試 L3A-2 真實世界體檢腳本 `scripts/run_l3a_baseline.py`（短天數端對端煙霧與閘口檢查）。"""

from __future__ import annotations

from pathlib import Path

from scripts.run_l3a_baseline import format_markdown_report, run_l3a_baseline

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"


def test_l3a_baseline_short_run_conserves_money_goods_crews_and_hongkong_tax() -> None:
    report = run_l3a_baseline(data_dir=DATA_DIR, days=7)

    assert report.total_cities == 16
    assert report.total_waypoints == 6
    assert report.total_governments == 12
    assert report.total_fleets == 28
    assert report.total_standard_crew == 612
    assert len(report.b2_checks) == 20
    assert all(chk.passed for chk in report.b2_checks)

    for sub in (report.diagnostic_subrun, report.funded_subrun):
        assert sub.max_money_imbalance_raw == 0
        assert sub.full_replay_money_imbalance_raw == 0
        assert sub.max_goods_imbalance_raw == 0
        assert sub.initial_total_crew == 612
        assert sub.final_total_crew == 612
        assert sub.total_crew_delta == 0
        assert sub.crew_mismatch_count == 0
        assert sub.zombie_fleet_count == 0
        assert sub.gov_tax_revenues_whole["gov_hongkong"] == 0.0
        assert len(sub.city_reports) == 16
        assert len(sub.trader_records) == 28

    md = format_markdown_report(report)
    assert "水手編制閘口檢核" in md
    assert "香港 (hongkong)" in md
    assert "大城 (ayutthaya)" in md
    assert "本模式體檢自動發現問題清單" in md
