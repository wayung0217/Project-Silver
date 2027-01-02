"""Godot 移植專項 M3B 黃金檔產生器：階層滿意度與 5 步人口流動（population.py）。

以 Python 凍結核心（l4d-accepted）為標準答案（Oracle），產出 godot/tests/golden/m3b_population.json（緊湊 JSON，零浮點）：
- allocate_largest_remainder 平手排序、零權重與錯誤案例
- SatisfactionConfig / WorkshopLaborState / PopulationFlowConfig 驗證矩陣
- update_class_satisfactions：方案 a 非線性扣減、消費品收斂、空階層重設，以及連續 45 天／震盪 100 天 >64-bit BigFrac 壓測
- run_daily_population_flow：5 步順序、小數餘數滾存與三類歸零條件、步驟 4 同時降級、步驟 5 富戶退級隔離、P1 單調貧民保底與 60 天震盪壓測

所有分數一律以十進位字串對 [分子字串, 分母字串] 儲存，確保超過 64-bit 仍 100% 精確無損。
"""

from __future__ import annotations

import json
from dataclasses import replace
from fractions import Fraction
from pathlib import Path
from typing import Any

from scripts.godot_golden_m2 import _decimal, err_name
from silver_sim.fixed_point import Money, Quantity
from silver_sim.population import (
    PopulationFlowConfig,
    PopulationRemainderBuckets,
    SatisfactionConfig,
    WorkshopLaborState,
    allocate_largest_remainder,
    run_daily_population_flow,
    update_class_satisfactions,
)
from silver_sim.settlement import (
    RESIDENT_SUPPLY_PRIORITY,
    ResidentClass,
    ResidentConsumptionRecord,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m3b_population.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"
CONSUMPTION_JSON_PATH = REPO_ROOT / "data" / "consumption.json"

SOURCE_TAG = "g43-p7-c12-t3b"
SCHEMA_VERSION = 1
MONEY_SCALE = 100
QTY_SCALE = 1000


def parse_dec(text: str) -> Fraction:
    val = _decimal(text)
    assert val is not None
    return val


def bf_pair(f: Fraction) -> list[str]:
    return [str(f.numerator), str(f.denominator)]


def bf_cls_map(mp: dict[ResidentClass, Fraction]) -> dict[str, list[str]]:
    return {c.value: bf_pair(mp[c]) for c in RESIDENT_SUPPLY_PRIORITY if c in mp}


def int_cls_map(mp: dict[ResidentClass, int]) -> dict[str, int]:
    return {c.value: mp[c] for c in RESIDENT_SUPPLY_PRIORITY if c in mp}


def remainders_json(rem: PopulationRemainderBuckets) -> dict[str, Any]:
    return {
        "upgrade_by_class": {c.value: bf_pair(rem.upgrade_by_class[c]) for c in (ResidentClass.ELITE, ResidentClass.MIDDLE, ResidentClass.POOR)},
        "poor_migration": bf_pair(rem.poor_migration),
        "unemployed_demote_by_class": {c.value: bf_pair(rem.unemployed_demote_by_class[c]) for c in (ResidentClass.ELITE, ResidentClass.MIDDLE)},
        "rich_demote": bf_pair(rem.rich_demote),
        "leave_by_class": bf_cls_map(rem.leave_by_class),
    }


def _sat_cfg_json(cfg: SatisfactionConfig) -> dict[str, Any]:
    return {
        "sat_max": bf_pair(cfg.sat_max),
        "base_cap": bf_pair(cfg.base_cap),
        "migration_threshold": bf_pair(cfg.migration_threshold),
        "rise_step": bf_pair(cfg.rise_step),
        "fall_step": bf_pair(cfg.fall_step),
        "shortage_min_speed_ratio": bf_pair(cfg.shortage_min_speed_ratio),
        "elite_t2_quorum_promote": cfg.elite_t2_quorum_promote,
        "elite_t2_quorum_hold": cfg.elite_t2_quorum_hold,
        "elite_t2_hold_cap": bf_pair(cfg.elite_t2_hold_cap),
        "rich_t2_quorum_promote": cfg.rich_t2_quorum_promote,
        "rich_t2_quorum_hold": cfg.rich_t2_quorum_hold,
        "rich_t3_quorum_promote": cfg.rich_t3_quorum_promote,
        "rich_t3_quorum_hold": cfg.rich_t3_quorum_hold,
        "rich_hold_cap": bf_pair(cfg.rich_hold_cap),
        "quorum_item_penalty": bf_pair(cfg.quorum_item_penalty),
    }


def _flow_cfg_json(cfg: PopulationFlowConfig) -> dict[str, Any]:
    return {
        "sat_max": bf_pair(cfg.sat_max),
        "migration_threshold": bf_pair(cfg.migration_threshold),
        "leave_threshold": bf_pair(cfg.leave_threshold),
        "rich_demote_threshold": bf_pair(cfg.rich_demote_threshold),
        "daily_upgrade_rate_cap": bf_pair(cfg.daily_upgrade_rate_cap),
        "daily_unemployed_demote_ratio": bf_pair(cfg.daily_unemployed_demote_ratio),
        "migration_speed_per_point": bf_pair(cfg.migration_speed_per_point),
        "unemployed_poor_migration_threshold": cfg.unemployed_poor_migration_threshold,
        "leave_speed_per_point": bf_pair(cfg.leave_speed_per_point),
        "rich_demote_speed_per_point": bf_pair(cfg.rich_demote_speed_per_point),
        "poor_floor_vacancy_ratio": bf_pair(cfg.poor_floor_vacancy_ratio),
        "mothballed_poor_floor_weight": bf_pair(cfg.mothballed_poor_floor_weight),
        "upgrade_rate_poor_to_middle": bf_pair(cfg.upgrade_rate_poor_to_middle),
        "upgrade_rate_middle_to_elite": bf_pair(cfg.upgrade_rate_middle_to_elite),
        "upgrade_rate_elite_to_rich": bf_pair(cfg.upgrade_rate_elite_to_rich),
        "max_middle_ratio": bf_pair(cfg.max_middle_ratio),
        "max_non_poor_ratio": bf_pair(cfg.max_non_poor_ratio),
        "max_elite_ratio": bf_pair(cfg.max_elite_ratio),
        "max_elite_plus_rich_ratio": bf_pair(cfg.max_elite_plus_rich_ratio),
        "max_rich_ratio": bf_pair(cfg.max_rich_ratio),
        "rich_promotion_requires_labor_surplus": cfg.rich_promotion_requires_labor_surplus,
    }


def _ws_json(w: WorkshopLaborState) -> dict[str, Any]:
    return {
        "workshop_id": w.workshop_id,
        "worker_class": w.worker_class.value,
        "active_workers": w.active_workers,
        "max_workers": w.max_workers,
        "is_mothballed": w.is_mothballed,
        "is_city_owned": w.is_city_owned,
        "effective_max_workers": w.effective_max_workers,
    }


def _rec(cls: ResidentClass, gid: str, sat: bool) -> ResidentConsumptionRecord:
    q = Quantity.from_whole(1, QTY_SCALE)
    return ResidentConsumptionRecord(
        resident_class=cls,
        good_id=gid,
        demanded=q,
        supplied=q if sat else Quantity.zero(QTY_SCALE),
        satisfied=sat,
        payment=Money.zero(MONEY_SCALE),
    )


def _load_real_configs() -> tuple[
    SatisfactionConfig,
    PopulationFlowConfig,
    dict[ResidentClass, dict[str, Fraction]],
    dict[ResidentClass, dict[str, Fraction]],
]:
    rules = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))
    cons = json.loads(CONSUMPTION_JSON_PATH.read_text(encoding="utf-8"))
    sr = rules["satisfaction"]
    pr = rules["population_flow"]
    up_rates = pr.get("upgrade_rates_by_class", {})
    sat_cfg = SatisfactionConfig(
        sat_max=parse_dec(sr["sat_max"]),
        base_cap=parse_dec(sr["base_cap"]),
        migration_threshold=parse_dec(sr["migration_threshold"]),
        rise_step=parse_dec(sr["rise_step"]),
        fall_step=parse_dec(sr["fall_step"]),
        shortage_min_speed_ratio=parse_dec(sr["shortage_min_speed_ratio"]),
        elite_t2_quorum_promote=int(sr.get("elite_t2_quorum_promote", 3)),
        elite_t2_quorum_hold=int(sr.get("elite_t2_quorum_hold", 2)),
        elite_t2_hold_cap=parse_dec(sr.get("elite_t2_hold_cap", "75")),
        rich_t2_quorum_promote=int(sr.get("rich_t2_quorum_promote", 3)),
        rich_t2_quorum_hold=int(sr.get("rich_t2_quorum_hold", 2)),
        rich_t3_quorum_promote=int(sr.get("rich_t3_quorum_promote", 2)),
        rich_t3_quorum_hold=int(sr.get("rich_t3_quorum_hold", 1)),
        rich_hold_cap=parse_dec(sr.get("rich_hold_cap", "65")),
        quorum_item_penalty=parse_dec(sr.get("quorum_item_penalty", "3")),
    )
    flow_cfg = PopulationFlowConfig(
        sat_max=parse_dec(sr["sat_max"]),
        migration_threshold=parse_dec(sr["migration_threshold"]),
        leave_threshold=parse_dec(sr["leave_threshold"]),
        rich_demote_threshold=parse_dec(sr["rich_demote_threshold"]),
        daily_upgrade_rate_cap=parse_dec(pr["daily_upgrade_rate_cap"]),
        daily_unemployed_demote_ratio=parse_dec(pr["daily_unemployed_demote_ratio"]),
        migration_speed_per_point=parse_dec(pr["migration_speed_per_point"]),
        unemployed_poor_migration_threshold=int(pr["unemployed_poor_migration_threshold"]),
        leave_speed_per_point=parse_dec(pr["leave_speed_per_point"]),
        rich_demote_speed_per_point=parse_dec(pr["rich_demote_speed_per_point"]),
        poor_floor_vacancy_ratio=parse_dec(pr["poor_floor_vacancy_ratio"]),
        mothballed_poor_floor_weight=parse_dec(pr["mothballed_poor_floor_weight"]),
        upgrade_rate_poor_to_middle=parse_dec(up_rates.get("poor", "0.008")),
        upgrade_rate_middle_to_elite=parse_dec(up_rates.get("middle", "0.004")),
        upgrade_rate_elite_to_rich=parse_dec(up_rates.get("elite", "0.003")),
        max_middle_ratio=parse_dec(pr.get("max_middle_ratio", "0.30")),
        max_non_poor_ratio=parse_dec(pr.get("max_non_poor_ratio", "0.60")),
        max_elite_ratio=parse_dec(pr.get("max_elite_ratio", "0.20")),
        max_elite_plus_rich_ratio=parse_dec(pr.get("max_elite_plus_rich_ratio", "0.30")),
        max_rich_ratio=parse_dec(pr.get("max_rich_ratio", "0.10")),
        rich_promotion_requires_labor_surplus=bool(pr.get("rich_promotion_requires_labor_surplus", True)),
    )
    nec: dict[ResidentClass, dict[str, Fraction]] = {
        ResidentClass(c): {gid: parse_dec(v) for gid, v in gmap.items()}
        for c, gmap in cons["necessity_shortage_penalties"].items()
    }
    bon: dict[ResidentClass, dict[str, Fraction]] = {
        ResidentClass(c): {gid: parse_dec(v) for gid, v in gmap.items()}
        for c, gmap in cons["consumer_good_bonuses"].items()
    }
    return sat_cfg, flow_cfg, nec, bon


