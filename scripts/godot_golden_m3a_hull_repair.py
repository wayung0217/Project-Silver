"""Godot 移植專項 M3A 黃金檔產生器：船體自然損耗與進港船塢維修（以 Python 凍結核心為 Oracle）。

產出 godot/tests/golden/m3a_hull_repair.json（緊湊 JSON；零浮點，分數一律 [分子, 分母] 整數對）：
- config_cases     HullRepairConfig 全部驗證分支
- shipyard_cases   PortShipyard 全部驗證分支
- pure_cases       分區與航速、航程損耗、三段連續積分防拆單工期、修船費、分帳與二分搜尋可負擔目標比例
- scenarios        以真實 Fleet／Ship／Ledger／HullRepairManager 逐步執行，並用假會計引擎錄製
                   record_ship_repair 呼叫；輸入船隊一律寫成「標準化船隊字典」。
                   嚴禁寫死任何 ship_type_id（全部來自 data/ships.json 動態讀取）。
"""

from __future__ import annotations

import json
import sys
from dataclasses import replace
from fractions import Fraction
from pathlib import Path
from typing import Any, cast

from silver_sim.accounting import AccountingEngine
from silver_sim.fixed_point import Money
from silver_sim.fleet import (
    Fleet,
    FleetNotDockedAtPortError,
    FleetNotDockedError,
    FleetRepairInProgressError,
    Ship,
    ShipTypeSpec,
)
from silver_sim.hull_repair import (
    FleetRepairQuote,
    FleetRepairReceipt,
    HullRepairConfig,
    HullRepairManager,
    HullRepairTelemetry,
    PortShipyard,
    RepairTriggerKind,
    classify_hull_zone,
    compute_hull_speed_multiplier,
    compute_max_affordable_target_ratio,
    compute_repair_hours,
    compute_repair_ticks,
    compute_revenue_split_transfers,
    compute_ship_repair_cost,
    compute_voyage_hull_wear_ratio,
)
from silver_sim.ledger import AccountId, AccountType, ExpenseNature, Ledger
from silver_sim.sea_chart import SeaLane, SeaRoute, VoyageState
from silver_sim.world_data import load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"
OUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m3a_hull_repair.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
MONEY_SCALE_DEFAULT = 100
MONEY_SCALE_ALT = 1000
QTY_SCALE_TEST = 1000
TICKS_PER_DAY = 24
TRADER_INITIAL_RAW = 5_000_000
FLEET_START_PORT = "port_a"

ERROR_NAMES = {
    "InvalidMoneyFlowError",
    "InsufficientFundsError",
    "ConservationViolationError",
    "StaleLedgerCursorError",
    "FleetNotDockedError",
    "FleetNotDockedAtPortError",
    "FleetRepairInProgressError",
    "RuntimeError",
    "ValueError",
    "KeyError",
    "TypeError",
    "ZeroDivisionError",
}

DOCK_A = ("dockyard", "dy_a")
DOCK_B = ("dockyard", "dy_b")
CITY_A = ("city", "c_a")
TREASURY_A = ("city_treasury", "ct_a")
GOV_A = ("gov", "g_a")
MARS = ("mars_pool", "MARS_POOL")


def _max_raw(st: ShipTypeSpec, hull_scale: int = 100) -> int:
    val = st.max_hull * hull_scale
    assert val.denominator == 1
    return val.numerator


def _hull_pct(st: ShipTypeSpec, pct: int, hull_scale: int = 100) -> int:
    return (_max_raw(st, hull_scale) * pct) // 100


def fr(x: Fraction) -> list[int]:
    return [x.numerator, x.denominator]


def err_name(exc: BaseException) -> str:
    name = type(exc).__name__
    if name not in ERROR_NAMES:
        raise AssertionError(f"未預期的例外類別 {name}: {exc}")
    return name


def acct(a: Any) -> AccountId:
    return AccountId(AccountType(a[0]), a[1])


def acct_row(a: AccountId) -> list[str]:
    return [a.account_type.value, a.entity_id]


def frac_in(v: Any) -> Any:
    if isinstance(v, (list, tuple)) and len(v) == 2 and not isinstance(v[0], bool) and not isinstance(v[1], bool):
        return Fraction(v[0], v[1])
    return v


def ship_type_dict(st: ShipTypeSpec) -> dict[str, Any]:
    return {
        "ship_type_id": st.ship_type_id,
        "speed_cells_per_tick": fr(st.speed_cells_per_tick),
        "effective_reference_price": fr(st.effective_reference_price),
        "repair_cost_multiplier": fr(st.repair_cost_multiplier),
        "base_wear_rate_per_sailing_day": fr(st.base_wear_rate_per_sailing_day),
        "rough_sea_wear_factor": fr(st.rough_sea_wear_factor),
    }


def fleet_dict(fl: Fleet) -> dict[str, Any]:
    return {
        "fleet_id": fl.fleet_id,
        "owner_account": acct_row(fl.owner_account),
        "status": fl.status.value,
        "current_port_id": fl.current_port_id,
        "arrived_tick": fl.arrived_tick,
        "repair_complete_tick": fl.repair_complete_tick,
        "min_depart_tick_floor": fl.min_depart_tick_floor,
        "ships": [
            {
                "ship_id": s.ship_id,
                "ship_type_id": s.ship_type.ship_type_id,
                "max_hull_raw": s.max_hull_raw,
                "current_hull_raw": s.effective_hull_raw,
                "ship_type": ship_type_dict(s.ship_type),
            }
            for s in fl.ships
        ],
    }


def route_dict(r: SeaRoute) -> dict[str, Any]:
    return {
        "total": fr(r.total_distance_cells),
        "segments": [[seg.from_node_id, seg.to_node_id, fr(seg.distance_cells), fr(seg.sea_condition_wear_mult)] for seg in r.segments],
        "wear_ratio": fr(r.weighted_wear_distance_ratio),
    }


def cfg_dict(**over: Any) -> dict[str, Any]:
    base: dict[str, Any] = {
        "enabled": True,
        "enable_consumable_materials": False,
        "allow_manual_negative_repair_overdraft": False,
        "hull_scale": 100,
        "hours_per_day": 24,
        "natural_wear_floor_ratio": [1, 10],
        "yellow_zone_upper_ratio": [3, 5],
        "yellow_min_speed_ratio": [1, 2],
        "red_zone_mandatory_ratio": [1, 5],
        "routine_repair_threshold_ratio": [7, 10],
        "routine_repair_target_ratio": [1, 1],
        "emergency_repair_target_ratio": [2, 5],
        "full_repair_cost_ratio_of_ship_price": [1, 5],
        "red_zone_repair_hours_per_pct": [6, 1],
        "yellow_zone_repair_hours_per_pct": [4, 1],
        "green_zone_repair_hours_per_pct": [1, 2],
        "default_dockyard_price_multiplier": [1, 1],
        "default_dockyard_speed_multiplier": [1, 1],
        "default_city_revenue_share": [0, 1],
        "default_gov_revenue_share": [0, 1],
        "default_mars_revenue_share": [0, 1],
        "default_dockyard_revenue_share": [1, 1],
        "routine_repair_working_capital_per_fleet_ship": [2500, 1],
    }
    base.update(over)
    return base


