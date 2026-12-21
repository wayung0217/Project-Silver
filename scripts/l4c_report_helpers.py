"""《白銀世紀》L4C 動態造船、建材全鏈路歸因與船供工坊對帳／報表共用萃取工具。

設計規範：
- 嚴禁硬編碼任何 `ship_type_id`、`city_id`、`good_id` 或 `recipe_id` 字串，
  全程由 `bundle`（`goods` / `recipes` / `ship_types` / `world_map.cities`）與 `world` 動態推導。
- 每日觀察 `L4CDailyMaterialObserver.observe_day` 僅於日結算結束後執行一次，O(追蹤建材數 × 產地港數)，絕不在每小時 tick 執行掃描。
- 分離計算修船 vs 造船之 `AccountType.DOCKYARD` 錢包對帳與含 `shipbuilding_consumed` 之全球貨物守恆檢核。
"""

from __future__ import annotations

import math
from collections.abc import Mapping
from typing import TYPE_CHECKING, Any

from silver_sim.ledger import AccountType
from silver_sim.pricing import PriceBand
from silver_sim.shipbuilding import (
    ShipbuildingManager,
    ShipbuildingOrder,
    ShipbuildingStatus,
    ShipyardTier,
)

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld, WorldDailySettlementReport
    from silver_sim.world_data import BuiltWorld, WorldDataBundle

PERCENT_MULTIPLIER = 100.0
DAYS_PER_YEAR_DISPLAY = 360
P90_QUANTILE_NUM = 9
P90_QUANTILE_DEN = 10
QTY_ROUND_DIGITS = 2
MONEY_ROUND_DIGITS = 2
PCT_ROUND_DIGITS = 1
DAYS_ROUND_DIGITS = 1
SHIP_SUPPLY_GOOD_CATEGORY = "ship_supply"


def _round_ratio_pct(numerator: int | float, denominator: int | float) -> float | None:
    if denominator <= 0:
        return None
    return round((float(numerator) * PERCENT_MULTIPLIER) / float(denominator), PCT_ROUND_DIGITS)


def _wait_stats(samples: list[int]) -> dict[str, int | float | None]:
    """計算五段等待天數 `{count, avg, p90, max}`，空樣本回傳 `None` 以相容 N/A。"""
    n = len(samples)
    if n == 0:
        return {"count": 0, "avg": None, "p90": None, "max": None}
    ordered = sorted(samples)
    p90_idx = min(
        n - 1,
        max(0, math.ceil((n * P90_QUANTILE_NUM) / P90_QUANTILE_DEN) - 1),
    )
    return {
        "count": n,
        "avg": round(sum(ordered) / float(n), DAYS_ROUND_DIGITS),
        "p90": round(float(ordered[p90_idx]), DAYS_ROUND_DIGITS),
        "max": ordered[-1],
    }


def _order_missing_physical_materials(order: ShipbuildingOrder) -> tuple[str, ...]:
    return tuple(
        gid
        for gid in order.physical_required_raw
        if order.remaining_material_raw(gid) > 0
    )


