"""Godot 移植專項 M5 批次二黃金檔產生器：world.gd ＋ world_builder.gd。

以凍結 Python 核心 silver_sim.world 與 silver_sim.world_data 為唯一黃金基準，
產出 godot/tests/golden/m5_world_16city.json：
1. scenario_16city_14d：層一真實 16 城 14 天（336 ticks）跨語言 0 raw 精確對帳，
   啟用完整生產規則（含 Top-K 路線分散抽籤），匯出 4 組開局／抽籤排程注入表與
   Day 0 / 1 / 7 / 14 全圖 16 城、全帳本、66+ 船隊、16 城雙分部／公庫損益與雙重守恆；
2. scenario_16city_2d_no_dispersion：層一真實 16 城 2 天（48 ticks）關閉 Top-K 分散對照，
   僅注入 3 組開局排程（零抽籤注入），驗證 Day 2 全量 0 raw 對帳；
3. scenario_player_ops：多城玩家完整操作 API 閉環（買賣市場、倉船互搬、船隊拆併、
   自動航線＋淺港駁船＋手動修船、造船四態下單／同 tick 退單／籌料急單統銷／籌料退單／完工領船），
   全程零誤差與結尾三大會計對帳全 0。

用法：
  PYTHONPATH=src python3 scripts/godot_golden_m5_world.py
"""

from __future__ import annotations

import argparse
from dataclasses import replace
from fractions import Fraction
import json
from pathlib import Path
import sys
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))
SRC_DIR = REPO_ROOT / "src"
if str(SRC_DIR) not in sys.path:
    sys.path.insert(0, str(SRC_DIR))

from silver_sim.accounting import AccountingEngine, PnLBucket
from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import Fleet, Ship
from silver_sim.ledger import AccountId, AccountType
from silver_sim.shipbuilding import ShipbuildingOrder
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world import MultiCityWorld
from silver_sim.world_data import BuiltWorld, build_world_from_data, load_world_data

DATA_DIR = REPO_ROOT / "data"
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m5_world_16city.json"

SCHEMA_VERSION = 1
SOURCE_TAG = "l4d-accepted"
MAIN_DAYS = 14
MAIN_MILESTONE_DAYS = frozenset({0, 1, 7, 14})
NO_DISP_DAYS = 2

PLAYER_ENTITY_ID = "p1"
PLAYER_INIT_CASH_RAW = 5_000_000
PLAYER_FLEET_COASTAL = "pf_coastal"
PLAYER_FLEET_OCEAN = "pf_ocean"
PLAYER_FLEET_SPLIT = "pf_split"
PLAYER_SHIP_C1 = "p_ship_c1"
PLAYER_SHIP_C2 = "p_ship_c2"
PLAYER_SHIP_D1 = "p_ship_d1"
DEEP_PORT_ID = "busan"
SHALLOW_PORT_ID = "yuegang"


def _bf_pair(v: Fraction) -> list[str]:
    return [str(v.numerator), str(v.denominator)]


def _acct_key(a: AccountId) -> str:
    return f"{a.account_type.value}:{a.entity_id}"


def _bucket_raw(b: PnLBucket) -> dict[str, int]:
    return {
        "total_revenue_raw": b.total_revenue_raw,
        "cogs_raw": b.cogs_raw,
        "total_opex_raw": b.total_opex_raw,
        "operating_net_profit_raw": b.operating_net_profit_raw,
        "total_capex_raw": b.total_capex_raw,
        "land_rent_income_raw": b.land_rent_income_raw,
        "city_tax_income_raw": b.city_tax_income_raw,
        "rent_income_raw": b.rent_income_raw,
        "land_rent_raw": b.land_rent_raw,
        "capex_housing_raw": b.capex_housing_raw,
        "capex_workshop_raw": b.capex_workshop_raw,
    }


