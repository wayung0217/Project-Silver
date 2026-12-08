"""重播並驗證階段五 Golden JSON 測試資料（跨兩日完整交易＋結算＋滿意度＋人口＋重算價格）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def test_golden_phase5_daily_loop() -> None:
    golden: dict[str, Any] = json.loads(
        (GOLDEN_DIR / "phase5_daily_loop.json").read_text("utf-8")
    )
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]

    ledger = Ledger(money_scale=money_scale)
    city_acct = AccountId(AccountType.CITY, "city_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    trader_acct = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(city_acct, Money.zero(money_scale))
    ledger.register_account(gov_acct, Money.zero(money_scale))
    ledger.register_account(
        trader_acct, Money(raw=init["trader_initial_raw"], scale=money_scale)
    )

    wh_reg = WarehouseRegistry(qty_scale=qty_scale, money_scale=money_scale)
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    city_wh = wh_reg.create_warehouse(city_wid)
    for item in init["city_cold_start"]:
        city_wh.initialize_cold_start(
            item["good_id"],
            Quantity(raw=item["qty_raw"], scale=qty_scale),
            Money(raw=item["base_price_raw"], scale=money_scale),
        )

    rice_profile = GoodPriceProfile.from_base_ratios(
        base_price=Fraction(100, 1),
        floor_ratio_of_base=Fraction(20, 100),
        ceiling_ratio_of_base=Fraction(250, 100),
        elasticity=Fraction(1, 1),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
        band0_swing_ratio=Fraction(60, 100),
    )

    farm = WorkshopState(
        workshop_id="ws_farm",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.POOR,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="rice",
        full_output_qty=Quantity.from_whole(10, qty_scale),
    )

    cfg = CitySimulationConfig(
        money_scale=money_scale,
        qty_scale=qty_scale,
        trade_tax_rate=_frac(init["trade_tax_rate"]),
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption={ResidentClass.POOR: {"rice": Fraction(1, 1)}},
        necessity_shortage_penalties={ResidentClass.POOR: {"rice": Fraction(20, 1)}},
        consumer_good_bonuses={},
        wages_by_class={ResidentClass.POOR: Fraction(1, 1)},
        rents_by_class={ResidentClass.POOR: Fraction(1, 2)},
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction(100, 1),
            base_cap=Fraction(80, 1),
            migration_threshold=Fraction(60, 1),
            rise_step=Fraction(5, 1),
            fall_step=Fraction(2, 1),
            shortage_min_speed_ratio=Fraction(10, 100),
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=Fraction(100, 1),
            migration_threshold=Fraction(60, 1),
            leave_threshold=Fraction(30, 1),
            rich_demote_threshold=Fraction(40, 1),
            daily_upgrade_rate_cap=Fraction(20, 100),
            daily_unemployed_demote_ratio=Fraction(1, 1),
            migration_speed_per_point=Fraction(1, 2),
            unemployed_poor_migration_threshold=5,
            leave_speed_per_point=Fraction(5, 100),
            rich_demote_speed_per_point=Fraction(5, 100),
            poor_floor_vacancy_ratio=Fraction(50, 100),
        ),
    )

    sim = SingleCitySimulation(
        city_id="city_a",
        config=cfg,
        price_model=FiveBandPriceModel({"rice": rice_profile}),
        tracked_goods=("rice",),
        specialty_goods=frozenset(),
        initial_populations={
            ResidentClass(k): int(v) for k, v in init["populations"].items()
        },
        initial_satisfactions={
            ResidentClass(k): _frac(v) for k, v in init["satisfactions"].items()
        },
        housing_buildings=(
            HousingBuildingSpec(
                building_id="house_city_1",
                owner_account=city_acct,
                beds=int(init["total_beds"]),
                location_score=100,
            ),
        ),
        workshops=(farm,),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
    )

    day_reports = {}
    for op in golden["operations"]:
        if op["op"] == "trader_buy":
            sim.market.buy_from_city(
                round_index=op["day"],
                buyer_account=trader_acct,
                good_id=op["good_id"],
                quantity=Quantity(raw=op["qty_raw"], scale=qty_scale),
            )
        elif op["op"] == "advance_day":
            rep = sim.advance_day()
            day_reports[f"day{op['day']}"] = rep
        else:
            raise AssertionError(f"Unknown op: {op['op']}")

    expected = golden["expected_result"]

    d1 = day_reports["day1"]
    assert d1.locked_prices["rice"] == _frac(expected["day1"]["locked_rice_price"])
    assert d1.population_flow.populations[ResidentClass.POOR] == expected["day1"]["poor_pop_after"]
    assert d1.population_flow.satisfactions[ResidentClass.POOR] == _frac(expected["day1"]["poor_sat_after"])
    assert d1.new_daily_consumption.consumption_of("rice") == _frac(expected["day1"]["daily_rice_consumption_after"])
    assert int(d1.post_settlement_bands["rice"]) == expected["day1"]["post_rice_band"]
    assert d1.post_settlement_prices["rice"] == _frac(expected["day1"]["post_rice_price"])

    d2 = day_reports["day2"]
    assert d2.locked_prices["rice"] == _frac(expected["day2"]["locked_rice_price"])
    assert d2.population_flow.populations[ResidentClass.POOR] == expected["day2"]["poor_pop_after"]
    assert d2.population_flow.satisfactions[ResidentClass.POOR] == _frac(expected["day2"]["poor_sat_after"])
    assert sim.city_warehouse.quantity_of("rice").raw == expected["day2"]["rice_qty_after_raw"]
    assert d2.new_daily_consumption.consumption_of("rice") == _frac(expected["day2"]["daily_rice_consumption_after"])
    assert int(d2.post_settlement_bands["rice"]) == expected["day2"]["post_rice_band"]

    assert ledger.verify_conservation().imbalance.raw == expected["final_conservation"]["imbalance_raw"]
