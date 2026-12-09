"""《白銀世紀》L3A-2 真實世界資料檔 360 天裸跑體檢腳本。

特色：
- 100% 由 `data/` 通用 JSON 資料檔組裝世界（`load_world_data` + `build_world_from_data`），
  不寫死任何貨價、地圖、船型或配方。
- 執行「模式 A：診斷模式（開啟透支量測最低谷本金）」與「模式 B：實盤模式（關閉透支以推薦本金起步）」。
- 全程驗證每日金錢守恆誤差＝0、全帳重播誤差＝0、全世界貨物守恆誤差＝0，以及水手編制零流失閘口。
"""

from __future__ import annotations

import argparse
import json
import resource
import time
from dataclasses import asdict, dataclass
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim import (
    BuiltWorld,
    FleetRegistry,
    PriceBand,
    ResidentClass,
    TraderAIConfig,
    TraderAITelemetry,
    WorldDataBundle,
    build_world_from_data,
    compute_min_production_costs,
    load_world_data,
)

# 預設執行設定與報告門檻常數（集中定義，不寫死於邏輯中）
DEFAULT_DATA_DIR = "data"
DEFAULT_SIMULATION_DAYS = 360
PERCENT_MULTIPLIER = 100
BYTES_PER_KIB = 1024
REPORT_MAJORITY_BAND01_RATIO = Fraction(1, 2)
REPORT_CONSUMER_BOTTLENECK_RATIO = Fraction(1, 2)
REPORT_LOW_CASH_RESERVE_RATIO = Fraction(1, 10)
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
    passed: bool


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


@dataclass(frozen=True)
class TraderHealthRecord:
    trader_id: str
    home_port_id: str
    ship_type_id: str
    standard_crew: int
    initial_cash_whole: float
    min_balance_whole: float
    final_balance_whole: float


@dataclass(frozen=True)
class L3ASubRunReport:
    mode_label: str
    trader_allow_negative_buy: bool
    initial_trader_cash_whole: int
    days: int
    total_ticks: int
    elapsed_seconds: float
    ms_per_tick: float
    peak_memory_mb: float
    max_money_imbalance_raw: int
    full_replay_money_imbalance_raw: int
    max_goods_imbalance_raw: int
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
    gov_tax_revenues_whole: dict[str, float]
    city_reports: tuple[CityHealthReport, ...]
    trader_records: tuple[TraderHealthRecord, ...]
    diagnostic_findings: tuple[str, ...]