def _snapshot_world_state(
    built: BuiltWorld,
    world: MultiCityWorld,
    last_day_report: Any = None,
) -> dict[str, Any]:
    led = world.ledger
    acct_eng: AccountingEngine | None = world.accounting_engine
    assert acct_eng is not None

    cities_out: dict[str, Any] = {}
    for cid in world.list_city_ids():
        sim = world.get_city(cid)
        wh = sim.city_warehouse
        pops = {cls.value: int(pop) for cls, pop in sim.populations.items()}
        ws_rows = []
        for ws in sorted(sim.workshops, key=lambda item: item.workshop_id):
            ws_rows.append(
                {
                    "workshop_id": ws.workshop_id,
                    "active_workers": int(ws.active_workers),
                    "max_workers": int(ws.max_workers),
                    "is_mothballed": bool(ws.is_mothballed),
                    "capacity_ratio": _bf_pair(ws.effective_capacity_ratio),
                }
            )
        stocks = {
            gid: int(wh.quantity_of(gid).raw)
            for gid in sorted(wh.list_goods())
            if wh.quantity_of(gid).raw > 0
        }
        current_px = {
            gid: _bf_pair(sim.market.current_price(gid))
            for gid in sorted(g.good_id for g in built.bundle.active_goods())
        }
        cities_out[cid] = {
            "populations": pops,
            "total_beds": int(sim.total_beds),
            "workshops": ws_rows,
            "warehouse_stocks_raw": stocks,
            "current_prices": current_px,
        }

    balances_raw: dict[str, int] = {}
    for acct in led.list_accounts():
        balances_raw[_acct_key(acct)] = int(led.balance_of(acct).raw)

    fleets_out: dict[str, Any] = {}
    for fl in world.fleet_registry.list_fleets():
        cargo_raw = {
            gid: int(fl.cargo_hold.quantity_of(gid).raw)
            for gid in sorted(fl.cargo_hold.list_active_goods())
            if fl.cargo_hold.quantity_of(gid).raw > 0
        }
        ships_out = [
            {
                "ship_id": sh.ship_id,
                "current_hull_raw": int(sh.current_hull_raw) if sh.current_hull_raw is not None else 0,
            }
            for sh in fl.ships
        ]
        fleets_out[fl.fleet_id] = {
            "status": fl.status.value,
            "current_port_id": fl.current_port_id,
            "arrived_tick": int(fl.arrived_tick),
            "repair_complete_tick": int(fl.repair_complete_tick),
            "min_depart_tick_floor": int(fl.min_depart_tick_floor),
            "ships": ships_out,
            "cargo_raw": cargo_raw,
            "ex_tax_value_raw": int(fl.cargo_hold.total_ex_tax_inventory_value_raw()),
        }

    cash_recon = acct_eng.verify_cash_reconciliation(world)
    fleet_recon = acct_eng.verify_fleet_to_owner_reconciliation(world)
    lord_recon = acct_eng.verify_city_lord_division_reconciliation(world)

    lord_divs: dict[str, Any] = {}
    treasuries: dict[str, Any] = {}
    for cid in world.list_city_ids():
        cl_acct = built.city_lord_accounts.get(cid)
        if cl_acct is not None:
            ws_b = acct_eng._city_lord_workshop_buckets.get(cl_acct, PnLBucket())
            h_b = acct_eng._city_lord_housing_buckets.get(cl_acct, PnLBucket())
            tot_b = acct_eng.account_bucket_of(cl_acct)
            lord_divs[cid] = {
                "workshop_pnl": _bucket_raw(ws_b),
                "housing_pnl": _bucket_raw(h_b),
                "total_pnl": _bucket_raw(tot_b),
                "min_balance_raw": int(led.min_balance_of(cl_acct).raw),
            }
        ct_acct = built.city_treasury_accounts.get(cid)
        if ct_acct is not None:
            tr_b = acct_eng.account_bucket_of(ct_acct)
            treasuries[cid] = {
                "balance_raw": int(led.balance_of(ct_acct).raw),
                "land_rent_income_raw": int(tr_b.land_rent_income_raw),
                "city_tax_income_raw": int(tr_b.city_tax_income_raw),
                "total_revenue_raw": int(tr_b.total_revenue_raw),
            }

    out: dict[str, Any] = {
        "tick_index": int(world.current_tick),
        "day_index": int(world.current_day),
        "cities": cities_out,
        "ledger_balances_raw": balances_raw,
        "fleets": fleets_out,
        "accounting": {
            "cash_recon_max_diff_raw": int(cash_recon.max_abs_diff_raw),
            "fleet_recon_max_diff_raw": int(fleet_recon.max_abs_diff_raw),
            "lord_div_recon_max_diff_raw": int(lord_recon.max_abs_diff_raw),
            "city_lord_divisions": lord_divs,
            "city_treasuries": treasuries,
        },
    }
    if last_day_report is not None:
        out["conservation"] = {
            "money_imbalance_raw": int(last_day_report.settlement.money_conservation.imbalance.raw),
            "goods_all_conserved": all(
                r.imbalance.raw == 0
                for r in last_day_report.settlement.global_goods_conservation.records
            ),
        }
    return out