def _build_largest_remainder_cases() -> list[dict[str, Any]]:
    raw_cases: list[tuple[int, list[list[Any]]]] = [
        (4, [["ws_c", 10], ["ws_a", 10], ["ws_b", 10]]),
        (0, [["b_2", 3], ["b_1", 3]]),
        (1, [["ws_c", 2], ["ws_a", 2], ["ws_b", 2], ["ws_z", 0]]),
        (5, [["ws_3", 4], ["ws_1", 4], ["ws_2", 4], ["ws_0", 2]]),
        (7, [["b_d", 10], ["b_b", 5], ["b_a", 5], ["b_c", 0], ["b_e", 3]]),
        (13, [["w_9", 7], ["w_2", 7], ["w_5", 7], ["w_1", 11]]),
        (-1, [["ws_a", 5]]),
        (6, [["ws_a", 3], ["ws_b", 2]]),
    ]
    out: list[dict[str, Any]] = []
    for total, weights in raw_cases:
        w_tuple = tuple((str(b), int(w)) for b, w in weights)
        try:
            alloc = allocate_largest_remainder(total, w_tuple)
            res: dict[str, Any] = {"ok": True, "allocations": alloc}
        except Exception as exc:
            res = {"ok": False, "error": err_name(exc)}
        out.append({"total": total, "weights": weights, "result": res})
    return out