def build_cfg(d: dict[str, Any]) -> HullRepairConfig:
    frac_keys = {
        "natural_wear_floor_ratio", "yellow_zone_upper_ratio", "yellow_min_speed_ratio",
        "red_zone_mandatory_ratio", "routine_repair_threshold_ratio", "routine_repair_target_ratio",
        "emergency_repair_target_ratio", "full_repair_cost_ratio_of_ship_price",
        "red_zone_repair_hours_per_pct", "yellow_zone_repair_hours_per_pct", "green_zone_repair_hours_per_pct",
        "default_dockyard_price_multiplier", "default_dockyard_speed_multiplier",
        "default_city_revenue_share", "default_gov_revenue_share", "default_mars_revenue_share",
        "default_dockyard_revenue_share", "routine_repair_working_capital_per_fleet_ship",
    }
    kw = {k: (frac_in(v) if k in frac_keys else v) for k, v in d.items()}
    return HullRepairConfig(**kw)


def sy_dict(
    port_id: str,
    *,
    owner: Any = DOCK_A,
    city: Any = CITY_A,
    gov: Any = GOV_A,
    price_mult: Any = (1, 1),
    speed_mult: Any = (1, 1),
    shares: tuple[Any, Any, Any, Any] = ((0, 1), (0, 1), (0, 1), (1, 1)),
    consume: bool = False,
) -> dict[str, Any]:
    def f(v: Any) -> Any:
        return list(v) if isinstance(v, tuple) else v

    return {
        "port_id": port_id,
        "owner_account": f(owner),
        "city_account": f(city),
        "gov_account": f(gov),
        "price_multiplier": f(price_mult),
        "speed_multiplier": f(speed_mult),
        "city_share": f(shares[0]),
        "gov_share": f(shares[1]),
        "mars_share": f(shares[2]),
        "dockyard_share": f(shares[3]),
        "consume_materials": consume,
    }


def build_sy(d: dict[str, Any]) -> PortShipyard:
    return PortShipyard(
        port_id=d["port_id"],
        owner_account=acct(d["owner_account"]),
        city_account=acct(d["city_account"]),
        gov_account=acct(d["gov_account"]),
        price_multiplier=frac_in(d["price_multiplier"]),
        speed_multiplier=frac_in(d["speed_multiplier"]),
        city_share=frac_in(d["city_share"]),
        gov_share=frac_in(d["gov_share"]),
        mars_share=frac_in(d["mars_share"]),
        dockyard_share=frac_in(d["dockyard_share"]),
        consume_materials=d["consume_materials"],
    )


# ====================================================================== 靜態驗證案例

def build_config_cases() -> list[dict[str, Any]]:
    variants: list[tuple[str, dict[str, Any]]] = [
        ("default_empty", {}),
        ("default_full", cfg_dict()),
        ("disabled", cfg_dict(enabled=False)),
        ("enabled_not_bool", cfg_dict(enabled=1)),
        ("consumable_not_bool", cfg_dict(enable_consumable_materials="no")),
        ("overdraft_not_bool", cfg_dict(allow_manual_negative_repair_overdraft=0)),
        ("hull_scale_bool", cfg_dict(hull_scale=True)),
        ("hull_scale_zero", cfg_dict(hull_scale=0)),
        ("hours_zero", cfg_dict(hours_per_day=0)),
        ("hours_not_int", cfg_dict(hours_per_day="24")),
        ("floor_over_red", cfg_dict(natural_wear_floor_ratio=[1, 4])),
        ("red_ge_yellow", cfg_dict(red_zone_mandatory_ratio=[3, 5])),
        ("yellow_over_one", cfg_dict(yellow_zone_upper_ratio=[6, 5])),
        ("min_speed_zero", cfg_dict(yellow_min_speed_ratio=[0, 1])),
        ("emerg_le_red", cfg_dict(emergency_repair_target_ratio=[1, 5])),
        ("routine_thresh_over_target", cfg_dict(routine_repair_threshold_ratio=[4, 5], routine_repair_target_ratio=[3, 5])),
        ("routine_thresh_zero", cfg_dict(routine_repair_threshold_ratio=[0, 1])),
        ("cost_ratio_neg", cfg_dict(full_repair_cost_ratio_of_ship_price=[-1, 10])),
        ("price_mult_zero", cfg_dict(default_dockyard_price_multiplier=[0, 1])),
        ("speed_mult_zero", cfg_dict(default_dockyard_speed_multiplier=[0, 1])),
        ("shares_not_one", cfg_dict(default_dockyard_revenue_share=[1, 2])),
        ("frac_not_pair", cfg_dict(yellow_min_speed_ratio="0.5")),
        ("frac_zero_den", cfg_dict(yellow_min_speed_ratio=[1, 0])),
    ]
    out: list[dict[str, Any]] = []
    for name, d in variants:
        res: dict[str, Any]
        try:
            if name == "default_empty":
                HullRepairConfig()
            else:
                build_cfg(d)
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        out.append({"name": name, "spec": d, "result": res})
    return out