def _build_16city_scenario(
    *,
    days: int,
    milestone_days: frozenset[int],
    disable_dispersion: bool,
) -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR, validate=True)
    if disable_dispersion:
        bundle = replace(
            bundle,
            rules=replace(bundle.rules, trader_enable_top_k_route_dispersion=False),
        )
    built = build_world_from_data(bundle)
    world = built.world

    dispersion_picks: dict[str, int] = {}
    if not disable_dispersion:
        orig_select = built.trader_ai._select_dispersed_candidate_index

        def _wrapped_select(
            *,
            fleet_id: str,
            port_id: str,
            current_tick: int,
            salt: str,
            scores: list[Fraction],
        ) -> tuple[int, bool]:
            chosen, was_disp = orig_select(
                fleet_id=fleet_id,
                port_id=port_id,
                current_tick=current_tick,
                salt=salt,
                scores=scores,
            )
            best_score = scores[0] if scores else Fraction(0)
            eligible_cnt = 0
            if (
                built.trader_ai._config.enable_top_k_route_dispersion
                and built.trader_ai._config.dispersion_top_k > 1
                and len(scores) > 1
                and best_score > 0
            ):
                min_score = best_score * built.trader_ai._config.dispersion_score_min_ratio
                eligible_cnt = sum(
                    1
                    for idx in range(min(len(scores), built.trader_ai._config.dispersion_top_k))
                    if scores[idx] >= min_score
                )
            if eligible_cnt > 1:
                pick_key = f"{salt}|{fleet_id}|{port_id}|{current_tick}"
                dispersion_picks[pick_key] = int(chosen)
            return (chosen, was_disp)

        built.trader_ai._select_dispersed_candidate_index = _wrapped_select  # type: ignore[method-assign]

    ce_phases = {
        str(k): int(v) for k, v in sorted(built.city_expansion_engine.city_phases().items())
    }
    adv_phases = {
        str(k): int(v) for k, v in sorted(built.trader_ai._advisor_owner_phase.items())
    }

    snapshots: dict[str, Any] = {}
    if 0 in milestone_days:
        snapshots["0"] = _snapshot_world_state(built, world, None)

    for d in range(1, days + 1):
        rep = world.advance_day()
        assert rep.settlement.money_conservation.imbalance.raw == 0
        assert all(r.imbalance.raw == 0 for r in rep.settlement.global_goods_conservation.records)
        if d in milestone_days:
            snapshots[str(d)] = _snapshot_world_state(built, world, rep)

    init_starts = {
        str(k): int(v) for k, v in sorted(built.trader_ai._initial_start_tick.items())
    }
    out: dict[str, Any] = {
        "days": days,
        "disable_dispersion": disable_dispersion,
        "milestone_days": sorted(milestone_days),
        "schedules": {
            "city_expansion_phases": ce_phases,
            "advisor_owner_phases": adv_phases,
            "initial_start_ticks": init_starts,
        },
        "day_snapshots": snapshots,
    }
    if not disable_dispersion:
        out["schedules"]["dispersion_picks"] = {
            k: dispersion_picks[k] for k in sorted(dispersion_picks.keys())
        }
    return out


def _serialize_order(o: ShipbuildingOrder) -> dict[str, Any]:
    return {
        "order_id": o.order_id,
        "port_id": o.port_id,
        "ship_type_id": o.ship_type_id,
        "status": o.status.value,
        "prepaid_price_raw": int(o.prepaid_price_raw),
        "ordnance_outsourcing_cost_raw": int(o.ordnance_outsourcing_cost_raw),
        "spent_material_cost_raw": int(o.spent_material_cost_raw),
        "total_build_days": int(o.total_build_days),
        "remaining_build_days": int(o.remaining_build_days),
        "claimed_fleet_id": o.claimed_fleet_id,
        "claimed_ship_id": o.claimed_ship_id,
        "physical_received_raw": {k: int(v) for k, v in sorted(o.physical_received_raw.items())},
    }


