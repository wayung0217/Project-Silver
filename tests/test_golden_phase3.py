"""重播並驗證階段三 Golden JSON 測試資料（每日結算、成本累積與雙重守恆）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.settlement import (
    HousingOccupancySpec,
    ResidentClass,
    WorkshopSettlementSpec,
    run_daily_settlement,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def test_golden_phase3_settlement() -> None:
    golden: dict[str, Any] = json.loads(
        (GOLDEN_DIR / "phase3_settlement.json").read_text("utf-8")
    )
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]

    ledger = Ledger(money_scale=money_scale)
    for acct in init["accounts"]:
        ledger.register_account(
            AccountId(AccountType(acct["type"]), acct["id"]),
            Money(raw=acct["initial_raw"], scale=money_scale),
        )

    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1")
    city_wh = Warehouse(city_wid, qty_scale=qty_scale, money_scale=money_scale)
    player_wh = Warehouse(player_wid, qty_scale=qty_scale, money_scale=money_scale)

    for item in init["city_cold_start"]:
        city_wh.initialize_cold_start(
            item["good_id"],
            Quantity(raw=item["qty_raw"], scale=qty_scale),
            Money(raw=item["base_price_raw"], scale=money_scale),
        )
    for item in init["player_cold_start"]:
        player_wh.initialize_cold_start(
            item["good_id"],
            Quantity(raw=item["qty_raw"], scale=qty_scale),
            Money(raw=item["base_price_raw"], scale=money_scale),
        )

    workshops = tuple(
        WorkshopSettlementSpec(
            workshop_id=ws["workshop_id"],
            owner_account=AccountId(AccountType(ws["owner_type"]), ws["owner_id"]),
            warehouse_id=city_wid if ws["owner_type"] == "city" else player_wid,
            worker_class=ResidentClass(ws["worker_class"]),
            locked_workers=ws["locked_workers"],
            max_workers=ws["max_workers"],
            is_mothballed=ws["is_mothballed"],
            output_good_id=ws["output_good_id"],
            full_output_qty=Quantity(raw=ws["full_output_qty_raw"], scale=qty_scale),
            full_input_demands=tuple(
                (gid, Quantity(raw=q_raw, scale=qty_scale))
                for gid, q_raw in ws["full_input_demands"]
            ),
        )
        for ws in init["workshops"]
    )

    housing = tuple(
        HousingOccupancySpec(
            owner_account=AccountId(AccountType(h["owner_type"]), h["owner_id"]),
            residents_by_class=tuple(
                (ResidentClass(c), cnt) for c, cnt in h["residents"]
            ),
        )
        for h in init["housing_occupancies"]
    )

    op = golden["operations"][0]
    report = run_daily_settlement(
        round_index=op["round"],
        city_account=AccountId(AccountType.CITY, "city_a"),
        city_warehouse=city_wh,
        warehouses={city_wid: city_wh, player_wid: player_wh},
        ledger=ledger,
        locked_market_prices={
            gid: _frac(val) for gid, val in init["locked_market_prices"].items()
        },
        locked_populations={
            ResidentClass(k): v for k, v in init["locked_populations"].items()
        },
        per_capita_consumption={
            ResidentClass(cls): {gid: _frac(val) for gid, val in gmap.items()}
            for cls, gmap in init["per_capita_consumption"].items()
        },
        workshops=workshops,
        housing_occupancies=housing,
        wages_by_class={
            ResidentClass(k): _frac(val) for k, val in init["wages_by_class"].items()
        },
        rents_by_class={
            ResidentClass(k): _frac(val) for k, val in init["rents_by_class"].items()
        },
    )

    expected = golden["expected_result"]

    actual_res = {
        f"{r.resident_class.value}:{r.good_id}": {
            "supplied_raw": r.supplied.raw,
            "satisfied": r.satisfied,
            "payment_raw": r.payment.raw,
        }
        for r in report.resident_records
    }
    assert actual_res == expected["resident_satisfaction"]

    actual_ws = {
        w.workshop_id: {
            "output_raw": w.output_quantity.raw,
            "material_cost_raw": w.material_cost.raw,
            "wages_raw": w.wages_paid.raw,
        }
        for w in report.workshop_records
    }
    assert actual_ws == expected["workshop_outputs"]

    actual_balances = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
    }
    assert actual_balances == expected["final_balances_raw"]

    actual_city_slots = {
        gid: {
            "qty_raw": city_wh.quantity_of(gid).raw,
            "total_cost_raw": city_wh.total_cost_of(gid).raw,
        }
        for gid in city_wh.list_goods()
    }
    assert actual_city_slots == expected["city_slots"]

    actual_player_slots = {
        gid: {
            "qty_raw": player_wh.quantity_of(gid).raw,
            "total_cost_raw": player_wh.total_cost_of(gid).raw,
        }
        for gid in player_wh.list_goods()
    }
    assert actual_player_slots == expected["player_slots"]

    assert {
        "wallet_net_raw": report.money_conservation.wallet_net_sum.raw,
        "mars_pool_net_raw": report.money_conservation.mars_pool_net.raw,
        "imbalance_raw": report.money_conservation.imbalance.raw,
    } == expected["money_conservation"]
