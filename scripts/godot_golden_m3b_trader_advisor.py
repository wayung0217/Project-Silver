"""Godot 移植專項 M3B 黃金檔產生器：商會戰略顧問（trader_advisor.py）。

採方案 3A-1 雙層驗證架構（零浮點）：
- 第一層（0 誤差逐欄對齊 `godot/core/shipping/trader_advisor.gd`）：
  於本腳本內實作 100% 純整數 Fraction ＋ 10^18 精度整數開 q 次方根 ＋ Python 銀行家四捨五入
  的參考實作，產出緊湊 JSON `godot/tests/golden/m3b_trader_advisor.json`。
- 第二層（對照冷凍版 `src/silver_sim/trader_advisor.py` 浮點快速路徑）：
  提供 `--cross-check` 模式，於全部合成情境與真實 16 城 22 商／壓測情境比對角色、環線、
  焦點貨種、自救貨種、理由標籤與分數（exact／±1）吻合率並如實報告任何邊界差異。
"""

from __future__ import annotations

import argparse
from collections.abc import Set as AbstractSet
from dataclasses import replace
from fractions import Fraction
from pathlib import Path
import sys
from typing import Any, Mapping, Sequence

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))
if str(REPO_ROOT / "src") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "src"))

from silver_sim.fixed_point import Money, Quantity
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
    PriceBand,
)
from silver_sim.sea_chart import compute_voyage_ticks
from silver_sim.trader_advisor import (
    FleetBurnRecord,
    FleetMandate,
    FleetProfile,
    MandateRole,
    MerchantArchetype,
    MerchantTradeMemoryView,
    TraderAdvisorConfig,
    _round_half_up_ratio,
    assign_guild_mandates as py_assign_guild_mandates,
    extract_port_supply_demand_profiles as py_extract_profiles,
    generate_candidate_loops as py_generate_loops,
    score_candidate_loop as py_score_loop,
)
from silver_sim.trader_ai import BuyOrderIntelEntry, CityMarketIntel, capture_live_city_intel
from silver_sim.world_data import build_world_from_data, load_world_data

OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m3b_trader_advisor.json"
SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1

# 純整數開 q 次方根精度倍率（與 godot/core/shipping/trader_advisor.gd POWER_ROOT_SCALE_TEXT 一致）。
POWER_ROOT_SCALE = 10**18
BAND_VALUES: dict[PriceBand, int] = {
    PriceBand.BAND_0_CRITICAL: 0,
    PriceBand.BAND_1_SHORTAGE: 1,
    PriceBand.BAND_2_EQUILIBRIUM: 2,
    PriceBand.BAND_3_SURPLUS: 3,
    PriceBand.BAND_4_GLUT: 4,
}


# ================================================================ 序列化輔助

def bf_pair(f: Fraction) -> list[str]:
    return [str(f.numerator), str(f.denominator)]


def bf_from_pair(pair: Sequence[str]) -> Fraction:
    return Fraction(int(pair[0]), int(pair[1]))


def _good_profile(base: int, elasticity: Fraction = Fraction(1, 2)) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 5),
        price_ceiling=Fraction(base * 5, 1),
        elasticity=elasticity,
        band0_width_days=Fraction(1, 1),
        band1_width_days=Fraction(3, 1),
        band2_base_width_days=Fraction(7, 1),
        specialty_band2_multiplier=Fraction(1, 1),
        band2_half_swing_ratio=Fraction(3, 10),
        band1_swing_ratio=Fraction(3, 10),
    )


def profile_to_json(p: GoodPriceProfile) -> dict[str, Any]:
    return {
        "base_price": bf_pair(p.base_price),
        "price_floor": bf_pair(p.price_floor),
        "price_ceiling": bf_pair(p.price_ceiling),
        "elasticity": bf_pair(p.elasticity),
        "band0_width_days": bf_pair(p.band0_width_days),
        "band1_width_days": bf_pair(p.band1_width_days),
        "band2_base_width_days": bf_pair(p.band2_base_width_days),
        "specialty_band2_multiplier": bf_pair(p.specialty_band2_multiplier),
        "band2_half_swing_ratio": bf_pair(p.band2_half_swing_ratio),
        "band1_swing_ratio": bf_pair(p.band1_swing_ratio),
    }


def config_to_json(cfg: TraderAdvisorConfig) -> dict[str, Any]:
    return {
        "enabled": cfg.enabled,
        "enable_liner_loops": cfg.enable_liner_loops,
        "enable_archetypes": cfg.enable_archetypes,
        "enable_burn_memory": cfg.enable_burn_memory,
        "enable_staple_feeder_bonus": cfg.enable_staple_feeder_bonus,
        "enable_mandate_hysteresis": cfg.enable_mandate_hysteresis,
        "enable_liner_circuit_breaker": cfg.enable_liner_circuit_breaker,
        "prefer_shallow_draft_for_feeder": cfg.prefer_shallow_draft_for_feeder,
        "review_interval_days": cfg.review_interval_days,
        "mandate_switch_hysteresis_ratio": bf_pair(cfg.mandate_switch_hysteresis_ratio),
        "emergency_replan_cooldown_days": cfg.emergency_replan_cooldown_days,
        "broken_loop_replan_delay_ticks": cfg.broken_loop_replan_delay_ticks,
        "broken_consecutive_unprofitable_legs": cfg.broken_consecutive_unprofitable_legs,
        "roamer_exact_shortlist_size": cfg.roamer_exact_shortlist_size,
        "distance_exponent_by_archetype": {
            a.value: bf_pair(cfg.distance_exponent_by_archetype[a])
            for a in MerchantArchetype
        },
        "staple_score_multiplier_by_archetype": {
            a.value: bf_pair(cfg.staple_score_multiplier_by_archetype[a])
            for a in MerchantArchetype
        },
        "trunk_specialty_multiplier_by_archetype": {
            a.value: bf_pair(cfg.trunk_specialty_multiplier_by_archetype[a])
            for a in MerchantArchetype
        },
        "urgent_shortage_multiplier_by_archetype": {
            a.value: bf_pair(cfg.urgent_shortage_multiplier_by_archetype[a])
            for a in MerchantArchetype
        },
        "staple_feeder_low_stock_days": bf_pair(cfg.staple_feeder_low_stock_days),
        "home_staple_deficit_stock_days": bf_pair(cfg.home_staple_deficit_stock_days),
        "home_staple_recovery_stock_days": bf_pair(cfg.home_staple_recovery_stock_days),
        "home_staple_self_rescue_bonus": bf_pair(cfg.home_staple_self_rescue_bonus),
        "staple_feeder_bonus_multiplier": bf_pair(cfg.staple_feeder_bonus_multiplier),
        "max_triangle_loops_per_anchor": cfg.max_triangle_loops_per_anchor,
        "triangle_neighbor_pool_size": cfg.triangle_neighbor_pool_size,
        "triangle_min_complementary_legs": cfg.triangle_min_complementary_legs,
        "max_focus_goods_per_mandate": cfg.max_focus_goods_per_mandate,
        "liner_fleet_ratio": bf_pair(cfg.liner_fleet_ratio),
        "score_scale": cfg.score_scale,
        "burn_memory_horizon_days": cfg.burn_memory_horizon_days,
        "burn_realization_threshold": bf_pair(cfg.burn_realization_threshold),
        "burn_initial_discount_ratio": bf_pair(cfg.burn_initial_discount_ratio),
        "algebraic_dest_depth_days": bf_pair(cfg.algebraic_dest_depth_days),
        "ticks_per_day": cfg.ticks_per_day,
        "port_min_stay_ticks": cfg.port_min_stay_ticks,
        "min_voyage_ticks": cfg.min_voyage_ticks,
        "default_good_cargo_space": bf_pair(cfg.default_good_cargo_space),
        "per_good_cargo_spaces": {
            gid: bf_pair(sp) for gid, sp in sorted(cfg.per_good_cargo_spaces.items())
        },
        "staple_good_ids": sorted(cfg.staple_good_ids),
    }


def fleet_to_json(fl: FleetProfile) -> dict[str, Any]:
    return {
        "fleet_id": fl.fleet_id,
        "home_port_id": fl.home_port_id,
        "bound_to_home_port": fl.bound_to_home_port,
        "current_or_dest_port_id": fl.current_or_dest_port_id,
        "cargo_capacity": bf_pair(fl.cargo_capacity),
        "speed_cells_per_tick": bf_pair(fl.speed_cells_per_tick),
        "has_deep_draft_ship": fl.has_deep_draft_ship,
        "deep_draft_cargo_capacity": bf_pair(fl.deep_draft_cargo_capacity),
    }


def mandate_to_json(m: FleetMandate) -> dict[str, Any]:
    return {
        "fleet_id": m.fleet_id,
        "role": m.role.value,
        "loop_ports": list(m.loop_ports),
        "focus_goods": list(m.focus_goods),
        "issued_tick": m.issued_tick,
        "expected_daily_score": m.expected_daily_score,
        "reason_tag": m.reason_tag,
        "home_rescue_goods": list(m.home_rescue_goods),
    }


def intel_to_json(intel: CityMarketIntel) -> dict[str, Any]:
    return {
        "observed_tick": intel.observed_tick,
        "stocks_by_good": {
            gid: q.raw for gid, q in sorted(intel.stocks_by_good.items())
        },
        "daily_consumption": {
            gid: bf_pair(intel.daily_consumption.consumption_of(gid))
            for gid in sorted(intel.daily_consumption.list_goods())
        },
        "specialty_goods": sorted(intel.specialty_goods),
        "buy_orders_by_good": {
            gid: [
                {
                    "remaining_qty_raw": e.remaining_qty.raw,
                    "effective_unit_price": bf_pair(e.effective_unit_price),
                }
                for e in entries
            ]
            for gid, entries in sorted(intel.buy_orders_by_good.items())
        },
        "true_daily_consumption": (
            {
                gid: bf_pair(intel.true_daily_consumption.consumption_of(gid))
                for gid in sorted(intel.true_daily_consumption.list_goods())
            }
            if intel.true_daily_consumption is not None
            else None
        ),
        "local_daily_production": (
            {
                gid: bf_pair(val)
                for gid, val in sorted(intel.local_daily_production.items())
            }
            if intel.local_daily_production is not None
            else None
        ),
    }


def memory_to_json(mem: MerchantTradeMemoryView | None) -> list[dict[str, Any]] | None:
    if mem is None:
        return None
    return [
        {
            "port_id": r.port_id,
            "good_id": r.good_id,
            "last_burn_tick": r.last_burn_tick,
            "severity": bf_pair(r.severity),
        }
        for _, r in sorted(mem.records_by_key.items())
    ]


# ================================================================ 第一層：純整數精確參考實作（零浮點）