class L4CDailyMaterialObserver:
    """日結算維度的建材產消、產地緊缺／爆倉與船供工坊演變輕量觀測器。"""

    def __init__(self, built: BuiltWorld) -> None:
        bundle = built.bundle
        world = built.world
        sbm = world.shipbuilding_manager
        active_good_ids = {g.good_id for g in bundle.goods if g.active_in_simulation}
        if sbm is not None:
            self.physical_material_good_ids: tuple[str, ...] = tuple(
                sorted(sbm.physical_material_good_ids)
            )
        else:
            self.physical_material_good_ids = tuple(
                sorted(
                    {
                        gid
                        for st in bundle.ship_types
                        for gid in st.build_materials
                        if gid in active_good_ids
                    }
                )
            )
        self.ship_supply_good_ids: tuple[str, ...] = tuple(
            sorted(
                g.good_id
                for g in bundle.goods
                if g.active_in_simulation and g.category == SHIP_SUPPLY_GOOD_CATEGORY
            )
        )
        self.tracked_goods: tuple[str, ...] = tuple(
            sorted(set(self.physical_material_good_ids) | set(self.ship_supply_good_ids))
        )
        self._tracked_goods_set: frozenset[str] = frozenset(self.tracked_goods)

        self.initial_workshops_by_city_good: dict[tuple[str, str], int] = {}
        self.initial_workshops_by_good: dict[str, int] = {
            gid: 0 for gid in self.tracked_goods
        }
        origin_map: dict[str, tuple[str, ...]] = {}
        spec_by_city: dict[str, frozenset[str]] = {
            c.city_id: frozenset(c.specialty_goods) for c in bundle.world_map.cities
        }
        all_city_ids = world.list_city_ids()
        for gid in self.tracked_goods:
            orig_set: set[str] = {
                cid for cid, specs in spec_by_city.items() if gid in specs
            }
            for cid in all_city_ids:
                sim = world.get_city(cid)
                cnt = sum(1 for ws in sim.workshops if ws.output_good_id == gid)
                if cnt > 0:
                    self.initial_workshops_by_city_good[(cid, gid)] = cnt
                    self.initial_workshops_by_good[gid] += cnt
                    orig_set.add(cid)
            origin_map[gid] = tuple(sorted(orig_set))
        self.origin_cities_by_good: dict[str, tuple[str, ...]] = origin_map

        self.days_observed: int = 0
        self.max_global_goods_imbalance_raw: int = 0
        self.produced_raw: dict[str, int] = {gid: 0 for gid in self.tracked_goods}
        self.non_shipbuilding_consumed_raw: dict[str, int] = {
            gid: 0 for gid in self.tracked_goods
        }
        self.shipbuilding_consumed_raw: dict[str, int] = {
            gid: 0 for gid in self.tracked_goods
        }
        self.origin_total_days: dict[str, int] = {gid: 0 for gid in self.tracked_goods}
        self.origin_tight_days: dict[str, int] = {gid: 0 for gid in self.tracked_goods}
        self.origin_glut_days: dict[str, int] = {gid: 0 for gid in self.tracked_goods}

    def observe_day(
        self, world: MultiCityWorld, ds: WorldDailySettlementReport
    ) -> None:
        """於每日世界日結算後呼叫一次，累加產消、產地帶數天數與貨物守恆紅線。"""
        for rec in ds.global_goods_conservation.records:
            self.max_global_goods_imbalance_raw = max(
                self.max_global_goods_imbalance_raw,
                abs(rec.imbalance.raw),
            )
            gid = rec.good_id
            if gid in self._tracked_goods_set:
                self.produced_raw[gid] += rec.produced.raw
                self.non_shipbuilding_consumed_raw[gid] += (
                    rec.resident_consumed.raw
                    + rec.workshop_consumed.raw
                    + rec.construction_consumed.raw
                    + rec.official_procurement_consumed.raw
                    + rec.armory_equipped_consumed.raw
                    + rec.combat_lost_or_sunk_goods.raw
                )
                self.shipbuilding_consumed_raw[gid] += rec.shipbuilding_consumed.raw

        for gid in self.tracked_goods:
            for cid in self.origin_cities_by_good.get(gid, ()):
                self.origin_total_days[gid] += 1
                band = world.get_city(cid).market.current_band(gid)
                if band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE):
                    self.origin_tight_days[gid] += 1
                elif band is PriceBand.BAND_4_GLUT:
                    self.origin_glut_days[gid] += 1

        self.days_observed += 1


def compute_dockyard_repair_and_shipbuilding_reconcile(
    *,
    dockyard_wallet_total_raw: int,
    ship_repair_paid_total_raw: int,
    ship_repair_split_received_total_raw: int,
    ship_repair_dockyard_inflow_raw: int,
    hrm_total_cost_raw: int,
    hrm_split_received_raw: int,
    hrm_dockyard_received_raw: int,
    sbm: ShipbuildingManager | None,
    sb_ledger_prepaid_raw: int,
    sb_ledger_refund_raw: int,
    sb_ledger_ordnance_raw: int,
    sb_ledger_direct_buy_raw: int,
    sb_ledger_buy_order_raw: int,
    sb_ledger_margin_split_raw: int,
) -> tuple[int, int]:
    """將 `AccountType.DOCKYARD` 錢包拆開對帳修船流入與雙向造船收支，回傳 `(repair_diff, shipbuilding_diff)`。"""
    if sbm is None or not sbm.enabled:
        ship_repair_diff = (
            abs(ship_repair_paid_total_raw - hrm_total_cost_raw)
            + abs(ship_repair_paid_total_raw - hrm_split_received_raw)
            + abs(dockyard_wallet_total_raw - ship_repair_dockyard_inflow_raw)
            + abs(dockyard_wallet_total_raw - hrm_dockyard_received_raw)
        )
    else:
        ship_repair_diff = (
            abs(ship_repair_paid_total_raw - hrm_total_cost_raw)
            + abs(ship_repair_paid_total_raw - hrm_split_received_raw)
            + abs(ship_repair_dockyard_inflow_raw - hrm_dockyard_received_raw)
        )

    if sbm is None:
        shipbuilding_diff = (
            abs(sb_ledger_prepaid_raw)
            + abs(sb_ledger_refund_raw)
            + abs(sb_ledger_ordnance_raw)
            + abs(sb_ledger_direct_buy_raw)
            + abs(sb_ledger_buy_order_raw)
            + abs(sb_ledger_margin_split_raw)
        )
    else:
        tel = sbm.telemetry
        expected_dockyard_total_raw = (
            hrm_dockyard_received_raw + tel.dockyard_wallet_expected_net_raw
        )
        shipbuilding_diff = (
            abs(dockyard_wallet_total_raw - expected_dockyard_total_raw)
            + abs(sb_ledger_prepaid_raw - tel.total_prepaid_raw)
            + abs(sb_ledger_refund_raw - tel.total_refunded_raw)
            + abs(sb_ledger_ordnance_raw - tel.total_ordnance_outflow_raw)
            + abs(sb_ledger_direct_buy_raw - tel.total_direct_buy_outflow_raw)
            + abs(sb_ledger_buy_order_raw - tel.total_buy_order_outflow_raw)
            + abs(sb_ledger_margin_split_raw - tel.total_margin_split_outflow_raw)
        )

    return (ship_repair_diff, shipbuilding_diff)


