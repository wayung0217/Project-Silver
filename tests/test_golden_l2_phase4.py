"""重播並驗證 L2 階段四 Golden JSON 測試資料（跨城散商 AI 三城兩船 72 tick）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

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
from silver_sim.trader_ai import TraderAIConfig, TrampTraderAI
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def test_golden_l2_phase4_trader_ai() -> None:
    golden: dict[str, Any] = json.loads(
        (GOLDEN_DIR / "l2_phase4_trader_ai.json").read_text("utf-8")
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
    gov_acct = AccountId(AccountType.GOV, init["gov_id"])
    ledger.register_account(gov_acct, Money.zero(money_scale))

    profiles = {
        gid: GoodPriceProfile(
            base_price=_frac(p_cfg["base_price"]),
            price_floor=_frac(p_cfg["price_floor"]),
            price_ceiling=_frac(p_cfg["price_ceiling"]),
            elasticity=_frac(p_cfg["elasticity"]),
            band0_width_days=_frac(p_cfg["band0_width_days"]),
            band1_width_days=_frac(p_cfg["band1_width_days"]),
            band2_base_width_days=_frac(p_cfg["band2_base_width_days"]),
            specialty_band2_multiplier=_frac(p_cfg["specialty_band2_multiplier"]),
            band2_half_swing_ratio=_frac(p_cfg["band2_half_swing_ratio"]),
            band1_swing_ratio=_frac(p_cfg["band1_swing_ratio"]),
        )
        for gid, p_cfg in init["profiles"].items()
    }
    model = FiveBandPriceModel(profiles)
    tracked_goods = tuple(sorted(profiles.keys()))

    sim_cfg = CitySimulationConfig(
        money_scale=money_scale,
        qty_scale=qty_scale,
        trade_tax_rate=tax_rate,
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption={
            ResidentClass.POOR: {
                gid: _frac(pair) for gid, pair in init["per_capita_poor"].items()
            }
        },
        necessity_shortage_penalties={
            ResidentClass.POOR: {"grain": Fraction(10, 1)}
        },
        consumer_good_bonuses={
            ResidentClass.POOR: {"jewelry": Fraction(10, 1)}
        },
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
    for cid, c_cfg in init["cities"].items():
        c_acct = AccountId(AccountType.CITY, cid)
        ledger.register_account(c_acct, Money.zero(money_scale))
        wh_reg = WarehouseRegistry(qty_scale=qty_scale, money_scale=money_scale)
        wid = WarehouseId(WarehouseOwnerType.CITY, cid, cid)
        c_wh = wh_reg.create_warehouse(wid)
        for gid, whole in c_cfg["stocks_whole"].items():
            if whole > 0:
                c_wh.initialize_cold_start(
                    gid,
                    Quantity.from_whole(whole, qty_scale),
                    Money.from_whole(10, money_scale),
                )
        ws_objs = tuple(
            WorkshopState(
                workshop_id=w_cfg["id"],
                owner_account=c_acct,
                warehouse_id=wid,
                worker_class=ResidentClass.POOR,
                active_workers=w_cfg["workers"],
                max_workers=w_cfg["workers"],
                is_mothballed=False,
                output_good_id=w_cfg["good"],
                full_output_qty=Quantity.from_whole(w_cfg["output_whole"], qty_scale),
            )
            for w_cfg in c_cfg["workshops"]
        )
        cities[cid] = SingleCitySimulation(
            city_id=cid,
            config=sim_cfg,
            price_model=model,
            tracked_goods=tracked_goods,
            specialty_goods=frozenset(c_cfg["specialty"]),
            initial_populations={ResidentClass.POOR: c_cfg["poor_pop"]},
            initial_satisfactions={ResidentClass.POOR: _frac(c_cfg["poor_sat"])},
            housing_buildings=(
                HousingBuildingSpec(
                    f"h_{cid}", c_acct, beds=c_cfg["beds"], location_score=100
                ),
            ),
            workshops=ws_objs,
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
    trader_accounts: list[AccountId] = []
    for t_cfg in init["traders"]:
        tr_acct = AccountId(AccountType.TRADER, t_cfg["trader_id"])
        ledger.register_account(
            tr_acct, Money.from_whole(t_cfg["initial_balance_whole"], money_scale)
        )
        trader_accounts.append(tr_acct)
        reg.create_fleet(
            t_cfg["fleet_id"],
            owner_account=tr_acct,
            port_id=t_cfg["start_port"],
            ships=(Ship(t_cfg["ship_id"], ship_type),),
            sea_chart=chart,
        )

    ai_cfg = init["trader_ai_config"]
    ai = TrampTraderAI(
        config=TraderAIConfig(
            min_dispatch_profit=_frac(ai_cfg["min_dispatch_profit"]),
            min_dispatch_roi=_frac(ai_cfg["min_dispatch_roi"]),
            idle_recheck_ticks=ai_cfg["idle_recheck_ticks"],
            hop_discount_step=_frac(ai_cfg["hop_discount_step"]),
            min_discount_floor_ratio=_frac(ai_cfg["min_discount_floor_ratio"]),
            max_cargo_hops=ai_cfg["max_cargo_hops"],
            max_cargo_hold_ticks=ai_cfg["max_cargo_hold_ticks"],
        )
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
        trader_ai_handler=ai,
    )

    exp = golden["expected_result"]
    for _ in range(init["days_to_run"]):
        day_rep = world.advance_day()
        assert day_rep.settlement.money_conservation.imbalance.raw == exp[
            "money_imbalance_raw"
        ]
        for rec in day_rep.settlement.global_goods_conservation.records:
            assert rec.imbalance.raw == exp["global_goods_imbalance_raw"]

    assert world.current_tick == exp["total_ticks"]
    assert world.current_day == exp["total_days"]

    actual_balances = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
    }
    assert actual_balances == exp["final_balances_raw"]

    actual_mins = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.min_balance_of(acct).raw
        for acct in trader_accounts
    }
    assert actual_mins == exp["min_balances_raw"]

    for cid, c_exp in exp["cities_after"].items():
        city = cities[cid]
        assert city.city_warehouse.quantity_of("grain").raw == c_exp["grain_qty_raw"]
        assert city.city_warehouse.quantity_of("jewelry").raw == c_exp["jewelry_qty_raw"]
        assert city.populations[ResidentClass.POOR] == c_exp["poor_pop"]
        assert city.satisfactions[ResidentClass.POOR] == _frac(c_exp["poor_sat"])

    for fid, fl_exp in exp["fleets_after"].items():
        fl = reg.get_fleet(fid)
        assert fl.status.value == fl_exp["status"]
        assert fl.current_port_id == fl_exp["current_port_id"]
        assert fl.arrived_tick == fl_exp["arrived_tick"]
        assert fl.cargo_hold.quantity_of("grain").raw == fl_exp["grain_qty_raw"]
        assert fl.cargo_hold.quantity_of("jewelry").raw == fl_exp["jewelry_qty_raw"]

    tel = ai.telemetry
    assert {
        "decision_evaluations": tel.decision_evaluations,
        "idle_cooldown_skips": tel.idle_cooldown_skips,
        "quick_reject_skips": tel.quick_reject_skips,
        "trade_dispatches": tel.trade_dispatches,
        "reposition_dispatches": tel.reposition_dispatches,
        "stop_loss_local_liquidations": tel.stop_loss_local_liquidations,
        "stop_loss_relocation_dispatches": tel.stop_loss_relocation_dispatches,
    } == exp["telemetry"]