def _int_nth_root_floor(n: int, q: int) -> int:
    if n < 0 or q < 1:
        raise ValueError("n must be >= 0 and q >= 1")
    if n == 0 or q == 1 or n == 1:
        return n
    x = 1 << ((n.bit_length() + q - 1) // q)
    qm1 = q - 1
    while True:
        x_next = (qm1 * x + n // (x**qm1)) // q
        if x_next >= x:
            return x
        x = x_next


def exact_compute_loop_days_power(
    total_ticks: int,
    ticks_per_day: int,
    alpha: Fraction,
    pow_cache: dict[tuple[int, int, int, int], Fraction],
) -> Fraction:
    p = alpha.numerator
    q = alpha.denominator
    ckey = (total_ticks, ticks_per_day, p, q)
    if ckey in pow_cache:
        return pow_cache[ckey]
    loop_days = Fraction(total_ticks, ticks_per_day)
    if q == 1:
        res = Fraction(loop_days.numerator**p, loop_days.denominator**p)
    elif loop_days.numerator == loop_days.denominator:
        res = Fraction(1, 1)
    else:
        radicand = (
            (loop_days.numerator**p) * (POWER_ROOT_SCALE**q)
        ) // (loop_days.denominator**p)
        root = _int_nth_root_floor(radicand, q)
        res = Fraction(0, 1) if root == 0 else Fraction(root, POWER_ROOT_SCALE)
    pow_cache[ckey] = res
    return res


def _exact_band_at_days(
    pm: FiveBandPriceModel,
    good_id: str,
    days: Fraction,
    is_specialty: bool,
) -> PriceBand:
    prof = pm.profile_of(good_id)
    d1 = prof.band0_width_days
    d2_low = d1 + prof.band1_width_days
    band2_w = prof.band2_base_width_days * (
        prof.specialty_band2_multiplier if is_specialty else Fraction(1, 1)
    )
    d2_high = d2_low + band2_w
    d3 = d2_high + prof.band1_width_days
    if days < d1:
        return PriceBand.BAND_0_CRITICAL
    if days < d2_low:
        return PriceBand.BAND_1_SHORTAGE
    if days <= d2_high:
        return PriceBand.BAND_2_EQUILIBRIUM
    if days <= d3:
        return PriceBand.BAND_3_SURPLUS
    return PriceBand.BAND_4_GLUT


def _exact_eval_price_and_band(
    pm: FiveBandPriceModel,
    good_id: str,
    days: Fraction,
    is_specialty: bool,
) -> tuple[Fraction, PriceBand]:
    knots = pm.clamped_days_knots(good_id, is_specialty=is_specialty)
    if days <= knots[0][0]:
        px = knots[0][1]
    elif days >= knots[-1][0]:
        px = knots[-1][1]
    else:
        px = knots[-1][1]
        for idx in range(len(knots) - 1):
            x0, y0 = knots[idx]
            x1, y1 = knots[idx + 1]
            if days <= x1:
                px = y0 if x1 <= x0 else y0 + (y1 - y0) * ((days - x0) / (x1 - x0))
                break
    return (px, _exact_band_at_days(pm, good_id, days, is_specialty))


def exact_extract_profiles(
    known_intels: Mapping[str, CityMarketIntel],
    config: TraderAdvisorConfig,
) -> dict[str, dict[str, tuple[str, ...]]]:
    low_stock_days = config.staple_feeder_low_stock_days
    staple_goods = config.staple_good_ids
    out: dict[str, dict[str, tuple[str, ...]]] = {}
    for cid in sorted(known_intels.keys()):
        intel = known_intels[cid]
        assert isinstance(intel.price_model, FiveBandPriceModel)
        pm = intel.price_model
        surplus: set[str] = set()
        deficit: set[str] = set()
        staple_deficit: set[str] = set()
        urgent_orders: set[str] = set()
        for gid in intel.list_tradable_goods():
            is_spec = intel.is_specialty(gid)
            stock = intel.stock_of(gid).to_fraction()
            cons_ref = intel.consumption_of(gid)
            true_cons = intel.true_consumption_of(gid)
            local_prod = intel.local_production_of(gid)
            if cons_ref <= 0:
                band = PriceBand.BAND_4_GLUT
            else:
                band = _exact_band_at_days(pm, gid, stock / cons_ref, is_spec)
            if band in (PriceBand.BAND_3_SURPLUS, PriceBand.BAND_4_GLUT) or (
                band is PriceBand.BAND_2_EQUILIBRIUM
                and (is_spec or local_prod > true_cons)
            ):
                surplus.add(gid)
            orders = intel.buy_orders_of(gid)
            if orders:
                urgent_orders.add(gid)
                deficit.add(gid)
            if gid in staple_goods and local_prod <= 0 and true_cons > 0:
                deficit.add(gid)
                stock_days = (stock / cons_ref) if cons_ref > 0 else Fraction(0, 1)
                if stock_days <= low_stock_days or band in (
                    PriceBand.BAND_0_CRITICAL,
                    PriceBand.BAND_1_SHORTAGE,
                ):
                    staple_deficit.add(gid)
            if band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE) and (
                true_cons > 0 or bool(orders)
            ):
                deficit.add(gid)
        out[cid] = {
            "surplus_goods": tuple(sorted(surplus)),
            "deficit_goods": tuple(sorted(deficit)),
            "staple_deficit_goods": tuple(sorted(staple_deficit)),
            "urgent_buy_order_goods": tuple(sorted(urgent_orders)),
        }
    return out


def exact_generate_candidate_loops(
    anchor_port_id: str,
    known_port_ids: Sequence[str],
    profiles: Mapping[str, dict[str, tuple[str, ...]]],
    distance_cells_by_pair: Mapping[tuple[str, str], Fraction],
    config: TraderAdvisorConfig,
) -> tuple[tuple[str, ...], ...]:
    ports = tuple(sorted({pid for pid in known_port_ids if pid != anchor_port_id}))
    two_port_loops: list[tuple[str, ...]] = []
    valid_ports: list[str] = []
    for pid in ports:
        if (anchor_port_id, pid) in distance_cells_by_pair and (
            pid,
            anchor_port_id,
        ) in distance_cells_by_pair:
            two_port_loops.append((anchor_port_id, pid))
            valid_ports.append(pid)
    if config.max_triangle_loops_per_anchor <= 0 or len(valid_ports) < 2:
        return tuple(two_port_loops)

    sorted_by_dist = sorted(
        valid_ports,
        key=lambda p: (
            distance_cells_by_pair[(anchor_port_id, p)]
            + distance_cells_by_pair[(p, anchor_port_id)],
            p,
        ),
    )
    pool_set: set[str] = set(sorted_by_dist[: config.triangle_neighbor_pool_size])
    for p in valid_ports:
        prof = profiles.get(p)
        if prof is not None and (
            prof["staple_deficit_goods"] or prof["urgent_buy_order_goods"]
        ):
            pool_set.add(p)
    pool = sorted(pool_set)
    anchor_prof = profiles.get(anchor_port_id)
    if anchor_prof is None:
        return tuple(two_port_loops)

    ranked_triangles: list[
        tuple[int, int, int, Fraction, str, str, tuple[str, ...]]
    ] = []
    for a in pool:
        prof_a = profiles.get(a)
        if prof_a is None:
            continue
        d_anchor_a = distance_cells_by_pair[(anchor_port_id, a)]
        for b in pool:
            if b == a or (a, b) not in distance_cells_by_pair:
                continue
            prof_b = profiles.get(b)
            if prof_b is None:
                continue
            legs = ((anchor_prof, prof_a), (prof_a, prof_b), (prof_b, anchor_prof))
            comp_legs = 0
            staple_hits = 0
            urgent_hits = 0
            for orig_p, dest_p in legs:
                orig_sur = set(orig_p["surplus_goods"])
                has_comp = bool(orig_sur & set(dest_p["deficit_goods"]))
                has_staple = bool(orig_sur & set(dest_p["staple_deficit_goods"]))
                if has_comp or has_staple:
                    comp_legs += 1
                if has_staple:
                    staple_hits += 1
                if orig_sur & set(dest_p["urgent_buy_order_goods"]):
                    urgent_hits += 1
            if comp_legs < config.triangle_min_complementary_legs:
                continue
            loop_dist = (
                d_anchor_a
                + distance_cells_by_pair[(a, b)]
                + distance_cells_by_pair[(b, anchor_port_id)]
            )
            ranked_triangles.append(
                (staple_hits, urgent_hits, comp_legs, loop_dist, a, b, (anchor_port_id, a, b))
            )

    ranked_triangles.sort(
        key=lambda x: (-x[0], -x[1], -x[2], x[3], x[4], x[5])
    )
    return tuple(
        two_port_loops
        + [item[6] for item in ranked_triangles[: config.max_triangle_loops_per_anchor]]
    )


def _exact_build_leg_candidates(
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    dest_profile: Mapping[str, tuple[str, ...]] | None,
    travel_ticks: int,
    archetype: MerchantArchetype,
    current_tick: int,
    config: TraderAdvisorConfig,
    trade_memory: MerchantTradeMemoryView | None,
    spot_cache: dict[tuple[str, str], Fraction],
) -> tuple[tuple[Fraction, Fraction, str, bool, bool], ...]:
    k_buy = Fraction(1, 1) + origin_intel.trade_tax_rate
    k_sell = Fraction(1, 1) - dest_intel.trade_tax_rate
    if k_sell <= 0:
        return ()

    assert isinstance(origin_intel.price_model, FiveBandPriceModel)
    assert isinstance(dest_intel.price_model, FiveBandPriceModel)
    orig_pm = origin_intel.price_model
    dest_pm = dest_intel.price_model

    voyage_days = Fraction(travel_ticks, config.ticks_per_day)
    depth_days = config.algebraic_dest_depth_days
    def_sp = config.default_good_cargo_space
    pg_sp = config.per_good_cargo_spaces
    staple_goods = config.staple_good_ids
    pos_prod_goods = (
        frozenset(origin_intel.local_daily_production.keys())
        if origin_intel.local_daily_production
        else frozenset()
    )
    if config.enable_archetypes:
        arch_staple_mult = config.staple_score_multiplier_by_archetype[archetype]
        arch_trunk_mult = config.trunk_specialty_multiplier_by_archetype[archetype]
        arch_urgent_mult = config.urgent_shortage_multiplier_by_archetype[archetype]
    else:
        arch_staple_mult = Fraction(1, 1)
        arch_trunk_mult = Fraction(1, 1)
        arch_urgent_mult = Fraction(1, 1)

    dest_staple_def_set = (
        set(dest_profile["staple_deficit_goods"]) if dest_profile is not None else set()
    )

    candidates: list[tuple[Fraction, Fraction, str, bool, bool]] = []
    for gid in origin_intel.list_tradable_goods():
        avail_qty = origin_intel.stock_of(gid).to_fraction()
        if avail_qty <= 0:
            continue
        unit_sp = pg_sp.get(gid, def_sp)
        if unit_sp <= 0:
            continue

        skey = (origin_intel.city_id, gid)
        if skey not in spot_cache:
            o_cons = origin_intel.consumption_of(gid)
            o_spec = origin_intel.is_specialty(gid)
            if o_cons <= 0:
                spot_cache[skey] = orig_pm.profile_of(gid).price_floor
            else:
                o_px, _ = _exact_eval_price_and_band(
                    orig_pm, gid, avail_qty / o_cons, o_spec
                )
                spot_cache[skey] = o_px
        orig_cost = spot_cache[skey] * k_buy
        if orig_cost <= 0:
            continue

        dest_stock = dest_intel.stock_of(gid).to_fraction()
        draw = dest_intel.net_daily_drawdown_of(gid) * voyage_days
        proj_stock = (dest_stock - draw) if dest_stock > draw else Fraction(0, 1)
        cons_ref = dest_intel.consumption_of(gid)
        is_dest_spec = dest_intel.is_specialty(gid)
        if cons_ref <= 0:
            proj_spot = dest_pm.profile_of(gid).price_floor
            dest_band = PriceBand.BAND_4_GLUT
        else:
            proj_spot, dest_band = _exact_eval_price_and_band(
                dest_pm, gid, proj_stock / cons_ref, is_dest_spec
            )

        orders = dest_intel.buy_orders_of(gid)
        order_rem = Fraction(0, 1)
        top_order_px = Fraction(0, 1)
        if orders:
            for ord_entry in orders:
                order_rem += ord_entry.remaining_qty.to_fraction()
                if ord_entry.effective_unit_price > top_order_px:
                    top_order_px = ord_entry.effective_unit_price
        eff_sell_px = (
            top_order_px if (order_rem > 0 and top_order_px > proj_spot) else proj_spot
        )
        margin_unit = eff_sell_px * k_sell - orig_cost
        if margin_unit <= 0:
            continue

        dest_cap_qty = cons_ref * depth_days
        if order_rem > dest_cap_qty:
            dest_cap_qty = order_rem
        if dest_cap_qty <= 0:
            continue
        usable_qty = avail_qty if avail_qty < dest_cap_qty else dest_cap_qty
        usable_space = usable_qty * unit_sp
        if usable_space <= 0:
            continue

        mult = Fraction(1, 1)
        if gid in staple_goods:
            mult *= arch_staple_mult
        elif origin_intel.is_specialty(gid):
            mult *= arch_trunk_mult
        has_urgent = bool(orders) or dest_band is PriceBand.BAND_0_CRITICAL
        if has_urgent:
            mult *= arch_urgent_mult
        if trade_memory is not None and config.enable_burn_memory:
            mult *= trade_memory.burn_multiplier(
                dest_intel.city_id, gid, current_tick=current_tick, config=config
            )

        weighted_mps = (margin_unit / unit_sp) * mult
        is_feeder_good = (
            gid in staple_goods
            and gid in pos_prod_goods
            and gid in dest_staple_def_set
        )
        candidates.append((weighted_mps, usable_space, gid, is_feeder_good, has_urgent))

    if not candidates:
        return ()
    candidates.sort(key=lambda x: (x[0], x[2]), reverse=True)
    return tuple(candidates)


def _exact_pack_leg(
    candidates: tuple[tuple[Fraction, Fraction, str, bool, bool], ...],
    cap: Fraction,
) -> tuple[Fraction, bool, set[str], bool]:
    if not candidates or cap <= 0:
        return (Fraction(0, 1), False, set(), False)
    rem_space = cap
    leg_score = Fraction(0, 1)
    has_feeder = False
    has_urgent_hit = False
    top_goods: set[str] = set()
    for w_mps, max_sp, gid, is_feeder, is_urg in candidates:
        if rem_space <= 0:
            break
        take_sp = max_sp if max_sp <= rem_space else rem_space
        leg_score += w_mps * take_sp
        rem_space -= take_sp
        top_goods.add(gid)
        if is_feeder:
            has_feeder = True
        if is_urg:
            has_urgent_hit = True
    return (leg_score, has_feeder, top_goods, has_urgent_hit)


def exact_score_candidate_loop(
    *,
    loop_ports: tuple[str, ...],
    fleet: FleetProfile,
    archetype: MerchantArchetype,
    known_intels: Mapping[str, CityMarketIntel],
    profiles: Mapping[str, dict[str, tuple[str, ...]]],
    distance_cells_by_pair: Mapping[tuple[str, str], Fraction],
    current_tick: int,
    config: TraderAdvisorConfig,
    trade_memory: MerchantTradeMemoryView | None = None,
    shallow_port_ids: frozenset[str] = frozenset(),
    lighterage_extra_stay_ticks: int = 0,
    lighterage_fee_per_deep_cap: Fraction = Fraction(0, 1),
    leg_cache: dict[tuple[str, str, Fraction, Fraction], tuple[Fraction, bool, set[str], bool]]
    | None = None,
    leg_candidates_cache: dict[
        tuple[str, str, int], tuple[tuple[Fraction, Fraction, str, bool, bool], ...]
    ]
    | None = None,
    voyage_ticks_cache: dict[tuple[str, str, Fraction], int] | None = None,
    pow_cache: dict[tuple[int, int, int, int], Fraction] | None = None,
    spot_cache: dict[tuple[str, str], Fraction] | None = None,
) -> tuple[int, tuple[str, ...], bool, str]:
    n_stops = len(loop_ports)
    if n_stops < 2:
        return (0, (), False, "INVALID:too_short")

    scache = spot_cache if spot_cache is not None else {}
    pcache = pow_cache if pow_cache is not None else {}
    total_potential = Fraction(0, 1)
    total_ticks = 0
    any_feeder = False
    any_urgent = False
    focus_goods: set[str] = set()
    feeder_targets: list[str] = []
    deep_lighterage_fee = (
        fleet.deep_draft_cargo_capacity * lighterage_fee_per_deep_cap
        if fleet.has_deep_draft_ship and lighterage_fee_per_deep_cap > 0
        else Fraction(0, 1)
    )

    for i in range(n_stops):
        orig_id = loop_ports[i]
        dest_id = loop_ports[(i + 1) % n_stops]
        orig_intel = known_intels.get(orig_id)
        dest_intel = known_intels.get(dest_id)
        if orig_intel is None or dest_intel is None:
            return (0, (), False, "INVALID:missing_leg")
        vt_key = (orig_id, dest_id, fleet.speed_cells_per_tick)
        travel_ticks = voyage_ticks_cache.get(vt_key) if voyage_ticks_cache is not None else None
        if travel_ticks is None:
            dist_cells = distance_cells_by_pair.get((orig_id, dest_id))
            if dist_cells is None:
                return (0, (), False, "INVALID:missing_leg")
            travel_ticks = compute_voyage_ticks(
                dist_cells,
                fleet.speed_cells_per_tick,
                min_voyage_ticks=config.min_voyage_ticks,
            )
            if voyage_ticks_cache is not None:
                voyage_ticks_cache[vt_key] = travel_ticks
        total_ticks += travel_ticks + config.port_min_stay_ticks
        if fleet.has_deep_draft_ship and dest_id in shallow_port_ids:
            if lighterage_extra_stay_ticks > 0:
                total_ticks += lighterage_extra_stay_ticks
            total_potential -= deep_lighterage_fee

        cache_key = (orig_id, dest_id, fleet.cargo_capacity, fleet.speed_cells_per_tick)
        cached = leg_cache.get(cache_key) if leg_cache is not None else None
        if cached is None:
            cand_key = (orig_id, dest_id, travel_ticks)
            ranked = (
                leg_candidates_cache.get(cand_key)
                if leg_candidates_cache is not None
                else None
            )
            if ranked is None:
                ranked = _exact_build_leg_candidates(
                    origin_intel=orig_intel,
                    dest_intel=dest_intel,
                    dest_profile=profiles.get(dest_id),
                    travel_ticks=travel_ticks,
                    archetype=archetype,
                    current_tick=current_tick,
                    config=config,
                    trade_memory=trade_memory,
                    spot_cache=scache,
                )
                if leg_candidates_cache is not None:
                    leg_candidates_cache[cand_key] = ranked
            cached = _exact_pack_leg(ranked, fleet.cargo_capacity)
            if leg_cache is not None:
                leg_cache[cache_key] = cached

        leg_score, leg_feeder, leg_goods, leg_urgent = cached
        total_potential += leg_score
        focus_goods.update(leg_goods)
        if leg_feeder:
            any_feeder = True
            feeder_targets.append(dest_id)
        if leg_urgent:
            any_urgent = True

    top_goods = tuple(sorted(focus_goods))[: config.max_focus_goods_per_mandate]
    if total_potential <= 0 or total_ticks <= 0:
        return (0, top_goods, False, "NO_PROFIT")

    if any_feeder and config.enable_staple_feeder_bonus:
        total_potential *= config.staple_feeder_bonus_multiplier

    alpha = (
        config.distance_exponent_by_archetype[archetype]
        if config.enable_archetypes
        else Fraction(1, 1)
    )
    denom = exact_compute_loop_days_power(total_ticks, config.ticks_per_day, alpha, pcache)
    if denom <= 0:
        return (0, (), False, "INVALID:denom")
    score_int = max(1, int(round((total_potential / denom) * config.score_scale)))
    if any_feeder and feeder_targets:
        reason = f"FEEDER:staple@{feeder_targets[0]}"
    elif any_urgent:
        reason = f"TRUNK:urgent@{loop_ports[1]}"
    else:
        reason = f"TRUNK:{'->'.join(loop_ports)}"
    return (score_int, top_goods, any_feeder, reason)


def _exact_primary_staple(
    anchor_intel: CityMarketIntel, staple_good_ids: frozenset[str]
) -> tuple[str, Fraction] | None:
    best_gid: str | None = None
    best_cons = Fraction(0, 1)
    for gid in sorted(staple_good_ids):
        true_cons = anchor_intel.true_consumption_of(gid)
        if true_cons <= 0:
            continue
        if best_gid is None or true_cons > best_cons:
            best_gid = gid
            best_cons = true_cons
    if best_gid is None:
        return None
    return (best_gid, best_cons)


def _exact_deficient_home_staples(
    anchor_intel: CityMarketIntel | None,
    *,
    staple_good_ids: frozenset[str],
    threshold_days: Fraction,
    recovery_threshold_days: Fraction | None,
    continuing_rescue_goods: frozenset[str],
    archetype: MerchantArchetype,
) -> dict[str, Fraction]:
    if (
        archetype is not MerchantArchetype.REGIONAL_STAPLE
        or anchor_intel is None
        or threshold_days <= 0
        or not staple_good_ids
    ):
        return {}
    primary = _exact_primary_staple(anchor_intel, staple_good_ids)
    if primary is None:
        return {}
    primary_gid, true_cons = primary
    local_prod = anchor_intel.local_production_of(primary_gid)
    if local_prod >= true_cons:
        return {}
    stock = anchor_intel.stock_of(primary_gid).to_fraction()
    cons_ref = anchor_intel.consumption_of(primary_gid)
    stock_days = (stock / cons_ref) if cons_ref > 0 else Fraction(0, 1)
    eff_recovery = (
        max(threshold_days, recovery_threshold_days)
        if recovery_threshold_days is not None
        else threshold_days
    )
    limit = eff_recovery if primary_gid in continuing_rescue_goods else threshold_days
    return {primary_gid: stock_days} if stock_days < limit else {}


def _exact_home_fed_staple_goods(
    loop_ports: tuple[str, ...],
    *,
    anchor: str,
    deficient_home_staples: Mapping[str, Fraction],
    known_intels: Mapping[str, CityMarketIntel],
    packed_return_goods: AbstractSet[str],
) -> tuple[str, frozenset[str]]:
    if not deficient_home_staples or len(loop_ports) < 2 or anchor not in loop_ports:
        return ("", frozenset())
    return_orig = loop_ports[(loop_ports.index(anchor) - 1) % len(loop_ports)]
    orig_intel = known_intels.get(return_orig)
    if orig_intel is None:
        return (return_orig, frozenset())
    assert isinstance(orig_intel.price_model, FiveBandPriceModel)
    pm = orig_intel.price_model
    matched: set[str] = set()
    for gid in deficient_home_staples:
        if gid not in packed_return_goods:
            continue
        stock = orig_intel.stock_of(gid).to_fraction()
        if stock <= 0:
            continue
        cons_ref = orig_intel.consumption_of(gid)
        true_cons = orig_intel.true_consumption_of(gid)
        local_prod = orig_intel.local_production_of(gid)
        if local_prod <= true_cons:
            continue
        band = (
            PriceBand.BAND_4_GLUT
            if cons_ref <= 0
            else _exact_band_at_days(pm, gid, stock / cons_ref, orig_intel.is_specialty(gid))
        )
        if band is PriceBand.BAND_0_CRITICAL:
            continue
        matched.add(gid)
    return (return_orig, frozenset(matched))


def _exact_evaluate_feeder_priority(
    *,
    role: MandateRole,
    archetype: MerchantArchetype,
    is_home_bound: bool,
    anchor: str,
    loop_ports: tuple[str, ...],
    base_score: int,
    is_external_feeder: bool,
    base_reason: str,
    deficient_home_staples: Mapping[str, Fraction],
    most_urgent_home_staple: str | None,
    known_intels: Mapping[str, CityMarketIntel],
    packed_return_goods: AbstractSet[str],
    config: TraderAdvisorConfig,
) -> tuple[int, int, str, tuple[str, ...]]:
    if role is not MandateRole.STAPLE_FEEDER_LOOP:
        return (0, base_score, base_reason, ())
    if (
        archetype is MerchantArchetype.REGIONAL_STAPLE
        and is_home_bound
        and deficient_home_staples
    ):
        return_orig, home_fed = _exact_home_fed_staple_goods(
            loop_ports,
            anchor=anchor,
            deficient_home_staples=deficient_home_staples,
            known_intels=known_intels,
            packed_return_goods=packed_return_goods,
        )
        if home_fed:
            fed_sorted = tuple(sorted(home_fed))
            eff_score = base_score
            if (not is_external_feeder) and config.enable_staple_feeder_bonus:
                eff_score = max(
                    1,
                    int(round(Fraction(eff_score, 1) * config.staple_feeder_bonus_multiplier)),
                )
            tier = (
                3
                if (most_urgent_home_staple is not None and most_urgent_home_staple in home_fed)
                else 2
            )
            eff_reason = f"HOME_FEEDER:{'+'.join(fed_sorted)}@{return_orig}->{anchor}"
            return (tier, eff_score, eff_reason, fed_sorted)
    tier = 1 if is_external_feeder else 0
    return (tier, base_score, base_reason, ())


def exact_assign_guild_mandates(
    *,
    owner_key: str,
    archetype: MerchantArchetype,
    home_port_id: str | None,
    fleets: tuple[FleetProfile, ...],
    known_intels: Mapping[str, CityMarketIntel],
    distance_cells_by_pair: Mapping[tuple[str, str], Fraction],
    current_tick: int,
    config: TraderAdvisorConfig,
    existing_mandates: Mapping[str, FleetMandate] | None = None,
    trade_memory: MerchantTradeMemoryView | None = None,
    broken_fleet_ids: frozenset[str] = frozenset(),
    shallow_port_ids: frozenset[str] = frozenset(),
    lighterage_extra_stay_ticks: int = 0,
    lighterage_fee_per_deep_cap: Fraction = Fraction(0, 1),
) -> dict[str, FleetMandate]:
    del owner_key
    if not fleets:
        return {}
    if not config.enable_liner_loops:
        return {
            fl.fleet_id: FleetMandate(
                fleet_id=fl.fleet_id,
                role=MandateRole.OPPORTUNIST_ROAMER,
                loop_ports=(),
                focus_goods=(),
                issued_tick=current_tick,
                expected_daily_score=0,
                reason_tag="ROAMER:liner_loops_disabled",
            )
            for fl in fleets
        }

    profiles = exact_extract_profiles(known_intels, config)
    known_port_ids = tuple(sorted(known_intels.keys()))
    loop_pool_by_anchor: dict[str, tuple[tuple[str, ...], ...]] = {}
    leg_cache: dict[tuple[str, str, Fraction, Fraction], tuple[Fraction, bool, set[str], bool]] = {}
    leg_candidates_cache: dict[
        tuple[str, str, int], tuple[tuple[Fraction, Fraction, str, bool, bool], ...]
    ] = {}
    voyage_ticks_cache: dict[tuple[str, str, Fraction], int] = {}
    pow_cache: dict[tuple[int, int, int, int], Fraction] = {}
    spot_cache: dict[tuple[str, str], Fraction] = {}

    n_fleets = len(fleets)
    fleet_ids_set = {fl.fleet_id for fl in fleets}
    reuse_roles = (
        config.enable_mandate_hysteresis
        and existing_mandates is not None
        and set(existing_mandates.keys()) == fleet_ids_set
    )
    roles_by_fleet: dict[str, MandateRole] = {}
    if reuse_roles and existing_mandates is not None:
        for fl in fleets:
            roles_by_fleet[fl.fleet_id] = existing_mandates[fl.fleet_id].role
    else:
        if n_fleets == 1:
            roles_by_fleet[fleets[0].fleet_id] = (
                MandateRole.STAPLE_FEEDER_LOOP
                if archetype is MerchantArchetype.REGIONAL_STAPLE
                else MandateRole.TRUNK_TRADE_LOOP
            )
        else:
            num_liners = max(
                1, min(n_fleets - 1, _round_half_up_ratio(n_fleets, config.liner_fleet_ratio))
            )
            num_roamers = n_fleets - num_liners
            roamer_candidates = sorted(fleets, key=lambda f: f.fleet_id, reverse=True)
            if config.prefer_shallow_draft_for_feeder:
                roamer_candidates.sort(
                    key=lambda f: (
                        1 if f.has_deep_draft_ship else 0,
                        -f.speed_cells_per_tick,
                        f.cargo_capacity,
                    )
                )
            else:
                roamer_candidates.sort(
                    key=lambda f: (f.cargo_capacity, -f.speed_cells_per_tick)
                )
            roamer_ids = {f.fleet_id for f in roamer_candidates[:num_roamers]}
            for fid in roamer_ids:
                roles_by_fleet[fid] = MandateRole.OPPORTUNIST_ROAMER

            liners = [f for f in fleets if f.fleet_id not in roamer_ids]
            if len(liners) == 1:
                only_l = liners[0]
                roles_by_fleet[only_l.fleet_id] = (
                    MandateRole.STAPLE_FEEDER_LOOP
                    if archetype is MerchantArchetype.REGIONAL_STAPLE
                    else MandateRole.TRUNK_TRADE_LOOP
                )
            else:
                feeder_cnt = len(liners) // 2
                if config.prefer_shallow_draft_for_feeder:
                    liners_for_feeder = sorted(
                        liners,
                        key=lambda f: (
                            1 if f.has_deep_draft_ship else 0,
                            f.deep_draft_cargo_capacity if f.has_deep_draft_ship else Fraction(0),
                            f.cargo_capacity if f.has_deep_draft_ship else -f.cargo_capacity,
                            -f.speed_cells_per_tick,
                            f.fleet_id,
                        ),
                    )
                else:
                    liners_for_feeder = sorted(
                        liners,
                        key=lambda f: (f.cargo_capacity, -f.speed_cells_per_tick, f.fleet_id),
                    )
                feeder_ids = {f.fleet_id for f in liners_for_feeder[:feeder_cnt]}
                for f in liners:
                    roles_by_fleet[f.fleet_id] = (
                        MandateRole.STAPLE_FEEDER_LOOP
                        if f.fleet_id in feeder_ids
                        else MandateRole.TRUNK_TRADE_LOOP
                    )

    result: dict[str, FleetMandate] = {}
    for fl in fleets:
        if roles_by_fleet[fl.fleet_id] is MandateRole.OPPORTUNIST_ROAMER:
            result[fl.fleet_id] = FleetMandate(
                fleet_id=fl.fleet_id,
                role=MandateRole.OPPORTUNIST_ROAMER,
                loop_ports=(),
                focus_goods=(),
                issued_tick=current_tick,
                expected_daily_score=0,
                reason_tag="ROAMER:flexible_arbitrage",
            )

    liner_fleets = [
        fl for fl in fleets if roles_by_fleet[fl.fleet_id] is not MandateRole.OPPORTUNIST_ROAMER
    ]
    if config.prefer_shallow_draft_for_feeder:
        if archetype is MerchantArchetype.REGIONAL_STAPLE:
            liner_fleets.sort(
                key=lambda f: (
                    0 if roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP else 1,
                    (1 if f.has_deep_draft_ship else 0)
                    if roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP
                    else (0 if f.has_deep_draft_ship else 1),
                    f.deep_draft_cargo_capacity
                    if (
                        roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP
                        and f.has_deep_draft_ship
                    )
                    else (
                        -f.deep_draft_cargo_capacity
                        if roles_by_fleet[f.fleet_id] is not MandateRole.STAPLE_FEEDER_LOOP
                        else Fraction(0)
                    ),
                    f.cargo_capacity
                    if (
                        roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP
                        and f.has_deep_draft_ship
                    )
                    else -f.cargo_capacity,
                    f.fleet_id,
                )
            )
        else:
            liner_fleets.sort(
                key=lambda f: (
                    0 if roles_by_fleet[f.fleet_id] is MandateRole.TRUNK_TRADE_LOOP else 1,
                    0 if f.has_deep_draft_ship else 1,
                    -f.deep_draft_cargo_capacity,
                    -f.cargo_capacity,
                    f.fleet_id,
                )
            )
    elif archetype is MerchantArchetype.REGIONAL_STAPLE:
        liner_fleets.sort(
            key=lambda f: (
                0 if roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP else 1,
                f.cargo_capacity,
                f.fleet_id,
            )
        )
    else:
        liner_fleets.sort(
            key=lambda f: (
                0 if roles_by_fleet[f.fleet_id] is MandateRole.TRUNK_TRADE_LOOP else 1,
                -f.cargo_capacity,
                f.fleet_id,
            )
        )

    used_ext_sets: list[frozenset[str]] = []
    used_ext_ports: set[str] = set()
    home_deficits_cache: dict[
        tuple[str, MerchantArchetype, frozenset[str]], dict[str, Fraction]
    ] = {}

    for fl in liner_fleets:
        role = roles_by_fleet[fl.fleet_id]
        is_home_bound = fl.bound_to_home_port and home_port_id is not None
        anchor = home_port_id if is_home_bound and home_port_id is not None else fl.current_or_dest_port_id
        if anchor not in loop_pool_by_anchor:
            loop_pool_by_anchor[anchor] = exact_generate_candidate_loops(
                anchor, known_port_ids, profiles, distance_cells_by_pair, config
            )
        candidate_loops = loop_pool_by_anchor[anchor]

        deficient_home_staples: dict[str, Fraction] = {}
        most_urgent_home_staple: str | None = None
        if (
            archetype is MerchantArchetype.REGIONAL_STAPLE
            and is_home_bound
            and role is MandateRole.STAPLE_FEEDER_LOOP
        ):
            prev_m = existing_mandates.get(fl.fleet_id) if existing_mandates is not None else None
            continuing_rescue = (
                frozenset(prev_m.home_rescue_goods)
                if (
                    prev_m is not None
                    and prev_m.role is MandateRole.STAPLE_FEEDER_LOOP
                    and prev_m.home_rescue_goods
                )
                else frozenset()
            )
            dkey = (anchor, archetype, continuing_rescue)
            if dkey not in home_deficits_cache:
                home_deficits_cache[dkey] = _exact_deficient_home_staples(
                    known_intels.get(anchor),
                    staple_good_ids=config.staple_good_ids,
                    threshold_days=config.home_staple_deficit_stock_days,
                    recovery_threshold_days=config.home_staple_recovery_stock_days,
                    continuing_rescue_goods=continuing_rescue,
                    archetype=archetype,
                )
            deficient_home_staples = home_deficits_cache[dkey]
            if deficient_home_staples:
                most_urgent_home_staple = min(
                    deficient_home_staples,
                    key=lambda gid: (deficient_home_staples[gid], gid),
                )

        scored: list[
            tuple[
                tuple[int, int, int, int, int, tuple[str, ...]],
                tuple[str, ...],
                int,
                tuple[str, ...],
                str,
                int,
                tuple[str, ...],
            ]
        ] = []
        for loop in candidate_loops:
            ext_set = (
                frozenset(p for p in loop if p != anchor)
                if is_home_bound
                else frozenset(loop)
            )
            if ext_set in used_ext_sets:
                continue
            sc, goods, is_feeder, reason = exact_score_candidate_loop(
                loop_ports=loop,
                fleet=fl,
                archetype=archetype,
                known_intels=known_intels,
                profiles=profiles,
                distance_cells_by_pair=distance_cells_by_pair,
                current_tick=current_tick,
                config=config,
                trade_memory=trade_memory,
                shallow_port_ids=shallow_port_ids,
                lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                leg_cache=leg_cache,
                leg_candidates_cache=leg_candidates_cache,
                voyage_ticks_cache=voyage_ticks_cache,
                pow_cache=pow_cache,
                spot_cache=spot_cache,
            )
            if sc <= 0:
                continue
            ret_orig = loop[(loop.index(anchor) - 1) % len(loop)] if anchor in loop else ""
            ret_cached = (
                leg_cache.get((ret_orig, anchor, fl.cargo_capacity, fl.speed_cells_per_tick))
                if (is_home_bound and deficient_home_staples and ret_orig)
                else None
            )
            packed_ret = ret_cached[2] if ret_cached is not None else frozenset()
            tier, eff_sc, eff_reason, home_rescue_goods = _exact_evaluate_feeder_priority(
                role=role,
                archetype=archetype,
                is_home_bound=is_home_bound,
                anchor=anchor,
                loop_ports=loop,
                base_score=sc,
                is_external_feeder=is_feeder,
                base_reason=reason,
                deficient_home_staples=deficient_home_staples,
                most_urgent_home_staple=most_urgent_home_staple,
                known_intels=known_intels,
                packed_return_goods=packed_ret,
                config=config,
            )
            disjoint_bonus = 1 if not (ext_set & used_ext_ports) else 0
            shallow_pref = 0
            if config.prefer_shallow_draft_for_feeder and shallow_port_ids:
                shallow_cnt = sum(1 for p in loop if p in shallow_port_ids)
                if fl.has_deep_draft_ship:
                    shallow_pref = -shallow_cnt
                elif role is MandateRole.STAPLE_FEEDER_LOOP:
                    shallow_pref = shallow_cnt
            sort_key = (tier, disjoint_bonus, eff_sc, shallow_pref, -len(loop), loop)
            scored.append((sort_key, loop, eff_sc, goods, eff_reason, tier, home_rescue_goods))

        scored.sort(
            key=lambda item: (
                -item[0][0],
                -item[0][1],
                -item[0][2],
                -item[0][3],
                -item[0][4],
                item[0][5],
            )
        )
        chosen_loop: tuple[str, ...] = ()
        chosen_score = 0
        chosen_goods: tuple[str, ...] = ()
        chosen_reason = "NO_VIABLE_LOOP"
        chosen_tier = 0
        chosen_home_rescue_goods: tuple[str, ...] = ()
        if scored:
            (
                _,
                chosen_loop,
                chosen_score,
                chosen_goods,
                chosen_reason,
                chosen_tier,
                chosen_home_rescue_goods,
            ) = scored[0]

        if (
            config.enable_mandate_hysteresis
            and existing_mandates is not None
            and fl.fleet_id in existing_mandates
            and fl.fleet_id not in broken_fleet_ids
        ):
            old_m = existing_mandates[fl.fleet_id]
            if len(old_m.loop_ports) >= 2 and anchor in old_m.loop_ports:
                old_ext = (
                    frozenset(p for p in old_m.loop_ports if p != anchor)
                    if is_home_bound
                    else frozenset(old_m.loop_ports)
                )
                if old_ext not in used_ext_sets:
                    old_sc, old_goods, old_is_feeder, old_reason = exact_score_candidate_loop(
                        loop_ports=old_m.loop_ports,
                        fleet=fl,
                        archetype=archetype,
                        known_intels=known_intels,
                        profiles=profiles,
                        distance_cells_by_pair=distance_cells_by_pair,
                        current_tick=current_tick,
                        config=config,
                        trade_memory=trade_memory,
                        shallow_port_ids=shallow_port_ids,
                        lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                        lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                        leg_cache=leg_cache,
                        leg_candidates_cache=leg_candidates_cache,
                        voyage_ticks_cache=voyage_ticks_cache,
                        pow_cache=pow_cache,
                        spot_cache=spot_cache,
                    )
                    if old_sc > 0:
                        ret_orig = old_m.loop_ports[(old_m.loop_ports.index(anchor) - 1) % len(old_m.loop_ports)]
                        ret_cached = (
                            leg_cache.get((ret_orig, anchor, fl.cargo_capacity, fl.speed_cells_per_tick))
                            if (is_home_bound and deficient_home_staples)
                            else None
                        )
                        old_packed_ret = ret_cached[2] if ret_cached is not None else frozenset()
                        old_tier, old_eff_sc, old_eff_reason, old_home_rescue = (
                            _exact_evaluate_feeder_priority(
                                role=role,
                                archetype=archetype,
                                is_home_bound=is_home_bound,
                                anchor=anchor,
                                loop_ports=old_m.loop_ports,
                                base_score=old_sc,
                                is_external_feeder=old_is_feeder,
                                base_reason=old_reason,
                                deficient_home_staples=deficient_home_staples,
                                most_urgent_home_staple=most_urgent_home_staple,
                                known_intels=known_intels,
                                packed_return_goods=old_packed_ret,
                                config=config,
                            )
                        )
                        force_upgrade = chosen_tier >= 2 and old_tier < chosen_tier
                        if (not force_upgrade) and (
                            not chosen_loop
                            or Fraction(chosen_score, 1)
                            < Fraction(old_eff_sc, 1) * config.mandate_switch_hysteresis_ratio
                        ):
                            chosen_loop = old_m.loop_ports
                            chosen_score = old_eff_sc
                            chosen_goods = old_goods
                            chosen_reason = old_eff_reason
                            chosen_tier = old_tier
                            chosen_home_rescue_goods = old_home_rescue

        if not chosen_loop:
            result[fl.fleet_id] = FleetMandate(
                fleet_id=fl.fleet_id,
                role=MandateRole.OPPORTUNIST_ROAMER,
                loop_ports=(),
                focus_goods=(),
                issued_tick=current_tick,
                expected_daily_score=0,
                reason_tag="ROAMER:fallback_no_viable_loop",
            )
            continue

        chosen_ext = (
            frozenset(p for p in chosen_loop if p != anchor)
            if is_home_bound
            else frozenset(chosen_loop)
        )
        used_ext_sets.append(chosen_ext)
        used_ext_ports.update(chosen_ext)
        result[fl.fleet_id] = FleetMandate(
            fleet_id=fl.fleet_id,
            role=role,
            loop_ports=chosen_loop,
            focus_goods=chosen_goods,
            issued_tick=current_tick,
            expected_daily_score=chosen_score,
            reason_tag=chosen_reason,
            home_rescue_goods=chosen_home_rescue_goods,
        )

    if config.prefer_shallow_draft_for_feeder and shallow_port_ids:
        fleet_by_id = {fl.fleet_id: fl for fl in liner_fleets}
        assigned_liner_ids = sorted(
            fid
            for fid, m in result.items()
            if m.role is not MandateRole.OPPORTUNIST_ROAMER and m.loop_ports
        )
        if len(assigned_liner_ids) >= 2:
            max_swap_iters = len(assigned_liner_ids) * (len(assigned_liner_ids) - 1)
            for _ in range(max_swap_iters):
                swapped = False
                for idx_a in range(len(assigned_liner_ids)):
                    fid_a = assigned_liner_ids[idx_a]
                    m_a = result[fid_a]
                    if m_a.home_rescue_goods:
                        continue
                    fl_a = fleet_by_id[fid_a]
                    d_a = fl_a.deep_draft_cargo_capacity if fl_a.has_deep_draft_ship else Fraction(0)
                    s_a = sum(1 for p in m_a.loop_ports if p in shallow_port_ids)
                    is_hb_a = fl_a.bound_to_home_port and home_port_id is not None
                    anchor_a = home_port_id if is_hb_a and home_port_id is not None else fl_a.current_or_dest_port_id
                    for idx_b in range(idx_a + 1, len(assigned_liner_ids)):
                        fid_b = assigned_liner_ids[idx_b]
                        m_b = result[fid_b]
                        if m_b.home_rescue_goods:
                            continue
                        fl_b = fleet_by_id[fid_b]
                        d_b = fl_b.deep_draft_cargo_capacity if fl_b.has_deep_draft_ship else Fraction(0)
                        s_b = sum(1 for p in m_b.loop_ports if p in shallow_port_ids)
                        if (d_a - d_b) * (s_a - s_b) <= 0:
                            continue
                        is_hb_b = fl_b.bound_to_home_port and home_port_id is not None
                        anchor_b = home_port_id if is_hb_b and home_port_id is not None else fl_b.current_or_dest_port_id
                        if anchor_a not in m_b.loop_ports or anchor_b not in m_a.loop_ports:
                            continue
                        sc_ab, goods_ab, is_feeder_ab, reason_ab = exact_score_candidate_loop(
                            loop_ports=m_b.loop_ports,
                            fleet=fl_a,
                            archetype=archetype,
                            known_intels=known_intels,
                            profiles=profiles,
                            distance_cells_by_pair=distance_cells_by_pair,
                            current_tick=current_tick,
                            config=config,
                            trade_memory=trade_memory,
                            shallow_port_ids=shallow_port_ids,
                            lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                            lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                            leg_cache=leg_cache,
                            leg_candidates_cache=leg_candidates_cache,
                            voyage_ticks_cache=voyage_ticks_cache,
                            pow_cache=pow_cache,
                            spot_cache=spot_cache,
                        )
                        if sc_ab <= 0:
                            continue
                        sc_ba, goods_ba, is_feeder_ba, reason_ba = exact_score_candidate_loop(
                            loop_ports=m_a.loop_ports,
                            fleet=fl_b,
                            archetype=archetype,
                            known_intels=known_intels,
                            profiles=profiles,
                            distance_cells_by_pair=distance_cells_by_pair,
                            current_tick=current_tick,
                            config=config,
                            trade_memory=trade_memory,
                            shallow_port_ids=shallow_port_ids,
                            lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                            lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                            leg_cache=leg_cache,
                            leg_candidates_cache=leg_candidates_cache,
                            voyage_ticks_cache=voyage_ticks_cache,
                            pow_cache=pow_cache,
                            spot_cache=spot_cache,
                        )
                        if sc_ba <= 0:
                            continue
                        _, eff_sc_ab, eff_reason_ab, rescue_ab = _exact_evaluate_feeder_priority(
                            role=m_a.role,
                            archetype=archetype,
                            is_home_bound=is_hb_a,
                            anchor=anchor_a,
                            loop_ports=m_b.loop_ports,
                            base_score=sc_ab,
                            is_external_feeder=is_feeder_ab,
                            base_reason=reason_ab,
                            deficient_home_staples={},
                            most_urgent_home_staple=None,
                            known_intels=known_intels,
                            packed_return_goods=frozenset(),
                            config=config,
                        )
                        _, eff_sc_ba, eff_reason_ba, rescue_ba = _exact_evaluate_feeder_priority(
                            role=m_b.role,
                            archetype=archetype,
                            is_home_bound=is_hb_b,
                            anchor=anchor_b,
                            loop_ports=m_a.loop_ports,
                            base_score=sc_ba,
                            is_external_feeder=is_feeder_ba,
                            base_reason=reason_ba,
                            deficient_home_staples={},
                            most_urgent_home_staple=None,
                            known_intels=known_intels,
                            packed_return_goods=frozenset(),
                            config=config,
                        )
                        if eff_sc_ab <= 0 or eff_sc_ba <= 0 or rescue_ab or rescue_ba:
                            continue
                        result[fid_a] = FleetMandate(
                            fleet_id=fid_a,
                            role=m_a.role,
                            loop_ports=m_b.loop_ports,
                            focus_goods=goods_ab,
                            issued_tick=current_tick,
                            expected_daily_score=eff_sc_ab,
                            reason_tag=eff_reason_ab,
                            home_rescue_goods=m_a.home_rescue_goods,
                        )
                        result[fid_b] = FleetMandate(
                            fleet_id=fid_b,
                            role=m_b.role,
                            loop_ports=m_a.loop_ports,
                            focus_goods=goods_ba,
                            issued_tick=current_tick,
                            expected_daily_score=eff_sc_ba,
                            reason_tag=eff_reason_ba,
                            home_rescue_goods=m_b.home_rescue_goods,
                        )
                        swapped = True
                        break
                    if swapped:
                        break
                if not swapped:
                    break

    return result


# ================================================================ 情境建構器

def _make_intel(
    *,
    city_id: str,
    price_model: FiveBandPriceModel,
    consumption: Mapping[str, Fraction],
    specialty_goods: frozenset[str],
    stocks_whole: Mapping[str, int],
    qty_scale: int = 100,
    money_scale: int = 100,
    trade_tax_rate: Fraction = Fraction(1, 20),
    observed_tick: int = 0,
    buy_orders_by_good: dict[str, tuple[BuyOrderIntelEntry, ...]] | None = None,
    local_daily_production: dict[str, Fraction] | None = None,
    true_daily_consumption: dict[str, Fraction] | None = None,
) -> CityMarketIntel:
    return CityMarketIntel(
        city_id=city_id,
        qty_scale=qty_scale,
        money_scale=money_scale,
        trade_tax_rate=trade_tax_rate,
        price_model=price_model,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(dict(consumption)),
        specialty_goods=specialty_goods,
        stocks_by_good={g: Quantity.from_whole(v, qty_scale) for g, v in stocks_whole.items()},
        observed_tick=observed_tick,
        buy_orders_by_good=buy_orders_by_good or {},
        local_daily_production=local_daily_production,
        true_daily_consumption=(
            DailyConsumptionSnapshot.from_mapping(true_daily_consumption)
            if true_daily_consumption is not None
            else None
        ),
    )


def _apply_cfg_overrides(base: TraderAdvisorConfig, ov: Mapping[str, Any]) -> TraderAdvisorConfig:
    kw: dict[str, Any] = {}
    for k, v in ov.items():
        if k == "distance_exponent_by_archetype":
            kw[k] = {MerchantArchetype(ak): bf_from_pair(av) for ak, av in v.items()}
        elif k in (
            "mandate_switch_hysteresis_ratio",
            "staple_feeder_low_stock_days",
            "home_staple_deficit_stock_days",
            "home_staple_recovery_stock_days",
            "home_staple_self_rescue_bonus",
            "staple_feeder_bonus_multiplier",
            "liner_fleet_ratio",
            "burn_realization_threshold",
            "burn_initial_discount_ratio",
            "algebraic_dest_depth_days",
            "default_good_cargo_space",
        ):
            kw[k] = bf_from_pair(v)
        elif k == "per_good_cargo_spaces":
            kw[k] = {gk: bf_from_pair(gv) for gk, gv in v.items()}
        elif k == "staple_good_ids":
            kw[k] = frozenset(v)
        else:
            kw[k] = v
    return replace(base, **kw)


def _math_power_cases() -> list[dict[str, Any]]:
    cases = [
        (24, 24, Fraction(6, 5)),
        (48, 24, Fraction(1, 1)),
        (16, 24, Fraction(6, 5)),
        (30, 24, Fraction(6, 5)),
        (56, 24, Fraction(9, 10)),
        (127, 24, Fraction(7, 4)),
        (312, 24, Fraction(1, 3)),
        (19, 24, Fraction(5, 3)),
        (72, 24, Fraction(2, 1)),
        (100, 24, Fraction(3, 2)),
    ]
    pcache: dict[tuple[int, int, int, int], Fraction] = {}
    out: list[dict[str, Any]] = []
    for tt, tpd, alpha in cases:
        res = exact_compute_loop_days_power(tt, tpd, alpha, pcache)
        out.append({
            "total_ticks": tt,
            "ticks_per_day": tpd,
            "alpha": bf_pair(alpha),
            "expected": bf_pair(res),
        })
    return out


def _config_validation_cases(base_cfg: TraderAdvisorConfig) -> list[dict[str, Any]]:
    del base_cfg
    out: list[dict[str, Any]] = [{"name": "valid_default", "overrides": {}, "ok": True, "error": ""}]
    bad_specs: list[tuple[str, dict[str, Any], str]] = [
        ("bad_bool_type", {"enabled": 1}, "ValueError"),
        ("bad_review_interval", {"review_interval_days": 0}, "ValueError"),
        ("bad_hysteresis_lt_1", {"mandate_switch_hysteresis_ratio": ["4", "5"]}, "ValueError"),
        (
            "bad_recovery_lt_deficit",
            {
                "home_staple_deficit_stock_days": ["8", "1"],
                "home_staple_recovery_stock_days": ["5", "1"],
            },
            "ValueError",
        ),
        ("bad_triangle_legs_high", {"triangle_min_complementary_legs": 4}, "ValueError"),
        ("bad_liner_ratio_gt_1", {"liner_fleet_ratio": ["11", "10"]}, "ValueError"),
        (
            "bad_zero_exponent",
            {
                "distance_exponent_by_archetype": {
                    "regional_staple": ["0", "1"],
                    "trunk_merchant": ["1", "1"],
                    "venture_arbitrageur": ["9", "10"],
                }
            },
            "ValueError",
        ),
        (
            "bad_missing_archetype",
            {
                "staple_score_multiplier_by_archetype": {
                    "regional_staple": ["5", "4"],
                    "trunk_merchant": ["1", "1"],
                }
            },
            "ValueError",
        ),
    ]
    for name, ov, err in bad_specs:
        out.append({"name": name, "overrides": ov, "ok": False, "error": err})
    return out


def _burn_memory_cases(base_cfg: TraderAdvisorConfig) -> list[dict[str, Any]]:
    cfg = replace(base_cfg, enabled=True, enable_burn_memory=True)
    mem_full = MerchantTradeMemoryView(
        records_by_key={("b", "grain"): FleetBurnRecord("b", "grain", 24, Fraction(1, 1))}
    )
    mem_half = MerchantTradeMemoryView(
        records_by_key={("b", "grain"): FleetBurnRecord("b", "grain", 0, Fraction(1, 2))}
    )
    mem_heavy = MerchantTradeMemoryView(
        records_by_key={("b", "grain"): FleetBurnRecord("b", "grain", 0, Fraction(4, 1))}
    )
    specs: list[tuple[str, MerchantTradeMemoryView | None, str, str, int, bool]] = [
        ("age_negative_future_burn", mem_full, "b", "grain", 0, True),
        ("age_0_initial_discount", mem_full, "b", "grain", 24, True),
        ("age_7d_half_recovered", mem_full, "b", "grain", 24 + 7 * 24, True),
        ("age_14d_full_recovered", mem_full, "b", "grain", 24 + 14 * 24, True),
        ("half_severity_at_0", mem_half, "b", "grain", 0, True),
        ("heavy_severity_floor_clamp_0", mem_heavy, "b", "grain", 0, True),
        ("burn_memory_disabled", mem_full, "b", "grain", 24, False),
        ("missing_key", mem_full, "c", "grain", 24, True),
    ]
    out: list[dict[str, Any]] = []
    for name, mem, pid, gid, tick, enabled in specs:
        c = replace(cfg, enable_burn_memory=enabled)
        res = mem.burn_multiplier(pid, gid, current_tick=tick, config=c) if mem is not None else Fraction(1, 1)
        out.append({
            "name": name,
            "records": memory_to_json(mem),
            "port_id": pid,
            "good_id": gid,
            "current_tick": tick,
            "enable_burn_memory": enabled,
            "expected": bf_pair(res),
        })
    return out


def _build_synthetic_bundle(
    base_cfg: TraderAdvisorConfig,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    scenarios: list[dict[str, Any]] = []
    runtime_checks: list[dict[str, Any]] = []
    q_scale = 100
    m_scale = 100
    tax = Fraction(1, 20)

    def _run_and_pack_check(
        kind: str,
        *,
        cfg: TraderAdvisorConfig,
        cfg_ov: Mapping[str, Any],
        intels: Mapping[str, CityMarketIntel],
        dists: Mapping[tuple[str, str], Fraction],
        shallow_ports: frozenset[str] = frozenset(),
        lt_stay: int = 0,
        lt_fee: Fraction = Fraction(0, 1),
        kwargs: Mapping[str, Any],
    ) -> dict[str, Any]:
        eff_cfg = _apply_cfg_overrides(cfg, cfg_ov)
        entry: dict[str, Any] = {
            "kind": kind,
            "config_overrides": dict(cfg_ov),
        }
        if kind == "extract_profiles":
            profs = exact_extract_profiles(intels, eff_cfg)
            entry["expected"] = {cid: {k: list(v) for k, v in p.items()} for cid, p in profs.items()}
            runtime_checks.append({
                "kind": kind, "cfg": eff_cfg, "intels": intels, "expected": profs,
            })
        elif kind == "candidate_loops":
            profs = exact_extract_profiles(intels, eff_cfg)
            anchor = str(kwargs["anchor_port_id"])
            loops = exact_generate_candidate_loops(
                anchor, sorted(intels.keys()), profs, dists, eff_cfg
            )
            entry["anchor_port_id"] = anchor
            entry["expected"] = [list(lp) for lp in loops]
            runtime_checks.append({
                "kind": kind, "cfg": eff_cfg, "intels": intels, "dists": dists,
                "anchor": anchor, "expected": loops,
            })
        elif kind == "score_loop":
            profs = exact_extract_profiles(intels, eff_cfg)
            fl: FleetProfile = kwargs["fleet"]
            arch: MerchantArchetype = kwargs["archetype"]
            loop: tuple[str, ...] = kwargs["loop_ports"]
            tick = int(kwargs["current_tick"])
            mem: MerchantTradeMemoryView | None = kwargs.get("trade_memory")
            sc_tuple = exact_score_candidate_loop(
                loop_ports=loop,
                fleet=fl,
                archetype=arch,
                known_intels=intels,
                profiles=profs,
                distance_cells_by_pair=dists,
                current_tick=tick,
                config=eff_cfg,
                trade_memory=mem,
                shallow_port_ids=shallow_ports,
                lighterage_extra_stay_ticks=lt_stay,
                lighterage_fee_per_deep_cap=lt_fee,
            )
            sc, goods, is_f, reason = sc_tuple
            entry.update({
                "loop_ports": list(loop),
                "fleet": fleet_to_json(fl),
                "archetype": arch.value,
                "current_tick": tick,
                "trade_memory": memory_to_json(mem),
                "expected": {
                    "score": sc,
                    "focus_goods": list(goods),
                    "is_feeder": is_f,
                    "reason": reason,
                },
            })
            runtime_checks.append({
                "kind": kind, "cfg": eff_cfg, "intels": intels, "dists": dists,
                "loop_ports": loop, "fleet": fl, "archetype": arch, "current_tick": tick,
                "trade_memory": mem, "shallow_ports": shallow_ports,
                "lt_stay": lt_stay, "lt_fee": lt_fee, "expected": sc_tuple,
            })
        elif kind == "assign_mandates":
            owner_key = str(kwargs.get("owner_key", "trader:t"))
            arch = kwargs["archetype"]
            hp = kwargs.get("home_port_id")
            fleets: tuple[FleetProfile, ...] = kwargs["fleets"]
            tick = int(kwargs.get("current_tick", 0))
            ex: dict[str, FleetMandate] | None = kwargs.get("existing_mandates")
            mem = kwargs.get("trade_memory")
            broken: frozenset[str] = kwargs.get("broken_fleet_ids", frozenset())
            intels_override: Mapping[str, CityMarketIntel] | None = kwargs.get("intels_override")
            eff_intels = intels_override if intels_override is not None else intels
            mandates = exact_assign_guild_mandates(
                owner_key=owner_key,
                archetype=arch,
                home_port_id=hp,
                fleets=fleets,
                known_intels=eff_intels,
                distance_cells_by_pair=dists,
                current_tick=tick,
                config=eff_cfg,
                existing_mandates=ex,
                trade_memory=mem,
                broken_fleet_ids=broken,
                shallow_port_ids=shallow_ports,
                lighterage_extra_stay_ticks=lt_stay,
                lighterage_fee_per_deep_cap=lt_fee,
            )
            entry.update({
                "owner_key": owner_key,
                "archetype": arch.value,
                "home_port_id": hp,
                "fleets": [fleet_to_json(f) for f in fleets],
                "current_tick": tick,
                "existing_mandates": (
                    {k: mandate_to_json(v) for k, v in sorted(ex.items())}
                    if ex is not None
                    else None
                ),
                "trade_memory": memory_to_json(mem),
                "broken_fleet_ids": sorted(broken),
                "intels_override": (
                    {cid: intel_to_json(it) for cid, it in sorted(intels_override.items())}
                    if intels_override is not None
                    else None
                ),
                "expected": {
                    k: mandate_to_json(v) for k, v in sorted(mandates.items())
                },
            })
            runtime_checks.append({
                "kind": kind, "name": owner_key, "cfg": eff_cfg, "intels": eff_intels,
                "dists": dists, "owner_key": owner_key, "archetype": arch,
                "home_port_id": hp, "fleets": fleets, "current_tick": tick,
                "existing_mandates": ex, "trade_memory": mem, "broken": broken,
                "shallow_ports": shallow_ports, "lt_stay": lt_stay, "lt_fee": lt_fee,
                "expected": mandates,
            })
        return entry

    # --- Scenario 1: Parity, burn memory, edge error loops & dynamic roles (N=0,1,2,2-renamed,3,5)
    profs_1 = {"grain": _good_profile(10), "cloth": _good_profile(30)}
    pm_1 = FiveBandPriceModel(profs_1)
    cons_1 = {"grain": Fraction(5, 1), "cloth": Fraction(2, 1)}
    intels_1 = {
        "h": _make_intel(
            city_id="h", price_model=pm_1, consumption=cons_1,
            specialty_goods=frozenset({"grain"}), stocks_whole={"grain": 600, "cloth": 4},
        ),
        "b": _make_intel(
            city_id="b", price_model=pm_1, consumption=cons_1,
            specialty_goods=frozenset({"cloth"}), stocks_whole={"grain": 4, "cloth": 500},
        ),
        "c": _make_intel(
            city_id="c", price_model=pm_1, consumption=cons_1,
            specialty_goods=frozenset(), stocks_whole={"grain": 10, "cloth": 10},
        ),
    }
    dists_1 = {
        ("h", "b"): Fraction(4, 1), ("b", "h"): Fraction(4, 1),
        ("h", "c"): Fraction(6, 1), ("c", "h"): Fraction(6, 1),
        ("b", "c"): Fraction(5, 1), ("c", "b"): Fraction(5, 1),
    }
    ex_1 = {
        "fl_1": FleetMandate("fl_1", MandateRole.TRUNK_TRADE_LOOP, ("h", "b"), ("grain", "cloth"), 0, 500, "old"),
    }
    mem_1 = MerchantTradeMemoryView(records_by_key={("c", "cloth"): FleetBurnRecord("c", "cloth", 10, Fraction(1, 1))})
    fl_1_pair = (
        FleetProfile("fl_1", "h", True, "h", Fraction(80, 1), Fraction(1, 1)),
        FleetProfile("fl_2", "h", True, "h", Fraction(40, 1), Fraction(3, 2)),
    )
    fl_5 = tuple(
        FleetProfile(f"f_{i}", "h", True, "h", Fraction(20 + i * 30, 1), Fraction(2, 1) - Fraction(i, 10))
        for i in range(5)
    )
    checks_1 = [
        _run_and_pack_check("extract_profiles", cfg=base_cfg, cfg_ov={}, intels=intels_1, dists=dists_1, kwargs={}),
        _run_and_pack_check("candidate_loops", cfg=base_cfg, cfg_ov={}, intels=intels_1, dists=dists_1, kwargs={"anchor_port_id": "h"}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov={}, intels=intels_1, dists=dists_1, kwargs={"loop_ports": ("h",), "fleet": fl_1_pair[0], "archetype": MerchantArchetype.TRUNK_MERCHANT, "current_tick": 0}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov={}, intels=intels_1, dists=dists_1, kwargs={"loop_ports": ("h", "z_missing"), "fleet": fl_1_pair[0], "archetype": MerchantArchetype.TRUNK_MERCHANT, "current_tick": 0}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov={}, intels=intels_1, dists=dists_1, kwargs={"loop_ports": ("h", "c"), "fleet": fl_1_pair[0], "archetype": MerchantArchetype.TRUNK_MERCHANT, "current_tick": 48, "trade_memory": mem_1}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={}, intels=intels_1, dists=dists_1, kwargs={"owner_key": "player:p1", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "h", "fleets": (), "current_tick": 0}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"enable_liner_loops": False}, intels=intels_1, dists=dists_1, kwargs={"owner_key": "trader:off", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "h", "fleets": fl_1_pair, "current_tick": 24}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={}, intels=intels_1, dists=dists_1, kwargs={"owner_key": "trader:m_a", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "h", "fleets": fl_1_pair, "current_tick": 48, "existing_mandates": ex_1, "trade_memory": mem_1}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"prefer_shallow_draft_for_feeder": False}, intels=intels_1, dists=dists_1, kwargs={
            "owner_key": "trader:rename_a", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "h",
            "fleets": (
                FleetProfile("zz_small_fast", "h", True, "h", Fraction(20, 1), Fraction(3, 1)),
                FleetProfile("aa_big_slow", "h", True, "h", Fraction(120, 1), Fraction(1, 1)),
            ), "current_tick": 0,
        }),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"prefer_shallow_draft_for_feeder": False}, intels=intels_1, dists=dists_1, kwargs={
            "owner_key": "trader:rename_b", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "h",
            "fleets": (
                FleetProfile("aa_small_fast", "h", True, "h", Fraction(20, 1), Fraction(3, 1)),
                FleetProfile("zz_big_slow", "h", True, "h", Fraction(120, 1), Fraction(1, 1)),
            ), "current_tick": 0,
        }),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"prefer_shallow_draft_for_feeder": False}, intels=intels_1, dists=dists_1, kwargs={
            "owner_key": "trader:n5", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "h",
            "fleets": fl_5, "current_tick": 0,
        }),
    ]
    scenarios.append({
        "name": "parity_burn_edges_and_dynamic_roles",
        "price_profiles": {k: profile_to_json(v) for k, v in profs_1.items()},
        "qty_scale": q_scale,
        "money_scale": m_scale,
        "trade_tax_rate": bf_pair(tax),
        "intels": {cid: intel_to_json(it) for cid, it in sorted(intels_1.items())},
        "distances": {f"{a}->{b}": bf_pair(d) for (a, b), d in sorted(dists_1.items())},
        "shallow_port_ids": [],
        "lighterage_extra_stay_ticks": 0,
        "lighterage_fee_per_deep_cap": bf_pair(Fraction(0)),
        "checks": checks_1,
    })

    # --- Scenario 2: Sibling non-overlap, triangles, hysteresis, custom alpha & buy orders
    profs_2 = {"fish": _good_profile(12), "silk": _good_profile(45), "cannon": _good_profile(100)}
    pm_2 = FiveBandPriceModel(profs_2)
    cons_2 = {"fish": Fraction(4, 1), "silk": Fraction(2, 1), "cannon": Fraction(0, 1)}
    intels_2 = {
        "h": _make_intel(
            city_id="h", price_model=pm_2, consumption=cons_2,
            specialty_goods=frozenset({"silk"}),
            stocks_whole={"fish": 500, "silk": 500, "cannon": 50},
            local_daily_production={"fish": Fraction(20, 1), "cannon": Fraction(0, 1)},
        ),
        "near_fish": _make_intel(
            city_id="near_fish", price_model=pm_2, consumption=cons_2,
            specialty_goods=frozenset(),
            stocks_whole={"fish": 4, "silk": 20, "cannon": 10},
        ),
        "far_urgent": _make_intel(
            city_id="far_urgent", price_model=pm_2, consumption=cons_2,
            specialty_goods=frozenset(),
            stocks_whole={"fish": 30, "silk": 2, "cannon": 0},
            buy_orders_by_good={
                "silk": (BuyOrderIntelEntry(Quantity.from_whole(100, q_scale), Fraction(75, 1)),)
            },
        ),
        "alt_port": _make_intel(
            city_id="alt_port", price_model=pm_2, consumption=cons_2,
            specialty_goods=frozenset({"fish"}),
            stocks_whole={"fish": 400, "silk": 3, "cannon": 5},
        ),
    }
    dists_2 = {
        ("h", "near_fish"): Fraction(3, 1), ("near_fish", "h"): Fraction(3, 1),
        ("h", "far_urgent"): Fraction(18, 1), ("far_urgent", "h"): Fraction(18, 1),
        ("h", "alt_port"): Fraction(5, 1), ("alt_port", "h"): Fraction(5, 1),
        ("near_fish", "far_urgent"): Fraction(16, 1), ("far_urgent", "near_fish"): Fraction(16, 1),
        ("near_fish", "alt_port"): Fraction(6, 1), ("alt_port", "near_fish"): Fraction(6, 1),
        ("far_urgent", "alt_port"): Fraction(15, 1), ("alt_port", "far_urgent"): Fraction(15, 1),
    }
    fl_2 = FleetProfile("f1", "h", True, "h", Fraction(80, 1), Fraction(1, 1))
    custom_alpha_ov = {
        "distance_exponent_by_archetype": {
            "regional_staple": bf_pair(Fraction(7, 4)),
            "trunk_merchant": bf_pair(Fraction(2, 3)),
            "venture_arbitrageur": bf_pair(Fraction(3, 2)),
        },
        "per_good_cargo_spaces": {"silk": bf_pair(Fraction(3, 2))},
        "staple_good_ids": ["fish"],
    }
    checks_2 = [
        _run_and_pack_check("extract_profiles", cfg=base_cfg, cfg_ov={"staple_good_ids": ["fish"]}, intels=intels_2, dists=dists_2, kwargs={}),
        _run_and_pack_check("candidate_loops", cfg=base_cfg, cfg_ov={"staple_good_ids": ["fish"], "max_triangle_loops_per_anchor": 0}, intels=intels_2, dists=dists_2, kwargs={"anchor_port_id": "h"}),
        _run_and_pack_check("candidate_loops", cfg=base_cfg, cfg_ov={"staple_good_ids": ["fish"], "triangle_min_complementary_legs": 1, "max_triangle_loops_per_anchor": 10}, intels=intels_2, dists=dists_2, kwargs={"anchor_port_id": "h"}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov=custom_alpha_ov, intels=intels_2, dists=dists_2, kwargs={"loop_ports": ("h", "near_fish"), "fleet": fl_2, "archetype": MerchantArchetype.REGIONAL_STAPLE, "current_tick": 0}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov=custom_alpha_ov, intels=intels_2, dists=dists_2, kwargs={"loop_ports": ("h", "far_urgent"), "fleet": fl_2, "archetype": MerchantArchetype.TRUNK_MERCHANT, "current_tick": 0}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov=custom_alpha_ov, intels=intels_2, dists=dists_2, kwargs={"loop_ports": ("h", "far_urgent"), "fleet": fl_2, "archetype": MerchantArchetype.VENTURE_ARBITRAGEUR, "current_tick": 0}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov={**custom_alpha_ov, "enable_archetypes": False}, intels=intels_2, dists=dists_2, kwargs={"loop_ports": ("h", "far_urgent"), "fleet": fl_2, "archetype": MerchantArchetype.VENTURE_ARBITRAGEUR, "current_tick": 0}),
        _run_and_pack_check("score_loop", cfg=base_cfg, cfg_ov={"staple_good_ids": ["fish"], "enable_staple_feeder_bonus": False}, intels=intels_2, dists=dists_2, kwargs={"loop_ports": ("h", "near_fish"), "fleet": fl_2, "archetype": MerchantArchetype.REGIONAL_STAPLE, "current_tick": 0}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"staple_good_ids": ["fish"], "liner_fleet_ratio": bf_pair(Fraction(2, 3))}, intels=intels_2, dists=dists_2, kwargs={
            "owner_key": "trader:multi", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "h",
            "fleets": (
                FleetProfile("fl_1", "h", True, "h", Fraction(100, 1), Fraction(1, 1)),
                FleetProfile("fl_2", "h", True, "h", Fraction(90, 1), Fraction(1, 1)),
                FleetProfile("fl_3", "h", True, "h", Fraction(25, 1), Fraction(2, 1)),
            ), "current_tick": 0,
        }),
    ]
    scenarios.append({
        "name": "archetypes_custom_alpha_triangles_and_buy_orders",
        "price_profiles": {k: profile_to_json(v) for k, v in profs_2.items()},
        "qty_scale": q_scale,
        "money_scale": m_scale,
        "trade_tax_rate": bf_pair(tax),
        "intels": {cid: intel_to_json(it) for cid, it in sorted(intels_2.items())},
        "distances": {f"{a}->{b}": bf_pair(d) for (a, b), d in sorted(dists_2.items())},
        "shallow_port_ids": [],
        "lighterage_extra_stay_ticks": 0,
        "lighterage_fee_per_deep_cap": bf_pair(Fraction(0)),
        "checks": checks_2,
    })

    # --- Scenario 3: Hysteresis 1.20x, broken_fleet_ids & tier 0->1 preservation
    profs_3 = {"grain": _good_profile(10), "cloth": _good_profile(30)}
    pm_3 = FiveBandPriceModel(profs_3)
    cons_3 = {"grain": Fraction(5, 1), "cloth": Fraction(5, 1)}
    intels_3 = {
        "a": _make_intel(city_id="a", price_model=pm_3, consumption=cons_3, specialty_goods=frozenset({"grain"}), stocks_whole={"grain": 600, "cloth": 10}),
        "b": _make_intel(city_id="b", price_model=pm_3, consumption=cons_3, specialty_goods=frozenset({"cloth"}), stocks_whole={"grain": 10, "cloth": 400}),
        "c": _make_intel(city_id="c", price_model=pm_3, consumption=cons_3, specialty_goods=frozenset({"cloth"}), stocks_whole={"grain": 8, "cloth": 500}),
    }
    intels_3_big = {
        "a": intels_3["a"],
        "b": _make_intel(city_id="b", price_model=pm_3, consumption=cons_3, specialty_goods=frozenset(), stocks_whole={"grain": 60, "cloth": 60}),
        "c": _make_intel(city_id="c", price_model=pm_3, consumption=cons_3, specialty_goods=frozenset({"cloth"}), stocks_whole={"grain": 2, "cloth": 900}),
    }
    dists_3 = {
        ("a", "b"): Fraction(5, 1), ("b", "a"): Fraction(5, 1),
        ("a", "c"): Fraction(5, 1), ("c", "a"): Fraction(5, 1),
        ("b", "c"): Fraction(9, 1), ("c", "b"): Fraction(9, 1),
    }
    fl_3 = (FleetProfile("fl_1", "a", True, "a", Fraction(60, 1), Fraction(1, 1)),)
    profs_3_tbl = exact_extract_profiles(intels_3, base_cfg)
    sc_ab, _, _, _ = exact_score_candidate_loop(
        loop_ports=("a", "b"), fleet=fl_3[0], archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels_3, profiles=profs_3_tbl, distance_cells_by_pair=dists_3,
        current_tick=24, config=base_cfg,
    )
    ex_3 = {"fl_1": FleetMandate("fl_1", MandateRole.TRUNK_TRADE_LOOP, ("a", "b"), ("grain", "cloth"), 0, sc_ab, "initial")}
    checks_3 = [
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"enable_mandate_hysteresis": True}, intels=intels_3, dists=dists_3, kwargs={"owner_key": "trader:hyst", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "a", "fleets": fl_3, "current_tick": 24, "existing_mandates": ex_3}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"enable_mandate_hysteresis": False}, intels=intels_3, dists=dists_3, kwargs={"owner_key": "trader:hyst", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "a", "fleets": fl_3, "current_tick": 24, "existing_mandates": ex_3}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"enable_mandate_hysteresis": True}, intels=intels_3, dists=dists_3, kwargs={"owner_key": "trader:hyst", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "a", "fleets": fl_3, "current_tick": 24, "existing_mandates": ex_3, "broken_fleet_ids": frozenset({"fl_1"})}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"enable_mandate_hysteresis": True}, intels=intels_3, dists=dists_3, kwargs={"owner_key": "trader:hyst", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "a", "fleets": fl_3, "current_tick": 24, "existing_mandates": ex_3, "intels_override": intels_3_big}),
    ]
    scenarios.append({
        "name": "hysteresis_120x_and_broken_override",
        "price_profiles": {k: profile_to_json(v) for k, v in profs_3.items()},
        "qty_scale": q_scale,
        "money_scale": m_scale,
        "trade_tax_rate": bf_pair(tax),
        "intels": {cid: intel_to_json(it) for cid, it in sorted(intels_3.items())},
        "distances": {f"{a}->{b}": bf_pair(d) for (a, b), d in sorted(dists_3.items())},
        "shallow_port_ids": [],
        "lighterage_extra_stay_ticks": 0,
        "lighterage_fee_per_deep_cap": bf_pair(Fraction(0)),
        "checks": checks_3,
    })

    # --- Scenario 4: Schmitt 5d/10d hysteresis, primary_staple, crowding, non-staple immunity & origin 9.5d/2d
    std_rice = GoodPriceProfile(
        base_price=Fraction(10, 1), price_floor=Fraction(2, 1), price_ceiling=Fraction(25, 1),
        elasticity=Fraction(45, 100), band0_width_days=Fraction(3, 1), band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1), specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100), band1_swing_ratio=Fraction(45, 100),
    )
    profs_4 = {"rice": std_rice, "salt": _good_profile(10), "silk": _good_profile(80)}
    pm_4 = FiveBandPriceModel(profs_4)
    dists_4 = {
        (a, b): Fraction(5 if {a, b} != {"home", "big_hub"} else 4, 1)
        for a in ("home", "rice_prod", "big_hub")
        for b in ("home", "rice_prod", "big_hub")
        if a != b
    }
    cfg_4_ov: dict[str, Any] = {
        "enable_staple_feeder_bonus": True,
        "enable_mandate_hysteresis": True,
        "mandate_switch_hysteresis_ratio": bf_pair(Fraction(6, 5)),
        "home_staple_deficit_stock_days": bf_pair(Fraction(5, 1)),
        "home_staple_recovery_stock_days": bf_pair(Fraction(10, 1)),
        "staple_good_ids": ["rice", "salt"],
        "liner_fleet_ratio": bf_pair(Fraction(2, 3)),
        "prefer_shallow_draft_for_feeder": False,
    }
    cfg_4 = _apply_cfg_overrides(base_cfg, cfg_4_ov)
    fleets_4 = (
        FleetProfile("fl_trunk", "home", True, "home", Fraction(200, 1), Fraction(1, 1)),
        FleetProfile("fl_feeder", "home", True, "home", Fraction(120, 1), Fraction(1, 1)),
        FleetProfile("fl_roamer", "home", True, "home", Fraction(80, 1), Fraction(2, 1)),
    )

    def _intels_4(home_rice: int, prod_rice: int, home_salt: int = 150, prod_silk: int = 10, home_rice_prod: int = 0) -> dict[str, CityMarketIntel]:
        return {
            "home": _make_intel(
                city_id="home", price_model=pm_4,
                consumption={"rice": Fraction(10), "salt": Fraction(5), "silk": Fraction(2)},
                specialty_goods=frozenset({"silk"}),
                stocks_whole={"rice": home_rice, "salt": home_salt, "silk": 500},
                local_daily_production={"rice": Fraction(home_rice_prod), "silk": Fraction(20)},
            ),
            "rice_prod": _make_intel(
                city_id="rice_prod", price_model=pm_4,
                consumption={"rice": Fraction(10), "salt": Fraction(5), "silk": Fraction(5)},
                specialty_goods=frozenset({"rice"}),
                stocks_whole={"rice": prod_rice, "salt": 150, "silk": prod_silk},
                local_daily_production={"rice": Fraction(40)},
            ),
            "big_hub": _make_intel(
                city_id="big_hub", price_model=pm_4,
                consumption={"rice": Fraction(80), "salt": Fraction(5), "silk": Fraction(60)},
                specialty_goods=frozenset(),
                stocks_whole={"rice": 80, "salt": 150, "silk": 10},
                local_daily_production={},
            ),
        }

    intels_4_65 = _intels_4(65, 200)
    intels_4_40 = _intels_4(40, 200)
    intels_4_70 = _intels_4(70, 200)
    intels_4_105 = _intels_4(105, 200)
    intels_4_95prod = _intels_4(40, 95)
    intels_4_20prod = _intels_4(40, 20)
    intels_4_sec_salt0 = _intels_4(200, 200, home_salt=0)
    intels_4_crowded = {
        "home": _make_intel(
            city_id="home", price_model=pm_4,
            consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(40)},
            specialty_goods=frozenset(),
            stocks_whole={"rice": 20, "salt": 24, "silk": 5},
        ),
        "rice_prod": _make_intel(
            city_id="rice_prod", price_model=pm_4,
            consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(5)},
            specialty_goods=frozenset({"rice", "silk"}),
            stocks_whole={"rice": 150, "salt": 35, "silk": 300},
            local_daily_production={"rice": Fraction(40), "silk": Fraction(50)},
        ),
        "big_hub": intels_4_65["big_hub"],
    }

    m_4_65 = exact_assign_guild_mandates(
        owner_key="trader:s", archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home", fleets=fleets_4, known_intels=intels_4_65,
        distance_cells_by_pair=dists_4, current_tick=0, config=cfg_4,
    )
    m_4_40 = exact_assign_guild_mandates(
        owner_key="trader:s", archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home", fleets=fleets_4, known_intels=intels_4_40,
        distance_cells_by_pair=dists_4, current_tick=168, config=cfg_4, existing_mandates=m_4_65,
    )
    m_4_70 = exact_assign_guild_mandates(
        owner_key="trader:s", archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home", fleets=fleets_4, known_intels=intels_4_70,
        distance_cells_by_pair=dists_4, current_tick=336, config=cfg_4, existing_mandates=m_4_40,
    )
    checks_4 = [
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:s", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 0}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:s", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 168, "existing_mandates": m_4_65, "intels_override": intels_4_40}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:s", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 336, "existing_mandates": m_4_40, "intels_override": intels_4_70}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:s", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 504, "existing_mandates": m_4_70, "intels_override": intels_4_105}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:non_st", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "home", "fleets": fleets_4, "current_tick": 168, "existing_mandates": m_4_40, "intels_override": intels_4_40}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:prod95", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 0, "intels_override": intels_4_95prod}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:prod20", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 0, "intels_override": intels_4_20prod}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:sec0", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 0, "intels_override": intels_4_sec_salt0}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov=cfg_4_ov, intels=intels_4_65, dists=dists_4, kwargs={"owner_key": "trader:crowd", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "home", "fleets": fleets_4, "current_tick": 0, "intels_override": intels_4_crowded}),
    ]
    scenarios.append({
        "name": "schmitt_5d_10d_crowding_and_primary_staple",
        "price_profiles": {k: profile_to_json(v) for k, v in profs_4.items()},
        "qty_scale": q_scale,
        "money_scale": m_scale,
        "trade_tax_rate": bf_pair(tax),
        "intels": {cid: intel_to_json(it) for cid, it in sorted(intels_4_65.items())},
        "distances": {f"{a}->{b}": bf_pair(d) for (a, b), d in sorted(dists_4.items())},
        "shallow_port_ids": [],
        "lighterage_extra_stay_ticks": 0,
        "lighterage_fee_per_deep_cap": bf_pair(Fraction(0)),
        "checks": checks_4,
    })

    # --- Scenario 5: Shallow-draft 3-tier role assignment, lighterage cost & pairwise swap
    profs_5 = {"grain": _good_profile(10), "silk": _good_profile(80)}
    pm_5 = FiveBandPriceModel(profs_5)
    cons_5 = {"grain": Fraction(5, 1), "silk": Fraction(5, 1)}
    deep_h_intel = _make_intel(
        city_id="d_home", price_model=pm_5, consumption=cons_5,
        specialty_goods=frozenset({"silk"}), stocks_whole={"grain": 200, "silk": 600},
    )
    base_dest_intel = _make_intel(
        city_id="d_dest", price_model=pm_5, consumption=cons_5,
        specialty_goods=frozenset({"grain"}), stocks_whole={"grain": 600, "silk": 5},
    )
    intels_5 = {
        "d_home": deep_h_intel,
        "d_dest": base_dest_intel,
        "s_dest": replace(base_dest_intel, city_id="s_dest"),
    }
    dists_5 = {
        ("d_home", "d_dest"): Fraction(5, 1), ("d_dest", "d_home"): Fraction(5, 1),
        ("d_home", "s_dest"): Fraction(6, 1), ("s_dest", "d_home"): Fraction(6, 1),
        ("d_dest", "s_dest"): Fraction(9, 1), ("s_dest", "d_dest"): Fraction(9, 1),
    }
    fleets_5_dual = (
        FleetProfile("fl_fast", "d_home", True, "d_home", Fraction(60, 1), Fraction(3, 1), False, Fraction(0)),
        FleetProfile("fl_deep_small", "d_home", True, "d_home", Fraction(180, 1), Fraction(3, 2), True, Fraction(180)),
        FleetProfile("fl_deep_large", "d_home", True, "d_home", Fraction(320, 1), Fraction(1, 1), True, Fraction(320)),
    )
    fleets_5_mix = (
        FleetProfile("fl_sh_fast", "d_home", True, "d_home", Fraction(60, 1), Fraction(3, 1), False, Fraction(0)),
        FleetProfile("fl_sh_big", "d_home", True, "d_home", Fraction(240, 1), Fraction(3, 2), False, Fraction(0)),
        FleetProfile("fl_dp_med", "d_home", True, "d_home", Fraction(200, 1), Fraction(1, 1), True, Fraction(200)),
    )
    shallow_5 = frozenset({"s_dest"})
    lt_stay_5 = 8
    lt_fee_5 = Fraction(2, 1)
    checks_5 = [
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"prefer_shallow_draft_for_feeder": False, "liner_fleet_ratio": bf_pair(Fraction(2, 3))}, intels=intels_5, dists=dists_5, shallow_ports=shallow_5, lt_stay=lt_stay_5, lt_fee=lt_fee_5, kwargs={"owner_key": "trader:mix_off", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "d_home", "fleets": fleets_5_mix, "current_tick": 1}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"prefer_shallow_draft_for_feeder": True, "liner_fleet_ratio": bf_pair(Fraction(2, 3))}, intels=intels_5, dists=dists_5, shallow_ports=shallow_5, lt_stay=lt_stay_5, lt_fee=lt_fee_5, kwargs={"owner_key": "trader:mix_on", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "d_home", "fleets": fleets_5_mix, "current_tick": 1}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"prefer_shallow_draft_for_feeder": True, "liner_fleet_ratio": bf_pair(Fraction(2, 3))}, intels=intels_5, dists=dists_5, shallow_ports=shallow_5, lt_stay=lt_stay_5, lt_fee=lt_fee_5, kwargs={"owner_key": "trader:swap_trunk", "archetype": MerchantArchetype.TRUNK_MERCHANT, "home_port_id": "d_home", "fleets": fleets_5_dual, "current_tick": 1}),
        _run_and_pack_check("assign_mandates", cfg=base_cfg, cfg_ov={"prefer_shallow_draft_for_feeder": True, "liner_fleet_ratio": bf_pair(Fraction(2, 3))}, intels=intels_5, dists=dists_5, shallow_ports=shallow_5, lt_stay=lt_stay_5, lt_fee=lt_fee_5, kwargs={"owner_key": "trader:swap_reg", "archetype": MerchantArchetype.REGIONAL_STAPLE, "home_port_id": "d_home", "fleets": fleets_5_dual, "current_tick": 1}),
    ]
    scenarios.append({
        "name": "shallow_draft_three_tier_and_pairwise_swap",
        "price_profiles": {k: profile_to_json(v) for k, v in profs_5.items()},
        "qty_scale": q_scale,
        "money_scale": m_scale,
        "trade_tax_rate": bf_pair(tax),
        "intels": {cid: intel_to_json(it) for cid, it in sorted(intels_5.items())},
        "distances": {f"{a}->{b}": bf_pair(d) for (a, b), d in sorted(dists_5.items())},
        "shallow_port_ids": sorted(shallow_5),
        "lighterage_extra_stay_ticks": lt_stay_5,
        "lighterage_fee_per_deep_cap": bf_pair(lt_fee_5),
        "checks": checks_5,
    })

    return scenarios, runtime_checks


