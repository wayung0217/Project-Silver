"""Godot 移植專項 M4C 批次一黃金檔產生器：獨立 O(1) 會計損益與財務對帳引擎（accounting.py）。

以冷凍版 Python silver_sim.accounting.AccountingEngine 為標準答案（Oracle），
產出 godot/tests/golden/m4c_accounting.json（緊湊 JSON，零浮點）：
1. pure_format_cases：純整數金額與百分比格式化邊界驗證（0、負數、半進位、大數與空值）
2. events_and_fleet_reorg：16+2 全事件出口、四帳 CITY_TREASURY 100% 貿易稅、拆併歸檔 vs 原地加船不歸零、
   record_crew_wages、record_daily_fleet_capital 與三大對帳 0 誤差驗算＋精確財務摘要
3. shipbuilding_p_c_r_l_and_errors：開工前退單雙邊沖銷（現役與已歸檔船隊桶）、軍械外包、完工分帳、
   CapEx 重歸屬，以及不合法退單／未知事件攔截
4. settlement_groups_and_large_transfer_val：真實 run_daily_settlement 四帳地租＋三級工坊＋三圈住宅，
   快速摘要路徑 vs workshop_records 回退路徑完全等價，以及 >2^63 大數內部轉移計價防溢位壓測
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction
import json
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import aid
from scripts.godot_golden_m3a_hull_repair import acct_row
from scripts.godot_golden_m3b_fleet import ship_type_json
from scripts.godot_golden_m4b_planner import _good_profile, bf_pair
from silver_sim.accounting import (
    DEFAULT_DAYS_PER_YEAR,
    HOUSING_ZONE_ORDER,
    LINER_MANDATE_ROLES,
    PERCENT_MULTIPLIER,
    ROAMER_MANDATE_ROLE,
    TOP_BOTTOM_RANK_LIMIT,
    VALID_WORKSHOP_TIERS,
    AccountingEngine,
    PnLBucket,
    WorkshopGroupPnLBucket,
    _HousingZoneStats,
    _WorkshopTierStats,
)
from silver_sim.construction import ConstructionKind, HousingZoneRing
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    DraftClass,
    FleetRegistry,
    Ship,
    ShipRole,
    ShipTypeSpec,
    fleet_buy_from_market,
    fleet_sell_to_market,
)
from silver_sim.harbor_lighterage import (
    HarborDepth,
    HarborLighterageConfig,
    HarborLighterageManager,
    PortHarborSpec,
)
from silver_sim.hull_repair import HullRepairConfig, HullRepairManager, PortShipyard
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType
from silver_sim.settlement import (
    DailyLandRentChargeSpec,
    HousingOccupancySpec,
    ResidentClass,
    SettlementReport,
    WorkshopSettlementSpec,
    run_daily_settlement,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world import CrewWagePaymentRecord

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4c_accounting.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
MONEY_SCALE = 100
QTY_SCALE = 1000
HALF_DIV = 2
TEN_INT = 10


def _fmt_bf_decimal(f: Fraction | None, decimals: int = 2) -> str:
    if f is None:
        return "-"
    dec = max(0, decimals)
    neg = f < 0
    num_abs = abs(f.numerator)
    den = f.denominator
    scaled = num_abs * (TEN_INT**dec)
    q, r = divmod(scaled, den)
    if r * HALF_DIV >= den:
        q += 1
    if q == 0:
        neg = False
    digits = str(q)
    prefix = "-" if neg else ""
    if dec == 0:
        return prefix + digits
    if len(digits) <= dec:
        digits = "0" * (dec - len(digits) + 1) + digits
    pos = len(digits) - dec
    return f"{prefix}{digits[:pos]}.{digits[pos:]}"


def _fmt_money_raw(raw: int, money_scale: int, decimals: int = 2) -> str:
    return _fmt_bf_decimal(Fraction(raw, money_scale), decimals)


def _fmt_bf_pct(f: Fraction | None, decimals: int = 2) -> str:
    if f is None:
        return "-"
    return _fmt_bf_decimal(f * PERCENT_MULTIPLIER, decimals) + "%"


def _acct_key(a: AccountId) -> str:
    return f"{a.account_type.value}:{a.entity_id}"


def _bucket_exact_to_json(
    b: PnLBucket, money_scale: int, *, include_extended: bool = False
) -> dict[str, Any]:
    gm = b.gross_margin_ratio()
    nm = b.operating_net_margin_ratio()
    payload: dict[str, Any] = {
        "total_revenue_raw": b.total_revenue_raw,
        "sales_revenue_raw": b.sales_revenue_raw,
        "repair_income_raw": b.repair_income_raw,
        "shipbuilding_income_raw": b.shipbuilding_income_raw,
        "lighterage_income_raw": b.lighterage_income_raw,
        "rent_income_raw": b.rent_income_raw,
        "city_tax_income_raw": b.city_tax_income_raw,
        "gov_tax_income_raw": b.gov_tax_income_raw,
        "cogs_raw": b.cogs_raw,
        "gross_profit_raw": b.gross_profit_raw,
        "gross_margin_pct_pair": bf_pair(gm * PERCENT_MULTIPLIER) if gm is not None else None,
        "total_opex_raw": b.total_opex_raw,
        "trade_tax_raw": b.trade_tax_raw,
        "crew_wages_raw": b.crew_wages_raw,
        "ship_repair_raw": b.ship_repair_raw,
        "lighterage_fee_raw": b.lighterage_fee_raw,
        "workshop_wages_raw": b.workshop_wages_raw,
        "land_rent_raw": b.land_rent_raw,
        "operating_net_profit_raw": b.operating_net_profit_raw,
        "operating_net_margin_pct_pair": bf_pair(nm * PERCENT_MULTIPLIER) if nm is not None else None,
        "total_capex_raw": b.total_capex_raw,
        "capex_ship_purchase_raw": b.capex_ship_purchase_raw,
        "capex_construction_cash_raw": b.capex_construction_cash_raw,
        "capex_construction_materials_raw": b.capex_construction_materials_raw,
        "non_operating_net_raw": b.non_operating_net_raw,
        "non_operating_expense_raw": b.non_operating_expense_raw,
        "total_revenue_text": _fmt_money_raw(b.total_revenue_raw, money_scale),
        "cogs_text": _fmt_money_raw(b.cogs_raw, money_scale),
        "gross_profit_text": _fmt_money_raw(b.gross_profit_raw, money_scale),
        "total_opex_text": _fmt_money_raw(b.total_opex_raw, money_scale),
        "operating_net_profit_text": _fmt_money_raw(b.operating_net_profit_raw, money_scale),
        "total_capex_text": _fmt_money_raw(b.total_capex_raw, money_scale),
        "gross_margin_pct_text": _fmt_bf_pct(gm),
        "operating_net_margin_pct_text": _fmt_bf_pct(nm),
    }
    if (
        include_extended
        or b.land_rent_income_raw != 0
        or b.capex_housing_raw != 0
        or b.capex_workshop_raw != 0
    ):
        payload["land_rent_income_raw"] = b.land_rent_income_raw
        payload["capex_housing_raw"] = b.capex_housing_raw
        payload["capex_workshop_raw"] = b.capex_workshop_raw
        payload["land_rent_income_text"] = _fmt_money_raw(b.land_rent_income_raw, money_scale)
        payload["land_rent_text"] = _fmt_money_raw(b.land_rent_raw, money_scale)
        payload["rent_income_text"] = _fmt_money_raw(b.rent_income_raw, money_scale)
        payload["city_tax_income_text"] = _fmt_money_raw(b.city_tax_income_raw, money_scale)
        payload["capex_housing_text"] = _fmt_money_raw(b.capex_housing_raw, money_scale)
        payload["capex_workshop_text"] = _fmt_money_raw(b.capex_workshop_raw, money_scale)
    if (
        include_extended
        or b.capex_property_acquisition_raw != 0
        or b.property_disposal_income_raw != 0
    ):
        payload["capex_property_acquisition_raw"] = b.capex_property_acquisition_raw
        payload["property_disposal_income_raw"] = b.property_disposal_income_raw
    if include_extended or b.governor_dividend_income_raw != 0:
        payload["governor_dividend_income_raw"] = b.governor_dividend_income_raw
    return payload


def _ws_group_exact_to_json(
    gb: WorkshopGroupPnLBucket, money_scale: int, qty_scale: int
) -> dict[str, Any]:
    gm = gb.gross_margin_ratio()
    nm = gb.net_margin_ratio()
    payload: dict[str, Any] = {
        "owner": _acct_key(gb.owner_account),
        "owner_account": acct_row(gb.owner_account),
        "city_id": gb.city_id,
        "recipe_id": gb.recipe_id,
        "output_good_id": gb.output_good_id,
        "internal_output_value_raw": gb.internal_output_value_raw,
        "internal_input_cost_raw": gb.internal_input_cost_raw,
        "gross_profit_raw": gb.gross_profit_raw,
        "wages_paid_raw": gb.wages_paid_raw,
        "net_profit_raw": gb.net_profit_raw,
        "output_qty_raw": gb.output_qty_raw,
        "workshop_days": gb.workshop_days,
        "producing_days": gb.producing_days,
        "locked_worker_days": gb.locked_worker_days,
        "max_worker_days": gb.max_worker_days,
        "gross_margin_pct_pair": bf_pair(gm * PERCENT_MULTIPLIER) if gm is not None else None,
        "net_margin_pct_pair": bf_pair(nm * PERCENT_MULTIPLIER) if nm is not None else None,
        "internal_output_value_text": _fmt_money_raw(gb.internal_output_value_raw, money_scale),
        "internal_input_cost_text": _fmt_money_raw(gb.internal_input_cost_raw, money_scale),
        "gross_profit_text": _fmt_money_raw(gb.gross_profit_raw, money_scale),
        "wages_paid_text": _fmt_money_raw(gb.wages_paid_raw, money_scale),
        "net_profit_text": _fmt_money_raw(gb.net_profit_raw, money_scale),
        "output_qty_text": _fmt_money_raw(gb.output_qty_raw, qty_scale),
    }
    if gb.land_rent_raw > 0:
        payload["land_rent_raw"] = gb.land_rent_raw
        payload["land_rent_text"] = _fmt_money_raw(gb.land_rent_raw, money_scale)
    return payload


def _median_frac(vals: list[Fraction]) -> Fraction:
    n = len(vals)
    mid = n // HALF_DIV
    if n % HALF_DIV == 1:
        return vals[mid]
    return (vals[mid - 1] + vals[mid]) / HALF_DIV


def _quantile_exact(vals: list[Fraction]) -> dict[str, Any]:
    if not vals:
        return {"median_pair": None, "min_pair": None, "max_pair": None}
    sv = sorted(vals)
    return {
        "median_pair": bf_pair(_median_frac(sv)),
        "min_pair": bf_pair(sv[0]),
        "max_pair": bf_pair(sv[-1]),
    }


def _export_exact_summary_oracle(
    engine: AccountingEngine,
    world: Any,
    *,
    trader_archetypes: dict[str, str] | None = None,
    ship_type_names: dict[str, str] | None = None,
    fleet_mandate_roles: dict[str, str] | None = None,
) -> dict[str, Any]:
    """對 AccountingEngine 計算零浮點精確摘要（與 export_exact_summary 一一對應）。"""
    m_scale = engine.money_scale
    q_scale = engine.qty_scale
    cash_recon = engine.verify_cash_reconciliation(world)
    fleet_recon = engine.verify_fleet_to_owner_reconciliation(world)

    traders_total = PnLBucket()
    by_arch: dict[str, PnLBucket] = {}
    city_total = PnLBucket()
    city_lord_total = PnLBucket()
    city_treasury_total = PnLBucket()
    gov_total = PnLBucket()
    dockyard_total = PnLBucket()
    lighterage_total = PnLBucket()
    player_total = PnLBucket()

    city_cnt = 0
    lord_cnt = 0
    treasury_cnt = 0
    player_cnt = 0
    lord_accts: list[AccountId] = []
    treasury_accts: dict[str, AccountId] = {}

    for acct in world.ledger.list_accounts():
        if acct.account_type is AccountType.MARS_POOL:
            continue
        b = engine.account_bucket_of(acct)
        if acct.account_type is AccountType.TRADER:
            traders_total.add_from(b)
            arch = (trader_archetypes or {}).get(acct.entity_id, "unknown")
            by_arch.setdefault(arch, PnLBucket()).add_from(b)
        elif acct.account_type is AccountType.CITY:
            city_total.add_from(b)
            city_cnt += 1
        elif acct.account_type is AccountType.CITY_LORD:
            city_lord_total.add_from(b)
            lord_cnt += 1
            lord_accts.append(acct)
        elif acct.account_type is AccountType.CITY_TREASURY:
            city_treasury_total.add_from(b)
            treasury_cnt += 1
            treasury_accts[acct.entity_id] = acct
        elif acct.account_type is AccountType.GOV:
            gov_total.add_from(b)
        elif acct.account_type is AccountType.DOCKYARD:
            dockyard_total.add_from(b)
        elif acct.account_type is AccountType.LIGHTERAGE:
            lighterage_total.add_from(b)
        elif acct.account_type is AccountType.PLAYER:
            player_total.add_from(b)
            player_cnt += 1

    active_trader_fleets = [
        fl
        for fl in world.fleet_registry.list_fleets()
        if fl.owner_account.account_type is AccountType.TRADER
    ]
    fleet_gms: list[Fraction] = []
    fleet_nms: list[Fraction] = []
    pos_fleets = 0
    by_type_acc: dict[str, dict[str, Any]] = {}
    top_cands: list[tuple[Fraction, int, str, dict[str, Any]]] = []
    bot_cands: list[tuple[int, Fraction, int, str, dict[str, Any]]] = []

    for fl in active_trader_fleets:
        fb = engine.fleet_bucket_of(fl.fleet_id)
        if fb.operating_net_profit_raw > 0:
            pos_fleets += 1
        gmr = fb.gross_margin_ratio()
        nmr = fb.operating_net_margin_ratio()
        if gmr is not None:
            fleet_gms.append(gmr * PERCENT_MULTIPLIER)
        if nmr is not None:
            fleet_nms.append(nmr * PERCENT_MULTIPLIER)
        sc: dict[str, int] = {}
        first_i: dict[str, int] = {}
        for idx_s, sh in enumerate(fl.ships):
            stid = sh.ship_type.ship_type_id
            first_i.setdefault(stid, idx_s)
            sc[stid] = sc.get(stid, 0) + 1
        primary_st = max(sc.keys(), key=lambda k: sc[k]) if sc else "unknown"
        primary_name = (ship_type_names or {}).get(primary_st, primary_st)
        ta = by_type_acc.setdefault(
            primary_st,
            {
                "ship_type_id": primary_st,
                "name_zh_tw": primary_name,
                "active_fleet_count": 0,
                "positive_net_profit_fleets": 0,
                "final_ship_count": 0,
                "bucket": PnLBucket(),
            },
        )
        ta["active_fleet_count"] += 1
        if fb.operating_net_profit_raw > 0:
            ta["positive_net_profit_fleets"] += 1
        ta["final_ship_count"] += len(fl.ships)
        ta["bucket"].add_from(fb)

        if nmr is not None or fb.operating_net_profit_raw < 0:
            oid = fl.owner_account.entity_id
            mr = (fleet_mandate_roles or {}).get(fl.fleet_id, "unassigned")
            mt = "liner" if mr in LINER_MANDATE_ROLES else ("roamer" if mr == ROAMER_MANDATE_ROLE else "unassigned")
            sbt = [
                {
                    "ship_type_id": k,
                    "name_zh_tw": (ship_type_names or {}).get(k, k),
                    "count": v,
                }
                for k, v in sorted(sc.items(), key=lambda kv: (-kv[1], first_i[kv[0]]))
            ]
            meta = {
                "fleet_id": fl.fleet_id,
                "owner_id": oid,
                "owner_account": _acct_key(fl.owner_account),
                "archetype": (trader_archetypes or {}).get(oid, "unknown"),
                "primary_ship_type_id": primary_st,
                "primary_ship_type_name_zh_tw": primary_name,
                "ship_count": len(fl.ships),
                "ships_by_type": sbt,
                "mandate_role": mr,
                "mandate_track": mt,
                "bucket": fb,
            }
            if nmr is not None:
                top_cands.append((nmr, fb.operating_net_profit_raw, fl.fleet_id, meta))
                bot_cands.append((1, nmr, fb.operating_net_profit_raw, fl.fleet_id, meta))
            else:
                bot_cands.append((0, Fraction(0), fb.operating_net_profit_raw, fl.fleet_id, meta))

    ordered_sts: list[str] = []
    seen_st: set[str] = set()
    if ship_type_names is not None:
        for k in ship_type_names.keys():
            if k in by_type_acc and k not in seen_st:
                ordered_sts.append(k)
                seen_st.add(k)
    for k in sorted(by_type_acc.keys()):
        if k not in seen_st:
            ordered_sts.append(k)
            seen_st.add(k)

    fleet_by_st = [
        {
            "ship_type_id": by_type_acc[s]["ship_type_id"],
            "name_zh_tw": by_type_acc[s]["name_zh_tw"],
            "active_fleet_count": by_type_acc[s]["active_fleet_count"],
            "positive_net_profit_fleets": by_type_acc[s]["positive_net_profit_fleets"],
            "final_ship_count": by_type_acc[s]["final_ship_count"],
            **_bucket_exact_to_json(by_type_acc[s]["bucket"], m_scale),
        }
        for s in ordered_sts
    ]

    ret_tr = PnLBucket()
    for a, rb in engine._retired_fleet_buckets.items():  # noqa: SLF001
        if a.account_type is AccountType.TRADER:
            ret_tr.add_from(rb)
    nf_tr = PnLBucket()
    for a, nb in engine._owner_non_fleet_buckets.items():  # noqa: SLF001
        if a.account_type is AccountType.TRADER:
            nf_tr.add_from(nb)

    top_cands.sort(key=lambda x: (-x[0], -x[1], x[2]))
    bot_cands.sort(key=lambda x: (x[0], x[1], x[2], x[3]))

    def _s_fl(meta: dict[str, Any]) -> dict[str, Any]:
        bk: PnLBucket = meta["bucket"]
        d = _bucket_exact_to_json(bk, m_scale)
        for k in (
            "fleet_id", "owner_id", "owner_account", "archetype",
            "primary_ship_type_id", "primary_ship_type_name_zh_tw",
            "ship_count", "ships_by_type", "mandate_role", "mandate_track",
        ):
            d[k] = meta[k]
        return d

    ws_out_raw = 0
    ws_in_raw = 0
    ws_wages_raw = 0
    ws_lr_raw = 0
    pos_ws = 0
    op_groups: list[WorkshopGroupPnLBucket] = []
    margin_groups: list[tuple[Fraction, WorkshopGroupPnLBucket]] = []
    by_rec: dict[str, dict[str, Any]] = {}

    for gb in sorted(
        engine._workshop_group_buckets.values(),  # noqa: SLF001
        key=lambda item: (item.owner_account, item.city_id, item.recipe_id),
    ):
        ws_out_raw += gb.internal_output_value_raw
        ws_in_raw += gb.internal_input_cost_raw
        ws_wages_raw += gb.wages_paid_raw
        ws_lr_raw += gb.land_rent_raw
        if gb.workshop_days > 0:
            op_groups.append(gb)
        if gb.net_profit_raw > 0:
            pos_ws += 1
        nmg = gb.net_margin_ratio()
        if nmg is not None:
            margin_groups.append((nmg, gb))
        ra = by_rec.setdefault(
            gb.recipe_id,
            {
                "recipe_id": gb.recipe_id,
                "output_good_id": gb.output_good_id,
                "group_count": 0,
                "positive_net_groups": 0,
                "internal_output_value_raw": 0,
                "internal_input_cost_raw": 0,
                "wages_paid_raw": 0,
                "land_rent_raw": 0,
                "output_qty_raw": 0,
            },
        )
        ra["group_count"] += 1
        if gb.net_profit_raw > 0:
            ra["positive_net_groups"] += 1
        ra["internal_output_value_raw"] += gb.internal_output_value_raw
        ra["internal_input_cost_raw"] += gb.internal_input_cost_raw
        ra["wages_paid_raw"] += gb.wages_paid_raw
        ra["land_rent_raw"] += gb.land_rent_raw
        ra["output_qty_raw"] += gb.output_qty_raw

    s_desc = sorted(margin_groups, key=lambda it: (-it[0], -it[1].net_profit_raw, it[1].city_id, it[1].recipe_id))
    s_asc = sorted(margin_groups, key=lambda it: (it[0], it[1].net_profit_raw, it[1].city_id, it[1].recipe_id))
    rec_list: list[dict[str, Any]] = []
    for rid in sorted(by_rec.keys()):
        ri = by_rec[rid]
        ro, rin, rw, rlr = (
            ri["internal_output_value_raw"],
            ri["internal_input_cost_raw"],
            ri["wages_paid_raw"],
            ri["land_rent_raw"],
        )
        rg = ro - rin
        rn = rg - rw - rlr
        re_d: dict[str, Any] = {
            "recipe_id": rid,
            "output_good_id": ri["output_good_id"],
            "group_count": ri["group_count"],
            "positive_net_groups": ri["positive_net_groups"],
            "internal_output_value_raw": ro,
            "internal_input_cost_raw": rin,
            "gross_profit_raw": rg,
            "wages_paid_raw": rw,
            "net_profit_raw": rn,
            "output_qty_raw": ri["output_qty_raw"],
            "gross_margin_pct_pair": bf_pair(Fraction(rg, ro) * PERCENT_MULTIPLIER) if ro > 0 else None,
            "net_margin_pct_pair": bf_pair(Fraction(rn, ro) * PERCENT_MULTIPLIER) if ro > 0 else None,
        }
        if rlr > 0:
            re_d["land_rent_raw"] = rlr
        rec_list.append(re_d)

    wsg_gross = ws_out_raw - ws_in_raw
    wsg_net = wsg_gross - ws_wages_raw - ws_lr_raw
    ws_cnt = len(engine._workshop_group_buckets)  # noqa: SLF001
    ws_payload: dict[str, Any] = {
        "group_count": ws_cnt,
        "active_group_count": len(op_groups),
        "positive_net_profit_count": pos_ws,
        "positive_net_profit_pct_pair": bf_pair(Fraction(pos_ws, ws_cnt) * PERCENT_MULTIPLIER) if ws_cnt > 0 else None,
        "internal_output_value_raw": ws_out_raw,
        "internal_input_cost_raw": ws_in_raw,
        "gross_profit_raw": wsg_gross,
        "wages_paid_raw": ws_wages_raw,
        "net_profit_raw": wsg_net,
        "gross_margin_pct_pair": bf_pair(Fraction(wsg_gross, ws_out_raw) * PERCENT_MULTIPLIER) if ws_out_raw > 0 else None,
        "net_margin_pct_pair": bf_pair(Fraction(wsg_net, ws_out_raw) * PERCENT_MULTIPLIER) if ws_out_raw > 0 else None,
        "top_5_by_net_margin": [_ws_group_exact_to_json(gb, m_scale, q_scale) for _, gb in s_desc[:TOP_BOTTOM_RANK_LIMIT]],
        "bottom_5_by_net_margin": [_ws_group_exact_to_json(gb, m_scale, q_scale) for _, gb in s_asc[:TOP_BOTTOM_RANK_LIMIT]],
        "by_recipe": rec_list,
    }
    if ws_lr_raw > 0:
        ws_payload["land_rent_raw"] = ws_lr_raw

    af_cnt = len(active_trader_fleets)
    payload: dict[str, Any] = {
        "accounting_cash_reconcile_max_diff_raw": cash_recon.max_abs_diff_raw,
        "fleet_to_trader_pnl_max_diff_raw": fleet_recon.max_abs_diff_raw,
        "traders_total": _bucket_exact_to_json(traders_total, m_scale),
        "traders_by_archetype": {k: _bucket_exact_to_json(by_arch[k], m_scale) for k in sorted(by_arch.keys())},
        "cities_total": {"city_count": city_cnt, **_bucket_exact_to_json(city_total, m_scale)},
        "city_treasury_total": (
            {"city_treasury_count": treasury_cnt, **_bucket_exact_to_json(city_treasury_total, m_scale, include_extended=True)}
            if treasury_cnt > 0
            else None
        ),
        "gov_total": _bucket_exact_to_json(gov_total, m_scale),
        "dockyard_total": _bucket_exact_to_json(dockyard_total, m_scale),
        "lighterage_total": _bucket_exact_to_json(lighterage_total, m_scale),
        "player_total": (
            {"player_count": player_cnt, **_bucket_exact_to_json(player_total, m_scale)}
            if player_cnt > 0
            else None
        ),
        "fleet_profit_centers": {
            "active_fleet_count": af_cnt,
            "positive_net_profit_count": pos_fleets,
            "positive_net_profit_pct_pair": bf_pair(Fraction(pos_fleets, af_cnt) * PERCENT_MULTIPLIER) if af_cnt > 0 else None,
            "gross_margin_pct": _quantile_exact(fleet_gms),
            "net_margin_pct": _quantile_exact(fleet_nms),
            "by_ship_type": fleet_by_st,
            "retired_fleets_total": _bucket_exact_to_json(ret_tr, m_scale) if ret_tr.has_any_activity() else None,
            "non_fleet_traders_total": _bucket_exact_to_json(nf_tr, m_scale) if nf_tr.has_any_activity() else None,
            "top_5_by_net_margin": [_s_fl(m[3]) for m in top_cands[:TOP_BOTTOM_RANK_LIMIT]],
            "bottom_5_by_net_margin": [_s_fl(m[4]) for m in bot_cands[:TOP_BOTTOM_RANK_LIMIT]],
        },
        "workshop_groups": ws_payload,
    }
    if not (lord_cnt > 0 or treasury_cnt > 0):
        return payload

    lord_div = engine.verify_city_lord_division_reconciliation(world)
    ws_div_tot = PnLBucket()
    h_div_tot = PnLBucket()
    dpy = engine._days_per_year  # noqa: SLF001
    std_hc = engine._housing_standard_capex_raw  # noqa: SLF001
    std_hb = engine._housing_standard_beds  # noqa: SLF001
    sim_d = max(1, engine._sim_days_recorded)  # noqa: SLF001

    lord_by_city: dict[str, dict[str, Any]] = {}
    for acct in sorted(lord_accts, key=lambda a: a.entity_id):
        cid = acct.entity_id
        btot = engine.account_bucket_of(acct)
        bws = engine._city_lord_workshop_buckets.get(acct, PnLBucket())  # noqa: SLF001
        bh = engine._city_lord_housing_buckets.get(acct, PnLBucket())  # noqa: SLF001
        ws_div_tot.add_from(bws)
        h_div_tot.add_from(bh)
        ce = world.ledger.balance_of(acct).raw
        mc = world.ledger.min_balance_of(acct).raw
        ch = engine._city_housing_stats.get(cid, _HousingZoneStats())  # noqa: SLF001
        eq = Fraction(ch.bed_days, std_hb) if std_hb > 0 else Fraction(ch.building_days, 1)
        h_noi = bh.rent_income_raw - bh.land_rent_raw
        cd_f = eq * Fraction(std_hc, 1)
        h_roi_p = bf_pair((Fraction(h_noi * dpy, 1) / cd_f) * PERCENT_MULTIPLIER) if cd_f > 0 else None
        h_pb_p = bf_pair(cd_f / Fraction(h_noi * dpy, 1)) if cd_f > 0 and h_noi > 0 else None
        wnm = bws.operating_net_margin_ratio()
        hnm = bh.operating_net_margin_ratio()
        eq_avg = eq / sim_d if engine._sim_days_recorded > 0 else eq  # noqa: SLF001
        lord_by_city[cid] = {
            "cash_end_raw": ce,
            "min_cash_raw": mc,
            "cash_end_text": _fmt_money_raw(ce, m_scale),
            "min_cash_text": _fmt_money_raw(mc, m_scale),
            "workshop_div": _bucket_exact_to_json(bws, m_scale, include_extended=True),
            "housing_div": _bucket_exact_to_json(bh, m_scale, include_extended=True),
            "total_bucket": _bucket_exact_to_json(btot, m_scale, include_extended=True),
            "workshop_net_margin_pct_pair": bf_pair(wnm * PERCENT_MULTIPLIER) if wnm is not None else None,
            "housing_net_rent_margin_pct_pair": bf_pair(hnm * PERCENT_MULTIPLIER) if hnm is not None else None,
            "housing_annualized_roi_pct_pair": h_roi_p,
            "housing_static_payback_years_pair": h_pb_p,
            "housing_equiv_buildings_avg_pair": bf_pair(eq_avg),
        }

    ct_by_city: dict[str, dict[str, Any]] = {}
    for cid in sorted(set(treasury_accts.keys()) | set(lord_by_city.keys())):
        ca = treasury_accts.get(cid)
        cb = engine.account_bucket_of(ca) if ca is not None else PnLBucket()
        cr = world.ledger.balance_of(ca).raw if ca is not None else 0
        ct_by_city[cid] = {
            "cash_end_raw": cr,
            "land_rent_income_raw": cb.land_rent_income_raw,
            "trade_tax_income_raw": cb.city_tax_income_raw,
            "total_revenue_raw": cb.total_revenue_raw,
            "cash_end_text": _fmt_money_raw(cr, m_scale),
            "land_rent_income_text": _fmt_money_raw(cb.land_rent_income_raw, m_scale),
            "trade_tax_income_text": _fmt_money_raw(cb.city_tax_income_raw, m_scale),
            "total_revenue_text": _fmt_money_raw(cb.total_revenue_raw, m_scale),
        }

    # Three track benchmarks
    if engine._sim_days_recorded > 0 and engine._trader_fleet_cap_days_raw > 0:  # noqa: SLF001
        asc_f = Fraction(engine._trader_fleet_cap_days_raw, engine._sim_days_recorded)  # noqa: SLF001
        sap_f = Fraction(traders_total.operating_net_profit_raw * dpy, engine._sim_days_recorded)  # noqa: SLF001
        sroi_p: list[str] | None = bf_pair((sap_f / asc_f) * PERCENT_MULTIPLIER)
        spb_p: list[str] | None = bf_pair(asc_f / sap_f) if sap_f > 0 else None
    else:
        asc_f = Fraction(0)
        sroi_p = None
        spb_p = None
    sgm = traders_total.gross_margin_ratio()
    snm = traders_total.operating_net_margin_ratio()
    ship_track = {
        "days": engine._sim_days_recorded,  # noqa: SLF001
        "total_revenue_raw": traders_total.total_revenue_raw,
        "cogs_raw": traders_total.cogs_raw,
        "gross_profit_raw": traders_total.gross_profit_raw,
        "gross_margin_pct_pair": bf_pair(sgm * PERCENT_MULTIPLIER) if sgm is not None else None,
        "trade_tax_raw": traders_total.trade_tax_raw,
        "crew_wages_raw": traders_total.crew_wages_raw,
        "ship_repair_raw": traders_total.ship_repair_raw,
        "lighterage_fee_raw": traders_total.lighterage_fee_raw,
        "total_opex_raw": traders_total.total_opex_raw,
        "operating_net_profit_raw": traders_total.operating_net_profit_raw,
        "operating_net_margin_pct_pair": bf_pair(snm * PERCENT_MULTIPLIER) if snm is not None else None,
        "avg_capital_deployed_pair": bf_pair(asc_f / m_scale),
        "annualized_capex_roi_pct_pair": sroi_p,
        "static_payback_years_pair": spb_p,
    }

    ws_tracks: dict[str, Any] = {}
    twb = PnLBucket()
    twd = 0
    twc = 0
    for tl in VALID_WORKSHOP_TIERS:
        ts = engine._workshop_tier_stats.get(tl, _WorkshopTierStats())  # noqa: SLF001
        tb = ts.bucket
        twb.add_from(tb)
        twd += ts.workshop_days
        sc_u = engine._workshop_standard_capex_by_tier_raw.get(tl, 0)  # noqa: SLF001
        tcd = ts.workshop_days * sc_u
        twc += tcd
        tgm = tb.gross_margin_ratio()
        tnm = tb.operating_net_margin_ratio()
        ws_tracks[f"T{tl}"] = {
            "workshop_days": ts.workshop_days,
            "total_revenue_raw": tb.total_revenue_raw,
            "cogs_raw": tb.cogs_raw,
            "gross_profit_raw": tb.gross_profit_raw,
            "gross_margin_pct_pair": bf_pair(tgm * PERCENT_MULTIPLIER) if tgm is not None else None,
            "wages_raw": tb.workshop_wages_raw,
            "land_rent_raw": tb.land_rent_raw,
            "total_opex_raw": tb.total_opex_raw,
            "operating_net_profit_raw": tb.operating_net_profit_raw,
            "operating_net_margin_pct_pair": bf_pair(tnm * PERCENT_MULTIPLIER) if tnm is not None else None,
            "std_capex_per_unit_raw": sc_u,
            "annualized_capex_roi_pct_pair": bf_pair(Fraction(tb.operating_net_profit_raw * dpy, tcd) * PERCENT_MULTIPLIER) if tcd > 0 else None,
            "static_payback_years_pair": bf_pair(Fraction(tcd, tb.operating_net_profit_raw * dpy)) if tcd > 0 and tb.operating_net_profit_raw > 0 else None,
        }
    twgm = twb.gross_margin_ratio()
    twnm = twb.operating_net_margin_ratio()
    ws_tracks["total"] = {
        "workshop_days": twd,
        "total_revenue_raw": twb.total_revenue_raw,
        "cogs_raw": twb.cogs_raw,
        "gross_profit_raw": twb.gross_profit_raw,
        "gross_margin_pct_pair": bf_pair(twgm * PERCENT_MULTIPLIER) if twgm is not None else None,
        "wages_raw": twb.workshop_wages_raw,
        "land_rent_raw": twb.land_rent_raw,
        "total_opex_raw": twb.total_opex_raw,
        "operating_net_profit_raw": twb.operating_net_profit_raw,
        "operating_net_margin_pct_pair": bf_pair(twnm * PERCENT_MULTIPLIER) if twnm is not None else None,
        "avg_capital_deployed_pair": bf_pair(Fraction(twc, sim_d * m_scale)),
        "actual_capex_spent_raw": ws_div_tot.total_capex_raw,
        "annualized_capex_roi_pct_pair": bf_pair(Fraction(twb.operating_net_profit_raw * dpy, twc) * PERCENT_MULTIPLIER) if twc > 0 else None,
        "static_payback_years_pair": bf_pair(Fraction(twc, twb.operating_net_profit_raw * dpy)) if twc > 0 and twb.operating_net_profit_raw > 0 else None,
    }

    h_tracks: dict[str, Any] = {}
    thr = 0
    thl = 0
    thbd = 0
    thbed = 0
    theq = Fraction(0)
    for zr in HOUSING_ZONE_ORDER:
        hz = engine._housing_zone_stats.get(zr, _HousingZoneStats())  # noqa: SLF001
        znoi = hz.rent_raw - hz.land_rent_raw
        zeq = Fraction(hz.bed_days, std_hb) if std_hb > 0 else Fraction(hz.building_days, 1)
        zcd = zeq * Fraction(std_hc, 1)
        h_tracks[zr] = {
            "building_days": hz.building_days,
            "bed_days": hz.bed_days,
            "equiv_building_days_pair": bf_pair(zeq),
            "rent_income_raw": hz.rent_raw,
            "land_rent_raw": hz.land_rent_raw,
            "net_rent_profit_raw": znoi,
            "net_rent_margin_pct_pair": bf_pair(Fraction(znoi, hz.rent_raw) * PERCENT_MULTIPLIER) if hz.rent_raw > 0 else None,
            "std_capex_per_unit_raw": std_hc,
            "annualized_capex_roi_pct_pair": bf_pair((Fraction(znoi * dpy, 1) / zcd) * PERCENT_MULTIPLIER) if zcd > 0 else None,
            "static_payback_years_pair": bf_pair(zcd / Fraction(znoi * dpy, 1)) if zcd > 0 and znoi > 0 else None,
        }
        thr += hz.rent_raw
        thl += hz.land_rent_raw
        thbd += hz.building_days
        thbed += hz.bed_days
        theq += zeq

    thnoi = thr - thl
    thcd = theq * Fraction(std_hc, 1)
    h_tracks["total"] = {
        "building_days": thbd,
        "bed_days": thbed,
        "equiv_building_days_pair": bf_pair(theq),
        "rent_income_raw": thr,
        "land_rent_raw": thl,
        "net_rent_profit_raw": thnoi,
        "net_rent_margin_pct_pair": bf_pair(Fraction(thnoi, thr) * PERCENT_MULTIPLIER) if thr > 0 else None,
        "std_capex_per_unit_raw": std_hc,
        "avg_capital_deployed_pair": bf_pair((thcd / sim_d) / m_scale),
        "actual_capex_spent_raw": h_div_tot.total_capex_raw,
        "annualized_capex_roi_pct_pair": bf_pair((Fraction(thnoi * dpy, 1) / thcd) * PERCENT_MULTIPLIER) if thcd > 0 else None,
        "static_payback_years_pair": bf_pair(thcd / Fraction(thnoi * dpy, 1)) if thcd > 0 and thnoi > 0 else None,
    }

    payload["city_lord_division_reconcile_max_diff_raw"] = lord_div.max_abs_diff_raw
    payload["city_lords_total"] = (
        {"city_lord_count": lord_cnt, **_bucket_exact_to_json(city_lord_total, m_scale, include_extended=True)}
        if lord_cnt > 0
        else None
    )
    payload["city_lord_workshop_division_total"] = _bucket_exact_to_json(ws_div_tot, m_scale, include_extended=True)
    payload["city_lord_housing_division_total"] = _bucket_exact_to_json(h_div_tot, m_scale, include_extended=True)
    payload["city_lord_by_city"] = lord_by_city
    payload["city_treasury_by_city"] = ct_by_city
    payload["three_track_benchmarks"] = {
        "days_per_year": dpy,
        "housing_standard_capex_raw": std_hc,
        "housing_standard_beds": std_hb,
        "workshop_standard_capex_by_tier_raw": {
            f"T{tl}": engine._workshop_standard_capex_by_tier_raw.get(tl, 0)  # noqa: SLF001
            for tl in VALID_WORKSHOP_TIERS
        },
        "shipping": ship_track,
        "workshops": ws_tracks,
        "housing": h_tracks,
    }
    return payload


@dataclass
class _MockCityObj:
    city_id: str
    city_account: AccountId


class _MockAccWorld:
    def __init__(
        self,
        *,
        ledger: Ledger,
        city_accounts: dict[str, AccountId],
        warehouses: list[Warehouse],
        fleet_registry: FleetRegistry,
    ) -> None:
        self.ledger = ledger
        self._city_map = {cid: _MockCityObj(cid, acct) for cid, acct in city_accounts.items()}
        self._warehouses = list(warehouses)
        self.fleet_registry = fleet_registry

    def list_city_ids(self) -> list[str]:
        return sorted(self._city_map.keys())

    def get_city(self, cid: str) -> _MockCityObj:
        return self._city_map[cid]

    def all_warehouses(self) -> list[Warehouse]:
        return list(self._warehouses)


def _make_chart() -> SeaChart:
    return SeaChart(
        nodes=(
            SeaNode("quanzhou", SeaNodeType.PORT),
            SeaNode("fuzhou", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("quanzhou", "fuzhou", Fraction(100, 1)),
    )


def _make_ship_spec(stid: str = "niaochuan") -> ShipTypeSpec:
    return ShipTypeSpec(
        ship_type_id=stid,
        speed_cells_per_tick=Fraction(10, 1),
        cargo_capacity=Fraction(30, 1),
        crew_wage_per_day=Fraction(20, 1),
        min_crew=4,
        standard_crew=4,
        max_crew=8,
        sailor_wage_per_day=Fraction(5, 1),
        max_hull=Fraction(100, 1),
        base_wear_rate_per_sailing_day=Fraction(1, 200),
        rough_sea_wear_factor=Fraction(1, 1),
        base_price=Fraction(2000, 1),
        ship_role=ShipRole.TRADE,
        buildable=True,
        capturable=False,
        draft_class=DraftClass.SHALLOW,
        origin_region="fujian",
        repair_cost_multiplier=Fraction(1, 1),
        reference_price=Fraction(2000, 1),
        build_days=14,
    )


def _m(raw: int) -> Money:
    return Money._from_trusted_raw(raw, MONEY_SCALE)


def _q(raw: int) -> Quantity:
    return Quantity._from_trusted_raw(raw, QTY_SCALE)


def _build_section1_pure_format() -> list[dict[str, Any]]:
    cases = [
        ("zero", ["0", "1"], 2, "0.00", "0.00%"),
        ("neg_small", ["-1", "100"], 2, "-0.01", "-1.00%"),
        ("half_up_pos", ["1", "200"], 2, _fmt_bf_decimal(Fraction(1, 200), 2), _fmt_bf_pct(Fraction(1, 200), 2)),
        ("half_up_neg", ["-1", "200"], 2, _fmt_bf_decimal(Fraction(-1, 200), 2), _fmt_bf_pct(Fraction(-1, 200), 2)),
        ("money_neg_whole", ["-12345", "100"], 2, _fmt_bf_decimal(Fraction(-12345, 100), 2), _fmt_bf_pct(Fraction(-12345, 100), 2)),
        ("large_bigfrac", [str(10**22 + 7), "3"], 2, _fmt_bf_decimal(Fraction(10**22 + 7, 3), 2), _fmt_bf_pct(Fraction(10**22 + 7, 3), 2)),
        ("dec0_round", ["7", "2"], 0, _fmt_bf_decimal(Fraction(7, 2), 0), _fmt_bf_pct(Fraction(7, 2), 0)),
    ]
    out: list[dict[str, Any]] = []
    for name, pair, dec, exp_dec, exp_pct in cases:
        out.append({
            "name": name,
            "pair": pair,
            "decimals": dec,
            "expected_decimal": exp_dec,
            "expected_pct": exp_pct,
        })
    return out


def _build_section2_events_and_fleet_reorg() -> dict[str, Any]:
    chart = _make_chart()
    ship_spec = _make_ship_spec()
    led = Ledger(money_scale=MONEY_SCALE)
    city_acct = aid("city", "quanzhou")
    lord_acct = aid("city_lord", "quanzhou")
    treasury_acct = aid("city_treasury", "quanzhou")
    gov_acct = aid("gov", "ming")
    dock_acct = aid("dockyard", "quanzhou")
    light_acct = aid("lighterage", "quanzhou")
    player_acct = aid("player", "p1")
    t_lin = aid("trader", "t_lin")
    t_roam = aid("trader", "t_roam")

    init_bals = {
        city_acct: 10_000_000,
        lord_acct: 2_000_000,
        treasury_acct: 500_000,
        gov_acct: 1_000_000,
        dock_acct: 400_000,
        light_acct: 100_000,
        player_acct: 1_500_000,
        t_lin: 1_200_000,
        t_roam: 900_000,
    }
    for ac, b in init_bals.items():
        led.register_account(ac, _m(b))

    wh_city = Warehouse(WarehouseId(WarehouseOwnerType.CITY, "quanzhou", "quanzhou"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_city.deposit_with_total_cost("rice", _q(50_000), _m(4_000_000), accounting_cost_raw=4_000_000)
    wh_city.deposit_with_total_cost("timber", _q(40_000), _m(2_000_000), accounting_cost_raw=2_000_000)
    wh_player = Warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_player.deposit_with_total_cost("rice", _q(5_000), _m(500_000), accounting_cost_raw=500_000)

    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    fl_a = reg.create_fleet(
        "fl_a", owner_account=t_lin, port_id="quanzhou",
        ships=(Ship("sa1", ship_spec), Ship("sa2", ship_spec)), sea_chart=chart,
    )
    fl_b = reg.create_fleet(
        "fl_b", owner_account=t_roam, port_id="quanzhou",
        ships=(Ship("sb1", ship_spec),), sea_chart=chart,
    )

    world = _MockAccWorld(
        ledger=led,
        city_accounts={"quanzhou": city_acct},
        warehouses=[wh_city, wh_player],
        fleet_registry=reg,
    )
    engine = AccountingEngine(
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        housing_standard_capex_raw=100_000,
        housing_standard_beds=40,
        workshop_standard_capex_by_tier_raw={1: 80_000, 2: 120_000, 3: 180_000},
        days_per_year=DEFAULT_DAYS_PER_YEAR,
    )
    engine.capture_initial_baselines(cast(Any, world))

    wh_player2 = Warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_player2.deposit_with_total_cost("timber", _q(2_000), _m(120_000), accounting_cost_raw=120_000)
    world._warehouses.append(wh_player2)
    engine.add_initial_inventory_baseline(player_acct, 120_000)

    pm = FiveBandPriceModel(
        profiles={"rice": _good_profile(100), "timber": _good_profile(80)},
    )
    dc_snap = DailyConsumptionSnapshot.from_mapping({"rice": Fraction(5), "timber": Fraction(3)})
    mkt = CityMarket(
        city_id="quanzhou",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=wh_city,
        ledger=led,
        price_model=pm,
        daily_consumption=dc_snap,
        specialty_goods=frozenset(["timber"]),
        trade_tax_rate=Fraction(1, 20),
        city_trade_tax_share=Fraction(1, 1),
        city_tax_account=treasury_acct,
    )

    events: list[dict[str, Any]] = []

    # 1) record_market_buy (city_tax -> CITY_TREASURY)
    rec_buy1 = fleet_buy_from_market(
        fleet=fl_a, market=mkt, round_index=1, current_tick=1,
        good_id="rice", quantity=_q(4_000), default_good_cargo_space=Fraction(1, 1),
    )
    events.append({
        "kind": "record_market_buy",
        "city_account": acct_row(city_acct),
        "gov_account": acct_row(gov_acct),
        "buyer_account": acct_row(t_lin),
        "fleet_id": fl_a.fleet_id,
        "trade_amount_raw": rec_buy1.quote.trade_amount.raw,
        "city_tax_raw": rec_buy1.quote.city_tax_amount.raw,
        "gov_tax_raw": rec_buy1.quote.gov_tax_amount.raw,
        "city_cogs_raw": rec_buy1.city_accounting_cogs_raw,
        "city_tax_account": acct_row(treasury_acct),
    })

    # 2) record_market_buy on fl_b before add_ship_to_fleet
    rec_buy2 = fleet_buy_from_market(
        fleet=fl_b, market=mkt, round_index=1, current_tick=1,
        good_id="timber", quantity=_q(3_000), default_good_cargo_space=Fraction(1, 1),
    )
    events.append({
        "kind": "record_market_buy",
        "city_account": acct_row(city_acct),
        "gov_account": acct_row(gov_acct),
        "buyer_account": acct_row(t_roam),
        "fleet_id": fl_b.fleet_id,
        "trade_amount_raw": rec_buy2.quote.trade_amount.raw,
        "city_tax_raw": rec_buy2.quote.city_tax_amount.raw,
        "gov_tax_raw": rec_buy2.quote.gov_tax_amount.raw,
        "city_cogs_raw": rec_buy2.city_accounting_cogs_raw,
        "city_tax_account": acct_row(treasury_acct),
    })

    # 3) record_market_sell (fl_a sells part of rice, plus player non-fleet sell from warehouse)
    rec_sell1 = fleet_sell_to_market(
        fleet=fl_a, market=mkt, round_index=2, good_id="rice", quantity=_q(2_000),
    )
    events.append({
        "kind": "record_market_sell",
        "city_account": acct_row(city_acct),
        "gov_account": acct_row(gov_acct),
        "seller_account": acct_row(t_lin),
        "fleet_id": fl_a.fleet_id,
        "trade_amount_raw": rec_sell1.quote.trade_amount.raw,
        "city_tax_raw": rec_sell1.quote.city_tax_amount.raw,
        "gov_tax_raw": rec_sell1.quote.gov_tax_amount.raw,
        "seller_cogs_raw": rec_sell1.seller_accounting_cogs_raw,
        "city_tax_account": acct_row(treasury_acct),
    })
    rec_sell_p = mkt.sell_to_city(
        round_index=2, seller_account=player_acct, good_id="rice",
        quantity=_q(1_000), seller_warehouse=wh_player,
    )
    events.append({
        "kind": "record_market_sell",
        "city_account": acct_row(city_acct),
        "gov_account": acct_row(gov_acct),
        "seller_account": acct_row(player_acct),
        "fleet_id": None,
        "trade_amount_raw": rec_sell_p.quote.trade_amount.raw,
        "city_tax_raw": rec_sell_p.quote.city_tax_amount.raw,
        "gov_tax_raw": rec_sell_p.quote.gov_tax_amount.raw,
        "seller_cogs_raw": rec_sell_p.seller_accounting_cogs_raw,
        "city_tax_account": acct_row(treasury_acct),
    })

    # 4) record_buy_order_delivery: construction(housing & workshop for CITY_LORD) + shipbuilding
    _, wd_b_cogs = fl_b.cargo_hold.withdraw_with_ex_tax("timber", _q(1_000))
    gross_h = 120_000
    tax_h = 6_000
    led.transfer_atomic(3, (
        TransferSpec(MoneyFlowCategory.MARKET_TRADE, lord_acct, t_roam, _m(gross_h), ExpenseNature.PASSIVE, "bo_h"),
        TransferSpec(MoneyFlowCategory.TRADE_TAX, t_roam, treasury_acct, _m(tax_h), ExpenseNature.PASSIVE, "bo_h_tax"),
    ))
    events.append({
        "kind": "record_buy_order_delivery",
        "order_purpose_is_construction": True,
        "order_purpose_is_shipbuilding": False,
        "buyer_account": acct_row(lord_acct),
        "seller_account": acct_row(t_roam),
        "fleet_id": fl_b.fleet_id,
        "city_account": acct_row(treasury_acct),
        "gov_account": acct_row(gov_acct),
        "gross_amount_raw": gross_h,
        "city_tax_raw": tax_h,
        "gov_tax_raw": 0,
        "seller_cogs_raw": wd_b_cogs,
        "construction_kind": ConstructionKind.HOUSING.value,
    })

    _, ws_cogs = wh_player2.withdraw_with_accounting("timber", _q(1_000))
    gross_w = 90_000
    tax_w = 4_500
    led.transfer_atomic(3, (
        TransferSpec(MoneyFlowCategory.MARKET_TRADE, lord_acct, player_acct, _m(gross_w), ExpenseNature.PASSIVE, "bo_w"),
        TransferSpec(MoneyFlowCategory.TRADE_TAX, player_acct, gov_acct, _m(tax_w), ExpenseNature.PASSIVE, "bo_w_tax"),
    ))
    events.append({
        "kind": "record_buy_order_delivery",
        "order_purpose_is_construction": True,
        "order_purpose_is_shipbuilding": False,
        "buyer_account": acct_row(lord_acct),
        "seller_account": acct_row(player_acct),
        "fleet_id": None,
        "city_account": acct_row(city_acct),
        "gov_account": acct_row(gov_acct),
        "gross_amount_raw": gross_w,
        "city_tax_raw": 0,
        "gov_tax_raw": tax_w,
        "seller_cogs_raw": ws_cogs,
        "construction_kind": ConstructionKind.WORKSHOP.value,
    })

    _, sb_cogs = wh_player2.withdraw_with_accounting("timber", _q(500))
    gross_sb = 50_000
    tax_sb = 2_500
    led.transfer_atomic(3, (
        TransferSpec(MoneyFlowCategory.MARKET_TRADE, dock_acct, player_acct, _m(gross_sb), ExpenseNature.PASSIVE, "bo_sb"),
        TransferSpec(MoneyFlowCategory.TRADE_TAX, player_acct, treasury_acct, _m(tax_sb), ExpenseNature.PASSIVE, "bo_sb_tax"),
    ))
    events.append({
        "kind": "record_buy_order_delivery",
        "order_purpose_is_construction": False,
        "order_purpose_is_shipbuilding": True,
        "buyer_account": acct_row(dock_acct),
        "seller_account": acct_row(player_acct),
        "fleet_id": None,
        "city_account": acct_row(treasury_acct),
        "gov_account": acct_row(gov_acct),
        "gross_amount_raw": gross_sb,
        "city_tax_raw": tax_sb,
        "gov_tax_raw": 0,
        "seller_cogs_raw": sb_cogs,
        "construction_kind": None,
    })

    # 5) record_ship_repair & record_harbor_lighterage
    rep_amt = 12_000
    light_amt = 4_000
    led.transfer_atomic(4, (
        TransferSpec(MoneyFlowCategory.SHIP_REPAIR, t_lin, dock_acct, _m(rep_amt), ExpenseNature.PASSIVE, "rep"),
        TransferSpec(MoneyFlowCategory.HARBOR_LIGHTERAGE, t_roam, light_acct, _m(light_amt), ExpenseNature.PASSIVE, "light"),
    ))
    events.append({
        "kind": "record_ship_repair",
        "payer_account": acct_row(t_lin),
        "fleet_id": fl_a.fleet_id,
        "net_paid_raw": rep_amt,
        "revenue_transfers": [[dock_acct.account_type.value, dock_acct.entity_id, rep_amt]],
    })
    events.append({
        "kind": "record_harbor_lighterage",
        "payer_account": acct_row(t_roam),
        "fleet_id": fl_b.fleet_id,
        "net_paid_raw": light_amt,
        "revenue_transfers": [[light_acct.account_type.value, light_acct.entity_id, light_amt]],
    })

    # 6) add_ship_to_fleet (不歸零) & split_fleet + merge_fleets -> retire_fleets_for_reorg (歸檔)
    reg.add_ship_to_fleet(fl_b.fleet_id, Ship("sb2", ship_spec))
    led.transfer(4, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, t_roam, MARS_POOL_ACCOUNT, _m(200_000), ExpenseNature.PASSIVE, "buy_sb2"))
    events.append({
        "kind": "record_ship_purchase",
        "owner_account": acct_row(t_roam),
        "fleet_id": fl_b.fleet_id,
        "cost_raw": 200_000,
    })

    _, fl_a_split = reg.split_fleet(
        source_fleet_id="fl_a", new_fleet_id="fl_a_split",
        moved_ship_ids=("sa2",), default_good_cargo_space=Fraction(1, 1), current_tick=4,
    )
    events.append({
        "kind": "retire_fleets_for_reorg",
        "owner_account": acct_row(t_lin),
        "fleet_ids": ["fl_a"],
    })
    reg.merge_fleets(
        target_fleet_id="fl_a_split", source_fleet_id="fl_a",
        current_tick=4, port_min_stay_ticks=0,
    )
    events.append({
        "kind": "retire_fleets_for_reorg",
        "owner_account": acct_row(t_lin),
        "fleet_ids": ["fl_a_split", "fl_a"],
    })

    # 7) record_construction_cash / pull / direct_material_buy (CITY_LORD housing & workshop)
    led.transfer_atomic(5, (
        TransferSpec(MoneyFlowCategory.CONSTRUCTION_COST, lord_acct, MARS_POOL_ACCOUNT, _m(30_000), ExpenseNature.PASSIVE, "c_h"),
        TransferSpec(MoneyFlowCategory.CONSTRUCTION_COST, lord_acct, MARS_POOL_ACCOUNT, _m(18_000), ExpenseNature.PASSIVE, "c_w"),
    ))
    events.append({"kind": "record_construction_cash", "owner_account": acct_row(lord_acct), "cash_cost_raw": 30_000, "is_housing_construction": True})
    events.append({"kind": "record_construction_cash", "owner_account": acct_row(lord_acct), "cash_cost_raw": 18_000, "is_housing_construction": False})

    _, pull_cogs = wh_player2.withdraw_with_accounting("timber", _q(500))
    events.append({"kind": "record_construction_material_pull", "owner_account": acct_row(player_acct), "material_cost_raw": pull_cogs, "is_housing_construction": False})

    rec_cd1 = mkt.execute_construction_direct_buy(
        round_index=5, buyer_account=lord_acct, good_id="timber",
        quantity=_q(2_000), is_housing_construction=True,
    )
    events.append({
        "kind": "record_construction_direct_material_buy",
        "city_account": acct_row(city_acct),
        "buyer_account": acct_row(lord_acct),
        "trade_amount_raw": rec_cd1.quote.trade_amount.raw,
        "city_cogs_raw": rec_cd1.city_accounting_cogs_raw,
        "is_housing_construction": True,
    })
    rec_cd2 = mkt.execute_construction_direct_buy(
        round_index=5, buyer_account=lord_acct, good_id="timber",
        quantity=_q(1_000), is_housing_construction=False,
    )
    events.append({
        "kind": "record_construction_direct_material_buy",
        "city_account": acct_row(city_acct),
        "buyer_account": acct_row(lord_acct),
        "trade_amount_raw": rec_cd2.quote.trade_amount.raw,
        "city_cogs_raw": rec_cd2.city_accounting_cogs_raw,
        "is_housing_construction": False,
    })

    # 8) record_crew_wages + record_daily_fleet_capital
    cw1 = CrewWagePaymentRecord(fleet_id=fl_a_split.fleet_id, owner_account=t_lin, amount=_m(4_000))
    cw2 = CrewWagePaymentRecord(fleet_id=fl_b.fleet_id, owner_account=t_roam, amount=_m(8_000))
    led.transfer_atomic(6, (
        TransferSpec(MoneyFlowCategory.CREW_WAGE, t_lin, MARS_POOL_ACCOUNT, _m(4_000), ExpenseNature.PASSIVE, "cw1"),
        TransferSpec(MoneyFlowCategory.CREW_WAGE, t_roam, MARS_POOL_ACCOUNT, _m(8_000), ExpenseNature.PASSIVE, "cw2"),
    ))
    events.append({
        "kind": "record_crew_wages",
        "crew_payments": [
            {"fleet_id": fl_a_split.fleet_id, "owner_account": acct_row(t_lin), "amount_raw": 4_000},
            {"fleet_id": fl_b.fleet_id, "owner_account": acct_row(t_roam), "amount_raw": 8_000},
        ],
    })

    for ev in events:
        k = ev["kind"]
        if k == "record_market_buy":
            engine.record_market_buy(
                city_account=city_acct, gov_account=gov_acct, buyer_account=aid(*ev["buyer_account"]),
                fleet_id=ev["fleet_id"], trade_amount_raw=ev["trade_amount_raw"],
                city_tax_raw=ev["city_tax_raw"], gov_tax_raw=ev["gov_tax_raw"],
                city_cogs_raw=ev["city_cogs_raw"], city_tax_account=aid(*ev["city_tax_account"]),
            )
        elif k == "record_market_sell":
            engine.record_market_sell(
                city_account=city_acct, gov_account=gov_acct, seller_account=aid(*ev["seller_account"]),
                fleet_id=ev["fleet_id"], trade_amount_raw=ev["trade_amount_raw"],
                city_tax_raw=ev["city_tax_raw"], gov_tax_raw=ev["gov_tax_raw"],
                seller_cogs_raw=ev["seller_cogs_raw"], city_tax_account=aid(*ev["city_tax_account"]),
            )
        elif k == "record_buy_order_delivery":
            engine.record_buy_order_delivery(
                order_purpose_is_construction=ev["order_purpose_is_construction"],
                buyer_account=aid(*ev["buyer_account"]),
                seller_account=aid(*ev["seller_account"]),
                fleet_id=ev["fleet_id"],
                city_account=aid(*ev["city_account"]),
                gov_account=aid(*ev["gov_account"]),
                gross_amount_raw=ev["gross_amount_raw"],
                city_tax_raw=ev["city_tax_raw"],
                gov_tax_raw=ev["gov_tax_raw"],
                seller_cogs_raw=ev["seller_cogs_raw"],
                order_purpose_is_shipbuilding=ev["order_purpose_is_shipbuilding"],
                construction_kind=ev["construction_kind"],
            )
        elif k == "record_ship_repair":
            engine.record_ship_repair(
                payer_account=aid(*ev["payer_account"]), fleet_id=ev["fleet_id"], net_paid_raw=ev["net_paid_raw"],
                revenue_transfers=[(aid(r[0], r[1]), _m(r[2])) for r in ev["revenue_transfers"]],
            )
        elif k == "record_harbor_lighterage":
            engine.record_harbor_lighterage(
                payer_account=aid(*ev["payer_account"]), fleet_id=ev["fleet_id"], net_paid_raw=ev["net_paid_raw"],
                revenue_transfers=[(aid(r[0], r[1]), _m(r[2])) for r in ev["revenue_transfers"]],
            )
        elif k == "record_ship_purchase":
            engine.record_ship_purchase(owner_account=aid(*ev["owner_account"]), fleet_id=ev["fleet_id"], cost_raw=ev["cost_raw"])
        elif k == "retire_fleets_for_reorg":
            engine.retire_fleets_for_reorg(owner_account=aid(*ev["owner_account"]), fleet_ids=tuple(ev["fleet_ids"]))
        elif k == "record_construction_cash":
            engine.record_construction_cash(owner_account=aid(*ev["owner_account"]), cash_cost_raw=ev["cash_cost_raw"], is_housing_construction=ev["is_housing_construction"])
        elif k == "record_construction_material_pull":
            engine.record_construction_material_pull(owner_account=aid(*ev["owner_account"]), material_cost_raw=ev["material_cost_raw"], is_housing_construction=ev["is_housing_construction"])
        elif k == "record_construction_direct_material_buy":
            engine.record_construction_direct_material_buy(city_account=aid(*ev["city_account"]), buyer_account=aid(*ev["buyer_account"]), trade_amount_raw=ev["trade_amount_raw"], city_cogs_raw=ev["city_cogs_raw"], is_housing_construction=ev["is_housing_construction"])
        elif k == "record_crew_wages":
            engine.record_crew_wages((cw1, cw2))

    engine.record_daily_fleet_capital(cast(Any, world))
    engine.record_daily_fleet_capital(cast(Any, world))

    cash_r = engine.verify_cash_reconciliation(cast(Any, world))
    fleet_r = engine.verify_fleet_to_owner_reconciliation(cast(Any, world))
    lord_r = engine.verify_city_lord_division_reconciliation(cast(Any, world))
    assert cash_r.max_abs_diff_raw == 0
    assert fleet_r.max_abs_diff_raw == 0
    assert lord_r.max_abs_diff_raw == 0

    t_arch = {"t_lin": "regional_coastal", "t_roam": "deep_sea_bulk"}
    st_names = {"niaochuan": "鳥船"}
    m_roles = {fl_a_split.fleet_id: "staple_feeder_loop", fl_b.fleet_id: "opportunist_roamer"}

    return {
        "money_scale": MONEY_SCALE,
        "qty_scale": QTY_SCALE,
        "initial_balances": [[acct_row(a), v] for a, v in sorted(init_bals.items(), key=lambda kv: _acct_key(kv[0]))],
        "final_balances": [[acct_row(a), led.balance_of(a).raw] for a in sorted(init_bals.keys(), key=_acct_key)],
        "ship_type": ship_type_json(ship_spec),
        "city_warehouse_init_rice_raw": 50_000,
        "city_warehouse_init_rice_cost_raw": 4_000_000,
        "city_warehouse_init_timber_raw": 40_000,
        "city_warehouse_init_timber_cost_raw": 2_000_000,
        "player_wh1_init_rice_raw": 5_000,
        "player_wh1_init_rice_cost_raw": 500_000,
        "player_wh2_init_timber_raw": 2_000,
        "player_wh2_init_timber_cost_raw": 120_000,
        "fl_a_split_end_cargo": {
            gid: [fl_a_split.cargo_hold.quantity_of(gid).raw, fl_a_split.cargo_hold.total_cost_of(gid).raw, fl_a_split.cargo_hold.ex_tax_cost_raw_of(gid)]
            for gid in sorted(fl_a_split.cargo_hold.list_active_goods())
        },
        "fl_a_split_id": fl_a_split.fleet_id,
        "fl_b_end_cargo": {
            gid: [fl_b.cargo_hold.quantity_of(gid).raw, fl_b.cargo_hold.total_cost_of(gid).raw, fl_b.cargo_hold.ex_tax_cost_raw_of(gid)]
            for gid in sorted(fl_b.cargo_hold.list_active_goods())
        },
        "city_end_stocks": {g: wh_city.quantity_of(g).raw for g in ("rice", "timber")},
        "city_end_ex_tax_val_raw": wh_city.total_accounting_inventory_value_raw(),
        "player_wh1_end_rice_raw": wh_player.quantity_of("rice").raw,
        "player_wh1_end_val_raw": wh_player.total_accounting_inventory_value_raw(),
        "player_wh2_end_timber_raw": wh_player2.quantity_of("timber").raw,
        "player_wh2_end_val_raw": wh_player2.total_accounting_inventory_value_raw(),
        "events": events,
        "daily_fleet_capital_days": 2,
        "trader_archetypes": t_arch,
        "ship_type_names": st_names,
        "fleet_mandate_roles": m_roles,
        "expected_cash_max_diff": cash_r.max_abs_diff_raw,
        "expected_fleet_max_diff": fleet_r.max_abs_diff_raw,
        "expected_lord_div_max_diff": lord_r.max_abs_diff_raw,
        "expected_retired_t_lin": _bucket_exact_to_json(engine.retired_fleet_bucket_of(t_lin), MONEY_SCALE),
        "expected_fl_b_bucket": _bucket_exact_to_json(engine.fleet_bucket_of(fl_b.fleet_id), MONEY_SCALE),
        "expected_lord_ws_bucket": _bucket_exact_to_json(engine._city_lord_workshop_buckets.get(lord_acct, PnLBucket()), MONEY_SCALE, include_extended=True),  # noqa: SLF001
        "expected_lord_housing_bucket": _bucket_exact_to_json(engine._city_lord_housing_buckets.get(lord_acct, PnLBucket()), MONEY_SCALE, include_extended=True),  # noqa: SLF001
        "expected_summary": _export_exact_summary_oracle(
            engine, world, trader_archetypes=t_arch, ship_type_names=st_names, fleet_mandate_roles=m_roles
        ),
    }


def _build_section3_shipbuilding_pcrl_and_errors() -> dict[str, Any]:
    chart = _make_chart()
    ship_spec = _make_ship_spec()
    led = Ledger(money_scale=MONEY_SCALE)
    city_acct = aid("city", "quanzhou")
    gov_acct = aid("gov", "ming")
    dock_acct = aid("dockyard", "quanzhou")
    t1 = aid("player", "p_sb")
    for ac, bal in [(city_acct, 5_000_000), (gov_acct, 500_000), (dock_acct, 500_000), (t1, 3_000_000)]:
        led.register_account(ac, _m(bal))

    wh_city = Warehouse(WarehouseId(WarehouseOwnerType.CITY, "quanzhou", "quanzhou"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_city.deposit_with_total_cost("timber", _q(10_000), _m(800_000), accounting_cost_raw=800_000)
    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    fl_pend = reg.create_fleet("fl_pend", owner_account=t1, port_id="quanzhou", ships=(Ship("sp1", ship_spec),), sea_chart=chart)
    reg.create_fleet("fl_gone", owner_account=t1, port_id="quanzhou", ships=(Ship("sp2", ship_spec),), sea_chart=chart)
    fl_new = reg.create_fleet("fl_new", owner_account=t1, port_id="quanzhou", ships=(Ship("sp3", ship_spec),), sea_chart=chart)

    world = _MockAccWorld(ledger=led, city_accounts={"quanzhou": city_acct}, warehouses=[wh_city], fleet_registry=reg)
    engine = AccountingEngine(money_scale=MONEY_SCALE, qty_scale=QTY_SCALE)
    engine.capture_initial_baselines(cast(Any, world))

    events: list[dict[str, Any]] = []

    led.transfer(1, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, t1, dock_acct, _m(300_000), ExpenseNature.PASSIVE, "sb_p1"))
    events.append({"kind": "record_shipbuilding_prepayment", "buyer_account": acct_row(t1), "target_fleet_id": "fl_pend", "dockyard_account": acct_row(dock_acct), "amount_raw": 300_000})

    _, d_cogs = wh_city.withdraw_with_accounting("timber", _q(500))
    led.transfer(1, TransferSpec(MoneyFlowCategory.MARKET_TRADE, dock_acct, city_acct, _m(40_000), ExpenseNature.PASSIVE, "sy_dir"))
    events.append({"kind": "record_shipyard_direct_material_buy", "city_account": acct_row(city_acct), "buyer_account": acct_row(dock_acct), "trade_amount_raw": 40_000, "city_cogs_raw": d_cogs})

    led.transfer(2, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, dock_acct, t1, _m(240_000), ExpenseNature.PASSIVE, "sb_ref1"))
    events.append({"kind": "record_shipbuilding_cancellation", "buyer_account": acct_row(t1), "capex_fleet_id": "fl_pend", "dockyard_account": acct_row(dock_acct), "prepaid_raw": 300_000, "refund_raw": 240_000, "sunk_loss_raw": 60_000})

    led.transfer(2, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, t1, dock_acct, _m(150_000), ExpenseNature.PASSIVE, "sb_p2"))
    events.append({"kind": "record_shipbuilding_prepayment", "buyer_account": acct_row(t1), "target_fleet_id": "fl_gone", "dockyard_account": acct_row(dock_acct), "amount_raw": 150_000})
    reg.merge_fleets(target_fleet_id=fl_pend.fleet_id, source_fleet_id="fl_gone", current_tick=2, port_min_stay_ticks=0)
    events.append({"kind": "retire_fleets_for_reorg", "owner_account": acct_row(t1), "fleet_ids": ["fl_gone"]})
    led.transfer(3, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, dock_acct, t1, _m(150_000), ExpenseNature.PASSIVE, "sb_ref2"))
    events.append({"kind": "record_shipbuilding_cancellation", "buyer_account": acct_row(t1), "capex_fleet_id": "fl_gone", "dockyard_account": acct_row(dock_acct), "prepaid_raw": 150_000, "refund_raw": 150_000, "sunk_loss_raw": 0})

    led.transfer(3, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, t1, dock_acct, _m(220_000), ExpenseNature.PASSIVE, "sb_p3"))
    events.append({"kind": "record_shipbuilding_prepayment", "buyer_account": acct_row(t1), "target_fleet_id": None, "dockyard_account": acct_row(dock_acct), "amount_raw": 220_000})
    led.transfer(3, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, dock_acct, MARS_POOL_ACCOUNT, _m(15_000), ExpenseNature.PASSIVE, "sb_ord"))
    events.append({"kind": "record_shipbuilding_ordnance_cost", "dockyard_account": acct_row(dock_acct), "cost_raw": 15_000})
    led.transfer(4, TransferSpec(MoneyFlowCategory.SHIP_PURCHASE, dock_acct, city_acct, _m(12_000), ExpenseNature.PASSIVE, "sb_split"))
    events.append({"kind": "record_shipbuilding_margin_split", "dockyard_account": acct_row(dock_acct), "recipient_account": acct_row(city_acct), "amount_raw": 12_000})
    events.append({"kind": "reattribute_shipbuilding_capex_to_fleet", "owner_account": acct_row(t1), "from_fleet_id": None, "to_fleet_id": fl_new.fleet_id, "amount_raw": 220_000})

    for ev in events:
        k = ev["kind"]
        if k == "record_shipbuilding_prepayment":
            engine.record_shipbuilding_prepayment(buyer_account=aid(*ev["buyer_account"]), target_fleet_id=ev["target_fleet_id"], dockyard_account=aid(*ev["dockyard_account"]), amount_raw=ev["amount_raw"])
        elif k == "record_shipyard_direct_material_buy":
            engine.record_shipyard_direct_material_buy(city_account=aid(*ev["city_account"]), buyer_account=aid(*ev["buyer_account"]), trade_amount_raw=ev["trade_amount_raw"], city_cogs_raw=ev["city_cogs_raw"])
        elif k == "record_shipbuilding_cancellation":
            engine.record_shipbuilding_cancellation(buyer_account=aid(*ev["buyer_account"]), capex_fleet_id=ev["capex_fleet_id"], dockyard_account=aid(*ev["dockyard_account"]), prepaid_raw=ev["prepaid_raw"], refund_raw=ev["refund_raw"], sunk_loss_raw=ev["sunk_loss_raw"])
        elif k == "retire_fleets_for_reorg":
            engine.retire_fleets_for_reorg(owner_account=aid(*ev["owner_account"]), fleet_ids=tuple(ev["fleet_ids"]))
        elif k == "record_shipbuilding_ordnance_cost":
            engine.record_shipbuilding_ordnance_cost(dockyard_account=aid(*ev["dockyard_account"]), cost_raw=ev["cost_raw"])
        elif k == "record_shipbuilding_margin_split":
            engine.record_shipbuilding_margin_split(dockyard_account=aid(*ev["dockyard_account"]), recipient_account=aid(*ev["recipient_account"]), amount_raw=ev["amount_raw"])
        elif k == "reattribute_shipbuilding_capex_to_fleet":
            engine.reattribute_shipbuilding_capex_to_fleet(owner_account=aid(*ev["owner_account"]), from_fleet_id=ev["from_fleet_id"], to_fleet_id=ev["to_fleet_id"], amount_raw=ev["amount_raw"])

    cash_r = engine.verify_cash_reconciliation(cast(Any, world))
    fleet_r = engine.verify_fleet_to_owner_reconciliation(cast(Any, world))
    assert cash_r.max_abs_diff_raw == 0
    assert fleet_r.max_abs_diff_raw == 0

    return {
        "money_scale": MONEY_SCALE,
        "qty_scale": QTY_SCALE,
        "initial_balances": [[acct_row(a), b] for a, b in [(city_acct, 5_000_000), (gov_acct, 500_000), (dock_acct, 500_000), (t1, 3_000_000)]],
        "final_balances": [[acct_row(a), led.balance_of(a).raw] for a in (city_acct, dock_acct, gov_acct, t1)],
        "city_init_timber_raw": 10_000,
        "city_init_timber_cost_raw": 800_000,
        "city_end_timber_raw": wh_city.quantity_of("timber").raw,
        "city_end_val_raw": wh_city.total_accounting_inventory_value_raw(),
        "ship_type": ship_type_json(ship_spec),
        "events": events,
        "expected_cash_max_diff": cash_r.max_abs_diff_raw,
        "expected_fleet_max_diff": fleet_r.max_abs_diff_raw,
        "expected_dockyard_bucket": _bucket_exact_to_json(engine.account_bucket_of(dock_acct), MONEY_SCALE),
        "expected_t1_bucket": _bucket_exact_to_json(engine.account_bucket_of(t1), MONEY_SCALE),
        "expected_fl_new_bucket": _bucket_exact_to_json(engine.fleet_bucket_of("fl_new"), MONEY_SCALE),
        "expected_t1_retired_bucket": _bucket_exact_to_json(engine.retired_fleet_bucket_of(t1), MONEY_SCALE),
    }


def _build_section4_settlement_and_large_transfer() -> dict[str, Any]:
    led = Ledger(money_scale=MONEY_SCALE)
    city_acct = aid("city", "quanzhou")
    lord_acct = aid("city_lord", "quanzhou")
    treasury_acct = aid("city_treasury", "quanzhou")
    player_acct = aid("player", "p1")
    for ac, b in [(city_acct, 5_000_000), (lord_acct, 1_000_000), (treasury_acct, 200_000), (player_acct, 800_000)]:
        led.register_account(ac, _m(b))

    wh_city = Warehouse(WarehouseId(WarehouseOwnerType.CITY, "quanzhou", "quanzhou"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_city.deposit_with_total_cost("rice", _q(30_000), _m(2_400_000), accounting_cost_raw=2_400_000)
    wh_city.deposit_with_total_cost("timber", _q(20_000), _m(1_000_000), accounting_cost_raw=1_000_000)
    wh_player = Warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_player.deposit_with_total_cost("timber", _q(5_000), _m(250_000), accounting_cost_raw=250_000)

    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    world = _MockAccWorld(ledger=led, city_accounts={"quanzhou": city_acct}, warehouses=[wh_city, wh_player], fleet_registry=reg)
    eng_fast = AccountingEngine(
        money_scale=MONEY_SCALE, qty_scale=QTY_SCALE,
        housing_standard_capex_raw=100_000, housing_standard_beds=40,
        workshop_standard_capex_by_tier_raw={1: 80_000, 2: 120_000, 3: 180_000},
    )
    eng_fast.capture_initial_baselines(cast(Any, world))

    locked_prices = {"rice": Fraction(105, 1), "timber": Fraction(60, 1), "silk": Fraction(220, 1), "furniture": Fraction(150, 1)}
    per_capita = {ResidentClass.POOR: {"rice": Fraction(1, 2)}, ResidentClass.MIDDLE: {"rice": Fraction(1, 1)}}
    pops = {ResidentClass.POOR: 40, ResidentClass.MIDDLE: 20}
    rents_by_class = {ResidentClass.POOR: Fraction(2, 1), ResidentClass.MIDDLE: Fraction(5, 1)}

    ws_specs = (
        WorkshopSettlementSpec(
            workshop_id="ws_lord_t2", owner_account=lord_acct, warehouse_id=wh_city.warehouse_id,
            worker_class=ResidentClass.MIDDLE, locked_workers=6, max_workers=8,
            output_good_id="furniture", full_output_qty=_q(4_000),
            full_input_demands=(("timber", _q(2_000)),),
            is_mothballed=False, recipe_id="make_furniture", tier=2,
        ),
        WorkshopSettlementSpec(
            workshop_id="ws_city_t1", owner_account=city_acct, warehouse_id=wh_city.warehouse_id,
            worker_class=ResidentClass.POOR, locked_workers=5, max_workers=6,
            output_good_id="silk", full_output_qty=_q(2_000),
            full_input_demands=(("timber", _q(1_000)),),
            is_mothballed=False, recipe_id="weave_silk", tier=1,
        ),
        WorkshopSettlementSpec(
            workshop_id="ws_player_t3", owner_account=player_acct, warehouse_id=wh_player.warehouse_id,
            worker_class=ResidentClass.MIDDLE, locked_workers=4, max_workers=6,
            output_good_id="furniture", full_output_qty=_q(2_000),
            full_input_demands=(("timber", _q(1_000)),),
            is_mothballed=False, recipe_id="make_furniture_p", tier=3,
        ),
    )
    h_occ = (
        HousingOccupancySpec(
            owner_account=lord_acct,
            residents_by_class=((ResidentClass.POOR, 40), (ResidentClass.MIDDLE, 20)),
            zone_residents_by_class=(
                (HousingZoneRing.INNER_CORE.value, ((ResidentClass.MIDDLE, 20),), 1, 40),
                (HousingZoneRing.CITY_OUTER.value, ((ResidentClass.POOR, 30),), 1, 40),
                (HousingZoneRing.SUBURB.value, ((ResidentClass.POOR, 10),), 1, 40),
            ),
        ),
    )
    lr_specs = (
        DailyLandRentChargeSpec(
            owner_account=lord_acct,
            recipient_account=treasury_acct,
            housing_charges_by_zone=(
                (HousingZoneRing.INNER_CORE.value, _m(3_000), 1, 40),
                (HousingZoneRing.CITY_OUTER.value, _m(2_000), 1, 40),
                (HousingZoneRing.SUBURB.value, _m(1_000), 1, 40),
            ),
            workshop_charges_by_tier=((2, _m(4_000), 1),),
        ),
        DailyLandRentChargeSpec(
            owner_account=player_acct,
            recipient_account=treasury_acct,
            housing_charges_by_zone=(),
            workshop_charges_by_tier=((3, _m(2_000), 1),),
        ),
    )

    rep = run_daily_settlement(
        round_index=1,
        ledger=led,
        city_account=city_acct,
        city_warehouse=wh_city,
        warehouses={wh_city.warehouse_id: wh_city, wh_player.warehouse_id: wh_player},
        locked_populations=pops,
        per_capita_consumption=per_capita,
        locked_market_prices=locked_prices,
        workshops=ws_specs,
        wages_by_class={ResidentClass.POOR: Fraction(10, 1), ResidentClass.MIDDLE: Fraction(25, 1)},
        housing_occupancies=h_occ,
        rents_by_class=rents_by_class,
        land_rent_charges=lr_specs,
        construction_pull_callback=None,
    )
    eng_fast.record_city_daily_settlement(
        city_id="quanzhou", city_account=city_acct, settlement=rep, locked_market_prices=locked_prices
    )

    eng_fallback = AccountingEngine(
        money_scale=MONEY_SCALE, qty_scale=QTY_SCALE,
        housing_standard_capex_raw=100_000, housing_standard_beds=40,
        workshop_standard_capex_by_tier_raw={1: 80_000, 2: 120_000, 3: 180_000},
    )
    eng_fallback._initial_inventory_raw = dict(eng_fast._initial_inventory_raw)  # noqa: SLF001
    rep_fb = SettlementReport(
        round_index=rep.round_index,
        resident_records=rep.resident_records,
        workshop_records=rep.workshop_records,
        rent_payments=rep.rent_payments,
        money_conservation=rep.money_conservation,
        inventory_conservation=rep.inventory_conservation,
        total_resident_payment_raw=rep.total_resident_payment_raw,
        total_resident_accounting_cogs_raw=rep.total_resident_accounting_cogs_raw,
        workshop_group_summaries=(),
        land_rent_records=rep.land_rent_records,
        housing_rent_by_owner_zone_raw=rep.housing_rent_by_owner_zone_raw,
    )
    eng_fallback.record_city_daily_settlement(
        city_id="quanzhou", city_account=city_acct, settlement=rep_fb, locked_market_prices=locked_prices
    )

    cash_r = eng_fast.verify_cash_reconciliation(cast(Any, world))
    lord_r = eng_fast.verify_city_lord_division_reconciliation(cast(Any, world))
    assert cash_r.max_abs_diff_raw == 0
    assert lord_r.max_abs_diff_raw == 0

    # Large >2^63 intermediate internal transfer valuation test
    eng_huge = AccountingEngine(money_scale=MONEY_SCALE, qty_scale=QTY_SCALE)
    huge_out_qty = 500_000_000_000_000  # 5e14 * 1000003 * 100 > 2^63!
    huge_in_qty = 200_000_000_000_000
    huge_prices = {"silk": Fraction(1_000_003, 7), "timber": Fraction(500_001, 11)}
    huge_rep_dict = {
        "total_resident_payment_raw": 0,
        "total_resident_accounting_cogs_raw": 0,
        "resident_records": [],
        "rent_payments": [],
        "housing_rent_by_owner_zone_raw": [],
        "land_rent_records": [],
        "workshop_group_summaries": [
            {
                "owner_account": acct_row(city_acct),
                "recipe_id": "huge_silk",
                "output_good_id": "silk",
                "workshop_days": 1,
                "producing_days": 1,
                "output_qty_raw": huge_out_qty,
                "material_cost_raw": 0,
                "wages_paid_raw": 100,
                "locked_worker_days": 1,
                "max_worker_days": 1,
                "inputs_consumed_raw": [["timber", huge_in_qty]],
                "tier": 1,
                "market_settled": False,
                "market_output_revenue_raw": 0,
                "market_input_cost_raw": 0,
                "city_warehouse_input_cogs_raw": 0,
                "workshop_land_rent_raw": 0,
                "capitalized_wages_raw": 0,
                "capitalized_land_rent_raw": 0,
            }
        ],
        "workshop_records": [],
    }
    huge_expected_out_val = (huge_out_qty * huge_prices["silk"].numerator * MONEY_SCALE) // (
        huge_prices["silk"].denominator * QTY_SCALE
    )
    huge_expected_in_val = (huge_in_qty * huge_prices["timber"].numerator * MONEY_SCALE) // (
        huge_prices["timber"].denominator * QTY_SCALE
    )

    # 序列化 settlement_report 與 Settlement.gd 回傳完全相同結構供 GDScript 直接餵入
    rep_gd_dict = {
        "round_index": rep.round_index,
        "total_resident_payment_raw": rep.total_resident_payment_raw,
        "total_resident_accounting_cogs_raw": rep.total_resident_accounting_cogs_raw,
        "resident_records": [
            {"payment": r.payment.raw, "accounting_cogs_raw": r.accounting_cogs_raw}
            for r in rep.resident_records
        ],
        "rent_payments": [[acct_row(a), m.raw] for a, m in rep.rent_payments],
        "housing_rent_by_owner_zone_raw": [
            [acct_row(a), zr, r_raw, bcnt, bbed]
            for a, zr, r_raw, bcnt, bbed in rep.housing_rent_by_owner_zone_raw
        ],
        "land_rent_records": [
            {
                "owner_account": acct_row(lr.owner_account),
                "recipient_account": acct_row(lr.recipient_account),
                "housing_land_rent_raw": lr.housing_land_rent_raw,
                "workshop_land_rent_raw": lr.workshop_land_rent_raw,
                "housing_land_rent_by_zone_raw": [list(t) for t in lr.housing_land_rent_by_zone_raw],
                "workshop_land_rent_by_tier_raw": [list(t) for t in lr.workshop_land_rent_by_tier_raw],
            }
            for lr in rep.land_rent_records
        ],
        "workshop_group_summaries": [
            {
                "owner_account": acct_row(gs.owner_account),
                "recipe_id": gs.recipe_id,
                "output_good_id": gs.output_good_id,
                "workshop_days": gs.workshop_days,
                "producing_days": gs.producing_days,
                "output_qty_raw": gs.output_qty_raw,
                "material_cost_raw": gs.material_cost_raw,
                "wages_paid_raw": gs.wages_paid_raw,
                "locked_worker_days": gs.locked_worker_days,
                "max_worker_days": gs.max_worker_days,
                "inputs_consumed_raw": [[g, q] for g, q in gs.inputs_consumed_raw],
                "tier": gs.tier,
                "market_settled": gs.market_settled,
                "market_output_revenue_raw": gs.market_output_revenue_raw,
                "market_input_cost_raw": gs.market_input_cost_raw,
                "city_warehouse_input_cogs_raw": gs.city_warehouse_input_cogs_raw,
                "workshop_land_rent_raw": gs.workshop_land_rent_raw,
                "capitalized_wages_raw": gs.capitalized_wages_raw,
                "capitalized_land_rent_raw": gs.capitalized_land_rent_raw,
            }
            for gs in rep.workshop_group_summaries
        ],
        "workshop_records": [
            {
                "workshop_id": wr.workshop_id,
                "output_good_id": wr.output_good_id,
                "output_quantity": wr.output_quantity.raw,
                "inputs_consumed": [[g, q.raw] for g, q in wr.inputs_consumed],
                "material_cost": wr.material_cost.raw,
                "wages_paid": wr.wages_paid.raw,
                "locked_workers": wr.locked_workers,
                "recipe_id": wr.recipe_id,
                "owner_account": acct_row(wr.owner_account) if wr.owner_account is not None else None,
                "max_workers": wr.max_workers,
                "is_mothballed": wr.is_mothballed,
                "tier": wr.tier,
                "market_settled": wr.market_settled,
                "market_output_revenue_raw": wr.market_output_revenue_raw,
                "market_input_cost_raw": wr.market_input_cost_raw,
                "city_warehouse_input_cogs_raw": wr.city_warehouse_input_cogs_raw,
                "workshop_land_rent_raw": wr.workshop_land_rent_raw,
                "capitalized_wages_raw": wr.capitalized_wages_raw,
                "capitalized_land_rent_raw": wr.capitalized_land_rent_raw,
            }
            for wr in rep.workshop_records
        ],
    }

    return {
        "money_scale": MONEY_SCALE,
        "qty_scale": QTY_SCALE,
        "housing_standard_capex_raw": 100_000,
        "housing_standard_beds": 40,
        "workshop_standard_capex_by_tier_raw": {"1": 80_000, "2": 120_000, "3": 180_000},
        "initial_balances": [[acct_row(a), b] for a, b in [(city_acct, 5_000_000), (lord_acct, 1_000_000), (treasury_acct, 200_000), (player_acct, 800_000)]],
        "final_balances": [[acct_row(a), led.balance_of(a).raw] for a in (city_acct, lord_acct, player_acct, treasury_acct)],
        "city_init_rice_raw": 30_000,
        "city_init_rice_cost_raw": 2_400_000,
        "city_init_timber_raw": 20_000,
        "city_init_timber_cost_raw": 1_000_000,
        "player_init_timber_raw": 5_000,
        "player_init_timber_cost_raw": 250_000,
        "city_end_val_raw": wh_city.total_accounting_inventory_value_raw(),
        "player_end_val_raw": wh_player.total_accounting_inventory_value_raw(),
        "locked_prices": {g: bf_pair(p) for g, p in sorted(locked_prices.items())},
        "settlement_report": rep_gd_dict,
        "expected_fast_summary": _export_exact_summary_oracle(eng_fast, world),
        "expected_fallback_summary": _export_exact_summary_oracle(eng_fallback, world),
        "huge_transfer": {
            "city_account": acct_row(city_acct),
            "report": huge_rep_dict,
            "prices": {g: bf_pair(p) for g, p in sorted(huge_prices.items())},
            "expected_output_val_raw": huge_expected_out_val,
            "expected_input_cost_raw": huge_expected_in_val,
        },
    }


def build_golden() -> dict[str, Any]:
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "pure_format_cases": _build_section1_pure_format(),
        "events_and_fleet_reorg": _build_section2_events_and_fleet_reorg(),
        "shipbuilding_pcrl_and_errors": _build_section3_shipbuilding_pcrl_and_errors(),
        "settlement_groups_and_large_transfer": _build_section4_settlement_and_large_transfer(),
    }


def main() -> int:
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(build_golden(), sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
    OUTPUT_PATH.write_bytes(text.encode("utf-8"))
    print(f"已寫出 {OUTPUT_PATH}（{len(text)} 位元組）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