@dataclass(frozen=True)
class L3ABaselineReport:
    data_dir: str
    days: int
    total_cities: int
    total_waypoints: int
    total_governments: int
    total_fleets: int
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
    count = 0
    for fl in reg.list_fleets():
        for gid in fl.cargo_hold.list_active_goods():
            age = fl.cargo_hold.lot_age_of(gid)
            if age is not None and (
                age.hops_held > ai_cfg.max_cargo_hops
                or (current_tick - age.first_loaded_tick)
                >= (ai_cfg.max_cargo_hold_ticks + ticks_per_day)
            ):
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
    records: list[B2CostCheckRecord] = []
    for g in bundle.goods:
        floor = g.resolved_floor(rules.default_floor_ratio_of_base)
        ceiling = g.resolved_ceiling(rules.default_ceiling_ratio_of_base)
        cost = min_costs[g.good_id]
        passed = 0 <= floor < cost < g.base_price < ceiling
        records.append(
            B2CostCheckRecord(
                good_id=g.good_id,
                name_zh_tw=g.name_zh_tw,
                tier=g.tier,
                active_in_simulation=g.active_in_simulation,
                price_floor=round(float(floor), 4),
                min_unit_cost=round(float(cost), 4),
                base_price=round(float(g.base_price), 4),
                price_ceiling=round(float(ceiling), 4),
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
    return (values[mid - 1] + values[mid]) / 2.0


def _run_subrun(
    bundle: WorldDataBundle,
    *,
    days: int,
    trader_allow_negative_buy: bool,
    initial_trader_cash_whole: int,
) -> L3ASubRunReport:
    t0 = time.perf_counter()
    built: BuiltWorld = build_world_from_data(
        bundle,
        trader_allow_negative_buy_override=trader_allow_negative_buy,
        initial_trader_cash_override=Fraction(initial_trader_cash_whole, 1),
    )
    world = built.world
    ledger = built.ledger
    rules = bundle.rules

    initial_crews = world.fleet_registry.snapshot_ship_crews()
    initial_total_crew = sum(initial_crews.values())

    city_data_map = bundle.cities_by_id()
    city_ids = world.list_city_ids()

    pops_start: dict[str, dict[str, int]] = {}
    beds_by_city: dict[str, int] = {}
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
        beds_by_city[cid] = sum(hb.beds for hb in city_data_map[cid].housing_buildings)

    fleet_ship_type: dict[str, str] = {}
    for fl in world.fleet_registry.list_fleets():
        fleet_ship_type[fl.fleet_id] = fl.ships[0].ship_type.ship_type_id
    dispatches_by_ship_type: dict[str, int] = {
        st.ship_type_id: 0 for st in bundle.ship_types
    }

    max_money_imb = 0
    max_goods_imb = 0

    for _ in range(days):
        day_rep = world.advance_day()
        for t_rep in day_rep.tick_reports:
            for fid in t_rep.departed_fleet_ids:
                stid = fleet_ship_type[fid]
                dispatches_by_ship_type[stid] = (
                    dispatches_by_ship_type.get(stid, 0) + 1
                )

        max_money_imb = max(
            max_money_imb, abs(day_rep.settlement.money_conservation.imbalance.raw)
        )
        for grec in day_rep.settlement.global_goods_conservation.records:
            max_goods_imb = max(max_goods_imb, abs(grec.imbalance.raw))

        for cid, crep in day_rep.settlement.city_reports:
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

    elapsed = time.perf_counter() - t0
    total_ticks = days * rules.ticks_per_day
    ms_per_tick = (elapsed * 1000.0) / total_ticks if total_ticks > 0 else 0.0
    rss_kb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    peak_mb = rss_kb / float(BYTES_PER_KIB)

    full_replay = ledger.verify_conservation(full_replay=True)

    final_crews = world.fleet_registry.snapshot_ship_crews()
    final_total_crew = sum(final_crews.values())
    all_ship_ids = set(initial_crews.keys()) | set(final_crews.keys())
    crew_mismatch_count = sum(
        1 for sid in all_ship_ids if initial_crews.get(sid) != final_crews.get(sid)
    )

    zombie_count = _count_zombie_fleets(
        world.fleet_registry,
        built.trader_ai_config,
        current_tick=world.current_tick,
        ticks_per_day=rules.ticks_per_day,
    )

    trader_records: list[TraderHealthRecord] = []
    worst_trough_raw = 0
    first_trough = True
    final_wholes: list[float] = []
    m_scale = rules.money_scale

    for tr in bundle.world_map.traders:
        acct = built.trader_accounts[tr.trader_id]
        min_raw = ledger.min_balance_of(acct).raw
        fin_raw = ledger.balance_of(acct).raw
        if first_trough or min_raw < worst_trough_raw:
            worst_trough_raw = min_raw
            first_trough = False
        fin_whole = round(fin_raw / m_scale, 2)
        final_wholes.append(fin_whole)
        fl0 = tr.fleets[0]
        sh0 = fl0.ships[0]
        ship_spec = built.ship_types[sh0.ship_type_id]
        trader_records.append(
            TraderHealthRecord(
                trader_id=tr.trader_id,
                home_port_id=fl0.home_port_id,
                ship_type_id=sh0.ship_type_id,
                standard_crew=ship_spec.standard_crew,
                initial_cash_whole=float(initial_trader_cash_whole),
                min_balance_whole=round(min_raw / m_scale, 2),
                final_balance_whole=fin_whole,
            )
        )

    sorted_finals = sorted(final_wholes)
    recommended_whole = _compute_recommended_capital_whole(worst_trough_raw, bundle)

    gov_taxes = {
        gid: round(ledger.balance_of(acct).raw / m_scale, 2)
        for gid, acct in sorted(built.gov_accounts.items())
    }

    city_reports: list[CityHealthReport] = []
    for cid in city_ids:
        sim = world.get_city(cid)
        c_data = city_data_map[cid]
        pops_end_cls = {cls.value: cnt for cls, cnt in sim.populations.items()}
        pop_s = sum(pops_start[cid].values())
        pop_e = sum(pops_end_cls.values())
        beds = beds_by_city[cid]
        occ_pct = round((pop_e * PERCENT_MULTIPLIER) / beds, 1) if beds > 0 else 0.0
        sats = {
            cls.value: round(float(val), 2) for cls, val in sim.satisfactions.items()
        }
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
            )
        )

    findings = _summarize_findings(
        days=days,
        city_reports=city_reports,
        trader_records=trader_records,
        trader_allow_negative_buy=trader_allow_negative_buy,
        initial_trader_cash_whole=initial_trader_cash_whole,
    )

    return L3ASubRunReport(
        mode_label=(
            "模式 A：診斷模式（開啟散商透支量測本金最低谷）"
            if trader_allow_negative_buy
            else "模式 B：實盤模式（F6 關閉透支＋依推薦本金起步）"
        ),
        trader_allow_negative_buy=trader_allow_negative_buy,
        initial_trader_cash_whole=initial_trader_cash_whole,
        days=days,
        total_ticks=total_ticks,
        elapsed_seconds=round(elapsed, 3),
        ms_per_tick=round(ms_per_tick, 3),
        peak_memory_mb=round(peak_mb, 2),
        max_money_imbalance_raw=max_money_imb,
        full_replay_money_imbalance_raw=full_replay.imbalance.raw,
        max_goods_imbalance_raw=max_goods_imb,
        initial_total_crew=initial_total_crew,
        final_total_crew=final_total_crew,
        total_crew_delta=final_total_crew - initial_total_crew,
        crew_mismatch_count=crew_mismatch_count,
        zombie_fleet_count=zombie_count,
        worst_trough_whole=round(worst_trough_raw / m_scale, 2),
        recommended_startup_capital_whole=recommended_whole,
        min_trader_final_whole=sorted_finals[0] if sorted_finals else 0.0,
        median_trader_final_whole=_median_sorted(sorted_finals),
        max_trader_final_whole=sorted_finals[-1] if sorted_finals else 0.0,
        telemetry=built.trader_ai.telemetry,
        dispatches_by_ship_type=dispatches_by_ship_type,
        gov_tax_revenues_whole=gov_taxes,
        city_reports=tuple(city_reports),
        trader_records=tuple(trader_records),
        diagnostic_findings=tuple(findings),
    )