def _build_validation_cases(sat_cfg: SatisfactionConfig, flow_cfg: PopulationFlowConfig) -> dict[str, Any]:
    sat_specs: list[tuple[str, dict[str, Any]]] = [
        ("real_ok", _sat_cfg_json(sat_cfg)),
        ("bad_sat_max_zero", {**_sat_cfg_json(sat_cfg), "sat_max": ["0", "1"]}),
        ("bad_base_cap_gt_max", {**_sat_cfg_json(sat_cfg), "base_cap": ["101", "1"]}),
        ("bad_min_speed_zero", {**_sat_cfg_json(sat_cfg), "shortage_min_speed_ratio": ["0", "1"]}),
    ]
    sat_out: list[dict[str, Any]] = []
    for name, sp in sat_specs:
        try:
            sat_kw: dict[str, Any] = {
                k: (v if isinstance(v, int) else Fraction(int(v[0]), int(v[1])))
                for k, v in sp.items()
            }
            SatisfactionConfig(**sat_kw)
            r: dict[str, Any] = {"ok": True}
        except Exception as exc:
            r = {"ok": False, "error": err_name(exc)}
        sat_out.append({"name": name, "spec": sp, "result": r})

    ws_specs: list[tuple[str, dict[str, Any]]] = [
        ("ok_city", {"workshop_id": "ws_1", "worker_class": "poor", "active_workers": 5, "max_workers": 10, "is_mothballed": False, "is_city_owned": True, "effective_max_workers": 6}),
        ("bad_rich_class", {"workshop_id": "ws_2", "worker_class": "rich", "active_workers": 0, "max_workers": 5, "is_mothballed": False}),
        ("bad_max_zero", {"workshop_id": "ws_3", "worker_class": "poor", "active_workers": 0, "max_workers": 0, "is_mothballed": False}),
        ("bad_eff_gt_max", {"workshop_id": "ws_4", "worker_class": "middle", "active_workers": 0, "max_workers": 5, "is_mothballed": False, "effective_max_workers": 6}),
        ("bad_act_gt_max", {"workshop_id": "ws_5", "worker_class": "elite", "active_workers": 6, "max_workers": 5, "is_mothballed": False}),
    ]
    ws_out: list[dict[str, Any]] = []
    for name, sp in ws_specs:
        try:
            WorkshopLaborState(
                workshop_id=sp["workshop_id"],
                worker_class=ResidentClass(sp["worker_class"]),
                active_workers=sp["active_workers"],
                max_workers=sp["max_workers"],
                is_mothballed=sp["is_mothballed"],
                is_city_owned=sp.get("is_city_owned", True),
                effective_max_workers=sp.get("effective_max_workers", None),
            )
            r2: dict[str, Any] = {"ok": True}
        except Exception as exc:
            r2 = {"ok": False, "error": err_name(exc)}
        ws_out.append({"name": name, "spec": sp, "result": r2})

    flow_specs: list[tuple[str, dict[str, Any]]] = [
        ("real_ok", _flow_cfg_json(flow_cfg)),
        ("bad_upgrade_gt_1", {**_flow_cfg_json(flow_cfg), "daily_upgrade_rate_cap": ["2", "1"]}),
        ("bad_unemp_thresh_neg", {**_flow_cfg_json(flow_cfg), "unemployed_poor_migration_threshold": -1}),
        ("bad_moth_weight_gt_1", {**_flow_cfg_json(flow_cfg), "mothballed_poor_floor_weight": ["3", "2"]}),
    ]
    flow_out: list[dict[str, Any]] = []
    for name, sp in flow_specs:
        try:
            kw: dict[str, Any] = {
                k: (
                    v
                    if isinstance(v, (int, bool))
                    else Fraction(int(v[0]), int(v[1]))
                )
                for k, v in sp.items()
            }
            PopulationFlowConfig(**kw)
            r3: dict[str, Any] = {"ok": True}
        except Exception as exc:
            r3 = {"ok": False, "error": err_name(exc)}
        flow_out.append({"name": name, "spec": sp, "result": r3})

    return {"satisfaction_configs": sat_out, "workshops": ws_out, "flow_configs": flow_out}


