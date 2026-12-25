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
    AccountId,
    AccountType,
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
from silver_sim.trader_ai import FleetAITelemetry
from scripts.l4b2_report_helpers import (
    build_l4b2_report_payload,
    collect_initial_ships_by_type,
)
from scripts.l4c_report_helpers import (
    L4CDailyMaterialObserver,
    build_l4c_report_payload,
    compute_dockyard_repair_and_shipbuilding_reconcile,
)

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
    "hongkong",
    "dengzhou",
    "yuegang",
    "nagasaki",
    "batavia",
    "aceh",
)
PHASE_TIMING_LABELS: dict[str, str] = {
    "tick_voyage": "每小時：海上航行推進與抵港",
    "tick_hull_wear_and_repair": "每小時：靠港船體自然損耗與船塢維修檢查",
    "tick_harbor_lighterage": "每小時：靠港淺水港駁船轉運結算",
    "accounting_pnl_aggregation": "會計引擎：O(1) 損益與毛利／純利歸集",
    "tick_broker_intel_sync": "每小時：牙行靠港／出航雙向同步情報簿",
    "tick_port_scan_overhead": "每小時：港口與在港船隊排隊掃描",
    "tick_port_player_auto": "每小時：玩家自動航線",
    "tick_trader_arrival_sell": "每小時：散商靠港賣貨／斬倉／加掛新船",
    "tick_trader_intel_fetch": "每小時：散商拉取市場情報（全圖港口快照）",
    "tick_trader_route_eval_buy": "每小時：散商航線最佳化／買貨裝船／調度",
    "day_city_lock_and_housing": "每日結算：鎖定市價＋住宅地段住滿分配",
    "day_city_settlement": "每日結算：居民配給／工坊生產／薪資租金／倉守恆",
    "day_city_pop_and_labor": "每日結算：滿意度更新＋5步人口流動＋補職",
    "day_city_construction_finish": "每日結算：工地落成啟用＋暫行重算消耗／價目",
    "day_d1_city_expansion": "每日結算：D1 城市動態擴建／減產／重啟週檢",
    "day_city_step10_pricing": "每日結算：步驟10重算隔日開盤價",
    "day_city_step10_ledger_verify": "每日結算：步驟10單城帳本守恆檢查",
    "day_world_crew_wages": "每日結算：全圖船員日薪過帳",
    "day_world_fleet_expansion": "每日結算：散商動態擴編定期檢視",
    "day_trader_advisor_plan": "每日結算：L2 商會戰略顧問交錯週檢",
    "day_shipbuilding_progression": "每日結算：L4C 船塢造船補料／施工推進與交船",
    "day_world_conservation": "每日結算：全圖金錢＋全球貨物守恆檢查",
    "harness_setup": "體檢腳本：讀檔與世界初始化",
    "harness_daily_stats": "體檢腳本：每日統計累計與工時計數",
    "harness_milestone_snapshot": "體檢腳本：里程碑全帳重播與報表快照",
}


def _build_stage1_telemetry_snapshot(
    *,
    built: BuiltWorld,
    world: Any,
    ledger: Any,
    active_goods: tuple[str, ...],
    good_snapshots: list[dict[str, Any]],
    l4c_payload: dict[str, Any],
    cum_official_procurement_consumed_raw: dict[str, int],
    m_scale: int,
    q_scale: int,
) -> dict[str, Any]:
    pg = built.polity_governance
    op = built.official_procurement_engine
    pg_block: dict[str, Any] = {}
    if pg is not None:
        govs_by_city = {
            cid: (
                f"{pg.governor_of_city(cid).account_type.value}:{pg.governor_of_city(cid).entity_id}"
                if pg.governor_of_city(cid) is not None
                else None
            )
            for cid in world.list_city_ids()
        }
        tier_dist = {"0": 0, "1": 0, "2": 0, "3": 0}
        max_tier_dist = {"0": 0, "1": 0, "2": 0, "3": 0}
        for _tid, t_acct in sorted(built.trader_accounts.items()):
            best_t = 0
            for cir in pg.circle_ids:
                t_val = pg.standing_tier(t_acct, cir)
                k = str(min(3, max(0, t_val)))
                tier_dist[k] = tier_dist.get(k, 0) + 1
                if t_val > best_t:
                    best_t = t_val
            mk = str(min(3, max(0, best_t)))
            max_tier_dist[mk] = max_tier_dist.get(mk, 0) + 1
        active_pp = [
            {"city_id": p.city_id, "project_id": p.project_id, "status": p.status}
            for p in pg._active_port_projects.values()
        ]
        done_pp = sum(len(v) for v in pg._completed_port_projects.values())
        pg_block = {
            "circle_count": len(pg.circle_ids),
            "governors_appointed_count": sum(1 for v in govs_by_city.values() if v is not None),
            "governors_by_city": govs_by_city,
            "review_count": len(pg.review_history),
            "active_port_projects": active_pp,
            "completed_port_projects_count": done_pp,
            "trader_tier_distribution": tier_dist,
            "trader_max_tier_distribution": max_tier_dist,
        }
    op_block: dict[str, Any] = {}
    if op is not None:
        op_block = {
            "tribute_count": len(op.tribute_history),
            "tribute_total_whole": round(sum(t.amount_raw for t in op.tribute_history) / m_scale, MONEY_ROUND_DIGITS),
            "issued_order_count": len(op.issued_orders),
            "delivered_cash_whole": round(op.total_delivered_cash_raw / m_scale, MONEY_ROUND_DIGITS),
            "expired_order_count": op.total_expired_orders,
            "delivered_qty_by_good": {
                g: round(q / q_scale, QTY_ROUND_DIGITS)
                for g, q in sorted(op.total_delivered_qty_raw.items())
            },
            "gov_balances_whole": {
                cid: round(ledger.balance_of(op.gov_account(cid)).raw / m_scale, MONEY_ROUND_DIGITS)
                for cid in (pg.circle_ids if pg is not None else sorted(built.gov_accounts.keys()))
            },
            "gov_reserved_whole": {
                cid: round(op.reserved_raw_of(op.gov_account(cid)) / m_scale, MONEY_ROUND_DIGITS)
                for cid in (pg.circle_ids if pg is not None else sorted(built.gov_accounts.keys()))
            },
        }
    g_map = {g["good_id"]: g for g in good_snapshots}
    sb_mats: dict[str, float | int] = {}
    if isinstance(l4c_payload, dict):
        mc = l4c_payload.get("shipbuilding_telemetry", {}).get("materials_chain", [])
        if isinstance(mc, list):
            for row in mc:
                if isinstance(row, dict) and row.get("good_id"):
                    sb_mats[row["good_id"]] = row.get("shipbuilding_fulfilled_qty", 0)
    ord_health = {}
    for og in ("weapons", "cannons"):
        gs = g_map.get(og, {})
        end_stock_raw = sum(
            world.get_city(cid).city_warehouse.quantity_of(og).raw
            for cid in world.list_city_ids()
        )
        ord_health[og] = {
            "avg_daily_supply": gs.get("avg_daily_supply"),
            "avg_daily_demand": gs.get("avg_daily_demand"),
            "final_weighted_price": gs.get("final_weighted_price"),
            "price_vs_base_pct": gs.get("price_vs_base_pct"),
            "end_total_stock": round(end_stock_raw / q_scale, QTY_ROUND_DIGITS),
            "shipbuilding_consumed": sb_mats.get(og, 0),
            "official_procurement_consumed": round(
                cum_official_procurement_consumed_raw.get(og, 0) / q_scale, QTY_ROUND_DIGITS
            ),
        }
    return {
        "polity_governance": pg_block,
        "official_procurement": op_block,
        "ordnance_health": ord_health,
        "official_procurement_consumed_by_good_whole": {
            gid: round(cum_official_procurement_consumed_raw.get(gid, 0) / q_scale, QTY_ROUND_DIGITS)
            for gid in active_goods
        },
    }