def build_l4c_report_payload(
    *,
    bundle: WorldDataBundle,
    built: BuiltWorld,
    observer: L4CDailyMaterialObserver,
    shipbuilding_cash_reconcile_diff_raw: int,
    current_day: int | None = None,
) -> dict[str, Any]:
    """產出 L4C 三項硬紅線與 Scorecard 第八組 A / B / C 完整純數據字典。"""
    world = built.world
    ledger = built.ledger
    rules = bundle.rules
    m_scale = float(rules.money_scale)
    q_scale = float(rules.qty_scale)
    resolved_day = world.current_day if current_day is None else current_day
    goods_by_id = bundle.goods_by_id()
    cities_by_id = bundle.cities_by_id()
    recipes_by_out = bundle.recipes_by_output_good()

    dockyard_wallet_total_raw = sum(
        ledger.balance_of(acct).raw for acct in built.dockyard_accounts.values()
    )
    sbm = world.shipbuilding_manager
    tel = sbm.telemetry if sbm is not None else None
    phys_goods = observer.physical_material_good_ids

    # 造船消耗全球貨物對帳
    tel_phys_consumed_raw = (
        sum(tel.direct_buy_by_good_raw.values()) + sum(tel.buy_order_by_good_raw.values())
        if tel is not None
        else 0
    )
    obs_phys_consumed_raw = sum(
        observer.shipbuilding_consumed_raw.get(gid, 0) for gid in phys_goods
    )
    sb_goods_conservation_diff = max(
        observer.max_global_goods_imbalance_raw,
        abs(tel_phys_consumed_raw - obs_phys_consumed_raw),
    )

    all_orders = sbm.list_orders() if sbm is not None else ()
    open_status_set = frozenset(
        {
            ShipbuildingStatus.PENDING,
            ShipbuildingStatus.GATHERING_MATERIALS,
            ShipbuildingStatus.WAITING_SLIPWAY,
            ShipbuildingStatus.BUILDING,
            ShipbuildingStatus.READY_FOR_PICKUP,
        }
    )

    status_counts_total: dict[str, int] = {st.value: 0 for st in ShipbuildingStatus}
    status_counts_by_port: dict[str, dict[str, int]] = {
        c.city_id: {st.value: 0 for st in ShipbuildingStatus}
        for c in bundle.world_map.cities
    }
    status_counts_by_tier: dict[str, dict[str, int]] = {
        t.value: {st.value: 0 for st in ShipbuildingStatus} for t in ShipyardTier
    }
    open_missing_orders_by_good: dict[str, int] = {gid: 0 for gid in phys_goods}
    open_shortfall_raw_by_good: dict[str, int] = {gid: 0 for gid in phys_goods}
    stalled_over_90d_count = 0
    long_gather_thresh = (
        sbm.config.long_gather_warning_days if sbm is not None else 0
    )

    for order in all_orders:
        st_val = order.status.value
        status_counts_total[st_val] = status_counts_total.get(st_val, 0) + 1
        if order.port_id in status_counts_by_port:
            status_counts_by_port[order.port_id][st_val] = (
                status_counts_by_port[order.port_id].get(st_val, 0) + 1
            )
        if sbm is not None:
            tier_val = sbm.facility_of(order.port_id).tier.value
            status_counts_by_tier[tier_val][st_val] = (
                status_counts_by_tier[tier_val].get(st_val, 0) + 1
            )

        if order.status in open_status_set:
            if order.status is ShipbuildingStatus.GATHERING_MATERIALS:
                start_d = (
                    order.activated_day
                    if order.activated_day is not None
                    else order.created_day
                )
                if sbm is not None and (resolved_day - start_d) > long_gather_thresh:
                    stalled_over_90d_count += 1
            for gid in order.physical_required_raw:
                rem = order.remaining_material_raw(gid)
                if rem > 0:
                    open_shortfall_raw_by_good[gid] = (
                        open_shortfall_raw_by_good.get(gid, 0) + rem
                    )
                    if order.status is ShipbuildingStatus.GATHERING_MATERIALS:
                        open_missing_orders_by_good[gid] = (
                            open_missing_orders_by_good.get(gid, 0) + 1
                        )

    # 8A. 按船廠等級與 16 港統計
    by_tier_rows: list[dict[str, Any]] = []
    if sbm is not None and tel is not None:
        port_counts_by_tier: dict[str, int] = {t.value: 0 for t in ShipyardTier}
        for pid in sbm.list_port_ids():
            tk = sbm.facility_of(pid).tier.value
            port_counts_by_tier[tk] = port_counts_by_tier.get(tk, 0) + 1

        for tier in ShipyardTier:
            tk = tier.value
            t_spec = sbm.config.shipyard_tiers[tier]
            cap_d = tel.slipway_capacity_days_by_tier.get(tk, 0)
            occ_d = tel.slipway_occupied_days_by_tier.get(tk, 0)
            t_dir_raw = tel.direct_buy_by_tier_raw.get(tk, 0)
            t_bo_raw = tel.buy_order_by_tier_raw.get(tk, 0)
            t_rev_raw = tel.revenue_by_tier_raw.get(tk, 0)
            t_cogs_raw = tel.cogs_by_tier_raw.get(tk, 0)
            t_ord_raw = tel.ordnance_cost_by_tier_raw.get(tk, 0)
            t_gp_raw = t_rev_raw - t_cogs_raw
            t_gp_whole = t_gp_raw / m_scale
            t_sc = status_counts_by_tier[tk]
            by_tier_rows.append(
                {
                    "tier": tk,
                    "port_count": port_counts_by_tier.get(tk, 0),
                    "max_active_orders_per_port": t_spec.max_active_orders,
                    "slipways_per_port": t_spec.slipways,
                    "orders_placed": tel.orders_placed_by_tier.get(tk, 0),
                    "orders_completed": tel.orders_completed_by_tier.get(tk, 0),
                    "orders_claimed": tel.orders_claimed_by_tier.get(tk, 0),
                    "orders_cancelled": tel.orders_cancelled_by_tier.get(tk, 0),
                    "end_status_counts": {
                        "pending": t_sc[ShipbuildingStatus.PENDING.value],
                        "gathering": t_sc[ShipbuildingStatus.GATHERING_MATERIALS.value],
                        "waiting_slipway": t_sc[ShipbuildingStatus.WAITING_SLIPWAY.value],
                        "building": t_sc[ShipbuildingStatus.BUILDING.value],
                        "ready_pickup": t_sc[ShipbuildingStatus.READY_FOR_PICKUP.value],
                    },
                    "slot_full_rejections": tel.slot_full_rejections_by_tier.get(tk, 0),
                    "slipway_occupied_days": occ_d,
                    "slipway_capacity_days": cap_d,
                    "slipway_utilization_pct": (
                        round((occ_d * PERCENT_MULTIPLIER) / float(cap_d), PCT_ROUND_DIGITS)
                        if cap_d > 0
                        else 0.0
                    ),
                    "local_self_sufficiency_pct": _round_ratio_pct(
                        t_dir_raw, t_dir_raw + t_bo_raw
                    ),
                    "ordnance_cost_whole": round(t_ord_raw / m_scale, MONEY_ROUND_DIGITS),
                    "revenue_net_whole": round(t_rev_raw / m_scale, MONEY_ROUND_DIGITS),
                    "cogs_whole": round(t_cogs_raw / m_scale, MONEY_ROUND_DIGITS),
                    "gross_profit_whole": round(t_gp_whole, MONEY_ROUND_DIGITS),
                    "gross_margin_pct": _round_ratio_pct(t_gp_raw, t_rev_raw),
                    "annual_gross_profit_per_slipway_whole": (
                        round(
                            (t_gp_whole / float(cap_d)) * DAYS_PER_YEAR_DISPLAY,
                            MONEY_ROUND_DIGITS,
                        )
                        if cap_d > 0
                        else 0.0
                    ),
                }
            )

    by_port_rows: list[dict[str, Any]] = []
    if sbm is not None and tel is not None:
        hlm = world.harbor_lighterage_manager
        for c in bundle.world_map.cities:
            pid = c.city_id
            fac = sbm.facility_of(pid)
            depth_val = (
                hlm.harbor_depth_of(pid).value
                if hlm is not None
                else c.harbor_depth.value
            )
            cap_d = tel.slipway_capacity_days_by_port.get(pid, 0)
            occ_d = tel.slipway_occupied_days_by_port.get(pid, 0)
            p_dir_raw = sum(
                tel.direct_buy_by_port_good_raw.get((pid, gid), 0) for gid in phys_goods
            )
            p_bo_raw = sum(
                tel.buy_order_by_port_good_raw.get((pid, gid), 0) for gid in phys_goods
            )
            p_rev_raw = tel.revenue_by_port_raw.get(pid, 0)
            p_cogs_raw = tel.cogs_by_port_raw.get(pid, 0)
            p_ord_raw = tel.ordnance_cost_by_port_raw.get(pid, 0)
            p_gp_raw = p_rev_raw - p_cogs_raw
            p_gp_whole = p_gp_raw / m_scale
            p_sc = status_counts_by_port[pid]
            by_port_rows.append(
                {
                    "port_id": pid,
                    "name_zh_tw": c.name_zh_tw,
                    "harbor_depth": depth_val,
                    "shipyard_tier": fac.tier.value,
                    "max_active_orders": fac.max_active_orders(sbm.config),
                    "slipways": fac.slipways(sbm.config),
                    "orders_placed": tel.orders_placed_by_port.get(pid, 0),
                    "orders_completed": tel.orders_completed_by_port.get(pid, 0),
                    "orders_claimed": tel.orders_claimed_by_port.get(pid, 0),
                    "orders_cancelled": tel.orders_cancelled_by_port.get(pid, 0),
                    "end_status_counts": {
                        "pending": p_sc[ShipbuildingStatus.PENDING.value],
                        "gathering": p_sc[ShipbuildingStatus.GATHERING_MATERIALS.value],
                        "waiting_slipway": p_sc[ShipbuildingStatus.WAITING_SLIPWAY.value],
                        "building": p_sc[ShipbuildingStatus.BUILDING.value],
                        "ready_pickup": p_sc[ShipbuildingStatus.READY_FOR_PICKUP.value],
                    },
                    "slot_full_rejections": tel.slot_full_rejections_by_port.get(pid, 0),
                    "slipway_occupied_days": occ_d,
                    "slipway_capacity_days": cap_d,
                    "slipway_utilization_pct": (
                        round((occ_d * PERCENT_MULTIPLIER) / float(cap_d), PCT_ROUND_DIGITS)
                        if cap_d > 0
                        else 0.0
                    ),
                    "local_self_sufficiency_pct": _round_ratio_pct(
                        p_dir_raw, p_dir_raw + p_bo_raw
                    ),
                    "ordnance_cost_whole": round(p_ord_raw / m_scale, MONEY_ROUND_DIGITS),
                    "revenue_net_whole": round(p_rev_raw / m_scale, MONEY_ROUND_DIGITS),
                    "cogs_whole": round(p_cogs_raw / m_scale, MONEY_ROUND_DIGITS),
                    "gross_profit_whole": round(p_gp_whole, MONEY_ROUND_DIGITS),
                    "gross_margin_pct": _round_ratio_pct(p_gp_raw, p_rev_raw),
                    "annual_gross_profit_per_slipway_whole": (
                        round(
                            (p_gp_whole / float(cap_d)) * DAYS_PER_YEAR_DISPLAY,
                            MONEY_ROUND_DIGITS,
                        )
                        if cap_d > 0
                        else 0.0
                    ),
                }
            )

    # 8A. 全海圖船塢彙總
    tot_placed = sum(tel.orders_placed_by_port.values()) if tel is not None else 0
    tot_completed = sum(tel.orders_completed_by_port.values()) if tel is not None else 0
    tot_claimed = sum(tel.orders_claimed_by_port.values()) if tel is not None else 0
    tot_cancelled = sum(tel.orders_cancelled_by_port.values()) if tel is not None else 0
    tot_rejections = (
        sum(tel.slot_full_rejections_by_port.values()) if tel is not None else 0
    )
    tot_cap_days = (
        sum(tel.slipway_capacity_days_by_port.values()) if tel is not None else 0
    )
    tot_occ_days = (
        sum(tel.slipway_occupied_days_by_port.values()) if tel is not None else 0
    )
    tot_dir_qty_raw = sum(tel.direct_buy_by_good_raw.values()) if tel is not None else 0
    tot_bo_qty_raw = sum(tel.buy_order_by_good_raw.values()) if tel is not None else 0
    tot_prepaid_raw = tel.total_prepaid_raw if tel is not None else 0
    tot_refunded_raw = tel.total_refunded_raw if tel is not None else 0
    tot_rev_net_raw = tot_prepaid_raw - tot_refunded_raw
    tot_cogs_raw = sum(tel.cogs_by_port_raw.values()) if tel is not None else 0
    tot_ordnance_raw = tel.total_ordnance_outflow_raw if tel is not None else 0
    tot_gp_raw = tot_rev_net_raw - tot_cogs_raw
    tot_gp_whole = tot_gp_raw / m_scale

    summary_block: dict[str, Any] = {
        "orders_placed_total": tot_placed,
        "orders_completed_total": tot_completed,
        "orders_claimed_total": tot_claimed,
        "orders_cancelled_total": tot_cancelled,
        "active_pending_count": status_counts_total[ShipbuildingStatus.PENDING.value],
        "active_gathering_count": status_counts_total[
            ShipbuildingStatus.GATHERING_MATERIALS.value
        ],
        "active_waiting_slipway_count": status_counts_total[
            ShipbuildingStatus.WAITING_SLIPWAY.value
        ],
        "active_building_count": status_counts_total[ShipbuildingStatus.BUILDING.value],
        "active_ready_pickup_count": status_counts_total[
            ShipbuildingStatus.READY_FOR_PICKUP.value
        ],
        "stalled_over_90d_count": stalled_over_90d_count,
        "long_gather_warning_days": long_gather_thresh,
        "slot_full_rejections_total": tot_rejections,
        "overdue_pickup_redirects": (
            tel.overdue_pickup_redirects if tel is not None else 0
        ),
        "seek_order_redirects": tel.seek_order_redirects if tel is not None else 0,
        "escalated_orders_count": (
            tel.escalated_orders_count if tel is not None else 0
        ),
        "max_escalation_multiplier_reached": (
            round(float(tel.max_escalation_multiplier_reached), MONEY_ROUND_DIGITS)
            if (tel is not None and tel.max_escalation_multiplier_reached is not None)
            else None
        ),
        "slipway_occupied_days": tot_occ_days,
        "slipway_capacity_days": tot_cap_days,
        "slipway_utilization_pct": (
            round(
                (tot_occ_days * PERCENT_MULTIPLIER) / float(tot_cap_days),
                PCT_ROUND_DIGITS,
            )
            if tot_cap_days > 0
            else 0.0
        ),
        "local_self_sufficiency_pct": _round_ratio_pct(
            tot_dir_qty_raw, tot_dir_qty_raw + tot_bo_qty_raw
        ),
        "total_prepaid_whole": round(tot_prepaid_raw / m_scale, MONEY_ROUND_DIGITS),
        "total_refunded_whole": round(tot_refunded_raw / m_scale, MONEY_ROUND_DIGITS),
        "total_revenue_net_whole": round(tot_rev_net_raw / m_scale, MONEY_ROUND_DIGITS),
        "total_cogs_whole": round(tot_cogs_raw / m_scale, MONEY_ROUND_DIGITS),
        "total_ordnance_cost_whole": round(
            tot_ordnance_raw / m_scale, MONEY_ROUND_DIGITS
        ),
        "total_gross_profit_whole": round(tot_gp_whole, MONEY_ROUND_DIGITS),
        "gross_margin_pct": _round_ratio_pct(tot_gp_raw, tot_rev_net_raw),
        "annual_gross_profit_per_slipway_whole": (
            round(
                (tot_gp_whole / float(tot_cap_days)) * DAYS_PER_YEAR_DISPLAY,
                MONEY_ROUND_DIGITS,
            )
            if tot_cap_days > 0
            else 0.0
        ),
    }

    wait_stages: dict[str, dict[str, int | float | None]] = {
        "stage0_seek": _wait_stats(tel.stage0_seek_days if tel is not None else []),
        "stage1_gather": _wait_stats(tel.stage1_gather_days if tel is not None else []),
        "stage2_slipway_wait": _wait_stats(
            tel.stage2_slipway_wait_days if tel is not None else []
        ),
        "stage3_build": _wait_stats(tel.stage3_build_days if tel is not None else []),
        "stage4_pickup": _wait_stats(tel.stage4_pickup_days if tel is not None else []),
    }

    # 8B. 造船建材全鏈路供需與卡料歸因表
    all_city_ids = world.list_city_ids()
    materials_chain: list[dict[str, Any]] = []
    for gid in phys_goods:
        g_meta = goods_by_id[gid]
        prod_raw = observer.produced_raw.get(gid, 0)
        non_sb_raw = observer.non_shipbuilding_consumed_raw.get(gid, 0)
        dem_raw = tel.demanded_by_good_raw.get(gid, 0) if tel is not None else 0
        dir_raw = tel.direct_buy_by_good_raw.get(gid, 0) if tel is not None else 0
        bo_raw = tel.buy_order_by_good_raw.get(gid, 0) if tel is not None else 0
        fulfilled_raw = dir_raw + bo_raw
        shortfall_raw = open_shortfall_raw_by_good.get(gid, 0)
        comp_bottleneck = (
            tel.last_arrival_bottleneck_by_good.get(gid, 0) if tel is not None else 0
        )
        open_missing = open_missing_orders_by_good.get(gid, 0)
        g_days = tel.gather_days_by_good.get(gid, []) if tel is not None else []
        g_days_stats = _wait_stats(g_days)

        orig_cids = observer.origin_cities_by_good.get(gid, ())
        ws_start = observer.initial_workshops_by_good.get(gid, 0)
        end_ws_list = [
            ws
            for cid in all_city_ids
            for ws in world.get_city(cid).workshops
            if ws.output_good_id == gid
        ]
        ws_end = len(end_ws_list)
        avg_band_pct = (
            round(
                (
                    sum(float(ws.effective_capacity_ratio) for ws in end_ws_list)
                    * PERCENT_MULTIPLIER
                )
                / float(ws_end),
                PCT_ROUND_DIGITS,
            )
            if ws_end > 0
            else None
        )
        orig_days = observer.origin_total_days.get(gid, 0)
        tight_days = observer.origin_tight_days.get(gid, 0)
        glut_days = observer.origin_glut_days.get(gid, 0)

        materials_chain.append(
            {
                "good_id": gid,
                "name_zh_tw": g_meta.name_zh_tw,
                "produced_qty": round(prod_raw / q_scale, QTY_ROUND_DIGITS),
                "non_shipbuilding_consumed_qty": round(
                    non_sb_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "shipbuilding_demanded_qty": round(dem_raw / q_scale, QTY_ROUND_DIGITS),
                "shipbuilding_demand_share_pct": _round_ratio_pct(
                    dem_raw, non_sb_raw + dem_raw
                ),
                "shipbuilding_direct_buy_qty": round(
                    dir_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "shipbuilding_buy_order_qty": round(bo_raw / q_scale, QTY_ROUND_DIGITS),
                "shipbuilding_fulfilled_qty": round(
                    fulfilled_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "local_self_sufficiency_pct": _round_ratio_pct(
                    dir_raw, fulfilled_raw
                ),
                "end_unfulfilled_shortfall_qty": round(
                    shortfall_raw / q_scale, QTY_ROUND_DIGITS
                ),
                "completed_last_arrival_bottleneck_count": comp_bottleneck,
                "end_open_missing_count": open_missing,
                "last_arrival_bottleneck_count": comp_bottleneck + open_missing,
                "gather_days_avg": g_days_stats["avg"],
                "gather_days_max": g_days_stats["max"],
                "origin_port_ids": list(orig_cids),
                "origin_workshops_start": ws_start,
                "origin_workshops_end": ws_end,
                "origin_avg_capacity_band_pct": avg_band_pct,
                "origin_tight_days_pct": _round_ratio_pct(tight_days, orig_days),
                "origin_glut_days_pct": _round_ratio_pct(glut_days, orig_days),
            }
        )

    # 8C. ship_supply 類別工坊（含桐油工坊）轉盈驗證與 D1 未擴建歸因分佈
    ae = built.accounting_engine
    skip_snapshot = built.city_expansion_engine.workshop_expansion_skip_reasons_snapshot()
    ship_supply_workshops: list[dict[str, Any]] = []
    for gid in observer.ship_supply_good_ids:
        g_meta = goods_by_id[gid]
        recipe_obj = recipes_by_out.get(gid)
        recipe_id_str = recipe_obj.recipe_id if recipe_obj is not None else ""
        buckets = (
            ae.workshop_group_buckets_for_output_good(gid) if ae is not None else ()
        )
        buckets_by_city: dict[str, list[Any]] = {}
        for b in buckets:
            buckets_by_city.setdefault(b.city_id, []).append(b)

        candidate_cids = sorted(
            set(observer.origin_cities_by_good.get(gid, ()))
            | set(buckets_by_city.keys())
            | {
                cid
                for cid in all_city_ids
                if any(ws.output_good_id == gid for ws in world.get_city(cid).workshops)
            }
        )

        by_origin_port: list[dict[str, Any]] = []
        world_ws_start = 0
        world_ws_end = 0
        world_cap_sum = 0.0
        world_out_raw = 0
        world_in_raw = 0
        world_wage_raw = 0
        world_net_raw = 0
        world_skips: dict[str, int] = {}

        for cid in all_city_ids:
            for r_name, r_cnt in skip_snapshot.get(cid, {}).get(gid, {}).items():
                world_skips[r_name] = world_skips.get(r_name, 0) + r_cnt

        for cid in candidate_cids:
            c_meta = cities_by_id[cid]
            c_ws_start = observer.initial_workshops_by_city_good.get((cid, gid), 0)
            c_ws_end_list = [
                ws
                for ws in world.get_city(cid).workshops
                if ws.output_good_id == gid
            ]
            c_ws_end = len(c_ws_end_list)
            c_cap_sum = sum(
                float(ws.effective_capacity_ratio) * PERCENT_MULTIPLIER
                for ws in c_ws_end_list
            )
            c_avg_cap = (
                round(c_cap_sum / float(c_ws_end), PCT_ROUND_DIGITS)
                if c_ws_end > 0
                else None
            )
            c_buckets = buckets_by_city.get(cid, [])
            c_out_raw = sum(b.internal_output_value_raw for b in c_buckets)
            c_in_raw = sum(b.internal_input_cost_raw for b in c_buckets)
            c_wage_raw = sum(b.wages_paid_raw for b in c_buckets)
            c_net_raw = sum(b.net_profit_raw for b in c_buckets)
            c_skips = dict(sorted(skip_snapshot.get(cid, {}).get(gid, {}).items()))

            world_ws_start += c_ws_start
            world_ws_end += c_ws_end
            world_cap_sum += c_cap_sum
            world_out_raw += c_out_raw
            world_in_raw += c_in_raw
            world_wage_raw += c_wage_raw
            world_net_raw += c_net_raw

            by_origin_port.append(
                {
                    "city_id": cid,
                    "name_zh_tw": c_meta.name_zh_tw,
                    "workshops_start": c_ws_start,
                    "workshops_end": c_ws_end,
                    "avg_capacity_band_pct": c_avg_cap,
                    "internal_output_value_whole": round(
                        c_out_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "internal_input_cost_whole": round(
                        c_in_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "wages_paid_whole": round(
                        c_wage_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "net_profit_whole": round(
                        c_net_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "net_margin_pct": _round_ratio_pct(c_net_raw, c_out_raw),
                    "d1_skip_reasons": c_skips,
                }
            )

        world_avg_cap = (
            round(world_cap_sum / float(world_ws_end), PCT_ROUND_DIGITS)
            if world_ws_end > 0
            else None
        )
        ship_supply_workshops.append(
            {
                "good_id": gid,
                "name_zh_tw": g_meta.name_zh_tw,
                "recipe_id": recipe_id_str,
                "world_total": {
                    "workshops_start": world_ws_start,
                    "workshops_end": world_ws_end,
                    "avg_capacity_band_pct": world_avg_cap,
                    "internal_output_value_whole": round(
                        world_out_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "internal_input_cost_whole": round(
                        world_in_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "wages_paid_whole": round(
                        world_wage_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "net_profit_whole": round(
                        world_net_raw / m_scale, MONEY_ROUND_DIGITS
                    ),
                    "net_margin_pct": _round_ratio_pct(world_net_raw, world_out_raw),
                    "d1_skip_reasons": dict(sorted(world_skips.items())),
                },
                "by_origin_port": by_origin_port,
            }
        )

    shipbuilding_telemetry: dict[str, Any] = {
        "enabled": bool(sbm is not None and sbm.enabled),
        "days_observed": observer.days_observed,
        "dockyard_wallet_balance_whole": round(
            dockyard_wallet_total_raw / m_scale, MONEY_ROUND_DIGITS
        ),
        "shipbuilding_dockyard_net_whole": round(
            (tel.dockyard_wallet_expected_net_raw if tel is not None else 0) / m_scale,
            MONEY_ROUND_DIGITS,
        ),
        "summary": summary_block,
        "wait_stages": wait_stages,
        "by_tier": by_tier_rows,
        "by_port": by_port_rows,
        "materials_chain": materials_chain,
        "ship_supply_workshops": ship_supply_workshops,
    }

    return {
        "shipbuilding_goods_conservation_max_diff_raw": sb_goods_conservation_diff,
        "shipbuilding_cash_reconcile_diff_raw": shipbuilding_cash_reconcile_diff_raw,
        "illegal_shipbuilding_violation_count": (
            tel.illegal_shipbuilding_violation_count if tel is not None else 0
        ),
        "shipbuilding_telemetry": shipbuilding_telemetry,
    }
