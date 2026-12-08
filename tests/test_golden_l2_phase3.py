"""重播並驗證 L2 階段三 Golden JSON 測試資料（24 tick 世界推進與玩家自動循環航線）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import FleetRegistry, Ship, ShipTypeSpec
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def test_golden_l2_phase3_world() -> None:
    golden: dict[str, Any] = json.loads(
        (GOLDEN_DIR / "l2_phase3_world.json").read_text("utf-8")
    )
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]
    tax_rate = _frac(init["trade_tax_rate"])

    nodes = tuple(
        [SeaNode(pid, SeaNodeType.PORT) for pid in init["ports"]]
        + [SeaNode(wid, SeaNodeType.WAYPOINT) for wid in init["waypoints"]]
    )
    lanes = tuple(
        lane
        for spec in init["bidirectional_lanes"]
        for lane in SeaChart.bidirectional_lane(
            spec["a"], spec["b"], _frac(spec["distance_cells"])
        )
    )
    chart = SeaChart(nodes=nodes, lanes=lanes)

    ledger = Ledger(money_scale=money_scale)
    gov_acct = AccountId(AccountType.GOV, init["accounts"]["gov_id"])
    player_acct = AccountId(AccountType.PLAYER, init["accounts"]["player_id"])
    ledger.register_account(gov_acct, Money.zero(money_scale))
    ledger.register_account(
        player_acct, Money(raw=init["accounts"]["player_initial_raw"], scale=money_scale)
    )

    p_cfg = init["profile"]
    model = FiveBandPriceModel(
        {
            p_cfg["good_id"]: GoodPriceProfile(
                base_price=_frac(p_cfg["base_price"]),
                price_floor=_frac(p_cfg["price_floor"]),
                price_ceiling=_frac(p_cfg["price_ceiling"]),
                elasticity=_frac(p_cfg["elasticity"]),
                band0_width_days=_frac(p_cfg["band0_width_days"]),
                band1_width_days=_frac(p_cfg["band1_width_days"]),
                band2_base_width_days=_frac(p_cfg["band2_base_width_days"]),
                specialty_band2_multiplier=_frac(
                    p_cfg["specialty_band2_multiplier"]
                ),
                band2_half_swing_ratio=_frac(p_cfg["band2_half_swing_ratio"]),
                band1_swing_ratio=_frac(p_cfg["band1_swing_ratio"]),
            )
        }
    )

    sim_cfg = CitySimulationConfig(
        money_scale=money_scale,
        qty_scale=qty_scale,
        trade_tax_rate=tax_rate,
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption={ResidentClass.POOR: {"grain": Fraction(1, 1)}},
        necessity_shortage_penalties={
            ResidentClass.POOR: {"grain": Fraction(20, 1)}
        },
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
            daily_upgrade_rate_cap=Fraction(10, 100),
            daily_unemployed_demote_ratio=Fraction(1, 1),
            migration_speed_per_point=Fraction(0, 1),
            unemployed_poor_migration_threshold=10,
            leave_speed_per_point=Fraction(1, 100),
            rich_demote_speed_per_point=Fraction(1, 100),
            poor_floor_vacancy_ratio=Fraction(50, 100),
        ),
    )

    cities: dict[str, SingleCitySimulation] = {}
    for pid, c_cfg in init["cities"].items():
        c_acct = AccountId(AccountType.CITY, pid)
        ledger.register_account(c_acct, Money.zero(money_scale))
        wh_reg = WarehouseRegistry(qty_scale=qty_scale, money_scale=money_scale)
        c_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, pid, pid))
        c_wh.initialize_cold_start(
            "grain",
            Quantity.from_whole(c_cfg["initial_grain_whole"], qty_scale),
            Money.from_whole(10, money_scale),
        )
        workshops: tuple[WorkshopState, ...] = ()
        if c_cfg["has_farm"]:
            workshops = (
                WorkshopState(
                    workshop_id=f"ws_{pid}",
                    owner_account=c_acct,
                    warehouse_id=c_wh.warehouse_id,
                    worker_class=ResidentClass.POOR,
                    active_workers=c_cfg["poor_pop"],
                    max_workers=c_cfg["poor_pop"],
                    is_mothballed=False,
                    output_good_id="grain",
                    full_output_qty=Quantity.from_whole(
                        c_cfg["farm_output_whole"], qty_scale
                    ),
                ),
            )
        cities[pid] = SingleCitySimulation(
            city_id=pid,
            config=sim_cfg,
            price_model=model,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}) if c_cfg["has_farm"] else frozenset(),
            initial_populations={ResidentClass.POOR: c_cfg["poor_pop"]},
            initial_satisfactions={ResidentClass.POOR: _frac(c_cfg["poor_sat"])},
            housing_buildings=(
                HousingBuildingSpec(
                    f"h_{pid}", c_acct, beds=c_cfg["beds"], location_score=100
                ),
            ),
            workshops=workshops,
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov_acct,
            city_warehouse=c_wh,
        )

    st_cfg = init["ship_type"]
    ship_type = ShipTypeSpec(
        ship_type_id=st_cfg["ship_type_id"],
        speed_cells_per_tick=_frac(st_cfg["speed_cells_per_tick"]),
        cargo_capacity=_frac(st_cfg["cargo_capacity"]),
        crew_wage_per_day=_frac(st_cfg["crew_wage_per_day"]),
    )
    reg = FleetRegistry(qty_scale=qty_scale, money_scale=money_scale)
    fl_cfg = init["fleet"]
    reg.create_fleet(
        fl_cfg["fleet_id"],
        owner_account=player_acct,
        port_id=fl_cfg["port_id"],
        ships=(Ship(fl_cfg["ship_id"], ship_type),),
        sea_chart=chart,
    )

    world = MultiCityWorld(
        config=WorldSimulationConfig(
            money_scale=money_scale,
            qty_scale=qty_scale,
            ticks_per_day=init["ticks_per_day"],
            port_min_stay_ticks=init["port_min_stay_ticks"],
            min_voyage_ticks=init["min_voyage_ticks"],
            default_good_cargo_space=_frac(init["default_good_cargo_space"]),
        ),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=reg,
    )

    ar_cfg = init["auto_route"]
    world.set_player_auto_route(
        fl_cfg["fleet_id"],
        PlayerAutoRoute(
            stops=(
                AutoRouteStop(
                    "port_a",
                    (
                        AutoRouteAction(
                            AutoRouteActionType.BUY_FROM_MARKET,
                            "grain",
                            quantity=Quantity.from_whole(
                                ar_cfg["stop_a_buy_qty_whole"], qty_scale
                            ),
                            price_limit=_frac(ar_cfg["stop_a_buy_max_price"]),
                        ),
                    ),
                ),
                AutoRouteStop(
                    "port_b",
                    (
                        AutoRouteAction(
                            AutoRouteActionType.SELL_TO_MARKET,
                            "grain",
                            price_limit=_frac(ar_cfg["stop_b_sell_min_price"]),
                        ),
                    ),
                ),
            ),
            sea_chart=chart,
        ),
    )

    expected = golden["expected_result"]
    for _ in range(init["days_to_run"]):
        day_rep = world.advance_day()
        assert day_rep.settlement.money_conservation.imbalance.raw == expected["money_imbalance_raw"]
        assert (
            sum(
                r.imbalance.raw
                for r in day_rep.settlement.global_goods_conservation.records
            )
            == expected["global_goods_imbalance_raw"]
        )

    assert world.current_tick == expected["total_ticks"]
    assert world.current_day == expected["total_days"]

    actual_balances = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
    }
    assert actual_balances == expected["final_balances_raw"]

    for pid, c_exp in expected["cities_after"].items():
        city = world.get_city(pid)
        slot = city.city_warehouse.slot_of("grain")
        assert slot.quantity.raw == c_exp["grain_qty_raw"]
        assert slot.total_cost.raw == c_exp["grain_total_cost_raw"]
        assert city.populations[ResidentClass.POOR] == c_exp["poor_pop"]
        assert city.satisfactions[ResidentClass.POOR] == _frac(c_exp["poor_sat"])

    fl = reg.get_fleet(fl_cfg["fleet_id"])
    f_exp = expected["fleet_after"]
    assert fl.status.value == f_exp["status"]
    assert fl.current_port_id == f_exp["current_port_id"]
    assert fl.arrived_tick == f_exp["arrived_tick"]
    fl_slot = fl.cargo_hold.slot_of("grain")
    assert fl_slot.quantity.raw == f_exp["grain_qty_raw"]
    assert fl_slot.total_cost.raw == f_exp["grain_total_cost_raw"]
