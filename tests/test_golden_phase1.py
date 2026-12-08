"""重播並驗證階段一 Golden JSON 測試資料，確保跨語言移植可逐項比對。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

import pytest

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    InsufficientFundsError,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.warehouse import (
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)

GOLDEN_DIR = Path(__file__).parent / "golden"


def _load_golden(filename: str) -> dict[str, Any]:
    data: dict[str, Any] = json.loads((GOLDEN_DIR / filename).read_text("utf-8"))
    return data


def test_golden_phase1_fixed_point() -> None:
    golden = _load_golden("phase1_fixed_point.json")
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]

    actual_results: dict[str, int] = {}
    for op in golden["operations"]:
        op_id: str = op["id"]
        kind: str = op["op"]
        if kind == "money_from_fraction":
            rounding = MoneyRounding(op["rounding"])
            val = Money.from_fraction(
                Fraction(op["numerator"], op["denominator"]),
                money_scale,
                rounding=rounding,
            )
            actual_results[op_id] = val.raw
        elif kind == "money_apply_rate":
            rounding = MoneyRounding(op["rounding"])
            base = Money(raw=op["base_raw"], scale=money_scale)
            res = base.apply_rate(
                Fraction(op["rate_num"], op["rate_den"]),
                rounding=rounding,
            )
            actual_results[op_id] = res.raw
        elif kind == "qty_from_fraction_floor":
            q = Quantity.from_fraction_floor(
                Fraction(op["numerator"], op["denominator"]),
                qty_scale,
            )
            actual_results[op_id] = q.raw
        else:
            raise AssertionError(f"Unknown golden op: {kind}")

    expected = golden["expected_result"]
    assert actual_results == expected["results"]

    split_sum = (
        actual_results["op_tax_city_receives_split_part1"]
        + actual_results["op_tax_city_receives_split_part2"]
        + actual_results["op_tax_city_receives_split_part3"]
    )
    assert (
        split_sum >= actual_results["op_tax_city_receives_split_single"]
    ) is expected["invariants"]["split_tax_sum_gte_single_tax"]


def test_golden_phase1_ledger() -> None:
    golden = _load_golden("phase1_ledger.json")
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    ledger = Ledger(money_scale=money_scale)

    for acct in init["accounts"]:
        acct_id = AccountId(AccountType(acct["type"]), acct["id"])
        ledger.register_account(
            acct_id, Money(raw=acct["initial_raw"], scale=money_scale)
        )

    def _to_spec(item: dict[str, Any]) -> TransferSpec:
        return TransferSpec(
            category=MoneyFlowCategory(item["category"]),
            from_account=AccountId(AccountType(item["from"][0]), item["from"][1]),
            to_account=AccountId(AccountType(item["to"][0]), item["to"][1]),
            amount=Money(raw=item["amount_raw"], scale=money_scale),
            nature=ExpenseNature(item["nature"]),
        )

    for op in golden["operations"]:
        round_idx: int = op["round"]
        expect_error: str | None = op.get("expect_error")
        if op["op"] == "transfer":
            spec = _to_spec(op)
            if expect_error == "InsufficientFundsError":
                with pytest.raises(InsufficientFundsError):
                    ledger.transfer(round_idx, spec)
            else:
                ledger.transfer(round_idx, spec)
        elif op["op"] == "transfer_atomic":
            specs = tuple(_to_spec(e) for e in op["entries"])
            if expect_error == "InsufficientFundsError":
                with pytest.raises(InsufficientFundsError):
                    ledger.transfer_atomic(round_idx, specs)
            else:
                ledger.transfer_atomic(round_idx, specs)
        else:
            raise AssertionError(f"Unknown golden op: {op['op']}")

    expected = golden["expected_result"]
    actual_balances = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
    }
    assert actual_balances == expected["final_balances_raw"]
    assert len(ledger.entries) == expected["entry_count"]

    for round_key, exp_round in expected["round_conservation"].items():
        report = ledger.verify_conservation(round_index=int(round_key))
        assert {
            "wallet_net_raw": report.wallet_net_sum.raw,
            "mars_pool_net_raw": report.mars_pool_net.raw,
            "imbalance_raw": report.imbalance.raw,
        } == exp_round

    cum_report = ledger.verify_conservation()
    assert {
        "wallet_net_raw": cum_report.wallet_net_sum.raw,
        "mars_pool_net_raw": cum_report.mars_pool_net.raw,
        "imbalance_raw": cum_report.imbalance.raw,
    } == expected["cumulative_conservation"]


def test_golden_phase1_warehouse() -> None:
    golden = _load_golden("phase1_warehouse.json")
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]

    registry = WarehouseRegistry(qty_scale=qty_scale, money_scale=money_scale)
    wh_map: dict[str, WarehouseId] = {}
    for wh_cfg in init["warehouses"]:
        wid = WarehouseId(
            WarehouseOwnerType(wh_cfg["owner_type"]),
            wh_cfg["city_id"],
            wh_cfg["owner_id"],
        )
        registry.create_warehouse(wid)
        key = f"{wid.owner_type.value}:{wid.city_id}:{wid.owner_id}"
        wh_map[key] = wid

    withdraw_costs: dict[str, dict[str, int]] = {}
    for op in golden["operations"]:
        wh = registry.get_warehouse(wh_map[op["warehouse"]])
        kind: str = op["op"]
        if kind == "initialize_cold_start":
            wh.initialize_cold_start(
                op["good_id"],
                Quantity(raw=op["qty_raw"], scale=qty_scale),
                Money(raw=op["base_price_raw"], scale=money_scale),
            )
        elif kind == "deposit_with_total_cost":
            wh.deposit_with_total_cost(
                op["good_id"],
                Quantity(raw=op["qty_raw"], scale=qty_scale),
                Money(raw=op["total_cost_raw"], scale=money_scale),
            )
        elif kind == "withdraw":
            cost_money = wh.withdraw(
                op["good_id"],
                Quantity(raw=op["qty_raw"], scale=qty_scale),
            )
            cost_frac = cost_money.to_fraction()
            withdraw_costs[op["id"]] = {
                "numerator": cost_frac.numerator,
                "denominator": cost_frac.denominator,
            }
        elif kind == "deposit_production":
            wh.deposit_production(
                op["good_id"],
                Quantity(raw=op["output_qty_raw"], scale=qty_scale),
                material_cost=Fraction(
                    op["material_cost_num"], op["material_cost_den"]
                ),
                wages_paid=Money(raw=op["wages_raw"], scale=money_scale),
            )
        else:
            raise AssertionError(f"Unknown golden op: {kind}")

    expected = golden["expected_result"]
    assert withdraw_costs == expected["withdraw_costs"]

    actual_slots: dict[str, dict[str, dict[str, int]]] = {}
    for wid in registry.list_warehouse_ids():
        wh = registry.get_warehouse(wid)
        wh_key = f"{wid.owner_type.value}:{wid.city_id}:{wid.owner_id}"
        actual_slots[wh_key] = {}
        for good_id in wh.list_goods():
            slot = wh.slot_of(good_id)
            actual_slots[wh_key][good_id] = {
                "qty_raw": slot.quantity.raw,
                "avg_unit_cost_num": slot.avg_unit_cost.numerator,
                "avg_unit_cost_den": slot.avg_unit_cost.denominator,
            }
    assert actual_slots == expected["final_slots"]
