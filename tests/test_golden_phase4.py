"""重播並驗證階段四 Golden JSON 測試資料（滿意度與 5 步人口流動）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Money, Quantity
from silver_sim.population import (
    PopulationFlowConfig,
    SatisfactionConfig,
    WorkshopLaborState,
    run_daily_population_flow,
    update_class_satisfactions,
)
from silver_sim.settlement import ResidentClass, ResidentConsumptionRecord

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def test_golden_phase4_population() -> None:
    golden: dict[str, Any] = json.loads(
        (GOLDEN_DIR / "phase4_population.json").read_text("utf-8")
    )
    init = golden["initial_state"]

    pops = {ResidentClass(k): int(v) for k, v in init["populations"].items()}
    sats = {ResidentClass(k): _frac(v) for k, v in init["satisfactions"].items()}
    workshops = tuple(
        WorkshopLaborState(
            workshop_id=w["workshop_id"],
            worker_class=ResidentClass(w["worker_class"]),
            active_workers=w["active_workers"],
            max_workers=w["max_workers"],
            is_mothballed=w["is_mothballed"],
        )
        for w in init["workshops"]
    )

    sc = init["satisfaction_config"]
    sat_cfg = SatisfactionConfig(
        sat_max=_frac(sc["sat_max"]),
        base_cap=_frac(sc["base_cap"]),
        migration_threshold=_frac(sc["migration_threshold"]),
        rise_step=_frac(sc["rise_step"]),
        fall_step=_frac(sc["fall_step"]),
        shortage_min_speed_ratio=_frac(sc["shortage_min_speed_ratio"]),
    )

    fc = init["flow_config"]
    flow_cfg = PopulationFlowConfig(
        sat_max=_frac(fc["sat_max"]),
        migration_threshold=_frac(fc["migration_threshold"]),
        leave_threshold=_frac(fc["leave_threshold"]),
        rich_demote_threshold=_frac(fc["rich_demote_threshold"]),
        daily_upgrade_rate_cap=_frac(fc["daily_upgrade_rate_cap"]),
        daily_unemployed_demote_ratio=_frac(fc["daily_unemployed_demote_ratio"]),
        migration_speed_per_point=_frac(fc["migration_speed_per_point"]),
        unemployed_poor_migration_threshold=int(
            fc["unemployed_poor_migration_threshold"]
        ),
        leave_speed_per_point=_frac(fc["leave_speed_per_point"]),
        rich_demote_speed_per_point=_frac(fc["rich_demote_speed_per_point"]),
        poor_floor_vacancy_ratio=_frac(fc["poor_floor_vacancy_ratio"]),
    )

    records: list[ResidentConsumptionRecord] = []
    for cls_name, goods_map in init["consumption_satisfied"].items():
        cls = ResidentClass(cls_name)
        for gid, sat_ok in goods_map.items():
            q = Quantity.from_whole(1, 1000)
            records.append(
                ResidentConsumptionRecord(
                    resident_class=cls,
                    good_id=gid,
                    demanded=q,
                    supplied=q if sat_ok else Quantity.zero(1000),
                    satisfied=bool(sat_ok),
                    payment=Money.zero(100),
                )
            )

    nec_penalties = {
        ResidentClass(c): {g: _frac(v) for g, v in gmap.items()}
        for c, gmap in init["necessity_penalties"].items()
    }
    cons_bonuses = {
        ResidentClass(c): {g: _frac(v) for g, v in gmap.items()}
        for c, gmap in init["consumer_bonuses"].items()
    }

    updated_sats = update_class_satisfactions(
        populations=pops,
        current_satisfactions=sats,
        consumption_records=tuple(records),
        necessity_shortage_penalties=nec_penalties,
        consumer_good_bonuses=cons_bonuses,
        config=sat_cfg,
    )

    report = run_daily_population_flow(
        populations=pops,
        satisfactions=updated_sats,
        total_beds=int(init["total_beds"]),
        workshops=workshops,
        config=flow_cfg,
    )

    expected = golden["expected_result"]
    assert {
        cls.value: [val.numerator, val.denominator]
        for cls, val in updated_sats.items()
    } == expected["updated_satisfactions"]

    assert {
        cls.value: cnt for cls, cnt in report.populations.items()
    } == expected["final_populations"]

    assert {
        w.workshop_id: w.active_workers for w in report.workshops
    } == expected["final_workshop_workers"]

    assert {
        "upgraded_elite_to_rich": report.upgraded_elite_to_rich,
        "upgraded_middle_to_elite": report.upgraded_middle_to_elite,
        "upgraded_poor_to_middle": report.upgraded_poor_to_middle,
        "migrated_poor_to_jobs": report.migrated_poor_to_jobs,
        "migrated_poor_unemployed": report.migrated_poor_unemployed,
        "demoted_middle_to_poor": report.demoted_middle_to_poor,
    } == expected["events"]
