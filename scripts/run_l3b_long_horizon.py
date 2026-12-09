"""《白銀世紀》L3B 多種子長期（1 年／3 年／5 年里程碑）實盤體檢與驗收腳本。

特色：
- 100% 由 `data/` 通用 JSON 資料檔組裝世界（`load_world_data` + `build_world_from_data`），
  支援傳入 `--seed` 同步控制 22 支商隊開局錯開順序與 16 座城市每週 D1 巡檢相位日。
- 預設採實盤模式（`allow_negative_buy = false` ＋ `world_map.json` 原生各商初始本金），
  全程一次跑完 `1,800` 天並於指定里程碑（預設第 `360`、`1,080`、`1,800` 天）自動拍下完整快照。
- 每個里程碑皆以 O(N) 增量掃描分類帳，同步檢核全部紅線（每日金錢誤差、全帳重播誤差、
  含 `construction_consumed` 之全球貨物誤差、水手編制零流失、僵屍船 0 支、商人逐帳 0 誤差、
  船隊工時 0 不符），並產出 D1 擴建／三圈住宅／封存重啟／乒乓／工地等料卡死／泛用收購單體檢報表。
"""

from __future__ import annotations

import argparse
import json
import resource
import sys
import time
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim import (
    BuiltWorld,
    ConstructionKind,
    ConstructionStatus,
    FleetRegistry,
    HousingZoneRing,
    MoneyFlowCategory,
    PriceBand,
    TraderAIConfig,
    TrampTraderAI,
    WorldDataBundle,
    build_world_from_data,
    load_world_data,
)
from silver_sim.fleet import FleetStatus

# 預設執行設定與報告格式常數（集中定義，不寫死於邏輯中）
DEFAULT_DATA_DIR = "data"
DEFAULT_SIMULATION_DAYS = 1800
DEFAULT_MILESTONES_STR = "360,1080,1800"
DEFAULT_SEED = 42
HOURS_PER_DAY = 24
PERCENT_MULTIPLIER = 100
BYTES_PER_KIB = 1024
MS_PER_SECOND = 1000
DAYS_PER_YEAR_DISPLAY = 360
MONEY_ROUND_DIGITS = 2
PRICE_ROUND_DIGITS = 2
QTY_ROUND_DIGITS = 2
RATIO_ROUND_DIGITS = 2
PCT_ROUND_DIGITS = 1
TIME_ROUND_DIGITS = 3
STUCK_GATHERING_DAYS_THRESHOLD = 180
FORCED_LIQUIDATION_RELOCATION_GRACE_DAYS = 10
STAPLE_GOODS_TRACKED: tuple[str, str] = ("rice", "salt")
MATERIAL_GOODS_TRACKED: tuple[str, str, str] = ("timber", "bricks", "tools")
FOCUS_CITY_IDS: tuple[str, ...] = (
    "guangzhou",
    "yuegang",
    "nagasaki",
    "batavia",
    "ningbo",
    "sakai",
)


def parse_milestones(raw: str, *, total_days: int) -> tuple[int, ...]:
    """解析逗號分隔里程碑天數清單，過濾超出 total_days 者並確保包含 total_days。"""
    if total_days < 1:
        raise ValueError(f"total_days must be >= 1, got {total_days}")
    parsed: set[int] = set()
    for part in raw.split(","):
        stripped = part.strip()
        if not stripped:
            continue
        day_val = int(stripped)
        if day_val < 1:
            raise ValueError(f"Milestone day must be >= 1, got {day_val}")
        if day_val <= total_days:
            parsed.add(day_val)
    parsed.add(total_days)
    return tuple(sorted(parsed))