def _snapshot_player_state(world: MultiCityWorld, player_acct: AccountId) -> dict[str, Any]:
    led = world.ledger
    wh_deep = world.get_player_warehouse(DEEP_PORT_ID, PLAYER_ENTITY_ID)
    wh_deep_stocks: dict[str, int] = {}
    if wh_deep is not None:
        wh_deep_stocks = {
            gid: int(wh_deep.quantity_of(gid).raw)
            for gid in sorted(wh_deep.list_goods())
            if wh_deep.quantity_of(gid).raw > 0
        }
    p_fleets: dict[str, Any] = {}
    for fl in world.fleet_registry.list_fleets():
        if fl.owner_account != player_acct:
            continue
        p_fleets[fl.fleet_id] = {
            "status": fl.status.value,
            "current_port_id": fl.current_port_id,
            "arrived_tick": int(fl.arrived_tick),
            "repair_complete_tick": int(fl.repair_complete_tick),
            "min_depart_tick_floor": int(fl.min_depart_tick_floor),
            "ships": [
                {
                    "ship_id": sh.ship_id,
                    "ship_type_id": sh.ship_type.ship_type_id,
                    "current_hull_raw": int(sh.current_hull_raw) if sh.current_hull_raw is not None else 0,
                }
                for sh in fl.ships
            ],
            "cargo_raw": {
                gid: int(fl.cargo_hold.quantity_of(gid).raw)
                for gid in sorted(fl.cargo_hold.list_active_goods())
                if fl.cargo_hold.quantity_of(gid).raw > 0
            },
        }
    return {
        "tick_index": int(world.current_tick),
        "day_index": int(world.current_day),
        "player_cash_raw": int(led.balance_of(player_acct).raw),
        "deep_dockyard_cash_raw": int(led.balance_of(AccountId(AccountType.DOCKYARD, "world_dockyard")).raw),
        "fuzhou_treasury_cash_raw": int(led.balance_of(AccountId(AccountType.CITY_TREASURY, DEEP_PORT_ID)).raw),
        "yuegang_lighterage_cash_raw": int(led.balance_of(AccountId(AccountType.LIGHTERAGE, "world_lighterage")).raw),
        "player_wh_fuzhou_raw": wh_deep_stocks,
        "player_fleets": p_fleets,
        "orders": [
            _serialize_order(o)
            for o in sorted(world.list_shipbuilding_orders(buyer_account=player_acct), key=lambda item: item.order_id)
        ],
    }