def _summarize_findings(
    *,
    days: int,
    city_reports: list[CityHealthReport],
    trader_records: list[TraderHealthRecord],
    trader_allow_negative_buy: bool,
    initial_trader_cash_whole: int,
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

    if not trader_allow_negative_buy:
        loss_traders = [
            f"{t.trader_id}({t.final_balance_whole})"
            for t in trader_records
            if t.final_balance_whole < initial_trader_cash_whole
        ]
        if loss_traders:
            findings.append(f"期末資金低於開局本金之散商：{', '.join(loss_traders)}")
        low_cash = [
            f"{t.trader_id}(最低{t.min_balance_whole})"
            for t in trader_records
            if t.min_balance_whole
            < float(Fraction(initial_trader_cash_whole, 1) * REPORT_LOW_CASH_RESERVE_RATIO)
        ]
        if low_cash:
            findings.append(f"營運期間最低資金低於開局 10% 之散商：{', '.join(low_cash)}")

    return findings


def run_l3a_baseline(
    *,
    data_dir: Path,
    days: int = DEFAULT_SIMULATION_DAYS,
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
    )
    funded = _run_subrun(
        bundle,
        days=days,
        trader_allow_negative_buy=False,
        initial_trader_cash_whole=diag.recommended_startup_capital_whole,
    )

    waypoints = sum(1 for n in bundle.world_map.nodes if n.node_type.value == "waypoint")
    total_fleets = sum(len(t.fleets) for t in bundle.world_map.traders)
    return L3ABaselineReport(
        data_dir=str(data_dir),
        days=days,
        total_cities=len(bundle.world_map.cities),
        total_waypoints=waypoints,
        total_governments=len(bundle.world_map.governments),
        total_fleets=total_fleets,
        total_standard_crew=diag.initial_total_crew,
        b2_checks=b2_checks,
        diagnostic_subrun=diag,
        funded_subrun=funded,
        actions_run_url=actions_run_url,
    )


def format_markdown_report(report: L3ABaselineReport) -> str:
    """輸出繁體中文 Markdown 格式之 L3A-2 初版裸跑體檢報告。"""
    lines: list[str] = [
        f"# 《白銀世紀》L3A-2 真實世界初版（{report.days} 天）裸跑體檢報告",
        "",
        f"- **資料來源**：`{report.data_dir}/`（16 座港口、{report.total_waypoints} 個海上要衝、{report.total_governments} 個政權、{report.total_fleets} 支散商船隊、合計 {report.total_standard_crew} 名標準水手）",
        f"- **模擬天數**：`{report.days}` 天（`{report.days * 24}` 小時）",
    ]
    if report.actions_run_url:
        lines.append(f"- **GitHub 雲端自動化執行紀錄**：{report.actions_run_url}")
    lines.extend(["", "---", "", "## 一、B2 全 20 種貨物地板價防刷錢靜態檢查", ""])
    lines.append("| 貨物 | 名稱 | 層級 | L3 啟用 | 地板價 | 最低理論成本 | 基準價 | 天花板價 | 通過 |")
    lines.append("|---|---|---:|:---:|---:|---:|---:|---:|:---:|")
    for chk in report.b2_checks:
        active_str = "啟用" if chk.active_in_simulation else "預留"
        pass_str = "通過" if chk.passed else "**失敗**"
        lines.append(
            f"| {chk.good_id} | {chk.name_zh_tw} | {chk.tier} | {active_str} | "
            f"{chk.price_floor:.2f} | {chk.min_unit_cost:.3f} | {chk.base_price:.2f} | "
            f"{chk.price_ceiling:.2f} | {pass_str} |"
        )

    for idx, sub in enumerate((report.diagnostic_subrun, report.funded_subrun), start=1):
        sec_num = "二" if idx == 1 else "三"
        lines.extend(
            [
                "",
                "---",
                "",
                f"## {sec_num}、{sub.mode_label}",
                "",
                f"- **開局每商本金／透支開關**：`{sub.initial_trader_cash_whole:,}` 元，`trader_allow_negative_buy={sub.trader_allow_negative_buy}`",
                f"- **效能指標**：耗時 `{sub.elapsed_seconds}` 秒（平均 `{sub.ms_per_tick}` ms/tick），尖峰記憶體 `{sub.peak_memory_mb}` MB",
                f"- **守恆誤差檢核**：每日金錢誤差 `{sub.max_money_imbalance_raw}`／全帳重播誤差 `{sub.full_replay_money_imbalance_raw}`／全世界貨物誤差 `{sub.max_goods_imbalance_raw}`",
                f"- **水手編制閘口檢核**：開局 `{sub.initial_total_crew}` 人 → 期末 `{sub.final_total_crew}` 人（總差 `{sub.total_crew_delta}`、逐船不符數 `{sub.crew_mismatch_count}`）",
                f"- **僵屍卡死船數**：`{sub.zombie_fleet_count}` 支",
                f"- **散商最低谷／推薦起步本金／期末資金分布**：最低谷 `{sub.worst_trough_whole:,.2f}` 元 → 推薦本金 `>= {sub.recommended_startup_capital_whole:,}` 元；期末最低 `{sub.min_trader_final_whole:,.2f}` ／ 中位 `{sub.median_trader_final_whole:,.2f}` ／ 最高 `{sub.max_trader_final_whole:,.2f}` 元",
                f"- **散商遙測**：評估 `{sub.telemetry.decision_evaluations}`、出航 `{sub.telemetry.trade_dispatches}`、7B 空船 `{sub.telemetry.reposition_dispatches}`、7A 就地斬倉 `{sub.telemetry.stop_loss_local_liquidations}`、7A 跨港斬倉 `{sub.telemetry.stop_loss_relocation_dispatches}`、快篩 `{sub.telemetry.quick_reject_skips}`、冷卻 `{sub.telemetry.idle_cooldown_skips}`",
                f"- **各船型出航次數**：`{sub.dispatches_by_ship_type}`",
                "",
                "### F4 各政權累計貿易稅收",
                f"- `{sub.gov_tax_revenues_whole}`",
                "",
                "### 16 城逐城健康體檢表",
                "",
                "| 城市 | 期初→期末人口（床位／佔床率） | 期末四階層（貧/中/精/富） | 期末滿意度（貧/中/精/富） | 缺米天／米燈號(0/1/2/3/4) | 缺鹽天／鹽燈號(0/1/2/3/4) |",
                "|---|---|---|---|---|---|",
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
                f"{c.salt_shortage_days}天 ({s_b[0]}/{s_b[1]}/{s_b[2]}/{s_b[3]}/{s_b[4]}) |"
            )

        lines.extend(
            [
                "",
                "### 16 城各消費品缺貨／未滿足天數統計",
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

        lines.extend(["", "### 本模式體檢自動發現問題清單", ""])
        for item in sub.diagnostic_findings:
            lines.append(f"- {item}")

    lines.append("")
    return "\n".join(lines)


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="執行《白銀世紀》L3A-2 真實世界體檢模擬")
    parser.add_argument("--data-dir", type=Path, default=Path(DEFAULT_DATA_DIR))
    parser.add_argument("--days", type=int, default=DEFAULT_SIMULATION_DAYS)
    parser.add_argument("--output-json", type=Path, default=None)
    parser.add_argument("--output-md", type=Path, default=None)
    parser.add_argument("--actions-run-url", type=str, default=None)
    return parser


def main() -> int:
    args = _build_arg_parser().parse_args()
    report = run_l3a_baseline(
        data_dir=args.data_dir,
        days=args.days,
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