def _inspect_zombie_fleets(
    reg: FleetRegistry,
    ai_cfg: TraderAIConfig,
    trader_ai: TrampTraderAI,
    *,
    current_tick: int,
    ticks_per_day: int,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """檢查船隊貨艙滯留異常：區分「停港真卡死／超時未脫手」與「已觸發 7A 強制轉港清倉尚在航程寬限內」。"""
    base_overdue_ticks = ai_cfg.max_cargo_hold_ticks + ticks_per_day
    reloc_overdue_ticks = (
        base_overdue_ticks + FORCED_LIQUIDATION_RELOCATION_GRACE_DAYS * ticks_per_day
    )
    zombie_details: list[dict[str, Any]] = []
    relocating_overdue_details: list[dict[str, Any]] = []

    for fl in sorted(reg.list_fleets(), key=lambda f: f.fleet_id):
        forced_goods = trader_ai.forced_liquidation_goods_of(fl.fleet_id)
        for gid in fl.cargo_hold.list_active_goods():
            age = fl.cargo_hold.lot_age_of(gid)
            if age is None:
                continue
            age_ticks = current_tick - age.first_loaded_tick
            over_hops = age.hops_held > ai_cfg.max_cargo_hops
            over_base_ticks = age_ticks >= base_overdue_ticks
            if not (over_hops or over_base_ticks):
                continue

            is_forced_reloc = fl.status is FleetStatus.SAILING and gid in forced_goods
            dest_port_id = (
                fl.voyage.route.destination_port_id
                if fl.voyage is not None
                else None
            )
            detail = {
                "fleet_id": fl.fleet_id,
                "status": fl.status.value,
                "current_port_id": fl.current_port_id,
                "destination_port_id": dest_port_id,
                "good_id": gid,
                "qty": round(float(fl.cargo_hold.quantity_of(gid).to_fraction()), QTY_ROUND_DIGITS),
                "hops_held": age.hops_held,
                "age_ticks": age_ticks,
                "age_days": round(age_ticks / float(ticks_per_day), RATIO_ROUND_DIGITS),
                "is_forced_liquidation_relocation": is_forced_reloc,
            }
            if not over_hops and is_forced_reloc and age_ticks < reloc_overdue_ticks:
                relocating_overdue_details.append(detail)
            else:
                zombie_details.append(detail)
                break
    return zombie_details, relocating_overdue_details


def _median_sorted(values: list[float]) -> float:
    n = len(values)
    if n == 0:
        return 0.0
    mid = n // 2
    if n % 2 == 1:
        return values[mid]
    half = float(len((values[mid - 1], values[mid])))
    return (values[mid - 1] + values[mid]) / half


def _avg_and_max(values: list[int]) -> tuple[float, int]:
    if not values:
        return 0.0, 0
    return round(sum(values) / len(values), QTY_ROUND_DIGITS), max(values)


def run_long_horizon_seed(
    *,
    data_dir: Path,
    days: int = DEFAULT_SIMULATION_DAYS,
    milestones: tuple[int, ...] = (360, 1080, 1800),
    seed: int = DEFAULT_SEED,
    initial_cash_override: Fraction | None = None,
    actions_run_url: str = "",
) -> dict[str, Any]:
    """對單一隨機種子執行長期模擬並於各里程碑天數拍下完整體檢快照。"""
    if days < 1:
        raise ValueError(f"days must be >= 1, got {days}")
    resolved_milestones = tuple(sorted({d for d in milestones if 1 <= d <= days} | {days}))
    milestone_set = set(resolved_milestones)

    t0 = time.perf_counter()
    bundle: WorldDataBundle = load_world_data(data_dir)
    built: BuiltWorld = build_world_from_data(
        bundle,
        trader_allow_negative_buy_override=False,
        initial_trader_cash_override=initial_cash_override,
        seed_override=seed,
    )
    world = built.world
    ledger = built.ledger
    rules = bundle.rules

    m_scale = rules.money_scale
    q_scale = rules.qty_scale
    tpd = rules.ticks_per_day
    tpd_float = float(tpd)
    total_ticks = days * tpd

    initial_crews = world.fleet_registry.snapshot_ship_crews()
    initial_total_crew = sum(initial_crews.values())

    city_data_map = bundle.cities_by_id()
    city_ids = world.list_city_ids()
    active_goods = tuple(g.good_id for g in bundle.active_goods())
    goods_by_id = bundle.goods_by_id()

    initial_cash_raw_by_trader: dict[str, int] = {
        tr.trader_id: ledger.balance_of(built.trader_accounts[tr.trader_id]).raw
        for tr in bundle.world_map.traders
    }

    pop_start_by_city: dict[str, int] = {}
    beds_start_by_city: dict[str, int] = {}
    rice_short_days: dict[str, int] = {cid: 0 for cid in city_ids}
    salt_short_days: dict[str, int] = {cid: 0 for cid in city_ids}
    rice_bands: dict[str, dict[int, int]] = {
        cid: {int(b.value): 0 for b in PriceBand} for cid in city_ids
    }
    salt_bands: dict[str, dict[int, int]] = {
        cid: {int(b.value): 0 for b in PriceBand} for cid in city_ids
    }
    for cid in city_ids:
        sim = world.get_city(cid)
        pop_start_by_city[cid] = sum(sim.populations.values())
        beds_start_by_city[cid] = sim.total_beds

    fleet_ship_type: dict[str, str] = {}
    sailing_ticks_by_fleet: dict[str, int] = {}
    port_stay_ticks_by_fleet: dict[str, int] = {}
    idle_ticks_by_fleet: dict[str, int] = {}
    for fl in world.fleet_registry.list_fleets():
        fleet_ship_type[fl.fleet_id] = fl.ships[0].ship_type.ship_type_id
        sailing_ticks_by_fleet[fl.fleet_id] = 0
        port_stay_ticks_by_fleet[fl.fleet_id] = 0
        idle_ticks_by_fleet[fl.fleet_id] = 0

    # 貨物與施工消耗累計容器
    sum_supply: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_demand: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_cons: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_weighted_price_num: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_simple_avg_price: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    min_daily_w_price: dict[str, Fraction | None] = {gid: None for gid in active_goods}
    max_daily_w_price: dict[str, Fraction | None] = {gid: None for gid in active_goods}
    last_day_supply: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    last_day_demand: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    last_daily_w_price: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    cum_construction_consumed_raw: dict[str, int] = {gid: 0 for gid in active_goods}
    locked_day_demand: dict[str, dict[str, Fraction]] = {}

    # 增量帳本掃描游標與累計容器
    trader_acct_to_id = {acct: tid for tid, acct in built.trader_accounts.items()}
    city_acct_to_id = {acct: cid for cid, acct in built.city_accounts.items()}
    last_ledger_idx = 0
    buy_spend_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    sell_rev_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    trade_tax_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    crew_wage_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    city_tax_raw: dict[str, int] = {cid: 0 for cid in city_ids}
    city_construction_cost_raw: dict[str, int] = {cid: 0 for cid in city_ids}

    max_daily_money_imb = 0
    max_daily_goods_imb = 0
    prev_milestone_day = 0
    prev_milestone_elapsed = 0.0
    prev_milestone_d1_elapsed = 0.0
    milestone_snapshots: list[dict[str, Any]] = []

    for _ in range(total_ticks):
        tick_rep = world.advance_tick()

        if tick_rep.tick_in_day == 1:
            locked_day_demand = {
                cid: {
                    gid: world.get_city(cid).market.daily_consumption.consumption_of(gid)
                    for gid in active_goods
                }
                for cid in city_ids
            }

        for fl in world.fleet_registry.list_fleets():
            fid = fl.fleet_id
            if fl.status is FleetStatus.SAILING:
                sailing_ticks_by_fleet[fid] += 1
            elif (tick_rep.tick_index - fl.arrived_tick) < rules.port_min_stay_ticks:
                port_stay_ticks_by_fleet[fid] += 1
            else:
                idle_ticks_by_fleet[fid] += 1

        ds = tick_rep.daily_settlement
        if ds is None:
            continue

        day_idx = ds.day_index
        max_daily_money_imb = max(
            max_daily_money_imb, abs(ds.money_conservation.imbalance.raw)
        )
        for grec in ds.global_goods_conservation.records:
            max_daily_goods_imb = max(max_daily_goods_imb, abs(grec.imbalance.raw))
            if grec.good_id in cum_construction_consumed_raw:
                cum_construction_consumed_raw[grec.good_id] += grec.construction_consumed.raw

        day_sup: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_dem: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_con: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_wp_num: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_sp_sum: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}

        for cid, crep in ds.city_reports:
            unmet_goods = {
                rrec.good_id for rrec in crep.settlement.resident_records if not rrec.satisfied
            }
            if "rice" in unmet_goods:
                rice_short_days[cid] += 1
            if "salt" in unmet_goods:
                salt_short_days[cid] += 1

            rice_band = int(crep.post_settlement_bands["rice"].value)
            salt_band = int(crep.post_settlement_bands["salt"].value)
            rice_bands[cid][rice_band] += 1
            salt_bands[cid][salt_band] += 1

            for irec in crep.settlement.inventory_conservation:
                gid = irec.good_id
                if gid in day_sup:
                    day_sup[gid] += Fraction(irec.new_output.raw, irec.new_output.scale)
                    day_con[gid] += Fraction(
                        irec.resident_used.raw + irec.workshop_inputs.raw,
                        irec.resident_used.scale,
                    )

            city_dem = locked_day_demand[cid]
            for gid in active_goods:
                d_qty = city_dem[gid]
                px = crep.post_settlement_prices[gid]
                day_dem[gid] += d_qty
                day_wp_num[gid] += d_qty * px
                day_sp_sum[gid] += px

        city_count_frac = Fraction(len(ds.city_reports), 1)
        for gid in active_goods:
            sum_supply[gid] += day_sup[gid]
            sum_demand[gid] += day_dem[gid]
            sum_cons[gid] += day_con[gid]
            sum_weighted_price_num[gid] += day_wp_num[gid]
            day_simple_avg = day_sp_sum[gid] / city_count_frac
            sum_simple_avg_price[gid] += day_simple_avg
            day_w_px = (
                day_wp_num[gid] / day_dem[gid] if day_dem[gid] > 0 else day_simple_avg
            )
            cur_min = min_daily_w_price[gid]
            if cur_min is None or day_w_px < cur_min:
                min_daily_w_price[gid] = day_w_px
            cur_max = max_daily_w_price[gid]
            if cur_max is None or day_w_px > cur_max:
                max_daily_w_price[gid] = day_w_px
            last_day_supply[gid] = day_sup[gid]
            last_day_demand[gid] = day_dem[gid]
            last_daily_w_price[gid] = day_w_px

        if day_idx not in milestone_set:
            continue

        # === 到達里程碑：增量掃描分類帳＋全帳重播＋完整快照 ===
        entries = ledger.entries
        for entry in entries[last_ledger_idx:]:
            if entry.category is MoneyFlowCategory.MARKET_TRADE:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    buy_spend_raw[tid_from] += entry.amount.raw
                tid_to = trader_acct_to_id.get(entry.to_account)
                if tid_to is not None:
                    sell_rev_raw[tid_to] += entry.amount.raw
            elif entry.category is MoneyFlowCategory.TRADE_TAX:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    trade_tax_raw[tid_from] += entry.amount.raw
                cid_to = city_acct_to_id.get(entry.to_account)
                if cid_to is not None:
                    city_tax_raw[cid_to] += entry.amount.raw
            elif entry.category is MoneyFlowCategory.CREW_WAGE:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    crew_wage_raw[tid_from] += entry.amount.raw
            elif entry.category is MoneyFlowCategory.CONSTRUCTION_COST:
                cid_from = city_acct_to_id.get(entry.from_account)
                if cid_from is not None:
                    city_construction_cost_raw[cid_from] += entry.amount.raw
        last_ledger_idx = len(entries)

        elapsed_so_far = time.perf_counter() - t0
        elapsed_ticks = tick_rep.tick_index
        ms_per_tick_now = (
            (elapsed_so_far * float(MS_PER_SECOND)) / elapsed_ticks
            if elapsed_ticks > 0
            else 0.0
        )
        peak_mb_now = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / float(BYTES_PER_KIB)

        full_replay = ledger.verify_conservation(full_replay=True)
        cur_crews = world.fleet_registry.snapshot_ship_crews()
        cur_total_crew = sum(cur_crews.values())
        all_sids = set(initial_crews.keys()) | set(cur_crews.keys())
        crew_mismatch_count = sum(
            1 for sid in all_sids if initial_crews.get(sid) != cur_crews.get(sid)
        )
        zombie_details, relocating_overdue_details = _inspect_zombie_fleets(
            world.fleet_registry,
            built.trader_ai_config,
            built.trader_ai,
            current_tick=world.current_tick,
            ticks_per_day=tpd,
        )
        zombie_count = len(zombie_details)
        relocating_overdue_count = len(
            {d["fleet_id"] for d in relocating_overdue_details}
        )

        # 商人遙測與逐帳核對
        fleet_snaps = built.trader_ai.fleet_telemetry_snapshot()
        trader_records: list[dict[str, Any]] = []
        worst_trough_raw = 0
        first_trough = True
        profit_wholes: list[float] = []
        max_trader_pnl_diff_raw = 0
        fleet_time_mismatch_count = 0
        sum_buy_order_deliveries = 0
        sum_buy_order_qty_raw = 0
        sum_trade_dispatches = 0
        sum_piggyback = 0
        sum_empty_rep = 0
        sum_chained_empty = 0
        sum_sl_local = 0
        sum_sl_reloc = 0
        sum_tot_dep = 0
        sum_crowded_dep = 0
        max_other_dest_all = 0

        for tr in bundle.world_map.traders:
            tid = tr.trader_id
            acct = built.trader_accounts[tid]
            init_raw = initial_cash_raw_by_trader[tid]
            min_raw = ledger.min_balance_of(acct).raw
            fin_raw = ledger.balance_of(acct).raw
            if first_trough or min_raw < worst_trough_raw:
                worst_trough_raw = min_raw
                first_trough = False

            net_cash_delta_raw = fin_raw - init_raw
            ledger_net_raw = (
                sell_rev_raw[tid]
                - buy_spend_raw[tid]
                - trade_tax_raw[tid]
                - crew_wage_raw[tid]
            )
            pnl_diff_raw = ledger_net_raw - net_cash_delta_raw
            max_trader_pnl_diff_raw = max(max_trader_pnl_diff_raw, abs(pnl_diff_raw))

            net_profit_whole = round(net_cash_delta_raw / m_scale, MONEY_ROUND_DIGITS)
            profit_wholes.append(net_profit_whole)

            fl0 = tr.fleets[0]
            fid = fl0.fleet_id
            sh0 = fl0.ships[0]
            ship_spec = built.ship_types[sh0.ship_type_id]
            snap = fleet_snaps[fid]

            s_ticks = sailing_ticks_by_fleet[fid]
            p_ticks = port_stay_ticks_by_fleet[fid]
            i_ticks = idle_ticks_by_fleet[fid]
            if (s_ticks + p_ticks + i_ticks) != elapsed_ticks:
                fleet_time_mismatch_count += 1

            sum_buy_order_deliveries += snap.buy_order_deliveries
            sum_buy_order_qty_raw += snap.buy_order_delivered_qty_raw
            sum_trade_dispatches += snap.trade_dispatches
            sum_piggyback += snap.reposition_piggyback_dispatches
            sum_empty_rep += snap.empty_reposition_dispatches
            sum_chained_empty += snap.chained_empty_repositions
            sum_sl_local += snap.stop_loss_local_liquidations
            sum_sl_reloc += snap.stop_loss_relocation_dispatches
            sum_tot_dep += snap.total_departures
            sum_crowded_dep += snap.departures_with_3plus_en_route
            max_other_dest_all = max(max_other_dest_all, snap.max_other_fleets_same_dest)

            avg_load_pct = (
                round(
                    float(snap.sum_departure_load_ratio / snap.total_departures)
                    * float(PERCENT_MULTIPLIER),
                    PCT_ROUND_DIGITS,
                )
                if snap.total_departures > 0
                else 0.0
            )
            avg_trade_load_pct = (
                round(
                    float(snap.sum_trade_load_ratio / snap.trade_dispatches)
                    * float(PERCENT_MULTIPLIER),
                    PCT_ROUND_DIGITS,
                )
                if snap.trade_dispatches > 0
                else 0.0
            )
            trader_records.append(
                {
                    "trader_id": tid,
                    "fleet_id": fid,
                    "home_port_id": fl0.home_port_id,
                    "bound_to_home_port": fl0.bound_to_home_port,
                    "ship_type_id": sh0.ship_type_id,
                    "standard_crew": ship_spec.standard_crew,
                    "initial_cash_whole": round(init_raw / m_scale, MONEY_ROUND_DIGITS),
                    "min_balance_whole": round(min_raw / m_scale, MONEY_ROUND_DIGITS),
                    "final_balance_whole": round(fin_raw / m_scale, MONEY_ROUND_DIGITS),
                    "net_profit_whole": net_profit_whole,
                    "goods_buy_spend_whole": round(buy_spend_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                    "goods_sell_revenue_whole": round(sell_rev_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                    "trade_tax_paid_whole": round(trade_tax_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                    "crew_wage_paid_whole": round(crew_wage_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                    "pnl_reconciliation_diff_raw": pnl_diff_raw,
                    "total_departures": snap.total_departures,
                    "trade_dispatches": snap.trade_dispatches,
                    "empty_reposition_dispatches": snap.empty_reposition_dispatches,
                    "reposition_piggyback_dispatches": snap.reposition_piggyback_dispatches,
                    "chained_empty_repositions": snap.chained_empty_repositions,
                    "stop_loss_local_liquidations": snap.stop_loss_local_liquidations,
                    "stop_loss_relocation_dispatches": snap.stop_loss_relocation_dispatches,
                    "buy_order_deliveries": snap.buy_order_deliveries,
                    "buy_order_delivered_qty": round(
                        snap.buy_order_delivered_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "home_arrivals": snap.home_arrivals,
                    "avg_load_ratio_pct": avg_load_pct,
                    "avg_trade_load_ratio_pct": avg_trade_load_pct,
                    "departures_with_3plus_en_route": snap.departures_with_3plus_en_route,
                    "max_other_fleets_same_dest": snap.max_other_fleets_same_dest,
                    "sailing_days": round(s_ticks / tpd_float, PCT_ROUND_DIGITS),
                    "port_stay_days": round(p_ticks / tpd_float, PCT_ROUND_DIGITS),
                    "idle_days": round(i_ticks / tpd_float, PCT_ROUND_DIGITS),
                }
            )

        sorted_profits = sorted(profit_wholes)
        crowd_pct = (
            round(
                (sum_crowded_dep * float(PERCENT_MULTIPLIER)) / sum_tot_dep,
                PCT_ROUND_DIGITS,
            )
            if sum_tot_dep > 0
            else 0.0
        )
        traders_summary = {
            "trader_count": len(trader_records),
            "profitable_count": sum(1 for p in profit_wholes if p > 0.0),
            "min_net_profit_whole": sorted_profits[0] if sorted_profits else 0.0,
            "median_net_profit_whole": _median_sorted(sorted_profits),
            "max_net_profit_whole": sorted_profits[-1] if sorted_profits else 0.0,
            "total_net_profit_whole": round(sum(profit_wholes), MONEY_ROUND_DIGITS),
            "worst_trough_whole": round(worst_trough_raw / m_scale, MONEY_ROUND_DIGITS),
            "total_buy_order_deliveries": sum_buy_order_deliveries,
            "total_buy_order_delivered_qty": round(
                sum_buy_order_qty_raw / q_scale, QTY_ROUND_DIGITS
            ),
            "trade_dispatches": sum_trade_dispatches,
            "reposition_piggyback_dispatches": sum_piggyback,
            "empty_reposition_dispatches": sum_empty_rep,
            "chained_empty_repositions": sum_chained_empty,
            "stop_loss_local_liquidations": sum_sl_local,
            "stop_loss_relocation_dispatches": sum_sl_reloc,
            "total_departures": sum_tot_dep,
            "departures_3plus_en_route": sum_crowded_dep,
            "clustering_3plus_pct": crowd_pct,
            "max_other_fleets_same_dest": max_other_dest_all,
        }

        # D1 與工地／收購單指標彙總
        d1_tel = built.city_expansion_engine.telemetry_snapshot()
        mothballed_by_good_total: dict[str, int] = {}
        reopened_by_good_total: dict[str, int] = {}
        for cs in d1_tel.by_city.values():
            for gid, cnt in cs.workshop_mothballed_by_good.items():
                mothballed_by_good_total[gid] = mothballed_by_good_total.get(gid, 0) + cnt
            for gid, cnt in cs.workshop_reopened_by_good.items():
                reopened_by_good_total[gid] = reopened_by_good_total.get(gid, 0) + cnt

        all_completed_waits: list[int] = []
        all_in_progress_waits: list[int] = []
        total_started_projects = 0
        total_completed_projects = 0
        total_gathering = 0
        total_building = 0
        total_stuck_sites = 0
        total_open_buy_orders = 0
        total_open_buy_order_qty_raw = 0

        city_snapshots: list[dict[str, Any]] = []
        for cid in city_ids:
            sim = world.get_city(cid)
            c_data = city_data_map[cid]
            d1_city = d1_tel.by_city.get(cid)
            pops_cls = {cls.value: cnt for cls, cnt in sim.populations.items()}
            pop_now = sum(pops_cls.values())
            beds_now = sim.total_beds
            occ_pct = (
                round((pop_now * PERCENT_MULTIPLIER) / beds_now, PCT_ROUND_DIGITS)
                if beds_now > 0
                else 0.0
            )
            sats = {
                cls.value: round(float(val), MONEY_ROUND_DIGITS)
                for cls, val in sim.satisfactions.items()
            }

            active_ws_cnt = 0
            mothballed_ws_cnt = 0
            full_ws_cnt = 0
            throttled_ws_cnt = 0
            stopped_zero_ws_cnt = 0
            active_ws_by_good: dict[str, int] = {}
            mothballed_ws_by_good: dict[str, int] = {}
            city_capacity_bands_by_good: dict[str, int] = {}
            for ws in sim.workshops:
                if ws.is_city_owned:
                    band_pct = round(
                        float(ws.effective_capacity_ratio) * float(PERCENT_MULTIPLIER)
                    )
                    prev_band = city_capacity_bands_by_good.get(ws.output_good_id)
                    city_capacity_bands_by_good[ws.output_good_id] = (
                        band_pct if prev_band is None else max(prev_band, band_pct)
                    )
                if ws.is_mothballed:
                    mothballed_ws_cnt += 1
                    stopped_zero_ws_cnt += 1
                    mothballed_ws_by_good[ws.output_good_id] = (
                        mothballed_ws_by_good.get(ws.output_good_id, 0) + 1
                    )
                else:
                    active_ws_cnt += 1
                    if ws.effective_capacity_ratio < 1:
                        throttled_ws_cnt += 1
                    else:
                        full_ws_cnt += 1
                    active_ws_by_good[ws.output_good_id] = (
                        active_ws_by_good.get(ws.output_good_id, 0) + 1
                    )

            c_gathering = 0
            c_building = 0
            c_in_prog_waits: list[int] = []
            c_stuck = 0
            cm = sim.construction_manager
            if cm is not None:
                all_proj = cm.list_projects()
                total_started_projects += len(all_proj)
                for proj in all_proj:
                    if proj.status is ConstructionStatus.COMPLETED:
                        total_completed_projects += 1
                        comp_day = proj.completed_day if proj.completed_day is not None else day_idx
                        wait_d = max(0, comp_day - proj.total_build_days - proj.created_day)
                        all_completed_waits.append(wait_d)
                    elif proj.status is ConstructionStatus.BUILDING:
                        c_building += 1
                        total_building += 1
                        days_built = proj.total_build_days - proj.remaining_build_days
                        wait_d = max(0, day_idx - days_built - proj.created_day)
                        c_in_prog_waits.append(wait_d)
                        all_in_progress_waits.append(wait_d)
                    else:
                        c_gathering += 1
                        total_gathering += 1
                        wait_d = max(0, day_idx - proj.created_day)
                        c_in_prog_waits.append(wait_d)
                        all_in_progress_waits.append(wait_d)
                        if wait_d > STUCK_GATHERING_DAYS_THRESHOLD:
                            c_stuck += 1
                            total_stuck_sites += 1

            active_orders = sim.buy_order_book.list_active_orders()
            total_open_buy_orders += len(active_orders)
            total_open_buy_order_qty_raw += sum(o.remaining_qty.raw for o in active_orders)

            quota = sim.housing_zone_quota
            ring_used = (
                {
                    HousingZoneRing.INNER_CORE.value: quota.used_beds(HousingZoneRing.INNER_CORE),
                    HousingZoneRing.CITY_OUTER.value: quota.used_beds(HousingZoneRing.CITY_OUTER),
                    HousingZoneRing.SUBURB.value: quota.used_beds(HousingZoneRing.SUBURB),
                }
                if quota is not None
                else {}
            )
            ring_caps = (
                {
                    HousingZoneRing.INNER_CORE.value: quota.inner_core_bed_capacity,
                    HousingZoneRing.CITY_OUTER.value: quota.city_outer_bed_capacity,
                }
                if quota is not None
                else {}
            )

            city_snapshots.append(
                {
                    "city_id": cid,
                    "name_zh_tw": c_data.name_zh_tw,
                    "gov_id": c_data.gov_id,
                    "review_phase_day": (
                        d1_city.review_phase_day
                        if d1_city is not None
                        else built.city_expansion_engine.city_phases().get(cid, 0)
                    ),
                    "total_beds_start": beds_start_by_city[cid],
                    "total_beds": beds_now,
                    "pop_start": pop_start_by_city[cid],
                    "pop_now": pop_now,
                    "pops_by_class": pops_cls,
                    "bed_occupancy_pct": occ_pct,
                    "satisfactions": sats,
                    "city_wallet_whole": round(
                        ledger.balance_of(built.city_accounts[cid]).raw / m_scale,
                        MONEY_ROUND_DIGITS,
                    ),
                    "city_tax_revenue_whole": round(
                        city_tax_raw[cid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "construction_cost_paid_whole": round(
                        city_construction_cost_raw[cid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "active_workshops_count": active_ws_cnt,
                    "mothballed_workshops_count": mothballed_ws_cnt,
                    "full_workshops_count": full_ws_cnt,
                    "throttled_workshops_count": throttled_ws_cnt,
                    "stopped_zero_workshops_count": stopped_zero_ws_cnt,
                    "active_workshops_by_good": dict(sorted(active_ws_by_good.items())),
                    "mothballed_workshops_by_good": dict(sorted(mothballed_ws_by_good.items())),
                    "city_capacity_bands_by_good": dict(sorted(city_capacity_bands_by_good.items())),
                    "housing_started": d1_city.housing_started_total if d1_city else 0,
                    "housing_completed": d1_city.housing_completed_total if d1_city else 0,
                    "housing_by_ring": (
                        dict(d1_city.housing_started_by_ring) if d1_city else {}
                    ),
                    "housing_completed_by_ring": (
                        dict(d1_city.housing_completed_by_ring) if d1_city else {}
                    ),
                    "workshops_started": d1_city.workshop_started_total if d1_city else 0,
                    "workshops_completed": d1_city.workshop_completed_total if d1_city else 0,
                    "workshops_mothballed": (
                        d1_city.workshop_mothballed_total if d1_city else 0
                    ),
                    "workshops_reopened": d1_city.workshop_reopened_total if d1_city else 0,
                    "workshops_stopped_zero": (
                        d1_city.workshop_stopped_zero_total if d1_city else 0
                    ),
                    "ping_pong_events": d1_city.ping_pong_events if d1_city else 0,
                    "in_progress_gathering": c_gathering,
                    "in_progress_building": c_building,
                    "max_in_progress_wait_days": max(c_in_prog_waits, default=0),
                    "stuck_sites_count": c_stuck,
                    "open_buy_orders": len(active_orders),
                    "rice_shortage_days": rice_short_days[cid],
                    "salt_shortage_days": salt_short_days[cid],
                    "rice_band_days": {str(k): v for k, v in rice_bands[cid].items()},
                    "salt_band_days": {str(k): v for k, v in salt_bands[cid].items()},
                    "ring_used_beds": ring_used,
                    "ring_capacities": ring_caps,
                }
            )

        # 全圖 18 種貨物里程碑快照
        days_frac = Fraction(day_idx, 1)
        good_snapshots: list[dict[str, Any]] = []
        for gid in active_goods:
            g_meta = goods_by_id[gid]
            avg_sup = sum_supply[gid] / days_frac
            avg_dem = sum_demand[gid] / days_frac
            avg_con = sum_cons[gid] / days_frac
            sd_ratio = (avg_sup / avg_dem) if avg_dem > 0 else Fraction(0, 1)
            w_avg_px = (
                sum_weighted_price_num[gid] / sum_demand[gid]
                if sum_demand[gid] > 0
                else (sum_simple_avg_price[gid] / days_frac)
            )
            vs_base_pct = (
                ((w_avg_px - g_meta.base_price) * PERCENT_MULTIPLIER) / g_meta.base_price
                if g_meta.base_price > 0
                else Fraction(0, 1)
            )
            min_p = min_daily_w_price[gid]
            max_p = max_daily_w_price[gid]
            good_snapshots.append(
                {
                    "good_id": gid,
                    "name_zh_tw": g_meta.name_zh_tw,
                    "tier": g_meta.tier,
                    "base_price": round(float(g_meta.base_price), PRICE_ROUND_DIGITS),
                    "cargo_space": round(float(g_meta.cargo_space), RATIO_ROUND_DIGITS),
                    "avg_daily_supply": round(float(avg_sup), QTY_ROUND_DIGITS),
                    "avg_daily_demand": round(float(avg_dem), QTY_ROUND_DIGITS),
                    "avg_daily_consumption": round(float(avg_con), QTY_ROUND_DIGITS),
                    "supply_demand_ratio": round(float(sd_ratio), RATIO_ROUND_DIGITS),
                    "weighted_avg_price": round(float(w_avg_px), PRICE_ROUND_DIGITS),
                    "min_daily_weighted_price": round(
                        float(min_p if min_p is not None else w_avg_px), PRICE_ROUND_DIGITS
                    ),
                    "max_daily_weighted_price": round(
                        float(max_p if max_p is not None else w_avg_px), PRICE_ROUND_DIGITS
                    ),
                    "final_weighted_price": round(
                        float(last_daily_w_price[gid]), PRICE_ROUND_DIGITS
                    ),
                    "price_vs_base_pct": round(float(vs_base_pct), PCT_ROUND_DIGITS),
                    "final_supply": round(float(last_day_supply[gid]), QTY_ROUND_DIGITS),
                    "final_demand": round(float(last_day_demand[gid]), QTY_ROUND_DIGITS),
                    "construction_consumed_total": round(
                        cum_construction_consumed_raw[gid] / q_scale, QTY_ROUND_DIGITS
                    ),
                }
            )

        avg_comp_wait, max_comp_wait = _avg_and_max(all_completed_waits)
        avg_prog_wait, max_prog_wait = _avg_and_max(all_in_progress_waits)

        ms_per_day_now = (
            (elapsed_so_far * float(MS_PER_SECOND)) / float(day_idx)
            if day_idx > 0
            else 0.0
        )
        interval_days = day_idx - prev_milestone_day
        interval_elapsed = max(0.0, elapsed_so_far - prev_milestone_elapsed)
        interval_ms_per_day = (
            (interval_elapsed * float(MS_PER_SECOND)) / float(interval_days)
            if interval_days > 0
            else 0.0
        )
        d1_elapsed_now = d1_tel.d1_elapsed_seconds_total
        d1_ms_per_day_now = (
            (d1_elapsed_now * float(MS_PER_SECOND)) / float(day_idx)
            if day_idx > 0
            else 0.0
        )
        d1_pct_now = (
            (d1_elapsed_now * float(PERCENT_MULTIPLIER)) / elapsed_so_far
            if elapsed_so_far > 0.0
            else 0.0
        )
        interval_d1_elapsed = max(0.0, d1_elapsed_now - prev_milestone_d1_elapsed)
        interval_d1_ms_per_day = (
            (interval_d1_elapsed * float(MS_PER_SECOND)) / float(interval_days)
            if interval_days > 0
            else 0.0
        )
        interval_d1_pct = (
            (interval_d1_elapsed * float(PERCENT_MULTIPLIER)) / interval_elapsed
            if interval_elapsed > 0.0
            else 0.0
        )

        all_red_passed = (
            max_daily_money_imb == 0
            and max_daily_goods_imb == 0
            and full_replay.imbalance.raw == 0
            and crew_mismatch_count == 0
            and cur_total_crew == initial_total_crew
            and zombie_count == 0
            and max_trader_pnl_diff_raw == 0
            and fleet_time_mismatch_count == 0
        )

        milestone_snapshots.append(
            {
                "day": day_idx,
                "years": round(day_idx / float(DAYS_PER_YEAR_DISPLAY), RATIO_ROUND_DIGITS),
                "elapsed_seconds": round(elapsed_so_far, TIME_ROUND_DIGITS),
                "ms_per_tick": round(ms_per_tick_now, TIME_ROUND_DIGITS),
                "ms_per_day": round(ms_per_day_now, TIME_ROUND_DIGITS),
                "interval_days": interval_days,
                "interval_elapsed_seconds": round(interval_elapsed, TIME_ROUND_DIGITS),
                "interval_ms_per_day": round(interval_ms_per_day, TIME_ROUND_DIGITS),
                "d1_elapsed_seconds": round(d1_elapsed_now, TIME_ROUND_DIGITS),
                "d1_ms_per_day": round(d1_ms_per_day_now, TIME_ROUND_DIGITS),
                "d1_pct_of_total_runtime": round(d1_pct_now, PCT_ROUND_DIGITS),
                "interval_d1_elapsed_seconds": round(interval_d1_elapsed, TIME_ROUND_DIGITS),
                "interval_d1_ms_per_day": round(interval_d1_ms_per_day, TIME_ROUND_DIGITS),
                "interval_d1_pct_of_runtime": round(interval_d1_pct, PCT_ROUND_DIGITS),
                "peak_memory_mb": round(peak_mb_now, MONEY_ROUND_DIGITS),
                "city_phases": built.city_expansion_engine.city_phases(),
                "red_lines": {
                    "max_daily_money_imbalance_raw": max_daily_money_imb,
                    "max_daily_goods_imbalance_raw": max_daily_goods_imb,
                    "full_replay_money_imbalance_raw": full_replay.imbalance.raw,
                    "initial_total_crew": initial_total_crew,
                    "current_total_crew": cur_total_crew,
                    "crew_mismatch_count": crew_mismatch_count,
                    "zombie_fleets_count": zombie_count,
                    "zombie_fleets_details": zombie_details,
                    "relocating_overdue_fleets_count": relocating_overdue_count,
                    "relocating_overdue_fleets_details": relocating_overdue_details,
                    "max_trader_pnl_diff_raw": max_trader_pnl_diff_raw,
                    "fleet_time_mismatch_count": fleet_time_mismatch_count,
                    "all_red_lines_passed": all_red_passed,
                },
                "d1_telemetry": {
                    "housing_started_total": d1_tel.housing_started_total,
                    "housing_completed_total": d1_tel.housing_completed_total,
                    "housing_started_by_ring": dict(d1_tel.housing_started_by_ring),
                    "housing_completed_by_ring": dict(d1_tel.housing_completed_by_ring),
                    "workshop_started_total": d1_tel.workshop_started_total,
                    "workshop_completed_total": d1_tel.workshop_completed_total,
                    "workshop_started_by_tier": {
                        str(k): v for k, v in sorted(d1_tel.workshop_started_by_tier.items())
                    },
                    "workshop_completed_by_tier": {
                        str(k): v for k, v in sorted(d1_tel.workshop_completed_by_tier.items())
                    },
                    "workshop_started_by_good": dict(d1_tel.workshop_started_by_good),
                    "workshop_mothballed_total": d1_tel.workshop_mothballed_total,
                    "workshop_reopened_total": d1_tel.workshop_reopened_total,
                    "workshop_stopped_zero_total": d1_tel.workshop_stopped_zero_total,
                    "workshop_mothballed_by_good": dict(sorted(mothballed_by_good_total.items())),
                    "workshop_reopened_by_good": dict(sorted(reopened_by_good_total.items())),
                    "ping_pong_events": d1_tel.ping_pong_events,
                    "construction_cash_cost_whole": round(
                        d1_tel.construction_cash_cost_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                },
                "construction_and_buy_orders": {
                    "total_projects_started": total_started_projects,
                    "total_projects_completed": total_completed_projects,
                    "still_gathering": total_gathering,
                    "still_building": total_building,
                    "avg_completed_gathering_wait_days": avg_comp_wait,
                    "max_completed_gathering_wait_days": max_comp_wait,
                    "avg_in_progress_wait_days": avg_prog_wait,
                    "max_in_progress_wait_days": max_prog_wait,
                    "stuck_sites_count": total_stuck_sites,
                    "open_buy_orders_count": total_open_buy_orders,
                    "open_buy_orders_remaining_qty": round(
                        total_open_buy_order_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "cumulative_buy_order_deliveries": built.trader_ai.telemetry.buy_order_deliveries,
                    "cumulative_buy_order_delivered_qty": round(
                        sum_buy_order_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "construction_consumed_by_good": {
                        gid: round(cum_construction_consumed_raw[gid] / q_scale, QTY_ROUND_DIGITS)
                        for gid in active_goods
                    },
                },
                "gov_tax_revenues_whole": {
                    gid: round(ledger.balance_of(acct).raw / m_scale, MONEY_ROUND_DIGITS)
                    for gid, acct in sorted(built.gov_accounts.items())
                },
                "cities": city_snapshots,
                "goods": good_snapshots,
                "traders": {
                    "summary": traders_summary,
                    "records": trader_records,
                },
            }
        )
        prev_milestone_day = day_idx
        prev_milestone_elapsed = elapsed_so_far
        prev_milestone_d1_elapsed = d1_elapsed_now

    total_elapsed = time.perf_counter() - t0
    final_ms_per_tick = (
        (total_elapsed * float(MS_PER_SECOND)) / total_ticks if total_ticks > 0 else 0.0
    )
    final_ms_per_day = (
        (total_elapsed * float(MS_PER_SECOND)) / float(days) if days > 0 else 0.0
    )
    final_d1_elapsed = built.city_expansion_engine.d1_elapsed_seconds_total
    final_d1_ms_per_day = (
        (final_d1_elapsed * float(MS_PER_SECOND)) / float(days) if days > 0 else 0.0
    )
    final_d1_pct = (
        (final_d1_elapsed * float(PERCENT_MULTIPLIER)) / total_elapsed
        if total_elapsed > 0.0
        else 0.0
    )
    final_peak_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / float(BYTES_PER_KIB)
    waypoints = sum(1 for n in bundle.world_map.nodes if n.node_type.value == "waypoint")
    total_fleets = sum(len(t.fleets) for t in bundle.world_map.traders)

    return {
        "schema_version": "1.0",
        "data_dir": str(data_dir),
        "seed": seed,
        "days": days,
        "ticks_per_day": tpd,
        "total_ticks": total_ticks,
        "total_cities": len(city_ids),
        "total_waypoints": waypoints,
        "total_governments": len(bundle.world_map.governments),
        "total_fleets": total_fleets,
        "total_standard_crew": initial_total_crew,
        "city_expansion_enabled": built.city_expansion_config.enabled,
        "city_wallet_gate_enabled": built.city_expansion_config.city_wallet_gate_enabled,
        "trader_allow_negative_buy": False,
        "initial_cash_override_whole": (
            float(initial_cash_override) if initial_cash_override is not None else None
        ),
        "city_phases": built.city_expansion_engine.city_phases(),
        "milestone_days": list(resolved_milestones),
        "milestones": milestone_snapshots,
        "elapsed_seconds": round(total_elapsed, TIME_ROUND_DIGITS),
        "ms_per_tick": round(final_ms_per_tick, TIME_ROUND_DIGITS),
        "ms_per_day": round(final_ms_per_day, TIME_ROUND_DIGITS),
        "d1_elapsed_seconds": round(final_d1_elapsed, TIME_ROUND_DIGITS),
        "d1_ms_per_day": round(final_d1_ms_per_day, TIME_ROUND_DIGITS),
        "d1_pct_of_total_runtime": round(final_d1_pct, PCT_ROUND_DIGITS),
        "peak_memory_mb": round(final_peak_mb, MONEY_ROUND_DIGITS),
        "all_red_lines_passed": all(
            bool(m["red_lines"]["all_red_lines_passed"]) for m in milestone_snapshots
        ),
        "actions_run_url": actions_run_url,
    }


def format_single_seed_markdown(report: dict[str, Any]) -> str:
    """產出單一種子多年期里程碑體檢 Markdown 報告（供雲端 Summary 與單場查閱）。"""
    seed = report["seed"]
    days = report["days"]
    ms_per_day_top = float(
        report.get(
            "ms_per_day",
            (float(report["elapsed_seconds"]) * float(MS_PER_SECOND)) / float(days)
            if days > 0
            else 0.0,
        )
    )
    d1_sec_top = float(report.get("d1_elapsed_seconds", 0.0))
    d1_ms_day_top = float(report.get("d1_ms_per_day", 0.0))
    d1_pct_top = float(report.get("d1_pct_of_total_runtime", 0.0))
    lines: list[str] = [
        f"# 《白銀世紀》L3B 長期實盤體檢報告（Seed `{seed}` / `{days}` 天）",
        "",
        f"- **隨機種子**：`{seed}`（共用決定 22 支商隊開局錯開順序與 16 城每週 D1 相位）",
        f"- **模擬天數／時段**：`{days}` 天（`{report['total_ticks']}` ticks），里程碑：`{report['milestone_days']}`",
        f"- **D1 開關**：`enabled={report['city_expansion_enabled']}`、`city_wallet_gate_enabled={report['city_wallet_gate_enabled']}`",
        f"- **執行效能**：總耗時 `{report['elapsed_seconds']}` 秒（`{report['ms_per_tick']}` ms/tick，**`{ms_per_day_top:.2f}` ms/天**），D1 模組純耗時 `{d1_sec_top:.3f}` 秒（`{d1_ms_day_top:.3f}` ms/天，佔 `{d1_pct_top:.1f}%`），尖峰記憶體 `{report['peak_memory_mb']}` MB",
        f"- **紅線總結論**：{'PASS（全里程碑零誤差）' if report['all_red_lines_passed'] else 'FAIL（出現紅線異常）'}",
    ]
    actions_url = str(report.get("actions_run_url", ""))
    if actions_url:
        lines.append(f"- **GitHub Actions 執行紀錄**：{actions_url}")

    milestones: list[dict[str, Any]] = report["milestones"]
    lines.extend(["", "## 運行時間與 D1 模組計算負擔檢查點", ""])
    lines.append(
        "| 里程碑 | 本段天數 | 本段耗時(秒) | 本段均速(ms/天) | D1 本段均速(ms/天) | D1 本段佔比(%) | 累計總耗時(秒) | 累計均速(ms/天) |"
    )
    lines.append("|---:|---:|---:|---:|---:|---:|---:|---:|")
    for m in milestones:
        lines.append(
            f"| 第 {m['day']} 天 | {m.get('interval_days', m['day'])} | "
            f"{float(m.get('interval_elapsed_seconds', m['elapsed_seconds'])):.2f} | "
            f"{float(m.get('interval_ms_per_day', 0.0)):.2f} | "
            f"{float(m.get('interval_d1_ms_per_day', 0.0)):.3f} | "
            f"{float(m.get('interval_d1_pct_of_runtime', 0.0)):.1f}% | "
            f"{float(m['elapsed_seconds']):.2f} | "
            f"{float(m.get('ms_per_day', 0.0)):.2f} |"
        )

    lines.extend(["", "## 各里程碑紅線與 D1 動態指標總覽", ""])
    lines.append(
        "| 天數 | 紅線 (僵屍/途清) | 總人口 / 總床位 (佔床率) | 蓋屋 (內/外/郊) | 建廠 (T1/T2/T3) | 降檔 / 升檔 (歸零/乒乓) | 收購單交貨 (格/量) | 商隊盈虧 (勝率/總淨利/谷底) |"
    )
    lines.append("|---:|:---:|---|---|---|---|---|---|")
    for m in milestones:
        rl = m["red_lines"]
        d1 = m["d1_telemetry"]
        cb = m["construction_and_buy_orders"]
        ts = m["traders"]["summary"]
        cities: list[dict[str, Any]] = m["cities"]
        tot_pop = sum(int(c["pop_now"]) for c in cities)
        tot_beds = sum(int(c["total_beds"]) for c in cities)
        occ = (
            round((tot_pop * float(PERCENT_MULTIPLIER)) / tot_beds, PCT_ROUND_DIGITS)
            if tot_beds > 0
            else 0.0
        )
        hr = d1["housing_started_by_ring"]
        wt = d1["workshop_started_by_tier"]
        red_str = "PASS" if rl["all_red_lines_passed"] else "FAIL"
        z_str = f"{rl['zombie_fleets_count']}/{rl.get('relocating_overdue_fleets_count', 0)}"
        lines.append(
            f"| {m['day']} | {red_str} ({z_str}) | {tot_pop:,} / {tot_beds:,} ({occ:.1f}%) | "
            f"{d1['housing_started_total']} ({hr.get('inner_core', 0)}/{hr.get('city_outer', 0)}/{hr.get('suburb', 0)}) | "
            f"{d1['workshop_started_total']} ({wt.get('1', 0)}/{wt.get('2', 0)}/{wt.get('3', 0)}) | "
            f"{d1['workshop_mothballed_total']} / {d1['workshop_reopened_total']} ({d1.get('workshop_stopped_zero_total', 0)}/{d1['ping_pong_events']}) | "
            f"{cb['cumulative_buy_order_deliveries']}筆 ({cb['cumulative_buy_order_delivered_qty']:,.0f}) | "
            f"{ts['profitable_count']}/{ts['trader_count']} ({ts['total_net_profit_whole']:+,.0f} / 谷底{ts['worst_trough_whole']:,.0f}) |"
        )

    final_m = milestones[-1]
    lines.extend(["", f"## 期末第 `{final_m['day']}` 天重點關注城市快照", ""])
    lines.append(
        "| 城市 | 人口 (開局→期末) | 床位 (開局→期末 / 佔床%) | 蓋屋 | 建廠 | 運作/封存工坊 | 封/重/乒乓 | 城庫餘額 | 缺米/缺鹽天 |"
    )
    lines.append("|---|---|---|---|---:|---|---|---:|---|")
    for c in final_m["cities"]:
        lines.append(
            f"| {c['name_zh_tw']} ({c['city_id']}) | {c['pop_start']}→{c['pop_now']} | "
            f"{c['total_beds_start']}→{c['total_beds']} ({c['bed_occupancy_pct']:.1f}%) | "
            f"{c['housing_started']} | {c['workshops_started']} | "
            f"{c['active_workshops_count']}/{c['mothballed_workshops_count']} | "
            f"{c['workshops_mothballed']}/{c['workshops_reopened']}/{c['ping_pong_events']} | "
            f"{c['city_wallet_whole']:+,.1f} | {c['rice_shortage_days']}/{c['salt_shortage_days']} |"
        )

    lines.extend(["", f"## 期末第 `{final_m['day']}` 天重點貨物與施工消耗", ""])
    lines.append(
        "| 貨物 | 基準價 | 期均日產/日需 | 產需比 | 加權均價 (較基準%) | 日均價區間(低~高) | 末日均價 | 累計施工消耗 |"
    )
    lines.append("|---|---:|---|---:|---:|---|---:|---:|")
    for gs in final_m["goods"]:
        lines.append(
            f"| {gs['name_zh_tw']} ({gs['good_id']}) | {gs['base_price']:.2f} | "
            f"{gs['avg_daily_supply']:.1f}/{gs['avg_daily_demand']:.1f} | {gs['supply_demand_ratio']:.2f}x | "
            f"{gs['weighted_avg_price']:.2f} ({gs['price_vs_base_pct']:+.1f}%) | "
            f"{gs['min_daily_weighted_price']:.2f}~{gs['max_daily_weighted_price']:.2f} | "
            f"{gs['final_weighted_price']:.2f} | {gs['construction_consumed_total']:,.1f} |"
        )
    lines.append("")
    return "\n".join(lines)


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="執行《白銀世紀》L3B 單一種子多年期里程碑體檢"
    )
    parser.add_argument("--data-dir", type=Path, default=Path(DEFAULT_DATA_DIR))
    parser.add_argument("--days", type=int, default=DEFAULT_SIMULATION_DAYS)
    parser.add_argument("--milestones", type=str, default=DEFAULT_MILESTONES_STR)
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED)
    parser.add_argument("--initial-cash", type=str, default=None)
    parser.add_argument("--output-json", type=Path, default=None)
    parser.add_argument("--output-md", type=Path, default=None)
    parser.add_argument("--actions-run-url", type=str, default="")
    parser.add_argument("--no-fail-on-red-line", action="store_true")
    return parser


def main() -> int:
    args = _build_arg_parser().parse_args()
    milestones = parse_milestones(args.milestones, total_days=args.days)
    cash_override = Fraction(args.initial_cash) if args.initial_cash else None
    report = run_long_horizon_seed(
        data_dir=args.data_dir,
        days=args.days,
        milestones=milestones,
        seed=args.seed,
        initial_cash_override=cash_override,
        actions_run_url=args.actions_run_url,
    )
    md_text = format_single_seed_markdown(report)
    if args.output_md is not None:
        args.output_md.parent.mkdir(parents=True, exist_ok=True)
        args.output_md.write_text(md_text, encoding="utf-8")
    if args.output_json is not None:
        args.output_json.parent.mkdir(parents=True, exist_ok=True)
        args.output_json.write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
    print(md_text)
    if not report["all_red_lines_passed"] and not args.no_fail_on_red_line:
        print("紅線檢核未通過，請檢查上方報表與輸出 JSON。", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