def _build_player_ops_scenario() -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR, validate=True)
    built = build_world_from_data(
        bundle,
        city_expansion_enabled_override=False,
        pirate_director_enabled_override=False,
    )
    world = built.world
    # 停用散商 AI 以隔離驗證玩家全套操作 API 與雙邊會計準確度
    world.set_trader_ai_handler(None)

    m_scale = world.config.money_scale
    q_scale = world.config.qty_scale
    p_acct = AccountId(AccountType.PLAYER, PLAYER_ENTITY_ID)
    world.ledger.register_account(p_acct, Money(raw=PLAYER_INIT_CASH_RAW, scale=m_scale))

    fuzhou_sim = world.get_city(DEEP_PORT_ID)
    yuegang_sim = world.get_city(SHALLOW_PORT_ID)
    fuzhou_sim.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, DEEP_PORT_ID, PLAYER_ENTITY_ID)
    )
    yuegang_sim.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, SHALLOW_PORT_ID, PLAYER_ENTITY_ID)
    )

    hull_scale = built.hull_repair_config.hull_scale if built.hull_repair_config is not None else 1000
    st_shallow = built.ship_types["niaochuan"]
    st_deep = built.ship_types["fuchuan"]
    world.fleet_registry.create_fleet(
        PLAYER_FLEET_COASTAL,
        owner_account=p_acct,
        port_id=DEEP_PORT_ID,
        ships=(
            Ship(ship_id=PLAYER_SHIP_C1, ship_type=st_shallow, hull_scale=hull_scale),
            Ship(ship_id=PLAYER_SHIP_C2, ship_type=st_shallow, hull_scale=hull_scale),
        ),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    world.fleet_registry.create_fleet(
        PLAYER_FLEET_OCEAN,
        owner_account=p_acct,
        port_id=DEEP_PORT_ID,
        ships=(
            Ship(ship_id=PLAYER_SHIP_D1, ship_type=st_deep, hull_scale=hull_scale),
        ),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    acct_eng = world.accounting_engine
    assert acct_eng is not None
    acct_eng.capture_initial_baselines(world)

    steps: dict[str, Any] = {}

    # Step A：手動買貨、卸入玩家倉、自玩家倉回裝、直接賣出市場
    world.player_buy_for_fleet(
        fleet_id=PLAYER_FLEET_COASTAL,
        good_id="salt",
        quantity=Quantity(raw=5000, scale=q_scale),
    )
    world.player_unload_to_warehouse(
        fleet_id=PLAYER_FLEET_COASTAL,
        good_id="salt",
        quantity=Quantity(raw=2000, scale=q_scale),
    )
    world.player_load_from_warehouse(
        fleet_id=PLAYER_FLEET_COASTAL,
        good_id="salt",
        quantity=Quantity(raw=1000, scale=q_scale),
    )
    world.player_sell_from_fleet(
        fleet_id=PLAYER_FLEET_COASTAL,
        good_id="salt",
        quantity=Quantity(raw=1000, scale=q_scale),
    )
    steps["after_manual_trade_and_wh"] = _snapshot_player_state(world, p_acct)

    # Step B：船隊拆分與合併（驗證 retire_fleets_for_reorg 與自動航線清除）
    world.player_split_fleet(
        source_fleet_id=PLAYER_FLEET_COASTAL,
        new_fleet_id=PLAYER_FLEET_SPLIT,
        moved_ship_ids=(PLAYER_SHIP_C2,),
        cargo_transfers={"salt": Quantity(raw=1000, scale=q_scale)},
    )
    steps["after_split"] = _snapshot_player_state(world, p_acct)

    world.player_merge_fleets(
        target_fleet_id=PLAYER_FLEET_COASTAL,
        source_fleet_id=PLAYER_FLEET_SPLIT,
    )
    steps["after_merge"] = _snapshot_player_state(world, p_acct)

    # Step C：雙港自動循環航線＋深吃水進淺港駁船＋暫停／恢復＋停船後手動進塢修船
    auto_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=DEEP_PORT_ID,
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="timber",
                        quantity=Quantity(raw=4000, scale=q_scale),
                    ),
                ),
            ),
            AutoRouteStop(
                port_id=SHALLOW_PORT_ID,
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="timber",
                        quantity=None,
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
        enabled=True,
        auto_repair_enabled=False,
    )
    world.set_player_auto_route(PLAYER_FLEET_OCEAN, auto_route)
    world.pause_player_auto_route(PLAYER_FLEET_OCEAN)
    world.advance_tick()
    assert world.fleet_registry.get_fleet(PLAYER_FLEET_OCEAN).current_port_id == DEEP_PORT_ID
    world.resume_player_auto_route(PLAYER_FLEET_OCEAN)

    # 推進整日與後續 tick 直至 pf_ocean 完成去淺港賣貨再返抵 fuzhou
    ticks_autoroute = 0
    seen_shallow = False
    while True:
        world.advance_tick()
        ticks_autoroute += 1
        fl_o = world.fleet_registry.get_fleet(PLAYER_FLEET_OCEAN)
        if fl_o.current_port_id == SHALLOW_PORT_ID:
            seen_shallow = True
        if seen_shallow and fl_o.status.value == "docked" and fl_o.current_port_id == DEEP_PORT_ID:
            break
    world.clear_player_auto_route(PLAYER_FLEET_OCEAN)

    repair_quote = world.quote_fleet_repair(fleet_id=PLAYER_FLEET_OCEAN)
    repair_rcpt = world.player_repair_fleet(fleet_id=PLAYER_FLEET_OCEAN)
    steps["after_autoroute_lighterage_repair"] = {
        **_snapshot_player_state(world, p_acct),
        "ticks_autoroute": ticks_autoroute,
        "repair_quoted_cost_raw": int(repair_quote.total_cost.raw),
        "repair_paid_raw": int(repair_rcpt.net_paid_cost.raw),
    }

    ticks_repair_wait = 0
    while world.fleet_registry.get_fleet(PLAYER_FLEET_OCEAN).is_repairing(world.current_tick):
        world.advance_tick()
        ticks_repair_wait += 1

    # Step D：造船四態（詢價 → 下單 A 同 tick 退單 → 跨港採購 tools 統銷吃單 B ＋退單 → 下單 C 完工領船）
    insp = world.inspect_shipyard(DEEP_PORT_ID)
    sb_quote = world.quote_shipbuilding_order(DEEP_PORT_ID, "niaochuan")

    order_a = world.player_order_ship(
        player_account=p_acct, port_id=DEEP_PORT_ID, ship_type_id="niaochuan"
    )
    cancel_a = world.player_cancel_shipbuilding_order(
        player_account=p_acct, order_id=order_a.order_id
    )
    steps["after_order_a_same_tick_cancel"] = {
        **_snapshot_player_state(world, p_acct),
        "inspect_tier": insp.tier.value,
        "quote_prepaid_raw": int(sb_quote.prepaid_price.raw),
        "cancel_a_refund_raw": int(cancel_a.refund_amount.raw),
        "cancel_a_loss_raw": int(cancel_a.sunk_loss_amount.raw),
    }

    while world.current_tick < world.fleet_registry.get_fleet(PLAYER_FLEET_COASTAL).earliest_departure_tick(world.config.port_min_stay_ticks):
        world.advance_tick()
    world.player_depart_fleet(fleet_id=PLAYER_FLEET_COASTAL, destination_port_id=SHALLOW_PORT_ID)
    ticks_to_shallow = 0
    while world.fleet_registry.get_fleet(PLAYER_FLEET_COASTAL).status.value != "docked":
        world.advance_tick()
        ticks_to_shallow += 1
    world.player_buy_for_fleet(
        fleet_id=PLAYER_FLEET_COASTAL,
        good_id="tools",
        quantity=Quantity(raw=15000, scale=q_scale),
    )
    ticks_wait_shallow = 0
    while world.current_tick < world.fleet_registry.get_fleet(PLAYER_FLEET_COASTAL).earliest_departure_tick(world.config.port_min_stay_ticks):
        world.advance_tick()
        ticks_wait_shallow += 1
    world.player_depart_fleet(fleet_id=PLAYER_FLEET_COASTAL, destination_port_id=DEEP_PORT_ID)
    ticks_to_deep = 0
    while world.fleet_registry.get_fleet(PLAYER_FLEET_COASTAL).status.value != "docked":
        world.advance_tick()
        ticks_to_deep += 1

    order_b = world.player_order_ship(
        player_account=p_acct, port_id=DEEP_PORT_ID, ship_type_id="fuchuan"
    )
    world.advance_tick()  # 啟動為 GATHERING_MATERIALS（掛出 tools 等缺料急單）
    disp_tools = world.get_port_market_sell_display(DEEP_PORT_ID, "tools", exclude_owner=p_acct)
    sell_rep = world.sell_fleet_cargo_at_port(
        fleet_id=PLAYER_FLEET_COASTAL,
        good_id="tools",
        quantity=Quantity(raw=15000, scale=q_scale),
    )
    cancel_b = world.player_cancel_shipbuilding_order(
        player_account=p_acct, order_id=order_b.order_id
    )
    steps["after_order_b_gather_unified_sell_cancel"] = {
        **_snapshot_player_state(world, p_acct),
        "ticks_repair_wait": ticks_repair_wait,
        "ticks_to_shallow": ticks_to_shallow,
        "ticks_wait_shallow": ticks_wait_shallow,
        "ticks_to_deep": ticks_to_deep,
        "tools_display_urgent_qty_raw": int(disp_tools.urgent_remaining_qty.raw),
        "tools_unified_sold_raw": int(sell_rep.total_sold_qty.raw),
        "tools_unified_net_raw": int(sell_rep.total_net_cash_delta.raw),
        "tools_bo_receipt_count": len(sell_rep.buy_order_receipts),
        "cancel_b_refund_raw": int(cancel_b.refund_amount.raw),
        "cancel_b_loss_raw": int(cancel_b.sunk_loss_amount.raw),
    }

    order_c = world.player_order_ship(
        player_account=p_acct,
        port_id=DEEP_PORT_ID,
        ship_type_id="niaochuan",
        target_fleet_id=PLAYER_FLEET_COASTAL,
    )
    days_for_build = 0
    for _ in range(15):
        world.advance_day()
        days_for_build += 1
        cur_oc = next(
            o for o in world.list_shipbuilding_orders(buyer_account=p_acct) if o.order_id == order_c.order_id
        )
        if cur_oc.status.value == "ready_for_pickup":
            break

    claim_res = world.player_claim_shipbuilding_order(
        player_account=p_acct,
        order_id=order_c.order_id,
        target_fleet_id=PLAYER_FLEET_COASTAL,
    )
    last_rep = world.advance_day()
    assert last_rep.settlement.money_conservation.imbalance.raw == 0
    assert all(r.imbalance.raw == 0 for r in last_rep.settlement.global_goods_conservation.records)

    cash_recon = acct_eng.verify_cash_reconciliation(world)
    fleet_recon = acct_eng.verify_fleet_to_owner_reconciliation(world)
    lord_recon = acct_eng.verify_city_lord_division_reconciliation(world)
    assert cash_recon.max_abs_diff_raw == 0
    assert fleet_recon.max_abs_diff_raw == 0
    assert lord_recon.max_abs_diff_raw == 0

    steps["after_order_c_claim_and_settle"] = {
        **_snapshot_player_state(world, p_acct),
        "days_for_build": days_for_build,
        "claimed_ship_id": claim_res.ship_id,
        "claimed_fleet_id": claim_res.fleet_id,
        "cash_recon_max_diff_raw": int(cash_recon.max_abs_diff_raw),
        "fleet_recon_max_diff_raw": int(fleet_recon.max_abs_diff_raw),
        "lord_div_recon_max_diff_raw": int(lord_recon.max_abs_diff_raw),
        "money_imbalance_raw": int(last_rep.settlement.money_conservation.imbalance.raw),
        "goods_all_conserved": all(
            r.imbalance.raw == 0 for r in last_rep.settlement.global_goods_conservation.records
        ),
    }

    return {
        "player_id": PLAYER_ENTITY_ID,
        "player_init_cash_raw": PLAYER_INIT_CASH_RAW,
        "deep_port_id": DEEP_PORT_ID,
        "shallow_port_id": SHALLOW_PORT_ID,
        "steps": steps,
    }