def build_shipyard_cases() -> dict[str, Any]:
    accounts = [
        DOCK_A, DOCK_B, CITY_A, TREASURY_A, GOV_A,
        ("player", "p1"), ("trader", "t1"), ("city_lord", "l1"), ("lighterage", "lg1"),
    ]
    variants: list[tuple[str, dict[str, Any]]] = [
        ("ok_dockyard", sy_dict("p1")),
        ("ok_city", sy_dict("p1", owner=CITY_A, shares=((1, 1), (0, 1), (0, 1), (0, 1)))),
        ("ok_treasury", sy_dict("p1", owner=TREASURY_A, city=TREASURY_A)),
        ("ok_gov", sy_dict("p1", owner=GOV_A)),
        ("ok_player", sy_dict("p1", owner=("player", "p1"))),
        ("ok_mars", sy_dict("p1", owner=MARS)),
        ("empty_port", sy_dict("")),
        ("owner_trader", sy_dict("p1", owner=("trader", "t1"))),
        ("owner_lord", sy_dict("p1", owner=("city_lord", "l1"))),
        ("owner_lighterage", sy_dict("p1", owner=("lighterage", "lg1"))),
        ("city_is_gov", sy_dict("p1", city=GOV_A)),
        ("gov_is_city", sy_dict("p1", gov=CITY_A)),
        ("price_mult_zero", sy_dict("p1", price_mult=[0, 1])),
        ("speed_mult_neg", sy_dict("p1", speed_mult=[-1, 1])),
        ("share_neg", sy_dict("p1", shares=((0, 1), (-1, 2), (1, 2), (1, 1)))),
        ("share_sum_bad", sy_dict("p1", shares=((1, 3), (1, 3), (0, 1), (0, 1)))),
    ]
    cases: list[dict[str, Any]] = []
    for name, d in variants:
        res: dict[str, Any]
        try:
            build_sy(d)
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        cases.append({"name": name, "spec": d, "result": res})
    return {"accounts": [list(a) for a in accounts], "cases": cases}


# ====================================================================== 純函式測試集

