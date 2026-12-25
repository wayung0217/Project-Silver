"""《白銀世紀》L4B.2 報表共用萃取工具（駁船遙測、動態船型生態、獨立會計損益與記體積度量）。

設計規範：
- 嚴禁硬編碼任何 `ship_type_id` 或假設船型總數，全程由 `bundle.ship_types` 與 `world` 動態彙整。
- 計算 `AccountingEngine` 記憶體開銷時採 O(1)/O(帳戶+群組) 靜態物件圖大小統計，不在模擬主迴圈使用 `tracemalloc`。
"""

from __future__ import annotations

import sys
from collections.abc import Mapping
from enum import Enum
from typing import TYPE_CHECKING, Any

from silver_sim.ledger import AccountType, Ledger
from silver_sim.world import MultiCityWorld

if TYPE_CHECKING:
    from silver_sim.trader_ai import FleetAITelemetry
    from silver_sim.world_data import BuiltWorld, WorldDataBundle

PERCENT_MULTIPLIER = 100.0
BYTES_PER_MIB = 1024.0 * 1024.0
MONEY_ROUND_DIGITS = 2
PCT_ROUND_DIGITS = 1
RATIO_ROUND_DIGITS = 2
MEMORY_MB_ROUND_DIGITS = 4


def estimate_accounting_engine_memory_bytes(engine: Any) -> int:
    """估算 `AccountingEngine` 物件圖佔用記憶體（位元組），跳過世界／帳本反向參考。"""
    if engine is None:
        return 0
    visited: set[int] = set()
    stack: list[Any] = [engine]
    total_bytes = 0

    while stack:
        cur = stack.pop()
        obj_id = id(cur)
        if obj_id in visited:
            continue
        if isinstance(cur, (type, MultiCityWorld, Ledger)):
            continue
        visited.add(obj_id)
        try:
            total_bytes += sys.getsizeof(cur)
        except TypeError:
            pass

        if isinstance(cur, Mapping):
            for k, v in cur.items():
                stack.append(k)
                stack.append(v)
        elif isinstance(cur, (list, tuple, set, frozenset)):
            for item in cur:
                stack.append(item)
        else:
            cls = type(cur)
            if cls in (int, float, str, bytes, bytearray, bool) or cur is None or isinstance(cur, Enum):
                continue
            if hasattr(cur, "__dict__"):
                stack.append(vars(cur))
            slots = getattr(cls, "__slots__", ())
            if isinstance(slots, str):
                slots = (slots,)
            for slot in slots:
                if slot in ("__dict__", "__weakref__"):
                    continue
                if hasattr(cur, slot):
                    stack.append(getattr(cur, slot))

    return total_bytes


def collect_initial_ships_by_type(world: MultiCityWorld) -> dict[str, int]:
    """統計世界開局各船型初始艘數（依 `ship_type_id` 動態計數）。"""
    counts: dict[str, int] = {}
    for fl in world.fleet_registry.list_fleets():
        for sh in fl.ships:
            st_id = sh.ship_type.ship_type_id
            counts[st_id] = counts.get(st_id, 0) + 1
    return counts