def _build_stage2_telemetry_snapshot(
    *,
    built: BuiltWorld,
    active_goods: tuple[str, ...],
    cum_armory_equipped_consumed_raw: dict[str, int],
    cum_combat_lost_or_sunk_goods_raw: dict[str, int],
    q_scale: float,
) -> dict[str, Any]:
    tv = built.tavern_manager
    nc = built.naval_combat
    pd = built.pirate_director
    return {
        "tavern": tv.telemetry() if tv is not None else {"enabled": False},
        "naval_combat": nc.telemetry() if nc is not None else {"enabled": False},
        "pirate_director": pd.telemetry() if pd is not None else {"enabled": False},
        "armory_equipped_weapons_whole": round(
            (tv.total_armory_weapons_raw if tv is not None else 0) / q_scale,
            QTY_ROUND_DIGITS,
        ),
        "armory_equipped_consumed_by_good_whole": {
            gid: round(cum_armory_equipped_consumed_raw.get(gid, 0) / q_scale, QTY_ROUND_DIGITS)
            for gid in active_goods
            if cum_armory_equipped_consumed_raw.get(gid, 0) > 0
        },
        "combat_lost_or_sunk_by_good_whole": {
            gid: round(cum_combat_lost_or_sunk_goods_raw.get(gid, 0) / q_scale, QTY_ROUND_DIGITS)
            for gid in active_goods
            if cum_combat_lost_or_sunk_goods_raw.get(gid, 0) > 0
        },
    }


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
    """檢查船隊貨艙滯留異常：停港逾 15 天或超站零容忍判僵屍；在航未超站且在 10 天寬限內計為途清不判紅線。"""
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
            if (
                fl.status is FleetStatus.SAILING
                and not over_hops
                and age_ticks < reloc_overdue_ticks
            ):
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
    allow_negative_buy_override: bool | None = None,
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
        trader_allow_negative_buy_override=allow_negative_buy_override,
        initial_trader_cash_override=initial_cash_override,
        seed_override=seed,
    )
    world = built.world
    phase_timings = world.enable_phase_profiling()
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
    recipes_by_id = bundle.recipes_by_id()
    city_ids = world.list_city_ids()
    active_goods = tuple(g.good_id for g in bundle.active_goods())
    goods_by_id = bundle.goods_by_id()

    rice_origin_city_ids = tuple(
        sorted(
            c.city_id
            for c in bundle.world_map.cities
            if any(
                recipes_by_id[ws.recipe_id].output_good_id == "rice"
                for ws in c.workshops
            )
        )
    )
    rice_origin_set = set(rice_origin_city_ids)
    rice_non_origin_city_ids = tuple(
        sorted(cid for cid in city_ids if cid not in rice_origin_set)
    )

    initial_cash_raw_by_trader: dict[str, int] = {
        tr.trader_id: ledger.balance_of(built.trader_accounts[tr.trader_id]).raw
        for tr in bundle.world_map.traders
        if tr.trader_id in built.trader_accounts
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
    init_pops_by_class: dict[str, int] = {}
    init_active_ws_total = 0
    init_mothballed_ws_total = 0
    init_city_wallets_raw = 0
    init_city_snapshots: list[dict[str, Any]] = []
    for cid in sorted(city_ids):
        sim = world.get_city(cid)
        c_pops = {cls.value: cnt for cls, cnt in sim.populations.items()}
        c_pop = sum(c_pops.values())
        pop_start_by_city[cid] = c_pop
        beds_start_by_city[cid] = sim.total_beds
        for cls_k, cnt in c_pops.items():
            init_pops_by_class[cls_k] = init_pops_by_class.get(cls_k, 0) + cnt
        c_active_ws = sum(1 for ws in sim.workshops if not ws.is_mothballed)
        c_mothballed_ws = sum(1 for ws in sim.workshops if ws.is_mothballed)
        init_active_ws_total += c_active_ws
        init_mothballed_ws_total += c_mothballed_ws
        c_wallet_raw = ledger.balance_of(built.city_accounts[cid]).raw
        init_city_wallets_raw += c_wallet_raw
        init_city_snapshots.append(
            {
                "city_id": cid,
                "name_zh_tw": city_data_map[cid].name_zh_tw,
                "pop": c_pop,
                "pops_by_class": c_pops,
                "total_beds": sim.total_beds,
                "active_workshops_count": c_active_ws,
                "mothballed_workshops_count": c_mothballed_ws,
                "city_wallet_whole": round(c_wallet_raw / m_scale, MONEY_ROUND_DIGITS),
            }
        )

    init_fleets = world.fleet_registry.list_fleets()
    init_total_ships = sum(len(fl.ships) for fl in init_fleets)
    init_total_cap = sum(
        (fl.total_cargo_capacity for fl in init_fleets), Fraction(0, 1)
    )
    init_cash_vals = list(initial_cash_raw_by_trader.values())
    initial_snapshot: dict[str, Any] = {
        "day": 0,
        "years": 0.0,
        "total_pop": sum(pop_start_by_city.values()),
        "pops_by_class": init_pops_by_class,
        "total_beds": sum(beds_start_by_city.values()),
        "active_workshops_count": init_active_ws_total,
        "mothballed_workshops_count": init_mothballed_ws_total,
        "total_city_wallets_whole": round(
            init_city_wallets_raw / m_scale, MONEY_ROUND_DIGITS
        ),
        "trader_count": len(built.trader_accounts),
        "total_fleets": len(init_fleets),
        "total_ships": init_total_ships,
        "total_cargo_capacity_space": round(
            float(init_total_cap), QTY_ROUND_DIGITS
        ),
        "total_standard_crew": initial_total_crew,
        "total_trader_cash_whole": round(
            sum(init_cash_vals) / m_scale, MONEY_ROUND_DIGITS
        ),
        "weakest_trader_cash_whole": (
            round(min(init_cash_vals) / m_scale, MONEY_ROUND_DIGITS)
            if init_cash_vals
            else 0.0
        ),
        "dockyard_wallet_balance_whole": 0.0,
        "lighterage_wallet_balance_whole": 0.0,
        "extra_repair_ship_days_pct": None,
        "emergency_credit_repair_events": 0,
        "cities": init_city_snapshots,
    }

    fleet_ship_type: dict[str, str] = {}
    sailing_ticks_by_fleet: dict[str, int] = {}
    port_stay_ticks_by_fleet: dict[str, int] = {}
    repair_extra_ticks_by_fleet: dict[str, int] = {}
    lighterage_extra_ticks_by_fleet: dict[str, int] = {}
    idle_ticks_by_fleet: dict[str, int] = {}
    ship_days_by_fleet: dict[str, int] = {}
    extra_repair_ship_ticks = 0
    extra_lighterage_ship_ticks = 0
    total_available_ship_ticks = 0
    initial_ships_by_type = collect_initial_ships_by_type(world)
    l4c_observer = L4CDailyMaterialObserver(built)
    for fl in world.fleet_registry.list_fleets():
        fleet_ship_type[fl.fleet_id] = fl.ships[0].ship_type.ship_type_id
        sailing_ticks_by_fleet[fl.fleet_id] = 0
        port_stay_ticks_by_fleet[fl.fleet_id] = 0
        repair_extra_ticks_by_fleet[fl.fleet_id] = 0
        lighterage_extra_ticks_by_fleet[fl.fleet_id] = 0
        idle_ticks_by_fleet[fl.fleet_id] = 0
        ship_days_by_fleet[fl.fleet_id] = 0

    peak_broker_avg_age_days = 0.0
    peak_broker_max_age_days = 0.0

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
    cum_official_procurement_consumed_raw: dict[str, int] = {gid: 0 for gid in active_goods}
    cum_armory_equipped_consumed_raw: dict[str, int] = {gid: 0 for gid in active_goods}
    cum_combat_lost_or_sunk_goods_raw: dict[str, int] = {gid: 0 for gid in active_goods}
    sum_rice_origin_surplus = Fraction(0, 1)
    sum_rice_non_origin_demand = Fraction(0, 1)
    locked_day_demand: dict[str, dict[str, Fraction]] = {}

    # 增量帳本掃描游標與累計容器
    trader_acct_to_id = {acct: tid for tid, acct in built.trader_accounts.items()}
    city_acct_to_id: dict[AccountId, str] = {
        acct: cid for cid, acct in built.city_accounts.items()
    }
    for cid, acct in built.city_lord_accounts.items():
        city_acct_to_id[acct] = cid
    for cid, acct in built.city_treasury_accounts.items():
        city_acct_to_id[acct] = cid
    last_ledger_seq = 0
    buy_spend_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    sell_rev_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    trade_tax_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    crew_wage_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    ship_purchase_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    ship_repair_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    sailor_recruitment_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    pirate_ransom_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    naval_bounty_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    ship_repair_paid_total_raw = 0
    ship_repair_split_received_total_raw = 0
    ship_repair_dockyard_inflow_raw = 0
    harbor_lighterage_raw: dict[str, int] = {tid: 0 for tid in trader_acct_to_id.values()}
    harbor_lighterage_paid_total_raw = 0
    harbor_lighterage_wallet_inflow_raw = 0
    sb_ledger_prepaid_raw = 0
    sb_ledger_refund_raw = 0
    sb_ledger_ordnance_raw = 0
    sb_ledger_direct_buy_raw = 0
    sb_ledger_buy_order_raw = 0
    sb_ledger_margin_split_raw = 0
    city_tax_raw: dict[str, int] = {cid: 0 for cid in city_ids}
    city_construction_cost_raw: dict[str, int] = {cid: 0 for cid in city_ids}

    def _drain_ledger_entries() -> None:
        nonlocal last_ledger_seq
        nonlocal ship_repair_paid_total_raw
        nonlocal ship_repair_split_received_total_raw
        nonlocal ship_repair_dockyard_inflow_raw
        nonlocal harbor_lighterage_paid_total_raw
        nonlocal harbor_lighterage_wallet_inflow_raw
        nonlocal sb_ledger_prepaid_raw
        nonlocal sb_ledger_refund_raw
        nonlocal sb_ledger_ordnance_raw
        nonlocal sb_ledger_direct_buy_raw
        nonlocal sb_ledger_buy_order_raw
        nonlocal sb_ledger_margin_split_raw
        for entry in ledger.iter_entries_since(last_ledger_seq):
            if entry.category is MoneyFlowCategory.MARKET_TRADE:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    buy_spend_raw[tid_from] += entry.amount.raw
                tid_to = trader_acct_to_id.get(entry.to_account)
                if tid_to is not None:
                    sell_rev_raw[tid_to] += entry.amount.raw
                if entry.memo.startswith("shipbuilding_direct:"):
                    sb_ledger_direct_buy_raw += entry.amount.raw
                elif (
                    entry.from_account.account_type is AccountType.DOCKYARD
                    and entry.memo.startswith("buy_order:")
                ):
                    sb_ledger_buy_order_raw += entry.amount.raw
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
            elif entry.category is MoneyFlowCategory.SAILOR_RECRUITMENT:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    sailor_recruitment_raw[tid_from] += entry.amount.raw
            elif entry.category is MoneyFlowCategory.PIRATE_RANSOM:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    pirate_ransom_raw[tid_from] += entry.amount.raw
            elif entry.category is MoneyFlowCategory.NAVAL_BOUNTY:
                tid_to = trader_acct_to_id.get(entry.to_account)
                if tid_to is not None:
                    naval_bounty_raw[tid_to] += entry.amount.raw
            elif entry.category is MoneyFlowCategory.SHIP_PURCHASE:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    ship_purchase_raw[tid_from] += entry.amount.raw
                tid_to = trader_acct_to_id.get(entry.to_account)
                if tid_to is not None:
                    ship_purchase_raw[tid_to] -= entry.amount.raw
                if entry.memo.startswith("shipbuilding_order:"):
                    sb_ledger_prepaid_raw += entry.amount.raw
                elif entry.memo.startswith("shipbuilding_cancel_refund:"):
                    sb_ledger_refund_raw += entry.amount.raw
                elif entry.memo.startswith("shipbuilding_ordnance:"):
                    sb_ledger_ordnance_raw += entry.amount.raw
                elif entry.memo.startswith("shipbuilding_split:"):
                    sb_ledger_margin_split_raw += entry.amount.raw
            elif entry.category is MoneyFlowCategory.SHIP_REPAIR:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    ship_repair_raw[tid_from] += entry.amount.raw
                ship_repair_paid_total_raw += entry.amount.raw
                ship_repair_split_received_total_raw += entry.amount.raw
                if entry.to_account.account_type is AccountType.DOCKYARD:
                    ship_repair_dockyard_inflow_raw += entry.amount.raw
            elif entry.category is MoneyFlowCategory.HARBOR_LIGHTERAGE:
                tid_from = trader_acct_to_id.get(entry.from_account)
                if tid_from is not None:
                    harbor_lighterage_raw[tid_from] += entry.amount.raw
                harbor_lighterage_paid_total_raw += entry.amount.raw
                if entry.to_account.account_type is AccountType.LIGHTERAGE:
                    harbor_lighterage_wallet_inflow_raw += entry.amount.raw
            elif entry.category is MoneyFlowCategory.CONSTRUCTION_COST:
                cid_from = city_acct_to_id.get(entry.from_account)
                if cid_from is not None:
                    city_construction_cost_raw[cid_from] += entry.amount.raw
        last_ledger_seq = ledger.total_entry_count

    max_daily_money_imb = 0
    max_daily_goods_imb = 0
    prev_milestone_day = 0
    prev_milestone_elapsed = 0.0
    prev_milestone_d1_elapsed = 0.0
    prev_milestone_phases: dict[str, float] = {}
    milestone_snapshots: list[dict[str, Any]] = []
    phase_timings["harness_setup"] = time.perf_counter() - t0

    for _ in range(total_ticks):
        tick_rep = world.advance_tick()
        t_hstats = time.perf_counter()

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
            ship_cnt = len(fl.ships)
            total_available_ship_ticks += ship_cnt
            if fl.status is FleetStatus.SAILING:
                sailing_ticks_by_fleet[fid] = sailing_ticks_by_fleet.get(fid, 0) + 1
            elif (tick_rep.tick_index - fl.arrived_tick) < rules.port_min_stay_ticks:
                port_stay_ticks_by_fleet[fid] = port_stay_ticks_by_fleet.get(fid, 0) + 1
            elif fl.is_repairing(tick_rep.tick_index):
                repair_extra_ticks_by_fleet[fid] = (
                    repair_extra_ticks_by_fleet.get(fid, 0) + 1
                )
                extra_repair_ship_ticks += ship_cnt
            elif tick_rep.tick_index < fl.min_depart_tick_floor:
                lighterage_extra_ticks_by_fleet[fid] = (
                    lighterage_extra_ticks_by_fleet.get(fid, 0) + 1
                )
                extra_lighterage_ship_ticks += ship_cnt
            else:
                idle_ticks_by_fleet[fid] = idle_ticks_by_fleet.get(fid, 0) + 1

        ds = tick_rep.daily_settlement
        if ds is None:
            phase_timings["harness_daily_stats"] = (
                phase_timings.get("harness_daily_stats", 0.0)
                + (time.perf_counter() - t_hstats)
            )
            continue

        l4c_observer.observe_day(world, ds)
        day_idx = ds.day_index
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account.account_type is AccountType.TRADER:
                ship_days_by_fleet[fl.fleet_id] = (
                    ship_days_by_fleet.get(fl.fleet_id, 0) + len(fl.ships)
                )
        if built.broker_intel is not None:
            bi_day = built.broker_intel.world_intel_health_snapshot(
                world, current_tick=world.current_tick
            )
            peak_broker_avg_age_days = max(
                peak_broker_avg_age_days, float(bi_day.avg_external_age_days)
            )
            peak_broker_max_age_days = max(
                peak_broker_max_age_days, float(bi_day.max_external_age_days)
            )
        max_daily_money_imb = max(
            max_daily_money_imb, abs(ds.money_conservation.imbalance.raw)
        )
        for grec in ds.global_goods_conservation.records:
            max_daily_goods_imb = max(max_daily_goods_imb, abs(grec.imbalance.raw))
            if grec.good_id in cum_construction_consumed_raw:
                cum_construction_consumed_raw[grec.good_id] += grec.construction_consumed.raw
            if grec.good_id in cum_official_procurement_consumed_raw:
                cum_official_procurement_consumed_raw[grec.good_id] += (
                    grec.official_procurement_consumed.raw
                )
            if grec.good_id in cum_armory_equipped_consumed_raw:
                cum_armory_equipped_consumed_raw[grec.good_id] += (
                    grec.armory_equipped_consumed.raw
                )
            if grec.good_id in cum_combat_lost_or_sunk_goods_raw:
                cum_combat_lost_or_sunk_goods_raw[grec.good_id] += (
                    grec.combat_lost_or_sunk_goods.raw
                )

        day_sup: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_dem: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_con: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_wp_num: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_sp_sum: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_rice_origin_surplus = Fraction(0, 1)
        day_rice_non_origin_demand = Fraction(0, 1)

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

            city_rice_prod = Fraction(0, 1)
            for irec in crep.settlement.inventory_conservation:
                gid = irec.good_id
                if gid in day_sup:
                    out_f = Fraction(irec.new_output.raw, irec.new_output.scale)
                    day_sup[gid] += out_f
                    if gid == "rice":
                        city_rice_prod = out_f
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
            rice_dem_cid = city_dem.get("rice", Fraction(0, 1))
            if cid in rice_origin_set:
                day_rice_origin_surplus += city_rice_prod - rice_dem_cid
            else:
                day_rice_non_origin_demand += rice_dem_cid

        city_count_frac = Fraction(len(ds.city_reports), 1)
        sum_rice_origin_surplus += day_rice_origin_surplus
        sum_rice_non_origin_demand += day_rice_non_origin_demand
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

        _drain_ledger_entries()
        ledger.archive_entries(
            up_to_seq=last_ledger_seq,
            prune_rounds_up_to=day_idx,
        )

        phase_timings["harness_daily_stats"] = (
            phase_timings.get("harness_daily_stats", 0.0)
            + (time.perf_counter() - t_hstats)
        )

        if day_idx not in milestone_set:
            continue

        # === 到達里程碑：安全排空增量分類帳游標＋全帳重播＋完整快照 ===
        t_snap_start = time.perf_counter()
        _drain_ledger_entries()

        elapsed_so_far = time.perf_counter() - t0
        elapsed_ticks = tick_rep.tick_index
        ms_per_tick_now = (
            (elapsed_so_far * float(MS_PER_SECOND)) / elapsed_ticks
            if elapsed_ticks > 0
            else 0.0
        )
        peak_mb_now = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / float(BYTES_PER_KIB)

        full_replay = ledger.verify_conservation(full_replay=True)
        added_crews = built.trader_ai.added_ship_crews()
        added_total_crew = sum(added_crews.values())
        tavern_recruited = (
            built.tavern_manager.total_crew_recruited
            if built.tavern_manager is not None
            else 0
        )
        combat_lost = (
            built.naval_combat.total_crew_combat_lost
            if built.naval_combat is not None
            else 0
        )
        combat_captured = (
            built.naval_combat.total_crew_captured_joined
            if built.naval_combat is not None
            else 0
        )
        expected_total_crew = (
            initial_total_crew
            + added_total_crew
            + tavern_recruited
            + combat_captured
            - combat_lost
        )
        cur_crews = world.fleet_registry.snapshot_ship_crews()
        cur_total_crew = sum(cur_crews.values())
        oob_ship_count = 0
        for fl_chk in world.fleet_registry.list_fleets():
            for sh_chk in fl_chk.ships:
                c_cap = (
                    sh_chk.ship_type.max_crew
                    if sh_chk.ship_type.max_crew > 0
                    else sh_chk.ship_type.standard_crew
                )
                if sh_chk.effective_crew_count < 0 or (
                    c_cap > 0 and sh_chk.effective_crew_count > c_cap
                ):
                    oob_ship_count += 1
        crew_mismatch_count = abs(cur_total_crew - expected_total_crew) + oob_ship_count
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

        # 商人遙測、多船隊彙總與逐帳核對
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
        sum_sl_local_qty_raw = 0
        sum_sl_reloc_qty_raw = 0
        sum_liner_sl_local = 0
        sum_roamer_sl_local = 0
        sum_liner_sl_local_qty_raw = 0
        sum_roamer_sl_local_qty_raw = 0
        sum_tot_dep = 0
        sum_crowded_dep = 0
        max_other_dest_all = 0
        sum_same_good_crowded = 0
        max_same_good_other_all = 0
        sum_top_k_dispersed = 0
        sum_preventive_restock = 0
        sum_expected_profit_raw = 0
        sum_sell_rev_raw = 0
        total_ship_days_all = 0
        dip_negative_count = 0
        sum_all_load_ratio = Fraction(0, 1)
        sum_trade_load_ratio = Fraction(0, 1)
        sum_trade_cargo_space = Fraction(0, 1)
        sum_goods_bought_space = Fraction(0, 1)
        sum_rice_shipped_raw = 0
        sum_sailing_ticks_all = 0
        sum_port_stay_ticks_all = 0
        sum_repair_extra_ticks_all = 0
        sum_lighterage_extra_ticks_all = 0
        sum_idle_ticks_all = 0
        total_cargo_capacity_all = Fraction(0, 1)
        total_fleet_count = 0
        total_ship_count = 0
        total_ships_added = 0
        total_ship_purchase_raw = 0
        total_ship_repair_raw = 0
        total_harbor_lighterage_raw = 0

        ship_type_acc: dict[str, dict[str, Any]] = {
            st.ship_type_id: {
                "ship_type_id": st.ship_type_id,
                "name_zh_tw": st.name_zh_tw,
                "cargo_capacity_per_ship": round(
                    float(st.cargo_capacity), QTY_ROUND_DIGITS
                ),
                "fleet_count": 0,
                "ship_count": 0,
                "ships_added": 0,
                "cargo_capacity_total": Fraction(0, 1),
                "standard_crew_total": 0,
                "total_departures": 0,
                "trade_dispatches": 0,
                "empty_reposition_dispatches": 0,
                "reposition_piggyback_dispatches": 0,
                "chained_empty_repositions": 0,
                "sum_all_load_ratio": Fraction(0, 1),
                "sum_trade_load_ratio": Fraction(0, 1),
                "sum_trade_cargo_space": Fraction(0, 1),
                "goods_bought_space": Fraction(0, 1),
                "rice_bought_raw": 0,
                "sailing_ticks": 0,
                "port_stay_ticks": 0,
                "repair_extra_ticks": 0,
                "lighterage_extra_ticks": 0,
                "idle_ticks": 0,
                "ship_days": 0,
                "expected_trade_profit_raw": 0,
            }
            for st in bundle.ship_types
        }

        for tr in bundle.world_map.traders:
            tid = tr.trader_id
            if tid not in built.trader_accounts:
                continue
            acct = built.trader_accounts[tid]
            init_raw = initial_cash_raw_by_trader[tid]
            min_raw = ledger.min_balance_of(acct).raw
            fin_raw = ledger.balance_of(acct).raw
            if min_raw < 0:
                dip_negative_count += 1
            if first_trough or min_raw < worst_trough_raw:
                worst_trough_raw = min_raw
                first_trough = False

            net_cash_delta_raw = fin_raw - init_raw
            ledger_net_raw = (
                sell_rev_raw[tid]
                - buy_spend_raw[tid]
                - trade_tax_raw[tid]
                - crew_wage_raw[tid]
                - ship_purchase_raw[tid]
                - ship_repair_raw[tid]
                - harbor_lighterage_raw[tid]
                - sailor_recruitment_raw[tid]
                - pirate_ransom_raw[tid]
                + naval_bounty_raw[tid]
            )
            pnl_diff_raw = ledger_net_raw - net_cash_delta_raw
            max_trader_pnl_diff_raw = max(max_trader_pnl_diff_raw, abs(pnl_diff_raw))
            total_ship_purchase_raw += ship_purchase_raw[tid]
            total_ship_repair_raw += ship_repair_raw[tid]
            total_harbor_lighterage_raw += harbor_lighterage_raw[tid]
            sum_sell_rev_raw += sell_rev_raw[tid]

            net_profit_whole = round(net_cash_delta_raw / m_scale, MONEY_ROUND_DIGITS)
            profit_wholes.append(net_profit_whole)

            fl0 = tr.fleets[0]
            tr_fleet_ids: list[str] = []
            tr_ship_type_ids: list[str] = []
            tr_ship_count = 0
            tr_ships_added = 0
            tr_fleet_cap = Fraction(0, 1)
            tr_crew_total = 0
            tr_s_ticks = 0
            tr_p_ticks = 0
            tr_r_ticks = 0
            tr_l_ticks = 0
            tr_i_ticks = 0
            tr_tot_dep = 0
            tr_trade_dep = 0
            tr_empty_rep = 0
            tr_piggyback = 0
            tr_chained_empty = 0
            tr_sl_local = 0
            tr_sl_reloc = 0
            tr_sl_local_qty_raw = 0
            tr_sl_reloc_qty_raw = 0
            tr_liner_sl_local = 0
            tr_roamer_sl_local = 0
            tr_liner_sl_local_qty_raw = 0
            tr_roamer_sl_local_qty_raw = 0
            tr_bo_deliv = 0
            tr_bo_qty_raw = 0
            tr_home_arr = 0
            tr_crowded_dep = 0
            tr_max_other = 0
            tr_same_good_crowded = 0
            tr_max_same_good_other = 0
            tr_top_k_disp = 0
            tr_prev_restock = 0
            tr_exp_profit_raw = 0
            tr_ship_days = 0
            tr_sum_all_ratio = Fraction(0, 1)
            tr_sum_trd_ratio = Fraction(0, 1)
            tr_sum_trd_space = Fraction(0, 1)
            tr_goods_bought_space = Fraction(0, 1)
            tr_rice_bought_raw = 0
            tr_liner_trade = 0
            tr_roamer_trade = 0

            for tr_fl in tr.fleets:
                fid = tr_fl.fleet_id
                if not world.fleet_registry.has_fleet(fid):
                    continue
                live_fl = world.fleet_registry.get_fleet(fid)
                st_id = live_fl.ships[0].ship_type.ship_type_id
                fl_ship_count = len(live_fl.ships)
                fl_cap = live_fl.total_cargo_capacity
                fl_crew = sum(
                    sh.crew_count if sh.crew_count is not None else 0
                    for sh in live_fl.ships
                )
                snap = fleet_snaps.get(fid) or FleetAITelemetry(
                    fleet_id=fid,
                    home_port_id=live_fl.home_port_id,
                    trade_dispatches=0,
                    empty_reposition_dispatches=0,
                    stop_loss_local_liquidations=0,
                    stop_loss_relocation_dispatches=0,
                    home_arrivals=0,
                    total_departures=0,
                    sum_departure_load_ratio=Fraction(0, 1),
                    goods_bought_qty_raw=0,
                    goods_bought_space=Fraction(0, 1),
                    goods_sold_qty_raw=0,
                    max_other_fleets_same_dest=0,
                    departures_with_3plus_en_route=0,
                )

                s_ticks = sailing_ticks_by_fleet[fid]
                p_ticks = port_stay_ticks_by_fleet[fid]
                r_ticks = repair_extra_ticks_by_fleet[fid]
                l_ticks = lighterage_extra_ticks_by_fleet[fid]
                i_ticks = idle_ticks_by_fleet[fid]
                created_tick_fl = (
                    world.rival_fleet_evolver.created_tick_of_fleet(fid)
                    if world.rival_fleet_evolver is not None
                    else 0
                )
                expected_fl_ticks = max(0, elapsed_ticks - created_tick_fl)
                if (s_ticks + p_ticks + r_ticks + l_ticks + i_ticks) != expected_fl_ticks:
                    fleet_time_mismatch_count += 1

                fl_ship_days = ship_days_by_fleet.get(fid, 0)
                rice_raw = snap.goods_bought_qty_raw_by_good.get("rice", 0)

                total_fleet_count += 1
                total_ship_count += fl_ship_count
                total_ships_added += snap.ships_added
                total_cargo_capacity_all += fl_cap
                tr_fleet_ids.append(fid)
                tr_ship_type_ids.append(st_id)
                tr_ship_count += fl_ship_count
                tr_ships_added += snap.ships_added
                tr_fleet_cap += fl_cap
                tr_crew_total += fl_crew
                tr_s_ticks += s_ticks
                tr_p_ticks += p_ticks
                tr_r_ticks += r_ticks
                tr_l_ticks += l_ticks
                tr_i_ticks += i_ticks
                tr_tot_dep += snap.total_departures
                tr_trade_dep += snap.trade_dispatches
                tr_empty_rep += snap.empty_reposition_dispatches
                tr_piggyback += snap.reposition_piggyback_dispatches
                tr_chained_empty += snap.chained_empty_repositions
                tr_sl_local += snap.stop_loss_local_liquidations
                tr_sl_reloc += snap.stop_loss_relocation_dispatches
                tr_sl_local_qty_raw += snap.stop_loss_local_sold_qty_raw
                tr_sl_reloc_qty_raw += snap.stop_loss_relocation_qty_raw
                tr_liner_sl_local += snap.liner_stop_loss_local_liquidations
                tr_roamer_sl_local += snap.roamer_stop_loss_local_liquidations
                tr_liner_sl_local_qty_raw += snap.liner_stop_loss_local_sold_qty_raw
                tr_roamer_sl_local_qty_raw += snap.roamer_stop_loss_local_sold_qty_raw
                tr_bo_deliv += snap.buy_order_deliveries
                tr_bo_qty_raw += snap.buy_order_delivered_qty_raw
                tr_home_arr += snap.home_arrivals
                tr_crowded_dep += snap.departures_with_3plus_en_route
                tr_max_other = max(tr_max_other, snap.max_other_fleets_same_dest)
                tr_same_good_crowded += snap.departures_with_3plus_same_good_en_route
                tr_max_same_good_other = max(
                    tr_max_same_good_other, snap.max_other_fleets_same_dest_good
                )
                tr_top_k_disp += snap.top_k_dispersed_dispatches
                tr_prev_restock += snap.preventive_restock_dispatches
                tr_exp_profit_raw += snap.expected_trade_profit_raw_total
                tr_ship_days += fl_ship_days
                tr_sum_all_ratio += snap.sum_departure_load_ratio
                tr_sum_trd_ratio += snap.sum_trade_load_ratio
                tr_sum_trd_space += snap.sum_trade_cargo_space
                tr_goods_bought_space += snap.goods_bought_space
                tr_rice_bought_raw += rice_raw
                tr_liner_trade += snap.liner_trade_dispatches
                tr_roamer_trade += snap.roamer_trade_dispatches

                sum_buy_order_deliveries += snap.buy_order_deliveries
                sum_buy_order_qty_raw += snap.buy_order_delivered_qty_raw
                sum_trade_dispatches += snap.trade_dispatches
                sum_piggyback += snap.reposition_piggyback_dispatches
                sum_empty_rep += snap.empty_reposition_dispatches
                sum_chained_empty += snap.chained_empty_repositions
                sum_sl_local += snap.stop_loss_local_liquidations
                sum_sl_reloc += snap.stop_loss_relocation_dispatches
                sum_sl_local_qty_raw += snap.stop_loss_local_sold_qty_raw
                sum_sl_reloc_qty_raw += snap.stop_loss_relocation_qty_raw
                sum_liner_sl_local += snap.liner_stop_loss_local_liquidations
                sum_roamer_sl_local += snap.roamer_stop_loss_local_liquidations
                sum_liner_sl_local_qty_raw += snap.liner_stop_loss_local_sold_qty_raw
                sum_roamer_sl_local_qty_raw += snap.roamer_stop_loss_local_sold_qty_raw
                sum_tot_dep += snap.total_departures
                sum_crowded_dep += snap.departures_with_3plus_en_route
                max_other_dest_all = max(
                    max_other_dest_all, snap.max_other_fleets_same_dest
                )
                sum_same_good_crowded += snap.departures_with_3plus_same_good_en_route
                max_same_good_other_all = max(
                    max_same_good_other_all, snap.max_other_fleets_same_dest_good
                )
                sum_top_k_dispersed += snap.top_k_dispersed_dispatches
                sum_preventive_restock += snap.preventive_restock_dispatches
                sum_expected_profit_raw += snap.expected_trade_profit_raw_total
                total_ship_days_all += fl_ship_days
                sum_all_load_ratio += snap.sum_departure_load_ratio
                sum_trade_load_ratio += snap.sum_trade_load_ratio
                sum_trade_cargo_space += snap.sum_trade_cargo_space
                sum_goods_bought_space += snap.goods_bought_space
                sum_rice_shipped_raw += rice_raw
                sum_sailing_ticks_all += s_ticks
                sum_port_stay_ticks_all += p_ticks
                sum_repair_extra_ticks_all += r_ticks
                sum_lighterage_extra_ticks_all += l_ticks
                sum_idle_ticks_all += i_ticks

                st_bucket = ship_type_acc[st_id]
                st_bucket["fleet_count"] += 1
                st_bucket["ship_count"] += fl_ship_count
                st_bucket["ships_added"] += snap.ships_added
                st_bucket["cargo_capacity_total"] += fl_cap
                st_bucket["standard_crew_total"] += fl_crew
                st_bucket["total_departures"] += snap.total_departures
                st_bucket["trade_dispatches"] += snap.trade_dispatches
                st_bucket["empty_reposition_dispatches"] += (
                    snap.empty_reposition_dispatches
                )
                st_bucket["reposition_piggyback_dispatches"] += (
                    snap.reposition_piggyback_dispatches
                )
                st_bucket["chained_empty_repositions"] += snap.chained_empty_repositions
                st_bucket["sum_all_load_ratio"] += snap.sum_departure_load_ratio
                st_bucket["sum_trade_load_ratio"] += snap.sum_trade_load_ratio
                st_bucket["sum_trade_cargo_space"] += snap.sum_trade_cargo_space
                st_bucket["goods_bought_space"] += snap.goods_bought_space
                st_bucket["rice_bought_raw"] += rice_raw
                st_bucket["sailing_ticks"] += s_ticks
                st_bucket["port_stay_ticks"] += p_ticks
                st_bucket["repair_extra_ticks"] += r_ticks
                st_bucket["lighterage_extra_ticks"] += l_ticks
                st_bucket["idle_ticks"] += i_ticks
                st_bucket["ship_days"] += fl_ship_days
                st_bucket["expected_trade_profit_raw"] += (
                    snap.expected_trade_profit_raw_total
                )

            avg_load_pct = (
                round(
                    float(tr_sum_all_ratio / tr_tot_dep) * float(PERCENT_MULTIPLIER),
                    PCT_ROUND_DIGITS,
                )
                if tr_tot_dep > 0
                else 0.0
            )
            avg_trade_load_pct = (
                round(
                    float(tr_sum_trd_ratio / tr_trade_dep) * float(PERCENT_MULTIPLIER),
                    PCT_ROUND_DIGITS,
                )
                if tr_trade_dep > 0
                else 0.0
            )
            trader_records.append(
                {
                    "trader_id": tid,
                    "fleet_id": fl0.fleet_id,
                    "fleet_count": len(tr.fleets),
                    "ship_count": tr_ship_count,
                    "ships_added": tr_ships_added,
                    "fleet_ids": tr_fleet_ids,
                    "home_port_id": fl0.home_port_id,
                    "bound_to_home_port": fl0.bound_to_home_port,
                    "ship_type_id": tr_ship_type_ids[0],
                    "ship_type_ids": tr_ship_type_ids,
                    "cargo_capacity_space": round(
                        float(tr_fleet_cap), QTY_ROUND_DIGITS
                    ),
                    "standard_crew": tr_crew_total,
                    "initial_cash_whole": round(init_raw / m_scale, MONEY_ROUND_DIGITS),
                    "min_balance_whole": round(min_raw / m_scale, MONEY_ROUND_DIGITS),
                    "final_balance_whole": round(fin_raw / m_scale, MONEY_ROUND_DIGITS),
                    "net_profit_whole": net_profit_whole,
                    "expected_trade_profit_whole": round(
                        tr_exp_profit_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "ship_days": tr_ship_days,
                    "net_profit_per_ship_day": (
                        round(net_profit_whole / float(tr_ship_days), MONEY_ROUND_DIGITS)
                        if tr_ship_days > 0
                        else 0.0
                    ),
                    "goods_buy_spend_whole": round(
                        buy_spend_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "goods_sell_revenue_whole": round(
                        sell_rev_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "trade_tax_paid_whole": round(
                        trade_tax_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "crew_wage_paid_whole": round(
                        crew_wage_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "ship_purchase_spend_whole": round(
                        ship_purchase_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "ship_repair_spend_whole": round(
                        ship_repair_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "repair_extra_ticks": tr_r_ticks,
                    "repair_extra_days": round(tr_r_ticks / tpd_float, PCT_ROUND_DIGITS),
                    "harbor_lighterage_spend_whole": round(
                        harbor_lighterage_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "lighterage_extra_ticks": tr_l_ticks,
                    "lighterage_extra_days": round(tr_l_ticks / tpd_float, PCT_ROUND_DIGITS),
                    "pnl_reconciliation_diff_raw": pnl_diff_raw,
                    "total_departures": tr_tot_dep,
                    "trade_dispatches": tr_trade_dep,
                    "empty_reposition_dispatches": tr_empty_rep,
                    "reposition_piggyback_dispatches": tr_piggyback,
                    "chained_empty_repositions": tr_chained_empty,
                    "stop_loss_local_liquidations": tr_sl_local,
                    "stop_loss_relocation_dispatches": tr_sl_reloc,
                    "stop_loss_local_sold_qty": round(
                        tr_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "stop_loss_relocation_qty": round(
                        tr_sl_reloc_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "liner_stop_loss_local_liquidations": tr_liner_sl_local,
                    "roamer_stop_loss_local_liquidations": tr_roamer_sl_local,
                    "liner_stop_loss_local_sold_qty": round(
                        tr_liner_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "roamer_stop_loss_local_sold_qty": round(
                        tr_roamer_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "buy_order_deliveries": tr_bo_deliv,
                    "buy_order_delivered_qty": round(
                        tr_bo_qty_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "goods_bought_space": round(
                        float(tr_goods_bought_space), QTY_ROUND_DIGITS
                    ),
                    "rice_bought_qty": round(
                        tr_rice_bought_raw / q_scale, QTY_ROUND_DIGITS
                    ),
                    "home_arrivals": tr_home_arr,
                    "avg_load_ratio_pct": avg_load_pct,
                    "avg_trade_load_ratio_pct": avg_trade_load_pct,
                    "departures_with_3plus_en_route": tr_crowded_dep,
                    "max_other_fleets_same_dest": tr_max_other,
                    "departures_with_3plus_same_good_en_route": tr_same_good_crowded,
                    "max_other_fleets_same_dest_good": tr_max_same_good_other,
                    "top_k_dispersed_dispatches": tr_top_k_disp,
                    "preventive_restock_dispatches": tr_prev_restock,
                    "sailing_days": round(tr_s_ticks / tpd_float, PCT_ROUND_DIGITS),
                    "port_stay_days": round(tr_p_ticks / tpd_float, PCT_ROUND_DIGITS),
                    "idle_days": round(tr_i_ticks / tpd_float, PCT_ROUND_DIGITS),
                    "archetype": tr.archetype.value,
                    "liner_trade_dispatches": tr_liner_trade,
                    "roamer_trade_dispatches": tr_roamer_trade,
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
        same_good_crowd_pct = (
            round(
                (sum_same_good_crowded * float(PERCENT_MULTIPLIER)) / sum_tot_dep,
                PCT_ROUND_DIGITS,
            )
            if sum_tot_dep > 0
            else 0.0
        )
        traders_summary = {
            "trader_count": len(trader_records),
            "total_fleets": total_fleet_count,
            "current_total_ships": total_ship_count,
            "ships_added_total": total_ships_added,
            "ship_purchase_spend_whole": round(
                total_ship_purchase_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "ship_repair_spend_whole": round(
                total_ship_repair_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "harbor_lighterage_spend_whole": round(
                total_harbor_lighterage_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "total_cargo_capacity_space": round(
                float(total_cargo_capacity_all), QTY_ROUND_DIGITS
            ),
            "profitable_count": sum(1 for p in profit_wholes if p > 0.0),
            "dip_negative_count": dip_negative_count,
            "min_net_profit_whole": sorted_profits[0] if sorted_profits else 0.0,
            "median_net_profit_whole": _median_sorted(sorted_profits),
            "max_net_profit_whole": sorted_profits[-1] if sorted_profits else 0.0,
            "total_net_profit_whole": round(sum(profit_wholes), MONEY_ROUND_DIGITS),
            "total_expected_trade_profit_whole": round(
                sum_expected_profit_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "total_ship_days": total_ship_days_all,
            "net_profit_per_ship_day": (
                round(sum(profit_wholes) / float(total_ship_days_all), MONEY_ROUND_DIGITS)
                if total_ship_days_all > 0
                else 0.0
            ),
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
            "stop_loss_local_sold_qty": round(
                sum_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
            ),
            "stop_loss_relocation_qty": round(
                sum_sl_reloc_qty_raw / q_scale, QTY_ROUND_DIGITS
            ),
            "liner_stop_loss_local_liquidations": sum_liner_sl_local,
            "roamer_stop_loss_local_liquidations": sum_roamer_sl_local,
            "liner_stop_loss_local_sold_qty": round(
                sum_liner_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
            ),
            "roamer_stop_loss_local_sold_qty": round(
                sum_roamer_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
            ),
            "total_departures": sum_tot_dep,
            "departures_3plus_en_route": sum_crowded_dep,
            "clustering_3plus_pct": crowd_pct,
            "max_other_fleets_same_dest": max_other_dest_all,
            "departures_3plus_same_good_en_route": sum_same_good_crowded,
            "same_good_clustering_3plus_pct": same_good_crowd_pct,
            "max_other_fleets_same_dest_good": max_same_good_other_all,
            "top_k_dispersed_dispatches": sum_top_k_dispersed,
            "preventive_restock_dispatches": sum_preventive_restock,
        }

        archetype_groups: dict[str, list[dict[str, Any]]] = {}
        for rec in trader_records:
            arch_key = str(rec["archetype"])
            archetype_groups.setdefault(arch_key, []).append(rec)
        archetype_summaries: dict[str, dict[str, Any]] = {}
        for arch_key, recs_in_arch in sorted(archetype_groups.items()):
            cnt_arch = len(recs_in_arch)
            tot_net_arch = sum(float(r["net_profit_whole"]) for r in recs_in_arch)
            weakest_arch = min(
                float(r["final_balance_whole"]) for r in recs_in_arch
            )
            archetype_summaries[arch_key] = {
                "count": cnt_arch,
                "ship_count": sum(int(r["ship_count"]) for r in recs_in_arch),
                "ships_added": sum(int(r["ships_added"]) for r in recs_in_arch),
                "ship_purchase_spend_whole": round(
                    sum(float(r["ship_purchase_spend_whole"]) for r in recs_in_arch),
                    MONEY_ROUND_DIGITS,
                ),
                "ship_repair_spend_whole": round(
                    sum(float(r["ship_repair_spend_whole"]) for r in recs_in_arch),
                    MONEY_ROUND_DIGITS,
                ),
                "harbor_lighterage_spend_whole": round(
                    sum(float(r["harbor_lighterage_spend_whole"]) for r in recs_in_arch),
                    MONEY_ROUND_DIGITS,
                ),
                "total_net_profit_whole": round(tot_net_arch, MONEY_ROUND_DIGITS),
                "avg_net_profit_whole": round(
                    tot_net_arch / float(cnt_arch), MONEY_ROUND_DIGITS
                ),
                "weakest_final_balance_whole": round(
                    weakest_arch, MONEY_ROUND_DIGITS
                ),
                "liner_trade_dispatches": sum(
                    int(r["liner_trade_dispatches"]) for r in recs_in_arch
                ),
                "roamer_trade_dispatches": sum(
                    int(r["roamer_trade_dispatches"]) for r in recs_in_arch
                ),
                "liner_stop_loss_local_liquidations": sum(
                    int(r["liner_stop_loss_local_liquidations"]) for r in recs_in_arch
                ),
                "roamer_stop_loss_local_liquidations": sum(
                    int(r["roamer_stop_loss_local_liquidations"]) for r in recs_in_arch
                ),
                "liner_stop_loss_local_sold_qty": round(
                    sum(float(r["liner_stop_loss_local_sold_qty"]) for r in recs_in_arch),
                    QTY_ROUND_DIGITS,
                ),
                "roamer_stop_loss_local_sold_qty": round(
                    sum(float(r["roamer_stop_loss_local_sold_qty"]) for r in recs_in_arch),
                    QTY_ROUND_DIGITS,
                ),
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

        # 全船隊 × 各船型 × 米糧跨海運力專項統計
        rice_cargo_space = goods_by_id["rice"].cargo_space
        total_produced_space = sum(
            (sum_supply[gid] * goods_by_id[gid].cargo_space for gid in active_goods),
            Fraction(0, 1),
        )
        avg_daily_produced_space = total_produced_space / days_frac
        avg_daily_shipped_space = sum_goods_bought_space / days_frac
        shipped_vs_produced_space_pct = (
            (sum_goods_bought_space * PERCENT_MULTIPLIER) / total_produced_space
            if total_produced_space > 0
            else Fraction(0, 1)
        )
        rice_shipped_qty = Fraction(sum_rice_shipped_raw, q_scale)
        rice_shipped_space = rice_shipped_qty * rice_cargo_space
        rice_share_of_shipped_pct = (
            (rice_shipped_space * PERCENT_MULTIPLIER) / sum_goods_bought_space
            if sum_goods_bought_space > 0
            else Fraction(0, 1)
        )
        avg_daily_rice_shipped = rice_shipped_qty / days_frac
        avg_daily_rice_origin_surplus = sum_rice_origin_surplus / days_frac
        avg_daily_rice_non_origin_demand = sum_rice_non_origin_demand / days_frac
        rice_vs_non_origin_pct = (
            (rice_shipped_qty * PERCENT_MULTIPLIER) / sum_rice_non_origin_demand
            if sum_rice_non_origin_demand > 0
            else Fraction(0, 1)
        )
        rice_vs_origin_surplus_pct = (
            (rice_shipped_qty * PERCENT_MULTIPLIER) / sum_rice_origin_surplus
            if sum_rice_origin_surplus > 0
            else Fraction(0, 1)
        )
        total_fleet_ticks = total_fleet_count * elapsed_ticks

        by_ship_type_rows: list[dict[str, Any]] = []
        for st in bundle.ship_types:
            st_b = ship_type_acc[st.ship_type_id]
            st_fcount = int(st_b["fleet_count"])
            if st_fcount == 0:
                continue
            st_tot_dep = int(st_b["total_departures"])
            st_trd_dep = int(st_b["trade_dispatches"])
            st_emp_dep = int(st_b["empty_reposition_dispatches"])
            st_s_ticks = int(st_b["sailing_ticks"])
            st_p_ticks = int(st_b["port_stay_ticks"])
            st_i_ticks = int(st_b["idle_ticks"])
            st_fleet_ticks = st_fcount * elapsed_ticks
            st_rice_qty = Fraction(int(st_b["rice_bought_raw"]), q_scale)
            st_rice_space = st_rice_qty * rice_cargo_space
            st_shipped_space = st_b["goods_bought_space"]
            by_ship_type_rows.append(
                {
                    "ship_type_id": st_b["ship_type_id"],
                    "name_zh_tw": st_b["name_zh_tw"],
                    "cargo_capacity_per_ship": st_b["cargo_capacity_per_ship"],
                    "fleet_count": st_fcount,
                    "ship_count": int(st_b["ship_count"]),
                    "ships_added": int(st_b["ships_added"]),
                    "cargo_capacity_total": round(
                        float(st_b["cargo_capacity_total"]), QTY_ROUND_DIGITS
                    ),
                    "standard_crew_total": int(st_b["standard_crew_total"]),
                    "total_departures": st_tot_dep,
                    "trade_dispatches": st_trd_dep,
                    "empty_reposition_dispatches": st_emp_dep,
                    "reposition_piggyback_dispatches": int(
                        st_b["reposition_piggyback_dispatches"]
                    ),
                    "chained_empty_repositions": int(st_b["chained_empty_repositions"]),
                    "empty_dispatch_ratio_pct": (
                        round(
                            (st_emp_dep * float(PERCENT_MULTIPLIER)) / st_tot_dep,
                            PCT_ROUND_DIGITS,
                        )
                        if st_tot_dep > 0
                        else 0.0
                    ),
                    "avg_all_load_ratio_pct": (
                        round(
                            float(st_b["sum_all_load_ratio"] / st_tot_dep)
                            * float(PERCENT_MULTIPLIER),
                            PCT_ROUND_DIGITS,
                        )
                        if st_tot_dep > 0
                        else 0.0
                    ),
                    "avg_trade_load_ratio_pct": (
                        round(
                            float(st_b["sum_trade_load_ratio"] / st_trd_dep)
                            * float(PERCENT_MULTIPLIER),
                            PCT_ROUND_DIGITS,
                        )
                        if st_trd_dep > 0
                        else 0.0
                    ),
                    "avg_trade_cargo_space": (
                        round(
                            float(st_b["sum_trade_cargo_space"] / st_trd_dep),
                            QTY_ROUND_DIGITS,
                        )
                        if st_trd_dep > 0
                        else 0.0
                    ),
                    "total_shipped_space": round(
                        float(st_shipped_space), QTY_ROUND_DIGITS
                    ),
                    "avg_daily_shipped_space": round(
                        float(st_shipped_space / days_frac), QTY_ROUND_DIGITS
                    ),
                    "sailing_time_share_pct": (
                        round(
                            (st_s_ticks * float(PERCENT_MULTIPLIER)) / st_fleet_ticks,
                            PCT_ROUND_DIGITS,
                        )
                        if st_fleet_ticks > 0
                        else 0.0
                    ),
                    "port_stay_time_share_pct": (
                        round(
                            (st_p_ticks * float(PERCENT_MULTIPLIER)) / st_fleet_ticks,
                            PCT_ROUND_DIGITS,
                        )
                        if st_fleet_ticks > 0
                        else 0.0
                    ),
                    "idle_time_share_pct": (
                        round(
                            (st_i_ticks * float(PERCENT_MULTIPLIER)) / st_fleet_ticks,
                            PCT_ROUND_DIGITS,
                        )
                        if st_fleet_ticks > 0
                        else 0.0
                    ),
                    "avg_sailing_days_per_fleet": round(
                        st_s_ticks / (tpd_float * st_fcount), PCT_ROUND_DIGITS
                    ),
                    "avg_idle_days_per_fleet": round(
                        st_i_ticks / (tpd_float * st_fcount), PCT_ROUND_DIGITS
                    ),
                    "rice_shipped_qty": round(float(st_rice_qty), QTY_ROUND_DIGITS),
                    "rice_shipped_space": round(float(st_rice_space), QTY_ROUND_DIGITS),
                    "ship_days": int(st_b["ship_days"]),
                    "expected_trade_profit_whole": round(
                        int(st_b["expected_trade_profit_raw"]) / m_scale,
                        MONEY_ROUND_DIGITS,
                    ),
                    "expected_profit_per_ship_day": (
                        round(
                            (int(st_b["expected_trade_profit_raw"]) / m_scale)
                            / float(st_b["ship_days"]),
                            MONEY_ROUND_DIGITS,
                        )
                        if int(st_b["ship_days"]) > 0
                        else 0.0
                    ),
                    "shipped_space_per_ship_day": (
                        round(
                            float(st_shipped_space) / float(st_b["ship_days"]),
                            QTY_ROUND_DIGITS,
                        )
                        if int(st_b["ship_days"]) > 0
                        else 0.0
                    ),
                }
            )

        live_all_fleets = list(world.fleet_registry.list_fleets())
        off_ids_set = world.official_staple_trader_ids
        live_official_fleets = [
            f for f in live_all_fleets if f.owner_account.entity_id in off_ids_set
        ]
        live_rival_fleets = [
            f
            for f in live_all_fleets
            if f.owner_account.account_type is AccountType.TRADER
            and f.owner_account.entity_id not in off_ids_set
        ]
        live_ship_type_counts: dict[str, int] = {}
        for lf in live_rival_fleets:
            for sh in lf.ships:
                sid_t = sh.ship_type.ship_type_id
                live_ship_type_counts[sid_t] = live_ship_type_counts.get(sid_t, 0) + 1
        os_svc = world.official_staple_service
        q_scale_val = world.config.qty_scale
        shipping_capacity = {
            "trader_count": len(built.trader_accounts),
            "official_staple_fleet_count": len(live_official_fleets),
            "official_staple_total_trips": os_svc.total_trips if os_svc is not None else 0,
            "official_staple_units_moved": (
                round(os_svc.total_units_moved_raw / q_scale_val, QTY_ROUND_DIGITS)
                if os_svc is not None
                else 0.0
            ),
            "official_staple_emergency_trips": (
                os_svc.emergency_trips if os_svc is not None else 0
            ),
            "official_staple_emergency_units_moved": (
                round(os_svc.emergency_units_moved_raw / q_scale_val, QTY_ROUND_DIGITS)
                if os_svc is not None
                else 0.0
            ),
            "rival_fleet_count": len(live_rival_fleets),
            "rival_ship_type_counts": live_ship_type_counts,
            "fleet_count": len(live_all_fleets),
            "current_total_ships": sum(len(f.ships) for f in live_all_fleets),
            "ships_added_total": total_ships_added,
            "ship_purchase_spend_whole": round(
                total_ship_purchase_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "total_cargo_capacity_space": round(
                float(total_cargo_capacity_all), QTY_ROUND_DIGITS
            ),
            "total_ship_days": total_ship_days_all,
            "total_departures": sum_tot_dep,
            "trade_dispatches": sum_trade_dispatches,
            "departures_3plus_en_route": sum_crowded_dep,
            "clustering_3plus_pct": crowd_pct,
            "departures_3plus_same_good_en_route": sum_same_good_crowded,
            "same_good_clustering_3plus_pct": same_good_crowd_pct,
            "shipped_space_per_ship_day": (
                round(float(sum_goods_bought_space) / float(total_ship_days_all), QTY_ROUND_DIGITS)
                if total_ship_days_all > 0
                else 0.0
            ),
            "net_profit_per_ship_day": (
                round(sum(profit_wholes) / float(total_ship_days_all), MONEY_ROUND_DIGITS)
                if total_ship_days_all > 0
                else 0.0
            ),
            "revenue_per_ship_day": (
                round((sum_sell_rev_raw / m_scale) / float(total_ship_days_all), MONEY_ROUND_DIGITS)
                if total_ship_days_all > 0
                else 0.0
            ),
            "empty_reposition_dispatches": sum_empty_rep,
            "reposition_piggyback_dispatches": sum_piggyback,
            "chained_empty_repositions": sum_chained_empty,
            "empty_dispatch_ratio_pct": (
                round(
                    (sum_empty_rep * float(PERCENT_MULTIPLIER)) / sum_tot_dep,
                    PCT_ROUND_DIGITS,
                )
                if sum_tot_dep > 0
                else 0.0
            ),
            "avg_all_load_ratio_pct": (
                round(
                    float(sum_all_load_ratio / sum_tot_dep)
                    * float(PERCENT_MULTIPLIER),
                    PCT_ROUND_DIGITS,
                )
                if sum_tot_dep > 0
                else 0.0
            ),
            "avg_trade_load_ratio_pct": (
                round(
                    float(sum_trade_load_ratio / sum_trade_dispatches)
                    * float(PERCENT_MULTIPLIER),
                    PCT_ROUND_DIGITS,
                )
                if sum_trade_dispatches > 0
                else 0.0
            ),
            "avg_trade_cargo_space": (
                round(
                    float(sum_trade_cargo_space / sum_trade_dispatches),
                    QTY_ROUND_DIGITS,
                )
                if sum_trade_dispatches > 0
                else 0.0
            ),
            "total_shipped_space": round(
                float(sum_goods_bought_space), QTY_ROUND_DIGITS
            ),
            "avg_daily_shipped_space": round(
                float(avg_daily_shipped_space), QTY_ROUND_DIGITS
            ),
            "total_produced_space": round(
                float(total_produced_space), QTY_ROUND_DIGITS
            ),
            "avg_daily_produced_space": round(
                float(avg_daily_produced_space), QTY_ROUND_DIGITS
            ),
            "shipped_vs_produced_space_pct": round(
                float(shipped_vs_produced_space_pct), PCT_ROUND_DIGITS
            ),
            "sailing_time_share_pct": (
                round(
                    (sum_sailing_ticks_all * float(PERCENT_MULTIPLIER))
                    / total_fleet_ticks,
                    PCT_ROUND_DIGITS,
                )
                if total_fleet_ticks > 0
                else 0.0
            ),
            "port_stay_time_share_pct": (
                round(
                    (sum_port_stay_ticks_all * float(PERCENT_MULTIPLIER))
                    / total_fleet_ticks,
                    PCT_ROUND_DIGITS,
                )
                if total_fleet_ticks > 0
                else 0.0
            ),
            "repair_extra_time_share_pct": (
                round(
                    (sum_repair_extra_ticks_all * float(PERCENT_MULTIPLIER))
                    / total_fleet_ticks,
                    PCT_ROUND_DIGITS,
                )
                if total_fleet_ticks > 0
                else 0.0
            ),
            "lighterage_extra_time_share_pct": (
                round(
                    (sum_lighterage_extra_ticks_all * float(PERCENT_MULTIPLIER))
                    / total_fleet_ticks,
                    PCT_ROUND_DIGITS,
                )
                if total_fleet_ticks > 0
                else 0.0
            ),
            "idle_time_share_pct": (
                round(
                    (sum_idle_ticks_all * float(PERCENT_MULTIPLIER))
                    / total_fleet_ticks,
                    PCT_ROUND_DIGITS,
                )
                if total_fleet_ticks > 0
                else 0.0
            ),
            "avg_sailing_days_per_fleet": (
                round(
                    sum_sailing_ticks_all / (tpd_float * total_fleet_count),
                    PCT_ROUND_DIGITS,
                )
                if total_fleet_count > 0
                else 0.0
            ),
            "avg_idle_days_per_fleet": (
                round(
                    sum_idle_ticks_all / (tpd_float * total_fleet_count),
                    PCT_ROUND_DIGITS,
                )
                if total_fleet_count > 0
                else 0.0
            ),
            "by_ship_type": by_ship_type_rows,
            "rice_logistics": {
                "rice_shipped_total_qty": round(
                    float(rice_shipped_qty), QTY_ROUND_DIGITS
                ),
                "avg_daily_rice_shipped_qty": round(
                    float(avg_daily_rice_shipped), QTY_ROUND_DIGITS
                ),
                "rice_shipped_total_space": round(
                    float(rice_shipped_space), QTY_ROUND_DIGITS
                ),
                "rice_share_of_shipped_space_pct": round(
                    float(rice_share_of_shipped_pct), PCT_ROUND_DIGITS
                ),
                "avg_daily_rice_origin_surplus": round(
                    float(avg_daily_rice_origin_surplus), QTY_ROUND_DIGITS
                ),
                "avg_daily_rice_non_origin_demand": round(
                    float(avg_daily_rice_non_origin_demand), QTY_ROUND_DIGITS
                ),
                "rice_shipped_vs_non_origin_demand_pct": round(
                    float(rice_vs_non_origin_pct), PCT_ROUND_DIGITS
                ),
                "rice_shipped_vs_origin_surplus_pct": round(
                    float(rice_vs_origin_surplus_pct), PCT_ROUND_DIGITS
                ),
            },
        }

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

        dockyard_wallet_total_raw = sum(
            ledger.balance_of(acct).raw for acct in built.dockyard_accounts.values()
        )
        hrm = built.hull_repair_manager
        hrm_tel = hrm.telemetry if hrm is not None else None
        hrm_total_cost_raw = (
            hrm_tel.total_repair_cost_raw if hrm_tel is not None else 0
        )
        hrm_split_received_raw = (
            hrm_tel.split_received_total_raw if hrm_tel is not None else 0
        )
        hrm_dockyard_received_raw = (
            hrm_tel.dockyard_received_raw if hrm_tel is not None else 0
        )
        (
            ship_repair_dockyard_wallet_diff_raw,
            shipbuilding_cash_reconcile_diff_raw,
        ) = compute_dockyard_repair_and_shipbuilding_reconcile(
            dockyard_wallet_total_raw=dockyard_wallet_total_raw,
            ship_repair_paid_total_raw=ship_repair_paid_total_raw,
            ship_repair_split_received_total_raw=ship_repair_split_received_total_raw,
            ship_repair_dockyard_inflow_raw=ship_repair_dockyard_inflow_raw,
            hrm_total_cost_raw=hrm_total_cost_raw,
            hrm_split_received_raw=hrm_split_received_raw,
            hrm_dockyard_received_raw=hrm_dockyard_received_raw,
            sbm=world.shipbuilding_manager,
            sb_ledger_prepaid_raw=sb_ledger_prepaid_raw,
            sb_ledger_refund_raw=sb_ledger_refund_raw,
            sb_ledger_ordnance_raw=sb_ledger_ordnance_raw,
            sb_ledger_direct_buy_raw=sb_ledger_direct_buy_raw,
            sb_ledger_buy_order_raw=sb_ledger_buy_order_raw,
            sb_ledger_margin_split_raw=sb_ledger_margin_split_raw,
        )
        illegal_damaged_or_repairing_departure_count = (
            hrm_tel.illegal_damaged_or_repairing_departure_count
            if hrm_tel is not None
            else 0
        )
        trader_repair_total_raw = sum(ship_repair_raw.values())
        trader_crew_wage_total_raw = sum(crew_wage_raw.values())
        all_live_ships = [
            s for fl in world.fleet_registry.list_fleets() for s in fl.ships
        ]
        final_avg_hull_pct = (
            round(
                (
                    sum(float(s.hull_ratio) for s in all_live_ships)
                    * float(PERCENT_MULTIPLIER)
                )
                / len(all_live_ships),
                MONEY_ROUND_DIGITS,
            )
            if all_live_ships
            else float(PERCENT_MULTIPLIER)
        )
        hull_repair_telemetry: dict[str, Any] = {
            "enabled": bool(hrm is not None and hrm.config.enabled),
            "dockyard_wallet_balance_whole": round(
                dockyard_wallet_total_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "total_repair_spend_whole": round(
                ship_repair_paid_total_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "trader_repair_spend_whole": round(
                trader_repair_total_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "trader_crew_wage_whole": round(
                trader_crew_wage_total_raw / m_scale, MONEY_ROUND_DIGITS
            ),
            "repair_cost_vs_crew_wage_pct": (
                round(
                    (trader_repair_total_raw * float(PERCENT_MULTIPLIER))
                    / trader_crew_wage_total_raw,
                    PCT_ROUND_DIGITS,
                )
                if trader_crew_wage_total_raw > 0
                else 0.0
            ),
            "repair_fleet_events": hrm_tel.repair_fleet_events if hrm_tel is not None else 0,
            "repair_ship_events": hrm_tel.repair_ship_events if hrm_tel is not None else 0,
            "routine_repair_events": (
                hrm_tel.routine_repair_events if hrm_tel is not None else 0
            ),
            "mandatory_repair_events": (
                hrm_tel.mandatory_repair_events if hrm_tel is not None else 0
            ),
            "manual_repair_events": (
                hrm_tel.manual_repair_events if hrm_tel is not None else 0
            ),
            "manual_emergency_repair_events": (
                hrm_tel.manual_emergency_repair_events if hrm_tel is not None else 0
            ),
            "routine_repair_deferred_low_cash": (
                hrm_tel.routine_repair_deferred_low_cash if hrm_tel is not None else 0
            ),
            "emergency_credit_repair_events": (
                hrm_tel.emergency_credit_repair_events if hrm_tel is not None else 0
            ),
            "emergency_credit_total_whole": round(
                (hrm_tel.emergency_credit_total_raw if hrm_tel is not None else 0)
                / m_scale,
                MONEY_ROUND_DIGITS,
            ),
            "min_observed_hull_pct": (
                round(
                    float(hrm_tel.min_observed_hull_ratio) * float(PERCENT_MULTIPLIER),
                    MONEY_ROUND_DIGITS,
                )
                if hrm_tel is not None
                else float(PERCENT_MULTIPLIER)
            ),
            "final_avg_hull_pct": final_avg_hull_pct,
            "yellow_slowed_departures": (
                hrm_tel.yellow_slowed_departures if hrm_tel is not None else 0
            ),
            "extra_repair_ship_days": round(
                extra_repair_ship_ticks / tpd_float, MONEY_ROUND_DIGITS
            ),
            "total_available_ship_days": round(
                total_available_ship_ticks / tpd_float, MONEY_ROUND_DIGITS
            ),
            "extra_repair_ship_days_pct": (
                round(
                    (extra_repair_ship_ticks * float(PERCENT_MULTIPLIER))
                    / total_available_ship_ticks,
                    MONEY_ROUND_DIGITS,
                )
                if total_available_ship_ticks > 0
                else 0.0
            ),
            "ship_repair_dockyard_wallet_diff_raw": ship_repair_dockyard_wallet_diff_raw,
            "illegal_damaged_or_repairing_departure_count": (
                illegal_damaged_or_repairing_departure_count
            ),
        }

        l4b2_payload = build_l4b2_report_payload(
            bundle=bundle,
            built=built,
            fleet_snaps=fleet_snaps,
            initial_ships_by_type=initial_ships_by_type,
            harbor_lighterage_raw_by_trader=harbor_lighterage_raw,
            harbor_lighterage_paid_total_raw=harbor_lighterage_paid_total_raw,
            harbor_lighterage_wallet_inflow_raw=harbor_lighterage_wallet_inflow_raw,
            extra_lighterage_ship_ticks=extra_lighterage_ship_ticks,
            total_available_ship_ticks=total_available_ship_ticks,
        )
        l4b2_acc_cash_diff = int(l4b2_payload["accounting_cash_reconcile_max_diff_raw"])
        l4b2_fleet_pnl_diff = int(l4b2_payload["fleet_to_trader_pnl_max_diff_raw"])
        l4b2_lighterage_diff = int(l4b2_payload["lighterage_fee_reconcile_diff_raw"])
        l4b2_non_trade_ai = int(l4b2_payload["non_trade_ship_ai_purchase_count"])

        l4c_payload = build_l4c_report_payload(
            bundle=bundle,
            built=built,
            observer=l4c_observer,
            shipbuilding_cash_reconcile_diff_raw=shipbuilding_cash_reconcile_diff_raw,
            current_day=day_idx,
        )
        l4c_goods_diff = int(l4c_payload["shipbuilding_goods_conservation_max_diff_raw"])
        l4c_illegal_cnt = int(l4c_payload["illegal_shipbuilding_violation_count"])

        all_red_passed = (
            max_daily_money_imb == 0
            and max_daily_goods_imb == 0
            and full_replay.imbalance.raw == 0
            and crew_mismatch_count == 0
            and cur_total_crew == expected_total_crew
            and zombie_count == 0
            and max_trader_pnl_diff_raw == 0
            and fleet_time_mismatch_count == 0
            and ship_repair_dockyard_wallet_diff_raw == 0
            and illegal_damaged_or_repairing_departure_count == 0
            and l4b2_acc_cash_diff == 0
            and l4b2_fleet_pnl_diff == 0
            and l4b2_lighterage_diff == 0
            and l4b2_non_trade_ai == 0
            and l4c_goods_diff == 0
            and shipbuilding_cash_reconcile_diff_raw == 0
            and l4c_illegal_cnt == 0
            and int(
                l4b2_payload["accounting_summary"].get(
                    "city_lord_division_reconcile_max_diff_raw", 0
                )
            )
            == 0
        )

        phase_timings["harness_milestone_snapshot"] = (
            phase_timings.get("harness_milestone_snapshot", 0.0)
            + (time.perf_counter() - t_snap_start)
        )
        cur_phases = world.phase_timings_snapshot()
        interval_phases = {
            pk: round(max(0.0, val - prev_milestone_phases.get(pk, 0.0)), TIME_ROUND_DIGITS)
            for pk, val in sorted(cur_phases.items())
        }
        cum_phases = {
            pk: round(val, TIME_ROUND_DIGITS)
            for pk, val in sorted(cur_phases.items())
        }

        if built.broker_intel is not None:
            bi_now = built.broker_intel.world_intel_health_snapshot(
                world, current_tick=world.current_tick
            )
            cov_pct = (
                round(
                    (bi_now.known_external_pairs * float(PERCENT_MULTIPLIER))
                    / bi_now.total_external_pairs,
                    PCT_ROUND_DIGITS,
                )
                if bi_now.total_external_pairs > 0
                else 0.0
            )
            broker_health_dict: dict[str, Any] = {
                "enabled": True,
                "arrival_sync_count": bi_now.arrival_sync_count,
                "departure_sync_count": bi_now.departure_sync_count,
                "mailbag_deliveries": bi_now.mailbag_deliveries,
                "port_snapshots_updated_by_mailbag": bi_now.port_snapshots_updated_by_mailbag,
                "owner_snapshots_pulled_from_port": bi_now.owner_snapshots_pulled_from_port,
                "known_external_pairs": bi_now.known_external_pairs,
                "total_external_pairs": bi_now.total_external_pairs,
                "unknown_external_pairs": bi_now.unknown_external_pairs,
                "coverage_pct": cov_pct,
                "avg_external_age_days": round(
                    float(bi_now.avg_external_age_days), RATIO_ROUND_DIGITS
                ),
                "max_external_age_days": round(
                    float(bi_now.max_external_age_days), RATIO_ROUND_DIGITS
                ),
                "peak_avg_external_age_days": round(
                    peak_broker_avg_age_days, RATIO_ROUND_DIGITS
                ),
                "peak_max_external_age_days": round(
                    peak_broker_max_age_days, RATIO_ROUND_DIGITS
                ),
                "avg_owner_known_ports": round(
                    float(bi_now.avg_owner_known_ports), RATIO_ROUND_DIGITS
                ),
                "focus_ports": {
                    fcid: {
                        "known_external_ports": bi_now.per_port_stats[fcid].known_external_ports,
                        "total_external_ports": bi_now.per_port_stats[fcid].total_external_ports,
                        "avg_external_age_days": round(
                            float(bi_now.per_port_stats[fcid].avg_external_age_days),
                            RATIO_ROUND_DIGITS,
                        ),
                        "max_external_age_days": round(
                            float(bi_now.per_port_stats[fcid].max_external_age_days),
                            RATIO_ROUND_DIGITS,
                        ),
                        "oldest_external_port_id": bi_now.per_port_stats[fcid].oldest_external_port_id,
                    }
                    for fcid in FOCUS_CITY_IDS
                    if fcid in bi_now.per_port_stats
                },
            }
        else:
            broker_health_dict = {"enabled": False}

        top_stop_loss_traders = sorted(
            trader_records,
            key=lambda r: (
                int(r["stop_loss_relocation_dispatches"]) + int(r["stop_loss_local_liquidations"]),
                int(r["stop_loss_relocation_qty"]),
            ),
            reverse=True,
        )[:5]
        l4a_telemetry = {
            "broker_intel_health": broker_health_dict,
            "stop_loss_breakdown": {
                "stop_loss_local_liquidations": sum_sl_local,
                "stop_loss_local_sold_qty": round(
                    sum_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "liner_stop_loss_local_liquidations": sum_liner_sl_local,
                "liner_stop_loss_local_sold_qty": round(
                    sum_liner_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "roamer_stop_loss_local_liquidations": sum_roamer_sl_local,
                "roamer_stop_loss_local_sold_qty": round(
                    sum_roamer_sl_local_qty_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "stop_loss_relocation_dispatches": sum_sl_reloc,
                "stop_loss_relocation_qty": round(
                    sum_sl_reloc_qty_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "top_traders": [
                    {
                        "trader_id": r["trader_id"],
                        "home_port_id": r["home_port_id"],
                        "local_liquidations": r["stop_loss_local_liquidations"],
                        "local_sold_qty": r["stop_loss_local_sold_qty"],
                        "liner_local_liquidations": r["liner_stop_loss_local_liquidations"],
                        "roamer_local_liquidations": r["roamer_stop_loss_local_liquidations"],
                        "relocations": r["stop_loss_relocation_dispatches"],
                        "relocation_qty": r["stop_loss_relocation_qty"],
                    }
                    for r in top_stop_loss_traders
                ],
            },
            "herding_and_tools": {
                "total_departures": sum_tot_dep,
                "trade_dispatches": sum_trade_dispatches,
                "departures_3plus_en_route": sum_crowded_dep,
                "clustering_3plus_pct": crowd_pct,
                "max_other_fleets_same_dest": max_other_dest_all,
                "departures_3plus_same_good_en_route": sum_same_good_crowded,
                "same_good_clustering_3plus_pct": same_good_crowd_pct,
                "max_other_fleets_same_dest_good": max_same_good_other_all,
                "top_k_dispersed_dispatches": sum_top_k_dispersed,
                "top_k_dispersion_pct": (
                    round(
                        (sum_top_k_dispersed * float(PERCENT_MULTIPLIER))
                        / sum_trade_dispatches,
                        PCT_ROUND_DIGITS,
                    )
                    if sum_trade_dispatches > 0
                    else 0.0
                ),
                "preventive_restock_dispatches": sum_preventive_restock,
            },
            "trader_profitability": {
                "allow_negative_buy": built.ledger.trader_allow_negative_buy,
                "trader_count": len(trader_records),
                "profitable_count": sum(1 for p in profit_wholes if p > 0.0),
                "dip_negative_count": dip_negative_count,
                "worst_trough_whole": round(
                    worst_trough_raw / m_scale, MONEY_ROUND_DIGITS
                ),
                "total_net_profit_whole": round(
                    sum(profit_wholes), MONEY_ROUND_DIGITS
                ),
                "total_expected_trade_profit_whole": round(
                    sum_expected_profit_raw / m_scale, MONEY_ROUND_DIGITS
                ),
                "total_sell_revenue_whole": round(
                    sum_sell_rev_raw / m_scale, MONEY_ROUND_DIGITS
                ),
                "total_ship_days": total_ship_days_all,
                "net_profit_per_ship_day": (
                    round(sum(profit_wholes) / float(total_ship_days_all), MONEY_ROUND_DIGITS)
                    if total_ship_days_all > 0
                    else 0.0
                ),
                "revenue_per_ship_day": (
                    round(
                        (sum_sell_rev_raw / m_scale) / float(total_ship_days_all),
                        MONEY_ROUND_DIGITS,
                    )
                    if total_ship_days_all > 0
                    else 0.0
                ),
                "shipped_space_per_ship_day": (
                    round(
                        float(sum_goods_bought_space) / float(total_ship_days_all),
                        QTY_ROUND_DIGITS,
                    )
                    if total_ship_days_all > 0
                    else 0.0
                ),
            },
        }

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
                "phase_timings_cumulative_seconds": cum_phases,
                "phase_timings_interval_seconds": interval_phases,
                "peak_memory_mb": round(peak_mb_now, MONEY_ROUND_DIGITS),
                "city_phases": built.city_expansion_engine.city_phases(),
                "red_lines": {
                    "max_daily_money_imbalance_raw": max_daily_money_imb,
                    "max_daily_goods_imbalance_raw": max_daily_goods_imb,
                    "full_replay_money_imbalance_raw": full_replay.imbalance.raw,
                    "initial_total_crew": initial_total_crew,
                    "added_total_crew": added_total_crew,
                    "expected_total_crew": expected_total_crew,
                    "current_total_crew": cur_total_crew,
                    "crew_mismatch_count": crew_mismatch_count,
                    "zombie_fleets_count": zombie_count,
                    "zombie_fleets_details": zombie_details,
                    "relocating_overdue_fleets_count": relocating_overdue_count,
                    "relocating_overdue_fleets_details": relocating_overdue_details,
                    "max_trader_pnl_diff_raw": max_trader_pnl_diff_raw,
                    "fleet_time_mismatch_count": fleet_time_mismatch_count,
                    "ship_repair_dockyard_wallet_diff_raw": ship_repair_dockyard_wallet_diff_raw,
                    "illegal_damaged_or_repairing_departure_count": (
                        illegal_damaged_or_repairing_departure_count
                    ),
                    "accounting_cash_reconcile_max_diff_raw": l4b2_acc_cash_diff,
                    "fleet_to_trader_pnl_max_diff_raw": l4b2_fleet_pnl_diff,
                    "lighterage_fee_reconcile_diff_raw": l4b2_lighterage_diff,
                    "non_trade_ship_ai_purchase_count": l4b2_non_trade_ai,
                    "shipbuilding_goods_conservation_max_diff_raw": l4c_goods_diff,
                    "shipbuilding_cash_reconcile_diff_raw": shipbuilding_cash_reconcile_diff_raw,
                    "illegal_shipbuilding_violation_count": l4c_illegal_cnt,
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
                    "archetype_summaries": archetype_summaries,
                    "records": trader_records,
                },
                "shipping_capacity": shipping_capacity,
                "l4a_telemetry": l4a_telemetry,
                "hull_repair_telemetry": hull_repair_telemetry,
                "harbor_lighterage_telemetry": l4b2_payload["harbor_lighterage_telemetry"],
                "ship_type_ecology": l4b2_payload["ship_type_ecology"],
                "accounting_summary": l4b2_payload["accounting_summary"],
                "shipbuilding_telemetry": l4c_payload["shipbuilding_telemetry"],
                "stage1_telemetry": _build_stage1_telemetry_snapshot(
                    built=built,
                    world=world,
                    ledger=ledger,
                    active_goods=active_goods,
                    good_snapshots=good_snapshots,
                    l4c_payload=l4c_payload,
                    cum_official_procurement_consumed_raw=cum_official_procurement_consumed_raw,
                    m_scale=m_scale,
                    q_scale=q_scale,
                ),
                "stage2_telemetry": _build_stage2_telemetry_snapshot(
                    built=built,
                    active_goods=active_goods,
                    cum_armory_equipped_consumed_raw=cum_armory_equipped_consumed_raw,
                    cum_combat_lost_or_sunk_goods_raw=cum_combat_lost_or_sunk_goods_raw,
                    q_scale=q_scale,
                ),
            }
        )
        prev_milestone_day = day_idx
        prev_milestone_elapsed = elapsed_so_far
        prev_milestone_d1_elapsed = d1_elapsed_now
        prev_milestone_phases = dict(cur_phases)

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
    final_phases_raw = world.phase_timings_snapshot()
    final_phases_seconds = {
        pk: round(val, TIME_ROUND_DIGITS)
        for pk, val in sorted(final_phases_raw.items())
    }
    final_phases_breakdown = [
        {
            "phase": pk,
            "label_zh_tw": PHASE_TIMING_LABELS.get(pk, pk),
            "seconds": round(val, TIME_ROUND_DIGITS),
            "ms_per_day": round(
                (val * float(MS_PER_SECOND)) / float(days) if days > 0 else 0.0,
                TIME_ROUND_DIGITS,
            ),
            "pct_of_total": round(
                (val * float(PERCENT_MULTIPLIER)) / total_elapsed
                if total_elapsed > 0.0
                else 0.0,
                PCT_ROUND_DIGITS,
            ),
        }
        for pk, val in sorted(
            final_phases_raw.items(), key=lambda kv: kv[1], reverse=True
        )
    ]
    final_peak_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / float(BYTES_PER_KIB)
    waypoints = sum(1 for n in bundle.world_map.nodes if n.node_type.value == "waypoint")
    live_all_fleets = list(world.fleet_registry.list_fleets())
    total_fleets = len(live_all_fleets)
    total_cargo_capacity_space = sum(
        (fl.total_cargo_capacity for fl in live_all_fleets),
        Fraction(0, 1),
    )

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
        "total_traders": len(built.trader_accounts),
        "total_fleets": total_fleets,
        "total_cargo_capacity_space": round(
            float(total_cargo_capacity_space), QTY_ROUND_DIGITS
        ),
        "total_standard_crew": initial_total_crew,
        "city_expansion_enabled": built.city_expansion_config.enabled,
        "city_wallet_gate_enabled": built.city_expansion_config.city_wallet_gate_enabled,
        "trader_allow_negative_buy": built.ledger.trader_allow_negative_buy,
        "broker_intel_enabled": built.broker_intel is not None,
        "trader_tools_enabled": {
            "same_owner_reservation_only": built.trader_ai_config.same_owner_reservation_only,
            "freshness_risk_discount": built.trader_ai_config.enable_freshness_risk_discount,
            "top_k_route_dispersion": built.trader_ai_config.enable_top_k_route_dispersion,
            "home_port_preventive_restock": built.trader_ai_config.enable_home_port_preventive_restock,
        },
        "initial_cash_override_whole": (
            float(initial_cash_override) if initial_cash_override is not None else None
        ),
        "city_phases": built.city_expansion_engine.city_phases(),
        "initial_snapshot": initial_snapshot,
        "milestone_days": list(resolved_milestones),
        "milestones": milestone_snapshots,
        "elapsed_seconds": round(total_elapsed, TIME_ROUND_DIGITS),
        "ms_per_tick": round(final_ms_per_tick, TIME_ROUND_DIGITS),
        "ms_per_day": round(final_ms_per_day, TIME_ROUND_DIGITS),
        "d1_elapsed_seconds": round(final_d1_elapsed, TIME_ROUND_DIGITS),
        "d1_ms_per_day": round(final_d1_ms_per_day, TIME_ROUND_DIGITS),
        "d1_pct_of_total_runtime": round(final_d1_pct, PCT_ROUND_DIGITS),
        "phase_timings_seconds": final_phases_seconds,
        "phase_timings_breakdown": final_phases_breakdown,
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
        (
            f"- **隨機種子**：`{seed}`（共用決定 {report.get('total_traders', 22)} 名散商／"
            f"{report.get('total_fleets', 66)} 支船隊（總倉容 {report.get('total_cargo_capacity_space', 0):,.0f} 格、"
            f"標準水手 {report.get('total_standard_crew', 0)} 人）開局錯開順序與各城每週 D1 相位）"
        ),
        f"- **模擬天數／時段**：`{days}` 天（`{report['total_ticks']}` ticks），里程碑：`{report['milestone_days']}`",
        (
            f"- **D1 與散商開關**：`enabled={report['city_expansion_enabled']}`、"
            f"`city_wallet_gate_enabled={report['city_wallet_gate_enabled']}`、"
            f"`trader_allow_negative_buy={report.get('trader_allow_negative_buy', False)}`"
        ),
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

    phase_breakdown: list[dict[str, Any]] = report.get("phase_timings_breakdown", [])
    if phase_breakdown:
        lines.extend(["", "### 全系統各環節耗時熱點剖析（由耗時高至低排序）", ""])
        lines.append(
            "| 排名 | 環節 | 全期總耗時(秒) | 全期均速(ms/天) | 佔比(%) | 各分段均速走勢 (ms/天) |"
        )
        lines.append("|---:|---|---:|---:|---:|---|")
        for rank_idx, row in enumerate(phase_breakdown, start=1):
            pk = str(row["phase"])
            trend_parts: list[str] = []
            for m in milestones:
                int_days = max(1, int(m.get("interval_days", m["day"])))
                int_map = m.get("phase_timings_interval_seconds") or {}
                int_ms_d = (float(int_map.get(pk, 0.0)) * float(MS_PER_SECOND)) / float(int_days)
                trend_parts.append(f"D{m['day']}:{int_ms_d:.1f}")
            lines.append(
                f"| {rank_idx} | {row['label_zh_tw']} (`{pk}`) | "
                f"{float(row['seconds']):.2f} | {float(row['ms_per_day']):.2f} | "
                f"{float(row['pct_of_total']):.1f}% | {' → '.join(trend_parts)} |"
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

    sc = final_m.get("shipping_capacity")
    if isinstance(sc, dict):
        rl_sc = sc.get("rice_logistics", {})
        cur_ships_raw = sc.get("current_total_ships")
        cur_ships = int(cur_ships_raw) if cur_ships_raw is not None else int(sc["fleet_count"])
        ships_added = int(sc.get("ships_added_total", 0))
        ship_spend = float(sc.get("ship_purchase_spend_whole", 0.0))
        lines.extend(
            [
                "",
                f"## 海運運力專項分析（全船隊 × 各船型 × 米糧跨海覆蓋率，截至第 `{final_m['day']}` 天）",
                "",
                (
                    f"- **船隊總規模**：`{sc['trader_count']}` 名商人・`{sc['fleet_count']}` 支船隊，"
                    f"期末總船數 `{cur_ships}` 艘（動態擴編 `+{ships_added}` 艘、買船總花費 `{ship_spend:,.0f}` 元），"
                    f"期末總倉容 `{sc['total_cargo_capacity_space']:,.0f}` 格"
                ),
                (
                    f"- **出航與空間利用率**：總出航 `{sc['total_departures']:,}` 次"
                    f"（載貨 `{sc['trade_dispatches']:,}` / 空船 `{sc['empty_reposition_dispatches']:,}`〔占比 `{sc['empty_dispatch_ratio_pct']:.1f}%`〕/"
                    f"順路改載 `{sc['reposition_piggyback_dispatches']:,}` / 連環空船 `{sc['chained_empty_repositions']:,}`）；"
                    f"全出航滿載 `{sc['avg_all_load_ratio_pct']:.1f}%`、載貨趟滿載 `{sc['avg_trade_load_ratio_pct']:.1f}%`（均載 `{sc['avg_trade_cargo_space']:.1f}` 格）"
                ),
                (
                    f"- **全期貨運總量 vs 總產出體積**：累計裝船 `{sc['total_shipped_space']:,.0f}` 格（日均 `{sc['avg_daily_shipped_space']:,.1f}` 格）"
                    f" vs 全圖工坊產出 `{sc['total_produced_space']:,.0f}` 格（日均 `{sc['avg_daily_produced_space']:,.1f}` 格），"
                    f"跨海搬運率 **`{sc['shipped_vs_produced_space_pct']:.1f}%`**"
                ),
                (
                    f"- **工時佔比（全船平均）**：航行 `{sc['sailing_time_share_pct']:.1f}%`（均 `{sc['avg_sailing_days_per_fleet']:.1f}` 天）、"
                    f"停港 `{sc['port_stay_time_share_pct']:.1f}%`、閒置 `{sc['idle_time_share_pct']:.1f}%`（均 `{sc['avg_idle_days_per_fleet']:.1f}` 天）"
                ),
                (
                    f"- **米糧跨海專項**：累計裝運米 `{rl_sc.get('rice_shipped_total_qty', 0):,.0f}` 單位"
                    f"（日均 `{rl_sc.get('avg_daily_rice_shipped_qty', 0):.1f}` 單位、佔總海運艙位 `{rl_sc.get('rice_share_of_shipped_space_pct', 0):.1f}%`），"
                    f"對比非米產地日均需求 `{rl_sc.get('avg_daily_rice_non_origin_demand', 0):.1f}` 單位（覆蓋 `{rl_sc.get('rice_shipped_vs_non_origin_demand_pct', 0):.1f}%`）、"
                    f"對比米產地日均淨餘糧 `{rl_sc.get('avg_daily_rice_origin_surplus', 0):.1f}` 單位（運走餘糧比例 `{rl_sc.get('rice_shipped_vs_origin_surplus_pct', 0):.1f}%`）"
                ),
                "",
                "| 船型 | 船隊數 (期末船數/加掛) | 總倉容(格) | 總出航 (載貨/空船%) | 載貨滿載%(均格) | 全期載貨體積(格/日) | 航行/停港/閒置% | 累計運米(份) |",
                "|---|---:|---:|---|---:|---:|---|---:|",
            ]
        )
        for st_row in sc.get("by_ship_type", []):
            st_ships = int(st_row.get("ship_count", st_row["fleet_count"]))
            st_added = int(st_row.get("ships_added", 0))
            lines.append(
                f"| {st_row['name_zh_tw']} ({st_row['ship_type_id']}) | "
                f"{st_row['fleet_count']}隊 ({st_ships}艘/+{st_added}) | {st_row['cargo_capacity_total']:,.0f} | "
                f"{st_row['total_departures']:,} ({st_row['trade_dispatches']:,}/{st_row['empty_dispatch_ratio_pct']:.1f}%) | "
                f"{st_row['avg_trade_load_ratio_pct']:.1f}% ({st_row['avg_trade_cargo_space']:.1f}) | "
                f"{st_row['total_shipped_space']:,.0f} ({st_row['avg_daily_shipped_space']:.1f}/日) | "
                f"{st_row['sailing_time_share_pct']:.1f}%/{st_row['port_stay_time_share_pct']:.1f}%/{st_row['idle_time_share_pct']:.1f}% | "
                f"{st_row['rice_shipped_qty']:,.0f} |"
            )

    l4a = final_m.get("l4a_telemetry")
    if isinstance(l4a, dict):
        bih = l4a.get("broker_intel_health", {})
        slb = l4a.get("stop_loss_breakdown", {})
        ht = l4a.get("herding_and_tools", {})
        tp = l4a.get("trader_profitability", {})
        lines.extend(
            [
                "",
                f"## L4A 牙行延遲情報、防扎堆工具、跳港斬倉與商隊效率專項（期末第 `{final_m['day']}` 天）",
                "",
            ]
        )
        if bih.get("enabled"):
            lines.append(
                f"- **牙行雙向同步與情報年齡**：累計靠港同步 `{bih.get('arrival_sync_count', 0):,}` 次 / 出航同步 `{bih.get('departure_sync_count', 0):,}` 次"
                f"（郵袋交寄 `{bih.get('mailbag_deliveries', 0):,}`、更新牙行快照 `{bih.get('port_snapshots_updated_by_mailbag', 0):,}`、拉回業主簿 `{bih.get('owner_snapshots_pulled_from_port', 0):,}`）；"
                f"外港已知 `{bih.get('known_external_pairs', 0)}/{bih.get('total_external_pairs', 0)}` 對"
                f"（未知 `{bih.get('unknown_external_pairs', 0)}` 對），"
                f"期末均齡 **`{float(bih.get('avg_external_age_days', 0.0)):.2f}` 天** / 期末最舊 **`{float(bih.get('max_external_age_days', 0.0)):.2f}` 天**"
                f"（全期尖峰均齡 `{float(bih.get('peak_avg_external_age_days', 0.0)):.2f}` 天 / 最舊 `{float(bih.get('peak_max_external_age_days', 0.0)):.2f}` 天）"
            )
            focus_ports = bih.get("focus_ports", {})
            if focus_ports:
                fp_parts = [
                    f"{cid}:均{float(pdata.get('avg_external_age_days', 0.0)):.1f}d/最舊{float(pdata.get('max_external_age_days', 0.0)):.1f}d"
                    for cid, pdata in sorted(focus_ports.items())
                ]
                lines.append(f"- **重點港外港情報延遲**：{' | '.join(fp_parts)}")
        else:
            lines.append("- **牙行模式**：未啟用（即時行情對照組）")
        lines.extend(
            [
                (
                    f"- **商隊扎堆與工具觸發**：同目的港 3+ 扎堆 `{ht.get('departures_3plus_en_route', 0):,}` / `{ht.get('total_departures', 0):,}` 趟"
                    f"（**`{float(ht.get('clustering_3plus_pct', 0.0)):.1f}%`**，單港最高 `{ht.get('max_other_fleets_same_dest', 0)}` 隊）；"
                    f"**同港同貨 3+ 扎堆 `{ht.get('departures_3plus_same_good_en_route', 0):,}` 趟"
                    f"（`{float(ht.get('same_good_clustering_3plus_pct', 0.0)):.1f}%`，同貨最高 `{ht.get('max_other_fleets_same_dest_good', 0)}` 隊）**；"
                    f"Top-K 分流 `{ht.get('top_k_dispersed_dispatches', 0):,}` 趟（`{float(ht.get('top_k_dispersion_pct', 0.0)):.1f}%`）、"
                    f"母港預防補糧 `{ht.get('preventive_restock_dispatches', 0):,}` 趟"
                ),
                (
                    f"- **7A 斬倉行為拆解**：現地清倉 `{slb.get('stop_loss_local_liquidations', 0):,}` 次（貨量 `{float(slb.get('stop_loss_local_sold_qty', 0.0)):,.1f}`；"
                    f"班輪 `{slb.get('liner_stop_loss_local_liquidations', 0):,}` 次／`{float(slb.get('liner_stop_loss_local_sold_qty', 0.0)):,.1f}` 單位、"
                    f"機動 `{slb.get('roamer_stop_loss_local_liquidations', 0):,}` 次／`{float(slb.get('roamer_stop_loss_local_sold_qty', 0.0)):,.1f}` 單位），"
                    f"**跳港斬倉 `{slb.get('stop_loss_relocation_dispatches', 0):,}` 次（貨量 `{float(slb.get('stop_loss_relocation_qty', 0.0)):,.1f}`）**"
                ),
                (
                    f"- **盈利與單位船日效率**（`allow_negative_buy={tp.get('allow_negative_buy', False)}`）："
                    f"負現金過渡商數 `{tp.get('dip_negative_count', 0)}/{tp.get('trader_count', 0)}`（最低谷底 `{float(tp.get('worst_trough_whole', 0.0)):,.1f}` 元）；"
                    f"實際總淨利 `{float(tp.get('total_net_profit_whole', 0.0)):+,.0f}` 元 vs 預期交易毛利 `{float(tp.get('total_expected_trade_profit_whole', 0.0)):+,.0f}` 元；"
                    f"全期船日 `{tp.get('total_ship_days', 0):,}` 船·日，"
                    f"日均單船營收 `{float(tp.get('revenue_per_ship_day', 0.0)):.1f}` 元 / 淨利 `{float(tp.get('net_profit_per_ship_day', 0.0)):+.1f}` 元 / 裝運 `{float(tp.get('shipped_space_per_ship_day', 0.0)):.2f}` 格"
                ),
            ]
        )

    l4b = final_m.get("hull_repair_telemetry")
    if isinstance(l4b, dict) and l4b:
        lines.extend(
            [
                "",
                f"## L4B 船體自然損耗與進港船塢維修（期末第 `{final_m['day']}` 天）",
                "",
                (
                    f"- **開關／錢包吸金**：`enabled={bool(l4b.get('enabled', False))}`，"
                    f"獨立船塢錢包累計吸金 `{float(l4b.get('dockyard_wallet_balance_whole', 0.0)):,.1f}` 元"
                    f"（佔散商水手薪 `{float(l4b.get('repair_cost_vs_crew_wage_pct', 0.0)):.1f}%`），"
                    f"對帳誤差 `{int(l4b.get('ship_repair_dockyard_wallet_diff_raw', 0))}` raw"
                ),
                (
                    f"- **進塢與急救統計**：進塢 `{int(l4b.get('repair_fleet_events', 0)):,}` 隊／`{int(l4b.get('repair_ship_events', 0)):,}` 艘次"
                    f"（常規 `{int(l4b.get('routine_repair_events', 0)):,}`、紅線強制 `{int(l4b.get('mandatory_repair_events', 0)):,}`、"
                    f"周轉金不足暫緩 `{int(l4b.get('routine_repair_deferred_low_cash', 0)):,}`、"
                    f"掛帳急救 `{int(l4b.get('emergency_credit_repair_events', 0)):,}` 次／`{float(l4b.get('emergency_credit_total_whole', 0.0)):,.1f}` 元）"
                ),
                (
                    f"- **耐久與工時影響**：全期最低耐久 `{float(l4b.get('min_observed_hull_pct', 100.0)):.1f}%`、"
                    f"期末均耐久 `{float(l4b.get('final_avg_hull_pct', 100.0)):.1f}%`、"
                    f"黃燈降速 `{int(l4b.get('yellow_slowed_departures', 0)):,}` 趟、"
                    f"額外停塢 `{float(l4b.get('extra_repair_ship_days', 0.0)):,.1f}` 船日"
                    f"（佔總可用 `{float(l4b.get('extra_repair_ship_days_pct', 0.0)):.2f}%`）、"
                    f"違規出航 `{int(l4b.get('illegal_damaged_or_repairing_departure_count', 0))}` 次"
                ),
            ]
        )

    l4b2_hl = final_m.get("harbor_lighterage_telemetry")
    l4b2_acc = final_m.get("accounting_summary")
    if isinstance(l4b2_hl, dict) and l4b2_hl:
        acc_tr = l4b2_acc.get("traders_total", {}) if isinstance(l4b2_acc, dict) else {}
        gm_val = acc_tr.get("gross_margin_pct")
        nm_val = acc_tr.get("operating_net_margin_pct")
        gm_txt = f"{float(gm_val):.1f}%" if isinstance(gm_val, (int, float)) else "N/A"
        nm_txt = f"{float(nm_val):.1f}%" if isinstance(nm_val, (int, float)) else "N/A"
        lines.extend(
            [
                "",
                f"## L4B.2 淺港駁船與獨立會計損益（期末第 `{final_m['day']}` 天）",
                "",
                (
                    f"- **駁船轉運**：`enabled={bool(l4b2_hl.get('enabled', False))}`，"
                    f"獨立駁船錢包 `{float(l4b2_hl.get('lighterage_wallet_balance_whole', 0.0)):,.1f}` 元、"
                    f"駁船 `{int(l4b2_hl.get('lighterage_events', 0)):,}` 次、"
                    f"額外停泊 `{float(l4b2_hl.get('extra_lighterage_ship_days', 0.0)):,.1f}` 船日"
                    f"（佔總可用 `{float(l4b2_hl.get('extra_lighterage_ship_days_pct', 0.0)):.2f}%`）、"
                    f"對帳誤差 `{int(l4b2_hl.get('lighterage_fee_reconcile_diff_raw', 0))}` raw"
                ),
                (
                    f"- **獨立會計引擎**：現金對帳誤差 `{int((l4b2_acc or {}).get('accounting_cash_reconcile_max_diff_raw', 0))}` raw、"
                    f"船隊歸屬誤差 `{int((l4b2_acc or {}).get('fleet_to_trader_pnl_max_diff_raw', 0))}` raw、"
                    f"散商毛利率 `{gm_txt}`／純利率 `{nm_txt}`、"
                    f"記憶體 `{float((l4b2_acc or {}).get('accounting_engine_memory_mb', 0.0)):.4f}` MB"
                ),
            ]
        )

    l4c = final_m.get("shipbuilding_telemetry")
    if isinstance(l4c, dict) and l4c:
        l4c_sum = l4c.get("summary", {}) if isinstance(l4c.get("summary"), dict) else {}
        l4c_rl = final_m.get("red_lines", {})
        lines.extend(
            [
                "",
                f"## L4C 動態造船與建材閉環（期末第 `{final_m['day']}` 天）",
                "",
                (
                    f"- **開關與訂單概況**：`enabled={bool(l4c.get('enabled', False))}`，"
                    f"累計下單 `{int(l4c_sum.get('orders_placed_total', 0)):,}`／"
                    f"完工 `{int(l4c_sum.get('orders_completed_total', 0)):,}`／"
                    f"交船 `{int(l4c_sum.get('orders_claimed_total', 0)):,}`／"
                    f"退單 `{int(l4c_sum.get('orders_cancelled_total', 0)):,}`、"
                    f"船台稼動率 `{float(l4c_sum.get('slipway_utilization_pct', 0.0)):.1f}%`、"
                    f"造船貨物守恆誤差 `{int(l4c_rl.get('shipbuilding_goods_conservation_max_diff_raw', 0))}` raw、"
                    f"造船現金對帳誤差 `{int(l4c_rl.get('shipbuilding_cash_reconcile_diff_raw', 0))}` raw"
                ),
            ]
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
