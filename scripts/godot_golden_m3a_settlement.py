"""Godot 移植專項 M3A 黃金檔產生器：每日結算（settlement.py）。

以 Python 凍結核心為標準答案（Oracle），產出 godot/tests/golden/m3a_settlement.json（緊湊 JSON，零浮點）：
- demands_cases       compute_resident_class_demands / aggregate_resident_entitled_demands
- spec_error_cases    WorkshopSettlementSpec 與 HousingOccupancySpec 建構檢查
- scenarios           完整 run_daily_settlement（傳統模式、優先序、施工補料、四帳市場結算、
                      方案 A 地租空屋/封存/PASSIVE、同配方亂序扣帳、多回合混合與錯誤分支）

分數一律為 [分子字串, 分母字串]；金額／數量為 raw 整數；帳戶以 [類型字串, 實體 ID] 表示。
"""

from __future__ import annotations

import json
import sys
from fractions import Fraction
from pathlib import Path
from typing import Any

from scripts.godot_golden_m2 import err_name, frs
from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.settlement import (
    DailyLandRentChargeSpec,
    HousingOccupancySpec,
    InventoryConservationError,
    ResidentClass,
    SettlementReport,
    WorkshopSettlementSpec,
    aggregate_resident_entitled_demands,
    compute_resident_class_demands,
    run_daily_settlement,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m3a_settlement.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
QTY_SCALE = 1000
MONEY_SCALE = 100


def aid(t: str, e: str) -> AccountId:
    return AccountId(AccountType(t), e)


def acct_pair(a: AccountId) -> list[str]:
    return [a.account_type.value, a.entity_id]


def wid(wt: str, cid: str, oid: str) -> WarehouseId:
    return WarehouseId(WarehouseOwnerType(wt), cid, oid)


def wh_row(w: WarehouseId) -> list[str]:
    return [w.owner_type.value, w.city_id, w.owner_id]


def frac_str_map(m: dict[str, Fraction]) -> dict[str, list[str]]:
    return {k: frs(v) for k, v in sorted(m.items())}


def _qty(raw: int, scale: int = QTY_SCALE) -> Quantity:
    return Quantity._from_trusted_raw(raw, scale)


def _money(raw: int, scale: int = MONEY_SCALE) -> Money:
    return Money._from_trusted_raw(raw, scale)


def _err(exc: BaseException) -> str:
    if isinstance(exc, InventoryConservationError):
        return "InventoryConservationError"
    return err_name(exc)


# ====================================================================== 靜態案件

def build_demands_cases() -> list[dict[str, Any]]:
    cases: list[tuple[str, dict[str, int], dict[str, dict[str, tuple[int, int]]], int]] = [
        (
            "odd_fractions_ceil",
            {"rich": 3, "elite": 7, "middle": 11, "poor": 0},
            {
                "rich": {"rice": (1, 3), "tea": (2, 7)},
                "elite": {"rice": (1, 6), "salt": (0, 1)},
                "middle": {"rice": (1, 10000), "cloth": (5, 13)},
                "poor": {"rice": (5, 1)},
            },
            QTY_SCALE,
        ),
        (
            "empty_all",
            {"rich": 0, "elite": 0, "middle": 0, "poor": 0},
            {},
            QTY_SCALE,
        ),
        (
            "neg_population",
            {"rich": -1, "elite": 0, "middle": 0, "poor": 0},
            {"rich": {"rice": (1, 1)}},
            QTY_SCALE,
        ),
        (
            "neg_per_capita",
            {"rich": 2, "elite": 0, "middle": 0, "poor": 0},
            {"rich": {"rice": (-1, 100)}},
            QTY_SCALE,
        ),
    ]
    out: list[dict[str, Any]] = []
    for name, pops, pc_raw, qs in cases:
        pops_py = {ResidentClass(k): v for k, v in pops.items()}
        pc_py = {
            ResidentClass(ck): {gk: Fraction(n, d) for gk, (n, d) in gm.items()}
            for ck, gm in pc_raw.items()
        }
        pc_json = {
            ck: {gk: [str(n), str(d)] for gk, (n, d) in gm.items()}
            for ck, gm in pc_raw.items()
        }
        res: dict[str, Any]
        try:
            dem = compute_resident_class_demands(
                populations=pops_py, per_capita_consumption=pc_py, qty_scale=qs
            )
            agg = aggregate_resident_entitled_demands(dem, qty_scale=qs)
            res = {
                "ok": True,
                "demands": {
                    c.value: {g: q.raw for g, q in sorted(gm.items())}
                    for c, gm in dem.items()
                },
                "aggregate": {g: q.raw for g, q in sorted(agg.items())},
            }
        except Exception as exc:  # noqa: BLE001
            res = {"error": _err(exc)}
        out.append({
            "name": name,
            "qty_scale": qs,
            "populations": pops,
            "per_capita": pc_json,
            "result": res,
        })
    return out


def build_spec_error_cases() -> dict[str, list[dict[str, Any]]]:
    base_ws: dict[str, Any] = {
        "workshop_id": "w1",
        "owner_account": ["city", "c1"],
        "warehouse_id": ["city", "c1", "c1"],
        "worker_class": "poor",
        "locked_workers": 2,
        "max_workers": 4,
        "is_mothballed": False,
        "output_good_id": "flour",
        "full_output_qty": 2000,
        "full_input_demands": [["rice", 1000]],
        "recipe_id": None,
        "tier": 1,
    }
    ws_variants: list[tuple[str, dict[str, Any]]] = [
        ("ok_default_recipe", {}),
        ("ok_explicit_recipe_lord", {
            "owner_account": ["city_lord", "l1"], "recipe_id": "fine_flour", "tier": 2,
        }),
        ("empty_workshop_id", {"workshop_id": ""}),
        ("ok_explicit_recipe_trader", {
            "owner_account": ["trader", "tr1"], "warehouse_id": ["trader", "c1", "tr1"], "recipe_id": "fine_flour", "tier": 2,
        }),
        ("bad_owner_gov", {"owner_account": ["gov", "g1"]}),
        ("rich_cannot_work", {"worker_class": "rich"}),
        ("max_workers_zero", {"max_workers": 0, "locked_workers": 0}),
        ("locked_negative", {"locked_workers": -1}),
        ("locked_over_max", {"locked_workers": 5}),
        ("full_output_zero", {"full_output_qty": 0}),
        ("tier_zero", {"tier": 0}),
    ]
    ws_out: list[dict[str, Any]] = []
    for name, delta in ws_variants:
        d = {**base_ws, **delta}
        res: dict[str, Any]
        try:
            sp = WorkshopSettlementSpec(
                workshop_id=d["workshop_id"],
                owner_account=aid(*d["owner_account"]),
                warehouse_id=wid(*d["warehouse_id"]),
                worker_class=ResidentClass(d["worker_class"]),
                locked_workers=d["locked_workers"],
                max_workers=d["max_workers"],
                is_mothballed=d["is_mothballed"],
                output_good_id=d["output_good_id"],
                full_output_qty=_qty(d["full_output_qty"]),
                full_input_demands=tuple((g, _qty(q)) for g, q in d["full_input_demands"]),
                recipe_id=d["recipe_id"],
                tier=d["tier"],
            )
            res = {"ok": True, "recipe_id": sp.recipe_id}
        except Exception as exc:  # noqa: BLE001
            res = {"error": _err(exc)}
        ws_out.append({"name": name, "spec": d, "result": res})

    h_variants: list[tuple[str, dict[str, Any]]] = [
        ("ok_player", {"owner_account": ["player", "p1"], "residents_by_class": [["poor", 5]]}),
        ("bad_owner_gov", {"owner_account": ["gov", "g1"], "residents_by_class": [["poor", 5]]}),
        ("negative_residents", {"owner_account": ["city", "c1"], "residents_by_class": [["elite", -1]]}),
    ]
    h_out: list[dict[str, Any]] = []
    for name, d in h_variants:
        res_h: dict[str, Any]
        try:
            HousingOccupancySpec(
                owner_account=aid(*d["owner_account"]),
                residents_by_class=tuple((ResidentClass(c), n) for c, n in d["residents_by_class"]),
            )
            res_h = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res_h = {"error": _err(exc)}
        h_out.append({"name": name, "spec": d, "result": res_h})

    return {"workshops": ws_out, "housing": h_out}


# ====================================================================== 報告／帳本／倉庫快照序列化

def report_json(rep: SettlementReport) -> dict[str, Any]:
    mc = rep.money_conservation
    return {
        "round_index": rep.round_index,
        "resident_records": [
            {
                "resident_class": r.resident_class.value,
                "good_id": r.good_id,
                "demanded": r.demanded.raw,
                "supplied": r.supplied.raw,
                "satisfied": r.satisfied,
                "payment": r.payment.raw,
                "accounting_cogs_raw": r.accounting_cogs_raw,
            }
            for r in rep.resident_records
        ],
        "workshop_records": [
            {
                "workshop_id": w.workshop_id,
                "output_good_id": w.output_good_id,
                "output_quantity": w.output_quantity.raw,
                "inputs_consumed": [[g, q.raw] for g, q in w.inputs_consumed],
                "material_cost": w.material_cost.raw,
                "wages_paid": w.wages_paid.raw,
                "locked_workers": w.locked_workers,
                "recipe_id": w.recipe_id,
                "owner_account": None if w.owner_account is None else acct_pair(w.owner_account),
                "max_workers": w.max_workers,
                "is_mothballed": w.is_mothballed,
                "tier": w.tier,
                "market_settled": w.market_settled,
                "market_output_revenue_raw": w.market_output_revenue_raw,
                "market_input_cost_raw": w.market_input_cost_raw,
                "city_warehouse_input_cogs_raw": w.city_warehouse_input_cogs_raw,
                "workshop_land_rent_raw": w.workshop_land_rent_raw,
                "capitalized_wages_raw": w.capitalized_wages_raw,
                "capitalized_land_rent_raw": w.capitalized_land_rent_raw,
            }
            for w in rep.workshop_records
        ],
        "rent_payments": [[acct_pair(a), m.raw] for a, m in rep.rent_payments],
        "money_conservation": {
            "round_index": mc.round_index,
            "wallet_net_sum_raw": mc.wallet_net_sum.raw,
            "mars_pool_net_raw": mc.mars_pool_net.raw,
            "imbalance_raw": mc.imbalance.raw,
            "entry_count": mc.entry_count,
            "per_account_deltas": [[a.account_type.value, a.entity_id, m.raw] for a, m in mc.per_account_deltas],
        },
        "inventory_conservation": [
            {
                "warehouse_id": wh_row(ic.warehouse_id),
                "good_id": ic.good_id,
                "start_stock": ic.start_stock.raw,
                "resident_used": ic.resident_used.raw,
                "workshop_inputs": ic.workshop_inputs.raw,
                "construction_used": ic.construction_used.raw,
                "new_output": ic.new_output.raw,
                "end_stock": ic.end_stock.raw,
            }
            for ic in rep.inventory_conservation
        ],
        "total_resident_payment_raw": rep.total_resident_payment_raw,
        "total_resident_accounting_cogs_raw": rep.total_resident_accounting_cogs_raw,
        "workshop_group_summaries": [
            {
                "owner_account": acct_pair(gs.owner_account),
                "recipe_id": gs.recipe_id,
                "output_good_id": gs.output_good_id,
                "workshop_days": gs.workshop_days,
                "producing_days": gs.producing_days,
                "output_qty_raw": gs.output_qty_raw,
                "material_cost_raw": gs.material_cost_raw,
                "wages_paid_raw": gs.wages_paid_raw,
                "locked_worker_days": gs.locked_worker_days,
                "max_worker_days": gs.max_worker_days,
                "inputs_consumed_raw": [[g, r] for g, r in gs.inputs_consumed_raw],
                "tier": gs.tier,
                "market_settled": gs.market_settled,
                "market_output_revenue_raw": gs.market_output_revenue_raw,
                "market_input_cost_raw": gs.market_input_cost_raw,
                "city_warehouse_input_cogs_raw": gs.city_warehouse_input_cogs_raw,
                "workshop_land_rent_raw": gs.workshop_land_rent_raw,
                "capitalized_wages_raw": gs.capitalized_wages_raw,
                "capitalized_land_rent_raw": gs.capitalized_land_rent_raw,
            }
            for gs in rep.workshop_group_summaries
        ],
        "land_rent_records": [
            {
                "owner_account": acct_pair(lr.owner_account),
                "recipient_account": acct_pair(lr.recipient_account),
                "housing_land_rent_raw": lr.housing_land_rent_raw,
                "workshop_land_rent_raw": lr.workshop_land_rent_raw,
                "housing_land_rent_by_zone_raw": [list(x) for x in lr.housing_land_rent_by_zone_raw],
                "workshop_land_rent_by_tier_raw": [list(x) for x in lr.workshop_land_rent_by_tier_raw],
            }
            for lr in rep.land_rent_records
        ],
        "housing_rent_by_owner_zone_raw": [
            [acct_pair(a), z, r, bc, bb]
            for a, z, r, bc, bb in rep.housing_rent_by_owner_zone_raw
        ],
    }


def world_snapshot(ledger: Ledger, whs: dict[WarehouseId, Warehouse]) -> dict[str, Any]:
    return {
        "accounts": [[a.account_type.value, a.entity_id, ledger.balance_of(a).raw] for a in ledger.list_accounts()],
        "entry_count": ledger.total_entry_count,
        "entries": [
            [
                e.entry_id,
                e.round_index,
                e.category.value,
                acct_pair(e.from_account),
                acct_pair(e.to_account),
                e.amount.raw,
                e.nature.value,
                e.memo,
            ]
            for e in ledger.entries
        ],
        "warehouses": [
            {
                "warehouse_id": wh_row(w_id),
                "slots": {g: list(whs[w_id].export_slot_raw_state(g)) for g in whs[w_id].list_goods()},
            }
            for w_id in sorted(whs.keys())
        ],
    }


# ====================================================================== 情境執行器

def make_ws_spec(d: dict[str, Any]) -> WorkshopSettlementSpec:
    return WorkshopSettlementSpec(
        workshop_id=d["workshop_id"],
        owner_account=aid(*d["owner_account"]),
        warehouse_id=wid(*d["warehouse_id"]),
        worker_class=ResidentClass(d["worker_class"]),
        locked_workers=d["locked_workers"],
        max_workers=d["max_workers"],
        is_mothballed=d["is_mothballed"],
        output_good_id=d["output_good_id"],
        full_output_qty=_qty(d["full_output_qty"]),
        full_input_demands=tuple((g, _qty(q)) for g, q in d["full_input_demands"]),
        recipe_id=None if d["recipe_id"] == "" else d["recipe_id"],
        tier=d["tier"],
    )


def make_h_spec(d: dict[str, Any]) -> HousingOccupancySpec:
    zones = tuple(
        (z[0], tuple((ResidentClass(c), n) for c, n in z[1]), z[2], z[3])
        for z in d.get("zone_residents_by_class", [])
    )
    return HousingOccupancySpec(
        owner_account=aid(*d["owner_account"]),
        residents_by_class=tuple((ResidentClass(c), n) for c, n in d["residents_by_class"]),
        zone_residents_by_class=zones,
    )


def make_lr_spec(d: dict[str, Any]) -> DailyLandRentChargeSpec:
    return DailyLandRentChargeSpec(
        owner_account=aid(*d["owner_account"]),
        recipient_account=aid(*d["recipient_account"]),
        housing_charges_by_zone=tuple(
            (z[0], _money(z[1]), z[2], z[3]) for z in d["housing_charges_by_zone"]
        ),
        workshop_charges_by_tier=tuple(
            (t[0], _money(t[1]), t[2]) for t in d["workshop_charges_by_tier"]
        ),
    )


def run_scenario(
    name: str,
    *,
    accounts: list[tuple[str, str, int]],
    city_account: tuple[str, str],
    city_warehouse: tuple[str, str, str],
    warehouses: list[tuple[str, str, str]],
    deposits: list[dict[str, Any]],
    rounds: list[dict[str, Any]],
) -> dict[str, Any]:
    ledger = Ledger(MONEY_SCALE)
    for t, e, init in accounts:
        ledger.register_account(aid(t, e), _money(init))
    wh_map: dict[WarehouseId, Warehouse] = {}
    for wt, cid, oid in warehouses:
        w = Warehouse(wid(wt, cid, oid), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh_map[w.warehouse_id] = w
    for dep in deposits:
        w = wh_map[wid(*dep["wh"])]
        acct_raw = dep["acct_raw"]
        w.deposit_with_total_cost(
            dep["good"],
            _qty(dep["qty_raw"]),
            _money(dep["cost_raw"]),
            accounting_cost_raw=None if acct_raw < 0 else acct_raw,
        )

    c_acct = aid(*city_account)
    c_wh = wh_map[wid(*city_warehouse)]
    recorded_rounds: list[dict[str, Any]] = []

    for rnd in rounds:
        cb_spec = rnd.get("construction_pull")
        cb = None
        if cb_spec is not None:
            def _make_cb(spec: dict[str, Any]) -> Any:
                def _cb(ws: dict[WarehouseId, Warehouse]) -> dict[WarehouseId, dict[str, Quantity]]:
                    out_pull: dict[WarehouseId, dict[str, Quantity]] = {}
                    for entry in spec.get("pulls", []):
                        target_wid = wid(*entry["wh"])
                        target_wh = ws[target_wid]
                        withdraw_raw = entry["withdraw_raw"]
                        report_raw = entry["report_raw"]
                        if withdraw_raw > 0:
                            target_wh.withdraw_with_accounting(entry["good"], _qty(withdraw_raw))
                        if entry.get("include_report", True):
                            rep_wid = wid(*entry.get("report_wh", entry["wh"]))
                            out_pull.setdefault(rep_wid, {})[entry["good"]] = _qty(report_raw)
                    return out_pull
                return _cb
            cb = _make_cb(cb_spec)

        pre = rnd.get("precomputed_class_demands")
        pre_py = None
        if pre is not None:
            pre_py = {
                ResidentClass(ck): {gk: _qty(qr) for gk, qr in gm.items()}
                for ck, gm in pre.items()
            }

        res: dict[str, Any]
        try:
            call_c_acct = aid(*rnd.get("override_city_account", city_account))
            call_c_wh = Warehouse(
                wid(*rnd["override_city_wh_new"]), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE
            ) if "override_city_wh_new" in rnd else c_wh
            rep = run_daily_settlement(
                round_index=rnd["round_index"],
                city_account=call_c_acct,
                city_warehouse=call_c_wh,
                warehouses=wh_map,
                ledger=ledger,
                locked_market_prices={g: Fraction(n, d) for g, (n, d) in rnd["prices"].items()},
                locked_populations={ResidentClass(k): v for k, v in rnd["populations"].items()},
                per_capita_consumption={
                    ResidentClass(ck): {gk: Fraction(n, d) for gk, (n, d) in gm.items()}
                    for ck, gm in rnd["per_capita"].items()
                },
                workshops=tuple(make_ws_spec(w) for w in rnd["workshops"]),
                housing_occupancies=tuple(make_h_spec(h) for h in rnd["housing"]),
                wages_by_class={ResidentClass(k): Fraction(n, d) for k, (n, d) in rnd["wages"].items()},
                rents_by_class={ResidentClass(k): Fraction(n, d) for k, (n, d) in rnd["rents"].items()},
                construction_pull_callback=cb,
                precomputed_class_demands=pre_py,
                land_rent_charges=tuple(make_lr_spec(lr) for lr in rnd.get("land_rent_charges", [])),
            )
            res = {"ok": True, "report": report_json(rep)}
        except Exception as exc:  # noqa: BLE001
            res = {"error": _err(exc)}

        rnd_in = {
            **rnd,
            "prices": {g: [str(n), str(d)] for g, (n, d) in rnd["prices"].items()},
            "per_capita": {
                ck: {gk: [str(n), str(d)] for gk, (n, d) in gm.items()}
                for ck, gm in rnd["per_capita"].items()
            },
            "wages": {k: [str(n), str(d)] for k, (n, d) in rnd["wages"].items()},
            "rents": {k: [str(n), str(d)] for k, (n, d) in rnd["rents"].items()},
        }
        recorded_rounds.append({
            "input": rnd_in,
            "result": res,
            "snapshot": world_snapshot(ledger, wh_map),
        })

    return {
        "name": name,
        "qty_scale": QTY_SCALE,
        "money_scale": MONEY_SCALE,
        "accounts": [list(a) for a in accounts],
        "city_account": list(city_account),
        "city_warehouse": list(city_warehouse),
        "warehouses": [list(w) for w in warehouses],
        "deposits": deposits,
        "rounds": recorded_rounds,
    }


# ====================================================================== 具體情境

def scenario_traditional_priority_and_construction() -> dict[str, Any]:
    accounts = [("city", "c1", 50_000), ("player", "p1", 20_000)]
    whs = [("city", "c1", "c1"), ("player", "c1", "p1")]
    deposits = [
        # 城市只有 4500 raw 米：富(3*0.7=2100)全給，精(5*0.5=2500→只得2400)部分，中/貧 0。
        {"wh": ["city", "c1", "c1"], "good": "rice", "qty_raw": 4500, "cost_raw": 45000, "acct_raw": 40000},
        # 城市木材餘量經施工扣料後仍留給工坊／或供工坊與施工分配（施工在 step 3、工坊在 step 2）。
        {"wh": ["city", "c1", "c1"], "good": "timber", "qty_raw": 6000, "cost_raw": 30007, "acct_raw": 28003},
        {"wh": ["player", "c1", "p1"], "good": "timber", "qty_raw": 1000, "cost_raw": 7000, "acct_raw": 7000},
    ]
    rounds = [{
        "round_index": 1,
        "prices": {"rice": (13, 3), "timber": (5, 1), "tools": (21, 4)},
        "populations": {"rich": 3, "elite": 5, "middle": 4, "poor": 2},
        "per_capita": {
            "rich": {"rice": (7, 10)},
            "elite": {"rice": (1, 2)},
            "middle": {"rice": (1, 2)},
            "poor": {"rice": (1, 4)},
        },
        "workshops": [
            {
                "workshop_id": "ws_city_tools", "owner_account": ["city", "c1"],
                "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
                "locked_workers": 5, "max_workers": 10, "is_mothballed": False,
                "output_good_id": "tools", "full_output_qty": 4000,
                "full_input_demands": [["timber", 2000]], "recipe_id": "", "tier": 1,
            },
            {
                "workshop_id": "ws_city_moth", "owner_account": ["city", "c1"],
                "warehouse_id": ["city", "c1", "c1"], "worker_class": "middle",
                "locked_workers": 4, "max_workers": 4, "is_mothballed": True,
                "output_good_id": "tools", "full_output_qty": 4000,
                "full_input_demands": [["timber", 2000]], "recipe_id": "", "tier": 1,
            },
            {
                "workshop_id": "ws_city_starved", "owner_account": ["city", "c1"],
                "warehouse_id": ["city", "c1", "c1"], "worker_class": "elite",
                "locked_workers": 2, "max_workers": 4, "is_mothballed": False,
                "output_good_id": "rice", "full_output_qty": 2000,
                "full_input_demands": [["iron", 1000]], "recipe_id": "", "tier": 1,
            },
            {
                "workshop_id": "ws_player_tools", "owner_account": ["player", "p1"],
                "warehouse_id": ["player", "c1", "p1"], "worker_class": "poor",
                "locked_workers": 3, "max_workers": 6, "is_mothballed": False,
                "output_good_id": "tools", "full_output_qty": 2000,
                "full_input_demands": [["timber", 1000]], "recipe_id": "", "tier": 1,
            },
        ],
        "housing": [
            {
                "owner_account": ["city", "c1"],
                "residents_by_class": [["rich", 3], ["elite", 5], ["middle", 4]],
                "zone_residents_by_class": [
                    ["inner_core", [["rich", 3], ["elite", 2]], 2, 10],
                    ["suburb", [["elite", 3], ["middle", 4]], 3, 12],
                ],
            },
            {
                "owner_account": ["player", "p1"],
                "residents_by_class": [["poor", 2]],
                "zone_residents_by_class": [
                    ["city_outer", [["poor", 1]], 1, 4],
                    ["suburb", [["poor", 1]], 1, 4],
                ],
            },
        ],
        "wages": {"poor": (1, 3), "middle": (7, 10), "elite": (5, 3)},
        "rents": {"rich": (11, 7), "elite": (5, 7), "middle": (3, 7), "poor": (1, 6)},
        "construction_pull": {
            "pulls": [
                {"wh": ["city", "c1", "c1"], "good": "timber", "withdraw_raw": 500, "report_raw": 500},
                {"wh": ["player", "c1", "p1"], "good": "timber", "withdraw_raw": 100, "report_raw": 100},
            ],
        },
        "land_rent_charges": [],
    }]
    return run_scenario(
        "traditional_priority_and_construction",
        accounts=accounts, city_account=("city", "c1"),
        city_warehouse=("city", "c1", "c1"), warehouses=whs, deposits=deposits, rounds=rounds,
    )


def scenario_four_account_and_land_rent() -> dict[str, Any]:
    # L4D 四帳模式：CITY_LORD 工坊用城市倉庫 (market_settled=True)；城主期初 0 現金驗證 PASSIVE 護欄 G1。
    accounts = [
        ("city", "c1", 200_000),
        ("city_lord", "lord1", 0),
        ("city_treasury", "ct1", 0),
        ("player", "p1", 0),
    ]
    whs = [("city", "c1", "c1"), ("player", "c1", "p1")]
    deposits = [
        {"wh": ["city", "c1", "c1"], "good": "rice", "qty_raw": 10_000, "cost_raw": 90_000, "acct_raw": 85_000},
        {"wh": ["city", "c1", "c1"], "good": "iron", "qty_raw": 8_000, "cost_raw": 120_007, "acct_raw": 110_003},
        {"wh": ["city", "c1", "c1"], "good": "timber", "qty_raw": 8_000, "cost_raw": 40_001, "acct_raw": 39_001},
    ]
    rounds = [{
        "round_index": 1,
        "prices": {"rice": (10, 1), "iron": (15, 3), "timber": (5, 2), "tools": (37, 3)},
        "populations": {"rich": 1, "elite": 0, "middle": 0, "poor": 2},
        "per_capita": {},
        "precomputed_class_demands": {"rich": {"rice": 500}, "poor": {"rice": 500}},
        "workshops": [
            {
                "workshop_id": "ws_lord_b", "owner_account": ["city_lord", "lord1"],
                "warehouse_id": ["city", "c1", "c1"], "worker_class": "middle",
                "locked_workers": 3, "max_workers": 6, "is_mothballed": False,
                "output_good_id": "tools", "full_output_qty": 4000,
                "full_input_demands": [["iron", 2000], ["timber", 2000]], "recipe_id": "iron_tools", "tier": 2,
            },
            {
                "workshop_id": "ws_lord_a", "owner_account": ["city_lord", "lord1"],
                "warehouse_id": ["city", "c1", "c1"], "worker_class": "middle",
                "locked_workers": 2, "max_workers": 4, "is_mothballed": False,
                "output_good_id": "tools", "full_output_qty": 4000,
                "full_input_demands": [["iron", 2000], ["timber", 2000]], "recipe_id": "iron_tools", "tier": 2,
            },
            {
                # 封存工坊：0 產出、0 工資，仍照繳方案 A 地租。
                "workshop_id": "ws_lord_moth", "owner_account": ["city_lord", "lord1"],
                "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
                "locked_workers": 0, "max_workers": 4, "is_mothballed": True,
                "output_good_id": "tools", "full_output_qty": 2000,
                "full_input_demands": [["timber", 1000]], "recipe_id": "wood_tools", "tier": 1,
            },
        ],
        "housing": [
            # 空屋（0 住戶），方案 A 地租仍照繳。
            {"owner_account": ["city_lord", "lord1"], "residents_by_class": [["poor", 0]]},
            {"owner_account": ["player", "p1"], "residents_by_class": [["poor", 0]]},
        ],
        "wages": {"poor": (1, 2), "middle": (1, 1)},
        "rents": {"poor": (1, 3)},
        "land_rent_charges": [
            # 玩家期初 0 現金照繳 PASSIVE 地租（進負餘額）。
            {
                "owner_account": ["player", "p1"],
                "recipient_account": ["city_treasury", "ct1"],
                "housing_charges_by_zone": [["inner_core", 350, 1, 10], ["suburb", 100, 1, 10]],
                "workshop_charges_by_tier": [[1, 800, 1]],
            },
            {
                "owner_account": ["city_lord", "lord1"],
                "recipient_account": ["city_treasury", "ct1"],
                "housing_charges_by_zone": [["city_outer", 150, 1, 8]],
                "workshop_charges_by_tier": [[1, 800, 1], [2, 1200, 2]],
            },
            # owner == recipient：自付略過不產生分錄與紀錄。
            {
                "owner_account": ["city_treasury", "ct1"],
                "recipient_account": ["city_treasury", "ct1"],
                "housing_charges_by_zone": [["inner_core", 500, 1, 5]],
                "workshop_charges_by_tier": [],
            },
        ],
    }]
    return run_scenario(
        "four_account_and_land_rent",
        accounts=accounts, city_account=("city", "c1"),
        city_warehouse=("city", "c1", "c1"), warehouses=whs, deposits=deposits, rounds=rounds,
    )


def scenario_same_recipe_shortage_and_ordering() -> dict[str, Any]:
    # 故意亂序輸入 6 座同配方 + 2 座不同簽章共用短缺原料，庫存成本取質數驗證零 1 分錢漂移。
    accounts = [("city", "c1", 1_000_000)]
    whs = [("city", "c1", "c1")]
    deposits = [
        {"wh": ["city", "c1", "c1"], "good": "grain", "qty_raw": 9973, "cost_raw": 100_007, "acct_raw": 80_021},
        {"wh": ["city", "c1", "c1"], "good": "wood", "qty_raw": 7919, "cost_raw": 50_023, "acct_raw": 40_009},
    ]
    ws_ids = ["w_z", "w_b", "w_f", "w_a", "w_d", "w_c"]
    workshops = [
        {
            "workshop_id": wid_str, "owner_account": ["city", "c1"],
            "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
            "locked_workers": 3, "max_workers": 5, "is_mothballed": False,
            "output_good_id": "flour", "full_output_qty": 5000,
            "full_input_demands": [["grain", 3000], ["wood", 1000]], "recipe_id": "mill", "tier": 1,
        }
        for wid_str in ws_ids
    ] + [
        {
            "workshop_id": "w_m2", "owner_account": ["city", "c1"],
            "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
            "locked_workers": 2, "max_workers": 5, "is_mothballed": False,
            "output_good_id": "flour", "full_output_qty": 5000,
            "full_input_demands": [["wood", 1500], ["grain", 3500]], "recipe_id": "mill2", "tier": 1,
        },
        {
            "workshop_id": "w_m1", "owner_account": ["city", "c1"],
            "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
            "locked_workers": 4, "max_workers": 5, "is_mothballed": False,
            "output_good_id": "ale", "full_output_qty": 6000,
            "full_input_demands": [["grain", 4000]], "recipe_id": "brew", "tier": 1,
        },
    ]
    rounds = [{
        "round_index": 1,
        "prices": {"grain": (10, 1), "wood": (5, 1), "flour": (12, 1), "ale": (15, 1)},
        "populations": {"rich": 0, "elite": 0, "middle": 0, "poor": 0},
        "per_capita": {},
        "workshops": workshops,
        "housing": [],
        "wages": {"poor": (3, 7)},
        "rents": {},
        "land_rent_charges": [],
    }]
    return run_scenario(
        "same_recipe_shortage_and_ordering",
        accounts=accounts, city_account=("city", "c1"),
        city_warehouse=("city", "c1", "c1"), warehouses=whs, deposits=deposits, rounds=rounds,
    )


def scenario_multi_round_mixed() -> dict[str, Any]:
    accounts = [
        ("city", "c1", 500_000),
        ("city_lord", "l1", 10_000),
        ("city_treasury", "t1", 0),
        ("player", "p1", 30_000),
    ]
    whs = [("city", "c1", "c1"), ("player", "c1", "p1")]
    deposits = [
        {"wh": ["city", "c1", "c1"], "good": "rice", "qty_raw": 12_000, "cost_raw": 120_000, "acct_raw": 115_000},
        {"wh": ["city", "c1", "c1"], "good": "timber", "qty_raw": 15_000, "cost_raw": 75_000, "acct_raw": 70_000},
        {"wh": ["player", "c1", "p1"], "good": "timber", "qty_raw": 5_000, "cost_raw": 25_000, "acct_raw": 25_000},
    ]
    rounds: list[dict[str, Any]] = []
    for r in range(1, 7):
        moth_lord = (r % 2 == 0)
        rounds.append({
            "round_index": r,
            "prices": {
                "rice": (10 + r, 1), "timber": (5, 1),
                "tools": (18 + r, 2), "furniture": (31, 3),
            },
            "populations": {"rich": 2, "elite": 3, "middle": 4, "poor": 5},
            "per_capita": {
                "rich": {"rice": (1, 2)}, "elite": {"rice": (1, 3)},
                "middle": {"rice": (1, 4)}, "poor": {"rice": (1, 5)},
            },
            "workshops": [
                {
                    "workshop_id": "ws_c1", "owner_account": ["city", "c1"],
                    "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
                    "locked_workers": 4, "max_workers": 8, "is_mothballed": False,
                    "output_good_id": "tools", "full_output_qty": 4000,
                    "full_input_demands": [["timber", 2000]], "recipe_id": "tools", "tier": 1,
                },
                {
                    "workshop_id": "ws_l1", "owner_account": ["city_lord", "l1"],
                    "warehouse_id": ["city", "c1", "c1"], "worker_class": "middle",
                    "locked_workers": 3, "max_workers": 5, "is_mothballed": moth_lord,
                    "output_good_id": "furniture", "full_output_qty": 3000,
                    "full_input_demands": [["timber", 1500]], "recipe_id": "furn", "tier": 2,
                },
                {
                    "workshop_id": "ws_p1", "owner_account": ["player", "p1"],
                    "warehouse_id": ["player", "c1", "p1"], "worker_class": "poor",
                    "locked_workers": 2, "max_workers": 4, "is_mothballed": False,
                    "output_good_id": "tools", "full_output_qty": 2000,
                    "full_input_demands": [["timber", 1000]], "recipe_id": "tools", "tier": 1,
                },
            ],
            "housing": [
                {
                    "owner_account": ["city", "c1"],
                    "residents_by_class": [["rich", 2], ["elite", 3], ["middle", 4]],
                    "zone_residents_by_class": [
                        ["inner_core", [["rich", 2]], 1, 4],
                        ["city_outer", [["elite", 3], ["middle", 4]], 2, 10],
                    ],
                },
                {"owner_account": ["city_lord", "l1"], "residents_by_class": [["poor", 5]]},
            ],
            "wages": {"poor": (1, 2), "middle": (1, 1)},
            "rents": {"rich": (2, 1), "elite": (1, 1), "middle": (1, 2), "poor": (1, 4)},
            "construction_pull": None if r % 3 != 0 else {
                "pulls": [{"wh": ["city", "c1", "c1"], "good": "timber", "withdraw_raw": 400, "report_raw": 400}],
            },
            "land_rent_charges": [{
                "owner_account": ["city_lord", "l1"],
                "recipient_account": ["city_treasury", "t1"],
                "housing_charges_by_zone": [["suburb", 100, 1, 6]],
                "workshop_charges_by_tier": [[2, 1200, 1]],
            }],
        })
    return run_scenario(
        "multi_round_mixed",
        accounts=accounts, city_account=("city", "c1"),
        city_warehouse=("city", "c1", "c1"), warehouses=whs, deposits=deposits, rounds=rounds,
    )


def scenario_errors() -> dict[str, Any]:
    accounts = [("city", "c1", 50_000), ("city_lord", "l1", 10_000), ("player", "p1", 10_000)]
    whs = [("city", "c1", "c1"), ("player", "c1", "p1")]
    deposits = [
        {"wh": ["city", "c1", "c1"], "good": "rice", "qty_raw": 5000, "cost_raw": 50_000, "acct_raw": 50_000},
        {"wh": ["city", "c1", "c1"], "good": "timber", "qty_raw": 5000, "cost_raw": 25_000, "acct_raw": 25_000},
    ]

    def base_rnd(r: int, **over: Any) -> dict[str, Any]:
        d: dict[str, Any] = {
            "round_index": r,
            "prices": {"rice": (10, 1), "timber": (5, 1), "tools": (20, 1)},
            "populations": {"rich": 1, "elite": 0, "middle": 0, "poor": 0},
            "per_capita": {"rich": {"rice": (1, 1)}},
            "workshops": [],
            "housing": [],
            "wages": {"poor": (1, 1)},
            "rents": {"rich": (1, 1)},
            "land_rent_charges": [],
        }
        d.update(over)
        return d

    rounds = [
        base_rnd(1, override_city_account=["player", "p1"]),
        base_rnd(2, override_city_wh_new=["player", "c1", "p2"]),
        base_rnd(3, override_city_wh_new=["city", "c99", "c99"]),
        base_rnd(4, prices={"timber": (5, 1)}),  # 缺居民食物市價 -> KeyError
        base_rnd(5, workshops=[{
            "workshop_id": "bad_wh", "owner_account": ["city", "c1"],
            "warehouse_id": ["player", "c1", "ghost"], "worker_class": "poor",
            "locked_workers": 1, "max_workers": 2, "is_mothballed": False,
            "output_good_id": "tools", "full_output_qty": 1000,
            "full_input_demands": [], "recipe_id": "", "tier": 1,
        }]),
        base_rnd(6, workshops=[{
            "workshop_id": "miss_wage", "owner_account": ["city", "c1"],
            "warehouse_id": ["city", "c1", "c1"], "worker_class": "elite",
            "locked_workers": 1, "max_workers": 2, "is_mothballed": False,
            "output_good_id": "tools", "full_output_qty": 1000,
            "full_input_demands": [], "recipe_id": "", "tier": 1,
        }]),
        base_rnd(7, housing=[{"owner_account": ["city", "c1"], "residents_by_class": [["elite", 1]]}]),
        base_rnd(8, prices={"rice": (10, 1), "tools": (20, 1)}, workshops=[{
            "workshop_id": "lord_miss_in_px", "owner_account": ["city_lord", "l1"],
            "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
            "locked_workers": 1, "max_workers": 2, "is_mothballed": False,
            "output_good_id": "tools", "full_output_qty": 2000,
            "full_input_demands": [["timber", 1000]], "recipe_id": "", "tier": 1,
        }]),
        base_rnd(9, prices={"rice": (10, 1), "timber": (5, 1)}, workshops=[{
            "workshop_id": "lord_miss_out_px", "owner_account": ["city_lord", "l1"],
            "warehouse_id": ["city", "c1", "c1"], "worker_class": "poor",
            "locked_workers": 1, "max_workers": 2, "is_mothballed": False,
            "output_good_id": "tools", "full_output_qty": 2000,
            "full_input_demands": [["timber", 1000]], "recipe_id": "", "tier": 1,
        }]),
        base_rnd(10, construction_pull={
            "pulls": [{"wh": ["city", "c1", "c1"], "good": "rice", "withdraw_raw": 0, "report_raw": -5}],
        }),
        # 施工私自扣倉卻不回報 → InventoryConservationError。
        base_rnd(11, construction_pull={
            "pulls": [{"wh": ["city", "c1", "c1"], "good": "rice", "withdraw_raw": 100, "report_raw": 0, "include_report": False}],
        }),
        base_rnd(12, land_rent_charges=[{
            "owner_account": ["player", "p1"], "recipient_account": ["city", "c1"],
            "housing_charges_by_zone": [["suburb", -1, 1, 2]], "workshop_charges_by_tier": [],
        }]),
        base_rnd(13, land_rent_charges=[{
            "owner_account": ["player", "p1"], "recipient_account": ["city", "c1"],
            "housing_charges_by_zone": [["suburb", 10, -1, 2]], "workshop_charges_by_tier": [],
        }]),
        base_rnd(14, land_rent_charges=[{
            "owner_account": ["player", "p1"], "recipient_account": ["city", "c1"],
            "housing_charges_by_zone": [], "workshop_charges_by_tier": [[1, 100, -1]],
        }]),
    ]
    return run_scenario(
        "error_cases",
        accounts=accounts, city_account=("city", "c1"),
        city_warehouse=("city", "c1", "c1"), warehouses=whs, deposits=deposits, rounds=rounds,
    )


def build() -> dict[str, Any]:
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "demands_cases": build_demands_cases(),
        "spec_error_cases": build_spec_error_cases(),
        "scenarios": [
            scenario_traditional_priority_and_construction(),
            scenario_four_account_and_land_rent(),
            scenario_same_recipe_shortage_and_ordering(),
            scenario_multi_round_mixed(),
            scenario_errors(),
        ],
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