def build_l4b2_report_payload(
    *,
    bundle: WorldDataBundle,
    built: BuiltWorld,
    fleet_snaps: Mapping[str, FleetAITelemetry],
    initial_ships_by_type: Mapping[str, int],
    harbor_lighterage_raw_by_trader: Mapping[str, int],
    harbor_lighterage_paid_total_raw: int,
    harbor_lighterage_wallet_inflow_raw: int,
    extra_lighterage_ship_ticks: int,
    total_available_ship_ticks: int,
) -> dict[str, Any]:
    """產出 L4B.2 四大紅線、淺港駁船遙測、動態船型生態與獨立會計損益摘要。"""
    world = built.world
    ledger = built.ledger
    rules = bundle.rules
    m_scale = rules.money_scale
    tpd_float = float(rules.ticks_per_day)

    # 1. 淺港駁船 5 方對帳與遙測
    lighterage_wallet_total_raw = sum(
        ledger.balance_of(acct).raw
        for acct in ledger.list_accounts()
        if acct.account_type is AccountType.LIGHTERAGE
    )
    hlm = world.harbor_lighterage_manager
    hlm_tel = hlm.telemetry if hlm is not None else None
    hlm_total_cost_raw = hlm_tel.total_fee_paid_raw if hlm_tel is not None else 0
    hlm_split_received_raw = hlm_tel.split_received_total_raw if hlm_tel is not None else 0
    hlm_wallet_received_raw = (
        hlm_tel.lighterage_wallet_received_raw if hlm_tel is not None else 0
    )
    lighterage_fee_reconcile_diff_raw = (
        abs(harbor_lighterage_paid_total_raw - hlm_total_cost_raw)
        + abs(harbor_lighterage_paid_total_raw - hlm_split_received_raw)
        + abs(lighterage_wallet_total_raw - harbor_lighterage_wallet_inflow_raw)
        + abs(lighterage_wallet_total_raw - hlm_wallet_received_raw)
        + (hlm_tel.reconciliation_diff_raw(ledger) if hlm_tel is not None else 0)
    )

    city_ids = world.list_city_ids()
    shallow_port_count = sum(
        1 for cid in city_ids if hlm is not None and hlm.is_shallow_port(cid)
    )
    deep_port_count = len(city_ids) - shallow_port_count
    trader_lighterage_total_raw = sum(harbor_lighterage_raw_by_trader.values())
    sched_ship_ticks = (
        hlm_tel.scheduled_extra_lighterage_ship_ticks if hlm_tel is not None else 0
    )

    harbor_lighterage_telemetry: dict[str, Any] = {
        "enabled": bool(hlm is not None and hlm.enabled),
        "shallow_port_count": shallow_port_count,
        "deep_port_count": deep_port_count,
        "lighterage_wallet_balance_whole": round(
            lighterage_wallet_total_raw / m_scale, MONEY_ROUND_DIGITS
        ),
        "total_lighterage_fee_whole": round(
            harbor_lighterage_paid_total_raw / m_scale, MONEY_ROUND_DIGITS
        ),
        "trader_lighterage_fee_whole": round(
            trader_lighterage_total_raw / m_scale, MONEY_ROUND_DIGITS
        ),
        "lighterage_events": hlm_tel.lighterage_events if hlm_tel is not None else 0,
        "events_by_port": (
            dict(sorted(hlm_tel.events_by_port.items())) if hlm_tel is not None else {}
        ),
        "fee_by_port_whole": (
            {
                pid: round(raw / m_scale, MONEY_ROUND_DIGITS)
                for pid, raw in sorted(hlm_tel.fee_by_port_raw.items())
            }
            if hlm_tel is not None
            else {}
        ),
        "events_by_ship_type": (
            dict(sorted(hlm_tel.events_by_ship_type.items()))
            if hlm_tel is not None
            else {}
        ),
        "extra_lighterage_ship_days": round(
            extra_lighterage_ship_ticks / tpd_float, MONEY_ROUND_DIGITS
        ),
        "extra_lighterage_ship_days_pct": (
            round(
                (extra_lighterage_ship_ticks * PERCENT_MULTIPLIER)
                / total_available_ship_ticks,
                RATIO_ROUND_DIGITS,
            )
            if total_available_ship_ticks > 0
            else 0.0
        ),
        "scheduled_extra_lighterage_ship_days": round(
            sched_ship_ticks / tpd_float, MONEY_ROUND_DIGITS
        ),
        "lighterage_fee_reconcile_diff_raw": lighterage_fee_reconcile_diff_raw,
    }

    # 2. 動態船型生態表（嚴格遍歷 bundle.ship_types，不寫死任何 ID）
    live_ships_by_type: dict[str, int] = {}
    hull_sum_by_type: dict[str, float] = {}
    fleet_ids_by_type: dict[str, list[str]] = {}
    for fl in world.fleet_registry.list_fleets():
        if not fl.ships:
            continue
        rep_st_id = fl.ships[0].ship_type.ship_type_id
        fleet_ids_by_type.setdefault(rep_st_id, []).append(fl.fleet_id)
        for sh in fl.ships:
            st_id = sh.ship_type.ship_type_id
            live_ships_by_type[st_id] = live_ships_by_type.get(st_id, 0) + 1
            hull_sum_by_type[st_id] = hull_sum_by_type.get(st_id, 0.0) + float(
                sh.hull_ratio
            )

    ship_type_ecology: list[dict[str, Any]] = []
    for st in bundle.ship_types:
        st_id = st.ship_type_id
        matching_fids = fleet_ids_by_type.get(st_id, [])
        st_snaps = [fleet_snaps[fid] for fid in matching_fids if fid in fleet_snaps]
        st_tot_dep = sum(sn.total_departures for sn in st_snaps)
        st_trd_dep = sum(sn.trade_dispatches for sn in st_snaps)
        st_ships_added = sum(sn.ships_added for sn in st_snaps)
        sum_trd_ratio = sum(float(sn.sum_trade_load_ratio) for sn in st_snaps)
        avg_trd_load_pct = (
            round((sum_trd_ratio / st_trd_dep) * PERCENT_MULTIPLIER, PCT_ROUND_DIGITS)
            if st_trd_dep > 0
            else 0.0
        )
        final_cnt = live_ships_by_type.get(st_id, 0)
        avg_hull_pct: float | None = (
            round(
                (hull_sum_by_type[st_id] * PERCENT_MULTIPLIER) / final_cnt,
                RATIO_ROUND_DIGITS,
            )
            if final_cnt > 0
            else None
        )
        ship_type_ecology.append(
            {
                "ship_type_id": st_id,
                "name_zh_tw": st.name_zh_tw,
                "ship_role": st.ship_role.value,
                "draft_class": st.draft_class.value,
                "buildable": st.buildable,
                "reference_price_whole": round(
                    float(st.effective_reference_price), MONEY_ROUND_DIGITS
                ),
                "cargo_capacity_per_ship": round(
                    float(st.cargo_capacity), RATIO_ROUND_DIGITS
                ),
                "speed_cells_per_tick": round(
                    float(st.speed_cells_per_tick), RATIO_ROUND_DIGITS
                ),
                "min_crew": st.min_crew,
                "max_hull": round(float(st.max_hull), RATIO_ROUND_DIGITS),
                "initial_ships": initial_ships_by_type.get(st_id, 0),
                "final_ships": final_cnt,
                "ships_added": st_ships_added,
                "total_departures": st_tot_dep,
                "trade_dispatches": st_trd_dep,
                "avg_trade_load_ratio_pct": avg_trd_load_pct,
                "lighterage_events": (
                    hlm_tel.events_by_ship_type.get(st_id, 0)
                    if hlm_tel is not None
                    else 0
                ),
                "final_avg_hull_pct": avg_hull_pct,
            }
        )

    # 3. 獨立會計引擎對帳與損益摘要＋記憶體用量檢查
    ae = built.accounting_engine
    trader_archetypes = {
        tr.trader_id: tr.archetype
        for tr in bundle.world_map.traders
        if tr.trader_id in built.trader_accounts
    }
    ship_type_names = {st.ship_type_id: st.name_zh_tw for st in bundle.ship_types}
    fleet_mandate_roles: dict[str, Enum | str] = (
        {
            fid: mandate.role
            for fid, mandate in built.trader_ai.mandates_snapshot().items()
        }
        if built.trader_ai is not None
        else {}
    )
    if ae is not None:
        accounting_summary = ae.export_summary_dict(
            world,
            trader_archetypes=trader_archetypes,
            ship_type_names=ship_type_names,
            fleet_mandate_roles=fleet_mandate_roles,
        )
        cl_by_city = accounting_summary.get("city_lord_by_city")
        if isinstance(cl_by_city, dict):
            d1_tel = built.city_expansion_engine.telemetry_snapshot()
            for cid, c_row in cl_by_city.items():
                if isinstance(c_row, dict):
                    d1_c = d1_tel.by_city.get(cid)
                    c_row["housing_wallet_gate_skips"] = (
                        d1_c.housing_wallet_gate_skips if d1_c is not None else 0
                    )
                    c_row["workshop_wallet_gate_skips"] = (
                        d1_c.workshop_wallet_gate_skips if d1_c is not None else 0
                    )
        mem_bytes = estimate_accounting_engine_memory_bytes(ae)
        accounting_summary["accounting_engine_memory_bytes"] = mem_bytes
        accounting_summary["accounting_engine_memory_mb"] = round(
            mem_bytes / BYTES_PER_MIB, MEMORY_MB_ROUND_DIGITS
        )
        accounting_cash_diff = int(
            accounting_summary["accounting_cash_reconcile_max_diff_raw"]
        )
        fleet_pnl_diff = int(
            accounting_summary["fleet_to_trader_pnl_max_diff_raw"]
        )
    else:
        accounting_summary = {}
        accounting_cash_diff = 0
        fleet_pnl_diff = 0

    non_trade_ai_purchases = (
        built.trader_ai.telemetry.non_trade_ship_ai_purchase_count
        if built.trader_ai is not None
        else 0
    )

    return {
        "accounting_cash_reconcile_max_diff_raw": accounting_cash_diff,
        "fleet_to_trader_pnl_max_diff_raw": fleet_pnl_diff,
        "lighterage_fee_reconcile_diff_raw": lighterage_fee_reconcile_diff_raw,
        "non_trade_ship_ai_purchase_count": non_trade_ai_purchases,
        "harbor_lighterage_telemetry": harbor_lighterage_telemetry,
        "ship_type_ecology": ship_type_ecology,
        "accounting_summary": accounting_summary,
    }
