"""重播並驗證階段二 Golden JSON 測試資料（五段式價格與城市市場買賣）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

import pytest

from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
)

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def _load_golden(filename: str) -> dict[str, Any]:
    data: dict[str, Any] = json.loads((GOLDEN_DIR / filename).read_text("utf-8"))
    return data


def _build_profile(cfg: dict[str, Any]) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=_frac(cfg["base_price"]),
        price_floor=_frac(cfg["price_floor"]),
        price_ceiling=_frac(cfg["price_ceiling"]),
        elasticity=_frac(cfg["elasticity"]),
        band0_width_days=_frac(cfg["band0_width_days"]),
        band1_width_days=_frac(cfg["band1_width_days"]),
        band2_base_width_days=_frac(cfg["band2_base_width_days"]),
        specialty_band2_multiplier=_frac(cfg["specialty_band2_multiplier"]),
        band2_half_swing_ratio=_frac(cfg["band2_half_swing_ratio"]),
        band1_swing_ratio=_frac(cfg["band1_swing_ratio"]),
        band0_swing_ratio=_frac(cfg["band0_swing_ratio"]),
    )


def test_golden_phase2_pricing() -> None:
    golden = _load_golden("phase2_pricing.json")
    init = golden["initial_state"]
    qty_scale: int = init["qty_scale"]
    prof_cfg = init["profile"]
    good_id: str = prof_cfg["good_id"]
    model = FiveBandPriceModel({good_id: _build_profile(prof_cfg)})

    actual_queries: dict[str, dict[str, Any]] = {}
    actual_values: dict[str, list[int]] = {}

    for op in golden["operations"]:
        op_id: str = op["id"]
        if op["op"] == "query":
            stock = Quantity(raw=op["stock_raw"], scale=qty_scale)
            daily = _frac(op["daily_consumption"])
            spec: bool = op["is_specialty"]
            band = model.band_at(good_id, stock, daily, is_specialty=spec)
            price = model.price_at(good_id, stock, daily, is_specialty=spec)
            actual_queries[op_id] = {
                "band": int(band),
                "price": [price.numerator, price.denominator],
            }
        elif op["op"] == "trade_value":
            val = model.trade_value(
                good_id,
                Quantity(raw=op["stock_before_raw"], scale=qty_scale),
                Quantity(raw=op["stock_after_raw"], scale=qty_scale),
                _frac(op["daily_consumption"]),
                is_specialty=op["is_specialty"],
            )
            actual_values[op_id] = [val.numerator, val.denominator]
        else:
            raise AssertionError(f"Unknown op: {op['op']}")

    expected = golden["expected_result"]
    assert actual_queries == expected["queries"]
    assert actual_values == expected["trade_values"]


def test_golden_phase2_market() -> None:
    golden = _load_golden("phase2_market.json")
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]

    ledger = Ledger(money_scale=money_scale)
    for acct in init["accounts"]:
        ledger.register_account(
            AccountId(AccountType(acct["type"]), acct["id"]),
            Money(raw=acct["initial_raw"], scale=money_scale),
        )

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a"),
        qty_scale=qty_scale,
        money_scale=money_scale,
    )
    for item in init["city_cold_start"]:
        city_wh.initialize_cold_start(
            item["good_id"],
            Quantity(raw=item["qty_raw"], scale=qty_scale),
            Money(raw=item["base_price_raw"], scale=money_scale),
        )

    player_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1"),
        qty_scale=qty_scale,
        money_scale=money_scale,
    )

    prof_cfg = init["profile"]
    model = FiveBandPriceModel({prof_cfg["good_id"]: _build_profile(prof_cfg)})
    consumption = DailyConsumptionSnapshot.from_mapping(
        {gid: _frac(val) for gid, val in init["daily_consumption"].items()}
    )

    market = CityMarket(
        city_id="city_a",
        city_account=AccountId(AccountType.CITY, "city_a"),
        gov_account=AccountId(AccountType.GOV, "gov_a"),
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=_frac(init["trade_tax_rate"]),
        daily_consumption=consumption,
        specialty_goods=frozenset(init["specialty_goods"]),
    )

    for op in golden["operations"]:
        acct_id = AccountId(AccountType(op["account"][0]), op["account"][1])
        qty = Quantity(raw=op["qty_raw"], scale=qty_scale)
        p_wh = player_wh if op["use_player_warehouse"] else None
        expect_error: str | None = op.get("expect_error")

        if op["op"] == "buy_from_city":
            if expect_error == "InsufficientStockError":
                with pytest.raises(InsufficientStockError):
                    market.buy_from_city(
                        round_index=op["round"],
                        buyer_account=acct_id,
                        good_id=op["good_id"],
                        quantity=qty,
                        buyer_warehouse=p_wh,
                    )
            else:
                market.buy_from_city(
                    round_index=op["round"],
                    buyer_account=acct_id,
                    good_id=op["good_id"],
                    quantity=qty,
                    buyer_warehouse=p_wh,
                )
        elif op["op"] == "sell_to_city":
            market.sell_to_city(
                round_index=op["round"],
                seller_account=acct_id,
                good_id=op["good_id"],
                quantity=qty,
                seller_warehouse=p_wh,
            )
        else:
            raise AssertionError(f"Unknown op: {op['op']}")

    expected = golden["expected_result"]
    actual_balances = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
    }
    assert actual_balances == expected["final_balances_raw"]

    c_slot = city_wh.slot_of("rice")
    assert {
        "qty_raw": c_slot.quantity.raw,
        "avg_unit_cost": [
            c_slot.avg_unit_cost.numerator,
            c_slot.avg_unit_cost.denominator,
        ],
    } == expected["city_rice_slot"]

    p_slot = player_wh.slot_of("rice")
    assert {
        "qty_raw": p_slot.quantity.raw,
        "avg_unit_cost": [
            p_slot.avg_unit_cost.numerator,
            p_slot.avg_unit_cost.denominator,
        ],
    } == expected["player_rice_slot"]

    report = ledger.verify_conservation()
    assert {
        "wallet_net_raw": report.wallet_net_sum.raw,
        "mars_pool_net_raw": report.mars_pool_net.raw,
        "imbalance_raw": report.imbalance.raw,
    } == expected["conservation"]