def _build_real_world_bundle() -> tuple[
    dict[str, Any],
    list[dict[str, Any]],
    dict[str, Any],
]:
    bundle = load_world_data(REPO_ROOT / "data")
    built = build_world_from_data(bundle, seed_override=42)
    assert built.trader_advisor_config is not None
    adv_cfg = built.trader_advisor_config
    world = built.world
    city_ids = sorted(world.list_city_ids())

    day0_intels: dict[str, CityMarketIntel] = {
        cid: capture_live_city_intel(world, cid, current_tick=0, include_buy_orders=True)
        for cid in city_ids
    }
    chart = world.sea_chart
    dists: dict[tuple[str, str], Fraction] = {
        (a, b): chart.shortest_route(a, b).total_distance_cells
        for a in city_ids
        for b in city_ids
        if a != b
    }
    lt_mgr = world.harbor_lighterage_manager
    lt_enabled = lt_mgr is not None and lt_mgr.enabled
    shallow_ports = frozenset(lt_mgr.shallow_port_ids) if (lt_mgr is not None and lt_enabled) else frozenset()
    lt_stay = lt_mgr.config.extra_stay_ticks if (lt_mgr is not None and lt_enabled) else 0
    lt_fee = lt_mgr.config.fee_per_deep_cargo_capacity if (lt_mgr is not None and lt_enabled) else Fraction(0, 1)

    rice_exporters = {
        cid
        for cid, it in day0_intels.items()
        if it.local_production_of("rice") > it.true_consumption_of("rice")
    }
    salt_exporters = {
        cid
        for cid, it in day0_intels.items()
        if it.local_production_of("salt") > it.true_consumption_of("salt")
    }
    stress_intels: dict[str, CityMarketIntel] = {}
    stress_stocks_json: dict[str, dict[str, int]] = {}
    for cid, it in day0_intels.items():
        stocks = {g: it.stock_of(g) for g in it.list_tradable_goods()}
        if cid == "guangzhou":
            stocks["rice"] = Quantity.from_fraction_floor(it.consumption_of("rice") * 2, it.qty_scale)
        elif cid in rice_exporters:
            # 9.5 天 = 19/2，保留 Band-1 偏緊但未亮紅燈的餘裕產地
            stocks["rice"] = Quantity.from_fraction_floor(it.consumption_of("rice") * Fraction(19, 2), it.qty_scale)
        else:
            stocks["rice"] = Quantity.from_fraction_floor(it.consumption_of("rice") * 2, it.qty_scale)
        if cid not in salt_exporters:
            stocks["salt"] = Quantity.from_fraction_floor(it.consumption_of("salt") * 6, it.qty_scale)
        stress_intels[cid] = replace(it, stocks_by_good=stocks)
        stress_stocks_json[cid] = {g: q.raw for g, q in sorted(stocks.items())}

    ship_specs = {s.ship_type_id: s for s in bundle.ship_types}
    # 擷取單一共用 PriceModel 的所有啟用貨物設定（排除 weapons/cannons 等停用貨物）
    ref_pm = day0_intels[city_ids[0]].price_model
    assert isinstance(ref_pm, FiveBandPriceModel)
    active_goods = sorted({
        gid for it in day0_intels.values() for gid in it.list_tradable_goods()
    })
    price_profiles_json = {
        gid: profile_to_json(ref_pm.profile_of(gid))
        for gid in active_goods
    }

    fixture_json: dict[str, Any] = {
        "qty_scale": world.config.qty_scale,
        "money_scale": world.config.money_scale,
        "trade_tax_rate": bf_pair(day0_intels[city_ids[0]].trade_tax_rate),
        "price_profiles": price_profiles_json,
        "distances": {f"{a}->{b}": bf_pair(d) for (a, b), d in sorted(dists.items())},
        "shallow_port_ids": sorted(shallow_ports),
        "lighterage_extra_stay_ticks": lt_stay,
        "lighterage_fee_per_deep_cap": bf_pair(lt_fee),
        "base_config": config_to_json(adv_cfg),
        "day0_intels": {cid: intel_to_json(day0_intels[cid]) for cid in city_ids},
        "stress_deficit_stocks": stress_stocks_json,
    }

    # 建構 22 名真實商主於第 0 天與壓測情境清單
    real_cases: list[dict[str, Any]] = []
    runtime_cases: list[dict[str, Any]] = []
    for tr in sorted(bundle.world_map.traders, key=lambda t: t.trader_id):
        hp = tr.fleets[0].home_port_id if tr.fleets else None
        fl_profiles = tuple(
            FleetProfile(
                fleet_id=f.fleet_id,
                home_port_id=f.home_port_id,
                bound_to_home_port=f.bound_to_home_port,
                current_or_dest_port_id=f.home_port_id or (hp or city_ids[0]),
                cargo_capacity=sum((ship_specs[s.ship_type_id].cargo_capacity for s in f.ships), Fraction(0)),
                speed_cells_per_tick=min(ship_specs[s.ship_type_id].speed_cells_per_tick for s in f.ships),
                has_deep_draft_ship=any(
                    ship_specs[s.ship_type_id].draft_class.value == "deep" for s in f.ships
                ),
                deep_draft_cargo_capacity=sum(
                    (
                        ship_specs[s.ship_type_id].cargo_capacity
                        for s in f.ships
                        if ship_specs[s.ship_type_id].draft_class.value == "deep"
                    ),
                    Fraction(0),
                ),
            )
            for f in tr.fleets
        )
        mandates_day0 = exact_assign_guild_mandates(
            owner_key=f"trader:{tr.trader_id}",
            archetype=tr.archetype,
            home_port_id=hp,
            fleets=fl_profiles,
            known_intels=day0_intels,
            distance_cells_by_pair=dists,
            current_tick=0,
            config=adv_cfg,
            shallow_port_ids=shallow_ports,
            lighterage_extra_stay_ticks=lt_stay,
            lighterage_fee_per_deep_cap=lt_fee,
        )
        real_cases.append({
            "name": f"day0_{tr.trader_id}",
            "use_stress": False,
            "owner_key": f"trader:{tr.trader_id}",
            "archetype": tr.archetype.value,
            "home_port_id": hp,
            "fleets": [fleet_to_json(f) for f in fl_profiles],
            "current_tick": 0,
            "config_overrides": {},
            "expected": {k: mandate_to_json(v) for k, v in sorted(mandates_day0.items())},
        })
        runtime_cases.append({
            "name": f"day0_{tr.trader_id}",
            "owner_key": f"trader:{tr.trader_id}",
            "archetype": tr.archetype,
            "home_port_id": hp,
            "fleets": fl_profiles,
            "intels": day0_intels,
            "dists": dists,
            "config": adv_cfg,
            "shallow_ports": shallow_ports,
            "lt_stay": lt_stay,
            "lt_fee": lt_fee,
            "expected": mandates_day0,
        })

    # 壓測 4 小民生商 + 第 1 名遠洋主幹商
    trunk_tid = next(
        tr.trader_id for tr in sorted(bundle.world_map.traders, key=lambda t: t.trader_id)
        if tr.archetype is MerchantArchetype.TRUNK_MERCHANT
    )
    stress_tids = (
        "trader_sakai_1",
        "trader_brunei_1",
        "trader_naha_1",
        "trader_melaka_1",
        trunk_tid,
    )
    trader_by_id = {t.trader_id: t for t in bundle.world_map.traders}
    for tid in stress_tids:
        tr = trader_by_id[tid]
        hp = tr.fleets[0].home_port_id
        fl_profiles = tuple(
            FleetProfile(
                fleet_id=f.fleet_id,
                home_port_id=f.home_port_id,
                bound_to_home_port=f.bound_to_home_port,
                current_or_dest_port_id=f.home_port_id or (hp or city_ids[0]),
                cargo_capacity=sum((ship_specs[s.ship_type_id].cargo_capacity for s in f.ships), Fraction(0)),
                speed_cells_per_tick=min(ship_specs[s.ship_type_id].speed_cells_per_tick for s in f.ships),
                has_deep_draft_ship=any(
                    ship_specs[s.ship_type_id].draft_class.value == "deep" for s in f.ships
                ),
                deep_draft_cargo_capacity=sum(
                    (
                        ship_specs[s.ship_type_id].cargo_capacity
                        for s in f.ships
                        if ship_specs[s.ship_type_id].draft_class.value == "deep"
                    ),
                    Fraction(0),
                ),
            )
            for f in tr.fleets
        )
        mandates_st = exact_assign_guild_mandates(
            owner_key=f"trader:{tid}",
            archetype=tr.archetype,
            home_port_id=hp,
            fleets=fl_profiles,
            known_intels=stress_intels,
            distance_cells_by_pair=dists,
            current_tick=0,
            config=adv_cfg,
            shallow_port_ids=shallow_ports,
            lighterage_extra_stay_ticks=lt_stay,
            lighterage_fee_per_deep_cap=lt_fee,
        )
        real_cases.append({
            "name": f"stress_{tid}",
            "use_stress": True,
            "owner_key": f"trader:{tid}",
            "archetype": tr.archetype.value,
            "home_port_id": hp,
            "fleets": [fleet_to_json(f) for f in fl_profiles],
            "current_tick": 0,
            "config_overrides": {},
            "expected": {k: mandate_to_json(v) for k, v in sorted(mandates_st.items())},
        })
        runtime_cases.append({
            "name": f"stress_{tid}",
            "owner_key": f"trader:{tid}",
            "archetype": tr.archetype,
            "home_port_id": hp,
            "fleets": fl_profiles,
            "intels": stress_intels,
            "dists": dists,
            "config": adv_cfg,
            "shallow_ports": shallow_ports,
            "lt_stay": lt_stay,
            "lt_fee": lt_fee,
            "expected": mandates_st,
        })

    # 真實 16 城吃水三段派班比對（prefer_shallow_draft_for_feeder 開 vs 關）
    deep_ids = sorted(cid for cid in city_ids if cid not in shallow_ports)
    shallow_list = sorted(shallow_ports)
    mixed_fleets = (
        FleetProfile("mix_sh_fast_sm", shallow_list[0], True, shallow_list[0], Fraction(80, 1), Fraction(2, 1), False, Fraction(0)),
        FleetProfile("mix_sh_lg", shallow_list[0], True, shallow_list[0], Fraction(240, 1), Fraction(3, 2), False, Fraction(0)),
        FleetProfile("mix_dp_lg", deep_ids[0], True, deep_ids[0], Fraction(200, 1), Fraction(1, 1), True, Fraction(200)),
    )
    for flag in (False, True):
        c_mix = replace(adv_cfg, liner_fleet_ratio=Fraction(2, 3), prefer_shallow_draft_for_feeder=flag)
        m_mix = exact_assign_guild_mandates(
            owner_key=f"trader:real_mix_{flag}",
            archetype=MerchantArchetype.TRUNK_MERCHANT,
            home_port_id=deep_ids[0],
            fleets=mixed_fleets,
            known_intels=day0_intels,
            distance_cells_by_pair=dists,
            current_tick=1,
            config=c_mix,
            shallow_port_ids=shallow_ports,
            lighterage_extra_stay_ticks=lt_stay,
            lighterage_fee_per_deep_cap=lt_fee,
        )
        real_cases.append({
            "name": f"real_mixed_shallow_{flag}",
            "use_stress": False,
            "owner_key": f"trader:real_mix_{flag}",
            "archetype": MerchantArchetype.TRUNK_MERCHANT.value,
            "home_port_id": deep_ids[0],
            "fleets": [fleet_to_json(f) for f in mixed_fleets],
            "current_tick": 1,
            "config_overrides": {
                "liner_fleet_ratio": bf_pair(Fraction(2, 3)),
                "prefer_shallow_draft_for_feeder": flag,
            },
            "expected": {k: mandate_to_json(v) for k, v in sorted(m_mix.items())},
        })
        runtime_cases.append({
            "name": f"real_mixed_shallow_{flag}",
            "owner_key": f"trader:real_mix_{flag}",
            "archetype": MerchantArchetype.TRUNK_MERCHANT,
            "home_port_id": deep_ids[0],
            "fleets": mixed_fleets,
            "intels": day0_intels,
            "dists": dists,
            "config": c_mix,
            "shallow_ports": shallow_ports,
            "lt_stay": lt_stay,
            "lt_fee": lt_fee,
            "current_tick": 1,
            "expected": m_mix,
        })

    return fixture_json, real_cases, {
        "runtime_cases": runtime_cases,
        "day0_intels": day0_intels,
        "stress_intels": stress_intels,
        "dists": dists,
        "adv_cfg": adv_cfg,
    }


