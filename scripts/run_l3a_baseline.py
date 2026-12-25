"""《白銀世紀》L3A-5 真實世界資料檔 360 天體檢與平衡報表腳本。

特色：
- 100% 由 `data/` 通用 JSON 資料檔組裝世界（`load_world_data` + `build_world_from_data`），
  不寫死任何貨價、地圖、船型或配方。
- 執行「模式 A：診斷模式（開啟透支量測最低谷本金）」與「模式 B：實盤模式（關閉透支以推薦本金起步）」。
- 逐 tick 統計 30 支商隊航行／靠港等待／閒置時數、逐帳彙總貨款／稅金／水手薪資／淨利潤，
  並追蹤全海圖 18 種啟用貨物供需與需求加權均價、及同城雙船防扎堆遙測。
- 全程驗證每日金錢守恆誤差＝0、全帳重播誤差＝0、全世界貨物守恆誤差＝0、水手編制零流失，
  以及每位商人帳本淨變動誤差＝0、船隊工時守恆誤差＝0。
"""

from __future__ import annotations

import argparse
import json
import resource
import time
from dataclasses import asdict, dataclass, field
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim import (
    BuiltWorld,
    FleetRegistry,
    MoneyFlowCategory,
    PriceBand,
    ResidentClass,
    TraderAIConfig,
    TraderAITelemetry,
    WorldDataBundle,
    build_world_from_data,
    compute_base_price_processing_costs,
    compute_min_production_costs,
    load_world_data,
)
from silver_sim.fleet import FleetStatus
from silver_sim.ledger import AccountId, AccountType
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

# 預設執行設定與報告門檻常數（集中定義，不寫死於邏輯中）
DEFAULT_DATA_DIR = "data"
DEFAULT_SIMULATION_DAYS = 360
PERCENT_MULTIPLIER = 100
BYTES_PER_KIB = 1024
MS_PER_SECOND = 1000
MONEY_ROUND_DIGITS = 2
PRICE_ROUND_DIGITS = 2
QTY_ROUND_DIGITS = 2
RATIO_ROUND_DIGITS = 2
PCT_ROUND_DIGITS = 1
COST_ROUND_DIGITS = 3
TIME_ROUND_DIGITS = 3
REPORT_MAJORITY_BAND01_RATIO = Fraction(1, 2)
REPORT_CONSUMER_BOTTLENECK_RATIO = Fraction(1, 2)
REPORT_LOW_CASH_RESERVE_RATIO = Fraction(1, 10)
IN_TRANSIT_OVERDUE_GRACE_DAYS = 10
STAPLE_GOODS_TRACKED: tuple[str, str] = ("rice", "salt")
CONSUMER_GOODS_TRACKED: tuple[str, ...] = (
    "tea",
    "sugar",
    "meat",
    "liquor",
    "tools",
    "cloth",
    "porcelain",
    "silk",
    "lacquerware",
    "spices",
)
L4A_FOCUS_PORTS: tuple[str, ...] = ("ningbo", "batavia", "sakai", "brunei", "naha")


@dataclass(frozen=True)
class B2CostCheckRecord:
    good_id: str
    name_zh_tw: str
    tier: int
    active_in_simulation: bool
    price_floor: float
    min_unit_cost: float
    base_price: float
    price_ceiling: float
    base_input_processing_cost: float
    base_margin_pct: float
    margin_passed: bool
    passed: bool


@dataclass(frozen=True)
class GoodMarketSummary:
    good_id: str
    name_zh_tw: str
    tier: int
    base_price: float
    cargo_space: float
    day1_supply: float
    day1_demand: float
    avg_daily_supply: float
    avg_daily_demand: float
    avg_daily_consumption: float
    supply_demand_ratio: float
    final_supply: float
    final_demand: float
    weighted_avg_price: float
    final_weighted_price: float
    price_vs_base_pct: float


@dataclass(frozen=True)
class CityHealthReport:
    city_id: str
    name_zh_tw: str
    gov_id: str
    trade_tax_rate: float
    total_beds: int
    pop_start: int
    pop_end: int
    pops_start_by_class: dict[str, int]
    pops_end_by_class: dict[str, int]
    bed_occupancy_end_pct: float
    final_satisfactions: dict[str, float]
    rice_shortage_days: int
    salt_shortage_days: int
    rice_band_days: dict[int, int]
    salt_band_days: dict[int, int]
    consumer_shortage_days: dict[str, int]
    consumer_band4_days: dict[str, int]
    final_city_wallet_whole: float
    city_tax_revenue_whole: float
    active_workshops: int = 0
    mothballed_workshops: int = 0
    total_workshops: int = 0
    built_housing_count: int = 0
    built_workshop_count: int = 0
    mothball_events: int = 0
    reopen_events: int = 0


@dataclass(frozen=True)
class TraderHealthRecord:
    trader_id: str
    fleet_id: str
    home_port_id: str
    bound_to_home_port: bool
    ship_type_id: str
    standard_crew: int
    initial_cash_whole: float
    min_balance_whole: float
    final_balance_whole: float
    net_profit_whole: float
    goods_buy_spend_whole: float
    goods_sell_revenue_whole: float
    trade_tax_paid_whole: float
    crew_wage_paid_whole: float
    pnl_reconciliation_diff_raw: int
    total_departures: int
    trade_dispatches: int
    empty_reposition_dispatches: int
    reposition_piggyback_dispatches: int
    chained_empty_repositions: int
    stop_loss_local_liquidations: int
    stop_loss_relocation_dispatches: int
    home_arrivals: int
    avg_load_ratio_pct: float
    avg_trade_load_ratio_pct: float
    avg_trade_cargo_space: float
    goods_bought_qty: float
    goods_bought_space: float
    goods_sold_qty: float
    max_other_fleets_same_dest: int
    departures_with_3plus_en_route: int
    sailing_ticks: int
    port_stay_ticks: int
    idle_ticks: int
    sailing_days: float
    port_stay_days: float
    idle_days: float
    fleet_count: int = 1
    archetype: str = "trunk_merchant"
    liner_trade_dispatches: int = 0
    roamer_trade_dispatches: int = 0
    ships_added: int = 0
    liner_stop_loss_local_liquidations: int = 0
    roamer_stop_loss_local_liquidations: int = 0
    liner_stop_loss_local_sold_qty: float = 0.0
    roamer_stop_loss_local_sold_qty: float = 0.0
    ship_repair_spend_whole: float = 0.0
    repair_extra_ticks: int = 0
    repair_extra_days: float = 0.0
    harbor_lighterage_spend_whole: float = 0.0
    lighterage_extra_ticks: int = 0
    lighterage_extra_days: float = 0.0


@dataclass(frozen=True)
class ShipTypeLoadSummary:
    ship_type_id: str
    name_zh_tw: str
    cargo_capacity: float
    fleet_count: int
    total_departures: int
    trade_dispatches: int
    empty_reposition_dispatches: int
    reposition_piggyback_dispatches: int
    chained_empty_repositions: int
    avg_all_load_pct: float
    avg_trade_load_pct: float
    avg_trade_cargo_space: float


