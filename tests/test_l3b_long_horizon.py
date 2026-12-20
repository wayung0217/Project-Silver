"""測試 L3B 長期多種子里程碑體檢腳本與跨年期彙整腳本（5 天 2 種子快速冒煙測試）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path

from scripts.run_l3a_baseline import _count_zombie_fleets
from scripts.run_l3b_long_horizon import (
    _inspect_zombie_fleets,
    format_single_seed_markdown,
    parse_milestones,
    run_long_horizon_seed,
)
from scripts.summarize_l3b_long_horizon import summarize_long_horizon_reports
from silver_sim import (
    AccountId,
    AccountType,
    FleetRegistry,
    FleetStatus,
    MultiCityWorld,
    Quantity,
    SeaChart,
    SeaLane,
    SeaNode,
    SeaNodeType,
    Ship,
    ShipTypeSpec,
    TraderAIConfig,
    TrampTraderAI,
    WorldSimulationConfig,
)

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
        assert rep["total_traders"] == 25
        assert rep["total_fleets"] == 75
        assert rep["trader_allow_negative_buy"] is False
        assert rep["broker_intel_enabled"] is True
        assert rep["milestone_days"] == [2, 5]
        assert rep["all_red_lines_passed"] is True
        assert rep["ms_per_day"] >= 0.0
        assert rep["d1_elapsed_seconds"] >= 0.0
        assert rep["d1_ms_per_day"] >= 0.0
        assert 0.0 <= rep["d1_pct_of_total_runtime"] <= 100.0

        md = format_single_seed_markdown(rep)
        assert f"Seed `{seed}`" in md
        assert "PASS" in md
        assert "運行時間與 D1 模組計算負擔檢查點" in md
        assert "海運運力專項分析" in md
        assert "L4A 牙行延遲情報" in md

        milestones = rep["milestones"]
        assert isinstance(milestones, list)
        assert [m["day"] for m in milestones] == [2, 5]
        assert "l4a_telemetry" in milestones[-1]
        prev_m_day = 0
        for m in milestones:
            assert m["ms_per_day"] >= 0.0
            assert m["interval_days"] == m["day"] - prev_m_day
            assert m["interval_elapsed_seconds"] >= 0.0
            assert m["interval_ms_per_day"] >= 0.0
            assert m["d1_elapsed_seconds"] >= 0.0
            assert m["d1_ms_per_day"] >= 0.0
            assert 0.0 <= m["d1_pct_of_total_runtime"] <= 100.0
            assert m["interval_d1_ms_per_day"] >= 0.0
            assert 0.0 <= m["interval_d1_pct_of_runtime"] <= 100.0
            assert m["d1_telemetry"]["workshop_stopped_zero_total"] >= 0
            prev_m_day = int(m["day"])

            rl = m["red_lines"]
            assert rl["max_daily_money_imbalance_raw"] == 0
            assert rl["max_daily_goods_imbalance_raw"] == 0
            assert rl["full_replay_money_imbalance_raw"] == 0
            assert rl["initial_total_crew"] == 1098
            assert rl["current_total_crew"] == 1098
            assert rl["crew_mismatch_count"] == 0
            assert rl["zombie_fleets_count"] == 0
            assert rl["zombie_fleets_details"] == []
            assert rl["relocating_overdue_fleets_count"] == 0
            assert rl["relocating_overdue_fleets_details"] == []
            assert rl["max_trader_pnl_diff_raw"] == 0
            assert rl["fleet_time_mismatch_count"] == 0
            assert len(m["cities"]) == 18
            sample_city = m["cities"][0]
            assert "full_workshops_count" in sample_city
            assert "throttled_workshops_count" in sample_city
            assert "stopped_zero_workshops_count" in sample_city
            assert "city_capacity_bands_by_good" in sample_city
            assert "workshops_stopped_zero" in sample_city
            assert len(m["goods"]) == 20
            assert len(m["traders"]["records"]) == 25
            sc = m["shipping_capacity"]
            assert sc["fleet_count"] == 75
            assert "rice_logistics" in sc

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
    assert "d1_performance" in summary
    assert "shipping_capacity" in summary
    assert "l4a_summary" in summary
    assert len(summary["shipping_capacity"]["by_milestone"]) == 2
    assert len(summary["d1_performance"]["by_milestone"]) == 2
    assert "紅線零退化檢核矩陣" in summary_md
    assert "運行時間與 D1 模組計算負擔檢查點" in summary_md
    assert "七、海運運力專項分析" in summary_md
    assert "八、L4A 牙行延遲情報" in summary_md
    assert "Seeds: `[42, 101]`" in summary_md
    assert "第 2 天" in summary_md
    assert "第 5 天" in summary_md


def test_inspect_zombie_fleets_distinguishes_docked_stuck_and_sailing_forced_relocation() -> None:
    """驗證僵屍船檢查：停港逾 15 天零容忍判僵屍；在航未超站於 10 天寬限內計途清（含強制轉港與一般航行），逾 25 天才判僵屍。"""
    chart = SeaChart(
        nodes=(SeaNode("a", SeaNodeType.PORT), SeaNode("b", SeaNodeType.PORT)),
        lanes=SeaChart.bidirectional_lane("a", "b", Fraction(100, 1)),
    )
    ship_spec = ShipTypeSpec(
        ship_type_id="large",
        speed_cells_per_tick=Fraction(1, 1),
        cargo_capacity=Fraction(100, 1),
        crew_wage_per_day=Fraction(0, 1),
    )
    reg = FleetRegistry(qty_scale=1000, money_scale=100)
    owner = AccountId(AccountType.TRADER, "tr_1")
    fl_sailing_forced = reg.create_fleet(
        "fleet_sailing_reloc",
        owner_account=owner,
        port_id="a",
        ships=(Ship("s1", ship_spec),),
        sea_chart=chart,
    )
    fl_sailing_normal = reg.create_fleet(
        "fleet_sailing_normal",
        owner_account=owner,
        port_id="a",
        ships=(Ship("s3", ship_spec),),
        sea_chart=chart,
    )
    fl_docked = reg.create_fleet(
        "fleet_docked_stuck",
        owner_account=owner,
        port_id="a",
        ships=(Ship("s2", ship_spec),),
        sea_chart=chart,
    )
    for fl in (fl_sailing_forced, fl_sailing_normal, fl_docked):
        fl.cargo_hold.deposit_with_total_cost(
            "ore", Quantity.from_whole(5, 1000), Fraction(50, 1), loaded_tick=0
        )

    reg.depart_fleet(
        fleet_id="fleet_sailing_reloc",
        destination_port_id="b",
        sea_chart=chart,
        current_tick=350,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
    )
    reg.depart_fleet(
        fleet_id="fleet_sailing_normal",
        destination_port_id="b",
        sea_chart=chart,
        current_tick=350,
        port_min_stay_ticks=0,
        min_voyage_ticks=1,
    )
    assert fl_sailing_forced.status is FleetStatus.SAILING
    assert fl_sailing_normal.status is FleetStatus.SAILING
    assert fl_docked.status is FleetStatus.DOCKED

    ai_cfg = TraderAIConfig(
        min_dispatch_profit=Fraction(10, 1),
        min_dispatch_roi=Fraction(2, 100),
        idle_recheck_ticks=6,
        hop_discount_step=Fraction(5, 100),
        min_discount_floor_ratio=Fraction(50, 100),
        max_cargo_hops=4,
        max_cargo_hold_ticks=336,
        initial_stagger_max_ticks=24,
        initial_stagger_seed=42,
    )
    trader_ai = TrampTraderAI(config=ai_cfg)
    trader_ai._forced_liquidation_goods["fleet_sailing_reloc"] = {"ore"}  # noqa: SLF001

    # tick=360 (持有 15.0 天)：fl_docked 停港真卡死判 1 僵屍；兩支在航皆計入途清寬限（保留 forced 標記區分）
    z1, r1 = _inspect_zombie_fleets(
        reg, ai_cfg, trader_ai, current_tick=360, ticks_per_day=24
    )
    assert len(z1) == 1
    assert z1[0]["fleet_id"] == "fleet_docked_stuck"
    assert len(r1) == 2
    r1_by_id = {d["fleet_id"]: d for d in r1}
    assert r1_by_id["fleet_sailing_reloc"]["is_forced_liquidation_relocation"] is True
    assert r1_by_id["fleet_sailing_normal"]["is_forced_liquidation_relocation"] is False
    assert _count_zombie_fleets(reg, ai_cfg, current_tick=360, ticks_per_day=24) == 1

    # tick=600 (持有 25.0 天，超過 15+10=25 天寬限)：三支皆判僵屍
    z2, r2 = _inspect_zombie_fleets(
        reg, ai_cfg, trader_ai, current_tick=600, ticks_per_day=24
    )
    assert len(z2) == 3
    assert r2 == []
    assert _count_zombie_fleets(reg, ai_cfg, current_tick=600, ticks_per_day=24) == 3
