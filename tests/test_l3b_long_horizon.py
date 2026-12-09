"""測試 L3B 長期多種子里程碑體檢腳本與跨年期彙整腳本（5 天 2 種子快速冒煙測試）。"""

from __future__ import annotations

import json
from pathlib import Path

from scripts.run_l3b_long_horizon import (
    format_single_seed_markdown,
    parse_milestones,
    run_long_horizon_seed,
)
from scripts.summarize_l3b_long_horizon import summarize_long_horizon_reports

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"


def test_l3b_long_horizon_multi_seed_runner_and_summarizer_smoke(tmp_path: Path) -> None:
    """跑 2 顆不同種子（42, 101）× 5 天並於第 2/5 天拍照：驗證紅線零誤差、雙種子錯開不同、與彙整輸出正確。"""
    assert parse_milestones("360,1080,1800", total_days=5) == (5,)
    assert parse_milestones("2,5,360", total_days=5) == (2, 5)

    reports: list[dict[str, object]] = []
    for seed in (42, 101):
        rep = run_long_horizon_seed(
            data_dir=DATA_DIR,
            days=5,
            milestones=(2, 5),
            seed=seed,
            actions_run_url="https://example.invalid/run/1",
        )
        reports.append(rep)
        assert rep["seed"] == seed
        assert rep["days"] == 5
        assert rep["milestone_days"] == [2, 5]
        assert rep["all_red_lines_passed"] is True

        md = format_single_seed_markdown(rep)
        assert f"Seed `{seed}`" in md
        assert "PASS" in md

        milestones = rep["milestones"]
        assert isinstance(milestones, list)
        assert [m["day"] for m in milestones] == [2, 5]
        for m in milestones:
            rl = m["red_lines"]
            assert rl["max_daily_money_imbalance_raw"] == 0
            assert rl["max_daily_goods_imbalance_raw"] == 0
            assert rl["full_replay_money_imbalance_raw"] == 0
            assert rl["initial_total_crew"] == 396
            assert rl["current_total_crew"] == 396
            assert rl["crew_mismatch_count"] == 0
            assert rl["zombie_fleets_count"] == 0
            assert rl["max_trader_pnl_diff_raw"] == 0
            assert rl["fleet_time_mismatch_count"] == 0
            assert len(m["cities"]) == 16
            assert len(m["goods"]) == 18
            assert len(m["traders"]["records"]) == 22

        out_json = tmp_path / f"l3b_seed_{seed}.json"
        out_json.write_text(json.dumps(rep, ensure_ascii=False), encoding="utf-8")

    # 不同隨機種子應產生相異之 16 城每週 D1 錯開相位表
    assert reports[0]["city_phases"] != reports[1]["city_phases"]

    loaded = [
        json.loads(p.read_text(encoding="utf-8"))
        for p in sorted(tmp_path.glob("l3b_seed_*.json"))
    ]
    summary, summary_md = summarize_long_horizon_reports(loaded)
    assert summary["seeds"] == [42, 101]
    assert summary["milestone_days"] == [2, 5]
    assert summary["acceptance_criteria"]["red_lines_zero_regression"] is True
    assert "紅線零退化檢核矩陣" in summary_md
    assert "Seeds: `[42, 101]`" in summary_md
    assert "第 2 天" in summary_md
    assert "第 5 天" in summary_md