@dataclass(frozen=True)
class L3ASubRunReport:
    mode_label: str
    trader_allow_negative_buy: bool
    initial_trader_cash_whole: int | None
    days: int
    total_ticks: int
    elapsed_seconds: float
    ms_per_tick: float
    peak_memory_mb: float
    max_money_imbalance_raw: int
    full_replay_money_imbalance_raw: int
    max_goods_imbalance_raw: int
    max_trader_pnl_diff_raw: int
    fleet_time_mismatch_count: int
    initial_total_crew: int
    final_total_crew: int
    total_crew_delta: int
    crew_mismatch_count: int
    zombie_fleet_count: int
    worst_trough_whole: float
    recommended_startup_capital_whole: int
    min_trader_final_whole: float
    median_trader_final_whole: float
    max_trader_final_whole: float
    telemetry: TraderAITelemetry
    dispatches_by_ship_type: dict[str, int]
    ship_type_load_summaries: tuple[ShipTypeLoadSummary, ...]
    gov_tax_revenues_whole: dict[str, float]
    city_reports: tuple[CityHealthReport, ...]
    good_summaries: tuple[GoodMarketSummary, ...]
    trader_records: tuple[TraderHealthRecord, ...]
    diagnostic_findings: tuple[str, ...]
    departures_3plus_same_good_en_route: int = 0
    same_good_clustering_3plus_pct: float = 0.0
    max_other_fleets_same_dest_good: int = 0
    broker_intel_enabled: bool = False
    broker_avg_external_age_days: float = 0.0
    broker_max_external_age_days: float = 0.0
    broker_arrival_sync_count: int = 0
    broker_departure_sync_count: int = 0
    broker_mailbag_deliveries: int = 0
    broker_focus_ports_age: dict[str, tuple[float, float]] = field(default_factory=dict)
    stop_loss_local_sold_qty: float = 0.0
    stop_loss_relocation_qty: float = 0.0
    liner_stop_loss_local_liquidations: int = 0
    roamer_stop_loss_local_liquidations: int = 0
    liner_stop_loss_local_sold_qty: float = 0.0
    roamer_stop_loss_local_sold_qty: float = 0.0
    expected_trade_profit_whole: float = 0.0
    ms_per_day: float = 0.0
    phase_timings_seconds: dict[str, float] = field(default_factory=dict)
    phase_timings_ms_per_day: dict[str, float] = field(default_factory=dict)
    archetype_summaries: dict[str, dict[str, Any]] = field(default_factory=dict)
    ship_repair_dockyard_wallet_diff_raw: int = 0
    illegal_damaged_or_repairing_departure_count: int = 0
    hull_repair_telemetry: dict[str, Any] = field(default_factory=dict)
    accounting_cash_reconcile_max_diff_raw: int = 0
    fleet_to_trader_pnl_max_diff_raw: int = 0
    lighterage_fee_reconcile_diff_raw: int = 0
    non_trade_ship_ai_purchase_count: int = 0
    harbor_lighterage_telemetry: dict[str, Any] = field(default_factory=dict)
    ship_type_ecology: list[dict[str, Any]] = field(default_factory=list)
    accounting_summary: dict[str, Any] = field(default_factory=dict)
    initial_total_cash_whole: float = 0.0
    min_initial_cash_whole: float = 0.0
    shipbuilding_goods_conservation_max_diff_raw: int = 0
    shipbuilding_cash_reconcile_diff_raw: int = 0
    illegal_shipbuilding_violation_count: int = 0
    shipbuilding_telemetry: dict[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class L3ABaselineReport:
    data_dir: str
    days: int
    total_cities: int
    total_waypoints: int
    total_governments: int
    total_fleets: int
    total_home_bound_fleets: int
    total_free_fleets: int
    total_standard_crew: int
    b2_checks: tuple[B2CostCheckRecord, ...]
    diagnostic_subrun: L3ASubRunReport
    funded_subrun: L3ASubRunReport
    actions_run_url: str | None = None


def _count_zombie_fleets(
    reg: FleetRegistry,
    ai_cfg: TraderAIConfig,
    *,
    current_tick: int,
    ticks_per_day: int,
) -> int:
    base_overdue_ticks = ai_cfg.max_cargo_hold_ticks + ticks_per_day
    sailing_grace_overdue_ticks = (
        base_overdue_ticks + IN_TRANSIT_OVERDUE_GRACE_DAYS * ticks_per_day
    )
    count = 0
    for fl in reg.list_fleets():
        for gid in fl.cargo_hold.list_active_goods():
            age = fl.cargo_hold.lot_age_of(gid)
            if age is None:
                continue
            age_ticks = current_tick - age.first_loaded_tick
            over_hops = age.hops_held > ai_cfg.max_cargo_hops
            over_base_ticks = age_ticks >= base_overdue_ticks
            if not (over_hops or over_base_ticks):
                continue
            if (
                fl.status is FleetStatus.SAILING
                and not over_hops
                and age_ticks < sailing_grace_overdue_ticks
            ):
                continue
            count += 1
            break
    return count


def _compute_recommended_capital_whole(
    worst_trough_raw: int,
    bundle: WorldDataBundle,
) -> int:
    rules = bundle.rules
    needed_frac = (
        Fraction(max(0, -worst_trough_raw), rules.money_scale)
        * rules.trader_startup_capital_safety_multiplier
    )
    needed_whole = (
        needed_frac.numerator + needed_frac.denominator - 1
    ) // needed_frac.denominator
    step = rules.trader_startup_capital_round_step_whole
    rounded = ((needed_whole + step - 1) // step) * step
    return max(rules.trader_startup_capital_min_whole, rounded)


def _compute_b2_checks(bundle: WorldDataBundle) -> tuple[B2CostCheckRecord, ...]:
    rules = bundle.rules
    min_costs = compute_min_production_costs(bundle)
    proc_costs = compute_base_price_processing_costs(bundle)
    records: list[B2CostCheckRecord] = []
    for g in bundle.goods:
        floor = g.resolved_floor(rules.default_floor_ratio_of_base)
        ceiling = g.resolved_ceiling(rules.default_ceiling_ratio_of_base)
        cost = min_costs[g.good_id]
        proc_cost = proc_costs[g.good_id]
        has_inputs = any(
            r.inputs_per_worker_per_day
            for r in bundle.recipes
            if r.output_good_id == g.good_id
        )
        margin_pct = (
            round(
                float(((g.base_price - proc_cost) / proc_cost) * PERCENT_MULTIPLIER),
                PCT_ROUND_DIGITS,
            )
            if proc_cost > 0
            else 0.0
        )
        if has_inputs:
            margin_passed = g.base_price >= proc_cost * (
                Fraction(1) + rules.min_processing_base_margin_ratio
            )
        else:
            margin_passed = g.base_price > proc_cost
        passed = (0 <= floor < cost < g.base_price < ceiling) and margin_passed
        records.append(
            B2CostCheckRecord(
                good_id=g.good_id,
                name_zh_tw=g.name_zh_tw,
                tier=g.tier,
                active_in_simulation=g.active_in_simulation,
                price_floor=round(float(floor), MONEY_ROUND_DIGITS),
                min_unit_cost=round(float(cost), COST_ROUND_DIGITS),
                base_price=round(float(g.base_price), MONEY_ROUND_DIGITS),
                price_ceiling=round(float(ceiling), MONEY_ROUND_DIGITS),
                base_input_processing_cost=round(float(proc_cost), COST_ROUND_DIGITS),
                base_margin_pct=margin_pct,
                margin_passed=margin_passed,
                passed=passed,
            )
        )
    return tuple(records)


def _median_sorted(values: list[float]) -> float:
    n = len(values)
    if n == 0:
        return 0.0
    mid = n // 2
    if n % 2 == 1:
        return values[mid]
    return (values[mid - 1] + values[mid]) / float(len((values[mid - 1], values[mid])))


def _run_subrun(
    bundle: WorldDataBundle,
    *,
    days: int,
    trader_allow_negative_buy: bool,
    initial_trader_cash_whole: int | None,
    seed_override: int | None = None,
) -> L3ASubRunReport:
    t0 = time.perf_counter()
    built: BuiltWorld = build_world_from_data(
        bundle,
        trader_allow_negative_buy_override=trader_allow_negative_buy,
        initial_trader_cash_override=(
            Fraction(initial_trader_cash_whole, 1)
            if initial_trader_cash_whole is not None
            else None
        ),
        seed_override=seed_override,
    )
    world = built.world
    world.enable_phase_profiling()
    ledger = built.ledger
    rules = bundle.rules

    initial_crews = world.fleet_registry.snapshot_ship_crews()
    initial_total_crew = sum(initial_crews.values())

    city_data_map = bundle.cities_by_id()
    city_ids = world.list_city_ids()
    active_goods = tuple(g.good_id for g in bundle.active_goods())
    goods_by_id = bundle.goods_by_id()

    initial_cash_raw_by_trader: dict[str, int] = {
        tr.trader_id: ledger.balance_of(built.trader_accounts[tr.trader_id]).raw
        for tr in bundle.world_map.traders
        if tr.trader_id in built.trader_accounts
    }
    m_scale_init = rules.money_scale
    initial_total_cash_whole = round(
        sum(initial_cash_raw_by_trader.values()) / m_scale_init, MONEY_ROUND_DIGITS
    )
    min_initial_cash_whole = round(
        (min(initial_cash_raw_by_trader.values()) if initial_cash_raw_by_trader else 0)
        / m_scale_init,
        MONEY_ROUND_DIGITS,
    )

    pops_start: dict[str, dict[str, int]] = {}
    rice_short_days: dict[str, int] = {cid: 0 for cid in city_ids}
    salt_short_days: dict[str, int] = {cid: 0 for cid in city_ids}
    rice_bands: dict[str, dict[int, int]] = {
        cid: {int(b.value): 0 for b in PriceBand} for cid in city_ids
    }
    salt_bands: dict[str, dict[int, int]] = {
        cid: {int(b.value): 0 for b in PriceBand} for cid in city_ids
    }
    consumer_short_days: dict[str, dict[str, int]] = {
        cid: {gid: 0 for gid in CONSUMER_GOODS_TRACKED} for cid in city_ids
    }
    consumer_band4_days: dict[str, dict[str, int]] = {
        cid: {gid: 0 for gid in CONSUMER_GOODS_TRACKED} for cid in city_ids
    }

    for cid in city_ids:
        sim = world.get_city(cid)
        pops_start[cid] = {cls.value: cnt for cls, cnt in sim.populations.items()}

    fleet_ship_type: dict[str, str] = {}
    sailing_ticks_by_fleet: dict[str, int] = {}
    port_stay_ticks_by_fleet: dict[str, int] = {}
    repair_extra_ticks_by_fleet: dict[str, int] = {}
    lighterage_extra_ticks_by_fleet: dict[str, int] = {}
    idle_ticks_by_fleet: dict[str, int] = {}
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
    dispatches_by_ship_type: dict[str, int] = {
        st.ship_type_id: 0 for st in bundle.ship_types
    }

    # 全海圖 18 種貨物供需與加權均價累計容器
    sum_supply: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_demand: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_cons: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_weighted_price_num: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    sum_simple_avg_price: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    day1_supply: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    day1_demand: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    final_supply: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    final_demand: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    final_weighted_price: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
    locked_day_demand: dict[str, dict[str, Fraction]] = {}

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
    city_tax_raw: dict[str, int] = {cid: 0 for cid in city_ids}
    sb_ledger_prepaid_raw = 0
    sb_ledger_refund_raw = 0
    sb_ledger_ordnance_raw = 0
    sb_ledger_direct_buy_raw = 0
    sb_ledger_buy_order_raw = 0
    sb_ledger_margin_split_raw = 0

    def _consume_ledger_since() -> None:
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
        last_ledger_seq = ledger.total_entry_count

    max_money_imb = 0
    max_goods_imb = 0
    total_ticks = days * rules.ticks_per_day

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

        for fid in tick_rep.departed_fleet_ids:
            stid = fleet_ship_type[fid]
            dispatches_by_ship_type[stid] = dispatches_by_ship_type.get(stid, 0) + 1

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
            continue
        l4c_observer.observe_day(world, ds)

        max_money_imb = max(
            max_money_imb, abs(ds.money_conservation.imbalance.raw)
        )
        for grec in ds.global_goods_conservation.records:
            max_goods_imb = max(max_goods_imb, abs(grec.imbalance.raw))

        day_sup: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_dem: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_con: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_wp_num: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}
        day_sp_sum: dict[str, Fraction] = {gid: Fraction(0, 1) for gid in active_goods}

        for cid, crep in ds.city_reports:
            unmet_goods: set[str] = set()
            for rrec in crep.settlement.resident_records:
                if not rrec.satisfied:
                    unmet_goods.add(rrec.good_id)

            if "rice" in unmet_goods:
                rice_short_days[cid] += 1
            if "salt" in unmet_goods:
                salt_short_days[cid] += 1

            rice_band = int(crep.post_settlement_bands["rice"].value)
            salt_band = int(crep.post_settlement_bands["salt"].value)
            rice_bands[cid][rice_band] += 1
            salt_bands[cid][salt_band] += 1

            for cg in CONSUMER_GOODS_TRACKED:
                if cg in unmet_goods:
                    consumer_short_days[cid][cg] += 1
                if crep.post_settlement_bands[cg] is PriceBand.BAND_4_GLUT:
                    consumer_band4_days[cid][cg] += 1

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
            day_w_price = (
                day_wp_num[gid] / day_dem[gid] if day_dem[gid] > 0 else day_simple_avg
            )
            if tick_rep.day_index == 1:
                day1_supply[gid] = day_sup[gid]
                day1_demand[gid] = day_dem[gid]
            if tick_rep.day_index == days:
                final_supply[gid] = day_sup[gid]
                final_demand[gid] = day_dem[gid]
                final_weighted_price[gid] = day_w_price

        _consume_ledger_since()
        ledger.archive_entries(
            up_to_seq=last_ledger_seq,
            prune_rounds_up_to=ds.day_index,
        )

    elapsed = time.perf_counter() - t0
    ms_per_tick = (elapsed * float(MS_PER_SECOND)) / total_ticks if total_ticks > 0 else 0.0
    ms_per_day = (elapsed * float(MS_PER_SECOND)) / days if days > 0 else 0.0
    raw_phase_timings = world.phase_timings_snapshot()
    phase_timings_seconds = {
        k: round(v, TIME_ROUND_DIGITS) for k, v in sorted(raw_phase_timings.items())
    }
    phase_timings_ms_per_day = {
        k: round((v * float(MS_PER_SECOND)) / days if days > 0 else 0.0, TIME_ROUND_DIGITS)
        for k, v in sorted(raw_phase_timings.items())
    }
    rss_kb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    peak_mb = rss_kb / float(BYTES_PER_KIB)

    _consume_ledger_since()
    full_replay = ledger.verify_conservation(full_replay=True)

    added_crews = built.trader_ai.added_ship_crews()
    added_total_crew = sum(added_crews.values())
    tavern_recruited = (
        world.tavern_manager.total_crew_recruited
        if world.tavern_manager is not None
        else 0
    )
    combat_lost = (
        world.naval_combat.total_crew_combat_lost
        if world.naval_combat is not None
        else 0
    )
    combat_captured = (
        world.naval_combat.total_crew_captured_joined
        if world.naval_combat is not None
        else 0
    )
    expected_total_crew = (
        initial_total_crew
        + added_total_crew
        + tavern_recruited
        + combat_captured
        - combat_lost
    )
    final_crews = world.fleet_registry.snapshot_ship_crews()
    final_total_crew = sum(final_crews.values())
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
    crew_mismatch_count = abs(final_total_crew - expected_total_crew) + oob_ship_count

    zombie_count = _count_zombie_fleets(
        world.fleet_registry,
        built.trader_ai_config,
        current_tick=world.current_tick,
        ticks_per_day=rules.ticks_per_day,
    )

    fleet_snaps = built.trader_ai.fleet_telemetry_snapshot()
    m_scale = rules.money_scale
    q_scale = rules.qty_scale
    tpd_float = float(rules.ticks_per_day)

    trader_records: list[TraderHealthRecord] = []
    worst_trough_raw = 0
    first_trough = True
    final_wholes: list[float] = []
    max_trader_pnl_diff_raw = 0
    fleet_time_mismatch_count = 0

    for tr in bundle.world_map.traders:
        tid = tr.trader_id
        if tid not in built.trader_accounts:
            continue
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
            - ship_purchase_raw[tid]
            - ship_repair_raw[tid]
            - harbor_lighterage_raw[tid]
            - sailor_recruitment_raw[tid]
            - pirate_ransom_raw[tid]
            + naval_bounty_raw[tid]
        )
        pnl_diff_raw = ledger_net_raw - net_cash_delta_raw
        max_trader_pnl_diff_raw = max(max_trader_pnl_diff_raw, abs(pnl_diff_raw))

        fin_whole = round(fin_raw / m_scale, MONEY_ROUND_DIGITS)
        final_wholes.append(fin_whole)

        fl0 = tr.fleets[0]
        tr_crew_total = 0
        tr_s_ticks = 0
        tr_p_ticks = 0
        tr_r_ticks = 0
        tr_l_ticks = 0
        tr_i_ticks = 0
        tr_tot_dep = 0
        tr_trade_dep = 0
        tr_liner_trade_dep = 0
        tr_roamer_trade_dep = 0
        tr_empty_rep = 0
        tr_piggyback = 0
        tr_chained_empty = 0
        tr_sl_local = 0
        tr_sl_reloc = 0
        tr_liner_sl_local = 0
        tr_roamer_sl_local = 0
        tr_liner_sl_qty_raw = 0
        tr_roamer_sl_qty_raw = 0
        tr_ships_added = 0
        tr_home_arr = 0
        tr_crowded_dep = 0
        tr_max_other = 0
        tr_goods_bought_qty_raw = 0
        tr_goods_bought_space = Fraction(0, 1)
        tr_goods_sold_qty_raw = 0
        tr_sum_all_ratio = Fraction(0, 1)
        tr_sum_trd_ratio = Fraction(0, 1)
        tr_sum_trd_space = Fraction(0, 1)

        for tr_fl in tr.fleets:
            fid = tr_fl.fleet_id
            if not world.fleet_registry.has_fleet(fid):
                continue
            live_fl = world.fleet_registry.get_fleet(fid)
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
            tr_crew_total += sum(
                sh.crew_count if sh.crew_count is not None else 0
                for sh in live_fl.ships
            )
            s_ticks = sailing_ticks_by_fleet[fid]
            p_ticks = port_stay_ticks_by_fleet[fid]
            r_ticks = repair_extra_ticks_by_fleet[fid]
            l_ticks = lighterage_extra_ticks_by_fleet[fid]
            i_ticks = idle_ticks_by_fleet[fid]
            if (s_ticks + p_ticks + r_ticks + l_ticks + i_ticks) != total_ticks:
                fleet_time_mismatch_count += 1
            tr_s_ticks += s_ticks
            tr_p_ticks += p_ticks
            tr_r_ticks += r_ticks
            tr_l_ticks += l_ticks
            tr_i_ticks += i_ticks
            tr_tot_dep += snap.total_departures
            tr_trade_dep += snap.trade_dispatches
            tr_liner_trade_dep += snap.liner_trade_dispatches
            tr_roamer_trade_dep += snap.roamer_trade_dispatches
            tr_empty_rep += snap.empty_reposition_dispatches
            tr_piggyback += snap.reposition_piggyback_dispatches
            tr_chained_empty += snap.chained_empty_repositions
            tr_sl_local += snap.stop_loss_local_liquidations
            tr_sl_reloc += snap.stop_loss_relocation_dispatches
            tr_liner_sl_local += snap.liner_stop_loss_local_liquidations
            tr_roamer_sl_local += snap.roamer_stop_loss_local_liquidations
            tr_liner_sl_qty_raw += snap.liner_stop_loss_local_sold_qty_raw
            tr_roamer_sl_qty_raw += snap.roamer_stop_loss_local_sold_qty_raw
            tr_ships_added += snap.ships_added
            tr_home_arr += snap.home_arrivals
            tr_crowded_dep += snap.departures_with_3plus_en_route
            tr_max_other = max(tr_max_other, snap.max_other_fleets_same_dest)
            tr_goods_bought_qty_raw += snap.goods_bought_qty_raw
            tr_goods_bought_space += snap.goods_bought_space
            tr_goods_sold_qty_raw += snap.goods_sold_qty_raw
            tr_sum_all_ratio += snap.sum_departure_load_ratio
            tr_sum_trd_ratio += snap.sum_trade_load_ratio
            tr_sum_trd_space += snap.sum_trade_cargo_space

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
        avg_trade_space = (
            round(
                float(tr_sum_trd_space / tr_trade_dep),
                PCT_ROUND_DIGITS,
            )
            if tr_trade_dep > 0
            else 0.0
        )

        trader_records.append(
            TraderHealthRecord(
                trader_id=tid,
                fleet_id=fl0.fleet_id,
                home_port_id=fl0.home_port_id,
                bound_to_home_port=fl0.bound_to_home_port,
                ship_type_id=fl0.ships[0].ship_type_id,
                standard_crew=tr_crew_total,
                initial_cash_whole=round(init_raw / m_scale, MONEY_ROUND_DIGITS),
                min_balance_whole=round(min_raw / m_scale, MONEY_ROUND_DIGITS),
                final_balance_whole=fin_whole,
                net_profit_whole=round(net_cash_delta_raw / m_scale, MONEY_ROUND_DIGITS),
                goods_buy_spend_whole=round(buy_spend_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                goods_sell_revenue_whole=round(sell_rev_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                trade_tax_paid_whole=round(trade_tax_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                crew_wage_paid_whole=round(crew_wage_raw[tid] / m_scale, MONEY_ROUND_DIGITS),
                pnl_reconciliation_diff_raw=pnl_diff_raw,
                total_departures=tr_tot_dep,
                trade_dispatches=tr_trade_dep,
                empty_reposition_dispatches=tr_empty_rep,
                reposition_piggyback_dispatches=tr_piggyback,
                chained_empty_repositions=tr_chained_empty,
                stop_loss_local_liquidations=tr_sl_local,
                stop_loss_relocation_dispatches=tr_sl_reloc,
                home_arrivals=tr_home_arr,
                avg_load_ratio_pct=avg_load_pct,
                avg_trade_load_ratio_pct=avg_trade_load_pct,
                avg_trade_cargo_space=avg_trade_space,
                goods_bought_qty=round(tr_goods_bought_qty_raw / q_scale, QTY_ROUND_DIGITS),
                goods_bought_space=round(float(tr_goods_bought_space), QTY_ROUND_DIGITS),
                goods_sold_qty=round(tr_goods_sold_qty_raw / q_scale, QTY_ROUND_DIGITS),
                max_other_fleets_same_dest=tr_max_other,
                departures_with_3plus_en_route=tr_crowded_dep,
                sailing_ticks=tr_s_ticks,
                port_stay_ticks=tr_p_ticks,
                idle_ticks=tr_i_ticks,
                sailing_days=round(tr_s_ticks / tpd_float, PCT_ROUND_DIGITS),
                port_stay_days=round(tr_p_ticks / tpd_float, PCT_ROUND_DIGITS),
                idle_days=round(tr_i_ticks / tpd_float, PCT_ROUND_DIGITS),
                fleet_count=len(tr.fleets),
                archetype=built.trader_ai.archetype_of(tid).value,
                liner_trade_dispatches=tr_liner_trade_dep,
                roamer_trade_dispatches=tr_roamer_trade_dep,
                ships_added=tr_ships_added,
                liner_stop_loss_local_liquidations=tr_liner_sl_local,
                roamer_stop_loss_local_liquidations=tr_roamer_sl_local,
                liner_stop_loss_local_sold_qty=round(
                    tr_liner_sl_qty_raw / q_scale, QTY_ROUND_DIGITS
                ),
                roamer_stop_loss_local_sold_qty=round(
                    tr_roamer_sl_qty_raw / q_scale, QTY_ROUND_DIGITS
                ),
                ship_repair_spend_whole=round(
                    ship_repair_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                ),
                repair_extra_ticks=tr_r_ticks,
                repair_extra_days=round(tr_r_ticks / tpd_float, PCT_ROUND_DIGITS),
                harbor_lighterage_spend_whole=round(
                    harbor_lighterage_raw[tid] / m_scale, MONEY_ROUND_DIGITS
                ),
                lighterage_extra_ticks=tr_l_ticks,
                lighterage_extra_days=round(tr_l_ticks / tpd_float, PCT_ROUND_DIGITS),
            )
        )

    ship_type_load_summaries: list[ShipTypeLoadSummary] = []
    for st in bundle.ship_types:
        st_id = st.ship_type_id
        matching_fids = [
            fl.fleet_id
            for fl in world.fleet_registry.list_fleets()
            if fl.ships and fl.ships[0].ship_type.ship_type_id == st_id and fl.fleet_id in fleet_snaps
        ]
        st_tot_dep = sum(fleet_snaps[fid].total_departures for fid in matching_fids)
        st_trd_dep = sum(fleet_snaps[fid].trade_dispatches for fid in matching_fids)
        st_emp_dep = sum(
            fleet_snaps[fid].empty_reposition_dispatches for fid in matching_fids
        )
        st_pig_dep = sum(
            fleet_snaps[fid].reposition_piggyback_dispatches for fid in matching_fids
        )
        st_chk_emp = sum(
            fleet_snaps[fid].chained_empty_repositions for fid in matching_fids
        )
        st_sum_all_ratio = sum(
            (fleet_snaps[fid].sum_departure_load_ratio for fid in matching_fids),
            Fraction(0, 1),
        )
        st_sum_trd_ratio = sum(
            (fleet_snaps[fid].sum_trade_load_ratio for fid in matching_fids),
            Fraction(0, 1),
        )
        st_sum_trd_space = sum(
            (fleet_snaps[fid].sum_trade_cargo_space for fid in matching_fids),
            Fraction(0, 1),
        )
        st_avg_all = (
            round(
                float(st_sum_all_ratio / st_tot_dep) * float(PERCENT_MULTIPLIER),
                PCT_ROUND_DIGITS,
            )
            if st_tot_dep > 0
            else 0.0
        )
        st_avg_trd = (
            round(
                float(st_sum_trd_ratio / st_trd_dep) * float(PERCENT_MULTIPLIER),
                PCT_ROUND_DIGITS,
            )
            if st_trd_dep > 0
            else 0.0
        )
        st_avg_sp = (
            round(float(st_sum_trd_space / st_trd_dep), PCT_ROUND_DIGITS)
            if st_trd_dep > 0
            else 0.0
        )
        ship_type_load_summaries.append(
            ShipTypeLoadSummary(
                ship_type_id=st_id,
                name_zh_tw=st.name_zh_tw,
                cargo_capacity=round(float(st.cargo_capacity), QTY_ROUND_DIGITS),
                fleet_count=len(matching_fids),
                total_departures=st_tot_dep,
                trade_dispatches=st_trd_dep,
                empty_reposition_dispatches=st_emp_dep,
                reposition_piggyback_dispatches=st_pig_dep,
                chained_empty_repositions=st_chk_emp,
                avg_all_load_pct=st_avg_all,
                avg_trade_load_pct=st_avg_trd,
                avg_trade_cargo_space=st_avg_sp,
            )
        )

    days_frac = Fraction(days, 1)
    good_summaries: list[GoodMarketSummary] = []
    for gid in active_goods:
        g_meta = goods_by_id[gid]
        avg_sup = sum_supply[gid] / days_frac
        avg_dem = sum_demand[gid] / days_frac
        avg_con = sum_cons[gid] / days_frac
        ratio = (avg_sup / avg_dem) if avg_dem > 0 else Fraction(0, 1)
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
        good_summaries.append(
            GoodMarketSummary(
                good_id=gid,
                name_zh_tw=g_meta.name_zh_tw,
                tier=g_meta.tier,
                base_price=round(float(g_meta.base_price), PRICE_ROUND_DIGITS),
                cargo_space=round(float(g_meta.cargo_space), RATIO_ROUND_DIGITS),
                day1_supply=round(float(day1_supply[gid]), QTY_ROUND_DIGITS),
                day1_demand=round(float(day1_demand[gid]), QTY_ROUND_DIGITS),
                avg_daily_supply=round(float(avg_sup), QTY_ROUND_DIGITS),
                avg_daily_demand=round(float(avg_dem), QTY_ROUND_DIGITS),
                avg_daily_consumption=round(float(avg_con), QTY_ROUND_DIGITS),
                supply_demand_ratio=round(float(ratio), RATIO_ROUND_DIGITS),
                final_supply=round(float(final_supply[gid]), QTY_ROUND_DIGITS),
                final_demand=round(float(final_demand[gid]), QTY_ROUND_DIGITS),
                weighted_avg_price=round(float(w_avg_px), PRICE_ROUND_DIGITS),
                final_weighted_price=round(
                    float(final_weighted_price[gid]), PRICE_ROUND_DIGITS
                ),
                price_vs_base_pct=round(float(vs_base_pct), PCT_ROUND_DIGITS),
            )
        )

    sorted_finals = sorted(final_wholes)
    recommended_whole = _compute_recommended_capital_whole(worst_trough_raw, bundle)

    gov_taxes = {
        gid: round(ledger.balance_of(acct).raw / m_scale, MONEY_ROUND_DIGITS)
        for gid, acct in sorted(built.gov_accounts.items())
    }

    ce_snap = built.city_expansion_engine.telemetry_snapshot()
    city_reports: list[CityHealthReport] = []
    for cid in city_ids:
        sim = world.get_city(cid)
        c_data = city_data_map[cid]
        pops_end_cls = {cls.value: cnt for cls, cnt in sim.populations.items()}
        pop_s = sum(pops_start[cid].values())
        pop_e = sum(pops_end_cls.values())
        beds = sim.total_beds
        occ_pct = (
            round((pop_e * PERCENT_MULTIPLIER) / beds, PCT_ROUND_DIGITS)
            if beds > 0
            else 0.0
        )
        sats = {
            cls.value: round(float(val), MONEY_ROUND_DIGITS)
            for cls, val in sim.satisfactions.items()
        }
        active_ws = sum(1 for ws in sim.workshops if not ws.is_mothballed)
        moth_ws = sum(1 for ws in sim.workshops if ws.is_mothballed)
        c_d1 = ce_snap.by_city.get(cid)
        city_reports.append(
            CityHealthReport(
                city_id=cid,
                name_zh_tw=c_data.name_zh_tw,
                gov_id=c_data.gov_id,
                trade_tax_rate=float(c_data.trade_tax_rate),
                total_beds=beds,
                pop_start=pop_s,
                pop_end=pop_e,
                pops_start_by_class=pops_start[cid],
                pops_end_by_class=pops_end_cls,
                bed_occupancy_end_pct=occ_pct,
                final_satisfactions=sats,
                rice_shortage_days=rice_short_days[cid],
                salt_shortage_days=salt_short_days[cid],
                rice_band_days=rice_bands[cid],
                salt_band_days=salt_bands[cid],
                consumer_shortage_days=consumer_short_days[cid],
                consumer_band4_days=consumer_band4_days[cid],
                final_city_wallet_whole=round(
                    ledger.balance_of(
                        built.city_treasury_accounts[cid]
                        if cid in built.city_treasury_accounts
                        else built.city_accounts[cid]
                    ).raw
                    / m_scale,
                    MONEY_ROUND_DIGITS,
                ),
                city_tax_revenue_whole=round(
                    city_tax_raw[cid] / m_scale, MONEY_ROUND_DIGITS
                ),
                active_workshops=active_ws,
                mothballed_workshops=moth_ws,
                total_workshops=len(sim.workshops),
                built_housing_count=(
                    c_d1.housing_completed_total if c_d1 is not None else 0
                ),
                built_workshop_count=(
                    c_d1.workshop_completed_total if c_d1 is not None else 0
                ),
                mothball_events=(
                    c_d1.workshop_mothballed_total if c_d1 is not None else 0
                ),
                reopen_events=(
                    c_d1.workshop_reopened_total if c_d1 is not None else 0
                ),
            )
        )

    archetype_summaries: dict[str, dict[str, Any]] = {}
    by_arch: dict[str, list[TraderHealthRecord]] = {}
    for rec in trader_records:
        by_arch.setdefault(rec.archetype, []).append(rec)
    for arch_key in sorted(by_arch.keys()):
        recs = by_arch[arch_key]
        tot_np = sum(r.net_profit_whole for r in recs)
        cnt_a = len(recs)
        archetype_summaries[arch_key] = {
            "count": cnt_a,
            "ships_added": sum(r.ships_added for r in recs),
            "total_net_profit_whole": round(tot_np, MONEY_ROUND_DIGITS),
            "avg_net_profit_whole": round(tot_np / cnt_a, MONEY_ROUND_DIGITS),
            "weakest_final_balance_whole": min(r.final_balance_whole for r in recs),
            "liner_trade_dispatches": sum(r.liner_trade_dispatches for r in recs),
            "roamer_trade_dispatches": sum(r.roamer_trade_dispatches for r in recs),
            "liner_stop_loss_local_liquidations": sum(
                r.liner_stop_loss_local_liquidations for r in recs
            ),
            "roamer_stop_loss_local_liquidations": sum(
                r.roamer_stop_loss_local_liquidations for r in recs
            ),
            "liner_stop_loss_local_sold_qty": round(
                sum(r.liner_stop_loss_local_sold_qty for r in recs), QTY_ROUND_DIGITS
            ),
            "roamer_stop_loss_local_sold_qty": round(
                sum(r.roamer_stop_loss_local_sold_qty for r in recs), QTY_ROUND_DIGITS
            ),
            "ship_repair_spend_whole": round(
                sum(r.ship_repair_spend_whole for r in recs), MONEY_ROUND_DIGITS
            ),
            "harbor_lighterage_spend_whole": round(
                sum(r.harbor_lighterage_spend_whole for r in recs), MONEY_ROUND_DIGITS
            ),
        }

    findings = _summarize_findings(
        days=days,
        city_reports=city_reports,
        trader_records=trader_records,
        trader_allow_negative_buy=trader_allow_negative_buy,
        initial_trader_cash_whole=initial_trader_cash_whole,
    )

    ai_telem = built.trader_ai.telemetry
    tot_dep_all = sum(fleet_snaps[fid].total_departures for fid in fleet_snaps)
    same_good_3plus = sum(
        fleet_snaps[fid].departures_with_3plus_same_good_en_route for fid in fleet_snaps
    )
    same_good_pct = (
        round(
            (same_good_3plus * float(PERCENT_MULTIPLIER)) / tot_dep_all,
            PCT_ROUND_DIGITS,
        )
        if tot_dep_all > 0
        else 0.0
    )
    max_same_good = max(
        (fleet_snaps[fid].max_other_fleets_same_dest_good for fid in fleet_snaps),
        default=0,
    )
    broker_enabled = built.broker_intel is not None
    broker_avg_age = 0.0
    broker_max_age = 0.0
    broker_arr_cnt = 0
    broker_dep_cnt = 0
    broker_bag_cnt = 0
    broker_focus_age: dict[str, tuple[float, float]] = {}
    if built.broker_intel is not None:
        bih = built.broker_intel.world_intel_health_snapshot(
            world, current_tick=world.current_tick
        )
        broker_avg_age = round(float(bih.avg_external_age_days), TIME_ROUND_DIGITS)
        broker_max_age = round(float(bih.max_external_age_days), TIME_ROUND_DIGITS)
        broker_arr_cnt = bih.arrival_sync_count
        broker_dep_cnt = bih.departure_sync_count
        broker_bag_cnt = bih.mailbag_deliveries
        for fcid in L4A_FOCUS_PORTS:
            if fcid in bih.per_port_stats:
                ps = bih.per_port_stats[fcid]
                broker_focus_age[fcid] = (
                    round(float(ps.avg_external_age_days), PCT_ROUND_DIGITS),
                    round(float(ps.max_external_age_days), PCT_ROUND_DIGITS),
                )

    dockyard_wallet_total_raw = sum(
        ledger.balance_of(acct).raw for acct in built.dockyard_accounts.values()
    )
    hrm = built.hull_repair_manager
    hrm_tel = hrm.telemetry if hrm is not None else None
    hrm_total_cost_raw = hrm_tel.total_repair_cost_raw if hrm_tel is not None else 0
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
            (sum(float(s.hull_ratio) for s in all_live_ships) * float(PERCENT_MULTIPLIER))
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
        "routine_repair_events": hrm_tel.routine_repair_events if hrm_tel is not None else 0,
        "mandatory_repair_events": hrm_tel.mandatory_repair_events if hrm_tel is not None else 0,
        "manual_repair_events": hrm_tel.manual_repair_events if hrm_tel is not None else 0,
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
    l4c_payload = build_l4c_report_payload(
        bundle=bundle,
        built=built,
        observer=l4c_observer,
        shipbuilding_cash_reconcile_diff_raw=shipbuilding_cash_reconcile_diff_raw,
        current_day=days,
    )

    return L3ASubRunReport(
        mode_label=(
            "模式 A：診斷模式（開啟散商透支量測本金最低谷）"
            if trader_allow_negative_buy
            else (
                "模式 B：實盤模式（F6 關閉透支＋讀取 world_map.json 分層開局本金）"
                if initial_trader_cash_whole is None
                else "模式 B：實盤模式（F6 關閉透支＋依指定本金起步）"
            )
        ),
        trader_allow_negative_buy=trader_allow_negative_buy,
        initial_trader_cash_whole=initial_trader_cash_whole,
        days=days,
        total_ticks=total_ticks,
        elapsed_seconds=round(elapsed, TIME_ROUND_DIGITS),
        ms_per_tick=round(ms_per_tick, TIME_ROUND_DIGITS),
        peak_memory_mb=round(peak_mb, MONEY_ROUND_DIGITS),
        max_money_imbalance_raw=max_money_imb,
        full_replay_money_imbalance_raw=full_replay.imbalance.raw,
        max_goods_imbalance_raw=max_goods_imb,
        max_trader_pnl_diff_raw=max_trader_pnl_diff_raw,
        fleet_time_mismatch_count=fleet_time_mismatch_count,
        initial_total_crew=initial_total_crew,
        final_total_crew=final_total_crew,
        total_crew_delta=final_total_crew - expected_total_crew,
        crew_mismatch_count=crew_mismatch_count,
        zombie_fleet_count=zombie_count,
        worst_trough_whole=round(worst_trough_raw / m_scale, MONEY_ROUND_DIGITS),
        recommended_startup_capital_whole=recommended_whole,
        min_trader_final_whole=sorted_finals[0] if sorted_finals else 0.0,
        median_trader_final_whole=_median_sorted(sorted_finals),
        max_trader_final_whole=sorted_finals[-1] if sorted_finals else 0.0,
        telemetry=ai_telem,
        dispatches_by_ship_type=dispatches_by_ship_type,
        ship_type_load_summaries=tuple(ship_type_load_summaries),
        gov_tax_revenues_whole=gov_taxes,
        city_reports=tuple(city_reports),
        good_summaries=tuple(good_summaries),
        trader_records=tuple(trader_records),
        diagnostic_findings=tuple(findings),
        departures_3plus_same_good_en_route=same_good_3plus,
        same_good_clustering_3plus_pct=same_good_pct,
        max_other_fleets_same_dest_good=max_same_good,
        broker_intel_enabled=broker_enabled,
        broker_avg_external_age_days=broker_avg_age,
        broker_max_external_age_days=broker_max_age,
        broker_arrival_sync_count=broker_arr_cnt,
        broker_departure_sync_count=broker_dep_cnt,
        broker_mailbag_deliveries=broker_bag_cnt,
        broker_focus_ports_age=broker_focus_age,
        stop_loss_local_sold_qty=round(
            ai_telem.stop_loss_local_sold_qty_raw / q_scale, QTY_ROUND_DIGITS
        ),
        stop_loss_relocation_qty=round(
            ai_telem.stop_loss_relocation_qty_raw / q_scale, QTY_ROUND_DIGITS
        ),
        liner_stop_loss_local_liquidations=ai_telem.liner_stop_loss_local_liquidations,
        roamer_stop_loss_local_liquidations=ai_telem.roamer_stop_loss_local_liquidations,
        liner_stop_loss_local_sold_qty=round(
            ai_telem.liner_stop_loss_local_sold_qty_raw / q_scale, QTY_ROUND_DIGITS
        ),
        roamer_stop_loss_local_sold_qty=round(
            ai_telem.roamer_stop_loss_local_sold_qty_raw / q_scale, QTY_ROUND_DIGITS
        ),
        expected_trade_profit_whole=round(
            ai_telem.expected_trade_profit_raw_total / m_scale, MONEY_ROUND_DIGITS
        ),
        ms_per_day=round(ms_per_day, TIME_ROUND_DIGITS),
        phase_timings_seconds=phase_timings_seconds,
        phase_timings_ms_per_day=phase_timings_ms_per_day,
        archetype_summaries=archetype_summaries,
        ship_repair_dockyard_wallet_diff_raw=ship_repair_dockyard_wallet_diff_raw,
        illegal_damaged_or_repairing_departure_count=(
            illegal_damaged_or_repairing_departure_count
        ),
        hull_repair_telemetry=hull_repair_telemetry,
        accounting_cash_reconcile_max_diff_raw=int(
            l4b2_payload["accounting_cash_reconcile_max_diff_raw"]
        ),
        fleet_to_trader_pnl_max_diff_raw=int(
            l4b2_payload["fleet_to_trader_pnl_max_diff_raw"]
        ),
        lighterage_fee_reconcile_diff_raw=int(
            l4b2_payload["lighterage_fee_reconcile_diff_raw"]
        ),
        non_trade_ship_ai_purchase_count=int(
            l4b2_payload["non_trade_ship_ai_purchase_count"]
        ),
        harbor_lighterage_telemetry=dict(l4b2_payload["harbor_lighterage_telemetry"]),
        ship_type_ecology=list(l4b2_payload["ship_type_ecology"]),
        accounting_summary=dict(l4b2_payload["accounting_summary"]),
        initial_total_cash_whole=initial_total_cash_whole,
        min_initial_cash_whole=min_initial_cash_whole,
        shipbuilding_goods_conservation_max_diff_raw=int(
            l4c_payload["shipbuilding_goods_conservation_max_diff_raw"]
        ),
        shipbuilding_cash_reconcile_diff_raw=int(
            l4c_payload["shipbuilding_cash_reconcile_diff_raw"]
        ),
        illegal_shipbuilding_violation_count=int(
            l4c_payload["illegal_shipbuilding_violation_count"]
        ),
        shipbuilding_telemetry=dict(l4c_payload["shipbuilding_telemetry"]),
    )


def _summarize_findings(
    *,
    days: int,
    city_reports: list[CityHealthReport],
    trader_records: list[TraderHealthRecord],
    trader_allow_negative_buy: bool,
    initial_trader_cash_whole: int | None,
) -> list[str]:
    findings: list[str] = []

    rice_short_cities = [
        f"{c.name_zh_tw}({c.rice_shortage_days}天)"
        for c in city_reports
        if c.rice_shortage_days > 0
    ]
    if rice_short_cities:
        findings.append(f"出現缺米天數的城市：{', '.join(rice_short_cities)}")
    else:
        findings.append("全圖 16 座城市全程 0 天缺米")

    salt_short_cities = [
        f"{c.name_zh_tw}({c.salt_shortage_days}天)"
        for c in city_reports
        if c.salt_shortage_days > 0
    ]
    if salt_short_cities:
        findings.append(f"出現缺鹽天數的城市：{', '.join(salt_short_cities)}")
    else:
        findings.append("全圖 16 座城市全程 0 天缺鹽")

    band01_rice = [
        f"{c.name_zh_tw}({c.rice_band_days[0] + c.rice_band_days[1]}/{days}天)"
        for c in city_reports
        if Fraction(c.rice_band_days[0] + c.rice_band_days[1], days)
        >= REPORT_MAJORITY_BAND01_RATIO
    ]
    if band01_rice:
        findings.append(f"米價超過半數天數停在 0/1 級（偏缺／危機）：{', '.join(band01_rice)}")

    band01_salt = [
        f"{c.name_zh_tw}({c.salt_band_days[0] + c.salt_band_days[1]}/{days}天)"
        for c in city_reports
        if Fraction(c.salt_band_days[0] + c.salt_band_days[1], days)
        >= REPORT_MAJORITY_BAND01_RATIO
    ]
    if band01_salt:
        findings.append(f"鹽價超過半數天數停在 0/1 級（偏缺／危機）：{', '.join(band01_salt)}")

    shrinking = [
        f"{c.name_zh_tw}({c.pop_start}->{c.pop_end})"
        for c in city_reports
        if c.pop_end < c.pop_start
    ]
    stagnant = [
        f"{c.name_zh_tw}({c.pop_start})"
        for c in city_reports
        if c.pop_end == c.pop_start
    ]
    full_beds = [
        f"{c.name_zh_tw}({c.pop_end}/{c.total_beds})"
        for c in city_reports
        if c.pop_end >= c.total_beds
    ]
    if shrinking:
        findings.append(f"人口萎縮城市：{', '.join(shrinking)}")
    if stagnant:
        findings.append(f"人口完全零成長城市：{', '.join(stagnant)}")
    if full_beds:
        findings.append(f"已自然住滿初始床位上限城市：{', '.join(full_beds)}")

    total_city_days = len(city_reports) * days
    bottleneck_goods: list[str] = []
    for cg in CONSUMER_GOODS_TRACKED:
        short_sum = sum(c.consumer_shortage_days[cg] for c in city_reports)
        if Fraction(short_sum, total_city_days) >= REPORT_CONSUMER_BOTTLENECK_RATIO:
            pct = round(float(Fraction(short_sum * PERCENT_MULTIPLIER, total_city_days)), 1)
            bottleneck_goods.append(f"{cg}({pct}%城日缺貨)")
    if bottleneck_goods:
        findings.append(f"多城普遍長期短缺之消費品（供需張力／缺口訊號）：{', '.join(bottleneck_goods)}")

    total_dep = sum(t.total_departures for t in trader_records)
    crowded_dep = sum(t.departures_with_3plus_en_route for t in trader_records)
    if total_dep > 0:
        crowd_pct = round(
            float(Fraction(crowded_dep * PERCENT_MULTIPLIER, total_dep)), PCT_ROUND_DIGITS
        )
        findings.append(
            f"商隊扎堆遙測：3 艘以上同往相同目的港出航 {crowded_dep}/{total_dep} 次（{crowd_pct}%）"
        )

    if not trader_allow_negative_buy:
        loss_traders = [
            f"{t.trader_id}({t.net_profit_whole:+.0f})"
            for t in trader_records
            if t.net_profit_whole < 0
        ]
        if loss_traders:
            findings.append(f"期末淨虧損（低於開局本金）之散商：{', '.join(loss_traders)}")
        else:
            findings.append(f"實盤模式全數 {len(trader_records)} 支商隊皆為正盈餘")
        low_cash = [
            f"{t.trader_id}(最低{t.min_balance_whole})"
            for t in trader_records
            if t.min_balance_whole
            < (
                t.initial_cash_whole * float(REPORT_LOW_CASH_RESERVE_RATIO)
                if initial_trader_cash_whole is None
                else float(
                    Fraction(initial_trader_cash_whole, 1)
                    * REPORT_LOW_CASH_RESERVE_RATIO
                )
            )
        ]
        if low_cash:
            findings.append(f"營運期間最低資金低於開局 10% 之散商：{', '.join(low_cash)}")

    return findings


def run_l3a_baseline(
    *,
    data_dir: Path,
    days: int = DEFAULT_SIMULATION_DAYS,
    seed_override: int | None = None,
    actions_run_url: str | None = None,
) -> L3ABaselineReport:
    """載入通用 `data/` 資料並執行完整 L3A 雙模式體檢。"""
    if days < 1:
        raise ValueError(f"days must be >= 1, got {days}")
    bundle = load_world_data(data_dir)
    b2_checks = _compute_b2_checks(bundle)

    diag = _run_subrun(
        bundle,
        days=days,
        trader_allow_negative_buy=True,
        initial_trader_cash_whole=0,
        seed_override=seed_override,
    )
    funded = _run_subrun(
        bundle,
        days=days,
        trader_allow_negative_buy=False,
        initial_trader_cash_whole=None,
        seed_override=seed_override,
    )

    waypoints = sum(1 for n in bundle.world_map.nodes if n.node_type.value in ("waypoint", "chokepoint"))
    active_trader_ids = {ts.trader_id for ts in diag.trader_records}
    total_fleets = sum(
        len(t.fleets) for t in bundle.world_map.traders if t.trader_id in active_trader_ids
    )
    total_home_bound_fleets = sum(
        1
        for t in bundle.world_map.traders
        if t.trader_id in active_trader_ids
        for fl in t.fleets
        if fl.bound_to_home_port
    )
    total_free_fleets = total_fleets - total_home_bound_fleets
    return L3ABaselineReport(
        data_dir=str(data_dir),
        days=days,
        total_cities=len(bundle.world_map.cities),
        total_waypoints=waypoints,
        total_governments=len(bundle.world_map.governments),
        total_fleets=total_fleets,
        total_home_bound_fleets=total_home_bound_fleets,
        total_free_fleets=total_free_fleets,
        total_standard_crew=diag.initial_total_crew,
        b2_checks=b2_checks,
        diagnostic_subrun=diag,
        funded_subrun=funded,
        actions_run_url=actions_run_url,
    )


def format_markdown_report(report: L3ABaselineReport) -> str:
    """輸出繁體中文 Markdown 格式之 L3A-5 基礎結構與價格曲線校準體檢報表。"""
    lines: list[str] = [
        f"# 《白銀世紀》L3A-5 基礎結構與價格曲線校準（{report.days} 天）體檢驗證報告",
        "",
        f"- **資料來源**：`{report.data_dir}/`（{report.total_cities} 座港口、{report.total_waypoints} 個海上要衝、{report.total_governments} 個政權、{report.total_fleets} 支商隊〔{report.total_home_bound_fleets} 歸屬母港＋{report.total_free_fleets} 自由散商〕、合計 {report.total_standard_crew} 名標準水手）",
        f"- **模擬天數**：`{report.days}` 天（`{report.days * 24}` 小時）",
    ]
    if report.actions_run_url:
        lines.append(f"- **GitHub 雲端自動化執行紀錄**：{report.actions_run_url}")
    lines.extend(["", "---", "", "## 一、B2 全 20 種貨物地板價與 1-A 基準價毛利靜態檢查", ""])
    lines.append(
        "| 貨物 | 名稱 | 層級 | L3 啟用 | 地板價 | 最低理論成本 | 按基準價加工成本 | 基準價 | 基準毛利率 | 天花板價 | 通過 |"
    )
    lines.append("|---|---|---:|:---:|---:|---:|---:|---:|---:|---:|:---:|")
    for chk in report.b2_checks:
        active_str = "啟用" if chk.active_in_simulation else "預留"
        pass_str = (
            "通過" if (chk.passed and chk.margin_passed) else "**失敗**"
        )
        lines.append(
            f"| {chk.good_id} | {chk.name_zh_tw} | {chk.tier} | {active_str} | "
            f"{chk.price_floor:.2f} | {chk.min_unit_cost:.3f} | "
            f"{chk.base_input_processing_cost:.3f} | {chk.base_price:.2f} | "
            f"{chk.base_margin_pct:+.1f}% | {chk.price_ceiling:.2f} | {pass_str} |"
        )

    for idx, sub in enumerate((report.diagnostic_subrun, report.funded_subrun), start=1):
        sec_num = "二" if idx == 1 else "三"
        total_dep = sum(t.total_departures for t in sub.trader_records)
        total_crowded = sum(t.departures_with_3plus_en_route for t in sub.trader_records)
        tot_piggyback = sum(
            t.reposition_piggyback_dispatches for t in sub.trader_records
        )
        tot_chained_empty = sum(
            t.chained_empty_repositions for t in sub.trader_records
        )
        max_other_dest = max(
            (t.max_other_fleets_same_dest for t in sub.trader_records), default=0
        )
        crowd_pct = (
            round((total_crowded * float(PERCENT_MULTIPLIER)) / total_dep, PCT_ROUND_DIGITS)
            if total_dep > 0
            else 0.0
        )
        gross_trade_profit_whole = sum(
            t.goods_sell_revenue_whole - t.goods_buy_spend_whole - t.trade_tax_paid_whole
            for t in sub.trader_records
        )
        focus_age_str = (
            " ｜ ".join(
                f"{cid}:均{ages[0]:.1f}d/最舊{ages[1]:.1f}d"
                for cid, ages in sorted(sub.broker_focus_ports_age.items())
            )
            if sub.broker_focus_ports_age
            else "無"
        )
        init_cash_desc = (
            f"`{sub.initial_trader_cash_whole:,}` 元"
            if sub.initial_trader_cash_whole is not None
            else f"分層開局本金（合計 `{sub.initial_total_cash_whole:,.0f}` 元、單商最低 `{sub.min_initial_cash_whole:,.0f}` 元，讀取自 `world_map.json`）"
        )
        lines.extend(
            [
                "",
                "---",
                "",
                f"## {sec_num}、{sub.mode_label}",
                "",
                f"- **開局每商本金／透支開關**：{init_cash_desc}，`trader_allow_negative_buy={sub.trader_allow_negative_buy}`",
                f"- **效能指標**：耗時 `{sub.elapsed_seconds}` 秒（平均 `{sub.ms_per_tick}` ms/tick），尖峰記憶體 `{sub.peak_memory_mb}` MB",
                f"- **守恆誤差檢核**：每日金錢誤差 `{sub.max_money_imbalance_raw}`／全帳重播誤差 `{sub.full_replay_money_imbalance_raw}`／全世界貨物誤差 `{sub.max_goods_imbalance_raw}`",
                f"- **商隊對帳與工時守恆**：商人逐帳淨盈虧誤差上限 `{sub.max_trader_pnl_diff_raw}`／船隊工時加總不符數 `{sub.fleet_time_mismatch_count}`／修船 vs 船塢錢包誤差 `{sub.ship_repair_dockyard_wallet_diff_raw}`／危船或未完修違規出航 `{sub.illegal_damaged_or_repairing_departure_count}`／會計現金對帳 `{sub.accounting_cash_reconcile_max_diff_raw}`／船隊歸屬對帳 `{sub.fleet_to_trader_pnl_max_diff_raw}`／駁船專戶對帳 `{sub.lighterage_fee_reconcile_diff_raw}`／AI誤購非商船 `{sub.non_trade_ship_ai_purchase_count}`（應全為 `0`）",
                f"- **水手編制閘口檢核**：開局 `{sub.initial_total_crew}` 人 → 期末 `{sub.final_total_crew}` 人（總差 `{sub.total_crew_delta}`、逐船不符數 `{sub.crew_mismatch_count}`）",
                f"- **僵屍卡死船數**：`{sub.zombie_fleet_count}` 支",
                f"- **散商最低谷／推薦起步本金／期末資金分布**：最低谷 `{sub.worst_trough_whole:,.2f}` 元 → 推薦本金 `>= {sub.recommended_startup_capital_whole:,}` 元；期末最低 `{sub.min_trader_final_whole:,.2f}` ／ 中位 `{sub.median_trader_final_whole:,.2f}` ／ 最高 `{sub.max_trader_final_whole:,.2f}` 元",
                f"- **散商遙測**：評估 `{sub.telemetry.decision_evaluations}`、帶貨出航 `{sub.telemetry.trade_dispatches}`（含順路改載 `{tot_piggyback}`）、7B 空船 `{sub.telemetry.reposition_dispatches}`（連環空船 `{tot_chained_empty}`）、7A 就地斬倉 `{sub.telemetry.stop_loss_local_liquidations}`、7A 跨港斬倉 `{sub.telemetry.stop_loss_relocation_dispatches}`、動態擴編 `+{sub.telemetry.ships_added}` 艘（花費 `{sub.telemetry.ship_purchase_spend_raw}` raw）、快篩 `{sub.telemetry.quick_reject_skips}`、冷卻 `{sub.telemetry.idle_cooldown_skips}`",
                f"- **防扎堆遙測**：3+ 艘同往他港出航 `{total_crowded}/{total_dep}` 次（`{crowd_pct}%`），單次同港在途最高併發 `{max_other_dest}` 艘",
                (
                    f"- **L4A 同貨扎堆／工具與斬倉明細**：同港同貨 3+ 出航 `{sub.departures_3plus_same_good_en_route}/{total_dep}` 次"
                    f"（`{sub.same_good_clustering_3plus_pct}%`，同貨最高 `{sub.max_other_fleets_same_dest_good}` 艘）；"
                    f"Top-K 分流 `{sub.telemetry.top_k_dispersed_dispatches}` 趟、母港預防補糧 `{sub.telemetry.preventive_restock_dispatches}` 趟；"
                    f"斬倉貨量 `{sub.stop_loss_local_sold_qty:,.1f}`（現地：班輪 `{sub.liner_stop_loss_local_liquidations}` 次／`{sub.liner_stop_loss_local_sold_qty:,.1f}` 單位、機動 `{sub.roamer_stop_loss_local_liquidations}` 次／`{sub.roamer_stop_loss_local_sold_qty:,.1f}` 單位）＋ `{sub.stop_loss_relocation_qty:,.1f}`（跳港）；"
                    f"預期交易毛利 `{sub.expected_trade_profit_whole:,.0f}` 元 vs 實際交易毛利（賣−買−稅）`{gross_trade_profit_whole:+,.0f}` 元"
                ),
                (
                    f"- **L4A 牙行延遲情報網**（`enabled={sub.broker_intel_enabled}`）：期末全海圖外港均齡 `{sub.broker_avg_external_age_days:.2f}` 天 ／ 最舊 `{sub.broker_max_external_age_days:.2f}` 天；"
                    f"累計靠港同步 `{sub.broker_arrival_sync_count:,}` 次 ／ 出航同步 `{sub.broker_departure_sync_count:,}` 次 ／ 郵袋交寄 `{sub.broker_mailbag_deliveries:,}` 次"
                    f"（重點港：{focus_age_str}）"
                ),
                (
                    f"- **L4B 船體損耗與船塢維修**（`enabled={bool(sub.hull_repair_telemetry.get('enabled', False))}`）："
                    f"獨立船塢錢包吸金 `{float(sub.hull_repair_telemetry.get('dockyard_wallet_balance_whole', 0.0)):,.1f}` 元"
                    f"（佔水手薪 `{float(sub.hull_repair_telemetry.get('repair_cost_vs_crew_wage_pct', 0.0)):.1f}%`）、"
                    f"進塢 `{int(sub.hull_repair_telemetry.get('repair_fleet_events', 0)):,}` 隊／`{int(sub.hull_repair_telemetry.get('repair_ship_events', 0)):,}` 艘次"
                    f"（常規 `{int(sub.hull_repair_telemetry.get('routine_repair_events', 0)):,}`、紅線強制 `{int(sub.hull_repair_telemetry.get('mandatory_repair_events', 0)):,}`、"
                    f"周轉金不足暫緩 `{int(sub.hull_repair_telemetry.get('routine_repair_deferred_low_cash', 0)):,}`、"
                    f"掛帳急救 `{int(sub.hull_repair_telemetry.get('emergency_credit_repair_events', 0)):,}` 次／`{float(sub.hull_repair_telemetry.get('emergency_credit_total_whole', 0.0)):,.1f}` 元）、"
                    f"最低耐久 `{float(sub.hull_repair_telemetry.get('min_observed_hull_pct', 100.0)):.1f}%`／期末均耐久 `{float(sub.hull_repair_telemetry.get('final_avg_hull_pct', 100.0)):.1f}%`、"
                    f"黃燈降速 `{int(sub.hull_repair_telemetry.get('yellow_slowed_departures', 0)):,}` 趟、"
                    f"額外停塢 `{float(sub.hull_repair_telemetry.get('extra_repair_ship_days', 0.0)):,.1f}` 船日（`{float(sub.hull_repair_telemetry.get('extra_repair_ship_days_pct', 0.0)):.2f}%`）"
                ),
                (
                    f"- **L4B.2 淺港駁船與獨立會計**（`lighterage_enabled={bool(sub.harbor_lighterage_telemetry.get('enabled', False))}`）："
                    f"獨立駁船錢包吸金 `{float(sub.harbor_lighterage_telemetry.get('lighterage_wallet_balance_whole', 0.0)):,.1f}` 元、"
                    f"駁船 `{int(sub.harbor_lighterage_telemetry.get('lighterage_events', 0)):,}` 次、"
                    f"額外駁船 `{float(sub.harbor_lighterage_telemetry.get('extra_lighterage_ship_days', 0.0)):,.1f}` 船日（`{float(sub.harbor_lighterage_telemetry.get('extra_lighterage_ship_days_pct', 0.0)):.2f}%`）、"
                    f"會計引擎記憶體 `{float(sub.accounting_summary.get('accounting_engine_memory_mb', 0.0)):.4f}` MB"
                ),
                (
                    f"- **L4C 動態造船與建材閉環**（`enabled={bool(sub.shipbuilding_telemetry.get('enabled', False))}`）："
                    f"下單 `{int(sub.shipbuilding_telemetry.get('summary', {}).get('orders_placed_total', 0)):,}`／"
                    f"完工 `{int(sub.shipbuilding_telemetry.get('summary', {}).get('orders_completed_total', 0)):,}`／"
                    f"交船 `{int(sub.shipbuilding_telemetry.get('summary', {}).get('orders_claimed_total', 0)):,}` 單、"
                    f"造船貨物守恆誤差 `{sub.shipbuilding_goods_conservation_max_diff_raw}`／"
                    f"造船對帳誤差 `{sub.shipbuilding_cash_reconcile_diff_raw}`／"
                    f"違規造船交船 `{sub.illegal_shipbuilding_violation_count}`"
                ),
                f"- **各船型出航次數**：`{sub.dispatches_by_ship_type}`",
                "",
                "### F4 各政權累計貿易稅收",
                f"- `{sub.gov_tax_revenues_whole}`",
                (
                    f"- **{len(sub.city_reports)} 城城市金庫與分稅合計**：期末城庫合計 `{sum(c.final_city_wallet_whole for c in sub.city_reports):+,.1f}` 元"
                    f"（非負城市 `{sum(1 for c in sub.city_reports if c.final_city_wallet_whole >= 0)}/{len(sub.city_reports)}` 座），"
                    f"城市實得貿易稅合計 `{sum(c.city_tax_revenue_whole for c in sub.city_reports):,.1f}` 元"
                ),
                *(
                    [
                        (
                            f"- **四帳分離（CITY_LORD / CITY_TREASURY）摘要**：城主雙分部對帳 `{sub.accounting_summary.get('city_lord_division_reconcile_max_diff_raw', 0)}` raw、"
                            f"城主實業＋收租合計純利 `{float((sub.accounting_summary.get('city_lords_total') or {}).get('operating_net_profit', 0.0)):+,.1f}` 元、"
                            f"城市金庫地租收入 `{float((sub.accounting_summary.get('city_treasury_total') or {}).get('land_rent_income', 0.0)):,.1f}` 元"
                        )
                    ]
                    if sub.accounting_summary.get("city_lords_total") is not None
                    else []
                ),
                "",
                f"### {len(sub.city_reports)} 城期初期末人口與床位總覽表",
                "",
                "| 城市 | 期初人口 (貧/中/精/富) | 期末人口 (貧/中/精/富) | 淨變化 | 總床位 | 期末佔床率 |",
                "|---|---|---|---:|---:|---:|",
            ]
        )
        sum_pop_s = 0
        sum_pop_e = 0
        sum_beds = 0
        sum_s_cls = {"poor": 0, "middle": 0, "elite": 0, "rich": 0}
        sum_e_cls = {"poor": 0, "middle": 0, "elite": 0, "rich": 0}
        for c in sub.city_reports:
            ps = c.pops_start_by_class
            pe = c.pops_end_by_class
            sum_pop_s += c.pop_start
            sum_pop_e += c.pop_end
            sum_beds += c.total_beds
            for k in sum_s_cls:
                sum_s_cls[k] += ps[k]
                sum_e_cls[k] += pe[k]
            delta_p = c.pop_end - c.pop_start
            lines.append(
                f"| {c.name_zh_tw} ({c.city_id}) | "
                f"{c.pop_start} ({ps['poor']}/{ps['middle']}/{ps['elite']}/{ps['rich']}) | "
                f"{c.pop_end} ({pe['poor']}/{pe['middle']}/{pe['elite']}/{pe['rich']}) | "
                f"{delta_p:+d} | {c.total_beds} | {c.bed_occupancy_end_pct:.1f}% |"
            )
        tot_occ = (
            round((sum_pop_e * float(PERCENT_MULTIPLIER)) / sum_beds, PCT_ROUND_DIGITS)
            if sum_beds > 0
            else 0.0
        )
        lines.append(
            f"| **合計** | **{sum_pop_s}** ({sum_s_cls['poor']}/{sum_s_cls['middle']}/{sum_s_cls['elite']}/{sum_s_cls['rich']}) | "
            f"**{sum_pop_e}** ({sum_e_cls['poor']}/{sum_e_cls['middle']}/{sum_e_cls['elite']}/{sum_e_cls['rich']}) | "
            f"**{sum_pop_e - sum_pop_s:+d}** | **{sum_beds}** | **{tot_occ:.1f}%** |"
        )

        lines.extend(
            [
                "",
                f"### 全圖 {len(sub.good_summaries)} 種啟用貨物供需與加權均價表",
                "",
                "| 貨物 | 層級 | 佔艙 | 基準價 | 首日產/需 | 期均日產 | 期均日需 | 期均實耗 | 產需比 | 末日產/需 | 期內加權均價 | 末日均價 | 較基準價 |",
                "|---|---:|---:|---:|---|---:|---:|---:|---:|---|---:|---:|---:|",
            ]
        )
        for gs in sub.good_summaries:
            lines.append(
                f"| {gs.name_zh_tw} ({gs.good_id}) | {gs.tier} | {gs.cargo_space:.1f} | {gs.base_price:.2f} | "
                f"{gs.day1_supply:.1f}/{gs.day1_demand:.1f} | {gs.avg_daily_supply:.2f} | "
                f"{gs.avg_daily_demand:.2f} | {gs.avg_daily_consumption:.2f} | {gs.supply_demand_ratio:.2f}x | "
                f"{gs.final_supply:.1f}/{gs.final_demand:.1f} | {gs.weighted_avg_price:.2f} | "
                f"{gs.final_weighted_price:.2f} | {gs.price_vs_base_pct:+.1f}% |"
            )

        lines.extend(
            [
                "",
                f"### {len(sub.city_reports)} 城逐城健康體檢表",
                "",
                "| 城市 | 期初→期末人口（床位／佔床率） | 期末四階層（貧/中/精/富） | 期末滿意度（貧/中/精/富） | 缺米天／米燈號(0/1/2/3/4) | 缺鹽天／鹽燈號(0/1/2/3/4) | 期末城庫資金 | 城分貿易稅 |",
                "|---|---|---|---|---|---|---:|---:|",
            ]
        )
        for c in sub.city_reports:
            p_end = c.pops_end_by_class
            s_end = c.final_satisfactions
            r_b = c.rice_band_days
            s_b = c.salt_band_days
            lines.append(
                f"| {c.name_zh_tw} ({c.city_id}) | "
                f"{c.pop_start}→{c.pop_end} ({c.total_beds}床 / {c.bed_occupancy_end_pct}%) | "
                f"{p_end['poor']}/{p_end['middle']}/{p_end['elite']}/{p_end['rich']} | "
                f"{s_end['poor']:.0f}/{s_end['middle']:.0f}/{s_end['elite']:.0f}/{s_end['rich']:.0f} | "
                f"{c.rice_shortage_days}天 ({r_b[0]}/{r_b[1]}/{r_b[2]}/{r_b[3]}/{r_b[4]}) | "
                f"{c.salt_shortage_days}天 ({s_b[0]}/{s_b[1]}/{s_b[2]}/{s_b[3]}/{s_b[4]}) | "
                f"{c.final_city_wallet_whole:+,.1f} | {c.city_tax_revenue_whole:,.1f} |"
            )

        lines.extend(
            [
                "",
                f"### {len(sub.city_reports)} 城各消費品缺貨／未滿足天數統計",
                "",
                "| 城市 | 茶 | 糖 | 肉 | 酒 | 工具 | 布匹 | 瓷器 | 絲綢 | 漆器 | 香料 |",
                "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
            ]
        )
        for c in sub.city_reports:
            cs = c.consumer_shortage_days
            lines.append(
                f"| {c.name_zh_tw} | {cs['tea']} | {cs['sugar']} | {cs['meat']} | {cs['liquor']} | "
                f"{cs['tools']} | {cs['cloth']} | {cs['porcelain']} | {cs['silk']} | "
                f"{cs['lacquerware']} | {cs['spices']} |"
            )

        lines.extend(
            [
                "",
                "### 各船型滿載率與空船調度拆解表",
                "",
                "| 船型 | 名稱 | 船數 | 單船容量 | 總出航 | 帶貨出航 | 順路改載(7B→貨) | 7B空船(連環空船) | 全出航滿載% | 帶貨趟滿載% | 帶貨均載格數 |",
                "|---|---|---:|---:|---:|---:|---:|---|---:|---:|---:|",
            ]
        )
        for sts in sub.ship_type_load_summaries:
            lines.append(
                f"| {sts.ship_type_id} | {sts.name_zh_tw} | {sts.fleet_count} | {sts.cargo_capacity:.0f} | "
                f"{sts.total_departures} | {sts.trade_dispatches} | {sts.reposition_piggyback_dispatches} | "
                f"{sts.empty_reposition_dispatches}({sts.chained_empty_repositions}) | "
                f"{sts.avg_all_load_pct:.1f}% | {sts.avg_trade_load_pct:.1f}% | {sts.avg_trade_cargo_space:.1f} |"
            )

        lines.extend(
            [
                "",
                f"### {len(sub.trader_records)} 名散商（共 {report.total_fleets} 支船隊）盈虧、行為與扎堆遙測報表",
                "",
                "| 商人 | 歸屬 | 母港/起點 | 船型 | 開局/最低/期末資金 | 淨盈虧 | 出航(貨/空/順路/連空) | 買貨金額(數量) | 賣貨收入 | 貿易稅 | 水手薪 | 修船費 | 斬倉(地/港) | 滿載%(全/載) | 均載格 | 返母港 | 航行/停港/修塢/閒置天 | 扎堆3+(上限) |",
                "|---|---|---|---|---|---:|---|---:|---:|---:|---:|---:|---|---:|---:|---:|---|---|",
            ]
        )
        tot_init = 0.0
        tot_fin = 0.0
        tot_profit = 0.0
        tot_buy = 0.0
        tot_buy_qty = 0.0
        tot_sell = 0.0
        tot_tax = 0.0
        tot_wage = 0.0
        tot_repair = 0.0
        tot_trade_dep = 0
        tot_empty_dep = 0
        tot_sl_local = 0
        tot_sl_reloc = 0
        tot_home_arr = 0
        tot_sail_d = 0.0
        tot_stay_d = 0.0
        tot_repair_d = 0.0
        tot_idle_d = 0.0
        weighted_load_sum = 0.0
        weighted_trade_load_sum = 0.0
        weighted_trade_space_sum = 0.0
        min_bal_min = sub.trader_records[0].min_balance_whole if sub.trader_records else 0.0
        for tr in sub.trader_records:
            mode_str = "母港" if tr.bound_to_home_port else "自由"
            tot_init += tr.initial_cash_whole
            tot_fin += tr.final_balance_whole
            tot_profit += tr.net_profit_whole
            tot_buy += tr.goods_buy_spend_whole
            tot_buy_qty += tr.goods_bought_qty
            tot_sell += tr.goods_sell_revenue_whole
            tot_tax += tr.trade_tax_paid_whole
            tot_wage += tr.crew_wage_paid_whole
            tot_repair += tr.ship_repair_spend_whole
            tot_trade_dep += tr.trade_dispatches
            tot_empty_dep += tr.empty_reposition_dispatches
            tot_sl_local += tr.stop_loss_local_liquidations
            tot_sl_reloc += tr.stop_loss_relocation_dispatches
            tot_home_arr += tr.home_arrivals
            tot_sail_d += tr.sailing_days
            tot_stay_d += tr.port_stay_days
            tot_repair_d += tr.repair_extra_days
            tot_idle_d += tr.idle_days
            weighted_load_sum += tr.avg_load_ratio_pct * tr.total_departures
            weighted_trade_load_sum += tr.avg_trade_load_ratio_pct * tr.trade_dispatches
            weighted_trade_space_sum += tr.avg_trade_cargo_space * tr.trade_dispatches
            min_bal_min = min(min_bal_min, tr.min_balance_whole)
            lines.append(
                f"| {tr.trader_id} | {mode_str} | {tr.home_port_id} | {tr.ship_type_id} | "
                f"{tr.initial_cash_whole:,.0f}/{tr.min_balance_whole:,.0f}/{tr.final_balance_whole:,.0f} | "
                f"{tr.net_profit_whole:+,.1f} | {tr.total_departures}({tr.trade_dispatches}/{tr.empty_reposition_dispatches}/{tr.reposition_piggyback_dispatches}/{tr.chained_empty_repositions}) | "
                f"{tr.goods_buy_spend_whole:,.0f}({tr.goods_bought_qty:,.0f}) | {tr.goods_sell_revenue_whole:,.0f} | "
                f"{tr.trade_tax_paid_whole:,.0f} | {tr.crew_wage_paid_whole:,.0f} | {tr.ship_repair_spend_whole:,.0f} | "
                f"{tr.stop_loss_local_liquidations + tr.stop_loss_relocation_dispatches}"
                f"({tr.stop_loss_local_liquidations}/{tr.stop_loss_relocation_dispatches}) | "
                f"{tr.avg_load_ratio_pct:.1f}%/{tr.avg_trade_load_ratio_pct:.1f}% | {tr.avg_trade_cargo_space:.1f} | {tr.home_arrivals} | "
                f"{tr.sailing_days:.1f}/{tr.port_stay_days:.1f}/{tr.repair_extra_days:.1f}/{tr.idle_days:.1f} | "
                f"{tr.departures_with_3plus_en_route}({tr.max_other_fleets_same_dest}) |"
            )
        n_traders = len(sub.trader_records)
        n_fleets = sum(tr.fleet_count for tr in sub.trader_records)
        avg_load_all = (
            round(weighted_load_sum / total_dep, PCT_ROUND_DIGITS) if total_dep > 0 else 0.0
        )
        avg_trade_load_all = (
            round(weighted_trade_load_sum / tot_trade_dep, PCT_ROUND_DIGITS)
            if tot_trade_dep > 0
            else 0.0
        )
        avg_trade_space_all = (
            round(weighted_trade_space_sum / tot_trade_dep, PCT_ROUND_DIGITS)
            if tot_trade_dep > 0
            else 0.0
        )
        avg_sail_d = round(tot_sail_d / n_fleets, PCT_ROUND_DIGITS) if n_fleets > 0 else 0.0
        avg_stay_d = round(tot_stay_d / n_fleets, PCT_ROUND_DIGITS) if n_fleets > 0 else 0.0
        avg_repair_d = round(tot_repair_d / n_fleets, PCT_ROUND_DIGITS) if n_fleets > 0 else 0.0
        avg_idle_d = round(tot_idle_d / n_fleets, PCT_ROUND_DIGITS) if n_fleets > 0 else 0.0
        lines.append(
            f"| **合計／平均** | **{n_traders}商/{n_fleets}隊** | **{len(sub.city_reports)}港** | — | "
            f"**{tot_init:,.0f}/{min_bal_min:,.0f}/{tot_fin:,.0f}** | "
            f"**{tot_profit:+,.1f}** | **{total_dep}({tot_trade_dep}/{tot_empty_dep}/{tot_piggyback}/{tot_chained_empty})** | "
            f"**{tot_buy:,.0f}({tot_buy_qty:,.0f})** | **{tot_sell:,.0f}** | "
            f"**{tot_tax:,.0f}** | **{tot_wage:,.0f}** | **{tot_repair:,.0f}** | "
            f"**{tot_sl_local + tot_sl_reloc}({tot_sl_local}/{tot_sl_reloc})** | "
            f"**{avg_load_all:.1f}%/{avg_trade_load_all:.1f}%** | **{avg_trade_space_all:.1f}** | **{tot_home_arr}** | "
            f"**均{avg_sail_d:.1f}/{avg_stay_d:.1f}/{avg_repair_d:.1f}/{avg_idle_d:.1f}** | "
            f"**{total_crowded}({max_other_dest})** |"
        )
        lines.append(
            f"- **對帳驗證**：全體 {n_traders} 位商人（{n_fleets} 支船隊）「賣貨收入 − 買貨成本 − 貿易稅 − 水手薪資 − 修船支出 − 駁船支出 vs 現金淨變動」最大誤差＝`{sub.max_trader_pnl_diff_raw}` raw；修船支出 vs 獨立船塢錢包誤差＝`{sub.ship_repair_dockyard_wallet_diff_raw}` raw；駁船支出 vs 獨立駁船錢包誤差＝`{sub.lighterage_fee_reconcile_diff_raw}` raw；全體船隊「航行＋強制停港＋額外停塢修船＋額外駁船＋閒置 tick vs 總 tick」不符船數＝`{sub.fleet_time_mismatch_count}`。"
        )

        if sub.archetype_summaries:
            lines.extend(["", "### 商號流派生態摘要", "", "| 流派 | 商人數 | 新增船數 | 修船支出(元) | 駁船支出(元) | 合計淨利(元) | 均淨利(元) | 最弱期末現金(元) | 班輪貿易/機動貿易 | 班輪7A/機動7A(次) |", "|---|---:|---:|---:|---:|---:|---:|---:|---|---|"])
            for arch_k, a_info in sorted(sub.archetype_summaries.items()):
                lines.append(
                    f"| {arch_k} | {a_info['count']} | {a_info.get('ships_added', 0)} | {a_info.get('ship_repair_spend_whole', 0.0):,.1f} | {a_info.get('harbor_lighterage_spend_whole', 0.0):,.1f} | {a_info['total_net_profit_whole']:+,.1f} | "
                    f"{a_info['avg_net_profit_whole']:+,.1f} | {a_info['weakest_final_balance_whole']:,.1f} | "
                    f"{a_info['liner_trade_dispatches']} / {a_info['roamer_trade_dispatches']} | "
                    f"{a_info.get('liner_stop_loss_local_liquidations', 0)} / {a_info.get('roamer_stop_loss_local_liquidations', 0)} |"
                )

        if sub.phase_timings_seconds:
            tot_sec = sum(sub.phase_timings_seconds.values())
            lines.extend(
                [
                    "",
                    f"### CPU 分階段耗時明細（總模擬時間 `{sub.elapsed_seconds}` 秒，均值 `{sub.ms_per_day}` ms/天）",
                    "",
                    "| 階段鍵 | 耗時(秒) | 日均(ms/天) | 佔比 |",
                    "|---|---:|---:|---:|",
                ]
            )
            for pk, sec in sorted(
                sub.phase_timings_seconds.items(), key=lambda kv: kv[1], reverse=True
            )[:12]:
                pct = (
                    round((sec * float(PERCENT_MULTIPLIER)) / tot_sec, PCT_ROUND_DIGITS)
                    if tot_sec > 0.0
                    else 0.0
                )
                ms_d = sub.phase_timings_ms_per_day.get(pk, 0.0)
                lines.append(f"| `{pk}` | {sec:.3f} | {ms_d:.3f} | {pct:.1f}% |")

        lines.extend(["", "### 本模式體檢自動發現問題清單", ""])
        for item in sub.diagnostic_findings:
            lines.append(f"- {item}")

    lines.append("")
    return "\n".join(lines)


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="執行《白銀世紀》L3A-5 真實世界體檢模擬")
    parser.add_argument("--data-dir", type=Path, default=Path(DEFAULT_DATA_DIR))
    parser.add_argument("--days", type=int, default=DEFAULT_SIMULATION_DAYS)
    parser.add_argument("--seed", type=int, default=None)
    parser.add_argument("--output-json", type=Path, default=None)
    parser.add_argument("--output-md", type=Path, default=None)
    parser.add_argument("--actions-run-url", type=str, default=None)
    return parser


def main() -> int:
    args = _build_arg_parser().parse_args()
    report = run_l3a_baseline(
        data_dir=args.data_dir,
        days=args.days,
        seed_override=args.seed,
        actions_run_url=args.actions_run_url,
    )
    md_text = format_markdown_report(report)
    if args.output_md is not None:
        args.output_md.write_text(md_text, encoding="utf-8")
    if args.output_json is not None:
        payload: dict[str, Any] = asdict(report)
        args.output_json.write_text(
            json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
    print(md_text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
