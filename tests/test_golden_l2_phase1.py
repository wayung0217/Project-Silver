"""重播並驗證 L2 階段一 Golden JSON 測試資料（v8 曲線修訂、船員日薪與散商透支開關）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.market import CityMarket
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def test_golden_l2_phase1_foundation() -> None:
    golden: dict[str, Any] = json.loads(
        (GOLDEN_DIR / "l2_phase1_foundation.json").read_text("utf-8")
    )
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]

    prof_cfg = init["profile"]
    good_id: str = prof_cfg["good_id"]
    profile = GoodPriceProfile(
        base_price=_frac(prof_cfg["base_price"]),
        price_floor=_frac(prof_cfg["price_floor"]),
        price_ceiling=_frac(prof_cfg["price_ceiling"]),
        elasticity=_frac(prof_cfg["elasticity"]),
        band0_width_days=_frac(prof_cfg["band0_width_days"]),
        band1_width_days=_frac(prof_cfg["band1_width_days"]),
        band2_base_width_days=_frac(prof_cfg["band2_base_width_days"]),
        specialty_band2_multiplier=_frac(prof_cfg["specialty_band2_multiplier"]),
        band2_half_swing_ratio=_frac(prof_cfg["band2_half_swing_ratio"]),
        band1_swing_ratio=_frac(prof_cfg["band1_swing_ratio"]),
    )
    model = FiveBandPriceModel({good_id: profile})
    daily_grain = _frac(init["daily_consumption"][good_id])

    actual_prices: dict[str, dict[str, Any]] = {}
    for q in golden["price_queries"]:
        stock = Quantity(raw=q["stock_raw"], scale=qty_scale)
        is_spec: bool = q["is_specialty"]
        band = model.band_at(good_id, stock, daily_grain, is_specialty=is_spec)
        price = model.price_at(good_id, stock, daily_grain, is_specialty=is_spec)
        actual_prices[q["id"]] = {
            "band": int(band),
            "price": [price.numerator, price.denominator],
        }

    actual_areas: dict[str, list[int]] = {}
    for aq in golden["area_queries"]:
        val = model.trade_value(
            good_id,
            Quantity(raw=aq["before_raw"], scale=qty_scale),
            Quantity(raw=aq["after_raw"], scale=qty_scale),
            daily_grain,
            is_specialty=aq["is_specialty"],
        )
        actual_areas[aq["id"]] = [val.numerator, val.denominator]

    ledger = Ledger(
        money_scale=money_scale,
        trader_allow_negative_buy=bool(init["trader_allow_negative_buy"]),
    )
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

    city_acct = AccountId(AccountType.CITY, "city_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    market = CityMarket(
        city_id="city_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=_frac(init["trade_tax_rate"]),
        daily_consumption=DailyConsumptionSnapshot.from_mapping(
            {gid: _frac(v) for gid, v in init["daily_consumption"].items()}
        ),
    )

    for op in golden["operations"]:
        if op["op"] == "crew_wage":
            owner = AccountId(AccountType(op["owner"][0]), op["owner"][1])
            ledger.transfer(
                op["round"],
                TransferSpec(
                    category=MoneyFlowCategory.CREW_WAGE,
                    from_account=owner,
                    to_account=MARS_POOL_ACCOUNT,
                    amount=Money(raw=op["amount_raw"], scale=money_scale),
                    nature=ExpenseNature.PASSIVE,
                    memo=op["id"],
                ),
            )
        elif op["op"] == "buy_from_city":
            acct_id = AccountId(AccountType(op["account"][0]), op["account"][1])
            market.buy_from_city(
                round_index=op["round"],
                buyer_account=acct_id,
                good_id=op["good_id"],
                quantity=Quantity(raw=op["qty_raw"], scale=qty_scale),
            )
        elif op["op"] == "sell_to_city":
            acct_id = AccountId(AccountType(op["account"][0]), op["account"][1])
            market.sell_to_city(
                round_index=op["round"],
                seller_account=acct_id,
                good_id=op["good_id"],
                quantity=Quantity(raw=op["qty_raw"], scale=qty_scale),
            )
        else:
            raise AssertionError(f"Unknown op: {op['op']}")

    expected = golden["expected_result"]
    assert actual_prices == expected["price_queries"]
    assert actual_areas == expected["area_queries"]

    actual_balances = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
    }
    assert actual_balances == expected["final_balances_raw"]

    trader_acct = AccountId(AccountType.TRADER, "trader_1")
    assert ledger.min_balance_of(trader_acct).raw == expected["trader_min_balance_raw"]

    report = ledger.verify_conservation()
    assert {
        "wallet_net_raw": report.wallet_net_sum.raw,
        "mars_pool_net_raw": report.mars_pool_net.raw,
        "imbalance_raw": report.imbalance.raw,
    } == expected["conservation"]