def build_pure_cases(types: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    cfg_on = HullRepairConfig()
    cfg_off = HullRepairConfig(enabled=False)

    ratios = [
        Fraction(0, 1), Fraction(1, 10), Fraction(1, 5), Fraction(21, 100),
        Fraction(2, 5), Fraction(3, 5), Fraction(61, 100), Fraction(7, 10), Fraction(1, 1),
    ]
    zone_speed: list[dict[str, Any]] = []
    for en, cfg in ((True, cfg_on), (False, cfg_off)):
        for r in ratios:
            zone_speed.append({
                "enabled": en,
                "ratio": fr(r),
                "zone": classify_hull_zone(r, cfg).value,
                "speed_mult": fr(compute_hull_speed_multiplier(r, cfg)),
            })

    # 航程自然損耗（涵蓋全部真實船型＋多種海況航路＋邊界錯誤）。
    empty_route = SeaRoute("a", "a", (), ("a",), Fraction(0, 1))
    calm_route = SeaRoute("a", "b", (SeaLane("a", "b", Fraction(12, 1)),), ("a", "b"), Fraction(12, 1))
    storm_route = SeaRoute(
        "a", "c",
        (
            SeaLane("a", "b", Fraction(6, 1), Fraction(1, 1)),
            SeaLane("b", "c", Fraction(9, 1), Fraction(5, 2)),
        ),
        ("a", "b", "c"),
        Fraction(15, 1),
    )
    zero_wear_st = replace(next(iter(types.values())), base_wear_rate_per_sailing_day=Fraction(0, 1))
    wear_cases: list[dict[str, Any]] = []
    for tid in sorted(types):
        st = types[tid]
        for r_obj, tk in ((empty_route, 10), (calm_route, 36), (storm_route, 47)):
            w = compute_voyage_hull_wear_ratio(r_obj, tk, TICKS_PER_DAY, st)
            wear_cases.append({
                "route": route_dict(r_obj),
                "ticks": tk,
                "ticks_per_day": TICKS_PER_DAY,
                "ship_type": ship_type_dict(st),
                "result": {"ok": True, "wear": fr(w)},
            })
    wear_cases.append({
        "route": route_dict(storm_route), "ticks": 24, "ticks_per_day": TICKS_PER_DAY,
        "ship_type": ship_type_dict(zero_wear_st),
        "result": {"ok": True, "wear": fr(compute_voyage_hull_wear_ratio(storm_route, 24, TICKS_PER_DAY, zero_wear_st))},
    })
    for bad_tk, bad_tpd in ((0, 24), (-3, 24), (10, 0)):
        try:
            compute_voyage_hull_wear_ratio(calm_route, bad_tk, bad_tpd, zero_wear_st)
            res_w: dict[str, Any] = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res_w = {"error": err_name(exc)}
        wear_cases.append({
            "route": route_dict(calm_route), "ticks": bad_tk, "ticks_per_day": bad_tpd,
            "ship_type": ship_type_dict(zero_wear_st), "result": res_w,
        })

    # 修船工期與可加性防拆單三元組。
    repair_hours_cases: list[dict[str, Any]] = []
    pts = [Fraction(0, 1), Fraction(1, 10), Fraction(1, 5), Fraction(7, 20), Fraction(3, 5), Fraction(4, 5), Fraction(1, 1)]
    for sm in (Fraction(1, 1), Fraction(3, 2), Fraction(2, 3)):
        for i, a in enumerate(pts):
            for b in pts[i:]:
                h = compute_repair_hours(a, b, cfg_on, dockyard_speed_multiplier=sm)
                tks = compute_repair_ticks(h, ticks_per_day=TICKS_PER_DAY, hours_per_day=cfg_on.hours_per_day)
                repair_hours_cases.append({
                    "a": fr(a), "b": fr(b), "speed_mult": fr(sm),
                    "hours": fr(h), "ticks": tks,
                })
    # 倒掛與邊界夾制。
    repair_hours_cases.append({
        "a": [4, 5], "b": [1, 5], "speed_mult": [1, 1],
        "hours": fr(compute_repair_hours(Fraction(4, 5), Fraction(1, 5), cfg_on)),
        "ticks": compute_repair_ticks(Fraction(0, 1), ticks_per_day=TICKS_PER_DAY),
    })
    anti_split_triples = [
        ([1, 10], [1, 5], [7, 10], [1, 1]),
        ([1, 10], [2, 5], [1, 1], [3, 2]),
        ([15, 100], [35, 100], [85, 100], [4, 5]),
    ]
    repair_err_cases: list[dict[str, Any]] = []
    for bad_op, fn in (
        ("bad_speed", lambda: compute_repair_hours(Fraction(1, 5), Fraction(3, 5), cfg_on, dockyard_speed_multiplier=Fraction(0, 1))),
        ("bad_ticks_per_day", lambda: compute_repair_ticks(Fraction(1, 1), ticks_per_day=0)),
        ("bad_hours_per_day", lambda: compute_repair_ticks(Fraction(1, 1), ticks_per_day=24, hours_per_day=0)),
        ("bad_price_mult", lambda: compute_ship_repair_cost(Fraction(1, 5), Fraction(3, 5), zero_wear_st, cfg_on, dockyard_price_multiplier=Fraction(0, 1), money_scale=MONEY_SCALE_DEFAULT)),
    ):
        try:
            fn()
            r_err: dict[str, Any] = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            r_err = {"error": err_name(exc)}
        repair_err_cases.append({"op": bad_op, "result": r_err})

    # 修船費（全部真實船型）。
    cost_cases: list[dict[str, Any]] = []
    for tid in sorted(types):
        st = types[tid]
        for scale in (MONEY_SCALE_DEFAULT, MONEY_SCALE_ALT):
            for pm in (Fraction(1, 1), Fraction(7, 5)):
                c = compute_ship_repair_cost(
                    Fraction(1, 5), Fraction(1, 1), st, cfg_on,
                    dockyard_price_multiplier=pm, money_scale=scale,
                )
                cost_cases.append({
                    "a": [1, 5], "b": [1, 1], "ship_type": ship_type_dict(st),
                    "price_mult": fr(pm), "money_scale": scale, "cost_raw": c.raw,
                })

    # 分流。
    split_specs = [
        ("dockyard_only", sy_dict("p")),
        ("odd_quarters_merged", sy_dict("p", owner=CITY_A, shares=((1, 3), (1, 3), (1, 6), (1, 6)))),
        ("mars_primary", sy_dict("p", shares=((0, 1), (0, 1), (3, 7), (4, 7)))),
    ]
    split_cases: list[dict[str, Any]] = []
    for name, sd in split_specs:
        sy = build_sy(sd)
        for tot in (0, -1, 1, 7, 100, 10_007):
            tr = compute_revenue_split_transfers(Money._from_trusted_raw(tot, MONEY_SCALE_DEFAULT), sy)
            split_cases.append({
                "name": name, "shipyard": sd, "total_raw": tot,
                "transfers": [[a.account_type.value, a.entity_id, m.raw] for a, m in tr],
            })

    # compute_max_affordable_target_ratio。
    st_list = [types[t] for t in sorted(types)]
    mixed_fleet = Fleet(
        fleet_id="f_afford",
        owner_account=acct(("player", "p1")),
        ships=(
            Ship("s1", st_list[0], hull_scale=100, current_hull_raw=_hull_pct(st_list[0], 15)),
            Ship("s2", st_list[-1], hull_scale=100, current_hull_raw=_hull_pct(st_list[-1], 50)),
        ),
        port_id=FLEET_START_PORT, qty_scale=QTY_SCALE_TEST, money_scale=MONEY_SCALE_DEFAULT,
    )
    sy_a = build_sy(sy_dict(FLEET_START_PORT, price_mult=(11, 10)))
    afford_cases: list[dict[str, Any]] = []
    for cash in (0, 10_000, 150_000, 500_000, 5_000_000):
        best = compute_max_affordable_target_ratio(
            mixed_fleet, Money._from_trusted_raw(cash, MONEY_SCALE_DEFAULT), sy_a, cfg_on,
            min_target_ratio=Fraction(2, 5), max_target_ratio=Fraction(1, 1),
        )
        afford_cases.append({
            "fleet": fleet_dict(mixed_fleet),
            "shipyard": sy_dict(FLEET_START_PORT, price_mult=(11, 10)),
            "cash_raw": cash,
            "min_ratio": [2, 5],
            "max_ratio": [1, 1],
            "best": None if best is None else fr(best),
        })

    return {
        "zone_speed": zone_speed,
        "wear_cases": wear_cases,
        "repair_hours_cases": repair_hours_cases,
        "anti_split_triples": anti_split_triples,
        "repair_err_cases": repair_err_cases,
        "cost_cases": cost_cases,
        "split_cases": split_cases,
        "afford_cases": afford_cases,
    }


# ====================================================================== 情境錄製

class FakeAccounting:
    def __init__(self) -> None:
        self.events: list[dict[str, Any]] = []

    def record_ship_repair(
        self,
        *,
        payer_account: AccountId,
        fleet_id: str,
        net_paid_raw: int,
        revenue_transfers: Any,
    ) -> None:
        self.events.append({
            "kind": "record_ship_repair",
            "payer_account": acct_row(payer_account),
            "fleet_id": fleet_id,
            "net_paid_raw": net_paid_raw,
            "revenue_transfers": [[a.account_type.value, a.entity_id, m.raw] for a, m in revenue_transfers],
        })


def quote_json(q: FleetRepairQuote) -> dict[str, Any]:
    return {
        "fleet_id": q.fleet_id,
        "port_id": q.port_id,
        "requested_target_ratio": fr(q.requested_target_ratio),
        "ships": [
            {
                "ship_id": s.ship_id,
                "ship_type_id": s.ship_type_id,
                "start_hull_raw": s.start_hull_raw,
                "target_hull_raw": s.target_hull_raw,
                "max_hull_raw": s.max_hull_raw,
                "start_ratio": fr(s.start_ratio),
                "target_ratio": fr(s.target_ratio),
                "repair_hours": fr(s.repair_hours),
                "repair_ticks": s.repair_ticks,
                "repair_cost": s.repair_cost.raw,
            }
            for s in q.ships
        ],
        "total_cost": q.total_cost.raw,
        "fleet_repair_hours": fr(q.fleet_repair_hours),
        "fleet_repair_ticks": q.fleet_repair_ticks,
        "repaired_ship_count": q.repaired_ship_count,
    }


def receipt_json(r: FleetRepairReceipt) -> dict[str, Any]:
    return {
        "fleet_id": r.fleet_id,
        "port_id": r.port_id,
        "trigger_kind": r.trigger_kind.value,
        "round_index": r.round_index,
        "current_tick": r.current_tick,
        "repair_complete_tick": r.repair_complete_tick,
        "requested_target_ratio": fr(r.requested_target_ratio),
        "quoted_total_cost": r.quoted_total_cost.raw,
        "net_paid_cost": r.net_paid_cost.raw,
        "passive_credit_used": r.passive_credit_used.raw,
        "repaired_ship_count": r.repaired_ship_count,
        "revenue_transfers": [[a.account_type.value, a.entity_id, m.raw] for a, m in r.revenue_transfers],
        "quote": quote_json(r.quote),
    }


def tel_export(t: HullRepairTelemetry, mgr: HullRepairManager) -> dict[str, Any]:
    def accts(d: dict[AccountId, int]) -> list[list[Any]]:
        return [
            [a.account_type.value, a.entity_id, v]
            for a, v in sorted(d.items(), key=lambda kv: (kv[0].account_type.value, kv[0].entity_id))
        ]

    cache_rows = [
        [fid, c[0], c[1], c[2], fr(c[3]), c[4], fr(c[5]), fr(c[6]), c[7], c[8]]
        for fid, c in sorted(mgr._routine_defer_cache.items())
    ]
    return {
        "total_repair_cost_raw": t.total_repair_cost_raw,
        "dockyard_received_raw": t.dockyard_received_raw,
        "split_received_total_raw": t.split_received_total_raw,
        "repair_spend_by_account_raw": accts(t.repair_spend_by_account_raw),
        "dockyard_received_by_account_raw": accts(t.dockyard_received_by_account_raw),
        "repair_fleet_events": t.repair_fleet_events,
        "repair_ship_events": t.repair_ship_events,
        "routine_repair_events": t.routine_repair_events,
        "mandatory_repair_events": t.mandatory_repair_events,
        "manual_repair_events": t.manual_repair_events,
        "manual_emergency_repair_events": t.manual_emergency_repair_events,
        "routine_repair_deferred_low_cash": t.routine_repair_deferred_low_cash,
        "emergency_credit_repair_events": t.emergency_credit_repair_events,
        "emergency_credit_total_raw": t.emergency_credit_total_raw,
        "min_observed_hull_ratio": fr(t.min_observed_hull_ratio),
        "yellow_slowed_departures": t.yellow_slowed_departures,
        "illegal_damaged_or_repairing_departure_count": t.illegal_damaged_or_repairing_departure_count,
        "scheduled_extra_repair_ticks": t.scheduled_extra_repair_ticks,
        "scheduled_extra_repair_ship_ticks": t.scheduled_extra_repair_ship_ticks,
        "deferred_arrivals": [[fid, tk] for fid, tk in sorted(t._deferred_arrivals)],
        "routine_defer_cache": cache_rows,
    }


def make_fleet(
    fleet_id: str,
    owner: tuple[str, str],
    ships: list[tuple[str, ShipTypeSpec, int]],
    *,
    port_id: str = FLEET_START_PORT,
    arrived: int = 0,
    repair: int = 0,
    floor: int = 0,
    hull_scale: int = 100,
) -> Fleet:
    return Fleet(
        fleet_id=fleet_id,
        owner_account=acct(owner),
        ships=tuple(Ship(ship_id=sid, ship_type=st, hull_scale=hull_scale, current_hull_raw=h) for sid, st, h in ships),
        port_id=port_id,
        qty_scale=QTY_SCALE_TEST,
        money_scale=MONEY_SCALE_DEFAULT,
        arrived_tick=arrived,
        repair_complete_tick=repair,
        min_depart_tick_floor=floor,
    )


class Scenario:
    def __init__(
        self,
        name: str,
        config: dict[str, Any],
        shipyards: dict[str, dict[str, Any]],
        accounts: list[tuple[str, str, int]],
        *,
        allow_negative_buy: bool = False,
    ) -> None:
        self.name = name
        self.config = config
        self.shipyards = shipyards
        self.accounts = accounts
        self.allow_negative_buy = allow_negative_buy
        self.ledger = Ledger(MONEY_SCALE_DEFAULT, trader_allow_negative_buy=allow_negative_buy)
        for t, e, init in accounts:
            self.ledger.register_account(acct((t, e)), Money._from_trusted_raw(init, MONEY_SCALE_DEFAULT))
        self.manager = HullRepairManager(
            config=build_cfg(config),
            shipyards_by_port={pid: build_sy(sd) for pid, sd in shipyards.items()},
            ticks_per_day=TICKS_PER_DAY,
            money_scale=MONEY_SCALE_DEFAULT,
        )
        self.engine = FakeAccounting()
        self.manager.set_accounting_engine(cast(AccountingEngine, self.engine))
        self.ops: list[dict[str, Any]] = []

    def _fleet_update(self, fl: Fleet, before_hulls: dict[str, int], before_complete: int) -> dict[str, Any] | None:
        changed = {
            s.ship_id: s.effective_hull_raw
            for s in fl.ships
            if s.effective_hull_raw != before_hulls[s.ship_id]
        }
        if not changed and fl.repair_complete_tick == before_complete:
            return None
        return {"ship_hull_raw": changed, "repair_complete_tick": fl.repair_complete_tick}

    def checks(self, fl: Fleet, port_id: str, balance_raw: int, allow_neg: bool, has_cargo: bool) -> None:
        self.ops.append({
            "op": "checks",
            "fleet": fleet_dict(fl),
            "port_id": port_id,
            "balance_raw": balance_raw,
            "allow_negative_buy": allow_neg,
            "has_cargo": has_cargo,
            "result": {
                "ship_zones": [self.manager.ship_zone(s).value for s in fl.ships],
                "effective_speed": fr(self.manager.fleet_effective_speed(fl)),
                "requires_mandatory": self.manager.fleet_requires_mandatory_repair(fl),
                "needs_auto_eval": self.manager.needs_auto_repair_evaluation(
                    fl, port_id, balance_raw=balance_raw, allow_negative_buy=allow_neg, has_cargo=has_cargo
                ),
            },
        })

    def arrival_wear(self, fl: Fleet, route: SeaRoute, departed_tick: int, tick: int) -> None:
        fd = fleet_dict(fl)
        before_h = {s.ship_id: s.effective_hull_raw for s in fl.ships}
        before_c = fl.repair_complete_tick
        if route.segments:
            voy = VoyageState.start(
                route, departed_tick=departed_tick,
                speed_cells_per_tick=Fraction(1, 1), min_voyage_ticks=1,
            )
        else:
            voy = VoyageState(
                route=route, departed_tick=departed_tick,
                speed_cells_per_tick=Fraction(1, 1), remaining_total_cells=Fraction(0, 1),
                current_segment_index=0, remaining_segment_cells=Fraction(0, 1), eta_ticks=0,
            )
        res: dict[str, Any]
        try:
            self.manager.apply_arrival_wear(fl, voy, current_tick=tick)
            res = {"ok": True, "fleet_update": self._fleet_update(fl, before_h, before_c)}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({
            "op": "arrival_wear",
            "fleet": fd,
            "voyage": {"departed_tick": departed_tick, "route": route_dict(route)},
            "tick": tick,
            "result": res,
            "telemetry": tel_export(self.manager.telemetry, self.manager),
        })

    def execute_repair(
        self,
        fl: Fleet,
        port_id: str,
        *,
        rnd: int,
        tick: int,
        min_stay: int,
        target: Any,
        trigger: RepairTriggerKind,
        nature: ExpenseNature,
    ) -> None:
        fd = fleet_dict(fl)
        before_h = {s.ship_id: s.effective_hull_raw for s in fl.ships}
        before_c = fl.repair_complete_tick
        self.engine.events.clear()
        res: dict[str, Any]
        try:
            rc = self.manager.execute_repair(
                fl, port_id, ledger=self.ledger, round_index=rnd, current_tick=tick,
                port_min_stay_ticks=min_stay, target_ratio=frac_in(target),
                trigger_kind=trigger, expense_nature=nature,
            )
            upd = None if rc.repaired_ship_count == 0 else self._fleet_update(fl, before_h, before_c)
            res = {
                "ok": True,
                "receipt": receipt_json(rc),
                "fleet_update": upd,
                "accounting_events": list(self.engine.events),
            }
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({
            "op": "execute_repair",
            "fleet": fd,
            "port_id": port_id,
            "round": rnd,
            "tick": tick,
            "min_stay": min_stay,
            "target": list(target) if isinstance(target, tuple) else target,
            "trigger": trigger.value,
            "nature": nature.value,
            "result": res,
            "telemetry": tel_export(self.manager.telemetry, self.manager),
        })

    def auto_repair(
        self,
        fl: Fleet,
        port_id: str,
        *,
        rnd: int,
        tick: int,
        min_stay: int,
        allow_neg: bool,
        mandatory_only: bool = False,
        thresh_ov: list[int] | None = None,
        target_ov: list[int] | None = None,
        wc_ov: list[int] | None = None,
    ) -> None:
        fd = fleet_dict(fl)
        before_h = {s.ship_id: s.effective_hull_raw for s in fl.ships}
        before_c = fl.repair_complete_tick
        self.engine.events.clear()
        res: dict[str, Any]
        try:
            rc = self.manager.try_auto_repair_fleet(
                fl, port_id, ledger=self.ledger, round_index=rnd, current_tick=tick,
                port_min_stay_ticks=min_stay, allow_negative_buy=allow_neg,
                mandatory_only=mandatory_only,
                routine_threshold_override=None if thresh_ov is None else Fraction(*thresh_ov),
                routine_target_override=None if target_ov is None else Fraction(*target_ov),
                working_capital_per_ship_override=None if wc_ov is None else Fraction(*wc_ov),
            )
            if rc is None:
                res = {"ok": True, "receipt": None, "fleet_update": None, "accounting_events": []}
            else:
                upd = None if rc.repaired_ship_count == 0 else self._fleet_update(fl, before_h, before_c)
                res = {
                    "ok": True,
                    "receipt": receipt_json(rc),
                    "fleet_update": upd,
                    "accounting_events": list(self.engine.events),
                }
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({
            "op": "auto_repair",
            "fleet": fd,
            "port_id": port_id,
            "round": rnd,
            "tick": tick,
            "min_stay": min_stay,
            "allow_negative_buy": allow_neg,
            "opts": {
                "mandatory_only": mandatory_only,
                "routine_threshold_override": thresh_ov,
                "routine_target_override": target_ov,
                "working_capital_per_ship_override": wc_ov,
            },
            "result": res,
            "telemetry": tel_export(self.manager.telemetry, self.manager),
        })

    def record_departure(self, fl: Fleet, tick: int) -> None:
        self.manager.record_departure(fl, current_tick=tick)
        self.ops.append({
            "op": "record_departure",
            "fleet": fleet_dict(fl),
            "tick": tick,
            "telemetry": tel_export(self.manager.telemetry, self.manager),
        })

    def credit(self, target: tuple[str, str], amount: int, rnd: int) -> None:
        from silver_sim.ledger import MoneyFlowCategory, TransferSpec
        self.ledger.transfer(rnd, TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE, from_account=acct(CITY_A),
            to_account=acct(target), amount=Money._from_trusted_raw(amount, MONEY_SCALE_DEFAULT),
            nature=ExpenseNature.PASSIVE, memo="topup",
        ))
        self.ops.append({"op": "credit", "to": list(target), "amount_raw": amount, "round": rnd})

    def snapshot(self) -> None:
        led = self.ledger
        led.assert_conservation(None)
        self.ops.append({
            "op": "snapshot",
            "result": {
                "accounts": [[a.account_type.value, a.entity_id, led.balance_of(a).raw] for a in led.list_accounts()],
                "total_entry_count": led.total_entry_count,
                "telemetry": tel_export(self.manager.telemetry, self.manager),
            },
        })

    def finish(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "ticks_per_day": TICKS_PER_DAY,
            "money_scale": MONEY_SCALE_DEFAULT,
            "allow_negative_buy": self.allow_negative_buy,
            "config": self.config,
            "shipyards": self.shipyards,
            "accounts": [list(a) for a in self.accounts],
            "ops": self.ops,
        }