def _build_satisfaction_cases(
    sat_cfg: SatisfactionConfig,
    nec: dict[ResidentClass, dict[str, Fraction]],
    bon: dict[ResidentClass, dict[str, Fraction]],
) -> dict[str, Any]:
    # 1) 單輪（含空階層、多必需品疊加、消費品目標收斂、貧民消費品）
    pops_1 = {ResidentClass.RICH: 0, ResidentClass.ELITE: 10, ResidentClass.MIDDLE: 10, ResidentClass.POOR: 10}
    cur_1 = {
        ResidentClass.RICH: Fraction(10),
        ResidentClass.ELITE: Fraction(98),
        ResidentClass.MIDDLE: Fraction(90),
        ResidentClass.POOR: Fraction(50),
    }
    recs_1 = (
        _rec(ResidentClass.ELITE, "rice", True),
        _rec(ResidentClass.ELITE, "salt", True),
        _rec(ResidentClass.ELITE, "tea", True),
        _rec(ResidentClass.ELITE, "sugar", True),
        _rec(ResidentClass.ELITE, "meat", True),
        _rec(ResidentClass.ELITE, "liquor", True),
        _rec(ResidentClass.ELITE, "tools", True),
        _rec(ResidentClass.ELITE, "cloth", True),
        _rec(ResidentClass.ELITE, "porcelain", True),
        _rec(ResidentClass.MIDDLE, "rice", True),
        _rec(ResidentClass.MIDDLE, "salt", True),
        _rec(ResidentClass.MIDDLE, "tea", True),
        _rec(ResidentClass.MIDDLE, "sugar", True),
        _rec(ResidentClass.MIDDLE, "cloth", False),
        _rec(ResidentClass.POOR, "rice", False),
        _rec(ResidentClass.POOR, "salt", False),
        _rec(ResidentClass.POOR, "tea", True),
    )
    upd_1 = update_class_satisfactions(
        populations=pops_1,
        current_satisfactions=cur_1,
        consumption_records=recs_1,
        necessity_shortage_penalties=nec,
        consumer_good_bonuses=bon,
        config=sat_cfg,
    )

    # 2) 連續 45 天單一 5 分必需品缺貨（>190-bit BigFrac 壓測）
    pops_45 = {c: 100 for c in RESIDENT_SUPPLY_PRIORITY}
    cur_45 = {c: Fraction(100) for c in RESIDENT_SUPPLY_PRIORITY}
    recs_45 = tuple(
        _rec(c, gid, gid != "porcelain" and gid != "meat" and gid != "tea" and gid != "salt")
        for c in RESIDENT_SUPPLY_PRIORITY
        for gid in sorted(set(nec.get(c, {}).keys()) | set(bon.get(c, {}).keys()))
    )
    # 讓 RICH 只缺 porcelain(5 分)，ELITE 只缺 meat(6 分)，MIDDLE 只缺 tea(6 分)，POOR 只缺 salt(10 分)
    days_45_trace: list[dict[str, Any]] = []
    for day in range(1, 46):
        cur_45 = update_class_satisfactions(
            populations=pops_45,
            current_satisfactions=cur_45,
            consumption_records=recs_45,
            necessity_shortage_penalties=nec,
            consumer_good_bonuses=bon,
            config=sat_cfg,
        )
        if day in (1, 15, 16, 30, 45):
            days_45_trace.append({"day": day, "satisfactions": bf_cls_map(cur_45)})

    # 3) 100 天奇偶震盪（單數日缺 salt 10 分、雙數日全滿足 +5；驗證 >165-bit BigFrac）
    recs_all_ok = tuple(
        _rec(c, gid, True)
        for c in RESIDENT_SUPPLY_PRIORITY
        for gid in sorted(set(nec.get(c, {}).keys()) | set(bon.get(c, {}).keys()))
    )
    recs_no_salt = tuple(
        _rec(c, gid, gid != "salt")
        for c in RESIDENT_SUPPLY_PRIORITY
        for gid in sorted(set(nec.get(c, {}).keys()) | set(bon.get(c, {}).keys()))
    )
    cur_100 = {c: Fraction(80) for c in RESIDENT_SUPPLY_PRIORITY}
    days_100_trace: list[dict[str, Any]] = []
    for day in range(1, 101):
        cur_100 = update_class_satisfactions(
            populations=pops_45,
            current_satisfactions=cur_100,
            consumption_records=(recs_no_salt if day % 2 == 1 else recs_all_ok),
            necessity_shortage_penalties=nec,
            consumer_good_bonuses=bon,
            config=sat_cfg,
        )
        if day in (1, 20, 38, 60, 100):
            days_100_trace.append({"day": day, "satisfactions": bf_cls_map(cur_100)})

    # 4) Quorum 矩陣（T2 4選3 / T3 4選2 / 保級封頂 75 與 65 / 跌破門檻扣分）
    t1_all = ("rice", "salt", "tea", "sugar")
    t2_all = ("meat", "liquor", "tools", "cloth")
    t3_all = ("porcelain", "silk", "lacquerware", "spices")
    quorum_specs: list[tuple[str, int, int, int, int]] = [
        ("elite_t2_4_t3_2_max100", 4, 2, 4, 2),
        ("elite_t2_3_t3_1_target93", 3, 1, 3, 1),
        ("elite_t2_3_t3_0_target86", 3, 0, 3, 0),
        ("elite_t2_2_hold75_rich_hold65", 2, 1, 2, 1),
        ("elite_t2_1_pen3_rich_t2_1_pen3", 1, 1, 1, 1),
        ("rich_t2_2_t3_0_pen3", 2, 0, 2, 0),
    ]
    quorum_out: list[dict[str, Any]] = []
    for qname, et2, et3, rt2, rt3 in quorum_specs:
        qpops = {c: 50 for c in RESIDENT_SUPPLY_PRIORITY}
        qcur = {ResidentClass.POOR: Fraction(80), ResidentClass.MIDDLE: Fraction(80), ResidentClass.ELITE: Fraction(90), ResidentClass.RICH: Fraction(80)}
        qrecs_list: list[ResidentConsumptionRecord] = []
        for g in t1_all:
            qrecs_list.append(_rec(ResidentClass.POOR, g, True))
            qrecs_list.append(_rec(ResidentClass.MIDDLE, g, True))
            qrecs_list.append(_rec(ResidentClass.ELITE, g, True))
            qrecs_list.append(_rec(ResidentClass.RICH, g, True))
        for i, g in enumerate(t2_all):
            qrecs_list.append(_rec(ResidentClass.MIDDLE, g, i < et2))
            qrecs_list.append(_rec(ResidentClass.ELITE, g, i < et2))
            qrecs_list.append(_rec(ResidentClass.RICH, g, i < rt2))
        for i, g in enumerate(t3_all):
            qrecs_list.append(_rec(ResidentClass.ELITE, g, i < et3))
            qrecs_list.append(_rec(ResidentClass.RICH, g, i < rt3))
        qrecs = tuple(qrecs_list)
        qexp = update_class_satisfactions(
            populations=qpops,
            current_satisfactions=qcur,
            consumption_records=qrecs,
            necessity_shortage_penalties=nec,
            consumer_good_bonuses=bon,
            config=sat_cfg,
        )
        quorum_out.append({
            "name": qname,
            "populations": int_cls_map(qpops),
            "current_satisfactions": bf_cls_map(qcur),
            "records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in qrecs],
            "expected": bf_cls_map(qexp),
        })

    return {
        "config": _sat_cfg_json(sat_cfg),
        "necessity_shortage_penalties": {c.value: {g: bf_pair(v) for g, v in m.items()} for c, m in nec.items()},
        "consumer_good_bonuses": {c.value: {g: bf_pair(v) for g, v in m.items()} for c, m in bon.items()},
        "single_step": {
            "populations": int_cls_map(pops_1),
            "current_satisfactions": bf_cls_map(cur_1),
            "records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_1],
            "expected": bf_cls_map(upd_1),
        },
        "quorum_matrix": quorum_out,
        "consec_45_days_stress": {
            "populations": int_cls_map(pops_45),
            "init_satisfactions": bf_cls_map({c: Fraction(100) for c in RESIDENT_SUPPLY_PRIORITY}),
            "records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_45],
            "days": 45,
            "checkpoints": days_45_trace,
        },
        "oscillating_100_days_stress": {
            "populations": int_cls_map(pops_45),
            "init_satisfactions": bf_cls_map({c: Fraction(80) for c in RESIDENT_SUPPLY_PRIORITY}),
            "odd_records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_no_salt],
            "even_records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_all_ok],
            "days": 100,
            "checkpoints": days_100_trace,
        },
    }