def build() -> dict[str, Any]:
    base_cfg = TraderAdvisorConfig(enabled=True)
    rw_fixture, rw_cases, _ = _build_real_world_bundle()
    synth_scenarios, _ = _build_synthetic_bundle(base_cfg)
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "base_config": config_to_json(base_cfg),
        "math_power_cases": _math_power_cases(),
        "config_validation_cases": _config_validation_cases(base_cfg),
        "burn_memory_cases": _burn_memory_cases(base_cfg),
        "synthetic_scenarios": synth_scenarios,
        "real_world_16_fixture": rw_fixture,
        "real_world_cases": rw_cases,
    }


# ================================================================ 第二層：對照冷凍 Python 浮點版交叉檢核

def run_cross_check() -> dict[str, Any]:
    """對照冷凍版 src/silver_sim/trader_advisor.py，統計全部合成＋真實 16 城情境之吻合率。"""
    base_cfg = TraderAdvisorConfig(enabled=True)
    _, synth_runtime = _build_synthetic_bundle(base_cfg)
    _, _, rw_ctx = _build_real_world_bundle()
    adv_cfg: TraderAdvisorConfig = rw_ctx["adv_cfg"]
    day0_intels: dict[str, CityMarketIntel] = rw_ctx["day0_intels"]
    stress_intels: dict[str, CityMarketIntel] = rw_ctx["stress_intels"]
    dists: dict[tuple[str, str], Fraction] = rw_ctx["dists"]

    prof_total = 0
    prof_match = 0
    loop_total = 0
    loop_match = 0
    score_loop_total = 0
    score_loop_exact = 0
    score_loop_pm1 = 0
    mandate_total = 0
    role_match = 0
    ports_match = 0
    goods_match = 0
    rescue_match = 0
    reason_match = 0
    score_exact = 0
    score_pm1 = 0
    score_diffs_pm1: list[str] = []
    discrepancies: list[str] = []

    for sc in synth_runtime:
        kind = sc["kind"]
        if kind == "extract_profiles":
            py_p = py_extract_profiles(sc["intels"], config=sc["cfg"])
            for cid, ep in sorted(sc["expected"].items()):
                prof_total += 1
                pp = py_p[cid]
                if (
                    ep["surplus_goods"] == tuple(sorted(pp.surplus_goods))
                    and ep["deficit_goods"] == tuple(sorted(pp.deficit_goods))
                    and ep["staple_deficit_goods"] == tuple(sorted(pp.staple_deficit_goods))
                    and ep["urgent_buy_order_goods"] == tuple(sorted(pp.urgent_buy_order_goods))
                ):
                    prof_match += 1
                else:
                    discrepancies.append(f"synth profile mismatch {cid}")
        elif kind == "candidate_loops":
            loop_total += 1
            py_p = py_extract_profiles(sc["intels"], config=sc["cfg"])
            py_l = py_generate_loops(
                anchor_port_id=sc["anchor"],
                known_port_ids=sorted(sc["intels"].keys()),
                profiles=py_p,
                distance_cells_by_pair=sc["dists"],
                config=sc["cfg"],
            )
            if sc["expected"] == py_l:
                loop_match += 1
            else:
                discrepancies.append(f"synth loops mismatch {sc['anchor']}")
        elif kind == "score_loop":
            score_loop_total += 1
            py_p = py_extract_profiles(sc["intels"], config=sc["cfg"])
            py_sc = py_score_loop(
                loop_ports=sc["loop_ports"],
                fleet=sc["fleet"],
                archetype=sc["archetype"],
                known_intels=sc["intels"],
                profiles=py_p,
                distance_cells_by_pair=sc["dists"],
                current_tick=sc["current_tick"],
                config=sc["cfg"],
                trade_memory=sc["trade_memory"],
                shallow_port_ids=sc["shallow_ports"],
                lighterage_extra_stay_ticks=sc["lt_stay"],
                lighterage_fee_per_deep_cap=sc["lt_fee"],
            )
            ex_sc = sc["expected"]
            diff = abs(ex_sc[0] - py_sc[0])
            if diff == 0:
                score_loop_exact += 1
            if diff == 1:
                score_diffs_pm1.append(f"synth score_loop {sc['loop_ports']}: exact={ex_sc[0]} py={py_sc[0]}")
            if diff <= 1:
                score_loop_pm1 += 1
            else:
                discrepancies.append(f"synth score_loop diff={diff}: {sc['loop_ports']} exact={ex_sc} py={py_sc}")
            if ex_sc[1:] != py_sc[1:]:
                discrepancies.append(f"synth score_loop meta mismatch {sc['loop_ports']}: exact={ex_sc[1:]} py={py_sc[1:]}")
        elif kind == "assign_mandates":
            py_mandates = py_assign_guild_mandates(
                owner_key=sc["owner_key"],
                archetype=sc["archetype"],
                home_port_id=sc["home_port_id"],
                fleets=sc["fleets"],
                known_intels=sc["intels"],
                distance_cells_by_pair=sc["dists"],
                current_tick=sc["current_tick"],
                config=sc["cfg"],
                existing_mandates=sc["existing_mandates"],
                trade_memory=sc["trade_memory"],
                broken_fleet_ids=sc["broken"],
                shallow_port_ids=sc["shallow_ports"],
                lighterage_extra_stay_ticks=sc["lt_stay"],
                lighterage_fee_per_deep_cap=sc["lt_fee"],
            )
            ex_m_map: dict[str, FleetMandate] = sc["expected"]
            for fid in sorted(ex_m_map.keys()):
                mandate_total += 1
                em = ex_m_map[fid]
                pm = py_mandates[fid]
                if em.role is pm.role:
                    role_match += 1
                else:
                    discrepancies.append(f"synth {sc['name']}.{fid} role: exact={em.role.value} py={pm.role.value}")
                if em.loop_ports == pm.loop_ports:
                    ports_match += 1
                else:
                    discrepancies.append(f"synth {sc['name']}.{fid} loop_ports: exact={em.loop_ports} py={pm.loop_ports}")
                if em.focus_goods == pm.focus_goods:
                    goods_match += 1
                else:
                    discrepancies.append(f"synth {sc['name']}.{fid} focus_goods: exact={em.focus_goods} py={pm.focus_goods}")
                if em.home_rescue_goods == pm.home_rescue_goods:
                    rescue_match += 1
                else:
                    discrepancies.append(f"synth {sc['name']}.{fid} home_rescue_goods: exact={em.home_rescue_goods} py={pm.home_rescue_goods}")
                if em.reason_tag == pm.reason_tag:
                    reason_match += 1
                else:
                    discrepancies.append(f"synth {sc['name']}.{fid} reason_tag: exact={em.reason_tag} py={pm.reason_tag}")
                diff = abs(em.expected_daily_score - pm.expected_daily_score)
                if diff == 0:
                    score_exact += 1
                if diff == 1:
                    score_diffs_pm1.append(f"synth {sc['name']}.{fid}: exact={em.expected_daily_score} py={pm.expected_daily_score}")
                if diff <= 1:
                    score_pm1 += 1
                else:
                    discrepancies.append(
                        f"synth {sc['name']}.{fid} score diff={diff}: exact={em.expected_daily_score} py={pm.expected_daily_score}"
                    )

    for label, intels_map in (("real_day0", day0_intels), ("real_stress", stress_intels)):
        ex_p = exact_extract_profiles(intels_map, adv_cfg)
        py_p = py_extract_profiles(intels_map, config=adv_cfg)
        for cid in sorted(intels_map.keys()):
            prof_total += 1
            ep = ex_p[cid]
            pp = py_p[cid]
            if (
                ep["surplus_goods"] == tuple(sorted(pp.surplus_goods))
                and ep["deficit_goods"] == tuple(sorted(pp.deficit_goods))
                and ep["staple_deficit_goods"] == tuple(sorted(pp.staple_deficit_goods))
                and ep["urgent_buy_order_goods"] == tuple(sorted(pp.urgent_buy_order_goods))
            ):
                prof_match += 1
            else:
                discrepancies.append(f"profile mismatch {label}:{cid}")
            loop_total += 1
            ex_l = exact_generate_candidate_loops(cid, sorted(intels_map.keys()), ex_p, dists, adv_cfg)
            py_l = py_generate_loops(
                anchor_port_id=cid,
                known_port_ids=sorted(intels_map.keys()),
                profiles=py_p,
                distance_cells_by_pair=dists,
                config=adv_cfg,
            )
            if ex_l == py_l:
                loop_match += 1
            else:
                discrepancies.append(f"loops mismatch {label}:{cid}")

    for rc in rw_ctx["runtime_cases"]:
        py_mandates = py_assign_guild_mandates(
            owner_key=rc["owner_key"],
            archetype=rc["archetype"],
            home_port_id=rc["home_port_id"],
            fleets=rc["fleets"],
            known_intels=rc["intels"],
            distance_cells_by_pair=rc["dists"],
            current_tick=rc.get("current_tick", 0),
            config=rc["config"],
            shallow_port_ids=rc["shallow_ports"],
            lighterage_extra_stay_ticks=rc["lt_stay"],
            lighterage_fee_per_deep_cap=rc["lt_fee"],
        )
        ex_mandates: dict[str, FleetMandate] = rc["expected"]
        for fid in sorted(ex_mandates.keys()):
            mandate_total += 1
            em = ex_mandates[fid]
            pm = py_mandates[fid]
            if em.role is pm.role:
                role_match += 1
            else:
                discrepancies.append(f"{rc['name']}.{fid} role: exact={em.role.value} py={pm.role.value}")
            if em.loop_ports == pm.loop_ports:
                ports_match += 1
            else:
                discrepancies.append(f"{rc['name']}.{fid} loop_ports: exact={em.loop_ports} py={pm.loop_ports}")
            if em.focus_goods == pm.focus_goods:
                goods_match += 1
            else:
                discrepancies.append(f"{rc['name']}.{fid} focus_goods: exact={em.focus_goods} py={pm.focus_goods}")
            if em.home_rescue_goods == pm.home_rescue_goods:
                rescue_match += 1
            else:
                discrepancies.append(f"{rc['name']}.{fid} home_rescue_goods: exact={em.home_rescue_goods} py={pm.home_rescue_goods}")
            if em.reason_tag == pm.reason_tag:
                reason_match += 1
            else:
                discrepancies.append(f"{rc['name']}.{fid} reason_tag: exact={em.reason_tag} py={pm.reason_tag}")
            diff = abs(em.expected_daily_score - pm.expected_daily_score)
            if diff == 0:
                score_exact += 1
            if diff == 1:
                score_diffs_pm1.append(f"{rc['name']}.{fid}: exact={em.expected_daily_score} py={pm.expected_daily_score}")
            if diff <= 1:
                score_pm1 += 1
            else:
                discrepancies.append(
                    f"{rc['name']}.{fid} score diff={diff}: exact={em.expected_daily_score} py={pm.expected_daily_score}"
                )

    summary = {
        "prof_total": prof_total,
        "prof_match": prof_match,
        "loop_total": loop_total,
        "loop_match": loop_match,
        "score_loop_total": score_loop_total,
        "score_loop_exact": score_loop_exact,
        "score_loop_pm1": score_loop_pm1,
        "mandate_total": mandate_total,
        "role_match": role_match,
        "ports_match": ports_match,
        "goods_match": goods_match,
        "rescue_match": rescue_match,
        "reason_match": reason_match,
        "score_exact": score_exact,
        "score_pm1": score_pm1,
        "score_diffs_pm1": score_diffs_pm1,
        "discrepancies": discrepancies,
    }
    print(f"[Layer-2 CrossCheck] profiles={prof_match}/{prof_total}, loops={loop_match}/{loop_total}, score_loop_exact={score_loop_exact}/{score_loop_total}, score_loop_pm1={score_loop_pm1}/{score_loop_total}")
    print(
        f"[Layer-2 CrossCheck] mandates={mandate_total}: "
        f"role={role_match}/{mandate_total}, loop_ports={ports_match}/{mandate_total}, "
        f"focus_goods={goods_match}/{mandate_total}, home_rescue={rescue_match}/{mandate_total}, "
        f"reason={reason_match}/{mandate_total}, score_exact={score_exact}/{mandate_total}, "
        f"score_within_pm1={score_pm1}/{mandate_total}"
    )
    if score_diffs_pm1:
        print(f"[Layer-2 CrossCheck] ±1 score boundary cases ({len(score_diffs_pm1)}):")
        for s in score_diffs_pm1:
            print(f"  [±1] {s}")
    if discrepancies:
        for d in discrepancies:
            print(f"  [DIFF] {d}")
    return summary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross-check", action="store_true", help="執行第二層冷凍 Python 實戰交叉檢核")
    args = parser.parse_args()
    if args.cross_check:
        summary = run_cross_check()
        if summary["discrepancies"]:
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
