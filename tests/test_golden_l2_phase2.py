"""重播並驗證 L2 階段二 Golden JSON 測試資料（海圖、船隊、貨帳、倉船互搬與全圖貨物守恆）。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    FleetRegistry,
    FleetStatus,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
    fleet_sell_to_market,
    snapshot_global_goods,
    transfer_fleet_to_warehouse,
    verify_global_goods_conservation,
)
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

GOLDEN_DIR = Path(__file__).parent / "golden"


def _frac(pair: list[int]) -> Fraction:
    return Fraction(pair[0], pair[1])


def test_golden_l2_phase2_shipping() -> None:
    golden: dict[str, Any] = json.loads(
        (GOLDEN_DIR / "l2_phase2_shipping.json").read_text("utf-8")
    )
    init = golden["initial_state"]
    money_scale: int = init["money_scale"]
    qty_scale: int = init["qty_scale"]
    tax_rate = _frac(init["trade_tax_rate"])
    default_space = _frac(init["default_good_cargo_space"])
    port_min_stay: int = init["port_min_stay_ticks"]
    min_voyage: int = init["min_voyage_ticks"]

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
    for acct in init["accounts"]:
        ledger.register_account(
            AccountId(AccountType(acct["type"]), acct["id"]),
            Money(raw=acct["initial_raw"], scale=money_scale),
        )

    prof_cfg = init["profile"]
    model = FiveBandPriceModel(
        {
            prof_cfg["good_id"]: GoodPriceProfile(
                base_price=_frac(prof_cfg["base_price"]),
                price_floor=_frac(prof_cfg["price_floor"]),
                price_ceiling=_frac(prof_cfg["price_ceiling"]),
                elasticity=_frac(prof_cfg["elasticity"]),
                band0_width_days=_frac(prof_cfg["band0_width_days"]),
                band1_width_days=_frac(prof_cfg["band1_width_days"]),
                band2_base_width_days=_frac(prof_cfg["band2_base_width_days"]),
                specialty_band2_multiplier=_frac(
                    prof_cfg["specialty_band2_multiplier"]
                ),
                band2_half_swing_ratio=_frac(prof_cfg["band2_half_swing_ratio"]),
                band1_swing_ratio=_frac(prof_cfg["band1_swing_ratio"]),
            )
        }
    )

    gov_acct = AccountId(AccountType.GOV, "gov_world")
    city_warehouses: dict[str, Warehouse] = {}
    markets: dict[str, CityMarket] = {}
    for pid in ("port_a", "port_b"):
        wh = Warehouse(
            WarehouseId(WarehouseOwnerType.CITY, pid, pid),
            qty_scale=qty_scale,
            money_scale=money_scale,
        )
        for item in init["city_cold_start"][pid]:
            wh.initialize_cold_start(
                item["good_id"],
                Quantity(raw=item["qty_raw"], scale=qty_scale),
                Money(raw=item["base_price_raw"], scale=money_scale),
            )
        city_warehouses[pid] = wh
        markets[pid] = CityMarket(
            city_id=pid,
            city_account=AccountId(AccountType.CITY, pid),
            gov_account=gov_acct,
            city_warehouse=wh,
            ledger=ledger,
            price_model=model,
            trade_tax_rate=tax_rate,
            daily_consumption=DailyConsumptionSnapshot.from_mapping(
                {
                    gid: _frac(v)
                    for gid, v in init["daily_consumption"][pid].items()
                }
            ),
        )

    player_b_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "port_b", "player_1"),
        qty_scale=qty_scale,
        money_scale=money_scale,
    )
    all_warehouses = (city_warehouses["port_a"], city_warehouses["port_b"], player_b_wh)

    ship_types = {
        tid: ShipTypeSpec(
            ship_type_id=tid,
            speed_cells_per_tick=_frac(scfg["speed_cells_per_tick"]),
            cargo_capacity=_frac(scfg["cargo_capacity"]),
            crew_wage_per_day=_frac(scfg["crew_wage_per_day"]),
        )
        for tid, scfg in init["ship_types"].items()
    }
    fl_cfg = init["fleet"]
    registry = FleetRegistry(qty_scale=qty_scale, money_scale=money_scale)
    main_fleet = registry.create_fleet(
        fl_cfg["fleet_id"],
        owner_account=AccountId(AccountType(fl_cfg["owner"][0]), fl_cfg["owner"][1]),
        port_id=fl_cfg["port_id"],
        ships=tuple(
            Ship(s["ship_id"], ship_types[s["ship_type_id"]]) for s in fl_cfg["ships"]
        ),
        sea_chart=chart,
    )

    before_global = snapshot_global_goods(
        warehouses=all_warehouses, fleets=registry.list_fleets(), qty_scale=qty_scale
    )

    route_path_observed: tuple[str, ...] = ()
    eta_observed = 0
    for op in golden["operations"]:
        kind = op["op"]
        if kind == "fleet_buy":
            fleet_buy_from_market(
                fleet=registry.get_fleet(op["fleet_id"]),
                market=markets[op["port_id"]],
                round_index=op["round"],
                current_tick=op["tick"],
                good_id=op["good_id"],
                quantity=Quantity(raw=op["qty_raw"], scale=qty_scale),
                default_good_cargo_space=default_space,
            )
        elif kind == "depart":
            voy = registry.depart_fleet(
                fleet_id=op["fleet_id"],
                destination_port_id=op["destination_port_id"],
                sea_chart=chart,
                current_tick=op["tick"],
                port_min_stay_ticks=port_min_stay,
                min_voyage_ticks=min_voyage,
            )
            route_path_observed = voy.route.node_path
            eta_observed = voy.eta_ticks
        elif kind == "advance_ticks":
            for t in range(op["from_tick"], op["to_tick"] + 1):
                for fl in registry.list_fleets():
                    fl.advance_voyage_tick(
                        current_tick=t, min_voyage_ticks=min_voyage
                    )
        elif kind == "transfer_to_player_wh":
            transfer_fleet_to_warehouse(
                fleet=registry.get_fleet(op["fleet_id"]),
                warehouse=player_b_wh,
                good_id=op["good_id"],
                quantity=Quantity(raw=op["qty_raw"], scale=qty_scale),
            )
        elif kind == "fleet_sell":
            fleet_sell_to_market(
                fleet=registry.get_fleet(op["fleet_id"]),
                market=markets[op["port_id"]],
                round_index=op["round"],
                good_id=op["good_id"],
                quantity=Quantity(raw=op["qty_raw"], scale=qty_scale),
            )
        elif kind == "split_fleet":
            registry.split_fleet(
                source_fleet_id=op["source_fleet_id"],
                new_fleet_id=op["new_fleet_id"],
                moved_ship_ids=tuple(op["moved_ship_ids"]),
                cargo_transfers={
                    gid: Quantity(raw=raw, scale=qty_scale)
                    for gid, raw in op["cargo_transfers"].items()
                },
                default_good_cargo_space=default_space,
            )
        else:
            raise AssertionError(f"Unknown op: {kind}")

    expected = golden["expected_result"]
    assert list(route_path_observed) == expected["route_node_path"]
    assert main_fleet.speed_cells_per_tick == _frac(expected["mixed_speed"])
    assert eta_observed == expected["eta_ticks"]
    assert main_fleet.status is FleetStatus.DOCKED
    assert main_fleet.current_port_id == expected["arrived_port"]
    assert main_fleet.arrived_tick == expected["arrived_tick"]

    actual_balances = {
        f"{acct.account_type.value}:{acct.entity_id}": ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
    }
    assert actual_balances == expected["final_balances_raw"]

    wh_checks = {
        "city_port_a": city_warehouses["port_a"],
        "city_port_b": city_warehouses["port_b"],
        "player_port_b": player_b_wh,
    }
    for key, wh in wh_checks.items():
        slot = wh.slot_of("grain")
        assert {
            "qty_raw": slot.quantity.raw,
            "total_cost_raw": slot.total_cost.raw,
        } == expected["warehouses_grain"][key]

    for fid, f_exp in expected["fleets_grain"].items():
        fl = registry.get_fleet(fid)
        slot = fl.cargo_hold.slot_of("grain")
        assert fl.speed_cells_per_tick == _frac(f_exp["speed"])
        assert slot.quantity.raw == f_exp["qty_raw"]
        assert slot.total_cost.raw == f_exp["total_cost_raw"]

    money_rep = ledger.verify_conservation()
    assert money_rep.imbalance.raw == expected["money_imbalance_raw"]

    after_global = snapshot_global_goods(
        warehouses=all_warehouses, fleets=registry.list_fleets(), qty_scale=qty_scale
    )
    goods_rep = verify_global_goods_conservation(
        before_totals=before_global, after_totals=after_global, qty_scale=qty_scale
    )
    assert sum(r.imbalance.raw for r in goods_rep.records) == expected["global_goods_imbalance_raw"]