def _report_json(rep: Any) -> dict[str, Any]:
    return {
        "populations": int_cls_map(rep.populations),
        "satisfactions": bf_cls_map(rep.satisfactions),
        "workshops": [_ws_json(w) for w in rep.workshops],
        "remainders": remainders_json(rep.remainders),
        "upgraded_elite_to_rich": rep.upgraded_elite_to_rich,
        "upgraded_middle_to_elite": rep.upgraded_middle_to_elite,
        "upgraded_poor_to_middle": rep.upgraded_poor_to_middle,
        "local_hired_by_class": int_cls_map(rep.local_hired_by_class),
        "migrated_poor_to_jobs": rep.migrated_poor_to_jobs,
        "migrated_poor_unemployed": rep.migrated_poor_unemployed,
        "demoted_elite_to_middle": rep.demoted_elite_to_middle,
        "demoted_middle_to_poor": rep.demoted_middle_to_poor,
        "demoted_rich_to_elite": rep.demoted_rich_to_elite,
        "left_by_class": int_cls_map(rep.left_by_class),
        "rich_labor_guard_triggered": rep.rich_labor_guard_triggered,
    }


def _build_flow_scenarios(
    sat_cfg: SatisfactionConfig,
    flow_cfg: PopulationFlowConfig,
    nec: dict[ResidentClass, dict[str, Fraction]],
    bon: dict[ResidentClass, dict[str, Fraction]],
) -> list[dict[str, Any]]:
    scenarios: list[dict[str, Any]] = []

    # 情境 1：5 步完整交互（精英升級騰空位同日由中產補進＋貧民遷入先補職再入失業閾＋步驟 4 同時降級＋步驟 5 富戶退級隔離＋貧民保底）
    cfg1 = replace(flow_cfg, daily_upgrade_rate_cap=Fraction(20, 100), daily_unemployed_demote_ratio=Fraction(50, 100), leave_speed_per_point=Fraction(5, 100), rich_demote_speed_per_point=Fraction(5, 100), migration_speed_per_point=Fraction(1, 2), unemployed_poor_migration_threshold=5)
    ws1 = (
        WorkshopLaborState("ws_e1", ResidentClass.ELITE, 10, 10, False),
        WorkshopLaborState("ws_m1", ResidentClass.MIDDLE, 8, 12, False),
        WorkshopLaborState("ws_p1", ResidentClass.POOR, 8, 10, False),
    )
    pops1 = {ResidentClass.RICH: 10, ResidentClass.ELITE: 10, ResidentClass.MIDDLE: 10, ResidentClass.POOR: 10}
    sats1 = {ResidentClass.RICH: Fraction(36), ResidentClass.ELITE: Fraction(100), ResidentClass.MIDDLE: Fraction(100), ResidentClass.POOR: Fraction(10)}
    rep1 = run_daily_population_flow(populations=pops1, satisfactions=sats1, total_beds=100, workshops=ws1, config=cfg1)
    scenarios.append({
        "name": "five_step_full_interaction",
        "config": _flow_cfg_json(cfg1),
        "days": [
            {
                "populations": int_cls_map(pops1),
                "satisfactions": bf_cls_map(sats1),
                "total_beds": 100,
                "workshops": [_ws_json(w) for w in ws1],
                "report": _report_json(rep1),
            }
        ],
    })

    # 情境 2：小數餘數滾存＋條件中斷歸零＋觸及 hard_cap 歸零
    cfg2 = replace(flow_cfg, daily_upgrade_rate_cap=Fraction(10, 100))
    ws2: tuple[WorkshopLaborState, ...] = (WorkshopLaborState("ws_e", ResidentClass.ELITE, 5, 10, False),)
    pops2 = {ResidentClass.RICH: 0, ResidentClass.ELITE: 5, ResidentClass.MIDDLE: 0, ResidentClass.POOR: 0}
    sats2_seq = [Fraction(100), Fraction(100), Fraction(100), Fraction(90)]
    day_rows2: list[dict[str, Any]] = []
    cur_p2 = dict(pops2)
    cur_ws2: tuple[WorkshopLaborState, ...] = ws2
    cur_rem2: PopulationRemainderBuckets | None = None
    for s_val in sats2_seq:
        sats_in = {ResidentClass.ELITE: s_val, ResidentClass.RICH: Fraction(60), ResidentClass.MIDDLE: Fraction(60), ResidentClass.POOR: Fraction(60)}
        r2 = run_daily_population_flow(populations=cur_p2, satisfactions=sats_in, total_beds=20, workshops=cur_ws2, config=cfg2, remainders=cur_rem2)
        day_rows2.append({
            "populations": int_cls_map(cur_p2),
            "satisfactions": bf_cls_map(sats_in),
            "total_beds": 20,
            "workshops": [_ws_json(w) for w in cur_ws2],
            "report": _report_json(r2),
        })
        cur_p2 = r2.populations
        cur_ws2 = r2.workshops
        cur_rem2 = r2.remainders
    scenarios.append({"name": "remainder_carry_and_break_reset", "config": _flow_cfg_json(cfg2), "days": day_rows2})

    # 情境 3：P1 單調貧民保底（城市 T1 20% 限產與 0% 封存皆守 3 人，玩家封存為 0）＋空階層滿意度重設＋hard_cap 歸零
    cfg3 = replace(flow_cfg, leave_speed_per_point=Fraction(1, 1), poor_floor_vacancy_ratio=Fraction(1, 2), mothballed_poor_floor_weight=Fraction(1, 4))
    ws3_list = [
        ("city_20pct", (WorkshopLaborState("ws_c", ResidentClass.POOR, 0, 30, False, is_city_owned=True, effective_max_workers=6),)),
        ("city_0pct_mothballed", (WorkshopLaborState("ws_c", ResidentClass.POOR, 0, 30, True, is_city_owned=True, effective_max_workers=0),)),
        ("player_0pct_mothballed", (WorkshopLaborState("ws_p", ResidentClass.POOR, 0, 30, True, is_city_owned=False, effective_max_workers=0),)),
    ]
    day_rows3: list[dict[str, Any]] = []
    for label, ws_case in ws3_list:
        p_in = {ResidentClass.RICH: 0, ResidentClass.ELITE: 0, ResidentClass.MIDDLE: 0, ResidentClass.POOR: 4}
        s_in = {ResidentClass.RICH: Fraction(60), ResidentClass.ELITE: Fraction(60), ResidentClass.MIDDLE: Fraction(60), ResidentClass.POOR: Fraction(0)}
        rem_in = PopulationRemainderBuckets(
            upgrade_by_class={c: Fraction(0) for c in (ResidentClass.ELITE, ResidentClass.MIDDLE, ResidentClass.POOR)},
            poor_migration=Fraction(0),
            unemployed_demote_by_class={c: Fraction(0) for c in (ResidentClass.ELITE, ResidentClass.MIDDLE)},
            rich_demote=Fraction(0),
            leave_by_class={ResidentClass.RICH: Fraction(0), ResidentClass.ELITE: Fraction(0), ResidentClass.MIDDLE: Fraction(0), ResidentClass.POOR: Fraction(9, 10)},
        )
        r3 = run_daily_population_flow(populations=p_in, satisfactions=s_in, total_beds=100, workshops=ws_case, config=cfg3, remainders=rem_in)
        day_rows3.append({
            "label": label,
            "populations": int_cls_map(p_in),
            "satisfactions": bf_cls_map(s_in),
            "total_beds": 100,
            "workshops": [_ws_json(w) for w in ws_case],
            "init_remainders": remainders_json(rem_in),
            "report": _report_json(r3),
        })
    scenarios.append({"name": "p1_monotonic_poor_floor_and_empty_reset", "config": _flow_cfg_json(cfg3), "cases": day_rows3})

    # 情境 4：60 天真實參數滿意度＋人口流動閉環（含 >64-bit BigFrac 滾存桶跨日延續）
    ws4: tuple[WorkshopLaborState, ...] = (
        WorkshopLaborState("ws_e1", ResidentClass.ELITE, 10, 15, False),
        WorkshopLaborState("ws_m1", ResidentClass.MIDDLE, 25, 30, False),
        WorkshopLaborState("ws_p1", ResidentClass.POOR, 40, 50, False, is_city_owned=True),
        WorkshopLaborState("ws_p2", ResidentClass.POOR, 10, 20, False, is_city_owned=False),
    )
    pops4 = {ResidentClass.RICH: 15, ResidentClass.ELITE: 12, ResidentClass.MIDDLE: 30, ResidentClass.POOR: 60}
    sats4 = {ResidentClass.RICH: Fraction(50), ResidentClass.ELITE: Fraction(70), ResidentClass.MIDDLE: Fraction(75), ResidentClass.POOR: Fraction(72)}
    rem4 = PopulationRemainderBuckets.zero()
    recs_salt_short = tuple(
        _rec(c, gid, gid != "salt" and gid != "porcelain")
        for c in RESIDENT_SUPPLY_PRIORITY
        for gid in sorted(set(nec.get(c, {}).keys()) | set(bon.get(c, {}).keys()))
    )
    recs_all_ok = tuple(
        _rec(c, gid, True)
        for c in RESIDENT_SUPPLY_PRIORITY
        for gid in sorted(set(nec.get(c, {}).keys()) | set(bon.get(c, {}).keys()))
    )
    checkpoints_60: list[dict[str, Any]] = []
    cur_p4 = dict(pops4)
    cur_s4 = dict(sats4)
    cur_ws4: tuple[WorkshopLaborState, ...] = ws4
    cur_r4 = rem4
    for day in range(1, 61):
        cur_s4 = update_class_satisfactions(
            populations=cur_p4,
            current_satisfactions=cur_s4,
            consumption_records=(recs_salt_short if day % 2 == 1 else recs_all_ok),
            necessity_shortage_penalties=nec,
            consumer_good_bonuses=bon,
            config=sat_cfg,
        )
        rep4 = run_daily_population_flow(
            populations=cur_p4, satisfactions=cur_s4, total_beds=200,
            workshops=cur_ws4, config=flow_cfg, remainders=cur_r4,
        )
        cur_p4 = rep4.populations
        cur_s4 = rep4.satisfactions
        cur_ws4 = rep4.workshops
        cur_r4 = rep4.remainders
        if day in (1, 15, 30, 45, 60):
            checkpoints_60.append({"day": day, "report": _report_json(rep4)})

    scenarios.append({
        "name": "loop_60_days_big_frac_stress",
        "sat_config": _sat_cfg_json(sat_cfg),
        "config": _flow_cfg_json(flow_cfg),
        "init_populations": int_cls_map(pops4),
        "init_satisfactions": bf_cls_map(sats4),
        "total_beds": 200,
        "init_workshops": [_ws_json(w) for w in ws4],
        "odd_records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_salt_short],
        "even_records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_all_ok],
        "days": 60,
        "checkpoints": checkpoints_60,
    })

    # 情境 5：富戶餘裕勞力護欄觸發（滿員擋升＋餘數歸零）與解除後恢復晉升＋40-30-20-10 上限
    cfg5 = replace(
        flow_cfg,
        upgrade_rate_poor_to_middle=Fraction(8, 1000),
        upgrade_rate_middle_to_elite=Fraction(4, 1000),
        upgrade_rate_elite_to_rich=Fraction(3, 1000),
        rich_promotion_requires_labor_surplus=True,
    )
    ws5 = (
        WorkshopLaborState("ws_u1", ResidentClass.POOR, 900, 900, False),
    )
    guard_days_spec: list[tuple[dict[ResidentClass, int], dict[ResidentClass, Fraction], int]] = [
        # Day 1: employable = 900 == employed = 900, elite sat = 100, rich room > 0 => GUARD TRIGGERED
        ({ResidentClass.RICH: 50, ResidentClass.ELITE: 150, ResidentClass.MIDDLE: 250, ResidentClass.POOR: 500},
         {ResidentClass.RICH: Fraction(100), ResidentClass.ELITE: Fraction(100), ResidentClass.MIDDLE: Fraction(100), ResidentClass.POOR: Fraction(100)},
         1200),
        # Day 2: employable = 905 > employed = 900 => GUARD RELEASED, promote resumes within cap
        ({ResidentClass.RICH: 50, ResidentClass.ELITE: 150, ResidentClass.MIDDLE: 250, ResidentClass.POOR: 505},
         {ResidentClass.RICH: Fraction(100), ResidentClass.ELITE: Fraction(100), ResidentClass.MIDDLE: Fraction(100), ResidentClass.POOR: Fraction(100)},
         1200),
        # Day 3: rich already at 10% cap (100 of 1000) => blocked by pyramid cap, guard NOT triggered
        ({ResidentClass.RICH: 100, ResidentClass.ELITE: 200, ResidentClass.MIDDLE: 300, ResidentClass.POOR: 400},
         {ResidentClass.RICH: Fraction(100), ResidentClass.ELITE: Fraction(100), ResidentClass.MIDDLE: Fraction(100), ResidentClass.POOR: Fraction(100)},
         1200),
    ]
    day_rows5: list[dict[str, Any]] = []
    cur_r5: PopulationRemainderBuckets | None = None
    for p5, s5, beds5 in guard_days_spec:
        r5 = run_daily_population_flow(
            populations=p5, satisfactions=s5, total_beds=beds5,
            workshops=ws5, config=cfg5, remainders=cur_r5,
        )
        day_rows5.append({
            "populations": int_cls_map(p5),
            "satisfactions": bf_cls_map(s5),
            "total_beds": beds5,
            "workshops": [_ws_json(w) for w in ws5],
            "report": _report_json(r5),
        })
        cur_r5 = r5.remainders
    scenarios.append({"name": "rich_labor_guard_and_pyramid_40_30_20_10", "config": _flow_cfg_json(cfg5), "days": day_rows5})

    # 情境 6：100 天真實參數滿意度＋人口流動閉環（含 >64-bit BigFrac 滾存桶逐日 0 diff 對齊）
    ws6: tuple[WorkshopLaborState, ...] = (
        WorkshopLaborState("ws_e1", ResidentClass.ELITE, 10, 15, False),
        WorkshopLaborState("ws_m1", ResidentClass.MIDDLE, 25, 30, False),
        WorkshopLaborState("ws_p1", ResidentClass.POOR, 40, 50, False, is_city_owned=True),
        WorkshopLaborState("ws_p2", ResidentClass.POOR, 10, 20, False, is_city_owned=False),
    )
    pops6 = {ResidentClass.RICH: 15, ResidentClass.ELITE: 120, ResidentClass.MIDDLE: 220, ResidentClass.POOR: 500}
    sats6 = {ResidentClass.RICH: Fraction(70), ResidentClass.ELITE: Fraction(90), ResidentClass.MIDDLE: Fraction(95), ResidentClass.POOR: Fraction(95)}
    rem6 = PopulationRemainderBuckets.zero()
    checkpoints_100: list[dict[str, Any]] = []
    cur_p6 = dict(pops6)
    cur_s6 = dict(sats6)
    cur_ws6: tuple[WorkshopLaborState, ...] = ws6
    cur_r6 = rem6
    for day in range(1, 101):
        cur_s6 = update_class_satisfactions(
            populations=cur_p6,
            current_satisfactions=cur_s6,
            consumption_records=(recs_salt_short if day % 5 == 1 else recs_all_ok),
            necessity_shortage_penalties=nec,
            consumer_good_bonuses=bon,
            config=sat_cfg,
        )
        rep6 = run_daily_population_flow(
            populations=cur_p6, satisfactions=cur_s6, total_beds=1200,
            workshops=cur_ws6, config=flow_cfg, remainders=cur_r6,
        )
        cur_p6 = rep6.populations
        cur_s6 = rep6.satisfactions
        cur_ws6 = rep6.workshops
        cur_r6 = rep6.remainders
        checkpoints_100.append({"day": day, "report": _report_json(rep6)})

    scenarios.append({
        "name": "loop_100_days_big_frac_stress",
        "sat_config": _sat_cfg_json(sat_cfg),
        "config": _flow_cfg_json(flow_cfg),
        "init_populations": int_cls_map(pops6),
        "init_satisfactions": bf_cls_map(sats6),
        "total_beds": 1200,
        "init_workshops": [_ws_json(w) for w in ws6],
        "odd_records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_salt_short],
        "even_records": [{"resident_class": r.resident_class.value, "good_id": r.good_id, "satisfied": r.satisfied} for r in recs_all_ok],
        "days": 100,
        "checkpoints": checkpoints_100,
    })

    return scenarios


def build() -> dict[str, Any]:
    sat_cfg, flow_cfg, nec, bon = _load_real_configs()
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "largest_remainder_cases": _build_largest_remainder_cases(),
        "validation_cases": _build_validation_cases(sat_cfg, flow_cfg),
        "satisfaction_cases": _build_satisfaction_cases(sat_cfg, nec, bon),
        "flow_scenarios": _build_flow_scenarios(sat_cfg, flow_cfg, nec, bon),
    }
