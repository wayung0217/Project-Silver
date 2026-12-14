"""Godot 移植專項 M3B 黃金檔產生器：船隊、貨艙與全球貨物守恆（fleet.py）。

以 Python 凍結核心（l4d-accepted）為標準答案（Oracle），產出 godot/tests/golden/m3b_fleet.json（緊湊 JSON，零浮點）：
- 動態讀取 data/ships.json 全 8 種實船型＋ShipTypeSpec / Ship 驗證與錯誤矩陣
- CargoHold 雙成本桶（含稅總成本 vs 不含稅會計成本）、貨齡保留、跳港與清倉歸零
- 停港市場買賣（含 record_market_buy / record_market_sell 會計事件）、倉船互搬、超載原子拒絕
- merge_fleets / split_fleet 防作弊冷卻繼承、原子容量驗證與 retire_fleets_for_reorg 事件
- add_ship_to_fleet 原地加船快取刷新且不歸零損益（空 accounting_events）
- 串接 M3A HarborLighterage 與 HullRepairManager 之完整靠港／損耗／駁船／修船／冷卻／出航情境
- 全世界貨物守恆（含在途船艙、施工與造船消耗＋違例偵測）
"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import _decimal, aid, load_pricing_inputs, profile_for
from scripts.godot_golden_m3a_hull_repair import (
    acct_row,
    build_cfg as hull_build_cfg,
    build_sy,
    cfg_dict as hull_cfg_dict,
    sy_dict,
)
from scripts.godot_golden_m3a_lighterage import (
    build_config as lt_build_cfg,
    build_spec as lt_build_spec,
    cfg_dict as lt_cfg_dict,
    spec_dict as lt_spec_dict,
)
from silver_sim.accounting import AccountingEngine
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    CargoHold,
    CargoLotAge,
    Fleet,
    FleetRegistry,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
    fleet_sell_to_market,
    snapshot_global_goods,
    transfer_fleet_to_warehouse,
    transfer_warehouse_to_fleet,
    verify_global_goods_conservation,
)
from silver_sim.harbor_lighterage import HarborLighterageManager
from silver_sim.hull_repair import HullRepairConfig, HullRepairManager
from silver_sim.ledger import AccountId, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world_data import load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m3b_fleet.json"
SHIPS_JSON_PATH = REPO_ROOT / "data" / "ships.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
MONEY_SCALE = 100
QTY_SCALE = 1000
HULL_SCALE = 100
TICKS_PER_DAY = 24
MIN_VOYAGE_TICKS = 1
PORT_MIN_STAY_TICKS = 8
GOODS = ["rice", "salt", "tea", "silk", "cannons"]
SPECIALTY = ["tea", "silk"]
DEFAULT_CONSUMPTION: dict[str, Fraction] = {
    "rice": Fraction(10),
    "salt": Fraction(3),
    "tea": Fraction(5, 2),
    "silk": Fraction(1, 3),
    "cannons": Fraction(0),
}
ERROR_NAMES = {
    "ValueError",
    "TypeError",
    "KeyError",
    "InsufficientStockError",
    "CargoCapacityExceededError",
    "FleetNotDockedError",
    "FleetNotDockedAtPortError",
    "FleetOwnershipError",
    "PortStayNotMetError",
    "FleetHullTooDamagedError",
    "FleetRepairInProgressError",
    "GlobalGoodsConservationError",
}


def err_name(exc: BaseException) -> str:
    name = type(exc).__name__
    if name not in ERROR_NAMES:
        raise AssertionError(f"未預期的例外類別 {name}: {exc}")
    return name


def frac_pair(f: Fraction) -> list[int]:
    return [f.numerator, f.denominator]


class FakeFleetAccounting:
    """假的 AccountingEngine：收集市場、駁船、修船與拆併隊歸檔事件供 GDScript 逐欄比對。"""

    def __init__(self) -> None:
        self.events: list[dict[str, Any]] = []

    def retire_fleets_for_reorg(
        self,
        *,
        owner_account: AccountId,
        fleet_ids: tuple[str, ...],
    ) -> None:
        self.events.append(
            {
                "kind": "retire_fleets_for_reorg",
                "owner_account": acct_row(owner_account),
                "fleet_ids": list(fleet_ids),
            }
        )

    def record_market_buy(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_market_buy",
                "city_account": acct_row(kw["city_account"]),
                "gov_account": acct_row(kw["gov_account"]),
                "buyer_account": acct_row(kw["buyer_account"]),
                "fleet_id": kw["fleet_id"],
                "trade_amount_raw": kw["trade_amount_raw"],
                "city_tax_raw": kw["city_tax_raw"],
                "gov_tax_raw": kw["gov_tax_raw"],
                "city_cogs_raw": kw["city_cogs_raw"],
                "city_tax_account": acct_row(kw["city_tax_account"]),
            }
        )

    def record_market_sell(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_market_sell",
                "city_account": acct_row(kw["city_account"]),
                "gov_account": acct_row(kw["gov_account"]),
                "seller_account": acct_row(kw["seller_account"]),
                "fleet_id": kw["fleet_id"],
                "trade_amount_raw": kw["trade_amount_raw"],
                "city_tax_raw": kw["city_tax_raw"],
                "gov_tax_raw": kw["gov_tax_raw"],
                "seller_cogs_raw": kw["seller_cogs_raw"],
                "city_tax_account": acct_row(kw["city_tax_account"]),
            }
        )

    def pop_market_events(self, rnd: int, city_id: str, good_id: str, qty_raw: int) -> list[dict[str, Any]]:
        out = [
            {**ev, "round": rnd, "city_id": city_id, "good_id": good_id, "qty_raw": qty_raw}
            for ev in self.events
        ]
        self.events.clear()
        return out

    def record_harbor_lighterage(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_harbor_lighterage",
                "payer_account": acct_row(kw["payer_account"]),
                "fleet_id": kw["fleet_id"],
                "net_paid_raw": kw["net_paid_raw"],
                "revenue_transfers": [
                    [acct.account_type.value, acct.entity_id, amt.raw]
                    for acct, amt in kw["revenue_transfers"]
                ],
            }
        )

    def record_ship_repair(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_ship_repair",
                "payer_account": acct_row(kw["payer_account"]),
                "fleet_id": kw["fleet_id"],
                "net_paid_raw": kw["net_paid_raw"],
                "revenue_transfers": [
                    [acct.account_type.value, acct.entity_id, amt.raw]
                    for acct, amt in kw["revenue_transfers"]
                ],
            }
        )

    def pop_events(self) -> list[dict[str, Any]]:
        out = list(self.events)
        self.events.clear()
        return out


def ship_type_json(st: ShipTypeSpec) -> dict[str, Any]:
    return {
        "ship_type_id": st.ship_type_id,
        "speed_cells_per_tick": frac_pair(st.speed_cells_per_tick),
        "cargo_capacity": frac_pair(st.cargo_capacity),
        "crew_wage_per_day": frac_pair(st.crew_wage_per_day),
        "min_crew": st.min_crew,
        "standard_crew": st.standard_crew,
        "max_crew": st.max_crew,
        "sailor_wage_per_day": frac_pair(st.sailor_wage_per_day) if st.sailor_wage_per_day is not None else None,
        "max_hull": frac_pair(st.max_hull),
        "base_wear_rate_per_sailing_day": frac_pair(st.base_wear_rate_per_sailing_day),
        "rough_sea_wear_factor": frac_pair(st.rough_sea_wear_factor),
        "base_price": frac_pair(st.base_price),
        "ship_role": st.ship_role.value,
        "buildable": st.buildable,
        "capturable": st.capturable,
        "draft_class": st.draft_class.value,
        "cannons": st.cannons,
        "deterrence_rating": frac_pair(st.deterrence_rating),
        "boarding_mult": frac_pair(st.boarding_mult),
        "anti_boarding": st.anti_boarding,
        "origin_region": st.origin_region,
        "repair_cost_multiplier": frac_pair(st.repair_cost_multiplier),
        "reference_price": frac_pair(st.reference_price),
        "build_days": st.build_days,
        "effective_reference_price": frac_pair(st.effective_reference_price),
        "is_ai_trade_ship": st.is_ai_trade_ship,
        "is_deep_draft": st.is_deep_draft,
    }


def ship_json(sh: Ship) -> dict[str, Any]:
    return {
        "ship_id": sh.ship_id,
        "ship_type_id": sh.ship_type.ship_type_id,
        "crew_count": sh.effective_crew_count,
        "hull_scale": sh.hull_scale,
        "current_hull_raw": sh.effective_hull_raw,
        "max_hull_raw": sh.max_hull_raw,
        "hull_ratio": frac_pair(sh.hull_ratio),
        "current_hull": frac_pair(sh.current_hull),
        "daily_crew_wage": frac_pair(sh.daily_crew_wage),
    }


def fleet_snapshot(fl: Fleet, hull_cfg: HullRepairConfig | None = None) -> dict[str, Any]:
    slots: dict[str, list[int]] = {}
    lot_ages: dict[str, list[int]] = {}
    for gid in fl.cargo_hold.list_goods():
        q_raw = fl.cargo_hold.quantity_of(gid).raw
        c_raw = fl.cargo_hold.total_cost_of(gid).raw
        ex_raw = fl.cargo_hold.ex_tax_cost_raw_of(gid)
        slots[gid] = [q_raw, c_raw, ex_raw]
        age = fl.cargo_hold.lot_age_of(gid)
        if age is not None:
            lot_ages[gid] = [age.hops_held, age.first_loaded_tick]
    voy_snap: dict[str, Any] | None = None
    if fl.voyage is not None:
        voy_snap = {
            "origin": fl.voyage.route.origin_port_id,
            "destination": fl.voyage.route.destination_port_id,
            "departed_tick": fl.voyage.departed_tick,
            "speed": frac_pair(fl.voyage.speed_cells_per_tick),
            "remaining_total": frac_pair(fl.voyage.remaining_total_cells),
            "eta": fl.voyage.eta_ticks,
        }
    return {
        "fleet_id": fl.fleet_id,
        "owner_account": acct_row(fl.owner_account),
        "status": fl.status.value,
        "current_port_id": fl.current_port_id,
        "arrived_tick": fl.arrived_tick,
        "home_port_id": fl.home_port_id,
        "repair_complete_tick": fl.repair_complete_tick,
        "min_depart_tick_floor": fl.min_depart_tick_floor,
        "ships": [ship_json(s) for s in fl.ships],
        "min_hull_ratio": frac_pair(fl.min_hull_ratio),
        "has_deep_draft_ship": fl.has_deep_draft_ship,
        "deep_draft_cargo_capacity": frac_pair(fl.deep_draft_cargo_capacity),
        "speed_cells_per_tick": frac_pair(fl.speed_cells_per_tick),
        "effective_speed_cells_per_tick": frac_pair(fl.effective_speed_cells_per_tick(hull_cfg)),
        "total_cargo_capacity": frac_pair(fl.total_cargo_capacity),
        "crew_wage_per_day": frac_pair(fl.crew_wage_per_day),
        "total_crew": fl.total_crew,
        "voyage": voy_snap,
        "cargo_slots": slots,
        "lot_ages": lot_ages,
        "total_ex_tax_value_raw": fl.cargo_hold.total_ex_tax_inventory_value_raw(),
    }


def _decode_ship_type_kw(raw: dict[str, Any]) -> dict[str, Any]:
    frac_keys = {
        "speed_cells_per_tick",
        "cargo_capacity",
        "crew_wage_per_day",
        "sailor_wage_per_day",
        "max_hull",
        "base_wear_rate_per_sailing_day",
        "rough_sea_wear_factor",
        "base_price",
        "deterrence_rating",
        "boarding_mult",
        "repair_cost_multiplier",
        "reference_price",
    }
    kw: dict[str, Any] = {}
    for k, v in raw.items():
        if k in frac_keys and v is not None:
            kw[k] = Fraction(v[0], v[1])
        else:
            kw[k] = v
    return kw


def _build_ship_type_cases() -> tuple[dict[str, ShipTypeSpec], dict[str, Any]]:
    bundle = load_world_data(REPO_ROOT / "data", validate=True)
    rules = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))
    sailor_wage = _decimal(rules["shipping"]["sailor_wage_per_day"])
    assert sailor_wage is not None
    real_specs: dict[str, ShipTypeSpec] = {
        st_data.ship_type_id: st_data.to_spec(sailor_wage_per_day=sailor_wage)
        for st_data in bundle.ship_types
    }

    real_out = [
        {"ship_type_id": st.ship_type_id, "result": {"ok": True, "ship_type": ship_type_json(st)}}
        for _, st in sorted(real_specs.items())
    ]

    synthetic_specs: list[tuple[str, dict[str, Any]]] = [
        (
            "std_max_auto_align",
            {
                "ship_type_id": "test_auto",
                "speed_cells_per_tick": [3, 2],
                "cargo_capacity": [120, 1],
                "crew_wage_per_day": [20, 1],
                "min_crew": 10,
                "sailor_wage_per_day": [2, 1],
                "base_price": [4000, 1],
            },
        ),
        (
            "ref_price_fills_base",
            {
                "ship_type_id": "test_ref",
                "speed_cells_per_tick": [1, 1],
                "cargo_capacity": [50, 1],
                "crew_wage_per_day": [10, 1],
                "reference_price": [5000, 1],
                "ship_role": "armed_trade",
                "draft_class": "deep",
            },
        ),
        ("err_empty_id", {"ship_type_id": "", "speed_cells_per_tick": [1, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [5, 1]}),
        ("err_zero_speed", {"ship_type_id": "bad_spd", "speed_cells_per_tick": [0, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [5, 1]}),
        ("err_std_lt_min", {"ship_type_id": "bad_crew", "speed_cells_per_tick": [1, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [10, 1], "min_crew": 10, "standard_crew": 8}),
        ("err_wage_mismatch", {"ship_type_id": "bad_wage", "speed_cells_per_tick": [1, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [19, 1], "min_crew": 10, "sailor_wage_per_day": [2, 1]}),
        ("err_price_mismatch", {"ship_type_id": "bad_px", "speed_cells_per_tick": [1, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [10, 1], "base_price": [100, 1], "reference_price": [200, 1]}),
        ("err_bad_role", {"ship_type_id": "bad_role", "speed_cells_per_tick": [1, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [10, 1], "ship_role": "submarine"}),
        ("err_bad_draft", {"ship_type_id": "bad_draft", "speed_cells_per_tick": [1, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [10, 1], "draft_class": "flying"}),
        ("err_cannons_bool", {"ship_type_id": "bad_bool", "speed_cells_per_tick": [1, 1], "cargo_capacity": [10, 1], "crew_wage_per_day": [10, 1], "cannons": True}),
    ]
    syn_out: list[dict[str, Any]] = []
    for name, raw_spec in synthetic_specs:
        try:
            st = ShipTypeSpec(**_decode_ship_type_kw(raw_spec))
            res: dict[str, Any] = {"ok": True, "ship_type": ship_type_json(st)}
        except Exception as exc:
            res = {"ok": False, "error": err_name(exc)}
        syn_out.append({"name": name, "spec": raw_spec, "result": res})

    return real_specs, {
        "sailor_wage_per_day": frac_pair(sailor_wage),
        "real_ship_types": real_out,
        "synthetic": syn_out,
    }


def _build_ship_cases(real_specs: dict[str, ShipTypeSpec]) -> list[dict[str, Any]]:
    first_st = sorted(real_specs.values(), key=lambda s: s.ship_type_id)[0]
    frac_hull_st = ShipTypeSpec(
        ship_type_id="frac_hull_probe",
        speed_cells_per_tick=Fraction(1),
        cargo_capacity=Fraction(50),
        crew_wage_per_day=Fraction(4),
        min_crew=2,
        max_hull=Fraction(1, 3),
    )
    cases_in: list[tuple[str, ShipTypeSpec, dict[str, Any]]] = [
        ("default_crew_and_hull", first_st, {"ship_id": "s_ok_1", "crew_count": None, "hull_scale": 100, "current_hull_raw": None}),
        ("custom_crew_and_damaged", first_st, {"ship_id": "s_ok_2", "crew_count": first_st.max_crew, "hull_scale": 100, "current_hull_raw": 4321}),
        ("err_empty_id", first_st, {"ship_id": "", "crew_count": None, "hull_scale": 100, "current_hull_raw": None}),
        ("err_neg_crew", first_st, {"ship_id": "s_bad_1", "crew_count": -1, "hull_scale": 100, "current_hull_raw": None}),
        ("err_over_max_crew", first_st, {"ship_id": "s_bad_2", "crew_count": first_st.max_crew + 1, "hull_scale": 100, "current_hull_raw": None}),
        ("err_hull_scale_zero", first_st, {"ship_id": "s_bad_3", "crew_count": None, "hull_scale": 0, "current_hull_raw": None}),
        ("err_non_int_max_hull", frac_hull_st, {"ship_id": "s_bad_4", "crew_count": None, "hull_scale": 100, "current_hull_raw": None}),
        ("err_hull_out_of_bounds", first_st, {"ship_id": "s_bad_5", "crew_count": None, "hull_scale": 100, "current_hull_raw": 999999}),
    ]
    out: list[dict[str, Any]] = []
    for name, st, params in cases_in:
        try:
            sh = Ship(
                ship_id=params["ship_id"],
                ship_type=st,
                crew_count=params["crew_count"],
                hull_scale=params["hull_scale"],
                current_hull_raw=params["current_hull_raw"],
            )
            res: dict[str, Any] = {"ok": True, "ship": ship_json(sh)}
        except Exception as exc:
            res = {"ok": False, "error": err_name(exc)}
        out.append({"name": name, "ship_type": ship_type_json(st), "params": params, "result": res})
    return out


def _build_cargo_hold_cases() -> dict[str, Any]:
    ch = CargoHold(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    per_good_spaces = {"rice": Fraction(1, 2), "silk": Fraction(2, 3), "tea": Fraction(3, 5)}
    default_space = Fraction(1, 1)
    ops: list[dict[str, Any]] = []

    def snap() -> dict[str, Any]:
        return {
            "goods": list(ch.list_goods()),
            "active_goods": list(ch.list_active_goods()),
            "has_active": ch.has_active_cargo(),
            "total_ex_tax_raw": ch.total_ex_tax_inventory_value_raw(),
            "used_space": frac_pair(ch.used_cargo_space(per_good_spaces=per_good_spaces, default_space=default_space)),
            "slots": {
                gid: [ch.quantity_of(gid).raw, ch.total_cost_of(gid).raw, ch.ex_tax_cost_raw_of(gid)]
                for gid in ch.list_goods()
            },
            "lot_ages": {
                gid: [age.hops_held, age.first_loaded_tick]
                for gid in ch.list_goods()
                if (age := ch.lot_age_of(gid)) is not None
            },
        }

    def run_op(op: dict[str, Any]) -> None:
        kind = op["op"]
        try:
            if kind == "deposit_money":
                ch.deposit_with_total_cost(
                    op["good_id"],
                    Quantity(raw=op["qty_raw"], scale=QTY_SCALE),
                    Money(raw=op["cost_raw"], scale=MONEY_SCALE),
                    loaded_tick=op["loaded_tick"],
                    source_lot_age=(
                        CargoLotAge(hops_held=op["lot_age"][0], first_loaded_tick=op["lot_age"][1])
                        if op["lot_age"] is not None
                        else None
                    ),
                    ex_tax_cost_raw=op["ex_tax_raw"],
                )
                res: dict[str, Any] = {"ok": True}
            elif kind == "deposit_frac":
                ch.deposit_with_total_cost(
                    op["good_id"],
                    Quantity(raw=op["qty_raw"], scale=QTY_SCALE),
                    Fraction(op["cost_frac"][0], op["cost_frac"][1]),
                    loaded_tick=op["loaded_tick"],
                    ex_tax_cost_raw=op["ex_tax_raw"],
                )
                res = {"ok": True}
            elif kind == "withdraw":
                c, ex = ch.withdraw_with_ex_tax(
                    op["good_id"],
                    Quantity(raw=op["qty_raw"], scale=QTY_SCALE),
                )
                res = {"ok": True, "cost_raw": c.raw, "ex_tax_raw": ex}
            elif kind == "inc_hops":
                ch.increment_all_hops()
                res = {"ok": True}
            else:
                raise AssertionError(kind)
        except Exception as exc:
            res = {"ok": False, "error": err_name(exc)}
        ops.append({**op, "result": res, "snapshot": snap()})

    run_op({"op": "deposit_money", "good_id": "rice", "qty_raw": 10_000, "cost_raw": 10_200, "loaded_tick": 5, "lot_age": None, "ex_tax_raw": 10_000})
    run_op({"op": "inc_hops"})
    run_op({"op": "deposit_money", "good_id": "rice", "qty_raw": 5_000, "cost_raw": 6_120, "loaded_tick": 12, "lot_age": [2, 3], "ex_tax_raw": 6_000})
    run_op({"op": "deposit_frac", "good_id": "silk", "qty_raw": 3_000, "cost_frac": [100, 3], "loaded_tick": 7, "ex_tax_raw": None})
    run_op({"op": "deposit_money", "good_id": "tea", "qty_raw": 1_500, "cost_raw": 4_500, "loaded_tick": 8, "lot_age": None, "ex_tax_raw": 4_400})
    run_op({"op": "withdraw", "good_id": "rice", "qty_raw": 4_000})
    run_op({"op": "withdraw", "good_id": "rice", "qty_raw": 11_000})
    run_op({"op": "withdraw", "good_id": "tea", "qty_raw": 0})
    run_op({"op": "withdraw", "good_id": "silk", "qty_raw": 9_999})
    run_op({"op": "deposit_money", "good_id": "rice", "qty_raw": 0, "cost_raw": 100, "loaded_tick": 1, "lot_age": None, "ex_tax_raw": None})

    return {
        "qty_scale": QTY_SCALE,
        "money_scale": MONEY_SCALE,
        "per_good_spaces": {k: frac_pair(v) for k, v in per_good_spaces.items()},
        "default_space": frac_pair(default_space),
        "ops": ops,
    }


def _make_pricing_model() -> FiveBandPriceModel:
    rules, goods_list = load_pricing_inputs()
    goods_by_id: dict[str, dict[str, Any]] = {g["good_id"]: g for g in goods_list}
    return FiveBandPriceModel({g: profile_for(goods_by_id[g], rules) for g in GOODS})


def _make_chart() -> SeaChart:
    return SeaChart(
        nodes=(
            SeaNode("port_deep", SeaNodeType.PORT),
            SeaNode("wp_hub", SeaNodeType.WAYPOINT),
            SeaNode("port_shallow", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_deep", "wp_hub", Fraction(6, 1), sea_condition_wear_mult=Fraction(1, 1)),
            *SeaChart.bidirectional_lane("wp_hub", "port_shallow", Fraction(6, 1), sea_condition_wear_mult=Fraction(3, 2)),
        ),
    )


def _setup_world_base() -> tuple[
    SeaChart,
    Ledger,
    CityMarket,
    CityMarket,
    Warehouse,
    Warehouse,
    Warehouse,
    FleetRegistry,
    FakeFleetAccounting,
]:
    chart = _make_chart()
    ledger = Ledger(money_scale=MONEY_SCALE)
    for acct, init_raw in (
        (aid("city", "port_deep"), 5_000_000),
        (aid("city", "port_shallow"), 5_000_000),
        (aid("gov", "gov_world"), 0),
        (aid("dockyard", "port_deep"), 0),
        (aid("dockyard", "port_shallow"), 0),
        (aid("lighterage", "port_shallow"), 0),
        (aid("player", "p1"), 5_000_000),
        (aid("trader", "t1"), 5_000_000),
        (aid("trader", "t_poor"), 10_000),
    ):
        ledger.register_account(acct, Money(raw=init_raw, scale=MONEY_SCALE))

    wh_deep = Warehouse(WarehouseId(WarehouseOwnerType.CITY, "port_deep", "port_deep"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_shallow = Warehouse(WarehouseId(WarehouseOwnerType.CITY, "port_shallow", "port_shallow"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_p1_deep = Warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "port_deep", "p1"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    for gid, qty_w, px_w in (("rice", 600, 10), ("salt", 200, 12), ("tea", 150, 40), ("silk", 80, 60), ("cannons", 50, 200)):
        wh_deep.initialize_cold_start(gid, Quantity.from_whole(qty_w, QTY_SCALE), Money.from_whole(px_w, MONEY_SCALE))
    for gid, qty_w, px_w in (("rice", 30, 10), ("salt", 10, 12), ("tea", 5, 40)):
        wh_shallow.initialize_cold_start(gid, Quantity.from_whole(qty_w, QTY_SCALE), Money.from_whole(px_w, MONEY_SCALE))

    model = _make_pricing_model()
    cons = DailyConsumptionSnapshot.from_mapping(DEFAULT_CONSUMPTION)
    fake_acct = FakeFleetAccounting()
    mkt_deep = CityMarket(
        city_id="port_deep",
        city_account=aid("city", "port_deep"),
        gov_account=aid("gov", "gov_world"),
        city_warehouse=wh_deep,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=Fraction(2, 100),
        daily_consumption=cons,
        specialty_goods=frozenset(SPECIALTY),
    )
    mkt_deep.set_accounting_engine(cast(AccountingEngine, fake_acct))
    mkt_shallow = CityMarket(
        city_id="port_shallow",
        city_account=aid("city", "port_shallow"),
        gov_account=aid("gov", "gov_world"),
        city_warehouse=wh_shallow,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=Fraction(2, 100),
        daily_consumption=cons,
        specialty_goods=frozenset(),
    )
    mkt_shallow.set_accounting_engine(cast(AccountingEngine, fake_acct))
    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    reg.set_accounting_engine(cast(AccountingEngine, fake_acct))
    return chart, ledger, mkt_deep, mkt_shallow, wh_deep, wh_shallow, wh_p1_deep, reg, fake_acct


def _build_scenario_market_and_all_8_ships(real_specs: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    chart, ledger, mkt_deep, mkt_shallow, _, _, wh_p1_deep, reg, fake_acct = _setup_world_base()
    sorted_ids = sorted(real_specs.keys())
    p_ships_1 = tuple(Ship(f"sh_all_{i}", real_specs[st_id]) for i, st_id in enumerate(sorted_ids[:4]))
    p_ships_2 = tuple(Ship(f"sh_all_{i+4}", real_specs[st_id]) for i, st_id in enumerate(sorted_ids[4:]))
    fl_p1 = reg.create_fleet("fl_p1", owner_account=aid("player", "p1"), port_id="port_deep", ships=p_ships_1, sea_chart=chart, arrived_tick=2, home_port_id="port_deep")
    reg.create_fleet("fl_p2", owner_account=aid("player", "p1"), port_id="port_deep", ships=p_ships_2, sea_chart=chart, arrived_tick=1, home_port_id="port_deep")
    fl_t1 = reg.create_fleet("fl_t1", owner_account=aid("trader", "t1"), port_id="port_deep", ships=(Ship("sh_tr_1", real_specs[sorted_ids[0]]),), sea_chart=chart, arrived_tick=1)

    spaces = {"rice": Fraction(1, 2), "silk": Fraction(2, 1)}
    def_space = Fraction(1, 1)
    ops_out: list[dict[str, Any]] = []

    rcpt_buy = fleet_buy_from_market(
        fleet=fl_p1, market=mkt_deep, round_index=1, current_tick=2, good_id="rice",
        quantity=Quantity.from_whole(40, QTY_SCALE), per_good_spaces=spaces, default_good_cargo_space=def_space,
    )
    ops_out.append({
        "op": "buy", "fleet_id": "fl_p1", "port_id": "port_deep", "round": 1, "tick": 2,
        "good_id": "rice", "qty_raw": 40_000,
        "result": {"ok": True, "trade_amount_raw": rcpt_buy.quote.trade_amount.raw, "tax_amount_raw": rcpt_buy.quote.tax_amount.raw, "accounting_events": fake_acct.pop_market_events(1, "port_deep", "rice", 40_000)},
    })

    too_much_qty = Quantity(raw=(int(fl_p1.total_cargo_capacity) + 10) * QTY_SCALE, scale=QTY_SCALE)
    try:
        fleet_buy_from_market(
            fleet=fl_p1, market=mkt_deep, round_index=1, current_tick=2, good_id="silk",
            quantity=too_much_qty, per_good_spaces=spaces, default_good_cargo_space=def_space,
        )
        raise AssertionError("expected overload")
    except Exception as exc:
        ops_out.append({
            "op": "buy", "fleet_id": "fl_p1", "port_id": "port_deep", "round": 1, "tick": 2,
            "good_id": "silk", "qty_raw": too_much_qty.raw,
            "result": {"ok": False, "error": err_name(exc), "accounting_events": fake_acct.pop_events()},
        })

    moved_out = transfer_fleet_to_warehouse(fleet=fl_p1, warehouse=wh_p1_deep, good_id="rice", quantity=Quantity.from_whole(15, QTY_SCALE))
    moved_back = transfer_warehouse_to_fleet(fleet=fl_p1, warehouse=wh_p1_deep, current_tick=3, good_id="rice", quantity=Quantity.from_whole(5, QTY_SCALE), per_good_spaces=spaces, default_good_cargo_space=def_space)
    ops_out.append({
        "op": "wh_roundtrip", "fleet_id": "fl_p1", "good_id": "rice",
        "to_wh_qty_raw": 15_000, "to_fl_qty_raw": 5_000, "tick": 3,
        "result": {
            "ok": True, "moved_out_raw": moved_out.raw, "moved_back_raw": moved_back.raw,
            "wh_slot": [wh_p1_deep.quantity_of("rice").raw, wh_p1_deep.total_cost_of("rice").raw, wh_p1_deep.accounting_cost_raw_of("rice")],
        },
    })

    try:
        transfer_fleet_to_warehouse(fleet=fl_t1, warehouse=wh_p1_deep, good_id="rice", quantity=Quantity.from_whole(1, QTY_SCALE))
        raise AssertionError("expected ownership error")
    except Exception as exc:
        ops_out.append({"op": "wh_ownership_err", "fleet_id": "fl_t1", "result": {"ok": False, "error": err_name(exc)}})

    reg.depart_fleet(fleet_id="fl_p1", destination_port_id="port_shallow", sea_chart=chart, current_tick=10, port_min_stay_ticks=PORT_MIN_STAY_TICKS, min_voyage_ticks=MIN_VOYAGE_TICKS)
    tick = 10
    while fl_p1.status.value == "sailing":
        tick += 1
        fl_p1.advance_voyage_tick(current_tick=tick, min_voyage_ticks=MIN_VOYAGE_TICKS)
    rcpt_sell = fleet_sell_to_market(fleet=fl_p1, market=mkt_shallow, round_index=2, good_id="rice", quantity=Quantity.from_whole(10, QTY_SCALE))
    ops_out.append({
        "op": "sail_and_sell", "fleet_id": "fl_p1", "depart_tick": 10, "arrive_tick": tick, "round": 2,
        "good_id": "rice", "qty_raw": 10_000,
        "result": {
            "ok": True,
            "trade_amount_raw": rcpt_sell.quote.trade_amount.raw,
            "seller_accounting_cogs_raw": rcpt_sell.seller_accounting_cogs_raw,
            "accounting_events": fake_acct.pop_market_events(2, "port_shallow", "rice", 10_000),
        },
    })

    return {
        "name": "market_warehouse_and_all_8_ships",
        "initial_fleets": [
            {"fleet_id": "fl_p1", "owner": ["player", "p1"], "port_id": "port_deep", "arrived_tick": 2, "home_port_id": "port_deep", "ship_type_ids": sorted_ids[:4], "ship_ids": [f"sh_all_{i}" for i in range(4)]},
            {"fleet_id": "fl_p2", "owner": ["player", "p1"], "port_id": "port_deep", "arrived_tick": 1, "home_port_id": "port_deep", "ship_type_ids": sorted_ids[4:], "ship_ids": [f"sh_all_{i+4}" for i in range(4)]},
            {"fleet_id": "fl_t1", "owner": ["trader", "t1"], "port_id": "port_deep", "arrived_tick": 1, "home_port_id": None, "ship_type_ids": [sorted_ids[0]], "ship_ids": ["sh_tr_1"]},
        ],
        "per_good_spaces": {k: frac_pair(v) for k, v in spaces.items()},
        "default_space": frac_pair(def_space),
        "ops": ops_out,
        "final_fleet_ids": list(reg.list_fleet_ids()),
        "final_ship_crews": reg.snapshot_ship_crews(),
        "docked_deep": [f.fleet_id for f in reg.docked_fleets_at_port("port_deep")],
        "docked_shallow": [f.fleet_id for f in reg.docked_fleets_at_port("port_shallow")],
        "final_fleets": [fleet_snapshot(f) for f in reg.list_fleets()],
        "ledger_balances": {f"{a.account_type.value}:{a.entity_id}": ledger.balance_of(a).raw for a in ledger.list_accounts()},
    }


def _build_scenario_merge_split_add_ship(real_specs: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    chart, _, mkt_deep, _, _, _, _, reg, fake_acct = _setup_world_base()
    sorted_ids = sorted(real_specs.keys())
    shallow_st = next(real_specs[sid] for sid in sorted_ids if not real_specs[sid].is_deep_draft)
    deep_st = next(real_specs[sid] for sid in sorted_ids if real_specs[sid].is_deep_draft)

    f1 = reg.create_fleet("fl_a", owner_account=aid("player", "p1"), port_id="port_deep", ships=(Ship("sa_1", shallow_st),), sea_chart=chart, arrived_tick=10, home_port_id="port_deep")
    f2 = reg.create_fleet("fl_b", owner_account=aid("player", "p1"), port_id="port_deep", ships=(Ship("sb_1", deep_st),), sea_chart=chart, arrived_tick=12, home_port_id="port_deep")
    f1.set_dock_timing_state(arrived_tick=10, repair_complete_tick=15, min_depart_tick_floor=18)
    f2.set_dock_timing_state(arrived_tick=12, repair_complete_tick=20, min_depart_tick_floor=25)

    def_sp = Fraction(1, 1)
    fleet_buy_from_market(fleet=f1, market=mkt_deep, round_index=1, current_tick=10, good_id="rice", quantity=Quantity.from_whole(30, QTY_SCALE), default_good_cargo_space=def_sp)
    f1.cargo_hold.increment_all_hops()
    fleet_buy_from_market(fleet=f2, market=mkt_deep, round_index=1, current_tick=12, good_id="rice", quantity=Quantity.from_whole(40, QTY_SCALE), default_good_cargo_space=def_sp)
    fake_acct.pop_events()

    ops_out: list[dict[str, Any]] = []

    try:
        reg.merge_fleets(target_fleet_id="fl_a", source_fleet_id="fl_b", current_tick=19, port_min_stay_ticks=PORT_MIN_STAY_TICKS)
        raise AssertionError("expected FleetRepairInProgressError")
    except Exception as exc:
        ops_out.append({"op": "merge_repairing", "tick": 19, "result": {"ok": False, "error": err_name(exc)}})

    merged = reg.merge_fleets(target_fleet_id="fl_a", source_fleet_id="fl_b", current_tick=20, port_min_stay_ticks=PORT_MIN_STAY_TICKS)
    ops_out.append({
        "op": "merge_ok", "tick": 20,
        "result": {"ok": True, "accounting_events": fake_acct.pop_events(), "fleet": fleet_snapshot(merged)},
    })

    # 以動態佔艙係數確保保留船倉容不足（70 單位米 × rice_mult > shallow_st.cargo_capacity）
    rice_over_mult = Fraction(int(shallow_st.cargo_capacity) // 70 + 1, 1)
    bad_spaces = {"rice": rice_over_mult}
    try:
        reg.split_fleet(
            source_fleet_id="fl_a", new_fleet_id="fl_split", moved_ship_ids=("sb_1",),
            cargo_transfers={"rice": Quantity(raw=0, scale=QTY_SCALE)},
            per_good_spaces=bad_spaces,
            default_good_cargo_space=def_sp, current_tick=21,
        )
        raise AssertionError("expected CargoCapacityExceededError")
    except Exception as exc:
        ops_out.append({
            "op": "split_bad_cap",
            "rice_space": frac_pair(rice_over_mult),
            "move_qty_raw": 0,
            "result": {"ok": False, "error": err_name(exc), "source_qty_raw": merged.cargo_hold.quantity_of("rice").raw},
        })

    kept, spawned = reg.split_fleet(
        source_fleet_id="fl_a", new_fleet_id="fl_split", moved_ship_ids=("sb_1",),
        cargo_transfers={"rice": Quantity.from_whole(25, QTY_SCALE)},
        default_good_cargo_space=def_sp, current_tick=21,
    )
    ops_out.append({
        "op": "split_ok", "tick": 21, "move_qty_raw": 25_000,
        "result": {
            "ok": True,
            "accounting_events": fake_acct.pop_events(),
            "kept": fleet_snapshot(kept),
            "spawned": fleet_snapshot(spawned),
        },
    })

    added_ship = Ship("sc_new", deep_st)
    reg.add_ship_to_fleet("fl_a", added_ship)
    ops_out.append({
        "op": "add_ship_ok", "fleet_id": "fl_a", "ship_id": "sc_new", "ship_type_id": deep_st.ship_type_id,
        "result": {"ok": True, "accounting_events": fake_acct.pop_events(), "fleet": fleet_snapshot(kept)},
    })

    try:
        reg.add_ship_to_fleet("fl_split", Ship("sc_new", shallow_st))
        raise AssertionError("expected duplicate ship_id error")
    except Exception as exc:
        ops_out.append({"op": "add_ship_dup", "fleet_id": "fl_split", "ship_id": "sc_new", "result": {"ok": False, "error": err_name(exc)}})

    return {
        "name": "merge_split_cooldown_and_add_ship",
        "shallow_type_id": shallow_st.ship_type_id,
        "deep_type_id": deep_st.ship_type_id,
        "ops": ops_out,
        "final_fleet_ids": list(reg.list_fleet_ids()),
    }


def _build_scenario_m3a_integration(real_specs: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    chart, ledger, _, _, _, _, _, reg, fake_acct = _setup_world_base()
    sorted_ids = sorted(real_specs.keys())
    deep_st = next(real_specs[sid] for sid in sorted_ids if real_specs[sid].is_deep_draft)
    shallow_st = next(real_specs[sid] for sid in sorted_ids if not real_specs[sid].is_deep_draft)

    hull_cfg_raw = hull_cfg_dict(
        enabled=True,
        red_zone_mandatory_ratio=[1, 5],
        yellow_zone_upper_ratio=[3, 5],
        yellow_min_speed_ratio=[1, 2],
        routine_repair_threshold_ratio=[7, 10],
        routine_repair_target_ratio=[1, 1],
        emergency_repair_target_ratio=[2, 5],
        routine_repair_working_capital_per_fleet_ship=[2500, 1],
    )
    hull_cfg = hull_build_cfg(hull_cfg_raw)
    shipyards_raw = {
        "port_deep": sy_dict("port_deep", owner=["dockyard", "port_deep"], city=["city", "port_deep"], gov=["gov", "gov_world"]),
        "port_shallow": sy_dict("port_shallow", owner=["dockyard", "port_shallow"], city=["city", "port_shallow"], gov=["gov", "gov_world"]),
    }
    shipyards = {pid: build_sy(spec) for pid, spec in shipyards_raw.items()}
    repair_mgr = HullRepairManager(config=hull_cfg, shipyards_by_port=shipyards, ticks_per_day=TICKS_PER_DAY, money_scale=MONEY_SCALE)
    repair_mgr.set_accounting_engine(cast(AccountingEngine, fake_acct))

    lt_cfg_raw = lt_cfg_dict(enabled=True, extra=8, fee=[1, 4], shares=([1, 1], [0, 1], [0, 1], [0, 1]))
    lt_ports_raw = {
        "port_deep": lt_spec_dict("port_deep", "deep", owner=["lighterage", "port_shallow"], city=["city", "port_deep"], gov=["gov", "gov_world"]),
        "port_shallow": lt_spec_dict("port_shallow", "shallow", owner=["lighterage", "port_shallow"], city=["city", "port_shallow"], gov=["gov", "gov_world"]),
    }
    lt_mgr = HarborLighterageManager(
        config=lt_build_cfg(lt_cfg_raw),
        ports={pid: lt_build_spec(sp) for pid, sp in lt_ports_raw.items()},
        money_scale=MONEY_SCALE,
    )

    s_deep = Ship("sh_m3a_1", deep_st, hull_scale=HULL_SCALE)
    red_hull_raw = s_deep.max_hull_raw // 5
    fl = reg.create_fleet(
        "fl_m3a", owner_account=aid("trader", "t1"), port_id="port_deep",
        ships=(Ship("sh_m3a_1", deep_st, hull_scale=HULL_SCALE, current_hull_raw=red_hull_raw),),
        sea_chart=chart, arrived_tick=0,
    )
    steps: list[dict[str, Any]] = []

    try:
        reg.depart_fleet(fleet_id="fl_m3a", destination_port_id="port_shallow", sea_chart=chart, current_tick=10, port_min_stay_ticks=PORT_MIN_STAY_TICKS, min_voyage_ticks=MIN_VOYAGE_TICKS, hull_config=hull_cfg)
        raise AssertionError("expected FleetHullTooDamagedError")
    except Exception as exc:
        steps.append({"step": "depart_red_blocked", "tick": 10, "error": err_name(exc)})

    rc_rep1 = repair_mgr.try_auto_repair_fleet(fl, "port_deep", ledger=ledger, round_index=1, current_tick=10, port_min_stay_ticks=PORT_MIN_STAY_TICKS, allow_negative_buy=False)
    steps.append({
        "step": "auto_repair_deep", "tick": 10, "round": 1,
        "repair_complete_tick": fl.repair_complete_tick,
        "net_paid_cost": rc_rep1.net_paid_cost.raw if rc_rep1 is not None else 0,
        "accounting_events": fake_acct.pop_events(),
        "fleet": fleet_snapshot(fl, hull_cfg),
    })

    try:
        reg.depart_fleet(fleet_id="fl_m3a", destination_port_id="port_shallow", sea_chart=chart, current_tick=12, port_min_stay_ticks=PORT_MIN_STAY_TICKS, min_voyage_ticks=MIN_VOYAGE_TICKS, hull_config=hull_cfg)
        raise AssertionError("expected FleetRepairInProgressError")
    except Exception as exc:
        steps.append({"step": "depart_repairing_blocked", "tick": 12, "error": err_name(exc)})

    depart_t = fl.earliest_departure_tick(PORT_MIN_STAY_TICKS)
    reg.depart_fleet(fleet_id="fl_m3a", destination_port_id="port_shallow", sea_chart=chart, current_tick=depart_t, port_min_stay_ticks=PORT_MIN_STAY_TICKS, min_voyage_ticks=MIN_VOYAGE_TICKS, hull_config=hull_cfg)
    voy_ref = fl.voyage
    assert voy_ref is not None
    t = depart_t
    while fl.status.value == "sailing":
        t += 1
        fl.advance_voyage_tick(current_tick=t, min_voyage_ticks=MIN_VOYAGE_TICKS)
    before_wear_raw = s_deep.max_hull_raw
    repair_mgr.apply_arrival_wear(fl, voy_ref, current_tick=t)
    wear_applied = any(s.effective_hull_raw < before_wear_raw for s in fl.ships)
    lt_rc = lt_mgr.apply_arrival_lighterage(fl, "port_shallow", ledger=ledger, round_index=2, current_tick=t, port_min_stay_ticks=PORT_MIN_STAY_TICKS, accounting_engine=cast(AccountingEngine, fake_acct))
    steps.append({
        "step": "arrive_wear_and_lighterage", "depart_tick": depart_t, "arrive_tick": t, "round": 2,
        "wear_applied": wear_applied,
        "lighterage_fee_raw": lt_rc.fee_paid.raw if lt_rc is not None else 0,
        "accounting_events": fake_acct.pop_events(),
        "fleet": fleet_snapshot(fl, hull_cfg),
    })

    try:
        reg.depart_fleet(fleet_id="fl_m3a", destination_port_id="port_deep", sea_chart=chart, current_tick=t + PORT_MIN_STAY_TICKS, port_min_stay_ticks=PORT_MIN_STAY_TICKS, min_voyage_ticks=MIN_VOYAGE_TICKS, hull_config=hull_cfg)
        raise AssertionError("expected PortStayNotMetError")
    except Exception as exc:
        steps.append({"step": "depart_lighterage_stay_blocked", "tick": t + PORT_MIN_STAY_TICKS, "error": err_name(exc)})

    yellow_hull_raw = (s_deep.max_hull_raw * 2) // 5
    fl.update_ships_hull({"sh_m3a_1": yellow_hull_raw})
    spd_yellow = fl.effective_speed_cells_per_tick(hull_cfg)
    reg.add_ship_to_fleet("fl_m3a", Ship("sh_m3a_2", shallow_st, hull_scale=HULL_SCALE))
    steps.append({
        "step": "yellow_cache_and_add_ship",
        "shallow_type_id": shallow_st.ship_type_id,
        "yellow_hull_raw": yellow_hull_raw,
        "speed_after_yellow": frac_pair(spd_yellow),
        "fleet_after_add": fleet_snapshot(fl, hull_cfg),
    })

    return {
        "name": "m3a_lighterage_hull_repair_and_cache",
        "deep_type_id": deep_st.ship_type_id,
        "shallow_type_id": shallow_st.ship_type_id,
        "hull_cfg": hull_cfg_raw,
        "shipyards": shipyards_raw,
        "lt_cfg": lt_cfg_raw,
        "lt_ports": lt_ports_raw,
        "steps": steps,
    }


def _build_global_conservation_cases(real_specs: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    chart, _, mkt_deep, _, wh_deep, wh_shallow, wh_p1_deep, reg, _ = _setup_world_base()
    shallow_st = next(st for st in sorted(real_specs.values(), key=lambda s: s.ship_type_id) if not st.is_deep_draft)
    fl = reg.create_fleet("fl_cons", owner_account=aid("player", "p1"), port_id="port_deep", ships=(Ship("sc_1", shallow_st),), sea_chart=chart)
    all_wh = (wh_deep, wh_shallow, wh_p1_deep)

    before = snapshot_global_goods(warehouses=all_wh, fleets=reg.list_fleets(), qty_scale=QTY_SCALE)
    fleet_buy_from_market(fleet=fl, market=mkt_deep, round_index=1, current_tick=0, good_id="rice", quantity=Quantity.from_whole(30, QTY_SCALE), default_good_cargo_space=Fraction(1))
    reg.depart_fleet(fleet_id="fl_cons", destination_port_id="port_shallow", sea_chart=chart, current_tick=0, port_min_stay_ticks=0, min_voyage_ticks=MIN_VOYAGE_TICKS)
    fl.advance_voyage_tick(current_tick=1, min_voyage_ticks=MIN_VOYAGE_TICKS)
    mid_sea = snapshot_global_goods(warehouses=all_wh, fleets=reg.list_fleets(), qty_scale=QTY_SCALE)
    rep_mid = verify_global_goods_conservation(before_totals=before, after_totals=mid_sea, qty_scale=QTY_SCALE)

    wh_deep.deposit_with_total_cost("rice", Quantity(raw=5_000, scale=QTY_SCALE), Money(raw=5_000, scale=MONEY_SCALE))
    wh_deep.withdraw_with_accounting("salt", Quantity(raw=2_000, scale=QTY_SCALE))
    wh_deep.withdraw_with_accounting("tea", Quantity(raw=1_000, scale=QTY_SCALE))
    wh_deep.withdraw_with_accounting("cannons", Quantity(raw=3_000, scale=QTY_SCALE))
    after = snapshot_global_goods(warehouses=all_wh, fleets=reg.list_fleets(), qty_scale=QTY_SCALE)

    produced = {"rice": Quantity(raw=5_000, scale=QTY_SCALE)}
    res_cons = {"salt": Quantity(raw=2_000, scale=QTY_SCALE)}
    ws_cons = {"tea": Quantity(raw=1_000, scale=QTY_SCALE)}
    const_cons = {"cannons": Quantity(raw=1_000, scale=QTY_SCALE)}
    ship_cons = {"cannons": Quantity(raw=2_000, scale=QTY_SCALE)}
    rep_end = verify_global_goods_conservation(
        before_totals=before, after_totals=after, qty_scale=QTY_SCALE,
        produced=produced, resident_consumed=res_cons, workshop_consumed=ws_cons,
        construction_consumed=const_cons, shipbuilding_consumed=ship_cons,
    )

    tampered = dict(after)
    tampered["rice"] = Quantity(raw=tampered["rice"].raw - 1, scale=QTY_SCALE)
    try:
        verify_global_goods_conservation(
            before_totals=before, after_totals=tampered, qty_scale=QTY_SCALE,
            produced=produced, resident_consumed=res_cons, workshop_consumed=ws_cons,
            construction_consumed=const_cons, shipbuilding_consumed=ship_cons,
        )
        raise AssertionError("expected GlobalGoodsConservationError")
    except Exception as exc:
        tamper_err = err_name(exc)

    return {
        "qty_scale": QTY_SCALE,
        "shallow_type_id": shallow_st.ship_type_id,
        "before_totals": {k: v.raw for k, v in before.items()},
        "mid_sea_totals": {k: v.raw for k, v in mid_sea.items()},
        "mid_records": [{"good_id": r.good_id, "before_total_raw": r.before_total.raw, "expected_after_raw": r.expected_after.raw, "actual_after_raw": r.actual_after.raw, "imbalance_raw": r.imbalance.raw} for r in rep_mid.records],
        "after_totals": {k: v.raw for k, v in after.items()},
        "deltas": {
            "produced": {k: v.raw for k, v in produced.items()},
            "resident_consumed": {k: v.raw for k, v in res_cons.items()},
            "workshop_consumed": {k: v.raw for k, v in ws_cons.items()},
            "construction_consumed": {k: v.raw for k, v in const_cons.items()},
            "shipbuilding_consumed": {k: v.raw for k, v in ship_cons.items()},
        },
        "end_records": [
            {
                "good_id": r.good_id,
                "before_total_raw": r.before_total.raw,
                "produced_raw": r.produced.raw,
                "resident_consumed_raw": r.resident_consumed.raw,
                "workshop_consumed_raw": r.workshop_consumed.raw,
                "construction_consumed_raw": r.construction_consumed.raw,
                "shipbuilding_consumed_raw": r.shipbuilding_consumed.raw,
                "expected_after_raw": r.expected_after.raw,
                "actual_after_raw": r.actual_after.raw,
                "imbalance_raw": r.imbalance.raw,
            }
            for r in rep_end.records
        ],
        "tamper_error": tamper_err,
    }


def build() -> dict[str, Any]:
    real_specs, ship_type_cases = _build_ship_type_cases()
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "qty_scale": QTY_SCALE,
        "money_scale": MONEY_SCALE,
        "hull_scale": HULL_SCALE,
        "ticks_per_day": TICKS_PER_DAY,
        "min_voyage_ticks": MIN_VOYAGE_TICKS,
        "port_min_stay_ticks": PORT_MIN_STAY_TICKS,
        "ship_type_cases": ship_type_cases,
        "ship_cases": _build_ship_cases(real_specs),
        "cargo_hold_cases": _build_cargo_hold_cases(),
        "scenarios": [
            _build_scenario_market_and_all_8_ships(real_specs),
            _build_scenario_merge_split_add_ship(real_specs),
            _build_scenario_m3a_integration(real_specs),
        ],
        "global_conservation": _build_global_conservation_cases(real_specs),
    }