def build_golden() -> dict[str, Any]:
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "scenario_16city_14d": _build_16city_scenario(
            days=MAIN_DAYS,
            milestone_days=MAIN_MILESTONE_DAYS,
            disable_dispersion=False,
        ),
        "scenario_16city_2d_no_dispersion": _build_16city_scenario(
            days=NO_DISP_DAYS,
            milestone_days=frozenset({NO_DISP_DAYS}),
            disable_dispersion=True,
        ),
        "scenario_player_ops": _build_player_ops_scenario(),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="產生 M5 批次二 world 黃金檔")
    parser.add_argument("--summary", action="store_true", help="印出各場景關鍵計數")
    args = parser.parse_args()

    golden = build_golden()
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    rendered = json.dumps(golden, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
    OUTPUT_PATH.write_bytes(rendered.encode("utf-8"))

    if args.summary:
        s14 = golden["scenario_16city_14d"]
        s2 = golden["scenario_16city_2d_no_dispersion"]
        sp = golden["scenario_player_ops"]
        d14 = s14["day_snapshots"]["14"]
        print(f"已寫出 {OUTPUT_PATH}（{len(rendered)} 位元組）")
        print(
            f"  16city_14d: picks={len(s14['schedules']['dispersion_picks'])}, "
            f"fleets_d14={len(d14['fleets'])}, "
            f"cash_diff={d14['accounting']['cash_recon_max_diff_raw']}, "
            f"fleet_diff={d14['accounting']['fleet_recon_max_diff_raw']}, "
            f"lord_diff={d14['accounting']['lord_div_recon_max_diff_raw']}"
        )
        print(
            f"  16city_2d_no_disp: fleets_d2={len(s2['day_snapshots']['2']['fleets'])}, "
            f"cash_diff={s2['day_snapshots']['2']['accounting']['cash_recon_max_diff_raw']}"
        )
        fin = sp["steps"]["after_order_c_claim_and_settle"]
        print(
            f"  player_ops: cash={fin['player_cash_raw']}, "
            f"tools_bo={sp['steps']['after_order_b_gather_unified_sell_cancel']['tools_bo_receipt_count']}, "
            f"cash_diff={fin['cash_recon_max_diff_raw']}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