# ====================================================================== 具體情境

def scenario_arrival_wear(types: dict[str, ShipTypeSpec]) -> list[dict[str, Any]]:
    st_list = [types[t] for t in sorted(types)]
    storm = SeaRoute(
        "p_a", "p_b",
        (SeaLane("p_a", "x", Fraction(10, 1), Fraction(3, 1)), SeaLane("x", "p_b", Fraction(10, 1), Fraction(2, 1))),
        ("p_a", "x", "p_b"), Fraction(20, 1),
    )
    empty = SeaRoute("p_a", "p_a", (), ("p_a",), Fraction(0, 1))
    shipyards = {FLEET_START_PORT: sy_dict(FLEET_START_PORT)}
    accts: list[tuple[str, str, int]] = [
        (DOCK_A[0], DOCK_A[1], 0),
        (CITY_A[0], CITY_A[1], 0),
        (GOV_A[0], GOV_A[1], 0),
        ("trader", "tr1", 100_000),
    ]

    sc_on = Scenario("arrival_wear_and_floor", cfg_dict(), shipyards, accts)
    fl = make_fleet(
        "f_wear", ("trader", "tr1"),
        [(f"s{i}", st, _max_raw(st)) for i, st in enumerate(st_list)],
    )
    sc_on.arrival_wear(fl, empty, 10, 20)
    sc_on.arrival_wear(fl, storm, 20, 20)  # 同 tick 仍視作 >= 1 tick
    sc_on.arrival_wear(fl, storm, 20, 1200)  # 長途應觸及 10% 保底
    sc_on.arrival_wear(fl, storm, 1200, 2400)  # 已達保底不再減
    # 原本就低於保底的船不繼續扣減。
    fl_low = make_fleet("f_low", ("trader", "tr1"), [("sl", st_list[0], _hull_pct(st_list[0], 5))])
    sc_on.arrival_wear(fl_low, storm, 0, 500)
    sc_on.checks(fl, FLEET_START_PORT, 100_000, False, False)
    sc_on.snapshot()

    sc_off = Scenario("disabled_wear_and_checks", cfg_dict(enabled=False), shipyards, accts)
    fl2 = make_fleet("f_dis", ("trader", "tr1"), [("s0", st_list[0], _hull_pct(st_list[0], 15))])
    sc_off.arrival_wear(fl2, storm, 0, 500)
    sc_off.checks(fl2, FLEET_START_PORT, 0, False, False)
    sc_off.auto_repair(fl2, FLEET_START_PORT, rnd=1, tick=10, min_stay=4, allow_neg=False)
    sc_off.record_departure(fl2, 10)
    sc_off.execute_repair(fl2, FLEET_START_PORT, rnd=1, tick=10, min_stay=4, target=(1, 1),
                          trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    sc_off.snapshot()
    return [sc_on.finish(), sc_off.finish()]


def scenario_auto_repair_paths(types: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    st_list = [types[t] for t in sorted(types)]
    st0 = st_list[0]
    st_big = st_list[-1]
    sy = {
        FLEET_START_PORT: sy_dict(
            FLEET_START_PORT, price_mult=(11, 10), speed_mult=(5, 4),
            shares=((1, 10), (1, 10), (1, 10), (7, 10)),
        ),
    }
    accts: list[tuple[str, str, int]] = [
        (DOCK_A[0], DOCK_A[1], 0),
        (CITY_A[0], CITY_A[1], 2_000_000),
        (GOV_A[0], GOV_A[1], 0),
        ("player", "rich", 10_000_000),
        ("player", "mid", 45_000),
        ("player", "broke", 0),
        ("player", "neg", -500),
        ("trader", "tr_low", 50_000),
        ("trader", "tr_neg", 0),
    ]
    sc = Scenario("auto_repair_paths", cfg_dict(), sy, accts, allow_negative_buy=False)

    # 1. 綠燈略過、黃燈帶貨略過常規、mandatory_only 對黃燈略過。
    fl_green = make_fleet("fg", ("player", "rich"), [("s0", st0, _hull_pct(st0, 80))])
    sc.checks(fl_green, FLEET_START_PORT, 10_000_000, False, False)
    sc.auto_repair(fl_green, FLEET_START_PORT, rnd=1, tick=10, min_stay=4, allow_neg=False)

    fl_yellow = make_fleet("fy", ("player", "rich"), [("s0", st0, _hull_pct(st0, 50))])
    sc.checks(fl_yellow, FLEET_START_PORT, 10_000_000, False, True)  # has_cargo=True -> 不評常規
    sc.auto_repair(fl_yellow, FLEET_START_PORT, rnd=1, tick=10, min_stay=4, allow_neg=False, mandatory_only=True)
    # 2. 常規保養（足額 ACTIVE）。
    sc.auto_repair(fl_yellow, FLEET_START_PORT, rnd=2, tick=10, min_stay=4, allow_neg=False)

    # 3. 常規保養周轉金不足暫緩：同停留只計數一次 + 快取命中；加現金超過門檻後立即進修。
    fl_defer = make_fleet("fdef", ("trader", "tr_low"), [("s0", st0, _hull_pct(st0, 50))], arrived=20)
    sc.auto_repair(fl_defer, FLEET_START_PORT, rnd=3, tick=20, min_stay=4, allow_neg=False)
    sc.checks(fl_defer, FLEET_START_PORT, 50_000, False, False)  # 快取命中應回 false
    sc.auto_repair(fl_defer, FLEET_START_PORT, rnd=3, tick=25, min_stay=4, allow_neg=False)  # deferred 不重算
    sc.credit(("trader", "tr_low"), 1_000_000, 3)
    sc.checks(fl_defer, FLEET_START_PORT, 1_050_000, False, False)  # 快取失效應回 true
    sc.auto_repair(fl_defer, FLEET_START_PORT, rnd=4, tick=26, min_stay=4, allow_neg=False)

    # 4. allow_negative_buy=True 忽略周轉金（PASSIVE）。
    fl_neg_allow = make_fleet("fna", ("trader", "tr_neg"), [("s0", st0, _hull_pct(st0, 50))])
    sc.auto_repair(fl_neg_allow, FLEET_START_PORT, rnd=5, tick=30, min_stay=4, allow_neg=True)

    # 5. 紅線（<=20%）三條路徑：
    # 5a 足額含周轉金 -> AUTO_MANDATORY (ACTIVE)
    fl_r1 = make_fleet("fr1", ("player", "rich"), [("s0", st0, _hull_pct(st0, 15))], arrived=40)
    sc.auto_repair(fl_r1, FLEET_START_PORT, rnd=6, tick=40, min_stay=4, allow_neg=False)
    # 5b 現款不足周轉金但夠部分修 (>=40%) -> AUTO_MANDATORY (ACTIVE) 至 best_ratio
    fl_r2 = make_fleet("fr2", ("player", "mid"), [("s0", st0, _hull_pct(st0, 15))], arrived=40)
    sc.auto_repair(fl_r2, FLEET_START_PORT, rnd=7, tick=40, min_stay=4, allow_neg=False)
    # 5c 0 現金與負餘額 -> 紅線被動保底急救 40% (AUTO_EMERGENCY_CREDIT, PASSIVE)
    fl_r3 = make_fleet("fr3", ("player", "broke"), [("s0", st_big, _hull_pct(st_big, 12))], arrived=40)
    sc.auto_repair(fl_r3, FLEET_START_PORT, rnd=8, tick=40, min_stay=4, allow_neg=False)
    fl_r4 = make_fleet("fr4", ("player", "neg"), [("s0", st_big, _hull_pct(st_big, 12))], arrived=40)
    sc.auto_repair(fl_r4, FLEET_START_PORT, rnd=9, tick=40, min_stay=4, allow_neg=False)
    # 5d 自訂 routine_target_override < 40% 且 0 現金：紅線仍保底 40%
    fl_r5 = make_fleet("fr5", ("player", "broke"), [("s0", st0, _hull_pct(st0, 15))], arrived=41)
    sc.auto_repair(fl_r5, FLEET_START_PORT, rnd=10, tick=41, min_stay=4, allow_neg=False, target_ov=[3, 10])
    # 5e 自訂 routine_threshold_override 與 wc_ov
    fl_r6 = make_fleet("fr6", ("player", "rich"), [("s0", st0, _hull_pct(st0, 75))], arrived=42)
    sc.auto_repair(fl_r6, FLEET_START_PORT, rnd=11, tick=42, min_stay=4, allow_neg=False, thresh_ov=[4, 5], wc_ov=[100, 1])
    # 5f 正在修船中不重複進修
    sc.auto_repair(fl_r1, FLEET_START_PORT, rnd=12, tick=41, min_stay=4, allow_neg=False)

    sc.snapshot()
    return sc.finish()


def scenario_manual_and_errors(types: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    st_list = [types[t] for t in sorted(types)]
    st0, st1 = st_list[0], st_list[1]
    sy = {
        FLEET_START_PORT: sy_dict(FLEET_START_PORT),
        "self_dock": sy_dict("self_dock", owner=("player", "self_owner"), shares=((0, 1), (0, 1), (0, 1), (1, 1))),
    }
    accts: list[tuple[str, str, int]] = [
        (DOCK_A[0], DOCK_A[1], 0),
        (CITY_A[0], CITY_A[1], 0),
        (GOV_A[0], GOV_A[1], 0),
        ("player", "rich", 1_000_000),
        ("player", "poor", 10),
        ("player", "self_owner", 50_000),
    ]
    sc = Scenario("manual_and_errors", cfg_dict(), sy, accts)

    # 手動一般／急救＋零修理艘數＋自營船塢免自轉。
    fl = make_fleet(
        "fm1", ("player", "rich"),
        [("s0", st0, _hull_pct(st0, 50)), ("s1", st1, _hull_pct(st1, 15))],
        arrived=10,
    )
    sc.execute_repair(fl, FLEET_START_PORT, rnd=1, tick=12, min_stay=4, target=(2, 5),
                      trigger=RepairTriggerKind.MANUAL_EMERGENCY, nature=ExpenseNature.PASSIVE)
    # 正在修船中再呼叫應報 FleetRepairInProgressError。
    sc.execute_repair(fl, FLEET_START_PORT, rnd=1, tick=13, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    # record_departure：未完修違規 + 紅船違規 + 黃船降速 + 綠船正常。
    sc.record_departure(fl, 13)
    fl_red = make_fleet("f_dep_r", ("player", "rich"), [("sr", st0, _hull_pct(st0, 20))])
    sc.record_departure(fl_red, 20)
    fl_yel = make_fleet("f_dep_y", ("player", "rich"), [("sy", st0, _hull_pct(st0, 45))])
    sc.record_departure(fl_yel, 20)
    fl_grn = make_fleet("f_dep_g", ("player", "rich"), [("sg", st0, _max_raw(st0))])
    sc.record_departure(fl_grn, 20)

    # 完修後再手動修至 1/1，然後重覆對已滿耐久呼叫（repaired_ship_count == 0）。
    done_tick = fl.repair_complete_tick + 1
    sc.execute_repair(fl, FLEET_START_PORT, rnd=2, tick=done_tick, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    sc.execute_repair(fl, FLEET_START_PORT, rnd=2, tick=done_tick + 1000, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)

    # 自營船塢（owner == payer）略過自轉（net_paid == 0）。
    fl_self = make_fleet("f_self", ("player", "self_owner"), [("s0", st0, _hull_pct(st0, 50))], port_id="self_dock")
    sc.execute_repair(fl_self, "self_dock", rnd=3, tick=10, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)

    # 各種錯誤：餘額不足、航行中、停他港、未知船塢、非法 target_ratio。
    fl_poor = make_fleet("f_poor", ("player", "poor"), [("sp", st0, _hull_pct(st0, 50))])
    sc.execute_repair(fl_poor, FLEET_START_PORT, rnd=4, tick=10, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    sc.execute_repair(fl_poor, "wrong_port", rnd=4, tick=10, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    sc.execute_repair(fl_poor, "no_yard", rnd=4, tick=10, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    fl_at_y = make_fleet("f_ay", ("player", "poor"), [("sp", st0, _hull_pct(st0, 50))], port_id="no_yard")
    sc.execute_repair(fl_at_y, "no_yard", rnd=4, tick=10, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    sc.execute_repair(fl_poor, FLEET_START_PORT, rnd=4, tick=10, min_stay=4, target=(0, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    sc.execute_repair(fl_poor, FLEET_START_PORT, rnd=4, tick=10, min_stay=4, target="bad",
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)
    # 航行中錯誤：start_voyage。
    fl_sail = make_fleet("f_sail", ("player", "rich"), [("ss", st0, _hull_pct(st0, 50))])
    route = SeaRoute(FLEET_START_PORT, "port_b", (SeaLane(FLEET_START_PORT, "port_b", Fraction(10, 1)),),
                     (FLEET_START_PORT, "port_b"), Fraction(10, 1))
    fl_sail.start_voyage(VoyageState.start(route, departed_tick=1, speed_cells_per_tick=Fraction(1, 1), min_voyage_ticks=1))
    sc.execute_repair(fl_sail, FLEET_START_PORT, rnd=4, tick=5, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)

    # 未註冊付款方 → KeyError。
    fl_ghost = make_fleet("f_gh", ("player", "ghost"), [("sg", st0, _hull_pct(st0, 50))])
    sc.execute_repair(fl_ghost, FLEET_START_PORT, rnd=4, tick=5, min_stay=4, target=(1, 1),
                      trigger=RepairTriggerKind.MANUAL, nature=ExpenseNature.ACTIVE)

    sc.snapshot()
    return sc.finish()


# ====================================================================== 對外

def build() -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR, validate=False)
    wage = bundle.rules.sailor_wage_per_day
    types: dict[str, ShipTypeSpec] = {
        st.ship_type_id: st.to_spec(sailor_wage_per_day=wage) for st in bundle.ship_types
    }
    hr_rules = bundle.rules.hull_wear_repair
    assert hr_rules is not None
    # 交叉驗證：預設 cfg_dict() 必須與 data/economy_rules.json hull_wear_repair 一致。
    assert build_cfg(cfg_dict()) == hr_rules.to_hull_repair_config(), "cfg_dict() 與 economy_rules.json 不一致"

    scenarios: list[dict[str, Any]] = []
    scenarios.extend(scenario_arrival_wear(types))
    scenarios.append(scenario_auto_repair_paths(types))
    scenarios.append(scenario_manual_and_errors(types))

    # 僅用於讓 mypy 認得這些錯誤類別有被引用。
    _ = (FleetNotDockedError, FleetNotDockedAtPortError, FleetRepairInProgressError)
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "money_scale": MONEY_SCALE_DEFAULT,
        "ticks_per_day": TICKS_PER_DAY,
        "config_cases": build_config_cases(),
        "shipyard_cases": build_shipyard_cases(),
        "pure_cases": build_pure_cases(types),
        "scenarios": scenarios,
    }


def main() -> int:
    g = build()
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(g, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
    OUT_PATH.write_text(text, encoding="utf-8")
    print(f"寫入 {OUT_PATH}（{len(text)} bytes）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
